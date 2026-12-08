-- Shop: booster packs and the lives refill for coins (meta rules), coin
-- packs through the store service (client/services/iap.lua: the web demo
-- honestly says "not available", a debug build grants them at once) and a
-- free gift for watching a video (client/services/ads.lua, placement
-- "shop_gift": debug only).
-- params = {tab = "boosters" | "coins", focus = booster id to highlight}
-- The boosters tab is a shelf, not the whole catalogue: every open pack and ONE closed pack (the one that opens next,
-- with its "Unlocks at level N" plate) and under it how many more are still hidden (views.shop_shelf).
-- QA targets: pack_<id> (an open pack only), refill, tab_boosters, tab_coins, product_<id>, gift, close.

local app = require("client.app")
local i18n = require("client.i18n")
local views = require("client.views")
local ui = require("client.ui")
local iap = require("client.services.iap")
local ads = require("client.services.ads")
local analytics = require("client.services.analytics")
local kit = require("gui.kit")
local platform = require("client.platform")

local M = {}

-- The web demo says it is a demo; the Android app (store and videos not connected yet) says they come with an update.
local function demo_key(web_key, app_key)
	return platform.is_html5() and web_key or app_key
end

M.rebuild_on_meta = true

local W = 680
-- The panel height follows the content (a tab with more cards or rows than fits gets a taller panel); the host
-- then slides and shrinks it onto the screen (e:fit through kit.panel opts.fit), so nothing is cut off. H_MIN is
-- the floor of the coins tab; the boosters tab follows its shelf alone (boosters_height).
local H_MIN = 900
local HEAD = 156 -- from the panel top to the first content row (ribbon, coins pill, tabs)
local FOOT = 30 -- free space kept under the last row

local function coins_fly(e, n, x, y)
	if not e.pill then return end
	local px, py = kit.abs(e.pill.x - 74, e.pill.y)
	local flyers = math.max(3, math.min(8, math.ceil(n / 150)))
	local shown = e.shown_coins or app.meta:coins()
	local from = shown
	e.busy = true
	local target = app.meta:coins()
	local step = (target - from) / flyers
	for i = 1, flyers do
		e.fx:fly({ image = "ui/icons/coin", size = 60, from = { x + (i - 1) * 6, y }, to = { px, py },
			delay = (i - 1) * 0.07, arc = 120 + i * 12, trail = "#FFE066",
			on_land = function()
				-- the flight outlives the window when it is closed meanwhile: the pill is gone with it
				if e.closing then return end
				shown = math.floor(from + step * i + 0.5)
				if i == flyers then shown = target end
				e.shown_coins = shown
				kit.set_coins(e, e.pill, shown)
				e.fx:pop(e.pill.icon, 0.3, 0.25)
				e.fx:sfx("coin", nil, 0.06)
				if i == flyers then
					e.busy = false
					e.shown_coins = nil
					e:rebuild()
				end
			end })
	end
end

local function buy_pack(e, b, x, y, node)
	local res, why = app.meta:buy_booster_pack(b.id)
	if not res then
		kit.sfx("swap_fail")
		if node then e.fx:shake(node, 12, 0.4) end
		app.toast_key(why == "locked" and "start.locked" or "common.not_enough_coins",
			{ n = b.unlock_level }, { color = "pink" })
		if why == "not_enough_coins" and e.state.tab ~= "coins" then
			e.fx:after(0.5, function()
				if not e.closing then
					e.state.tab = "coins"
					e:rebuild()
				end
			end)
		end
		return
	end
	app.commit("booster_pack")
	analytics.log("booster_buy", { id = b.id, count = res.count, price = res.price })
	kit.sfx("booster")
	local ax, ay = kit.abs(x, y)
	e.fx:burst(ax, ay, { count = 12, radius = 120 })
	e.fx:float_text(i18n.t("shop.pack_got", { n = res.count, name = i18n.t("booster." .. b.id) }), ax, ay + 60,
		{ size = 34, outline = "#8B45FF" })
	e.fx:pop(node, 0.18, 0.3)
	-- the spent coins leave the pill
	if e.pill then
		local px, py = kit.abs(e.pill.x - 74, e.pill.y)
		e.fx:fly({ image = "ui/icons/coin", size = 48, from = { px, py }, to = { kit.abs(x, y) }, arc = -80, dur = 0.4 })
	end
end

local function refill(e, x, y, node)
	local ok, why = app.meta:refill_lives(app.now())
	if not ok then
		kit.sfx("swap_fail")
		if node then e.fx:shake(node, 12, 0.4) end
		local key = why == "full" and "shop.lives_full" or (why == "infinite_active" and "shop.infinite_on" or "common.not_enough_coins")
		app.toast_key(key, nil, { color = "pink" })
		return
	end
	app.commit("refill_lives")
	analytics.log("lives_refill", { price = require("meta.config").lives.refill_price })
	kit.sfx("unlock")
	local ax, ay = kit.abs(x, y)
	e.fx:burst(ax, ay, { count = 12, radius = 120, colors = { "#FFFFFF", "#FFB3C7", "#FF4D8D" } })
	app.toast_key("lives.refilled", nil, { color = "green" })
end

local function buy_product(e, p, x, y, node)
	if not p.available then
		kit.sfx("swap_fail")
		e.fx:shake(node, 10, 0.35)
		app.toast_key(demo_key("shop.iap_unavailable", "shop.iap_unavailable_app"), nil, { color = "blue", duration = 2.5 })
		return
	end
	local before = app.meta:coins()
	e.shown_coins = before
	iap.buy(p.id, function(ok, reason)
		if not ok then
			e.shown_coins = nil
			app.toast_key(reason == "unavailable" and demo_key("shop.iap_unavailable", "shop.iap_unavailable_app") or "common.error", nil, { color = "pink" })
			return
		end
		kit.sfx("win")
		app.toast_key("shop.bought", nil, { color = "gold" })
		local ax, ay = kit.abs(x, y)
		e.fx:burst(ax, ay, { count = 16, radius = 150 })
		coins_fly(e, app.meta:coins() - before, ax, ay)
	end)
end

local function gift(e, x, y, node)
	if not ads.can_show("shop_gift") then
		kit.sfx("swap_fail")
		e.fx:shake(node, 10, 0.35)
		app.toast_key(demo_key("shop.gift_unavailable", "shop.gift_unavailable_app"), nil, { color = "blue" })
		return
	end
	local wait = ads.cooldown_left("shop_gift", app.now())
	if wait > 0 then
		kit.sfx("swap_fail")
		app.toast_key("shop.gift_wait", { time = i18n.duration(wait) }, { color = "blue" })
		return
	end
	ads.show_rewarded("shop_gift", function(ok)
		if not ok then return end
		ads.mark_rewarded("shop_gift", app.now())
		local r = ads.REWARDS.shop_gift
		local before = app.meta:coins()
		e.shown_coins = before
		app.meta:grant(r, "ad_shop_gift", app.now())
		app.commit("ad_gift")
		kit.sfx("chest_open")
		app.toast_key("shop.gift_got", { n = r.coins or 0 }, { color = "gold" })
		coins_fly(e, app.meta:coins() - before, kit.abs(x, y))
	end)
end

-- boosters tab ------------------------------------------------------------------------------

local CARD_W, CARD_H, CARD_STEP = 300, 214, 222
local LATER_H = 48 -- room for the line "N more will unlock later" under the row of the closed pack
local PRODUCT_STEP = 146

-- One pack: the name on top (two lines when it is long), the picture, "x3" and the stock, the
-- price button (or what unlocks it).
local function booster_card(e, body, b, x, y, focus)
	local s = e.ui
	local hl = focus == b.id
	local card = s:round(body, x, y, CARD_W, CARD_H, hl and "gold" or "#E3D9FF", { radius = 30 })
	local inner = s:round(card, 0, 0, CARD_W - 10, CARD_H - 10, b.unlocked and "white" or "#F6F3FB", { radius = 26 })
	kit.label(e, inner, i18n.t("booster." .. b.id), 0, 74, {
		font = "button", size = 22, color = b.unlocked and "text" or "text_soft", max_width = CARD_W - 40, lines = 2,
	})
	local icon = kit.booster_icon(e, inner, b.id, -86, 10, 96)
	s:text(inner, "×" .. b.size, 44, 26, { font = "number", size = 44, color = "purple", max_width = 130 })
	if not b.unlocked then
		gui.set_color(icon, vmath.vector4(0.75, 0.72, 0.85, 0.45))
		kit.lock(e, inner, -86, 10, 56)
		kit.badge(e, inner, 0, -62, i18n.t("start.locked", { n = b.unlock_level }), "text_soft", { w = 258, h = 50, size = 20 })
		return card
	end
	s:text(inner, i18n.t("shop.owned", { n = b.count }), 44, -12, { font = "small", size = 21, color = "text_soft", max_width = 150 })
	local btn = kit.price_button(e, { parent = inner, x = 0, y = -62, w = 252, h = 74, price = b.price, sfx = false,
		on_click = function() buy_pack(e, b, x, y, card) end })
	if not b.affordable then gui.set_color(btn.node, vmath.vector4(1, 1, 1, 0.7)) end
	e:target("pack_" .. b.id, x, y - 62)
	if hl and e.first then
		e:later(0.3, function() e.fx:pop(card, 0.12, 0.35) end)
	end
	return card
end

local function refill_card(e, body, x, y)
	local s = e.ui
	local o = views.refill(app.meta, app.now())
	local card = s:round(body, x, y, CARD_W, CARD_H, "#FFC2D6", { radius = 30 })
	local inner = s:round(card, 0, 0, CARD_W - 10, CARD_H - 10, "white", { radius = 26 })
	kit.label(e, inner, i18n.t("shop.refill"), 0, 74, { font = "button", size = 22, color = "text", max_width = CARD_W - 40, lines = 2 })
	kit.icon(e, inner, "ui/icons/heart", -86, 10, 92, "pink")
	local l = app.meta:lives(app.now())
	s:text(inner, l.count .. "/" .. l.max, 44, 14, { font = "number", size = 44, color = "pink", max_width = 130 })
	if o.available then
		kit.price_button(e, { parent = inner, x = 0, y = -62, w = 252, h = 74, price = o.price, sfx = false,
			on_click = function() refill(e, x, y, card) end })
		e:target("refill", x, y - 62)
	else
		kit.badge(e, inner, 0, -62, i18n.t(o.reason == "infinite_active" and "shop.infinite_on" or "shop.lives_full"), "green",
			{ w = 258, h = 60, size = 22 })
	end
end

-- The shelf of the boosters tab: every open pack and the one closed pack that opens next (views.shop_shelf), `later` =
-- how many more closed ones are left out. Computed once per build: the panel height and the cards read the same shelf.
local function shelf()
	return views.shop_shelf(views.shop_boosters(app.meta))
end

-- Two cards a row, the lives card after the last pack. When packs are left out, a line under the row of the closed
-- pack (the last card) says how many, and whatever comes below that row (the lives card) moves down by LATER_H.
local function build_boosters(e, body, top, shown, later)
	local focus = e.params.focus
	local n = #shown
	local last_row = math.floor((n - 1) / 2)
	local function cell(i) -- i from 0
		local row = math.floor(i / 2)
		local y = top - 116 - row * CARD_STEP
		if later > 0 and row > last_row then y = y - LATER_H end
		return i % 2 == 0 and -160 or 160, y
	end
	for i, b in ipairs(shown) do
		local x, y = cell(i - 1)
		booster_card(e, body, b, x, y, focus)
	end
	if later > 0 then
		local _, y = cell(n - 1)
		e.ui:text(body, i18n.t("shop.more_later", { n = later }), 0, y - CARD_H / 2 - LATER_H / 2 - 4, {
			font = "small", size = 22, color = "text_soft", max_width = W - 120,
		})
	end
	refill_card(e, body, cell(n))
end

-- coins tab -------------------------------------------------------------------------------------

local PRODUCT_ICON = {
	starter_pack = "ui/icons/gift",
	coins_small = "ui/icons/coin",
	coins_medium = "ui/icons/coin",
	coins_large = "ui/icons/chest_open",
	piggy_bank = "ui/icons/chest_closed",
}

local function product_row(e, body, p, y)
	local s = e.ui
	local rw, rh = 600, 132
	local color = p.color == "pink" and "#FFC2D6" or (p.color == "purple" and "#DCC8FF" or "#FFE3A3")
	local row = s:round(body, 0, y, rw, rh, color, { radius = 30 })
	local inner = s:round(row, 0, 0, rw - 10, rh - 10, "white", { radius = 26 })
	local icon = kit.icon(e, inner, PRODUCT_ICON[p.id] or "ui/icons/coin", -236, 4, p.id == "coins_medium" and 92 or 100, "coin")
	if p.id == "coins_medium" then
		kit.icon(e, inner, "ui/icons/coin", -210, -14, 70, "coin")
	end
	local two = #p.boosters > 0
	s:text(inner, i18n.t(p.name), -170, two and 36 or 24, { font = "button", size = 26, color = "text", pivot = gui.PIVOT_W, max_width = 250 })
	-- contents: coins (+ unlimited lives), then the boosters on a second line
	local ly = two and -2 or -20
	kit.icon(e, inner, "ui/icons/coin", -154, ly, 34, "coin")
	s:text(inner, i18n.number(p.coins), -132, ly + 1, { font = "number", size = 26, color = "gold", pivot = gui.PIVOT_W, max_width = 96 })
	if p.infinite_minutes > 0 then
		kit.icon(e, inner, "ui/icons/heart_infinite", -16, ly, 36, "pink")
		s:text(inner, i18n.t("shop.minutes", { n = p.infinite_minutes }), 4, ly, {
			font = "number", size = 20, color = "pink", pivot = gui.PIVOT_W, max_width = 96,
		})
	end
	local cx = -170
	for _, b in ipairs(p.boosters) do
		kit.booster_icon(e, inner, b.id, cx + 16, -40, 36)
		s:text(inner, "×" .. b.count, cx + 36, -40, { font = "number", size = 20, color = "purple", pivot = gui.PIVOT_W })
		cx = cx + 76
	end
	if p.best then
		local badge = kit.badge(e, row, -rw / 2 + 60, rh / 2 - 4, i18n.t("shop.best"), "pink", { w = 96, h = 38, size = 20 })
		gui.set_euler(badge, vmath.vector3(0, 0, 8))
	end
	local btn = s:button({ parent = inner, x = 196, y = 0, w = 176, h = 92, style = p.available and "gold" or "white",
		text = p.price, text_size = 32, sfx = false, on_click = function() buy_product(e, p, 196, y, row) end })
	if not p.available then
		-- honest: the store is not there (web demo); the price stays readable, the lock says why it is dim
		gui.set_color(btn.node, vmath.vector4(1, 1, 1, 0.8))
		if btn.label then gui.set_position(btn.label, vmath.vector3(18, 6, 0)) end
		kit.lock(e, btn.node, -52, 4, 38)
	end
	e:target("product_" .. p.id, 196, y)
	return row
end

local function gift_row(e, body, y)
	local s = e.ui
	local rw, rh = 600, 132
	local avail = ads.can_show("shop_gift")
	-- the offer is on screen: logged once per visit of the window (e.state outlives a rebuild)
	if not e.state.ad_offer_logged then
		e.state.ad_offer_logged = true
		ads.offer_shown("shop_gift")
	end
	local row = s:round(body, 0, y, rw, rh, "#BDF5CF", { radius = 30 })
	local inner = s:round(row, 0, 0, rw - 10, rh - 10, "white", { radius = 26 })
	local g = kit.icon(e, inner, "ui/icons/gift", -236, 4, 100, "green")
	if avail then kit.wiggle(g, 0.06, 1.0) end
	s:text(inner, i18n.t("shop.gift"), -170, 26, { font = "button", size = 26, color = "text", pivot = gui.PIVOT_W, max_width = 250 })
	local r = ads.REWARDS.shop_gift or {}
	kit.icon(e, inner, "ui/icons/coin", -154, -18, 34, "coin")
	s:text(inner, "+" .. i18n.number(r.coins or 0), -132, -17, { font = "number", size = 26, color = "gold", pivot = gui.PIVOT_W })
	local btn
	if avail then
		btn = s:button({ parent = inner, x = 196, y = 0, w = 176, h = 92, style = "green", sfx = false,
			on_click = function() gift(e, 196, y, row) end })
		-- the words wrap onto a second line before they shrink ("Watch a video" / "Посмотри видео")
		local edge = ui.STYLES.green[4]
		kit.label(e, btn.node, i18n.t("shop.gift_desc"), 0, 6, { font = "button", size = 26, color = "white",
			outline = edge, shadow = edge, max_width = 152 })
	else
		btn = s:button({ parent = inner, x = 196, y = 0, w = 176, h = 92, style = "white", text = i18n.t("nav.soon"), text_size = 30,
			sfx = false, on_click = function() gift(e, 196, y, row) end })
		gui.set_color(btn.node, vmath.vector4(1, 1, 1, 0.8))
	end
	e:target("gift", 196, y)
end

local function build_coins(e, body, top)
	local s = e.ui
	local avail = iap.available()
	local list = views.shop_products(iap.PRODUCTS, avail)
	-- the honest note comes first: no store in the web demo (a debug build grants test purchases)
	local note = s:round(body, 0, top - 34, W - 80, 56, avail and "#EFE3FF" or "#FFE9F1", { radius = 26 })
	s:text(note, avail and i18n.t("shop.debug_grant") or i18n.t(demo_key("shop.demo", "shop.demo_app")), 0, 1, {
		font = "small", size = 22, color = avail and "purple" or "pink", max_width = W - 120,
	})
	local y = top - 134
	for _, p in ipairs(list) do
		product_row(e, body, p, y)
		y = y - PRODUCT_STEP
	end
	gift_row(e, body, y)
end

-- Panel height for the cards of the boosters tab (n packs shown + the lives card, and the line under the closed pack
-- when `later` packs are left out) and the rows of the coins tab.
local function boosters_height(n, later)
	local rows = math.ceil((n + 1) / 2)
	return HEAD + 116 + CARD_H / 2 + (rows - 1) * CARD_STEP + FOOT + (later > 0 and LATER_H or 0)
end

local function coins_height(n)
	return HEAD + 134 + n * PRODUCT_STEP + 66 + FOOT
end

function M.build(e)
	local s = e.ui
	local st = e.state
	st.tab = st.tab or e.params.tab or "boosters"
	local H = H_MIN
	local shown, later
	if st.tab == "coins" then
		H = math.max(H, coins_height(#views.shop_products(iap.PRODUCTS, iap.available())))
	else
		-- the boosters tab hugs its shelf: a new player (one closed pack) gets a short panel, not H_MIN
		shown, later = shelf()
		H = boosters_height(#shown, later)
	end
	local body, hh = kit.panel(e, W, H, { title = { key = "shop.title" }, fit = true })
	e.pill = kit.coins_pill(e, body, -W / 2 + 150, hh - 96, e.shown_coins or app.meta:coins())
	local tabs_y = hh - 96
	kit.segmented(e, body, 80, tabs_y, 320, {
		{ id = "boosters", text = i18n.t("shop.tab_boosters") },
		{ id = "coins", text = i18n.t("shop.tab_coins") },
	}, st.tab, function(id)
		st.tab = id
		e:rebuild()
	end, { h = 84, text_size = 26, targets = "tab" })
	local top = tabs_y - 60
	if st.tab == "coins" then
		build_coins(e, body, top)
	else
		build_boosters(e, body, top, shown, later)
	end
end

function M.update(e, dt)
	kit.update_bit(e, dt)
end

return M
