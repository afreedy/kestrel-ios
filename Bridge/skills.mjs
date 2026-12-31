// The skills Kestrel learned, shared by every device its owner has. This computer
// keeps the main copy in SQLite, because the app's bridge, the one for phones and
// skills-mcp.mjs may all write to it at once. A device sends what it changed and
// gets what changed since it last asked. `merge` gives the same result in any order
// and any number of times, so nothing is lost or counted twice. The apps have the
// same merge, in Skills.swift and Skills.cs, and Tests/Learn/merge.json checks all three.
import { randomUUID } from 'node:crypto';
import { mkdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';

export const platforms = ['iphone', 'ipad', 'mac', 'windows'];
const kinds = ['os', 'app', 'task'], mostWays = 4, mostSay = 12, page = 200, mostSkills = 3000;
const text = (value, most) => typeof value === 'string' && value.length <= most;
const count = value => Number.isSafeInteger(value) && value >= 0;
const plain = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const isID = value => typeof value === 'string' && /^[0-9a-f]{8,32}$/.test(value);

/** Only what a skill may hold, or null. Anything else in it is left behind. */
export function clean(skill) {
  if (!plain(skill) || !isID(skill.id) || !kinds.includes(skill.kind) || !text(skill.app, 80) || !text(skill.goal, 200) || !skill.goal || !text(skill.know ?? '', 400) || !count(skill.at)) return null;
  const ways = {};
  for (const platform of platforms) {
    if (!plain(skill.ways?.[platform])) continue;
    const kept = {};
    for (const [id, way] of Object.entries(skill.ways[platform])) {
      if (!isID(id) || !plain(way) || !text(way.how ?? '', 400) || !count(way.at) || !text(way.version ?? '', 40)) continue;
      const steps = Array.isArray(way.steps) && way.steps.length <= 24 && way.steps.every(line => text(line, 600)) ? way.steps : [];
      const seen = {};
      for (const [device, tally] of Object.entries(plain(way.seen) ? way.seen : {})) {
        if (isID(device) && Array.isArray(tally) && tally.length === 3 && tally.every(count)) seen[device] = tally;
      }
      kept[id] = { how: way.how ?? '', steps, version: way.version ?? '', at: way.at, seen };
    }
    if (Object.keys(kept).length) ways[platform] = kept;
  }
  const say = Array.isArray(skill.say) ? skill.say.filter(one => text(one, 120) && one) : [];
  return { id: skill.id, kind: skill.kind, app: skill.app, goal: skill.goal, say: phrases(say), know: skill.know ?? '', at: skill.at, gone: count(skill.gone) ? skill.gone : 0, ways };
}
const phrases = all => [...new Set(all)].sort((a, b) => a < b ? -1 : a > b ? 1 : 0).slice(0, mostSay);

/** Each device only ever raises its own numbers, so the entry with more in it is the newer one. */
const newer = (a, b) => !a ? b : !b ? a : a[0] + a[1] !== b[0] + b[1] ? (a[0] + a[1] > b[0] + b[1] ? a : b) : a[2] >= b[2] ? a : b;
export const total = way => Object.values(way.seen).reduce((sum, [worked, failed]) => [sum[0] + worked, sum[1] + failed], [0, 0]);

export function merge(a, b) {
  const words = skill => `${skill.goal}\n${skill.know}`;
  const top = a.at !== b.at ? (a.at > b.at ? a : b) : words(a) >= words(b) ? a : b;
  const ways = {};
  for (const platform of platforms) {
    const ours = a.ways[platform] ?? {}, theirs = b.ways[platform] ?? {}, both = {};
    for (const id of new Set([...Object.keys(ours), ...Object.keys(theirs)])) {
      const x = ours[id], y = theirs[id];
      if (!x || !y) { both[id] = x ?? y; continue; }
      const last = x.at !== y.at ? (x.at > y.at ? x : y) : `${x.how}\n${x.steps.join('\n')}` >= `${y.how}\n${y.steps.join('\n')}` ? x : y;
      const seen = {};
      for (const device of new Set([...Object.keys(x.seen), ...Object.keys(y.seen)])) seen[device] = newer(x.seen[device], y.seen[device]);
      both[id] = { ...last, seen };
    }
    const kept = Object.entries(both).sort(([i, x], [j, y]) => {
      const [p, q] = total(x), [r, s] = total(y);
      return (r - s) - (p - q) || y.at - x.at || (i < j ? -1 : 1);
    }).slice(0, mostWays);
    if (kept.length) ways[platform] = Object.fromEntries(kept);
  }
  return { id: a.id, kind: top.kind, app: top.app, goal: top.goal, say: phrases([...a.say, ...b.say]), know: top.know, at: top.at, gone: Math.max(a.gone, b.gone), ways };
}
export const alive = skill => !(skill.gone > 0 && skill.gone >= skill.at);
/** The same skill with its keys in one order, to tell whether anything changed. */
const settled = value => Array.isArray(value) ? value.map(settled) : plain(value) ? Object.fromEntries(Object.keys(value).sort().map(key => [key, settled(value[key])])) : value;
export const same = (a, b) => JSON.stringify(settled(a)) === JSON.stringify(settled(b));

/** The main copy. It opens when something first needs it. */
export class SkillStore {
  constructor(folder, { changed = () => {} } = {}) { this.folder = folder; this.changed = changed; }
  /** On unless its owner turned it off. */
  get on() {
    try { return readFileSync(join(this.folder, 'skill-sync'), 'utf8').trim() !== 'off'; } catch (error) { if (error.code === 'ENOENT') return true; throw error; }
  }
  get db() {
    if (this.open) return this.open;
    mkdirSync(this.folder, { recursive: true, mode: 0o700 });
    const mask = process.umask(0o077);
    let db;
    try { db = new DatabaseSync(join(this.folder, 'skills.db')); db.exec('pragma busy_timeout = 4000; pragma journal_mode = wal; pragma synchronous = normal'); } finally { process.umask(mask); }
    db.exec('create table if not exists skills (id text primary key, rev integer not null, body text not null) without rowid; create index if not exists byrev on skills (rev); create table if not exists about (name text primary key, value text not null) without rowid');
    db.prepare("insert or ignore into about values ('hub', ?), ('rev', '0')").run(randomUUID().replaceAll('-', '').slice(0, 16));
    return this.open = db;
  }
  about(name) { return this.db.prepare('select value from about where name = ?').get(name)?.value; }
  close() { this.open?.close(); this.open = undefined; }

  all() { return this.db.prepare('select body from skills').all().map(row => JSON.parse(row.body)).filter(alive); }
  get(id) { const row = this.db.prepare('select body from skills where id = ?').get(id); return row && JSON.parse(row.body); }
  /** Whether any of them changed something here. */
  put(skills) {
    const db = this.db;
    let wrote = 0;
    db.exec('begin immediate');
    try {
      let rev = Number(this.about('rev'));
      for (const skill of skills.map(clean).filter(Boolean)) {
        const before = this.get(skill.id), after = before ? merge(before, skill) : skill;
        if (before && same(before, after)) continue;
        db.prepare('insert or replace into skills values (?, ?, ?)').run(skill.id, ++rev, JSON.stringify(after));
        wrote++;
      }
      if (wrote) db.prepare("update about set value = ? where name = 'rev'").run(String(rev));
      // The ones nothing touched for longest make room.
      db.prepare('delete from skills where id in (select id from skills order by rev desc limit -1 offset ?)').run(mostSkills);
      db.exec('commit');
    } catch (error) { db.exec('rollback'); throw error; }
    if (wrote) this.changed();
    return wrote > 0;
  }
  since(rev) {
    const rows = this.db.prepare('select rev, body from skills where rev > ? order by rev limit ?').all(rev, page + 1), some = rows.slice(0, page);
    return { list: some.map(row => JSON.parse(row.body)), now: some.at(-1)?.rev ?? Number(this.about('rev')), more: rows.length > page };
  }
  /** One exchange with a device: `{ hub, since, put }`. A new or replaced main copy is told apart by `hub`. */
  exchange(words) {
    const ask = JSON.parse(words || '{}');
    if (!this.on) return JSON.stringify({ on: false });
    const known = ask.hub === this.about('hub');
    if (Array.isArray(ask.put) && ask.put.length) this.put(ask.put.slice(0, page));
    return JSON.stringify({ on: true, hub: this.about('hub'), ...this.since(known && count(ask.since) ? ask.since : 0) });
  }
}
