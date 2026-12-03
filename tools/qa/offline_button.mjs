// The "Download the whole game" row in a REAL web build, end to end: settings window -> press -> percentage -> the link breaks
// ("No connection, try later") -> press again, it resumes -> "Downloaded" -> the packs store holds every file -> the game is
// opened with no connection and the row still says "Downloaded". Needs a DEBUG build (the QA bridge opens the window):
//   VARIANT=debug tools/build_web.sh
//   node tools/qa/offline_button.mjs --serve dist/GLOW --out /tmp/glow-button [--rate KB/s]
// Env: PLAYWRIGHT (path of playwright-core/index.js), CHANNEL (default chrome). Exit 1 when a step fails or a Lua error appears.
import fs from 'fs';
import os from 'os';
import path from 'path';
import { pathToFileURL, fileURLToPath } from 'url';

const argv = process.argv.slice(2);
const opt = (name, def) => { const i = argv.indexOf('--' + name); return i >= 0 ? (argv[i + 1] && !argv[i + 1].startsWith('--') ? argv[i + 1] : true) : def; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const pw = process.env.PLAYWRIGHT ? await import(pathToFileURL(process.env.PLAYWRIGHT).href) : await import('playwright-core');
const chromium = pw.chromium || pw.default.chromium;
const here = path.dirname(fileURLToPath(import.meta.url));
const outDir = path.resolve(String(opt('out', path.join(os.tmpdir(), 'glow-button-out'))));
const dir = opt('serve', null);
if (!dir) { console.error('usage: node tools/qa/offline_button.mjs --serve <debug build dir> --out <dir>'); process.exit(2); }
fs.mkdirSync(outDir, { recursive: true });
const { startSite } = await import(pathToFileURL(path.join(here, 'site_server.mjs')).href);
const site = await startSite({ mounts: [['/game/preview/', path.resolve(String(dir))], ['/game/', path.resolve(String(dir))]], latency: [20, 80], rate: Number(opt('rate', 0)) * 1024 });
const base = site.url + '/game/preview/';
const profile = path.join(os.tmpdir(), 'glow-button-profile');
fs.rmSync(profile, { recursive: true, force: true });
const ctx = await chromium.launchPersistentContext(profile, { channel: process.env.CHANNEL || 'chrome', viewport: { width: 540, height: 960 }, args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] });
const page = ctx.pages()[0] || await ctx.newPage();
const errors = [];
ctx.on('console', (m) => { const t = m.text(); if (/lua error|stack traceback|ERROR:SCRIPT|attempt to (index|call|compare|perform|concatenate)/i.test(t)) errors.push(t.slice(0, 200)); });
ctx.on('weberror', (e) => errors.push('pageerror ' + String(e.error().message).slice(0, 200)));
const results = [];
const check = (name, ok, detail) => { results.push({ name, ok: !!ok, detail }); console.log((ok ? 'PASS ' : 'FAIL ') + name + (detail ? ' :: ' + detail : '')); };

const state = () => page.evaluate(() => window.__glowState || null).catch(() => null);
async function waitFor(pred, what, timeout = 30000) {
	const t0 = Date.now();
	let s = null;
	while (Date.now() - t0 < timeout) { s = await state(); if (s && pred(s)) return s; await sleep(150); }
	throw new Error('timeout waiting for ' + what);
}
async function command(cmd) {
	const before = (await state())?.seq ?? 0;
	await page.evaluate((c) => { window.__glowCmd = c; }, cmd);
	return waitFor((s) => s.seq > before, 'command ' + cmd);
}
const engineUp = () => page.evaluate(() => typeof Module !== 'undefined' && Module.calledRun === true && !document.getElementById('defold-progress')).catch(() => false);
async function waitEngine(timeout = 120000) { const t0 = Date.now(); while (Date.now() - t0 < timeout) { if (await engineUp()) return; await sleep(500); } throw new Error('the engine did not start'); }
function toPage(lx, ly) {
	const vp = page.viewportSize(), s = Math.min(vp.width / 720, vp.height / 1280);
	return { x: (vp.width - 720 * s) / 2 + lx * s, y: vp.height - ((vp.height - 1280 * s) / 2 + ly * s) };
}
async function tapTarget(name) {
	const s = await state();
	const t = s.app.ui.popup_targets[name];
	const p = toPage(t.x, t.y);
	await page.mouse.move(p.x, p.y); await sleep(100); await page.mouse.down(); await sleep(250); await page.mouse.up();
}
const status = () => page.evaluate(() => (window.glowOffline ? glowOffline.status() : 'missing')).catch(() => 'error');
async function openSettings() {
	await waitFor((s) => s.app && s.app.screen && !s.app.transitioning, 'a screen', 60000);
	await command('goto town');                      // a new player starts in level 1; the settings window is a window of the town
	await waitFor((s) => s.app && s.app.screen === 'town' && !s.app.transitioning, 'the town', 60000);
	await command('close').catch(() => null);
	await command('open settings');
	await waitFor((s) => s.app.ui.popup === 'settings', 'the settings window');
	await waitFor((s) => s.app.ui.popup_targets && s.app.ui.popup_targets.offline, 'the download row', 15000);
	await sleep(1200);
}
async function shot(name) { await page.screenshot({ path: path.join(outDir, name + '.png') }); }
async function storeCount() {
	return page.evaluate(async () => {
		const names = (await caches.keys()).filter((n) => n.startsWith('glow-packs'));
		let n = 0;
		for (const name of names) n += (await (await caches.open(name)).keys()).length;
		return { names, n };
	});
}

try {
	await page.goto(base, { waitUntil: 'domcontentloaded' });
	await waitEngine();
	// the worker controls the page after its first activation; the row needs that
	for (let i = 0; i < 20 && !(await page.evaluate(() => !!navigator.serviceWorker.controller)); i++) await sleep(500);
	if (!(await page.evaluate(() => !!navigator.serviceWorker.controller))) { await page.reload({ waitUntil: 'domcontentloaded' }); await waitEngine(); }
	check('the worker controls the page', await page.evaluate(() => !!navigator.serviceWorker.controller));
	await openSettings();
	let s = await state();
	check('the download row is in the settings window of the web build', !!s.app.ui.popup_targets.offline);
	const st0 = await status();
	// (the game itself has already fetched the next district in the background: a few files are held)
	check('the page script reports "idle": something is still to download', /^idle;\d+;\d+;\d+;\d+$/.test(st0) && Number(st0.split(';')[1]) < Number(st0.split(';')[2]), st0);
	const total = Number(st0.split(';')[2]);
	await shot('button_1_idle');
	site.take();

	// press: it runs; at about 25 % the link breaks (the server answers 503 for every file)
	await tapTarget('offline');
	let at25 = null, failedSeen = null;
	const t0 = Date.now();
	while (Date.now() - t0 < 240000) {
		const st = await status(), parts = st.split(';');
		if (!at25 && parts[0] === 'running' && Number(parts[1]) >= Math.floor(total * 0.25)) {
			at25 = st; await shot('button_2_running'); site.block('/game/preview/packs/');
		}
		if (at25 && parts[0] === 'failed') { failedSeen = st; break; }
		await sleep(400);
	}
	check('the download runs and then, with the link broken, stops as "failed"', !!at25 && !!failedSeen, 'at25=' + at25 + ' failed=' + failedSeen);
	await sleep(2000);
	await shot('button_3_failed');
	const heldWhenFailed = Number((failedSeen || '0;0').split(';')[1]);
	site.block(null);
	site.take();

	// press again: it resumes where it stopped
	await tapTarget('offline');
	let done = null;
	const t1 = Date.now();
	while (Date.now() - t1 < 240000) { const st = await status(); if (st.startsWith('done;')) { done = st; break; } await sleep(500); }
	check('a new press resumes and the download ends as "done"', !!done, done || (await status()));
	const log = site.take();
	const packsRequests = log.filter((r) => r.path.includes('/packs/') && r.status === 200).length;
	check('the resume fetched only what was missing', packsRequests <= total - heldWhenFailed + 3 && packsRequests > 0, packsRequests + ' requests, ' + heldWhenFailed + ' of ' + total + ' were held');
	await sleep(1500);
	await shot('button_4_done');
	const sc = await storeCount();
	check('the packs store holds every file of the list', sc.n >= total, sc.n + ' of ' + total + ' in ' + sc.names.join(','));

	// no connection at all: the game opens, the row says "Downloaded"
	await ctx.setOffline(true); site.setDown(true);
	await page.reload({ waitUntil: 'domcontentloaded' });
	await waitEngine();
	await openSettings();
	const st5 = await status();
	check('with no connection the page still knows everything is downloaded', st5.startsWith('done;'), st5);
	await shot('button_5_offline_done');
	await ctx.setOffline(false); site.setDown(false);
} catch (e) {
	check('the run', false, String(e && e.message || e));
}
check('Lua errors: 0', errors.length === 0, errors.slice(0, 3).join(' | '));
fs.writeFileSync(path.join(outDir, 'button_report.json'), JSON.stringify({ results, errors }, null, 1));
await ctx.close().catch(() => {});
await site.close();
const bad = results.filter((r) => !r.ok).length;
console.log(results.length + ' checks, ' + bad + ' failed; screenshots and button_report.json in ' + outDir);
process.exit(bad ? 1 : 0);
