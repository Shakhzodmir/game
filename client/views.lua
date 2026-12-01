-- View models of the meta screens (pure Lua): plain tables built from the
-- meta API for the town, the start window, the shop, the lives window, the
-- jukebox, chests and the settings. No rule is decided here; every number
-- comes from the meta (or, for store products, from client/services/iap).
--
--   local views = require("client.views")
--   views.booster_icon("riff")               --> "specials/riff"
--   views.lives(meta:lives(now))             --> {state, count, max, seconds, icon}
--   views.task(meta)                         --> the next-task card | nil
--   views.card(meta, viewing)                --> what the card above the level button shows
--   views.browse(meta, viewing)              --> the open districts the player can page through
--   views.town_hint(meta, task)              --> the hint to show over the town | nil
--   views.item_glow(meta, viewing, state)    --> the item of the room on display that glows (the next star buys it) | nil
--   views.level_button(meta, levels)         --> {level, difficulty, tag, notes, streak, streak_active, all_done}
--                                                notes is empty until the streak counts (level 12)
--   views.start(meta, n, info, now, levels, free_up_to) --> the start window of level n
--   views.start_boosters(meta, level)        --> the three pre-level slots
--   views.shop_boosters(meta)                --> every booster pack, by the level it opens at
--   views.shop_shelf(packs)                  --> the open packs and the nearest closed one, how many are left out
--   views.shop_products(products, available) --> coin packs of the store
--   views.refill(meta, now)                  --> the refill button
--   views.jukebox(meta, districts_by_id, genres_by_id) --> the genre tabs and the songs of each
--   views.chest_items(chest)                 --> what a chest holds, in reveal order
--   views.gift(id, config)                   --> an unlock gift
--   views.settings(meta)                     --> the settings window

local config = require("meta.config") -- the catalogue and the choices of the settings (read for display only)

local M = {}

-- The pre-level boosters in catalogue order (config kind "pre"): the slots of the start window, which
-- lays out three (tests/client/meta_views_test.lua keeps the two in step).
M.PRE = {}
for _, def in ipairs(config.boosters) do
	if def.kind == "pre" then M.PRE[#M.PRE + 1] = def.id end
end

-- Booster art: in-level boosters have UI icons, pre-level ones are the
-- special pieces they put on the board.
M.BOOSTER_ICON = {
	stick = "ui/icons/stick",
	row_light = "ui/icons/row_light",
	col_light = "ui/icons/col_light",
	remix = "ui/icons/remix",
	swap = "ui/icons/swap",
	riff = "specials/riff",
	sub = "specials/sub",
	disco = "specials/disco",
}

-- Accent colours of the districts (the pastel walls of the art direction); the sixth is the turquoise of
-- the beach, the seventh the warm orange-red of the carnival, the eighth the velvet red of the cinema
-- curtain, the ninth the peacock teal of the bazaar tiles (darker and bluer than the beach, far from the
-- orange of the "traditional" genres next to it), the tenth the neon violet of the sky club (deeper and
-- more saturated than the lavender of the jazz club and of the "classic" genres), the eleventh the spray-can
-- orange of the hip-hop block (deeper and more saturated than the orange-red of the carnival and the soft
-- orange of the "traditional" genres), the twelfth the palm-leaf green of the reggae island (deeper and
-- yellower than the mint green of the garage, far from the turquoise of the beach), the thirteenth the barn
-- red of the country ranch (browner and much darker than the velvet red of the cinema, redder and darker than
-- the oranges of the carnival and of the block), the fourteenth the deep river blue of the blues club at
-- night (much darker and more saturated than the sky blue of the square and of the "modern" genres, bluer
-- than the teal of the bazaar, far from the violet of the sky club), the fifteenth the neon magenta of the
-- pixel arcade (far more saturated and bluer than the pastel pink of the cafe, pinker and much lighter than
-- the velvet red of the cinema, redder than the violet of the sky club). Part 2: the sixteenth the midnight
-- indigo of the night café (the pink café of district 1 after dark: darker and bluer than the violet of the sky
-- club, more violet than the river blue of the blues club, far from the lavender of the jazz club), the
-- seventeenth the walnut brown of the late club's double bass (the only brown: darker and less saturated than
-- the oranges of the carnival and the block), the eighteenth the marigold of the festival flags (deeper than the
-- pale yellow of the square, yellower than the orange of the block), the nineteenth the sunset orchid of the fan
-- meeting (darker than the café pink, redder and paler than the arcade magenta). A district past the list starts
-- it again.
M.DISTRICT_COLORS = {
	"#FF9EC7", "#C9A7FF", "#FFD36E", "#7FC8FF", "#8BE39A", "#4FD1C5", "#FF8A5C", "#E0566F", "#2F9FB0",
	"#A65CF2", "#F2741D", "#6FBF3A", "#B23A2E", "#2E5FB8", "#F02FC2",
	"#4B3FA6", "#9C6B45", "#E8A317", "#D45D9E",
	"#3DB2E0", "#F59E42", "#B04FD6",
}

-- Store products shown in the shop's coins tab, in display order, with
-- their i18n name keys and card colours.
M.PRODUCTS = {
	{ id = "starter_pack", name = "shop.starter_pack", color = "pink", best = true },
	{ id = "coins_small", name = "shop.coins_small", color = "gold" },
	{ id = "coins_medium", name = "shop.coins_medium", color = "gold" },
	{ id = "coins_large", name = "shop.coins_large", color = "gold" },
	{ id = "piggy_bank", name = "shop.piggy_bank", color = "purple" },
}

function M.booster_icon(id)
	return M.BOOSTER_ICON[id] or "ui/icons/gift"
end

-- The colour of the genre tabs that are not districts, by group (content/genres.json group).
M.GROUP_COLORS = { classic = "#C9A7FF", traditional = "#FFB86B", modern = "#6FD3FF" }

function M.district_color(index)
	local c = M.DISTRICT_COLORS
	return c[((tonumber(index) or 1) - 1) % #c + 1]
end

-- Lives for the top bar and the lives window.
-- state: "infinite" (seconds = infinite time left), "full", "regen"
-- (seconds = time to the next life), "empty" (regen with no life left).
function M.lives(l)
	local out = { count = l.count, max = l.max, icon = "ui/icons/heart" }
	if (l.infinite_seconds or 0) > 0 then
		out.state, out.seconds, out.icon = "infinite", l.infinite_seconds, "ui/icons/heart_infinite"
	elseif l.count >= l.max then
		out.state, out.seconds = "full", 0
	else
		out.state, out.seconds = l.count == 0 and "empty" or "regen", l.next_in_seconds or 0
	end
	return out
end

-- Minutes to the next life, for the rule shown in the lives window. config =
-- meta/config.lua (read for display only).
function M.regen_minutes(config)
	return math.max(1, math.floor(((config and config.lives and config.lives.regen_seconds) or 1200) / 60 + 0.5))
end

-- The next task card: {district, id, name, cost, stem, affordable, need,
-- image} or nil when the town is complete.
function M.task(meta)
	local t = meta:next_task()
	if not t then return nil end
	local need = math.max(0, t.cost - meta:stars())
	return {
		district = t.district, id = t.id, name = t.name, cost = t.cost, stem = t.stem,
		affordable = t.affordable, need = need,
		image = "districts/" .. t.district .. "/" .. t.id,
	}
end

-- What the card above the "Level N" button shows while district `viewing` is on display:
--   {kind = "task", task}         the next task of the district being built
--   {kind = "back", district, name, dir}  another district is on display: a way to the one being built. dir = 1: that
--                                 district lies after the one on display (the usual case: the player looks at a finished
--                                 one), -1: before it (a content update gave a finished district a new task: it is being
--                                 built again, and the districts after it stay open)
--   {kind = "done"}               the whole town is complete
function M.card(meta, viewing)
	local task = M.task(meta)
	if not task then return { kind = "done" } end
	if viewing and task.district ~= viewing then
		local d = meta:district(task.district)
		local ok, shown = pcall(meta.district, meta, viewing)
		return { kind = "back", district = task.district, name = d.name, dir = (ok and shown.index > d.index) and -1 or 1 }
	end
	return { kind = "task", task = task }
end

-- The open districts (finished ones and the one being built, in town order) and where `viewing`
-- stands among them: {count, index, ids, prev = id | nil, next = id | nil}.
function M.browse(meta, viewing)
	local ids = {}
	for _, d in ipairs(meta:districts()) do
		if d.available then ids[#ids + 1] = d.id end
	end
	local index = 1
	for i, id in ipairs(ids) do
		if id == viewing then index = i end
	end
	return { count = #ids, index = index, ids = ids, prev = ids[index - 1], next = ids[index + 1] }
end

-- The hint to show over the town now: {id, target, text = {key}} or nil. The first task of the
-- town (a star is in the purse, nothing was built yet) gets a pointing hand; the hint is
-- remembered in the save (meta:mark_tutorial_seen) once the player builds.
-- task = M.task(meta) (nil when the town is complete).
M.HINT_TASK = "town_first_task"
function M.town_hint(meta, task)
	if not task or not task.affordable or meta:tutorial_seen(M.HINT_TASK) then return nil end
	for _, d in ipairs(meta:districts()) do
		if d.done > 0 then return nil end
	end
	return { id = M.HINT_TASK, target = "task", text = { key = "tutorial.town" } }
end

-- The item of the room on display that glows: the grey silhouette the next star buys, once the stars suffice for it
-- (the card's gold price chip says the same in words). Returns {district, id} or nil. It glows only in the district it
-- stands in: another district on display (the player paged back) shows its own items and none of them is the
-- next one. Never in the concert look (the room has its own light show), when the town is complete, or while the town is
-- covered: state.busy = a show runs (the stars are flying, the item is being built, a chest opens), state.covered = a
-- window is open or the screen is leaving. The screen asks every frame (screens/town/town.gui_script sync_glow).
function M.item_glow(meta, viewing, state)
	state = state or {}
	if state.busy or state.covered then return nil end
	local task = M.task(meta)
	if not task or not task.affordable or task.district ~= viewing then return nil end
	if meta:view(task.district) ~= "day" then return nil end
	return { district = task.district, id = task.id }
end

-- The green "Level N" button: {level, difficulty, tag (i18n key or nil),
-- notes = {{lit, booster, unlocked}} (the hit streak), streak (wins in a row), streak_active,
-- all_done}. levels = client/levels.lua (or anything with difficulty(n)
-- and tag(difficulty)).
--
-- The three notes belong to a hit streak that counts: from level 12 on (`streak_active`, the same flag that makes the
-- start window show its streak line). Before that no streak exists, `notes` is EMPTY and the button is only its label
-- (three pale notes with nothing to count read as a separate counter: review of the first minutes, section 1). From
-- level 12 the three notes are there, lit as many as there are wins in a row.
function M.level_button(meta, levels)
	local n = meta:level_to_play()
	local streak = meta:streak()
	local notes = {}
	if streak.active then
		for i, s in ipairs(streak.slots or {}) do
			notes[i] = { lit = s.lit and true or false, booster = s.booster, unlocked = s.unlocked and true or false }
		end
	end
	if not n then
		return { all_done = true, notes = notes, streak_active = streak.active }
	end
	local diff = levels and levels.difficulty(n) or nil
	return {
		level = n, difficulty = diff, tag = levels and levels.tag(diff) or nil,
		notes = notes, streak = streak.count, streak_active = streak.active, all_done = false,
	}
end

local function inventory_by_id(meta)
	local out = {}
	for _, b in ipairs(meta:inventory()) do out[b.id] = b end
	return out
end

-- The pre-level booster slots of the start window for `level`:
-- {id, icon, count, unlocked, unlock_level, free (the hit streak puts one
-- on the board for free), selectable (unlocked with at least one in stock)}.
function M.start_boosters(meta, level)
	local inv = inventory_by_id(meta)
	local free = {}
	local streak = meta:streak()
	if level == meta:level_to_play() then
		for _, id in ipairs(streak.boosters or {}) do free[id] = true end
	end
	local out = {}
	for i, id in ipairs(M.PRE) do
		local b = inv[id] or { count = 0, unlocked = false, unlock_level = 0 }
		out[i] = {
			id = id, icon = M.booster_icon(id), count = b.count or 0,
			unlocked = b.unlocked and true or false, unlock_level = b.unlock_level,
			free = free[id] or false,
			selectable = (b.unlocked and (b.count or 0) > 0 and not free[id]) and true or false,
		}
	end
	return out
end

-- The ids picked in the start window that the meta will accept: selectable
-- ones, each once, in slot order.
function M.picked(slots, selected)
	local out = {}
	for _, s in ipairs(slots) do
		if selected[s.id] and s.selectable then out[#out + 1] = s.id end
	end
	return out
end

-- The start window of level n. info = client/levels.lua load(n) (nil when
-- the file is missing); free_up_to = app.free_levels(). {level, difficulty,
-- tag, goals, moves, boosters, streak = {count, active, notes}, infinite,
-- lives, next_life_in (seconds), life_cost (a loss would cost a life), can_start, why (the meta's
-- refusal: "no_lives", "run_active", ...)}.
function M.start(meta, n, info, now, levels, free_up_to)
	local ok, why = meta:can_start(n, now)
	local l = meta:lives(now)
	local diff = info and info.difficulty or nil
	local streak = meta:streak()
	local notes = {}
	for i, s in ipairs(streak.slots or {}) do
		notes[i] = { lit = s.lit and true or false, booster = s.booster, unlocked = s.unlocked and true or false }
	end
	return {
		level = n,
		difficulty = diff,
		tag = levels and levels.tag(diff) or nil,
		goals = info and info.goals or {},
		moves = info and info.moves or nil,
		boosters = M.start_boosters(meta, n),
		streak = { count = streak.count, active = streak.active, notes = notes },
		infinite = (l.infinite_seconds or 0) > 0,
		lives = l.count,
		next_life_in = l.next_in_seconds or 0,
		life_cost = (free_up_to == nil or n > free_up_to) and (l.infinite_seconds or 0) <= 0,
		can_start = ok and true or false,
		why = why,
	}
end

-- Every booster pack of the shop, in the order they open (by unlock level; the catalogue's own order is the one of
-- the inventory and means nothing to a player): {id, icon, kind, count, unlocked, unlock_level, price, size,
-- affordable}.
function M.shop_boosters(meta)
	local coins = meta:coins()
	local out = {}
	for i, b in ipairs(meta:inventory()) do
		out[i] = {
			id = b.id, icon = M.booster_icon(b.id), kind = b.kind, count = b.count,
			unlocked = b.unlocked, unlock_level = b.unlock_level,
			price = b.pack_price, size = b.pack_size, affordable = coins >= b.pack_price,
		}
	end
	-- table.sort is not stable: two packs of one level keep the catalogue's order through their position
	local at = {}
	for i, b in ipairs(out) do at[b] = i end
	table.sort(out, function(a, b)
		if a.unlock_level ~= b.unlock_level then return a.unlock_level < b.unlock_level end
		return at[a] < at[b]
	end)
	return out
end

-- What the shop window shows of those packs: every open pack, then ONE closed pack, the one that opens first (a new
-- player meets a single lock, not a wall of eight); the other closed packs are only counted. Returns the packs to
-- draw (the closed one is always the last) and how many closed packs were left out.
function M.shop_shelf(packs)
	local shown, near, closed = {}, nil, 0
	for _, b in ipairs(packs) do
		if b.unlocked then
			shown[#shown + 1] = b
		else
			closed = closed + 1
			if near == nil or b.unlock_level < near.unlock_level then near = b end
		end
	end
	if near then shown[#shown + 1] = near end
	return shown, math.max(0, closed - 1)
end

-- Coin packs of the store for the shop: {id, name (i18n key), price (store
-- text), coins, boosters = {{id, count}}, infinite_minutes, color, best,
-- available}. products = client/services/iap.lua PRODUCTS; available = can
-- the store sell now (false in the web demo).
function M.shop_products(products, available)
	local by_id = {}
	for _, p in ipairs(products or {}) do by_id[p.id] = p end
	local out = {}
	for _, d in ipairs(M.PRODUCTS) do
		local p = by_id[d.id]
		if p then
			local r = p.reward or {}
			local boosters = {}
			for _, def in ipairs(config.boosters) do -- the catalogue's order
				local c = r.boosters and r.boosters[def.id]
				if c and c > 0 then boosters[#boosters + 1] = { id = def.id, count = c, icon = M.booster_icon(def.id) } end
			end
			out[#out + 1] = {
				id = p.id, name = d.name, price = p.price, coins = r.coins or 0, boosters = boosters,
				infinite_minutes = r.infinite_minutes or 0, color = d.color, best = d.best or false,
				available = available and true or false,
			}
		end
	end
	return out
end

-- The refill button (lives window, shop): {price, available, affordable,
-- reason, state} straight from meta:refill_offer.
function M.refill(meta, now)
	local o = meta:refill_offer(now)
	return { price = o.price, available = o.available, affordable = o.affordable, reason = o.reason }
end

-- The jukebox: one genre per district (a tab) and the songs of each, then the genres that are not districts.
--   {tabs = {{id, index, genre = {en, ru}, name, color, state, count, prev_name, playing}},
--    songs = {[district id] = {row, ...}}, chosen = the picked song id | nil}
-- The tabs come OPEN FIRST: every tab that is not locked, then the locked ones; inside each of the two groups the
-- order of the town stays (the districts, then the other genres in the order the districts open them). The window
-- shows the row three tabs at a time: a player who has just begun gets the four tabs that play on the first two
-- pages, not behind fourteen dark ones. tab.index is the place of a tab in the order of the town (a district's own
-- number, which also picks its colour), not its place in the row: the row is the order of `tabs`.
-- tab.state / row.state: "complete" (the finished district: its theme plays the full song, every stem + party),
-- "current" (the district being built: its theme plays the stems built so far), "locked" (not open yet:
-- a dark silhouette with what opens it). tab.playing: the picked song is in this genre.
-- The first row of a genre is the layered theme of the district (id = the district id, name = the district's name,
-- done / total / stems = the layers built); the rows after it are the songs of the genre
-- (content/districts.json songs[]): playable at once in an open genre. row = {id, district, index (1 = the theme),
-- theme, name, color, state, bpm, done, total, stems, prev_name, playable, playing}.
function M.jukebox(meta, districts_by_id, genres_by_id)
	local list = meta:districts()
	local chosen = meta:song()
	local tabs, songs = {}, {}
	for i, d in ipairs(list) do
		local state
		if d.complete then
			state = "complete"
		elseif d.available then
			state = "current"
		else
			state = "locked"
		end
		local data = districts_by_id and districts_by_id[d.id] or nil
		local color = M.district_color(d.index)
		local prev_name = list[i - 1] and list[i - 1].name or nil
		local rows = {
			{
				id = d.id, district = d.id, index = 1, theme = true, name = d.name, color = color, state = state,
				done = d.done, total = d.total, stems = #d.unmuted, prev_name = prev_name,
				bpm = data and data.bpm or nil,
				playable = state == "complete" or (state == "current" and #d.unmuted > 0),
				playing = chosen == d.id,
			},
		}
		local playing = chosen == d.id
		for j, s in ipairs(data and data.songs or {}) do
			rows[#rows + 1] = {
				id = s.id, district = d.id, index = j + 1, theme = false, name = s.name, color = color, state = state,
				done = d.done, total = d.total, stems = #d.unmuted, prev_name = prev_name, bpm = s.bpm,
				playable = state ~= "locked", playing = chosen == s.id,
			}
			if chosen == s.id then playing = true end
		end
		songs[d.id] = rows
		tabs[i] = {
			id = d.id, index = d.index, genre = data and data.genre or d.name, name = d.name, color = color,
			state = state, count = #rows, prev_name = prev_name, playing = playing, group = "district",
		}
	end
	-- the genres that are not districts (content/genres.json): classical, traditional, modern; a row per song and
	-- no layered theme. state "open" | "locked" (the district that opens it is not available yet).
	-- in the order the town opens them: the genres of the first district first (classical, folk, ambient), then the
	-- second district's, and so on; inside a district the file order of content/genres.json stays (the open-first
	-- split at the end moves the open ones in front of the dark districts)
	local genres = {}
	for i, g in ipairs(meta.genres and meta:genres() or {}) do genres[i] = { g = g, i = i } end
	table.sort(genres, function(a, b)
		if a.g.unlock_index ~= b.g.unlock_index then return a.g.unlock_index < b.g.unlock_index end
		return a.i < b.i
	end)
	for _, entry in ipairs(genres) do
		local g = entry.g
		local data = genres_by_id and genres_by_id[g.id] or nil
		local color = M.GROUP_COLORS[g.group] or "#B79CFF"
		local state = g.open and "open" or "locked"
		local prev_name = list[g.unlock_index - 1] and list[g.unlock_index - 1].name or nil
		local rows, playing = {}, false
		for j, sid in ipairs(g.songs) do
			local s = data and data.songs and data.songs[j] or nil
			rows[j] = {
				id = sid, district = g.id, index = j, theme = false, name = s and s.name or { en = sid }, color = color,
				state = state, done = 0, total = 0, stems = 0, prev_name = prev_name, bpm = s and s.bpm or nil,
				playable = g.open, playing = chosen == sid,
			}
			if chosen == sid then playing = true end
		end
		songs[g.id] = rows
		tabs[#tabs + 1] = {
			id = g.id, index = #tabs + 1, genre = g.name, name = g.name, color = color, state = state, count = #rows,
			prev_name = prev_name, playing = playing, group = g.group, icon = "ui/genres/" .. g.id,
		}
	end
	-- the open tabs first, the locked ones after them: a stable split (table.sort is not stable), so the order of the
	-- town stays inside each group
	local ordered, dark = {}, {}
	for _, tab in ipairs(tabs) do
		local group = tab.state == "locked" and dark or ordered
		group[#group + 1] = tab
	end
	for _, tab in ipairs(dark) do ordered[#ordered + 1] = tab end
	return { tabs = ordered, songs = songs, chosen = chosen }
end

-- "k/n layers" of the district being built (or the last one).
function M.progress(meta, district_id)
	local d = meta:district(district_id)
	return { done = d.done, total = d.total, complete = d.complete, name = d.name, index = d.index }
end

-- What a chest holds, in reveal order: {{kind = "coins"|"booster"|"infinite",
-- image, amount, id?}}. chest = {coins, boosters = {ids}, infinite_minutes}
-- (a level chest from meta:pending_chests / finish_level: it waits for its claim; a district chest from
-- complete_task).
-- Boosters of the same id are counted together.
function M.chest_items(chest)
	local out = {}
	if type(chest) ~= "table" then return out end
	if (chest.coins or 0) > 0 then
		out[#out + 1] = { kind = "coins", image = "ui/icons/coin", amount = chest.coins }
	end
	local seen = {}
	for _, id in ipairs(chest.boosters or {}) do
		if seen[id] then
			seen[id].amount = seen[id].amount + 1
		else
			local e = { kind = "booster", id = id, image = M.booster_icon(id), amount = 1 }
			seen[id] = e
			out[#out + 1] = e
		end
	end
	if (chest.infinite_minutes or 0) > 0 then
		out[#out + 1] = { kind = "infinite", image = "ui/icons/heart_infinite", amount = chest.infinite_minutes }
	end
	return out
end

-- An unlock gift: {id, icon, count (the gift size from the config), kind}.
-- config = meta/config.lua (read for display only).
function M.gift(id, config)
	local count, kind = 0, nil
	for _, b in ipairs(config and config.boosters or {}) do
		if b.id == id then count, kind = b.gift, b.kind end
	end
	return { id = id, icon = M.booster_icon(id), count = count, kind = kind }
end

local function copy(list)
	local out = {}
	for i, v in ipairs(list) do out[i] = v end
	return out
end

-- The settings window: the meta settings plus the choices to show (the meta's own lists).
function M.settings(meta)
	local s = meta:settings()
	return {
		music = s.music, sfx = s.sfx, haptics = s.haptics and true or false,
		reduced_motion = s.reduced_motion and true or false,
		input_mode = s.input_mode, language = s.language,
		input_modes = copy(config.input_modes), languages = copy(config.languages),
	}
end

return M
