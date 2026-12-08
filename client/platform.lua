-- Platform services behind one small interface. Loads in plain Lua too (the
-- Defold globals are looked up lazily), so pure modules and tests can use it;
-- tests replace functions with platform.stub({...}).
--
--   platform.now()          wall clock in seconds (float), for the meta and timers
--   platform.is_debug()     debug engine (bob --variant debug / editor)
--   platform.is_html5()
--   platform.language()     system language code ("en", "ru", ...)
--   platform.vibrate(ms)    haptic tick; on the web navigator.vibrate via
--                           html5.run (Android browsers), guarded by pcall;
--                           no-op when haptics are off or unsupported
--   platform.open_url(relative)  open a page of this site ("privacy.html"): on the web in a new tab, in the Android
--                           app the same page of the live site (M.SITE) in the phone's browser: true | false
--   platform.can_quit()     the app may close itself (Android: Back on the town asks "Quit the game?")
--   platform.quit()         closes the app (sys.exit)
--   platform.copy_text(text, label)  copy to the clipboard: "clipboard" | "prompt" (web: the browser refused, the
--                           text is shown in a prompt to copy by hand) | false
--   platform.paste_text(label)  text from the clipboard (web: a prompt to paste into; label = its question) | nil
--   platform.random_seed()  integer seed with |seed| < 2^53 for Meta.new/load

local M = {}

-- the live site; the Android app opens its pages (the privacy policy) in the phone's browser
M.SITE = "https://shakhzodmir.github.io/game/"

local cache = {}

local function sys_info()
	if cache.sys_info == nil then
		cache.sys_info = (sys and sys.get_sys_info and sys.get_sys_info()) or false
	end
	return cache.sys_info or {}
end

function M.now()
	if socket and socket.gettime then return socket.gettime() end
	return os.time()
end

function M.is_debug()
	if cache.debug == nil then
		cache.debug = (sys and sys.get_engine_info and sys.get_engine_info().is_debug) and true or false
	end
	return cache.debug
end

function M.system()
	return sys_info().system_name or "unknown"
end

function M.is_html5()
	return M.system() == "HTML5" and html5 ~= nil
end

-- The language the player's device or browser asks for. In the browser navigator.language wins (it is what a
-- portal or the browser settings say); anywhere else the system language of the device.
function M.language()
	if M.is_html5() then
		local ok, code = pcall(html5.run, "(navigator.language || (navigator.languages && navigator.languages[0]) || '')")
		if ok and type(code) == "string" and #code >= 2 then return code end
	end
	local info = sys_info()
	return info.language or info.device_language or "en"
end

-- Haptics on/off comes from the settings (client/app.lua keeps it in sync).
M.haptics = true

function M.vibrate(ms)
	if not M.haptics then return false end
	ms = math.max(1, math.floor(tonumber(ms) or 15))
	if M.is_html5() then
		local ok = pcall(html5.run, "(navigator.vibrate && navigator.vibrate(" .. ms .. ")) ? 1 : 0")
		return ok
	end
	-- iOS/Android: native haptics come with the native extension (client-architecture.md, 5)
	return false
end

-- A JavaScript string literal for html5.run. Only ASCII-safe escapes: the label is player-language text.
local function js_string(s)
	s = tostring(s)
	s = s:gsub("[%c\\\"']", function(c)
		return string.format("\\u%04x", c:byte())
	end)
	s = s:gsub("\226\128([\168\169])", function(c) return c == "\168" and "\\u2028" or "\\u2029" end)
	return '"' .. s .. '"'
end
M.js_string = js_string

-- Opens a page of this site (a relative address such as "privacy.html") in a new browser tab. The Android app opens
-- the same page of the live site (M.SITE) in the phone's browser. Elsewhere (desktop) and for anything but a plain
-- relative file name or path it quietly does nothing and answers false.
-- True when the browser opened the tab, false when it refused (a pop-up blocker) or the call failed.
function M.open_url(relative)
	if type(relative) ~= "string" or not relative:match("^[%w][%w%._%-/]*$") or relative:find("..", 1, true) then return false end
	if not M.is_html5() then
		if M.system() ~= "Android" or not (sys and sys.open_url) then return false end
		local ok, res = pcall(sys.open_url, M.SITE .. relative)
		return ok and res ~= false
	end
	local js = "(function(u){var w=window.open(u,'_blank');return w?'1':'0';})(" .. js_string(relative) .. ")"
	local ok, res = pcall(html5.run, js)
	return ok and res == "1"
end

-- Copies `text` (a save code: letters, digits, "-" and "_" only) to the clipboard. On the web the clipboard
-- API may be refused (no permission, an iframe, an old browser): the text then appears in a prompt, ready
-- to copy by hand; `label` is the prompt's title. Desktop and mobile use Defold's clipboard module.
function M.copy_text(text, label)
	if type(text) ~= "string" or text == "" then return false end
	if M.is_html5() then
		if not text:match("^[%w_%-]+$") then return false end
		local js = "(function(t,m){try{if(navigator.clipboard&&navigator.clipboard.writeText){"
			.. "navigator.clipboard.writeText(t).catch(function(){window.prompt(m,t)});return 'clipboard';}}catch(e){}"
			.. "window.prompt(m,t);return 'prompt';})(" .. js_string(text) .. "," .. js_string(label or "") .. ")"
		local ok, res = pcall(html5.run, js)
		if ok and res == "prompt" then return "prompt" end
		return ok and "clipboard" or false
	end
	if clipboard and clipboard.copy then
		local ok = pcall(clipboard.copy, text)
		return ok and "clipboard" or false
	end
	return false
end

-- The text the player pastes. On the web a prompt asks for it (no way to read the clipboard without a
-- permission); elsewhere the clipboard is read at once. Nil when nothing came.
function M.paste_text(label)
	if M.is_html5() then
		local js = "(function(m){var r=window.prompt(m,'');return (r===null||r===undefined)?'':String(r);})("
			.. js_string(label or "") .. ")"
		local ok, res = pcall(html5.run, js)
		if ok and type(res) == "string" and res ~= "" then return res end
		return nil
	end
	if clipboard and clipboard.paste then
		local ok, res = pcall(clipboard.paste)
		if ok and type(res) == "string" and res ~= "" then return res end
	end
	return nil
end

-- Seed for the player's salt: time mixed with the Lua RNG, kept below 2^53.
-- Android: Back on the town asks whether to close the game (a phone app is expected to close that way). The web page
-- and the desktop build never close themselves.
function M.can_quit()
	return M.system() == "Android"
end

function M.quit()
	if sys and sys.exit then sys.exit(0) end
end

function M.random_seed()
	local t = M.now()
	math.randomseed(math.floor((t * 1000) % 2147483647))
	local a = math.random(0, 2147483646)
	local b = math.random(0, 1048575)
	return a * 1048576 + b
end

-- Test hook: overrides functions or fields, returns a restore function.
function M.stub(overrides)
	local saved = {}
	for k, v in pairs(overrides) do
		saved[k] = { v = M[k] }
		M[k] = v
	end
	return function()
		for k, s in pairs(saved) do M[k] = s.v end
	end
end

function M._reset_cache()
	cache = {}
end

return M
