-- client/level_hud.lua: the HUD geometry on every kind of window (phone, tall phone, notch,
-- wide desktop, tablet), where Bit stands, the booster buttons, the goal counters, the
-- moves badge and the score feed.

local layout = require("client.layout")
local hud = require("client.level_hud")

-- the board rectangle the board script would build for a W x H level in a window
local function board_in(W, H, ww, wh, insets)
	local fit = layout.fit(ww, wh)
	local b = layout.board(W, H, layout.play_area(fit, { insets = insets }))
	return fit, { x0 = b.x0, y0 = b.y0, x1 = b.x1, y1 = b.y1, cell = b.cell }
end

local function overlap(a, b)
	return a.x0 < b.x1 and b.x0 < a.x1 and a.y0 < b.y1 and b.y0 < a.y1
end

local function slot_rect(s)
	return { x0 = s.x - s.size / 2, x1 = s.x + s.size / 2, y0 = s.y - s.size / 2, y1 = s.y + s.size / 2 }
end

local function inside(r, safe)
	return r.x0 >= safe.x0 - 0.5 and r.x1 <= safe.x1 + 0.5 and r.y0 >= safe.y0 - 0.5 and r.y1 <= safe.y1 + 0.5
end

describe("client.level_hud layout", function()
	it("hangs the top row from the top and stands the bar on the bottom of the design window", function()
		local fit, board = board_in(9, 9, 720, 1280)
		local l = hud.layout(fit, nil, board)
		assert_eq(l.top_shift, 0)
		assert_eq(l.bottom_shift, 0)
		assert_eq(l.pause.cy, 1170)
		assert_eq(l.goals.cy, 1170)
		assert_eq(l.moves.cy, 1170)
		assert_eq(l.bar.cy, 70)
		assert_eq(l.bar.y1, 136)
		-- the three top elements do not overlap
		assert_false(overlap(l.pause, l.goals))
		assert_false(overlap(l.goals, l.moves))
		-- all of it is inside the window
		for _, r in ipairs({ l.pause, l.goals, l.moves, l.bar }) do assert_true(inside(r, l.safe)) end
		-- the board sits between the top row and the bar
		assert_true(board.y1 <= l.goals.y0)
		assert_true(board.y0 >= l.bar.y1)
	end)

	it("puts Bit under the board, above the bar, in front of its frame at most, never over the cells or the bar", function()
		local fit, board = board_in(9, 9, 720, 1280)
		local l = hud.layout(fit, nil, board)
		local s = l.slot
		assert_eq(s.where, "bottom")
		assert_true(s.tappable)
		assert_true(s.size >= hud.BIT_MIN and s.size <= hud.BIT_MAX)
		local r = slot_rect(s)
		assert_false(overlap(r, board))
		assert_false(overlap(r, l.bar))
		assert_true(inside(r, l.safe))
	end)

	it("follows the top and bottom edges of a tall phone and keeps the board where it is", function()
		local fit, board = board_in(9, 9, 1170, 2532)
		local l = hud.layout(fit, nil, board)
		assert_true(l.top_shift > 100)
		assert_true(l.bottom_shift < -100)
		assert_near(l.goals.cy, 1170 + l.top_shift, 1e-9)
		assert_near(l.bar.cy, 70 + l.bottom_shift, 1e-9)
		for _, r in ipairs({ l.pause, l.goals, l.moves, l.bar }) do assert_true(inside(r, l.safe)) end
		assert_true(board.y1 < l.goals.y0 and board.y0 > l.bar.y1)
		local r = slot_rect(l.slot)
		assert_false(overlap(r, board))
		assert_false(overlap(r, l.bar))
		assert_true(l.slot.tappable)
		assert_true(inside(r, l.safe))
	end)

	it("keeps the top row below a notch and the bar above a home indicator", function()
		local fit = layout.fit(1170, 2532)
		local insets = { inset_top = 132, inset_bottom = 102, inset_left = 0, inset_right = 0 }
		local _, board = board_in(9, 9, 1170, 2532, insets)
		local with = hud.layout(fit, insets, board)
		local without = hud.layout(fit, nil, board)
		-- 132 px / 1.625 = 81 logical px, minus the first TOP_GRACE px of the row's own top margin (layout.TOP_GRACE)
		assert_near(without.goals.cy - with.goals.cy, 132 / fit.scale - layout.TOP_GRACE, 1e-6)
		assert_true(with.goals.y1 <= fit.y1 - 132 / fit.scale, "the goals panel stays out of the notch")
		assert_true(with.bar.cy > without.bar.cy + 50)
		assert_true(with.goals.y1 <= with.safe.y1 + 1e-9)
		assert_true(with.bar.y0 >= with.safe.y0 - 1e-9)
		assert_true(with.safe.y1 >= 1280 and with.safe.y0 <= 0) -- never smaller than the design window
	end)

	it("stands Bit beside the board on a wide window, outside the design column", function()
		local fit, board = board_in(9, 9, 1920, 1080)
		local l = hud.layout(fit, nil, board)
		local s = l.slot
		assert_eq(s.where, "left")
		assert_eq(s.size, hud.BIT_MAX)
		assert_true(s.x < 0) -- in the room the design window does not have
		local r = slot_rect(s)
		assert_false(overlap(r, board))
		assert_true(inside(r, l.safe))
		assert_true(s.y - s.size / 2 >= l.bar.y1)
	end)

	it("uses the side room of a tablet and of a narrow board", function()
		local fit, board = board_in(9, 9, 1536, 2048)
		local l = hud.layout(fit, nil, board)
		assert_eq(l.slot.where, "left")
		assert_true(inside(slot_rect(l.slot), l.safe))
		assert_false(overlap(slot_rect(l.slot), board))
		-- a 6x11 board on a phone leaves 135 px on each side
		local fit2, b2 = board_in(6, 11, 720, 1280)
		local l2 = hud.layout(fit2, nil, b2)
		assert_true(l2.slot.where == "left" or l2.slot.where == "right")
		assert_false(overlap(slot_rect(l2.slot), b2))
		assert_true(l2.slot.size >= hud.BIT_MIN)
	end)

	it("squeezes Bit into the corner when nothing is free, and then he is not tappable", function()
		local fit, board = board_in(7, 11, 720, 1280)
		local l = hud.layout(fit, nil, board)
		assert_eq(l.slot.where, "corner")
		assert_false(l.slot.tappable)
		assert_true(l.slot.size >= hud.BIT_TINY)
		assert_false(overlap(slot_rect(l.slot), l.bar))
		-- the cells themselves stay free
		assert_false(overlap(slot_rect(l.slot), board))
	end)

	it("never lets Bit cover the cells, whatever the board and the window", function()
		local windows = { { 720, 1280 }, { 540, 960 }, { 1170, 2532 }, { 828, 1792 }, { 1920, 1080 }, { 1536, 2048 },
			{ 2560, 1440 }, { 600, 1024 } }
		for _, win in ipairs(windows) do
			for W = 6, 9 do
				for H = 6, 11 do
					local fit, board = board_in(W, H, win[1], win[2])
					local l = hud.layout(fit, nil, board)
					assert_false(overlap(slot_rect(l.slot), board), W .. "x" .. H .. " in " .. win[1] .. "x" .. win[2])
					assert_false(overlap(slot_rect(l.slot), l.bar), W .. "x" .. H .. " in " .. win[1] .. "x" .. win[2])
					assert_true(l.slot.size >= hud.BIT_TINY)
				end
			end
		end
	end)

	it("has a place for Bit before the board exists", function()
		local l = hud.layout(layout.fit(720, 1280), nil, nil)
		assert_true(l.slot.size > 0)
		assert_eq(l.board, nil)
	end)

	it("spreads one, two or three goals over the panel", function()
		local one = hud.goal_slots(1)
		assert_same(one.xs, { 0 })
		assert_eq(one.icon, 84)
		local two = hud.goal_slots(2)
		assert_near(two.xs[1], -105, 1e-9)
		assert_near(two.xs[2], 105, 1e-9)
		local three = hud.goal_slots(3)
		assert_eq(#three.xs, 3)
		assert_near(three.xs[2], 0, 1e-9)
		assert_true(three.icon < one.icon) -- three goals are a little smaller
		assert_eq(#hud.goal_slots(5).xs, 3) -- at most three
		assert_eq(#hud.goal_slots(0).xs, 1)
		assert_same(hud.bar_slots(), { -268, -134, 0, 134, 268 })
	end)

	it("fits the five booster buttons and their badges into the bar, side by side", function()
		local xs = hud.bar_slots()
		assert_eq(#xs, #hud.BOOSTERS)
		assert_same(hud.BOOSTERS, { "stick", "row_light", "col_light", "remix", "swap" })
		local half, bw = hud.BAR.w / 2, hud.BAR_BUTTONS.w
		for i, x in ipairs(xs) do
			assert_true(x - bw / 2 >= -half + 8, "the button " .. i .. " is inside the bar")
			-- the count badge (46 px, 46 px right of the middle) and the plus (56 px, 40 px right) stay inside the bar too
			assert_true(x + 46 + 23 <= half - 8, "the badge " .. i .. " is inside the bar")
			if i > 1 then assert_true(x - bw / 2 > xs[i - 1] + bw / 2 + 10, "the buttons " .. (i - 1) .. " and " .. i .. " do not touch") end
		end
		assert_near(xs[1] + xs[#xs], 0, 1e-9, "the row is centred")
		-- a window as narrow as the design: the bar is as wide as the screen minus its margins
		assert_true(hud.BAR.w <= 720 - 2 * 8)
	end)
end)

describe("client.level_hud boosters", function()
	it("tells how a booster button looks", function()
		local locked = hud.booster_state({ unlocked = false, unlock_level = 14, count = 0 })
		assert_eq(locked.mode, "locked")
		assert_true(locked.lock and locked.dim)
		assert_eq(locked.unlock_level, 14)
		local empty = hud.booster_state({ unlocked = true, count = 0 })
		assert_eq(empty.mode, "empty")
		assert_true(empty.plus)
		assert_false(empty.badge)
		local ready = hud.booster_state({ unlocked = true, count = 3 })
		assert_eq(ready.mode, "ready")
		assert_true(ready.badge)
		assert_eq(ready.count, 3)
		local free = hud.booster_state({ unlocked = true, count = nil }) -- a debug level: free boosters
		assert_eq(free.mode, "ready")
		assert_false(free.badge)
	end)

	it("decides what a tap on a booster does", function()
		local ready = hud.booster_state({ unlocked = true, count = 2 })
		local empty = hud.booster_state({ unlocked = true, count = 0 })
		local locked = hud.booster_state({ unlocked = false })
		assert_eq(hud.booster_tap("stick", ready, { state = "playing" }), "start")
		assert_eq(hud.booster_tap("stick", ready, { state = "out_of_moves" }), "start")
		assert_eq(hud.booster_tap("stick", ready, { state = "concert" }), "wait")
		assert_eq(hud.booster_tap("stick", ready, { state = "won_wait" }), "wait")
		assert_eq(hud.booster_tap("stick", ready, { state = "playing", targeting = "stick" }), "cancel")
		-- the toast of a refusal says what the player can do about it
		assert_eq(hud.refusal_key("not_rest"), "hud.wait_board")
		assert_eq(hud.refusal_key("no_candidates"), "hud.remix_no")
		assert_eq(hud.refusal_key("not_movable"), "hud.swap_fixed", "a Crossfader on a piece that cannot move")
		assert_eq(hud.refusal_key("same_piece"), "hud.swap_same", "... or on two alike")
		assert_eq(hud.refusal_key("bad_cell"), "hud.booster_no")
		assert_eq(hud.refusal_key("bad_state"), "hud.booster_no")
		assert_eq(hud.refusal_key(nil), "hud.booster_no")
		assert_eq(hud.booster_tap("row_light", ready, { state = "playing", targeting = "stick" }), "start") -- switches
		assert_eq(hud.booster_tap("stick", empty, { state = "playing" }), "buy")
		assert_eq(hud.booster_tap("stick", empty, { state = "out_of_moves" }), "buy", "the moves window sells too")
		-- once the win is certain (or the level is over) nothing is sold: the purchase window would stop the session in
		-- the middle of the finale, as the pause button, which is blocked there for the same reason, would
		for _, state in ipairs({ "won_wait", "concert", "complete", "lost" }) do
			assert_eq(hud.booster_tap("stick", empty, { state = state }), "wait", state)
			assert_eq(hud.booster_tap("stick", ready, { state = state }), "wait", state)
		end
		assert_eq(hud.booster_tap("stick", locked, { state = "playing" }), "locked")
		assert_eq(hud.booster_tap("stick", ready, { state = "playing", allowed = false }), "blocked") -- the tutorial
		assert_eq(hud.booster_tap("stick", empty, { state = "playing", allowed = false }), "blocked")
		assert_eq(hud.booster_tap("stick", ready), "start")
		assert_eq(hud.PROMPT.stick, "hud.pick_cell")
		assert_eq(hud.PROMPT.row_light, "hud.pick_row")
		assert_eq(hud.PROMPT.col_light, "hud.pick_col")
		assert_eq(hud.PROMPT.swap, "hud.pick_two")
		assert_eq(hud.PROMPT2.swap, "hud.pick_second")
		assert_eq(hud.PROMPT2.stick, nil, "only the Crossfader takes two picks")
	end)
end)

describe("client.level_hud goals and moves", function()
	it("counts a goal down as its flyers land, never up", function()
		local g = hud.goals_new({ 30, 5 })
		assert_eq(g.shown[1], 30)
		-- the board says 29: a flyer goes
		assert_eq(g:event(1, 29, true), "fly")
		assert_eq(g.shown[1], 30) -- not yet
		assert_eq(g:event(1, 28, true), "fly")
		assert_true(g:land(1, 29))
		assert_eq(g.shown[1], 29)
		-- a late flyer with an older number cannot put the counter back
		assert_false(g:land(1, 29))
		assert_true(g:land(1, 28))
		assert_eq(g.flying[1], 0)
		-- no position to fly from: shown at once
		local what, changed = g:event(2, 4, false)
		assert_eq(what, "set")
		assert_true(changed)
		assert_eq(g.shown[2], 4)
		assert_false(g:set(2, 9))
		assert_eq(g.shown[2], 4)
		assert_false(g:done(2))
		g:event(2, 0, false)
		assert_true(g:done(2))
		assert_false(g:all_done())
		g:set(1, 0)
		assert_true(g:all_done())
		local w2, c2 = g:event(7, 1, true) -- an unknown goal is ignored
		assert_eq(w2, "set")
		assert_false(c2)
	end)

	it("sets the counter at once when too many flyers are on their way", function()
		local g = hud.goals_new({ 100 })
		local flights = 0
		for i = 1, hud.MAX_FLYING + 4 do
			if g:event(1, 100 - i, true) == "fly" then flights = flights + 1 end
		end
		assert_eq(flights, hud.MAX_FLYING)
		assert_eq(g.shown[1], 100 - (hud.MAX_FLYING + 4)) -- the overflow was shown at once
	end)

	it("measures the progress of a goal", function()
		local g = hud.goals_new({ 40, 0 })
		assert_eq(g:progress(1), 0)
		g:set(1, 10)
		assert_near(g:progress(1), 0.75, 1e-9)
		assert_eq(g:progress(2), 1)
		assert_eq(g:progress(9), 1)
	end)

	it("pulses the moves badge at five moves and fewer", function()
		assert_false(hud.moves_state(20).low)
		assert_false(hud.moves_state(6).low)
		assert_true(hud.moves_state(5).low)
		assert_true(hud.moves_state(1).low)
		assert_false(hud.moves_state(0).low) -- out of moves: the window speaks
		assert_true(hud.moves_state(2).danger)
		assert_false(hud.moves_state(3).danger)
		assert_false(hud.moves_state(nil).low)
	end)

	it("merges the score events of one burst into one pop at their centre", function()
		local f = hud.score_feed()
		assert_eq(f:update(0.1), nil) -- nothing yet
		f:add(20, 100, 200)
		f:add(20, 200, 200)
		f:add(60, 300, 400)
		assert_eq(f:update(0.05), nil)
		local p = f:update(0.1)
		assert_eq(p.delta, 100)
		assert_near(p.x, (100 * 20 + 200 * 20 + 300 * 60) / 100, 1e-9)
		assert_near(p.y, (200 * 20 + 200 * 20 + 400 * 60) / 100, 1e-9)
		assert_eq(p.size, 2)
		assert_eq(f:update(1), nil) -- reset
		f:add(400, 10, 10)
		assert_eq(f:update(0.2).size, 3)
		f:add(20, 10, 10)
		assert_eq(f:update(0.2).size, 1)
		f:add(0, 1, 1)
		f:add(-5, 1, 1)
		assert_eq(f:update(1), nil)
		f:add(50, nil, nil) -- a score without a place: no pop, nothing left behind
		assert_eq(f:update(1), nil)
		f:add(20, 5, 5)
		assert_eq(f:update(0.2).delta, 20)
	end)
end)

describe("client.level_hud tutorial helpers", function()
	local vis = { x0 = 0, y0 = 0, x1 = 720, y1 = 1280 }

	local function area(r) return (r.x1 - r.x0) * (r.y1 - r.y0) end

	it("dims everything except the hole", function()
		local hole = { x0 = 200, y0 = 400, x1 = 300, y1 = 500 }
		local rects = hud.spotlight(vis, hole)
		assert_eq(#rects, 4)
		local total = 0
		for _, r in ipairs(rects) do
			total = total + r.w * r.h
			assert_false(overlap(r, hole)) -- not over the hole
		end
		assert_near(total, 720 * 1280 - 100 * 100, 1e-6) -- all of the rest
		-- a hole on the edge leaves fewer rectangles
		local edge = hud.spotlight(vis, { x0 = -50, y0 = 0, x1 = 100, y1 = 100 })
		assert_eq(#edge, 2)
		-- a hole outside the window dims it all
		local out = hud.spotlight(vis, { x0 = 900, y0 = 100, x1 = 950, y1 = 200 })
		local sum = 0
		for _, r in ipairs(out) do sum = sum + r.w * r.h end
		assert_near(sum, 720 * 1280 - 0, 1e5) -- (about the whole window)
	end)

	it("makes the hole from the lit cells", function()
		local h = hud.hole({ { 100, 200 }, { 176, 200 } }, 76, 8)
		assert_same(h, { x0 = 54, y0 = 154, x1 = 222, y1 = 246 })
		assert_eq(hud.hole({}, 76, 8), nil)
	end)

	it("moves the hand from the first cell to the second and back again", function()
		local a, b = { 100, 200 }, { 300, 200 }
		local p0 = hud.hand_pose("swipe", { a, b }, 0)
		assert_eq(p0.alpha, 0) -- it appears
		local pa = hud.hand_pose("swipe", { a, b }, 0.3)
		assert_eq(pa.x, 100)
		assert_true(pa.down)
		local pm = hud.hand_pose("swipe", { a, b }, 0.8)
		assert_true(pm.x > 100 and pm.x < 300)
		assert_true(pm.down)
		local pb = hud.hand_pose("swipe", { a, b }, 1.3)
		assert_eq(pb.x, 300)
		local pf = hud.hand_pose("swipe", { a, b }, 1.7)
		assert_true(pf.alpha < 0.6) -- fading before the next round
		-- one cycle later it is the same
		assert_near(hud.hand_pose("swipe", { a, b }, 0.8 + hud.HAND_SWIPE).x, pm.x, 1e-9)
	end)

	it("touches each point in turn when tapping, and holds still when pointing", function()
		local a, b = { 100, 200 }, { 300, 200 }
		local p1 = hud.hand_pose("taps", { a, b }, 0.55)
		assert_eq(p1.x, 100)
		assert_true(p1.scale < 1)
		local mid = hud.hand_pose("taps", { a, b }, hud.HAND_TAP + 0.2)
		assert_true(mid.x > 100 and mid.x < 300) -- on its way to the second
		local p2 = hud.hand_pose("taps", { a, b }, hud.HAND_TAP + 0.55)
		assert_eq(p2.x, 300)
		local rest = hud.hand_pose("taps", { a, b }, 2 * hud.HAND_TAP + 0.3)
		assert_true(rest.alpha < 1)
		-- the same cell twice (tap-tap on a special)
		local t2 = hud.hand_pose("taps", { a, a }, hud.HAND_TAP + 0.55)
		assert_eq(t2.x, 100)
		local pt = hud.hand_pose("point", { a }, 0.4)
		assert_eq(pt.x, 100)
		assert_eq(pt.alpha, 1)
		assert_true(math.abs(pt.y - 200) <= 9.0001)
		assert_eq(hud.hand_pose("taps", {}, 1).alpha, 0)
	end)

	it("puts the bubble in the half of the board away from the lit cells and never over them", function()
		local board = { x0 = 18, y0 = 283, x1 = 702, y1 = 967 }
		local low = { x0 = 100, y0 = 300, x1 = 250, y1 = 380 }
		local r = hud.bubble_rect(vis, board, low, 600, 130)
		assert_true(r.cy > 625) -- the cells are low: the bubble goes up
		assert_false(overlap(r, low))
		local high = { x0 = 100, y0 = 850, x1 = 250, y1 = 940 }
		local r2 = hud.bubble_rect(vis, board, high, 600, 130)
		assert_true(r2.cy < 625) -- high: it goes down
		-- no lit cells (a tip): the top
		local r3 = hud.bubble_rect(vis, board, nil, 600, 130)
		assert_true(r3.cy > (board.y0 + board.y1) / 2, "a tip without cells: the top half")
		assert_true(r3.y0 >= board.y1 - 40, "above the cells")
		-- inside the window, narrower than a narrow window
		local narrow = hud.bubble_rect({ x0 = 0, y0 = 0, x1 = 400, y1 = 800 }, nil, nil, 600, 130)
		assert_true(narrow.w <= 376 and narrow.x0 >= 0 and narrow.x1 <= 400)
		assert_true(narrow.y0 >= 0 and narrow.y1 <= 800)
		-- the lit cells fill the middle of the board: the bubble does not cover them
		local mid = { x0 = 100, y0 = 600, x1 = 600, y1 = 700 }
		local r4 = hud.bubble_rect(vis, board, mid, 600, 130)
		assert_false(overlap(r4, mid))
	end)
end)

-- A tap on a goal tile explains it (screens/level/hud.lua draws the hint, this is what it asks of the pure side).
describe("client.level_hud goal hints", function()
	local json = require("tools.lib.json")
	local const = require("core.const")
	local levels = require("client.levels")
	local i18n = require("client.i18n")

	local function level_data(n)
		local f = io.open(string.format("content/levels/level_%04d.json", n), "r")
		if not f then return nil end
		local data = json.decode(f:read("*a"))
		f:close()
		return data
	end

	before_each(function() i18n.set_language("en") end)

	it("finds the goal tile under a press: the panel is cut into columns, the title strip and the outside are no tile", function()
		local l = hud.layout(layout.fit(720, 1280), nil, nil)
		local g = l.goals
		-- one goal: the whole width of the panel
		assert_eq(hud.goal_at(l, 1, g.x0 + 5, g.cy), 1)
		assert_eq(hud.goal_at(l, 1, g.x1 - 5, g.cy), 1)
		-- two: a half each; three: a third each
		assert_eq(hud.goal_at(l, 2, g.cx - 5, g.cy), 1)
		assert_eq(hud.goal_at(l, 2, g.cx + 5, g.cy), 2)
		assert_eq(hud.goal_at(l, 3, g.x0 + 10, g.cy), 1)
		assert_eq(hud.goal_at(l, 3, g.cx, g.cy), 2)
		assert_eq(hud.goal_at(l, 3, g.x1 - 10, g.cy), 3)
		assert_eq(hud.goal_at(l, 5, g.x1 - 10, g.cy), 3, "at most three tiles")
		-- the centre of every drawn icon is in its own column
		for n = 1, 3 do
			for k, x in ipairs(hud.goal_slots(n).xs) do
				assert_eq(hud.goal_at(l, n, g.cx + x, g.cy + 4), k, n .. " goals, tile " .. k)
			end
		end
		-- the whole height of a tile answers, from the bottom edge up to the title strip
		assert_eq(hud.goal_at(l, 2, g.cx - 5, g.y0 + 1), 1)
		assert_eq(hud.goal_at(l, 2, g.cx - 5, g.y1 - hud.GOAL_TITLE_STRIP - 1), 1)
		-- the title strip, the outside of the panel, the pause button and the moves badge are no tile
		assert_eq(hud.goal_at(l, 2, g.cx - 5, g.y1 - 10), nil)
		assert_eq(hud.goal_at(l, 2, g.x0 - 1, g.cy), nil)
		assert_eq(hud.goal_at(l, 2, g.x1 + 1, g.cy), nil)
		assert_eq(hud.goal_at(l, 2, g.cx, g.y0 - 1), nil)
		assert_eq(hud.goal_at(l, 2, l.pause.cx, l.pause.cy), nil)
		assert_eq(hud.goal_at(l, 2, l.moves.cx, l.moves.cy), nil)
		-- no goal drawn, no tile
		assert_eq(hud.goal_at(l, 0, g.cx, g.cy), nil)
		assert_eq(hud.goal_at(nil, 2, g.cx, g.cy), nil)
	end)

	it("has a hint line for every goal kind of the core and for every blocker a goal can break, in every language", function()
		for _, kind in ipairs(const.GOAL_NAME) do
			local keys = {}
			if kind == "break" then
				for _, item in ipairs(const.BLOCKER_NAME) do keys[item] = hud.GOAL_HINT_BREAK[item] end
			else
				keys[kind] = hud.GOAL_HINT[kind]
			end
			for what, key in pairs(keys) do
				assert_true(key ~= nil, "goal " .. kind .. " " .. what .. " has no hint")
				assert_true(i18n.has(key), key .. " is not in client/i18n.lua")
				for _, lang in ipairs(i18n.LANGUAGES) do
					local text = i18n.t(key, { n = 7, name = "x" }, lang)
					assert_true(text ~= key and #text > 2, key .. " has no " .. lang .. " text")
				end
			end
		end
		-- nothing that no goal can be: a dead line would hide a typo in the name of a kind
		local kinds, items = {}, {}
		for _, k in ipairs(const.GOAL_NAME) do kinds[k] = true end
		for _, b in ipairs(const.BLOCKER_NAME) do items[b] = true end
		for k in pairs(hud.GOAL_HINT) do assert_true(kinds[k] and k ~= "break", "GOAL_HINT." .. k .. " is no goal kind") end
		for k in pairs(hud.GOAL_HINT_BREAK) do assert_true(items[k], "GOAL_HINT_BREAK." .. k .. " is no blocker") end
		assert_true(i18n.has(hud.GOAL_DONE))
	end)

	it("hints every goal of every level, and every kind the levels use", function()
		local used, count = {}, 0
		for n = 1, 1000 do
			local data = level_data(n)
			if not data then break end
			count = n
			for _, def in ipairs(levels.goals(data)) do
				local spec = hud.goal_hint(def, def.count or 9)
				assert_true(spec ~= nil, "level " .. n .. " goal " .. def.kind)
				assert_true(i18n.has(spec.key), "level " .. n .. ": " .. tostring(spec.key))
				local what = def.kind .. (def.item and (":" .. def.item) or "")
				used[what] = true
				if def.kind ~= "collect" then
					assert_true(string.sub(spec.key, 1, 9) == "tutorial.", what .. ": the hint of an element is the line the tutorial says for it")
				end
			end
		end
		assert_true(count >= 300, "read the levels: " .. count)
		for _, want in ipairs({ "collect", "light", "deliver", "drop", "chains", "carpet", "ice", "fog", "break:record_box",
			"break:concrete", "break:noise", "break:balloon", "break:column", "break:boombox", "break:hay" }) do
			assert_true(used[want], "no level has the goal " .. want .. ": a table row nobody sees")
		end
	end)

	it("says for a colour goal what it is and how many are left, in words that need no plural of the thing", function()
		local def = { kind = "collect", color = "blue", count = 40, label = { key = "piece.blue" }, image = "pieces/blue" }
		local spec = hud.goal_hint(def, 23)
		assert_eq(spec.key, "goal.collect")
		assert_eq(spec.vars.n, 23)
		assert_same(spec.vars.name, { key = "piece.blue" })
		i18n.set_language("en")
		assert_eq(i18n.tr(spec), "Blue cassettes: collect 23 more")
		i18n.set_language("ru")
		assert_eq(i18n.tr(spec), "Синие кассеты: собери ещё 23")
		i18n.set_language("ko")
		assert_eq(i18n.tr(spec), "파란 카세트: 23개 더 모아요")
		-- the numbers a Russian ear minds (1, 2-4, 5-20, 21, 22, 25, 11-14) read right: the number is the last word
		for _, lang in ipairs(i18n.LANGUAGES) do
			i18n.set_language(lang)
			for _, n in ipairs({ 1, 2, 4, 5, 11, 12, 14, 21, 22, 25, 101, 112 }) do
				local text = i18n.tr(hud.goal_hint(def, n))
				assert_true(string.find(text, tostring(n), 1, true) ~= nil, lang .. " " .. n .. ": " .. text)
				assert_true(string.find(text, "{", 1, true) == nil, lang .. " " .. n .. ": a placeholder is left in " .. text)
			end
		end
	end)

	it("takes the line the tutorial says for an element goal, and says 'done' for a goal that has nothing left", function()
		local floor = hud.goal_hint({ kind = "light", label = { key = "blocker.dancefloor" } }, 23)
		assert_eq(floor.key, "tutorial.dancefloor_match")
		assert_eq(hud.goal_hint({ kind = "break", item = "concrete", label = { key = "blocker.concrete" } }, 12).key, "tutorial.concrete")
		assert_eq(hud.goal_hint({ kind = "break", item = "record_box", label = { key = "blocker.record_box" } }, 8).key, "tutorial.record_box")
		assert_eq(hud.goal_hint({ kind = "deliver", label = { key = "blocker.mic" } }, 5).key, "tutorial.mic")
		assert_eq(hud.goal_hint({ kind = "drop", label = { key = "blocker.coconut" } }, 5).key, "tutorial.coconut")
		assert_eq(hud.goal_hint({ kind = "chains", label = { key = "blocker.chain" } }, 5).key, "tutorial.chain")
		-- done: any kind
		assert_eq(hud.goal_hint({ kind = "collect", color = "red", label = { key = "piece.red" } }, 0).key, "goal.done")
		assert_eq(hud.goal_hint({ kind = "light", label = { key = "blocker.dancefloor" } }, 0).key, "goal.done")
		-- a goal the table does not know says what it is by its name; garbage says nothing
		assert_eq(hud.goal_hint({ kind = "future", label = { key = "blocker.fog" } }, 3).key, "blocker.fog")
		assert_eq(hud.goal_hint({ kind = "future" }, 3), nil)
		assert_eq(hud.goal_hint(nil, 3), nil)
		-- every line is one the producer can read in a pill: a handful of words, not a rule book
		for _, lang in ipairs(i18n.LANGUAGES) do
			i18n.set_language(lang)
			for _, key in pairs(hud.GOAL_HINT) do assert_true(#i18n.t(key, { n = 99, name = "Blue cassettes" }) <= 96, key .. " " .. lang) end
			for _, key in pairs(hud.GOAL_HINT_BREAK) do assert_true(#i18n.t(key) <= 96, key .. " " .. lang) end
		end
	end)

	-- the sizes of the boards the levels have (W x H), read from the files
	local function board_sizes()
		local seen, list = {}, {}
		for n = 1, 1000 do
			local data = level_data(n)
			if not data then break end
			local key = data.size[1] .. "x" .. data.size[2]
			if not seen[key] then
				seen[key] = true
				list[#list + 1] = { data.size[1], data.size[2] }
			end
		end
		return list
	end

	it("hangs the hint pill from the bottom edge of the panel, above the first cells of every board, inside every window", function()
		local windows = { { 720, 1280 }, { 540, 960 }, { 1170, 2532 }, { 828, 1792 }, { 1920, 1080 }, { 1536, 2048 }, { 2560, 1440 },
			{ 600, 1024 }, { 390, 844 }, { 360, 640 } }
		local sizes = board_sizes()
		assert_true(#sizes >= 15, "the levels have many board shapes: " .. #sizes)
		local tight = 1e9
		for _, size in ipairs(sizes) do
			for _, win in ipairs(windows) do
				local fit, board = board_in(size[1], size[2], win[1], win[2])
				local l = hud.layout(fit, nil, board)
				tight = math.min(tight, l.goals.y0 - board.y1)
				for n = 1, 3 do
					for k, x in ipairs(hud.goal_slots(n).xs) do
						local what = size[1] .. "x" .. size[2] .. " in " .. win[1] .. "x" .. win[2] .. ", tile " .. k .. " of " .. n
						local r = hud.goal_hint_rect(l, l.goals.cx + x, 600)
						assert_true(r.y0 >= board.y1 + 0.5, what .. ": the pill covers a cell (its bottom " .. r.y0 .. ", the cells' top " .. board.y1 .. ")")
						assert_true(r.h >= hud.GOAL_HINT_MIN_H, what .. ": the pill is too thin: " .. r.h)
						assert_true(inside(r, l.safe), what .. ": outside the window")
						-- it hangs from the panel's edge (the picture's own bottom edge is GOAL_PANEL_EDGE above the node's) and
						-- its pointer reaches exactly that edge: nothing of the counters is covered
						assert_near(r.y1 + hud.GOAL_HINT_NOTCH, l.goals.y0 + hud.GOAL_PANEL_EDGE, 1e-6, what)
						assert_true(r.y1 < l.goals.y0 + hud.GOAL_PANEL_EDGE, what)
						-- the pointer stands under the tile, on the pill's straight part
						assert_true(r.tail_x >= r.x0 + 20 - 1e-6 and r.tail_x <= r.x1 - 20 + 1e-6, what .. ": the pointer is off the pill")
						if r.w < 600 then assert_true(math.abs(r.tail_x - (l.goals.cx + x)) < 1e-6, what .. ": the pointer left its tile") end
						-- the pause button and the moves badge are not covered
						assert_false(overlap(r, l.pause), what)
						assert_false(overlap(r, l.moves), what)
					end
				end
			end
		end
		-- the tightest board of the game still leaves room for a readable pill (this is the number the design stands on)
		assert_true(tight >= 44 - 1e-6, "the least room between the panel and the cells: " .. tight)
	end)

	it("keeps a narrow pill under the tile it explains and a wide one inside the window", function()
		local fit, board = board_in(9, 9, 720, 1280)
		local l = hud.layout(fit, nil, board)
		local x = l.goals.cx + hud.goal_slots(3).xs[1]
		local narrow = hud.goal_hint_rect(l, x, 300)
		assert_near(narrow.cx, math.max(x, narrow.w / 2 + hud.GOAL_HINT_MARGIN), 1e-6)
		assert_eq(narrow.w, 300)
		local wide = hud.goal_hint_rect(l, x, 2000)
		assert_true(wide.x0 >= l.safe.x0 and wide.x1 <= l.safe.x1)
		assert_true(wide.w < 2000)
		-- a board that crowds the panel thins the pill but never lets it onto the cells
		local crowded = { x0 = 18, y0 = 200, x1 = 702, y1 = l.goals.y0 - 31, cell = 70 }
		local l2 = hud.layout(fit, nil, crowded)
		local r = hud.goal_hint_rect(l2, x, 400)
		assert_true(r.y0 >= crowded.y1 + 0.5)
		assert_true(r.h < hud.GOAL_HINT_H)
		-- without a board (before it is laid out) the pill has its usual height
		assert_eq(hud.goal_hint_rect(hud.layout(fit, nil, nil), x, 400).h, hud.GOAL_HINT_H)
	end)

	it("shows a hint for a few seconds, one at a time", function()
		local h = hud.goal_hint_new()
		assert_eq(h:shown(), nil)
		assert_false(h:update(1), "nothing shown: nothing runs out")
		assert_true(hud.GOAL_HINT_SECONDS >= 2.5 and hud.GOAL_HINT_SECONDS <= 4, "about three seconds")
		h:show(1)
		assert_eq(h:shown(), 1)
		assert_false(h:update(hud.GOAL_HINT_SECONDS - 0.5))
		assert_eq(h:shown(), 1)
		-- another tile: the first one is replaced, and the clock starts again
		h:show(2)
		assert_eq(h:shown(), 2)
		assert_false(h:update(hud.GOAL_HINT_SECONDS - 0.5))
		assert_eq(h:shown(), 2, "the second hint has its own full time")
		assert_true(h:update(0.6), "it runs out")
		assert_eq(h:shown(), nil)
		assert_false(h:update(1))
		-- the same tile again renews the time
		h:show(1)
		h:update(hud.GOAL_HINT_SECONDS - 0.1)
		h:show(1)
		assert_false(h:update(hud.GOAL_HINT_SECONDS - 0.1))
		-- hide says whether anything was shown
		assert_eq(h:hide(), 1)
		assert_eq(h:hide(), nil)
		assert_eq(h:shown(), nil)
	end)
end)
