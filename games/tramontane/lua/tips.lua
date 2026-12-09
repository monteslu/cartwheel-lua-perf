-- Tramontane tooltips (boardkit/bk_tip.lua): whatever a person's cursor is on, or the pointer rests on, in words
-- beside it (the C game's tips.h and tips.c). main.lua hands over where things are this frame.
--
-- The inventory (KINDS):
--   wind    a wind card (in a fleet's hand or waiting): its arrows as its holder sails them, whose it is, where it
--           goes next, its pennant (its face, close up)
--   ship    a ship on the chart or sunk beside it: whose, flagship or cutter, what it is for, where each of its
--           fleet's winds can take it now
--   square  a square of the chart: open water or a harbour, and what sailing there does when it is on offer
--   seat    a fleet's panel: who sails it, ships afloat, wins
--   fleet   the ship marks in a panel: the flagship and cutters afloat or sunk
--   wins    a fleet's wins this match
--
-- Tramontane's cursor is its own (match.lua's picks), so the kit's select here only mirrors it: its targets are the
-- picks at their canvas points and the person's target is placed on the match's cursor each frame. It is never fed
-- or ticked: the match reads its own actions as before.
--
-- The view handed over each frame (v): camera and vx, vy, vw, vh (the table's camera and the rectangle it fills,
-- canvas px), pick_px (each pick's canvas point, x, y pairs), card_shown[c + 1] = { x, y, z } (where each wind card
-- lies now), card_face[c + 1], shown[i + 1] = { x, y, z } and ship_cell[i + 1] for the ten ships (0 Crimson's
-- flagship, 1..4 its cutters, 5 Cobalt's flagship, 6..9 its cutters), panel = { x, y, w, h } twice, unit (the HUD's
-- unit the panels are drawn in) and seat_label[1..2].
local cw = cw
local art = require "art"
local R = require "rules"
local match = require "match"
local bk = require "boardkit.bk_game"
local bk_select = require "boardkit.bk_select"
local tip = require "boardkit.bk_tip"
local min, max, abs = math.min, math.max, math.abs

local M = {}
local KINDS = { "wind", "ship", "square", "seat", "fleet", "wins" }
local FACES = { "wind" }
local SIDE = { "Crimson", "Cobalt" }
local TIP_SHIPS = 10
local PH_WIND, PH_SHIP, PH_TARGET, PH_OVER = match.PH_WIND, match.PH_SHIP, match.PH_TARGET, match.PH_OVER
local CARD_W, CARD_H = match.CARD_W, match.CARD_H

local TH_PICK, TH_CARD, TH_SHIP, TH_CELL, TH_SEAT, TH_FLEET, TH_WINS = 0, 1, 2, 3, 4, 5, 6

local T = persist.tm_tips
if not T then
  T = { tip = nil, sel = nil }
  persist.tm_tips = T
end
-- this frame's (rebuilt every frame the tips are drawn)
local F = { m = nil, v = nil, picks = {}, npicks = 0, reg_what = {}, reg_a = {}, nreg = 0, pts = {}, cells_stamp = 0 }

-- the rules in words (tip.rule_expect): every face with a rule says it in words, from the rules' own data; the kit's
-- control BK_TIP_DROP_RULE=<item> leaves one item's rule words out, which must fail
local function rule_item(id) return "wind" .. id end
local function drop_rule(id) return tip.rule_dropped(rule_item(id)) end

local function screen(x, y, z)
  local v = F.v
  local sx, sy = cw.camera3d_world_to_screen(v.camera, v.vx, v.vy, v.vw, v.vh, x, y, z)
  return sx, sy
end
-- the canvas box of a flat rectangle on the table about a point: x, y, w, h
local function box_of(cx, cy, cz, hx, hz)
  local ax, ay = screen(cx - hx, cy, cz - hz)
  local bx, by = screen(cx + hx, cy, cz + hz)
  local dx, dy = screen(cx - hx, cy, cz + hz)
  local ex, ey = screen(cx + hx, cy, cz - hz)
  local x0, x1 = min(ax, bx, dx, ex), max(ax, bx, dx, ex)
  local y0, y1 = min(ay, by, dy, ey), max(ay, by, dy, ey)
  return x0, y0, x1 - x0, y1 - y0
end
local function accent(t, side)
  local a = t.accent
  a[1], a[2], a[3] = art.fleet_color(side)
  a[4] = 1
end
local function ship_side(ship) return ship < 5 and 0 or 1 end
local function ship_flag(ship) return ship == 0 or ship == 5 end
local function ship_on(cell)
  for i = 0, TIP_SHIPS - 1 do
    if F.v.ship_cell[i + 1] == cell then return i end
  end
  return -1
end
-- the fleet holding a wind, or nil
local function in_hand(s, card)
  local h = s.hand
  for p = 0, 1 do
    for j = 1, 2 do
      if h[p * 2 + j] == card then return p end
    end
  end
  return nil
end

-- one arrow in words, as the holder sails it: "1 forward and 1 left"
local function arrow_words(dx, dy)
  local a, b = "", ""
  if dy ~= 0 then a = string.format("%d %s", abs(dy), dy > 0 and "forward" or "back") end
  if dx ~= 0 then b = string.format("%d %s", abs(dx), dx > 0 and "right" or "left") end
  return a .. ((a ~= "" and b ~= "") and " and " or "") .. b
end

-- a wind's arrows in words, from the rules' own table (worked out once a wind: the table never changes)
local moves_words = {}
local function wind_moves(card)
  local m = moves_words[card]
  if not m then
    local w = R.wind_def(card)
    local parts = {}
    for k = 1, w.n do parts[k] = arrow_words(w.d[k][1], w.d[k][2]) end
    m = table.concat(parts, "; "):sub(1, 111)
    moves_words[card] = m
  end
  return m
end

local function say_wind(s, card, t)
  local w = R.wind_def(card)
  t.kind = "wind"
  tip.title(t, "%s wind", w.name)
  if not drop_rule(card) then tip.line(t, "Sails a ship %s", wind_moves(card)) end
  local side = in_hand(s, card)
  if side then
    accent(t, side)
    tip.line(t, "%s's; once used it goes to %s", SIDE[side + 1], SIDE[2 - side])
  elseif s.side == card then
    tip.line(t, "Waiting: %s takes it after the next sail", SIDE[s.to_move + 1])
  end
  if s.ply == 0 then tip.line(t, "Pennant %s: if it waits first, %s sails first", SIDE[w.pennant + 1], SIDE[w.pennant + 1]) end
  tip.card(t, F.v.card_face[card + 1])
  t.face_aspect = CARD_W / CARD_H
end

-- squares a ship's fleet can reach with each of its winds now: "Bora 2, Ebb none"
local function ship_reach(s, ship, t)
  local side, from = ship_side(ship), F.v.ship_cell[ship + 1]
  local b = ""
  for j = 1, 2 do
    local card, n, sink = s.hand[side * 2 + j], 0, 0
    local w = R.wind_def(card)
    for k = 0, w.n - 1 do
      local to = R.target(side, card, k, from)
      if to >= 0 and R.owner(s.cell[to + 1]) ~= side then
        n = n + 1
        if R.owner(s.cell[to + 1]) == 1 - side then sink = sink + 1 end
      end
    end
    local one
    if sink > 0 then one = string.format("%s %d (sinks %d)", w.name, n, sink)
    elseif n > 0 then one = string.format("%s %d", w.name, n)
    else one = string.format("%s none", w.name) end
    b = b .. (j > 1 and ", " or "") .. one
  end
  tip.line(t, "Squares it can sail to: %s", b:sub(1, 111))
end

local function say_ship(s, ship, t)
  local side, cell = ship_side(ship), F.v.ship_cell[ship + 1]
  t.kind = "ship"
  accent(t, side)
  tip.title(t, "%s %s%s", SIDE[side + 1], ship_flag(ship) and "lead boat" or "boat", cell < 0 and ", sunk" or "")
  if ship_flag(ship) then
    tip.line(t, "Lose it and %s loses", SIDE[side + 1])
    tip.line(t, "Sail it into the %s harbour to win", SIDE[2 - side])
  else
    tip.line(t, "Sails by the winds like the lead boat; sinks an enemy boat by sailing onto it")
  end
  if cell < 0 then
    tip.line(t, "Out of the game")
    return
  end
  ship_reach(s, ship, t)
  if F.m.phase == PH_SHIP and s.to_move == side then
    for i = 1, F.npicks do
      if F.picks[i].cell == cell then tip.line(t, "Choose it to sail by %s", R.wind_def(F.m.card).name) end
    end
  end
end

local function say_cell(s, cell, t)
  t.kind = "square"
  local h = cell == R.harbour(0) and 0 or cell == R.harbour(1) and 1 or -1
  if h >= 0 then
    accent(t, h)
    tip.title(t, "%s's harbour", SIDE[h + 1])
    tip.line(t, "%s wins by sailing its lead boat in here", SIDE[2 - h])
  else
    tip.title(t, "Open water")
  end
  local o = R.owner(s.cell[cell + 1])
  if o >= 0 then tip.line(t, "%s's %s stands here", SIDE[o + 1], R.is_flag(s.cell[cell + 1]) and "lead boat" or "boat")
  else tip.line(t, "Empty") end
  if F.m.phase == PH_TARGET then
    for i = 1, F.npicks do
      if F.picks[i].cell == cell then
        local mv = F.picks[i].move
        local from, cap = R.move_from(mv), R.move_captured(mv)
        local flag = R.is_flag(s.cell[from + 1])
        tip.line(t, "On offer: the %s %s sails here by %s", SIDE[s.to_move + 1], flag and "lead boat" or "boat", R.wind_def(R.move_card(mv)).name)
        if cap ~= 0 then tip.line(t, "It sinks the %s %s", SIDE[2 - s.to_move], R.is_flag(cap) and "lead boat: that wins" or "boat")
        elseif flag and cell == R.harbour(1 - s.to_move) then tip.line(t, "It takes the harbour: that wins") end
      end
    end
  end
end

local function say_pick(s, i, t)
  local p = F.picks[i + 1]
  if F.m.phase == PH_WIND then
    say_wind(s, p.card, t)
    if p.move ~= bk.MOVE_NONE then tip.line(t, "No sail is possible: choose it to give it away") end
  elseif F.m.phase == PH_SHIP then
    local ship = ship_on(p.cell)
    if ship >= 0 then say_ship(s, ship, t) else say_cell(s, p.cell, t) end
  else
    say_cell(s, p.cell, t)
  end
end

local function say(what, a, t)
  local s = F.m.st
  if what == TH_PICK then say_pick(s, a, t)
  elseif what == TH_CARD then say_wind(s, a, t)
  elseif what == TH_SHIP then say_ship(s, a, t)
  elseif what == TH_CELL then say_cell(s, a, t)
  elseif what == TH_SEAT then
    local side = a
    t.kind = "seat"
    accent(t, side)
    tip.title(t, "%s fleet%s", SIDE[side + 1], (s.to_move == side and F.m.phase ~= PH_OVER) and ", to sail" or "")
    tip.line(t, "Sailed by %s", F.v.seat_label[side + 1])
    tip.line(t, "Ships afloat: %d of 5", R.ships(s, side))
    tip.line(t, "Winds in hand: %s and %s", R.wind_def(s.hand[side * 2 + 1]).name, R.wind_def(s.hand[side * 2 + 2]).name)
    tip.line(t, "Wins this match: %d", F.m.wins[side + 1])
  elseif what == TH_FLEET then
    local side = a
    local flag = R.flag_at(s, side) >= 0
    local cut = R.ships(s, side) - (flag and 1 or 0)
    t.kind = "fleet"
    accent(t, side)
    tip.title(t, "%s's ships", SIDE[side + 1])
    tip.line(t, "Lead boat %s (the tall three-master): lose it and the game is lost", flag and "afloat" or "sunk")
    tip.line(t, "Boats afloat: %d of 4 (faded marks are sunk)", cut)
  else
    local side = a
    t.kind = "wins"
    accent(t, side)
    tip.title(t, "%s's wins: %d", SIDE[side + 1], F.m.wins[side + 1])
    tip.line(t, "Games won this match; %d drawn", F.m.wins[3])
    tip.line(t, "A game is won by sinking the other lead boat or taking its harbour")
  end
  return true
end

-- The kit asks for the words of the thing in focus every frame, and of every thing now and then. The words depend
-- only on the match (its position, by the rules' own key, and where the turn stands), on which thing a region or a
-- pick is this frame and, for the things on the table, on the view's ships and card faces. So each thing's words are
-- kept and built again only when one of those changes.
local words = {}
local function match_stamp(m)
  local s = m.st
  return s.ply | m.phase << 10 | (m.cursor + 1) << 14 | (m.card + 1) << 20 | (m.from + 1) << 26 | m.games << 32 | (m.wins[1] + m.wins[2] + m.wins[3]) << 44 | s.result << 56
end
local function said(what, a, th, t)
  local stamp, pos, key = match_stamp(F.m), F.m.st.key, what * 64 + a
  local w = words[th]
  if not w then
    w = { stamp = nil, pos = nil, key = nil, cells = nil, text = tip.new_text() }
    words[th] = w
  end
  if w.stamp ~= stamp or w.pos ~= pos or w.key ~= key or (what ~= TH_SEAT and what ~= TH_FLEET and what ~= TH_WINS and w.cells ~= F.cells_stamp) then
    tip.clear_text(w.text)
    say(what, a, w.text)
    w.stamp, w.pos, w.key, w.cells = stamp, pos, key, F.cells_stamp
  end
  local x = w.text
  t.kind, t.title, t.nlines, t.face, t.face_aspect, t.card_face, t.use_card = x.kind, x.title, x.nlines, x.face, x.face_aspect, x.card_face, x.use_card
  t.accent[1], t.accent[2], t.accent[3], t.accent[4] = x.accent[1], x.accent[2], x.accent[3], x.accent[4]
  for i = 1, x.nlines do t.lines[i] = x.lines[i] end
  return true
end

local function describe(th, t)
  if not F.m or not F.v then
    t.absent = true
    return false
  end
  if th >= tip.REGION then
    local id = th - tip.REGION
    if id >= F.nreg then
      t.absent = true
      return false
    end
    return said(F.reg_what[id + 1], F.reg_a[id + 1], th, t)
  end
  if th >= F.npicks then
    t.absent = true
    return false
  end
  return said(TH_PICK, th, th, t)
end

local function region(what, a, x, y, w, h)
  if not (w > 0) or not (h > 0) then return end
  local sx, sy = cw.r2d_canvas_size()
  if x + w < 0 or y + h < 0 or x > sx or y > sy then return end
  if F.nreg >= tip.REGIONS_MAX then error("tramontane: more than " .. tip.REGIONS_MAX .. " tooltip regions") end
  F.reg_what[F.nreg + 1], F.reg_a[F.nreg + 1] = what, a
  tip.region(T.tip, F.nreg, x, y, w, h)
  F.nreg = F.nreg + 1
end

-- in init, after the game's actions
function M.init(act)
  T.sel = bk_select.new{ left = act[match.A_LEFT], right = act[match.A_RIGHT], up = act[match.A_UP], down = act[match.A_DOWN],
                         confirm = act[match.A_CONFIRM], back = act[match.A_BACK] }
  T.tip = tip.new{ describe = function(th, t) return persist.tm_tips.describe(th, t) end, kinds = KINDS, face_kinds = FACES, radius = 40 }
end
T.describe = describe -- through persist: a reload replaces it

local audit_text = tip.new_text()
local function audit_rules(s)
  tip.rules_reset()
  for c = 0, R.CARDS - 1 do
    tip.clear_text(audit_text)
    say_wind(s, c, audit_text)
    tip.rule_expect(audit_text, rule_item(c), wind_moves(c))
  end
end

-- a card, a menu or the result over the table
function M.hide(dt)
  F.nreg, F.npicks = 0, 0
  if T.tip then tip.hide(T.tip, dt) end
end

-- in the HUD pass, last
function M.draw(m, v, dt)
  F.m, F.v = m, v
  F.nreg = 0
  local s = m.st
  local sx, sy = cw.r2d_canvas_size()
  F.npicks = match.picks(m, F.picks)
  -- what a table thing's words also read from the view: each ship's square and the face each wind shows
  local cs = 0
  for i = 1, TIP_SHIPS do cs = cs * 31 + v.ship_cell[i] + 2 end
  for c = 1, R.CARDS do cs = (cs * 3 + v.card_face[c]) & 0xffffffffffff end
  F.cells_stamp = cs
  if tip.rules_on() then audit_rules(s) end
  -- the kit's cursor mirrors the match's: the picks at their canvas points
  local pts = F.pts
  for i = 1, F.npicks do pts[i * 3 - 2], pts[i * 3 - 1], pts[i * 3] = v.pick_px[i * 2 - 1], v.pick_px[i * 2], 0 end
  for i = F.npicks * 3 + 1, #pts do pts[i] = nil end
  cw.cursors_set_points(bk_select.cursors(T.sel), pts)
  -- the table: the squares, the winds in play, then the ships (later wins under the pointer)
  for c = 0, R.CELLS - 1 do
    local x, z = match.cell_world(c)
    region(TH_CELL, c, box_of(x, 0, z, 0.47, 0.47))
  end
  for c = 0, R.CARDS - 1 do
    if in_hand(s, c) or s.side == c then
      local at = v.card_shown[c + 1]
      region(TH_CARD, c, box_of(at[1], at[2], at[3], CARD_W * 0.5, CARD_H * 0.5))
    end
  end
  for i = 0, TIP_SHIPS - 1 do
    local a = v.shown[i + 1]
    region(TH_SHIP, i, box_of(a[1], a[2] + 0.15, a[3], 0.36, 0.36))
  end
  -- the panels: the whole panel, then the fleet's marks and the wins in it
  local u = v.unit
  for side = 0, 1 do
    local r = v.panel[side + 1]
    region(TH_SEAT, side, r[1], r[2], r[3], r[4])
    region(TH_FLEET, side, r[1] + u * 0.5, r[2] + u * 2.1, u * 9.0, u * 2.0)
    region(TH_WINS, side, r[1] + r[3] - u * 4.0, r[2] + u * 2.2, u * 3.6, u * 1.4)
  end
  local person = m.phase ~= PH_OVER and not match.cpu_turn(m)
  local seat = person and s.to_move or -1
  if seat >= 0 then
    bk_select.place(T.sel, seat, m.cursor < F.npicks and m.cursor or -1)
    local r = v.panel[s.to_move + 1]
    tip.keepout(T.tip, r[1], r[2], r[3], r[4])
  end
  tip.keepout(T.tip, sx * 0.18, sy - u * 3.0, sx * 0.64, u * 1.9) -- the prompt
  tip.keepout(T.tip, sx * 0.3, 0, sx * 0.4, u * 3.6)             -- whose turn, the last move
  tip.draw(T.tip, T.sel, seat, dt)
end

return M
