-- Pirates in Lua: a source port of the C game beside it (../pirates-c/src/main.c, from more-cartwheel-examples'
-- games/pirates at the commit in assets.lock), on the Lua player. Four captains on one island map: collect cargo,
-- bank it at your harbor, fire broadsides, buy upgrades; a cooperative voyage, a treasure race or teams.
--
--   state.lua   the game's state (the C game's G), shared by every module
--   coast.lua, lagoon.lua   the two maps: shorelines and terrain height
--   sim.lua     the fixed-tick simulation: sailing, wind, navigation, cannons, cargo, the volcano, the AI captains
--   world.lua   the scene: islands, harbors, ships, cargo, and each frame's visuals
--   fx.lua, sound.lua   particles and generated sounds
--   hud.lua     the HUD and the title, pause and result screens
--   requests.lua   the debug requests the checks use (the C game's cmd_*)
--   main.lua    the hooks, the input map, the settings and the debug fields the checks read
--
-- The simulation runs only in fixed_update from the input snapshot, with every float rounded as the C game holds
-- it, so the debug field pirates.hash is the same number in both games at every tick.
local cw = cw
local st = require "state"
local G, E = st.G, st.eruption
local sim = require "sim"
local world = require "world"
local hud = require "hud"
local snd = require "sound"
local requests = require "requests"
local bench = require "bench"
local AUTO = pcall(require, "auto") -- pirates_auto packs auto.lua: four captains sailed by the game, no input

local CAPTAINS, SHIPS = st.CAPTAINS, st.SHIPS
local TITLE, PLAYING = st.TITLE, st.PLAYING

-- the save: what the C game keeps in its save_data { magic, gfx, text }
local SAVE_MAGIC = 0x50495231
local function save_get(i) return cw.app_save_i32(i) & 0xffffffff end
local function text_settings_save()
  if save_get(0) ~= SAVE_MAGIC then cw.app_save_i32(0, SAVE_MAGIC); cw.app_save_i32(1, 0) end
  cw.app_save_i32(2, (cw.app_save_i32(2) & ~0xff) | (cw.text_scale_saved() & 0xff))
  cw.save_commit()
end
local function quality_changed()
  world.apply_graphics()
  local word = cw.quality_saved() & 0xffffffff
  if word ~= save_get(1) then cw.app_save_i32(0, SAVE_MAGIC); cw.app_save_i32(1, word); cw.save_commit() end
end

-- the debug fields the checks read (the C game's names): written once a tick and once a frame
local C
local function fields_init()
  local function i32(name, n) return cw.debug_field(name, "i32", n or 1) end
  C = {
    eruption_warning = i32("pirates.eruption_warning"), eruptions = i32("pirates.eruptions"), rock_impacts = i32("pirates.rock_impacts"),
    map = i32("pirates.map"), state = i32("pirates.state"), paused = i32("pirates.paused"),
    protection = i32("pirates.protection", CAPTAINS), cooldown = i32("pirates.cooldown", CAPTAINS),
    mode = i32("pirates.mode"), humans = i32("pirates.humans"), autopilot = i32("pirates.autopilot"), tick = i32("pirates.tick"),
    time = i32("pirates.time"), quota = i32("pirates.quota"), voyage_stage = i32("pirates.voyage_stage"),
    objective_notice_ticks = i32("pirates.objective_notice_ticks"), patrol_defeats = i32("pirates.patrol_defeats"),
    final_quota = i32("pirates.final_quota"), winner = i32("pirates.winner"),
    bank_n = { [0] = i32("pirates.bank0"), i32("pirates.bank1"), i32("pirates.bank2"), i32("pirates.bank3") },
    supply_wood = i32("pirates.supply_wood"), supply_coin = i32("pirates.supply_coin"), supply_iron = i32("pirates.supply_iron"),
    alert = i32("pirates.alert"), label_overlaps = i32("pirates.label_overlaps"), label_overlaps_max = i32("pirates.label_overlaps_max"),
    shot_peak = cw.debug_field("pirates.shot_peak", "f32", 1), shot_aim_error = cw.debug_field("pirates.shot_aim_error", "f32", 1),
    cargo_notice_ticks = i32("pirates.cargo_notice_ticks", CAPTAINS), hit_ticks = i32("pirates.hit_ticks", SHIPS),
    hit_amount = i32("pirates.hit_amount", SHIPS), canvas_weights = cw.debug_field("pirates.canvas_weights", "f32", SHIPS),
    shots = i32("pirates.shots"), goods = i32("pirates.goods"),
    bank = i32("pirates.bank", CAPTAINS), held = i32("pirates.held", CAPTAINS), hp = i32("pirates.hp", CAPTAINS),
    pos = i32("pirates.pos", CAPTAINS * 2),
    hash = cw.debug_field("pirates.hash", "u32", 1), ripples = cw.debug_field("pirates.ripples", "u32", 1),
    gpu_ms = cw.debug_field("pirates.gpu_ms", "f32", 1),
  }
end
-- what a tick changes
local function fields_tick()
  local set = cw.debug_set
  set(C.eruption_warning, E.warning); set(C.eruptions, E.count); set(C.rock_impacts, E.impacts)
  set(C.map, G.active_map); set(C.state, G.state); set(C.mode, G.mode); set(C.humans, G.humans)
  set(C.autopilot, G.autopilot); set(C.tick, G.tick); set(C.time, G.time_left); set(C.quota, G.quota)
  set(C.voyage_stage, G.voyage_stage); set(C.objective_notice_ticks, G.objective_notice_ticks)
  set(C.patrol_defeats, G.patrol_defeats); set(C.final_quota, G.final_quota); set(C.winner, G.winner)
  set(C.alert, G.alert); set(C.shots, G.shots_fired); set(C.goods, G.goods_taken)
  set(C.shot_aim_error, G.shot_aim_error)
  set(C.hash, G.hash); set(C.ripples, G.ripple_hash)
  local s0 = G.ships[0]
  set(C.supply_wood, s0.stored[st.TIMBER]); set(C.supply_coin, s0.stored[st.COIN]); set(C.supply_iron, s0.stored[st.IRON])
  for i = 0, CAPTAINS - 1 do
    local s = G.ships[i]
    set(C.bank_n[i], s.bank)
    set(C.cargo_notice_ticks, G.cargo_notice_ticks[i], i)
    -- (pirates.bank, held, hp, protection, cooldown and pos are what the C game's debug_update copies: the values
    -- of the last debug_update, which sim.debug_update leaves in G.dbg_*)
    set(C.bank, G.dbg_bank[i], i); set(C.held, G.dbg_held[i], i); set(C.hp, G.dbg_hp[i], i)
    set(C.protection, G.dbg_protection[i], i); set(C.cooldown, G.dbg_cooldown[i], i)
    set(C.pos, G.dbg_pos[2 * i], 2 * i); set(C.pos, G.dbg_pos[2 * i + 1], 2 * i + 1)
  end
  for i = 0, SHIPS - 1 do
    set(C.hit_ticks, G.hit_ticks[i], i); set(C.hit_amount, G.hit_amount[i], i)
  end
end
-- what a frame changes (the view's own numbers)
local function fields_frame()
  local set = cw.debug_set
  set(C.paused, G.paused); set(C.state, G.state)
  set(C.label_overlaps, G.label_overlaps); set(C.label_overlaps_max, G.label_overlaps_max)
  set(C.shot_peak, G.shot_peak); set(C.gpu_ms, G.gpu_ms)
  for i = 0, SHIPS - 1 do set(C.canvas_weights, G.canvas_weights[i], i) end
end

function init()
  if not cw.input_load_bindings_asset("input.cfg") then cw.warn("pirates: input.cfg had errors") end
  G.turn_l = cw.action_find("turn_left"); G.turn_r = cw.action_find("turn_right")
  G.sail_u = cw.action_find("sail_up"); G.sail_d = cw.action_find("sail_down")
  G.aim_l = cw.action_find("aim_left"); G.aim_r = cw.action_find("aim_right")
  G.fire_l = cw.action_find("fire_left"); G.fire_r = cw.action_find("fire_right"); G.dock = cw.action_find("dock")
  G.up_hull = cw.action_find("upgrade_hull"); G.up_sails = cw.action_find("upgrade_sails")
  G.up_guns = cw.action_find("upgrade_guns"); G.start = cw.action_find("start")
  G.map_next = cw.action_find("map_next")
  G.pause = cw.action_find("game_pause"); G.leave = cw.action_find("leave_match")
  G.text_size = cw.action_find("text_size"); G.text_background = cw.action_find("text_background")
  G.mode_l = cw.action_find("mode_left"); G.mode_r = cw.action_find("mode_right")
  G.font = cw.ui_font_sans()
  snd.init()
  G.lever_sun_shadows = cw.quality_lever_add("Sun shadows", { "Off", "On" },
    { very_low = 0, low = 0, medium = 1, high = 1, ultra = 1 })
  G.lever_scenery_detail = cw.quality_lever_add("Scenery detail", { "Coarse", "Reduced", "Full" },
    { very_low = 0, low = 1, medium = 2, high = 2, ultra = 2 })
  cw.quality_auto(true, 0)
  if save_get(0) == SAVE_MAGIC and save_get(1) ~= 0 then cw.quality_restore(save_get(1)) end
  if save_get(0) == SAVE_MAGIC then cw.text_scale_restore(save_get(2) & 0xff) end
  cw.quality_on_change(quality_changed)
  G.no_lightmap = cw.getenv("PIRATES_NO_LIGHTMAP") ~= nil -- dev: the maps lit in real time, for a before and after
  st.hooks.build_map = world.build_map
  world.setup()
  G.post = cw.node_get(G.world, "Post")
  world.apply_graphics()
  G.state = TITLE; G.mode = st.VOYAGE; G.joined = 1; G.humans = 1
  fields_init()
  requests.register()
  bench.register()
  if AUTO then sim.reset_match(st.RACE, 0) end
  sim.debug_update()
  fields_tick()
end

function fixed_update(dt)
  sim.fixed_update()
  fields_tick()
end

-- Prompts draw the pad's glyphs: the game binds no keys (every host maps the keyboard to pad 0 with its own keymap),
-- so a raw key a host still passes, or the mouse, would leave the engine on a device with no bindings and the glyph
-- would draw nothing. Asked once a frame; only this game's own forcing is undone each frame, so a test's stands.
local as_pad = { [0] = false, false, false, false }
local function prompts_as_pad(in_play)
  for p = 0, 3 do
    if as_pad[p] then cw.prompt_force_device(p, cw.PROMPT_NONE); as_pad[p] = false end
    local d = cw.prompt_device_of(p)
    if d == cw.PROMPT_KEYBOARD or (d == cw.PROMPT_MOUSE and in_play) then cw.prompt_force_device(p, cw.PROMPT_PAD); as_pad[p] = true end
  end
end

local previous_state = TITLE
function update(dt)
  prompts_as_pad(true)
  cw.audio_update()
  local tree = cw.scene_app_tree()
  if G.state == PLAYING and previous_state == PLAYING then
    local toggle = false
    for i = 0, CAPTAINS - 1 do
      if G.ships[i].human and cw.action_just_pressed(i, G.pause) then toggle = true end
    end
    if toggle then G.paused = G.paused ~= 0 and 0 or 1; cw.tree_set_paused(tree, G.paused ~= 0) end
    if G.paused ~= 0 then
      for i = 0, CAPTAINS - 1 do
        if G.ships[i].human and cw.action_just_pressed(i, G.leave) then
          G.paused = 0; cw.tree_set_paused(tree, false); G.state = TITLE; G.joined = 1
          break
        end
      end
    end
  end
  previous_state = G.state
  -- the text settings: render only, saved with the graphics settings
  if G.state == TITLE or G.paused ~= 0 then
    local size, back = false, false
    for i = 0, CAPTAINS - 1 do
      if i == 0 or G.ships[i].human then
        size = cw.action_just_pressed(i, G.text_size) or size
        back = cw.action_just_pressed(i, G.text_background) or back
      end
    end
    if size then cw.text_scale_cycle() end
    if back then cw.text_backdrop_cycle() end
    if size or back then text_settings_save() end
  end
  if G.paused == 0 then world.sync_visuals() end
end

function render(alpha)
  G.gpu_ms = cw.pipeline_gpu_ms(cw.pipeline_of(cw.scene_app_tree()))
  cw.quality_auto_measure(G.state == PLAYING and G.paused == 0)
  -- dev and the contrast check: no HUD. (The C game reads it with getenv from its first frame on, which a cart host
  -- cannot set in time; cw.test_env is the engine's read for a switch a host sets after the load.)
  if not cw.test_env("PIRATES_NO_HUD") then hud.draw() end
  fields_frame()
end
