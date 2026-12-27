import { closeSync, openSync, fchmodSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';

const empty = 'I don’t have a shared memory for that yet.';
const examples = 'Try “remember that I like tea”, “what’s my name”, or “what did I do yesterday”.';

function day(value, now) {
  if (value.startsWith('on ')) return value.slice(3);
  const date = new Date(now);
  const ago = value === 'today' ? 0 : value === 'yesterday' ? 1 : 2;
  date.setDate(date.getDate() - ago);
  return [date.getFullYear(), date.getMonth() + 1, date.getDate()].map(n => String(n).padStart(2, '0')).join('-');
}

export function sharedMemory(file, now = () => new Date()) {
  const fd = openSync(file, 'a', 0o600);
  try { fchmodSync(fd, 0o600); } finally { closeSync(fd); }
  const db = new DatabaseSync(file);
  db.exec(`
    PRAGMA busy_timeout = 2000;
    CREATE TABLE IF NOT EXISTS memory (
      id INTEGER PRIMARY KEY,
      kind TEXT NOT NULL,
      day TEXT NOT NULL DEFAULT '',
      body TEXT NOT NULL,
      UNIQUE (kind, day, body)
    );
    CREATE UNIQUE INDEX IF NOT EXISTS one_name ON memory (kind) WHERE kind = 'name';
  `);
  const name = db.prepare("SELECT body FROM memory WHERE kind = 'name'");
  const setName = db.prepare("INSERT INTO memory (kind, body) VALUES ('name', ?) ON CONFLICT DO UPDATE SET body = excluded.body");
  const add = db.prepare('INSERT OR IGNORE INTO memory (kind, day, body) VALUES (?, ?, ?)');
  const activities = db.prepare("SELECT body FROM memory WHERE kind = 'activity' AND day = ? ORDER BY id DESC LIMIT 5");
  const search = db.prepare("SELECT kind, day, body FROM memory WHERE kind != 'name' AND instr(lower(body), lower(?)) > 0 ORDER BY id DESC LIMIT 5");
  const forgetName = db.prepare("DELETE FROM memory WHERE kind = 'name'");
  const forgetAll = db.prepare('DELETE FROM memory');

  return {
    close: () => db.close(),
    reply(words) {
      if (typeof words !== 'string' || words.length > 1000 || /[\r\n\p{Cc}]/u.test(words)) return 'Keep each memory request to one short sentence.';
      const said = words.trim().replace(/[.!?]+$/u, '').trim();
      const lower = said.toLowerCase().replaceAll('’', "'");
      if (lower === 'forget my name') return forgetName.run().changes ? 'I removed your name from shared memory.' : empty;
      if (lower === 'forget all my shared memories') { forgetAll.run(); return 'I cleared your shared memories.'; }
      if (/^(?:what is|what's|whats) my name$/u.test(lower)) {
        const saved = name.get();
        return saved ? `Your name is ${saved.body}.` : empty;
      }
      const recall = lower.match(/^what did i do (today|yesterday|two days ago|on \d{4}-\d{2}-\d{2})$/u);
      if (recall) {
        const date = day(recall[1], now());
        const rows = activities.all(date);
        return rows.length ? `On ${date}, you told me you ${rows.map(row => row.body).join('. You also told me you ')}.` : empty;
      }
      const topic = said.match(/^what do you remember about (.+)$/iu)?.[1];
      if (topic || lower === 'what do you remember') {
        const all = !topic || topic.toLowerCase() === 'me';
        const rows = search.all(all ? '' : topic);
        const saved = all ? name.get() : null;
        const parts = rows.map(row => row.kind === 'activity' ? `${row.day}: You ${row.body}.` : `${row.body}.`);
        if (saved) parts.unshift(`Your name is ${saved.body}.`);
        return parts.join(' ') || empty;
      }
      if (words.trimEnd().endsWith('?')) return examples;
      const fact = said.replace(/^remember that\s+/iu, '');
      const owner = fact.match(/^my name is ([\p{L}\p{M}\p{N}][\p{L}\p{M}\p{N} '’.-]{0,79})$/iu);
      if (owner) { setName.run(owner[1]); return 'I saved your name in shared memory.'; }
      if (/^my name is\b/iu.test(fact)) return 'Say “my name is” followed by just your name.';
      const leadingDate = fact.match(/^(today|yesterday) i (.+)$/iu);
      const trailingDate = fact !== said ? fact.match(/^i (.+) (today|yesterday)$/iu) : null;
      const relative = leadingDate?.[1] ?? trailingDate?.[2];
      const action = leadingDate?.[2] ?? trailingDate?.[1];
      if (relative && action) {
        const date = day(relative.toLowerCase(), now());
        add.run('activity', date, action);
        return `I saved that activity for ${date}.`;
      }
      if (fact !== said) { add.run('fact', '', fact); return 'I saved that in shared memory.'; }
      return examples;
    },
  };
}
