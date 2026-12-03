-- Pictures and music the web build does not carry in its archive: downloaded when the player needs them (pure Lua).
--
-- The web archive holds the shared loose images and those of the first district only; the loose images of every
-- other district ship as plain files next to index.html (tools/gen_defold.py marks their registry entries with
-- `remote` = "packs/<path>?v=<content hash>", `bytes` and `district`; tools/build_web.sh copies them). This module
-- fetches them, keeps the bytes in memory for client/ui.lua (Scene:loose_texture decodes them like an archive
-- file) and releases the files of districts far from the player when it holds more than its budget.
--
-- MUSIC rides the same queue (registry sounds.remote, keyed by sound component id, same entry shape). A track's bytes are
-- not kept: client/music_gate.lua takes each file the frame it arrives (packs.next_sound), hands it to the engine
-- (resource.set_sound) and the copy here is gone; the file stays "ready" and is never asked for again. Sound bytes
-- are outside the picture budget and never released. packs.version does not move for them (no screen draws music).
--
-- The HTTP request and the clock are injected: main/app.script gives Defold's http.request and runs update()
-- every frame, so every request is made from that one script, which lives as long as the app (an answer to a
-- request made by a screen would be lost with the screen). Nothing here raises; nothing is allocated while idle.
--
--   packs.init({request = fn(url, done, seconds), base = "https://host/game/", clock = fn() -> seconds,
--               images = index.images, groups = index.packs,
--               sounds = index.sounds.remote, sound_groups = index.sounds.packs})   -- done(status, body); seconds: its time limit
--   packs.enabled()                 --> true when remote pictures are fetched (the web build)
--   packs.remote(key)               --> true for a picture that is fetched, not read from the archive
--   packs.bytes(key)                --> its bytes | nil (not here yet)
--   packs.want(key, prio)           -- asks for it (prio: M.NOW on screen, M.FOCUS the player's district, M.NEXT ...)
--   packs.want_district(did, prio)  -- every remote picture of a district (M.SHARED: the ones of no district)
--   packs.want_music(did, prio)     -- every stem of the remote theme of a district (they are useful only together)
--   packs.next_sound()              --> key, bytes of a music file that arrived (and is gone from here) | nil
--   packs.reject(key)               -- the engine refused that music file: it counts as failed, asked for again later
--   packs.demote(key, prio)         -- a queued file is no longer needed soon (prio only gets lower)
--   packs.have(key)                 --> true when the file arrived (music: even if its bytes were taken)
--   packs.progress_keys(keys)       --> got, total (bytes), pending, failed (files) of a list of keys
--   packs.focus(did, order)         -- the player's district and the district order: what is far goes first
--   packs.update()                  -- starts queued requests, ends the ones past their deadline (every frame)
--   packs.progress(did)             --> got, total (bytes), pending (files queued or loading), failed (files)
--   packs.offline()                 --> true while the link looks down (the requests pause)
--   packs.version                   -- grows by one whenever a picture arrives
--   packs.status()                  --> plain table for QA

local M = {}

M.NOW, M.FOCUS, M.NEXT, M.LATER = 1, 2, 3, 4
M.SHARED = "*"                 -- the "district" of the pictures that belong to none (Bit's rarely seen frames): never released
M.PARALLEL = 2                 -- requests at once (a slow link shares its speed among them)
M.TRIES = 3                    -- attempts in a row before a file counts as failed
M.PAUSE = 1.5                  -- seconds before the second attempt (doubles each time)
M.RETRY_AFTER = 20             -- a failed file may be asked for again after this (doubles up to 16x)
M.TIMEOUT = 30                 -- seconds any request may take, plus the time its file takes at MIN_RATE:
M.MIN_RATE = 6 * 1024          -- bytes a second (a 1 MB map tile gets about 200 s: a slow link must not time it out)
M.BUDGET = 16 * 1024 * 1024    -- bytes held before files of far districts are released
M.RECENT = 30                  -- a file read in the last seconds is not released
M.LOG_MAX = 300                -- QA: the order of the first requests
M.STREAK = 6                   -- failed attempts in a row (any files) that mean the link is down...
M.HOLD = 4                     -- ...and no request starts for this long (doubles with each further failure)
M.HOLD_MAX = 60

local st

function M._reset()
	st = {
		request = nil, base = nil, clock = os.clock, images = {}, groups = {}, sounds = {}, sound_groups = {},
		inbox = {}, inbox_head = 1,   -- music files that arrived, in order, not taken yet
		files = {},        -- key -> {state = "queued"|"loading"|"ready"|"failed", prio, seq, tries, rounds, at, req, data, used}
		queued = 0, loading = 0, held = 0, seq = 0, req = 0, streak = 0, hold = 0,
		focus = nil, order = {}, rank = {},
		started = 0, done = 0, errors = 0, released = 0,
		log = {},
	}
	M.version = 0
end
M._reset()

local function now()
	local ok, t = pcall(st.clock)
	return ok and type(t) == "number" and t or 0
end

function M.init(opts)
	opts = opts or {}
	M._reset()
	st.request = opts.request
	st.base = opts.base
	st.clock = opts.clock or os.clock
	st.images = opts.images or {}
	st.groups = opts.groups or {}
	st.sounds = opts.sounds or {}
	st.sound_groups = opts.sound_groups or {}
	if opts.budget then M.BUDGET = opts.budget end
end

function M.enabled()
	return st.request ~= nil and st.base ~= nil
end

local function entry(key)
	local e = st.images[key] or st.sounds[key]
	if e and e.remote then return e end
	return nil
end

function M.remote(key)
	return entry(key) ~= nil and M.enabled()
end

-- True while the link looks down (many failures in a row, no success since): the requests pause.
function M.offline()
	return st.streak >= M.STREAK
end

-- "queued" | "loading" | "ready" | "failed" | nil (never asked for, or released)
function M.state(key)
	local f = st.files[key]
	return f and f.state or nil
end

-- The priority a queued or loading file is fetched at (M.NOW ... M.LATER), nil when it is not asked for.
function M.priority(key)
	local f = st.files[key]
	return f and f.prio or nil
end

function M.bytes(key)
	local f = st.files[key]
	if f and f.data then
		f.used = now()
		return f.data
	end
	return nil
end

local function enqueue(f, prio)
	f.state, f.prio = "queued", prio
	st.seq = st.seq + 1
	f.seq, f.at = st.seq, 0
	st.queued = st.queued + 1
end

function M.want(key, prio)
	if not M.enabled() then return nil end
	local e = entry(key)
	if not e then return nil end
	prio = prio or M.NOW
	local f = st.files[key]
	if not f then
		f = { tries = 0, rounds = 0, prio = prio }
		st.files[key] = f
		enqueue(f, prio)
		return f.state
	end
	if f.state == "ready" then
		f.used = now()
	elseif f.state == "queued" or f.state == "loading" then
		if prio < f.prio then f.prio = prio end
	elseif f.state == "failed" then
		local wait = M.RETRY_AFTER * 2 ^ math.min(f.rounds - 1, 4)
		if now() >= f.at + wait then
			f.tries = 0
			enqueue(f, prio)
		end
	end
	return f.state
end

function M.want_district(did, prio)
	local keys = did and st.groups[did]
	if not keys then return end
	for i = 1, #keys do M.want(keys[i], prio) end
end

-- Every stem of the remote theme of a district: a theme plays only with all of them, so they are asked for together.
function M.want_music(did, prio)
	local keys = did and st.sound_groups[did]
	if not keys then return end
	for i = 1, #keys do M.want(keys[i], prio) end
end

-- A queued file that is no longer needed soon (its track is not the wanted one any more) moves back in the line.
-- A file already on its way, or here, stays as it is; the priority only ever gets lower.
function M.demote(key, prio)
	local f = st.files[key]
	if f and f.state == "queued" and prio > f.prio then f.prio = prio end
end

-- True when the file arrived (a music file stays "ready" after its bytes were taken).
function M.have(key)
	local f = st.files[key]
	return f ~= nil and f.state == "ready"
end

-- The next music file that arrived: its key and its bytes, which are no longer held here (nil when none is waiting).
function M.next_sound()
	local key = st.inbox[st.inbox_head]
	if not key then
		if st.inbox_head > 1 then st.inbox, st.inbox_head = {}, 1 end
		return nil
	end
	st.inbox[st.inbox_head] = false
	st.inbox_head = st.inbox_head + 1
	local f = st.files[key]
	local data = f and f.data
	if not data then return M.next_sound() end
	f.data = nil
	return key, data
end

-- The engine refused the bytes of a music file: the file counts as failed (it is asked for again after RETRY_AFTER).
function M.reject(key)
	local f = st.files[key]
	if not f or f.state ~= "ready" then return end
	f.data = nil
	f.state, f.at = "failed", now()
	f.rounds = f.rounds + 1
	st.errors = st.errors + 1
end

local function distance(did)
	local a, b = st.rank[did], st.rank[st.focus]
	if not a or not b then return 1000 end
	return a >= b and (a - b) or (b - a) + 0.5 -- behind the player goes before the same distance ahead
end

-- Releases files of far districts until the held bytes fit the budget (never the one that just came).
local function trim(keep_key)
	local t = now()
	while st.held > M.BUDGET do
		local victim, vkey, vd, vused
		for key, f in pairs(st.files) do -- order-free: the farthest, then the oldest, wins
			if f.data and key ~= keep_key and not st.sounds[key] and t - (f.used or 0) > M.RECENT
				and not (st.images[key] and st.images[key].district == M.SHARED) then
				local e = st.images[key]
				local d = distance(e and e.district)
				if d > 1 and (not vd or d > vd or (d == vd and (f.used or 0) < vused)) then
					victim, vkey, vd, vused = f, key, d, f.used or 0
				end
			end
		end
		if not victim then return end
		st.held = st.held - #victim.data
		st.files[vkey] = nil -- asked for again later: a new request (the browser's cache answers it if it can)
		st.released = st.released + 1
	end
end

-- The player's district and the order of the districts (ids): the files of the districts farthest from it are
-- released first when the budget is full; those of the player's district and the next one never. When the
-- player moves on, what is now far goes at once.
function M.focus(did, order)
	local moved = did ~= st.focus
	st.focus = did
	if order and order ~= st.order then
		st.order = order
		st.rank = {}
		for i, id in ipairs(order) do st.rank[id] = i end
		moved = true
	end
	if moved then trim(nil) end
end

local function failed_attempt(f)
	f.req = nil
	st.loading = st.loading - 1
	st.errors = st.errors + 1
	-- many failures in a row, whatever the file: the link is down, nobody gains from more requests for a while
	st.streak = st.streak + 1
	if st.streak >= M.STREAK then
		st.hold = now() + math.min(M.HOLD_MAX, M.HOLD * 2 ^ (st.streak - M.STREAK))
	end
	f.tries = f.tries + 1
	if f.tries < M.TRIES then
		f.state = "queued"
		st.queued = st.queued + 1
		f.at = now() + M.PAUSE * 2 ^ (f.tries - 1)
	else
		f.state, f.at = "failed", now()
		f.rounds = f.rounds + 1
	end
end

local function arrived(key, id, status, body)
	local f = st.files[key]
	if not f or f.req ~= id or f.state ~= "loading" then return end -- late: the request was given up
	local e = entry(key)
	if status == 200 and type(body) == "string" and #body > 0 and (not e.bytes or #body == e.bytes) then
		f.req = nil
		st.loading = st.loading - 1
		f.state, f.data, f.used, f.tries, f.rounds = "ready", body, now(), 0, 0
		st.done = st.done + 1
		st.streak, st.hold = 0, 0
		if st.sounds[key] then
			st.inbox[#st.inbox + 1] = key -- music: handed over by next_sound, outside the picture budget
		else
			st.held = st.held + #body
			M.version = M.version + 1
			trim(key)
		end
	else
		failed_attempt(f)
	end
end

local function start(key, f)
	st.req = st.req + 1
	local id = st.req
	local e = entry(key)
	local limit = M.TIMEOUT + (e.bytes or 0) / M.MIN_RATE
	f.state, f.req, f.at = "loading", id, now() + limit
	st.queued = st.queued - 1
	st.loading = st.loading + 1
	st.started = st.started + 1
	if #st.log < M.LOG_MAX then st.log[#st.log + 1] = key end
	local url = st.base .. e.remote
	local ok = pcall(st.request, url, function(status, body)
		pcall(arrived, key, id, status, body)
	end, limit)
	if not ok and f.req == id then failed_attempt(f) end
end

-- The next file to fetch: the lowest priority number, then the oldest request; nil when none is due.
local function pick(t)
	local best, bkey
	for key, f in pairs(st.files) do -- order-free: (prio, seq) decides
		if f.state == "queued" and f.at <= t and (not best or f.prio < best.prio or (f.prio == best.prio and f.seq < best.seq)) then
			best, bkey = f, key
		end
	end
	return bkey, best
end

function M.update()
	if st.queued == 0 and st.loading == 0 then return end
	local t = now()
	if st.loading > 0 then
		for _, f in pairs(st.files) do -- order-free: every request past its deadline is given up
			if f.state == "loading" and t > f.at then failed_attempt(f) end
		end
	end
	while st.loading < M.PARALLEL and st.queued > 0 and t >= st.hold do
		local key, f = pick(t)
		if not key then break end
		start(key, f)
	end
end

-- Bytes of the district's remote pictures that are here, of all of them, the files still on their way and the
-- files that failed. A district without remote pictures (the first one, or not the web build) is complete.
function M.progress(did)
	local keys = did and st.groups[did]
	if not keys or not M.enabled() then return 0, 0, 0, 0 end
	local got, total, pending, failed = 0, 0, 0, 0
	for i = 1, #keys do
		local key = keys[i]
		local e = st.images[key]
		total = total + (e and e.bytes or 0)
		local f = st.files[key]
		if f then
			if f.data then
				got = got + #f.data
			elseif f.state == "queued" or f.state == "loading" then
				pending = pending + 1
			elseif f.state == "failed" then
				failed = failed + 1
			end
		end
	end
	return got, total, pending, failed
end

-- The same for any list of keys (a music track): bytes here, bytes in all, files on their way, files that failed.
-- A music file whose bytes were taken counts as here.
function M.progress_keys(keys)
	local got, total, pending, failed = 0, 0, 0, 0
	if not M.enabled() then return got, total, pending, failed end
	for i = 1, #keys do
		local key = keys[i]
		local e = entry(key)
		local size = e and e.bytes or 0
		total = total + size
		local f = st.files[key]
		if f then
			if f.state == "ready" then
				got = got + size
			elseif f.state == "queued" or f.state == "loading" then
				pending = pending + 1
			elseif f.state == "failed" then
				failed = failed + 1
			end
		end
	end
	return got, total, pending, failed
end

-- True when every remote picture of the district is in memory (or it has none).
function M.complete(did)
	local got, total = M.progress(did)
	return got >= total
end

-- with_log: also the keys of the first requests in the order they were made (QA)
function M.status(with_log)
	local ready, failed, music = 0, 0, 0
	for key, f in pairs(st.files) do
		if st.sounds[key] then
			if f.state == "ready" then music = music + 1 end
		elseif f.data then
			ready = ready + 1
		end
		if f.state == "failed" then failed = failed + 1 end
	end
	return {
		enabled = M.enabled(), base = st.base, ready = ready, queued = st.queued, loading = st.loading, failed = failed,
		held = st.held, budget = M.BUDGET, started = st.started, done = st.done, errors = st.errors,
		released = st.released, version = M.version, focus = st.focus, offline = M.offline(), music = music,
		log = with_log and st.log or nil,
	}
end

return M
