-- boardkit in Lua: the match sequencer (the C kit's bk_match.h and bk_match.c).
--
-- Holds the state of a match of a game (boardkit/bk_game.lua), plays moves, resolves chance with the match's own
-- seeded rng, keeps snapshots for undo and a log of what happened for the view.
--
-- Undo: a person may take back their own decisions within their current turn (consecutive decisions of one seat),
-- never past a chance event and never into another seat's turn. CPUs never undo.
--
-- Determinism: the match is a pure function of (initial state, chance seed, moves played). The rng is the engine's
-- (cw.rng_*), seeded as the C kit seeds it, so the same seed deals the same cards.
--
--   local m = bk_match.new(RULES, initial, seed)   -- resolves any opening chance
--   while not bk_match.over(m) do local seat = bk_match.turn(m) ... bk_match.play(m, move) end
local cw = cw
local bk = require "boardkit.bk_game"

local M = {}
local UNDO_MAX, LOG = 64, 256
M.UNDO_MAX, M.LOG = UNDO_MAX, LOG
M.LOG_MOVE, M.LOG_CHANCE, M.LOG_UNDO = 0, 1, 2

-- the engine's rng is four 32-bit words: one copied into another
local function rng_copy(dst, src)
  for i = 0, 3 do cw.poke(dst, "u32", i, cw.peek(src, "u32", i)) end
end

local function log_add(m, kind, seat, mv)
  local e = m.log[m.log_next % LOG + 1]
  e.kind, e.seat, e.move, e.hash, e.index = kind, seat, mv, m.g.hash(m.state), m.log_next
  m.log_next = m.log_next + 1
end

-- resolve chance, one event at a time (each logged); a chance event ends the undo chain
local function settle(m)
  local g, s = m.g, m.state
  while not g.terminal(s) and g.turn(s) == bk.CHANCE do
    if not g.outcomes then error("bk_match: a chance node, and the game gives no outcomes()") end
    local out, w = m.out, m.weight
    local k = g.outcomes(s, out, w)
    local sum = 0
    for i = 1, k do sum = sum + w[i] end
    if k <= 0 or sum == 0 then error("bk_match: outcomes() listed nothing with weight at a chance node") end
    local r = cw.rng_u32(m.rng) % sum
    local pick = k
    for i = 1, k do
      if r < w[i] then pick = i break end
      r = r - w[i]
    end
    local code = out[pick]
    g.apply(s, code)
    m.nsnap = 0
    log_add(m, M.LOG_CHANCE, bk.CHANCE, code)
  end
end

-- A match from `initial` (copied); chance is resolved with an rng seeded by `chance_seed`.
function M.new(g, initial, chance_seed)
  if not g or not g.moves or not g.apply or not g.turn or not g.terminal or not g.new_state then
    error("bk_match.new: the game lacks a required function")
  end
  local m = { g = g, state = g.new_state(), rng = cw.new("cw_rng"), snap = {}, snap_rng = {}, nsnap = 0, snap_seat = -1, played = 0,
              log = {}, log_next = 0, out = {}, weight = {}, scratch = {} }
  for i = 1, LOG do m.log[i] = { kind = 0, seat = 0, move = 0, hash = 0, index = 0 } end
  g.copy(m.state, initial)
  cw.rng_seed(m.rng, chance_seed)
  settle(m)
  return m
end

function M.state(m) return m.state end
function M.over(m) return m.g.terminal(m.state) end
function M.turn(m) return m.g.terminal(m.state) and -1 or m.g.turn(m.state) end
function M.hash(m) return m.g.hash(m.state) end
function M.moves_played(m) return m.played end

function M.moves(m, out)
  if M.over(m) then return 0 end
  return m.g.moves(m.state, out)
end

-- Play a decision of the seat to move. False (nothing changes) when it is not legal. Chance that follows is resolved
-- at once.
function M.play(m, move)
  local g, s = m.g, m.state
  if not bk.is_legal(g, s, move, m.scratch) then return false end
  local seat = g.turn(s)
  if seat ~= m.snap_seat then m.nsnap, m.snap_seat = 0, seat end
  if m.nsnap == UNDO_MAX then -- drop the oldest
    local first, first_rng = table.remove(m.snap, 1), table.remove(m.snap_rng, 1)
    m.snap[UNDO_MAX], m.snap_rng[UNDO_MAX] = first, first_rng
    m.nsnap = m.nsnap - 1
  end
  local k = m.nsnap + 1
  if not m.snap[k] then m.snap[k], m.snap_rng[k] = g.new_state(), cw.new("cw_rng") end
  g.copy(m.snap[k], s)
  rng_copy(m.snap_rng[k], m.rng)
  m.nsnap = k
  g.apply(s, move)
  m.played = m.played + 1
  log_add(m, M.LOG_MOVE, seat, move)
  -- the turn passed: the old seat's decisions are final
  if g.terminal(s) or g.turn(s) ~= seat then m.nsnap = 0 end
  settle(m)
  return true
end

function M.can_undo(m)
  return m.nsnap > 0 and not M.over(m) and m.g.turn(m.state) == m.snap_seat
end

-- Take back the last decision of the seat to move (within its turn). False when not allowed.
function M.undo(m)
  if not M.can_undo(m) then return false end
  m.g.copy(m.state, m.snap[m.nsnap])
  rng_copy(m.rng, m.snap_rng[m.nsnap])
  m.nsnap = m.nsnap - 1
  m.played = m.played - 1
  log_add(m, M.LOG_UNDO, m.snap_seat, 0)
  return true
end

function M.seal(m) m.nsnap = 0 end
function M.log_next(m) return m.log_next end

-- The log: the entries with index >= since, oldest first, into out[1..n]; returns n.
function M.log(m, since, out)
  local first = m.log_next - LOG
  if first < 0 then first = 0 end
  if since < first then since = first end
  local n = 0
  for i = since, m.log_next - 1 do
    n = n + 1
    out[n] = m.log[i % LOG + 1]
  end
  return n
end

return M
