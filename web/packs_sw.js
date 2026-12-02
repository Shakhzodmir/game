// GLOW: keeps the district pictures and the music of the web build between visits and between releases.
//
// The web build ships the pictures of every district but the first one, and the music of every district but the first
// one and the jukebox songs but that district's own, as packs/<path>?v=<content hash> next to index.html
// (tools/gen_defold.py, client/packs.lua, client/music_gate.lua). GitHub Pages sends max-age=600 and gives EVERY file a
// new ETag at each release, so the browser's own cache would download every file again after each release. An address
// with ?v=<hash> never changes its content: once stored here it is answered from here, with no request at all.
// Only a response whose SHA-1 matches its v= is stored (a captive portal page or a broken download never sticks);
// storing a file drops the older versions of the same file. Anything else goes to the network untouched.
'use strict';
var CACHE = 'glow-packs-1';

self.addEventListener('install', function () { self.skipWaiting(); });
self.addEventListener('activate', function (e) { e.waitUntil(self.clients.claim()); });

function hex(buf) {
	var b = new Uint8Array(buf), s = '';
	for (var i = 0; i < b.length; i++) s += (b[i] < 16 ? '0' : '') + b[i].toString(16);
	return s;
}

async function fromNetwork(req, url, cache) {
	var res = await fetch(req);
	if (!cache || res.status !== 200) return res;
	var body = await res.arrayBuffer();
	var out = new Response(body, { status: 200, headers: { 'Content-Type': res.headers.get('Content-Type') || 'application/octet-stream' } });
	try {
		var sum = hex(await crypto.subtle.digest('SHA-1', body));
		if (sum.slice(0, url.searchParams.get('v').length) === url.searchParams.get('v')) {
			var keys = await cache.keys();
			for (var i = 0; i < keys.length; i++) {
				var k = new URL(keys[i].url);
				if (k.pathname === url.pathname && k.search !== url.search) await cache.delete(keys[i]);
			}
			await cache.put(req, out.clone());
		}
	} catch (e) { /* no storage: the picture still goes to the game */ }
	return out;
}

// ---- The game itself: opens with no connection, and a release downloads only the files it changed -----------------
//
// tools/build_web.sh writes shell.json next to index.html (tools/web_shell.py): the page, the engine, the archive and
// the page's scripts, each with its SHA-1, and `build`, the hash of the whole list. When the page is opened the worker
// asks the server for shell.json alone (a few KB, 4 s at most). Every file of that list is then answered from here if
// a copy with that hash is held, and downloaded and kept otherwise: an unchanged file is never downloaded twice, however
// many releases pass. With no answer (no connection) the page gets the newest build of which every file is held, so
// the game starts offline; the save stays on the device and the cloud save catches up when the connection is back
// (client/cloud.lua retries by itself). One page load is served from ONE build: its files are never mixed with another
// build's. Only a response whose SHA-1 matches the list is stored. Without this worker the game works as before.
var SHELL = 'glow-shell-1';
// SWITCHED OFF (02.12.2026). On the live site the second visit did not open (net::ERR_FAILED): a write to the store
// threw ("Entry already exists", two writes of the list at once) and nothing caught it. While this is false every
// request of the page goes to the network exactly as before this code existed.
var SHELL_ON = false;
var SHELL_WAIT = 4000;
var SDK = 'https://www.gstatic.com/firebasejs/';
var scopePath = new URL(self.registration.scope).pathname;
var clientBuild = {};      // client id -> the list this page load is served from
var lastList = null;       // the list of the latest page load (a worker restarted in the middle of a load uses it)

function listKey(build) { return self.registration.scope + '__shell/' + build; }
function fileKey(rel, sum) { return self.registration.scope + '__file/' + rel + '?sha=' + sum; }

async function readList(cache, build) {
	var hit = await cache.match(listKey(build));
	return hit ? hit.json() : null;
}

async function complete(cache, list) {
	for (var rel in list.files) {
		if (!(await cache.match(fileKey(rel, list.files[rel])))) return false;
	}
	return true;
}

// the lists held, newest first
async function heldLists(cache) {
	var hit = await cache.match(listKey('order'));
	var order = hit ? await hit.json() : [];
	var out = [];
	for (var i = 0; i < order.length; i++) {
		var l = await readList(cache, order[i]);
		if (l) out.push(l);
	}
	return out;
}

async function remember(cache, list) {
	var hit = await cache.match(listKey('order'));
	var order = hit ? await hit.json() : [];
	order = [list.build].concat(order.filter(function (b) { return b !== list.build; }));
	// the newest list and the newest complete one are kept; the files of no kept list are dropped
	var keep = [], haveComplete = false;
	for (var i = 0; i < order.length; i++) {
		var l = order[i] === list.build ? list : await readList(cache, order[i]);
		if (!l) continue;
		var full = await complete(cache, l);
		if (i === 0 || (full && !haveComplete)) keep.push(l);
		else await cache.delete(listKey(order[i]));
		if (full) haveComplete = true;
	}
	await cache.put(listKey(list.build), new Response(JSON.stringify(list), { headers: { 'Content-Type': 'application/json' } }));
	await cache.put(listKey('order'), new Response(JSON.stringify(keep.map(function (l) { return l.build; })), { headers: { 'Content-Type': 'application/json' } }));
	var wanted = {};
	keep.forEach(function (l) { for (var rel in l.files) wanted[fileKey(rel, l.files[rel])] = true; });
	var keys = await cache.keys();
	for (var k = 0; k < keys.length; k++) {
		if (keys[k].url.indexOf('/__file/') >= 0 && !wanted[keys[k].url]) await cache.delete(keys[k]);
	}
}

async function freshList() {
	var ctl = new AbortController();
	var timer = setTimeout(function () { ctl.abort(); }, SHELL_WAIT);
	try {
		var res = await fetch(self.registration.scope + 'shell.json', { cache: 'no-store', signal: ctl.signal });
		if (res.status !== 200) return null;
		var list = await res.json();
		return list && list.v === 1 && list.build && list.files && list.files['index.html'] ? list : null;
	} catch (e) {
		return null;
	} finally {
		clearTimeout(timer);
	}
}

// which list a new page load is served from: the server's, or with no connection the newest one held completely
async function chooseList(cache) {
	var fresh = await freshList();
	if (fresh) {
		await remember(cache, fresh);
		return fresh;
	}
	var held = await heldLists(cache);
	for (var i = 0; i < held.length; i++) {
		if (await complete(cache, held[i])) return held[i];
	}
	return null;
}

async function shellFile(cache, list, rel, modes) {
	var sum = list.files[rel], key = fileKey(rel, sum);
	var hit = await cache.match(key);
	if (hit) return hit;
	var res = null, body = null;
	modes = modes || ['no-cache', 'reload'];
	for (var i = 0; i < modes.length; i++) {
		res = await fetch(self.registration.scope + rel, { cache: modes[i] });
		if (res.status !== 200) return res;
		body = await res.arrayBuffer();
		var out = new Response(body, { status: 200, headers: {
			'Content-Type': res.headers.get('Content-Type') || 'application/octet-stream',
			'Content-Length': String(body.byteLength)
		} });
		if (hex(await crypto.subtle.digest('SHA-1', body)) === sum) {
			try { await cache.put(key, out.clone()); } catch (e) { /* no storage: the file still goes to the page */ }
			return out;
		}
		// not the file of this build (a stale copy on the way, or the next release is being published): once more
		res = out;
	}
	return res;
}

function relOf(url) {
	if (url.origin !== self.location.origin || url.pathname.indexOf(scopePath) !== 0) return null;
	var rel = url.pathname.slice(scopePath.length);
	return rel === '' ? 'index.html' : rel;
}

function shellFetch(e, req, url) {
	if (!SHELL_ON) return;
	// the sign-in library: an address with its version in it never changes its content
	if (url.href.indexOf(SDK) === 0) {
		e.respondWith((async function () {
			var cache = null;
			try { cache = await caches.open(SHELL); } catch (err) { return fetch(req); }
			var hit = await cache.match(req);
			if (hit) return hit;
			var res = await fetch(req);
			if (res.status === 200 && res.type !== 'opaque') { try { await cache.put(req, res.clone()); } catch (err2) { /* no storage */ } }
			return res;
		})());
		return;
	}
	var rel = relOf(url);
	if (rel === null) return;
	var page = req.mode === 'navigate';
	if (page && rel !== 'index.html') return;
	e.respondWith((async function () {
		var cache = null;
		try { cache = await caches.open(SHELL); } catch (err) { return fetch(req); }
		var list;
		if (page) {
			list = await chooseList(cache);
			lastList = list;
			if (list && e.resultingClientId) clientBuild[e.resultingClientId] = list;
		} else {
			list = clientBuild[e.clientId] || lastList;
			if (!list) {
				var held = await heldLists(cache);
				list = lastList = held[0] || null;
			}
		}
		if (!list || !list.files[rel]) return fetch(req);
		return shellFile(cache, list, rel);
	})());
}

// The first visit is over before this worker controls the page, so nothing went through it. The page then asks for
// the files to be kept (web/engine_template.html, a while after the start): they come from the browser's own cache,
// where the visit has just put them, and from then on the game opens with no connection.
self.addEventListener('message', function (e) {
	if (e.data !== 'glow-shell-keep' || !SHELL_ON) return;
	e.waitUntil((async function () {
		try {
			var cache = await caches.open(SHELL);
			var list = await freshList();
			if (!list) return;
			await remember(cache, list);
			for (var rel in list.files) await shellFile(cache, list, rel, ['default', 'no-cache']);
			await remember(cache, list);
		} catch (err) { /* the next visit tries again */ }
	})());
});


self.addEventListener('fetch', function (e) {
	var req = e.request;
	if (req.method !== 'GET') return;
	var url = new URL(req.url);
	if (url.pathname.indexOf('/packs/') < 0 || !url.searchParams.get('v')) { shellFetch(e, req, url); return; }
	e.respondWith((async function () {
		var cache = null;
		try { cache = await caches.open(CACHE); } catch (err) { cache = null; }
		if (cache) {
			var hit = await cache.match(req);
			if (hit) return hit;
		}
		return fromNetwork(req, url, cache);
	})());
});
