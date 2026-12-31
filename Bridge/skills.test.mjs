import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import test from 'node:test';
import { serve } from './mac.mjs';
import { desk } from './pc.mjs';
import { pairedDevices } from './devices.mjs';
import { linked, Peer } from './peer.mjs';
import { alive, clean, merge, same, SkillStore } from './skills.mjs';
import { agent, find } from './skills-mcp.mjs';

function home(t, options) {
  const folder = mkdtempSync(join(tmpdir(), 'kestrel-skills-')), store = new SkillStore(folder, options);
  // Windows doesn't delete a file that is open, so whatever uses the folder ends first.
  const ends = [];
  t.after(async () => {
    for (const end of ends) await end();
    store.close();
    rmSync(folder, { recursive: true, force: true, maxRetries: 20, retryDelay: 100 });
  });
  return { folder, store, ends, ask: (body = {}) => JSON.parse(store.exchange(JSON.stringify(body))) };
}
const skill = (id, more = {}) => ({ id: id.repeat(16), kind: 'task', app: 'Shopee', goal: `goal ${id}`, say: [], know: '', at: 10, gone: 0, ways: {}, ...more });
const way = (device, tally, more = {}) => ({ how: 'Me tab, then My Purchases', steps: [], version: '', at: 10, seen: { [device.repeat(8)]: tally }, ...more });

test('the shared cases come out the same in any order, twice over', () => {
  const cases = JSON.parse(readFileSync(new URL('../Tests/Learn/merge.json', import.meta.url), 'utf8'));
  for (const { name, a, b, out } of cases) {
    assert.deepEqual(merge(clean(a), clean(b)), clean(out), name);
    assert.ok(same(merge(clean(b), clean(a)), clean(out)), `${name}, the other way round`);
    assert.ok(same(merge(clean(out), clean(b)), clean(out)), `${name}, again`);
  }
});

test('what one device learned reaches another, once', t => {
  const { ask, folder } = home(t);
  const first = ask({ put: [skill('a', { ways: { iphone: { ['c'.repeat(8)]: way('1', [2, 0, 0]) } } })] });
  assert.equal(first.on, true);
  const pad = ask();
  assert.equal(pad.list.length, 1);
  assert.deepEqual(pad.list[0].ways.iphone['c'.repeat(8)].seen, { 11111111: [2, 0, 0] });
  assert.deepEqual(ask({ hub: pad.hub, since: pad.now }).list, []);
  assert.equal(ask({ hub: 'someone else', since: pad.now }).list.length, 1, 'a new main copy sends everything');
  if (process.platform !== 'win32') assert.equal(statSync(join(folder, 'skills.db')).mode & 0o077, 0);
});

test('many skills come a page at a time', t => {
  const { ask, store } = home(t);
  store.put(Array.from({ length: 450 }, (_, i) => skill('a', { id: i.toString(16).padStart(16, '0') })));
  let since = 0, hub, got = 0, turns = 0;
  for (let more = true; more; turns++) { const reply = ask({ hub, since }); ({ hub, more } = reply); since = reply.now; got += reply.list.length; }
  assert.deepEqual([got, turns], [450, 3]);
});

test('a deleted skill stays deleted when a device that was away comes back', t => {
  const { ask, store } = home(t);
  ask({ put: [skill('a')] });
  ask({ put: [skill('a', { gone: 20 })] });
  ask({ put: [skill('a', { ways: { ipad: { ['c'.repeat(8)]: way('2', [1, 0, 0]) } } })] });
  assert.equal(store.all().length, 0);
  ask({ put: [skill('a', { at: 30 })] });
  assert.equal(store.all().length, 1, 'and can be learned again later');
});

test('it can be turned off, and bad records are left out', t => {
  const { ask, folder, store } = home(t);
  ask({ put: [null, { id: 'x' }, skill('a', { goal: '' }), skill('b', { kind: 'virus' }), skill('c', { extra: 'x', ways: { toaster: {}, mac: { zz: {} } } })] });
  assert.deepEqual(store.all(), [clean(skill('c'))]);
  writeFileSync(join(folder, 'skill-sync'), 'off');
  assert.deepEqual(ask({ put: [skill('d')] }), { on: false });
  assert.equal(store.all().length, 1);
});

test('a second computer pairs with the main one and both end up the same', async t => {
  const main = home(t), other = home(t), key = Buffer.alloc(32, 9), devices = pairedDevices(main.folder);
  const server = serve(key, {}, { skills: main.store, devices }).listen(0, '127.0.0.1');
  await once(server, 'listening');
  main.ends.push(() => server.close());
  const peer = new Peer(other.folder, other.store);
  main.ends.push(() => peer.close());
  main.store.put([skill('a'), skill('b', { ways: { mac: { ['c'.repeat(8)]: way('1', [1, 0, 0]) } } })]);
  other.store.put(Array.from({ length: 230 }, (_, i) => skill('d', { id: (i + 4096).toString(16).padStart(16, '0') })));
  other.store.put([skill('b', { ways: { mac: { ['c'.repeat(8)]: way('2', [3, 1, 0]) } } })]);
  const link = `mobiledive://mac?h=127.0.0.1&p=${server.address().port}&k=${devices.code().key}&i=${key.toString('base64url')}`;
  assert.equal((await peer.link(link)).linked, true);
  assert.equal(main.store.all().length, 232);
  assert.equal(other.store.all().length, 232);
  assert.deepEqual(main.store.get('b'.repeat(16)).ways.mac['c'.repeat(8)].seen, { 11111111: [1, 0, 0], 22222222: [3, 1, 0] });
  main.store.put([skill('a', { gone: 99 })]);
  await peer.sync();
  assert.equal(alive(other.store.get('a'.repeat(16))), false);
  await assert.rejects(new Peer(home(t).folder, other.store).link(link), 'the link works once');
  devices.remove(devices.list()[0].id);
  await assert.rejects(peer.sync());
  assert.equal(peer.state.trouble, 'key');
  assert.equal(peer.unlink().linked, false);
  for (const bad of ['', 'https://x', 'mobiledive://mac?h=1']) assert.throws(() => linked(bad));
});

test('the PC app reaches the skills too', async t => {
  const { store } = home(t), said = [];
  const answer = desk({}, body => said.push(body), undefined, undefined, store);
  await answer(JSON.stringify({ id: 1, kind: 'skills', text: JSON.stringify({ put: [skill('a')] }) }));
  assert.equal(JSON.parse(said[0].text).list.length, 1);
  assert.deepEqual(said[1], { id: 1, done: true });
});

test('another agent finds, saves and reports skills over MCP', async t => {
  const { folder, store, ends } = home(t);
  const child = spawn(process.execPath, [new URL('./skills-mcp.mjs', import.meta.url).pathname.replace(/^\/(?=[A-Z]:)/, '')], { env: { ...process.env, KESTREL_BRIDGE_FOLDER: folder }, stdio: ['pipe', 'pipe', 'ignore'] });
  ends.push(async () => { if (child.exitCode === null && child.kill()) await once(child, 'exit'); });
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
  let id = 0;
  const call = async (method, params) => { child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: ++id, method, params }) + '\n'); return JSON.parse((await lines.next()).value).result; };
  const use = async (name, args) => { const { content, isError } = await call('tools/call', { name, arguments: args }); return { text: content[0].text, isError }; };
  assert.equal((await call('initialize', {})).serverInfo.name, 'kestrel-skills');
  assert.deepEqual((await call('tools/list')).tools.map(tool => tool.name), ['find_skills', 'save_skill', 'report_skill']);
  assert.match((await use('find_skills', { task: 'show my shopee orders', platform: 'iphone' })).text, /Nothing learned/);
  const saved = await use('save_skill', { kind: 'task', app: 'Shopee', goal: 'see my orders', how: 'Me tab, then My Purchases', say: ['where is my parcel'], platform: 'iphone' });
  const name = saved.text.match(/[0-9a-f]{16}/)[0];
  assert.match((await use('find_skills', { task: "where's my parcel", platform: 'ipad' })).text, /iphone \(adapt it\).*My Purchases/s);
  assert.equal((await use('report_skill', { id: name, worked: false, platform: 'iphone' })).text, 'Noted.');
  assert.deepEqual(Object.values(Object.values(store.get(name).ways.iphone)[0].seen), [[1, 1, 1]]);
  assert.equal((await use('save_skill', { kind: 'os', goal: 'sign in', how: 'The passcode is 1234', platform: 'mac' })).isError, true);
  assert.equal((await use('nothing', {})).isError, true);
});

test('unrelated requests bring up nothing', () => {
  const all = [clean(skill('a', { goal: 'see my orders', say: ['where is my parcel'] })), clean(skill('b', { kind: 'os', app: '', goal: 'close a sheet with no back button' }))];
  assert.deepEqual(find(all, 'start a timer for five minutes'), []);
  assert.equal(find(all, 'open shopee and show my orders')[0].id, 'a'.repeat(16));
  assert.equal(agent({ on: false })({ id: 1, method: 'tools/call', params: { name: 'find_skills' } }).result.isError, true);
});
