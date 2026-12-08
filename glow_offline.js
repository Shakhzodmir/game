// "Download the whole game" (settings window, client/offline.lua): fetches every picture and every music file the game keeps
// on the server (packs/<path>?v=<hash>) so that the game works with no connection. The BYTES NEVER GO TO LUA: the game gives
// this script the list of addresses once (window.glowOffline.scan / start), this script asks the page's service worker for
// each of them (web/packs_sw.js verifies the SHA-1 against ?v= and keeps the file in its glow-packs store; a file already
// held is answered from there with no request at all, so a stopped download resumes where it stopped), two or three at a
// time, and the game reads a one-line status (window.glowOffline.status) about once a second.
//
//   glowOffline.supported()       -> "1" | "0"   (a secure page, service workers, Cache API)
//   glowOffline.scan([[url, bytes], ...])        what is held already (async); url is relative to the page
//   glowOffline.start([[url, bytes], ...])       download what is not held (the list may be left out after a scan);
//                                                 also asks the browser not to clear the site's storage (storage.persist)
//   glowOffline.status()          -> "state;filesDone;filesTotal;bytesDone;bytesTotal"
//     state: scanning | idle (something left to download) | running | done | failed (no connection, a try later resumes)
//            | space (the device is full) | unsupported (no service worker controls the page: the button is not shown)
// bytes are the sizes of the registry the game passed (client/assets_index.lua), not what went over the wire.
(function () {
	'use strict';
	var PARALLEL = 3;
	var RETRIES = 2;          // a failed request is tried again this many times (after 1 s, then 3 s) before the download stops
	var st = { state: 'scanning', done: 0, total: 0, bytesDone: 0, bytesTotal: 0 };
	var items = [];           // {url, abs, bytes, held}
	var running = false;
	var scanning = null;
	var packsName = null;

	function supported() {
		return !!(window.isSecureContext && navigator.serviceWorker && window.caches && window.fetch);
	}
	function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }

	function setList(list) {
		items = [];
		if (!Array.isArray(list)) return;
		for (var i = 0; i < list.length; i++) {
			var e = list[i];
			if (!Array.isArray(e) || typeof e[0] !== 'string' || e[0].indexOf('packs/') !== 0) continue;
			items.push({ url: e[0], abs: new URL(e[0], document.baseURI).href, bytes: Math.max(0, +e[1] || 0), held: false });
		}
	}
	function recount() {
		var done = 0, bd = 0, bt = 0;
		for (var i = 0; i < items.length; i++) { bt += items[i].bytes; if (items[i].held) { done++; bd += items[i].bytes; } }
		st.done = done; st.total = items.length; st.bytesDone = bd; st.bytesTotal = bt;
	}

	// the page must be controlled by a worker (the first seconds of the first visit it is not); and which store is its packs store.
	// The worker that CONTROLS the page is the one asked (not serviceWorker.ready: it may be the game's worker above a preview)
	async function controlled() {
		if (!navigator.serviceWorker.controller) {
			await Promise.race([navigator.serviceWorker.ready, sleep(6000)]);
			if (!navigator.serviceWorker.controller) {
				await Promise.race([
					new Promise(function (r) { navigator.serviceWorker.addEventListener('controllerchange', function () { r(); }, { once: true }); }),
					sleep(3000),
				]);
			}
		}
		var ctl = navigator.serviceWorker.controller;
		if (!ctl) return false;
		if (!packsName) {
			packsName = await new Promise(function (resolve) {
				var ch = new MessageChannel(), t = setTimeout(function () { resolve(null); }, 4000);
				ch.port1.onmessage = function (ev) { clearTimeout(t); resolve(ev.data && ev.data.names && ev.data.names.packs || null); };
				try { ctl.postMessage({ type: 'glow-status' }, [ch.port2]); } catch (e) { clearTimeout(t); resolve(null); }
			});
		}
		return true;
	}

	async function markHeld() {
		var held = {};
		if (packsName) {
			var cache = await caches.open(packsName);
			var keys = await cache.keys();
			for (var i = 0; i < keys.length; i++) held[keys[i].url] = true;
		}
		for (var j = 0; j < items.length; j++) items[j].held = !!held[items[j].abs];
		recount();
	}

	function scan(list) {
		if (running) return 'busy';
		if (list) setList(list);
		if (!supported()) { st.state = 'unsupported'; return 'ok'; }
		st.state = 'scanning';
		scanning = (async function () {
			try {
				if (!(await controlled())) { st.state = 'unsupported'; return; }
				await markHeld();
				if (!running) st.state = st.done >= st.total ? 'done' : 'idle';
			} catch (e) {
				if (!running) st.state = 'unsupported';
			}
		})();
		return 'ok';
	}

	async function fetchOne(item) {
		for (var tries = 0; tries <= RETRIES; tries++) {
			try {
				var res = await fetch(item.abs);
				if (!res.ok) throw new Error('status ' + res.status);
				await res.arrayBuffer();           // JS memory for a moment, never Lua's
				return true;
			} catch (e) {
				if (tries < RETRIES) await sleep(tries === 0 ? 1000 : 3000);
			}
		}
		return false;
	}

	async function run() {
		running = true;
		st.state = 'running';
		var failed = false;
		try {
			if (scanning) await scanning;
			if (st.state === 'unsupported' || !packsName) { st.state = 'unsupported'; return; }
			await markHeld();
			st.state = 'running';
			var pending = items.filter(function (i) { return !i.held; });
			var next = 0;
			var lanes = [];
			for (var l = 0; l < PARALLEL; l++) {
				lanes.push((async function () {
					while (!failed && next < pending.length) {
						var item = pending[next++];
						if (await fetchOne(item)) { item.held = true; recount(); } else failed = true;
					}
				})());
			}
			await Promise.all(lanes);
			// what the worker did not keep (a full device, a file whose hash did not match) is not "downloaded"
			await markHeld();
			if (st.done >= st.total) { st.state = 'done'; return; }
			var space = false;
			try {
				var est = await navigator.storage.estimate();
				var left = 0;
				for (var i = 0; i < items.length; i++) if (!items[i].held) left += items[i].bytes;
				space = !failed && est && est.quota && est.usage !== undefined && est.quota - est.usage < left * 1.1;
			} catch (e) { space = false; }
			st.state = space ? 'space' : 'failed';
		} catch (e) {
			st.state = 'failed';
		} finally {
			running = false;
		}
	}

	function start(list) {
		if (running) return 'busy';
		if (list) setList(list);
		if (!items.length) return 'empty';
		if (!supported()) { st.state = 'unsupported'; return 'unsupported'; }
		// ask the browser to keep the site's storage (Chrome decides by itself, Safari may ask); never blocks the download
		try { if (navigator.storage && navigator.storage.persist) navigator.storage.persist().catch(function () {}); } catch (e) { /* no storage manager */ }
		run();
		return 'ok';
	}

	window.glowOffline = {
		supported: function () { return supported() ? '1' : '0'; },
		scan: scan,
		start: start,
		status: function () { return [st.state, st.done, st.total, st.bytesDone, st.bytesTotal].join(';'); },
	};
})();
