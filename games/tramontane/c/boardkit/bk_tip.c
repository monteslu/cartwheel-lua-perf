/* boardkit: tooltips and the close look (bk_tip.h). */
#include "bk_tip.h"

#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "bk_card.h"
#include "cartwheel/debug.h"
#include "cartwheel/platform.h"
#include "cartwheel/prompt.h"
#include "cartwheel/shell.h"
#include "cartwheel/ui.h"

struct bk_tip {
  bk_tip_desc d;
  cw_action look;
  int nkinds;
  /* this frame's HUD regions and keep-outs */
  struct { int id; cw_rect r; } region[BK_TIP_REGIONS_MAX];
  int nregions;
  cw_rect keep[BK_TIP_KEEPOUTS_MAX];
  int nkeep;
  cw_rect avoid[BK_TIP_KEEPOUTS_MAX]; /* other seats' panels, the prompt bar: covered only when nothing else will do */
  int navoid;
  int avoid_seat[BK_TIP_KEEPOUTS_MAX]; /* bk_tip_avoid_seat: the seat the rectangle belongs to (-1: bk_tip_avoid) */
  /* which source moved last */
  int last_pad;
  cw_vec2 last_ptr;
  bool ptr_seen, from_pointer, ptr_touch;
  /* the other things on screen the box should not hide (targets, refreshed when the focus changes and now and then;
   * then this frame's regions) */
  cw_rect other[BK_SELECT_MAX_TARGETS + BK_TIP_REGIONS_MAX];
  int nother_targets, nother, others_for, others_age;
  /* the box */
  int focus, shown_thing;
  bk_tip_text shown;
  cw_rect thing_r; /* the shown thing on screen (kept while the box fades out) */
  bool have;
  float alpha;
  /* the close look */
  float look_a, hold_t;
  cw_vec2 hold_at;
  bool looking;
  /* the audit (BK_TIP_SWEEP) */
  bool kind_seen[BK_TIP_KINDS_MAX];
  int sweep_i;
  int logged;
  int32_t ok, things, missing, zoom_missing, hover_missing, kinds, kinds_seen, shown_frames, looks;
  int32_t focus_dbg, pointer_dbg;
  int32_t box_dbg[10]; /* bk.tip_box: the box drawn this frame (x, y, w, h, canvas px; zero for none), the canvas size, the thing's rect */
  int32_t fade_frames, stale_frames, fresh_ok; /* BK_TIP_CHECK_STALE: frames drawn fading, those with stale words */ /* bk.tip_focus: the thing shown (-1 none); bk.tip_pointer: 1 when the pointer picked it */
};

/* ── colours ── */
cw_color bk_tip_paper(void) { return cw_hex(0x17120dff); }
cw_color bk_tip_ink(void) { return cw_hex(0xfbf5e9ff); }
cw_color bk_tip_ink_soft(void) { return cw_hex(0xe4d9c6ff); }
static cw_color brass(void) { return cw_hex(0xc9a45aff); }
static cw_color with_a(cw_color c, float a) { return cw_rgba(c.r, c.g, c.b, c.a * a); }


static void box_note(bk_tip *t, cw_rect b);

/* ── placement (pure) ── */
static float overlap_area(cw_rect a, cw_rect b) {
  float w = fminf(a.x + a.w, b.x + b.w) - fmaxf(a.x, b.x), h = fminf(a.y + a.h, b.y + b.h) - fmaxf(a.y, b.y);
  return w > 0 && h > 0 ? w * h : 0;
}
static float clampf(float v, float lo, float hi) { return v < lo ? lo : v > hi ? hi : v; }

/* how much of r the box hides, as a share of r (0..1) */
static float hidden_share(cw_rect box, cw_rect r) {
  float a = r.w * r.h;
  return a > 0 ? overlap_area(box, r) / a : 0;
}
/* what a place costs: each keep-out (the person's own) hidden counts far above every other thing hidden, so the box
 * covers other things before the person's; then each avoided rectangle (another seat's panel, the prompt bar), so the
 * box hides a row of cards or a stretch of map before a panel; the others count by the share of each that is hidden */
#define AVOID_COST 100.0f
static float place_cost_avoid(cw_rect r, const cw_rect *keep, int nkeep, const cw_rect *avoid, int navoid, const cw_rect *others, int nothers) {
  float c = 0;
  for (int k = 0; k < nkeep; k++) c += 1000.0f * hidden_share(r, keep[k]);
  for (int k = 0; k < navoid; k++) c += AVOID_COST * hidden_share(r, avoid[k]);
  for (int k = 0; k < nothers; k++) c += hidden_share(r, others[k]);
  return c;
}
static float place_cost(cw_rect r, const cw_rect *keep, int nkeep, const cw_rect *others, int nothers) {
  return place_cost_avoid(r, keep, nkeep, NULL, 0, others, nothers);
}

cw_rect bk_tip_place(cw_vec2 canvas, cw_rect thing, cw_vec2 box, const cw_rect *keep, int nkeep, float gap, int *side) {
  return bk_tip_place_among(canvas, thing, box, keep, nkeep, NULL, 0, gap, side);
}

cw_rect bk_tip_place_among(cw_vec2 canvas, cw_rect thing, cw_vec2 box, const cw_rect *keep, int nkeep, const cw_rect *others,
                           int nothers, float gap, int *side) {
  return bk_tip_place_avoiding(canvas, thing, box, keep, nkeep, NULL, 0, others, nothers, gap, side);
}
static cw_rect place_core(cw_vec2 canvas, cw_rect thing, cw_vec2 box, const cw_rect *keep, int nkeep, const cw_rect *avoid,
                          int navoid, const cw_rect *others, int nothers, float gap, int *side);
static bool inside(cw_rect t, const cw_rect *q) {
  float tx = t.x + t.w * 0.5f, ty = t.y + t.h * 0.5f;
  return tx >= q->x && tx <= q->x + q->w && ty >= q->y && ty <= q->y + q->h;
}
cw_rect bk_tip_place_avoiding(cw_vec2 canvas, cw_rect thing, cw_vec2 box, const cw_rect *keep, int nkeep, const cw_rect *avoid,
                              int navoid, const cw_rect *others, int nothers, float gap, int *side) {
  /* a thing inside an avoided rectangle (a card on a seat's panel) takes the whole of it too: the box goes beside that
   * panel, never over the rest of it */
  cw_rect grown = thing;
  bool in_any = false;
  for (int k = 0; k < navoid; k++)
    if (inside(thing, &avoid[k])) {
      const cw_rect *q = &avoid[k];
      float x0 = fminf(grown.x, q->x), y0 = fminf(grown.y, q->y), x1 = fmaxf(grown.x + grown.w, q->x + q->w), y1 = fmaxf(grown.y + grown.h, q->y + q->h);
      grown = (cw_rect){ x0, y0, x1 - x0, y1 - y0 }, in_any = true;
    }
  int s1;
  cw_rect r1 = place_core(canvas, grown, box, keep, nkeep, avoid, navoid, others, nothers, gap, &s1);
  float c1 = place_cost_avoid(r1, keep, nkeep, avoid, navoid, others, nothers);
  /* where every place beside that whole panel covers another one (a panel boxed in by others), the box may cover the
   * rest of its own panel instead: the thing alone, its own panel not counted */
  float hid = 0; /* the share of the other avoided rectangles that place hides */
  for (int k = 0; k < navoid; k++) hid += hidden_share(r1, avoid[k]);
  if (in_any && hid >= 0.02f) {
    cw_rect rest[BK_TIP_KEEPOUTS_MAX];
    int nrest = 0;
    for (int k = 0; k < navoid && nrest < BK_TIP_KEEPOUTS_MAX; k++)
      if (!inside(thing, &avoid[k])) rest[nrest++] = avoid[k];
    int s2;
    cw_rect r2 = place_core(canvas, thing, box, keep, nkeep, rest, nrest, others, nothers, gap, &s2);
    float c2 = place_cost_avoid(r2, keep, nkeep, rest, nrest, others, nothers);
    if (c2 < c1 - 0.5f) {
      if (side) *side = s2;
      return r2;
    }
  }
  if (side) *side = s1;
  return r1;
}
static cw_rect place_core(cw_vec2 canvas, cw_rect thing, cw_vec2 box, const cw_rect *keep, int nkeep, const cw_rect *avoid,
                          int navoid, const cw_rect *others, int nothers, float gap, int *side) {
  const float m = canvas.y * 0.012f; /* the canvas margin */
  /* a thing inside a keep-out (a seat panel's part, in its own panel) takes the whole keep-out: the box goes beside the
   * panel, never over the rest of it */
  for (int k = 0; k < nkeep; k++) {
    float tx = thing.x + thing.w * 0.5f, ty = thing.y + thing.h * 0.5f;
    const cw_rect *q = &keep[k];
    if (tx >= q->x && tx <= q->x + q->w && ty >= q->y && ty <= q->y + q->h) {
      float x0 = fminf(thing.x, q->x), y0 = fminf(thing.y, q->y), x1 = fmaxf(thing.x + thing.w, q->x + q->w), y1 = fmaxf(thing.y + thing.h, q->y + q->h);
      thing = (cw_rect){ x0, y0, x1 - x0, y1 - y0 };
    }
  }
  float cx = thing.x + thing.w * 0.5f, cy = thing.y + thing.h * 0.5f;
  /* each side centred on the thing first (right, left, above, below), then slid along that side, still level with the
   * thing's middle so the little pointer reaches it; and each side again just past a keep-out lying on that side (the
   * person's plate beside a corner thing: the box goes beyond it). A slid place costs a little more, a place past a
   * keep-out more: each wins only by hiding less. A canvas corner (far from the thing, no pointer) is taken only when every
   * side hides part of a keep-out and the corner hides less. */
  static const float SLIDE[5] = { 0.5f, 0.25f, 0.75f, 0.08f, 0.92f };
  int best = -1;
  float best_cost = INFINITY;
  cw_rect best_r = { 0 };
  for (int s = 0; s < 5; s++)
    for (int i = 0; i < 4; i++)
      for (int k = -1; k < nkeep; k++) {
        float f = SLIDE[s], near; /* the box's edge toward the thing */
        if (k < 0) near = i == 0 ? thing.x + thing.w + gap : i == 1 ? thing.x - gap : i == 2 ? thing.y - gap : thing.y + thing.h + gap;
        else {
          const cw_rect *q = &keep[k];
          if (i == 0 ? q->x + q->w <= thing.x + thing.w : i == 1 ? q->x >= thing.x : i == 2 ? q->y >= thing.y : q->y + q->h <= thing.y + thing.h) continue;
          near = i == 0 ? q->x + q->w + gap : i == 1 ? q->x - gap : i == 2 ? q->y - gap : q->y + q->h + gap;
        }
        cw_rect r = i == 0 ? (cw_rect){ near, cy - box.y * f, box.x, box.y }
                  : i == 1 ? (cw_rect){ near - box.x, cy - box.y * f, box.x, box.y }
                  : i == 2 ? (cw_rect){ cx - box.x * f, near - box.y, box.x, box.y }
                           : (cw_rect){ cx - box.x * f, near, box.x, box.y };
        /* slide along the side to stay on the canvas; it may not cross the thing's side */
        if (i < 2) r.y = clampf(r.y, m, canvas.y - m - box.y);
        else r.x = clampf(r.x, m, canvas.x - m - box.x);
        /* the place, and the same place slid just clear of each avoided rectangle it touches (a panel's edge under a tall
         * box): still level with the thing, so the little pointer reaches it */
        for (int v = -1; v < 2 * navoid; v++) {
          cw_rect rv = r;
          if (v >= 0) {
            const cw_rect *q = &avoid[v / 2];
            if (overlap_area(r, *q) <= 0) continue;
            if (i < 2) rv.y = v & 1 ? q->y + q->h + gap * 0.5f : q->y - gap * 0.5f - box.y;
            else rv.x = v & 1 ? q->x + q->w + gap * 0.5f : q->x - gap * 0.5f - box.x;
            float lo = i < 2 ? rv.y + 16 : rv.x + 16, hi = i < 2 ? rv.y + box.y - 16 : rv.x + box.x - 16, mid = i < 2 ? cy : cx;
            if (mid < lo || mid > hi) continue;
          }
          bool fits = rv.x >= m - 0.01f && rv.y >= m - 0.01f && rv.x + rv.w <= canvas.x - m + 0.01f && rv.y + rv.h <= canvas.y - m + 0.01f;
          if (!fits || overlap_area(rv, thing) > 0) continue;
          float cost = place_cost_avoid(rv, keep, nkeep, avoid, navoid, others, nothers) + 0.02f * (float)s + (k >= 0 ? 0.1f : 0) + (v >= 0 ? 0.03f : 0);
          if (cost < best_cost - 1e-4f) best_cost = cost, best = i, best_r = rv;
        }
      }
  /* the canvas corners: clear of the thing, the one that hides least (the farthest of equals); when no side fits and no
   * corner is clear, the corner farthest from the thing */
  int pick = -1;
  float pick_cost = INFINITY, pick_d = -1;
  cw_rect corner[4];
  for (int i = 0; i < 4; i++) {
    corner[i] = (cw_rect){ i & 1 ? canvas.x - m - box.x : m, i & 2 ? canvas.y - m - box.y : m, box.x, box.y };
    if (overlap_area(corner[i], thing) > 0) continue;
    float cost = place_cost_avoid(corner[i], keep, nkeep, avoid, navoid, others, nothers);
    float dx = corner[i].x + box.x * 0.5f - cx, dy = corner[i].y + box.y * 0.5f - cy, d = dx * dx + dy * dy;
    if (cost < pick_cost - 1e-4f || (cost < pick_cost + 1e-4f && d > pick_d)) pick = i, pick_cost = cost, pick_d = d;
  }
  if (best >= 0 && !(pick >= 0 && best_cost >= 1000.0f && pick_cost + 0.5f < best_cost)) { /* a corner only to spare a keep-out */
    if (side) *side = best;
    return best_r;
  }
  if (side) *side = 4;
  if (pick >= 0) return corner[pick];
  return (cw_rect){ cx < canvas.x * 0.5f ? canvas.x - m - box.x : m, cy < canvas.y * 0.5f ? canvas.y - m - box.y : m, box.x, box.y };
}

/* ── builders ── */
void bk_tip_title(bk_tip_text *t, const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(t->title, sizeof t->title, fmt, ap);
  va_end(ap);
}
void bk_tip_line(bk_tip_text *t, const char *fmt, ...) {
  if (t->nlines >= BK_TIP_LINES) return;
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(t->lines[t->nlines++], sizeof t->lines[0], fmt, ap);
  va_end(ap);
}
void bk_tip_card(bk_tip_text *t, int face) { t->use_card = true, t->card_face = face; }
void bk_tip_draw_card_face(int face, cw_rect r) { bk_card_paint_big(face, r); }

/* ── life ── */
static void take_kinds(bk_tip *t, const char *const *kinds) {
  t->d.kinds = kinds;
  t->nkinds = 0;
  while (t->d.kinds[t->nkinds]) t->nkinds++;
  if (t->nkinds > BK_TIP_KINDS_MAX) CW_FATAL("bk_tip: %d kinds (at most %d)", t->nkinds, BK_TIP_KINDS_MAX);
  if (t->d.face_kinds)
    for (int i = 0; t->d.face_kinds[i]; i++) {
      bool known = false;
      for (int k = 0; k < t->nkinds; k++) known |= !strcmp(t->d.face_kinds[i], t->d.kinds[k]);
      if (!known) CW_FATAL("bk_tip: face kind \"%s\" is not in kinds", t->d.face_kinds[i]);
    }
  t->kinds = t->nkinds;
}
void bk_tip_set_kinds(bk_tip *t, const char *const *kinds) {
  if (!kinds) CW_FATAL("bk_tip_set_kinds: kinds are required");
  if (kinds == t->d.kinds) return;
  take_kinds(t, kinds);
  bk_tip_audit_reset(t);
}
bk_tip *bk_tip_new(const bk_tip_desc *d) {
  if (!d || !d->describe || !d->kinds) CW_FATAL("bk_tip_new: describe and kinds are required");
  bk_tip *t = calloc(1, sizeof *t);
  t->d = *d;
  if (t->d.radius <= 0) t->d.radius = 48;
  take_kinds(t, d->kinds);
  if (t->d.no_look) t->look = -1;
  else {
    t->look = cw_action_add("look", 0.5f);
    cw_action_bind_text(t->look, t->d.look_bind ? t->d.look_bind : "pad:west");
  }
  t->last_pad = -2;
  t->focus = -1, t->shown_thing = -1;
  t->others_for = -2;
  t->kinds = t->nkinds;
  cw_debug_i32("bk.tip_ok", &t->ok);
  cw_debug_i32("bk.tip_things", &t->things);
  cw_debug_i32("bk.tip_missing", &t->missing);
  cw_debug_i32("bk.tip_zoom_missing", &t->zoom_missing);
  cw_debug_i32("bk.tip_hover_missing", &t->hover_missing);
  cw_debug_i32("bk.tip_kinds", &t->kinds);
  cw_debug_i32("bk.tip_kinds_seen", &t->kinds_seen);
  cw_debug_i32("bk.tip_shown", &t->shown_frames);
  cw_debug_i32("bk.tip_looks", &t->looks);
  cw_debug_i32("bk.tip_focus", &t->focus_dbg);
  cw_debug_i32("bk.tip_pointer", &t->pointer_dbg);
  cw_debug_i32("bk.tip_fade_frames", &t->fade_frames);
  cw_debug_i32("bk.tip_stale_frames", &t->stale_frames);
  cw_debug_i32("bk.tip_fresh_ok", &t->fresh_ok);
  cw_debug_field("bk.tip_box", t->box_dbg, CW_DBG_I32, 10);
  t->focus_dbg = -1;
  return t;
}
void bk_tip_free(bk_tip *t) { free(t); }
cw_action bk_tip_look_action(const bk_tip *t) { return t->look; }

void bk_tip_region(bk_tip *t, int id, cw_rect r) {
  if (id < 0 || id >= BK_TIP_REGIONS_MAX) CW_FATAL("bk_tip_region: id %d (0..%d)", id, BK_TIP_REGIONS_MAX - 1);
  if (t->nregions == BK_TIP_REGIONS_MAX) CW_FATAL("bk_tip_region: more than %d regions in a frame", BK_TIP_REGIONS_MAX);
  t->region[t->nregions].id = id, t->region[t->nregions].r = r;
  t->nregions++;
}
void bk_tip_keepout(bk_tip *t, cw_rect r) {
  if (t->nkeep < BK_TIP_KEEPOUTS_MAX) t->keep[t->nkeep++] = r;
}
void bk_tip_avoid_seat(bk_tip *t, cw_rect r, int seat) {
  bk_tip_avoid(t, r);
  if (r.w > 0 && r.h > 0) t->avoid_seat[t->navoid - 1] = seat;
}
void bk_tip_avoid(bk_tip *t, cw_rect r) {
  if (t->navoid == BK_TIP_KEEPOUTS_MAX) CW_FATAL("bk_tip_avoid: more than %d rectangles in a frame", BK_TIP_KEEPOUTS_MAX);
  if (r.w > 0 && r.h > 0) t->avoid_seat[t->navoid] = -1, t->avoid[t->navoid++] = r;
}

/* ── describing ── */
static bool kind_in(const char *k, const char *const *list) {
  if (!k || !list) return false;
  for (int i = 0; list[i]; i++)
    if (!strcmp(k, list[i])) return true;
  return false;
}
static int kind_index(const bk_tip *t, const char *k) {
  if (!k) return -1;
  for (int i = 0; i < t->nkinds; i++)
    if (!strcmp(k, t->d.kinds[i])) return i;
  return -1;
}
static bool has_face(const bk_tip_text *x) { return x->face || x->use_card; }

/* the game's words for a thing, with the controls applied; false: nothing to show (absent or no words) */
static bool describe(bk_tip *t, int thing, bk_tip_text *x) {
  memset(x, 0, sizeof *x);
  bool said = t->d.describe(thing, x, t->d.user);
  if (x->absent) return false;
  const char *drop = cw_test_env("BK_TIP_DROP"), *dropz = cw_test_env("BK_TIP_DROP_ZOOM");
  if (drop && x->kind && !strcmp(drop, x->kind)) x->title[0] = 0, x->nlines = 0;
  if (dropz && x->kind && !strcmp(dropz, x->kind)) x->face = NULL, x->use_card = false;
  return said && x->title[0];
}

/* the audit of one thing (the sweep) */
static void audit(bk_tip *t, int thing, bool pointer_ok) {
  bk_tip_text x;
  bool said = describe(t, thing, &x);
  if (x.absent) return;
  t->things++;
  int k = kind_index(t, x.kind);
  const char *why = NULL;
  if (!said) t->missing++, why = "no words";
  else if (k < 0) t->missing++, why = "a kind not in the inventory";
  else {
    t->kind_seen[k] = true;
    if (kind_in(x.kind, t->d.face_kinds) && !has_face(&x)) t->zoom_missing++, why = "no close-up";
  }
  if (!pointer_ok) t->hover_missing++, why = why ? why : "the pointer cannot rest on it";
  if (why && t->logged < 12) {
    t->logged++;
    if (thing >= BK_TIP_REGION) cw_info("bk_tip: HUD region %d (kind %s): %s", thing - BK_TIP_REGION, x.kind ? x.kind : "none", why);
    else cw_info("bk_tip: target %d (kind %s): %s", thing, x.kind ? x.kind : "none", why);
  }
}

static float scale1080(void) { return cw_r2d_canvas_size().y / 1080.0f; }

static cw_rect thing_rect(const bk_tip *t, bk_select *sel, int seat, int thing, const bk_tip_text *x) {
  if (x->bounds.w > 0 && x->bounds.h > 0) return x->bounds;
  if (thing >= BK_TIP_REGION) {
    for (int i = t->nregions - 1; i >= 0; i--)
      if (t->region[i].id == thing - BK_TIP_REGION) return t->region[i].r;
    return (cw_rect){ 0, 0, 0, 0 };
  }
  float r = t->d.radius * scale1080();
  cw_vec2 p = sel ? cw_cursors_screen(bk_select_cursors(sel), seat < 0 ? 0 : seat, thing) : cw_v2(0, 0);
  return (cw_rect){ p.x - r, p.y - r, 2 * r, 2 * r };
}

static bool in_rect(cw_rect r, cw_vec2 p) { return p.x >= r.x && p.y >= r.y && p.x < r.x + r.w && p.y < r.y + r.h; }

/* what the pointer rests on at p: a HUD region (the last given wins), else the nearest present target within reach */
static int hit(bk_tip *t, bk_select *sel, int seat, cw_vec2 p) {
  for (int i = t->nregions - 1; i >= 0; i--)
    if (in_rect(t->region[i].r, p)) return BK_TIP_REGION + t->region[i].id;
  if (!sel) return -1;
  cw_cursors *cur = bk_select_cursors(sel);
  int n = cw_cursors_count(cur), best = -1;
  float reach = t->d.radius * scale1080(), bd = INFINITY;
  for (int i = 0; i < n && i < BK_SELECT_MAX_TARGETS; i++) {
    cw_vec2 q = cw_cursors_screen(cur, seat < 0 ? 0 : seat, i);
    float dx = q.x - p.x, dy = q.y - p.y, dd = dx * dx + dy * dy;
    if (dd > reach * reach || dd >= bd) continue;
    bk_tip_text x;
    memset(&x, 0, sizeof x);
    t->d.describe(i, &x, t->d.user);
    if (x.absent) continue;
    bd = dd, best = i;
  }
  return best;
}

bool bk_tip_audit(bk_tip *t, bk_select *sel, int seat) {
  cw_vec2 sz = cw_r2d_canvas_size();
  if (sel) {
    cw_cursors *cur = bk_select_cursors(sel);
    int n = cw_cursors_count(cur);
    for (int i = 0; i < n && i < BK_SELECT_MAX_TARGETS; i++) {
      cw_vec2 q = cw_cursors_screen(cur, seat < 0 ? 0 : seat, i);
      bool on_screen = q.x >= 0 && q.y >= 0 && q.x < sz.x && q.y < sz.y;
      audit(t, i, !on_screen || hit(t, sel, seat, q) >= 0);
    }
  }
  for (int i = 0; i < t->nregions; i++) {
    cw_rect r = t->region[i].r;
    audit(t, BK_TIP_REGION + t->region[i].id, hit(t, sel, seat, cw_v2(r.x + r.w * 0.5f, r.y + r.h * 0.5f)) >= 0);
  }
  int seen = 0;
  for (int k = 0; k < t->nkinds; k++) seen += t->kind_seen[k];
  t->kinds_seen = seen;
  t->ok = t->things > 0 && !t->missing && !t->zoom_missing && !t->hover_missing && seen == t->nkinds;
  return t->ok;
}

/* ── the look closer control ── */
/* the right mouse button is some other action's (a game's back): it then never looks closer, so one click does one thing */
bool bk_tip_right_button_taken(const bk_tip *t) {
  int n = cw_action_count();
  for (cw_action a = 0; a < n; a++) {
    if (a == t->look) continue;
    cw_binding b[CW_INPUT_MAX_BINDINGS];
    int k = cw_action_bindings(a, b, CW_INPUT_MAX_BINDINGS);
    for (int i = 0; i < k; i++)
      if (b[i].kind == CW_BIND_MOUSE && b[i].code == 1) return true;
  }
  return false;
}
/* the look action's first pad binding, as markup (games bind no keys: every host maps the keyboard to pad 0) */
static bool look_binding(const bk_tip *t, char *out, size_t cap) {
  if (t->look < 0) return false;
  cw_binding b[CW_INPUT_MAX_BINDINGS];
  int k = cw_action_bindings(t->look, b, CW_INPUT_MAX_BINDINGS);
  for (int i = 0; i < k; i++) {
    if (b[i].kind != CW_BIND_PAD_BUTTON && b[i].kind != CW_BIND_PAD_AXIS) continue;
    char name[48];
    cw_binding_format(b[i], name, sizeof name);
    snprintf(out, cap, "{%s}", name);
    return true;
  }
  return false;
}
const char *bk_tip_look_prompt(const bk_tip *t, int seat, bool pointer, bool touch, char *buf, size_t cap) {
  char g[64] = "";
  if (pointer && touch) snprintf(buf, cap, "Keep a finger on it to look closer");
  else if (pointer) { /* the mouse: its right button, or the pad's look button when the game's own action has that button */
    if (!bk_tip_right_button_taken(t)) snprintf(g, sizeof g, "{mouse:right}");
    else if (!look_binding(t, g, sizeof g)) snprintf(g, sizeof g, "{look}");
    snprintf(buf, cap, "%s look closer", g);
  } else {
    /* the pad cursor: the look action on that seat's device; a seat with no device known yet (none plugged in, a
     * computer's turn), or on the keyboard or mouse (the host maps the keyboard to pad 0; the game binds no keys), is
     * shown the pad's button, the device every seat has */
    cw_prompt_device dev = seat >= 0 ? cw_prompt_device_of(seat) : CW_PROMPT_NONE;
    bool padless = dev == CW_PROMPT_NONE || dev == CW_PROMPT_KEYBOARD || dev == CW_PROMPT_MOUSE;
    if (padless && look_binding(t, g, sizeof g)) snprintf(buf, cap, "%s look closer", g);
    else snprintf(buf, cap, "{look} look closer");
  }
  return buf;
}

/* the other things the box should not hide: every present target but the focus (its rectangle as the tooltip uses it),
 * kept while the focus stays (refreshed every half second), then this frame's regions */
static void gather_others(bk_tip *t, bk_select *sel, int seat, int focus) {
  if (focus != t->others_for || ++t->others_age >= 30) {
    t->others_for = focus, t->others_age = 0, t->nother_targets = 0;
    int n = sel ? cw_cursors_count(bk_select_cursors(sel)) : 0;
    for (int i = 0; i < n && i < BK_SELECT_MAX_TARGETS; i++) {
      if (i == focus) continue;
      bk_tip_text x;
      memset(&x, 0, sizeof x);
      if (!t->d.describe(i, &x, t->d.user) || x.absent) continue;
      cw_rect r = thing_rect(t, sel, seat, i, &x);
      if (r.w > 0 && r.h > 0) t->other[t->nother_targets++] = r;
    }
  }
  t->nother = t->nother_targets;
  for (int i = 0; i < t->nregions; i++)
    if (BK_TIP_REGION + t->region[i].id != focus) t->other[t->nother++] = t->region[i].r;
}

/* ── drawing ── */
static cw_font font_of(bk_tip *t) {
  if (!t->d.font.id) t->d.font = cw_ui_font_sans();
  return t->d.font;
}
static float text_h(cw_font f, const char *s, float size, float wrap, float *w) {
  cw_text_style st = { .size = size, .wrap_width = wrap };
  cw_text_metrics m = cw_font_measure(f, s, &st);
  if (w) *w = m.width;
  return m.height;
}
static void text_at(cw_font f, const char *s, cw_vec2 at, float size, float wrap, cw_color c) {
  cw_text_style st = { .size = size, .wrap_width = wrap, .color = c, .own_backdrop = true };
  cw_r2d_text(f, s, at, &st);
}

static float face_aspect(const bk_tip_text *x) {
  float a = x->use_card ? bk_card_face_aspect(x->card_face) : x->face_aspect;
  if (!(a > 0)) a = x->face_aspect > 0 ? x->face_aspect : 0.716f;
  return a;
}
static void draw_face(bk_tip *t, int thing, const bk_tip_text *x, cw_rect r) {
  cw_r2d_round_rect((cw_rect){ r.x - 3, r.y - 3, r.w + 6, r.h + 6 }, 6, 6, cw_hex(0x0a0806ff));
  if (x->use_card) bk_tip_draw_card_face(x->card_face, r);
  else x->face(thing, r, t->d.user);
}

static void draw_box(bk_tip *t, bk_select *sel, int seat, float a) {
  const bk_tip_text *x = &t->shown;
  cw_vec2 sz = cw_r2d_canvas_size();
  float s = scale1080(), pad = 18 * s, ts = 34 * s, ls = 27 * s, ps = 25 * s;
  float maxw = fminf(sz.x * 0.3f, (t->d.max_width > 0 ? t->d.max_width : 560) * s), wrap = maxw - 2 * pad;
  cw_font f = font_of(t);
  float w = 0, tw, th = text_h(f, x->title, ts, wrap, &tw), lh[BK_TIP_LINES], lines_h = 0;
  w = tw;
  for (int i = 0; i < x->nlines; i++) {
    float lw;
    lh[i] = text_h(f, x->lines[i], ls, wrap, &lw);
    lines_h += lh[i] + 4 * s;
    if (lw > w) w = lw;
  }
  bool face = has_face(x);
  float fw = 0, fh = 0, text_w = w;
  if (face) {
    float asp = face_aspect(x);
    fh = 300 * s, fw = fh * asp;
    if (fw > wrap) fw = wrap, fh = fw / asp;
    if (fw > w) w = fw;
  }
  /* the look closer line, with the glyph of the control that looks closer for whoever pointed (none without a look) */
  char pr[96];
  bool look_line = face && !t->d.no_look;
  if (look_line) bk_tip_look_prompt(t, seat, t->from_pointer, t->ptr_touch, pr, sizeof pr);
  cw_vec2 psz = look_line ? cw_prompt_text_size(f, pr, t->from_pointer ? -1 : seat, ps) : cw_v2(0, 0);
  if (psz.x > w) w = psz.x;
  if (w < 240 * s) w = 240 * s;
  float h = pad + (face ? fh + pad : 0) + th + 8 * s + lines_h + (look_line ? psz.y + 6 * s : 0) + pad;
  cw_rect thing = t->thing_r;
  float arrow = 14 * s;
  int side;
  /* the rectangles of the shown thing's own seat (bk_tip_avoid_seat, desc.seat_of) are not avoided: its own words */
  cw_rect av[BK_TIP_KEEPOUTS_MAX];
  int nav = 0, own = t->d.seat_of ? t->d.seat_of(t->shown_thing, t->d.user) : -1;
  for (int k = 0; k < t->navoid; k++)
    if (own < 0 || t->avoid_seat[k] != own) av[nav++] = t->avoid[k];
  cw_rect b = bk_tip_place_avoiding(sz, thing, cw_v2(w + 2 * pad, h), t->keep, t->nkeep, av, nav, t->other, t->nother, arrow + 6 * s, &side);
  if (face) { /* a smaller close-up when that hides clearly less (the look closer still shows it big): 70% or 50% of the
              * full close-up, never less (each try scales the full size: a box that took 70% and then 50% ended at 35%,
              * where a card painter's words fell under the text size floor) */
    float cost = place_cost_avoid(b, t->keep, t->nkeep, av, nav, t->other, t->nother);
    const float fh0 = fh, fw0 = fw, h0 = h;
    for (float k = 0.7f; k > 0.45f && cost > 0.01f; k -= 0.2f) {
      float fh2 = fh0 * k, fw2 = fw0 * k, w2 = fmaxf(fmaxf(text_w, fw2), fmaxf(psz.x, 240 * s)), h2 = h0 - (fh0 - fh2);
      int side2;
      cw_rect b2 = bk_tip_place_avoiding(sz, thing, cw_v2(w2 + 2 * pad, h2), t->keep, t->nkeep, av, nav, t->other, t->nother, arrow + 6 * s, &side2);
      float c2 = place_cost_avoid(b2, t->keep, t->nkeep, av, nav, t->other, t->nother);
      if (c2 < cost - 0.5f) b = b2, side = side2, cost = c2, fh = fh2, fw = fw2, w = w2, h = h2;
    }
  }
  box_note(t, b);
  cw_color edge = x->accent.a > 0 ? x->accent : brass();
  /* shadow, paper, edge, the little pointer toward the thing */
  cw_r2d_round_rect((cw_rect){ b.x + 5 * s, b.y + 7 * s, b.w, b.h }, 12 * s, 8, cw_rgba(0, 0, 0, 0.35f * a));
  cw_r2d_round_rect(b, 12 * s, 8, with_a(bk_tip_paper(), 0.96f * a));
  cw_r2d_round_rect_lines(b, 12 * s, 3 * s, 8, with_a(edge, a));
  if (side < 4) {
    float tcx = thing.x + thing.w * 0.5f, tcy = thing.y + thing.h * 0.5f;
    cw_vec2 p[3];
    if (side < 2) {
      float ey = clampf(tcy, b.y + 16 * s, b.y + b.h - 16 * s), ex = side == 0 ? b.x : b.x + b.w, dir = side == 0 ? -1.0f : 1.0f;
      p[0] = cw_v2(ex, ey - arrow * 0.8f), p[1] = cw_v2(ex + dir * arrow, ey), p[2] = cw_v2(ex, ey + arrow * 0.8f);
    } else {
      float ex = clampf(tcx, b.x + 16 * s, b.x + b.w - 16 * s), ey = side == 2 ? b.y + b.h : b.y, dir = side == 2 ? 1.0f : -1.0f;
      p[0] = cw_v2(ex - arrow * 0.8f, ey), p[1] = cw_v2(ex, ey + dir * arrow), p[2] = cw_v2(ex + arrow * 0.8f, ey);
    }
    cw_r2d_polygon(p, 3, with_a(edge, a));
  }
  float y = b.y + pad, x0 = b.x + pad;
  if (face) {
    cw_rect fr = { b.x + (b.w - fw) * 0.5f, y, fw, fh };
    if (a > 0.55f) draw_face(t, t->shown_thing, x, fr); /* a painter draws opaque: the face joins once the box is mostly in */
    y += fh + pad;
  }
  text_at(f, x->title, cw_v2(x0, y), ts, wrap, with_a(bk_tip_ink(), a));
  y += th + 8 * s;
  for (int i = 0; i < x->nlines; i++) {
    text_at(f, x->lines[i], cw_v2(x0, y), ls, wrap, with_a(bk_tip_ink_soft(), a));
    y += lh[i] + 4 * s;
  }
  if (look_line) cw_prompt_text(f, pr, t->from_pointer ? -1 : seat, cw_v2(x0, y + 2 * s), ps, with_a(bk_tip_ink_soft(), a), CW_ALIGN_LEFT);
}

static void draw_look(bk_tip *t, float a) {
  const bk_tip_text *x = &t->shown;
  cw_vec2 sz = cw_r2d_canvas_size();
  float s = scale1080();
  cw_r2d_rect((cw_rect){ 0, 0, sz.x, sz.y }, cw_rgba(0.02f, 0.015f, 0.01f, 0.7f * a));
  cw_font f = font_of(t);
  float ts = 52 * s, ls = 36 * s, pad = 28 * s;
  bool face = has_face(x);
  float fh = face ? sz.y * 0.72f : 0, fw = face ? fh * face_aspect(x) : 0;
  if (fw > sz.x * 0.5f) fw = sz.x * 0.5f, fh = fw / face_aspect(x);
  float wrap = face ? fminf(sz.x * 0.36f, sz.x - fw - 4 * pad) : sz.x * 0.5f;
  float tw, th = text_h(f, x->title, ts, wrap, &tw), words_h = th + 12 * s;
  for (int i = 0; i < x->nlines; i++) words_h += text_h(f, x->lines[i], ls, wrap, NULL) + 8 * s;
  float total_w = (face ? fw + pad : 0) + wrap, x0 = (sz.x - total_w) * 0.5f;
  cw_rect panel = { x0 - pad, (sz.y - fmaxf(fh, words_h)) * 0.5f - pad, total_w + 2 * pad, fmaxf(fh, words_h) + 2 * pad };
  cw_r2d_round_rect(panel, 18 * s, 8, with_a(bk_tip_paper(), 0.97f * a));
  cw_r2d_round_rect_lines(panel, 18 * s, 4 * s, 8, with_a(x->accent.a > 0 ? x->accent : brass(), a));
  if (face && a > 0.55f) draw_face(t, t->shown_thing, x, (cw_rect){ x0, (sz.y - fh) * 0.5f, fw, fh });
  float wx = x0 + (face ? fw + pad : 0), y = (sz.y - words_h) * 0.5f;
  text_at(f, x->title, cw_v2(wx, y), ts, wrap, with_a(bk_tip_ink(), a));
  y += th + 12 * s;
  for (int i = 0; i < x->nlines; i++) {
    text_at(f, x->lines[i], cw_v2(wx, y), ls, wrap, with_a(bk_tip_ink_soft(), a));
    y += text_h(f, x->lines[i], ls, wrap, NULL) + 8 * s;
  }
}

static void ease(float *v, float to, float rate, float dt) { *v += (to - *v) * (1 - expf(-rate * dt)); }

static void end_frame(bk_tip *t) { t->nregions = 0, t->nkeep = 0, t->navoid = 0; }
static void box_note(bk_tip *t, cw_rect b) {
  cw_vec2 cs = cw_r2d_canvas_size();
  cw_rect th = b.w > 0 ? t->thing_r : (cw_rect){ 0, 0, 0, 0 };
  int32_t v[10] = { (int32_t)lroundf(b.x), (int32_t)lroundf(b.y), (int32_t)lroundf(b.w), (int32_t)lroundf(b.h), (int32_t)lroundf(cs.x), (int32_t)lroundf(cs.y),
                    (int32_t)lroundf(th.x), (int32_t)lroundf(th.y), (int32_t)lroundf(th.w), (int32_t)lroundf(th.h) };
  memcpy(t->box_dbg, v, sizeof v);
}

void bk_tip_hide(bk_tip *t, float dt) {
  (void)dt;
  t->alpha = 0, t->look_a = 0; /* a menu over the table: the box goes with the table */
  t->have = false, t->focus = -1, t->looking = false;
  t->focus_dbg = -1, t->pointer_dbg = 0;
  box_note(t, (cw_rect){ 0, 0, 0, 0 });
  end_frame(t);
}

void bk_tip_draw(bk_tip *t, bk_select *sel, int seat, float dt) {
  bool sw = cw_test_env("BK_TIP_SWEEP") && strcmp(cw_test_env("BK_TIP_SWEEP"), "0");
  box_note(t, (cw_rect){ 0, 0, 0, 0 });
  /* BK_TIP_TEST_NO_AVOID=1: the avoided rectangles left out (the place before them: tests/look-overlaps.mjs control) */
  const char *na = cw_test_env("BK_TIP_TEST_NO_AVOID");
  if (na && strcmp(na, "0")) t->navoid = 0;
  if (sw) bk_tip_audit(t, sel, seat);
  /* which source moved last */
  int pad_t = sel && seat >= 0 ? bk_select_target(sel, seat) : -1;
  if (pad_t != t->last_pad) t->from_pointer = false, t->last_pad = pad_t;
  cw_pointer pt = cw_input_pointer();
  cw_vec2 pp = cw_r2d_window_to_canvas(pt.pos);
  const char *fake = cw_test_env("BK_TIP_POINTER"); /* screenshots: a mouse resting at x,y (canvas shares 0..1) */
  float fx, fy;
  if (fake && sscanf(fake, "%f,%f", &fx, &fy) == 2) {
    cw_vec2 cs = cw_r2d_canvas_size();
    pt = (cw_pointer){ .present = true };
    pp = cw_v2(fx * cs.x, fy * cs.y);
    t->ptr_seen = false; /* the mouse stays the last thing moved, whatever the pad cursor does meanwhile */
  }
  if (pt.present) {
    float dx = pp.x - t->last_ptr.x, dy = pp.y - t->last_ptr.y;
    if (pt.touch ? pt.down : (!t->ptr_seen || dx * dx + dy * dy > 4)) t->from_pointer = true, t->ptr_touch = pt.touch;
    t->last_ptr = pp, t->ptr_seen = true;
  } else if (t->from_pointer) t->from_pointer = false;
  int focus = t->from_pointer ? hit(t, sel, seat, pp) : pad_t;
  if (sw) { /* the box cycles through every thing so each is drawn */
    int n = sel ? cw_cursors_count(bk_select_cursors(sel)) : 0, all = n + t->nregions;
    if (all > 0) {
      int i = t->sweep_i++ % all;
      focus = i < n ? i : BK_TIP_REGION + t->region[i - n].id;
    }
  }
  bk_tip_text x;
  bool show = focus >= 0 && describe(t, focus, &x);
  if (show) {
    if (focus != t->focus || !t->have) t->alpha = fminf(t->alpha, 0.35f);
    t->shown = x, t->focus = focus, t->shown_thing = focus, t->have = true;
    t->thing_r = thing_rect(t, sel, seat, focus, &x);
  } else {
    t->have = false, t->focus = -1;
    /* fading out: the words stay those of the thing now (a computer's move may have changed it), and a thing gone from
     * the table, or a HUD region no longer given, takes its box at once */
    const char *ts = cw_test_env("BK_TIP_TEST_STALE"); /* the control: the words of the moment the focus left */
    if (t->shown_thing >= 0 && t->alpha > 0.02f && !(ts && strcmp(ts, "0"))) {
      bk_tip_text y;
      bool region_here = t->shown_thing < BK_TIP_REGION;
      for (int i = 0; i < t->nregions && !region_here; i++) region_here = BK_TIP_REGION + t->region[i].id == t->shown_thing;
      if (region_here && !sw && describe(t, t->shown_thing, &y)) t->shown = y, t->thing_r = thing_rect(t, sel, seat, t->shown_thing, &y);
      else t->alpha = 0;
    }
  }
  ease(&t->alpha, show ? 1 : 0, 18, dt);
  /* the close look: the action held, the pointer's second button, or a finger held still */
  bool held = false;
  if (t->look >= 0) {
    if (seat >= 0) held = cw_action_pressed(seat, t->look);
    else for (int p = 0; p < 4; p++) held |= cw_action_pressed(p, t->look);
  }
  held |= pt.present && !pt.touch && pt.secondary && !bk_tip_right_button_taken(t);
  const char *lk = cw_test_env("BK_TIP_LOOK"); /* screenshots: the close look held */
  held |= lk && strcmp(lk, "0");
  if (pt.present && pt.touch && pt.down) {
    float dx = pp.x - t->hold_at.x, dy = pp.y - t->hold_at.y;
    if (t->hold_t == 0 || dx * dx + dy * dy > 144) t->hold_at = pp, t->hold_t = dt > 0 ? dt : 1e-4f;
    else t->hold_t += dt;
    held |= t->hold_t >= 0.45f;
  } else t->hold_t = 0;
  bool look = held && show && !sw && !t->d.no_look;
  if (look && !t->looking) t->looks++;
  t->looking = look;
  ease(&t->look_a, look ? 1 : 0, 16, dt);
  bool any = t->shown_thing >= 0 && t->shown.title[0]; /* fading out after the focus left */
  if (any && t->alpha > 0.02f && t->look_a < 0.98f) {
    const char *cs = cw_test_env("BK_TIP_CHECK_STALE");
    if (cs && strcmp(cs, "0") && !show) { /* a box fading out: its words against the thing's words now */
      bk_tip_text now;
      bool same = describe(t, t->shown_thing, &now) && !strcmp(now.title, t->shown.title) && now.nlines == t->shown.nlines;
      for (int i = 0; same && i < now.nlines; i++) same = !strcmp(now.lines[i], t->shown.lines[i]);
      t->fade_frames++, t->stale_frames += !same;
      t->fresh_ok = t->fade_frames > 0 && t->stale_frames == 0;
    }
    gather_others(t, sel, seat, t->shown_thing);
    draw_box(t, sel, seat, t->alpha * (1 - t->look_a));
    t->shown_frames++;
  }
  if (any && t->look_a > 0.02f) draw_look(t, t->look_a);
  t->focus_dbg = show ? focus : -1, t->pointer_dbg = show && t->from_pointer;
  end_frame(t);
}

int bk_tip_focus(const bk_tip *t) { return t->have ? t->focus : -1; }
bool bk_tip_looking(const bk_tip *t) { return t->looking; }

void bk_tip_audit_reset(bk_tip *t) {
  memset(t->kind_seen, 0, sizeof t->kind_seen);
  t->ok = t->things = t->missing = t->zoom_missing = t->hover_missing = t->kinds_seen = 0;
}

/* ── the rules in words (a game's check) ── */
static int32_t rules_n, rules_missing, rules_ok;
static bool rules_published;
static void rules_publish(void) {
  if (rules_published) return;
  rules_published = true;
  cw_debug_i32("bk.tip_rules", &rules_n);
  cw_debug_i32("bk.tip_rules_missing", &rules_missing);
  cw_debug_i32("bk.tip_rules_ok", &rules_ok);
}
static int lower(int c) { return c >= 'A' && c <= 'Z' ? c + 32 : c; }
static bool is_digit(int c) { return c >= '0' && c <= '9'; }
/* does s hold the token (case-insensitive; a number token only as a whole number) */
static bool holds(const char *s, const char *tok, size_t n) {
  bool num = n > 0;
  for (size_t i = 0; i < n; i++) num &= is_digit(tok[i]) != 0;
  for (const char *p = s; *p; p++) {
    size_t i = 0;
    while (i < n && p[i] && lower((unsigned char)p[i]) == lower((unsigned char)tok[i])) i++;
    if (i < n) continue;
    if (num && ((p > s && is_digit(p[-1])) || is_digit(p[n]))) continue;
    return true;
  }
  return false;
}
static bool line_says(const char *line, const char *needle) {
  const char *p = needle;
  while (*p) {
    while (*p == ' ') p++;
    const char *e = p;
    while (*e && *e != ' ') e++;
    if (e > p && !holds(line, p, (size_t)(e - p))) return false;
    p = e;
  }
  return true;
}
bool bk_tip_says(const bk_tip_text *t, const char *needle) {
  if (!needle || !needle[0]) return true;
  if (line_says(t->title, needle)) return true;
  for (int i = 0; i < t->nlines; i++)
    if (line_says(t->lines[i], needle)) return true;
  return false;
}
void bk_tip_rule_expect(const bk_tip_text *t, const char *item, const char *needle) {
  rules_publish();
  rules_n++;
  if (!bk_tip_says(t, needle)) {
    if (rules_missing < 12) cw_info("bk_tip rules: %s does not say \"%s\"", item, needle);
    rules_missing++;
  }
  rules_ok = rules_n > 0 && rules_missing == 0;
}
bool bk_tip_rule_dropped(const char *item) {
  const char *d = cw_test_env("BK_TIP_DROP_RULE");
  return d && item && !strcmp(d, item);
}
bool bk_tip_rules_on(void) {
  const char *r = cw_test_env("BK_TIP_RULES");
  return r && strcmp(r, "0");
}
void bk_tip_rules_reset(void) {
  rules_publish();
  rules_n = rules_missing = rules_ok = 0;
}
int bk_tip_rules_missing(void) { return rules_missing; }
