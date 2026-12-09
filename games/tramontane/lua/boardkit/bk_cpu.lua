-- boardkit in Lua: CPU seats (the C kit's bk_cpu.h and bk_cpu.c).
--
-- A CPU thinks with the engine's game-tree search (cw.search_*) over ticks, then enters its move by pressing the
-- same actions a person's pad does, one press at a time. The game hands the presses to the engine with
-- cw.input_set_actions(seat, ...) in fixed_update, before its rules read input, so the rules never know a seat is a
-- CPU and the input recording, a replay and the input hash carry its moves.
--
--   -- init: one CPU per CPU seat
--   cpu[s] = bk_cpu.new(RULES, { level = lv, next_press = enter_move })
--   -- fixed_update, before the rules read input:
--   cw.input_set_actions(s, bk_cpu.tick(cpu[s], match, s))   -- every tick, also with nothing pressed
--
-- next_press(state, move, seat, press) is the game's: it fills press.a1 (and press.a2 with press.count = 2 for a
-- diagonal) with the next action that brings the move closer and returns true, or returns false when there is
-- nothing to press now. The driver presses until the match log moves (the rules took a decision), then thinks
-- again. A CPU that presses MAX_PRESSES times without the move landing is a bug: it stops the game.
--
-- The search runs the rules' Lua functions through boardkit/bk_game.lua's search_game: the same moves, values and
-- keys the C rules give, so the same seed finds the same move after the same number of ticks.
local cw = cw
local bk = require "boardkit.bk_game"
local bk_match = require "boardkit.bk_match"

local M = {}
M.MAX_PRESSES = 400
local IDLE, THINK, PRESS = 0, 1, 2
local THINK_TICKS, GAP = { 45, 30, 24 }, { 10, 7, 5 }

-- one search game a rules table (its callbacks are the same for every seat and every decision)
local games = setmetatable({}, { __mode = "k" })
local function search_game(g)
  local e = games[g]
  if not e then
    local sg, begin = bk.search_game(g)
    e = { sg = sg, begin = begin, root = cw.buffer(8) } -- root: the block cw.search_start is told to copy from
    games[g] = e
  end
  return e
end

-- d: level (0 Easy, 1 Normal, 2 Hard), kind (cw.SEARCH_MINIMAX by default), options (cw.search_level_options(level,
-- kind) when left out), units_per_tick (4000), think_ticks, press_gap, seed, next_press
function M.new(g, d)
  if not d or not d.next_press then error("bk_cpu.new: a CPU needs next_press (how it enters a move with the pad's actions)") end
  local lv = d.level or 0
  lv = lv < 0 and 0 or lv > 2 and 2 or lv
  local c = {
    g = g, sgame = search_game(g),
    o = d.options or cw.search_level_options(lv, d.kind or cw.SEARCH_MINIMAX),
    units_per_tick = d.units_per_tick and d.units_per_tick > 0 and d.units_per_tick or 4000,
    think_ticks = d.think_ticks and d.think_ticks > 0 and d.think_ticks or THINK_TICKS[lv + 1],
    press_gap = d.press_gap and d.press_gap > 0 and d.press_gap or GAP[lv + 1],
    seed = d.seed or 0, next_press = d.next_press,
    phase = IDLE, ticks = 0, gap = 0, presses = 0, log_at = 0, move = bk.MOVE_NONE, stats = nil,
    press = { a1 = 0, a2 = 0, count = 0, hold = 0 },
    -- the actions handed to the engine: none, one or two, in tables kept and used again
    v1 = { action = 0, strength = 1 }, v2 = { action = 0, strength = 1 },
  }
  c.none, c.one, c.two = {}, { c.v1 }, { c.v1, c.v2 }
  c.search = cw.search_new(c.sgame.sg, c.o)
  if not c.search then error("bk_cpu.new: cw.search_new refused the game (a required function missing)") end
  return c
end

function M.free(c)
  if not c or not c.search then return end
  cw.search_free(c.search)
  c.search = nil
end

function M.intent(c) return c.phase == PRESS and c.move or bk.MOVE_NONE end
function M.thinking(c) return c.phase == THINK end
function M.last_stats(c) return c.stats end

local function pressed(c)
  local p = c.press
  c.v1.action = p.a1
  if p.count > 1 then
    c.v2.action = p.a2
    return c.two
  end
  return p.count > 0 and c.one or c.none
end

-- This tick's actions for the seat (a table for cw.input_set_actions): think, then press. Call it every tick for
-- every CPU seat, its turn or not (off its turn it presses nothing and forgets any plan).
function M.tick(c, m, seat)
  if bk_match.over(m) or bk_match.turn(m) ~= seat then
    c.phase = IDLE
    return c.none
  end
  if c.phase == PRESS and bk_match.log_next(m) ~= c.log_at then c.phase = IDLE end -- the move landed
  if c.phase == IDLE then
    c.o.seed = bk.seed_mix(c.seed ~ seat, bk_match.hash(m))
    cw.search_free(c.search) -- the seed is per decision: a new search with it
    c.sgame.begin(bk_match.state(m))
    c.search = cw.search_new(c.sgame.sg, c.o)
    if not cw.search_start(c.search, c.sgame.root) then error("bk_cpu: the search refused the seat's own turn (terminal or chance)") end
    c.phase = THINK
    c.ticks = 0
    c.move = bk.MOVE_NONE
  end
  if c.phase == THINK then
    c.ticks = c.ticks + 1
    local done = cw.search_step(c.search, 0, c.units_per_tick)
    if not done or c.ticks < c.think_ticks then return c.none end
    local ok, move = cw.search_result(c.search)
    if not ok then error("bk_cpu: the search said done without a result") end
    c.move = move
    c.stats = cw.search_get_stats(c.search)
    c.phase = PRESS
    c.log_at = bk_match.log_next(m)
    c.presses = 0
    c.gap = 0
    c.press.hold = 0
  end
  -- pressing
  local p = c.press
  if p.hold > 0 then
    p.hold = p.hold - 1
    if p.hold == 0 then c.gap = c.press_gap end
    return pressed(c)
  end
  if c.gap > 0 then
    c.gap = c.gap - 1
    return c.none
  end
  p.a1, p.a2, p.count, p.hold = 0, 0, 0, 0
  if not c.next_press(bk_match.state(m), c.move, seat, p) then return c.none end
  c.presses = c.presses + 1
  if c.presses > M.MAX_PRESSES then
    error(string.format("bk_cpu: seat %d pressed %d times and move 0x%x never landed (next_press or the rules are wrong)", seat, M.MAX_PRESSES, c.move))
  end
  if p.hold < 1 then p.hold = 1 end
  p.hold = p.hold - 1
  if p.hold == 0 then c.gap = c.press_gap end
  return pressed(c)
end

return M
