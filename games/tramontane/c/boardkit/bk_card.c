/* boardkit: cards (bk_card.h). Faces: one 2D render target each, painted by the game's painter from the update of a
 * BkCardPainter node (pause mode ALWAYS: it runs on the title too), worn by a three.c material through a mipmapped
 * copy (below). Slabs: one shared procedural geometry per card shape (front,
 * back and edge as three material groups) on a MeshInstance3D. */
#include "bk_card.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "bk_game.h"
#include "cartwheel/debug.h"
#include "cartwheel/gl.h"
#include "cartwheel/gpu.h"
#include "cartwheel/render3d.h"

static struct {
  bool ready;
  cw_tree *tree;
  bk_card_paint_fn paint;
  void *user;
  struct { int face; cw_texture target; t3_material *mat, *ghost; t3_render_target *mips; bool dirty, copy; } faces[BK_CARD_FACES_MAX];
  /* the copy pass: one quad wearing a face's flat 3D texture, drawn into its mipmapped target */
  t3_scene *copy_scene;
  t3_camera *copy_cam;
  t3_material *copy_mat;
  bool mipmapped;     /* bk_cards_mipmapped: the game opted in */
  bool flat;          /* not mipmapped, or BK_TEST_FACE_FLAT=1: faces worn flat (the copy's control) */
  int32_t copies;     /* bk.face_mip_copies */
  cw_node painter;
  int nfaces;
  struct { cw_node node; t3_mesh *mesh; bk_card_desc d; } cards[1024];
  int ncards;
  struct { float w, h, t, r; t3_geometry *g; } shapes[8];
  int nshapes;
} K;

/* A face on a card lies tilted and smaller than its pixels. cw_target_texture3d's texture has one level, which
 * three.c minifies with plain bilinear: on a tile seen at the table camera four face rows fall on one screen row, so
 * the picture aliases and its icons and digits break up. So each face is worn through a copy of its own: a three.c
 * render target with a mip chain (rebuilt after every copy) and anisotropic filtering, drawn from the flat texture by
 * one quad after each paint. Until the first copy (the renderer exists from the first draw) the face wears the flat
 * texture. A game opts in (bk_cards_mipmapped), since the quad's program state (basic+map) must be in its table. */
static void face_maps(int i, t3_texture *map) {
  t3_material *ms[2] = { K.faces[i].mat, K.faces[i].ghost };
  for (int k = 0; k < 2; k++)
    if (ms[k] && ms[k]->map != map) {
      t3_material_set_texture(ms[k], T3_MAP, map);
      ms[k]->version++;
    }
}
static bool copy_face(int i) {
  if (!K.faces[i].mat) return true; /* worn nowhere yet: copied when a card wears it */
  t3_renderer *r = cw_render3d_renderer(K.tree);
  if (!r) return false;
  t3_texture *flat = cw_target_texture3d(K.faces[i].target);
  if (!flat) return false;
  int w = 0, h = 0;
  cw_texture_size(K.faces[i].target, &w, &h);
  if (K.faces[i].mips && (K.faces[i].mips->width != w || K.faces[i].mips->height != h)) t3_release(K.faces[i].mips), K.faces[i].mips = NULL;
  if (!K.faces[i].mips) {
    t3_render_target_options o = t3_render_target_options_default();
    o.color_space = T3_SRGB_COLOR_SPACE; /* 8-bit sRGB storage: renderable and filterable everywhere, no banding;
                                          * the quad writes linear light, the format encodes it */
    o.depth_buffer = false;
    o.generate_mipmaps = true;
    o.min_filter = T3_LINEAR_MIPMAP_LINEAR;
    o.mag_filter = T3_LINEAR;
    o.anisotropy = 8;
    K.faces[i].mips = t3_render_target_new(w, h, &o);
    if (!K.faces[i].mips) CW_FATAL("bk_card: face %d: no mipmapped render target (%dx%d)", K.faces[i].face, w, h);
  }
  if (!K.copy_scene) {
    K.copy_scene = t3_scene_new();
    K.copy_mat = t3_mesh_basic_material_new(0xffffff);
    K.copy_mat->tone_mapped = false, K.copy_mat->depth_test = false, K.copy_mat->depth_write = false;
    t3_geometry *g = t3_plane_geometry_new(2, 2, 1, 1);
    { /* a render target's texture is sampled flipped (r187's isRenderTargetTexture), the flat one is not: draw it the
       * other way up (both backends) */
      t3_attribute *uv = g->attributes[T3_ATTR_UV];
      float *f = (float *)uv->array;
      for (int k = 0; k < uv->count; k++) f[k * 2 + 1] = 1 - f[k * 2 + 1];
    }
    t3_mesh *q = t3_mesh_new(g, K.copy_mat);
    ((t3_object *)q)->frustum_culled = false;
    t3_object_add((t3_object *)K.copy_scene, q);
    t3_release(q), t3_release(g);
    K.copy_cam = t3_orthographic_camera_new(-1, 1, 1, -1, 0, 2);
    t3_object_set_position(K.copy_cam, 0, 0, 1);
    t3_camera_update_projection_matrix(K.copy_cam);
  }
  t3_material_set_texture(K.copy_mat, T3_MAP, flat);
  K.copy_mat->version++;
  /* (on WebGPU the renderer still holds the last frame's finished encoder, set by the engine's passes: the copy
   * records on an encoder of the renderer's own, submitted when the render ends; the frame's passes set theirs again) */
  t3_renderer_set_external_encoder(r, 0);
  /* (on GL the 2D passes of this update changed state behind three.c's cache) */
  t3_renderer_reset_state(r);
  t3_render_target *prev = t3_renderer_get_render_target(r);
  t3_renderer_set_render_target(r, K.faces[i].mips);
  t3_renderer_render(r, K.copy_scene, K.copy_cam);
  t3_renderer_set_render_target(r, prev);
  if (cw_gpu_backend() != CW_GPU_WEBGPU) {
    /* GL: build the chain here. three.c's own glGenerateMipmap after the render binds through its texture unit cache,
     * which the 2D passes of this update made stale even after t3_renderer_reset_state, so it built another texture's
     * chain and the copy sampled as black (measured on the GL host). */
    unsigned name = t3_texture_gl_name(K.faces[i].mips->texture);
    glBindTexture(GL_TEXTURE_2D, name);
    glGenerateMipmap(GL_TEXTURE_2D);
    glBindTexture(GL_TEXTURE_2D, 0);
  }
  t3_renderer_reset_state(r);
  K.copies++;
  return true;
}

static void paint_pending(cw_node n, void *data, double dt) {
  (void)n, (void)data, (void)dt;
  bool flat = !K.mipmapped || cw_test_env("BK_TEST_FACE_FLAT") != NULL;
  if (flat != K.flat) {
    K.flat = flat;
    for (int i = 0; i < K.nfaces; i++) K.faces[i].copy = true;
  }
  for (int i = 0; i < K.nfaces; i++) {
    if (K.faces[i].dirty) {
      K.faces[i].dirty = false;
      cw_r2d_begin(&(cw_r2d_pass_desc){ .target = K.faces[i].target, .clear = true, .clear_color = CW_WHITE });
      if (K.paint) K.paint(K.faces[i].face, cw_r2d_canvas_size(), K.user);
      cw_r2d_end(); /* the flat 3D texture follows (cw_target_texture3d) */
      K.faces[i].copy = true;
    }
    if (!K.faces[i].copy) continue;
    if (K.flat) {
      if (K.faces[i].mat) face_maps(i, cw_target_texture3d(K.faces[i].target));
      K.faces[i].copy = false;
    } else if (copy_face(i)) {
      if (K.faces[i].mips) face_maps(i, K.faces[i].mips->texture);
      K.faces[i].copy = false;
    }
  }
}
static cw_node_type painter_type = { .name = "BkCardPainter", .parent = "Node", .update = paint_pending,
                                     .doc = "boardkit: paints the card faces waiting for their picture (bk_card.h)" };

void bk_cards_mipmapped(bool on) { K.mipmapped = on; }

void bk_cards_init(cw_tree *tree, bk_card_paint_fn paint, void *user) {
  if (!K.ready) {
    cw_node_type_register(&painter_type);
    K.ready = true;
    cw_debug_i32("bk.face_mip_copies", &K.copies);
  }
  if (K.tree != tree || !cw_node_valid(K.painter)) {
    K.painter = cw_node_new("BkCardPainter", "BkCardPainter");
    cw_node_set_pause_mode(K.painter, CW_PAUSE_ALWAYS);
    cw_node_add_child(cw_tree_root(tree), K.painter);
  }
  K.tree = tree;
  K.paint = paint;
  K.user = user;
}

static int face_index(int face) {
  for (int i = 0; i < K.nfaces; i++)
    if (K.faces[i].face == face) return i;
  return -1;
}

cw_texture bk_card_face(int face, int px_w, int px_h) {
  if (!K.ready || !K.tree) CW_FATAL("bk_card_face: call bk_cards_init first");
  int i = face_index(face);
  if (i >= 0) return K.faces[i].target;
  if (K.nfaces == BK_CARD_FACES_MAX) CW_FATAL("bk_card_face: more than %d faces", BK_CARD_FACES_MAX);
  cw_texture t = cw_target_create(&(cw_target_desc){ .width = px_w, .height = px_h, .filter = CW_FILTER_LINEAR });
  if (!t.id) CW_FATAL("bk_card_face: no render target for face %d (%dx%d px; create cards after the GPU exists)", face, px_w, px_h);
  K.faces[K.nfaces].face = face;
  K.faces[K.nfaces].target = t;
  K.faces[K.nfaces].mat = NULL;
  K.faces[K.nfaces].ghost = NULL;
  K.faces[K.nfaces].mips = NULL;
  K.faces[K.nfaces].dirty = true;
  K.faces[K.nfaces].copy = false;
  return K.faces[K.nfaces++].target;
}

void bk_card_face_refresh(int face) {
  int i = face_index(face);
  if (i >= 0) K.faces[i].dirty = true;
}
int bk_card_faces_made(void) { return K.nfaces; }

/* the material showing a face (shared by every card showing it) */
static t3_material *face_material(int face, const bk_card_desc *d) {
  int px_h = d->face_px > 0 ? d->face_px : 256;
  int px_w = (int)lroundf((float)px_h * d->width / d->height);
  cw_texture target = bk_card_face(face, px_w, px_h);
  int i = face_index(face);
  if (!K.faces[i].mat) {
    t3_material *m = t3_mesh_standard_material_new(0xffffff);
    m->roughness = 0.62f;
    t3_texture *tx = cw_target_texture3d(target);
    if (!tx) CW_FATAL("bk_card: face %d: the engine gave its render target no 3D texture", face);
    t3_material_set_texture(m, T3_MAP, K.faces[i].mips && !K.flat ? K.faces[i].mips->texture : tx);
    K.faces[i].mat = m;
    K.faces[i].copy = true; /* (a face painted before any card wore it) */
  }
  return K.faces[i].mat;
}

/* one rounded slab: front (group 0, +Y), back (group 1, -Y), edge (group 2) */
static t3_geometry *shape(float w, float h, float t, float r) {
  for (int i = 0; i < K.nshapes; i++)
    if (K.shapes[i].w == w && K.shapes[i].h == h && K.shapes[i].t == t && K.shapes[i].r == r) return K.shapes[i].g;
  enum { SEG = 6, RIM = 4 * (SEG + 1) };
  float px[RIM], pz[RIM];
  static const float CX[4] = { 1, -1, -1, 1 }, CZ[4] = { -1, -1, 1, 1 };
  int k = 0;
  for (int c = 0; c < 4; c++) /* corners counterclockwise seen from +Y: top right, top left, bottom left, bottom right */
    for (int s = 0; s <= SEG; s++) {
      float a = (float)M_PI * 0.5f * ((float)c + (float)s / SEG) - (float)M_PI * 0.5f;
      float ccx = CX[c] * (w * 0.5f - r), ccz = CZ[c] * (h * 0.5f - r);
      px[k] = ccx + r * cosf(a + (float)M_PI * 0.5f);
      pz[k] = ccz - r * sinf(a + (float)M_PI * 0.5f);
      k++;
    }
  int nv = 2 * (RIM + 1) + 4 * RIM;
  float *pos = calloc((size_t)nv * 3, sizeof(float)), *nor = calloc((size_t)nv * 3, sizeof(float)), *uv = calloc((size_t)nv * 2, sizeof(float));
  int ni = 2 * RIM * 3 + RIM * 6;
  uint32_t *idx = calloc((size_t)ni, sizeof(uint32_t));
  int v = 0, ii = 0;
  for (int side = 0; side < 2; side++) { /* fans: centre then rim */
    float y = side ? -t * 0.5f : t * 0.5f, ny = side ? -1.0f : 1.0f;
    int base = v;
    for (int j = -1; j < RIM; j++) {
      float x = j < 0 ? 0 : px[j], z = j < 0 ? 0 : pz[j];
      pos[v * 3] = x, pos[v * 3 + 1] = y, pos[v * 3 + 2] = z;
      nor[v * 3 + 1] = ny;
      /* the front reads with its top toward -Z; the back mirrored so it reads right after a turn about Z */
      uv[v * 2] = side ? 0.5f - x / w : x / w + 0.5f;
      uv[v * 2 + 1] = 0.5f - z / h;
      v++;
    }
    for (int j = 0; j < RIM; j++) {
      int a = base + 1 + j, b = base + 1 + (j + 1) % RIM;
      if (side) idx[ii++] = (uint32_t)base, idx[ii++] = (uint32_t)b, idx[ii++] = (uint32_t)a;
      else idx[ii++] = (uint32_t)base, idx[ii++] = (uint32_t)a, idx[ii++] = (uint32_t)b;
    }
  }
  int edge_start = ii;
  for (int j = 0; j < RIM; j++) { /* the edge: a quad per rim segment, flat normals outward */
    int j2 = (j + 1) % RIM;
    float ex = pz[j2] - pz[j], ez = -(px[j2] - px[j]);
    float l = sqrtf(ex * ex + ez * ez);
    float nx = -ex / l, nz = -ez / l;
    float q[4][3] = { { px[j], t * 0.5f, pz[j] }, { px[j2], t * 0.5f, pz[j2] }, { px[j2], -t * 0.5f, pz[j2] }, { px[j], -t * 0.5f, pz[j] } };
    int base = v;
    for (int c = 0; c < 4; c++) {
      memcpy(&pos[v * 3], q[c], sizeof q[c]);
      nor[v * 3] = nx, nor[v * 3 + 2] = nz;
      v++;
    }
    uint32_t b = (uint32_t)base;
    idx[ii++] = b, idx[ii++] = b + 2, idx[ii++] = b + 1, idx[ii++] = b, idx[ii++] = b + 3, idx[ii++] = b + 2;
  }
  t3_geometry *g = t3_geometry_new();
  t3_geometry_set_attribute(g, T3_ATTR_POSITION, t3_attribute_new(T3_FLOAT32, pos, v, 3));
  t3_geometry_set_attribute(g, T3_ATTR_NORMAL, t3_attribute_new(T3_FLOAT32, nor, v, 3));
  t3_geometry_set_attribute(g, T3_ATTR_UV, t3_attribute_new(T3_FLOAT32, uv, v, 2));
  t3_geometry_set_index(g, t3_attribute_new(T3_UINT32, idx, ii, 1));
  t3_geometry_add_group(g, 0, (RIM) * 3, 0);
  t3_geometry_add_group(g, RIM * 3, RIM * 3, 1);
  t3_geometry_add_group(g, edge_start, ii - edge_start, 2);
  free(pos), free(nor), free(uv), free(idx);
  if (K.nshapes < 8) K.shapes[K.nshapes++] = (typeof(K.shapes[0])){ w, h, t, r, g };
  return g;
}

static bk_card_desc filled(const bk_card_desc *in) {
  bk_card_desc d = *in;
  if (d.width <= 0) d.width = 0.63f;
  if (d.height <= 0) d.height = 0.88f;
  if (d.thickness <= 0) d.thickness = 0.012f;
  if (d.corner <= 0) d.corner = 0.06f;
  if (d.edge.a <= 0) d.edge = (cw_color){ 0.93f, 0.9f, 0.84f, 1 };
  return d;
}

static t3_material *edge_material(cw_color c) {
  t3_material *m = t3_mesh_standard_material_new(0xffffff);
  m->color = (t3_color){ c.r, c.g, c.b };
  m->roughness = 0.8f;
  return m;
}

cw_node bk_card_new(cw_node parent, const char *name, const bk_card_desc *in) {
  bk_card_desc d = filled(in);
  t3_geometry *g = shape(d.width, d.height, d.thickness, d.corner);
  t3_material *edge = edge_material(d.edge);
  t3_material *mats[3] = { face_material(d.front, &d), d.back >= 0 ? face_material(d.back, &d) : edge, edge };
  t3_mesh *mesh = t3_mesh_new_multi(g, mats, 3);
  t3_release(edge);
  mesh->base.cast_shadow = true;
  mesh->base.receive_shadow = true;
  cw_node n = cw_node_new("MeshInstance3D", name);
  cw_node_add_child(parent, n);
  if (!cw_mesh3d_set_procedural(n, mesh)) CW_FATAL("bk_card_new: the engine refused the card mesh");
  if (K.ncards == (int)(sizeof K.cards / sizeof K.cards[0])) CW_FATAL("bk_card_new: more than %d cards", K.ncards);
  K.cards[K.ncards].node = n;
  K.cards[K.ncards].mesh = mesh; /* the node holds it */
  K.cards[K.ncards++].d = d;
  t3_release(mesh);
  return n;
}

void bk_card_set_front(cw_node card, int face) {
  for (int i = 0; i < K.ncards; i++)
    if (K.cards[i].node.id == card.id) {
      if (K.cards[i].d.front == face) return;
      t3_material *m = face_material(face, &K.cards[i].d);
      t3_mesh *mesh = K.cards[i].mesh;
      const t3_material *cur = mesh->materials[0];
      cw_value op = { 0 };
      if (!cw_node_get_prop(card, "opacity", &op)) CW_FATAL("bk_card_set_front: the card has no opacity");
      /* bk_ghost_set (opacity below 1): the engine re-clones the new face itself */
      if (op.f >= 1 && cur && cur->transparent) { /* bk_ghost_apply: its own see-through copy of the face, one per face */
        int fi = face_index(face);
        if (!K.faces[fi].ghost) {
          t3_material *g = t3_material_clone(m);
          g->transparent = true, g->opacity = cur->opacity, g->depth_write = false;
          g->color = cur->color;
          g->version++;
          K.faces[fi].ghost = g;
        }
        m = K.faces[fi].ghost;
      }
      t3_retain(m);
      t3_release(mesh->materials[0]);
      mesh->materials[0] = m;
      K.cards[i].d.front = face;
      return;
    }
  CW_FATAL("bk_card_set_front: not a card made by bk_card_new");
}

/* ── poses ── */
static float ease_in_out(float t) { return t < 0.5f ? 4 * t * t * t : 1 - powf(-2 * t + 2, 3) / 2; }

bk_pose bk_card_flip_pose(bk_pose at, float t, float lift, bool to_face_up) {
  if (t < 0) t = 0;
  if (t > 1) t = 1;
  float e = ease_in_out(t);
  float angle = (float)M_PI * (to_face_up ? 1 - e : e);
  bk_pose p = at;
  p.rot = t3_quat_normalize(t3_quat_multiply(at.rot, t3_quat_from_axis_angle((t3_vec3){ 0, 0, 1 }, angle)));
  p.pos.y += lift * sinf((float)M_PI * t);
  return p;
}

void bk_card_fan(int n, t3_vec3 centre, float radius, float spread, float tilt, bk_pose *out) {
  for (int i = 0; i < n; i++) {
    float a = n > 1 ? -spread * 0.5f + spread * (float)i / (float)(n - 1) : 0;
    t3_quat q = t3_quat_multiply(t3_quat_from_axis_angle((t3_vec3){ 0, 1, 0 }, -a), t3_quat_from_axis_angle((t3_vec3){ 1, 0, 0 }, tilt));
    out[i] = (bk_pose){ { centre.x + radius * sinf(a), centre.y + 0.004f * (float)i, centre.z + radius * (1 - cosf(a)) }, q };
  }
}

bk_pose bk_pose_approach(bk_pose from, bk_pose to, float rate, float dt) {
  float k = 1 - expf(-rate * dt);
  bk_pose p;
  p.pos = (t3_vec3){ from.pos.x + (to.pos.x - from.pos.x) * k, from.pos.y + (to.pos.y - from.pos.y) * k, from.pos.z + (to.pos.z - from.pos.z) * k };
  p.rot = t3_quat_slerp(from.rot, to.rot, k);
  return p;
}

void bk_card_paint_big(int face, cw_rect r) {
  if (!K.paint) CW_FATAL("bk_card_paint_big: call bk_cards_init first");
  /* the face's own pixel size (its render target's), so the painter lays it out as on the table */
  int i = face_index(face), pw = 0, ph = 0;
  if (i >= 0) cw_texture_size(K.faces[i].target, &pw, &ph);
  if (pw <= 0 || ph <= 0) ph = 256, pw = (int)lroundf(256.0f * r.w / r.h);
  float k = r.w / (float)pw;
  cw_r2d_push_clip(r);
  cw_r2d_rect(r, CW_WHITE);
  cw_xform2d m = { k, 0, 0, k, r.x, r.y };
  cw_r2d_set_transform(&m);
  K.paint(face, cw_v2((float)pw, (float)ph), K.user);
  cw_r2d_set_transform(NULL);
  cw_r2d_pop_clip();
}

float bk_card_face_aspect(int face) {
  int i = face_index(face), pw = 0, ph = 0;
  if (i >= 0) cw_texture_size(K.faces[i].target, &pw, &ph);
  return pw > 0 && ph > 0 ? (float)pw / (float)ph : 0;
}
