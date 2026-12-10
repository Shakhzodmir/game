-- The meta windows (gui/*.lua, hosted by client/popups.lua inside the town) executed on the strict
-- Defold GUI stub: what each one shows, what its buttons do, in both languages and in the window
-- sizes the game meets.

local G = require("tests.client.meta_gui_helper")
local A = require("tests.client.layout_audit")
local iap = require("client.services.iap")
local ads = require("client.services.ads")
local analytics = require("client.services.analytics")
local flow = require("client.flow")
local platform = require("client.platform")

-- Runs fn as the web build (the shop says "web demo" there; the Android app says purchases come with an update).
local function as_web(fn)
	local restore = platform.stub({ is_html5 = function() return true end })
	local ok, err = pcall(fn)
	restore()
	if not ok then error(err, 0) end
end

-- (hash() exists only while the stub is installed)
local function TOUCH() return hash("touch") end

local function wait_for(c, pred, seconds, what)
	for _ = 1, math.ceil((seconds or 5) * 60) do
		if pred() then return end
		c.step(1)
	end
	assert_true(pred(), "timed out waiting for " .. tostring(what))
end

-- Opens a window and lets it come in (0.32 s of scale-in).
local function open(c, name, params)
	c.app.open_popup(name, params)
	c.run(0.6)
	assert_eq(c.app.ui.popup, name)
end

local function wtap(c, name)
	local t = c.app.ui.popup_targets and c.app.ui.popup_targets[name]
	assert_true(t ~= nil, "no target '" .. name .. "' in " .. tostring(c.app.ui.popup))
	c.tap(t.x, t.y)
	c.step(2)
end

local function toast(c)
	c.run(0.7)
	return c.app.overlay.toast
end

local function close(c)
	c.app.close_popup()
	c.run(0.5)
end

local function has(c, text) return c.town:has_text(text, true) end

local function texts(c) return G.dump(c.town) end

-- the sizes of the logical screen the windows must work in
local WINDOWS = { { 720, 1280 }, { 1280, 720 }, { 390, 844 }, { 768, 1024 } }

describe("meta windows: layout in both languages and every window size", function()
	local cases = {
		{ "start", nil }, { "lives", nil }, { "shop", { tab = "boosters" } }, { "shop", { tab = "coins" } },
		{ "settings", nil }, { "jukebox", nil }, { "chest", { kind = "level", level_id = 10,
			chest = { coins = 60, boosters = { "stick", "riff" }, infinite_minutes = 15 } } },
		{ "gift", { id = "riff" } }, { "concert", { district = "cafe" } },
		{ "confirm", { title = { key = "settings.reset_title" }, text = { key = "settings.reset_text" } } },
	}

	it("builds every window without engine errors, missing glyphs or unreadable texts", function()
		for _, lang in ipairs({ "en", "ru" }) do
			for _, case in ipairs(cases) do
				G.with_town({ language = lang, setup = function(app) G.win(app, 13) end }, function(c)
					open(c, case[1], case[2])
					local label = case[1] .. (case[2] and case[2].tab and ("/" .. case[2].tab) or "") .. " " .. lang
					assert_same(c.E.audit(), {}, label)
					for _, s in ipairs(c.town:smallest_texts(3)) do
						-- 15 logical px is the floor of readable text on a phone (the badges are the smallest)
						assert_true(s.px >= 15, label .. ": '" .. s.text .. "' is only " .. string.format("%.1f", s.px) .. " px")
					end
					close(c)
				end)
			end
		end
	end)

	it("keeps every node of every window inside its panel and the screen, in the worst case", function()
		local views = require("client.views")
		local real = views.shop_boosters
		local bad = {}
		local SIZES = { { 720, 1280 }, { 1920, 970 }, { 1280, 720 }, { 390, 844 }, { 360, 640 } }
		-- the shop with 8 .. 12 packs (the catalogue grows), all of them open (a save at level 31: the shelf shows every open
		-- pack, so this is the tallest shop there can be), and the shelf of a new player and of level 9 and 14 (a closed
		-- pack and the line "N more will unlock later": the lives card drops below it or stays beside the lock)
		local function with_packs(n)
			views.shop_boosters = function(meta)
				local list = real(meta)
				local k = 1
				while #list < n do
					local src = list[k]
					local copy = {}
					for key, v in pairs(src) do copy[key] = v end -- order-free: a copy
					list[#list + 1] = copy
					k = k + 1
				end
				return list
			end
		end
		local ok, err = pcall(function()
			for _, lang in ipairs({ "en", "ru" }) do
				for _, w in ipairs(SIZES) do
					for _, case in ipairs({ { "shop", { tab = "boosters" }, 8, 30 }, { "shop", { tab = "boosters" }, 9, 30 },
						{ "shop", { tab = "boosters" }, 12, 30 }, { "shop", { tab = "boosters" }, nil, 0 },
						{ "shop", { tab = "boosters" }, nil, 8 }, { "shop", { tab = "boosters" }, nil, 13 },
						{ "shop", { tab = "coins" }, 8 },
						{ "start", nil }, { "lives", nil }, { "settings", nil }, { "jukebox", nil }, { "concert", { district = "cafe" } },
						{ "chest", { kind = "level", level_id = 10, chest = { coins = 60, boosters = { "stick", "riff", "crossfader" }, infinite_minutes = 15 } } },
						{ "gift", { id = "riff" } },
						{ "confirm", { title = { key = "settings.reset_title" }, text = { key = "settings.reset_text" } } } }) do
						if case[3] then with_packs(case[3]) else views.shop_boosters = real end
						G.with_town({ language = lang, window = w, setup = function(app) G.win(app, case[4] or 13) end }, function(c)
							open(c, case[1], case[2])
							local label = case[1] .. (case[2] and case[2].tab and ("/" .. case[2].tab) or "") .. (case[3] and (" x" .. case[3]) or "")
								.. (case[4] and (" @" .. case[4]) or "") .. " " .. lang .. " " .. w[1] .. "x" .. w[2]
							for _, m in ipairs((G.overflows(c))) do bad[#bad + 1] = label .. ": " .. m end
						end)
					end
				end
			end
		end)
		views.shop_boosters = real
		if not ok then error(err, 0) end
		assert_eq(#bad == 0 and "" or ("\n" .. table.concat(bad, "\n")), "", "nodes out of the panel or the screen")
	end)

	it("builds every window in every window size and with a notch", function()
		for _, w in ipairs(WINDOWS) do
			for _, case in ipairs({ { "start", nil }, { "shop", { tab = "coins" } }, { "settings", nil }, { "jukebox", nil } }) do
				G.with_town({ window = w, safe = { left = 0, top = 48, right = 0, bottom = 30 } }, function(c)
					open(c, case[1], case[2])
					assert_same(c.E.audit(), {}, case[1] .. " " .. w[1] .. "x" .. w[2])
					-- the close button works wherever the window puts the screen
					wtap(c, "close")
					c.run(0.5)
					assert_eq(c.app.ui.popup, nil, case[1] .. " " .. w[1] .. "x" .. w[2])
				end)
			end
		end
	end)

	it("keeps buttons big enough to hit", function()
		local ui = require("client.ui")
		local seen = {}
		local real = ui.scene
		-- watch the scene the town makes: its buttons are the touch targets
		ui.scene = function(opts)
			local s = real(opts)
			seen[#seen + 1] = s
			return s
		end
		local ok, err = pcall(function()
			for _, case in ipairs(cases) do
				G.with_town({ setup = function(app) G.win(app, 13) end }, function(c)
					open(c, case[1], case[2])
					local small = {}
					for _, s in ipairs(seen) do
						for _, b in ipairs(s.buttons or {}) do
							if b.enabled and b.spec.w and b.spec.h and (b.spec.w < 64 or b.spec.h < 64) then
								small[#small + 1] = string.format("%s %dx%d", tostring(b.spec.text or b.spec.icon or "?"), b.spec.w, b.spec.h)
							end
						end
					end
					assert_same(small, {}, case[1] .. ": buttons under 64 px")
					seen = {}
				end)
			end
		end)
		ui.scene = real
		if not ok then error(err, 0) end
	end)
end)

describe("meta windows: start", function()
	it("shows goals, the three pre-level boosters with locks, the streak and the play button", function()
		G.with_town({}, function(c)
			open(c, "start")
			assert_true(has(c, "Goals"), texts(c))
			assert_true(has(c, "Boosters"))
			for _, name in ipairs({ "Riff", "Subwoofer", "Disco ball" }) do assert_true(has(c, name), name) end
			assert_true(has(c, "Level 12")) -- the lock of the riff
			assert_true(has(c, "The hit streak starts at level 12"))
			assert_true(has(c, "A loss costs nothing here"))
			assert_true(has(c, "Play"))
			-- a locked booster says when it opens
			wtap(c, "booster_riff")
			assert_eq(toast(c), "Unlocks at level 12")
		end)
	end)

	it("shows the dance-floor goal as the unlit tile with its tile count, like the level HUD does", function()
		G.with_town({ setup = function(app) G.win(app, 14) end }, function(c)
			open(c, "start") -- level 15: the first dance floor, 35 tiles
			assert_true(has(c, "Goals"))
			local icon, lit = 0, 0
			for _, node in ipairs(c.E.alive_nodes(c.town.scene)) do
				if node.anim == "ui_icons_goal_floor" then icon = icon + 1 end
				if node.anim == "blockers_floor_lit" then lit = lit + 1 end
			end
			assert_eq(icon, 1, "the goal icon of the unlit tile")
			assert_eq(lit, 0, "not the lit tile: it is what the goal turns into")
			assert_true(has(c, "35"), "the number of tiles")
		end)
	end)

	it("takes the picked boosters along and pays them at the start", function()
		G.with_town({ setup = function(app)
			G.win(app, 11) -- level 12 is next: the Riff is open (3 as a gift), no hit streak yet
			app.meta:grant({ boosters = { riff = 2 } }, "test", app.now())
			app.commit("test")
		end }, function(c)
			open(c, "start")
			-- nothing picked: no "Tap a booster to take it along" line, the slots say it themselves (producer, 08.12.2026)
			assert_false(has(c, "Tap a booster to take it along"), texts(c))
			assert_false(has(c, "Taking Riff along!"))
			local before = c.app.meta:booster_count("riff")
			wtap(c, "booster_riff") -- the first tap picks it
			assert_true(has(c, "Taking Riff along!"), texts(c))
			wtap(c, "booster_riff") -- the second takes it back
			assert_false(has(c, "Taking Riff along!"))
			assert_false(has(c, "Tap a booster to take it along"))
			wtap(c, "booster_riff")
			wtap(c, "play")
			local posts = c.E.posted("show_screen", "main:/app")
			assert_eq(#posts, 1)
			local params = c.app.claim(posts[1].message.ticket)
			assert_same(params.run.paid_boosters, { "riff" })
			assert_eq(c.app.meta:booster_count("riff"), before - 1)
		end)
	end)

	it("tells the level screen where the player comes from: the town, or the level screen that hosts the window", function()
		for _, case in ipairs({ { "town", "town" }, { "level", "level" } }) do
			G.with_town({}, function(c)
				c.app.set_screen(case[1], {}) -- the window is hosted by this screen (after a win: "Next level")
				open(c, "start")
				wtap(c, "play")
				local posts = c.E.posted("show_screen", "main:/app")
				assert_eq(#posts, 1)
				assert_eq(c.app.claim(posts[1].message.ticket).from, case[2])
			end)
		end
	end)

	it("marks the streak boosters free and lets them be tapped without choosing", function()
		G.with_town({ setup = function(app) G.win(app, 13) end }, function(c)
			assert_eq(c.app.meta:streak().count, 2)
			open(c, "start")
			assert_true(has(c, "FREE"), texts(c))
			assert_true(has(c, "Free from your hit streak!"))
			wtap(c, "booster_riff")
			assert_eq(toast(c), "Free from your hit streak!")
		end)
	end)

	it("opens the lives window on Play when no life is left and shows why", function()
		G.with_town({ setup = function(app, c)
			G.win(app, 20)
			c.E.clock = c.E.clock + 3 * 3600
			for _ = 1, 5 do assert(flow.debug_lose()) end
			app.commit("test")
		end }, function(c)
			assert_eq(c.app.meta:lives(c.E.clock).count, 0)
			open(c, "start")
			local i18n = require("client.i18n")
			local function next_in() return "Next life in " .. i18n.duration(c.app.meta:lives(c.E.clock).next_in_seconds) end
			assert_true(has(c, "You need a life to play"), texts(c))
			assert_true(has(c, "Next life in 20:00"), texts(c)) -- as built: nothing ticked yet
			c.E.clock = c.E.clock + 30
			c.app.tick(c.E.clock)
			c.step(3)
			assert_true(has(c, next_in()), texts(c))
			assert_false(has(c, "Next life in 20:00"))
			wtap(c, "play")
			c.run(0.6)
			assert_eq(c.app.ui.popup, "lives")
			assert_eq(#c.E.posted("show_screen", "main:/app"), 0)
			assert_eq(c.app.ui.popups[1], "start")
			-- a refill brings the start window back
			wtap(c, "refill")
			c.run(2)
			assert_eq(c.app.ui.popup, "start")
			assert_true(c.app.meta:can_start(c.app.meta:level_to_play(), c.E.clock))
		end)
	end)
end)

describe("meta windows: lives", function()
	it("shows full lives with the rule, and no refill", function()
		G.with_town({}, function(c)
			open(c, "lives")
			assert_true(has(c, "All lives are here!"), texts(c))
			assert_true(has(c, "A new life every 20 minutes"))
			assert_true(has(c, "Levels 1–20 don't cost lives"))
			assert_false(c.app.ui.popup_targets.refill ~= nil)
		end)
	end)

	it("with full lives has no 5/5 pill: the rule of the free levels stands under the hearts, above the status and the 20 minutes", function()
		G.with_town({}, function(c)
			open(c, "lives")
			assert_false(has(c, "5/5"), "the pill repeats what the hearts and the green line say: " .. texts(c))
			local rule = c.town:find("Levels 1–20 don't cost lives")
			local status = c.town:find("All lives are here!")
			local minutes = c.town:find("A new life every 20 minutes")
			assert_true(rule and status and minutes, texts(c))
			local _, ry = c.E.centre(rule)
			local _, sy = c.E.centre(status)
			local _, my = c.E.centre(minutes)
			assert_true(ry > sy and sy > my, string.format("top to bottom: the rule %.0f, the status %.0f, the 20 minutes %.0f", ry, sy, my))
			-- the rule is the first thing under the five hearts of the window, and its plate does not touch them
			local e = c.town.self.t.popups.stack[#c.town.self.t.popups.stack]
			assert_eq(#e.hearts, 5)
			local _, hy = c.E.centre(e.hearts[5])
			assert_true(hy - ry >= 88 / 2 + 74 / 2, string.format("hearts at %.0f, the rule plate (74 px) at %.0f", hy, ry))
			assert_true(hy - ry < 120, "the rule sits right under the hearts, not far down the window")
			-- Bit stands at the bottom and covers no text
			local bx, by = c.E.centre(e.bit.node)
			assert_true(by < my - 60, "Bit is below the 20 minutes line")
			for _, r in ipairs(A.texts(c, { window = true })) do
				local ox = math.min(r.rect[3], bx + 60) - math.max(r.rect[1], bx - 60)
				local oy = math.min(r.rect[4], by + 60) - math.max(r.rect[2], by - 60)
				assert_false(ox > 0 and oy > 0, "Bit covers '" .. r.text .. "'")
			end
			assert_same(A.check(c, { window = true }), {})
		end)
	end)

	it("keeps the pill and the rule at the bottom while the lives are not full", function()
		G.with_town({ setup = function(app, c)
			G.win(app, 20)
			c.E.clock = c.E.clock + 3 * 3600
			assert(flow.debug_lose())
			app.commit("test")
		end }, function(c)
			open(c, "lives")
			assert_true(has(c, "4/5"), texts(c))
			local rule = c.town:find("Levels 1–20 don't cost lives")
			assert_true(rule ~= nil, texts(c))
			local _, ry = c.E.centre(rule)
			local pill = c.town:find("4/5")
			local _, py = c.E.centre(pill)
			assert_true(py > 640 and ry < 640 - 250, string.format("the pill (%.0f) is under the hearts, the rule (%.0f) keeps the bottom", py, ry))
		end)
	end)

	it("counts down to the next life, refills for coins and says when coins are short", function()
		local flow_ = flow
		G.with_town({ setup = function(app, c)
			G.win(app, 20)
			c.E.clock = c.E.clock + 3 * 3600
			assert(flow_.debug_lose())
			app.commit("test")
		end }, function(c)
			local i18n = require("client.i18n")
			local function next_in() return "Next life in " .. i18n.duration(c.app.meta:lives(c.E.clock).next_in_seconds) end
			open(c, "lives")
			assert_true(has(c, "Next life in 20:00"), texts(c))
			assert_true(has(c, "Refill for 600"))
			c.E.clock = c.E.clock + 61
			c.app.tick(c.E.clock)
			c.step(3)
			assert_true(has(c, next_in()), texts(c))
			assert_false(has(c, "Next life in 20:00"))
			local coins = c.app.meta:coins()
			wtap(c, "refill")
			c.run(2)
			assert_eq(c.app.meta:lives(c.E.clock).count, 5)
			assert_eq(c.app.meta:coins(), coins - 600)
			assert_eq(c.app.overlay.toast, "Lives refilled!")
		end)
		-- without the coins the button says so and offers the shop
		G.with_town({ setup = function(app, c)
			G.win(app, 20)
			c.E.clock = c.E.clock + 3 * 3600
			assert(flow_.debug_lose())
			app.meta:_change("test_spend", { { "coins", -(app.meta:coins() - 100) } })
			app.commit("test")
		end }, function(c)
			open(c, "lives")
			wtap(c, "refill")
			assert_eq(toast(c), "Not enough coins")
			assert_eq(c.app.meta:lives(c.E.clock).count, 4)
			wtap(c, "get_coins")
			c.run(0.6)
			assert_eq(c.app.ui.popup, "shop")
		end)
	end)

	it("shows unlimited lives with the time left", function()
		G.with_town({ setup = function(app)
			app.meta:grant({ infinite_minutes = 30 }, "test", app.now())
			app.commit("test")
		end }, function(c)
			open(c, "lives")
			assert_true(has(c, "Unlimited lives: 30:00"), texts(c))
			assert_true(has(c, "Unlimited lives are on: play as much as you like!"))
		end)
	end)
end)

describe("meta windows: shop", function()
	it("sells booster packs for coins and says what is locked", function()
		G.with_town({ setup = function(app) G.win(app, 13) end }, function(c)
			open(c, "shop", { tab = "boosters" })
			assert_true(has(c, "Drumstick"), texts(c))
			assert_true(has(c, "You have: 3")) -- the unlock gift of the drumstick
			assert_true(has(c, "Refill lives"))
			local coins, owned = c.app.meta:coins(), c.app.meta:booster_count("stick")
			wtap(c, "pack_stick")
			assert_eq(c.app.meta:booster_count("stick"), owned + 3)
			assert_eq(c.app.meta:coins(), coins - 450)
			-- level 14: three packs are open; of the five closed ones only the nearest, the Subwoofer (level 16), is on the
			-- shelf, with its lock and no buy button, and a line says that four more come later
			assert_true(has(c, "Unlocks at level 16"), texts(c))
			assert_eq(c.app.ui.popup_targets.pack_sub, nil)
			assert_true(has(c, "4 more will unlock later"), texts(c))
			-- the Disco ball (level 22) is not drawn at all
			assert_false(has(c, "Unlocks at level 22"))
			assert_false(has(c, "Disco ball"))
			assert_eq(c.app.ui.popup_targets.pack_disco, nil)
			assert_same(c.E.audit(), {})
		end)
	end)

	it("shows a new player the nearest closed pack and how many more come later, in every language", function()
		local i18n = require("client.i18n")
		local cases = {
			{ "en", "Unlocks at level 8", "7 more will unlock later", "Refill lives" },
			{ "ru", "Откроется на уровне 8", "Ещё 7 откроются позже", "Пополнить жизни" },
			{ "ko", "8레벨에서 열려요", "나중에 7개 더 열려요", "하트 채우기" },
		}
		for _, case in ipairs(cases) do
			G.with_town({ language = case[1] }, function(c)
				open(c, "shop", { tab = "boosters" })
				local label = case[1] .. ": " .. texts(c)
				assert_true(has(c, case[2]), label)
				assert_true(has(c, case[3]), label)
				assert_true(has(c, case[4]), label)
				assert_true(has(c, i18n.t("booster.stick")), label)
				-- ONE lock plate: the other seven closed packs are not drawn
				local plates = 0
				for _, lvl in ipairs({ 8, 12, 14, 16, 18, 21, 22, 25 }) do
					if has(c, i18n.t("start.locked", { n = lvl })) then plates = plates + 1 end
				end
				assert_eq(plates, 1, label)
				for _, id in ipairs({ "riff", "row_light", "col_light", "swap", "sub", "disco", "remix" }) do
					assert_false(has(c, i18n.t("booster." .. id)), id .. " is on the shelf of a new player")
				end
				-- the closed pack has no buy button; the lives card is there (full lives: a green badge, not a button)
				assert_eq(c.app.ui.popup_targets.pack_stick, nil)
				assert_eq(c.app.ui.popup_targets.refill, nil)
				assert_same(c.E.audit(), {}, case[1]) -- every glyph of the new line is in the fonts
			end)
		end
	end)

	it("shows the closed pack that opens next, by level, and a line only when more are left out", function()
		local views = require("client.views")
		local function later_line(c) return texts(c):find("more will unlock later", 1, true) ~= nil end
		-- level 9: the Drumstick (8) is open; the next closed pack is the Riff (12), not the Row spotlight (14), which comes
		-- before it in the catalogue
		G.with_town({ setup = function(app) G.win(app, 8) end }, function(c)
			assert_eq(c.app.meta:level_to_play(), 9)
			open(c, "shop", { tab = "boosters" })
			assert_true(has(c, "Unlocks at level 12"), texts(c))
			assert_true(has(c, "6 more will unlock later"), texts(c))
			assert_false(has(c, "Unlocks at level 14"))
			assert_true(c.app.ui.popup_targets.pack_stick ~= nil)
			assert_eq(c.app.ui.popup_targets.pack_riff, nil)
		end)
		-- level 21: six packs open, the Disco ball (22) is the closed one, only the Remix (25) is left out
		G.with_town({ setup = function(app) G.win(app, 20) end }, function(c)
			open(c, "shop", { tab = "boosters" })
			assert_true(has(c, "Unlocks at level 22"), texts(c))
			assert_true(has(c, "1 more will unlock later"), texts(c))
		end)
		-- level 24: seven open, the Remix (25) is the one closed pack and nothing is left out: no line
		G.with_town({ setup = function(app) G.win(app, 23) end }, function(c)
			open(c, "shop", { tab = "boosters" })
			assert_true(has(c, "Unlocks at level 25"), texts(c))
			assert_false(later_line(c), texts(c))
		end)
		-- level 25: every pack is open and has its buy button; no closed one, no line
		G.with_town({ setup = function(app) G.win(app, 24) end }, function(c)
			open(c, "shop", { tab = "boosters" })
			local list = views.shop_boosters(c.app.meta)
			assert_eq(#list, 8)
			for _, p in ipairs(list) do
				assert_true(p.unlocked, p.id)
				assert_true(c.app.ui.popup_targets["pack_" .. p.id] ~= nil, "no buy button for " .. p.id)
			end
			assert_false(later_line(c), texts(c))
			assert_false(has(c, "Unlocks at level 25"))
		end)
	end)

	it("hugs the shelf: a short panel for a new player, taller as packs open, the full height when all are open", function()
		local heights = {}
		for i, wins in ipairs({ 0, 13, 30 }) do
			G.with_town({ setup = function(app) G.win(app, wins) end }, function(c)
				open(c, "shop", { tab = "boosters" })
				local bad, rect = G.overflows(c)
				assert_same(bad, {}, wins .. " wins")
				heights[i] = rect[4] - rect[2]
			end)
		end
		-- one card row and the line (the old window was never under 900 px); then three rows; then every pack and the lives card
		assert_true(heights[1] < 500, "a new player's shop is " .. heights[1] .. " px")
		assert_true(heights[1] < heights[2] and heights[2] < heights[3], table.concat(heights, " < "))
		assert_true(heights[3] > 1000, "all packs open: " .. heights[3])
	end)

	it("does not charge what the purse cannot pay and leads to the coins tab", function()
		G.with_town({ setup = function(app)
			G.win(app, 13)
			app.meta:_change("test_spend", { { "coins", -(app.meta:coins() - 100) } })
			app.commit("test")
		end }, function(c)
			local owned = c.app.meta:booster_count("stick")
			open(c, "shop", { tab = "boosters" })
			wtap(c, "pack_stick")
			assert_eq(c.app.meta:coins(), 100)
			assert_eq(c.app.meta:booster_count("stick"), owned)
			c.run(1)
			assert_eq(c.app.overlay.toast, "Not enough coins")
			assert_true(has(c, "Starter pack"), texts(c)) -- the shop switched to the coins tab
		end)
	end)

	it("shows the store products honestly as unavailable in the web demo", function()
		as_web(function() G.with_town({}, function(c)
			assert_false(iap.available())
			assert_false(ads.can_show("shop_gift"))
			open(c, "shop", { tab = "coins" })
			assert_true(has(c, "Web demo: store purchases are turned off"), texts(c))
			assert_true(has(c, "$1.99"))
			assert_true(has(c, "Starter pack"))
			assert_false(has(c, "Watch a video"), texts(c)) -- the video gift is not offered
			local coins = c.app.meta:coins()
			wtap(c, "product_coins_small")
			assert_eq(toast(c), "Purchases are not available in the web demo")
			assert_eq(c.app.meta:coins(), coins)
			wtap(c, "gift")
			assert_eq(c.app.meta:coins(), coins)
		end) end)
	end)

	it("says in the app that purchases and videos come with an update, not that it is a web demo", function()
		G.with_town({}, function(c)
			assert_false(platform.is_html5())
			open(c, "shop", { tab = "coins" })
			assert_true(has(c, "Store purchases will arrive in an update"), texts(c))
			assert_false(has(c, "Web demo: store purchases are turned off"))
			local coins = c.app.meta:coins()
			wtap(c, "product_coins_small")
			assert_eq(toast(c), "Purchases will arrive in an update")
			assert_eq(c.app.meta:coins(), coins)
			c.run(3)
			wtap(c, "gift")
			assert_eq(toast(c), "Videos will arrive in an update")
			assert_eq(c.app.meta:coins(), coins)
		end)
	end)

	it("grants a test purchase in a debug build and flies the coins into the purse", function()
		G.with_town({ stores = true }, function(c)
			open(c, "shop", { tab = "coins" })
			assert_true(has(c, "Test purchase (debug build)"))
			local coins = c.app.meta:coins()
			wtap(c, "product_coins_small")
			c.run(2)
			assert_eq(c.app.meta:coins(), coins + 500)
			assert_true(c.app.overlay.toast ~= nil, "a toast says what was bought")
			assert_eq(c.app.ui.disp.coins, coins + 500) -- the counter in the top bar caught up
		end)
	end)

	it("lets the coins of a purchase land when the window is closed while they fly", function()
		G.with_town({ stores = true }, function(c)
			open(c, "shop", { tab = "coins" })
			local coins = c.app.meta:coins()
			wtap(c, "product_coins_small")
			c.run(0.1) -- the coins are in the air
			c.app.close_popup()
			c.run(0.4) -- the window is gone (0.18 s), the coins are still flying
			assert_eq(c.app.ui.popup, nil)
			c.run(2) -- every landing: no node of the closed window is touched
			assert_eq(c.app.meta:coins(), coins + 500)
			assert_eq(c.app.ui.disp.coins, coins + 500)
			assert_same(c.E.audit(), {})
		end)
	end)

	it("logs the video offer once per visit of the shop, not at every rebuild", function()
		G.with_town({ stores = true }, function(c)
			analytics.drain()
			open(c, "shop", { tab = "coins" })
			c.app.set_setting("language", "ru") -- every window rebuilds
			c.run(0.3)
			c.app.set_setting("language", "en")
			c.run(0.3)
			local offers = {}
			for _, ev in ipairs(analytics.drain()) do
				if ev.name == "ad_offer" then offers[#offers + 1] = ev.params end
			end
			assert_same(offers, { { placement = "shop_gift", available = true } })
		end)
		-- the web demo has no video: the offer is still on screen, and says it is not available
		G.with_town({}, function(c)
			analytics.drain()
			open(c, "shop", { tab = "coins" })
			local offers = {}
			for _, ev in ipairs(analytics.drain()) do
				if ev.name == "ad_offer" then offers[#offers + 1] = ev.params end
			end
			assert_same(offers, { { placement = "shop_gift", available = false } })
		end)
	end)

	it("gives the free video gift in a debug build, once a minute", function()
		G.with_town({ stores = true }, function(c)
			open(c, "shop", { tab = "coins" })
			assert_true(has(c, "Watch a video"), texts(c))
			local coins = c.app.meta:coins()
			wtap(c, "gift")
			c.run(2)
			assert_eq(c.app.meta:coins(), coins + 100)
			assert_eq(c.app.overlay.toast, "Gift: +100 coins!")
			c.run(3) -- the toast goes
			-- again at once: the cooldown speaks, the purse stays
			wtap(c, "gift")
			c.run(0.5)
			assert_eq(c.app.meta:coins(), coins + 100)
			assert_true(string.find(c.app.overlay.toast or "", "^Next gift in 0:5%d$") ~= nil, "cooldown toast: " .. tostring(c.app.overlay.toast))
			-- a minute later it pays again
			c.E.clock = c.E.clock + 61
			c.app.tick(c.E.clock)
			wtap(c, "gift")
			c.run(2)
			assert_eq(c.app.meta:coins(), coins + 200)
		end)
	end)

	it("keeps the video gift readable in both languages and on narrow screens (a debug build)", function()
		for _, lang in ipairs({ "en", "ru" }) do
			for _, w in ipairs({ { 720, 1280 }, { 390, 844 }, { 1280, 720 } }) do
				G.with_town({ stores = true, language = lang, window = w }, function(c)
					open(c, "shop", { tab = "coins" })
					local label = "shop/coins " .. lang .. " " .. w[1] .. "x" .. w[2]
					assert_same(c.E.audit(), {}, label)
					for _, t in ipairs(c.town:smallest_texts(3)) do
						assert_true(t.px >= 15, label .. ": '" .. t.text .. "' is only " .. string.format("%.1f", t.px) .. " px")
					end
				end)
			end
		end
	end)

	it("refills the lives for coins", function()
		local flow_ = flow
		G.with_town({ setup = function(app, c)
			G.win(app, 20)
			c.E.clock = c.E.clock + 3 * 3600
			assert(flow_.debug_lose())
			app.commit("test")
		end }, function(c)
			open(c, "shop", { tab = "boosters" })
			assert_true(has(c, "4/5"), texts(c))
			local coins = c.app.meta:coins()
			wtap(c, "refill")
			c.run(1)
			assert_eq(c.app.meta:lives(c.E.clock).count, 5)
			assert_eq(c.app.meta:coins(), coins - 600)
			assert_true(has(c, "Lives are full"), texts(c))
		end)
	end)

	it("switches tabs and keeps the language", function()
		as_web(function() G.with_town({ language = "ru" }, function(c)
			open(c, "shop", { tab = "boosters" })
			assert_true(has(c, "Магазин"))
			wtap(c, "tab_coins")
			c.run(0.4)
			assert_true(has(c, "Стартовый набор"), texts(c))
			assert_true(has(c, "Веб-демо: покупки в магазине отключены"))
			wtap(c, "tab_boosters")
			c.run(0.4)
			assert_true(has(c, "Пополнить жизни"))
		end) end)
	end)
end)

describe("meta windows: settings", function()
	it("offers no sign-in in a build without accounts (the Android app without its provider): the guest note alone", function()
		local restore = platform.stub({ system = function() return "Android" end, is_html5 = function() return false end })
		local ok, err = pcall(function()
			G.with_town({}, function(c)
				assert_false(require("client.services.auth").offered(), "no provider: no accounts")
				open(c, "settings")
				assert_eq(c.app.ui.popup_targets.account, nil, "no sign-in button")
				assert_false(has(c, "Sign in or create account"))
				assert_false(has(c, "Sign in with Google"))
				assert_true(has(c, "Guest: your progress stays on this device only."), texts(c))
				assert_true(c.app.ui.popup_targets.privacy ~= nil, "the privacy row stays")
				assert_same(c.E.audit(), {})
			end)
		end)
		restore()
		if not ok then error(err, 0) end
	end)

	it("offers Google alone in the Android app with its provider: a sign-in button, no ID and password", function()
		local auth = require("client.services.auth")
		local mock = require("client.services.auth_mock").new()
		mock.methods = { google = true }
		local restore = platform.stub({ system = function() return "Android" end, is_html5 = function() return false end })
		local ok, err = pcall(function()
			G.with_town({ setup = function() auth.set_provider(mock) end }, function(c)
				assert_true(auth.offered() and auth.available())
				open(c, "settings")
				assert_true(c.app.ui.popup_targets.account ~= nil, "the sign-in button is there")
				assert_true(has(c, "Sign in with Google"), texts(c))
				assert_false(has(c, "Sign in or create account"))
				assert_true(has(c, "Guest: your progress stays on this device only."), texts(c))
				assert_same(c.E.audit(), {})
			end)
		end)
		auth.set_provider(nil)
		restore()
		if not ok then error(err, 0) end
	end)

	it("sets the volumes with the sliders, heard live and saved on release", function()
		G.with_town({}, function(c)
			open(c, "settings")
			local t = c.app.ui.popup_targets.slider_music
			assert_true(t ~= nil)
			-- press on the knob (value 0.8 of a 270 px track), drag to the middle, release
			local track_x0 = 360 + 96 - 135
			local knob_x = track_x0 + 0.8 * 270
			c.E.input(TOUCH(), c.E.touch_action(knob_x, t.y, true, false))
			c.step(1)
			c.E.input(TOUCH(), c.E.touch_action(track_x0 + 135, t.y, false, false))
			c.step(1)
			local vol = c.E.posted("volumes", "main:/audio#audio")
			c.E.input(TOUCH(), c.E.touch_action(track_x0 + 135, t.y, false, true))
			c.step(3)
			assert_near(c.app.meta:settings().music, 0.5, 1e-9)
			assert_eq(#vol >= 1 or #c.E.posted("volumes", "main:/audio#audio") >= 1, true)
			assert_same(c.E.audit(), {})
		end)
	end)

	it("ends a drag whose release never came (focus lost mid-drag) with the next press, and does not drag on", function()
		G.with_town({}, function(c)
			open(c, "settings")
			local before = c.app.meta:settings().music
			local t = c.app.ui.popup_targets.slider_music
			local track_x0 = 360 + 96 - 135
			-- the finger goes down on the knob and the app loses focus: no release ever comes
			c.E.input(TOUCH(), c.E.touch_action(track_x0 + before * 270, t.y, true, false))
			c.step(2)
			-- the next press is a new gesture: it hits Close, not the slider
			wtap(c, "close")
			c.run(0.6)
			assert_eq(c.app.ui.popup, nil, "the Close button was not eaten by a phantom drag")
			assert_near(c.app.meta:settings().music, before, 1e-9)
		end)
	end)

	it("shows the pause icon at Reduced motion, not the house of the Town tab", function()
		G.with_town({}, function(c)
			local function count(anim)
				local n = 0
				for _, node in ipairs(c.E.alive_nodes(c.town.scene)) do
					if node.anim == anim and c.E.visible(node) then n = n + 1 end
				end
				return n
			end
			local houses, pauses = count("ui_icons_city"), count("ui_icons_pause")
			open(c, "settings")
			assert_eq(count("ui_icons_city"), houses, "the window drew another house")
			assert_eq(count("ui_icons_pause"), pauses + 1, "the Reduced motion row has the pause icon")
		end)
	end)

	it("toggles vibration and reduced motion, and switches the controls", function()
		G.with_town({}, function(c)
			open(c, "settings")
			assert_true(c.app.meta:settings().haptics)
			wtap(c, "haptics")
			assert_false(c.app.meta:settings().haptics)
			wtap(c, "reduced_motion")
			assert_true(c.app.meta:settings().reduced_motion)
			wtap(c, "input_taptap")
			assert_eq(c.app.meta:settings().input_mode, "taptap")
			wtap(c, "input_swipe")
			assert_eq(c.app.meta:settings().input_mode, "swipe")
			wtap(c, "haptics")
			wtap(c, "reduced_motion")
			assert_true(c.app.meta:settings().haptics)
			assert_false(c.app.meta:settings().reduced_motion)
		end)
	end)

	it("switches the language and rebuilds the window", function()
		G.with_town({}, function(c)
			open(c, "settings")
			assert_true(has(c, "Settings"))
			wtap(c, "lang_ru")
			c.run(0.5)
			assert_eq(c.app.meta:settings().language, "ru")
			assert_true(has(c, "Настройки"), texts(c))
			assert_true(has(c, "Музыка"))
			wtap(c, "lang_en")
			c.run(0.5)
			assert_true(has(c, "Music"))
		end)
	end)

	it("resets the progress only after a confirmation, then goes back to the splash", function()
		G.with_town({ setup = function(app) G.win(app, 3) end }, function(c)
			open(c, "settings", { codes = true })
			wtap(c, "reset")
			c.run(0.6)
			assert_eq(c.app.ui.popup, "confirm")
			assert_true(has(c, "Reset progress?"))
			-- no: nothing happens
			wtap(c, "cancel")
			c.run(0.5)
			assert_eq(c.app.meta:level_to_play(), 4)
			assert_eq(c.app.ui.popup, "settings")
			wtap(c, "reset")
			c.run(0.6)
			wtap(c, "confirm")
			c.run(0.5)
			assert_eq(c.app.meta:level_to_play(), 1)
			assert_eq(c.app.meta:coins(), 500)
			local posts = c.E.posted("show_screen", "main:/app")
			assert_eq(#posts, 1)
			assert_eq(posts[1].message.name, "splash")
		end)
	end)
end)

describe("the town: Back on Android", function()
	local function back(c)
		c.E.input(hash("back"), { pressed = true, released = false })
		c.E.input(hash("back"), { pressed = false, released = true })
		c.run(0.6)
	end

	it("asks before the game closes: Stay keeps it, Quit closes it", function()
		local quits = 0
		local restore = platform.stub({ system = function() return "Android" end, quit = function() quits = quits + 1 end })
		local ok, err = pcall(function()
			G.with_town({}, function(c)
				c.run(1)
				back(c)
				assert_eq(c.app.ui.popup, "confirm")
				assert_true(has(c, "Quit the game?"), texts(c))
				assert_true(has(c, "Your progress is saved."))
				wtap(c, "cancel")
				c.run(0.6)
				assert_eq(c.app.ui.popup, nil, "Stay closes the question")
				back(c)
				assert_eq(c.app.ui.popup, "confirm")
				back(c)
				assert_eq(c.app.ui.popup, nil, "Back again closes the question")
				assert_eq(quits, 0)
				back(c)
				wtap(c, "confirm")
				assert_eq(quits, 1, "Quit closes the game")
			end)
		end)
		restore()
		if not ok then error(err, 0) end
	end)

	it("closes the open window first, and asks nothing outside Android", function()
		local quits = 0
		local restore = platform.stub({ system = function() return "Android" end, quit = function() quits = quits + 1 end })
		local ok, err = pcall(function()
			G.with_town({}, function(c)
				c.run(1)
				open(c, "settings")
				back(c)
				assert_eq(c.app.ui.popup, nil, "Back closed the settings, no question yet")
			end)
		end)
		restore()
		if not ok then error(err, 0) end
		G.with_town({}, function(c)
			c.run(1)
			back(c)
			assert_eq(c.app.ui.popup, nil, "the web page and the desktop build never ask")
		end)
		assert_eq(quits, 0)
	end)
end)

describe("meta windows: jukebox", function()
	-- the music requests the window made: {district = id, all?, party?}
	local function music(c)
		local out = {}
		for _, m in ipairs(c.E.posted("music", "main:/audio#audio")) do out[#out + 1] = m.message end
		return out
	end

	local function last_music(c)
		local list = music(c)
		return list[#list]
	end

	-- the analytics events of a name logged since the last call
	local function events(name)
		local out = {}
		for _, ev in ipairs(analytics.drain()) do
			if ev.name == name then out[#out + 1] = ev.params end
		end
		return out
	end

	local function cafe_done(app) G.build_tasks(app, "cafe") end

	-- the row of genre tabs pages (the open tabs first, the dark ones after them): turn to the page that holds the
	-- genre, then tap it
	local function tab_to(c, tab)
		for _ = 1, c.app.ui.jukebox.tab_pages do -- (a full turn: the row wraps round; 10 pages with thirty tabs)
			if c.app.ui.popup_targets["tab_" .. tab] then break end
			wtap(c, "tabs_next")
		end
		wtap(c, "tab_" .. tab)
	end

	it("opens on the genre being built: a tab per district, the theme, the songs, the way home", function()
		G.with_town({ setup = cafe_done }, function(c)
			open(c, "jukebox")
			for _, text in ipairs({ "Jukebox", "Pick a song", "Lo-fi", "Jazz", "Classical", "Jazz Bar", "Layers: 0/7", "Bossa Breeze", "112 BPM",
				"Moonlight Ballad", "Scat Parade", "Boogie Mouse", "Return the town music" }) do
				assert_true(has(c, text), "no '" .. text .. "' in: " .. texts(c))
			end
			assert_eq(c.app.ui.jukebox.tab, "jazz")
			assert_true(c.app.ui.popup_targets.tab_square == nil, "the open tabs come first: the square is dark and on a later page")
			for _, name in ipairs({ "tab_cafe", "tab_jazz", "tab_classical", "tabs_prev", "tabs_next", "back_home", "play_jazz",
				"play_bossa_breeze", "play_scat_parade", "close" }) do
				assert_true(c.app.ui.popup_targets[name] ~= nil, "no target " .. name)
			end
			assert_eq(c.app.meta:song(), nil, "opening the window picks nothing")
			assert_eq(#events("jukebox_play"), 0)
			assert_same(c.E.audit(), {})
		end)
	end)

	it("switches the genre with the tabs; a locked genre is a dark silhouette that says what opens it", function()
		G.with_town({ setup = cafe_done }, function(c)
			open(c, "jukebox")
			wtap(c, "tab_cafe")
			assert_eq(c.app.ui.jukebox.tab, "cafe")
			for _, text in ipairs({ "Lo-fi Café", "Full song", "Rainy Window", "72 BPM", "Pancake Sunday", "Pixel Café", "Sleepy Cat" }) do
				assert_true(has(c, text), "no '" .. text .. "' in: " .. texts(c))
			end
			assert_false(has(c, "Bossa Breeze"), "the songs of the other genre are gone")
			tab_to(c, "square")
			assert_eq(c.app.ui.jukebox.tab, "square")
			assert_true(has(c, "? ? ?"), texts(c))
			assert_true(has(c, "Build Jazz Bar to unlock"), texts(c))
			assert_false(has(c, "Carnival Samba"), "a locked genre does not show its names")
			-- a tap on a silhouette says the same and picks nothing
			wtap(c, "play_carnival_samba")
			assert_eq(toast(c), "Build Jazz Bar to unlock")
			assert_eq(c.app.meta:song(), nil)
			assert_eq(#music(c) > 0 and music(c)[#music(c)].district ~= "carnival_samba" and 1 or 0, 1)
		end)
	end)

	it("plays a song at once, keeps it when the window closes and shows it when the window comes back", function()
		G.with_town({ setup = cafe_done }, function(c)
			open(c, "jukebox")
			events("jukebox_play")
			wtap(c, "play_bossa_breeze")
			c.step(3)
			assert_same(last_music(c), { district = "bossa_breeze" }, "a song is one mix, no layers")
			assert_eq(c.app.meta:song(), "bossa_breeze")
			assert_true(has(c, "Now playing: Bossa Breeze"), texts(c))
			assert_same(events("jukebox_play"), { { district = "jazz", song = "bossa_breeze" } })
			assert_false(c.app.meta:dirty(), "the pick is saved through app.commit")
			-- the window closes: the pick stays and nothing else is asked of the music
			local before = #music(c)
			close(c)
			assert_eq(#music(c), before, "closing the window must not bring the district track back")
			assert_eq(c.app.meta:song(), "bossa_breeze")
			-- it comes back open on the genre of the pick, even when another genre is on display
			c.app.ui.district = "cafe"
			open(c, "jukebox")
			assert_eq(c.app.ui.jukebox.tab, "jazz")
			assert_true(has(c, "Now playing: Bossa Breeze"), texts(c))
			assert_eq(#music(c), before)
		end)
	end)

	it("changes the pick with another row and logs one event per pick", function()
		G.with_town({ setup = cafe_done }, function(c)
			open(c, "jukebox")
			events("jukebox_play")
			wtap(c, "play_scat_parade")
			wtap(c, "play_boogie_mouse")
			assert_eq(c.app.meta:song(), "boogie_mouse")
			assert_same(last_music(c), { district = "boogie_mouse" })
			assert_true(has(c, "Now playing: Boogie Mouse"))
			assert_false(has(c, "Now playing: Scat Parade"))
			assert_same(events("jukebox_play"), { { district = "jazz", song = "scat_parade" }, { district = "jazz", song = "boogie_mouse" } })
		end)
	end)

	it("hands the music back to the town with a tap on the playing row or on the way-home button", function()
		G.with_town({ setup = cafe_done }, function(c)
			open(c, "jukebox")
			wtap(c, "play_bossa_breeze")
			-- the playing row again
			wtap(c, "play_bossa_breeze")
			assert_eq(c.app.meta:song(), nil)
			assert_same(last_music(c), { district = "jazz" }, "the track of the district on display is back")
			assert_true(has(c, "Pick a song"))
			assert_false(c.app.meta:dirty())
			-- the button
			wtap(c, "play_moonlight_ballad")
			assert_eq(c.app.meta:song(), "moonlight_ballad")
			wtap(c, "back_home")
			assert_eq(c.app.meta:song(), nil)
			assert_same(last_music(c), { district = "jazz" })
			assert_eq(#events("jukebox_play") > 0 and 1 or 0, 1, "the picks were logged")
			-- the button is there without a pick, looks disabled and only says so
			local n = #music(c)
			wtap(c, "back_home")
			assert_eq(toast(c), "The town music is playing")
			assert_eq(#music(c), n)
		end)
	end)

	it("plays the theme of a finished district in full, a district being built with the layers built so far", function()
		G.with_town({ setup = cafe_done }, function(c)
			open(c, "jukebox")
			wtap(c, "tab_cafe")
			wtap(c, "play_cafe")
			assert_same(last_music(c), { district = "cafe", all = true })
			assert_eq(c.app.meta:song(), "cafe")
			assert_true(has(c, "Now playing: Lo-fi Café"))
			-- the theme of the district being built has no layer yet
			wtap(c, "tab_jazz")
			wtap(c, "play_jazz")
			assert_eq(toast(c), "Build a task to hear it")
			assert_eq(c.app.meta:song(), "cafe")
		end)
		G.with_town({ setup = function(app) G.give_stars(app, 4); assert(app.meta:complete_task("cafe", "turntable")); assert(app.meta:complete_task("cafe", "lamps")); app.commit("t") end }, function(c)
			open(c, "jukebox")
			assert_true(has(c, "Layers: 2/6"), texts(c))
			wtap(c, "play_cafe")
			assert_same(last_music(c), { district = "cafe" })
			assert_eq(c.app.meta:song(), "cafe")
			close(c)
			assert_same(last_music(c), { district = "cafe" })
		end)
	end)

	it("keeps the tab, the page and the pick when the language changes", function()
		G.with_town({ setup = cafe_done }, function(c)
			open(c, "jukebox")
			wtap(c, "tab_cafe")
			wtap(c, "play_pixel_cafe")
			c.app.set_setting("language", "ru")
			c.run(0.5)
			assert_eq(c.app.ui.popup, "jukebox")
			assert_eq(c.app.ui.jukebox.tab, "cafe")
			assert_eq(c.app.meta:song(), "pixel_cafe")
			for _, text in ipairs({ "Музыкальный автомат", "Лоу-фай", "Сейчас играет: Пиксельное кафе", "Блинчики в воскресенье", "98 уд/мин",
				"Вернуть музыку города" }) do
				assert_true(has(c, text), "no '" .. text .. "' in: " .. texts(c))
			end
			assert_same(c.E.audit(), {})
		end)
	end)

	it("fits every genre, picked or not, in both languages and every window size", function()
		for _, lang in ipairs({ "en", "ru" }) do
			for _, w in ipairs(WINDOWS) do
				G.with_town({ language = lang, window = w, safe = { left = 0, top = 48, right = 0, bottom = 30 },
					setup = function(app) G.win(app, 13); G.build_tasks(app, "cafe"); G.build_tasks(app, "jazz") end }, function(c)
					open(c, "jukebox")
					local label = lang .. " " .. w[1] .. "x" .. w[2]
					for _, tab in ipairs({ "cafe", "jazz", "square", "stadium", "garage" }) do
						tab_to(c, tab)
						assert_same(c.E.audit(), {}, label .. " " .. tab)
						for _, s in ipairs(c.town:smallest_texts(3)) do
							assert_true(s.px >= 15, label .. " " .. tab .. ": '" .. s.text .. "' is only " .. string.format("%.1f", s.px) .. " px")
						end
					end
					-- the longest name of a district (Russian) on the strip, picked
					tab_to(c, "square")
					wtap(c, "play_square")
					assert_same(c.E.audit(), {}, label .. " picked")
					for _, s in ipairs(c.town:smallest_texts(3)) do
						assert_true(s.px >= 15, label .. " picked: '" .. s.text .. "' is only " .. string.format("%.1f", s.px) .. " px")
					end
				end)
			end
		end
	end)

	-- The genre name of a district is the label of its tab: one line, 130 px wide, shrunk to fit. A long name is drawn so
	-- small that it cannot be read: "K-pop: баллада и данс" (district 19) was drawn at 10 px of 23. The genres of districts
	-- 16-18 are drawn at 13.8 px and more; no Part 2 genre may go below 13 px. Every district is built here, so that the tab of
	-- the last district is open and every Part 2 tab is measured, not only the first four.
	it("draws the genre names of the Part 2 districts on their tabs at 13 px at least", function()
		local i18n = require("client.i18n")
		for _, lang in ipairs({ "en", "ru", "ko" }) do
			G.with_town({ language = lang, setup = function(app)
				for _, d in ipairs(app.meta:districts()) do G.build_tasks(app, d.id) end
			end }, function(c)
				open(c, "jukebox")
				local checked, small, part2 = {}, {}, {}
				for _, d in ipairs(c.app.district_list) do
					local data = c.app.district_by_id[d.id]
					if data.part == 2 then part2[#part2 + 1] = d.id end
					if data.part == 2 and c.app.meta:district(d.id).available then
						tab_to(c, d.id)
						local label = i18n.name(data.genre)
						local node = c.town:find(label)
						assert_true(node ~= nil, lang .. ": no tab label '" .. label .. "' for " .. d.id .. " in: " .. texts(c))
						local px = c.E.text_px(node)
						if px < 13 then small[#small + 1] = string.format("%s '%s' is drawn at %.1f px", d.id, label, px) end
						checked[#checked + 1] = d.id
					end
				end
				assert_eq(table.concat(small, "; "), "", lang .. ": genre names drawn too small")
				assert_true(#part2 >= 7, lang .. ": the content has the Part 2 districts 16-22 at least")
				assert_same(checked, part2, lang .. ": every Part 2 tab is measured")
			end)
		end
	end)

	-- The song rows of the Part 2 tabs (the theme row and the songs): in every language no text of the window may be drawn
	-- below 15 px, a glyph of a name must be in the font, and nothing sticks out. The labels of the tabs themselves are measured
	-- by the test above (they are drawn smaller than 15 px on purpose: the row is only 130 px a tab), so they are left out here.
	it("draws the songs of the Part 2 tabs at 15 px at least, in every language and window shape", function()
		local i18n = require("client.i18n")
		for _, lang in ipairs({ "en", "ru", "ko" }) do
			for _, w in ipairs({ { 720, 1280 }, { 1280, 720 } }) do
				G.with_town({ language = lang, window = w, safe = { left = 0, top = 48, right = 0, bottom = 30 }, setup = function(app)
					for _, d in ipairs(app.meta:districts()) do G.build_tasks(app, d.id) end
				end }, function(c)
					open(c, "jukebox")
					local label = lang .. " " .. w[1] .. "x" .. w[2]
					local tab_labels, checked = {}, 0
					for _, d in ipairs(c.app.district_list) do tab_labels[i18n.name(c.app.district_by_id[d.id].genre)] = true end
					for _, d in ipairs(c.app.district_list) do
						local data = c.app.district_by_id[d.id]
						if data.part == 2 then
							tab_to(c, d.id)
							assert_eq(c.app.ui.jukebox.tab, d.id)
							assert_same(c.E.audit(), {}, label .. " " .. d.id)
							-- the rows are there (the theme row carries the name of the district, which the ribbon of the town
							-- shows too, so only the songs prove it; the 15 px check below sees every text of the scene)
							for _, song in ipairs(data.songs) do
								assert_true(c.town:find(i18n.name(song.name)) ~= nil, label .. " " .. d.id .. ": no row '" .. i18n.name(song.name) .. "'")
							end
							local small = {}
							for _, s in ipairs(c.town:smallest_texts(80)) do
								if s.px < 15 and not tab_labels[s.text] then small[#small + 1] = string.format("'%s' %.1f px", s.text, s.px) end
							end
							assert_eq(table.concat(small, "; "), "", label .. " " .. d.id .. ": texts below 15 px")
							checked = checked + 1
						end
					end
					assert_true(checked >= 7, label .. ": only " .. checked .. " Part 2 tabs were looked at")
				end)
			end
		end
	end)

	it("stays small: its nodes, and taps of at least 80 px", function()
		local ui = require("client.ui")
		local seen = {}
		local real = ui.scene
		ui.scene = function(opts)
			local s = real(opts)
			seen[#seen + 1] = s
			return s
		end
		local ok, err = pcall(function()
			G.with_town({ setup = cafe_done }, function(c)
				local before = c.town:stats().nodes
				open(c, "jukebox")
				wtap(c, "play_boogie_mouse")
				local nodes = c.town:stats().nodes
				assert_true(nodes - before <= 260, "the window uses " .. (nodes - before) .. " nodes")
				assert_true(nodes < 1200, "the town scene has " .. nodes .. " nodes (the gui allows 2048)")
				local small = {}
				for _, s in ipairs(seen) do
					for _, b in ipairs(s.buttons or {}) do
						if b.enabled and b.spec.w and b.spec.h and (b.spec.w < 80 or b.spec.h < 80) then
							small[#small + 1] = string.format("%s %dx%d", tostring(b.spec.text or b.spec.icon or "?"), b.spec.w, b.spec.h)
						end
					end
				end
				assert_same(small, {}, "taps under 80 px")
				-- no node is left behind by a pick (the window is rebuilt, the old nodes are deleted)
				wtap(c, "play_scat_parade")
				wtap(c, "play_boogie_mouse")
				assert_eq(c.town:stats().nodes, nodes)
			end)
		end)
		ui.scene = real
		if not ok then error(err, 0) end
	end)

	it("pages a long genre with two arrows (four songs a page)", function()
		G.with_town({ setup = function(app)
			for i = 1, 4 do
				local list = app.district_by_id.cafe.songs
				list[#list + 1] = { id = "extra_" .. i, name = { en = "Extra " .. i, ru = "Ещё " .. i }, bpm = 100 + i, bars = 8 }
			end
		end }, function(c)
			open(c, "jukebox")
			assert_eq(c.app.ui.jukebox.pages, 3, "nine rows, four a page")
			assert_true(has(c, "Lo-fi Café"), texts(c))
			assert_true(has(c, "Pixel Café"))
			assert_false(has(c, "Sleepy Cat"))
			assert_true(has(c, "1 / 3"))
			wtap(c, "page_next")
			assert_eq(c.app.ui.jukebox.page, 2)
			assert_true(has(c, "2 / 3"))
			assert_true(has(c, "Sleepy Cat"), texts(c))
			assert_false(has(c, "Rainy Window"))
			wtap(c, "page_next")
			assert_true(has(c, "Extra 4"), texts(c))
			wtap(c, "page_next")
			assert_eq(c.app.ui.jukebox.page, 1, "the arrows go round")
			wtap(c, "page_prev")
			assert_eq(c.app.ui.jukebox.page, 3)
			assert_same(c.E.audit(), {})
		end)
	end)

	it("closes with the back button of the phone and the close button, leaving no status behind", function()
		G.with_town({ setup = cafe_done }, function(c)
			open(c, "jukebox")
			assert_true(c.app.ui.jukebox ~= nil)
			wtap(c, "close")
			c.run(0.5)
			assert_eq(c.app.ui.popup, nil)
			assert_eq(c.app.ui.jukebox, nil)
		end)
	end)
end)

-- Opens the waiting chest of the town and takes it: a tap on the closed chest, then on Collect.
local function open_and_collect(c)
	c.run(0.5)
	wtap(c, "chest")
	wait_for(c, function() return c.app.ui.popup_targets and c.app.ui.popup_targets.collect ~= nil end, 3, "the open chest")
	c.run(1.5)
	wtap(c, "collect")
end

describe("meta windows: chests and gifts", function()
	-- A level chest of a real win waits in the meta (flow.debug_win(3, true)) and the town offers it at its entry;
	-- the tests that push a result with `chest` by hand are the QA "reward" path and old queues: a chest the meta
	-- has paid already, which the town only shows.
	it("opens a queued paid chest (QA reward) on a tap and flies what it holds into the town", function()
		G.with_town({ setup = function(app) G.win(app, 9) end }, function(c)
			local res = G.win(c.app, 1) -- level 10: the chest (taken at once by the debug win)
			assert_true(res.chest ~= nil)
			c.app.push_reward(res)
			wait_for(c, function() return c.app.ui.popup == "chest" end, 8, "the level chest")
			assert_true(has(c, "Level 10 chest!"), texts(c))
			c.run(0.5)
			wtap(c, "chest")
			wait_for(c, function() return c.app.ui.popup_targets and c.app.ui.popup_targets.collect ~= nil end, 3, "the open chest")
			c.run(1.5)
			assert_true(has(c, "+60"), texts(c))
			assert_true(has(c, "+15 min"))
			wtap(c, "collect")
			wait_for(c, function() return not c.app.ui.busy end, 12, "the flights")
			assert_eq(c.app.ui.disp.coins, c.app.meta:coins())
			assert_same(c.E.audit(), {})
		end)
	end)

	-- the real path of a level chest: it waits in the meta, the town offers it, Collect pays it
	local function offers_waiting_chest(reduced_motion)
		G.with_town({ setup = function(app)
			if reduced_motion then app.set_setting("reduced_motion", true) end
			G.win(app, 9)
			assert(flow.debug_win(3, true)) -- level 10: the chest stays in the meta, as after a win on the board
		end }, function(c)
			local meta = c.app.meta
			assert_eq(#meta:pending_chests(), 1)
			assert_eq(meta:lives(c.app.now()).infinite_seconds, 0, "the win started no unlimited lives")
			wait_for(c, function() return c.app.ui.popup == "chest" end, 8, "the waiting chest")
			assert_true(has(c, "Level 10 chest!"), texts(c))
			-- a long look at the closed chest: its time must not run
			c.E.clock = c.E.clock + 10 * 60
			local coins = meta:coins()
			c.run(0.5)
			wtap(c, "chest")
			wait_for(c, function() return c.app.ui.popup_targets and c.app.ui.popup_targets.collect ~= nil end, 3, "the open chest")
			c.run(1.5)
			assert_eq(meta:coins(), coins, "nothing is paid while the chest is open")
			assert_eq(meta:lives(c.app.now()).infinite_seconds, 0)
			wtap(c, "collect")
			c.run(reduced_motion and 0.02 or 0.2) -- the coins and the heart are in the air (they fly for a blink when motion is reduced)
			assert_eq(#meta:pending_chests(), 0, "paid at the tap on Collect")
			assert_eq(meta:coins(), coins + 60)
			assert_eq(c.app.ui.hold.infinite, 900, "the pill keeps its look until the heart lands")
			assert_true(has(c, "Full"), texts(c))
			wait_for(c, function() return not c.app.ui.busy end, 12, "the flights")
			assert_eq(c.app.ui.hold.infinite, 0)
			assert_eq(c.app.ui.disp.coins, meta:coins())
			-- the ten minutes spent looking at the closed chest are not gone from it: 15:00, or a heartbeat less
			assert_true(c.town:find("^15:00$", true) ~= nil or c.town:find("^14:5%d$", true) ~= nil,
				"the full 15 minutes landed (the clock started at Collect): " .. texts(c))
			assert_same(c.E.audit(), {})
		end)
	end

	it("offers a level chest that was won and not opened when the town shows, and pays it only at Collect", function()
		offers_waiting_chest(false)
	end)

	it("offers a waiting level chest and pays it at Collect under reduced motion too", function()
		offers_waiting_chest(true)
	end)

	it("flies nothing and holds nothing when Collect finds the chest already taken", function()
		G.with_town({ setup = function(app)
			G.win(app, 9)
			assert(flow.debug_win(3, true)) -- level 10: the chest waits in the meta
		end }, function(c)
			local app, meta = c.app, c.app.meta
			wait_for(c, function() return app.ui.popup == "chest" end, 8, "the waiting chest")
			-- another screen takes it while the window is open (the QA "advance", a second results window)
			assert_true(meta:claim_level_chest(10, app.now()))
			app.commit("elsewhere")
			local coins = meta:coins()
			open_and_collect(c)
			for _ = 1, 20 * 60 do -- until the show is over, with an eye on the held amounts in every frame: nothing flies
				c.step(1)
				assert_eq(app.ui.hold.coins, 0, "coins held while nothing was paid")
				assert_eq(app.ui.hold.infinite, 0, "seconds held while nothing was paid")
				if not app.ui.busy then break end
			end
			assert_false(app.ui.busy)
			assert_eq(meta:coins(), coins, "nothing more was paid")
			assert_eq(app.ui.hold.coins, 0)
			assert_eq(app.ui.hold.infinite, 0)
			assert_eq(app.ui.disp.coins, meta:coins(), "the counter shows the balance")
			assert_same(c.E.audit(), {})
		end)
	end)

	it("logs one chest_open for a chest claimed in the town", function()
		G.with_town({ setup = function(app)
			G.win(app, 9)
			assert(flow.debug_win(3, true))
			analytics.drain() -- from here on: everything the town and the claim log
		end }, function(c)
			local app = c.app
			wait_for(c, function() return app.ui.popup == "chest" end, 8, "the waiting chest")
			open_and_collect(c)
			wait_for(c, function() return not app.ui.busy end, 12, "the flights")
			local opened = 0
			for _, e in ipairs(analytics.drain()) do
				if e.name == "chest_open" then
					opened = opened + 1
					assert_eq(e.params.kind, "level")
					assert_eq(e.params.level, 10)
					assert_eq(e.params.coins, 60)
				end
			end
			assert_eq(opened, 1)
		end)
	end)

	it("offers two waiting chests one after the other and pays each exactly once", function()
		G.with_town({ setup = function(app)
			while app.meta:level_to_play() < 21 do assert(flow.debug_win(3, true)) end -- the chests of 10 and 20 wait
		end }, function(c)
			local app, meta = c.app, c.app.meta
			assert_eq(#meta:pending_chests(), 2)
			local coins = meta:coins()
			wait_for(c, function() return app.ui.popup == "chest" end, 8, "the first chest")
			assert_true(has(c, "Level 10 chest!"), texts(c))
			open_and_collect(c)
			wait_for(c, function() return #meta:pending_chests() == 1 end, 3, "the first claim")
			wait_for(c, function() return app.ui.popup == "chest" end, 20, "the second chest")
			assert_true(has(c, "Level 20 chest!"), texts(c))
			open_and_collect(c)
			wait_for(c, function() return not app.ui.busy end, 20, "the flights")
			assert_eq(#meta:pending_chests(), 0, "both are taken")
			assert_eq(meta:coins(), coins + 60 + 70, "each paid once")
			local left = meta:lives(app.now()).infinite_seconds
			assert_true(left > 45 * 60 - 20 and left <= 45 * 60, "15 + 30 minutes of unlimited lives: " .. left)
		end)
	end)

	it("shows the win of the level first and its waiting chest after it", function()
		G.with_town({ setup = function(app)
			G.win(app, 9)
			local res = assert(flow.debug_win(3, true)) -- level 10: its chest waits in the meta
			res.chest = nil                              -- the queue of the town does not carry it (level_end.win)
			app.push_reward(res)
		end }, function(c)
			local seen = {}
			wait_for(c, function()
				local s = c.app.ui.step
				if s and seen[#seen] ~= s then seen[#seen + 1] = s end
				return c.app.ui.popup == "chest"
			end, 20, "the waiting chest")
			assert_eq(seen[1], "reward_win", table.concat(seen, ","))
			assert_eq(seen[#seen], "chest", table.concat(seen, ","))
		end)
	end)

	it("leaves a chest in the meta when its window is closed without Collect", function()
		G.with_town({ setup = function(app)
			G.win(app, 9)
			assert(flow.debug_win(3, true))
		end }, function(c)
			local meta = c.app.meta
			wait_for(c, function() return c.app.ui.popup == "chest" end, 8, "the waiting chest")
			c.app.close_popup() -- the screen goes away / the window is dismissed: nobody took the chest
			wait_for(c, function() return not c.app.ui.busy end, 8, "the show to end")
			assert_eq(#meta:pending_chests(), 1, "still waiting")
			assert_eq(meta:lives(c.app.now()).infinite_seconds, 0)
			assert_eq(c.app.ui.hold.infinite, 0)
			assert_same(c.E.audit(), {})
		end)
	end)

	it("keeps the lives pill as it was until the unlimited lives of a queued paid chest (QA reward) have flown into it", function()
		G.with_town({ setup = function(app) G.win(app, 9) end }, function(c)
			local res = G.win(c.app, 1) -- level 10: the chest holds 15 minutes of unlimited lives
			assert_eq(res.chest.infinite_minutes, 15)
			c.app.push_reward(res)
			-- the debug win took the chest at once, so the meta has the minutes already: the queue only shows them
			-- (a real win leaves the chest waiting and the minutes start at Collect: the tests above)
			assert_true(c.app.meta:lives(c.app.now()).infinite_seconds > 0, "the meta has them already: the chest was taken")
			c.run(0.8)
			assert_true(has(c, "Full"), "the pill still shows the lives as they were: " .. texts(c))
			assert_false(has(c, "15:00"))
			assert_eq(c.app.ui.hold.infinite, 900)
			wait_for(c, function() return c.app.ui.popup == "chest" end, 8, "the level chest")
			assert_true(has(c, "Full") and not has(c, "15:00"), "not while the chest is closed: " .. texts(c))
			c.run(0.5)
			wtap(c, "chest")
			wait_for(c, function() return c.app.ui.popup_targets and c.app.ui.popup_targets.collect ~= nil end, 3, "the open chest")
			c.run(1.5)
			assert_true(has(c, "Full") and not has(c, "15:00"), "nor while it is open")
			wtap(c, "collect")
			c.run(0.2) -- the hearts and the coins are in the air
			assert_eq(c.app.ui.hold.infinite, 900)
			assert_true(has(c, "Full"))
			wait_for(c, function() return not c.app.ui.busy end, 12, "the flights")
			assert_eq(c.app.ui.hold.infinite, 0)
			assert_true(c.town:find("^14:%d%d$", true) ~= nil, "the unlimited lives landed in the pill (the clock runs): " .. texts(c))
			assert_false(has(c, "Full"))
			assert_same(c.E.audit(), {})
		end)
	end)

	it("keeps the title of a district chest readable on its ribbon in Russian (two lines, not a speck)", function()
		G.with_town({ language = "ru" }, function(c)
			open(c, "chest", { kind = "district", district = "square", district_name = c.app.district("square").name,
				chest = { coins = 600, boosters = { "disco" } } })
			local title = c.town:find("оркестра:", true) -- "Площадь уличного оркестра:\nсундук района!"
			assert_true(title ~= nil, texts(c))
			assert_true(c.E.text_px(title) >= 26, "title size " .. c.E.text_px(title))
			-- the short titles stay on one line at the full size
			close(c)
			open(c, "chest", { kind = "level", level_id = 10, chest = { coins = 60 } })
			local short = c.town:find("Сундук уровня 10!")
			assert_true(short ~= nil, texts(c))
			assert_near(c.E.text_px(short), 40, 0.01)
			assert_same(c.E.audit(), {})
		end)
	end)

	it("hands over an unlock gift and flies the booster to the level button", function()
		G.with_town({ setup = function(app) G.win(app, 6) end }, function(c)
			local res = G.win(c.app, 1) -- the win of level 7 makes level 8 next: the drumstick opens
			assert_same(res.unlocked, { "stick" })
			c.app.push_reward(res)
			wait_for(c, function() return c.app.ui.popup == "gift" end, 8, "the gift")
			assert_true(has(c, "New booster!"))
			c.run(0.5)
			wtap(c, "gift")
			wait_for(c, function() return c.app.ui.popup_targets and c.app.ui.popup_targets.collect ~= nil end, 3, "the open gift")
			c.run(1)
			assert_true(has(c, "Drumstick"), texts(c))
			assert_true(has(c, "Breaks one piece"))
			wtap(c, "collect")
			wait_for(c, function() return not c.app.ui.busy end, 8, "the flight")
			assert_eq(c.app.ui.popup, nil)
		end)
	end)

	it("stays closed to taps outside while a window is open and closes on back", function()
		G.with_town({}, function(c)
			open(c, "settings")
			c.tap(100, 226) -- the level button lies under the window (not under one of its buttons)
			c.run(0.4)
			assert_eq(c.app.ui.popup, "settings")
			c.E.input(hash("back"), { released = true, pressed = false, x = 0, y = 0 })
			c.run(0.5)
			assert_eq(c.app.ui.popup, nil)
		end)
	end)

	it("plays the concert for its length and closes it, or on a tap", function()
		G.with_town({}, function(c)
			c.app.open_popup("concert", { district = "cafe", duration = 2 })
			c.run(1)
			assert_eq(c.app.ui.popup, "concert")
			assert_true(has(c, "Lo-fi Café: concert!"))
			c.run(2)
			assert_eq(c.app.ui.popup, nil)
			c.app.open_popup("concert", { district = "cafe" })
			c.run(1)
			c.tap(360, 640)
			c.run(0.5)
			assert_eq(c.app.ui.popup, nil)
			assert_same(c.E.audit(), {})
			assert_true(analytics.count() > 0)
		end)
	end)
end)
