// Ephemeral, single-use task handoff between the owner's paired devices.
// Kept in memory only (never written to disk), expires after 10 minutes, and
// requires explicit opt-in via the `handoff` setting file on this computer.
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

/** Milliseconds a handoff package remains valid. */
export const handoffLife = 10 * 60_000;
/** Milliseconds to wait for the local app to acknowledge a live handoff. */
export const defaultAckTimeout = 8_000;
const maxPayloadBytes = 32_768;
const maxSteps = 40;
const maxList = 25;
const maxConversation = 16;
/** How long a dropped watcher gets to come back before the Mac counts as closed. */
const watcherGrace = 3_000;
/** After this long without a device at work, its next plan is news to the Mac. */
const quietAfter = 5 * 60_000;

const isID = id => typeof id === 'string' && /^[a-z0-9-]{1,64}$/i.test(id);
const targets = new Set(['mac', 'phone', 'ipad', 'windows']);
const stepStatuses = new Set(['done', 'notDone', 'unsure']);

const read = file => {
  try { return readFileSync(file, 'utf8'); } catch (error) {
    if (error.code === 'ENOENT') return null;
    throw error;
  }
};

function cleanText(value, limit) {
  if (typeof value !== 'string') return '';
  return value.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, '').trim().slice(0, limit);
}

function cleanList(value, itemLimit = 280, most = maxList) {
  if (!Array.isArray(value)) return [];
  const out = [];
  for (const item of value) {
    if (out.length >= most) break;
    const text = cleanText(item, itemLimit);
    if (text) out.push(text);
  }
  return out;
}

function cleanSteps(value) {
  if (!Array.isArray(value)) return [];
  const out = [];
  for (const item of value) {
    if (out.length >= maxSteps) break;
    if (!item || typeof item !== 'object') continue;
    const action = cleanText(item.action, 240);
    if (!action || !stepStatuses.has(item.status)) continue;
    const note = cleanText(item.note, 240);
    out.push(note ? { action, status: item.status, note } : { action, status: item.status });
  }
  return out;
}

function cleanConversation(value) {
  if (!Array.isArray(value)) return [];
  const out = [];
  for (const item of value) {
    if (out.length >= maxConversation) break;
    if (!item || typeof item !== 'object' || typeof item.owner !== 'boolean') continue;
    // Screenshots and raw attachments never travel in a handoff.
    if (item.image != null || item.imageBytes != null) return null;
    const text = cleanText(item.text, 1200);
    if (text) out.push({ owner: item.owner, text });
  }
  return out;
}

export function normalizeHandoff(raw, { now = Date.now, ttl = handoffLife } = {}) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  if (raw.image != null || raw.screenshot != null || raw.imageBytes != null) return null;
  try {
    if (Buffer.byteLength(JSON.stringify(raw), 'utf8') > maxPayloadBytes) return null;
  } catch {
    return null;
  }
  if (raw.version !== undefined && raw.version !== 1) return null;
  if (!isID(raw.id)) return null;
  if (!targets.has(raw.target)) return null;

  const originalRequest = cleanText(raw.originalRequest, 1200);
  const summary = cleanText(raw.summary, 320);
  const goal = cleanText(raw.goal, 600);
  if (!summary && !goal && !originalRequest) return null;

  const requests = cleanList(raw.requests, 320);
  const screen = cleanList(raw.screen, 160, 40);
  const conversation = cleanConversation(raw.conversation);
  if (conversation === null) return null;

  const nowSec = Math.floor(now() / 1000);
  const maxExpSec = Math.floor((now() + ttl) / 1000);
  const createdAt = Number.isInteger(raw.createdAt) && raw.createdAt > 0 && raw.createdAt <= nowSec + 60
    ? raw.createdAt : nowSec;
  const requestedExp = Number.isInteger(raw.expiresAt) ? raw.expiresAt : maxExpSec;
  const expiresAt = Math.min(requestedExp, maxExpSec);
  if (expiresAt <= nowSec) return null;

  const sourceDevice = cleanText(raw.sourceDevice, 60) || 'iPhone';
  const sourceApp = cleanText(raw.sourceApp, 120) || undefined;
  const caveat = cleanText(raw.caveat, 400) || undefined;

  return {
    version: 1,
    id: raw.id,
    sourceDevice,
    ...(sourceApp ? { sourceApp } : {}),
    target: raw.target,
    createdAt,
    expiresAt,
    originalRequest: originalRequest || goal || summary,
    summary: summary || goal || originalRequest,
    goal: goal || summary || originalRequest,
    done: cleanList(raw.done),
    left: cleanList(raw.left),
    unsure: cleanList(raw.unsure),
    details: cleanList(raw.details, 400),
    ...(requests.length ? { requests } : {}),
    ...(screen.length ? { screen } : {}),
    ...(caveat ? { caveat } : {}),
    recordedSteps: cleanSteps(raw.recordedSteps),
    conversation,
  };
}

/**
 * Coordinates single-use, expiring task handoffs between the owner's paired devices:
 * - iPhone/iPad -> Mac: live two-phase claim via the local desktop watcher (`reply`).
 * - Mac -> iPhone/iPad: ephemeral in-memory queue (`pending` peek, atomic `claim`, `cancel`),
 *   since iOS suspends Kestrel between calls and requires explicit owner approval to share screen.
 */
export function handoffBroker(folder, {
  now = Date.now,
  ttl = handoffLife,
  ackTimeout = defaultAckTimeout,
  grace = watcherGrace,
  hasDevices = () => true,
  log = () => {},
} = {}) {
  const setting = join(folder, 'handoff');
  /** @type {Map<string, { handoff: object, fromDeviceId: string, expiresAtMs: number, resolve: (value: object) => void, timer: ReturnType<typeof setTimeout> | null }>} */
  const pending = new Map();
  /** @type {Map<string, { handoff: object, expiresAtMs: number }>} target ('phone' | 'ipad') -> queued handoff */
  const queued = new Map();
  /** @type {Map<string, number>} id -> expiry ms (kept until expiry to block replay) */
  const consumed = new Map();
  /** @type {Map<string, number>} id -> expiry ms (caller disconnected before destination replied) */
  const cancelled = new Map();
  /** The answer already given to one attempt, for when its connection broke before it arrived. A retry repeats the token. */
  const answered = new Map();
  /** @type {{ push: (event: object) => void, close: () => void } | null} */
  let watcher = null, watcherLostAt = -Infinity, activeAt = -Infinity, activeBy;
  const arrivals = new Set();
  const told = (key, result, expiresAtMs) => { if (key) answered.set(key, { result, expiresAtMs }); return result; };
  const attempt = (op, id, token) => isID(token) ? `${op}:${id}:${token}` : null;
  const watcherBack = signal => new Promise(resolve => {
    const finish = () => { clearTimeout(timer); arrivals.delete(finish); signal?.removeEventListener('abort', finish); resolve(); };
    const timer = setTimeout(finish, grace);
    timer.unref?.();
    arrivals.add(finish);
    signal?.addEventListener('abort', finish, { once: true });
  });

  const enabled = () => read(setting)?.trim() === 'on';

  const prune = () => {
    const t = now();
    for (const [id, entry] of pending) {
      if (entry.expiresAtMs <= t) {
        if (entry.timer) clearTimeout(entry.timer);
        pending.delete(id);
        entry.resolve({ ok: false, reason: 'expired', id });
      }
    }
    for (const [target, entry] of queued) {
      if (entry.expiresAtMs <= t) {
        queued.delete(target);
      }
    }
    for (const [id, exp] of consumed) {
      if (exp <= t) consumed.delete(id);
    }
    for (const [key, entry] of answered) {
      if (entry.expiresAtMs <= t) answered.delete(key);
    }
    for (const [id, exp] of cancelled) {
      if (exp <= t) cancelled.delete(id);
    }
  };

  return {
    enabled,
    status() {
      prune();
      return { enabled: enabled(), watcherReady: watcher !== null, pending: pending.size, queued: queued.size };
    },
    /** Registers the single local desktop app watcher. A newer watcher replaces an older one. */
    watch(push, signal, onReplaced = () => {}) {
      if (watcher) {
        const previous = watcher;
        watcher = null;
        previous.close();
      }
      const current = {
        push,
        close: () => { onReplaced(); },
      };
      watcher = current;
      for (const arrived of [...arrivals]) arrived();
      const cleanup = () => {
        if (watcher === current) { watcher = null; watcherLostAt = now(); }
      };
      signal?.addEventListener('abort', cleanup, { once: true });
      return cleanup;
    },
    /**
     * Submits a task handoff:
     * - target === 'mac': waits for the local Mac app to claim or reject it.
     * - target === 'phone' | 'ipad': queues in memory for pickup by that paired device (local Mac only).
     */
    async send(rawHandoff, { fromDeviceId = 'unknown', fromMain = false, token, signal } = {}) {
      prune();
      if (!enabled()) return { ok: false, reason: 'disabled' };
      const handoff = normalizeHandoff(rawHandoff, { now, ttl });
      if (!handoff) return { ok: false, reason: 'invalid' };
      const key = attempt('send', handoff.id, token);
      if (key && answered.has(key)) return answered.get(key).result;
      if (handoff.target === 'phone' || handoff.target === 'ipad') {
        if (!fromMain) return { ok: false, reason: 'forbidden', id: handoff.id };
        if (!hasDevices()) return { ok: false, reason: 'no_devices', id: handoff.id };
        const alreadyQueued = [...queued.values()].some(item => item.handoff.id === handoff.id);
        if (consumed.has(handoff.id) || alreadyQueued) {
          return { ok: false, reason: 'consumed', id: handoff.id };
        }
        const expiresAtMs = Math.min(handoff.expiresAt * 1000, now() + ttl);
        queued.set(handoff.target, { handoff, expiresAtMs });
        log(`queued ${handoff.id} -> ${handoff.target}`);
        return told(key, { ok: true, status: 'queued', id: handoff.id, target: handoff.target }, expiresAtMs);
      }
      if (handoff.target !== 'mac') return { ok: false, reason: 'unsupported' };
      if (consumed.has(handoff.id) || pending.has(handoff.id)) {
        return { ok: false, reason: 'consumed', id: handoff.id };
      }
      if (!watcher && now() - watcherLostAt < 10_000) await watcherBack(signal);
      if (signal?.aborted) return { ok: false, reason: 'cancelled', id: handoff.id };
      if (!watcher) return { ok: false, reason: 'unavailable', id: handoff.id };

      const expiresAtMs = Math.min(handoff.expiresAt * 1000, now() + ttl);
      return new Promise(resolve => {
        let settled = false;
        const finish = result => {
          if (settled) return;
          settled = true;
          const entry = pending.get(handoff.id);
          if (entry?.timer) clearTimeout(entry.timer);
          pending.delete(handoff.id);
          signal?.removeEventListener('abort', onAbort);
          if (result.ok) told(key, result, expiresAtMs);
          resolve(result);
        };
        const onAbort = () => {
          cancelled.set(handoff.id, expiresAtMs);
          log(`cancelled ${handoff.id}`);
          finish({ ok: false, reason: 'cancelled', id: handoff.id });
        };
        const waitMs = Math.max(50, Math.min(ackTimeout, expiresAtMs - now()));
        const timer = setTimeout(() => {
          log(`timeout ${handoff.id}`);
          finish({ ok: false, reason: 'timeout', id: handoff.id });
        }, waitMs);
        timer.unref?.();

        pending.set(handoff.id, { handoff, fromDeviceId, expiresAtMs, resolve: finish, timer });
        signal?.addEventListener('abort', onAbort, { once: true });

        try {
          watcher.push({ event: 'incoming', handoff });
        } catch {
          watcher = null;
          finish({ ok: false, reason: 'unavailable', id: handoff.id });
        }
      });
    },
    /** A paired device is planning. The Mac gets its own model ready, so taking over doesn't wait for one to start. */
    deviceActive(id) {
      const news = id !== activeBy || now() - activeAt > quietAfter;
      activeAt = now();
      if (!news || !watcher || !enabled()) return;
      activeBy = id;
      try { watcher.push({ event: 'active' }); } catch {}
    },
    /** Non-destructive peek for a paired iPhone or iPad to show a pickup banner. */
    pending({ target } = {}) {
      prune();
      if (!enabled()) return { ok: false, reason: 'disabled', handoff: null };
      if (target !== 'phone' && target !== 'ipad') return { ok: false, reason: 'invalid', handoff: null };
      const entry = queued.get(target);
      return { ok: true, handoff: entry ? entry.handoff : null };
    },
    /** Atomic single-use claim by a paired iPhone or iPad once its call is live. */
    claim({ id, target, token } = {}) {
      prune();
      if (!enabled()) return { ok: false, reason: 'disabled', ...(isID(id) ? { id } : {}) };
      const key = attempt('claim', target, token);
      if (key && answered.has(key)) return answered.get(key).result;
      let matchedTarget = null;
      let entry = null;
      if (id !== undefined && id !== null && id !== '') {
        if (!isID(id)) return { ok: false, reason: 'invalid' };
        for (const [t, item] of queued) {
          if (item.handoff.id === id && (!target || t === target)) {
            matchedTarget = t;
            entry = item;
            break;
          }
        }
        if (!entry) {
          if (consumed.has(id)) return { ok: false, reason: 'consumed', id };
          return { ok: false, reason: 'expired', id };
        }
      } else {
        if (target !== 'phone' && target !== 'ipad') return { ok: false, reason: 'invalid' };
        entry = queued.get(target);
        matchedTarget = target;
        if (!entry) return { ok: false, reason: 'none' };
      }
      queued.delete(matchedTarget);
      consumed.set(entry.handoff.id, entry.expiresAtMs);
      log(`claimed ${entry.handoff.id} -> ${matchedTarget}`);
      try { watcher?.push({ event: 'claimed', id: entry.handoff.id, target: matchedTarget }); } catch {}
      return told(key, { ok: true, status: 'claimed', id: entry.handoff.id, target: matchedTarget, handoff: entry.handoff }, now() + 60_000);
    },
    /** Dismisses a queued handoff so it will not reappear or auto-claim later. */
    cancel({ id, target } = {}) {
      prune();
      if (!enabled()) return { ok: false, reason: 'disabled' };
      if (id !== undefined && id !== null && id !== '') {
        if (!isID(id)) return { ok: false, reason: 'invalid' };
        for (const [t, item] of queued) {
          if (item.handoff.id === id && (!target || t === target)) {
            queued.delete(t);
            consumed.set(id, item.expiresAtMs);
            log(`dismissed ${id}`);
            return { ok: true, status: 'cancelled', id };
          }
        }
        return { ok: true, status: 'cancelled', id };
      }
      if (target === 'phone' || target === 'ipad') {
        const item = queued.get(target);
        if (item) {
          queued.delete(target);
          consumed.set(item.handoff.id, item.expiresAtMs);
          log(`dismissed ${item.handoff.id}`);
          return { ok: true, status: 'cancelled', id: item.handoff.id };
        }
        return { ok: true, status: 'cancelled' };
      }
      return { ok: false, reason: 'invalid' };
    },
    /**
     * Local desktop app confirms (`accept: true`) or rejects (`accept: false`) a pending handoff.
     * Atomic single-use transition: the sender is notified only if the entry is still live.
     */
    reply({ id, accept, reason, target } = {}) {
      prune();
      if (!isID(id)) return { ok: false, reason: 'invalid' };
      const entry = pending.get(id);
      if (!entry) {
        if (cancelled.has(id)) return { ok: false, reason: 'cancelled', id };
        if (consumed.has(id)) return { ok: false, reason: 'consumed', id };
        return { ok: false, reason: 'expired', id };
      }
      if (accept === true) {
        if (!enabled()) {
          entry.resolve({ ok: false, reason: 'disabled', id });
          return { ok: false, reason: 'disabled', id };
        }
        consumed.set(id, entry.expiresAtMs);
        const targetName = cleanText(target, 60) || 'Mac';
        log(`claimed ${id} -> ${targetName}`);
        entry.resolve({ ok: true, status: 'claimed', id, target: targetName });
        return { ok: true, status: 'claimed', id, target: targetName };
      }
      const cleanReason = /^[a-z_]{1,32}$/.test(String(reason ?? '')) ? String(reason) : 'rejected';
      log(`rejected ${id}: ${cleanReason}`);
      entry.resolve({ ok: false, reason: cleanReason, id });
      return { ok: true, status: 'rejected', id, reason: cleanReason };
    },
  };
}
