-- client/music_gate.lua and the music side of client/packs.lua, with a made-up registry and a fake network (no
-- Defold, no real content): the rules of the gate one by one. tests/client/music_gate_script_test.lua runs the same
-- rules through the real audio script.
local packs = require("client.packs")
local music_gate = require("client.music_gate")

local REMOTE = {
	music_jazz_bass = { remote = "packs/music/jazz/bass.ogg?v=aa", bytes = 4, district = "jazz" },
	music_jazz_pad = { remote = "packs/music/jazz/pad.ogg?v=bb", bytes = 3, district = "jazz" },
	music_square_pad = { remote = "packs/music/square/pad.ogg?v=cc", bytes = 5, district = "square" },
	song_calm = { remote = "packs/music/songs/calm.ogg?v=dd", bytes = 6, district = "jazz" },
}
local GROUPS = { jazz = { "music_jazz_bass", "music_jazz_pad" }, square = { "music_square_pad" } }

local function theme(did, stems)
	local ids = {}
	for _, s in ipairs(stems) do ids[s] = "music_" .. did .. "_" .. s end
	return { id = did, district = did, single = false, stems = stems, ids = ids }
end
local JAZZ = theme("jazz", { "bass", "pad" })
local SQUARE = theme("square", { "pad" })
local CAFE = theme("cafe", { "bass" })      -- in the archive: no remote entry
local CALM = { id = "calm", district = "jazz", single = true, stems = { "mix" }, ids = { mix = "song_calm" } }

local function setup(opts)
	opts = opts or {}
	local w = { calls = {}, t = 0, installed = {}, refuse = {} }
	w.request = function(url, done) w.calls[#w.calls + 1] = { url = url, done = done } end
	packs.PARALLEL = 2
	local request = w.request
	if opts.offline then request = nil end
	packs.init({
		request = request, clock = function() return w.t end, base = "https://h/",
		images = {}, groups = {}, sounds = REMOTE, sound_groups = GROUPS,
	})
	w.gate = music_gate.new({
		packs = packs, clock = function() return w.t end,
		remote = function(cid) return REMOTE[cid] end,
		install = function(cid, bytes)
			if w.refuse[cid] then return false end
			w.installed[#w.installed + 1] = { cid = cid, bytes = bytes }
			return true
		end,
	})
	-- answers the request for `cid` with a body of the right size
	w.arrive = function(cid)
		for _, c in ipairs(w.calls) do
			if not c.done_ and c.url:find(REMOTE[cid].remote, 1, true) then
				c.done_ = true
				c.done(200, string.rep("x", REMOTE[cid].bytes))
				return true
			end
		end
		return false
	end
	return w
end

describe("client.packs music files", function()
	local w
	before_each(function() w = setup() end)

	it("hands a file that arrived over once, keeps no copy and counts it as here", function()
		assert_eq(packs.want("music_jazz_bass", packs.NOW), "queued")
		packs.update()
		assert_true(w.arrive("music_jazz_bass"))
		assert_eq(packs.state("music_jazz_bass"), "ready")
		assert_true(packs.have("music_jazz_bass"))
		local key, data = packs.next_sound()
		assert_eq(key, "music_jazz_bass")
		assert_eq(data, "xxxx")
		assert_eq(packs.next_sound(), nil)
		assert_eq(packs.bytes("music_jazz_bass"), nil, "the bytes are gone from here")
		assert_eq(packs.status().held, 0, "music is outside the picture budget")
		assert_eq(packs.status().music, 1)
		-- asked again: still ready, no second request
		assert_eq(packs.want("music_jazz_bass", packs.NOW), "ready")
		packs.update()
		assert_eq(#w.calls, 1)
	end)

	it("does not move packs.version: no screen draws music", function()
		local v = packs.version
		packs.want("music_jazz_bass", packs.NOW)
		packs.update()
		w.arrive("music_jazz_bass")
		assert_eq(packs.version, v)
	end)

	it("fetches every stem of a theme together, and checks the size of each file", function()
		packs.want_music("jazz", packs.FOCUS)
		packs.update()
		assert_eq(#w.calls, 2)
		-- a body of the wrong size is a failed attempt, not a track
		w.calls[1].done_ = true
		w.calls[1].done(200, "xx")
		assert_eq(packs.status().errors, 1)
		assert_eq(packs.next_sound(), nil)
		packs.want_music("nowhere", packs.FOCUS) -- a district without remote music: nothing
	end)

	it("reject() makes a file that was handed over count as failed: it is asked for again after its pause", function()
		packs.want("song_calm", packs.NOW)
		packs.update()
		w.arrive("song_calm")
		packs.next_sound()
		packs.reject("song_calm")
		assert_eq(packs.state("song_calm"), "failed")
		assert_false(packs.have("song_calm"))
		assert_eq(packs.want("song_calm", packs.NOW), "failed", "not at once")
		w.t = w.t + packs.RETRY_AFTER + 1
		assert_eq(packs.want("song_calm", packs.NOW), "queued")
	end)

	it("demote() moves a queued file back in the line and never a file on its way, and never forward", function()
		packs.PARALLEL = 1
		packs.want("music_jazz_bass", packs.NOW)
		packs.update() -- the bass is on its way
		packs.want("music_jazz_pad", packs.NOW)
		packs.want("music_square_pad", packs.NOW)
		packs.demote("music_jazz_pad", packs.LATER)
		packs.demote("music_jazz_bass", packs.LATER) -- loading: stays
		packs.demote("music_square_pad", packs.FOCUS) -- NOW -> FOCUS: still ahead of the pad (LATER)
		packs.demote("music_square_pad", packs.NOW) -- never forward: stays FOCUS
		assert_true(w.calls[1].url:find("bass", 1, true) ~= nil)
		w.arrive("music_jazz_bass")
		packs.update()
		assert_true(w.calls[2].url:find("square", 1, true) ~= nil, "the demoted pad comes after the square")
		packs.PARALLEL = 2
	end)

	it("progress_keys counts what arrived, even when the bytes were taken", function()
		packs.want_music("jazz", packs.NOW)
		packs.update()
		local keys = GROUPS.jazz
		local got, total, pending, failed = packs.progress_keys(keys)
		assert_same({ got, total, pending, failed }, { 0, 7, 2, 0 })
		w.arrive("music_jazz_bass")
		packs.next_sound()
		got, total, pending = packs.progress_keys(keys)
		assert_same({ got, total, pending }, { 4, 7, 1 })
	end)

	it("asks for nothing when the build fetches nothing", function()
		w = setup({ offline = true })
		assert_false(packs.enabled())
		assert_eq(packs.want("music_jazz_bass", packs.NOW), nil)
		assert_false(packs.remote("music_jazz_bass"))
		assert_eq(packs.next_sound(), nil)
	end)
end)

describe("client.music_gate", function()
	local w
	before_each(function() w = setup() end)

	it("passes everything through when the build fetches nothing, and for tracks of the archive", function()
		assert_true(w.gate:ready(CAFE))
		assert_true(w.gate:ready(JAZZ) == false)
		w = setup({ offline = true })
		assert_true(w.gate:ready(JAZZ))
		assert_eq(w.gate:update(), nil)
	end)

	it("is ready only with every component installed", function()
		w.gate:request("jazz", JAZZ)
		assert_false(w.gate:ready(JAZZ))
		w.gate:update() -- asks the downloader (done in request); nothing arrived
		packs.update()
		w.arrive("music_jazz_bass")
		assert_eq(w.gate:update(), nil)
		assert_false(w.gate:ready(JAZZ), "one stem is not enough")
		w.arrive("music_jazz_pad")
		local due = w.gate:update()
		assert_true(due ~= nil)
		assert_eq(due.id, "jazz")
		assert_true(w.gate:ready(JAZZ))
		assert_eq(#w.installed, 2)
		assert_eq(w.gate:waiting(), nil)
	end)

	it("keeps only the last request; the flags follow the repeated request; the old files fall back", function()
		packs.PARALLEL = 1
		w.gate:request("jazz", JAZZ, false, nil)
		w.gate:request("square", SQUARE, false, nil)
		assert_eq(w.gate:waiting().id, "square")
		w.gate:request("square", SQUARE, true, true)
		assert_true(w.gate:waiting().all)
		assert_true(w.gate:waiting().party)
		packs.update()
		assert_true(w.calls[1].url:find("square", 1, true) ~= nil, "the wanted track is first in line")
		packs.PARALLEL = 2
	end)

	it("keeps the last tension / party request for the start, and nothing when no track waits", function()
		assert_false(w.gate:layer("tension", true), "nothing waits: the caller applies it")
		w.gate:request("jazz", JAZZ)
		assert_true(w.gate:layer("tension", true))
		assert_true(w.gate:layer("tension", false))
		assert_true(w.gate:layer("party", true))
		packs.update()
		w.arrive("music_jazz_bass")
		w.arrive("music_jazz_pad")
		local due = w.gate:update()
		assert_eq(due.layers.tension, false)
		assert_eq(due.layers.party, true)
		-- a request that starts afterwards begins with no layers
		w.gate:request("square", SQUARE)
		assert_eq(next(w.gate:waiting().layers), nil)
	end)

	it("a repeated request for the waiting track drops the older party layer (a newer request beats it) and keeps tension", function()
		w.gate:request("jazz", JAZZ, false, nil)
		w.gate:layer("party", false)
		w.gate:layer("tension", true)
		w.gate:request("jazz", JAZZ, true, nil) -- the full song: party follows `all`
		packs.update()
		w.arrive("music_jazz_bass")
		w.arrive("music_jazz_pad")
		local due = w.gate:update()
		assert_true(due.all)
		assert_eq(due.layers.party, nil, "no stale party request")
		assert_eq(due.layers.tension, true)
		-- a layer message that comes AFTER the repeated request still counts
		w.gate:request("square", SQUARE, false, nil)
		w.gate:request("square", SQUARE, true, nil)
		w.gate:layer("party", false)
		assert_eq(w.gate:waiting().layers.party, false)
	end)

	it("cancel() forgets the wanted track: its files may arrive, it never starts", function()
		w.gate:request("jazz", JAZZ)
		w.gate:cancel()
		assert_eq(w.gate:waiting(), nil)
		packs.update()
		w.arrive("music_jazz_bass")
		w.arrive("music_jazz_pad")
		assert_eq(w.gate:update(), nil)
		assert_eq(#w.installed, 2, "installed for later")
		assert_true(w.gate:ready(JAZZ))
	end)

	it("asks the downloader again every REWANT seconds while a track waits (a failed file is re-queued by want)", function()
		w.gate:request("song", CALM)
		packs.update()
		-- fail it three times: it is "failed" for good until it is asked for again
		for i = 1, packs.TRIES do
			w.calls[#w.calls].done_ = true
			w.calls[#w.calls].done(500, "")
			w.t = w.t + 10
			packs.update()
		end
		assert_eq(packs.state("song_calm"), "failed")
		local calls = #w.calls
		w.t = w.t + packs.RETRY_AFTER + 1
		w.gate:update() -- the reminder: want() queues it again
		packs.update()
		assert_eq(#w.calls, calls + 1)
	end)

	it("counts a refusal of the engine, asks the file again, and gives up on a file refused MAX_ERRORS times", function()
		w.refuse.song_calm = true
		w.gate:request("calm", CALM)
		packs.update()
		for i = 1, music_gate.MAX_ERRORS do
			assert_true(w.arrive("song_calm"), "arrival " .. i)
			w.gate:update()
			assert_false(w.gate:ready(CALM))
			w.t = w.t + packs.RETRY_AFTER * 2 ^ (i - 1) + 5
			w.gate:update()
			packs.update()
		end
		local st = w.gate:status()
		assert_eq(st.refused, music_gate.MAX_ERRORS)
		local calls = #w.calls
		w.t = w.t + 1000
		w.gate:update()
		packs.update()
		assert_eq(#w.calls, calls, "given up: no more requests for it")
		assert_eq(w.gate:waiting().id, "calm", "the track stays wanted (silent): the game goes on")
		assert_false(w.gate:ready(CALM))
	end)

	it("never raises: an install function that errors counts as a refusal", function()
		w.gate = music_gate.new({
			packs = packs, clock = function() return w.t end, remote = function(cid) return REMOTE[cid] end,
			install = function() error("boom") end,
		})
		w.gate:request("calm", CALM)
		packs.update()
		w.arrive("song_calm")
		assert_eq(w.gate:update(), nil)
		assert_eq(w.gate:status().refused, 1)
	end)

	it("reports its state for the QA bridge and the jukebox", function()
		w.gate:request("jazz", JAZZ)
		packs.update()
		w.arrive("music_jazz_bass")
		w.gate:update()
		local st = w.gate:status()
		assert_eq(st.waiting, "jazz")
		assert_eq(st.got, 4)
		assert_eq(st.total, 7)
		assert_eq(st.files, 1)
	end)
end)
