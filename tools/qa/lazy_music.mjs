// Music on demand (client/music_gate.lua, client/packs.lua) in a REAL web build, driven through the QA bridge of a debug
// build (client/qa_bridge.lua) and read with the engine's own meter (audio.music_rms = sound.get_rms of the music group).
//
//   python3 -m http.server 8793 -d dist &              # the page is http://localhost:8793/GLOW/index.html
//   PLAYWRIGHT=/path/to/playwright-core/index.js node tools/qa/lazy_music.mjs <url> <outDir> <scenario>
//
// scenarios:
//   fresh    first start: the music of the first district plays from the archive; no music request before the archive is
//            here; the next district's theme is fetched in the background
//   advance  the player reaches district 2 with every answer delayed: the old music (or silence) goes on, then the whole
//            theme starts; the stems start in one frame (the gate's own counters, zero resyncs)
//   blocked  requests refused: the game stays playable (a level is played and won), silent, no Lua error
//   recover  refused, then the link returns: the music starts
//   jukebox  a song that is not downloaded is picked in the open jukebox: "loading" on its row, then it plays
//   sw       second visit served by the service worker: no music request reaches the network
//   replay   stop the music and start the same song again: is the level as loud as the first time (the quiet-replay hint)?
// Env: PLAYWRIGHT (path of the playwright-core module), CHANNEL (browser channel, default "chrome"), DELAY (ms of the delayed answers)
import fs from 'fs';
import { pathToFileURL } from 'url';
const pw = process.env.PLAYWRIGHT ? await import(pathToFileURL(process.env.PLAYWRIGHT).href) : await import('playwright-core');
const chromium = (pw.chromium || pw.default.chromium);
const url = process.argv[2], outDir = process.argv[3], scenario = process.argv[4] || 'fresh';
fs.mkdirSync(outDir, { recursive: true });
const sleep = ms => new Promise(r => setTimeout(r, ms));
const browser = await chromium.launch({ channel: process.env.CHANNEL || 'chrome', args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] });
const ctx = await browser.newContext({ viewport: { width: 540, height: 960 }, serviceWorkers: scenario === 'sw' ? 'allow' : 'block' });
let page;
const errors = [], reqs = [];
let t0 = Date.now(), splashAt = null, lastArchiveAt = 0, firstBytes = 0, musicBytes = 0;
let blockPacks = false, delayPacks = 0, fromSW = 0, swNet = 0;
ctx.on('request', r => { if (r.serviceWorker() && r.url().includes('/packs/')) swNet++; }); // what the service worker itself asked the network for

async function open() {
  page = await ctx.newPage();
  page.on('console', m => { const t = m.text(); if (/ERROR:|lua error|stack traceback/i.test(t)) errors.push(t); });
  page.on('pageerror', e => errors.push('pageerror ' + e.message));
  page.on('request', r => { if (r.url().includes('/packs/')) reqs.push({ t: Date.now() - t0, before_splash: splashAt === null, url: r.url().replace(/^.*\/packs\//, '') }); });
  page.on('response', async r => {
    const len = Number(r.headers()['content-length'] || 0);
    if (r.url().includes('/packs/music/')) musicBytes += len; else if (!r.url().includes('/packs/') && splashAt === null) firstBytes += len;
    if (r.url().includes('/archive/')) lastArchiveAt = Math.max(lastArchiveAt, Date.now() - t0);
    if (r.url().includes('/packs/') && r.fromServiceWorker()) fromSW++;
  });
  if (scenario !== 'sw') await page.route('**/packs/**', async route => {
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
async function step(name, fn) { try { await fn(); } catch (e) { console.log('FAIL', name, String(e).slice(0, 300)); } }
const audio = async () => (await state()).app.audio;
const app = async () => (await state()).app;
const packs = async () => (await command('packs')).result;
// the loudest the music group was over `ms` (the engine's meter, refreshed 4 times a second)
async function loud(ms = 1500) { let m = 0; const t = Date.now(); while (Date.now() - t < ms) { m = Math.max(m, (await audio()).music_rms || 0); await sleep(120); } return +m.toFixed(4); }
const brief = a => JSON.stringify({ playing: a.playing, district: a.district, song: a.song, stems: a.stems, stems_on: a.stems_on, waiting: a.waiting, got: a.waiting_got, total: a.waiting_total, tracks: a.tracks, resyncs: a.resyncs, rms: a.music_rms });
async function toDistrict(id, level) {
  await command('goto town'); await onScreen('town'); await sleep(1500);
  await command('goto map'); await onScreen('map');
  const adv = await command('advance ' + level); console.log('advance', JSON.stringify(adv.result));
  for (let i = 0; i < 80; i++) { const a = await app(); if (a.district === id) break; await command('add_stars 60'); await command('complete_task'); }
  const a = await app(); console.log('focus district', a.district, 'level', a.level);
}
function summary() {
  console.log('splash at', splashAt, 'ms; first download bytes (content-length before the splash, archive + page + engine):', firstBytes);
  console.log('last archive response at', lastArchiveAt, 'ms; first packs request at', reqs.length ? reqs[0].t : '-', 'ms');
  const m = reqs.filter(r => r.url.startsWith('music/'));
  console.log('packs requests:', reqs.length, '(music', m.length + ', before the splash:', reqs.filter(r => r.before_splash).length + ')', 'music bytes:', musicBytes, 'from the service worker:', fromSW);
  console.log('first requests:', reqs.slice(0, 10).map(r => r.t + 'ms ' + r.url.replace(/\?v=.*/, '')).join(' | '));
  console.log('errors:', errors.length); errors.slice(0, 8).forEach(e => console.log('  ', e.slice(0, 300)));
}

if (scenario === 'fresh') {
  delayPacks = 1500;
  await open();
  await step('level1', async () => {
    await onScreen('level'); await sleep(4000);
    const a = await audio(); console.log('level 1:', brief(a)); console.log('rms of the first district music:', await loud(2000));
    await shot('music_fresh_level1');
  });
  await step('town', async () => { await command('goto town'); await onScreen('town'); await sleep(2000); console.log('town:', brief(await audio())); });
  await step('packs', async () => { await sleep(12000); const p = await packs(); console.log('packs', JSON.stringify({ ...p, log: (p.log || []).slice(0, 14) })); });
} else if (scenario === 'advance') {
  delayPacks = Number(process.env.DELAY || 3000);
  await open();
  await step('setup', async () => { await onScreen('level'); await command('lang ru'); await toDistrict('jazz', 21); });
  await step('town', async () => {
    await command('music cafe all'); await sleep(1500); // the full song of the first district: audible, so the meter shows it going on while the next theme comes
    const before = await audio(); console.log('before the town of district 2:', brief(before));
    await command('goto town'); await onScreen('town'); await sleep(1200); await command('close');
    for (let i = 0; i < 40; i++) {
      const a = await audio();
      console.log(' t+' + i + ' ' + brief(a));
      if (a.district === 'jazz' && a.playing && !a.waiting) break;
      if (i === 2) await shot('music_adv_waiting');
      await sleep(1000);
    }
    await sleep(1500); const a = await audio();
    console.log('after the start:', brief(a), 'rms', await loud(2000), '(a theme with no task built has every stem muted: silent by design)');
    await command('music jazz all'); await sleep(1200); // the full song: every task stem, so the meter has something to read
    console.log('full song:', brief(await audio()), 'rms', await loud(2000));
    console.log('layers', JSON.stringify(a.layers), 'clock', a.clock);
    // the data stays in the engine for good: a track that went away and comes back starts again with no new request, at full level
    const jazzReqs = () => reqs.filter(r => r.url.startsWith('music/jazz/')).length, n0 = jazzReqs();
    await command('music cafe all'); await sleep(3500);
    console.log('back to the first district:', brief(await audio()), 'rms', await loud(1500));
    await command('music jazz all'); await sleep(3500);
    console.log('jazz again (data already installed):', brief(await audio()), 'rms', await loud(2000), 'new jazz requests:', jazzReqs() - n0);
    await shot('music_adv_started');
  });
  await step('packs', async () => { const p = await packs(); console.log('packs', JSON.stringify({ ...p, log: (p.log || []).slice(0, 24) })); });
} else if (scenario === 'blocked') {
  blockPacks = true;
  await open();
  await step('setup', async () => { await onScreen('level'); await command('lang ru'); await toDistrict('jazz', 21); });
  await step('town', async () => { await command('goto town'); await onScreen('town'); await sleep(9000); await command('close'); await sleep(600); console.log('blocked town:', brief(await audio())); await shot('music_blk_town'); });
  await step('level', async () => {
    await command('goto level 21'); await onScreen('level'); await sleep(2500);
    const r = await command('autoplay 3'); console.log('autoplay', JSON.stringify(r.result).slice(0, 160)); await sleep(5000);
    const w = await command('win'); console.log('win', JSON.stringify(w.result).slice(0, 160)); await sleep(4000);
    console.log('blocked level:', brief(await audio())); await shot('music_blk_level');
  });
  await step('packs', async () => { const p = await packs(); console.log('packs', JSON.stringify({ ...p, log: (p.log || []).slice(0, 6) })); });
} else if (scenario === 'recover') {
  blockPacks = true;
  await open();
  await step('setup', async () => { await onScreen('level'); await toDistrict('jazz', 21); });
  await step('town', async () => {
    await command('goto town'); await onScreen('town'); await sleep(8000); await command('close');
    console.log('offline:', brief(await audio()));
    blockPacks = false; const t = Date.now();
    await waitFor(s => s.app.audio.district === 'jazz' && s.app.audio.playing && !s.app.audio.waiting, 'the theme after the link came back', 240000);
    console.log('the theme started after', Date.now() - t, 'ms:', brief(await audio())); console.log('rms', await loud(2000));
  });
} else if (scenario === 'jukebox') {
  delayPacks = Number(process.env.DELAY || 2500);
  await open();
  await step('setup', async () => { await onScreen('level'); await command('lang ru'); await command('goto town'); await onScreen('town'); await sleep(2000); await command('close'); });
  await step('pick', async () => {
    console.log('before:', brief(await audio()));
    await command('open jukebox'); await sleep(1500);
    const r = await command('song ' + (process.env.SONG || 'salon_morning') + ''); console.log('song', JSON.stringify(r.result).slice(0, 160));
    for (let i = 0; i < 30; i++) {
      const a = await audio(); const ui = (await app()).ui.jukebox;
      console.log(' t+' + i + ' ' + brief(a) + ' ui.loading=' + (ui && ui.loading));
      if (i === 1) await shot('music_juke_loading');
      if (a.song === (process.env.SONG || 'salon_morning') && a.playing && !a.waiting) break;
      await sleep(1000);
    }
    await sleep(1500); await shot('music_juke_playing'); console.log('rms', await loud(2000), brief(await audio()));
  });
} else if (scenario === 'sw') {
  await open();
  await step('setup', async () => { await onScreen('level'); await toDistrict('jazz', 21); await command('goto town'); await onScreen('town');
    await waitFor(s => s.app.audio.district === 'jazz' && s.app.audio.playing, 'theme', 180000); await sleep(8000); });
  const first = reqs.filter(r => r.url.startsWith('music/')).length;
  console.log('first visit: music requests', first, 'service worker network requests', swNet);
  console.log('--- second visit (same browser profile)');
  reqs.length = 0; fromSW = 0; musicBytes = 0; swNet = 0;
  await page.close();
  await open();
  await step('second', async () => { await sleep(6000); await onScreen('level').catch(() => {}); await toDistrict('jazz', 21); await command('goto town'); await onScreen('town');
    await waitFor(s => s.app.audio.district === 'jazz' && s.app.audio.playing, 'theme again', 60000); await sleep(3000); console.log('second visit:', brief(await audio())); });
  console.log('second visit: music requests', reqs.filter(r => r.url.startsWith('music/')).length, 'answered by the service worker', fromSW, 'service worker network requests', swNet);
} else if (scenario === 'replay') {
  await open();
  await step('replay', async () => {
    await onScreen('level'); await command('goto town'); await onScreen('town'); await sleep(2500); await command('close');
    await command('music cafe all'); await sleep(1500);
    const a0 = await audio(); console.log('first start:', brief(a0), 'rms', await loud(2500));
    await command('music_stop'); await sleep(3000); console.log('stopped:', brief(await audio()), 'rms', await loud(1000));
    await command('music cafe all'); await sleep(1500); const a1 = await audio(); console.log('second start:', brief(a1), 'rms', await loud(2500));
    await command('music_stop'); await sleep(3000);
    await command('music cafe all'); await sleep(1500); console.log('third start:', brief(await audio()), 'rms', await loud(2500));
  });
}
summary();
await browser.close();
