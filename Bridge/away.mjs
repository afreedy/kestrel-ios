// Lets paired iPhones and iPads reach this computer from any network. It runs kestrel-away
// (see Away/main.go) while the owner has this on, and hands what comes in to the outer door.
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const program = process.platform === 'win32' ? 'kestrel-away.exe' : 'kestrel-away';
const states = ['signin', 'approve', 'allow', 'on', 'failed'];
const isName = name => typeof name === 'string' && /^[a-z0-9.-]{1,253}$/i.test(name);
const isLink = link => typeof link === 'string' && /^https:\/\/([a-z0-9-]+\.)*tailscale\.com\/[\x21-\x7e]*$/.test(link);

/** Beside the Node.js that travels with the app, inside the Mac app when another Node runs this, or built here. */
export function findAway() {
  const here = dirname(fileURLToPath(import.meta.url)), system = process.platform === 'win32' ? 'windows' : process.platform;
  return [process.env.KESTREL_AWAY_BIN, join(dirname(process.execPath), program), join(here, '../../MacOS', program), join(here, '../build/away', system, program)].find(file => file && existsSync(file));
}

/**
 * `open` makes the outer door and gives its port. `fixed` is the address when
 * Tools/anywhere.sh looks after it, and then nothing here changes it.
 * What is told: { on, state, url?, name?, fixed? }, with state one of off, starting,
 * signin, approve, allow, on, failed and missing.
 */
export function awayAddress(folder, { open, fixed = '', find = findAway, changed = () => {}, again = 15_000, start = spawn } = {}) {
  const setting = join(folder, 'away');
  let wanted = false, child = null, awake = null, late = null, news = { state: 'off' };
  const now = () => fixed ? { on: true, state: 'on', name: fixed, fixed: true } : { on: wanted, ...news };
  const say = next => { if (JSON.stringify(next) !== JSON.stringify(news)) { news = next; changed(now()); } };
  const stop = () => {
    clearTimeout(late);
    const old = child;
    child = null;
    awake?.kill();
    awake = null;
    old?.stdin.end();
  };
  const run = async () => {
    const file = find();
    if (!file) return say({ state: 'missing' });
    say({ state: 'starting' });
    let port;
    try { port = await open(); } catch { return retry(); }
    if (!wanted || child) return;
    const mine = child = start(file, ['-folder', join(folder, 'tailnet'), '-to', `127.0.0.1:${port}`], { stdio: ['pipe', 'pipe', 'ignore'], windowsHide: true });
    mine.stdin.on('error', () => {});
    mine.on('error', () => { if (child === mine) { child = null; retry(); } });
    mine.on('close', () => { if (child === mine) { child = null; retry(); } });
    createInterface({ input: mine.stdout }).on('line', line => {
      let said;
      try { said = JSON.parse(line); } catch { return; }
      if (child !== mine || !states.includes(said?.state)) return;
      if (said.state === 'on' ? !isName(said.name) : ['signin', 'allow'].includes(said.state) && !isLink(said.url)) return;
      say({ state: said.state, ...(said.state === 'on' ? { name: said.name } : said.url ? { url: said.url } : {}) });
      // A sleeping Mac answers nobody. Only while it is plugged in.
      if (said.state === 'on' && process.platform === 'darwin') awake ??= spawn('/usr/bin/caffeinate', ['-s', '-w', String(process.pid)], { stdio: 'ignore' }).on('error', () => {});
    });
  };
  const retry = () => {
    if (!wanted) return;
    awake?.kill();
    awake = null;
    say({ state: 'failed' });
    clearTimeout(late);
    late = setTimeout(run, again);
    late.unref();
  };
  return {
    now,
    /** The address, once it works. */
    name: () => fixed || (news.state === 'on' ? news.name : ''),
    /** What a phone is told: the address, an empty one once the owner turned it off, or nothing while it isn't known. */
    told() { return this.name() || (wanted ? undefined : ''); },
    set(on) {
      if (fixed || on === wanted) return now();
      mkdirSync(folder, { recursive: true, mode: 0o700 });
      writeFileSync(setting, on ? 'on' : 'off');
      wanted = on;
      if (on) run(); else { stop(); say({ state: 'off' }); }
      return now();
    },
    /** Goes on where it was when this last ran. */
    resume() {
      let kept = '';
      try { kept = readFileSync(setting, 'utf8'); } catch {}
      if (fixed || kept !== 'on' || wanted) return;
      wanted = true;
      run();
    },
    close: stop,
  };
}
