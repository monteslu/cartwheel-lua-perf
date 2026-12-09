// crawler on the cart through romdev, GL and WebGPU, by the pad: floor 1 is cleared from the title by one player
// walking with the stick (to the key, through its door, onto the exit), alone and with a second seat that joined and
// was never played. A seat nobody plays holds nobody back: the screen follows the player and carries the idle hero
// along, so the player reaches floor 2; the view glides off the idle hero (no camera jerk, view.cam_jerks, as alone).
// The walk runs inside romdev as one input({op:'policy'}) call (the walker below looks every 6 frames, as before), so
// a run is about ten requests.
// Control: sw idle_anchor 1 (the idle seat holds the team back, as the game once let it) must keep the player from
// the key, so floor 2 is never reached in the same frames.
//   node tests/crawler-left-behind.mjs [--gl] [--webgpu] [--cart <path>]
import { romdev } from './lib/romdev.mjs';
import { mkdirSync } from 'node:fs';
import { resolve, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..'), SESSION = process.env.CRAWLER_SESSION || 'crawler-left-behind', OUT = join(ROOT, 'out/crawler-left-behind');
const arg = (n, d) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : d; };
const CART = resolve(arg('--cart', join(ROOT, 'build/cart-wgpu/carts/crawler.wasc')));
const BACKENDS = process.argv.includes('--gl') ? ['gl'] : process.argv.includes('--webgpu') ? ['webgpu'] : ['gl', 'webgpu'];
mkdirSync(OUT, { recursive: true });
// every exit tears this session's romdev host down, a failed run too: a host left loaded holds the server's memory
const rd = romdev({ session: SESSION, agent: 'crawler-left-behind' });
const dbg = async () => { const v = await rd.tool('wasm', { op: 'debugState' }), o = {}; for (const f of v.fields) o[f.name] = f.values ?? f.value; return o; };
let fail = 0;
const check = (name, ok, detail) => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}: ${detail}`); if (!ok) fail++; };

// floor 1 (tools/levels/001.txt, 28 x 20 tiles): out of the start room, along the hall, up into the key's room, back
// down to the door, through it and onto the exit
const ROUTE = [[5, 4], [5, 8], [5, 10], [12, 10], [21, 9], [21, 7], [21, 5], [24, 3], [21, 5], [21, 7], [23, 10], [23.5, 11.5], [23.5, 13], [24, 15.4], [24, 16.2]];
const W = 28, H = 20;

/* the walker, sent to romdev as source (self-contained): a look every 6 frames; the stick toward the next point of
 * the route; a point is passed when within 0.3 tiles or after 100 looks on it; the walk ends when the route is done
 * or the game leaves play (game.state not 0) */
function walker(route, W, H) {
  let i = 0, n = 0, frames = 0;
  return (k) => {
    const st = +[].concat(k['game.state'])[0];
    const tx = [].concat(k['player.x'])[0] / 200 + W / 2 - 0.5, ty = [].concat(k['player.y'])[0] / 200 + H / 2 - 0.5;
    for (;;) {
      if (i >= route.length) return { stop: true, result: { frames } };
      if (n >= 100) { if (st !== 0) return { stop: true, result: { frames } }; i++; n = 0; continue; }
      const dx = route[i][0] - tx, dy = route[i][1] - ty, d = Math.hypot(dx, dy);
      if (d < 0.3 || st !== 0) { if (st !== 0) return { stop: true, result: { frames } }; i++; n = 0; continue; }
      n++; frames += 6;
      return { ports: [{ axes: { lx: dx / d, ly: dy / d } }, {}], hold: 6, result: { frames } };
    }
  };
}

// from the title: the seats join (P1, and P2 when idle), P1 picks its hero, then walks; P2 never touches its pad
async function run(backend, tag, idle, pre) {
  await rd.load(CART, backend);
  await rd.step(20);
  if (pre) await rd.cmd(pre);
  /* title: Start, P1 joins (and P2), Start, the pick: one input schedule (each press held 3 frames, let go 6) */
  const join2 = idle ? [[{}, 3, { south: true }], [{}, 6]] : [];
  const j = await rd.seq([[{ start: true }, 3], [{}, 6], [{}, 10], [{ south: true }, 3], [{}, 6], ...join2,
    [{ start: true }, 3], [{}, 6], [{}, 15], [{ south: true }, 3], [{}, 6]], { fields: ['player.hp'] });
  let hp = j.fields['player.hp'];
  if (hp[0] === 0) hp = (await rd.step(60 * 25, { fields: ['player.hp'], stopWhen: { field: 'player.hp', index: 0, atLeast: 1, every: 30 } })).fields['player.hp']; /* the pick ends (all ready, or its 20 s) */
  const seats = hp.filter((h) => h > 0).length;
  const p = await rd.policy(walker, { fields: ['player.x', 'player.y', 'game.state'], every: 6, maxFrames: ROUTE.length * 600 }, ROUTE, W, H);
  const frames = p.result?.frames ?? 0;
  /* the pads let go (the policy releases them); floor 2 within 240 frames, looked at every 10 */
  const e = await rd.step(240, { fields: ['game.floor', 'player.x', 'player.y'], stopWhen: { field: 'game.floor', atLeast: 2, every: 10 } });
  const floor = +e.fields['game.floor'];
  const tx = e.fields['player.x'][0] / 200 + W / 2 - 0.5, ty = e.fields['player.y'][0] / 200 + H / 2 - 0.5;
  await rd.shot(join(OUT, `${backend}-${tag}.png`));
  const o = await dbg(), v = (n) => +[].concat(o[n])[0];
  return { seats, floor, frames, keys: v('game.keys_used'), carried: v('game.carried'), jerks: v('view.cam_jerks'), at: `${tx.toFixed(1)},${ty.toFixed(1)}` };
}

for (const backend of BACKENDS) {
  console.log(`--- ${backend}`);
  const one = await run(backend, 'alone', false);
  check('one seat: floor 1 cleared by the stick', one.seats === 1 && one.floor === 2, `${one.seats} seat(s), floor ${one.floor} after ${one.frames} frames (keys used ${one.keys})`);
  const two = await run(backend, 'idle-seat', true);
  check('a second seat nobody plays: floor 1 still cleared', two.seats === 2 && two.floor === 2 && two.carried > 0, `${two.seats} seats, floor ${two.floor} after ${two.frames} frames (keys used ${two.keys}, the idle hero carried ${two.carried} times)`);
  check('the view glides off the idle hero', two.jerks <= one.jerks, `${two.jerks} camera jerks (alone ${one.jerks})`);
  const ctl = await run(backend, 'control', true, 'sw idle_anchor 1');
  check('control: sw idle_anchor 1, the idle seat holds the player short of the key', ctl.seats === 2 && ctl.floor === 1 && ctl.keys === 0, `${ctl.seats} seats, floor ${ctl.floor}, keys used ${ctl.keys}, the player stopped at ${ctl.at}`);
}
console.log(fail ? `${fail} FAILED` : 'all ok');
await rd.bye(fail ? 1 : 0);
