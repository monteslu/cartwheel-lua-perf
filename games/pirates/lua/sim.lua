-- Pirates in Lua: the fixed-tick simulation (../pirates-c/src/main.c: position_good, place_ship to fixed_update).
-- Sailing, the wind, cannons, cargo, the volcano, the AI captains and the match's rules; geo.lua has the map under
-- them, and everything of geo is here too, so a caller needs this one module.
--
-- The C game's tick for tick: every float is rounded as C holds it (f() after each float operation, the constants
-- rounded once below), integers stay integers, and what the tick asks of the water, the particles and the sounds
-- is asked in C's order. debug_update's hash is C's number. A tick makes no garbage: no table, closure or string
-- (a cargo notice's text is made when a captain banks, as C formats it then).
local cw = cw
local st = require "state"
local geo = require "geo"
local fx = require "fx"
local snd = require "sound"
local G, E = st.G, st.eruption
local AUTO = pcall(require, "auto") -- pirates_auto packs auto.lua: every captain is sailed by the game

local f, sqrt = math.fround, math.sqrt
local cw_sin, cw_cos, cw_atan2, cw_wrap_angle = cw.sin, cw.cos, cw.atan2, cw.wrap_angle
local node_set = cw.node_set
local water_splash, water_wake, water_height_at, water_time = cw.water_splash, cw.water_wake, cw.water_height_at, cw.water_time
local action_pressed, action_just_pressed, action_strength, input_axis = cw.action_pressed, cw.action_just_pressed, cw.action_strength, cw.input_axis
local poke, hash32_at = cw.poke, cw.hash32_at

local coast_distance, hull_clear, harbor_distance2, harbor_point = geo.coast_distance, geo.hull_clear, geo.harbor_distance2, geo.harbor_point
local coast_more = geo.coast_more
local nav_nearest, nav_waypoint, nav_region = geo.nav_nearest, geo.nav_waypoint, geo.nav_region
local wind_factor, map_height, dist2, clampf = geo.wind_factor, geo.map_height, geo.dist2, geo.clampf
local PORT_X, PORT_Z = geo.PORT_X, geo.PORT_Z

local CAPTAINS, SHIPS, GOOD_SPAWNS, GOODS, SHOTS = st.CAPTAINS, st.SHIPS, st.GOOD_SPAWNS, st.GOODS, st.SHOTS
local TITLE, PLAYING, RESULT = st.TITLE, st.PLAYING, st.RESULT
local VOYAGE, TEAMS = st.VOYAGE, st.TEAMS
local TIMBER, IRON, COIN = st.TIMBER, st.IRON, st.COIN
local CAPTAIN, MERCHANT, PATROL = st.CAPTAIN, st.MERCHANT, st.PATROL
local ROCKFALLS, ERUPTION_PERIOD, ERUPTION_WARNING = st.ROCKFALLS, st.ERUPTION_PERIOD, st.ERUPTION_WARNING
local IDLE_HELM, SHOT_LIFE = st.IDLE_HELM, st.SHOT_LIFE
local NAV_W, NAV_X_ORIGIN = st.NAV_W, st.NAV_X_ORIGIN
local PI, DT = st.PI, st.DT
local ships, goods, shots = G.ships, G.goods, G.shots

-- float constants, each the float C's literal is
local F_0_2, F_0_0001 = f(0.2), f(0.0001)
local F_1_4, F_1_2, F_1_6, F_1_5, F_0_35, F_0_8 = f(1.4), f(1.2), f(1.6), f(1.5), f(0.35), f(0.8)
local F_3_2_SQ, F_2_4_SQ, F_2_3_SQ = f(f(3.2) * f(3.2)), f(f(2.4) * f(2.4)), f(f(2.3) * f(2.3))
local F_1E9, F_M1E9 = f(1e9), f(-1e9)
local F_0_1, F_M0_1, F_2_2, F_1_1, F_0_45, F_M0_35 = f(0.1), f(-0.1), f(2.2), f(1.1), f(0.45), f(-0.35)
local F_0_021, F_0_002, F_0_65 = f(0.021), f(0.002), f(0.65)
local F_4_1, F_5_6, F_0_08, F_0_045, F_0_02, F_0_4, F_0_7, F_2_6 = f(4.1), f(5.6), f(0.08), f(0.045), f(0.02), f(0.4), f(0.7), f(2.6)
local F_0_15, F_0_3 = f(0.15), f(0.3)
-- the arc a ball is drawn on: gravity, the gun deck's height, the flight's time and the speed upward it starts with
local ARC_G, ARC_DECK = f(9.8), f(0.9)
local ARC_T = f(SHOT_LIFE / f(60.0))
local ARC_HALF_G = f(f(0.5) * ARC_G)
local ARC_VY = f(f(f(f(ARC_HALF_G * ARC_T) * ARC_T) - ARC_DECK) / ARC_T)

local M = {}
for k, v in pairs(geo) do M[k] = v end

-- (int) of a float: toward zero
local function trunc(x)
  if x >= 0 then return x // 1 | 0 end
  return -((-x) // 1 | 0)
end

local function held_total(s) local h = s.held return h[0] + h[1] + h[2] end
M.held_total = held_total

-- where the cargo floats: the open water nearest each of eighteen places, three kinds in turn
local GOOD_PLACE = { [0] =
  -14.0, 1.0, 13.0, -5.0, 5.0, 13.0, -11.0, -16.0, 32.0, 1.0, -33.0, -2.0,
  7.0, -15.0, -3.0, 18.0, 18.0, -17.0, -18.0, 17.0, 26.0, 3.0, -28.0, -4.0,
  3.0, -13.0, -8.0, 11.0, 15.0, 18.0, -15.0, -7.0, 30.0, -7.0, -30.0, 7.0,
}
local function position_good(i)
  local g = goods[i]
  local p = 2 * (i % GOOD_SPAWNS)
  local cell = nav_nearest(GOOD_PLACE[p], GOOD_PLACE[p + 1])
  g.nav_cell = cell
  g.x = cell % NAV_W - NAV_X_ORIGIN + 0.0; g.z = cell // NAV_W - 22 + 0.0; g.kind = i % 3; g.active = i < GOOD_SPAWNS
  g.home_x = g.x; g.home_z = g.z; g.timer = -1
end
M.position_good = position_good

local function place_ship(i)
  local s = ships[i]
  local px, pz = PORT_X[G.active_map], PORT_Z[G.active_map]
  s.x = i < 4 and px[i] or i == 4 and 0.0 or 10.0
  s.z = i < 4 and pz[i] or i == 4 and -18.0 or 17.0
  if i < CAPTAINS then
    local gx = f(coast_distance(f(s.x + F_0_2), s.z) - coast_distance(f(s.x - F_0_2), s.z))
    local gz = f(coast_distance(s.x, f(s.z + F_0_2)) - coast_distance(s.x, f(s.z - F_0_2)))
    local length = f(f(sqrt(f(f(gx * gx) + f(gz * gz)))) + F_0_0001)
    local cell = nav_nearest(f(s.x - f(f(gx / length) * 5)), f(s.z - f(f(gz / length) * 5)))
    s.x = cell % NAV_W - NAV_X_ORIGIN + 0.0; s.z = cell // NAV_W - 22 + 0.0
  end
  if i >= CAPTAINS then
    local cell = nav_nearest(s.x, s.z)
    s.x = cell % NAV_W - NAV_X_ORIGIN + 0.0; s.z = cell // NAV_W - 22 + 0.0
  end
  if i < CAPTAINS then s.yaw = cw_atan2(f(s.x - px[i]), f(s.z - pz[i]))
  elseif i == 4 then s.yaw = 0.0
  else s.yaw = PI end
  s.prev_x = s.x; s.prev_z = s.z; s.prev_yaw = s.yaw
  s.nav_x = s.x; s.nav_z = s.z; s.ai_tick = 0
  s.speed = 0.0
  if i == 5 and G.mode == VOYAGE then s.hp = 75 + 25 * G.humans + 0.0 else s.hp = 100 + 18 * s.hull + 0.0 end
  s.respawn = 0; s.cooldown = 0
  s.protection = 0
  local h = s.held
  h[0] = 0; h[1] = 0; h[2] = 0
end
M.place_ship = place_ship

-- a captain whose controller is left alone this long (IDLE_HELM) sails on autopilot (the AI captain's helm) until
-- any of its controls is used again, while another person is sailing: a pad that joined and was put down banks cargo
-- for the fleet and fights for its team instead of holding them back from its pier (a voyage nobody plays does not
-- play itself)
local function reset_match(mode, joined_mask)
  G.paused = 0; cw.tree_set_paused(cw.scene_app_tree(), false)
  fx.reset(G.world)
  local humans = 0
  for i = 0, CAPTAINS - 1 do if joined_mask & (1 << i) ~= 0 then humans = humans + 1 end end
  G.mode = mode; G.humans = humans; G.state = PLAYING; G.tick = 0; G.alert = 0
  for i = 0, CAPTAINS - 1 do G.cargo_notice_ticks[i] = 0 end
  for i = 0, SHIPS - 1 do G.hit_ticks[i] = 0; G.list_side[i] = 0.0; G.smoke_tick[i] = 0 end
  G.label_overlaps_max = 0
  G.shot_peak = 0.0; G.shot_aim_error = 0.0
  G.time_left = mode == VOYAGE and 60 * 12 * 60 or 60 * 6 * 60
  G.quota = 10 + (humans > 0 and humans - 1 or 0) * 7
  G.voyage_stage = 0; G.patrol_defeats = 0; G.final_quota = 0
  G.objective_notice_ticks = mode == VOYAGE and 240 or 0
  E.warning = 0; E.count = 0; E.impacts = 0
  for i = 0, ROCKFALLS - 1 do node_set(E.rocks[i], "visible", false) end
  G.winner = -1; G.shots_fired = 0; G.goods_taken = 0; G.autopilot = 0
  for i = 0, SHIPS - 1 do
    local s = ships[i]
    local joined = i < CAPTAINS and joined_mask & (1 << i) ~= 0
    s.role = i < 4 and CAPTAIN or i == 4 and MERCHANT or PATROL
    s.active = i >= 4 or mode ~= VOYAGE or joined
    s.human = joined and not AUTO
    s.team = mode == TEAMS and i & 1 or i
    s.bank = 0; s.hull = 0; s.sails = 0; s.guns = 0; s.damage_done = 0; s.sinks = 0; s.idle = 0; s.engaged = false
    local stored = s.stored
    stored[0] = 0; stored[1] = 0; stored[2] = 0
    place_ship(i)
    node_set(s.root, "visible", s.active)
    node_set(s.hull_upgrade, "visible", false)
    node_set(s.sail_b, "visible", false)
    node_set(s.gun_left, "visible", false)
    node_set(s.gun_right, "visible", false)
  end
  for i = 0, GOODS - 1 do
    local g = goods[i]
    g.active = i < GOOD_SPAWNS; g.timer = -1
    g.x = g.home_x; g.z = g.home_z; g.kind = i % 3
    node_set(g.node, "visible", g.active)
  end
  for i = 0, SHOTS - 1 do
    shots[i].active = false
    node_set(shots[i].node, "visible", false)
  end
end
M.reset_match = reset_match

local drop = { [0] = 0, 0, 0 }
local function damage_ship(target, owner, amount)
  local s = ships[target]
  if not s.active or s.respawn ~= 0 or s.protection ~= 0 then return end
  -- Combine the three balls of a broadside into one readable hit notice.
  -- Presentation only: timers follow fixed simulation time, including pause.
  if G.hit_ticks[target] < 45 then
    G.hit_amount[target] = 0; G.hit_previous_hp[target] = s.hp
  end
  G.hit_amount[target] = G.hit_amount[target] + trunc(s.hp < amount and s.hp or amount + 0.0)
  G.hit_ticks[target] = 75
  if owner >= 0 then -- the ship lists toward the side the shot came from (render only)
    local o = ships[owner]
    local ex, ez = f(o.x - s.x), f(o.z - s.z)
    G.list_side[target] = f(f(ex * cw_cos(s.yaw)) - f(ez * cw_sin(s.yaw))) >= 0 and 1.0 or -1.0
  elseif G.list_side[target] == 0 then
    G.list_side[target] = target & 1 ~= 0 and 1.0 or -1.0
  end
  local hp = f(s.hp - amount)
  if not (hp > 0) then hp = 0.0 end
  s.hp = hp
  snd.play(snd.S_HIT, s.x)
  if owner >= 0 and owner < CAPTAINS then ships[owner].damage_done = ships[owner].damage_done + amount end
  water_splash(G.water, s.x, s.z, 1.8, 0.24, 0.6)
  if hp > 0 then return end
  if owner >= 0 and owner < CAPTAINS then
    ships[owner].sinks = ships[owner].sinks + 1
    if target == 5 then G.patrol_defeats = G.patrol_defeats + 1 end
  end
  -- Salvage preserves the manifest; banked resources and upgrades survive.
  local held = s.held
  drop[0], drop[1], drop[2] = held[0], held[1], held[2]
  held[0] = 0; held[1] = 0; held[2] = 0
  if target == 4 then drop[COIN] = drop[COIN] + 1 end
  if target == 5 then drop[IRON] = drop[IRON] + 1 end
  local sequence = 0
  for kind = 0, 2 do
    for _ = 1, drop[kind] do
      local slot = -1
      for i = GOOD_SPAWNS, GOODS - 1 do if not goods[i].active then slot = i; break end end
      if slot < 0 then break end
      local g = goods[slot]
      local x, z = f(s.x + f((sequence % 3 - 1) * F_1_4)), f(s.z + f((sequence // 3) * F_1_2))
      local cell = nav_nearest(x, z)
      g.nav_cell = cell
      g.x = cell % NAV_W - NAV_X_ORIGIN + 0.0; g.z = cell // NAV_W - 22 + 0.0
      g.kind = kind; g.active = true; g.timer = 60 * 30; sequence = sequence + 1
      node_set(g.node, "visible", true)
    end
  end
  s.respawn = target < CAPTAINS and 120 or 240
  -- Gameplay removes the ship immediately; its existing model can still
  -- settle below the surface during the recovery countdown.
end
M.damage_ship = damage_ship

-- Fixed-tick, bounded hazard. Warn first; never target harbor approaches.
local ERUPTION_TARGET = { [0] = 15.0, -14.0, 15.0, -4.0, 38.0, -5.0, 35.0, 3.0, 14.0, 8.0, 24.0, 17.0 }
local function start_eruption()
  for i = 0, ROCKFALLS - 1 do
    local k = (E.count * 3 + i) % 6
    local cell = nav_nearest(ERUPTION_TARGET[2 * k], ERUPTION_TARGET[2 * k + 1])
    E.x[i] = cell % NAV_W - NAV_X_ORIGIN + 0.0; E.z[i] = cell // NAV_W - 22 + 0.0
  end
  E.count = E.count + 1; E.warning = ERUPTION_WARNING
  fx.cannon(25.0, 7.0, -10.0, 0.0, 0.0)
  snd.play(snd.S_CANNON, 25.0)
end
M.start_eruption = start_eruption
local function step_eruption()
  if G.active_map ~= 0 then return end
  if E.warning == 0 then
    if G.tick >= 1080 and (G.tick - 1080) % ERUPTION_PERIOD == 0 then start_eruption() end
    return
  end
  E.warning = E.warning - 1
  if E.warning ~= 0 then return end
  for k = 0, ROCKFALLS - 1 do
    local x, z = E.x[k], E.z[k]
    water_splash(G.water, x, z, 3.2, 0.65, 1.2)
    snd.play(snd.S_HIT, x)
    for i = 0, SHIPS - 1 do
      if dist2(ships[i].x, ships[i].z, x, z) < F_3_2_SQ then damage_ship(i, -1, 28) end
    end
    node_set(E.rocks[k], "visible", false)
    E.impacts = E.impacts + 1
  end
end
M.step_eruption = step_eruption

local function can_hit(owner, target)
  if owner == target then return false end
  if owner < CAPTAINS and target < CAPTAINS then
    if G.mode == VOYAGE then return false end
    if G.mode == TEAMS and ships[owner].team == ships[target].team then return false end
  end
  if owner == 5 and target == 4 then return false end
  if owner >= CAPTAINS and target < CAPTAINS then
    -- The voyage's first fight is one the captain starts: the patrol and the merchant leave a captain alone until it
    -- has banked once or fired first (sw voyage_hunt 1: the old rule, for the gate's control).
    local calm = G.mode == VOYAGE and G.voyage_hunt == 0
    if calm and not ships[target].engaged then return false end
    -- Home anchorages give captains room to bank, repair and learn controls: 15 m in the voyage, 7 m in a race.
    if harbor_distance2(target, ships[target].x, ships[target].z) < (calm and 225.0 or 49.0) then return false end
  end
  return true
end
M.can_hit = can_hit

-- A ball flies SHOT_LIFE ticks and lands in the sea at the end of them unless it hits a hull or the shore first. Its
-- height is drawn as a parabola under gravity over that flight, from the gun deck (0.9 m) to the water, so a broadside
-- reads as arcs whose splashes show the range. Render only: the simulation tracks the ball over the water as before.
function M.shot_arc_height(life)
  local t = f((SHOT_LIFE - life) / f(60.0))
  local h = f(f(ARC_DECK + f(ARC_VY * t)) - f(f(ARC_HALF_G * t) * t))
  return h > 0 and h or 0.0
end
-- where a captain's broadside on this side would splash down: the middle ball's landing point at its current speed
-- (x, z)
local function shot_landing(s, side)
  local sy, cy = cw_sin(s.yaw), cw_cos(s.yaw)
  local sx, sz = side * cy, -side * sy
  local v = f(14.0 + f(s.guns * F_1_5))
  return f(f(s.x + f(sx * F_1_6)) + f(f(f(sx * v) + f(f(sy * s.speed) * F_0_35)) * ARC_T)),
    f(f(s.z + f(sz * F_1_6)) + f(f(f(sz * v) + f(f(cy * s.speed) * F_0_35)) * ARC_T))
end
M.shot_landing = shot_landing

local function fire_ship(id, side)
  local s = ships[id]
  if s.cooldown ~= 0 or s.respawn ~= 0 or not s.active then return end
  s.protection = 0 -- Firing ends safe departure immediately.
  if id < CAPTAINS then s.engaged = true end
  local sy, cy = cw_sin(s.yaw), cw_cos(s.yaw)
  local sx, sz = side * cy, -side * sy
  local v = f(14.0 + f(s.guns * F_1_5))
  for n = -1, 1 do
    local slot = -1
    for k = 0, SHOTS - 1 do if not shots[k].active then slot = k; break end end
    if slot < 0 then break end
    local b = shots[slot]
    b.active = true; b.owner = id; b.life = SHOT_LIFE
    b.aimed = id < CAPTAINS and n == 0
    if b.aimed then b.aim_x, b.aim_z = shot_landing(s, side) end
    b.x = f(f(s.x + f(f(sy * n) * F_1_2)) + f(sx * F_1_6))
    b.z = f(f(s.z + f(f(cy * n) * F_1_2)) + f(sz * F_1_6))
    b.vx = f(f(f(sx * v) + f(f(sy * s.speed) * F_0_35)) + f(f(sy * n) * F_0_8))
    b.vz = f(f(f(sz * v) + f(f(cy * s.speed) * F_0_35)) + f(f(cy * n) * F_0_8))
    node_set(b.node, "visible", true)
    G.shots_fired = G.shots_fired + 1
    fx.cannon(b.x, f(water_height_at(G.water, b.x, b.z, water_time(G.water)) + F_0_8), b.z, sx, sz)
  end
  snd.play(snd.S_CANNON, s.x)
  s.cooldown = 80 - s.guns * 11
  if id < CAPTAINS then G.alert = G.alert + 1 end
end
M.fire_ship = fire_ship

local function nearest_enemy(id, max_d2)
  local s, best = ships[id], -1
  for i = 0, SHIPS - 1 do
    local t = ships[i]
    if t.active and t.respawn == 0 and can_hit(id, i) and not (id == 4 and i == 5) then
      local d = dist2(s.x, s.z, t.x, t.z)
      if d < max_d2 then max_d2 = d; best = i end
    end
  end
  return best
end
M.nearest_enemy = nearest_enemy

-- an AI captain's helm for this tick: turn, sail (floats), fire (-1 left, 1 right, 0), dock (a boolean)
local ROUTE = { [0] = -29.0, -8.0, 0.0, -19.0, 29.0, 4.0, 0.0, 20.0 }
local function ai_input(id)
  local s = ships[id]
  local tx, tz = 0.0, 0.0
  local enemy = nearest_enemy(id, id == 5 and 360.0 or 240.0)
  if id == 4 then
    local leg = (G.tick // 720) % 4
    tx = ROUTE[2 * leg]; tz = ROUTE[2 * leg + 1]
  elseif id == 5 then
    local prey, best = -1, F_1E9
    for i = 0, CAPTAINS - 1 do
      local p = ships[i]
      if p.active and p.respawn == 0 and can_hit(5, i) then
        local d = f(dist2(s.x, s.z, p.x, p.z) - f(held_total(p) * 40.0))
        if d < best then best = d; prey = i end
      end
    end
    if prey >= 0 then tx = ships[prey].x; tz = ships[prey].z end
  elseif G.mode == VOYAGE and G.voyage_stage == 1 and ships[5].respawn == 0 then
    tx = ships[5].x; tz = ships[5].z
  elseif held_total(s) >= 3 or (G.time_left < 1800 and held_total(s) ~= 0) then
    tx, tz = harbor_point(id)
  else
    local best, found = F_1E9, -1
    local region = nav_region[nav_nearest(s.x, s.z)]
    local blind = G.sw_wind_blind == 1 or G.sw_wind_blind == 3
    local px, pz = PORT_X[G.active_map][id], PORT_Z[G.active_map][id]
    -- the cargo that pays soonest: reached and carried home quickest by the wind (sw wind_blind: the nearest)
    for k = 0, GOODS - 1 do
      local g = goods[k]
      if g.active and nav_region[g.nav_cell] == region then
        local gx, gz = f(g.x - s.x), f(g.z - s.z)
        local d = f(f(gx * gx) + f(gz * gz))
        if not blind then
          -- the sail there and the sail home with it, each over the speed the wind gives its heading
          local hx, hz = f(px - g.x), f(pz - g.z)
          d = f(f(f(sqrt(d)) / wind_factor(cw_atan2(gx, gz))) + f(f(sqrt(f(f(hx * hx) + f(hz * hz)))) / wind_factor(cw_atan2(hx, hz))))
        end
        if d < best then best = d; found = k end
      end
    end
    G.ai_good[id] = found
    if found >= 0 then tx = goods[found].x; tz = goods[found].z
    else tx = px; tz = pz end
  end
  if G.force_target ~= 0 then tx = G.force_tx; tz = G.force_tz end
  if G.active_map == 0 and E.warning ~= 0 then
    for k = 0, ROCKFALLS - 1 do
      local dx, dz = f(s.x - E.x[k]), f(s.z - E.z[k])
      local d = f(sqrt(f(f(dx * dx) + f(dz * dz))))
      if d < 6.0 then
        if d < F_0_1 then dx = cw_sin(s.yaw); dz = cw_cos(s.yaw); d = 1.0 end
        tx = f(E.x[k] + f(f(dx / d) * 8)); tz = f(E.z[k] + f(f(dz / d) * 8))
        break
      end
    end
  end
  local at = s.ai_tick
  s.ai_tick = at + 1
  if at % 15 == 0 or dist2(s.x, s.z, s.nav_x, s.nav_z) < 1.0 then nav_waypoint(s, tx, tz) end
  local dx, dz = f(s.nav_x - s.x), f(s.nav_z - s.z)
  local wanted = cw_atan2(dx, dz)
  local delta = cw_wrap_angle(f(wanted - s.yaw))
  local turn = clampf(f(delta * F_2_2), -1.0, 1.0)
  local ad = delta < 0 and -delta or delta
  local sail = ad > F_1_1 and 0.0 or ad > 0.5 and F_0_45 or 1.0
  -- Stopping to turn cannot work when the stern has no room to swing.
  -- Move along the existing heading toward greater shore clearance first;
  -- both candidate maneuvers must fit the complete hull and map bounds.
  if sail == 0 and not hull_clear(s.x, s.z, f(s.yaw + f(turn * f(F_0_021 + f(s.speed * F_0_002))))) then
    local sy, cy, best = cw_sin(s.yaw), cw_cos(s.yaw), F_M1E9
    local escape = 0
    for direction = -1, 1, 2 do
      local x, z = f(s.x + f(f(sy * F_0_65) * direction)), f(s.z + f(f(cy * F_0_65) * direction))
      if not ((x < 0 and -x or x) > 42 or (z < 0 and -z or z) > 21 or not hull_clear(x, z, s.yaw)) then
        local clearance = -coast_distance(x, z)
        if clearance > best then best = clearance; escape = direction end
      end
    end
    if escape ~= 0 then turn = 0.0; sail = escape > 0 and F_0_45 or F_M0_35 end
  end
  local dock = id < CAPTAINS and harbor_distance2(id, s.x, s.z) < 34
  local fire = 0
  if enemy >= 0 then
    local t = ships[enemy]
    local ex, ez = f(t.x - s.x), f(t.z - s.z)
    local c, sn = cw_cos(s.yaw), cw_sin(s.yaw)
    local side = f(f(ex * c) - f(ez * sn))
    local forward = f(f(ex * sn) + f(ez * c))
    if (side < 0 and -side or side) > f((forward < 0 and -forward or forward) * F_0_8) and dist2(s.x, s.z, t.x, t.z) < 270 then
      fire = side >= 0 and 1 or -1
    end
  end
  return turn, sail, fire, dock
end
M.ai_input = ai_input

local function bank_ship(i)
  local s = ships[i]
  if harbor_distance2(i, s.x, s.z) > 36 then return end
  local n = held_total(s)
  if n ~= 0 then
    s.bank = s.bank + n
    s.engaged = true
    snd.play(snd.S_BANK, s.x)
    local held, stored = s.held, s.stored
    for k = 0, 2 do stored[k] = stored[k] + held[k]; held[k] = 0 end
    local before = s.hp
    s.hp = clampf(f(s.hp + 20), 0.0, 100 + s.hull * 18 + 0.0)
    local repaired = trunc(f(s.hp - before))
    if repaired ~= 0 then G.cargo_notice[i] = string.format("+%d BANKED   +%d HULL REPAIRED", n, repaired)
    else G.cargo_notice[i] = string.format("+%d BANKED   CARGO SAFE IN PORT", n) end
    G.cargo_notice_ticks[i] = 150
  end
end
M.bank_ship = bank_ship

local function upgrade_ship(i, kind)
  local s = ships[i]
  if harbor_distance2(i, s.x, s.z) > 36 then return end
  local stored = s.stored
  if kind == 0 and s.hull < 2 and stored[TIMBER] >= 2 then
    snd.play(snd.S_UPGRADE, s.x)
    stored[TIMBER] = stored[TIMBER] - 2; s.hull = s.hull + 1; s.hp = f(s.hp + 18)
    node_set(s.hull_upgrade, "visible", true)
  elseif kind == 1 and s.sails < 2 and stored[COIN] >= 2 then
    snd.play(snd.S_UPGRADE, s.x)
    stored[COIN] = stored[COIN] - 2; s.sails = s.sails + 1
    node_set(s.sail_b, "visible", true)
    local scale = f(1 + f((s.sails - 1) * F_0_15))
    cw.node3d_set_scale(s.sail_b, 1.0, scale, scale)
  elseif kind == 2 and s.guns < 2 and stored[IRON] >= 2 then
    snd.play(snd.S_UPGRADE, s.x)
    stored[IRON] = stored[IRON] - 2; s.guns = s.guns + 1
    node_set(s.gun_left, "visible", true)
    node_set(s.gun_right, "visible", true)
  end
end
M.upgrade_ship = upgrade_ship

local function move_ship(i, turn, sail)
  local s = ships[i]
  s.prev_x = s.x; s.prev_z = s.z; s.prev_yaw = s.yaw
  if s.respawn ~= 0 then
    s.respawn = s.respawn - 1
    if s.respawn == 0 then place_ship(i); s.protection = i < CAPTAINS and 240 or 0; node_set(s.root, "visible", true) end
    return
  end
  if s.protection ~= 0 then s.protection = s.protection - 1 end
  local max_speed = f((i == 4 and F_4_1 or i == 5 and 5.0 or F_5_6) + f(s.sails * F_0_65))
  local load = i < CAPTAINS and f(held_total(s) * F_0_08) or 0.0
  max_speed = f(max_speed - load)
  local wind = wind_factor(s.yaw)
  local wanted = f(f(max_speed * clampf(sail, F_M0_35, 1.0)) * wind)
  local speed = f(s.speed + f(f(wanted - s.speed) * (sail < 0 and F_0_045 or F_0_02)))
  local yaw = cw_wrap_angle(f(s.yaw + f(clampf(turn, -1.0, 1.0) * f(F_0_021 + f(speed * F_0_002)))))
  -- A stern blocked by the shore must not cancel forward escape along the
  -- current heading. Resolve angular clearance before translating the hull.
  if not hull_clear(s.x, s.z, yaw) then yaw = s.prev_yaw end
  local x, z = f(s.x + f(f(cw_sin(yaw) * speed) * DT)), f(s.z + f(f(cw_cos(yaw) * speed) * DT))
  if x < -42 or x > 42 then x = clampf(x, -42.0, 42.0); speed = f(speed * F_0_4) end
  if z < -21 or z > 21 then z = clampf(z, -21.0, 21.0); speed = f(speed * F_0_4) end
  if not hull_clear(x, z, yaw) then
    x = s.prev_x; z = s.prev_z; speed = f(speed * F_0_65)
    if not hull_clear(x, z, yaw) then yaw = s.prev_yaw end
  end
  s.x = x; s.z = z; s.yaw = yaw; s.speed = speed
  if s.cooldown ~= 0 then s.cooldown = s.cooldown - 1 end
  if (G.tick + i) % 4 == 0 and speed > F_0_7 then
    local sy, cy = cw_sin(yaw), cw_cos(yaw)
    water_wake(G.water, f(x - f(sy * F_2_6)), f(z - f(cy * F_2_6)), f(sy * speed), f(cy * speed), 1.2, 0.055, 0.38)
  end
end
M.move_ship = move_ship

local function step_shots()
  for i = 0, SHOTS - 1 do
    local b = shots[i]
    if b.active then
      b.x = f(b.x + f(b.vx * DT)); b.z = f(b.z + f(b.vz * DT))
      local hit = -1
      for j = 0, SHIPS - 1 do
        local s = ships[j]
        if s.active and s.respawn == 0 and can_hit(b.owner, j) and dist2(b.x, b.z, s.x, s.z) < F_2_4_SQ then hit = j; break end
      end
      local land = coast_more(b.x, b.z, 0.0)
      if hit >= 0 then damage_ship(hit, b.owner, 7 + ships[b.owner].guns * 2) end
      local over = hit >= 0 or land
      if not over then
        b.life = b.life - 1
        over = b.life <= 0 or (b.x < 0 and -b.x or b.x) > 46 or (b.z < 0 and -b.z or b.z) > 25
      end
      if over then
        local water_y = water_height_at(G.water, b.x, b.z, water_time(G.water))
        if hit >= 0 then fx.impact(fx.IMPACT_WOOD, b.x, f(water_y + F_1_2), b.z, b.vx, b.vz)
        elseif land then fx.impact(fx.IMPACT_LAND, b.x, f(map_height(b.x, b.z) + F_0_15), b.z, b.vx, b.vz)
        else
          water_splash(G.water, b.x, b.z, 0.7, 0.12, 0.3)
          if b.aimed and b.life <= 0 then
            local miss = f(sqrt(dist2(b.x, b.z, b.aim_x, b.aim_z)))
            if miss > G.shot_aim_error then G.shot_aim_error = miss end
          end
          fx.impact(fx.IMPACT_WATER, b.x, f(water_y + F_0_1), b.z, b.vx, b.vz)
        end
        b.active = false; node_set(b.node, "visible", false)
      end
    end
  end
end
M.step_shots = step_shots

local COLLECTED = { [0] = "+1 WOOD COLLECTED", "+1 IRON COLLECTED", "+1 COIN COLLECTED" }
local function step_goods()
  for k = 0, GOODS - 1 do
    local g = goods[k]
    if not g.active then
      if k < GOOD_SPAWNS and g.timer > 0 then
        g.timer = g.timer - 1
        if g.timer == 0 then
          g.x = g.home_x; g.z = g.home_z; g.kind = k % 3
          g.active = true; node_set(g.node, "visible", true)
        end
      end
    else
      local expired = false
      if k >= GOOD_SPAWNS then
        g.timer = g.timer - 1
        if g.timer <= 0 then g.active = false; node_set(g.node, "visible", false); expired = true end
      end
      if not expired then
        if (G.tick + k * 7) % 24 == 0 then water_splash(G.water, g.x, g.z, 0.65, 0.012, 0.035) end
        for i = 0, CAPTAINS - 1 do
          local s = ships[i]
          if s.active and s.respawn == 0 and held_total(s) < 6 and not (dist2(g.x, g.z, s.x, s.z) > F_2_3_SQ) then
            s.held[g.kind] = s.held[g.kind] + 1; G.goods_taken = G.goods_taken + 1
            G.cargo_notice[i] = COLLECTED[g.kind]
            G.cargo_notice_ticks[i] = 90
            snd.play(snd.S_CARGO, s.x)
            g.active = false; g.timer = 360 + 60 * (k % 4)
            node_set(g.node, "visible", false)
            water_splash(G.water, g.x, g.z, 0.8, 0.09, 0.32)
            break
          end
        end
      end
    end
  end
end
M.step_goods = step_goods

local function check_end()
  if G.mode == VOYAGE then
    local bank = 0
    for i = 0, CAPTAINS - 1 do bank = bank + ships[i].bank end
    if G.voyage_stage == 0 and bank >= G.quota then G.voyage_stage = 1; G.objective_notice_ticks = 240; snd.play(snd.S_UPGRADE, 0.0) end
    if G.voyage_stage == 1 and G.patrol_defeats > 0 then
      G.voyage_stage = 2; G.final_quota = bank + G.quota; G.objective_notice_ticks = 240; snd.play(snd.S_BANK, 0.0)
    end
    if G.voyage_stage == 2 and bank >= G.final_quota then G.state = RESULT; G.winner = 0
    elseif G.time_left <= 0 then G.state = RESULT; G.winner = -1 end
  elseif G.time_left <= 0 then
    local best, score, tied = -1, -1, false
    local competitors = G.mode == TEAMS and 2 or CAPTAINS
    for i = 0, competitors - 1 do
      local v = ships[i].bank
      if G.mode == TEAMS then v = v + ships[i + 2].bank end
      if v > score then score = v; best = i; tied = false
      elseif v == score then tied = true end
    end
    if tied then best = -2 end
    G.winner = best; G.state = RESULT
  end
end
M.check_end = check_end

-- The state's hash, C's number: C hashes its memory (FNV-1a over state, mode, the map, the eruption, then each
-- ship's five floats, cargo, upgrades and protection, then every cargo's active flag), so the same 32-bit words go
-- into one block in the same order and are hashed in one pass (the hash is serial by byte: one pass over the words
-- in a row is C's chain of calls).
local HASH_WORDS = 5 + 2 * ROCKFALLS + SHIPS * 18 + GOODS
local block = cw.new("cw_rng", (HASH_WORDS * 4) // cw.sizeof("cw_rng") + 1)
local HASH32_INIT = 2166136261
local function debug_update()
  poke(block, "i32", 0, G.state); poke(block, "i32", 1, G.mode); poke(block, "i32", 2, G.active_map)
  poke(block, "i32", 3, E.warning); poke(block, "i32", 4, E.count)
  local n = 5
  if E.warning ~= 0 then
    local ex, ez = E.x, E.z
    poke(block, "f32", 5, ex[0]); poke(block, "f32", 6, ex[1]); poke(block, "f32", 7, ex[2])
    poke(block, "f32", 8, ez[0]); poke(block, "f32", 9, ez[1]); poke(block, "f32", 10, ez[2])
    n = 11
  end
  for i = 0, SHIPS - 1 do
    local s = ships[i]
    local held, stored = s.held, s.stored
    poke(block, "f32", n, s.x); poke(block, "f32", n + 1, s.z); poke(block, "f32", n + 2, s.yaw)
    poke(block, "f32", n + 3, s.speed); poke(block, "f32", n + 4, s.hp)
    poke(block, "i32", n + 5, held[0]); poke(block, "i32", n + 6, held[1]); poke(block, "i32", n + 7, held[2])
    poke(block, "i32", n + 8, stored[0]); poke(block, "i32", n + 9, stored[1]); poke(block, "i32", n + 10, stored[2])
    poke(block, "i32", n + 11, s.bank); poke(block, "i32", n + 12, s.hull); poke(block, "i32", n + 13, s.sails)
    poke(block, "i32", n + 14, s.guns); poke(block, "i32", n + 15, s.damage_done); poke(block, "i32", n + 16, s.sinks)
    poke(block, "i32", n + 17, s.protection)
    n = n + 18
    if i < CAPTAINS then
      G.dbg_bank[i] = s.bank; G.dbg_held[i] = held[0] + held[1] + held[2]
      G.dbg_hp[i] = trunc(s.hp)
      G.dbg_protection[i] = s.protection
      G.dbg_cooldown[i] = s.cooldown
      G.dbg_pos[2 * i] = trunc(f(s.x * 100))
      G.dbg_pos[2 * i + 1] = trunc(f(s.z * 100))
    end
  end
  for i = 0, GOODS - 1 do
    poke(block, "i32", n, goods[i].active and 1 or 0)
    n = n + 1
  end
  G.hash = hash32_at(block, n * 4, HASH32_INIT)
  G.ripple_hash = cw.water_ripple_hash(G.water)
end
M.debug_update = debug_update

local function fixed_update()
  if G.state == TITLE then
    if action_just_pressed(0, G.map_next) then
      G.active_map = 1 - G.active_map
      st.hooks.build_map()
      for i = 0, GOODS - 1 do position_good(i) end
    end
    if action_just_pressed(0, G.mode_l) then G.mode = (G.mode + 2) % 3 end
    if action_just_pressed(0, G.mode_r) then G.mode = (G.mode + 1) % 3 end
    for p = 1, CAPTAINS - 1 do if action_just_pressed(p, G.start) then G.joined = G.joined | (1 << p) end end
    if action_just_pressed(0, G.start) or action_just_pressed(0, G.dock) then
      reset_match(G.mode, G.joined)
    end
    debug_update()
    return
  end
  if G.state == RESULT then
    if action_just_pressed(0, G.start) then G.state = TITLE; G.joined = 1 end
    debug_update()
    return
  end
  G.tick = G.tick + 1; G.time_left = G.time_left - 1
  local notice, hits = G.cargo_notice_ticks, G.hit_ticks
  for i = 0, CAPTAINS - 1 do if notice[i] > 0 then notice[i] = notice[i] - 1 end end
  for i = 0, SHIPS - 1 do if hits[i] > 0 then hits[i] = hits[i] - 1 end end
  if G.objective_notice_ticks > 0 then G.objective_notice_ticks = G.objective_notice_ticks - 1 end
  -- every person's idle time first, so the autopilot below sees them all from the same tick
  for i = 0, CAPTAINS - 1 do
    local s = ships[i]
    if s.active and s.human then
      local touched = input_axis(i, G.turn_l, G.turn_r) ~= 0 or action_strength(i, G.sail_u) ~= 0
        or action_strength(i, G.sail_d) ~= 0 or action_pressed(i, G.fire_l) or action_pressed(i, G.fire_r)
        or input_axis(i, G.aim_l, G.aim_r) ~= 0 or action_pressed(i, G.dock) or action_pressed(i, G.up_hull)
        or action_pressed(i, G.up_sails) or action_pressed(i, G.up_guns)
      s.idle = touched and 0 or s.idle + 1
    end
  end
  for i = 0, SHIPS - 1 do
    local s = ships[i]
    if s.active then
      local turn, sail, fire, dock = 0.0, 0.0, 0, false
      if s.human then
        turn = input_axis(i, G.turn_l, G.turn_r)
        sail = f(action_strength(i, G.sail_u) - f(action_strength(i, G.sail_d) * F_0_3))
        local fl, fr = action_pressed(i, G.fire_l), action_pressed(i, G.fire_r)
        if fl or fr then -- the left cannons, the right ones, or the side the right stick leans to; both buttons: the right
          local aim = f(f(input_axis(i, G.aim_l, G.aim_r) - (fl and action_strength(i, G.fire_l) or 0.0)) + ((fl and fr) and 1.0 or 0.0))
          fire = aim < F_M0_1 and -1 or 1
        end
        dock = action_just_pressed(i, G.dock)
        local crewed = false -- someone else is at a helm: when everyone has put their controller down, nobody sails
        for j = 0, CAPTAINS - 1 do
          local o = ships[j]
          crewed = crewed or (j ~= i and o.active and o.human and o.idle < IDLE_HELM)
        end
        if s.idle >= IDLE_HELM and crewed and G.idle_stays == 0 then
          G.autopilot = G.autopilot | (1 << i)
          turn, sail, fire, dock = ai_input(i)
        else
          G.autopilot = G.autopilot & ~(1 << i)
        end
      else
        turn, sail, fire, dock = ai_input(i)
      end
      move_ship(i, turn, sail)
      if fire ~= 0 then fire_ship(i, fire) end
      if i < CAPTAINS and s.respawn == 0 then
        if dock then bank_ship(i) end
        if s.human and G.autopilot & (1 << i) == 0 then
          if action_just_pressed(i, G.up_hull) then upgrade_ship(i, 0) end
          if action_just_pressed(i, G.up_sails) then upgrade_ship(i, 1) end
          if action_just_pressed(i, G.up_guns) then upgrade_ship(i, 2) end
        elseif dock and G.tick % 60 == 0 then
          for k = 0, 2 do upgrade_ship(i, k) end
        end
      end
    end
  end
  step_shots(); step_goods(); step_eruption(); check_end(); debug_update()
end
M.fixed_update = fixed_update

return M
