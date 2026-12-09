-- boardkit in Lua: three.c geometry from Lua tables. cw.t3_attribute_new takes its data as bytes (the engine copies
-- them), so a table of numbers is packed into a string first, a few hundred numbers at a time.
local cw = cw
local M = {}
local CHUNK = 240
local fmts = {}
local function fmt(kind, k)
  local key = kind .. k
  local f = fmts[key]
  if not f then
    f = "<" .. string.rep(kind, k)
    fmts[key] = f
  end
  return f
end
local function pack(kind, t, n)
  local parts = {}
  for i = 1, n, CHUNK do
    local k = math.min(CHUNK, n - i + 1)
    parts[#parts + 1] = string.pack(fmt(kind, k), table.unpack(t, i, i + k - 1))
  end
  return table.concat(parts)
end

-- a float attribute of `count` items of `item_size` numbers each, from t[1 .. count * item_size]
function M.attribute_f32(t, count, item_size) return cw.t3_attribute_new(cw.T3_FLOAT32, pack("f", t, count * item_size), count, item_size) end
-- an index of n 32-bit integers, from t[1 .. n]
function M.index_u32(t, n) return cw.t3_attribute_new(cw.T3_UINT32, pack("I4", t, n), n, 1) end

return M
