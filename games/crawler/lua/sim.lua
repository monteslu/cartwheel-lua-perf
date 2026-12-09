-- Crawler in Lua: sim.c, the rules. 1-4 players fight down a dungeon of maze floors (../c/src/sim.c's header has
-- the design). Everything here runs on the fixed tick with the engine's math and cw_rng, every float rounded as C
-- holds it: the same inputs give the same game as the C game, tick for tick (S.hash is C's number).
--
-- THE LAYOUT (C's structs of game.h as tables, by the rules of state.lua; every slot exists from sim.new on):
--
--   S = sim.new()            the one sim (C's `sim`), kept in state.P.S across a reload
--     tick, state (st.ST_*), state_ticks, players, floor, floor_ticks, next_floor, nfloors        integers
--     no_spawn, god, no_cap, idle_anchor, old_mow                                                 booleans
--     rng                      a cw_rng (cw.new)
--     m                        the floor as loaded: a maze (maze.lua's layout). sim.floor_start makes S.m a copy of
--                              the maze it is given that shares every array but `trap` (the sim zeroes a sprung
--                              trap's group in its own copy, as C's does in s->m)
--     t, door_open, wall_hp, tile_nav, sp_at      flat, [y * MZ_MAX + x], integers (t: st.T_*; door_open: ticks
--                              since a door tile opened, 0 shut, stops at 255; sp_at: the spawner on a tile + 1)
--     p[0..MAXP-1]             players          e[0..MAXE-1]   monsters       b[0..MAXB-1]  shots
--     g[0..MAXG-1]             pickups          sp[0..MAXSP-1] spawners       x[0..MAXX-1]  blasts waiting
--     z[0..MAXZ-1]             zones            ev[0..MAXEV-1] events, ev_n of them
--     nsp, nenemies, kills, killed_total, doors_opened, pilfer_next                               integers
--     ambush_done[0..MZ_MAXAMBUSH-1]              0 or 1
--     cam_x, cam_y, view_x, view_y                floats;  on_screen  integer;  hash  integer (uint32)
--     carried, nboom_total, potions_used, food_eaten, keys_used, spawners_killed, damage_taken, falls   stats
--     hp_lost[0..MAXP-1], dmg_kind[0..EK_KINDS]   stats;   crowd_ms  0.0 (not kept: see the departures)
--     nav, crowd               engine handles (integers; 0 none)
--     fw, fh                   flow grid size;  flow[0..FG*FG-1], eflow[...]  integers (0xffff: unreached),
--                              blocked[...]  0 or 1;  flow_age  integer;  flow_dirty  boolean
--     cell_start[0..MZ_MAX*MZ_MAX], cell_idx[0..MAXE-1]     the hit grid
--
--   player   active, down (booleans), cls, x, y, vx, vy, face (floats), hp, score, keys, potions, cd, melee_cd,
--            stun, inv, hurt_t, down_ticks, firing, shots_out, elixir[0..EL_KINDS-1], charm[0..CH_KINDS-1],
--            ember_a (float), drained, stolen, at_exit, idle, behind, fl_kills, fl_gold, fl_food, fl_shot_food, fl_keys
--   enemy    alive (boolean), kind, str, hp, flash, age, atk, atk_cd, tgt, act, act_t, act_next, slow, frozen, burn,
--            hold, carry, spawner, stag, stag_cd, x, y, kx, ky, face, speed (floats), agent (a crowd agent's integer)
--   bullet   alive, owner (0..3 a player, 255 a monster's), kind (st.SK_*), bounce, x, y, vx, vy, dmg, tx, ty
--            (floats), life, pierce, age
--   pickup   alive, kind (st.IT_*), arg, x, y, vx, vy (floats), life, age, dropped (boolean)
--   spawner  alive, kind, str, tx, ty, hp, cd, nalive, pulse, x, y (floats), nav (an obstacle's integer)
--   boom     x, y, r, dmg (floats; r 0: a free slot), delay, owner, big (boolean)
--   zone     alive, kind (0 poison cloud, 1 burning lump), x, y, r (floats), life
--   event    kind (st.EV_*), a, b (0..255), x, y, z, w (floats)
--
-- THE FUNCTIONS (C's names without sim_; an out parameter of C is one more result):
--   sim.new() -> S                              sim.init(s, players, cls, seed)   cls: {[0] = ..} or nil
--   sim.floor_start(s, m)                       sim.free(s)                       sim.step(s, inp)
--   sim.alive_players(s) -> n                   sim.solid(s, tx, ty) -> bool      sim.wall_at(s, x, y) -> bool
--   sim.spawn(s, kind, str, x, y) -> slot or -1 sim.exit_way(s, x, y) -> bool, dx, dy
--   sim.melee_windup(kind) -> ticks             sim.attack_frame(e) -> frame, tell
--   sim.hexer_hidden(s, e) -> bool              sim.team_box(s) -> cx, cy, hw, hh
--   sim.player_leads(s, i) -> bool              sim.give_charm(s, pi, c)          sim.add_player(s, i, cls)
--   sim.head_start(s, floor)                    sim.enemy_hp(s, kind, str) -> hp  sim.on_screen(s, x, y, margin) -> bool
--   sim.kind_name(k), sim.kind_by_name(name), sim.class_name(c), sim.charm_name(c), sim.elixir_name(e)
--   sim.CLASS[0..3]   { speed, armor, shot_kind, shot_dmg, shot_cd, shots_max, melee, melee_cd, magic, shot_speed }
--   sim.EK[0..11]     { radius, speed, hp, dmg, score }  (C's static EK, for the view's sizes)
--
-- WHERE IT DEPARTS FROM THE C (none changes a number the game holds):
--   * S.crowd_ms stays 0: cw.crowd_get_stats makes a table a call, and the C says it is "stats (not state)".
--     The profile scopes are left out.
--   * each_enemy's callback takes its context as a table kept for the purpose (C: a pointer to a local).
--   * C's static scratch arrays (the flow queue, the grid's counts, the door queue) are tables of this module.
--   * S.blocked holds 0 and 1 (C: uint8_t of a bool); S.ambush_done the same.
local cw = cw
local st = require "state"
local maze = require "maze"

local f, sqrt, abs, fmod = math.fround, math.sqrt, math.abs, math.fmod
local cw_sin, cw_cos, cw_atan2, cw_pow = cw.sin, cw.cos, cw.atan2, cw.pow
local rng_float, rng_u32 = cw.rng_float, cw.rng_u32
local crowd_add, crowd_remove, crowd_set_velocity, crowd_position, crowd_teleport, crowd_step =
  cw.crowd_add, cw.crowd_remove, cw.crowd_set_velocity, cw.crowd_position, cw.crowd_teleport, cw.crowd_step
local nav_obstacle_add_box, nav_obstacle_remove, nav_update = cw.nav_obstacle_add_box, cw.nav_obstacle_remove, cw.nav_update
local poke, peek = cw.poke, cw.peek
local mz_wx, mz_wz, mz_tx, mz_ty = maze.wx, maze.wz, maze.tx, maze.ty

local MAXP, MAXE, MAXB, MAXG, MAXX, MAXEV, MAXZ, MAXSP = st.MAXP, st.MAXE, st.MAXB, st.MAXG, st.MAXX, st.MAXEV, st.MAXZ, st.MAXSP
local MZ_MAX, MZ_TILE, MZ_MAXAMBUSH, FG = st.MZ_MAX, st.MZ_TILE, st.MZ_MAXAMBUSH, st.FG
local VIEW_HW, VIEW_HH, TETHER_HW, TETHER_HH = st.VIEW_HW, st.VIEW_HH, st.TETHER_HW, st.TETHER_HH
local IDLE_TICKS, IDLE_FADE, SCREEN_CAP = st.IDLE_TICKS, st.IDLE_FADE, st.SCREEN_CAP
local EK_KINDS, CL_KINDS, CH_KINDS, EL_KINDS = st.EK_KINDS, st.CL_KINDS, st.CH_KINDS, st.EL_KINDS
local EK_SHADE, EK_IMP, EK_SLINGER, EK_HEXER, EK_DREAD, EK_PILFERER, EK_OGRE, EK_HOUND, EK_BLOATER =
  st.EK_SHADE, st.EK_IMP, st.EK_SLINGER, st.EK_HEXER, st.EK_DREAD, st.EK_PILFERER, st.EK_OGRE, st.EK_HOUND, st.EK_BLOATER
local EK_GHOUL, CL_BRUTE, CL_MAGE = st.EK_GHOUL, st.CL_BRUTE, st.CL_MAGE
local T_FLOOR, T_WALL, T_DOOR, T_BREAK, T_TRAPWALL, T_VOID = st.T_FLOOR, st.T_WALL, st.T_DOOR, st.T_BREAK, st.T_TRAPWALL, st.T_VOID
local ST_PLAY, ST_EXIT, ST_OVER, ST_WON = st.ST_PLAY, st.ST_EXIT, st.ST_OVER, st.ST_WON
local SK_AXE, SK_FIRE, SK_IMPFIRE, SK_LOB, SK_HEX, SK_FIREBOMB = st.SK_AXE, st.SK_FIRE, st.SK_IMPFIRE, st.SK_LOB, st.SK_HEX, st.SK_FIREBOMB
local IT_KEY, IT_POTION, IT_GOLD, IT_CHARM = st.IT_KEY, st.IT_POTION, st.IT_GOLD, st.IT_CHARM
local EL_ARMOR, EL_SHOT, EL_SHOTSPEED, EL_MAGIC, EL_MELEE, EL_SPEED = st.EL_ARMOR, st.EL_SHOT, st.EL_SHOTSPEED, st.EL_MAGIC, st.EL_MELEE, st.EL_SPEED
local EV, CH, IT = {}, {}, {} -- the event, charm and item enums by their short names (EV.KILL is EV_KILL)
for k, v in pairs(st) do
  if k:sub(1, 3) == "EV_" then EV[k:sub(4)] = v elseif k:sub(1, 3) == "CH_" then CH[k:sub(4)] = v elseif k:sub(1, 3) == "IT_" then IT[k:sub(4)] = v end
end
local EV_KILL, EV_HIT, EV_SPAWN, EV_HURT, EV_DOWN = st.EV_KILL, st.EV_HIT, st.EV_SPAWN, st.EV_HURT, st.EV_DOWN
local CH_FORTUNE, CH_WARD, CH_SHROUD, CH_REPULSE, CH_FIREBOMBS, CH_GIANT = st.CH_FORTUNE, st.CH_WARD, st.CH_SHROUD, st.CH_REPULSE, st.CH_FIREBOMBS, st.CH_GIANT
local NCELL = MZ_MAX * MZ_MAX

-- float constants many functions use, each the float C's literal is (a literal that is a float exactly, 0.5 or
-- 1.25, is written as it is)
local F_0_1, F_0_2, F_0_3, F_0_4, F_0_6, F_0_8, F_0_9 = f(0.1), f(0.2), f(0.3), f(0.4), f(0.6), f(0.8), f(0.9)
local F_1E9, F_M1E9, F_1EM4, F_0_05, F_0_01, F_1_2, F_1_6 = f(1e9), f(-1e9), f(1e-4), f(0.05), f(0.01), f(1.2), f(1.6)
local F_M1_5708 = f(-1.5708)

local M = {}

local function rf(s) return rng_float(s.rng) end
local function ev(s, kind, x, y, z, w, a, b)
  local n = s.ev_n
  if n >= MAXEV then return end
  local e = s.ev[n]
  s.ev_n = n + 1
  e.kind = kind; e.a = a & 255; e.b = b & 255; e.x = x; e.y = y; e.z = z; e.w = w
end

-- ── tables ───────────────────────────────────────────────────────────

local KIND_NAME = { [0] = "shade", "ghoul", "imp", "slinger", "hexer", "dread", "pilferer", "ogre", "hound", "bloater", "skitter", "sporeling" }
function M.kind_name(k) return k >= 0 and k < EK_KINDS and KIND_NAME[k] or "?" end
function M.kind_by_name(name)
  for k = 0, EK_KINDS - 1 do
    if name == KIND_NAME[k] then return k end
  end
  return -1
end
local CLASS_NAME = { [0] = "BRUTE", "WARDEN", "MAGE", "RANGER" }
function M.class_name(c) return CLASS_NAME[(c & 0xffffffff) % CL_KINDS] end
local CHARM_NAME = { [0] = "TRIPLE SHOT", "RAPID", "PIERCE", "BOUNCE", "SEEKER", "CHAIN", "FROST", "EMBERS", "WARD", "REPULSE",
  "SHROUD", "LODESTONE", "FIREBOMBS", "HASTE", "GIANT", "FORTUNE" }
function M.charm_name(c) return CHARM_NAME[(c & 0xffffffff) % CH_KINDS] end
local ELIXIR_NAME = { [0] = "ARMOUR", "SHOT POWER", "SHOT SPEED", "MAGIC", "MELEE", "SPEED" }
function M.elixir_name(e) return ELIXIR_NAME[(e & 0xffffffff) % EL_KINDS] end
local CHARM_TICKS = { [0] = 1200, 1200, 1200, 1200, 1200, 900, 900, 900, 600, 900, 900, 1200, 4, 1200, 900, 1800 }

-- speed, armour (damage taken), shot kind, damage, cooldown, in flight, melee, its cooldown, magic, shot speed
local function class_stats(speed, armor, shot_kind, shot_dmg, shot_cd, shots_max, melee, melee_cd, magic, shot_speed)
  return { speed = f(speed), armor = f(armor), shot_kind = shot_kind, shot_dmg = shot_dmg, shot_cd = shot_cd, shots_max = shots_max, melee = melee,
    melee_cd = melee_cd, magic = magic, shot_speed = f(shot_speed) }
end
local CLASS = { [0] =
  class_stats(5.6, 0.80, st.SK_AXE, 3, 24, 2, 4, 18, 2, 13.0),
  class_stats(6.2, 0.65, st.SK_HAMMER, 2, 17, 2, 3, 20, 2, 15.0),
  class_stats(6.2, 1.00, st.SK_FIRE, 2, 18, 3, 1, 22, 4, 14.0),
  class_stats(7.4, 0.90, st.SK_ARROW, 1, 10, 4, 2, 20, 3, 22.0),
}
M.CLASS = CLASS

-- radius, speed, health a strength, damage a strength, score
local function ekind(radius, speed, hp, dmg, score) return { radius = f(radius), speed = f(speed), hp = hp, dmg = dmg, score = score } end
local EK = { [0] =
  ekind(0.36, 4.6, 1, 8, 10),    -- shade: touches once and is gone
  ekind(0.38, 4.0, 2, 4, 10),    -- ghoul
  ekind(0.36, 4.4, 2, 3, 20),    -- imp: its fireball
  ekind(0.5, 3.2, 3, 3, 20),     -- slinger: its lob
  ekind(0.38, 3.6, 2, 4, 30),    -- hexer: its bolt
  ekind(0.45, 3.8, 1, 10, 1000), -- dread: drains (shots only push it)
  ekind(0.34, 6.8, 2, 0, 100),   -- pilferer
  ekind(0.72, 2.6, 8, 7, 40),    -- ogre
  ekind(0.4, 6.0, 2, 3, 20),     -- hound
  ekind(0.5, 2.0, 1, 10, 20),    -- bloater: its cloud
  ekind(0.34, 5.4, 1, 3, 10),    -- skitter
  ekind(0.4, 3.4, 2, 5, 20),     -- sporeling
}
M.EK = EK
-- the kinds' radius, score and damage as arrays by kind (what EK[kind].radius reads in the loops)
local EK_RADIUS, EK_SCORE, EK_DMG = {}, {}, {}
for k = 0, EK_KINDS - 1 do EK_RADIUS[k] = EK[k].radius; EK_SCORE[k] = EK[k].score; EK_DMG[k] = EK[k].dmg end
-- melee: a wind-up the player can read, the strike on one tick, a recovery (ticks); trigger and reach past touching;
-- arc: the cosine of the half angle in front the strike covers
local function melee(windup, recover, cooldown, trigger, reach, arc)
  return { windup = windup, recover = recover, cooldown = cooldown, trigger = f(trigger), reach = f(reach), arc = f(arc) }
end
local MEL = { [0] =
  melee(0, 0, 0, 0.1, 0.2, -1),        -- shade: the touch
  melee(18, 14, 10, 0.25, 0.75, 0.3),  -- ghoul: a slash
  melee(16, 14, 12, 0.2, 0.6, 0.3),    -- imp: a bite
  melee(24, 22, 14, 0.25, 0.8, 0.3),   -- slinger: a shove
  melee(22, 18, 12, 0.25, 0.7, 0.3),   -- hexer: a claw
  melee(0, 0, 0, 0.1, 0.3, -1),        -- dread: holds on
  melee(0, 0, 0, 0.1, 0.2, -1),        -- pilferer: grabs
  melee(34, 26, 12, 0.5, 1.1, 0.2),    -- ogre: a two-fisted smash
  melee(24, 16, 30, 2.4, 2.8, 0.5),    -- hound: crouches 0.4 s, then a 3 m pounce; a breather after
  melee(0, 0, 0, 0.1, 0.2, -1),        -- bloater: bursts on touch
  melee(14, 12, 8, 0.2, 0.6, 0.4),     -- skitter: a nip
  melee(22, 18, 12, 0.25, 0.75, 0.4),  -- sporeling: a headbutt
}
local STRIKE_HOLD = 6
-- a monster's damage: its kind's, half again at strength 2, nearly double at 3
local function edmg(e) return f(EK_DMG[e.kind] * f(F_0_6 + f(F_0_4 * e.str))) end
function M.melee_windup(kind) return MEL[kind < 0 and 0 or kind > EK_KINDS - 1 and EK_KINDS - 1 or kind].windup end
function M.attack_frame(e)
  if not e.alive then return -1, 0.0 end
  if e.act > 0 then -- a ranged attack's tell reads as the wind-up
    local tell = f(e.act_t / 30.0)
    return e.act_t < 30 and 0 or 1, tell < 1.0 and tell or 1.0
  end
  if e.atk <= 0 then return -1, 0.0 end
  local m = MEL[e.kind]
  if e.atk <= m.windup then
    return 0, m.windup ~= 0 and f(e.atk / m.windup) or 1.0
  end
  return e.atk <= m.windup + STRIKE_HOLD and 1 or 2, 0.0
end
-- (int)(e->x * 3) truncates toward zero, and C's % keeps the sign of what it divides (math.fmod of integers does)
local function hexer_hidden(s, e)
  if e.kind ~= EK_HEXER then return false end
  local v = f(e.x * 3)
  local iv
  if v >= 0 then iv = v // 1 | 0 else iv = -((-v) // 1 | 0) end
  return fmod(s.tick + e.spawner * 37 + iv, 180) >= 90
end
M.hexer_hidden = hexer_hidden

-- ── the tiles ────────────────────────────────────────────────────────

local function tile_x(s, x) return mz_tx(s.m, x) end
local function tile_y(s, y) return mz_ty(s.m, y) end
local function sim_solid(s, tx, ty)
  local m = s.m
  if tx < 0 or ty < 0 or tx >= m.w or ty >= m.h then return true end
  local c = ty * MZ_MAX + tx
  return s.t[c] ~= T_FLOOR or s.sp_at[c] > 0
end
M.solid = sim_solid
local function sim_wall_at(s, x, y) return sim_solid(s, mz_tx(s.m, x), mz_ty(s.m, y)) end
M.wall_at = sim_wall_at

-- walls, closed doors and spawners as the flow field's 1 m cells
local function build_blocked(s)
  local blocked, fw, fh = s.blocked, s.fw, s.fh
  for i = 0, FG * FG - 1 do blocked[i] = 1 end
  for cy = 0, fh - 1 do
    for cx = 0, fw - 1 do blocked[cy * FG + cx] = sim_solid(s, cx // 2, cy // 2) and 1 or 0 end
  end
end
local queue = {}
for i = 0, FG * FG - 1 do queue[i] = 0 end
local DX8 = { [0] = 1, -1, 0, 0, 1, 1, -1, -1 }
local DY8 = { [0] = 0, 0, 1, -1, 1, -1, 1, -1 }
local DX4 = { [0] = 1, -1, 0, 0 }
local DY4 = { [0] = 0, 0, 1, -1 }
local function flow_from(s, flow, seeds, nseed)
  for i = 0, FG * FG - 1 do flow[i] = 0xffff end
  local qh, qt = 0, 0
  for k = 0, nseed - 1 do
    local c = seeds[k]
    if c >= 0 and flow[c] ~= 0 then
      flow[c] = 0; queue[qt] = c; qt = qt + 1
    end
  end
  local fw, fh, blocked = s.fw, s.fh, s.blocked
  while qh < qt do
    local c = queue[qh]
    qh = qh + 1
    local cx, cy = c % FG, c // FG
    local d = flow[c]
    for k = 0, 7 do
      local nx, ny = cx + DX8[k], cy + DY8[k]
      if nx >= 0 and ny >= 0 and nx < fw and ny < fh then
        local n = ny * FG + nx
        if blocked[n] == 0 and flow[n] == 0xffff then
          if k < 4 then
            flow[n] = (d + 2) & 0xffff
            queue[qt] = n; qt = qt + 1
          elseif blocked[cy * FG + nx] == 0 and blocked[ny * FG + cx] == 0 then -- no cutting corners
            flow[n] = (d + 3) & 0xffff
            queue[qt] = n; qt = qt + 1
          end
        end
      end
    end
  end
end
-- (int)(x + (float)w + 1000.0f) - 1000: the cast truncates toward zero
local function flow_cell(s, x, y)
  local m = s.m
  local vx, vy = f(f(x + m.w) + 1000.0), f(f(y + m.h) + 1000.0)
  local cx, cy
  if vx >= 0 then cx = (vx // 1 | 0) - 1000 else cx = -((-vx) // 1 | 0) - 1000 end
  if vy >= 0 then cy = (vy // 1 | 0) - 1000 else cy = -((-vy) // 1 | 0) - 1000 end
  if cx < 0 or cy < 0 or cx >= s.fw or cy >= s.fh then return -1 end
  return cy * FG + cx
end
local seeds, exits = {}, {}
local function build_flow(s)
  build_blocked(s)
  local n = 0
  local sp = s.p
  for i = 0, MAXP - 1 do
    local p = sp[i]
    if p.active and not p.down then seeds[n] = flow_cell(s, p.x, p.y); n = n + 1 end
  end
  flow_from(s, s.flow, seeds, n)
  local ne = 0
  local m = s.m
  for i = 0, m.nexit - 1 do
    local e = m.exit[i]
    if e[2] == 1 then
      local x, y = mz_wx(m, e[0]), mz_wz(m, e[1])
      exits[ne] = flow_cell(s, f(x - 0.5), f(y - 0.5)); ne = ne + 1
      exits[ne] = flow_cell(s, f(x + 0.5), f(y + 0.5)); ne = ne + 1
    end
  end
  flow_from(s, s.eflow, exits, ne)
  s.flow_age = 0; s.flow_dirty = false
end
-- the downhill step of a flow field from (x, y): true and a unit direction (false when none)
local function flow_step(s, flow, x, y)
  local c = flow_cell(s, x, y)
  if c < 0 then return false, 0.0, 0.0 end
  local cx, cy = c % FG, c // FG
  local bx, by = cx, cy
  local best = flow[c]
  local fw, fh, blocked = s.fw, s.fh, s.blocked
  for oy = -1, 1 do
    for ox = -1, 1 do
      local nx, ny = cx + ox, cy + oy
      if not (nx < 0 or ny < 0 or nx >= fw or ny >= fh or (ox == 0 and oy == 0)) then
        if not (ox ~= 0 and oy ~= 0 and (blocked[cy * FG + nx] ~= 0 or blocked[ny * FG + cx] ~= 0)) then
          local d = flow[ny * FG + nx]
          if d < best then best = d; bx = nx; by = ny end
        end
      end
    end
  end
  if bx == cx and by == cy then return false, 0.0, 0.0 end
  local m = s.m
  local tx, ty = f(f(f(bx + 0.5) - m.w) - x), f(f(f(by + 0.5) - m.h) - y)
  local l = f(sqrt(f(f(tx * tx) + f(ty * ty))))
  if l < F_1EM4 then return false, 0.0, 0.0 end
  return true, f(tx / l), f(ty / l)
end
function M.exit_way(s, x, y) return flow_step(s, s.eflow, x, y) end

-- a clear line between two points (no solid tile on it: shots and sight)
local function line_clear(s, x0, y0, x1, y1)
  local dx, dy = f(x1 - x0), f(y1 - y0)
  local l = f(sqrt(f(f(dx * dx) + f(dy * dy))))
  local n = (f(l / 0.5) // 1 | 0) + 1
  for i = 1, n - 1 do
    local t = f(i / n)
    if sim_wall_at(s, f(x0 + f(dx * t)), f(y0 + f(dy * t))) then return false end
  end
  return true
end

-- ── the navmesh: the floor's open tiles; doors, breakable and trap walls and spawners as removable obstacles ──

local function nav_build(s)
  if s.nav ~= 0 then cw.navmesh_free(s.nav) end
  local g = cw.new("cw_nav_geom")
  local m = s.m
  local mt = m.t
  for y = 0, m.h - 1 do
    local x = 0
    while x < m.w do
      local tk = mt[y * MZ_MAX + x]
      if tk == T_WALL or tk == T_VOID then
        x = x + 1
      else
        local x0 = x
        while x < m.w and mt[y * MZ_MAX + x] ~= T_WALL and mt[y * MZ_MAX + x] ~= T_VOID do x = x + 1 end
        local cx, cz = f(f(mz_wx(m, x0) + mz_wx(m, x - 1)) * 0.5), mz_wz(m, y)
        cw.nav_geom_add_box(g, cx, -0.25, cz, f(f((x - x0) * MZ_TILE) * 0.5), 0.25, f(MZ_TILE * 0.5), cw.NAV_AREA_WALK)
      end
    end
  end
  local c = cw.nav_config_default()
  c.dynamic = true
  c.max_obstacles = 512
  c.cell_size = 0.25
  c.cell_height = F_0_2
  c.agent_radius = F_0_3
  c.agent_height = F_1_6
  c.tile_size = 64
  c.region_min_size = 2
  s.nav = cw.navmesh_build(c, g)
  cw.nav_geom_free(g)
  s.crowd = cw.crowd_new(s.nav, MAXE)
  cw.crowd_set_plan_budget(s.crowd, 8, 0)
end
local function tile_block(s, x, y)
  local c = y * MZ_MAX + x
  if s.tile_nav[c] ~= 0 then return end
  s.tile_nav[c] = nav_obstacle_add_box(s.nav, mz_wx(s.m, x), 0.0, mz_wz(s.m, y), 1.0, 1.5, 1.0, 0.0)
end
local function tile_open(s, x, y)
  local c = y * MZ_MAX + x
  s.t[c] = T_FLOOR
  if s.tile_nav[c] ~= 0 then nav_obstacle_remove(s.nav, s.tile_nav[c]); s.tile_nav[c] = 0 end
  s.flow_dirty = true
end

-- ── monsters ─────────────────────────────────────────────────────────

-- the mowing rules (the design's crowd): the line dies to one shot a body. Every light kind at strength 1 and 2 has
-- one health (strength 3: two), the shooters (slingers, hexers) one a strength, and only the heavies (ogres) stand up
-- to a few shots; deep floors bring more of them and tougher spawners, not tougher bodies
local function sim_enemy_hp(s, kind, str)
  str = str < 1 and 1 or str > 3 and 3 or str
  if s.old_mow then return EK[kind].hp * str + (s.players > 2 and kind == EK_OGRE and str * 2 or 0) end
  if kind == EK_OGRE then return 8 * str + (s.players > 2 and str * 2 or 0) end -- the exception, as before: a heavy (a team of three or four: tougher still)
  if kind == EK_SLINGER or kind == EK_HEXER then return str end
  if kind == EK_DREAD then return 1 end
  return str >= 3 and 2 or 1
end
M.enemy_hp = sim_enemy_hp

local spawn_enemy
do
  local ap = cw.crowd_agent_params_default() -- one table, its fields written for each monster
  -- the crowd keeps each body its drawn footprint (wider than its touch: EK.radius), so bodies stand apart and never
  -- pass through each other
  local CROWD_R = { [0] = f(0.5), f(0.5), f(0.55), f(0.55), f(0.48), f(0.6), f(0.42), f(0.85), f(0.5), f(0.65), f(0.6), f(0.52) }
  local F_0_85, F_0_12, F_0_92, F_0_16, F_2_6, F_6_28 = f(0.85), f(0.12), f(0.92), f(0.16), f(2.6), f(6.28)
  function spawn_enemy(s, kind, str, x, y)
    local slot = -1
    local se = s.e
    for i = 0, MAXE - 1 do
      if not se[i].alive then slot = i; break end
    end
    if slot < 0 or sim_wall_at(s, x, y) then return -1 end
    local cr, er = CROWD_R[kind], EK_RADIUS[kind]
    ap.radius = f((cr > er and cr or er) * f(F_0_85 + f(F_0_12 * str)))
    ap.height = F_1_6
    local sp = f(EK[kind].speed * f(F_0_92 + f(F_0_16 * rf(s))))
    ap.max_speed = f(sp * F_1_6)
    ap.max_accel = 14.0
    ap.neighbor_dist = F_2_6
    ap.max_neighbors = 6
    ap.time_horizon = F_0_6
    ap.avoidance_priority = (kind == EK_OGRE or kind == EK_DREAD) and F_0_9 or 0.5
    local a = crowd_add(s.crowd, x, 0.0, y, ap)
    if a == 0 then return -1 end
    local e = se[slot]
    e.alive = true; e.kind = kind & 255; e.str = str & 255; e.x = x; e.y = y; e.agent = a; e.speed = sp; e.tgt = -1; e.spawner = -1; e.carry = -1
    e.hp = 0; e.flash = 0; e.age = 0; e.atk = 0; e.atk_cd = 0; e.act = 0; e.act_t = 0; e.act_next = 0; e.slow = 0; e.frozen = 0; e.burn = 0
    e.hold = 0; e.stag = 0; e.stag_cd = 0; e.kx = 0.0; e.ky = 0.0; e.face = 0.0
    e.hp = sim_enemy_hp(s, kind, str)
    e.face = f(rf(s) * F_6_28)
    e.act_next = 60 + (f(rf(s) * 120) // 1 | 0)
    s.nenemies = s.nenemies + 1
    return slot
  end
end
M.spawn = spawn_enemy

local function drop_item(s, kind, arg, x, y, dropped)
  local sg = s.g
  for i = 0, MAXG - 1 do
    local g = sg[i]
    if not g.alive then
      g.alive = true; g.kind = kind & 255; g.arg = arg & 255; g.x = x; g.y = y; g.vx = 0.0; g.vy = 0.0; g.life = 0; g.age = 0; g.dropped = dropped
      return
    end
  end
end

local F_1_6_SQ = f(F_1_6 * F_1_6)
local F_0_02 = f(0.02)
local function kill_enemy(s, i, owner, dx, dy, score)
  local se = s.e
  local e = se[i]
  if not e.alive then return end
  e.alive = false
  crowd_remove(s.crowd, e.agent)
  s.nenemies = s.nenemies - 1
  s.kills = s.kills + 1; s.killed_total = s.killed_total + 1
  if e.spawner >= 0 and e.spawner < s.nsp then local sp = s.sp[e.spawner]; sp.nalive = sp.nalive - 1 end
  if score and owner >= 0 and owner < MAXP then
    local kp = s.p[owner]
    kp.score = kp.score + EK_SCORE[e.kind] * e.str * (kp.charm[CH_FORTUNE] > 0 and 2 or 1)
    kp.fl_kills = kp.fl_kills + 1
  end
  ev(s, EV_KILL, e.x, e.y, dx, dy, e.kind, owner)
  if e.kind == EK_BLOATER then -- it bursts: a cloud of poison
    local sz = s.z
    for k = 0, MAXZ - 1 do
      local z = sz[k]
      if not z.alive then
        z.alive = true; z.kind = 0; z.x = e.x; z.y = e.y; z.r = 2.0; z.life = 120
        ev(s, EV.CLOUD, e.x, e.y, 2.0, 0.0, 0, 0)
        break
      end
    end
  end
  if e.frozen > 0 and owner >= 0 and owner < MAXP then -- a frozen one shatters into its neighbours
    ev(s, EV.SHATTER, e.x, e.y, 0.0, 0.0, e.kind, 0)
    for k = 0, MAXE - 1 do
      local n = se[k]
      if n.alive and n ~= e and n.kind ~= EK_DREAD then
        local ddx, ddy = f(n.x - e.x), f(n.y - e.y)
        if not (f(f(ddx * ddx) + f(ddy * ddy)) > F_1_6_SQ) then
          n.hp = n.hp - 2; n.flash = 4
          if n.hp <= 0 then kill_enemy(s, k, owner, 0.0, 0.0, true) end
        end
      end
    end
  end
  if e.carry >= 0 then drop_item(s, e.carry & 0xff, e.carry >> 8, e.x, e.y, true) end -- a pilferer drops what it took
  if score and e.str >= 3 and rf(s) < F_0_02 then drop_item(s, IT_CHARM, rng_u32(s.rng) % CH_KINDS, e.x, e.y, true) end
end

local function queue_boom(s, x, y, r, dmg, delay, owner, big)
  local sx = s.x
  for i = 0, MAXX - 1 do
    local b = sx[i]
    if b.r == 0 then
      b.x = x; b.y = y; b.r = r; b.dmg = dmg; b.delay = delay; b.owner = owner & 255; b.big = big
      return
    end
  end
end

-- ── spawners ─────────────────────────────────────────────────────────

local function spawner_hurt(s, k, dmg, owner)
  local sp = s.sp[k]
  if not sp.alive then return end
  sp.hp = sp.hp - dmg
  ev(s, EV.SPAWNER_HIT, sp.x, sp.y, 0.0, 0.0, sp.kind, sp.str)
  -- three hits a strength (after a deep spawner's extra); C's / truncates toward zero
  local num = sp.hp - (s.old_mow and 0 or 2 * ((s.floor - 1) // 20)) + 2
  local str = num >= 0 and num // 3 or -((-num) // 3)
  if str < sp.str and str > 0 then sp.str = str & 255 end
  if sp.hp > 0 then return end
  sp.alive = false
  s.sp_at[sp.ty * MZ_MAX + sp.tx] = 0
  if sp.nav ~= 0 then nav_obstacle_remove(s.nav, sp.nav); sp.nav = 0 end
  s.flow_dirty = true
  s.spawners_killed = s.spawners_killed + 1
  if owner >= 0 and owner < MAXP then local p = s.p[owner]; p.score = p.score + 100 * (sp.str > 1 and sp.str or 1) end
  ev(s, EV.SPAWNER_DIE, sp.x, sp.y, 0.0, 0.0, sp.kind, owner)
end

local function sim_on_screen(s, x, y, margin)
  return abs(f(x - s.view_x)) < f(VIEW_HW + margin) and abs(f(y - s.view_y)) < f(VIEW_HH + margin)
end
M.on_screen = sim_on_screen
local function at_cap(s) return not s.no_cap and s.on_screen >= SCREEN_CAP end
local spawners_step
do
  local RATE = { [0] = 0, 84, 60, 42 }
  local F_0_55, F_0_45 = f(0.55), f(0.45)
  function spawners_step(s)
    if s.no_spawn then return end
    -- deeper: quicker and more of them (the mowing rules make each body weaker, so the line is longer)
    local deep
    if s.old_mow then
      deep = f(1.0 - f(s.floor / 240.0)); deep = deep < F_0_55 and F_0_55 or deep > 1.0 and 1.0 or deep
    else
      deep = f(1.0 - f(s.floor / 200.0)); deep = deep < F_0_45 and F_0_45 or deep > 1.0 and 1.0 or deep
    end
    local cap
    if s.old_mow then cap = 24 + s.floor // 3; if cap > 64 then cap = 64 end
    else cap = 30 + s.floor // 2; if cap > 80 then cap = 80 end end
    local ssp, sp_ = s.sp, s.p
    for k = 0, s.nsp - 1 do
      local sp = ssp[k]
      if sp.alive then
        if sp.pulse > 0 then sp.pulse = sp.pulse - 1 end
        sp.cd = sp.cd - 1
        if not (sp.cd > 0) then
          local str = sp.str < 1 and 1 or sp.str > 3 and 3 or sp.str
          sp.cd = (f(RATE[str] * deep) // 1 | 0) + (f(rf(s) * 12) // 1 | 0)
          if not (sp.nalive >= cap or s.nenemies >= MAXE - 8)
            and not (at_cap(s) and sim_on_screen(s, sp.x, sp.y, 12.0)) then -- the screen is full: one on it or near it holds back
            local near = false
            for i = 0, MAXP - 1 do
              if near then break end
              local p = sp_[i]
              local dx, dy = f(p.x - sp.x), f(p.y - sp.y)
              near = p.active and not p.down and f(f(dx * dx) + f(dy * dy)) < 576.0
            end
            if near then
              -- out of a free side of the spawner's tile. A pulse brings one body, and deeper (the mowing rules) a
              -- pair of the light biters from floor 60, three from floor 120 (the shooters and the heavies stay one
              -- at a time: their numbers are what a line cannot mow)
              local kind = sp.kind
              local light = kind ~= EK_IMP and kind ~= EK_SLINGER and kind ~= EK_HEXER and kind ~= EK_OGRE and kind ~= EK_DREAD
              local bodies = (s.old_mow or not light) and 1 or 1 + s.floor // 60
              local o = rng_u32(s.rng) & 3
              local t = 0
              while t < 4 and bodies > 0 do
                local d = (o + t) & 3
                local tx, ty = sp.tx + DX4[d], sp.ty + DY4[d]
                if not sim_solid(s, tx, ty) then
                  local x = f(f(sp.x + f(DX4[d] * 1.25)) + f(f(rf(s) - 0.5) * F_0_6))
                  local y = f(f(sp.y + f(DY4[d] * 1.25)) + f(f(rf(s) - 0.5) * F_0_6))
                  local e = spawn_enemy(s, sp.kind, sp.str, x, y)
                  if e >= 0 then
                    s.e[e].spawner = k; sp.nalive = sp.nalive + 1; sp.pulse = 12
                    ev(s, EV_SPAWN, x, y, sp.x, sp.y, sp.kind, sp.str)
                  end
                  bodies = bodies - 1
                  if bodies <= 0 or sp.nalive >= cap then break end
                end
                t = t + 1
              end
            end
          end
        end
      end
    end
  end
end

-- ── the floor ────────────────────────────────────────────────────────

function M.free(s)
  if s.nav ~= 0 then cw.navmesh_free(s.nav) end
  s.nav = 0
  s.crowd = 0
end

-- C's memset of a struct: every field zero
local function player_zero(p)
  p.active = false; p.down = false; p.cls = 0
  p.x = 0.0; p.y = 0.0; p.vx = 0.0; p.vy = 0.0; p.face = 0.0
  p.hp = 0; p.score = 0; p.keys = 0; p.potions = 0
  p.cd = 0; p.melee_cd = 0; p.stun = 0; p.inv = 0; p.hurt_t = 0; p.down_ticks = 0; p.firing = 0; p.shots_out = 0
  for k = 0, EL_KINDS - 1 do p.elixir[k] = 0 end
  for k = 0, CH_KINDS - 1 do p.charm[k] = 0 end
  p.ember_a = 0.0; p.drained = 0; p.stolen = 0; p.at_exit = 0; p.idle = 0; p.behind = 0
  p.fl_kills = 0; p.fl_gold = 0; p.fl_food = 0; p.fl_shot_food = 0; p.fl_keys = 0
end
local function enemy_zero(e)
  e.alive = false; e.kind = 0; e.str = 0
  e.hp = 0; e.flash = 0; e.age = 0; e.atk = 0; e.atk_cd = 0; e.tgt = 0; e.act = 0; e.act_t = 0; e.act_next = 0; e.slow = 0; e.frozen = 0; e.burn = 0
  e.hold = 0; e.carry = 0; e.spawner = 0; e.stag = 0; e.stag_cd = 0
  e.x = 0.0; e.y = 0.0; e.kx = 0.0; e.ky = 0.0; e.face = 0.0; e.speed = 0.0; e.agent = 0
end
local function bullet_zero(b)
  b.alive = false; b.owner = 0; b.kind = 0; b.bounce = 0
  b.x = 0.0; b.y = 0.0; b.vx = 0.0; b.vy = 0.0; b.dmg = 0.0; b.tx = 0.0; b.ty = 0.0; b.life = 0; b.pierce = 0; b.age = 0
end
local function pickup_zero(g)
  g.alive = false; g.kind = 0; g.arg = 0; g.x = 0.0; g.y = 0.0; g.vx = 0.0; g.vy = 0.0; g.life = 0; g.age = 0; g.dropped = false
end
local function spawner_zero(sp)
  sp.alive = false; sp.kind = 0; sp.str = 0; sp.tx = 0; sp.ty = 0; sp.hp = 0; sp.cd = 0; sp.nalive = 0; sp.pulse = 0; sp.x = 0.0; sp.y = 0.0; sp.nav = 0
end
local function boom_zero(b) b.x = 0.0; b.y = 0.0; b.r = 0.0; b.dmg = 0.0; b.delay = 0; b.owner = 0; b.big = false end
local function zone_zero(z) z.alive = false; z.kind = 0; z.x = 0.0; z.y = 0.0; z.r = 0.0; z.life = 0 end
local function event_zero(e) e.kind = 0; e.a = 0; e.b = 0; e.x = 0.0; e.y = 0.0; e.z = 0.0; e.w = 0.0 end

-- a maze with nothing in it (C's zeroed `maze`: what S.m is before the first floor)
local function maze_zero()
  local m = { floor = 0, theme = 0, w = 0, h = 0, seed = 0, t = {}, tgroup = {},
    nstart = 0, nexit = 0, nspawn = 0, nmon = 0, nitem = 0, ntele = 0, ntrap = 0, nprop = 0, nlight = 0, nambush = 0,
    ambush = {}, start = {}, exit = {}, spawn = {}, mon = {}, item = {}, tele = {}, trap = {}, prop = {}, light = {} }
  for i = 0, NCELL - 1 do m.t[i] = 0; m.tgroup[i] = 0 end
  return m
end

-- C's memset(s, 0, sizeof *s): every field of the sim zero (the engine handles are sim.free's)
local function sim_zero(s)
  s.tick = 0; s.state = 0; s.state_ticks = 0; s.players = 0; s.floor = 0; s.floor_ticks = 0; s.next_floor = 0; s.nfloors = 0
  s.no_spawn = false; s.god = false; s.no_cap = false; s.idle_anchor = false; s.old_mow = false
  cw.rng_seed(s.rng, 0)
  s.m = maze_zero()
  local t, door_open, wall_hp, tile_nav, sp_at = s.t, s.door_open, s.wall_hp, s.tile_nav, s.sp_at
  for i = 0, NCELL - 1 do t[i] = 0; door_open[i] = 0; wall_hp[i] = 0; tile_nav[i] = 0; sp_at[i] = 0 end
  for i = 0, MAXP - 1 do player_zero(s.p[i]) end
  for i = 0, MAXE - 1 do enemy_zero(s.e[i]) end
  for i = 0, MAXB - 1 do bullet_zero(s.b[i]) end
  for i = 0, MAXG - 1 do pickup_zero(s.g[i]) end
  for i = 0, MAXSP - 1 do spawner_zero(s.sp[i]) end
  for i = 0, MAXX - 1 do boom_zero(s.x[i]) end
  for i = 0, MAXZ - 1 do zone_zero(s.z[i]) end
  s.nsp = 0; s.nenemies = 0; s.kills = 0; s.killed_total = 0; s.doors_opened = 0; s.pilfer_next = 0
  for i = 0, MZ_MAXAMBUSH - 1 do s.ambush_done[i] = 0 end
  s.cam_x = 0.0; s.cam_y = 0.0; s.view_x = 0.0; s.view_y = 0.0
  s.on_screen = 0
  s.hash = 0
  s.carried = 0
  s.nboom_total = 0; s.potions_used = 0; s.food_eaten = 0; s.keys_used = 0; s.spawners_killed = 0; s.damage_taken = 0; s.falls = 0
  for i = 0, MAXP - 1 do s.hp_lost[i] = 0 end
  for i = 0, EK_KINDS do s.dmg_kind[i] = 0 end
  s.crowd_ms = 0.0
  s.nav = 0; s.crowd = 0
  s.fw = 0; s.fh = 0
  local flow, eflow, blocked = s.flow, s.eflow, s.blocked
  for i = 0, FG * FG - 1 do flow[i] = 0; eflow[i] = 0; blocked[i] = 0 end
  s.flow_age = 0; s.flow_dirty = false
  for i = 0, NCELL do s.cell_start[i] = 0 end
  for i = 0, MAXE - 1 do s.cell_idx[i] = 0 end
  for i = 0, MAXEV - 1 do event_zero(s.ev[i]) end
  s.ev_n = 0
end

-- the one sim: every table it will ever hold, zeroed (C's static `sim`)
function M.new()
  if st.P.S then return st.P.S end
  local s = { rng = cw.new("cw_rng"), nav = 0, crowd = 0,
    t = {}, door_open = {}, wall_hp = {}, tile_nav = {}, sp_at = {},
    p = {}, e = {}, b = {}, g = {}, sp = {}, x = {}, z = {}, ev = {},
    ambush_done = {}, hp_lost = {}, dmg_kind = {}, flow = {}, eflow = {}, blocked = {}, cell_start = {}, cell_idx = {} }
  for i = 0, MAXP - 1 do s.p[i] = { elixir = {}, charm = {} } end
  for i = 0, MAXE - 1 do s.e[i] = {} end
  for i = 0, MAXB - 1 do s.b[i] = {} end
  for i = 0, MAXG - 1 do s.g[i] = {} end
  for i = 0, MAXSP - 1 do s.sp[i] = {} end
  for i = 0, MAXX - 1 do s.x[i] = {} end
  for i = 0, MAXZ - 1 do s.z[i] = {} end
  for i = 0, MAXEV - 1 do s.ev[i] = {} end
  sim_zero(s)
  st.P.S = s
  return s
end

function M.init(s, players, cls, seed)
  M.free(s)
  sim_zero(s)
  cw.rng_seed(s.rng, seed)
  s.players = players
  for i = 0, players - 1 do
    local p = s.p[i]
    player_zero(p)
    p.active = true; p.hp = 1500; p.cls = (cls and cls[i] or i % CL_KINDS) & 255; p.face = F_M1_5708
  end
end

local floor_start
do
  local OX = { [0] = f(-0.6), f(0.6), f(-0.6), f(0.6) }
  local OY = { [0] = -0.5, -0.5, 0.5, 0.5 }
  function floor_start(s, m)
    -- s->m = *m: the sim's own maze (the arrays shared, but the traps its own: a sprung trap's group is zeroed here)
    local sm = {}
    for k, v in pairs(m) do sm[k] = v end
    sm.trap = {}
    for i = 0, m.ntrap - 1 do sm.trap[i] = { [0] = m.trap[i][0], m.trap[i][1], m.trap[i][2] } end
    s.m = sm
    m = sm
    s.floor = m.floor
    local mt, t = m.t, s.t
    for y = 0, MZ_MAX - 1 do
      for x = 0, MZ_MAX - 1 do t[y * MZ_MAX + x] = (x < m.w and y < m.h) and mt[y * MZ_MAX + x] or T_VOID end
    end
    local door_open, tile_nav, sp_at, wall_hp = s.door_open, s.tile_nav, s.sp_at, s.wall_hp
    for i = 0, NCELL - 1 do door_open[i] = 0; tile_nav[i] = 0; sp_at[i] = 0 end
    for i = 0, MAXE - 1 do enemy_zero(s.e[i]) end
    for i = 0, MAXB - 1 do bullet_zero(s.b[i]) end
    for i = 0, MAXG - 1 do pickup_zero(s.g[i]) end
    for i = 0, MAXX - 1 do boom_zero(s.x[i]) end
    for i = 0, MAXZ - 1 do zone_zero(s.z[i]) end
    s.nenemies = 0; s.kills = 0
    s.state = ST_PLAY; s.state_ticks = 0; s.floor_ticks = 0; s.next_floor = 0; s.doors_opened = 0
    s.pilfer_next = 60 * 70
    for i = 0, MZ_MAXAMBUSH - 1 do s.ambush_done[i] = 0 end
    s.fw = m.w * 2; s.fh = m.h * 2
    for y = 0, m.h - 1 do
      for x = 0, m.w - 1 do wall_hp[y * MZ_MAX + x] = mt[y * MZ_MAX + x] == T_BREAK and 2 or 0 end
    end
    nav_build(s)
    for y = 0, m.h - 1 do
      for x = 0, m.w - 1 do
        local tk = mt[y * MZ_MAX + x]
        if tk == T_DOOR or tk == T_BREAK or tk == T_TRAPWALL then tile_block(s, x, y) end
      end
    end
    s.nsp = 0
    -- a tileset's first floor is a breather (a team starting there from the furthest-tileset offer, too): no strength 3
    local breather = s.floor > 1 and s.floor % 20 == 1
    local i = 0
    while i < m.nspawn and s.nsp < MAXSP do
      local ms = m.spawn[i]
      local sp = s.sp[s.nsp]
      local str = ms.str
      if not s.old_mow and breather and str > 2 then str = 2 end
      -- deeper spawners take more hits (the mowing rules: deep floors are harder by their spawners and numbers)
      local hp = 3 * str + (s.old_mow and 0 or 2 * ((s.floor - 1) // 20))
      sp.alive = true; sp.kind = ms.kind; sp.str = str & 255; sp.tx = ms.x; sp.ty = ms.y; sp.hp = hp
      sp.cd = 30 + (f(rf(s) * 90) // 1 | 0); sp.nalive = 0; sp.pulse = 0; sp.x = mz_wx(m, ms.x); sp.y = mz_wz(m, ms.y); sp.nav = 0
      sp.nav = nav_obstacle_add_box(s.nav, sp.x, 0.0, sp.y, F_0_9, 1.5, F_0_9, 0.0)
      sp_at[ms.y * MZ_MAX + ms.x] = s.nsp + 1
      s.nsp = s.nsp + 1
      i = i + 1
    end
    nav_update(s.nav)
    for k = 0, m.nitem - 1 do
      local it = m.item[k]
      drop_item(s, it.kind, it.arg, mz_wx(m, it.x), mz_wz(m, it.y), false)
    end
    -- the players at the start: the first start tile and the tiles round it
    local placed = 0
    for k = 0, MAXP - 1 do
      local p = s.p[k]
      if p.active then
        local x, y
        if placed < m.nstart and m.nstart > 1 then
          x, y = mz_wx(m, m.start[placed][0]), mz_wz(m, m.start[placed][1])
        else
          x, y = f(mz_wx(m, m.start[0][0]) + OX[placed]), f(mz_wz(m, m.start[0][1]) + OY[placed])
        end
        placed = placed + 1
        p.x = x; p.y = y; p.vx = 0.0; p.vy = 0.0; p.face = F_M1_5708; p.at_exit = 0; p.firing = 0; p.shots_out = 0; p.drained = 0; p.stun = 0
        p.fl_kills = 0; p.fl_gold = 0; p.fl_food = 0; p.fl_shot_food = 0; p.fl_keys = 0
        if p.down then p.down = false; p.hp = 1000 end -- a fallen player comes back for the new floor
      end
    end
    build_flow(s)
    for k = 0, m.nmon - 1 do
      local mo = m.mon[k]
      spawn_enemy(s, mo.kind, (not s.old_mow and breather) and (mo.str < 2 and mo.str or 2) or mo.str, mz_wx(m, mo.x), mz_wz(m, mo.y))
    end
    ev(s, st.EV_FLOOR, 0.0, 0.0, 0.0, 0.0, m.floor & 0xff, m.floor >> 8)
  end
end
M.floor_start = floor_start

--@PART2@
return M
