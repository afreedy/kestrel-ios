#!/usr/bin/env node
// Every Codex, Claude Code and Antigravity account signed in on this Mac, each in
// a folder of its own. The phone is told names, never where they are or a token.
//   node Bridge/accounts.mjs                       lists them
//   node Bridge/accounts.mjs add codex|claude|antigravity <name>   signs in to another one
import { execFile, spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const read = file => { try { return JSON.parse(readFileSync(file, 'utf8')); } catch { return null; } };
const folders = at => { try { return readdirSync(at, { withFileTypes: true }).filter(d => d.isDirectory()).map(d => d.name); } catch { return []; } };
const safe = name => String(name).toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 40);
const title = word => word ? word[0].toUpperCase() + word.slice(1) : '';
/** The folders with Kestrel's own sign-ins, one for each account. */
export const own = (user, maker) => join(user, process.platform === 'win32' ? 'AppData/Local/Kestrel/accounts' : 'Library/Application Support/Mobile Dive/accounts', maker);

/** The apps use only what their owner signed in to in Kestrel. A bridge run by hand uses what it finds. */
const ownOnly = () => process.env.KESTREL_ACCOUNTS === 'own';
/** One account that was signed in to twice is one account. The later sign-in is used, and signing out takes `also` too. */
const once = list => {
  const found = new Map();
  for (const one of list) {
    const who = ownOnly() && one.email ? `${one.email}|${one.org ?? ''}` : one, before = found.get(who);
    if (!before) { found.set(who, one); continue; }
    const [now, old] = born(one.options) > born(before.options) ? [one, before] : [before, one];
    found.set(who, { ...now, main: before.main || one.main, name: before.name, also: [...(old.also ?? []), Object.values(old.options)[0]] });
  }
  return [...found.values()];
};
const mine = (user, maker, option) => folders(own(user, maker)).map(n => ({ name: title(n), main: n === 'main', options: { [option]: join(own(user, maker), n) } })).sort((a, b) => b.main - a.main);

/** Whose sign-in a Codex folder holds. Only the name and plan are taken out of it. */
function codexOwner(home) {
  const file = join(home, 'auth.json'), auth = read(file);
  if (!auth) return null;
  if (!auth.tokens?.id_token) return auth.OPENAI_API_KEY ? { who: 'key:' + home, email: 'API key', plan: '', at: statSync(file).mtimeMs } : null;
  try {
    const claims = JSON.parse(Buffer.from(auth.tokens.id_token.split('.')[1], 'base64url')), more = claims['https://api.openai.com/auth'] ?? {};
    return { who: `${claims.email}|${more.chatgpt_account_id ?? ''}`, email: claims.email ?? '', plan: title(more.chatgpt_plan_type), at: statSync(file).mtimeMs };
  } catch { return null; }
}
export function codexAccounts(user = homedir()) {
  const browser = join(user, 'Library/Application Support/CodexBrowser');
  const labels = new Map((read(join(browser, 'accounts.json'))?.accounts ?? []).map(a => [a.id, a.label]));
  const places = ownOnly() ? mine(user, 'codex', 'home').map(({ options, ...place }) => ({ ...place, ...options })) : [{ home: join(user, '.codex'), main: true },
    ...folders(user).filter(n => n.startsWith('.codex-')).map(n => ({ home: join(user, n), name: title(n.slice(7)) })),
    ...folders(own(user, 'codex')).map(n => ({ home: join(own(user, 'codex'), n), name: title(n) })),
    // Codex Browser keeps a folder for each account and history.
    ...folders(join(browser, 'profiles')).map(n => { const id = n.split('-history-')[0]; return { home: join(browser, 'profiles', n), name: title(labels.get(id) ?? id) }; })];
  const found = new Map();
  for (const place of places) {
    const owner = codexOwner(place.home);
    if (!owner) continue;
    const before = found.get(owner.who);
    // Codex swaps its token now and then, and an older copy of the same one stops working. The newest wins.
    const newest = !before || owner.at > before.at ? { home: place.home, at: owner.at } : { home: before.home, at: before.at };
    const also = before ? [...before.also, newest.home === before.home ? place.home : before.home] : [];
    found.set(owner.who, { ...owner, ...newest, also, main: !!(before?.main || place.main), name: before?.name || place.name });
  }
  return named([...found.values()].map(({ email, plan, home, main, name, also }) => ({ email, plan, main, name, also, options: main && home === join(user, '.codex') ? {} : { home } })));
}
export async function claudeAccounts(user = homedir(), command = process.env.CLAUDE_BIN || 'claude') {
  const places = ownOnly() ? mine(user, 'claude', 'config') : [{ main: true, options: {} },
    ...folders(user).filter(n => n.startsWith('.claude-')).map(n => ({ name: title(n.slice(8)), options: { config: join(user, n) } })),
    ...folders(own(user, 'claude')).map(n => ({ name: title(n), options: { config: join(own(user, 'claude'), n) } }))];
  const all = await Promise.all(places.map(place => new Promise(go => execFile(command, ['auth', 'status'], { timeout: 8_000, env: claudeEnv(place.options.config) }, (_, out) => {
    let said = null;
    try { said = JSON.parse(out); } catch {}
    go(said?.loggedIn ? { ...place, email: said.email ?? '', org: said.orgId, plan: title(said.subscriptionType) } : null);
  }))));
  return named(once(all.filter(Boolean)));
}
/** Whose it is, from the file it keeps in a home of its own. Nothing else is taken out of it. */
function antigravityOwner(home) {
  const said = home && read(join(home, '.gemini/antigravity-cli/antigravity-oauth-token-unified')), text = value => typeof value === 'string' ? value : '';
  return { email: text(said?.id_token_email), plan: text(said?.tier_display_name).replace(/^Google AI /, '') };
}
export async function antigravityAccounts(user = homedir(), command = process.env.AGY_BIN || 'agy') {
  const places = ownOnly() ? mine(user, 'antigravity', 'home') : [{ main: true, options: {} }, ...folders(own(user, 'antigravity')).map(n => ({ name: title(n), options: { home: join(own(user, 'antigravity'), n) } }))];
  const all = await Promise.all(places.map(place => new Promise(go => execFile(...agyRun(command, ['login', '--status'], place.options.home), { timeout: 8_000, env: agyEnv(place.options.home) }, error => go(error ? null : { ...place, ...antigravityOwner(place.options.home) })))));
  return named(once(all.filter(Boolean)));
}
/** Set when this runs inside another Claude Code session, or for another account. */
export function claudeEnv(config) {
  const env = { ...process.env };
  for (const name of Object.keys(env)) if (name === 'CLAUDECODE' || name.startsWith('CLAUDE_CODE_') || name === 'CLAUDE_CONFIG_DIR') delete env[name];
  return config ? { ...env, CLAUDE_CONFIG_DIR: config } : env;
}
/** With a home of its own, Antigravity keeps the sign-in in a file there. */
export function agyEnv(home) {
  const env = { ...process.env, AGY_CLI_DISABLE_AUTO_UPDATE: '1' };
  if (!home) return env;
  // Inherited SSH session markers make `agy` look in its SSH token slot instead of the file under `home`.
  delete env.SSH_CONNECTION; delete env.SSH_CLIENT; delete env.SSH_TTY;
  env.HOME = home;
  if (process.platform === 'win32') env.USERPROFILE = home;
  return env;
}
/**
 * macOS looks for the Keychain in that home too, finds none, and asks the owner to reset theirs.
 * Without Apple's `security` program Antigravity goes straight to its file.
 */
export const agyRun = (command, args, home) => home && process.platform === 'darwin'
  ? ['/usr/bin/sandbox-exec', ['-p', '(version 1)(allow default)(deny process-exec (literal "/usr/bin/security"))', command, ...args]]
  : [command, args];

function named(list) {
  const used = new Set();
  return list.map(one => {
    const name = one.name || 'Main';
    let id = one.main ? 'main' : safe(name) || 'account';
    for (let n = 2; used.has(id); n++) id = `${safe(name)}-${n}`;
    used.add(id);
    return { id, name, email: one.email, plan: one.plan, main: !!one.main, options: one.options, ...(one.also?.length ? { also: one.also } : {}) };
  });
}

/** When the folder of a sign-in was made. Signing in again makes a new one in the same place. */
const born = options => { try { return statSync(Object.values(options)[0]).birthtimeMs; } catch { return 0; } };

/** One maker's accounts as one engine. Each account has a process of its own, started when it is first asked. */
export class Accounts {
  running = new Map(); known = null;
  /** `idle` is how long a planner's processes stay once nothing uses them. They hold 40 to 140 MB. */
  constructor(find, make, { idle = 10 * 60_000 } = {}) { this.find = find; this.make = make; this.idle = idle; }
  /** Counts down from the last use. */
  rest(run) {
    clearTimeout(run.late);
    run.late = setTimeout(() => {
      if (run.busy) return;
      run.engine.close();
      for (const [id, one] of this.running) if (one === run) this.running.delete(id);
    }, this.idle);
    run.late.unref?.();
  }
  async accounts(fresh = false) {
    // Nobody signed in isn't worth remembering: they may be doing it now.
    // Another process of Kestrel's may have signed one out.
    if (!fresh && this.known?.length && !(ownOnly() && this.known.some(a => !born(a.options)))) return this.known;
    return this.known = await this.find();
  }
  /** Never another account than the one that was asked for. */
  async engine(asked) {
    const pick = all => all.find(a => a.id === (asked ?? 'main')) ?? (asked === undefined && ownOnly() ? all[0] : undefined);
    const one = pick(await this.accounts()) ?? pick(await this.accounts(true)), id = one?.id ?? asked ?? 'main';
    if (!one && (id !== 'main' || ownOnly())) throw new Error('account');
    const options = one?.options ?? {}, at = JSON.stringify([options, ownOnly() ? born(options) : 0]);
    let run = this.running.get(id);
    if (run?.at !== at) { clearTimeout(run?.late); run?.engine.close(); this.running.set(id, run = { at, engine: this.make(options), busy: 0 }); }
    this.rest(run);
    return run.engine;
  }
  /** That account is about to go. */
  forget(id) { clearTimeout(this.running.get(id)?.late); this.running.get(id)?.engine.close(); this.running.delete(id); this.known = null; }
  /** The planner stays for as long as this takes, and a while after. */
  use(engine) {
    const run = [...this.running.values()].find(one => one.engine === engine);
    if (run) run.busy++;
    return () => { if (run) { run.busy--; this.rest(run); } };
  }
  async choices(account) {
    const engine = await this.engine(account), done = this.use(engine);
    try { return await engine.choices(); } finally { done(); }
  }
  async *plan({ account, ...ask }, signal) {
    const engine = await this.engine(account), done = this.use(engine);
    try { yield* engine.plan(ask, signal); } finally { done(); }
  }
  close() { for (const { engine, late } of this.running.values()) { clearTimeout(late); engine.close(); } }
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const [, , verb, maker, ...rest] = process.argv, name = safe(rest.join(' '));
  if (verb === 'add') {
    const ways = { codex: home => ['codex', ['login'], { ...process.env, CODEX_HOME: home }], claude: home => ['claude', ['auth', 'login'], claudeEnv(home)], antigravity: home => [...agyRun('agy', ['login'], home), agyEnv(home)] };
    if (!Object.hasOwn(ways, maker ?? '') || !name || name === 'main') { console.error('Use: node Bridge/accounts.mjs add codex|claude|antigravity <name>'); process.exit(1); }
    const home = join(own(homedir(), maker), name);
    if (!existsSync(home)) mkdirSync(home, { recursive: true, mode: 0o700 });
    chmodSync(home, 0o700);
    const [command, args, env] = ways[maker](home);
    process.exit(spawnSync(command, args, { env, stdio: 'inherit' }).status ?? 1);
  }
  const all = await Promise.all([codexAccounts(), claudeAccounts(), antigravityAccounts()]);
  for (const [i, maker] of ['Codex', 'Claude Code', 'Antigravity'].entries()) for (const a of all[i]) console.log([maker.padEnd(12), a.id.padEnd(12), a.name.padEnd(10), a.email, a.plan].join('  ').trimEnd());
}
