-- Crawler in Lua: maze.c and maze.h, the .cwmaze parser (the format is described in ../c/src/maze.h).
--
-- The maze table (C's `maze`), as state.lua lays a struct out:
--   m.floor, m.theme, m.w, m.h, m.seed                      integers (theme: st.MZ_THEME_*)
--   m.t[y * MZ_MAX + x], m.tgroup[y * MZ_MAX + x]           flat, every one of the MZ_MAX * MZ_MAX cells present
--                                                           (t is T_VOID outside the floor, tgroup 0)
--   m.nstart, m.nexit, m.nspawn, m.nmon, m.nitem, m.ntele, m.ntrap, m.nprop, m.nlight, m.nambush
--   m.start[i][0..1]   x, y            m.exit[i][0..2]   x, y, skip        m.tele[i][0..1]   x, y
--   m.trap[i][0..2]    x, y, group     m.ambush[i][0..4] x, y, kind, strength, count
--   m.spawn[i], m.mon[i]   { x =, y =, kind =, str = }
--   m.item[i]              { x =, y =, kind =, arg = }           kind st.IT_*, arg an elixir's or a charm's kind
--   m.prop[i]              { x =, y =, kind =, frame =, side = } kind 0 decor, 1 torch
--   m.light[i]             { x =, y =, h =, r =, g =, b =, energy =, range = }   the floats rounded to 32 bits
-- Every array counts from 0 and holds only the records the file has (0 .. n - 1); the bytes are C's uint8_t (0..255).
--
--   maze.parse(text, kind_by_name) -> m, or nil and the message      maze_parse
--   maze.load(floor [, kind_by_name]) -> m, or nil (logged)          maze_load (kind_by_name: sim.kind_by_name when
--                                                                    left out, as every caller in the C passes)
--   maze.path(floor), maze.bake_path(floor) -> string                maze_path, maze_bake_path
--   maze.count() -> integer                                          maze_count
--   maze.bake_hash(text) -> 16 hex digits                            maze_bake_hash (C gives the uint64)
--   maze.wx(m, tx), maze.wz(m, ty), maze.tx(m, x), maze.ty(m, z), maze.in_(m, x, y), maze.solid_kind(t)   the mz_ inlines
--   maze.THEME_ID[0..5]                                              MZ_THEME_ID
local cw = cw
local st = require "state"

local f = math.fround
local MZ_MAX, MZ_TILE = st.MZ_MAX, st.MZ_TILE
local MZ_MAXSPAWN, MZ_MAXITEM, MZ_MAXPROP, MZ_MAXLIGHT, MZ_MAXMON = st.MZ_MAXSPAWN, st.MZ_MAXITEM, st.MZ_MAXPROP, st.MZ_MAXLIGHT, st.MZ_MAXMON
local MZ_MAXEXIT, MZ_MAXTELE, MZ_MAXTRAP, MZ_MAXAMBUSH = st.MZ_MAXEXIT, st.MZ_MAXTELE, st.MZ_MAXTRAP, st.MZ_MAXAMBUSH
local MZ_THEMES, IT_KINDS, EL_KINDS, IT_ELIXIR, IT_CHARM = st.MZ_THEMES, st.IT_KINDS, st.EL_KINDS, st.IT_ELIXIR, st.IT_CHARM
local T_FLOOR, T_WALL, T_DOOR, T_BREAK, T_TRAPWALL, T_VOID = st.T_FLOOR, st.T_WALL, st.T_DOOR, st.T_BREAK, st.T_TRAPWALL, st.T_VOID

local M = {}

local THEME_ID = { [0] = "crypt", "sewer", "foundry", "grotto", "cathedral", "abyss" }
M.THEME_ID = THEME_ID

local ITEM_NAME = { [0] = "key", "potion", "gold", "cup", "chest", "chest_trap", "food_roast", "food_bread", "food_flagon", "food_plate", "elixir", "charm" }
local ELIXIR_NAME = { [0] = "armor", "shot", "speedshot", "magic", "melee", "speed" }

-- the mz_ inlines
local function wx(m, tx) return f(f(f(tx - f(m.w * 0.5)) + 0.5) * MZ_TILE) end
local function wz(m, ty) return f(f(f(ty - f(m.h * 0.5)) + 0.5) * MZ_TILE) end
-- (int)(...) - 1000: the cast truncates toward zero
local function tx(m, x)
  local v = f(f(f(x / MZ_TILE) + f(m.w * 0.5)) + 1000.0)
  if v >= 0 then return (v // 1 | 0) - 1000 end
  return -((-v) // 1 | 0) - 1000
end
local function ty(m, z)
  local v = f(f(f(z / MZ_TILE) + f(m.h * 0.5)) + 1000.0)
  if v >= 0 then return (v // 1 | 0) - 1000 end
  return -((-v) // 1 | 0) - 1000
end
local function in_(m, x, y) return x >= 0 and y >= 0 and x < m.w and y < m.h end
M.wx, M.wz, M.tx, M.ty, M.in_ = wx, wz, tx, ty, in_
function M.solid_kind(t) return t ~= T_FLOOR end

-- atoi: the leading integer of a string (after spaces), 0 when there is none
local function atoi(s)
  local d = s and s:match("^%s*([+-]?%d+)")
  return d and math.tointeger(tonumber(d)) or 0
end
-- sscanf's %d on one word: an integer, or nil when the word does not start with one
local function int(s)
  local d = s and s:match("^([+-]?%d+)")
  return d and math.tointeger(tonumber(d)) or nil
end
-- sscanf's %f on one word, as the float it is stored in
local function flt(s)
  local d = s and tonumber(s)
  return d and f(d) or nil
end

-- one line of the text from position p (no newline), trimmed of trailing spaces, tabs and a CR, cut to 255
-- characters as C's buffer; returns the line and the next line's position
local function line(text, p)
  local e = text:find("\n", p, true)
  local s
  if e then s = text:sub(p, e - 1); p = e + 1 else s = text:sub(p); p = #text + 1 end
  if #s > 255 then s = s:sub(1, 255) end
  s = s:gsub("[ \r\t]+$", "")
  return s, p
end

local function item_by_name(s)
  if s:sub(1, 7) == "elixir_" then
    local n = s:sub(8)
    for k = 0, EL_KINDS - 1 do if n == ELIXIR_NAME[k] then return IT_ELIXIR, k end end
    return -1, 0
  end
  if s:sub(1, 6) == "charm_" then
    local k = atoi(s:sub(7))
    if k < 0 or k > 15 then return -1, 0 end
    return IT_CHARM, k
  end
  for k = 0, IT_KINDS - 1 do
    if k ~= IT_ELIXIR and k ~= IT_CHARM and s == ITEM_NAME[k] then return k, 0 end
  end
  return -1, 0
end

local TILE_OF = { ["#"] = T_WALL, ["."] = T_FLOOR, D = T_DOOR, B = T_BREAK, T = T_TRAPWALL, [" "] = T_VOID }
local SIDE_OF = { n = 0, e = 1, s = 2, w = 3 }

local function fail(...) return nil, string.format(...) end

function M.parse(text, kind_by_name)
  local m = { floor = 0, theme = -1, w = 0, h = 0, seed = 0, t = {}, tgroup = {},
    nstart = 0, nexit = 0, nspawn = 0, nmon = 0, nitem = 0, ntele = 0, ntrap = 0, nprop = 0, nlight = 0, nambush = 0,
    ambush = {}, start = {}, exit = {}, spawn = {}, mon = {}, item = {}, tele = {}, trap = {}, prop = {}, light = {} }
  local t, tgroup = m.t, m.tgroup
  for i = 0, MZ_MAX * MZ_MAX - 1 do t[i] = T_VOID; tgroup[i] = 0 end
  local p, n = 1, #text
  local z = text:find("\0", 1, true) -- C's text ends at its first zero byte
  if z then n = z - 1; text = text:sub(1, n) end
  local ln_no = 0
  local header, sized, gridded = false, false, false
  local w = {}
  while p <= n do
    local ln
    ln, p = line(text, p)
    ln_no = ln_no + 1
    if ln ~= "" and ln:sub(1, 1) ~= "#" then
      local nw = 0
      for word in ln:gmatch("%S+") do nw = nw + 1; w[nw] = word end
      for i = nw + 1, 8 do w[i] = nil end
      local w0 = w[1] or ""
      if #w0 > 31 then w0 = w0:sub(1, 31) end
      local w1 = w[4]
      if not header then
        if w0 ~= "crawler-maze" then return fail("line %d: not a crawler floor (no crawler-maze header)", ln_no) end
        header = true
      elseif w0 == "floor" then m.floor = atoi(ln:sub(7))
      elseif w0 == "seed" then m.seed = (math.tointeger(tonumber(ln:sub(6):match("^%s*(%d+)") or "0")) or 0) & 0xffffffff
      elseif w0 == "theme" then
        local name = w[2] or ""
        for k = 0, MZ_THEMES - 1 do if name == THEME_ID[k] then m.theme = k end end
        if m.theme < 0 then return fail("line %d: unknown theme %s", ln_no, name) end
      elseif w0 == "size" then
        local a, b = int(w[2]), int(w[3])
        if not a or not b or a < 4 or b < 4 or a > MZ_MAX or b > MZ_MAX then return fail("line %d: bad size", ln_no) end
        m.w = a; m.h = b; sized = true
      elseif w0 == "grid" then
        if not sized then return fail("line %d: grid before size", ln_no) end
        for y = 0, m.h - 1 do
          if p > n then return fail("the grid ends at row %d of %d", y, m.h) end
          ln, p = line(text, p)
          ln_no = ln_no + 1
          if #ln > m.w then return fail("line %d: grid row %d is %d wide, not %d", ln_no, y, #ln, m.w) end
          for x = 0, m.w - 1 do
            local ch = x < #ln and ln:sub(x + 1, x + 1) or " "
            local tk = TILE_OF[ch]
            if not tk then return fail("line %d: unknown tile '%s'", ln_no, ch) end
            t[y * MZ_MAX + x] = tk
          end
        end
        ln, p = line(text, p)
        ln_no = ln_no + 1
        if ln ~= "end" then return fail("line %d: the grid must close with end", ln_no) end
        gridded = true
      elseif w0 == "start" then
        local a, b = int(w[2]), int(w[3])
        if not a or not b or m.nstart >= 4 then return fail("line %d: bad start", ln_no) end
        m.start[m.nstart] = { [0] = a & 255, b & 255 }; m.nstart = m.nstart + 1
      elseif w0 == "exit" then
        local a, b, c = int(w[2]), int(w[3]), int(w[4])
        if not a or not b or not c or m.nexit >= MZ_MAXEXIT or c < 1 then return fail("line %d: bad exit", ln_no) end
        m.exit[m.nexit] = { [0] = a & 255, b & 255, c & 255 }; m.nexit = m.nexit + 1
      elseif w0 == "spawner" or w0 == "monster" then
        local sp = w0 == "spawner"
        local a, b, c = int(w[2]), int(w[3]), int(w[5])
        if not a or not b or not w1 or not c or c < 1 or c > 3 then return fail("line %d: bad %s", ln_no, w0) end
        local k = kind_by_name and kind_by_name(w1) or 0
        if k < 0 then return fail("line %d: unknown monster %s", ln_no, w1) end
        if sp and m.nspawn >= MZ_MAXSPAWN or not sp and m.nmon >= MZ_MAXMON then return fail("line %d: too many %ss", ln_no, w0) end
        local s = { x = a & 255, y = b & 255, kind = k & 255, str = c & 255 }
        if sp then m.spawn[m.nspawn] = s; m.nspawn = m.nspawn + 1
        else m.mon[m.nmon] = s; m.nmon = m.nmon + 1 end
      elseif w0 == "item" then
        local a, b = int(w[2]), int(w[3])
        if not a or not b or not w1 or m.nitem >= MZ_MAXITEM then return fail("line %d: bad item", ln_no) end
        local k, arg = item_by_name(w1)
        if k < 0 then return fail("line %d: unknown item %s", ln_no, w1) end
        m.item[m.nitem] = { x = a & 255, y = b & 255, kind = k, arg = arg }; m.nitem = m.nitem + 1
      elseif w0 == "teleport" then
        local a, b = int(w[2]), int(w[3])
        if not a or not b or m.ntele >= MZ_MAXTELE then return fail("line %d: bad teleport", ln_no) end
        m.tele[m.ntele] = { [0] = a & 255, b & 255 }; m.ntele = m.ntele + 1
      elseif w0 == "trap" then
        local a, b, c = int(w[2]), int(w[3]), int(w[4])
        if not a or not b or not c or m.ntrap >= MZ_MAXTRAP then return fail("line %d: bad trap", ln_no) end
        m.trap[m.ntrap] = { [0] = a & 255, b & 255, c & 255 }; m.ntrap = m.ntrap + 1
      elseif w0 == "ambush" then
        local a, b, c, e2 = int(w[2]), int(w[3]), int(w[5]), int(w[6])
        if not a or not b or not w1 or not c or not e2 or m.nambush >= MZ_MAXAMBUSH or c < 1 or c > 3 or e2 < 1 or e2 > 60 then
          return fail("line %d: bad ambush", ln_no)
        end
        local k = kind_by_name and kind_by_name(w1) or 0
        if k < 0 then return fail("line %d: unknown monster %s", ln_no, w1) end
        m.ambush[m.nambush] = { [0] = a & 255, b & 255, k & 255, c & 255, e2 & 255 }; m.nambush = m.nambush + 1
      elseif w0 == "trapwall" then
        local a, b, c = int(w[2]), int(w[3]), int(w[4])
        if not a or not b or not c or not gridded or not in_(m, a, b) then return fail("line %d: bad trapwall", ln_no) end
        tgroup[b * MZ_MAX + a] = c & 255
      elseif w0 == "prop" then
        local a, b, c, w2 = int(w[2]), int(w[3]), int(w[5]), w[6]
        if not a or not b or not w1 or not c or not w2 or m.nprop >= MZ_MAXPROP then return fail("line %d: bad prop", ln_no) end
        local kind = w1 == "decor" and 0 or w1 == "torch" and 1 or -1
        if kind < 0 then return fail("line %d: unknown prop %s", ln_no, w1) end
        local side = SIDE_OF[w2:sub(1, 1)] or atoi(w2) & 3
        m.prop[m.nprop] = { x = a & 255, y = b & 255, kind = kind, frame = c & 255, side = side }; m.nprop = m.nprop + 1
      elseif w0 == "light" then
        local a, b = int(w[2]), int(w[3])
        local lh, lr, lg, lb, le, lrange = flt(w[4]), flt(w[5]), flt(w[6]), flt(w[7]), flt(w[8]), flt(w[9])
        if not a or not b or not lh or not lr or not lg or not lb or not le or not lrange or m.nlight >= MZ_MAXLIGHT then
          return fail("line %d: bad light", ln_no)
        end
        m.light[m.nlight] = { x = a & 255, y = b & 255, h = lh, r = lr, g = lg, b = lb, energy = le, range = lrange }; m.nlight = m.nlight + 1
      elseif w0 == "name" then
        -- a hand-drawn floor's working name: not shown
      else
        return fail("line %d: unknown record %s", ln_no, w0)
      end
    end
  end
  if not header then return fail("empty file") end
  if m.theme < 0 then return fail("no theme") end
  if not gridded then return fail("no grid") end
  if m.nstart == 0 then return fail("no start") end
  if m.nexit == 0 then return fail("no exit") end
  -- every position must be on the grid
  for i = 0, m.nstart - 1 do if not in_(m, m.start[i][0], m.start[i][1]) then return fail("%s at %d %d is off the grid", "a start", m.start[i][0], m.start[i][1]) end end
  for i = 0, m.nexit - 1 do if not in_(m, m.exit[i][0], m.exit[i][1]) then return fail("%s at %d %d is off the grid", "an exit", m.exit[i][0], m.exit[i][1]) end end
  for i = 0, m.nspawn - 1 do if not in_(m, m.spawn[i].x, m.spawn[i].y) then return fail("%s at %d %d is off the grid", "a spawner", m.spawn[i].x, m.spawn[i].y) end end
  for i = 0, m.nmon - 1 do if not in_(m, m.mon[i].x, m.mon[i].y) then return fail("%s at %d %d is off the grid", "a monster", m.mon[i].x, m.mon[i].y) end end
  for i = 0, m.nitem - 1 do if not in_(m, m.item[i].x, m.item[i].y) then return fail("%s at %d %d is off the grid", "an item", m.item[i].x, m.item[i].y) end end
  for i = 0, m.ntele - 1 do if not in_(m, m.tele[i][0], m.tele[i][1]) then return fail("%s at %d %d is off the grid", "a teleporter", m.tele[i][0], m.tele[i][1]) end end
  for i = 0, m.ntrap - 1 do if not in_(m, m.trap[i][0], m.trap[i][1]) then return fail("%s at %d %d is off the grid", "a trap", m.trap[i][0], m.trap[i][1]) end end
  for i = 0, m.nprop - 1 do if not in_(m, m.prop[i].x, m.prop[i].y) then return fail("%s at %d %d is off the grid", "a prop", m.prop[i].x, m.prop[i].y) end end
  for i = 0, m.nlight - 1 do if not in_(m, m.light[i].x, m.light[i].y) then return fail("%s at %d %d is off the grid", "a light", m.light[i].x, m.light[i].y) end end
  for i = 0, m.nambush - 1 do if not in_(m, m.ambush[i][0], m.ambush[i][1]) then return fail("%s at %d %d is off the grid", "an ambush", m.ambush[i][0], m.ambush[i][1]) end end
  return m
end

function M.path(floor) return string.format("levels/%03d.cwmaze", floor) end
function M.bake_path(floor) return string.format("lightmaps/%03d.cwlm", floor) end

-- a file of the cart as a string, or nil
local function read(path)
  local buf, len = cw.vfs_read(path)
  if not buf then return nil end
  -- (not freed: the block is malloc'd, and cw.free is cw_free, which frees from a wrong address for such a block and
  -- breaks the heap; a floor's text is a few kB a floor; see mazebuild.lua's read)
  return len > 0 and cw.bytes(buf, len) or ""
end

function M.load(floor, kind_by_name)
  if kind_by_name == nil then kind_by_name = require("sim").kind_by_name end
  local path = M.path(floor)
  local text = read(path)
  if not text then
    cw.error("crawler: cannot read " .. path)
    return nil
  end
  local m, err = M.parse(text, kind_by_name)
  if not m then cw.error("crawler: " .. path .. ": " .. err) end
  return m
end

function M.count()
  local text = read("levels/count.txt")
  if not text then return 0 end
  return atoi(text:sub(1, 15))
end

-- the hash of what a floor's bake depends on (FNV-1a 64 over its theme, size, grid, prop and light lines), as the
-- 16 hex digits the bake tool writes beside the .cwlm
function M.bake_hash(text)
  local h = 0xcbf29ce484222325
  local p, n = 1, #text
  local grid, rows, hgt = false, 0, 0
  local function mix(s)
    for i = 1, #s do h = (h ~ s:byte(i)) * 0x100000001b3 end
    h = (h ~ 10) * 0x100000001b3
  end
  while p <= n do
    local ln
    ln, p = line(text, p)
    local s = ln:gsub("^[ \t]+", "")
    if grid then
      if s == "end" then grid = false
      else
        rows = rows + 1
        if rows <= hgt then mix(ln) end -- grid rows keep their leading spaces (void tiles)
      end
    elseif s == "grid" then grid = true
    else
      local take = false
      if s:sub(1, 5) == "size " then
        local _, b = s:sub(6):match("^%s*([+-]?%d+)%s+([+-]?%d+)")
        if b then hgt = math.tointeger(tonumber(b)) end
        take = true
      end
      if s:sub(1, 6) == "theme " or s:sub(1, 5) == "prop " or s:sub(1, 6) == "light " then take = true end
      if take then mix(s) end
    end
  end
  return string.format("%016x", h)
end

return M
