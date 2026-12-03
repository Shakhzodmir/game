// The game must always open, and open with no connection after one visit (web/packs_sw.js). This script drives a REAL
// Chrome with a persistent profile (the service worker and its stores survive between the steps, as for a player) against
// the preview of the real site, or against a local copy of a build served with a delay and a cut-off switch.
//
//   against the preview on GitHub Pages (after the site-preview branch was pushed and published):
//     PLAYWRIGHT=/path/to/playwright-core/index.js node tools/qa/offline_site_check.mjs \
//         --url https://shakhzodmir.github.io/game/preview/ --profile /tmp/glow-prof --out /tmp/glow-out
//   against a local build (tools/build_web.sh) behind a server with 100-400 ms per response:
//     node tools/qa/offline_site_check.mjs --serve dist/GLOW --latency 100-400 --profile /tmp/glow-prof --out /tmp/glow-out
//
// Options: --at preview|root (local: where the page is opened, default preview), --root <dir> (local: what /game/ holds
// while the page is opened at /game/preview/; default the same build), --only first,second,... , --latency lo-hi (ms),
// --rate <KB/s> (local: a slow link, so the first visit lasts a minute and the keep step runs during it),
// --upgrade-from <dir> (local, with --at root: the build the players have now, e.g. the live one; chain E "upgrade" switches the
// site to the --serve build in the middle of a profile that has the old worker, a filled glow-packs-1 and a partial glow-shell-1),
// --alive <seconds> (how long a start may take, default 120), --keep <seconds> (how long to wait for the worker to keep the
// files, default 240). Env: PLAYWRIGHT (path of playwright-core/index.js), CHANNEL (default chrome).
// Steps (each one on a persistent profile; chains A, B and C use separate profiles):
//   A first      first visit; wait until the worker holds the whole build
//     second     second visit opens, from the worker, almost nothing downloaded
//     third      third visit, the same
//     restart    a visit during which the browser stops the worker in the middle of the load (the CDP stopAllWorkers)
//     offline    no connection: the game still opens
//     release    (local only) one script changed, every ETag new, as at a release: only that file is downloaded;
//                then offline again
//   B race       first visit, then reloads while the worker is still keeping the files (the race that broke the site),
//                everything opens; then offline opens
//   C broken     a profile with a half-filled / corrupt store (the one the broken release left, and a corrupt new one):
//                the game opens on the FIRST try, then offline opens
//   E upgrade    (optional: --only upgrade --at root --upgrade-from <old build>) what every existing player takes on release day:
//                the old worker is registered, packs are downloaded, a partial glow-shell-1 is there; the site switches to the new
//                build; the next visit opens first try, the new worker keeps the build, glow-shell-1 goes, glow-packs-1 keeps its files
//   D withroot   (optional, add it to --only) the player has the game at /game/ with its own worker: the preview still opens
// Exit code 1 when a step fails or a Lua error appears.
import fs from 'fs';
import os from 'os';
import path from 'path';
import zlib from 'zlib';
import crypto from 'crypto';
import { pathToFileURL, fileURLToPath } from 'url';

const argv = process.argv.slice(2);
const opt = (name, def) => { const i = argv.indexOf('--' + name); return i >= 0 ? (argv[i + 1] && !argv[i + 1].startsWith('--') ? argv[i + 1] : true) : def; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const pw = process.env.PLAYWRIGHT ? await import(pathToFileURL(process.env.PLAYWRIGHT).href) : await import('playwright-core');
const chromium = pw.chromium || pw.default.chromium;
const here = path.dirname(fileURLToPath(import.meta.url));

const profileRoot = path.resolve(String(opt('profile', path.join(os.tmpdir(), 'glow-offline-profile'))));
const outDir = path.resolve(String(opt('out', path.join(os.tmpdir(), 'glow-offline-out'))));
const ALIVE_S = Number(opt('alive', 120));
const KEEP_S = Number(opt('keep', 240));
const only = opt('only', null) ? String(opt('only')).split(',') : ['first', 'second', 'third', 'restart', 'offline', 'release', 'race', 'broken'];
const latency = String(opt('latency', '0-0')).split('-').map(Number);
const rate = Number(opt('rate', 0)) * 1024;      // KB/s of the local server (0: as fast as the machine)
fs.mkdirSync(outDir, { recursive: true });

// ---- where the game is ------------------------------------------------------------------------------------------
let site = null, base, rootBase, workDir = null;
if (opt('serve', null)) {
	const { startSite } = await import(pathToFileURL(path.join(here, 'site_server.mjs')).href);
	// a private copy: the "release" step edits files
	workDir = fs.mkdtempSync(path.join(os.tmpdir(), 'glow-site-'));
	// --upgrade-from <dir>: the site starts as that (older) build, chain E then switches it to the --serve build
	fs.cpSync(path.resolve(String(opt('upgrade-from', opt('serve')))), path.join(workDir, 'bundle'), { recursive: true });
	const rootDir = opt('root', null) ? path.resolve(String(opt('root'))) : path.join(workDir, 'bundle');
	site = await startSite({ mounts: [['/game/preview/', path.join(workDir, 'bundle')], ['/game/', rootDir]], latency, rate });
	rootBase = site.url + '/game/';
	base = opt('at', 'preview') === 'root' ? rootBase : rootBase + 'preview/';
} else if (opt('url', null)) {
	base = String(opt('url')).replace(/\/?$/, '/');
	rootBase = base.replace(/preview\/$/, '');
} else {
	console.error('give --url <address of the game> or --serve <build dir>; see the head of this file');
	process.exit(2);
}
const atPreview = /\/preview\/$/.test(base);
const origin = new URL(base).origin;

// ---- the screen: is the game really on it? (a PNG read without libraries) ----------------------------------------
function look(png) {
	let o = 8, w = 0, h = 0, depth = 0, ct = 0, il = 0;
	const idat = [];
	while (o < png.length) {
		const len = png.readUInt32BE(o), type = png.toString('latin1', o + 4, o + 8);
		if (type === 'IHDR') { w = png.readUInt32BE(o + 8); h = png.readUInt32BE(o + 12); depth = png[o + 16]; ct = png[o + 17]; il = png[o + 20]; }
		else if (type === 'IDAT') idat.push(png.subarray(o + 8, o + 8 + len));
		o += 12 + len;
	}
	const bpp = ct === 6 ? 4 : ct === 2 ? 3 : 0;
	if (!bpp || depth !== 8 || il) return { colors: 0, other: 0 };
	const raw = zlib.inflateSync(Buffer.concat(idat)), stride = w * bpp, px = Buffer.alloc(h * stride);
	for (let y = 0; y < h; y++) {
		const f = raw[y * (stride + 1)], r0 = y * (stride + 1) + 1, p0 = y * stride;
		for (let x = 0; x < stride; x++) {
			const a = x >= bpp ? px[p0 + x - bpp] : 0, b = y ? px[p0 - stride + x] : 0, c = x >= bpp && y ? px[p0 - stride + x - bpp] : 0;
			let v = raw[r0 + x];
			if (f === 1) v += a; else if (f === 2) v += b; else if (f === 3) v += (a + b) >> 1;
			else if (f === 4) { const pp = a + b - c, pa = Math.abs(pp - a), pb = Math.abs(pp - b), pc = Math.abs(pp - c); v += pa <= pb && pa <= pc ? a : pb <= pc ? b : c; }
			px[p0 + x] = v & 255;
		}
	}
	const seen = new Set();
	let n = 0, other = 0;
	for (let y = 0; y < h; y += 6) for (let x = 0; x < w; x += 6) {
		const i = y * stride + x * bpp, r = px[i], g = px[i + 1], b = px[i + 2];
		seen.add((r >> 4) << 8 | (g >> 4) << 4 | (b >> 4));
		n++;
		if (Math.abs(r - 0x7B) + Math.abs(g - 0x5C) + Math.abs(b - 0xE0) > 40 && r + g + b > 30) other++;
	}
	return { colors: seen.size, other: other / n };
}
const isGame = (v) => v.colors >= 25 && v.other >= 0.25;
// The page of the loader (a blue gradient and a pink bar) looks like a game screen to a picture check. The engine has started
// when the wasm runs (Module.calledRun) and Defold's loader has taken its progress bar away (it does that just before main).
const engineUp = (page) => page.evaluate(() => typeof Module !== 'undefined' && Module.calledRun === true && !document.getElementById('defold-progress')).catch(() => false);

// ---- one browser on a profile ------------------------------------------------------------------------------------
const LUA_ERR = /lua error|stack traceback|ERROR:SCRIPT|attempt to (index|call|compare|perform|concatenate)/i;
async function openProfile(name, fresh = false) {
	const dir = path.join(profileRoot, name);
	if (fresh) fs.rmSync(dir, { recursive: true, force: true });
	const ctx = await chromium.launchPersistentContext(dir, {
		channel: process.env.CHANNEL || 'chrome', viewport: { width: 540, height: 960 },
		args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'],
	});
	const rec = { errors: [], net: { bytes: 0, count: 0, by: {} }, failed: [], swLog: [] };
	ctx.on('console', (m) => { const t = m.text(); if (LUA_ERR.test(t)) rec.errors.push(t.slice(0, 200)); if (/SWERR|glow-sw/.test(t)) rec.swLog.push(t.slice(0, 300)); });
	ctx.on('weberror', (e) => rec.errors.push('pageerror ' + String(e.error().message).slice(0, 200)));
	ctx.on('requestfailed', (r) => rec.failed.push(r.url().slice(-70) + ' ' + ((r.failure() || {}).errorText || '')));
	ctx.on('requestfinished', async (r) => {
		try {
			const s = await r.sizes();
			const b = s.responseBodySize + s.responseHeadersSize, u = new URL(r.url());
			const k = u.pathname.includes('/archive/') ? 'archive' : u.pathname.includes('/packs/') ? 'packs' : 'other';
			rec.net.bytes += b; rec.net.count++; rec.net.by[k] = (rec.net.by[k] || 0) + b;
		} catch (e) { /* the page went away */ }
	});
	const page = ctx.pages()[0] || await ctx.newPage();
	return { ctx, page, rec, dir };
}

async function swStatus(page) {
	return page.evaluate(async () => {
		try {
			// the registration of the folder of this page (serviceWorker.ready may be a registration above it)
			let reg = null;
			for (let i = 0; i < 20 && !(reg && reg.active); i++) { reg = await navigator.serviceWorker.getRegistration(location.href); if (!(reg && reg.active)) await new Promise((r) => setTimeout(r, 400)); }
			if (!reg || !reg.active) return { none: true };
			return await new Promise((res) => {
				const ch = new MessageChannel();
				const t = setTimeout(() => res({ timeout: true }), 4000);
				ch.port1.onmessage = (ev) => { clearTimeout(t); res(ev.data); };
				reg.active.postMessage({ type: 'glow-status' }, [ch.port2]);
			});
		} catch (e) { return { error: String(e) }; }
	}).catch((e) => ({ error: String(e).slice(0, 100) }));
}

const results = [];
function serverBytes() {
	if (!site) return null;
	const log = site.take();
	const by = {};
	let total = 0, refused = 0;
	for (const r of log) {
		const k = r.path.includes('/archive/') ? 'archive' : r.path.includes('/packs/') ? 'packs' : 'other';
		by[k] = (by[k] || 0) + r.bytes; total += r.bytes; if (r.refused) refused++;
	}
	return { total, by, requests: log.length, refused, files: log.filter((r) => r.bytes > 0 || r.status === 304).map((r) => r.path.replace(/^.*\/game\/(preview\/)?/, '')) };
}
function mb(n) { return (n / 1e6).toFixed(2) + ' MB'; }

// open the game page and wait until the game is on the screen
async function visit(h, name, { expectSW = false, keepOnline = true } = {}) {
	const t0 = Date.now();
	const res = { name, ok: false, notes: [] };
	if (site) site.take();
	h.rec.net = { bytes: 0, count: 0, by: {} }; h.rec.failed = []; h.rec.swLog = [];
	const errs0 = h.rec.errors.length;
	try {
		const r = await h.page.goto(base, { waitUntil: 'domcontentloaded', timeout: 60000 });
		res.status = r && r.status();
		res.fromSW = !!(r && r.fromServiceWorker());
		res.navMs = Date.now() - t0;
	} catch (e) {
		res.notes.push('NAVIGATION FAILED: ' + String(e.message).split('\n')[0]);
		res.navFailed = true;
	}
	if (!res.navFailed && res.status === 200) {
		let seen = null;
		const until = Date.now() + ALIVE_S * 1000;
		while (Date.now() < until) {
			await sleep(2000);
			if (!(await engineUp(h.page))) continue;
			if (res.engineMs === undefined) res.engineMs = Date.now() - t0;
			try { seen = look(await h.page.screenshot({ type: 'png' })); } catch (e) { seen = null; }
			if (seen && isGame(seen)) { res.aliveMs = Date.now() - t0; break; }
		}
		res.look = seen;
		res.ok = res.aliveMs !== undefined;
		if (!res.ok) res.notes.push(res.engineMs === undefined ? 'the engine did not start within ' + ALIVE_S + ' s (the loader never finished)' : 'the engine started but the game is not on the screen');
		try { await h.page.screenshot({ path: path.join(outDir, name.replace(/\W+/g, '_') + '.png') }); } catch (e) { /* nothing */ }
	} else if (!res.navFailed) res.notes.push('status ' + res.status);
	res.controlled = await h.page.evaluate(() => !!(navigator.serviceWorker && navigator.serviceWorker.controller)).catch(() => null);
	res.luaErrors = h.rec.errors.slice(errs0);
	res.swLog = h.rec.swLog.slice();
	res.browserBytes = h.rec.net.bytes;
	res.browserBy = { ...h.rec.net.by };
	res.refusedInBrowser = h.rec.failed.length;
	res.server = serverBytes();
	if (expectSW && !res.fromSW) { res.ok = false; res.notes.push('the page did not come from the worker'); }
	return res;
}

// wait until the worker says it holds the whole build; an old worker has no status: wait a fixed time
async function waitKept(h, label) {
	const until = Date.now() + KEEP_S * 1000;
	let st = null, polls = 0;
	while (Date.now() < until) {
		st = await swStatus(h.page);
		polls++;
		if (st && st.timeout) { await sleep(60000); return { legacy: true }; }
		if (st && st.keep === 'done' && st.shell && st.shell.complete) return st;
		await sleep(2500);
	}
	return { late: true, status: st };
}

function show(r) {
	const srv = r.server ? ' | server sent ' + mb(r.server.total) + ' in ' + r.server.requests + ' requests (' + Object.entries(r.server.by).map(([k, v]) => k + ' ' + mb(v)).join(', ') + ')' + (r.server.refused ? ', refused ' + r.server.refused : '') : '';
	console.log((r.ok ? 'PASS ' : 'FAIL ') + r.name + ': ' + (r.navFailed ? 'navigation failed' : 'status ' + r.status + (r.fromSW ? ', from the worker' : ', from the network')) +
		(r.aliveMs ? ', engine up after ' + ((r.engineMs || 0) / 1000).toFixed(1) + ' s, game on screen after ' + (r.aliveMs / 1000).toFixed(1) + ' s' : '') + ' | browser saw ' + mb(r.browserBytes || 0) + srv +
		(r.luaErrors && r.luaErrors.length ? ' | LUA ERRORS ' + r.luaErrors.length : '') + (r.notes.length ? ' | ' + r.notes.join('; ') : ''));
	if (r.swLog && r.swLog.length) console.log('     worker console: ' + r.swLog.slice(0, 4).join(' || '));
	if (r.retried && r.retried.length) console.log('     WARNING: a write failed first and was repaired by the worker (delete and write again): ' + r.retried.slice(0, 3).join(' || '));
	if (r.swErrors && r.swErrors.length) console.log('     swallowed by the worker (not fatal): ' + r.swErrors.slice(0, 3).join(' || '));
	results.push(r);
}
async function noteStatus(h, r) {
	const st = await swStatus(h.page);
	r.worker = st;
	if (st && st.errors && st.errors.length) r.swErrors = st.errors;
	if (st && st.retried && st.retried.length) r.retried = st.retried;
	if (st && st.timeout) r.notes.push('the worker has no status call (an older worker)');
}
async function goOffline(h, off) {
	await h.ctx.setOffline(off);
	if (site && !process.env.NO_CUT) site.setDown(off);      // NO_CUT=1: only the browser's own offline switch (as against a real site)
}

function release(workDirBundle) {
	// the next release: one script differs, and every file gets a new ETag (new mtime), as on GitHub Pages
	const f = path.join(workDirBundle, 'glow_auth.js');
	fs.appendFileSync(f, '\n// release marker ' + Date.now() + '\n');
	const sj = path.join(workDirBundle, 'shell.json');
	const list = JSON.parse(fs.readFileSync(sj, 'utf8'));
	list.files['glow_auth.js'] = crypto.createHash('sha1').update(fs.readFileSync(f)).digest('hex');
	list.build = crypto.createHash('sha1').update(JSON.stringify(list.files, Object.keys(list.files).sort())).digest('hex');
	fs.writeFileSync(sj, JSON.stringify(list));
	const walk = (d) => fs.readdirSync(d, { withFileTypes: true }).forEach((e) => {
		const p = path.join(d, e.name);
		if (e.isDirectory()) { if (e.name !== 'packs') walk(p); } else { const t = new Date(Date.now() + 1000); fs.utimesSync(p, t, t); }
	});
	walk(workDirBundle);
}

// ---- chain A: the ordinary life of a player ---------------------------------------------------------------------
async function chainA() {
	console.log('\n== chain A: first, second, third, offline, release');
	const h = await openProfile('A', true);
	try {
		if (only.includes('first')) {
			const r = await visit(h, 'A1 first visit');
			const kept = r.ok ? await waitKept(h) : null;
			if (kept) { r.kept = kept.late ? 'NOT within ' + KEEP_S + ' s' : kept.legacy ? 'unknown (old worker)' : 'yes'; if (kept.late) { r.ok = false; r.notes.push('the worker did not hold the whole build in ' + KEEP_S + ' s'); } }
			r.keepServer = serverBytes();
			if (r.keepServer) r.notes.push('then, while the worker kept the files: +' + mb(r.keepServer.total) + ' in ' + r.keepServer.requests + ' requests');
			await noteStatus(h, r);
			show(r);
		}
		for (const [id, label] of [['second', 'A2 second visit'], ['third', 'A3 third visit']]) {
			if (!only.includes(id)) continue;
			const r = await visit(h, label, { expectSW: true });
			if (r.server && r.server.by.archive) { r.ok = false; r.notes.push('the archive was downloaded again: ' + mb(r.server.by.archive)); }
			await noteStatus(h, r);
			show(r);
			await sleep(3000);
		}
		if (only.includes('restart')) {
			// the browser stops the worker in the middle of a page load (it may at any time): the build the page started with is
			// remembered in the store, the rest of the load is served from the same build
			const cdp = await h.ctx.newCDPSession(h.page);
			await cdp.send('ServiceWorker.enable');
			const timer = setTimeout(() => cdp.send('ServiceWorker.stopAllWorkers').catch(() => {}), 700);
			const r = await visit(h, 'A3b visit with the worker stopped in the middle of the load', { expectSW: true });
			clearTimeout(timer);
			await noteStatus(h, r);
			show(r);
			await sleep(2000);
		}
		if (only.includes('offline')) {
			await goOffline(h, true);
			const r = await visit(h, 'A4 offline visit', { expectSW: true });
			await noteStatus(h, r);
			show(r);
			await goOffline(h, false);
		}
		if (only.includes('release')) {
			if (!site) console.log('SKIP A5 release: needs --serve (it edits files)');
			else {
				release(path.join(workDir, 'bundle'));
				const r = await visit(h, 'A5 first visit after a release (one script changed)', { expectSW: true });
				const files = (r.server && r.server.files) || [];
				const big = r.server && r.server.total > 400000;
				if (big) { r.ok = false; r.notes.push('a release that changed one script downloaded ' + mb(r.server.total)); }
				const runs = await h.page.evaluate(async () => (await (await fetch('glow_auth.js')).text()).includes('release marker')).catch(() => false);
				if (!runs) { r.ok = false; r.notes.push('the page does not run the new script'); }
				r.notes.push('files fetched: ' + files.filter((f) => !f.startsWith('packs/')).join(', '));
				await noteStatus(h, r);
				show(r);
				await sleep(40000);
				await goOffline(h, true);
				const r2 = await visit(h, 'A6 offline again, after the release', { expectSW: true });
				show(r2);
				await goOffline(h, false);
			}
		}
	} finally { await goOffline(h, false).catch(() => {}); await h.ctx.close().catch(() => {}); }
}

// ---- chain B: reloads while the worker is still keeping the files ---------------------------------------------------
async function chainB() {
	console.log('\n== chain B: reloads in the middle of the keep step (the race that broke the live site)');
	const h = await openProfile('B', true);
	try {
		// the first visit is NOT waited for: the page asks the worker to keep the files 30 s after its start, which on a
		// slow link is while the game is still downloading, and a player reloads or comes back in that time
		const t0 = Date.now();
		const first = { name: 'B1 first visit (not waited for)', ok: false, notes: [] };
		if (site) site.take();
		try {
			const r = await h.page.goto(base, { waitUntil: 'domcontentloaded', timeout: 60000 });
			first.ok = !!r && r.status() === 200;
			first.status = r && r.status();
		} catch (e) { first.notes.push('NAVIGATION FAILED: ' + String(e.message).split('\n')[0]); first.navFailed = true; }
		first.browserBytes = 0; first.luaErrors = [];
		show(first);
		let running = false, st = null, legacy = false;
		while (Date.now() - t0 < 120000) {
			if (Date.now() - t0 > 29000) {
				st = await swStatus(h.page);
				if (st && st.keep === 'running') { running = true; break; }
				if (st && st.timeout) { legacy = true; await sleep(Math.max(0, 33000 - (Date.now() - t0))); break; }
				if (st && st.keep === 'done') break;
			}
			await sleep(300);
		}
		console.log('     after ' + ((Date.now() - t0) / 1000).toFixed(0) + ' s the keep step is ' + (running ? 'running now' : legacy ? 'assumed running (an old worker has no status)' : 'not running (done already?)') + ': reloading');
		let r;
		for (let i = 1; i <= 3; i++) {
			r = await visit(h, 'B' + (i + 1) + ' reload ' + i + ' during the keep step', {});
			await noteStatus(h, r);
			show(r);
			if (i < 3) await sleep(i === 1 ? 300 : 4000);
		}
		const kept = await waitKept(h);
		console.log('     after the reloads the worker holds the build: ' + (kept.late ? 'NO' : kept.legacy ? 'unknown (old worker)' : 'yes'));
		await goOffline(h, true);
		r = await visit(h, 'B5 offline visit after the race', { expectSW: true });
		if (kept.late) { r.ok = false; r.notes.push('the build was not held after the reloads'); }
		show(r);
		await goOffline(h, false);
	} finally { await goOffline(h, false).catch(() => {}); await h.ctx.close().catch(() => {}); }
}

// ---- chain C: a store the broken release left (and a corrupt new one) -----------------------------------------------
async function chainC() {
	console.log('\n== chain C: a half-filled / corrupt store from the broken release');
	const h = await openProfile('C', true);
	try {
		// a page of the site that does not start the game. The stores the broken release left are there BEFORE the new worker
		// arrives (it deletes the old ones when it activates); the corrupt store under the NEW name is made once it is active
		await h.page.goto(base + 'privacy.html', { waitUntil: 'domcontentloaded', timeout: 60000 });
		const scope = base;
		const scopePath = new URL(base).pathname;
		const old = await h.page.evaluate(async ({ scope, scopePath }) => {
			const j = (o) => new Response(typeof o === 'string' ? o : JSON.stringify(o), { headers: { 'Content-Type': 'application/json' } });
			// what the broken release left under its own name (and, for a preview, the same under the preview's name): a list that is
			// not complete, an order that names it, half of a file
			for (const name of ['glow-shell-1', 'glow-shell-1@/game/preview/']) {
				const c = await caches.open(name);
				await c.put(scope + '__shell/aaaa', j({ v: 1, build: 'aaaa', files: { 'index.html': 'deadbeef', 'GLOW.wasm': 'cafebabe' } }));
				await c.put(scope + '__shell/order', j(['aaaa']));
				await c.put(scope + '__file/index.html?sha=deadbeef', new Response('<html>half a page', { headers: { 'Content-Type': 'text/html' } }));
			}
			return (await caches.keys()).join(', ');
		}, { scope, scopePath }).catch((e) => 'could not spoil: ' + e.message);
		await h.page.evaluate(() => navigator.serviceWorker.register('packs_sw.js'));
		const st0 = await swStatus(h.page);
		const names = (st0 && st0.names) || { shell: 'glow-shell-2' };
		const spoil = await h.page.evaluate(async ({ scope, shellName }) => {
			const j = (o) => new Response(typeof o === 'string' ? o : JSON.stringify(o), { headers: { 'Content-Type': 'application/json' } });
			// a corrupt store under the NEW name: an order that is not JSON, a list without files, a file whose bytes do not match its hash
			const cur = await caches.open(shellName);
			await cur.put(scope + '__shell/order', j('{not json'));
			await cur.put(scope + '__shell/bbbb', j({ v: 1, build: 'bbbb' }));
			await cur.put(scope + '__shell/cccc', j({ v: 1, build: 'cccc', files: { 'index.html': 'f00dfeed' } }));
			await cur.put(scope + '__file/index.html?sha=f00dfeed', new Response('<html>this is not the page', { headers: { 'Content-Type': 'text/html' } }));
			return shellName + ' holds garbage';
		}, { scope, shellName: names.shell }).catch((e) => 'could not spoil the new store: ' + e.message);
		console.log('     before the worker: ' + old + '; after it: ' + spoil);
		let r = await visit(h, 'C1 first visit with the spoiled store');
		const kept = r.ok ? await waitKept(h) : null;
		if (kept && kept.late) { r.ok = false; r.notes.push('the store did not heal in ' + KEEP_S + ' s'); }
		const left = await h.page.evaluate(async () => (await caches.keys())).catch(() => []);
		r.cacheNames = left;
		// the worker of a scope deletes the old shell stores of its OWN scope: the root worker glow-shell-1, a preview worker glow-shell-1@<its scope>
		const mine = atPreview ? 'glow-shell-1@/game/preview/' : 'glow-shell-1';
		const other = atPreview ? 'glow-shell-1' : 'glow-shell-1@' + '/game/preview/';
		if (left.includes(mine)) { r.ok = false; r.notes.push('the old shell store ' + mine + ' was not deleted by the worker of this scope'); }
		if (!left.includes(other)) { r.ok = false; r.notes.push('the worker of this scope deleted ' + other + ', which is another scope' + String.fromCharCode(39) + 's store'); }
		await noteStatus(h, r);
		show(r);
		await goOffline(h, true);
		r = await visit(h, 'C2 offline visit after healing', { expectSW: true });
		show(r);
		await goOffline(h, false);
	} finally { await goOffline(h, false).catch(() => {}); await h.ctx.close().catch(() => {}); }
}

// ---- chain E: the upgrade of a player who has the old worker -------------------------------------------------------------
async function chainE() {
	console.log('\n== chain E: the upgrade a returning player takes on release day (old worker, filled packs, partial glow-shell-1 -> the new build)');
	if (atPreview || !site || !opt('upgrade-from', null)) { console.log('SKIP E: needs --serve <new build> --upgrade-from <old build> --at root'); return; }
	const h = await openProfile('E', true);
	try {
		let r = await visit(h, 'E1 old build (what is live now), first visit');
		show(r);
		await sleep(35000);
		const before = await h.page.evaluate(async () => {
			const c = await caches.open('glow-shell-1');
			const j = (o) => new Response(JSON.stringify(o), { headers: { 'Content-Type': 'application/json' } });
			const scope = new URL('.', location.href).href;
			await c.put(scope + '__shell/aaaa', j({ v: 1, build: 'aaaa', files: { 'index.html': 'deadbeef' } }));
			await c.put(scope + '__shell/order', j(['aaaa']));
			const packs = await caches.open('glow-packs-1');
			return { packs: (await packs.keys()).length, names: await caches.keys() };
		});
		console.log('     before the release: glow-packs-1 holds ' + before.packs + ' files; stores: ' + before.names.join(', '));
		// the release: every file of the new build, with a new modification time (a new ETag)
		const bundle = path.join(workDir, 'bundle');
		fs.rmSync(bundle, { recursive: true, force: true });
		fs.cpSync(path.resolve(String(opt('serve'))), bundle, { recursive: true });
		const later = new Date(Date.now() + 2000);
		const walk = (d) => fs.readdirSync(d, { withFileTypes: true }).forEach((e) => { const q = path.join(d, e.name); if (e.isDirectory()) walk(q); else fs.utimesSync(q, later, later); });
		walk(bundle);
		r = await visit(h, 'E2 the release: first visit of a returning player');
		// the page asks its worker to keep the files 30 s after the start; the old worker does not answer the status call: keep asking
		let st = null;
		const until = Date.now() + KEEP_S * 1000;
		while (Date.now() < until) {
			st = await swStatus(h.page);
			if (st && st.keep === 'done' && st.shell && st.shell.complete) break;
			await sleep(3000);
		}
		const kept = !!(st && st.keep === 'done' && st.shell && st.shell.complete);
		if (!kept) { r.ok = false; r.notes.push('the new worker did not hold the whole build in ' + KEEP_S + ' s: ' + JSON.stringify(st)); }
		await noteStatus(h, r);
		const after = await h.page.evaluate(async () => { const o = {}; for (const n of await caches.keys()) o[n] = (await (await caches.open(n)).keys()).length; return o; });
		r.cachesAfter = after;
		if (after['glow-shell-1'] !== undefined) { r.ok = false; r.notes.push('glow-shell-1 is still there'); }
		if ((after['glow-packs-1'] || 0) < before.packs) { r.ok = false; r.notes.push('glow-packs-1 lost files: ' + before.packs + ' -> ' + after['glow-packs-1']); }
		r.notes.push('stores after: ' + JSON.stringify(after));
		show(r);
		r = await visit(h, 'E3 next visit comes from the new worker', { expectSW: true });
		const ctl = await h.page.evaluate(() => navigator.serviceWorker.controller && navigator.serviceWorker.controller.scriptURL).catch(() => null);
		const newPage = await h.page.evaluate(() => typeof window.glowOffline === 'object').catch(() => false);
		if (!newPage) { r.ok = false; r.notes.push('the page is still the OLD build (no glow_offline.js)'); }
		if (!ctl || !ctl.endsWith('/game/packs_sw.js')) { r.ok = false; r.notes.push('controlled by ' + ctl); }
		show(r);
		await goOffline(h, true);
		r = await visit(h, 'E4 offline visit after the upgrade', { expectSW: true });
		const newOffline = await h.page.evaluate(() => typeof window.glowOffline === 'object').catch(() => false);
		if (!newOffline) { r.ok = false; r.notes.push('the offline page is the OLD build'); }
		show(r);
		await goOffline(h, false);
	} finally { await goOffline(h, false).catch(() => {}); await h.ctx.close().catch(() => {}); }
}

// ---- chain D: the player also has the game at /game/ with its own worker --------------------------------------------
async function chainD() {
	console.log('\n== chain D: the root game (/game/) has its own worker; the preview must still open and the root must not be touched');
	if (!atPreview) { console.log('SKIP D: the page is not the preview'); return; }
	const h = await openProfile('D', true);
	try {
		const saved = base;
		base = rootBase;
		let r = await visit(h, 'D1 root game, first visit');
		show(r);
		await sleep(40000);
		const rootNames = await h.page.evaluate(async () => (await caches.keys())).catch(() => []);
		const rootKeys = await h.page.evaluate(async () => { const o = {}; for (const n of await caches.keys()) o[n] = (await (await caches.open(n)).keys()).length; return o; }).catch(() => ({}));
		base = saved;
		r = await visit(h, 'D2 preview opens while a root worker controls the scope above it');
		await sleep(35000);
		const st = await swStatus(h.page);
		r.worker = st;
		const scopePath = new URL(base).pathname;
		if (st && st.scope && st.scope !== scopePath) { r.ok = false; r.notes.push('the page was served by the worker of scope ' + st.scope + ', not the preview worker (' + scopePath + ')'); }
		if (st && st.names && st.names.shell && !st.names.shell.endsWith('@' + scopePath)) { r.ok = false; r.notes.push('the preview worker uses the store ' + st.names.shell + ' (not its own)'); }
		await noteStatus(h, r);
		show(r);
		r = await visit(h, 'D2b preview reload: served by the worker of the preview, not the one above it', { expectSW: true });
		const ctl = await h.page.evaluate(() => navigator.serviceWorker.controller && navigator.serviceWorker.controller.scriptURL).catch(() => null);
		if (!ctl || !ctl.endsWith(scopePath + 'packs_sw.js')) { r.ok = false; r.notes.push('the page is controlled by ' + ctl + ', not by the preview worker'); }
		r.rootCaches = rootNames;
		const after = await h.page.evaluate(async () => { const o = {}; for (const n of await caches.keys()) o[n] = (await (await caches.open(n)).keys()).map((k) => k.url); return o; }).catch(() => ({}));
		r.cachesAfter = Object.fromEntries(Object.entries(after).map(([k, v]) => [k, v.length]));
		for (const n of rootNames) if (!after[n]) { r.ok = false; r.notes.push('the preview removed the root cache ' + n); }
		// what the root game's stores hold of the preview (the worker of the root answers any /packs/...?v= it sees: report it)
		const previewPath = scopePath;
		const polluted = {};
		for (const n of Object.keys(after)) if (!n.includes('@')) polluted[n] = (after[n] || []).filter((u) => new URL(u).pathname.startsWith(previewPath)).length;
		r.rootStoresHoldPreviewKeys = polluted;
		r.notes.push('keys of the preview inside the stores of the root game: ' + JSON.stringify(polluted) + ' (root stores before: ' + JSON.stringify(rootKeys) + ')');
		for (const n of Object.keys(rootKeys)) if (n.startsWith('glow-shell') && (after[n] || []).length !== rootKeys[n]) { r.ok = false; r.notes.push('the preview changed the root shell store ' + n + ': ' + rootKeys[n] + ' -> ' + (after[n] || []).length); }
		show(r);
		base = rootBase;
		r = await visit(h, 'D3 root game opens again after the preview was used', { });
		show(r);
		base = saved;
	} finally { await h.ctx.close().catch(() => {}); }
}

try {
	console.log('page: ' + base + (site ? ' (local server, delay ' + latency.join('-') + ' ms, root /game/ ' + (opt('root', null) ? 'is another build' : 'is the same build') + ')' : ''));
	if (['first', 'second', 'third', 'restart', 'offline', 'release'].some((s) => only.includes(s))) await chainA();
	if (only.includes('race')) await chainB();
	if (only.includes('broken')) await chainC();
	if (only.includes('withroot')) await chainD();
	if (only.includes('upgrade')) await chainE();
} finally {
	if (site) await site.close();
}
const failed = results.filter((r) => !r.ok);
const lua = results.reduce((a, r) => a + (r.luaErrors ? r.luaErrors.length : 0), 0);
fs.writeFileSync(path.join(outDir, 'report.json'), JSON.stringify({ page: base, results }, null, 1));
console.log('\n' + results.length + ' steps, ' + failed.length + ' failed, Lua errors ' + lua + '; report ' + path.join(outDir, 'report.json'));
if (workDir) fs.rmSync(workDir, { recursive: true, force: true });
process.exit(failed.length || lua ? 1 : 0);
