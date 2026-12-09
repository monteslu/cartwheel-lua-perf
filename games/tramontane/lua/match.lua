-- Tramontane: the match. Seats, turns, what the cursor can point at, the CPU seats, the result (the C game's match.h
-- and match.c).
--
-- Every seat is read through actions only: a person's pad, keyboard or pointer, or a CPU that presses the same
-- actions with cw.input_set_actions. So the recording, a replay and the input hash carry every move, the CPUs'
-- included.
--
-- A turn is three picks: WIND (one of the two winds in hand: its reachable squares glow on the chart), SHIP (one of
-- your ships that wind can sail) and TARGET (where it goes: the legal squares light up and a ghost shows the ship
-- there). Confirm takes the pick, back returns to the pick before. With no legal sail the WIND pick gives the wind
-- up (a pass). The d-pad hops to the nearest pick in that direction; the shoulders step through the picks in order.
-- A pointer click on a pick takes it straight away (action `point`, whose strength carries the pick's index, so it
-- is recorded like any press).
--
-- The match is a table with the C struct's fields (st, seats, cpu, phase, help, cursor, card, from, over_ticks, wins,
-- games, cpu_moves, human_moves, stray, has_last, last_move, last_mover, seed, auto_rematch). M.hash(m) is the C
-- game's match_hash: the engine's 32-bit hash over the bytes of that struct, which this file keeps in a block laid out
-- as the C compiler lays the struct out, so the number is the same in both games tick for tick.
local cw = cw
local f = math.fround
local floor, abs = math.floor, math.abs
local bk = require "boardkit.bk_game"
local bk_match = require "boardkit.bk_match"
local bk_cpu = require "boardkit.bk_cpu"
local R = require "rules"

local M = {}

-- the actions, by the C enum's numbers
local A_LEFT, A_RIGHT, A_UP, A_DOWN, A_CONFIRM, A_BACK, A_NEXT, A_PREV, A_HELP, A_POINT, A_COUNT = 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
M.A_LEFT, M.A_RIGHT, M.A_UP, M.A_DOWN, M.A_CONFIRM, M.A_BACK, M.A_NEXT, M.A_PREV, M.A_HELP, M.A_POINT, M.A_COUNT =
  A_LEFT, A_RIGHT, A_UP, A_DOWN, A_CONFIRM, A_BACK, A_NEXT, A_PREV, A_HELP, A_POINT, A_COUNT
local PH_WIND, PH_SHIP, PH_TARGET, PH_OVER = 1, 2, 3, 4
M.PH_WIND, M.PH_SHIP, M.PH_TARGET, M.PH_OVER = PH_WIND, PH_SHIP, PH_TARGET, PH_OVER
local MAX_PICKS = 32
M.MAX_PICKS = MAX_PICKS

local OVER_WAIT = 60      -- ticks before a finished game takes a confirm
local AUTO_REMATCH = 300  -- the self-playing build starts the next game after this many ticks

local MOVE_NONE = bk.MOVE_NONE
local MOVE_SAIL, MOVE_PASS = R.MOVE_SAIL, R.MOVE_PASS

-- outside the hashed match: the kit's sequencer holding the rules state (mirrored in m.st) and the CPU seats.
-- Kept in persist, so a reload of this file keeps the match it was playing.
local S = persist.tm_match
if not S then
  S = { bm = nil, cpu = {}, act = {} }
  persist.tm_match = S
end

function M.bind_actions(act)
  local NAMES = { "left", "right", "up", "down", "confirm", "back", "next", "prev", "help", "point" }
  local BINDS = {
    "pad:left, axis:lx-@0.5",
    "pad:right, axis:lx+@0.5",
    "pad:up, axis:ly-@0.5",
    "pad:down, axis:ly+@0.5",
    "pad:south",
    "pad:east, mouse:right",
    "pad:rshoulder",
    "pad:lshoulder",
    "pad:north",
    "",
  }
  for a = 0, A_COUNT - 1 do
    act[a] = cw.action_add(NAMES[a + 1], a == A_POINT and 0.0 or 0.5)
    if BINDS[a + 1] ~= "" then cw.action_bind_text(act[a], BINDS[a + 1]) end
  end
end

-- layout: the table in world metres, shared by the view

M.CELL_SIZE = 1.0
local CARD_W, CARD_H = 1.64, 2.16
M.CARD_W, M.CARD_H = CARD_W, CARD_H

function M.cell_world(cell)
  local cx, cy = cell % 5, cell // 5
  return (cx - 2.0) * 1.0, (2.0 - cy) * 1.0
end
local cell_world = M.cell_world

-- Crimson's winds on the left of the chart, Cobalt's on the right, one above the other; the waiting wind further
-- out, beside the fleet that takes it next
function M.hand_world(side, slot)
  return side == 0 and -3.89 or 3.89, slot == 0 and -1.24 or 1.24
end
function M.wait_world(side)
  return side == 0 and -5.95 or 5.95, 0.0
end

-- where card c lies in state s, and which fleet's view it is drawn for: x, z, view_side
function M.card_world(s, card)
  local h = s.hand
  for p = 0, 1 do
    for j = 0, 1 do
      if h[p * 2 + j + 1] == card then
        local x, z = M.hand_world(p, j)
        return x, z, p
      end
    end
  end
  if s.side == card then
    local x, z = M.wait_world(s.to_move)
    return x, z, s.to_move
  end
  -- out of play: stacked away under the table's edge (never drawn)
  return 0.0, -30.0, 0
end

-- seats

function M.seat_of_side(m, side) return side end
function M.cpu_turn(m) return m.cpu[m.st.to_move + 1] >= 0 end
local function any_human(m) return m.cpu[1] < 0 or m.cpu[2] < 0 end

-- the pointer's pick rides in the point action's strength: a 32-bit float in the engine, so the arithmetic is rounded
-- as the C game's is
function M.point_strength(pick) return f((pick + 1) / 512.0) end
function M.point_pick(strength) return floor(f(f(strength * 512.0) + 0.5)) - 1 end

-- the match's bytes, as the C struct holds them (sizeof 968: the rules state in the first 864). Offsets are the C
-- compiler's (the same on every target the engine builds for: no field is a pointer).
local IMG_SIZE = 968
local img = S.img
if not img then
  img = cw.buffer(IMG_SIZE)
  S.img = img
end
local poke = cw.poke
local function image(m)
  local s = m.st
  poke(img, "u8", 0, s.cell, 25)
  poke(img, "u8", 25, s.hand, 4)
  poke(img, "u8", 29, s.side)
  poke(img, "u8", 30, s.dealt)
  poke(img, "u8", 31, s.to_move)
  poke(img, "u8", 32, s.result)
  poke(img, "u8", 33, s.reps)
  poke(img, "u8", 34, s.first)
  poke(img, "u16", 18, s.ply)   -- byte 36
  poke(img, "u16", 19, s.irrev) -- byte 38
  poke(img, "i64", 6, s.key)    -- byte 48
  if m.hist_dirty then          -- bytes 56..859: only a move, a new game or a setup changes them
    poke(img, "u32", 14, s.hist, 201)
    m.hist_dirty = false
  end
  -- the match's own fields, 32 bits each from byte 864
  poke(img, "i32", 216, m.seats)
  poke(img, "i32", 217, m.cpu, 2)
  poke(img, "i32", 219, m.phase)
  poke(img, "i32", 220, m.help)
  poke(img, "i32", 221, m.cursor)
  poke(img, "i32", 222, m.card)
  poke(img, "i32", 223, m.from)
  poke(img, "i32", 224, m.over_ticks)
  poke(img, "i32", 225, m.wins, 3)
  poke(img, "i32", 228, m.games)
  poke(img, "i32", 229, m.cpu_moves)
  poke(img, "i32", 230, m.human_moves)
  poke(img, "i32", 231, m.stray)
  poke(img, "i32", 232, m.has_last)
  poke(img, "i64", 117, m.last_move) -- byte 936
  poke(img, "i32", 236, m.last_mover) -- byte 944
  poke(img, "i64", 119, m.seed)      -- byte 952
  poke(img, "i32", 240, m.auto_rematch and 1 or 0) -- byte 960
end
function M.hash(m)
  image(m)
  return cw.hash32_at(img, IMG_SIZE)
end

local cpu_next_press

local function make_cpus(m)
  local THINK, GAP = { 40, 45, 50 }, { 8, 7, 6 }
  for side = 0, 1 do
    bk_cpu.free(S.cpu[side])
    S.cpu[side] = nil
    local level = m.cpu[side + 1]
    if level >= 0 then
      local lv = level > 2 and 2 or level
      local o = R.level_options(level, cw.search_level_options(level, cw.SEARCH_MINIMAX))
      S.cpu[side] = bk_cpu.new(R.game, {
        level = lv, options = o, units_per_tick = 6000,
        think_ticks = m.auto_rematch and 12 or THINK[lv + 1],
        press_gap = m.auto_rematch and 3 or GAP[lv + 1],
        seed = m.seed + side,
        next_press = function(state, move, seat, out) return cpu_next_press(m, move, out) end,
      })
    end
  end
end
function M.cpu_thinking(side) return side >= 0 and side < 2 and S.cpu[side] ~= nil and bk_cpu.thinking(S.cpu[side]) end
function M.cpu_intent(side) return side >= 0 and side < 2 and S.cpu[side] and bk_cpu.intent(S.cpu[side]) or MOVE_NONE end

local function take_state(m)
  R.copy(m.st, bk_match.state(S.bm))
  m.hist_dirty = true
end

local function reset_turn(m)
  m.phase = R.terminal(m.st) and PH_OVER or PH_WIND
  m.cursor = 0
  m.card = -1
  m.from = -1
end

local scratch_state = R.new_state()

function M.new_game(m)
  local s = scratch_state
  R.init(s)
  S.bm = bk_match.new(R.game, s, m.seed ~ (m.games * 0x9e3779b97f4a7c15))
  take_state(m)
  local hp = cw.test_env("TRAMONTANE_HELP") -- 0: the card stays shut (screenshots)
  m.help = (any_human(m) and m.games == 0 and not (hp and hp:sub(1, 1) == "0")) and 1 or 0 -- the card shows once a match (help brings it back)
  m.over_ticks = 0
  m.has_last = 0
  m.last_move = 0
  m.last_mover = -1
  reset_turn(m)
end

-- a match table, every field at its C start value
function M.new()
  return { st = R.new_state(), seats = 0, cpu = { 0, 0 }, phase = 0, help = 0, cursor = 0, card = 0, from = 0, over_ticks = 0,
           wins = { 0, 0, 0 }, games = 0, cpu_moves = 0, human_moves = 0, stray = 0, has_last = 0, last_move = 0, last_mover = 0,
           seed = 0, auto_rematch = false, hist_dirty = true }
end

function M.start(m, seats, cpu, seed, autoplay)
  m.seats = seats
  m.cpu[1], m.cpu[2] = cpu[1], cpu[2]
  m.phase, m.help, m.cursor, m.card, m.from, m.over_ticks = 0, 0, 0, 0, 0, 0
  m.wins[1], m.wins[2], m.wins[3] = 0, 0, 0
  m.games, m.cpu_moves, m.human_moves, m.stray, m.has_last, m.last_move, m.last_mover = 0, 0, 0, 0, 0, 0, 0
  m.seed = seed
  m.auto_rematch = autoplay
  m.hist_dirty = true
  M.new_game(m)
  make_cpus(m)
end

-- the kinds of move, for tests that drive each through the real input
local MT_SAIL, MT_SINK, MT_HARBOUR, MT_PASS, MT_COUNT = 0, 1, 2, 3, 4
M.MT_SAIL, M.MT_SINK, M.MT_HARBOUR, M.MT_PASS, M.MT_COUNT = MT_SAIL, MT_SINK, MT_HARBOUR, MT_PASS, MT_COUNT
function M.move_type(before, mv)
  local k = mv & 0xff
  if k == MOVE_PASS then return MT_PASS end
  if k ~= MOVE_SAIL then error("tramontane: move kind " .. k) end
  local from, to, me = (mv >> 16) & 0xff, (mv >> 24) & 0xff, before.to_move
  if before.cell[to + 1] ~= R.EMPTY then return MT_SINK end
  if R.is_flag(before.cell[from + 1]) and to == R.harbour(me ~ 1) then return MT_HARBOUR end
  return MT_SAIL
end

local function SQ(x, y) return y * 5 + x end

-- a test position (debug command `setup`): "moves": Crimson to choose, able to sail, sink or reach the harbour;
-- "pass": Crimson has no sail and must give up a wind
function M.setup(m, name)
  local s = scratch_state
  if name == "moves" then
    -- Crimson holds Tramontane (the flagship two forward reaches Cobalt's harbour) and Zephyr (the cutter forward
    -- sinks a Cobalt cutter, or steps sideways onto open water)
    R.init_dealt(s, 0, 13, 2, 3, 4)
    R.clear(s)
    R.put(s, SQ(2, 2), R.FLAG0)
    R.put(s, SQ(1, 0), R.CUTTER0)
    R.put(s, SQ(1, 1), R.CUTTER1)
    R.put(s, SQ(4, 4), R.FLAG1)
  elseif name == "pass" then
    -- Crimson's five ships across Cobalt's home row holding Squall and Trade Wind: nothing can sail
    R.init_dealt(s, 4, 5, 2, 3, 9)
    R.clear(s)
    R.put(s, SQ(0, 4), R.FLAG0)
    for x = 1, 4 do R.put(s, SQ(x, 4), R.CUTTER0) end
    R.put(s, SQ(2, 0), R.FLAG1)
  else
    return false
  end
  s.to_move = 0
  R.refresh(s)
  S.bm = bk_match.new(R.game, s, m.seed)
  take_state(m)
  m.help = 0
  m.over_ticks = 0
  m.has_last = 0
  m.last_move = 0
  m.last_mover = -1
  reset_turn(m)
  return true
end

-- picks: one thing the cursor can point at is a table { card, cell, x, z, hw, hd, move }:
--   card   the wind (WIND: the one picked; SHIP / TARGET: the chosen one)
--   cell   SHIP: the ship's square; TARGET: the destination; WIND: -1
--   x, z   where it is on the table (world metres), for the d-pad and the pointer
--   hw, hd half its width and depth on the table: a click inside picks it
--   move   TARGET (and a WIND pass): the move it makes
-- M.picks fills out[1..n] (tables kept in `out` and used again) and returns n.
local mv = {}
local function pick_at(out, c)
  local p = out[c]
  if not p then
    p = { card = 0, cell = 0, x = 0.0, z = 0.0, hw = 0.0, hd = 0.0, move = 0 }
    out[c] = p
  end
  return p
end
function M.picks(m, out)
  local s, phase = m.st, m.phase
  if phase ~= PH_WIND and phase ~= PH_SHIP and phase ~= PH_TARGET then return 0 end
  local n, c, me = R.moves(s, mv), 0, s.to_move
  local pass = n > 0 and mv[1] & 0xff == MOVE_PASS
  if phase == PH_WIND then
    for j = 0, 1 do
      local card = s.hand[me * 2 + j + 1]
      local first = MOVE_NONE
      for i = 1, n do
        if (mv[i] >> 8) & 0xff == card then
          first = mv[i]
          break
        end
      end
      if first ~= MOVE_NONE then -- a wind that sails nothing is not offered (unless both pass)
        if c >= MAX_PICKS then error("tramontane: more picks than " .. MAX_PICKS) end
        c = c + 1
        local p = pick_at(out, c)
        p.card, p.cell, p.hw, p.hd, p.move = card, -1, CARD_W * 0.5, CARD_H * 0.5, pass and first or MOVE_NONE
        p.x, p.z = M.hand_world(me, j)
      end
    end
    return c
  end
  if phase == PH_SHIP then
    local want = m.card
    for i = 1, n do
      if (mv[i] >> 8) & 0xff == want then
        local from = (mv[i] >> 16) & 0xff
        local seen = false
        for j = 1, c do
          if out[j].cell == from then seen = true end
        end
        if not seen then
          if c >= MAX_PICKS then error("tramontane: more picks than " .. MAX_PICKS) end
          c = c + 1
          local p = pick_at(out, c)
          p.card, p.cell, p.hw, p.hd, p.move = want, from, 0.48, 0.48, MOVE_NONE
          p.x, p.z = cell_world(from)
        end
      end
    end
    return c
  end
  local want, from = m.card, m.from
  for i = 1, n do
    if (mv[i] >> 8) & 0xff == want and (mv[i] >> 16) & 0xff == from then
      if c >= MAX_PICKS then error("tramontane: more picks than " .. MAX_PICKS) end
      c = c + 1
      local p = pick_at(out, c)
      p.card, p.cell, p.hw, p.hd, p.move = want, (mv[i] >> 24) & 0xff, 0.48, 0.48, mv[i]
      p.x, p.z = cell_world(p.cell)
    end
  end
  return c
end

-- the nearest pick in a direction on the table (x right, z toward the viewer); 0 none. 32-bit floats, as in C:
-- which pick is nearest decides where the cursor goes, and the cursor is part of the match's hash.
local F02, F22 = f(0.2), f(2.2)
local function nav(p, n, from, dx, dz)
  local best, bs = 0, f(1e30)
  local px, pz = f(p[from].x), f(p[from].z)
  for i = 1, n do
    if i ~= from then
      local vx, vz = f(f(p[i].x) - px), f(f(p[i].z) - pz)
      local along, across = f(f(vx * dx) + f(vz * dz)), abs(f(f(vx * dz) - f(vz * dx)))
      if along >= F02 then
        local sc = f(along + f(F22 * across))
        if sc < bs then bs, best = sc, i end
      end
    end
  end
  return best
end

-- the turn

-- ev: what a tick did, for the view: moved, move, before (the state before the move), game_over, started
local function play_move(m, move, ev)
  if not R.is_legal(m.st, move) then error("tramontane: an illegal move reached the table") end
  local side = m.st.to_move
  if ev then
    ev.moved = true
    ev.move = move
    R.copy(ev.before, m.st)
  end
  if not bk_match.play(S.bm, move) then error("tramontane: the match refused a legal move") end
  take_state(m)
  if m.cpu[side + 1] >= 0 then m.cpu_moves = m.cpu_moves + 1 else m.human_moves = m.human_moves + 1 end
  m.has_last = 1
  m.last_move = move
  m.last_mover = side
  reset_turn(m)
  if R.terminal(m.st) then
    m.over_ticks = 0
    m.games = m.games + 1
    local w = m.st.result == R.WIN0 and 1 or m.st.result == R.WIN1 and 2 or 3
    m.wins[w] = m.wins[w] + 1
    if ev then ev.game_over = true end
  end
end

-- pick i (from 1) of p[1..n] is taken
local function take(m, p, n, i, ev)
  if i < 1 or i > n then return end
  if m.phase == PH_WIND then
    if p[i].move ~= MOVE_NONE then -- no sail: giving this wind up is the move
      play_move(m, p[i].move, ev)
      return
    end
    m.card = p[i].card
    m.phase = PH_SHIP
    m.cursor = 0
    return
  end
  if m.phase == PH_SHIP then
    m.from = p[i].cell
    m.phase = PH_TARGET
    m.cursor = 0
    return
  end
  play_move(m, p[i].move, ev)
end

-- the CPU's next press toward the move it wants: step the cursor through the picks (the shorter way round) and
-- confirm on the right one; WIND wants the move's wind, SHIP its ship, TARGET the move itself
local cpu_picks = {}
function cpu_next_press(m, move, out)
  local phase = m.phase
  if phase ~= PH_WIND and phase ~= PH_SHIP and phase ~= PH_TARGET then return false end
  local n, want = M.picks(m, cpu_picks), -1
  local act = S.act
  out.count = 1
  out.hold = 1
  local card, from = (move >> 8) & 0xff, (move >> 16) & 0xff
  -- a wrong wind or ship already taken (never by this driver, but a person's leftovers): step back
  if (phase ~= PH_WIND and m.card ~= card) or (phase == PH_TARGET and m.from ~= from) then
    out.a1 = act[A_BACK]
    return true
  end
  for i = 1, n do
    local p = cpu_picks[i]
    local hit
    if phase == PH_WIND then hit = p.card == card elseif phase == PH_SHIP then hit = p.cell == from else hit = p.move == move end
    if hit then want = i - 1 end
  end
  if want < 0 then error("tramontane: the CPU's move is not among the picks") end
  if want == m.cursor then
    out.a1 = act[A_CONFIRM]
  else
    local fwd = (want - m.cursor + n) % n
    out.a1 = act[fwd <= n - fwd and A_NEXT or A_PREV]
  end
  return true
end

local DIRX, DIRZ = { -1.0, 1.0, 0.0, 0.0 }, { 0.0, 0.0, -1.0, 1.0 }
local tick_picks = {}
local just = cw.action_just_pressed

function M.tick(m, act, ev)
  ev.moved, ev.move, ev.game_over, ev.started = false, 0, false, false
  for a = 0, A_COUNT - 1 do S.act[a] = act[a] end
  local phase = m.phase
  for side = 0, 1 do
    local c = S.cpu[side]
    if m.cpu[side + 1] >= 0 and c then
      local live = phase == PH_WIND or phase == PH_SHIP or phase == PH_TARGET
      cw.input_set_actions(side, live and bk_cpu.tick(c, S.bm, side) or c.none)
    end
  end
  if m.help ~= 0 then
    local closed = false
    for side = 0, 1 do
      if not closed and m.cpu[side + 1] < 0 then
        if just(side, act[A_CONFIRM]) or just(side, act[A_BACK]) or just(side, act[A_HELP]) or just(side, act[A_POINT]) then closed = true end
      end
    end
    if closed then
      m.help = 0
      return
    end
  end
  if m.phase == PH_OVER then
    m.over_ticks = m.over_ticks + 1
    local again = m.auto_rematch and m.over_ticks >= AUTO_REMATCH
    if m.over_ticks >= OVER_WAIT then
      for side = 0, 1 do
        if m.cpu[side + 1] < 0 and just(side, act[A_CONFIRM]) then again = true end
      end
    end
    if again then
      M.new_game(m)
      ev.started = true
    end
    return
  end
  local side = m.st.to_move
  local pl = side
  if m.help ~= 0 and m.cpu[side + 1] < 0 then return end -- a person reads the card; a CPU's turn goes on under it
  local other = side ~ 1
  if m.cpu[other + 1] < 0 and m.cpu[side + 1] < 0 then -- two people: the one waiting must not be heard
    for a = 0, A_COUNT - 1 do
      if a ~= A_HELP and just(other, act[a]) then m.stray = m.stray + 1 end
    end
  end
  if m.cpu[side + 1] < 0 and just(pl, act[A_HELP]) then
    m.help = 1
    return
  end
  local p = tick_picks
  local n = M.picks(m, p)
  if n == 0 then error("tramontane: a live turn with nothing to pick") end
  if m.cursor >= n then m.cursor = 0 end
  if just(pl, act[A_POINT]) then
    local i = M.point_pick(cw.action_strength(pl, act[A_POINT]))
    if i >= 0 and i < n then
      m.cursor = i
      take(m, p, n, i + 1, ev)
    end
    return
  end
  if just(pl, act[A_NEXT]) then m.cursor = (m.cursor + 1) % n end
  if just(pl, act[A_PREV]) then m.cursor = (m.cursor + n - 1) % n end
  for a = A_LEFT, A_DOWN do
    if just(pl, act[a]) then
      local j = nav(p, n, m.cursor + 1, DIRX[a + 1], DIRZ[a + 1])
      if j > 0 then m.cursor = j - 1 end
    end
  end
  if just(pl, act[A_BACK]) and (m.phase == PH_SHIP or m.phase == PH_TARGET) then
    -- one pick back, the cursor on what was picked
    local was_card, was_from = m.card, m.from
    if m.phase == PH_TARGET then
      m.phase = PH_SHIP
      m.from = -1
    else
      m.phase = PH_WIND
      m.card = -1
    end
    local k = M.picks(m, p)
    m.cursor = 0
    for i = 1, k do
      local hit
      if m.phase == PH_SHIP then hit = p[i].cell == was_from else hit = p[i].card == was_card end
      if hit then m.cursor = i - 1 end
    end
    return
  end
  if just(pl, act[A_CONFIRM]) then take(m, p, n, m.cursor + 1, ev) end
end

return M
