/* Tramontane's sound, made in code at load (no audio files): wood, canvas, wind and a ship's bell on a chart table.
 *   move     a small wooden tick as the cursor hops
 *   pick     a soft bell note (a wind, a ship or a square chosen)
 *   back     a soft note falling a step (a pick stepped back)
 *   confirm  two bell notes rising a fourth (a move made)
 *   sail     a breath of wind as a ship sets out
 *   land     a hollow wooden knock as a ship comes to its square
 *   capture  a low thump and two notes rising as a ship is taken
 *   card     a soft paper slide as the winds change hands
 *   turn     two strokes of a ship's bell as the turn comes round
 *   end      a rising arpeggio and a held chord (the game ends)
 * Every sound starts with a short attack (no click), is normalised to a modest peak, and plays on the shell's
 * effects bus. TRAMONTANE_TEST_MUTE=1 (a test switch) plays nothing: the sound check's control. */
#include "sound.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "cartwheel/audio.h"
#include "cartwheel/base.h"
#include "cartwheel/debug.h"
#include "cartwheel/shell.h"

#define RATE 44100
#define TAU 6.2831853f

static cw_sound snd[TS_COUNT];
static float *buf;
static int buf_n;
static uint32_t rng = 0x5eed;
static int32_t kinds, plays;
static struct { int s; float vol, pitch, t; } later[16];

static float nz(void) { rng = rng * 1664525u + 1013904223u; return (float)(rng >> 8) / 8388608.0f - 1.0f; }

/* partials of a struck glass or bell: frequency ratio, level, decay (1/s) */
typedef struct { float ratio, amp, decay; } partial;
static const partial WOOD[] = {{1, 1, 8}, {2.57f, 0.3f, 20}, {4.6f, 0.1f, 40}};
static const partial BELL[] = {{1, 1, 2.6f}, {2.0f, 0.4f, 3.6f}, {2.76f, 0.22f, 5.5f}, {5.4f, 0.08f, 9}};

static void begin(float secs) {
  buf_n = (int)(secs * RATE);
  memset(buf, 0, sizeof(float) * (size_t)buf_n);
}

/* one struck note at `at` seconds: its partials over f0, a `attack`-second rise */
static void strike(float at, float f0, const partial *p, int np, float gain, float attack, float decay_k) {
  int i0 = (int)(at * RATE);
  for (int i = i0; i < buf_n; i++) {
    float t = (float)(i - i0) / RATE, e = t < attack ? t / attack : 1, v = 0;
    for (int k = 0; k < np; k++) v += sinf(TAU * f0 * p[k].ratio * t) * p[k].amp * expf(-t * p[k].decay * decay_k);
    buf[i] += v * e * gain;
  }
}

/* soft noise through two one-pole low-passes (k: lower is darker), swelling over `rise` and dying at `decay` */
static void brush(float at, float len, float k, float gain, float rise, float decay) {
  int i0 = (int)(at * RATE), i1 = (int)((at + len) * RATE);
  float lp = 0, lp2 = 0, hp = 0;
  for (int i = i0; i < i1 && i < buf_n; i++) {
    float t = (float)(i - i0) / RATE;
    lp += (nz() - lp) * k, lp2 += (lp - lp2) * k;
    float v = lp2 - hp;
    hp += (lp2 - hp) * 0.01f; /* a gentle high-pass: no rumble */
    float e = t < rise ? t / rise : expf(-(t - rise) * decay);
    buf[i] += v * e * gain;
  }
}

/* normalise to `peak`, fade the last 10 ms, and make it a sound */
static cw_sound finish(float peak) {
  float m = 0;
  for (int i = 0; i < buf_n; i++) m = fmaxf(m, fabsf(buf[i]));
  if (m <= 0) CW_FATAL("tramontane: a silent sound was made");
  float g = peak / m;
  int fade = RATE / 100;
  for (int i = 0; i < buf_n; i++) {
    buf[i] *= g;
    if (i >= buf_n - fade) buf[i] *= (float)(buf_n - 1 - i) / (float)fade;
  }
  cw_sound s = cw_sound_from_pcm(buf, buf_n, 1, RATE, &(cw_sound_desc){.max_voices = 4, .bus = cw_shell_sfx_bus()});
  if (!s.id) CW_FATAL("tramontane: a sound did not load");
  return s;
}

void ts_sound_init(void) {
  buf = malloc(sizeof(float) * RATE * 3);
  if (!buf) CW_FATAL("tramontane: no memory for the sounds");
  /* the cursor: a tiny wooden tick */
  begin(0.06f), strike(0, 1568, WOOD, 2, 1, 0.0015f, 3), brush(0, 0.012f, 0.3f, 0.25f, 0.001f, 300);
  snd[TS_MOVE] = finish(0.2f);
  /* pick: a soft bell note (G5) */
  begin(0.6f), strike(0, 783.99f, BELL, 4, 1, 0.003f, 2.2f);
  snd[TS_PICK] = finish(0.36f);
  /* back: D5 falling to C5, softer */
  begin(0.45f), strike(0, 587.33f, BELL, 3, 0.7f, 0.003f, 2.6f), strike(0.07f, 523.25f, BELL, 3, 0.8f, 0.003f, 2.6f);
  snd[TS_BACK] = finish(0.28f);
  /* confirm: D5 then G5 */
  begin(0.8f), strike(0, 587.33f, BELL, 4, 0.8f, 0.003f, 1.8f), strike(0.09f, 783.99f, BELL, 4, 1, 0.003f, 1.8f);
  snd[TS_CONFIRM] = finish(0.4f);
  /* sail: a breath of wind, dark noise swelling and dying away */
  begin(0.9f), brush(0, 0.9f, 0.03f, 1, 0.3f, 6);
  snd[TS_SAIL] = finish(0.28f);
  /* land: a hollow wooden knock */
  begin(0.25f), strike(0, 220, WOOD, 3, 1, 0.002f, 2), brush(0, 0.03f, 0.2f, 0.4f, 0.002f, 120);
  snd[TS_LAND] = finish(0.38f);
  /* capture: a low thump, then two notes rising a fifth (G4, D5) */
  begin(1.1f);
  for (int i = 0; i < buf_n; i++) { float t = (float)i / RATE; buf[i] += sinf(TAU * (110 - 40 * t) * t) * expf(-t * 9) * (t < 0.005f ? t / 0.005f : 1) * 1.2f; }
  brush(0, 0.35f, 0.05f, 0.9f, 0.01f, 10);
  strike(0.16f, 392, BELL, 4, 0.6f, 0.004f, 1.6f), strike(0.28f, 587.33f, BELL, 4, 0.7f, 0.004f, 1.6f);
  snd[TS_CAPTURE] = finish(0.45f);
  /* card: a soft paper slide */
  begin(0.3f), brush(0, 0.3f, 0.1f, 1, 0.07f, 14);
  snd[TS_CARD] = finish(0.2f);
  /* the turn: two strokes of a ship's bell (A5), slow attack */
  begin(1.6f), strike(0, 880, BELL, 4, 1, 0.008f, 1.2f), strike(0.32f, 880, BELL, 4, 0.85f, 0.008f, 1.2f);
  snd[TS_TURN] = finish(0.28f);
  /* the end: G4 B4 D5 G5 on the bell, then the chord held and fading */
  begin(2.8f);
  { const float f[4] = {392, 493.88f, 587.33f, 783.99f}; for (int k = 0; k < 4; k++) strike(0.18f * (float)k, f[k], BELL, 4, 0.7f, 0.006f, 0.6f); }
  snd[TS_END] = finish(0.45f);
  free(buf);
  buf = NULL;
}

void ts_sound_play(ts_sound s, float vol, float pitch) {
  const char *mute = cw_test_env("TRAMONTANE_TEST_MUTE"); /* read at every play: a switch arrives from frame 2 on */
  if ((mute && *mute) || s < 0 || s >= TS_COUNT || !snd[s].id) return;
  cw_audio_play(snd[s], &(cw_play_desc){.volume = vol > 0 ? vol : 1, .pitch = pitch > 0 ? pitch : 1, .bus = cw_shell_sfx_bus()});
  kinds |= 1 << s, plays++;
}

void ts_sound_later(ts_sound s, float vol, float pitch, float delay) {
  for (int k = 0; k < 16; k++)
    if (later[k].t <= 0) { later[k].s = s, later[k].vol = vol, later[k].pitch = pitch, later[k].t = delay > 0 ? delay : 1e-4f; return; }
  ts_sound_play(s, vol, pitch); /* a full queue plays it now rather than losing it */
}

void ts_sound_update(float dt) {
  for (int k = 0; k < 16; k++)
    if (later[k].t > 0 && (later[k].t -= dt) <= 0) later[k].t = 0, ts_sound_play(later[k].s, later[k].vol, later[k].pitch);
}

int32_t ts_sound_kinds(void) { return kinds; }
int32_t ts_sound_plays(void) { return plays; }
