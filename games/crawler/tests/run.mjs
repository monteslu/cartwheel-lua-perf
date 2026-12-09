// Crawler's checks, each with its control. One set for both builds of the game: the C game (../c) and its Lua port
// (../lua). The checks in home/ are the game's own, copied from its home repository (home/SOURCE). Prints a line a
// result; exit 1 when any failed.
//
//   node games/crawler/tests/run.mjs [check ...] [--build lua|c] [--gpu gl|webgpu] [--tree build]
// No GPU: prompts (no button is named in the game's text).
// Through romdev (ROMDEV_URL), the cart on GL and on WebGPU:
//   newcomer  a player who knows nothing finds the way down floor 1 by what the screen shows (the arrow, the EXIT
//             label); control: with the guide off the same player stays on floor 1
//   idle      a second seat nobody plays is left behind and carried along, and holds nobody back; control: the old rule
//   banner    the floor's banner never covers a hero; control: the banner at the screen's middle
//   text      the smallest text on every screen against the engine's floor; control: the screens at half size
//   feel      no strobe (the bots' game and the crowded floor, each against an 8 Hz strobe that must fail), and the
//             camera never jumps (the game's own count of camera jerks stays 0 through 1,200 frames of play)
//   clean     nothing drawn without a program, and for the Lua build no Lua error (1,200 frames of the bots' game
//             and 600 of the crowded floor)
//   grounding the floors' data (../tools/check-levels.mjs, the home repository's level check, no GPU: every prop's
//             lowest point on the floor, every torch on a wall, nothing in a wall; its broken floors are its controls),
//             and for the Lua build, placement.mjs: one floor of each tileset drawn as the C cart draws it; control:
//             the Lua cart with its walls hidden
//   contrast  every text ink of the HUD at 4.5 to 1 against what is behind it (contrast.mjs); control: the panels
//             lightened halfway to white
//   jit       (Lua build) the JIT on against off: the same game and picture (jit.mjs); control: one frame further on
import { spawnSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, readdirSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url)), GAME = resolve(HERE, '..'), REPO = resolve(GAME, '../..');
const argv = process.argv.slice(2);
const opt = (n, d) => (argv.includes('--' + n) ? argv[argv.indexOf('--' + n) + 1] : d);
const build = opt('build', 'lua');
if (!['lua', 'c'].includes(build)) { console.error('--build lua|c'); process.exit(2); }
const ROOT = join(GAME, build), TREE = opt('tree', 'build');
const names = argv.filter((a, i) => !a.startsWith('--') && !['--build', '--gpu', '--tree'].includes(argv[i - 1]));
const gpus = argv.includes('--gpu') ? [opt('gpu')] : ['gl', 'webgpu'];
const gpuFlags = gpus.length === 1 ? ['--' + gpus[0]] : [];
const env = { ...process.env, CW_PROJECT_ROOT: ROOT };
const SDK = join(REPO, 'deps/cartwheel-sdk/linux-x64');
const cart = (app) => join(ROOT, TREE, 'cart-wgpu/carts', app + '.wasc');
const node = (args, e = env) => spawnSync('node', args, { cwd: ROOT, stdio: 'inherit', env: e }).status;
const quiet = (args, e = env) => spawnSync('node', args, { cwd: ROOT, encoding: 'utf8', env: e, maxBuffer: 1 << 26 });
const { Romdev } = await import(join(REPO, 'tools/lib/romdev.mjs'));

const CHECKS = {
  // the SDK's prompt check reads the string literals of C files: the Lua files are handed to it under a .c name (a
  // Lua string in double quotes reads the same)
  prompts() {
    const tool = join(SDK, 'tools/check-prompts.mjs'), dir = join(ROOT, 'out/prompts');
    mkdirSync(dir, { recursive: true });
    let files;
    if (build === 'c') files = [join(ROOT, 'src')];
    else files = readdirSync(ROOT).filter((f) => f.endsWith('.lua')).map((f) => { const to = join(dir, f + '.c'); copyFileSync(join(ROOT, f), to); return to; });
    const run = node([tool, ...files]);
    const ctl = join(dir, 'control.c');
    copyFileSync(join(HERE, 'fixtures/prompt-control.c'), ctl);
    if (quiet([tool, ctl]).status === 0) { console.log('FAIL prompts control: a file that names a button passed the check'); return 1; }
    console.log('ok   prompts control: a file that names a button fails the check, as it must');
    return run;
  },
  newcomer: () => node([join(HERE, 'home/crawler-find-the-way.mjs'), '--cart', cart('crawler'), ...gpuFlags]),
  idle: () => node([join(HERE, 'home/crawler-left-behind.mjs'), '--cart', cart('crawler'), ...gpuFlags]),
  banner: () => node([join(HERE, 'home/crawler-banner.mjs'), '--cart', cart('crawler_auto'), ...gpuFlags]),
  text() {
    const tool = join(SDK, 'tools/check-text.mjs');
    let bad = 0;
    for (const gpu of gpus) bad += node([tool, 'tests/crawler-text.json', '--gpu', gpu]) ? 1 : 0;
    const c = quiet([tool, 'tests/crawler-text.json', '--gpu', 'gl', '--scales', '0.5']);
    if (c.status === 0) { console.log('FAIL text control: the screens at half text size passed: the check cannot see small text'); bad++; }
    else console.log('ok   text control: the screens at half text size fail, as they must');
    return bad ? 1 : 0;
  },
  async feel() {
    const tool = join(SDK, 'tools/flash-check.mjs');
    let bad = 0;
    for (const gpu of gpus) {
      bad += node([tool, '--app', 'crawler_auto', '--frames', '1200', '--host', 'romdev', '--gpu', gpu, '--cart', cart('crawler_auto'), '--label', `crawler, the bots' game (${build}, ${gpu})`]) ? 1 : 0;
      bad += node([tool, '--app', 'crawler_bench', '--frames', '600', '--host', 'romdev', '--gpu', gpu, '--cart', cart('crawler_bench'), '--label', `crawler, the crowded floor (${build}, ${gpu})`]) ? 1 : 0;
      const r = await Romdev.load({ cart: cart('crawler_auto'), gpu, label: 'crawler-feel' });
      try {
        await r.step(1199);
        const f = await r.fields();
        if (f['view.cam_jerks'] === 0 && f['game.ticks'] > 1000) console.log(`ok   the camera never jumped in ${f['game.ticks']} ticks of the bots' game (${gpu})`);
        else { console.log(`FAIL camera (${gpu}): view.cam_jerks ${f['view.cam_jerks']} after ${f['game.ticks']} ticks`); bad++; }
      } finally { await r.close(); }
    }
    return bad ? 1 : 0;
  },
  grounding() {
    let bad = node([join(GAME, 'tools/check-levels.mjs')]) ? 1 : 0;
    if (build === 'lua') bad += node([join(HERE, 'placement.mjs'), '--c', join(GAME, 'c', TREE, 'cart-wgpu/carts/crawler_auto.wasc'), '--lua', cart('crawler_auto'), ...gpuFlags]) ? 1 : 0;
    return bad ? 1 : 0;
  },
  contrast: () => node([join(HERE, 'contrast.mjs'), '--cart', cart('crawler'), ...gpuFlags]),
  jit: () => (build === 'lua' ? node([join(HERE, 'jit.mjs'), '--cart', cart('crawler_auto'), ...gpuFlags]) : 0),
  async clean() {
    let bad = 0;
    for (const gpu of gpus) {
      for (const [app, frames] of [['crawler_auto', 1200], ['crawler_bench', 600]]) {
        const r = await Romdev.load({ cart: cart(app), gpu, label: 'crawler-clean' });
        try {
          await r.step(frames - 1);
          const f = await r.fields();
          const missing = f['cw.three.missing_states'], n = Array.isArray(missing) ? missing.length : missing ? String(missing).split(/\s+/).filter(Boolean).length : 0;
          const errors = build === 'lua' ? f['lua.errors'] : 0;
          if (!n && !errors) console.log(`ok   ${app} (${gpu}): every draw has a program${build === 'lua' ? `, no Lua error, ${f['lua.programs_built'] ?? 0} program(s) built at run time` : ''} in ${frames} frames`);
          else { console.log(`FAIL ${app} (${gpu}): ${n} state(s) without a program (${String(missing).slice(0, 300)}), Lua errors ${errors} ${f['lua.error'] || ''}`); bad++; }
        } finally { await r.close(); }
      }
    }
    return bad ? 1 : 0;
  },
};

const unknown = names.filter((n) => !CHECKS[n]);
if (unknown.length) { console.error(`unknown check(s): ${unknown.join(', ')} (checks: ${Object.keys(CHECKS).join(', ')})`); process.exit(2); }
const picked = names.length ? names : Object.keys(CHECKS);
if (picked.some((n) => n !== 'prompts') && !existsSync(cart('crawler'))) { console.error(`no cart at ${cart('crawler')}: ./build.sh`); process.exit(2); }
const failed = [];
for (const name of Object.keys(CHECKS)) {
  if (!picked.includes(name)) continue;
  console.log(`== ${name} (${build})`);
  if ((await CHECKS[name]()) !== 0) failed.push(name);
}
console.log(failed.length ? `FAILED (${build}): ${failed.join(', ')}` : `all checks ok (${build})`);
process.exit(failed.length ? 1 : 0);
