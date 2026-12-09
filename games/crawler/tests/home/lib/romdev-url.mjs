import http from 'node:http';
import https from 'node:https';

// The romdev server this script talks to: ROMDEV_URL, else http://127.0.0.1:$ROMDEV_PORT, else http://127.0.0.1:7331.
// A GPU pool job sets ROMDEV_URL (and ROMDEV_PORT) so the script reaches the server pinned to the job's GPU: a
// hardcoded address would put the job's GPU work on another server's GPU.
const raw = process.env.ROMDEV_URL || `http://127.0.0.1:${process.env.ROMDEV_PORT || 7331}`;
/** the server's base URL, no trailing slash */
export const ROMDEV_URL = raw.replace(/\/+$/, '');
/** the server's port (a number) */
export const ROMDEV_PORT = Number(new URL(ROMDEV_URL).port) || 80;
/** the server's host name */
export const ROMDEV_HOST = new URL(ROMDEV_URL).hostname;

// Feedback for whoever runs a gate: every gate reaches romdev through fetch, so this module counts the gate's romdev
// tool calls (printed as `romdev calls: N` when the run ends) and prints romdev's floodWarning to stderr the first time
// a response carries one (romdev adds it when a session loops request by request instead of using ranges and
// input({op:'policy'})).
//
// A romdev tool call goes out through node:http rather than fetch: fetch gives up on a response whose headers take over
// 5 minutes (undici's headersTimeout), and one input({op:'policy'}) request plays a whole stretch, which can take longer
// on a slow lane. The caller's AbortSignal still bounds it.
let calls = 0, warned = false;
const realFetch = globalThis.fetch;
const toolCall = (url, init = {}) => new Promise((resolve, reject) => {
  const u = new URL(url);
  const get = u.protocol === 'https:' ? https : http;
  const req = get.request(u, { method: init.method || 'GET', headers: init.headers, signal: init.signal }, (res) => {
    const chunks = [];
    res.on('data', (c) => chunks.push(c));
    res.on('end', () => {
      const headers = new Headers();
      for (const [k, v] of Object.entries(res.headers)) if (v !== undefined) headers.set(k, Array.isArray(v) ? v.join(', ') : String(v));
      resolve(new Response(Buffer.concat(chunks), { status: res.statusCode, statusText: res.statusMessage, headers }));
    });
    res.on('error', reject);
  });
  req.on('error', reject);
  if (init.body != null) req.write(init.body);
  req.end();
});
globalThis.fetch = async (input, init) => {
  const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input?.url ?? '';
  const res = url.startsWith(ROMDEV_URL + '/tool/') && (typeof input === 'string' || input instanceof URL) ? await toolCall(url, init) : await realFetch(input, init);
  if (url.startsWith(ROMDEV_URL + '/tool/')) {
    calls++;
    if (!warned && /json/.test(res.headers.get('content-type') || '')) {
      const text = await res.clone().text();
      if (text.includes('"floodWarning"')) {
        const flood = JSON.parse(text).floodWarning;
        if (flood) { warned = true; console.error(`romdev: ${flood}`); }
      }
    }
  }
  return res;
};
process.on('exit', () => { if (calls) console.log(`romdev calls: ${calls}`); });
/** romdev tool calls this run has made so far */
export const romdevCalls = () => calls;
