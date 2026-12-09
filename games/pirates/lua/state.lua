-- Pirates in Lua: the game's state, one table every module shares (the C game's `G`, `eruption` and its file-scope
-- switches: ../pirates-c/src/main.c). Indices count from 0 as in C (ships 0..5, goods 0..47, shots 0..47, held[0..2]),
-- so every id, modulo and bit test reads as the C does.
--
-- Flags that C keeps as ints and never hashes are booleans here (a ship's active, human, engaged; a shot's active,
-- aimed; a good's active); everything C counts or compares with a number is a number (respawn, cooldown, protection,
-- timers, paused, the test switches). Floats the simulation holds are rounded with math.fround at every operation
-- (sim.lua), so the Lua game and the C game sail the same match tick for tick.
local M = {}

M.CAPTAINS, M.SHIPS, M.GOOD_SPAWNS, M.GOODS, M.SHOTS = 4, 6, 18, 48, 48
M.PI = math.fround(3.14159265358979323846)
M.DT = math.fround(1.0 / 60.0)
M.TITLE, M.PLAYING, M.RESULT = 0, 1, 2
M.VOYAGE, M.RACE, M.TEAMS = 0, 1, 2
M.TIMBER, M.IRON, M.COIN = 0, 1, 2
M.CAPTAIN, M.MERCHANT, M.PATROL = 0, 1, 2
M.ROCKFALLS, M.ERUPTION_PERIOD, M.ERUPTION_WARNING = 3, 1800, 210
M.IDLE_HELM = 60 * 20
M.SHOT_LIFE = 105
M.NAV_W, M.NAV_X_ORIGIN, M.NAV_H = 87, 43, 45
M.NAV_N = M.NAV_W * M.NAV_H
M.MAP_PORT_X = { [0] = { [0] = -30, 30, -8, 27 }, { [0] = -32, 8, -19, 30 } }
M.MAP_PORT_Z = { [0] = { [0] = -8, -11, 14, 8 }, { [0] = -6, -16, 10, 15 } }
M.PLAYER_COLOR = { [0] = 0xe85642ff, 0x4e97e6ff, 0xe4bd47ff, 0x79d28aff }

local function zeros(n, v) local t = {} for i = 0, n - 1 do t[i] = v or 0 end return t end
M.zeros = zeros

local S = persist.pirates
if not S then
  local G = {
    active_map = 0,
    -- nodes (world.lua makes them)
    world = nil, environment = nil, cargo_root = nil, water = nil, camera = nil, harbor_flags = {},
    ships = {}, goods = {}, shots = {},
    font = 0,
    state = 0, mode = 0, joined = 0, humans = 0, tick = 0, time_left = 0, quota = 0, winner = 0, alert = 0,
    shots_fired = 0, goods_taken = 0,
    voyage_stage = 0, patrol_defeats = 0, final_quota = 0, paused = 0,
    objective_notice_ticks = 0,
    autopilot = 0,    -- bit per captain: a person's ship that sails on its own while its controller is left alone
    -- test switches (the `sw` debug request): numbers, 0 off
    idle_stays = 0, voyage_hunt = 0, labels_stack = 0, flat_shots = 0,
    sw_no_wind = 0, sw_wind_blind = 0, sw_still_plants = 0,
    shot_peak = 0.0, shot_aim_error = 0.0,
    label_overlaps = 0, label_overlaps_max = 0,
    hash = 0, ripple_hash = 0,
    -- what debug_update copies for the checks (pirates.bank, held, hp, protection, cooldown, pos)
    dbg_bank = zeros(4), dbg_held = zeros(4), dbg_hp = zeros(4), dbg_protection = zeros(4), dbg_cooldown = zeros(4), dbg_pos = zeros(8),
    cargo_notice = { [0] = "", "", "", "" }, cargo_notice_ticks = zeros(4),
    hit_ticks = zeros(6), hit_amount = zeros(6), hit_previous_hp = zeros(6, 0.0),
    canvas_weights = zeros(6, 0.0),
    force_target = 0, force_tx = 0.0, force_tz = 0.0,
    ai_good = zeros(6),
    hole_cut = zeros(6, 0.0), hole_mask = nil, wind_streaks = nil,
    list_side = zeros(6, 0.0), smoke_tick = zeros(6),
    gpu_ms = 0.0, post = nil,
    lever_sun_shadows = -1, lever_scenery_detail = -1,
    lightmap = nil, no_lightmap = false, blob_shadows = false, ship_shadows = nil,
    scenery_lod = {}, n_scenery_lod = 0, big_scenery = {},
    -- actions (main.lua finds them)
    turn_l = 0, turn_r = 0, sail_u = 0, sail_d = 0, aim_l = 0, aim_r = 0, fire_l = 0, fire_r = 0, dock = 0,
    up_hull = 0, up_sails = 0, up_guns = 0, start = 0, mode_l = 0, mode_r = 0, map_next = 0, pause = 0, leave = 0,
    text_size = 0, text_background = 0,
    -- the physics of the seabed (world.lua)
    seabed_body = nil, seabed_field = nil,
  }
  for i = 0, M.SHIPS - 1 do
    G.ships[i] = {
      x = 0.0, z = 0.0, yaw = 0.0, speed = 0.0, hp = 0.0, prev_x = 0.0, prev_z = 0.0, prev_yaw = 0.0, nav_x = 0.0, nav_z = 0.0,
      role = 0, active = false, human = false, team = 0, respawn = 0, cooldown = 0, ai_tick = 0, protection = 0,
      idle = 0,        -- ticks since this captain's person last used a control
      engaged = false, -- Voyage: this captain banked once or fired first
      held = zeros(3), stored = zeros(3), bank = 0, hull = 0, sails = 0, guns = 0, damage_done = 0, sinks = 0,
      root = nil, sail_b = nil, flag = nil, gun_left = nil, gun_right = nil, hull_upgrade = nil, canvas = nil,
    }
  end
  for i = 0, M.GOODS - 1 do
    G.goods[i] = { x = 0.0, z = 0.0, home_x = 0.0, home_z = 0.0, kind = 0, active = false, timer = 0, nav_cell = 0, node = nil, appearance = {} }
  end
  for i = 0, M.SHOTS - 1 do
    G.shots[i] = { x = 0.0, z = 0.0, vx = 0.0, vz = 0.0, aim_x = 0.0, aim_z = 0.0, owner = 0, life = 0, active = false, aimed = false, node = nil }
  end
  S = {
    G = G,
    eruption = { rocks = {}, plume = nil, x = zeros(3, 0.0), z = zeros(3, 0.0), warning = 0, count = 0, impacts = 0 },
    hooks = {}, -- what the simulation asks of the view without requiring it: hooks.build_map()
  }
  persist.pirates = S
end
M.G, M.eruption, M.hooks = S.G, S.eruption, S.hooks
return M
