// Lets a second computer keep its skills in step with the one that has the main
// copy, over the same sealed link an iPhone uses. Its owner pastes the link that
// the main computer shows, once.
import { randomUUID } from 'node:crypto';
import { connect } from 'node:net';
import { readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { hostname } from 'node:os';
import { join } from 'node:path';
import { connect as secure } from 'node:tls';
import { close, open } from './seal.mjs';

/** The parts of a link that Kestrel shows for pairing. */
export function linked(words) {
  let url;
  try { url = new URL(String(words).trim()); } catch { throw new Error('link'); }
  const get = name => url.searchParams.get(name) ?? '';
  const port = Number(get('p')), key = Buffer.from(get('k'), 'base64url'), main = Buffer.from(get('i'), 'base64url');
  if (url.protocol !== 'mobiledive:' || !/^[\w.:-]{1,253}$/.test(get('h')) || !(port > 0 && port < 65536) || key.length !== 32 || main.length !== 32) throw new Error('link');
  return { host: get('h'), port, key: get('k'), main: get('i'), away: get('a') || undefined };
}
/** One question, over one connection. */
function through(pair, kind, words, away, patience) {
  return new Promise((go, no) => {
    const [name, port] = away ? pair.away.split(':') : [];
    const socket = away ? secure({ host: name, port: Number(port || 443), servername: name }) : connect({ host: pair.host, port: pair.port });
    const key = Buffer.from(pair.key, 'base64url'), main = Buffer.from(pair.main, 'base64url'), id = randomUUID();
    let rest = '', greeted = false, index = 0, said = '';
    const end = (error, value) => { socket.destroy(); error ? no(error) : go(value); };
    socket.setTimeout(patience, () => end(new Error('unreachable')));
    socket.on('error', () => end(new Error('unreachable')));
    socket.on('close', () => end(new Error('unreachable')));
    socket.setEncoding('utf8');
    socket.on('data', chunk => {
      rest += chunk;
      if (rest.length > 16_000_000) return end(new Error('service'));
      for (let at; (at = rest.indexOf('\n')) >= 0;) {
        const line = rest.slice(0, at);
        rest = rest.slice(at + 1);
        try {
          if (!greeted) {
            // Only the computer that made the link can say this.
            open(line, main, 'here');
            greeted = true;
            socket.write(close(Buffer.from(JSON.stringify({ id, at: Date.now() / 1000, kind, messages: [{ owner: true, text: words }] })), key, 'ask') + '\n');
            continue;
          }
          const answer = JSON.parse(open(line, key, `${id}:${index++}`));
          if (answer.error) return end(new Error(answer.error));
          if (typeof answer.text === 'string') said += answer.text;
          if (answer.done) return end(null, said);
        } catch { return end(new Error('key')); }
      }
    });
  });
}
async function ask(pair, kind, words, patience) {
  try { return await through(pair, kind, words, false, patience); } catch (error) {
    if (error.message !== 'unreachable' || !pair.away) throw error;
    return through(pair, kind, words, true, patience);
  }
}

export class Peer {
  constructor(folder, store, { patience = 8000, every = 10 * 60_000, log = () => {} } = {}) {
    Object.assign(this, { file: join(folder, 'main-computer.json'), store, patience, log });
    this.timer = setInterval(() => this.soon(0), every);
    this.timer.unref();
  }
  load() { try { return JSON.parse(readFileSync(this.file, 'utf8')); } catch (error) { if (error.code === 'ENOENT') return null; throw error; } }
  save(pair) {
    writeFileSync(`${this.file}.new`, JSON.stringify(pair), { mode: 0o600 });
    renameSync(`${this.file}.new`, this.file);
  }
  get state() { const pair = this.load(); return { linked: !!pair, at: pair?.synced ?? 0, trouble: this.trouble ?? '' }; }
  async link(words) {
    const pair = linked(words);
    pair.key = await ask(pair, 'pair', JSON.stringify({ id: randomUUID(), name: hostname() }), this.patience);
    if (Buffer.from(pair.key, 'base64url').length !== 32) throw new Error('key');
    this.save(pair);
    await this.sync();
    return this.state;
  }
  unlink() { rmSync(this.file, { force: true }); this.trouble = ''; return this.state; }
  /** Several changes close together go in one exchange. */
  soon(wait = 1500) {
    if (this.waiting) return;
    this.waiting = setTimeout(() => { this.waiting = undefined; this.sync().catch(error => this.log(`skills: ${error.message}`)); }, wait);
    this.waiting.unref();
  }
  sync() { return this.running ??= this.exchange().finally(() => { this.running = undefined; }); }
  async exchange() {
    let pair = this.load();
    if (!pair || !this.store.on) return false;
    try {
      // `sent` is how far their copy has ours, and `since` how far ours has theirs.
      for (let turn = 0; turn < 50; turn++) {
        const mine = this.store.since(pair.sent ?? 0);
        const reply = JSON.parse(await ask(pair, 'skills', JSON.stringify({ hub: pair.hub, since: pair.since ?? 0, put: mine.list }), this.patience));
        if (!reply.on) { this.trouble = 'off'; return false; }
        // Another main copy than last time has none of ours.
        const fresh = pair.hub !== reply.hub;
        this.store.put(reply.list);
        pair = { ...pair, hub: reply.hub, since: reply.now, sent: fresh && pair.hub ? 0 : mine.now, synced: Date.now() };
        // It may have been taken off meanwhile.
        if (!this.load()) return false;
        this.save(pair);
        if (!reply.more && !mine.more && !(fresh && pair.sent === 0) && this.store.since(pair.sent).list.length === 0) break;
      }
      this.trouble = '';
      return true;
    } catch (error) { this.trouble = error.message; throw error; }
  }
  close() { clearInterval(this.timer); clearTimeout(this.waiting); }
}
