import { randomUUID } from 'node:crypto';
import { connect as tcp } from 'node:net';
import { connect as tls } from 'node:tls';
import { close, open } from './seal.mjs';

export function memoryPair(link) {
  if (typeof link !== 'string' || link.length > 2048) throw new Error('pair');
  const url = new URL(link.trim());
  const field = name => url.searchParams.get(name) ?? '';
  const host = field('h'), port = Number(field('p')), token = field('k'), away = field('a');
  if (url.protocol !== 'mobiledive:' || url.host !== 'mac' || url.username || url.password ||
      !/^[a-z0-9.-]{1,253}$/i.test(host) || !Number.isInteger(port) || port < 1 || port > 65535 ||
      !/^[a-z0-9_-]{43}$/i.test(token)) throw new Error('pair');
  const remote = away.match(/^([a-z0-9.-]{1,253})(?::(\d{1,5}))?$/i);
  const remotePort = Number(remote?.[2] ?? 443);
  if (away && (!remote || remotePort < 1 || remotePort > 65535)) throw new Error('pair');
  return { host, port, key: Buffer.from(token, 'base64url'), remote: remote ? { host: remote[1], port: remotePort } : null };
}

async function* lines(socket) {
  let pending = '';
  socket.setEncoding('utf8');
  for await (const chunk of socket) {
    pending += chunk;
    if (pending.length > 32768) throw new Error('service');
    let end;
    while ((end = pending.indexOf('\n')) !== -1) {
      const line = pending.slice(0, end);
      pending = pending.slice(end + 1);
      yield line;
    }
  }
}

export async function askMemory(link, words, signal) {
  return memoryRequest(link, { kind: 'memory', messages: [{ owner: true, text: words }] }, signal);
}

export async function checkMemoryLink(link, signal) {
  try { memoryPair(link); } catch { throw new Error('pair'); }
  const reply = await memoryRequest(link, { kind: 'memoryStatus' }, signal);
  if (JSON.parse(reply).enabled !== true) throw new Error('memory-off');
}

async function memoryRequest(link, body, signal) {
  const { host, port, key, remote } = memoryPair(link);
  const routes = remote ? [{ host, port }, { ...remote, secure: true }] : [{ host, port }];
  for (const route of routes) {
    signal.throwIfAborted();
    const socket = route.secure ? tls({ ...route, servername: route.host }) : tcp(route);
    const stop = () => socket.destroy();
    signal.addEventListener('abort', stop, { once: true });
    socket.setTimeout(2500, stop);
    let sent = false;
    try {
      const id = randomUUID();
      let index = 0, text;
      for await (const line of lines(socket)) {
        if (!sent) {
          open(line, key, 'here');
          signal.throwIfAborted();
          sent = true;
          const ask = { id, at: Math.floor(Date.now() / 1000), ...body };
          socket.setTimeout(5000, stop);
          socket.write(close(Buffer.from(JSON.stringify(ask)), key, 'ask') + '\n');
        } else {
          const answer = JSON.parse(open(line, key, `${id}:${index++}`));
          if (answer.error) throw new Error('service');
          if (typeof answer.text === 'string') text = answer.text;
          if (answer.done && text) return text;
        }
      }
    } catch {
      signal.throwIfAborted();
    } finally {
      signal.removeEventListener('abort', stop);
      socket.destroy();
    }
    if (sent) break;
  }
  throw new Error('service');
}
