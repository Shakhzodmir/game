-- "Download the whole game" (the settings window, web build only): the pure logic of its row. Pure Lua; the browser is
-- injected, as client/packs.lua gets its HTTP.
--
-- The web build keeps every picture and every song of the districts on the server (packs/<path>?v=<hash>) and the game
-- downloads them when the player needs them (client/packs.lua). This row lets the player fetch ALL of them at once, so the
-- game works with no connection. The bytes never come into Lua: this module gives web/glow_offline.js the list of addresses
-- (from the registry, client/assets_index.lua) and then only reads a one-line status from it. The page asks its service
-- worker (web/packs_sw.js) for each address; the worker verifies and keeps the files; a download that stopped is resumed by
-- pressing again (what is held is not fetched twice).
--
--   offline.init({run = fn(js) -> string | nil, files = {{url =, bytes =}, ...}, web = true})   -- main/app.script (web only)
--   offline.files_from_index(assets.index) --> the list of {url, bytes} of every remote picture and song, sorted
--   offline.available()  --> the row is shown (web build, and the page can keep files)
--   offline.refresh()    -- asks the page what is held already (when the window opens); not while a download runs
--   offline.poll()       -- reads the status; true when something the row shows changed (about once a second)
--   offline.start()      -- the button: true when the download was started
--   offline.snapshot()   --> {state, percent, remaining (bytes still to download), files_done, files_total, bytes_done, bytes_total}
--     state: "hidden" | "scanning" | "idle" (something left) | "running" | "done" | "failed" (no connection) | "space" | "unsupported"
--   offline.mb(bytes)    --> "58" | "9.7": megabytes (1 000 000 bytes) rounded up, one decimal under ten

local M = {}

M.POLL = 0.8          -- seconds between two status questions while the window is open

local VALID = { scanning = true, idle = true, running = true, done = true, failed = true, space = true, unsupported = true }
local st

function M._reset()
	st = { run = nil, files = nil, web = false, state = "hidden", done = 0, total = 0, bytes_done = 0, bytes_total = 0 }
end
M._reset()

function M.init(opts)
	M._reset()
	opts = opts or {}
	st.run = opts.run
	st.files = opts.files
	st.web = opts.web == true and type(opts.run) == "function" and type(opts.files) == "table" and #opts.files > 0
	st.state = st.web and "scanning" or "hidden"
end

local function plain(url)
	return type(url) == "string" and url:match("^packs/[%w%._%-/]+%?v=%w+$") ~= nil and not url:find("..", 1, true)
end

-- every remote picture and song of the registry: {url = "packs/<path>?v=<hash>", bytes}, sorted by address (so the order is
-- the same on every run); an address that is not a plain packs/ path is left out (it goes into JavaScript code)
function M.files_from_index(index)
	local out = {}
	local function add(tbl)
		for _, e in pairs(tbl or {}) do
			if type(e) == "table" and plain(e.remote) then out[#out + 1] = { url = e.remote, bytes = math.max(0, math.floor(tonumber(e.bytes) or 0)) } end
		end
	end
	add(index and index.images)
	add(index and index.sounds and index.sounds.remote)
	table.sort(out, function(a, b) return a.url < b.url end)
	return out
end

-- a JavaScript array literal [["packs/..",bytes],...] (no string escaping needed: addresses are plain)
local function list_js()
	local parts = {}
	for i, e in ipairs(st.files) do parts[i] = string.format('["%s",%d]', e.url, e.bytes) end
	return "[" .. table.concat(parts, ",") .. "]"
end

local function ask(js)
	local ok, res = pcall(st.run, js)
	if ok and type(res) == "string" then return res end
	return nil
end

function M.available()
	return st.web and st.state ~= "unsupported" and st.state ~= "hidden"
end

function M.refresh()
	if not st.web or st.state == "running" then return end
	local res = ask("(window.glowOffline && glowOffline.supported() === '1') ? glowOffline.scan(" .. list_js() .. ") : 'unsupported'")
	if res == nil or res == "unsupported" then
		st.state = "unsupported"
	elseif st.state == "unsupported" then
		st.state = "scanning"
	end
end

local function shown()
	return st.state, M.snapshot().percent, st.bytes_total - st.bytes_done
end

-- "state;filesDone;filesTotal;bytesDone;bytesTotal" -> fields, or nil for anything else
local function parse(s)
	local state, a, b, c, d = s:match("^(%a+);(%d+);(%d+);(%d+);(%d+)$")
	if not state or not VALID[state] then return nil end
	a, b, c, d = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
	if a > b or c > d then return nil end
	return { state = state, done = a, total = b, bytes_done = c, bytes_total = d }
end

function M.poll()
	if not st.web or st.state == "hidden" or st.state == "unsupported" then return false end
	local res = ask("(window.glowOffline ? glowOffline.status() : 'unsupported;0;0;0;0')")
	local p = res and parse(res)
	if not p then return false end
	local s0, p0, r0 = shown()
	st.state, st.done, st.total, st.bytes_done, st.bytes_total = p.state, p.done, p.total, p.bytes_done, p.bytes_total
	local s1, p1, r1 = shown()
	return s0 ~= s1 or p0 ~= p1 or r0 ~= r1
end

function M.start()
	if not st.web or (st.state ~= "idle" and st.state ~= "failed" and st.state ~= "space") then return false end
	local res = ask("(window.glowOffline ? glowOffline.start(" .. list_js() .. ") : 'unsupported')")
	if res ~= "ok" then return false end
	st.state = "running"
	return true
end

function M.snapshot()
	local pct = 0
	if st.bytes_total > 0 then pct = math.floor(st.bytes_done * 100 / st.bytes_total) end
	if st.state == "done" then
		pct = 100
	elseif pct > 99 then
		pct = 99
	end
	return {
		state = st.state, percent = pct, remaining = st.bytes_total - st.bytes_done,
		files_done = st.done, files_total = st.total, bytes_done = st.bytes_done, bytes_total = st.bytes_total,
	}
end

function M.mb(bytes)
	bytes = math.max(0, tonumber(bytes) or 0)
	local n = math.ceil(bytes / 1e6 * 10 - 1e-9) + 0   -- (+ 0: no "-0"); a megabyte is 1 000 000 bytes, as on a phone's own screens
	if n < 0 then n = 0 end
	local v = n / 10
	if v >= 10 then return string.format("%d", math.ceil(v - 1e-9)) end
	local s = string.format("%.1f", v)
	return (s:gsub("%.0$", ""))
end

return M
