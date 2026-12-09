-- Pirates in Lua: the map's geometry, the wind and the navigation grid (../pirates-c/src/main.c: wind_to to
-- wind_factor, coast_distance to nav_waypoint). The simulation's floor: sim.lua re-exports everything here.
--
-- Every float is rounded as C holds it: f() after each operation the C does in float, constants rounded once
-- here. What is worked out once instead of at every call (a shoreline segment's direction and squared length,
-- a harbor's sine and cosine, the list of open cells) is the same number the C works out each time.
local cw = cw
local st = require "state"
local G = st.G
local coast, lagoon = require "coast", require "lagoon"
local f, sqrt = math.fround, math.sqrt
local cw_sin, cw_cos, cw_atan2 = cw.sin, cw.cos, cw.atan2

local CAPTAINS = st.CAPTAINS
local NAV_W, NAV_X_ORIGIN, NAV_H, NAV_N = st.NAV_W, st.NAV_X_ORIGIN, st.NAV_H, st.NAV_N

local M = {}

-- float constants
local F_2_3, F_M0_8 = f(2.3), f(-0.8)
local F_1_15, F_0_15, F_0_3 = f(1.15), f(0.15), f(0.3)
local F_M1E6, F_1E9, F_1E30 = f(-1e6), f(1e9), f(1e30)
local F_0_2 = f(0.2)
local F_3_3, F_1_5, F_2_2, F_1_2, F_2_8 = f(3.3), f(1.5), f(2.2), f(1.2), f(2.8)
local F_3_8, F_M3_8, F_M1_15 = f(3.8), f(-3.8), f(-1.15)
local F_SQRT2 = f(1.41421356)

-- the harbors of both maps as floats (state.lua's tables hold integers)
local PORT_X, PORT_Z = { [0] = {}, {} }, { [0] = {}, {} }
for m = 0, 1 do
  for i = 0, CAPTAINS - 1 do
    PORT_X[m][i] = st.MAP_PORT_X[m][i] + 0.0
    PORT_Z[m][i] = st.MAP_PORT_Z[m][i] + 0.0
  end
end
M.PORT_X, M.PORT_Z = PORT_X, PORT_Z -- [map][captain]
M.coast, M.lagoon = coast, lagoon

local function clampf(x, lo, hi) return x < lo and lo or x > hi and hi or x end
local function dist2(ax, az, bx, bz)
  local x, z = f(ax - bx), f(az - bz)
  return f(f(x * x) + f(z * z))
end
M.clampf, M.dist2 = clampf, dist2

function M.map_height(x, z)
  if G.active_map ~= 0 then return lagoon.height(x, z) end
  return coast.height(x, z)
end

-- The wind blows the same way all match (toward this heading, radians, the ships' yaw convention): from the north
-- east on the Gilded Shoals, from the south west in Palm Lagoon
local function wind_to() return G.active_map ~= 0 and F_2_3 or F_M0_8 end
-- Points of sail: a ship running before the wind makes its full speed, one with the wind on its beam a little more
-- (the fastest point), and one beating into it barely seven tenths.
local function wind_factor(heading)
  if G.sw_no_wind ~= 0 then return 1.0 end
  local c = cw_cos(f(heading - wind_to()))
  return f(f(F_1_15 + f(F_0_15 * c)) - f(f(F_0_3 * c) * c))
end
M.wind_to, M.wind_factor = wind_to, wind_factor

-- The shorelines as segments, six numbers each: a's x and z, the step to b (dx, dz), its squared length and b's z
local SEG, SEG_N = { [0] = {}, {} }, { [0] = {}, {} }
for m = 0, 1 do
  local map = m == 0 and coast or lagoon
  for k = 0, 2 do
    local p, count, seg = map.polygons[k], map.N[k], {}
    for i = 0, count - 1 do
      local j = (i + 1) % count
      local ax, az, bx, bz = p[i][1], p[i][2], p[j][1], p[j][2]
      local dx, dz = f(bx - ax), f(bz - az)
      local o = i * 6
      seg[o + 1], seg[o + 2], seg[o + 3], seg[o + 4], seg[o + 5], seg[o + 6] = ax, az, dx, dz, f(f(dx * dx) + f(dz * dz)), bz
    end
    SEG[m][k + 1], SEG_N[m][k + 1] = seg, count * 6
  end
end

-- How far inland a point is (m): positive on an island, negative at sea, by the nearest of the three shorelines
local function coast_distance(x, z)
  local best = F_M1E6
  local segs, counts = SEG[G.active_map], SEG_N[G.active_map]
  for k = 1, 3 do
    local inside, d2 = false, F_1E9
    local seg = segs[k]
    for o = 1, counts[k], 6 do
      local ax, az, dx, dz = seg[o], seg[o + 1], seg[o + 2], seg[o + 3]
      local zr = f(z - az)
      local t = f(f(f(f(x - ax) * dx) + f(zr * dz)) / seg[o + 4])
      t = t < 0 and 0.0 or t > 1 and 1.0 or t
      local ex, ez = f(x - f(ax + f(t * dx))), f(z - f(az + f(t * dz)))
      local d = f(f(ex * ex) + f(ez * ez))
      if d < d2 then d2 = d end
      if (az > z) ~= (seg[o + 5] > z) and x < f(f(f(dx * zr) / dz) + ax) then inside = not inside end
    end
    local d = f(sqrt(d2))
    if not inside then d = -d end
    if d > best then best = d end
  end
  return best
end
M.coast_distance = coast_distance

-- The same answer without the walk, where it is plain: coast_distance at the whole metres of the map is kept
-- (LATTICE, filled by navigation_init for the map it is on), and the distance to the shore changes by no more than
-- the distance moved, so a point's value lies within its distance to the nearest kept one of that one's value. When
-- that settles a comparison (by more than a centimetre, far beyond the rounding of the walk) the walk is skipped;
-- otherwise the walk decides. So these are coast_distance(x, z) < limit and coast_distance(x, z) > limit exactly.
local LATTICE = { [0] = {}, {} }
local lattice_ready = { [0] = false, false }
local floor = math.floor
local function coast_less(x, z, limit)
  local m = G.active_map
  if lattice_ready[m] then
    local gx, gz = floor(x + 43.5), floor(z + 22.5)
    if gx >= 0 and gx < NAV_W and gz >= 0 and gz < NAV_H then
      local c, dx, dz = LATTICE[m][gz * NAV_W + gx], x - (gx - NAV_X_ORIGIN), z - (gz - 22)
      local r = sqrt(dx * dx + dz * dz) + 0.01
      if c + r < limit then return true end
      if c - r >= limit then return false end
    end
  end
  return coast_distance(x, z) < limit
end
local function coast_more(x, z, limit)
  local m = G.active_map
  if lattice_ready[m] then
    local gx, gz = floor(x + 43.5), floor(z + 22.5)
    if gx >= 0 and gx < NAV_W and gz >= 0 and gz < NAV_H then
      local c, dx, dz = LATTICE[m][gz * NAV_W + gx], x - (gx - NAV_X_ORIGIN), z - (gz - 22)
      local r = sqrt(dx * dx + dz * dz) + 0.01
      if c - r > limit then return true end
      if c + r <= limit then return false end
    end
  end
  return coast_distance(x, z) > limit
end
M.coast_less, M.coast_more = coast_less, coast_more

-- Harbor models share a quay and a pier extending 4.96 m seaward.
-- Use the same transform for rendering, navigation and hull collision.
local port_angles = { [0] = 0.0, 0.0, 0.0, 0.0 }
local port_sin, port_cos = { [0] = 0.0, 0.0, 0.0, 0.0 }, { [0] = 1.0, 1.0, 1.0, 1.0 }
local PX, PZ = PORT_X[0], PORT_Z[0] -- the active map's harbors (prepare_ports follows the map)
function M.port_yaw(i) return port_angles[i] end
function M.prepare_ports()
  PX, PZ = PORT_X[G.active_map], PORT_Z[G.active_map]
  for i = 0, CAPTAINS - 1 do
    local x, z = PX[i], PZ[i]
    local a = cw_atan2(f(coast_distance(f(x - F_0_2), z) - coast_distance(f(x + F_0_2), z)),
      f(coast_distance(x, f(z - F_0_2)) - coast_distance(x, f(z + F_0_2))))
    port_angles[i], port_sin[i], port_cos[i] = a, cw_sin(a), cw_cos(a)
  end
end
-- the square of the distance to a harbor's anchorage, 4 m off its pier
function M.harbor_distance2(i, x, z)
  local dx, dz = f(x - f(PX[i] + f(port_sin[i] * 4))), f(z - f(PZ[i] + f(port_cos[i] * 4)))
  return f(f(dx * dx) + f(dz * dz))
end
-- the anchorage itself: x, z
function M.harbor_point(i)
  return f(PX[i] + f(port_sin[i] * 4)), f(PZ[i] + f(port_cos[i] * 4))
end
local function docks_clear(x, z, radius)
  local r2 = f(radius * radius)
  for i = 0, CAPTAINS - 1 do
    local dx, dz = f(x - PX[i]), f(z - PZ[i])
    if f(f(dx * dx) + f(dz * dz)) <= 144 then
      local ca, sa = port_cos[i], port_sin[i]
      local u, v = f(f(dx * ca) - f(dz * sa)), f(f(dx * sa) + f(dz * ca))
      if u < 0 then u = -u end
      -- Quay, including shore buildings; then pier, piles and mooring caps.
      local vq, vp = f(v + F_1_5), f(v - F_2_8)
      if vq < 0 then vq = -vq end
      if vp < 0 then vp = -vp end
      local qx, qz, px, pz = f(u - F_3_3), f(vq - F_2_2), f(u - F_1_2), f(vp - F_2_2)
      if qx < 0 then qx = 0.0 end
      if qz < 0 then qz = 0.0 end
      if px < 0 then px = 0.0 end
      if pz < 0 then pz = 0.0 end
      if f(f(qx * qx) + f(qz * qz)) < r2 or f(f(px * px) + f(pz * pz)) < r2 then return false end
    end
  end
  return true
end
M.docks_clear = docks_clear

-- Five overlapping waterline discs follow the asymmetric imported hull:
-- stern -3.6 m, bow +2.4 m, beam about 2.2 m. Sails and bowsprit overhang
-- are deliberately excluded. Broad-phase avoids five polygon walks at sea.
local ALONG = {}
for j = 0, 4 do ALONG[j + 1] = f(f(-2.5) + f(j * f(0.95))) end
local function hull_clear(x, z, yaw)
  if coast_less(x, z, F_M3_8) and docks_clear(x, z, F_3_8) then return true end
  local sy, cy = cw_sin(yaw), cw_cos(yaw)
  for j = 1, 5 do
    local along = ALONG[j]
    local px, pz = f(x + f(sy * along)), f(z + f(cy * along))
    if coast_more(px, pz, F_M1_15) or not docks_clear(px, pz, F_1_15) then return false end
  end
  return true
end
M.hull_clear = hull_clear

-- The navigation grid: one cell a metre, open where a whole hull has room. nav_open[cell] is 1 or 0 as in C,
-- nav_region[cell] the number (from 1) of the water a ship can sail to from there (0: closed); cells count from 0,
-- cell = z * NAV_W + x, and the cell's place is (x - NAV_X_ORIGIN, z - 22).
local nav_open, nav_region = {}, {}
local open_cell, open_x, open_z, open_n = {}, {}, {}, 0 -- the open cells in cell order, with their places
local queue = {}
for i = 0, NAV_N - 1 do nav_open[i] = 0; nav_region[i] = 0 end
M.nav_open, M.nav_region = nav_open, nav_region
function M.navigation_init()
  open_n = 0
  local lattice = LATTICE[G.active_map]
  for z = 0, NAV_H - 1 do
    for x = 0, NAV_W - 1 do
      local wx, wz = x - NAV_X_ORIGIN + 0.0, z - 22 + 0.0
      local shore = coast_distance(wx, wz)
      lattice[z * NAV_W + x] = shore
      local open = x > 0 and x < NAV_W - 1 and z > 0 and z < NAV_H - 1 and shore < F_M3_8 and docks_clear(wx, wz, F_3_8)
      nav_open[z * NAV_W + x] = open and 1 or 0
      if open then
        open_n = open_n + 1
        open_cell[open_n], open_x[open_n], open_z[open_n] = z * NAV_W + x, wx, wz
      end
    end
  end
  lattice_ready[G.active_map] = true
  -- Match the pathfinder's diagonal clearance exactly. A nearby pickup
  -- across a closed headland must not trap a bot in a futile route.
  for i = 0, NAV_N - 1 do nav_region[i] = 0 end
  local region = 0
  for seed = 0, NAV_N - 1 do
    if nav_open[seed] ~= 0 and nav_region[seed] == 0 then
      local head, tail = 0, 1
      queue[0] = seed; region = region + 1; nav_region[seed] = region
      while head < tail do
        local cur = queue[head]; head = head + 1
        local x, z = cur % NAV_W, cur // NAV_W
        for dz = -1, 1 do
          for dx = -1, 1 do
            local xx, zz = x + dx, z + dz
            if (dx ~= 0 or dz ~= 0) and xx >= 0 and xx < NAV_W and zz >= 0 and zz < NAV_H then
              local n = zz * NAV_W + xx
              if nav_open[n] ~= 0 and nav_region[n] == 0
                and not (dx ~= 0 and dz ~= 0 and (nav_open[z * NAV_W + xx] == 0 or nav_open[zz * NAV_W + x] == 0)) then
                nav_region[n] = region; queue[tail] = n; tail = tail + 1
              end
            end
          end
        end
      end
    end
  end
end
-- the open cell nearest a point (the first of equals, in cell order; 0 when the grid has none). A point well inside
-- an open cell's own square metre has that cell (no other is within two centimetres of as near); the rest are
-- looked for among them all, as C does
local function nav_nearest(x, z)
  local gx, gz = floor(x + 43.5), floor(z + 22.5)
  if gx >= 0 and gx < NAV_W and gz >= 0 and gz < NAV_H and nav_open[gz * NAV_W + gx] ~= 0 then
    local dx, dz = x - (gx - NAV_X_ORIGIN), z - (gz - 22)
    if dx > -0.49 and dx < 0.49 and dz > -0.49 and dz < 0.49 then return gz * NAV_W + gx end
  end
  local best, node = F_1E9, 0
  for i = 1, open_n do
    local dx, dz = f(x - open_x[i]), f(z - open_z[i])
    local d = f(f(dx * dx) + f(dz * dz))
    if d < best then best = d; node = open_cell[i] end
  end
  return node
end
M.nav_nearest = nav_nearest

-- The route is the quickest by sailing time, not the shortest: each step of the grid costs its length over the speed
-- the wind gives that heading (wind_factor), so a captain goes round an island on the side where the wind is on its
-- beam rather than the side where it must beat (Dijkstra from the goal back to the ship). sw wind_blind 1: every
-- step costs its length, the old breadth-first route. Sets the ship's nav_x, nav_z: three cells along the route.
local nxt, heap, cost, done, step = {}, {}, {}, {}, {}
local heap_n = 0
for i = 0, NAV_N - 1 do nxt[i] = -1; cost[i] = F_1E30; done[i] = false end
for i = 0, NAV_N * 8 do heap[i] = 0 end
for i = 0, 8 do step[i] = 0.0 end
local function heap_push(v)
  local k = heap_n
  heap_n = k + 1
  heap[k] = v
  while k > 0 do
    local p = (k - 1) // 2
    local a, b = heap[k], heap[p]
    local ca, cb = cost[a], cost[b]
    if not (ca < cb or (ca == cb and a < b)) then break end
    heap[k] = b; heap[p] = a
    k = p
  end
end
function M.nav_waypoint(s, tx, tz)
  local blind = G.sw_wind_blind == 1 or G.sw_wind_blind == 2
  for dz = -1, 1 do
    for dx = -1, 1 do
      local len = (dx ~= 0 and dz ~= 0) and F_SQRT2 or 1.0
      -- the ship sails from the cell (x+dx, z+dz) to (x, z): its heading is the step reversed
      step[(dz + 1) * 3 + dx + 1] = blind and len or f(len / wind_factor(cw_atan2(-dx + 0.0, -dz + 0.0)))
    end
  end
  local start, goal = nav_nearest(s.x, s.z), nav_nearest(tx, tz)
  for i = 0, NAV_N - 1 do nxt[i] = -1; cost[i] = F_1E30; done[i] = false end
  heap_n = 0
  cost[goal] = 0.0; nxt[goal] = goal; heap_push(goal)
  while heap_n > 0 and not done[start] do
    local cur = heap[0]
    heap_n = heap_n - 1
    heap[0] = heap[heap_n]
    local k = 0
    while true do
      local l, m = 2 * k + 1, k
      local r = l + 1
      if l < heap_n then
        local a, b = heap[l], heap[m]
        local ca, cb = cost[a], cost[b]
        if ca < cb or (ca == cb and a < b) then m = l end
      end
      if r < heap_n then
        local a, b = heap[r], heap[m]
        local ca, cb = cost[a], cost[b]
        if ca < cb or (ca == cb and a < b) then m = r end
      end
      if m == k then break end
      heap[k], heap[m] = heap[m], heap[k]
      k = m
    end
    if not done[cur] then
      done[cur] = true
      local x, z = cur % NAV_W, cur // NAV_W
      local base = cost[cur]
      for dz = -1, 1 do
        for dx = -1, 1 do
          local xx, zz = x + dx, z + dz
          if (dx ~= 0 or dz ~= 0) and xx >= 0 and xx < NAV_W and zz >= 0 and zz < NAV_H then
            local n = zz * NAV_W + xx
            if nav_open[n] ~= 0 and not done[n]
              and not (dx ~= 0 and dz ~= 0 and (nav_open[z * NAV_W + xx] == 0 or nav_open[zz * NAV_W + x] == 0)) then
              local c = f(base + step[(dz + 1) * 3 + dx + 1])
              if c < cost[n] and heap_n < NAV_N * 8 then cost[n] = c; nxt[n] = cur; heap_push(n) end
            end
          end
        end
      end
    end
  end
  local n = start
  for _ = 1, 3 do
    if n == goal or nxt[n] < 0 then break end
    n = nxt[n]
  end
  s.nav_x = n % NAV_W - NAV_X_ORIGIN + 0.0; s.nav_z = n // NAV_W - 22 + 0.0
end

return M
