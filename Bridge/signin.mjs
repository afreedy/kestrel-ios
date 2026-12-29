// Signs the owner in to Codex, Claude Code or Antigravity for Kestrel alone. It fetches the maker's
// own program if it isn't here, with the maker's own installer, and runs that program's own sign-in,
// which opens the browser. The sign-in goes in a folder of Kestrel's. Nothing here sees a password.
import { execFile, spawn } from 'node:child_process';
import { existsSync, mkdirSync, rmSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve, sep } from 'node:path';
import { agyEnv, agyRun, claudeEnv, own } from './accounts.mjs';
import { newest } from './codex.mjs';
import { locate, programs } from './pc.mjs';

const windows = process.platform === 'win32', exe = windows ? '.exe' : '';
const found = (variable, name) => { programs(); const file = process.env[variable]; return file && existsSync(file) ? file : locate(name + exe, [join(homedir(), '.local/bin')]); };
export const makers = {
  codex: {
    site: 'https://chatgpt.com/codex/install', find: () => { const best = newest(); return best.version[0] < 0 ? undefined : best.command; },
    // In a file in its folder, where Kestrel looks, whatever the usual place is.
    login: ['-c', 'cli_auth_credentials_store="file"', 'login'], logout: ['logout'], env: home => ({ ...process.env, CODEX_HOME: home }),
  },
  claude: {
    site: 'https://claude.ai/install', find: () => found('CLAUDE_BIN', 'claude'),
    // Its printed link ends in a code to type here, so only the page it opens itself is of use.
    login: ['auth', 'login'], logout: ['auth', 'logout'], env: claudeEnv, silent: true,
  },
  antigravity: { site: 'https://antigravity.google/cli/install', find: () => found('AGY_BIN', 'agy'), login: ['login'], logout: ['logout'], env: agyEnv, run: agyRun },
};

const started = (way, command, args, home) => way.run?.(command, args, home) ?? [command, args];

function installer(site) {
  const env = { ...process.env, CODEX_NON_INTERACTIVE: '1' };
  return windows
    ? ['powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', `$ErrorActionPreference='Stop'; Invoke-RestMethod '${site}.ps1' | Invoke-Expression`], env]
    : ['/bin/bash', ['-c', `set -o pipefail; curl -fsSL --proto '=https' '${site}.sh' | bash`], env];
}

/**
 * One at a time. `now()` is null, or { maker, step, url? } with step one of installing, browser,
 * done, noinstall and nosignin. The last three stay until the next start or cancel.
 */
export function signIns(engines, { user = homedir(), using = makers, install = installer, patience = 10 * 60_000, start = spawn, changed = () => {} } = {}) {
  let now = null, turn = 0, child = null;
  const say = next => { now = next; changed(now); };
  const run = (mine, [command, args, env], heard = () => {}) => new Promise(go => {
    // Its input stays open: one of them reads a closed one as giving up.
    const it = child = start(command, args, { env, stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true });
    const late = setTimeout(() => it.kill(), patience);
    const over = code => { clearTimeout(late); if (child === it) child = null; go(code === 0 && mine === turn); };
    it.stdin.on('error', () => {});
    for (const out of [it.stdout, it.stderr]) { let all = ''; out.on('data', data => { all = (all + data).slice(-8_000); heard(all); }); }
    it.on('error', () => over(1));
    it.on('close', over);
  });
  const stop = () => { turn++; child?.kill(); child = null; };
  const place = maker => {
    const root = own(user, maker);
    for (let n = 1; ; n++) { const home = join(root, n === 1 ? 'main' : `account-${n}`); if (!existsSync(home)) return home; }
  };
  async function begin(maker) {
    stop();
    const mine = turn, way = using[maker];
    let command = way.find();
    if (!command) {
      say({ maker, step: 'installing' });
      const fine = await run(mine, install(way.site));
      if (mine !== turn) return;
      command = way.find();
      if (!fine || !command) return say({ maker, step: 'noinstall' });
    }
    const home = place(maker);
    mkdirSync(home, { recursive: true, mode: 0o700 });
    say({ maker, step: 'browser' });
    const fine = await run(mine, [...started(way, command, way.login, home), way.env(home)], all => {
      if (way.silent || now?.url || mine !== turn) return;
      // Only once the end of it is here.
      const url = all.match(/https:\/\/(?:auth\.openai\.com|accounts\.google\.com)\/[^\s"'<>]+(?=\s)/)?.[0];
      if (url) say({ maker, step: 'browser', url });
    });
    // It counts once the account can be found, whatever the program said.
    const list = fine ? await engines[maker].accounts(true).catch(() => []) : [];
    const good = list.some(one => Object.values(one.options ?? {}).includes(home));
    if (!good) rmSync(home, { recursive: true, force: true });
    if (mine === turn) say({ maker, step: good ? 'done' : 'nosignin' });
  }
  return {
    now: () => now,
    start(maker) {
      if (!Object.hasOwn(using, maker ?? '')) throw new Error('service');
      // Asked twice, it goes on with the first.
      if (now?.maker !== maker || !['installing', 'browser'].includes(now.step)) begin(maker).catch(() => say({ maker, step: 'nosignin' }));
      return now;
    },
    cancel() { stop(); say(null); return now; },
    async remove(maker, id) {
      if (!Object.hasOwn(using, maker ?? '')) throw new Error('service');
      const one = (await engines[maker].accounts(true)).find(a => a.id === id);
      // Never a sign-in that belongs to anything but Kestrel.
      const homes = [Object.values(one?.options ?? {})[0] ?? '/', ...(one?.also ?? [])].map(home => resolve(home)).filter(home => home.startsWith(resolve(own(user, maker)) + sep));
      if (!homes.length) throw new Error('account');
      engines[maker].forget(id);
      const way = using[maker], command = way.find();
      for (const home of homes) {
        if (command) await new Promise(go => execFile(...started(way, command, way.logout, home), { env: way.env(home), timeout: 10_000, windowsHide: true }, () => go()));
        rmSync(home, { recursive: true, force: true, maxRetries: 3, retryDelay: 200 });
      }
      await engines[maker].accounts(true);
    },
    close: stop,
  };
}
