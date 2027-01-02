#!/usr/bin/env node
// Lets Kestrel for Windows plan with the Codex, Claude Code or Antigravity its
// owner is signed in to on this PC. Kestrel starts it and talks to it over its
// input and output, one JSON object to a line, so there is no port and no key.
// Nothing here can act on the PC: it gets a picture and words, and gives a plan.
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, join } from 'node:path';
import { createInterface } from 'node:readline';
import { pathToFileURL } from 'node:url';
import { Claude } from './claude.mjs';
import { Codex } from './codex.mjs';
import { Antigravity } from './antigravity.mjs';
import { sharedMemory } from './memory.mjs';
import { SkillStore } from './skills.mjs';
import { Peer } from './peer.mjs';
import { signIns } from './signin.mjs';
import { Accounts, antigravityAccounts, claudeAccounts, codexAccounts } from './accounts.mjs';

const makers = { codex: 'Codex', claude: 'Claude Code', antigravity: 'Antigravity' };
const known = ['allowance', 'key', 'busy', 'model', 'account', 'link', 'unreachable'];

/** An app started from the taskbar may not have the folders a terminal has. */
export function locate(name, extra, path = process.env.PATH ?? '') {
  return [...path.split(delimiter).filter(Boolean), ...extra].map(folder => join(folder, name)).find(existsSync);
}

const chosen = { CLAUDE_BIN: process.env.CLAUDE_BIN, AGY_BIN: process.env.AGY_BIN };
/** Finds Claude Code and Antigravity where they are usually installed, again after one was. Codex looks for itself. */
export function programs() {
  const home = homedir(), local = join(home, '.local/bin'), exe = process.platform === 'win32' ? '.exe' : '';
  process.env.CLAUDE_BIN = chosen.CLAUDE_BIN || (locate('claude' + exe, [local]) ?? 'claude');
  process.env.AGY_BIN = chosen.AGY_BIN || (locate('agy' + exe, [local, join(home, 'AppData/Local/agy/bin'), join(home, 'AppData/Local/Programs/Antigravity/bin')]) ?? 'agy');
}

/** Answers one line at a time through `say`. */
export function desk(engines, say, memory, sign, skills, peer) {
  const running = new Map();
  const pick = ask => {
    const [name, ...rest] = String(ask.model ?? '').split(':'), model = rest.join(':');
    if (!Object.hasOwn(engines, name) || !/^[\w.\-\[\]]{1,80}$/.test(model) || !(ask.effort == null || /^[a-z]{2,10}$/.test(ask.effort)) || !(ask.fast == null || typeof ask.fast === 'boolean')) throw new Error('model');
    return { engine: engines[name], model, account: account(ask, name) };
  };
  const account = (ask, name) => {
    const id = ask.accounts && Object.hasOwn(ask.accounts, name) ? ask.accounts[name] : undefined;
    if (id !== undefined && !/^[a-z0-9-]{1,60}$/.test(id)) throw new Error('account');
    return id;
  };
  const kinds = {
    async accounts(ask, tell) {
      const all = await Promise.all(Object.entries(engines).map(async ([maker, engine]) => (await engine.accounts(true).catch(() => [])).map(({ id, name, email, plan }) => ({ maker, service: makers[maker] ?? maker, id, name, email, plan }))));
      tell({ accounts: all.flat() });
    },
    async models(ask, tell) {
      // One that isn't installed or signed in is left out.
      const all = await Promise.all(Object.entries(engines).map(async ([name, engine]) => {
        const late = new Promise(go => setTimeout(go, 12_000, []).unref());
        const list = await Promise.race([(async () => (await engine.accounts()).length ? engine.choices(account(ask, name)) : [])().catch(() => []), late]);
        return list.map(choice => ({ maker: makers[name] ?? name, ...choice, id: `${name}:${choice.id}` }));
      }));
      tell({ choices: all.flat() });
    },
    /** `maker` starts one, `cancel` ends it, and neither asks how it is going. */
    async signin(ask, tell) {
      if (!sign) throw new Error('service');
      tell({ signin: ask.cancel ? sign.cancel() : ask.maker ? sign.start(ask.maker) : sign.now() });
    },
    async signout(ask) {
      if (!sign) throw new Error('service');
      await sign.remove(ask.maker, ask.account);
    },
    async memory(ask, tell) {
      if (!memory) throw new Error('service');
      tell({ text: memory(ask.text) });
    },
    async skills(ask, tell) {
      if (!skills) throw new Error('service');
      tell({ text: skills.exchange(ask.text) });
      // What another computer learned is there for the next request.
      peer?.soon();
    },
    /** `link` joins the computer with the main copy, `off` leaves it, and neither asks how it is going. */
    async peer(ask, tell) {
      if (!peer) throw new Error('service');
      tell({ text: JSON.stringify(ask.off ? peer.unlink() : ask.link ? await peer.link(ask.link) : peer.state) });
    },
    async warm(ask) {
      const { engine, model, account } = pick(ask);
      (await engine.engine(account)).warm?.({ rules: String(ask.rules ?? ''), model, effort: ask.effort, fast: ask.fast === true });
    },
    async plan(ask, tell, signal) {
      const { engine, model, account } = pick(ask);
      if (!Array.isArray(ask.messages) || !ask.messages.length || !/^[\w-]{1,64}$/.test(ask.session ?? 'none')) throw new Error('model');
      for await (const text of engine.plan({ rules: String(ask.rules ?? ''), messages: ask.messages, model, effort: ask.effort, account, session: ask.session, harder: ask.harder === true, fast: ask.fast === true }, signal)) {
        if (signal.aborted) break;
        tell({ text });
      }
    },
  };
  return async line => {
    let ask;
    try { ask = JSON.parse(line); } catch { return; }
    if (ask?.kind === 'cancel') return running.get(ask.id)?.abort();
    if (!Object.hasOwn(kinds, ask?.kind ?? '')) return say({ id: ask?.id, error: 'service' });
    const stop = new AbortController(), tell = body => { if (!stop.signal.aborted) say({ id: ask.id, ...body }); };
    running.set(ask.id, stop);
    try { await kinds[ask.kind](ask, tell, stop.signal); tell({ done: true }); } catch (error) { tell({ error: known.includes(error.message) ? error.message : 'service' }); } finally { running.delete(ask.id); }
  };
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  process.env.KESTREL_ACCOUNTS ??= 'own';
  programs();
  const engines = {
    codex: new Accounts(codexAccounts, options => new Codex(options)),
    claude: new Accounts(claudeAccounts, options => new Claude(options)),
    antigravity: new Accounts(antigravityAccounts, options => new Antigravity(options)),
  };
  const sign = signIns(engines);
  const folder = process.env.KESTREL_BRIDGE_FOLDER || join(homedir(), 'AppData/Local/Kestrel/Phone');
  const skills = new SkillStore(folder, { changed: () => peer.soon() }), peer = new Peer(folder, skills);
  peer.soon(0);
  const end = () => { sign.close(); peer.close(); skills.close(); for (const engine of Object.values(engines)) engine.close(); process.exit(0); };
  const answer = desk(engines, body => process.stdout.write(JSON.stringify(body) + '\n'), sharedMemory(folder), sign, skills, peer);
  createInterface({ input: process.stdin }).on('line', answer).on('close', end);
  process.stdout.on('error', end);
  for (const sign of ['SIGINT', 'SIGTERM']) process.on(sign, end);
}
