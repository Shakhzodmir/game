// Drives a debug HTML5 build through the QA bridge (client/qa_bridge.lua) in
// headless Chromium, checks the client foundation and saves screenshots.
//
//   python3 -m http.server 8765 -d dist/GLOW &
//   node tools/qa/web_screens.mjs http://localhost:8765/index.html docs/media
//   node tools/qa/web_screens.mjs http://localhost:8765/index.html /tmp --release   # a release build
//   node tools/qa/web_screens.mjs http://localhost:8765/index.html docs/media --ko-only # just the Korean screens
//
// Env: PLAYWRIGHT = path to the playwright module (default: "playwright").
// Exits with 1 when a check fails or the page logs a Lua error or a page error.
//
// Checks (debug): screens and real taps at 1x / 3x (DPR capped at 2), the first
// launch straight into level 1, the "Level N" button -> start window -> Play ->
// the attempt (client/flow.lua), toasts slide into view, a modal closes when
// its screen goes away, a stray fade cannot hang a transition, the notes
// contract (dedupe, 3 voices), tonal effects follow the district key, jukebox =
// task stems + party, a song picked in the jukebox stays (closing the window, a level,
// the way back, a reload) and the effects follow its key, the music resyncs after a
// stall, a failed save is retried and reported, saves and language survive a reload, window resizes
// re-layout without errors, the board plays on the real engine (autoplay,
// hold, the win with its final concert and results window with no effect left on the board, "Next level" ->
// start window -> Play, a lost level with the moves and defeat windows, record boxes on their plates and a
// refused swipe on one: the core says not_movable, no move is spent, the toast explains), the level chest
// (section 1b: a won chest waits in the meta; the results window offers it with "Open", the chest window pays it at
// "Collect" and only then do its unlimited lives start; a chest left unopened is offered again by the town, after
// the unlock gift of the level, and its time starts at "Collect" there; section 1c: in a crowded results window, where
// "Collect" lies over the big button ("To town" in a first win that points at the town, else "Next level"), a double
// tap on it does not press the button below), and no
// engine or game warning about something lost ("could not be found", "WARNING:
// tutorials|level") appears in the console.
// Every command the script sends exists in the bridge and every field it reads
// is published by the game: tests/client/qa_script_test.lua keeps them in step.
// Korean (section 4): town, shop, jukebox, settings, level and results in `lang ko`, every Hangul text checked for a
// missing glyph (width from `gui_bounds`, ink in the screenshot); snapshots client_*_ko.png.
// Release: the QA bridge is absent.

const pwPath = process.env.PLAYWRIGHT || 'playwright';
const pwModule = await import(pwPath);
const chromium = pwModule.chromium || pwModule.default.chromium; // a path to playwright/index.js gives the CommonJS exports as `default`

const url = process.argv[2] || 'http://localhost:8765/index.html';
const outDir = process.argv[3] || 'docs/media';
const releaseMode = process.argv.includes('--release');
const koOnly = process.argv.includes('--ko-only'); // only section 4 (Korean): a few minutes instead of ten
const roomsOnly = process.argv.includes('--rooms-only'); // only section 5 (rooms of the town)
const songbookOnly = process.argv.includes('--songbook-only'); // only section 6 (the songbook, WP-9)

const errors = [];
const consoleLines = [];
const report = [];

function sleep(ms) { return new Promise(r => setTimeout(r, ms)); }
function check(cond, what, detail) {
	report.push((cond ? 'ok   ' : 'FAIL ') + what + (detail !== undefined ? ' ' + JSON.stringify(detail) : ''));
	if (!cond) errors.push('check failed: ' + what + (detail !== undefined ? ' ' + JSON.stringify(detail) : ''));
}

async function state(page) {
	return page.evaluate(() => window.__glowState || null);
}

async function waitFor(page, pred, what, timeout = 20000) {
	const t0 = Date.now();
	let s = null;
	while (Date.now() - t0 < timeout) {
		s = await state(page);
		if (s && pred(s)) return s;
		await sleep(50);
	}
	throw new Error('timeout waiting for ' + what + '; last state: ' + JSON.stringify(s && s.app));
}

async function command(page, cmd, opts = {}) {
	const before = (await state(page))?.seq ?? 0;
	await page.evaluate(c => { window.__glowCmd = c; }, cmd);
	const s = await waitFor(page, st => st.seq > before, 'command ' + cmd);
	// opts.refused: the command is meant to be refused by the core ({ok: false, result: <reason>}), anything else is an error
	if (!s.result || (!s.result.ok && !opts.refused)) throw new Error('command failed: ' + cmd + ' -> ' + JSON.stringify(s.result));
	return s;
}

async function onScreen(page, name, timeout) {
	return waitFor(page, s => s.app && s.app.screen === name && !s.app.transitioning, 'screen ' + name, timeout);
}

// logical (720x1280, y up) -> page CSS pixels, same fit as client/layout.lua
async function logicalToPage(page, lx, ly) {
	const vp = page.viewportSize();
	const s = Math.min(vp.width / 720, vp.height / 1280);
	const ox = (vp.width - 720 * s) / 2, oy = (vp.height - 1280 * s) / 2;
	return { x: ox + lx * s, y: vp.height - (oy + ly * s) };
}

// a real tap: press, hold for several frames (software GL can be slow), release
async function tap(page, lx, ly) {
	const p = await logicalToPage(page, lx, ly);
	await page.mouse.move(p.x, p.y);
	await sleep(100);
	await page.mouse.down();
	await sleep(250);
	await page.mouse.up();
}

// Where the game says a button is (logical coordinates): the town's (app.ui.targets), the top window's
// (app.ui.popup_targets, where = 'popup') and the level screen's (app.ui.level.targets, where = 'level').
async function targetOf(page, name, where) {
	const s = await state(page);
	const ui = (s && s.app && s.app.ui) || {};
	const table = where === 'popup' ? ui.popup_targets : where === 'level' ? ui.level && ui.level.targets : ui.targets;
	const t = table && table[name];
	if (!t) throw new Error(`no ${where || 'screen'} tap target "${name}" (screen ${ui.screen}, window ${ui.popup})`);
	return t;
}

async function tapTarget(page, name, where) {
	const t = await targetOf(page, name, where);
	await tap(page, t.x, t.y);
}

// The town's "Level N" button opens the start window, Play there opens the attempt in the meta and the level
// screen (client/flow.lua): two real taps. Returns the state with the level on display.
async function startLevelFromTown(page) {
	await tapTarget(page, 'level');
	await waitFor(page, s => s.app.ui && s.app.ui.popup === 'start', 'the start window', 8000);
	// The window pops in (0.32 s of game time, a slow frame stretches it) and a tap that lands on a button that is
	// still moving is not a click: tap again while the start window is still open and nothing reacted.
	for (let attempt = 0; attempt < 3; attempt++) {
		await sleep(attempt === 0 ? 900 : 500);
		const open = await state(page);
		if (!open.app.ui || open.app.ui.popup !== 'start') break;
		await tapTarget(page, 'play', 'popup');
		try {
			await waitFor(page, st => st.app.screen === 'level' || st.app.transitioning || !(st.app.ui && st.app.ui.popup === 'start'),
				'Play to react', 4000);
			break;
		} catch (e) { /* the tap missed: again */ }
	}
	return onScreen(page, 'level', 20000);
}

async function openPage(browser, viewport, scale) {
	const ctx = await browser.newContext({ viewport, deviceScaleFactor: scale || 1 });
	const page = await ctx.newPage();
	page.on('console', m => {
		const line = `[${viewport.width}x${viewport.height}] ${m.type()}: ${m.text()}`;
		consoleLines.push(line);
		// "could not be found": the engine dropped something the scripts asked for (a particlefx constant set before
		// the play, ...); "WARNING: tutorials|level": the game's own warnings (client/tutorial.lua, the level scripts)
		if (/ERROR:SCRIPT|ERROR:GUI|ERROR:GAMEOBJECT|ERROR:RESOURCE|ERROR:ENGINE|lua error|stack traceback|could not be found|WARNING: (tutorials|level)/i.test(m.text())) errors.push(line);
	});
	page.on('pageerror', e => errors.push(`[${viewport.width}x${viewport.height}] pageerror: ${e.message}`));
	await page.goto(url);
	return page;
}

// CPU time the page spends per second (Chrome DevTools metrics)
async function cpuPerSecond(page, cdp, seconds) {
	const get = async () => {
		const m = (await cdp.send('Performance.getMetrics')).metrics;
		const v = n => (m.find(x => x.name === n) || {}).value || 0;
		return { task: v('TaskDuration'), script: v('ScriptDuration'), t: v('Timestamp') };
	};
	const a = await get();
	await sleep(seconds * 1000);
	const b = await get();
	const dt = b.t - a.t;
	return { task_ms_per_s: Math.round((b.task - a.task) / dt * 1000), script_ms_per_s: Math.round((b.script - a.script) / dt * 1000) };
}

const browser = await chromium.launch({
	args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--autoplay-policy=no-user-gesture-required'],
});

// Korean: no glyph may be missing. The engine draws nothing for a character a font lacks, so a text that is
// "tofu" shows up as a rectangle (from `gui_bounds`) far narrower than its syllables should be, or as a clip of the
// screenshot with no ink. Every text with Hangul is checked both ways. Returns the number of Hangul texts seen.
const HANGUL = /[\uAC00-\uD7A3]/g;
// texts of the town itself: with a window open they sit behind its opaque panel or dimmer, so only their width is checked
const koTownTexts = new Set();
const koLevelTexts = new Set();
async function koGlyphCheck(page, tag) {
	await command(page, 'gui_bounds');
	await sleep(500);
	const s = await state(page);
	const scenes = (s.app.ui && s.app.ui.bounds) || {};
	const vp = page.viewportSize();
	let seen = 0;
	const thin = [], blank = [];
	for (const rows of Object.values(scenes)) {
		if (!Array.isArray(rows)) continue; // a scene with no text rows is an empty Lua table
		for (const r of rows) {
			const n = (r.t.match(HANGUL) || []).length;
			if (n === 0) continue;
			seen++;
			// a Hangul syllable is about one em wide; tofu (nothing drawn) has no advance
			if (r.w < r.px * 0.45 * n) thin.push(`${r.t.slice(0, 30)} (w ${r.w.toFixed(0)}, ${n} syllables, em ${r.px.toFixed(0)})`);
			const top = vp.height - (r.y0 + r.h);
			if (tag === 'town') koTownTexts.add(r.t);
			if (tag === 'level') koLevelTexts.add(r.t);
			if (tag !== 'town' && koTownTexts.has(r.t) && tag !== 'level' && tag !== 'results') continue; // behind the window
			if (tag === 'results' && koLevelTexts.has(r.t)) continue; // a label of the level screen under the window ("Moves"): the opaque plate hides it
			if (r.w >= 4 && r.h >= 4 && r.x0 >= 0 && top >= 0 && r.x0 + r.w <= vp.width && top + r.h <= vp.height) {
				const buf = await page.screenshot({ clip: { x: r.x0, y: top, width: r.w, height: r.h } });
				const colours = await page.evaluate(async b64 => {
					const img = new Image();
					await new Promise((ok, no) => { img.onload = ok; img.onerror = no; img.src = 'data:image/png;base64,' + b64; });
					const c = document.createElement('canvas');
					c.width = img.width; c.height = img.height;
					const g = c.getContext('2d');
					g.drawImage(img, 0, 0);
					const d = g.getImageData(0, 0, c.width, c.height).data;
					const seen = new Set();
					for (let i = 0; i < d.length; i += 4) seen.add((d[i] >> 3) * 1024 + (d[i + 1] >> 3) * 32 + (d[i + 2] >> 3)); // 32 levels per channel: a text under a dimmed window is low in contrast
					return seen.size;
				}, buf.toString('base64'));
				if (colours < 2) blank.push(`${r.t.slice(0, 30)} (${colours} colours)`);
			}
		}
	}
	check(seen > 0, `ko ${tag}: gui_bounds reports Hangul texts`, seen);
	check(thin.length === 0, `ko ${tag}: every Hangul text is as wide as its syllables (no missing glyph)`, thin.slice(0, 5));
	check(blank.length === 0, `ko ${tag}: every Hangul text has ink on the screen (no tofu)`, blank.slice(0, 5));
	return seen;
}

async function koChecks(browser) {
	const p = await openPage(browser, { width: 540, height: 960 });
	await waitFor(p, s => s.app && s.app.screen && !s.app.transitioning, 'boot (ko)', 30000);
	await command(p, 'goto town');
	await onScreen(p, 'town');
	await command(p, 'gui_bounds'); // switches the text tracking on before the Korean windows are built
	const r = await command(p, 'lang ko');
	check(r.result.language === 'ko', 'ko: the language command switches to Korean', r.result);
	await sleep(900);
	await p.screenshot({ path: `${outDir}/client_town_ko.png` });
	await koGlyphCheck(p, 'town');
	for (const [popup, params, shot] of [
		['shop', '{"tab":"boosters"}', 'client_shop_ko'], ['jukebox', '', 'client_jukebox_ko'], ['settings', '', 'client_settings_ko'],
	]) {
		await command(p, 'open ' + popup + (params ? ' ' + params : ''));
		await waitFor(p, st => st.app.ui && st.app.ui.popup === popup, 'the ' + popup + ' window (ko)', 8000);
		await sleep(1000);
		await p.screenshot({ path: `${outDir}/${shot}.png` });
		await koGlyphCheck(p, popup);
		await command(p, 'close');
		await waitFor(p, st => !st.app.ui.popup, popup + ' closed (ko)', 5000);
	}
	await startLevelFromTown(p);
	await sleep(1300);
	await p.screenshot({ path: `${outDir}/client_level_ko.png` });
	await koGlyphCheck(p, 'level');
	await command(p, 'win');
	await waitFor(p, s => s.app.ui.level && ['concert', 'complete'].includes(s.app.ui.level.state), 'the final concert (ko)', 150000);
	await command(p, 'skip');
	await waitFor(p, s => s.app.ui.popup === 'result', 'the results (ko)', 60000);
	await sleep(1800);
	await p.screenshot({ path: `${outDir}/client_results_ko.png` });
	await koGlyphCheck(p, 'results');
	const fin = await state(p);
	if (fin.errors && fin.errors.length) errors.push(...fin.errors.map(e => 'bridge: ' + e));
	await p.context().close();
}

// Rooms of the town (WP-8): every district in the day and the concert look, the living details on, a snapshot of each
// (room_<district>_day.png, room_<district>_concert.png) and the facts the strict stub cannot know: the look switches by a
// cross-fade that leaves one room behind, the page keeps drawing frames and logs no error.
async function roomChecks(browser) {
	const p = await openPage(browser, { width: 540, height: 960 });
	await waitFor(p, s => s.app && s.app.screen && !s.app.transitioning, 'boot (rooms)', 30000);
	await command(p, 'goto town');
	await onScreen(p, 'town');
	await command(p, 'add_stars 3000');
	// every task of every district through the card (the full animation), until the street has five districts
	for (let i = 0; i < 45; i++) {
		const st = await state(p);
		if (st.app.ui && st.app.ui.nav && st.app.ui.nav.count >= 5 && st.app.next_task == null) break; // (no task left: the field is absent, not null)
		await command(p, 'complete_task');
		await waitFor(p, s => !s.app.ui.busy || s.app.ui.popup, 'a task done (rooms)', 30000).catch(() => null);
		await command(p, 'town_skip').catch(() => null);
		// the last task of a district: its concert (skippable once it plays), then the chest window, which a skip cannot
		// close (steps.lua: skippable = false): tap the chest, then Collect
		let guard = 0;
		for (;;) {
			const st2 = await state(p);
			const pop = st2.app.ui && st2.app.ui.popup;
			if (!pop && !st2.app.ui.busy) break;
			if (++guard > 60) throw new Error('rooms: the town does not settle: ' + JSON.stringify(st2.app.ui));
			if (pop === 'chest') {
				const t = st2.app.ui.popup_targets || {};
				if (t.collect) await tapTarget(p, 'collect', 'popup'); else if (t.chest) await tapTarget(p, 'chest', 'popup');
				await sleep(1500);
			} else {
				await sleep(700);
				await command(p, 'town_skip').catch(() => null);
			}
		}
	}
	for (const did of ['cafe', 'jazz', 'square', 'stadium', 'garage']) {
		await command(p, 'browse ' + did);
		await waitFor(p, s => s.app.ui.district === did && !s.app.ui.sliding, 'the room ' + did, 8000);
		for (const view of ['day', 'concert']) {
			await command(p, 'view ' + view);
			await sleep(1100); // the cross-fade takes 0.6 s
			const st = await state(p);
			check(st.app.ui.view === view && st.app.ui.district === did, `room ${did}/${view}: shown`, st.app.ui);
			await p.screenshot({ path: `${outDir}/room_${did}_${view}.png` });
		}
		await command(p, 'view day');
		await sleep(900);
	}
	const final = await state(p);
	if (final.errors && final.errors.length) errors.push(...final.errors.map(e => 'bridge: ' + e));
	await p.context().close();
}

// Songbook (WP-9): a level won on the engine writes a line (the results window says so), the notebook lists it, the
// last level of a stretch finishes the song (the results announce it, the town offers it once), "Listen" plays the
// song of the district through the one music slot and lights the lines in turn, "Stop" gives the music back.
// Snapshots: songbook_result_line.png, songbook_page.png, songbook_result_ready.png, songbook_ready.png,
// songbook_playing.png.
async function songbookChecks(browser) {
	const p = await openPage(browser, { width: 540, height: 960 });
	await waitFor(p, s => s.app && s.app.screen && !s.app.transitioning, 'boot (songbook)', 30000);
	await command(p, 'goto town');
	await onScreen(p, 'town');
	await command(p, 'advance 5'); // level 5 is the one to play (`advance N` beats the levels before N)
	await command(p, 'goto town');
	await sleep(1200);
	// level 5 on the engine: the results write the line of the level
	await startLevelFromTown(p);
	await sleep(1300);
	await command(p, 'win');
	await waitFor(p, s => s.app.ui.level && ['concert', 'complete'].includes(s.app.ui.level.state), 'the final concert of level 5', 150000);
	await command(p, 'skip');
	const r5 = await waitFor(p, s => s.app.ui.popup === 'result', 'the results of level 5', 60000);
	await sleep(2600); // the writing takes about two seconds
	await p.screenshot({ path: `${outDir}/songbook_result_line.png` });
	const sg = (await state(p)).app.ui.result.song;
	check(sg && sg.district === 'cafe' && sg.pos === 5 && sg.total === 20 && sg.ready === false,
		'songbook: the results of level 5 write line 5 of 20 of the cafe song', sg);
	await tapTarget(p, 'town', 'popup');
	await onScreen(p, 'town', 20000);
	await sleep(1500);
	check((await state(p)).app.ui.popup === null || (await state(p)).app.ui.popup === undefined,
		'songbook: an unfinished song is not offered', (await state(p)).app.ui.popup);
	// the notebook from its tab of the town's navigation (the QA name `notebook`): five lines on the page (the town swallows taps while the stars of the win still fly in)
	await waitFor(p, s => !s.app.ui.busy, 'the town settles after the win', 20000);
	await tapTarget(p, 'notebook');
	await waitFor(p, s => s.app.ui.popup === 'notebook', 'the notebook', 8000);
	await sleep(900);
	await p.screenshot({ path: `${outDir}/songbook_page.png` });
	const nb = (await state(p)).app.ui.notebook;
	check(nb && nb.district === 'cafe' && nb.count === 5 && nb.total === 20 && nb.ready === false,
		'songbook: the notebook lists the five lines written so far', nb);
	await command(p, 'close');
	await waitFor(p, s => !s.app.ui.popup, 'the notebook closed', 8000);
	// the last level of the stretch (19 levels by shortcut, the 20th on the engine) finishes the song
	await command(p, 'advance 20');
	await command(p, 'goto town');
	await sleep(1200);
	await startLevelFromTown(p);
	await sleep(1300);
	await command(p, 'win');
	await waitFor(p, s => s.app.ui.level && ['concert', 'complete'].includes(s.app.ui.level.state), 'the final concert of level 20', 150000);
	await command(p, 'skip');
	await waitFor(p, s => s.app.ui.popup === 'result', 'the results of level 20', 60000);
	await sleep(2600);
	await p.screenshot({ path: `${outDir}/songbook_result_ready.png` });
	const sr = (await state(p)).app.ui.result.song;
	check(sr && sr.district === 'cafe' && sr.pos === 20 && sr.ready === true, 'songbook: the results of level 20 announce the finished song', sr);
	// "To town": the chest waiting from level 20 goes first, then the finished song is offered once
	await tapTarget(p, 'town', 'popup');
	await onScreen(p, 'town', 20000);
	let offered = null;
	for (let i = 0; i < 12 && !offered; i++) {
		const st = await state(p);
		if (st.app.ui.popup === 'notebook') offered = st;
		else if (st.app.ui.popup) {
			// the unlock gift and the chest of the level come first: taken with real taps (a `close` skips the offer of the song)
			const t = st.app.ui.popup_targets || {};
			const name = t.collect ? 'collect' : t.chest ? 'chest' : t.gift ? 'gift' : Object.keys(t)[0];
			if (name) await tapTarget(p, name, 'popup'); else await command(p, 'close');
			await sleep(900);
		}
		else await sleep(800);
	}
	check(!!offered && offered.app.ui.notebook.ready === true && offered.app.ui.notebook.district === 'cafe',
		'songbook: the town offers the finished song once', offered && offered.app.ui.notebook);
	await sleep(1500);
	await p.screenshot({ path: `${outDir}/songbook_ready.png` });
	// Listen: the song of the district on the one music slot, the lines are lit one after another
	await tapTarget(p, 'play', 'popup');
	const playing = await waitFor(p, s => s.app.audio.song === 'cafe' && s.app.ui.notebook && s.app.ui.notebook.playing, 'the song plays', 8000);
	check(playing.app.audio.playing === true, 'songbook: Listen plays the song of the district', { song: playing.app.audio.song });
	const seen = new Set();
	for (let i = 0; i < 14; i++) {
		const st = await state(p);
		if (st.app.ui.notebook && st.app.ui.notebook.active) seen.add(st.app.ui.notebook.active);
		if (i === 4) await p.screenshot({ path: `${outDir}/songbook_playing.png` });
		await sleep(1000);
	}
	check(seen.size >= 3, 'songbook: the lit line moves with the song', [...seen]);
	await tapTarget(p, 'play', 'popup');
	const stopped = await waitFor(p, s => s.app.ui.notebook && !s.app.ui.notebook.playing, 'Stop', 8000);
	check(stopped.app.song === null || stopped.app.song === undefined, 'songbook: Stop leaves the jukebox pick alone', stopped.app.song);
	await command(p, 'close');
	await waitFor(p, s => !s.app.ui.popup, 'the notebook closed (end)', 8000);
	const final = await state(p);
	if (final.errors && final.errors.length) errors.push(...final.errors.map(e => 'bridge: ' + e));
	await p.context().close();
}

async function releaseChecks() {
	const page = await openPage(browser, { width: 540, height: 960 });
	await sleep(9000);
	const st = await page.evaluate(() => window.__glowState);
	check(st === undefined, 'release: no QA bridge state on the page');
	await page.evaluate(() => { window.__glowCmd = 'set_coins 99999'; });
	await sleep(1000);
	const still = await page.evaluate(() => window.__glowCmd);
	check(still === 'set_coins 99999', 'release: commands are not read');
	await page.screenshot({ path: `${outDir}/release_check.png` });
	await page.context().close();
}

async function debugChecks() {
	// 1. phone portrait 9:16 --------------------------------------------------------------
	const page = await openPage(browser, { width: 540, height: 960 });
	await waitFor(page, s => s.app && s.app.screen === 'splash', 'splash', 30000);
	await sleep(600);
	await page.screenshot({ path: `${outDir}/client_splash.png` });
	// fresh save: the splash goes straight to level 1 (first launch), with its attempt open in the meta
	const first = await onScreen(page, 'level');
	check(first.app.params && first.app.params.level_id === 1 && first.app.params.from === 'splash' && first.app.run === true,
		'first launch: level 1 straight from the splash, the attempt is open', first.app.params && { level: first.app.params.level_id, from: first.app.params.from, run: first.app.run });
	await command(page, 'goto town');
	await onScreen(page, 'town');
	await sleep(900);
	await page.screenshot({ path: `${outDir}/client_town.png` });

	// audio engine: the district track runs, notes and sfx get played
	const au = (await state(page)).app.audio;
	check(au && au.playing && au.district === 'cafe', 'audio: town music plays', au && au.district);
	check(au.stems_on === 0 && au.stems >= 3, 'audio: a new player hears no stem yet (all locked, design question)', { on: au.stems_on, stems: au.stems });
	await command(page, 'note red 3');
	await command(page, 'sfx tap');
	await sleep(400);
	let a2 = (await state(page)).app.audio;
	check(a2.notes >= 1 && a2.sfx >= 1, 'audio: a note and an effect were played', { notes: a2.notes, sfx: a2.sfx });
	check(Math.abs(a2.last_sfx_speed - Math.pow(2, 5 / 12)) < 1e-6, 'audio: tonal effect "tap" transposed to F (cafe)', a2.last_sfx_speed);
	await command(page, 'sfx swap');
	await sleep(300);
	a2 = (await state(page)).app.audio;
	check(a2.last_sfx_speed === 1, 'audio: atonal effect "swap" untransposed', a2.last_sfx_speed);
	// notes contract: five notes of one wave, one of them twice -> one group, 3 voices
	const before = (await state(page)).app.audio;
	await command(page, 'chord 1 red orange red yellow green');
	await sleep(600);
	const a3 = (await state(page)).app.audio;
	check(a3.note_groups === before.note_groups + 1, 'audio: the notes of one tick form one group', a3.note_groups - before.note_groups);
	check(a3.last_group_voices === 3, 'audio: at most 3 voices', a3.last_group_voices);
	check(a3.deduped - before.deduped === 1 && a3.capped - before.capped === 1, 'audio: same file once, lowest steps kept',
		{ deduped: a3.deduped - before.deduped, capped: a3.capped - before.capped });
	// jukebox mode: every task stem + party, never tension
	await command(page, 'music cafe all');
	await sleep(1500);
	const a4 = (await state(page)).app.audio;
	console.log('audio (jukebox): ' + JSON.stringify(a4));
	check(a4.layers.party === true && a4.layers.tension === false && a4.stems_on === a4.stems - 1, 'audio: jukebox = task stems + party', a4.layers);
	if (!(a4.music_rms > 0)) console.log('note: music RMS is 0 (no audio output in this browser?)');
	// the music clock: a 600 ms hitch -> the stems restart at the clock position
	const r0 = a4.resyncs;
	await command(page, 'stall 600');
	await sleep(800);
	const a5 = (await state(page)).app.audio;
	check(a5.resyncs === r0 + 1 && a5.stalls >= 1 && a5.playing && a5.stems_on === a4.stems_on,
		'audio: the stems resync after a stall', { resyncs: a5.resyncs - r0, stalls: a5.stalls, pos: a5.last_resync_pos });
	await command(page, 'music cafe');

	// one song at a time: quick switches between a theme and songs; the engine holds at most two tracks (the one
	// going out and the one coming in) and a pair sounds together for one crossfade at most
	const quick = async (id) => {
		await sleep(250);
		const s = (await state(page)).app.audio;
		check(s.tracks >= 1 && s.tracks <= 2, 'audio: at most two tracks while switching (' + id + ')', s.tracks);
	};
	await command(page, 'music rainy_window'); await quick('rainy_window');
	await command(page, 'music bossa_breeze'); await quick('bossa_breeze');
	await command(page, 'music neon_heartbeat'); await quick('neon_heartbeat');
	await command(page, 'music cafe'); await quick('cafe');
	await command(page, 'music sleepy_cat'); await quick('sleepy_cat');
	await sleep(1500);
	const a6 = (await state(page)).app.audio;
	check(a6.tracks === 1 && a6.song === 'sleepy_cat' && a6.xfade == null, 'audio: one song after the crossfade', { tracks: a6.tracks, song: a6.song });
	check(a6.max_overlap <= 0.8 + 0.25, 'audio: two tracks never sounded together longer than a crossfade', a6.max_overlap);
	await command(page, 'music cafe');

	// the saved volumes reach the mixer (whatever the script init order), and a
	// save reset applies the defaults again
	await command(page, 'volume 0.3');
	await sleep(300);
	check(Math.abs((await state(page)).app.audio.music_gain - 0.3) < 1e-6, 'audio: music volume setting applied', (await state(page)).app.audio.music_gain);

	// a repeated request for the screen being loaded does not load it twice
	const l0 = (await command(page, 'state')).result.loads;
	await command(page, 'goto level');
	await command(page, 'goto level');
	await onScreen(page, 'level');
	await sleep(700);
	const l1 = (await command(page, 'state')).result.loads;
	check(l1 === l0 + 1, 'screens: a duplicate request loads the screen once', l1 - l0);
	await command(page, 'goto town');
	await onScreen(page, 'town');
	await command(page, 'reset_save');
	await sleep(300);
	check(Math.abs((await state(page)).app.audio.music_gain - 0.8) < 1e-6, 'audio: a save reset applies the default volume again',
		(await state(page)).app.audio.music_gain);

	// the save code: export, wipe the save, import: the progress is the same as before
	await command(page, 'meta_win 5');
	await command(page, 'meta_win 5');
	await sleep(300);
	const beforeCode = (await state(page)).app;
	const exported = (await command(page, 'save_code')).result;
	check(typeof exported.code === 'string' && exported.code.startsWith('GLOW1-') && /^[A-Za-z0-9_-]+$/.test(exported.code),
		'save code: exported as one url-safe line', exported.code && exported.code.slice(0, 12));
	await command(page, 'reset_save');
	await sleep(300);
	check((await state(page)).app.level === 1, 'save code: the wiped save starts again', (await state(page)).app.level);
	const bad = await command(page, 'save_import ' + exported.code.slice(0, -3), { refused: true });
	check(bad.result.ok === false, 'save code: a cut code is refused', bad.result.error);
	check((await state(page)).app.level === 1, 'save code: a refused code changes nothing');
	const imp = (await command(page, 'save_import ' + exported.code)).result;
	await sleep(400);
	const afterCode = (await state(page)).app;
	check(imp.ok === true && afterCode.level === beforeCode.level && afterCode.coins === beforeCode.coins && afterCode.stars === beforeCode.stars,
		'save code: the imported progress matches the exported one',
		{ before: [beforeCode.level, beforeCode.coins, beforeCode.stars], after: [afterCode.level, afterCode.coins, afterCode.stars] });

	// a task: a (meta) win gives a star, the task card restores the item in
	// full colour with a gold glow and unlocks its stem
	await command(page, 'meta_win 5');
	await sleep(400);
	await tapTarget(page, 'task');
	await waitFor(page, s => s.app.next_task && s.app.next_task.id !== 'turntable', 'task done', 3000);
	// the stem joins the track when the stars have landed and the item lights up (stars fly first: a slow
	// software-GL page needs seconds), then crossfades in over 0.5 s
	const lit = await waitFor(page, s => s.app.audio && s.app.audio.stems_on >= 1, 'the stem of the task', 15000).catch(() => null);
	const at = (lit || await state(page)).app.audio;
	check(at.stems_on === 1, 'town: the task unlocked its stem', at.stems_on);
	await page.screenshot({ path: `${outDir}/client_town_task.png` });
	await waitFor(page, s => !s.app.overlay.toast && s.app.overlay.toasts_queued === 0, 'toasts done', 8000);
	// the day / concert toggle on the ribbon: the scene swaps its background
	await tapTarget(page, 'view');
	await sleep(900);
	await page.screenshot({ path: `${outDir}/client_town_concert.png` });
	await tapTarget(page, 'view');
	await sleep(600);

	// toasts slide fully into view below the top bar, then leave
	await command(page, 'toast_key toast.coming_soon');
	const tIn = await waitFor(page, s => s.app.overlay && s.app.overlay.toast_phase === 'hold', 'toast in view', 3000);
	check(Math.abs(tIn.app.overlay.toast_offset) < 1, 'toast: slides fully into view', tIn.app.overlay.toast_offset);
	await sleep(300);
	await page.screenshot({ path: `${outDir}/client_toast.png` });
	await waitFor(page, s => !s.app.overlay.toast, 'toast gone', 5000);

	// a modal goes away with its screen; the answer comes through the bus
	await command(page, 'modal qa');
	await waitFor(page, s => s.app.overlay.modal === 'qa', 'modal open', 3000);
	await command(page, 'goto level');
	const lv = await onScreen(page, 'level');
	check(!lv.app.overlay.modal, 'modal: closed when its screen went away');
	check(lv.app.overlay.last_modal_result && lv.app.overlay.last_modal_result.button === 'screen_changed',
		'modal: answer "screen_changed" on the bus', lv.app.overlay.last_modal_result);

	// a fade asked by another script during a transition cannot hang it
	await command(page, 'goto town');
	await command(page, 'stray_fade in');
	await command(page, 'stray_fade out');
	await onScreen(page, 'town', 8000);
	await waitFor(page, s => s.app.overlay.fade_alpha >= 0.99, 'stray fade-out ran after the transition', 3000);
	await command(page, 'stray_fade in');
	await waitFor(page, s => s.app.overlay.fade_alpha === 0 && !s.app.overlay.fading, 'overlay clear again', 3000);
	check(true, 'fade: a stray fade during a transition waits and cannot hang it');

	// the "Level N" button keeps pulsing after a press released outside it
	const levelBtn = await targetOf(page, 'level');
	const edge = await logicalToPage(page, levelBtn.x, levelBtn.y + 82); // the top edge of the button
	const clip = { x: edge.x - 210, y: edge.y - 30, width: 420, height: 80 };
	const changed = async () => {
		const a = await page.screenshot({ clip });
		await sleep(430);
		const b = await page.screenshot({ clip });
		let d = 0;
		for (let i = 0; i < Math.min(a.length, b.length); i++) if (a[i] !== b[i]) d++;
		return d;
	};
	const btn = await logicalToPage(page, levelBtn.x, levelBtn.y);
	await page.mouse.move(btn.x, btn.y);
	await page.mouse.down();
	await sleep(250);
	await page.mouse.move(btn.x, btn.y - 400);
	await sleep(100);
	await page.mouse.up();
	await sleep(600);
	const moved = await changed();
	check(moved > 1000 && (await state(page)).app.screen === 'town', 'ui: a pressed button pulses again', moved);

	// real input: the "Level N" button opens the start window, Play there opens the attempt and the level screen
	const att = await startLevelFromTown(page);
	check(att.app.params && att.app.params.from === 'town' && att.app.params.run && att.app.run === true,
		'start window: Play opens the attempt in the meta and the level screen', att.app.params && { from: att.app.params.from, level: att.app.params.level_id });
	await sleep(900);
	await page.screenshot({ path: `${outDir}/client_level.png` });
	// the window changes size: the board and the HUD are laid out again
	await page.setViewportSize({ width: 700, height: 900 });
	await sleep(700);
	await page.setViewportSize({ width: 540, height: 960 });
	await sleep(700);
	// language change on the level screen
	await command(page, 'lang ru');
	await sleep(500);
	await page.screenshot({ path: `${outDir}/client_level_ru.png` });
	await command(page, 'lang en');

	// the pause button opens the pause window; "Quit level" returns to the town (before the first move nothing is
	// lost, so there is no question to answer, and the attempt is dropped)
	await tapTarget(page, 'pause', 'level');
	const paused = await waitFor(page, s => s.app.ui.popup === 'pause', 'the pause window', 5000);
	await sleep(700);
	const leave = paused.app.ui.popup_targets.leave;
	await tap(page, leave.x, leave.y);
	const home = await onScreen(page, 'town');
	check(home.app.run !== true, 'pause: leaving before the first move drops the attempt', home.app.run);

	// a real attempt through to the end on the engine: win with the final concert, the results, "Next level" ->
	// start window -> Play (three taps from the win), then out through the pause window
	await startLevelFromTown(page);
	const attemptLevel = (await state(page)).app.params.level_id;
	await sleep(1300);
	await command(page, 'win');
	await waitFor(page, s => s.app.ui.level && ['concert', 'complete'].includes(s.app.ui.level.state), 'the final concert of the attempt', 150000);
	await command(page, 'skip');
	const won = await waitFor(page, s => s.app.ui.popup === 'result', 'the results of the attempt', 60000);
	check(won.app.level === attemptLevel + 1, 'results: the meta moved on to the next level', { played: attemptLevel, next: won.app.level });
	await sleep(1500);
	await page.screenshot({ path: `${outDir}/client_attempt_result.png` });
	await tapTarget(page, 'next', 'popup');
	await waitFor(page, s => s.app.ui.popup === 'start', 'the start window of the next level', 10000);
	await sleep(700);
	await tapTarget(page, 'play', 'popup');
	const next = await waitFor(page, s => s.app.screen === 'level' && !s.app.transitioning && s.app.params && s.app.params.level_id === attemptLevel + 1,
		'the next level', 30000);
	check(next.app.params.from === 'level' && next.app.run === true, 'results: Next level -> Play opens the next attempt', { from: next.app.params.from });
	await sleep(900);
	await tapTarget(page, 'pause', 'level');
	const paused2 = await waitFor(page, s => s.app.ui.popup === 'pause', 'the pause window (next level)', 5000);
	await sleep(700);
	await tap(page, paused2.app.ui.popup_targets.leave.x, paused2.app.ui.popup_targets.leave.y);
	await onScreen(page, 'town');

	// the board on the real engine (client/level_qa.lua commands): moves by themselves, the finale, the results.
	// A standalone debug level (no attempt in the meta): nothing is booked, no life is lost. The Lua stub of the
	// test suite cannot say what the engine does with particles, z-order or input, so this is where it shows.
	const lvl = s => (s.app && s.app.ui && s.app.ui.level) || null;
	await command(page, 'goto level 14');
	await onScreen(page, 'level');
	await waitFor(page, s => lvl(s) && lvl(s).state === 'playing' && lvl(s).moves > 0, 'level 14 on display', 20000);
	await sleep(1300); // the pieces bloom in
	const moves0 = lvl(await state(page)).moves;
	// the bonus bar (client/bonus_meter.lua): 10 points by hand make a gift, which the core puts on the board at rest as
	// one more special; the bar drains to 0. (Level 14 is past the first two levels, where there is no bar.)
	{
		const specials = pic => (pic || []).join('').replace(/[^RVSBD]/g, '').length;
		const s0 = (await command(page, 'state')).result.level;
		const r = (await command(page, 'meter 10 bird')).result.state;
		check(r.meter && r.meter.enabled && r.meter.earned === 10 && r.meter.made === 1, 'bonus bar: 10 points make one gift', r.meter);
		let sn = null;
		for (let i = 0; i < 40; i++) {
			sn = (await command(page, 'state')).result.level;
			if (sn.meter.waiting === 0 && specials(sn.picture) > specials(s0.picture)) break;
			await sleep(250);
		}
		check(sn.meter.waiting === 0 && specials(sn.picture) === specials(s0.picture) + 1,
			'bonus bar: the gift is put on the board as one special at rest, no move spent', { before: specials(s0.picture), after: specials(sn.picture), moves: sn.moves });
		check(sn.meter.points === 0 && sn.moves === s0.moves, 'bonus bar: the bar drained and the gift cost no move', { points: sn.meter.points });
		await page.screenshot({ path: `${outDir}/client_bonus_bar.png` });
	}
	// things that cannot be moved (client/level_plates.lua): level 14 has record boxes, each on its plate; a swipe on one is
	// refused by the core (not_movable), costs no move, and the box shakes its head; the first time in a session a toast says why
	const stats14 = (await command(page, 'level_stats')).result.board;
	check(stats14.plates >= 12, 'board: every record box sits on a plate', { plates: stats14.plates });
	// A board at rest costs the engine no write (the vectors of the engine keep float32: a sprite that compared them with the
	// numbers of the next frame sent itself twice per frame, 162 calls a frame for 81 pieces, until this was looked at in the
	// engine), and the janitor of the board looks at it once it has been calm for a while and finds nothing to put right.
	let rest = null;
	for (let i = 0; i < 30 && !rest; i++) {
		const a = (await command(page, 'level_stats')).result.board;
		await sleep(350);
		const b = (await command(page, 'level_stats')).result.board;
		if (b.frames > a.frames && b.view.writes === a.view.writes) rest = b;
	}
	check(rest !== null, 'board: a board at rest sends nothing to the engine', rest && rest.view);
	let looked = rest;
	for (let i = 0; i < 40 && looked && looked.janitor.passes < 1; i++) {
		await sleep(250);
		looked = (await command(page, 'level_stats')).result.board;
	}
	check(looked !== null && looked.janitor.passes >= 1 && looked.janitor.repairs === 0,
		'board: the janitor looked at the board at rest and found nothing to put right', looked && looked.janitor);
	const nope = await command(page, 'swap 4 2 4 3', { refused: true });
	check(nope.result.ok === false && nope.result.result === 'not_movable', 'board: the core refuses a swipe on a record box', nope.result);
	await sleep(120);
	await page.screenshot({ path: `${outDir}/client_board_refused.png` });
	const hint14 = await waitFor(page, s => s.app.overlay.toast && /moved|двигается/i.test(s.app.overlay.toast), 'the toast of the first refusal', 4000);
	check(true, 'board: the first refusal explains itself in a toast', hint14.app.overlay.toast);
	check(lvl(await state(page)).moves === moves0, 'board: a refused swipe costs no move', { before: moves0, after: lvl(await state(page)).moves });
	await waitFor(page, s => !s.app.overlay.toast, 'the refusal toast gone', 8000);
	await command(page, 'autoplay 3');
	const played = await waitFor(page, s => lvl(s) && lvl(s).moves <= moves0 - 3, 'three moves by autoplay', 40000);
	check(lvl(played).moves <= moves0 - 3, 'board: autoplay plays moves by itself', { before: moves0, after: lvl(played).moves });
	await sleep(500);
	await page.screenshot({ path: `${outDir}/client_board_cascade.png` });
	// the app loses the focus: the game stands still, and goes on when it is back
	await command(page, 'hold 1');
	const held0 = (await command(page, 'state')).result.level.tick;
	await sleep(900);
	const held1 = (await command(page, 'state')).result.level.tick;
	check(held1 === held0, 'board: no ticks while the app is away', { before: held0, after: held1 });
	await command(page, 'hold 0');
	await sleep(500);
	check((await command(page, 'state')).result.level.tick > held1, 'board: the game goes on when the app is back');
	// the win, the final concert (title, confetti), the skip, the results
	await command(page, 'win');
	await waitFor(page, s => lvl(s) && ['won_wait', 'concert', 'complete'].includes(lvl(s).state), 'the win of level 14', 150000);
	await waitFor(page, s => lvl(s) && ['concert', 'complete'].includes(lvl(s).state), 'the final concert', 30000);
	await sleep(1500);
	await page.screenshot({ path: `${outDir}/client_board_concert.png` });
	// a slow or a fast run can have the concert over by now (the state is then "complete" and "skip" has nothing to skip)
	const concertState = lvl(await state(page)).state;
	check(['concert', 'complete'].includes(concertState), 'board: the final concert plays', concertState);
	if (concertState === 'concert') await command(page, 'skip');
	await waitFor(page, s => s.app.ui.popup === 'result', 'the results window', 60000);
	await sleep(1200);
	await page.screenshot({ path: `${outDir}/client_board_result.png` });
	check(true, 'board: win, final concert, skip and the results window run on the engine');
	// nothing of the show stays on the finished board: every effect ran out or was dropped, none failed
	const finished = (await command(page, 'state')).result.board;
	const vfx = finished.vfx;
	check(vfx.active === 0 && vfx.pending === 0 && vfx.errors === 0, 'board: no effect stays on the board after the concert', vfx);
	// ... and nothing had to be put right on the way: no effect was cut off by its life limit, no sprite was lost, no piece went
	// without a sprite, and the janitor of the board never found a thing out of place
	check(vfx.capped === 0 && vfx.repaired === 0 && finished.view.repaired === 0 && finished.view.overflow === 0 && finished.janitor.repairs === 0,
		'board: nothing had to be taken back, cut off or put right', { vfx, view: finished.view, janitor: finished.janitor });
	// the other end: a super hard level that the hint moves do not finish in time ends in the moves window and the defeat
	await command(page, 'goto level 60');
	await onScreen(page, 'level');
	await waitFor(page, s => lvl(s) && lvl(s).state === 'playing' && lvl(s).moves > 0, 'level 60 on display', 20000);
	await sleep(1300);
	await command(page, 'autoplay 100');
	const end60 = await waitFor(page, s => lvl(s) && ['out_of_moves', 'won_wait', 'concert', 'complete'].includes(lvl(s).state),
		'the end of level 60', 240000);
	if (lvl(end60).state === 'out_of_moves') {
		await waitFor(page, s => s.app.ui.popup === 'moves', 'the moves window', 10000);
		await sleep(900);
		await page.screenshot({ path: `${outDir}/client_board_moves.png` });
		await command(page, 'give_up');
		await waitFor(page, s => s.app.ui.popup === 'defeat', 'the defeat window', 20000);
		await sleep(900);
		await page.screenshot({ path: `${outDir}/client_board_defeat.png` });
		check(true, 'board: out of moves opens the moves window, giving up the defeat window');
	} else {
		console.log('note: the hint moves won level 60, the moves/defeat windows were not drawn this time');
	}
	await command(page, 'goto town');
	await onScreen(page, 'town');

	// language switch + a modal
	await command(page, 'lang ru');
	await sleep(600);
	await tapTarget(page, 'settings');
	await sleep(700);
	await page.screenshot({ path: `${outDir}/client_town_ru_settings.png` });
	check((await state(page)).app.ui.popup === 'settings', 'settings: the gear opens the settings window', (await state(page)).app.ui.popup);
	await command(page, 'close');
	await waitFor(page, s => !s.app.ui.popup, 'settings closed', 5000);

	// every window of the town through the bridge (client/meta_qa.lua "open"): it opens, is drawn and closes
	await command(page, 'lang en');
	for (const [popup, params, shot] of [
		['start', '', 'client_start'], ['lives', '', 'client_lives'], ['shop', '{"tab":"boosters"}', 'client_shop'],
		['shop', '{"tab":"coins"}', 'client_shop_coins'], ['jukebox', '', 'client_jukebox'], ['gift', '{"id":"riff"}', 'client_gift'],
		['chest', '', 'client_chest'], ['concert', '', 'client_concert'],
		['confirm', '{"title":{"key":"settings.reset_title"},"text":{"key":"settings.reset_text"},"confirm":{"text":{"key":"settings.reset_do"},"style":"pink"}}', 'client_confirm'],
	]) {
		await command(page, 'open ' + popup + (params ? ' ' + params : ''));
		await waitFor(page, st => st.app.ui && st.app.ui.popup === popup, 'window ' + popup, 8000);
		await sleep(popup === 'concert' ? 1500 : 800);
		await page.screenshot({ path: `${outDir}/${shot}.png` });
		await command(page, 'close');
		await waitFor(page, st => !st.app.ui.popup, 'window ' + popup + ' closed', 8000);
		check(true, 'window ' + popup + ' opens, draws and closes');
	}

	// the jukebox keeps the pick (client/songs.lua): a song of an open genre is ONE mix, it goes on when the window
	// closes, in a level and on the way back; the effects follow the key of the song that plays; the way home brings
	// the track of the district back
	await command(page, 'song none');
	await command(page, 'open jukebox');
	await waitFor(page, st => st.app.ui && st.app.ui.popup === 'jukebox', 'the jukebox', 8000);
	await sleep(800);
	await tapTarget(page, 'tab_cafe', 'popup'); // the first genre is always open
	await sleep(500);
	const jb = (await state(page)).app.ui.jukebox;
	check(jb && jb.tab === 'cafe' && jb.rows >= 4 && !jb.chosen, 'jukebox: the open genre lists its theme and songs, nothing picked', jb);
	await tapTarget(page, 'play_sleepy_cat', 'popup');
	const picked = await waitFor(page, s => s.app.song === 'sleepy_cat' && s.app.audio.song === 'sleepy_cat', 'the picked song', 8000);
	check(picked.app.audio.single === true && picked.app.audio.stems === 1 && picked.app.ui.jukebox.chosen === 'sleepy_cat',
		'jukebox: a tap on a row picks the song, it plays as one mix', { song: picked.app.audio.song, stems: picked.app.audio.stems });
	await sleep(700);
	await page.screenshot({ path: `${outDir}/client_jukebox_pick.png` });
	await command(page, 'close');
	await waitFor(page, st => !st.app.ui.popup, 'the jukebox closed', 8000);
	check((await state(page)).app.audio.song === 'sleepy_cat', 'jukebox: closing the window keeps the song', (await state(page)).app.audio.song);
	await command(page, 'goto level 5');
	await onScreen(page, 'level');
	await sleep(1200);
	const inLevel = (await state(page)).app;
	check(inLevel.audio.song === 'sleepy_cat' && inLevel.audio.playing && inLevel.song === 'sleepy_cat',
		'jukebox: a level plays the picked song', inLevel.audio.song);
	await command(page, 'goto town');
	await onScreen(page, 'town');
	await sleep(800);
	check((await state(page)).app.audio.song === 'sleepy_cat', 'jukebox: the town plays the picked song again', (await state(page)).app.audio.song);
	// the key of the effects follows the song that plays (the "music" command plays any track): Bb of the jazz genre
	await command(page, 'music bossa_breeze');
	// (most songs are downloaded when they are asked for, client/music_gate.lua: wait until it plays)
	await waitFor(page, st => st.app.audio.song === 'bossa_breeze' && st.app.audio.playing && !st.app.audio.waiting, 'the song bossa_breeze', 15000);
	await sleep(400);
	await command(page, 'sfx tap');
	await sleep(300);
	const jazz = (await state(page)).app.audio;
	check(jazz.song === 'bossa_breeze' && jazz.district === 'jazz' && jazz.semitones === -2 && Math.abs(jazz.last_sfx_speed - Math.pow(2, -2 / 12)) < 1e-6,
		'jukebox: the effects follow the key of the song that plays (jazz, Bb)', { song: jazz.song, semitones: jazz.semitones, speed: jazz.last_sfx_speed });
	await command(page, 'open jukebox');
	await waitFor(page, st => st.app.ui && st.app.ui.popup === 'jukebox', 'the jukebox again', 8000);
	await sleep(700);
	await tapTarget(page, 'back_home', 'popup');
	const homeAgain = await waitFor(page, s => !s.app.song && s.app.audio.song && s.app.audio.song === s.app.ui.district, 'the track of the district', 8000);
	check(homeAgain.app.audio.single === false && homeAgain.app.audio.stems > 1, 'jukebox: the way home brings the track of the district back',
		{ song: homeAgain.app.audio.song, stems: homeAgain.app.audio.stems });
	await command(page, 'close');
	await waitFor(page, st => !st.app.ui.popup, 'the jukebox closed', 8000);
	await command(page, 'lang ru'); // the reload check below expects the saved language

	// a failed save is retried and reported
	await command(page, 'save_fail 1');
	await command(page, 'set_coins 1234');
	const f1 = await waitFor(page, s => s.app.save_failing >= 1, 'save failure seen', 3000);
	const f1t = await waitFor(page, s => s.app.overlay.toast && /сохран|save/i.test(s.app.overlay.toast), 'save failure toast', 3000);
	check(true, 'save: failure reported to the player', f1t.app.overlay.toast);
	// the retry is driven by a one-second tick of game time: on a loaded machine a fixed 1.3 s is not enough
	const f2 = await waitFor(page, s => s.app.save_failing > f1.app.save_failing, 'a retry of the failed save', 6000).catch(() => state(page));
	check(f2.app.save_failing > f1.app.save_failing, 'save: retried while failing', f2.app.save_failing);
	await command(page, 'save_fail 0');
	await waitFor(page, s => s.app.save_failing === 0, 'save retried after the disk recovered', 3000);
	check(true, 'save: the retry succeeds once writes work again');

	// performance: CPU of the page with 11 garage stems decoding vs no music
	const cdp = await page.context().newCDPSession(page);
	await cdp.send('Performance.enable');
	await command(page, 'music garage all');
	await sleep(1000);
	const withMusic = await cpuPerSecond(page, cdp, 4);
	await command(page, 'music_stop');
	await sleep(1000);
	const noMusic = await cpuPerSecond(page, cdp, 4);
	await command(page, 'music stomp_clap');
	await waitFor(page, st => st.app.audio.song === 'stomp_clap' && st.app.audio.playing && !st.app.audio.waiting, 'the song stomp_clap', 15000);
	await sleep(1000);
	const withSong = await cpuPerSecond(page, cdp, 4);
	console.log('perf (headless Chromium, SwiftShader GL): 11 stems ' + JSON.stringify(withMusic) + ', one song ' + JSON.stringify(withSong) +
		', no music ' + JSON.stringify(noMusic));
	await command(page, 'music cafe');

	// saves survive a reload (sys.save -> IndexedDB): both slots, current wins; so does the song of the jukebox
	await command(page, 'song sleepy_cat');
	await sleep(1500);
	await page.reload();
	const reloaded = await waitFor(page, s => s.app && s.app.coins !== undefined, 'boot after reload', 30000);
	console.log('after reload: save_source=' + reloaded.app.save_source + ' coins=' + reloaded.app.coins + ' language=' + reloaded.app.language);
	check(reloaded.app.coins === 1234 && reloaded.app.save_source === 'current', 'save: coins from the current slot after reload',
		{ coins: reloaded.app.coins, source: reloaded.app.save_source });
	check(reloaded.app.language === 'ru', 'save: language survives a reload', reloaded.app.language);
	check(reloaded.app.song === 'sleepy_cat', 'save: the song of the jukebox survives a reload', reloaded.app.song);
	const afterReload = await waitFor(page, s => s.app.screen === 'town' && !s.app.transitioning && s.app.audio && s.app.audio.playing,
		'the town music after the reload', 40000);
	check(afterReload.app.audio.song === 'sleepy_cat', 'jukebox: the town plays the picked song after a restart', afterReload.app.audio.song);
	await page.context().close();

	// 1b. the level chest (a fresh save): it waits for the player, the unlimited lives start at "Collect" -------
	{
		const p = await openPage(browser, { width: 540, height: 960 });
		await waitFor(p, s => s.app && s.app.screen && !s.app.transitioning, 'boot (chest)', 30000);
		await command(p, 'goto town');
		await onScreen(p, 'town');
		await command(p, 'advance 10');
		await command(p, 'goto town');
		await sleep(1200);
		await startLevelFromTown(p);
		await sleep(1300);
		await command(p, 'win');
		await waitFor(p, s => lvl(s) && ['concert', 'complete'].includes(lvl(s).state), 'the final concert of level 10', 150000);
		await command(p, 'skip');
		const r10 = await waitFor(p, s => s.app.ui.popup === 'result', 'the results of level 10', 60000);
		await sleep(2200);
		await p.screenshot({ path: `${outDir}/client_chest_result.png` });
		check(!!(r10.app.ui.popup_targets && r10.app.ui.popup_targets.chest) && r10.app.infinite_seconds === 0,
			'chest: the results of level 10 offer the chest with "Open"; the win started no unlimited lives', { infinite: r10.app.infinite_seconds });
		await tapTarget(p, 'chest', 'popup');
		await waitFor(p, s => s.app.ui.popup === 'chest', 'the chest window', 8000);
		await sleep(1000);
		await tapTarget(p, 'chest', 'popup');
		await waitFor(p, s => s.app.ui.popup_targets && s.app.ui.popup_targets.collect, 'the open chest', 8000);
		await sleep(1800);
		const open10 = await state(p);
		check(open10.app.infinite_seconds === 0, 'chest: nothing is paid while the chest is open', { infinite: open10.app.infinite_seconds });
		await tapTarget(p, 'collect', 'popup');
		await waitFor(p, s => s.app.ui.popup === 'result', 'back to the results', 8000);
		await sleep(1800);
		await p.screenshot({ path: `${outDir}/client_chest_taken.png` });
		const took = await state(p);
		check(took.app.infinite_seconds > 880 && took.app.infinite_seconds <= 900,
			'chest: "Collect" pays it and the 15 minutes of unlimited lives start then', { infinite: took.app.infinite_seconds });
		// a chest left unopened in the results is offered by the town, and its time starts at "Collect" there
		await tapTarget(p, 'town', 'popup');
		await onScreen(p, 'town', 20000);
		await command(p, 'advance 20');
		await command(p, 'goto town');
		await sleep(1200);
		await startLevelFromTown(p);
		await sleep(1300);
		await command(p, 'win');
		await waitFor(p, s => lvl(s) && ['concert', 'complete'].includes(lvl(s).state), 'the final concert of level 20', 150000);
		await command(p, 'skip');
		await waitFor(p, s => s.app.ui.popup === 'result', 'the results of level 20', 60000);
		await sleep(1800);
		await tapTarget(p, 'town', 'popup'); // leaves without opening the chest
		await onScreen(p, 'town', 20000);
		// the win of level 20 also opens the Crossfader (level 21): the town hands over its gift first, then the chest
		for (let i = 0; i < 4; i++) {
			const shown = await waitFor(p, s => s.app.ui && (s.app.ui.popup === 'chest' || s.app.ui.popup === 'gift'),
				'the town offers the waiting chest', 15000);
			if (shown.app.ui.popup === 'chest') break;
			await sleep(900);
			await tapTarget(p, 'gift', 'popup');
			await waitFor(p, s => s.app.ui.popup_targets && s.app.ui.popup_targets.collect, 'the open gift', 8000);
			await sleep(1200);
			await tapTarget(p, 'collect', 'popup');
			await waitFor(p, s => !s.app.ui.popup || s.app.ui.popup === 'chest', 'the gift to be taken', 10000);
		}
		await waitFor(p, s => s.app.ui.popup === 'chest', 'the town offers the waiting chest', 15000);
		await sleep(900);
		const before20 = await state(p);
		await tapTarget(p, 'chest', 'popup');
		await waitFor(p, s => s.app.ui.popup_targets && s.app.ui.popup_targets.collect, 'the open chest (level 20)', 8000);
		await sleep(1800);
		await tapTarget(p, 'collect', 'popup');
		// the cafe song finished with level 20: once the chest is paid the town offers it (the notebook), which this check closes
		await waitFor(p, s => !s.app.ui.busy && (!s.app.ui.popup || s.app.ui.popup === 'notebook'), 'the flights of the chest', 20000);
		if ((await state(p)).app.ui.popup === 'notebook') {
			await command(p, 'close');
			await waitFor(p, s => !s.app.ui.popup, 'the offered song closed', 8000);
		}
		const after20 = await state(p);
		check(after20.app.infinite_seconds - before20.app.infinite_seconds > 1700,
			'chest: an unopened chest is offered in the town, its 30 minutes start at "Collect"',
			{ before: before20.app.infinite_seconds, after: after20.app.infinite_seconds });
		if (after20.errors && after20.errors.length) errors.push(...after20.errors.map(e => 'bridge: ' + e));
		await p.context().close();
	}

	// 1b2. stars by score: the same level won with 1, 2 and 3 stars (`qa_stars` rates the win as if the score had reached
	// that many), the results say so and the wallet follows; a worse replay never takes a star away ---------------
	{
		const p = await openPage(browser, { width: 540, height: 960 });
		await waitFor(p, s => s.app && s.app.screen && !s.app.transitioning, 'boot (stars)', 30000);
		await command(p, 'goto town');
		await onScreen(p, 'town');
		await command(p, 'advance 3');
		await command(p, 'goto town');
		await sleep(1200);
		const base = (await state(p)).app.stars;
		const SL = 3; // `advance 3` leaves level 3 to play: the first win beats it, the replays are of the same level (a replay of an unbeaten level pays and records nothing)
		const winResult = async (what) => {
			await command(p, 'win');
			await waitFor(p, s => lvl(s) && ['concert', 'complete'].includes(lvl(s).state), 'the final concert (' + what + ')', 150000);
			await command(p, 'skip');
			const r = await waitFor(p, s => s.app.ui.popup === 'result' && s.app.ui.result, 'the results (' + what + ')', 60000);
			await sleep(1800);
			return r;
		};
		const leave = async () => {
			await tapTarget(p, 'town', 'popup');
			await onScreen(p, 'town', 20000);
		};
		const replay = async (n) => {
			await command(p, 'level ' + n);
			await waitFor(p, s => s.app.screen === 'level' && !s.app.transitioning, 'the replay of level ' + n, 30000);
			await sleep(1300);
		};
		await command(p, 'qa_stars 1');
		await startLevelFromTown(p);
		await sleep(1300);
		const w1 = await winResult('level ' + SL + ', 1 star');
		await p.screenshot({ path: `${outDir}/client_stars_1.png` });
		check(w1.app.ui.result.stars === 1 && w1.app.ui.result.gained === 1 && w1.app.stars === base + 1,
			'stars: a win with a low score gives 1 star and the wallet follows', { result: w1.app.ui.result, stars: w1.app.stars, base });
		// (the window shows the score the autoplay really made, not the `qa_stars` one: a good run leaves nothing to the last star, 0)
		check(typeof w1.app.ui.result.to_next === 'number' && w1.app.ui.result.to_next >= 0,
			'stars: the results say how far the next star is', w1.app.ui.result);
		await leave();
		for (const n of [2, 3]) {
			await command(p, 'qa_stars ' + n);
			await replay(SL);
			const w = await winResult('level ' + SL + ' replay, ' + n + ' stars');
			await p.screenshot({ path: `${outDir}/client_stars_${n}.png` });
			check(w.app.ui.result.stars === n && w.app.ui.result.best === n && w.app.stars === base + n,
				'stars: a replay with a better score raises the stars to ' + n + ' and pays only the difference',
				{ result: w.app.ui.result, stars: w.app.stars, base });
			await leave();
		}
		await command(p, 'qa_stars 1');
		await replay(SL);
		const worse = await winResult('level ' + SL + ' replay, worse');
		check(worse.app.ui.result.stars === 1 && worse.app.ui.result.best === 3 && worse.app.stars === base + 3,
			'stars: a worse replay keeps the 3 stars of the level and takes nothing from the wallet', { result: worse.app.ui.result, stars: worse.app.stars, base });
		await leave();
		await command(p, 'qa_stars off');
		const kept = await state(p);
		check(kept.app.stars === base + 3, 'stars: back in the town the wallet still holds them', { stars: kept.app.stars, base });
		if (kept.errors && kept.errors.length) errors.push(...kept.errors.map(e => 'bridge: ' + e));
		await p.context().close();
	}

	// 1b3. the map (WP-7): the town's Map button, scrolling by drag and wheel, a tap on a closed level, on a beaten one (replay)
	// and on the level to play (it starts, the map is the way back), Bit walks to the new level after the win ----------
	{
		const p = await openPage(browser, { width: 540, height: 960 });
		await waitFor(p, s => s.app && s.app.screen && !s.app.transitioning, 'boot (map)', 30000);
		await command(p, 'goto town');
		await onScreen(p, 'town');
		await command(p, 'advance 6');
		await command(p, 'goto town');
		await onScreen(p, 'town');
		await sleep(1200);
		await tapTarget(p, 'map');
		let m = await onScreen(p, 'map', 20000);
		await sleep(1500);
		check(m.app.ui.map && m.app.ui.map.next === 6 && !m.app.ui.map.walking, 'map: opens on the level to play (6)', m.app.ui.map);
		const n6 = m.app.ui.targets.node_6;
		check(n6 && n6.y > 300 && n6.y < 900, 'map: level 6 is in the middle of the window', n6);
		await p.screenshot({ path: `${outDir}/client_map.png` });
		// a drag with the finger down the screen shows what is higher on the map
		const off0 = m.app.ui.map.off;
		const a = await logicalToPage(p, 360, 900), b = await logicalToPage(p, 360, 300);
		await p.mouse.move(a.x, a.y);
		await p.mouse.down();
		for (let i = 1; i <= 12; i++) { await p.mouse.move(a.x + (b.x - a.x) * i / 12, a.y + (b.y - a.y) * i / 12); await sleep(40); }
		await p.mouse.up();
		await sleep(1800);
		m = await state(p);
		check(m.app.ui.map.off > off0 + 500, 'map: a drag scrolls the map with inertia', { before: off0, after: m.app.ui.map.off });
		check(!m.app.ui.popup, 'map: a drag that started on the map opens nothing', m.app.ui.popup);
		await p.screenshot({ path: `${outDir}/client_map_scrolled.png` });
		const off1 = m.app.ui.map.off;
		await p.mouse.move(270, 480);
		// The engine's web runtime (Defold 1.13.1 library_glfw.js) listens for the legacy `mousewheel` / `DOMMouseScroll` events
		// only; Chromium sends the standard `wheel` event alone, so a real wheel never reaches the game there. The check sends
		// the legacy event by hand: what the game does with a wheel notch is what is tested.
		await p.evaluate(() => {
			const c = document.querySelector('canvas');
			for (let k = 0; k < 3; k++) {
				const e = new WheelEvent('mousewheel', { deltaY: 120, clientX: 270, clientY: 480, bubbles: true, cancelable: true });
				Object.defineProperty(e, 'wheelDelta', { value: -120 });
				c.dispatchEvent(e);
			}
		});
		await sleep(1500);
		m = await state(p);
		check(m.app.ui.map.off < off1 - 100, 'map: the wheel scrolls it back', { before: off1, after: m.app.ui.map.off });
		// one notch of the real engine carries the map ~950 px, which can leave the level to play inside the window (its "to my
		// level" button is hidden then): go far from it first
		await command(p, 'map goto 14');
		await sleep(1800);
		await tapTarget(p, 'to_current');
		await waitFor(p, s => Math.abs(s.app.ui.map.off - off0) < 3, 'the glide back to the level to play', 6000);
		// a closed level: no window
		await tapTarget(p, 'node_8');
		await sleep(900);
		check(!(await state(p)).app.ui.popup, 'map: a closed level opens no window');
		// a beaten level opens as a replay (no boosters, practice run)
		await command(p, 'map goto 4');
		await sleep(900);
		await tapTarget(p, 'node_4');
		await waitFor(p, s => s.app.ui.popup === 'start', 'the replay window', 8000);
		await sleep(900);
		await p.screenshot({ path: `${outDir}/client_map_replay.png` });
		await command(p, 'close');
		await waitFor(p, s => !s.app.ui.popup, 'the replay window closed', 8000);
		// the level to play: Play starts it and the map is the way back
		await command(p, 'map goto 6');
		await sleep(900);
		await tapTarget(p, 'node_6');
		await waitFor(p, s => s.app.ui.popup === 'start', 'the start window of level 6', 8000);
		await sleep(900);
		await tapTarget(p, 'play', 'popup');
		const lv = await onScreen(p, 'level', 20000);
		check(lv.app.params && lv.app.params.from === 'map' && lv.app.params.back === 'map' && lv.app.run === true,
			'map: a tap on the level to play starts it (from the map, way back = map)', lv.app.params);
		await sleep(1300);
		await command(p, 'win');
		await waitFor(p, s => lvl(s) && ['concert', 'complete'].includes(lvl(s).state), 'the final concert (map)', 150000);
		await command(p, 'skip');
		await waitFor(p, s => s.app.ui.popup === 'result' && s.app.ui.result, 'the results (map)', 60000);
		await sleep(1800);
		await tapTarget(p, 'town', 'popup'); // "To the map"
		await onScreen(p, 'map', 20000);
		const w = await waitFor(p, s => s.app.ui.map && s.app.ui.map.next === 7, 'the map after the win', 10000);
		check(w.app.ui.map.walking || w.app.ui.map.bit_u >= 6, 'map: after the win Bit walks on', w.app.ui.map);
		await sleep(1200);
		await p.screenshot({ path: `${outDir}/client_map_walk.png` });
		const arrived = await waitFor(p, s => s.app.ui.map && !s.app.ui.map.walking && s.app.ui.map.shown === 7, 'Bit on level 7', 20000);
		check(Math.abs(arrived.app.ui.map.bit_u - 7) < 0.01, 'map: Bit stands on the next level (7)', arrived.app.ui.map);
		await sleep(1000);
		await p.screenshot({ path: `${outDir}/client_map_arrived.png` });
		await tapTarget(p, 'back');
		await onScreen(p, 'town', 20000);
		const fin = await state(p);
		if (fin.errors && fin.errors.length) errors.push(...fin.errors.map(e => 'bridge: ' + e));
		await p.context().close();
	}

	// 1c. a crowded results window: the chest of level 10 left unopened, then the results of level 11 (the older chest and
	// a new booster). There "Collect" of the chest window lies over the big button of the window: a double tap on it must not
	// press it. The save of `advance 10` has stars and has bought no task of the town, so this is a first win with something to
	// buy: "To town" is the big button (result.swap); with a task bought, or with the switch off (lw.FIRST_WIN_TO_TOWN), it is
	// "Next level" ---
	{
		const p = await openPage(browser, { width: 540, height: 960 });
		await waitFor(p, s => s.app && s.app.screen && !s.app.transitioning, 'boot (crowded results)', 30000);
		await command(p, 'goto town');
		await onScreen(p, 'town');
		await command(p, 'advance 10');
		await command(p, 'goto town');
		await sleep(1200);
		await startLevelFromTown(p);
		await sleep(1300);
		await command(p, 'win');
		await waitFor(p, s => lvl(s) && ['concert', 'complete'].includes(lvl(s).state), 'the final concert of level 10 (crowded)', 150000);
		await command(p, 'skip');
		await waitFor(p, s => s.app.ui.popup === 'result', 'the results of level 10 (crowded)', 60000);
		await sleep(1800);
		await tapTarget(p, 'next', 'popup'); // Next level without opening the chest
		await waitFor(p, s => s.app.ui.popup === 'start', 'the start window of level 11', 8000);
		await sleep(900);
		await tapTarget(p, 'play', 'popup');
		await onScreen(p, 'level', 20000);
		await sleep(1300);
		await command(p, 'win');
		await waitFor(p, s => lvl(s) && ['concert', 'complete'].includes(lvl(s).state), 'the final concert of level 11', 150000);
		await command(p, 'skip');
		const r11 = await waitFor(p, s => s.app.ui.popup === 'result' && s.app.ui.result, 'the results of level 11', 60000);
		await sleep(2200);
		await p.screenshot({ path: `${outDir}/client_result_crowded.png` });
		const t = r11.app.ui.popup_targets || {};
		check(['chest', 'next', 'town'].every(n => t[n] && t[n].x > 0 && t[n].x < 720 && t[n].y > 0 && t[n].y < 1280),
			'results: the older chest, a streak-free win and a new booster: every button of the window is on the screen', t);
		// the big button, where "Collect" lands: "To town" in a first win that points at the town, else "Next level"
		const swapped = r11.app.ui.result.swap === true;
		const big = swapped ? 'town' : 'next';
		const bigName = swapped ? 'To town' : 'Next level';
		await tapTarget(p, 'chest', 'popup');
		await waitFor(p, s => s.app.ui.popup === 'chest', 'the chest window (level 10)', 8000);
		await sleep(1000);
		await tapTarget(p, 'chest', 'popup');
		await waitFor(p, s => s.app.ui.popup_targets && s.app.ui.popup_targets.collect, 'the open chest (level 10)', 8000);
		await sleep(1800);
		const beforeTap = await state(p);
		const collect = await targetOf(p, 'collect', 'popup');
		check(Math.abs(collect.x - t[big].x) < 230 && Math.abs(collect.y - t[big].y) < 62,
			`results: Collect lies over the big button (${bigName}) in this window (the case a double tap used to fall through)`,
			{ collect, big: t[big], swapped });
		const at = await logicalToPage(p, collect.x, collect.y);
		await p.mouse.move(at.x, at.y);
		await sleep(100);
		await p.mouse.down(); await sleep(60); await p.mouse.up();
		await sleep(90);
		await p.mouse.down(); await sleep(60); await p.mouse.up(); // the second tap of the double tap
		await sleep(2000);
		const afterTap = await state(p);
		check(JSON.stringify(afterTap.app.ui.popups) === '["result"]',
			`chest: the second tap of a double tap on Collect does not press "${bigName}"`, afterTap.app.ui.popups);
		check(afterTap.app.coins - beforeTap.app.coins === 60, 'chest: the chest of level 10 was paid once',
			{ before: beforeTap.app.coins, after: afterTap.app.coins });
		await sleep(1500);
		await tapTarget(p, 'next', 'popup'); // a deliberate tap a moment later still works
		await waitFor(p, s => s.app.ui.popup === 'start', 'the start window after a later tap on Next level', 8000);
		check(true, 'results: Next level answers a tap that comes later');
		await p.context().close();
	}

	// 2. landscape and tablet windows: the scene continues past the design area ------------
	for (const [vp, name] of [[{ width: 1280, height: 720 }, 'client_town_wide'], [{ width: 768, height: 1024 }, 'client_town_tablet']]) {
		const p = await openPage(browser, vp);
		await waitFor(p, s => s.app && s.app.screen && !s.app.transitioning, 'boot ' + name, 30000);
		await command(p, 'goto town');
		await onScreen(p, 'town');
		await sleep(900);
		await p.screenshot({ path: `${outDir}/${name}.png` });
		await command(p, 'open jukebox');
		await waitFor(p, st => st.app.ui && st.app.ui.popup === 'jukebox', 'the jukebox (' + name + ')', 8000);
		await sleep(900);
		await p.screenshot({ path: `${outDir}/${name.replace('town', 'jukebox')}.png` });
		await p.context().close();
	}

	// 3. tall phone with a 3x pixel ratio: backbuffer capped at 2x, taps still land ----------
	const tall = await openPage(browser, { width: 390, height: 844 }, 3);
	await waitFor(tall, s => s.app && s.app.screen && !s.app.transitioning, 'boot (tall)', 30000);
	const canvas = await tall.evaluate(() => ({ w: document.getElementById('canvas').width, dpr: window.__glowDpr }));
	check(canvas.dpr === 2 && canvas.w === 780, 'web: device pixel ratio capped at 2 (780 px wide canvas at 3x)', canvas);
	await command(tall, 'goto town');
	await onScreen(tall, 'town');
	await sleep(900);
	await tall.screenshot({ path: `${outDir}/client_town_tall.png` });
	await command(tall, 'open jukebox');
	await waitFor(tall, st => st.app.ui && st.app.ui.popup === 'jukebox', 'the jukebox (tall)', 8000);
	await sleep(900);
	await tall.screenshot({ path: `${outDir}/client_jukebox_tall.png` });
	await command(tall, 'close');
	await waitFor(tall, st => !st.app.ui.popup, 'the jukebox closed (tall)', 8000);
	await startLevelFromTown(tall);
	await sleep(900);
	await tall.screenshot({ path: `${outDir}/client_level_tall.png` });
	const final = await state(tall);
	if (final.errors && final.errors.length) errors.push(...final.errors.map(e => 'bridge: ' + e));
	await tall.context().close();

	// 4. Korean: the same screens, no missing glyph (WP-3)
	await koChecks(browser);

	// 5. the rooms of the town in both looks (WP-8)
	await roomChecks(browser);

	// 6. the songbook (WP-9)
	await songbookChecks(browser);
}

try {
	if (releaseMode) await releaseChecks(); else if (koOnly) await koChecks(browser); else if (roomsOnly) await roomChecks(browser); else if (songbookOnly) await songbookChecks(browser); else await debugChecks();
} catch (e) {
	errors.push('qa: ' + e.message);
} finally {
	await browser.close();
}

for (const l of consoleLines) if (!/INFO:|^\[[^\]]*\] log: $/.test(l)) console.log(l);
console.log('\n' + report.join('\n'));
if (errors.length) {
	console.log('\nERRORS:');
	for (const e of errors) console.log('  ' + e);
	process.exit(1);
}
console.log('\nOK: screenshots in ' + outDir);
