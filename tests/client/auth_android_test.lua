-- The Android provider (client/services/auth_android.lua) against a fake network, a fake Google chooser and a fake
-- storage: the requests it sends (shape, headers, where the token goes), what it keeps on the phone, how it renews the
-- session, how every failure is named. No Defold needed: the provider starts its calls from tick(), and so do these tests.

local json = require("tools.lib.json")
local auth = require("client.services.auth")
local android = require("client.services.auth_android")

local API_KEY = "KEY123"
local CONFIG = { apiKey = API_KEY, projectId = "proj-1", webClientId = "web-client.apps.googleusercontent.com" }
local GOOGLE_TOKEN = "GOOGLE.ID.TOKEN"
local ID_1, ID_2 = "FIREBASE.ID.TOKEN.1", "FIREBASE.ID.TOKEN.2"
local REFRESH_1, REFRESH_2 = "REFRESH-TOKEN-1", "REFRESH-TOKEN-2"

local function reply(status, body)
	return { status = status, body = type(body) == "table" and json.encode(body) or body }
end

local function idp_ok(uid)
	return reply(200, { idToken = ID_1, refreshToken = REFRESH_1, localId = uid or "uid1", expiresIn = "3600",
		email = "anna@gmail.com", emailVerified = true, displayName = "Anna" })
end

local function lookup_ok(uid, providers, email)
	return reply(200, { users = { { localId = uid or "uid1", email = email or "anna@gmail.com", emailVerified = true, displayName = "Anna",
		providerUserInfo = providers or { { providerId = "google.com", email = "anna@gmail.com" } } } } })
end

local function refresh_ok(uid, id, refresh)
	return reply(200, { id_token = id or ID_2, refresh_token = refresh or REFRESH_2, user_id = uid or "uid1", expires_in = "3600" })
end

local function firebase_error(status, message) return reply(status, { error = { code = status, message = message } }) end

-- A provider with a fake network. `routes` is a list of {match = fn(call) -> bool, answers = {reply, ...}}; the first matching
-- route answers (its answers are used in order, the last one repeats). `hold` keeps answers back until world.release().
local function world(opts)
	opts = opts or {}
	local w = {
		clock = 1000, calls = {}, routes = {}, stored = opts.stored, saves = 0, prints = {}, held = {},
		google = { next = { true, GOOGLE_TOKEN }, calls = 0, outs = 0 },
	}
	local function http(method, url, headers, body, cb)
		local call = { method = method, url = url, headers = headers or {}, body = body }
		w.calls[#w.calls + 1] = call
		if w.hold then
			w.held[#w.held + 1] = function() w.answer(call, cb) end
			return
		end
		w.answer(call, cb)
	end
	function w.answer(call, cb)
		for _, r in ipairs(w.routes) do
			if r.match(call) then
				r.used = (r.used or 0) + 1
				local a = r.answers[math.min(r.used, #r.answers)]
				if a == "silence" then return end
				if a == "offline" then return cb(0, nil) end
				return cb(a.status, a.body)
			end
		end
		error("no route for " .. call.method .. " " .. call.url)
	end
	function w.release()
		local held = w.held
		w.held = {}
		for _, f in ipairs(held) do f() end
	end
	function w.route(match, ...) w.routes[#w.routes + 1] = { match = match, answers = { ... } } end
	function w.on(method, pattern, ...)
		w.route(function(c) return c.method == method and c.url:find(pattern, 1, true) ~= nil end, ...)
	end
	local ext = {
		sign_in = function(client, nonce, cb)
			w.google.calls = w.google.calls + 1
			w.google.last_client, w.google.last_nonce = client, nonce
			local a = w.google.next
			if a == "silence" then return end
			if type(a) == "function" then return a(cb) end
			cb(nil, a[1], a[2])
		end,
		sign_out = function(cb)
			w.google.outs = w.google.outs + 1
			cb(nil, true)
		end,
	}
	w.storage = {
		load = function() return w.stored end,
		save = function(t) w.saves = w.saves + 1; w.stored = (next(t) ~= nil) and t or nil end,
	}
	if opts.no_signin then ext = nil end
	w.p = android.new({ http = http, signin = ext, storage = w.storage, json = json, config = CONFIG,
		now = function() return w.clock end })
	-- runs everything that was asked (the provider starts its calls from tick), moving the clock a little
	function w.pump(seconds)
		w.clock = w.clock + (seconds or 0)
		w.p.tick(w.clock)
	end
	-- the usual three answers of a sign-in
	function w.standard()
		w.on("POST", "accounts:signInWithIdp", idp_ok())
		w.on("POST", "accounts:lookup", lookup_ok())
	end
	return w
end

local function body_of(call) return json.decode(call.body) end

local function find_call(w, method, pattern)
	for _, c in ipairs(w.calls) do
		if c.method == method and c.url:find(pattern, 1, true) then return c end
	end
end

local function count_calls(w, method, pattern)
	local n = 0
	for _, c in ipairs(w.calls) do
		if c.method == method and c.url:find(pattern, 1, true) then n = n + 1 end
	end
	return n
end

local function sign_in(w)
	local res
	w.p.sign_in_google(function(ok, why, user) res = { ok = ok, why = why, user = user } end)
	w.pump()
	return res
end

-- does any text anywhere in `v` contain `needle`?
local function contains(v, needle)
	if type(v) == "string" then return v:find(needle, 1, true) ~= nil end
	if type(v) ~= "table" then return false end
	for k, x in pairs(v) do -- order-free: any hit
		if contains(k, needle) or contains(x, needle) then return true end
	end
	return false
end

local function with_prints(w, fn)
	local saved = print
	print = function(...)
		local parts = {}
		for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
		w.prints[#w.prints + 1] = table.concat(parts, " ")
	end
	local ok, err = pcall(fn)
	print = saved
	if not ok then error(err, 0) end
end

describe("auth_android: the provider", function()
	it("is available only with the extension, the config and a JSON library, and offers Google alone", function()
		local w = world()
		assert_true(w.p.available())
		assert_same(w.p.methods, { google = true })
		assert_false(world({ no_signin = true }).p.available(), "no extension (a desktop run): not available")
		local empty = android.new({ http = function() end, signin = {}, storage = w.storage, json = json,
			config = { apiKey = "", projectId = "p", webClientId = "c" } })
		assert_false(empty.available(), "no api key: not available")
	end)

	it("keeps the project identifiers of the web page", function()
		local f = assert(io.open("web/auth_config.js", "rb"))
		local js = f:read("*a")
		f:close()
		local cfg = require("client.services.auth_android_config")
		assert_true(js:find('apiKey: "' .. cfg.apiKey .. '"', 1, true) ~= nil, "apiKey differs from web/auth_config.js")
		assert_true(js:find('projectId: "' .. cfg.projectId .. '"', 1, true) ~= nil, "projectId differs")
		assert_true(js:find('googleClientId: "' .. cfg.webClientId .. '"', 1, true) ~= nil, "the web OAuth client differs")
	end)

	it("starts nothing before tick: every call of the network and of Google starts from tick", function()
		local w = world()
		w.standard()
		local res
		w.p.sign_in_google(function(ok) res = ok end)
		assert_eq(#w.calls, 0)
		assert_eq(w.google.calls, 0)
		assert_eq(res, nil)
		w.pump()
		assert_eq(w.google.calls, 1)
		assert_true(res)
	end)
end)

describe("auth_android: sign-in", function()
	it("asks Google with the web client, trades the ID token for a session and stores no ID token", function()
		local w = world()
		w.standard()
		with_prints(w, function()
			local res = sign_in(w)
			assert_true(res.ok, tostring(res.why))
			assert_eq(res.user.uid, "uid1")
			assert_eq(res.user.kind, "google")
			assert_eq(res.user.email, "anna@gmail.com")
			assert_true(res.user.email_verified)
			assert_true(res.user.google_linked)
			assert_eq(res.user.name, "Anna")
		end)
		assert_eq(w.google.last_client, CONFIG.webClientId)
		assert_eq(w.google.last_nonce, nil)
		local idp = find_call(w, "POST", "https://identitytoolkit.googleapis.com/v1/accounts:signInWithIdp?key=" .. API_KEY)
		assert_true(idp ~= nil, "signInWithIdp")
		assert_eq(idp.headers["Content-Type"], "application/json")
		assert_same(body_of(idp), {
			postBody = "id_token=" .. GOOGLE_TOKEN .. "&providerId=google.com", requestUri = "http://localhost",
			returnSecureToken = true, returnIdpCredential = true,
		})
		local look = find_call(w, "POST", "accounts:lookup?key=" .. API_KEY)
		assert_same(body_of(look), { idToken = ID_1 })
		-- what the phone keeps: the uid, the refresh token, the public fields, the time; never an ID token
		assert_eq(w.stored.uid, "uid1")
		assert_eq(w.stored.refresh_token, REFRESH_1)
		assert_eq(w.stored.signed_at, 1000)
		assert_eq(w.stored.user.email, "anna@gmail.com")
		assert_false(contains(w.stored, ID_1), "the ID token is never stored")
		assert_false(contains(w.stored, GOOGLE_TOKEN), "nor the Google token")
		for _, line in ipairs(w.prints) do
			assert_false(line:find(ID_1, 1, true) or line:find(REFRESH_1, 1, true) or line:find(GOOGLE_TOKEN, 1, true), "a token in the log")
		end
	end)

	it("takes the account's fields like the site does: a web ID account with Google linked is a 'password' account", function()
		local w = world()
		w.on("POST", "accounts:signInWithIdp", idp_ok("uid7"))
		w.on("POST", "accounts:lookup", lookup_ok("uid7", { { providerId = "password" }, { providerId = "google.com", email = "me@gmail.com" } },
			"anna_7@id.glow.invalid"))
		local res = sign_in(w)
		assert_true(res.ok)
		assert_eq(res.user.kind, "password")
		assert_eq(res.user.id, "anna_7")
		assert_true(res.user.google_linked)
		assert_eq(res.user.google_email, "me@gmail.com")
	end)

	it("still signs in when accounts:lookup fails: the fields of the sign-in answer are used", function()
		local w = world()
		w.on("POST", "accounts:signInWithIdp", idp_ok())
		w.on("POST", "accounts:lookup", "offline")
		local res = sign_in(w)
		assert_true(res.ok)
		assert_eq(res.user.uid, "uid1")
		assert_eq(res.user.kind, "google")
		assert_eq(w.stored.uid, "uid1")
	end)

	it("names what Google's chooser says: cancelled, no_credential, offline, error", function()
		local cases = { { "cancelled", "cancelled" }, { "no_credential", "no_credential" }, { "offline", "offline" },
			{ "error", "error" }, { "something else", "error" } }
		for _, case in ipairs(cases) do
			local w = world()
			w.google.next = { false, case[1] }
			local res = sign_in(w)
			assert_false(res.ok)
			assert_eq(res.why, case[2], case[1])
			assert_eq(#w.calls, 0, "no Firebase call without a Google token")
			assert_eq(w.stored, nil)
		end
	end)

	it("says 'error' when the extension throws, and 'timeout' when the chooser never answers", function()
		local w = world()
		w.google.next = function() error("boom") end
		local res
		with_prints(w, function()
			w.p.sign_in_google(function(ok, why) res = { ok, why } end)
			w.pump()
		end)
		assert_same(res, { false, "error" })

		local w2 = world()
		w2.google.next = "silence"
		local res2
		w2.p.sign_in_google(function(ok, why) res2 = { ok, why } end)
		w2.pump()
		assert_eq(res2, nil, "still waiting for the player")
		w2.pump(android.SIGNIN_TIMEOUT - 1)
		assert_eq(res2, nil)
		w2.pump(10)
		assert_same(res2, { false, "timeout" })
	end)

	it("maps what Firebase says to the reason ids", function()
		local cases = {
			{ firebase_error(400, "OPERATION_NOT_ALLOWED : Google sign-in is disabled"), "not_enabled" },
			{ firebase_error(400, "TOO_MANY_ATTEMPTS_TRY_LATER"), "too_many" },
			{ firebase_error(400, "USER_DISABLED"), "no_user" },
			{ firebase_error(400, "INVALID_IDP_RESPONSE : bad token"), "error" },
			{ reply(200, { kind = "x", needConfirmation = true }), "error" },
			{ reply(503, "<html>"), "offline" },
			{ "offline", "offline" },
		}
		for _, case in ipairs(cases) do
			local w = world()
			w.on("POST", "accounts:signInWithIdp", case[1])
			local res = sign_in(w)
			assert_false(res.ok)
			assert_eq(res.why, case[2], tostring(case[1].body or case[1]))
			assert_eq(w.stored, nil, "nothing is stored after a failed sign-in")
		end
	end)

	it("gives up a call that never answers: 'timeout', and a late answer changes nothing", function()
		local w = world()
		w.on("POST", "accounts:signInWithIdp", "silence")
		local res
		w.p.sign_in_google(function(ok, why) res = { ok, why } end)
		w.pump()
		assert_eq(res, nil)
		w.pump(android.HTTP_TIMEOUT + 10)
		assert_same(res, { false, "timeout" })
		assert_eq(w.stored, nil)
	end)

	it("works through the auth service: the user, the bus and the methods", function()
		local w = world()
		w.standard()
		auth.set_provider(w.p)
		local got
		auth.sign_in_google(function(ok, why, u) got = { ok, why, u } end)
		w.pump()
		assert_true(got[1])
		assert_eq(auth.user().uid, "uid1")
		assert_true(auth.offered() and auth.available())
		assert_true(auth.has_method("google"))
		assert_false(auth.has_method("password"))
		-- the ID and password calls are not there: the service answers "unavailable"
		local pw
		auth.password_form("login", {}, function(ok, why) pw = { ok, why } end)
		assert_same(pw, { false, "unavailable" })
		auth.set_provider(nil)
	end)
end)

describe("auth_android: the session", function()
	local function stored_session(uid)
		return { v = 1, uid = uid or "uid1", refresh_token = REFRESH_1, signed_at = 400,
			user = { uid = uid or "uid1", kind = "google", email = "anna@gmail.com", email_verified = true, google_linked = true } }
	end

	it("restores from the phone without any network call, then renews the token at the first cloud call", function()
		local w = world({ stored = stored_session() })
		w.on("POST", "securetoken.googleapis.com/v1/token", refresh_ok())
		w.on("GET", "/documents/saves/uid1", reply(404, { error = { code = 404, status = "NOT_FOUND" } }))
		local res
		w.p.restore(function(ok, why, user) res = { ok = ok, why = why, user = user } end)
		assert_true(res.ok)
		assert_eq(res.user.uid, "uid1")
		assert_eq(res.user.email, "anna@gmail.com")
		w.pump()
		assert_eq(#w.calls, 0, "restore needs no network")
		local doc = "init"
		w.p.cloud_get(function(ok, why, d) doc = ok and d end)
		w.pump()
		assert_eq(doc, nil)
		local refresh = find_call(w, "POST", "https://securetoken.googleapis.com/v1/token?key=" .. API_KEY)
		assert_eq(refresh.body, "grant_type=refresh_token&refresh_token=" .. REFRESH_1)
		assert_eq(refresh.headers["Content-Type"], "application/x-www-form-urlencoded")
		local get = find_call(w, "GET", "/documents/saves/uid1")
		assert_eq(get.headers["Authorization"], "Bearer " .. ID_2, "the renewed token is used")
		assert_eq(w.stored.refresh_token, REFRESH_2, "the new refresh token is kept")
		assert_false(contains(w.stored, ID_2))
	end)

	it("restores nobody when nothing is stored (or the file is damaged)", function()
		for _, stored in ipairs({ false, { uid = "u" }, { uid = "", refresh_token = "r" }, { refresh_token = "r" } }) do
			local w = world({ stored = stored or nil })
			local res
			w.p.restore(function(ok, why, user) res = { ok, why, user } end)
			assert_true(res[1])
			assert_eq(res[3], nil)
		end
	end)

	it("renews the token a little before it ends, not on every call", function()
		local w = world()
		w.standard()
		w.on("POST", "securetoken.googleapis.com", refresh_ok())
		w.on("GET", "/documents/saves/uid1", reply(404, ""))
		sign_in(w)
		local function get() local r; w.p.cloud_get(function(ok) r = ok end); w.pump(); return r end
		assert_true(get())
		assert_eq(count_calls(w, "POST", "securetoken"), 0, "the sign-in token is fresh")
		w.clock = w.clock + 3600 - android.REFRESH_MARGIN + 5 -- inside the margin
		assert_true(get())
		assert_eq(count_calls(w, "POST", "securetoken"), 1)
		assert_true(get())
		assert_eq(count_calls(w, "POST", "securetoken"), 1, "the renewed token is good for an hour again")
	end)

	it("renews the token once on a 401 and asks again", function()
		local w = world()
		w.standard()
		w.on("POST", "securetoken.googleapis.com", refresh_ok())
		w.on("GET", "/documents/saves/uid1", reply(401, { error = { code = 401, status = "UNAUTHENTICATED" } }),
			reply(200, { fields = { code = { stringValue = "GLOW1-abc" } } }))
		sign_in(w)
		local res
		w.p.cloud_get(function(ok, why, d) res = { ok = ok, why = why, doc = d } end)
		w.pump()
		assert_true(res.ok, tostring(res.why))
		assert_eq(res.doc.code, "GLOW1-abc")
		assert_eq(count_calls(w, "POST", "securetoken"), 1)
		assert_eq(count_calls(w, "GET", "/documents/saves/uid1"), 2)
		local gets = {}
		for _, c in ipairs(w.calls) do if c.method == "GET" then gets[#gets + 1] = c.headers["Authorization"] end end
		assert_same(gets, { "Bearer " .. ID_1, "Bearer " .. ID_2 })
	end)

	it("does not ask a third time when the 401 comes again: 'no_user'", function()
		local w = world()
		w.standard()
		w.on("POST", "securetoken.googleapis.com", refresh_ok())
		w.on("GET", "/documents/saves/uid1", reply(401, { error = { status = "UNAUTHENTICATED" } }))
		sign_in(w)
		local res
		w.p.cloud_get(function(ok, why) res = { ok, why } end)
		w.pump()
		assert_same(res, { false, "no_user" })
		assert_eq(count_calls(w, "GET", "/documents/saves/uid1"), 2)
	end)

	it("erases the stored session when Firebase says it is over, but not when the network is down", function()
		for _, code in ipairs({ "INVALID_REFRESH_TOKEN", "TOKEN_EXPIRED", "USER_DISABLED", "USER_NOT_FOUND" }) do
			local w = world({ stored = stored_session() })
			w.on("POST", "securetoken.googleapis.com", firebase_error(400, code))
			w.p.restore(function() end)
			local res
			w.p.cloud_get(function(ok, why) res = { ok, why } end)
			w.pump()
			assert_same(res, { false, "no_user" }, code)
			assert_eq(w.stored, nil, code .. ": the session is gone")
			w.p.cloud_get(function(ok, why) res = { ok, why } end)
			w.pump()
			assert_same(res, { false, "no_user" })
		end
		for _, down in ipairs({ "offline", reply(503, "x"), reply(500, firebase_error(500, "INTERNAL").body) }) do
			local w = world({ stored = stored_session() })
			w.on("POST", "securetoken.googleapis.com", down)
			w.p.restore(function() end)
			local res
			w.p.cloud_get(function(ok, why) res = { ok, why } end)
			w.pump()
			assert_false(res[1])
			assert_true(res[2] == "offline" or res[2] == "error", tostring(res[2]))
			assert_true(w.stored ~= nil and w.stored.refresh_token == REFRESH_1, "a bad moment does not sign the player out")
		end
	end)

	it("refuses a token that belongs to another account", function()
		local w = world({ stored = stored_session() })
		w.on("POST", "securetoken.googleapis.com", refresh_ok("someone-else"))
		w.p.restore(function() end)
		local res
		w.p.cloud_get(function(ok, why) res = { ok, why } end)
		w.pump()
		assert_same(res, { false, "no_user" })
		assert_eq(w.stored, nil)
	end)

	it("signs out at once, with no network, and forgets everything on the phone", function()
		local w = world()
		w.standard()
		sign_in(w)
		assert_true(w.stored ~= nil)
		local calls_before = #w.calls
		local res
		w.p.sign_out(function(ok, why) res = { ok, why } end)
		assert_same(res, { true, nil }, "answered before any network")
		assert_eq(w.stored, nil)
		w.pump()
		assert_eq(#w.calls, calls_before, "no Firebase call to sign out")
		assert_eq(w.google.outs, 1, "the phone's own memory of the account is cleared")
		local after
		w.p.cloud_get(function(ok, why) after = { ok, why } end)
		w.pump()
		assert_same(after, { false, "no_user" })
		-- and a restart finds nobody
		local again
		w.p.restore(function(ok, _, user) again = { ok, user } end)
		assert_same(again, { true, nil })
	end)

	it("a sign-in the player abandoned and a sign-out in between does not bring the account back", function()
		local w = world()
		w.standard()
		w.google.next = "silence"
		local res
		w.p.sign_in_google(function(ok, why) res = { ok, why } end)
		w.pump()
		w.p.sign_out(function() end)
		-- the chooser answers late
		w.google.next = { true, GOOGLE_TOKEN }
		w.google.calls = 0
		w.pump(android.SIGNIN_TIMEOUT + 5)
		assert_same(res, { false, "timeout" })
		assert_eq(w.stored, nil)
	end)

	it("runs the cloud calls one after another behind a single renewal of the token", function()
		local w = world({ stored = stored_session() })
		w.on("POST", "securetoken.googleapis.com", refresh_ok())
		w.on("GET", "/documents/saves/uid1", reply(404, ""))
		w.on("DELETE", "/documents/saves/uid1", reply(200, "{}"))
		w.p.restore(function() end)
		w.hold = true
		local order = {}
		w.p.cloud_get(function() order[#order + 1] = "get" end)
		w.p.cloud_delete(function() order[#order + 1] = "delete" end)
		w.p.cloud_get(function() order[#order + 1] = "get2" end)
		w.pump()
		assert_eq(#w.calls, 1, "only the first call is on the wire")
		assert_eq(w.calls[1].method, "POST", "the renewal")
		for _ = 1, 8 do
			w.release()
			w.pump()
		end
		assert_same(order, { "get", "delete", "get2" })
		assert_eq(count_calls(w, "POST", "securetoken"), 1)
	end)
end)

describe("auth_android: the cloud save", function()
	local function signed_in()
		local w = world()
		w.standard()
		sign_in(w)
		w.calls = {}
		return w
	end

	it("reads saves/<uid> with the Bearer token: a 404 is 'no cloud save yet'", function()
		local w = signed_in()
		w.on("GET", "/documents/saves/uid1", reply(404, { error = { code = 404, status = "NOT_FOUND" } }))
		local res
		w.p.cloud_get(function(ok, why, d) res = { ok = ok, why = why, doc = d } end)
		w.pump()
		assert_true(res.ok)
		assert_eq(res.why, nil)
		assert_eq(res.doc, nil)
		local c = w.calls[1]
		assert_eq(c.url, "https://firestore.googleapis.com/v1/projects/proj-1/databases/(default)/documents/saves/uid1")
		assert_eq(c.headers["Authorization"], "Bearer " .. ID_1)
	end)

	it("reads what the site wrote: code, previous (the other fields are ignored)", function()
		local w = signed_in()
		w.on("GET", "/documents/saves/uid1", reply(200, { name = "projects/proj-1/databases/(default)/documents/saves/uid1",
			fields = { code = { stringValue = "GLOW1-abc_-9" }, previous = { stringValue = "GLOW1-old" }, v = { integerValue = "1" },
				updated = { timestampValue = "2026-12-10T05:00:00.123Z" } } }))
		local res
		w.p.cloud_get(function(ok, why, d) res = { ok = ok, doc = d } end)
		w.pump()
		assert_same(res.doc, { code = "GLOW1-abc_-9", previous = "GLOW1-old" })
		-- a save without previous, and one with an empty code (nothing to use)
		local w2 = signed_in()
		w2.on("GET", "/documents/saves/uid1", reply(200, { fields = { code = { stringValue = "GLOW1-x" }, v = { integerValue = "1" } } }))
		local r2
		w2.p.cloud_get(function(ok, why, d) r2 = d end)
		w2.pump()
		assert_same(r2, { code = "GLOW1-x" })
		local w3 = signed_in()
		w3.on("GET", "/documents/saves/uid1", reply(200, { fields = { code = { stringValue = "" } } }))
		local r3 = "unset"
		w3.p.cloud_get(function(ok, why, d) r3 = ok and d end)
		w3.pump()
		assert_eq(r3, nil)
	end)

	it("writes one commit the site can read: code, previous, v = 1 and the server's time", function()
		local w = signed_in()
		w.on("POST", "documents:commit", reply(200, { writeResults = { {} } }))
		local res
		w.p.cloud_put("GLOW1-new_code-1", "GLOW1-old", function(ok, why) res = { ok, why } end)
		w.pump()
		assert_same(res, { true, nil })
		local c = w.calls[1]
		assert_eq(c.url, "https://firestore.googleapis.com/v1/projects/proj-1/databases/(default)/documents:commit")
		assert_eq(c.headers["Authorization"], "Bearer " .. ID_1)
		assert_eq(c.headers["Content-Type"], "application/json")
		assert_same(body_of(c), { writes = { {
			update = { name = "projects/proj-1/databases/(default)/documents/saves/uid1", fields = {
				code = { stringValue = "GLOW1-new_code-1" }, previous = { stringValue = "GLOW1-old" }, v = { integerValue = "1" },
			} },
			updateTransforms = { { fieldPath = "updated", setToServerValue = "REQUEST_TIME" } },
		} } })
		-- only the fields firestore.rules allow
		local fields = body_of(c).writes[1].update.fields
		for k in pairs(fields) do -- order-free: a membership check
			assert_true(k == "code" or k == "previous" or k == "v" or k == "updated", "field " .. k .. " is not allowed by the rules")
		end
	end)

	it("leaves previous out when there is none (a full replace drops the old one, as on the site)", function()
		local w = signed_in()
		w.on("POST", "documents:commit", reply(200, "{}"))
		w.p.cloud_put("GLOW1-a", nil, function() end)
		w.p.cloud_put("GLOW1-b", "", function() end)
		w.pump()
		local f1, f2 = body_of(w.calls[1]).writes[1].update.fields, body_of(w.calls[2]).writes[1].update.fields
		assert_eq(f1.previous, nil)
		assert_eq(f2.previous, nil)
		assert_eq(f1.v.integerValue, "1")
	end)

	it("refuses a code the rules would refuse, without a network call", function()
		local w = signed_in()
		for _, bad in ipairs({ "", "has space", "bad/slash", "ünï", string.rep("a", android.MAX_CODE + 1) }) do
			local res
			w.p.cloud_put(bad, nil, function(ok, why) res = { ok, why } end)
			assert_same(res, { false, "error" })
		end
		local res
		w.p.cloud_put("GLOW1-a", "no good", function(ok, why) res = { ok, why } end)
		assert_same(res, { false, "error" })
		w.pump()
		assert_eq(#w.calls, 0)
	end)

	it("deletes saves/<uid>; a missing document is fine", function()
		local w = signed_in()
		w.on("DELETE", "/documents/saves/uid1", reply(200, "{}"), reply(404, "{}"))
		local a, b
		w.p.cloud_delete(function(ok, why) a = { ok, why } end)
		w.pump()
		w.p.cloud_delete(function(ok, why) b = { ok, why } end)
		w.pump()
		assert_same(a, { true, nil })
		assert_same(b, { true, nil })
		assert_eq(w.calls[1].url, "https://firestore.googleapis.com/v1/projects/proj-1/databases/(default)/documents/saves/uid1")
		assert_eq(w.calls[1].headers["Authorization"], "Bearer " .. ID_1)
	end)

	it("names every failure: offline, timeout, denied, too_many, error", function()
		local cases = {
			{ "offline", "offline" },
			{ "silence", "timeout" },
			{ reply(403, { error = { code = 403, status = "PERMISSION_DENIED" } }), "denied" },
			{ reply(429, { error = { code = 429, status = "RESOURCE_EXHAUSTED" } }), "too_many" },
			{ reply(503, { error = { code = 503, status = "UNAVAILABLE" } }), "offline" },
			{ reply(504, { error = { code = 504, status = "DEADLINE_EXCEEDED" } }), "timeout" },
			{ reply(500, { error = { code = 500, status = "INTERNAL" } }), "error" },
			{ reply(200, "this is not json"), nil },
		}
		for _, case in ipairs(cases) do
			local w = signed_in()
			w.on("GET", "/documents/saves/uid1", case[1])
			local res
			w.p.cloud_get(function(ok, why, d) res = { ok = ok, why = why, doc = d } end)
			w.pump()
			if case[1] == "silence" then w.pump(android.HTTP_TIMEOUT + 10) end
			if case[2] then
				assert_false(res.ok, tostring(case[2]))
				assert_eq(res.why, case[2])
			else
				assert_true(res.ok, "an answer that says nothing is 'no save'")
				assert_eq(res.doc, nil)
			end
		end
	end)

	it("answers 'no_user' without a network call when nobody is signed in", function()
		local w = world()
		local res
		w.p.cloud_get(function(ok, why) res = { ok, why } end)
		w.p.cloud_put("GLOW1-a", nil, function() end)
		w.pump()
		assert_same(res, { false, "no_user" })
		assert_eq(#w.calls, 0)
	end)
end)

describe("auth_android: refresh (the user's public fields)", function()
	it("asks accounts:lookup and keeps the new fields", function()
		local w = world()
		w.standard()
		sign_in(w)
		w.routes = {}
		w.on("POST", "accounts:lookup", lookup_ok("uid1", { { providerId = "google.com", email = "anna@gmail.com" } }, "new@gmail.com"))
		local res
		w.p.refresh(function(ok, why, user) res = { ok = ok, why = why, user = user } end)
		w.pump()
		assert_true(res.ok)
		assert_eq(res.user.email, "new@gmail.com")
		assert_eq(w.stored.user.email, "new@gmail.com")
	end)
end)

describe("auth_android: deleting the account", function()
	local function signed_in(w)
		w.standard()
		sign_in(w)
		w.calls = {}
	end

	local function delete(w)
		local res
		w.p.delete_account(function(ok, why) res = { ok, why } end)
		w.pump()
		return res
	end

	it("deletes the save, then the account, then forgets the session", function()
		local w = world()
		signed_in(w)
		w.on("DELETE", "/documents/saves/uid1", reply(200, "{}"))
		w.on("POST", "accounts:delete", reply(200, { kind = "identitytoolkit#DeleteAccountResponse" }))
		assert_same(delete(w), { true, nil })
		assert_eq(#w.calls, 2)
		assert_eq(w.calls[1].method, "DELETE")
		assert_true(w.calls[1].url:find("/documents/saves/uid1", 1, true) ~= nil)
		assert_true(w.calls[2].url:find("accounts:delete?key=" .. API_KEY, 1, true) ~= nil)
		assert_same(body_of(w.calls[2]), { idToken = ID_1 })
		assert_eq(w.stored, nil)
		assert_eq(w.google.outs, 1)
		w.p.cloud_get(function() end)
	end)

	it("asks for a recent sign-in BEFORE it touches the save: a cancelled chooser leaves everything as it was", function()
		local w = world()
		signed_in(w)
		w.clock = w.clock + android.RECENT + 60 -- the sign-in is old
		w.google.next = { false, "cancelled" }
		assert_same(delete(w), { false, "need_recent_login" })
		assert_eq(#w.calls, 0, "neither the save nor the account was touched")
		assert_true(w.stored ~= nil)
	end)

	it("with an old sign-in picks the account again, then deletes", function()
		local w = world()
		signed_in(w)
		w.clock = w.clock + android.RECENT + 60
		w.google.calls = 0
		w.routes = {}
		w.on("POST", "accounts:signInWithIdp", reply(200, { idToken = ID_2, refreshToken = REFRESH_2, localId = "uid1", expiresIn = "3600" }))
		w.on("POST", "accounts:lookup", lookup_ok())
		w.on("DELETE", "/documents/saves/uid1", reply(200, "{}"))
		w.on("POST", "accounts:delete", reply(200, "{}"))
		assert_same(delete(w), { true, nil })
		assert_eq(w.google.calls, 1)
		local del = find_call(w, "POST", "accounts:delete")
		assert_same(body_of(del), { idToken = ID_2 }, "the fresh token deletes the account")
		assert_eq(w.stored, nil)
	end)

	it("another Google account in the chooser is not the player's account: need_recent_login, session untouched", function()
		local w = world()
		signed_in(w)
		w.clock = w.clock + android.RECENT + 60
		w.routes = {}
		w.on("POST", "accounts:signInWithIdp", reply(200, { idToken = "OTHER.ID", refreshToken = "OTHER-REFRESH", localId = "uid-other", expiresIn = "3600" }))
		w.on("POST", "accounts:lookup", lookup_ok("uid-other"))
		assert_same(delete(w), { false, "need_recent_login" })
		assert_eq(find_call(w, "DELETE", "/documents"), nil)
		assert_eq(w.stored.uid, "uid1")
		assert_eq(w.stored.refresh_token, REFRESH_1)
	end)

	it("answers need_recent_login when Firebase says CREDENTIAL_TOO_OLD_LOGIN_AGAIN and the chooser is cancelled", function()
		local w = world()
		signed_in(w)
		w.on("DELETE", "/documents/saves/uid1", reply(200, "{}"))
		w.on("POST", "accounts:delete", firebase_error(400, "CREDENTIAL_TOO_OLD_LOGIN_AGAIN"))
		w.google.next = { false, "cancelled" }
		assert_same(delete(w), { false, "need_recent_login" })
		assert_eq(w.stored.uid, "uid1", "the account is still there")
	end)

	it("answers need_recent_login for CREDENTIAL_TOO_OLD_LOGIN_AGAIN when the second try says it again", function()
		local w = world()
		signed_in(w)
		w.routes = {}
		w.on("DELETE", "/documents/saves/uid1", reply(200, "{}"))
		w.on("POST", "accounts:delete", firebase_error(400, "CREDENTIAL_TOO_OLD_LOGIN_AGAIN"))
		w.on("POST", "accounts:signInWithIdp", reply(200, { idToken = ID_2, refreshToken = REFRESH_2, localId = "uid1", expiresIn = "3600" }))
		w.on("POST", "accounts:lookup", lookup_ok())
		assert_same(delete(w), { false, "need_recent_login" })
		assert_eq(count_calls(w, "POST", "accounts:delete"), 2, "one repeat after signing in again, not more")
		assert_eq(w.stored.uid, "uid1")
	end)

	it("signs in again and carries on when the first try is refused as too old (the clock of the phone was wrong)", function()
		local w = world()
		signed_in(w)
		w.routes = {}
		w.on("DELETE", "/documents/saves/uid1", reply(200, "{}"))
		w.on("POST", "accounts:delete", firebase_error(400, "CREDENTIAL_TOO_OLD_LOGIN_AGAIN"), reply(200, "{}"))
		w.on("POST", "accounts:signInWithIdp", reply(200, { idToken = ID_2, refreshToken = REFRESH_2, localId = "uid1", expiresIn = "3600" }))
		w.on("POST", "accounts:lookup", lookup_ok())
		assert_same(delete(w), { true, nil })
		assert_eq(w.stored, nil)
	end)

	it("names a TOKEN_EXPIRED that survives a renewal need_recent_login too", function()
		local w = world()
		signed_in(w)
		w.on("DELETE", "/documents/saves/uid1", reply(200, "{}"))
		w.on("POST", "securetoken.googleapis.com", refresh_ok())
		w.on("POST", "accounts:delete", firebase_error(400, "TOKEN_EXPIRED"))
		w.google.next = { false, "cancelled" }
		assert_same(delete(w), { false, "need_recent_login" })
	end)

	it("keeps the session when the network fails, and says so", function()
		local w = world()
		signed_in(w)
		w.on("DELETE", "/documents/saves/uid1", "offline")
		assert_same(delete(w), { false, "offline" })
		assert_eq(w.stored.uid, "uid1")
		local w2 = world()
		assert_same(delete(w2), { false, "no_user" })
	end)
end)
