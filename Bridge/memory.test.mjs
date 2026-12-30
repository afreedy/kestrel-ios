import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { once } from 'node:events';
import { mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { promisify } from 'node:util';
import { serve } from './mac.mjs';
import { pairedDevices } from './devices.mjs';
import { sharedMemory } from './memory.mjs';

const swift = process.env.KESTREL_SWIFT_TEST_CLIENT;
function home(t, on = true) {
  const folder = mkdtempSync(join(tmpdir(), 'kestrel-memory-'));
  t.after(() => rmSync(folder, { recursive: true, force: true }));
  if (on) writeFileSync(join(folder, 'shared-memory'), 'on');
  const memory = sharedMemory(folder);
  return { folder, memory, ask: (body = {}) => JSON.parse(memory(JSON.stringify(body))) };
}
const mei = { id: 'a1', text: "The owner's sister is Mei." }, tea = { id: 'b2', text: 'The owner likes oolong.' };

test('nothing is kept or told while it is off', t => {
  const { folder, ask } = home(t, false);
  assert.deepEqual(ask({ add: [mei] }), { on: false });
  writeFileSync(join(folder, 'shared-memory'), 'on');
  assert.deepEqual(ask(), { on: true, facts: [] });
  ask({ add: [mei] });
  writeFileSync(join(folder, 'shared-memory'), 'off');
  assert.deepEqual(ask(), { on: false });
  writeFileSync(join(folder, 'shared-memory'), 'on');
  assert.deepEqual(ask().facts, [mei]);
});

test('facts last, repeat safely and can be forgotten', t => {
  const { folder, ask } = home(t);
  ask({ add: [mei, tea] });
  ask({ add: [mei, { id: 'c3', text: tea.text.toUpperCase() }, { id: '../x', text: 'x' }, { id: 'd4', text: ' ' }, null] });
  assert.deepEqual(JSON.parse(sharedMemory(folder)('{}')).facts, [mei, tea]);
  // Windows has no such modes. There, the folder it is in belongs to one person.
  if (process.platform !== 'win32') assert.equal(statSync(join(folder, 'memory.json')).mode & 0o777, 0o600);
  assert.deepEqual(ask({ drop: ['a1'] }).facts, [tea]);
  assert.deepEqual(ask({ drop: ['all'], add: [mei] }).facts, [mei]);
});

test('a damaged file is an error and is left alone', t => {
  const { folder, ask } = home(t);
  writeFileSync(join(folder, 'memory.json'), '{"facts":[');
  assert.throws(() => ask({ add: [mei] }));
  assert.equal(readFileSync(join(folder, 'memory.json'), 'utf8'), '{"facts":[');
});

test('the newest workflow wins and only routes are taken', t => {
  const { ask } = home(t);
  const key = `v2:${'0'.repeat(64)}`, route = learned => ({ lines: [], guidance: ['{}'], used: learned, learned, failures: 0 });
  ask({ routes: { [key]: route(5), plain: route(9) } });
  assert.equal(ask({ routes: { [key]: route(3) } }).routes[key].learned, 5);
  const { routes } = ask({ routes: { [key]: route(7) } });
  assert.deepEqual(Object.keys(routes), [key]);
  assert.equal(routes[key].learned, 7);
  assert.equal('routes' in ask(), false);
});

test('navigation sync stores only mobile app indices and does not retain payload text', t => {
  const { folder, ask } = home(t);
  const move = { app: 0, from: 0, control: 3, to: 7 };
  ask({ navigation: [move, { ...move, comment: 'private payload' }, null,
    { ...move, app: 2 }, { ...move, to: 'private check' }, { app: 0, control: 2, to: 7 }] });
  assert.deepEqual(ask({ navigation: [] }).navigation, [move]);
  assert.doesNotMatch(readFileSync(join(folder, 'memory.json'), 'utf8'), /private/);
  assert.equal('navigation' in ask(), false);
});

test('two devices share over the sealed bridge, through a restart', { skip: !swift, timeout: 60_000 }, async t => {
  const { folder } = home(t), key = Buffer.alloc(32, 42);
  const devices = pairedDevices(folder), keys = {};
  const start = async () => {
    const server = serve(key, {}, { memory: sharedMemory(folder), devices }).listen(0, '127.0.0.1');
    await once(server, 'listening');
    t.after(() => server.close());
    return server;
  };
  let server = await start();
  const run = async (name, act, words, own) => (await promisify(execFile)(swift, ['--memory', act, words], {
    env: { ...process.env, KESTREL_TEST_FILE: join(folder, `${name}.json`),
      KESTREL_TEST_PAIR: `mobiledive://mac?h=127.0.0.1&p=${server.address().port}&k=${own}&i=${key.toString('base64url')}` }, timeout: 15_000,
  })).stdout;
  // Each hands in a code for a key of its own first.
  const device = async (name, act, words = '') => run(name, act, words, keys[name] ??= (await run(name, 'pair', name, devices.code().key)).trim());
  const used = devices.code().key;
  assert.match(await device('iphone', 'remember', 'The test word is Thor.'), /^saved/);
  assert.match(await device('iphone', 'teach', 'Clock'), /Stopwatch/);
  server.close();
  server = await start();
  assert.match(await device('ipad', 'navigate', 'Bring up the lap timer'), /Stopwatch/);
  assert.match(await device('ipad', 'list'), /The test word is Thor\./);
  assert.deepEqual(devices.list().map(one => one.name), ['iphone', 'ipad']);
  assert.notEqual(keys.iphone, keys.ipad);
  for (const [name, own] of [['stranger', Buffer.alloc(32, 34).toString('base64url')], ['neighbour', key.toString('base64url').replace(/^./, 'x')], ['late', used]]) assert.doesNotMatch(await run(name, 'list', '', own), /Thor/);
  await device('ipad', 'forget', 'all');
  assert.doesNotMatch(await device('iphone', 'list'), /Thor/);
  devices.remove(devices.list().find(one => one.name === 'ipad').id);
  await device('iphone', 'remember', 'The new word is Loki.');
  assert.doesNotMatch(await device('ipad', 'list'), /Loki/, 'one taken off gets nothing more');
  assert.match(await device('iphone', 'list'), /Loki/);
});
