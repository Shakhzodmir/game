-- A picture of the meta screens without Defold: runs the real GUI scripts (town, splash, overlay)
-- on the strict stub (tests/client/town_defold_stub.lua) and writes the nodes of a scenario to a
-- JSON file; tests/client/gui_snapshot.py draws it.
--
--   lua5.1 tests/client/gui_snapshot.lua <scenario> <out.json> [language = en] [WxH = 720x1280] [seconds = 1.5]
--   python3 tests/client/gui_snapshot.py <out.json> <out.png> [scale = 0.75]
--
-- Run from the repository root. Scenarios:
--   town            a fresh save: the first task, "Level 1", the navigation (four tabs: no server, so no Band and Chart)
--   town_social     the same with a (mock) server connected: Band and Chart are back, the songbook has its small button
--   town_song       a finished song waits: the pink dot on the songbook tab
--   town_ready      one star in the purse: the task card pulses
--   town_streak     level 14 with a hit streak (notes lit, Hard / Super Hard tag when the level has it)
--   town_concert    the same district in its concert look
--   town_jazz       the first district is complete: jazz bar with its tasks
--   start           the start window of the next level
--   start_streak    level 14, a streak of two (free boosters), stock in the purse
--   lives_full / lives_empty / lives_infinite
--   shop_boosters / shop_coins / shop_coins_debug (a debug build: test purchases and the video gift)
--   shop_boosters_new / shop_boosters_mid / shop_boosters_late   the boosters shelf of a new player, of level 14, of level 22
--   shop_boosters_wins_<n>   the shelf after n won levels (shop_boosters_wins_8: the drumstick open, the Riff the one lock)
--   settings / confirm (the reset question) / quit (Android: Back on the town)
--   settings_web  the settings of the web build (accounts offered: the sign-in button); settings alone is the Android app
--   settings_android / settings_android_user / account_android / account_android_choice   the Android app with Google
--                 sign-in (signed out, signed in, the account window, the first-launch window): Google is the only way in
--   jukebox         one finished district: the genre tabs, its theme and songs, nothing picked
--   jukebox_pick    a finished district, a song of the next genre picked (now playing, the way home lit)
--   jukebox_locked  the tab of a genre that is not open yet: dark silhouettes and what opens it
--   jukebox_new / jukebox_new_page2   a new player: the row of tabs, page 1 (the open tabs come first) and page 2
--   chest_level / chest_level_open / chest_district / gift / gift_open
--   concert         the district concert
--   chart / chart_climb / chart_signin / profile   the chart (120 players, my row pinned; the climb; no account; the name picker)
--   band / band_none                                 the band card of 20 members with the goal bar; no band yet
--   splash
--   toast / modal   the overlay over the town
-- What is drawn is what the scripts hand to the engine: positions, scales, tints, texts. The
-- fonts, the nine-slice art and the procedural textures are approximated by the renderer.

package.path = "./?.lua;./?/init.lua;" .. package.path
local town = require("tests.client.town_defold_stub")
local json = require("tools.lib.json")

local scenario, outpath = arg[1], arg[2]
if not (scenario and outpath) then
	print("usage: lua5.1 tests/client/gui_snapshot.lua <scenario> <out.json> [language] [WxH] [seconds]")
	os.exit(1)
end
local language = arg[3] or "en"
local w, h = string.match(arg[4] or "720x1280", "^(%d+)x(%d+)$")
w, h = tonumber(w) or 720, tonumber(h) or 1280
local seconds = tonumber(arg[5]) or 1.5

local E = town.boot({ window = { w, h }, language = language, stores = scenario == "shop_coins_debug" })
local app = require("client.app")
local flow = require("client.flow")
local rewards = require("client.rewards")
local H = require("tests.meta.helper")

local overlay = E.script("main/overlay.gui_script", "/main/overlay.gui", { url = "main:/overlay#overlay" })
overlay:init()
-- the screen manager's first fade-in: the overlay starts opaque
overlay:message("fade_in", { duration = 0.25 }, msg.url("main:/app"))

local function win(n)
	for _ = 1, n do assert(flow.debug_win(3)) end
end

local function open_town()
	local t = E.script("screens/town/town.gui_script", "/screens/town/town.gui")
	t:init()
	E.step(30)
	return t
end

local function popup(t, name, params)
	app.open_popup(name, params)
	E.step(20)
end

local scene_paths = { "/screens/town/town.gui", "/main/overlay.gui" }
local main = open_town()

local function done_tasks_of_cafe()
	-- the first district complete: stars through the meta, tasks through the meta (no animations)
	local d = app.meta:district("cafe")
	app.meta:_change("debug_qa", { { "stars", 40 } })
	for _, t in ipairs(d.tasks) do assert(app.meta:complete_task("cafe", t.id)) end
	app.commit("snapshot")
end

local S = {}
function S.town() end
function S.town_ready()
	win(1)
	rewards.clear()
end
function S.town_streak()
	win(13)
	win(2)
	app.commit("snapshot")
end
-- the navigation when a server is connected: Band and Chart come back (five tabs, the songbook keeps its small button)
function S.town_social()
	require("client.services.social").set_provider(require("client.services.social_mock").new())
	main.self.t.dirty_ui = true
end
-- a finished song waits to be looked at: the pink dot sits on the songbook tab (the town would offer the song by
-- itself and open the notebook over it: it is told it did)
function S.town_song()
	for _ = 1, 20 do assert(flow.debug_win(3, false, true)) end
	rewards.clear()
	main.self.t.offered_song = app.meta:songbook_pending()
	app.commit("snapshot")
end
function S.town_concert()
	require("client.bus").publish("meta_qa", { action = "view", view = "concert" }) -- as the QA command does
end
function S.town_jazz()
	done_tasks_of_cafe()
end
function S.town_browse()
	done_tasks_of_cafe()
	E.step(10)
	E.tap(68, 1108 + 0) -- the left arrow of the ribbon (design-area coordinates, no safe area)
	E.step(60)
end
function S.start() popup(main, "start") end
function S.start_streak()
	win(13)
	win(2)
	app.meta:grant({ boosters = { riff = 2, sub = 1 } }, "snapshot", app.now())
	app.commit("snapshot")
	popup(main, "start")
end
function S.lives_full() popup(main, "lives") end
function S.lives_empty()
	win(20)
	E.clock = E.clock + 3 * 3600 -- the unlimited lives of the chests are over
	for _ = 1, 5 do flow.debug_lose() end
	app.commit("snapshot")
	popup(main, "lives")
end
function S.lives_infinite()
	app.meta:grant({ infinite_minutes = 30 }, "snapshot", app.now())
	app.commit("snapshot")
	popup(main, "lives")
end
function S.shop_boosters()
	win(25)
	popup(main, "shop", { tab = "boosters" })
end
-- the shop shelf at three stages: a new player (one lock and "N more later"), level 14 (three open, one lock, four
-- more later), level 22 (seven open, the last lock, nothing more to say)
function S.shop_boosters_new() popup(main, "shop", { tab = "boosters" }) end
function S.shop_boosters_mid()
	win(13)
	popup(main, "shop", { tab = "boosters" })
end
function S.shop_boosters_late()
	win(21)
	popup(main, "shop", { tab = "boosters" })
end
function S.shop_coins() popup(main, "shop", { tab = "coins" }) end
function S.shop_coins_debug() popup(main, "shop", { tab = "coins" }) end -- a debug build: test purchases, the video gift
function S.settings() popup(main, "settings") end
function S.settings_web()
	require("client.services.auth").set_provider(require("client.services.auth_mock").new())
	popup(main, "settings")
end
-- the Android app with Google sign-in (client/services/auth_android.lua: Google is the only way in): a mock provider
-- that says so, a guest or a signed-in player
local function android_with_google(signed_in)
	local m = require("client.services.auth_mock").new()
	m.methods = { google = true }
	local auth = require("client.services.auth")
	auth.set_provider(m)
	require("client.platform").stub({ system = function() return "Android" end })
	if signed_in then
		-- the cloud sync of a signed-in player (its status line says "Saved in the cloud")
		local cloud = require("client.cloud")
		cloud.init({ app = require("client.app"), auth = auth, seed = function() return 5 end,
			binding = { read = function() end, write = function() return true end } })
		m.google_next = { sub = "g1", email = "anna@gmail.com", name = "Anna" }
		auth.sign_in_google(function() end)
		cloud.on_signed_in()
		E.step(60)
	end
end
function S.settings_android() -- signed out: the green "Sign in with Google" button goes straight to Google
	android_with_google(false)
	popup(main, "settings")
end
function S.settings_android_user() -- signed in: the account row
	android_with_google(true)
	popup(main, "settings")
end
function S.account_android() -- the account window of a signed-in player: sign out, delete the account
	android_with_google(true)
	popup(main, "account")
end
function S.account_android_choice() -- the first-launch window: Google and "play as a guest", no ID and password
	android_with_google(false)
	popup(main, "account", { mode = "choice" })
end
function S.quit() -- the Android app: Back on the town
	require("client.platform").stub({ system = function() return "Android" end })
	E.input(hash("back"), { pressed = true, released = false })
	E.input(hash("back"), { pressed = false, released = true })
	E.step(20)
end
function S.confirm()
	popup(main, "confirm", {
		title = { key = "settings.reset_title" }, text = { key = "settings.reset_text" },
		confirm = { text = { key = "settings.reset_do" }, style = "pink" },
	})
end
function S.jukebox()
	done_tasks_of_cafe()
	popup(main, "jukebox")
end
function S.jukebox_pick()
	done_tasks_of_cafe()
	assert(app.set_song("scat_parade"))
	popup(main, "jukebox")
end
function S.jukebox_locked()
	done_tasks_of_cafe()
	popup(main, "jukebox")
	-- the open tabs come first: turn the row to the page that holds the dark tab of the square
	for _ = 1, app.ui.jukebox.tab_pages do
		if app.ui.popup_targets.tab_square then break end
		local turn = app.ui.popup_targets.tabs_next
		E.tap(turn.x, turn.y)
		E.step(5)
	end
	local tab = app.ui.popup_targets.tab_square
	E.tap(tab.x, tab.y)
	E.step(20)
end
function S.jukebox_new()
	-- a new player: the open tabs come first (Lo-fi, Classical, Folk on page 1)
	popup(main, "jukebox")
end
function S.jukebox_new_page2()
	-- the fourth open tab, then the dark ones
	popup(main, "jukebox")
	local turn = app.ui.popup_targets.tabs_next
	E.tap(turn.x, turn.y)
	E.step(20)
end
function S.chest_level() popup(main, "chest", { kind = "level", level_id = 10, chest = { coins = 60, boosters = { "stick" }, infinite_minutes = 15 } }) end
function S.chest_level_open()
	popup(main, "chest", { kind = "level", level_id = 10, chest = { coins = 60, boosters = { "stick", "riff" }, infinite_minutes = 15 } })
	E.tap(360, 730)
	E.step(60)
end
function S.chest_district()
	popup(main, "chest", { kind = "district", district_name = app.district("cafe").name, chest = { coins = 300, boosters = { "riff", "stick" } } })
end
function S.gift() popup(main, "gift", { id = "riff" }) end
function S.gift_open()
	popup(main, "gift", { id = "riff" })
	E.tap(360, 730)
	E.step(60)
end
function S.concert()
	popup(main, "concert", { district = "cafe" })
	E.step(120)
end
function S.toast()
	app.toast_key("toast.coming_soon", nil, { color = "blue" })
end
function S.modal()
	app.modal({ id = "qa", title = { key = "settings.title" }, text = { key = "lives.full" },
		buttons = { { id = "ok", text = { key = "common.ok" } } } })
end
-- chart and bands (WP-11): the mock server and a signed-in test player
local function social_env(opts)
	opts = opts or {}
	local auth = require("client.services.auth")
	local rules = require("meta.social")
	local clock = { t = app.now() }
	local m = require("client.services.social_mock").new({ now = function() return clock.t end })
	m:seed(opts.bots or 0)
	local a = require("client.services.auth_mock").new()
	auth.set_provider(a)
	require("client.social").reset()
	require("client.services.social").set_provider(m)
	if opts.signed ~= false then
		a.google_next = { sub = "me", email = "me@gmail.com" }
		auth.sign_in_google(function() end)
	end
	if opts.profile then m:profile_set(auth.user().uid, rules.suggest_name(7), 4, function() end) end
	return m, clock, rules, auth
end
function S.chart()
	win(12)
	social_env({ bots = 120, profile = true })
	popup(main, "chart")
end
function S.chart_climb()
	win(12)
	local m, clock, rules, auth = social_env({ bots = 60, profile = true })
	popup(main, "chart")
	app.close_popup()
	E.step(20)
	clock.t = clock.t + 3600
	m.players[auth.user().uid].rec = { total = 80, level = 40, day = rules.day_id(clock.t), day_gain = 0,
		week = rules.week_id(clock.t), week_base = 0, flags = 0 }
	popup(main, "chart")
end
function S.chart_signin()
	social_env({ signed = false })
	popup(main, "chart")
end
function S.profile()
	social_env({})
	popup(main, "chart")
end
function S.band()
	win(12)
	local m, _, rules, auth = social_env({ profile = true })
	local uid = auth.user().uid
	m:band_create(uid, { a = 4, n = 1 }, function() end)
	local code = m.players[uid].band
	for i = 1, rules.BAND_MAX - 1 do
		local id = "m" .. i
		m.players[id] = { uid = id, seen = {}, day_sent = 0, day_got = 0, day = -1, inbox = 0, helped_by = {}, help_req = i % 5 == 0,
			profile = { name = rules.suggest_name(i * 2), avatar = i % 12 + 1 }, band = code, district = 1 + i % 3,
			rec = { total = 20 * i, level = 20, day = 0, day_gain = 0, week = rules.week_id(app.now()),
				week_base = 20 * i - (i * 3) % 14, flags = 0 } }
		m.bands[code].members[id] = { seq = 10 + i }
	end
	popup(main, "band")
end
function S.band_none()
	social_env({ profile = true })
	popup(main, "band")
end
function S.splash()
	main:final()
	local sp = E.script("screens/splash/splash.gui_script", "/screens/splash/splash.gui")
	sp:init()
	scene_paths = { "/screens/splash/splash.gui", "/main/overlay.gui" }
end

-- shop_boosters_wins_<n>: the boosters shelf after n won levels (any stage of the shelf, not just the three above)
local wins = string.match(scenario, "^shop_boosters_wins_(%d+)$")
if wins and not S[scenario] then
	S[scenario] = function()
		win(tonumber(wins))
		popup(main, "shop", { tab = "boosters" })
	end
end
local fn = S[scenario]
if not fn then
	print("unknown scenario " .. scenario)
	os.exit(1)
end
fn()
E.run(seconds)

local out = { scenario = scenario, language = language, window = { w = w, h = h }, scenes = {}, problems = E.audit() }
for _, path in ipairs(scene_paths) do out.scenes[#out.scenes + 1] = E.dump_scene(path) end
local f = assert(io.open(outpath, "w"))
f:write(json.encode(out))
f:close()
for _, p in ipairs(out.problems) do print("AUDIT " .. p) end
town.shutdown()
