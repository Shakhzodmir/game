-- The "Download the whole game" row of the settings window (web build only), on the strict Defold stubs: the button with the
-- size still to download, the percentage while it runs, "downloaded", "no connection, try later" and the resume by a new press;
-- in ru / en / ko; hidden when the build is not the web build. The page is a fake that answers like web/glow_offline.js.

local G = require("tests.client.meta_gui_helper")
local offline = require("client.offline")
local i18n = require("client.i18n")

local FILES = {
	{ url = "packs/districts/a/bg.jpg?v=aaaaaaaaaa", bytes = 60 * 1048576 },
	{ url = "packs/music/a/theme.ogg?v=bbbbbbbbbb", bytes = 26 * 1048576 },
}
local TOTAL = 86 * 1048576

local function open_settings(c)
	c.app.open_popup("settings")
	c.run(0.6)
	assert_eq(c.app.ui.popup, "settings")
end
local function has(c, text) return c.town:has_text(text, true) end
local function tap_row(c)
	local t = c.app.ui.popup_targets and c.app.ui.popup_targets.offline
	assert_true(t ~= nil, "no row")
	c.tap(t.x, t.y)
	c.step(2)
end

local function page()
	local p = { status = "idle;0;2;0;" .. TOTAL, starts = 0, scans = 0 }
	p.run = function(js)
		if js:find("glowOffline.status()", 1, true) then return p.status end
		if js:find("glowOffline.start(", 1, true) then p.starts = p.starts + 1; return "ok" end
		if js:find("glowOffline.scan(", 1, true) then p.scans = p.scans + 1; return "ok" end
		return nil
	end
	return p
end

-- the module is one table for the whole run: every test leaves it as it found it (hidden), pass or fail
local function it_clean(name, fn)
	it(name, function()
		offline._reset()
		local ok, err = pcall(fn)
		offline._reset()
		if not ok then error(err, 0) end
	end)
end

describe("settings: the download row", function()

	it_clean("is not there outside the web build (nothing changes for the other platforms)", function()
		offline._reset()
		G.with_town({}, function(c)
			open_settings(c)
			assert_true(c.app.ui.popup_targets.offline == nil)
			assert_false(has(c, "Download the whole game"))
			assert_same(c.E.audit(), {})
		end)
	end)

	it_clean("is not there when the page cannot keep files", function()
		offline.init({ run = function(js) if js:find("scan(", 1, true) then return "unsupported" end end, files = FILES, web = true })
		G.with_town({}, function(c)
			open_settings(c)
			assert_true(c.app.ui.popup_targets.offline == nil)
		end)
	end)

	it_clean("walks the whole way: button with the size, percentage, downloaded", function()
		local p = page()
		offline.init({ run = p.run, files = FILES, web = true })
		G.with_town({}, function(c)
			open_settings(c)
			assert_eq(p.scans, 1, "the page is asked what is held once per opening")
			c.run(1.0)
			assert_true(has(c, "Download the whole game"), "the button")
			assert_true(has(c, "86 MB to download, then no connection is needed"), "the size still to download")
			tap_row(c)
			assert_eq(p.starts, 1)
			assert_true(has(c, "Downloading… 0%"), "a press shows the percentage at once")
			p.status = "running;1;2;" .. (60 * 1048576) .. ";" .. TOTAL
			c.run(1.0)
			assert_true(has(c, "Downloading… 69%"), "the percentage follows the page: 60 of 86 MB")
			assert_true(has(c, "26 MB to download, then no connection is needed"), "the size left shrinks")
			p.status = "done;2;2;" .. TOTAL .. ";" .. TOTAL
			c.run(1.0)
			assert_true(has(c, "Downloaded: the game works with no connection"))
			assert_false(has(c, "Download the whole game"))
			assert_eq(p.starts, 1, "nothing was started again")
			assert_same(c.E.audit(), {})
		end)
	end)

	it_clean("on failure says so, keeps the progress, and a new press resumes", function()
		local p = page()
		offline.init({ run = p.run, files = FILES, web = true })
		G.with_town({}, function(c)
			open_settings(c)
			c.run(1.0)
			tap_row(c)
			p.status = "failed;1;2;" .. (60 * 1048576) .. ";" .. TOTAL
			c.run(1.0)
			assert_true(has(c, "No connection, try later"))
			assert_true(has(c, "26 MB to download, then no connection is needed"), "only what is left, not the whole size")
			tap_row(c)
			assert_eq(p.starts, 2, "the second press starts again")
			p.status = "running;1;2;" .. (60 * 1048576) .. ";" .. TOTAL
			c.run(1.0)
			assert_true(has(c, "Downloading… 69%"), "it goes on from where it stopped")
			assert_same(c.E.audit(), {})
		end)
	end)

	it_clean("a full device is named", function()
		local p = page()
		offline.init({ run = p.run, files = FILES, web = true })
		G.with_town({}, function(c)
			open_settings(c)
			c.run(1.0)
			tap_row(c)
			p.status = "space;1;2;" .. (60 * 1048576) .. ";" .. TOTAL
			c.run(1.0)
			assert_true(has(c, "Not enough space on the device"))
			assert_same(c.E.audit(), {})
		end)
	end)

	it_clean("every state fits the window in Russian and Korean", function()
		for _, lang in ipairs({ "ru", "ko" }) do
			for _, status in ipairs({ "idle;0;2;0;" .. TOTAL, "running;1;2;" .. (60 * 1048576) .. ";" .. TOTAL, "done;2;2;" .. TOTAL .. ";" .. TOTAL,
				"failed;1;2;" .. (60 * 1048576) .. ";" .. TOTAL, "space;1;2;0;" .. TOTAL }) do
				local p = page()
				p.status = status
				offline.init({ run = p.run, files = FILES, web = true })
				G.with_town({ language = lang }, function(c)
					open_settings(c)
					c.run(1.0)
					assert_same(c.E.audit(), {}, lang .. " " .. status)
					assert_true(c.app.ui.popup_targets.offline ~= nil, lang .. " " .. status)
				end)
				offline._reset()
			end
		end
	end)

	it_clean("speaks the language of the player", function()
		local p = page()
		offline.init({ run = p.run, files = FILES, web = true })
		G.with_town({ language = "ru" }, function(c)
			open_settings(c)
			c.run(1.0)
			assert_true(has(c, "Скачать всю игру"))
			assert_true(has(c, "Осталось скачать 86 МБ, и связь больше не нужна"), "the size in megabytes")
		end)
		offline._reset()
		p = page()
		offline.init({ run = p.run, files = FILES, web = true })
		G.with_town({ language = "ko" }, function(c)
			open_settings(c)
			c.run(1.0)
			assert_true(has(c, i18n.t("settings.offline_title", nil, "ko")))
		end)
	end)
end)
