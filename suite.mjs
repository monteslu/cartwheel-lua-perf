#!/usr/bin/env node
// The suite: every game here exists twice, in C (as its home repository has it) and in Lua (a source port on the
// Lua player), and this times each pair and checks that the two are the same game.
//
//   node suite.mjs list                      the games and what each pair compares
//   node suite.mjs run [game ...]            everything: identity, then the timing on GL and on WebGPU, then the table
//   node suite.mjs identity [game ...]       the Lua cart's state against the C cart's, frame for frame, with a control
//                                            that must fail (dev carts: ./build.sh)
//   node suite.mjs gates [game ...]          each game's own checks, for both builds (games/<game>/tests/run.mjs)
//   node suite.mjs time [game ...]           paired A/B timing, C = A and Lua = B (release carts: RELEASE=1 ./build.sh)
//   node suite.mjs table                     results/<player>.md from the timing logs (out/timing/<player>/)
// Options: --gpu gl|webgpu (default both), --rounds 6, --scene <name> (one of a game's timed scenes), --tree <dir>
// (the carts' build tree: build for identity and gates, build-rel for time), --aa (time: the C cart against itself,
// the harness's own control: it must resolve no difference).
//
// Where it runs. Carts run on a romdev server (ROMDEV_URL, default http://127.0.0.1:7331). identity and gates run
// wherever one is reachable. time needs the two builds measured in turn on one quiet GPU: PERF_AB names a paired
// A/B runner that takes
//     <runner> ab --rounds N <job name> --a '<command>' --b '<command>'
// runs the two commands in alternating rounds on one GPU held for the whole job, in this directory, and brings back
// what they wrote under out/. Without PERF_AB the rounds run here, alternating, against ROMDEV_URL (no GPU is held:
// fine for a look, not for a table). PERF_RUN names a job runner (`<runner> run <job name> <command...>`) for
// identity and gates in the same way.
//
// What a timing line holds (tools/measure.mjs): the frame (cart CPU then GPU, back to back) at p50 and p95, the cart's
// CPU time, the GPU time, the time inside the game's own hooks as the cart counts it (the tick, the render hook), and
// for Lua the collector's steps; and the machine's CPU clock during the round. A round where either side's clock
// fell under CLOCK_FLOOR of the rounds' 90th percentile clock is left out and run again (up to two more jobs).
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const VALUED = ['--gpu', '--rounds', '--scene', '--tree', '--player'];
const opt = (n, d) => (argv.includes(n) ? argv[argv.indexOf(n) + 1] : d);
const cmd = argv[0];
const names = argv.slice(1).filter((a, i, all) => !a.startsWith('--') && !VALUED.includes(all[i - 1]));
const gpus = argv.includes('--gpu') ? [opt('--gpu')] : ['gl', 'webgpu'];
const CLOCK_FLOOR = 0.85;
const MATCH = 0.15;
const sh = (a) => `'${String(a).replace(/'/g, `'\\''`)}'`;

/** every game: games/<name>/game.json */
function games() {
  const out = [];
  for (const d of readdirSync(join(ROOT, 'games')).sort()) {
    const f = join(ROOT, 'games', d, 'game.json');
    if (existsSync(f)) out.push({ dir: join(ROOT, 'games', d), ...JSON.parse(readFileSync(f, 'utf8')) });
  }
  return out;
}
function picked() {
  const all = games();
  const unknown = names.filter((n) => !all.some((g) => g.name === n));
  if (unknown.length) { console.error(`no such game: ${unknown.join(', ')} (games: ${all.map((g) => g.name).join(', ')})`); process.exit(2); }
  const want = names.length ? all.filter((g) => names.includes(g.name)) : all;
  // a pair whose Lua port is not finished (game.json `port`) is listed but never checked or timed
  for (const g of want) if (g.port) console.log(`== ${g.name}: skipped, its Lua port is ${g.port.split(":")[0]} (game.json port)`);
  return want.filter((g) => !g.port);
}
/** the Lua player the carts were packed onto: the release scripts/deps.lock pins, or CEL_CHECKOUT's commit */
function playerId() {
  if (opt('--player')) return opt('--player');
  const r = spawnSync('bash', ['-c', `. ${sh(join(ROOT, 'scripts/lib.sh'))}; cel_id`], { encoding: 'utf8' });
  return r.stdout.trim() || 'unknown';
}
const slug = (s) => s.replace(/[^A-Za-z0-9_.-]+/g, '-');
const cart = (g, side, app, tree) => join(g.dir, side, tree, 'cart-wgpu/carts', `${app}.wasc`);
const need = (f) => { if (!existsSync(f)) { console.error(`no cart ${relative(ROOT, f)}: ./build.sh (RELEASE=1 for the timed carts)`); process.exit(2); } return f; };
const node = (args, env = {}) => spawnSync('node', args, { cwd: ROOT, stdio: 'inherit', env: { ...process.env, ...env } }).status;

// ---- identity ----
function identity() {
  const tree = opt('--tree', 'build');
  let bad = 0;
  for (const g of picked()) {
    for (const c of g.identity || []) {
      for (const gpu of gpus) {
        console.log(`== identity ${g.name} ${c.name} (${gpu})`);
        const args = [join(ROOT, 'tools/identity.mjs'), need(cart(g, 'c', c.c, tree)), need(cart(g, 'lua', c.lua, tree)), '--keys', c.keys.join(','), '--at', c.at.join(','), '--gpu', gpu];
        if (c.pads) args.push('--pads', join(g.dir, c.pads));
        if (c.fields) args.push('--fields', c.fields);
        if (c.pictures) args.push('--shots', join(ROOT, 'out/identity', g.name, c.name), ...(c.pictures === 'same' ? ['--same-pictures'] : []));
        if (c.control) args.push('--control', need(cart(g, c.control.side, c.control.app, tree)));
        if (node(args) !== 0) bad++;
      }
    }
  }
  return bad;
}

// ---- gates ----
function gates() {
  let bad = 0;
  for (const g of picked()) {
    const run = join(g.dir, 'tests/run.mjs');
    if (!existsSync(run)) { console.log(`== gates ${g.name}: no tests/run.mjs`); continue; }
    for (const build of ['c', 'lua']) {
      console.log(`== gates ${g.name} (${build})`);
      if (node([run, '--build', build, ...(gpus.length === 1 ? ['--gpu', gpus[0]] : [])]) !== 0) bad++;
    }
  }
  return bad;
}

// ---- timing ----
const logFile = (pid, g, s, gpu) => join(ROOT, 'out/timing', slug(pid), `${g.name}-${s.name}-${gpu}.jsonl`);
function measureCmd(g, s, side, gpu, log, label, tree) {
  const lua = side === 'lua';
  const c = need(cart(g, side, lua ? s.lua : s.c, tree));
  const fields = [...(s.fields || []), ...((lua ? s.fields_lua : s.fields_c) || [])];
  return ['node', 'tools/measure.mjs', '--cart', relative(ROOT, c), '--lang', lua ? 'lua' : 'c', '--gpu', gpu, '--preset', s.preset || 'high', '--frames', s.frames, '--window', s.window,
    '--metric', 'frame', '--log', relative(ROOT, log), '--label', label, '--diag', ...(fields.length ? ['--fields', fields.join(',')] : []), ...(s.commands ? ['--commands', s.commands] : [])].map(sh).join(' ');
}
const rows = (f) => (existsSync(f) ? readFileSync(f, 'utf8').trim().split('\n').filter(Boolean).map((l) => JSON.parse(l)) : []);
const med = (a) => { const s = [...a].sort((x, y) => x - y); return s.length ? (s.length % 2 ? s[(s.length - 1) / 2] : (s[s.length / 2 - 1] + s[s.length / 2]) / 2) : null; };
/** a line's CPU clock: the median of its four fastest CPUs' median clocks */
const clock = (r) => { const m = r.diag?.mhzMedian; if (!m || !m.length) return null; return Math.round(med([...m].sort((a, b) => b - a).slice(0, 4))); };
/** the rounds of a log, the k-th A with the k-th B, and which of them ran at a full clock */
function rounds(f) {
  const all = rows(f), A = all.filter((r) => r.label === 'A'), B = all.filter((r) => r.label === 'B');
  const n = Math.min(A.length, B.length), out = [];
  for (let i = 0; i < n; i++) out.push({ a: A[i], b: B[i], clockA: clock(A[i]), clockB: clock(B[i]) });
  // the reference clock: the 90th percentile of every side's clock, not the highest, so one side that caught a
  // passing boost (a CPU whose governor idles low under a light load) cannot leave every other round out
  const cs = out.flatMap((r) => [r.clockA, r.clockB]).filter(Boolean).sort((x, y) => x - y);
  const best = cs.length ? cs[Math.min(cs.length - 1, Math.floor(cs.length * 0.9))] : 0;
  const floor = Math.round(best * CLOCK_FLOOR);
  for (const r of out) r.quiet = !best || (r.clockA >= floor && r.clockB >= floor);
  // a pair whose two sides ran at clocks within MATCH of each other: what the table falls back on when the machine's
  // clock wanders too much for a full-clock round (a CPU whose governor follows a light load)
  for (const r of out) r.matched = !!(r.clockA && r.clockB) && Math.abs(r.clockA - r.clockB) <= MATCH * Math.max(r.clockA, r.clockB);
  return { rounds: out, floor, quiet: out.filter((r) => r.quiet).length };
}
function time() {
  const tree = opt('--tree', 'build-rel'), want = +opt('--rounds', 6), pid = playerId(), aa = argv.includes('--aa');
  let bad = 0;
  for (const g of picked()) {
    for (const s of g.timing || []) {
      if (opt('--scene') && s.name !== opt('--scene')) continue;
      for (const gpu of gpus) {
        const log = aa ? join(ROOT, 'out/timing', slug(pid), `${g.name}-${s.name}-${gpu}-aa.jsonl`) : logFile(pid, g, s, gpu);
        mkdirSync(dirname(log), { recursive: true });
        rmSync(log, { force: true });
        const a = measureCmd(g, s, 'c', gpu, log, 'A', tree), b = aa ? measureCmd(g, s, 'c', gpu, log, 'B', tree) : measureCmd(g, s, 'lua', gpu, log, 'B', tree);
        for (let pass = 0, todo = want; pass < 3 && todo > 0; pass++) {
          const n = Math.max(2, todo + (pass ? 1 : 0));
          const job = `perf-${g.name}-${s.name}-${gpu}${aa ? '-aa' : ''}${pass ? `-r${pass}` : ''}`;
          console.log(`== time ${g.name} ${s.name} (${gpu}): ${n} round(s)${pass ? ', again for the rounds a slow clock took' : ''}`);
          let st;
          if (process.env.PERF_AB) st = spawnSync('node', [process.env.PERF_AB, 'ab', '--rounds', String(n), job, '--a', a, '--b', b], { cwd: ROOT, stdio: 'inherit' }).status;
          else { // here, alternating A B, B A, ... (no GPU held)
            st = 0;
            for (let k = 0; k < n && st === 0; k++) for (const c of k % 2 ? [b, a] : [a, b]) st = st || spawnSync('bash', ['-c', c], { cwd: ROOT, stdio: ['ignore', 'ignore', 'inherit'] }).status;
          }
          if (st !== 0) { console.log(`FAIL time ${g.name} ${s.name} (${gpu}): the timing job ended with ${st}`); bad++; break; }
          const r = rounds(log);
          todo = want - r.quiet;
          if (todo > 0) console.log(`   ${r.rounds.length - r.quiet} of ${r.rounds.length} round(s) ran under ${r.floor} MHz (${Math.round(CLOCK_FLOOR * 100)}% of the rounds' 90th percentile clock)`);
        }
      }
    }
  }
  return bad;
}

// ---- the table ----
const T95 = [12.71, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306, 2.262, 2.228, 2.201, 2.179, 2.16, 2.145, 2.131, 2.12, 2.11, 2.101, 2.093, 2.086];
const mean = (a) => a.reduce((s, x) => s + x, 0) / a.length;
const sd = (a) => { const m = mean(a); return Math.sqrt(a.reduce((s, x) => s + (x - m) ** 2, 0) / (a.length - 1)); };
const val = (r, m) => (m === 'frame95' ? r.wall?.p95 : m === 'cpu95' ? r.cpu?.p95 : m === 'fixedmax' ? (r.fixedUs ? r.fixedUs.max / 1000 : null) : r.metrics?.[m]);
/** a metric over the rounds: each side's mean, and B minus A per round with its 95% interval */
function paired(rs, m) {
  const a = rs.map((r) => val(r.a, m)), b = rs.map((r) => val(r.b, m));
  const o = { a: a.every((v) => v != null) ? mean(a) : null, b: b.every((v) => v != null) ? mean(b) : null, bMax: b.every((v) => v != null) ? Math.max(...b) : null };
  if (o.a != null && o.b != null) {
    const d = b.map((x, i) => x - a[i]);
    o.diff = mean(d); o.pct = (o.diff / o.a) * 100;
    const half = d.length > 1 ? ((T95[d.length - 2] || 1.96) * sd(d)) / Math.sqrt(d.length) : NaN;
    o.lo = o.diff - half; o.hi = o.diff + half;
    o.verdict = o.lo > 0 ? 'Lua slower' : o.hi < 0 ? 'Lua faster' : 'not resolved';
  }
  return o;
}
const n3 = (v) => (v == null || Number.isNaN(v) ? '' : v.toFixed(3));
const sg = (v, d = 3) => (v == null || Number.isNaN(v) ? '' : `${v >= 0 ? '+' : ''}${v.toFixed(d)}`);
function table() {
  const pid = playerId(), dir = join(ROOT, 'out/timing', slug(pid));
  const out = [`# C against Lua on the player ${pid}`, '',
    `Written by \`node suite.mjs table\` from the timing logs of \`node suite.mjs time\`. Release carts, High, 1920 x 1080,`,
    `paired rounds on one GPU held for the pair (C then Lua, Lua then C, ...); ms a frame, the mean over the rounds of each`,
    `round's median (p50) or 95th percentile (p95). "Lua adds" is the hooks' time in Lua less the hooks' time in C: both`,
    `count the engine calls made from the hooks. A round whose CPU clock fell under ${Math.round(CLOCK_FLOOR * 100)}% of the 90th percentile of every side's clock is left out;`,
    `where fewer than 3 rounds are left, the table takes instead the rounds whose two sides ran within ${Math.round(MATCH * 100)}% of each other's clock (it says so).`, ''];
  let any = false;
  for (const g of games()) {
    for (const s of g.timing || []) {
      const lines = [];
      for (const gpu of ['gl', 'webgpu']) {
        const f = logFile(pid, g, s, gpu);
        if (!existsSync(f)) continue;
        const r = rounds(f), full = r.rounds.filter((x) => x.quiet), byMatch = full.length < 3;
        const rs = byMatch ? r.rounds.filter((x) => x.matched) : full;
        if (rs.length < 2) { lines.push(`| ${gpu} | ${full.length} of ${r.rounds.length} rounds at a full clock, ${rs.length} with matched clocks: not enough |`); continue; }
        const P = Object.fromEntries(['frame', 'frame95', 'cpu', 'gpu', 'hooks', 'hooks95', 'fixed', 'fixed95', 'gcmax', 'gcframe'].map((m) => [m, paired(rs, m)]));
        const clocks = rs.flatMap((x) => [x.clockA, x.clockB]).filter(Boolean);
        const alloc = rs.map((x) => x.b.fields?.['lua.alloc_frames']).filter((v) => v != null), frames = rs.map((x) => x.b.fields?.['lua.frames'] ?? null);
        const seen = rs[0].a.seen || '';
        lines.push({ gpu, seen, byMatch, rs: rs.length, all: r.rounds.length, clocks: clocks.length ? `${Math.min(...clocks)} to ${Math.max(...clocks)}` : 'not read', P, alloc: alloc.length ? Math.max(...alloc) : null, frames });
      }
      if (!lines.length) continue;
      any = true;
      out.push(`## ${g.title || g.name}: ${s.name}`, '', s.what || '', '',
        `C \`${s.c}\`, Lua \`${s.lua}\`; ${s.frames} frames, the last ${s.window} measured. The C game is ${g.home.repo.replace(/^https:\/\/github.com\//, '')} at ${g.home.commit.slice(0, 7)}.`, '',
        '| | ' + lines.map((l) => (typeof l === 'string' ? l : l.gpu === 'gl' ? 'GL' : 'WebGPU')).join(' | ') + ' |', '|---|' + lines.map(() => '---|').join(''));
      const row = (label, fn) => out.push(`| ${label} | ` + lines.map((l) => (typeof l === 'string' ? '' : fn(l))).join(' | ') + ' |');
      const pair = (m) => (l) => `${n3(l.P[m].a)} / ${n3(l.P[m].b)}`;
      row('rounds at a full clock (of those run)', (l) => (l.byMatch ? `${l.rs} (${l.all}), **too few at a full clock: the rounds whose C and Lua sides ran within ${Math.round(MATCH * 100)}% of each other's clock**` : `${l.rs} (${l.all})`));
      row('CPU clock over those rounds, MHz', (l) => l.clocks);
      row('frame p50, C / Lua', pair('frame'));
      row('**Lua minus C, frame p50**', (l) => `**${sg(l.P.frame.diff)} ms (${sg(l.P.frame.pct, 1)}%)**, 95% ${sg(l.P.frame.lo)} to ${sg(l.P.frame.hi)}: ${l.P.frame.verdict}`);
      row('within 5% of C', (l) => (Math.abs(l.P.frame.pct) <= 5 ? 'yes' : l.P.frame.pct < 0 ? 'yes (faster)' : '**no**'));
      row('frame p95, C / Lua', pair('frame95'));
      row('cart CPU p50, C / Lua', pair('cpu'));
      row('GPU, C / Lua', pair('gpu'));
      row('hooks p50, C / Lua', pair('hooks'));
      row('hooks p95, C / Lua', pair('hooks95'));
      row('the tick p50, C / Lua', pair('fixed'));
      row('the tick p95, C / Lua', pair('fixed95'));
      row('Lua share of its frame (hooks p50 / frame p50)', (l) => (l.P.hooks.b != null && l.P.frame.b ? `${((l.P.hooks.b / l.P.frame.b) * 100).toFixed(1)}%` : ''));
      row('Lua adds (hooks p50, Lua minus C)', (l) => (l.P.hooks.diff != null ? `${sg(l.P.hooks.diff)} ms, 95% ${sg(l.P.hooks.lo)} to ${sg(l.P.hooks.hi)}` : ''));
      row('collector: longest step in any round, ms', (l) => n3(l.P.gcmax.bMax));
      row('collector: time a frame, ms', (l) => (l.P.gcframe.b == null ? '' : l.P.gcframe.b.toFixed(4)));
      row('frames that allocated (most in a round)', (l) => (l.alloc == null ? '' : String(l.alloc)));
      row('seen by romdev', (l) => l.seen);
      out.push('');
    }
  }
  if (!any) { console.error(`no timing logs under ${relative(ROOT, dir)}: node suite.mjs time`); return 1; }
  const f = join(ROOT, 'results', `${slug(pid)}.md`);
  mkdirSync(dirname(f), { recursive: true });
  writeFileSync(f, out.join('\n'));
  console.log(out.join('\n'));
  console.error(`wrote ${relative(ROOT, f)}`);
  return 0;
}

function list() {
  for (const g of games()) {
    console.log(`${g.name}: ${g.what}`);
    if (g.port) console.log(`  Lua port: ${g.port}`);
    console.log(`  C: ${g.home.repo} at ${g.home.commit.slice(0, 7)} (${g.home.path}), built on that repository's engine ${g.home.engine}; here on the pinned one`);
    for (const c of g.identity || []) console.log(`  identity ${c.name}: ${c.c} (C) and ${c.lua} (Lua) agree on ${c.keys.join(', ')} at frames ${c.at.join(', ')}${c.control ? `; control ${c.control.app} (${c.control.side})` : ''}`);
    for (const s of g.timing || []) console.log(`  timing ${s.name}: ${s.c} (C) against ${s.lua} (Lua), ${s.frames} frames, ${s.window} measured`);
  }
  return 0;
}

/** identity and gates as one job on PERF_RUN's runner when it is set and this is not already inside such a job */
function viaRunner(what) {
  if (!process.env.PERF_RUN || process.env.PERF_INNER) return null;
  return spawnSync('node', [process.env.PERF_RUN, 'run', `perf-${what}${names.length ? '-' + names.join('-') : ''}`, 'node', 'suite.mjs', what, ...argv.slice(1)], { cwd: ROOT, stdio: 'inherit', env: { ...process.env, PERF_INNER: '1', CW_GPU_ENV: [process.env.CW_GPU_ENV, 'PERF_INNER'].filter(Boolean).join(',') } }).status;
}

let code;
if (cmd === 'list') code = list();
else if (cmd === 'identity') code = viaRunner('identity') ?? identity();
else if (cmd === 'gates') code = viaRunner('gates') ?? gates();
else if (cmd === 'time') code = time();
else if (cmd === 'table') code = table();
else if (cmd === 'run') {
  code = (viaRunner('identity') ?? identity()) ? 1 : 0;
  if (code) console.log('the timing is not run: a Lua port that is not the C game has no time worth comparing');
  else code = time() || table();
} else {
  console.error('usage: node suite.mjs list | run | identity | gates | time | table  [game ...] [--gpu gl|webgpu] [--rounds 6] [--scene <name>] [--aa]');
  code = 2;
}
process.exit(code ? 1 : 0);
