-- Crawler in Lua: main.c's HUD (rgba to prompts_as_pad): the panels, the health bars, the way on (EXIT labels and
-- the guide arrow), the floor banner, the tally card and the hero choice.
--
-- What a frame draws is the C game's, call for call, and every place and size is worked out in the C game's 32-bit
-- floats (F() after each operation): a text a hundred-thousandth of a pixel off is drawn a shade different.
-- Two things are kept between frames so a frame of play makes no garbage and measures little: a line is formatted
-- again only when a number in it changes (the slots and istr below), and a text's measure (and a prompt line's) is
-- kept by its string and size until the text scale, a player's device or the menus change what it would be.
--
-- WHERE IT DEPARTS FROM THE C (none changes what is drawn):
--   * the kept lines and measures above (C formats and measures every frame).
--   * CRAWLER_HUD_SHOW is read with cw.test_env each frame the HUD draws (C: getenv once, into a static).
--   * fit_prompt keeps its last result by size and width (its one caller passes the same markup and player).
local cw = cw
local st = require "state"
local maze = require "maze"
local sim = require "sim"
local view = require "view"
-- view.screen through this, so the HUD draws (with no labels on the heroes) while view.lua is a stub
local function vscreen(x, y, z) if view.screen then return view.screen(x, y, z) end return false, 0.0, 0.0 end

local F = math.fround
local floor, sqrt = math.floor, math.sqrt
local format, find, sub = string.format, string.find, string.sub
local rect, circle, circle_lines, polygon, polygon_lines = cw.r2d_rect, cw.r2d_circle, cw.r2d_circle_lines, cw.r2d_polygon, cw.r2d_polygon_lines
local prompt_text = cw.prompt_text
local LEFT, CENTER, RIGHT = cw.ALIGN_LEFT, cw.ALIGN_CENTER, cw.ALIGN_RIGHT
local mz_wx, mz_wz, mz_tx, mz_ty, mz_in = maze.wx, maze.wz, maze.tx, maze.ty, maze.in_

local MAXP, MAXG, MZ_MAX, MZ_TILE = st.MAXP, st.MAXG, st.MZ_MAX, st.MZ_TILE
local CL_KINDS, CH_KINDS, CH_FIREBOMBS, MZ_THEMES = st.CL_KINDS, st.CH_KINDS, st.CH_FIREBOMBS, st.MZ_THEMES
local ST_PLAY, ST_EXIT, ST_OVER, ST_WON = st.ST_PLAY, st.ST_EXIT, st.ST_OVER, st.ST_WON
local T_FLOOR, T_WALL, T_DOOR, IT_KEY = st.T_FLOOR, st.T_WALL, st.T_DOOR, st.IT_KEY
local AUTOPILOT = st.AUTOPILOT

local PH_PICK = 0     -- main.c's phases (main.lua has them too)
local TALLY_TICKS = 105

local G = st.G
local M = {}

local font = 0

local function trunc(x) return x >= 0 and floor(x) or -floor(-x) end
local function fmax(a, b) return a > b and a or b end -- (no NaN reaches the HUD)
local function fmin(a, b) return a < b and a or b end
local function clamp01(x) return x < 0 and 0.0 or x > 1 and 1.0 or x end
local function smooth(a) return F(F(a * a) * F(3 - F(2 * a))) end -- eased: no step

-- float constants of the C, rounded once
local C009, C012, C015, C024, C025, C03, C035, C04, C05, C055, C06, C075, C08, C085 = F(0.09), F(0.12), F(0.15), F(0.24), F(0.25), F(0.3), F(0.35), F(0.4), F(0.5), F(0.55),
  F(0.6), F(0.75), F(0.8), F(0.85)
local C01, C016, C022, C034, C082, C086, C115, C25 = F(0.1), F(0.16), F(0.22), F(0.34), F(0.82), F(0.86), F(1.15), F(2.5)
local C004, C096, C008, C094 = F(0.04), F(0.96), F(0.08), F(0.94)
local TILE08 = F(MZ_TILE * C08)

-- the players' colours (view.c's PCOL), and the tints the HUD makes of them
local PC, NAME, CALLC = {}, {}, {}
local function colours()
  local src = view.PCOL or { [0] = { [0] = 0.25, 0.65, 1.0 }, { [0] = 1.0, 0.55, 0.12 }, { [0] = 0.4, 0.95, 0.35 }, { [0] = 0.95, 0.3, 0.8 } }
  for i = 0, MAXP - 1 do
    local r, g, b = F(src[i][0]), F(src[i][1]), F(src[i][2])
    PC[i] = { r, g, b }
    NAME[i] = { F(C06 + F(C04 * r)), F(C06 + F(C04 * g)), F(C06 + F(C04 * b)) }
    CALLC[i] = { F(C075 + F(C025 * r)), F(C075 + F(C025 * g)), F(C075 + F(C025 * b)) }
  end
end

-- ── what is kept between frames ───────────────────────────────────────

-- "%d" of an integer
local istr_t, istr_n = {}, 0
local function istr(n)
  local s = istr_t[n]
  if not s then
    if istr_n > 4096 then istr_t, istr_n = {}, 0 end
    s = format("%d", n)
    istr_t[n], istr_n = s, istr_n + 1
  end
  return s
end
-- a line formatted again only when its numbers change
local function slot() return { a = false, b = false, str = "" } end
local function line(s, fmt, a, b)
  if s.a ~= a or s.b ~= b then
    s.a, s.b = a, b
    s.str = format(fmt, a, b)
  end
  return s.str
end
local function slots(n) local t = {} for i = 0, n - 1 do t[i] = slot() end return t end

-- measures by size and string; prompt sizes by player and string
local mw, mh, mcount = {}, {}, 0
local bw_, bh_ = {}, {}       -- wrapped: by string, with the wrap and size they were measured at
local bwrap, bsize = {}, {}
local pw, ph, psz = {}, {}, {}
for i = 0, MAXP - 1 do pw[i], ph[i], psz[i] = {}, {}, {} end
local epoch = { scale = -1.0, [0] = -1, -1, -1, -1 }
local frames, last_hud = 0, -2 -- frames counted (prompts_as_pad runs every frame); the last one the HUD drew in
local fit_str, fit_size, fit_maxw = nil, -1.0, -1.0
local function flush()
  mw, mh, mcount = {}, {}, 0
  bw_, bh_, bwrap, bsize = {}, {}, {}, {}
  for i = 0, MAXP - 1 do pw[i], ph[i], psz[i] = {}, {}, {} end
  fit_str = nil
end
-- what a kept measure hangs on: the text scale, each player's device (its glyphs), and the menus (a remap, a
-- setting) having been up since the HUD last drew
local function keep_epoch()
  local scale = cw.text_scale()
  local d0, d1, d2, d3 = cw.prompt_device_of(0), cw.prompt_device_of(1), cw.prompt_device_of(2), cw.prompt_device_of(3)
  if scale ~= epoch.scale or d0 ~= epoch[0] or d1 ~= epoch[1] or d2 ~= epoch[2] or d3 ~= epoch[3] or last_hud ~= frames - 1 or mcount > 3000 then
    epoch.scale, epoch[0], epoch[1], epoch[2], epoch[3] = scale, d0, d1, d2, d3
    flush()
  end
  last_hud = frames
end

-- ── the HUD ────────────────────────────────────────────────────────────

-- tstyle: the one text style, set for each call
local ink = { 1.0, 1.0, 1.0, 1.0 }
local WHITE = { 1.0, 1.0, 1.0, 1.0 }
local style = { size = 0.0, color = ink, outline_width = 0.0, outline_color = { 0.0, 0.0, 0.0, 0.9 }, align = LEFT, wrap_width = 0.0 }
-- the box a line takes at the player's text size (the HUD lays out from these, so it holds at 200%)
local function measure(s, size)
  local tw = mw[size]
  if not tw then tw = {}; mw[size] = tw; mh[size] = {} end
  local w = tw[s]
  if w then return w, mh[size][s] end
  style.size, style.color, style.outline_width, style.align, style.wrap_width = size, WHITE, F(size * C009), LEFT, 0.0
  local h
  w, h = cw.font_measure(font, s, style)
  tw[s], mh[size][s], mcount = w, h, mcount + 1
  return w, h
end
local function measure_h(s, size)
  local _, h = measure(s, size)
  return h
end
-- returns the drawn text's width and height
local function text(s, x, y, size, r, g, b, a, al)
  if al ~= LEFT then
    local w = measure(s, size)
    x = F(x - (al == CENTER and F(w * C05) or w))
  end
  ink[1], ink[2], ink[3], ink[4] = r, g, b, a
  style.size, style.color, style.outline_width, style.align, style.wrap_width = size, ink, F(size * C009), LEFT, 0.0
  return cw.r2d_text(font, s, x, y, style)
end
local function text_h(s, x, y, size, r, g, b, a, al)
  local _, h = text(s, x, y, size, r, g, b, a, al)
  return h
end
-- lines wrapped to a width, each aligned on its own in the box [x, x + wrap]
local function text_box(s, x, y, wrap, size, r, g, b, a, al)
  ink[1], ink[2], ink[3], ink[4] = r, g, b, a
  style.size, style.color, style.outline_width, style.align, style.wrap_width = size, ink, F(size * C009), al, wrap
  return cw.r2d_text(font, s, x, y, style)
end
local function measure_box(s, wrap, size)
  local w = bw_[s]
  if w and bwrap[s] == wrap and bsize[s] == size then return w, bh_[s] end
  style.size, style.color, style.outline_width, style.align, style.wrap_width = size, WHITE, F(size * C009), LEFT, wrap
  local h
  w, h = cw.font_measure(font, s, style)
  bw_[s], bh_[s], bwrap[s], bsize[s], mcount = w, h, wrap, size, mcount + 1
  return w, h
end
-- cw_prompt_text_size
local function prompt_size(s, player, size)
  local tw = pw[player]
  local w = tw[s]
  if w and psz[player][s] == size then return w, ph[player][s] end
  local h
  w, h = cw.prompt_text_size(font, s, player, size)
  tw[s], ph[player][s], psz[player][s], mcount = w, h, size, mcount + 1
  return w, h
end
-- a prompt line split at its wide gaps ("   ") into lines no wider than maxw at this size
local function fit_prompt(markup, player, size, maxw)
  if fit_str and fit_size == size and fit_maxw == maxw then return fit_str end
  local o = markup
  if cw.prompt_text_size(font, o, player, size) > maxw then
    -- each "   " becomes a line break (the C walks the string, moving its tail up two bytes each time)
    local p = find(o, "   ", 1, true)
    while p do
      o = sub(o, 1, p - 1) .. "\n" .. sub(o, p + 3)
      p = find(o, "   ", p + 1, true)
    end
  end
  fit_str, fit_size, fit_maxw = o, size, maxw
  return o
end
local THEME_NAME = { [0] = "THE CRYPT", "THE SEWERS", "THE FOUNDRY", "THE GROTTO", "THE CATHEDRAL", "THE ABYSS" }

-- a HUD panel: a dark plate with its outer bottom corner cut, a thin bronze frame and the player's colour down its
-- inner edge (the panels are the game's frame: one shape for all of them)
local q = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
local function hud_plate(x, y, w, h, u, right, bottom, pc, a)
  local c = F(16 * u) -- the cut corner: the one toward the screen's middle along the edge the panel sits on
  local x0, x1, y0, y1 = x, F(x + w), y, F(y + h)
  if not right and not bottom then
    q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8], q[9], q[10] = x0, y0, x1, y0, x1, F(y1 - c), F(x1 - c), y1, x0, y1
  elseif right and not bottom then
    q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8], q[9], q[10] = x0, y0, x1, y0, x1, y1, F(x0 + c), y1, x0, F(y1 - c)
  elseif not right then
    q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8], q[9], q[10] = x0, y0, F(x1 - c), y0, x1, F(y0 + c), x1, y1, x0, y1
  else
    q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8], q[9], q[10] = x0, F(y0 + c), F(x0 + c), y0, x1, y0, x1, y1, x0, y1
  end
  polygon(q, 0.035, 0.03, 0.045, F(C08 * a))
  local sy0, sy1 = (right and bottom) and F(y0 + c) or y0, (right and not bottom) and F(y1 - c) or y1 -- the strip clear of a cut on its side
  rect(x0, sy0, F(6 * u), F(sy1 - sy0), pc[1], pc[2], pc[3], a)
  polygon_lines(q, F(2 * u), 0.78, 0.63, 0.38, F(C075 * a))
end

-- health as a bar under its number: a segment for each 150 of the 1500 a hero starts with; what food brings past
-- it glows gold; low health turns it red
local function hud_health_bar(x, y, w, u, hp)
  local segs = 10
  local gap = F(3 * u)
  local sw, sh = F(F(w - F(gap * (segs - 1))) / segs), F(7 * u)
  local f = F(hp / 1500.0)
  local low = hp < 150
  for k = 0, segs - 1 do
    local fill = clamp01(F(F(f * segs) - k))
    local sx = F(x + F(k * F(sw + gap)))
    rect(sx, y, sw, sh, 0.12, 0.1, 0.1, 0.9)
    if fill > 0 then
      if low then rect(sx, y, F(sw * fill), sh, 1, 0.25, 0.2, 1) else rect(sx, y, F(sw * fill), sh, 0.45, 0.9, 0.45, 1) end
    end
  end
  if f > 1.0 then -- past the start: a gold line over the bar, as long as the extra
    local ex = fmin(F(f - 1.0), 1.0)
    rect(x, F(y - F(3 * u)), F(w * ex), F(2 * u), 1, 0.82, 0.35, 1)
  end
end

local name_slot = slots(MAXP)
local charm_shown, charm_str = {}, {}
for i = 0, MAXP - 1 do
  charm_shown[i], charm_str[i] = {}, ""
  for c = 0, CH_KINDS - 1 do charm_shown[i][c] = 0 end
end
local charm_parts = {}
-- the charms held, with their seconds: the line, built again when a number in it changes
local function charm_line(i, p)
  local shown, charm, same = charm_shown[i], p.charm, true
  for c = 0, CH_KINDS - 1 do
    local v = charm[c]
    v = v <= 0 and 0 or c == CH_FIREBOMBS and v or (v + 59) // 60
    if v ~= shown[c] then shown[c], same = v, false end
  end
  if same then return charm_str[i] end
  local n, parts = 0, 0
  for c = 0, CH_KINDS - 1 do
    if n >= 200 - 24 then break end
    if shown[c] > 0 then
      local s = format(c == CH_FIREBOMBS and "%s%s x%d" or "%s%s %d", n ~= 0 and "  " or "", sim.charm_name(c), shown[c])
      parts = parts + 1
      charm_parts[parts] = s
      n = n + #s
    end
  end
  charm_str[i] = table.concat(charm_parts, "", 1, parts)
  return charm_str[i]
end

local function hud_player(i, u, csx, csy, show)
  local p = G.S.p[i]
  local active, down = p.active, p.down
  if AUTOPILOT then -- CRAWLER_HUD_SHOW (development, the text size contact sheet): the downed and empty seat panels, drawn only
    if show and i == 1 then down = true end
    if show and i == 3 then active = false end
  end
  local pc = PC[i]
  -- body text at 26 px at 1080p (2.4% of the canvas height, the engine's readable floor), the health larger; the
  -- panel is sized from its measured text, so it holds the player's text size
  local bs = F(26 * u)
  local right, bottom = i & 1 ~= 0, i & 2 ~= 0
  local w, h = F(300 * u), F(92 * u)
  local pm = not active and "{join}: join in" or down and "{join}: back in" or nil
  local b = line(name_slot[i], "P%d  %s", i + 1, sim.class_name(p.cls))
  local sc = istr(p.score)
  local nmw, nmh = measure(b, bs)
  local smw = measure(sc, bs)
  local row2 = fmax(F(36 * u), F(F(F(4 * u) + nmh) + u)) -- the second row's top
  local hp, keys, pots = istr(p.hp), istr(p.keys), istr(p.potions)
  local hmw, hmh = measure(hp, F(40 * u))
  local kmw, kmh = measure(keys, bs)
  local iu = F(F(u * cw.text_drawn_size(font, bs)) / bs) -- the icons grow with the text beside them
  local ix = fmax(F(140 * u), F(F(F(16 * u) + hmw) + F(22 * iu)))
  local px = fmax(F(ix + F(72 * u)), F(F(F(ix + F(22 * iu)) + kmw) + F(24 * iu))) -- the key and potion icons' x
  if not active then
    local psx, psy = prompt_size(pm, i, bs)
    w, h = fmax(w, F(F(F(16 * u) + psx) + F(12 * u))), fmax(h, F(F(F(30 * u) + psy) + F(8 * u)))
  else
    w = fmax(w, F(F(F(F(F(16 * u) + nmw) + F(20 * iu)) + smw) + F(10 * u)))
    if down then
      local psx, psy = prompt_size(pm, i, bs)
      w, h = fmax(w, F(F(F(16 * u) + psx) + F(12 * u))), fmax(h, F(F(F(row2 + F(4 * u)) + psy) + F(8 * u)))
    else
      w, h = fmax(w, F(F(F(px + F(16 * iu)) + measure(pots, bs)) + F(12 * u))), fmax(h, F(F(row2 + hmh) + F(18 * u)))
    end
  end
  local x, y = right and F(F(csx - w) - F(12 * u)) or F(12 * u), bottom and F(F(csy - h) - F(12 * u)) or F(12 * u)
  hud_plate(x, y, w, h, u, right, bottom, pc, 1)
  if not active then
    prompt_text(font, pm, i, F(x + F(16 * u)), F(y + F(30 * u)), bs, 1, 1, 1, 0.85, LEFT)
    return
  end
  local nc = NAME[i]
  text(b, F(x + F(16 * u)), F(y + F(4 * u)), bs, nc[1], nc[2], nc[3], 1, LEFT)
  text(sc, F(F(x + w) - F(10 * u)), F(y + F(4 * u)), bs, 1, 0.92, 0.6, 1, RIGHT)
  if down then
    prompt_text(font, pm, i, F(x + F(16 * u)), F(F(y + row2) + F(4 * u)), bs, 1, 0.7, 0.6, 1, LEFT)
    return
  end
  -- health: the big number, red when low
  local low = p.hp < 150
  if low and (G.S.tick // 15) % 2 ~= 0 then
    text(hp, F(x + F(16 * u)), F(y + row2), F(40 * u), 1, 0.25, 0.2, 1, LEFT)
  else
    text(hp, F(x + F(16 * u)), F(y + row2), F(40 * u), 1, 1, 1, 1, LEFT)
  end
  hud_health_bar(F(x + F(16 * u)), F(F(y + h) - F(15 * u)), F(w - F(32 * u)), u, p.hp)
  -- keys and potions as counts beside little shapes, on the health number's middle
  local mid = F(F(y + row2) + F(hmh * C055))
  local cy = F(mid - F(kmh * C05))
  local kx, iy = F(x + ix), F(mid - F(12 * iu))
  circle(kx, F(iy + F(10 * iu)), F(7 * iu), 16, 1, 0.82, 0.3, 1)
  rect(F(kx + F(4 * iu)), F(iy + F(8 * iu)), F(14 * iu), F(4 * iu), 1, 0.82, 0.3, 1)
  text(keys, F(kx + F(22 * iu)), cy, bs, 1, 0.9, 0.6, 1, LEFT)
  kx = F(x + px)
  circle(kx, F(iy + F(12 * iu)), F(8 * iu), 16, 0.35, 0.6, 1, 1)
  rect(F(kx - F(3 * iu)), F(iy - F(2 * iu)), F(6 * iu), F(8 * iu), 0.75, 0.8, 0.9, 1)
  text(pots, F(kx + F(16 * iu)), cy, bs, 0.7, 0.85, 1, 1, LEFT)
  -- the charms held, with their seconds, wrapped to this half of the screen, by the panel's outer side
  local cb = charm_line(i, p)
  if cb ~= "" then
    local wrap = F(F(csx * C05) - F(24 * u))
    local _, cmh = measure_box(cb, wrap, bs)
    local cy2 = bottom and F(F(y - F(2 * u)) - cmh) or F(F(y + h) + F(4 * u))
    text_box(cb, right and F(F(F(x + w) - F(4 * u)) - wrap) or F(x + F(4 * u)), cy2, wrap, bs, 1, 0.88, 0.45, 1, right and RIGHT or LEFT)
  end
end

-- a seat's ready prompt, on two lines when one is wider than its box
local function ready_line(i, size, maxw)
  if not G.ready[i] then return "{fire}: ready" end
  return prompt_size("READY  {fire}: change", i, size) <= maxw and "READY  {fire}: change" or "READY\n{fire}: change"
end

-- the two lines of a hero's role, wrapped to the box, stacked
local function role_h(role, wrap, size)
  local h = 0.0
  for l = 0, 1 do
    local _, csy = cw.r2d_canvas_size()
    local _, bh = measure_box(role[l], wrap, size)
    h = F(h + fmax(F(F(34 * csy) / 1080.0), bh))
  end
  return h
end

-- ── the way on ─────────────────────────────────────────────────────────

-- "EXIT" over every way down on the screen, and, once a floor has been walked GUIDE_TICKS without going down, an
-- arrow by the leading hero pointing a few tiles along the way to the exit (or to a key, while a shut door stands
-- between the team and the exit and nobody holds one), and a ring round that key when it is on the screen
local GUIDE_TICKS = 20 * 60
local guide_prev, guide_dist, gq, gpath = {}, {}, {}, {}
for i = 0, MZ_MAX * MZ_MAX - 1 do guide_prev[i], guide_dist[i], gq[i], gpath[i] = -1, 0xffff, 0, 0 end
local DX, DY = { [0] = 1, -1, 0, 0 }, { [0] = 0, 0, 1, -1 }

-- what the arrow points to: 1 the exit, 2 a key, 0 nothing (no way); then wx, wz the goal and ax, az a point a few
-- tiles along the way to it from the hero
local function guide_goal(s, hero)
  local m = s.m
  local keys = 0
  for i = 0, MAXP - 1 do
    if s.p[i].active and not s.p[i].down then keys = keys + s.p[i].keys end
  end
  local W = m.w
  local n, qh, qt = W * m.h, 0, 0
  for i = 0, n - 1 do guide_dist[i], guide_prev[i] = 0xffff, -1 end
  local hx, hy = s.p[hero].x, s.p[hero].y
  local sx, sy = mz_tx(m, hx), mz_ty(m, hy)
  if not mz_in(m, sx, sy) then return 0 end
  guide_dist[sy * W + sx] = 0
  gq[qt] = sy * W + sx
  qt = qt + 1
  local t = s.t
  while qh < qt do
    local c = gq[qh]
    qh = qh + 1
    local cx, cy = c % W, c // W
    for d = 0, 3 do
      local nx, ny = cx + DX[d], cy + DY[d]
      local k = ny * W + nx
      if mz_in(m, nx, ny) and guide_dist[k] == 0xffff then
        local tt = t[ny * MZ_MAX + nx]
        if tt == T_FLOOR or (tt == T_DOOR and keys > 0) then
          guide_dist[k], guide_prev[k] = (guide_dist[c] + 1) & 0xffff, c
          gq[qt] = k
          qt = qt + 1
        end
      end
    end
  end
  local goal, kind = -1, 0
  local e = 0
  while e < m.nexit and kind ~= 1 do
    local k = m.exit[e][1] * W + m.exit[e][0]
    if m.exit[e][2] == 1 and guide_dist[k] ~= 0xffff then goal, kind = k, 1 end
    e = e + 1
  end
  if kind == 0 then
    for i = 0, MAXG - 1 do
      local g = s.g[i]
      if g.alive and g.kind == IT_KEY then
        local gx, gy = mz_tx(m, g.x), mz_ty(m, g.y)
        local k = gy * W + gx
        if mz_in(m, gx, gy) and guide_dist[k] ~= 0xffff and (goal < 0 or guide_dist[k] < guide_dist[goal]) then goal, kind = k, 2 end
      end
    end
  end
  if kind == 0 then return 0 end
  local wx, wz = mz_wx(m, goal % W), mz_wz(m, goal // W)
  -- the farthest tile on the way, at most 5 steps on, that the hero can walk to in a straight line (a body's width
  -- clear of every wall), so the arrow never points into a corner
  local np = 0
  local pp = goal
  while pp >= 0 and np < MZ_MAX * MZ_MAX do
    gpath[np] = pp
    np = np + 1
    pp = guide_prev[pp]
  end
  local pick = np >= 2 and gpath[np - 2] or goal
  local k = np - 2
  while k >= 0 and guide_dist[gpath[k]] <= 5 do
    local tx, tz = mz_wx(m, gpath[k] % W), mz_wz(m, gpath[k] // W)
    local dx, dz = F(tx - hx), F(tz - hy)
    local l = F(sqrt(F(F(dx * dx) + F(dz * dz))))
    local nx, nz = l > 0 and F(-dz / l) or 0.0, l > 0 and F(dx / l) or 0.0
    local clear = true
    local steps = trunc(F(l / C04)) + 1
    local i = 1
    while i <= steps and clear do
      local sd = -1
      while sd <= 1 and clear do
        local f = F(i / F(steps))
        local x, z = F(F(hx + F(dx * f)) + F(F(nx * C05) * sd)), F(F(hy + F(dz * f)) + F(F(nz * C05) * sd))
        local cx, cz = mz_tx(m, x), mz_ty(m, z)
        local c = mz_in(m, cx, cz) and t[cz * MZ_MAX + cx] or T_WALL
        clear = c == T_FLOOR or (c == T_DOOR and keys > 0)
        sd = sd + 1
      end
      i = i + 1
    end
    if clear then pick = gpath[k] end
    k = k - 1
  end
  return kind, wx, wz, mz_wx(m, pick % W), mz_wz(m, pick // W)
end

local down_slot = slots(st.MZ_MAXEXIT)
local tri = { 0, 0, 0, 0, 0, 0 }
local function guide(csx, csy, u)
  local s = G.S
  G.guide_kind = 0
  if s.state ~= ST_PLAY or G.guide_off ~= 0 then return end
  local pulse = F(C05 + F(C05 * cw.sin(F(s.tick * C01))))
  local m = s.m
  for e = 0, m.nexit - 1 do -- EXIT over each hatch, in a ring of light
    local x, z = mz_wx(m, m.exit[e][0]), mz_wz(m, m.exit[e][1])
    local ok0, u0, v0 = vscreen(x, 0.0, z)
    if ok0 then
      local ok1, u1 = vscreen(F(x + TILE08), 0.0, z)
      if ok1 then
        local cx, cy = F(u0 * csx), F(v0 * csy)
        local r = F(u1 - u0)
        if r < 0 then r = -r end
        r = F(r * csx)
        local deep = m.exit[e][2] > 1
        local cr, cg, cb = deep and 0.55 or 1, deep and 0.8 or 0.85, deep and 1 or 0.4
        circle_lines(cx, cy, F(r * F(1.0 + F(C012 * pulse))), F(4 * u), 48, cr, cg, cb, F(C055 + F(C035 * pulse)))
        local b = deep and line(down_slot[e], "DOWN %d", m.exit[e][2]) or "EXIT"
        local th = measure_h(b, F(30 * u))
        text(b, cx, F(F(cy - F(r * C115)) - th), F(30 * u), cr, cg, cb, 1, CENTER)
        G.exits_marked = G.exits_marked + 1
      end
    end
  end
  if s.floor_ticks < GUIDE_TICKS then return end
  local hero = -1
  local i = 0
  while i < MAXP and hero < 0 do
    if sim.player_leads(s, i) then hero = i end
    i = i + 1
  end
  if hero < 0 then return end
  local kind, gx, gz, ax, az = guide_goal(s, hero)
  if kind == 0 then return end
  local p = s.p[hero]
  local okg, gu, gv = vscreen(gx, 0.5, gz)
  if okg and gu > C004 and gu < C096 and gv > C008 and gv < C094 then
    if kind == 2 then -- the key in sight: a ring round it
      circle_lines(F(gu * csx), F(gv * csy), F(F(36 + F(8 * pulse)) * u), F(4 * u), 40, 1, 0.85, 0.3, F(C06 + F(C03 * pulse)))
      text("KEY", F(gu * csx), F(F(F(gv * csy) - F(52 * u)) - measure_h("KEY", F(30 * u))), F(30 * u), 1, 0.85, 0.3, 1, CENTER)
    end
  end
  local okh, hu, hv = vscreen(p.x, 1.0, p.y)
  if not okh then return end
  local okp, pu, pv = vscreen(ax, 1.0, az)
  if not okp then return end
  local dx, dy = F(F(pu - hu) * csx), F(F(pv - hv) * csy)
  local l = F(sqrt(F(F(dx * dx) + F(dy * dy))))
  if l < 1 then return end
  dx, dy = F(dx / l), F(dy / l)
  G.guide_kind, G.guide_u, G.guide_v = kind, pu, pv
  local d = F(F(96 + F(10 * pulse)) * u)
  local hx, hy = F(hu * csx), F(hv * csy)
  local d30, u20 = F(d + F(30 * u)), F(20 * u)
  tri[1], tri[2] = F(hx + F(dx * d30)), F(hy + F(dy * d30))
  tri[3], tri[4] = F(F(hx + F(dx * d)) - F(F(dy * 20) * u)), F(F(hy + F(dy * d)) + F(F(dx * 20) * u))
  tri[5], tri[6] = F(F(hx + F(dx * d)) + F(F(dy * 20) * u)), F(F(hy + F(dy * d)) - F(F(dx * 20) * u))
  local cg, cb = kind == 1 and 0.85 or 0.8, kind == 1 and 0.4 or 0.25
  polygon(tri, 1, cg, cb, 0.95)
  polygon_lines(tri, F(C25 * u), 0, 0, 0, 0.85)
  local what = kind == 1 and "EXIT" or "KEY"
  local d70 = F(d + F(70 * u))
  local lx, ly = F(hx + F(dx * d70)), F(F(hy + F(dy * d70)) - F(measure_h(what, F(30 * u)) * C05))
  text(what, lx, ly, F(30 * u), 1, cg, cb, 0.95, CENTER)
end

-- the floor banner: FLOOR n, the tileset's name (and on the first floor what the buttons do), in the band at the
-- top or the bottom of the screen where no hero stands (never over the team: the camera puts it in the middle),
-- easing in over a third of a second and out over two thirds; each line under the last as measured; not under the
-- pause menu
local floor_slot = slot()
local hx0, hx1, hy0, hy1 = {}, {}, {}, {}
local function banner(csx, csy, u, top)
  local S = G.S
  local b = line(floor_slot, "FLOOR %d", S.floor)
  local th = S.m.theme
  local theme = THEME_NAME[th < 0 and 0 or th > MZ_THEMES - 1 and MZ_THEMES - 1 or th]
  local help = S.floor == 1 and G.floors_done == 0
  local bs, maxw = F(26 * u), F(csx - F(2 * 340 * u)) -- clear of the players' corner panels
  local hl = help and fit_prompt("{fire}: hold to shoot   {magic}: a potion   walk into a monster to fight it", 0, bs, maxw) or nil
  local m0w, m0h = measure(b, F(72 * u))
  local m1w, m1h = measure(theme, F(34 * u))
  local m2x, m2y = 0.0, 0.0
  if hl then m2x, m2y = prompt_size(hl, 0, bs) end
  local h, w = F(F(m0h + m1h) + (hl and F(F(14 * u) + m2y) or 0)), fmax(fmax(m0w, m1w), m2x)
  -- the heroes' boxes on screen: feet to the P tag over the head, a body's width
  local nh = 0
  for i = 0, MAXP - 1 do
    local p = S.p[i]
    if p.active and not p.down then
      local okf, fu, fv = vscreen(p.x, 0.0, p.y)
      if okf then
        local okt, _, tv = vscreen(p.x, F(2.2), p.y)
        if okt then
          hx0[nh], hx1[nh] = F(F(fu * csx) - F(48 * u)), F(F(fu * csx) + F(48 * u))
          hy0[nh], hy1[nh] = F(F(F(tv * csy) - F(8 * u)) - measure_h("P1", bs)), F(F(fv * csy) + F(8 * u))
          nh = nh + 1
        end
      end
    end
  end
  local ys0, ys1 = fmax(F(top + F(24 * u)), F(csy * C01)), F(F(csy * C086) - h)
  local x0, x1 = F(F(F(csx * C05) - F(w * C05)) - F(12 * u)), F(F(F(csx * C05) + F(w * C05)) + F(12 * u))
  local cover0, cover1 = 0.0, 0.0
  for i = 0, nh - 1 do
    local ox = fmax(0, F(fmin(x1, hx1[i]) - fmax(x0, hx0[i])))
    cover0 = F(cover0 + F(ox * fmax(0, F(fmin(F(ys0 + h), hy1[i]) - fmax(ys0, hy0[i])))))
    cover1 = F(cover1 + F(ox * fmax(0, F(fmin(F(ys1 + h), hy1[i]) - fmax(ys1, hy0[i])))))
  end
  local side = G.banner_side
  local here, there = side == 0 and cover0 or cover1, side == 0 and cover1 or cover0
  if here > 0 and there < here then -- stays put until a hero walks under it
    side = 1 - side
    G.banner_side = side
  end
  local y = G.banner_centre ~= 0 and F(csy * C03) or (side == 0 and ys0 or ys1) -- (the control: the middle, as before)
  if G.banner_centre ~= 0 then
    local c = 0.0
    for i = 0, nh - 1 do
      c = F(c + F(fmax(0, F(fmin(x1, hx1[i]) - fmax(x0, hx0[i]))) * fmax(0, F(fmin(F(y + h), hy1[i]) - fmax(y, hy0[i])))))
    end
    if c > 0 then G.banner_hit = G.banner_hit + 1 end
  elseif (side == 0 and cover0 or cover1) > 0 then
    G.banner_hit = G.banner_hit + 1
  end
  G.banner_shown = G.banner_shown + 1
  local a = clamp01(fmin(F(G.banner_t / 40.0), F((180 - G.banner_t) / 20.0)))
  a = smooth(a)
  y = F(y + text_h(b, F(csx * C05), y, F(72 * u), 1, 0.85, 0.45, a, CENTER))
  y = F(y + text_h(theme, F(csx * C05), y, F(34 * u), 1, 0.95, 0.85, a, CENTER))
  if hl then prompt_text(font, hl, 0, F(csx * C05), F(y + F(14 * u)), bs, 1, 1, 1, a, CENTER) end
end

-- the floor's tally card over the black of the stair: each player's kills, treasure, food eaten and shot, keys,
-- and a title for the best of each; easing in and out (no step)
local TITLE = { [0] = "MOST KILLS", "MOST TREASURE", "THE HUNGRIEST", "SHOT THE FOOD", "KEY KEEPER" }
local LABEL = { [0] = "kills", "treasure", "food eaten", "food shot", "keys" }
local val, best = {}, { [0] = -1, -1, -1, -1, -1 }
for i = 0, MAXP - 1 do val[i] = { [0] = 0, 0, 0, 0, 0 } end
local cleared_slot, best_slot = slot(), slot()
local tally_name = slots(MAXP)
local function tally(csx, csy, u)
  local s = G.S
  local a, bs = clamp01(fmin(F(G.tally_t / 12.0), F((TALLY_TICKS - G.tally_t) / 12.0))), F(26 * u)
  a = smooth(a)
  local b = line(cleared_slot, "FLOOR %d CLEARED", s.floor)
  local mx = F(csx * C05)
  local y = F(csy * C012)
  y = F(y + text_h(b, mx, y, F(60 * u), 1, 0.85, 0.45, a, CENTER))
  -- the titles: the one best at each (more than nothing, and alone at the top)
  for i = 0, MAXP - 1 do
    local p, v = s.p[i], val[i]
    v[0], v[1], v[2], v[3], v[4] = p.fl_kills, p.fl_gold, p.fl_food, p.fl_shot_food, p.fl_keys
  end
  for k = 0, 4 do
    best[k] = -1
    local top, n = 0, 0
    for i = 0, s.players - 1 do
      if s.p[i].active then
        if val[i][k] > top then top, best[k], n = val[i][k], i, 1
        elseif val[i][k] == top and top > 0 then n = n + 1 end
      end
    end
    if n ~= 1 or s.players < 2 then best[k] = -1 end -- a tie, or one player: no title
  end
  local bw, by, rh = F(csx * C022), fmax(F(csy * C03), F(y + F(30 * u))), fmax(F(34 * u), F(measure_h("kills 0", bs) + F(4 * u)))
  local bh = F(F(F(F(F(F(F(20 * u) + measure_h("P1", F(30 * u))) + F(6 * u)) + measure_h("MOST KILLS", bs)) + F(12 * u)) + F(5 * rh)) + F(16 * u))
  for i = 0, s.players - 1 do
    local p = s.p[i]
    if p.active then
      local bx = F(csx * F(C05 + F(F(i - F((s.players - 1) * C05)) * C024)))
      local x0 = F(bx - F(bw * C05))
      local pc, nc = PC[i], NAME[i]
      rect(x0, by, bw, bh, 0.03, 0.03, 0.05, F(C085 * a))
      rect(x0, by, bw, F(8 * u), pc[1], pc[2], pc[3], a)
      b = line(tally_name[i], "P%d  %s", i + 1, sim.class_name(p.cls))
      local ty = F(by + F(20 * u))
      ty = F(ty + F(text_h(b, bx, ty, F(30 * u), nc[1], nc[2], nc[3], a, CENTER) + F(6 * u)))
      local title = ""
      for k = 0, 4 do
        if best[k] == i then title = TITLE[k] break end
      end
      ty = F(ty + F(fmax(measure_h("MOST KILLS", bs), text_h(title, bx, ty, bs, 1, 0.85, 0.35, a, CENTER)) + F(12 * u)))
      for k = 0, 4 do
        text(LABEL[k], F(x0 + F(18 * u)), ty, bs, 0.85, 0.85, 0.85, a, LEFT)
        b = istr(val[i][k])
        if best[k] == i then
          text(b, F(F(x0 + bw) - F(18 * u)), ty, bs, 1, 0.85, 0.35, a, RIGHT)
        else
          text(b, F(F(x0 + bw) - F(18 * u)), ty, bs, 1, 1, 1, a, RIGHT)
        end
        ty = F(ty + rh)
      end
    end
  end
  y = F(F(by + bh) + F(24 * u))
  b = line(best_slot, "best floor %d", G.best_floor > s.floor and G.best_floor or s.floor)
  y = F(y + F(text_h(b, mx, y, bs, 1, 0.92, 0.75, a, CENTER) + F(10 * u)))
  if G.tally_t > 30 then prompt_text(font, "{fire}: go on", 0, mx, y, bs, 1, 1, 1, a, CENTER) end
end

local ROLE = { [0] = { [0] = "fights best hand to hand,", "throws axes" }, { [0] = "the heaviest armour,", "a thrown hammer" },
  { [0] = "fireballs, and potions", "that crack spawners" }, { [0] = "the fastest feet", "and the quickest bow" } }
local PTAG = { [0] = "P1", "P2", "P3", "P4" }
local start_slot, top_slot = slot(), slot()
local CHOOSE = "{move_left|move_right}: choose"
function M.hud()
  local csx, csy = cw.r2d_canvas_size()
  local u = F(csy / 1080.0)
  local bs = F(26 * u)
  local S = G.S
  keep_epoch()
  cw.r2d_begin(nil)
  if G.phase == PH_PICK then
    local mx = F(csx * C05)
    local y = F(csy * C016)
    y = F(y + text_h("CHOOSE YOUR HEROES", mx, y, F(60 * u), 1, 0.85, 0.45, 1, CENTER))
    local by, bw = fmax(F(csy * C034), F(y + F(30 * u))), F(csx * C022)
    local inner, bh = F(bw - F(24 * u)), F(csy * C04)
    -- the boxes' height: what the tallest needs at this text size (each box measured from its own text)
    for i = 0, G.players - 1 do
      local _, choose_y = prompt_size(CHOOSE, i, bs)
      local _, ready_y = prompt_size(ready_line(i, bs, inner), i, bs)
      local need = F(F(F(F(F(F(F(F(F(F(F(20 * u) + measure_h("P1", F(30 * u))) + F(8 * u)) + measure_h(sim.class_name(G.cls[i]), F(48 * u))) + F(10 * u)) +
        role_h(ROLE[G.cls[i]], inner, bs)) + F(30 * u)) + choose_y) + F(14 * u)) + ready_y) + F(34 * u))
      bh = fmax(bh, need)
    end
    for i = 0, G.players - 1 do
      local bx = F(csx * F(C05 + F(F(i - F((G.players - 1) * C05)) * C024)))
      local pc = PC[i]
      rect(F(bx - F(bw * C05)), by, bw, bh, 0.03, 0.03, 0.05, 0.8)
      rect(F(bx - F(bw * C05)), by, bw, F(8 * u), pc[1], pc[2], pc[3], 1)
      local ty = F(by + F(20 * u))
      ty = F(ty + text_h(PTAG[i], bx, ty, F(30 * u), pc[1], pc[2], pc[3], 1, CENTER))
      ty = fmax(F(ty + F(8 * u)), F(by + F(70 * u)))
      ty = F(ty + text_h(sim.class_name(G.cls[i]), bx, ty, F(48 * u), 1, 1, 1, 1, CENTER))
      ty = fmax(F(ty + F(10 * u)), F(by + F(140 * u)))
      for l = 0, 1 do -- each line wrapped to the box, under the last as measured
        local _, lh = text_box(ROLE[G.cls[i]][l], F(bx - F(inner * C05)), ty, inner, bs, 0.85, 0.85, 0.85, 1, CENTER)
        ty = F(ty + fmax(F(34 * u), lh))
      end
      -- the two prompts from the box's bottom up
      local ready = ready_line(i, bs, inner)
      local _, ready_y = prompt_size(ready, i, bs)
      local _, choose_y = prompt_size(CHOOSE, i, bs)
      local ry = F(F(by + bh) - fmax(F(60 * u), F(ready_y + F(34 * u))))
      local cy = fmin(F(F(by + bh) - F(110 * u)), F(F(ry - F(14 * u)) - choose_y))
      prompt_text(font, CHOOSE, i, bx, cy, bs, 1, 1, 1, 0.9, CENTER)
      if G.ready[i] then
        prompt_text(font, ready, i, bx, ry, bs, 0.5, 1, 0.5, 1, CENTER)
      else
        prompt_text(font, ready, i, bx, ry, bs, 1, 0.9, 0.5, 1, CENTER)
      end
    end
    if G.best_floor > 20 then
      local fy = fmax(F(csy * C082), F(F(by + bh) + F(16 * u)))
      fy = F(fy + text_h(G.start_floor == 1 and "FROM FLOOR 1" or "FROM THE FURTHEST TILESET", mx, fy, bs, 1, 0.9, 0.6, 1, CENTER))
      local b = line(start_slot, "{join}: start at floor %d", G.start_floor == 1 and ((G.best_floor - 1) // 20) * 20 + 1 or 1)
      prompt_text(font, b, 0, mx, fmax(F(fy + F(4 * u)), F(csy * C086)), bs, 1, 1, 1, 0.9, CENTER)
    end
    cw.r2d_end()
    return
  end
  local show = AUTOPILOT and cw.test_env("CRAWLER_HUD_SHOW") ~= nil
  for i = 0, S.players - 1 do hud_player(i, u, csx, csy, show) end
  for i = 0, S.players - 1 do -- P1..P4 over each hero: who is who without the colours
    local p = S.p[i]
    if p.active and not p.down then
      local ok, su, sv = vscreen(p.x, F(2.2), p.y)
      if ok then
        local t = PTAG[i]
        local th = measure_h(t, bs)
        local nc = NAME[i]
        text(t, F(su * csx), F(F(F(sv * csy) - F(4 * u)) - th), bs, nc[1], nc[2], nc[3], 1, CENTER)
        local ct = G.call_t[i]
        if ct > 0 then -- the callout over the tag, easing in and out (a quarter second each)
          local a = smooth(clamp01(fmin(F((100 - ct) / 15.0), F(ct / 15.0))))
          local cc = CALLC[i]
          text(G.call[i], F(su * csx), F(F(F(F(sv * csy) - F(10 * u)) - th) - measure_h(G.call[i], bs)), bs, cc[1], cc[2], cc[3], a, CENTER)
        end
      end
    end
  end
  guide(csx, csy, u)
  local mx = F(csx * C05)
  local top = F(F(12 * u) + text_h(line(top_slot, "FLOOR %d", S.floor), mx, F(12 * u), F(30 * u), 1, 0.92, 0.75, 1, CENTER))
  if G.banner_t > 0 and cw.shell_hud_shown() then banner(csx, csy, u, top) end
  if S.floor_ticks > 175 * 60 and S.floor_ticks < 186 * 60 then
    text("THE DOORS GIVE WAY", mx, fmax(F(csy * C022), F(top + F(12 * u))), F(40 * u), 1, 0.75, 0.4, 1, CENTER)
  end
  if S.state == ST_EXIT or S.state == ST_WON then -- the fade down the stairs
    local a = clamp01(F(S.state_ticks / 50.0))
    rect(0, 0, csx, csy, 0, 0, 0, a)
  end
  if S.state == ST_WON and G.tally_t > 0 then tally(csx, csy, u) end
  if S.state == ST_OVER then
    local y = F(csy * C04)
    y = F(y + text_h("THE TEAM HAS FALLEN", mx, y, F(64 * u), 1, 0.3, 0.25, 1, CENTER))
    text("the floor begins again", mx, F(y + F(4 * u)), F(28 * u), 1, 1, 1, 1, CENTER)
  end
  cw.r2d_end()
end

-- ── frame ──────────────────────────────────────────────────────────────

-- Prompts draw the pad's glyphs: the game binds no keys (every wasmcart host maps the keyboard to pad 0 with its
-- own keymap), so a raw key a host still passes (one outside its keymap), or the mouse in play, would leave the
-- engine on a device with no bindings and the glyph would draw nothing. Asked once a frame; the shell's menus keep
-- the mouse. Only this game's own forcing is undone each frame, so a test's forced device stands.
local as_pad = { [0] = false, false, false, false }
function M.prompts_as_pad(in_play)
  frames = frames + 1
  for p = 0, 3 do
    if as_pad[p] then
      cw.prompt_force_device(p, cw.PROMPT_NONE)
      as_pad[p] = false
    end
    local d = cw.prompt_device_of(p)
    if d == cw.PROMPT_KEYBOARD or (d == cw.PROMPT_MOUSE and in_play) then
      cw.prompt_force_device(p, cw.PROMPT_PAD)
      as_pad[p] = true
    end
  end
end

-- init()'s font
function M.init()
  font = cw.ui_font_sans()
  cw.prompt_set_font(font)
  colours()
end
if G.cells then M.init() end -- a reload: the font is the engine's still

return M
