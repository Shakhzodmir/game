-- The gate in front of every music start in the web build (pure Lua; main/audio.script runs it).
--
-- The web archive holds silent stubs for most music (tools/gen_defold.py: registry sounds.remote); the real files are
-- fetched by client/packs.lua and handed to the engine with resource.set_sound, which replaces the data of a sound for
-- its NEXT start (a sound that plays keeps its old data). So a track may start only when the data of ALL its
-- components is here: the stems of one theme must start in the same frame or they drift apart, and a stub that
-- started would be a silent track that never changes. This module decides that and remembers what the player asked
-- for while the data is on its way:
--
--   local gate = music_gate.new({
--       packs = require("client.packs"),                -- enabled, want, want_music, next_sound, reject, demote
--       remote = function(cid) -> registry entry | nil, -- assets.index.sounds.remote[cid]
--       install = function(cid, bytes) -> true | false, -- resource.set_sound on the component's sound
--       clock = function() -> seconds })
--
--   gate:ready(track)            --> true when every component of the track has its data (always when not the web build)
--   gate:request(id, track, all, party)  -- the track is wanted but not ready: wait for it, ask for it first in line
--   gate:cancel()                -- nothing is wanted any more (another track plays, or stop_music)
--   gate:layer(name, on)         --> true when the layer request was kept for the wanted track (apply nothing now)
--   gate:update()                -- every frame: installs what arrived; the wanted track, once ready, is returned
--                                   as {id, track, all, party, layers = {tension = bool|nil, party = bool|nil}} | nil
--   gate:waiting()               --> the pending request | nil
--   gate:progress()              --> got, total (bytes), pending files, failed files of the wanted track
--   gate:status()                --> plain table for QA
--
-- The rules (main/audio.script keeps them; tests/client/music_gate_test.lua pins them):
--   * the gate sits BEFORE the current music is retired: while the wanted track is not ready the current music
--     keeps playing (or silence stays); when it is ready the caller starts it with the ordinary start;
--   * only the LAST request counts: a new wanted track replaces the pending one (whose files fall back in the line);
--   * the layers and the full-song flags asked while waiting are applied at the real start (a start resets them);
--   * nothing here restarts anything: late data never goes through resync.

local M = {}

M.REWANT = 1.0       -- seconds between two reminders to the downloader while a track is wanted (re-queues failed files)
M.MAX_ERRORS = 3     -- times the engine may refuse one file before the gate stops offering it

local Gate = {}
Gate.__index = Gate

function M.new(deps)
	return setmetatable({
		packs = deps.packs, remote = deps.remote, install = deps.install, clock = deps.clock or os.clock,
		installed = {},   -- component id -> true: its data is in the engine, for good
		errors = {},      -- component id -> times the engine refused its data
		dead = {},        -- component id -> true: refused too often
		pending = nil, next_want = 0,
		installs = 0, refused = 0,
	}, Gate)
end

local function enabled(self)
	return self.packs.enabled() and true or false
end

-- The remote components of a track, in stem order: {cid, ...} (empty: nothing to wait for).
local function remote_ids(self, track)
	local out = {}
	if not (track and enabled(self)) then return out end
	for _, name in ipairs(track.stems) do
		local cid = track.ids[name]
		if cid and self.remote(cid) then out[#out + 1] = cid end
	end
	return out
end

function Gate:ready(track)
	if not enabled(self) then return true end
	for _, name in ipairs(track.stems) do
		local cid = track.ids[name]
		if cid and self.remote(cid) and not self.installed[cid] then return false end
	end
	return true
end

-- Asks the downloader for every missing file of the wanted track (a file already asked for only moves up in the line).
local function fetch(self, p, prio)
	for _, cid in ipairs(p.ids) do
		if not self.installed[cid] and not self.dead[cid] then self.packs.want(cid, prio) end
	end
end

-- The files of a track that is no longer wanted go back in the line (they stay queued: they may be wanted again).
local function release(self, p)
	for _, cid in ipairs(p.ids) do
		if not self.installed[cid] then self.packs.demote(cid, self.packs.LATER) end
	end
end

function Gate:request(id, track, all, party)
	local p = self.pending
	if p and p.id == id then
		-- the same track asked again: its flags follow, and the party layer follows the new request too (as `retarget`
		-- does for a track that plays: a newer request beats an older layer message; tension is kept)
		p.track, p.all, p.party = track, all, party
		p.layers.party = nil
		return p
	end
	if p then release(self, p) end
	-- (the list of the track's remote files is made once here: update() and progress() run every frame while it waits)
	p = { id = id, track = track, all = all, party = party, layers = {}, since = self.clock(), ids = remote_ids(self, track) }
	self.pending = p
	self.next_want = self.clock() + M.REWANT
	fetch(self, p, self.packs.NOW)
	return p
end

function Gate:cancel()
	local p = self.pending
	if not p then return end
	release(self, p)
	self.pending = nil
end

-- tension / party asked while the wanted track is not playing yet: kept (the last value of each) for the real start.
function Gate:layer(name, on)
	local p = self.pending
	if not p then return false end
	p.layers[name] = on and true or false
	return true
end

function Gate:waiting()
	return self.pending
end

local function install_one(self, cid, bytes)
	local ok, res = pcall(self.install, cid, bytes)
	if ok and res then
		self.installed[cid] = true
		self.installs = self.installs + 1
		return
	end
	self.refused = self.refused + 1
	self.errors[cid] = (self.errors[cid] or 0) + 1
	if self.errors[cid] >= M.MAX_ERRORS then
		self.dead[cid] = true -- the engine will not take it: the track stays silent, the game goes on
	else
		self.packs.reject(cid) -- asked for again later
	end
end

function Gate:update()
	if not enabled(self) then return nil end
	-- whatever arrived (the wanted track's files, or a theme fetched ahead) goes to the engine at once
	while true do
		local cid, bytes = self.packs.next_sound()
		if not cid then break end
		if not self.installed[cid] then install_one(self, cid, bytes) end
	end
	local p = self.pending
	if not p then return nil end
	if self:ready(p.track) then
		self.pending = nil
		return p
	end
	local t = self.clock()
	if t >= self.next_want then
		self.next_want = t + M.REWANT
		fetch(self, p, self.packs.NOW) -- a file that failed is asked for again here (packs.want decides when)
	end
	return nil
end

function Gate:progress()
	local p = self.pending
	if not p then return 0, 0, 0, 0 end
	return self.packs.progress_keys(p.ids)
end

function Gate:status()
	local p = self.pending
	local got, total, pending, failed = self:progress()
	return {
		waiting = p and p.id or nil, waited = p and (self.clock() - p.since) or 0,
		got = got, total = total, files = pending, failed = failed,
		installs = self.installs, refused = self.refused,
	}
end

return M
