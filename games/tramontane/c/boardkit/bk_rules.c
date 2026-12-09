/* boardkit: the rules card grows out of the button hint that opens it (bk_rules.h). */
#include "bk_rules.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "bk_audit.h"
#include "cartwheel/debug.h"
#include "cartwheel/input.h"
#include "cartwheel/platform.h"
#include "cartwheel/prompt.h"
#include "cartwheel/shell.h"
#include "cartwheel/ui.h"

#define MAX_TOKENS 4
#define RECENT 3 /* frames: a glyph or a pause menu this recent counts */

bool bk__rules_drawing, bk__rules_inside;

static struct {
  bool reg;
  const char *tok[MAX_TOKENS];
  int ntok;
  /* the last rules glyph drawn outside the card, and when */
  cw_rect hint;
  uint64_t hint_frame;
  bool have_hint;
  uint64_t pause_frame;
  bool have_pause;
  /* the card */
  bool open;
  float t;
  uint64_t step_frame;
  cw_rect origin, card;
  int from, close_from, opens;
  bool origin_is_hint;
  bool card_given, card_found;
  /* while it moves */
  float panel_a, content_a, dim_k;
  cw_xform2d prev, anim;
  float scale; /* the moving card's smaller scale (1: none yet) */
  bool prev_has, xf_on;
  /* debug */
  int32_t f_from, f_opens;
  float f[20];
  float probe[24];
} R;

static const char *const DEFAULT_TOKENS[2] = { "how_to_play", "help" };

static void reg(void) {
  if (R.reg) return;
  R.reg = true;
  if (!R.ntok) bk_rules_tokens(NULL, 0);
  cw_debug_i32("bk.rules_from", &R.f_from);
  cw_debug_i32("bk.rules_opens", &R.f_opens);
  cw_debug_f32_array("bk.rules", R.f, 20);
  cw_debug_f32_array("bk.rules_probe", R.probe, 24);
}

void bk__rules_register(void) { reg(); }

void bk_rules_tokens(const char *const *names, int n) {
  if (!names || n <= 0) names = DEFAULT_TOKENS, n = 2;
  if (n > MAX_TOKENS) n = MAX_TOKENS;
  for (int i = 0; i < n; i++) R.tok[i] = names[i];
  R.ntok = n;
}

int bk_rules_last_from(void) { return R.from; }
bool bk_rules_whole(void) { return R.open && R.t >= 1; }

/* ── the curve ───────────────────────────────────────────────────────── */
static float clamp01(float x) { return x < 0 ? 0 : x > 1 ? 1 : x; }
static float smooth(float a, float b, float x) {
  float t = clamp01((x - a) / (b - a));
  return t * t * (3 - 2 * t);
}
float bk_rules_ease(float t) {
  t = clamp01(t);
  return t * t * (3 - 2 * t); /* eased in and out: it leaves the icon gently, speeds up, settles into place */
}
cw_rect bk_rules_rect_at(cw_rect o, cw_rect c, float t) {
  float e = bk_rules_ease(t);
  return (cw_rect){ o.x + (c.x - o.x) * e, o.y + (c.y - o.y) * e, o.w + (c.w - o.w) * e, o.h + (c.h - o.h) * e };
}
void bk_rules_alphas(float t, float *panel, float *content, float *dim) {
  t = clamp01(t);
  float e = bk_rules_ease(t);
  if (panel) *panel = smooth(0, 0.2f, t);        /* the panel fades in as it leaves the icon */
  if (content) *content = smooth(0.7f, 0.97f, e); /* the words join once it is mostly open */
  if (dim) *dim = smooth(0, 1, t);                 /* the dim swells and fades with the card */
}

/* ── where a glyph is ────────────────────────────────────────────────── */
bool bk_rules_glyph_rect_with(const char *text, const char *token, cw_vec2 pos, cw_text_align align, bk_rules_measure_fn measure,
                              bk_rules_measure_fn glyph, void *user, cw_rect *out) {
  if (!text || !token || !*token) return false;
  char mark[72];
  size_t tl = strlen(token);
  if (tl + 3 > sizeof mark) return false;
  mark[0] = '{';
  memcpy(mark + 1, token, tl);
  mark[tl + 1] = '}', mark[tl + 2] = 0;
  const char *at = NULL;
  for (const char *p = text; (p = strstr(p, mark)); p++) {
    /* a {{ before it is a literal brace, not markup */
    int braces = 0;
    for (const char *q = p - 1; q >= text && *q == '{'; q--) braces++;
    if (braces % 2 == 0) { at = p; break; }
  }
  if (!at) return false;
  const char *ls = at;
  int line = 0;
  while (ls > text && ls[-1] != '\n') ls--;
  for (const char *q = text; q < ls; q++) line += *q == '\n';
  const char *le = strchr(at, '\n');
  if (!le) le = at + strlen(at);
  size_t pl = (size_t)(at - ls), ll = (size_t)(le - ls);
  char buf[512];
  if (ll >= sizeof buf) return false;
  memcpy(buf, ls, ll);
  buf[ll] = 0;
  float line_w = measure(buf, user).x;
  buf[pl] = 0;
  float pre_w = pl ? measure(buf, user).x : 0;
  cw_vec2 tok = measure(mark, user); /* the glyph's item: its box with the pad either side, one line tall */
  cw_vec2 g = glyph(token, user);
  if (g.x <= 0 || g.y <= 0 || tok.x <= 0) return false;
  float x0 = align == CW_ALIGN_CENTER ? pos.x - line_w * 0.5f : align == CW_ALIGN_RIGHT ? pos.x - line_w : pos.x;
  float pad = (tok.x - g.x) * 0.5f, lineh = tok.y;
  *out = (cw_rect){ x0 + pre_w + pad, pos.y + (float)line * lineh + (lineh - g.y) * 0.5f, g.x, g.y };
  return true;
}

typedef struct { cw_font f; int player; float size; } measure_ctx;
static cw_vec2 real_measure(const char *text, void *user) {
  const measure_ctx *m = user;
  return cw_prompt_text_size(m->f, text, m->player, m->size);
}
static cw_vec2 real_glyph(const char *token, void *user) {
  const measure_ctx *m = user;
  char buf[72];
  size_t n = strlen(token);
  if (n >= sizeof buf) return (cw_vec2){ 0, 0 };
  memcpy(buf, token, n + 1);
  cw_action acts[4];
  int k = 0;
  for (char *t = buf, *e; t && k < 4; t = e ? e + 1 : NULL) {
    e = strchr(t, '|');
    if (e) *e = 0;
    cw_action a = cw_action_find(t);
    if (a < 0) return (cw_vec2){ 0, 0 };
    acts[k++] = a;
  }
  if (k == 3) return (cw_vec2){ 0, 0 };
  return cw_prompt_actions_size(acts, k, m->player, m->size);
}

bool bk_rules_glyph_rect(cw_font f, const char *text, const char *token, int player, cw_vec2 pos, float size, cw_text_align align,
                         cw_rect *out) {
  measure_ctx m = { f, player, size };
  return bk_rules_glyph_rect_with(text, token, pos, align, real_measure, real_glyph, &m, out);
}

/* a prompt line was drawn (bk_audit.c): a rules glyph in it outside the card is the hint */
void bk__rules_prompt(cw_font f, const char *text, int player, cw_vec2 pos, float size, cw_color color, cw_text_align align) {
  reg();
  if (bk__rules_inside || !text || color.a < 0.05f || !strchr(text, '{')) return;
  for (int i = 0; i < R.ntok; i++) {
    char mark[72];
    size_t tl = strlen(R.tok[i]);
    if (tl + 3 > sizeof mark) continue;
    mark[0] = '{';
    memcpy(mark + 1, R.tok[i], tl);
    mark[tl + 1] = '}', mark[tl + 2] = 0;
    if (!strstr(text, mark)) continue;
    cw_rect r;
    if (!bk_rules_glyph_rect(f, text, R.tok[i], player, pos, size, align, &r)) continue;
    R.hint = r, R.hint_frame = cw_frame_index(), R.have_hint = true;
    return;
  }
}

void bk__rules_pass(bool window) {
  if (!window) return;
  if (cw_shell_screen_now() == CW_SHELL_PAUSE) R.pause_frame = cw_frame_index(), R.have_pause = true;
}

void bk__rules_menu(void) { R.pause_frame = cw_frame_index(), R.have_pause = true; }

static bool recent(bool have, uint64_t at) { return have && at + RECENT >= cw_frame_index(); }

/* the source of an opening or a closing, and its rect */
static int pick(cw_rect *r, bool closing) {
  cw_vec2 sz = cw_r2d_canvas_size();
  bool hint = recent(R.have_hint, R.hint_frame) && !cw_test_env("BK_RULES_IGNORE_HINT");
  if (!closing && recent(R.have_pause, R.pause_frame)) {
    float s = sz.y * 0.04f;
    *r = (cw_rect){ sz.x * 0.5f - s * 2, sz.y * 0.5f - s * 0.5f, s * 4, s };
    return BK_RULES_FROM_MENU;
  }
  if (hint) { *r = R.hint; return BK_RULES_FROM_HINT; }
  if (closing) { *r = R.origin; return R.from; }
  float s = sz.y * 0.035f;
  *r = (cw_rect){ sz.x * 0.5f - s * 0.5f, sz.y * 0.93f - s * 0.5f, s, s };
  return BK_RULES_FROM_START;
}

/* ── the probe: prompt lines with the rules glyph, their rects published ─ */
static void probe(void) {
  const char *tok = NULL;
  for (int i = 0; i < R.ntok && !tok; i++)
    if (cw_action_find(R.tok[i]) >= 0) tok = R.tok[i];
  if (!tok) return;
  cw_vec2 sz = cw_r2d_canvas_size();
  float s = sz.y * 0.034f;
  cw_r2d_rect((cw_rect){ sz.x * 0.04f, sz.y * 0.04f, sz.x * 0.92f, sz.y * 0.5f }, cw_rgba(0, 0, 0, 1));
  cw_prompt_force_device(0, CW_PROMPT_PAD);
  cw_prompt_force_device(1, CW_PROMPT_PAD); /* games bind no keys: every host maps the keyboard to pad 0 */
  char a[160], b[160], c[160], d[200];
  snprintf(a, sizeof a, "a line       {%s}       how to play", tok);
  snprintf(b, sizeof b, "the rules are one press away:       {%s}       rules", tok);
  snprintf(c, sizeof c, "right aligned       {%s}       how to play", tok);
  snprintf(d, sizeof d, "a first line\nthe second       {%s}       here", tok);
  struct { const char *t; int player; cw_vec2 p; cw_text_align al; } L[4] = {
    { a, 0, { sz.x * 0.08f, sz.y * 0.08f }, CW_ALIGN_LEFT },
    { b, 1, { sz.x * 0.5f, sz.y * 0.18f }, CW_ALIGN_CENTER },
    { c, 0, { sz.x * 0.92f, sz.y * 0.28f }, CW_ALIGN_RIGHT },
    { d, 1, { sz.x * 0.3f, sz.y * 0.38f }, CW_ALIGN_CENTER },
  };
  for (int i = 0; i < 4; i++) {
    cw_prompt_text(cw_ui_font_sans(), L[i].t, L[i].player, L[i].p, s, cw_rgba(1, 1, 1, 1), L[i].al);
    cw_rect r = { 0, 0, 0, 0 };
    bk_rules_glyph_rect(cw_ui_font_sans(), L[i].t, tok, L[i].player, L[i].p, s, L[i].al, &r);
    R.probe[i * 4 + 0] = r.x, R.probe[i * 4 + 1] = r.y, R.probe[i * 4 + 2] = r.w, R.probe[i * 4 + 3] = r.h;
  }
  /* the naive rect (the control): the text before the token measured as plain words, markup and all */
  cw_text_style st = { .size = s };
  float pre = cw_font_measure(cw_ui_font_sans(), "a line       ", &st).width;
  R.probe[16] = L[0].p.x + pre, R.probe[17] = R.probe[1], R.probe[18] = R.probe[2], R.probe[19] = R.probe[3];
  R.probe[20] = sz.x, R.probe[21] = sz.y, R.probe[22] = 1, R.probe[23] = 0;
}

/* ── the card ────────────────────────────────────────────────────────── */
static void publish(void) {
  R.f_from = R.from, R.f_opens = R.opens;
  float *f = R.f;
  f[0] = (float)R.from, f[1] = R.t;
  f[2] = R.origin.x, f[3] = R.origin.y, f[4] = R.origin.w, f[5] = R.origin.h;
  f[6] = R.hint.x, f[7] = R.hint.y, f[8] = R.hint.w, f[9] = R.hint.h;
  f[10] = R.card.x, f[11] = R.card.y, f[12] = R.card.w, f[13] = R.card.h;
  f[14] = R.have_hint ? (float)(cw_frame_index() - R.hint_frame) : -1;
  f[15] = (float)R.close_from, f[16] = (float)R.opens, f[17] = (float)(R.hint_frame & 0xffff);
  f[18] = R.origin_is_hint ? 1.0f : 0.0f, f[19] = 0;
}

bool bk_rules_begin(bool open) {
  reg();
  uint64_t fr = cw_frame_index();
  const char *cyc = cw_test_env("BK_RULES_CYCLE");
  if (cyc && atoi(cyc) > 0) open = (fr / (uint64_t)atoi(cyc)) % 2 == 1;
  if (cw_test_env("BK_RULES_PROBE")) probe();
  if (open && !R.open) { /* opening: from the glyph that opened it, the pause menu, or the bottom middle */
    R.from = pick(&R.origin, false);
    R.origin_is_hint = R.from == BK_RULES_FROM_HINT;
    R.opens++;
    R.close_from = 0;
  } else if (!open && R.open) { /* closing: back into the glyph on screen, else where it came from */
    R.close_from = pick(&R.origin, true);
    R.origin_is_hint = R.close_from == BK_RULES_FROM_HINT;
  }
  R.open = open;
  if (fr != R.step_frame) { /* once a frame, on the frame clock every host answers alike */
    R.step_frame = fr;
    float dt = (float)cw_frame_dt();
    if (!(dt > 0)) dt = 0;
    if (dt > 0.1f) dt = 0.1f;
    R.t = clamp01(R.t + (open ? dt : -dt) / BK_RULES_SECONDS);
  }
  publish();
  bk__rules_drawing = false;
  if (R.t <= 0 && !open) return false;
  bk__rules_inside = true;
  if (R.t >= 1) return true; /* at rest: drawn as the game draws it */
  bk_rules_alphas(R.t, &R.panel_a, &R.content_a, &R.dim_k);
  R.card_given = R.card_found = false, R.xf_on = false, R.scale = 1;
  R.prev_has = bk__audit_transform(&R.prev);
  bk__rules_drawing = true;
  return true;
}

static void set_card(cw_rect c) {
  R.card = c;
  R.card_found = true;
  if (c.w <= 0 || c.h <= 0) return;
  cw_rect a = bk_rules_rect_at(R.origin, c, R.t);
  float sx = a.w / c.w, sy = a.h / c.h;
  R.scale = fminf(sx, sy);
  cw_xform2d m = { sx, 0, 0, sy, a.x - c.x * sx, a.y - c.y * sy };
  R.anim = R.prev_has ? cw_xform2d_mul(&R.prev, &m) : m;
  bk__audit_raw_transform(&R.anim);
  R.xf_on = true;
}

void bk_rules_card(cw_rect r) {
  if (!bk__rules_drawing) { R.card = r; return; }
  R.card_given = true;
  set_card(r);
}

static bool full_canvas(cw_rect b) {
  cw_vec2 sz = cw_r2d_canvas_size();
  return b.x <= 1 && b.y <= 1 && b.x + b.w >= sz.x - 1 && b.y + b.h >= sz.y - 1;
}
static bool same(cw_rect a, cw_rect b) {
  float e = cw_r2d_canvas_size().y * 0.025f; /* a shadow under it, an inset border: the panel too */
  return fabsf(a.x - b.x) <= e && fabsf(a.y - b.y) <= e && fabsf(a.w - b.w) <= e && fabsf(a.h - b.h) <= e;
}

float bk__rules_shape(cw_rect b, bool *dim) {
  *dim = false;
  if (!bk__rules_drawing) return 1;
  if (full_canvas(b)) { *dim = true; return R.dim_k; }
  if (!R.card_found) { set_card(b); return R.panel_a; }
  if (same(b, R.card)) return R.panel_a; /* the panel again (its outline, a second coat) */
  return R.content_a;
}
float bk__rules_text_alpha(void) { return bk__rules_drawing ? R.content_a : 1; }
/* words too small for the engine's floor (CW_TEXT_FLOOR_MIN of the canvas height) at the card's present scale wait
 * until it is big enough: the floor holds on every frame, mid-way too */
bool bk__rules_text_fits(float size) {
  if (!bk__rules_drawing || size <= 0) return true;
  return size * R.scale >= cw_r2d_canvas_size().y * CW_TEXT_FLOOR_MIN * 1.05f;
}

void bk__rules_untransformed(bool on) {
  if (!R.xf_on) return;
  if (on) bk__audit_raw_transform(R.prev_has ? &R.prev : NULL);
  else bk__audit_raw_transform(&R.anim);
}

void bk_rules_end(void) {
  if (bk__rules_drawing && R.xf_on) bk__audit_raw_transform(R.prev_has ? &R.prev : NULL);
  bk__rules_drawing = bk__rules_inside = false;
  R.xf_on = false;
}
