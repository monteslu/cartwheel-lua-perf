-- Tramontane in Lua: the board game of cartwheel-boardgames, a source port of its C (examples/tramontane-c, the
-- game's main.c) on the Lua player. Two fleets on a chart table, five wind cards between them; sink the other lead
-- boat or sail yours into the other harbour.
--
-- The shell (cw.shell_*) runs the title, join, settings and pause screens; seats are people on pads, people passing
-- one pad (hot seats) or CPUs at Easy, Normal or Hard. match.lua holds the rules state and reads every seat through
-- actions; this file draws the table, the chart, the ships and the wind cards with their motion, the highlights,
-- the HUD and the how-to-play card (in play, and as a page on the title beside the credits).
--
-- The files: rules.lua (the rules, pure), match.lua (turns, picks, CPU seats), art.lua (ship, chart and marker
-- geometry), sound.lua (every sound, made in code), tips.lua (tooltips), boardkit/ (the board-game kit the C game is
-- built on, in Lua: the match sequencer, CPU seats on the engine's search, cards, tooltips, the rules card, the
-- lobby, readable text).
--
-- Test switches (cw.test_env), as in C:
--   TRAMONTANE_SEATS=a:b   skip the menus (read in the shell's menu tick): p a person on the next pad, h a hot
--                          seat, c0..c2 a CPU at that level (the self-playing cart starts c2:c1 by itself)
--   TRAMONTANE_SEED=n      the match seed (default 2026)
--   TRAMONTANE_NEWCOMER=1  a test player on Crimson's pad who uses only what the screen shows (=lost: the control)
--   TRAMONTANE_TEST_NO_SHIPS=1  the ships hidden
--   TRAMONTANE_HELP=0      the how-to-play card stays shut at the start
-- Debug state: game.* fields (turn, ply, result, phase, picks, wins, cpu_moves, stray, state_hash, ...). state_hash is
-- the C game's number tick for tick: the same rules, the same search, the same presses.
local cw = cw
local art = require "art"
local R = require "rules"
local match = require "match"
local sound = require "sound"
local tips = require "tips"
local bk = require "boardkit.bk_game"
local r2d = require "boardkit.bk_audit"
local bk_card = require "boardkit.bk_card"
local bk_contrast = require "boardkit.bk_contrast"
local bk_rules = require "boardkit.bk_rules"
local bk_shell = require "boardkit.bk_shell"
require "grounding" -- the `grounding` debug command (does anything float?), as the starter game has it
local AUTO = pcall(require, "auto") -- tramontane_auto packs auto.lua: two CPU seats, rematches by itself
local min, max, abs, sin, exp, sqrt, floor = math.min, math.max, math.abs, math.sin, math.exp, math.sqrt, math.floor

local SHIPS = 10            -- 0 Crimson's lead boat, 1..4 its boats, 5 Cobalt's lead boat, 6..9 its boats
local TABLE_Y = -0.05       -- the table top (the chart stands on it, its sea at y 0)
local CARD_Y = TABLE_Y + 0.016 -- a card lying on the table
local SHIP_Y = 0.0          -- a ship standing on the chart
local MAX_DOTS = 24
local CARDS, CELLS, MAX_PICKS = R.CARDS, R.CELLS, match.MAX_PICKS
local PH_WIND, PH_SHIP, PH_TARGET, PH_OVER = match.PH_WIND, match.PH_SHIP, match.PH_TARGET, match.PH_OVER
local A_LEFT, A_RIGHT, A_CONFIRM, A_BACK, A_NEXT, A_POINT = match.A_LEFT, match.A_RIGHT, match.A_CONFIRM, match.A_BACK, match.A_NEXT, match.A_POINT
local MT_SAIL, MT_SINK, MT_COUNT = match.MT_SAIL, match.MT_SINK, match.MT_COUNT
local CARD_W, CARD_H = match.CARD_W, match.CARD_H
local MOVE_NONE, MOVE_SAIL, MOVE_PASS = bk.MOVE_NONE, R.MOVE_SAIL, R.MOVE_PASS
local SIDE_NAME = { "Crimson", "Cobalt" }

-- everything a reload must keep: the match, the nodes, the view's own bookkeeping
local G = persist.tm
if not G then
  G = {
    m = match.new(), act = {}, tree = nil, world = nil, cam = nil,
    ship = {}, ghost = { {}, {} }, card = {}, card_frame = {}, ring = {}, sink_ring = {}, cursor_ring = nil, dot = {}, last_ring = nil,
    node_at = {},    -- the ship standing on each square (-1 none): the view's own bookkeeping
    ship_cell = {},  -- each ship's square, -1 sunk
    sunk_slot = {},  -- where a sunk ship lies (its order among the sunk of its fleet)
    shown = {}, tip = {}, -- where each ship is drawn; 0 upright .. 1 on its side
    an = { on = false }, sink = { on = false },
    card_shown = {}, card_face = {}, can = {},
    fresh = false, started_by_env = false,
    ticks = 0, picks = 0, state_hash = 0,
    start_seats = 0, start_cpu = { -1, -1 },
    replaying = 0, replay_done = 0, replay_match = 0, replay_hash_match = 0, pointer_picks = 0,
    want_state = 0, want_input = 0, recording = nil,
    pick_px = {}, pick_code = {}, -- WIND 100 + wind; SHIP the square; TARGET 1000 + the move's kind (MT_*)
    person_kinds = { 0, 0, 0, 0 },
    time = 0.0, help_page = 0, last_label = "", banner_t = 0.0,
    begun = 0, -- games set out (the sounds start over on a new one)
    heard = { have = false, begun = 0, ply = 0, phase = 0, cursor = 0, to_move = 0 }, -- what the sounds last heard
    last_time = 0.0,
    -- the newcomer: a test player who knows only what the screen shows
    nb = { mode = 0, wait = 0, tried_card = 0, tried_ship = 0, moves = 0, kinds = 0 },
    -- what tips.lua reads each frame
    view = { camera = nil, vx = 0, vy = 0, vw = 0, vh = 0, have = false, age = 1000, cx = 0, cy = 0, panel = { { 0, 0, 0, 0 }, { 0, 0, 0, 0 } }, unit = 0,
             seat_label = { "Crimson", "Cobalt" } },
    ev = { moved = false, move = 0, before = R.new_state(), game_over = false, started = false },
    cells = nil,
  }
  for i = 1, CELLS do G.node_at[i] = -1 end
  for i = 1, SHIPS do G.ship_cell[i], G.sunk_slot[i], G.tip[i], G.shown[i] = -1, 0, 0, { 0, 0, 0 } end
  for c = 1, CARDS do G.card_shown[c], G.card_face[c], G.can[c] = { 0, 0, 0 }, 0, { on = false, fx = 0, fz = 0, tx = 0, ty = 0, tz = 0, t = 0, dur = 0, face_from = 0, face_to = 0 } end
  for i = 1, 64 do G.pick_px[i] = -1 end
  for i = 1, 32 do G.pick_code[i] = -1 end
  persist.tm = G
end
G.view.pick_px, G.view.card_shown, G.view.card_face, G.view.shown, G.view.ship_cell = G.pick_px, G.card_shown, G.card_face, G.shown, G.ship_cell
local NB = G.nb

-- scene building

local function proc_node(name, geo, mat, shadows)
  local n = cw.node_new("MeshInstance3D", name)
  cw.node_add_child(G.world, n)
  local mesh = cw.t3_mesh_new(geo, mat)
  cw.t3_object_set(mesh, "cast_shadow", shadows)
  cw.t3_object_set(mesh, "receive_shadow", true)
  if not cw.mesh3d_set_procedural(n, mesh) then error("tramontane: could not attach the mesh of " .. name) end
  cw.t3_release(mesh)
  return n
end

local function box_node(name, x, y, z, sx, sy, sz, r, g, b, rough, metal)
  local n = cw.node_new("MeshInstance3D", name)
  cw.node_add_child(G.world, n)
  n.primitive = "BOX"
  n.size = { sx, sy, sz }
  n.color = { r = r, g = g, b = b, a = 1 }
  n.roughness = rough
  n.metalness = metal
  n.receive_shadow = true
  cw.node3d_set_position(n, x, y, z)
  return n
end

local function set_visible(n, on) n.visible = on end

local function flat_mat(r, g, b, opacity)
  local m = cw.t3_mesh_basic_material_new(0xffffff)
  cw.set(m, "t3_material", "color", { r, g, b })
  if opacity < 1 then
    cw.set(m, "t3_material", "transparent", true)
    cw.set(m, "t3_material", "opacity", opacity)
    cw.set(m, "t3_material", "depth_write", false)
  end
  return m
end

-- the wind cards: faces painted once (boardkit/bk_card.lua)

local function face_of(card, view) return card * 2 + view end

local name_style = { size = 0, color = { 0x2a / 255, 0x20 / 255, 0x18 / 255, 1 }, fixed_size = true, own_backdrop = true }
local tri = { 0, 0, 0, 0, 0, 0 }
local INK = 0x3b / 255
local function paint(face, w, h)
  if face >= bk_card.FACE_BACK then
    r2d.rect(0, 0, w, h, 0x1c / 255, 0x3a / 255, 0x44 / 255, 1)
    return
  end
  local card, view = face // 2, face % 2
  local wd = R.wind_def(card)
  -- matte parchment, an ink border
  r2d.rect(0, 0, w, h, 0xee / 255, 0xe4 / 255, 0xcc / 255, 1)
  r2d.rect_lines(w * 0.04, w * 0.04, w * 0.92, h - w * 0.08, w * 0.016, INK, 0x2f / 255, 0x22 / 255, 1)
  -- the name, big dark ink
  local st, font = name_style, cw.ui_font_sans()
  st.size = h * 0.105
  st.color[1], st.color[2], st.color[3], st.color[4] = 0x2a / 255, 0x20 / 255, 0x18 / 255, 1
  local mw = cw.font_measure(font, wd.name, st)
  if mw > w * 0.84 then
    st.size = st.size * w * 0.84 / mw
    mw = cw.font_measure(font, wd.name, st)
  end
  r2d.text(font, wd.name, (w - mw) * 0.5, h * 0.07, st)
  -- the grid: the ship in the middle, the squares this wind reaches filled, drawn as the holder sails them
  local gw = w * 0.84
  local cell, gx, gy = gw / 5, (w - gw) * 0.5, h * 0.27
  r2d.rect(gx - 4, gy - 4, gw + 8, gw + 8, INK, 0x2f / 255, 0x22 / 255, 1)
  for y = 0, 4 do
    for x = 0, 4 do
      local dx, dy = x - 2, 2 - y -- screen up is +dy for Crimson
      if view ~= 0 then dx, dy = -dx, -dy end
      local lit = false
      for k = 1, wd.n do lit = lit or (wd.d[k][1] == dx and wd.d[k][2] == dy) end
      local rx, ry, rw, rh = gx + x * cell + 2, gy + y * cell + 2, cell - 4, cell - 4
      if lit then r2d.rect(rx, ry, rw, rh, 0x1f / 255, 0x6f / 255, 0x7a / 255, 1)
      elseif (x + y) & 1 ~= 0 then r2d.rect(rx, ry, rw, rh, 0xe2 / 255, 0xd6 / 255, 0xb8 / 255, 1)
      else r2d.rect(rx, ry, rw, rh, 0xea / 255, 0xdf / 255, 0xc4 / 255, 1) end
      if lit then r2d.circle(rx + rw * 0.5, ry + rh * 0.5, rw * 0.16, 20, 0xf4 / 255, 0xee / 255, 0xdc / 255, 1) end
      if x == 2 and y == 2 then -- the ship: a bow pointing the way its fleet sails
        local cx, cy, s, dir = rx + rw * 0.5, ry + rh * 0.5, rw * 0.36, view ~= 0 and 1.0 or -1.0
        tri[1], tri[2], tri[3], tri[4], tri[5], tri[6] = cx, cy + dir * s * 1.1, cx + s * 0.75, cy - dir * s * 0.8, cx - s * 0.75, cy - dir * s * 0.8
        r2d.polygon(tri, 0x2a / 255, 0x20 / 255, 0x18 / 255, 1)
      end
    end
  end
  -- the pennant: the fleet colour that sails first when this wind waits first
  local fr, fg, fb = art.fleet_color(wd.pennant)
  local py = gy + gw + (h - gy - gw) * 0.5
  r2d.rect(w * 0.5 - h * 0.058, py - h * 0.05, h * 0.008, h * 0.1, INK, 0x2f / 255, 0x22 / 255, 1)
  tri[1], tri[2], tri[3], tri[4], tri[5], tri[6] = w * 0.5 - h * 0.05, py - h * 0.035, w * 0.5 + h * 0.06, py, w * 0.5 - h * 0.05, py + h * 0.035
  r2d.polygon(tri, fr, fg, fb, 1)
end
G.paint = paint -- through G: a reload replaces it

-- where things rest

local function ship_side(ship) return ship < 5 and 0 or 1 end

-- a ship sunk lies listing on the table beside the chart, on its captor's side, a size smaller: x, y, z
local function sunk_pos(ship)
  local side, k = ship_side(ship), G.sunk_slot[ship + 1]
  return -1.6 + 0.8 * k, TABLE_Y + 0.11, side == 1 and 3.3 or -3.3
end

local function rest_pos(ship)
  if G.ship_cell[ship + 1] < 0 then return sunk_pos(ship) end
  local x, z = match.cell_world(G.ship_cell[ship + 1])
  return x, SHIP_Y, z
end

-- the view's ships from a state (a new game, a setup, a replay): flagships and cutters by square order
local function ships_from_state(s)
  local next_cutter, flag = { 1, 6 }, { 0, 5 } -- the next cutter and the flagship of each fleet
  for i = 1, CELLS do G.node_at[i] = -1 end
  for i = 1, SHIPS do G.ship_cell[i], G.sunk_slot[i], G.tip[i] = -1, 0, 0 end
  for i = 0, CELLS - 1 do
    local c = s.cell[i + 1]
    local o = R.owner(c)
    if o >= 0 then
      local ship
      if R.is_flag(c) then
        ship = flag[o + 1]
      else
        ship = next_cutter[o + 1]
        next_cutter[o + 1] = ship + 1
      end
      if ship >= (o ~= 0 and 10 or 5) then error("tramontane: more than four cutters of a fleet") end
      G.ship_cell[ship + 1] = i
      G.node_at[i + 1] = ship
    end
  end
  -- ships not on the chart lie sunk
  local k = { 0, 0 }
  for i = 0, SHIPS - 1 do
    if G.ship_cell[i + 1] < 0 then
      local sd = ship_side(i) + 1
      G.sunk_slot[i + 1] = k[sd]
      k[sd] = k[sd] + 1
      G.tip[i + 1] = 1
    end
  end
  for i = 0, SHIPS - 1 do
    local p = G.shown[i + 1]
    p[1], p[2], p[3] = rest_pos(i)
  end
  G.an.on, G.sink.on = false, false
end

local function cards_snap(s)
  for c = 0, CARDS - 1 do
    local x, z, v = match.card_world(s, c)
    local p = G.card_shown[c + 1]
    p[1], p[2], p[3] = x, CARD_Y, z
    G.card_face[c + 1] = face_of(c, v)
    G.can[c + 1].on = false
    bk_card.set_front(G.card[c + 1], G.card_face[c + 1])
  end
end

-- motion

local function smooth_tip(u) return u * u * (3 - 2 * u) end
local function ease_out(t) return 1 - (1 - t) * (1 - t) * (1 - t) end
local function ease_in_out(t) return t < 0.5 and 4 * t * t * t or 1 - (-2 * t + 2) ^ 3 / 2 end

local function set_anim(a, ship, fx, fy, fz, tx, ty, tz, t, dur, arc, seat, sinking)
  a.on, a.ship, a.fx, a.fy, a.fz, a.tx, a.ty, a.tz, a.t, a.dur, a.arc, a.seat, a.sinking = true, ship, fx, fy, fz, tx, ty, tz, t, dur, arc, seat, sinking
end

local function start_moves(ev)
  local b, mv = ev.before, ev.move
  local side = b.to_move
  if mv & 0xff == MOVE_SAIL then
    local from, to = R.move_from(mv), R.move_to(mv)
    local ship, victim = G.node_at[from + 1], G.node_at[to + 1]
    if ship < 0 then error("tramontane: the view has no ship on the square a move left") end
    if victim >= 0 then
      local k = 0
      for i = 0, SHIPS - 1 do
        if ship_side(i) == ship_side(victim) and G.ship_cell[i + 1] < 0 then k = k + 1 end
      end
      G.ship_cell[victim + 1] = -1
      G.sunk_slot[victim + 1] = k
      local p = G.shown[victim + 1]
      local tx, ty, tz = sunk_pos(victim)
      set_anim(G.sink, victim, p[1], p[2], p[3], tx, ty, tz, -0.32, 0.9, 0.5, G.m.cpu[(side ~ 1) + 1] < 0 and (side ~ 1) or -1, true)
    end
    G.node_at[to + 1] = ship
    G.node_at[from + 1] = -1
    G.ship_cell[ship + 1] = to
    local p = G.shown[ship + 1]
    local rx, ry, rz = rest_pos(ship)
    local dist = sqrt((p[1] - rx) * (p[1] - rx) + (p[3] - rz) * (p[3] - rz))
    sound.play(sound.SAIL, G.m.cpu[side + 1] < 0 and 0.9 or 0.7, 1)
    set_anim(G.an, ship, p[1], p[2], p[3], rx, ry, rz, 0, 0.42 + 0.16 * dist, 0.10 + 0.06 * dist, G.m.cpu[side + 1] < 0 and side or -1, false)
  end
  -- the cards: every card whose place or face changed flies there
  local s = G.m.st
  local cards_fly = false
  for c = 0, CARDS - 1 do
    local x, z, v = match.card_world(s, c)
    local face = face_of(c, v)
    local p = G.card_shown[c + 1]
    if abs(x - p[1]) + abs(z - p[3]) > 0.01 or face ~= G.card_face[c + 1] then
      local a = G.can[c + 1]
      a.on, a.fx, a.fz, a.tx, a.ty, a.tz, a.t, a.dur, a.face_from, a.face_to = true, p[1], p[3], x, CARD_Y, z, 0, 0.75, G.card_face[c + 1], face
      cards_fly = true
    end
  end
  if cards_fly then sound.later(sound.CARD, 0.85, 1, 0.12) end -- the winds change hands
end

local function step_anim(a, dt)
  if not a.on then return end
  local was = a.t
  a.t = a.t + dt
  if a.t < 0 then return end -- a sinking waits for the attacker to arrive
  if a.sinking and was < 0 then sound.play(sound.CAPTURE, 0.8, 1) end -- the attacker arrives: the ship is taken
  local u = min(a.t / a.dur, 1)
  local e = a.sinking and ease_in_out(u) or ease_out(u)
  local p = G.shown[a.ship + 1]
  p[1], p[2], p[3] = a.fx + (a.tx - a.fx) * e, a.fy + (a.ty - a.fy) * e + a.arc * 4 * u * (1 - u), a.fz + (a.tz - a.fz) * e
  if a.sinking then G.tip[a.ship + 1] = smooth_tip(u) end
  if u >= 1 then
    a.on = false
    p[1], p[2], p[3] = a.tx, a.ty, a.tz
    if not a.sinking then sound.play(sound.LAND, 0.7, 1) end
    if a.seat >= 0 then cw.input_rumble(a.seat, a.sinking and 0.6 or 0.4, a.sinking and 0.25 or 0.12, a.sinking and 180 or 100) end
  end
end

local function update_motion(dt)
  local an, sink = G.an, G.sink
  for i = 0, SHIPS - 1 do
    if not ((an.on and an.ship == i) or (sink.on and sink.ship == i)) then
      local rx, ry, rz = rest_pos(i)
      local k = 1 - exp(-dt * 9)
      local p = G.shown[i + 1]
      p[1], p[2], p[3] = p[1] + (rx - p[1]) * k, p[2] + (ry - p[2]) * k, p[3] + (rz - p[3]) * k
      local tip = G.ship_cell[i + 1] < 0 and 1.0 or 0.0
      G.tip[i + 1] = G.tip[i + 1] + (tip - G.tip[i + 1]) * k
    end
  end
  step_anim(an, dt)
  step_anim(sink, dt)
  for c = 1, CARDS do
    local a = G.can[c]
    if a.on then
      a.t = a.t + dt
      local u = min(a.t / a.dur, 1)
      local e = ease_in_out(u)
      local p = G.card_shown[c]
      p[1], p[2], p[3] = a.fx + (a.tx - a.fx) * e, CARD_Y + 0.9 * 4 * u * (1 - u), a.fz + (a.tz - a.fz) * e
      local face = u < 0.5 and a.face_from or a.face_to
      if face ~= G.card_face[c] then
        G.card_face[c] = face
        bk_card.set_front(G.card[c], face)
      end
      if u >= 1 then
        a.on = false
        p[1], p[2], p[3] = a.tx, a.ty, a.tz
      end
    end
  end
end

-- seats and the shell

local function match_seed()
  local s = cw.test_env("TRAMONTANE_SEED")
  return s and s ~= "" and (math.tointeger(tonumber(s)) or 0) or 2026
end

local function after_reset()
  G.begun = G.begun + 1
  ships_from_state(G.m.st)
  cards_snap(G.m.st)
  G.last_label = ""
  cw.shell_set_turn(G.m.st.to_move)
end

local publish

local function begin_match(players)
  local cpu = { -1, -1 }
  for side = 0, 1 do
    if side < players then
      local is_cpu, lv = cw.shell_seat_cpu(side)
      if is_cpu then cpu[side + 1] = lv end
    end
  end
  if players < 2 then cpu[2] = cw.SHELL_CPU_NORMAL end -- alone at the table: a CPU takes Cobalt
  match.start(G.m, players < 2 and 1 or 2, cpu, match_seed(), AUTO)
  after_reset()
  G.fresh = true
  G.help_page = 0
  G.start_seats = players < 2 and 1 or 2
  G.start_cpu[1], G.start_cpu[2] = cpu[1], cpu[2]
  G.replaying, G.replay_done = 0, 0
  cw.input_record_begin()
end
G.start = begin_match

local function cmd_replay()
  if cw.shell_screen_now() ~= cw.SHELL_PLAY or not cw.input_recording_active() then
    return nil, "replay needs a match in play (it replays the match from its start)"
  end
  G.want_state = match.hash(G.m)
  cw.input_record_end()
  G.want_input = cw.input_record_hash()
  local d, len = cw.input_recording()
  G.recording = len > 0 and cw.bytes(d, len) or "" -- kept: the engine reads it while it replays
  match.start(G.m, G.start_seats, G.start_cpu, match_seed(), AUTO)
  after_reset()
  if not cw.input_replay_begin(G.recording) then return nil, "the recording did not load" end
  G.replaying = 1
  G.replay_done, G.replay_match, G.replay_hash_match = 0, 0, 0
  publish()
  return string.format('{"bytes":%d,"state":%d,"input":%d}', len, G.want_state, G.want_input)
end

local function cmd_setup(name)
  if cw.shell_screen_now() ~= cw.SHELL_PLAY then return nil, "setup needs a match in play" end
  if not name or not match.setup(G.m, name) then return nil, "setup moves|pass" end
  after_reset()
  publish()
  return string.format('{"setup":"%s"}', name)
end

-- the pointer

local function pick_y()
  if G.m.phase == PH_WIND then return CARD_Y end
  if G.m.phase == PH_SHIP then return 0.26 end
  return 0.0
end

-- the table's camera and the rectangle it fills (canvas px), asked of the engine when the canvas changes size and
-- now and then (the engine's answer is a new table every time: not asked every frame)
local function view3d()
  local v = G.view
  local cx, cy = cw.r2d_canvas_size()
  v.age = v.age + 1
  if v.age >= 30 or cx ~= v.cx or cy ~= v.cy then
    v.age, v.cx, v.cy = 0, cx, cy
    local n, views = cw.canvas_views3d(G.tree, 1)
    v.have = n >= 1
    if v.have then
      local r = views[1].rect
      v.camera, v.vx, v.vy, v.vw, v.vh = views[1].camera, r.x, r.y, r.w, r.h
    end
  end
  return v.have
end

local ptr_picks = {}
local function pointer_pick()
  local _, _, pressed, _, _, _, wx, wy = cw.input_pointer()
  if not pressed then return -1 end
  if G.m.help ~= 0 then return 0 end
  local ax, ay = cw.r2d_window_to_canvas(wx, wy)
  G.view.age = 1000 -- this tick's own answer
  if not view3d() then return -1 end
  local v = G.view
  local ox, oy, oz, dx, dy, dz = cw.camera3d_screen_ray(v.camera, v.vx, v.vy, v.vw, v.vh, ax, ay)
  local p = ptr_picks
  local n, best, bd = match.picks(G.m, p), -1, 1e9
  local y = pick_y()
  for i = 1, n do
    if abs(dy) >= 1e-4 then
      local t = (y - oy) / dy
      local x, z = ox + dx * t, oz + dz * t
      local ddx, ddz = abs(x - p[i].x), abs(z - p[i].z)
      if not (ddx > p[i].hw or ddz > p[i].hd) then
        local d = ddx + ddz
        if d < bd then bd, best = d, i - 1 end
      end
    end
  end
  return best
end

-- the newcomer: a test player who knows only what the screen shows

-- TRAMONTANE_NEWCOMER=1: on Crimson's pad. It closes the card, then each turn steps through the lit winds, the lit
-- ships and their lit squares, preferring a kind of move it has not made yet (a sail onto open water, a sinking,
-- whose squares glow red): when a ship shows nothing new it puts the ship back and tries the next, then the next
-- wind; after trying everything it plays the first lit square. =lost only walks the cursor (the control). Its presses
-- go in as seat 0's actions, recorded like a pad's.
local nb_picks = {}
local nb_value = { action = 0, strength = 1 }
local nb_one, nb_none = { nb_value }, {}
local function newcomer_tick()
  if NB.mode == 0 then
    local e = cw.test_env("TRAMONTANE_NEWCOMER")
    if not e or e == "" then return end
    NB.mode = e == "lost" and 2 or 1
  end
  if cw.shell_screen_now() ~= cw.SHELL_PLAY or G.fresh or G.m.cpu[1] >= 0 then return end
  local press = nil
  local kinds, m = G.person_kinds, G.m
  local want_more = kinds[MT_SAIL + 1] == 0 or kinds[MT_SINK + 1] == 0
  if NB.wait > 0 then
    NB.wait = NB.wait - 1
  elseif m.help ~= 0 then
    press = A_CONFIRM
    NB.wait = 10
  elseif m.st.to_move == 0 and (m.phase == PH_WIND or m.phase == PH_SHIP or m.phase == PH_TARGET) then
    local p = nb_picks
    local n, goal = match.picks(m, p), 0
    if NB.mode == 2 then
      press = A_NEXT
    elseif m.phase == PH_WIND then
      if NB.tried_card >= n then want_more = false end -- tried every wind: just play
      goal = want_more and NB.tried_card or 0
      press = m.cursor == goal and A_CONFIRM or A_NEXT
    elseif m.phase == PH_SHIP then
      if want_more and NB.tried_ship >= n then -- nothing new with this wind: back, the next wind
        press = A_BACK
        NB.tried_card = NB.tried_card + 1
        NB.tried_ship = 0
      else
        goal = want_more and NB.tried_ship or 0
        press = m.cursor == goal and A_CONFIRM or A_NEXT
      end
    else
      local first_new = -1
      for i = 1, n do
        if first_new < 0 and kinds[match.move_type(m.st, p[i].move) + 1] == 0 then first_new = i - 1 end
      end
      if first_new < 0 and want_more and NB.tried_card < 2 then -- nothing new from this ship: back, the next ship
        press = A_BACK
        NB.tried_ship = NB.tried_ship + 1
      else
        goal = first_new >= 0 and first_new or 0
        press = m.cursor == goal and A_CONFIRM or A_NEXT
        if m.cursor == goal then NB.moves, NB.tried_card, NB.tried_ship = NB.moves + 1, 0, 0 end
      end
    end
    NB.wait = 8
  end
  if press then
    nb_value.action = G.act[press]
    cw.input_set_actions(0, nb_one)
  else
    cw.input_set_actions(0, nb_none)
  end
  NB.kinds = (kinds[MT_SAIL + 1] > 0 and 1 or 0) + (kinds[MT_SINK + 1] > 0 and 1 or 0)
end

-- the tick

local function say_move(s, m)
  local side, kind = s.to_move, m & 0xff
  local wind = R.wind_def(R.move_card(m)).name
  local me, them = SIDE_NAME[side + 1], SIDE_NAME[2 - side]
  if kind == MOVE_PASS then return string.format("%s could not sail and gave up %s", me, wind) end
  local from, to = R.move_from(m), R.move_to(m)
  local lead = R.is_flag(s.cell[from + 1])
  local what = lead and "lead boat" or "boat"
  local victim = s.cell[to + 1]
  if victim ~= 0 then return string.format("%s's %s sailed on %s and sank %s's %s", me, what, wind, them, R.is_flag(victim) and "lead boat" or "boat") end
  if lead and to == R.harbour(side ~ 1) then return string.format("%s's lead boat sailed on %s into %s's harbour", me, wind, them) end
  return string.format("%s's %s sailed on %s", me, what, wind)
end

-- the debug fields the checks read. In C they are the game's own memory, read whenever a check looks; here they are
-- written once a frame, at the end of render (which runs on every screen, the menus too), and after a debug command.
function publish()
  local c, m = G.cells, G.m
  local st, set = m.st, cw.debug_set
  set(c.turn, st.to_move)
  set(c.ply, st.ply)
  set(c.result, st.result)
  set(c.end_reason, R.end_reason(st))
  set(c.phase, m.phase)
  set(c.cursor, m.cursor)
  set(c.card, m.card)
  set(c.hands, st.hand)
  set(c.hands, st.side, 4)
  set(c.wins, m.wins)
  set(c.games, m.games)
  set(c.cpu_moves, m.cpu_moves)
  set(c.human_moves, m.human_moves)
  set(c.stray, m.stray)
  set(c.ticks, G.ticks)
  set(c.state_hash, G.state_hash)
  set(c.help, m.help)
  set(c.help_page, G.help_page)
  set(c.replaying, G.replaying)
  set(c.replay_done, G.replay_done)
  set(c.replay_match, G.replay_match)
  set(c.replay_hash_match, G.replay_hash_match)
  set(c.pointer_picks, G.pointer_picks)
  set(c.newcomer_moves, NB.moves)
  set(c.newcomer_kinds, NB.kinds)
  set(c.person_kinds, G.person_kinds)
end

function fixed_update(dt)
  newcomer_tick()
  local play = cw.shell_update()
  G.time = G.time + dt
  local m = G.m
  if G.replaying ~= 0 and not cw.input_replay_active() then
    G.replay_match = match.hash(m) == G.want_state and 1 or 0
    G.replay_hash_match = cw.input_replay_hash() == G.want_input and 1 or 0
    G.replaying = 0
    G.replay_done = 1
    cw.info(string.format("tramontane replay: state %s, input hash %s", G.replay_match ~= 0 and "same" or "DIFFERENT", G.replay_hash_match ~= 0 and "same" or "DIFFERENT"))
  end
  if play and not G.fresh then
    local side = m.st.to_move
    if m.cpu[side + 1] < 0 and (m.phase == PH_WIND or m.phase == PH_SHIP or m.phase == PH_TARGET or m.help ~= 0) then
      local pick = pointer_pick()
      if pick >= 0 and cw.input_set_action(side, G.act[A_POINT], match.point_strength(pick)) then G.pointer_picks = G.pointer_picks + 1 end
    end
    local ev = G.ev
    local help_before = m.help
    match.tick(m, G.act, ev)
    if m.help ~= 0 and help_before ~= 0 then
      for s = 0, 1 do
        if cw.action_just_pressed(s, G.act[A_RIGHT]) then G.help_page = 1 end
        if cw.action_just_pressed(s, G.act[A_LEFT]) then G.help_page = 0 end
      end
    end
    if ev.moved then
      if m.cpu[ev.before.to_move + 1] < 0 then
        local k = match.move_type(ev.before, ev.move) + 1
        G.person_kinds[k] = G.person_kinds[k] + 1
      end
      G.last_label = say_move(ev.before, ev.move)
      start_moves(ev)
    end
    if ev.game_over then G.banner_t = 0 end
    if ev.started then after_reset() end
    cw.shell_set_turn(m.phase == PH_OVER and -1 or m.st.to_move)
  end
  if G.fresh then G.fresh = false end
  G.ticks = G.ticks + 1
  G.state_hash = match.hash(m)
end

-- the sounds: what changed since the last frame (sound.lua makes them)
local function listen(dt)
  sound.update(dt)
  local m, h = G.m, G.heard
  local side = m.st.to_move
  local person = side >= 0 and side < 2 and m.cpu[side + 1] < 0
  local v = person and 0.9 or 0.55
  if h.have and h.begun == G.begun then
    local over, was_over = m.phase == PH_OVER, h.phase == PH_OVER
    if m.st.ply ~= h.ply then sound.play(sound.CONFIRM, v, 1)
    elseif not over and not was_over and m.phase > h.phase then sound.play(sound.PICK, v, 1 + 0.06 * (m.phase - PH_SHIP))
    elseif not over and not was_over and m.phase < h.phase then sound.play(sound.BACK, v, 1)
    elseif not over and m.cursor ~= h.cursor and m.cursor >= 0 and h.cursor >= 0 then sound.play(sound.MOVE, person and 0.8 or 0.45, 1) end
    if over and not was_over then sound.later(sound.END, 0.9, 1, 1.0)
    elseif not over and side ~= h.to_move then sound.later(sound.TURN, person and 0.8 or 0.4, 1, 0.7) end
  end
  h.have, h.begun, h.ply, h.phase, h.cursor, h.to_move = true, G.begun, m.st.ply, m.phase, m.cursor, side
  cw.debug_set(G.cells.snd_kinds, sound.kinds())
  cw.debug_set(G.cells.snd_plays, sound.plays())
end

-- per-frame view

local function place(n, x, y, z, sx, sz)
  cw.node3d_set_position(n, x, y, z)
  cw.node3d_set_scale(n, sx, 1, sz)
  n.visible = true
end

local view_picks, view_moves, dot_x, dot_z = {}, {}, {}, {}
local function update_view(dt)
  local screen = cw.shell_screen_now()
  local play = screen == cw.SHELL_PLAY or screen == cw.SHELL_PAUSE
  local marks = play and cw.shell_hud_shown() and not bk_shell.hud_hidden()
  local m = G.m
  local s, phase, cursor = m.st, m.phase, m.cursor
  local p = view_picks
  local n = play and match.picks(m, p) or 0
  G.picks = n
  update_motion(dt)
  if play then listen(dt) end
  do
    local have = view3d()
    local v, px, code = G.view, G.pick_px, G.pick_code
    local y = pick_y()
    for i = 1, 32 do
      if i > n then code[i] = -1
      elseif phase == PH_WIND then code[i] = 100 + p[i].card
      elseif phase == PH_SHIP then code[i] = p[i].cell
      else code[i] = 1000 + match.move_type(s, p[i].move) end
      local sx, sy = -1, -1
      if have and i <= n then sx, sy = cw.camera3d_world_to_screen(v.camera, v.vx, v.vy, v.vw, v.vh, p[i].x, y, p[i].z) end
      px[i * 2 - 1], px[i * 2] = sx, sy
    end
    cw.debug_set(G.cells.picks, n)
    cw.debug_set(G.cells.pick_px, px)
    cw.debug_set(G.cells.pick_code, code)
  end
  local bob = 0.5 + 0.5 * sin(G.time * 4.0)
  -- the ship picked (SHIP: under the cursor; TARGET: the one going) lifts a little
  local lifted = -1
  if play and n > 0 and cursor < n then
    if phase == PH_SHIP then lifted = G.node_at[p[cursor + 1].cell + 1]
    elseif phase == PH_TARGET and m.from >= 0 then lifted = G.node_at[m.from + 1] end
  end
  -- the test switch for the lead boat's outline check: the same frame without the ships
  local no_ships = cw.test_env("TRAMONTANE_TEST_NO_SHIPS")
  local ships_shown = not (no_ships and no_ships:sub(1, 1) == "1")
  local an = G.an
  for i = 0, SHIPS - 1 do
    local at = G.shown[i + 1]
    local y = at[2]
    if i == lifted and not (an.on and an.ship == i) then y = y + (phase == PH_TARGET and 0.12 or 0.04 + 0.03 * bob) end
    local node, tip = G.ship[i + 1], G.tip[i + 1]
    cw.node3d_set_position(node, at[1], y, at[3])
    local side = ship_side(i)
    cw.node3d_set_rotation(node, 0, side ~= 0 and 3.14159265 or 0, tip * 0.35 * (side ~= 0 and -1.0 or 1.0))
    local sc = 1 - 0.25 * tip
    cw.node3d_set_scale(node, sc, sc, sc)
    node.visible = ships_shown
  end
  -- the cards
  local hand = s.hand
  local cursor_card = (n > 0 and cursor < n) and p[cursor + 1].card or -1
  for c = 0, CARDS - 1 do
    local at, a = G.card_shown[c + 1], G.can[c + 1]
    local y = at[2]
    local in_play = hand[1] == c or hand[2] == c or hand[3] == c or hand[4] == c or s.side == c
    if marks and not a.on and phase ~= PH_OVER and (phase == PH_SHIP or phase == PH_TARGET) and m.card == c then y = y + 0.10 end
    if marks and not a.on and phase == PH_WIND and cursor_card == c then y = y + 0.05 + 0.03 * bob end
    cw.node3d_set_position(G.card[c + 1], at[1], y, at[3])
    G.card[c + 1].visible = in_play or a.on
  end
  -- card frames: the winds that can be taken (dim), the one under the cursor or chosen (bright)
  for i = 1, 3 do G.card_frame[i].visible = false end
  if marks and n > 0 then
    local used = 1
    if phase == PH_WIND then
      for i = 1, n do
        if used < 3 then
          local x, z = match.card_world(s, p[i].card)
          if i - 1 == cursor then
            place(G.card_frame[1], x, TABLE_Y + 0.004, z, 1, 1)
          else
            used = used + 1
            place(G.card_frame[used], x, TABLE_Y + 0.004, z, 1, 1)
          end
        end
      end
    elseif m.card >= 0 then
      local x, z = match.card_world(s, m.card)
      place(G.card_frame[1], x, TABLE_Y + 0.004, z, 1, 1)
    end
  end
  -- rings under the picks (SHIP, TARGET), the cursor ring, and the preview dots
  local used, sunk, dots = 0, 0, 0
  if marks and n > 0 and phase ~= PH_WIND then
    for i = 1, n do
      if used < MAX_PICKS and i - 1 ~= cursor then
        local sinks = phase == PH_TARGET and s.cell[p[i].cell + 1] ~= R.EMPTY
        if sinks then
          sunk = sunk + 1
          place(G.sink_ring[sunk], p[i].x, 0.008, p[i].z, 1, 1)
        else
          used = used + 1
          place(G.ring[used], p[i].x, 0.008, p[i].z, 1, 1)
        end
      end
    end
  end
  for i = used + 1, MAX_PICKS do G.ring[i].visible = false end
  G.cursor_ring.visible = false
  for side = 1, 2 do
    for fl = 1, 2 do G.ghost[side][fl].visible = false end
  end
  if marks and n > 0 and cursor < n then
    local pc = p[cursor + 1]
    if phase == PH_WIND or phase == PH_SHIP then
      -- where the wind (WIND) or the ship under the cursor (SHIP) can go
      local mv = view_moves
      local k = R.moves(s, mv)
      local card, from = pc.card, phase == PH_SHIP and pc.cell or -1
      for i = 1, k do
        local mvi = mv[i]
        if dots < MAX_DOTS and mvi & 0xff == MOVE_SAIL and R.move_card(mvi) == card and (from < 0 or R.move_from(mvi) == from) then
          local to = R.move_to(mvi)
          local x, z = match.cell_world(to)
          local dup = false
          for j = 1, dots do
            if abs(dot_x[j] - x) + abs(dot_z[j] - z) < 0.01 then dup = true end
          end
          if not dup then
            if s.cell[to + 1] ~= 0 and sunk < MAX_PICKS then -- a ship it would sink: red
              sunk = sunk + 1
              place(G.sink_ring[sunk], x, 0.008, z, 1, 1)
            else
              dots = dots + 1
              dot_x[dots], dot_z[dots] = x, z
              place(G.dot[dots], x, 0.009, z, 1, 1)
            end
          end
        end
      end
    end
    if phase ~= PH_WIND then
      local sc = 1.06 + 0.04 * bob
      place(G.cursor_ring, pc.x, 0.011, pc.z, sc, sc)
    end
    if phase == PH_TARGET and m.from >= 0 then
      local c = s.cell[m.from + 1]
      local g = G.ghost[R.owner(c) + 1][R.is_flag(c) and 2 or 1]
      cw.node3d_set_position(g, pc.x, SHIP_Y + 0.004, pc.z)
      cw.node3d_set_rotation(g, 0, R.owner(c) ~= 0 and 3.14159265 or 0, 0)
      g.visible = true
    end
  end
  for i = dots + 1, MAX_DOTS do G.dot[i].visible = false end
  for i = sunk + 1, MAX_PICKS do G.sink_ring[i].visible = false end
  -- the last move's starting square
  if marks and m.has_last ~= 0 and m.last_move & 0xff == MOVE_SAIL and not an.on then
    local x, z = match.cell_world(R.move_from(m.last_move))
    place(G.last_ring, x, 0.007, z, 1, 1)
  else
    G.last_ring.visible = false
  end
end

-- HUD

local text_style = { size = 0, color = { 0, 0, 0, 0 }, align = 0, outline_width = 0, outline_color = { 0, 0, 0, 0 } }
local plain_style = { size = 0 }
local function text(s, x, y, size, r, g, b, a, al)
  local st, font = text_style, cw.ui_font_sans()
  st.size, st.align, st.outline_width = size, cw.ALIGN_LEFT, 0
  st.color[1], st.color[2], st.color[3], st.color[4] = r, g, b, a
  st.outline_color[1], st.outline_color[2], st.outline_color[3], st.outline_color[4] = 0, 0, 0, 0
  bk_contrast.text_outline(st) -- it sits on the table: an outline it reads against
  if al ~= cw.ALIGN_LEFT then
    plain_style.size = size
    local w = cw.font_measure(font, s, plain_style)
    x = x - (al == cw.ALIGN_CENTER and w * 0.5 or w)
  end
  r2d.text(font, s, x, y, st)
end

-- a fleet is named by its colour, a person's or a computer's alike; a computer's level is a smaller word beside the
-- name, never part of it
local function seat_level(side)
  return G.m.cpu[side + 1] >= 0 and cw.shell_cpu_level_label(G.m.cpu[side + 1]) or ""
end

-- a little ship mark for the HUD: a hull and a sail
local hull_pts, sail_pts, sail2_pts, mast_pts, pen_pts = { 0, 0, 0, 0, 0, 0, 0, 0 }, { 0, 0, 0, 0, 0, 0 }, { 0, 0, 0, 0, 0, 0 }, { 0, 0, 0, 0, 0, 0, 0, 0 }, { 0, 0, 0, 0, 0, 0 }
local function ship_icon(x, y, s, r, g, b, flag, afloat)
  local a = 1
  if not afloat then r, g, b, a = 1, 1, 1, 0.18 end
  local q = hull_pts
  q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8] = x - s * 0.9, y, x + s * 0.9, y, x + s * 0.6, y + s * 0.45, x - s * 0.6, y + s * 0.45
  r2d.polygon(q, r, g, b, a)
  q = sail_pts
  q[1], q[2], q[3], q[4], q[5], q[6] = x - s * 0.05, y - s * (flag and 1.35 or 1.1), x + s * 0.65, y - s * 0.12, x - s * 0.05, y - s * 0.12
  r2d.polygon(q, r, g, b, a)
  if flag then
    q = sail2_pts
    q[1], q[2], q[3], q[4], q[5], q[6] = x - s * 0.2, y - s * 0.95, x - s * 0.2, y - s * 0.12, x - s * 0.75, y - s * 0.12
    r2d.polygon(q, r, g, b, a)
    -- the lead boat flies a gold flag at its masthead, as on the chart
    q = mast_pts
    q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8] = x - s * 0.09, y - s * 1.75, x - s * 0.01, y - s * 1.75, x - s * 0.01, y - s * 1.3, x - s * 0.09, y - s * 1.3
    r2d.polygon(q, r, g, b, a)
    q = pen_pts
    q[1], q[2], q[3], q[4], q[5], q[6] = x - s * 0.01, y - s * 1.78, x + s * 0.75, y - s * 1.62, x - s * 0.01, y - s * 1.46
    if afloat then r2d.polygon(q, 0.98, 0.80, 0.32, 1) else r2d.polygon(q, r, g, b, a) end
  end
end

-- HUD strings are rebuilt only when their numbers change
local wins_text, wins_n = { "", "" }, { -1, -1 }
local function draw_panel(side, x, y, w, s)
  local st = G.m.st
  local turn = G.m.phase ~= PH_OVER and st.to_move == side
  local h = s * 4.4
  r2d.round_rect(x, y, w, h, s * 0.5, 8, 0.04, 0.05, 0.06, turn and 0.82 or 0.6)
  local fr, fg, fb = art.fleet_color(side)
  fr, fg, fb = min(1, fr * 1.5 + 0.1), min(1, fg * 1.5 + 0.1), min(1, fb * 1.4 + 0.12)
  if turn then r2d.round_rect_lines(x, y, w, h, s * 0.5, s * 0.12, 8, 0.95, 0.80, 0.45, 0.95) end
  local name = SIDE_NAME[side + 1]
  text(name, x + s * 0.7, y + s * 0.45, s * 1.0, 0.97, 0.95, 0.90, 1, cw.ALIGN_LEFT)
  local level = seat_level(side)
  if level ~= "" then
    plain_style.size = s * 1.0
    local nw = cw.font_measure(cw.ui_font_sans(), name, plain_style)
    text(level, x + s * 0.7 + nw + s * 0.5, y + s * 0.57, s * 0.8, 0.93, 0.90, 0.84, 0.95, cw.ALIGN_LEFT)
  end
  -- the fleet: the lead boat first, then the four boats, faded when sunk
  local flag = R.flag_at(st, side) >= 0
  local afloat = R.ships(st, side) - (flag and 1 or 0)
  ship_icon(x + s * 1.5, y + s * 3.25, s * 0.75, fr, fg, fb, true, flag)
  for k = 0, 3 do ship_icon(x + s * 3.6 + k * s * 1.75, y + s * 3.25, s * 0.6, fr, fg, fb, false, k < afloat) end
  local won = G.m.wins[side + 1]
  if won ~= wins_n[side + 1] then wins_n[side + 1], wins_text[side + 1] = won, string.format("wins %d", won) end
  text(wins_text[side + 1], x + w - s * 0.7, y + s * 2.35, s * 0.95, 0.93, 0.90, 0.84, 0.95, cw.ALIGN_RIGHT)
end

local HOW_TO = {
  { "Sink the other lead boat (the tall three-master with the gold flag),",
    "or sail your own lead boat into the other fleet's harbour, to win.",
    "Each turn: choose one of your two winds, then a boat, then where it sails.",
    "A wind card shows a boat in the middle and the squares it can reach.",
    "Sail onto an enemy boat to sink it. Your own boats block you.",
    "The wind you used goes to the other fleet; you take the waiting one." },
  { "Crimson's winds lie on the left, Cobalt's on the right.",
    "Every card is drawn the way it works for the fleet holding it.",
    "The waiting wind lies beside the fleet that takes it next.",
    "Its pennant at the start says which fleet sails first.",
    "With no legal sail you still give one wind away.",
    "Legal choices glow; red squares sink a ship. A ghost shows the boat first." },
}

local help_style = { size = 0, color = { 0.94, 0.92, 0.86, 1 } }
local function draw_help(sx, sy, in_play)
  local s = sy * 0.03
  local rx, ry, rw, rh = sx * 0.14, sy * 0.15, sx * 0.72, sy * 0.64
  local font = cw.ui_font_sans()
  r2d.round_rect(rx, ry, rw, rh, s, 10, 0.05, 0.07, 0.08, 0.93)
  r2d.round_rect_lines(rx, ry, rw, rh, s, s * 0.12, 10, 0.90, 0.75, 0.42, 0.9)
  text(G.help_page == 0 and "How to play  (1 of 2)" or "The winds  (2 of 2)", rx + s, ry + s * 0.8, s * 1.3, 0.98, 0.86, 0.55, 1, cw.ALIGN_LEFT)
  local st = help_style
  st.size = s * 0.95
  st.color[1], st.color[2], st.color[3], st.color[4] = 0.94, 0.92, 0.86, 1
  local lines = HOW_TO[G.help_page + 1]
  for line = 1, #lines do
    r2d.text(font, lines[line], rx + s * 1.2, ry + s * 3.0 + (line - 1) * s * 1.55, st)
  end
  r2d.prompt_text(font, "Point at anything, or move the cursor to it, for its meaning;  hold {look} to look closer", -1, sx * 0.5, ry + s * 16.6, s * 0.85,
                  0.98, 0.86, 0.55, 1, cw.ALIGN_CENTER)
  r2d.prompt_text(font, in_play and "{left|right} page    {confirm} play" or "{ui_left|ui_right} page", -1, sx * 0.5, ry + rh - s * 1.8, s * 0.95, 1, 1, 1, 0.92,
                  cw.ALIGN_CENTER)
end

local CREDITS = {
  title = "Tramontane",
  inspired_by = "Inspired by Onitama",
  lines = { "Rules restated in our own words; winds, ships, chart and table made for this game, in code", "Built with cartwheel-engine (MIT)", "Code: MIT" },
}

local RESULT_TEXT = {
  [3] = "A draw: the same position came up three times", [4] = "A draw: the voyage ran its full length",
  [11] = "Crimson wins: the Cobalt lead boat is sunk", [12] = "Crimson wins: its lead boat took the Cobalt harbour",
  [21] = "Cobalt wins: the Crimson lead boat is sunk", [22] = "Cobalt wins: its lead boat took the Crimson harbour",
}
local hud_picks = {}
local line_text, line_key = "", -1
local function draw_hud()
  local sx, sy = cw.r2d_canvas_size()
  local s = sy * 0.026
  local font = cw.ui_font_sans()
  draw_panel(0, s, s, s * 13.5, s)
  draw_panel(1, sx - s * 14.5, s, s * 13.5, s)
  local m = G.m
  local st, phase = m.st, m.phase
  local side = st.to_move
  local human = m.cpu[side + 1] < 0
  if phase == PH_OVER then
    local why = R.end_reason(st)
    local w = RESULT_TEXT[st.result == R.DRAW and (why == 3 and 3 or 4) or st.result == R.WIN0 and (why == 1 and 11 or 12) or (why == 1 and 21 or 22)]
    local a = min(G.banner_t / 0.6, 1)
    r2d.round_rect(sx * 0.2, sy * 0.40, sx * 0.6, s * 4.6, s * 0.6, 8, 0.04, 0.05, 0.06, 0.86 * a)
    text(w, sx * 0.5, sy * 0.40 + s * 0.8, s * 1.4, 0.98, 0.86, 0.55, a, cw.ALIGN_CENTER)
    local any_human = m.cpu[1] < 0 or m.cpu[2] < 0
    if any_human and m.over_ticks >= 60 then
      r2d.prompt_text(font, "{confirm} play again", -1, sx * 0.5, sy * 0.40 + s * 2.9, s * 1.0, 1, 1, 1, a, cw.ALIGN_CENTER)
    end
    return
  end
  local p = hud_picks
  local n = match.picks(m, p)
  local pass = n > 0 and phase == PH_WIND and p[1].move ~= MOVE_NONE
  -- the line that says whose turn it is and what to choose: built again only when what it says changes
  local lead = false
  if phase == PH_SHIP then lead = n > 0 and m.cursor < n and R.is_flag(st.cell[p[m.cursor + 1].cell + 1])
  elseif phase == PH_TARGET then lead = R.is_flag(st.cell[m.from + 1]) end
  local key = ((((side * 2 + (human and 1 or 0)) * 8 + phase) * 2 + (pass and 1 or 0)) * 2 + (lead and 1 or 0)) * 32 + (m.card + 1)
  if key ~= line_key then
    line_key = key
    local me = SIDE_NAME[side + 1]
    if not human then line_text = string.format("%s is reading the wind", me)
    elseif phase == PH_WIND then line_text = string.format(pass and "%s cannot sail: give one wind away" or "%s to sail: choose a wind", me)
    elseif phase == PH_SHIP then
      -- the boat under the cursor named when it is the lead boat
      line_text = string.format(lead and "%s on %s: choose a boat (this is your lead boat)" or "%s on %s: choose a boat", me, R.wind_def(m.card).name)
    else
      line_text = string.format(lead and "%s on %s: where does the lead boat sail?" or "%s on %s: where does the boat sail?", me, R.wind_def(m.card).name)
    end
  end
  text(line_text, sx * 0.5, s * 0.9, s * 1.15, 0.98, 0.95, 0.88, 1, cw.ALIGN_CENTER)
  if G.last_label ~= "" then text(G.last_label, sx * 0.5, s * 2.55, s * 0.9, 0.92, 0.92, 0.88, 0.95, cw.ALIGN_CENTER) end
  if human and m.help == 0 then
    local prompt = pass and "{left|right} {up|down} choose a wind    {confirm} give it away"
                   or phase == PH_WIND and "{up|down} choose a wind    {confirm} take it    {help} rules"
                   or phase == PH_SHIP and "{left|right} {up|down} choose a boat    {confirm} take it    {back} another wind"
                   or "{left|right} {up|down} choose a square    {confirm} sail    {back} another boat"
    r2d.round_rect(sx * 0.18, sy - s * 3.0, sx * 0.64, s * 1.9, s * 0.5, 8, 0.03, 0.04, 0.05, 0.6)
    r2d.prompt_text(font, prompt, side, sx * 0.5, sy - s * 2.55, s * 0.95, 1, 1, 1, 0.95, cw.ALIGN_CENTER)
  end
end

-- the tooltips: where things are this frame, for tips.lua
local function draw_tips(on, dt)
  if not on or not view3d() then
    tips.hide(dt)
    return
  end
  local sx, sy = cw.r2d_canvas_size()
  local s = sy * 0.026
  local v = G.view
  local p = v.panel
  p[1][1], p[1][2], p[1][3], p[1][4] = s, s, s * 13.5, s * 4.4
  p[2][1], p[2][2], p[2][3], p[2][4] = sx - s * 14.5, s, s * 13.5, s * 4.4
  v.unit = s
  tips.draw(G.m, v, dt)
end

local function how_to_play(sx, sy) draw_help(sx, sy, false) end

local ui_left, ui_right = -1, -1
local function menu_update(screen)
  if screen == cw.SHELL_TITLE then
    G.help_page = 0
    local seats = cw.test_env("TRAMONTANE_SEATS")
    if AUTO and not G.started_by_env and not (seats and seats ~= "") then
      G.started_by_env = true
      cw.shell_start_seats(2, { 2, 1 })
    end
  end
  if screen == cw.SHELL_PAGE and cw.shell_page() == 0 then
    if ui_left < 0 then ui_left, ui_right = cw.action_find("ui_left"), cw.action_find("ui_right") end
    if ui_left < 0 or ui_right < 0 then error("tramontane: the shell's ui_left / ui_right actions are missing") end
    for p = 0, (cw.INPUT_MAX_PLAYERS or 4) - 1 do
      if cw.action_just_pressed(p, ui_right) then G.help_page = 1 end
      if cw.action_just_pressed(p, ui_left) then G.help_page = 0 end
    end
  end
end
G.how_to_play, G.menu_update = how_to_play, menu_update -- through G: a reload replaces them

local window_pass = { clear = false }
function render()
  bk_shell.prompt_pad() -- a keyboard or mouse seat reads the pad's glyphs: the game binds no keys
  local now = cw.time()
  local dt = G.last_time > 0 and now - G.last_time or 1.0 / 60
  G.last_time = now
  dt = min(dt, 0.1)
  update_view(dt)
  r2d.begin(window_pass)
  local sx, sy = cw.r2d_canvas_size()
  local play = cw.shell_screen_now() == cw.SHELL_PLAY
  G.banner_t = G.banner_t + dt
  local hud = play and cw.shell_hud_shown() and not bk_shell.hud_hidden()
  if hud then
    draw_hud()
    if bk_rules.begin(G.m.help ~= 0) then -- the card grows out of its hint
      draw_help(sx, sy, true)
      bk_rules.finish()
    end
  end
  draw_tips(hud and G.m.help == 0 and G.m.phase ~= PH_OVER, dt)
  r2d.finish()
  cw.shell_draw()
  publish()
end

-- init

local function build_scene()
  G.tree = cw.scene_app_tree()
  G.world = cw.node_get(cw.tree_root(G.tree), "World")
  G.cam = cw.node_get(G.world, "Camera")
  -- the table: walnut planks; the chart in a raised wooden frame with brass corners
  box_node("Table", 0, -0.31, 0, 60, 0.5, 40, 0.20, 0.11, 0.06, 0.62, 0)
  do
    local wood, sea = cw.t3_mesh_standard_material_new(0xffffff), cw.t3_mesh_standard_material_new(0xffffff)
    for _, m in ipairs{ wood, sea } do
      cw.set(m, "t3_material", "vertex_colors", true)
      cw.set(m, "t3_material", "metalness", 0)
    end
    cw.set(wood, "t3_material", "roughness", 0.55)
    cw.set(sea, "t3_material", "roughness", 0.92)
    local wg, cg = art.wood_top_geometry(30, 20, 0.9), art.chart_geometry()
    cw.node3d_set_position(proc_node("TableTop", wg, wood, false), 0, -0.05, 0)
    proc_node("Chart", cg, sea, false)
    cw.t3_release(wg) cw.t3_release(cg) cw.t3_release(wood) cw.t3_release(sea)
    local E, T = 2.5, 0.22
    box_node("FrameN", 0, -0.02, -E - T * 0.5, 2 * E + 2 * T, 0.12, T, 0.36, 0.21, 0.11, 0.5, 0)
    box_node("FrameS", 0, -0.02, E + T * 0.5, 2 * E + 2 * T, 0.12, T, 0.36, 0.21, 0.11, 0.5, 0)
    box_node("FrameW", -E - T * 0.5, -0.02, 0, T, 0.12, 2 * E, 0.36, 0.21, 0.11, 0.5, 0)
    box_node("FrameE", E + T * 0.5, -0.02, 0, T, 0.12, 2 * E, 0.36, 0.21, 0.11, 0.5, 0)
    box_node("Base", 0, -0.04, 0, 2 * E + 0.1, 0.06, 2 * E + 0.1, 0.05, 0.12, 0.14, 0.9, 0)
    for k = 0, 3 do
      local x, z = (k & 1 ~= 0 and 1 or -1) * (E + T * 0.5), (k & 2 ~= 0 and 1 or -1) * (E + T * 0.5)
      box_node("Corner" .. k, x, 0.0, z, T + 0.04, 0.13, T + 0.04, 0.80, 0.62, 0.30, 0.35, 0.8)
    end
  end
  -- the ships
  local geo, gmat = { {}, {} }, {}
  local mat = cw.t3_mesh_standard_material_new(0xffffff)
  cw.set(mat, "t3_material", "vertex_colors", true)
  cw.set(mat, "t3_material", "roughness", 0.6)
  cw.set(mat, "t3_material", "metalness", 0)
  for side = 0, 1 do
    geo[side + 1][1] = art.ship_geometry(side, false)
    geo[side + 1][2] = art.ship_geometry(side, true)
    local g = cw.t3_mesh_standard_material_new(0xffffff)
    cw.set(g, "t3_material", "vertex_colors", true)
    cw.set(g, "t3_material", "transparent", true)
    cw.set(g, "t3_material", "opacity", 0.5)
    cw.set(g, "t3_material", "depth_write", false)
    gmat[side + 1] = g
  end
  for i = 0, SHIPS - 1 do
    local side = ship_side(i)
    G.ship[i + 1] = proc_node("Ship" .. i, geo[side + 1][i == side * 5 and 2 or 1], mat, true)
  end
  for side = 0, 1 do
    for fl = 0, 1 do
      local n = proc_node("Ghost" .. side .. fl, geo[side + 1][fl + 1], gmat[side + 1], false)
      n.visible = false
      G.ghost[side + 1][fl + 1] = n
    end
  end
  for side = 1, 2 do
    cw.t3_release(geo[side][1]) cw.t3_release(geo[side][2]) cw.t3_release(gmat[side])
  end
  cw.t3_release(mat)
  -- the cards
  bk_card.init(G.tree, function(face, w, h) return G.paint(face, w, h) end)
  for c = 0, CARDS - 1 do
    G.card[c + 1] = bk_card.new(G.world, "Card" .. c, { width = CARD_W, height = CARD_H, thickness = 0.03, corner = 0.12, front = face_of(c, 0),
                                                         back = bk_card.FACE_BACK, face_px = 512 })
    G.card_face[c + 1] = face_of(c, 0)
    G.card[c + 1].visible = false
  end
  -- markers
  local ring_mat, sink_mat, cursor_mat = flat_mat(1.0, 0.78, 0.30, 1), flat_mat(1.0, 0.30, 0.22, 1), flat_mat(1.0, 0.98, 0.90, 1)
  local dot_mat, last_mat = flat_mat(1.0, 0.85, 0.45, 0.85), flat_mat(0.55, 0.78, 0.90, 1)
  local frame_mat, frame_dim_mat = flat_mat(1.0, 0.92, 0.62, 1), flat_mat(0.85, 0.62, 0.25, 1)
  local ring, fat, dot = art.rect_ring_geometry(0.46, 0.46, 0.06), art.rect_ring_geometry(0.5, 0.5, 0.09), art.disc_geometry(0.13)
  local frame = art.rect_ring_geometry(CARD_W * 0.5 + 0.12, CARD_H * 0.5 + 0.12, 0.08)
  for i = 0, MAX_PICKS - 1 do
    G.ring[i + 1] = proc_node("Ring" .. i, ring, ring_mat, false)
    G.ring[i + 1].visible = false
    G.sink_ring[i + 1] = proc_node("Sink" .. i, ring, sink_mat, false)
    G.sink_ring[i + 1].visible = false
  end
  for i = 0, MAX_DOTS - 1 do
    G.dot[i + 1] = proc_node("Dot" .. i, dot, dot_mat, false)
    G.dot[i + 1].visible = false
  end
  G.cursor_ring = proc_node("Cursor", fat, cursor_mat, false)
  G.last_ring = proc_node("Last", ring, last_mat, false)
  for i = 0, 2 do
    G.card_frame[i + 1] = proc_node("CardFrame" .. i, frame, i == 0 and frame_mat or frame_dim_mat, false)
    G.card_frame[i + 1].visible = false
  end
  G.cursor_ring.visible = false
  G.last_ring.visible = false
  cw.t3_release(ring) cw.t3_release(fat) cw.t3_release(dot) cw.t3_release(frame)
  -- the camera: fixed over the chart and close, the chart taking the middle of the frame and the winds on both sides
  -- filling it out to the edges
  cw.node3d_set_position(G.cam, 0, 12.6, 5.6)
  cw.node3d_look_at(G.cam, 0, 0, -0.9, 0, 1, 0)
end

function init()
  local t0 = cw.clock()
  local d = { title = "Tramontane", subtitle = "sail by the winds you hold", max_players = 2, cpu_seats = true, hot_seats = true,
              start = function(players) G.start(players) end, pause_items = { "How to play" },
              pause_item = function(index) if index == 0 then G.m.help, G.help_page = 1, 0 end end }
  bk_shell.lobby_desc(d, 2, { SIDE_NAME[1], SIDE_NAME[2] }, { { 0.80, 0.22, 0.18, 1 }, { 0.22, 0.42, 0.85, 1 }, { 1, 1, 1, 1 }, { 1, 1, 1, 1 } })
  bk_shell.title_desc(d, { test_env = "TRAMONTANE_SEATS", credits = CREDITS, how_to_play = function(sx, sy) G.how_to_play(sx, sy) end,
                           menu_update = function(screen) G.menu_update(screen) end })
  cw.shell_init(d)
  cw.input_pointer_channel(true)
  match.bind_actions(G.act)
  tips.init(G.act)
  local t1 = cw.clock()
  build_scene()
  local t2 = cw.clock()
  sound.init()
  local t3 = cw.clock()
  R.init_dealt(G.m.st, 0, 1, 2, 3, 4)
  ships_from_state(G.m.st)
  local c, field = {}, cw.debug_field
  for _, n in ipairs{ "turn", "ply", "result", "end_reason", "phase", "picks", "cursor", "card" } do c[n] = field("game." .. n, "i32") end
  c.hands = field("game.hands", "i32", 5)
  c.wins = field("game.wins", "i32", 3)
  for _, n in ipairs{ "games", "snd_kinds", "snd_plays", "cpu_moves", "human_moves", "stray", "ticks", "state_hash", "help", "help_page", "replaying", "replay_done",
                      "replay_match", "replay_hash_match", "pointer_picks" } do
    c[n] = field("game." .. n, "i32")
  end
  c.pick_px = field("game.pick_px", "f32", 64)
  c.pick_code = field("game.pick_code", "i32", 32)
  c.newcomer_moves = field("game.newcomer_moves", "i32")
  c.newcomer_kinds = field("game.newcomer_kinds", "i32")
  c.person_kinds = field("game.person_kinds", "i32", MT_COUNT)
  G.cells = c
  cw.debug_set(c.pick_px, G.pick_px)
  cw.debug_set(c.pick_code, G.pick_code)
  -- how long the start took, on the host's clock (host.*: never compared between runs): all of init, the scene (the
  -- ships, the chart and the table built in code) and the sounds (synthesised). The C build's harness times its init.
  cw.debug_set(field("host.game.us_init_scene", "f32"), (t2 - t1) * 1e6)
  cw.debug_set(field("host.game.us_init_sound", "f32"), (t3 - t2) * 1e6)
  cw.debug_set(field("host.game.us_init", "f32"), (cw.clock() - t0) * 1e6)
  cw.debug_command("setup", "setup moves|pass: go on from a test position, Crimson to choose (moves: sail, sink or reach the harbour; pass: only a pass)",
                   function(name) return persist.tm_cmd_setup(name) end)
  cw.debug_command("replay", "replay: replay the match from its start out of its own recording, then compare (game.replay_match)",
                   function() return persist.tm_cmd_replay() end)
end
persist.tm_cmd_setup, persist.tm_cmd_replay = cmd_setup, cmd_replay -- through persist: a reload replaces them
