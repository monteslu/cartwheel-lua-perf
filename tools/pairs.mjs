// A paired A/B log read back: tools/measure.mjs lines (--log out/x.jsonl, --label A and --label B, written in
// rounds by `gpu-pool.mjs ab` or any loop that alternates the two) paired in the order they were written, the k-th A
// with the k-th B. For each metric: each side's mean and median over the rounds, B minus A per round as a mean with
// its 95% interval, the median difference, and in how many rounds B was the slower one.
//
//   node tools/pairs.mjs out/x.jsonl [--metrics frame,frame95,cpu,cpu95,gpu,hooks,hooks95,fixed,fixed95,update,gc,gcmax,gcframe]
//        [--warm 1] [--a A] [--b B] [--clock 4000] [--json]
// --warm N drops the first N rounds (a warm-up pair). --clock MHz: with measure.mjs --diag lines, a round where either
// side's CPU clock (the median of the four fastest CPUs' medians) was under it is listed as slow and left out of a
// second summary ("quiet rounds"), so a box that dropped its clocks under a neighbour's load can be told from a
// difference between the builds. Each round's clock and busy CPUs are printed when the log has them.
import { readFileSync } from 'node:fs';
const argv = process.argv.slice(2);
const opt = (k, d) => (argv.includes('--' + k) ? argv[argv.indexOf('--' + k) + 1] : d);
const file = argv.find((a, i) => !a.startsWith('--') && !(argv[i - 1] || '').startsWith('--'));
if (!file) { console.error('usage: node tools/pairs.mjs <log.jsonl> [--metrics a,b] [--warm 1] [--a A] [--b B] [--clock MHz] [--json]'); process.exit(2); }
const metrics = opt('metrics', 'frame,frame95,cpu,cpu95,gpu,hooks,hooks95,fixed,fixed95,update,gc,gcmax,gcframe').split(',');
const LA = opt('a', 'A'), LB = opt('b', 'B'), warm = +opt('warm', 0), minClock = +opt('clock', 0);
const T95 = [12.71, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306, 2.262, 2.228, 2.201, 2.179, 2.16, 2.145, 2.131, 2.12, 2.11, 2.101, 2.093, 2.086];
const mean = (a) => a.reduce((s, x) => s + x, 0) / a.length;
const sd = (a) => { const m = mean(a); return Math.sqrt(a.reduce((s, x) => s + (x - m) ** 2, 0) / (a.length - 1)); };
const med = (a) => { const s = [...a].sort((x, y) => x - y); return s.length % 2 ? s[(s.length - 1) / 2] : (s[s.length / 2 - 1] + s[s.length / 2]) / 2; };
const rows = readFileSync(file, 'utf8').trim().split('\n').filter(Boolean).map((l) => JSON.parse(l));
const A = rows.filter((r) => r.label === LA).slice(warm), B = rows.filter((r) => r.label === LB).slice(warm);
const n = Math.min(A.length, B.length);
if (n < 2) { console.error(`${file}: ${A.length} ${LA} lines and ${B.length} ${LB} lines after ${warm} warm-up round(s): at least 2 pairs are needed`); process.exit(2); }
/** the run's CPU clock: the median of its four fastest CPUs' median clocks (measure.mjs --diag) */
const clock = (r) => { const m = r.diag?.mhzMedian; if (!m || !m.length) return null; const s = [...m].sort((a, b) => b - a).slice(0, 4); return Math.round(med(s)); };
const val = (r, m) => (m === 'frame95' ? r.wall?.p95 : m === 'cpu95' ? r.cpu?.p95 : r.metrics?.[m]);

function summary(idx, title) {
  const out = {};
  if (!idx.length) return out;
  console.log(`${title}: ${idx.length} round(s)`);
  for (const m of metrics) {
    const a = idx.map((i) => val(A[i], m)), b = idx.map((i) => val(B[i], m));
    if (a.some((v) => v == null) && b.some((v) => v == null)) continue;
    if (a.some((v) => v == null) || b.some((v) => v == null)) { // one side has no such number (a C build has no collector)
      const s = a.some((v) => v == null) ? b : a;
      console.log(`  ${m.padEnd(8)} ${a.some((v) => v == null) ? LB : LA} only: mean ${mean(s).toFixed(4)} ms, median ${med(s).toFixed(4)}, max ${Math.max(...s).toFixed(4)}`);
      out[m] = { only: a.some((v) => v == null) ? LB : LA, mean: mean(s), median: med(s), max: Math.max(...s) };
      continue;
    }
    const d = b.map((x, i) => x - a[i]), md = mean(d), half = d.length > 1 ? (T95[d.length - 2] || 1.96) * sd(d) / Math.sqrt(d.length) : NaN;
    const verdict = md - half > 0 ? `${LB} slower` : md + half < 0 ? `${LB} faster` : 'no difference resolved';
    console.log(`  ${m.padEnd(8)} ${LA} ${mean(a).toFixed(4)} (median ${med(a).toFixed(4)})  ${LB} ${mean(b).toFixed(4)} (median ${med(b).toFixed(4)})  ${LB}-${LA} ${md >= 0 ? '+' : ''}${md.toFixed(4)} ms (${(md / mean(a) * 100).toFixed(2)}%), 95% ${(md - half).toFixed(4)} to ${(md + half).toFixed(4)}, median ${med(d).toFixed(4)}, ${d.filter((x) => x > 0).length}/${d.length} rounds ${LB} slower: ${verdict}`);
    out[m] = { a: mean(a), b: mean(b), aMedian: med(a), bMedian: med(b), diff: md, pct: md / mean(a) * 100, lo: md - half, hi: md + half, medianDiff: med(d), slower: d.filter((x) => x > 0).length, rounds: d.length };
  }
  return out;
}

const all = [...Array(n).keys()];
const hasClock = A.some((r) => clock(r) != null);
if (hasClock) {
  console.log('round  clock MHz (A, B)   busy CPUs (A, B)   frame ms (A, B)');
  for (const i of all) console.log(`  ${String(i + 1).padStart(2)}   ${clock(A[i])} ${clock(B[i])}   ${A[i].diag?.busyCpus} ${B[i].diag?.busyCpus}   ${val(A[i], 'frame')} ${val(B[i], 'frame')}${minClock && (clock(A[i]) < minClock || clock(B[i]) < minClock) ? '   slow' : ''}`);
}
const result = { file, rounds: n, all: summary(all, 'all rounds') };
if (hasClock && minClock) {
  const quiet = all.filter((i) => clock(A[i]) >= minClock && clock(B[i]) >= minClock);
  if (quiet.length !== n) result.quiet = summary(quiet, `quiet rounds (both sides at ${minClock} MHz or more)`);
  else console.log(`every round ran at ${minClock} MHz or more`);
  result.slowRounds = n - quiet.length;
}
if (argv.includes('--json')) console.log(JSON.stringify(result));
