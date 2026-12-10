-- Android provider: Sign in with Google (the native extension native/glow_signin, Android Credential Manager) and the
-- same Firebase project as the web site (glow-dcd7e), over the REST APIs with Defold's http.request:
--   * sign-in:  the Google ID token -> identitytoolkit accounts:signInWithIdp -> a Firebase ID token + refresh token + uid;
--   * session:  securetoken.googleapis.com refreshes the ID token (a few minutes before it expires, and once on a 401);
--   * cloud:    Firestore documents saves/<uid> with fields code, previous, v = 1, updated (what web/glow_auth.js writes
--               and reads, so the app and the site read each other's saves);
--   * delete:   the save, then accounts:delete (a sign-in older than five minutes is repeated first: Google's account
--               chooser opens again, then the deletion goes on).
-- Only Google is offered (provider.methods = {google = true}): no ID and password, no e-mail link, no "forgot password".
--
-- Where the work runs: every network call and every call of the extension is STARTED from tick() (client/services/auth.lua
-- gets it from main/app.script, a script that lives as long as the game), never from the script that asked. A reply is
-- delivered to the script that started the call, and a window's script may be gone by then: the reply would be lost and the
-- sign-in or the cloud sync would hang. Every call has a deadline, so a call that never answers becomes "timeout".
-- The operations of a session run one after another (a queue), behind a single token refresh.
--
-- What is stored on the phone (sys.save_file "GLOW" / "auth_android", the app's private folder): the uid, the refresh
-- token, the account's public fields and the time of the last sign-in. The ID token lives in memory only. Nothing secret is
-- ever printed.
--
--   local p = require("client.services.auth_android").new({
--       http = fn(method, url, headers, body, cb(status, text)),   -- default: http.request
--       signin = {sign_in = fn(client_id, nonce, cb(self, ok, token_or_reason)), sign_out = fn(cb(self, ok))},
--       storage = {load = fn() -> table | nil, save = fn(table)},    -- default: sys.load / sys.save
--       now = fn() -> seconds, json = {encode, decode}, config = {apiKey, projectId, webClientId} })

local platform = require("client.platform")

local M = {}

M.HTTP_TIMEOUT = 30        -- seconds: a network call that takes longer is "timeout" (the sync retries later)
M.SIGNIN_TIMEOUT = 600     -- the account chooser may stay open for ten minutes
M.REFRESH_MARGIN = 120     -- the ID token is renewed this many seconds before it expires
M.RECENT = 240             -- deleting an account wants a sign-in from the last five minutes (Firebase); a little less is safe
M.MAX_CODE = 200000        -- as web/glow_auth.js and firestore.rules

local IDP_URL = "https://identitytoolkit.googleapis.com/v1/accounts:signInWithIdp?key="
local LOOKUP_URL = "https://identitytoolkit.googleapis.com/v1/accounts:lookup?key="
local DELETE_URL = "https://identitytoolkit.googleapis.com/v1/accounts:delete?key="
local REFRESH_URL = "https://securetoken.googleapis.com/v1/token?key="
local FIRESTORE = "https://firestore.googleapis.com/v1/"
local ID_DOMAIN = "id.glow.invalid" -- as client/services/auth.lua (not required here: no cycle, no state)

-- Firebase says the refresh token (so the session) is over: the stored session is erased. Anything else (a network
-- error, a 5xx) is not: the next start or the next call tries again.
local DEFINITIVE = {
	TOKEN_EXPIRED = true, USER_DISABLED = true, USER_NOT_FOUND = true, INVALID_REFRESH_TOKEN = true,
	INVALID_GRANT_TYPE = true, MISSING_REFRESH_TOKEN = true, INVALID_REFRESH_TOKEN_OR_GRANT = true,
}

local function urlencode(s)
	return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function is_synthetic(email)
	return type(email) == "string" and email:sub(-#ID_DOMAIN - 1) == "@" .. ID_DOMAIN
end

-- The stable reason ids of client/services/auth.lua for what the Google chooser says.
local function signin_reason(r)
	if r == "cancelled" or r == "no_credential" or r == "offline" or r == "timeout" then return r end
	return "error"
end

-- A Firebase / Google error body -> its code ("CREDENTIAL_TOO_OLD_LOGIN_AGAIN", "PERMISSION_DENIED", ...).
local function error_code(decode, text)
	local t = decode(text)
	local e = type(t) == "table" and t.error
	if type(e) ~= "table" then return nil end
	local m = type(e.message) == "string" and (e.message:match("^([%u%d_]+)%s*:") or e.message:match("^([%u%d_]+)$")) or nil
	return m or (type(e.status) == "string" and e.status or nil)
end

-- an HTTP answer that is not a success -> the reason id
local function reason_for(status, code)
	code = code or ""
	if code == "CREDENTIAL_TOO_OLD_LOGIN_AGAIN" then return "need_recent_login" end
	if code == "PERMISSION_DENIED" or status == 403 then return "denied" end
	if status == 401 or code == "UNAUTHENTICATED" or code == "INVALID_ID_TOKEN" or code == "TOKEN_EXPIRED"
		or code == "USER_DISABLED" or code == "USER_NOT_FOUND" then return "no_user" end
	if status == 429 or code == "TOO_MANY_ATTEMPTS_TRY_LATER" or code == "RESOURCE_EXHAUSTED" then return "too_many" end
	if code == "OPERATION_NOT_ALLOWED" then return "not_enabled" end
	if status == 503 or code == "UNAVAILABLE" then return "offline" end
	if status == 504 or code == "DEADLINE_EXCEEDED" then return "timeout" end
	return "error"
end

-- The account's public fields from an accounts:lookup user (the same fields as userFields() in web/glow_auth.js, so a web
-- ID account with Google linked looks the same in the app).
local function user_from_lookup(u)
	if type(u) ~= "table" or type(u.localId) ~= "string" or u.localId == "" then return nil end
	local providers, google_email = {}, nil
	for _, info in ipairs(type(u.providerUserInfo) == "table" and u.providerUserInfo or {}) do
		if type(info) == "table" and type(info.providerId) == "string" then
			providers[info.providerId] = true
			if info.providerId == "google.com" and type(info.email) == "string" and info.email ~= "" then google_email = info.email end
		end
	end
	local email = type(u.email) == "string" and u.email or ""
	local function opt(v) if type(v) ~= "string" or v == "" then return nil end return v end
	return {
		uid = u.localId,
		kind = providers.password and "password" or "google",
		id = is_synthetic(email) and email:sub(1, #email - #ID_DOMAIN - 1) or nil,
		email = opt(email),
		email_verified = u.emailVerified == true,
		google_linked = providers["google.com"] == true,
		name = opt(u.displayName),
		google_email = google_email,
	}
end

local function copy(t)
	if type(t) ~= "table" then return t end
	local c = {}
	for k, v in pairs(t) do c[k] = v end -- order-free: a plain copy
	return c
end

function M.new(opts)
	opts = opts or {}
	local config = opts.config or require("client.services.auth_android_config")
	local now = opts.now or platform.now
	local json = opts.json or rawget(_G, "json")

	local function encode(t) return json.encode(t) end
	local function decode(text)
		if type(text) ~= "string" or text == "" then return nil end
		local ok, t = pcall(json.decode, text)
		return ok and t or nil
	end

	local http_send = opts.http or function(method, url, headers, body, cb)
		http.request(url, method, function(_, _, response)
			if type(response) ~= "table" or response.error or not response.status or response.status < 100 then return cb(0, nil) end
			cb(response.status, response.response)
		end, headers, body, { timeout = M.HTTP_TIMEOUT })
	end
	local function signin() return opts.signin or rawget(_G, "glow_signin") end
	local storage = opts.storage or {
		load = function()
			local path = sys.get_save_file("GLOW", "auth_android")
			local t = sys.load(path)
			if type(t) == "table" and next(t) ~= nil then return t end
			return nil
		end,
		save = function(t) return sys.save(sys.get_save_file("GLOW", "auth_android"), t) end,
	}

	local p = { name = "android", methods = { google = true }, tick_interval = 0.05 }
	-- the session: uid, refresh token (stored), ID token + its end (memory), the account's fields, the last sign-in's time
	local s = { uid = nil, refresh = nil, id_token = nil, expires = 0, user = nil, signed_at = nil, gen = 0 }
	local todo, pend, next_id = {}, {}, 1
	local queue, running = {}, false

	function p.available()
		return type(config.apiKey) == "string" and config.apiKey ~= "" and type(config.projectId) == "string" and config.projectId ~= ""
			and type(config.webClientId) == "string" and config.webClientId ~= "" and signin() ~= nil and json ~= nil
	end

	-- session ------------------------------------------------------------------------------------------------------

	local function save_state()
		if not s.uid or not s.refresh then return end
		local ok, err = pcall(storage.save, { v = 1, uid = s.uid, refresh_token = s.refresh, user = s.user, signed_at = s.signed_at })
		if not ok then print("WARNING: auth_android: the session could not be stored: " .. tostring(err)) end
	end

	-- nobody is signed in any more: memory and storage are cleared
	local function clear_session()
		s.uid, s.refresh, s.id_token, s.expires, s.user, s.signed_at = nil, nil, nil, 0, nil, nil
		s.gen = s.gen + 1
		pcall(storage.save, {})
	end

	-- the calls that start from tick ------------------------------------------------------------------------------

	local function settle(id, ...)
		local e = pend[id]
		if not e then return end -- timed out already, or unknown: a late answer is ignored
		pend[id] = nil
		e.cb(...)
	end

	-- cb(status, text, why): why = "offline" (no answer from the network) | "timeout" (the deadline) | "error"
	local function request(method, url, headers, body, cb)
		todo[#todo + 1] = function()
			local id = next_id
			next_id = id + 1
			pend[id] = { deadline = now() + M.HTTP_TIMEOUT + 5, cb = cb, late = function() cb(nil, nil, "timeout") end }
			local ok, err = pcall(http_send, method, url, headers, body, function(status, text)
				if not status or status == 0 then return settle(id, nil, nil, "offline") end
				settle(id, status, text)
			end)
			if not ok then
				print("WARNING: auth_android: " .. method .. " failed to start: " .. tostring(err))
				settle(id, nil, nil, "error")
			end
		end
	end

	-- cb(ok, data): data = the ID token or a reason (sign_in), nothing (sign_out)
	local function native(kind, timeout, cb)
		todo[#todo + 1] = function()
			local id = next_id
			next_id = id + 1
			pend[id] = { deadline = now() + timeout, cb = cb, late = function() cb(false, "timeout") end }
			local ok, err = pcall(function()
				local ext = signin()
				if kind == "sign_in" then
					ext.sign_in(config.webClientId, nil, function(_, good, data) settle(id, good == true, data) end)
				else
					ext.sign_out(function(_, good) settle(id, good == true, nil) end)
				end
			end)
			if not ok then
				print("WARNING: auth_android: " .. kind .. " failed to start: " .. tostring(err))
				settle(id, false, "error")
			end
		end
	end

	-- Called by auth.tick: starts what was asked and gives up what took too long.
	function p.tick(t)
		while #todo > 0 do
			local batch = todo
			todo = {}
			for _, fn in ipairs(batch) do fn() end
		end
		if next(pend) == nil then return end
		t = t or now()
		local late = {}
		for id, e in pairs(pend) do -- order-free: collected, then sorted
			if t > e.deadline then late[#late + 1] = id end
		end
		table.sort(late)
		for _, id in ipairs(late) do
			local e = pend[id]
			if e then
				pend[id] = nil
				e.late()
			end
		end
	end

	function p.pending_count()
		local n = #todo
		for _ in pairs(pend) do n = n + 1 end
		return n + #queue + (running and 1 or 0)
	end

	-- one operation of the session at a time -----------------------------------------------------------------------

	local pump
	pump = function()
		if running then return end
		local job = table.remove(queue, 1)
		if not job then return end
		running = true
		job(function()
			running = false
			pump()
		end)
	end
	local function enqueue(job)
		queue[#queue + 1] = job
		pump()
	end

	local function json_headers() return { ["Content-Type"] = "application/json" } end

	-- cb(ok, reason): the ID token in memory is valid for a while longer, or it was renewed
	local function refresh_token(cb)
		if not s.uid or not s.refresh then return cb(false, "no_user") end
		local gen = s.gen
		local body = "grant_type=refresh_token&refresh_token=" .. urlencode(s.refresh)
		request("POST", REFRESH_URL .. urlencode(config.apiKey), { ["Content-Type"] = "application/x-www-form-urlencoded" }, body,
			function(status, text, why)
				if why then return cb(false, why) end
				if s.gen ~= gen then return cb(false, "no_user") end -- signed out (or in again) while the answer was on its way
				if status == 200 then
					local t = decode(text)
					if type(t) == "table" and type(t.id_token) == "string" and t.id_token ~= "" and type(t.refresh_token) == "string" then
						if t.user_id ~= nil and t.user_id ~= s.uid then
							clear_session() -- the token belongs to somebody else: this session is not valid
							return cb(false, "no_user")
						end
						s.id_token, s.refresh = t.id_token, t.refresh_token
						s.expires = now() + (tonumber(t.expires_in) or 3600)
						save_state()
						return cb(true)
					end
					return cb(false, "error")
				end
				local code = error_code(decode, text)
				if DEFINITIVE[code] then
					clear_session()
					return cb(false, "no_user")
				end
				cb(false, reason_for(status, code))
			end)
	end

	local function ensure_token(cb)
		if not s.uid or not s.refresh then return cb(false, "no_user") end
		if s.id_token and now() < s.expires - M.REFRESH_MARGIN then return cb(true) end
		refresh_token(cb)
	end

	local function token_expired(status, text)
		if status == 401 then return true end
		local code = error_code(decode, text)
		return code == "TOKEN_EXPIRED" or code == "INVALID_ID_TOKEN" or code == "UNAUTHENTICATED"
	end

	-- Inside a job: one authenticated request. build(token) -> method, url, headers, body; handle(status, text) -> ok, reason,
	-- data. A 401 (or an expired token) renews the token once and asks again.
	local function exec_authed(build, handle, cb)
		local retried = false
		local function attempt()
			ensure_token(function(ok, reason)
				if not ok then return cb(false, reason) end
				if not s.uid or not s.id_token then return cb(false, "no_user") end -- signed out while the token was renewed
				local method, url, headers, body = build(s.id_token)
				request(method, url, headers, body, function(status, text, why)
					if why then return cb(false, why) end
					if not retried and token_expired(status, text) then
						retried = true
						s.id_token = nil -- renewed by the next ensure_token
						return attempt()
					end
					cb(handle(status, text))
				end)
			end)
		end
		attempt()
	end

	-- the same as a queued job of its own
	local function authed(build, handle, cb)
		enqueue(function(finish)
			exec_authed(build, handle, function(...)
				finish()
				cb(...)
			end)
		end)
	end

	local function bearer(token)
		return { ["Authorization"] = "Bearer " .. token, ["Content-Type"] = "application/json" }
	end

	-- sign-in ------------------------------------------------------------------------------------------------------

	-- The Google ID token -> a Firebase session. cb(ok, reason, session): session = {uid, refresh, id_token, expires, user}.
	-- Nothing is adopted here: the caller decides (a sign-in adopts it, the re-sign-in of an account deletion checks the uid).
	local function idp_exchange(google_token, cb)
		local body = encode({
			postBody = "id_token=" .. urlencode(google_token) .. "&providerId=google.com",
			requestUri = "http://localhost",
			returnSecureToken = true,
			returnIdpCredential = true,
		})
		request("POST", IDP_URL .. urlencode(config.apiKey), json_headers(), body, function(status, text, why)
			if why then return cb(false, why) end
			if status ~= 200 then return cb(false, reason_for(status, error_code(decode, text))) end
			local t = decode(text)
			if type(t) ~= "table" or type(t.idToken) ~= "string" or type(t.refreshToken) ~= "string"
				or type(t.localId) ~= "string" or t.localId == "" then
				return cb(false, "error")
			end
			local session = { uid = t.localId, refresh = t.refreshToken, id_token = t.idToken, expires = now() + (tonumber(t.expiresIn) or 3600) }
			-- what the answer says, until accounts:lookup (providers: the same fields as on the site) answers
			session.user = {
				uid = t.localId, kind = "google", email = (type(t.email) == "string" and t.email ~= "") and t.email or nil,
				email_verified = t.emailVerified == true, google_linked = true,
				name = (type(t.displayName) == "string" and t.displayName ~= "") and t.displayName or nil,
				google_email = (type(t.email) == "string" and t.email ~= "") and t.email or nil,
			}
			request("POST", LOOKUP_URL .. urlencode(config.apiKey), json_headers(), encode({ idToken = t.idToken }), function(st2, tx2, why2)
				if not why2 and st2 == 200 then
					local r = decode(tx2)
					local u = type(r) == "table" and type(r.users) == "table" and user_from_lookup(r.users[1]) or nil
					if u and u.uid == session.uid then session.user = u end
				end
				cb(true, nil, session)
			end)
		end)
	end

	local function adopt(session)
		s.uid, s.refresh, s.id_token, s.expires = session.uid, session.refresh, session.id_token, session.expires
		s.user, s.signed_at = session.user, now()
		save_state()
	end

	function p.restore(cb)
		if s.uid then return cb(true, nil, copy(s.user)) end
		local ok, saved = pcall(storage.load)
		if ok and type(saved) == "table" and type(saved.uid) == "string" and saved.uid ~= ""
			and type(saved.refresh_token) == "string" and saved.refresh_token ~= "" then
			s.uid, s.refresh, s.signed_at = saved.uid, saved.refresh_token, tonumber(saved.signed_at)
			s.id_token, s.expires = nil, 0
			s.user = type(saved.user) == "table" and copy(saved.user) or { kind = "google" }
			s.user.uid = saved.uid
			return cb(true, nil, copy(s.user)) -- a stored session needs no network to be recognised; the token is renewed at the first call
		end
		cb(true, nil, nil)
	end

	function p.sign_in_google(cb)
		enqueue(function(finish)
			local gen = s.gen
			local function reply(...)
				finish()
				cb(...)
			end
			native("sign_in", M.SIGNIN_TIMEOUT, function(ok, data)
				if not ok then return reply(false, signin_reason(data)) end
				idp_exchange(data, function(ok2, reason, session)
					if not ok2 then return reply(false, reason) end
					if s.gen ~= gen then return reply(false, "cancelled") end -- signed out meanwhile
					adopt(session)
					reply(true, nil, copy(s.user))
				end)
			end)
		end)
	end

	function p.refresh(cb)
		authed(function(token)
			return "POST", LOOKUP_URL .. urlencode(config.apiKey), json_headers(), encode({ idToken = token })
		end, function(status, text)
			if status ~= 200 then return false, reason_for(status, error_code(decode, text)) end
			local r = decode(text)
			local u = type(r) == "table" and type(r.users) == "table" and user_from_lookup(r.users[1]) or nil
			if not u or u.uid ~= s.uid then return false, "no_user" end
			s.user = u
			save_state()
			return true, nil, copy(u)
		end, cb)
	end

	-- Works with no network: the session is forgotten at once; the phone's own "last account" memory is cleared best effort.
	function p.sign_out(cb)
		clear_session()
		native("sign_out", 10, function() end)
		cb(true)
	end

	function p.delete_account(cb)
		enqueue(function(finish)
			local gen = s.gen
			local function reply(...)
				finish()
				cb(...)
			end
			if not s.uid then return reply(false, "no_user") end
			local uid = s.uid
			local reauthed = false
			-- the player picks the Google account again; it must be the same one
			local function reauth(next)
				native("sign_in", M.SIGNIN_TIMEOUT, function(ok, data)
					-- a player who does not pick the account again leaves the deletion undone: "sign in again first, then repeat"
					if not ok then return next(false, data == "cancelled" and "need_recent_login" or signin_reason(data)) end
					idp_exchange(data, function(ok2, reason, session)
						if not ok2 then return next(false, reason) end
						if s.gen ~= gen or session.uid ~= uid then return next(false, "need_recent_login") end
						adopt(session)
						reauthed = true
						next(true)
					end)
				end)
			end
			local function delete_user()
				exec_authed(function(token)
					return "POST", DELETE_URL .. urlencode(config.apiKey), json_headers(), encode({ idToken = token })
				end, function(status, text)
					if status == 200 then return true end
					local code = error_code(decode, text)
					if code == "USER_NOT_FOUND" then return true end -- the account is gone already
					if code == "CREDENTIAL_TOO_OLD_LOGIN_AGAIN" or code == "TOKEN_EXPIRED" then return false, "need_recent_login" end
					return false, reason_for(status, code)
				end, function(ok, reason)
					if ok then
						clear_session()
						native("sign_out", 10, function() end)
						return reply(true)
					end
					if reason == "need_recent_login" and not reauthed then
						return reauth(function(ok2, why)
							if not ok2 then return reply(false, why) end
							delete_user()
						end)
					end
					reply(false, reason)
				end)
			end
			local function delete_doc()
				exec_authed(function(token)
					return "DELETE", FIRESTORE .. "projects/" .. config.projectId .. "/databases/(default)/documents/saves/" .. urlencode(uid),
						bearer(token), nil
				end, function(status, text)
					if status == 200 or status == 404 then return true end
					return false, reason_for(status, error_code(decode, text))
				end, function(ok, reason)
					if not ok then return reply(false, reason) end
					delete_user()
				end)
			end
			-- like the site: the recency is checked BEFORE the save is deleted, so a refused deletion leaves the save alone
			local last = s.signed_at
			if not last or now() - last > M.RECENT then
				reauth(function(ok, why)
					if not ok then return reply(false, why) end
					delete_doc()
				end)
			else
				delete_doc()
			end
		end)
	end

	-- cloud save ---------------------------------------------------------------------------------------------------

	local function doc_path(uid)
		return "projects/" .. config.projectId .. "/databases/(default)/documents/saves/" .. urlencode(uid)
	end

	function p.cloud_get(cb)
		authed(function(token)
			return "GET", FIRESTORE .. doc_path(s.uid), bearer(token), nil
		end, function(status, text)
			if status == 404 then return true, nil, nil end -- no cloud save yet
			if status ~= 200 then return false, reason_for(status, error_code(decode, text)) end
			local t = decode(text)
			local f = type(t) == "table" and type(t.fields) == "table" and t.fields or nil
			local code = f and type(f.code) == "table" and f.code.stringValue
			if type(code) ~= "string" or code == "" then return true, nil, nil end
			local prev = f.previous and type(f.previous) == "table" and f.previous.stringValue
			return true, nil, { code = code, previous = (type(prev) == "string" and prev ~= "") and prev or nil }
		end, cb)
	end

	local function good_code(c)
		return type(c) == "string" and c ~= "" and #c <= M.MAX_CODE and c:match("^[A-Za-z0-9_%-]+$") ~= nil
	end

	-- A full replace of saves/<uid> with the fields the rules allow (code, previous, v = 1, updated), written as the
	-- web SDK writes them: one commit whose `updated` is the server's time (a timestamp, like serverTimestamp()).
	function p.cloud_put(code, previous, cb)
		if not good_code(code) or (previous ~= nil and previous ~= "" and not good_code(previous)) then
			return cb(false, "error")
		end
		authed(function(token)
			local fields = { code = { stringValue = code }, v = { integerValue = "1" } }
			if previous and previous ~= "" then fields.previous = { stringValue = previous } end
			local body = encode({ writes = { {
				update = { name = doc_path(s.uid), fields = fields },
				updateTransforms = { { fieldPath = "updated", setToServerValue = "REQUEST_TIME" } },
			} } })
			return "POST", FIRESTORE .. "projects/" .. config.projectId .. "/databases/(default)/documents:commit", bearer(token), body
		end, function(status, text)
			if status == 200 then return true end
			return false, reason_for(status, error_code(decode, text))
		end, cb)
	end

	function p.cloud_delete(cb)
		authed(function(token)
			return "DELETE", FIRESTORE .. doc_path(s.uid), bearer(token), nil
		end, function(status, text)
			if status == 200 or status == 404 then return true end
			return false, reason_for(status, error_code(decode, text))
		end, cb)
	end

	return p
end

return M
