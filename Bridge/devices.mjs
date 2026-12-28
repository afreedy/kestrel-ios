// Which iPhones and iPads may ask this computer. Each has a key of its own, which
// it gets by handing in a code that works once, so one can be removed without
// touching the others and a picture of a used code is worth nothing.
import { randomBytes, randomUUID } from 'node:crypto';
import { readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

/** Milliseconds a code can be used for. */
export const codeLife = 10 * 60_000;
const most = 20;
const isID = id => typeof id === 'string' && /^[a-z0-9-]{1,40}$/i.test(id);

/**
 * The file is read each time, so a code made by one process works at a bridge
 * another one runs. One that can't be read is an error, never an empty list.
 */
export function pairedDevices(folder, { now = Date.now, changed = () => {} } = {}) {
  const file = join(folder, 'devices.json');
  const load = () => {
    let text;
    try { text = readFileSync(file, 'utf8'); } catch (error) { if (error.code !== 'ENOENT') throw error; }
    const all = text === undefined ? {} : JSON.parse(text);
    return { code: all.code ?? null, devices: all.devices ?? [], gone: all.gone ?? [] };
  };
  const keep = all => {
    all.gone = all.gone.slice(-most);
    writeFileSync(`${file}.new`, JSON.stringify(all), { mode: 0o600 });
    renameSync(`${file}.new`, file);
  };
  const shown = all => all.devices.map(({ id, name, added }) => ({ id, name, added }));
  return {
    list: () => shown(load()),
    /** Everyone whose question can be opened. `gone` are told so, and get nothing else. */
    keys() {
      const all = load(), entry = (key, kind, id) => ({ key: Buffer.from(key, 'base64url'), kind, id });
      return [
        ...all.devices.map(one => entry(one.key, 'device', one.id)),
        ...(all.code ? [entry(all.code.key, all.code.until > now() ? 'code' : 'gone')] : []),
        ...all.gone.map(key => entry(key, 'gone')),
      ];
    },
    /** The code to show. The same one while it has time left, so looking twice doesn't spoil it. */
    code() {
      const all = load();
      if (!(all.code?.until - now() > codeLife / 2)) {
        if (all.code) all.gone.push(all.code.key);
        all.code = { key: randomBytes(32).toString('base64url'), until: now() + codeLife };
        keep(all);
      }
      return all.code;
    },
    /** Swaps a code for a key only this device has. */
    trade(key, { id, name } = {}) {
      const all = load();
      if (all.code?.key !== Buffer.from(key).toString('base64url') || !(all.code.until > now())) throw new Error('key');
      const mine = isID(id) ? id : randomUUID(), before = all.devices.find(one => one.id === mine);
      if (before) all.gone.push(before.key);
      all.devices = all.devices.filter(one => one !== before);
      if (all.devices.length >= most) throw new Error('busy');
      const plain = String(name ?? '').replace(/[\p{C}]/gu, '').trim().slice(0, 40) || 'iPhone or iPad';
      let called = plain;
      for (let n = 2; all.devices.some(one => one.name === called); n++) called = `${plain} ${n}`;
      const device = { id: mine, name: called, key: randomBytes(32).toString('base64url'), added: now() };
      all.devices.push(device);
      all.gone.push(all.code.key);
      all.code = null;
      keep(all);
      changed(shown(all));
      return device.key;
    },
    remove(id) {
      const all = load(), out = all.devices.find(one => one.id === id);
      if (!out) return shown(all);
      all.gone.push(out.key);
      all.devices = all.devices.filter(one => one !== out);
      keep(all);
      changed(shown(all));
      return shown(all);
    },
  };
}
