// Runs the same build in four setups. It sits between the app and the model, takes out what a
// setup doesn't have, and writes down what each plan took.
//   node arms.mjs <port> <log>   POST /plan?setup=both&task=mac-01&worker=0
import { appendFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { Claude } from '../../Bridge/claude.mjs';

export const setups = { baseline: {}, controls: { controls: true }, guides: { guides: true }, both: { controls: true, guides: true } };

const swap = (text, pairs) => pairs.reduce((all, [from, to]) => all.replace(from, to), text);
// What main says in these places.
const withoutNumbers = [
  [/^(\s*)\{"do":"tap","n":12,"on":"Appearance"\}.*\n\s*\{"do":"tap","on":"share icon".*$/m, '$1{"do":"tap","on":"Appearance","at":[500,412]}  "on": exact text or icon name; "at": 0–1000 center on this picture.'],
  [/^(\s*)\{"do":"click","n":12,"on":"Save"\}.*$/m, '$1{"do":"click","on":"Save","at":[500,412]}  "on": exact label/text; "at": 0–1000 center on this picture; optional "kind":"left"|"right"|"double" (default "left").'],
  [/Use "n" and "at" only for the current picture; on unseen (pages|screens) omit both and use/, 'Use "at" only for the current picture; on unseen $1 omit "at" and use'],
  [/ The list of controls is an aid to the picture[^\n]*?isn't listed\./, ''],
];
const withoutGuides = [
  [/ An (x-apple\.systempreferences|ms-settings): address from a guide opens that page of (System )?Settings\./, ''],
  [' a skill that worked here, then a guide, then your own memory', ' a skill that worked here, then your own memory'],
  [/\n[^\n]*Guides are short notes on where things are[^\n]*/, ''],
];
/** The rules and messages as this setup would have them. Throws when something of the rest is left. */
export function dress(name, { rules, messages }) {
  const has = setups[name]; if (!has) throw new Error(`No setup ${name}`);
  let said = messages.map(m => m.owner ? { ...m } : m);
  if (!has.controls && !has.guides) rules = rules.replace(/\n[ \t]*WHAT TO GO BY\n[^]*?Guides are short notes[^\n]*\n?/, '');
  if (!has.controls) {
    rules = swap(rules, withoutNumbers);
    for (const m of said) if (m.owner) m.text = m.text.replace(/\nCONTROLS ON THIS PICTURE[^]*$/, '').replace('compare the picture and its list of controls with', 'compare the picture with');
  }
  if (!has.guides) {
    rules = swap(rules, withoutGuides);
    for (const m of said) if (m.owner) m.text = m.text.replace(/(^|\n)From the guide to [^\n]*:(\n- [^\n]*)+\n?/g, '$1');
  }
  const all = rules + '\n' + said.filter(m => m.owner).map(m => m.text).join('\n');
  if (!has.controls && /"n":|"n" |list of controls|CONTROLS ON/.test(all)) throw new Error(`${name} still has the controls`);
  if (!has.guides && /from a guide|a guide,|Guides are|From the guide/.test(all)) throw new Error(`${name} still has the guides`);
  return { rules, messages: said };
}

/** What the last plan came to, as the app tells the next one. */
export function trouble(text) {
  const count = pattern => (text.match(pattern) ?? []).length;
  return { notDone: count(/: NOT DONE/g), unconfirmed: count(/: SENT, NOT CONFIRMED/g), noEffect: count(/Nothing on the screen changed after it/g) };
}

/** Claude Code as the app uses it, with a meter on every plan. */
export class Arms extends Claude {
  constructor(log, tag = () => ({}), options) { super(options); this.log = log; this.tag = tag; this.open = new Set(); }
  // What is kept ready has to be what will be asked for.
  warm(ask = {}) { if (ask.rules) super.warm({ ...ask, rules: dress(this.tag(ask).setup, { rules: ask.rules, messages: [] }).rules }); }
  // One spare rather than two: several of these run at once.
  refill(rules, model, effort, wanted = JSON.stringify([rules, model, effort ?? null])) {
    const same = this.spares.filter(p => p.alive && p.for === wanted);
    for (const p of this.spares) if (p !== same[0]) p.kill();
    this.spares = this.closed ? [] : [same[0] ?? this.start(rules, model, effort)];
  }
  start(...args) {
    const proc = super.start(...args); let rest = '';
    proc.child.stdout.on('data', piece => {
      const lines = (rest + piece).split('\n'); rest = lines.pop();
      for (const line of lines) {
        if (!line.includes('"usage"') || !proc.meter) continue;
        let event; try { event = JSON.parse(line); } catch { continue; }
        const inner = event.type === 'stream_event' ? event.event : null, turn = proc.meter;
        if (inner?.type === 'message_start') { const u = inner.message.usage; turn.input = u.input_tokens; turn.cacheWrite = u.cache_creation_input_tokens ?? 0; turn.cacheRead = u.cache_read_input_tokens ?? 0; }
        if (inner?.type === 'message_delta' && inner.usage) { turn.output = inner.usage.output_tokens; this.write(turn); }
      }
    });
    return proc;
  }
  async *runTurn(proc, ...rest) { proc.meter = this.turn; return yield* super.runTurn(proc, ...rest); }
  /** A plan that was cut off never says what it cost, so its length stands in. */
  write(turn) {
    if (!this.open.delete(turn)) return;
    const { text, ...kept } = turn;
    if (kept.output === undefined) { kept.output = Math.ceil(text.length / 3.5); kept.estimated = true; }
    this.log(kept);
  }
  async *plan(ask, signal) {
    const tag = this.tag(ask), began = Date.now();
    if (ask.rules.startsWith('You keep the skill notes')) return;
    const dressed = dress(tag.setup, ask), turn = { ...tag, at: began, ...trouble(ask.messages.at(-1).text), chars: dressed.rules.length + dressed.messages.reduce((n, m) => n + m.text.length, 0), text: '' };
    this.turn = turn; this.open.add(turn);
    try {
      for await (const piece of super.plan({ ...ask, ...dressed }, signal)) {
        turn.text += piece; turn.firstWord ??= Date.now() - began;
        if (turn.text.includes('\n')) turn.firstLine ??= Date.now() - began;
        yield piece;
      }
    } catch (error) { turn.error = error.message; throw error; }
    finally { turn.total = Date.now() - began; turn.firstLine ??= turn.total; setTimeout(() => this.write(turn), 2500); }
  }
  flush() { for (const turn of [...this.open]) this.write(turn); }
}

if (process.argv[1] === new URL(import.meta.url).pathname) {
  const [port, file] = process.argv.slice(2), workers = new Map();
  const server = createServer(async (ask, answer) => {
    const url = new URL(ask.url, 'http://x'), q = Object.fromEntries(url.searchParams), stop = new AbortController();
    let body = ''; for await (const piece of ask) body += piece;
    answer.on('close', () => stop.abort());
    const worker = workers.get(q.worker) ?? new Arms(line => appendFileSync(file, JSON.stringify(line) + '\n')); workers.set(q.worker, worker);
    worker.tag = () => ({ setup: q.setup, task: q.task });
    try {
      for await (const piece of worker.plan(JSON.parse(body), stop.signal)) answer.write(piece);
      answer.end();
    } catch (error) { console.error(q.task, error.message); answer.headersSent ? answer.destroy() : answer.writeHead(500).end(error.message); }
  }).listen(Number(port), '127.0.0.1', () => console.log('ready'));
  process.on('SIGTERM', () => { for (const w of workers.values()) { w.flush(); w.close(); } server.close(); process.exit(0); });
}
