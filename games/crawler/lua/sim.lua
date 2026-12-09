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
--   * The nav geometry is a zeroed cw.buffer (C: a zeroed cw_nav_geom on the stack): the player has no
--     cw_nav_geom for cw.new.
--   * The hash mixes each value's float bits read back through a 4-byte cw.buffer (C: memcpy of a float).
--   * The steps from build_grid on sit inside one function, per_tick (the main chunk holds at most 200 locals).
--   * A C loop body that ends in `continue` is a function that returns (bullet_one, steer, contact), and a
--     struct copied to a local (booms_step's `boom b = *bm`) is a table kept for the purpose.
--   * Where C passes two calls of the rng as arguments of one call (pickup_take's chest drop), the Lua takes them
--     in clang's order, left to right, before the call.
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
  -- (cw.new("cw_nav_geom") is refused by the player, v0.117.8-4: no such struct in its table. The struct is four
  -- CW_ARRAYs, 48 bytes on wasm32, all zero to start: a zeroed block of 64 is the same thing)
  local g = cw.buffer(64)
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

-- (the rest is one function: the module's main chunk holds at most 200 locals)
local function per_tick()
-- ── per tick ─────────────────────────────────────────────────────────

local mz_in = maze.in_
-- C's (int)x of a float (toward zero) and its integer / (toward zero)
local function trunc(v)
  if v >= 0 then return v // 1 | 0 end
  return -((-v) // 1 | 0)
end
local function cdiv(a, b)
  local q = a // b
  if q < 0 and q * b ~= a then q = q + 1 end
  return q
end
local function clampi(v, lo, hi) v = v > lo and v or lo; return v < hi and v or hi end -- CW_CLAMP

local cnt, fill = {}, {}
for i = 0, NCELL do cnt[i] = 0; fill[i] = 0 end
local function build_grid(s)
  local m = s.m
  local W, H = m.w, m.h
  local se = s.e
  for i = 0, NCELL do cnt[i] = 0 end
  for i = 0, MAXE - 1 do
    local e = se[i]
    if e.alive then
      local c = clampi(mz_ty(m, e.y), 0, H - 1) * W + clampi(mz_tx(m, e.x), 0, W - 1) + 1
      cnt[c] = cnt[c] + 1
    end
  end
  for i = 1, W * H do cnt[i] = cnt[i] + cnt[i - 1] end
  local cs = s.cell_start
  for i = 0, W * H do cs[i] = cnt[i] end
  for i = 0, W * H - 1 do fill[i] = cnt[i] end
  local ci = s.cell_idx
  for i = 0, MAXE - 1 do
    local e = se[i]
    if e.alive then
      local c = clampi(mz_ty(m, e.y), 0, H - 1) * W + clampi(mz_tx(m, e.x), 0, W - 1)
      ci[fill[c]] = i
      fill[c] = fill[c] + 1
    end
  end
end
-- fn(s, i, u) for each living monster whose touch reaches within r of (x, y)
local function each_enemy(s, x, y, r, fn, u)
  local m = s.m
  local W, H = m.w, m.h
  local x0, x1 = clampi(mz_tx(m, f(f(x - r) - 1)), 0, W - 1), clampi(mz_tx(m, f(f(x + r) + 1)), 0, W - 1)
  local y0, y1 = clampi(mz_ty(m, f(f(y - r) - 1)), 0, H - 1), clampi(mz_ty(m, f(f(y + r) + 1)), 0, H - 1)
  local cs, ci, se = s.cell_start, s.cell_idx, s.e
  for cy = y0, y1 do
    for cx = x0, x1 do
      local c = cy * W + cx
      for k = cs[c], cs[c + 1] - 1 do
        local i = ci[k]
        local e = se[i]
        if e.alive then
          local dx, dy, rr = f(e.x - x), f(e.y - y), f(r + EK_RADIUS[e.kind])
          if f(f(dx * dx) + f(dy * dy)) <= f(rr * rr) then fn(s, i, u) end
        end
      end
    end
  end
end

local F_0_92 = f(0.92)
local function hurt_player(s, i, dmg, from_kind, fx, fy)
  local p = s.p[i]
  if not p.active or p.down or s.god or p.charm[CH_WARD] > 0 then return end
  local armor = f(CLASS[p.cls].armor * cw_pow(F_0_92, p.elixir[EL_ARMOR]))
  local d = trunc(f(f(dmg * armor) + 0.5))
  if d < 1 then d = 1 end
  p.hp = p.hp - d
  s.hp_lost[i] = s.hp_lost[i] + d; s.damage_taken = s.damage_taken + d
  local dk = (from_kind >= 0 and from_kind < EK_KINDS) and from_kind or EK_KINDS
  s.dmg_kind[dk] = s.dmg_kind[dk] + d
  p.hurt_t = 12
  ev(s, EV_HURT, p.x, p.y, fx, fy, i, from_kind)
  if p.hp <= 0 then
    p.hp = 0; p.down = true; p.down_ticks = 0
    ev(s, EV_DOWN, p.x, p.y, 0.0, 0.0, i, 0); s.falls = s.falls + 1
  end
end

-- a player's shot
local fire
do
  local OLD_CD = { [0] = 24, 20, 22, 12 } -- before the mowing rules (the control)
  local OLD_MAX = { [0] = 2, 2, 2, 3 }
  local F_0_12, F_0_22 = f(0.12), f(0.22)
  local CH_TRIPLE, CH_RAPID, CH_BOUNCE, CH_PIERCE = st.CH_TRIPLE, st.CH_RAPID, st.CH_BOUNCE, st.CH_PIERCE
  function fire(s, i, ax, ay)
    local p = s.p[i]
    local c = CLASS[p.cls]
    local ch = p.charm
    local max_out = (s.old_mow and OLD_MAX[p.cls] or c.shots_max) + (ch[CH_TRIPLE] > 0 and 4 or 0) + (ch[CH_RAPID] > 0 and 1 or 0)
    if p.shots_out >= max_out then return end
    local n = ch[CH_TRIPLE] > 0 and 3 or 1
    local sp = f(c.shot_speed * f(1.0 + f(F_0_12 * p.elixir[EL_SHOTSPEED])))
    local dmg = f((c.shot_dmg + p.elixir[EL_SHOT]) * (ch[CH_GIANT] > 0 and 2.0 or 1.0))
    local a0 = cw_atan2(ay, ax)
    local sb = s.b
    for k = 0, n - 1 do
      local a = f(a0 + (n > 1 and f(f(k - 1.0) * F_0_22) or 0.0))
      for j = 0, MAXB - 1 do
        local b = sb[j]
        if not b.alive then
          local ca, sa = cw_cos(a), cw_sin(a)
          b.alive = true; b.owner = i; b.kind = c.shot_kind; b.bounce = ch[CH_BOUNCE] > 0 and 2 or 0
          b.x = f(p.x + f(ca * F_0_6)); b.y = f(p.y + f(sa * F_0_6)); b.vx = f(ca * sp); b.vy = f(sa * sp)
          b.dmg = dmg; b.tx = 0.0; b.ty = 0.0; b.life = 60 * 3
          b.pierce = ch[CH_PIERCE] > 0 and 4 or (c.shot_kind == SK_AXE and 1 or 0); b.age = 0
          p.shots_out = p.shots_out + 1
          break
        end
      end
    end
    local cd = (s.old_mow and OLD_CD[p.cls] or c.shot_cd) - p.elixir[EL_SHOTSPEED]
    cd = ch[CH_RAPID] > 0 and cdiv(cd, 2) or cd
    p.cd = cd > 5 and cd or 5
    ev(s, EV.SHOT, p.x, p.y, cw_cos(a0), cw_sin(a0), i, c.shot_kind)
  end
end

-- magic: every monster on the screen (the team's view), a third of it at a shot potion
local function magic_blast(s, i, cx, cy, hw, hh, k)
  local p = s.p[i]
  local pw = (CLASS[p.cls].magic + p.elixir[EL_MAGIC]) * 6
  local dmg = trunc(f(pw * k))
  if dmg < 1 then dmg = 1 end
  ev(s, EV.MAGIC, cx, cy, hw, hh, i, k < 1 and 1 or 0)
  local hw2, hh2 = f(hw * 0.5), f(hh * 0.5)
  local se = s.e
  for e = 0, MAXE - 1 do
    local m = se[e]
    if m.alive and not (abs(f(m.x - cx)) > hw or abs(f(m.y - cy)) > hh) then
      if k >= 1 and not line_clear(s, p.x, p.y, m.x, m.y) and (abs(f(m.x - p.x)) > hw2 or abs(f(m.y - p.y)) > hh2) then
        m.hp = m.hp - cdiv(dmg, 2) -- behind walls, far off: half
      else
        m.hp = m.hp - dmg
      end
      m.flash = 8
      if m.kind == EK_DREAD and k >= 1 then m.hp = 0 end -- only magic ends a dread
      if m.hp <= 0 then kill_enemy(s, e, i, f(m.x - cx), f(m.y - cy), true) end
    end
  end
  if k >= 1 and p.cls == CL_MAGE then -- the Mage's magic cracks spawners too: a strength each
    for j = 0, s.nsp - 1 do
      local sp = s.sp[j]
      if sp.alive and abs(f(sp.x - cx)) <= hw and abs(f(sp.y - cy)) <= hh then spawner_hurt(s, j, 3, i) end
    end
  end
end

local function give_charm(s, pi, c)
  local p = s.p[pi]
  c = (c & 0xffffffff) % CH_KINDS
  local ch = p.charm
  if c == CH_FIREBOMBS then
    local v = ch[c] + 4
    ch[c] = v < 9 and v or 9
  else
    local v, cap = ch[c] + CHARM_TICKS[c], CHARM_TICKS[c] * 2
    ch[c] = v < cap and v or cap
  end
end
M.give_charm = give_charm

local pickup_take
do
  local F_0_4_, F_1_2_ = F_0_4, F_1_2
  local IT_CUP, IT_CHEST, IT_CHEST_TRAP, IT_ROAST, IT_BREAD, IT_FLAGON, IT_PLATE, IT_ELIXIR =
    st.IT_CUP, st.IT_CHEST, st.IT_CHEST_TRAP, st.IT_ROAST, st.IT_BREAD, st.IT_FLAGON, st.IT_PLATE, st.IT_ELIXIR
  local function food(s, p, hp) p.hp = p.hp + hp; s.food_eaten = s.food_eaten + 1; p.fl_food = p.fl_food + 1 end
  function pickup_take(s, pi, gi)
    local p, g = s.p[pi], s.g[gi]
    local fortune = p.charm[CH_FORTUNE] > 0 and 2 or 1
    local kind = g.kind
    if kind == IT_KEY then
      if p.keys >= 9 then return end
      p.keys = p.keys + 1; p.fl_keys = p.fl_keys + 1
    elseif kind == IT_POTION then
      if p.potions >= 9 then return end
      p.potions = p.potions + 1
    elseif kind == IT_GOLD then
      p.score = p.score + 100 * fortune; p.fl_gold = p.fl_gold + 100 * fortune; ev(s, EV.TREASURE, g.x, g.y, 0.0, 0.0, pi, 0)
    elseif kind == IT_CUP then
      p.score = p.score + 250 * fortune; p.fl_gold = p.fl_gold + 250 * fortune; ev(s, EV.TREASURE, g.x, g.y, 0.0, 0.0, pi, 1)
    elseif kind == IT_CHEST or kind == IT_CHEST_TRAP then
      p.score = p.score + 500 * fortune; p.fl_gold = p.fl_gold + 500 * fortune
      ev(s, EV.CHEST, g.x, g.y, 0.0, 0.0, pi, kind == IT_CHEST_TRAP and 1 or 0)
      if kind == IT_CHEST_TRAP then -- a trap: monsters burst out
        local mk = s.nsp ~= 0 and s.sp[0].kind or EK_GHOUL
        local str = clampi(1 + s.floor // 30, 1, 3)
        for k = 0, 5 do spawn_enemy(s, mk, str, f(g.x + f(cw_cos(k) * F_1_2_)), f(g.y + f(cw_sin(k) * F_1_2_))) end
      elseif rf(s) < F_0_4_ then
        local it = rf(s) < 0.5 and IT_POTION or IT_CHARM -- (C's arguments in order, as clang takes them: left to right)
        drop_item(s, it, rng_u32(s.rng) % CH_KINDS, g.x, f(g.y + F_0_8), true)
      end
    elseif kind == IT_ROAST then food(s, p, 100)
    elseif kind == IT_BREAD then food(s, p, 50)
    elseif kind == IT_FLAGON then food(s, p, 100)
    elseif kind == IT_PLATE then food(s, p, 200)
    elseif kind == IT_ELIXIR then
      local e = g.arg % EL_KINDS
      local v = p.elixir[e] + 1
      p.elixir[e] = v < 4 and v or 4
      ev(s, EV.ELIXIR, g.x, g.y, 0.0, 0.0, pi, g.arg)
    elseif kind == IT_CHARM then
      give_charm(s, pi, g.arg); ev(s, EV.CHARM, g.x, g.y, 0.0, 0.0, pi, g.arg)
    end
    ev(s, EV.PICK, g.x, g.y, 0.0, 0.0, pi, g.kind)
    g.alive = false
  end
end

-- open the door group touching tile (x, y)
local open_door
do
  local qx, qy = {}, {}
  for i = 0, NCELL - 1 do qx[i] = 0; qy[i] = 0 end
  function open_door(s, x, y, pi)
    local qh, qt = 0, 0
    qx[qt] = x; qy[qt] = y; qt = qt + 1
    local t, m = s.t, s.m
    t[y * MZ_MAX + x] = T_FLOOR + 100 -- seen
    local cx, cy, n = 0.0, 0.0, 0
    while qh < qt do
      local cx_, cy_ = qx[qh], qy[qh]
      qh = qh + 1
      for d = 0, 3 do
        local nx, ny = cx_ + DX4[d], cy_ + DY4[d]
        if mz_in(m, nx, ny) and t[ny * MZ_MAX + nx] == T_DOOR then
          t[ny * MZ_MAX + nx] = T_FLOOR + 100; qx[qt] = nx; qy[qt] = ny; qt = qt + 1
        end
      end
    end
    for k = 0, qt - 1 do
      tile_open(s, qx[k], qy[k])
      s.door_open[qy[k] * MZ_MAX + qx[k]] = 1
      cx = f(cx + mz_wx(m, qx[k])); cy = f(cy + mz_wz(m, qy[k])); n = n + 1
    end
    s.doors_opened = s.doors_opened + 1
    ev(s, EV.DOOR, f(cx / n), f(cy / n), n + 0.0, 0.0, pi, 0)
  end
end

local function alive_players(s)
  local n = 0
  local sp = s.p
  for i = 0, MAXP - 1 do
    local p = sp[i]
    if p.active and not p.down then n = n + 1 end
  end
  return n
end
M.alive_players = alive_players
local function player_leads(s, i)
  local sp = s.p
  local p = sp[i]
  if not p.active or p.down then return false end
  if p.idle < IDLE_TICKS or s.idle_anchor then return true end
  for k = 0, MAXP - 1 do -- left behind, unless nobody plays
    local q = sp[k]
    if q.active and not q.down and q.idle < IDLE_TICKS then return false end
  end
  return true
end
M.player_leads = player_leads

local player_step
do
  local F_0_08, F_1_4, F_0_55, F_1_25, F_0_95, F_0_18, F_1EM6, F_0_2618, F_0_12_ = f(0.08), f(1.4), f(0.55), f(1.25), f(0.95), f(0.18), f(1e-6), f(0.2618), f(0.12)
  local F_0_64 = f(F_0_8 * F_0_8)
  local TW2, TH2 = f(2 * TETHER_HW), f(2 * TETHER_HH)
  local TOX = { [0] = 0.0, f(0.45), f(-0.45), 0.0 } -- the teleported team, a step apart
  local TOY = { [0] = 0.0, F_0_3, F_0_3, f(-0.45) }
  local H = f(MZ_TILE * 0.5)
  local CH_HASTE, CH_LODESTONE, CH_EMBERS = st.CH_HASTE, st.CH_LODESTONE, st.CH_EMBERS
  local IT_CHEST, IT_CHEST_TRAP = st.IT_CHEST, st.IT_CHEST_TRAP
  local EV_SPAWN_ = EV_SPAWN
  function player_step(s, i, inp)
    local sp_ = s.p
    local p = sp_[i]
    if not p.active then return end
    if p.down then
      p.down_ticks = p.down_ticks + 1
      if inp.join and p.down_ticks > 120 and alive_players(s) > 0 then -- back in, beside a friend, with fresh health
        for k = 0, MAXP - 1 do
          local q = sp_[k]
          if k ~= i and q.active and not q.down then p.x = q.x; p.y = q.y; break end
        end
        p.down = false; p.hp = 1000; p.score = cdiv(p.score, 2); p.inv = 120; p.idle = 0
        ev(s, EV.REJOIN, p.x, p.y, 0.0, 0.0, i, 0)
      end
      return
    end
    local c = CLASS[p.cls]
    local ch = p.charm
    do -- any touch of the controls: this player plays (a seat nobody plays is left behind, IDLE_TICKS)
      local l2 = f(f(inp.mx * inp.mx) + f(inp.my * inp.my))
      if l2 > 0.0625 or inp.fire or inp.magic or inp.magic_held or inp.join then p.idle = 0
      elseif p.idle < IDLE_TICKS * 1000 then p.idle = p.idle + 1 end
    end
    if s.tick % 72 == 0 and not s.god then p.hp = p.hp - 1 end -- the clock: one every 1.2 s
    if p.hp <= 0 and not p.down then
      p.hp = 0; p.down = true; p.down_ticks = 0
      ev(s, EV_DOWN, p.x, p.y, 0.0, 0.0, i, 0); s.falls = s.falls + 1
      return
    end
    if p.cd > 0 then p.cd = p.cd - 1 end
    if p.melee_cd > 0 then p.melee_cd = p.melee_cd - 1 end
    if p.inv > 0 then p.inv = p.inv - 1 end
    if p.hurt_t > 0 then p.hurt_t = p.hurt_t - 1 end
    for k = 0, CH_KINDS - 1 do
      if k ~= CH_FIREBOMBS and ch[k] > 0 then ch[k] = ch[k] - 1 end
    end
    if p.stun > 0 then p.stun = p.stun - 1; p.vx = f(p.vx * F_0_8); p.vy = f(p.vy * F_0_8); return end
    local mx, my = inp.mx, inp.my
    local ml = f(sqrt(f(f(mx * mx) + f(my * my))))
    if ml > 1 then mx = f(mx / ml); my = f(my / ml); ml = 1.0 end
    if ml > 0.25 then p.face = cw_atan2(my, mx) end
    -- hold fire: stand and shoot the way you face (turning with the stick)
    p.firing = inp.fire and p.firing + 1 or 0
    local sp = f(f(c.speed * f(1.0 + f(F_0_08 * p.elixir[EL_SPEED]))) * (ch[CH_HASTE] > 0 and F_1_4 or 1.0))
    if inp.fire then
      mx = 0.0; my = 0.0
      if p.cd <= 0 then fire(s, i, cw_cos(p.face), cw_sin(p.face)) end
    end
    if inp.magic then
      if ch[CH_FIREBOMBS] > 0 then -- a firebomb first: thrown the way you face
        ch[CH_FIREBOMBS] = ch[CH_FIREBOMBS] - 1
        local sb = s.b
        for j = 0, MAXB - 1 do
          local b = sb[j]
          if not b.alive then
            local tx, ty = f(p.x + f(cw_cos(p.face) * 7)), f(p.y + f(cw_sin(p.face) * 7))
            b.alive = true; b.owner = i; b.kind = SK_FIREBOMB; b.bounce = 0; b.x = p.x; b.y = p.y
            b.vx = f(f(tx - p.x) / F_0_6); b.vy = f(f(ty - p.y) / F_0_6); b.dmg = 20.0; b.tx = tx; b.ty = ty; b.life = 36; b.pierce = 0; b.age = 0
            ev(s, EV.FIREBOMB, p.x, p.y, tx, ty, i, 0)
            break
          end
        end
      elseif p.potions > 0 then
        p.potions = p.potions - 1
        s.potions_used = s.potions_used + 1
        magic_blast(s, i, s.cam_x, s.cam_y, VIEW_HW, VIEW_HH, 1.0)
      end
    end
    p.vx = f(p.vx + f(f(f(mx * sp) - p.vx) * F_0_4))
    p.vy = f(p.vy + f(f(f(my * sp) - p.vy) * F_0_4))
    local nx, ny = f(p.x + f(p.vx / 60.0)), f(p.y + f(p.vy / 60.0))
    -- the team on one screen: nobody past its edge (a player left behind holds nobody back: the screen carries them)
    local lo_x, hi_x, lo_y, hi_y = F_M1E9, F_1E9, F_M1E9, F_1E9
    for k = 0, MAXP - 1 do
      if k ~= i and player_leads(s, k) then
        local q = sp_[k]
        local v = f(q.x - TW2); if not (lo_x > v) then lo_x = v end
        v = f(q.x + TW2); if not (hi_x < v) then hi_x = v end
        v = f(q.y - TH2); if not (lo_y > v) then lo_y = v end
        v = f(q.y + TH2); if not (hi_y < v) then hi_y = v end
      end
    end
    if nx < lo_x and nx < p.x then nx = p.x end
    if nx > hi_x and nx > p.x then nx = p.x end
    if ny < lo_y and ny < p.y then ny = p.y end
    if ny > hi_y and ny > p.y then ny = p.y end
    -- players are solid to each other, softly
    for k = 0, MAXP - 1 do
      local q = sp_[k]
      if k ~= i and q.active and not q.down then
        local dx, dy = f(nx - q.x), f(ny - q.y)
        local d2 = f(f(dx * dx) + f(dy * dy))
        if d2 < 0.5625 and d2 > F_1EM6 then
          local d = f(sqrt(d2))
          local push = f(f(0.75 - d) * 0.5)
          nx = f(nx + f(f(dx / d) * push)); ny = f(ny + f(f(dy / d) * push))
        end
      end
    end
    -- walls: the player's box pushed out of every solid tile it overlaps, along the shallower side (so it slides along
    -- walls and round corners, and is never left inside one); a door bumped with a key in hand opens
    local R = ch[CH_GIANT] > 0 and F_0_55 or F_0_4
    local m, t = s.m, s.t
    if p.keys > 0 and ml > 0.25 then -- a key in hand opens a door within reach the way you walk
      local reach = f(R + F_0_6)
      local HR = f(H + reach)
      local x0, x1, y0, y1 = mz_tx(m, f(p.x - reach)), mz_tx(m, f(p.x + reach)), mz_ty(m, f(p.y - reach)), mz_ty(m, f(p.y + reach))
      local ty = y0
      while ty <= y1 and p.keys > 0 do
        local tx = x0
        while tx <= x1 and p.keys > 0 do
          if mz_in(m, tx, ty) and t[ty * MZ_MAX + tx] == T_DOOR then
            local dx, dy = f(mz_wx(m, tx) - p.x), f(mz_wz(m, ty) - p.y)
            if not (abs(dx) > HR or abs(dy) > HR or f(f(dx * mx) + f(dy * my)) <= 0) then
              p.keys = p.keys - 1; s.keys_used = s.keys_used + 1
              open_door(s, tx, ty, i)
            end
          end
          tx = tx + 1
        end
        ty = ty + 1
      end
    end
    local HR = f(H + R)
    for _ = 0, 2 do
      local x0, x1, y0, y1 = mz_tx(m, f(nx - R)), mz_tx(m, f(nx + R)), mz_ty(m, f(ny - R)), mz_ty(m, f(ny + R))
      local moved = false
      for ty = y0, y1 do
        for tx = x0, x1 do
          if sim_solid(s, tx, ty) then
            if mz_in(m, tx, ty) and t[ty * MZ_MAX + tx] == T_DOOR and p.keys > 0 then
              p.keys = p.keys - 1; s.keys_used = s.keys_used + 1
              open_door(s, tx, ty, i)
            else
              local dx, dy = f(nx - mz_wx(m, tx)), f(ny - mz_wz(m, ty))
              local ox, oy = f(HR - abs(dx)), f(HR - abs(dy))
              if not (ox <= 0 or oy <= 0) then
                if ox < oy then nx = f(nx + (dx < 0 and -ox or ox)); p.vx = 0.0
                else ny = f(ny + (dy < 0 and -oy or oy)); p.vy = 0.0 end
                moved = true
              end
            end
          end
        end
      end
      if not moved then break end
    end
    -- a push (a friend, a wall) never carries anyone past the screen's edge: then the step does not happen
    local out = (nx < lo_x and nx < p.x) or (nx > hi_x and nx > p.x) or (ny < lo_y and ny < p.y) or (ny > hi_y and ny > p.y)
    if not out then p.x = nx; p.y = ny
    else p.vx = 0.0; p.vy = 0.0 end
    -- melee: walking into a monster fights it (the Brute cleaves round in front)
    if ml > 0.25 and not inp.fire and p.melee_cd <= 0 then
      local fx, fy = cw_cos(p.face), cw_sin(p.face)
      local hits = 0
      local brute = p.cls == CL_BRUTE
      local reach = f((brute and F_1_25 or F_0_95) * (ch[CH_GIANT] > 0 and F_1_4 or 1.0))
      local arc = brute and F_0_2 or F_0_55
      local most = brute and 4 or 1
      local se = s.e
      local e = 0
      while e < MAXE and hits < most do
        local o = se[e]
        if o.alive and not hexer_hidden(s, o) then
          local dx, dy = f(o.x - p.x), f(o.y - p.y)
          local d2, rr = f(f(dx * dx) + f(dy * dy)), f(reach + EK_RADIUS[o.kind])
          if not (d2 > f(rr * rr)) then
            local d = f(sqrt(d2))
            if not (d > F_0_05 and f(f(f(dx * fx) + f(dy * fy)) / d) < arc) then
              local dmg = (c.melee + p.elixir[EL_MELEE]) * (ch[CH_GIANT] > 0 and 3 or 1)
              if o.kind == EK_DREAD then
                o.kx = f(o.kx + f(fx * F_0_2)); o.ky = f(o.ky + f(fy * F_0_2)); hits = hits + 1
              else
                o.hp = o.hp - dmg; o.flash = 6
                o.kx = f(o.kx + f(fx * F_0_08)); o.ky = f(o.ky + f(fy * F_0_08))
                hits = hits + 1
                ev(s, EV.MELEE, o.x, o.y, fx, fy, i, p.cls)
                if o.hp <= 0 then kill_enemy(s, e, i, f(fx * 8), f(fy * 8), true) end
              end
            end
          end
        end
        e = e + 1
      end
      local rr = f(reach + F_0_9)
      local rr2 = f(rr * rr)
      local j = 0
      while j < s.nsp and hits == 0 do -- or a spawner in front
        local sp = s.sp[j]
        local dx, dy = f(sp.x - p.x), f(sp.y - p.y)
        if sp.alive and f(f(dx * dx) + f(dy * dy)) < rr2 and f(f(dx * fx) + f(dy * fy)) > 0 then
          spawner_hurt(s, j, c.melee + p.elixir[EL_MELEE], i); hits = hits + 1; ev(s, EV.MELEE, sp.x, sp.y, fx, fy, i, p.cls)
        end
        j = j + 1
      end
      if hits ~= 0 then p.melee_cd = c.melee_cd end
    end
    -- what lies on the floor: walk over it
    local lr = ch[CH_LODESTONE] > 0 and 10.0 or 0.0
    local lr2 = f(lr * lr)
    local sg = s.g
    for k = 0, MAXG - 1 do
      local g = sg[k]
      if g.alive then
        local dx, dy = f(g.x - p.x), f(g.y - p.y)
        local d2 = f(f(dx * dx) + f(dy * dy))
        if lr > 0 and d2 < lr2 and d2 > 0.5 and g.kind ~= IT_CHEST and g.kind ~= IT_CHEST_TRAP then -- the lodestone pulls
          local d = f(sqrt(d2))
          g.x = f(g.x - f(f(dx / d) * F_0_18)); g.y = f(g.y - f(f(dy / d) * F_0_18))
        end
        if d2 < F_0_64 then pickup_take(s, i, k) end
      end
    end
    -- the floor's features under the player
    local tx, ty = mz_tx(m, p.x), mz_ty(m, p.y)
    for k = 0, m.ntrap - 1 do
      local tr = m.trap[k]
      if tr[0] == tx and tr[1] == ty and tr[2] ~= 0 then
        local grp = tr[2]
        local tg = m.tgroup
        for y = 0, m.h - 1 do
          for x = 0, m.w - 1 do
            local cc = y * MZ_MAX + x
            if t[cc] == T_TRAPWALL and tg[cc] == grp then tile_open(s, x, y); s.door_open[cc] = 1 end
          end
        end
        tr[2] = 0
        ev(s, EV.TRAP, p.x, p.y, 0.0, 0.0, i, grp)
      end
    end
    if m.ntele >= 2 and p.inv <= 0 then
      local tele = m.tele
      for k = 0, m.ntele - 1 do
        if tele[k][0] == tx and tele[k][1] == ty then
          local best, bd = -1, F_1E9
          for j = 0, m.ntele - 1 do
            if j ~= k then
              local dx, dy = f(tele[j][0] - tx), f(tele[j][1] - ty)
              local d = f(f(dx * dx) + f(dy * dy))
              if d < bd then bd = d; best = j end
            end
          end
          if best >= 0 then
            -- the whole team goes (one screen holds everyone), each to the pad's middle, a step apart; nobody is sent
            -- back while their inv runs
            local dx, dy = mz_wx(m, tele[best][0]), mz_wz(m, tele[best][1])
            local n = 0
            for kk = 0, MAXP - 1 do
              local q = sp_[kk]
              if q.active and not q.down then
                local ox, oy = q.x, q.y
                q.x = f(dx + TOX[n]); q.y = f(dy + TOY[n]); n = n + 1
                q.inv = 90
                ev(s, EV.TELEPORT, ox, oy, q.x, q.y, kk, 0)
              end
            end
          end
          break
        end
      end
    end
    for k = 0, m.nambush - 1 do -- a room that springs: monsters rise out of the floor all round it
      local a = m.ambush[k]
      if s.ambush_done[k] == 0 and not (abs(tx - a[0]) > 1 or abs(ty - a[1]) > 1) then
        s.ambush_done[k] = 1
        local made = 0
        local ax, ay = mz_wx(m, a[0]), mz_wz(m, a[1])
        local ring = 3
        while ring <= 6 and made < a[4] do
          local tt = 0
          while tt < 24 and made < a[4] do
            local ang = f(f(tt * F_0_2618) + ring)
            local x, y = f(ax + f(f(cw_cos(ang) * ring) * F_1_6)), f(ay + f(f(cw_sin(ang) * ring) * F_1_6))
            if not sim_wall_at(s, x, y) and spawn_enemy(s, a[2], a[3], x, y) >= 0 then
              made = made + 1; ev(s, EV_SPAWN_, x, y, x, y, a[2], a[3])
            end
            tt = tt + 1
          end
          ring = ring + 1
        end
        ev(s, EV.AMBUSH, ax, ay, 0.0, 0.0, i, made)
      end
    end
    for k = 0, m.nexit - 1 do
      local ex = m.exit[k]
      if ex[0] == tx and ex[1] == ty and s.state == ST_PLAY then
        s.state = ST_EXIT; s.state_ticks = 0
        s.next_floor = s.floor + ex[2]
        p.at_exit = 1
        ev(s, EV.EXIT, p.x, p.y, 0.0, 0.0, i, ex[2])
      end
    end
    if ch[CH_EMBERS] > 0 then p.ember_a = f(p.ember_a + F_0_12_) end
  end
end

-- a shot meets a monster
local bctx = { b = 0, stop = false }
local bullet_hit
do
  local F_0_004, F_0_006 = f(0.004), f(0.006)
  local CH_FROST, CH_CHAIN = st.CH_FROST, st.CH_CHAIN
  function bullet_hit(s, i, c)
    local b = s.b[c.b]
    if c.stop or not b.alive then return end
    local se = s.e
    local e = se[i]
    if not e.alive or hexer_hidden(s, e) then return end
    local p = s.p[b.owner]
    if e.kind == EK_DREAD then -- shots only push a dread back
      e.kx = f(e.kx + f(b.vx * F_0_004)); e.ky = f(e.ky + f(b.vy * F_0_004)); e.flash = 3
      ev(s, EV_HIT, b.x, b.y, b.vx, b.vy, e.kind, b.kind)
      b.alive = false; c.stop = true
      return
    end
    local had, dmg = e.hp, trunc(f(b.dmg + 0.5))
    e.hp = e.hp - dmg
    e.flash = 5
    e.kx = f(e.kx + f(f(b.vx * F_0_006) / e.str)); e.ky = f(e.ky + f(f(b.vy * F_0_006) / e.str))
    if not s.old_mow and e.hp > 0 and e.stag_cd <= 0 and e.kind ~= EK_OGRE then -- a survivor reels (an ogre never): knocked back, held 8 ticks, its wind-up undone
      e.kx = f(e.kx + f(f(b.vx * F_0_01) / e.str)); e.ky = f(e.ky + f(f(b.vy * F_0_01) / e.str))
      e.stag = 8; e.stag_cd = 30
      if e.atk > 0 and e.atk <= MEL[e.kind].windup then e.atk = 0; e.atk_cd = 6 end
    end
    if p.charm[CH_FROST] > 0 then
      if e.slow > 0 then e.frozen = 90 end
      e.slow = 150
    end
    ev(s, EV_HIT, b.x, b.y, b.vx, b.vy, e.kind, b.kind)
    if p.charm[CH_CHAIN] > 0 then -- the hit arcs on to three more within 4 m
      local n, k = 0, 0
      while k < MAXE and n < 3 do
        local o = se[k]
        if o.alive and o ~= e and o.kind ~= EK_DREAD then
          local dx, dy = f(o.x - e.x), f(o.y - e.y)
          if not (f(f(dx * dx) + f(dy * dy)) > 16) then
            o.hp = o.hp - 1; o.flash = 4; n = n + 1
            ev(s, EV.ARC, e.x, e.y, o.x, o.y, b.owner, 0)
            if o.hp <= 0 then kill_enemy(s, k, b.owner, dx, dy, true) end
          end
        end
        k = k + 1
      end
    end
    if b.kind == SK_FIRE then queue_boom(s, b.x, b.y, s.old_mow and F_1_2 or F_1_6, 1.0, 0, b.owner, false) end -- the fireball bursts
    if e.hp <= 0 then kill_enemy(s, i, b.owner, b.vx, b.vy, true) end
    -- a kill with damage to spare goes on through the line with what is left (the mowing rules)
    if not s.old_mow and e.hp <= 0 and dmg > had and b.kind ~= SK_FIRE then b.dmg = f(b.dmg - had); return end
    local pv = b.pierce
    b.pierce = pv - 1
    if pv <= 0 then b.alive = false; c.stop = true end
  end
end

local function bullet_end(s, b)
  if b.owner < MAXP then
    local p = s.p[b.owner]
    if p.shots_out > 0 then p.shots_out = p.shots_out - 1 end
  end
  b.alive = false
end

local bullets_step
do
  local F_4_5, F_1_44, F_0_3025, F_0_34, F_0_15_ = f(4.5), f(F_1_2 * F_1_2), f(f(0.55) * f(0.55)), f(0.34), f(0.15)
  local F_0_18 = f(0.18)
  local CH_SEEKER = st.CH_SEEKER
  local IT_BREAD, IT_FLAGON = st.IT_BREAD, st.IT_FLAGON
  local function bullet_one(s, j, b)
    b.age = b.age + 1
    local owner = b.owner
    if b.kind == SK_LOB or b.kind == SK_FIREBOMB then -- lobbed over walls: lands where it was aimed
      b.x = f(b.x + f(b.vx / 60.0)); b.y = f(b.y + f(b.vy / 60.0))
      b.life = b.life - 1
      if b.life > 0 then return end
      if b.kind == SK_FIREBOMB then queue_boom(s, b.tx, b.ty, F_4_5, b.dmg, 0, owner, true)
      else
        ev(s, EV.LOB_LAND, b.tx, b.ty, F_1_2, 0.0, 0, 0)
        local sp = s.p
        for k = 0, MAXP - 1 do
          local p = sp[k]
          local dx, dy = f(p.x - b.tx), f(p.y - b.ty)
          if p.active and not p.down and f(f(dx * dx) + f(dy * dy)) < F_1_44 then hurt_player(s, k, b.dmg, EK_SLINGER, dx, dy) end
        end
        local sz = s.z
        for k = 0, MAXZ - 1 do
          local z = sz[k]
          if not z.alive then
            z.alive = true; z.kind = 1; z.x = b.tx; z.y = b.ty; z.r = 1.0; z.life = 120
            break
          end
        end
      end
      bullet_end(s, b)
      return
    end
    if owner < MAXP and b.kind ~= SK_FIREBOMB and s.p[owner].charm[CH_SEEKER] > 0 and b.age > 4 then -- seekers curve to the nearest
      local spd = f(sqrt(f(f(b.vx * b.vx) + f(b.vy * b.vy))))
      local fx, fy, bd = f(b.vx / spd), f(b.vy / spd), 100.0
      local best = -1
      local se = s.e
      for k = 0, MAXE - 1, 2 do
        local e = se[k]
        if e.alive then
          local dx, dy = f(e.x - b.x), f(e.y - b.y)
          local d = f(f(dx * dx) + f(dy * dy))
          if d < bd and f(f(dx * fx) + f(dy * fy)) > f(F_0_4 * f(sqrt(d))) then bd = d; best = k end
        end
      end
      if best >= 0 then
        local dx, dy = f(se[best].x - b.x), f(se[best].y - b.y)
        local l = f(sqrt(f(f(dx * dx) + f(dy * dy))))
        b.vx = f(b.vx + f(f(f(f(dx / l) * spd) - b.vx) * F_0_18)); b.vy = f(b.vy + f(f(f(f(dy / l) * spd) - b.vy) * F_0_18))
      end
    end
    local ox, oy = b.x, b.y
    b.x = f(b.x + f(b.vx / 60.0)); b.y = f(b.y + f(b.vy / 60.0))
    b.life = b.life - 1
    if b.life <= 0 then bullet_end(s, b); return end
    local m = s.m
    local tx, ty = mz_tx(m, b.x), mz_ty(m, b.y)
    if sim_solid(s, tx, ty) then
      local bounced = false
      local inside = mz_in(m, tx, ty)
      local c = ty * MZ_MAX + tx
      if inside and s.sp_at[c] ~= 0 and owner < MAXP then spawner_hurt(s, s.sp_at[c] - 1, trunc(f(b.dmg + 0.5)), owner)
      elseif inside and s.t[c] == T_BREAK and owner < MAXP then
        if s.wall_hp[c] > 0 then
          s.wall_hp[c] = s.wall_hp[c] - 1
          if s.wall_hp[c] == 0 then tile_open(s, tx, ty); ev(s, EV.WALL_BREAK, mz_wx(m, tx), mz_wz(m, ty), 0.0, 0.0, owner, 0) end
        end
      elseif b.bounce > 0 then -- glance off: back the way it came on the axis it struck
        local otx, oty = mz_tx(m, ox), mz_ty(m, oy)
        if otx ~= tx then b.vx = -b.vx end
        if oty ~= ty then b.vy = -b.vy end
        b.x = ox; b.y = oy; b.bounce = b.bounce - 1
        bounced = true
        ev(s, EV.BOUNCE, ox, oy, 0.0, 0.0, owner, 0)
      end
      if not bounced then
        if b.kind == SK_FIRE then queue_boom(s, ox, oy, F_1_2, 1.0, 0, owner, false)
        else ev(s, EV_HIT, ox, oy, b.vx, b.vy, 255, b.kind) end
        bullet_end(s, b)
      end
      return
    end
    local sp = s.p
    if owner >= MAXP then -- a monster's shot: the players
      for k = 0, MAXP - 1 do
        local p = sp[k]
        local dx, dy = f(p.x - b.x), f(p.y - b.y)
        if p.active and not p.down and not (f(f(dx * dx) + f(dy * dy)) > F_0_3025) then
          hurt_player(s, k, b.dmg, b.kind == SK_HEX and EK_HEXER or EK_IMP, b.vx, b.vy)
          b.alive = false
          break
        end
      end
      return
    end
    -- a player's shot: food and potions break, other players are stunned, monsters are hit
    local sg = s.g
    for k = 0, MAXG - 1 do
      local g = sg[k]
      if g.alive and (g.kind == IT_BREAD or g.kind == IT_FLAGON or g.kind == IT_POTION) then
        local dx, dy = f(g.x - b.x), f(g.y - b.y)
        if not (f(f(dx * dx) + f(dy * dy)) > 0.25) then
          g.alive = false
          if g.kind == IT_POTION then
            magic_blast(s, owner, g.x, g.y, 5.0, 5.0, F_0_34); ev(s, EV.POTION_BREAK, g.x, g.y, 0.0, 0.0, owner, 0)
          else
            ev(s, EV.FOOD_BREAK, g.x, g.y, 0.0, 0.0, owner, g.kind); sp[owner].fl_shot_food = sp[owner].fl_shot_food + 1
          end
          bullet_end(s, b)
          break
        end
      end
    end
    if not b.alive then return end
    for k = 0, MAXP - 1 do
      local p = sp[k]
      local dx, dy = f(p.x - b.x), f(p.y - b.y)
      if k ~= owner and p.active and not p.down and not (f(f(dx * dx) + f(dy * dy)) > 0.25) then
        if p.stun > 0 or p.inv > 0 then bullet_end(s, b); break end -- a second stun waits: a friend never locks you down
        p.stun = 24; p.inv = 24 + 60
        ev(s, EV.STUN, p.x, p.y, 0.0, 0.0, k, owner)
        bullet_end(s, b)
        break
      end
    end
    if not b.alive then return end
    bctx.b = j; bctx.stop = false
    each_enemy(s, b.x, b.y, F_0_15_, bullet_hit, bctx)
    if not b.alive and owner < MAXP and sp[owner].shots_out > 0 then sp[owner].shots_out = sp[owner].shots_out - 1 end
  end
  function bullets_step(s)
    local sb = s.b
    for j = 0, MAXB - 1 do
      local b = sb[j]
      if b.alive then bullet_one(s, j, b) end
    end
  end
end

local boom_hit
do
  local F_0_15 = f(0.15)
  function boom_hit(s, i, bm)
    local e = s.e[i]
    if e.kind == EK_DREAD then return end
    local dx, dy = f(e.x - bm.x), f(e.y - bm.y)
    local d2 = f(f(dx * dx) + f(dy * dy))
    local d = f(1 - f(d2 / f(bm.r * bm.r)))
    d = d < F_0_3 and F_0_3 or d > 1 and 1.0 or d -- cw_clampf
    local h = trunc(f(f(bm.dmg * d) + 0.5))
    e.hp = e.hp - (h > 1 and h or 1)
    e.flash = 6
    local l = f(sqrt(d2))
    if l > F_0_01 then e.kx = f(e.kx + f(f(f(dx / l) * F_0_15) * d)); e.ky = f(e.ky + f(f(f(dy / l) * F_0_15) * d)) end
    if e.hp <= 0 then kill_enemy(s, i, bm.owner, f(dx * 6), f(dy * 6), true) end
  end
end
local bcopy = { x = 0.0, y = 0.0, r = 0.0, dmg = 0.0, delay = 0, owner = 0, big = false } -- C's `boom b = *bm`
local function booms_step(s)
  local sx = s.x
  for i = 0, MAXX - 1 do
    local bm = sx[i]
    if bm.r ~= 0 then
      local dl = bm.delay
      bm.delay = dl - 1
      if not (dl > 0) then
        local b = bcopy
        b.x = bm.x; b.y = bm.y; b.r = bm.r; b.dmg = bm.dmg; b.delay = bm.delay; b.owner = bm.owner; b.big = bm.big
        bm.r = 0.0
        s.nboom_total = s.nboom_total + 1
        ev(s, st.EV_BOOM, b.x, b.y, b.r, 0.0, b.big and 1 or 0, b.owner)
        each_enemy(s, b.x, b.y, b.r, boom_hit, b)
        if b.big then
          local r2 = f(b.r * b.r)
          for k = 0, s.nsp - 1 do
            local sp = s.sp[k]
            local dx, dy = f(sp.x - b.x), f(sp.y - b.y)
            if sp.alive and f(f(dx * dx) + f(dy * dy)) < r2 then spawner_hurt(s, k, 3, b.owner) end
          end
        end
      end
    end
  end
end

local function zones_step(s)
  local sz, sp = s.z, s.p
  for i = 0, MAXZ - 1 do
    local z = sz[i]
    if z.alive then
      z.life = z.life - 1
      if z.life <= 0 then z.alive = false
      elseif s.tick % 20 == 0 then
        local r2 = f(z.r * z.r)
        for k = 0, MAXP - 1 do
          local p = sp[k]
          local dx, dy = f(p.x - z.x), f(p.y - z.y)
          if p.active and not p.down and f(f(dx * dx) + f(dy * dy)) < r2 then hurt_player(s, k, 2.0, z.kind == 0 and EK_BLOATER or EK_SLINGER, 0.0, 0.0) end
        end
      end
    end
  end
end

-- the monsters' turn
local enemies_step
do
  local F_1_1, F_0_75, F_0_82, F_0_42, F_0_0004, F_DT = f(1.1), f(0.75), f(0.82), f(0.42), f(0.0004), f(1.0 / 60.0)
  local SK_HEX_ = SK_HEX
  local IT_GOLD_ = IT_GOLD
  local CH_SHROUD_, CH_REPULSE_ = CH_SHROUD, CH_REPULSE
  -- one monster's steering (C's first loop's body; a return is its continue)
  local function steer(s, i, e)
    e.age = e.age + 1
    local best, bd = -1, F_1E9
    local sp_ = s.p
    for k = 0, MAXP - 1 do
      local p = sp_[k]
      if not (not p.active or p.down or (p.charm[CH_SHROUD_] > 0 and k ~= e.tgt)) then
        local dx, dy = f(p.x - e.x), f(p.y - e.y)
        local d = f(f(dx * dx) + f(dy * dy))
        if d < bd then bd = d; best = k end
      end
    end
    local vx, vy, sp = 0.0, 0.0, e.speed
    local kind = e.kind
    if kind == EK_PILFERER and e.carry >= 0 then -- away to the exit with the loot
      local ok, ax, ay = flow_step(s, s.eflow, e.x, e.y)
      if not ok then -- there: gone
        e.carry = -1
        kill_enemy(s, i, -1, 0.0, 0.0, false)
        return
      end
      vx, vy = ax, ay
      sp = f(sp * F_1_1)
    elseif best >= 0 then
      local p = sp_[best]
      local d = f(sqrt(bd))
      local sight = d < 9 and line_clear(s, e.x, e.y, p.x, p.y)
      if sight or d < 1.5 then
        if d > F_0_01 then vx = f(f(p.x - e.x) / d); vy = f(f(p.y - e.y) / d) end
      else
        local ok, ax, ay = flow_step(s, s.flow, e.x, e.y)
        if ok then vx, vy = ax, ay
        elseif d > F_0_01 then vx = f(f(p.x - e.x) / d); vy = f(f(p.y - e.y) / d) end
      end
      -- ranged attacks: a tell, then the shot (imps and hexers by sight, slingers over walls)
      if kind == EK_IMP or kind == EK_HEXER or kind == EK_SLINGER then
        if e.act ~= 0 then
          sp = 0.0
          e.act_t = e.act_t + 1
          if e.act_t == 30 then
            local a = cw_atan2(f(p.y - e.y), f(p.x - e.x))
            local sb = s.b
            for j = 0, MAXB - 1 do
              local b = sb[j]
              if not b.alive then
                b.alive = true; b.owner = 255; b.bounce = 0; b.pierce = 0; b.age = 0
                if kind == EK_SLINGER then
                  local tx, ty = f(p.x + f(p.vx * F_0_4)), f(p.y + f(p.vy * F_0_4))
                  b.kind = SK_LOB; b.x = e.x; b.y = e.y; b.vx = f(f(tx - e.x) / F_0_75); b.vy = f(f(ty - e.y) / F_0_75)
                  b.dmg = edmg(e); b.tx = tx; b.ty = ty; b.life = 45
                else
                  local v = kind == EK_IMP and 10.0 or 12.0
                  local ca, sa = cw_cos(a), cw_sin(a)
                  b.kind = kind == EK_IMP and SK_IMPFIRE or SK_HEX_; b.x = f(e.x + f(ca * 0.5)); b.y = f(e.y + f(sa * 0.5))
                  b.vx = f(ca * v); b.vy = f(sa * v); b.dmg = edmg(e); b.tx = 0.0; b.ty = 0.0; b.life = 120
                end
                ev(s, EV.ESHOT, e.x, e.y, cw_cos(a), cw_sin(a), kind, b.kind)
                break
              end
            end
          end
          if e.act_t >= 44 then e.act = 0; e.act_t = 0; e.act_next = (kind == EK_SLINGER and 300 or 240) + trunc(f(rf(s) * 120)) end
        else
          e.act_next = e.act_next - 1
          if e.act_next <= 0 and e.atk == 0 then
            local can
            if kind == EK_SLINGER then can = d > 3.5 and d < 11 else can = sight and d > 2.5 and d < 9 end
            if can then e.act = 1; e.act_t = 0; e.face = cw_atan2(f(p.y - e.y), f(p.x - e.x))
            else e.act_next = 20 end
          end
        end
        if kind == EK_SLINGER and d < 5.5 and sight and e.act == 0 then vx = -vx; vy = -vy end -- keeps its distance
      end
      if kind == EK_DREAD and e.hold > 0 then sp = 0.0 end
    end
    -- the screen is full: a monster near it waits off it (a queue, not a carpet)
    if at_cap(s) and not sim_on_screen(s, e.x, e.y, 0.0) and sim_on_screen(s, e.x, e.y, 12.0) then
      local ox, oy = f(e.x + f(vx * F_0_3)), f(e.y + f(vy * F_0_3))
      if abs(f(ox - s.view_x)) < abs(f(e.x - s.view_x)) or abs(f(oy - s.view_y)) < abs(f(e.y - s.view_y)) then sp = 0.0 end
    end
    if e.atk > 0 then sp = 0.0 end
    if e.stag_cd > 0 then e.stag_cd = e.stag_cd - 1 end
    if e.stag > 0 then e.stag = e.stag - 1; sp = 0.0 end
    if e.frozen > 0 then e.frozen = e.frozen - 1; sp = 0.0 end
    if e.slow > 0 then e.slow = e.slow - 1; sp = f(sp * 0.5) end
    if e.age < 20 then sp = f(sp * 0.5) end
    -- repulse: nothing within 2.5 m of a player holding it
    for k = 0, MAXP - 1 do
      local p = sp_[k]
      if p.active and not p.down and p.charm[CH_REPULSE_] > 0 then
        local dx, dy = f(e.x - p.x), f(e.y - p.y)
        local d2 = f(f(dx * dx) + f(dy * dy))
        if d2 < 6.25 and d2 > F_1EM4 then
          local d = f(sqrt(d2))
          e.kx = f(e.kx + f(f(dx / d) * F_0_05)); e.ky = f(e.ky + f(f(dy / d) * F_0_05))
        end
      end
    end
    vx = f(f(vx * sp) + f(e.kx * 60.0))
    vy = f(f(vy * sp) + f(e.ky * 60.0))
    e.kx = f(e.kx * F_0_82); e.ky = f(e.ky * F_0_82)
    crowd_set_velocity(s.crowd, e.agent, vx, 0.0, vy)
    if e.flash > 0 then e.flash = e.flash - 1 end
    if e.atk_cd > 0 then e.atk_cd = e.atk_cd - 1 end
  end
  -- contact: the touchers touch, the fighters wind up and strike, a dread holds on, a pilferer grabs
  local function contact(s, i, e)
    local kind = e.kind
    local m = MEL[kind]
    local touch = f(EK_RADIUS[kind] + F_0_42)
    local sp_ = s.p
    if e.atk > 0 then -- in an attack: the strike lands on one tick, on a player still in reach and in front
      e.atk = e.atk + 1
      if e.atk == m.windup + 1 and e.tgt >= 0 then
        local p = sp_[e.tgt]
        local dx, dy = f(p.x - e.x), f(p.y - e.y)
        local d = f(sqrt(f(f(dx * dx) + f(dy * dy))))
        local hit = p.active and not p.down and d <= f(touch + m.reach) and (d < F_0_05 or f(f(f(dx * cw_cos(e.face)) + f(dy * cw_sin(e.face))) / d) >= m.arc)
        if hit then hurt_player(s, e.tgt, edmg(e), kind, dx, dy) end
        ev(s, EV.SWIPE, e.x, e.y, cw_cos(e.face), cw_sin(e.face), kind, hit and 1 or 0)
        if kind == EK_HOUND then -- the pounce: it leaps in
          crowd_teleport(s.crowd, e.agent, f(e.x + f(dx * F_0_6)), 0.0, f(e.y + f(dy * F_0_6)))
        end
      end
      if e.atk > m.windup + m.recover then e.atk = 0; e.atk_cd = m.cooldown end
      return
    end
    local best, bd = -1, F_1E9
    for k = 0, MAXP - 1 do
      local p = sp_[k]
      if p.active and not p.down then
        local dx, dy = f(p.x - e.x), f(p.y - e.y)
        local d = f(f(dx * dx) + f(dy * dy))
        if d < bd then bd = d; best = k end
      end
    end
    if best < 0 then return end
    local p = sp_[best]
    local d = f(sqrt(bd))
    if kind == EK_SHADE or kind == EK_BLOATER then -- a touch, and it is gone (a bloater bursts)
      if d <= f(touch + m.trigger) then
        hurt_player(s, best, edmg(e), kind, f(p.x - e.x), f(p.y - e.y))
        kill_enemy(s, i, -1, 0.0, 0.0, false)
      end
      return
    end
    if kind == EK_DREAD then
      if d <= f(touch + F_0_1) then
        e.hold = e.hold + 1
        if e.hold % 15 == 0 then
          local before = p.hp
          hurt_player(s, best, f(10.0 / CLASS[p.cls].armor), EK_DREAD, 0.0, 0.0)
          p.drained = p.drained + before - p.hp
          ev(s, EV.DRAIN, e.x, e.y, p.x, p.y, best, 0)
          if p.drained >= 160 or p.down then p.drained = 0; kill_enemy(s, i, -1, 0.0, 0.0, false) end
        end
      else e.hold = 0 end
      return
    end
    if kind == EK_PILFERER then
      if d <= f(touch + F_0_1) and e.carry < 0 then -- grabs a potion, else a key, else a charm's time
        local what = -1
        if p.potions > 0 then p.potions = p.potions - 1; what = IT_POTION
        elseif p.keys > 0 then p.keys = p.keys - 1; what = IT_KEY end
        if what >= 0 then e.carry = what; p.stolen = what; ev(s, EV.STEAL, e.x, e.y, 0.0, 0.0, best, what)
        else
          e.carry = IT_GOLD_; p.score = p.score - 200 > 0 and p.score - 200 or 0
          ev(s, EV.STEAL, e.x, e.y, 0.0, 0.0, best, IT_GOLD_)
        end
      end
      return
    end
    if e.atk_cd > 0 or e.act ~= 0 or e.stag > 0 then return end
    if d <= f(touch + m.trigger) then
      e.atk = 1; e.tgt = best
      local dx, dy = f(p.x - e.x), f(p.y - e.y)
      if f(f(dx * dx) + f(dy * dy)) > F_1EM4 then e.face = cw_atan2(dy, dx) end
    end
  end
  function enemies_step(s)
    if s.flow_dirty then build_flow(s)
    else
      local fa = s.flow_age
      s.flow_age = fa + 1
      if fa >= 6 then build_flow(s) end
    end
    local se = s.e
    for i = 0, MAXE - 1 do
      local e = se[i]
      if e.alive then steer(s, i, e) end
    end
    crowd_step(s.crowd, F_DT)
    local crowd = s.crowd
    for i = 0, MAXE - 1 do
      local e = se[i]
      if e.alive then
        local px, _, pz = crowd_position(crowd, e.agent)
        local dx, dy = f(px - e.x), f(pz - e.y)
        if f(f(dx * dx) + f(dy * dy)) > F_0_0004 and e.atk == 0 and e.act == 0 then e.face = cw_atan2(dy, dx) end
        e.x = px; e.y = pz
      end
    end
    build_grid(s)
    for i = 0, MAXE - 1 do
      local e = se[i]
      if e.alive then contact(s, i, e) end
    end
  end
end

-- the box round the living players who lead, or every living player (all = true): n, cx, cy, hw, hh (n 0: no box)
local function team_box(s, all)
  local x0, x1, y0, y1 = F_1E9, F_M1E9, F_1E9, F_M1E9
  local n = 0
  local sp = s.p
  for i = 0, MAXP - 1 do
    local p = sp[i]
    local take
    if all then take = p.active and not p.down else take = player_leads(s, i) end
    if take then
      x0 = x0 < p.x and x0 or p.x; x1 = x1 > p.x and x1 or p.x; y0 = y0 < p.y and y0 or p.y; y1 = y1 > p.y and y1 or p.y
      n = n + 1
    end
  end
  if n == 0 then return 0, 0.0, 0.0, 0.0, 0.0 end
  return n, f(f(x0 + x1) * 0.5), f(f(y0 + y1) * 0.5), f(f(x1 - x0) * 0.5), f(f(y1 - y0) * 0.5)
end

-- the team's middle (the camera's target): the players who lead; a player just left behind eases out of it over
-- IDLE_FADE ticks, so the view glides to the others instead of jumping
local function sim_team_box(s)
  local n, cx, cy, hw, hh = team_box(s, false)
  if n == 0 then return s.cam_x, s.cam_y, 0.0, 0.0 end
  local k = 1.0
  local sp = s.p
  for i = 0, MAXP - 1 do
    local p = sp[i]
    if p.active and not p.down and not player_leads(s, i) then
      local t = f(p.behind / IDLE_FADE)
      t = clampi(t, 0.0, 1.0)
      local v = f(f(t * t) * f(3 - f(2 * t)))
      k = k < v and k or v
    end
  end
  if k >= 1 then return cx, cy, hw, hh end
  local _, ax, ay, aw, ah = team_box(s, true)
  return f(ax + f(f(cx - ax) * k)), f(ay + f(f(cy - ay) * k)), f(aw + f(f(hw - aw) * k)), f(ah + f(f(hh - ah) * k))
end
M.team_box = sim_team_box

-- a player left behind and about to leave the screen: carried to the nearest who leads, a step to one side of them
local carry_left_behind
do
  local SX = { [0] = f(-0.8), F_0_8, 0.0, 0.0 }
  local SY = { [0] = 0.0, 0.0, f(-0.8), F_0_8 }
  local F_1E18, F_M0_4 = f(1e18), f(-0.4)
  function carry_left_behind(s)
    local cx, cy = sim_team_box(s)
    local sp, m = s.p, s.m
    for i = 0, MAXP - 1 do
      local p = sp[i]
      if not (not p.active or p.down or player_leads(s, i) or p.behind < IDLE_FADE) -- once the view has glided off
        and not (abs(f(p.x - cx)) <= TETHER_HW and abs(f(p.y - cy)) <= TETHER_HH) then
        local to, best = -1, F_1E18
        for k = 0, MAXP - 1 do
          if player_leads(s, k) then
            local dx, dy = f(sp[k].x - p.x), f(sp[k].y - p.y)
            local d = f(f(dx * dx) + f(dy * dy))
            if d < best then best = d; to = k end
          end
        end
        if to >= 0 then
          local q = sp[to]
          local ox, oy, nx, ny = p.x, p.y, q.x, q.y
          for k = 0, 3 do -- beside them on open floor (where they stand when every side is a wall)
            local x, y = f(q.x + SX[k]), f(q.y + SY[k])
            local open = true
            for c = 0, 3 do
              if not open then break end
              open = not sim_solid(s, mz_tx(m, f(x + ((c & 1) ~= 0 and F_0_4 or F_M0_4))), mz_ty(m, f(y + ((c & 2) ~= 0 and F_0_4 or F_M0_4))))
            end
            if open then nx = x; ny = y; break end
          end
          p.x = nx; p.y = ny; p.vx = 0.0; p.vy = 0.0
          s.carried = s.carried + 1
          ev(s, EV.TELEPORT, ox, oy, p.x, p.y, i, 0)
        end
      end
    end
  end
end

-- the state's hash, C's number: FNV-1a a 32-bit word, each value as the float C casts it to
local hash_state
do
  local hb = cw.buffer(4)
  local function mix(h, v)
    poke(hb, "f32", 0, v)
    return ((h ~ peek(hb, "u32", 0)) * 16777619) & 0xffffffff
  end
  function hash_state(s)
    local h = 2166136261
    local sp = s.p
    for i = 0, MAXP - 1 do
      local p = sp[i]
      h = mix(h, p.x); h = mix(h, p.y); h = mix(h, p.hp); h = mix(h, p.score)
    end
    h = mix(h, s.nenemies); h = mix(h, s.killed_total); h = mix(h, s.floor); h = mix(h, s.tick)
    local se = s.e
    for i = 0, MAXE - 1, 7 do
      local e = se[i]
      if e.alive then h = mix(h, e.x); h = mix(h, e.y) end
    end
    s.hash = h
  end
end

do
  local F_3_1416, F_1_8, F_1_5 = f(3.1416), f(1.8), 1.5
  local eb = { x = 0.0, y = 0.0, r = 0.0, dmg = 0.0, delay = 0, owner = 0, big = false }
  local CH_EMBERS = st.CH_EMBERS
  local zeros = {}
  function M.step(s, inp)
    s.ev_n = 0
    s.tick = s.tick + 1
    s.state_ticks = s.state_ticks + 1
    if s.state == ST_EXIT then -- the team goes down: a second's fade, then the game loads the next floor
      if s.state_ticks >= 60 then s.state = ST_WON end -- main.lua sees ST_WON and calls sim.floor_start
      hash_state(s)
      return
    end
    if s.state == ST_WON then hash_state(s); return end
    local sp = s.p
    if s.state == ST_OVER then
      for i = 0, MAXP - 1 do if sp[i].active then player_step(s, i, inp[i]) end end
      hash_state(s)
      return
    end
    local m, t, door_open = s.m, s.t, s.door_open
    s.floor_ticks = s.floor_ticks + 1
    if s.floor_ticks == 180 * 60 then -- held too long: every door opens
      for y = 0, m.h - 1 do
        for x = 0, m.w - 1 do
          local c = y * MZ_MAX + x
          if t[c] == T_DOOR then tile_open(s, x, y); door_open[c] = 1 end
        end
      end
      ev(s, EV.DOORS_OPEN, 0.0, 0.0, 0.0, 0.0, 0, 0)
    end
    for y = 0, m.h - 1 do
      for x = 0, m.w - 1 do
        local c = y * MZ_MAX + x
        local d = door_open[c]
        if d > 0 and d < 255 then door_open[c] = d + 1 end
      end
    end
    for i = 0, MAXP - 1 do player_step(s, i, inp[i]) end
    if s.state ~= ST_PLAY then hash_state(s); return end
    for i = 0, MAXP - 1 do
      local p = sp[i]
      p.behind = (player_leads(s, i) or not p.active or p.down) and 0 or p.behind + 1
    end
    carry_left_behind(s)
    s.cam_x, s.cam_y = sim_team_box(s)
    do -- the screen: the camera's rule (view.c), and the monsters on it
      local mw, mh = m.w + 0.0, m.h + 0.0
      s.view_x = mw > VIEW_HW and clampi(s.cam_x, f(f(-mw + VIEW_HW) - 1.0), f(f(mw - VIEW_HW) + 1.0)) or s.cam_x
      s.view_y = mh > VIEW_HH and clampi(s.cam_y, f(f(-mh + VIEW_HH) - F_1_5), f(f(mh - VIEW_HH) + F_1_5)) or s.cam_y
      local n = 0
      local se = s.e
      for i = 0, MAXE - 1 do
        local e = se[i]
        if e.alive and sim_on_screen(s, e.x, e.y, 0.0) then n = n + 1 end
      end
      s.on_screen = n
    end
    if s.flow_dirty then nav_update(s.nav) end
    spawners_step(s)
    if s.floor >= 4 then
      s.pilfer_next = s.pilfer_next - 1
      if s.pilfer_next <= 0 and s.nsp > 0 then -- a pilferer slips out of the farthest spawner
        s.pilfer_next = 60 * (60 + trunc(f(rf(s) * 40)))
        local far, fd = -1, 0.0
        for k = 0, s.nsp - 1 do
          local spw = s.sp[k]
          local dx, dy = f(spw.x - s.cam_x), f(spw.y - s.cam_y)
          local d = f(f(dx * dx) + f(dy * dy))
          if spw.alive and d > fd and d < 900 then fd = d; far = k end
        end
        if far >= 0 then spawn_enemy(s, EK_PILFERER, 1, f(s.sp[far].x + F_1_2), s.sp[far].y) end
      end
    end
    enemies_step(s)
    bullets_step(s)
    booms_step(s)
    zones_step(s)
    if s.tick % 6 == 0 then
      for i = 0, MAXP - 1 do -- embers burn what they touch
        local p = sp[i]
        if p.active and not p.down and p.charm[CH_EMBERS] > 0 then
          for k = 0, 1 do
            local a = f(p.ember_a + f(k * F_3_1416))
            local x, y = f(p.x + f(cw_cos(a) * F_1_8)), f(p.y + f(cw_sin(a) * F_1_8))
            eb.x = x; eb.y = y; eb.r = F_0_6; eb.dmg = 1.0; eb.delay = 0; eb.owner = i; eb.big = false
            each_enemy(s, x, y, F_0_6, boom_hit, eb)
          end
        end
      end
    end
    if alive_players(s) == 0 then
      local any = false
      for i = 0, MAXP - 1 do any = any or sp[i].active end
      if any then s.state = ST_OVER; s.state_ticks = 0 end
    end
    hash_state(s)
  end
end

-- a team starting deep (the furthest tileset's first floor): an elixir a player for each tileset passed by, two
-- potions each
function M.head_start(s, floor)
  local passed = cdiv(floor - 1, 20) -- tilesets passed by
  if passed <= 0 then return end
  for i = 0, MAXP - 1 do
    local p = s.p[i]
    if p.active then
      if p.potions < 2 then p.potions = 2 end
      for _ = 0, passed - 1 do -- each a kind at random, at most 4 of a kind as on the floor
        local e = rng_u32(s.rng) % EL_KINDS
        local t = 0
        while t < EL_KINDS and p.elixir[e] >= 4 do e = (e + 1) % EL_KINDS; t = t + 1 end
        if p.elixir[e] < 4 then p.elixir[e] = p.elixir[e] + 1 end
      end
    end
  end
end

-- a player joins during play (a pad that pressed to join): fresh health, beside a living friend
function M.add_player(s, i, cls)
  if i < 0 or i >= MAXP or s.p[i].active then return end
  local p = s.p[i]
  player_zero(p)
  p.active = true; p.hp = 1000; p.cls = (cls & 0xffffffff) % CL_KINDS; p.face = F_M1_5708; p.inv = 120
  for k = 0, MAXP - 1 do
    local q = s.p[k]
    if k ~= i and q.active and not q.down then p.x = q.x; p.y = q.y; break end
  end
  if p.x == 0 and p.y == 0 and s.m.nstart ~= 0 then p.x = mz_wx(s.m, s.m.start[0][0]); p.y = mz_wz(s.m, s.m.start[0][1]) end
  if i >= s.players then s.players = i + 1 end
  ev(s, EV.REJOIN, p.x, p.y, 0.0, 0.0, i, 0)
end

end
per_tick()

return M
