-- Pirates in Lua: pirates_bench <piece> [n], one piece of the game run n times against the clock. The C build has the
-- same request (../pirates-c/timed/bench.c), so a piece's cost an object can be read in both:
--   tick    the whole fixed_update (an AI race from its start)
--   ai      ai_input for the six ships (navigation every 15th call a ship, as in play)
--   nav     nav_waypoint alone: one route across the map
--   ships   move_ship for the six ships
--   shots   step_shots with all 48 balls in flight over open water
--   goods   step_goods (48 crates against four captains)
--   coast   coast_distance at 256 points
--   hash    debug_update
--   sync    sync_visuals (the frame's node moves: six ships, the crates, 48 balls)
local cw = cw
local st = require "state"
local G = st.G
local sim = require "sim"
local world = require "world"
local f = math.fround
local SHIPS, SHOTS, GOODS, GOOD_SPAWNS = st.SHIPS, st.SHOTS, st.GOODS, st.GOOD_SPAWNS
local M = {}

local function shots_arm()
  for i = 0, SHOTS - 1 do
    local b = G.shots[i]
    b.active = true; b.owner = 5; b.life = st.SHOT_LIFE; b.aimed = false
    b.x = f(-41.0 + (i % 8) * 0.5); b.z = f(-20.5 + (i // 8) * 0.5); b.vx = 0.0; b.vz = 0.0
  end
end

local function cmd_bench(what, n)
  what = what or "tick"
  n = math.tointeger(tonumber(n or 1000) // 1)
  local objects = 1
  if not n or n < 1 or n > 1000000 then return nil, "pirates_bench <piece> [n 1..1000000]" end
  sim.reset_match(st.RACE, 0)
  local clock = cw.clock
  local t0, t1 = 0.0, 0.0
  if what == "tick" then
    t0 = clock()
    for _ = 1, n do sim.fixed_update() end
    t1 = clock()
  elseif what == "ai" then
    objects = SHIPS
    t0 = clock()
    for _ = 1, n do for i = 0, SHIPS - 1 do sim.ai_input(i) end end
    t1 = clock()
  elseif what == "nav" then
    local s, tx, tz = G.ships[0], st.MAP_PORT_X[G.active_map][1] + 0.0, st.MAP_PORT_Z[G.active_map][1] + 0.0
    t0 = clock()
    for _ = 1, n do sim.nav_waypoint(s, tx, tz) end
    t1 = clock()
  elseif what == "ships" then
    objects = SHIPS
    local turn = f(0.3)
    t0 = clock()
    for _ = 1, n do for i = 0, SHIPS - 1 do sim.move_ship(i, turn, 1.0) end end
    t1 = clock()
  elseif what == "shots" then
    objects = SHOTS
    for _ = 1, n do
      shots_arm()
      local a = clock()
      sim.step_shots()
      t1 = t1 + (clock() - a)
    end
  elseif what == "goods" then
    objects = GOODS
    t0 = clock()
    for _ = 1, n do sim.step_goods() end
    t1 = clock()
  elseif what == "coast" then
    objects = 256
    local sum, cd = 0.0, sim.coast_distance
    t0 = clock()
    for _ = 1, n do
      for i = 0, 255 do sum = f(sum + cd(f(-40.0 + (i % 16) * 5.0), f(-20.0 + (i // 16) * 2.5))) end
    end
    t1 = clock()
    if sum == 12345.0 then cw.info(tostring(sum)) end
  elseif what == "hash" then
    t0 = clock()
    for _ = 1, n do sim.debug_update() end
    t1 = clock()
  elseif what == "sync" then
    shots_arm()
    objects = SHIPS + GOOD_SPAWNS + SHOTS
    t0 = clock()
    for _ = 1, n do world.sync_visuals() end
    t1 = clock()
  else
    return nil, "pieces: tick ai nav ships shots goods coast hash sync"
  end
  local us = (t1 - t0) * 1e6
  local hash = G.hash
  sim.reset_match(st.RACE, 0); sim.debug_update()
  return string.format('{"piece":"%s","n":%d,"objects":%d,"us":%.1f,"ns_per_object":%.1f,"hash":%d,"tick":%d}', what, n, objects, us, us * 1e3 / (n * objects), hash, G.tick)
end

function M.register()
  cw.debug_command("pirates_bench", "pirates_bench <tick|ai|nav|ships|shots|goods|coast|hash|sync> [n]: time one piece of the game; resets the match", cmd_bench)
end
return M
