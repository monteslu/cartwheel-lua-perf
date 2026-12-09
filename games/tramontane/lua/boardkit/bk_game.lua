-- boardkit in Lua: a game's rules, as the kit and the engine's game-tree search take them (the C kit's bk_game.h).
--
-- The rules of a game are one table `g` of functions over a state, and the state is a Lua table the game makes:
--   g.players            1..4
--   g.new_state()        an empty state table (the kit copies into it)
--   g.copy(dst, src)     every field of src into dst (dst keeps its own sub-tables)
--   g.moves(s, out)      the legal moves of the seat to move into out[1..n], in a fixed order; returns n
--   g.apply(s, move)     plays a move (or a chance outcome) in place
--   g.undo(s, move)      optional: takes apply back exactly
--   g.turn(s)            who decides next: 0..players-1, or M.CHANCE
--   g.terminal(s)        true when the game is over
--   g.evaluate(s, sc)    every seat's value of the state into sc[1..players]
--   g.hash(s)            a 64-bit key of the state (whose turn it is included)
--   g.priority(s, move)  optional: move ordering for the search, higher first
--   g.outcomes(s, out, w) optional: the outcomes of a pending chance event into out[1..n] with weights w[1..n]
-- A move is a 64-bit integer the game packs (M.move_pack, M.move_field), exactly as the C kit packs it, so a move
-- means the same number in both.
--
-- The engine's search (cw.search_*) works on blocks of bytes it copies itself, and calls the rules with pointers to
-- them. A Lua state is a table, so M.search_game(g) gives the search a game whose `copy` keeps a state table for
-- every block the search owns: the search never reads the bytes (it has copy and hash from the game), it only tells
-- the game which block is which. The answer is the one the C rules give: the search sees the same moves, values,
-- keys and priorities in the same order.
local cw = cw
local M = {}

M.CHANCE = cw.SEARCH_CHANCE
M.MOVE_NONE = -1 -- UINT64_MAX as a Lua integer
M.MAX_MOVES = cw.SEARCH_MAX_MOVES
M.MAX_SEATS = cw.SEARCH_MAX_PLAYERS
M.WIN, M.LOSS = cw.SEARCH_WIN, cw.SEARCH_LOSS

-- up to eight 8-bit fields in a move (field 0 lowest), and one read back
function M.move_pack(f0, f1, f2, f3, f4, f5, f6, f7)
  return (f0 & 0xff) | (f1 & 0xff) << 8 | (f2 & 0xff) << 16 | (f3 & 0xff) << 24 | (f4 & 0xff) << 32 | (f5 & 0xff) << 40 |
         (f6 & 0xff) << 48 | (f7 & 0xff) << 56
end
function M.move_field(m, i) return (m >> (8 * i)) & 0xff end

function M.is_legal(g, s, move, scratch)
  if g.terminal(s) or g.turn(s) == M.CHANCE then return false end
  local n = g.moves(s, scratch)
  for i = 1, n do
    if scratch[i] == move then return true end
  end
  return false
end

-- a seed from two values (a match seed and a seat, a state hash): the engine's hash over both, as the C kit mixes them
function M.seed_mix(a, b) return cw.hash_bytes(string.pack("<i8i8", a, b), 0x6b6974) end

-- The game the engine's search takes, and begin(state): call begin with the state a search is about to start from.
-- cw.search_start's own argument is then any block: the search asks about it and copies from it through these
-- functions, and a block they have not seen before is that state.
function M.search_game(g)
  local poke = cw.poke
  local mirror, pool, root = {}, {}, nil
  local mv, wt, sc = {}, {}, {}
  for i = 1, g.players do sc[i] = 0 end
  local moves, apply, undo, turn, terminal, evaluate, hash, priority, outcomes, copy =
    g.moves, g.apply, g.undo, g.turn, g.terminal, g.evaluate, g.hash, g.priority, g.outcomes, g.copy
  local players = g.players
  local sg = {
    players = players,
    state_size = 8, -- a block is only a name for a state table
    copy = function(dst, src)
      local d = mirror[dst]
      if not d then
        local k = #pool
        if k > 0 then d, pool[k] = pool[k], nil else d = g.new_state() end
        mirror[dst] = d
      end
      copy(d, mirror[src] or root)
    end,
    moves = function(p, out, cap)
      local n = moves(mirror[p] or root, mv)
      if n > cap then error("bk_game: more moves than the search takes") end
      poke(out, "i64", 0, mv, n)
      return n
    end,
    apply = function(p, m) apply(mirror[p] or root, m) end,
    turn = function(p) return turn(mirror[p] or root) end,
    terminal = function(p) return terminal(mirror[p] or root) end,
    evaluate = function(p, score)
      evaluate(mirror[p] or root, sc)
      poke(score, "f32", 0, sc, players)
    end,
    hash = function(p) return hash(mirror[p] or root) end,
  }
  if undo then sg.undo = function(p, m) undo(mirror[p] or root, m) end end
  if priority then sg.priority = function(p, m) return priority(mirror[p] or root, m) end end
  if outcomes then
    sg.outcomes = function(p, out, weight, cap)
      local n = outcomes(mirror[p] or root, mv, wt)
      if n > cap then error("bk_game: more outcomes than the search takes") end
      poke(out, "i64", 0, mv, n)
      poke(weight, "u32", 0, wt, n)
      return n
    end
  end
  local function begin(state)
    for k, v in pairs(mirror) do -- the last search's blocks are gone with it: their tables are used again
      pool[#pool + 1] = v
      mirror[k] = nil
    end
    root = state
  end
  return sg, begin
end

return M
