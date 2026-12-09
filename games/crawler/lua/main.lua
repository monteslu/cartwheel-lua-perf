-- crawler (working title): a 1-4 player co-op maze dungeon crawler on one shared top-down screen, in Lua: main.c
-- of the C game beside it (../c/src/main.c), function for function. sound.lua has its sounds, hud.lua its HUD.
--
--   play      one stick and two buttons: move; hold fire to stand and shoot the way you face; magic uses a potion
--             (or a firebomb). Walk into a monster to fight it. Keys open doors, food gives health, the exit goes
--             down. A fallen player comes back with fresh health on the join button.
--   camera    one fixed zoom over the team's middle; nobody can leave the screen.
--   crawler_auto plays itself (for hosts that send no input); crawler_bench is the perf gate's scene.
-- Test switches (cw.test_env, set through the debug channel; read where they are first needed, from frame 2 on):
-- CRAWLER_FLOOR=n starts on floor n; CRAWLER_CROWD=n and CRAWLER_NO_CAP the crowd scene; CRAWLER_QUALITY=0..4 a
-- graphics preset; CRAWLER_CHARM=n hands every player charm n and keeps it held; CRAWLER_OLD_MOW=1 plays the rules
-- before the mowing rules; CRAWLER_NO_RIBBONS, CRAWLER_OLD_DESCENT the looks' comparisons; in the auto carts
-- CRAWLER_CAM_DIST, CRAWLER_NO_HUD and CRAWLER_HUD_SHOW.
local cw = cw
local st = require "state"
local maze = require "maze"
local sim = require "sim"
local bot = require "bot"
local view = require "view"
local fx = require "fx"
local sound = require "sound"
local hud = require "hud"

local F = math.fround
local floor = math.floor
local format = string.format
local play = sound.play
local test_env = cw.test_env

local MAXP, MAXE, MZ_MAX, MZ_TILE = st.MAXP, st.MAXE, st.MZ_MAX, st.MZ_TILE
local CL_KINDS = st.CL_KINDS
local VIEW_HW, VIEW_HH, SCREEN_CAP = st.VIEW_HW, st.VIEW_HH, st.SCREEN_CAP
local ST_PLAY, ST_EXIT, ST_OVER, ST_WON = st.ST_PLAY, st.ST_EXIT, st.ST_OVER, st.ST_WON
local T_FLOOR = st.T_FLOOR
local IT_KEY, IT_POTION = st.IT_KEY, st.IT_POTION
local EV_SHOT, EV_BOOM, EV_PICK, EV_DOOR, EV_TRAP, EV_DOORS_OPEN, EV_AMBUSH = st.EV_SHOT, st.EV_BOOM, st.EV_PICK, st.EV_DOOR, st.EV_TRAP, st.EV_DOORS_OPEN, st.EV_AMBUSH
local EV_HURT, EV_MAGIC, EV_EXIT, EV_SPAWNER_DIE = st.EV_HURT, st.EV_MAGIC, st.EV_EXIT, st.EV_SPAWNER_DIE
local EV_FOOD_BREAK, EV_STEAL, EV_DRAIN, EV_KILL, EV_CHARM, EV_ELIXIR = st.EV_FOOD_BREAK, st.EV_STEAL, st.EV_DRAIN, st.EV_KILL, st.EV_CHARM, st.EV_ELIXIR
local AUTOPILOT, AUTO_PLAYERS, BENCH_FLOOR, BENCH_CROWD = st.AUTOPILOT, st.AUTO_PLAYERS, st.BENCH_FLOOR, st.BENCH_CROWD

local PH_PICK, PH_PLAY = 0, 1 -- the match's phases: choosing heroes, then the floors (hud.lua has them too)
local CALL_LOW, CALL_FOOD, CALL_STEAL, CALL_DREAD, CALL_BLAST, CALL_CHARM, CALL_ELIXIR = sound.CALL_LOW, sound.CALL_FOOD, sound.CALL_STEAL, sound.CALL_DREAD,
  sound.CALL_BLAST, sound.CALL_CHARM, sound.CALL_ELIXIR
local HAVE_SIM = sim.step ~= nil and maze.load ~= nil -- (while a module is still a stub: its calls are skipped)
local TALLY_TICKS = 105 -- the floor's tally card at most (with the second's fade down the stair: under 3 s to play)

-- (int)x of a float and atoi, as C has them
local function trunc(x) return x >= 0 and floor(x) or -floor(-x) end
local function atoi(s)
  local d = s and string.match(s, "^%s*([+-]?%d+)")
  return d and math.tointeger(tonumber(d)) or 0
end
local function clamp(x, lo, hi) return x < lo and lo or x > hi and hi or x end

-- C's G: zeroed once (state.lua keeps the table across a reload)
local G = st.G
local function zeros(n, v) local t = {} for i = 0, n - 1 do t[i] = v end return t end
if G.players == nil then
  G.S = nil -- the sim (init: sim.new)
  G.M = nil -- the floor as loaded
  G.in_match, G.built, G.view_done = false, false, false
  G.players, G.phase, G.pick_ticks, G.start_floor, G.pending_floor, G.over_ticks = 0, 0, 0, 0, 0, 0
  G.cls, G.ready = zeros(MAXP, 0), zeros(MAXP, false)
  G.state, G.floor, G.ticks, G.enemies, G.kills, G.alive, G.floors_done, G.doors, G.keys_used, G.potions_used = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
  G.spawners_down, G.best_floor, G.cut, G.walls_drawn, G.drawn = 0, 0, 0, 0, 0
  G.carried, G.idle_anchor = 0, 0 -- players left behind and carried to the team; the control switch (sw idle_anchor)
  G.guide_kind, G.guide_off, G.exits_marked = 0, 0, 0 -- the arrow (0 none, 1 the exit, 2 a key); its switch; EXIT labels drawn
  G.guide_u, G.guide_v = 0.0, 0.0 -- where the arrow points from the hero (screen 0..1)
  G.idle = zeros(MAXP, 0)
  G.pu, G.pv = zeros(MAXP, 0.0), zeros(MAXP, 0.0) -- where each player stands on screen, 0 to 1 (review crops)
  G.hp, G.score, G.px, G.py = zeros(MAXP, 0), zeros(MAXP, 0), zeros(MAXP, 0), zeros(MAXP, 0)
  G.hash = 0
  G.banner_t = 0
  G.tally_t = 0 -- ticks into the floor's tally card (0: none)
  -- callouts: a short line by a hero for what just happened to them (low health, food shot, a theft, a dread, a
  -- big blast, a charm or elixir taken), in their colour; one at a time a player, each kind once per cooldown
  G.call, G.call_t, G.call_cd, G.low_was = zeros(MAXP, ""), zeros(MAXP, 0), {}, zeros(MAXP, false)
  for i = 0, MAXP - 1 do G.call_cd[i] = zeros(8, 0) end
  G.callouts = 0
  G.banner_side = 0 -- the floor banner's band: 0 the top, 1 the bottom (where no hero stands)
  G.banner_shown, G.banner_hit, G.banner_centre = 0, 0, 0 -- frames drawn; frames it covered a hero; the control switch
  G.move, G.fire, G.magic, G.join = zeros(4, 0), 0, 0, 0
  G.camera = nil
  G.lm_frames = 0
  G.cam_jerks = 0
  G.cam_p = { [0] = 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 } -- cam_p[0] then cam_p[1], x y z each
  G.cam_n = 0
  G.t = 0.0 -- render's clock (C's static t)
  G.held = zeros(MAXP, 0) -- pick_update's held[]
  G.env_quality, G.env_cam_dist = nil, nil
end

-- maze.h's inline helpers
local function mz_wx(m, tx) return F(F(F(tx - F(m.w * 0.5)) + 0.5) * MZ_TILE) end
local function mz_wz(m, ty) return F(F(F(ty - F(m.h * 0.5)) + 0.5) * MZ_TILE) end

-- ── the match ──────────────────────────────────────────────────────────

local function build_world_step()
  if G.built then return true end
  local root = cw.tree_root(cw.scene_app_tree())
  if not G.view_done then
    if view.init_step then
      local flag, done, total = view.init_step(root)
      G.view_done = flag
      cw.loading_set(done, total + 1, cw.LOAD_MESHES)
    else
      G.view_done = true
    end
    return false
  end
  if fx.init then fx.init(root) end
  G.camera = cw.node_get(root, "Main/Camera")
  G.built = true
  return true
end
local function build_world()
  while not build_world_step() do end
end

-- load floor n into the sim (and the view a frame later); false when there is no such floor
local C09 = F(0.9)
local VIEW_HW1, VIEW_HH1 = F(VIEW_HW + 1), F(VIEW_HH + 1)
local function floor_go(n)
  local S = G.S
  local count = maze.count()
  if count > 0 and n > count then n = count end
  local m = maze.load(n, sim.kind_by_name)
  if not m then return false end
  G.M = m
  sim.floor_start(S, m)
  do -- the perf gate's scene (crawler_bench, or CRAWLER_CROWD=n): a crowd already packed into the corridors round the
    -- team, of the floor's own spawners' kinds, and nobody falls (so the crowd stays for the whole run)
    local env = test_env("CRAWLER_CROWD")
    local crowd = env and atoi(env) or BENCH_CROWD
    if crowd > 0 then
      S.god = true
      S.no_cap = test_env("CRAWLER_NO_CAP") ~= nil -- the stress scene: the whole crowd on screen
      local sx, sz = mz_wx(m, m.start[0][0]), mz_wz(m, m.start[0][1])
      local placed, near = 0, 0 -- (with the cap: a full screen round the team, the rest queued off it)
      local no_cap = S.no_cap
      local ring = 3
      while ring < MZ_MAX and placed < crowd do
        local y = 0
        while y < m.h and placed < crowd do
          local x = 0
          while x < m.w and placed < crowd do
            local ax, ay = x - m.start[0][0], y - m.start[0][1]
            if ax < 0 then ax = -ax end
            if ay < 0 then ay = -ay end
            if m.t[y * MZ_MAX + x] == T_FLOOR and (ax > ay and ax or ay) == ring then
              local kind = m.nspawn ~= 0 and m.spawn[(x * 7 + y * 13) % m.nspawn].kind or st.EK_GHOUL
              local wx, wz = mz_wx(m, x), mz_wz(m, y)
              local dx, dz = F(wx - sx), F(wz - sz)
              if dx < 0 then dx = -dx end
              if dz < 0 then dz = -dz end
              local inside = dx < VIEW_HW1 and dz < VIEW_HH1
              if not (inside and not no_cap and near >= SCREEN_CAP) then
                local k = 0
                while k < (no_cap and 4 or 1) and placed < crowd do -- with the cap: one a tile, as the game spaces them
                  if (not inside or no_cap or near < SCREEN_CAP) and
                    sim.spawn(S, kind, 1 + (x + y + k) % 3, F(wx + F(F((k & 1) - 0.5) * C09)), F(wz + F(F((k >> 1) - 0.5) * C09))) >= 0 then
                    placed = placed + 1
                    if inside then near = near + 1 end
                  end
                  k = k + 1
                end
              end
            end
            x = x + 1
          end
          y = y + 1
        end
        ring = ring + 1
      end
    end
  end
  if view.floor then view.floor(S) end
  G.lm_frames = 0
  G.banner_t, G.banner_side, G.tally_t = 180, 0, 0
  G.floor = S.floor
  if n > cw.shell_game_save_i32(0) then -- the save data: slot 0 best_floor, slot 1 best_score
    cw.shell_game_save_i32(0, n)
    G.best_floor = n
    cw.shell_save_commit()
  end
  return true
end

local function first_floor()
  local env = test_env("CRAWLER_FLOOR")
  if env then local n = atoi(env) return n > 1 and n or 1 end
  if BENCH_FLOOR ~= 0 then return BENCH_FLOOR end
  return G.start_floor > 0 and G.start_floor or 1
end

local function begin_play()
  local S = G.S
  sim.init(S, G.players, G.cls, 4242)
  G.phase = PH_PLAY
  fx.ribbons = test_env("CRAWLER_NO_RIBBONS") == nil
  view.old_descent = test_env("CRAWLER_OLD_DESCENT") ~= nil
  S.old_mow = test_env("CRAWLER_OLD_MOW") ~= nil -- development: the rules before mowing, for comparison runs
  G.floors_done, G.over_ticks = 0, 0
  if G.start_floor > 1 then sim.head_start(S, G.start_floor) end -- the furthest-tileset offer: a fresh team gets that depth's elixirs
  if not floor_go(first_floor()) then floor_go(1) end
end

local function start(players)
  build_world()
  if not HAVE_SIM then return end
  G.players = players
  G.in_match = true
  for i = 0, MAXP - 1 do G.cls[i], G.ready[i] = i % CL_KINDS, false end
  G.start_floor = 1
  if AUTOPILOT then
    begin_play() -- the bots: straight in, the classes in seat order
  else
    G.phase, G.pick_ticks = PH_PICK, 0
    sim.init(G.S, players, G.cls, 4242) -- the floor behind the hero choice
    floor_go(1)
  end
end

local function players_changed(players)
  local S = G.S
  local i = 0
  while i < players and i < MAXP do
    if not S.p[i].active and cw.shell_seat_taken(i) then
      G.cls[i] = i % CL_KINDS
      sim.add_player(S, i, G.cls[i])
    end
    i = i + 1
  end
  G.players = players
end

local WARM_CLS = { [0] = 0, 1, 2, 3 }
local function warmup()
  if not build_world_step() then return false end
  if not G.in_match and HAVE_SIM then -- a floor to draw behind the title, and to compile what the match draws
    sim.init(G.S, 1, WARM_CLS, 4242)
    floor_go(1)
  end
  return true
end

-- the gates' switches
local function cmd_sw(name, value)
  if not value or (name ~= "idle_anchor" and name ~= "guide_off" and name ~= "banner_centre") then
    return nil, "usage: sw idle_anchor|guide_off|banner_centre <0|1>"
  end
  local on = atoi(value) ~= 0 and 1 or 0
  if name == "idle_anchor" then G.idle_anchor = on
  elseif name == "guide_off" then G.guide_off = on
  else G.banner_centre = on end
  return format('{"idle_anchor":%d,"guide_off":%d,"banner_centre":%d}', G.idle_anchor, G.guide_off, G.banner_centre)
end

local function cmd_floor(arg)
  if not arg then return nil, "usage: floor <n>" end
  local n = atoi(arg)
  if not floor_go(n) then return nil, "no such floor" end
  return format('{"floor":%d}', n)
end

-- the debug fields: the C's names and types (C points each at its variable; here each is a cell the game writes:
-- publish_tick after a tick's fields are set, publish_frame at the end of a frame)
local cells
local function publish_tick()
  local c, set = cells, cw.debug_set
  set(c.state, G.state)
  set(c.floor, G.floor)
  set(c.ticks, G.ticks)
  set(c.enemies, G.enemies)
  set(c.kills, G.kills)
  set(c.alive, G.alive)
  set(c.floors_done, G.floors_done)
  set(c.doors, G.doors)
  set(c.keys_used, G.keys_used)
  set(c.potions_used, G.potions_used)
  set(c.spawners_down, G.spawners_down)
  set(c.carried, G.carried)
  set(c.hash, G.hash)
  for i = 0, MAXP - 1 do
    set(c.idle, G.idle[i], i)
    set(c.hp, G.hp[i], i)
    set(c.score, G.score[i], i)
    set(c.px, G.px[i], i)
    set(c.py, G.py[i], i)
  end
end
local function publish_frame()
  local c, set = cells, cw.debug_set
  set(c.remains, fx.remains_drawn or 0)
  set(c.ribbons, fx.ribbons_made or 0)
  set(c.descent, view.descents or 0)
  set(c.floor, G.floor)
  set(c.floors_done, G.floors_done)
  set(c.guide_kind, G.guide_kind)
  set(c.exits_marked, G.exits_marked)
  set(c.guide_u, G.guide_u)
  set(c.guide_v, G.guide_v)
  set(c.cam_jerks, G.cam_jerks)
  set(c.cut, G.cut)
  set(c.walls, G.walls_drawn)
  set(c.drawn, G.drawn)
  set(c.on_screen, G.S.on_screen or 0)
  set(c.p1u, G.pu[0]) set(c.p1v, G.pv[0]) set(c.p2u, G.pu[1]) set(c.p2v, G.pv[1])
  set(c.p3u, G.pu[2]) set(c.p3v, G.pv[2]) set(c.p4u, G.pu[3]) set(c.p4v, G.pv[3])
  set(c.cam_dist, view.cam_dist or 0)
  set(c.tilt, view.tilt or 0)
  set(c.rim_k, view.rim_k or 0)
  set(c.lean, view.lean or 0)
  set(c.tally, G.tally_t)
  set(c.callouts, G.callouts)
  set(c.banner_shown, G.banner_shown)
  set(c.banner_hit, G.banner_hit)
end

function init()
  cw.project_load_input()
  G.move[0], G.move[1], G.move[2], G.move[3] = cw.action_find("move_left"), cw.action_find("move_right"), cw.action_find("move_up"), cw.action_find("move_down")
  G.fire, G.magic, G.join = cw.action_find("fire"), cw.action_find("magic"), cw.action_find("join")
  G.S = G.S or (sim.new and sim.new() or {})
  cw.shell_init{
    title = "CRAWLER", subtitle = "down through the dungeon together", max_players = MAXP, shared_screen = true,
    game_save_size = 8, game_save_version = 1, -- save_data: int32 best_floor, best_score
    start = function(players) start(players) end,
    players_changed = function(players) players_changed(players) end,
    sound = function(s) sound.shell_sound(s) end,
    screen_changed = function(from, to) sound.shell_screen(from, to) end,
  }
  if hud.init then hud.init() end -- font = cw_ui_font_sans(); cw_prompt_set_font(font)
  cw.quality_full_resolution(true) -- no preset draws below the output size: no upscaling
  sound.init()
  G.best_floor = cw.shell_game_save_i32(0)
  local function i32(name, n) return cw.debug_field(name, "i32", n or 1) end
  local function f32(name) return cw.debug_field(name, "f32", 1) end
  local c = {}
  c.remains = i32("fx.remains") -- stains and burns drawn on the floor
  c.ribbons = i32("fx.ribbons") -- motion ribbons started behind thrown axes and hammers
  c.descent = i32("view.descent")
  c.state = i32("game.state")
  c.floor = i32("game.floor")
  c.ticks = i32("game.ticks")
  c.enemies = i32("game.enemies")
  c.kills = i32("game.kills")
  c.alive = i32("game.alive")
  c.floors_done = i32("game.floors_done")
  c.doors = i32("game.doors")
  c.keys_used = i32("game.keys_used")
  c.potions_used = i32("game.potions_used")
  c.spawners_down = i32("game.spawners_down")
  c.carried = i32("game.carried")
  c.guide_kind = i32("guide.kind")
  c.exits_marked = i32("guide.exits_marked")
  c.guide_u, c.guide_v = f32("guide.u"), f32("guide.v")
  c.idle = i32("player.idle", MAXP)
  c.hp = i32("player.hp", MAXP)
  c.score = i32("player.score", MAXP)
  c.px = i32("player.x", MAXP)
  c.py = i32("player.y", MAXP)
  c.hash = cw.debug_field("game.hash", "u32", 1)
  c.cam_jerks = i32("view.cam_jerks")
  c.cut = i32("view.cut")
  c.walls = i32("view.walls")
  c.drawn = i32("view.drawn")
  c.on_screen = i32("game.on_screen")
  c.p1u, c.p1v, c.p2u, c.p2v = f32("view.p1u"), f32("view.p1v"), f32("view.p2u"), f32("view.p2v")
  c.p3u, c.p3v, c.p4u, c.p4v = f32("view.p3u"), f32("view.p3v"), f32("view.p4u"), f32("view.p4v")
  c.cam_dist = f32("dev.cam_dist")
  c.tilt = f32("dev.tilt")
  c.rim_k = f32("dev.rim_k")
  c.lean = f32("dev.lean")
  c.tally = i32("game.tally")
  c.callouts = i32("game.callouts")
  c.banner_shown = i32("banner.shown")
  c.banner_hit = i32("banner.hit")
  G.cells = c
  cells = c
  cw.debug_command("sw", "sw idle_anchor|guide_off|banner_centre <0|1>: test switches (a player nobody plays holds the team back, as before; no EXIT labels or arrow; the floor banner at the screen's middle, as before)", cmd_sw)
  if AUTOPILOT then
    cw.debug_command("floor", "floor <n>: go to that floor", cmd_floor)
    cw.shell_start(AUTO_PLAYERS)
  end
  -- the C game's warmup hook (build_world_step until it is done, then the title's floor): the Lua player has no
  -- such hook, and a deterministic run does the whole warm-up inside the first frame
  while not warmup() do end
  publish_tick()
  publish_frame()
end
cells = G.cells

-- a callout by hero i, unless that kind is cooling down for them (charms and elixirs: none, each is news)
local CD = { [0] = 60 * 12, 60 * 6, 60 * 6, 60 * 10, 60 * 4, 0, 0, 0 }
local C07 = F(0.7)
local function callout(i, kind, line)
  if i < 0 or i >= MAXP or not G.S.p[i].active or G.call_cd[i][kind] > 0 then return end
  G.call[i] = line
  G.call_t[i], G.call_cd[i][kind], G.callouts = 100, CD[kind], G.callouts + 1
  play(sound.snd_call[kind], C07)
end
local function callouts_step()
  local s = G.S
  local blast_from, blast_kills = -1, 0
  local ev = s.ev
  for k = 0, s.ev_n - 1 do
    local e = ev[k]
    local kind = e.kind
    if kind == EV_FOOD_BREAK then
      if e.a < MAXP then callout(e.a, CALL_FOOD, "SHOT THE FOOD!") end
    elseif kind == EV_STEAL then
      callout(e.a, CALL_STEAL, e.b == IT_KEY and "A THIEF TOOK MY KEY!" or e.b == IT_POTION and "A THIEF TOOK MY POTION!" or "A THIEF TOOK MY GOLD!")
    elseif kind == EV_DRAIN then
      callout(e.a, CALL_DREAD, "A DREAD! USE MAGIC!")
    elseif kind == EV_MAGIC then
      blast_from, blast_kills = e.a, 0
    elseif kind == EV_KILL then
      if blast_from >= 0 and e.b == blast_from then blast_kills = blast_kills + 1 end
    elseif kind == EV_CHARM then
      callout(e.a, CALL_CHARM, sim.charm_name(e.b))
    elseif kind == EV_ELIXIR then
      if e.a >= 0 and e.a < MAXP and G.S.p[e.a].active and G.call_cd[e.a][CALL_ELIXIR] <= 0 then -- (callout's own test: the line is built only when it shows)
        callout(e.a, CALL_ELIXIR, sim.elixir_name(e.b) .. " UP")
      end
    end
  end
  if blast_from >= 0 and blast_kills >= 8 then
    if blast_from < MAXP and G.S.p[blast_from].active and G.call_cd[blast_from][CALL_BLAST] <= 0 then
      callout(blast_from, CALL_BLAST, format("%d IN ONE BLAST!", blast_kills))
    end
  end
  for i = 0, MAXP - 1 do
    local p = s.p[i]
    local low = p.active and not p.down and p.hp < 200
    if low and not G.low_was[i] then callout(i, CALL_LOW, "HEALTH LOW: FIND FOOD") end
    G.low_was[i] = low
    if G.call_t[i] > 0 then G.call_t[i] = G.call_t[i] - 1 end
    local cd = G.call_cd[i]
    for k = 0, 7 do if cd[k] > 0 then cd[k] = cd[k] - 1 end end
  end
end

-- ── input ──────────────────────────────────────────────────────────────

local inp = {}
for i = 0, MAXP - 1 do inp[i] = { mx = 0.0, my = 0.0, fire = false, magic = false, magic_held = false, join = false } end
local C02 = F(0.2)
local function read_input(inp)
  for i = 0, MAXP - 1 do
    local n = inp[i]
    n.mx, n.my, n.fire, n.magic, n.magic_held, n.join = 0.0, 0.0, false, false, false, false
  end
  local S = G.S
  for i = 0, S.players - 1 do
    if AUTOPILOT then
      bot.input(S, i, inp[i])
    else
      local n = inp[i]
      n.mx, n.my = cw.input_vector(i, G.move[0], G.move[1], G.move[2], G.move[3], cw.DEADZONE_SCALED_RADIAL, C02)
      n.fire, n.magic, n.magic_held = cw.action_pressed(i, G.fire), cw.action_just_pressed(i, G.magic), cw.action_pressed(i, G.magic)
      n.join = cw.action_just_pressed(i, G.join) or (S.p[i].down and cw.action_just_pressed(i, G.fire))
    end
  end
end

local C08, C05 = F(0.8), F(0.5)
local function pick_update()
  -- each player chooses a hero: left and right through the four, fire to be ready; ready all (or 20 s) starts
  G.pick_ticks = G.pick_ticks + 1
  local ready, n = 0, 0
  local held = G.held
  for i = 0, G.players - 1 do
    if cw.shell_seat_taken(i) then
      n = n + 1
      local mx = cw.input_vector(i, G.move[0], G.move[1], G.move[2], G.move[3], cw.DEADZONE_RADIAL, C05)
      local dir = mx > C05 and 1 or mx < -C05 and -1 or 0
      if dir ~= 0 and held[i] == 0 and not G.ready[i] then
        for _ = 0, CL_KINDS - 1 do -- the next class nobody else holds
          G.cls[i] = (G.cls[i] + dir + CL_KINDS) % CL_KINDS
          local taken = false
          for k = 0, G.players - 1 do taken = taken or (k ~= i and G.cls[k] == G.cls[i]) end
          if not taken then break end
        end
        play(sound.snd_move, C08)
      end
      held[i] = dir
      if cw.action_just_pressed(i, G.fire) then
        G.ready[i] = not G.ready[i]
        play(G.ready[i] and sound.snd_select or sound.snd_back, C08)
      end
      if i == 0 and cw.action_just_pressed(i, G.join) and G.best_floor > 20 then -- the furthest tileset's first floor, or the first
        local far = ((G.best_floor - 1) // 20) * 20 + 1
        G.start_floor = G.start_floor == 1 and far or 1
        play(sound.snd_move, C08)
      end
      if G.ready[i] then ready = ready + 1 end
    end
  end
  if (n > 0 and ready == n) or G.pick_ticks > 60 * 20 then begin_play() end
end

local C03, C04, C06, C09v, C035 = F(0.3), F(0.4), F(0.6), F(0.9), F(0.35)
local F100 = F(100)
function fixed_update(dt)
  if not cw.shell_update() then return end
  if not G.in_match or not HAVE_SIM then return end
  if cw.shell_join_press() then end -- (players_changed adds them)
  if G.phase == PH_PICK then pick_update() return end
  local S = G.S
  read_input(inp)
  S.idle_anchor = G.idle_anchor ~= 0
  local charm = test_env("CRAWLER_CHARM")
  if charm and S.tick % 300 == 0 then
    for i = 0, S.players - 1 do sim.give_charm(S, i, atoi(charm)) end
  end
  local kills = S.killed_total
  sim.step(S, inp)
  local ev, tick = S.ev, S.tick
  for k = 0, S.ev_n - 1 do -- sounds
    local e = ev[k]
    local kind = e.kind
    if kind == EV_SHOT then
      if e.a < MAXP then play(sound.snd_shot[S.p[e.a].cls], C03) end
    elseif kind == EV_BOOM then play(sound.snd_boom, e.a ~= 0 and C08 or C04)
    elseif kind == EV_PICK then play(e.b == IT_KEY and sound.snd_key or sound.snd_pick, C06)
    elseif kind == EV_DOOR or kind == EV_TRAP or kind == EV_DOORS_OPEN then play(sound.snd_door, C08)
    elseif kind == EV_AMBUSH then
      play(sound.snd_magic, C06)
      G.banner_t = 0
    elseif kind == EV_HURT then
      if tick % 6 == 0 then play(sound.snd_hurt, C04) end
    elseif kind == EV_MAGIC then play(sound.snd_magic, C09v)
    elseif kind == EV_EXIT then play(sound.snd_exit, C08)
    elseif kind == EV_SPAWNER_DIE then play(sound.snd_boom, C07)
    end
  end
  if S.killed_total ~= kills and tick % 3 == 0 then play(sound.snd_kill, C035) end
  callouts_step()
  -- the floor's tally: a card for a second and a half or so (any player's fire, magic or join goes on after half a
  -- second), then down to the next floor: under three seconds from the stair to play
  if S.state == ST_WON then
    G.tally_t = G.tally_t + 1
    if G.tally_t < TALLY_TICKS then
      local go = false
      for i = 0, S.players - 1 do
        go = cw.action_just_pressed(i, G.fire) or cw.action_just_pressed(i, G.magic) or cw.action_just_pressed(i, G.join) or go
      end
      if go and G.tally_t > 30 then G.tally_t = TALLY_TICKS end
    end
  end
  if S.state == ST_WON and G.tally_t >= TALLY_TICKS then -- down to the next floor
    G.tally_t = 0
    G.floors_done = G.floors_done + 1
    local next = S.next_floor
    if maze.count() > 0 and next > maze.count() then next = 1 end -- the bottom: round again from the top
    floor_go(next)
  elseif S.state == ST_OVER then
    G.over_ticks = G.over_ticks + 1
    if G.over_ticks > 60 * 4 then -- the team fell: the floor again, everyone back with fresh health
      G.over_ticks = 0
      for i = 0, MAXP - 1 do
        if S.p[i].active then S.p[i].down = true end
      end
      floor_go(S.floor)
    end
  end
  G.state, G.floor, G.ticks, G.enemies, G.kills = S.state, S.floor, S.tick, S.nenemies, S.killed_total
  G.alive, G.doors, G.keys_used, G.potions_used = sim.alive_players(S), S.doors_opened, S.keys_used, S.potions_used
  G.spawners_down, G.hash, G.carried = S.spawners_killed, S.hash, S.carried
  for i = 0, MAXP - 1 do
    local p = S.p[i]
    G.hp[i], G.score[i], G.px[i], G.py[i], G.idle[i] = p.hp, p.score, trunc(F(p.x * F100)), trunc(F(p.y * F100)), p.idle
  end
  if G.banner_t > 0 then G.banner_t = G.banner_t - 1 end
  publish_tick()
end

-- ── frame ──────────────────────────────────────────────────────────────

local DT60 = F(1.0 / 60.0)
local JERK2 = F(F(0.02) * F(0.02))
function render(alpha)
  local sc = cw.shell_screen_now()
  if hud.prompts_as_pad then hud.prompts_as_pad(sc == cw.SHELL_PLAY or sc == cw.SHELL_PAGE) end
  local level = cw.gfx_effective(cw.GFX_EFFECTS) - 1 -- Low .. Ultra as 0..3; Very Low as Low
  fx.level = level > 0 and level or 0
  do -- init's switches a cart can only see from frame 2 on: applied when first seen
    local q = test_env("CRAWLER_QUALITY")
    if q ~= G.env_quality then
      G.env_quality = q
      if q then cw.quality_set(clamp(atoi(q), 0, cw.QUALITY_COUNT - 1), true) end -- 0 Very Low .. 4 Ultra
    end
    if AUTOPILOT then
      local d = test_env("CRAWLER_CAM_DIST")
      if d ~= G.env_cam_dist then
        G.env_cam_dist = d
        if d then view.cam_dist = F(tonumber(d) or 0) end -- key-art captures: a closer camera
      end
    end
  end
  local S = G.S
  if G.built and HAVE_SIM then
    G.t = F(G.t + DT60)
    local t = G.t
    local w, h = cw.window_size()
    if view.camera then view.camera(S, G.camera, F(w / h)) end -- first: everything is culled against this frame's view
    do
      local px, py, pz = cw.node3d_position(G.camera)
      local c = G.cam_p
      if G.cam_n >= 2 and S.floor_ticks > 2 then
        local jx, jy, jz = F(F(px - F(2 * c[0])) + c[3]), F(F(py - F(2 * c[1])) + c[4]), F(F(pz - F(2 * c[2])) + c[5])
        if F(F(F(jx * jx) + F(jy * jy)) + F(jz * jz)) > JERK2 then G.cam_jerks = G.cam_jerks + 1 end
      end
      c[3], c[4], c[5] = c[0], c[1], c[2]
      c[0], c[1], c[2] = px, py, pz
      G.cam_n = G.cam_n + 1
    end
    if G.lm_frames >= 0 then
      G.lm_frames = G.lm_frames + 1
      if G.lm_frames > 1 then -- after a frame: the light scene has placed its sun
        if view.lightmap then view.lightmap(cw.scene_app_tree(), nil) end
        G.lm_frames = -1
      end
    end
    if view.sync then view.sync(S, t) end
    if fx.events then fx.events(S) end
    if sc == cw.SHELL_PLAY and fx.tick then fx.tick(S, t) end
    if view.get_stats then
      local vs = view.get_stats()
      G.cut, G.walls_drawn, G.drawn = vs.cut, vs.walls_drawn, vs.enemies_drawn
    end
    if view.screen then
      for i = 0, MAXP - 1 do
        local p = S.p[i]
        if p.active then
          local ok, u, v = view.screen(p.x, 1.0, p.y)
          if ok then G.pu[i], G.pv[i] = u, v end
        end
      end
    end
  end
  local show_hud = true
  if AUTOPILOT then
    show_hud = test_env("CRAWLER_NO_HUD") == nil -- key-art captures: the play with no panels and no rings
    view.hide_rings = not show_hud
  end
  if show_hud and G.in_match and cw.shell_hud_shown() and hud.hud then hud.hud() end
  cw.quality_auto_measure(sc == cw.SHELL_PLAY)
  cw.shell_draw()
  publish_frame()
end
