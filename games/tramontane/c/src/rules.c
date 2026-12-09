/* Tramontane: the rules (rules.h). */
#include "rules.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ── the sixteen winds (our names; arrows as the holder sees them, forward +dy) ── */

static const tm_wind WINDS[TM_CARDS] = {
  { "Tramontane", 2, { { 0, 2 }, { 0, -1 } }, 1 },
  { "Sirocco", 4, { { -2, 1 }, { 2, 1 }, { -1, -1 }, { 1, -1 } }, 1 },
  { "Levant", 3, { { 2, 0 }, { 1, 1 }, { -1, -1 } }, 0 },
  { "Ponent", 3, { { -2, 0 }, { -1, 1 }, { 1, -1 } }, 1 },
  { "Squall", 3, { { 0, 1 }, { -2, 0 }, { 2, 0 } }, 0 },
  { "Trade Wind", 4, { { -1, 1 }, { 1, 1 }, { -1, 0 }, { 1, 0 } }, 0 },
  { "Gregale", 4, { { -1, 1 }, { -1, 0 }, { 1, 0 }, { 1, -1 } }, 0 },
  { "Libeccio", 4, { { 1, 1 }, { 1, 0 }, { -1, 0 }, { -1, -1 } }, 1 },
  { "Eddy", 4, { { -1, 1 }, { 1, 1 }, { -1, -1 }, { 1, -1 } }, 1 },
  { "Bora", 3, { { -1, 1 }, { 1, 1 }, { 0, -1 } }, 0 },
  { "Port Tack", 3, { { 0, 1 }, { -1, 0 }, { 0, -1 } }, 1 },
  { "Starboard Tack", 3, { { 0, 1 }, { 1, 0 }, { 0, -1 } }, 0 },
  { "Ebb", 3, { { 0, 1 }, { -1, -1 }, { 1, -1 } }, 1 },
  { "Zephyr", 4, { { 0, 1 }, { -1, 0 }, { 1, 0 }, { 0, -1 } }, 0 },
  { "Foehn", 3, { { -1, 2 }, { 1, 0 }, { 0, -1 } }, 1 },
  { "Chinook", 3, { { 1, 2 }, { -1, 0 }, { 0, -1 } }, 0 },
};

const tm_wind *tm_wind_def(int card) {
  if (card < 0 || card >= TM_CARDS) CW_FATAL("tramontane: no wind %d", card);
  return &WINDS[card];
}

int tm_target(int side, int card, int arrow, int from) {
  const tm_wind *w = &WINDS[card];
  int dx = w->d[arrow][0], dy = w->d[arrow][1];
  if (side) dx = -dx, dy = -dy;
  int x = from % TM_N + dx, y = from / TM_N + dy;
  if (x < 0 || x >= TM_N || y < 0 || y >= TM_N) return -1;
  return y * TM_N + x;
}

/* ── the position key ── */

static uint64_t mix64(uint64_t z) {
  z += 0x9e3779b97f4a7c15ull;
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ull;
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebull;
  return z ^ (z >> 31);
}
/* a fixed random number per (what, where): computed, never a table that could differ between hosts */
static uint64_t zob(int what, int where) { return mix64((uint64_t)what * 977u + (uint64_t)where * 31u + 12345u); }

static uint64_t compute_key(const tm_state *s) {
  uint64_t k = s->to_move ? 0x5bd1e9955bd1e995ull : 0;
  for (int i = 0; i < TM_CELLS; i++)
    if (s->cell[i]) k ^= zob(s->cell[i], i);
  for (int p = 0; p < 2; p++)
    for (int j = 0; j < 2; j++) k ^= zob(10 + p, s->hand[p][j]);
  k ^= zob(20, s->side);
  return k;
}

static int count_reps(const tm_state *s) {
  uint32_t now = s->hist[s->ply];
  int c = 0;
  for (int p = (int)s->ply; p >= (int)s->irrev; p -= 2)
    if (s->hist[p] == now) c++;
  return c;
}

/* ── setup ── */

void tm_clear(tm_state *s) { memset(s->cell, 0, sizeof s->cell); }
void tm_put(tm_state *s, int cell, int what) {
  if (cell < 0 || cell >= TM_CELLS) CW_FATAL("tramontane: no square %d", cell);
  s->cell[cell] = (uint8_t)what;
}

void tm_init(tm_state *s) {
  memset(s, 0, sizeof *s);
  for (int x = 0; x < TM_N; x++) {
    s->cell[x] = x == 2 ? TM_FLAG0 : TM_CUTTER0;
    s->cell[20 + x] = x == 2 ? TM_FLAG1 : TM_CUTTER1;
  }
  s->hand[0][0] = s->hand[0][1] = s->hand[1][0] = s->hand[1][1] = s->side = 0xff;
}

static void sort_hand(uint8_t h[2]) {
  if (h[0] > h[1]) {
    uint8_t t = h[0];
    h[0] = h[1], h[1] = t;
  }
}

void tm_refresh(tm_state *s) {
  s->key = compute_key(s);
  s->ply = 0;
  s->irrev = 0;
  memset(s->hist, 0, sizeof s->hist);
  s->hist[0] = (uint32_t)s->key;
  s->reps = 1;
  s->result = TM_ONGOING;
}

void tm_init_dealt(tm_state *s, int c00, int c01, int c10, int c11, int side) {
  tm_init(s);
  s->hand[0][0] = (uint8_t)c00, s->hand[0][1] = (uint8_t)c01, s->hand[1][0] = (uint8_t)c10, s->hand[1][1] = (uint8_t)c11;
  sort_hand(s->hand[0]), sort_hand(s->hand[1]);
  s->side = (uint8_t)side;
  s->dealt = 5;
  s->to_move = s->first = (uint8_t)WINDS[side].pennant;
  tm_refresh(s);
}

/* ── moves ── */

int tm_moves(const tm_state *s, tm_move *out, int cap) {
  if (tm_terminal(s)) return 0;
  int n = 0;
  if (tm_dealing(s)) CW_FATAL("tramontane: moves asked during the deal");
  int me = s->to_move;
  for (int j = 0; j < 2; j++) {
    int card = s->hand[me][j];
    for (int from = 0; from < TM_CELLS; from++) {
      if (tm_owner(s->cell[from]) != me) continue;
      for (int a = 0; a < WINDS[card].n; a++) {
        int to = tm_target(me, card, a, from);
        if (to < 0 || tm_owner(s->cell[to]) == me) continue;
        if (n >= cap) CW_FATAL("tramontane: more moves than %d", cap);
        out[n++] = bk_move_pack(TM_MOVE_SAIL, card, from, to, s->side, s->cell[to], s->irrev & 0xff, 0);
      }
    }
  }
  if (n == 0)
    for (int j = 0; j < 2; j++) {
      if (n >= cap) CW_FATAL("tramontane: no room for a pass");
      out[n++] = bk_move_pack(TM_MOVE_PASS, s->hand[me][j], 0xfe, 0xfe, s->side, 0, s->irrev & 0xff, 0);
    }
  return n;
}

bool tm_is_legal(const tm_state *s, tm_move m) {
  tm_move mv[TM_MAX_MOVES];
  int n = tm_moves(s, mv, TM_MAX_MOVES);
  for (int i = 0; i < n; i++)
    if (mv[i] == m) return true;
  return false;
}

int tm_flag_at(const tm_state *s, int side) {
  int f = side ? TM_FLAG1 : TM_FLAG0;
  for (int i = 0; i < TM_CELLS; i++)
    if (s->cell[i] == f) return i;
  return -1;
}

int tm_ships(const tm_state *s, int side) {
  int c = 0;
  for (int i = 0; i < TM_CELLS; i++) c += tm_owner(s->cell[i]) == side;
  return c;
}

static void deal_apply(tm_state *s, int card) {
  int d = s->dealt;
  if (d < 2) s->hand[0][d] = (uint8_t)card;
  else if (d < 4) s->hand[1][d - 2] = (uint8_t)card;
  else s->side = (uint8_t)card;
  s->dealt++;
  if (s->dealt == 2) sort_hand(s->hand[0]);
  if (s->dealt == 4) sort_hand(s->hand[1]);
  if (s->dealt == 5) {
    s->to_move = s->first = (uint8_t)WINDS[s->side].pennant;
    tm_refresh(s);
  }
}

static void deal_undo(tm_state *s, int card) {
  if (s->dealt == 5) {
    s->key = 0;
    s->hist[0] = 0;
    s->reps = 0;
    s->to_move = s->first = 0;
  }
  s->dealt--;
  int d = s->dealt;
  if (d < 2) {
    /* the hand was sorted after its second card: take the card out wherever it went */
    if (s->hand[0][0] == card && d == 1) s->hand[0][0] = s->hand[0][1];
    s->hand[0][d] = 0xff;
  } else if (d < 4) {
    if (s->hand[1][0] == card && d == 3) s->hand[1][0] = s->hand[1][1];
    s->hand[1][d - 2] = 0xff;
  } else {
    s->side = 0xff;
  }
}

void tm_apply(tm_state *s, tm_move m) {
  int kind = tm_move_kind(m);
  if (kind == TM_MOVE_DEAL) {
    deal_apply(s, tm_move_card(m));
    return;
  }
  int me = s->to_move, card = tm_move_card(m);
  if (kind == TM_MOVE_SAIL) {
    int from = tm_move_from(m), to = tm_move_to(m);
    int cap = s->cell[to], mover = s->cell[from];
    s->cell[to] = (uint8_t)mover;
    s->cell[from] = TM_EMPTY;
    if (tm_is_flag(cap)) s->result = me ? TM_WIN1 : TM_WIN0;
    else if (tm_is_flag(mover) && to == tm_harbour(me ^ 1)) s->result = me ? TM_WIN1 : TM_WIN0;
    if (cap) s->irrev = (uint16_t)(s->ply + 1);
  }
  /* the wind used waits at the side; the waiting one joins the hand */
  uint8_t *h = s->hand[me];
  if (h[0] == card) h[0] = s->side;
  else h[1] = s->side;
  sort_hand(h);
  s->side = (uint8_t)card;
  s->to_move ^= 1;
  s->ply++;
  s->key = compute_key(s);
  s->hist[s->ply] = (uint32_t)s->key;
  s->reps = (uint8_t)count_reps(s);
  if (s->result == TM_ONGOING && (s->reps >= 3 || s->ply >= TM_MAX_PLY)) s->result = TM_DRAW;
}

void tm_undo(tm_state *s, tm_move m) {
  int kind = tm_move_kind(m);
  if (kind == TM_MOVE_DEAL) {
    deal_undo(s, tm_move_card(m));
    return;
  }
  s->hist[s->ply] = 0;
  s->ply--;
  s->to_move ^= 1;
  int me = s->to_move, card = tm_move_card(m), took = tm_move_took(m);
  uint8_t *h = s->hand[me];
  if (h[0] == took) h[0] = (uint8_t)card;
  else h[1] = (uint8_t)card;
  sort_hand(h);
  s->side = (uint8_t)took;
  if (kind == TM_MOVE_SAIL) {
    int from = tm_move_from(m), to = tm_move_to(m);
    s->cell[from] = s->cell[to];
    s->cell[to] = (uint8_t)tm_move_captured(m);
  }
  s->irrev = (uint16_t)bk_move_field(m, 6);
  s->result = TM_ONGOING;
  s->key = compute_key(s);
  s->reps = (uint8_t)count_reps(s);
}

int tm_end_reason(const tm_state *s) {
  if (s->result == TM_ONGOING) return 0;
  if (s->result == TM_DRAW) return s->reps >= 3 ? 3 : 4;
  int loser = s->result == TM_WIN0 ? 1 : 0;
  return tm_flag_at(s, loser) < 0 ? 1 : 2;
}

/* ── the evaluation ── */

/* the squares side `p` attacks with its two winds (bit per square), and how many sails it has */
static uint32_t attacks(const tm_state *s, int p, int *count) {
  uint32_t bits = 0;
  int c = 0;
  for (int j = 0; j < 2; j++) {
    int card = s->hand[p][j];
    for (int from = 0; from < TM_CELLS; from++) {
      if (tm_owner(s->cell[from]) != p) continue;
      for (int a = 0; a < WINDS[card].n; a++) {
        int to = tm_target(p, card, a, from);
        if (to < 0 || tm_owner(s->cell[to]) == p) continue;
        bits |= 1u << to;
        c++;
      }
    }
  }
  if (count) *count = c;
  return bits;
}

/* can the flagship of p reach the other harbour with one of its winds right now */
static bool harbour_threat(const tm_state *s, int p) {
  int f = tm_flag_at(s, p), h = tm_harbour(p ^ 1);
  if (f < 0 || tm_owner(s->cell[h]) == p) return false;
  for (int j = 0; j < 2; j++)
    for (int a = 0; a < WINDS[s->hand[p][j]].n; a++)
      if (tm_target(p, s->hand[p][j], a, f) == h) return true;
  return false;
}

void tm_evaluate(const tm_state *s, float score[2]) {
  if (s->result != TM_ONGOING) {
    float w = TM_WIN - (float)s->ply;
    if (s->result == TM_DRAW) score[0] = score[1] = 0;
    else if (s->result == TM_WIN0) score[0] = w, score[1] = -w;
    else score[0] = -w, score[1] = w;
    return;
  }
  float v[2] = { 0, 0 };
  int mob[2];
  uint32_t att[2] = { attacks(s, 0, &mob[0]), attacks(s, 1, &mob[1]) };
  int me = s->to_move, them = me ^ 1;
  for (int p = 0; p < 2; p++) {
    v[p] += 3.0f * (float)mob[p];
    for (int i = 0; i < TM_CELLS; i++) {
      int c = s->cell[i];
      if (tm_owner(c) != p) continue;
      int x = i % TM_N, y = i / TM_N, fwd = p ? 4 - y : y;
      bool centre = x >= 1 && x <= 3 && y >= 1 && y <= 3;
      if (tm_is_flag(c)) {
        int h = tm_harbour(p ^ 1), hx = h % TM_N, hy = h / TM_N;
        int dist = abs(hx - x) + abs(hy - y);
        v[p] -= 5.0f * (float)dist;
        if (att[p ^ 1] & (1u << i)) v[p] -= p == me ? 45.0f : 0.0f; /* in danger with the move to answer it */
      } else {
        v[p] += 100.0f + 3.0f * (float)fwd + (centre ? 6.0f : 0.0f);
        /* a cutter the other side can sink, with nothing of ours covering the square */
        if ((att[p ^ 1] & (1u << i)) && !(att[p] & (1u << i))) v[p] -= p == me ? 12.0f : 40.0f;
      }
    }
  }
  /* the side to move wins at once when it can sink the flagship or reach the harbour */
  int tf = tm_flag_at(s, them);
  if ((tf >= 0 && (att[me] & (1u << tf))) || harbour_threat(s, me)) v[me] += 5000.0f;
  else if (harbour_threat(s, them)) v[them] += 120.0f; /* a threat that must be met */
  v[me] += 8.0f; /* tempo */
  score[0] = v[0] - v[1];
  score[1] = v[1] - v[0];
}

float tm_priority(const tm_state *s, tm_move m) {
  if (tm_move_kind(m) != TM_MOVE_SAIL) return 0;
  int cap = tm_move_captured(m), to = tm_move_to(m), from = tm_move_from(m), me = s->to_move;
  float v = 0;
  if (tm_is_flag(cap)) v += 1000;
  else if (cap) v += 100;
  if (tm_is_flag(s->cell[from]) && to == tm_harbour(me ^ 1)) v += 1000;
  int x = to % TM_N, y = to / TM_N;
  if (x >= 1 && x <= 3 && y >= 1 && y <= 3) v += 2;
  return v;
}

void tm_move_label(const tm_state *s, tm_move m, char *buf, size_t cap) {
  (void)s;
  int kind = tm_move_kind(m);
  if (kind == TM_MOVE_DEAL) snprintf(buf, cap, "deal %s", WINDS[tm_move_card(m)].name);
  else if (kind == TM_MOVE_PASS) snprintf(buf, cap, "pass %s", WINDS[tm_move_card(m)].name);
  else snprintf(buf, cap, "%s %d to %d%s", WINDS[tm_move_card(m)].name, tm_move_from(m), tm_move_to(m), tm_move_captured(m) ? " sinks" : "");
}

/* ── the kit's rules interface ── */

static int cb_moves(const void *st, bk_move *out, int cap, void *u) {
  (void)u;
  return tm_moves((const tm_state *)st, out, cap);
}
static void cb_apply(void *st, bk_move m, void *u) {
  (void)u;
  tm_apply((tm_state *)st, m);
}
static void cb_undo(void *st, bk_move m, void *u) {
  (void)u;
  tm_undo((tm_state *)st, m);
}
static int cb_turn(const void *st, void *u) {
  (void)u;
  const tm_state *s = st;
  return tm_dealing(s) ? BK_CHANCE : s->to_move;
}
static bool cb_terminal(const void *st, void *u) {
  (void)u;
  return tm_terminal((const tm_state *)st);
}
static void cb_evaluate(const void *st, float score[BK_MAX_SEATS], void *u) {
  (void)u;
  float sc[2];
  tm_evaluate((const tm_state *)st, sc);
  score[0] = sc[0], score[1] = sc[1];
}
static uint64_t cb_hash(const void *st, void *u) {
  (void)u;
  const tm_state *s = st;
  /* the key, with the deal progress and the history-dependent repetition count mixed in */
  return s->key ^ mix64((uint64_t)s->dealt * 131u + (uint64_t)s->reps * 7u + (tm_dealing(s) ? (uint64_t)s->hand[0][0] << 8 | (uint64_t)s->hand[0][1] << 16 |
                                                                                      (uint64_t)s->hand[1][0] << 24 | (uint64_t)s->hand[1][1] << 32 : 0));
}
static float cb_priority(const void *st, bk_move m, void *u) {
  (void)u;
  return tm_priority((const tm_state *)st, m);
}
static int cb_outcomes(const void *st, bk_move *out, uint32_t *weight, int cap, void *u) {
  (void)u;
  const tm_state *s = st;
  int n = 0;
  for (int c = 0; c < TM_CARDS; c++) {
    bool used = c == s->side || c == s->hand[0][0] || c == s->hand[0][1] || c == s->hand[1][0] || c == s->hand[1][1];
    if (used) continue;
    if (n >= cap) CW_FATAL("tramontane: deal outcomes over %d", cap);
    out[n] = bk_move_pack(TM_MOVE_DEAL, c, 0, 0, 0, 0, 0, 0);
    weight[n++] = 1;
  }
  return n;
}

const bk_game *tramontane_bk_game(void) {
  static const bk_game g = {
    .players = 2,
    .state_size = sizeof(tm_state),
    .moves = cb_moves,
    .apply = cb_apply,
    .undo = cb_undo,
    .turn = cb_turn,
    .terminal = cb_terminal,
    .evaluate = cb_evaluate,
    .hash = cb_hash,
    .priority = cb_priority,
    .outcomes = cb_outcomes,
  };
  return &g;
}

void tramontane_level_options(int level, cw_search_options *o) {
  cw_search_level_options(level, CW_SEARCH_MINIMAX, o);
  static const int depth[3] = { 1, 3, 9 };
  static const float mistake[3] = { 0.40f, 0.12f, 0 };
  static const int64_t nodes[3] = { 2000, 30000, 1500000 };
  int l = level < 0 ? 0 : level > 2 ? 2 : level;
  o->max_depth = depth[l];
  o->mistake = mistake[l];
  o->mistake_spread = l == 0 ? 4 : 2;
  o->max_nodes = nodes[l];
  o->tt_entries = l == 2 ? 1 << 18 : 1 << 15;
}
