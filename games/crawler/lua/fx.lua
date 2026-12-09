-- Crawler in Lua: fx.c, the effects. Render only: they read the simulation's events and the shots in flight, and
-- never feed it (no rng here: the C's fx draws none either, so the sim's hash is untouched). Built on the engine's
-- effect kit (../c/src/fx.c's header has the list): Explosion3D blasts, burst slots (one GPUParticles3D fires many
-- one-shots at their own places), DISTORT heat haze, clustered omni lights, Trail3D ribbons behind thrown axes and
-- hammers, and the remains (stains and burns as two sets of SHADOW splats).
--
--   fx.init(root)            fx_init                fx.free()               fx_free
--   fx.events(S)             fx_events: consumes S.ev[0..S.ev_n-1] and sets S.ev_n to 0
--   fx.tick(S, time)         fx_tick                fx.get_stats() -> t     fx_get_stats (t: { systems_live,
--                                                                           lights_live, booms, rumbles }, one table kept)
--   fx.level                 g_fx_level (main.lua sets it each frame: 0 Low .. 3 Ultra)
--   fx.ribbons               g_ribbons (main.lua: false under CRAWLER_NO_RIBBONS)
--   fx.ribbons_made          g_ribbons_made (the debug field fx.ribbons)
--   fx.remains_drawn         g_remains_drawn (the debug field fx.remains)
--
-- The state (C's FX and RM, file-scope structs) is kept in state.P.fx across a reload, with the module's fields.
--
-- WHERE IT DEPARTS FROM THE C (none changes a number the effects hold):
--   * pnode looks a property's type up in a table made once per node type from cw.node_props (C: cw_node_find_prop,
--     most derived first; the table is filled base first, so a derived type's entry overwrites its base's), then
--     parses the text with cw.value_parse as C does and sets a vec3 or a colour with cw.node_set_vec3 /
--     cw.node_set_color (C: the cw_value straight from the parse).
--   * CRAWLER_NO_REMAINS is read with cw.test_env (the switch main.lua reads its others with; C: getenv), once, at
--     the first fx.tick, as C's static does.
--   * fx_get_stats fills one table kept by the module (C returns a struct by value).
local cw = cw
local st = require "state"

local F, sqrt, floor = math.fround, math.sqrt, math.floor
local cw_sin, cw_cos = cw.sin, cw.cos
local burst_ = cw.particles_burst
local set_pos, node_set, node_set_color = cw.node3d_set_position, cw.node_set, cw.node_set_color
local splats_add = cw.splats_add

local MAXP, MAXB, MZ_THEMES = st.MAXP, st.MAXB, st.MZ_THEMES
local SK_AXE, SK_HAMMER, SK_FIRE, SK_ARROW, SK_IMPFIRE, SK_HEX, SK_FIREBOMB =
  st.SK_AXE, st.SK_HAMMER, st.SK_FIRE, st.SK_ARROW, st.SK_IMPFIRE, st.SK_HEX, st.SK_FIREBOMB
local CL_BRUTE, CL_WARDEN = st.CL_BRUTE, st.CL_WARDEN
local EK_SHADE, EK_DREAD, EK_OGRE, EK_IMP = st.EK_SHADE, st.EK_DREAD, st.EK_OGRE, st.EK_IMP
local IT_KEY, IT_POTION, IT_ROAST, IT_PLATE = st.IT_KEY, st.IT_POTION, st.IT_ROAST, st.IT_PLATE

local BIGS, SMALLB, WAVES, SHOT_LIGHTS, LIGHTS = 6, 12, 6, 6, 6
local RIBBONS = 8 -- the thrown axes' and hammers' motion ribbons
local REMAINS, REMAINS_FADE = 1024, 128
local REMAINS4 = REMAINS // 4

-- the module, kept across a reload (its fields are the C's globals; its functions are set again below)
st.P.fx = st.P.fx or { level = 2, ribbons = true, ribbons_made = 0, remains_drawn = 0, FX = nil, RM = nil }
local M = st.P.fx

local function new_remains(n)
  local a = {}
  for i = 0, n - 1 do a[i] = { x = 0.0, z = 0.0, yaw = 0.0, size = 0.0, r = 0.0, g = 0.0, b = 0.0, k = 0.0, born = 0 } end
  return a
end
local function zeros(n, v) local a = {} for i = 0, n - 1 do a[i] = v end return a end

-- fx_free: memset(&FX, 0, sizeof FX)
local function fx_zero()
  M.FX = {
    ready = false, root = nil,
    big = {}, small = {}, wave = {}, nb = 0, ns = 0, nw = 0,
    ribbon = {}, ribbon_b = zeros(RIBBONS, 0), ribbon_age = zeros(RIBBONS, 0), ribbon_fade = zeros(RIBBONS, 0), ribbons_made = 0,
    shot_light = {}, light = {}, motes = nil, motes_theme = 0,
    light_e = zeros(LIGHTS, 0.0), light_e0 = zeros(LIGHTS, 0.0), light_up = zeros(LIGHTS, 0.0),
    light_px = zeros(LIGHTS, 0.0), light_pz = zeros(LIGHTS, 0.0), light_age = zeros(LIGHTS, 0), nl = 0,
    rum_k = zeros(MAXP, 0.0), rum_end = zeros(MAXP, 0), want_low = zeros(MAXP, 0.0), want_high = zeros(MAXP, 0.0),
    want_ms = zeros(MAXP, 0), rumbles = 0,
    tick = 0, frame_hits = 0, frame_kills = 0, frame_booms = 0, booms_total = 0,
  }
end
if not M.FX then fx_zero() end

-- ── the remains: what a fight leaves on the floor ─────────────────────
-- (fx.c's comment: a stain where each monster fell, a burn where each blast went off, kept for the floor; two
-- sets of SHADOW splats; the oldest fade out as the set fills)
local function remains_tex(path)
  local png, len = cw.vfs_read(path)
  local tx = png and cw.t3_texture_load_memory(cw.bytes(png, len))
  -- (png is not freed: cw_vfs_read mallocs it, and cw.free is cw_free, which only takes cw_alloc memory and broke
  -- the heap on this block, the cart trapping in its first frame; the Lua API has no binding for free())
  if not tx then cw.error("crawler: the remains texture " .. path .. " did not load") return nil end
  cw.set(tx, "t3_texture", "generate_mipmaps", true)
  cw.set(tx, "t3_texture", "min_filter", cw.T3_LINEAR_MIPMAP_LINEAR)
  cw.set(tx, "t3_texture", "mag_filter", cw.T3_LINEAR)
  return tx
end
local function remains_init(root)
  local RM = { st = new_remains(REMAINS), bu = new_remains(REMAINS4), nst = 0, nbu = 0, floor = 0, floor_ticks = 0, tick = 0 }
  M.RM = RM
  RM.stain = cw.splats_new(root, "Stains", cw.SPLATS_SHADOW, REMAINS)
  RM.burn = cw.splats_new(root, "Burns", cw.SPLATS_SHADOW, REMAINS4)
  local a, b = remains_tex("fx/remains.png"), remains_tex("fx/burnt.png")
  if a then cw.splats_set_texture(RM.stain, a); cw.t3_release(a) end
  if b then cw.splats_set_texture(RM.burn, b); cw.t3_release(b) end
  RM.floor = -1
end

local C05, C03, C7, C62832, C085, C045, C09, C02, C092, C097, C07 = F(0.5), F(0.3), 7.0, F(6.2832), F(0.85), F(0.45), F(0.9), F(0.2),
  F(0.92), F(0.97), F(0.7)
-- (float)((seed * k) >> 8 & 0xffff) / 65536.0f, the multiply in 32 bits
local function hash01(seed, k) return F(F(((seed * k) & 0xffffffff) >> 8 & 0xffff) / 65536.0) end

-- a stain: the light it takes per channel (multiplied: the floor keeps 1 - k), from the kind's colour, kept dark and
-- low in saturation (a bruise of the colour, not paint)
local function stain_at(x, z, size, k0, k1, k2, dark, seed)
  local RM = M.RM
  local r = RM.st[RM.nst % REMAINS]
  RM.nst = RM.nst + 1
  local h = hash01(seed, 2654435761)
  r.x = F(x + F(F(h - C05) * C03))
  local h7 = F(h * C7)
  r.z = F(z + F(F(F(h7 - floor(h7)) - C05) * C03))
  r.yaw = F(h * C62832)
  r.size = F(size * F(C085 + F(C03 * h)))
  local t0, t1, t2 = F(1.0 - F(C045 * k0)), F(1.0 - F(C045 * k1)), F(1.0 - F(C045 * k2))
  local m = 0.0
  if t0 > m then m = t0 end
  if t1 > m then m = t1 end
  if t2 > m then m = t2 end
  r.r, r.g, r.b, r.k = F(t0 / m), F(t1 / m), F(t2 / m), dark
  r.born = RM.tick
end
local function burn_at(x, z, size, seed)
  local RM = M.RM
  local r = RM.bu[RM.nbu % REMAINS4]
  RM.nbu = RM.nbu + 1
  local h = hash01(seed, 2246822519)
  r.x, r.z, r.yaw, r.size = x, z, F(h * C62832), F(size * F(C09 + F(C02 * h)))
  r.r, r.g, r.b, r.k = C092, C097, 1.0, C07 -- soot: a little warm
  r.born = RM.tick
end
local C001, C06, C04 = F(0.01), F(0.6), F(0.4)
local function remains_draw(a, n, cap, set)
  local RM = M.RM
  local live = n < cap and n or cap
  cw.splats_begin(set)
  for i = 0, live - 1 do
    local idx = n > cap and (n + i) % cap or i -- oldest first
    local r = a[idx]
    local in_ = F(F(RM.tick - r.born) / 12.0) -- spreads over a fifth of a second
    if in_ > 1.0 then in_ = 1.0 end
    in_ = F(in_ * F(2 - in_))
    local out = 1.0
    if n > cap - REMAINS_FADE then -- the oldest fade as the set fills
      out = F(F(i + 1) / F(REMAINS_FADE))
      if out > 1.0 then out = 1.0 end
    end
    local k = F(in_ * out)
    local s = F(r.size * F(C06 + F(C04 * in_)))
    splats_add(set, r.x, C001, r.z, s, s, r.yaw, 0, r.r, r.g, r.b, F(r.k * k))
  end
  cw.splats_end(set)
  M.remains_drawn = M.remains_drawn + live
end

-- ── nodes ──────────────────────────────────────────────────────────────

local prop_types = {} -- a node type's properties' cw_type by name (see the departures)
local function types_of(n, tname)
  local t = prop_types[tname]
  if not t then
    t = {}
    for _, p in ipairs(cw.node_props(n)) do t[p.name] = p.type end
    prop_types[tname] = t
  end
  return t
end
local function pset(n, ty, k, text)
  if ty == cw.T_ENUM then node_set(n, k, text) return true end
  if not ty then return false end
  local ok, a, b, c, d = cw.value_parse(text, ty)
  if not ok then return false end
  if ty == cw.T_VEC3 then cw.node_set_vec3(n, k, a, b, c)
  elseif ty == cw.T_COLOR then node_set_color(n, k, a, b, c, d)
  else node_set(n, k, a) end
  return true -- (a set the engine refuses it logs itself, as in C)
end
local function pnode(parent, name, kv, seed)
  local n = cw.node_new("GPUParticles3D", name)
  cw.node_add_child(parent, n)
  local types = types_of(n, "GPUParticles3D")
  for i = 1, #kv, 2 do
    if not pset(n, types[kv[i]], kv[i], kv[i + 1]) then cw.warn("crawler: bad particle setting " .. kv[i] .. " = " .. kv[i + 1]) end
  end
  node_set(n, "emitting", false)
  node_set(n, "seed", seed)
  if cw.node_is(parent, "Explosion3D") then set_pos(n, 0, C05, 0) else set_pos(n, 0, -60, 0) end
  return n
end
-- a pool of one-shots as one system of burst slots: each burst fires the settings at its own place
local function bnode(name, kv, seed, slots)
  local n = pnode(M.FX.root, name, kv, seed)
  local per = math.tointeger(cw.node_get_prop(n, "amount")) or 1
  node_set(n, "bursts", slots)
  node_set(n, "amount", per * slots)
  set_pos(n, 0, 0, 0)
  return n
end
local function burst(n, x, y, z, dx, dy, dz) burst_(n, x, y, z, dx, dy, dz) end

-- ── the parts (fx.c's tables, setting for setting) ─────────────────────

-- the fireball's trail: small flipbook flames shed behind it, glowing past white so bloom takes them
local TRAIL = { "amount", "3", "lifetime", "0.42", "lifetime_random", "0.3", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.12", "direction", "vec3(0, 1, 0)", "spread", "180", "speed_min", "0.2", "speed_max", "0.9",
  "gravity", "vec3(0, 1.8, 0)", "damping", "2.5", "size", "0.85", "size_random", "0.35", "size_curve", "\"0 1, 0.5 0.8, 1 0.2\"",
  "color_ramp", "\"0 1 0.95 0.8 1, 0.25 1 0.6 0.2 0.9, 1 0.5 0.1 0.04 0\"", "energy", "3.2", "blend", "ADD",
  "texture", "\"fx/fire.png\"", "motion_texture", "\"fx/fire_mv.png\"", "hframes", "8", "vframes", "8", "spin", "1.2" }
local TRAIL_EMBERS = { "amount", "2", "lifetime", "0.9", "lifetime_random", "0.5", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.15", "spread", "180", "speed_min", "0.5", "speed_max", "2.2",
  "gravity", "vec3(0, -2.5, 0)", "damping", "1.2", "size", "0.05", "size_random", "0.5",
  "color_ramp", "\"0 1 0.85 0.5 1, 0.6 1 0.45 0.1 1, 1 0.6 0.1 0.02 0\"", "energy", "9", "blend", "ADD",
  "turbulence", "1.6", "turbulence_scale", "0.5", "draw_mode", "STRETCHED", "stretch", "0.03" }
local TRAIL_HAZE = { "amount", "1", "lifetime", "0.5", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "POINT", "spread", "30", "speed_min", "0.2", "speed_max", "0.6", "direction", "vec3(0, 1, 0)",
  "blend", "DISTORT", "distort_strength", "0.09", "size", "1.4", "size_curve", "\"0 0.5, 1 1.4\"",
  "color_ramp", "\"0 1 1 1 0, 0.2 1 1 1 1, 1 1 1 1 0\"", "texture", "\"fx/haze.png\"" }
-- the Ranger's arrow: a warm streak a body long shed along its flight, and a glint riding its head
local STREAK = { "amount", "3", "lifetime", "0.22", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "POINT", "spread", "2", "speed_min", "0.5", "speed_max", "1", "draw_mode", "STRETCHED", "stretch", "0.2", "size", "0.07",
  "color_ramp", "\"0 0.9 1 0.85 1, 1 0.4 0.8 0.5 0\"", "energy", "6", "blend", "ADD" }
local GLINT = { "amount", "1", "lifetime", "0.05", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "POINT", "spread", "0", "speed_min", "0", "speed_max", "0", "size", "0.42", "size_curve", "\"0 1, 1 0.6\"",
  "color_ramp", "\"0 1 1 0.9 1, 1 1 1 0.9 0\"", "energy", "10", "blend", "ADD" }
-- the Brute's thrown axe: a pale motion trail
local AXE_TRAIL = { "amount", "3", "lifetime", "0.18", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.3", "spread", "180", "speed_min", "0", "speed_max", "0.3", "size", "0.16", "size_curve", "\"0 1, 1 0.2\"",
  "color_ramp", "\"0 0.9 0.92 1 0.5, 1 0.6 0.7 0.9 0\"", "energy", "2", "blend", "ADD" }
local HIT = { "amount", "14", "lifetime", "0.35", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.05", "spread", "70", "speed_min", "2", "speed_max", "7",
  "gravity", "vec3(0, -8, 0)", "draw_mode", "STRETCHED", "stretch", "0.04", "size", "0.05",
  "color_ramp", "\"0 1 0.92 0.6 1, 1 1 0.4 0.1 0\"", "energy", "6", "blend", "ADD" }
-- the Brute's swing: a hot arc of streaks raked across in front
local SLASH = { "amount", "26", "lifetime", "0.22", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "POINT", "spread", "70", "speed_min", "6", "speed_max", "12", "draw_mode", "STRETCHED", "stretch", "0.06",
  "size", "0.07", "color_ramp", "\"0 1 0.95 0.85 1, 0.5 1 0.55 0.15 1, 1 0.7 0.15 0.05 0\"", "energy", "7", "blend", "ADD" }
-- the Warden's hammer: dust thrown up where it lands
local DUST = { "amount", "8", "lifetime", "1.1", "lifetime_random", "0.3", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.4", "direction", "vec3(0, 1, 0)", "spread", "80", "speed_min", "1", "speed_max", "3.2",
  "gravity", "vec3(0, 0.4, 0)", "damping", "2.2", "blend", "ALPHA", "soft_distance", "0.4", "size", "1.4", "size_curve", "\"0 0.4, 0.4 1, 1 1.5\"",
  "color_ramp", "\"0 0.7 0.64 0.55 0, 0.12 0.55 0.5 0.44 0.6, 1 0.4 0.38 0.35 0\"",
  "texture", "\"fx/smoke.png\"", "motion_texture", "\"fx/smoke_mv.png\"", "hframes", "8", "vframes", "8", "spin", "0.3" }
-- glitter: treasure, the magic's wisps, a pickup's spiral
local SPARKLE = { "amount", "18", "lifetime", "0.9", "lifetime_random", "0.4", "explosiveness", "0.9", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.35", "direction", "vec3(0, 1, 0)", "spread", "50", "speed_min", "1.5", "speed_max", "4",
  "gravity", "vec3(0, -4, 0)", "damping", "1.2", "size", "0.09", "size_random", "0.6",
  "color_ramp", "\"0 1 0.95 0.6 1, 0.6 1 0.8 0.3 1, 1 1 0.6 0.2 0\"", "energy", "8", "blend", "ADD" }
local WISP = { "amount", "6", "lifetime", "0.8", "lifetime_random", "0.3", "explosiveness", "0.8", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.3", "direction", "vec3(0, 1, 0)", "spread", "25", "speed_min", "2", "speed_max", "4.5",
  "gravity", "vec3(0, 1.5, 0)", "damping", "1.5", "size", "0.5", "size_curve", "\"0 0.4, 0.3 1, 1 0\"",
  "color_ramp", "\"0 0.7 0.85 1 1, 0.5 0.45 0.6 1 0.8, 1 0.3 0.3 1 0\"", "energy", "5", "blend", "ADD",
  "turbulence", "1.2", "turbulence_scale", "0.6" }
local SPIRAL = { "amount", "40", "lifetime", "0.9", "explosiveness", "0.6", "one_shot", "true",
  "emission_shape", "RING", "emission_radius", "0.8", "direction", "vec3(0, 1, 0)", "spread", "8", "speed_min", "2.5", "speed_max", "4.5",
  "emission_inner_radius", "0.6", "damping", "0.8", "trail_length", "8", "trail_width", "0.05", "size", "0.08", "size_random", "0.5",
  "color_ramp", "\"0 1 1 1 1, 0.5 1 1 1 1, 1 1 1 1 0\"", "energy", "9", "blend", "ADD" }
local GORE = { "amount", "10", "lifetime", "0.6", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.2", "spread", "70", "direction", "vec3(0, 1, 0)", "speed_min", "1.5", "speed_max", "4",
  "gravity", "vec3(0, -12, 0)", "size", "0.4", "size_curve", "\"0 0.5, 0.4 1, 1 1.2\"",
  "color_ramp", "\"0 0.35 0.32 0.3 0.8, 1 0.22 0.2 0.2 0\"", "blend", "ALPHA", "soft_distance", "0.3",
  "texture", "\"fx/smoke.png\"", "hframes", "8", "vframes", "8" }
local FROST = { "amount", "16", "lifetime", "0.5", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.15", "spread", "180", "speed_min", "2", "speed_max", "7",
  "gravity", "vec3(0, -9, 0)", "draw_mode", "STRETCHED", "stretch", "0.05", "size", "0.07",
  "color_ramp", "\"0 0.85 0.95 1 1, 1 0.4 0.7 1 0\"", "energy", "4", "blend", "ADD" }
-- the air: motes drifting over the whole screen (the emitter follows the camera)
local MOTES = { "amount", "220", "lifetime", "7", "lifetime_random", "0.4", "one_shot", "false",
  "emission_shape", "BOX", "emission_extents", "vec3(22, 0.6, 13)", "direction", "vec3(0, 1, 0)", "spread", "90", "speed_min", "0.1", "speed_max", "0.5",
  "gravity", "vec3(0.15, 0.05, 0.1)", "turbulence", "0.6", "turbulence_scale", "0.25", "size", "0.11", "size_random", "0.6",
  "color_ramp", "\"0 1 1 1 0, 0.2 1 1 1 1, 0.8 1 1 1 1, 1 1 1 1 0\"", "energy", "3", "blend", "ADD" }
local ARC = { "amount", "12", "lifetime", "0.14", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "BOX", "emission_extents", "vec3(0.05, 0.05, 1)", "spread", "180", "speed_min", "0", "speed_max", "0.6",
  "draw_mode", "STRETCHED", "stretch", "0.08", "size", "0.06", "color_ramp", "\"0 0.8 0.9 1 1, 1 0.5 0.7 1 0\"", "energy", "12", "blend", "ADD" }

-- the explosion kit: fire, flames, smoke, sparks that leave smoke (PARENT), debris that trails smoke, embers, haze
local K_FIRE = { "amount", "10", "lifetime", "1.1", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.6", "direction", "vec3(0, 1, 0)", "spread", "180", "speed_min", "0.4", "speed_max", "2",
  "gravity", "vec3(0, 1.6, 0)", "damping", "2.2", "size", "3.4", "size_random", "0.35", "size_curve", "\"0 0.5, 0.3 1, 1 1.2\"",
  "color_ramp", "\"0 1 1 1 0, 0.06 1 1 1 1, 0.75 1 0.85 0.8 0.85, 1 1 0.7 0.6 0\"", "energy", "1.8",
  "texture", "\"fx/fire.png\"", "motion_texture", "\"fx/fire_mv.png\"", "hframes", "8", "vframes", "8", "spin", "0.25", "soft_distance", "0.8" }
local K_SMOKE = { "amount", "14", "lifetime", "3.0", "lifetime_random", "0.2", "explosiveness", "0.75", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.7", "direction", "vec3(0, 1, 0)", "spread", "120", "speed_min", "1", "speed_max", "3.2",
  "gravity", "vec3(0, 0.9, 0)", "damping", "1.1", "turbulence", "1.1", "turbulence_scale", "0.3", "blend", "ALPHA", "sort", "true",
  "soft_distance", "0.9", "size", "3.4", "size_random", "0.3", "size_curve", "\"0 0.45, 0.3 1, 1 1.55\"",
  "color_ramp", "\"0 1 0.9 0.8 0, 0.08 0.55 0.52 0.48 0.85, 0.45 0.28 0.27 0.26 0.6, 1 0.22 0.22 0.23 0\"",
  "texture", "\"fx/smoke.png\"", "motion_texture", "\"fx/smoke_mv.png\"", "hframes", "8", "vframes", "8", "spin", "0.18", "camera_fade", "18" }
local K_SPARKS = { "amount", "120", "lifetime", "1.0", "lifetime_random", "0.4", "explosiveness", "0.95", "one_shot", "true",
  "emission_shape", "POINT", "spread", "180", "speed_min", "4", "speed_max", "13", "direction", "vec3(0, 1, 0)",
  "gravity", "vec3(0, -12, 0)", "damping", "0.5", "draw_mode", "STRETCHED", "stretch", "0.045", "size", "0.05",
  "color_ramp", "\"0 1 0.95 0.7 1, 0.5 1 0.5 0.12 1, 1 0.6 0.1 0.05 0\"", "energy", "8", "bounce", "0.45",
  "collision_radius", "0.03", "collide_depth", "true", "blend", "ADD" }
local K_SPARKSMOKE = { "amount", "120", "lifetime", "0.8", "emission_shape", "PARENT", "parent", "\"../Sparks\"",
  "one_shot", "true", "inherit_velocity", "0.02", "spread", "180", "speed_min", "0", "speed_max", "0.3", "gravity", "vec3(0, 0.5, 0)",
  "blend", "ALPHA", "soft_distance", "0.3", "size", "0.35", "size_curve", "\"0 0.3, 1 1.3\"",
  "color_ramp", "\"0 0.6 0.55 0.5 0, 0.2 0.4 0.38 0.36 0.35, 1 0.25 0.25 0.25 0\"",
  "texture", "\"fx/smoke.png\"", "hframes", "8", "vframes", "8" }
local K_DEBRIS = { "amount", "14", "lifetime", "1.5", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.3", "direction", "vec3(0, 1, 0)", "spread", "65", "speed_min", "4", "speed_max", "9",
  "gravity", "vec3(0, -12, 0)", "draw_mode", "MESH", "mesh_primitive", "BOX", "blend", "OPAQUE", "size", "0.16", "size_random", "0.6",
  "color", "color(0.16, 0.14, 0.13, 1)", "spin", "6", "bounce", "0.3", "collide_depth", "true" }
local K_TRAIL = { "amount", "140", "lifetime", "1.0", "emission_shape", "PARENT", "parent", "\"../Debris\"",
  "one_shot", "true", "inherit_velocity", "0.05", "spread", "180", "speed_min", "0.1", "speed_max", "0.5", "gravity", "vec3(0, 0.6, 0)",
  "blend", "ALPHA", "soft_distance", "0.4", "size", "0.6", "size_curve", "\"0 0.4, 1 1.4\"",
  "color_ramp", "\"0 0.8 0.75 0.7 0, 0.15 0.5 0.47 0.45 0.5, 1 0.3 0.3 0.3 0\"",
  "texture", "\"fx/smoke.png\"", "hframes", "8", "vframes", "8", "spin", "0.4" }
local K_EMBERS = { "amount", "50", "lifetime", "1.8", "lifetime_random", "0.5", "explosiveness", "0.8",
  "one_shot", "true", "emission_shape", "SPHERE", "emission_radius", "0.8", "spread", "180", "speed_min", "0.5", "speed_max", "3",
  "gravity", "vec3(0, 1.2, 0)", "damping", "1", "size", "0.06", "size_random", "0.5",
  "color_ramp", "\"0 1 0.7 0.3 1, 0.7 1 0.4 0.1 1, 1 0.6 0.1 0.02 0\"", "energy", "7", "blend", "ADD",
  "turbulence", "2", "turbulence_scale", "0.4" }
local K_HAZE = { "amount", "18", "lifetime", "1.6", "explosiveness", "0.35", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.9", "direction", "vec3(0, 1, 0)", "spread", "50", "speed_min", "0.8", "speed_max", "2.0",
  "turbulence", "0.7", "blend", "DISTORT", "distort_strength", "0.12", "size", "3", "size_curve", "\"0 0.6, 1 1.6\"",
  "color_ramp", "\"0 1 1 1 0, 0.15 1 1 1 1, 1 1 1 1 0\"" }
local S_FIRE = { "amount", "5", "lifetime", "0.6", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.25", "direction", "vec3(0, 1, 0)", "spread", "180", "speed_min", "0.3", "speed_max", "1.6",
  "gravity", "vec3(0, 1.4, 0)", "damping", "2", "size", "1.6", "size_random", "0.3", "size_curve", "\"0 0.5, 0.3 1, 1 1.1\"",
  "color_ramp", "\"0 1 1 1 0, 0.08 1 1 1 1, 1 1 0.75 0.6 0\"", "energy", "2.4",
  "texture", "\"fx/fire.png\"", "motion_texture", "\"fx/fire_mv.png\"", "hframes", "8", "vframes", "8", "spin", "0.4", "soft_distance", "0.5" }
local S_SPARKS = { "amount", "36", "lifetime", "0.7", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "POINT", "spread", "180", "speed_min", "3", "speed_max", "8", "direction", "vec3(0, 1, 0)",
  "gravity", "vec3(0, -12, 0)", "draw_mode", "STRETCHED", "stretch", "0.04", "size", "0.04", "bounce", "0.4", "collide_depth", "true",
  "color_ramp", "\"0 1 0.9 0.6 1, 1 1 0.4 0.1 0\"", "energy", "7", "blend", "ADD" }
local S_SPARKSMOKE = { "amount", "36", "lifetime", "0.6", "emission_shape", "PARENT", "parent", "\"../Sparks\"",
  "one_shot", "true", "spread", "180", "speed_min", "0", "speed_max", "0.2", "gravity", "vec3(0, 0.6, 0)",
  "blend", "ALPHA", "soft_distance", "0.3", "size", "0.25", "size_curve", "\"0 0.3, 1 1.2\"",
  "color_ramp", "\"0 0.6 0.55 0.5 0, 0.2 0.4 0.38 0.36 0.3, 1 0.25 0.25 0.25 0\"", "texture", "\"fx/smoke.png\"", "hframes", "8", "vframes", "8" }
local S_SMOKE = { "amount", "4", "lifetime", "1.6", "explosiveness", "0.9", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.3", "direction", "vec3(0, 1, 0)", "spread", "90", "speed_min", "0.4", "speed_max", "1.4",
  "gravity", "vec3(0, 0.8, 0)", "damping", "1.2", "blend", "ALPHA", "soft_distance", "0.5", "size", "1.4", "size_curve", "\"0 0.4, 0.3 1, 1 1.4\"",
  "color_ramp", "\"0 0.8 0.7 0.6 0, 0.12 0.45 0.42 0.4 0.6, 1 0.25 0.25 0.26 0\"",
  "texture", "\"fx/smoke.png\"", "motion_texture", "\"fx/smoke_mv.png\"", "hframes", "8", "vframes", "8", "spin", "0.2" }
local S_DEBRIS = { "amount", "6", "lifetime", "1.0", "explosiveness", "1", "one_shot", "true",
  "emission_shape", "SPHERE", "emission_radius", "0.2", "direction", "vec3(0, 1, 0)", "spread", "60", "speed_min", "3", "speed_max", "6",
  "gravity", "vec3(0, -12, 0)", "draw_mode", "MESH", "mesh_primitive", "BOX", "blend", "OPAQUE", "size", "0.1", "size_random", "0.5",
  "color", "color(0.14, 0.12, 0.11, 1)", "spin", "6", "bounce", "0.3", "collide_depth", "true" }

local function boom_node(name, big, seed)
  local FX = M.FX
  local e = cw.node_new("Explosion3D", name)
  node_set(e, "autostart", false)
  cw.node_set_float(e, "duration", big and 3.4 or 2.0)
  cw.node_set_float(e, "flash_energy", big and 150.0 or 55.0)
  cw.node_set_float(e, "flash_range", big and 13.0 or 7.0)
  cw.node_set_float(e, "flash_duration", big and 0.45 or 0.28)
  node_set(e, "scorch_texture", "fx/scorch.png")
  -- into the tree only now: it loads its scorch sheet as it enters, and the default sheet (scorch.png) is not packed
  cw.node_add_child(FX.root, e)
  cw.node_set_float(e, "scorch_size", big and 4.5 or 1.8)
  cw.node_set_float(e, "scorch_time", big and 6.0 or 2.5)
  cw.node_set_float(e, "scorch_life", big and 30.0 or 14.0)
  cw.node_set_float(e, "scorch_glow", big and 3.0 or 2.0)
  cw.node_set_float(e, "shake_amount", 0) -- never: the pads rumble instead
  set_pos(e, 0, -60, 0)
  if big then
    pnode(e, "Fire", K_FIRE, seed); pnode(e, "Smoke", K_SMOKE, seed + 2)
    pnode(e, "Sparks", K_SPARKS, seed + 3); pnode(e, "SparkSmoke", K_SPARKSMOKE, seed + 4)
    pnode(e, "Debris", K_DEBRIS, seed + 5); pnode(e, "DebrisTrail", K_TRAIL, seed + 6)
    pnode(e, "Embers", K_EMBERS, seed + 7); pnode(e, "Haze", K_HAZE, seed + 8)
  else
    pnode(e, "Fire", S_FIRE, seed); pnode(e, "Sparks", S_SPARKS, seed + 1); pnode(e, "SparkSmoke", S_SPARKSMOKE, seed + 2)
    pnode(e, "Smoke", S_SMOKE, seed + 3); pnode(e, "Debris", S_DEBRIS, seed + 4)
  end
  local w = cw.node_new("Shockwave3D", "Wave")
  cw.node_add_child(e, w)
  node_set(w, "ground", true)
  node_set(w, "autostart", false)
  cw.node_set_float(w, "max_radius", big and 7.0 or 2.6)
  cw.node_set_float(w, "duration", big and 0.7 or 0.4)
  cw.node_set_float(w, "thickness", big and 1.2 or 0.6)
  cw.node_set_float(w, "strength", big and 0.6 or 0.35)
  set_pos(w, 0, C03, 0)
  return e
end
local function wave_node()
  local w = cw.node_new("Shockwave3D", "Ring")
  cw.node_add_child(M.FX.root, w)
  node_set(w, "ground", true)
  node_set(w, "autostart", false)
  cw.node_set_float(w, "max_radius", 3.0)
  cw.node_set_float(w, "duration", 0.45)
  cw.node_set_float(w, "thickness", 0.7)
  cw.node_set_float(w, "strength", 0.22)
  set_pos(w, 0, -60, 0)
  return w
end
local function omni(name, range)
  local l = cw.node_new("OmniLight3D", name)
  cw.node_add_child(M.FX.root, l)
  set_pos(l, 0, -60, 0)
  cw.node_set_float(l, "energy", 0)
  cw.node_set_float(l, "range", range)
  cw.node_set_float(l, "decay", 2)
  cw.node_set_float(l, "fog_energy", 0)
  return l
end

function M.free() fx_zero() end

function M.init(root)
  M.free()
  local FX = M.FX
  FX.root = cw.node_new("Node3D", "FX")
  cw.node_add_child(root, FX.root)
  local ls = cw.node_new("LightingSettings", "Lighting")
  cw.node_add_child(FX.root, ls)
  node_set(ls, "mode", "CLUSTERED")
  cw.node_set_float(ls, "cluster_far", 60)
  for i = 0, BIGS - 1 do FX.big[i] = boom_node("BigBlast", true, 100 + i * 10) end
  for i = 0, SMALLB - 1 do FX.small[i] = boom_node("SmallBlast", false, 200 + i * 10) end
  for i = 0, WAVES - 1 do FX.wave[i] = wave_node() end
  FX.trail = bnode("FireTrail", TRAIL, 300, 96)
  FX.trail_embers = bnode("FireTrailEmbers", TRAIL_EMBERS, 310, 96)
  FX.trail_haze = bnode("FireTrailHaze", TRAIL_HAZE, 320, 32)
  FX.streak = bnode("ArrowStreak", STREAK, 330, 96)
  FX.glint = bnode("ArrowGlint", GLINT, 340, 48)
  FX.axe_trail = bnode("AxeTrail", AXE_TRAIL, 350, 48)
  FX.hit = bnode("Hit", HIT, 360, 32)
  FX.slash = bnode("Slash", SLASH, 370, 16)
  FX.dust = bnode("Dust", DUST, 380, 16)
  FX.sparkle = bnode("Sparkle", SPARKLE, 390, 24)
  FX.wisp = bnode("Wisp", WISP, 400, 64)
  FX.spiral = bnode("Spiral", SPIRAL, 410, 8)
  FX.coins = bnode("Coins", SPARKLE, 420, 12)
  FX.gore = bnode("Gore", GORE, 430, 32)
  FX.frost = bnode("Frost", FROST, 440, 16)
  FX.arc = bnode("Arc", ARC, 450, 24)
  for i = 0, RIBBONS - 1 do
    local r = cw.node_new("Trail3D", "WeaponRibbon")
    FX.ribbon[i] = r
    cw.node_add_child(FX.root, r)
    node_set(r, "length", 10)
    cw.node_set_float(r, "width", 0.42)
    cw.node_set_float(r, "energy", 1)
    node_set(r, "blend", "ALPHA")
    node_set_color(r, "color", 0.86, 0.9, 1.0, 0.42)
    node_set(r, "color_ramp", "0 1 1 1 0, 0.7 1 1 1 0.6, 1 1 1 1 1")
    node_set(r, "emitting", false)
    node_set(r, "visible", false)
    FX.ribbon_b[i] = -1
  end
  FX.motes = pnode(FX.root, "Motes", MOTES, 470)
  node_set(FX.motes, "emitting", true)
  FX.motes_theme = -1
  for i = 0, SHOT_LIGHTS - 1 do FX.shot_light[i] = omni("ShotLight", 7.5) end
  for i = 0, LIGHTS - 1 do FX.light[i] = omni("Flash", 10) end
  remains_init(FX.root)
  FX.ready = true
end

-- ── rumble ─────────────────────────────────────────────────────────────

local function rumble(p, low, high, ms)
  local FX = M.FX
  if p < 0 or p >= MAXP or F(low + high) <= F(FX.want_low[p] + FX.want_high[p]) then return end
  FX.want_low[p], FX.want_high[p], FX.want_ms[p] = low, high, ms
end
local C005 = F(0.05)
local function rumble_near(s, x, y, reach, k0, ms)
  for i = 0, MAXP - 1 do
    local p = s.p[i]
    if p.active then
      local dx, dy = F(p.x - x), F(p.y - y)
      local d = F(sqrt(F(F(dx * dx) + F(dy * dy))))
      local k = F(1.0 - F(d / reach))
      if k > C005 then
        local kk = F(F(k0 * k) * k)
        rumble(i, kk, F(F(F(C03 * k0) * k) * k), ms)
      end
    end
  end
end
local function rumble_send()
  local FX = M.FX
  for i = 0, MAXP - 1 do
    local k = F(FX.want_low[i] + FX.want_high[i])
    if k > 0 and (FX.tick >= FX.rum_end[i] or k >= FX.rum_k[i]) then
      cw.input_rumble(i, FX.want_low[i], FX.want_high[i], FX.want_ms[i])
      FX.rum_k[i], FX.rum_end[i] = k, (FX.tick + FX.want_ms[i] * 60 // 1000) & 0xffffffff
      FX.rumbles = FX.rumbles + 1
    end
    FX.want_low[i], FX.want_high[i], FX.want_ms[i] = 0.0, 0.0, 0
  end
end

local stats = { systems_live = 0, lights_live = 0, booms = 0, rumbles = 0 }
function M.get_stats()
  local FX = M.FX
  stats.systems_live, stats.lights_live = 0, 0
  stats.booms = FX.booms_total
  stats.rumbles = FX.rumbles
  for i = 0, LIGHTS - 1 do if FX.light_e[i] > C001 then stats.lights_live = stats.lights_live + 1 end end
  return stats
end

local function flash(x, y, z, e, r, g, b)
  local FX = M.FX
  if M.level <= 0 and e < 40 then return end -- the Low preset keeps the big flashes only
  -- a flash swells over four frames and fades over about a third of a second. Hits in a row in one place feed the
  -- young flash already there instead of lighting another, so they hold a glow rather than retrigger a flicker
  for k = 0, LIGHTS - 1 do
    local dx, dz = F(FX.light_px[k] - x), F(FX.light_pz[k] - z)
    if FX.light_e[k] > C05 and FX.light_age[k] < 18 and F(F(dx * dx) + F(dz * dz)) < 9.0 then
      if e > FX.light_e[k] then FX.light_e[k] = e; FX.light_e0[k] = e end
      if FX.light_age[k] > 4 then FX.light_age[k] = 4 end
      return
    end
  end
  local i = FX.nl % LIGHTS
  FX.nl = FX.nl + 1
  set_pos(FX.light[i], x, y, z)
  node_set_color(FX.light[i], "color", r, g, b, 1)
  FX.light_e[i], FX.light_e0[i] = e, e
  FX.light_up[i], FX.light_age[i], FX.light_px[i], FX.light_pz[i] = 0.0, 0, x, z
end
local C16 = F(1.6)
local function blast(x, z, r, big)
  local FX = M.FX
  FX.booms_total = FX.booms_total + 1
  local fb = FX.frame_booms
  FX.frame_booms = fb + 1
  if fb > (big and 3 or 6) then return end -- a chain of blasts in one frame: the first few carry it
  local e
  if big then e = FX.big[FX.nb % BIGS]; FX.nb = FX.nb + 1 else e = FX.small[FX.ns % SMALLB]; FX.ns = FX.ns + 1 end
  set_pos(e, x, 0, z)
  if big then
    local mr = F(r * C16)
    cw.node_set_float(cw.node_get(e, "Wave"), "max_radius", mr > 4.0 and mr or 4.0)
  end
  cw.node3d_global_transform(e)
  cw.explosion_fire(e)
end
local C025 = F(0.25)
local function ring(x, z, r)
  local FX = M.FX
  local w = FX.wave[FX.nw % WAVES]
  FX.nw = FX.nw + 1
  set_pos(w, x, C025, z)
  cw.node_set_float(w, "max_radius", r)
  cw.node3d_global_transform(w)
  cw.shockwave_fire(w)
end

local function f3(a, b, c) return { [0] = F(a), F(b), F(c) } end
local KCOL = { [0] = f3(0.6, 0.8, 1.0), f3(0.9, 0.85, 0.6), f3(1.0, 0.45, 0.15), f3(1.0, 0.55, 0.2), f3(0.75, 0.35, 1.0), f3(0.5, 0.7, 1.0),
  f3(0.9, 0.8, 0.3), f3(0.9, 0.3, 0.2), f3(1.0, 0.35, 0.1), f3(0.5, 1.0, 0.3), f3(0.4, 1.0, 0.8), f3(0.3, 1.0, 0.6) }

local C11, C14, C12, C055, C015, C08, C18, C22, C26, C17, C022, C042, C44, C32, C0628 =
  F(1.1), F(1.4), F(1.2), F(0.55), F(0.15), F(0.8), F(1.8), F(2.2), F(2.6), F(1.7), F(0.22), F(0.42), F(4.4), F(3.2), F(0.628)
local C1e4, C035, C012, C09r, C085c, C06c, C01, C15, C25 = F(1e-4), F(0.35), F(0.12), F(0.9), F(0.85), F(0.6), F(0.1), F(1.5), F(2.5)
local EV_SHOT, EV_HIT, EV_KILL, EV_BOOM, EV_HURT, EV_DOWN, EV_REJOIN, EV_PICK, EV_DOOR, EV_SPAWN, EV_SPAWNER_HIT, EV_SPAWNER_DIE =
  st.EV_SHOT, st.EV_HIT, st.EV_KILL, st.EV_BOOM, st.EV_HURT, st.EV_DOWN, st.EV_REJOIN, st.EV_PICK, st.EV_DOOR, st.EV_SPAWN, st.EV_SPAWNER_HIT, st.EV_SPAWNER_DIE
local EV_MAGIC, EV_FOOD_BREAK, EV_POTION_BREAK, EV_WALL_BREAK, EV_TRAP, EV_TELEPORT, EV_EXIT, EV_MELEE, EV_SWIPE, EV_ESHOT, EV_LOB_LAND =
  st.EV_MAGIC, st.EV_FOOD_BREAK, st.EV_POTION_BREAK, st.EV_WALL_BREAK, st.EV_TRAP, st.EV_TELEPORT, st.EV_EXIT, st.EV_MELEE, st.EV_SWIPE, st.EV_ESHOT, st.EV_LOB_LAND
local EV_DRAIN, EV_CLOUD, EV_CHARM, EV_ELIXIR, EV_CHEST, EV_STUN, EV_SHATTER, EV_ARC, EV_BOUNCE, EV_TREASURE, EV_AMBUSH =
  st.EV_DRAIN, st.EV_CLOUD, st.EV_CHARM, st.EV_ELIXIR, st.EV_CHEST, st.EV_STUN, st.EV_SHATTER, st.EV_ARC, st.EV_BOUNCE, st.EV_TREASURE, st.EV_AMBUSH

function M.events(s)
  local FX = M.FX
  if not FX.ready then s.ev_n = 0 return end
  FX.frame_hits, FX.frame_kills, FX.frame_booms = 0, 0, 0
  local RM = M.RM
  local lvl = M.level
  for i = 0, s.ev_n - 1 do
    local e = s.ev[i]
    local x, z = e.x, e.y
    local kind = e.kind
    if kind == EV_SHOT then
      if e.b == SK_FIRE then
        flash(F(x + F(e.z * C06c)), C14, F(z + F(e.w * C06c)), 18, 1, C055, C02)
        burst(FX.trail, F(x + F(e.z * C06c)), C11, F(z + F(e.w * C06c)), e.z, 0, e.w)
      end
      if e.a < MAXP then rumble(e.a, 0.0, (e.b == SK_AXE or e.b == SK_HAMMER) and C025 or C012, 50) end
    elseif kind == EV_HIT then
      local fh = FX.frame_hits
      FX.frame_hits = fh + 1
      if not (fh > (lvl >= 2 and 16 or lvl >= 1 and 10 or 6)) then
        local l = F(F(sqrt(F(F(e.z * e.z) + F(e.w * e.w)))) + C1e4)
        local dx, dz = F(-e.z / l), F(-e.w / l)
        if e.b == SK_HAMMER then -- the Warden's hammer: dust and a ring
          burst(FX.dust, x, C03, z, 0, 1, 0); burst(FX.hit, x, C09r, z, dx, C04, dz)
          if lvl >= 1 then ring(x, z, C22) end
        elseif e.b == SK_ARROW then burst(FX.hit, x, 1.0, z, dx, C02, dz); burst(FX.glint, x, 1.0, z, 0, 0, 0)
        elseif e.b == SK_AXE then burst(FX.hit, x, 1.0, z, dx, C03, dz); burst(FX.slash, x, 1.0, z, dx, 0, dz)
        elseif e.b == SK_FIRE then burst(FX.trail, x, 1.0, z, 0, 1, 0)
        else burst(FX.hit, x, 1.0, z, dx, C03, dz) end
      end
    elseif kind == EV_MELEE then
      local fh = FX.frame_hits
      FX.frame_hits = fh + 1
      if not (fh > 16) then
        if e.b == CL_BRUTE then
          burst(FX.slash, x, C11, z, e.z, C005, e.w); burst(FX.hit, x, 1.0, z, e.z, C03, e.w); flash(x, C14, z, 10, 1, C06c, C03)
        elseif e.b == CL_WARDEN then
          burst(FX.dust, x, C03, z, 0, 1, 0); burst(FX.hit, x, C09r, z, e.z, C04, e.w); ring(x, z, C18)
        else burst(FX.hit, x, 1.0, z, e.z, C03, e.w) end
        if e.a < MAXP then rumble(e.a, C035, C025, 70) end
      end
    elseif kind == EV_KILL then
      -- a body's stain (every kill, past the effects' cap: it costs one splat); shades and dreads leave pale ash
      if e.a == EK_SHADE or e.a == EK_DREAD then stain_at(x, z, C11, C02, C02, C02, C022, RM.nst + 77)
      else local kc = KCOL[e.a] stain_at(x, z, e.a == EK_OGRE and C26 or C17, kc[0], kc[1], kc[2], C042, RM.nst + 13) end
      local fk = FX.frame_kills
      FX.frame_kills = fk + 1
      if not (fk > (lvl >= 2 and 24 or lvl >= 1 and 14 or 8)) then
        if e.a == EK_SHADE or e.a == EK_DREAD then burst(FX.wisp, x, C08, z, 0, 1, 0)
        else burst(FX.gore, x, C05, z, 0, 1, 0) end
        if e.a == EK_OGRE and e.b < MAXP then rumble(e.b, C05, C02, 90) end
      end
    elseif kind == EV_BOOM then
      local big = e.a ~= 0
      blast(x, z, e.z, big)
      local bs
      if big then bs = 6.0 else bs = F(e.z * C18); if bs < C22 then bs = C22 end end
      burn_at(x, z, bs, RM.nbu + 5)
      rumble_near(s, x, z, big and 24.0 or 10.0, big and 1.0 or C04, big and 260 or 120)
    elseif kind == EV_HURT then
      if e.a < MAXP then rumble(e.a, C035, C085c, 90) end
      burst(FX.hit, x, C11, z, 0, 1, 0)
    elseif kind == EV_DOWN then
      blast(x, z, 1.5, false)
      if e.a < MAXP then rumble(e.a, 1.0, C06c, 400) end
    elseif kind == EV_REJOIN then
      burst(FX.spiral, x, C01, z, 0, 1, 0); flash(x, 2, z, 40, 1, 1, 1)
    elseif kind == EV_MAGIC then -- a wave of light across the screen from the caster's middle
      local k = e.b ~= 0 and C04 or 1.0
      ring(x, z, e.b ~= 0 and 5.0 or 20.0)
      flash(x, 4, z, F(260 * k), C07, C085c, 1.0)
      for j = 0, (e.b ~= 0 and 3 or 10) - 1 do
        local a = F(F(j) * C0628)
        burst(FX.wisp, F(x + F(F(cw_cos(a) * 4) * k)), 1.0, F(z + F(F(cw_sin(a) * 3) * k)), 0, 1, 0)
      end
      if e.a < MAXP then rumble(e.a, F(C09r * k), F(C05 * k), 300) end
    elseif kind == EV_SPAWN then
      if lvl >= 1 then burst(FX.wisp, x, C06c, z, 0, 1, 0) end
    elseif kind == EV_SPAWNER_HIT then burst(FX.hit, x, 1.0, z, 0, 1, 0)
    elseif kind == EV_SPAWNER_DIE then
      local kc = KCOL[e.a]
      blast(x, z, 3.0, true)
      burn_at(x, z, C44, RM.nbu + 9); stain_at(x, z, C32, kc[0], kc[1], kc[2], C05, RM.nst + 3)
      for _ = 0, 1 do burst(FX.sparkle, x, 1.0, z, 0, 1, 0) end
      flash(x, 2, z, 120, kc[0], kc[1], kc[2])
      if e.b < MAXP then rumble(e.b, C07, C04, 200) end
    elseif kind == EV_PICK then
      if e.b == IT_KEY or e.b == IT_POTION then
        local key = e.b == IT_KEY
        burst(FX.spiral, x, C01, z, 0, 1, 0); flash(x, C15, z, 30, key and 1 or C04, key and C085c or C06c, key and C03 or 1)
      elseif e.b >= IT_ROAST and e.b <= IT_PLATE then burst(FX.sparkle, x, C06c, z, 0, 1, 0) end
    elseif kind == EV_TREASURE or kind == EV_CHEST then
      burst(FX.coins, x, C06c, z, 0, 1, 0); flash(x, C15, z, 25, 1, C085c, C04)
    elseif kind == EV_CHARM or kind == EV_ELIXIR then
      burst(FX.spiral, x, C01, z, 0, 1, 0); burst(FX.sparkle, x, 1.0, z, 0, 1, 0); flash(x, C18, z, 70, C08, C09r, 1)
      if e.a < MAXP then rumble(e.a, C02, C05, 120) end
    elseif kind == EV_DOOR then
      burst(FX.dust, x, C04, z, 0, 1, 0); burst(FX.sparkle, x, C12, z, 0, 1, 0); flash(x, 2, z, 50, 1, C08, C04)
    elseif kind == EV_WALL_BREAK then
      burn_at(x, z, C26, RM.nbu + 1); blast(x, z, C16, false); burst(FX.dust, x, C05, z, 0, 1, 0)
    elseif kind == EV_TRAP then ring(x, z, 6.0); flash(x, 2, z, 50, 1, C05, C03)
    elseif kind == EV_AMBUSH then ring(x, z, 9.0); flash(x, C25, z, 120, 1, C03, C02); rumble_near(s, x, z, 12, C06c, 250)
    elseif kind == EV_TELEPORT then
      burst(FX.spiral, x, C01, z, 0, 1, 0); burst(FX.spiral, e.z, C01, e.w, 0, 1, 0); flash(e.z, 2, e.w, 50, C04, C08, 1)
    elseif kind == EV_EXIT then burst(FX.spiral, x, C01, z, 0, 1, 0); flash(x, 2, z, 90, 1, C085c, C05)
    elseif kind == EV_FOOD_BREAK then burst(FX.gore, x, C04, z, 0, 1, 0); stain_at(x, z, C09r, 1.0, C06c, C03, C045, RM.nst + 31)
    elseif kind == EV_POTION_BREAK then ring(x, z, 5); burst(FX.wisp, x, C06c, z, 0, 1, 0); flash(x, C15, z, 60, C04, C06c, 1)
    elseif kind == EV_LOB_LAND then blast(x, z, C12, false); burn_at(x, z, C18, RM.nbu + 2)
    elseif kind == EV_CLOUD then burst(FX.gore, x, C05, z, 0, 1, 0)
    elseif kind == EV_DRAIN then
      burst(FX.wisp, e.z, 1.0, e.w, F(x - e.z), C05, F(z - e.w))
      if e.a < MAXP then rumble(e.a, C03, C03, 250) end
    elseif kind == EV_SHATTER then burst(FX.frost, x, C09r, z, 0, 1, 0)
    elseif kind == EV_ARC then burst(FX.arc, F(F(x + e.z) * C05), 1.0, F(F(z + e.w) * C05), F(e.z - x), 0, F(e.w - z))
    elseif kind == EV_BOUNCE then burst(FX.hit, x, 1.0, z, 0, 1, 0)
    elseif kind == EV_STUN then
      burst(FX.sparkle, x, C16, z, 0, 1, 0)
      if e.a < MAXP then rumble(e.a, C02, C04, 120) end
    elseif kind == EV_SWIPE then
      if e.b ~= 0 and lvl >= 1 then burst(FX.slash, F(x + F(e.z * C06c)), C09r, F(z + F(e.w * C06c)), e.z, -C01, e.w) end
    elseif kind == EV_ESHOT then
      if e.a == EK_IMP then flash(x, C12, z, 12, 1, C045, C015) end
    end -- EV_FIREBOMB and the rest: nothing
  end
  s.ev_n = 0
end

-- the air over the screen, in the tileset's colour: crypt dust, sewer spores, foundry embers, grotto glow-spores,
-- cathedral motes in the light, abyss ash
local MC = { [0] = f3(1.0, 0.95, 0.8), f3(0.6, 1.0, 0.8), f3(1.0, 0.5, 0.15), f3(0.4, 1.0, 0.9), f3(1.0, 0.85, 0.55), f3(0.85, 0.4, 1.0) }
local last_amount = -1 -- C's static int in fx_tick
local no_remains = -1 -- C's static: CRAWLER_NO_REMAINS (development): none drawn, for the A/B
local C02b, C045b, C42, C6, C088 = F(0.2), F(0.45), 42.0, 6.0, F(0.88)

-- every frame: the shots' trails and their moving lights, the flashes dying away, the pads
function M.tick(s, time)
  local FX = M.FX
  if not FX.ready then return end
  local RM = M.RM
  FX.tick = (FX.tick + 1) & 0xffffffff
  RM.tick = RM.tick + 1
  if s.floor ~= RM.floor or s.floor_ticks < RM.floor_ticks then RM.nst, RM.nbu, RM.floor = 0, 0, s.floor end -- a new floor or a retry
  RM.floor_ticks = s.floor_ticks
  M.remains_drawn = 0
  if no_remains < 0 then no_remains = cw.test_env("CRAWLER_NO_REMAINS") ~= nil and 1 or 0 end
  if no_remains ~= 0 then RM.nst, RM.nbu = 0, 0 end
  remains_draw(RM.st, RM.nst, REMAINS, RM.stain)
  remains_draw(RM.bu, RM.nbu, REMAINS4, RM.burn)
  local nl, lvl = 0, M.level
  do
    local th = s.m.theme
    if th < 0 then th = 0 elseif th > MZ_THEMES - 1 then th = MZ_THEMES - 1 end
    if th ~= FX.motes_theme then
      FX.motes_theme = th
      local c = MC[th]
      node_set_color(FX.motes, "color", c[0], c[1], c[2], 1)
    end
    set_pos(FX.motes, s.cam_x, C14, s.cam_y)
    local amount = lvl >= 2 and 220 or lvl >= 1 and 140 or 80
    if amount ~= last_amount then last_amount = amount; node_set(FX.motes, "amount", amount) end
  end
  -- the ribbons: one follows each axe and hammer in flight (a slot reused by a new throw is seen by its age starting
  -- again); a ribbon whose throw is over stops emitting and is hidden once its tail has drawn in (20 frames)
  for i = 0, RIBBONS - 1 do
    local j = FX.ribbon_b[i]
    if FX.ribbon_fade[i] > 0 then
      FX.ribbon_fade[i] = FX.ribbon_fade[i] - 1
      if FX.ribbon_fade[i] == 0 then node_set(FX.ribbon[i], "visible", false) end
    elseif j >= 0 then
      local b = s.b[j]
      if not b.alive or (b.kind ~= SK_AXE and b.kind ~= SK_HAMMER) or b.age < FX.ribbon_age[i] then
        node_set(FX.ribbon[i], "emitting", false)
        FX.ribbon_b[i], FX.ribbon_fade[i] = -1, 20
      else
        FX.ribbon_age[i] = b.age
        set_pos(FX.ribbon[i], b.x, 1.0, b.y)
      end
    end
  end
  if M.ribbons ~= false then
    for j = 0, MAXB - 1 do
      local b = s.b[j]
      if b.alive and (b.kind == SK_AXE or b.kind == SK_HAMMER) then
        local has = false
        for i = 0, RIBBONS - 1 do if FX.ribbon_b[i] == j then has = true end end
        if not has then
          for i = 0, RIBBONS - 1 do
            if not (FX.ribbon_b[i] >= 0 or FX.ribbon_fade[i] > 0) then
              FX.ribbon_b[i], FX.ribbon_age[i] = j, b.age
              set_pos(FX.ribbon[i], b.x, 1.0, b.y)
              cw.node3d_snapshot(FX.ribbon[i])
              node_set(FX.ribbon[i], "visible", true)
              node_set(FX.ribbon[i], "emitting", true)
              FX.ribbons_made = FX.ribbons_made + 1
              M.ribbons_made = FX.ribbons_made
              break
            end
          end
        end
      end
    end
  end
  local tick = FX.tick
  for j = 0, MAXB - 1 do
    local b = s.b[j]
    if b.alive then
      local vx, vy = b.vx, b.vy
      local vl = F(F(sqrt(F(F(vx * vx) + F(vy * vy)))) + C1e4)
      local dx, dz = F(vx / vl), F(vy / vl)
      local bk = b.kind
      if bk == SK_FIRE then -- the showpiece: flames, embers, haze and a light that rides it
        burst(FX.trail, F(b.x - F(dx * C02b)), 1.0, F(b.y - F(dz * C02b)), F(-dx * C06c), C02b, F(-dz * C06c))
        if lvl >= 1 or (tick & 1) ~= 0 then burst(FX.trail_embers, b.x, 1.0, b.y, -dx, C03, -dz) end
        if lvl >= 1 and tick % 3 == 0 then burst(FX.trail_haze, F(b.x - F(dx * C05)), 1.0, F(b.y - F(dz * C05)), 0, 1, 0) end
        if nl < SHOT_LIGHTS then
          local l = FX.shot_light[nl]
          set_pos(l, b.x, C12, b.y)
          node_set_color(l, "color", 1, C055, C022, 1)
          -- a slow waver (under 2 Hz), never a flicker
          cw.node_set_float(l, "energy", F(C42 + F(C6 * cw_sin(F(F(F(tick) * C02b) + F(j))))))
          nl = nl + 1
        end
      elseif bk == SK_IMPFIRE then
        if (tick & 1) ~= 0 then burst(FX.trail, b.x, 1.0, b.y, F(-dx * C04), C02b, F(-dz * C04)) end
        if nl < SHOT_LIGHTS and lvl >= 1 then
          local l = FX.shot_light[nl]
          set_pos(l, b.x, C12, b.y)
          node_set_color(l, "color", 1, C04, C01, 1)
          cw.node_set_float(l, "energy", 20.0)
          nl = nl + 1
        end
      elseif bk == SK_HEX then
        if (tick & 1) ~= 0 then burst(FX.arc, b.x, 1.0, b.y, dx, 0, dz) end
      elseif bk == SK_ARROW then -- a streak along the flight, a glint on the head
        burst(FX.streak, F(b.x - F(dx * C04)), 1.0, F(b.y - F(dz * C04)), -dx, 0, -dz)
        burst(FX.glint, F(b.x + F(dx * C045b)), 1.0, F(b.y + F(dz * C045b)), 0, 0, 0)
      elseif bk == SK_AXE or bk == SK_HAMMER then
        if (tick & 1) ~= 0 or lvl >= 2 then burst(FX.axe_trail, b.x, 1.0, b.y, 0, 0, 0) end
      elseif bk == SK_FIREBOMB then
        burst(FX.trail, b.x, C16, b.y, 0, C03, 0)
      end
    end
  end
  for i = nl, SHOT_LIGHTS - 1 do cw.node_set_float(FX.shot_light[i], "energy", 0) end
  for i = 0, LIGHTS - 1 do
    if FX.light_e[i] > C001 then
      FX.light_age[i] = FX.light_age[i] + 1
      if FX.light_up[i] < 1 then
        local u = F(FX.light_up[i] + C025)
        FX.light_up[i] = u < 1 and u or 1.0
      elseif FX.light_age[i] > 4 then FX.light_e[i] = F(FX.light_e[i] * C088) end
      if FX.light_e[i] <= C05 then FX.light_e[i] = 0.0 end
      local u = FX.light_up[i]
      cw.node_set_float(FX.light[i], "energy", F(F(F(FX.light_e[i] * u) * u) * F(3 - F(2 * u))))
    end
  end
  rumble_send()
end

return M
