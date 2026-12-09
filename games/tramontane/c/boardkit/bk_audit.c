/* boardkit: the text audit (bk_audit.h). This file calls the engine's own functions: the redirects are undone here. */
#define BK_AUDIT_IMPL
#include "bk_audit.h"
#undef cw_r2d_text
#undef cw_prompt_text
#undef cw_r2d_begin
#undef cw_r2d_end
#undef cw_r2d_set_transform
#undef cw_r2d_rect
#undef cw_r2d_round_rect
#undef cw_r2d_circle
#undef cw_r2d_polygon
#undef cw_r2d_sprite
#undef cw_r2d_quad
#undef cw_r2d_rect_lines
#undef cw_r2d_round_rect_lines
#undef cw_r2d_line
#undef cw_r2d_polyline
#undef cw_r2d_circle_lines
#undef cw_r2d_polygon_lines
#undef cw_r2d_arc
#undef cw_r2d_fan

#include <math.h>
#include <stdio.h>
#include <string.h>

#include "bk_contrast.h"
#include "bk_rules.h"
#include "cartwheel/debug.h"
#include "cartwheel/platform.h"

#define AUDIT_MAX 320    /* a busy map (Lampline's cities) with its HUD and a results card over it */
#define AUDIT_BYTES 98304 /* every noted text fits (360 bytes each at most): a full list once cut off the card drawn last */

typedef struct audit_text {
  float x0, y0, x1, y1; /* share of the canvas */
  float px;             /* em size at 1080 lines */
  cw_color c, o;        /* fill; outline (o.a 0: none) */
  float ow;             /* outline width as a share of the size */
  bool prompt;
  bool transient; /* a designed fade (bk__audit_transient) */
  bool covered;  /* a later fill of the same pass lies over its middle: a panel drawn over it (not judged) */
  long serial;   /* the fills submitted before it */
  float cx, cy;  /* its middle, in the pass's canvas */
  char t[33];
  char at[40];
} audit_text;
static long FILL_SERIAL; /* fills submitted in the open pass */
bool bk__audit_transient;

static struct {
  bool registered, on;
  int checked_frame; /* the frame the switch was last read in */
  uint64_t frame;
  bool window;  /* the open pass draws to the window */
  cw_xform2d xf;
  bool has_xf;
  audit_text list[AUDIT_MAX];
  int n, dropped;
  char json[AUDIT_BYTES];
} A = { .checked_frame = -1 };

static void face_reg(void);
static void reg(void) {
  face_reg(); /* both fields exist from the first draw, a game with no faces too */
  if (A.registered) return;
  A.registered = true;
  A.json[0] = 0;
  cw_debug_bytes("bk.contrast", A.json, AUDIT_BYTES);
}

/* the debug fields from the game's setup on (bk_lobby_desc): a host may read the field table once, before a game's
 * first 2D pass */
void bk__audit_register(void) { reg(); bk__rules_register(); }

static bool on(void) {
  reg();
  uint64_t f = cw_frame_index();
  if ((int)(f & 0x7fffffff) != A.checked_frame) {
    A.checked_frame = (int)(f & 0x7fffffff);
    const char *v = cw_test_env("BK_CONTRAST_AUDIT");
    A.on = v && v[0] == '1';
  }
  return A.on;
}

static cw_vec2 xf_pt(float x, float y) {
  if (!A.has_xf) return cw_v2(x, y);
  const cw_xform2d *m = &A.xf;
  return cw_v2(m->a * x + m->c * y + m->tx, m->b * x + m->d * y + m->ty);
}

static float xf_scale(void) { return A.has_xf ? sqrtf(fabsf(A.xf.a * A.xf.d - A.xf.b * A.xf.c)) : 1.0f; }

static void note(float x, float y, float w, float h, float em, cw_color c, cw_color o, float ow, bool prompt, const char *s,
                 const char *file, int line) {
  if (!A.window || !on() || !s || !*s) return;
  if (A.n == AUDIT_MAX) {
    A.dropped++;
    return;
  }
  cw_vec2 cv = cw_r2d_canvas_size();
  if (cv.x <= 0 || cv.y <= 0) return;
  cw_vec2 p[4] = { xf_pt(x, y), xf_pt(x + w, y), xf_pt(x, y + h), xf_pt(x + w, y + h) };
  float x0 = p[0].x, x1 = p[0].x, y0 = p[0].y, y1 = p[0].y;
  for (int i = 1; i < 4; i++) x0 = fminf(x0, p[i].x), x1 = fmaxf(x1, p[i].x), y0 = fminf(y0, p[i].y), y1 = fmaxf(y1, p[i].y);
  audit_text *e = &A.list[A.n++];
  if (!isfinite(x0) || !isfinite(x1) || !isfinite(y0) || !isfinite(y1) || !isfinite(em)) { /* a text placed nowhere: not noted (and no NaN in the JSON) */
    A.n--;
    return;
  }
  e->x0 = x0 / cv.x, e->x1 = x1 / cv.x, e->y0 = y0 / cv.y, e->y1 = y1 / cv.y;
  e->px = em * xf_scale() / cv.y * 1080.0f;
  e->c = c, e->o = o, e->ow = ow, e->prompt = prompt, e->covered = false, e->transient = bk__audit_transient, e->serial = FILL_SERIAL;
  e->cx = (x0 + x1) * 0.5f, e->cy = (y0 + y1) * 0.5f;
  int k = 0;
  for (; s[k] && k < 32; k++) e->t[k] = s[k];
  while (k > 0 && ((unsigned char)e->t[k - 1] & 0xc0) == 0x80) k--; /* never cut a UTF-8 character */
  if (k > 0 && ((unsigned char)e->t[k - 1] & 0x80)) k--;
  e->t[k] = 0;
  const char *b = file ? strrchr(file, '/') : NULL;
  snprintf(e->at, sizeof e->at, "%s:%d", b ? b + 1 : file ? file : "?", line);
}

static void esc(char **w, char *end, const char *s) {
  for (; *s && *w < end - 8; s++) {
    unsigned char ch = (unsigned char)*s;
    if (ch == '"' || ch == '\\') *(*w)++ = '\\', *(*w)++ = (char)ch;
    else if (ch < 0x20) *(*w)++ = ' ';
    else *(*w)++ = (char)ch;
  }
}

static void publish(void) {
  char *w = A.json, *end = A.json + AUDIT_BYTES;
  /* texts the list could not hold, and any the JSON could not (none at these sizes): counted, never silently lost */
  int fit = A.n;
  for (int i = 0, bytes = 64; i < A.n; i++) if ((bytes += 360) > AUDIT_BYTES - 512) { fit = i; break; }
  int n = snprintf(w, (size_t)(end - w), "{\"frame\":%llu,\"dropped\":%d,\"texts\":[", (unsigned long long)A.frame, A.dropped + (A.n - fit));
  w += n;
  for (int i = 0; i < fit && w < end - 512; i++) {
    const audit_text *e = &A.list[i];
    w += snprintf(w, (size_t)(end - w),
                  "%s{\"box\":[%.5f,%.5f,%.5f,%.5f],\"px\":%.2f,\"c\":[%.4f,%.4f,%.4f,%.4f],\"o\":[%.4f,%.4f,%.4f,%.4f],\"ow\":%.4f,"
                  "\"prompt\":%s,\"covered\":%s,\"transient\":%s,\"t\":\"",
                  i ? "," : "", (double)e->x0, (double)e->y0, (double)e->x1, (double)e->y1, (double)e->px, (double)e->c.r,
                  (double)e->c.g, (double)e->c.b, (double)e->c.a, (double)e->o.r, (double)e->o.g, (double)e->o.b, (double)e->o.a,
                  (double)e->ow, e->prompt ? "true" : "false", e->covered ? "true" : "false", e->transient ? "true" : "false");
    esc(&w, end, e->t);
    w += snprintf(w, (size_t)(end - w), "\",\"at\":\"");
    esc(&w, end, e->at);
    w += snprintf(w, (size_t)(end - w), "\"}");
  }
  snprintf(w, (size_t)(end - w), "]}");
}

/* ── faces: text painted into a render target, judged against the fills under it ── */
#define FILL_MAX 512
#define POLY_MAX 24
#define FACE_FAILS 64
#define FACE_TARGETS 512
typedef struct fill {
  int kind; /* 0 rect, 1 circle, 2 polygon, 3 unknown (a textured draw: its bbox) */
  float x0, y0, x1, y1, cx, cy, r;
  long serial;
  int np;
  cw_vec2 p[POLY_MAX];
  cw_color c;
} fill;
typedef struct face_fail { uint64_t target; float ratio, need; cw_color fg, bg; char t[33]; char at[40]; } face_fail;
static struct {
  bool open;  /* a face (a render target) is being painted: its texts are judged */
  bool track; /* any pass is open: its fills are kept, for bk_ink_here */
  uint64_t target;
  bool cleared;
  cw_color clear;
  fill fills[FILL_MAX];
  int nf;
  face_fail fails[FACE_FAILS];
  int nfail;
  struct { uint64_t target; int judged, unknown; } per[FACE_TARGETS];
  int nper;
  char json[16384];
} F;

static int face_slot(uint64_t t) {
  for (int i = 0; i < F.nper; i++) if (F.per[i].target == t) return i;
  if (F.nper == FACE_TARGETS) return -1;
  F.per[F.nper].target = t, F.per[F.nper].judged = 0, F.per[F.nper].unknown = 0;
  return F.nper++;
}

static void face_publish(void) {
  int judged = 0, unknown = 0;
  for (int i = 0; i < F.nper; i++) judged += F.per[i].judged, unknown += F.per[i].unknown;
  char *w = F.json, *end = F.json + sizeof F.json;
  w += snprintf(w, (size_t)(end - w), "{\"faces\":%d,\"judged\":%d,\"unknown\":%d,\"fails\":[", F.nper, judged, unknown);
  for (int i = 0; i < F.nfail && w < end - 400; i++) {
    const face_fail *e = &F.fails[i];
    w += snprintf(w, (size_t)(end - w), "%s{\"ratio\":%.2f,\"need\":%.1f,\"fg\":[%.3f,%.3f,%.3f,%.3f],\"bg\":[%.3f,%.3f,%.3f],\"t\":\"", i ? "," : "",
                  (double)e->ratio, (double)e->need, (double)e->fg.r, (double)e->fg.g, (double)e->fg.b, (double)e->fg.a, (double)e->bg.r,
                  (double)e->bg.g, (double)e->bg.b);
    esc(&w, end, e->t);
    w += snprintf(w, (size_t)(end - w), "\",\"at\":\"");
    esc(&w, end, e->at);
    w += snprintf(w, (size_t)(end - w), "\"}");
  }
  snprintf(w, (size_t)(end - w), "]}");
}

static void face_reg(void) {
  static bool done;
  if (done) return;
  done = true;
  face_publish(); /* nothing painted yet: no faces */
  cw_debug_bytes("bk.faces", F.json, sizeof F.json);
}

static void add_fill(fill f) {
  if (!F.track) return;
  if (F.nf == FILL_MAX) memmove(F.fills, F.fills + 1, sizeof(fill) * (FILL_MAX - 1)), F.nf--; /* keep the latest */
  if (A.has_xf) { /* a transformed fill: its bbox, an unknown ground unless a plain translate/scale */
    cw_vec2 a = xf_pt(f.x0, f.y0), b = xf_pt(f.x1, f.y1);
    if (A.xf.b != 0 || A.xf.c != 0) f.kind = 3;
    f.x0 = fminf(a.x, b.x), f.x1 = fmaxf(a.x, b.x), f.y0 = fminf(a.y, b.y), f.y1 = fmaxf(a.y, b.y);
    cw_vec2 cc = xf_pt(f.cx, f.cy);
    f.cx = cc.x, f.cy = cc.y, f.r *= xf_scale();
    for (int i = 0; i < f.np; i++) f.p[i] = xf_pt(f.p[i].x, f.p[i].y);
  }
  f.serial = FILL_SERIAL++;
  F.fills[F.nf++] = f;
}

static bool inside(const fill *f, float x, float y) {
  if (x < f->x0 || x > f->x1 || y < f->y0 || y > f->y1) return false;
  if (f->kind == 1) return (x - f->cx) * (x - f->cx) + (y - f->cy) * (y - f->cy) <= f->r * f->r;
  if (f->kind == 2 && f->np > 2) {
    bool in = false;
    for (int i = 0, j = f->np - 1; i < f->np; j = i++)
      if ((f->p[i].y > y) != (f->p[j].y > y) && x < (f->p[j].x - f->p[i].x) * (y - f->p[i].y) / (f->p[j].y - f->p[i].y) + f->p[i].x) in = !in;
    return in;
  }
  return true;
}

/* the HUD's declared table colour and seat colours (bk_hud_ground) */
static struct { bool scene_set; cw_color scene; cw_color pal[8]; int n; bool window; } HUD;
void bk_hud_ground(cw_color scene, const cw_color *seats, int n) {
  HUD.scene_set = true, HUD.scene = scene, HUD.scene.a = 1, HUD.n = seats ? (n < 8 ? n : 8) : 0;
  for (int i = 0; i < HUD.n; i++) HUD.pal[i] = seats[i];
}

/* the ground under a point: the fills there, composited over the clear colour; false when a textured draw or nothing
 * opaque is under it */
static bool ground_at(float x, float y, cw_color *out) {
  int k = F.nf - 1;
  cw_color acc = { 0, 0, 0, 0 };
  float cover = 0; /* how much of the result is decided */
  for (; k >= 0 && cover < 0.995f; k--) {
    const fill *f = &F.fills[k];
    if (!inside(f, x, y)) continue;
    if (f->kind == 3) return false;
    float a = f->c.a * (1 - cover);
    acc.r += f->c.r * a, acc.g += f->c.g * a, acc.b += f->c.b * a, cover += a;
  }
  if (cover < 0.995f) {
    cw_color under;
    if (F.cleared) under = F.clear;
    else if (HUD.window && HUD.scene_set) under = HUD.scene; /* a HUD panel over the table */
    else if (HUD.window && cover >= 0.6f) under = (cw_color){ 0.48f, 0.42f, 0.35f, 1 }; /* undeclared: a lit table, on the light side */
    else return false;
    float a = 1 - cover;
    acc.r += under.r * a, acc.g += under.g * a, acc.b += under.b * a;
  }
  *out = (cw_color){ acc.r, acc.g, acc.b, 1 };
  return true;
}

cw_color bk_ink_here(cw_color c, cw_vec2 at) {
  cw_color g;
  if (!F.track) return c;
  cw_vec2 p = xf_pt(at.x, at.y);
  if (!ground_at(p.x, p.y, &g)) return c;
  return bk_ink_on(c, g, HUD.n ? HUD.pal : NULL, HUD.n ? HUD.n : 0);
}

static void face_text(float x, float y, float w, float h, float em, cw_color c, cw_color o, float ow, const char *s, const char *file,
                      int line) {
  if (!F.open || !s || !*s || w <= 0 || h <= 0 || c.a < 0.6f) return;
  int slot = face_slot(F.target);
  if (slot < 0) return;
  cw_vec2 p = xf_pt(x + w * 0.5f, y + h * 0.5f);
  cw_color g;
  if (!ground_at(p.x, p.y, &g)) {
    F.per[slot].unknown++;
    return;
  }
  F.per[slot].judged++;
  if (o.a >= 0.6f && ow >= BK_OUTLINE_MIN) g = bk_over(o, g);
  float ratio = bk_contrast(c, g), need = BK_TEXT_CONTRAST; /* a face is small on the table: the body floor always */
  (void)em;
  if (ratio >= need || F.nfail == FACE_FAILS) return;
  face_fail *e = &F.fails[F.nfail++];
  e->target = F.target, e->ratio = ratio, e->need = need, e->fg = c, e->bg = g;
  int k = 0;
  for (; s[k] && k < 32; k++) e->t[k] = s[k];
  while (k > 0 && ((unsigned char)e->t[k - 1] & 0xc0) == 0x80) k--;
  if (k > 0 && ((unsigned char)e->t[k - 1] & 0x80)) k--;
  e->t[k] = 0;
  const char *b = file ? strrchr(file, '/') : NULL;
  snprintf(e->at, sizeof e->at, "%s:%d", b ? b + 1 : file ? file : "?", line);
}

static void face_begin(const cw_r2d_pass_desc *d) {
  face_reg();
  F.open = true, F.target = d->target.id, F.nf = 0, F.cleared = d->clear, F.clear = d->clear_color;
  /* a repaint: the target's old findings go */
  int w = 0;
  for (int i = 0; i < F.nfail; i++) if (F.fails[i].target != F.target) F.fails[w++] = F.fails[i];
  F.nfail = w;
  int slot = face_slot(F.target);
  if (slot >= 0) F.per[slot].judged = F.per[slot].unknown = 0;
}

/* the rules card (bk_rules.h) while it opens or closes: each fill or stroke takes the card's alpha for what it is (the
 * dim, the panel, the contents), and the dim is drawn without the card's moving transform */
static cw_rect pts_bounds(const cw_vec2 *p, int n) {
  if (!p || n <= 0) return (cw_rect){ 0, 0, 0, 0 };
  float x0 = p[0].x, y0 = p[0].y, x1 = x0, y1 = y0;
  for (int i = 1; i < n; i++) x0 = fminf(x0, p[i].x), x1 = fmaxf(x1, p[i].x), y0 = fminf(y0, p[i].y), y1 = fmaxf(y1, p[i].y);
  return (cw_rect){ x0, y0, x1 - x0, y1 - y0 };
}
#define RULES_IN(bounds, col)                                    \
  bool rules_dim_ = false;                                       \
  if (bk__rules_drawing) (col).a *= bk__rules_shape((bounds), &rules_dim_); \
  if (rules_dim_) bk__rules_untransformed(true)
#define RULES_OUT() \
  if (rules_dim_) bk__rules_untransformed(false)

void bk__audit_rect(cw_rect r, cw_color c) {
  RULES_IN(r, c);
  if (F.track) add_fill((fill){ .kind = 0, .x0 = r.x, .y0 = r.y, .x1 = r.x + r.w, .y1 = r.y + r.h, .c = c });
  cw_r2d_rect(r, c);
  RULES_OUT();
}
void bk__audit_round_rect(cw_rect r, float radius, int segments, cw_color c) {
  RULES_IN(r, c);
  if (F.track) add_fill((fill){ .kind = 0, .x0 = r.x, .y0 = r.y, .x1 = r.x + r.w, .y1 = r.y + r.h, .c = c });
  cw_r2d_round_rect(r, radius, segments, c);
  RULES_OUT();
}
void bk__audit_circle(cw_vec2 center, float radius, int segments, cw_color c) {
  RULES_IN(((cw_rect){ center.x - radius, center.y - radius, 2 * radius, 2 * radius }), c);
  if (F.track)
    add_fill((fill){ .kind = 1, .x0 = center.x - radius, .y0 = center.y - radius, .x1 = center.x + radius, .y1 = center.y + radius,
                     .cx = center.x, .cy = center.y, .r = radius, .c = c });
  cw_r2d_circle(center, radius, segments, c);
  RULES_OUT();
}
void bk__audit_polygon(const cw_vec2 *pts, int n, cw_color c) {
  RULES_IN(pts_bounds(pts, n), c);
  if (F.track && pts && n > 2) {
    fill f = { .kind = n <= POLY_MAX ? 2 : 0, .x0 = pts[0].x, .y0 = pts[0].y, .x1 = pts[0].x, .y1 = pts[0].y, .c = c };
    for (int i = 0; i < n; i++) {
      f.x0 = fminf(f.x0, pts[i].x), f.x1 = fmaxf(f.x1, pts[i].x), f.y0 = fminf(f.y0, pts[i].y), f.y1 = fmaxf(f.y1, pts[i].y);
      if (i < POLY_MAX) f.p[i] = pts[i];
    }
    f.np = n <= POLY_MAX ? n : 0;
    add_fill(f);
  }
  cw_r2d_polygon(pts, n, c);
  RULES_OUT();
}
void bk__audit_sprite(const cw_sprite *s) {
  cw_sprite faded;
  bool rules_dim_ = false;
  if (bk__rules_drawing && s) {
    faded = *s;
    cw_vec2 sc = { s->scale.x == 0 && s->scale.y == 0 ? 1 : s->scale.x, s->scale.x == 0 && s->scale.y == 0 ? 1 : s->scale.y };
    float w = (s->size.x ? s->size.x : s->src.w) * sc.x, h = (s->size.y ? s->size.y : s->src.h) * sc.y;
    cw_rect b = { s->pos.x - w * s->pivot.x, s->pos.y - h * s->pivot.y, w, h };
    if (faded.color.r == 0 && faded.color.g == 0 && faded.color.b == 0 && faded.color.a == 0) faded.color = CW_WHITE;
    faded.color.a *= bk__rules_shape(b, &rules_dim_);
    if (faded.color.a <= 0) faded.color = (cw_color){ 0, 0, 0, 0.0001f }; /* (zero is white) */
    if (rules_dim_) bk__rules_untransformed(true);
    s = &faded;
  }
  if (F.track && s) {
    cw_vec2 sc = { s->scale.x == 0 && s->scale.y == 0 ? 1 : s->scale.x, s->scale.x == 0 && s->scale.y == 0 ? 1 : s->scale.y };
    float w = (s->size.x ? s->size.x : s->src.w) * sc.x, h = (s->size.y ? s->size.y : s->src.h) * sc.y;
    float x = s->pos.x - w * s->pivot.x, y = s->pos.y - h * s->pivot.y;
    cw_color c = s->color;
    if (c.r == 0 && c.g == 0 && c.b == 0 && c.a == 0) c = CW_WHITE;
    bool solid = CW_HANDLE_IS_NULL(s->texture) && s->rotation == 0;
    add_fill((fill){ .kind = solid ? 0 : 3, .x0 = fminf(x, x + w), .y0 = fminf(y, y + h), .x1 = fmaxf(x, x + w), .y1 = fmaxf(y, y + h), .c = c });
  }
  cw_r2d_sprite(s);
  RULES_OUT();
}
void bk__audit_quad(cw_texture tex, const cw_vec2 pos[4], const cw_vec2 uv[4], cw_color c) {
  RULES_IN(pts_bounds(pos, 4), c);
  if (F.track && pos) {
    fill f = { .kind = 3, .x0 = pos[0].x, .y0 = pos[0].y, .x1 = pos[0].x, .y1 = pos[0].y, .c = c };
    for (int i = 1; i < 4; i++) f.x0 = fminf(f.x0, pos[i].x), f.x1 = fmaxf(f.x1, pos[i].x), f.y0 = fminf(f.y0, pos[i].y), f.y1 = fmaxf(f.y1, pos[i].y);
    add_fill(f);
  }
  cw_r2d_quad(tex, pos, uv, c);
  RULES_OUT();
}
void bk__audit_rect_lines(cw_rect r, float width, cw_color c) {
  RULES_IN(r, c);
  cw_r2d_rect_lines(r, width, c);
  RULES_OUT();
}
void bk__audit_round_rect_lines(cw_rect r, float radius, float width, int segments, cw_color c) {
  RULES_IN(r, c);
  cw_r2d_round_rect_lines(r, radius, width, segments, c);
  RULES_OUT();
}
void bk__audit_line(cw_vec2 a, cw_vec2 b, float width, cw_color c) {
  cw_vec2 p[2] = { a, b };
  RULES_IN(pts_bounds(p, 2), c);
  cw_r2d_line(a, b, width, c);
  RULES_OUT();
}
void bk__audit_polyline(const cw_vec2 *pts, int n, float width, bool closed, cw_color c) {
  RULES_IN(pts_bounds(pts, n), c);
  cw_r2d_polyline(pts, n, width, closed, c);
  RULES_OUT();
}
void bk__audit_circle_lines(cw_vec2 center, float radius, float width, int segments, cw_color c) {
  RULES_IN(((cw_rect){ center.x - radius, center.y - radius, 2 * radius, 2 * radius }), c);
  cw_r2d_circle_lines(center, radius, width, segments, c);
  RULES_OUT();
}
void bk__audit_polygon_lines(const cw_vec2 *pts, int n, float width, cw_color c) {
  RULES_IN(pts_bounds(pts, n), c);
  cw_r2d_polygon_lines(pts, n, width, c);
  RULES_OUT();
}
void bk__audit_arc(cw_vec2 center, float r0, float r1, float a0, float a1, int segments, cw_color c) {
  RULES_IN(((cw_rect){ center.x - r1, center.y - r1, 2 * r1, 2 * r1 }), c);
  cw_r2d_arc(center, r0, r1, a0, a1, segments, c);
  RULES_OUT();
}
void bk__audit_fan(cw_vec2 center, const cw_vec2 *pts, int n, bool closed, cw_color c) {
  RULES_IN(pts_bounds(pts, n), c);
  cw_r2d_fan(center, pts, n, closed, c);
  RULES_OUT();
}

void bk__audit_begin(const cw_r2d_pass_desc *d) {
  reg();
  A.window = !d || CW_HANDLE_IS_NULL(d->target);
  A.has_xf = false;
  F.open = false;
  HUD.window = A.window;
  FILL_SERIAL = 0;
  F.track = true, F.nf = 0, F.cleared = d && d->clear, F.clear = d ? d->clear_color : (cw_color){ 0, 0, 0, 0 };
  if (!A.window) face_begin(d);
  if (A.window && on() && cw_frame_index() != A.frame) A.frame = cw_frame_index(), A.n = 0, A.dropped = 0;
  cw_r2d_begin(d);
  bk__rules_pass(A.window);
}

/* texts of this pass with a fill (alpha 0.5 and up) submitted after them over their middle: covered */
static void mark_covered(void) {
  for (int i = 0; i < A.n; i++) {
    audit_text *e = &A.list[i];
    if (e->covered || e->serial < 0) continue;
    for (int k = 0; k < F.nf; k++)
      if (F.fills[k].serial >= e->serial && F.fills[k].c.a >= 0.5f && inside(&F.fills[k], e->cx, e->cy)) { e->covered = true; break; }
    e->serial = -1; /* judged against this pass's fills only */
  }
}

void bk__audit_end(void) {
  if (A.window && A.on) mark_covered();
  cw_r2d_end();
  if (A.window && A.on) publish();
  if (F.open) face_publish(), F.open = false;
  F.track = false;
  A.window = false;
}

void bk__audit_set_transform(const cw_xform2d *m) {
  A.has_xf = m != NULL;
  if (m) A.xf = *m;
  cw_r2d_set_transform(m);
}
bool bk__audit_transform(cw_xform2d *out) {
  if (A.has_xf && out) *out = A.xf;
  return A.has_xf;
}
void bk__audit_raw_transform(const cw_xform2d *m) { cw_r2d_set_transform(m); }

cw_text_metrics bk__audit_text(const char *file, int line, cw_font f, const char *s, cw_vec2 p, const cw_text_style *st) {
#if !defined(NDEBUG) && !defined(CW_TEXT_NO_CALLER)
  cw__text_caller(file, line);
#endif
  /* the rule, kept for every text (bk_contrast.h): its colour made readable on its own outline, or on what this pass
   * painted under it (and the table the HUD declared under see-through panels); a colour that reads is unchanged */
  cw_text_style faded;
  if (bk__rules_drawing && st) { /* a moving rules card's words: they join once it is mostly open */
    float k = bk__rules_text_alpha();
    faded = *st;
    if (faded.color.r == 0 && faded.color.g == 0 && faded.color.b == 0 && faded.color.a == 0) faded.color = CW_WHITE;
    if (faded.outline_width > 0 && faded.outline_color.r == 0 && faded.outline_color.g == 0 && faded.outline_color.b == 0 &&
        faded.outline_color.a == 0)
      faded.outline_color = (cw_color){ 0, 0, 0, 1 };
    faded.color.a *= k, faded.outline_color.a *= k, faded.shadow_color.a *= k;
    if (faded.color.a <= 0 || (!faded.fixed_size && !bk__rules_text_fits(faded.size))) return cw_font_measure(f, s, st); /* nothing to draw yet */
    st = &faded;
  }
  cw_text_style fixed;
  if (st && s && *s && st->color.a > 0 && !bk__audit_transient) { /* (a kit popup inks itself) */
    fixed = *st;
    float alpha = fixed.color.a; /* a fade keeps its alpha: only the colour changes (a dimmed text is the game's to fix) */
    cw_color o = fixed.outline_color;
    if (fixed.outline_width > 0 && o.r == 0 && o.g == 0 && o.b == 0 && o.a == 0) o = (cw_color){ 0, 0, 0, 1 }; /* the default: black */
    if (fixed.outline_width >= fixed.size * BK_OUTLINE_MIN && o.a >= 0.6f) {
      o.a = 1;
      fixed.color = bk_ink_on(fixed.color, o, HUD.n ? HUD.pal : NULL, HUD.n);
    } else if (F.track) {
      cw_text_metrics mm = cw_font_measure(f, s, st);
      float w = fixed.wrap_width > 0 && fixed.align != CW_ALIGN_LEFT ? fixed.wrap_width : mm.width;
      cw_vec2 mid = xf_pt(p.x + w * 0.5f, p.y + mm.height * 0.5f);
      cw_color g;
      if (ground_at(mid.x, mid.y, &g)) {
        fixed.color = bk_ink_on(fixed.color, g, HUD.n ? HUD.pal : NULL, HUD.n);
        /* a mid-tone ground (a red chip) that neither dark nor light letters clear: give them an outline */
        if (bk_contrast(fixed.color, g) < BK_TEXT_CONTRAST + 0.3f) bk_text_outline(&fixed);
      } else if (!F.open) {
        /* straight on the 3D table, or on painted art: an outline of its own to read against */
        bk_text_outline(&fixed);
      }
    }
    fixed.color.a = alpha;
    st = &fixed;
  }
  cw_text_metrics m = cw_r2d_text(f, s, p, st);
  if (A.window && A.on) {
    cw_text_style z = { 0 };
    const cw_text_style *t = st ? st : &z;
    cw_color c = t->color;
    if (c.r == 0 && c.g == 0 && c.b == 0 && c.a == 0) c = CW_WHITE;
    cw_color o = { 0, 0, 0, 0 };
    float ow = 0, em = t->size > 0 ? cw_text_drawn_size(f, t->size) : m.line_height;
    if (t->outline_width > 0) {
      o = t->outline_color;
      if (o.r == 0 && o.g == 0 && o.b == 0 && o.a == 0) o = (cw_color){ 0, 0, 0, 1 };
      ow = t->size > 0 ? t->outline_width / t->size : 0;
    }
    float w = m.width;
    if (t->wrap_width > 0 && t->align != CW_ALIGN_LEFT) w = fmaxf(w, t->wrap_width);
    note(p.x, p.y, w, m.height, em, c, o, ow, false, s, file, line);
  }
  if (F.open) {
    cw_text_style z = { 0 };
    const cw_text_style *t = st ? st : &z;
    cw_color c = t->color, o = { 0, 0, 0, 0 };
    if (c.r == 0 && c.g == 0 && c.b == 0 && c.a == 0) c = CW_WHITE;
    float ow = 0;
    if (t->outline_width > 0) {
      o = t->outline_color;
      if (o.r == 0 && o.g == 0 && o.b == 0 && o.a == 0) o = (cw_color){ 0, 0, 0, 1 };
      ow = t->size > 0 ? t->outline_width / t->size : 0;
    }
    float w = m.width;
    if (t->wrap_width > 0 && t->align != CW_ALIGN_LEFT) w = fmaxf(w, t->wrap_width);
    face_text(p.x, p.y, w, m.height, t->size, c, o, ow, s, file, line);
  }
  return m;
}

cw_vec2 bk__audit_prompt_text(const char *file, int line, cw_font f, const char *text, int player, cw_vec2 pos, float size,
                              cw_color color, cw_text_align align) {
  bk__rules_prompt(f, text, player, pos, size, color, align); /* a rules glyph outside the card: where the card grows from */
  if (bk__rules_drawing) {
    if (color.r == 0 && color.g == 0 && color.b == 0 && color.a == 0) color = CW_WHITE; /* (zero is white) */
    color.a *= bk__rules_text_alpha();
    if (color.a <= 0 || !bk__rules_text_fits(size)) return cw_prompt_text_size(f, text, player, size);
  }
  /* prompt words have the engine's dark outline: readable on it */
  if (color.a > 0) {
    float alpha = color.a;
    color = bk_ink_on(color, (cw_color){ 0.03f, 0.03f, 0.03f, 1 }, HUD.n ? HUD.pal : NULL, HUD.n);
    color.a = alpha;
  }
  cw_vec2 b = cw_prompt_text(f, text, player, pos, size, color, align);
  if (A.window && A.on) {
    float x = align == CW_ALIGN_CENTER ? pos.x - b.x * 0.5f : align == CW_ALIGN_RIGHT ? pos.x - b.x : pos.x;
    /* the engine gives prompt words a dark outline of its own */
    note(x, pos.y, b.x, b.y, cw_text_drawn_size(f, size), color, (cw_color){ 0.03f, 0.03f, 0.03f, 0.85f }, 0.1f, true, text, file, line);
  }
  return b;
}
