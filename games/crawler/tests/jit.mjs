// Crawler in Lua, the runtime JIT on against off: the same game and the same picture. The bots' game (crawler_auto)
// runs twice on each backend, once as it ships (hot functions compiled to wasm and linked by the host) and once with
// `lua_jit off` sent before the first tick: game.hash, game.ticks, game.enemies and game.kills must be equal at every
// frame looked at, and the pictures at the last one the same bytes. The run with the JIT must have compiled functions
// (lua.jit_compiled above 0, none failed), and the run without must compile nothing after the switch, or the
// comparison says nothing.
// Control, which must fail: the same game one frame further on is not the same state or picture.
//   node tests/jit.mjs --cart <crawler_auto.wasc> [--gl] [--webgpu] [--at 300,900,1800]
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url)), REPO = resolve(HERE, '../../..');
const { Romdev } = await import(join(REPO, 'tools/lib/romdev.mjs'));
const arg = (n, d) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : d; };
const CART = resolve(arg('--cart', join(HERE, '../lua/build/cart-wgpu/carts/crawler_auto.wasc')));
const OUT = join(dirname(CART), '../../../out/jit');
const AT = arg('--at', '300,900,1800').split(',').map(Number);
const BACKENDS = process.argv.includes('--gl') ? ['gl'] : process.argv.includes('--webgpu') ? ['webgpu'] : ['gl', 'webgpu'];
const KEYS = ['game.hash', 'game.ticks', 'game.enemies', 'game.kills'];
mkdirSync(OUT, { recursive: true });
let fail = 0;
const check = (name, ok, detail) => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}: ${detail}`); if (!ok) fail++; };
const md5 = (f) => createHash('md5').update(readFileSync(f)).digest('hex');

async function run(gpu, tag, jit, extra = 0) {
  // the switch rides on the load (answered in frame 1, before the first tick): both runs send a request there
  const r = await Romdev.load({ cart: CART, gpu, label: `crawler-jit-${tag}`, firstCommand: jit ? 'lua_jit on' : 'lua_jit off' });
  try {
    const before = +(await r.fields())['lua.jit_compiled'];
    const states = [];
    for (const f of AT) {
      await r.stepTo(f + extra);
      const all = await r.fields();
      states.push({ f, key: KEYS.map((k) => all[k]).join(' '), compiled: +all['lua.jit_compiled'], failed: +all['lua.jit_failed'], errors: +all['lua.errors'] });
    }
    const shot = md5(await r.shot(join(OUT, `${gpu}-${tag}.png`)));
    return { before, states, shot };
  } finally { await r.close(); }
}

for (const gpu of BACKENDS) {
  const on = await run(gpu, 'on', true), off = await run(gpu, 'off', false), later = await run(gpu, 'later', true, 1);
  const last = (x) => x.states[x.states.length - 1];
  check(`${gpu} the JIT compiled the game's hot code`, last(on).compiled > 0 && last(on).failed === 0, `${last(on).compiled} functions compiled, ${last(on).failed} failed`);
  check(`${gpu} with the JIT off nothing more was compiled`, last(off).compiled === off.before, `${off.before} at the switch, ${last(off).compiled} at frame ${last(off).f}`);
  check(`${gpu} no Lua error`, [on, off].every((x) => x.states.every((s) => !s.errors)), 'lua.errors 0 in both runs');
  for (let i = 0; i < AT.length; i++)
    check(`${gpu} frame ${AT[i]}: the same ${KEYS.join(', ')}`, on.states[i].key === off.states[i].key, `on ${on.states[i].key} | off ${off.states[i].key}`);
  check(`${gpu} frame ${AT[AT.length - 1]}: the same picture`, on.shot === off.shot, `${on.shot} | ${off.shot}`);
  check(`${gpu} control: one frame further on differs`, later.states.some((s, i) => s.key !== on.states[i].key) && later.shot !== on.shot, `${last(later).key} | ${later.shot}`);
}
console.log(fail ? `${fail} FAILED` : 'all ok');
process.exit(fail ? 1 : 0);
