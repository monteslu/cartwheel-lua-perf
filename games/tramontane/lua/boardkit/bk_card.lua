-- boardkit in Lua: cards on the table (the C kit's bk_card.h and bk_card.c).
--
-- A card is a thin rounded slab: a front, a back and an edge. Each face is drawn ONCE into a 2D render target by the
-- game's painter (plain 2D drawing through boardkit/bk_audit.lua), worn in 3D through cw.target_texture3d and
-- shared by every card that shows it; the slab is a procedural mesh on a MeshInstance3D, so cards pick, cast shadows
-- and move like any node.
--
--   bk_card.init(tree, paint)                         -- once, in init
--   local c = bk_card.new(world, "Card7", { front = 7, back = bk_card.FACE_BACK })
--   ...
--   local function paint(face, w, h) r2d.rect(...) r2d.text(...) end
--
-- A face id is the game's (a card's kind); FACE_BACK and up are the game's backs. The painter draws in face pixels,
-- origin top left, and must draw the same for the same id every time: it runs once per face, in the frame's update
-- (a node of the kit's, running on every screen), never inside a 2D pass.
--
-- Not carried over from the C kit, because Tramontane does not use them: the mipmapped copy of a face
-- (bk_cards_mipmapped) and the pose helpers (flip, fan).
local cw = cw
local r2d = require "boardkit.bk_audit"
local mesh = require "boardkit.bk_mesh"
local floor, cos, sin, sqrt, pi = math.floor, math.cos, math.sin, math.sqrt, math.pi

local M = {}
M.FACE_BACK = 0x4000 -- ids from here up are backs, by convention
M.FACES_MAX = 256

local K = persist.bk_card
if not K then
  K = { ready = false, tree = nil, painter = nil, faces = {}, nfaces = 0, cards = {}, ncards = 0, shapes = {}, paint = nil }
  persist.bk_card = K
end

local pass = { target = 0, clear = true, clear_color = { 1, 1, 1, 1 } }

local function face_maps(f, map)
  for _, m in ipairs{ f.mat, f.ghost } do
    if m and cw.get(m, "t3_material", "map") ~= map then
      cw.t3_material_set_texture(m, cw.T3_MAP, map)
      cw.set(m, "t3_material", "version", cw.get(m, "t3_material", "version") + 1)
    end
  end
end

local function paint_pending()
  for i = 1, K.nfaces do
    local f = K.faces[i]
    if f.dirty then
      f.dirty = false
      pass.target = f.target
      r2d.begin(pass)
      if K.paint then K.paint(f.face, cw.r2d_canvas_size()) end
      r2d.finish() -- the flat 3D texture follows (cw.target_texture3d)
      f.copy = true
    end
    if f.copy then
      if f.mat then face_maps(f, cw.target_texture3d(f.target)) end
      f.copy = false
    end
  end
end

-- Once, in init: the painter for every face. Registers the face node type. tree: where the kit's painter node lives.
function M.init(tree, paint)
  -- (registered again on a reload: the type takes the new function, its node stays)
  cw.node_type("BkCardPainter", "Node", { update = function() paint_pending() end })
  K.ready = true
  if K.tree ~= tree or not K.painter or not cw.node_valid(K.painter) then
    K.painter = cw.node_new("BkCardPainter", "BkCardPainter")
    cw.node_set_pause_mode(K.painter, cw.PAUSE_ALWAYS)
    cw.node_add_child(cw.tree_root(tree), K.painter)
  end
  K.tree = tree
  K.paint = paint
end

local function face_index(face)
  for i = 1, K.nfaces do
    if K.faces[i].face == face then return i end
  end
  return nil
end

-- The render target holding a face's picture (made on first use, painted at the next update)
function M.face(face, px_w, px_h)
  if not K.ready or not K.tree then error("bk_card.face: call bk_card.init first") end
  local i = face_index(face)
  if i then return K.faces[i].target end
  if K.nfaces == M.FACES_MAX then error("bk_card.face: more than " .. M.FACES_MAX .. " faces") end
  local t = cw.target_create{ width = px_w, height = px_h, filter = cw.FILTER_LINEAR }
  if not t or t == 0 then error(string.format("bk_card.face: no render target for face %d (%dx%d px; create cards after the GPU exists)", face, px_w, px_h)) end
  K.nfaces = K.nfaces + 1
  K.faces[K.nfaces] = { face = face, target = t, mat = nil, ghost = nil, dirty = true, copy = false }
  return t
end

-- Draw a face again (its art changed).
function M.face_refresh(face)
  local i = face_index(face)
  if i then K.faces[i].dirty = true end
end
function M.faces_made() return K.nfaces end

-- the material showing a face (shared by every card showing it)
local function face_material(face, d)
  local px_h = d.face_px and d.face_px > 0 and d.face_px or 256
  local px_w = floor(px_h * d.width / d.height + 0.5)
  local target = M.face(face, px_w, px_h)
  local f = K.faces[face_index(face)]
  if not f.mat then
    local m = cw.t3_mesh_standard_material_new(0xffffff)
    cw.set(m, "t3_material", "roughness", 0.62)
    local tx = cw.target_texture3d(target)
    if not tx then error("bk_card: face " .. face .. ": the engine gave its render target no 3D texture") end
    cw.t3_material_set_texture(m, cw.T3_MAP, tx)
    f.mat = m
    f.copy = true -- (a face painted before any card wore it)
  end
  return f.mat
end

-- one rounded slab: front (group 0, +Y), back (group 1, -Y), edge (group 2)
local function shape(w, h, t, r)
  for _, s in ipairs(K.shapes) do
    if s.w == w and s.h == h and s.t == t and s.r == r then return s.g end
  end
  local SEG = 6
  local RIM = 4 * (SEG + 1)
  local px, pz = {}, {}
  local CX, CZ = { 1, -1, -1, 1 }, { -1, -1, 1, 1 }
  local k = 0
  for c = 0, 3 do -- corners counterclockwise seen from +Y: top right, top left, bottom left, bottom right
    for s = 0, SEG do
      local a = pi * 0.5 * (c + s / SEG) - pi * 0.5
      local ccx, ccz = CX[c + 1] * (w * 0.5 - r), CZ[c + 1] * (h * 0.5 - r)
      k = k + 1
      px[k] = ccx + r * cos(a + pi * 0.5)
      pz[k] = ccz - r * sin(a + pi * 0.5)
    end
  end
  local pos, nor, uv, idx = {}, {}, {}, {}
  local v, ii = 0, 0 -- vertices and indices so far
  for side = 0, 1 do -- fans: centre then rim
    local y, ny = side == 1 and -t * 0.5 or t * 0.5, side == 1 and -1.0 or 1.0
    local base = v
    for j = 0, RIM do
      local x, z = j == 0 and 0 or px[j], j == 0 and 0 or pz[j]
      pos[v * 3 + 1], pos[v * 3 + 2], pos[v * 3 + 3] = x, y, z
      nor[v * 3 + 1], nor[v * 3 + 2], nor[v * 3 + 3] = 0, ny, 0
      -- the front reads with its top toward -Z; the back mirrored so it reads right after a turn about Z
      uv[v * 2 + 1] = side == 1 and 0.5 - x / w or x / w + 0.5
      uv[v * 2 + 2] = 0.5 - z / h
      v = v + 1
    end
    for j = 0, RIM - 1 do
      local a, b = base + 1 + j, base + 1 + (j + 1) % RIM
      if side == 1 then idx[ii + 1], idx[ii + 2], idx[ii + 3] = base, b, a
      else idx[ii + 1], idx[ii + 2], idx[ii + 3] = base, a, b end
      ii = ii + 3
    end
  end
  local edge_start = ii
  for j = 1, RIM do -- the edge: a quad per rim segment, flat normals outward
    local j2 = j % RIM + 1
    local ex, ez = pz[j2] - pz[j], -(px[j2] - px[j])
    local l = sqrt(ex * ex + ez * ez)
    local nx, nz = -ex / l, -ez / l
    local base = v
    local qx, qy, qz = { px[j], px[j2], px[j2], px[j] }, { t * 0.5, t * 0.5, -t * 0.5, -t * 0.5 }, { pz[j], pz[j2], pz[j2], pz[j] }
    for c = 1, 4 do
      pos[v * 3 + 1], pos[v * 3 + 2], pos[v * 3 + 3] = qx[c], qy[c], qz[c]
      nor[v * 3 + 1], nor[v * 3 + 2], nor[v * 3 + 3] = nx, 0, nz
      uv[v * 2 + 1], uv[v * 2 + 2] = 0, 0
      v = v + 1
    end
    idx[ii + 1], idx[ii + 2], idx[ii + 3], idx[ii + 4], idx[ii + 5], idx[ii + 6] = base, base + 2, base + 1, base, base + 3, base + 2
    ii = ii + 6
  end
  local g = cw.t3_geometry_new()
  cw.t3_geometry_set_attribute(g, cw.T3_ATTR_POSITION, mesh.attribute_f32(pos, v, 3))
  cw.t3_geometry_set_attribute(g, cw.T3_ATTR_NORMAL, mesh.attribute_f32(nor, v, 3))
  cw.t3_geometry_set_attribute(g, cw.T3_ATTR_UV, mesh.attribute_f32(uv, v, 2))
  cw.t3_geometry_set_index(g, mesh.index_u32(idx, ii))
  cw.t3_geometry_add_group(g, 0, RIM * 3, 0)
  cw.t3_geometry_add_group(g, RIM * 3, RIM * 3, 1)
  cw.t3_geometry_add_group(g, edge_start, ii - edge_start, 2)
  if #K.shapes < 8 then K.shapes[#K.shapes + 1] = { w = w, h = h, t = t, r = r, g = g } end
  return g
end

-- A card lying face up in the XZ plane (front toward +Y, its top edge toward -Z), centred on its node.
-- d: width, height (metres; 0.63 x 0.88), thickness (0.012), corner (0.06), front, back (face ids; back < 0: plain
-- edge colour), edge = { r, g, b, a } (the card stock's edge; warm white), face_px (face texture height in px; 256)
function M.new(parent, name, din)
  local d = { width = din.width and din.width > 0 and din.width or 0.63, height = din.height and din.height > 0 and din.height or 0.88,
              thickness = din.thickness and din.thickness > 0 and din.thickness or 0.012, corner = din.corner and din.corner > 0 and din.corner or 0.06,
              front = din.front or 0, back = din.back or 0, face_px = din.face_px or 0,
              edge = din.edge and din.edge[4] > 0 and din.edge or { 0.93, 0.9, 0.84, 1 } }
  local g = shape(d.width, d.height, d.thickness, d.corner)
  local edge = cw.t3_mesh_standard_material_new(0xffffff)
  cw.set(edge, "t3_material", "color", { d.edge[1], d.edge[2], d.edge[3] })
  cw.set(edge, "t3_material", "roughness", 0.8)
  local m = cw.t3_mesh_new_multi(g, { face_material(d.front, d), d.back >= 0 and face_material(d.back, d) or edge, edge })
  cw.t3_release(edge)
  cw.t3_object_set(m, "cast_shadow", true)
  cw.t3_object_set(m, "receive_shadow", true)
  local n = cw.node_new("MeshInstance3D", name)
  cw.node_add_child(parent, n)
  if not cw.mesh3d_set_procedural(n, m) then error("bk_card.new: the engine refused the card mesh") end
  if K.ncards == 1024 then error("bk_card.new: more than 1024 cards") end
  K.ncards = K.ncards + 1
  K.cards[K.ncards] = { node = n, mesh = m, d = d } -- the node holds the mesh
  cw.t3_release(m)
  return n
end

-- Show another front (the face drawn on first use); a ghosted card stays see-through.
function M.set_front(card, face)
  for i = 1, K.ncards do
    local c = K.cards[i]
    if c.node == card then
      if c.d.front == face then return end
      local m = face_material(face, c.d)
      local mats = cw.get(c.mesh, "t3_mesh", "materials")
      local cur = cw.peek(mats, "ptr", 0)
      local op = cw.node_get_prop(card, "opacity")
      if op == nil then error("bk_card.set_front: the card has no opacity") end
      if op >= 1 and cur and cw.get(cur, "t3_material", "transparent") then -- its own see-through copy of the face, one per face
        local f = K.faces[face_index(face)]
        if not f.ghost then
          local gm = cw.t3_material_clone(m)
          cw.set(gm, "t3_material", "transparent", true)
          cw.set(gm, "t3_material", "opacity", cw.get(cur, "t3_material", "opacity"))
          cw.set(gm, "t3_material", "depth_write", false)
          cw.set(gm, "t3_material", "color", cw.get(cur, "t3_material", "color"))
          cw.set(gm, "t3_material", "version", cw.get(gm, "t3_material", "version") + 1)
          f.ghost = gm
        end
        m = f.ghost
      end
      cw.t3_retain(m)
      cw.t3_release(cur)
      cw.poke(mats, "ptr", 0, m)
      c.d.front = face
      return
    end
  end
  error("bk_card.set_front: not a card made by bk_card.new")
end

-- Draw a face with the game's painter straight into a rect (canvas px) of the current 2D pass, scaled from its own
-- pixel size: a crisp big copy (a tooltip's close-up), not the small texture stretched.
local big = { 1, 0, 0, 1, 0, 0 }
function M.paint_big(face, x, y, w, h)
  if not K.paint then error("bk_card.paint_big: call bk_card.init first") end
  -- the face's own pixel size (its render target's), so the painter lays it out as on the table
  local i, pw, ph = face_index(face), 0, 0
  if i then pw, ph = cw.texture_size(K.faces[i].target) end
  if pw <= 0 or ph <= 0 then ph, pw = 256, floor(256.0 * w / h + 0.5) end
  local k = w / pw
  cw.r2d_push_clip(x, y, w, h)
  r2d.rect(x, y, w, h, 1, 1, 1, 1)
  big[1], big[4], big[5], big[6] = k, k, x, y
  r2d.set_transform(big)
  K.paint(face, pw, ph)
  r2d.set_transform(nil)
  cw.r2d_pop_clip()
end

-- a face's width over height (0: not made yet)
function M.face_aspect(face)
  local i, pw, ph = face_index(face), 0, 0
  if i then pw, ph = cw.texture_size(K.faces[i].target) end
  return pw > 0 and ph > 0 and pw / ph or 0
end

return M
