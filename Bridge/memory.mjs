import { readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const mostFacts = 300, mostRoutes = 100, mostMoves = 160;
const index = value => Number.isInteger(value) && value >= 0 && value < 256;
function navigationMoves(edges) {
  const moves = new Map();
  for (const edge of edges) {
    if (!edge || (edge.app !== 0 && edge.app !== 1) || !index(edge.to)) continue;
    const { app, from, control, to } = edge;
    if (from === undefined && control === undefined) {
      moves.set(`${app}:${to}`, { app, to });
    } else if (index(from) && index(control) && from !== to) {
      moves.set(`${app}:${from}:${control}:${to}`, { app, from, control, to });
    }
  }
  return [...moves.values()].slice(-mostMoves);
}
const isID = id => typeof id === 'string' && /^[a-z0-9-]{1,40}$/i.test(id);
const isFact = fact => isID(fact?.id) && typeof fact.text === 'string' && fact.text.trim() !== '' && fact.text.length <= 500;
const isRoute = ([key, route]) => /^v2:[0-9a-f]{64}$/.test(key) && Number.isFinite(route?.learned) && Array.isArray(route.lines) && JSON.stringify(route).length <= 20_000;
const read = file => { try { return readFileSync(file, 'utf8'); } catch (error) { if (error.code === 'ENOENT') return null; throw error; } };

/**
 * What the owner's devices share: facts they were told, and workflows iPhone and iPad learned.
 * A device sends what it has not delivered yet and gets everything back, so sending twice is harmless.
 * The file is read each time. One that can't be read is an error, never an empty memory.
 */
export function sharedMemory(folder, where = () => ({})) {
  const setting = join(folder, 'shared-memory'), file = join(folder, 'memory.json');
  return text => {
    const ask = JSON.parse(text);
    if (read(setting) !== 'on') return JSON.stringify({ on: false });
    const before = read(file), kept = before === null ? {} : JSON.parse(before);
    let facts = kept.facts ?? [], routes = kept.routes ?? {};

    const drop = new Set(ask.drop ?? []);
    facts = drop.has('all') ? [] : facts.filter(fact => !drop.has(fact.id));
    for (const { id, text } of (ask.add ?? []).filter(isFact)) {
      if (!facts.some(fact => fact.id === id || fact.text.toLowerCase() === text.toLowerCase())) facts.push({ id, text });
    }
    facts = facts.slice(-mostFacts);

    for (const [key, route] of Object.entries(ask.routes ?? {}).filter(isRoute)) {
      if (!(routes[key]?.learned >= route.learned)) routes[key] = route;
    }
    routes = Object.fromEntries(Object.entries(routes).sort((a, b) => b[1].learned - a[1].learned).slice(0, mostRoutes));

    const navigation = navigationMoves([...(kept.navigation ?? []), ...(Array.isArray(ask.navigation) ? ask.navigation.slice(0, mostMoves) : [])]);
    const after = JSON.stringify({ facts, routes, navigation });
    if (after !== before) {
      writeFileSync(`${file}.new`, after, { mode: 0o600 });
      renameSync(`${file}.new`, file);
    }
    return JSON.stringify({ on: true, facts, ...(ask.routes ? { routes } : {}), ...(Array.isArray(ask.navigation) ? { navigation } : {}), ...where() });
  };
}
