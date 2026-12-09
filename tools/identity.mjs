// A C game and its Lua port, tick for tick: runs each cart through romdev to the frames of --at (no input, or one
// pad schedule for all) and prints a JSON line per cart with the debug fields of --keys (and what explains a
// difference: --fields) at each frame. The carts must agree on every key at every frame (exit 1 otherwise, naming
// the first frame that differs). With --control <cart> that cart must DISAGREE with the first somewhere (a
// control that must fail: exit 1 when it agrees). With --shots <dir> a picture of each cart at each frame is
// written there and the pictures' bytes are compared too (reported, and counted as a failure with --same-pictures).
//
//   node tools/identity.mjs <c.wasc> <lua.wasc>... --keys game.hash,game.ticks [--gpu gl|webgpu] [--at 120,600,1800]
//        [--fields <regex>] [--control <cart.wasc>] [--pads <schedule.json>] [--shots <dir>] [--same-pictures]
// A schedule is [{ "frames": n, "pads": [["south", "up"], []] }, ...], held in turn from frame 1 (pad 0, pad 1...).
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync } from 'node:fs';
import { basename, join, resolve } from 'node:path';
import { Romdev } from './lib/romdev.mjs';

const argv = process.argv.slice(2);
const VALUED = ['gpu', 'at', 'keys', 'fields', 'control', 'pads', 'shots'];
const opt = (n, d) => { const i = argv.indexOf('--' + n); return i < 0 ? d : argv[i + 1]; };
const carts = argv.filter((a, i) => !a.startsWith('--') && !VALUED.includes((argv[i - 1] || '').slice(2)));
const keys = (opt('keys', '') || '').split(',').filter(Boolean);
const at = opt('at', '120,600,1800').split(',').map(Number).sort((a, b) => a - b);
const gpu = opt('gpu', 'gl'), control = opt('control'), shots = opt('shots');
const more = new RegExp(opt('fields', '^lua\\.(frames|alloc_frames|errors|error|jit_compiled|jit_failed|jit_rejected|jit_bails|programs_built)$'));
if (carts.length < 2 || !keys.length) {
  console.error('usage: node tools/identity.mjs <c.wasc> <lua.wasc>... --keys a,b [--gpu gl|webgpu] [--at 120,600] [--control <cart>] [--pads <file>] [--shots <dir>]');
  process.exit(2);
}
const schedule = opt('pads') ? JSON.parse(readFileSync(opt('pads'), 'utf8')) : null;

/** the schedule cut into the ranges between the frames of --at */
function ranges(last) {
  const todo = (schedule || [{ frames: last, pads: [] }]).map((s) => ({ frames: s.frames, pads: (s.pads || []).map((b) => ({ buttons: b })) }));
  const total = todo.reduce((s, x) => s + x.frames, 0);
  if (total < last) todo.push({ frames: last - total, pads: [] });
  return todo;
}

async function run(cart) {
  const r = await Romdev.load({ cart: resolve(cart), gpu, label: 'identity' });
  const row = { cart, gpu, frames: {}, shots: {} };
  try {
    const todo = ranges(at[at.length - 1]);
    for (const f of at) {
      const range = [];
      let need = f - r.frame;
      while (need > 0 && todo.length) {
        const s = todo[0], k = Math.min(need, s.frames);
        range.push({ pads: s.pads.length ? s.pads : [{ buttons: [] }], frames: k });
        s.frames -= k; need -= k;
        if (!s.frames) todo.shift();
      }
      // ranges of at most 600 frames a request (a request that runs for minutes outlives the client's wait)
      for (const seg of range) for (let n = seg.frames; n > 0; n -= 600) await r.run([{ pads: seg.pads, frames: Math.min(n, 600) }]);
      const all = await r.fields();
      row.frames[f] = Object.fromEntries(Object.entries(all).filter(([k]) => keys.includes(k) || more.test(k)));
      for (const k of keys) if (!(k in all)) throw new Error(`${cart} has no debug field ${k}`);
      if (shots) {
        mkdirSync(shots, { recursive: true });
        const p = await r.shot(join(shots, `${basename(cart, '.wasc')}-${carts.indexOf(cart) < 0 ? 'control' : carts.indexOf(cart)}-${gpu}-${f}.png`));
        row.shots[f] = createHash('md5').update(readFileSync(p)).digest('hex');
      }
    }
  } finally { await r.close(); }
  console.log(JSON.stringify(row));
  return row;
}

const rows = [];
for (const c of carts) rows.push(await run(c));
const key = (row, f) => keys.map((k) => JSON.stringify(row.frames[f][k])).join(' ');
const firstDifference = (row) => at.find((f) => key(row, f) !== key(rows[0], f));
let bad = 0;
for (const row of rows.slice(1)) {
  const f = firstDifference(row);
  if (f !== undefined) { bad++; console.log(`FAIL ${row.cart}: at frame ${f} ${keys.join(' ')} = ${key(row, f)}, not ${rows[0].cart}'s ${key(rows[0], f)}`); }
  for (const k of ['lua.errors']) for (const fr of at) if (row.frames[fr][k]) { bad++; console.log(`FAIL ${row.cart}: ${k} = ${row.frames[fr][k]} at frame ${fr} (${row.frames[fr]['lua.error'] || ''})`); break; }
  if (shots) {
    const diff = at.filter((fr) => row.shots[fr] !== rows[0].shots[fr]);
    if (diff.length) { console.log(`${argv.includes('--same-pictures') ? 'FAIL' : 'note'} ${row.cart}: the picture differs from ${rows[0].cart}'s at frame(s) ${diff.join(', ')} (${shots})`); if (argv.includes('--same-pictures')) bad++; }
    else console.log(`ok   ${row.cart}: the same picture as ${rows[0].cart}, byte for byte, at frames ${at.join(', ')}`);
  }
}
if (!bad) console.log(`ok   ${rows.length} carts, the same ${keys.join(', ')} at frames ${at.join(', ')} on ${gpu}: ${at.map((f) => key(rows[0], f)).join(' | ')}`);
if (control) {
  const row = await run(control), f = firstDifference(row);
  if (f === undefined) { bad++; console.log(`FAIL control: ${control} gives the same numbers as ${rows[0].cart}: the check cannot see a difference`); }
  else console.log(`ok   control: ${control} differs from ${rows[0].cart} from frame ${f}, as it must (${key(row, f)} against ${key(rows[0], f)})`);
}
process.exit(bad ? 1 : 0);
