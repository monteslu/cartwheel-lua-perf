// One timing measurement of a cart on romdev (frame op timing, every frame's values): the cart's CPU time and
// the GPU time a frame, and the time inside the game's own hooks (fixed_update and render) as the cart counts
// it: the Lua player's host.lua.us_frame, or the timed C build's host.game.us_frame (examples/lanterntrail-c-timed).
// Engine calls made from the hooks count on both sides, so Lua minus C is what Lua adds. Prints one JSON line;
// `ms` is the metric named by --metric: cpu (the default: the cart's CPU time a frame, median), cpu95, gpu, frame (CPU then
// GPU back to back, median), frame95, hooks, fixed (the tick hook alone); `metrics` has them all.
//
//   node tools/measure.mjs --cart <.wasc> [--lang lua|c|none] [--gpu webgpu|gl] [--preset high] [--frames 900]
//        [--window 600] [--metric <name>] [--commands 'a;b'] [--fields a,b] [--log <file.jsonl>] [--label <text>] [--diag]
// --diag adds `diag` to the line: what else the machine did during the run (its busy CPUs from /proc/stat, the load
// average, the processes that used the most CPU time and the CPUs they may run on and last ran on, the CPU clocks
// sampled once a second) and the cart's CPU time in six slices of the window, so a slow run can be told from a
// slow cart.
// --with-load <cart.wasc> runs a second cart on the same server for the whole measurement (another session, stepped
// without pause), and --spin <n> keeps n threads of this process busy: what a neighbour on the machine does to the
// numbers, on purpose.
// A Lua cart's line also has the collector's time: gcUs (each step), and metrics gc (median step, ms), gcmax (the
// longest step, ms) and gcframe (collector time per frame, ms).
import { resolve } from 'node:path';
const argv = process.argv.slice(2);
const opt = (k, d) => (argv.includes('--' + k) ? argv[argv.indexOf('--' + k) + 1] : d);
const cart = resolve(opt('cart')), gpu = opt('gpu', 'webgpu'), preset = opt('preset', 'high'), lang = opt('lang', 'lua');
const frames = +opt('frames', 900), window = +opt('window', 600), metric = opt('metric', 'cpu');
const extra = (opt('commands', '') || '').split(';').map((s) => s.trim()).filter(Boolean);
const URL_BASE = process.env.ROMDEV_URL || (process.env.ROMDEV_PORT ? `http://127.0.0.1:${process.env.ROMDEV_PORT}` : 'http://127.0.0.1:7331');
const session = `cel-measure-${process.pid}-${Date.now().toString(36)}`;
async function post(tool, args) {
  const res = await fetch(`${URL_BASE}/tool/${tool}`, { method: 'POST', headers: { 'Content-Type': 'application/json', 'x-romdev-session': session }, body: JSON.stringify(args) });
  const text = await res.text();
  let body;
  try { body = JSON.parse(text); } catch { body = text; }
  if (!res.ok || body?.isError || typeof body?.error === 'string') throw new Error(`romdev ${tool}: ${typeof body === 'string' ? body : JSON.stringify(body).slice(0, 1500)}`);
  return body;
}
const FRAME = lang === 'lua' ? 'host.lua.us_frame' : 'host.game.us_frame';
const FIELDS = lang === 'none' ? [] : lang === 'lua'
  ? [FRAME, 'host.lua.us_fixed', 'host.lua.us_update', 'host.lua.us_render', 'host.lua.gc_us_last', 'host.lua.gc_us_max', 'host.lua.gc_us_total', 'lua.gc_steps', 'lua.alloc_frames', 'lua.heap_kb', 'lua.jit_compiled', 'lua.jit_specialized', 'lua.jit_on', 'lua.errors', 'game.hash', 'game.ticks']
  : [FRAME, 'host.game.us_fixed', 'host.game.us_render', 'game.hash', 'game.ticks'];
// --fields a,b: more debug fields to read with every frame (a game's own state hash, a C build's host.game.us_update)
for (const f of (opt('fields', '') || '').split(',').filter(Boolean)) if (lang !== 'none' && !FIELDS.includes(f)) FIELDS.push(f);
const commands = ['test_run', ...(preset === 'none' ? [] : [`quality ${preset}`]), 'pipeline', ...extra];
const q = (a, p) => { const s = [...a].sort((x, y) => x - y); return s.length ? s[Math.min(s.length - 1, Math.floor(p * s.length))] : null; };
const stat = (a) => (a && a.length ? { mean: +(a.reduce((x, y) => x + y, 0) / a.length).toFixed(4), p50: +q(a, 0.5).toFixed(4), p95: +q(a, 0.95).toFixed(4), max: +Math.max(...a).toFixed(4) } : null);
// ---- --diag: the machine around the run ----
const fsd = await import('node:fs');
const rd = (f) => { try { return fsd.readFileSync(f, 'utf8'); } catch { return ''; } };
const cpuStat = () => Object.fromEntries(rd('/proc/stat').split('\n').filter((l) => /^cpu\d/.test(l)).map((l) => { const p = l.split(/\s+/); const n = p.slice(1, 9).map(Number); return [p[0], { idle: n[3] + n[4], all: n.reduce((a, b) => a + b, 0) }]; }));
const procs = () => { const o = {}; let ids = []; try { ids = fsd.readdirSync('/proc').filter((d) => /^\d+$/.test(d)); } catch {} for (const id of ids) { const t = rd(`/proc/${id}/stat`); const i = t.lastIndexOf(')'); if (i < 0) continue; const p = t.slice(i + 2).split(' '); o[id] = { comm: t.slice(t.indexOf('(') + 1, i), ticks: +p[11] + +p[12], cpu: +p[36], threads: +p[17] }; } return o; };
const mhz = () => { const o = []; for (let c = 0; c < 64; c++) { const v = rd(`/sys/devices/system/cpu/cpu${c}/cpufreq/scaling_cur_freq`); if (!v) break; o.push(Math.round(+v / 1000)); } return o; };
function diagStart() {
  const d = { t: Date.now(), stat: cpuStat(), procs: procs(), mhz: [], load0: rd('/proc/loadavg').trim() };
  d.timer = setInterval(() => d.mhz.push(mhz()), 1000);
  return d;
}
function diagEnd(d, cpuSeries) {
  clearInterval(d.timer);
  const s1 = cpuStat(), p1 = procs(), secs = (Date.now() - d.t) / 1000;
  const busy = Object.fromEntries(Object.entries(s1).map(([c, v]) => { const a = d.stat[c]; return [c.slice(3), a && v.all > a.all ? +(1 - (v.idle - a.idle) / (v.all - a.all)).toFixed(2) : null]; }));
  const top = Object.entries(p1).map(([id, v]) => ({ pid: +id, comm: v.comm, cpuS: +((v.ticks - (d.procs[id]?.ticks || 0)) / 100).toFixed(2), lastCpu: v.cpu, threads: v.threads, isNew: !d.procs[id],
    allowed: (/Cpus_allowed_list:\s*(\S+)/.exec(rd(`/proc/${id}/status`)) || [])[1] })).filter((p) => p.cpuS > 0.2).sort((a, b) => b.cpuS - a.cpuS).slice(0, 8);
  const cols = d.mhz.length ? d.mhz[0].map((_, c) => d.mhz.map((r) => r[c]).sort((a, b) => a - b)) : [];
  const slices = [];
  if (cpuSeries && cpuSeries.length >= 12) { const n = Math.floor(cpuSeries.length / 6); for (let i = 0; i < 6; i++) slices.push(+q(cpuSeries.slice(i * n, (i + 1) * n), 0.5).toFixed(3)); }
  return { secs: +secs.toFixed(1), load: [d.load0, rd('/proc/loadavg').trim()], busyCpus: +Object.values(busy).reduce((a, b) => a + (b || 0), 0).toFixed(2), busy, top,
    mhzMedian: cols.map((c) => c[Math.floor(c.length / 2)]), mhzMin: cols.map((c) => c[0]), cpuSlices: slices };
}
// ---- a neighbour on purpose ----
let stopLoad = async () => {};
if (opt('with-load')) {
  const other = session + '-load';
  const lpost = (tool, args) => fetch(`${URL_BASE}/tool/${tool}`, { method: 'POST', headers: { 'Content-Type': 'application/json', 'x-romdev-session': other }, body: JSON.stringify(args) }).then((r) => r.json());
  await lpost('loadMedia', { platform: 'wasmcart', path: resolve(opt('with-load')), deterministicSeed: 1, wgpu: gpu === 'webgpu' });
  await lpost('wasm', { op: 'command', text: 'test_run' });
  if (preset !== 'none') await lpost('wasm', { op: 'command', text: `quality ${preset}` });
  let on = true, stepped = 0;
  const loop = (async () => { while (on) { await lpost('frame', { op: 'step', frames: 300 }); stepped += 300; } })();
  stopLoad = async () => { on = false; await loop; await lpost('host', { op: 'shutdown' }).catch(() => {}); return stepped; };
}
const spinners = [];
if (+opt('spin', 0) > 0) {
  const { Worker } = await import('node:worker_threads');
  for (let i = 0; i < +opt('spin'); i++) spinners.push(new Worker('let x = 0; for (;;) x = Math.sqrt(x + 1);', { eval: true }));
}
let out;
for (let attempt = 0; attempt < 4; attempt++) {
  const dg = argv.includes('--diag') ? diagStart() : null;
  const loaded = await post('loadMedia', { platform: 'wasmcart', path: cart, deterministicSeed: 1, deterministicStepMs: 1000 / 60,
    ...(process.env.CW_GPU_POWER ? { gpuPower: process.env.CW_GPU_POWER } : {}), wgpu: gpu === 'webgpu', ...(gpu === 'webgpu' ? { gpuTiming: true } : {}) });
  try {
    if (loaded.gpu !== gpu) throw new Error(`romdev ran the cart on ${loaded.gpu}, not ${gpu}`);
    const t = await post('frame', { op: 'timing', frames: window, warmup: frames - window - 1 - commands.length, window, commands, series: true,
      ...(FIELDS.length ? { debugFields: FIELDS } : {}) });
    const s = t.series || {};
    const col = (name) => (Array.isArray(s[name]) ? s[name] : Array.isArray(s) ? s.map((f) => f[name] ?? f.fields?.[name]).filter((v) => typeof v === 'number') : s.fields?.[name] || s.debugFields?.[name] || null);
    out = { cart: opt('cart'), gpu, seen: gpu === 'webgpu' ? loaded.gpuAdapter?.device || loaded.gpuAdapter?.description : loaded.glRenderer,
      cpu: stat(col('cpuMs')) || t.cpuMs, gpuMs: stat(col('gpuMs')) || t.gpuMs, wall: stat(col('wallMs')) || t.wallMs,
      noisy: !!(t.contention && t.contention.noisy) };
    if (FIELDS.length) {
      out.hooksUs = stat(col(FRAME));
      out.fixedUs = stat(col(FRAME.replace('us_frame', 'us_fixed')));
      out.renderUs = stat(col(FRAME.replace('us_frame', 'us_render')));
      out.updateUs = stat(col(FRAME.replace('us_frame', 'us_update')));
      if (lang === 'lua') {
        out.gcUs = stat((col('host.lua.gc_us_last') || []).filter((v, i, a) => i === 0 || v !== a[i - 1]));
        const tot = col('host.lua.gc_us_total') || [];
        out.gcFrameUs = tot.length > 1 ? +((tot[tot.length - 1] - tot[0]) / (tot.length - 1)).toFixed(3) : null;
      }
      out.fields = Object.fromEntries(Object.entries(t.fields || {}).filter(([k]) => k !== FRAME).map(([k, v]) => [k, v.last]));
    }
    if (dg) out.diag = diagEnd(dg, col('cpuMs'));
    if (!out.noisy) break;
    console.error(`measure: noisy (${(t.contention.reasons || []).join('; ')}), again`);
    await new Promise((r) => setTimeout(r, 3000));
  } finally {
    if (dg) clearInterval(dg.timer);
    await post('host', { op: 'shutdown' }).catch(() => {});
  }
}
const loadFrames = await stopLoad();
for (const w of spinners) await w.terminate();
if (opt('with-load')) out.loadFrames = loadFrames;
const M = { gc: out.gcUs && out.gcUs.p50 / 1000, gcmax: out.gcUs && out.gcUs.max / 1000, gcframe: out.gcFrameUs != null ? out.gcFrameUs / 1000 : undefined, gpu: out.gpuMs?.p50, hooks: out.hooksUs && out.hooksUs.p50 / 1000, fixed: out.fixedUs && out.fixedUs.p50 / 1000, fixed95: out.fixedUs && out.fixedUs.p95 / 1000, update: out.updateUs && out.updateUs.p50 / 1000, hooks95: out.hooksUs && out.hooksUs.p95 / 1000, frame: out.wall?.p50, frame95: out.wall?.p95, cpu95: out.cpu?.p95, cpu: out.cpu?.p50 };
out.ms = M[metric];
out.metrics = Object.fromEntries(Object.entries(M).map(([k, v]) => [k, v == null ? null : +v.toFixed(4)]));
if (opt('log')) { // (the log's directory may not exist yet: a job's tree comes without out/)
  const { appendFileSync, mkdirSync } = await import('node:fs'), { dirname } = await import('node:path');
  mkdirSync(dirname(resolve(opt('log'))), { recursive: true });
  appendFileSync(resolve(opt('log')), JSON.stringify({ label: opt('label', lang), ...out }) + '\n');
}
console.log(JSON.stringify(out));
