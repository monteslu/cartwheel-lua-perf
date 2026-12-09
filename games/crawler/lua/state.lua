-- Crawler in Lua: what every module shares. A source port of the C game beside it (../c/src, from
-- more-cartwheel-examples' games/crawler at the commit in ../game.json), on the Lua player.
--
--   state.lua      the constants of game.h and maze.h, the variant (auto, bench), the one sim and the one G
--   maze.lua       maze.c: a floor read from levels/<n>.cwmaze
--   sim.lua        sim.c: the rules, fixed tick
--   bot.lua        bot.c: the bots of the auto and bench carts
--   mazebuild.lua  mazebuild.c: a floor's still scenery
--   view.lua       view.c: what moves, the camera
--   fx.lua         fx.c: the effects
--   hud.lua, sound.lua, main.lua   main.c: the HUD, the generated sounds, the hooks, the shell, the debug fields
--
-- The layout every module goes by, so that each reads as its C file does:
--   * A C struct is a table with the C field names. The sim is one table, `S` (C's `sim`), made by sim.new().
--   * A C array is a table indexed from 0: S.p[0..MAXP-1], S.e[0..MAXE-1], S.b, S.g, S.sp, S.x, S.z, S.ev[0..],
--     and so every id, modulo and loop bound reads as the C does. Every slot exists from the start (a struct array
--     is filled with its tables once, at sim.new or maze load) and is reused: a tick makes no table.
--   * A two-dimensional C array a[MZ_MAX][MZ_MAX], indexed [y][x], is ONE flat table indexed y * MZ_MAX + x
--     (S.t, S.door_open, S.wall_hp, S.tile_nav, S.sp_at, and the maze's m.t and m.tgroup). The flow grids are
--     flat in C already (S.flow[y * FG + x]).
--   * A small fixed C array of bytes inside a struct (the maze's start[4][2], exit[k][3], tele[k][2], trap[k][3],
--     ambush[k][5]) is a table from 0 of tables from 0: m.start[i][0], m.exit[k][2].
--   * bool is a Lua boolean; an int is a Lua integer (use // and math.tointeger where C truncates; a C cast
--     (int)x of a float truncates toward zero); a float is a number rounded with math.fround after EVERY float
--     operation, with float constants rounded once, so the numbers are C's bit for bit. The engine's own math
--     (cw.sin, cw.cos, cw.atan2, cw.pow, cw.sqrt...) takes and gives floats as C's cw_sin does.
--   * An engine handle (cw_navmesh, cw_crowd, cw_crowd_agent, a sound) is the integer the binding gives.
--   * The events: S.ev[k] = { kind =, a =, b =, x =, y =, z =, w = }, S.ev_n of them; fx.events(S) consumes them.
--   * A module is a table of its C file's functions by their C names without the file's prefix: sim.step(S, inp)
--     is sim_step, sim.floor_start(S, m), maze.load(n) -> m or nil, view.sync(S, time), fx.tick(S, time),
--     bot.input(S, i, inp) is crawler_bot. File-scope C variables other files read are module fields
--     (view.cam_dist is g_cam_dist).
--   * The input of a tick: inp[i] = { mx =, my =, fire =, magic =, magic_held =, join = } for i = 0..MAXP-1.
local M = {}

-- game.h
M.MAXP, M.MAXE, M.MAXB, M.MAXG, M.MAXX, M.MAXEV, M.MAXZ = 4, 3000, 768, 640, 96, 4096, 48
M.MZ_MAX, M.MZ_TILE = 48, 2.0
M.MZ_MAXSPAWN, M.MZ_MAXITEM, M.MZ_MAXPROP, M.MZ_MAXLIGHT, M.MZ_MAXMON, M.MZ_MAXEXIT, M.MZ_MAXTELE, M.MZ_MAXTRAP, M.MZ_MAXAMBUSH = 64, 320, 640, 128, 256, 4, 16, 16, 8
M.MAXSP = M.MZ_MAXSPAWN
M.FG = M.MZ_MAX * 2
M.TICK = 60.0
M.VIEW_HW, M.VIEW_HH = math.fround(21.3), 12.0
M.TETHER_HW, M.TETHER_HH = math.fround(19.3), math.fround(9.6)
M.IDLE_TICKS, M.IDLE_FADE, M.SCREEN_CAP = 300, 120, 120

local function enum(names, t) for i, n in ipairs(names) do M[n] = i - 1 end; if t then M[t] = #names end end
enum({ "EK_SHADE", "EK_GHOUL", "EK_IMP", "EK_SLINGER", "EK_HEXER", "EK_DREAD", "EK_PILFERER", "EK_OGRE", "EK_HOUND", "EK_BLOATER", "EK_SKITTER", "EK_SPORELING" }, "EK_KINDS")
enum({ "CL_BRUTE", "CL_WARDEN", "CL_MAGE", "CL_RANGER" }, "CL_KINDS")
enum({ "CH_TRIPLE", "CH_RAPID", "CH_PIERCE", "CH_BOUNCE", "CH_SEEKER", "CH_CHAIN", "CH_FROST", "CH_EMBERS", "CH_WARD", "CH_REPULSE", "CH_SHROUD", "CH_LODESTONE",
  "CH_FIREBOMBS", "CH_HASTE", "CH_GIANT", "CH_FORTUNE" }, "CH_KINDS")
enum({ "EV_SHOT", "EV_HIT", "EV_KILL", "EV_BOOM", "EV_HURT", "EV_DOWN", "EV_REJOIN", "EV_PICK", "EV_KEY", "EV_DOOR", "EV_SPAWN", "EV_SPAWNER_HIT", "EV_SPAWNER_DIE",
  "EV_MAGIC", "EV_FOOD_BREAK", "EV_POTION_BREAK", "EV_WALL_BREAK", "EV_TRAP", "EV_TELEPORT", "EV_EXIT", "EV_FLOOR", "EV_MELEE", "EV_SWIPE", "EV_ESHOT", "EV_LOB_LAND",
  "EV_DRAIN", "EV_STEAL", "EV_CLOUD", "EV_CHARM", "EV_ELIXIR", "EV_CHEST", "EV_STUN", "EV_DOORS_OPEN", "EV_SHATTER", "EV_ARC", "EV_BOUNCE", "EV_TREASURE", "EV_FIREBOMB", "EV_AMBUSH" })
enum({ "SK_AXE", "SK_HAMMER", "SK_FIRE", "SK_ARROW", "SK_IMPFIRE", "SK_LOB", "SK_HEX", "SK_FIREBOMB" }, "SK_KINDS")
enum({ "ST_PLAY", "ST_EXIT", "ST_OVER", "ST_WON" })
-- maze.h
enum({ "MZ_THEME_CRYPT", "MZ_THEME_SEWER", "MZ_THEME_FOUNDRY", "MZ_THEME_GROTTO", "MZ_THEME_CATHEDRAL", "MZ_THEME_ABYSS" }, "MZ_THEMES")
enum({ "T_FLOOR", "T_WALL", "T_DOOR", "T_BREAK", "T_TRAPWALL", "T_VOID" })
enum({ "IT_KEY", "IT_POTION", "IT_GOLD", "IT_CUP", "IT_CHEST", "IT_CHEST_TRAP", "IT_ROAST", "IT_BREAD", "IT_FLAGON", "IT_PLATE", "IT_ELIXIR", "IT_CHARM" }, "IT_KINDS")
enum({ "EL_ARMOR", "EL_SHOT", "EL_SHOTSPEED", "EL_MAGIC", "EL_MELEE", "EL_SPEED" }, "EL_KINDS")

-- the variant a cart is: crawler_auto packs auto.lua, crawler_bench packs bench.lua (the C game's compile-time
-- CRAWLER_AUTOPILOT, CRAWLER_AUTO_PLAYERS, CRAWLER_BENCH_FLOOR and CRAWLER_BENCH_CROWD); the game packs neither
do
  local ok, v = pcall(require, "bench")
  if not ok then ok, v = pcall(require, "auto") end
  M.AUTOPILOT = ok
  M.AUTO_PLAYERS = ok and v.players or 2
  M.BENCH_FLOOR = ok and v.floor or 0
  M.BENCH_CROWD = ok and v.crowd or 0
end

-- the one sim (sim.lua fills it: sim.new) and the one G (main.lua's), kept across a reload
persist.crawler = persist.crawler or { G = {} }
M.P = persist.crawler
M.G = M.P.G

return M
