// Crawler's HUD text against what is behind it, measured from the pictures: 4.5 to 1 or better (WCAG 2.x contrast,
// the relative luminance of the ink over that of the background, each plus 0.05). The method is Pirates' (its
// tests/contrast.mjs in cartwheel-engine-lua): each screen is run twice to the same frame on one cart, with the HUD and
// without it (the game's own CRAWLER_NO_HUD switch of its self-playing builds, sent with the load), so the two pictures
// differ only where the HUD draws (and the team rings the switch also hides). Among those pixels, glyph cores in one of
// the game's text inks (INKS: every colour main.c's HUD draws text in, at full alpha) are each compared with the
// brightest background pixel within 8 pixels (a HUD pixel no brighter than a quarter of the way from the darkest HUD
// pixel round it to the ink, and not within 2 pixels of a brighter one). The lowest ratio of each ink on each screen
// is printed, and every one must be at least --min (4.5).
// The menus (title, settings, the seat picker, pause) are the engine's shell, drawn by the same engine code in both
// builds, and not switched off by CRAWLER_NO_HUD: they are not measured here (check-text covers their size).
// Control, which must fail: the same pictures with every HUD pixel that is not ink lightened halfway to white.
//   node tests/contrast.mjs --cart <crawler.wasc> [--gl] [--webgpu] [--min 4.5]
import { mkdirSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url)), REPO = resolve(HERE, '../../..');
const { Romdev } = await import(join(REPO, 'tools/lib/romdev.mjs'));
const { readImage } = await import(pathToFileURL(join(REPO, 'deps/cartwheel-sdk/linux-x64/tools/lib/png.mjs')));
const arg = (n, d) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : d; };
const CART = resolve(arg('--cart', join(HERE, '../lua/build/cart-wgpu/carts/crawler.wasc')));
const CARTS = dirname(CART), OUT = join(CARTS, '../../../out/contrast');
const MIN = +arg('--min', '4.5');
const BACKENDS = process.argv.includes('--gl') ? ['gl'] : process.argv.includes('--webgpu') ? ['webgpu'] : ['gl', 'webgpu'];
mkdirSync(OUT, { recursive: true });
let fail = 0;
const check = (name, ok, detail) => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}: ${detail}`); if (!ok) fail++; };

// the inks of main.c's text (rgba() is a screen colour), at full alpha; the players' colours are view.c's PCOL
const PCOL = [[0.25, 0.65, 1.0], [1.0, 0.55, 0.12], [0.4, 0.95, 0.35], [0.95, 0.3, 0.8]];
const hex = (r, g, b) => (Math.round(r * 255) << 16) | (Math.round(g * 255) << 8) | Math.round(b * 255);
const INKS = {
  white: hex(1, 1, 1), grey: hex(0.85, 0.85, 0.85), cream: hex(1, 0.9, 0.6), gold: hex(1, 0.85, 0.45), amber: hex(1, 0.85, 0.35), sun: hex(1, 0.82, 0.3),
  red: hex(1, 0.25, 0.2), salmon: hex(1, 0.7, 0.6), lemon: hex(1, 0.9, 0.5), ivory: hex(1, 0.95, 0.85), sand: hex(1, 0.92, 0.75), straw: hex(1, 0.92, 0.6),
  orange: hex(1, 0.8, 0.25), honey: hex(1, 0.88, 0.45), butter: hex(1, 0.85, 0.4), yellow: hex(1, 0.85, 0.3), ochre: hex(1, 0.82, 0.35), tan: hex(1, 0.75, 0.4),
  scarlet: hex(1, 0.3, 0.25), sky: hex(0.7, 0.85, 1), steel: hex(0.75, 0.8, 0.9), mint: hex(0.5, 1, 0.5), azure: hex(0.55, 0.8, 1), green: hex(0.45, 0.9, 0.45), blue: hex(0.35, 0.6, 1),
};
PCOL.forEach((c, i) => {
  INKS[`p${i + 1}`] = hex(...c);
  INKS[`p${i + 1}light`] = hex(...c.map((v) => 0.6 + 0.4 * v));
  INKS[`p${i + 1}call`] = hex(...c.map((v) => 0.75 + 0.25 * v));
});
// the screens: the self-playing builds (their HUD switch), the env sent with the load, the frames run
const SCREENS = [
  { name: 'bots-2', app: 'crawler_auto', env: 'CRAWLER_CHARM=1', frames: 400 },
  { name: 'bots-panels', app: 'crawler_auto', env: 'CRAWLER_CHARM=2 CRAWLER_HUD_SHOW=1', frames: 300 },
  { name: 'bots-late', app: 'crawler_auto', env: '', frames: 1800 },
  { name: 'crowd-4', app: 'crawler_bench', env: '', frames: 300 },
];

async function picture(gpu, sc, hud) {
  const env = [sc.env, hud ? '' : 'CRAWLER_NO_HUD=1'].filter(Boolean).join(' ');
  const r = await Romdev.load({ cart: join(CARTS, `${sc.app}.wasc`), gpu, label: 'crawler-contrast', firstCommand: env ? `env ${env}` : 'env CRAWLER_CONTRAST=1' });
  try {
    await r.stepTo(sc.frames);
    return readImage(await r.shot(join(OUT, `${gpu}-${sc.name}-${hud ? 'hud' : 'scene'}.png`)));
  } finally { await r.close(); }
}

const lin = (c) => { c /= 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; };
const LUM = new Float64Array(256).map((_, i) => lin(i));
const lum = (d, i) => 0.2126 * LUM[d[i]] + 0.7152 * LUM[d[i + 1]] + 0.0722 * LUM[d[i + 2]];
function measure(a, b, lighten) {
  const w = a.w, h = a.h, A = a.rgba, B = b.rgba;
  const hud = new Uint8Array(w * h), L = new Float32Array(w * h), ink = new Int8Array(w * h).fill(-1);
  const inks = Object.entries(INKS).map(([name, v]) => ({ name, r: v >> 16, g: (v >> 8) & 255, b: v & 255, n: 0, min: Infinity, at: null }));
  for (let p = 0, i = 0; p < w * h; p++, i += 4) {
    if (Math.abs(A[i] - B[i]) + Math.abs(A[i + 1] - B[i + 1]) + Math.abs(A[i + 2] - B[i + 2]) > 6) hud[p] = 1;
    for (let k = 0; k < inks.length; k++) {
      const c = inks[k];
      if (Math.abs(A[i] - c.r) <= 5 && Math.abs(A[i + 1] - c.g) <= 5 && Math.abs(A[i + 2] - c.b) <= 5) { ink[p] = k; break; }
    }
    L[p] = lum(A, i);
    if (lighten && hud[p] && ink[p] < 0) L[p] = (L[p] + 1) / 2;
  }
  const R = 8;
  for (let y = R + 2; y < h - R - 2; y++) for (let x = R + 2; x < w - R - 2; x++) {
    const p = y * w + x, k = ink[p];
    if (k < 0 || !hud[p]) continue;
    if (ink[p - 1] !== k || ink[p + 1] !== k || ink[p - w] !== k || ink[p + w] !== k) continue;
    let lo = Infinity;
    for (let dy = -R; dy <= R; dy++) for (let dx = -R; dx <= R; dx++) { const q = p + dy * w + dx; if (hud[q] && L[q] < lo) lo = L[q]; }
    const T = lo + 0.25 * (L[p] - lo);
    let bg = -1;
    for (let dy = -R; dy <= R; dy++) for (let dx = -R; dx <= R; dx++) {
      const q = p + dy * w + dx;
      if (!hud[q] || L[q] > T || L[q] <= bg) continue;
      let clear = true;
      for (let ey = -2; ey <= 2 && clear; ey++) for (let ex = -2; ex <= 2; ex++) if (L[q + ey * w + ex] > T) { clear = false; break; }
      if (clear) bg = L[q];
    }
    if (bg < 0) continue;
    const ratio = (L[p] + 0.05) / (bg + 0.05), c = inks[k];
    c.n++;
    if (ratio < c.min) { c.min = ratio; c.at = [x, y]; }
  }
  return inks.filter((c) => c.n >= 12);
}

for (const gpu of BACKENDS) {
  const seen = new Set();
  let lowest = Infinity, controlLowest = Infinity;
  for (const sc of SCREENS) {
    const a = await picture(gpu, sc, true), b = await picture(gpu, sc, false);
    const inks = measure(a, b, false), low = inks.reduce((m, c) => Math.min(m, c.min), Infinity);
    for (const c of inks) seen.add(c.name);
    lowest = Math.min(lowest, low);
    controlLowest = Math.min(controlLowest, measure(a, b, true).reduce((m, c) => Math.min(m, c.min), Infinity));
    check(`${gpu} ${sc.name}: every text ink at least ${MIN} to 1 against what is behind it`, inks.length > 0 && low >= MIN,
      inks.map((c) => `${c.name} ${c.min.toFixed(2)}${c.min < MIN ? ` at ${c.at.join(',')}` : ''} (${c.n} px)`).join(', ') || 'no text ink found');
  }
  check(`${gpu} the check saw the game's inks`, seen.size >= 3, `${seen.size}: ${[...seen].join(' ')}; lowest contrast anywhere ${lowest.toFixed(2)}`);
  check(`${gpu} control: the same screens with the HUD's background lightened halfway to white fail`, controlLowest < MIN, `lowest ${controlLowest.toFixed(2)}`);
}
console.log(fail ? `${fail} FAILED` : 'all ok');
process.exit(fail ? 1 : 0);
