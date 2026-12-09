-- boardkit in Lua: the standard lobby, the title's pages and the credits screen, on the engine's game shell (the C
-- kit's bk_shell.h and bk_shell.c).
--
-- Lobby: every game seats one to four players, each a person on a pad of their own, a person passing a pad (a hot
-- seat), or a CPU at Easy, Normal or Hard. The shell's join screen already offers all three; lobby_desc fills its
-- seat names and colours. A test switch (cw.test_env) skips the menus:
--   <ENV>=c2,c2      two Hard CPUs        <ENV>=p,c1   a person on a pad and a Normal CPU
-- (":" separates as well as ","), which is how a self-playing cart starts. The switch is read in the shell's menu
-- tick: title_desc wires it.
--
-- The title (title_desc): two items of the game's between Play and Settings, "How to play" and "Credits", each a
-- page the shell opens: How to play is the game's own drawing, Credits the kit's card.
--
-- Credits: a full-screen card: the game's title, its lines (code, art, fonts, sounds and their licences), and the
-- one place a real game may be named: an "inspired by" line.
local cw = cw
local r2d = require "boardkit.bk_audit"
local rules = require "boardkit.bk_rules"
local C = require "boardkit.bk_contrast"

local M = {}
local DEFAULT_NAMES = { "Player 1", "Player 2", "Player 3", "Player 4" }

M.seat_color = C.seat_color

local K = persist.bk_shell
if not K then
  K = { test_started = false, cover_hooked = false, as_pad = {}, cover = { text = "", ex = 0, ey = 0, ez = 0, ax = 0, ay = 0, az = 0, fov = 0, range = 0, blur = 0 } }
  persist.bk_shell = K
end
local TITLE, GAME_PAUSE_ITEM

-- Fill a shell desc for a 1..max_players (<= 4) seat board game: CPU and hot seats on, the seat names and colours
-- given (nil: "Player 1".. and the kit's four seat colours; colours are arrays { r, g, b, a }).
function M.lobby_desc(d, max_players, names, colors)
  if max_players < 1 or max_players > 4 then error("bk_shell.lobby_desc: " .. max_players .. " players (1..4: the series' cap)") end
  r2d.register() -- the contrast audit's debug fields, before any host reads the table
  d.max_players = max_players
  d.shared_screen = true
  d.cpu_seats = max_players > 1
  d.hot_seats = max_players > 1
  d.seat_names, d.seat_colors = {}, {}
  for s = 1, 4 do
    d.seat_names[s] = names and names[s] or DEFAULT_NAMES[s]
    d.seat_colors[s] = colors and colors[s] or { C.seat_color(s - 1) }
  end
end

function M.lobby_started_by_test() return K.test_started end

-- While the title shows: when the environment switch `env` is set, start the match with those seats (once). True
-- when it started one.
function M.lobby_test_start(env)
  if K.test_started or cw.shell_screen_now() ~= cw.SHELL_TITLE then return false end
  local v = cw.test_env(env)
  if not v or v == "" then return false end
  local seats, n, i = {}, 0, 1
  while i <= #v and n < 4 do
    local c = v:sub(i, i)
    if c == "p" then
      n = n + 1
      seats[n] = cw.SHELL_SEAT_PAD
    elseif c == "h" then
      n = n + 1
      seats[n] = cw.SHELL_SEAT_HOT
    elseif c == "c" and v:sub(i + 1, i + 1):match("[0-2]") then
      n = n + 1
      seats[n] = tonumber(v:sub(i + 1, i + 1))
      i = i + 1
    else
      error(string.format("bk_shell.lobby_test_start: %s=%s: seats are p (pad), h (hot seat), c0..c2 (CPU), separated by , or :", env, v))
    end
    i = i + 1
    local sep = v:sub(i, i)
    if sep == "," or sep == ":" then i = i + 1 end
  end
  K.test_started = true
  cw.info(string.format("boardkit: %s=%s: starting with %d seats", env, v, n))
  cw.shell_start_seats(n, seats)
  return true
end

-- the credits card: c = { title =, inspired_by =, lines = { ... }, font = }
local cst = { size = 0, color = { 0, 0, 0, 1 }, wrap_width = 0, align = 0, own_backdrop = true }
local function credits_card(c, sx, sy, a, prompt)
  local f = c.font and c.font ~= 0 and c.font or cw.ui_font_sans()
  r2d.rect(0, 0, sx, sy, 0.02, 0.02, 0.04, 0.72 * a)
  local w, h = sx * 0.62, sy * 0.78
  local x, y = (sx - w) * 0.5, (sy - h) * 0.5 + (1 - a) * sy * 0.03
  r2d.rect(x, y, w, h, 0.95, 0.92, 0.85, a)
  r2d.rect_lines(x + 8, y + 8, w - 16, h - 16, 2, 0.45, 0.33, 0.2, a)
  local ts, ls = sy * 0.055, sy * 0.028
  local st, col = cst, cst.color
  st.size, st.wrap_width, st.align = ts, w * 0.86, cw.ALIGN_CENTER
  col[1], col[2], col[3], col[4] = 0.13, 0.1, 0.08, a
  local cy = y + h * 0.07
  local _, mh = r2d.text(f, c.title, x + w * 0.07, cy, st)
  cy = cy + mh + ls
  if c.inspired_by and c.inspired_by ~= "" then
    st.size = ls * 1.1
    col[1], col[2], col[3], col[4] = 0.42, 0.27, 0.14, a
    _, mh = r2d.text(f, c.inspired_by, x + w * 0.07, cy, st)
    cy = cy + mh + ls
  end
  st.size = ls
  col[1], col[2], col[3], col[4] = 0.13, 0.1, 0.08, a
  for i = 1, c.lines and #c.lines or 0 do
    _, mh = r2d.text(f, c.lines[i], x + w * 0.07, cy, st)
    cy = cy + mh + ls * 0.45
  end
  if prompt then r2d.prompt_text(f, "{ui_accept} close", -1, sx * 0.5, y + h - ls * 2.2, ls, 0.13, 0.1, 0.08, a, cw.ALIGN_CENTER) end
end

-- the card as a title page: drawn whole, no close prompt (the shell draws the way back)
function M.credits_page(c, sx, sy) credits_card(c, sx, sy, 1, false) end

-- the title

-- a pause item was chosen (the game's own handler follows): a rules card that opens now grows from the menu
local function pause_item(index)
  rules.menu()
  GAME_PAUSE_ITEM(index)
end

local function title_page(index, sx, sy)
  if index == 0 and TITLE.how_to_play then TITLE.how_to_play(sx, sy)
  elseif index == 1 and TITLE.credits then M.credits_page(TITLE.credits, sx, sy)
  else error("bk_shell: a page " .. index .. " with nothing to draw it") end
end

local function env_set(name)
  local v = cw.test_env(name)
  return v ~= nil and v ~= "" and v ~= "0", v
end

-- Cover staging (the test switch BK_COVER="ex,ey,ez,tx,ty,tz[,fov[,focus_range[,blur]]]"): two pre_render hooks. The
-- camera is placed before the nodes run; the focus after them. Reads the switch each frame (it arrives from frame 2).
local function cover_pre_render(tree, focus)
  if cw.frame_index() < 1 then return end
  local set, v = env_set("BK_COVER")
  if not set then return end
  local cv = K.cover
  if v ~= cv.text then
    local f = {}
    for num in v:gmatch("[^,]+") do f[#f + 1] = tonumber(num) end
    if #f < 6 then error('BK_COVER: want ex,ey,ez,tx,ty,tz[,fov[,focus_range[,blur]]], got "' .. v .. '"') end
    cv.text = v
    cv.ex, cv.ey, cv.ez, cv.ax, cv.ay, cv.az = f[1], f[2], f[3], f[4], f[5], f[6]
    cv.fov, cv.range, cv.blur = f[7] or 0, f[8] or 0, f[9] or 0
  end
  if not focus then
    local cam = cw.render3d_camera(tree)
    if not cam or not cw.node_valid(cam) then return end
    cw.node3d_set_position(cam, cv.ex, cv.ey, cv.ez)
    cw.node3d_look_at(cam, cv.ax, cv.ay, cv.az, 0, 1, 0)
    if cv.fov > 0 then cam.fov = cv.fov end
  elseif cv.blur > 0 then
    local s = cw.pipeline_settings(cw.pipeline_of(tree))
    local dx, dy, dz = cv.ax - cv.ex, cv.ay - cv.ey, cv.az - cv.ez
    cw.set(s, "cw_post_settings", "dof", true)
    cw.set(s, "cw_post_settings", "dof_focus_distance", math.sqrt(dx * dx + dy * dy + dz * dz))
    cw.set(s, "cw_post_settings", "dof_focus_range", cv.range > 0 and cv.range or 1)
    cw.set(s, "cw_post_settings", "dof_blur", cv.blur)
    cw.set(s, "cw_post_settings", "dof_near_blur", 0.6)
  end
end

local function title_menu_update(screen)
  if not K.cover_hooked and cw.scene_app_tree() then
    local tree = cw.scene_app_tree()
    cw.tree_add_hook(tree, 2, -1000, function(t) cover_pre_render(t or tree, false) end)
    cw.tree_add_hook(tree, 2, 1000, function(t) cover_pre_render(t or tree, true) end)
    K.cover_hooked = true
  end
  if TITLE.test_env and screen == cw.SHELL_TITLE then M.lobby_test_start(TITLE.test_env) end
  if TITLE.menu_update then TITLE.menu_update(screen) end
end

-- Fill a shell desc's title items ("How to play", "Credits"), draw_page and menu_update from
-- t = { test_env =, credits =, how_to_play = function(sx, sy), menu_update = function(screen) }.
-- Call after lobby_desc, before cw.shell_init.
function M.title_desc(d, t)
  if not t then error("bk_shell.title_desc: no title") end
  TITLE = t
  d.title_items = { t.how_to_play and "How to play" or nil, t.credits and "Credits" or nil }
  d.draw_page = title_page
  d.menu_update = title_menu_update
  if d.pause_item and d.pause_item ~= pause_item then
    GAME_PAUSE_ITEM = d.pause_item
    d.pause_item = pause_item
  end
end

-- Prompts for a keyboard or mouse player: the games bind no keys (every wasmcart host maps the keyboard to pad 0),
-- so a player the engine sees on the keyboard or on the mouse is shown the pad's glyphs. Call once a frame from
-- render, before any prompt is drawn. It undoes only its own forcing.
local MAX_PLAYERS = cw.INPUT_MAX_PLAYERS or 4
function M.prompt_pad()
  local as_pad = K.as_pad
  for p = 0, MAX_PLAYERS - 1 do
    -- undo the kit's own forcing (left alone when a test forced another device since)
    if as_pad[p] and cw.prompt_device_of(p) == cw.PROMPT_PAD then cw.prompt_force_device(p, cw.PROMPT_NONE) end
    as_pad[p] = false
    local d = cw.prompt_device_of(p)
    if d == cw.PROMPT_KEYBOARD or d == cw.PROMPT_MOUSE then
      cw.prompt_force_device(p, cw.PROMPT_PAD)
      as_pad[p] = true
    end
  end
end

-- Art frames: true while the test switch BK_NO_HUD is set (not "0"), or BK_COVER stages a cover. A game skips its HUD,
-- prompts and cursor marks then.
function M.hud_hidden()
  if env_set("BK_NO_HUD") then return true end
  if cw.frame_index() < 1 then return false end -- BK_COVER arrives later in a run: not read in the first frame
  return (env_set("BK_COVER"))
end

return M
