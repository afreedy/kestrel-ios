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

function cleanList(value, itemLimit = 280) {
  if (!Array.isArray(value)) return [];
  const out = [];
  for (const item of value) {
    if (out.length >= maxList) break;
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
    ...(caveat ? { caveat } : {}),
    recordedSteps: cleanSteps(raw.recordedSteps),
    conversation,
  };
}

/**
 * Coordinates single-use, expiring task handoffs between a paired phone/iPad
 * and the local Kestrel desktop app.
 *
 * Ownership transfers only after the destination confirms receipt (`reply` with
 * `accept: true`), preventing both split-brain execution and dropped tasks.
 */
export function handoffBroker(folder, { now = Date.now, ttl = handoffLife, ackTimeout = defaultAckTimeout, log = () => {} } = {}) {
  const setting = join(folder, 'handoff');
  /** @type {Map<string, { handoff: object, fromDeviceId: string, expiresAtMs: number, resolve: (value: object) => void, timer: ReturnType<typeof setTimeout> | null }>} */
  const pending = new Map();
  /** @type {Map<string, number>} id -> expiry ms (kept until expiry to block replay) */
  const consumed = new Map();
  /** @type {Map<string, number>} id -> expiry ms (caller disconnected before destination replied) */
  const cancelled = new Map();
  /** @type {{ push: (event: object) => void, close: () => void } | null} */
  let watcher = null;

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
    for (const [id, exp] of consumed) {
      if (exp <= t) consumed.delete(id);
    }
    for (const [id, exp] of cancelled) {
      if (exp <= t) cancelled.delete(id);
    }
  };

  return {
    enabled,
    status() {
      prune();
      return { enabled: enabled(), watcherReady: watcher !== null, pending: pending.size };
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
      const cleanup = () => {
        if (watcher === current) watcher = null;
      };
      signal?.addEventListener('abort', cleanup, { once: true });
      return cleanup;
    },
    /**
     * Submits a task handoff and waits for the local Mac app to claim or reject it.
     * Returns `{ ok: true, status: 'claimed', id, target }` only once ownership transferred.
     */
    async send(rawHandoff, { fromDeviceId = 'unknown', signal } = {}) {
      prune();
      if (!enabled()) return { ok: false, reason: 'disabled' };
      const handoff = normalizeHandoff(rawHandoff, { now, ttl });
      if (!handoff) return { ok: false, reason: 'invalid' };
      if (handoff.target !== 'mac') return { ok: false, reason: 'unsupported' };
      if (consumed.has(handoff.id) || pending.has(handoff.id)) {
        return { ok: false, reason: 'consumed', id: handoff.id };
      }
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
