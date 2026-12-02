// Offline start and "a release downloads only what changed", against a local copy of the site served under /game/.
// node offline_e2e.mjs <site root (holds game/)> <profile dir> <shots dir>
import { chromium } from 'playwright-core';
import http from 'http'; import fs from 'fs'; import path from 'path'; import crypto from 'crypto';
const [root, profile, shots] = process.argv.slice(2);
const sleep = ms => new Promise(r => setTimeout(r, ms));
const types = { html: 'text/html', js: 'application/javascript', wasm: 'application/wasm', json: 'application/json', png: 'image/png', jpg: 'image/jpeg', ogg: 'audio/ogg', webmanifest: 'application/manifest+json' };
let log = [];
let down = false;
const server = http.createServer((q, s) => {
  if (down) { q.socket.destroy(); log.push(['REFUSED ' + q.url, 0, 0]); return; }
  let p = decodeURIComponent(new URL(q.url, 'http://x').pathname); if (p.endsWith('/')) p += 'index.html';
  const f = path.join(root, p);
  if (!fs.existsSync(f) || fs.statSync(f).isDirectory()) { s.writeHead(404); s.end(); log.push([p, 404, 0]); return; }
  const st = fs.statSync(f), etag = '"' + st.mtimeMs + '-' + st.size + '"';
  const h = { 'Content-Type': types[p.split('.').pop()] || 'application/octet-stream', 'Cache-Control': 'max-age=600', ETag: etag };
  if (q.headers['if-none-match'] === etag) { s.writeHead(304, h); s.end(); log.push([p, 304, 0]); return; }
  const b = fs.readFileSync(f); s.writeHead(200, { ...h, 'Content-Length': b.length }); s.end(b); log.push([p, 200, b.length]);
}).listen(8765);
const url = 'http://localhost:8765/game/';
function report(name) {
  const mb = log.reduce((a, r) => a + r[2], 0) / 1e6, big = log.filter(r => r[2] > 0);
  const by = {}; for (const r of big) { const k = r[0].includes('/archive/') ? 'archive' : r[0].includes('/packs/') ? 'packs' : r[0].replace('/game/', ''); by[k] = (by[k] || 0) + r[2]; }
  console.log('== ' + name + ': ' + log.length + ' requests to the server, ' + mb.toFixed(2) + ' MB sent');
  console.log('   refused: ' + log.filter(r => r[0].startsWith('REFUSED')).length + '; ' + Object.entries(by).map(([k, v]) => k + ' ' + (v / 1e6).toFixed(2)).join(', '));
  log = [];
}
const ctx = await chromium.launchPersistentContext(profile, { channel: 'chrome', viewport: { width: 540, height: 960 }, args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] });
const page = ctx.pages()[0] || await ctx.newPage();
const errors = []; page.on('console', m => { const t = m.text(); if (/lua error|stack traceback|ERROR:SCRIPT/i.test(t)) errors.push(t.slice(0, 200)); });
page.on('pageerror', e => errors.push('pageerror ' + e.message.slice(0, 200)));
const started = async () => page.evaluate(() => { const c = document.getElementById('canvas'); return !!c && c.width > 0 && document.getElementById('canvas-container') !== null; });
await page.goto(url); await sleep(75000); await page.screenshot({ path: shots + '/1_first_online.png' }); report('1 first visit (online)');
await page.reload(); await sleep(30000); report('2 second visit (online, nothing changed)');
down = true; await ctx.setOffline(true);
await page.reload().catch(e => console.log('reload offline failed: ' + e.message)); await sleep(30000);
await page.screenshot({ path: shots + '/3_offline.png' }); report('3 visit with NO connection'); console.log('   canvas there: ' + await started());
down = false; await ctx.setOffline(false);
// a release that changes one small script and nothing else
const f = path.join(root, 'game/glow_auth.js'); fs.appendFileSync(f, '\n// release 2\n');
const sj = path.join(root, 'game/shell.json'); const list = JSON.parse(fs.readFileSync(sj, 'utf8'));
list.files['glow_auth.js'] = crypto.createHash('sha1').update(fs.readFileSync(f)).digest('hex'); list.build = crypto.createHash('sha1').update(JSON.stringify(list.files)).digest('hex');
fs.writeFileSync(sj, JSON.stringify(list));
// every file gets a new ETag at a release, as on GitHub Pages
const walk = d => fs.readdirSync(d, { withFileTypes: true }).forEach(e => { const p = path.join(d, e.name); if (e.isDirectory()) { if (e.name !== 'packs') walk(p); } else { const t = new Date(); fs.utimesSync(p, t, t); } });
walk(path.join(root, 'game'));
await page.reload(); await sleep(30000); await page.screenshot({ path: shots + '/4_after_release.png' }); report('4 visit after a release that changed one script');
const got = await page.evaluate(async () => (await (await fetch('glow_auth.js')).text()).includes('// release 2'));
console.log('   the page runs the new script: ' + got);
down = true; await ctx.setOffline(true); await page.reload().catch(() => {}); await sleep(25000); await page.screenshot({ path: shots + '/5_offline_after_release.png' }); report('5 offline again, after the release');
console.log('errors: ' + errors.length); errors.slice(0, 6).forEach(e => console.log('   ' + e));
await ctx.close(); server.close();
