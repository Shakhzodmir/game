// The smaller first download (docs/handoff/slim.md) in a REAL web build, driven through the QA bridge of a debug build
// (client/qa_bridge.lua): map decorations and Bit's rarely seen frames come from packs/, Korean still shows from the first screen.
//
//   python3 -m http.server 8794 -d dist &              # the page is http://localhost:8794/GLOW/index.html
//   PLAYWRIGHT=/path/to/playwright-core/index.js node tools/qa/slim_check.mjs <url> <outDir> <scenario>
//
// scenarios:
//   fresh    first start on level 1 with every packs/ answer delayed: the map of district 1 is complete (no stand-in), no Lua
//            error, the first packs request comes after the archive, Bit's frames are fetched last (all arrive)
//   deco     (needs a build whose content/map.json has decorations: DECO_PER_SEGMENT > 0 in tools/gen_map.py, NOT committed)
//            the player reaches district 3, the map scrolls on to later districts with delayed answers: the decorations
//            arrive and are drawn; frame times while they arrive are compared with the frame times of plain scrolling
//   blocked  every packs/ request refused: the map (with decorations that never come) is usable, a level is played
//   bit      Bit's remote frames: the notebook (the "write" animation) with the frames refused, then allowed
//   ko       a device that speaks Korean (use --ko): a fresh start shows Korean text from the first screen; the language is
//            switched to English and back through the same setting the settings window sets
// Env: PLAYWRIGHT (path of the playwright-core module), CHANNEL (browser channel, default "chrome"), DELAY (ms of the delayed answers)
import fs from 'fs';
import { pathToFileURL } from 'url';
const pw = process.env.PLAYWRIGHT ? await import(pathToFileURL(process.env.PLAYWRIGHT).href) : await import('playwright-core');
const chromium = (pw.chromium || pw.default.chromium);
const url = process.argv[2], outDir = process.argv[3], scenario = process.argv[4] || 'fresh';
fs.mkdirSync(outDir, { recursive: true });
const sleep = ms => new Promise(r => setTimeout(r, ms));
const ko = scenario === 'ko';
const browser = await chromium.launch({ channel: process.env.CHANNEL || 'chrome', args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'].concat(ko ? ['--lang=ko'] : []) });
const ctx = await browser.newContext(Object.assign({ viewport: { width: 540, height: 960 }, serviceWorkers: 'block' }, ko ? { locale: 'ko-KR' } : {}));
let page;
const errors = [], reqs = [];
let t0 = Date.now(), splashAt = null, firstBytes = 0, packBytes = 0, lastArchiveAt = 0;
let blockPacks = false, delayPacks = 0;
let failures = 0;
const check = (ok, what, extra) => { if (!ok) failures++; console.log((ok ? 'ok   ' : 'FAIL ') + what + (extra !== undefined ? ' ' + JSON.stringify(extra).slice(0, 300) : '')); };

async function open() {
  page = await ctx.newPage();
  page.on('console', m => { const t = m.text(); if (/ERROR:|lua error|stack traceback/i.test(t)) errors.push(t); });
  page.on('pageerror', e => errors.push('pageerror ' + e.message));
  page.on('request', r => { if (r.url().includes('/packs/')) reqs.push({ t: Date.now() - t0, before_splash: splashAt === null, url: r.url().replace(/^.*\/packs\//, '').replace(/\?v=.*/, '') }); });
  page.on('response', async r => {
    const len = Number(r.headers()['content-length'] || 0);
    if (r.url().includes('/packs/')) packBytes += len; else if (splashAt === null) firstBytes += len;
    if (r.url().includes('/archive/')) lastArchiveAt = Math.max(lastArchiveAt, Date.now() - t0);
  });
  await page.route('**/packs/**', async route => {
    if (blockPacks) return route.abort();
    if (delayPacks) await sleep(delayPacks);
    return route.continue();
  });
  t0 = Date.now(); splashAt = null; firstBytes = 0; lastArchiveAt = 0;
  await page.goto(url);
  await waitFor(s => s.app && s.app.screen === 'splash', 'splash', 120000);
  splashAt = Date.now() - t0;
}
const state = () => page.evaluate(() => window.__glowState || null);
async function waitFor(pred, what, timeout = 60000) { const t = Date.now(); let s; while (Date.now() - t < timeout) { s = await state(); if (s && pred(s)) return s; await sleep(100); } throw new Error('timeout ' + what); }
async function command(cmd) { const before = (await state())?.seq ?? 0; await page.evaluate(c => { window.__glowCmd = c; }, cmd); return waitFor(st => st.seq > before, 'command ' + cmd); }
const onScreen = n => waitFor(s => s.app && s.app.screen === n && !s.app.transitioning, 'screen ' + n);
const shot = async name => { await page.screenshot({ path: outDir + '/' + name + '.png' }); console.log('shot', name); };
async function step(name, fn) { try { await fn(); } catch (e) { failures++; console.log('FAIL step', name, String(e).slice(0, 300)); } }
const packs = async () => (await command('packs')).result;
const app = async () => (await state()).app;
async function toDistrict(id, level) {
  await command('goto town'); await onScreen('town'); await sleep(1500);
  await command('goto map'); await onScreen('map');
  const adv = await command('advance ' + level); console.log('advance', JSON.stringify(adv.result));
  for (let i = 0; i < 80; i++) { const a = await app(); if (a.district === id) break; await command('add_stars 60'); await command('complete_task'); }
  const a = await app(); console.log('focus district', a.district, 'level', a.level);
}
// frame times in the page: the gaps between animation frames, in ms (the stalls show as long gaps)
const frameProbeStart = () => page.evaluate(() => { window.__gaps = []; let last = performance.now(); const tick = t => { window.__gaps.push(t - last); last = t; window.__probe = requestAnimationFrame(tick); }; window.__probe = requestAnimationFrame(tick); });
const frameProbeStop = () => page.evaluate(() => { cancelAnimationFrame(window.__probe); const g = window.__gaps.slice(2).sort((a, b) => a - b); return { n: g.length, median: g[Math.floor(g.length / 2)], p95: g[Math.floor(g.length * 0.95)], max: g[g.length - 1] }; });
function summary() {
  console.log('splash at', splashAt, 'ms; first download bytes (content-length before the splash):', firstBytes);
  console.log('last archive response at', lastArchiveAt, 'ms; first packs request at', reqs.length ? reqs[0].t : '-', 'ms');
  console.log('packs requests:', reqs.length, 'before the splash:', reqs.filter(r => r.before_splash).length, 'pack bytes:', packBytes);
  console.log('first requests:', reqs.slice(0, 8).map(r => r.t + 'ms ' + r.url).join(' | '));
  console.log('Lua/page errors:', errors.length); errors.slice(0, 8).forEach(e => console.log('  ', e.slice(0, 300)));
  check(errors.length === 0, 'no Lua or page errors');
}

if (scenario === 'fresh') {
  delayPacks = Number(process.env.DELAY || 1500);
  await open();
  check(reqs.length === 0 || reqs[0].t >= lastArchiveAt, 'no packs/ request before the archive is here', { firstPacks: reqs[0] && reqs[0].t, lastArchive: lastArchiveAt });
  await step('level1', async () => { await onScreen('level'); await sleep(2500); await shot('fresh_level1'); });
  await step('town', async () => { await command('lang en'); await command('goto town'); await onScreen('town'); await sleep(2500); await command('close'); await sleep(800); await shot('fresh_town'); });
  await step('map', async () => {
    await command('goto map'); await onScreen('map'); await sleep(1200); await shot('fresh_map');
    const a = await app();
    check(a.ui && a.ui.map && a.ui.map.first === 1, 'the map of district 1 is on screen at level 1', a.ui && a.ui.map);
    const early = await packs();
    check(!(early.log || []).some(k => k.startsWith('mapbg/') && k.includes('cafe')), 'nothing of district 1 is fetched: the map pictures of district 1 are in the archive');
  });
  await step('shared', async () => {
    // Bit's frames of the animations the player does not see in the first minutes: fetched last, and they arrive
    let n = 0;
    const t = Date.now();
    while (Date.now() - t < 90000) { const r = await command('packs bit/write_6'); n = (r.result.key_state === 'ready') ? 1 : 0; if (n) break; await sleep(1000); }
    check(n === 1, 'the last frame of the "write" animation arrived in the background', Date.now() - t);
    const p = await packs();
    const log = p.log || [];
    const firstBit = log.findIndex(k => k.startsWith('bit/'));
    const lastOther = log.map(k => !k.startsWith('bit/')).lastIndexOf(true);
    console.log('request order: first bit frame at', firstBit, 'last other file at', lastOther, 'of', log.length);
    check(firstBit < 0 || firstBit > lastOther, 'Bit frames are fetched after every other file of the first minute', { firstBit, lastOther });
    await shot('fresh_after');
  });
  summary();
} else if (scenario === 'deco') {
  delayPacks = Number(process.env.DELAY || 2000);
  await open();
  await step('setup', async () => { await onScreen('level'); await command('lang en'); await toDistrict('square', 41); });
  await step('map', async () => {
    await command('goto map'); await onScreen('map'); await sleep(9000);
    await shot('deco_map_player');
    await command('map goto 130'); await sleep(1500); await shot('deco_map_far_early');
    await frameProbeStart();
    for (let i = 0; i < 12; i++) { await command('map goto ' + (130 + i * 9)); await sleep(500); }
    const plain = await frameProbeStop();
    console.log('frame gaps while the map scrolls (decorations on their way):', JSON.stringify(plain));
    // the pictures of the districts the map passed (NOW) go first, the decorations (FOCUS) after them: wait for them
    const t = Date.now();
    let decos = [];
    while (Date.now() - t < 120000) {
      const p = await packs();
      decos = (p.log || []).filter(k => k.startsWith('map/deco_'));
      if (decos.length >= 6 && p.queued === 0 && p.loading === 0) break;
      await sleep(2000);
    }
    check(decos.length >= 6, 'decorations were fetched when the map came near them', decos.length);
    await sleep(2500);
    await shot('deco_map_far_later');
    // once they are here, scroll back and forth: no stall
    await frameProbeStart();
    for (let i = 0; i < 12; i++) { await command('map goto ' + (140 + i * 10)); await sleep(500); }
    const after = await frameProbeStop();
    console.log('frame gaps while the map scrolls (decorations here):', JSON.stringify(after));
  });
  summary();
} else if (scenario === 'scrollbase') {
  // the same scroll as `deco` on a build without decorations, once every picture here: the frame times to compare with
  delayPacks = Number(process.env.DELAY || 800);
  await open();
  await step('setup', async () => { await onScreen('level'); await command('lang en'); await toDistrict('square', 41); });
  await step('map', async () => {
    await command('goto map'); await onScreen('map'); await sleep(9000);
    for (let i = 0; i < 12; i++) { await command('map goto ' + (130 + i * 9)); await sleep(500); }
    const t = Date.now();
    while (Date.now() - t < 120000) { const p = await packs(); if (p.queued === 0 && p.loading === 0) break; await sleep(2000); }
    await sleep(2500);
    await frameProbeStart();
    for (let i = 0; i < 12; i++) { await command('map goto ' + (140 + i * 10)); await sleep(500); }
    console.log('frame gaps while the map scrolls (no decorations, pictures here):', JSON.stringify(await frameProbeStop()));
  });
  summary();
} else if (scenario === 'blocked') {
  blockPacks = true;
  await open();
  await step('setup', async () => { await onScreen('level'); await command('lang en'); await toDistrict('square', 41); });
  await step('map', async () => { await command('goto map'); await onScreen('map'); await sleep(12000); await shot('blocked_map'); await command('map goto 130'); await sleep(2500); await shot('blocked_map_far'); await command('map goto 12'); await sleep(2000); await shot('blocked_map_cafe'); });
  await step('level', async () => {
    await command('goto level 41'); await onScreen('level'); await sleep(2500);
    const r = await command('autoplay 3'); console.log('autoplay', JSON.stringify(r.result).slice(0, 160)); await sleep(5000);
    const w = await command('win'); console.log('win', JSON.stringify(w.result).slice(0, 160)); await sleep(4000); await shot('blocked_level_won');
  });
  summary();
} else if (scenario === 'bit') {
  blockPacks = true;
  await open();
  await step('setup', async () => { await onScreen('level'); await command('lang en'); await command('goto town'); await onScreen('town'); await sleep(2000); await command('close'); await sleep(500); });
  await step('refused', async () => {
    await command('open notebook'); await waitFor(s => s.app.ui && s.app.ui.popup === 'notebook', 'the notebook', 8000); await sleep(2500);
    await shot('bit_notebook_frames_refused');
    const k = await command('packs bit/write_1'); console.log('write_1 state', k.result.key_state);
    check(k.result.key_state === 'queued' || k.result.key_state === 'failed' || k.result.key_state === 'loading', 'the write frames are asked for when the notebook opens', k.result.key_state);
    await command('close'); await sleep(500);
  });
  await step('allowed', async () => {
    blockPacks = false;
    const t = Date.now();
    let ready = false;
    while (Date.now() - t < 150000) { const r = await command('packs bit/write_6'); if (r.result.key_state === 'ready') { ready = true; break; } await sleep(2000); }
    check(ready, 'the frames arrived after the link came back', Date.now() - t);
    await command('open notebook'); await waitFor(s => s.app.ui && s.app.ui.popup === 'notebook', 'the notebook', 8000); await sleep(2500);
    await shot('bit_notebook_frames_here');
  });
  summary();
} else if (scenario === 'ko') {
  delayPacks = 800;
  await open();
  const first = await command('lang auto');
  check(first.result.language === 'ko', 'a device that speaks Korean starts in Korean', first.result.language);
  await step('first', async () => { await onScreen('level'); await sleep(2500); await shot('ko_first_level'); });
  await step('town', async () => { await command('goto town'); await onScreen('town'); await sleep(2500); await command('close'); await sleep(800); await shot('ko_town'); });
  await step('settings', async () => {
    await command('open settings'); await waitFor(s => s.app.ui && s.app.ui.popup === 'settings', 'settings', 8000); await sleep(1200); await shot('ko_settings');
    const en = await command('lang en'); check(en.result.language === 'en', 'switch to English', en.result.language); await sleep(1500); await shot('en_settings');
    const back = await command('lang ko'); check(back.result.language === 'ko', 'and back to Korean', back.result.language); await sleep(1500); await shot('ko_settings_back');
    await command('close');
  });
  await step('map', async () => { await command('goto map'); await onScreen('map'); await sleep(1500); await shot('ko_map'); });
  summary();
}
await browser.close();
console.log(failures ? 'RESULT: ' + failures + ' failure(s)' : 'RESULT: all checks passed');
process.exit(failures ? 1 : 0);
