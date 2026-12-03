// GLOW service worker. Two jobs, and one rule above both: THIS FILE MUST NEVER STOP THE PAGE FROM OPENING.
//
// The rule. Every answer this worker gives goes through guarded(): any exception, rejected promise, missing or broken store,
// quota error or timeout ends in a plain fetch(req) (and, with no connection, in the copy held, if there is one). A
// request is never answered with a rejected promise. Every write to the stores goes through ONE queue (serial()), is
// idempotent, and a write that fails is noted (see the status call below) and ignored, never fatal. The first version of
// the shell part (02.12.2026) broke the live site: a store write threw ("Entry already exists") inside respondWith and
// the second visit of every player ended in net::ERR_FAILED. SHELL_ON below switches the shell part off in one place.
//
// Job 1, pictures and music: the web build ships the pictures of every district but the first one, and the music of every
// district but the first one and the jukebox songs but that district's own, as packs/<path>?v=<content hash> next to
// index.html (tools/gen_defold.py, client/packs.lua, client/music_gate.lua). GitHub Pages sends max-age=600 and gives EVERY
// file a new ETag at each release, so the browser's own cache would download every file again after each release. An
// address with ?v=<hash> never changes its content: once stored here it is answered from here, with no request at all. Only
// a response whose SHA-1 matches its v= is stored; storing a file drops the older versions of the same file. The same
// store serves web/glow_offline.js ("Download the whole game"). Cache glow-packs-1 holds what players have downloaded:
// this worker never deletes it.
//
// Job 2, the game itself ("the shell"): opens with no connection, and a release downloads only the files it changed.
// tools/build_web.sh writes shell.json next to index.html (tools/web_shell.py): the page, the engine, the archive and the
// page's scripts, each with its SHA-1, and `build`, the hash of the whole list. When the page is opened the worker asks the
// server for shell.json alone (a few KB, 4 s at most). Every file of that list is then answered from the store if a copy
// with that hash is held, and downloaded and kept otherwise: an unchanged file is never downloaded twice, however many
// releases pass. With no answer (no connection) the page gets the newest build of which every file is held. ONE PAGE LOAD
// IS SERVED FROM ONE BUILD: the navigation names the build for its client (resultingClientId; kept in memory and in the
// store, because the browser may stop this worker in the middle of a load), and a request of a page this worker did not
// serve (the very first visit, a hard reload) goes to the network untouched, so its files are never mixed with another
// build's. Only a response whose SHA-1 matches the list is stored. The first visit is over before this worker controls the
// page: the page then asks the worker to keep the files (web/engine_template.html, a while after the start).
//
// Stores: glow-shell-2 (shell) and glow-packs-1 (pictures, music). A preview of the site under /preview/ has a scope of its
// own and its own stores (name + "@" + scope): it never reads, writes or deletes the stores of the game at the root, and the
// worker of the root passes everything under /preview/ through untouched. On activation the shell stores of older versions
// of THIS scope (glow-shell-1 and so on, one of them half-filled by the broken release) are deleted.
//
// A page can ask this worker for its state: postMessage({type: 'glow-status'}, [port]) answers with the store names, the
// keep step, the builds held, whether the newest build is complete, and the errors this worker swallowed (the check
// tools/qa/offline_site_check.mjs reads it).
'use strict';
var SCOPE = self.registration.scope;
var scopePath = new URL(SCOPE).pathname;
var PREVIEW = /\/preview\/$/.test(scopePath);
var FAMILY = PREVIEW ? '@' + scopePath : '';
var CACHE = 'glow-packs-1' + FAMILY;      // never deleted by this worker: it holds the pictures and music players downloaded
var SHELL = 'glow-shell-2' + FAMILY;
var SHELL_ON = true;                      // false: the page's requests go to the network exactly as without the shell part
var SHELL_WAIT = 4000;                    // shell.json: ms
var STORE_WAIT = 5000;                    // one read of a store a page is waiting for: ms
var NAV_WAIT = 9000;                      // choosing what a navigation gets: ms
var WRITE_WAIT = 20000;                   // one job of the write queue (a hung store must not block the queue for ever)
var SDK = 'https://www.gstatic.com/firebasejs/';

function noop() {}
var SWALLOWED_MAX = 20;
var swallowed = [];
function swallow(where, err) {
	var m = where + ': ' + (err && err.name ? err.name + ' ' : '') + (err && err.message ? err.message : String(err));
	swallowed.push(m.slice(0, 220));
	if (swallowed.length > SWALLOWED_MAX) swallowed.shift();
	try { console.warn('glow-sw ' + m.slice(0, 220)); } catch (e) { /* no console */ }
}

function hex(buf) {
	var b = new Uint8Array(buf), s = '';
	for (var i = 0; i < b.length; i++) s += (b[i] < 16 ? '0' : '') + b[i].toString(16);
	return s;
}

// a promise that gives up after ms (the work goes on in the background; its result is ignored)
function within(ms, work) {
	return new Promise(function (resolve, reject) {
		var timer = setTimeout(function () { reject(new Error('timeout after ' + ms + ' ms')); }, ms);
		Promise.resolve(work).then(function (v) { clearTimeout(timer); resolve(v); }, function (err) { clearTimeout(timer); reject(err); });
	});
}

// ---- writes: one queue, idempotent, never fatal ---------------------------------------------------------------------
var chain = Promise.resolve();
// job() runs after every job queued before it; the returned promise rejects with the job's error, the queue goes on
function serial(job) {
	var run = chain.then(function () { return within(WRITE_WAIT, job()); });
	chain = run.then(noop, noop);
	return run;
}
// the same, for a caller that never wants an error: a failed write is noted and gone
function write(where, job) {
	return serial(job).catch(function (err) { swallow(where, err); });
}

var shellCache = null;
function shellStore() {
	if (!shellCache) shellCache = caches.open(SHELL).catch(function (err) { shellCache = null; throw err; });
	return shellCache;
}
var packsCache = null;
function packsStore() {
	if (!packsCache) packsCache = caches.open(CACHE).catch(function (err) { packsCache = null; throw err; });
	return packsCache;
}

// put that survives "Entry already exists" and the like: drop the entry, write once more (a second failure is the caller's).
// The first failure is kept (status call, "retried"): if it recurs on a real site, the check shows it instead of hiding it.
var retried = [];
async function putAgain(cache, key, make) {
	try {
		await cache.put(key, make());
	} catch (first) {
		retried.push(String(key && key.url || key).slice(-60) + ' :: ' + (first && first.name) + ': ' + (first && first.message));
		if (retried.length > SWALLOWED_MAX) retried.shift();
		await cache.delete(key);
		await cache.put(key, make());
	}
}
function jsonResponse(text) { return new Response(text, { headers: { 'Content-Type': 'application/json' } }); }

// ---- keys, lists ------------------------------------------------------------------------------------------------------
var ORDER = SCOPE + '__shell/order';
var CLIENTS = SCOPE + '__shell/clients';
function listKey(build) { return SCOPE + '__shell/' + build; }
function fileKey(rel, sum) { return SCOPE + '__file/' + rel + '?sha=' + sum; }

function safeRel(rel) { return typeof rel === 'string' && /^[A-Za-z0-9._\-\/]+$/.test(rel) && rel.indexOf('..') < 0 && rel.charAt(0) !== '/'; }
function validList(l) {
	if (!l || l.v !== 1 || typeof l.build !== 'string' || !l.files || typeof l.files !== 'object' || !l.files['index.html']) return false;
	for (var rel in l.files) if (!safeRel(rel) || typeof l.files[rel] !== 'string') return false;
	return true;
}

async function readJson(cache, key) {
	var hit = await cache.match(key);
	if (!hit) return null;
	try { return await hit.json(); } catch (err) { return null; }
}

var lists = {};                           // build -> its list (memory)
async function readList(cache, build) {
	if (typeof build !== 'string') return null;
	if (lists[build]) return lists[build];
	var l = await readJson(cache, listKey(build));
	if (!validList(l) || l.build !== build) return null;
	lists[build] = l;
	return l;
}

async function readOrder(cache) {
	var o = await readJson(cache, ORDER);
	return Array.isArray(o) ? o.filter(function (b) { return typeof b === 'string'; }) : [];
}

// the addresses of the files held, one listing (opening an entry per file just to ask "is it there" is slow)
async function heldKeys(cache) {
	var keys = await cache.keys(), have = {};
	for (var i = 0; i < keys.length; i++) have[keys[i].url] = true;
	return have;
}
function isComplete(have, list) {
	for (var rel in list.files) if (!have[fileKey(rel, list.files[rel])]) return false;
	return true;
}

// the lists held, newest first
async function heldLists(cache) {
	var order = await readOrder(cache), out = [];
	for (var i = 0; i < order.length; i++) {
		var l = await readList(cache, order[i]);
		if (l) out.push(l);
	}
	return out;
}

async function putJson(cache, key, value) {
	var text = JSON.stringify(value);
	var cur = await cache.match(key);
	if (cur) {
		try { if ((await cur.text()) === text) return; } catch (err) { /* rewrite it */ }
	}
	await putAgain(cache, key, function () { return jsonResponse(text); });
}

// Records a list as the newest. The newest list and the newest complete one are kept; the files of no kept list are dropped.
function remember(list) {
	return write('remember', async function () {
		var cache = await shellStore();
		var have = await heldKeys(cache);
		var order = await readOrder(cache);
		order = [list.build].concat(order.filter(function (b) { return b !== list.build; }));
		var keep = [], haveComplete = false;
		for (var i = 0; i < order.length; i++) {
			var l = order[i] === list.build ? list : await readList(cache, order[i]);
			if (!l) continue;
			var full = isComplete(have, l);
			if (i === 0 || (full && !haveComplete)) keep.push(l);
			else { await cache.delete(listKey(order[i])); delete lists[order[i]]; }
			if (full) haveComplete = true;
		}
		lists[list.build] = list;
		await putJson(cache, listKey(list.build), list);
		await putJson(cache, ORDER, keep.map(function (l) { return l.build; }));
		var wanted = {};
		keep.forEach(function (l) { for (var rel in l.files) wanted[fileKey(rel, l.files[rel])] = true; });
		var keys = await cache.keys();
		for (var k = 0; k < keys.length; k++) {
			var u = keys[k].url;
			if (u.indexOf(SCOPE + '__file/') === 0 && !wanted[u]) await cache.delete(keys[k]);
		}
	});
}

// ---- the server's list, and which list a page load is served from ------------------------------------------------------
async function freshList() {
	var ctl = new AbortController();
	var timer = setTimeout(function () { ctl.abort(); }, SHELL_WAIT);
	try {
		var res = await fetch(SCOPE + 'shell.json', { cache: 'no-store', signal: ctl.signal });
		if (res.status !== 200) return null;
		var list = await res.json();
		return validList(list) ? list : null;
	} catch (err) {
		return null;
	} finally {
		clearTimeout(timer);
	}
}

async function newestComplete(cache) {
	var have = await heldKeys(cache), held = await heldLists(cache);
	for (var i = 0; i < held.length; i++) if (isComplete(have, held[i])) return held[i];
	return null;
}

// ---- files of a list -------------------------------------------------------------------------------------------------
function fileResponse(body, type) {
	return new Response(body, { status: 200, headers: { 'Content-Type': type || 'application/octet-stream', 'Content-Length': String(body.byteLength) } });
}

// keeps a verified file; the answer waits for the write a moment (so a bulk download counts only what is held), never longer
async function keepFile(rel, sum, body, type) {
	var key = fileKey(rel, sum);
	var job = write('keep ' + rel, async function () {
		var cache = await shellStore();
		if (await cache.match(key)) return;
		await putAgain(cache, key, function () { return fileResponse(body, type); });
	});
	try { await within(3000, job); } catch (err) { /* the write goes on, or fails; the file still goes to the page */ }
}

// Fetches a file of the list from the network and keeps it when its SHA-1 matches. Returns the response for the page.
async function downloadFile(list, rel, modes) {
	var sum = list.files[rel], body = null, type = null;
	for (var i = 0; i < modes.length; i++) {
		var res = await fetch(SCOPE + rel, { cache: modes[i] });
		if (res.status !== 200) return res;
		body = await res.arrayBuffer();
		type = res.headers.get('Content-Type');
		if (hex(await crypto.subtle.digest('SHA-1', body)) === sum) {
			await keepFile(rel, sum, body, type);
			return fileResponse(body, type);
		}
		// not the file of this build (a stale copy on the way, or the next release is being published): once more
	}
	return fileResponse(body, type);
}

async function shellFile(cache, list, rel) {
	var hit = await within(STORE_WAIT, cache.match(fileKey(rel, list.files[rel])));
	if (hit) return hit;
	return downloadFile(list, rel, ['no-cache', 'reload']);
}

// ---- which page load is served from which build -------------------------------------------------------------------------
var clientBuild = {};                     // client id -> build (memory)
var blind = null;                         // a browser that gives no resultingClientId: the build of its last offline start
var CLIENTS_MAX = 12;

function bind(id, build) {
	clientBuild[id] = build;
	return write('bind', async function () {
		var cache = await shellStore();
		var map = await readJson(cache, CLIENTS);
		if (!map || typeof map !== 'object' || Array.isArray(map)) map = {};
		var ids = Object.keys(map);
		while (ids.length >= CLIENTS_MAX) delete map[ids.shift()];
		map[id] = build;
		await putAgain(cache, CLIENTS, function () { return jsonResponse(JSON.stringify(map)); });
	});
}

async function buildOf(cache, id) {
	if (id && clientBuild[id]) return clientBuild[id];
	if (id) {
		var map = await readJson(cache, CLIENTS);
		if (map && typeof map[id] === 'string') { clientBuild[id] = map[id]; return map[id]; }
		return null;
	}
	return blind && Date.now() - blind.at < 300000 ? blind.build : null;
}

function relOf(url) {
	if (url.origin !== self.location.origin || url.pathname.indexOf(scopePath) !== 0) return null;
	if (!PREVIEW && url.pathname.indexOf(scopePath + 'preview/') === 0) return null;
	var rel = url.pathname.slice(scopePath.length);
	return rel === '' ? 'index.html' : rel;
}

// ---- the answers ---------------------------------------------------------------------------------------------------
// A navigation to the page: the server's list, or with no answer the newest complete one held; the page is served from it.
async function answerPage(e, req) {
	var cache = await within(STORE_WAIT, shellStore());
	var choice = await within(NAV_WAIT, (async function () {
		var fresh = await freshList();
		if (fresh) { remember(fresh); return { list: fresh, offline: false }; }
		return { list: await newestComplete(cache), offline: true };
	})());
	var list = choice.list, id = e.resultingClientId;
	if (!list) return fetch(req);
	// no id to tie the page's later requests to this build: only an offline start (nothing else to serve from) goes on
	if (!id && !choice.offline) return fetch(req);
	if (id) { try { await within(1500, bind(id, list.build)); } catch (err) { /* the memory has it */ } }
	else blind = { build: list.build, at: Date.now() };
	lists[list.build] = list;
	return within(NAV_WAIT, shellFile(cache, list, 'index.html'));
}

// A file of the page: from the build the page was served from. A page this worker did not serve goes to the network.
async function answerFile(e, req, rel) {
	var cache = await within(STORE_WAIT, shellStore());
	var build = await within(STORE_WAIT, buildOf(cache, e.clientId));
	if (!build) return fetch(req);
	var list = await within(STORE_WAIT, readList(cache, build));
	if (!list || !list.files[rel]) return fetch(req);
	return shellFile(cache, list, rel);
}

// the copy held when everything else failed (no connection): the page of the newest complete build, or the file of the build
async function heldCopy(e, req, rel, page) {
	var cache = await within(STORE_WAIT, shellStore());
	var list = null;
	if (page) list = await within(STORE_WAIT, newestComplete(cache));
	else {
		var build = await within(STORE_WAIT, buildOf(cache, e.clientId));
		list = build ? await within(STORE_WAIT, readList(cache, build)) : null;
	}
	if (!list || !list.files[rel]) return null;
	return within(STORE_WAIT, cache.match(fileKey(rel, list.files[rel])));
}

// Every answer of this worker. work() builds it; anything that goes wrong ends in the network, then in the held copy.
function guarded(e, req, work, held) {
	e.respondWith((async function () {
		try {
			var res = await work();
			if (res) return res;
		} catch (err) {
			swallow('answer ' + req.url.slice(-50), err);
		}
		try {
			return await fetch(req);
		} catch (offline) {
			try {
				var copy = held ? await held() : null;
				if (copy) return copy;
			} catch (err2) { /* nothing held */ }
			return Response.error();
		}
	})());
}

function shellFetch(e, req, url) {
	if (!SHELL_ON) return;
	if (req.headers.has('range')) return;
	// the sign-in library: an address with its version in it never changes its content (not opaque ones: unreadable)
	if (url.href.indexOf(SDK) === 0) {
		guarded(e, req, async function () {
			var cache = await within(STORE_WAIT, shellStore());
			var hit = await within(STORE_WAIT, cache.match(req));
			if (hit) return hit;
			var res = await fetch(req);
			if (res.status === 200 && (res.type === 'basic' || res.type === 'cors')) {
				var copy = res.clone();
				write('sdk', async function () { await putAgain(await shellStore(), req, function () { return copy; }); });
			}
			return res;
		});
		return;
	}
	var rel = relOf(url);
	if (rel === null) return;
	var page = req.mode === 'navigate';
	if (page && rel !== 'index.html') return;
	guarded(e, req, function () { return page ? answerPage(e, req) : answerFile(e, req, rel); }, function () { return heldCopy(e, req, rel, page); });
}

// pictures and music: packs/<path>?v=<hash>
async function packsFile(req, url) {
	var cache = null;
	try { cache = await within(STORE_WAIT, packsStore()); } catch (err) { cache = null; }
	if (cache) {
		var hit = null;
		try { hit = await within(STORE_WAIT, cache.match(req)); } catch (err) { hit = null; }
		if (hit) return hit;
	}
	var res = await fetch(req);
	if (!cache || res.status !== 200) return res;
	var body = await res.arrayBuffer();
	var type = res.headers.get('Content-Type') || 'application/octet-stream';
	var v = url.searchParams.get('v');
	try {
		if (hex(await crypto.subtle.digest('SHA-1', body)).slice(0, v.length) === v) {
			try {
				await within(3000, write('pack ' + url.pathname.slice(-40), async function () {
					// the older versions of this file: the same address with another ?v= (found without listing the whole store)
					var keys = await cache.keys(req, { ignoreSearch: true });
					for (var i = 0; i < keys.length; i++) {
						var k = new URL(keys[i].url);
						if (k.pathname === url.pathname && k.search !== url.search) await cache.delete(keys[i]);
					}
					if (!(await cache.match(req))) await putAgain(cache, req, function () { return new Response(body, { status: 200, headers: { 'Content-Type': type } }); });
				}));
			} catch (err) { /* the write goes on, or fails; the file still goes to the game */ }
		}
	} catch (err) { /* no digest: the file still goes to the game */ }
	return new Response(body, { status: 200, headers: { 'Content-Type': type } });
}

// ---- keeping the files of a visit ----------------------------------------------------------------------------------------
var keepState = 'idle';                   // idle | running | done | offline | error
var keeping = null;

async function ensureFile(list, rel) {
	var cache = await shellStore();
	if (await cache.match(fileKey(rel, list.files[rel]))) return;
	// the browser's own copy first (the visit has just put it there), then the server
	await downloadFile(list, rel, ['default', 'no-cache', 'reload']);
}

function keep() {
	if (keeping) return keeping;
	keepState = 'running';
	keeping = (async function () {
		try {
			var list = await freshList();
			if (!list) { keepState = 'offline'; return; }
			await remember(list);
			for (var rel in list.files) await ensureFile(list, rel);
			await remember(list);
			keepState = 'done';
		} catch (err) {
			swallow('keep', err);
			keepState = 'error';
		} finally {
			keeping = null;
		}
	})();
	return keeping;
}

async function status() {
	var out = { v: 2, scope: scopePath, names: { shell: SHELL, packs: CACHE }, shellOn: SHELL_ON, keep: keepState, errors: swallowed.slice(), retried: retried.slice() };
	try {
		var cache = await shellStore();
		var held = await heldLists(cache), have = await heldKeys(cache);
		var fresh = await freshList();
		var list = fresh || held[0] || null;
		out.shell = { builds: held.map(function (l) { return l.build.slice(0, 10); }), fresh: !!fresh, build: list ? list.build.slice(0, 10) : null, files: list ? Object.keys(list.files).length : 0, complete: !!list && isComplete(have, list) };
		var pc = await packsStore();
		out.packs = (await pc.keys()).length;
	} catch (err) {
		out.error = String(err && err.message || err);
	}
	return out;
}

self.addEventListener('message', function (e) {
	var d = e.data, work = null;
	if (d === 'glow-shell-keep' || (d && d.type === 'glow-keep')) {
		if (SHELL_ON) work = keep();
	} else if (d && d.type === 'glow-status') {
		work = status().then(function (s) {
			var port = e.ports && e.ports[0];
			if (port) port.postMessage(s); else if (e.source) e.source.postMessage(s);
		});
	}
	if (work) e.waitUntil(work.catch(function (err) { swallow('message', err); }));
});

// ---- life cycle ---------------------------------------------------------------------------------------------------------
// the shell stores of older versions of THIS scope (a preview has its own): glow-shell-1, half-filled by the broken release, and so on
async function dropOldShells() {
	var names = await caches.keys();
	for (var i = 0; i < names.length; i++) {
		var m = /^glow-shell-(\d+)(@.*)?$/.exec(names[i]);
		if (m && (m[2] || '') === FAMILY && names[i] !== SHELL) await caches.delete(names[i]);
	}
}

self.addEventListener('install', function () { self.skipWaiting(); });
self.addEventListener('activate', function (e) {
	e.waitUntil((async function () {
		try { await within(8000, dropOldShells()); } catch (err) { swallow('activate', err); }
		try { await self.clients.claim(); } catch (err2) { /* the next visit is served */ }
	})());
});

self.addEventListener('fetch', function (e) {
	var req = e.request;
	if (req.method !== 'GET') return;
	var url = new URL(req.url);
	// the preview of the site lives under /preview/ with a worker and stores of its own: the root worker leaves it alone
	if (!PREVIEW && url.origin === self.location.origin && url.pathname.indexOf(scopePath + 'preview/') === 0) return;
	if (url.origin === self.location.origin && url.pathname.indexOf('/packs/') >= 0 && url.searchParams.get('v')) {
		guarded(e, req, function () { return packsFile(req, url); }, function () { return packsStore().then(function (c) { return c.match(req); }); });
		return;
	}
	shellFetch(e, req, url);
});
