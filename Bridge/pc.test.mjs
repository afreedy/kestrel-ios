// Offline. The engines are stand-ins, so nobody's allowance is used.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { desk, locate } from './pc.mjs';
import { Accounts } from './accounts.mjs';

const warmed = [];
const fake = {
  accounts: async () => [{ id: 'main', name: 'Main', email: 'a@example.com', plan: 'Plus', home: '/private' }],
  choices: async () => [{ id: 'one', name: 'One', efforts: ['low'], fast: true }],
  engine: async () => ({ warm(opts) { warmed.push(opts); } }),
  async *plan({ model, account, harder, fast }, signal) {
    if (model === 'broke') throw new Error('allowance');
    if (model === 'odd') throw new Error('a private sentence');
    if (model === 'slow') { yield 'x'; await new Promise(go => signal.addEventListener('abort', go)); yield 'late'; return; }
    yield harder ? 'raised' : fast ? 'fast' : account ?? 'usual'; yield 'b';
  },
};
const asked = async ask => { const said = []; await desk({ fake, out: { accounts: async () => [], choices: async () => { throw new Error('asked'); } } }, body => said.push(body))(JSON.stringify(ask)); return said; };
const plan = more => ({ id: 1, kind: 'plan', model: 'fake:one', messages: [{ owner: true, text: 'hi' }], ...more });

test('a plan comes back in pieces', async () => {
  assert.equal((await asked(plan({ harder: true })))[0].text, 'raised');
  assert.equal((await asked(plan({ fast: true })))[0].text, 'fast');
  assert.deepEqual(await asked(plan({ fast: 'yes' })), [{ id: 1, error: 'model' }]);
  assert.deepEqual(await asked({ id: 9, kind: 'warm', model: 'fake:one', rules: 'r', fast: true }), [{ id: 9, done: true }]);
  assert.equal(warmed.at(-1)?.fast, true);
  assert.deepEqual(await asked(plan()), [{ id: 1, text: 'usual' }, { id: 1, text: 'b' }, { id: 1, done: true }]);
  assert.equal((await asked(plan({ accounts: { fake: 'work' } })))[0].text, 'work');
});
test('errors carry a code and nothing private', async () => {
  assert.deepEqual(await asked(plan({ model: 'fake:broke' })), [{ id: 1, error: 'allowance' }]);
  assert.deepEqual(await asked(plan({ model: 'fake:odd' })), [{ id: 1, error: 'service' }]);
  for (const model of ['none:one', 'constructor:one', 'fake:a b', undefined]) assert.deepEqual(await asked(plan({ model })), [{ id: 1, error: 'model' }]);
  assert.deepEqual(await asked(plan({ accounts: { fake: '../x' } })), [{ id: 1, error: 'account' }]);
  assert.deepEqual(await asked({ id: 2, kind: 'constructor' }), [{ id: 2, error: 'service' }]);
});
test('only signed-in services are offered', async () => {
  assert.deepEqual((await asked({ id: 1, kind: 'models' }))[0], { id: 1, choices: [{ maker: 'fake', id: 'fake:one', name: 'One', efforts: ['low'], fast: true }] });
  assert.deepEqual((await asked({ id: 1, kind: 'accounts' }))[0].accounts, [{ maker: 'fake', service: 'fake', id: 'main', name: 'Main', email: 'a@example.com', plan: 'Plus' }]);
});
test('a cancelled plan says nothing more', async () => {
  const said = [], answer = desk({ fake }, body => said.push(body)), running = answer(JSON.stringify(plan({ model: 'fake:slow' })));
  await new Promise(go => setTimeout(go, 20)); await answer('{"id":1,"kind":"cancel"}'); await running; await answer('not json');
  assert.deepEqual(said, [{ id: 1, text: 'x' }]);
});
test('finds a program in the path or where it is usually installed', t => {
  const folder = mkdtempSync(join(tmpdir(), 'kestrel-')); t.after(() => rmSync(folder, { recursive: true })); writeFileSync(join(folder, 'agy'), '');
  assert.equal(locate('agy', [], folder), join(folder, 'agy')); assert.equal(locate('agy', [folder], ''), join(folder, 'agy')); assert.equal(locate('agy', [], ''), undefined);
});
test('someone who signs in later is noticed', async () => {
  let all = []; const engines = new Accounts(async () => all, () => ({}));
  assert.deepEqual(await engines.accounts(), []);
  all = [{ id: 'main' }]; assert.deepEqual(await engines.accounts(), [{ id: 'main' }]);
});
