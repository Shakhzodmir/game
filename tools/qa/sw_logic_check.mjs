// The logic of web/packs_sw.js, run in Node against a fake browser: a Cache API that can fail in every way a real one does
// (and throws "Entry already exists" when two puts of one key overlap), a fake server with a delay, fake page loads.
//   node tools/qa/sw_logic_check.mjs        (no browser, a few seconds; CI runs it)
// What it pins: a request is NEVER answered with a rejected promise, whatever breaks (store cannot open, put always fails,
// a read hangs, shell.json is garbage, quota, no connection); writes are serialised (no two puts of a key at once) and
// idempotent; a release downloads only the changed files; a page load never mixes two builds, also after the worker was
// restarted; old shell stores of the scope are deleted and the packs store never; a preview scope is isolated from the root.
import vm from 'vm';
import fs from 'fs';
import path from 'path';
import crypto, { webcrypto } from 'crypto';
import { fileURLToPath } from 'url';

const here = path.dirname(fileURLToPath(import.meta.url));
// SW_FILE=<path> runs the same checks on another version of the worker (to see an old one fail)
const SRC = fs.readFileSync(process.env.SW_FILE || path.join(here, '..', '..', 'web', 'packs_sw.js'), 'utf8');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const sha1 = (b) => crypto.createHash('sha1').update(b).digest('hex');
const rnd = (lo, hi) => lo + Math.random() * (hi - lo);

let passed = 0, failed = 0;
function check(name, ok, detail) {
	if (ok) passed++; else { failed++; console.log('FAIL ' + name + (detail ? ' :: ' + detail : '')); }
}

// ---- a fake origin -------------------------------------------------------------------------------------------------
function makeServer() {
	const s = { files: {}, down: false, log: [], delay: [2, 12], garbageShell: false };
	s.list = () => {
		const files = {};
		for (const k of Object.keys(s.files)) files[k] = sha1(s.files[k]);
		return { v: 1, build: sha1(JSON.stringify(files)), files };
	};
	s.set = (files) => { s.files = {}; for (const k in files) s.files[k] = Buffer.from(files[k]); };
	s.fetch = async (input, init) => {
		const url = new URL(typeof input === 'string' ? input : input.url);
		const mode = (init && init.cache) || (typeof input === 'object' && input.cache) || 'default';
		s.log.push({ path: url.pathname + url.search, mode });
		const d = rnd(s.delay[0], s.delay[1]);
		await new Promise((res, rej) => {
			const t = setTimeout(res, d);
			if (init && init.signal) init.signal.addEventListener('abort', () => { clearTimeout(t); rej(Object.assign(new Error('aborted'), { name: 'AbortError' })); });
		});
		if (s.down) throw new TypeError('Failed to fetch');
		const rel = url.pathname.replace(/^\/game\/(preview\/)?/, '') || 'index.html';
		if (rel === 'shell.json') {
			if (s.garbageShell) return new Response('<html>captive portal</html>', { status: 200, headers: { 'Content-Type': 'text/html' } });
			return new Response(JSON.stringify(s.list()), { status: 200, headers: { 'Content-Type': 'application/json' } });
		}
		if (url.pathname.includes('/packs/')) {
			const f = s.packs && s.packs[url.pathname];
			if (!f) return new Response('nope', { status: 404 });
			return new Response(f, { status: 200, headers: { 'Content-Type': 'image/png' } });
		}
		if (s.files[rel]) return new Response(s.files[rel], { status: 200, headers: { 'Content-Type': rel.endsWith('.html') ? 'text/html' : 'application/octet-stream' } });
		return new Response('missing', { status: 404 });
	};
	return s;
}

// ---- a fake Cache API ----------------------------------------------------------------------------------------------
function makeCaches(cfg) {
	const stores = new Map();
	const stats = { collisions: 0, puts: 0, putFails: 0, failedOnce: new Set() };
	const keyOf = (r) => (typeof r === 'string' ? r : r.url);
	const mkCache = (name) => {
		const entries = new Map(), inflight = new Set();
		return {
			name, entries,
			async put(req, res) {
				if (cfg.putFails) { stats.putFails++; throw Object.assign(new Error('Quota exceeded'), { name: 'QuotaExceededError' }); }
				const key = keyOf(req);
				// a put that fails once per key, as the live store did, and works when the entry is deleted and written again
				if (cfg.flakyPut && !stats.failedOnce.has(key)) {
					stats.failedOnce.add(key);
					throw Object.assign(new Error("Failed to execute 'put' on 'Cache': Entry already exists"), { name: 'InvalidAccessError' });
				}
				if (inflight.has(key)) {
					stats.collisions++;
					if (cfg.strictPuts) throw Object.assign(new Error('Failed to execute \'put\' on \'Cache\': Entry already exists'), { name: 'InvalidAccessError' });
				}
				inflight.add(key);
				try {
					const body = Buffer.from(await res.arrayBuffer());
					await sleep(rnd(1, 6));
					entries.set(key, { status: res.status, headers: [...res.headers.entries()], body });
					stats.puts++;
				} finally { inflight.delete(key); }
			},
			async match(req) {
				if (cfg.matchHangs) return new Promise(() => {});
				await sleep(rnd(0, 3));
				const e = entries.get(keyOf(req));
				return e ? new Response(e.body, { status: e.status, headers: e.headers }) : undefined;
			},
			async keys(req, opts) {
				await sleep(rnd(0, 3));
				let all = [...entries.keys()];
				if (req) {
					const u = new URL(keyOf(req));
					all = all.filter((k) => (opts && opts.ignoreSearch) ? new URL(k).pathname === u.pathname : k === u.href);
				}
				return all.map((url) => ({ url }));
			},
			async delete(req) { return entries.delete(keyOf(req)); },
		};
	};
	return {
		stores, stats,
		api: {
			async open(name) {
				if (cfg.openFails) throw Object.assign(new Error('The user denied permission to access the database'), { name: 'SecurityError' });
				if (!stores.has(name)) stores.set(name, mkCache(name));
				return stores.get(name);
			},
			async keys() { return [...stores.keys()]; },
			async delete(name) { return stores.delete(name); },
			async has(name) { return stores.has(name); },
		},
	};
}

// ---- one worker instance in a sandbox ------------------------------------------------------------------------------
function startWorker({ server, caches, scope = 'http://x.test/game/', fast = true }) {
	const handlers = {};
	const sandbox = {
		console: { warn() {}, error() {}, log() {} },
		setTimeout, clearTimeout, Response, Request, Headers, URL, AbortController, crypto: globalThis.crypto || webcrypto,
		fetch: (a, b) => server.fetch(a, b),
		caches: caches.api,
	};
	sandbox.self = sandbox;
	sandbox.registration = { scope };
	sandbox.location = { origin: new URL(scope).origin };
	sandbox.addEventListener = (t, fn) => { handlers[t] = fn; };
	sandbox.skipWaiting = () => {};
	sandbox.clients = { claim: async () => { sandbox.claimed = true; } };
	vm.createContext(sandbox);
	vm.runInContext(SRC, sandbox, { filename: 'packs_sw.js' });
	if (fast) vm.runInContext('STORE_WAIT = 300; NAV_WAIT = 900; WRITE_WAIT = 700; SHELL_WAIT = 250;', sandbox);
	const w = { sandbox, handlers, scope };
	// a fetch event: returns {handled, response: Promise} (response resolves or rejects as respondWith's promise does)
	w.fetchEvent = (url, { mode = 'cors', clientId = '', resultingClientId = '', headers = {} } = {}) => {
		const req = { url, method: 'GET', mode, cache: 'default', headers: new Headers(headers) };
		let answer = null;
		const ev = { request: req, clientId, resultingClientId, respondWith(p) { answer = Promise.resolve(p); }, waitUntil() {} };
		handlers.fetch(ev);
		return { handled: answer !== null, response: answer };
	};
	w.message = (data) => {
		const waits = [];
		return new Promise((res) => {
			setTimeout(() => res({ noAnswer: true, keep: null, names: {}, errors: [] }), 3000);
			const port = { postMessage: (v) => res(v) };
			handlers.message({ data, ports: [port], waitUntil: (p) => { waits.push(p); Promise.resolve(p).then(() => { if (!/glow-status/.test(JSON.stringify(data))) res(null); }); } });
		});
	};
	w.activate = async () => { let p; handlers.activate({ waitUntil: (x) => { p = x; } }); await p; };
	return w;
}

const text = async (r) => (r ? Buffer.from(await r.arrayBuffer()).toString('utf8') : null);

// a page load: the navigation, then the page's files (4 at a time, any order). Returns {page: text, files: {rel: text}, errors}
async function pageLoad(w, server, clientId, list) {
	const out = { page: null, files: {}, errors: [], statuses: {} };
	const base = w.scope;
	const nav = w.fetchEvent(base, { mode: 'navigate', resultingClientId: clientId });
	if (!nav.handled) { out.errors.push('navigation not handled'); return out; }
	try { const r = await nav.response; out.page = await text(r); out.statuses.page = r.status; } catch (e) { out.errors.push('NAV REJECTED ' + e); return out; }
	const rels = Object.keys(list.files).filter((r) => r !== 'index.html').sort(() => Math.random() - 0.5);
	let i = 0;
	await Promise.all([0, 1, 2, 3].map(async () => {
		while (i < rels.length) {
			const rel = rels[i++];
			const ev = w.fetchEvent(base + rel, { clientId });
			try {
				if (!ev.handled) { out.files[rel] = '(not handled: network)'; continue; }
				const r = await ev.response;
				out.files[rel] = await text(r); out.statuses[rel] = r.status;
			} catch (e) { out.errors.push('REJECTED ' + rel + ' ' + e); }
		}
	}));
	return out;
}
const sameAs = (res, files) => res.errors.length === 0 && res.page === files['index.html'] && Object.keys(files).filter((r) => r !== 'index.html').every((r) => res.files[r] === files[r]);

const A = { 'index.html': '<html>build A</html>', 'dmloader.js': 'loader A', 'GLOW.wasm': 'wasm bytes A', 'archive/g0.arcd': 'archive piece 0', 'archive/g1.arcd': 'archive piece 1', 'glow_auth.js': 'auth A' };
const B = { ...A, 'glow_auth.js': 'auth B (a release)', 'index.html': '<html>build B</html>' };
const text2 = (o) => o;

async function scenario(name, fn) {
	try { await fn(); } catch (e) { failed++; console.log('FAIL ' + name + ' :: threw ' + (e && e.stack || e)); }
}

// 1. an ordinary life: online, then offline, from the worker
await scenario('ordinary', async () => {
	const server = makeServer(); server.set(A);
	const caches = makeCaches({});
	const w = startWorker({ server, caches });
	const l1 = server.list();
	const r1 = await pageLoad(w, server, 'c1', l1);
	check('first load through the worker serves build A', sameAs(r1, A), JSON.stringify(r1.errors));
	await w.message('glow-shell-keep');
	const st = await w.message({ type: 'glow-status' });
	check('status: kept and complete', st.keep === 'done' && st.shell && st.shell.complete, JSON.stringify(st));
	check('status: names and scope', st.names.shell === 'glow-shell-2' && st.names.packs === 'glow-packs-1', JSON.stringify(st.names));
	server.down = true; server.log = [];
	const r2 = await pageLoad(w, server, 'c2', l1);
	check('offline load serves build A from the store', sameAs(r2, A), JSON.stringify(r2.errors) + ' ' + r2.page);
	check('offline: nothing but shell.json attempts hit the server', server.log.every((x) => x.path.endsWith('shell.json')), JSON.stringify(server.log.slice(0, 3)));
	check('no collisions of puts', caches.stats.collisions === 0, String(caches.stats.collisions));
	check('nothing swallowed in a clean run', (await w.message({ type: 'glow-status' })).errors.length === 0, JSON.stringify((await w.message({ type: 'glow-status' })).errors));
});

// 2. a release downloads only what changed; never two builds in one page load
await scenario('release and no mixing', async () => {
	const server = makeServer(); server.set(A);
	const caches = makeCaches({});
	const w = startWorker({ server, caches });
	await pageLoad(w, server, 'c1', server.list());
	await w.message('glow-shell-keep');
	server.set(B); server.log = [];
	const lB = server.list();
	// c1 stays open on A while c2 loads B, interleaved
	const rB = await pageLoad(w, server, 'c2', lB);
	check('after a release the page runs build B', sameAs(rB, B), JSON.stringify(rB.errors));
	const fetched = server.log.map((x) => x.path.replace('/game/', '')).filter((p) => !p.endsWith('shell.json'));
	check('only the changed files are downloaded', fetched.sort().join(',') === 'glow_auth.js,index.html', fetched.join(','));
	// the old page (client c1, build A) asks for a file now: it gets A's file
	const ev = w.fetchEvent(w.scope + 'glow_auth.js', { clientId: 'c1' });
	check('an older page keeps its own build (no mixing)', (await text(await ev.response)) === A['glow_auth.js']);
	const ev2 = w.fetchEvent(w.scope + 'glow_auth.js', { clientId: 'c2' });
	check('the newer page gets its build', (await text(await ev2.response)) === B['glow_auth.js']);
	// the worker is stopped and started again in the middle of the loads: the memory is gone, the store remembers
	const w2 = startWorker({ server, caches });
	const ev3 = w2.fetchEvent(w2.scope + 'glow_auth.js', { clientId: 'c1' });
	check('after a restart the older page still gets its own build', (await text(await ev3.response)) === A['glow_auth.js']);
	const ev4 = w2.fetchEvent(w2.scope + 'glow_auth.js', { clientId: 'c2' });
	check('after a restart the newer page still gets its build', (await text(await ev4.response)) === B['glow_auth.js']);
	// a client this worker did not serve (the very first visit, a hard reload) is answered by the network, not from the store
	server.log = [];
	const ev5 = w2.fetchEvent(w2.scope + 'dmloader.js', { clientId: 'never-seen' });
	await ev5.response;
	check('a page the worker did not serve goes to the network', server.log.some((x) => x.path.endsWith('dmloader.js')), JSON.stringify(server.log));
	// the request with no client id at all (browser UI, a worker): network
	const ev6 = w2.fetchEvent(w2.scope + 'favicon.png', { clientId: '' });
	check('a request with no client goes to the network (404 here)', (await ev6.response).status === 404);
});

// 3. the live failure: overlapping writes. Strict puts throw "Entry already exists" when two writes of one key overlap.
await scenario('overlapping writes', async () => {
	const server = makeServer(); server.set(A);
	server.delay = [20, 90];
	const caches = makeCaches({ strictPuts: true });
	const w = startWorker({ server, caches, fast: false });
	const l = server.list();
	// three navigations, the keep step and file requests all at once, twice
	const jobs = [];
	for (let round = 0; round < 2; round++) {
		jobs.push(pageLoad(w, server, 'p' + round + 'a', l), pageLoad(w, server, 'p' + round + 'b', l), pageLoad(w, server, 'p' + round + 'c', l));
		jobs.push(w.message('glow-shell-keep'), w.message('glow-shell-keep'));
		await sleep(15);
	}
	const res = await Promise.all(jobs);
	const loads = res.filter((r) => r && r.files);
	check('every overlapping load is served (no rejection)', loads.every((r) => r.errors.length === 0), JSON.stringify(loads.map((r) => r.errors)));
	check('every overlapping load is build A', loads.every((r) => sameAs(r, A)));
	check('no two puts of one key ever overlapped', caches.stats.collisions === 0, 'collisions ' + caches.stats.collisions);
	const st = await w.message({ type: 'glow-status' });
	check('the store ends up complete', st.shell && st.shell.complete && st.errors.length === 0, JSON.stringify(st));
});

// 4. every way the store can break: the page still opens (the network answers)
const FAULTS = {
	'the store cannot be opened': { openFails: true },
	'every put fails (quota)': { putFails: true },
	'a read never answers': { matchHangs: true },
};
for (const [label, cfg] of Object.entries(FAULTS)) {
	await scenario(label, async () => {
		const server = makeServer(); server.set(A);
		const caches = makeCaches(cfg);
		const w = startWorker({ server, caches });
		const r = await pageLoad(w, server, 'c1', server.list());
		check(label + ': the page opens and every file arrives', sameAs(r, A), JSON.stringify(r.errors) + ' page=' + String(r.page).slice(0, 40));
		const p = w.fetchEvent(w.scope + 'packs/x.png?v=' + sha1(Buffer.from('png')).slice(0, 10));
		server.packs = { '/game/packs/x.png': Buffer.from('png') };
		const pr = await p.response;
		check(label + ': a picture request is answered', pr && pr.status === 200 && (await text(pr)) === 'png');
	});
}

// 4b. the first write of every key fails with "Entry already exists": the worker deletes the entry and writes again
await scenario('flaky puts heal', async () => {
	const server = makeServer(); server.set(A);
	const caches = makeCaches({ flakyPut: true });
	const w = startWorker({ server, caches });
	const r = await pageLoad(w, server, 'c1', server.list());
	check('flaky puts: the page opens', sameAs(r, A), JSON.stringify(r.errors));
	await w.message('glow-shell-keep');
	const st = await w.message({ type: 'glow-status' });
	check('flaky puts: the store still ends complete, nothing swallowed', st.shell && st.shell.complete && st.errors.length === 0, JSON.stringify(st));
	check('flaky puts: the first failures are reported, not hidden', st.retried.length > 0 && /Entry already exists/.test(st.retried[0]), JSON.stringify(st.retried));
	server.down = true;
	const r2 = await pageLoad(w, server, 'c2', server.list());
	check('flaky puts: and the game opens offline', sameAs(r2, A));
});

// 5. no connection and nothing held; garbage instead of shell.json
await scenario('no connection, nothing held', async () => {
	const server = makeServer(); server.set(A); server.down = true;
	const w = startWorker({ server, caches: makeCaches({}) });
	const nav = w.fetchEvent(w.scope, { mode: 'navigate', resultingClientId: 'c1' });
	let r = null, rejected = false;
	try { r = await nav.response; } catch (e) { rejected = true; }
	check('no connection and an empty store: the answer is a network error, not a rejected promise', !rejected && r && r.type === 'error', String(rejected));
});
await scenario('garbage shell.json', async () => {
	const server = makeServer(); server.set(A); server.garbageShell = true;
	const w = startWorker({ server, caches: makeCaches({}) });
	const nav = w.fetchEvent(w.scope, { mode: 'navigate', resultingClientId: 'c1' });
	const r = await nav.response;
	check('a captive-portal page instead of shell.json: the page comes from the network', (await text(r)) === A['index.html']);
});
await scenario('a corrupt store', async () => {
	const server = makeServer(); server.set(A);
	const caches = makeCaches({});
	const w = startWorker({ server, caches });
	const c = await caches.api.open('glow-shell-2');
	const j = (o) => new Response(typeof o === 'string' ? o : JSON.stringify(o));
	await c.put('http://x.test/game/__shell/order', j('{not json'));
	await c.put('http://x.test/game/__shell/bbbb', j({ v: 1, build: 'bbbb' }));
	await c.put('http://x.test/game/__shell/clients', j('[1,2]'));
	await c.put('http://x.test/game/__file/index.html?sha=f00d', new Response('not the page'));
	const r = await pageLoad(w, server, 'c1', server.list());
	check('a corrupt store does not hurt: build A is served', sameAs(r, A), JSON.stringify(r.errors));
	await w.message('glow-shell-keep');
	server.down = true;
	const r2 = await pageLoad(w, server, 'c2', server.list());
	check('and heals: offline works after the next keep', sameAs(r2, A));
});

// 6. old shell stores go, the packs store stays; a preview is isolated from the root
await scenario('stores on activate', async () => {
	const server = makeServer();
	for (const [scope, label] of [['http://x.test/game/', 'root'], ['http://x.test/game/preview/', 'preview']]) {
		const caches = makeCaches({});
		for (const n of ['glow-shell-1', 'glow-shell-1@/game/preview/', 'glow-shell-2', 'glow-shell-2@/game/preview/', 'glow-packs-1', 'glow-packs-1@/game/preview/', 'other']) await caches.api.open(n);
		const w = startWorker({ server, caches, scope });
		await w.activate();
		const left = [...caches.stores.keys()].sort();
		const want = label === 'root'
			? ['glow-packs-1', 'glow-packs-1@/game/preview/', 'glow-shell-1@/game/preview/', 'glow-shell-2', 'glow-shell-2@/game/preview/', 'other']
			: ['glow-packs-1', 'glow-packs-1@/game/preview/', 'glow-shell-1', 'glow-shell-2', 'glow-shell-2@/game/preview/', 'other'];
		check(label + ' worker deletes only the old shell stores of its own scope', JSON.stringify(left) === JSON.stringify(want.sort()), JSON.stringify(left));
		check(label + ' worker claims the open pages', w.sandbox.claimed === true);
	}
});
await scenario('preview isolation', async () => {
	const server = makeServer(); server.set(A);
	const caches = makeCaches({});
	const root = startWorker({ server, caches, scope: 'http://x.test/game/' });
	for (const u of ['http://x.test/game/preview/', 'http://x.test/game/preview/index.html', 'http://x.test/game/preview/dmloader.js', 'http://x.test/game/preview/packs/a.png?v=abcdef']) {
		const ev = root.fetchEvent(u, { mode: u.endsWith('/') ? 'navigate' : 'cors', clientId: 'x', resultingClientId: 'y' });
		check('the root worker leaves ' + u + ' alone', !ev.handled);
	}
	check('the root worker made no request and no store for the preview', server.log.length === 0 && caches.stores.size === 0);
	// the preview worker keeps its own stores
	const prev = startWorker({ server, caches, scope: 'http://x.test/game/preview/' });
	server.files = {}; server.set(A);
	const r = await pageLoad(prev, server, 'c1', server.list());
	check('the preview worker serves its page', r.page === A['index.html'], JSON.stringify(r.errors));
	check('the preview stores are named with its scope', [...caches.stores.keys()].every((n) => n.endsWith('@/game/preview/')), JSON.stringify([...caches.stores.keys()]));
});

// 7. pictures and music: verified, stored once, old versions dropped, never fatal; the sign-in library: not opaque
await scenario('packs', async () => {
	const server = makeServer();
	const png = Buffer.from('picture bytes'), png2 = Buffer.from('picture bytes v2');
	server.packs = { '/game/packs/p.png': png };
	const caches = makeCaches({});
	const w = startWorker({ server, caches });
	const v1 = sha1(png).slice(0, 10), v2 = sha1(png2).slice(0, 10);
	let r = await w.fetchEvent(w.scope + 'packs/p.png?v=' + v1).response;
	check('a picture is served', (await text(r)) === 'picture bytes');
	server.log = [];
	r = await w.fetchEvent(w.scope + 'packs/p.png?v=' + v1).response;
	check('and the second time from the store, with no request', (await text(r)) === 'picture bytes' && server.log.length === 0);
	const wrong = await w.fetchEvent(w.scope + 'packs/p.png?v=0000000000').response;
	check('a file whose hash does not match its address is served but not stored', (await text(wrong)) === 'picture bytes' && ![...caches.stores.get('glow-packs-1').entries.keys()].some((k) => k.includes('0000000000')));
	server.packs = { '/game/packs/p.png': png2 };
	await w.fetchEvent(w.scope + 'packs/p.png?v=' + v2).response;
	const keys = [...caches.stores.get('glow-packs-1').entries.keys()];
	check('storing a file drops the older version of it', keys.length === 1 && keys[0].endsWith(v2), JSON.stringify(keys));
	await w.activate();
	check('activation never deletes the packs store', caches.stores.has('glow-packs-1'));
	// the SDK: a basic/cors 200 is stored, an opaque response is not
	const sdk = 'https://www.gstatic.com/firebasejs/10.0.0/firebase-app.js';
	let opaquePuts = 0;
	w.sandbox.fetch = async () => ({ status: 0, type: 'opaque', ok: false, clone() { opaquePuts++; return this; } });
	const o = await w.fetchEvent(sdk, { mode: 'no-cors' }).response;
	await sleep(30);
	const sc = caches.stores.get('glow-shell-2');
	check('an opaque response of the sign-in library is not stored', o.type === 'opaque' && opaquePuts === 0 && (!sc || ![...sc.entries.keys()].some((k) => k.includes('gstatic'))));
	w.sandbox.fetch = async () => new Response('sdk code', { status: 200 });
	const c = await w.fetchEvent(sdk, { mode: 'cors' }).response;
	check('a readable sign-in library is served', (await text(c)) === 'sdk code');
});
await scenario('ranges and other methods are not touched', async () => {
	const server = makeServer(); server.set(A);
	const w = startWorker({ server, caches: makeCaches({}) });
	check('a range request is not handled', !w.fetchEvent(w.scope + 'GLOW.wasm', { clientId: 'c', headers: { range: 'bytes=0-9' } }).handled);
	const post = { request: { url: w.scope, method: 'POST', mode: 'cors', headers: new Headers() }, respondWith() { throw new Error('handled a POST'); } };
	w.handlers.fetch(post);
	check('a POST is not handled', true);
});

console.log((failed ? 'FAILED' : 'ok') + ': ' + passed + ' checks passed, ' + failed + ' failed');
process.exit(failed ? 1 : 0);
