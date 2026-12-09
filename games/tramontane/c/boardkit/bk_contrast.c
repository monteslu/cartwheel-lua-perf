/* boardkit: readable text colours (bk_contrast.h). */
#include "bk_contrast.h"

#include <math.h>

#include "bk_shell.h"

static float clamp01(float v) { return v < 0 ? 0 : v > 1 ? 1 : v; }
static float lin(float v) { v = clamp01(v); return v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f); }
static float enc(float v) { v = clamp01(v); return v <= 0.0031308f ? v * 12.92f : 1.055f * powf(v, 1 / 2.4f) - 0.055f; }

float bk_luminance(cw_color c) { return 0.2126f * lin(c.r) + 0.7152f * lin(c.g) + 0.0722f * lin(c.b); }

cw_color bk_over(cw_color top, cw_color under) {
  float a = clamp01(top.a);
  return (cw_color){ top.r * a + under.r * (1 - a), top.g * a + under.g * (1 - a), top.b * a + under.b * (1 - a), 1 };
}

static float ratio_l(float la, float lb) { return la > lb ? (la + 0.05f) / (lb + 0.05f) : (lb + 0.05f) / (la + 0.05f); }

float bk_contrast(cw_color fg, cw_color bg) {
  bg.a = 1;
  return ratio_l(bk_luminance(bk_over(fg, bg)), bk_luminance(bg));
}

static cw_color mix(cw_color c, float t, float to) {
  return (cw_color){ c.r + (to - c.r) * t, c.g + (to - c.g) * t, c.b + (to - c.b) * t, c.a };
}

cw_color bk_readable_ratio(cw_color c, cw_color bg, float ratio) {
  bg.a = 1;
  if (bk_contrast(c, bg) >= ratio) return c;
  /* the way with more room: white on a dark ground, black on a light one */
  float lb = bk_luminance(bg), to = ratio_l(1, lb) >= ratio_l(0, lb) ? 1.0f : 0.0f;
  cw_color end = mix(c, 1, to);
  if (bk_contrast(end, bg) < ratio) {
    /* dimmed text that even white or black cannot carry at its alpha: as dim as the rule allows, no dimmer */
    if (end.a >= 1) return end;
    float lo = end.a, hi = 1;
    cw_color e = end;
    e.a = 1;
    if (bk_contrast(e, bg) < ratio) return e;
    for (int i = 0; i < 20; i++) {
      e.a = (lo + hi) * 0.5f;
      if (bk_contrast(e, bg) >= ratio) hi = e.a;
      else lo = e.a;
    }
    e.a = hi;
    return e;
  }
  float lo = 0, hi = 1;
  for (int i = 0; i < 24; i++) {
    float m = (lo + hi) * 0.5f;
    if (bk_contrast(mix(c, m, to), bg) >= ratio) hi = m;
    else lo = m;
  }
  return mix(c, hi, to);
}

cw_color bk_readable(cw_color c, cw_color bg) { return bk_readable_ratio(c, bg, BK_READABLE_AIM); }

void bk_readable_set(const cw_color *in, int n, cw_color bg, cw_color *out) {
  if (n < 0 || n > 8) n = n < 0 ? 0 : 8;
  bg.a = 1;
  float lb = bk_luminance(bg), to = ratio_l(1, lb) >= ratio_l(0, lb) ? 1.0f : 0.0f;
  for (int i = 0; i < n; i++) out[i] = bk_readable(in[i], bg);
  for (int step = 0; step < 400 && n > 1; step++) {
    int a = 0, b = 0;
    if (bk_cvd_min_distance(out, n, NULL, &a, &b) >= BK_INKS_APART) break;
    /* move the one already nearer the end (lighter on a dark ground) further, away from the other */
    float la = bk_luminance(out[a]), lbb = bk_luminance(out[b]);
    int m = (to > 0.5f) == (la >= lbb) ? a : b;
    cw_color next = mix(out[m], 0.04f, to);
    if (fabsf(next.r - out[m].r) + fabsf(next.g - out[m].g) + fabsf(next.b - out[m].b) < 1e-4f) break; /* at white or black */
    out[m] = next;
  }
}

typedef struct { cw_color in[8], bg, out[8]; int n; } ink_memo;
static ink_memo MEMO[8];
static int memo_next;

static bool same(cw_color a, cw_color b) { return a.r == b.r && a.g == b.g && a.b == b.b && a.a == b.a; }

cw_color bk_palette_ink(const cw_color *palette, int n, int i, cw_color bg) {
  if (n < 1 || n > 8 || i < 0 || i >= n) return bk_readable(palette[i], bg);
  for (int k = 0; k < 8; k++) {
    ink_memo *m = &MEMO[k];
    if (m->n != n || !same(m->bg, bg)) continue;
    bool hit = true;
    for (int j = 0; j < n && hit; j++) hit = same(m->in[j], palette[j]);
    if (hit) return m->out[i];
  }
  ink_memo *m = &MEMO[memo_next];
  memo_next = (memo_next + 1) % 8;
  m->n = n, m->bg = bg;
  for (int j = 0; j < n; j++) m->in[j] = palette[j];
  bk_readable_set(m->in, n, bg, m->out);
  return m->out[i];
}

cw_color bk_seat_ink(int seat, cw_color bg) {
  cw_color pal[4];
  for (int s = 0; s < 4; s++) pal[s] = bk_seat_color(s);
  return bk_palette_ink(pal, 4, ((seat % 4) + 4) % 4, bg);
}

void bk_text_outline(cw_text_style *st) {
  cw_color c = st->color;
  if (c.r == 0 && c.g == 0 && c.b == 0 && c.a == 0) c = CW_WHITE;
  if (st->outline_width <= 0 || st->outline_color.a <= 0) {
    bool light = bk_luminance(c) >= 0.18f;
    st->outline_width = st->size * BK_OUTLINE_TABLE;
    st->outline_color = light ? (cw_color){ 0.04f, 0.035f, 0.03f, 0.9f } : (cw_color){ 0.97f, 0.95f, 0.9f, 0.9f };
  }
  cw_color o = st->outline_color;
  o.a = 1;
  st->color = bk_readable(c, o);
}

cw_color bk_ink_on(cw_color c, cw_color ground, const cw_color *palette, int n) {
  cw_color kit[4];
  if (!palette) {
    for (int s = 0; s < 4; s++) kit[s] = bk_seat_color(s);
    palette = kit, n = 4;
  }
  for (int i = 0; i < n && i < 8; i++)
    if (fabsf(palette[i].r - c.r) < 1e-3f && fabsf(palette[i].g - c.g) < 1e-3f && fabsf(palette[i].b - c.b) < 1e-3f) {
      cw_color pal[8];
      for (int j = 0; j < n && j < 8; j++) pal[j] = palette[j], pal[j].a = 1;
      cw_color k = bk_palette_ink(pal, n < 8 ? n : 8, i, ground);
      if (c.a < 1) k = bk_readable((cw_color){ k.r, k.g, k.b, c.a }, ground); /* a dimmed seat line still reads */
      return k;
    }
  return bk_readable(c, ground);
}

/* Machado, Oliveira and Fernandes (2009), severity 1, on linear RGB */
static const float CVD[3][9] = {
  { 0.152286f, 1.052583f, -0.204868f, 0.114503f, 0.786281f, 0.099216f, -0.003882f, -0.048116f, 1.051998f },
  { 0.367322f, 0.860646f, -0.227968f, 0.280085f, 0.672501f, 0.047413f, -0.011820f, 0.042940f, 0.968881f },
  { 1.255528f, -0.076749f, -0.178779f, -0.078411f, 0.930809f, 0.147602f, 0.004733f, 0.691367f, 0.303900f },
};

cw_color bk_cvd(cw_color c, int kind) {
  if (kind < 0 || kind > 2) return c;
  const float *m = CVD[kind];
  float r = lin(c.r), g = lin(c.g), b = lin(c.b);
  return (cw_color){ enc(m[0] * r + m[1] * g + m[2] * b), enc(m[3] * r + m[4] * g + m[5] * b), enc(m[6] * r + m[7] * g + m[8] * b), c.a };
}

static void lab(cw_color c, float *L, float *A, float *B) {
  float r = lin(c.r), g = lin(c.g), b = lin(c.b);
  float x = (0.4124f * r + 0.3576f * g + 0.1805f * b) / 0.95047f, y = 0.2126f * r + 0.7152f * g + 0.0722f * b,
        z = (0.0193f * r + 0.1192f * g + 0.9505f * b) / 1.08883f;
#define F(t) ((t) > 0.008856f ? cbrtf(t) : 7.787f * (t) + 16.0f / 116.0f)
  float fx = F(x), fy = F(y), fz = F(z);
#undef F
  *L = 116 * fy - 16, *A = 500 * (fx - fy), *B = 200 * (fy - fz);
}

float bk_delta_e(cw_color a, cw_color b) {
  float l1, a1, b1, l2, a2, b2;
  lab(a, &l1, &a1, &b1), lab(b, &l2, &a2, &b2);
  return sqrtf((l1 - l2) * (l1 - l2) + (a1 - a2) * (a1 - a2) + (b1 - b2) * (b1 - b2));
}

float bk_cvd_min_distance(const cw_color *c, int n, int *kind, int *pa, int *pb) {
  float best = 1e9f;
  for (int k = -1; k <= 2; k++)
    for (int i = 0; i < n; i++)
      for (int j = i + 1; j < n; j++) {
        float d = bk_delta_e(bk_cvd(c[i], k), bk_cvd(c[j], k));
        if (d < best) {
          best = d;
          if (kind) *kind = k;
          if (pa) *pa = i;
          if (pb) *pb = j;
        }
      }
  return best;
}
