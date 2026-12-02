-- The jukebox window while the music of the pick is still being downloaded (the web build, client/music_gate.lua): the
-- pick is saved, but it is not audible yet, so the row and the "now playing" strip say "Loading the music…" (or that
-- there is no connection) instead of "playing", and the window builds itself again, with no tap, when the audio script
-- reports that the music came. The audio script is played by the test through audio.status (the same table it writes).

local G = require("tests.client.meta_gui_helper")
local audio = require("client.audio")

local function open(c, name)
	c.app.open_popup(name)
	c.run(0.6)
	assert_eq(c.app.ui.popup, name)
end

local function has(c, text) return c.town:has_text(text, true) end

local function wtap(c, name)
	local t = c.app.ui.popup_targets and c.app.ui.popup_targets[name]
	assert_true(t ~= nil, "no target '" .. name .. "'")
	c.tap(t.x, t.y)
	c.step(2)
end

-- what the audio script reports while a track is on its way
local function waiting(id, offline)
	audio.status.waiting = id
	audio.status.waiting_offline = offline or false
end

describe("the jukebox while the music of the pick comes", function()
	local saved = {}
	before_each(function() saved = { w = audio.status.waiting, o = audio.status.waiting_offline } end)
	local function restore() waiting(saved.w, saved.o) end

	it("shows the pick as loading, not playing, and turns to normal by itself when the music has come", function()
		G.with_town({ setup = function(app) G.build_tasks(app, "cafe") end }, function(c)
			open(c, "jukebox")
			wtap(c, "play_bossa_breeze")
			assert_eq(c.app.meta:song(), "bossa_breeze")
			assert_true(has(c, "Now playing: Bossa Breeze"), "nothing is loading: it plays")
			assert_eq(c.app.ui.jukebox.loading, nil)
			-- the audio script is still waiting for its file
			waiting("bossa_breeze")
			c.step(3)
			assert_eq(c.app.ui.jukebox.loading, "bossa_breeze")
			assert_true(has(c, "Loading the music…"), "the strip and the row say so")
			assert_false(has(c, "Now playing: Bossa Breeze"), "it is not playing yet")
			assert_false(has(c, "112 BPM"), "the row's line is the loading line")
			-- the link is down
			waiting("bossa_breeze", true)
			c.step(3)
			assert_true(has(c, "No connection: it will play later"), "no connection")
			assert_eq(c.app.ui.jukebox.offline, true)
			-- the music has come: no tap, the window follows
			waiting(nil)
			c.step(3)
			assert_eq(c.app.ui.jukebox.loading, nil)
			assert_true(has(c, "Now playing: Bossa Breeze"))
			assert_true(has(c, "112 BPM"))
			assert_false(has(c, "Loading the music…"))
			assert_same(c.E.audit(), {})
			restore()
		end)
	end)

	it("says nothing about another track that is loading (the town's own theme, a song nobody picked)", function()
		G.with_town({ setup = function(app) G.build_tasks(app, "cafe") end }, function(c)
			open(c, "jukebox")
			wtap(c, "play_bossa_breeze")
			waiting("scat_parade")
			c.step(3)
			assert_eq(c.app.ui.jukebox.loading, nil)
			assert_true(has(c, "Now playing: Bossa Breeze"))
			waiting("jazz") -- the theme row of the tab, not the pick
			c.step(3)
			assert_eq(c.app.ui.jukebox.loading, nil)
			restore()
		end)
	end)

	it("a tap on the loading row hands the music back to the town: the pick is cleared", function()
		G.with_town({ setup = function(app) G.build_tasks(app, "cafe") end }, function(c)
			open(c, "jukebox")
			wtap(c, "play_bossa_breeze")
			waiting("bossa_breeze")
			c.step(3)
			assert_true(has(c, "Loading the music…"))
			wtap(c, "play_bossa_breeze")
			assert_eq(c.app.meta:song(), nil, "cancelled")
			waiting(nil)
			c.step(3)
			assert_false(has(c, "Loading the music…"))
			restore()
		end)
	end)

	it("the texts exist in Russian and Korean and fit the row and the strip", function()
		for _, lang in ipairs({ "ru", "ko" }) do
			G.with_town({ language = lang, setup = function(app) G.build_tasks(app, "cafe") end }, function(c)
				open(c, "jukebox")
				wtap(c, "play_bossa_breeze")
				waiting("bossa_breeze")
				c.step(3)
				assert_eq(c.app.ui.jukebox.loading, "bossa_breeze", lang)
				local word = lang == "ru" and "Загружаем музыку…" or "음악을 불러오는 중..."
				assert_true(has(c, word), lang .. ": " .. word)
				waiting("bossa_breeze", true)
				c.step(3)
				assert_true(has(c, lang == "ru" and "Нет связи: зазвучит позже" or "연결이 없어요. 나중에 재생돼요"), lang)
				local problems = c.E.audit()
				assert_same(problems, {}, lang)
				restore()
			end)
		end
	end)
end)
