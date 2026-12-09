-- boardkit in Lua: tooltips and the close look (the C kit's bk_tip.h and bk_tip.c).
--
-- Whatever a person's pad cursor is on, or the pointer rests on, shows its full meaning in words in a small box
-- beside it: a short title, a few lines and, for a card or tile, a large close-up of its face above the words. A
-- held "look closer" (an action named "look", the pointer's second button, or a finger held still on the thing)
-- enlarges the focused thing in the middle of the screen until it is let go.
--
-- The game keeps an inventory of every kind of thing that carries an icon (desc.kinds) and one describe function
-- that gives each thing its words. Things are the kit's select targets (thing = target index) and HUD regions the
-- game names each frame (tip.region: thing = REGION + id), which the pointer can rest on.
--
--   init():    tip = bk_tip.new{ describe = describe, kinds = KINDS, face_kinds = FACES }
--   render():  inside the HUD's 2D pass, after the HUD:
--              bk_tip.region(tip, 0, x, y, w, h)       -- HUD things the pointer may rest on, this frame
--              bk_tip.keepout(tip, x, y, w, h)         -- the person's own key information, never covered
--              bk_tip.draw(tip, sel, person_seat, dt)  -- the box (and the close look while held)
--
--   local function describe(thing, t)   -- t: kind, title, lines[1..nlines], accent = { r, g, b, a }, ...
--     t.kind = "card"
--     bk_tip.title(t, "%s", NAME[c])
--     bk_tip.line(t, "Costs %d coins, scores %d points", cost, vp)
--     bk_tip.card(t, face_of(c))        -- its face drawn big
--     return true
--   end
--
-- The box fades in and out gently (no flash), sits beside the thing with a little pointer toward it, flips side to
-- stay on screen, never covers the thing itself, keeps off the keep-out rectangles where it can and, of the places
-- left, takes the one that hides least of the other things on screen.
--
-- Test switches and debug fields are the C kit's: BK_TIP_SWEEP, BK_TIP_DROP, BK_TIP_DROP_ZOOM, BK_TIP_POINTER,
-- BK_TIP_LOOK, BK_TIP_CHECK_STALE, BK_TIP_TEST_STALE, BK_TIP_TEST_NO_AVOID; bk.tip_* fields.
local cw = cw
local r2d = require "boardkit.bk_audit"
local bk_card = require "boardkit.bk_card"
local bk_select = require "boardkit.bk_select"
local min, max, exp, floor, huge = math.min, math.max, math.exp, math.floor, math.huge

local M = {}
local LINES, REGION, REGIONS_MAX, KEEPOUTS_MAX, KINDS_MAX = 6, 1024, 512, 64, 48
M.LINES, M.REGION, M.REGIONS_MAX, M.KEEPOUTS_MAX, M.KINDS_MAX = LINES, REGION, REGIONS_MAX, KEEPOUTS_MAX, KINDS_MAX

-- colours: the box's paper, ink, softer ink and brass edge
local PAPER = { 0x17 / 255, 0x12 / 255, 0x0d / 255 }
local INK = { 0xfb / 255, 0xf5 / 255, 0xe9 / 255 }
local INK_SOFT = { 0xe4 / 255, 0xd9 / 255, 0xc6 / 255 }
local BRASS = { 0xc9 / 255, 0xa4 / 255, 0x5a / 255, 1 }
function M.paper() return PAPER[1], PAPER[2], PAPER[3], 1 end
function M.ink() return INK[1], INK[2], INK[3], 1 end
function M.ink_soft() return INK_SOFT[1], INK_SOFT[2], INK_SOFT[3], 1 end

-- placement (pure). Rectangles are x, y, w, h; lists of them are flat arrays { x1, y1, w1, h1, x2, ... }.

local function overlap_area(ax, ay, aw, ah, bx, by, bw, bh)
  local w, h = min(ax + aw, bx + bw) - max(ax, bx), min(ay + ah, by + bh) - max(ay, by)
  return w > 0 and h > 0 and w * h or 0
end
local function clampf(v, lo, hi) return v < lo and lo or v > hi and hi or v end

-- what a place costs: each keep-out (the person's own) hidden counts far above every other thing hidden; then each
-- avoided rectangle (another seat's panel, the prompt bar); the others count by the share of each that is hidden
local AVOID_COST = 100.0
local function place_cost_avoid(rx, ry, rw, rh, keep, nkeep, avoid, navoid, others, nothers)
  local c = 0
  for k = 0, nkeep - 1 do
    local x, y, w, h = keep[k * 4 + 1], keep[k * 4 + 2], keep[k * 4 + 3], keep[k * 4 + 4]
    local a = w * h
    if a > 0 then c = c + 1000.0 * overlap_area(rx, ry, rw, rh, x, y, w, h) / a end
  end
  for k = 0, navoid - 1 do
    local x, y, w, h = avoid[k * 4 + 1], avoid[k * 4 + 2], avoid[k * 4 + 3], avoid[k * 4 + 4]
    local a = w * h
    if a > 0 then c = c + AVOID_COST * overlap_area(rx, ry, rw, rh, x, y, w, h) / a end
  end
  for k = 0, nothers - 1 do
    local x, y, w, h = others[k * 4 + 1], others[k * 4 + 2], others[k * 4 + 3], others[k * 4 + 4]
    local a = w * h
    if a > 0 then
      local ow, oh = min(rx + rw, x + w) - max(rx, x), min(ry + rh, y + h) - max(ry, y)
      if ow > 0 and oh > 0 then c = c + ow * oh / a end
    end
  end
  return c
end

local SLIDE = { 0.5, 0.25, 0.75, 0.08, 0.92 }
-- returns the place x, y, w, h and its side (0 right, 1 left, 2 above, 3 below, 4 corner)
local function place_core(cnx, cny, tx, ty, tw, th, bx, by, keep, nkeep, avoid, navoid, others, nothers, gap)
  local m = cny * 0.012 -- the canvas margin
  -- a thing inside a keep-out (a seat panel's part, in its own panel) takes the whole keep-out: the box goes beside
  -- the panel, never over the rest of it
  for k = 0, nkeep - 1 do
    local mx, my = tx + tw * 0.5, ty + th * 0.5
    local qx, qy, qw, qh = keep[k * 4 + 1], keep[k * 4 + 2], keep[k * 4 + 3], keep[k * 4 + 4]
    if mx >= qx and mx <= qx + qw and my >= qy and my <= qy + qh then
      local x0, y0, x1, y1 = min(tx, qx), min(ty, qy), max(tx + tw, qx + qw), max(ty + th, qy + qh)
      tx, ty, tw, th = x0, y0, x1 - x0, y1 - y0
    end
  end
  local cx, cy = tx + tw * 0.5, ty + th * 0.5
  -- each side centred on the thing first (right, left, above, below), then slid along that side, still level with the
  -- thing's middle so the little pointer reaches it; and each side again just past a keep-out lying on that side. A
  -- slid place costs a little more, a place past a keep-out more: each wins only by hiding less.
  local best, best_cost, brx, bry = -1, huge, 0, 0
  for s = 0, 4 do
    local f = SLIDE[s + 1]
    for i = 0, 3 do
      for k = -1, nkeep - 1 do
        local near, skip = 0, false -- the box's edge toward the thing
        if k < 0 then
          near = i == 0 and tx + tw + gap or i == 1 and tx - gap or i == 2 and ty - gap or ty + th + gap
        else
          local qx, qy, qw, qh = keep[k * 4 + 1], keep[k * 4 + 2], keep[k * 4 + 3], keep[k * 4 + 4]
          if i == 0 then skip = qx + qw <= tx + tw elseif i == 1 then skip = qx >= tx elseif i == 2 then skip = qy >= ty else skip = qy + qh <= ty + th end
          near = i == 0 and qx + qw + gap or i == 1 and qx - gap or i == 2 and qy - gap or qy + qh + gap
        end
        if not skip then
          local rx, ry
          if i == 0 then rx, ry = near, cy - by * f
          elseif i == 1 then rx, ry = near - bx, cy - by * f
          elseif i == 2 then rx, ry = cx - bx * f, near - by
          else rx, ry = cx - bx * f, near end
          -- slide along the side to stay on the canvas; it may not cross the thing's side
          if i < 2 then ry = clampf(ry, m, cny - m - by) else rx = clampf(rx, m, cnx - m - bx) end
          -- the place, and the same place slid just clear of each avoided rectangle it touches: still level with the
          -- thing, so the little pointer reaches it
          for v = -1, 2 * navoid - 1 do
            local vx, vy, ok = rx, ry, true
            if v >= 0 then
              local q = (v // 2) * 4
              local qx, qy, qw, qh = avoid[q + 1], avoid[q + 2], avoid[q + 3], avoid[q + 4]
              if overlap_area(rx, ry, bx, by, qx, qy, qw, qh) <= 0 then
                ok = false
              else
                if i < 2 then vy = v % 2 == 1 and qy + qh + gap * 0.5 or qy - gap * 0.5 - by
                else vx = v % 2 == 1 and qx + qw + gap * 0.5 or qx - gap * 0.5 - bx end
                local lo, hi, mid
                if i < 2 then lo, hi, mid = vy + 16, vy + by - 16, cy else lo, hi, mid = vx + 16, vx + bx - 16, cx end
                if mid < lo or mid > hi then ok = false end
              end
            end
            if ok then
              local fits = vx >= m - 0.01 and vy >= m - 0.01 and vx + bx <= cnx - m + 0.01 and vy + by <= cny - m + 0.01
              if fits and overlap_area(vx, vy, bx, by, tx, ty, tw, th) <= 0 then
                local cost = place_cost_avoid(vx, vy, bx, by, keep, nkeep, avoid, navoid, others, nothers) + 0.02 * s + (k >= 0 and 0.1 or 0) + (v >= 0 and 0.03 or 0)
                if cost < best_cost - 1e-4 then best_cost, best, brx, bry = cost, i, vx, vy end
              end
            end
          end
        end
      end
    end
  end
  -- the canvas corners: clear of the thing, the one that hides least (the farthest of equals); when no side fits and
  -- no corner is clear, the corner farthest from the thing
  local pick, pick_cost, pick_d, pkx, pky = -1, huge, -1, 0, 0
  for i = 0, 3 do
    local kx, ky = i % 2 == 1 and cnx - m - bx or m, i >= 2 and cny - m - by or m
    if overlap_area(kx, ky, bx, by, tx, ty, tw, th) <= 0 then
      local cost = place_cost_avoid(kx, ky, bx, by, keep, nkeep, avoid, navoid, others, nothers)
      local dx, dy = kx + bx * 0.5 - cx, ky + by * 0.5 - cy
      local d = dx * dx + dy * dy
      if cost < pick_cost - 1e-4 or (cost < pick_cost + 1e-4 and d > pick_d) then pick, pick_cost, pick_d, pkx, pky = i, cost, d, kx, ky end
    end
  end
  if best >= 0 and not (pick >= 0 and best_cost >= 1000.0 and pick_cost + 0.5 < best_cost) then return brx, bry, bx, by, best end -- a corner only to spare a keep-out
  if pick >= 0 then return pkx, pky, bx, by, 4 end
  return cx < cnx * 0.5 and cnx - m - bx or m, cy < cny * 0.5 and cny - m - by or m, bx, by, 4
end

local function inside(tx, ty, tw, th, qx, qy, qw, qh)
  local mx, my = tx + tw * 0.5, ty + th * 0.5
  return mx >= qx and mx <= qx + qw and my >= qy and my <= qy + qh
end
local rest = {}
-- Where a box (bx by by) goes beside a thing on a canvas, with `gap` px between, among keep-outs, avoided rectangles
-- and the other things: x, y, w, h, side
local function place_avoiding(cnx, cny, tx, ty, tw, th, bx, by, keep, nkeep, avoid, navoid, others, nothers, gap)
  -- a thing inside an avoided rectangle (a card on a seat's panel) takes the whole of it too: the box goes beside that
  -- panel, never over the rest of it
  local gx, gy, gw, gh, in_any = tx, ty, tw, th, false
  for k = 0, navoid - 1 do
    local qx, qy, qw, qh = avoid[k * 4 + 1], avoid[k * 4 + 2], avoid[k * 4 + 3], avoid[k * 4 + 4]
    if inside(tx, ty, tw, th, qx, qy, qw, qh) then
      local x0, y0, x1, y1 = min(gx, qx), min(gy, qy), max(gx + gw, qx + qw), max(gy + gh, qy + qh)
      gx, gy, gw, gh, in_any = x0, y0, x1 - x0, y1 - y0, true
    end
  end
  local r1x, r1y, r1w, r1h, s1 = place_core(cnx, cny, gx, gy, gw, gh, bx, by, keep, nkeep, avoid, navoid, others, nothers, gap)
  local c1 = place_cost_avoid(r1x, r1y, r1w, r1h, keep, nkeep, avoid, navoid, others, nothers)
  -- where every place beside that whole panel covers another one, the box may cover the rest of its own panel
  -- instead: the thing alone, its own panel not counted
  local hid = 0 -- the share of the other avoided rectangles that place hides
  for k = 0, navoid - 1 do
    local qx, qy, qw, qh = avoid[k * 4 + 1], avoid[k * 4 + 2], avoid[k * 4 + 3], avoid[k * 4 + 4]
    local a = qw * qh
    if a > 0 then hid = hid + overlap_area(r1x, r1y, r1w, r1h, qx, qy, qw, qh) / a end
  end
  if in_any and hid >= 0.02 then
    local nrest = 0
    for k = 0, navoid - 1 do
      local qx, qy, qw, qh = avoid[k * 4 + 1], avoid[k * 4 + 2], avoid[k * 4 + 3], avoid[k * 4 + 4]
      if nrest < KEEPOUTS_MAX and not inside(tx, ty, tw, th, qx, qy, qw, qh) then
        rest[nrest * 4 + 1], rest[nrest * 4 + 2], rest[nrest * 4 + 3], rest[nrest * 4 + 4] = qx, qy, qw, qh
        nrest = nrest + 1
      end
    end
    local r2x, r2y, r2w, r2h, s2 = place_core(cnx, cny, tx, ty, tw, th, bx, by, keep, nkeep, rest, nrest, others, nothers, gap)
    local c2 = place_cost_avoid(r2x, r2y, r2w, r2h, keep, nkeep, rest, nrest, others, nothers)
    if c2 < c1 - 0.5 then return r2x, r2y, r2w, r2h, s2 end
  end
  return r1x, r1y, r1w, r1h, s1
end
M.place_avoiding = place_avoiding
local none = {}
function M.place_among(cnx, cny, tx, ty, tw, th, bx, by, keep, nkeep, others, nothers, gap)
  return place_avoiding(cnx, cny, tx, ty, tw, th, bx, by, keep, nkeep, none, 0, others, nothers, gap)
end
function M.place(cnx, cny, tx, ty, tw, th, bx, by, keep, nkeep, gap)
  return place_avoiding(cnx, cny, tx, ty, tw, th, bx, by, keep, nkeep, none, 0, none, 0, gap)
end

-- builders for describe

-- a thing's words: an empty text
local function new_text()
  return { kind = nil, title = "", lines = {}, nlines = 0, accent = { 0, 0, 0, 0 }, face = nil, face_aspect = 0, card_face = 0, use_card = false,
           bx = 0, by = 0, bw = 0, bh = 0, absent = false }
end
M.new_text = new_text
local function clear_text(x)
  x.kind, x.title, x.nlines, x.face, x.face_aspect, x.card_face, x.use_card, x.absent = nil, "", 0, nil, 0, 0, false, false
  x.accent[1], x.accent[2], x.accent[3], x.accent[4] = 0, 0, 0, 0
  x.bx, x.by, x.bw, x.bh = 0, 0, 0, 0
end
M.clear_text = clear_text
local function copy_text(d, s)
  d.kind, d.title, d.nlines, d.face, d.face_aspect, d.card_face, d.use_card, d.absent = s.kind, s.title, s.nlines, s.face, s.face_aspect, s.card_face, s.use_card, s.absent
  d.accent[1], d.accent[2], d.accent[3], d.accent[4] = s.accent[1], s.accent[2], s.accent[3], s.accent[4]
  d.bx, d.by, d.bw, d.bh = s.bx, s.by, s.bw, s.bh
  for i = 1, s.nlines do d.lines[i] = s.lines[i] end
end
-- the C kit's buffers hold 63 and 111 bytes: longer words are cut the same way
function M.title(t, fmt, ...) t.title = string.format(fmt, ...):sub(1, 63) end
function M.line(t, fmt, ...) -- ignored past LINES
  if t.nlines >= LINES then return end
  t.nlines = t.nlines + 1
  t.lines[t.nlines] = string.format(fmt, ...):sub(1, 111)
end
function M.card(t, face) t.use_card, t.card_face = true, face end -- the close-up is this bk_card face
function M.draw_card_face(face, x, y, w, h) bk_card.paint_big(face, x, y, w, h) end

-- life

local function take_kinds(t, kinds)
  t.kinds = kinds
  t.nkinds = #kinds
  if t.nkinds > KINDS_MAX then error("bk_tip: " .. t.nkinds .. " kinds (at most " .. KINDS_MAX .. ")") end
  for _, fk in ipairs(t.face_kinds or none) do
    local known = false
    for _, k in ipairs(kinds) do known = known or fk == k end
    if not known then error('bk_tip: face kind "' .. fk .. '" is not in kinds') end
  end
  t.f_kinds = t.nkinds
end

function M.audit_reset(t)
  for k = 1, KINDS_MAX do t.kind_seen[k] = false end
  t.ok, t.things, t.missing, t.zoom_missing, t.hover_missing, t.kinds_seen = 0, 0, 0, 0, 0, 0
end

-- another inventory from now on: the audit starts over
function M.set_kinds(t, kinds)
  if not kinds then error("bk_tip.set_kinds: kinds are required") end
  if kinds == t.kinds then return end
  take_kinds(t, kinds)
  M.audit_reset(t)
end

-- d: describe (function(thing, text) -> boolean), kinds, face_kinds, look_bind ("pad:west"), font, radius (48),
-- seat_of (function(thing) -> seat or -1), max_width (560), no_look. In init, after the game's own actions: adds the
-- "look" action.
function M.new(d)
  if not d or not d.describe or not d.kinds then error("bk_tip.new: describe and kinds are required") end
  local t = {
    describe = d.describe, face_kinds = d.face_kinds, look_bind = d.look_bind, font = d.font, radius = d.radius and d.radius > 0 and d.radius or 48,
    seat_of = d.seat_of, max_width = d.max_width or 0, no_look = d.no_look or false,
    region = {}, region_id = {}, nregions = 0, keep = {}, nkeep = 0, avoid = {}, navoid = 0, avoid_seat = {},
    last_pad = -2, last_px = 0, last_py = 0, ptr_seen = false, from_pointer = false, ptr_touch = false,
    other = {}, nother_targets = 0, nother = 0, others_for = -2, others_age = 0,
    focus = -1, shown_thing = -1, shown = new_text(), thx = 0, thy = 0, thw = 0, thh = 0, have = false, alpha = 0,
    look_a = 0, hold_t = 0, hold_x = 0, hold_y = 0, looking = false,
    kind_seen = {}, sweep_i = 0, logged = 0,
    ok = 0, things = 0, missing = 0, zoom_missing = 0, hover_missing = 0, f_kinds = 0, kinds_seen = 0, shown_frames = 0, looks = 0,
    focus_dbg = -1, pointer_dbg = 0, box_dbg = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, fade_frames = 0, stale_frames = 0, fresh_ok = 0,
    x = new_text(), y = new_text(), z = new_text(), lh = {}, av = {}, right_taken = false, right_age = 1000,
    place_memo = { sum = nil, face = false, bx = 0, by = 0, bw = 0, bh = 0, side = 0, fh = 0, fw = 0, w = 0, h = 0 },
  }
  for k = 1, KINDS_MAX do t.kind_seen[k] = false end
  take_kinds(t, d.kinds)
  if t.no_look then
    t.look = -1
  else
    t.look = cw.action_add("look", 0.5)
    cw.action_bind_text(t.look, t.look_bind or "pad:west")
  end
  local c = persist.bk_tip_cells -- the engine keeps a field's memory: made once, kept across a reload
  if not c then
    c = {}
    for _, n in ipairs{ "ok", "things", "missing", "zoom_missing", "hover_missing", "kinds", "kinds_seen", "shown", "looks", "focus", "pointer",
                        "fade_frames", "stale_frames", "fresh_ok" } do
      c[n] = cw.debug_field("bk.tip_" .. n, "i32")
    end
    c.box = cw.debug_field("bk.tip_box", "i32", 10)
    persist.bk_tip_cells = c
  end
  t.cells = c
  cw.debug_set(c.focus, -1)
  cw.debug_set(c.kinds, t.f_kinds)
  return t
end
function M.free(t) end
function M.look_action(t) return t.look end

local function publish(t)
  local c = t.cells
  cw.debug_set(c.ok, t.ok)
  cw.debug_set(c.things, t.things)
  cw.debug_set(c.missing, t.missing)
  cw.debug_set(c.zoom_missing, t.zoom_missing)
  cw.debug_set(c.hover_missing, t.hover_missing)
  cw.debug_set(c.kinds, t.f_kinds)
  cw.debug_set(c.kinds_seen, t.kinds_seen)
  cw.debug_set(c.shown, t.shown_frames)
  cw.debug_set(c.looks, t.looks)
  cw.debug_set(c.focus, t.focus_dbg)
  cw.debug_set(c.pointer, t.pointer_dbg)
  cw.debug_set(c.fade_frames, t.fade_frames)
  cw.debug_set(c.stale_frames, t.stale_frames)
  cw.debug_set(c.fresh_ok, t.fresh_ok)
  cw.debug_set(c.box, t.box_dbg)
end

-- Each frame, before draw: a HUD thing the pointer may rest on (id 0..REGIONS_MAX-1, the thing REGION + id)
function M.region(t, id, x, y, w, h)
  if id < 0 or id >= REGIONS_MAX then error("bk_tip.region: id " .. id) end
  if t.nregions == REGIONS_MAX then error("bk_tip.region: more than " .. REGIONS_MAX .. " regions in a frame") end
  local n = t.nregions
  t.region_id[n + 1] = id
  t.region[n * 4 + 1], t.region[n * 4 + 2], t.region[n * 4 + 3], t.region[n * 4 + 4] = x, y, w, h
  t.nregions = n + 1
end
-- a rectangle of the person's own key information the box keeps off
function M.keepout(t, x, y, w, h)
  if t.nkeep < KEEPOUTS_MAX then
    local n = t.nkeep
    t.keep[n * 4 + 1], t.keep[n * 4 + 2], t.keep[n * 4 + 3], t.keep[n * 4 + 4] = x, y, w, h
    t.nkeep = n + 1
  end
end
-- a rectangle the box covers only when every other place hides more (another seat's panel, the prompt bar)
function M.avoid(t, x, y, w, h)
  if t.navoid == KEEPOUTS_MAX then error("bk_tip.avoid: more than " .. KEEPOUTS_MAX .. " rectangles in a frame") end
  if w > 0 and h > 0 then
    local n = t.navoid
    t.avoid_seat[n + 1] = -1
    t.avoid[n * 4 + 1], t.avoid[n * 4 + 2], t.avoid[n * 4 + 3], t.avoid[n * 4 + 4] = x, y, w, h
    t.navoid = n + 1
  end
end
-- avoid for a rectangle that is one seat's own (its plate): not avoided while the box shows a thing of that seat
function M.avoid_seat(t, x, y, w, h, seat)
  M.avoid(t, x, y, w, h)
  if w > 0 and h > 0 then t.avoid_seat[t.navoid] = seat end
end

-- describing

local function kind_in(k, list)
  if not k or not list then return false end
  for _, v in ipairs(list) do
    if v == k then return true end
  end
  return false
end
local function kind_index(t, k)
  if not k then return nil end
  for i = 1, t.nkinds do
    if t.kinds[i] == k then return i end
  end
  return nil
end
local function has_face(x) return x.face ~= nil or x.use_card end

-- the game's words for a thing, with the controls applied; false: nothing to show (absent or no words)
local function describe(t, thing, x)
  clear_text(x)
  local said = t.describe(thing, x)
  if x.absent then return false end
  local drop, dropz = cw.test_env("BK_TIP_DROP"), cw.test_env("BK_TIP_DROP_ZOOM")
  if drop and x.kind and drop == x.kind then x.title, x.nlines = "", 0 end
  if dropz and x.kind and dropz == x.kind then x.face, x.use_card = nil, false end
  return said and x.title ~= ""
end

-- the audit of one thing (the sweep)
local function audit(t, thing, pointer_ok)
  local x = t.z
  local said = describe(t, thing, x)
  if x.absent then return end
  t.things = t.things + 1
  local k = kind_index(t, x.kind)
  local why
  if not said then
    t.missing, why = t.missing + 1, "no words"
  elseif not k then
    t.missing, why = t.missing + 1, "a kind not in the inventory"
  else
    t.kind_seen[k] = true
    if kind_in(x.kind, t.face_kinds) and not has_face(x) then t.zoom_missing, why = t.zoom_missing + 1, "no close-up" end
  end
  if not pointer_ok then
    t.hover_missing = t.hover_missing + 1
    why = why or "the pointer cannot rest on it"
  end
  if why and t.logged < 12 then
    t.logged = t.logged + 1
    if thing >= REGION then cw.info(string.format("bk_tip: HUD region %d (kind %s): %s", thing - REGION, x.kind or "none", why))
    else cw.info(string.format("bk_tip: target %d (kind %s): %s", thing, x.kind or "none", why)) end
  end
end

local function scale1080()
  local _, h = cw.r2d_canvas_size()
  return h / 1080.0
end

-- the thing on screen: x, y, w, h
local function thing_rect(t, sel, seat, thing, x)
  if x.bw > 0 and x.bh > 0 then return x.bx, x.by, x.bw, x.bh end
  if thing >= REGION then
    for i = t.nregions, 1, -1 do
      if t.region_id[i] == thing - REGION then return t.region[i * 4 - 3], t.region[i * 4 - 2], t.region[i * 4 - 1], t.region[i * 4] end
    end
    return 0, 0, 0, 0
  end
  local r = t.radius * scale1080()
  local px, py = 0, 0
  if sel then px, py = cw.cursors_screen(bk_select.cursors(sel), seat < 0 and 0 or seat, thing) end
  return px - r, py - r, 2 * r, 2 * r
end

-- what the pointer rests on at a point: a HUD region (the last given wins), else the nearest present target within reach
local function hit(t, sel, seat, px, py)
  for i = t.nregions, 1, -1 do
    local x, y, w, h = t.region[i * 4 - 3], t.region[i * 4 - 2], t.region[i * 4 - 1], t.region[i * 4]
    if px >= x and py >= y and px < x + w and py < y + h then return REGION + t.region_id[i] end
  end
  if not sel then return -1 end
  local cur = bk_select.cursors(sel)
  local n, best = cw.cursors_count(cur), -1
  local reach, bd = t.radius * scale1080(), huge
  for i = 0, min(n, bk_select.MAX_TARGETS) - 1 do
    local qx, qy = cw.cursors_screen(cur, seat < 0 and 0 or seat, i)
    local dx, dy = qx - px, qy - py
    local dd = dx * dx + dy * dy
    if not (dd > reach * reach or dd >= bd) then
      local x = t.z
      clear_text(x)
      t.describe(i, x)
      if not x.absent then bd, best = dd, i end
    end
  end
  return best
end

-- The sweep's audit once, now: describe every target and this frame's regions, add to the bk.tip_* counts; returns
-- whether every check holds and every kind of the inventory has been described at least once.
function M.audit(t, sel, seat)
  local sx, sy = cw.r2d_canvas_size()
  if sel then
    local cur = bk_select.cursors(sel)
    local n = cw.cursors_count(cur)
    for i = 0, min(n, bk_select.MAX_TARGETS) - 1 do
      local qx, qy = cw.cursors_screen(cur, seat < 0 and 0 or seat, i)
      local on_screen = qx >= 0 and qy >= 0 and qx < sx and qy < sy
      audit(t, i, not on_screen or hit(t, sel, seat, qx, qy) >= 0)
    end
  end
  for i = 1, t.nregions do
    local x, y, w, h = t.region[i * 4 - 3], t.region[i * 4 - 2], t.region[i * 4 - 1], t.region[i * 4]
    audit(t, REGION + t.region_id[i], hit(t, sel, seat, x + w * 0.5, y + h * 0.5) >= 0)
  end
  local seen = 0
  for k = 1, t.nkinds do
    if t.kind_seen[k] then seen = seen + 1 end
  end
  t.kinds_seen = seen
  t.ok = (t.things > 0 and t.missing == 0 and t.zoom_missing == 0 and t.hover_missing == 0 and seen == t.nkinds) and 1 or 0
  return t.ok == 1
end

-- the look closer control

-- the right mouse button is some other action's (a game's back): it then never looks closer, so one click does one
-- thing. (Asked of the engine again every second: bindings change only in the settings.)
function M.right_button_taken(t)
  if t.right_age < 60 then
    t.right_age = t.right_age + 1
    return t.right_taken
  end
  t.right_age = 0
  t.right_taken = false
  for a = 0, cw.action_count() - 1 do
    if a ~= t.look then
      local k, b = cw.action_bindings(a, cw.INPUT_MAX_BINDINGS or 8)
      for i = 1, k do
        if b[i] and b[i].kind == cw.BIND_MOUSE and b[i].code == 1 then
          t.right_taken = true
          return true
        end
      end
    end
  end
  return false
end
-- the look action's first pad binding, as markup (games bind no keys: every host maps the keyboard to pad 0)
local function look_binding(t)
  if t.look < 0 then return nil end
  local k, b = cw.action_bindings(t.look, cw.INPUT_MAX_BINDINGS or 8)
  for i = 1, k do
    if b[i] and (b[i].kind == cw.BIND_PAD_BUTTON or b[i].kind == cw.BIND_PAD_AXIS) then
      local name = cw.binding_format(b[i])
      return "{" .. name .. "}"
    end
  end
  return nil
end
-- The look closer line's markup: pointer (touch: a finger) or the pad cursor of seat (-1: none)
function M.look_prompt(t, seat, pointer, touch)
  if pointer and touch then return "Keep a finger on it to look closer" end
  if pointer then -- the mouse: its right button, or the pad's look button when the game's own action has that button
    local g
    if not M.right_button_taken(t) then g = "{mouse:right}" else g = look_binding(t) or "{look}" end
    return g .. " look closer"
  end
  -- the pad cursor: the look action on that seat's device; a seat with no device known yet, or on the keyboard or
  -- mouse, is shown the pad's button, the device every seat has
  local dev = seat >= 0 and cw.prompt_device_of(seat) or cw.PROMPT_NONE
  local padless = dev == cw.PROMPT_NONE or dev == cw.PROMPT_KEYBOARD or dev == cw.PROMPT_MOUSE
  local g = padless and look_binding(t)
  if g then return g .. " look closer" end
  return "{look} look closer"
end

-- the other things the box should not hide: every present target but the focus, kept while the focus stays
-- (refreshed every half second), then this frame's regions
local function gather_others(t, sel, seat, focus)
  local other = t.other
  t.others_age = t.others_age + 1
  if focus ~= t.others_for or t.others_age >= 30 then
    t.others_for, t.others_age, t.nother_targets = focus, 0, 0
    local n = sel and cw.cursors_count(bk_select.cursors(sel)) or 0
    for i = 0, min(n, bk_select.MAX_TARGETS) - 1 do
      if i ~= focus then
        local x = t.z
        clear_text(x)
        if t.describe(i, x) and not x.absent then
          local rx, ry, rw, rh = thing_rect(t, sel, seat, i, x)
          if rw > 0 and rh > 0 then
            local k = t.nother_targets
            other[k * 4 + 1], other[k * 4 + 2], other[k * 4 + 3], other[k * 4 + 4] = rx, ry, rw, rh
            t.nother_targets = k + 1
          end
        end
      end
    end
  end
  local k = t.nother_targets
  for i = 1, t.nregions do
    if REGION + t.region_id[i] ~= focus then
      other[k * 4 + 1], other[k * 4 + 2], other[k * 4 + 3], other[k * 4 + 4] = t.region[i * 4 - 3], t.region[i * 4 - 2], t.region[i * 4 - 1], t.region[i * 4]
      k = k + 1
    end
  end
  t.nother = k
end

-- drawing

local function font_of(t)
  if not t.font or t.font == 0 then t.font = cw.ui_font_sans() end
  return t.font
end
local measure_style = { size = 0, wrap_width = 0 }
-- the height and width of a text at a size, wrapped
local function text_h(f, s, size, wrap)
  measure_style.size, measure_style.wrap_width = size, wrap
  local w, h = cw.font_measure(f, s, measure_style)
  return h, w
end
local draw_style = { size = 0, wrap_width = 0, color = { 0, 0, 0, 0 }, own_backdrop = true }
local function text_at(f, s, x, y, size, wrap, c, a)
  draw_style.size, draw_style.wrap_width = size, wrap
  local col = draw_style.color
  col[1], col[2], col[3], col[4] = c[1], c[2], c[3], a
  r2d.text(f, s, x, y, draw_style)
end

local function face_aspect(x)
  local a = x.use_card and bk_card.face_aspect(x.card_face) or x.face_aspect
  if not (a > 0) then a = x.face_aspect > 0 and x.face_aspect or 0.716 end
  return a
end
local function draw_face(t, thing, x, rx, ry, rw, rh)
  r2d.round_rect(rx - 3, ry - 3, rw + 6, rh + 6, 6, 6, 0x0a / 255, 0x08 / 255, 0x06 / 255, 1)
  if x.use_card then M.draw_card_face(x.card_face, rx, ry, rw, rh) else x.face(thing, rx, ry, rw, rh) end
end

local function round(v) return floor(v + 0.5) end
local function box_note(t, bx, by, bw, bh)
  local csx, csy = cw.r2d_canvas_size()
  local v = t.box_dbg
  v[1], v[2], v[3], v[4], v[5], v[6] = round(bx), round(by), round(bw), round(bh), round(csx), round(csy)
  if bw > 0 then v[7], v[8], v[9], v[10] = round(t.thx), round(t.thy), round(t.thw), round(t.thh) else v[7], v[8], v[9], v[10] = 0, 0, 0, 0 end
end

local arrow_pts = { 0, 0, 0, 0, 0, 0 }
local function draw_box(t, sel, seat, a)
  local x = t.shown
  local sx, sy = cw.r2d_canvas_size()
  local s = scale1080()
  local pad, ts, ls, ps = 18 * s, 34 * s, 27 * s, 25 * s
  local maxw = min(sx * 0.3, (t.max_width > 0 and t.max_width or 560) * s)
  local wrap = maxw - 2 * pad
  local f = font_of(t)
  local th, tw = text_h(f, x.title, ts, wrap)
  local w, lh, lines_h = tw, t.lh, 0
  for i = 1, x.nlines do
    local h, lw = text_h(f, x.lines[i], ls, wrap)
    lh[i] = h
    lines_h = lines_h + h + 4 * s
    if lw > w then w = lw end
  end
  local face = has_face(x)
  local fw, fh, text_w = 0, 0, w
  if face then
    local asp = face_aspect(x)
    fh, fw = 300 * s, 300 * s * asp
    if fw > wrap then fw, fh = wrap, wrap / asp end
    if fw > w then w = fw end
  end
  -- the look closer line, with the glyph of the control that looks closer for whoever pointed (none without a look)
  local look_line = face and not t.no_look
  local pr = look_line and M.look_prompt(t, seat, t.from_pointer, t.ptr_touch) or nil
  local psx, psy = 0, 0
  if look_line then psx, psy = cw.prompt_text_size(f, pr, t.from_pointer and -1 or seat, ps) end
  if psx > w then w = psx end
  if w < 240 * s then w = 240 * s end
  local h = pad + (face and fh + pad or 0) + th + 8 * s + lines_h + (look_line and psy + 6 * s or 0) + pad
  local tx, ty, tW, tH = t.thx, t.thy, t.thw, t.thh
  local arrow = 14 * s
  -- the rectangles of the shown thing's own seat (avoid_seat, desc.seat_of) are not avoided: its own words
  local av, nav = t.av, 0
  local own = t.seat_of and t.seat_of(t.shown_thing) or -1
  for k = 1, t.navoid do
    if own < 0 or t.avoid_seat[k] ~= own then
      av[nav * 4 + 1], av[nav * 4 + 2], av[nav * 4 + 3], av[nav * 4 + 4] = t.avoid[k * 4 - 3], t.avoid[k * 4 - 2], t.avoid[k * 4 - 1], t.avoid[k * 4]
      nav = nav + 1
    end
  end
  -- Placing the box weighs some eighty places against every other thing on screen, and a box that stands still asks
  -- the same question every frame: the answer is kept while nothing it was worked out from has changed (the thing's
  -- rectangle, the box's size, every rectangle to keep off, avoid or not hide, the canvas).
  local pm = t.place_memo
  local sum = sx + sy * 3 + tx * 5 + ty * 7 + tW * 11 + tH * 13 + w * 17 + h * 19 + fw * 23 + t.nkeep * 29 + nav * 31 + t.nother * 37
  local keep, other = t.keep, t.other
  for i = 1, t.nkeep * 4 do sum = sum + keep[i] * (i % 7 + 1) end
  for i = 1, nav * 4 do sum = sum + av[i] * (i % 5 + 1) end
  for i = 1, t.nother * 4 do sum = sum + other[i] * (i % 3 + 1) end
  local bx, by, bw, bh, side
  if pm.sum == sum and pm.face == face then
    bx, by, bw, bh, side, fh, fw, w, h = pm.bx, pm.by, pm.bw, pm.bh, pm.side, pm.fh, pm.fw, pm.w, pm.h
  else
  bx, by, bw, bh, side = place_avoiding(sx, sy, tx, ty, tW, tH, w + 2 * pad, h, t.keep, t.nkeep, av, nav, t.other, t.nother, arrow + 6 * s)
  if face then -- a smaller close-up when that hides clearly less (the look closer still shows it big): 70% or 50% of the
               -- full close-up, never less
    local cost = place_cost_avoid(bx, by, bw, bh, t.keep, t.nkeep, av, nav, t.other, t.nother)
    local fh0, fw0, h0 = fh, fw, h
    local k = 0.7
    while k > 0.45 and cost > 0.01 do
      local fh2, fw2 = fh0 * k, fw0 * k
      local w2, h2 = max(max(text_w, fw2), max(psx, 240 * s)), h0 - (fh0 - fh2)
      local b2x, b2y, b2w, b2h, side2 = place_avoiding(sx, sy, tx, ty, tW, tH, w2 + 2 * pad, h2, t.keep, t.nkeep, av, nav, t.other, t.nother, arrow + 6 * s)
      local c2 = place_cost_avoid(b2x, b2y, b2w, b2h, t.keep, t.nkeep, av, nav, t.other, t.nother)
      if c2 < cost - 0.5 then bx, by, bw, bh, side, cost, fh, fw, w, h = b2x, b2y, b2w, b2h, side2, c2, fh2, fw2, w2, h2 end
      k = k - 0.2
    end
  end
  pm.sum, pm.face, pm.bx, pm.by, pm.bw, pm.bh, pm.side, pm.fh, pm.fw, pm.w, pm.h = sum, face, bx, by, bw, bh, side, fh, fw, w, h
  end
  box_note(t, bx, by, bw, bh)
  local er, eg, eb, ea = BRASS[1], BRASS[2], BRASS[3], 1
  if x.accent[4] > 0 then er, eg, eb, ea = x.accent[1], x.accent[2], x.accent[3], x.accent[4] end
  -- shadow, paper, edge, the little pointer toward the thing
  r2d.round_rect(bx + 5 * s, by + 7 * s, bw, bh, 12 * s, 8, 0, 0, 0, 0.35 * a)
  r2d.round_rect(bx, by, bw, bh, 12 * s, 8, PAPER[1], PAPER[2], PAPER[3], 0.96 * a)
  r2d.round_rect_lines(bx, by, bw, bh, 12 * s, 3 * s, 8, er, eg, eb, ea * a)
  if side < 4 then
    local tcx, tcy = tx + tW * 0.5, ty + tH * 0.5
    local p = arrow_pts
    if side < 2 then
      local ey = clampf(tcy, by + 16 * s, by + bh - 16 * s)
      local ex, dir = side == 0 and bx or bx + bw, side == 0 and -1.0 or 1.0
      p[1], p[2], p[3], p[4], p[5], p[6] = ex, ey - arrow * 0.8, ex + dir * arrow, ey, ex, ey + arrow * 0.8
    else
      local ex = clampf(tcx, bx + 16 * s, bx + bw - 16 * s)
      local ey, dir = side == 2 and by + bh or by, side == 2 and 1.0 or -1.0
      p[1], p[2], p[3], p[4], p[5], p[6] = ex - arrow * 0.8, ey, ex, ey + dir * arrow, ex + arrow * 0.8, ey
    end
    r2d.polygon(p, er, eg, eb, ea * a)
  end
  local y, x0 = by + pad, bx + pad
  if face then
    if a > 0.55 then draw_face(t, t.shown_thing, x, bx + (bw - fw) * 0.5, y, fw, fh) end -- a painter draws opaque: the face joins once the box is mostly in
    y = y + fh + pad
  end
  text_at(f, x.title, x0, y, ts, wrap, INK, a)
  y = y + th + 8 * s
  for i = 1, x.nlines do
    text_at(f, x.lines[i], x0, y, ls, wrap, INK_SOFT, a)
    y = y + lh[i] + 4 * s
  end
  if look_line then r2d.prompt_text(f, pr, t.from_pointer and -1 or seat, x0, y + 2 * s, ps, INK_SOFT[1], INK_SOFT[2], INK_SOFT[3], a, cw.ALIGN_LEFT) end
end

local function draw_look(t, a)
  local x = t.shown
  local sx, sy = cw.r2d_canvas_size()
  local s = scale1080()
  r2d.rect(0, 0, sx, sy, 0.02, 0.015, 0.01, 0.7 * a)
  local f = font_of(t)
  local ts, ls, pad = 52 * s, 36 * s, 28 * s
  local face = has_face(x)
  local fh = face and sy * 0.72 or 0
  local fw = face and fh * face_aspect(x) or 0
  if fw > sx * 0.5 then fw, fh = sx * 0.5, sx * 0.5 / face_aspect(x) end
  local wrap = face and min(sx * 0.36, sx - fw - 4 * pad) or sx * 0.5
  local th = text_h(f, x.title, ts, wrap)
  local words_h = th + 12 * s
  for i = 1, x.nlines do words_h = words_h + text_h(f, x.lines[i], ls, wrap) + 8 * s end
  local total_w = (face and fw + pad or 0) + wrap
  local x0 = (sx - total_w) * 0.5
  local px, py, pw, ph = x0 - pad, (sy - max(fh, words_h)) * 0.5 - pad, total_w + 2 * pad, max(fh, words_h) + 2 * pad
  r2d.round_rect(px, py, pw, ph, 18 * s, 8, PAPER[1], PAPER[2], PAPER[3], 0.97 * a)
  local er, eg, eb, ea = BRASS[1], BRASS[2], BRASS[3], 1
  if x.accent[4] > 0 then er, eg, eb, ea = x.accent[1], x.accent[2], x.accent[3], x.accent[4] end
  r2d.round_rect_lines(px, py, pw, ph, 18 * s, 4 * s, 8, er, eg, eb, ea * a)
  if face and a > 0.55 then draw_face(t, t.shown_thing, x, x0, (sy - fh) * 0.5, fw, fh) end
  local wx, y = x0 + (face and fw + pad or 0), (sy - words_h) * 0.5
  text_at(f, x.title, wx, y, ts, wrap, INK, a)
  y = y + th + 12 * s
  for i = 1, x.nlines do
    text_at(f, x.lines[i], wx, y, ls, wrap, INK_SOFT, a)
    y = y + text_h(f, x.lines[i], ls, wrap) + 8 * s
  end
end

local function ease(v, to, rate, dt) return v + (to - v) * (1 - exp(-rate * dt)) end
local function end_frame(t) t.nregions, t.nkeep, t.navoid = 0, 0, 0 end
local function env_on(name)
  local v = cw.test_env(name)
  return v ~= nil and v ~= "0"
end

-- Nothing focused this frame (a menu over the table): the box goes. Ends the frame's regions and keep-outs.
function M.hide(t, dt)
  t.alpha, t.look_a = 0, 0 -- a menu over the table: the box goes with the table
  t.have, t.focus, t.looking = false, -1, false
  t.focus_dbg, t.pointer_dbg = -1, 0
  box_note(t, 0, 0, 0, 0)
  publish(t)
  end_frame(t)
end

-- In the HUD's 2D pass, last: the box for the focused thing of `seat` (its pad cursor in sel, or the pointer;
-- seat -1: the pointer alone, sel may be nil: regions only), the close look while it is held. Ends the frame's
-- regions and keep-outs.
function M.draw(t, sel, seat, dt)
  local sw = env_on("BK_TIP_SWEEP")
  box_note(t, 0, 0, 0, 0)
  if env_on("BK_TIP_TEST_NO_AVOID") then t.navoid = 0 end -- the avoided rectangles left out (a control)
  if sw then M.audit(t, sel, seat) end
  -- which source moved last
  local pad_t = sel and seat >= 0 and bk_select.target(sel, seat) or -1
  if pad_t ~= t.last_pad then t.from_pointer, t.last_pad = false, pad_t end
  local present, down, _, _, touch, secondary, wx, wy = cw.input_pointer()
  local ppx, ppy = cw.r2d_window_to_canvas(wx, wy)
  local fake = cw.test_env("BK_TIP_POINTER") -- screenshots: a mouse resting at x,y (canvas shares 0..1)
  if fake then
    local fx, fy = fake:match("^%s*([%d%.%-]+),([%d%.%-]+)")
    if fx then
      local csx, csy = cw.r2d_canvas_size()
      present, down, touch, secondary = true, false, false, false
      ppx, ppy = tonumber(fx) * csx, tonumber(fy) * csy
      t.ptr_seen = false -- the mouse stays the last thing moved, whatever the pad cursor does meanwhile
    end
  end
  if present then
    local dx, dy = ppx - t.last_px, ppy - t.last_py
    local moved
    if touch then moved = down else moved = not t.ptr_seen or dx * dx + dy * dy > 4 end
    if moved then t.from_pointer, t.ptr_touch = true, touch end
    t.last_px, t.last_py, t.ptr_seen = ppx, ppy, true
  elseif t.from_pointer then
    t.from_pointer = false
  end
  local focus = t.from_pointer and hit(t, sel, seat, ppx, ppy) or pad_t
  if sw then -- the box cycles through every thing so each is drawn
    local n = sel and cw.cursors_count(bk_select.cursors(sel)) or 0
    local all = n + t.nregions
    if all > 0 then
      local i = t.sweep_i % all
      t.sweep_i = t.sweep_i + 1
      focus = i < n and i or REGION + t.region_id[i - n + 1]
    end
  end
  local x = t.x
  local show = focus >= 0 and describe(t, focus, x)
  if show then
    if focus ~= t.focus or not t.have then t.alpha = min(t.alpha, 0.35) end
    copy_text(t.shown, x)
    t.focus, t.shown_thing, t.have = focus, focus, true
    t.thx, t.thy, t.thw, t.thh = thing_rect(t, sel, seat, focus, x)
  else
    t.have, t.focus = false, -1
    -- fading out: the words stay those of the thing now (a computer's move may have changed it), and a thing gone
    -- from the table, or a HUD region no longer given, takes its box at once
    if t.shown_thing >= 0 and t.alpha > 0.02 and not env_on("BK_TIP_TEST_STALE") then
      local y = t.y
      local region_here = t.shown_thing < REGION
      for i = 1, t.nregions do
        if not region_here then region_here = REGION + t.region_id[i] == t.shown_thing end
      end
      if region_here and not sw and describe(t, t.shown_thing, y) then
        copy_text(t.shown, y)
        t.thx, t.thy, t.thw, t.thh = thing_rect(t, sel, seat, t.shown_thing, y)
      else
        t.alpha = 0
      end
    end
  end
  t.alpha = ease(t.alpha, show and 1 or 0, 18, dt)
  -- the close look: the action held, the pointer's second button, or a finger held still
  local held = false
  if t.look >= 0 then
    if seat >= 0 then
      held = cw.action_pressed(seat, t.look)
    else
      for p = 0, 3 do held = held or cw.action_pressed(p, t.look) end
    end
  end
  held = held or (present and not touch and secondary and not M.right_button_taken(t))
  held = held or env_on("BK_TIP_LOOK") -- screenshots: the close look held
  if present and touch and down then
    local dx, dy = ppx - t.hold_x, ppy - t.hold_y
    if t.hold_t == 0 or dx * dx + dy * dy > 144 then
      t.hold_x, t.hold_y, t.hold_t = ppx, ppy, dt > 0 and dt or 1e-4
    else
      t.hold_t = t.hold_t + dt
    end
    held = held or t.hold_t >= 0.45
  else
    t.hold_t = 0
  end
  local look = held and show and not sw and not t.no_look
  if look and not t.looking then t.looks = t.looks + 1 end
  t.looking = look
  t.look_a = ease(t.look_a, look and 1 or 0, 16, dt)
  local any = t.shown_thing >= 0 and t.shown.title ~= "" -- fading out after the focus left
  if any and t.alpha > 0.02 and t.look_a < 0.98 then
    if env_on("BK_TIP_CHECK_STALE") and not show then -- a box fading out: its words against the thing's words now
      local now = t.y
      local same = describe(t, t.shown_thing, now) and now.title == t.shown.title and now.nlines == t.shown.nlines
      for i = 1, now.nlines do
        if same then same = now.lines[i] == t.shown.lines[i] end
      end
      t.fade_frames = t.fade_frames + 1
      if not same then t.stale_frames = t.stale_frames + 1 end
      t.fresh_ok = (t.fade_frames > 0 and t.stale_frames == 0) and 1 or 0
    end
    gather_others(t, sel, seat, t.shown_thing)
    draw_box(t, sel, seat, t.alpha * (1 - t.look_a))
    t.shown_frames = t.shown_frames + 1
  end
  if any and t.look_a > 0.02 then draw_look(t, t.look_a) end
  t.focus_dbg, t.pointer_dbg = show and focus or -1, (show and t.from_pointer) and 1 or 0
  publish(t)
  end_frame(t)
end

function M.focus(t) return t.have and t.focus or -1 end -- the thing shown (-1 none)
function M.looking(t) return t.looking end -- the close look is up

-- the rules in words (a game's check): a card, tile or piece whose face is iconography for a rule says that rule in
-- words, from the data the rules read. Counts as debug fields: bk.tip_rules, bk.tip_rules_missing, bk.tip_rules_ok.

local RU = persist.bk_tip_rules
if not RU then
  RU = { n = 0, missing = 0, ok = 0, cells = nil }
  persist.bk_tip_rules = RU
end
local function rules_publish()
  if not RU.cells then
    RU.cells = { n = cw.debug_field("bk.tip_rules", "i32"), missing = cw.debug_field("bk.tip_rules_missing", "i32"), ok = cw.debug_field("bk.tip_rules_ok", "i32") }
  end
  cw.debug_set(RU.cells.n, RU.n)
  cw.debug_set(RU.cells.missing, RU.missing)
  cw.debug_set(RU.cells.ok, RU.ok)
end
local function is_digit(c) return c ~= nil and c >= 48 and c <= 57 end
-- does s hold the token (case-insensitive; a number token only as a whole number)
local function holds(s, tok)
  local num = #tok > 0 and tok:match("^%d+$") ~= nil
  local ls, lt, from = s:lower(), tok:lower(), 1
  while true do
    local p = ls:find(lt, from, true)
    if not p then return false end
    if not (num and (is_digit(s:byte(p - 1)) or is_digit(s:byte(p + #tok)))) then return true end
    from = p + 1
  end
end
local function line_says(line, needle)
  for tok in needle:gmatch("%S+") do
    if not holds(line, tok) then return false end
  end
  return true
end
-- some line (or the title) holds every space-separated token of the needle
function M.says(t, needle)
  if not needle or needle == "" then return true end
  if line_says(t.title, needle) then return true end
  for i = 1, t.nlines do
    if line_says(t.lines[i], needle) then return true end
  end
  return false
end
function M.rule_expect(t, item, needle)
  RU.n = RU.n + 1
  if not M.says(t, needle) then
    if RU.missing < 12 then cw.info(string.format('bk_tip rules: %s does not say "%s"', item, needle)) end
    RU.missing = RU.missing + 1
  end
  RU.ok = (RU.n > 0 and RU.missing == 0) and 1 or 0
  rules_publish()
end
-- the control: BK_TIP_DROP_RULE=<item> makes this true, and the game leaves that item's rule words out
function M.rule_dropped(item)
  local d = cw.test_env("BK_TIP_DROP_RULE")
  return d ~= nil and item ~= nil and d == item
end
-- BK_TIP_RULES=1 asks a game to run its check
function M.rules_on() return env_on("BK_TIP_RULES") end
function M.rules_reset()
  RU.n, RU.missing, RU.ok = 0, 0, 0
  rules_publish()
end
function M.rules_missing() return RU.missing end

return M
