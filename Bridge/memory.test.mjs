import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { once } from 'node:events';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { promisify } from 'node:util';
import { memoryHost, serve } from './mac.mjs';
import { askMemory } from './memory-link.mjs';
import { desk } from './pc.mjs';

const testMemory = typeof process.getBuiltinModule?.('node:sqlite') === 'object' ? test : test.skip;
const exec = promisify(execFile);

testMemory('the Mac setting enables pairing and can disable a running host', async t => {
  const folder = mkdtempSync(join(tmpdir(), 'kestrel-memory-settings-'));
  const key = Buffer.alloc(32, 42);
  const server = serve(key, {}, { memory: memoryHost(folder) }).listen(0, '127.0.0.1');
  t.after(() => { server.close(); rmSync(folder, { recursive: true, force: true }); });
  await once(server, 'listening');
  const link = `mobiledive://mac?h=127.0.0.1&p=${server.address().port}&k=${key.toString('base64url')}`;
  async function pair() {
    const replies = [];
    await desk({}, answer => replies.push(answer))(JSON.stringify({ id: 2, kind: 'pairMemory', link }));
    return replies;
  }
  const setting = join(folder, 'shared-memory');
  assert.deepEqual(await pair(), [{ id: 2, error: 'memory-off' }]);
  writeFileSync(setting, 'on');
  assert.deepEqual(await pair(), [{ id: 2, done: true }]);
  const ask = words => askMemory(link, words, AbortSignal.timeout(5000));
  assert.match(await ask('My name is Jun'), /saved your name/);
  writeFileSync(setting, 'off');
  assert.match(await ask('What is my name?'), /Shared memory is off/);
  assert.deepEqual(await pair(), [{ id: 2, error: 'memory-off' }]);
  writeFileSync(setting, 'on');
  assert.equal(await ask('What is my name?'), 'Your name is Jun.');
});

testMemory('paired clients share memory across calls, a restart and midnight', { timeout: 30_000 }, async t => {
  const { sharedMemory } = await import('./memory.mjs');
  const folder = mkdtempSync(join(tmpdir(), 'kestrel-memory-'));
  t.after(() => rmSync(folder, { recursive: true }));
  const file = join(folder, 'memory.sqlite');
  const key = Buffer.alloc(32, 42);
  let clock = new Date(2026, 11, 27, 23, 59);
  async function start(memory) {
    const server = serve(key, {}, { memory }).listen(0, '127.0.0.1');
    await once(server, 'listening');
    const link = `mobiledive://mac?h=127.0.0.1&p=${server.address().port}&k=${key.toString('base64url')}`;
    const close = async () => {
      if (!server.listening) return;
      await new Promise((resolve, reject) => server.close(error => error ? reject(error) : resolve()));
      memory?.close();
    };
    t.after(close);
    const apple = async words => {
      const swift = process.env.KESTREL_SWIFT_TEST_CLIENT;
      if (!swift) return askMemory(link, words, AbortSignal.timeout(5000));
      const { stdout } = await exec(swift, ['--memory', words], {
        env: { ...process.env, KESTREL_TEST_PAIR: link }, timeout: 8000,
      });
      return stdout.trim();
    };
    const pc = async (words, pair = link) => {
      const replies = [];
      await desk({}, answer => replies.push(answer))(JSON.stringify({ id: 1, kind: 'memory', link: pair, words }));
      if (replies.length === 1 && replies[0].error) throw new Error(replies[0].error);
      assert.deepEqual(replies.at(-1), { id: 1, done: true });
      return replies[0].text;
    };
    return { apple, pc, close, link };
  }
  const off = await start();
  assert.equal(await off.pc('My name is Jun'), 'Shared memory is off on the Mac bridge.');
  await off.close();
  const first = await start(sharedMemory(file, () => clock));
  assert.equal(await first.apple('My name is Jun'), 'I saved your name in shared memory.');
  assert.equal(await first.apple('Yesterday I baked bread'), 'I saved that activity for 2026-12-26.');
  await Promise.all([
    first.pc('Today I watered the plants'),
    first.pc('Remember that I mailed a letter today'),
    first.pc('Today I watered the plants'),
  ]);
  assert.equal(await first.pc('Remember that I prefer oolong'), 'I saved that in shared memory.');
  await first.close();

  clock = new Date(2026, 11, 28, 0, 1);
  const second = await start(sharedMemory(file, () => clock));
  assert.equal(await second.pc('What’s my name?'), 'Your name is Jun.');
  assert.equal(await second.apple('What did I do two days ago?'), 'On 2026-12-26, you told me you baked bread.');
  const yesterday = await second.apple('What did I do yesterday?');
  assert.match(yesterday, /On 2026-12-27, you told me you /);
  assert.equal(yesterday.match(/watered the plants/g)?.length, 1);
  assert.match(yesterday, /mailed a letter/);
  assert.equal(await second.apple('What do you remember about oolong?'), 'I prefer oolong.');
  const wrong = second.link.replace(key.toString('base64url'), Buffer.alloc(32, 34).toString('base64url'));
  await assert.rejects(second.pc('Forget all my shared memories', wrong), /^Error: service$/);
  assert.equal(await second.pc('What is my name?'), 'Your name is Jun.');
  await second.pc('My name is Ren');
  assert.equal(await second.apple('What is my name?'), 'Your name is Ren.');
  await second.apple('Forget my name.');
  assert.match(await second.pc('What is my name?'), /don’t have a shared memory/);
  await second.pc('Forget all my shared memories');
  assert.match(await second.apple('What did I do yesterday?'), /don’t have a shared memory/);
});
