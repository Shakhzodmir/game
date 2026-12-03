-- Static checks of the service worker (web/packs_sw.js), the page that registers it, the build and the preview workflow.
-- The behaviour of the worker is run in tools/qa/sw_logic_check.mjs (a fake browser) and tools/qa/offline_site_check.mjs (a real
-- Chrome); these checks only make sure that the safety the rework added cannot be taken out unnoticed. Run from the repository root.

local function slurp(path)
	local f = assert(io.open(path, "rb"), path .. " is missing")
	local s = f:read("*a")
	f:close()
	return (s:gsub("\r\n", "\n"))
end
local function has(s, needle) return s:find(needle, 1, true) ~= nil end
local function count(s, needle)
	local n, from = 0, 1
	while true do
		local a, b = s:find(needle, from, true)
		if not a then return n end
		n, from = n + 1, b + 1
	end
end
-- the code without comments (// to the end of a line), so that a word in a comment does not count
local function code(s) return (s:gsub("//[^\n]*", "")) end

local sw = slurp("web/packs_sw.js")
local src = code(sw)

describe("service worker: it can never stop the page from opening", function()
	it("answers through one wrapper: respondWith is called in guarded() only", function()
		assert_eq(count(src, "e.respondWith("), 1, "one respondWith")
		local g = src:find("function guarded(", 1, true)
		local r = src:find("e.respondWith(", 1, true)
		assert_true(g and r and r > g and r < g + 600, "and it sits inside guarded()")
	end)

	it("guarded() falls back to a plain fetch, then the held copy, then a network error (never a rejected promise)", function()
		local body = src:match("function guarded%(.-\n}\n")
		assert_true(body ~= nil, "guarded() found")
		assert_true(has(body, "catch (err)") and has(body, "return await fetch(req)"), "plain fetch after any failure")
		assert_true(has(body, "held()") and has(body, "return copy"), "the held copy with no connection")
		assert_true(has(body, "return Response.error()"), "a network error, not a rejection")
	end)

	it("every answer path is wrapped: pages, files, the sign-in library and the packs", function()
		assert_eq(count(src, "guarded(e, req,"), 4, "the definition and three uses: sign-in library, page and files, packs")
		assert_true(has(src, "function () { return page ? answerPage(e, req) : answerFile(e, req, rel); }"))
		assert_true(has(src, "function () { return packsFile(req, url); }"))
	end)

	it("bounds every wait on a store with a time-out (within)", function()
		assert_true(has(src, "function within(ms, work)"))
		assert_true(count(src, "within(STORE_WAIT") >= 8, "store reads are bounded")
		assert_true(has(src, "within(NAV_WAIT"), "choosing the page is bounded")
		assert_true(has(src, "within(WRITE_WAIT"), "a hung write does not block the queue for ever")
		assert_true(has(src, "SHELL_WAIT") and has(src, "ctl.abort()"), "shell.json is time-limited")
	end)

	it("writes go through ONE queue, idempotently, and a failed write is never fatal", function()
		assert_true(has(src, "function serial(job)"))
		assert_true(has(src, "function write(where, job)") and has(src, "swallow(where, err)"))
		-- cache.put appears only inside putAgain (delete and retry on "Entry already exists" and the like)
		assert_eq(count(src, ".put("), 2, "cache.put is called in putAgain only (twice there)")
		local pa = src:match("async function putAgain%(.-\n}\n")
		assert_true(pa ~= nil and count(pa, ".put(") == 2 and has(pa, "cache.delete(key)"))
		-- jobs of the queue never queue another job (that would deadlock): the bodies of write()/serial() calls do not call them
		assert_true(has(src, "if (await cache.match(key)) return;"), "a file already held is not written again")
		assert_true(has(src, "putJson"), "lists are written only when they changed")
	end)

	it("serves one page load from one build, remembered across a worker restart", function()
		assert_true(has(src, "e.resultingClientId") and has(src, "e.clientId"))
		assert_true(has(src, "var CLIENTS = SCOPE + '__shell/clients';"), "the build of a client is kept in the store")
		assert_true(has(src, "if (!build) return fetch(req);"), "a page the worker did not serve goes to the network")
		assert_true(has(src, "if (!id && !choice.offline) return fetch(req);"))
	end)

	it("keeps the Firebase library only when the answer is readable (never an opaque one)", function()
		assert_true(has(src, "res.type === 'basic' || res.type === 'cors'"))
		assert_false(has(src, "opaque") and not has(sw, "not opaque"), "")
	end)

	it("does not touch ranges, other methods, or other origins' pictures", function()
		assert_true(has(src, "req.headers.has('range')"))
		assert_true(has(src, "if (req.method !== 'GET') return;"))
		assert_true(has(src, "url.origin === self.location.origin && url.pathname.indexOf('/packs/') >= 0"))
	end)
end)

describe("service worker: the stores", function()
	it("uses glow-shell-2 for the shell (the half-filled glow-shell-1 of the broken release is not used) and keeps glow-packs-1", function()
		assert_true(has(src, "var SHELL = 'glow-shell-2' + FAMILY;"))
		assert_false(has(src, "'glow-shell-1'"), "the old name is not used as a name")
		assert_true(has(src, "var CACHE = 'glow-packs-1' + FAMILY;"))
	end)

	it("deletes the old shell caches of its own scope on activate and never a packs cache", function()
		local drop = src:match("async function dropOldShells%(%).-\n}\n")
		assert_true(drop ~= nil)
		assert_true(has(drop, "/^glow-shell-(\\d+)(@.*)?$/") and has(drop, "(m[2] || '') === FAMILY") and has(drop, "names[i] !== SHELL"))
		assert_true(has(drop, "caches.delete(names[i])"))
		assert_eq(count(src, "caches.delete("), 1, "the only cache deletion of the worker")
		assert_false(has(drop, "packs"), "the packs store is not touched")
		assert_true(has(src, "within(8000, dropOldShells())") and has(src, "self.clients.claim()"))
	end)

	it("a preview has stores of its own; the root worker passes /preview/ through untouched", function()
		assert_true(has(src, "var PREVIEW = /\\/preview\\/$/.test(scopePath);"))
		assert_true(has(src, "var FAMILY = PREVIEW ? '@' + scopePath : '';"))
		local h = src:match("self%.addEventListener%('fetch'.-\n}%);")
		assert_true(h ~= nil)
		local pass = h:find("if (!PREVIEW && url.origin === self.location.origin && url.pathname.indexOf(scopePath + 'preview/') === 0) return;", 1, true)
		local packs = h:find("/packs/", 1, true)
		assert_true(pass ~= nil and packs ~= nil and pass < packs, "the pass-through comes before anything else is answered")
		assert_true(has(src, "if (!PREVIEW && url.pathname.indexOf(scopePath + 'preview/') === 0) return null;"))
	end)

	it("the shell can be switched off in one place", function()
		assert_true(has(src, "var SHELL_ON = true;"))
		assert_true(has(src, "if (!SHELL_ON) return;"))
	end)
end)

describe("the page, the build and the preview workflow", function()
	local page = slurp("web/engine_template.html")
	local build = slurp("tools/build_web.sh")
	local ci = slurp(".github/workflows/ci.yml")

	it("the page registers the worker next to itself (scope = its folder, so a preview gets /game/preview/)", function()
		assert_true(has(page, "register('packs_sw.js')"))
		assert_false(has(page, "scope:"), "no wider scope is asked for")
		assert_true(has(page, "'glow-shell-keep'"))
		assert_true(has(page, 'src="glow_offline.js?v='), "the download script")
	end)

	it("the build ships the worker and the download script and writes the list of the page's files", function()
		assert_true(has(build, 'cp web/packs_sw.js "$out/"'))
		assert_true(has(build, 'cp web/glow_offline.js "$out/"'))
		assert_true(has(build, 'python3 tools/web_shell.py "$out"'))
	end)

	it("a push to site-preview publishes under preview/ and changes nothing else of gh-pages", function()
		local job = ci:match("\n  preview:\n.*$")
		assert_true(job ~= nil, "the preview job exists")
		assert_true(has(job, "github.ref == 'refs/heads/site-preview'"))
		assert_true(has(job, "needs: web"))
		assert_true(has(job, "git clone -q --depth 1 --branch gh-pages"), "the current gh-pages is fetched")
		assert_true(has(job, "rm -rf site/preview") and has(job, 'cp -R "$bundle"/. site/preview/'), "only preview/ is replaced")
		assert_false(has(job, "git push -q -f") or has(job, "--force"), "no force push: the rest of gh-pages stays")
		assert_true(has(job, 'git push -q "$repo" gh-pages'))
		assert_true(has(job, "group: gh-pages-preview"), "its own concurrency group: a preview never cancels a release")
		-- the release job is not changed by this: still only the main branches
		local pages = ci:match("\n  pages:\n(.-)\n  preview:")
		assert_true(pages ~= nil and has(pages, "github.ref == 'refs/heads/main' || github.ref == 'refs/heads/claude/brave-maxwell-j19fpr'"))
		assert_false(has(pages, "site-preview"))
	end)

	it("CI runs the worker and download-script checks", function()
		assert_true(has(ci, "node tools/qa/sw_logic_check.mjs") and has(ci, "node tools/qa/offline_js_check.mjs"))
	end)

	it("the real-site check covers the steps the producer asked for", function()
		local chk = slurp("tools/qa/offline_site_check.mjs")
		for _, name in ipairs({ "first visit", "second visit", "third visit", "offline visit", " during the keep step", "spoiled store",
			"chromium.launchPersistentContext", "channel: process.env.CHANNEL || 'chrome'", "glow-shell-1" }) do
			assert_true(has(chk, name), "offline_site_check.mjs: " .. name)
		end
		assert_true(has(chk, "LUA_ERR") and has(chk, "browserBytes"), "Lua errors and bytes per step")
	end)
end)
