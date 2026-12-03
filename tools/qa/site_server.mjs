// A small static server that behaves like GitHub Pages for the offline checks (tools/qa/offline_site_check.mjs):
//   - folders are mounted at addresses ("/game/" and "/game/preview/" may hold two different builds),
//   - every response carries Cache-Control: max-age=600 and an ETag that changes when the file's mtime changes
//     (GitHub Pages gives every file a new ETag at each release), text files are gzipped (Vary: Accept-Encoding),
//   - an optional random delay before each response (a real network is never instant: the first offline test lacked it),
//   - an optional speed limit (rate, bytes a second), so a first visit lasts as long as on a slow link,
//   - a switch that cuts the connection (no connection at all), and a log of every request with the bytes sent.
//
//   import { startSite } from './site_server.mjs';
//   const site = await startSite({ mounts: [['/game/', 'dist/GLOW']], latency: [100, 400] });
//   site.url ('http://localhost:PORT'), site.setDown(true), site.take() -> the log since the last take, site.close()
// Standalone: node tools/qa/site_server.mjs <dir> [port] [latency lo-hi ms]   (serves <dir> at /game/ and /game/preview/)
import http from 'http';
import fs from 'fs';
import path from 'path';
import zlib from 'zlib';
import { fileURLToPath } from 'url';

const TYPES = {
	html: 'text/html; charset=utf-8', js: 'application/javascript', mjs: 'application/javascript', wasm: 'application/wasm',
	json: 'application/json', css: 'text/css', png: 'image/png', jpg: 'image/jpeg', ogg: 'audio/ogg',
	webmanifest: 'application/manifest+json', arcd: 'application/octet-stream', txt: 'text/plain',
};
const GZIP = new Set(['html', 'js', 'mjs', 'json', 'css', 'webmanifest', 'txt']);

export async function startSite({ mounts, port = 0, latency = [0, 0], rate = 0, host = '127.0.0.1' }) {
	const sorted = mounts.slice().sort((a, b) => b[0].length - a[0].length);
	const state = { down: false, latency, rate, log: [], blockPrefix: null };
	const sockets = new Set();
	const server = http.createServer((q, s) => {
		const t0 = Date.now();
		const url = new URL(q.url, 'http://x');
		const p = decodeURIComponent(url.pathname);
		const note = (status, bytes) => state.log.push({ path: p + url.search, status, bytes, at: t0, ms: Date.now() - t0, range: !!q.headers.range });
		if (state.down) { q.socket.destroy(); state.log.push({ path: p + url.search, status: 0, bytes: 0, at: t0, ms: 0, refused: true }); return; }
		const respond = () => {
			if (state.down) { q.socket.destroy(); state.log.push({ path: p + url.search, status: 0, bytes: 0, at: t0, ms: 0, refused: true }); return; }
			if (state.blockPrefix && p.startsWith(state.blockPrefix)) { s.writeHead(503); s.end(); note(503, 0); return; }
			for (const [prefix, dir] of sorted) {
				const bare = prefix.replace(/\/$/, '');
				if (p === bare) { s.writeHead(301, { Location: prefix }); s.end(); note(301, 0); return; }
				if (!p.startsWith(prefix)) continue;
				let rel = p.slice(prefix.length);
				if (rel === '' || rel.endsWith('/')) rel += 'index.html';
				const f = path.join(dir, rel);
				if (!f.startsWith(path.resolve(dir)) || !fs.existsSync(f) || fs.statSync(f).isDirectory()) continue;
				const st = fs.statSync(f);
				const ext = rel.split('.').pop();
				const etag = '"' + Math.floor(st.mtimeMs) + '-' + st.size + '"';
				const h = { 'Content-Type': TYPES[ext] || 'application/octet-stream', 'Cache-Control': 'max-age=600', ETag: etag, 'Access-Control-Allow-Origin': '*' };
				if (GZIP.has(ext)) h.Vary = 'Accept-Encoding';
				if (q.headers['if-none-match'] === etag) { s.writeHead(304, h); s.end(); note(304, 0); return; }
				let body = fs.readFileSync(f);
				if (GZIP.has(ext) && /\bgzip\b/.test(q.headers['accept-encoding'] || '')) { body = zlib.gzipSync(body); h['Content-Encoding'] = 'gzip'; }
				h['Content-Length'] = body.length;
				s.writeHead(200, h);
				if (!state.rate) { s.end(body); note(200, body.length); return; }
				// a slow link: the body goes out in slices at `rate` bytes a second (a download of tens of MB takes a minute)
				const slice = 16384;
				let at = 0;
				const next = () => {
					if (s.destroyed || state.down) { note(200, Math.min(at, body.length)); s.destroy(); return; }
					s.write(body.subarray(at, at + slice));
					at += slice;
					if (at >= body.length) { s.end(); note(200, body.length); } else setTimeout(next, slice / state.rate * 1000);
				};
				next();
				return;
			}
			s.writeHead(404, { 'Content-Type': 'text/html' });
			s.end('<h1>404</h1>');
			note(404, 0);
		};
		const [lo, hi] = state.latency;
		const wait = hi > 0 ? lo + Math.random() * (hi - lo) : 0;
		if (wait > 0) setTimeout(respond, wait); else respond();
	});
	server.on('connection', (c) => { sockets.add(c); c.on('close', () => sockets.delete(c)); });
	await new Promise((r) => server.listen(port, host, r));
	const actual = server.address().port;
	return {
		port: actual,
		url: 'http://localhost:' + actual,
		setDown(v) { state.down = !!v; if (v) for (const c of sockets) c.destroy(); },
		setLatency(lo, hi) { state.latency = [lo, hi]; },
		setRate(bytesPerSecond) { state.rate = bytesPerSecond; },
		block(prefix) { state.blockPrefix = prefix; },
		take() { const l = state.log; state.log = []; return l; },
		close() { for (const c of sockets) c.destroy(); return new Promise((r) => server.close(r)); },
	};
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
	const [dir, port, lat] = process.argv.slice(2);
	if (!dir) { console.error('usage: node tools/qa/site_server.mjs <dir> [port] [lo-hi ms]'); process.exit(2); }
	const latency = (lat || '0-0').split('-').map(Number);
	const site = await startSite({ mounts: [['/game/preview/', dir], ['/game/', dir]], port: Number(port) || 0, latency });
	console.log('serving ' + dir + ' at ' + site.url + '/game/ and ' + site.url + '/game/preview/');
}
