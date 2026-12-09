-- Crawler in Lua: view.c, what draws the simulation. Render only: nothing here feeds the rules.
--
--   the floor   mazebuild.lua builds its still scenery; this module culls the walls to the view every frame (the
--               cut-down stubs of the C are kept: no wall is ever cut, as in the C).
--   things      monsters, heroes, shots, pickups, spawners, doors and the floor's features: instanced meshes (one per
--               animation frame of a kind), rewritten every frame, culled to the view on the CPU.
--   light       the floor is baked and drawn unlit; everything that moves takes the bake's light where it stands, the
--               heroes' lamps are omni lights, every moving light shows on the baked floor as a pool (splats); blob
--               shadows under everything.
--
-- THE FUNCTIONS (C's names without view_; an out parameter of C is one more result):
--   view.init_step(root) -> finished, done, total      view.free()
--   view.floor(s)                                      view.lightmap(tree, bake_out) -> ok
--   view.camera(s, camera, aspect)                     view.screen(x, y, z) -> ok, u, v
--   view.sync(s, time)                                 view.get_stats() -> { enemies_drawn, walls_drawn, shots, pickups, cut }
--   view.light_at(x, z) -> r, g, b                     view.lin(r, g, b) -> r, g, b (C's lin, mb_lin)
--   view.PCOL[0..3][0..2]                              the players' colours
-- The C file-scope variables other files read, as module fields: view.cam_dist (g_cam_dist), view.tilt (g_tilt),
-- view.lean (g_lean), view.rim_k (g_rim_k), view.hide_rings (g_hide_rings), view.old_descent (g_old_descent),
-- view.descents (g_descents).
--
-- WHERE IT DEPARTS FROM THE C (none changes a number that is drawn):
--   * An instanced mesh is a record (mazebuild.inst): its matrices and colours are staged in two Lua tables that
--     mirror the C arrays (r.M from 1, 16 a matrix; r.C from 1, 3 a colour), and done() writes the first n of each
--     with one cw.poke (t3_instanced_mesh_set_matrix_at and _set_color_at are a memcpy into the same arrays, so the
--     bytes are the same). The matrices are composed in Lua as t3_mat4_compose does it, every operation rounded.
--     A record's colours start at 1 and its matrices at 0, as imesh leaves the C arrays.
--   * The walls' matrices are copied from mazebuild's (b.wm), which composed the same numbers put_s would.
--   * view_screen's camera frame (the forward and up vectors, tan of the half angle) is worked out once per
--     view.camera instead of once per call: the same numbers. tanf has no binding: math.tan of the float, rounded
--     (the one constant it gives is the correctly rounded tanf).
--   * The colours lin() makes of the fixed tables (KIND_GLOW, ITEM_GLOW, CHARM_COL, ELIXIR_COL) are made once.
--   * sync_walls' wanted-cut grid is never written (the C's loop that would is `if (0 && ...)`): it is a zeroed
--     table kept, not zeroed again each frame.
--   * V.text (the floor's .cwmaze text, the native bake's hash) is not read: a cart loads the shipped bake.
--   * CRAWLER_HIDE is read with cw.test_env every frame (C: getenv once; a cart sees a test switch from frame 2 on).
--   * get_stats returns the one stats table (not a copy).
--   * The beams' material's blending is written by offset (the binding has no t3_material.blending: see set_blending).
--   * mazebuild.chr_load is the model reader (mb_chr_load); it keeps each file's bytes once (see mazebuild.lua's read).
--   * The file is split into do-blocks, each with the constants its functions use (a Lua chunk holds 200 locals).
local cw = cw
local st = require "state"
local maze = require "maze"
local sim = require "sim"
local mb = require "mazebuild"

local F = math.fround
local floor, sqrt, tan = math.floor, math.sqrt, math.tan
local cw_sin, cw_cos, cw_atan2 = cw.sin, cw.cos, cw.atan2
local poke, cget, cset = cw.poke, cw.get, cw.set
local splats_add = cw.splats_add
local mz_wx, mz_wz, mz_tx, mz_ty, mz_in = maze.wx, maze.wz, maze.tx, maze.ty, maze.in_
local compose, lin, light_at_b = mb.compose, mb.lin, mb.light_at
local MB_MAXF, MB_VARIANTS = mb.MAXF, mb.VARIANTS

local MAXP, MAXE, MAXB, MAXG, MAXZ, MAXSP = st.MAXP, st.MAXE, st.MAXB, st.MAXG, st.MAXZ, st.MAXSP
local MZ_MAX, MZ_MAXEXIT, MZ_MAXTELE, MZ_MAXTRAP, MZ_THEMES = st.MZ_MAX, st.MZ_MAXEXIT, st.MZ_MAXTELE, st.MZ_MAXTRAP, st.MZ_THEMES
local VIEW_HW, VIEW_HH = st.VIEW_HW, st.VIEW_HH
local EK_KINDS, CL_KINDS, CH_KINDS, EL_KINDS, IT_KINDS, SK_KINDS = st.EK_KINDS, st.CL_KINDS, st.CH_KINDS, st.EL_KINDS, st.IT_KINDS, st.SK_KINDS
local EK_SHADE, EK_HEXER, EK_DREAD, EK_OGRE = st.EK_SHADE, st.EK_HEXER, st.EK_DREAD, st.EK_OGRE
local SK_AXE, SK_HAMMER, SK_FIRE, SK_ARROW, SK_LOB, SK_FIREBOMB = st.SK_AXE, st.SK_HAMMER, st.SK_FIRE, st.SK_ARROW, st.SK_LOB, st.SK_FIREBOMB
local IT_KEY, IT_POTION, IT_GOLD, IT_CUP, IT_CHEST, IT_CHEST_TRAP, IT_ROAST, IT_PLATE, IT_ELIXIR, IT_CHARM =
  st.IT_KEY, st.IT_POTION, st.IT_GOLD, st.IT_CUP, st.IT_CHEST, st.IT_CHEST_TRAP, st.IT_ROAST, st.IT_PLATE, st.IT_ELIXIR, st.IT_CHARM
local CH_GIANT, CH_EMBERS = st.CH_GIANT, st.CH_EMBERS
local T_FLOOR, T_WALL, T_DOOR, T_BREAK, T_TRAPWALL, T_VOID = st.T_FLOOR, st.T_WALL, st.T_DOOR, st.T_BREAK, st.T_TRAPWALL, st.T_VOID
local ST_EXIT = st.ST_EXIT
local MZ_THEME_CRYPT, MZ_THEME_ABYSS = st.MZ_THEME_CRYPT, st.MZ_THEME_ABYSS
local A_POSITION, A_NORMAL, A_COLOR = cw.T3_ATTR_POSITION, cw.T3_ATTR_NORMAL, cw.T3_ATTR_COLOR
local T3_FLOAT32 = cw.T3_FLOAT32

local M = {}

local function f3(a, b, c) return { [0] = F(a), F(b), F(c) } end
local function clampi(v, lo, hi) local m = v > lo and v or lo return m < hi and m or hi end -- CW_CLAMP: CW_MIN(CW_MAX(v, lo), hi)
local function clampf(x, lo, hi) return x < lo and lo or x > hi and hi or x end            -- cw_clampf
local function maxf(a, b) return a > b and a or b end
local function minf(a, b) return a < b and a or b end
local function trunc(x) if x >= 0 then return floor(x) end return -floor(-x) end -- (int) of a float

M.lin = lin
M.PCOL = { [0] = f3(0.25, 0.65, 1.0), f3(1.0, 0.55, 0.12), f3(0.4, 0.95, 0.35), f3(0.95, 0.3, 0.8) }
local PCOL = M.PCOL

local FAR_SPHERE = 400.0
local PI = F(3.14159265)
local QUARTER = F(1.5707963)
local F1_5708 = F(1.5708)

-- the file-scope variables other files read
M.cam_dist = 0.0
M.tilt, M.lean = 15.0, 15.0
M.old_descent = false
M.descents = 0
M.hide_rings = false
M.rim_k = 1.5

-- the view's state (C's V)
local V
local function V_reset()
  V = {
    root = nil,
    have_floor = false, lit = false, b = nil, floor_built = -1, theme = 0, m = nil,
    wall_light = { [0] = {}, {}, {} }, -- [v][i * 3 + 1 .. 3]
    cut = {},                            -- [y * MZ_MAX + x]
    stub = nil, trapwall = nil, breakable = {}, door = {}, door_glow = {}, spawner = {}, spawner_glow = {}, door_frames = 0,
    exit_im = nil, exit_glow = nil, tele = nil, tele_glow = nil, trap = nil, lock = nil, lock_glow = nil,
    k = {}, hero = {}, pl = {}, pn = {}, pl_light = {}, pm = {}, pl_frame = {}, pl_cls = {}, pl_mat = {}, pl_trim = {},
    pl_ring = {}, ring_node = {},
    shot = {}, item = {}, item_glow = {}, charm = {}, charm_glowf = {}, embers = nil,
    shadows = nil, pools = nil, glows = nil, beam = nil, nbeam = 0,
    st = { enemies_drawn = 0, walls_drawn = 0, shots = 0, pickups = 0, cut = 0 },
    eye_x = 0.0, eye_y = 0.0, eye_z = 0.0, at_x = 0.0, at_y = 0.0, at_z = 0.0,
    aspect = 0.0, cx = 0.0, cy = 0.0, cam_init = false,
    -- view_screen's frame (see the departures)
    scr_ok = false, fx = 0.0, fy = 0.0, fz = 0.0, ux = 0.0, uy = 0.0, uz = 0.0,
  }
  for i = 0, MZ_MAX * MZ_MAX - 1 do V.cut[i] = 0.0 end
  for k = 0, EK_KINDS - 1 do V.k[k] = { c = nil, nwalk = 0, natk = 0, im = {}, edge = {}, r = 0.0, edge_mat = nil } end
  for i = 0, MAXP - 1 do
    V.pm[i] = {}
    for f = 0, MB_MAXF - 1 do V.pm[i][f] = {} end
    V.pl_frame[i], V.pl_cls[i] = 0, 0
  end
  for k = 0, IT_KINDS - 1 do V.item[k], V.item_glow[k] = {}, {} end
end
V_reset()

-- ── helpers ────────────────────────────────────────────────────────────

-- a record's staged colours start at 1 (imesh's set_color_at); its matrices at 0 (nil pokes as 0, as ZERO is)
local function imesh(name, g, m, n)
  local im = cw.t3_instanced_mesh_new(g, m, n)
  cw.t3_object_set(im, "cast_shadow", false)
  cw.t3_object_set(im, "receive_shadow", false)
  for i = 0, n - 1 do cw.t3_instanced_mesh_set_color_at(im, i, 1, 1, 1) end -- (the matrices: the array made zeroed below)
  local r = mb.inst(im, n)
  local Mt, Ct = r.M, r.C
  for i = 1, n * 16 do Mt[i] = 0.0 end
  for i = 1, n * 3 do Ct[i] = 1.0 end
  poke(r.ma, "f32", 0, Mt, n * 16)
  cset(r.am, "t3_attribute", "usage", cw.T3_DYNAMIC_DRAW)
  cset(r.ac, "t3_attribute", "usage", cw.T3_DYNAMIC_DRAW)
  cw.t3_instanced_mesh_set_bounding_sphere(im, 0, 0, 0, FAR_SPHERE)
  local node = cw.node_new("Node3D", name)
  cw.node_add_child(V.root, node)
  local wrap = cw.t3_group_new()
  cw.t3_object_add(wrap, im)
  cw.node3d_set_object(node, wrap)
  cw.t3_release(wrap); cw.t3_release(g); cw.t3_release(m)
  cset(im, "t3_instanced_mesh", "count", 0)
  r.n = 0
  return r
end
local function set_color(m, r, g, b) cset(m, "t3_material", "color", { r = r, g = g, b = b }) end
-- m->blending = b. The binding has no t3_material.blending (a comment line inside the struct stops its generator):
-- the int is found as the one 8 bytes before blend_src (three.h: int blending; bool premultiplied_alpha; int blend_src),
-- blend_src's place found once by writing a marker into it
local blending_i32
local function set_blending(m, b)
  if not blending_i32 then
    local was = cget(m, "t3_material", "blend_src")
    cset(m, "t3_material", "blend_src", 0x5a17c0de)
    for i = 0, cw.sizeof("t3_material") // 4 - 1 do
      if cw.peek(m, "i32", i) == 0x5a17c0de then blending_i32 = i - 2 break end
    end
    cset(m, "t3_material", "blend_src", was)
    if not blending_i32 then error("view: t3_material.blend_src not found") end
  end
  poke(m, "i32", blending_i32, b)
end
local function mat_std(rough, metal)
  local m = cw.t3_mesh_standard_material_new(0xffffff)
  cset(m, "t3_material", "vertex_colors", true)
  cset(m, "t3_material", "roughness", rough)
  cset(m, "t3_material", "metalness", metal)
  return m
end
local function mat_glow()
  local m = cw.t3_mesh_basic_material_new(0xffffff)
  cset(m, "t3_material", "vertex_colors", true)
  return m
end
local function mat_emissive(r, g, b, k)
  local m = cw.t3_mesh_basic_material_new(0xffffff)
  set_color(m, F(r * k), F(g * k), F(b * k))
  return m
end

-- t3_quat_multiply, every operation rounded
local function qmul(ax, ay, az, aw, bx, by, bz, bw)
  return F(F(F(F(ax * bw) + F(aw * bx)) + F(ay * bz)) - F(az * by)),
         F(F(F(F(ay * bw) + F(aw * by)) + F(az * bx)) - F(ax * bz)),
         F(F(F(F(az * bw) + F(aw * bz)) + F(ax * by)) - F(ay * bx)),
         F(F(F(F(aw * bw) - F(ax * bx)) - F(ay * by)) - F(az * bz))
end
local F180 = 180.0
local function lean_q(yaw)
  local l = F(F(M.lean * PI) / F180)
  local h = F(l * 0.5)
  local y2 = F(yaw * 0.5)
  return qmul(cw_sin(h), 0.0, 0.0, cw_cos(h), 0.0, cw_sin(y2), 0.0, cw_cos(y2))
end
-- a point moved d metres along its line of sight toward the camera
local F1EM3 = F(1e-3)
local function pull(x, y, z, d)
  local rx, ry, rz = F(V.eye_x - x), F(V.eye_y - y), F(V.eye_z - z)
  local l = F(sqrt(F(F(F(rx * rx) + F(ry * ry)) + F(rz * rz))))
  if l < F1EM3 then return x, y, z end
  return F(x + F(F(rx * d) / l)), F(y + F(F(ry * d) / l)), F(z + F(F(rz * d) / l))
end
local PULL_HERO, PULL_SHOT, PULL_ITEM = F(3.2), F(3.6), F(2.6)
local DOOR_SHUT_DEPTH = 3.0

local function put_up(r, i, x, y, z, yaw, s)
  local qx, qy, qz, qw = lean_q(yaw)
  compose(r.M, i * 16, x, y, z, qx, qy, qz, qw, s, s, s)
end
local function put(r, i, x, y, z, yaw, s)
  local h = F(yaw * 0.5)
  compose(r.M, i * 16, x, y, z, 0.0, cw_sin(h), 0.0, cw_cos(h), s, s, s)
end
local function put_s(r, i, x, y, z, yaw, sx, sy, sz)
  local h = F(yaw * 0.5)
  compose(r.M, i * 16, x, y, z, 0.0, cw_sin(h), 0.0, cw_cos(h), sx, sy, sz)
end
local function put_q(r, i, x, y, z, qx, qy, qz, qw, s) compose(r.M, i * 16, x, y, z, qx, qy, qz, qw, s, s, s) end
local function color(r, i, cr, cg, cb)
  local C, o = r.C, i * 3
  C[o + 1], C[o + 2], C[o + 3] = cr, cg, cb
end
local function done(r, n)
  if not r then return end
  if n > 0 then
    poke(r.ma, "f32", 0, r.M, n * 16)
    poke(r.ca, "f32", 0, r.C, n * 3)
  end
  r.n = n
  cset(r.im, "t3_instanced_mesh", "count", n)
  r.mv = r.mv + 1; cset(r.am, "t3_attribute", "version", r.mv)
  r.cv = r.cv + 1; cset(r.ac, "t3_attribute", "version", r.cv)
end
local function set_count(r, n) r.n = n; cset(r.im, "t3_instanced_mesh", "count", n) end
local function hash2(a, b)
  local h = ((a & 0xffffffff) * 374761393 + (b & 0xffffffff) * 668265263) & 0xffffffff
  h = ((h ~ (h >> 13)) * 1274126177) & 0xffffffff
  return h ~ (h >> 16)
end
local function h01(a, b) return F((hash2(a, b) & 0xffffff) / 16777216.0) end

local function attr(g, a) return cget(g, "t3_geometry", "attributes")[a + 1] end

-- a model's frames as instanced meshes (surface and glow, into surf[base + f], glow[base + f]), or a stand-in shape
local function model_meshes(file, name, surf, base, glow, maxf, cap, fallback, rough)
  local n = 0
  local c = cw.vfs_exists(file) and mb.chr_load(file) or nil
  if c then
    n = minf(c.total, maxf)
    for f = 0, n - 1 do
      surf[base + f] = imesh(name, cw.t3_retain(c.geo[0][f]), mat_std(rough, 0.1), cap)
      if glow then glow[base + f] = c.ngroup > 1 and c.geo[1][f] and imesh(name, cw.t3_retain(c.geo[1][f]), mat_glow(), cap) or nil end
    end
    mb.chr_free(c)
  elseif fallback then
    surf[base] = imesh(name, fallback(), mat_std(rough, 0.1), cap)
    if glow then glow[base] = nil end
    n = 1
  end
  return n
end

local function geo_colored(g, r, gg, b)
  local n = cget(attr(g, A_POSITION), "t3_attribute", "count")
  local c = {}
  local lr, lg, lb = lin(r, gg, b)
  for i = 0, n - 1 do c[i * 3 + 1], c[i * 3 + 2], c[i * 3 + 3] = lr, lg, lb end
  cw.t3_geometry_set_attribute(g, A_COLOR, cw.t3_attribute_new(T3_FLOAT32, mb.fbuf(c, n * 3), n, 3))
  return g
end
local function fb_box() return geo_colored(cw.t3_box_geometry_new(0.6, 0.6, 0.6, 1, 1, 1), 0.6, 0.5, 0.3) end
local function fb_orb() return geo_colored(cw.t3_sphere_geometry_new(0.25, 10, 8), 1, 1, 1) end
local function fb_plate() return geo_colored(cw.t3_cylinder_geometry_new(0.9, 0.9, 0.08, 20, 1, false), 0.3, 0.3, 0.32) end

-- ── init ───────────────────────────────────────────────────────────────

local hull, edge_color, HULL_D
local init_step_n = 0
do

local MON_FILE = { [0] = "models/shade.cwchar", "models/ghoul.cwchar", "models/imp.cwchar", "models/slinger.cwchar", "models/mon_hexer.cwchar",
  "models/mon_dread.cwchar", "models/mon_pilferer.cwchar", "models/ogre.cwchar", "models/hound.cwchar", "models/bloater.cwchar",
  "models/skitter.cwchar", "models/sporeling.cwchar" }
local MON_NAME = { [0] = "Shades", "Ghouls", "Imps", "Slingers", "Hexers", "Dreads", "Pilferers", "Ogres", "Hounds", "Bloaters", "Skitters", "Sporelings" }
local MON_CAP = { [0] = 900, 900, 600, 500, 500, 24, 16, 400, 600, 400, 900, 700 }
local HERO_FILE = { [0] = "models/hero_brute.cwchar", "models/hero_warden.cwchar", "models/hero_mage.cwchar", "models/hero_ranger.cwchar" }

-- a geometry pushed out along its normals by d (an outline's hull)
function hull(g, d)
  local pa, na = attr(g, A_POSITION), attr(g, A_NORMAL)
  local index = cget(g, "t3_geometry", "index")
  if not pa or not na or not index then return nil end
  local n = cget(pa, "t3_attribute", "count")
  local nrp = cw.t3_attribute_f32(na)
  local p, nr = mb.floats_of(cw.t3_attribute_f32(pa), n * 3), mb.floats_of(nrp, n * 3)
  local q = {}
  for i = 1, n * 3 do q[i] = F(p[i] + F(nr[i] * d)) end
  local h = cw.t3_geometry_new()
  cw.t3_geometry_set_attribute(h, A_POSITION, cw.t3_attribute_new(T3_FLOAT32, mb.fbuf(q, n * 3), n, 3))
  cw.t3_geometry_set_attribute(h, A_NORMAL, cw.t3_attribute_new(T3_FLOAT32, nrp, n, 3))
  cw.t3_geometry_set_index(h, cw.t3_attribute_new(cget(index, "t3_attribute", "type"), cget(index, "t3_attribute", "array"), cget(index, "t3_attribute", "count"), 1))
  return h
end
HULL_D = F(0.035)

-- each kind's identity colour: its rim, its spawner's glow
local KIND_RIM = { [0] = f3(0.55, 0.95, 1.0), f3(1.0, 0.9, 0.5), f3(1.0, 0.3, 0.08), f3(1.0, 0.65, 0.1), f3(0.75, 0.3, 1.0), f3(0.45, 0.7, 1.0),
  f3(1.0, 0.85, 0.15), f3(1.0, 0.12, 0.1), f3(1.0, 0.45, 0.05), f3(0.55, 1.0, 0.15), f3(0.1, 1.0, 0.85), f3(0.35, 1.0, 0.45) }
local F0_9, F0_2 = F(0.9), F(0.2)
function edge_color(k, theme, rk)
  local c = KIND_RIM[k]
  local r, g, b = lin(c[0], c[1], c[2])
  if theme == MZ_THEME_ABYSS and c[0] > F0_9 and c[2] < F0_2 then
    r, g, b = lin(1.0, 0.95, 0.78)
    rk = F(rk * 1.5)
  end
  return F(r * rk), F(g * rk), F(b * rk)
end
local function kind_load(k)
  local kv = V.k[k]
  local file = cw.vfs_exists(MON_FILE[k]) and MON_FILE[k] or "models/ghoul.cwchar"
  local c = mb.chr_load(file)
  if not c then return end
  kv.c = c
  kv.nwalk = c.nf[0]
  kv.natk = c.nclip > 1 and c.nf[1] or 0
  kv.r = c.rad
  local m = cw.t3_mesh_lambert_material_new(0xffffff)
  cset(m, "t3_material", "vertex_colors", true)
  local em = cw.t3_mesh_basic_material_new(0xffffff)
  cset(em, "t3_material", "side", cw.T3_BACK_SIDE)
  set_color(em, edge_color(k, V.theme, M.rim_k))
  local f = 0
  while f < kv.nwalk + kv.natk and f < MB_MAXF do
    local cap = f < kv.nwalk and (MON_CAP[k] // (kv.nwalk > 1 and kv.nwalk or 1)) * 3 // 2 + 32 or MON_CAP[k] // 3 + 32
    kv.im[f] = imesh(MON_NAME[k], cw.t3_retain(c.geo[0][f]), cw.t3_retain(m), cap)
    local hg = hull(c.geo[0][f], HULL_D)
    if hg then
      local e = imesh(MON_NAME[k], hg, cw.t3_retain(em), 1)
      cw.t3_release(e.am); cw.t3_release(e.ac)
      local body = kv.im[f]
      cset(e.im, "t3_instanced_mesh", "instance_matrix", cw.t3_retain(body.am))
      cset(e.im, "t3_instanced_mesh", "instance_color", cw.t3_retain(body.ac))
      cset(e.im, "t3_object", "render_order", 1)
      e.am, e.ac = body.am, body.ac
      kv.edge[f] = e
    end
    f = f + 1
  end
  kv.edge_mat = em -- (held by its meshes)
  cw.t3_release(em); cw.t3_release(m)
end

local function empty_chr()
  return { nclip = 0, ngroup = 0, nf = { [0] = 0, 0, 0, 0 }, first = { [0] = 0, 0, 0, 0 }, total = 0, geo = { [0] = {}, {} }, lo_y = 0.0, hi_y = 0.0, rad = 0.0 }
end

local S_ROOT, S_KINDS = 0, 1
local S_HEROES = S_KINDS + EK_KINDS
local S_PLAYERS = S_HEROES + CL_KINDS
local S_SHOTS = S_PLAYERS + MAXP
local S_ITEMS, S_SPLATS, S_DONE = S_SHOTS + 1, S_SHOTS + 2, S_SHOTS + 3

local SF = { [0] = "models/shot_axe.cwchar", "models/shot_hammer.cwchar", false, "models/shot_arrow.cwchar", false, false, false, false }
local SC = { [0] = f3(0.8, 0.8, 0.85), f3(0.75, 0.75, 0.8), f3(1.0, 0.55, 0.2), f3(0.9, 0.85, 0.6), f3(1.0, 0.4, 0.1), f3(0.4, 0.32, 0.28), f3(0.75, 0.35, 1.0), f3(1.0, 0.5, 0.15) }
local SKK = { [0] = 1.0, 1.0, 9.0, 2.0, 7.0, F(0.6), 7.0, 5.0 }
local IF = { [0] = "models/key.cwchar", "models/potion.cwchar", "models/treasure.cwchar", "models/treasure.cwchar", "models/treasure.cwchar",
  "models/treasure.cwchar", "models/food.cwchar", "models/food.cwchar", "models/food.cwchar", "models/food.cwchar", "models/elixir.cwchar", false }

function M.init_step(root)
  local s = init_step_n
  init_step_n = init_step_n + 1
  local done_ = init_step_n
  if s == S_ROOT then
    V_reset()
    V.root = cw.node_new("Node3D", "View")
    cw.node_add_child(root, V.root)
    V.floor_built = -1
  elseif s >= S_KINDS and s < S_HEROES then
    kind_load(s - S_KINDS)
  elseif s >= S_HEROES and s < S_PLAYERS then
    V.hero[s - S_HEROES] = mb.chr_load(HERO_FILE[s - S_HEROES]) or empty_chr()
  elseif s >= S_PLAYERS and s < S_SHOTS then
    local i = s - S_PLAYERS
    local g = cw.t3_group_new()
    V.pl[i] = g
    local pn = cw.node_new("Node3D", "Player")
    cw.node_add_child(V.root, pn)
    cw.node3d_set_object(pn, g)
    V.pn[i] = pn
    V.pl_cls[i] = -1
    local rm = mat_emissive(PCOL[i][0], PCOL[i][1], PCOL[i][2], 1.5)
    local ring = cw.t3_ring_geometry_new(0.6, 0.66, 48, 1)
    cw.t3_geometry_apply_matrix4(ring, { 1, 0, 0, 0, 0, 0, -1, 0, 0, 1, 0, 0, 0, 0, 0, 1 })
    local mr = cw.t3_mesh_new(ring, rm)
    cset(mr, "t3_object", "position", { x = 0, y = 0.04, z = 0 })
    cset(rm, "t3_material", "depth_test", false); cset(rm, "t3_material", "depth_write", false); cset(rm, "t3_material", "transparent", true)
    cset(mr, "t3_object", "render_order", 10)
    do -- the ring lies on the floor in a node of its own (the hero leans; the ring does not)
      local rn = cw.node_new("Node3D", "Ring")
      cw.node_add_child(V.root, rn)
      local rg = cw.t3_group_new()
      cw.t3_object_add(rg, mr)
      cset(mr, "t3_object", "scale", { x = 1.9, y = 1.9, z = 1.9 })
      cw.node3d_set_object(rn, rg)
      cw.t3_release(rg)
      V.ring_node[i] = rn
    end
    V.pl_ring[i] = mr
    cw.t3_release(mr); cw.t3_release(ring); cw.t3_release(rm)
    cw.t3_release(g)
    local l = cw.node_new("OmniLight3D", "PlayerLight")
    cw.node_add_child(V.root, l)
    local K6, K4 = F(0.6), F(0.4)
    cw.node_set_color(l, "color", F(K6 + F(K4 * PCOL[i][0])), F(K6 + F(K4 * PCOL[i][1])), F(K6 + F(K4 * PCOL[i][2])), 1)
    cw.node_set_float(l, "energy", 0)
    cw.node_set_float(l, "range", 6.5)
    cw.node_set_float(l, "decay", 2)
    cw.node_set_float(l, "fog_energy", 0)
    cw.node3d_set_position(l, 0, -60, 0)
    V.pl_light[i] = l
  elseif s == S_SHOTS then
    for k = 0, SK_KINDS - 1 do
      if not (SF[k] and model_meshes(SF[k], "Shots", V.shot, k, nil, 1, 160, nil, 0.4) > 0) then
        local g = k == SK_ARROW and cw.t3_box_geometry_new(0.06, 0.06, 0.9, 1, 1, 1)
          or cw.t3_sphere_geometry_new(k == SK_FIRE and 0.22 or k == SK_LOB and 0.3 or 0.2, 12, 8)
        V.shot[k] = imesh("Shots", geo_colored(g, 1, 1, 1), SKK[k] > 1 and mat_emissive(SC[k][0], SC[k][1], SC[k][2], SKK[k]) or mat_std(0.5, 0.3), 160)
        if SKK[k] <= 1 then set_color(cw.peek(cget(V.shot[k].im, "t3_mesh", "materials"), "ptr", 0), lin(SC[k][0], SC[k][1], SC[k][2])) end
      end
    end
  elseif s == S_ITEMS then
    for k = 0, IT_KINDS - 1 do
      if IF[k] then
        local dup = false -- the kinds that share a model share its meshes
        for j = 0, k - 1 do
          if dup then break end
          if IF[j] and IF[j] == IF[k] then
            dup = true
            for f = 0, 3 do V.item[k][f], V.item_glow[k][f] = V.item[j][f], V.item_glow[j][f] end
          end
        end
        if not dup then model_meshes(IF[k], "Items", V.item[k], 0, V.item_glow[k], 4, 128, fb_box, 0.5) end
      end
    end
    local cg = {}
    local nc = model_meshes("models/charm.cwchar", "Charms", V.charm, 0, cg, CH_KINDS, 24, fb_orb, 0.4)
    for k = nc, CH_KINDS - 1 do V.charm[k] = V.charm[0] end
    for k = 0, CH_KINDS - 1 do V.charm_glowf[k] = cg[k] end
    V.embers = imesh("Embers", geo_colored(cw.t3_sphere_geometry_new(0.28, 12, 8), 1, 1, 1), mat_emissive(1.0, 0.5, 0.15, 8), MAXP * 2)
  elseif s == S_SPLATS then
    V.shadows = cw.splats_new(V.root, "Shadows", cw.SPLATS_SHADOW, MAXE + 256)
    V.pools = cw.splats_new(V.root, "LightPools", cw.SPLATS_LIGHT, 128)
    V.glows = cw.splats_new(V.root, "Glows", cw.SPLATS_LIGHT, MAXG + MAXSP + 64)
    do -- a unit column, open at both ends, bright at the floor and fading to nothing at its top
      local g = cw.t3_cylinder_geometry_new(1, 0.55, 1, 16, 4, true)
      cw.t3_geometry_apply_matrix4(g, { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0.5, 0, 1 })
      local pa = attr(g, A_POSITION)
      local n = cget(pa, "t3_attribute", "count")
      local pp = mb.floats_of(cw.t3_attribute_f32(pa), n * 3)
      local c = {}
      for i = 0, n - 1 do
        local k = F(1.0 - pp[i * 3 + 2])
        k = F(k * k)
        c[i * 3 + 1], c[i * 3 + 2], c[i * 3 + 3] = k, k, k
      end
      cw.t3_geometry_set_attribute(g, A_COLOR, cw.t3_attribute_new(T3_FLOAT32, mb.fbuf(c, n * 3), n, 3))
      local m = cw.t3_mesh_basic_material_new(0xffffff)
      cset(m, "t3_material", "vertex_colors", true); cset(m, "t3_material", "transparent", true); cset(m, "t3_material", "depth_write", false)
      set_blending(m, cw.T3_ADDITIVE_BLENDING); cset(m, "t3_material", "side", cw.T3_DOUBLE_SIDE)
      V.beam = imesh("Beams", g, m, 256)
      cset(V.beam.im, "t3_object", "render_order", 5)
    end
  end
  return init_step_n >= S_DONE, done_, S_DONE
end
end

function M.free()
  for k = 0, EK_KINDS - 1 do if V.k[k].c then mb.chr_free(V.k[k].c) end end
  for i = 0, MAXP - 1 do
    if V.pl_mat[i] then cw.rim_light_remove(V.pl_mat[i]); cw.t3_release(V.pl_mat[i]) end
  end
  for c = 0, CL_KINDS - 1 do if V.hero[c] then mb.chr_free(V.hero[c]) end end
  if V.have_floor then mb.free(V.b) end
  V_reset()
  init_step_n = 0
end

-- ── the floor ──────────────────────────────────────────────────────────

local view_light_at, screen, on_screen, beam, shadow_at
do

local function floor_dynamic_free()
  -- the floor's own instanced meshes live under the Level node: freed with it
  V.stub, V.trapwall = nil, nil
  V.breakable, V.door, V.door_glow, V.spawner, V.spawner_glow = {}, {}, {}, {}, {}
  V.exit_im, V.exit_glow, V.tele, V.tele_glow, V.trap = nil, nil, nil, nil, nil
  V.lock, V.lock_glow = nil, nil
end

-- an instanced mesh under the floor's Level node (freed with the floor)
local function fmesh(name, g, m, n)
  local keep = V.root
  V.root = V.b.node
  local r = imesh(name, g, m, n)
  V.root = keep
  return r
end
local function kit_path(part)
  local path = mb.kit(V.theme, part)
  if not cw.vfs_exists(path) then path = mb.kit(MZ_THEME_CRYPT, part) end -- a tileset whose kit is not made yet: the crypt's
  return path
end
local function kit_meshes(part, name, surf, glow, maxf, cap)
  local c = mb.chr_load(kit_path(part))
  if not c then return 0 end
  local n = minf(c.total, maxf)
  for f = 0, n - 1 do
    surf[f] = fmesh(name, cw.t3_retain(c.geo[0][f]), mat_std(0.8, 0.15), cap)
    if glow then glow[f] = c.ngroup > 1 and c.geo[1][f] and fmesh(name, cw.t3_retain(c.geo[1][f]), mat_glow(), cap) or nil end
  end
  mb.chr_free(c)
  return n
end

function M.floor(s)
  if s.floor == V.floor_built then return end
  if V.have_floor then mb.free(V.b); floor_dynamic_free() end
  V.have_floor, V.lit = false, false
  local m = {}
  for k, v in pairs(s.m) do m[k] = v end -- (C copies the struct: V.m = s->m)
  V.m = m
  V.theme = clampi(m.theme, 0, MZ_THEMES - 1)
  V.b = mb.build(V.root, V.m)
  if not V.b then return end
  V.have_floor = true
  V.floor_built = s.floor
  for i = 0, MZ_MAX * MZ_MAX - 1 do V.cut[i] = 0.0 end
  -- the floor's changing pieces: the cut-down stub, doors, breakable and trap walls, spawners, exits, pads
  local wc = mb.chr_load(kit_path("wall"))
  if wc then
    mb.darken_tops(wc, 1.0)
    local wm = cw.t3_retain(V.b.wall_mat)
    V.stub = fmesh("WallStub", cw.t3_retain(wc.geo[0][minf(3, wc.total - 1)]), cw.t3_retain(wm), 256)
    V.trapwall = fmesh("TrapWall", cw.t3_retain(wc.geo[0][0]), wm, 64)
    mb.chr_free(wc)
  end
  kit_meshes("breakable", "Breakable", V.breakable, nil, 2, 96)
  V.door_frames = kit_meshes("door", "Doors", V.door, V.door_glow, 8, 96)
  kit_meshes("spawner", "Spawners", V.spawner, V.spawner_glow, 3, MAXSP)
  do
    local keep = V.root -- under the floor's node, so they go with it
    V.root = V.b.node
    local one, eg = {}, {}
    if model_meshes("models/exit.cwchar", "Exit", one, 0, eg, 1, MZ_MAXEXIT, fb_plate, 0.8) == 0 then one[0] = nil end
    V.exit_im, V.exit_glow = one[0], eg[0]
    one, eg = {}, {}
    model_meshes("models/teleporter.cwchar", "Teleporters", one, 0, eg, 1, MZ_MAXTELE, fb_plate, 0.5)
    V.tele, V.tele_glow = one[0], eg[0]
    one = {}
    model_meshes("models/trap.cwchar", "Traps", one, 0, nil, 1, MZ_MAXTRAP, fb_plate, 0.7)
    V.trap = one[0]
    one, eg = {}, {}
    if model_meshes("models/key.cwchar", "DoorLocks", one, 0, eg, 1, 96, fb_plate, 0.3) == 0 then one[0] = nil end
    V.lock, V.lock_glow = one[0], eg[0]
    V.root = keep
  end
  cw.info(string.format("crawler: floor %d (%s, %d x %d tiles) built", m.floor, maze.THEME_ID[V.theme], m.w, m.h))
end

local DX, DY = { [0] = 1, -1, 0, 0 }, { [0] = 0, 0, 1, -1 }
local F1_3 = F(1.3)
function M.lightmap(t, bake_out)
  if not V.have_floor or V.lit then return V.lit end
  V.lit = true
  local ok = mb.lightmap(t, V.b, nil)
  for v = 0, MB_VARIANTS - 1 do -- (mazebuild moved the colours' version: the records follow it)
    local r = V.b.wall[v]
    if r then r.mv, r.cv = cget(r.am, "t3_attribute", "version"), cget(r.ac, "t3_attribute", "version") end
  end
  local m, b = V.m, V.b
  for v = 0, MB_VARIANTS - 1 do
    local wl = V.wall_light[v]
    for i = 0, b.nwall[v] - 1 do
      local x, y = b.wx[v][i], b.wy[v][i]
      local sx, sz = 0.0, 0.0
      for d = 0, 3 do
        local xx, yy = x + DX[d], y + DY[d]
        if mz_in(m, xx, yy) then
          local tt = m.t[yy * MZ_MAX + xx]
          if tt ~= T_WALL and tt ~= T_VOID then sx, sz = F(sx + DX[d]), F(sz + DY[d]) end
        end
      end
      wl[i * 3 + 1], wl[i * 3 + 2], wl[i * 3 + 3] = light_at_b(b, F(mz_wx(m, x) + F(sx * F1_3)), F(mz_wz(m, y) + F(sz * F1_3)))
    end
  end
  return ok
end
local LO = 0.5
function M.light_at(x, z)
  local r, g, b
  if V.have_floor then r, g, b = light_at_b(V.b, x, z) else r, g, b = 1.0, 1.0, 1.0 end
  local m = maxf(r, maxf(g, b))
  if m < LO then
    if m > F1EM3 then return F(F(r * LO) / m), F(F(g * LO) / m), F(F(b * LO) / m) end
    return LO, LO, LO
  end
  return r, g, b
end
view_light_at = M.light_at
end

-- ── the camera: one fixed zoom over the team's middle ─────────────────

do

local CAM_FOV = 14.0
local function cam_dist() return M.cam_dist > 0 and M.cam_dist or 97.5 end
local F0_12, F0_62, F1_44, F1_5 = F(0.12), F(0.62), F(1.44), 1.5
local F1EM4 = F(1e-4)
local TH = F(tan(F(F(CAM_FOV * PI) / 360.0))) -- tanf(CAM_FOV * 3.14159265f / 360.0f)

-- view_screen's camera frame from V.eye and V.at (C works it out on every call)
local function screen_frame()
  local fx, fy, fz = F(V.at_x - V.eye_x), F(V.at_y - V.eye_y), F(V.at_z - V.eye_z)
  local fl = F(sqrt(F(F(F(fx * fx) + F(fy * fy)) + F(fz * fz))))
  V.scr_ok = V.aspect > 0 and not (fl < F1EM4)
  if not V.scr_ok then return end
  fx, fy, fz = F(fx / fl), F(fy / fl), F(fz / fl)
  V.fx, V.fy, V.fz = fx, fy, fz
  local rx, ry, rz = 1.0, 0.0, 0.0
  V.ux = F(F(ry * fz) - F(rz * fy))
  V.uy = F(F(rz * fx) - F(rx * fz))
  V.uz = F(F(rx * fy) - F(ry * fx))
end

function M.camera(s, camera, aspect)
  local cx, cy = sim.team_box(s)
  if sim.alive_players(s) == 0 then cx, cy = V.cx, V.cy end
  -- keep the view over the maze where the maze is bigger than it
  local mw, mh = F(s.m.w), F(s.m.h)
  if mw > VIEW_HW then cx = clampi(cx, F(F(-mw + VIEW_HW) - 1.0), F(F(mw - VIEW_HW) + 1.0)) end
  if mh > VIEW_HH then cy = clampi(cy, F(F(-mh + VIEW_HH) - F1_5), F(F(mh - VIEW_HH) + F1_5)) end
  if not V.cam_init or s.floor_ticks < 2 then V.cx, V.cy, V.cam_init = cx, cy, true end
  V.cx = F(V.cx + F(F(cx - V.cx) * F0_12))
  V.cy = F(V.cy + F(F(cy - V.cy) * F0_12))
  local d = cam_dist()
  local ax, ay, az = V.cx, 0.0, V.cy
  local tl = F(F(M.tilt * PI) / F180)
  local ex, ey, ez = ax, F(cw_cos(tl) * d), F(az + F(cw_sin(tl) * d)) -- g_tilt from straight down, from the south
  cw.node3d_set_position(camera, ex, ey, ez)
  cw.node_set_float(camera, "fov", CAM_FOV)
  cw.node_set_float(camera, "near", F(d * F0_62)) -- 60 m at the game's 97.5
  cw.node_set_float(camera, "far", F(d * F1_44))
  if M.tilt > 0.5 then cw.node3d_look_at(camera, ax, ay, az, 0, 1, 0) else cw.node3d_look_at(camera, ax, ay, az, 0, 0, -1) end
  V.eye_x, V.eye_y, V.eye_z, V.at_x, V.at_y, V.at_z, V.aspect = ex, ey, ez, ax, ay, az, aspect
  screen_frame()
end

local F0_01 = F(0.01)
function screen(px, py, pz)
  if not V.scr_ok then return false end
  local fx, fy, fz = V.fx, V.fy, V.fz
  local dx, dy, dz = F(px - V.eye_x), F(py - V.eye_y), F(pz - V.eye_z)
  local z = F(F(F(dx * fx) + F(dy * fy)) + F(dz * fz))
  if z <= F0_01 then return false end
  local x = F(F(F(F(dx * 1.0) + F(dy * 0.0)) + F(dz * 0.0)) / F(F(z * TH) * V.aspect))
  local y = F(F(F(F(dx * V.ux) + F(dy * V.uy)) + F(dz * V.uz)) / F(z * TH))
  return true, F(0.5 + F(0.5 * x)), F(0.5 - F(0.5 * y))
end
M.screen = screen
-- is a point (with a radius) on screen, with a margin
local U_LO, U_HI, V_LO, V_HI = F(-0.08), F(1.08), F(-0.12), F(1.15)
local HW2, HH2 = F(2 * VIEW_HW), F(2 * VIEW_HH)
function on_screen(x, y, z, r)
  local ok, u, v = screen(x, y, z)
  if not ok then return false end
  local mu, mv = F(r / HW2), F(r / HH2)
  return u > F(U_LO - mu) and u < F(U_HI + mu) and v > F(V_LO - mv) and v < F(V_HI + mv)
end

function M.get_stats() return V.st end

-- a column of light at (x, z): its height, radius and colour (linear, HDR)
local F0_02 = F(0.02)
function beam(x, z, h, r, cr, cg, cb)
  local bm = V.beam
  if not bm or V.nbeam >= bm.cap then return end
  put_s(bm, V.nbeam, x, F0_02, z, 0.0, r, h, r)
  color(bm, V.nbeam, cr, cg, cb)
  V.nbeam = V.nbeam + 1
end
local F2_3 = F(2.3)
function shadow_at(x, z, r, strength)
  splats_add(V.shadows, x, 0, z, F(F2_3 * r), F(2.0 * r), 0, 0, 1, 1, 1, strength)
end
end

-- ── per frame ──────────────────────────────────────────────────────────

-- float constants the per-frame functions share
local F0_02, F2_3, F0_01, F1_3, F0_05, F0_08, F0_1, F0_12b, F0_15, F0_2, F0_25, F0_3, F0_35, F0_4, F0_45, F0_55, F0_6, F0_7, F0_75, F0_8, F0_85, F0_9, F0_9b, F1_1, F1_2, F1_4, F1_6, F1_8, F1_9, F2_2, F2_5, F3_2 =
  F(0.02), F(2.3), F(0.01), F(1.3), F(0.05), F(0.08), F(0.1), F(0.12), F(0.15), F(0.2), F(0.25), F(0.3), F(0.35), F(0.4), F(0.45), F(0.55), F(0.6), F(0.7), F(0.75), F(0.8), F(0.85), F(0.9), F(0.9), F(1.1), F(1.2), F(1.4), F(1.6), F(1.8), F(1.9), F(2.2), F(2.5), F(3.2)
local sync_walls, sync_spawners, sync_features, sync_monsters, hero_build, sync_players, sync_shots, sync_items
local KIND_GLOW = { [0] = f3(0.6, 0.8, 1.0), f3(0.9, 0.85, 0.6), f3(1.0, 0.45, 0.15), f3(1.0, 0.55, 0.2), f3(0.75, 0.35, 1.0), f3(0.5, 0.7, 1.0),
  f3(0.9, 0.8, 0.3), f3(0.9, 0.3, 0.2), f3(1.0, 0.35, 0.1), f3(0.5, 1.0, 0.3), f3(0.4, 1.0, 0.8), f3(0.3, 1.0, 0.6) }
local function lin_table(t, n)
  local out = {}
  for k = 0, n - 1 do local r, g, b = lin(t[k][0], t[k][1], t[k][2]); out[k] = { [0] = r, g, b } end
  return out
end
local KIND_GLOW_LIN = lin_table(KIND_GLOW, EK_KINDS)

do
local want = {} -- (never written: see the departures)
for i = 0, MZ_MAX * MZ_MAX - 1 do want[i] = 0 end
local CUT_DN, CUT_UP, F0_97 = F(-0.07), F(0.11), F(0.97)
local WALL_Y, WALL_R = F(1.3), F(2.2)
local F0_92, F0_95 = F(0.92), F(0.95)
local F1_24, F2_4 = F(1.24), F(2.4)

local nd, nb = {}, {}

function sync_walls(s)
  if not V.have_floor then return end
  local m, b = V.m, V.b
  local cut, mw, mh = V.cut, m.w, m.h
  -- which wall tiles are cut down: none (the C's loop is `if (0 && ...)`: no cutaway)
  for y = 0, mh - 1 do
    for x = 0, mw - 1 do
      local i = y * MZ_MAX + x
      local c, t = cut[i], want[i] ~= 0 and 1.0 or 0.0
      cut[i] = F(c + clampi(F(t - c), CUT_DN, CUT_UP)) -- down in 0.15 s, up again in 0.25 s
    end
  end
  local nstub, ndrawn, ncut = 0, 0, 0
  local stub = V.stub
  for v = 0, MB_VARIANTS - 1 do
    local im = b.wall[v]
    if im then
      local n = 0
      local wxs, wys, wrs, wpx, wpz, wm, wl = b.wx[v], b.wy[v], b.wr[v], b.wpx[v], b.wpz[v], b.wm[v], V.wall_light[v]
      local IM, IC = im.M, im.C
      for i = 0, b.nwall[v] - 1 do
        local x, y = wxs[i], wys[i]
        local wx, wz = wpx[i], wpz[i]
        if on_screen(wx, WALL_Y, wz, WALL_R) then
          local c = cut[y * MZ_MAX + x]
          if c > F0_97 and stub and nstub < 256 then -- down: its stub
            put(stub, nstub, wx, 0.0, wz, F(wrs[i] * QUARTER), 1.0)
            color(stub, nstub, wl[i * 3 + 1], wl[i * 3 + 2], wl[i * 3 + 3])
            nstub = nstub + 1
            ncut = ncut + 1
          else
            local o, src = n * 16, i * 16
            for j = 1, 16 do IM[o + j] = wm[src + j] end -- put_s(im, n, wx, 0, wz, yaw, 1, wall_sy, 1): mazebuild composed it
            local oc = n * 3
            IC[oc + 1], IC[oc + 2], IC[oc + 3] = wl[i * 3 + 1], wl[i * 3 + 2], wl[i * 3 + 3]
            n = n + 1
          end
        end
      end
      done(im, n)
      ndrawn = ndrawn + n
    end
  end
  done(stub, nstub)
  V.st.walls_drawn, V.st.cut = ndrawn + nstub, ncut
  -- the walls that change: trap walls (until they vanish), breakable walls (then their rubble), doors (opening)
  local nt, nl = 0, 0
  nb[0], nb[1] = 0, 0
  for f = 0, 7 do nd[f] = 0 end
  local mt, st_, wall_sy = m.t, s.t, b.wall_sy
  local trapwall, lock, lock_glow, glows = V.trapwall, V.lock, V.lock_glow, V.glows
  for y = 0, mh - 1 do
    for x = 0, mw - 1 do
      local ti = y * MZ_MAX + x
      local t0 = mt[ti]
      if t0 == T_DOOR or t0 == T_BREAK or t0 == T_TRAPWALL then
        local wx, wz = mz_wx(m, x), mz_wz(m, y)
        if on_screen(wx, WALL_Y, wz, WALL_R) then
          local lr, lg, lb = view_light_at(wx, F(wz + F1_2))
          if t0 == T_TRAPWALL then
            if st_[ti] == T_TRAPWALL and trapwall and nt < 64 then
              put_s(trapwall, nt, wx, 0.0, wz, 0.0, 1.0, wall_sy, 1.0)
              color(trapwall, nt, F(lr * F0_92), F(lg * F0_92), F(lb * F0_95))
              nt = nt + 1
            end
          elseif t0 == T_BREAK then
            local f = st_[ti] == T_BREAK and 0 or 1
            local im = V.breakable[f] or V.breakable[0]
            if im and nb[f] < 96 then
              local hurt = s.wall_hp[ti] == 1 and F0_7 or 1.0
              put_s(im, nb[f], wx, 0.0, wz, F((hash2(x, y) & 3) * QUARTER), 1.0, f ~= 0 and 1.0 or wall_sy, 1.0)
              color(im, nb[f], F(lr * hurt), F(lg * hurt), F(lb * hurt))
              nb[f] = nb[f] + 1
            end
          elseif V.door_frames > 0 then
            -- a door spans its tile across the corridor: along x when walls (or doors) stand east and west of it
            local ew = (x > 0 and mt[ti - 1] ~= T_FLOOR) or (x < mw - 1 and mt[ti + 1] ~= T_FLOOR)
            local ns = (y > 0 and mt[ti - MZ_MAX] ~= T_FLOOR) and (y < mh - 1 and mt[ti + MZ_MAX] ~= T_FLOOR)
            local yaw = (ew and not ns) and 0.0 or QUARTER
            local o = s.door_open[ti]
            local f = o == 0 and 0 or minf(1 + o // 6, V.door_frames - 1)
            if nd[f] < 96 then
              -- shut, the gate fills its tile (a slab as thick as a wall, not a rail); opening, it sinks as modelled
              local dr = V.door[f]
              put_s(dr, nd[f], wx, 0.0, wz, yaw, 1.0, wall_sy, o == 0 and DOOR_SHUT_DEPTH or 1.0)
              color(dr, nd[f], lr, lg, lb)
              local dg = V.door_glow[f]
              if dg then
                put_s(dg, nd[f], wx, 0.0, wz, yaw, 1.0, wall_sy, o == 0 and DOOR_SHUT_DEPTH or 1.0)
                local pulse = F(F0_8 + F(F0_2 * cw_sin(F(F(s.tick * F0_08) + x))))
                color(dg, nd[f], F(F1_4 * pulse), F(F1_1 * pulse), F(0.5 * pulse))
              end
              nd[f] = nd[f] + 1
              if o == 0 and lock and nl < 96 then -- the key sign on its top, and warm light on the floor either side: it wants a key
                local pulse = F(F0_75 + F(F0_25 * cw_sin(F(F(s.tick * F0_1) + x))))
                local ly, lyaw = F(F(F1_24 * wall_sy) + F0_02), F(yaw + F0_6)
                put(lock, nl, wx, ly, wz, lyaw, F2_3)
                color(lock, nl, F1_2, 1.0, F0_6)
                if lock_glow then
                  put(lock_glow, nl, wx, ly, wz, lyaw, F2_3)
                  color(lock_glow, nl, F(F3_2 * pulse), F(F2_4 * pulse), F(F0_8 * pulse))
                end
                nl = nl + 1
                local ox, oz = yaw == 0 and 0.0 or F1_6, yaw == 0 and F1_6 or 0.0
                local k = F(F(1.3) * pulse)
                splats_add(glows, F(wx + ox), 0, F(wz + oz), F2_4, F2_4, 0, 0, 1.0, F0_7, F0_25, k)
                splats_add(glows, F(wx - ox), 0, F(wz - oz), F2_4, F2_4, 0, 0, 1.0, F0_7, F0_25, k)
              end
            end
          end
        end
      end
    end
  end
  done(lock, nl); done(lock_glow, nl)
  done(trapwall, nt); done(V.breakable[0], nb[0])
  if V.breakable[1] then done(V.breakable[1], nb[1]) end
  for f = 0, V.door_frames - 1 do done(V.door[f], nd[f]); done(V.door_glow[f], nd[f]) end
end
end

do
local nsp = {}

local F1_25, F3_6, F0_22 = F(1.25), F(3.6), F(0.22)
function sync_spawners(s)
  nsp[0], nsp[1], nsp[2] = 0, 0, 0
  for k = 0, s.nsp - 1 do
    local sp = s.sp[k]
    if sp.alive and on_screen(sp.x, 1.0, sp.y, 2.0) then
      local f = clampi(3 - sp.str, 0, 2)
      if not V.spawner[f] then f = 0 end
      local sm = V.spawner[f]
      if sm and nsp[f] < MAXSP then
        local n = nsp[f]
        local yaw, swell = F((k * 37 % 4) * QUARTER), F(F1_25 + F(F(F0_05 * sp.pulse) / 12.0))
        put_up(sm, n, sp.x, 0.0, sp.y, yaw, swell)
        color(sm, n, view_light_at(sp.x, F(sp.y + F1_2)))
        local kg = KIND_GLOW[sp.kind]
        local pulse = F(F(1.5 + F(F(F2_5 * sp.pulse) / 12.0)) + F(F0_4 * cw_sin(F(F(s.tick * F0_1) + k))))
        local sg = V.spawner_glow[f]
        if sg then
          put_up(sg, n, sp.x, 0.0, sp.y, yaw, swell)
          color(sg, n, F(kg[0] * pulse), F(kg[1] * pulse), F(kg[2] * pulse))
        end
        nsp[f] = n + 1
        local kl = KIND_GLOW_LIN[sp.kind]
        splats_add(V.glows, sp.x, 0, sp.y, F3_6, F3_6, 0, 0, kl[0], kl[1], kl[2], F(F0_9 + F(F(F0_6 * sp.pulse) / 12.0)))
        local kk = F(F0_22 + F(F(F0_25 * sp.pulse) / 12.0))
        beam(sp.x, sp.y, F3_2, F0_75, F(kg[0] * kk), F(kg[1] * kk), F(kg[2] * kk))
        shadow_at(sp.x, sp.y, 1.0, 0.5)
      end
    end
  end
  for f = 0, 2 do done(V.spawner[f], nsp[f]); done(V.spawner_glow[f], nsp[f]) end
end
end

do
local F2_6, F5_5, F0_95b, F3_4, F4_2 = F(2.6), F(5.5), F(0.95), F(3.4), F(4.2)

function sync_features(s, time)
  local sm = s.m
  local ne = 0
  local exit_im, exit_glow = V.exit_im, V.exit_glow
  local k = 0
  while k < sm.nexit and exit_im do
    local x, z = mz_wx(sm, sm.exit[k][0]), mz_wz(sm, sm.exit[k][1])
    local skip = sm.exit[k][2]
    local ph = F(F(time * F2_5) + k)
    put(exit_im, ne, x, 0.0, z, 0.0, 1.0)
    color(exit_im, ne, view_light_at(x, z))
    if exit_glow then
      put(exit_glow, ne, x, 0.0, z, 0.0, 1.0)
      local p = F(F2_6 + F(F0_9b * cw_sin(ph)))
      if s.state == ST_EXIT and not M.old_descent then p = F(p * F(1.0 + F(F1_2 * clampf(F(s.state_ticks / 40.0), 0.0, 1.0)))) end -- the way down opens up
      if skip > 1 then color(exit_glow, ne, F(F0_4 * p), F(F0_9b * p), F(F1_6 * p))
      else color(exit_glow, ne, F(F1_6 * p), F(F1_1 * p), F(0.5 * p)) end
    end
    ne = ne + 1
    do -- a wide pool of light that breathes round the hatch
      local br = F(0.5 + F(0.5 * cw_sin(ph)))
      local er, eg, eb
      if skip > 1 then er, eg, eb = F0_3, F0_6, 1.0 else er, eg, eb = 1.0, F0_75, F0_35 end
      splats_add(V.glows, x, 0, z, F3_4, F3_4, 0, 0, er, eg, eb, F2_6)
      local w = F(F4_2 + F(F1_4 * br))
      splats_add(V.glows, x, 0, z, w, w, 0, 0, er, eg, eb, F(F1_2 + F(F0_8 * br)))
    end
    do
      local p = F(F0_45 + F(F0_12b * cw_sin(ph)))
      if skip > 1 then beam(x, z, F5_5, F0_95b, F(F0_25 * p), F(F0_55 * p), F(1.0 * p))
      else beam(x, z, F5_5, F0_95b, F(1.0 * p), F(F0_7 * p), F(F0_3 * p)) end
    end
    k = k + 1
  end
  done(exit_im, ne); done(exit_glow, ne)
  local nt = 0
  local tele, tele_glow = V.tele, V.tele_glow
  k = 0
  while k < sm.ntele and tele do
    local x, z = mz_wx(sm, sm.tele[k][0]), mz_wz(sm, sm.tele[k][1])
    local yaw = F(time * F0_6)
    put(tele, nt, x, 0.0, z, yaw, 1.0)
    if tele_glow then put(tele_glow, nt, x, 0.0, z, yaw, 1.0); color(tele_glow, nt, 0.5, F1_4, 2.0) end
    nt = nt + 1
    splats_add(V.glows, x, 0, z, 3.0, 3.0, 0, 0, F0_3, F0_8, 1.0, F(F1_2 + F(F0_4 * cw_sin(F(F(time * 3.0) + k)))))
    k = k + 1
  end
  done(tele, nt); done(tele_glow, nt)
  local np = 0
  local trap = V.trap
  k = 0
  while k < sm.ntrap and trap do
    local x, z = mz_wx(sm, sm.trap[k][0]), mz_wz(sm, sm.trap[k][1])
    put_s(trap, np, x, 0.0, z, 0.0, 1.0, sm.trap[k][2] ~= 0 and 1.0 or F0_4, 1.0)
    color(trap, np, view_light_at(x, z))
    np = np + 1
    k = k + 1
  end
  done(trap, np)
end
end

do
local rk_seen, rt_seen = -1.0, -1
local cnt = {}
for k = 0, EK_KINDS - 1 do cnt[k] = {} end
local RATE = { [0] = F(1.2), 1.5, F(1.8), 1.0, F(1.2), F(0.7), F(2.4), F(0.9), F(2.4), 1.0, F(2.6), F(1.4) }
local SIZE = { [0] = 1.5, 1.5, F(1.4), F(1.4), F(1.6), F(1.6), F(1.7), F(1.3), F(1.4), F(1.4), 1.5, 1.5 }
local STR = { [0] = { [0] = 1.0, 1.0, 1.0 }, { [0] = F(1.2), F(1.2), F(1.2) }, { [0] = 1.0, 1.0, 1.0 }, { [0] = 1.0, F(0.72), F(0.62) } }
local glow = {}
for i = 0, MAXE - 1 do glow[i] = 0.0 end
local F0_82, F0_13, F0_06, F1_3, F1_7, F2_3b, F0_04, F0_03, F0_34 = F(0.82), F(0.13), F(0.06), F(1.3), F(1.7), F(2.3), F(0.04), F(0.03), F(0.34)
local attack_frame, hexer_hidden = sim.attack_frame, sim.hexer_hidden
function sync_monsters(s, time)
  if rk_seen ~= M.rim_k or rt_seen ~= V.theme then -- the edge follows its debug field (tuning runs) and the tileset
    rk_seen, rt_seen = M.rim_k, V.theme
    for k = 0, EK_KINDS - 1 do
      if V.k[k].edge_mat then set_color(V.k[k].edge_mat, edge_color(k, V.theme, rk_seen)) end
    end
  end
  for k = 0, EK_KINDS - 1 do local c = cnt[k] for f = 0, MB_MAXF - 1 do c[f] = 0 end end
  local drawn = 0
  local E = s.e
  for i = 0, MAXE - 1 do
    local e = E[i]
    if e.alive then
      local kind = e.kind
      local kv = V.k[kind]
      if kv.nwalk > 0 and on_screen(e.x, 1.0, e.y, kv.r) then
        local ph = F(F(F(time * RATE[kind]) * F(F0_85 + F(F0_3 * h01(i, 3)))) + F(h01(i, 4) * 8.0))
        local fr = trunc(F(F(ph - floor(ph)) * kv.nwalk))
        local af, tell = attack_frame(e)
        if af >= 0 and kv.natk > 0 then fr = kv.nwalk + minf(af, kv.natk - 1) end
        if e.frozen > 0 then fr = 0 end
        local im = kv.im[fr]
        local ck = cnt[kind]
        if im and ck[fr] < im.cap then
          local n = ck[fr]
          ck[fr] = n + 1
          -- a hit's glow swells in over a few frames and fades over a quarter of a second
          if e.age < 2 then glow[i] = 0.0 end
          local gi = glow[i]
          gi = F(gi + F(F((e.flash > 0 and 1.0 or 0.0) - gi) * (e.flash > 0 and F0_45 or F0_12b)))
          glow[i] = gi
          local hg = F(F(gi * gi) * F(3.0 - F(2.0 * gi)))
          local sc = F(F(SIZE[kind] * F(F0_82 + F(F0_13 * e.str))) * F(1.0 + F(F0_08 * hg)))
          local yaw = F(-e.face + F1_5708)
          local y = (kind == EK_DREAD or kind == EK_SHADE) and F(F0_05 + F(F0_06 * cw_sin(F(F(time * F2_2) + i)))) or 0.0
          put_up(im, n, e.x, y, e.y, yaw, sc)
          -- the body as modelled under the light where it stands; strength in the value
          local sv = STR[clampi(e.str, 1, 3)]
          local gr, gg, gb = view_light_at(e.x, e.y)
          local lm = maxf(gr, maxf(gg, gb))
          local lk = lm > F1_4 and F(F1_4 / lm) or 1.0 -- a torch tints, never burns out
          local cr, cg, cb = F(F(sv[0] * gr) * lk), F(F(sv[1] * gg) * lk), F(F(sv[2] * gb) * lk)
          if hg > F0_01 then cr, cg, cb = F(cr + F(F(3.0 - cr) * hg)), F(cg + F(F(F2_3b - cg) * hg)), F(cb + F(F(F1_9 - cb) * hg)) end
          if e.frozen > 0 then cr, cg, cb = F1_3, F1_7, F2_3b
          elseif e.slow > 0 then cr, cg, cb = F(cr * F0_55), F(cg * F0_8), F(cb * 1.5) end
          if af == 0 and e.flash <= 0 then
            local t = F(tell * tell)
            cr, cg = F(cr * F(1.0 + F(F1_2 * t))), F(cg * F(1.0 + F(F0_4 * t)))
          end
          if kind == EK_HEXER and hexer_hidden(s, e) then cr, cg, cb = F0_04, F0_03, F0_06 end
          if kind == EK_DREAD then cr, cg, cb = F(F0_45 + F(F0_15 * gr)), F(F0_55 + F(F0_15 * gg)), F(F0_9b + F(F0_15 * gb)) end
          if kind == EK_SHADE and e.flash <= 0 then -- a shade glows faintly of its own: pale, cold, never lost in the dark
            local p = F(F0_85 + F(F0_15 * cw_sin(F(F(time * 3.0) + i))))
            cr, cg, cb = F(F(F0_7 + F(F0_15 * gr)) * p), F(F(F0_85 + F(F0_15 * gg)) * p), F(F(F(1.15) + F(F0_15 * gb)) * p)
          end
          color(im, n, cr, cg, cb)
          shadow_at(e.x, e.y, F(F(F0_34 * sc) * (kind == EK_OGRE and F1_6 or 1.0)), F0_9b) -- a dark contact shadow
          drawn = drawn + 1
        end
      end
    end
  end
  for k = 0, EK_KINDS - 1 do
    local kv, ck = V.k[k], cnt[k]
    local f = 0
    while f < kv.nwalk + kv.natk and f < MB_MAXF do
      done(kv.im[f], ck[f])
      if kv.edge[f] then set_count(kv.edge[f], ck[f]) end -- its matrices are the body's
      f = f + 1
    end
  end
  V.st.enemies_drawn = drawn
end
end

do
local CC = { [0] = f3(1.0, 0.25, 0.18), f3(0.25, 0.5, 1.0), f3(0.75, 0.3, 1.0), f3(0.3, 1.0, 0.3) }
function hero_build(i, cls)
  -- the player's meshes for its class: every frame of every clip, shown one at a time
  for f = 0, MB_MAXF - 1 do
    local pf = V.pm[i][f]
    for g = 0, 3 do
      if pf[g] then cw.t3_object_remove(V.pl[i], pf[g]); pf[g] = nil end
    end
  end
  if V.pl_mat[i] then cw.rim_light_remove(V.pl_mat[i]); cw.t3_release(V.pl_mat[i]); V.pl_mat[i] = nil end -- the rim holds its material
  if V.pl_trim[i] then cw.t3_release(V.pl_trim[i]); V.pl_trim[i] = nil end
  local c = V.hero[cls]
  V.pl_cls[i] = cls
  if c.total == 0 then return end
  local bm = mat_std(0.5, 0.3)
  do -- a rim in the class colour: the hero's edge burns against the floor and the crowd
    local rd = cw.rim_light_default()
    local r, g, b = lin(CC[cls][0], CC[cls][1], CC[cls][2])
    rd.color = { r = r, g = g, b = b }
    rd.strength, rd.power, rd.near, rd.far, rd.close = 2.4, 2.2, 0, 1, 1
    cw.rim_light_apply(bm, rd)
  end
  local om = cw.t3_mesh_basic_material_new(0x000000) -- the outline: near black, back faces of the pushed-out hull
  set_color(om, F(0.01), F(0.008), F(0.012))
  cset(om, "t3_material", "side", cw.T3_BACK_SIDE)
  local tm = mat_glow()
  local K12, K45 = F(1.2), F(4.5)
  set_color(tm, F(K12 + F(K45 * PCOL[i][0])), F(K12 + F(K45 * PCOL[i][1])), F(K12 + F(K45 * PCOL[i][2]))) -- the team trim burns bright
  for f = 0, c.total - 1 do
    local pf = V.pm[i][f]
    local mbm = cw.t3_mesh_new(c.geo[0][f], bm)
    cw.t3_object_set(mbm, "visible", f == 0)
    cw.t3_object_add(V.pl[i], mbm)
    pf[0] = mbm
    cw.t3_release(mbm)
    local hg = hull(c.geo[0][f], HULL_D)
    if hg then
      local mo = cw.t3_mesh_new(hg, om)
      cw.t3_object_set(mo, "visible", f == 0)
      cw.t3_object_add(V.pl[i], mo)
      pf[3] = mo
      cw.t3_release(mo); cw.t3_release(hg)
    end
    if c.ngroup > 1 and c.geo[1][f] then
      local mt = cw.t3_mesh_new(c.geo[1][f], tm)
      cw.t3_object_set(mt, "visible", f == 0)
      cw.t3_object_add(V.pl[i], mt)
      pf[1] = mt
      cw.t3_release(mt)
    end
  end
  cw.t3_release(om)
  V.pl_mat[i], V.pl_trim[i] = bm, tm
  V.pl_frame[i] = 0
end
end

do
local pl_color = { r = 0.0, g = 0.0, b = 0.0 }
local F0_48, F6_0, F0_31, F55, F1E9 = F(0.48), 6.0, F(0.31), 55.0, F(1e9)
local CLASS = sim.CLASS
function sync_players(s, time)
  for i = 0, MAXP - 1 do
    local p = s.p[i]
    if not p.active then
      cw.node3d_set_position(V.pn[i], 0, -100, 0)
      cw.node_set_float(V.pl_light[i], "energy", 0)
      if V.pl_ring[i] then cw.t3_object_set(V.pl_ring[i], "visible", false) end -- an empty seat has no ring on the floor
    else
      if V.pl_cls[i] ~= p.cls then hero_build(i, p.cls) end
      local c = V.hero[p.cls]
      cw.node3d_set_position(V.pl_light[i], p.x, F2_2, p.y)
      cw.node_set_float(V.pl_light[i], "energy", p.down and 0 or F6_0)
      if V.pl_mat[i] then
        local gr, gg, gb = view_light_at(p.x, p.y)
        local hurt = p.hurt_t > 0 and F(1.0 + F(F0_25 * p.hurt_t)) or 1.0
        local lm = maxf(gr, maxf(gg, gb))
        local lk = lm > F1_3 and F(F1_3 / lm) or 1.0
        pl_color.r, pl_color.g, pl_color.b = F(F(gr * lk) * hurt), F(gg * lk), F(gb * lk)
        cset(V.pl_mat[i], "t3_material", "color", pl_color)
      end
      if not p.down then shadow_at(p.x, p.y, F0_48, F0_7) end
      local giant = p.charm[CH_GIANT] > 0 and 1.5 or 1.0
      local blink = (p.inv > 0 and p.stun <= 0 and (s.tick // 15) % 2 ~= 0) and 0.0 or 1.0 -- a slow blink (2 Hz, never a strobe)
      local ax, ay, az
      if p.down then ax, ay, az = p.x, -0.5, p.y else ax, ay, az = pull(p.x, 0.0, p.y, PULL_HERO) end
      if s.state == ST_EXIT and p.at_exit ~= 0 and not M.old_descent then -- the one who found the way goes down the stair
        local sm = s.m
        local best, bd = 0, F1E9
        for k = 0, sm.nexit - 1 do
          local dx, dz = F(mz_wx(sm, sm.exit[k][0]) - p.x), F(mz_wz(sm, sm.exit[k][1]) - p.y)
          local d2 = F(F(dx * dx) + F(dz * dz))
          if d2 < bd then bd, best = d2, k end
        end
        local u = clampf(F(s.state_ticks / F55), 0.0, 1.0)
        local w = clampf(F(u * 2.0), 0.0, 1.0)
        if sm.nexit > 0 then
          ax = F(ax + F(F(mz_wx(sm, sm.exit[best][0]) - p.x) * w))
          az = F(az + F(F(mz_wz(sm, sm.exit[best][1]) - p.y) * w))
        end
        ay = F(ay - F(F(F1_8 * u) * u))
        M.descents = M.descents + 1
      end
      cw.node3d_set_position(V.pn[i], ax, ay, az)
      local yaw = F(-p.face + F1_5708)
      if p.down then cw.node3d_set_rotation(V.pn[i], F1_4, yaw, 0)
      else cw.node3d_set_quaternion(V.pn[i], lean_q(yaw)) end
      if cw.node_valid(V.ring_node[i]) then cw.node3d_set_position(V.ring_node[i], p.x, 0, p.y) end -- the ring stays flat on the floor
      local gs = F(F1_9 * giant)
      cw.node3d_set_scale(V.pn[i], gs, gs, gs) -- a hero about a tile across
      if V.pl_ring[i] then cw.t3_object_set(V.pl_ring[i], "visible", not p.down and not M.hide_rings) end
      if c.total > 0 then
        local speed = F(sqrt(F(F(p.vx * p.vx) + F(p.vy * p.vy))))
        local clip, fr = 1, 0
        local cs = CLASS[p.cls]
        if p.firing > 0 and c.nclip > 2 then -- the throw, the cast, the draw: by where the shot's cooldown is
          clip = 2
          local t = F(1.0 - F(p.cd / (cs.shot_cd > 1 and cs.shot_cd or 1)))
          fr = c.first[2] + clampi(trunc(F(t * c.nf[2])), 0, c.nf[2] - 1)
        elseif p.melee_cd > cs.melee_cd // 3 and c.nclip > 3 then
          clip = 3
          local t = F(1.0 - F(p.melee_cd / (cs.melee_cd > 1 and cs.melee_cd or 1)))
          fr = c.first[3] + clampi(trunc(F(F(t * F1_6) * c.nf[3])), 0, c.nf[3] - 1)
        elseif speed > F0_6 and not p.down then
          clip = 0
          local ph = F(F(F(time * minf(F(speed / cs.speed), F1_3)) * F1_8) + F(i * F0_31))
          fr = c.first[0] + trunc(F(F(ph - floor(ph)) * c.nf[0]))
        else
          local ph = F(F(time * 0.5) + F(i * F0_31))
          fr = c.first[clip] + trunc(F(F(ph - floor(ph)) * (c.nf[clip] > 1 and c.nf[clip] or 1)))
        end
        fr = clampi(fr, 0, c.total - 1)
        local was, now = V.pm[i][V.pl_frame[i]], V.pm[i][fr]
        for g = 0, 3 do
          if was[g] then cw.t3_object_set(was[g], "visible", false) end
          if now[g] then cw.t3_object_set(now[g], "visible", blink > 0) end
        end
        V.pl_frame[i] = fr
      end
    end
  end
end
end

do
local nsh = {}
local F45, F36, F4_0, F0_55b, F30, F3_1416, F20 = 45.0, 36.0, 4.0, F(0.55), 30.0, F(3.1416), 20.0
function sync_shots(s, time)
  for k = 0, SK_KINDS - 1 do nsh[k] = 0 end
  local B = s.b
  for j = 0, MAXB - 1 do
    local b = B[j]
    if b.alive and on_screen(b.x, 1.0, b.y, 1.0) then
      local kind = b.kind
      local im = V.shot[kind]
      local n = nsh[kind]
      if im and n < im.cap then
        local yaw = F(-cw_atan2(b.vy, b.vx) + F1_5708)
        local y = 1.0
        if kind == SK_LOB or kind == SK_FIREBOMB then -- in its arc
          local total = kind == SK_LOB and F45 or F36
          local t = F(1.0 - F(b.life / total))
          y = F(F0_9b + F(F(F(F4_0 * t) * F(1.0 - t)) * (kind == SK_LOB and F1_6 or F1_2)))
        end
        if kind == SK_AXE or kind == SK_HAMMER then -- spinning end over end
          local h = F(yaw * 0.5)
          local a = F(b.age * F0_55b)
          local ha = F(a * 0.5)
          local qx, qy, qz, qw = qmul(0.0, cw_sin(h), 0.0, cw_cos(h), cw_sin(ha), 0.0, 0.0, cw_cos(ha))
          local x, yy, z = pull(b.x, y, b.y, PULL_SHOT)
          put_q(im, n, x, yy, z, qx, qy, qz, qw, 1.0)
        else
          local x, yy, z = pull(b.x, y, b.y, PULL_SHOT)
          put(im, n, x, yy, z, yaw, kind == SK_FIRE and F(1.0 + F(F0_15 * cw_sin(F(F(time * F30) + j)))) or 1.0)
        end
        color(im, n, 1.0, 1.0, 1.0)
        nsh[kind] = n + 1
        if kind ~= SK_ARROW and kind ~= SK_AXE and kind ~= SK_HAMMER then shadow_at(b.x, b.y, F0_25, F0_35) end
      end
    end
  end
  local total = 0
  for k = 0, SK_KINDS - 1 do done(V.shot[k], nsh[k]); total = total + nsh[k] end
  V.st.shots = total
  local ne = 0
  local embers = V.embers
  if embers then
    for i = 0, MAXP - 1 do
      local p = s.p[i]
      if p.active and not p.down and p.charm[CH_EMBERS] > 0 then
        for k = 0, 1 do
          local a = F(p.ember_a + F(k * F3_1416))
          put(embers, ne, F(p.x + F(cw_cos(a) * F1_8)), 1.0, F(p.y + F(cw_sin(a) * F1_8)), 0.0, F(1.0 + F(F0_2 * cw_sin(F(F(time * F20) + k)))))
          ne = ne + 1
        end
      end
    end
  end
  done(embers, ne)
end
end

do
local ITEM_GLOW = { [0] = f3(1.0, 0.85, 0.3), f3(0.35, 0.6, 1.0), f3(1.0, 0.8, 0.3), f3(1.0, 0.75, 0.35), f3(1.0, 0.75, 0.3), f3(1.0, 0.75, 0.3),
  f3(1.0, 0.6, 0.3), f3(1.0, 0.7, 0.4), f3(0.9, 0.7, 0.3), f3(1.0, 0.8, 0.5), f3(0.8, 0.4, 1.0), f3(0.4, 1.0, 0.8) }
local ELIXIR_COL = { [0] = f3(0.7, 0.75, 0.85), f3(1.0, 0.3, 0.2), f3(1.0, 0.85, 0.2), f3(0.4, 0.4, 1.0), f3(1.0, 0.5, 0.1), f3(0.3, 1.0, 0.4) }
local CHARM_COL = { [0] = f3(1, 0.8, 0.3), f3(1, 0.5, 0.2), f3(0.8, 0.9, 1), f3(0.5, 1, 0.6), f3(1, 0.4, 0.9), f3(0.5, 0.8, 1), f3(0.6, 0.9, 1), f3(1, 0.45, 0.1),
  f3(0.4, 0.7, 1), f3(1, 0.95, 0.6), f3(0.6, 0.5, 0.9), f3(1, 0.3, 0.3), f3(1, 0.4, 0.1), f3(0.6, 1, 0.9), f3(1, 0.85, 0.2), f3(1, 0.9, 0.4) }
local ITEM_GLOW_LIN, ELIXIR_COL_LIN, CHARM_COL_LIN = lin_table(ITEM_GLOW, IT_KINDS), lin_table(ELIXIR_COL, EL_KINDS), lin_table(CHARM_COL, CH_KINDS)

local nit, nch = {}, {}
for k = 0, IT_KINDS - 1 do nit[k] = { [0] = 0, 0, 0, 0 } end
local F0_18, F0_06b, F0_35b, F1_35, F2_4b, F4_0b, F0_7b, F1_5b, F2_6b, F3_4b, F0_42, F0_08b, F1_7b = F(0.18), F(0.06), F(0.35), F(1.35), F(2.4), 4.0, F(0.7), 1.5, F(2.6), F(3.4), F(0.42), F(0.08), F(1.7)
function sync_items(s, time)
  for k = 0, IT_KINDS - 1 do local t = nit[k] t[0], t[1], t[2], t[3] = 0, 0, 0, 0 end
  for c = 0, CH_KINDS - 1 do nch[c] = 0 end
  local total = 0
  local Gs = s.g
  for k = 0, MAXG - 1 do
    local g = Gs[k]
    if g.alive and on_screen(g.x, 0.5, g.y, 1.0) then
      local t3k = F(F(time * 3.0) + k)
      local bob, spin = F(F0_18 + F(F0_1 * cw_sin(t3k))), F(F(time * F1_2) + k)
      local gk_ = g.kind
      local gc, gcl = ITEM_GLOW[gk_], ITEM_GLOW_LIN[gk_]
      local glow_k = 1.0
      local skip = false
      if gk_ == IT_CHARM then
        local c = g.arg % CH_KINDS
        local im = V.charm[c]
        if not im then skip = true
        else
          local i = nch[c]
          nch[c] = i + 1
          if i >= im.cap then skip = true
          else
            local qx, qy, qz = pull(g.x, F(0.5 + bob), g.y, PULL_ITEM)
            put_up(im, i, qx, qy, qz, spin, F1_7b)
            color(im, i, 1.0, 1.0, 1.0)
            local cg = V.charm_glowf[c]
            if cg then
              put_up(cg, i, qx, qy, qz, spin, F1_7b)
              color(cg, i, F(CHARM_COL[c][0] * 2.5), F(CHARM_COL[c][1] * 2.5), F(CHARM_COL[c][2] * 2.5))
            end
            gc, gcl, glow_k = CHARM_COL[c], CHARM_COL_LIN[c], F1_6
          end
        end
      else
        local f, still = 0, false
        if gk_ >= IT_ROAST and gk_ <= IT_PLATE then f, still = gk_ - IT_ROAST, true
        elseif gk_ == IT_GOLD then f, still = 0, true
        elseif gk_ == IT_CUP then f, still = 1, true
        elseif gk_ == IT_CHEST or gk_ == IT_CHEST_TRAP then f, still = 2, true end
        local items = V.item[gk_]
        local im = items[f] or items[0]
        if not im then skip = true
        else
          local fi = items[f] and f or 0
          -- kinds sharing a model share its counters: count through the first kind that has it
          local owner = gk_
          for j = 0, gk_ - 1 do if V.item[j][fi] == im then owner = j break end end
          local i = nit[owner][fi]
          nit[owner][fi] = i + 1
          if i >= im.cap then skip = true
          else
            local y = still and 0.0 or F(F0_35b + bob)
            local yaw = still and F((k * 53 % 100) * F0_06b) or spin
            local sc_ = still and F1_35 or gk_ == IT_KEY and F2_4b or F1_6 -- a key reads from across the screen
            local qx, qy, qz = pull(g.x, y, g.y, PULL_ITEM)
            if still then put(im, i, qx, qy, qz, yaw, sc_) else put_up(im, i, qx, qy, qz, yaw, sc_) end
            color(im, i, view_light_at(g.x, g.y))
            local gm = V.item_glow[gk_][fi]
            if gm then
              if still then put(gm, i, qx, qy, qz, yaw, sc_) else put_up(gm, i, qx, qy, qz, yaw, sc_) end
              local lc = gk_ == IT_ELIXIR and ELIXIR_COL[g.arg % EL_KINDS] or gc
              local gk = gk_ == IT_KEY and F4_0b or F2_4b
              color(gm, i, F(lc[0] * gk), F(lc[1] * gk), F(lc[2] * gk))
            end
            if gk_ == IT_ELIXIR then gc, gcl, glow_k = ELIXIR_COL[g.arg % EL_KINDS], ELIXIR_COL_LIN[g.arg % EL_KINDS], F(1.4) end
            if gk_ == IT_POTION then glow_k = F1_5b end
            if gk_ == IT_KEY then glow_k = F2_6b end
            if still and gk_ ~= IT_CHEST and gk_ ~= IT_CHEST_TRAP then glow_k = F0_7b end
          end
        end
      end
      if not skip then
        local t4k = F(F(time * 4.0) + k)
        local gr = gk_ == IT_KEY and F(F3_4b + F(F0_6 * cw_sin(t4k))) or F2_2
        splats_add(V.glows, g.x, 0, g.y, gr, gr, 0, 0, gcl[0], gcl[1], gcl[2], F(glow_k * F(F0_85 + F(F0_15 * cw_sin(t4k)))))
        if gk_ == IT_KEY or gk_ == IT_POTION or gk_ == IT_ELIXIR or gk_ == IT_CHARM or gk_ == IT_CHEST then
          local p = F(F0_3 + F(F0_08b * cw_sin(t3k)))
          beam(g.x, g.y, F2_6b, F0_42, F(gcl[0] * p), F(gcl[1] * p), F(gcl[2] * p))
        end
        total = total + 1
      end
    end
  end
  for k = 0, IT_KINDS - 1 do
    for f = 0, 3 do
      local owner = true
      local ik = V.item[k][f]
      for j = 0, k - 1 do if V.item[j][f] and V.item[j][f] == ik then owner = false end end
      if owner and ik then done(ik, nit[k][f]); done(V.item_glow[k][f], nit[k][f]) end
    end
  end
  for c = 0, CH_KINDS - 1 do
    local owner = true
    local ch = V.charm[c]
    for j = 0, c - 1 do if V.charm[j] == ch then owner = false end end
    if owner then
      local sum = 0
      for j = c, CH_KINDS - 1 do if V.charm[j] == ch then sum = sum + nch[j] end end
      done(ch, minf(sum, ch and ch.cap or 0)); done(V.charm_glowf[c], nch[c])
    end
  end
  V.st.pickups = total
end
end

local hide, hide_env = 0, nil
local ZONE_POISON, ZONE_FIRE = { [0] = F(0.35), 1.0, F(0.2) }, { [0] = 1.0, F(0.42), F(0.08) }
local POOL_K = F(F(0.12) / PI)
function M.sync(s, time)
  if not V.root then return end
  cw.splats_begin(V.shadows)
  cw.splats_begin(V.glows)
  V.nbeam = 0
  sync_walls(s)
  sync_spawners(s)
  sync_features(s, time)
  sync_monsters(s, time)
  sync_players(s, time)
  sync_shots(s, time)
  sync_items(s, time)
  do -- clouds of poison and burning lumps on the floor
    for i = 0, MAXZ - 1 do
      local z = s.z[i]
      if z.alive then
        local fade, d = clampf(F(z.life / 40.0), 0.0, 1.0), F(z.r * F2_2)
        local zc = z.kind == 0 and ZONE_POISON or ZONE_FIRE
        splats_add(V.glows, z.x, 0, z.y, d, d, i, 0, zc[0], zc[1], zc[2], F(F(2.0 * fade) * F(F0_85 + F(F0_15 * cw_sin(F(F(s.tick * F0_2) + i))))))
      end
    end
  end
  cw.splats_end(V.shadows)
  cw.splats_end(V.glows)
  done(V.beam, V.nbeam)
  do -- development (A/B timing): CRAWLER_HIDE bits hide 1 the crowd, 2 the blob shadows, 4 the glows, 8 the walls, 16 the crowd's edges
    local env = cw.test_env("CRAWLER_HIDE")
    if env ~= hide_env then
      hide_env = env
      local d = env and string.match(env, "^%s*([+-]?%d+)")
      hide = d and math.tointeger(tonumber(d)) or 0
    end
    if hide ~= 0 then
      if hide & 1 ~= 0 then
        for k = 0, EK_KINDS - 1 do
          for f = 0, MB_MAXF - 1 do
            if V.k[k].im[f] then set_count(V.k[k].im[f], 0) end
            if V.k[k].edge[f] then set_count(V.k[k].edge[f], 0) end
          end
        end
      end
      if hide & 16 ~= 0 then for k = 0, EK_KINDS - 1 do for f = 0, MB_MAXF - 1 do if V.k[k].edge[f] then set_count(V.k[k].edge[f], 0) end end end end
      if hide & 2 ~= 0 then cset(cw.splats_mesh(V.shadows), "t3_instanced_mesh", "count", 0) end
      if hide & 4 ~= 0 then cset(cw.splats_mesh(V.glows), "t3_instanced_mesh", "count", 0) end
      if hide & 8 ~= 0 and V.b then for v = 0, MB_VARIANTS - 1 do if V.b.wall[v] then set_count(V.b.wall[v], 0) end end end
    end
  end
  -- the floor is baked and takes no real-time light: each moving light shows on it as a pool
  cw.splats_begin(V.pools)
  cw.splats_add_lights(V.pools, cw.node_parent(V.root), 0, POOL_K)
  cw.splats_end(V.pools)
end

return M
