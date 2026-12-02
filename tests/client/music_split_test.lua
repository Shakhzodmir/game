-- The split tools/gen_defold.py makes for the MUSIC of the web build: which tracks stay in the archive, which are
-- replaced by a silent stub and shipped as plain files in packs/music/ (client/music_gate.lua downloads and installs
-- them). Checked on the generated outputs (client/assets_index.lua, assets/gen/audio.go, audio_web.go,
-- web_main.collection, web.settings, web_packs.txt) against a rule read from the CONTENT, so a district added later
-- is covered too. Run from the repository root.
local json = require("tools.lib.json")
local assets = require("client.assets")
local index = assets.index

local function read(path)
	local f = io.open(path, "rb")
	if not f then return nil end
	local s = f:read("*a")
	f:close()
	return (s:gsub("\r\n", "\n"))
end

local districts = json.decode(assert(read("content/districts.json"))).districts
local genres = json.decode(assert(read("content/genres.json"))).genres
local first = districts[1]
local own = {}
for _, s in ipairs(first.songs) do own[s.id] = true end

local remote = index.sounds.remote

-- the component paths of a generated audio object: {id -> {path, looping, group}} in file order
local function components(text)
	local out, order = {}, {}
	for id, data in text:gmatch('embedded_components {\n  id: "([^"]+)"\n  type: "sound"\n  data: "(.-)"\n}') do
		local path = data:match('sound: \\"([^"\\]+)\\"')
		out[id] = { path = path, looping = data:match("looping: (%d)"), group = data:match('group: \\"(%w+)\\"') }
		order[#order + 1] = id
	end
	return out, order
end

describe("the music of the web build (tools/gen_defold.py)", function()
	it("keeps the theme of the first district in the archive and makes every other theme remote, stem by stem", function()
		local stems_first = 0
		for did, stems in pairs(index.sounds.music) do
			local n = 0
			for stem, cid in pairs(stems) do
				n = n + 1
				if did == first.id then
					assert_eq(remote[cid], nil, did .. "/" .. stem .. " belongs to the first district: it stays in the archive")
				else
					assert_true(remote[cid] ~= nil, did .. "/" .. stem .. " should be remote")
					assert_eq(remote[cid].district, did, cid)
				end
			end
			if did == first.id then stems_first = n else assert_true(n > 0, did) end
			-- the stems of a remote theme are fetched together: one group, the same stems
			if did ~= first.id then
				local group = index.sounds.packs[did]
				assert_true(group ~= nil, did .. " has no group")
				assert_eq(#group, n, did .. ": every stem of the theme is in its group")
				for _, cid in ipairs(group) do assert_true(remote[cid] ~= nil, cid) end
			end
		end
		assert_true(stems_first > 0, "the first district has a theme")
		assert_eq(index.sounds.packs[first.id], nil, "no group for the first district")
	end)

	it("keeps only the OWN songs of the first district in the archive: every other song is remote, genre songs of that district too", function()
		local kept, away, genre_of_first = 0, 0, 0
		for sid, e in pairs(index.sounds.songs) do
			if own[sid] then
				kept = kept + 1
				assert_eq(remote[e.id], nil, sid .. " is a song of the first district: it stays in the archive")
			else
				away = away + 1
				assert_true(remote[e.id] ~= nil, sid .. " should be remote")
			end
		end
		assert_eq(kept, #first.songs, "all songs of the first district are in the archive")
		assert_true(away > 100, "most of the jukebox songs are remote")
		-- a genre that says "district": the first one (content/genres.json) still has remote songs: only songs[] of
		-- the district entry itself count as its own
		for _, g in ipairs(genres) do
			if g.district == first.id then
				for _, s in ipairs(g.songs) do
					genre_of_first = genre_of_first + 1
					assert_true(remote["song_" .. s.id] ~= nil, s.id .. " (genre " .. g.id .. " of the first district) should be remote")
				end
			end
		end
		assert_true(genre_of_first > 0, "the content has a genre in the first district (the case under test)")
	end)

	it("derives the split from the content only: nothing outside the music tracks is remote", function()
		local known = {}
		for _, stems in pairs(index.sounds.music) do for _, cid in pairs(stems) do known[cid] = true end end
		for _, e in pairs(index.sounds.songs) do known[e.id] = true end
		for cid in pairs(remote) do assert_true(known[cid], cid .. " is no music track") end
		-- notes and effects never leave the archive
		for _, byn in pairs(index.sounds.notes) do for _, cid in pairs(byn) do assert_eq(remote[cid], nil, cid) end end
		for _, cid in pairs(index.sounds.sfx) do assert_eq(remote[cid], nil, cid) end
	end)

	it("addresses each remote track next to index.html with its content hash and checks its size", function()
		local n = 0
		for cid, e in pairs(remote) do
			n = n + 1
			local rel, v = e.remote:match("^packs/music/(.+)%?v=(%x+)$")
			assert_true(rel ~= nil, cid .. ": packs/music/<path under assets/music>")
			assert_eq(#v, 10, cid .. ": a short content hash")
			local data = read("assets/music/" .. rel)
			assert_true(data ~= nil, rel)
			local f = assert(io.open("assets/music/" .. rel, "rb"))
			local size = f:seek("end")
			f:close()
			assert_eq(e.bytes, size, cid .. ": bytes is the file size")
			assert_true(size > 4000, cid .. " is a real track, bigger than a stub")
			assert_true(type(e.district) == "string" and e.district ~= "", cid .. " has a district")
		end
		assert_true(n > 0)
	end)

	it("the web audio object has the same components as audio.go; remote ones point at a stub of their own", function()
		local real, order_real = components(assert(read("assets/gen/audio.go")))
		local web, order_web = components(assert(read("assets/gen/audio_web.go")))
		assert_eq(#order_web, #order_real)
		local stub = assert(io.open("tools/audio/stub_silent.ogg", "rb"))
		local stub_size = stub:seek("end")
		stub:close()
		assert_true(stub_size < 6000, "the stub is tiny")
		local used = {}
		for i, id in ipairs(order_real) do
			assert_eq(order_web[i], id, "same components in the same order")
			local r, w = real[id], web[id]
			assert_eq(w.looping, r.looping, id)
			assert_eq(w.group, r.group, id)
			if remote[id] then
				assert_eq(w.path, "/assets/gen/stubs/music/" .. remote[id].remote:match("^packs/music/(.+)%?v="), id)
				assert_eq(used[w.path], nil, id .. ": a stub path is shared (set_sound would change both components)")
				used[w.path] = true
				local f = assert(io.open(w.path:sub(2), "rb"), w.path .. " is missing")
				local size = f:seek("end")
				f:close()
				assert_eq(size, stub_size, w.path .. " is the stub")
			else
				assert_eq(w.path, r.path, id .. ": a track of the archive is the same in both objects")
			end
			assert_true(w.path:find("/assets/music/", 1, true) ~= 1 or not remote[id], id .. ": no remote music in the web archive")
		end
	end)

	it("the web build starts from web_main.collection, the same as main.collection with the web audio object", function()
		local main = assert(read("main/main.collection"))
		local web = assert(read("assets/gen/web_main.collection"))
		local a, n = main:gsub('prototype: "/assets/gen/audio.go"', 'prototype: "/assets/gen/audio_web.go"')
		assert_eq(n, 1, "main.collection instances the audio object once")
		assert_eq(web, a)
		local settings = assert(read("assets/gen/web.settings"))
		assert_true(settings:find("\n[bootstrap]\nmain_collection = /assets/gen/web_main.collectionc\n", 1, true) ~= nil,
			"web.settings starts the web build from it")
		-- every other platform and the tests: game.project is untouched
		local gp = assert(read("game.project"))
		assert_true(gp:find("main_collection = /main/main.collectionc", 1, true) ~= nil, "game.project keeps main.collection")
	end)

	it("web_packs.txt lists the remote music files, and tools/build_web.sh copies them to packs/music/", function()
		local list = assert(read("assets/gen/web_packs.txt"))
		local listed = {}
		for line in list:gmatch("[^\n]+") do listed[line] = true end
		local n = 0
		for cid, e in pairs(remote) do
			n = n + 1
			assert_true(listed["assets/music/" .. e.remote:match("^packs/music/(.+)%?v=")], cid .. " is not in web_packs.txt")
		end
		local music_lines = 0
		for line in pairs(listed) do
			if line:find("^assets/music/") then music_lines = music_lines + 1 end
		end
		assert_eq(music_lines, n)
		local sh = assert(read("tools/build_web.sh"))
		assert_true(sh:find('assets/music/*) dst="$out/packs/music/${src#assets/music/}"', 1, true) ~= nil, "copied to packs/music/")
	end)
end)
