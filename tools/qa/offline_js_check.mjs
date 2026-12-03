// web/glow_offline.js ("Download the whole game") run in Node against a fake page: a fake service worker that keeps what is
// fetched, a Cache API that lists it, a network that can go down. No browser.   node tools/qa/offline_js_check.mjs
// Pins: the status line the game reads, resume after a failure (only what is not held is fetched), at most three requests
// at once, storage.persist asked on the press, "space" vs "failed", the page not controlled -> "unsupported", only packs/ addresses.
import vm from 'vm';
import fs from 'fs';
import path from 'path';
import { fileURLToPath } from 'url';

const here = path.dirname(fileURLToPath(import.meta.url));
const SRC = fs.readFileSync(path.join(here, '..', '..', 'web', 'glow_offline.js'), 'utf8');
let passed = 0, failed = 0;
const check = (name, ok, detail) => { if (ok) passed++; else { failed++; console.log('FAIL ' + name + (detail ? ' :: ' + detail : '')); } };
const tick = () => new Promise((r) => setImmediate(r));
async function until(fn, ms = 4000) { const t = Date.now(); while (Date.now() - t < ms) { if (fn()) return true; await tick(); } return false; }

const BASE = 'http://x.test/game/';
const LIST = [];
for (let i = 0; i < 20; i++) LIST.push(['packs/p' + i + '.png?v=' + String(i).padStart(10, '0'), 1000 + i]);

function world({ controller = true, serviceWorker = true, quota = 1e12, usage = 0, held = [] } = {}) {
	const w = { net: true, inflight: 0, maxInflight: 0, fetched: [], persist: 0, stored: new Set(held.map((u) => BASE + u)), noStore: false, notOk: null };
	const cache = { async keys() { return [...w.stored].map((url) => ({ url })); } };
	const listeners = {};
	const sandbox = {
		isSecureContext: true,
		document: { baseURI: BASE + 'index.html' },
		URL, Promise, Math, JSON, Array, Error, Object,
		setTimeout: (fn, ms) => setTimeout(fn, (ms || 0) / 200),   // time runs 200 times faster here: waits and time-outs keep their order
		clearTimeout: (h) => clearTimeout(h),
		MessageChannel: class { constructor() { this.port1 = {}; this.port2 = { channel: this }; } },
		caches: { open: async () => cache },
		fetch: async (url) => {
			w.fetched.push(url);
			w.inflight++; w.maxInflight = Math.max(w.maxInflight, w.inflight);
			try {
				await new Promise((r) => setTimeout(r, 1));
				await tick();
				if (!w.net) throw new TypeError('Failed to fetch');
				if (w.notOk && url.includes(w.notOk)) return { ok: false, status: 404, arrayBuffer: async () => new ArrayBuffer(0) };
				if (!w.noStore) w.stored.add(url);       // the worker keeps what it verified
				return { ok: true, status: 200, arrayBuffer: async () => new ArrayBuffer(8) };
			} finally { w.inflight--; }
		},
	};
	sandbox.window = sandbox;
	const answer = { postMessage(msg, ports) { if (msg && msg.type === 'glow-status') setImmediate(() => ports[0].channel.port1.onmessage({ data: { names: { packs: 'glow-packs-1' } } })); } };
	sandbox.navigator = {
		storage: { persist: async () => { w.persist++; return true; }, estimate: async () => ({ quota, usage }) },
	};
	if (serviceWorker) sandbox.navigator.serviceWorker = {
		ready: Promise.resolve({ active: answer }),
		controller: controller ? answer : null,
		addEventListener: (t, fn) => { listeners[t] = fn; },
	};
	vm.createContext(sandbox);
	vm.runInContext(SRC, sandbox);
	w.api = sandbox.glowOffline;
	w.status = () => { const [state, done, total, bd, bt] = w.api.status().split(';'); return { state, done: +done, total: +total, bd: +bd, bt: +bt }; };
	return w;
}
const totalBytes = LIST.reduce((a, e) => a + e[1], 0);

// 1. scan: what is held already
{
	const w = world({ held: LIST.slice(0, 5).map((e) => e[0]) });
	check('supported() is "1" on a secure page with a worker', w.api.supported() === '1');
	w.api.scan(LIST);
	check('scan starts as "scanning"', w.status().state === 'scanning');
	await until(() => w.status().state !== 'scanning');
	const s = w.status();
	check('scan counts the held files and bytes', s.state === 'idle' && s.done === 5 && s.total === 20 && s.bt === totalBytes && s.bd === LIST.slice(0, 5).reduce((a, e) => a + e[1], 0), JSON.stringify(s));
}
// 2. a whole download: three at a time, persist asked, ends "done"
{
	const w = world();
	w.api.scan(LIST); await until(() => w.status().state === 'idle');
	check('start answers ok', w.api.start() === 'ok');
	check('storage.persist is asked on the press', w.persist === 1);
	check('a second press while it runs does nothing', w.api.start() === 'busy' && w.persist === 1);
	await until(() => w.status().state === 'done');
	const s = w.status();
	check('it ends "done" with every file and byte', s.state === 'done' && s.done === 20 && s.bd === totalBytes, JSON.stringify(s));
	check('never more than three requests at once, and really parallel', w.maxInflight <= 3 && w.maxInflight >= 2, 'max ' + w.maxInflight);
	check('every address is fetched once', new Set(w.fetched).size === 20 && w.fetched.length === 20);
	check('the addresses are resolved against the page', w.fetched[0] === BASE + LIST[0][0]);
}
// 3. no connection in the middle, then a later press resumes where it stopped
{
	const w = world();
	w.api.scan(LIST); await until(() => w.status().state === 'idle');
	w.api.start();
	await until(() => w.status().done >= 7);
	w.net = false;
	await until(() => w.status().state === 'failed', 6000);
	const s = w.status();
	check('with no connection it ends "failed" (not "done")', s.state === 'failed' && s.done < 20 && s.done >= 7, JSON.stringify(s));
	const heldNow = w.stored.size;
	w.net = true; w.fetched.length = 0;
	check('a later press starts again', w.api.start() === 'ok');
	await until(() => w.status().state === 'done');
	check('it resumes: only the files not held are fetched', w.fetched.length === 20 - heldNow && w.fetched.every((u) => !(w.stored.size < 0)), 'fetched ' + w.fetched.length + ' held before ' + heldNow);
	check('and ends "done"', w.status().state === 'done' && w.status().done === 20);
}
// 4. the worker kept nothing: a full device ("space") or something else ("failed")
{
	const w = world({ quota: 1e6, usage: 9.9e5 });
	w.noStore = true;
	w.api.scan(LIST); await until(() => w.status().state === 'idle');
	w.api.start(); await until(() => !['running', 'idle'].includes(w.status().state));
	check('a nearly full device ends "space"', w.status().state === 'space', w.api.status());
	const w2 = world();
	w2.noStore = true;
	w2.api.scan(LIST); await until(() => w2.status().state === 'idle');
	w2.api.start(); await until(() => !['running', 'idle'].includes(w2.status().state));
	check('files that are not kept on a roomy device end "failed"', w2.status().state === 'failed', w2.api.status());
}
// 5. an error answer is a failure
{
	const w = world();
	w.notOk = 'p3.png';
	w.api.scan(LIST); await until(() => w.status().state === 'idle');
	w.api.start(); await until(() => !['running', 'idle'].includes(w.status().state), 6000);
	check('a 404 stops the download as "failed"', w.status().state === 'failed');
}
// 6. not available: no worker controls the page, or no worker support
{
	const w = world({ controller: false });
	w.api.scan(LIST);
	await until(() => w.status().state !== 'scanning', 12000);
	check('a page no worker controls is "unsupported"', w.status().state === 'unsupported', w.api.status());
	const w2 = world({ serviceWorker: false });
	check('no service worker support: supported() is "0"', w2.api.supported() === '0');
	w2.api.scan(LIST);
	check('and the state is "unsupported"', w2.status().state === 'unsupported');
}
// 7. only packs/ addresses are taken
{
	const w = world();
	w.api.scan([['packs/a.png?v=1', 10], ['../etc/passwd', 5], ['http://evil/x', 5], ['packs/b.png?v=2', 20], 'junk', null]);
	await until(() => w.status().state !== 'scanning');
	check('only packs/ addresses are listed', w.status().total === 2 && w.status().bt === 30, w.api.status());
}
console.log((failed ? 'FAILED' : 'ok') + ': ' + passed + ' checks passed, ' + failed + ' failed');
process.exit(failed ? 1 : 0);
