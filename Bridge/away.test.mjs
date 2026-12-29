// Offline. A stand-in takes the place of kestrel-away, so nothing is opened to the internet.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { connect } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { awayAddress } from './away.mjs';
import { serve } from './mac.mjs';
import { close, open } from './seal.mjs';

const until = async done => { for (let i = 0; i < 200 && !done(); i++) await new Promise(go => setTimeout(go, 20)); assert.ok(done()); };
const setup = (t, script, more = {}) => {
  const folder = mkdtempSync(join(tmpdir(), 'kestrel-away-')), told = [], ran = [];
  const start = (file, words, options) => { const child = spawn(process.execPath, ['-e', script], options); ran.push({ words, child }); return child; };
  const reach = awayAddress(folder, { open: async () => 4321, find: () => 'there', start, changed: now => told.push(now), again: 40, ...more });
  t.after(() => { reach.set(false); reach.close(); rmSync(folder, { recursive: true, force: true }); });
  return { folder, told, ran, reach };
};
const says = (...lines) => lines.map(line => `console.log(${JSON.stringify(typeof line === 'string' ? line : JSON.stringify(line))});`).join('') + 'process.stdin.resume().on("end", () => process.exit());';

test('goes from signing in to an address, and off again', { timeout: 10_000 }, async t => {
  const link = 'https://login.tailscale.com/a/1', { folder, told, ran, reach } = setup(t, says({ state: 'signin', url: link }, { state: 'on', name: 'kestrel.example.ts.net' }));
  assert.deepEqual(reach.now(), { on: false, state: 'off' });
  assert.equal(reach.told(), '', 'a phone forgets the address');
  reach.set(true);
  assert.equal(reach.told(), undefined, 'but not while it is starting');
  await until(() => reach.now().state === 'on');
  assert.deepEqual(told.map(now => now.state), ['starting', 'signin', 'on']);
  assert.equal(told[1].url, link);
  assert.equal(reach.name(), 'kestrel.example.ts.net');
  assert.deepEqual(ran[0].words, ['-folder', join(folder, 'tailnet'), '-to', '127.0.0.1:4321']);
  assert.equal(readFileSync(join(folder, 'away'), 'utf8'), 'on');
  const gone = new Promise(go => ran[0].child.on('close', go));
  assert.deepEqual(reach.set(false), { on: false, state: 'off' });
  await gone;
  await new Promise(go => setTimeout(go, 120));
  assert.equal(ran.length, 1, 'it stays off');
  assert.equal(reach.name(), '');
  assert.equal(readFileSync(join(folder, 'away'), 'utf8'), 'off');
});

test('nothing odd from the program gets through', { timeout: 10_000 }, async t => {
  const { told, reach } = setup(t, says('not json', { state: 'signin', url: 'https://tailscale.com.example.org/a' }, { state: 'allow', url: 'file:///etc' }, { state: 'on', name: 'a b' }, { state: 'constructor' }, { state: 'approve' }));
  reach.set(true);
  await until(() => reach.now().state === 'approve');
  assert.deepEqual(told.map(now => now.state), ['starting', 'approve']);
});

test('one that stops is started again', { timeout: 10_000 }, async t => {
  const { told, ran, reach } = setup(t, 'process.exit(1)');
  reach.set(true);
  await until(() => ran.length >= 2);
  assert.ok(told.some(now => now.state === 'failed' && now.on));
  assert.equal(reach.name(), '');
});

test('a missing program is said, and a set address is left alone', async t => {
  const none = setup(t, '', { find: () => undefined });
  none.reach.set(true);
  assert.equal(none.reach.now().state, 'missing');
  const set = setup(t, '', { fixed: 'mine.example.ts.net' });
  assert.deepEqual(set.reach.set(false), { on: true, state: 'on', name: 'mine.example.ts.net', fixed: true });
  assert.equal(set.ran.length, 0);
});

test('it goes on where it was', { timeout: 10_000 }, async t => {
  const { folder, reach, ran } = setup(t, says({ state: 'on', name: 'a.ts.net' }));
  reach.resume();
  assert.equal(ran.length, 0, 'off until the owner turns it on');
  writeFileSync(join(folder, 'away'), 'on');
  reach.resume();
  await until(() => reach.name() === 'a.ts.net');
});

test('only the app on this computer turns it on', { timeout: 10_000 }, async t => {
  const key = randomBytes(32), own = randomBytes(32), asked = [];
  const reach = { set: on => { asked.push(on); return { on, state: 'starting' }; }, now: () => ({ on: false, state: 'off' }) };
  const devices = { keys: () => [{ key: own, kind: 'device', id: 'a' }] };
  const ask = async (with_, text, outside = false) => {
    const server = serve(key, {}, { reach, devices, outside }).listen(0, '127.0.0.1');
    t.after(() => server.close());
    await new Promise(go => server.once('listening', go));
    const id = randomBytes(8).toString('hex'), line = close(Buffer.from(JSON.stringify({ id, at: Math.floor(Date.now() / 1000), kind: 'away', messages: [{ owner: true, text }] })), with_, 'ask');
    const all = await new Promise(done => { let got = ''; const link = connect(server.address().port, '127.0.0.1', () => link.write(line + '\n')); link.on('data', d => { got += d; }); link.on('error', () => {}); link.on('close', () => done(got.split('\n').filter(Boolean))); });
    return all.slice(1).map((one, i) => JSON.parse(open(one, with_, `${id}:${i}`)));
  };
  assert.deepEqual(JSON.parse((await ask(key, 'on'))[0].text), { away: { on: true, state: 'starting' } });
  assert.deepEqual(JSON.parse((await ask(key, ''))[0].text), { away: { on: false, state: 'off' } });
  assert.deepEqual(await ask(own, 'on'), [{ error: 'service' }], 'a paired phone can’t');
  assert.deepEqual(await ask(key, 'on', true), [], 'nor anyone from outside');
  assert.deepEqual(asked, [true]);
});
