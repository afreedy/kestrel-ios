#!/usr/bin/env node
// Lets Kestrel on your iPhone plan with the Claude Code, Codex or
// Antigravity you are signed in to on this Mac or PC. Run `node Bridge/mac.mjs`, copy the link it prints
// and paste it on the iPhone. `--devices` lists who is paired and `--remove <id>` takes one off. Nothing here can act on the computer: the phone sends a
// picture and words, and gets a plan back. Kestrel for Windows runs it with --app.
import { createServer } from 'node:net';
import { createHmac, randomBytes } from 'node:crypto';
import { execFileSync, spawn } from 'node:child_process';
import { chmodSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { homedir, networkInterfaces } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { pathToFileURL } from 'node:url';
import {
  close, closeRaw, openRaw, opened, Door,
  encodeFrame, FRAME_MAGIC, FRAME_HEADER_LEN, FRAME_REQUEST, FRAME_DATA, FRAME_CANCEL,
} from './seal.mjs';
import { Claude } from './claude.mjs';
import { Codex } from './codex.mjs';
import { Antigravity } from './antigravity.mjs';
import { sharedMemory } from './memory.mjs';
import { SkillStore } from './skills.mjs';
import { Peer } from './peer.mjs';
import { handoffBroker } from './handoff.mjs';
import { pairedDevices } from './devices.mjs';
import { awayAddress } from './away.mjs';
import { signIns } from './signin.mjs';
import { Accounts, antigravityAccounts, claudeAccounts, codexAccounts } from './accounts.mjs';
import { programs } from './pc.mjs';

const makers = { claude: 'Claude Code', codex: 'Codex', antigravity: 'Antigravity' };
const biggest = 12_000_000, most = 4;
// From the internet, someone who hasn't shown the key yet gets little room and little time.
const strangers = 8, strangerSize = 4_000_000, strangerTime = 30_000;

const loopback = /^(::1|(::ffff:)?127\.\d+\.\d+\.\d+)$/;

/** When something was last planned here. An update of the app waits for a quiet moment. */
let planned = 0;

/**
 * `key` says which computer this is, in its hello and its announced name. With `devices`
 * it opens nothing except for the app on this computer: everyone else has a key of their own.
 * `away` gives the internet address the phone is told, an empty one once it is off, or nothing. `outside` is for the door
 * that faces it. `reach` turns that address on and off.
 */
export function serve(key, engines, { log = () => {}, used = () => {}, away = () => undefined, outside = false, door = new Door(key), patience = strangerTime, memory, handoff, skills, devices, link, reach, sign, ready } = {}) {
  const unknown = new Set(), resting = new Map();
  let busy = 0;
  const server = createServer(socket => {
    let rest = [], size = 0, active = null, limit = outside ? strangerSize : biggest, late = null;
    // Protocol mode auto-detected on first incoming byte: null (undecided) | 'binary' | 'line'.
    let mode = null;
    // Multiplexed active streams for v2 binary framing: streamId -> AbortController.
    const streams = new Map();
    // Only the app on this computer comes in from here. What the relay hands on does too, by the other door.
    const local = !outside && loopback.test(socket.remoteAddress ?? '');
    const people = () => devices ? [...(local ? [{ key, kind: 'main' }] : []), ...devices.keys()] : [{ key, kind: 'main' }];
    let last = null;
    if (!local) resting.set(socket, () => !active && streams.size === 0);
    const known = () => { clearTimeout(late); unknown.delete(socket); limit = biggest; };
    // Avoid idle cellular keepalives that trigger radio tail energy.
    socket.setKeepAlive(false);
    socket.setNoDelay(true);
    if (outside) {
      unknown.add(socket);
      // The oldest makes room, so holding every place open doesn't keep the owner out.
      if (unknown.size > strangers) unknown.values().next().value.destroy();
      late = setTimeout(() => socket.destroy(), patience);
    }
    // Says who this is. Other apps on the phone, a VPN for one, can answer for an address nobody is at.
    const name = away();
    socket.write(close(Buffer.from(JSON.stringify(typeof name === 'string' ? { away: name } : {})), key, 'here') + '\n');
    socket.setTimeout(15_000, () => { if (!active && streams.size === 0) socket.destroy(); });
    socket.on('error', () => {});
    socket.on('close', () => {
      clearTimeout(late);
      unknown.delete(socket);
      resting.delete(socket);
      active?.abort();
      for (const controller of streams.values()) controller.abort();
      streams.clear();
    });

    const refreshIdleTimeout = () => {
      if (socket.destroyed) return;
      if (active || streams.size > 0) socket.setTimeout(0);
      // Shorter passive idle close on outside/cellular door (no keepalive probes sent).
      else socket.setTimeout(outside ? 90_000 : 180_000);
    };

    const takeBinary = () => {
      if (socket.destroyed) return;
      let buf = rest.length === 1 ? rest[0] : Buffer.concat(rest);
      let offset = 0;
      while (buf.length - offset >= FRAME_HEADER_LEN) {
        if (buf[offset] !== FRAME_MAGIC) return socket.destroy();
        const type = buf[offset + 1];
        const streamId = buf.readUInt32BE(offset + 2);
        const payloadLen = buf.readUInt32BE(offset + 6);
        if (payloadLen > limit) return socket.destroy();
        if (buf.length - offset < FRAME_HEADER_LEN + payloadLen) break;
        const payload = buf.subarray(offset + FRAME_HEADER_LEN, offset + FRAME_HEADER_LEN + payloadLen);
        offset += FRAME_HEADER_LEN + payloadLen;

        if (type === FRAME_CANCEL) {
          // Verify authenticated cancel frame so only the paired phone can abort a stream.
          const controller = streams.get(streamId);
          try { openRaw(payload, (controller?.who ?? last)?.key ?? key, `v2:cancel:${streamId}`); } catch { return socket.destroy(); }
          known();
          if (controller) {
            streams.delete(streamId);
            controller.abort();
            refreshIdleTimeout();
          }
        } else if (type === FRAME_REQUEST) {
          let ask, who;
          try { ({ what: ask, who } = opened(people(), last, key => door.readBinary(payload, streamId, key))); } catch { return socket.destroy(); }
          last = who;
          known();
          // Duplicate streamId replaces/aborts any stale entry cleanly.
          if (streams.has(streamId)) { streams.get(streamId).abort(); streams.delete(streamId); }
          const controller = new AbortController();
          controller.who = who;
          streams.set(streamId, controller);
          refreshIdleTimeout();
          let seq = 0;
          const sayBinary = body => {
            if (socket.destroyed || controller.signal.aborted) return;
            const sealed = closeRaw(Buffer.from(JSON.stringify(body), 'utf8'), who.key, `v2:ans:${streamId}:${seq++}`);
            socket.write(encodeFrame(FRAME_DATA, streamId, sealed));
          };
          answer(ask, who, controller.signal, sayBinary).then(() => {
            if (streams.get(streamId) === controller) streams.delete(streamId);
            refreshIdleTimeout();
          }, () => {
            if (streams.get(streamId) === controller) streams.delete(streamId);
            socket.destroy();
          });
        } else {
          return socket.destroy();
        }
      }
      const tail = offset > 0 ? buf.subarray(offset) : buf;
      rest = tail.length ? [tail] : [];
      size = tail.length;
    };

    const takeLine = () => {
      if (active || socket.destroyed) return;
      const buf = rest.length === 1 ? rest[0] : Buffer.concat(rest);
      const end = buf.indexOf(10);
      if (end < 0) {
        if (buf.length) rest = [buf];
        return;
      }
      const raw = buf.subarray(0, end).toString();
      const tail = buf.subarray(end + 1);
      rest = tail.length ? [tail] : [];
      size = tail.length;
      let ask, who;
      // Someone without the key learns nothing, not even that it was wrong.
      try { ({ what: ask, who } = opened(people(), last, key => door.read(raw, key))); } catch { return socket.destroy(); }
      last = who;
      known();
      const over = active = new AbortController();
      refreshIdleTimeout();
      let index = 0;
      const sayLine = body => { if (!socket.destroyed) socket.write(close(Buffer.from(JSON.stringify(body)), who.key, `${ask.id}:${index++}`) + '\n'); };
      answer(ask, who, over.signal, sayLine).then(keep => {
        if (active === over) active = null;
        if (!keep || socket.destroyed) return socket.end();
        refreshIdleTimeout();
        if (rest.length) takeLine();
      }, () => socket.destroy());
    };

    socket.on('data', chunk => {
      size += chunk.length;
      if (size > limit) return socket.destroy();
      rest.push(chunk);
      if (mode === null && chunk.length > 0) {
        mode = rest[0][0] === FRAME_MAGIC ? 'binary' : 'line';
      }
      if (mode === 'binary') takeBinary();
      else if (!active && chunk.includes(10)) takeLine();
    });
  });

  /** The hello has the address in it, so a phone that isn't asking anything is let go, and hears it when it comes back. */
  server.renew = () => { for (const [socket, idle] of resting) if (idle()) socket.end(); };
  return server;

  async function answer(ask, who, signal, say) {
    const keep = ask.keep === true;
    // Removed, or a code that was used or ran out.
    if (who.kind === 'gone' || (who.kind === 'code') !== (ask.kind === 'pair')) { say({ error: 'key' }); return false; }
    // Local desktop app subscribes to incoming device handoffs without occupying an inference slot.
    if (ask.kind === 'handoff-watch') {
      if (outside || who.kind !== 'main' || !handoff) { say({ error: 'service' }); return keep; }
      let finishWatch;
      const done = new Promise(go => { finishWatch = go; });
      const cleanup = handoff.watch(event => say({ text: JSON.stringify(event) }), signal, finishWatch);
      const onAbort = () => finishWatch();
      signal.addEventListener('abort', onAbort, { once: true });
      say({ text: JSON.stringify({ event: 'ready', enabled: handoff.enabled() }) });
      const heartbeat = setInterval(() => {
        if (!signal.aborted) say({ text: JSON.stringify({ event: 'ping' }) });
      }, 20_000);
      heartbeat.unref?.();
      try {
        await done;
        if (!signal.aborted) say({ done: true });
      } finally {
        clearInterval(heartbeat);
        signal.removeEventListener('abort', onAbort);
        cleanup();
      }
      return keep && !signal.aborted;
    }
    if (busy >= most) { say({ error: 'busy' }); return keep; }
    busy++;
    const start = Date.now();
    let first = 0;
    // Which account to use for each maker, by the names `accounts` gave.
    const account = name => { const id = ask.accounts && Object.hasOwn(ask.accounts, name) ? ask.accounts[name] : undefined; if (id !== undefined && !/^[a-z0-9-]{1,60}$/.test(id)) throw new Error('account'); return id; };
    try {
      // Nothing else here runs a program that has to be looked for.
      if (ready && ['plan', 'warm', 'models', 'accounts', 'signin', 'signout'].includes(ask.kind)) await ready;
      if (ask.kind === 'pair') {
        let about = {};
        try { about = JSON.parse(ask.messages?.[0]?.text) ?? {}; } catch {}
        say({ text: devices.trade(who.key, about) });
      } else if (['code', 'devices', 'remove'].includes(ask.kind)) {
        // Who may come in is decided on this computer only.
        if (who.kind !== 'main' || !devices) throw new Error('service');
        say({ text: JSON.stringify(ask.kind === 'code' ? { link: link() } : { devices: ask.kind === 'remove' ? devices.remove(ask.messages?.[0]?.text) : devices.list(), quiet: Math.floor((Date.now() - planned) / 1000) }) });
      } else if (ask.kind === 'signin' || ask.kind === 'signout') {
        // And which accounts there are. A phone uses them and never signs in.
        if (who.kind !== 'main' || !sign) throw new Error('service');
        const { maker, account, cancel } = JSON.parse(ask.messages?.[0]?.text || '{}');
        if (ask.kind === 'signout') await sign.remove(maker, account);
        say({ text: JSON.stringify({ signin: cancel ? sign.cancel() : maker && ask.kind === 'signin' ? sign.start(maker) : sign.now() }) });
      } else if (ask.kind === 'away') {
        // So is whether this computer can be reached from outside.
        if (who.kind !== 'main' || !reach) throw new Error('service');
        const words = ask.messages?.[0]?.text;
        say({ text: JSON.stringify({ away: words === 'on' || words === 'off' ? reach.set(words === 'on') : reach.now() }) });
      } else if (ask.kind === 'memory') {
        if (!memory) throw new Error('service');
        say({ text: memory(ask.messages?.[0]?.text) });
      } else if (ask.kind === 'skills') {
        if (!skills) throw new Error('service');
        say({ text: skills.exchange(ask.messages?.[0]?.text) });
      } else if (ask.kind === 'handoff') {
        if (!handoff) throw new Error('service');
        const body = JSON.parse(ask.messages?.[0]?.text || '{}');
        const fromMain = !outside && who.kind === 'main';
        if (body.op === 'status') {
          say({ text: JSON.stringify(handoff.status()) });
        } else if (body.op === 'send') {
          const result = await handoff.send(body.handoff, { fromDeviceId: who.id ?? who.kind, fromMain, token: body.token, signal });
          if (!signal.aborted) say({ text: JSON.stringify(result) });
        } else if (body.op === 'pending') {
          say({ text: JSON.stringify(handoff.pending({ target: body.target })) });
        } else if (body.op === 'claim') {
          say({ text: JSON.stringify(handoff.claim({ id: body.id, target: body.target, token: body.token })) });
        } else if (body.op === 'cancel') {
          say({ text: JSON.stringify(handoff.cancel({ id: body.id, target: body.target })) });
        } else {
          throw new Error('service');
        }
      } else if (ask.kind === 'handoff-reply') {
        // Only the Kestrel app on this computer may accept or refuse an incoming handoff.
        if (outside || who.kind !== 'main' || !handoff) throw new Error('service');
        const body = JSON.parse(ask.messages?.[0]?.text || '{}');
        say({ text: JSON.stringify(handoff.reply(body)) });
      } else if (ask.kind === 'accounts') {
        const all = await Promise.all(Object.entries(engines).map(async ([name, engine]) => (await engine.accounts?.(true).catch(() => []) ?? []).map(a => ({ maker: name, service: makers[name] ?? name, id: a.id, name: a.name, email: a.email, plan: a.plan }))));
        say({ accounts: all.flat() });
      } else if (ask.kind === 'models') {
        // One that isn't installed or signed in is left out.
        const lists = await Promise.all(Object.entries(engines).map(async ([name, engine]) => {
          const late = new Promise(go => setTimeout(go, 9_000, []).unref());
          const list = await Promise.race([Promise.resolve().then(() => engine.choices?.(account(name))).catch(() => []), late]) ?? [];
          return list.map(choice => ({ maker: makers[name] ?? name, ...choice, id: `${name}:${choice.id}` }));
        }));
        say({ models: lists.flat().map(choice => choice.id), choices: lists.flat() });
      } else if (ask.kind === 'warm') {
        const raw = String(ask.model ?? '');
        if (raw) {
          const [name, ...model] = raw.split(':'), engine = Object.hasOwn(engines, name) ? engines[name] : null;
          if (!engine || !/^[\w.\-\[\]]{1,80}$/.test(model.join(':')) || !(ask.effort == null || /^[a-z]{2,10}$/.test(ask.effort)) || !(ask.fast == null || typeof ask.fast === 'boolean')) throw new Error('model');
          const id = account(name);
          const target = typeof engine.engine === 'function' ? await engine.engine(id) : engine;
          target.warm?.({ rules: String(ask.rules ?? ''), model: model.join(':'), effort: ask.effort, fast: ask.fast === true });
        }
      } else if (ask.kind === 'plan') {
        const [name, ...model] = String(ask.model).split(':'), engine = Object.hasOwn(engines, name) ? engines[name] : null;
        if (!engine || !/^[\w.\-\[\]]{1,80}$/.test(model.join(':')) || !(ask.effort == null || /^[a-z]{2,10}$/.test(ask.effort)) || !(ask.fast == null || typeof ask.fast === 'boolean') || !Array.isArray(ask.messages) || !ask.messages.length || !(ask.session == null || (typeof ask.session === 'string' && /^[\w-]{1,64}$/.test(ask.session)))) throw new Error('model');
        planned = Date.now(); used();
        if (who.kind !== 'main') handoff?.deviceActive(who.id ?? who.kind);
        for await (const text of engine.plan({ rules: String(ask.rules ?? ''), messages: ask.messages, model: model.join(':'), effort: ask.effort, account: account(name), session: ask.session, harder: ask.harder === true, fast: ask.fast === true }, signal)) {
          if (signal.aborted) break;
          first ||= Date.now() - start;
          say({ text });
        }
      } else throw new Error('service');
      if (!signal.aborted) {
        say({ done: true });
        log(`${ask.kind} ${ask.model ?? ''}${ask.kind === 'plan' ? ` as ${ask.accounts?.[String(ask.model).split(':')[0]] ?? 'main'}` : ''} first ${first} ms, all ${Date.now() - start} ms`);
      }
    } catch (error) {
      if (!signal.aborted) {
        const code = ['allowance', 'key', 'busy', 'model', 'account', 'network'].includes(error.message) ? error.message : 'service';
        say({ error: code });
        log(`${ask.kind} ${ask.model ?? ''} failed: ${code}`);
      }
    } finally { busy--; }
    return keep && !signal.aborted;
  }
}

function pairing(folder) {
  const file = join(folder, 'bridge.json');
  try {
    const saved = JSON.parse(readFileSync(file, 'utf8'));
    if (Buffer.from(saved.key, 'base64url').length === 32) return Buffer.from(saved.key, 'base64url');
  } catch {}
  const key = randomBytes(32);
  mkdirSync(folder, { recursive: true, mode: 0o700 });
  writeFileSync(file, JSON.stringify({ key: key.toString('base64url') }), { mode: 0o600 });
  chmodSync(file, 0o600);
  return key;
}
// The name this Mac announces itself by, so the phone finds it on any Wi-Fi.
export const tag = key => createHmac('sha256', key).update('find').digest('hex').slice(0, 16);
function announce(key, port) {
  // Kestrel for Windows announces it, because Windows has no command for that.
  if (process.platform === 'win32') return;
  // Its input closes when this process ends, even one that was killed, and the announcement ends with it.
  const child = spawn('/bin/sh', ['-c', '/usr/bin/dns-sd "$@" & read -r _; kill $!', 'announce', '-R', tag(key), '_mobiledive._tcp', 'local', String(port)], { stdio: ['pipe', 'ignore', 'ignore'] });
  child.on('error', () => {});
  child.stdin.on('error', () => {});
}
// Networks a PC makes for virtual machines and VPNs. A phone can't reach those.
const inside = /vEthernet|WSL|Hyper-V|VirtualBox|VMware|Docker|Tailscale|ZeroTier|WireGuard|Bluetooth/i;
export function address(interfaces = networkInterfaces()) {
  const all = Object.entries(interfaces).flatMap(([name, list]) => list.filter(a => a.family === 'IPv4' && !a.internal && !a.address.startsWith('169.254.')).map(a => ({ name, address: a.address })))
    .filter(a => !inside.test(a.name));
  return (all.find(a => a.name === 'en0') ?? all.find(a => a.name.startsWith('en')) ?? all[0])?.address;
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const windows = process.platform === 'win32', app = process.argv.includes('--app');
  const folder = process.env.KESTREL_BRIDGE_FOLDER || join(homedir(), windows ? 'AppData/Local/Kestrel/Phone' : 'Library/Application Support/Mobile Dive');
  if (app) process.env.KESTREL_ACCOUNTS ??= 'own';
  if (windows) programs();
  // One JSON object to a line, for the app that started this.
  const tell = body => process.stdout.write(JSON.stringify(body) + '\n');
  const fail = (code, words) => { if (app) tell({ error: code }); else console.error(words); process.exit(1); };
  const port = Number(process.env.PORT || 8765), key = pairing(folder);
  const host = process.env.HOST_NAME || address();
  if (!host) fail('network', 'Connect this computer to Wi-Fi first.');
  // An app on this computer sets HOST_NAME to 127.0.0.1 so the bridge runs without Wi-Fi. No phone can use that.
  const shown = () => process.env.HOST_NAME && !loopback.test(process.env.HOST_NAME) ? process.env.HOST_NAME : undefined;
  const tellDevices = list => { if (app) tell({ devices: list }); };
  const devices = pairedDevices(folder, { changed: tellDevices });
  const only = name => { const at = process.argv.indexOf(name); return at < 0 ? undefined : process.argv[at + 1] ?? ''; };
  if (process.argv.includes('--devices') || only('--remove') !== undefined) {
    const list = only('--remove') !== undefined ? devices.remove(only('--remove')) : devices.list();
    console.log(list.length ? list.map(one => `${one.name}  ${one.id}`).join('\n') : 'No iPhone or iPad is paired.');
    process.exit(0);
  }
  // The app asks the owner's shell where their programs are, which takes a while, and says it in an order.
  let found;
  const ready = app && process.env.KESTREL_PATH === 'later' ? new Promise(go => { found = go; setTimeout(go, 9_000).unref(); }) : undefined;
  delete process.env.KESTREL_PATH;
  const engines = {
    claude: new Accounts(claudeAccounts, options => new Claude(options)),
    codex: new Accounts(codexAccounts, options => new Codex(options)),
    antigravity: new Accounts(antigravityAccounts, options => new Antigravity(options)),
  };
  const sign = signIns(engines);
  const door = new Door(key), log = app ? line => tell({ log: line }) : line => console.log(new Date().toLocaleTimeString(), line);
  const used = () => { if (app) tell({ used: true }); };
  // The door that faces the internet. The same `door`, so a question used at one can't be used again at the other.
  let outer, server;
  const handoff = handoffBroker(folder, { hasDevices: () => devices.list().length > 0, log: line => log(`handoff: ${line}`) });
  const openOuter = (at = 0) => outer ??= new Promise((go, no) => {
    const facing = serve(key, engines, { log: line => log(`away: ${line}`), used, away: () => reach.told(), outside: true, door, memory, handoff, skills, devices, ready });
    facing.on('error', error => { outer = undefined; no(error); });
    facing.listen(at, '127.0.0.1', () => go(facing.address().port));
  });
  // AWAY is set by Tools/anywhere.sh, which then looks after the address and hands on to AWAY_PORT.
  const fixed = process.env.AWAY || '';
  const reach = awayAddress(folder, { open: openOuter, fixed, changed: now => { log(`away: ${now.state}`); if (['on', 'off'].includes(now.state)) server?.renew(); if (app) tell({ away: now }); } });
  const memory = sharedMemory(folder, () => ({ host: address(), away: reach.name() }));
  // A second computer hands on what its phones learned to the one with the main copy.
  const skills = new SkillStore(folder, { changed: () => peer.soon() }), peer = new Peer(folder, skills, { log });
  const link = () => {
    const at = shown() ?? address(), away = reach.name();
    if (!at) throw new Error('network');
    return `mobiledive://mac?h=${encodeURIComponent(at)}&p=${port}&k=${devices.code().key}&i=${key.toString('base64url')}${away ? `&a=${encodeURIComponent(away)}` : ''}`;
  };
  server = serve(key, engines, { log, used, away: () => reach.told(), door, memory, handoff, skills, devices, link, reach, sign, ready });
  if (fixed) {
    const at = Number(process.env.AWAY_PORT || port + 1);
    openOuter(at).catch(error => { console.error(`Away port ${at}: ${error.message}`); process.exit(1); });
  }
  const showLink = () => {
    const once = 'It works once, for ten minutes. Run this again for another device.';
    if (process.argv.includes('--copy')) { execFileSync(windows ? 'clip' : 'pbcopy', { input: link() }); console.log(`The link is on your clipboard. On the iPhone or iPad, open Your AI, Your computer, and paste it. ${once}`); }
    else console.log(`Paste this on the iPhone or iPad, under Your AI, Your computer. ${once}\n\n${link()}`);
    console.log('');
  };
  server.on('error', error => {
    // The one that is running reads the same file, so it takes a code made here.
    if (error.code === 'EADDRINUSE' && !app && !process.argv.includes('--quiet')) { console.log('Kestrel is already running on this computer.\n'); showLink(); process.exit(0); }
    fail(error.code === 'EADDRINUSE' ? 'port' : 'service', error.code === 'EADDRINUSE' ? `Port ${port} is in use. Is the bridge already running?` : error.message);
  });
  server.listen(port, () => {
    announce(key, port);
    reach.resume();
    if (app) {
      tell({ ready: true, tag: tag(key), port });
      tellDevices(devices.list());
      tell({ away: reach.now() });
      return;
    }
    console.log('Ready. Keep this window open.\n');
    if (!process.argv.includes('--quiet')) showLink();
  });
  const end = () => { reach.close(); sign.close(); peer.close(); skills.close(); Object.values(engines).forEach(e => e.close()); process.exit(0); };
  for (const sign of ['SIGINT', 'SIGTERM']) process.on(sign, end);
  // It never outlives the app that started it.
  if (app) {
    let late;
    const orders = {
      code: () => {
        tell({ link: link() });
        clearTimeout(late);
        late = setTimeout(() => tell({ link: null }), Math.max(0, devices.code().until - Date.now())).unref();
      },
      remove: ask => devices.remove(ask.id),
      path: ask => { if (typeof ask.path === 'string' && ask.path) process.env.PATH = ask.path; found?.(); },
      away: ask => reach.set(ask.on === true),
    };
    createInterface({ input: process.stdin }).on('line', line => {
      let ask;
      try { ask = JSON.parse(line); } catch { return; }
      if (!Object.hasOwn(orders, ask?.do ?? '')) return;
      try { orders[ask.do](ask); } catch (error) { tell({ trouble: error.message === 'network' ? 'network' : 'service' }); }
    }).on('close', end);
    process.stdin.on('error', end);
    process.stdout.on('error', end);
  }
}
