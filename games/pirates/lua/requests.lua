-- Pirates in Lua: the debug requests the checks use, each the C game's request of the same name with the same reply
-- (../pirates-c/src/main.c, cmd_*). Not ported: pirates_bake (a native tool: it writes the lightmaps the game ships)
-- and pirates_profile (its reply waits for frames to pass, which a Lua request cannot do: ask the engine's own
-- `perf <n>` after stepping the frames).
local cw = cw
local st = require "state"
local G, E = st.G, st.eruption
local sim = require "sim"
local world = require "world"
local fx = require "fx"
local f = math.fround
local sqrt, abs, max, min, floor = math.sqrt, math.abs, math.max, math.min, math.floor
local fmt = string.format

local CAPTAINS, SHIPS, GOODS, GOOD_SPAWNS, ROCKFALLS = st.CAPTAINS, st.SHIPS, st.GOODS, st.GOOD_SPAWNS, st.ROCKFALLS
local NAV_W, NAV_X_ORIGIN, NAV_N = st.NAV_W, st.NAV_X_ORIGIN, st.NAV_N
local VOYAGE, RACE = st.VOYAGE, st.RACE
local TIMBER, IRON, COIN = st.TIMBER, st.IRON, st.COIN
local PI = st.PI
local M = {}

local function int(s, d) local n = tonumber(s) if not n then return d end return n >= 0 and floor(n) or -floor(-n) end
local function b(v) return v and 1 or 0 end
local function port_x(i) return st.MAP_PORT_X[G.active_map][i] end
local function port_z(i) return st.MAP_PORT_Z[G.active_map][i] end
local function cell_x(c) return c % NAV_W - NAV_X_ORIGIN end
local function cell_z(c) return c // NAV_W - 22 end
local function hide(i) G.ships[i].active = false; G.ships[i].root.visible = false end
local function rebuild(map, mode, joined)
  G.active_map = map; world.build_map()
  for i = 0, GOODS - 1 do sim.position_good(i) end
  sim.reset_match(mode, joined)
end
-- one AI tick of a ship, as the tests step it
local function ai_step(id)
  local turn, sail, _, dock = sim.ai_input(id)
  sim.move_ship(id, turn, sail)
  return dock
end

local function cmd_match(mode, humans)
  mode = int(mode, VOYAGE); humans = int(humans, 1)
  humans = humans < 1 and 1 or humans > 4 and 4 or humans
  sim.reset_match(mode < 0 and 0 or mode > 2 and 2 or mode, (1 << humans) - 1)
  return fmt('{"mode":%d,"humans":%d}', G.mode, G.humans)
end

local function cmd_stock(...)
  local s, a = G.ships[0], { ... }
  for k = 0, 2 do
    if a[k + 1] then s.stored[k == 0 and TIMBER or k == 1 and COIN or IRON] = int(a[k + 1], 0) end
  end
  return fmt('{"wood":%d,"coin":%d,"iron":%d}', s.stored[TIMBER], s.stored[COIN], s.stored[IRON])
end

local function cmd_sink(id)
  id = int(id, 0)
  if id < 0 or id >= SHIPS then return nil, "ship index must be 0..5" end
  sim.damage_ship(id, -1, 999)
  return fmt('{"ship":%d,"hp":%.0f,"respawn":%d}', id, G.ships[id].hp, G.ships[id].respawn)
end

local function cmd_hull(id, hull, side)
  id = int(id, 0)
  if id < 0 or id >= SHIPS or not hull then return nil, "pirates_hull <ship 0..5> <hull> [side -1|1]" end
  G.ships[id].hp = sim.clampf(f(tonumber(hull) or 0), 1, 200)
  G.list_side[id] = (side and int(side, 0) < 0) and -1.0 or 1.0
  return fmt('{"ship":%d,"hp":%.0f}', id, G.ships[id].hp)
end

local function cmd_effects()
  local systems, _, capacity, _, draw_calls = cw.particles_get_stats(cw.scene_app_tree())
  return fmt('{"systems":%d,"capacity":%d,"draw_calls":%d,"smoke_alive":%d,"flash_alive":%d,"sea_alive":%d,"wood_alive":%d,"dust_alive":%d,"damage_smoke_alive":%d}',
    systems, capacity, draw_calls, cw.particles_alive(fx.cannon_smoke), cw.particles_alive(fx.cannon_flash),
    cw.particles_alive(fx.impact_particles[0]), cw.particles_alive(fx.impact_particles[1]), cw.particles_alive(fx.impact_particles[2]),
    cw.particles_alive(fx.damage_smoke_particles))
end

local function cmd_ai(id)
  id = int(id, 2)
  if id < 0 or id >= SHIPS then return nil, "ship index must be 0..5" end
  local s = G.ships[id]
  return fmt('{"ship":%d,"tick":%d,"x":%.6f,"z":%.6f,"yaw":%.6f,"speed":%.6f,"nav_x":%.2f,"nav_z":%.2f,"held":%d,"bank":%d,"shore_distance":%.4f,"hull_clear":%d}',
    id, G.tick, s.x, s.z, s.yaw, s.speed, s.nav_x, s.nav_z, sim.held_total(s), s.bank, sim.coast_distance(s.x, s.z), b(sim.hull_clear(s.x, s.z, s.yaw)))
end

local function cmd_escape_test(live, p1)
  local map = G.active_map
  G.active_map = 0; world.build_map(); sim.reset_match(RACE, 0)
  local id = (p1 and int(p1, 0) ~= 0) and 0 or 2
  local s = G.ships[id]
  s.x = f(17.725109); s.z = f(.358217); s.yaw = f(-.832668); s.speed = f(.271886)
  if id == 0 then s.x = f(2.943144); s.z = f(18.608595); s.yaw = f(2.690814); s.speed = 0.0 end
  s.sails = 2; s.held[TIMBER] = 3; s.ai_tick = 0
  for i = 0, SHIPS - 1 do if i ~= id then hide(i) end end
  if live and int(live, 0) ~= 0 then
    sim.debug_update()
    return fmt('{"live":true,"ship":%d}', id)
  end
  local sx, sz, clear, ticks = s.x, s.z, true, 0
  while ticks < 1800 and s.bank == 0 do
    G.tick = G.tick + 1
    local dock = ai_step(id)
    clear = clear and sim.hull_clear(s.x, s.z, s.yaw)
    if dock then sim.bank_ship(id) end
    ticks = ticks + 1
  end
  local bank, moved = s.bank, f(sqrt(sim.dist2(sx, sz, s.x, s.z)))
  rebuild(map, VOYAGE, 1)
  return fmt('{"ticks":%d,"distance":%.3f,"banked":%d,"hull_clear":%d}', ticks, moved, bank, b(clear))
end

-- a visual fixture: ordinary projectiles through the real collision path
local function cmd_impact(kind)
  kind = int(kind, 0)
  if kind < 0 or kind > 2 then return nil, "impact kind: 0 sea, 1 hull, 2 shore" end
  sim.reset_match(RACE, 15)
  for i = 1, SHIPS - 1 do hide(i) end
  local s = G.ships[0]
  s.x = kind == 2 and -36.0 or kind == 1 and 7.0 or 16.0; s.z = kind == 2 and -2.0 or kind == 1 and -18.0 or -15.0
  s.yaw = kind == 0 and f(PI * f(.5)) or 0.0; s.speed = 0.0; s.cooldown = 0
  if kind == 1 then
    local t = G.ships[1]
    t.active = true; t.x = 15.0; t.z = -18.0; t.yaw = 0.0
    t.speed = 0.0; t.protection = 0; t.root.visible = true
  end
  sim.fire_ship(0, kind == 0 and -1 or 1); sim.debug_update()
  return fmt('{"impact_kind":%d,"shots":%d}', kind, G.shots_fired)
end

-- a regression scenario through the same damage and reset functions as play
local function cmd_salvage_test()
  sim.reset_match(RACE, 15)
  local s = G.ships[0]
  s.held[0] = 1; s.held[1] = 2; s.held[2] = 3
  s.bank = 9; s.stored[0] = 4; s.hull = 1; s.sails = 2; s.guns = 1
  sim.damage_ship(0, 5, 999)
  local found, base = { [0] = 0, 0, 0 }, 0
  for i = 0, GOODS - 1 do
    local g = G.goods[i]
    if g.active then
      if i < GOOD_SPAWNS then base = base + 1 else found[g.kind] = found[g.kind] + 1 end
    end
  end
  local manifest = found[0] == 1 and found[1] == 2 and found[2] == 3 and sim.held_total(s) == 0 and base == GOOD_SPAWNS
  sim.place_ship(0)
  local retained = s.bank == 9 and s.stored[0] == 4 and s.hull == 1 and s.sails == 2 and s.guns == 1 and s.hp == 118
  sim.reset_match(RACE, 15)
  local clean = s.bank == 0 and s.stored[0] == 0 and s.hull == 0 and s.sails == 0 and s.guns == 0
  for i = 0, GOODS - 1 do
    local g = G.goods[i]
    clean = clean and g.active == (i < GOOD_SPAWNS) and g.kind == i % 3 and g.x == g.home_x and g.z == g.home_z
  end
  return fmt('{"manifest":%d,"retained":%d,"reset":%d,"salvage":[%d,%d,%d]}', b(manifest), b(retained), b(clean), found[0], found[1], found[2])
end

local SW = { idle_stays = "idle_stays", voyage_hunt = "voyage_hunt", labels_stack = "labels_stack", flat_shots = "flat_shots",
             no_wind = "sw_no_wind", wind_blind = "sw_wind_blind", still_plants = "sw_still_plants" }
local function cmd_sw(name, value)
  local key = value and SW[name]
  if not key then return nil, "usage: sw idle_stays|voyage_hunt|labels_stack|flat_shots|no_wind|wind_blind|still_plants <0|1>" end
  local v = int(value, 0)
  G[key] = name == "wind_blind" and v or (v ~= 0 and 1 or 0)
  if name == "labels_stack" then G.label_overlaps_max = 0 end
  if name == "flat_shots" then G.shot_peak = 0.0 end
  if name == "still_plants" then world.scenery_sway() end
  return fmt('{"idle_stays":%d,"voyage_hunt":%d,"labels_stack":%d}', G.idle_stays, G.voyage_hunt, G.labels_stack)
end

-- The wind, measured: (1) a ship held in open water at full sail on eight headings round the wind, its steady speed
-- on each; (2) an AI captain between two crates, one upwind and one downwind: which it sails for, and each crate's
-- real worth in ticks; (3) an AI captain sailing between every pair of harbors, the ticks summed. Resets the match.
local function cmd_wind_test(arg)
  local near_down = arg ~= nil and int(arg, 0) ~= 0
  local dup, ddown = near_down and 11.0 or 9.0, near_down and 9.0 or 11.0
  local nav_open, nav_region = sim.nav_open, sim.nav_region
  sim.reset_match(RACE, 0)
  for i = 0, GOODS - 1 do G.goods[i].active = false; G.goods[i].timer = -1 end
  local s = G.ships[0]
  for i = 1, SHIPS - 1 do G.ships[i].active = false end
  -- open water: the nav cell farthest from any shore
  local open, far = 0, f(1e9)
  for i = 0, NAV_N - 1 do
    if nav_open[i] ~= 0 then
      local x, z = cell_x(i) + 0.0, cell_z(i) + 0.0
      local d = max(sim.coast_distance(x, z), max(f(abs(x) - 30), f(abs(z) - 12)))
      if d < far then far = d; open = i end
    end
  end
  local ox, oz = cell_x(open) + 0.0, cell_z(open) + 0.0
  local speeds = {}
  local wind = sim.wind_to()
  for k = 0, 7 do
    s.x = ox; s.z = oz; s.speed = 0.0; s.yaw = cw.wrap_angle(f(wind + f(f(k * PI) / 4)))
    s.held[0] = 0; s.held[1] = 0; s.held[2] = 0; s.sails = 0
    for _ = 1, 420 do
      local yaw = s.yaw
      sim.move_ship(0, 0.0, 1.0)
      s.x = ox; s.z = oz; s.yaw = yaw
    end
    speeds[k] = s.speed
  end
  -- (2) the two crates: from a start in open water with open water 11 m upwind and downwind of it
  local ux, uz = -cw.sin(wind), -cw.cos(wind)
  local cx0, cz0, clear = ox, oz, f(1e9)
  local a0 = sim.port_yaw(0)
  local mouth = sim.nav_nearest(f(port_x(0) + f(cw.sin(a0) * 6)), f(port_z(0) + f(cw.cos(a0) * 6)))
  local home_region = nav_region[mouth]
  local ux11, uz11 = f(ux * 11), f(uz * 11)
  for i = 0, NAV_N - 1 do
    if nav_open[i] ~= 0 and nav_region[i] == home_region then
      local x, z = cell_x(i) + 0.0, cell_z(i) + 0.0
      local xu, zu, xd, zd = f(x + ux11), f(z + uz11), f(x - ux11), f(z - uz11)
      if nav_region[sim.nav_nearest(xu, zu)] == home_region and nav_region[sim.nav_nearest(xd, zd)] == home_region then
        local c = max(sim.coast_distance(x, z), max(sim.coast_distance(xu, zu), sim.coast_distance(xd, zd)))
        c = max(c, max(f(abs(x) - 34), f(abs(z) - 14)))
        if not (abs(xu) > 38 or abs(zu) > 18 or abs(xd) > 38 or abs(zd) > 18) and c < clear then clear = c; cx0 = x; cz0 = z end
      end
    end
  end
  ox, oz = cx0, cz0
  s.x = ox; s.z = oz; s.speed = 0.0; s.yaw = wind; s.ai_tick = 0
  local up, down = G.goods[0], G.goods[1]
  up.x = f(ox + f(ux * dup)); up.z = f(oz + f(uz * dup)); down.x = f(ox - f(ux * ddown)); down.z = f(oz - f(uz * ddown))
  up.nav_cell = sim.nav_nearest(up.x, up.z); down.nav_cell = sim.nav_nearest(down.x, down.z)
  up.active = true; down.active = true
  G.ai_good[0] = -1
  sim.ai_input(0)
  local picked = G.ai_good[0]
  up.active = false; down.active = false
  -- each crate's real worth in time: the AI captain sailed from the same start to it, then home to its harbor's mouth
  local crate_ticks = {}
  local reach = f(f(2.3) * f(2.3))
  for k = 0, 1 do
    local g = k == 1 and down or up
    s.x = ox; s.z = oz; s.speed = 0.0; s.yaw = wind; s.ai_tick = 0
    local hx, hz = cell_x(mouth) + 0.0, cell_z(mouth) + 0.0
    local t, leg = 0, false
    G.force_target = 1; G.force_tx = g.x; G.force_tz = g.z
    while t < 3600 do
      if not leg and sim.dist2(s.x, s.z, g.x, g.z) < reach then leg = true; G.force_tx = hx; G.force_tz = hz; s.ai_tick = 0 end
      if leg and sim.dist2(s.x, s.z, hx, hz) < 9 then break end
      G.tick = G.tick + 1
      ai_step(0)
      t = t + 1
    end
    G.force_target = 0; crate_ticks[k] = leg and t or -1
  end
  -- (3) harbor to harbor: the AI's steering toward the other harbor's mouth, until within 3 m (at most 40 s a leg)
  local ticks, legs, stuck, per = 0, 0, 0, {}
  for a = 0, CAPTAINS - 1 do
    for bb = 0, CAPTAINS - 1 do
      if a ~= bb then
        local ya, yb = sim.port_yaw(a), sim.port_yaw(bb)
        local c = sim.nav_nearest(f(port_x(a) + f(cw.sin(ya) * 6)), f(port_z(a) + f(cw.cos(ya) * 6)))
        local c2 = sim.nav_nearest(f(port_x(bb) + f(cw.sin(yb) * 6)), f(port_z(bb) + f(cw.cos(yb) * 6)))
        s.x = cell_x(c) + 0.0; s.z = cell_z(c) + 0.0; s.speed = 0.0; s.ai_tick = 0
        local tx, tz = cell_x(c2) + 0.0, cell_z(c2) + 0.0
        if nav_region[c] == nav_region[c2] then -- (else no way by sea between these two harbors)
          s.yaw = cw.atan2(f(tx - s.x), f(tz - s.z))
          local t = 0
          G.force_target = 1; G.force_tx = tx; G.force_tz = tz
          while t < 2400 and sim.dist2(s.x, s.z, tx, tz) > 9 do
            G.tick = G.tick + 1
            ai_step(0)
            t = t + 1
          end
          G.force_target = 0
          if t >= 2400 then stuck = stuck + 1 end
          ticks = ticks + t; legs = legs + 1
          per[#per + 1] = fmt("%d", t)
        end
      end
    end
  end
  sim.reset_match(VOYAGE, 1)
  return fmt('{"map":%d,"wind_to":%.2f,"speed_by_heading":[%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f],' ..
             '"running":%.3f,"beam":%.3f,"beating":%.3f,"nearer":"%s","picked":"%s","upwind_crate_ticks":%d,"downwind_crate_ticks":%d,"harbor_legs":%d,"harbor_ticks":%d,"stuck":%d,"legs":[%s],' ..
             '"no_wind":%d,"wind_blind":%d}',
    G.active_map, wind, speeds[0], speeds[1], speeds[2], speeds[3], speeds[4], speeds[5], speeds[6], speeds[7],
    speeds[0], f(f(.5) * f(speeds[2] + speeds[6])), speeds[4], near_down and "downwind" or "upwind",
    picked == 1 and "downwind" or picked == 0 and "upwind" or "none", crate_ticks[0], crate_ticks[1], legs, ticks, stuck,
    table.concat(per, ","), G.sw_no_wind, G.sw_wind_blind)
end

local function cmd_voyage_test(humans)
  humans = int(humans, 1); humans = humans < 1 and 1 or humans > 4 and 4 or humans
  sim.reset_match(VOYAGE, (1 << humans) - 1)
  local quota, patrol_hp = G.quota, G.ships[5].hp
  G.ships[0].bank = quota; sim.check_end()
  local provision = G.voyage_stage == 1 and G.state == st.PLAYING
  sim.damage_ship(5, 0, 999); sim.check_end()
  local blockade = G.voyage_stage == 2 and G.state == st.PLAYING and G.final_quota == 2 * quota
  G.ships[0].bank = G.final_quota; sim.check_end()
  local victory = G.state == st.RESULT and G.winner == 0
  return fmt('{"players":%d,"quota":%d,"patrol_hp":%.0f,"provision":%d,"blockade":%d,"victory":%d}', humans, quota, patrol_hp, b(provision), b(blockade), b(victory))
end

local function cmd_route_test()
  local map = G.active_map
  G.active_map = 0; world.build_map()
  for i = 0, GOODS - 1 do sim.position_good(i) end
  sim.reset_match(RACE, 0)
  local s, start = G.ships[0], sim.nav_nearest(-13.0, -5.0)
  s.x = cell_x(start) + 0.0; s.z = cell_z(start) + 0.0; s.yaw = 2.0; s.speed = 0.0; s.held[TIMBER] = 2; s.ai_tick = 0
  for i = 1, SHIPS - 1 do G.ships[i].active = false end
  for i = 0, GOODS - 1 do G.goods[i].active = false; G.goods[i].timer = -1 end
  local blocked, reachable = G.goods[15], G.goods[0]
  -- a deliberately stranded pickup inside the cove tests the reachability filter
  blocked.active = true; blocked.x = -15.0; blocked.z = -7.0
  blocked.nav_cell = (-7 + 22) * NAV_W + (-15 + NAV_X_ORIGIN)
  local cell = sim.nav_nearest(-33.0, -8.0); reachable.nav_cell = cell
  reachable.x = cell_x(cell) + 0.0; reachable.z = cell_z(cell) + 0.0; reachable.active = true
  local region = sim.nav_region[sim.nav_nearest(s.x, s.z)]
  local fixture = sim.nav_region[blocked.nav_cell] ~= region and sim.nav_region[reachable.nav_cell] == region
    and sim.dist2(s.x, s.z, blocked.x, blocked.z) < sim.dist2(s.x, s.z, reachable.x, reachable.z)
  local t = 0
  while t < 1800 and s.bank < 3 do
    G.tick = G.tick + 1
    local turn, sail, _, dock = sim.ai_input(0)
    sim.move_ship(0, turn, sail); sim.step_goods()
    if dock then sim.bank_ship(0) end
    t = t + 1
  end
  local bank, unclaimed = s.bank, blocked.active
  rebuild(map, VOYAGE, 1)
  return fmt('{"unreachable_nearest_fixture":%d,"banked":%d,"unreachable_cargo_preserved":%d}', b(fixture), bank, b(unclaimed))
end

-- the rendered meshes, not just the spawn coordinates: the lowest and highest point of everything under an object
local MESH, SKINNED = cw.T3_MESH, cw.T3_SKINNED_MESH
local vlo, vhi
local function mesh_vertical_visit(o)
  local t = cw.t3_object_get(o, "type")
  if t ~= MESH and t ~= SKINNED then return end
  local x0, y0, z0, x1, y1, z1 = cw.t3_mesh_bounding_box(o)
  if not x0 then return end
  local m1, m2, _, _, m5, m6, _, _, m9, m10, _, _, m13, m14 = cw.t3_object_matrix_world(o)
  for i = 0, 7 do
    local x, y, z = (i & 1) ~= 0 and x1 or x0, (i & 2) ~= 0 and y1 or y0, (i & 4) ~= 0 and z1 or z0
    local py = f(f(f(f(m2 * x) + f(m6 * y)) + f(m10 * z)) + m14)
    if py < vlo then vlo = py end
    if py > vhi then vhi = py end
  end
end
local function mesh_vertical_bounds(o)
  vlo, vhi = f(1e9), f(-1e9)
  cw.t3_object_traverse(o, mesh_vertical_visit)
  return vlo, vhi
end
local function starts(name, prefix) return name:sub(1, #prefix) == prefix end
local function cmd_placement(arg)
  local control, control_done = int(arg, 0), false
  local props, unsupported, cargo, floating, ships, overlaps, rocks, buried_rocks = 0, 0, 0, 0, 0, 0, 0, 0
  local max_gap, control_bbox_gap = -1000.0, 0.0
  for i = 0, cw.node_child_count(G.environment) - 1 do
    local n = cw.node_child(G.environment, i)
    local name = cw.node_name(n)
    local rock = starts(name, "ShoreRock")
    if starts(name, "Palm") or rock or starts(name, "Undergrowth") or starts(name, "Port") then
      local sx, sy, sz = cw.node3d_position(n)
      local qx, qy, qz, qw = cw.node3d_quaternion(n)
      local moved = control == 1 and props == 0
      if moved then cw.node3d_set_position(n, sx, f(sy + 20), sz) end
      if control == 2 and not control_done and rock then
        -- a rock tilted on the flat outer seabed: its lowest corner buried 2 cm, other points of the contact band
        -- exposed. A check of the single lowest point must miss this raised edge.
        cw.node3d_set_rotation(n, f(.2), 0, 0)
        cw.node3d_set_position(n, 80, sy, 80)
        local box = world.bounds_footprint_gap(n)
        cw.node3d_set_position(n, 80, f(f(sy - box) - f(.02)), 80)
        control_bbox_gap = world.bounds_footprint_gap(n); moved = true; control_done = true
      end
      local gap
      if starts(name, "Port") then
        -- the connected quay anchors the pier; its offshore piles are not plants
        local o = cw.node3d_object(n)
        cw.t3_object_update_world_matrix(o, true, true)
        gap = mesh_vertical_bounds(o)
      else
        gap = world.footprint_gap(n)
      end
      if rock then
        rocks = rocks + 1
        if world.rock_peak_clearance(cw.node3d_object(n)) < f(.05) then buried_rocks = buried_rocks + 1 end
      end
      if moved then cw.node3d_set_position(n, sx, sy, sz); cw.node3d_set_quaternion(n, qx, qy, qz, qw) end
      max_gap = max(max_gap, gap); props = props + 1
      if gap > f(.001) then unsupported = unsupported + 1 end
    end
  end
  local wt = cw.water_time(G.water)
  for i = 0, GOODS - 1 do
    local g = G.goods[i]
    if g.active then
      local o = cw.node3d_object(g.appearance[g.kind])
      cw.t3_object_update_world_matrix(o, true, true)
      local lo, hi = mesh_vertical_bounds(o)
      local water = cw.water_height_at(G.water, g.x, g.z, wt)
      cargo = cargo + 1
      if lo > f(water + f(.15)) or hi < water then floating = floating + 1 end
    end
  end
  for i = 0, SHIPS - 1 do
    local s = G.ships[i]
    if s.active and s.respawn == 0 then
      ships = ships + 1
      if not sim.hull_clear(s.x, s.z, s.yaw) then overlaps = overlaps + 1 end
    end
  end
  return fmt('{"props":%d,"unsupported":%d,"max_ground_gap":%.3f,"cargo":%d,"floating":%d,"ships":%d,"overlaps":%d,"control_bbox_gap":%.3f,"rocks":%d,"buried_rocks":%d}',
    props, unsupported, max_gap, cargo, floating, ships, overlaps, control_bbox_gap, rocks, buried_rocks)
end

local function cmd_hull_test()
  local map, cases, clear, blocked, escaped, spawn_clear = G.active_map, 0, true, 0, 0, true
  local dock_reverse = st.zeros(8, 0.0)
  local half = f(.5)
  for m = 0, 1 do
    G.active_map = m; world.build_map(); sim.reset_match(RACE, 0)
    for i = 0, SHIPS - 1 do
      local s = G.ships[i]
      spawn_clear = spawn_clear and sim.hull_clear(s.x, s.z, s.yaw)
    end
    for i = 0, CAPTAINS - 1 do
      local s, a = G.ships[i], sim.port_yaw(i)
      local cell = sim.nav_nearest(f(port_x(i) + f(cw.sin(a) * 9)), f(port_z(i) + f(cw.cos(a) * 9)))
      s.x = cell_x(cell) + 0.0; s.z = cell_z(cell) + 0.0
      s.yaw = cw.atan2(f(port_x(i) - s.x), f(port_z(i) - s.z)); s.speed = 0.0; s.respawn = 0
      if not sim.hull_clear(s.x, s.z, s.yaw) then
        clear = false
      else
        cases = cases + 1
        for _ = 1, 240 do sim.move_ship(i, 0.0, 1.0); clear = clear and sim.hull_clear(s.x, s.z, s.yaw) end
        if s.speed < half then blocked = blocked + 1 end
        local x, z = s.x, s.z
        for _ = 1, 120 do sim.move_ship(i, 0.0, -1.0); clear = clear and sim.hull_clear(s.x, s.z, s.yaw) end
        dock_reverse[m * 4 + i] = f(sqrt(sim.dist2(x, z, s.x, s.z)))
        if dock_reverse[m * 4 + i] > 1 then escaped = escaped + 1 end
      end
    end
    local map_data = m == 1 and sim.lagoon or sim.coast
    for k = 0, 2 do
      for j = 0, 3 do
        local count = map_data.N[k]
        local p = map_data.polygons[k][j * count // 4]
        local x, z = p[1], p[2]
        local tenth = f(.1)
        local gx = f(sim.coast_distance(f(x + tenth), z) - sim.coast_distance(f(x - tenth), z))
        local gz = f(sim.coast_distance(x, f(z + tenth)) - sim.coast_distance(x, f(z - tenth)))
        local len = f(sqrt(f(f(gx * gx) + f(gz * gz))))
        if len >= f(.001) then
          local s = G.ships[0]
          s.x = f(x - f(f(gx / len) * 6)); s.z = f(z - f(f(gz / len) * 6))
          s.yaw = cw.atan2(gx, gz); s.speed = 0.0; s.respawn = 0
          if sim.hull_clear(s.x, s.z, s.yaw) then
            cases = cases + 1
            for _ = 1, 240 do sim.move_ship(0, 0.0, 1.0); clear = clear and sim.hull_clear(s.x, s.z, s.yaw) end
            if s.speed < half then blocked = blocked + 1 end
            local bx, bz, byaw, bspeed = s.x, s.z, s.yaw, s.speed
            -- a turn into the shore must never sweep the stern through land
            for _ = 1, 90 do sim.move_ship(0, 1.0, 0.0); clear = clear and sim.hull_clear(s.x, s.z, s.yaw) end
            -- separately reverse out of the original bow-first contact
            s.x = bx; s.z = bz; s.yaw = byaw; s.speed = bspeed
            for _ = 1, 120 do sim.move_ship(0, 0.0, -1.0); clear = clear and sim.hull_clear(s.x, s.z, s.yaw) end
            if sim.dist2(s.x, s.z, bx, bz) > 1 then escaped = escaped + 1 end
          end
        end
      end
    end
  end
  rebuild(map, VOYAGE, 1)
  local d = dock_reverse
  return fmt('{"cases":%d,"no_penetration":%d,"blocked":%d,"reversed_clear":%d,"spawns_clear":%d,"dock_reverse":[%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f]}',
    cases, b(clear), blocked, escaped, b(spawn_clear), d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7])
end

-- the normal AI simulation advanced without rendering the frames between
local function cmd_simulate(n)
  local ticks = int(n, 1500); ticks = ticks < 1 and 1 or ticks > 21600 and 21600 or ticks
  sim.reset_match(RACE, 0)
  local out = { '{"checkpoints":[' }
  for t = 1, ticks do
    sim.fixed_update()
    if t % 1800 == 0 or t == ticks then
      local s = G.ships[0]
      out[#out + 1] = fmt('%s{"tick":%d,"bank":%d,"held":%d,"pos":[%.3f,%.3f],"waypoint":[%.3f,%.3f],"yaw":%.3f,"speed":%.3f,"shore":%.3f,"hp":%.0f}',
        t > 1800 and "," or "", G.tick, s.bank, sim.held_total(s), s.x, s.z, s.nav_x, s.nav_z, s.yaw, s.speed, sim.coast_distance(s.x, s.z), s.hp)
    end
  end
  local banked = 0
  for i = 0, CAPTAINS - 1 do banked = banked + G.ships[i].bank end
  out[#out + 1] = fmt('],"hash":%d,"winner":%d,"state":%d,"banked_all":%d,"goods":%d}', G.hash, G.winner, G.state, banked, G.goods_taken)
  return table.concat(out)
end

local function cmd_recovery_test()
  sim.reset_match(RACE, 15)
  local s = G.ships[0]
  local initial = s.protection == 0
  sim.damage_ship(0, 5, 999)
  local sunk = s.hp == 0 and s.respawn == 120
  for _ = 1, 120 do sim.move_ship(0, 0.0, 0.0) end
  local recovered = s.hp == 100 and s.respawn == 0 and s.protection == 240
  sim.damage_ship(0, 5, 28); sim.damage_ship(0, -1, 28)
  local protected = s.hp == 100
  for _ = 1, 239 do sim.move_ship(0, 0.0, 0.0) end
  sim.damage_ship(0, 5, 28)
  local duration = s.hp == 100 and s.protection == 1
  sim.move_ship(0, 0.0, 0.0); sim.damage_ship(0, 5, 28)
  local expired = s.hp == 72 and s.protection == 0
  sim.damage_ship(0, 5, 999)
  for _ = 1, 120 do sim.move_ship(0, 0.0, 0.0) end
  sim.fire_ship(0, 1); sim.damage_ship(0, 5, 28)
  local attack = s.protection == 0 and s.hp == 72 and G.shots_fired == 3
  sim.reset_match(VOYAGE, 1); sim.debug_update()
  return fmt('{"initial_unshielded":%d,"sunk":%d,"recovered":%d,"protected":%d,"duration":%d,"expired":%d,"firing_ends_protection":%d}',
    b(initial), b(sunk), b(recovered), b(protected), b(duration), b(expired), b(attack))
end

local function cmd_eruption_test()
  local map = G.active_map
  G.active_map = 0; world.build_map(); sim.reset_match(RACE, 15)
  sim.start_eruption()
  local safe = true
  local clear2 = f(f(9.2) * f(9.2))
  for k = 0, ROCKFALLS - 1 do
    for p = 0, CAPTAINS - 1 do
      safe = safe and sim.dist2(E.x[k], E.z[k], port_x(p), port_z(p)) > clear2
    end
  end
  for i = 0, SHIPS - 1 do G.ships[i].x = -40.0; G.ships[i].z = 20.0 end
  G.ships[0].x = E.x[0]; G.ships[0].z = E.z[0]
  G.ships[1].x = f(E.x[0] + f(3.3)); G.ships[1].z = E.z[0]
  for _ = 1, st.ERUPTION_WARNING - 1 do sim.step_eruption() end
  local warning = G.ships[0].hp == 100 and E.impacts == 0 and E.warning == 1
  sim.step_eruption()
  local damage = G.ships[0].hp == 72 and G.ships[1].hp == 100 and E.impacts == ROCKFALLS
  sim.step_eruption()
  local once = G.ships[0].hp == 72 and E.impacts == ROCKFALLS
  sim.reset_match(RACE, 15)
  local reset = E.warning == 0 and E.count == 0 and E.impacts == 0
  local escapes = 0
  for volley = 0, 1 do
    for zone = 0, ROCKFALLS - 1 do
      for heading = 0, 3 do
        sim.reset_match(RACE, 1); E.count = volley; sim.start_eruption()
        local s = G.ships[0]
        s.x = E.x[zone]; s.z = E.z[zone]; s.yaw = f(f(heading * PI) * f(.5)); s.speed = 0.0; s.ai_tick = 0
        for _ = 1, st.ERUPTION_WARNING do
          local turn, sail = sim.ai_input(0)
          sim.move_ship(0, turn, sail); sim.step_eruption()
        end
        if s.hp == 100 then escapes = escapes + 1 end
      end
    end
  end
  sim.reset_match(RACE, 15)
  G.active_map = 1; G.tick = 1080; sim.step_eruption()
  local lagoon = E.warning == 0 and E.count == 0
  rebuild(map, VOYAGE, 1)
  return fmt('{"harbors_safe":%d,"warning":%d,"damage_and_escape":%d,"single_impact":%d,"reset":%d,"lagoon_quiet":%d,"ai_escapes":%d,"ai_scenarios":24}',
    b(safe), b(warning), b(damage), b(once), b(reset), b(lagoon), escapes)
end

local function cmd_map(arg)
  rebuild(int(arg, 0) == 1 and 1 or 0, G.mode, G.joined ~= 0 and G.joined or 1)
  return fmt('{"map":%d}', G.active_map)
end

-- "bind <action> <bindings>" replaces an action's bindings (the text form, "pad:west, pad:north"): for checking that
-- a rebound action's prompt shows its new button
local function cmd_bind(action, ...)
  if not action or select("#", ...) < 1 then return nil, "bind <action> <bindings>" end
  local a = cw.action_find(action)
  if a < 0 then return nil, "no such action" end
  cw.action_clear_bindings(a)
  if not cw.action_bind_text(a, table.concat({ ... }, " ")) then return nil, "bad bindings" end
  return "ok"
end

function M.register()
  local c = cw.debug_command
  c("pirates_test_route", "Test reachable cargo selection from the stalled cove approach; resets match", cmd_route_test)
  c("pirates_placement", "Inspect rendered prop support, cargo water contact and hull clearance", cmd_placement)
  c("pirates_test_hull", "Check shore approach, rotation, reverse escape and spawn clearance on both maps; resets match", cmd_hull_test)
  c("pirates_stock", "pirates_stock <wood> <coin> <iron>: captain 0's stored cargo, for inspecting the harbor panel", cmd_stock)
  c("pirates_sink", "Sink ship 0..5 through normal damage rules for visual inspection", cmd_sink)
  c("pirates_hull", "pirates_hull <ship> <hull> [side]: set a ship's hull, for looking at how damage shows", cmd_hull)
  c("pirates_effects", "Read particle pool capacity, draw counts and active combat particles", cmd_effects)
  c("pirates_ai", "Inspect a ship's steering waypoint and shoreline clearance", cmd_ai)
  c("pirates_test_escape", "Check shoreline escape: first argument 1 starts live; second argument 1 selects P1 stop-and-turn case", cmd_escape_test)
  c("pirates_impact", "Fire a real broadside into sea (0), hull (1), or shore (2); resets match", cmd_impact)
  c("pirates_simulate", "Reset AI race and advance 1..21600 simulation ticks without intermediate rendering", cmd_simulate)
  c("pirates_test_recovery", "Check respawn protection, expiry and firing; resets match", cmd_recovery_test)
  c("pirates_test_eruption", "Test warning, damage, escape, harbor safety and map isolation; resets match", cmd_eruption_test)
  c("pirates_map", "Select map 0 volcanic / 1 lagoon; resets match", cmd_map)
  c("bind", "bind <action> <bindings>: replace an action's bindings", cmd_bind)
  c("pirates_test_wind", "pirates_test_wind [1: the nearer crate downwind]: speed by heading, the AI's choice of two crates against each one's measured time there and home, and harbor-to-harbor sailing; resets match", cmd_wind_test)
  c("pirates_test_voyage", "Test three voyage stages with 1..4 players; ends match", cmd_voyage_test)
  c("pirates_test_salvage", "Run sinking, respawn and restart regression; resets match", cmd_salvage_test)
  c("sw", "sw idle_stays|voyage_hunt|labels_stack|flat_shots|no_wind|wind_blind|still_plants <0|1>: test switches (an idle captain stays put; the patrol hunts a voyage captain from the start; ship labels drawn at their ships with nothing kept clear; balls skim the water; every heading sails at one speed; the AI blind to the wind; no wind on the plants)", cmd_sw)
  c("pirates_match", "pirates_match <0 voyage, 1 race, 2 teams> <1..4 humans>", cmd_match)
end
return M
