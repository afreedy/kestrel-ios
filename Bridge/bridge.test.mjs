// Offline. The engines are stand-ins, so nobody's allowance is used.
import { Antigravity, group } from './antigravity.mjs';
import { raised, Claude, content, continuationScreen, ending, isContinuation, named, reason } from './claude.mjs';
import { brief, Codex, lean, lump, newest, servers } from './codex.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import { connect, createServer } from 'node:net';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';
import { randomUUID } from 'node:crypto';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  close, open, closeRaw, openRaw, Door,
  encodeFrame, packRequestPayload, FRAME_MAGIC, FRAME_HEADER_LEN, FRAME_REQUEST, FRAME_DATA, FRAME_CANCEL,
} from './seal.mjs';
import { address, serve, tag } from './mac.mjs';
import { codeLife, pairedDevices } from './devices.mjs';
import { createInterface } from 'node:readline';

// The stand-ins for the AI programs are scripts that start with #!, which Windows can't run.
const unixOnly = { skip: process.platform === 'win32' && 'the stand-in programs need macOS or Linux' };

const key = Buffer.alloc(32, 5);
const question = (more = {}, id = randomUUID()) => ({ kind: 'plan', id, at: Math.floor(Date.now() / 1000), model: 'fake:one', rules: 'r', messages: [{ owner: true, text: 'hi' }], ...more });
const engines = {
  fake: { async *plan({ model, harder, fast }) { if (harder) yield "raised"; if (fast) yield "fast"; if (model === 'broke') throw new Error('allowance'); if (model === 'odd') throw new Error('a private sentence'); yield 'a'; yield 'b'; }, choices: async () => [{ id: 'one', name: 'One', efforts: ['low'] }] },
  slow: { async *plan(_, signal) { yield 'x'; await new Promise(go => signal.addEventListener('abort', go)); engines.stopped = true; } },
};
async function ask(port, line, id, own = key) {
  return new Promise(done => {
    let all = '';
    const link = connect(port, '127.0.0.1', () => link.write(line + '\n'));
    link.on('data', data => { all += data; }); link.on('error', () => {});
    link.on('close', () => done(all.split('\n').filter(Boolean).slice(1).map((l, i) => JSON.parse(open(l, own, `${id}:${i}`)))));
  });
}

function makeFakeBin(dir, name, source) {
  const file = join(dir, name);
  writeFileSync(file, `#!/usr/bin/env node\n${source}\n`, { mode: 0o755 });
  chmodSync(file, 0o755);
  return file;
}

test('unknown and higher effort settings survive recovery', async () => {
  for (const effort of [undefined, 'medium', 'high', 'xhigh', 'max'])
    assert.equal(await raised(effort, async () => ['low', 'medium']), effort);
  assert.equal(await raised('low', async () => []), 'low');
  assert.equal(await raised('low', async () => { throw new Error('offline'); }), 'low');
});

test('only an identical image on a continuing session is omitted', () => {
  const message = { owner: true, text: 'Look at this page.', image: Buffer.from([1, 2, 3]) };
  const first = continuationScreen(message);
  assert.equal(first.message, message);
  assert.equal(continuationScreen({ ...message, image: 'AQID' }, first.id).message.image, null);
  const changed = { ...message, image: Buffer.from([1, 2, 4]) };
  assert.equal(continuationScreen(changed, first.id).message, changed);
  assert.equal(continuationScreen(message).message.image, message.image);
});
test('the bridge answers its phone and nobody else', { timeout: 10_000 }, async t => {
  const server = serve(key, engines).listen(0, '127.0.0.1');
  t.after(() => server.close());
  await new Promise(go => server.once('listening', go));
  const { port } = server.address(), send = (body, k = key) => ask(port, close(Buffer.from(JSON.stringify(body)), k, 'ask'), body.id);
  assert.equal((await send(question({ harder: true })))[0].text, 'raised');
  assert.equal((await send(question({ fast: true })))[0].text, 'fast');
  assert.deepEqual(await send(question({ fast: 'yes' })), [{ error: 'model' }]);
  assert.deepEqual(await send(question()), [{ text: 'a' }, { text: 'b' }, { done: true }]);
  assert.deepEqual(await send(question({ kind: 'models' })), [{ models: ['fake:one'], choices: [{ maker: 'fake', id: 'fake:one', name: 'One', efforts: ['low'] }] }, { done: true }]);
  assert.deepEqual(await send(question({ model: 'fake:broke' })), [{ error: 'allowance' }]);
  assert.deepEqual(await send(question({ model: 'fake:odd' })), [{ error: 'service' }], 'no words of an error leave the Mac');
  for (const model of ['none:x', 'fake:--dangerously; rm', 'constructor:x']) assert.deepEqual(await send(question({ model })), [{ error: 'model' }]);
  assert.deepEqual(await send(question(), Buffer.alloc(32, 6)), [], 'another key gets silence');
  assert.deepEqual(await ask(port, 'hello', ''), []);
  const slow = question({ model: 'slow:x' }), link = connect(port, '127.0.0.1', () => link.write(close(Buffer.from(JSON.stringify(slow)), key, 'ask') + '\n'));
  let seen = '';
  await new Promise(go => link.on('data', data => { seen += data; if (seen.split('\n').length > 2) go(); }));
  link.destroy();
  for (let i = 0; i < 100 && !engines.stopped; i++) await new Promise(go => setTimeout(go, 10));
  assert.ok(engines.stopped, 'hanging up stops the model');
});

test('persistent keep-alive connections, warm pre-warming, and replay protection', { timeout: 10_000 }, async t => {
  const warmed = [], sessions = [];
  const wrapped = {
    async engine(id = 'main') {
      return {
        warm(opts) { warmed.push({ account: id, ...opts }); },
      };
    },
    async *plan(ask) {
      sessions.push(ask.session ?? null);
      yield 'ok:' + ask.messages.at(-1).text;
    },
    choices: async () => [{ id: 'one', name: 'One', efforts: ['low'] }],
  };
  const server = serve(key, { fake: wrapped }).listen(0, '127.0.0.1');
  t.after(() => server.close());
  await new Promise(go => server.once('listening', go));
  const { port } = server.address();

  const link = connect(port, '127.0.0.1');
  t.after(() => link.destroy());
  let buf = '';
  const lines = [];
  let waitLine = null;
  link.on('data', chunk => {
    buf += chunk;
    let idx;
    while ((idx = buf.indexOf('\n')) >= 0) {
      const line = buf.slice(0, idx);
      buf = buf.slice(idx + 1);
      if (waitLine) { const r = waitLine; waitLine = null; r(line); }
      else lines.push(line);
    }
  });
  const nextLine = () => lines.length ? Promise.resolve(lines.shift()) : new Promise(go => { waitLine = go; });

  // Single greeting on connect.
  assert.equal(String(open(await nextLine(), key, 'here')), '{}');

  const sendKeep = async body => {
    const sealed = close(Buffer.from(JSON.stringify({ ...body, keep: true })), key, 'ask');
    link.write(sealed + '\n');
    const out = [];
    for (let i = 0; ; i++) {
      const msg = JSON.parse(open(await nextLine(), key, `${body.id}:${i}`));
      out.push(msg);
      if (msg.done || msg.error) return out;
    }
  };

  // 1. Warm request over persistent socket (with account resolution through Accounts-like wrapper).
  const w = question({ kind: 'warm', model: 'fake:one', effort: 'low', rules: 'SYS', accounts: { fake: 'work' } });
  delete w.messages;
  assert.deepEqual(await sendKeep(w), [{ done: true }]);
  assert.deepEqual(warmed, [{ account: 'work', rules: 'SYS', model: 'one', effort: 'low', fast: false }]);
  const wf = question({ kind: 'warm', model: 'fake:one', effort: 'low', fast: true, rules: 'SYS', accounts: { fake: 'work' } });
  delete wf.messages;
  assert.deepEqual(await sendKeep(wf), [{ done: true }]);
  assert.equal(warmed.at(-1).fast, true);

  // 2. Two sequential plan requests over the SAME TCP socket, carrying session IDs.
  const q1 = question({ session: 'sess-1', messages: [{ owner: true, text: 'first' }] });
  assert.deepEqual(await sendKeep(q1), [{ text: 'ok:first' }, { done: true }]);
  const q2 = question({ session: 'sess-1', messages: [{ owner: true, text: 'second' }] });
  assert.deepEqual(await sendKeep(q2), [{ text: 'ok:second' }, { done: true }]);
  assert.deepEqual(sessions, ['sess-1', 'sess-1']);

  // 3. Invalid session ID is rejected cleanly while keeping socket alive.
  assert.deepEqual(await sendKeep(question({ session: 'bad session!' })), [{ error: 'model' }]);

  // 4. Replaying an old request ID on the persistent socket closes it immediately.
  const closed = new Promise(go => link.once('close', go));
  link.write(close(Buffer.from(JSON.stringify({ ...q1, keep: true })), key, 'ask') + '\n');
  await closed;
});

test('an account whose answers arrive in one piece is asked for short ones', { ...unixOnly, timeout: 15_000 }, async t => {
  assert.equal(lump(100, 5_000, 0), null, 'too short to tell');
  assert.equal(lump(2_000, 13_000, 30), true); assert.equal(lump(2_000, 1_900, 11_000), false); assert.equal(lump(400, 500, 20), false, 'simply fast');
  assert.match(brief('The owner says: hi'), /at most 8 lines/); assert.match(brief('What happened:\n1.'), /at most 20 lines/);
  const dir = mkdtempSync(join(tmpdir(), 'codex-lump-')); t.after(() => rmSync(dir, { recursive: true, force: true }));
  // Says what it was asked. "whole" waits and sends 20 lines at once, "flow" sends them one by one.
  const bin = makeFakeBin(dir, 'fake-codex', `
    import { createInterface } from 'node:readline';
    const say = m => process.stdout.write(JSON.stringify(m) + '\\n'), rest = ms => new Promise(go => setTimeout(go, ms));
    let n = 1;
    createInterface({ input: process.stdin }).on('line', async line => {
      const m = JSON.parse(line);
      if (m.method === 'thread/start') return say({ id: m.id, result: { thread: { id: 'th-' + n++ } } });
      if (m.id !== undefined) say({ id: m.id, result: {} });
      if (m.method !== 'turn/start') return;
      const threadId = m.params.threadId, asked = m.params.input[0].text, add = delta => say({ method: 'item/agentMessage/delta', params: { threadId, delta } });
      say({ method: 'turn/started', params: { threadId, turn: { id: 'tu' } } });
      const flow = asked.includes('flow');
      await rest(flow ? 50 : 1100);
      for (let i = 0; i < 20; i++) { add('{"do":"click","on":"Button ' + i + '"}\\n'); if (flow) await rest(20); }
      add(JSON.stringify({ do: 'done', text: asked.includes('at most 8 lines') ? 'short' : 'long' }) + '\\n');
      say({ method: 'turn/completed', params: { threadId, turn: { id: 'tu', status: 'completed' } } });
    });
  `);
  const codex = new Codex({ command: bin }); t.after(() => codex.close());
  const ask = async text => { let out = ''; for await (const piece of codex.plan({ rules: 'R', model: 'm', messages: [{ owner: true, text }] }, new AbortController().signal)) out += piece; return JSON.parse(out.trim().split('\n').at(-1)).text; };
  assert.equal(await ask('whole'), 'long', 'nothing is known yet');
  assert.equal(await ask('whole'), 'short', 'learned from the last answer');
  assert.equal(await ask('flow'), 'short');
  assert.equal(await ask('flow'), 'long', 'and forgotten once answers flow again');
});
test('Codex pre-warms spare threads and reuses threads across continuation turns', { ...unixOnly, timeout: 10_000 }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'codex-test-'));
  const logFile = join(dir, 'events.jsonl');
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const bin = makeFakeBin(dir, 'fake-codex', `
    import { createInterface } from 'node:readline';
    import { appendFileSync } from 'node:fs';
    let tid = 1, turnId = 1;
    const log = e => appendFileSync(${JSON.stringify(logFile)}, JSON.stringify(e) + '\\n');
    createInterface({ input: process.stdin }).on('line', line => {
      const m = JSON.parse(line);
      log({ method: m.method, params: m.params });
      if (m.method === 'initialize') {
        process.stdout.write(JSON.stringify({ id: m.id, result: {} }) + '\\n');
      } else if (m.method === 'thread/start') {
        const id = 'th-' + (tid++);
        process.stdout.write(JSON.stringify({ id: m.id, result: { thread: { id } } }) + '\\n');
      } else if (m.method === 'thread/unsubscribe') {
        process.stdout.write(JSON.stringify({ id: m.id, result: {} }) + '\\n');
      } else if (m.method === 'turn/start') {
        const id = 'tu-' + (turnId++);
        process.stdout.write(JSON.stringify({ id: m.id, result: {} }) + '\\n');
        process.stdout.write(JSON.stringify({ method: 'turn/started', params: { threadId: m.params.threadId, turn: { id } } }) + '\\n');
        const reply = '{"do":"tap","on":"' + m.params.threadId + '"}';
        process.stdout.write(JSON.stringify({ method: 'item/agentMessage/delta', params: { threadId: m.params.threadId, delta: reply } }) + '\\n');
        process.stdout.write(JSON.stringify({ method: 'turn/completed', params: { threadId: m.params.threadId, turn: { id, status: 'completed' } } }) + '\\n');
      }
    });
  `);

  const codex = new Codex({ command: bin });
  t.after(() => codex.close());

  // Warm should pre-start app-server + 2 spare threads.
  codex.warm({ rules: 'R', model: 'gpt-test', effort: 'low' });
  await Promise.all(codex.spares.map(s => s.promise));
  assert.equal(codex.spares.length, 2);

  const collect = async args => {
    let out = '';
    for await (const chunk of codex.plan(args, new AbortController().signal)) out += chunk;
    return out;
  };

  // Turn 1 uses spare th-1.
  const r1 = await collect({ rules: 'R', model: 'gpt-test', effort: 'low', session: 'call-1', messages: [{ owner: true, text: 'The owner says: hi\nThe screen now:' }] });
  assert.equal(r1, '{"do":"tap","on":"th-1"}');

  // Turn 2 continues call-1 (note PlanCall strips "\nThe screen now:" when saving to history).
  const r2 = await collect({
    rules: 'R', model: 'gpt-test', effort: 'low', session: 'call-1',
    messages: [
      { owner: true, text: 'The owner says: hi' },
      { owner: false, text: r1 },
      { owner: true, text: 'What happened: ok. Plan what is left:' },
    ],
  });
  assert.equal(r2, '{"do":"tap","on":"th-1"}', 'reused the exact same Codex thread');

  codex._choicesCache = { list: [{ id: 'gpt-test', efforts: ['low', 'high'] }] };
  const messages = [...codex.sessions.get('call-1').messages, { owner: false, text: r2 }];
  for (const harder of [true, false]) {
    messages.push({ owner: true, text: 'check' });
    const reply = await collect({ rules: 'R', model: 'gpt-test', effort: 'low', session: 'call-1', harder, messages });
    assert.equal(reply, r1);
    messages.push({ owner: false, text: reply });
  }
  // A turn with mismatched history (dropped assistant turn) must NOT reuse th-1.
  const r3 = await collect({
    rules: 'R', model: 'gpt-test', effort: 'low', session: 'call-1',
    messages: [
      { owner: true, text: 'The owner says: hi' },
      { owner: false, text: '{"do":"say","text":"I stopped there"}' },
      { owner: true, text: 'New request' },
    ],
  });
  assert.notEqual(r3, '{"do":"tap","on":"th-1"}', 'mismatched prefix starts a fresh spare thread');

  const events = readFileSync(logFile, 'utf8').trim().split('\n').map(l => JSON.parse(l));
  const turnStarts = events.filter(e => e.method === 'turn/start');
  assert.equal(turnStarts[0].params.threadId, 'th-1');
  assert.equal(turnStarts[1].params.threadId, 'th-1');
  assert.equal(turnStarts[1].params.input[0].text, 'What happened: ok. Plan what is left:', 'continuation sends only delta text');
  assert.deepEqual(turnStarts.slice(2, 4).map(t => t.params.effort), ['high', 'low']);
  assert.match(turnStarts[4].params.input[0].text, /EARLIER IN THIS CALL/, 'fresh thread sends full flattened history');
});

test('Claude keeps a 2-process warm pool, reuses live stream-json process, and falls back if it exits', { ...unixOnly, timeout: 10_000 }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'claude-test-'));
  const logFile = join(dir, 'claude.jsonl');
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const bin = makeFakeBin(dir, 'fake-claude', `
    import { createInterface } from 'node:readline';
    import { appendFileSync } from 'node:fs';
    const pid = process.pid;
    let count = 0;
    appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({ event: 'spawn', pid }) + '\\n');
    createInterface({ input: process.stdin }).on('line', line => {
      const msg = JSON.parse(line);
      count++;
      const text = msg.message.content.find(p => p.type === 'text').text;
      appendFileSync(${JSON.stringify(logFile)}, JSON.stringify({ event: 'turn', pid, count, text, effort: process.argv[process.argv.indexOf('--effort') + 1] }) + '\\n');
      if (text.includes('DIE_ON_REUSE') && count > 1) { process.exit(1); }
      const out = '{"do":"tap","on":"pid-' + pid + '-t' + count + '"}';
      process.stdout.write(JSON.stringify({ type: 'stream_event', event: { type: 'content_block_delta', delta: { type: 'text_delta', text: out } } }) + '\\n');
      process.stdout.write(JSON.stringify({ type: 'stream_event', event: { type: 'message_stop' } }) + '\\n');
      process.stdout.write(JSON.stringify({ type: 'result', subtype: 'success', is_error: false }) + '\\n');
    });
  `);

  const claude = new Claude({ command: bin });
  t.after(() => claude.close());

  claude.warm({ rules: 'R', model: 'sonnet', effort: 'low' });
  assert.equal(claude.spares.length, 2, 'two warm spares booted ahead of time');
  const warmPids = claude.spares.map(p => p.child.pid);

  const collect = async args => {
    let out = '';
    for await (const chunk of claude.plan(args, new AbortController().signal)) out += chunk;
    return out;
  };

  // Turn 1 pops warm spare #1 and immediately refills pool to 2.
  const r1 = await collect({ rules: 'R', model: 'sonnet', effort: 'low', session: 'c-1', messages: [{ owner: true, text: 'first\nThe screen now:' }] });
  assert.equal(r1, `{"do":"tap","on":"pid-${warmPids[0]}-t1"}`);
  assert.equal(claude.spares.length, 2, 'pool immediately refilled to 2');

  // Turn 2 reuses the SAME live claude process with delta text only!
  const r2 = await collect({
    rules: 'R', model: 'sonnet', effort: 'low', session: 'c-1',
    messages: [{ owner: true, text: 'first' }, { owner: false, text: r1 }, { owner: true, text: 'second' }],
  });
  assert.equal(r2, `{"do":"tap","on":"pid-${warmPids[0]}-t2"}`, 'reused live stream-json claude process');

  claude._choicesCache = { at: Date.now(), list: [{ id: 'sonnet', efforts: ['low', 'medium'] }] };
  const history = [...claude.sessions.get('c-1').messages, { owner: false, text: r2 }];
  for (const harder of [true, false]) {
    history.push({ owner: true, text: harder ? 'recover' : 'continue' });
    const reply = await collect({ rules: 'R', model: 'sonnet', effort: 'low', session: 'c-1', harder, messages: history });
    history.push({ owner: false, text: reply });
  }
  const turnsSoFar = readFileSync(logFile, 'utf8').trim().split('\n').map(JSON.parse).filter(e => e.event === 'turn');
  assert.deepEqual(turnsSoFar.map(t => t.effort), ['low', 'low', 'medium', 'low']);
  assert.equal(turnsSoFar[3].pid, warmPids[0]);
  assert.match(turnsSoFar[3].text, /recover.*?pid-.*?continue/s);
  // Now simulate the reused process crashing before emitting tokens -> transparently falls back to warm spare #2!
  const r3 = await collect({
    rules: 'R', model: 'sonnet', effort: 'low', session: 'c-1',
    messages: [
      ...history,
      { owner: true, text: 'DIE_ON_REUSE' },
    ],
  });
  assert.equal(r3, `{"do":"tap","on":"pid-${warmPids[1]}-t1"}`, 'fell back cleanly to warm spare #2');

  const events = readFileSync(logFile, 'utf8').trim().split('\n').map(l => JSON.parse(l));
  const turns = events.filter(e => e.event === 'turn');
  assert.equal(turns[1].text, 'second', 'reused Claude turn received only delta text');
  assert.match(turns[5].text, /EARLIER IN THIS CALL[\s\S]*DIE_ON_REUSE/, 'fallback spare received full history');
});

test('Antigravity pre-warms spare sessions and reuses sessions on continuation turns', { ...unixOnly, timeout: 10_000 }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'agy-test-'));
  const logFile = join(dir, 'agy.jsonl');
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const bin = makeFakeBin(dir, 'fake-agy', `
    import { createInterface } from 'node:readline';
    import { appendFileSync } from 'node:fs';
    let sid = 1;
    const log = e => appendFileSync(${JSON.stringify(logFile)}, JSON.stringify(e) + '\\n');
    createInterface({ input: process.stdin }).on('line', line => {
      const m = JSON.parse(line);
      log({ method: m.method, params: m.params });
      if (m.method === 'initialize') {
        process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: m.id, result: {} }) + '\\n');
      } else if (m.method === 'session/new') {
        const sessionId = 'ag-' + (sid++);
        process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: m.id, result: { sessionId, models: { availableModels: [{ modelId: 'g-4-low', name: 'G (Low)' }] } } }) + '\\n');
      } else if (m.method === 'session/set_model' || m.method === 'session/close') {
        process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: m.id, result: {} }) + '\\n');
      } else if (m.method === 'session/prompt') {
        const text = '{"do":"tap","on":"' + m.params.sessionId + '"}';
        process.stdout.write(JSON.stringify({ jsonrpc: '2.0', method: 'session/update', params: { sessionId: m.params.sessionId, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text } } } }) + '\\n');
        process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: m.id, result: { stopReason: 'end_turn' } }) + '\\n');
      }
    });
  `);

  const agy = new Antigravity({ command: bin });
  t.after(() => agy.close());

  agy.warm({ rules: 'R', model: 'g-4-low', effort: 'low' });
  await new Promise(go => setTimeout(go, 80));
  await Promise.all(agy.spares.map(s => s.id));
  assert.equal(agy.spares.length, 2);

  const collect = async args => {
    let out = '';
    for await (const chunk of agy.plan(args, new AbortController().signal)) out += chunk;
    return out;
  };

  const r1 = await collect({ rules: 'R', model: 'g-4-low', effort: 'low', session: 'a-1', messages: [{ owner: true, text: 'hello\nThe screen now:' }] });
  assert.equal(r1, '{"do":"tap","on":"ag-1"}');

  const r2 = await collect({
    rules: 'R', model: 'g-4-low', effort: 'low', session: 'a-1',
    messages: [{ owner: true, text: 'hello' }, { owner: false, text: r1 }, { owner: true, text: 'next step' }],
  });
  assert.equal(r2, '{"do":"tap","on":"ag-1"}', 'reused the same ACP session');

  const prompts = readFileSync(logFile, 'utf8').trim().split('\n').map(l => JSON.parse(l)).filter(e => e.method === 'session/prompt');
  assert.deepEqual(prompts.map(p => p.params.prompt.length), [1, 1], 'the rules are not part of what the owner says');
  const news = readFileSync(logFile, 'utf8').trim().split('\n').map(l => JSON.parse(l)).filter(e => e.method === 'session/new');
  assert.ok(news.every(e => e.params._meta.antigravity.systemPrompt.append === 'R'), 'they come with the session');
  assert.equal(prompts[1].params.prompt[0].text, 'next step', 'continuation sends only delta text');
  agy.known = [{ modelId: 'g-4-low', name: 'G' }, { modelId: 'g-4-high', name: 'G' }];
  const history = [...agy.sessions.get('a-1').messages, { owner: false, text: r2 }];
  for (const harder of [true, false]) {
    history.push({ owner: true, text: 'check' });
    const text = await collect({ rules: 'R', model: 'g-4-low', session: 'a-1', harder, messages: history });
    assert.equal(text, r1);
    history.push({ owner: false, text });
  }
  const switches = readFileSync(logFile, 'utf8').trim().split('\n').map(JSON.parse)
    .filter(e => e.method === 'session/set_model' && e.params.sessionId === 'ag-1');
  assert.deepEqual(switches.map(e => e.params.modelId), ['g-4-low', 'g-4-high', 'g-4-low']);
});

test('the phone and the Mac agree on the announced name', () => assert.equal(tag(Buffer.alloc(32, 7)), '17b2760320b0a43a'));
test('every level of a model is one choice', () => {
  assert.deepEqual(group([{ modelId: 'g-4-high', name: 'G (High)' }, { modelId: 'g-4-low', name: 'G (Low)' }, { modelId: 'solo', name: 'Solo (Fast)' }]),
    [{ id: 'g-4', name: 'G', efforts: ['low', 'high'] }, { id: 'solo', name: 'Solo (Fast)', efforts: [] }]);
});
test('a question counts once and only now', () => {
  const door = new Door(key), line = close(Buffer.from(JSON.stringify(question())), key, 'ask');
  door.read(line);
  assert.throws(() => door.read(line));
  assert.throws(() => door.read(close(Buffer.from(JSON.stringify(question({ at: Math.floor(Date.now() / 1000) - 600 }))), key, 'ask')));
});
test('one message carries the call so far and the newest picture', () => {
  const parts = content([{ owner: true, text: 'first' }, { owner: false, text: 'plan' }, { owner: true, text: 'last', image: 'AAAA' }]);
  assert.equal(parts[0].source.data, 'AAAA');
  assert.match(parts[1].text, /first[\s\S]*Your plan:\nplan[\s\S]*NOW\nlast$/);
  assert.equal(reason('You have hit your limit'), 'allowance');
});
test('continuation matching normalizes PlanCall history and rejects partial/dropped turns', () => {
  assert.ok(isContinuation(
    [{ owner: true, text: 'The owner says: hi\nThe screen now:' }],
    '```json\n{"do":"open","app":"Settings"}\n```\n',
    [{ owner: true, text: 'The owner says: hi' }, { owner: false, text: '{"do":"open","app":"Settings"}' }, { owner: true, text: 'next' }],
  ));
  assert.ok(!isContinuation(
    [{ owner: true, text: 'The owner says: hi\nThe screen now:' }],
    '{"do":"open","app":"Settings"}\n{"do":"tap","on":"Display"}',
    [{ owner: true, text: 'The owner says: hi' }, { owner: false, text: '{"do":"open","app":"Settings"}' }, { owner: true, text: 'next' }],
  ), 'partial step execution rejects reuse');
});

test('the door that faces the internet', { timeout: 10_000 }, async t => {
  const door = new Door(key), start = async options => {
    const server = serve(key, engines, { door, away: () => 'm.ts.net', ...options }).listen(0, '127.0.0.1');
    t.after(() => server.close());
    await new Promise(go => server.once('listening', go));
    return server.address().port;
  };
  const inner = await start({}), outer = await start({ outside: true, patience: 400 });
  const dial = port => { const link = connect(port, '127.0.0.1'); link.on('error', () => {}); link.gone = new Promise(go => link.on('close', go)); link.hello = new Promise(go => link.once('data', go)); t.after(() => link.destroy()); return link; };
  const raw = body => close(Buffer.from(JSON.stringify(body)), key, 'ask');
  const reply = (port, line) => new Promise(done => { const link = connect(port, '127.0.0.1', () => link.write(line + '\n')); let all = ''; link.on('data', d => { all += d; }); link.on('error', () => {}); link.on('close', () => done(all.split('\n').filter(Boolean).length)); });

  assert.equal(String(open(String(await dial(outer).hello).trim(), key, 'here')), '{"away":"m.ts.net"}', 'names its address');
  const line = raw(question());
  assert.equal(await reply(outer, line), 4, 'the owner is answered');
  assert.equal(await reply(inner, line), 1, 'not again at the other door');
  assert.equal(await reply(outer, 'hello'), 1, 'a stranger gets only the sealed hello');

  // Dripping doesn't buy time.
  const slow = dial(outer), began = Date.now(), drip = setInterval(() => slow.write('x'), 50);
  await slow.gone; clearInterval(drip);
  assert.ok(Date.now() - began < 2_000, 'a stranger is out of time');
  const big = dial(outer); await big.hello; big.write(Buffer.alloc(4_100_000, 120));
  await big.gone;

  const crowd = [];
  for (let i = 0; i < 8; i++) { crowd.push(dial(outer)); await crowd[i].hello; }
  assert.equal(await reply(outer, raw(question())), 4, 'a full house still lets the owner in');

  // Once known, a connection outlives the stranger's time.
  const keep = dial(outer); await keep.hello;
  keep.write(raw(question({ keep: true })) + '\n');
  await new Promise(go => setTimeout(go, 700));
  assert.equal(keep.destroyed, false, 'the owner stays');
});

test('an answer ends with the step the phone stops at', () => {
  const plan = '{"do":"open","app":"Clock"}\n{"do":"look"}';
  assert.equal(ending(plan), plan);
  assert.equal(ending(plan + '\n{"do":"tap","on":"x"}'), plan, 'nothing after it counts');
  for (const open of ['', '{"do":"open","app":"Clock"}\n', '{"do":"loo', '{"do":"type","text":"done"}', 'look']) assert.equal(ending(open), null);
  const next = [{ owner: true, text: 'a' }, { owner: false, text: plan }, { owner: true, text: 'b' }];
  assert.ok(isContinuation([{ owner: true, text: 'a' }], 'Sure:\n' + plan, next), 'a sentence around the steps is not kept by the phone');
});
test('Codex uses Normal by default, Fast tier when asked, and falls back if turned down', { timeout: 10_000 }, async t => {
  const asked = [];
  const codex = new Codex(); t.after(() => codex.close());
  codex.start = async () => {};
  let refuse = false, nextId = 1;
  codex.call = async (method, params) => {
    if (method === 'thread/start') {
      asked.push(params.serviceTier);
      if (refuse && params.serviceTier) throw new Error('service');
      return { thread: { id: 'th-' + nextId++ } };
    }
    return {};
  };
  await codex.newThread('gpt-6.3-astra', 'R');
  await codex.newThread('gpt-6.3-astra', 'R', false);
  await codex.newThread('gpt-6.3-astra', 'R', true);
  await codex.newThread('gpt-6-luna', 'R', true);
  assert.deepEqual(asked.splice(0), [undefined, undefined, 'priority', 'priority']);
  refuse = true;
  assert.equal(await codex.newThread('gpt-6.2-sol', 'R', true), 'th-5');
  assert.deepEqual(asked.splice(0), ['priority', undefined]);
  refuse = false;
  // Warm spares stay separated between normal and fast tiers.
  codex.warm({ rules: 'R', model: 'gpt-6.3-astra', fast: false });
  codex.warm({ rules: 'R', model: 'gpt-6.3-astra', fast: true });
  await Promise.all(codex.spares.map(s => s.promise));
  assert.deepEqual(asked.splice(0), [undefined, undefined, 'priority', 'priority']);
  const fastId = await codex.takeSpare('gpt-6.3-astra', 'R', true);
  const normalId = await codex.takeSpare('gpt-6.3-astra', 'R', false);
  assert.notEqual(fastId, normalId);
});

test('Claude Code fast mode passes --settings only when asked, isolates sessions, and falls back on fast-mode errors', { ...unixOnly, timeout: 10_000 }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'claude-fast-')); t.after(() => rmSync(dir, { recursive: true, force: true }));
  const bin = makeFakeBin(dir, 'claude', `
    import { createInterface } from 'node:readline';
    const out = m => process.stdout.write(JSON.stringify(m) + '\\n');
    const idx = process.argv.indexOf('--settings');
    const fast = idx >= 0 && process.argv[idx + 1]?.includes('"fastMode":true');
    createInterface({ input: process.stdin }).on('line', line => {
      if (fast && line.includes('REFUSE_FAST')) {
        out({ type: 'result', is_error: true, subtype: 'error', result: 'Fast mode requires extra usage' });
        return;
      }
      const mode = fast ? 'fast' : 'normal';
      out({ type: 'stream_event', event: { type: 'content_block_delta', delta: { type: 'text_delta', text: '{"do":"answer","text":"' + mode + ':' + process.pid + '"}' } } });
      out({ type: 'result', subtype: 'success' });
    });`);
  const claude = new Claude({ command: bin }); t.after(() => claude.close());
  const run = async (messages, opts = {}) => {
    let text = '';
    for await (const chunk of claude.plan({ rules: 'R', model: 'fable', session: 's', messages, ...opts }, new AbortController().signal)) text += chunk;
    return JSON.parse(text).text;
  };
  const m1 = [{ owner: true, text: 'one' }];
  const r1 = await run(m1, { fast: false });
  assert.ok(r1.startsWith('normal:'), r1);
  // Switching to fast on the same session must not reuse the normal process.
  const m2 = [...m1, { owner: false, text: `{"do":"answer","text":"${r1}"}` }, { owner: true, text: 'two' }];
  const r2 = await run(m2, { fast: true });
  assert.ok(r2.startsWith('fast:'), r2);
  assert.notEqual(r1.split(':')[1], r2.split(':')[1]);
  // Fast-mode refusal before output retries once at normal speed.
  const r3 = await run([{ owner: true, text: 'REFUSE_FAST' }], { fast: true, session: 's2' });
  assert.ok(r3.startsWith('normal:'), r3);
});

test('Codex runs without the tool servers of its owner', t => {
  const dir = mkdtempSync(join(tmpdir(), 'codex-home-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  assert.deepEqual(servers(dir), []);
  writeFileSync(join(dir, 'config.toml'), 'model = "x"\n[mcp_servers.node_repl]\ncommand = "a"\n[mcp_servers.node_repl.env]\nK = "v"\n[mcp_servers."a b"]\nurl = "u"\n# [mcp_servers.gone]\n');
  assert.deepEqual(servers(dir), ['node_repl', '"a b"']);
});
test('hanging up at the last step keeps the call, hanging up before it does not', { ...unixOnly, timeout: 10_000 }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'tail-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  // Each says its last step at once and takes its time to finish.
  const codexBin = makeFakeBin(dir, 'codex', `
    import { createInterface } from 'node:readline';
    const out = m => process.stdout.write(JSON.stringify(m) + '\\n'); let n = 1;
    createInterface({ input: process.stdin }).on('line', line => {
      const { id, method, params: p } = JSON.parse(line);
      if (method === 'thread/start') return out({ id, result: { thread: { id: 'th-' + n++ } } });
      if (id !== undefined) out({ id, result: {} });
      if (method !== 'turn/start') return;
      const threadId = p.threadId, slow = p.input[0].text.includes('SLOW');
      out({ method: 'item/agentMessage/delta', params: { threadId, delta: slow ? '{"do":"open","app":"' + threadId + '"}\\n' : '{"do":"answer","text":"' + threadId + '"}' } });
      setTimeout(() => out({ method: 'turn/completed', params: { threadId, turn: { id: 't', status: 'completed' } } }), 200);
    });`);
  const agyBin = makeFakeBin(dir, 'agy', `
    import { createInterface } from 'node:readline';
    const out = m => process.stdout.write(JSON.stringify({ jsonrpc: '2.0', ...m }) + '\\n'); let n = 1;
    createInterface({ input: process.stdin }).on('line', line => {
      const { id, method, params: p } = JSON.parse(line);
      if (method === 'session/new') return out({ id, result: { sessionId: 'th-' + n++, models: { availableModels: [] } } });
      if (method !== 'session/prompt') return id !== undefined && out({ id, result: {} });
      const slow = p.prompt.at(-1).text.includes('SLOW');
      out({ method: 'session/update', params: { sessionId: p.sessionId, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: slow ? '{"do":"open","app":"' + p.sessionId + '"}\\n' : '{"do":"answer","text":"' + p.sessionId + '"}' } } } });
      setTimeout(() => out({ id, result: { stopReason: 'end_turn' } }), 200);
    });`);
  const claudeBin = makeFakeBin(dir, 'claude', `
    import { createInterface } from 'node:readline';
    const out = m => process.stdout.write(JSON.stringify(m) + '\\n'), me = 'th-' + process.pid;
    createInterface({ input: process.stdin }).on('line', line => {
      const slow = line.includes('SLOW');
      out({ type: 'stream_event', event: { type: 'content_block_delta', delta: { type: 'text_delta', text: slow ? '{"do":"open","app":"' + me + '"}\\n' : '{"do":"answer","text":"' + me + '"}' } } });
      setTimeout(() => out({ type: 'result', subtype: 'success' }), 200);
    });`);
  for (const [engine, model] of [[new Codex({ command: codexBin }), 'm'], [new Antigravity({ command: agyBin }), 'm-low'], [new Claude({ command: claudeBin }), 'm']]) {
    t.after(() => engine.close());
    const name = engine.constructor.name;
    const turn = async messages => {
      const phone = new AbortController();
      let out = '';
      for await (const text of engine.plan({ rules: 'R', model, session: 's', messages }, phone.signal)) { out += text; setTimeout(() => phone.abort(), 20); }
      return out.trim();
    };
    const who = text => JSON.parse(text).text ?? JSON.parse(text).app;
    const one = [{ owner: true, text: 'one' }], a = await turn(one);
    // At once, while the first is still finishing.
    const two = [...one, { owner: false, text: a }, { owner: true, text: 'two' }], b = await turn(two);
    assert.equal(who(b), who(a), `${name} goes on in the same call`);
    const three = [...two, { owner: false, text: b }, { owner: true, text: 'SLOW' }], c = await turn(three);
    assert.equal(who(c), who(a));
    assert.equal(engine.sessions.size, 0, `${name} drops a call cut short`);
    assert.notEqual(who(await turn([...three, { owner: false, text: c }, { owner: true, text: 'four' }])), who(a), `${name} starts afresh`);
  }
});

test('Claude Code lists its own versions', { ...unixOnly, timeout: 10_000 }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'claude-list-')); t.after(() => rmSync(dir, { recursive: true, force: true }));
  const models = [{ value: 'default', displayName: 'Default' }, { value: 'opus', displayName: 'Opus 5.6', supportsEffort: true, supportedEffortLevels: ['low', 'max'] },
    { value: 'claude-opus-5-5', displayName: 'Opus 5.5', supportsEffort: true, supportedEffortLevels: ['low'], supportsFastMode: true }, { value: 'claude-haiku-4-5', displayName: 'Haiku 4.5' }, { value: '--bad; x' }];
  const talks = makeFakeBin(dir, 'talks', `process.stdin.once('data', () => console.log(JSON.stringify({ type: 'control_response', response: { response: { models: ${JSON.stringify(models)} } } })));`);
  const want = [{ id: 'opus', name: 'Opus 5.6', efforts: ['low', 'max'] }, { id: 'claude-opus-5-5', name: 'Opus 5.5', efforts: ['low'], fast: true }, { id: 'claude-haiku-4-5', name: 'Haiku 4.5', efforts: [] }];
  assert.deepEqual(await new Claude({ command: talks }).choices(), want);
  assert.deepEqual(named(undefined), []);
  const old = await new Claude({ command: makeFakeBin(dir, 'old', 'process.exit(1)') }).choices();
  assert.deepEqual(old.map(m => m.id), ['opus', 'sonnet', 'fable', 'haiku'], 'an older one still gets the short names');
  assert.equal(old.find(m => m.id === 'fable')?.fast, true);
  assert.equal(old.find(m => m.id === 'sonnet')?.fast, undefined);
  await assert.rejects(new Claude({ command: join(dir, 'missing') }).choices());
});

test('the newest Codex on the Mac is used, and an update is picked up', { ...unixOnly, timeout: 10_000 }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'codex-newest-')); t.after(() => rmSync(dir, { recursive: true, force: true }));
  const fake = (name, version) => makeFakeBin(dir, name, `
    if (process.argv[2] === '--version') { console.log('codex-cli ${version}'); process.exit(); }
    require('node:readline').createInterface({ input: process.stdin }).on('line', line => { const { id, method } = JSON.parse(line);
      if (id) console.log(JSON.stringify({ id, result: method === 'model/list' ? { data: [{ model: 'v${version}', inputModalities: ['image'], serviceTiers: [{ id: 'priority', name: 'Fast' }] }] } : {} })); });`);
  const files = [fake('a', '0.163.0'), fake('b', '0.179.0'), fake('c', '0.99.9'), makeFakeBin(dir, 'broken', 'process.exit(1)'), join(dir, 'missing')];
  assert.equal(newest(files).command, files[1], 'numbers, not letters, and a broken one is passed over');
  assert.equal(newest([]).command, 'codex');
  const home = join(dir, 'home'); mkdirSync(home);
  const codex = new Codex({ home, find: () => newest(files) }); t.after(() => codex.close());
  const first = async () => (await codex.choices())[0];
  assert.equal((await first()).id, 'v0.179.0');
  assert.equal((await first()).fast, true);
  await codex.start(); const child = codex.child;
  await first(); assert.equal(codex.child, child, 'kept while nothing changed');
  files.push(fake('d', '1.0.0'));
  codex.turns.set('busy', { end() {} }); await first(); assert.equal(codex.child, child, 'not in the middle of a plan');
  codex.turns.clear();
  assert.equal((await first()).id, 'v1.0.0'); assert.equal(codex.child, null);
  await codex.start(); assert.equal(codex.using.command, files.at(-1));
  files.push(makeFakeBin(dir, 'e', `if (process.argv[2] === '--version') console.log('codex-cli 2.0.0'); else process.exit(1);`));
  assert.equal((await first()).id, 'v1.0.0', 'one that will not start gives way');
});

test('Codex gets its models without their tools, and does without the list if it is turned down', { ...unixOnly, timeout: 10_000 }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'codex-lean-')); t.after(() => rmSync(dir, { recursive: true, force: true }));
  assert.equal(lean(dir), null);
  const list = join(dir, 'models_cache.json'), save = name => writeFileSync(list, JSON.stringify({ models: [{ slug: name, context_window: 9, tool_mode: 'code_mode_only', multi_agent_version: 'v2', experimental_supported_tools: ['clock'] }] }));
  save('one');
  const [model] = JSON.parse(lean(dir)).models;
  assert.deepEqual([model.slug, model.context_window, model.tool_mode, model.multi_agent_version, model.experimental_supported_tools], ['one', 9, null, null, []]);
  const fake = (name, picky) => makeFakeBin(dir, name, `
    if (${picky} && process.argv.some(a => a.startsWith('model_catalog_json'))) process.exit(1);
    require('node:readline').createInterface({ input: process.stdin }).on('line', line => { const { id } = JSON.parse(line); if (id) console.log(JSON.stringify({ id, result: { data: [] } })); });`);
  const codex = new Codex({ command: fake('fine', false), home: dir }); t.after(() => codex.close());
  await codex.start(); assert.ok(codex.models);
  const child = codex.child; await codex.choices(); assert.equal(codex.child, child);
  save('two'); await codex.choices(); assert.equal(codex.child, null, 'a new list is taken up');
  const picky = new Codex({ command: fake('picky', true), home: dir }); t.after(() => picky.close());
  await picky.start(); assert.equal(picky.models, null); assert.ok(picky.child);
});

test('v2 zero-copy binary framing, stream multiplexing, and in-band cancel without socket teardown', { timeout: 10_000 }, async t => {
  const seenImages = [];
  let cancelledSlow = false;
  const muxEngines = {
    fast: {
      async *plan({ messages }) {
        const last = messages.at(-1);
        if (last.image) seenImages.push(last.image);
        yield 'fast:' + last.text;
      },
      choices: async () => [],
    },
    slow: {
      async *plan(_, signal) {
        yield 'slow:start';
        await new Promise(go => signal.addEventListener('abort', go, { once: true }));
        cancelledSlow = true;
      },
      choices: async () => [],
    },
  };
  const server = serve(key, muxEngines).listen(0, '127.0.0.1');
  t.after(() => server.close());
  await new Promise(go => server.once('listening', go));
  const { port } = server.address();

  const link = connect(port, '127.0.0.1');
  t.after(() => link.destroy());
  let rawBuf = Buffer.alloc(0);
  let greeted = false;
  const frames = [];
  const waiters = [];
  const notify = () => { while (waiters.length && frames.length) waiters.shift()(frames.shift()); };

  link.on('data', chunk => {
    rawBuf = Buffer.concat([rawBuf, chunk]);
    if (!greeted) {
      const nl = rawBuf.indexOf(10);
      if (nl < 0) return;
      assert.equal(String(open(rawBuf.subarray(0, nl).toString(), key, 'here')), '{}');
      rawBuf = rawBuf.subarray(nl + 1);
      greeted = true;
    }
    while (rawBuf.length >= FRAME_HEADER_LEN) {
      assert.equal(rawBuf[0], FRAME_MAGIC);
      const type = rawBuf[1], sid = rawBuf.readUInt32BE(2), len = rawBuf.readUInt32BE(6);
      if (rawBuf.length < FRAME_HEADER_LEN + len) break;
      const payload = rawBuf.subarray(FRAME_HEADER_LEN, FRAME_HEADER_LEN + len);
      rawBuf = rawBuf.subarray(FRAME_HEADER_LEN + len);
      frames.push({ type, sid, payload });
      notify();
    }
  });
  const nextFrame = () => frames.length ? Promise.resolve(frames.shift()) : new Promise(go => waiters.push(go));

  const sendReq = (sid, body) => {
    const plain = packRequestPayload(body);
    const sealed = closeRaw(plain, key, `v2:ask:${sid}`);
    link.write(encodeFrame(FRAME_REQUEST, sid, sealed));
  };
  const sendCancel = sid => {
    const sealed = closeRaw(Buffer.from('{}'), key, `v2:cancel:${sid}`);
    link.write(encodeFrame(FRAME_CANCEL, sid, sealed));
  };

  // Start stream 1 (slow) and stream 2 (fast with raw binary JPEG bytes) concurrently on ONE socket!
  const jpeg = Buffer.from([0xff, 0xd8, 0xff, 0xe1, 0x00, 0x10, 0x45, 0x78, 0x69, 0x66]);
  sendReq(1, question({ model: 'slow:x', messages: [{ owner: true, text: 'hang' }] }));
  sendReq(2, question({ model: 'fast:x', messages: [{ owner: true, text: 'quick', image: jpeg }] }));

  const seqs = new Map(), byStream = new Map();
  const readUntil = async predicate => {
    while (!predicate()) {
      const f = await nextFrame();
      assert.equal(f.type, FRAME_DATA);
      const seq = seqs.get(f.sid) ?? 0;
      seqs.set(f.sid, seq + 1);
      const msg = JSON.parse(openRaw(f.payload, key, `v2:ans:${f.sid}:${seq}`).toString('utf8'));
      const list = byStream.get(f.sid) ?? [];
      list.push(msg);
      byStream.set(f.sid, list);
    }
  };

  // Stream 2 finishes WITHOUT waiting for stream 1 (zero head-of-line blocking).
  await readUntil(() => byStream.get(2)?.some(m => m.done) && byStream.get(1)?.length >= 1);
  assert.deepEqual(byStream.get(2), [{ text: 'fast:quick' }, { done: true }]);
  assert.equal(seenImages.length, 1);
  assert.ok(Buffer.isBuffer(seenImages[0]), 'image stays raw binary Buffer without base64 on wire');
  assert.deepEqual(seenImages[0], jpeg);

  // In-band CANCEL aborts stream 1 WITHOUT closing the socket!
  sendCancel(1);
  for (let i = 0; i < 100 && !cancelledSlow; i++) await new Promise(go => setTimeout(go, 10));
  assert.ok(cancelledSlow, 'in-band CANCEL aborted slow stream');
  assert.equal(link.destroyed, false, 'socket remains open after in-band cancel');

  // Stream 3 runs immediately on the exact same open socket.
  sendReq(3, question({ model: 'fast:x', messages: [{ owner: true, text: 'after-cancel' }] }));
  await readUntil(() => byStream.get(3)?.some(m => m.done));
  assert.deepEqual(byStream.get(3), [{ text: 'fast:after-cancel' }, { done: true }]);
});

test('isContinuation preserves live bridge KV cache across ModelTurn.shortened compaction', () => {
  const goal = { owner: true, text: 'The owner says: do all of it\nThe screen now:' };
  const prev = [goal, { owner: false, text: '{"do":"open","app":"Settings"}' }];
  for (let i = 0; i < 29; i++) {
    prev.push({ owner: true, text: `report ${i}` });
    prev.push({ owner: false, text: `{"do":"tap","on":"row ${i}"}` });
  }
  prev.push({ owner: true, text: 'report 29' });
  const prevReply = '{"do":"tap","on":"row 29"}';
  // Simulate ModelTurn.shortened keeping [goal, {"do":"look"}, ...last 38] + [prevReply, nextUser]
  const compacted = [goal, { owner: false, text: '{"do":"look"}' }, ...prev.slice(-38), { owner: false, text: prevReply }, { owner: true, text: 'report 30' }];
  assert.ok(isContinuation(prev, prevReply, compacted), 'compacted continuation preserves live session');
  // Tampering with the previous reply still rejects reuse.
  const broken = [...compacted.slice(0, -2), { owner: false, text: '{"do":"say","text":"stopped"}' }, { owner: true, text: 'report 30' }];
  assert.ok(!isContinuation(prev, prevReply, broken), 'mismatched reply still rejects reuse');
});

test('the link names a network the phone can reach', () => {
  const on = address => [{ family: 'IPv4', internal: false, address }];
  assert.equal(address({ 'vEthernet (WSL (Hyper-V firewall))': on('172.28.0.1'), Tailscale: on('100.64.0.2'), 'Wi-Fi': on('192.168.1.20') }), '192.168.1.20');
  assert.equal(address({ Ethernet: on('169.254.3.4'), WLAN: on('10.0.0.8') }), '10.0.0.8');
  assert.equal(address({ utun4: on('100.64.0.2'), en1: on('192.168.1.6'), en0: on('192.168.1.5') }), '192.168.1.5');
  assert.equal(address({ 'vEthernet (Default Switch)': on('172.20.0.1') }), undefined);
});
test('an app asks for a code as a line and takes the bridge with it when it ends', { timeout: 10_000 }, async t => {
  const folder = mkdtempSync(join(tmpdir(), 'kestrel-')); t.after(() => rmSync(folder, { recursive: true, force: true }));
  const spare = createServer().listen(0); await once(spare, 'listening'); const { port } = spare.address(); spare.close(); await once(spare, 'close');
  const child = spawn(process.execPath, [fileURLToPath(new URL('mac.mjs', import.meta.url)), '--app'], { env: { ...process.env, KESTREL_BRIDGE_FOLDER: folder, PORT: port, HOST_NAME: '10.0.0.9' }, stdio: ['pipe', 'pipe', 'inherit'] });
  t.after(() => child.kill());
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator](), next = async () => { for (;;) { const line = JSON.parse((await lines.next()).value); if (!('log' in line)) return line; } };
  assert.deepEqual(await next(), { ready: true, tag: tag(Buffer.from(JSON.parse(readFileSync(join(folder, 'bridge.json'))).key, 'base64url')), port });
  assert.deepEqual(await next(), { devices: [] });
  assert.deepEqual(await next(), { away: { on: false, state: 'off' } });
  child.stdin.write('{"do":"code"}\n');
  const saved = JSON.parse(readFileSync(join(folder, 'bridge.json'))).key, { link } = await next();
  assert.equal(link, `mobiledive://mac?h=10.0.0.9&p=${port}&k=${JSON.parse(readFileSync(join(folder, 'devices.json'))).code.key}&i=${saved}`);
  const code = Buffer.from(new URL(link).searchParams.get('k'), 'base64url'), body = question({ kind: 'pair', messages: [{ owner: true, text: '{"id":"a1","name":"iPad"}' }] });
  const [{ text }] = await ask(port, close(Buffer.from(JSON.stringify(body)), code, 'ask'), body.id, code);
  assert.equal(Buffer.from(text, 'base64url').length, 32);
  const { devices } = await next();
  assert.deepEqual(devices.map(({ id, name }) => ({ id, name })), [{ id: 'a1', name: 'iPad' }]);
  child.stdin.write('{"do":"remove","id":"a1"}\n');
  assert.deepEqual(await next(), { devices: [] });
  child.stdin.end();
  assert.deepEqual(await once(child, 'exit'), [0, null]);
});
test('each device has its own key and can be removed alone', { timeout: 10_000 }, async t => {
  const folder = mkdtempSync(join(tmpdir(), 'kestrel-')); t.after(() => rmSync(folder, { recursive: true, force: true }));
  let clock = Date.now();
  const devices = pairedDevices(folder, { now: () => clock }), raw = text => Buffer.from(text, 'base64url');
  const listen = async options => { const server = serve(key, engines, { devices, link: () => 'L', ...options }).listen(0, '127.0.0.1'); t.after(() => server.close()); await once(server, 'listening'); return server.address().port; };
  const inner = await listen({}), outer = await listen({ outside: true });
  const send = (k, body = question(), port = outer) => ask(port, close(Buffer.from(JSON.stringify(body)), k, 'ask'), body.id, k);
  const pair = (k, id, name) => send(k, question({ kind: 'pair', messages: [{ owner: true, text: JSON.stringify({ id, name }) }] }));
  const refused = [{ error: 'key' }], planned = [{ text: 'a' }, { text: 'b' }, { done: true }];

  // The key that names this computer is in every code, so it opens nothing from outside.
  assert.deepEqual(await send(key), []);
  assert.deepEqual(await send(key, question(), inner), planned, 'the app on this computer');
  assert.deepEqual(await send(key, question({ kind: 'code' }), inner), [{ text: '{"link":"L"}' }, { done: true }]);

  const code = raw(devices.code().key);
  assert.equal(devices.code().key, code.toString('base64url'), 'looking twice shows the same code');
  assert.deepEqual(await send(code), refused, 'a code only pairs');
  const phone = raw((await pair(code, 'p', 'iPhone'))[0].text);
  assert.deepEqual(await pair(code, 'x', 'Thief'), refused, 'a code works once');
  const pad = raw((await pair(raw(devices.code().key), 'q', 'iPhone'))[0].text);
  assert.deepEqual(devices.list().map(one => one.name), ['iPhone', 'iPhone 2']);
  assert.deepEqual(await send(phone), planned);
  for (const kind of ['code', 'devices', 'remove', 'pair']) assert.ok((await send(phone, question({ kind })))[0].error, `a phone can't ask for ${kind}`);

  devices.remove('p');
  assert.deepEqual(await send(phone), refused, 'removed');
  assert.deepEqual(await send(pad), planned, 'the other one stays');

  // Pairing again replaces the old key and keeps one entry.
  const again = raw((await pair(raw(devices.code().key), 'q', 'iPad'))[0].text);
  assert.deepEqual([await send(pad), await send(again)], [refused, planned]);
  assert.deepEqual(devices.list().map(one => one.name), ['iPad']);

  const late = raw(devices.code().key);
  clock += codeLife + 1;
  assert.deepEqual(await pair(late, 'z', 'Late'), refused, 'a code runs out');
});

test('a planner nobody uses goes, and one that is planning stays', async () => {
  const { Accounts } = await import('./accounts.mjs');
  const made = [];
  let go;
  const accounts = new Accounts(async () => [{ id: 'main', main: true, options: {} }], () => {
    const engine = { closed: false, close() { this.closed = true; }, choices: async () => [], async *plan() { yield 'a'; await new Promise(on => { go = on; }); yield 'b'; } };
    made.push(engine);
    return engine;
  }, { idle: 30 });
  const pause = ms => new Promise(on => setTimeout(on, ms));
  const plan = accounts.plan({}, new AbortController().signal);
  assert.equal((await plan.next()).value, 'a');
  await pause(90);
  assert.equal(made[0].closed, false, 'it is in the middle of a plan');
  const rest = plan.next();
  go();
  assert.equal((await rest).value, 'b');
  assert.equal((await plan.next()).done, true);
  await pause(90);
  assert.equal(made[0].closed, true);
  await accounts.choices();
  assert.equal(made.length, 2, 'the next question starts it again');
  accounts.close();
});

test('the bridge ends with the app that started it, even one that was killed', unixOnly, async () => {
  const folder = mkdtempSync(join(tmpdir(), 'kestrel-life-'));
  const port = await new Promise(on => { const s = createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => on(port)); }); });
  const bridge = spawn(process.execPath, [fileURLToPath(new URL('./mac.mjs', import.meta.url)), '--app'], { env: { ...process.env, PORT: String(port), HOST_NAME: '127.0.0.1', KESTREL_BRIDGE_FOLDER: folder }, stdio: ['pipe', 'pipe', 'ignore'] });
  await once(createInterface({ input: bridge.stdout }), 'line');
  bridge.stdin.destroy();
  await once(bridge, 'exit');
  rmSync(folder, { recursive: true, force: true });
});

test('a bridge that was killed stops being announced', { skip: process.platform !== 'darwin' && 'only a Mac announces it this way' }, async () => {
  const folder = mkdtempSync(join(tmpdir(), 'kestrel-announce-'));
  const port = await new Promise(on => { const s = createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => on(port)); }); });
  const bridge = spawn(process.execPath, [fileURLToPath(new URL('./mac.mjs', import.meta.url)), '--app'], { env: { ...process.env, PORT: String(port), HOST_NAME: '127.0.0.1', KESTREL_BRIDGE_FOLDER: folder }, stdio: ['pipe', 'pipe', 'ignore'] });
  const [line] = await once(createInterface({ input: bridge.stdout }), 'line');
  const announced = () => new Promise(on => spawn('/usr/bin/pgrep', ['-f', `^/usr/bin/dns-sd -R ${JSON.parse(line).tag}`], { stdio: 'ignore' }).on('exit', code => on(code === 0)));
  const becomes = async wanted => { for (let n = 0; n < 60; n++) { if (await announced() === wanted) return true; await new Promise(on => setTimeout(on, 50)); } return false; };
  assert.ok(await becomes(true));
  bridge.kill('SIGKILL');
  assert.ok(await becomes(false));
  rmSync(folder, { recursive: true, force: true });
});

test('a bridge that is told later where programs are waits with those that need them, and with nothing else', unixOnly, async () => {
  const folder = mkdtempSync(join(tmpdir(), 'kestrel-path-'));
  const port = await new Promise(on => { const s = createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => on(port)); }); });
  const bridge = spawn(process.execPath, [fileURLToPath(new URL('./mac.mjs', import.meta.url)), '--app'], { env: { ...process.env, PATH: '/usr/bin:/bin', PORT: String(port), HOST_NAME: '127.0.0.1', KESTREL_BRIDGE_FOLDER: folder, KESTREL_PATH: 'later' }, stdio: ['pipe', 'pipe', 'ignore'] });
  await once(createInterface({ input: bridge.stdout }), 'line');
  const own = Buffer.from(JSON.parse(readFileSync(join(folder, 'bridge.json'), 'utf8')).key, 'base64url');
  const send = kind => { const q = question({ kind }); return ask(port, close(Buffer.from(JSON.stringify(q)), own, 'ask'), q.id, own); };
  assert.equal(JSON.parse((await send('devices'))[0].text).devices.length, 0);
  let answered = false;
  const accounts = send('accounts').then(said => { answered = true; return said; });
  await new Promise(on => setTimeout(on, 150));
  assert.equal(answered, false);
  bridge.stdin.write(JSON.stringify({ do: 'path', path: '/usr/bin:/bin' }) + '\n');
  assert.ok(Array.isArray((await accounts)[0].accounts));
  bridge.stdin.end();
  await once(bridge, 'exit');
  rmSync(folder, { recursive: true, force: true });
});

test('the list of controls goes with its picture and never costs the session', () => {
  const plan = '{"do":"tap","n":3,"on":"Motion"}', list = '\nCONTROLS ON THIS PICTURE (number, label, middle)\n1 General 500,300\n2 The screen now: 500,400';
  const sent = [{ owner: true, text: 'The owner says: stop animations\nThe screen now:' + list }];
  const next = [{ owner: true, text: 'The owner says: stop animations\nThe screen now:' }, { owner: false, text: plan }, { owner: true, text: 'What happened' + list }];
  assert.ok(isContinuation(sent, plan, next));
  assert.ok(!isContinuation([{ owner: true, text: 'The owner says: something else' + list }], plan, next));
});
