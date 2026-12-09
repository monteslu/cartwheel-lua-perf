-- Pirates in Lua: the particle effects (../pirates-c/src/effects.h). A bounded visual pool on the engine's GPU
-- particles: every system is one node, a burst takes a slot of it, and each node property has the C game's value
-- (a burst's place and heading in its 32-bit floats, F() after each operation).
local cw = cw
local geo = require "geo" -- (not sim: the simulation requires this module)
local sqrt, F = math.sqrt, math.fround

local M = { IMPACT_WATER = 0, IMPACT_WOOD = 1, IMPACT_LAND = 2 }
local IMPACT_WOOD = 1

-- the systems' nodes (kept across a reload)
local P = persist.pirates_fx
if not P then
  P = { impact = {}, cannon_smoke = nil, cannon_flash = nil, damage_smoke = nil }
  persist.pirates_fx = P
end
-- the nodes by the C game's names, for the checks that count live particles
local function publish()
  M.impact_particles, M.cannon_smoke, M.cannon_flash, M.damage_smoke_particles = P.impact, P.cannon_smoke, P.cannon_flash, P.damage_smoke
end
publish()

local function set(n, prop, v)
  if not cw.node_set(n, prop, v) then cw.warn("pirates: particles have no property " .. prop) end
end
local function set3(n, prop, x, y, z)
  if not cw.node_set_vec3(n, prop, x, y, z) then cw.warn("pirates: particles have no property " .. prop) end
end

-- The smoke flipbook (8 x 8 frames of a puff lit from above, growing as it rises): every puff starts within about 18
-- degrees of upright on screen, so the light on it stays on top and its billow rises; a full random turn (the engine
-- default) lit puffs from the side and below and laid the growing plume over sideways.
local function smoke_flipbook(n)
  set(n, "texture", "textures/cannon-smoke.png")
  set(n, "hframes", 8); set(n, "vframes", 8)
  set(n, "angle", 0.0)
  set(n, "angle_random", .1)
end

local IMPACT_NAMES = { [0] = "SeaImpact", "HullSplinters", "ShoreDust" }
local IMPACT_COLORS = {
  [0] = "0 0.85 0.96 1 0.95, 0.4 0.7 0.88 0.95 0.85, 1 0.6 0.8 0.9 0",
  "0 0.85 0.62 0.32 1, 0.6 0.55 0.34 0.13 1, 1 0.3 0.17 0.06 0",
  "0 0.55 0.43 0.28 0.65, 0.3 0.6 0.51 0.38 0.5, 1 0.6 0.54 0.43 0",
}
local function impact_init(root)
  for i = 0, 2 do
    local n = cw.node_new("GPUParticles3D", IMPACT_NAMES[i]); P.impact[i] = n
    -- Sixteen simultaneous impacts share a single simulation and draw.
    set(n, "bursts", 16)
    set(n, "amount", 16 * (i == 0 and 24 or i == 1 and 12 or 8))
    set(n, "lifetime", i == 0 and 1.1 or i == 1 and .65 or 1.0)
    set(n, "explosiveness", 1.0)
    set(n, "emitting", false)
    set(n, "spread", i == 0 and 16.0 or 65.0)
    set(n, "speed_min", i == 0 and 5.0 or i == 1 and 2.0 or .6)
    set(n, "speed_max", i == 0 and 9.0 or i == 1 and 4.5 or 1.8)
    set3(n, "gravity", 0, i == 2 and .3 or -10, 0)
    set(n, "size", i == 0 and .14 or i == 1 and .22 or .7)
    set(n, "size_random", .5)
    set(n, "draw_mode", i == 2 and "BILLBOARD" or "STRETCHED")
    set(n, "stretch", i == 0 and .065 or .035)
    set(n, "blend", "ALPHA")
    set(n, "color_ramp", IMPACT_COLORS[i])
    set(n, "size_curve", i == 2 and "0 0.5, 0.4 1.2, 1 2" or "0 1, 0.7 0.8, 1 0.25")
    if i == 2 then smoke_flipbook(n) end
    cw.node_add_child(root, n)
  end
end

function M.impact(kind, x, y, z, dx, dz)
  if kind == IMPACT_WOOD then
    local length = F(F(sqrt(F(F(dx * dx) + F(dz * dz)))) + F(.001))
    cw.particles_burst(P.impact[kind], x, y, z, F(-dx / length), .8, F(-dz / length))
  else
    cw.particles_burst(P.impact[kind], x, y, z, 0, 1, 0)
  end
end

function M.init(root)
  impact_init(root)
  local wind = geo.wind_to()
  do
    local n = cw.node_new("GPUParticles3D", "DamageSmoke"); P.damage_smoke = n
    set(n, "bursts", 48)
    set(n, "amount", 48 * 5)
    set(n, "lifetime", 2.4)
    set(n, "explosiveness", 1.0)
    set(n, "one_shot", true)
    set(n, "emitting", false)
    set(n, "spread", 14.0)
    set(n, "speed_min", .9)
    set(n, "speed_max", 1.6)
    set3(n, "gravity", F(F(.4) * cw.sin(wind)), .3, F(F(.4) * cw.cos(wind))) -- drifts downwind
    set(n, "size", 1.1)
    set(n, "size_random", .4)
    set(n, "color_ramp", "0 0.16 0.13 0.11 0, 0.12 0.18 0.16 0.14 0.75, 1 0.36 0.35 0.34 0")
    set(n, "size_curve", "0 0.5, 0.3 1.1, 1 2.4")
    set(n, "draw_mode", "BILLBOARD")
    set(n, "blend", "ALPHA")
    smoke_flipbook(n)
    cw.node_add_child(root, n)
  end
  do
    -- Keep overlapping broadsides from all captains in two shared draws.
    -- 32 muzzle positions retain more smoke than the old 12-emitter pool.
    local n = cw.node_new("GPUParticles3D", "CannonSmoke"); P.cannon_smoke = n
    set(n, "bursts", 32)
    set(n, "amount", 32 * 14)
    set(n, "lifetime", 1.6)
    set(n, "explosiveness", 1.0)
    set(n, "one_shot", true)
    set(n, "emitting", false)
    set(n, "spread", 24.0)
    set(n, "speed_min", 1.8)
    set(n, "speed_max", 3.8)
    set3(n, "gravity", F(F(.35) * cw.sin(wind)), .4, F(F(.35) * cw.cos(wind))) -- drifts downwind
    set(n, "size", 1.3)
    set(n, "size_random", .4)
    set(n, "color_ramp", "0 0.85 0.78 0.63 0.9, 0.2 0.72 0.70 0.65 0.8, 1 0.50 0.52 0.54 0")
    set(n, "size_curve", "0 0.55, 0.2 1.1, 1 1.8")
    set(n, "draw_mode", "BILLBOARD")
    set(n, "blend", "ALPHA")
    smoke_flipbook(n)
    cw.node_add_child(root, n)
    local flash = cw.node_new("GPUParticles3D", "CannonFlash"); P.cannon_flash = flash
    set(flash, "bursts", 32)
    set(flash, "amount", 32)
    set(flash, "lifetime", .13)
    set(flash, "explosiveness", 1.0)
    set(flash, "one_shot", true)
    set(flash, "emitting", false)
    set(flash, "speed_min", 0.0)
    set(flash, "speed_max", 0.0)
    set3(flash, "gravity", 0, 0, 0)
    set(flash, "size", 1.0)
    set(flash, "energy", 3.0)
    set(flash, "color_ramp", "0 1 0.8 0.3 1, 0.3 1 0.5 0.1 0.8, 1 0.6 0.1 0.01 0")
    set(flash, "size_curve", "0 1, 1 0.1")
    set(flash, "draw_mode", "BILLBOARD")
    set(flash, "blend", "ADD")
    cw.node_add_child(root, flash)
  end
  publish()
end

-- Recreate only at match boundaries, never on a hit. This clears old GPU burst slots as well as smoke when changing
-- maps or restarting a round.
function M.reset(root)
  for i = 0, 2 do cw.node_free(P.impact[i]) end
  cw.node_free(P.cannon_smoke); cw.node_free(P.cannon_flash); cw.node_free(P.damage_smoke)
  M.init(root)
end

local C035, C06, C08, C09 = F(.35), F(.6), F(.8), F(.9)
function M.cannon(x, y, z, dx, dz)
  cw.particles_burst(P.cannon_smoke, F(x + F(dx * C035)), F(y + C06), F(z + F(dz * C035)), dx, .4, dz)
  cw.particles_burst(P.cannon_flash, F(x + F(dx * C09)), F(y + C08), F(z + F(dz * C09)), 0, 1, 0)
end

function M.damage_smoke(x, y, z)
  cw.particles_burst(P.damage_smoke, x, y, z, 0, 1, 0)
end

-- Thin lines of wind over the sea, running downwind across the whole map: the wind's direction read at a glance
-- (Low and up; on Very Low the flags and sails show it). One system, one draw; 28 streaks alive at most.
function M.wind_streaks_new(parent)
  local n = cw.node_new("GPUParticles3D", "WindStreaks")
  local wx, wz = cw.sin(geo.wind_to()), cw.cos(geo.wind_to())
  set(n, "amount", 28)
  set(n, "lifetime", 3.2)
  set(n, "lifetime_random", .3)
  set(n, "emission_shape", "BOX")
  set3(n, "emission_extents", 44, 0, 23)
  set3(n, "direction", wx, 0, wz)
  set(n, "spread", 3.0)
  set(n, "speed_min", 5.5)
  set(n, "speed_max", 7.5)
  set3(n, "gravity", 0, 0, 0)
  set(n, "size", .09)
  set(n, "size_random", .3)
  set(n, "draw_mode", "STRETCHED")
  set(n, "stretch", .42)
  set(n, "blend", "ALPHA")
  set(n, "color_ramp", "0 0.95 0.97 1 0, 0.3 0.95 0.97 1 0.34, 0.7 0.95 0.97 1 0.34, 1 0.95 0.97 1 0")
  set(n, "preprocess", 3.5)
  set(n, "emitting", true)
  cw.node_add_child(parent, n); cw.node3d_set_position(n, 0, 1.4, 0)
  return n
end

-- A small continuous ash plume gives the volcanic map a visible source.
function M.volcano_plume(parent)
  local n = cw.node_new("GPUParticles3D", "VolcanicAsh")
  set(n, "amount", 48)
  set(n, "lifetime", 4.0)
  set3(n, "direction", .15, 1, .05)
  set(n, "spread", 12.0)
  set(n, "speed_min", .6)
  set(n, "speed_max", 1.4)
  set3(n, "gravity", .18, .12, .05)
  set(n, "size", 1.5)
  set(n, "size_random", .35)
  set(n, "color_ramp", "0 0.24 0.20 0.16 0, 0.15 0.29 0.27 0.24 0.6, 1 0.42 0.42 0.40 0")
  set(n, "size_curve", "0 0.4, 0.4 1.1, 1 2.2")
  set(n, "draw_mode", "BILLBOARD")
  set(n, "blend", "ALPHA")
  smoke_flipbook(n)
  set(n, "emitting", true)
  cw.node_add_child(parent, n); cw.node3d_set_position(n, 25, 5.3, -10)
  return n
end

return M
