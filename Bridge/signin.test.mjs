// Offline. Stand-ins take the place of the installers and the makers' programs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Accounts, agyEnv, agyRun, antigravityAccounts, codexAccounts, own } from './accounts.mjs';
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

test('the same account twice is one, and signs out as one', { timeout: 15_000 }, async t => {
  const { go, engines, sign, folder } = setup(t);
  writeFileSync(go, '');
  for (const n of [1, 2]) { sign.start('codex'); await until(() => readdirSync(folder).length === n && sign.now().step === 'done'); await new Promise(go => setTimeout(go, 20)); }
  const [one, ...more] = await engines.codex.accounts(true);
  assert.deepEqual([one.id, one.options.home, more.length], ['main', join(folder, 'account-2'), 0], 'the later one is used');
  await sign.remove('codex', 'main');
  assert.deepEqual(readdirSync(folder), []);
});

test('Antigravity says whose it is and stays out of the Keychain', async t => {
  const { user } = setup(t);
  for (const [name, email] of [['main', 'a@example.com'], ['account-2', 'a@example.com'], ['account-3', 'b@example.com']]) {
    const at = join(own(user, 'antigravity'), name, '.gemini/antigravity-cli'); mkdirSync(at, { recursive: true });
    writeFileSync(join(at, 'antigravity-oauth-token-unified'), JSON.stringify({ token: { access_token: 'secret' }, id_token_email: email, tier_display_name: 'Google AI Pro' }));
    await new Promise(go => setTimeout(go, 20));
  }
  const list = await antigravityAccounts(user, process.platform === 'win32' ? 'where' : '/usr/bin/true');
  if (process.platform !== 'win32') assert.deepEqual(list.map(a => [a.id, a.email, a.plan, a.also?.length ?? 0]), [['main', 'a@example.com', 'Pro', 1], ['account-3', 'b@example.com', 'Pro', 0]]);
  assert.ok(!JSON.stringify(list).includes('secret'));
  assert.deepEqual(agyRun('agy', ['login']), ['agy', ['login']], 'the owner’s own sign-in is left as it is');
  const prevSsh = Object.fromEntries(['SSH_CONNECTION', 'SSH_CLIENT', 'SSH_TTY'].map(k => [k, process.env[k]]));
  t.after(() => { for (const [k, v] of Object.entries(prevSsh)) if (v === undefined) delete process.env[k]; else process.env[k] = v; });
  process.env.SSH_CONNECTION = '127.0.0.1 0 127.0.0.1 0'; process.env.SSH_CLIENT = '127.0.0.1 0 22'; process.env.SSH_TTY = '/dev/ttys000';
  const isolated = agyEnv(user);
  assert.equal(isolated.HOME, user);
  assert.equal(isolated.SSH_CONNECTION, undefined);
  assert.equal(isolated.SSH_CLIENT, undefined);
  assert.equal(isolated.SSH_TTY, undefined);
  assert.equal(agyEnv().SSH_CONNECTION, '127.0.0.1 0 127.0.0.1 0');
  if (process.platform !== 'darwin') return;
  const run = (...args) => spawnSync(...agyRun(...args)).status;
  assert.equal(run('/usr/bin/true', [], user), 0);
  assert.notEqual(run('/usr/bin/security', ['help'], user), 0);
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
