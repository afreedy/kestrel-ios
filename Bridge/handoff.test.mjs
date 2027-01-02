import test from 'node:test';
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { connect } from 'node:net';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';
import {
  close, closeRaw, open, openRaw, Door,
  encodeFrame, packRequestPayload, FRAME_MAGIC, FRAME_HEADER_LEN, FRAME_REQUEST, FRAME_DATA,
} from './seal.mjs';
import { serve } from './mac.mjs';
import { pairedDevices } from './devices.mjs';
import { handoffBroker, handoffLife, normalizeHandoff } from './handoff.mjs';
import { Claude } from './claude.mjs';

const mainKey = Buffer.alloc(32, 11);

function makeHandoff(overrides = {}) {
  const nowSec = Math.floor(Date.now() / 1000);
  return {
    version: 1,
    id: randomUUID().toLowerCase(),
    sourceDevice: 'iPhone',
    sourceApp: 'com.apple.mobilesafari',
    target: 'mac',
    createdAt: nowSec,
    expiresAt: nowSec + 600,
    originalRequest: 'Find the 9:40 Singapore Airlines flight and fill in my details',
    summary: 'Find the 9:40 flight to Tokyo and fill in the booking form.',
    goal: 'Open the 9:40 SQ638 booking page and fill in passenger details',
    done: ['Searched SIN to NRT for Friday', 'Selected SQ638 09:40'],
    left: ['Open the booking page on Mac', 'Fill in passenger details'],
    unsure: ['Tap Continue may not have submitted'],
    details: ['URL: https://example.com/sq638', 'Flight: SQ638'],
    caveat: 'Unsaved form draft stayed on iPhone.',
    recordedSteps: [
      { action: 'Open Safari', status: 'done' },
      { action: 'Tap Continue', status: 'unsure', note: 'SENT, NOT CONFIRMED' },
    ],
    conversation: [
      { owner: true, text: 'Find the 9:40 flight to Tokyo' },
      { owner: false, text: 'Found SQ638 departing at 09:40.' },
    ],
    ...overrides,
  };
}

class BinaryClient {
  constructor(port, key, greetingKey = key) {
    this.key = key;
    this.greetingKey = greetingKey;
    this.nextStreamId = 1;
    this.streams = new Map();
    this.buf = Buffer.alloc(0);
    this.greeted = false;
    this.socket = connect(port, '127.0.0.1');
    this.ready = new Promise((resolve, reject) => {
      this._resolveReady = resolve;
      this._rejectReady = reject;
    });
    this.socket.on('error', err => this._rejectReady(err));
    this.socket.on('close', () => {
      for (const s of this.streams.values()) s.close();
      this.streams.clear();
    });
    this.socket.on('data', chunk => this._onData(chunk));
  }

  _onData(chunk) {
    this.buf = this.buf.length ? Buffer.concat([this.buf, chunk]) : chunk;
    if (!this.greeted) {
      const nl = this.buf.indexOf(10);
      if (nl < 0) return;
      const line = this.buf.subarray(0, nl).toString('utf8');
      this.buf = this.buf.subarray(nl + 1);
      try {
        open(line, this.greetingKey, 'here');
        this.greeted = true;
        this._resolveReady();
      } catch (err) {
        this._rejectReady(err);
        return;
      }
    }
    while (this.buf.length >= FRAME_HEADER_LEN) {
      assert.equal(this.buf[0], FRAME_MAGIC);
      const type = this.buf[1];
      const sid = this.buf.readUInt32BE(2);
      const len = this.buf.readUInt32BE(6);
      if (this.buf.length < FRAME_HEADER_LEN + len) break;
      const payload = this.buf.subarray(FRAME_HEADER_LEN, FRAME_HEADER_LEN + len);
      this.buf = this.buf.subarray(FRAME_HEADER_LEN + len);
      if (type !== FRAME_DATA) continue;
      const slot = this.streams.get(sid);
      if (!slot) continue;
      const msg = JSON.parse(openRaw(payload, this.key, `v2:ans:${sid}:${slot.seq++}`).toString('utf8'));
      slot.push(msg);
      if (msg.done || msg.error) {
        this.streams.delete(sid);
        slot.close();
      }
    }
  }

  openStream(body) {
    const sid = this.nextStreamId++;
    const queue = [];
    let waiter = null;
    let closed = false;
    const slot = {
      seq: 0,
      push(msg) {
        if (waiter) { const r = waiter; waiter = null; r({ value: msg, done: false }); }
        else queue.push(msg);
      },
      close() {
        closed = true;
        if (waiter) { const r = waiter; waiter = null; r({ value: undefined, done: true }); }
      },
    };
    this.streams.set(sid, slot);
    const full = { id: randomUUID(), at: Math.floor(Date.now() / 1000), keep: true, ...body };
    const packed = packRequestPayload(full);
    const sealed = closeRaw(packed, this.key, `v2:ask:${sid}`);
    this.socket.write(encodeFrame(FRAME_REQUEST, sid, sealed));
    return {
      streamId: sid,
      async next() {
        if (queue.length) return { value: queue.shift(), done: false };
        if (closed) return { value: undefined, done: true };
        return new Promise(resolve => { waiter = resolve; });
      },
      async collect() {
        const out = [];
        while (true) {
          const item = await this.next();
          if (item.done) return out;
          out.push(item.value);
        }
      },
    };
  }

  close() {
    this.socket.destroy();
  }
}

test('normalizeHandoff validates fields, clamps TTL, and rejects images or oversized payloads', () => {
  const fixedNow = 1_800_000_000_000;
  const nowSec = Math.floor(fixedNow / 1000);
  const valid = normalizeHandoff(makeHandoff({
    createdAt: nowSec,
    expiresAt: nowSec + 99_999, // asks for way beyond 10 minutes
    summary: '  Finish booking\x00\x07  ',
  }), { now: () => fixedNow });
  assert.ok(valid);
  assert.equal(valid.summary, 'Finish booking');
  assert.equal(valid.expiresAt, nowSec + Math.floor(handoffLife / 1000));

  assert.equal(normalizeHandoff(makeHandoff({ image: 'data:image/jpeg;base64,abc' }), { now: () => fixedNow }), null);
  assert.equal(normalizeHandoff(makeHandoff({ screenshot: 'abc' }), { now: () => fixedNow }), null);
  assert.equal(normalizeHandoff(makeHandoff({
    conversation: [{ owner: true, text: 'hi', image: 'abc' }],
  }), { now: () => fixedNow }), null);
  assert.equal(normalizeHandoff(makeHandoff({ version: 2 }), { now: () => fixedNow }), null);
  assert.equal(normalizeHandoff(makeHandoff({ id: '../bad' }), { now: () => fixedNow }), null);
  assert.equal(normalizeHandoff(makeHandoff({ target: 'fridge' }), { now: () => fixedNow }), null);
  assert.equal(normalizeHandoff(makeHandoff({ expiresAt: nowSec - 1 }), { now: () => fixedNow }), null);
  assert.equal(normalizeHandoff(makeHandoff({ originalRequest: '', summary: '', goal: '' }), { now: () => fixedNow }), null);
  assert.equal(normalizeHandoff(makeHandoff({ details: ['x'.repeat(40_000)] }), { now: () => fixedNow }), null);
});

test('handoffBroker enforces opt-in, two-phase claim, single-use, rejection, cancellation, timeout, and expiry', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'kestrel-handoff-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));

  let clock = 1_800_000_000_000;
  const broker = handoffBroker(dir, { now: () => clock, ttl: 600_000, ackTimeout: 250 });

  // 1. Off by default.
  assert.equal(broker.enabled(), false);
  const first = makeHandoff({ createdAt: Math.floor(clock / 1000), expiresAt: Math.floor(clock / 1000) + 600 });
  assert.deepEqual(await broker.send(first), { ok: false, reason: 'disabled' });

  // 2. Enabled, but no desktop app watching -> unavailable immediately.
  writeFileSync(join(dir, 'handoff'), 'on');
  assert.equal(broker.enabled(), true);
  assert.deepEqual(await broker.send(first), { ok: false, reason: 'unavailable', id: first.id });

  // 3. Two-phase claim with watcher.
  const received = [];
  const watchAbort = new AbortController();
  broker.watch(event => received.push(event), watchAbort.signal);

  const sendPromise = broker.send(first, { fromDeviceId: 'iphone-1' });
  assert.equal(received.length, 1);
  assert.equal(received[0].event, 'incoming');
  assert.equal(received[0].handoff.id, first.id);

  const replyResult = broker.reply({ id: first.id, accept: true, target: 'Afreed Mac' });
  assert.deepEqual(replyResult, { ok: true, status: 'claimed', id: first.id, target: 'Afreed Mac' });
  assert.deepEqual(await sendPromise, { ok: true, status: 'claimed', id: first.id, target: 'Afreed Mac' });

  // 4. Single-use: neither replay send nor replay claim is allowed.
  assert.deepEqual(broker.reply({ id: first.id, accept: true }), { ok: false, reason: 'consumed', id: first.id });
  assert.deepEqual(await broker.send(first), { ok: false, reason: 'consumed', id: first.id });

  // 5. Rejection (e.g. locked screen) returns reason to sender without consuming future attempts.
  const second = makeHandoff({ createdAt: Math.floor(clock / 1000), expiresAt: Math.floor(clock / 1000) + 600 });
  const p2 = broker.send(second, { fromDeviceId: 'iphone-1' });
  assert.deepEqual(broker.reply({ id: second.id, accept: false, reason: 'locked' }), { ok: true, status: 'rejected', id: second.id, reason: 'locked' });
  assert.deepEqual(await p2, { ok: false, reason: 'locked', id: second.id });

  // 6. Sender disconnect cancels cleanly so a late Mac reply cannot start a ghost task.
  const third = makeHandoff({ createdAt: Math.floor(clock / 1000), expiresAt: Math.floor(clock / 1000) + 600 });
  const callerAbort = new AbortController();
  const p3 = broker.send(third, { fromDeviceId: 'iphone-1', signal: callerAbort.signal });
  callerAbort.abort();
  assert.deepEqual(await p3, { ok: false, reason: 'cancelled', id: third.id });
  assert.deepEqual(broker.reply({ id: third.id, accept: true }), { ok: false, reason: 'cancelled', id: third.id });

  // 7. Ack timeout clears pending cleanly.
  const fourth = makeHandoff({ createdAt: Math.floor(clock / 1000), expiresAt: Math.floor(clock / 1000) + 600 });
  assert.deepEqual(await broker.send(fourth, { fromDeviceId: 'iphone-1' }), { ok: false, reason: 'timeout', id: fourth.id });
  assert.equal(broker.status().pending, 0);

  // 8. Turning setting off mid-flight refuses claim.
  const fifth = makeHandoff({ createdAt: Math.floor(clock / 1000), expiresAt: Math.floor(clock / 1000) + 600 });
  const p5 = broker.send(fifth, { fromDeviceId: 'iphone-1' });
  writeFileSync(join(dir, 'handoff'), 'off');
  assert.deepEqual(broker.reply({ id: fifth.id, accept: true }), { ok: false, reason: 'disabled', id: fifth.id });
  assert.deepEqual(await p5, { ok: false, reason: 'disabled', id: fifth.id });

  // 9. Advance past TTL -> consumed entries expire cleanly.
  clock += 601_000;
  assert.equal(broker.status().pending, 0);
  watchAbort.abort();
  assert.equal(broker.status().watcherReady, false);
});

test('handoffBroker queues Mac -> phone/iPad handoffs with target isolation, single-use claim, cancel, no_devices, and TTL expiry', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'kestrel-handoff-queue-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));

  let clock = 1_800_000_000_000;
  let paired = false;
  const broker = handoffBroker(dir, {
    now: () => clock,
    ttl: 600_000,
    ackTimeout: 250,
    hasDevices: () => paired,
  });

  const makeToDevice = (target = 'phone', overrides = {}) => makeHandoff({
    sourceDevice: 'Mac',
    sourceApp: 'com.apple.Safari',
    target,
    createdAt: Math.floor(clock / 1000),
    expiresAt: Math.floor(clock / 1000) + 600,
    ...overrides,
  });

  // 1. Off by default blocks send, pending, claim, and cancel.
  const first = makeToDevice('phone');
  assert.deepEqual(await broker.send(first, { fromMain: true }), { ok: false, reason: 'disabled' });
  assert.deepEqual(broker.pending({ target: 'phone' }), { ok: false, reason: 'disabled', handoff: null });
  assert.deepEqual(broker.claim({ target: 'phone' }), { ok: false, reason: 'disabled' });
  assert.deepEqual(broker.cancel({ id: first.id }), { ok: false, reason: 'disabled' });

  writeFileSync(join(dir, 'handoff'), 'on');

  // 2. Remote device cannot queue a phone/iPad handoff; Mac needs at least one paired device.
  assert.deepEqual(await broker.send(first, { fromDeviceId: 'iphone-1', fromMain: false }), { ok: false, reason: 'forbidden', id: first.id });
  assert.deepEqual(await broker.send(first, { fromMain: true }), { ok: false, reason: 'no_devices', id: first.id });

  // 3. Pair a device and watch on Mac; Mac queues for phone.
  paired = true;
  const watchEvents = [];
  const watchAbort = new AbortController();
  broker.watch(event => watchEvents.push(event), watchAbort.signal);

  assert.deepEqual(await broker.send(first, { fromMain: true }), { ok: true, status: 'queued', id: first.id, target: 'phone' });
  assert.equal(broker.status().queued, 1);

  // 4. Strict iPhone vs iPad target isolation and non-destructive pending peek.
  assert.deepEqual(broker.pending({ target: 'ipad' }), { ok: true, handoff: null });
  const peek1 = broker.pending({ target: 'phone' });
  const peek2 = broker.pending({ target: 'phone' });
  assert.equal(peek1.ok, true);
  assert.equal(peek1.handoff?.id, first.id);
  assert.equal(peek2.handoff?.id, first.id);

  // Wrong target cannot claim a phone handoff by id.
  assert.deepEqual(broker.claim({ id: first.id, target: 'ipad' }), { ok: false, reason: 'expired', id: first.id });

  // 5. Atomic single-use claim by id consumes queue and notifies Mac watcher.
  const claimed = broker.claim({ id: first.id, target: 'phone' });
  assert.equal(claimed.ok, true);
  assert.equal(claimed.status, 'claimed');
  assert.equal(claimed.target, 'phone');
  assert.equal(claimed.handoff?.id, first.id);
  assert.equal(broker.status().queued, 0);
  assert.deepEqual(broker.pending({ target: 'phone' }), { ok: true, handoff: null });
  assert.deepEqual(watchEvents.at(-1), { event: 'claimed', id: first.id, target: 'phone' });

  // Replaying claim or re-sending the same id is refused.
  assert.deepEqual(broker.claim({ id: first.id, target: 'phone' }), { ok: false, reason: 'consumed', id: first.id });
  assert.deepEqual(await broker.send(first, { fromMain: true }), { ok: false, reason: 'consumed', id: first.id });

  // 6. Auto-claim without an id (e.g. Action Button / Control Center start).
  const second = makeToDevice('phone');
  assert.equal((await broker.send(second, { fromMain: true })).status, 'queued');
  const autoClaimed = broker.claim({ target: 'phone' });
  assert.equal(autoClaimed.ok, true);
  assert.equal(autoClaimed.handoff?.id, second.id);
  assert.deepEqual(broker.claim({ target: 'phone' }), { ok: false, reason: 'none' });

  // 7. Dismiss/cancel clears the queue and blocks subsequent claim.
  const third = makeToDevice('phone');
  assert.equal((await broker.send(third, { fromMain: true })).status, 'queued');
  assert.deepEqual(broker.cancel({ id: third.id, target: 'phone' }), { ok: true, status: 'cancelled', id: third.id });
  assert.deepEqual(broker.pending({ target: 'phone' }), { ok: true, handoff: null });
  assert.deepEqual(broker.claim({ id: third.id, target: 'phone' }), { ok: false, reason: 'consumed', id: third.id });

  // 8. TTL expiry clears unclaimed queued handoff after 10 minutes.
  const fourth = makeToDevice('ipad');
  assert.equal((await broker.send(fourth, { fromMain: true })).status, 'queued');
  clock += 601_000;
  assert.deepEqual(broker.pending({ target: 'ipad' }), { ok: true, handoff: null });
  assert.deepEqual(broker.claim({ id: fourth.id, target: 'ipad' }), { ok: false, reason: 'expired', id: fourth.id });
  watchAbort.abort();
});

test('encrypted bridge routes phone -> Mac handoff, blocks remote watch/reply, and works over away door', { timeout: 10_000 }, async t => {
  const dir = mkdtempSync(join(tmpdir(), 'kestrel-bridge-handoff-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, 'handoff'), 'on');

  const devices = pairedDevices(dir);
  const code = devices.code();
  const phoneKeyB64 = devices.trade(Buffer.from(code.key, 'base64url'), { id: 'iphone-1', name: 'iPhone' });
  const phoneKey = Buffer.from(phoneKeyB64, 'base64url');

  const door = new Door(mainKey);
  const handoff = handoffBroker(dir, { ackTimeout: 3_000 });
  const engines = {
    fake: { async *plan() { yield '{"do":"done"}'; }, choices: async () => [] },
  };

  const localServer = serve(mainKey, engines, { door, devices, handoff }).listen(0, '127.0.0.1');
  const awayServer = serve(mainKey, engines, { door, devices, handoff, outside: true }).listen(0, '127.0.0.1');
  t.after(() => { localServer.close(); awayServer.close(); });
  await Promise.all([
    new Promise(go => localServer.once('listening', go)),
    new Promise(go => awayServer.once('listening', go)),
  ]);
  const localPort = localServer.address().port;
  const awayPort = awayServer.address().port;

  const macClient = new BinaryClient(localPort, mainKey);
  const phoneClient = new BinaryClient(localPort, phoneKey, mainKey);
  const awayPhoneClient = new BinaryClient(awayPort, phoneKey, mainKey);
  t.after(() => { macClient.close(); phoneClient.close(); awayPhoneClient.close(); });
  await Promise.all([macClient.ready, phoneClient.ready, awayPhoneClient.ready]);

  // Remote phone must NEVER be allowed to watch or reply to handoffs (local or away).
  const badWatch = await phoneClient.openStream({ kind: 'handoff-watch' }).collect();
  assert.deepEqual(badWatch, [{ error: 'service' }]);
  const badReply = await phoneClient.openStream({
    kind: 'handoff-reply',
    messages: [{ owner: true, text: JSON.stringify({ id: 'abc', accept: true }) }],
  }).collect();
  assert.deepEqual(badReply, [{ error: 'service' }]);
  const badAwayWatch = await awayPhoneClient.openStream({ kind: 'handoff-watch' }).collect();
  assert.deepEqual(badAwayWatch, [{ error: 'service' }]);

  // Local Mac app opens handoff-watch and receives ready event.
  const watchStream = macClient.openStream({ kind: 'handoff-watch' });
  const readyFrame = await watchStream.next();
  assert.equal(JSON.parse(readyFrame.value.text).event, 'ready');

  // Paired phone sends handoff over the away/internet door -> local Mac receives & claims it.
  const pkg = makeHandoff();
  const phoneSend = awayPhoneClient.openStream({
    kind: 'handoff',
    messages: [{ owner: true, text: JSON.stringify({ op: 'send', handoff: pkg }) }],
  }).collect();

  const incomingFrame = await watchStream.next();
  const incoming = JSON.parse(incomingFrame.value.text);
  assert.equal(incoming.event, 'incoming');
  assert.equal(incoming.handoff.id, pkg.id);
  assert.equal(incoming.handoff.originalRequest, pkg.originalRequest);

  const macReply = await macClient.openStream({
    kind: 'handoff-reply',
    messages: [{ owner: true, text: JSON.stringify({ id: pkg.id, accept: true, target: 'Test Mac' }) }],
  }).collect();
  assert.equal(JSON.parse(macReply[0].text).status, 'claimed');

  const phoneOutcome = await phoneSend;
  assert.deepEqual(JSON.parse(phoneOutcome[0].text), { ok: true, status: 'claimed', id: pkg.id, target: 'Test Mac' });
  assert.deepEqual(phoneOutcome[1], { done: true });

  // Mac -> iPhone handoff over the encrypted bridge (with Away pickup + remote queue blocking).
  const toPhone = makeHandoff({ sourceDevice: 'Mac', target: 'phone', goal: 'Send dinner time to Alex in Messages' });
  const badRemoteQueue = await awayPhoneClient.openStream({
    kind: 'handoff',
    messages: [{ owner: true, text: JSON.stringify({ op: 'send', handoff: toPhone }) }],
  }).collect();
  assert.deepEqual(JSON.parse(badRemoteQueue[0].text), { ok: false, reason: 'forbidden', id: toPhone.id });

  const macQueue = await macClient.openStream({
    kind: 'handoff',
    messages: [{ owner: true, text: JSON.stringify({ op: 'send', handoff: toPhone }) }],
  }).collect();
  assert.deepEqual(JSON.parse(macQueue[0].text), { ok: true, status: 'queued', id: toPhone.id, target: 'phone' });

  const awayPeek = await awayPhoneClient.openStream({
    kind: 'handoff',
    messages: [{ owner: true, text: JSON.stringify({ op: 'pending', target: 'phone' }) }],
  }).collect();
  assert.equal(JSON.parse(awayPeek[0].text).handoff.id, toPhone.id);

  const awayClaim = await awayPhoneClient.openStream({
    kind: 'handoff',
    messages: [{ owner: true, text: JSON.stringify({ op: 'claim', id: toPhone.id, target: 'phone' }) }],
  }).collect();
  const claimedPayload = JSON.parse(awayClaim[0].text);
  assert.equal(claimedPayload.ok, true);
  assert.equal(claimedPayload.status, 'claimed');
  assert.equal(claimedPayload.handoff.goal, 'Send dinner time to Alex in Messages');

  const macClaimedNotice = JSON.parse((await watchStream.next()).value.text);
  assert.deepEqual(macClaimedNotice, { event: 'claimed', id: toPhone.id, target: 'phone' });

  const replayClaim = await awayPhoneClient.openStream({
    kind: 'handoff',
    messages: [{ owner: true, text: JSON.stringify({ op: 'claim', id: toPhone.id, target: 'phone' }) }],
  }).collect();
  assert.deepEqual(JSON.parse(replayClaim[0].text), { ok: false, reason: 'consumed', id: toPhone.id });

  // Swift <-> Node cross-wire verification when Tests/Flight/Plan.sh runs this suite.
  const swiftClient = process.env.KESTREL_SWIFT_TEST_CLIENT;
  if (swiftClient) {
    const pairLink = `mobiledive://mac?h=127.0.0.1&p=${localPort}&k=${phoneKeyB64}&i=${mainKey.toString('base64url')}`;
    const runSwift = args => new Promise((resolve, reject) => {
      execFile(swiftClient, args, {
        env: { ...process.env, KESTREL_TEST_PAIR: pairLink },
        timeout: 8_000,
      }, (err, stdout, stderr) => {
        if (err) reject(new Error(`${err.message}\n${stderr}\n${stdout}`));
        else resolve(stdout.trim());
      });
    });

    const swiftOut = runSwift(['--handoff', 'send', 'Book SQ638 on Mac']);

    const swiftIncomingFrame = await watchStream.next();
    const swiftIncoming = JSON.parse(swiftIncomingFrame.value.text);
    assert.equal(swiftIncoming.event, 'incoming');
    assert.equal(swiftIncoming.handoff.goal, 'Book SQ638 on Mac');
    assert.equal(swiftIncoming.handoff.unsure.length, 1);

    await macClient.openStream({
      kind: 'handoff-reply',
      messages: [{ owner: true, text: JSON.stringify({ id: swiftIncoming.handoff.id, accept: true, target: 'Swift-Verified Mac' }) }],
    }).collect();

    assert.equal(await swiftOut, 'claimed:Swift-Verified Mac');

    // Now test Mac -> Swift iOS pending + claim cross-wire.
    const swiftPkg = makeHandoff({ sourceDevice: 'Mac', target: 'phone', goal: 'Continue in Messages on iPhone' });
    const queuedSwift = await macClient.openStream({
      kind: 'handoff',
      messages: [{ owner: true, text: JSON.stringify({ op: 'send', handoff: swiftPkg }) }],
    }).collect();
    assert.equal(JSON.parse(queuedSwift[0].text).status, 'queued');

    assert.equal(await runSwift(['--handoff', 'pending', 'phone']), 'pending:Continue in Messages on iPhone');
    assert.equal(await runSwift(['--handoff', 'claim', 'phone']), 'claimed:Continue in Messages on iPhone');
    assert.equal(await runSwift(['--handoff', 'claim', 'phone']), 'none');
  }
});

test('Claude warm pool retains a warm spare for the previous device across iPhone <-> Mac swaps', () => {
  const claude = new Claude({ command: 'fake' });
  let nextId = 1;
  const killed = [];
  claude.start = (rules, model, effort, fast = false) => {
    const id = nextId++;
    const proc = {
      id,
      for: JSON.stringify([rules, model, effort ?? null, Boolean(fast)]),
      alive: true,
      kill() { this.alive = false; killed.push(id); },
    };
    return proc;
  };

  // Warm iPhone rules -> 2 spares.
  claude.warm({ rules: 'IPHONE_RULES', model: 'sonnet', effort: 'low' });
  assert.equal(claude.spares.length, 2);
  const iphoneIds = claude.spares.map(p => p.id);

  // Swap to Mac rules -> 2 Mac spares + 1 retained iPhone spare (other iPhone spare killed).
  claude.warm({ rules: 'MAC_RULES', model: 'sonnet', effort: 'low' });
  assert.equal(claude.spares.length, 3);
  assert.equal(claude.spares.filter(p => p.for.includes('MAC_RULES')).length, 2);
  assert.equal(claude.spares.filter(p => p.for.includes('IPHONE_RULES')).length, 1);

  // Swap back to iPhone -> takes the ALREADY-WARM retained iPhone spare (no cold spawn!).
  const taken = claude.takeSpare('IPHONE_RULES', 'sonnet', 'low');
  assert.ok(iphoneIds.includes(taken.id), 'reused retained warm iPhone spare across Mac swap');
  assert.equal(claude.spares.filter(p => p.for.includes('IPHONE_RULES')).length, 2);
  assert.equal(claude.spares.filter(p => p.for.includes('MAC_RULES')).length, 1);

  // Introducing a 3rd rules key evicts the oldest secondary key cleanly.
  claude.warm({ rules: 'IPAD_RULES', model: 'sonnet', effort: 'low' });
  assert.equal(claude.spares.filter(p => p.for.includes('MAC_RULES')).length, 0);
  assert.equal(claude.spares.length, 3);
  assert.ok(killed.length >= 2);
});

test('a lost answer can be asked for again without moving the task twice', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'kestrel-handoff-retry-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, 'handoff'), 'on');
  const broker = handoffBroker(dir);
  const queued = makeHandoff({ target: 'phone', requests: ['Find a flight', 'the second one'], screen: ['SQ634 14:05'] });
  const sent = await broker.send(queued, { fromMain: true, token: 'try-1' });
  assert.equal(sent.ok, true);
  assert.deepEqual(await broker.send(queued, { fromMain: true, token: 'try-1' }), sent);
  assert.equal((await broker.send(queued, { fromMain: true, token: 'try-2' })).reason, 'consumed');
  const claimed = broker.claim({ id: queued.id, target: 'phone', token: 'try-3' });
  assert.deepEqual(claimed.handoff.requests, queued.requests);
  assert.deepEqual(claimed.handoff.screen, queued.screen);
  assert.deepEqual(broker.claim({ id: queued.id, target: 'phone', token: 'try-3' }), claimed);
  assert.equal(broker.claim({ id: queued.id, target: 'phone', token: 'try-4' }).reason, 'consumed');
});

test('a phone waits out a short break in the Mac watcher, and its work is announced once', async t => {
  const dir = mkdtempSync(join(tmpdir(), 'kestrel-handoff-gap-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, 'handoff'), 'on');
  const broker = handoffBroker(dir, { grace: 300 });
  const events = [], first = new AbortController();
  broker.watch(event => events.push(event), first.signal);
  broker.deviceActive('iphone'); broker.deviceActive('iphone'); broker.deviceActive('ipad');
  assert.deepEqual(events, [{ event: 'active' }, { event: 'active' }]);
  first.abort();
  const handoff = makeHandoff();
  const sending = broker.send(handoff);
  setTimeout(() => broker.watch(event => broker.reply({ id: event.handoff.id, accept: true }), new AbortController().signal), 40);
  assert.equal((await sending).status, 'claimed');

  const second = new AbortController();
  broker.watch(() => {}, second.signal);
  second.abort();
  assert.equal((await broker.send(makeHandoff())).reason, 'unavailable');
});
