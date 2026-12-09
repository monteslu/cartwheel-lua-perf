-- The `grounding` debug command: does anything float? Game-agnostic: copy this file into any cartwheel 3D Lua
-- game and require it in init. tests/grounding.mjs sends the command to the cart under romdev.
--
-- A "thing" is each child of the scene's root node that is a body or an area (a tree, a crate, a player, a
-- pickup: everything under it is one thing), each mesh under any other child (a plain Node3D holding a model of
-- many pieces, such as the level's dressing: each piece is judged alone, reported as its "instance" number), and
-- each instance of an instanced mesh. Its box is the world bounding box of every visible mesh under it. A thing
-- stands when the bottom of its box
--   - is within `tol` of the lowest bottom in the level (the ground), or
--   - touches another thing: some other box overlaps its footprint (by more than 2 cm each way) and spans its
--     bottom height, within `tol`.
-- Everything else floats. Exempt a thing on purpose (a bird, a cloud, a lamp fixed to a wall) by putting its node
-- in the group "airborne".
--
-- Reply: {"things":N,"floating":K,"max_gap":metres,"list":[{"path","gap"},...],"standing":["path",...]}
-- (`grounding [tol] [path]`, tol default 0.03 m; with a path, also "on": what that thing stands on, and "gap").
-- The test's control lifts one standing thing 0.5 m with the `set` command and this must then report it.
local cw = cw
local fround, huge, fmt = math.fround, math.huge, string.format
local MAX_THINGS = 2048
local FLT_MAX = 3.4028234663852886e38
local T, nt = {}, 0
-- cw.node_path gives the C return value (the length) and then the path
local function node_path(n, from)
  local _, path = cw.node_path(n, from)
  return path
end

local function add(minx, miny, minz, maxx, maxy, maxz, node, inst)
  if nt >= MAX_THINGS then return end
  nt = nt + 1
  local t = T[nt]
  if not t then t = {}; T[nt] = t end
  t.minx, t.miny, t.minz, t.maxx, t.maxy, t.maxz, t.n, t.inst = minx, miny, minz, maxx, maxy, maxz, node, inst
end

-- the 8 corners of a local box through a column-major matrix: the world box they span, grown from the box given
local function grow_box(bx0, by0, bz0, bx1, by1, bz1, lx0, ly0, lz0, lx1, ly1, lz1, m0, m1, m2, _, m4, m5, m6, _, m8, m9, m10, _, m12, m13, m14)
  for i = 0, 7 do
    local x, y, z = i & 1 ~= 0 and lx1 or lx0, i & 2 ~= 0 and ly1 or ly0, i & 4 ~= 0 and lz1 or lz0
    local px, py, pz = fround(m0 * x + m4 * y + m8 * z + m12), fround(m1 * x + m5 * y + m9 * z + m13), fround(m2 * x + m6 * y + m10 * z + m14)
    if px < bx0 then bx0 = px end
    if py < by0 then by0 = py end
    if pz < bz0 then bz0 = pz end
    if px > bx1 then bx1 = px end
    if py > by1 then by1 = py end
    if pz > bz1 then bz1 = pz end
  end
  return bx0, by0, bz0, bx1, by1, bz1
end

local function hidden(o)
  while o do
    if not cw.t3_object_get(o, "visible") then return true end
    o = cw.t3_object_get(o, "parent")
  end
  return false
end

local function airborne(n)
  while n do
    if cw.node_in_group(n, "airborne") then return true end
    n = cw.node_parent(n)
  end
  return false
end

local function collect()
  nt = 0
  local root = cw.tree_root(cw.scene_app_tree())
  if cw.node_child_count(root) == 1 then root = cw.node_child(root, 0) end -- a scene's own root node (Level)
  for i = 0, cw.node_child_count(root) - 1 do
    if nt >= MAX_THINGS then break end
    local c = cw.node_child(root, i)
    local o = cw.node3d_object(c)
    if o and not airborne(c) then
      cw.t3_object_update_matrix_world(o, true)
      local each, part, any = not cw.node_is(c, "CollisionObject3D"), 0, false
      local bx0, by0, bz0, bx1, by1, bz1 = FLT_MAX, FLT_MAX, FLT_MAX, -FLT_MAX, -FLT_MAX, -FLT_MAX
      cw.t3_object_traverse(o, function(m)
        local type = cw.t3_object_get(m, "type")
        if type ~= cw.T3_MESH and type ~= cw.T3_SKINNED_MESH and type ~= cw.T3_INSTANCED_MESH then return end
        if hidden(m) then return end
        local lx0, ly0, lz0, lx1, ly1, lz1 = cw.t3_mesh_bounding_box(m)
        if not lx0 then return end
        if type == cw.T3_INSTANCED_MESH then -- each instance is a thing of its own
          for k = 0, cw.t3_instanced_mesh_count(m) - 1 do
            if nt >= MAX_THINGS then break end
            add(grow_box(FLT_MAX, FLT_MAX, FLT_MAX, -FLT_MAX, -FLT_MAX, -FLT_MAX, lx0, ly0, lz0, lx1, ly1, lz1, cw.t3_object_matrix_world(m, k)))
            T[nt].n, T[nt].inst = c, k
          end
          return
        end
        if each then -- a piece of a model: a thing of its own
          if nt < MAX_THINGS then
            add(grow_box(FLT_MAX, FLT_MAX, FLT_MAX, -FLT_MAX, -FLT_MAX, -FLT_MAX, lx0, ly0, lz0, lx1, ly1, lz1, cw.t3_object_matrix_world(m)))
            T[nt].n, T[nt].inst = c, part
          end
          part = part + 1
          return
        end
        bx0, by0, bz0, bx1, by1, bz1 = grow_box(bx0, by0, bz0, bx1, by1, bz1, lx0, ly0, lz0, lx1, ly1, lz1, cw.t3_object_matrix_world(m))
        any = true
      end)
      if any then add(bx0, by0, bz0, bx1, by1, bz1, c, -1) end
    end
  end
end

local support -- the thing gap_of found under it (nil: the ground or none)
local E = fround(0.02)
local function gap_of(i, ground, tol)
  support = nil
  local a = T[i]
  local bottom = a.miny
  if bottom <= fround(ground + tol) then return 0 end
  local best = FLT_MAX
  for j = 1, nt do
    local b = T[j]
    if j ~= i and not (b.n == a.n and b.inst == a.inst)
      and not (b.maxx < fround(a.minx + E) or b.minx > fround(a.maxx - E) or b.maxz < fround(a.minz + E) or b.minz > fround(a.maxz - E))
      and not (fround(b.miny - tol) > bottom) then -- not above it
      local g = bottom > b.maxy and fround(bottom - b.maxy) or 0 -- resting on it, or reaching into it
      if g < best then best, support = g, j end
    end
  end
  return best
end

local function command(tol_arg, path_arg)
  local tol = fround(tonumber(tol_arg) or 0.03)
  collect()
  local ground, max_gap = FLT_MAX, 0
  for i = 1, nt do if T[i].miny < ground then ground = T[i].miny end end
  local floating = 0
  local root = cw.tree_root(cw.scene_app_tree())
  local out = { fmt('{"things":%d,"list":[', nt) }
  for i = 1, nt do
    local g = gap_of(i, ground, tol)
    if g > tol then
      if g > max_gap then max_gap = g == FLT_MAX and 999 or g end
      out[#out + 1] = fmt('%s{"path":"%s","instance":%d,"gap":%.3f}', floating > 0 and "," or "", node_path(T[i].n, root), T[i].inst, g == FLT_MAX and 999.0 or g)
      floating = floating + 1
    end
  end
  out[#out + 1] = fmt('],"floating":%d,"max_gap":%.3f,"standing":[', floating, max_gap)
  local k = 0
  for i = 1, nt do
    if not (T[i].inst >= 0 or T[i].miny <= fround(ground + tol) or gap_of(i, ground, tol) > tol) then
      out[#out + 1] = fmt('%s"%s"', k > 0 and "," or "", node_path(T[i].n, root))
      k = k + 1
    end
  end
  out[#out + 1] = "]"
  if path_arg then -- grounding <tol> <path>: what that thing stands on (for a check that disagrees)
    for i = 1, nt do
      if node_path(T[i].n, root) == path_arg then
        local g = gap_of(i, ground, tol)
        local on, s = "the ground", T[i]
        if support then on, s = node_path(T[support].n, root), T[support] end
        out[#out + 1] = fmt(',"on":"%s","on_instance":%d,"gap":%.3f,"on_box":[%.2f,%.2f,%.2f,%.2f,%.2f,%.2f],"box":[%.2f,%.2f,%.2f,%.2f,%.2f,%.2f]', on,
          support and T[support].inst or -1, g == FLT_MAX and 999.0 or g, s.minx, s.miny, s.minz, s.maxx, s.maxy, s.maxz, T[i].minx, T[i].miny, T[i].minz,
          T[i].maxx, T[i].maxy, T[i].maxz)
        break
      end
    end
  end
  out[#out + 1] = "}"
  return table.concat(out)
end

cw.debug_command("grounding", "grounding [tol]: every thing in the level whose box does not stand on the ground or on another thing (grounding.lua)", command)
return true
