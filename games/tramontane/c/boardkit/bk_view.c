/* boardkit: counters, score deltas, ghosts and dice (bk_view.h). */
#include "bk_view.h"

#include <math.h>
#include <stdio.h>
#include <string.h>

#include "bk_audit.h"
#include "bk_contrast.h"
#include "bk_game.h"
#include "cartwheel/base.h"
#include "cartwheel/input.h"
#include "cartwheel/prompt.h"
#include "cartwheel/render3d.h"
#include "cartwheel/ui.h"

static float ease_out(float t) { return 1.0f - (1.0f - t) * (1.0f - t) * (1.0f - t); }

/* ── counters ── */
void bk_counter_init(bk_counter *c, int value) {
  memset(c, 0, sizeof *c);
  c->target = value;
  c->shown = c->from = (float)value;
  c->t = 1;
  c->seconds = 0.6f;
}
void bk_counter_set(bk_counter *c, int value) {
  if (value == c->target) return;
  c->from = c->shown;
  c->target = value;
  c->t = 0;
}
void bk_counter_update(bk_counter *c, float dt) {
  if (c->t >= 1) return;
  c->t += dt / (c->seconds > 0 ? c->seconds : 0.6f);
  if (c->t >= 1) c->t = 1;
  c->shown = c->from + ((float)c->target - c->from) * ease_out(c->t);
}
int bk_counter_value(const bk_counter *c) { return c->t >= 1 ? c->target : (int)lroundf(c->shown); }
bool bk_counter_moving(const bk_counter *c) { return c->t < 1; }

/* ── score deltas ── */
void bk_deltas_init(bk_deltas *ds) {
  memset(ds, 0, sizeof *ds);
  ds->life = 1.4f;
  ds->rise = 0.06f;
}
void bk_deltas_add(bk_deltas *ds, cw_vec2 at, int value, cw_color color) {
  int slot = 0;
  float oldest = -1;
  for (int i = 0; i < BK_DELTAS_MAX; i++) {
    if (!ds->d[i].live) { slot = i; oldest = 1e9f; break; }
    if (ds->d[i].age > oldest) oldest = ds->d[i].age, slot = i;
  }
  ds->d[slot] = (bk_delta){ .at = at, .value = value, .color = color, .age = 0, .live = true };
}
void bk_deltas_update(bk_deltas *ds, float dt) {
  for (int i = 0; i < BK_DELTAS_MAX; i++)
    if (ds->d[i].live && (ds->d[i].age += dt) >= ds->life) ds->d[i].live = false;
}
int bk_deltas_live(const bk_deltas *ds) {
  int n = 0;
  for (int i = 0; i < BK_DELTAS_MAX; i++) n += ds->d[i].live;
  return n;
}
void bk_deltas_draw(const bk_deltas *ds, cw_font font, float size) {
  cw_vec2 canvas = cw_r2d_canvas_size();
  for (int i = 0; i < BK_DELTAS_MAX; i++) {
    const bk_delta *d = &ds->d[i];
    if (!d->live) continue;
    float t = d->age / ds->life;
    /* fade in over the first 15%, hold, fade out over the last 40%: never a flash */
    float a = t < 0.15f ? t / 0.15f : t > 0.6f ? (1 - t) / 0.4f : 1;
    char txt[16];
    snprintf(txt, sizeof txt, d->value > 0 ? "+%d" : "%d", d->value);
    /* a dark outline the letters sit on, and the seat colour made readable on it (bk_contrast.h) */
    cw_text_style st = { .size = size, .color = bk_readable(d->color, cw_rgba(0.03f, 0.03f, 0.03f, 1)), .outline_width = size * 0.12f,
                         .outline_color = cw_rgba(0, 0, 0, a) }; /* fading with the letters: never letters without their ground */
    st.color.a *= a;
    cw_text_metrics m = cw_font_measure(font, txt, &st);
    cw_vec2 p = { d->at.x - m.width * 0.5f, d->at.y - m.height * 0.5f - canvas.y * ds->rise * ease_out(t) };
    bk__audit_transient = a < 1;
    cw_r2d_text(font, txt, p, &st);
    bk__audit_transient = false;
  }
}

/* ── prompts on a light card ── */
/* one piece of a line: words (with their edge spaces measured apart: text layout drops them) or one glyph set */
typedef struct pp_item {
  const char *s;
  int len;
  bool glyph;
  cw_action acts[4];
  int n;          /* actions in the set; 0 with bind set: one binding */
  cw_binding bind;
  float w, lead, core; /* the item's advance; words: the leading spaces' width, the words' own width */
} pp_item;
#define PP_MAX 24

static float pp_spaces(cw_font f, const cw_text_style *st, int n) {
  if (n <= 0) return 0;
  float sp = cw_font_measure(f, "a a", st).width - cw_font_measure(f, "aa", st).width;
  return (float)n * (sp > 0 ? sp : st->size * 0.25f);
}
/* an action's first pad binding (games bind no keys: every host maps the keyboard to pad 0) */
static bool pp_pad_binding(cw_action a, cw_binding *out) {
  cw_binding b[CW_INPUT_MAX_BINDINGS];
  int k = cw_action_bindings(a, b, CW_INPUT_MAX_BINDINGS);
  for (int i = 0; i < k; i++)
    if (b[i].kind == CW_BIND_PAD_BUTTON || b[i].kind == CW_BIND_PAD_AXIS) return *out = b[i], true;
  return false;
}
/* a set of actions for a reader with no device known yet (every seat a computer's, nobody has pressed anything): the
 * engine draws nothing for them, so the pad's own buttons are shown, the device every seat has (as bk_tip's look line) */
static cw_vec2 pp_pad_glyphs(const pp_item *it, cw_vec2 at, float size, cw_color c, bool draw) {
  cw_vec2 sz = { 0, 0 };
  for (int i = 0; i < it->n; i++) {
    cw_binding b;
    if (!pp_pad_binding(it->acts[i], &b)) continue;
    cw_vec2 g = draw ? cw_prompt_binding(b, (cw_vec2){ at.x + sz.x, at.y }, size, c) : cw_prompt_binding_size(b, size);
    if (g.x <= 0) continue;
    sz.x += g.x, sz.y = fmaxf(sz.y, g.y);
  }
  return sz;
}
static cw_vec2 pp_glyph(const pp_item *it, int player, cw_vec2 at, float size, cw_color c, bool draw) {
  if (it->n) {
    cw_vec2 s = cw_prompt_actions_size(it->acts, it->n, player, size);
    if (s.x <= 0) return pp_pad_glyphs(it, at, size, c, draw);
    return draw ? cw_prompt_actions(it->acts, it->n, player, at, size, c) : s;
  }
  return draw ? cw_prompt_binding(it->bind, at, size, c) : cw_prompt_binding_size(it->bind, size);
}
/* the items of one line [s, e); markup the engine would refuse stops the game, naming it */
static int pp_parse(const char *s, const char *e, pp_item *it) {
  int n = 0;
  while (s < e && n < PP_MAX) {
    if (*s == '{') {
      const char *c = memchr(s, '}', (size_t)(e - s));
      if (!c) CW_FATAL("bk_prompt_plain: no } after { in \"%.*s\"", (int)(e - s), s);
      char buf[128];
      size_t len = (size_t)(c - s - 1);
      if (len == 0 || len >= sizeof buf) CW_FATAL("bk_prompt_plain: empty or overlong {} in \"%.*s\"", (int)(e - s), s);
      memcpy(buf, s + 1, len);
      buf[len] = 0;
      pp_item g = { .s = s, .len = (int)(c - s + 1), .glyph = true };
      if (strchr(buf, ':') && !strchr(buf, '|')) {
        if (!cw_binding_parse(buf, &g.bind)) CW_FATAL("bk_prompt_plain: {%s} is not a binding", buf);
      } else {
        for (char *t = buf, *bar; t; t = bar ? bar + 1 : NULL) {
          bar = strchr(t, '|');
          if (bar) *bar = 0;
          while (*t == ' ') t++;
          for (size_t tl = strlen(t); tl && t[tl - 1] == ' ';) t[--tl] = 0;
          if (g.n == 4) CW_FATAL("bk_prompt_plain: more than four actions in {}");
          g.acts[g.n] = cw_action_find(t);
          if (g.acts[g.n] < 0) CW_FATAL("bk_prompt_plain: no action is named '%s'", t);
          g.n++;
        }
        if (g.n == 3) CW_FATAL("bk_prompt_plain: give one action, a pair or four");
      }
      it[n++] = g;
      s = c + 1;
    } else {
      const char *b = memchr(s, '{', (size_t)(e - s));
      if (!b) b = e;
      it[n++] = (pp_item){ .s = s, .len = (int)(b - s) };
      s = b;
    }
  }
  if (s < e) CW_FATAL("bk_prompt_plain: more than %d pieces in a line", PP_MAX);
  return n;
}
cw_vec2 bk_prompt_plain(cw_font f, const char *text, int player, cw_vec2 pos, float size, cw_color color, cw_text_align align) {
  if (!text) return (cw_vec2){ 0, 0 };
  if (!f.id) f = cw_ui_font_sans();
  cw_text_style st = { .size = size, .color = color, .own_backdrop = true };
  cw_text_metrics lm = cw_font_measure(f, "Ag", &st);
  /* the glyph height the engine draws at this size (its text scale applied), and its pad either side */
  cw_action probe = cw_action_find("ui_accept");
  float gh = probe >= 0 ? cw_prompt_action_size(probe, player, size).y : 0;
  if (gh <= 0) gh = lm.line_height > 0 ? lm.line_height * 0.8f : size;
  float lh = lm.line_height > 0 ? lm.line_height : size * 1.25f, lineh = fmaxf(lh, gh), pad = gh * 0.08f, y = pos.y, maxw = 0;
  pp_item it[PP_MAX];
  char word[512];
  for (const char *s = text;;) {
    const char *nl = strchr(s, '\n'), *end = nl ? nl : s + strlen(s);
    int n = pp_parse(s, end, it);
    float w = 0;
    for (int i = 0; i < n; i++) {
      if (it[i].glyph) it[i].w = pp_glyph(&it[i], player, (cw_vec2){ 0, 0 }, size, color, false).x + 2 * pad;
      else {
        int a = 0, b = 0;
        while (a < it[i].len && it[i].s[a] == ' ') a++;
        while (b < it[i].len - a && it[i].s[it[i].len - 1 - b] == ' ') b++;
        int cl = it[i].len - a - b;
        if (cl >= (int)sizeof word) CW_FATAL("bk_prompt_plain: a run of %d characters", cl);
        memcpy(word, it[i].s + a, (size_t)cl);
        word[cl] = 0;
        it[i].lead = pp_spaces(f, &st, a);
        it[i].core = cl ? cw_font_measure(f, word, &st).width : 0;
        it[i].w = it[i].lead + it[i].core + pp_spaces(f, &st, b);
      }
      w += it[i].w;
    }
    maxw = fmaxf(maxw, w);
    float x = align == CW_ALIGN_CENTER ? pos.x - w * 0.5f : align == CW_ALIGN_RIGHT ? pos.x - w : pos.x;
    for (int i = 0; i < n; i++) {
      if (it[i].glyph) pp_glyph(&it[i], player, (cw_vec2){ x + pad, y + (lineh - gh) * 0.5f }, size, color, true);
      else if (it[i].core > 0) {
        int a = 0, b = 0;
        while (a < it[i].len && it[i].s[a] == ' ') a++;
        while (b < it[i].len - a && it[i].s[it[i].len - 1 - b] == ' ') b++;
        memcpy(word, it[i].s + a, (size_t)(it[i].len - a - b));
        word[it[i].len - a - b] = 0;
        cw_r2d_text(f, word, (cw_vec2){ x + it[i].lead, y + (lineh - lh) * 0.5f }, &st);
      }
      x += it[i].w;
    }
    y += lineh;
    if (!nl) break;
    s = nl + 1;
  }
  return (cw_vec2){ maxw, y - pos.y };
}

/* ── ghosts ── */
static void no_shadow(t3_object *o) {
  o->cast_shadow = false;
  for (int i = 0; i < o->child_count; i++) no_shadow(o->children[i]);
}
static int ghost_nodes(cw_node n, float opacity) {
  int k = 0;
  if (cw_node_is(n, "MeshInstance3D")) {
    cw_node_set(n, "opacity", cw_val_float(opacity));
    cw_node_set(n, "cast_shadow", cw_val_bool(false));
    k++;
  }
  for (int i = 0; i < cw_node_child_count(n); i++) k += ghost_nodes(cw_node_child(n, i), opacity);
  return k;
}
int bk_ghost_set(cw_node root, float opacity) {
  t3_object *o = cw_node3d_object(root);
  if (!o) CW_FATAL("bk_ghost_set: the root is not a Node3D");
  if (!(opacity >= 0 && opacity <= 1)) CW_FATAL("bk_ghost_set: opacity %g (0..1)", (double)opacity);
  int k = ghost_nodes(root, opacity);
  /* a procedural mesh keeps its three.c object's own shadow flag (the node's cast_shadow is not applied to it) */
  no_shadow(o);
  return k;
}

static int ghost_walk(t3_object *o, float opacity, cw_color tint) {
  int n = 0;
  if (o->type == T3_MESH || o->type == T3_INSTANCED_MESH || o->type == T3_SKINNED_MESH) {
    t3_mesh *mesh = (t3_mesh *)o;
    for (int i = 0; i < mesh->material_count; i++) {
      t3_material *old = mesh->materials[i];
      if (!old) continue;
      t3_material *m = t3_material_clone(old);
      m->transparent = true;
      m->opacity = opacity;
      m->depth_write = false;
      m->color.r += (tint.r - m->color.r) * tint.a;
      m->color.g += (tint.g - m->color.g) * tint.a;
      m->color.b += (tint.b - m->color.b) * tint.a;
      m->version++;
      mesh->materials[i] = m; /* the clone's own reference passes to the mesh */
      t3_release(old);
      n++;
    }
    o->cast_shadow = false;
  }
  for (int i = 0; i < o->child_count; i++) n += ghost_walk(o->children[i], opacity, tint);
  return n;
}
int bk_ghost_apply(cw_node root, float opacity, cw_color tint) {
  t3_object *o = cw_node3d_object(root);
  if (!o) CW_FATAL("bk_ghost_apply: the root is not a Node3D");
  return ghost_walk(o, opacity, tint);
}

/* ── dice ── */
/* each face's outward normal in the die's own frame */
static const t3_vec3 FACE_N[7] = { { 0, 0, 0 }, { 0, 1, 0 }, { 1, 0, 0 }, { 0, 0, 1 }, { 0, 0, -1 }, { -1, 0, 0 }, { 0, -1, 0 } };

/* the rotation taking unit a onto unit b */
static t3_quat quat_between(t3_vec3 a, t3_vec3 b) {
  float d = a.x * b.x + a.y * b.y + a.z * b.z;
  if (d > 0.9999f) return t3_quat_identity();
  if (d < -0.9999f) { /* opposite: half a turn about any axis at right angles */
    t3_vec3 ax = fabsf(a.x) < 0.9f ? (t3_vec3){ 1, 0, 0 } : (t3_vec3){ 0, 0, 1 };
    return t3_quat_from_axis_angle(ax, (float)M_PI);
  }
  t3_vec3 c = { a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x };
  float l = sqrtf(c.x * c.x + c.y * c.y + c.z * c.z);
  return t3_quat_from_axis_angle((t3_vec3){ c.x / l, c.y / l, c.z / l }, acosf(d));
}

bk_die_throw bk_die_throw_make(t3_vec3 from, t3_vec3 to, int face, uint64_t seed) {
  if (face < 1 || face > 6) CW_FATAL("bk_die_throw_make: face %d (1..6)", face);
  cw_rng r;
  cw_rng_seed(&r, seed);
  t3_vec3 ax = { cw_rng_range(&r, -1, 1), cw_rng_range(&r, -0.4f, 0.4f), cw_rng_range(&r, -1, 1) };
  float l = sqrtf(ax.x * ax.x + ax.y * ax.y + ax.z * ax.z);
  if (l < 1e-3f) ax = (t3_vec3){ 1, 0, 0 }, l = 1;
  return (bk_die_throw){ .from = from, .to = to, .face = face, .yaw = cw_rng_range(&r, 0, 6.2831853f),
                         .spin_axis = { ax.x / l, ax.y / l, ax.z / l }, .turns = 2.0f + (float)cw_rng_int(&r, 0, 2),
                         .seconds = 1.1f, .height = 0.9f };
}

void bk_die_pose(const bk_die_throw *th, float t, t3_vec3 *pos, t3_quat *rot) {
  float u = th->seconds > 0 ? t / th->seconds : 1;
  if (u > 1) u = 1;
  if (u < 0) u = 0;
  /* the resting orientation: the face's normal up, then the yaw */
  t3_quat rest = t3_quat_multiply(t3_quat_from_axis_angle((t3_vec3){ 0, 1, 0 }, th->yaw), quat_between(FACE_N[th->face], (t3_vec3){ 0, 1, 0 }));
  /* tumble: a turn about the spin axis that runs down to none, so it ends exactly at rest */
  float left = (1 - ease_out(u)) * th->turns * 6.2831853f;
  *rot = t3_quat_normalize(t3_quat_multiply(t3_quat_from_axis_angle(th->spin_axis, left), rest));
  /* along the table, slowing; height: three arcs, each lower (bounces), resting at 0 */
  float s = ease_out(u);
  pos->x = th->from.x + (th->to.x - th->from.x) * s;
  pos->z = th->from.z + (th->to.z - th->from.z) * s;
  static const float SPLIT[4] = { 0, 0.45f, 0.75f, 0.92f }, PEAK[3] = { 1, 0.3f, 0.08f };
  float h = 0;
  for (int k = 0; k < 3; k++)
    if (u >= SPLIT[k] && u < SPLIT[k + 1]) {
      float v = (u - SPLIT[k]) / (SPLIT[k + 1] - SPLIT[k]);
      h = 4 * v * (1 - v) * PEAK[k] * th->height;
      if (k == 0) h = fmaxf(h, (1 - v) * th->from.y - th->to.y); /* leaves the hand at its own height */
    }
  pos->y = th->to.y + h;
}

int bk_die_face_up(t3_quat rot) {
  int best = 1;
  float top = -2;
  for (int f = 1; f <= 6; f++) {
    t3_vec3 n = t3_vec3_apply_quat(FACE_N[f], rot);
    if (n.y > top) top = n.y, best = f;
  }
  return best;
}

static cw_node box(cw_node parent, const char *name, const char *prim, t3_vec3 at, t3_vec3 size, cw_color c, float rough) {
  cw_node m = cw_node_new("MeshInstance3D", name);
  cw_node_add_child(parent, m);
  cw_node_set(m, "primitive", cw_val_enum(prim));
  cw_node_set(m, "size", cw_val_vec3(size.x, size.y, size.z));
  cw_node_set(m, "color", cw_val_color(c.r, c.g, c.b, 1));
  cw_node_set(m, "roughness", cw_val_float(rough));
  cw_node3d_set_position(m, at);
  return m;
}

cw_node bk_die_node(cw_node parent, const char *name, float size, cw_color body, cw_color pips) {
  cw_node die = cw_node_new("Node3D", name);
  cw_node_add_child(parent, die);
  cw_node b = box(die, "Body", "BOX", (t3_vec3){ 0, 0, 0 }, (t3_vec3){ size, size, size }, body, 0.35f);
  cw_node_set(b, "cast_shadow", cw_val_bool(true));
  /* pip layouts on a 3 x 3 grid of a face (-1, 0, 1), per face value */
  static const int8_t PIP[7][6][2] = {
    { { 0 } }, { { 0, 0 } }, { { -1, -1 }, { 1, 1 } }, { { -1, -1 }, { 0, 0 }, { 1, 1 } },
    { { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } }, { { -1, -1 }, { 1, -1 }, { 0, 0 }, { -1, 1 }, { 1, 1 } },
    { { -1, -1 }, { 1, -1 }, { -1, 0 }, { 1, 0 }, { -1, 1 }, { 1, 1 } },
  };
  float h = size * 0.5f, g = size * 0.27f, r = size * 0.17f;
  for (int f = 1; f <= 6; f++) {
    t3_vec3 n = FACE_N[f];
    /* two axes across the face */
    t3_vec3 u = fabsf(n.y) > 0.5f ? (t3_vec3){ 1, 0, 0 } : (t3_vec3){ 0, 1, 0 };
    t3_vec3 v = { n.y * u.z - n.z * u.y, n.z * u.x - n.x * u.z, n.x * u.y - n.y * u.x };
    for (int k = 0; k < f; k++) {
      float a = PIP[f][k][0] * g, c = PIP[f][k][1] * g;
      t3_vec3 at = { n.x * h + u.x * a + v.x * c, n.y * h + u.y * a + v.y * c, n.z * h + u.z * a + v.z * c };
      char nm[16];
      snprintf(nm, sizeof nm, "Pip%d_%d", f, k);
      /* a flattened sphere sunk into the face: a dimple, not a bump */
      cw_node p = box(die, nm, "SPHERE", at, (t3_vec3){ r, r, r }, pips, 0.6f);
      cw_node3d_set_scale(p, (t3_vec3){ fabsf(n.x) > 0.5f ? 0.35f : 1, fabsf(n.y) > 0.5f ? 0.35f : 1, fabsf(n.z) > 0.5f ? 0.35f : 1 });
    }
  }
  return die;
}

/* ── seat areas ── */
static float seat_wt(const bk_seat_layout *L, int i) { return L->weight[i] > 0 ? L->weight[i] : 1.0f; }
static float seat_cap(const bk_seat_layout *L) { return L->max_scale > 0 ? L->max_scale : 1e9f; }
/* each seat's scale for the grid's k: k times its weight, held to the cap */
static float seat_scale(const bk_seat_layout *L, int i, float k, float cap) { float s = k * seat_wt(L, i); return s < cap ? s : cap; }
/* does a grid of cols columns fit at k? */
static bool grid_fits(const bk_seat_layout *L, int n, int cols, float k) {
  float cap = seat_cap(L), H = 0;
  int rows = (n + cols - 1) / cols;
  for (int r = 0; r < rows; r++) {
    float W = 0, rh = 0;
    int a = r * cols, b = a + cols < n ? a + cols : n;
    for (int i = a; i < b; i++) {
      float s = seat_scale(L, i, k, cap);
      W += L->w * s;
      if (L->h * s > rh) rh = L->h * s;
    }
    W += L->gap * (float)(b - a - 1);
    if (W > L->space.w * (1 + 1e-6f)) return false;
    H += rh;
  }
  return H + L->gap * (float)(rows - 1) <= L->space.h * (1 + 1e-6f);
}
/* the biggest k for which f(k) holds (f monotone: true below some k, false above), by bisection */
static float grid_k(const bk_seat_layout *L, int n, int cols) {
  float lo = 0, hi = 1;
  while (hi < 1e6f && grid_fits(L, n, cols, hi)) lo = hi, hi *= 2;
  for (int it = 0; it < 48; it++) { float m = 0.5f * (lo + hi); if (grid_fits(L, n, cols, m)) lo = m; else hi = m; }
  return lo;
}
static float grid_place(const bk_seat_layout *L, int n, int cols, bk_seat_area out[]) {
  float k = grid_k(L, n, cols), cap = seat_cap(L);
  int rows = (n + cols - 1) / cols;
  float rh[4] = { 0 }, total = L->gap * (float)(rows - 1);
  for (int r = 0; r < rows; r++) {
    for (int i = r * cols; i < n && i < (r + 1) * cols; i++) {
      float s = seat_scale(L, i, k, cap);
      if (L->h * s > rh[r]) rh[r] = L->h * s;
    }
    total += rh[r];
  }
  float y = L->space.y + (L->space.h - total) * L->align_y, smallest = 1e9f;
  for (int r = 0; r < rows; r++) {
    int a = r * cols, b = a + cols < n ? a + cols : n;
    /* a row's seats that the tallest one does not hold back grow into the row's height and leftover width */
    float rcap = rh[r] / L->h < cap ? rh[r] / L->h : cap, lo = k, hi = k * 64 + 1;
    for (int it = 0; it < 48; it++) {
      float m = 0.5f * (lo + hi), W = L->gap * (float)(b - a - 1);
      for (int i = a; i < b; i++) W += L->w * seat_scale(L, i, m, rcap);
      if (W <= L->space.w * (1 + 1e-6f)) lo = m; else hi = m;
    }
    float W = L->gap * (float)(b - a - 1);
    for (int i = a; i < b; i++) W += L->w * seat_scale(L, i, lo, rcap);
    float x = L->space.x + (L->space.w - W) * L->align_x;
    for (int i = a; i < b; i++) {
      float s = seat_scale(L, i, lo, rcap);
      out[i] = (bk_seat_area){ { x, y + (rh[r] - L->h * s) * L->align_y, L->w * s, L->h * s }, s };
      x += L->w * s + L->gap;
      if (s < smallest) smallest = s;
    }
    y += rh[r] + L->gap;
  }
  return smallest;
}
static float seat_areas_one(const bk_seat_layout *L, int n, bk_seat_area out[]);
float bk_seat_areas(const bk_seat_layout *L, int n, bk_seat_area out[]) {
  float best_s = seat_areas_one(L, n, out);
  if (best_s <= 0 || L->nshapes <= 0) {
    for (int i = 0; i < n && i < 4; i++) out[i].shape = 0;
    return best_s;
  }
  /* other shapes of the same content: the one whose smallest seat is biggest, a tie to the one covering more */
  float best_cover = bk_seat_areas_cover(L, n, out);
  for (int i = 0; i < n; i++) out[i].shape = 0;
  for (int k = 0; k < L->nshapes && k < 3; k++) {
    bk_seat_layout M = *L;
    M.w = L->shape[k].w, M.h = L->shape[k].h, M.nshapes = 0;
    bk_seat_area cur[4];
    float s = seat_areas_one(&M, n, cur), cover = s > 0 ? bk_seat_areas_cover(&M, n, cur) : 0;
    if (s > best_s * 1.0001f || (s >= best_s * 0.9999f && cover > best_cover)) {
      best_s = s, best_cover = cover;
      for (int i = 0; i < n; i++) out[i] = cur[i], out[i].shape = k + 1;
    }
  }
  return best_s;
}
static float seat_areas_one(const bk_seat_layout *L, int n, bk_seat_area out[]) {
  if (n < 1 || n > 4 || L->w <= 0 || L->h <= 0 || L->space.w <= 0 || L->space.h <= 0) return 0;
  int cols = L->cols > 0 ? (L->cols < n ? L->cols : n) : L->arrange == BK_SEATS_ROW ? n : L->arrange == BK_SEATS_COLUMN ? 1 : 0;
  if (cols) return grid_place(L, n, cols, out);
  /* AUTO: the column count whose smallest seat is biggest; a tie goes to the one covering more */
  bk_seat_area best[4], cur[4];
  float best_s = -1, best_cover = -1;
  for (int c = 1; c <= n; c++) {
    float s = grid_place(L, n, c, cur), cover = bk_seat_areas_cover(L, n, cur);
    if (s > best_s * 1.0001f || (s >= best_s * 0.9999f && cover > best_cover)) {
      best_s = s, best_cover = cover;
      memcpy(best, cur, sizeof(bk_seat_area) * (size_t)n);
    }
  }
  memcpy(out, best, sizeof(bk_seat_area) * (size_t)n);
  return best_s;
}
float bk_seat_areas_cover(const bk_seat_layout *L, int n, const bk_seat_area a[]) {
  float sum = 0;
  for (int i = 0; i < n; i++) sum += a[i].r.w * a[i].r.h;
  return sum / (L->space.w * L->space.h);
}
