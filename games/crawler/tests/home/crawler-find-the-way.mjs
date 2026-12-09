// crawler on the cart through romdev, GL and WebGPU, by the pad: a player who knows nothing of floor 1 finds the way
// down by what the screen shows. One seat from the title; the hero stands still until the arrow by it appears (after
// 20 s on a floor), then the stick follows only the arrow (guide.u/v, the screen point it points to, against the
// hero's view.p1u/p1v): to the key, through its door, onto the exit. Floor 2 must be reached, with the EXIT label drawn
// over the hatch on the way (guide.exits_marked) and the arrow first pointing to the key (floor 1's door is shut).
// The following runs inside romdev as one input({op:'policy'}) call (the follower below looks every 8 frames, as
// before), so a run is about ten requests.
// Control: sw guide_off 1 (no EXIT label, no arrow) must leave the same player on floor 1 with nothing to follow.
//   node tests/crawler-find-the-way.mjs [--gl] [--webgpu] [--cart <path>]
import { romdev } from './lib/romdev.mjs';
import { mkdirSync } from 'node:fs';
import { resolve, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..'), SESSION = process.env.CRAWLER_SESSION || 'crawler-find-the-way', OUT = join(ROOT, 'out/crawler-find-the-way');
const arg = (n, d) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : d; };
const CART = resolve(arg('--cart', join(ROOT, 'build/cart-wgpu/carts/crawler.wasc')));
const BACKENDS = process.argv.includes('--gl') ? ['gl'] : process.argv.includes('--webgpu') ? ['webgpu'] : ['gl', 'webgpu'];
mkdirSync(OUT, { recursive: true });
// every exit tears this session's romdev host down, a failed run too: a host left loaded holds the server's memory
const rd = romdev({ session: SESSION, agent: 'crawler-find-the-way' });
const dbg = async () => { const v = await rd.tool('wasm', { op: 'debugState' }), o = {}; for (const f of v.fields) o[f.name] = f.values ?? f.value; return o; };
let fail = 0;
const check = (name, ok, detail) => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}: ${detail}`); if (!ok) fail++; };

/* the follower, sent to romdev as source (self-contained). A look every 8 frames: the stick toward the arrow's point
 * (none while no arrow shows), held 8 frames. When a look after a move finds the game out of play (game.state not 0)
 * the pad is let go and floor 2 is looked for every 10 frames for up to 240; then the following goes on. It follows
 * for up to `budget` frames of following (the waits not counted) and ends on floor 2. */
function follower(budget) {
  let frames = 0, moved = false, wait = -1;
  return (k) => {
    const v = (n) => +[].concat(k[n])[0];
    if (wait >= 0) {
      wait++;
      if (v('game.floor') !== 1) return { stop: true, result: { frames } };
      if (wait < 24) return { ports: [{}], hold: 10 };
      wait = -1;
    } else if (moved && v('game.state') !== 0) { wait = 0; return { ports: [{}], hold: 10, result: { frames } }; }
    if (frames >= budget) return { stop: true, result: { frames } };
    const kind = v('guide.kind');
    const du = (v('guide.u') - v('view.p1u')) * 16, dv = (v('guide.v') - v('view.p1v')) * 9, d = Math.hypot(du, dv);
    moved = true; frames += 8;
    return { ports: [kind && d > 1e-3 ? { axes: { lx: du / d, ly: dv / d } } : {}], hold: 8, result: { frames } };
  };
}

async function run(backend, tag, pre) {
  await rd.load(CART, backend);
  await rd.step(20);
  if (pre) await rd.cmd(pre);
  /* title: Start, Start, the hero (each press held 3 frames, let go 6), then standing: one input schedule */
  const s = await rd.seq([[{ start: true }, 3], [{}, 6], [{}, 10], [{ start: true }, 3], [{}, 6], [{}, 15], [{ south: true }, 3], [{}, 6], [{}, 30]], { fields: ['guide.kind'] });
  let first = +s.fields['guide.kind'], waited = 0, frames = 0;
  if (!first) { /* standing: the arrow comes, looked for every 30 frames for up to 30 s */
    const w = await rd.step(60 * 30, { fields: ['guide.kind'], stopWhen: { field: 'guide.kind', atLeast: 1, every: 30 } });
    first = +w.fields['guide.kind']; waited = w.framesRun;
  }
  if (first) {
    await rd.shot(join(OUT, `${backend}-${tag}-arrow.png`));
    const p = await rd.policy(follower, { fields: ['guide.kind', 'guide.u', 'guide.v', 'view.p1u', 'view.p1v', 'game.state', 'game.floor'], every: 8, maxFrames: 60 * 90 + 240 * 30, release: true }, 60 * 90);
    frames = p.result?.frames ?? 0;
  }
  await rd.set({});
  await rd.shot(join(OUT, `${backend}-${tag}-end.png`));
  const o = await dbg(), v = (n) => +[].concat(o[n])[0];
  return { first, waited, frames, floor: v('game.floor'), marked: v('guide.exits_marked'), keys: v('game.keys_used') };
}

for (const backend of BACKENDS) {
  console.log(`--- ${backend}`);
  const r = await run(backend, 'follow');
  check('the arrow appears while the player stands (to the key: the door is shut)', r.first === 2, `kind ${r.first} after ${(r.waited / 60).toFixed(1)} s`);
  check('following only the arrow reaches floor 2', r.floor === 2 && r.keys > 0, `floor ${r.floor} after ${(r.frames / 60).toFixed(1)} s of following (keys used ${r.keys})`);
  check('the EXIT label drawn over the hatch on the way', r.marked > 0, `${r.marked} frames`);
  const c = await run(backend, 'control', 'sw guide_off 1');
  check('control: sw guide_off 1, nothing to follow, floor 1', c.first === 0 && c.floor === 1 && c.marked === 0, `kind ${c.first}, floor ${c.floor}, EXIT labels ${c.marked}`);
}
console.log(fail ? `${fail} FAILED` : 'all ok');
await rd.bye(fail ? 1 : 0);
