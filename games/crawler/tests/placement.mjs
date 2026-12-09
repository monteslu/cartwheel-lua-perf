// Crawler's grounding at run time: the Lua port stands every wall, door, torch, prop, spawner and pickup where the
// C game does. tools/check-levels.mjs (the home repository's, copied unchanged) proves the floors' data grounded
// (every model's lowest point on the floor, every torch on a wall, nothing inside a wall; its broken floors are its
// controls); this check proves that both builds draw the same floors from that data. One floor of each tileset is
// entered on the C cart and on the Lua cart (`floor <n>`, the bots' game, no HUD), and the two pictures compared:
// at most --max (0.2%) of the pixels may differ by more than 8 levels in a channel.
// Control, which must fail: the Lua cart with its walls hidden (the view's own CRAWLER_HIDE=8 switch).
//   node tests/placement.mjs --c <crawler_auto.wasc> --lua <crawler_auto.wasc> [--gl] [--webgpu] [--floors 1,21,...]
import { mkdirSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url)), REPO = resolve(HERE, '../../..');
const { Romdev } = await import(join(REPO, 'tools/lib/romdev.mjs'));
const { readImage } = await import(pathToFileURL(join(REPO, 'deps/cartwheel-sdk/linux-x64/tools/lib/png.mjs')));
const arg = (n, d) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : d; };
const C = resolve(arg('--c', join(HERE, '../c/build/cart-wgpu/carts/crawler_auto.wasc')));
const LUA = resolve(arg('--lua', join(HERE, '../lua/build/cart-wgpu/carts/crawler_auto.wasc')));
const OUT = join(dirname(LUA), '../../../out/placement');
const FLOORS = arg('--floors', '1,21,41,61,81,101').split(',').map(Number);
const MAX = +arg('--max', '0.002');
const BACKENDS = process.argv.includes('--gl') ? ['gl'] : process.argv.includes('--webgpu') ? ['webgpu'] : ['gl', 'webgpu'];
mkdirSync(OUT, { recursive: true });
let fail = 0;
const check = (name, ok, detail) => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}: ${detail}`); if (!ok) fail++; };

async function picture(cart, gpu, floor, tag, hide) {
  const r = await Romdev.load({ cart, gpu, label: `crawler-placement-${tag}`, firstCommand: hide ? 'env CRAWLER_HIDE=8' : null });
  try {
    await r.step(29);
    await r.command(`floor ${floor}`);
    await r.stepTo(90);
    const f = await r.fields();
    if (f['game.floor'] !== floor) throw new Error(`${cart}: on floor ${f['game.floor']}, not ${floor}`);
    return readImage(await r.shot(join(OUT, `${gpu}-${floor}-${tag}.png`)));
  } finally { await r.close(); }
}
function differ(a, b) {
  let n = 0;
  for (let i = 0; i < a.rgba.length; i += 4)
    if (Math.abs(a.rgba[i] - b.rgba[i]) > 8 || Math.abs(a.rgba[i + 1] - b.rgba[i + 1]) > 8 || Math.abs(a.rgba[i + 2] - b.rgba[i + 2]) > 8) n++;
  return n / (a.w * a.h);
}
for (const gpu of BACKENDS) {
  for (const fl of FLOORS) {
    const c = await picture(C, gpu, fl, 'c'), l = await picture(LUA, gpu, fl, 'lua');
    const d = differ(c, l);
    check(`${gpu} floor ${fl}: the Lua port draws the floor as C does`, d <= MAX, `${(d * 100).toFixed(4)}% of pixels differ (at most ${(MAX * 100).toFixed(2)}%)`);
  }
  const c = await picture(C, gpu, FLOORS[0], 'c'), h = await picture(LUA, gpu, FLOORS[0], 'lua-hidden', true);
  const d = differ(c, h);
  check(`${gpu} control: the Lua port with its walls hidden differs`, d > MAX, `${(d * 100).toFixed(2)}% of pixels differ`);
}
console.log(fail ? `${fail} FAILED` : 'all ok');
process.exit(fail ? 1 : 0);
