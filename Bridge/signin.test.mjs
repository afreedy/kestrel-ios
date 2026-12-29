// Offline. Stand-ins take the place of the installers and the makers' programs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Accounts, codexAccounts, own } from './accounts.mjs';
import { signIns } from './signin.mjs';
import { desk } from './pc.mjs';

const token = email => `x.${Buffer.from(JSON.stringify({ email, 'https://api.openai.com/auth': { chatgpt_account_id: email, chatgpt_plan_type: 'plus' } })).toString('base64url')}.x`;
const until = async done => { for (let i = 0; i < 250 && !done(); i++) await new Promise(go => setTimeout(go, 20)); assert.ok(done()); };
const link = 'https://auth.openai.com/oauth/authorize?state=1';
// Says its link and keeps an account once the file `go` is there.
const program = `const fs = require('fs'), path = require('path');
console.error('open:\\n${link}\\n');
const wait = setInterval(() => { if (!fs.existsSync(process.env.GO)) return; clearInterval(wait);
  if (process.env.WHO) fs.writeFileSync(path.join(process.env.CODEX_HOME, 'auth.json'), JSON.stringify({ tokens: { id_token: process.env.WHO } }));
  process.exit(0); }, 10);`;
const setup = (t, { who = 'a@example.com', here = true, installs = true } = {}) => {
  const user = mkdtempSync(join(tmpdir(), 'kestrel-signin-')), go = join(user, 'go'), told = [];
  const before = process.env.KESTREL_ACCOUNTS;
  process.env.KESTREL_ACCOUNTS = 'own';
  const state = { who, here };
  const using = { codex: { site: 'x', find: () => state.here ? process.execPath : undefined, login: ['-e', program], logout: ['-e', ''], env: home => ({ ...process.env, CODEX_HOME: home, GO: go, WHO: state.who && token(state.who) }) } };
  const engines = { codex: new Accounts(async () => codexAccounts(user), options => ({ options, close() {}, choices: async () => [options] })) };
  const sign = signIns(engines, { user, using, changed: now => told.push(now), install: () => { state.here = installs; return [process.execPath, ['-e', ''], process.env]; } });
  t.after(() => { sign.close(); if (before === undefined) delete process.env.KESTREL_ACCOUNTS; else process.env.KESTREL_ACCOUNTS = before; rmSync(user, { recursive: true, force: true }); });
  return { user, go, told, state, engines, sign, folder: own(user, 'codex') };
};

test('installs what is missing, signs in and out', { timeout: 15_000 }, async t => {
  const { user, go, told, state, engines, sign, folder } = setup(t, { here: false });
  // Someone else's sign-in on this computer isn't Kestrel's to use.
  mkdirSync(join(user, '.codex')); writeFileSync(join(user, '.codex', 'auth.json'), JSON.stringify({ tokens: { id_token: token('other@example.com') } }));
  assert.deepEqual(await engines.codex.accounts(true), []);
  await assert.rejects(engines.codex.engine(), /account/);
  sign.start('codex');
  await until(() => sign.now()?.url);
  sign.start('codex');
  assert.deepEqual(told, [{ maker: 'codex', step: 'installing' }, { maker: 'codex', step: 'browser' }, { maker: 'codex', step: 'browser', url: link }], 'a second press goes on with it');
  writeFileSync(go, '');
  await until(() => sign.now().step === 'done');
  state.who = 'b@example.com';
  sign.start('codex');
  await until(() => readdirSync(folder).length === 2 && sign.now().step === 'done');
  assert.deepEqual((await engines.codex.accounts(true)).map(a => [a.id, a.email, a.main]), [['main', 'a@example.com', true], ['account-2', 'b@example.com', false]]);
  await sign.remove('codex', 'main');
  assert.deepEqual(readdirSync(folder), ['account-2']);
  assert.equal((await engines.codex.engine()).options.home, join(folder, 'account-2'), 'the one that is left is used');
  await assert.rejects(sign.remove('codex', 'main'), /account/);
  assert.ok(existsSync(join(user, '.codex', 'auth.json')));
});

test('a sign-in that isn’t finished leaves nothing', { timeout: 15_000 }, async t => {
  const { go, sign, folder } = setup(t, { who: '' });
  sign.start('codex');
  await until(() => sign.now()?.url);
  assert.equal(sign.cancel(), null);
  await until(() => readdirSync(folder).length === 0);
  assert.equal(sign.now(), null);
  writeFileSync(go, '');
  sign.start('codex');
  await until(() => sign.now()?.step === 'nosignin');
  assert.deepEqual(readdirSync(folder), []);
});

test('an installer that fails is said', { timeout: 15_000 }, async t => {
  const { sign } = setup(t, { here: false, installs: false });
  sign.start('codex');
  await until(() => sign.now()?.step === 'noinstall');
  assert.throws(() => sign.start('constructor'), /service/);
});

test('the desk starts, asks and cancels', async () => {
  const did = [], sign = { now: () => null, start: maker => { did.push(maker); return { maker, step: 'browser' }; }, cancel: () => { did.push('cancel'); return null; }, remove: async (...one) => { did.push(one); } };
  const asked = async ask => { const said = []; await desk({}, body => said.push(body), undefined, sign)(JSON.stringify({ id: 1, ...ask })); return said; };
  assert.deepEqual(await asked({ kind: 'signin', maker: 'codex' }), [{ id: 1, signin: { maker: 'codex', step: 'browser' } }, { id: 1, done: true }]);
  assert.deepEqual((await asked({ kind: 'signin', cancel: true }))[0], { id: 1, signin: null });
  assert.deepEqual(await asked({ kind: 'signout', maker: 'codex', account: 'main' }), [{ id: 1, done: true }]);
  assert.deepEqual(did, ['codex', 'cancel', ['codex', 'main']]);
});
