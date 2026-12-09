-- Pirates in Lua: the HUD and the title, pause and result screens (../pirates-c/src/main.c: tstyle to draw_hud).
--
-- The HUD is laid out from measured text: the player's text scale (cartwheel/render2d.h "text size") grows every
-- line, so panels take their size from what they hold and stack by measured heights, and lines too wide for their
-- box wrap. Every text sits on a panel of its own (own_backdrop). Sizes are a share of the canvas height: body text
-- 26 px at 1080 lines or more.
--
-- What a frame draws is the C game's, call for call. Two things are kept between frames so a frame of play makes no
-- garbage: a text is formatted again only when a number in it changes (the slots below), and a prompt line's flow
-- into its box (pflow: which groups share a line) is worked out once for a string, a box and a set of glyphs.
-- Every place and size is worked out in the C game's 32-bit floats (F() after each operation): a text a
-- hundred-thousandth of a pixel off is drawn a shade different, and two spots that tie for a label must go the
-- same way.
local cw = cw
local st = require "state"
local G, E = st.G, st.eruption
local sim = require "sim"

local F = math.fround
local sqrt, floor, abs = math.sqrt, math.floor, math.abs
local format, find, sub, byte = string.format, string.find, string.sub, string.byte
local cw_sin, cw_cos = cw.sin, cw.cos
local rect, r2d_line, apply_mat4 = cw.r2d_rect, cw.r2d_line, cw.t3_vec3_apply_mat4

local CAPTAINS, SHIPS, ROCKFALLS = st.CAPTAINS, st.SHIPS, st.ROCKFALLS
local TITLE, PLAYING, RESULT = st.TITLE, st.PLAYING, st.RESULT
local VOYAGE, RACE, TEAMS = st.VOYAGE, st.RACE, st.TEAMS
local TIMBER, IRON, COIN = st.TIMBER, st.IRON, st.COIN
local PI = st.PI
local LEFT, CENTER, RIGHT = cw.ALIGN_LEFT, cw.ALIGN_CENTER, cw.ALIGN_RIGHT

local M = {}

local C04, C05, C06, C11 = F(.4), F(.5), F(.6), F(1.1)

local function clampf(x, lo, hi) return x < lo and lo or x > hi and hi or x end
local function held_total(s) return s.held[0] + s.held[1] + s.held[2] end

-- colours: { r, g, b, a } as the engine reads them
local function hex(c) return { cw.hex(c) } end
local WHITE = { 1, 1, 1, 1 }
local PLAYER = { [0] = hex(st.PLAYER_COLOR[0]), hex(st.PLAYER_COLOR[1]), hex(st.PLAYER_COLOR[2]), hex(st.PLAYER_COLOR[3]) }
local GOLD, SAND, MINT, GREY, SEA_GREEN = hex(0xffdb92ff), hex(0xffdf9dff), hex(0xa9f2c1ff), hex(0x9aa6afff), hex(0x87c5a0ff)
local BAR_BACK, WIND_INK, ARROW_INK, HINT_INK = hex(0x42515bff), hex(0xc2d6e0ff), hex(0xe8f4faff), hex(0xd7d6caff)
local PLACE_INK, SETTINGS_INK, AQUA, WARN_INK = hex(0xece1c4ff), hex(0xc2c9cdff), hex(0xa9f2e8ff), hex(0xffd59bff)
local HARBOR_INK, RING_INK, MERCHANT_INK, PATROL_INK = hex(0xffe6baff), hex(0xffb754ee), hex(0xe4bd47ff), hex(0xf2907aff)
local HULL_BACK, TRAIL_INK = hex(0x342c29ff), hex(0xffe3b4ff)
local fade_ink = { 1, 1, 1, 1 } -- a colour whose numbers change (one table, reused)
local function ink(r, g, b, a) fade_ink[1], fade_ink[2], fade_ink[3], fade_ink[4] = r, g, b, a; return fade_ink end

local function box(x, y, w, h, c) rect(x, y, w, h, c[1], c[2], c[3], c[4]) end

-- the one text style, set for each call
local style = { size = 0.0, color = WHITE, wrap_width = 0.0, align = LEFT, own_backdrop = true }
-- a text in the box [x, x + width] (wrapped there); returns its measured height
local function line(str, x, y, size, color, width, align)
  style.size, style.color, style.wrap_width, style.align = size, color, width, align
  local _, h = cw.r2d_text(G.font, str, x, y, style)
  return h
end
-- width, height
local function measure(str, size, width)
  style.size, style.color, style.wrap_width, style.align = size, WHITE, width, LEFT
  return cw.font_measure(G.font, str, style)
end
local function measure_h(str, size, width)
  local _, h = measure(str, size, width)
  return h
end

-- a text formatted again only when what it shows changes: a slot holds the last values and their string
local function slot() return { fmt = false, a = false, b = false, c = false, d = false, str = "" } end
local function text(s, fmt, a, b, c, d)
  if s.a ~= a or s.b ~= b or s.c ~= c or s.d ~= d or s.fmt ~= fmt then
    s.fmt, s.a, s.b, s.c, s.d = fmt, a, b, c, d
    s.str = format(fmt, a, b, c, d)
  end
  return s.str
end
local function slots(n) local t = {} for i = 0, n - 1 do t[i] = slot() end return t end
-- (int) of a float, as C truncates it
local function trunc(x) return x >= 0 and floor(x) or -floor(-x) end

-- A line with button prompts in it (cartwheel/prompt.h markup: "{dock} bank cargo"), for one captain (-1: every
-- seat, on the shared screens), flowed into the box [x, x + width]: its groups (runs of three or more spaces part
-- them) stay whole and go onto as many lines as they need; only a group wider than the box breaks between its
-- words. draw false only measures. Returns the height.
--
-- flow() is the C game's pflow with its lines kept instead of drawn: the same candidates measured in the same
-- order, the same breaks. Its result is kept by string until the glyphs or the text scale change (flow_epoch).
local function prompt_width(s, player, size)
  local w = cw.prompt_text_size(G.font, s, player, size)
  return w
end
local function prompt_height(s, player, size)
  local _, h = cw.prompt_text_size(G.font, s, player, size)
  return h
end
local function flow(str, player, size, width)
  local lines, heights, n = {}, {}, 0
  local function out_line(s)
    n = n + 1; lines[n] = s; heights[n] = prompt_height(s, player, size)
  end
  local out = ""
  local p, len = 1, #str
  while byte(str, p) == 32 do p = p + 1 end
  while p <= len do
    -- the next group: up to a run of 3+ spaces
    local e = find(str, "   ", p, true) or len + 1
    local nxt = e
    while byte(str, nxt) == 32 do nxt = nxt + 1 end
    local group = sub(str, p, e - 1)
    local cand = out ~= "" and (out .. "    " .. group) or group
    if out == "" or prompt_width(cand, player, size) <= width then
      out = cand
    else
      out_line(out)
      out = group
    end
    -- a group too wide alone: its words, as many as fit a line
    while prompt_width(out, player, size) > width do
      local cut
      for q = #out, 2, -1 do
        if byte(out, q) == 32 and prompt_width(sub(out, 1, q - 1), player, size) <= width then cut = q; break end
      end
      if not cut then cut = find(out, " ", 1, true) end
      if not cut then break end
      out_line(sub(out, 1, cut - 1))
      local r = cut + 1
      while byte(out, r) == 32 do r = r + 1 end
      out = sub(out, r)
    end
    p = nxt
  end
  if out ~= "" then out_line(out) end
  return { size = size, width = width, n = n, lines = lines, heights = heights }
end
local function flow_tables() return { [-1] = {}, [0] = {}, {}, {}, {} } end -- by player, then by string
local flows, flow_count = flow_tables(), 0
local epoch = { scale = -1.0, [0] = -1, -1, -1, -1 }
-- the glyphs a prompt draws and the size of every text: when one changes, every kept flow is stale
local function flow_epoch()
  local scale = cw.text_scale()
  local d0, d1, d2, d3 = cw.prompt_device_of(0), cw.prompt_device_of(1), cw.prompt_device_of(2), cw.prompt_device_of(3)
  if scale ~= epoch.scale or d0 ~= epoch[0] or d1 ~= epoch[1] or d2 ~= epoch[2] or d3 ~= epoch[3] or flow_count > 600 then
    epoch.scale, epoch[0], epoch[1], epoch[2], epoch[3] = scale, d0, d1, d2, d3
    flows, flow_count = flow_tables(), 0
  end
end
local function pflow(str, player, x, y, size, color, width, align, draw)
  local kept = flows[player]
  local f = kept[str]
  if not f or f.size ~= size or f.width ~= width then
    if not f then flow_count = flow_count + 1 end
    f = flow(str, player, size, width)
    kept[str] = f
  end
  local top, heights = y, f.heights
  if draw then
    local px = align == CENTER and F(x + F(width * C05)) or align == RIGHT and F(x + width) or x
    local lines = f.lines
    for k = 1, f.n do
      cw.prompt_text(G.font, lines[k], player, px, y, size, color[1], color[2], color[3], color[4], align)
      y = F(y + heights[k])
    end
  else
    for k = 1, f.n do y = F(y + heights[k]) end
  end
  return F(y - top)
end
local function pline(str, player, x, y, size, color, width, align)
  return pflow(str, player, x, y, size, color, width, align, true)
end
-- a box's width: wider with the text scale, never past the canvas less its margins
local function text_scale_k() local k = cw.text_scale(); return k > 1 and k or 1 end
local function box_width(base, W, margin)
  local a, b = F(base * text_scale_k()), F(W - F(2 * margin))
  return a < b and a or b
end

-- the camera's two matrices as the tables the bindings take. The camera stands still, so they are read again only
-- when its place or its lens changes (and through its first frames, before the renderer has filled them in).
local V, P = nil, nil
local cam_key = {}
local cam_frames = 0
local function camera_matrices()
  local cam = cw.camera3d_t3(G.camera)
  if not cam then return false end
  local k = cam_key
  local m1, m2, m3, m4, m5, m6, m7, m8, m9, m10, m11, m12, m13, m14, m15, m16 = cw.t3_object_matrix_world(cam)
  local fov, aspect = cw.get(cam, "t3_camera", "fov"), cw.get(cam, "t3_camera", "aspect")
  cam_frames = cam_frames + 1
  if cam_frames <= 8 or not V or k[1] ~= m1 or k[2] ~= m2 or k[3] ~= m3 or k[4] ~= m4 or k[5] ~= m5 or k[6] ~= m6 or k[7] ~= m7
     or k[8] ~= m8 or k[9] ~= m9 or k[10] ~= m10 or k[11] ~= m11 or k[12] ~= m12 or k[13] ~= m13 or k[14] ~= m14
     or k[15] ~= m15 or k[16] ~= m16 or k[17] ~= fov or k[18] ~= aspect then
    k[1], k[2], k[3], k[4], k[5], k[6], k[7], k[8] = m1, m2, m3, m4, m5, m6, m7, m8
    k[9], k[10], k[11], k[12], k[13], k[14], k[15], k[16], k[17], k[18] = m9, m10, m11, m12, m13, m14, m15, m16, fov, aspect
    V, P = cw.get(cam, "t3_camera", "matrix_world_inverse"), cw.get(cam, "t3_camera", "projection_matrix")
  end
  return true
end
-- a point of the world in the camera's clip space (x and y from -1 to 1)
local function clip(x, y, z)
  x, y, z = apply_mat4(x, y, z, V)
  return apply_mat4(x, y, z, P)
end
-- the same on the canvas
local function on_canvas(x, y, z, W, H)
  local px, py = clip(x, y, z)
  return F(F(F(px * C05) + C05) * W), F(F(C05 - F(py * C05)) * H)
end
-- a ring on the water: `count` segments round (x, z), every `skip`-th left out (0: none)
local function ring(x, y, z, radius, count, skip, rest, width, W, H, r, g, b, a)
  radius = F(radius)
  for j = 0, count - 1 do
    if skip == 0 or j % skip ~= rest then
      local a0, a1 = F(F((j * 2) * PI) / count), F(F(((j + 1) * 2) * PI) / count)
      local x0, y0 = on_canvas(F(x + F(radius * cw_cos(a0))), y, F(z + F(radius * cw_sin(a0))), W, H)
      local x1, y1 = on_canvas(F(x + F(radius * cw_cos(a1))), y, F(z + F(radius * cw_sin(a1))), W, H)
      r2d_line(x0, y0, x1, y1, width, r, g, b, a)
    end
  end
end

-- the captain panels at the bottom: one per active captain, side by side; each grows upward from the bottom
-- margin with what it holds (the panel, the cannon meter over it, the harbor's upgrades over that). draw false
-- only measures; returns the height of the tallest stack
local PANEL_BACK, METER_BACK, HARBOR_BACK = { 0.012, 0.035, 0.055, 0.78 }, { .012, .035, .055, .88 }, { .015, .035, .05, .91 }
local r1_slot, r2_slot, r3_slot, meter_slot = slots(CAPTAINS), slots(CAPTAINS), slots(CAPTAINS), slots(CAPTAINS)
local row_slot = { [0] = slots(CAPTAINS), slots(CAPTAINS), slots(CAPTAINS) }
local UPGRADE_NAMES = { [0] = "{upgrade_hull} Hull", "{upgrade_sails} Sails", "{upgrade_guns} Cannons" }
local UPGRADE_COSTS = { [0] = "2 wood", "2 coin", "2 iron" }
local levels, funds, rows, rh = {}, {}, {}, {}
local function captain_panels(W, H, scale, draw)
  local m, pad, gap, size = F(25 * scale), F(10 * scale), F(6 * scale), F(26 * scale)
  local count = 0
  for i = 0, CAPTAINS - 1 do if G.ships[i].active then count = count + 1 end end
  if count == 0 then return 0.0 end
  local slot_w = F(F(W - F(m * (count + 1))) / count)
  local widest = F(F(440 * scale) * text_scale_k())
  if widest < slot_w then slot_w = widest end
  local bottom, tallest = F(H - F(14 * scale)), 0.0
  local s8, pad06 = F(8 * scale), F(pad * C06)
  local slot_i = 0
  for i = 0, CAPTAINS - 1 do
    local s = G.ships[i]
    if s.active then
      local x, inner = F(m + F(slot_i * F(slot_w + m))), F(F(slot_w - F(2 * pad)) - s8)
      slot_i = slot_i + 1
      local tx = F(F(x + pad) + s8)
      local autopilot = G.autopilot & (1 << i) ~= 0
      local held = held_total(s)
      -- the panel: who, hull and cargo, the hold
      local cargo_ink = WHITE
      local r1 = text(r1_slot[i], "P%d %s     %d BANKED", i + 1, autopilot and "AUTOPILOT" or s.human and "CAPTAIN" or "BOT", s.bank)
      local r2 = text(r2_slot[i], "HULL %d    CARGO %d / 6%s", trunc(s.hp), held, s.respawn ~= 0 and "    REPAIRING" or s.protection ~= 0 and "    PROTECTED" or "")
      local r3
      if s.respawn == 0 and held == 6 then r3 = text(r3_slot[i], "HOLD FULL: RETURN TO P%d HARBOR", i + 1); cargo_ink = SAND
      elseif s.respawn == 0 and G.cargo_notice_ticks[i] > 0 then r3 = G.cargo_notice[i]; cargo_ink = MINT
      else r3 = text(r3_slot[i], "WOOD %d   IRON %d   COIN %d", s.stored[0], s.stored[1], s.stored[2]) end
      local h1 = pflow(r1, i, 0.0, 0.0, size, WHITE, inner, LEFT, false)
      local h2 = pflow(r2, i, 0.0, 0.0, size, WHITE, inner, LEFT, false)
      local h3 = pflow(r3, i, 0.0, 0.0, size, WHITE, inner, LEFT, false)
      local ph = F(F(F(F(pad + h1) + h2) + h3) + pad06)
      local top = F(bottom - ph)
      if draw then
        box(x, top, slot_w, ph, PANEL_BACK)
        box(x, top, s8, ph, PLAYER[i])
        local y = F(top + pad06)
        y = F(y + pflow(r1, i, tx, y, size, WHITE, inner, LEFT, true))
        y = F(y + pflow(r2, i, tx, y, size, SAND, inner, LEFT, true))
        pflow(r3, i, tx, y, size, cargo_ink, inner, LEFT, true)
      end
      if G.state == PLAYING and s.human then
        -- Both broadsides share the crew's existing reload timer. Show one
        -- meter, rather than suggesting the other side can fire sooner.
        local ready = s.respawn ~= 0 and 0.0 or clampf(F(1 - F(s.cooldown / (80 - s.guns * 11))), 0.0, 1.0)
        local meter_ink = s.respawn ~= 0 and GREY or s.cooldown ~= 0 and SAND or MINT
        local buf
        if s.respawn ~= 0 then buf = "CANNONS UNAVAILABLE: REPAIRING"
        elseif s.cooldown ~= 0 then buf = text(meter_slot[i], "RELOAD %.1fs   {fire_left} LEFT   {fire_right} RIGHT", F(s.cooldown / 60.0))
        else buf = "CANNONS READY   {fire_left} LEFT   {fire_right} RIGHT" end
        local th = pflow(buf, i, 0.0, 0.0, size, meter_ink, inner, LEFT, false)
        local pad04 = F(pad * C04)
        local ch = F(F(pad04 + th) + F(9 * scale))
        top = F(top - F(gap + ch))
        if draw then
          box(x, top, slot_w, ch, METER_BACK)
          pflow(buf, i, tx, F(top + pad04), size, meter_ink, inner, LEFT, true)
          local bar_y, bar_h = F(F(top + ch) - F(6 * scale)), F(3 * scale)
          box(tx, bar_y, inner, bar_h, BAR_BACK)
          box(tx, bar_y, F(inner * ready), bar_h, meter_ink)
        end
      end
      if G.state == PLAYING and s.human and s.respawn == 0 and
         (held ~= 0 or s.stored[0] ~= 0 or s.stored[1] ~= 0 or s.stored[2] ~= 0) and
         sim.harbor_distance2(i, s.x, s.z) < 36 then
        levels[0], levels[1], levels[2] = s.hull, s.sails, s.guns
        funds[0], funds[1], funds[2] = s.stored[TIMBER], s.stored[COIN], s.stored[IRON]
        local hh = pflow("HARBOR: {dock} bank cargo", i, 0.0, 0.0, size, WHITE, inner, LEFT, false)
        for k = 0, 2 do
          rows[k] = text(row_slot[k][i], "%s %d/2  %s", UPGRADE_NAMES[k], levels[k], levels[k] >= 2 and "MAX" or UPGRADE_COSTS[k])
          rh[k] = pflow(rows[k], i, 0.0, 0.0, size, WHITE, inner, LEFT, false)
        end
        local bh = F(F(F(F(F(pad06 + hh) + rh[0]) + rh[1]) + rh[2]) + pad06)
        top = F(top - F(gap + bh))
        if draw then
          box(x, top, slot_w, bh, HARBOR_BACK)
          local y = F(top + pad06)
          y = F(y + pflow("HARBOR: {dock} bank cargo", i, tx, y, size, PLAYER[i], inner, LEFT, true))
          for k = 0, 2 do
            local row_ink = levels[k] >= 2 and SEA_GREEN or funds[k] >= 2 and SAND or GREY
            y = F(y + pflow(rows[k], i, tx, y, size, row_ink, inner, LEFT, true))
          end
        end
      end
      local stack = F(bottom - top)
      if stack > tallest then tallest = stack end
    end
  end
  return F(tallest + F(14 * scale))
end

-- the bar along the top: the mode and the clock, the objective, the controls hint early in a match. draw false
-- only measures; returns its height
local BAR_PANEL = { 0.015, 0.04, 0.07, 0.73 }
local clock_slot, objective_slot = slot(), slot()
local HINT = "{turn_left|turn_right|sail_up|sail_down} SAIL     {fire_left} LEFT CANNONS     {fire_right} RIGHT CANNONS"
local function top_bar(W, scale, mode, draw)
  local m, pad = F(25 * scale), F(12 * scale)
  local obj_ink = WHITE
  local tm = text(clock_slot, "%d:%02d", G.time_left // 3600, (G.time_left // 60) % 60)
  local obj
  if G.mode == VOYAGE then
    local bank = 0
    for i = 0, CAPTAINS - 1 do bank = bank + G.ships[i].bank end
    if G.voyage_stage == 0 then obj = text(objective_slot, "1/3 SUPPLY THE FLEET: BANK %d / %d", bank, G.quota)
    elseif G.voyage_stage == 1 then obj = "2/3 BREAK THE BLOCKADE: SINK THE PATROL"
    else obj = text(objective_slot, "3/3 BRING IT HOME: BANK %d / %d", bank, G.final_quota) end
  elseif G.mode == TEAMS then
    obj = text(objective_slot, "P1 + P3: %d      P2 + P4: %d", G.ships[0].bank + G.ships[2].bank, G.ships[1].bank + G.ships[3].bank)
    obj_ink = SAND
  else obj = "COLLECT  >  BANK  >  UPGRADE" end
  local hint = G.tick < 1200 and G.humans > 0 and G.mode ~= VOYAGE and HINT or nil
  local inner = F(W - F(2 * m))
  local size26 = F(26 * scale)
  local tm_w, tm_h = measure(tm, F(31 * scale), 0.0)
  local wind_text_w, wind_text_h = measure("WIND", F(22 * scale), 0.0)
  local wind_w = F(wind_text_w + F(52 * scale)) -- the wind arrow's place, left of the clock
  local mode_w = F(F(F(inner - tm_w) - wind_w) - F(2 * m))
  local _, md_h = measure(mode, F(30 * scale), mode_w)
  local row1 = tm_h > md_h and tm_h or md_h
  local obj_w = measure(obj, size26, 0.0)
  if inner < obj_w then obj_w = inner end
  local obj_h = measure_h(obj, size26, inner)
  -- the hint sits right of the objective when both fit on the row, else under it
  local hint_side, hint_h = F(F(inner - obj_w) - F(2 * m)), 0.0
  local hint_beside = false
  if hint then
    local hs_x, hs_y = cw.prompt_text_size(G.font, hint, -1, size26)
    hint_beside = hs_x <= hint_side
    hint_h = hint_beside and hs_y or pflow(hint, -1, 0.0, 0.0, size26, WHITE, inner, RIGHT, false)
  end
  local h = F(F(F(pad + row1) + ((hint and hint_beside) and (obj_h > hint_h and obj_h or hint_h) or F(obj_h + hint_h))) + pad)
  if not draw then return h end
  box(0, 0, W, h, BAR_PANEL)
  line(mode, m, pad, F(30 * scale), GOLD, mode_w, LEFT)
  line(tm, F(F(W - m) - tm_w), pad, F(31 * scale), WHITE, 0.0, LEFT)
  do
    -- WIND and an arrow the way it blows on the map below (the camera's view of the heading)
    local wx, cy = F(F(F(F(W - m) - tm_w) - m) - wind_w), F(pad + F(row1 * C05))
    line("WIND", wx, F(cy - F(wind_text_h * C05)), F(22 * scale), WIND_INK, 0.0, LEFT)
    local dx, dy = cw_sin(sim.wind_to()), cw_cos(sim.wind_to())
    local ax, len = F(F(wx + wind_text_w) + size26), F(17 * scale)
    if camera_matrices() then
      local a_x, a_y = clip(0, 0, 0)
      local b_x, b_y = clip(F(dx * 10), 0, F(dy * 10))
      dx = F(b_x - a_x); dy = F(a_y - b_y)
      local l = F(F(sqrt(F(F(dx * dx) + F(dy * dy)))) + F(1e-6)); dx = F(dx / l); dy = F(dy / l)
    end
    local c = ARROW_INK
    local width = F(3 * scale)
    local tail_x, tail_y, tip_x, tip_y = F(ax - F(dx * len)), F(cy - F(dy * len)), F(ax + F(dx * len)), F(cy + F(dy * len))
    local dx9, dy9, dx7, dy7 = F(F(dx * 9) * scale), F(F(dy * 9) * scale), F(F(dx * 7) * scale), F(F(dy * 7) * scale)
    r2d_line(tail_x, tail_y, tip_x, tip_y, width, c[1], c[2], c[3], c[4])
    r2d_line(tip_x, tip_y, F(F(tip_x - dx9) - dy7), F(F(tip_y - dy9) + dx7), width, c[1], c[2], c[3], c[4])
    r2d_line(tip_x, tip_y, F(F(tip_x - dx9) + dy7), F(F(tip_y - dy9) - dx7), width, c[1], c[2], c[3], c[4])
  end
  local y = F(pad + row1)
  line(obj, m, y, size26, obj_ink, inner, LEFT)
  if hint then
    local c = HINT_INK
    if hint_beside then cw.prompt_text(G.font, hint, -1, F(W - m), y, size26, c[1], c[2], c[3], c[4], RIGHT)
    else pflow(hint, -1, m, F(y + obj_h), size26, c, inner, RIGHT, true) end
  end
  return h
end

-- the player's own text settings, a line for the title and the pause box
local settings_slot = slot()
local function text_settings_line()
  return text(settings_slot, "{text_size} Text size %s    {text_background} Text background %s", cw.text_scale_label(), cw.text_backdrop_label())
end

local TITLE_PANEL = { 0.015, 0.045, 0.07, 0.77 }
local mode_slot, ready_slot = slot(), slot()
local logo_style = { size = 0.0, color = GOLD, wrap_width = 0.0, align = CENTER, fixed_size = true }
local MENU = "{mode_left|mode_right} mode    {map_next} map    other captains: Start joins    {start} set sail"
local CONTROLS = "{turn_left|turn_right|sail_up|sail_down} sail    {fire_left} left cannons    {fire_right} right cannons    {game_pause} pause"
local HELP = "Sail over cargo to collect it. Return to your harbor and press {dock} to bank and repair."
local function draw_title(W, H, scale, mode)
  local m, gap = F(25 * scale), F(14 * scale)
  local inner = F(W - F(4 * m))
  local s26, s28, s29, s35 = F(26 * scale), F(28 * scale), F(29 * scale), F(35 * scale)
  local settings = text_settings_line()
  local buf = text(mode_slot, "<  %s  >", mode)
  local joined = G.joined
  local ready = text(ready_slot, "%d captain%s ready", 1 + (joined & 2 ~= 0 and 1 or 0) + (joined & 4 ~= 0 and 1 or 0) + (joined & 8 ~= 0 and 1 or 0), joined == 1 and "" or "s")
  local brief = G.mode == VOYAGE and "Supply your fleet, sink the patrol, then bank the final haul. Friendly fire is off." or
                G.mode == TEAMS and "P1 + P3 versus P2 + P4. The team with the most banked cargo wins." or
                "Bank the most cargo before time runs out. Unclaimed captains are AI rivals."
  local place = G.active_map ~= 0 and "Sheltered coves and quiet waters. A calmer place to learn the ropes." or
                "An active volcano guards the eastern passage. Clear marked water before rocks land."
  local map_name = G.active_map ~= 0 and "PALM LAGOON" or "THE GILDED SHOALS"
  -- measure the stack, then fit it: the gaps close up first, then the title (art, drawn as asked) shrinks
  local hm = measure_h(map_name, s29, inner)
  local hs = measure_h(buf, s35, inner)
  local hmenu = pflow(MENU, -1, 0.0, 0.0, s28, WHITE, inner, CENTER, false)
  local hr = measure_h(ready, s28, inner)
  local hb = measure_h(brief, s26, inner)
  local hc = pflow(CONTROLS, -1, 0.0, 0.0, s28, WHITE, inner, CENTER, false)
  local hh = pflow(HELP, -1, 0.0, 0.0, s26, WHITE, inner, CENTER, false)
  local hp = measure_h(place, s26, inner)
  local hset = pflow(settings, -1, 0.0, 0.0, s26, WHITE, inner, CENTER, false)
  local body = F(F(F(F(F(F(F(F(hm + hs) + hmenu) + hr) + hb) + hc) + hh) + hp) + hset)
  local logo, avail = F(92 * scale), F(F(H - F(2 * m)) - F(2 * gap))
  local gaps = 5
  local g = gap
  if F(F(body + F(logo * C11)) + F(gaps * g)) > avail then
    g = F(F(F(avail - body) - F(logo * C11)) / gaps)
    if g < F(4 * scale) then g = F(4 * scale) end
  end
  if F(F(body + F(logo * C11)) + F(gaps * g)) > avail then
    logo = F(F(F(avail - body) - F(gaps * g)) / C11)
    if logo < F(40 * scale) then logo = F(40 * scale) end
  end
  local total = F(F(F(F(logo * C11) + body) + F(gaps * g)) + F(2 * gap))
  local top = F(F(H - total) * C05)
  if top < m then top = m end
  box(0, top, W, total, TITLE_PANEL)
  local y = F(top + gap)
  logo_style.size, logo_style.wrap_width = logo, W
  cw.r2d_text(G.font, "PIRATES", 0, y, logo_style) -- the logo: art
  y = F(y + F(logo * C11))
  local x = F(F(W - inner) * C05)
  y = F(y + line(map_name, x, y, s29, PLACE_INK, inner, CENTER))
  y = F(y + F(line(buf, x, y, s35, WHITE, inner, CENTER) + g))
  y = F(y + pline(MENU, -1, x, y, s28, WHITE, inner, CENTER))
  y = F(y + F(line(ready, x, y, s28, GOLD, inner, CENTER) + g))
  y = F(y + F(line(brief, x, y, s26, WHITE, inner, CENTER) + g))
  y = F(y + pline(CONTROLS, -1, x, y, s28, WHITE, inner, CENTER))
  y = F(y + F(pline(HELP, -1, x, y, s26, WHITE, inner, CENTER) + g))
  y = F(y + F(line(place, x, y, s26, GOLD, inner, CENTER) + g))
  pline(settings, -1, x, y, s26, SETTINGS_INK, inner, CENTER)
end

local RESULT_PANEL = { .015, .045, .07, .94 }
local head_slot, a_slot, b_slot = slot(), slot(), slot()
local name_slot, num_slot = slots(CAPTAINS), slots(CAPTAINS)
local order, scores, names, nums, row_h = {}, {}, {}, {}, {}
local PRESS = "PRESS {start} TO CHOOSE A NEW MATCH"
local TEAM_NOTE = "Each team's score combines both captains' banked cargo."
local function draw_result(W, H, scale, top_limit)
  local m = F(25 * scale)
  local bw = box_width(F(W * F(.66)), W, m)
  local bx, inner = F(F(W - bw) * C05), F(bw - F(4 * m))
  local ix = F(bx + F(2 * m))
  local gap = F(12 * scale)
  local s22, s26, s27, s28, s52 = F(22 * scale), F(26 * scale), F(27 * scale), F(28 * scale), F(52 * scale)
  local buf
  if G.mode == VOYAGE then buf = G.winner >= 0 and "VOYAGE COMPLETE" or "TIME RAN OUT"
  elseif G.winner == -2 then buf = G.mode == TEAMS and "TEAM MATCH DRAW" or "TREASURE RACE DRAW"
  elseif G.mode == TEAMS then buf = text(head_slot, "TEAM %d WINS - P%d + P%d", G.winner + 1, G.winner + 1, G.winner + 3)
  else buf = text(head_slot, "CAPTAIN %d WINS", G.winner + 1) end
  local a, b, nxt = "", "", nil
  local count = G.mode == TEAMS and 2 or CAPTAINS
  order[0], order[1], order[2], order[3] = 0, 1, 2, 3
  local name_w = F(inner * F(.7))
  local hhead, body = measure_h(buf, s52, inner), 0.0
  if G.mode == VOYAGE then
    local total = 0
    for i = 0, CAPTAINS - 1 do total = total + G.ships[i].bank end
    a = text(a_slot, "FLEET CARGO SAFELY BANKED: %d", total)
    b = text(b_slot, "PATROL SHIPS DEFEATED: %d", G.patrol_defeats)
    nxt = G.winner >= 0 and "All three objectives completed." or G.voyage_stage == 0 and "Unfinished: supply the fleet." or
          G.voyage_stage == 1 and "Unfinished: break the patrol blockade." or "Unfinished: bring the final haul home."
    body = F(F(F(measure_h(a, s28, inner) + measure_h(b, s26, inner)) + gap) + measure_h(nxt, s26, inner))
  else
    for i = 0, count - 1 do scores[i] = G.ships[i].bank + (G.mode == TEAMS and G.ships[i + 2].bank or 0) end
    for i = 1, count - 1 do
      local j = i
      while j > 0 and scores[order[j]] > scores[order[j - 1]] do
        order[j], order[j - 1] = order[j - 1], order[j]
        j = j - 1
      end
    end
    body = measure_h("BANKED CARGO", s22, inner)
    for row = 0, count - 1 do
      local id = order[row]
      if G.mode == TEAMS then names[row] = text(name_slot[row], "TEAM %d   P%d + P%d", id + 1, id + 1, id + 3)
      else names[row] = text(name_slot[row], "P%d   %s", id + 1, G.ships[id].human and "CAPTAIN" or "BOT CAPTAIN") end
      nums[row] = text(num_slot[row], "%d", scores[id])
      local nw = measure(nums[row], s27, 0.0)
      local room = F(F(inner - nw) - F(2 * m))
      if room < name_w then name_w = room end
      row_h[row] = 0.0
    end
    for row = 0, count - 1 do
      local hn, hv = measure_h(names[row], s26, name_w), measure_h(nums[row], s27, 0.0)
      row_h[row] = F((hn > hv and hn or hv) + F(6 * scale))
      body = F(body + row_h[row])
    end
    if G.mode == TEAMS then body = F(body + F(gap + measure_h(TEAM_NOTE, s26, inner))) end
  end
  local hpress = pflow(PRESS, -1, 0.0, 0.0, s26, WHITE, inner, CENTER, false)
  local gap15 = F(gap * F(1.5))
  local bh = F(F(F(F(F(F(F(gap * 2) + hhead) + gap) + body) + gap15) + hpress) + gap15)
  local by = F(F(H - bh) * C05)
  if by < F(top_limit + gap) then by = F(top_limit + gap) end
  if F(by + bh) > F(H - m) then
    by = F(F(H - m) - bh)
    if by < m then by = m end
  end
  box(bx, by, bw, bh, RESULT_PANEL)
  local y = F(by + F(gap * 2))
  y = F(y + F(line(buf, ix, y, s52, GOLD, inner, CENTER) + gap))
  if G.mode == VOYAGE then
    y = F(y + line(a, ix, y, s28, WHITE, inner, CENTER))
    y = F(y + F(line(b, ix, y, s26, WHITE, inner, CENTER) + gap))
    y = F(y + line(nxt, ix, y, s26, SAND, inner, CENTER))
  else
    y = F(y + line("BANKED CARGO", ix, y, s22, SETTINGS_INK, inner, RIGHT))
    for row = 0, count - 1 do
      local id = order[row]
      local c = PLAYER[id]
      box(ix, F(y + F(3 * scale)), F(4 * scale), F(row_h[row] - F(9 * scale)), c)
      line(names[row], F(ix + F(14 * scale)), y, s26, c, name_w, LEFT)
      line(nums[row], ix, y, s27, WHITE, inner, RIGHT)
      y = F(y + row_h[row])
    end
    if G.mode == TEAMS then y = F(y + F(gap + line(TEAM_NOTE, ix, F(y + gap), s26, WHITE, inner, CENTER))) end
  end
  y = F(y + gap15)
  pline(PRESS, -1, ix, y, s26, WHITE, inner, CENTER)
end

local PAUSE_VEIL, PAUSE_PANEL = { .005, .015, .025, .6 }, { .015, .04, .06, .95 }
local PAUSE_NOTE = "After sinking: 4 seconds of protection. Firing ends it early."
local function draw_pause(W, H, scale)
  local m = F(25 * scale)
  local bw = box_width(F(W * F(.6)), W, m)
  local bx, inner, gap = F(F(W - bw) * C05), F(bw - F(4 * m)), F(14 * scale)
  local ix = F(bx + F(2 * m))
  local s26, s29, s64 = F(26 * scale), F(29 * scale), F(64 * scale)
  local settings = text_settings_line()
  local gap2 = F(gap * 2)
  local h = F(gap2 + measure_h("PAUSED", s64, inner))
  h = F(h + gap)
  h = F(h + pflow("{game_pause} resumes", -1, 0.0, 0.0, s29, WHITE, inner, CENTER, false))
  h = F(h + pflow("{leave_match} returns to the chart room", -1, 0.0, 0.0, s26, WHITE, inner, CENTER, false))
  h = F(h + gap)
  h = F(h + measure_h(PAUSE_NOTE, s26, inner))
  h = F(h + gap)
  h = F(h + pflow(settings, -1, 0.0, 0.0, s26, WHITE, inner, CENTER, false))
  h = F(h + gap2)
  local by = F(F(H - h) * C05)
  if by < m then by = m end
  box(0, 0, W, H, PAUSE_VEIL)
  box(bx, by, bw, h, PAUSE_PANEL)
  local y = F(by + gap2)
  y = F(y + F(line("PAUSED", ix, y, s64, GOLD, inner, CENTER) + gap))
  y = F(y + pline("{game_pause} resumes", -1, ix, y, s29, WHITE, inner, CENTER))
  y = F(y + F(pline("{leave_match} returns to the chart room", -1, ix, y, s26, WHITE, inner, CENTER) + gap))
  y = F(y + F(line(PAUSE_NOTE, ix, y, s26, AQUA, inner, CENTER) + gap))
  pline(settings, -1, ix, y, s26, SETTINGS_INK, inner, CENTER)
end

-- what the labels over the sea are laid out in (one set of tables, reused every frame)
local label_x, label_y, anchor_x, anchor_y = {}, {}, {}, {}
local label_half, label_top, label_down, box_half, box_h = {}, {}, {}, {}, {}
local label_l, label_r, label_t, label_b = {}, {}, {}, {} -- a placed label's box
local label_text, prot_text, label_visible = {}, {}, {}
local note_x, note_y, note_w, note_h, note_on, note_text = {}, {}, {}, {}, {}, {}
local prot_slot, note_slot, warning_slot = slots(SHIPS), slots(SHIPS), slot()
local rects, n_rects = {}, 0 -- every annotation box drawn over the sea, for the overlap count (pirates.label_overlaps)
local function rect_add(x0, y0, x1, y1)
  if n_rects < 64 then
    local o = n_rects * 4
    rects[o + 1], rects[o + 2], rects[o + 3], rects[o + 4] = x0, y0, x1, y1
    n_rects = n_rects + 1
  end
end
local LABEL_P = { [0] = "P1", "P2", "P3", "P4" }
local LABEL_AUTO = { [0] = "P1 AUTO", "P2 AUTO", "P3 AUTO", "P4 AUTO" }
local HARBOR_NAME = { [0] = "P1 HARBOR", "P2 HARBOR", "P3 HARBOR", "P4 HARBOR" }
local HARBOR_ROWS = { 0, -1, 1, -2, 2 }
local col_x, col_l, col_r, col_d, row_y, row_t, row_b, row_d = {}, {}, {}, {}, {}, {}, {}, {}
local LABEL_BACK, PROT_BACK, HARBOR_LABEL_BACK, WARNING_BACK = { .01, .025, .035, .87 }, { .015, .09, .11, .9 }, { .012, .035, .055, .88 }, { .12, .035, .015, .88 }
local F_1E30 = F(1e30)
local pass = { clear = false }

function M.draw()
  cw.r2d_begin(pass)
  flow_epoch()
  local W, H = cw.r2d_canvas_size()
  local scale = F(H / 1080.0)
  local mode = G.mode == VOYAGE and "COOPERATIVE VOYAGE" or G.mode == RACE and "TREASURE RACE" or "TEAM TREASURE RACE"
  local map = G.active_map
  if G.state == TITLE then
    draw_title(W, H, scale, mode)
  else
    -- paused or the results: the box over the field takes the place of the labels and the captain panels
    local overlay = G.paused ~= 0 or G.state == RESULT
    local camera = not overlay and camera_matrices()
    local bar_h = top_bar(W, scale, mode, false)
    local panels_h = overlay and 0.0 or captain_panels(W, H, scale, false)
    local s4, s6, s8, s10, s26 = F(4 * scale), F(6 * scale), F(8 * scale), F(10 * scale), F(26 * scale)
    -- the boxes under the bar (the rockfall warning, the voyage's objective), then the labels below them
    local below = F(bar_h + s8)
    if not overlay and map == 0 and E.warning ~= 0 then
      local buf = text(warning_slot, "VOLCANIC ROCKFALL: CLEAR THE MARKED WATER  %.1fs", F(E.warning / 60.0))
      local bw = box_width(F(W * F(.56)), W, F(25 * scale))
      local bx, inner = F(F(W - bw) * C05), F(bw - F(20 * scale))
      local th = measure_h(buf, s26, inner)
      local bh = F(th + F(12 * scale))
      box(bx, below, bw, bh, WARNING_BACK)
      line(buf, F(bx + s10), F(below + s6), s26, WARN_INK, inner, CENTER)
      below = F(below + F(bh + s6))
    end
    if not overlay and G.mode == VOYAGE and G.state == PLAYING and G.objective_notice_ticks > 0 then
      local fade = clampf(F(G.objective_notice_ticks / 30.0), 0.0, 1.0)
      local bw = box_width(F(W * F(.46)), W, F(25 * scale))
      local bx, inner = F(F(W - bw) * C05), F(bw - F(20 * scale))
      local stage = G.voyage_stage
      local title = stage == 0 and "1 / 3   SUPPLY THE FLEET" or stage == 1 and "2 / 3   BREAK THE BLOCKADE" or "3 / 3   BRING IT HOME"
      local hint = stage == 0 and "Collect floating cargo. {dock} banks it at your harbor." or
                   stage == 1 and "Turn your side toward the patrol. {fire_left} or {fire_right} fires." or
                   "Gather the final cargo and bank it safely at your harbor."
      local t1, t2 = measure_h(title, F(27 * scale), inner), pflow(hint, -1, 0.0, 0.0, s26, WHITE, inner, CENTER, false)
      local bh = F(F(F(F(s8 + t1) + s6) + t2) + s10)
      rect(bx, below, bw, bh, .015, .04, .06, F(F(.9) * fade))
      line(title, F(bx + s10), F(below + s8), F(27 * scale), ink(1, .86, .57, fade), inner, CENTER)
      pline(hint, -1, F(bx + s10), F(F(F(below + s8) + t1) + s6), s26, ink(1, 1, 1, fade), inner, CENTER)
      below = F(below + F(bh + s6))
    end
    local lab_top, lab_bottom = below, F(F(H - panels_h) - s6)
    n_rects = 0
    local lsize, lpad = s26, s4
    local lpad05 = F(lpad * C05)
    -- Lay out complete ship annotations before ports. Keep health, damage
    -- and protection together, and connect displaced labels to their ship.
    -- Each label's box comes from its measured text: half its width, how far it reaches above its line (the
    -- protection timer, a hit notice) and below it (the hull bar).
    for i = 0, SHIPS - 1 do label_visible[i] = false; note_on[i] = false end
    -- A hit's damage number floats up over the hit ship itself (its hull, not its label, which may sit off to one
    -- side), and the labels keep clear of it. Two numbers over ships side by side stack instead of covering.
    if camera then
      for i = 0, SHIPS - 1 do
        local s = G.ships[i]
        if s.active and s.respawn == 0 and s.protection == 0 and G.hit_ticks[i] > 0 then
          local hx, hy = on_canvas(s.x, 1.5, s.z, W, H)
          note_text[i] = text(note_slot[i], "-%d", G.hit_amount[i])
          local nw, nh = measure(note_text[i], lsize, 0.0)
          nw = F(nw + F(16 * scale)); nh = F(nh + lpad)
          local rise = F(F((75 - G.hit_ticks[i]) * F(.25)) * scale)
          local nx = clampf(F(hx - F(nw * C05)), s4, F(F(W - nw) - s4))
          local ny = clampf(F(F(F(hy - nh) - F(12 * scale)) - rise), lab_top, F(lab_bottom - nh))
          for _ = 1, SHIPS do
            local moved = false
            for j = 0, i - 1 do
              if note_on[j] and nx < F(F(note_x[j] + note_w[j]) + s4) and F(F(nx + nw) + s4) > note_x[j] and
                 ny < F(F(note_y[j] + note_h[j]) + s4) and F(F(ny + nh) + s4) > note_y[j] then
                ny = F(F(note_y[j] - nh) - s4); moved = true
              end
            end
            if not moved then break end
          end
          if ny < lab_top then ny = lab_top end
          note_x[i], note_y[i], note_w[i], note_h[i], note_on[i] = nx, ny, nw, nh, true
        end
      end
      local stack = G.labels_stack ~= 0
      for i = 0, SHIPS - 1 do
        local s = G.ships[i]
        if s.active and s.respawn == 0 then
          local ax, ay = on_canvas(s.x, 6.6, s.z, W, H)
          local target = G.mode == VOYAGE and G.voyage_stage == 1 and i == 5
          if i < CAPTAINS then label_text[i] = (G.autopilot & (1 << i) ~= 0) and LABEL_AUTO[i] or LABEL_P[i]
          else label_text[i] = target and "TARGET: PATROL" or i == 4 and "MERCHANT" or "PATROL" end
          local lw, lh = measure(label_text[i], lsize, 0.0)
          local bar_half = F((i < CAPTAINS and 28 or 45) * scale)
          local bhalf, bh = F(F(lw * C05) + s8), F(lh + lpad)
          box_half[i], box_h[i] = bhalf, bh
          local half = F((bhalf > bar_half and bhalf or bar_half) + s4)
          local top = F(bh * C05)
          if s.protection ~= 0 then
            prot_text[i] = text(prot_slot[i], "PROTECTED %.1fs", F(s.protection / 60.0))
            local pw, ph = measure("PROTECTED 9.9s", lsize, 0.0)
            local phalf = F(F(pw * C05) + s8)
            if phalf > half then half = phalf end
            top = F(top + F(F(s4 + ph) + lpad))
          end
          local down = F(F(bh * C05) + s8)
          local preferred_y, best = F(ay - (target and F(34 * scale) or 0.0)), F_1E30
          local lo = F(lab_top + top)
          local hi = F(lab_bottom - down)
          if hi < lo then hi = lo end
          local xlo, xhi = F(half + s4), F(F(W - half) - s4)
          local lx, ly = clampf(ax, xlo, xhi), clampf(preferred_y, lo, hi)
          -- the nine columns and nine rows a label may take: its place, its box with the clearance, its distance
          for k = -4, 4 do
            local x = clampf(F(ax + F((k * 70) * scale)), xlo, xhi)
            local y = clampf(F(preferred_y + F((k * 60) * scale)), lo, hi)
            local dx, dy = F(x - ax), F(y - preferred_y)
            col_x[k], col_r[k], col_l[k], col_d[k] = x, F(F(x + half) + s6), F(F(x - half) - s6), F(dx * dx)
            row_y[k], row_b[k], row_t[k], row_d[k] = y, F(F(y + down) + s6), F(F(y - top) - s6), F(F(dy * dy) * C11)
          end
          for row = -4, 4 do
            local yb, yt, dy2 = row_b[row], row_t[row], row_d[row]
            for column = -4, 4 do
              local score = F(col_d[column] + dy2)
              if score < best then
                local overlap = false
                if stack then
                  overlap = column ~= 0 or row ~= 0 -- sw labels_stack 1: every label at its ship, as if nothing else were there
                else
                  local xr, xl = col_r[column], col_l[column]
                  for j = 0, i - 1 do
                    if label_visible[j] and xr > label_l[j] and xl < label_r[j] and yb > label_t[j] and yt < label_b[j] then overlap = true; break end
                  end
                  if not overlap then
                    for j = 0, SHIPS - 1 do
                      if note_on[j] and xr > note_x[j] and xl < F(note_x[j] + note_w[j]) and yb > note_y[j] and yt < F(note_y[j] + note_h[j]) then overlap = true; break end
                    end
                  end
                end
                if not overlap then lx, ly, best = col_x[column], row_y[row], score end
              end
            end
          end
          label_x[i], label_y[i], anchor_x[i], anchor_y[i] = lx, ly, ax, ay
          label_half[i], label_top[i], label_down[i], label_visible[i] = half, top, down, true
          label_l[i], label_r[i], label_t[i], label_b[i] = F(lx - half), F(lx + half), F(ly - top), F(ly + down)
        end
      end
      local port_x, port_z = st.MAP_PORT_X[map], st.MAP_PORT_Z[map]
      for i = 0, CAPTAINS - 1 do
        if G.ships[i].active then
          local buf = HARBOR_NAME[i]
          local hmw, hmh = measure(buf, lsize, 0.0)
          local hw, hh = F(F(hmw * C05) + s10), F(hmh + lpad)
          local x, y = on_canvas(port_x[i], 0, port_z[i], W, H)
          y = F(y + s26)
          x = clampf(x, F(hw + s4), F(F(W - hw) - s4))
          -- Ship identity and protection timers take priority over port names.
          -- Try nearby rows before hiding a port label in a crowded fight.
          local anchor, placed = y, false
          local xr, xl, step = F(F(x + hw) + s4), F(F(x - hw) - s4), F(hh + s8)
          for row = 1, 5 do
            local candidate = F(anchor + F(HARBOR_ROWS[row] * step))
            if not (candidate < lab_top or F(candidate + hh) > lab_bottom) then
              local cb, ct = F(F(candidate + hh) + s4), F(candidate - s4)
              local overlap = false
              for j = 0, SHIPS - 1 do
                if label_visible[j] and xr > label_l[j] and xl < label_r[j] and cb > label_t[j] and ct < label_b[j] then overlap = true; break end
              end
              if not overlap then
                for j = 0, SHIPS - 1 do
                  if note_on[j] and xr > note_x[j] and xl < F(note_x[j] + note_w[j]) and cb > note_y[j] and ct < F(note_y[j] + note_h[j]) then overlap = true; break end
                end
              end
              if not overlap then y = candidate; placed = true; break end
            end
          end
          if placed then
            local c = PLAYER[i]
            local left = F(x - hw)
            rect_add(left, y, F(x + hw), F(y + hh))
            if y ~= anchor then r2d_line(x, anchor, x, F(y + F(hh * C05)), scale, c[1], c[2], c[3], c[4]) end
            box(left, y, F(hw * 2), hh, HARBOR_LABEL_BACK)
            box(left, y, s4, hh, c)
            line(buf, left, F(y + lpad05), lsize, HARBOR_INK, F(hw * 2), CENTER)
          end
        end
      end
      if map == 0 and E.warning ~= 0 then
        local c = RING_INK
        for k = 0, ROCKFALLS - 1 do
          ring(E.x[k], .15, E.z[k], 3.2, 48, 3, 2, F(2.5 * scale), W, H, c[1], c[2], c[3], c[4])
        end
      end
      -- Where each person's broadsides land, a small ring on the water each side (bright when the guns are loaded):
      -- the splash of a miss lands on it, so a captain learns to lead a moving ship.
      if G.state == PLAYING then
        for i = 0, CAPTAINS - 1 do
          local s = G.ships[i]
          if s.active and s.human and s.respawn == 0 and G.autopilot & (1 << i) == 0 then
            local c = PLAYER[i]
            local alpha = s.cooldown ~= 0 and .28 or .7
            for side = -1, 1, 2 do
              local lx, lz = sim.shot_landing(s, side)
              ring(lx, .1, lz, 1.3, 16, 2, 1, F(2 * scale), W, H, c[1], c[2], c[3], alpha)
            end
          end
        end
      end
      -- Draw every connector first so none can cross over another label.
      for i = 0, SHIPS - 1 do
        if label_visible[i] and F(abs(F(label_x[i] - anchor_x[i])) + abs(F(label_y[i] - anchor_y[i]))) > s4 then
          local c = i < CAPTAINS and PLAYER[i] or i == 4 and MERCHANT_INK or PATROL_INK
          r2d_line(anchor_x[i], anchor_y[i], label_x[i], label_y[i], scale, c[1], c[2], c[3], c[4])
        end
      end
      for i = 0, SHIPS - 1 do
        if label_visible[i] then
          local s = G.ships[i]
          local x, y = label_x[i], label_y[i]
          local objective_target = G.mode == VOYAGE and G.voyage_stage == 1 and i == 5
          local label_color = i < CAPTAINS and PLAYER[i] or i == 4 and MERCHANT_INK or PATROL_INK
          if objective_target then label_color = GOLD end
          local bh, bhalf = box_h[i], box_half[i]
          local bh05 = F(bh * C05)
          local left, top, wide = F(x - bhalf), F(y - bh05), F(bhalf * 2)
          box(left, top, wide, bh, LABEL_BACK)
          line(label_text[i], left, F(top + lpad05), lsize, label_color, wide, CENTER)
          if s.protection ~= 0 then
            local pmw, pmh = measure("PROTECTED 9.9s", lsize, 0.0)
            local pw, ph = F(F(pmw * C05) + s8), F(pmh + lpad)
            local py = F(F(top - s4) - ph)
            box(F(x - pw), py, F(pw * 2), ph, PROT_BACK)
            line(prot_text[i], F(x - pw), F(py + lpad05), lsize, AQUA, F(pw * 2), CENTER)
          end
          local max_hp = (i == 5 and G.mode == VOYAGE) and 75 + 25 * G.humans or 100 + 18 * s.hull
          local bar_width, bar_y = F((i < CAPTAINS and 56 or 90) * scale), F(F(y + bh05) + F(2 * scale))
          local bar_x, bar_h5 = F(x - F(bar_width / 2)), F(5 * scale)
          box(bar_x, bar_y, bar_width, bar_h5, HULL_BACK)
          if G.hit_ticks[i] > 0 and s.protection == 0 then
            local fade = clampf(F(G.hit_ticks[i] / 30.0), 0.0, 1.0)
            local trail = F(s.hp + F(F(G.hit_previous_hp[i] - s.hp) * fade))
            box(bar_x, bar_y, F(bar_width * clampf(F(trail / max_hp), 0.0, 1.0)), bar_h5, TRAIL_INK)
          end
          box(bar_x, bar_y, F(bar_width * clampf(F(s.hp / max_hp), 0.0, 1.0)), bar_h5, label_color)
        end
      end
      for i = 0, SHIPS - 1 do
        if label_visible[i] then rect_add(label_l[i], label_t[i], label_r[i], label_b[i]) end
      end
      -- the hit: a ring spreading on the water round the ship for half a second, and the number over it
      for i = 0, SHIPS - 1 do
        if note_on[i] then
          local s = G.ships[i]
          local fade = clampf(F(G.hit_ticks[i] / 30.0), 0.0, 1.0)
          if G.hit_ticks[i] > 45 then
            local age = F((75 - G.hit_ticks[i]) / 30.0)
            ring(s.x, .2, s.z, F(F(2.6) + F(age * F(2.2))), 24, 0, 0, F(2 * scale), W, H, 1, .85, .62, F(F(.75) * F(1 - age)))
          end
          rect(note_x[i], note_y[i], note_w[i], note_h[i], .07, .025, .015, F(F(.85) * fade))
          line(note_text[i], note_x[i], F(note_y[i] + lpad05), lsize, ink(1, .8, .6, fade), note_w[i], CENTER)
          rect_add(note_x[i], note_y[i], F(note_x[i] + note_w[i]), F(note_y[i] + note_h[i]))
        end
      end
    end
    do
      local overlaps = 0
      for a = 0, n_rects - 1 do
        local oa = a * 4
        local ax0, ay0, ax1, ay1 = rects[oa + 1], rects[oa + 2], F(rects[oa + 3] - .5), F(rects[oa + 4] - .5)
        for b = a + 1, n_rects - 1 do
          local ob = b * 4
          if ax0 < F(rects[ob + 3] - .5) and rects[ob + 1] < ax1 and ay0 < F(rects[ob + 4] - .5) and rects[ob + 2] < ay1 then overlaps = overlaps + 1 end
        end
      end
      G.label_overlaps = overlaps
      if overlaps > G.label_overlaps_max then G.label_overlaps_max = overlaps end
    end
    top_bar(W, scale, mode, true)
    if not overlay then captain_panels(W, H, scale, true) end
    if G.state == RESULT then draw_result(W, H, scale, bar_h) end
  end
  if G.paused ~= 0 then draw_pause(W, H, scale) end
  cw.r2d_end()
  local r = cw.render3d_renderer(cw.scene_app_tree())
  if r then cw.t3_renderer_reset_bindings(r) end
end

return M
