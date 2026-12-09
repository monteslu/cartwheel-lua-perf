-- Tramontane: the ships, the chart and the markers, built at start-up from our own designs (the C game's art.h and
-- art.c).
--
-- A ship is a game piece with weight: a round enamelled plinth in its fleet's colour with a brass rim, and on it a
-- small carved hull (lofted cross-sections, varnished wood with a fleet-colour stripe), masts and billowing sails
-- in the fleet's colour. The lead boat (the one whose loss or arrival decides the game) is built to read by its
-- outline alone: a bigger plinth and hull, a raised stern castle and forecastle, three masts with the mainmast half
-- again as tall as a boat's and two sails stacked on it, and a long gold flag at the masthead. Faces are wound
-- outward by checking each triangle against a point inside its part, so the lighting is right whatever order the
-- corners come in.
--
-- The numbers are the C game's. Where C holds a 32-bit float that decides which side of an edge a vertex falls on
-- (the chart's squares and ink lines, a plank's seam), this file rounds to 32 bits too (math.fround), so both games
-- colour the same vertices the same way; the smooth shading in between is computed in Lua's doubles.
local cw = cw
local mesh = require "boardkit.bk_mesh"
local f = math.fround
local floor, ceil, sqrt, sin, cos, abs, min, atan = math.floor, math.ceil, math.sqrt, math.sin, math.cos, math.abs, math.min, math.atan

local M = {}

local function clampf(v, a, b) return v < a and a or v > b and b or v end
local function smooth(e0, e1, x)
  local t = clampf((x - e0) / (e1 - e0), 0, 1)
  return t * t * (3 - 2 * t)
end
local function hash2(x, y, seed)
  local h = (x * 374761393 + y * 668265263 + seed * 2246822519) & 0xffffffff
  h = ((h ~ (h >> 13)) * 1274126177) & 0xffffffff
  return ((h ~ (h >> 16)) & 0xffff) / 65535.0
end
local function vnoise(x, y, seed)
  local xi, yi = floor(x), floor(y)
  local fx, fy = x - xi, y - yi
  fx, fy = fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy)
  local a, b, c, d = hash2(xi, yi, seed), hash2(xi + 1, yi, seed), hash2(xi, yi + 1, seed), hash2(xi + 1, yi + 1, seed)
  return a + (b - a) * fx + (c - a) * fy + (a - b - c + d) * fx * fy
end
local function fbm(x, y, seed, oct)
  local v, amp, tot = 0, 0.5, 0
  for i = 0, oct - 1 do
    v = v + amp * vnoise(x, y, seed + i * 17)
    tot = tot + amp
    x, y, amp = x * 2.03, y * 2.03, amp * 0.5
  end
  return v / tot
end

-- the fleets' enamel (rgb 0..1): 0 Crimson, 1 Cobalt
local FLEET = { { 0.66, 0.13, 0.11 }, { 0.13, 0.30, 0.70 } }
function M.fleet_color(side)
  local c = FLEET[side ~= 0 and 2 or 1]
  return c[1], c[2], c[3]
end

-- the mesh builder: positions and colours three numbers a vertex, indices three a triangle

local function new_buf() return { p = {}, c = {}, ix = {}, nv = 0, ni = 0 } end

local function add_v(b, x, y, z, col)
  local nv = b.nv
  if nv >= 1 << 22 then error("tramontane art: too many vertices") end
  local p, c = b.p, b.c
  p[nv * 3 + 1], p[nv * 3 + 2], p[nv * 3 + 3] = x, y, z
  c[nv * 3 + 1], c[nv * 3 + 2], c[nv * 3 + 3] = col[1], col[2], col[3]
  b.nv = nv + 1
  return nv
end
local function add_t(b, i, j, k)
  local ni, ix = b.ni, b.ix
  ix[ni + 1], ix[ni + 2], ix[ni + 3] = i, j, k
  b.ni = ni + 3
end
-- a triangle of its own vertices, wound to face away from `inside`
local function tri_out(b, p0, p1, p2, col, inside)
  local ux, uy, uz = p1[1] - p0[1], p1[2] - p0[2], p1[3] - p0[3]
  local vx, vy, vz = p2[1] - p0[1], p2[2] - p0[2], p2[3] - p0[3]
  local nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
  local cx, cy, cz = (p0[1] + p1[1] + p2[1]) / 3 - inside[1], (p0[2] + p1[2] + p2[2]) / 3 - inside[2], (p0[3] + p1[3] + p2[3]) / 3 - inside[3]
  local a, bb, cc = add_v(b, p0[1], p0[2], p0[3], col), add_v(b, p1[1], p1[2], p1[3], col), add_v(b, p2[1], p2[2], p2[3], col)
  if nx * cx + ny * cy + nz * cz >= 0 then add_t(b, a, bb, cc) else add_t(b, a, cc, bb) end
end
local function quad_out(b, p0, p1, p2, p3, col, inside)
  tri_out(b, p0, p1, p2, col, inside)
  tri_out(b, p0, p2, p3, col, inside)
end
-- a thin surface seen from both sides (a sail): each side its own vertices
local function quad_both(b, p0, p1, p2, p3, col)
  local i0, j0 = add_v(b, p0[1], p0[2], p0[3], col), add_v(b, p0[1], p0[2], p0[3], col)
  local i1, j1 = add_v(b, p1[1], p1[2], p1[3], col), add_v(b, p1[1], p1[2], p1[3], col)
  local i2, j2 = add_v(b, p2[1], p2[2], p2[3], col), add_v(b, p2[1], p2[2], p2[3], col)
  local i3, j3 = add_v(b, p3[1], p3[2], p3[3], col), add_v(b, p3[1], p3[2], p3[3], col)
  add_t(b, i0, i1, i2)
  add_t(b, i0, i2, i3)
  add_t(b, j0, j2, j1)
  add_t(b, j0, j3, j2)
end
-- a box (a mast, a yard) from its centre and half sizes
local BOX_F = { { 0, 1, 3, 2 }, { 4, 6, 7, 5 }, { 0, 4, 5, 1 }, { 2, 3, 7, 6 }, { 0, 2, 6, 4 }, { 1, 5, 7, 3 } }
local function box(b, cx, cy, cz, hx, hy, hz, col)
  local inn = { cx, cy, cz }
  local c = {}
  for k = 0, 7 do
    c[k] = { cx + (k & 1 ~= 0 and hx or -hx), cy + (k & 2 ~= 0 and hy or -hy), cz + (k & 4 ~= 0 and hz or -hz) }
  end
  for fi = 1, 6 do
    local F = BOX_F[fi]
    quad_out(b, c[F[1]], c[F[2]], c[F[3]], c[F[4]], col, inn)
  end
end

local function finish(b)
  local g = cw.t3_geometry_new()
  cw.t3_geometry_set_attribute(g, cw.T3_ATTR_POSITION, mesh.attribute_f32(b.p, b.nv, 3))
  cw.t3_geometry_set_attribute(g, cw.T3_ATTR_COLOR, mesh.attribute_f32(b.c, b.nv, 3))
  cw.t3_geometry_set_index(g, mesh.index_u32(b.ix, b.ni))
  cw.t3_geometry_compute_vertex_normals(g)
  cw.t3_geometry_compute_bounding_sphere(g)
  return g
end

-- the ships

local TAU = 6.2831853

-- a round plinth: enamel side, a brass rim and a top of enamel a little darker toward its middle
local function plinth(b, side, r, h)
  local SEG = 40
  local fc = FLEET[side + 1]
  local brass, dark = { 0.78, 0.60, 0.28 }, { fc[1] * 0.55, fc[2] * 0.55, fc[3] * 0.55 }
  local inside, rim, bev = { 0, h * 0.5, 0 }, 0.035, 0.018
  for i = 0, SEG - 1 do
    local a0, a1 = TAU * i / SEG, TAU * (i + 1) / SEG
    local c0, s0, c1, s1 = cos(a0), sin(a0), cos(a1), sin(a1)
    -- the wall (enamel, a brass band at its top), then a bevel up to the top
    local w0, w1 = { r * c0, 0, r * s0 }, { r * c1, 0, r * s1 }
    local m0, m1 = { r * c0, h - rim, r * s0 }, { r * c1, h - rim, r * s1 }
    local u0, u1 = { r * c0, h - bev, r * s0 }, { r * c1, h - bev, r * s1 }
    local t0, t1 = { (r - bev) * c0, h, (r - bev) * s0 }, { (r - bev) * c1, h, (r - bev) * s1 }
    quad_out(b, w0, w1, m1, m0, dark, inside)
    quad_out(b, m0, m1, u1, u0, brass, inside)
    quad_out(b, u0, u1, t1, t0, brass, inside)
    -- the top: an outer brass ring, then enamel to the middle
    local r2 = r - bev - 0.03
    local q0, q1, mid = { r2 * c0, h, r2 * s0 }, { r2 * c1, h, r2 * s1 }, { 0, h, 0 }
    local down = { 0, h - 1, 0 }
    quad_out(b, t0, t1, q1, q0, brass, down)
    tri_out(b, q0, q1, mid, fc, down)
    local bot, up = { 0, 0, 0 }, { 0, 1, 0 }
    tri_out(b, w0, w1, bot, dark, up)
  end
end

-- the hull's half width along its length, t 0 bow .. 1 stern
local function hull_w(t)
  local bow = smooth(0.0, 0.45, t)
  return 0.18 + 0.82 * sqrt(bow) - 0.12 * smooth(0.8, 1.0, t)
end

-- a sail between two yards, bellied toward -z (the wind behind it), u across, v down
local function sail(b, z, y_top, y_bot, half_top, half_bot, belly, col)
  local NU, NV = 12, 10 -- fine enough that the belly reads as cloth, not as flat facets, at a cover's size
  local p = {}
  for j = 0, NV do
    p[j] = {}
    for i = 0, NU do
      local u, v = i / NU * 2 - 1, j / NV
      local half = half_top + (half_bot - half_top) * v
      local bulge = belly * (1 - u * u) * sin(3.14159 * (0.15 + 0.85 * v))
      p[j][i] = { u * half, y_top + (y_bot - y_top) * v, z - bulge }
    end
  end
  for j = 0, NV - 1 do
    for i = 0, NU - 1 do
      local shade = 0.92 + 0.08 * ((i // 2) & 1) -- the canvas cloths: vertical strips, two quads wide
      local c = { col[1] * shade, col[2] * shade, col[3] * shade }
      quad_both(b, p[j][i], p[j][i + 1], p[j + 1][i + 1], p[j + 1][i], c)
    end
  end
end

-- the hull: lofted sections, bow at -z; returns the deck height
local function hull(b, side, lead, y0, L, W, deck_h)
  local fc = FLEET[side + 1]
  local deck, keel = y0 + deck_h, y0 + 0.01
  local NS = 14
  local sec = {} -- per section: deck right, bilge right, keel, bilge left, deck left
  for i = 0, NS do
    local t = i / NS
    local z, w = -L * 0.5 + L * t, W * hull_w(t)
    local sheer = 0.045 * (1 - t) * (1 - t) + 0.03 * t * t * t -- the deck line rises to bow and stern
    local dy, by = deck + sheer, keel + (deck - keel) * 0.42
    sec[i] = { [0] = { w, dy, z }, { w * 0.86, by, z }, { 0, keel, z }, { -w * 0.86, by, z }, { -w, dy, z } }
  end
  local wood, stripe = { 0.30, 0.17, 0.08 }, { fc[1] * 0.9, fc[2] * 0.9, fc[3] * 0.9 }
  local gold, deckc = { 0.86, 0.66, 0.26 }, { 0.56, 0.40, 0.22 }
  for i = 0, NS - 1 do
    local zin = (sec[i][2][3] + sec[i + 1][2][3]) * 0.5
    local inside = { 0, (deck + keel) * 0.5, zin }
    -- the upper strake (the fleet's stripe, gold on the lead boat) and the lower hull
    for k = 0, 3 do
      local col = (k == 0 or k == 3) and (lead and gold or stripe) or wood
      local grain = 0.9 + 0.2 * hash2(i, k, side + (lead and 5 or 0))
      local c = { col[1] * grain, col[2] * grain, col[3] * grain }
      quad_out(b, sec[i][k], sec[i + 1][k], sec[i + 1][k + 1], sec[i][k + 1], c, inside)
    end
    -- the deck
    local below = { 0, keel, zin }
    local plank = 0.92 + 0.12 * (i & 1)
    local dc = { deckc[1] * plank, deckc[2] * plank, deckc[3] * plank }
    quad_out(b, sec[i][0], sec[i + 1][0], sec[i + 1][4], sec[i][4], dc, below)
  end
  -- the transom (the flat stern)
  local inside = { 0, (deck + keel) * 0.5, 0 }
  tri_out(b, sec[NS][0], sec[NS][1], sec[NS][2], wood, inside)
  tri_out(b, sec[NS][0], sec[NS][2], sec[NS][4], wood, inside)
  tri_out(b, sec[NS][4], sec[NS][2], sec[NS][3], wood, inside)
  return deck
end

local function sail_colour(side)
  if side == 0 then return { 0.80, 0.17, 0.12 } end
  return { 0.16, 0.36, 0.84 }
end

-- a boat: one mast and one sail on a small hull
local function boat(b, side)
  local base_r, base_h = 0.40, 0.075
  plinth(b, side, base_r, base_h)
  local deck = hull(b, side, false, base_h, 0.78, 0.19, 0.17)
  local mast, sailc = { 0.38, 0.25, 0.13 }, sail_colour(side)
  local mz, top, half = -0.04, deck + 0.60, 0.23
  box(b, 0, (deck + top) * 0.5, mz, 0.014, (top - deck) * 0.5, 0.014, mast)
  box(b, 0, top - 0.04, mz - 0.012, half + 0.03, 0.01, 0.01, mast)
  sail(b, mz - 0.02, top - 0.04, deck + 0.09, half, half * 1.12, 0.08, sailc)
end

-- a mast with its yards and sails: `n` sails stacked from the deck up, each narrower than the one below
local function rigged_mast(b, mz, deck, top, half, n, sailc)
  local mast = { 0.38, 0.25, 0.13 }
  box(b, 0, (deck + top) * 0.5, mz, 0.018, (top - deck) * 0.5, 0.018, mast)
  local lo = deck + 0.09
  local span = (top - 0.06 - lo) / n
  for k = 0, n - 1 do
    local y_bot, y_top = lo + span * k + (k ~= 0 and 0.03 or 0), lo + span * (k + 1)
    local h = half * (1.0 - 0.22 * k)
    box(b, 0, y_top, mz - 0.014, h + 0.035, 0.011, 0.011, mast)
    sail(b, mz - 0.024, y_top, y_bot, h, h * 1.1, 0.07, sailc)
  end
end

-- a flat brass compass star under the lead boat's plinth: eight points reaching past the plinth's rim
local function compass_star(b, r_in, r_out, h)
  local brass, edge = { 0.82, 0.63, 0.28 }, { 0.55, 0.40, 0.17 }
  local down, mid = { 0, -1, 0 }, { 0, h * 0.5, 0 }
  for k = 0, 15 do
    local a0, a1 = TAU * k / 16, TAU * (k + 1) / 16
    local r0, r1 = k & 1 ~= 0 and r_in or r_out, k & 1 ~= 0 and r_out or r_in
    local p0, p1, c = { r0 * sin(a0), h, r0 * cos(a0) }, { r1 * sin(a1), h, r1 * cos(a1) }, { 0, h, 0 }
    local q0, q1 = { p0[1], 0, p0[3] }, { p1[1], 0, p1[3] }
    tri_out(b, p0, p1, c, brass, down)
    quad_out(b, q0, q1, p1, p0, edge, mid)
  end
end

-- a flag streaming from (0, y, z) toward -z, its cloth turned `roll` radians off the vertical so it shows from above
-- as well as from the side; swallow-tailed, gold with a fleet-colour stripe
local function flag(b, y, z, len, hh, roll, gold, band)
  local ux, uy = sin(roll), cos(roll)
  local a0, a1 = { hh * ux, y + hh * uy, z }, { -hh * ux, y - hh * uy, z }
  local m0, m1 = { hh * 0.9 * ux, y + hh * 0.9 * uy, z - len }, { -hh * 0.9 * ux, y - hh * 0.9 * uy, z - len }
  local notch = { 0, y, z - len * 0.74 }
  quad_both(b, a0, m0, notch, a1, gold)
  quad_both(b, a1, notch, m1, m1, gold)
  -- the stripe sits a hair off the cloth on both faces
  for sgn = -1, 1, 2 do
    local nx, ny, w = uy * 0.004 * sgn, -ux * 0.004 * sgn, hh * 0.28
    local s0, s1 = { w * ux + nx, y + w * uy + ny, z - 0.02 }, { -w * ux + nx, y - w * uy + ny, z - 0.02 }
    local s2, s3 = { -w * ux + nx, y - w * uy + ny, z - len * 0.6 }, { w * ux + nx, y + w * uy + ny, z - len * 0.6 }
    quad_both(b, s0, s3, s2, s1, band)
  end
end

-- the lead boat: bigger, on a brass compass star, castled, three-masted and twice a boat's sail, the tallest mast
-- flying a long gold flag
local function lead_boat(b, side)
  local fc = FLEET[side + 1]
  local base_r, base_h, star_h = 0.465, 0.095, 0.025
  compass_star(b, 0.40, 0.50, star_h)
  plinth(b, side, base_r, base_h)
  local L, W = 1.0, 0.25
  local deck = hull(b, side, true, base_h, L, W, 0.22)
  local wood, gold = { 0.34, 0.19, 0.09 }, { 0.92, 0.72, 0.28 }
  local band = { fc[1] * 0.95, fc[2] * 0.95, fc[3] * 0.95 }
  -- the stern castle: a raised cabin over the after third, a fleet-colour band and a gold rail on it
  local cz0, cz1, cw_, ch = L * 0.14, L * 0.5 - 0.015, W * 0.78, 0.15
  box(b, 0, deck + ch * 0.5, (cz0 + cz1) * 0.5, cw_, ch * 0.5, (cz1 - cz0) * 0.5, wood)
  box(b, 0, deck + ch * 0.62, (cz0 + cz1) * 0.5, cw_ + 0.006, ch * 0.12, (cz1 - cz0) * 0.5 + 0.006, band)
  do
    local roof, zc, hz, ry = { 0.42, 0.27, 0.13 }, (cz0 + cz1) * 0.5, (cz1 - cz0) * 0.5, deck + ch + 0.008
    box(b, 0, ry, zc, cw_ + 0.006, 0.008, hz + 0.006, roof)
    -- the gold rail round the castle roof
    box(b, cw_, ry + 0.02, zc, 0.012, 0.02, hz + 0.006, gold)
    box(b, -cw_, ry + 0.02, zc, 0.012, 0.02, hz + 0.006, gold)
    box(b, 0, ry + 0.02, cz1, cw_ + 0.006, 0.02, 0.012, gold)
  end
  -- the forecastle: a lower deck house at the bow, and a bowsprit reaching forward past the plinth
  local fz0, fz1 = -L * 0.42, -L * 0.22
  box(b, 0, deck + 0.05, (fz0 + fz1) * 0.5, W * 0.55, 0.05, (fz1 - fz0) * 0.5, wood)
  box(b, 0, deck + 0.108, (fz0 + fz1) * 0.5, W * 0.55 + 0.008, 0.012, (fz1 - fz0) * 0.5 + 0.008, gold)
  box(b, 0, deck + 0.10, -L * 0.5 - 0.06, 0.014, 0.014, 0.11, wood)
  -- three masts: the foremast (two sails), the mainmast (twice a boat's mast, three sails), the mizzen on the castle
  local sailc = sail_colour(side)
  local main_top, fore_top, miz_top = deck + 1.22, deck + 0.86, deck + ch + 0.56
  rigged_mast(b, -0.26, deck, fore_top, 0.27, 2, sailc)
  rigged_mast(b, 0.02, deck, main_top, 0.36, 3, sailc)
  rigged_mast(b, 0.29, deck + ch, miz_top, 0.17, 1, sailc)
  -- a gold emblem on the main course, toward the bow
  do
    local cy, z, r = deck + 0.30, 0.02 - 0.024 - 0.07, 0.08
    quad_both(b, { 0, cy + r, z }, { r * 0.8, cy, z }, { 0, cy - r, z }, { -r * 0.8, cy, z }, gold)
  end
  -- the big flag at the main masthead (on a short pole), streaming forward
  box(b, 0, main_top + 0.07, 0.02, 0.012, 0.08, 0.012, wood)
  flag(b, main_top + 0.08, 0.02, 0.46, 0.11, 0.95, gold, band)
  -- gold pennants at the fore and mizzen mastheads
  flag(b, fore_top - 0.02, -0.26, 0.22, 0.04, 0.95, gold, gold)
  flag(b, miz_top - 0.02, 0.29, 0.20, 0.04, 0.95, gold, gold)
end

-- a ship model of that fleet on its round plinth, base at y 0, bow toward -z, vertex colours; lead: the lead boat
function M.ship_geometry(side, lead)
  local b = new_buf()
  if lead then lead_boat(b, side) else boat(b, side) end
  return finish(b)
end

-- the chart

local F25, F4999 = f(2.5), f(4.999)
local sea = { 0, 0, 0 }
local function sea_color(x, z)
  -- square coordinates: cx 0..5 across, cy 0..5 from Crimson's edge (32-bit floats: which square, how near its edge)
  local cx, cy = f(x + F25), f(F25 - z)
  local ix, iy = floor(clampf(cx, 0, F4999)), floor(clampf(cy, 0, F4999))
  local fx, fy = f(cx - ix), f(cy - iy)
  local swell = fbm(x * 0.9, z * 0.9, 31, 4)
  local ripple = vnoise(x * 7 + swell * 3, z * 3, 41)
  local checker = (ix + iy) & 1 ~= 0 and 0.94 or 1.04
  local k = (0.84 + 0.26 * swell + 0.06 * ripple) * checker
  local c0, c1, c2 = 0.10 * k, 0.30 * k, 0.34 * k
  -- the grid: thin dark ink lines at the square edges
  local e = min(min(fx, f(1 - fx)), min(fy, f(1 - fy)))
  local line = 1 - smooth(0.012, 0.03, e)
  c0, c1, c2 = c0 * (1 - 0.6 * line), c1 * (1 - 0.6 * line), c2 * (1 - 0.6 * line)
  -- the harbours: a ring and a filled centre in the fleet's colour on the middle square of each home row
  for side = 0, 1 do
    local hy = side ~= 0 and 4 or 0
    if ix == 2 and iy == hy then
      local dx, dy = fx - 0.5, fy - 0.5
      local d = sqrt(dx * dx + dy * dy)
      local ring = smooth(0.40, 0.37, d) * smooth(0.30, 0.33, d)
      local fill = smooth(0.30, 0.27, d) * 0.28
      -- four short spokes, a compass mark
      local spoke = 0
      if d < 0.46 and d > 0.33 then spoke = (abs(fx - 0.5) < 0.018 or abs(fy - 0.5) < 0.018) and 1.0 or 0.0 end
      local a = min(1.0, ring + fill + spoke)
      local fc = FLEET[side + 1]
      c0, c1, c2 = c0 * (1 - a) + fc[1] * 1.05 * a, c1 * (1 - a) + fc[2] * 1.05 * a, c2 * (1 - a) + fc[3] * 1.05 * a
    end
  end
  -- a faint compass rose on the middle square
  if ix == 2 and iy == 2 then
    local dx, dy = fx - 0.5, fy - 0.5
    local d, ang = sqrt(dx * dx + dy * dy), atan(dy, dx)
    local star = abs(cos(ang * 2)) * 0.42
    local inn = d < star * 0.9 + 0.02 and 0.14 or 0
    local circle = smooth(0.43, 0.42, d) * smooth(0.40, 0.41, d) * 0.5
    c0, c1, c2 = c0 + (inn + circle) * 0.55, c1 + (inn + circle) * 0.62, c2 + (inn + circle) * 0.58
  end
  sea[1], sea[2], sea[3] = c0, c1, c2
  return sea
end

-- the chart: a five by five sea of squares (one metre each) centred at the origin, facing up at y 0, with both
-- harbours marked
function M.chart_geometry()
  local b = new_buf()
  local H = 2.5
  local N = 150 -- vertices along a side: fine enough for the ink lines and the harbour rings
  local base = b.nv
  for j = 0, N do
    for i = 0, N do
      local x, z = f(-H + f(f(2 * H * i) / N)), f(-H + f(f(2 * H * j) / N))
      add_v(b, x, 0, z, sea_color(x, z))
    end
  end
  for j = 0, N - 1 do
    for i = 0, N - 1 do
      local a = base + j * (N + 1) + i
      add_t(b, a, a + N + 1, a + 1)
      add_t(b, a + 1, a + N + 1, a + N + 2)
    end
  end
  return finish(b)
end

-- a flat outline of a rectangle (half sizes, line width) at y 0 facing up, white
function M.rect_ring_geometry(hw, hd, line)
  local b = new_buf()
  local col, up = { 1, 1, 1 }, { 0, -1, 0 }
  local o = { { -hw, 0, -hd }, { hw, 0, -hd }, { hw, 0, hd }, { -hw, 0, hd } }
  local inn = { { -hw + line, 0, -hd + line }, { hw - line, 0, -hd + line }, { hw - line, 0, hd - line }, { -hw + line, 0, hd - line } }
  for i = 1, 4 do
    local k = i % 4 + 1
    quad_out(b, o[i], o[k], inn[k], inn[i], col, up)
  end
  return finish(b)
end

-- a flat disc at y 0 facing up, white
function M.disc_geometry(r)
  local b = new_buf()
  local col, mid, below = { 1, 1, 1 }, { 0, 0, 0 }, { 0, -1, 0 }
  local SEG = 32
  for i = 0, SEG - 1 do
    local a0, a1 = TAU * i / SEG, TAU * (i + 1) / SEG
    tri_out(b, mid, { r * cos(a0), 0, r * sin(a0) }, { r * cos(a1), 0, r * sin(a1) }, col, below)
  end
  return finish(b)
end

-- walnut planks along x, each plank its own strip with a crisp seam, grain along the plank
local wood = { 0, 0, 0 }
local function wood_color(x, z, p)
  local t = f(f(z - p.z0) / f(p.z1 - p.z0))
  local streak = fbm(x * 0.6 + p.seed, t * 9.0 + p.seed * 3, 23, 4)
  local ring = 0.5 + 0.5 * sin(t * 18.0 + streak * 7.0 + x * 0.05)
  local edge = (t < f(0.04) or t > f(0.96)) and 0.55 or 1.0
  local k = (0.72 + 0.3 * streak + 0.12 * ring) * p.tone * edge
  k = k * (0.7 + 0.3 * smooth(0.0, 0.4, 1 - abs(x) / p.half_x))
  wood[1], wood[2], wood[3] = 0.235 * k, 0.135 * k, 0.072 * k
  return wood
end
-- the table top: walnut planks along x (centred, facing up at y 0, vertex colours)
function M.wood_top_geometry(half_x, half_z, plank)
  local b = new_buf()
  local n = ceil(f(f(half_z * 2) / f(plank)))
  for i = 0, n - 1 do
    local p = { z0 = f(-half_z + f(f(plank) * i)), z1 = min(half_z, f(-half_z + f(f(plank) * (i + 1)))), tone = 0.82 + 0.3 * hash2(i, 3, 9), seed = hash2(i, 7, 2) * 40,
                half_x = half_x }
    local nx, nz, base = floor(half_x * 2 / 0.25), 6, b.nv
    for j = 0, nz do
      for k = 0, nx do
        local qx, qz = f(-half_x + f(f(2 * half_x * k) / nx)), f(p.z0 + f(f(f(p.z1 - p.z0) * j) / nz))
        add_v(b, qx, 0, qz, wood_color(qx, qz, p))
      end
    end
    for j = 0, nz - 1 do
      for k = 0, nx - 1 do
        local a = base + j * (nx + 1) + k
        add_t(b, a, a + nx + 1, a + 1)
        add_t(b, a + 1, a + nx + 1, a + nx + 2)
      end
    end
  end
  return finish(b)
end

return M
