-- "Download the whole game" (client/offline.lua): the pure logic of the settings row. The browser side (web/glow_offline.js)
-- is replaced by a fake that answers like it (tools/qa/offline_js_check.mjs checks the real file in Node).

local offline = require("client.offline")

local function fake_page(over)
	local p = { calls = {}, answers = { status = "scanning;0;0;0;0" }, supported = true, scan = "ok", start = "ok" }
	for k, v in pairs(over or {}) do p[k] = v end
	p.run = function(js)
		p.calls[#p.calls + 1] = js
		if js:find("glowOffline.status()", 1, true) then
			if p.status_error then error("boom") end
			return p.answers.status
		end
		if js:find("glowOffline.start(", 1, true) then return p.start end
		if js:find("glowOffline.scan(", 1, true) then return p.supported and p.scan or "unsupported" end
		return nil
	end
	return p
end

local FILES = {
	{ url = "packs/districts/a/bg.jpg?v=aaaaaaaaaa", bytes = 4 * 1048576 },
	{ url = "packs/music/a/theme.ogg?v=bbbbbbbbbb", bytes = 1048576 },
}

local function setup(over, files)
	local p = fake_page(over)
	offline.init({ run = p.run, files = files or FILES, web = true })
	return p
end

describe("offline: where the row exists", function()
	it("is hidden without init and off the web, and never talks to the page", function()
		offline._reset()
		assert_false(offline.available())
		assert_eq(offline.snapshot().state, "hidden")
		assert_false(offline.start())
		assert_false(offline.poll())
		local p = fake_page()
		offline.init({ run = p.run, files = FILES, web = false })
		assert_false(offline.available())
		offline.refresh()
		assert_false(offline.start())
		assert_eq(#p.calls, 0, "a page that is not the web build is never asked")
	end)

	it("is hidden when the page cannot keep files (no worker controls it)", function()
		local p = setup({ supported = false })
		assert_true(offline.available(), "until the page says otherwise it may be shown")
		offline.refresh()
		assert_false(offline.available())
		assert_eq(offline.snapshot().state, "unsupported")
		p.answers.status = "unsupported;0;0;0;0"
		offline.poll()
		assert_false(offline.available())
	end)

	it("is hidden when the page answers nothing at all (html5.run fails)", function()
		offline.init({ run = function() error("no html5") end, files = FILES, web = true })
		offline.refresh()
		assert_false(offline.available())
	end)
end)

describe("offline: the button's states", function()
	it("hands the list of addresses to the page once, without a byte of the files", function()
		local p = setup()
		offline.refresh()
		local scan
		for _, js in ipairs(p.calls) do if js:find("glowOffline.scan(", 1, true) then scan = js end end
		assert_true(scan ~= nil, "scan was called")
		assert_true(scan:find('["packs/districts/a/bg.jpg?v=aaaaaaaaaa",4194304]', 1, true) ~= nil, scan)
		assert_true(scan:find('["packs/music/a/theme.ogg?v=bbbbbbbbbb",1048576]', 1, true) ~= nil, scan)
		assert_eq(offline.snapshot().state, "scanning")
	end)

	it("scanning -> idle with the size still to download -> running with a percentage -> done", function()
		local p = setup()
		offline.refresh()
		p.answers.status = "idle;0;2;0;5242880"
		assert_true(offline.poll(), "the state changed")
		local s = offline.snapshot()
		assert_eq(s.state, "idle")
		assert_eq(s.remaining, 5242880)
		assert_eq(s.percent, 0)
		assert_true(offline.start())
		assert_eq(offline.snapshot().state, "running", "pressed: running at once, before the page has answered")
		assert_true(p.calls[#p.calls]:find("glowOffline.start(", 1, true) ~= nil)
		p.answers.status = "running;1;2;4194304;5242880"
		offline.poll()
		s = offline.snapshot()
		assert_eq(s.state, "running")
		assert_eq(s.percent, 80)
		assert_eq(s.remaining, 1048576)
		p.answers.status = "done;2;2;5242880;5242880"
		offline.poll()
		s = offline.snapshot()
		assert_eq(s.state, "done")
		assert_eq(s.percent, 100)
		assert_eq(s.remaining, 0)
		assert_false(offline.start(), "nothing to press when everything is here")
	end)

	it("a running download never shows 100 before the page says done", function()
		local p = setup()
		offline.refresh()
		p.answers.status = "running;2;2;5242880;5242880"
		offline.poll()
		assert_eq(offline.snapshot().percent, 99)
	end)

	it("failure: 'failed', and a new press resumes (the page skips what it holds)", function()
		local p = setup()
		offline.refresh()
		p.answers.status = "failed;1;2;4194304;5242880"
		offline.poll()
		local s = offline.snapshot()
		assert_eq(s.state, "failed")
		assert_eq(s.remaining, 1048576, "what is still to come, not the whole size")
		assert_true(offline.start(), "pressing again is allowed")
		assert_eq(offline.snapshot().state, "running")
		p.answers.status = "running;1;2;4194304;5242880"
		offline.poll()
		assert_eq(offline.snapshot().percent, 80, "the progress is kept, not reset")
	end)

	it("a full device is its own state, and can be tried again", function()
		local p = setup()
		offline.refresh()
		p.answers.status = "space;1;2;4194304;5242880"
		offline.poll()
		assert_eq(offline.snapshot().state, "space")
		assert_true(offline.start())
	end)

	it("a second press while it runs does nothing", function()
		local p = setup()
		offline.refresh()
		p.answers.status = "idle;0;2;0;5242880"
		offline.poll()
		assert_true(offline.start())
		local n = #p.calls
		assert_false(offline.start())
		assert_eq(#p.calls, n)
	end)

	it("a page that refuses the start leaves the row as it was", function()
		local p = setup({ start = "unsupported" })
		offline.refresh()
		p.answers.status = "idle;0;2;0;5242880"
		offline.poll()
		assert_false(offline.start())
		assert_eq(offline.snapshot().state, "idle")
	end)

	it("garbled or failing answers change nothing and never raise", function()
		local p = setup()
		offline.refresh()
		p.answers.status = "idle;0;2;0;5242880"
		offline.poll()
		for _, bad in ipairs({ "", "nonsense", "idle;x;y;z;w", "bogus;1;2;3;4", "idle;1;2", "idle;5;2;99;10" }) do
			p.answers.status = bad
			assert_false(offline.poll(), "ignored: " .. bad)
			assert_eq(offline.snapshot().state, "idle")
		end
		p.status_error = true
		assert_false(offline.poll())
		assert_eq(offline.snapshot().state, "idle")
	end)
end)

describe("offline: sizes and the list of addresses", function()
	it("rounds the megabytes up, one decimal under ten", function()
		assert_eq(offline.mb(0), "0")
		assert_eq(offline.mb(1), "0.1")
		assert_eq(offline.mb(1048576), "1")
		assert_eq(offline.mb(1572864), "1.5")
		assert_eq(offline.mb(9.95 * 1048576), "10")
		assert_eq(offline.mb(58 * 1048576 + 1), "59")
		assert_eq(offline.mb(89694435), "86")
	end)

	it("takes the remote files of the registry, pictures and songs, in a fixed order", function()
		local index = {
			images = {
				["a/b"] = { file = "/assets/images/a/b.png" },
				["x/z"] = { file = "/z", remote = "packs/x/z.png?v=1234567890", bytes = 30 },
				["x/y"] = { file = "/y", remote = "packs/x/y.png?v=abcdef0123", bytes = 20 },
			},
			sounds = { remote = { ["m1"] = { remote = "packs/music/m1.ogg?v=0000000001", bytes = 5 } } },
		}
		local list = offline.files_from_index(index)
		assert_eq(#list, 3)
		assert_eq(list[1].url, "packs/music/m1.ogg?v=0000000001")
		assert_eq(list[2].url, "packs/x/y.png?v=abcdef0123")
		assert_eq(list[3].url, "packs/x/z.png?v=1234567890")
		assert_eq(list[3].bytes, 30)
	end)

	it("leaves out an address that is not a plain packs/ path", function()
		local list = offline.files_from_index({
			images = {
				a = { remote = "packs/ok.png?v=1234567890", bytes = 1 },
				b = { remote = 'packs/x"];alert(1);["?v=1', bytes = 1 },
				c = { remote = "http://evil/x.png?v=1", bytes = 1 },
				d = { remote = "../packs/x.png?v=1", bytes = 1 },
			},
			sounds = {},
		})
		assert_eq(#list, 1)
		assert_eq(list[1].url, "packs/ok.png?v=1234567890")
	end)

	it("lists exactly what the build ships: every file of assets/gen/web_packs.txt, with its size", function()
		local assets = require("client.assets")
		local list = offline.files_from_index(assets.index)
		local f = assert(io.open("assets/gen/web_packs.txt", "rb"))
		local n = 0
		for line in f:lines() do if line:gsub("\r", "") ~= "" then n = n + 1 end end
		f:close()
		assert_eq(#list, n, "the registry and the build's list agree")
		local total = 0
		for _, e in ipairs(list) do
			assert_true(e.bytes > 0, e.url)
			assert_true(e.url:match("^packs/[%w%._%-/]+%?v=%x+$") ~= nil, e.url)
			total = total + e.bytes
		end
		assert_true(total > 50 * 1048576, "tens of megabytes: " .. total)
	end)
end)
