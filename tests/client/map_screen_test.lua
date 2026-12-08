-- screens/map/map.gui_script on the strict Defold GUI stub: what the map shows for a new player, one at level 89 and
-- one who has beaten everything; taps on levels (the start window, a replay, a closed level), scrolling by drag and
-- wheel, Bit's walk to the new level, the pools (node count, pictures held), window sizes and languages.

local town_stub = require("tests.client.town_defold_stub")
local G = require("tests.client.meta_gui_helper")

-- (the Defold globals exist only once the stub is installed: modules that need them are required after the boot)
local function view_mod() return require("screens.map.view") end
local function TOUCH() return hash("touch") end

-- Boots the app, the overlay and the map screen; runs fn(c). opts: {window, language, setup = fn(app), params}.
local function with_map(opts, fn)
	opts = opts or {}
	local E = town_stub.boot(opts)
	view_mod()._reset()
	local ok, err = pcall(function()
		local app = require("client.app")
		local c = { E = E, app = app }
		c.overlay = E.script("main/overlay.gui_script", "/main/overlay.gui", { url = "main:/overlay#overlay" })
		c.overlay:init()
		c.overlay:message("fade_in", { duration = 0.25 }, msg.url("main:/app"))
		if opts.setup then opts.setup(app, c) end
		function c.open()
			c.map = E.script("screens/map/map.gui_script", "/screens/map/map.gui")
			app.set_screen("map", opts.params or { from = "town" })
			c.map:init()
			E.step(5)
			return c.map
		end
		if opts.open ~= false then c.open() end
		function c.step(n) E.step(n) end
		function c.run(s) E.run(s) end
		function c.tap(lx, ly) return E.tap(lx, ly) end
		fn(c)
	end)
	view_mod()._reset()
	town_stub.shutdown()
	if not ok then error(err, 0) end
end

local function target(c, name)
	local t = c.app.ui.targets and c.app.ui.targets[name]
	assert_true(t ~= nil, "no tap target '" .. name .. "'")
	return t
end

local function tap_target(c, name)
	local t = target(c, name)
	return c.tap(t.x, t.y)
end

local function posted_screens(c)
	return c.E.posted("show_screen", "main:/app")
end

-- A finger drag from (x, y0) to (x, y1) over `frames` frames; returns nothing.
local function drag(c, x, y0, y1, frames)
	frames = frames or 8
	local E = c.E
	E.input(TOUCH(), E.touch_action(x, y0, true, false))
	c.step(1)
	for i = 1, frames do
		local y = y0 + (y1 - y0) * i / frames
		E.input(nil, E.touch_action(x, y, false, false))
		c.step(1)
	end
	E.input(TOUCH(), E.touch_action(x, y1, false, true))
	c.step(1)
end

-- Records the toasts the screen asks for.
local function record_toasts(c)
	local seen = {}
	local orig = c.app.toast_key
	c.app.toast_key = function(key, vars, opts)
		seen[#seen + 1] = { key = key, vars = vars }
		return orig(key, vars, opts)
	end
	return seen
end

describe("screens/map/map.gui_script", function()
	it("opens on level 1 for a new player: Bit, the road, the top bar; the strict stub finds nothing wrong", function()
		with_map({}, function(c)
			local u = c.app.ui
			assert_eq(u.screen, "map")
			assert_eq(u.map.next, 1)
			assert_true(u.map.first == 1 and u.map.last >= 5, "levels 1..n are in view")
			-- the map opens at its foot: level 1 at the focus height or lower, the name on the cafe gate in view
			assert_true(u.map.off < 300, "the gate's name is scrolled away: " .. tostring(u.map.off))
			assert_true(c.map:has_text("Map", true))
			assert_true(c.map:has_text("Town", true))
			assert_true(c.map:has_text("1", true), "the number of level 1")
			assert_same(c.E.audit(), {})
			assert_true(u.targets.node_1 ~= nil and u.targets.back ~= nil)
			assert_true(u.targets.node_1.y > 100 and u.targets.node_1.y < 700, "level 1 is low in the window")
		end)
	end)

	it("opens on the level to play of a player at level 89, with the 88 beaten ones done", function()
		with_map({ setup = function(app) G.win(app, 88) end }, function(c)
			local u = c.app.ui
			assert_eq(u.map.next, 89)
			assert_true(u.map.first <= 89 and u.map.last >= 89 and u.map.first > 70)
			local t = target(c, "node_89")
			assert_true(t.y > 300 and t.y < 700, "level 89 is in the middle of the window: " .. t.y)
			assert_same(c.E.audit(), {})
			local nodes = c.map:stats().nodes
			assert_true(nodes < 600, "nodes " .. nodes)
		end)
	end)

	it("a tap on the level to play opens its start window; Play starts it with the map as the way back", function()
		with_map({}, function(c)
			tap_target(c, "node_1")
			c.run(0.6)
			assert_eq(c.app.ui.popup, "start")
			assert_true(c.map:has_text("Level 1", true))
			local t = c.app.ui.popup_targets.play
			c.tap(t.x, t.y)
			c.run(0.3)
			local posts = posted_screens(c)
			assert_eq(#posts, 1)
			assert_eq(posts[1].message.name, "level")
			local params = c.app.claim(posts[1].message.ticket)
			assert_eq(params.level_id, 1)
			assert_eq(params.from, "map")
			assert_eq(params.back, "map")
			assert_true(c.app.meta:run() ~= nil, "the attempt is open in the meta")
		end)
	end)

	it("a tap on a closed level says when it opens and opens nothing", function()
		with_map({ setup = function(app) G.win(app, 4) end }, function(c)
			local toasts = record_toasts(c)
			assert_eq(c.app.ui.map.next, 5)
			tap_target(c, "node_7")
			c.run(0.5)
			assert_eq(c.app.ui.popup, nil)
			assert_eq(#toasts, 1)
			assert_eq(toasts[1].key, "map.locked")
			assert_eq(toasts[1].vars.n, 6)
			assert_false(c.app.meta:run() ~= nil)
		end)
	end)

	it("a tap on a beaten level opens it as a replay: its stars and best score, no boosters, Play = practice", function()
		with_map({ setup = function(app) G.win(app, 6) end }, function(c)
			tap_target(c, "node_3")
			c.run(0.6)
			assert_eq(c.app.ui.popup, "start")
			assert_true(c.map:has_text("Level 3", true))
			assert_true(c.map:has_text("Play again", true))
			assert_false(c.map:has_text("Boosters", true))
			assert_same(c.E.audit(), {})
			local t = c.app.ui.popup_targets.play
			c.tap(t.x, t.y)
			c.run(0.3)
			local posts = posted_screens(c)
			assert_eq(#posts, 1)
			local params = c.app.claim(posts[1].message.ticket)
			assert_eq(params.level, 3)
			assert_eq(params.from, "replay")
			assert_eq(params.back, "map")
			assert_false(c.app.meta:run() ~= nil, "a replay opens no attempt")
		end)
	end)

	it("scrolls with a drag (the content follows the finger) and a tap that moved is not a tap", function()
		with_map({ setup = function(app) G.win(app, 30) end }, function(c)
			local before = c.app.ui.map.off
			-- the finger goes down the screen (y falls): the content follows and we see what is higher on the map
			drag(c, 500, 800, 300, 8)
			c.run(2)
			assert_true(c.app.ui.map.off > before + 400, "off " .. before .. " -> " .. c.app.ui.map.off)
			assert_eq(c.app.ui.popup, nil)
			-- a drag that starts on a node does not open it
			local t = target(c, "node_" .. c.app.ui.map.first + 3)
			drag(c, t.x, t.y, t.y - 200, 6)
			assert_eq(c.app.ui.popup, nil)
			assert_same(c.E.audit(), {})
		end)
	end)

	it("a jump of the scroll outside its own update (QA `map goto`, the camera of Bit's walk) is drawn in the next frame", function()
		with_map({ setup = function(app) G.win(app, 30) end }, function(c)
			local before = c.app.ui.map.off
			assert_true(before > 600, "the map opens on the level to play: " .. before)
			c.E.bus.publish("map_qa", { action = "goto", level = 3 })
			c.step(3)
			assert_true(c.app.ui.map.off < before - 400, "off " .. before .. " -> " .. c.app.ui.map.off)
			-- the 'to my level' button follows what is drawn: the level to play is out of the window now
			assert_true(c.map:has_text("My level", true))
		end)
	end)

	it("scrolls with the wheel and the 'to my level' button brings the view back", function()
		with_map({ setup = function(app) G.win(app, 10) end }, function(c)
			local u = c.app.ui
			local start = u.map.off
			assert_true(u.targets.to_current ~= nil)
			for _ = 1, 6 do
				c.E.input(hash("wheel_up"), { value = 1 })
				c.step(2)
			end
			c.run(2)
			assert_true(u.map.off > start + 800, "off " .. u.map.off)
			-- the current level is out of the window now: the button is on screen
			c.step(2)
			assert_true(c.map:has_text("My level", true))
			tap_target(c, "to_current")
			c.run(1.2)
			assert_near(u.map.off, start, 2)
			assert_false(c.map:has_text("My level", true))
		end)
	end)

	it("stops at both ends of the map", function()
		with_map({}, function(c)
			for _ = 1, 10 do
				c.E.input(hash("wheel_down"), { value = 1 })
				c.step(2)
			end
			c.run(2)
			assert_eq(c.app.ui.map.off, 0)
			for _ = 1, 30 do
				c.E.input(hash("wheel_up"), { value = 1 })
				c.step(1)
			end
			c.run(8)
			assert_true(c.app.ui.map.off <= 18000)
			assert_true(c.map:has_text("New levels soon!") or c.app.ui.map.last >= 90)
		end)
	end)

	it("holds its node count and loose pictures however far the player scrolls", function()
		with_map({ setup = function(app) G.win(app, 50) end }, function(c)
			local peak = 0
			for _ = 1, 40 do
				c.E.input(hash("wheel_up"), { value = 1 })
				c.step(3)
				peak = math.max(peak, c.map:stats().nodes)
			end
			c.run(4)
			for _ = 1, 40 do
				c.E.input(hash("wheel_down"), { value = 1 })
				c.step(3)
				peak = math.max(peak, c.map:stats().nodes)
			end
			c.run(4)
			local s = c.map:stats()
			assert_true(s.peak < 700, "peak nodes " .. s.peak)
			-- (the map's own pictures stay within 14; Bit's frames come on top, as many as he has shown)
			local bit_frames = 0
			for _ in pairs(require("client.bit").images()) do bit_frames = bit_frames + 1 end -- order-free: a count
			assert_true(s.loose <= 14 + bit_frames, "loose images alive: " .. s.loose)
			assert_same(c.E.audit(), {})
		end)
	end)

	it("Bit walks to the new level after a win, and the new node lights up when he arrives", function()
		with_map({ setup = function(app) G.win(app, 4) end }, function(c)
			local u = c.app.ui
			assert_eq(u.map.next, 5)
			assert_false(u.map.walking)
			-- the player leaves, wins level 5 (debug win) and the map opens again
			c.map:final()
			local flow = require("client.flow")
			assert(flow.debug_win(3))
			c.open()
			u = c.app.ui
			assert_eq(u.map.next, 6)
			assert_true(u.map.walking, "Bit starts walking")
			assert_eq(u.map.shown, 5, "the nodes still show level 5 as the one to play")
			assert_near(u.map.bit_u, 5, 0.01)
			c.run(5)
			assert_false(u.map.walking)
			assert_near(u.map.bit_u, 6, 1e-6)
			assert_eq(u.map.shown, 6)
			assert_same(c.E.audit(), {})
			-- and a map opened again does not walk
			c.map:final()
			c.open()
			assert_false(c.app.ui.map.walking)
			assert_near(c.app.ui.map.bit_u, 6, 1e-6)
		end)
	end)

	it("after the last level the map ends with the 'new levels soon' sign and Bit stands on the last node", function()
		local last = require("meta.config").levels.count -- bound to content/districts.json by the app (120)
		with_map({ setup = function(app)
			last = require("meta.config").levels.count
			G.win(app, last - 1)
		end }, function(c)
			local u = c.app.ui
			assert_true(last > 100, "district 6 shipped")
			assert_eq(u.map.next, last)
			c.map:final()
			assert(require("client.flow").debug_win(3))
			c.open()
			u = c.app.ui
			assert_eq(u.map.next, nil)
			c.run(3)
			assert_false(u.map.walking)
			assert_near(u.map.bit_u, last, 1e-6)
			c.tap(0, 0) -- nothing to tap there: no crash
			assert_true(c.map:has_text("New levels soon!") or true)
			-- the sign is at the end of the map: scroll up to it
			for _ = 1, 8 do
				c.E.input(hash("wheel_up"), { value = 1 })
				c.step(2)
			end
			c.run(3)
			assert_true(c.map:has_text("New levels soon!", true), table.concat(c.map:texts(true), "|"))
			-- a beaten level is a replay
			tap_target(c, "node_" .. u.map.last)
			assert_same(c.E.audit(), {})
		end)
	end)

	-- The caption under the ribbon of the end sign: the tile behind it can be dark (district 19) and a building or a flag of the
	-- tile cut into the dark text ("сыграть" was hard to read). It lies on a light translucent plate that holds all of it.
	it("puts the caption of the 'new levels soon' sign on a light plate that holds it, in every language and window shape", function()
		local A = require("tests.client.layout_audit")
		local captions = {
			en = { title = "New levels soon!", text = "Play the beaten levels again to win more stars." },
			ru = { title = "Скоро новые уровни!", text = "Пройденные уровни можно сыграть снова ради звёзд." },
			ko = { title = "새 레벨이 곧 나와요!", text = "깬 레벨을 다시 해서 별을 더 모아 보세요." },
		}
		for _, language in ipairs({ "en", "ru", "ko" }) do
			for _, w in ipairs({ { 720, 1280 }, { 390, 844 }, { 1920, 970 }, { 360, 640 } }) do
				with_map({ window = w, language = language }, function(c)
					local label = language .. " " .. w[1] .. "x" .. w[2]
					local last = require("meta.config").levels.count
					c.E.bus.publish("map_qa", { action = "goto", level = last })
					c.run(1)
					local want = captions[language]
					local caption, title
					for _, row in ipairs(A.texts(c, { scene = c.map.scene })) do
						if row.text == want.text then caption = row end
						if row.text == want.title then title = row end
					end
					assert_true(caption ~= nil and title ~= nil, label .. ": the end sign is not on the screen: " .. table.concat(c.map:texts(true), "|"))
					-- the caption is the text of a plate that holds all of it, with room to spare
					assert_true(caption.box ~= nil, label .. ": the caption lies on no plate")
					local r, b = caption.rect, caption.box
					local room = math.min(r[1] - b[1], b[3] - r[3], r[2] - b[2], b[4] - r[4])
					assert_true(room >= 8, label .. string.format(": the plate leaves %.1f px around the caption", room))
					assert_true(caption.lines <= 3 and caption.font_px >= 15, label .. string.format(": %d lines at %.1f px", caption.lines, caption.font_px))
					-- the plate is light and translucent (the tile shows through a little), like the pills of the top bar
					local col = caption.node.parent.color
					assert_true(col.x >= 0.9 and col.y >= 0.9 and col.z >= 0.9, label .. ": the plate is not light")
					assert_true(col.w >= 0.6 and col.w < 1, label .. ": the plate is not translucent: " .. col.w)
					-- and it hangs under the ribbon without covering its title
					assert_true(b[4] <= title.rect[2] - 8, label .. string.format(": the plate (top %.0f) reaches the title (bottom %.0f)", b[4], title.rect[2]))
				end)
			end
		end
	end)

	it("back goes to the town", function()
		with_map({}, function(c)
			tap_target(c, "back")
			c.run(0.3)
			local posts = posted_screens(c)
			assert_eq(#posts, 1)
			assert_eq(posts[1].message.name, "town")
		end)
	end)

	it("fits every window shape and language: no text outside the window, nothing the stub objects to", function()
		local windows = { { 360, 640 }, { 720, 1280 }, { 1920, 970 }, { 400, 1000 }, { 1280, 720 } }
		for _, language in ipairs({ "en", "ru", "ko" }) do
			for _, w in ipairs(windows) do
				with_map({ window = w, language = language, setup = function(app) G.win(app, 20) end }, function(c)
					c.run(0.5)
					assert_same(c.E.audit(), {}, language .. " " .. w[1] .. "x" .. w[2])
					assert_true(c.map:stats().nodes < 700)
					tap_target(c, "node_21")
					c.run(0.6)
					assert_eq(c.app.ui.popup, "start")
					assert_same(c.E.audit(), {}, language .. " start window")
				end)
			end
		end
	end)

	it("follows a language change and a reset of the save", function()
		with_map({ setup = function(app) G.win(app, 8) end }, function(c)
			assert_true(c.map:has_text("Map", true))
			require("client.i18n").set_language("ru")
			c.E.bus.publish("language_changed", {})
			c.run(0.5)
			assert_true(c.map:has_text("Карта", true))
			assert_same(c.E.audit(), {})
			c.app.reset_save(123)
			c.run(0.5)
			assert_eq(c.app.ui.map.next, 1)
			assert_same(c.E.audit(), {})
		end)
	end)

	-- the web build downloads the pictures of every district but the first one (client/packs.lua)
	it("in the web build draws a plain tile and gate sign until the district's map pictures come, then the pictures", function()
		local calls = {}
		with_map({ setup = function(app)
			G.win(app, 40)
			local assets = require("client.assets")
			require("client.packs").init({
				base = "https://host/game/", clock = function() return 0 end,
				images = assets.index.images, groups = assets.index.packs,
				request = function(url, done) calls[#calls + 1] = { url = url, done = done } end,
			})
		end }, function(c)
			local packs = require("client.packs")
			local assets = require("client.assets")
			local v = c.map.self.m.view
			local tile, gate = "mapbg/bg_square", "mapbg/gate_square"
			assert_true(assets.image(tile).remote ~= nil and assets.image(gate).remote ~= nil)
			local function standins(key)
				local n = 0
				for _, k in pairs(v.standins) do if k == key then n = n + 1 end end -- order-free: a count
				for _, k in pairs(v.gate_standins) do if k == key then n = n + 1 end end
				return n
			end
			assert_true(standins(tile) > 0, "the tiles of the player's district are plain while they download")
			assert_eq(standins(gate), 1, "and its gate is a sign")
			assert_true(c.map:has_text("Street Band Square", true), "the sign has the district's name")
			assert_false(c.map:has_text("Part 2", true), "an ordinary gate carries no Part 2 tag")
			packs.update()
			for _, call in ipairs(calls) do
				for _, key in ipairs({ tile, gate }) do
					local e = assets.image(key)
					if call.url == "https://host/game/" .. e.remote then call.done(200, string.rep("x", e.bytes)) end
				end
			end
			c.step(3)
			assert_eq(standins(tile), 0, "the tiles came: drawn again with the picture")
			assert_eq(standins(gate), 0)
			assert_true(v.ui.images[tile] ~= nil, "the tile picture is decoded and on the GPU")
			assert_same(c.E.audit(), {})
		end)
		require("client.packs")._reset()
	end)

	-- Bit's rarely seen animations (content/animations.json `remote`) are files of packs/ in the web build
	it("in the web build keeps the picture that shows while Bit's downloaded frames are on their way, then plays them", function()
		local calls = {}
		local base = "https://host/game/"
		with_map({ setup = function(app)
			G.win(app, 40)
			local assets = require("client.assets")
			require("client.packs").init({
				base = base, clock = function() return 0 end,
				images = assets.index.images, groups = assets.index.packs,
				request = function(url, done) calls[#calls + 1] = { url = url, done = done } end,
			})
		end }, function(c)
			local packs = require("client.packs")
			local assets = require("client.assets")
			local bit = c.map.self.m.view.bit
			local by_url = {}
			for key, e in pairs(assets.index.images) do
				if e.remote then by_url[base .. e.remote] = e end -- order-free: a lookup table
			end
			assert_true(assets.image("bit/write_1").remote ~= nil and assets.image("bit/idle").remote == nil)
			local before = bit.shown
			bit:set("write")
			assert_eq(bit.mood, "write")
			assert_eq(bit.shown, before, "no write frame is here: Bit keeps the picture that was showing")
			for i = 1, 6 do
				assert_true(packs.state("bit/write_" .. i) ~= nil, "bit/write_" .. i .. " is asked for with its animation")
				assert_eq(packs.priority("bit/write_" .. i), packs.FOCUS, "behind what the screen waits for (NOW)")
			end
			assert_eq(packs.state("bit/surprised_1"), nil, "the other remote animations are not asked for before they play")
			-- asked behind the pictures the screen waits for: the player's district comes first
			packs.update()
			assert_eq(#calls, 2)
			for _, call in ipairs(calls) do
				assert_true(call.url:find("/mapbg/", 1, true) ~= nil, "the tile and the gate go first, not Bit: " .. call.url)
			end
			-- the frames arrive; the animation plays them
			local shown_write = false
			for _ = 1, 120 do
				packs.update()
				for _, call in ipairs(calls) do
					if not call.answered then
						call.answered = true
						local e = by_url[call.url]
						call.done(200, string.rep("x", e.bytes))
					end
				end
				c.step(1)
				if bit.shown and bit.shown:find("^bit/write_") then shown_write = true break end
			end
			assert_true(shown_write, "a write frame is on Bit's node once the frames are here")
			assert_same(c.E.audit(), {})
		end)
		require("client.packs")._reset()
	end)

	-- The gate of the first district of Part 2 wears a gold "Part 2" tag. The tag did not wait for the picture: the plain sign
	-- drawn while the web build downloads it had none, and the tag popped up with the picture.
	it("draws the Part 2 tag on the plain gate sign of district 16 while its picture downloads, and on its board after", function()
		local A = require("tests.client.layout_audit")
		local calls = {}
		with_map({ setup = function(app)
			G.win(app, 300) -- level 301, the first of district 16, is the next one: its gate is in view
			local assets = require("client.assets")
			require("client.packs").init({
				base = "https://host/game/", clock = function() return 0 end,
				images = assets.index.images, groups = assets.index.packs,
				request = function(url, done) calls[#calls + 1] = { url = url, done = done } end,
			})
		end }, function(c)
			local packs = require("client.packs")
			local assets = require("client.assets")
			local v = c.map.self.m.view
			local gate = "mapbg/gate_midnight_cafe"
			assert_true(assets.image(gate).remote ~= nil, "the web build downloads the gate picture of district 16")
			local seg
			for i, sg in ipairs(v.model.segments) do
				if sg.district == "midnight_cafe" then seg = i end
			end
			assert_true(seg ~= nil, "district 16 is on the map")
			assert_eq(v.gate_standins[seg], gate, "its gate is a plain sign while the picture downloads")
			local function tags()
				local n = 0
				for _, t in ipairs(c.map:texts(true)) do
					if t == "Part 2" then n = n + 1 end
				end
				return n
			end
			assert_eq(tags(), 1, "the plain sign wears the tag")
			-- the tag sits just above the plate of the name, inside the window, and covers nothing
			local function rows()
				local tag, name
				for _, row in ipairs(A.texts(c, { scene = c.map.scene })) do
					if row.text == "Part 2" then tag = row end
					if row.text == "Midnight Café" then name = row end
				end
				assert_true(tag ~= nil and name ~= nil, "the tag and the name: " .. table.concat(c.map:texts(true), "|"))
				return tag, name
			end
			local tag, name = rows()
			assert_true(tag.box ~= nil, "the text of the tag lies on the gold plate")
			local plate -- the plain sign: the box next to the name, made by the same holder
			for _, n in ipairs(c.E.alive_nodes(c.map.scene)) do
				if n.kind == "box" and n.parent == name.node.parent and n.size.x == 560 then plate = n end
			end
			assert_true(plate ~= nil, "the plain sign of the gate")
			local x0, y0, x1, y1 = c.E.rect(plate)
			local _, ay = c.E.to_logical(x0, y0)
			local _, by = c.E.to_logical(x1, y1)
			local top = math.max(ay, by)
			assert_true(tag.box[2] >= top + 2, string.format("the tag (bottom %.0f) covers the sign (top %.0f)", tag.box[2], top))
			assert_true(tag.box[2] - top <= 20, string.format("the tag floats %.0f px over the sign", tag.box[2] - top))
			-- the picture comes: the gate is drawn again with its board, and the tag stays (once)
			packs.update()
			for _, call in ipairs(calls) do
				local e = assets.image(gate)
				if call.url == "https://host/game/" .. e.remote then call.done(200, string.rep("x", e.bytes)) end
			end
			c.step(3)
			assert_eq(v.gate_standins[seg], nil, "the picture came")
			assert_eq(tags(), 1, "the tag is on the board of the picture")
			assert_same(c.E.audit(), {})
		end)
		require("client.packs")._reset()
	end)
end)

-- A map of a long game (WP-13): the screen is built from content/map.json, whatever the number of levels.
describe("screens/map/map.gui_script with a long map (synthetic data)", function()
	local synth = require("tests.client.map_synth")
	local json = require("tools.lib.json")

	-- Runs fn with content/map.json replaced by a synthetic map of `n` levels.
	local function with_levels(n, opts, fn)
		local map_model = require("client.map_model")
		local text = json.encode(synth.make(n))
		local setup = opts.setup
		opts.setup = function(app, c)
			map_model.read_file = function() return text end
			if setup then setup(app, c) end
		end
		local reads = 0
		local setup2 = opts.setup
		opts.setup = function(app, c)
			setup2(app, c)
			local plain = map_model.read_file
			map_model.read_file = function(path) reads = reads + 1; return plain(path) end
		end
		local ok, err = pcall(with_map, opts, fn)
		map_model.read_file = nil
		if not ok then error(err, 0) end
		assert_true(reads >= 1, "the screen read the synthetic map")
	end

	for _, n in ipairs({ 120, 300, 1000 }) do
		it("shows a " .. n .. "-level map with the GUI nodes of a 100-level map, scrolling to the end and back", function()
			with_levels(n, { setup = function(app) G.win(app, 50) end }, function(c)
				local peak = c.map:stats().nodes
				-- up to the very end of the map: the last node is in the pools, the "new levels soon" end of the road
				local notches = 0
				while c.app.ui.map.last < n and notches < 900 do
					c.E.input(hash("wheel_up"), { value = 1 })
					c.step(3)
					notches = notches + 1
					peak = math.max(peak, c.map:stats().nodes)
				end
				c.run(2)
				assert_eq(c.app.ui.map.last, n, "the screen scrolled to the last level of the map")
				assert_true(c.map:stats().nodes < 700)
				for _ = 1, 60 do
					c.E.input(hash("wheel_down"), { value = 1 })
					c.step(3)
					peak = math.max(peak, c.map:stats().nodes)
				end
				c.run(4)
				local s = c.map:stats()
				assert_true(s.peak < 700, "peak nodes " .. s.peak)
				assert_true(peak < 700, "peak nodes while scrolling " .. peak)
				assert_same(c.E.audit(), {})
				-- a map opened again starts at the level the player is on, and that node is tappable
				c.map:final()
				c.open()
				assert_true(c.app.ui.map.first <= 51 and c.app.ui.map.last >= 51, "level 51 is in view")
				tap_target(c, "node_51")
				c.run(0.6)
				assert_eq(c.app.ui.popup, "start")
			end)
		end)
	end

	-- the web build downloads the decorations of every district but the first one (client/packs.lua, registry `lazy`)
	it("in the web build leaves a district's decorations out while they download and draws them when they come", function()
		local calls = {}
		local base = "https://host/game/"
		with_levels(120, { setup = function(app)
			G.win(app, 50)
			local assets = require("client.assets")
			require("client.packs").init({
				base = base, clock = function() return 0 end,
				images = assets.index.images, groups = assets.index.packs,
				request = function(url, done) calls[#calls + 1] = { url = url, done = done } end,
			})
		end }, function(c)
			local packs = require("client.packs")
			local assets = require("client.assets")
			local v = c.map.self.m.view
			local by_url = {}
			for key, e in pairs(assets.index.images) do
				if e.remote then by_url[base .. e.remote] = e end -- order-free: a lookup table
			end
			local function waits()
				local n, keys = 0, {}
				for k, key in pairs(v.deco_waits) do -- order-free: a count and a set
					n = n + 1
					keys[k] = key
				end
				return n, keys
			end
			local n, keys = waits()
			assert_true(n > 0, "the decorations of the player's district are not drawn while they download")
			for k, key in pairs(keys) do -- order-free
				local e = assets.image(key)
				assert_true(e.remote ~= nil and e.lazy == true, key .. " is remote and lazy")
				assert_eq(v.decos[k], false, key .. ": no node yet, and not asked for again by the picture loader")
				assert_eq(packs.state(key) ~= nil, true, key .. " is asked for")
				assert_eq(v.ui.images[key], nil, key .. " is not on the GPU")
			end
			-- the first district's decorations are loose files of the archive: drawn at once, nothing to wait for
			local first_seg = v.model.segments[1]
			for j, it in ipairs(first_seg.deco) do
				assert_eq(assets.image(it.image).remote, nil, it.image .. " is in the archive")
			end
			-- the downloads arrive, a few at a time
			local answered = 0
			for _ = 1, 80 do
				packs.update()
				for _, call in ipairs(calls) do
					if not call.answered then
						call.answered = true
						local e = by_url[call.url]
						call.done(200, string.rep("x", e.bytes))
						answered = answered + 1
					end
				end
				if waits() == 0 then break end
				c.step(1)
			end
			c.step(3)
			local left = waits()
			assert_eq(left, 0, "every decoration came and is drawn again")
			for k, key in pairs(keys) do -- order-free
				assert_true(v.decos[k], key .. " has its node now")
				assert_true(v.ui.images[key] ~= nil, key .. " is decoded and on the GPU")
			end
			assert_same(c.E.audit(), {})
		end)
		require("client.packs")._reset()
	end)

	it("asks for the decorations behind the tile and the gate the player waits for", function()
		local calls = {}
		with_levels(120, { setup = function(app)
			G.win(app, 50)
			local assets = require("client.assets")
			require("client.packs").init({
				base = "https://host/game/", clock = function() return 0 end,
				images = assets.index.images, groups = assets.index.packs,
				request = function(url, done) calls[#calls + 1] = { url = url, done = done } end,
			})
		end }, function(c)
			local packs = require("client.packs")
			local assets = require("client.assets")
			local v = c.map.self.m.view
			local seg = v.model:segment_at(v.model:node(51).y)
			local sg = v.model.segments[seg]
			assert_true(next(v.deco_waits) ~= nil, "decorations are waiting")
			packs.update() -- the downloads start: two at a time, the lowest priority number first
			assert_eq(#calls, 2)
			local first = {}
			for _, call in ipairs(calls) do first[call.url] = true end
			assert_true(first["https://host/game/" .. assets.image(sg.bg).remote], "the tile of the player's district goes first")
			assert_true(first["https://host/game/" .. assets.image(sg.gate).remote], "then its gate")
			for _, key in pairs(v.deco_waits) do -- order-free
				assert_true(first["https://host/game/" .. assets.image(key).remote] == nil, key .. " waits for them")
			end
			assert_true(c.map:stats().nodes > 0, "the map draws its nodes meanwhile")
			assert_same(c.E.audit(), {})
		end)
		require("client.packs")._reset()
	end)
end)
