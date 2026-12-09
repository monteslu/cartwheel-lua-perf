-- boardkit in Lua: readable text colours, the contrast rule every game's HUD keeps (the C kit's bk_contrast.h).
--
-- The rule: text drawn in any colour (a seat's colour above all) reaches at least 4.5:1 contrast (WCAG 2 relative
-- luminance) against the panel, band or table it sits on; 3:1 for large text. Text with an outline of its own
-- (outline_width at least OUTLINE_MIN of its size, mostly opaque) is read against the outline.
--
-- Seat colours stay recognisable: readable keeps the colour's hue and moves it toward white on a dark ground (toward
-- black on a light one) only as far as the rule needs.
--
-- Colours are four numbers (r, g, b, a) in and out, never tables: nothing here makes garbage.
local M = {}
M.TEXT_CONTRAST, M.TEXT_CONTRAST_LARGE, M.TEXT_LARGE_PX = 4.5, 3.0, 42.0
M.OUTLINE_MIN, M.READABLE_AIM, M.INKS_APART, M.OUTLINE_TABLE = 0.08, 5.0, 12.0, 0.12
local abs, sqrt = math.abs, math.sqrt

local function clamp01(v) return v < 0 and 0 or v > 1 and 1 or v end
local function lin(v)
  v = clamp01(v)
  return v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4
end
local function enc(v)
  v = clamp01(v)
  return v <= 0.0031308 and v * 12.92 or 1.055 * v ^ (1 / 2.4) - 0.055
end

-- WCAG relative luminance of an sRGB colour, 0..1
local function luminance(r, g, b) return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b) end
M.luminance = luminance

-- `top` (its alpha blended) over the opaque `under`
local function over(r, g, b, a, ur, ug, ub)
  a = clamp01(a)
  return r * a + ur * (1 - a), g * a + ug * (1 - a), b * a + ub * (1 - a), 1
end
M.over = over

local function ratio_l(la, lb) return la > lb and (la + 0.05) / (lb + 0.05) or (lb + 0.05) / (la + 0.05) end

-- contrast ratio 1..21 of text (its alpha blended over the ground) on the opaque ground
local function contrast(r, g, b, a, br, bg, bb)
  local x, y, z = over(r, g, b, a, br, bg, bb)
  return ratio_l(luminance(x, y, z), luminance(br, bg, bb))
end
M.contrast = contrast

-- the colour with the same hue, moved toward white (ground dark) or black (ground light) just far enough to reach
-- `ratio` on the ground (or as far as it goes). Unchanged when it already reaches it.
local function readable_ratio(r, g, b, a, br, bg, bb, ratio)
  if contrast(r, g, b, a, br, bg, bb) >= ratio then return r, g, b, a end
  -- the way with more room: white on a dark ground, black on a light one
  local lb = luminance(br, bg, bb)
  local to = ratio_l(1, lb) >= ratio_l(0, lb) and 1.0 or 0.0
  if contrast(to, to, to, a, br, bg, bb) < ratio then
    -- dimmed text that even white or black cannot carry at its alpha: as dim as the rule allows, no dimmer
    if a >= 1 then return to, to, to, a end
    if contrast(to, to, to, 1, br, bg, bb) < ratio then return to, to, to, 1 end
    local lo, hi = a, 1
    for _ = 1, 20 do
      local e = (lo + hi) * 0.5
      if contrast(to, to, to, e, br, bg, bb) >= ratio then hi = e else lo = e end
    end
    return to, to, to, hi
  end
  local lo, hi = 0, 1
  for _ = 1, 24 do
    local m = (lo + hi) * 0.5
    if contrast(r + (to - r) * m, g + (to - g) * m, b + (to - b) * m, a, br, bg, bb) >= ratio then hi = m else lo = m end
  end
  return r + (to - r) * hi, g + (to - g) * hi, b + (to - b) * hi, a
end
M.readable_ratio = readable_ratio

local function readable(r, g, b, a, br, bg, bb) return readable_ratio(r, g, b, a, br, bg, bb, 5.0) end
M.readable = readable

-- colour vision: Machado, Oliveira and Fernandes (2009), severity 1, on linear RGB
local CVD = {
  { 0.152286, 1.052583, -0.204868, 0.114503, 0.786281, 0.099216, -0.003882, -0.048116, 1.051998 },
  { 0.367322, 0.860646, -0.227968, 0.280085, 0.672501, 0.047413, -0.011820, 0.042940, 0.968881 },
  { 1.255528, -0.076749, -0.178779, -0.078411, 0.930809, 0.147602, 0.004733, 0.691367, 0.303900 },
}
-- the colour as seen with protanopia (kind 0), deuteranopia (1) or tritanopia (2); kind -1 returns it as it is
local function cvd(r, g, b, kind)
  if kind < 0 or kind > 2 then return r, g, b end
  local m = CVD[kind + 1]
  local lr, lg, lb = lin(r), lin(g), lin(b)
  return enc(m[1] * lr + m[2] * lg + m[3] * lb), enc(m[4] * lr + m[5] * lg + m[6] * lb), enc(m[7] * lr + m[8] * lg + m[9] * lb)
end
M.cvd = cvd

local function F(t) return t > 0.008856 and t ^ (1 / 3) or 7.787 * t + 16.0 / 116.0 end
local function lab(r, g, b)
  local lr, lg, lb = lin(r), lin(g), lin(b)
  local x, y, z = (0.4124 * lr + 0.3576 * lg + 0.1805 * lb) / 0.95047, 0.2126 * lr + 0.7152 * lg + 0.0722 * lb,
                  (0.0193 * lr + 0.1192 * lg + 0.9505 * lb) / 1.08883
  local fx, fy, fz = F(x), F(y), F(z)
  return 116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)
end
-- CIE76 distance (Lab) between two opaque colours
local function delta_e(r1, g1, b1, r2, g2, b2)
  local l1, a1, bb1 = lab(r1, g1, b1)
  local l2, a2, bb2 = lab(r2, g2, b2)
  return sqrt((l1 - l2) * (l1 - l2) + (a1 - a2) * (a1 - a2) + (bb1 - bb2) * (bb1 - bb2))
end
M.delta_e = delta_e

-- the smallest distance between any two of the n colours in c (c[i] = { r, g, b, a }) under normal vision and each
-- deficiency: the distance, and the pair it was between
local function cvd_min_distance(c, n)
  local best, pa, pb = 1e9, 1, 1
  for k = -1, 2 do
    for i = 1, n do
      for j = i + 1, n do
        local r1, g1, b1 = cvd(c[i][1], c[i][2], c[i][3], k)
        local r2, g2, b2 = cvd(c[j][1], c[j][2], c[j][3], k)
        local d = delta_e(r1, g1, b1, r2, g2, b2)
        if d < best then best, pa, pb = d, i, j end
      end
    end
  end
  return best, pa, pb
end
M.cvd_min_distance = cvd_min_distance

-- A set of colours told apart by players (the seats), each made readable on the ground and kept apart from the
-- others with normal vision and the common colour vision deficiencies: out[i] = { r, g, b, a } for each of
-- pal[1..n]
local function readable_set(pal, n, br, bg, bb, out)
  if n > 8 then n = 8 end
  local lb = luminance(br, bg, bb)
  local to = ratio_l(1, lb) >= ratio_l(0, lb) and 1.0 or 0.0
  for i = 1, n do
    local o = out[i] or {}
    out[i] = o
    o[1], o[2], o[3], o[4] = readable(pal[i][1], pal[i][2], pal[i][3], pal[i][4], br, bg, bb)
  end
  for _ = 1, 400 do
    if n <= 1 then break end
    local d, a, b = cvd_min_distance(out, n)
    if d >= M.INKS_APART then break end
    -- move the one already nearer the end (lighter on a dark ground) further, away from the other
    local la, lbb = luminance(out[a][1], out[a][2], out[a][3]), luminance(out[b][1], out[b][2], out[b][3])
    local m = out[(to > 0.5) == (la >= lbb) and a or b]
    local nr, ng, nb = m[1] + (to - m[1]) * 0.04, m[2] + (to - m[2]) * 0.04, m[3] + (to - m[3]) * 0.04
    if abs(nr - m[1]) + abs(ng - m[2]) + abs(nb - m[3]) < 1e-4 then break end -- at white or black
    m[1], m[2], m[3] = nr, ng, nb
  end
end
M.readable_set = readable_set

-- the result for the last few palettes and grounds is kept, so a HUD may ask per text
local MEMO, memo_next = {}, 1
local function palette_ink(pal, n, i, br, bg, bb)
  if n < 1 or n > 8 or i < 1 or i > n then return readable(pal[i][1], pal[i][2], pal[i][3], pal[i][4], br, bg, bb) end
  for k = 1, 8 do
    local m = MEMO[k]
    if m and m.n == n and m.br == br and m.bg == bg and m.bb == bb then
      local hit = true
      for j = 1, n do
        local a, b = m.inp[j], pal[j]
        if a[1] ~= b[1] or a[2] ~= b[2] or a[3] ~= b[3] or a[4] ~= b[4] then
          hit = false
          break
        end
      end
      if hit then
        local o = m.out[i]
        return o[1], o[2], o[3], o[4]
      end
    end
  end
  local m = { n = n, br = br, bg = bg, bb = bb, inp = {}, out = {} }
  MEMO[memo_next] = m
  memo_next = memo_next % 8 + 1
  for j = 1, n do m.inp[j] = { pal[j][1], pal[j][2], pal[j][3], pal[j][4] } end
  readable_set(m.inp, n, br, bg, bb, m.out)
  local o = m.out[i]
  return o[1], o[2], o[3], o[4]
end
M.palette_ink = palette_ink

-- the kit's four seat colours, at full strength (clear red, blue, green, yellow)
local SEAT = { { 0xe3 / 255, 0x3b / 255, 0x2e / 255, 1 }, { 0x2b / 255, 0x6f / 255, 0xe8 / 255, 1 }, { 0x2f / 255, 0xb3 / 255, 0x50 / 255, 1 },
               { 0xf5 / 255, 0xc2 / 255, 0x1b / 255, 1 } }
M.SEAT = SEAT
function M.seat_color(seat)
  local c = SEAT[seat % 4 + 1]
  return c[1], c[2], c[3], c[4]
end
function M.seat_ink(seat, br, bg, bb) return palette_ink(SEAT, 4, seat % 4 + 1, br, bg, bb) end

-- Any text colour readable on a ground: a colour of the palette (the seats' colours, n of them; nil: the kit's four)
-- becomes that seat's ink (kept apart from the other seats), any other colour readable. Alpha kept.
local opaque = {}
function M.ink_on(r, g, b, a, br, bg, bb, palette, n)
  if not palette then palette, n = SEAT, 4 end
  for i = 1, n do
    local p = palette[i]
    if i <= 8 and abs(p[1] - r) < 1e-3 and abs(p[2] - g) < 1e-3 and abs(p[3] - b) < 1e-3 then
      local m = n < 8 and n or 8
      for j = 1, m do
        local o = opaque[j] or {}
        opaque[j] = o
        o[1], o[2], o[3], o[4] = palette[j][1], palette[j][2], palette[j][3], 1
      end
      local kr, kg, kb, ka = palette_ink(opaque, m, i, br, bg, bb)
      if a < 1 then return readable(kr, kg, kb, a, br, bg, bb) end -- a dimmed seat line still reads
      return kr, kg, kb, ka
    end
  end
  return readable(r, g, b, a, br, bg, bb)
end

-- Text over the 3D table (no panel of its own): gives the style an outline of OUTLINE_TABLE of its size, dark round
-- light text and light round dark text, and the colour readable on that outline, so it reads over any board or wood.
-- A style that already has an outline keeps it, its colour made readable on it. st.color and st.outline_color are
-- tables { r, g, b, a } the style keeps (made here when it has none).
function M.text_outline(st)
  local c = st.color
  if not c then
    c = { 0, 0, 0, 0 }
    st.color = c
  end
  local r, g, b, a = c[1] or 0, c[2] or 0, c[3] or 0, c[4] or 0
  if r == 0 and g == 0 and b == 0 and a == 0 then r, g, b, a = 1, 1, 1, 1 end
  local o = st.outline_color
  if not o then
    o = { 0, 0, 0, 0 }
    st.outline_color = o
  end
  if (st.outline_width or 0) <= 0 or (o[4] or 0) <= 0 then
    local light = luminance(r, g, b) >= 0.18
    st.outline_width = st.size * M.OUTLINE_TABLE
    if light then o[1], o[2], o[3], o[4] = 0.04, 0.035, 0.03, 0.9 else o[1], o[2], o[3], o[4] = 0.97, 0.95, 0.9, 0.9 end
  end
  c[1], c[2], c[3], c[4] = readable(r, g, b, a, o[1], o[2], o[3])
end

return M
