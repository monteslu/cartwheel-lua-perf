-- boardkit in Lua: the rules card grows out of the button hint that opens it (the C kit's bk_rules.h and bk_rules.c).
--
-- A game's prompt line names the action that opens its how-to-play card ("{help} rules"). The kit notes where that
-- glyph was drawn: every prompt line of a game goes through the kit (boardkit/bk_audit.lua), and a line holding one
-- of the rules tokens ("how_to_play" and "help" unless the game names others) has the screen rect of its glyph
-- worked out with cw.prompt_text_size, the measure the engine draws with. When the card opens, it grows from there
-- to its full size in about 0.3 s on an eased curve; its words join once it is mostly open; closing plays the same
-- path back into the icon. At rest the card is drawn exactly as the game draws it.
--
-- Where it grows from (bk.rules_from): 1 a rules glyph drawn on screen in the last frames; 2 the pause menu was up
-- (the middle of the screen); 3 neither (the bottom middle of the screen, where the prompt lines sit).
--
-- Use, in the HUD's 2D pass:
--
--   if rules.begin(help) then draw_help(...) rules.finish() end
--
-- rules.begin is true while the card is open or still closing. The kit sees what the card draws between the two
-- calls: a fill over the whole canvas is the game's dim (its alpha eased with the card: it swells and fades, never
-- blinks), the first other fill is the card's panel, and everything after is the card's contents. While the card
-- moves, the panel and contents are drawn through a 2D transform from the card's rect to the growing rect.
--
-- Debug fields: bk.rules_from, bk.rules_opens, bk.rules (f32 x 20) and bk.rules_probe, as the C kit publishes them.
-- Test switches: BK_RULES_IGNORE_HINT=1, BK_RULES_CYCLE=<frames>, BK_RULES_PROBE=1.
local cw = cw
local M = {}
M.FROM_NONE, M.FROM_HINT, M.FROM_MENU, M.FROM_START = 0, 1, 2, 3
M.SECONDS = 0.3
local MAX_TOKENS, RECENT = 4, 3
local TEXT_FLOOR_MIN = 18.0 / 1080.0 -- the engine's CW_TEXT_FLOOR_MIN
local min, abs = math.min, math.abs

M.drawing, M.inside = false, false

local R = persist.bk_rules
if not R then
  R = { reg = false, tok = {}, ntok = 0, hx = 0, hy = 0, hw = 0, hh = 0, hint_frame = 0, have_hint = false, pause_frame = 0, have_pause = false,
        open = false, t = 0, step_frame = -1, ox = 0, oy = 0, ow = 0, oh = 0, cx = 0, cy = 0, cw = 0, ch = 0,
        from = 0, close_from = 0, opens = 0, origin_is_hint = false, card_given = false, card_found = false,
        panel_a = 1, content_a = 1, dim_k = 1, prev = { 1, 0, 0, 1, 0, 0 }, anim = { 1, 0, 0, 1, 0, 0 }, scale = 1, prev_has = false, xf_on = false,
        f = {}, probe = {}, cells = nil }
  for i = 1, 20 do R.f[i] = 0.0 end
  for i = 1, 24 do R.probe[i] = 0.0 end
  persist.bk_rules = R
end

-- set by boardkit/bk_audit.lua: the game's transform as last set, and a transform set without changing that note
local audit_transform, audit_raw_transform, audit_prompt
function M.bind_audit(get, raw, prompt) audit_transform, audit_raw_transform, audit_prompt = get, raw, prompt end

local DEFAULT_TOKENS = { "how_to_play", "help" }

-- the action names whose glyph opens the rules (at most 4; nil: "how_to_play" and "help")
function M.tokens(names)
  if not names or #names == 0 then names = DEFAULT_TOKENS end
  local n = min(#names, MAX_TOKENS)
  for i = 1, n do R.tok[i] = names[i] end
  R.ntok = n
end

local function reg()
  if R.reg then return end
  R.reg = true
  if R.ntok == 0 then M.tokens(nil) end
  R.cells = { from = cw.debug_field("bk.rules_from", "i32"), opens = cw.debug_field("bk.rules_opens", "i32"),
              f = cw.debug_field("bk.rules", "f32", 20), probe = cw.debug_field("bk.rules_probe", "f32", 24) }
end
M.register = reg

function M.last_from() return R.from end
function M.whole() return R.open and R.t >= 1 end

-- the curve
local function clamp01(x) return x < 0 and 0 or x > 1 and 1 or x end
local function smooth(a, b, x)
  local t = clamp01((x - a) / (b - a))
  return t * t * (3 - 2 * t)
end
-- the eased share of the way open for a time share t (0..1): it leaves the icon gently, speeds up, settles into place
function M.ease(t)
  t = clamp01(t)
  return t * t * (3 - 2 * t)
end
-- the growing rect at time share t from origin to card
function M.rect_at(ox, oy, ow, oh, cx, cy, cw_, ch, t)
  local e = M.ease(t)
  return ox + (cx - ox) * e, oy + (cy - oy) * e, ow + (cw_ - ow) * e, oh + (ch - oh) * e
end
-- alphas at time share t: the panel's, the contents', the dim's (a multiplier of the game's own dim)
function M.alphas(t)
  t = clamp01(t)
  local e = M.ease(t)
  return smooth(0, 0.2, t),   -- the panel fades in as it leaves the icon
         smooth(0.7, 0.97, e), -- the words join once it is mostly open
         smooth(0, 1, t)       -- the dim swells and fades with the card
end

-- where a glyph is: the screen rect of the glyph of {token} in a prompt line's text, with a given measure
-- (measure(text) is cw.prompt_text_size's answer for one line, glyph(token) the drawn glyph's own size).
-- Returns x, y, w, h, or nil when the text has no {token} or it draws nothing.
function M.glyph_rect_with(text, token, px, py, align, measure, glyph)
  if not text or not token or token == "" then return nil end
  local mark = "{" .. token .. "}"
  if #mark > 71 then return nil end
  local at, from = nil, 1
  while true do
    local p = text:find(mark, from, true)
    if not p then break end
    -- a {{ before it is a literal brace, not markup
    local braces, q = 0, p - 1
    while q >= 1 and text:byte(q) == 123 do braces, q = braces + 1, q - 1 end
    if braces % 2 == 0 then
      at = p
      break
    end
    from = p + 1
  end
  if not at then return nil end
  local ls, line = at, 0
  while ls > 1 and text:byte(ls - 1) ~= 10 do ls = ls - 1 end
  for q = 1, ls - 1 do
    if text:byte(q) == 10 then line = line + 1 end
  end
  local le = text:find("\n", at, true) or #text + 1
  if le - ls >= 512 then return nil end
  local line_w = measure(text:sub(ls, le - 1))
  local pre_w = at > ls and measure(text:sub(ls, at - 1)) or 0
  local tx, ty = measure(mark) -- the glyph's item: its box with the pad either side, one line tall
  local gx, gy = glyph(token)
  if gx <= 0 or gy <= 0 or tx <= 0 then return nil end
  local x0 = align == cw.ALIGN_CENTER and px - line_w * 0.5 or align == cw.ALIGN_RIGHT and px - line_w or px
  local pad, lineh = (tx - gx) * 0.5, ty
  return x0 + pre_w + pad, py + line * lineh + (lineh - gy) * 0.5, gx, gy
end

local acts = {}
function M.glyph_rect(font, text, token, player, px, py, size, align)
  local function measure(t) return cw.prompt_text_size(font, t, player, size) end
  local function glyph(tok)
    if #tok >= 72 then return 0, 0 end
    local k = 0
    for name in tok:gmatch("[^|]+") do
      if k >= 4 then break end
      local a = cw.action_find(name)
      if a < 0 then return 0, 0 end
      k = k + 1
      acts[k] = a
    end
    for i = k + 1, #acts do acts[i] = nil end
    if k == 3 then return 0, 0 end
    return cw.prompt_actions_size(acts, player, size)
  end
  return M.glyph_rect_with(text, token, px, py, align, measure, glyph)
end

-- a prompt line was drawn (boardkit/bk_audit.lua): a rules glyph in it outside the card is the hint
function M.prompt(font, text, player, px, py, size, alpha, align)
  reg()
  if M.inside or not text or alpha < 0.05 or not text:find("{", 1, true) then return end
  for i = 1, R.ntok do
    local tok = R.tok[i]
    if #tok + 3 <= 72 and text:find("{" .. tok .. "}", 1, true) then
      local x, y, w, h = M.glyph_rect(font, text, tok, player, px, py, size, align)
      if x then
        R.hx, R.hy, R.hw, R.hh = x, y, w, h
        R.hint_frame, R.have_hint = cw.frame_index(), true
        return
      end
    end
  end
end

-- every 2D pass begins
function M.pass(window)
  if not window then return end
  if cw.shell_screen_now() == cw.SHELL_PAUSE then R.pause_frame, R.have_pause = cw.frame_index(), true end
end

-- a pause item was chosen (boardkit/bk_shell.lua)
function M.menu() R.pause_frame, R.have_pause = cw.frame_index(), true end

local function recent(have, at) return have and at + RECENT >= cw.frame_index() end
local function env_on(name)
  local v = cw.test_env(name)
  return v ~= nil
end

-- the source of an opening or a closing, and its rect: from, x, y, w, h
local function pick(closing)
  local sx, sy = cw.r2d_canvas_size()
  local hint = recent(R.have_hint, R.hint_frame) and not env_on("BK_RULES_IGNORE_HINT")
  if not closing and recent(R.have_pause, R.pause_frame) then
    local s = sy * 0.04
    return M.FROM_MENU, sx * 0.5 - s * 2, sy * 0.5 - s * 0.5, s * 4, s
  end
  if hint then return M.FROM_HINT, R.hx, R.hy, R.hw, R.hh end
  if closing then return R.from, R.ox, R.oy, R.ow, R.oh end
  local s = sy * 0.035
  return M.FROM_START, sx * 0.5 - s * 0.5, sy * 0.93 - s * 0.5, s, s
end

-- the probe: prompt lines with the rules glyph, their rects published
local probe_style = { size = 0 }
local function probe()
  local tok
  for i = 1, R.ntok do
    if not tok and cw.action_find(R.tok[i]) >= 0 then tok = R.tok[i] end
  end
  if not tok then return end
  local sx, sy = cw.r2d_canvas_size()
  local s = sy * 0.034
  cw.r2d_rect(sx * 0.04, sy * 0.04, sx * 0.92, sy * 0.5, 0, 0, 0, 1)
  cw.prompt_force_device(0, cw.PROMPT_PAD)
  cw.prompt_force_device(1, cw.PROMPT_PAD) -- games bind no keys: every host maps the keyboard to pad 0
  local L = {
    { string.format("a line       {%s}       how to play", tok), 0, sx * 0.08, sy * 0.08, cw.ALIGN_LEFT },
    { string.format("the rules are one press away:       {%s}       rules", tok), 1, sx * 0.5, sy * 0.18, cw.ALIGN_CENTER },
    { string.format("right aligned       {%s}       how to play", tok), 0, sx * 0.92, sy * 0.28, cw.ALIGN_RIGHT },
    { string.format("a first line\nthe second       {%s}       here", tok), 1, sx * 0.3, sy * 0.38, cw.ALIGN_CENTER },
  }
  local font, P = cw.ui_font_sans(), R.probe
  for i = 1, 4 do
    local l = L[i]
    audit_prompt(font, l[1], l[2], l[3], l[4], s, 1, 1, 1, 1, l[5])
    local x, y, w, h = M.glyph_rect(font, l[1], tok, l[2], l[3], l[4], s, l[5])
    P[i * 4 - 3], P[i * 4 - 2], P[i * 4 - 1], P[i * 4] = x or 0, y or 0, w or 0, h or 0
  end
  -- the naive rect (the control): the text before the token measured as plain words, markup and all
  probe_style.size = s
  local pre = cw.font_measure(font, "a line       ", probe_style)
  P[17], P[18], P[19], P[20] = L[1][3] + pre, P[2], P[3], P[4]
  P[21], P[22], P[23], P[24] = sx, sy, 1, 0
  cw.debug_set(R.cells.probe, P)
end

-- the card
local function publish()
  local f = R.f
  f[1], f[2] = R.from, R.t
  f[3], f[4], f[5], f[6] = R.ox, R.oy, R.ow, R.oh
  f[7], f[8], f[9], f[10] = R.hx, R.hy, R.hw, R.hh
  f[11], f[12], f[13], f[14] = R.cx, R.cy, R.cw, R.ch
  f[15] = R.have_hint and (cw.frame_index() - R.hint_frame) or -1
  f[16], f[17], f[18] = R.close_from, R.opens, R.hint_frame & 0xffff
  f[19], f[20] = R.origin_is_hint and 1.0 or 0.0, 0
  cw.debug_set(R.cells.from, R.from)
  cw.debug_set(R.cells.opens, R.opens)
  cw.debug_set(R.cells.f, f)
end

-- Each frame the HUD is drawn, with whether the rules card is open: true while it should be drawn.
function M.begin(open)
  reg()
  local fr = cw.frame_index()
  local cyc = tonumber(cw.test_env("BK_RULES_CYCLE") or "")
  if cyc and cyc >= 1 then open = (fr // math.floor(cyc)) % 2 == 1 end
  if env_on("BK_RULES_PROBE") then probe() end
  if open and not R.open then -- opening: from the glyph that opened it, the pause menu, or the bottom middle
    R.from, R.ox, R.oy, R.ow, R.oh = pick(false)
    R.origin_is_hint = R.from == M.FROM_HINT
    R.opens = R.opens + 1
    R.close_from = 0
  elseif not open and R.open then -- closing: back into the glyph on screen, else where it came from
    R.close_from, R.ox, R.oy, R.ow, R.oh = pick(true)
    R.origin_is_hint = R.close_from == M.FROM_HINT
  end
  R.open = open
  if fr ~= R.step_frame then -- once a frame, on the frame clock every host answers alike
    R.step_frame = fr
    local dt = cw.frame_dt()
    if not (dt > 0) then dt = 0 end
    if dt > 0.1 then dt = 0.1 end
    R.t = clamp01(R.t + (open and dt or -dt) / M.SECONDS)
  end
  publish()
  M.drawing = false
  if R.t <= 0 and not open then return false end
  M.inside = true
  if R.t >= 1 then return true end -- at rest: drawn as the game draws it
  R.panel_a, R.content_a, R.dim_k = M.alphas(R.t)
  R.card_given, R.card_found, R.xf_on, R.scale = false, false, false, 1
  local has, p = audit_transform()
  R.prev_has = has
  if has then for i = 1, 6 do R.prev[i] = p[i] end end
  M.drawing = true
  return true
end

local function set_card(x, y, w, h)
  R.cx, R.cy, R.cw, R.ch = x, y, w, h
  R.card_found = true
  if w <= 0 or h <= 0 then return end
  local ax, ay, aw, ah = M.rect_at(R.ox, R.oy, R.ow, R.oh, x, y, w, h, R.t)
  local sx, sy = aw / w, ah / h
  R.scale = min(sx, sy)
  local a = R.anim
  a[1], a[2], a[3], a[4], a[5], a[6] = sx, 0, 0, sy, ax - x * sx, ay - y * sy
  if R.prev_has then a[1], a[2], a[3], a[4], a[5], a[6] = cw.xform2d_mul(R.prev, a) end
  audit_raw_transform(a)
  R.xf_on = true
end

-- the card's rect (canvas pixels), when its first fill is not its panel. Call after rules.begin.
function M.card(x, y, w, h)
  if not M.drawing then
    R.cx, R.cy, R.cw, R.ch = x, y, w, h
    return
  end
  R.card_given = true
  set_card(x, y, w, h)
end

-- the alpha for a fill or stroke with these bounds, and whether it is the dim (drawn untransformed)
function M.shape(x, y, w, h)
  if not M.drawing then return 1, false end
  local sx, sy = cw.r2d_canvas_size()
  if x <= 1 and y <= 1 and x + w >= sx - 1 and y + h >= sy - 1 then return R.dim_k, true end
  if not R.card_found then
    set_card(x, y, w, h)
    return R.panel_a, false
  end
  local e = sy * 0.025 -- a shadow under it, an inset border: the panel too
  if abs(x - R.cx) <= e and abs(y - R.cy) <= e and abs(w - R.cw) <= e and abs(h - R.ch) <= e then return R.panel_a, false end -- the panel again
  return R.content_a, false
end
function M.text_alpha() return M.drawing and R.content_a or 1 end
-- words too small for the engine's floor at the card's present scale wait until it is big enough
function M.text_fits(size)
  if not M.drawing or size <= 0 then return true end
  local _, sy = cw.r2d_canvas_size()
  return size * R.scale >= sy * TEXT_FLOOR_MIN * 1.05
end

-- around a dim's draw
function M.untransformed(on)
  if not R.xf_on then return end
  if on then audit_raw_transform(R.prev_has and R.prev or nil) else audit_raw_transform(R.anim) end
end

-- after the card is drawn (only when rules.begin was true)
function M.finish()
  if M.drawing and R.xf_on then audit_raw_transform(R.prev_has and R.prev or nil) end
  M.drawing, M.inside = false, false
  R.xf_on = false
end

return M
