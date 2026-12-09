// A gate's romdev client: one session, the tool calls a gate makes, and the range forms that replace loops.
//
// Ranges, not loops: a gate drives romdev with whole stretches in one request.
//   seq([[p0, frames, p1?], ...], {fields, stopWhen})   an input schedule (input({op:'sequence'}))
//   step(frames, {fields, stopWhen})                     frames with the pad as it is (frame({op:'step'}))
//   policy(fn, args, ...params)                          a bot that reacts to what it reads (input({op:'policy'})):
//       fn is a self-contained function (it is sent as source and runs in romdev's sandbox, so it may use nothing
//       from the gate's scope); policy() calls it with ...params (JSON) and the function it returns is the script,
//       (fields, history, t) => ({ports, hold?, stop?, log?, shot?, result?}).
//
//   import { romdev } from './lib/romdev.mjs';
//   const rd = romdev({ session: 'fighter-newcomer', agent: 'fighter-newcomer' });
//   await rd.load(cart, backend); await rd.seq([[{ south: true }, 4], [{}, 20]]);
//   const p = await rd.policy(bot, { fields: ['game.panel'], every: 4, maxFrames: 9000 }, seed);
//
// Every call counts toward `romdev calls: N` (printed at exit by ./romdev-url.mjs, which also prints romdev's
// floodWarning). A romdev error ends the run with exit 3 (infrastructure), after shutting the session's host down.
import { ROMDEV_URL } from './romdev-url.mjs';

/**
 * @param {{session: string, agent?: string, timeoutMs?: number}} opts
 */
export function romdev({ session, agent = session, timeoutMs = 600000 }) {
  const headers = { 'Content-Type': 'application/json', 'x-romdev-session': session, 'x-romdev-agent': agent };
  const bye = async (code) => {
    try { await fetch(`${ROMDEV_URL}/tool/host`, { method: 'POST', headers, body: '{"op":"shutdown"}', signal: AbortSignal.timeout(30000) }); } catch { /* the run ends either way */ }
    process.exit(code);
  };
  const tool = async (name, args) => {
    const r = await fetch(`${ROMDEV_URL}/tool/${name}`, { method: 'POST', headers, body: JSON.stringify(args), signal: AbortSignal.timeout(timeoutMs) });
    const t = await r.text();
    let j; try { j = JSON.parse(t); } catch { j = t; }
    if (!r.ok || j?.error) { console.error(`romdev ${name}: ${t.slice(0, 600)}`); await bye(3); }
    return j;
  };
  const ports = (p0 = {}, p1 = {}, ...more) => [p0, p1, ...more];
  const api = {
    tool, bye,
    /** load a cart; backend 'gl' loads it on GL, anything else on WebGPU */
    async load(path, backend, extra = {}) {
      const l = await tool('loadMedia', { platform: 'wasmcart', path, gpuPower: process.env.CW_GPU_POWER || 'low-power', ...(backend === 'gl' ? { wgpu: false } : {}), ...extra });
      if (!l.loaded) { console.error(JSON.stringify(l).slice(0, 300)); await bye(3); }
      return l;
    },
    /** one debug field's value (an array field comes back as its array) */
    async read(name) { const v = await tool('wasm', { op: 'read', name }); return v.values ?? v.value; },
    /** a debug command's reply, JSON-decoded when it is JSON */
    async cmd(text) {
      const j = await tool('wasm', { op: 'command', text });
      const v = j.reply ?? j.result ?? j.value ?? j;
      if (typeof v !== 'string') return v;
      try { return JSON.parse(v); } catch { return v; }
    },
    /** frames with the pad as it is; fields read at the end (and stopWhen) in the same call */
    step: (frames, opts = {}) => tool('frame', { op: 'step', frames, ...opts }),
    /** an input schedule: [[p0, frames, p1?, p2?, p3?], ...]; fields and stopWhen in the same call */
    seq: (steps, opts = {}) => tool('input', { op: 'sequence', steps: steps.map(([p0, frames, ...rest]) => ({ input: { ports: ports(p0, ...rest) }, frames })), ...opts }),
    /** press a button on a port for `hold` frames then let go for `after` frames: one request */
    press: (b, holdFrames = 4, after = 8, port = 0) => {
      const a = [{}, {}]; a[port] = { [b]: true };
      return tool('input', { op: 'sequence', steps: [{ input: { ports: a }, frames: holdFrames }, { input: { ports: [{}, {}] }, frames: after }] });
    },
    set: (...p) => tool('input', { op: 'set', ports: ports(...p) }),
    /** one frame stepped and its picture written to path */
    shot: (path, frames = 1) => tool('frame', { op: 'stepAndShot', frames, path }),
    /** a reacting bot for a whole stretch, one request (see the top of this file) */
    policy: (fn, args, ...params) => tool('input', { op: 'policy', script: script(fn, ...params), ...args }),
  };
  return api;
}

/** the policy script for a self-contained factory function and its JSON parameters */
export const script = (fn, ...params) => `(${fn.toString()})(${params.map((p) => JSON.stringify(p)).join(', ')})`;
