import { createHash } from "node:crypto";
// Claude Code as its owner installed and signed in to it. No tools, no settings,
// no saved sessions: it only gets to write a plan.
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { tmpdir } from 'node:os';
import { claudeEnv } from './accounts.mjs';

// Raise only an explicit low setting, and only to a level the model advertises.
// Unknown defaults may already be higher. Metadata mustn't hold up a plan.
export async function raised(effort, levels) {
  if (!['none', 'minimal', 'low'].includes(effort)) return effort;
  let timer;
  try {
    const available = await Promise.race([levels(), new Promise(resolve => { timer = setTimeout(resolve, 1500); })]);
    return ['medium', 'high'].find(level => available?.includes(level)) ?? effort;
  } catch { return effort; }
  finally { clearTimeout(timer); }
}

const POOL = 2, MAX_SESSIONS = 2, SESSION_TTL = 5 * 60_000;

/** Keeps warm processes ready and reuses a live streaming process across turns of one call. */
export class Claude {
  spares = []; sessions = new Map(); closed = false;
  /** `config` is the folder of another account. Without it, the usual one. */
  constructor({ command = process.env.CLAUDE_BIN || 'claude', config } = {}) { this.command = command; this.config = config; }

  start(rules, model, effort, fast = false) {
    const args = ['-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose', '--include-partial-messages',
      '--model', model, '--tools', '', '--strict-mcp-config', '--setting-sources', '', '--no-session-persistence', '--system-prompt', rules];
    if (effort) args.push('--effort', effort);
    if (fast) args.push('--settings', '{"fastMode":true}');
    const child = spawn(this.command, args, { cwd: tmpdir(), env: claudeEnv(this.config), stdio: ['pipe', 'pipe', 'ignore'] });
    const proc = {
      child,
      for: JSON.stringify([rules, model, effort ?? null, Boolean(fast)]),
      alive: true,
      turn: null,
      draining: null,
      resolveDrain: null,
      kill() { this.alive = false; this.child.kill(); },
    };
    const gone = () => {
      proc.alive = false;
      proc.turn?.onExit();
      if (proc.resolveDrain) { proc.resolveDrain(false); proc.resolveDrain = null; proc.draining = null; }
    };
    child.on('error', gone);
    child.on('exit', gone);
    child.stdin.on('error', () => {});
    createInterface({ input: child.stdout }).on('line', line => {
      let event;
      try { event = JSON.parse(line); } catch { return; }
      if (event.type === 'stream_event') {
        const inner = event.event;
        if (inner?.type === 'content_block_delta' && inner.delta?.type === 'text_delta') proc.turn?.onText(inner.delta.text);
        if (inner?.type === 'message_stop') proc.turn?.onStop();
      } else if (event.type === 'result') {
        const raw = event.result ?? event.subtype;
        const error = event.is_error || event.subtype !== 'success' ? Object.assign(new Error(reason(raw)), { fast: Boolean(fast) && /fast[\s_-]*mode|extra[\s_-]*usage/i.test(String(raw ?? '')) }) : null;
        if (proc.turn) proc.turn.onResult(error);
        else if (proc.resolveDrain) { proc.resolveDrain(!error); proc.resolveDrain = null; proc.draining = null; }
      }
    });
    return proc;
  }
  /** Pre-warm two processes for the active rules/model while keeping one warm spare for a second device (e.g. Mac <-> iPhone handoff). */
  warm({ rules, model, effort, fast = false } = {}) {
    if (this.closed || !rules || !model) return;
    const quick = Boolean(fast);
    const wanted = JSON.stringify([rules, model, effort ?? null, quick]);
    this.refill(rules, model, effort, quick, wanted);
  }
  refill(rules, model, effort, fast = false, wanted = JSON.stringify([rules, model, effort ?? null, Boolean(fast)])) {
    if (this.closed || !rules || !model) return;
    const quick = Boolean(fast);
    const active = [];
    const others = [];
    let secondaryKey = null;
    for (const p of this.spares) {
      if (!p.alive) { p.kill(); continue; }
      if (p.for === wanted) {
        active.push(p);
      } else if (secondaryKey === null || p.for === secondaryKey) {
        if (others.length < 1) { secondaryKey = p.for; others.push(p); }
        else p.kill();
      } else {
        p.kill();
      }
    }
    while (active.length < POOL) active.push(this.start(rules, model, effort, quick));
    this.spares = [...active, ...others];
  }
  takeSpare(rules, model, effort, fast = false) {
    const quick = Boolean(fast);
    const wanted = JSON.stringify([rules, model, effort ?? null, quick]);
    let chosen = null;
    const kept = [];
    for (const p of this.spares) {
      if (!p.alive) { p.kill(); continue; }
      if (p.for === wanted && !chosen) chosen = p;
      else kept.push(p);
    }
    this.spares = kept;
    chosen ??= this.start(rules, model, effort, quick);
    if (!this.closed) this.refill(rules, model, effort, quick, wanted);
    return chosen;
  }
  pruneSessions() {
    const now = Date.now();
    for (const [id, entry] of this.sessions) {
      if (!entry.proc.alive || now - entry.at > SESSION_TTL) { entry.proc.kill(); this.sessions.delete(id); }
    }
    while (this.sessions.size > MAX_SESSIONS) {
      const oldest = this.sessions.keys().next().value;
      this.sessions.get(oldest)?.proc.kill();
      this.sessions.delete(oldest);
    }
  }
  /** Every version this account may use, as Claude Code itself lists them. The short names always mean the newest one. */
  async choices() {
    if (this._choicesCache && Date.now() - this._choicesCache.at < 60_000) return this._choicesCache.list;
    const found = named(await this.ask());
    const efforts = ['low', 'medium', 'high', 'xhigh', 'max'];
    const list = found.length ? found : [['opus', 'Opus', false], ['sonnet', 'Sonnet', false], ['fable', 'Fable', true], ['haiku', 'Haiku', false]].map(([id, name, fast]) => ({ id, name, efforts, ...(fast ? { fast: true } : {}) }));
    this._choicesCache = { at: Date.now(), list, fallback: !found.length };
    return list;
  }
  /** Its answer to a hello, before any question to a model. Nothing if it is too old to say. */
  ask() {
    return new Promise((yes, no) => {
      const child = spawn(this.command, ['-p', '--input-format', 'stream-json', '--output-format', 'stream-json', '--verbose',
        '--tools', '', '--strict-mcp-config', '--setting-sources', '', '--no-session-persistence'],
        { cwd: tmpdir(), env: claudeEnv(this.config), stdio: ['pipe', 'pipe', 'ignore'] });
      const end = models => { clearTimeout(timer); child.kill(); yes(models); };
      const timer = setTimeout(end, 5_000);
      child.on('error', error => { clearTimeout(timer); no(error); });
      child.on('exit', () => end());
      child.stdin.on('error', () => {});
      createInterface({ input: child.stdout }).on('line', line => {
        try { const event = JSON.parse(line); if (event.type === 'control_response') end(event.response?.response?.models); } catch {}
      });
      child.stdin.write(JSON.stringify({ type: 'control_request', request_id: 'models', request: { subtype: 'initialize' } }) + '\n');
    });
  }
  async *runTurn(proc, parts, signal, keepOpen) {
    if (!proc.alive) throw new Error('service');
    const queue = [];
    let wake = () => {}, over = false, failure = null, any = false, gotResult = false, resultError = null, full = '';
    let cancelled = false;
    const finish = error => { if (over) return; over = true; failure = error; wake(); };
    proc.turn = {
      onText: text => {
        if (over) return;
        any = true; full += text; queue.push(text);
        // The phone hangs up at this step. The rest is drained here, so the process lives on.
        const cut = ending(full);
        if (cut) { full = cut; finish(null); } else wake();
      },
      onStop: () => { if (any) finish(null); },
      onResult: error => { gotResult = true; if (error) resultError = error; finish(error); },
      onExit: () => finish(!any && !signal.aborted ? new Error('service') : null),
    };
    const stop = () => { if (over) return; cancelled = true; proc.kill(); finish(null); };
    signal.addEventListener('abort', stop, { once: true });
    try {
      const payload = JSON.stringify({ type: 'user', message: { role: 'user', content: parts } }) + '\n';
      if (keepOpen) proc.child.stdin.write(payload); else proc.child.stdin.end(payload);
      while (true) {
        while (queue.length) yield queue.shift();
        if (over) { if (failure) throw failure; break; }
        await new Promise(go => { wake = go; });
      }
      if (!any && !cancelled) throw new Error('service');
      if (keepOpen && proc.alive && !cancelled && !gotResult) {
        proc.draining = new Promise(go => { proc.resolveDrain = go; });
      }
      return { full, reusable: Boolean(keepOpen && proc.alive && !cancelled && !failure && !resultError && full.length > 0) };
    } finally {
      signal.removeEventListener('abort', stop);
      proc.turn = null;
    }
  }
  async *plan({ rules, messages, model, effort, session, harder, fast = false }, signal) {
    if (signal.aborted) return;
    let quick = Boolean(fast);
    let wanted = JSON.stringify([rules, model, effort ?? null, quick]);
    this.pruneSessions();

    const prev = session ? this.sessions.get(session) : null;
    // --effort is process-wide. Leave both the pool and the live conversation
    // alone. Catch the latter up with the missing exchange on its next turn.
    if (harder) {
      const level = await raised(effort, async () => {
        const list = this._choicesCache?.list ?? await this.choices();
        if (!this._choicesCache?.fallback) return list.find(m => m.id === model)?.efforts;
      });
      if (signal.aborted || this.closed) return;
      if (level !== effort) {
        let yielded = false;
        const runHarder = async function*(self, useFast) {
          const proc = self.start(rules, model, level, useFast);
          try {
            const gen = self.runTurn(proc, content(messages), signal, false);
            let step;
            while (!(step = await gen.next()).done) { yielded = true; yield step.value; }
            return step.value.full;
          } finally { proc.kill(); }
        };
        let full;
        try {
          const gen = runHarder(this, quick);
          let step;
          while (!(step = await gen.next()).done) yield step.value;
          full = step.value;
        } catch (error) {
          if (quick && !yielded && !signal.aborted && error.fast) {
            const gen = runHarder(this, false);
            let step;
            while (!(step = await gen.next()).done) yield step.value;
            full = step.value;
          } else throw error;
        }
        if (prev && this.sessions.get(session) === prev && prev.for === wanted &&
            isContinuation(prev.messages, prev.reply, messages) && full && !signal.aborted) {
          prev.messages = stripImages(messages);
          prev.pending = [...(prev.pending ?? []), prev.messages.at(-1), { owner: false, text: full }];
          prev.reply = full;
          prev.screen = null;
        }
        return;
      }
    }
    if (prev) this.sessions.delete(session);
    if (prev) {
      let usable = prev.proc.alive && prev.for === wanted && isContinuation(prev.messages, prev.reply, messages);
      if (usable && prev.proc.draining) {
        usable = await waitDrain(prev.proc.draining, signal);
      }
      if (usable && prev.proc.alive && !signal.aborted) {
        let yielded = false;
        try {
          const last = messages.at(-1);
          const screen = continuationScreen(last, prev.screen);
          const gen = this.runTurn(prev.proc, prev.pending ? content([...prev.pending, last]) : deltaContent(screen.message), signal, true);
          let step;
          while (!(step = await gen.next()).done) { yielded = true; yield step.value; }
          const { full, reusable } = step.value;
          if (reusable && !this.closed) {
            this.sessions.set(session, { proc: prev.proc, for: wanted, messages: stripImages(messages), reply: full, screen: screen.id, at: Date.now() });
            this.pruneSessions();
          } else prev.proc.kill();
          this.warm({ rules, model, effort, fast: quick });
          return;
        } catch (error) {
          prev.proc.kill();
          if (yielded || signal.aborted) throw error;
          if (quick && error.fast) { quick = false; wanted = JSON.stringify([rules, model, effort ?? null, false]); }
          // Reused process exited before emitting any token: transparently fall back to a warm spare.
        }
      } else {
        prev.proc.kill();
      }
    }

    for (let attempt = 0; attempt < 2; attempt++) {
      const proc = this.takeSpare(rules, model, effort, quick);
      const keepOpen = Boolean(session);
      let kept = false, yielded = false;
      try {
        const gen = this.runTurn(proc, content(messages), signal, keepOpen);
        let step;
        while (!(step = await gen.next()).done) { yielded = true; yield step.value; }
        const { full, reusable } = step.value;
        if (reusable && session && !this.closed) {
          this.sessions.set(session, { proc, for: wanted, messages: stripImages(messages), reply: full, screen: continuationScreen(messages.at(-1)).id, at: Date.now() });
          this.pruneSessions();
          kept = true;
        }
        return;
      } catch (error) {
        if (quick && !yielded && !signal.aborted && error.fast) {
          quick = false;
          wanted = JSON.stringify([rules, model, effort ?? null, false]);
          continue;
        }
        throw error;
      } finally {
        if (!kept) proc.kill();
      }
    }
  }
  close() {
    this.closed = true;
    for (const p of this.spares) p.kill();
    this.spares = [];
    for (const entry of this.sessions.values()) entry.proc.kill();
    this.sessions.clear();
  }
}

/** Claude Code's list as the phone shows it. "Default" is one of the others under another name. */
export function named(models) {
  if (!Array.isArray(models)) return [];
  return models.filter(m => m?.value && m.value !== 'default' && /^[\w.:-]+$/.test(m.value))
    .map(m => ({ id: m.value, name: String(m.displayName || m.value), efforts: m.supportsEffort ? m.supportedEffortLevels ?? [] : [], ...(m.supportsFastMode ? { fast: true } : {}) }));
}

export function waitDrain(draining, signal) {
  return new Promise(resolve => {
    if (signal.aborted) return resolve(false);
    let done = false;
    const finish = ok => { if (done) return; done = true; clearTimeout(timer); signal.removeEventListener('abort', onAbort); resolve(ok); };
    const onAbort = () => finish(false);
    const timer = setTimeout(() => finish(false), 2_000);
    timer.unref?.();
    signal.addEventListener('abort', onAbort, { once: true });
    draining.then(ok => finish(Boolean(ok)), () => finish(false));
  });
}

/** Converts raw binary JPEG Buffer (v2 framing) or legacy base64 string to base64. */
export function imageBase64(image) {
  if (!image) return null;
  return Buffer.isBuffer(image) ? image.toString('base64') : String(image);
}

/** Compare exact image bytes only inside a confirmed continuing session.
 * A fresh or retried session always gets the original image. */
export function continuationScreen(last, previous) {
  const image = last?.image;
  if (!image) return { message: last, id: null };
  const id = createHash('sha256').update(Buffer.isBuffer(image) ? image : Buffer.from(image, 'base64')).digest('hex');
  if (id !== previous) return { message: last, id };
  return { message: { ...last, image: null, text: last.text + '\nThe screen is unchanged from the last image.' }, id };
}
/** Single-message payload when continuing an existing live session. */
export function deltaContent(last) {
  const parts = [];
  const data = imageBase64(last.image);
  if (data) parts.push({ type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data } });
  parts.push({ type: 'text', text: last.text });
  return parts;
}
/** The command line takes one message, so what came before is told in it. */
export function content(messages) {
  const last = messages.at(-1), before = messages.slice(0, -1);
  const parts = [];
  const data = imageBase64(last.image);
  if (data) parts.push({ type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data } });
  parts.push({ type: 'text', text: flat(before) + last.text });
  return parts;
}
export function flat(before) {
  if (!before.length) return '';
  return 'EARLIER IN THIS CALL\n' + before.map(m => (m.owner ? '' : 'Your plan:\n') + m.text).join('\n\n') + '\n\nNOW\n';
}
export function stripImages(messages) {
  return messages.map(({ owner, text }) => ({ owner: !!owner, text: String(text ?? '') }));
}
/** The list of controls goes with its picture only, so the app leaves it out of what was said before. */
function normUser(text) {
  return String(text ?? '').replace(/\r\n/g, '\n').replace(/\nCONTROLS ON THIS PICTURE[^]*$/, '').replace(/\nThe screen now:\s*$/, '').trim();
}
function normAssistant(text) {
  return String(text ?? '')
    .replace(/\r\n/g, '\n')
    .split('\n')
    .map(l => l.trim())
    // The phone keeps steps only, not a sentence around them.
    .filter(l => l.startsWith('{'))
    .join('\n');
}
function sameMessage(a, b) {
  if (Boolean(a.owner) !== Boolean(b.owner)) return false;
  return a.owner ? normUser(a.text) === normUser(b.text) : normAssistant(a.text) === normAssistant(b.text);
}
const last = new Set(['look', 'done', 'answer', 'ask', 'ignore', 'hangup']);
/** The answer up to the step that ends a plan, once that step is whole. The phone reads no further. */
export function ending(full) {
  let at = 0;
  while (at < full.length) {
    const next = full.indexOf('\n', at), end = next < 0 ? full.length : next, line = full.slice(at, end).trim();
    if (line.startsWith('{') && line.endsWith('}')) { try { if (last.has(JSON.parse(line).do)) return full.slice(0, end); } catch {} }
    at = end + 1;
  }
  return null;
}
/**
 * True iff `next` extends `prev` + `prevReply` by exactly one new owner turn,
 * OR is the exact `ModelTurn.shortened` compacted continuation of `prev` + `prevReply`
 * (preserving live KV-cache sessions across client-side history compaction!).
 */
export function isContinuation(prev, prevReply, next) {
  if (!Array.isArray(prev) || !Array.isArray(next) || next.length < 3) return false;
  if (!next.at(-1)?.owner || next.at(-2)?.owner) return false;
  const expected = normAssistant(prevReply), got = normAssistant(next.at(-2).text);
  if (!expected || got !== expected) return false;

  // Fast path: uncompacted exact prefix extension.
  if (next.length === prev.length + 2) {
    for (let i = 0; i < prev.length; i++) {
      if (!sameMessage(next[i], prev[i])) return false;
    }
    return true;
  }

  // Compaction path: `ModelTurn.shortened` triggers when history > 60 and keeps the
  // trailing ~38-40 messages (optionally prefixed with `[request, {"do":"look"}]`).
  // The live bridge session already holds the full prefix in KV cache, so continuing
  // with only the new delta turn preserves 100% automatic prefix caching.
  if (prev.length >= 59 && next.length < prev.length + 2 && next.length >= 22) {
    const body = next.slice(0, -2);
    // Check optional pinned `[request, {"do":"look"}]` header.
    let tailStart = 0;
    if (body.length >= 20 && body[0].owner && !body[1].owner && normAssistant(body[1].text) === '{"do":"look"}') {
      const keptReq = prev.some(m => m.owner && normUser(m.text) === normUser(body[0].text));
      if (keptReq) tailStart = 2;
    }
    const keptTail = body.slice(tailStart);
    if (keptTail.length >= 18 && keptTail.length <= prev.length) {
      const prevTail = prev.slice(prev.length - keptTail.length);
      for (let i = 0; i < keptTail.length; i++) {
        if (!sameMessage(keptTail[i], prevTail[i])) return false;
      }
      return true;
    }
  }
  return false;
}
export function reason(words) {
  const text = String(words).toLowerCase();
  if (/limit|quota|credit/.test(text)) return 'allowance';
  if (/log ?in|auth|api key|sign/.test(text)) return 'key';
  if (/overload|busy|529|503/.test(text)) return 'busy';
  if (/model/.test(text)) return 'model';
  return 'service';
}
