-- Crawler in Lua: mazebuild.c and mazebuild.h, a floor's still scenery built under one node (../c/src/mazebuild.h
-- says what is under it). Render only: nothing here feeds the rules.
--
--   mazebuild.lin(r, g, b) -> r, g, b                      mb_lin: screen colour to linear
--   mazebuild.chr_load(path) -> c, or nil (logged)         mb_chr_load: a .cwchar read into geometries
--       c.nclip, c.ngroup, c.nf[0..3], c.first[0..3], c.total, c.geo[g][f] (g 0 the lit surface, 1 the glow; a
--       t3_geometry or nil), c.lo_y, c.hi_y, c.rad
--   mazebuild.chr_free(c), mazebuild.darken_tops(c, k)     mb_chr_free, mb_darken_tops
--   mazebuild.kit(theme, part) -> path                     mazebuild_kit
--   mazebuild.build(parent, m) -> b                        mazebuild_build: the built table (C's mb_built):
--       b.node, b.m, b.theme, b.wall[v] (an instance record, below), b.nwall[v], b.wx[v][i], b.wy[v][i], b.wr[v][i],
--       b.torch, b.torch_glow, b.decor, b.wall_mat, b.wall_sy, b.lm
--   mazebuild.lightmap(tree, b, nil) -> ok                 mazebuild_lightmap: loads the floor's shipped bake
--   mazebuild.light_at(b, x, z) -> r, g, b                 mazebuild_light_at
--   mazebuild.free(b)                                      mazebuild_free
--
-- Where this departs from the C:
--   * The native bake path (a bake_path given: cw_lightmap_bake, build_lights, the .hash file) and
--     mazebuild_bake_hash are not ported: a cart loads the shipped bake.
--   * An instanced mesh is kept as a record (mazebuild.inst): the mesh, its two instance attributes, their float
--     arrays and two Lua tables the frame's matrices and colours are staged in; M.done writes them with one cw.poke
--     each (t3_instanced_mesh_set_matrix_at and set_color_at are a memcpy into those arrays in three.c, so the bytes
--     are the same). The matrix is composed in Lua as t3_mat4_compose does it, every operation rounded to 32 bits.
--   * b.wm[v] keeps the walls' matrices as built (16 numbers a wall): the view copies them each frame instead of
--     composing the same numbers again; b.wpx[v][i], b.wpz[v][i] are the walls' world places (mz_wx, mz_wz).
--   * mb_darken_tops with k = 1 (the only value the game passes) multiplies nothing (x * 1.0f is x): it only
--     moves the colour attribute's version, as the C does.
local cw = cw
local st = require "state"
local maze = require "maze"

local F = math.fround
local floor, sqrt = math.floor, math.sqrt
local unpack = string.unpack
local cw_sin, cw_cos, cw_pow, poke = cw.sin, cw.cos, cw.pow, cw.poke
local mz_wx, mz_wz, mz_in = maze.wx, maze.wz, maze.in_
local MZ_MAX, MZ_TILE, MZ_THEMES = st.MZ_MAX, st.MZ_TILE, st.MZ_THEMES
local T_WALL, T_VOID = st.T_WALL, st.T_VOID
local T3_FLOAT32, T3_UINT16, T3_UINT32 = cw.T3_FLOAT32, cw.T3_UINT16, cw.T3_UINT32
local A_POSITION, A_NORMAL, A_UV, A_COLOR = cw.T3_ATTR_POSITION, cw.T3_ATTR_NORMAL, cw.T3_ATTR_UV, cw.T3_ATTR_COLOR

local M = {}

local MB_WALL_H = F(1.2) -- the walls' height (the kit's), the rock's top
local MB_VARIANTS = 3
local MB_MAXF, MB_MAXG, MB_MAXC = 24, 2, 4
M.WALL_H, M.VARIANTS, M.MAXF, M.MAXG, M.MAXC = MB_WALL_H, MB_VARIANTS, MB_MAXF, MB_MAXG, MB_MAXC

local function clampi(v, lo, hi) if v < lo then return lo end if v > hi then return hi end return v end

-- mb_lin
local L_CUT, L_DIV, L_ADD, L_SCALE, L_POW = F(0.04045), F(12.92), F(0.055), F(1.055), F(2.4)
local function lin1(c)
  c = F(c)
  if c <= L_CUT then return F(c / L_DIV) end
  return cw_pow(F(F(c + L_ADD) / L_SCALE), L_POW)
end
local function lin(r, g, b) return lin1(r), lin1(g), lin1(b) end
M.lin = lin

-- ── bytes and floats ────────────────────────────────────────────────────

-- n floats at byte offset off (from 0) of a string, into out[1..n] (a new table when out is nil)
local function floats_str(s, off, n, out)
  out = out or {}
  local i, p = 0, off + 1
  while i + 8 <= n do
    out[i + 1], out[i + 2], out[i + 3], out[i + 4], out[i + 5], out[i + 6], out[i + 7], out[i + 8] = unpack("<ffffffff", s, p)
    i, p = i + 8, p + 32
  end
  while i < n do
    out[i + 1] = unpack("<f", s, p)
    i, p = i + 1, p + 4
  end
  return out
end
-- n floats of a C array the engine gave
local function floats_of(ptr, n, out) return floats_str(cw.bytes(ptr, n * 4), 0, n, out) end
-- a block of n floats from t[1..n]
local function fbuf(t, n)
  local b = cw.buffer(n * 4)
  poke(b, "f32", 0, t, n)
  return b
end
M.floats_str, M.floats_of, M.fbuf = floats_str, floats_of, fbuf

local function attributes(g) return cw.get(g, "t3_geometry", "attributes") end
local function attr_count(a) return cw.get(a, "t3_attribute", "count") end
local function version_bump(a) cw.set(a, "t3_attribute", "version", cw.get(a, "t3_attribute", "version") + 1) end
M.attributes, M.attr_count, M.version_bump = attributes, attr_count, version_bump

-- ── instanced meshes ───────────────────────────────────────────────────

-- t3_mat4_compose into T[o + 1 .. o + 16] (three.c's order of operations)
local function compose(T, o, px, py, pz, qx, qy, qz, qw, sx, sy, sz)
  local x2, y2, z2 = F(qx + qx), F(qy + qy), F(qz + qz)
  local xx, xy, xz = F(qx * x2), F(qx * y2), F(qx * z2)
  local yy, yz, zz = F(qy * y2), F(qy * z2), F(qz * z2)
  local wx, wy, wz = F(qw * x2), F(qw * y2), F(qw * z2)
  T[o + 1] = F(F(1.0 - F(yy + zz)) * sx); T[o + 2] = F(F(xy + wz) * sx); T[o + 3] = F(F(xz - wy) * sx); T[o + 4] = 0.0
  T[o + 5] = F(F(xy - wz) * sy); T[o + 6] = F(F(1.0 - F(xx + zz)) * sy); T[o + 7] = F(F(yz + wx) * sy); T[o + 8] = 0.0
  T[o + 9] = F(F(xz + wy) * sz); T[o + 10] = F(F(yz - wx) * sz); T[o + 11] = F(F(1.0 - F(xx + yy)) * sz); T[o + 12] = 0.0
  T[o + 13] = px; T[o + 14] = py; T[o + 15] = pz; T[o + 16] = 1.0
end
M.compose = compose

-- the record of an instanced mesh (its colour buffer must exist: one t3_instanced_mesh_set_color_at made it)
local function inst(im, cap)
  local am = cw.get(im, "t3_instanced_mesh", "instance_matrix")
  local ac = cw.get(im, "t3_instanced_mesh", "instance_color")
  return { im = im, am = am, ac = ac, ma = cw.t3_attribute_f32(am), ca = cw.t3_attribute_f32(ac), cap = cap,
           M = {}, C = {}, colored = false, n = 0,
           mv = cw.get(am, "t3_attribute", "version"), cv = cw.get(ac, "t3_attribute", "version") }
end
M.inst = inst

local function static_im(parent, name, g, mat, n, baked, mesh_node)
  local cap = n > 1 and n or 1
  local im = cw.t3_instanced_mesh_new(g, mat, cap)
  cw.t3_object_set(im, "cast_shadow", false)
  cw.t3_object_set(im, "receive_shadow", false)
  for i = 0, cap - 1 do cw.t3_instanced_mesh_set_color_at(im, i, 1, 1, 1) end -- (makes the colour buffer)
  local r = inst(im, cap)
  cw.set(r.am, "t3_attribute", "usage", cw.T3_DYNAMIC_DRAW)
  cw.set(r.ac, "t3_attribute", "usage", cw.T3_DYNAMIC_DRAW)
  cw.t3_instanced_mesh_set_bounding_sphere(im, 0, 0, 0, 200)
  mesh_node(parent, name, im, baked)
  cw.set(im, "t3_instanced_mesh", "count", n)
  cw.t3_release(g); cw.t3_release(mat) -- the mesh holds them
  cw.t3_release(im)                    -- the node holds it
  return r
end

-- ── .cwchar (tools/blender/cwchar_lib.py writes them) ──────────────────

local function rd32(s, off) return (unpack("<I4", s, off + 1)) end

-- a file of the cart as a string (nil when missing), read once and kept. cw_vfs_read gives malloc'd memory, which
-- only C's free() may release; the Lua API has cw.free (cw_free), which takes memory from cw_alloc only and, given
-- this, frees from a wrong address and breaks the heap (the cart trapped a few model loads later). So each file's
-- block is never freed, and read once: the cart's files are what it can leak, about 16 MB.
local files = {}
local function read(path)
  local s = files[path]
  if s == nil then
    local buf, len = cw.vfs_read(path)
    s = buf and cw.bytes(buf, len) or false
    files[path] = s
  end
  return s or nil
end
M.read = read

function M.chr_load(path)
  local s = read(path)
  local len = s and #s or 0
  if not s or len < 16 or s:sub(1, 4) ~= "CWCH" then
    cw.error("crawler: cannot read the model " .. path)
    return nil
  end
  local c = { nclip = rd32(s, 8), ngroup = math.min(rd32(s, 12), MB_MAXG), nf = { [0] = 0, 0, 0, 0 }, first = { [0] = 0, 0, 0, 0 }, total = 0,
              geo = { [0] = {}, {} }, lo_y = F(1e9), hi_y = F(-1e9), rad = 0.0 }
  local p = 16
  for k = 0, rd32(s, 8) - 1 do
    local n = rd32(s, p)
    if k < MB_MAXC then c.nf[k] = n; c.first[k] = c.total end
    c.total = c.total + n
    p = p + 4
  end
  local lo_y, hi_y, r2 = c.lo_y, c.hi_y, 0.0
  local pp = {}
  for g = 0, rd32(s, 12) - 1 do
    local nv, nt = rd32(s, p), rd32(s, p + 4)
    p = p + 8
    local uv, col, idx = p, p + 8 * nv, p + 20 * nv
    p = p + 20 * nv + ((nt * 6 + 3) & ~3)
    local rgb = floats_str(s, col, nv * 3)
    for v = 0, nv - 1 do
      local o = v * 3
      local r_, g_, b_ = rgb[o + 1], rgb[o + 2], rgb[o + 3]
      local emi = r_ > 1.5 or g_ > 1.5 or b_ > 1.5
      if not emi then rgb[o + 1], rgb[o + 2], rgb[o + 3] = lin(r_, g_, b_) end
    end
    local cl = fbuf(rgb, nv * 3)
    for f = 0, c.total - 1 do
      if g < MB_MAXG and f < MB_MAXF then
        local geo = cw.t3_geometry_new()
        cw.t3_geometry_set_attribute(geo, A_POSITION, cw.t3_attribute_new(T3_FLOAT32, s:sub(p + 1, p + 12 * nv), nv, 3))
        cw.t3_geometry_set_attribute(geo, A_NORMAL, cw.t3_attribute_new(T3_FLOAT32, s:sub(p + 12 * nv + 1, p + 24 * nv), nv, 3))
        cw.t3_geometry_set_attribute(geo, A_UV, cw.t3_attribute_new(T3_FLOAT32, s:sub(uv + 1, uv + 8 * nv), nv, 2))
        cw.t3_geometry_set_attribute(geo, A_COLOR, cw.t3_attribute_new(T3_FLOAT32, cl, nv, 3))
        cw.t3_geometry_set_index(geo, cw.t3_attribute_new(T3_UINT16, s:sub(idx + 1, idx + nt * 6), nt * 3, 1))
        cw.geometry_optimize_vertex_cache(geo)
        c.geo[g][f] = geo
        floats_str(s, p, nv * 3, pp)
        for v = 0, nv - 1 do
          local o = v * 3
          local x, y, z = pp[o + 1], pp[o + 2], pp[o + 3]
          if y < lo_y then lo_y = y end
          if y > hi_y then hi_y = y end
          local d = F(F(x * x) + F(z * z))
          if d > r2 then r2 = d end
        end
      end
      p = p + 24 * nv
    end
  end
  c.lo_y, c.hi_y = lo_y, hi_y
  c.rad = F(sqrt(r2))
  c.total = math.min(c.total, MB_MAXF)
  return c
end

-- a wall kit's tops darker and quieter: every vertex whose normal points up takes k of its colour, the faces keep
-- theirs
function M.darken_tops(c, k)
  k = F(k)
  for f = 0, MB_MAXF - 1 do
    local g = c.geo[0][f]
    if g then
      local at = attributes(g)
      local na, ca = at[A_NORMAL + 1], at[A_COLOR + 1]
      if na and ca then
        if k ~= 1.0 then
          local count = attr_count(ca)
          local n, colp = floats_of(cw.t3_attribute_f32(na), count * 3), cw.t3_attribute_f32(ca)
          local col = floats_of(colp, count * 3)
          for v = 0, count - 1 do
            local o = v * 3
            if n[o + 2] > F(0.6) then col[o + 1], col[o + 2], col[o + 3] = F(col[o + 1] * k), F(col[o + 2] * k), F(col[o + 3] * k) end
          end
          poke(colp, "f32", 0, col, count * 3)
        end
        version_bump(ca)
      end
    end
  end
end

function M.chr_free(c)
  for g = 0, MB_MAXG - 1 do
    for f = 0, MB_MAXF - 1 do
      if c.geo[g][f] then cw.t3_release(c.geo[g][f]); c.geo[g][f] = nil end
    end
  end
  c.total, c.nclip, c.ngroup = 0, 0, 0
end

local THEME_ID = maze.THEME_ID
function M.kit(theme, part) return "models/kit_" .. THEME_ID[clampi(theme, 0, MZ_THEMES - 1)] .. "_" .. part .. ".cwchar" end

-- ── building ────────────────────────────────────────────────────────────

local function thash(x, y, seed)
  local h = ((x & 0xffffffff) * 374761393 + (y & 0xffffffff) * 668265263 + (seed & 0xffffffff) * 2246822519) & 0xffffffff
  h = ((h ~ (h >> 13)) * 1274126177) & 0xffffffff
  return h ~ (h >> 16)
end
local function fhash(x, z, seed) return F((thash(x, z, seed) & 0xffffff) / 16777216.0) end
local function vnoise(x, z, seed)
  local ix, iz = floor(x), floor(z)
  local fx, fz = F(x - ix), F(z - iz)
  fx = F(F(fx * fx) * F(3.0 - F(2.0 * fx))); fz = F(F(fz * fz) * F(3.0 - F(2.0 * fz)))
  local a, b, c, d = fhash(ix, iz, seed), fhash(ix + 1, iz, seed), fhash(ix, iz + 1, seed), fhash(ix + 1, iz + 1, seed)
  local ux = F(1.0 - fx)
  return F(F(F(F(a * ux) + F(b * fx)) * F(1.0 - fz)) + F(F(F(c * ux) + F(d * fx)) * fz))
end
M.thash, M.fhash = thash, fhash

local function mesh_node(parent, name, mesh, baked)
  local n = cw.node_new("MeshInstance3D", name)
  cw.node_add_child(parent, n)
  cw.node_set(n, "gi_mode", baked and "STATIC" or "DYNAMIC")
  cw.mesh3d_set_procedural(n, mesh)
  return n
end

local function load_png(path, rep)
  local png = read(path)
  local tx = png and cw.t3_texture_load_memory(png)
  if not tx then return nil end
  cw.set(tx, "t3_texture", "wrap_s", cw.T3_REPEAT); cw.set(tx, "t3_texture", "wrap_t", cw.T3_REPEAT)
  cw.set(tx, "t3_texture", "repeat", { x = rep, y = rep })
  cw.set(tx, "t3_texture", "flip_y", false)
  cw.set(tx, "t3_texture", "generate_mipmaps", true)
  cw.set(tx, "t3_texture", "min_filter", cw.T3_LINEAR_MIPMAP_LINEAR)
  cw.set(tx, "t3_texture", "mag_filter", cw.T3_LINEAR)
  cw.set(tx, "t3_texture", "anisotropy", 8)
  cw.set(tx, "t3_texture", "color_space", cw.T3_SRGB_COLOR_SPACE)
  return tx
end

local function f3(a, b, c) return { [0] = F(a), F(b), F(c) } end
-- the tilesets' floor look: its texture's tile size (m), tint and roughness; the rock's colour
local TS = {
  [0] = { tile = 4.0, tint = f3(1.0, 0.97, 0.92), rough = F(0.9), rock = f3(0.06, 0.055, 0.05) },
  { tile = 4.0, tint = f3(0.85, 0.95, 0.92), rough = F(0.6), rock = f3(0.035, 0.05, 0.05) },
  { tile = 4.0, tint = f3(1.0, 0.92, 0.85), rough = F(0.8), rock = f3(0.05, 0.04, 0.035) },
  { tile = 8.0, tint = f3(1.25, 1.35, 1.3), rough = F(0.85), rock = f3(0.035, 0.045, 0.04) },
  { tile = 4.0, tint = f3(0.84, 0.8, 0.8), rough = F(0.5), rock = f3(0.07, 0.065, 0.06) }, -- (a darker floor under the checker: less pastel)
  { tile = 8.0, tint = f3(1.45, 1.15, 1.3), rough = F(0.7), rock = f3(0.04, 0.025, 0.035) }, -- (the lava's base kept below the warm kinds' edges)
}

local function solid_tile(m, x, y)
  if not mz_in(m, x, y) then return true end
  local t = m.t[y * MZ_MAX + x]
  return t == T_WALL or t == T_VOID
end
-- a floor point against a wall (its plane vertex lies on the edge or corner of a wall tile): a soft band a metre
-- wide along every wall's foot
local function against_wall(m, x, z)
  local fx, fz = F(F(x / MZ_TILE) + F(m.w * 0.5)), F(F(z / MZ_TILE) + F(m.h * 0.5))
  for dy = 0, 1 do
    for dx = 0, 1 do
      local px, pz = F(F(fx - 0.25) + F(0.5 * dx)), F(F(fz - 0.25) + F(0.5 * dy)) -- the tiles the point touches
      if solid_tile(m, floor(px), floor(pz)) then return true end
    end
  end
  return false
end
local WALL_BAND = F(0.72) -- the floor's value along a wall's foot

-- each tileset's accent laid over its floor in patches: moss in the crypt, algae in the sewers, rust in the foundry,
-- glowing lichen in the grotto, red stone in the cathedral, violet ash in the abyss (colour without darkness)
local ACC = { [0] = f3(0.75, 1.15, 0.6), f3(0.5, 1.15, 0.95), f3(1.3, 0.75, 0.45), f3(0.55, 1.2, 1.25), f3(1.3, 0.6, 0.6), f3(1.05, 0.6, 1.35) }

local function build_floor(b, m)
  local W, H = F(m.w * MZ_TILE), F(m.h * MZ_TILE)
  local pg = cw.t3_plane_geometry_new(W, H, m.w * 2, m.h * 2)
  cw.t3_geometry_apply_matrix4(pg, { 1, 0, 0, 0, 0, 0, -1, 0, 0, 1, 0, 0, 0, 0, 0, 1 }) -- face +Y
  local pa = attributes(pg)[A_POSITION + 1]
  local count = attr_count(pa)
  local pp = floats_of(cw.t3_attribute_f32(pa), count * 3)
  local col = {}
  local tint, acc = TS[b.theme].tint, ACC[b.theme]
  local s1, s2 = 11 + m.floor, 31 + m.floor
  local K0, K1 = F(0.95), F(0.1)
  local A0 = F(0.35)
  for i = 0, count - 1 do -- slow mottling in the tileset's tint, and its accent in patches
    local x, z = pp[i * 3 + 1], pp[i * 3 + 3]
    -- (quiet: the floor is the stage, never busier than what stands on it; wide, soft and a few per cent)
    local k = F(K0 + F(K1 * F(vnoise(F(x / 9), F(z / 9), s1) - 0.5)))
    local t = F(F(vnoise(F(x / 8), F(z / 8), s2) - 0.5) * 2.0)
    if t < 0.0 then t = 0.0 end
    if t > 1.0 then t = 1.0 end
    local a = F(A0 * t)
    if against_wall(m, x, z) then k = F(k * WALL_BAND) end
    for c = 0, 2 do col[i * 3 + c + 1] = F(F(k * tint[c]) * F(1.0 + F(a * F(acc[c] - 1.0)))) end
  end
  cw.t3_geometry_set_attribute(pg, A_COLOR, cw.t3_attribute_new(T3_FLOAT32, fbuf(col, count * 3), count, 3))
  local gm = cw.t3_mesh_standard_material_new(0xffffff)
  cw.set(gm, "t3_material", "vertex_colors", true)
  cw.set(gm, "t3_material", "roughness", TS[b.theme].rough)
  local path = "textures/" .. THEME_ID[b.theme] .. "_floor.png"
  local tx = load_png(path, 1)
  if tx then
    cw.set(tx, "t3_texture", "repeat", { x = F(W / TS[b.theme].tile), y = F(H / TS[b.theme].tile) })
    cw.t3_material_set_texture(gm, cw.T3_MAP, tx)
    cw.t3_release(tx)
  else
    cw.error("crawler: the floor texture " .. path .. " did not load")
  end
  local mesh = cw.t3_mesh_new(pg, gm)
  local n = mesh_node(b.node, "Floor", mesh, true)
  cw.node_set(n, "lightmap_uv", "UV0") -- the plane's own uv0 is a clean [0, 1] layout
  cw.t3_release(mesh); cw.t3_release(pg); cw.t3_release(gm)
end

-- the rock's value over its colour (TS rock), and its accent in patches: crypt moss, sewer slime, foundry rust glow,
-- grotto lichen, cathedral violet, abyss ember red
local ROCK_K = F(1.6)
local ROCK_ACC = { [0] = f3(0.9, 1.3, 0.8), f3(0.7, 1.4, 1.1), f3(2.2, 1.1, 0.5), f3(0.7, 1.6, 1.5), f3(1.3, 0.8, 1.6), f3(2.6, 0.8, 0.6) }
-- a wall tile drawn as a block: one with open ground (anything not wall or void) among its eight neighbours
local function faces_open(m, x, y)
  for dy = -1, 1 do
    for dx = -1, 1 do
      if (dx ~= 0 or dy ~= 0) and mz_in(m, x + dx, y + dy) and not solid_tile(m, x + dx, y + dy) then return true end
    end
  end
  return false
end

local function box_geo(w, h, d)
  local g = cw.t3_box_geometry_new(w, h, d, 1, 1, 1)
  cw.t3_geometry_apply_matrix4(g, { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, F(h * 0.5), 0, 1 })
  local n = attr_count(attributes(g)[A_POSITION + 1])
  local c, v = {}, F(0.3)
  for i = 1, n * 3 do c[i] = v end
  cw.t3_geometry_set_attribute(g, A_COLOR, cw.t3_attribute_new(T3_FLOAT32, fbuf(c, n * 3), n, 3))
  return g
end

local WALL_K = { [0] = F(0.5), F(0.85), F(0.8), F(0.7), F(0.42), F(0.95) }
local QUARTER = F(1.5707963)

local function build_walls(b, m)
  local path = M.kit(b.theme, "wall")
  local c = M.chr_load(path)
  local have = c ~= nil
  if have then M.darken_tops(c, 1.0) end
  b.wall_sy = 1.0
  if have and c.hi_y > F(0.1) then
    local sy = F(MB_WALL_H / c.hi_y)
    b.wall_sy = sy < 1.0 and sy or 1.0
  end
  b.wall_mat = cw.t3_mesh_lambert_material_new(0xffffff) -- diffuse only: the walls fill much of the screen, so their light is cheap per pixel (stone is matte)
  cw.set(b.wall_mat, "t3_material", "vertex_colors", true)
  do -- the walls sit a step under the characters: mid-value blocks, never the brightest thing on screen
    local k = WALL_K[clampi(b.theme, 0, MZ_THEMES - 1)]
    cw.set(b.wall_mat, "t3_material", "color", { r = k, g = k, b = k })
  end

  for v = 0, MB_VARIANTS - 1 do b.nwall[v] = 0; b.wx[v], b.wy[v], b.wr[v], b.wpx[v], b.wpz[v] = {}, {}, {}, {}, {} end
  for y = 0, m.h - 1 do
    for x = 0, m.w - 1 do
      if m.t[y * MZ_MAX + x] == T_WALL and faces_open(m, x, y) then
        local h = thash(x, y, 77)
        local v = h % MB_VARIANTS
        local n = b.nwall[v]
        b.nwall[v] = n + 1
        b.wx[v][n], b.wy[v][n], b.wr[v][n] = x, y, (h >> 8) & 3
      end
    end
  end
  for v = 0, MB_VARIANTS - 1 do
    local g = have and c.total > v and cw.t3_retain(c.geo[0][v]) or box_geo(MZ_TILE, MB_WALL_H, MZ_TILE)
    local r = static_im(b.node, "Wall" .. v, g, cw.t3_retain(b.wall_mat), b.nwall[v], true, mesh_node)
    b.wall[v] = r
    local wm = {}
    for i = 0, b.nwall[v] - 1 do
      local yaw = F(b.wr[v][i] * QUARTER)
      local h = F(yaw * 0.5)
      local px, pz = mz_wx(m, b.wx[v][i]), mz_wz(m, b.wy[v][i])
      b.wpx[v][i], b.wpz[v][i] = px, pz
      compose(wm, i * 16, px, 0.0, pz, 0.0, cw_sin(h), 0.0, cw_cos(h), 1.0, b.wall_sy, 1.0)
    end
    if b.nwall[v] > 0 then poke(r.ma, "f32", 0, wm, b.nwall[v] * 16) end
    b.wm[v] = wm
    cw.set(r.im, "t3_instanced_mesh", "count", b.nwall[v])
    r.n = b.nwall[v]
  end
  if have then M.chr_free(c) end
end

-- the rock: a flat dark top over every solid tile that is not a drawn block, and a margin of it round the maze. A
-- mass of stone in the tileset's colour, mottled slowly with its accent in patches (never the black of empty space:
-- the maze is cut into rock, it does not float in a void)
local QX, QZ = { [0] = -1.0, 1.0, 1.0, -1.0 }, { [0] = -1.0, -1.0, 1.0, 1.0 }
local function build_rock(b, m)
  local MARGIN = 14
  local pos, col, nrm, idx = {}, {}, {}, {}
  local nq = 0
  local rc, racc = TS[b.theme].rock, ROCK_ACC[b.theme]
  local hs = F(MZ_TILE * 0.5)
  local top = F(MB_WALL_H - F(0.02))
  local K0, K1, K2, D1, A0 = F(0.6), F(0.55), F(0.25), F(1.7), F(0.55)
  for y = -MARGIN, m.h + MARGIN - 1 do
    for x = -MARGIN, m.w + MARGIN - 1 do
      local inside = mz_in(m, x, y)
      if not (inside and (not solid_tile(m, x, y) or (m.t[y * MZ_MAX + x] == T_WALL and faces_open(m, x, y)))) then
        local cx, cz = mz_wx(m, x), mz_wz(m, y)
        for v = 0, 3 do
          local o = (nq * 4 + v) * 3
          local p0, p2 = F(cx + F(QX[v] * hs)), F(cz + F(QZ[v] * hs))
          pos[o + 1], pos[o + 2], pos[o + 3] = p0, top, p2
          -- smooth over the corners (a corner's colour from its position, so the quads join without seams)
          local k = F(F(K0 + F(K1 * vnoise(F(p0 / 6.0), F(p2 / 6.0), 41))) + F(K2 * F(vnoise(F(p0 / D1), F(p2 / D1), 43) - 0.5)))
          local a = F(F(vnoise(F(p0 / 9.0), F(p2 / 9.0), 47) - A0) * 3.0)
          if a < 0.0 then a = 0.0 end
          if a > 1.0 then a = 1.0 end
          for c = 0, 2 do col[o + c + 1] = F(F(F(rc[c] * k) * ROCK_K) * F(1.0 + F(a * F(racc[c] - 1.0)))) end
          nrm[o + 1], nrm[o + 2], nrm[o + 3] = 0.0, 1.0, 0.0
        end
        local q, o = nq * 6, nq * 4
        idx[q + 1], idx[q + 2], idx[q + 3], idx[q + 4], idx[q + 5], idx[q + 6] = o, o + 2, o + 1, o, o + 3, o + 2
        nq = nq + 1
      end
    end
  end
  local g = cw.t3_geometry_new()
  cw.t3_geometry_set_attribute(g, A_POSITION, cw.t3_attribute_new(T3_FLOAT32, fbuf(pos, nq * 12), nq * 4, 3))
  cw.t3_geometry_set_attribute(g, A_NORMAL, cw.t3_attribute_new(T3_FLOAT32, fbuf(nrm, nq * 12), nq * 4, 3))
  cw.t3_geometry_set_attribute(g, A_COLOR, cw.t3_attribute_new(T3_FLOAT32, fbuf(col, nq * 12), nq * 4, 3))
  local ib = cw.buffer(nq * 6 * 4)
  poke(ib, "u32", 0, idx, nq * 6)
  cw.t3_geometry_set_index(g, cw.t3_attribute_new(T3_UINT32, ib, nq * 6, 1))
  local mat = cw.t3_mesh_basic_material_new(0xffffff)
  cw.set(mat, "t3_material", "vertex_colors", true)
  local mesh = cw.t3_mesh_new(g, mat)
  mesh_node(b.node, "Rock", mesh, false)
  cw.t3_release(mesh); cw.t3_release(g); cw.t3_release(mat)
end

local function glow_material() -- a glow group: its vertex colours as they are (HDR), unlit
  local m = cw.t3_mesh_basic_material_new(0xffffff)
  cw.set(m, "t3_material", "vertex_colors", true)
  return m
end

local SX, SZ = { [0] = 0.0, 1.0, 0.0, -1.0 }, { [0] = -1.0, 0.0, 1.0, 0.0 }
local TORCH_YAW = { [0] = 0.0, F(-1.5707963), F(3.1415927), F(1.5707963) }
local function build_props(b, m)
  for kind = 0, 1 do
    local n = 0
    for i = 0, m.nprop - 1 do if m.prop[i].kind == kind then n = n + 1 end end
    local c = n > 0 and M.chr_load(M.kit(b.theme, kind == 1 and "torch" or "decor")) or nil
    if c then
      -- decor: one instanced mesh per frame used would be many draws; the frames share topology, so each decor frame
      -- is its own small mesh: four at most
      local frames = kind == 1 and 1 or math.min(c.total, 4)
      for f = 0, frames - 1 do
        local nf = 0
        for i = 0, m.nprop - 1 do
          if m.prop[i].kind == kind and (kind == 1 or m.prop[i].frame % frames == f) then nf = nf + 1 end
        end
        if nf > 0 then
          for g = 0, c.ngroup - 1 do
            local nm = (kind == 1 and "Torch" or "Decor") .. f .. "_" .. g
            local mat
            if g == 0 then
              mat = cw.t3_mesh_standard_material_new(0xffffff)
              cw.set(mat, "t3_material", "vertex_colors", true)
              cw.set(mat, "t3_material", "roughness", 0.75)
            else
              mat = glow_material()
            end
            local r = static_im(b.node, nm, cw.t3_retain(c.geo[g][f]), mat, nf, g == 0, mesh_node)
            local k, T = 0, {}
            for i = 0, m.nprop - 1 do
              local p = m.prop[i]
              if p.kind == kind and (kind == 1 or p.frame % frames == f) then
                local x, z, yaw = mz_wx(m, p.x), mz_wz(m, p.y), 0.0
                if kind == 1 then -- a torch on the wall face of its side, sticking out over the floor tile
                  local sd = p.side & 3
                  x, z, yaw = F(x + F(F(SX[sd] * MZ_TILE) * 0.5)), F(z + F(F(SZ[sd] * MZ_TILE) * 0.5)), TORCH_YAW[sd]
                else
                  yaw = F(F((p.side & 3) * QUARTER) + F(fhash(p.x, p.y, 5) * F(0.6)))
                end
                local h = F(yaw * 0.5)
                compose(T, k * 16, x, 0.0, z, 0.0, cw_sin(h), 0.0, cw_cos(h), 1.0, 1.0, 1.0)
                k = k + 1
              end
            end
            poke(r.ma, "f32", 0, T, k * 16) -- (the colours are 1 already)
            version_bump(r.am)
            if kind == 1 and g == 0 then b.torch = r
            elseif kind == 1 then b.torch_glow = r
            elseif g == 0 and f == 0 then b.decor = r end
          end
        end
      end
      M.chr_free(c)
    end
  end
end

function M.build(parent, m)
  local b = { m = m, theme = clampi(m.theme, 0, MZ_THEMES - 1), wall = {}, nwall = {}, wx = {}, wy = {}, wr = {}, wpx = {}, wpz = {}, wm = {},
              wall_sy = 1.0 }
  b.node = cw.node_new("Node3D", "Level")
  cw.node_add_child(parent, b.node)
  local scene = "scenes/th_" .. THEME_ID[b.theme] .. ".cwscene"
  local light = cw.scene_instance_path(scene)
  if light and cw.node_valid(light) then
    cw.node_set_name(light, "Light")
    cw.node_add_child(b.node, light)
  else
    cw.error("crawler: the light scene " .. scene .. " did not load")
  end
  build_floor(b, m)
  build_walls(b, m)
  build_rock(b, m)
  build_props(b, m)
  return b
end

-- the baked light a thing standing at (x, z) takes, as a colour multiplier (1 where nothing was baked)
local probe_irradiance, irradiance_below = cw.lightmap_probe_irradiance, cw.lightmap_irradiance_below
local LB, LG = F(0.3), F(F(0.55) * 0.5)
local function light_at(b, x, z)
  local lm = b.lm
  if not lm then return 1.0, 1.0, 1.0 end
  local hp, er, eg, eb = probe_irradiance(lm, x, 1.2, z, 0, 0.88, 0.47)
  local hf, fr, fg, fb = irradiance_below(lm, x, 1.0, z)
  if not hp and not hf then return 1.0, 1.0, 1.0 end
  if not hp then er, eg, eb = 0.0, 0.0, 0.0 end
  if not hf then fr, fg, fb = 0.0, 0.0, 0.0 end
  local r, g, bl = F(LB + F(LG * F(er + fr))), F(LB + F(LG * F(eg + fg))), F(LB + F(LG * F(eb + fb)))
  if r > 3.0 then r = 3.0 end
  if g > 3.0 then g = 3.0 end
  if bl > 3.0 then bl = 3.0 end
  return r, g, bl
end
M.light_at = light_at

-- a mid-key floor under the characters (DESIGN.md, the look): each tileset's floor brought to about the same value, so
-- the darker stone of the deep tilesets does not sink the screen
local FLOOR_GAIN = { [0] = 1.35, 1.4, 2.2, 1.45, 2.0, 2.6 }
local DX, DY = { [0] = 1, -1, 0, 0 }, { [0] = 0, 0, 1, -1 }

-- Load the floor's shipped bake and apply it (the floor draws BAKED). false when it has none. (bake_path: the C's
-- native bake, not ported; pass nil.)
function M.lightmap(t, b, bake_path)
  if b.lm then return true end
  local path = maze.bake_path(b.m.floor)
  b.lm = cw.lightmap_load(path)
  if not b.lm then
    cw.error("crawler: floor " .. b.m.floor .. " has no bake (" .. path .. "): it draws unbaked")
    return false
  end
  cw.lightmap_apply_shaded(t, b.node, b.lm, FLOOR_GAIN[clampi(b.theme, 0, MZ_THEMES - 1)], cw.LIGHTMAP_BAKED)
  -- the scenery stands still: its light from the bake set once per instance (a little out from a wall's middle)
  local m = b.m
  local OUT = F(1.3)
  for v = 0, MB_VARIANTS - 1 do
    local r, C = b.wall[v], {}
    for i = 0, b.nwall[v] - 1 do
      local x, y = b.wx[v][i], b.wy[v][i]
      local sx, sz = 0.0, 0.0
      for d = 0, 3 do
        if not solid_tile(m, x + DX[d], y + DY[d]) then sx, sz = F(sx + DX[d]), F(sz + DY[d]) end
      end
      C[i * 3 + 1], C[i * 3 + 2], C[i * 3 + 3] = light_at(b, F(mz_wx(m, x) + F(sx * OUT)), F(mz_wz(m, y) + F(sz * OUT)))
    end
    if b.nwall[v] > 0 then poke(r.ca, "f32", 0, C, b.nwall[v] * 3) end
    version_bump(r.ac)
  end
  return true
end

function M.free(b)
  if b.node and cw.node_valid(b.node) then cw.node_free(b.node) end
  if b.wall_mat then cw.t3_release(b.wall_mat) end
  -- the lightmap stays alive until the next floor's is loaded (the materials read its textures)
  b.node, b.wall_mat, b.lm, b.m = nil, nil, nil, nil
end

return M
