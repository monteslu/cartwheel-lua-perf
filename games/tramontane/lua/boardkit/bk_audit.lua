-- boardkit in Lua: the kit's 2D drawing, with the text audit behind the contrast check (the C kit's bk_audit.h and
-- bk_audit.c).
--
-- In C every source of a game is compiled with a header that sends its cw_r2d_* and cw_prompt_text calls through the
-- kit. In Lua a game draws through this module instead of calling cw.r2d_* itself:
--
--   local r2d = require "boardkit.bk_audit"
--   r2d.begin(desc) ... r2d.rect(x, y, w, h, r, g, b, a) ... r2d.text(font, s, x, y, style) ... r2d.finish()
--
-- Each call draws exactly as the engine would, and the kit:
--   * keeps the contrast rule for every text (boardkit/bk_contrast.lua): its colour is made readable on its own
--     outline, or on what this pass has painted under it; text straight on the 3D table gets an outline to read
--     against. A colour that already reads is unchanged.
--   * while the test switch BK_CONTRAST_AUDIT is "1", notes each text drawn to the window this frame (its box as a
--     share of the canvas, its colour, its outline, its size at 1080 lines, its first characters and the file and
--     line that drew it) in the debug field `bk.contrast` (JSON), rewritten at the end of every window pass.
--   * judges text painted into a render target (a card face) against the fills painted under it, always: the debug
--     field `bk.faces` lists the face texts under the rule.
--   * fades and moves what the rules card draws while it opens or closes (boardkit/bk_rules.lua).
--
-- A text style is a table of cw_text_style's fields; its colours (color, outline_color, shadow_color) are arrays
-- { r, g, b, a }. Nothing here reaches the simulation.
local cw = cw
local C = require "boardkit.bk_contrast"
local rules = require "boardkit.bk_rules"
local min, max, abs, sqrt = math.min, math.max, math.abs, math.sqrt

local M = {}
local AUDIT_MAX, AUDIT_BYTES = 320, 98304
local FILL_MAX, POLY_MAX, FACE_FAILS, FACE_TARGETS, FACE_BYTES = 512, 24, 64, 512, 16384

M.transient = false -- set while the kit draws a text that fades in and out by design: the check leaves it

local A = persist.bk_audit
if not A then
  A = { registered = false, on = false, checked_frame = -1, frame = -1, window = false, has_xf = false, xf = { 1, 0, 0, 1, 0, 0 },
        list = {}, n = 0, dropped = 0, cell = nil, face_cell = nil,
        fails = {}, nfail = 0, per = {}, nper = 0 }
  persist.bk_audit = A
end
-- one pass's fills (not kept across a reload: a pass never spans one)
local F = { open = false, track = false, target = 0, cleared = false, cr = 0, cg = 0, cb = 0, ca = 0, fills = {}, nf = 0 }
local HUD = { scene_set = false, sr = 0, sg = 0, sb = 0, pal = nil, n = 0, window = false }
local FILL_SERIAL = 0

local function face_publish()
  local judged, unknown = 0, 0
  for i = 1, A.nper do judged, unknown = judged + A.per[i].judged, unknown + A.per[i].unknown end
  local parts = { string.format('{"faces":%d,"judged":%d,"unknown":%d,"fails":[', A.nper, judged, unknown) }
  for i = 1, A.nfail do
    local e = A.fails[i]
    parts[#parts + 1] = string.format('%s{"ratio":%.2f,"need":%.1f,"fg":[%.3f,%.3f,%.3f,%.3f],"bg":[%.3f,%.3f,%.3f],"t":"%s","at":"%s"}',
      i > 1 and "," or "", e.ratio, e.need, e.fr, e.fg, e.fb, e.fa, e.br, e.bg, e.bb, e.t, e.at)
  end
  parts[#parts + 1] = "]}"
  cw.debug_set(A.face_cell, table.concat(parts))
end

local function reg()
  if A.registered then return end
  A.registered = true
  A.cell = cw.debug_field("bk.contrast", "bytes", AUDIT_BYTES)
  A.face_cell = cw.debug_field("bk.faces", "bytes", FACE_BYTES)
  cw.debug_set(A.cell, "")
  face_publish() -- nothing painted yet: no faces
end

-- the debug fields from the game's setup on: a host may read the field table once, before a game's first 2D pass
function M.register()
  reg()
  rules.register()
end

local function on()
  reg()
  local f = cw.frame_index() & 0x7fffffff
  if f ~= A.checked_frame then
    A.checked_frame = f
    local v = cw.test_env("BK_CONTRAST_AUDIT")
    A.on = v ~= nil and v:sub(1, 1) == "1"
  end
  return A.on
end

local function xf_pt(x, y)
  if not A.has_xf then return x, y end
  local m = A.xf
  return m[1] * x + m[3] * y + m[5], m[2] * x + m[4] * y + m[6]
end
local function xf_scale()
  if not A.has_xf then return 1.0 end
  local m = A.xf
  return sqrt(abs(m[1] * m[4] - m[2] * m[3]))
end

-- the first 32 bytes of a text, never cutting a UTF-8 character, escaped for JSON
local function clip(s)
  local k = min(#s, 32)
  while k > 0 and s:byte(k) & 0xc0 == 0x80 do k = k - 1 end
  if k > 0 and s:byte(k) & 0x80 ~= 0 then k = k - 1 end
  return (s:sub(1, k):gsub('[%c"\\]', function(ch)
    if ch == '"' or ch == "\\" then return "\\" .. ch end
    return " "
  end))
end
-- the file and line of the game code that drew a text (the caller of the caller of this function)
local function where(level)
  local i = debug.getinfo(level, "Sl")
  if not i then return "?:0" end
  return (i.short_src:match("[^/]*$") or "?") .. ":" .. tostring(i.currentline)
end

local function finite(v) return v == v and v > -math.huge and v < math.huge end

local function note(x, y, w, h, em, r, g, b, a, o_r, og, ob, oa, ow, prompt, s, level)
  if not A.window or not on() or not s or s == "" then return end
  if A.n == AUDIT_MAX then
    A.dropped = A.dropped + 1
    return
  end
  local cvx, cvy = cw.r2d_canvas_size()
  if cvx <= 0 or cvy <= 0 then return end
  local ax, ay = xf_pt(x, y)
  local bx, by = xf_pt(x + w, y)
  local cx, cy = xf_pt(x, y + h)
  local dx, dy = xf_pt(x + w, y + h)
  local x0, x1 = min(ax, bx, cx, dx), max(ax, bx, cx, dx)
  local y0, y1 = min(ay, by, cy, dy), max(ay, by, cy, dy)
  if not (finite(x0) and finite(x1) and finite(y0) and finite(y1) and finite(em)) then return end -- a text placed nowhere
  A.n = A.n + 1
  local e = A.list[A.n] or {}
  A.list[A.n] = e
  e.x0, e.x1, e.y0, e.y1 = x0 / cvx, x1 / cvx, y0 / cvy, y1 / cvy
  e.px = em * xf_scale() / cvy * 1080.0
  e.r, e.g, e.b, e.a, e.o_r, e.og, e.ob, e.oa, e.ow = r, g, b, a, o_r, og, ob, oa, ow
  e.prompt, e.covered, e.transient, e.serial = prompt, false, M.transient, FILL_SERIAL
  e.cx, e.cy = (x0 + x1) * 0.5, (y0 + y1) * 0.5
  e.t = clip(s)
  e.at = where(level)
end

local function publish()
  -- texts the JSON could not hold (none at these sizes): counted, never silently lost
  local fit, bytes = A.n, 64
  for i = 1, A.n do
    bytes = bytes + 360
    if bytes > AUDIT_BYTES - 512 then
      fit = i - 1
      break
    end
  end
  local parts = { string.format('{"frame":%d,"dropped":%d,"texts":[', A.frame, A.dropped + (A.n - fit)) }
  for i = 1, fit do
    local e = A.list[i]
    parts[#parts + 1] = string.format(
      '%s{"box":[%.5f,%.5f,%.5f,%.5f],"px":%.2f,"c":[%.4f,%.4f,%.4f,%.4f],"o":[%.4f,%.4f,%.4f,%.4f],"ow":%.4f,"prompt":%s,"covered":%s,"transient":%s,"t":"%s","at":"%s"}',
      i > 1 and "," or "", e.x0, e.y0, e.x1, e.y1, e.px, e.r, e.g, e.b, e.a, e.o_r, e.og, e.ob, e.oa, e.ow, tostring(e.prompt), tostring(e.covered),
      tostring(e.transient), e.t, e.at)
  end
  parts[#parts + 1] = "]}"
  cw.debug_set(A.cell, table.concat(parts))
end

-- faces: text painted into a render target, judged against the fills under it

local function face_slot(t)
  for i = 1, A.nper do
    if A.per[i].target == t then return i end
  end
  if A.nper == FACE_TARGETS then return nil end
  A.nper = A.nper + 1
  A.per[A.nper] = { target = t, judged = 0, unknown = 0 }
  return A.nper
end

-- a fill of this pass: kind 0 rect, 1 circle, 2 polygon, 3 unknown (a textured draw: its bbox)
local function add_fill(kind, x0, y0, x1, y1, cx, cy, rad, pts, np, r, g, b, a)
  if not F.track then return end
  local f
  if F.nf == FILL_MAX then -- keep the latest
    f = table.remove(F.fills, 1)
    F.nf = F.nf - 1
  end
  F.nf = F.nf + 1
  f = f or F.fills[F.nf] or { p = {} }
  F.fills[F.nf] = f
  f.np = np
  for i = 1, np * 2 do f.p[i] = pts[i] end
  if A.has_xf then -- a transformed fill: its bbox, an unknown ground unless a plain translate/scale
    local ax, ay = xf_pt(x0, y0)
    local bx, by = xf_pt(x1, y1)
    if A.xf[2] ~= 0 or A.xf[3] ~= 0 then kind = 3 end
    x0, x1, y0, y1 = min(ax, bx), max(ax, bx), min(ay, by), max(ay, by)
    cx, cy = xf_pt(cx, cy)
    rad = rad * xf_scale()
    for i = 1, np do f.p[i * 2 - 1], f.p[i * 2] = xf_pt(f.p[i * 2 - 1], f.p[i * 2]) end
  end
  f.kind, f.x0, f.y0, f.x1, f.y1, f.cx, f.cy, f.r = kind, x0, y0, x1, y1, cx, cy, rad
  f.cr, f.cg, f.cb, f.ca = r, g, b, a
  f.serial = FILL_SERIAL
  FILL_SERIAL = FILL_SERIAL + 1
end

local function inside(f, x, y)
  if x < f.x0 or x > f.x1 or y < f.y0 or y > f.y1 then return false end
  if f.kind == 1 then return (x - f.cx) * (x - f.cx) + (y - f.cy) * (y - f.cy) <= f.r * f.r end
  if f.kind == 2 and f.np > 2 then
    local inn, p, np = false, f.p, f.np
    local j = np
    for i = 1, np do
      local xi, yi, xj, yj = p[i * 2 - 1], p[i * 2], p[j * 2 - 1], p[j * 2]
      if (yi > y) ~= (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi then inn = not inn end
      j = i
    end
    return inn
  end
  return true
end

-- What the HUD's see-through panels lie on: the table's usual colour where the panels sit, and the game's seat
-- colours (an array of { r, g, b, a }; nil: the kit's)
function M.hud_ground(r, g, b, seats, n)
  HUD.scene_set, HUD.sr, HUD.sg, HUD.sb = true, r, g, b
  HUD.pal, HUD.n = seats, seats and min(n, 8) or 0
end

-- the ground under a point: the fills there, composited over the clear colour; nil when a textured draw or nothing
-- opaque is under it
local function ground_at(x, y)
  local ar, ag, ab, cover = 0, 0, 0, 0 -- cover: how much of the result is decided
  local k = F.nf
  while k >= 1 and cover < 0.995 do
    local f = F.fills[k]
    if inside(f, x, y) then
      if f.kind == 3 then return nil end
      local a = f.ca * (1 - cover)
      ar, ag, ab, cover = ar + f.cr * a, ag + f.cg * a, ab + f.cb * a, cover + a
    end
    k = k - 1
  end
  if cover < 0.995 then
    local ur, ug, ub
    if F.cleared then ur, ug, ub = F.cr, F.cg, F.cb
    elseif HUD.window and HUD.scene_set then ur, ug, ub = HUD.sr, HUD.sg, HUD.sb -- a HUD panel over the table
    elseif HUD.window and cover >= 0.6 then ur, ug, ub = 0.48, 0.42, 0.35 -- undeclared: a lit table, on the light side
    else return nil end
    local a = 1 - cover
    ar, ag, ab = ar + ur * a, ag + ug * a, ab + ub * a
  end
  return ar, ag, ab
end

-- In a 2D pass: the colour made readable on what this pass has painted under the point so far. Unchanged where
-- nothing opaque is painted under it or over painted art.
function M.ink_here(r, g, b, a, x, y)
  if not F.track then return r, g, b, a end
  local px, py = xf_pt(x, y)
  local gr, gg, gb = ground_at(px, py)
  if not gr then return r, g, b, a end
  return C.ink_on(r, g, b, a, gr, gg, gb, HUD.n > 0 and HUD.pal or nil, HUD.n)
end

local function face_text(x, y, w, h, r, g, b, a, o_r, og, ob, oa, ow, s, level)
  if not F.open or not s or s == "" or w <= 0 or h <= 0 or a < 0.6 then return end
  local slot = face_slot(F.target)
  if not slot then return end
  local px, py = xf_pt(x + w * 0.5, y + h * 0.5)
  local gr, gg, gb = ground_at(px, py)
  if not gr then
    A.per[slot].unknown = A.per[slot].unknown + 1
    return
  end
  A.per[slot].judged = A.per[slot].judged + 1
  if oa >= 0.6 and ow >= C.OUTLINE_MIN then gr, gg, gb = C.over(o_r, og, ob, oa, gr, gg, gb) end
  local ratio, need = C.contrast(r, g, b, a, gr, gg, gb), C.TEXT_CONTRAST -- a face is small on the table: the body floor always
  if ratio >= need or A.nfail == FACE_FAILS then return end
  A.nfail = A.nfail + 1
  A.fails[A.nfail] = { target = F.target, ratio = ratio, need = need, fr = r, fg = g, fb = b, fa = a, br = gr, bg = gg, bb = gb, t = clip(s), at = where(level) }
end

local function face_begin(d)
  reg()
  F.open, F.target, F.nf, F.cleared = true, d.target, 0, d.clear and true or false
  local c = d.clear_color
  F.cr, F.cg, F.cb, F.ca = c and c[1] or 0, c and c[2] or 0, c and c[3] or 0, c and c[4] or 0
  -- a repaint: the target's old findings go
  local w = 0
  for i = 1, A.nfail do
    if A.fails[i].target ~= F.target then
      w = w + 1
      A.fails[w] = A.fails[i]
    end
  end
  for i = w + 1, A.nfail do A.fails[i] = nil end
  A.nfail = w
  local slot = face_slot(F.target)
  if slot then A.per[slot].judged, A.per[slot].unknown = 0, 0 end
end

-- the rules card while it opens or closes: each fill or stroke takes the card's alpha for what it is (the dim, the
-- panel, the contents), and the dim is drawn without the card's moving transform

function M.rect(x, y, w, h, r, g, b, a)
  local dim = false
  if rules.drawing then
    local k
    k, dim = rules.shape(x, y, w, h)
    a = a * k
    if dim then rules.untransformed(true) end
  end
  if F.track then add_fill(0, x, y, x + w, y + h, 0, 0, 0, nil, 0, r, g, b, a) end
  cw.r2d_rect(x, y, w, h, r, g, b, a)
  if dim then rules.untransformed(false) end
end
function M.round_rect(x, y, w, h, radius, segments, r, g, b, a)
  local dim = false
  if rules.drawing then
    local k
    k, dim = rules.shape(x, y, w, h)
    a = a * k
    if dim then rules.untransformed(true) end
  end
  if F.track then add_fill(0, x, y, x + w, y + h, 0, 0, 0, nil, 0, r, g, b, a) end
  cw.r2d_round_rect(x, y, w, h, radius, segments, r, g, b, a)
  if dim then rules.untransformed(false) end
end
function M.circle(cx, cy, radius, segments, r, g, b, a)
  local dim = false
  if rules.drawing then
    local k
    k, dim = rules.shape(cx - radius, cy - radius, 2 * radius, 2 * radius)
    a = a * k
    if dim then rules.untransformed(true) end
  end
  if F.track then add_fill(1, cx - radius, cy - radius, cx + radius, cy + radius, cx, cy, radius, nil, 0, r, g, b, a) end
  cw.r2d_circle(cx, cy, radius, segments, r, g, b, a)
  if dim then rules.untransformed(false) end
end
-- pts: { x1, y1, x2, y2, ... }
local function pts_bounds(pts)
  local n = #pts // 2
  if n <= 0 then return 0, 0, 0, 0 end
  local x0, y0 = pts[1], pts[2]
  local x1, y1 = x0, y0
  for i = 2, n do
    local x, y = pts[i * 2 - 1], pts[i * 2]
    if x < x0 then x0 = x end
    if x > x1 then x1 = x end
    if y < y0 then y0 = y end
    if y > y1 then y1 = y end
  end
  return x0, y0, x1, y1
end
function M.polygon(pts, r, g, b, a)
  local dim = false
  local x0, y0, x1, y1 = pts_bounds(pts)
  if rules.drawing then
    local k
    k, dim = rules.shape(x0, y0, x1 - x0, y1 - y0)
    a = a * k
    if dim then rules.untransformed(true) end
  end
  local n = #pts // 2
  if F.track and n > 2 then add_fill(n <= POLY_MAX and 2 or 0, x0, y0, x1, y1, 0, 0, 0, pts, n <= POLY_MAX and n or 0, r, g, b, a) end
  cw.r2d_polygon(pts, r, g, b, a)
  if dim then rules.untransformed(false) end
end
-- strokes: drawn as the engine would (the rules card fades and moves them with the card)
function M.rect_lines(x, y, w, h, width, r, g, b, a)
  local dim = false
  if rules.drawing then
    local k
    k, dim = rules.shape(x, y, w, h)
    a = a * k
    if dim then rules.untransformed(true) end
  end
  cw.r2d_rect_lines(x, y, w, h, width, r, g, b, a)
  if dim then rules.untransformed(false) end
end
function M.round_rect_lines(x, y, w, h, radius, width, segments, r, g, b, a)
  local dim = false
  if rules.drawing then
    local k
    k, dim = rules.shape(x, y, w, h)
    a = a * k
    if dim then rules.untransformed(true) end
  end
  cw.r2d_round_rect_lines(x, y, w, h, radius, width, segments, r, g, b, a)
  if dim then rules.untransformed(false) end
end

-- d: nil (the window), or a table of cw_r2d_pass_desc's fields (target, clear, clear_color = { r, g, b, a })
function M.begin(d)
  reg()
  A.window = not d or not d.target or d.target == 0
  A.has_xf = false
  F.open = false
  HUD.window = A.window
  FILL_SERIAL = 0
  F.track, F.nf, F.cleared = true, 0, d ~= nil and d.clear and true or false
  local c = d and d.clear_color
  F.cr, F.cg, F.cb, F.ca = c and c[1] or 0, c and c[2] or 0, c and c[3] or 0, c and c[4] or 0
  if not A.window then face_begin(d) end
  if A.window and on() and cw.frame_index() ~= A.frame then A.frame, A.n, A.dropped = cw.frame_index(), 0, 0 end
  cw.r2d_begin(d)
  rules.pass(A.window)
end

-- texts of this pass with a fill (alpha 0.5 and up) submitted after them over their middle: covered
local function mark_covered()
  for i = 1, A.n do
    local e = A.list[i]
    if not e.covered and e.serial >= 0 then
      for k = 1, F.nf do
        local f = F.fills[k]
        if f.serial >= e.serial and f.ca >= 0.5 and inside(f, e.cx, e.cy) then
          e.covered = true
          break
        end
      end
      e.serial = -1 -- judged against this pass's fills only
    end
  end
end

function M.finish()
  if A.window and A.on then mark_covered() end
  cw.r2d_end()
  if A.window and A.on then publish() end
  if F.open then
    face_publish()
    F.open = false
  end
  F.track = false
  A.window = false
end

-- m: { a, b, c, d, tx, ty } or nil
function M.set_transform(m)
  A.has_xf = m ~= nil
  if m then
    local x = A.xf
    x[1], x[2], x[3], x[4], x[5], x[6] = m[1], m[2], m[3], m[4], m[5], m[6]
  end
  cw.r2d_set_transform(m)
end
-- the game's transform as last set (false: none), and a transform set without changing that note
function M.transform() return A.has_xf, A.xf end
function M.raw_transform(m) cw.r2d_set_transform(m) end

-- a style copied into a scratch table whose colours are its own
local function new_style() return { size = 0, color = { 0, 0, 0, 0 }, outline_color = { 0, 0, 0, 0 }, shadow_color = { 0, 0, 0, 0 } } end
local faded, fixed = new_style(), new_style()
local function col4(dst, src)
  if src then dst[1], dst[2], dst[3], dst[4] = src[1] or 0, src[2] or 0, src[3] or 0, src[4] or 0
  else dst[1], dst[2], dst[3], dst[4] = 0, 0, 0, 0 end
end
local function copy_style(d, s)
  d.size, d.wrap_width, d.align, d.line_spacing, d.letter_spacing, d.direction = s.size, s.wrap_width, s.align, s.line_spacing, s.letter_spacing, s.direction
  d.outline_width, d.shadow_offset, d.shadow_spread, d.shadow_softness = s.outline_width, s.shadow_offset, s.shadow_spread, s.shadow_softness
  d.fixed_size, d.own_backdrop = s.fixed_size, s.own_backdrop
  col4(d.color, s.color)
  col4(d.outline_color, s.outline_color)
  col4(d.shadow_color, s.shadow_color)
  return d
end
local function is_zero(c) return c[1] == 0 and c[2] == 0 and c[3] == 0 and c[4] == 0 end

-- cw.r2d_text through the kit: font, text, x, y, style. Returns the engine's metrics (width, height, lines, ascent,
-- descent, line_height).
function M.text(font, s, x, y, st)
  -- the rule, kept for every text: its colour made readable on its own outline, or on what this pass painted under
  -- it; a colour that reads is unchanged
  if rules.drawing and st then -- a moving rules card's words: they join once it is mostly open
    local k = rules.text_alpha()
    local fd = copy_style(faded, st)
    if is_zero(fd.color) then fd.color[1], fd.color[2], fd.color[3], fd.color[4] = 1, 1, 1, 1 end
    if (fd.outline_width or 0) > 0 and is_zero(fd.outline_color) then fd.outline_color[4] = 1 end
    fd.color[4], fd.outline_color[4], fd.shadow_color[4] = fd.color[4] * k, fd.outline_color[4] * k, fd.shadow_color[4] * k
    if fd.color[4] <= 0 or (not fd.fixed_size and not rules.text_fits(fd.size or 0)) then return cw.font_measure(font, s, st) end -- nothing to draw yet
    st = fd
  end
  if st and s and s ~= "" and st.color and (st.color[4] or 0) > 0 and not M.transient then -- (a kit popup inks itself)
    local fx = copy_style(fixed, st)
    local c = fx.color
    local alpha = c[4] -- a fade keeps its alpha: only the colour changes
    local o = fx.outline_color
    local o_r, og, ob, oa = o[1], o[2], o[3], o[4]
    local ow, size = fx.outline_width or 0, fx.size or 0
    if ow > 0 and is_zero(o) then o_r, og, ob, oa = 0, 0, 0, 1 end -- the default: black
    local pal, pn = HUD.n > 0 and HUD.pal or nil, HUD.n
    if ow >= size * C.OUTLINE_MIN and oa >= 0.6 then
      c[1], c[2], c[3], c[4] = C.ink_on(c[1], c[2], c[3], c[4], o_r, og, ob, pal, pn)
    elseif F.track then
      local mw, mh = cw.font_measure(font, s, st)
      local w = (fx.wrap_width or 0) > 0 and (fx.align or 0) ~= cw.ALIGN_LEFT and fx.wrap_width or mw
      local mx, my = xf_pt(x + w * 0.5, y + mh * 0.5)
      local gr, gg, gb = ground_at(mx, my)
      if gr then
        c[1], c[2], c[3], c[4] = C.ink_on(c[1], c[2], c[3], c[4], gr, gg, gb, pal, pn)
        -- a mid-tone ground (a red chip) that neither dark nor light letters clear: give them an outline
        if C.contrast(c[1], c[2], c[3], c[4], gr, gg, gb) < C.TEXT_CONTRAST + 0.3 then C.text_outline(fx) end
      elseif not F.open then
        -- straight on the 3D table, or on painted art: an outline of its own to read against
        C.text_outline(fx)
      end
    end
    c[4] = alpha
    st = fx
  end
  local mw, mh, lines, ascent, descent, line_height = cw.r2d_text(font, s, x, y, st)
  if (A.window and A.on) or F.open then
    local r, g, b, a, o_r, og, ob, oa, ow, size, wrap, align = 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0
    if st then
      local c = st.color
      if c and not (c[1] == 0 and c[2] == 0 and c[3] == 0 and c[4] == 0) then r, g, b, a = c[1] or 0, c[2] or 0, c[3] or 0, c[4] or 0 end
      size, wrap, align = st.size or 0, st.wrap_width or 0, st.align or 0
      if (st.outline_width or 0) > 0 then
        local o = st.outline_color
        if o and not is_zero(o) then o_r, og, ob, oa = o[1], o[2], o[3], o[4] else o_r, og, ob, oa = 0, 0, 0, 1 end
        ow = size > 0 and st.outline_width / size or 0
      end
    end
    local w = mw
    if wrap > 0 and align ~= cw.ALIGN_LEFT then w = max(w, wrap) end
    if A.window and A.on then
      local em = size > 0 and cw.text_drawn_size(font, size) or line_height
      note(x, y, w, mh, em, r, g, b, a, o_r, og, ob, oa, ow, false, s, 4)
    end
    if F.open then face_text(x, y, w, mh, r, g, b, a, o_r, og, ob, oa, ow, s, 4) end
  end
  return mw, mh, lines, ascent, descent, line_height
end

-- cw.prompt_text through the kit: returns the engine's box (x, y)
function M.prompt_text(font, text, player, px, py, size, r, g, b, a, align)
  rules.prompt(font, text, player, px, py, size, a, align) -- a rules glyph outside the card: where the card grows from
  if rules.drawing then
    if r == 0 and g == 0 and b == 0 and a == 0 then r, g, b, a = 1, 1, 1, 1 end -- (zero is white)
    a = a * rules.text_alpha()
    if a <= 0 or not rules.text_fits(size) then return cw.prompt_text_size(font, text, player, size) end
  end
  -- prompt words have the engine's dark outline: readable on it
  if a > 0 then
    local alpha = a
    r, g, b = C.ink_on(r, g, b, a, 0.03, 0.03, 0.03, HUD.n > 0 and HUD.pal or nil, HUD.n)
    a = alpha
  end
  local bx, by = cw.prompt_text(font, text, player, px, py, size, r, g, b, a, align)
  if A.window and A.on then
    local x = align == cw.ALIGN_CENTER and px - bx * 0.5 or align == cw.ALIGN_RIGHT and px - bx or px
    -- the engine gives prompt words a dark outline of its own
    note(x, py, bx, by, cw.text_drawn_size(font, size), r, g, b, a, 0.03, 0.03, 0.03, 0.85, 0.1, true, text, 4)
  end
  return bx, by
end

rules.bind_audit(M.transform, M.raw_transform, M.prompt_text)

return M
