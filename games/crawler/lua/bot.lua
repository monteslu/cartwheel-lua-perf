-- Crawler in Lua: bot.c, the bots of the autopilot carts. A bot walks the maze by tile distances (a breadth-first
-- field from its goal, round the walls), and picks its goal each half second: food when it is low, the exit when the
-- way is open, else a key, else a door it can open (keys in hand); things on the floor near its way; the spawners
-- in sight. It shoots what it sees (standing, as the controls make everyone do), fights what touches it and uses a
-- potion on a crowd. Deterministic: its memory is per player and fed by the sim.
--
--   bot.input(S, i, inp)    crawler_bot: fills inp (a table of state.lua's input layout) for player i
--   bot.goal(i) -> kind, x, y   crawler_bot_goal
--
-- WHERE IT DEPARTS FROM THE C (none changes what a bot does):
--   * C's static memory B[MAXP] and its scratch arrays (the queues, REACH) are tables of this module, made once;
--     memset of a bot's memory is mem_zero.
--   * CONSIDER (a macro) is a local function that returns the new best.
local st = require "state"
local maze = require "maze"
local sim = require "sim"

local f, sqrt, abs = math.fround, math.sqrt, math.abs
local mz_wx, mz_wz, mz_tx, mz_ty, mz_in = maze.wx, maze.wz, maze.tx, maze.ty, maze.in_
local sim_solid, sim_wall_at, player_leads = sim.solid, sim.wall_at, sim.player_leads

local MAXP, MAXE, MAXG, MZ_MAX = st.MAXP, st.MAXE, st.MAXG, st.MZ_MAX
local VIEW_HW, VIEW_HH, TETHER_HW, TETHER_HH = st.VIEW_HW, st.VIEW_HH, st.TETHER_HW, st.TETHER_HH
local ST_PLAY, T_DOOR, T_BREAK = st.ST_PLAY, st.T_DOOR, st.T_BREAK
local IT_KEY, IT_POTION, IT_ROAST, IT_PLATE, IT_CHEST_TRAP = st.IT_KEY, st.IT_POTION, st.IT_ROAST, st.IT_PLATE, st.IT_CHEST_TRAP
local EK_DREAD, CL_BRUTE, CH_FIREBOMBS = st.EK_DREAD, st.CL_BRUTE, st.CH_FIREBOMBS
local NCELL = MZ_MAX * MZ_MAX

local G_NONE, G_EXIT, G_KEY, G_DOOR, G_FOOD, G_ITEM, G_TEAM, G_SPAWNER = 0, 1, 2, 3, 4, 5, 6, 7

local F_TW08, F_TH08 = f(TETHER_HW * f(0.8)), f(TETHER_HH * f(0.8))
local F_TW11, F_TH11 = f(TETHER_HW * f(1.1)), f(TETHER_HH * f(1.1))
local F_0_05, F_1_4, F_0_93 = f(0.05), f(1.4), f(0.93)

local M = {}

local B = {}
local function mem_zero(m)
  m.goal_x, m.goal_y, m.goal_kind, m.replan, m.stuck, m.last_tx, m.last_ty, m.idle, m.wander, m.floor, m.floor_tick = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
  local dist = m.dist
  for i = 0, NCELL - 1 do dist[i] = 0 end
  m.have = false
end
for i = 0, MAXP - 1 do B[i] = { dist = {} }; mem_zero(B[i]) end

local DX4 = { [0] = 1, -1, 0, 0 }
local DY4 = { [0] = 0, 0, 1, -1 }
local DX8 = { [0] = 1, -1, 0, 0, 1, 1, -1, -1 }
local DY8 = { [0] = 0, 0, 1, -1, 1, -1, 1, -1 }

-- a tile a bot walks: open, and not a teleporter pad (it would carry the team off its way)
local function passable(s, x, y)
  local m = s.m
  if not mz_in(m, x, y) or sim_solid(s, x, y) then return false end
  local tele = m.tele
  for k = 0, m.ntele - 1 do
    if tele[k][0] == x and tele[k][1] == y then return false end
  end
  return true
end

local q = {}
for i = 0, NCELL - 1 do q[i] = 0 end
-- tile distances from (gx, gy) over the tiles a bot walks into d (stride: the floor's width, as C's)
local function bfs(s, d, gx, gy)
  local W = s.m.w
  local qh, qt = 0, 0
  d[gy * W + gx] = 0; q[qt] = gy * W + gx; qt = qt + 1
  while qh < qt do
    local c = q[qh]
    qh = qh + 1
    local x, y = c % W, c // W
    for k = 0, 3 do
      local nx, ny = x + DX4[k], y + DY4[k]
      if passable(s, nx, ny) and d[ny * W + nx] == 0xffff then
        d[ny * W + nx] = d[c] + 1
        q[qt] = ny * W + nx; qt = qt + 1
      end
    end
  end
end
-- tile distances from (gx, gy) to everywhere a bot can walk (the goal itself may be solid: a door, a spawner)
local function field(s, m, gx, gy)
  local d = m.dist
  for i = 0, NCELL - 1 do d[i] = 0xffff end
  bfs(s, d, gx, gy)
end

-- the reach of a player: tile steps from it to everywhere (for choosing goals)
local REACH = {}
for i = 0, NCELL - 1 do REACH[i] = 0xffff end
local function reach_from(s, x0, y0)
  for i = 0, NCELL - 1 do REACH[i] = 0xffff end
  if not mz_in(s.m, x0, y0) then return end
  bfs(s, REACH, x0, y0)
end
-- steps to a tile next to (x, y) (for a solid goal: a door, a spawner)
local function reach_next_to(s, x, y)
  local best = 0xffff
  local m = s.m
  for d = 0, 3 do
    local nx, ny = x + DX4[d], y + DY4[d]
    if mz_in(m, nx, ny) and REACH[ny * m.w + nx] < best then best = REACH[ny * m.w + nx] end
  end
  return best
end

-- who leads: the first living player holding a key (only they can open a door), else the first living one
local function bot_leader(s)
  local sp = s.p
  for k = 0, MAXP - 1 do
    local p = sp[k]
    if p.active and not p.down and p.keys > 0 then return k end
  end
  for k = 0, MAXP - 1 do
    local p = sp[k]
    if p.active and not p.down then return k end
  end
  return -1
end

-- the choice in progress (C's locals of choose that CONSIDER writes)
local best_kind, bx, by, bd = G_NONE, 0, 0, 0xffff
local function consider(k, x, y, d)
  if d < bd then bd = d; best_kind = k; bx = x; by = y end
end

local function choose(s, i, m)
  local p = s.p[i]
  local mz = s.m
  local W = mz.w
  local tx, ty = mz_tx(mz, p.x), mz_ty(mz, p.y)
  reach_from(s, tx, ty)
  best_kind, bx, by, bd = G_NONE, tx, ty, 0xffff
  -- the exit when the way is open (the main one)
  local exit_d, ex, ey = 0xffff, 0, 0
  for k = 0, mz.nexit - 1 do
    local e = mz.exit[k]
    if e[2] == 1 then
      local d = REACH[e[1] * W + e[0]]
      if d < exit_d then exit_d = d; ex = e[0]; ey = e[1] end
    end
  end
  -- food when low; things on the floor near; keys
  local key_d, kx, ky, food_d, fx, fy, item_d, ix, iy = 0xffff, 0, 0, 0xffff, 0, 0, 0xffff, 0, 0
  local sg = s.g
  for k = 0, MAXG - 1 do
    local g = sg[k]
    if g.alive then
      local gx, gy = mz_tx(mz, g.x), mz_ty(mz, g.y)
      if mz_in(mz, gx, gy) then
        local d = REACH[gy * W + gx]
        if d ~= 0xffff and not (g.kind ~= IT_KEY and (abs(f(g.x - s.cam_x)) > F_TW08 or abs(f(g.y - s.cam_y)) > F_TH08)) then -- only what the team's screen holds
          if g.kind == IT_KEY and p.keys < 9 and d < key_d then key_d = d; kx = gx; ky = gy
          elseif g.kind >= IT_ROAST and g.kind <= IT_PLATE and d < food_d then food_d = d; fx = gx; fy = gy
          elseif g.kind == IT_POTION and p.potions < 2 and d < 16 and d < item_d then item_d = d // 3; ix = gx; iy = gy -- a potion is worth a detour
          elseif g.kind ~= IT_CHEST_TRAP and g.kind ~= IT_KEY and d < item_d then item_d = d; ix = gx; iy = gy end
        end
      end
    end
  end
  if p.hp < 400 and food_d < 40 then consider(G_FOOD, fx, fy, 0) end
  -- a spawner close by comes first: the stream stops with it (the way a player plays it)
  for k = 0, s.nsp - 1 do
    local sp = s.sp[k]
    if sp.alive then
      local d = reach_next_to(s, sp.tx, sp.ty)
      if d <= 10 then consider(G_SPAWNER, sp.tx, sp.ty, d) end
    end
  end
  local t = s.t
  if exit_d < 0xffff then
    consider(G_EXIT, ex, ey, exit_d + 8)
    if item_d < 6 then consider(G_ITEM, ix, iy, item_d) end -- a short way off the path: take it
    if key_d < 8 then consider(G_KEY, kx, ky, key_d) end
  else
    -- the way is shut: a door if a key is in hand, else the nearest key; doors first that lead somewhere new
    if p.keys > 0 then
      for y = 0, mz.h - 1 do
        for x = 0, mz.w - 1 do
          if t[y * MZ_MAX + x] == T_DOOR then
            local d = reach_next_to(s, x, y)
            if d < 0xffff then consider(G_DOOR, x, y, d) end
          end
        end
      end
    end
    if key_d < 0xffff then consider(G_KEY, kx, ky, p.keys > 0 and key_d + 6 or key_d) end
    if best_kind == G_NONE then -- nothing to do: breakable walls and trap plates, then items, then wander the reach
      for y = 0, mz.h - 1 do
        for x = 0, mz.w - 1 do
          if t[y * MZ_MAX + x] == T_BREAK then
            local d = reach_next_to(s, x, y)
            if d < 0xffff then consider(G_SPAWNER, x, y, d + 4) end
          end
        end
      end
      for k = 0, mz.ntrap - 1 do
        local tr = mz.trap[k]
        if tr[2] ~= 0 then
          local d = REACH[tr[1] * W + tr[0]]
          if d < 0xffff then consider(G_ITEM, tr[0], tr[1], d) end
        end
      end
      if item_d < 0xffff then consider(G_ITEM, ix, iy, item_d + 10) end
    end
  end
  if best_kind == G_NONE then -- the spawners in reach (they may block the way)
    for k = 0, s.nsp - 1 do
      local sp = s.sp[k]
      if sp.alive then
        local d = reach_next_to(s, sp.tx, sp.ty)
        if d < 0xffff then consider(G_SPAWNER, sp.tx, sp.ty, d) end
      end
    end
  end
  if best_kind == G_NONE then -- wander to the farthest reached tile
    local far = 0
    for k = 0, W * mz.h - 1 do
      local r = REACH[k]
      if r ~= 0xffff and r > far and (k * 7 + m.wander) % 5 == 0 then far = r; bx = k % W; by = k // W; best_kind = G_ITEM end
    end
  end
  -- the team moves together: a bot that is not the first living one follows the leader's goal (the screen holds them
  -- together, so two bots pulling two ways would hold each other still), unless it is low on health
  local leader = bot_leader(s)
  if leader >= 0 and leader ~= i and B[leader].have and best_kind ~= G_FOOD and B[leader].goal_kind ~= G_NONE then
    local LB = B[leader]
    local lx, ly, lk = LB.goal_x, LB.goal_y, LB.goal_kind
    local solid_goal = lk == G_DOOR or lk == G_SPAWNER
    local d = solid_goal and reach_next_to(s, lx, ly) or REACH[ly * W + lx]
    if d < 0xffff then bx = lx; by = ly; best_kind = lk end
    -- far behind the leader: its footsteps first (the way to the goal may lead off from the team)
    local L = s.p[leader]
    local ltx, lty = mz_tx(mz, L.x), mz_ty(mz, L.y)
    local dx, dy = f(L.x - p.x), f(L.y - p.y)
    if f(f(dx * dx) + f(dy * dy)) > 25 and mz_in(mz, ltx, lty) and REACH[lty * W + ltx] < 0xffff then bx = ltx; by = lty; best_kind = G_TEAM end
  end
  m.goal_x = bx; m.goal_y = by; m.goal_kind = best_kind
  field(s, m, bx, by)
  m.have = true
end

function M.input(s, i, inp)
  local p = s.p[i]
  local m = B[i]
  inp.mx = 0.0; inp.my = 0.0; inp.fire = false; inp.magic = false; inp.magic_held = false; inp.join = false
  if s.tick <= 1 or m.floor ~= s.floor or m.floor_tick > s.floor_ticks then mem_zero(m); m.floor = s.floor end
  m.floor_tick = s.floor_ticks
  if p.down then inp.join = true; return end
  if s.state ~= ST_PLAY then return end
  local mz = s.m
  local tx, ty = mz_tx(mz, p.x), mz_ty(mz, p.y)
  m.replan = m.replan - 1
  if m.replan <= 0 or not m.have then choose(s, i, m); m.replan = 30 end
  -- stuck on one tile too long: wander a while
  if tx == m.last_tx and ty == m.last_ty then m.stuck = m.stuck + 1
  else m.stuck = 0; m.last_tx = tx; m.last_ty = ty end
  if m.stuck > 240 then m.wander = m.wander + 1; m.stuck = 0; m.replan = 0 end
  -- the step: toward the neighbour tile nearest the goal
  local mx, my = 0.0, 0.0
  do
    local W = mz.w
    local dist = m.dist
    local best = mz_in(mz, tx, ty) and dist[ty * W + tx] or 0xffff
    local nx, ny = tx, ty
    for d = 0, 7 do
      local ax, ay = tx + DX8[d], ty + DY8[d]
      if mz_in(mz, ax, ay) and not (d >= 4 and (not passable(s, tx + DX8[d], ty) or not passable(s, tx, ty + DY8[d]))) then
        local dd = dist[ay * W + ax]
        if ax == m.goal_x and ay == m.goal_y then dd = 0 end
        if dd < best then best = dd; nx = ax; ny = ay end
      end
    end
    local gx, gy = mz_wx(mz, nx), mz_wz(mz, ny)
    if nx == tx and ny == ty then gx = mz_wx(mz, m.goal_x); gy = mz_wz(mz, m.goal_y) end
    local dx, dy = f(gx - p.x), f(gy - p.y)
    local l = f(sqrt(f(f(dx * dx) + f(dy * dy))))
    if l > F_0_05 then mx = f(dx / l); my = f(dy / l) end
  end
  -- the leader waits for a follower fallen far behind (one screen holds the team; not for one left behind, whom the
  -- screen carries)
  if bot_leader(s) == i then
    for k = 0, MAXP - 1 do
      local q2 = s.p[k]
      if k ~= i and player_leads(s, k) then
        if abs(f(q2.x - p.x)) > F_TW11 or abs(f(q2.y - p.y)) > F_TH11 then mx = 0.0; my = 0.0 end
      end
    end
  end
  -- what it sees: the nearest monster in sight within 9 m (or the spawner it is after)
  local best, ax, ay = 81.0, 0.0, 0.0
  local crowd = 0
  local target, close = false, false
  local se = s.e
  for k = 0, MAXE - 1 do
    local e = se[k]
    if e.alive and e.kind ~= EK_DREAD then
      local dx, dy = f(e.x - p.x), f(e.y - p.y)
      local d = f(f(dx * dx) + f(dy * dy))
      if abs(dx) < VIEW_HW and abs(dy) < VIEW_HH then crowd = crowd + 1 end
      if d < best then
        -- in sight: no wall between
        local l = f(sqrt(d))
        local clear = true
        local t = 0.5
        while t < l and clear do
          clear = not sim_wall_at(s, f(p.x + f(f(dx / l) * t)), f(p.y + f(f(dy / l) * t)))
          t = f(t + 0.5)
        end
        if clear then best = d; ax = f(dx / l); ay = f(dy / l); target = true; close = l < F_1_4 end
      end
    end
  end
  -- a spawner in sight is the better target (the stream stops with it), unless something is at arm's length
  if best > 6.25 then
    local sd = 100.0
    for k = 0, s.nsp - 1 do
      local sp = s.sp[k]
      if sp.alive then
        local dx, dy = f(sp.x - p.x), f(sp.y - p.y)
        local d = f(f(dx * dx) + f(dy * dy))
        if not (d > sd) then
          local l = f(sqrt(d))
          local clear = true
          local t = 0.5
          while t < l and clear do -- the shot's own line, right up to the spawner's tile
            local qx, qy = mz_tx(mz, f(p.x + f(f(dx / l) * t))), mz_ty(mz, f(p.y + f(f(dy / l) * t)))
            if qx == sp.tx and qy == sp.ty then break end
            clear = not sim_solid(s, qx, qy)
            t = f(t + 0.25)
          end
          if clear then sd = d; ax = f(dx / l); ay = f(dy / l); target = true; best = d end
        end
      end
    end
    m.idle = sd < 100 and 1 or 0 -- (shooting a spawner is never a burst: it stands until the spawner falls)
  else
    m.idle = 0
  end
  if m.goal_kind == G_SPAWNER or m.goal_kind == G_DOOR then -- at a breakable wall or a spawner it means to clear: aim at it
    local gx, gy = mz_wx(mz, m.goal_x), mz_wz(mz, m.goal_y)
    local dx, dy = f(gx - p.x), f(gy - p.y)
    local l = f(sqrt(f(f(dx * dx) + f(dy * dy))))
    if l < f(2.6) and l > f(0.1) and m.goal_kind == G_SPAWNER then ax = f(dx / l); ay = f(dy / l); target = true end
  end
  if target then -- never into a friend
    for k = 0, MAXP - 1 do
      local q2 = s.p[k]
      if k ~= i and q2.active and not q2.down then
        local dx, dy = f(q2.x - p.x), f(q2.y - p.y)
        local l = f(sqrt(f(f(dx * dx) + f(dy * dy))))
        if not (l < 0.01 or f(l * l) > f(best + 1)) then
          if f(f(f(dx * ax) + f(dy * ay)) / l) > F_0_93 then target = false end
        end
      end
    end
  end
  if target and best > 36 and m.idle == 0 and m.goal_kind ~= G_SPAWNER and (s.tick + i * 23) % 120 < 70 then target = false end -- far off: keep going, shooting in bursts
  if target and not (close and p.cls == CL_BRUTE) then -- stand and shoot (the stick turns the shot)
    inp.mx = ax; inp.my = ay; inp.fire = true
    if (s.tick + i * 11) % 90 < 12 then inp.fire = false; inp.mx = mx; inp.my = my end -- keep walking now and then
  elseif target and close then
    inp.mx = ax; inp.my = ay -- the Brute walks into them: melee
  else
    inp.mx = mx; inp.my = my
  end
  inp.magic = (p.potions > 0 and (crowd > 28 or (p.hp < 250 and crowd > 10)) and (s.tick + i * 17) % 60 == 0)
    or (p.charm[CH_FIREBOMBS] > 0 and crowd > 15 and (s.tick + i * 13) % 90 == 0)
end

-- development: what bot i is after
function M.goal(i) return B[i].goal_kind, B[i].goal_x, B[i].goal_y end

return M
