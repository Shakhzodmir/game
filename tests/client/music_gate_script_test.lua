-- main/audio.script with the music on demand (the web build) on the strict Defold stub: the real script, the real
-- client/packs.lua with a fake network, the real registry. Pins the rules of the gate in front of every music start
-- (client/music_gate.lua): a track starts only when ALL its data is here and is still the wanted one; until then the
-- music that plays goes on (or the silence stays); layers asked meanwhile are applied at the start; late data never
-- goes through resync; failures retry; no connection leaves the game playable and silent.

local town_stub = require("tests.client.town_defold_stub")
local assets = require("client.assets")
local audio = require("client.audio")
local packs = require("client.packs")

local THEME = "jazz"        -- a remote theme (the first district, cafe, is in the archive)
local THEME2 = "square"     -- another one
local SONG = "bossa_breeze" -- a remote song
local OWN_SONG = "rainy_window" -- a song of the first district: in the archive

-- a fake network: every request waits until the test answers it
local function web()
	local w = { calls = {} }
	w.request = function(url, done, seconds) w.calls[#w.calls + 1] = { url = url, done = done, seconds = seconds } end
	return w
end

local function cid_of_url(url)
	local rel = url:match("/packs/(music/[^?]+)%?v=")
	for cid, e in pairs(assets.index.sounds.remote) do
		if e.remote:find(rel, 1, true) then return cid, e end
	end
	return nil
end

local function body_of(url)
	local _, e = cid_of_url(url)
	return string.rep("x", e.bytes)
end

local function with_web(fn)
	local E = town_stub.boot({})
	local w = web()
	local parallel = packs.PARALLEL
	local ok, err = pcall(function()
		local app = require("client.app")
		packs.init({
			request = w.request, clock = function() return E.clock end, base = "https://host/game/", images = {}, groups = {},
			sounds = assets.index.sounds.remote, sound_groups = assets.index.sounds.packs,
		})
		local a = E.object("main/audio.script", { url = "main:/audio#audio" })
		a:init()
		-- one frame of the game: the downloader first (app.script), then the audio script
		local env = { E = E, a = a, w = w, app = app }
		function env.frame(n)
			for _ = 1, n or 1 do
				packs.update()
				a:step(1)
			end
		end
		-- answers every request that is waiting (and those the answers let start) as the network would: `answer(call)`
		-- returns status, body (nil: the default, 200 with the right size); returns how many were answered
		function env.serve(answer, only)
			local n = 0
			for _ = 1, 400 do
				packs.update()
				local progressed = false
				for _, c in ipairs(w.calls) do
					if not c.done_ and (not only or only(c)) then
						c.done_ = true
						local status, body = 200, nil
						if answer then status, body = answer(c) end
						if status ~= "hold" then -- "hold": left unanswered on purpose, the test answers it by hand
							if status == 200 and body == nil then body = body_of(c.url) end
							c.done(status, body)
							n = n + 1
						end
						progressed = true
					end
				end
				if not progressed then break end
			end
			return n
		end
		function env.pending_calls()
			local n = 0
			for _, c in ipairs(w.calls) do if not c.done_ then n = n + 1 end end
			return n
		end
		function env.url_of(id)
			for _, p in ipairs(E.sounds.played) do
				if string.find(p.url, "#" .. id, 1, true) then return p.url end
			end
			return nil
		end
		function env.played_stems(did)
			local n = 0
			for _, stem in ipairs(assets.music_stems(did)) do
				if env.url_of(assets.music_id(did, stem)) then n = n + 1 end
			end
			return n
		end
		env.only_theme = function(did)
			return function(c)
				local cid = cid_of_url(c.url)
				return cid and cid:find("^music_" .. did .. "_") ~= nil
			end
		end
		fn(env)
	end)
	packs.init({}) -- nothing is fetched by the tests that follow
	packs.PARALLEL = parallel
	town_stub.shutdown()
	if not ok then error(err, 0) end
end

local function stems_of(did) return #assets.music_stems(did) end

describe("main/audio.script: music on demand (the web build)", function()
	it("starts the music of the archive at once, with no request", function()
		with_web(function(t)
			t.a:message("music", { district = "cafe" })
			assert_eq(t.played_stems("cafe"), stems_of("cafe"))
			t.a:message("music", { district = OWN_SONG })
			t.frame(2)
			assert_eq(audio.status.song, OWN_SONG)
			assert_eq(#t.w.calls, 0, "nothing was asked for")
			assert_eq(audio.status.waiting, nil)
			assert_eq(#t.E.sounds.installed, 0)
		end)
	end)

	it("keeps the music that plays while a remote theme comes, then starts ALL its stems in one frame", function()
		with_web(function(t)
			t.a:message("music", { district = "cafe" })
			t.frame(2)
			local before = #t.E.sounds.played
			t.a:message("music", { district = THEME })
			t.frame(1)
			assert_eq(#t.E.sounds.played, before, "no sound started")
			assert_eq(#t.E.sounds.stopped, 0, "the music that plays was not touched")
			assert_eq(audio.status.district, "cafe")
			assert_eq(audio.status.waiting, THEME)
			assert_true(audio.status.waiting_total > 0)
			-- the theme is asked for first in line: the first two requests are two of its stems
			assert_eq(#t.w.calls, packs.PARALLEL)
			for _, c in ipairs(t.w.calls) do assert_true(c.url:find("/packs/music/" .. THEME .. "/", 1, true) ~= nil, c.url) end
		end)
	end)

	it("a theme starts only with every stem: one missing stem keeps it waiting, the last one starts all in one frame", function()
		with_web(function(t)
			t.a:message("music", { district = "cafe" })
			t.frame(2)
			t.a:message("music", { district = THEME })
			local n = stems_of(THEME)
			local held
			t.serve(function(c)
				if not held then held = c; return "hold" end
				return 200
			end)
			-- the held request: not answered yet (serve marked it done_, so answer it by hand later)
			assert_true(held ~= nil, "one request was held back")
			t.frame(3)
			assert_eq(audio.status.waiting, THEME, "one stem is missing: the track is still wanted, not started")
			assert_eq(t.played_stems(THEME), 0, "not one stem of the theme started")
			assert_eq(audio.status.district, "cafe", "the old theme plays on")
			assert_eq(#t.E.sounds.installed, n - 1)
			-- the last file arrives
			local before = #t.E.sounds.played
			held.done(200, body_of(held.url))
			t.frame(1)
			assert_eq(#t.E.sounds.installed, n)
			assert_eq(#t.E.sounds.played - before, n, "every stem started in this one frame")
			assert_eq(t.played_stems(THEME), n)
			assert_eq(audio.status.waiting, nil)
			assert_eq(audio.status.district, THEME)
			-- the old theme goes out by the ordinary crossfade, the new one comes in from silence
			assert_eq(audio.status.tracks, 2)
			t.a:run(1.0)
			assert_eq(audio.status.tracks, 1)
			-- every stem got the data of ITS file: the sound resource of the component, bytes of its size
			for _, stem in ipairs(assets.music_stems(THEME)) do
				local cid = assets.music_id(THEME, stem)
				local path
				for _, inst in ipairs(t.E.sounds.installed) do
					if inst.path:find("#" .. cid, 1, true) then path = inst.path; assert_eq(#inst.bytes, assets.index.sounds.remote[cid].bytes, cid) end
				end
				assert_true(path ~= nil, cid .. " was installed")
			end
			-- the bytes are gone from the downloader (the engine has them)
			assert_eq(packs.status().held, 0)
		end)
	end)

	it("only the last wanted track counts: a new request replaces the waiting one", function()
		with_web(function(t)
			t.a:message("music", { district = "cafe" })
			t.frame(2)
			t.a:message("music", { district = THEME })
			t.a:message("music", { district = THEME2 })
			t.frame(1)
			assert_eq(audio.status.waiting, THEME2)
			-- the files of the wanted one come first in line (the other's fell back); every file of both arrives in the end:
			-- the abandoned theme is installed for later but never starts, the wanted one starts
			assert_true(t.w.calls[1].url:find("/packs/music/" .. THEME2 .. "/", 1, true) ~= nil, t.w.calls[1].url)
			t.serve()
			t.frame(2)
			assert_eq(t.played_stems(THEME), 0, "the abandoned theme does not start")
			assert_eq(audio.status.district, THEME2)
			assert_eq(t.played_stems(THEME2), stems_of(THEME2))
			assert_eq(audio.status.waiting, nil)
			-- asking for the first one again: its data is here, it starts at once, nothing is requested
			local calls = #t.w.calls
			t.a:message("music", { district = THEME })
			assert_eq(#t.w.calls, calls)
			assert_eq(audio.status.waiting, nil)
			assert_eq(t.played_stems(THEME), stems_of(THEME))
		end)
	end)

	it("the files of a track nobody wants any more go back in the line", function()
		with_web(function(t)
			packs.PARALLEL = 1
			t.a:message("music", { district = THEME })
			t.frame(1) -- one request started (a stem of THEME), the others of THEME are queued
			t.a:message("music", { district = THEME2 })
			t.frame(1)
			-- the next requests are those of THEME2, not the rest of THEME
			t.w.calls[1].done_ = true
			t.w.calls[1].done(200, body_of(t.w.calls[1].url))
			t.frame(1)
			assert_true(t.w.calls[2].url:find("/packs/music/" .. THEME2 .. "/", 1, true) ~= nil, t.w.calls[2].url)
		end)
	end)

	it("a request for the track that already plays cancels the waiting one", function()
		with_web(function(t)
			t.a:message("music", { district = "cafe" })
			t.frame(2)
			t.a:message("music", { district = THEME })
			t.frame(1)
			assert_eq(audio.status.waiting, THEME)
			t.a:message("music", { district = "cafe" })
			t.frame(1)
			assert_eq(audio.status.waiting, nil)
			t.serve()
			t.frame(3)
			assert_eq(t.played_stems(THEME), 0, "the cancelled theme does not start when its files come")
			assert_eq(audio.status.district, "cafe")
			assert_eq(#t.E.sounds.stopped, 0)
		end)
	end)

	it("stop_music clears the waiting track: the silence stays when its data comes", function()
		with_web(function(t)
			t.a:message("music", { district = THEME })
			t.frame(1)
			assert_eq(audio.status.waiting, THEME)
			t.a:message("stop_music", {})
			t.frame(1)
			assert_eq(audio.status.waiting, nil)
			t.serve()
			t.frame(3)
			assert_eq(t.played_stems(THEME), 0)
			assert_false(audio.status.playing)
		end)
	end)

	it("keeps the layers asked while waiting and applies them at the real start (party before tension)", function()
		with_web(function(t)
			t.a:message("music", { district = "cafe" })
			t.frame(2)
			t.a:message("music", { district = THEME })
			t.a:message("layer", { name = "tension", on = true })
			t.frame(1)
			assert_false(audio.status.layers.tension, "the old theme does not get the layer of the one that is coming")
			t.serve()
			t.frame(1)
			assert_eq(audio.status.district, THEME)
			assert_true(audio.status.layers.tension, "the layer asked while waiting is on at the start")
			assert_false(audio.status.layers.party)
			-- party asked while waiting wins over tension, as it does when the track plays
			t.a:message("music", { district = THEME2 })
			t.a:message("layer", { name = "tension", on = true })
			t.a:message("layer", { name = "party", on = true })
			t.serve()
			t.frame(1)
			assert_eq(audio.status.district, THEME2)
			assert_true(audio.status.layers.party)
			assert_false(audio.status.layers.tension)
		end)
	end)

	it("a newer request beats an older layer message, waiting or not: the party layer ends up the same", function()
		-- the sequence: the track is asked for, a layer message turns party off, the track is asked for again as the full song
		local function party_after(wait)
			local result
			with_web(function(t)
				if not wait then t.serve(nil, t.only_theme(THEME)) end -- the data is here: the track starts at once
				t.a:message("music", { district = THEME })
				t.a:message("layer", { name = "party", on = false })
				t.a:message("music", { district = THEME, all = true })
				t.serve()
				t.frame(2)
				assert_eq(audio.status.district, THEME)
				result = audio.status.layers.party
			end)
			return result
		end
		local playing = party_after(false)
		assert_true(playing, "a track that plays: the newer request turns the party layer on")
		assert_eq(party_after(true), playing, "a track that waited ends up the same")
	end)

	it("the flags of the last request for the waiting track are the ones that start it (all, party)", function()
		with_web(function(t)
			t.a:message("music", { district = THEME })
			t.a:message("music", { district = THEME, all = true, party = true })
			t.serve()
			t.frame(1)
			assert_eq(audio.status.district, THEME)
			assert_true(audio.status.layers.party)
			assert_eq(audio.status.stems_on, audio.status.stems - 1, "every stem but the tension layer")
		end)
	end)

	it("unlocked stems are decided at the real start, from the meta of that moment", function()
		with_web(function(t)
			t.a:message("music", { district = THEME })
			t.frame(1)
			-- (the meta's unmuted stems of the district: whatever it says when the data is here)
			t.serve()
			t.frame(1)
			local expected = 0
			for _, s in ipairs(t.app.meta:unmuted_stems(THEME)) do if not audio.LAYERS[s] then expected = expected + 1 end end
			assert_eq(audio.status.stems_on, expected)
		end)
	end)

	it("never starts late data through resync: a resync restarts only what plays", function()
		with_web(function(t)
			t.a:message("music", { district = "cafe" })
			t.frame(2)
			t.a:message("music", { district = THEME })
			local played = #t.E.sounds.played
			local resyncs0 = audio.status.resyncs -- (audio.status is shared by every test of the run)
			t.a:message("resync", {})
			t.frame(1)
			assert_eq(audio.status.resyncs, resyncs0 + 1)
			assert_eq(#t.E.sounds.played - played, stems_of("cafe"), "only the stems of the track that plays restarted")
			assert_eq(t.played_stems(THEME), 0)
			t.serve()
			local resyncs = audio.status.resyncs
			t.frame(1)
			assert_eq(audio.status.resyncs, resyncs, "the late start is a start, not a resync")
			assert_eq(t.played_stems(THEME), stems_of(THEME))
		end)
	end)

	it("a jukebox song that is not here yet starts when its file arrives, in its genre's key", function()
		with_web(function(t)
			t.a:message("music", { district = "cafe" })
			t.frame(2)
			t.a:message("music", { district = SONG })
			t.frame(1)
			assert_eq(audio.status.waiting, SONG)
			assert_eq(audio.status.waiting_total, assets.index.sounds.remote[assets.song(SONG).id].bytes)
			assert_eq(audio.status.waiting_got, 0)
			assert_eq(#t.w.calls, 1)
			assert_true(t.w.calls[1].url:find("/packs/music/songs/" .. SONG .. ".ogg", 1, true) ~= nil)
			assert_eq(audio.status.song, "cafe", "the theme plays on while the song comes")
			t.serve()
			t.frame(2)
			assert_eq(audio.status.song, SONG)
			assert_true(audio.status.single)
			assert_eq(audio.status.district, "jazz")
			assert_eq(audio.status.waiting, nil)
			assert_eq(#t.E.sounds.installed, 1)
			-- picked again later: it is here, it starts at once
			t.a:message("music", { district = "cafe" })
			t.a:run(1)
			local calls = #t.w.calls
			t.a:message("music", { district = SONG })
			assert_eq(#t.w.calls, calls)
			assert_eq(audio.status.waiting, nil)
		end)
	end)

	it("a theme fetched ahead is installed when it arrives and starts at once when it is wanted", function()
		with_web(function(t)
			packs.want_music(THEME, packs.NEXT) -- what main/app.script does for the next district
			t.serve()
			t.frame(2)
			assert_eq(#t.E.sounds.installed, stems_of(THEME), "nobody waited: the bytes went to the engine all the same")
			assert_eq(packs.status().held, 0)
			assert_eq(t.played_stems(THEME), 0)
			local calls = #t.w.calls
			t.a:message("music", { district = THEME })
			assert_eq(#t.w.calls, calls)
			assert_eq(t.played_stems(THEME), stems_of(THEME), "started in the same frame as the request")
		end)
	end)

	it("a failed download is tried again and the track starts when it finally comes", function()
		with_web(function(t)
			t.a:message("music", { district = SONG })
			t.serve(function() return 500, "" end)
			t.frame(1)
			assert_eq(audio.status.waiting, SONG)
			assert_true(packs.status().errors >= 1)
			-- the downloader tries again after its pause; this time it works
			t.a:run(packs.PAUSE + 0.5)
			t.serve()
			t.frame(2)
			assert_eq(audio.status.song, SONG)
		end)
	end)

	it("a file the engine refuses is asked for again; a file it keeps refusing leaves the track silent, not the game broken", function()
		with_web(function(t)
			local refused = 0
			t.E.sounds.refuse = function(path) refused = refused + 1; return refused <= 1 end -- once
			t.a:message("music", { district = SONG })
			t.serve()
			t.frame(2)
			assert_eq(refused, 1)
			assert_eq(audio.status.waiting, SONG, "refused: not started")
			assert_eq(packs.state(assets.song(SONG).id), "failed")
			-- asked for again (after the pause of a failed file), accepted now
			t.a:run(packs.RETRY_AFTER + 2)
			t.serve()
			t.frame(2)
			assert_eq(audio.status.song, SONG)
		end)
		with_web(function(t)
			t.E.sounds.refuse = function() return true end -- always
			t.a:message("music", { district = SONG })
			for _ = 1, 12 do
				t.serve()
				t.a:run(packs.RETRY_AFTER * 3)
			end
			t.frame(1)
			assert_eq(audio.status.waiting, SONG)
			assert_false(audio.status.playing)
			-- the game goes on: a note and an effect still sound
			local before = #t.E.sounds.played
			t.a:message("sfx", { name = "tap" })
			assert_eq(#t.E.sounds.played, before + 1)
		end)
	end)

	it("with no connection the game stays playable and silent, and the music starts when the link comes back", function()
		with_web(function(t)
			t.a:message("music", { district = THEME })
			-- every request fails, for a long time
			for _ = 1, 40 do
				t.serve(function() return nil, nil end)
				t.a:run(5)
			end
			assert_true(packs.offline(), "the downloader knows the link is down")
			assert_eq(audio.status.waiting, THEME)
			assert_true(audio.status.waiting_offline)
			assert_false(audio.status.playing)
			-- effects and notes are not affected
			local before = #t.E.sounds.played
			t.a:message("sfx", { name = "tap" })
			t.a:message("note", { color = "red", wave = 1 })
			t.a:run(0.5)
			assert_true(#t.E.sounds.played > before)
			-- the link comes back: the downloader's next round brings the files and the theme starts
			for _ = 1, 40 do
				t.a:run(10)
				t.serve()
				if audio.status.playing then break end
			end
			assert_true(audio.status.playing)
			assert_eq(audio.status.district, THEME)
			assert_eq(t.played_stems(THEME), stems_of(THEME))
		end)
	end)

	it("is the old pass-through when the build fetches nothing (other platforms, the tests)", function()
		local E = town_stub.boot({})
		local ok, err = pcall(function()
			packs.init({})
			local a = E.object("main/audio.script", { url = "main:/audio#audio" })
			a:init()
			a:message("music", { district = THEME })
			assert_eq(#E.sounds.played, stems_of(THEME), "the theme starts at once")
			assert_eq(audio.status.waiting, nil)
			assert_eq(#E.sounds.installed, 0)
		end)
		town_stub.shutdown()
		if not ok then error(err, 0) end
	end)
end)
