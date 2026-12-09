-- Pirates in Lua: the scene (../pirates-c/src/main.c: part to palm, rock_tilt to setup_world, sync_visuals,
-- apply_graphics). The islands and their plants and rocks, the harbors, the ships, the cargo and the cannonballs are
-- built here as the C game builds them, and sync_visuals moves them each frame from the simulation's state.
--
-- Every place and angle is worked out in the C game's 32-bit float arithmetic, F() after each operation, so the
-- two games draw the same picture to the pixel: where the plants and rocks stand and how deep they sit, the holes in
-- the sails, the sea's calm patches, the seabed's heights, each frame's ships and cargo.
local cw = cw
local st = require "state"
local G, E = st.G, st.eruption
local sim = require "sim"
local fx = require "fx"
local shores = { [0] = require "coast", require "lagoon" }

local F = math.fround
local sqrt, floor, ceil, abs = math.sqrt, math.floor, math.ceil, math.abs
local cw_sin, cw_cos, apply_mat4 = cw.sin, cw.cos, cw.t3_vec3_apply_mat4
local map_height, coast_distance = sim.map_height, sim.coast_distance

local CAPTAINS, SHIPS, GOODS, SHOTS, ROCKFALLS = st.CAPTAINS, st.SHIPS, st.GOODS, st.SHOTS, st.ROCKFALLS
local TITLE, PLAYING, VOYAGE = st.TITLE, st.PLAYING, st.VOYAGE
local PI = st.PI
local T3_MESH, T3_SKINNED_MESH = cw.T3_MESH, cw.T3_SKINNED_MESH

local M = {}

local function clampf(x, lo, hi) return x < lo and lo or x > hi and hi or x end

-- three.c objects: the fields the C game reads through its structs
local function object_type(o) return cw.t3_object_get(o, "type") end
local function child_count(o) return cw.get(o, "t3_object", "child_count") end
local function child(o, i) return cw.peek(cw.get(o, "t3_object", "children"), "ptr", i) end
-- a matrix the engine points at, as the table the bindings take (one table, reused)
local mat_scratch = {}
local function mat_table(ptr)
  for i = 0, 15 do mat_scratch[i + 1] = cw.peek(ptr, "f32", i) end
  return mat_scratch
end
-- Scene transforms own these objects; refresh before measuring a moved prop.
local function refresh_world_matrix(n)
  local o = cw.node3d_object(n)
  cw.t3_object_set_matrix_world(o, mat_table(cw.node3d_global_transform(n)))
  cw.t3_object_update_world_matrix(o, false, true)
  return o
end

local function part(parent, name, shape, x, y, z, sx, sy, sz, rgba, shadow)
  local n = cw.node_new("MeshInstance3D", name)
  cw.node_set(n, "primitive", shape)
  cw.node_set_vec3(n, "size", sx, sy, sz)
  local r, g, b = cw.hex(rgba)
  cw.node_set_color(n, "color", r * r, g * g, b * b, 1)
  cw.node_set_float(n, "roughness", shape == "SPHERE" and 0.92 or 0.7)
  cw.node_set(n, "cast_shadow", shadow)
  cw.node_set(n, "receive_shadow", true)
  cw.node_add_child(parent, n)
  cw.node3d_set_position(n, x, y, z)
  -- Sphere size is a diameter and cylinder size uses X for both radial
  -- axes. Apply the remaining proportions to the node itself.
  if shape == "SPHERE" then cw.node3d_set_scale(n, 1, sy / sx, sz / sx)
  elseif shape == "CYLINDER" then cw.node3d_set_scale(n, 1, 1, sz / sx) end
  return n
end

local function model_shadows(o)
  local t = object_type(o)
  if t == T3_MESH or t == T3_SKINNED_MESH then
    cw.t3_object_set(o, "cast_shadow", true); cw.t3_object_set(o, "receive_shadow", true)
  end
  for i = 0, child_count(o) - 1 do model_shadows(child(o, i)) end
end
local function no_cast_shadow(o)
  cw.t3_object_set(o, "cast_shadow", false)
  for i = 0, child_count(o) - 1 do no_cast_shadow(child(o, i)) end
end
local function harbor_ground(x, z)
  local px, pz = st.MAP_PORT_X[G.active_map], st.MAP_PORT_Z[G.active_map]
  for i = 0, CAPTAINS - 1 do
    local dx, dz = F(x - px[i]), F(z - pz[i])
    if F(F(dx * dx) + F(dz * dz)) < 25 then return true end
  end
  return false
end

-- Conservative support over the complete rendered footprint, including overhangs. Sampling the centre alone misses
-- downhill gaps. b is the box so far: { lo.x, lo.y, lo.z, hi.x, hi.y, hi.z }.
local function prop_bounds(o, b)
  local t = object_type(o)
  if t == T3_MESH or t == T3_SKINNED_MESH then
    local g = cw.get(o, "t3_mesh", "geometry")
    if g then
      cw.t3_geometry_compute_bounding_box(g)
      local x0, y0, z0, x1, y1, z1 = cw.t3_mesh_bounding_box(o)
      local m = { cw.t3_object_matrix_world(o) }
      for i = 0, 7 do
        local vx, vy, vz = apply_mat4(i & 1 ~= 0 and x1 or x0, i & 2 ~= 0 and y1 or y0, i & 4 ~= 0 and z1 or z0, m)
        if vx < b[1] then b[1] = vx end
        if vy < b[2] then b[2] = vy end
        if vz < b[3] then b[3] = vz end
        if vx > b[4] then b[4] = vx end
        if vy > b[5] then b[5] = vy end
        if vz > b[6] then b[6] = vz end
      end
    end
  end
  for i = 0, child_count(o) - 1 do prop_bounds(child(o, i), b) end
end
M.prop_bounds = prop_bounds

local box = {}
local function bounds_footprint_gap(n)
  local o = refresh_world_matrix(n)
  box[1], box[2], box[3], box[4], box[5], box[6] = F(1e9), F(1e9), F(1e9), F(-1e9), F(-1e9), F(-1e9)
  prop_bounds(o, box)
  local lox, loz, wx, wz = box[1], box[3], F(box[4] - box[1]), F(box[6] - box[3])
  local lowest = F(1e9)
  for z = 0, 16 do
    local pz = F(loz + F(F(wz * z) / 16))
    for x = 0, 16 do
      local h = map_height(F(lox + F(F(wx * x) / 16)), pz)
      if h < lowest then lowest = h end
    end
  end
  return F(box[2] - lowest)
end
M.bounds_footprint_gap = bounds_footprint_gap

-- Every point of the rock's underside, across its whole footprint, must be in contact with the terrain or under it:
-- a grid over the footprint, every underside vertex and a lattice inside every underside triangle. No height band
-- and no centre radius: a raised downhill edge or an overhang anywhere shows up as a gap.
--
-- The rock's underside at an X/Z is its lowest surface there, from the downward-facing triangles (a closed solid's
-- lowest crossing of a vertical line is always on one), compared with the terrain directly beneath; the gap is the
-- largest over every column. The C game tests every underside triangle at every column in its floats. Here the
-- same number comes out in a fraction of the steps:
--   the triangles are sorted into a grid over the footprint by their own boxes (grown by far more than the test's
--   tolerance), so a column tests only the triangles that can hold it;
--   every column is first measured in doubles, which is within a hair of the floats' answer, and only the columns
--   that can hold the largest gap (within 0.1 mm of the doubles' largest, or with a triangle's edge test too close
--   to call) are measured again in the C game's own arithmetic, whose largest is the answer.
local CELLS = 24
local F_1E8, F_TOL, F_TOP = F(1e-8), F(.0001), F(1.0001)
local function rock_underside_gap(o, acc)
  if object_type(o) == T3_MESH then
    local g = cw.get(o, "t3_mesh", "geometry")
    local p = g and cw.get(g, "t3_geometry", "attributes")[cw.T3_ATTR_POSITION + 1]
    if p and cw.get(p, "t3_attribute", "type") == cw.T3_FLOAT32 and cw.get(p, "t3_attribute", "item_size") == 3 then
      local v = cw.get(p, "t3_attribute", "array")
      local index = cw.get(g, "t3_geometry", "index")
      local count = cw.get(index or p, "t3_attribute", "count")
      local iarr = index and cw.get(index, "t3_attribute", "array")
      local ikind = index and (cw.get(index, "t3_attribute", "type") == cw.T3_UINT16 and "u16" or "u32")
      local m = { cw.t3_object_matrix_world(o) }
      local peek = cw.peek
      -- each vertex in the world, once
      local wx, wy, wz = {}, {}, {}
      for j = 0, cw.get(p, "t3_attribute", "count") - 1 do
        wx[j], wy[j], wz[j] = apply_mat4(peek(v, "f32", j * 3), peek(v, "f32", j * 3 + 1), peek(v, "f32", j * 3 + 2), m)
      end
      -- the triangles that face the ground, sixteen numbers each: its corners a, b, c; then, for the first look,
      -- the steps to b and c on the ground, the determinant, the rises to b and c
      local tri, down = {}, 0
      local xlo, zlo, xhi, zhi = 1e9, 1e9, -1e9, -1e9
      for i = 0, count - 3, 3 do
        local ja, jb, jc = i, i + 1, i + 2
        if index then ja, jb, jc = peek(iarr, ikind, i), peek(iarr, ikind, i + 1), peek(iarr, ikind, i + 2) end
        local ax, ay, az, bx, by, bz, cx, cy, cz = wx[ja], wy[ja], wz[ja], wx[jb], wy[jb], wz[jb], wx[jc], wy[jc], wz[jc]
        if ax < xlo then xlo = ax end; if bx < xlo then xlo = bx end; if cx < xlo then xlo = cx end
        if ax > xhi then xhi = ax end; if bx > xhi then xhi = bx end; if cx > xhi then xhi = cx end
        if az < zlo then zlo = az end; if bz < zlo then zlo = bz end; if cz < zlo then zlo = cz end
        if az > zhi then zhi = az end; if bz > zhi then zhi = bz end; if cz > zhi then zhi = cz end
        -- outward normal's Y below zero: this triangle faces the ground
        local ny = F(F(F(bz - az) * F(cx - ax)) - F(F(bx - ax) * F(cz - az)))
        if ny < 0 then
          local k = down * 16
          local ex, ez, fx_, fz = bx - ax, bz - az, cx - ax, cz - az
          tri[k + 1], tri[k + 2], tri[k + 3], tri[k + 4], tri[k + 5], tri[k + 6], tri[k + 7], tri[k + 8], tri[k + 9] = ax, ay, az, bx, by, bz, cx, cy, cz
          tri[k + 10], tri[k + 11], tri[k + 12], tri[k + 13] = ex, ez, fx_, fz
          tri[k + 14], tri[k + 15], tri[k + 16] = ex * fz - ez * fx_, by - ay, cy - ay
          down = down + 1
        end
      end
      -- the grid: which triangles can hold a column of each cell
      local spanx, spanz = xhi - xlo, zhi - zlo
      local kx, kz = spanx > 0 and CELLS / spanx or 0, spanz > 0 and CELLS / spanz or 0
      local cells = {}
      for c = 1, CELLS * CELLS do cells[c] = false end
      for t = 0, down - 1 do
        local k = t * 16
        if abs(tri[k + 14]) >= 0.5e-8 then
          local ax, az, ex, ez, fx_, fz = tri[k + 1], tri[k + 3], tri[k + 10], tri[k + 11], tri[k + 12], tri[k + 13]
          local x0, x1 = ax, ax
          if ax + ex < x0 then x0 = ax + ex elseif ax + ex > x1 then x1 = ax + ex end
          if ax + fx_ < x0 then x0 = ax + fx_ elseif ax + fx_ > x1 then x1 = ax + fx_ end
          local z0, z1 = az, az
          if az + ez < z0 then z0 = az + ez elseif az + ez > z1 then z1 = az + ez end
          if az + fz < z0 then z0 = az + fz elseif az + fz > z1 then z1 = az + fz end
          local margin = 1e-3 * (x1 - x0 + z1 - z0) + 1e-6
          local cx0, cx1 = floor((x0 - margin - xlo) * kx), floor((x1 + margin - xlo) * kx)
          local cz0, cz1 = floor((z0 - margin - zlo) * kz), floor((z1 + margin - zlo) * kz)
          if cx0 < 0 then cx0 = 0 end; if cz0 < 0 then cz0 = 0 end
          if cx1 > CELLS - 1 then cx1 = CELLS - 1 end; if cz1 > CELLS - 1 then cz1 = CELLS - 1 end
          for cz = cz0, cz1 do
            for cx = cx0, cx1 do
              local c = cz * CELLS + cx + 1
              local list = cells[c]
              if not list then list = {}; cells[c] = list end
              list[#list + 1] = k
            end
          end
        end
      end
      -- the first look: every column in doubles. Kept: where it is (a grid point, or a triangle and its lattice
      -- point), its gap, and whether a triangle's test was too close to call.
      local col_a, col_b, col_c, col_gap, col_close, cols = {}, {}, {}, {}, {}, 0
      local best = -1e9
      local function column(x, z, a, b, c)
        local cx, cz = floor((x - xlo) * kx), floor((z - zlo) * kz)
        if cx < 0 then cx = 0 elseif cx > CELLS - 1 then cx = CELLS - 1 end
        if cz < 0 then cz = 0 elseif cz > CELLS - 1 then cz = CELLS - 1 end
        local list = cells[cz * CELLS + cx + 1]
        if not list then return end
        local lowest, close = 1e9, false
        for q = 1, #list do
          local k = list[q]
          local px, pz, det = x - tri[k + 1], z - tri[k + 3], tri[k + 14]
          if abs(det) < 2e-8 then close = true end
          if abs(det) >= 1e-8 then
            local u = (px * tri[k + 13] - pz * tri[k + 12]) / det
            local w = (tri[k + 10] * pz - tri[k + 11] * px) / det
            if abs(u + .0001) < 1e-5 or abs(w + .0001) < 1e-5 or abs(u + w - 1.0001) < 1e-5 then close = true end
            if not (u < -.0001 or w < -.0001 or u + w > 1.0001) then
              local y = tri[k + 2] + u * tri[k + 15] + w * tri[k + 16]
              if y < lowest then lowest = y end
            end
          end
        end
        local gap = -1e9
        if lowest < 1e8 then
          gap = lowest - map_height(F(x), F(z))
          if gap > best then best = gap end
        elseif not close then
          return
        end
        cols = cols + 1
        col_a[cols], col_b[cols], col_c[cols], col_gap[cols], col_close[cols] = a, b, c, gap, close
      end
      for z = 0, 40 do
        for x = 0, 40 do column(xlo + spanx * x / 40, zlo + spanz * z / 40, -1, x, z) end
      end
      for t = 0, down - 1 do
        local k = t * 16
        local ax, az, ex, ez, fx_, fz = tri[k + 1], tri[k + 3], tri[k + 10], tri[k + 11], tri[k + 12], tri[k + 13]
        for a = 0, 4 do
          for b = 0, 4 - a do column(ax + a / 4.0 * ex + b / 4.0 * fx_, az + a / 4.0 * ez + b / 4.0 * fz, k, a, b) end
        end
      end
      -- the columns that can hold the largest gap, in the C game's floats
      local gap, samples, found = acc.gap, acc.samples, false
      local fspanx, fspanz = F(xhi - xlo), F(zhi - zlo)
      for q = 1, cols do
        if col_close[q] or col_gap[q] >= best - 1e-4 then
          local x, z
          if col_a[q] < 0 then
            x, z = F(xlo + F(F(fspanx * col_b[q]) / 40)), F(zlo + F(F(fspanz * col_c[q]) / 40))
          else
            local k, u, w = col_a[q], F(col_b[q] / 4.0), F(col_c[q] / 4.0)
            x = F(F(tri[k + 1] + F(u * F(tri[k + 4] - tri[k + 1]))) + F(w * F(tri[k + 7] - tri[k + 1])))
            z = F(F(tri[k + 3] + F(u * F(tri[k + 6] - tri[k + 3]))) + F(w * F(tri[k + 9] - tri[k + 3])))
          end
          local cx, cz = floor((x - xlo) * kx), floor((z - zlo) * kz)
          if cx < 0 then cx = 0 elseif cx > CELLS - 1 then cx = CELLS - 1 end
          if cz < 0 then cz = 0 elseif cz > CELLS - 1 then cz = CELLS - 1 end
          local list = cells[cz * CELLS + cx + 1]
          local lowest = F(1e9)
          for r = 1, list and #list or 0 do
            local k = list[r]
            local ax, ay, az = tri[k + 1], tri[k + 2], tri[k + 3]
            local bx, bz, cx_, cz_ = F(tri[k + 4] - ax), F(tri[k + 6] - az), F(tri[k + 7] - ax), F(tri[k + 9] - az)
            local det = F(F(bx * cz_) - F(bz * cx_))
            if abs(det) >= F_1E8 then
              local px, pz = F(x - ax), F(z - az)
              local u = F(F(F(px * cz_) - F(pz * cx_)) / det)
              local w = F(F(F(bx * pz) - F(bz * px)) / det)
              if not (u < -F_TOL or w < -F_TOL or F(u + w) > F_TOP) then
                local y = F(F(ay + F(u * F(tri[k + 5] - ay))) + F(w * F(tri[k + 8] - ay)))
                if y < lowest then lowest = y end
              end
            end
          end
          if lowest < 1e8 then
            local d = F(lowest - map_height(x, z))
            if d > gap then gap = d end
            found = true
          end
        end
      end
      if best > -1e8 then
        samples = samples + cols
        if not found and F(best) > gap then gap = F(best) end -- (every column it rested on was too close to call)
      end
      acc.gap, acc.samples = gap, samples
    end
  end
  for i = 0, child_count(o) - 1 do rock_underside_gap(child(o, i), acc) end
end
local gap_acc = { gap = 0.0, samples = 0 }
local function is_shore_rock(n) return cw.node_name(n):sub(1, 9) == "ShoreRock" end
local function footprint_gap(n)
  if not is_shore_rock(n) then return bounds_footprint_gap(n) end
  local o = refresh_world_matrix(n)
  gap_acc.gap, gap_acc.samples = F(-1e9), 0
  rock_underside_gap(o, gap_acc)
  return gap_acc.samples > 0 and gap_acc.gap or F(1e9)
end
M.footprint_gap = footprint_gap

local function rock_peak_clearance(o)
  local peak = F(-1e9)
  if object_type(o) == T3_MESH then
    local g = cw.get(o, "t3_mesh", "geometry")
    local a = g and cw.get(g, "t3_geometry", "attributes")[cw.T3_ATTR_POSITION + 1]
    if a and cw.get(a, "t3_attribute", "type") == cw.T3_FLOAT32 and cw.get(a, "t3_attribute", "item_size") == 3 then
      local v, peek = cw.get(a, "t3_attribute", "array"), cw.peek
      local m = { cw.t3_object_matrix_world(o) }
      for i = 0, cw.get(a, "t3_attribute", "count") - 1 do
        local px, py, pz = apply_mat4(peek(v, "f32", i * 3), peek(v, "f32", i * 3 + 1), peek(v, "f32", i * 3 + 2), m)
        local c = F(py - map_height(px, pz))
        if c > peak then peak = c end
      end
    end
  end
  for i = 0, child_count(o) - 1 do
    local c = rock_peak_clearance(child(o, i))
    if c > peak then peak = c end
  end
  return peak
end
M.rock_peak_clearance = rock_peak_clearance

local SINK_PROP, SINK_ROCK = F(.02), F(.04)
local function ground_prop(n)
  -- Rocks sink a little further: the drawn terrain is triangles between the
  -- height samples, up to about 2 cm off the sampled heights on a shore curve.
  local gap, sink = footprint_gap(n), is_shore_rock(n) and SINK_ROCK or SINK_PROP
  if gap > -sink then
    local x, y, z = cw.node3d_position(n)
    cw.node3d_set_position(n, x, F(y - F(gap + sink)), z)
  end
end

-- a scenery model the Scenery detail setting picks the LOD of, at the LOD it picks now
local function scenery_lod_now() return G.lever_scenery_detail >= 0 and 2 - cw.gfx_get(G.lever_scenery_detail) or 0 end
local function scenery_lod_add(o)
  if G.n_scenery_lod < 512 then G.scenery_lod[G.n_scenery_lod] = o; G.n_scenery_lod = G.n_scenery_lod + 1 end
  cw.gltf_instance_set_lod(o, scenery_lod_now())
end

local function instantiate(path) return cw.gltf_instantiate(cw.res_load(path, cw.RES_GLTF)) end

local function palm(parent, x, z, height)
  if harbor_ground(x, z) or coast_distance(x, z) < F(.5) then return end
  local n = cw.node_new("Node3D", "Palm"); cw.node_add_child(parent, n)
  local h = map_height(x, z)
  cw.node3d_set_position(n, x, h, z)
  local scale = F(height / 9.0); cw.node3d_set_scale(n, scale, scale, scale)
  cw.node3d_set_rotation(n, 0, F(F(x * F(.8)) + z), 0)
  local model = instantiate("res://models/coconut-palm.glb")
  if model then
    model_shadows(model); cw.t3_object_add(cw.node3d_object(n), model); cw.t3_release(model)
    ground_prop(n); scenery_lod_add(model)
  end
end

-- Lean a shore rock with the beach: its up axis follows the terrain's slope over its footprint, up to 15 degrees
-- (the flared foot and the stone's inward-leaning sides keep its outline over the foot up to about 20 degrees).
local TILT_R, TILT_MOST = F(.8), F(F(15 * F(3.14159265358979323846)) / 180)
local function rock_tilt(n, x, z, yaw)
  local r = TILT_R
  local gx = F(F(map_height(F(x + r), z) - map_height(F(x - r), z)) / F(2 * r))
  local gz = F(F(map_height(x, F(z + r)) - map_height(x, F(z - r))) / F(2 * r))
  local ux, uy, uz = -gx, 1.0, -gz
  local len = F(sqrt(F(F(F(ux * ux) + 1) + F(uz * uz))))
  ux = F(ux / len); uy = F(uy / len); uz = F(uz / len)
  local angle = cw.acosf(uy < 1 and uy or 1.0)
  if angle > TILT_MOST then angle = TILT_MOST end
  local axis_len = F(sqrt(F(F(uz * uz) + F(ux * ux))))
  local lx, ly, lz, lw = 0.0, 0.0, 0.0, 1.0
  -- the axis of up x n is (n.z, 0, -n.x)
  if axis_len > F(1e-5) then
    local half = cw.sinf(F(angle / 2))
    lx, ly, lz, lw = F(F(uz / axis_len) * half), 0.0, F(F(-ux / axis_len) * half), cw.cosf(F(angle / 2))
  end
  cw.node3d_set_quaternion(n, cw.t3_quat_multiply(lx, ly, lz, lw, 0, cw.sinf(F(yaw / 2)), 0, cw.cosf(F(yaw / 2))))
end

local function first_mesh(o)
  if object_type(o) == T3_MESH then return o end
  for i = 0, child_count(o) - 1 do
    local m = first_mesh(child(o, i))
    if m then return m end
  end
  return nil
end
-- Baked lighting (cartwheel/lightmap.h). The camera never moves and the islands and harbors never move, so their
-- light is baked: the sun's soft shadows (the palms', the huts', the hills'), the sky shut out of the coves, the light
-- the sand bounces. Each map's island and harbor buildings are one mesh each, drawn from its lightmap alone (shading
-- BAKED: a few texture reads a pixel, and nothing of them goes into the sun's shadow map). A model of one mesh
-- becomes a STATIC MeshInstance3D named `name` under `parent` (the bake's geometry; the node path is how the bake
-- finds it again), in the place the model put it; returns its mesh (nil when the model has none).
local decomposed = {}
local function static_mesh(parent, name, model)
  local m = model and first_mesh(model)
  if not m then return nil end
  cw.t3_object_update_world_matrix(model, false, true) -- the mesh's place within the model (the model at the origin)
  local w = decomposed
  w[1], w[2], w[3], w[4], w[5], w[6], w[7], w[8], w[9], w[10], w[11], w[12], w[13], w[14], w[15], w[16] = cw.t3_object_matrix_world(m)
  local px, py, pz, qx, qy, qz, qw, sx, sy, sz = cw.t3_mat4_decompose(w)
  cw.t3_retain(m)
  cw.t3_object_remove(cw.t3_object_get(m, "parent"), m)
  cw.set(m, "t3_object", "position", { x = px, y = py, z = pz })
  cw.set(m, "t3_object", "quaternion", { x = qx, y = qy, z = qz, w = qw })
  cw.set(m, "t3_object", "scale", { x = sx, y = sy, z = sz })
  cw.t3_object_set(m, "cast_shadow", false); cw.t3_object_set(m, "receive_shadow", true)
  local n = cw.node_new("MeshInstance3D", name)
  cw.node_add_child(parent, n)
  cw.node_set(n, "gi_mode", "STATIC")
  cw.mesh3d_set_procedural(n, m)
  cw.t3_release(m)
  return m
end

local TREES = { -27, -9, -25, -13, -22, -15, -14, -11, -22, -2, -18, 1, -7, 9, -4, 8, 3, 10, 5, 13, 8, 12, 6, -5, 9, -6, 24, 3, 27, 4 }
local ROCKS = { [0] = "res://models/shore-rock-0.glb", "res://models/shore-rock-1.glb", "res://models/shore-rock-2.glb" }
local function make_coast()
  G.n_scenery_lod = 0 -- the environment is built again: its models are new
  local n = cw.node_new("Node3D", "Coast"); cw.node_add_child(G.environment, n)
  local model = instantiate(G.active_map ~= 0 and "res://models/lagoon.glb" or "res://models/coast.glb")
  if model then G.big_scenery[0] = static_mesh(n, "Ground", model); cw.t3_release(model) end
  -- A continuous collision heightfield matches the authored terrain. Boxes
  -- introduced two-metre stair steps into the water's shoreline depth map.
  local NX, NZ = 145, 89
  local heights = {}
  for z = 0, NZ - 1 do
    local pz, row = F(F(z * F(.5)) - 22), z * NX
    for x = 0, NX - 1 do
      heights[row + x + 1] = floor(clampf(F(F(map_height(F(F(x * F(.5)) - 36), pz) + 16) * 2048), 0, 65535))
    end
  end
  G.seabed_field = cw.heightfield3d_create(heights, NX, NZ, .5, 1.0 / 2048, .5, nil)
  local body = cw.body3d_default_def(); body.type = cw.BODY_STATIC
  body.position = { x = -36, y = -16, z = -22 }
  G.seabed_body = cw.body3d_create(cw.physics3d_world(cw.scene_app_tree()), body)
  cw.shape3d_heightfield(G.seabed_body, nil, G.seabed_field)
  for i = 0, #TREES // 2 - 1 do
    palm(G.environment, TREES[2 * i + 1] + 0.0, TREES[2 * i + 2] + 0.0, F(F(2.7) + F((i % 3) * F(.3))))
  end
  local lagoon = G.active_map ~= 0
  for iz = -17, 16, 2 do
    for ix = -29, 30, 2 do
      local x = F(ix + F(F(.55) * cw_sin(F(F(ix * F(7.1)) + iz))))
      local z = F(iz + F(F(.55) * cw_cos(F(F(iz * F(5.3)) - ix))))
      local d = coast_distance(x, z)
      if not (d < F(.45) or (not lagoon and x > 18 and z < -5) or harbor_ground(x, z)) then
        local half = F(.5)
        local slope = F(abs(F(map_height(F(x + half), z) - map_height(F(x - half), z))) + abs(F(map_height(x, F(z + half)) - map_height(x, F(z - half)))))
        if not (slope > F(1.2)) then
          local seed = (ix + 40) * 31 + (iz + 30) * 17
          if d > F(1.3) and seed % 3 == 0 then
            palm(G.environment, x, z, F(F(3.3) + F((seed % 5) * F(.2))))
          -- Leave irregular clearings so the bays and terrain remain legible.
          -- Low broadleaf plants form an understory rather than a solid canopy.
          elseif not (d >= 1.0 and F(cw_sin(F(F(x * F(.7)) + F(z * F(.38)))) + cw_cos(F(F(z * F(.8)) - F(x * F(.24))))) > F(.65)) then
            local rock = d < 1.0
            local detail = cw.node_new("Node3D", rock and "ShoreRock" or "Undergrowth"); cw.node_add_child(G.environment, detail)
            local h = map_height(x, z)
            local scale = rock and F(F(.46) + F((seed % 5) * F(.05))) or F(F(1.1) + F((seed % 4) * F(.15)))
            cw.node3d_set_position(detail, x, F(h + (rock and F(.35) or F(-.04))), z)
            cw.node3d_set_scale(detail, scale, scale, scale)
            local yaw = F(seed * F(.7))
            cw.node3d_set_rotation(detail, 0, yaw, 0)
            if rock then rock_tilt(detail, x, z, yaw) end
            local o = instantiate(rock and ROCKS[seed % 3] or "res://models/undergrowth.glb")
            if o then
              model_shadows(o); cw.t3_object_add(cw.node3d_object(detail), o); cw.t3_release(o)
              ground_prop(detail); scenery_lod_add(o)
            end
            -- With the foot just under the sand, its rim (0.55 model units higher) would show as a skirt on the
            -- downhill side. Sink the stone by up to that depth, so the sand meets it around its widest outline,
            -- while at least 0.3 model units of it stay above the sand.
            if o and rock then
              local r = refresh_world_matrix(detail)
              local sink, most = F(rock_peak_clearance(r) - F(F(.30) * scale)), F(F(.55) * scale)
              if sink < 0 then sink = 0.0 end
              if sink > most then sink = most end
              local px, py, pz = cw.node3d_position(detail)
              cw.node3d_set_position(detail, px, F(py - sink), pz)
            end
          end
        end
      end
    end
  end
end

local FLAGS = { [0] = "res://models/flag-0.glb", "res://models/flag-1.glb", "res://models/flag-2.glb", "res://models/flag-3.glb", "res://models/flag-4.glb", "res://models/flag-5.glb" }
local function make_standard(parent, captain, x, y, z)
  local n = cw.node_new("Node3D", "ClothStandard"); cw.node_add_child(parent, n)
  cw.node3d_set_position(n, x, y, z)
  local o = instantiate(FLAGS[captain])
  if o then model_shadows(o); cw.t3_object_add(cw.node3d_object(n), o); cw.t3_release(o) end
  return n
end

local PORT_NAMES = { [0] = "Port0", "Port1", "Port2", "Port3" } -- one name each: the bake finds its mesh by path
local PORT_MODELS = { [0] = "res://models/port-fort.glb", "res://models/port-watchtower.glb", "res://models/port-fishery.glb", "res://models/port-shipyard.glb" }
local function make_port(i)
  local n = cw.node_new("Node3D", PORT_NAMES[i])
  cw.node_add_child(G.environment, n)
  cw.node3d_set_position(n, st.MAP_PORT_X[G.active_map][i], 0, st.MAP_PORT_Z[G.active_map][i])
  cw.node3d_set_rotation(n, 0, sim.port_yaw(i), 0)
  local model = instantiate(PORT_MODELS[i])
  if model then G.big_scenery[1 + i] = static_mesh(n, "Buildings", model); cw.t3_release(model) end
  part(n, "Flagpole", "CYLINDER", 1.8, 2, 0, .09, 4, .09, 0x775434ff, false)
  G.harbor_flags[i] = make_standard(n, i, 1.8, 3.95, 0)
end

local function ship_fitting(parent, name, path, x, y, z)
  local n = cw.node_new("Node3D", name); cw.node_add_child(parent, n)
  cw.node3d_set_position(n, x, y, z)
  local o = instantiate(path)
  if o then model_shadows(o); cw.t3_object_add(cw.node3d_object(n), o); cw.t3_release(o) end
  cw.node_set(n, "visible", false); return n
end

local function find_canvas(o)
  if object_type(o) == T3_MESH and cw.get(o, "t3_mesh", "morph_influence_count") > 0 then return o end
  for i = 0, child_count(o) - 1 do
    local m = find_canvas(child(o, i))
    if m then return m end
  end
  return nil
end

-- The sails' holes, one RGBA mask in the canvas's own UV space (the galleon's atlas), made once from the canvas mesh:
-- twelve holes in three groups of four, each centred on a point of the canvas picked by area. A texel's value is
-- 0.10 + 0.26 * group + 0.26 * (its distance on the sail from the hole's centre / the hole's radius) inside a hole
-- and 1 elsewhere, so a material alpha test of t cuts the first group's holes open as t passes 0.10, widens them to
-- full size at 0.36, and so on: the sails tear further as the hull falls (sync_visuals sets t from the damage). The
-- values grow smoothly across a hole, so filtering keeps the cut edge clean at any distance.
--
-- A triangle no hole can reach leaves its texels at 1, as the C game's loop over them does: those are skipped whole.
local HOLE_TEX, HOLES = 512, 12
local function build_hole_mask(m)
  local g = cw.get(m, "t3_mesh", "geometry")
  local attrs = g and cw.get(g, "t3_geometry", "attributes")
  local pos, uv = attrs and attrs[cw.T3_ATTR_POSITION + 1], attrs and attrs[cw.T3_ATTR_UV + 1]
  if not pos or not uv or cw.get(pos, "t3_attribute", "type") ~= cw.T3_FLOAT32 or cw.get(uv, "t3_attribute", "type") ~= cw.T3_FLOAT32
     or cw.get(pos, "t3_attribute", "item_size") < 3 or cw.get(uv, "t3_attribute", "item_size") < 2 then
    cw.warn("pirates: the sail canvas has no float positions and UVs; its sails will not tear")
    return nil
  end
  local peek = cw.peek
  local parr, uarr = cw.get(pos, "t3_attribute", "array"), cw.get(uv, "t3_attribute", "array")
  local psize, usize, pcount = cw.get(pos, "t3_attribute", "item_size"), cw.get(uv, "t3_attribute", "item_size"), cw.get(pos, "t3_attribute", "count")
  local index = cw.get(g, "t3_geometry", "index")
  local tris = (index and cw.get(index, "t3_attribute", "count") or pcount) // 3
  -- the mesh in Lua tables: positions, UVs in texels, each triangle's three vertices
  local PX, PY, PZ, SX, SY = {}, {}, {}, {}, {}
  for j = 0, pcount - 1 do
    PX[j], PY[j], PZ[j] = peek(parr, "f32", j * psize), peek(parr, "f32", j * psize + 1), peek(parr, "f32", j * psize + 2)
    SX[j], SY[j] = F(peek(uarr, "f32", j * usize) * HOLE_TEX), F(peek(uarr, "f32", j * usize + 1) * HOLE_TEX)
  end
  local VI = {}
  if index then
    local iarr, kind = cw.get(index, "t3_attribute", "array"), cw.get(index, "t3_attribute", "type") == cw.T3_UINT16 and "u16" or "u32"
    for k = 0, tris * 3 - 1 do VI[k] = peek(iarr, kind, k) end
  else
    for k = 0, tris * 3 - 1 do VI[k] = k end
  end
  -- half the length of a triangle's cross product, as the C game's floats
  local function tri_area(t)
    local a, b, c = VI[t * 3], VI[t * 3 + 1], VI[t * 3 + 2]
    local ux, uy, uz = F(PX[b] - PX[a]), F(PY[b] - PY[a]), F(PZ[b] - PZ[a])
    local vx, vy, vz = F(PX[c] - PX[a]), F(PY[c] - PY[a]), F(PZ[c] - PZ[a])
    local nx, ny, nz = F(F(uy * vz) - F(uz * vy)), F(F(uz * vx) - F(ux * vz)), F(F(ux * vy) - F(uy * vx))
    return F(F(0.5) * F(sqrt(F(F(F(nx * nx) + F(ny * ny)) + F(nz * nz)))))
  end
  local area_of, total = {}, 0.0
  for t = 0, tris - 1 do
    local a = tri_area(t)
    area_of[t] = a; total = F(total + a)
  end
  local hx, hy, hz, hr = {}, {}, {}, {}
  local seed = 0x5a11c0de
  local function rnd()
    seed = (seed * 1664525 + 1013904223) & 0xffffffff
    return F((seed >> 8) / 16777216.0)
  end
  for h = 0, HOLES - 1 do
    local pick = F(rnd() * total)
    local r1, r2 = rnd(), rnd()
    hr[h] = F(F(F(0.32) + F(F(0.30) * rnd())) + F(F(0.06) * (h // 4)))
    local acc = 0.0
    for t = 0, tris - 1 do
      acc = F(acc + area_of[t])
      if acc >= pick or t == tris - 1 then
        if F(r1 + r2) > 1 then r1 = F(1 - r1); r2 = F(1 - r2) end
        local a, b, c = VI[t * 3], VI[t * 3 + 1], VI[t * 3 + 2]
        local ux, uy, uz = F(PX[b] - PX[a]), F(PY[b] - PY[a]), F(PZ[b] - PZ[a])
        local vx, vy, vz = F(PX[c] - PX[a]), F(PY[c] - PY[a]), F(PZ[c] - PZ[a])
        hx[h] = F(F(PX[a] + F(ux * r1)) + F(vx * r2)); hy[h] = F(F(PY[a] + F(uy * r1)) + F(vy * r2)); hz[h] = F(F(PZ[a] + F(uz * r1)) + F(vz * r2))
        break
      end
    end
  end
  -- the texels below 255 (the rest of the texture stays 255)
  local px, rows = {}, {}
  local near, base, scale_of, edge2, txs = {}, {}, {}, {}, {} -- the holes that can reach the triangle in hand
  local c010, c026 = F(0.10), F(0.26)
  for t = 0, tris - 1 do
    local ia, ib, ic = VI[t * 3], VI[t * 3 + 1], VI[t * 3 + 2]
    local sx0, sx1, sx2, sy0, sy1, sy2 = SX[ia], SX[ib], SX[ic], SY[ia], SY[ib], SY[ic]
    local area = F(F(F(sx1 - sx0) * F(sy2 - sy0)) - F(F(sx2 - sx0) * F(sy1 - sy0)))
    if abs(area) >= 1e-6 then
      local ax, ay, az, bx, by, bz, cx, cy, cz = PX[ia], PY[ia], PZ[ia], PX[ib], PY[ib], PZ[ib], PX[ic], PY[ic], PZ[ic]
      -- a texel's width outside the triangle still counts (filtering reads one texel past its edge)
      local slack = F(1.5 / F(sqrt(abs(area))))
      -- No texel of the triangle lies farther from its centre than this: its weights are -slack or more and sum
      -- to 1, so its point is in the triangle grown about the centre by 1 + 3 slack.
      local gx, gy, gz = (ax + bx + cx) / 3, (ay + by + cy) / 3, (az + bz + cz) / 3
      local ra, rb, rc = (ax - gx) ^ 2 + (ay - gy) ^ 2 + (az - gz) ^ 2, (bx - gx) ^ 2 + (by - gy) ^ 2 + (bz - gz) ^ 2, (cx - gx) ^ 2 + (cy - gy) ^ 2 + (cz - gz) ^ 2
      if rb > ra then ra = rb end
      if rc > ra then ra = rc end
      local reach = (1 + 3 * slack) * sqrt(ra) * 1.001 + 1e-4
      local n = 0
      for h = 0, HOLES - 1 do
        local dx, dy, dz = gx - hx[h], gy - hy[h], gz - hz[h]
        if sqrt(dx * dx + dy * dy + dz * dz) - reach < hr[h] then
          n = n + 1; near[n] = h; base[n] = F(c010 + F(c026 * (h // 4))); scale_of[n] = hr[h]; edge2[n] = (hr[h] + 2e-3) ^ 2
        end
      end
      if n > 0 then
        local lo, hi = sx0 < sx1 and sx0 or sx1, sx0 > sx1 and sx0 or sx1
        if sx2 < lo then lo = sx2 end; if sx2 > hi then hi = sx2 end
        local x0, x1 = floor(lo) - 1, ceil(hi) + 1
        lo, hi = sy0 < sy1 and sy0 or sy1, sy0 > sy1 and sy0 or sy1
        if sy2 < lo then lo = sy2 end; if sy2 > hi then hi = sy2 end
        local y0, y1 = floor(lo) - 1, ceil(hi) + 1
        if x0 < 0 then x0 = 0 end; if y0 < 0 then y0 = 0 end
        if x1 > HOLE_TEX - 1 then x1 = HOLE_TEX - 1 end; if y1 > HOLE_TEX - 1 then y1 = HOLE_TEX - 1 end
        local e1x, e1y, e2x, e2y = F(sx1 - sx0), F(sy1 - sy0), F(sx2 - sx0), F(sy2 - sy0)
        for x = x0, x1 do txs[x - x0] = F(F(x + 0.5) - sx0) end
        -- A first look at each texel in doubles: where it is on the sail to well within 2 mm of what the floats
        -- below make of it (for a triangle that is not a sliver), which is enough to say that no hole reaches it.
        -- Only the texels in or beside a hole go through the C game's arithmetic.
        local quick = abs(area) >= 0.05
        local ux, uy, uz, vx, vy, vz = bx - ax, by - ay, bz - az, cx - ax, cy - ay, cz - az
        for y = y0, y1 do
          local ty = F(F(y + 0.5) - sy0)
          for x = x0, x1 do
            local tx = txs[x - x0]
            local reached = not quick
            if quick then
              local q1, q2 = (e2x * ty - e2y * tx) / -area, (e1x * ty - e1y * tx) / area
              local X, Y, Z = ax + ux * q1 + vx * q2, ay + uy * q1 + vy * q2, az + uz * q1 + vz * q2
              for q = 1, n do
                local h = near[q]
                local dx, dy, dz = X - hx[h], Y - hy[h], Z - hz[h]
                if dx * dx + dy * dy + dz * dz < edge2[q] then reached = true; break end
              end
            end
            local w1, w2, w0
            if reached then
              w1 = F(F(F(e2x * ty) - F(e2y * tx)) / -area)
              w2 = F(F(F(e1x * ty) - F(e1y * tx)) / area)
              w0 = F(F(1 - w1) - w2)
            end
            if reached and not (w0 < -slack or w1 < -slack or w2 < -slack) then
              local X = F(F(F(ax * w0) + F(bx * w1)) + F(cx * w2))
              local Y = F(F(F(ay * w0) + F(by * w1)) + F(cy * w2))
              local Z = F(F(F(az * w0) + F(bz * w1)) + F(cz * w2))
              local v = 1.0
              for q = 1, n do
                local h = near[q]
                local dx, dy, dz = F(X - hx[h]), F(Y - hy[h]), F(Z - hz[h])
                local d = F(sqrt(F(F(F(dx * dx) + F(dy * dy)) + F(dz * dz))))
                if d < scale_of[q] then
                  local c = F(base[q] + F(F(c026 * d) / scale_of[q]))
                  if c < v then v = c end
                end
              end
              local value = floor(F(F(v * 255) + F(0.5)))
              local at = y * HOLE_TEX + x
              if value < (px[at] or 255) then px[at] = value; rows[y] = true end
            end
          end
        end
      end
    end
  end
  -- the texture's bytes: four equal channels a texel, row by row
  local char = string.char
  local blank = string.rep("\255", HOLE_TEX * 4)
  local out, piece, bytes = {}, {}, {}
  for y = 0, HOLE_TEX - 1 do
    if rows[y] then
      for c = 0, 7 do
        for x = 0, 63 do
          local q = px[y * HOLE_TEX + c * 64 + x] or 255
          local o = x * 4
          bytes[o + 1], bytes[o + 2], bytes[o + 3], bytes[o + 4] = q, q, q, q
        end
        piece[c + 1] = char(table.unpack(bytes, 1, 256))
      end
      out[y + 1] = table.concat(piece)
    else
      out[y + 1] = blank
    end
  end
  local tex = cw.t3_texture_new(HOLE_TEX, HOLE_TEX, table.concat(out))
  if tex then cw.set(tex, "t3_texture", "flip_y", false) end -- the glTF atlas's convention: row 0 at v = 0
  return tex
end

local function make_ship_model(i)
  local s = G.ships[i]
  local n = cw.node_new("Node3D", i < CAPTAINS and "Captain" or i == 4 and "Merchant" or "Patrol")
  cw.node_add_child(G.world, n)
  local model = instantiate("res://models/galleon.glb")
  if model then
    local qx, qy, qz, qw = cw.t3_quat_from_euler(0, PI, 0, cw.T3_YXZ)
    cw.set(model, "t3_object", "quaternion", { x = qx, y = qy, z = qz, w = qw })
    model_shadows(model)
    s.canvas = find_canvas(model)
    -- each ship's canvas its own material (the sails tear by its own hull), cutting the shared hole mask
    if s.canvas and cw.get(s.canvas, "t3_mesh", "material_count") > 0 then
      if not G.hole_mask then G.hole_mask = build_hole_mask(s.canvas) end
      if G.hole_mask then
        local own = cw.t3_material_clone(cw.peek(cw.get(s.canvas, "t3_mesh", "materials"), "ptr", 0))
        cw.t3_material_set_texture(own, cw.T3_ALPHA_MAP, G.hole_mask)
        cw.set(own, "t3_material", "alpha_test", 0.04)
        cw.t3_mesh_set_material(s.canvas, 0, own) -- the slot keeps it
        cw.t3_release(own)
      end
    end
    cw.t3_object_add(cw.node3d_object(n), model)
    cw.t3_release(model)
  end
  s.sail_b = ship_fitting(n, "ExtraStaysail", "res://models/upgrade-sail.glb", 0, 1.4, 1.0)
  s.flag = make_standard(n, i, 0, 5.5, -.75)
  s.hull_upgrade = ship_fitting(n, "HullWales", "res://models/upgrade-hull.glb", 0, .15, 0)
  s.gun_left = ship_fitting(n, "PortGuns", "res://models/upgrade-cannons.glb", -1.05, .55, 0)
  cw.node3d_set_rotation(s.gun_left, 0, PI, 0)
  s.gun_right = ship_fitting(n, "StarboardGuns", "res://models/upgrade-cannons.glb", 1.05, .55, 0)
  return n
end

local CARGO_MODELS = { [0] = "res://models/cargo-timber.glb", "res://models/cargo-iron.glb", "res://models/cargo-treasure.glb" }
local function make_good(i)
  sim.position_good(i)
  local g = G.goods[i]
  local n = cw.node_new("Node3D", "Cargo")
  cw.node_add_child(G.cargo_root, n)
  for k = 0, 2 do
    local a = cw.node_new("Node3D", "CargoAppearance"); g.appearance[k] = a; cw.node_add_child(n, a)
    local model = instantiate(CARGO_MODELS[k])
    if model then
      model_shadows(model); no_cast_shadow(model); cw.t3_object_add(cw.node3d_object(a), model); cw.t3_release(model)
    end
    cw.node_set(a, "visible", k == g.kind)
  end
  cw.node3d_set_scale(n, 1.25, 1.25, 1.25)
  g.node = n
end

-- smooth value noise in 0..1 over the water's 1 m grid: a hashed lattice 15 m apart and a finer one 6 m apart,
-- interpolated with smoothstep (no period inside the 144 m rectangle)
local function lattice(x, z, seed)
  local h = (((x & 0xffffffff) * 0x8da6b343) ~ ((z & 0xffffffff) * 0xd8163841) ~ seed) & 0xffffffff
  h = h ~ (h >> 13); h = (h * 0x5bd1e995) & 0xffffffff; h = h ~ (h >> 15)
  return F((h & 0xffff) / F(65535.0))
end
local function value_noise(x, z, cell, seed)
  x = F(x / cell); z = F(z / cell)
  local ix, iz = floor(x), floor(z)
  local fx_, fz = F(x - ix), F(z - iz)
  fx_ = F(F(fx_ * fx_) * F(3 - F(2 * fx_))); fz = F(F(fz * fz) * F(3 - F(2 * fz)))
  local a, b, c, d = lattice(ix, iz, seed), lattice(ix + 1, iz, seed), lattice(ix, iz + 1, seed), lattice(ix + 1, iz + 1, seed)
  local top = F(a + F(F(b - a) * fx_))
  return F(top + F(F(F(c + F(F(d - c) * fx_)) - top) * fz))
end
local function sea_patches(x, z)
  local n = F(F(F(.7) * value_noise(x + 0.0, z + 0.0, 15.0, 0x51a1)) + F(F(.3) * value_noise(x + 0.0, z + 0.0, 6.0, 0x9e37)))
  n = clampf(F(F(n - F(.3)) / F(.45)), 0.0, 1.0)
  return F(F(n * n) * F(3 - F(2 * n)))
end

-- The palms and the undergrowth lean downwind and sway (cartwheel/foliage.h, on the GPU): the sailing wind seen on
-- the islands as well as on the sea, gusts running over a grove along it. Set after the light is baked onto them (the
-- baked shadows stay; the sway is small, about 12 cm at a palm's crown). The leans are in model units (a palm model is
-- 9.2 tall, drawn at about a third of that; the undergrowth model 0.84, drawn about 1.3 times).
local function foliage_off(o)
  if object_type(o) == T3_MESH then
    local materials = cw.get(o, "t3_mesh", "materials")
    for i = 0, cw.get(o, "t3_mesh", "material_count") - 1 do cw.foliage_remove(cw.peek(materials, "ptr", i)) end
  end
  for i = 0, child_count(o) - 1 do foliage_off(child(o, i)) end
end
local function scenery_sway()
  local env = G.environment
  if G.sw_still_plants ~= 0 then -- sw still_plants 1: no wind on the plants (the control of the sway check and its cost)
    for i = 0, cw.node_child_count(env) - 1 do foliage_off(cw.node3d_object(cw.node_child(env, i))) end
    return
  end
  local palm_desc, bush = cw.foliage_default(), cw.foliage_default()
  local wx, wz = cw_sin(sim.wind_to()), cw_cos(sim.wind_to())
  palm_desc.wind.direction[1], bush.wind.direction[1] = wx, wx
  palm_desc.wind.direction[2], bush.wind.direction[2] = wz, wz
  palm_desc.height = 9.2; palm_desc.wind.strength = .35; palm_desc.wind.frequency = .4; palm_desc.wind.gust = .5; palm_desc.wind.gust_scale = 14
  bush.height = .84; bush.wind.strength = .06; bush.wind.frequency = .6; bush.wind.gust = .5; bush.wind.gust_scale = 14
  for i = 0, cw.node_child_count(env) - 1 do
    local n = cw.node_child(env, i)
    local name = cw.node_name(n)
    if name == "Palm" then cw.foliage_apply_tree(cw.node3d_object(n), palm_desc)
    elseif name == "Undergrowth" then cw.foliage_apply_tree(cw.node3d_object(n), bush) end
  end
end
M.scenery_sway = scenery_sway

local function set_cast_shadow(o, on)
  local t = object_type(o)
  if t == T3_MESH or t == T3_SKINNED_MESH then cw.t3_object_set(o, "cast_shadow", on) end
  for i = 0, child_count(o) - 1 do set_cast_shadow(child(o, i), on) end
end
-- Graphics settings. The island, the harbors and the plants never draw into the sun's shadow map: their light and
-- shadows are baked (static_mesh above). The Sun shadows setting keeps a real-time shadow map for what moves (ships,
-- flags, cargo) on Medium and up; on Very Low and Low there is none and the ships take a blob shadow on the water.
-- Scenery detail: the palms, undergrowth and shore rocks at the packer's quarter, half or full triangle count.
local function apply_graphics()
  local lod = scenery_lod_now()
  for i = 0, G.n_scenery_lod - 1 do cw.gltf_instance_set_lod(G.scenery_lod[i], lod) end
  -- With the map's light baked, the island, the harbors and the plants on them are in the lightmap's shadows, so
  -- none of them draws into the sun's shadow map; the sun's real-time shadow is for what moves (the ships, the
  -- cargo, the flags), and on Very Low and Low the ships take a blob shadow on the water instead of it.
  local sun = cw.gfx_get(G.lever_sun_shadows) > 0
  local baked = G.lightmap ~= nil
  for i = 0, G.n_scenery_lod - 1 do set_cast_shadow(G.scenery_lod[i], not baked) end
  for i = 0, CAPTAINS do
    if G.big_scenery[i] then cw.t3_object_set(G.big_scenery[i], "cast_shadow", not baked and sun) end
  end
  local light = cw.node_get(G.world, "Sun")
  if light and cw.node_valid(light) then cw.node_set(light, "shadow", sun or not baked) end
  G.blob_shadows = not sun and baked
  local streaks = cw.quality_get() > cw.QUALITY_VERY_LOW
  if G.wind_streaks and cw.node_valid(G.wind_streaks) then
    cw.node_set(G.wind_streaks, "visible", streaks); cw.node_set(G.wind_streaks, "emitting", streaks)
  end
end
M.apply_graphics = apply_graphics

local function build_map_scene()
  if G.seabed_body and cw.body3d_valid(G.seabed_body) then cw.body3d_destroy(G.seabed_body) end
  if G.seabed_field then cw.heightfield3d_destroy(G.seabed_field) end
  if G.environment and cw.node_valid(G.environment) then cw.node_free(G.environment) end
  G.environment = cw.node_new("Node3D", "Environment"); cw.node_add_child(G.world, G.environment)
  for i = 0, CAPTAINS do G.big_scenery[i] = nil end
  sim.prepare_ports(); make_coast(); sim.navigation_init()
  if G.active_map == 0 then
    local lava = cw.node_new("Node3D", "CraterLava"); cw.node_add_child(G.environment, lava)
    local model = instantiate("res://models/crater-lava.glb")
    if model then cw.t3_object_add(cw.node3d_object(lava), model); cw.t3_release(model) end
  end
  E.warning = 0
  E.plume = fx.volcano_plume(G.environment)
  local wind = sim.wind_to()
  cw.node_set_vec3(E.plume, "gravity", F(F(.25) * cw_sin(wind)), .12, F(F(.25) * cw_cos(wind))) -- the ash drifts downwind
  cw.node_set(E.plume, "visible", G.active_map == 0)
  cw.node_set(E.plume, "emitting", G.active_map == 0)
  G.wind_streaks = fx.wind_streaks_new(G.environment)
  for i = 0, ROCKFALLS - 1 do
    local n = cw.node_new("Node3D", "VolcanicRock"); cw.node_add_child(G.environment, n)
    local model = instantiate("res://models/rock0.glb")
    if model then model_shadows(model); cw.t3_object_add(cw.node3d_object(n), model); cw.t3_release(model) end
    cw.node3d_set_scale(n, .38, .38, .38)
    cw.node_set(n, "visible", false); E.rocks[i] = n
  end
  for i = 0, CAPTAINS - 1 do make_port(i) end
  -- the map's baked light (tools: the pirates_bake command writes it); without it the island and harbors draw lit in
  -- real time as before, casting into the sun's shadow map
  if G.lightmap then cw.lightmap_free(G.lightmap) end
  G.lightmap = nil
  if not G.no_lightmap then G.lightmap = cw.lightmap_load(G.active_map ~= 0 and "lightmaps/lagoon.cwlm" or "lightmaps/shoals.cwlm") end
  if G.lightmap then cw.lightmap_apply_shaded(cw.scene_app_tree(), G.world, G.lightmap, 1, cw.LIGHTMAP_BAKED) end
  scenery_sway()
  -- The water rectangle is 144 x 108 metres. Ease the ocean swells down
  -- over the last eight metres of shallow water; CPU buoyancy shares it.
  local shelter = {}
  local c055, c045 = F(.55), F(.45)
  -- Each shoreline's box, grown by those eight metres: outside all three the swells are whole (t is 1), with no
  -- need to measure how far out a point is.
  local reach = {}
  do
    local shore = shores[G.active_map]
    for k = 0, 2 do
      local p, x0, z0, x1, z1 = shore.polygons[k], 1e9, 1e9, -1e9, -1e9
      for i = 0, shore.N[k] - 1 do
        local px, pz = p[i][1], p[i][2]
        if px < x0 then x0 = px end; if px > x1 then x1 = px end
        if pz < z0 then z0 = pz end; if pz > z1 then z1 = pz end
      end
      local o = k * 4
      reach[o + 1], reach[o + 2], reach[o + 3], reach[o + 4] = x0 - 8.01, z0 - 8.01, x1 + 8.01, z1 + 8.01
    end
  end
  for z = 0, 108 do
    local row, pz = z * 145, z - 54.0
    for x = 0, 144 do
      local px = x - 72.0
      local t = 1.0
      if (px > reach[1] and px < reach[3] and pz > reach[2] and pz < reach[4]) or (px > reach[5] and px < reach[7] and pz > reach[6] and pz < reach[8])
         or (px > reach[9] and px < reach[11] and pz > reach[10] and pz < reach[12]) then
        t = clampf(F(-coast_distance(px, pz) / 8.0), 0.0, 1.0)
      end
      -- Patches of calmer and rougher sea, about 15 m across: the chop's crests (and the foam on them) gather in
      -- drifts instead of lying in the waves' regular diagonal bands.
      shelter[row + x + 1] = F(F(F(t * t) * F(3 - F(2 * t))) * F(c055 + F(c045 * sea_patches(x, z))))
    end
  end
  cw.water_set_wave_mask(G.water, shelter, 145, 109)
  cw.water_rebake_floor(G.water)
end
M.build_map_scene = build_map_scene
function M.build_map() build_map_scene(); apply_graphics() end

function M.setup()
  G.world = cw.node_get(cw.tree_root(cw.scene_app_tree()), "Root")
  G.water = cw.node_get(G.world, "Water")
  G.camera = cw.node_get(G.world, "Camera")
  cw.node3d_look_at(G.camera, 0, 0, 2, 0, 1, 0)
  fx.init(G.world)
  M.build_map()
  for i = 0, SHIPS - 1 do G.ships[i].root = make_ship_model(i) end
  for i = 0, SHIPS - 1 do cw.water_refraction_hide(G.water, G.ships[i].root) end
  G.cargo_root = cw.node_new("Node3D", "CargoGroup"); cw.node_add_child(G.world, G.cargo_root)
  cw.water_refraction_hide(G.water, G.cargo_root)
  G.ship_shadows = cw.splats_new(G.world, "ShipShadows", cw.SPLATS_SHADOW, SHIPS)
  for i = 0, GOODS - 1 do make_good(i) end
  for i = 0, SHOTS - 1 do
    local b = G.shots[i]
    b.node = cw.node_new("Node3D", "Cannonball")
    cw.node_add_child(G.world, b.node)
    part(b.node, "Ball", "SPHERE", 0, 0, 0, 0.32, 0.32, 0.32, 0x323538ff, false)
    cw.node_set(b.node, "visible", false)
  end
  cw.water_rebake_floor(G.water)
end

-- Each frame: the simulation's state onto the nodes, in the C game's 32-bit floats (a ship a hair off its place
-- shades a pixel of its outline differently). Nothing here makes a table or a string.
local C0009, C002, C0025, C003, C004, C005, C008 = F(.009), F(.02), F(.025), F(.03), F(.04), F(.05), F(.08)
local C01, C012, C014, C015, C016, C018, C02, C04, C05 = F(.1), F(.12), F(.14), F(.15), F(.16), F(.18), F(.2), F(.4), F(.5)
local C065, C07, C074, C078, C09, C11, C13, C16, C17, C22, C42, C58 = F(.65), F(.7), F(.74), F(.78), F(.9), F(1.1), F(1.3), F(1.6), F(1.7), F(2.2), F(4.2), F(5.8)
local HALF_PI = F(PI / 2)
function M.sync_visuals()
  local water = G.water
  local wt = cw.water_time(water)
  local wtf = F(wt)
  local wt3, wt17, wt13 = F(wtf * 3), F(wtf * C17), F(wtf * C13)
  local downwind = F(sim.wind_to() - HALF_PI)
  local wind = sim.wind_to()
  local tick = G.tick
  for i = 0, CAPTAINS - 1 do
    local flag = G.harbor_flags[i]
    cw.node_set(flag, "visible", G.state == TITLE or G.ships[i].active)
    -- every flag streams downwind (the standard's fly points along its +x)
    cw.node3d_set_rotation(flag, F(C012 * cw_sin(F(wt3 + i))), F(F(downwind - sim.port_yaw(i)) + F(C01 * cw_sin(F(wt17 + i)))), 0)
  end
  local flying = G.active_map == 0 and E.warning > 0 and E.warning <= 90
  for i = 0, ROCKFALLS - 1 do
    local rock = E.rocks[i]
    cw.node_set(rock, "visible", flying)
    if flying then
      local t = F(1 - F(E.warning / 90.0))
      local rest = F(1 - t)
      local x, z = F(25 + F(F(E.x[i] - 25) * t)), F(-10 + F(F(E.z[i] + 10) * t))
      local y = F(F(7 * rest) + F(F(18 * t) * rest))
      cw.node3d_set_position(rock, x, y, z)
      cw.node3d_set_rotation(rock, F(F(t * 7) + i), F(t * 5), F(t * 9))
    end
  end
  for i = 0, SHIPS - 1 do
    local s = G.ships[i]
    if s.active then
      local _, height, nx, _, nz = cw.water_sample_at(water, s.x, s.z, wt)
      if s.respawn ~= 0 then
        local age = (i < CAPTAINS and 120 or 240) - s.respawn
        local t = clampf(F(age / 90.0), 0.0, 1.0)
        cw.node_set(s.root, "visible", t < 1)
        cw.node3d_set_position(s.root, s.x, F(F(height + C015) - F(F(C58 * t) * t)), s.z)
        cw.node3d_set_rotation(s.root, F(C02 * t), s.yaw, F((i & 1 ~= 0 and C11 or -C11) * t))
      else
        -- Damage shows on the hull: below full health a ship sits lower in the water (up to 0.4 m), lists toward the
        -- side it was hit on (up to 9 degrees) and dips its bow; under half its hull it trails dark smoke.
        local max_hp = (i == 5 and G.mode == VOYAGE) and 75 + 25 * G.humans or 100 + 18 * s.hull
        local dmg = clampf(F(1 - F(s.hp / max_hp)), 0.0, 1.0)
        local side = G.list_side[i]
        local list = F(F((side ~= 0 and side or 1) * C016) * dmg)
        cw.node3d_set_position(s.root, s.x, F(F(height + C015) - F(C04 * dmg)), s.z)
        -- Resolve the surface slope into the ship's local axes before yawing.
        local sy, cy = cw_sin(s.yaw), cw_cos(s.yaw)
        cw.node3d_set_rotation(s.root, F(F(-F(F(nz * cy) + F(nx * sy)) * C065) + F(C005 * dmg)), s.yaw,
          F(F(F(F(nx * cy) - F(nz * sy)) * C065) + list))
        if dmg > 0.5 and G.state == PLAYING and tick - G.smoke_tick[i] >= (dmg > 0.75 and 9 or 16) then
          G.smoke_tick[i] = tick
          fx.damage_smoke(F(s.x - F(sy * C04)), F(height + C22), F(s.z - F(cy * C04)))
        end
        cw.node3d_set_rotation(s.flag, F(C012 * cw_sin(F(wt3 + i))), F(cw.wrap_angle(F(downwind - s.yaw)) + F(C01 * cw_sin(F(wt17 + i)))), 0)
        -- The sails fill with the wind they get: full and steady running or on a reach, slack and shivering when the
        -- ship beats into the wind (the canvas's one morph target is the wind-filled shape)
        local fill = G.sw_no_wind ~= 0 and 1.0 or clampf(F(F(cw_cos(F(s.yaw - wind)) + 1) / C09), 0.0, 1.0)
        local canvas = s.canvas
        local weight = -1.0
        if canvas then
          weight = F(F(F(C018 + F(C074 * fill)) + F(F(C003 + F(C014 * F(1 - fill))) * cw_sin(F(F(wtf * F(C42 - F(C16 * fill))) + i))))
            + F(C004 * cw_sin(F(wt13 + F(i * C07)))))
        end
        G.canvas_weights[i] = weight
        -- Holes torn in the sails: none above 80 % hull, then the first few open and widen, more follow down to the last
        local cut = dmg < C02 and C004 or F(C012 + F(C078 * clampf(F(F(dmg - C02) / C07), 0.0, 1.0)))
        G.hole_cut[i] = cut
        if canvas then
          cw.poke(cw.get(canvas, "t3_mesh", "morph_influences"), "f32", 0, weight)
          if cw.get(canvas, "t3_mesh", "material_count") > 0 then
            local material = cw.peek(cw.get(canvas, "t3_mesh", "materials"), "ptr", 0)
            if cw.get(material, "t3_material", "alpha_test") ~= cut then cw.set(material, "t3_material", "alpha_test", cut) end
          end
        end
      end
    end
  end
  -- Very Low and Low: no sun shadow map, so each ship lays a soft blob shadow on the water, cast the way the sun
  -- falls (its mast and sails reach about 3 m up), and nothing sails without a shadow
  local shadows = G.ship_shadows
  cw.splats_begin(shadows)
  if G.blob_shadows then
    local sun = cw.node3d_global_transform(cw.node_get(G.world, "Sun"))
    local lx, ly, lz = -cw.peek(sun, "f32", 8), -cw.peek(sun, "f32", 9), -cw.peek(sun, "f32", 10) -- the direction the light travels
    local reach = ly < -C02 and F(3.0 / -ly) or 15.0
    local ox, oz = F(F(lx * reach) * C05), F(F(lz * reach) * C05)
    for i = 0, SHIPS - 1 do
      local s = G.ships[i]
      if s.active and s.respawn == 0 then
        local h = cw.water_height_at(water, s.x, s.z, wt)
        cw.splats_add(shadows, F(s.x + ox), h, F(s.z + oz), 6.4, 3.0, s.yaw, 0, 0, 0, 0, .42)
      end
    end
  end
  cw.splats_end(shadows)
  local t25, t9, t2 = F(tick * C0025), F(tick * C0009), F(tick * C002)
  for i = 0, GOODS - 1 do
    local g = G.goods[i]
    if g.active then
      local kind, appearance = g.kind, g.appearance
      cw.node_set(appearance[0], "visible", kind == 0)
      cw.node_set(appearance[1], "visible", kind == 1)
      cw.node_set(appearance[2], "visible", kind == 2)
      local h = cw.water_height_at(water, g.x, g.z, wt)
      cw.node3d_set_position(g.node, g.x, F(h + C008), g.z)
      cw.node3d_set_rotation(g.node, F(C012 * cw_sin(F(t25 + i))), F(i * 2 + F(C012 * cw_sin(F(t9 + i)))), F(C01 * cw_cos(F(t2 + i))))
    end
  end
  local flat = G.flat_shots ~= 0
  for i = 0, SHOTS - 1 do
    local b = G.shots[i]
    if b.active then
      local h = cw.water_height_at(water, b.x, b.z, wt)
      local y = flat and C07 or sim.shot_arc_height(b.life)
      if y > G.shot_peak then G.shot_peak = y end
      cw.node3d_set_position(b.node, b.x, F(h + y), b.z)
    end
  end
end

return M
