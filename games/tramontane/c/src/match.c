/* Tramontane: the match (match.h). */
#include "match.h"

#include <math.h>
#include <string.h>

#include "boardkit/bk_cpu.h"
#include "boardkit/bk_match.h"
#include "cartwheel/core.h"
#include "cartwheel/debug.h"

#define OVER_WAIT 60      /* ticks before a finished game takes a confirm */
#define AUTO_REMATCH 300  /* the self-playing build starts the next game after this many ticks */

/* outside the hashed match: the kit's sequencer holding the rules state (mirrored in tm_match.st) and the CPU seats */
static bk_match *g_bm;
static bk_cpu *g_cpu[2];
static cw_action g_act[A_COUNT];

void match_bind_actions(cw_action act[A_COUNT]) {
  static const char *const NAMES[A_COUNT] = { "left", "right", "up", "down", "confirm", "back", "next", "prev", "help", "point" };
  static const char *const BINDS[A_COUNT] = {
    "pad:left, axis:lx-@0.5",
    "pad:right, axis:lx+@0.5",
    "pad:up, axis:ly-@0.5",
    "pad:down, axis:ly+@0.5",
    "pad:south",
    "pad:east, mouse:right",
    "pad:rshoulder",
    "pad:lshoulder",
    "pad:north",
    "",
  };
  for (int a = 0; a < A_COUNT; a++) {
    act[a] = cw_action_add(NAMES[a], a == A_POINT ? 0.0f : 0.5f);
    if (BINDS[a][0]) cw_action_bind_text(act[a], BINDS[a]);
  }
}

/* ── layout ───────────────────────────────────────────────────────────── */

void match_cell_world(int cell, float *x, float *z) {
  int cx = cell % TM_N, cy = cell / TM_N;
  *x = ((float)cx - 2.0f) * TM_CELL_SIZE;
  *z = (2.0f - (float)cy) * TM_CELL_SIZE;
}

/* Crimson's winds on the left of the chart, Cobalt's on the right, one above the other; the waiting wind further
 * out, beside the fleet that takes it next */
void match_hand_world(int side, int slot, float *x, float *z) {
  *x = side == 0 ? -3.89f : 3.89f;
  *z = slot == 0 ? -1.24f : 1.24f;
}
void match_wait_world(int side, float *x, float *z) {
  *x = side == 0 ? -5.95f : 5.95f;
  *z = 0;
}

void match_card_world(const tm_state *s, int card, float *x, float *z, int *view_side) {
  for (int p = 0; p < 2; p++)
    for (int j = 0; j < 2; j++)
      if (s->hand[p][j] == card) {
        match_hand_world(p, j, x, z);
        *view_side = p;
        return;
      }
  if (s->side == card) {
    match_wait_world(s->to_move, x, z);
    *view_side = s->to_move;
    return;
  }
  /* out of play: stacked away under the table's edge (never drawn) */
  *x = 0, *z = -30, *view_side = 0;
}

/* ── seats ────────────────────────────────────────────────────────────── */

int match_seat_of_side(const tm_match *m, int side) {
  (void)m;
  return side;
}
bool match_cpu_turn(const tm_match *m) { return m->cpu[m->st.to_move] >= 0; }
static bool any_human(const tm_match *m) { return m->cpu[0] < 0 || m->cpu[1] < 0; }

float match_point_strength(int pick) { return (float)(pick + 1) / 512.0f; }
int match_point_pick(float strength) { return (int)floorf(strength * 512.0f + 0.5f) - 1; }

uint32_t match_hash(const tm_match *m) { return cw_hash32(m, sizeof *m, CW_HASH32_INIT); }

static bool cpu_next_press(const void *state, bk_move move, int seat, bk_press *out, void *user);

static void make_cpus(tm_match *m) {
  for (int side = 0; side < 2; side++) {
    bk_cpu_free(g_cpu[side]);
    g_cpu[side] = NULL;
    if (m->cpu[side] < 0) continue;
    cw_search_options o;
    tramontane_level_options(m->cpu[side], &o);
    int lv = m->cpu[side] > 2 ? 2 : m->cpu[side];
    static const int THINK[3] = { 40, 45, 50 }, GAP[3] = { 8, 7, 6 };
    g_cpu[side] = bk_cpu_new(tramontane_bk_game(), &(bk_cpu_desc){ .level = lv, .options = &o, .units_per_tick = 6000,
                                                                 .think_ticks = m->auto_rematch ? 12 : THINK[lv],
                                                                 .press_gap = m->auto_rematch ? 3 : GAP[lv],
                                                                 .seed = m->seed + (uint64_t)side,
                                                                 .next_press = cpu_next_press, .user = m });
  }
}
bool match_cpu_thinking(int side) { return side >= 0 && side < 2 && g_cpu[side] && bk_cpu_thinking(g_cpu[side]); }
tm_move match_cpu_intent(int side) { return side >= 0 && side < 2 && g_cpu[side] ? bk_cpu_intent(g_cpu[side]) : BK_MOVE_NONE; }

static void reset_turn(tm_match *m) {
  m->phase = tm_terminal(&m->st) ? PH_OVER : PH_WIND;
  m->cursor = 0;
  m->card = -1;
  m->from = -1;
}

void match_new_game(tm_match *m) {
  tm_state s;
  tm_init(&s);
  bk_match_free(g_bm);
  g_bm = bk_match_new(tramontane_bk_game(), &s, m->seed ^ ((uint64_t)m->games * 0x9e3779b97f4a7c15ull));
  memcpy(&m->st, bk_match_state(g_bm), sizeof m->st);
  const char *hp = cw_test_env("TRAMONTANE_HELP"); /* 0: the card stays shut (screenshots) */
  m->help = any_human(m) && m->games == 0 && !(hp && hp[0] == '0'); /* the card shows once a match (help brings it back) */
  m->over_ticks = 0;
  m->has_last = 0;
  m->last_move = 0;
  m->last_mover = -1;
  reset_turn(m);
}

void match_start(tm_match *m, int seats, const int32_t cpu[2], uint64_t seed, bool autoplay) {
  memset(m, 0, sizeof *m);
  m->seats = seats;
  m->cpu[0] = cpu[0];
  m->cpu[1] = cpu[1];
  m->seed = seed;
  m->auto_rematch = autoplay;
  match_new_game(m);
  make_cpus(m);
}

int match_move_type(const tm_state *before, tm_move mv) {
  int k = tm_move_kind(mv);
  if (k == TM_MOVE_PASS) return MT_PASS;
  if (k != TM_MOVE_SAIL) CW_FATAL("tramontane: move kind %d", k);
  int from = tm_move_from(mv), to = tm_move_to(mv), me = before->to_move;
  if (before->cell[to] != TM_EMPTY) return MT_SINK;
  if (tm_is_flag(before->cell[from]) && to == tm_harbour(me ^ 1)) return MT_HARBOUR;
  return MT_SAIL;
}

static int SQ(int x, int y) { return y * TM_N + x; }

bool match_setup(tm_match *m, const char *name) {
  tm_state s;
  if (strcmp(name, "moves") == 0) {
    /* Crimson holds Tramontane (the flagship two forward reaches Cobalt's harbour) and Zephyr (the cutter forward
     * sinks a Cobalt cutter, or steps sideways onto open water) */
    tm_init_dealt(&s, 0, 13, 2, 3, 4);
    tm_clear(&s);
    tm_put(&s, SQ(2, 2), TM_FLAG0);
    tm_put(&s, SQ(1, 0), TM_CUTTER0);
    tm_put(&s, SQ(1, 1), TM_CUTTER1);
    tm_put(&s, SQ(4, 4), TM_FLAG1);
  } else if (strcmp(name, "pass") == 0) {
    /* Crimson's five ships across Cobalt's home row holding Squall and Trade Wind: nothing can sail */
    tm_init_dealt(&s, 4, 5, 2, 3, 9);
    tm_clear(&s);
    tm_put(&s, SQ(0, 4), TM_FLAG0);
    for (int x = 1; x < TM_N; x++) tm_put(&s, SQ(x, 4), TM_CUTTER0);
    tm_put(&s, SQ(2, 0), TM_FLAG1);
  } else {
    return false;
  }
  s.to_move = 0;
  tm_refresh(&s);
  bk_match_free(g_bm);
  g_bm = bk_match_new(tramontane_bk_game(), &s, m->seed);
  memcpy(&m->st, bk_match_state(g_bm), sizeof m->st);
  m->help = 0;
  m->over_ticks = 0;
  m->has_last = 0;
  m->last_move = 0;
  m->last_mover = -1;
  reset_turn(m);
  return true;
}

/* ── picks ────────────────────────────────────────────────────────────── */

int match_picks(const tm_match *m, tm_pick *out, int cap) {
  const tm_state *s = &m->st;
  if (m->phase != PH_WIND && m->phase != PH_SHIP && m->phase != PH_TARGET) return 0;
  tm_move mv[TM_MAX_MOVES];
  int n = tm_moves(s, mv, TM_MAX_MOVES), c = 0, me = s->to_move;
  bool pass = n > 0 && tm_move_kind(mv[0]) == TM_MOVE_PASS;
  if (m->phase == PH_WIND) {
    for (int j = 0; j < 2; j++) {
      int card = s->hand[me][j];
      tm_move first = BK_MOVE_NONE;
      for (int i = 0; i < n && first == BK_MOVE_NONE; i++)
        if (tm_move_card(mv[i]) == card) first = mv[i];
      if (first == BK_MOVE_NONE) continue; /* a wind that sails nothing is not offered (unless both pass) */
      if (c >= cap) CW_FATAL("tramontane: more picks than %d", cap);
      tm_pick p = { .card = card, .cell = -1, .hw = CARD_W * 0.5f, .hd = CARD_H * 0.5f, .move = pass ? first : BK_MOVE_NONE };
      match_hand_world(me, j, &p.x, &p.z);
      out[c++] = p;
    }
    return c;
  }
  if (m->phase == PH_SHIP) {
    for (int i = 0; i < n; i++) {
      if (tm_move_card(mv[i]) != m->card) continue;
      int from = tm_move_from(mv[i]);
      bool seen = false;
      for (int j = 0; j < c; j++) seen = seen || out[j].cell == from;
      if (seen) continue;
      if (c >= cap) CW_FATAL("tramontane: more picks than %d", cap);
      tm_pick p = { .card = m->card, .cell = from, .hw = 0.48f, .hd = 0.48f, .move = BK_MOVE_NONE };
      match_cell_world(from, &p.x, &p.z);
      out[c++] = p;
    }
    return c;
  }
  for (int i = 0; i < n; i++) {
    if (tm_move_card(mv[i]) != m->card || tm_move_from(mv[i]) != m->from) continue;
    if (c >= cap) CW_FATAL("tramontane: more picks than %d", cap);
    tm_pick p = { .card = m->card, .cell = tm_move_to(mv[i]), .hw = 0.48f, .hd = 0.48f, .move = mv[i] };
    match_cell_world(p.cell, &p.x, &p.z);
    out[c++] = p;
  }
  return c;
}

/* the nearest pick in a direction on the table (x right, z toward the viewer); -1 none */
static int nav(const tm_pick *p, int n, int from, float dx, float dz) {
  int best = -1;
  float bs = 1e30f;
  for (int i = 0; i < n; i++) {
    if (i == from) continue;
    float vx = p[i].x - p[from].x, vz = p[i].z - p[from].z;
    float along = vx * dx + vz * dz, across = fabsf(vx * dz - vz * dx);
    if (along < 0.2f) continue;
    float sc = along + 2.2f * across;
    if (sc < bs) bs = sc, best = i;
  }
  return best;
}

/* ── the turn ─────────────────────────────────────────────────────────── */

static void play_move(tm_match *m, tm_move mv, tm_match_events *ev) {
  if (!tm_is_legal(&m->st, mv)) CW_FATAL("tramontane: an illegal move reached the table");
  int side = m->st.to_move;
  if (ev) {
    ev->moved = true;
    ev->move = mv;
    ev->before = m->st;
  }
  if (!bk_match_play(g_bm, mv)) CW_FATAL("tramontane: the match refused a legal move");
  memcpy(&m->st, bk_match_state(g_bm), sizeof m->st);
  if (m->cpu[side] >= 0) m->cpu_moves++;
  else m->human_moves++;
  m->has_last = 1;
  m->last_move = mv;
  m->last_mover = side;
  reset_turn(m);
  if (tm_terminal(&m->st)) {
    m->over_ticks = 0;
    m->games++;
    m->wins[m->st.result == TM_WIN0 ? 0 : m->st.result == TM_WIN1 ? 1 : 2]++;
    if (ev) ev->game_over = true;
  }
}

static void take(tm_match *m, const tm_pick *p, int n, int i, tm_match_events *ev) {
  if (i < 0 || i >= n) return;
  if (m->phase == PH_WIND) {
    if (p[i].move != BK_MOVE_NONE) { /* no sail: giving this wind up is the move */
      play_move(m, p[i].move, ev);
      return;
    }
    m->card = p[i].card;
    m->phase = PH_SHIP;
    m->cursor = 0;
    return;
  }
  if (m->phase == PH_SHIP) {
    m->from = p[i].cell;
    m->phase = PH_TARGET;
    m->cursor = 0;
    return;
  }
  play_move(m, p[i].move, ev);
}

/* bk_cpu's next press toward the move it wants: step the cursor through the picks (the shorter way round) and
 * confirm on the right one; WIND wants the move's wind, SHIP its ship, TARGET the move itself */
static bool cpu_next_press(const void *state, bk_move move, int seat, bk_press *out, void *user) {
  (void)state, (void)seat;
  tm_match *m = user;
  if (m->phase != PH_WIND && m->phase != PH_SHIP && m->phase != PH_TARGET) return false;
  tm_pick p[MAX_PICKS];
  int n = match_picks(m, p, MAX_PICKS), want = -1;
  memset(out, 0, sizeof *out);
  out->count = 1;
  out->hold = 1;
  /* a wrong wind or ship already taken (never by this driver, but a person's leftovers): step back */
  if ((m->phase != PH_WIND && m->card != tm_move_card(move)) || (m->phase == PH_TARGET && m->from != tm_move_from(move))) {
    out->v[0] = (cw_action_value){ g_act[A_BACK], 1.0f };
    return true;
  }
  for (int i = 0; i < n; i++) {
    bool hit = m->phase == PH_WIND ? p[i].card == tm_move_card(move) : m->phase == PH_SHIP ? p[i].cell == tm_move_from(move) : p[i].move == move;
    if (hit) want = i;
  }
  if (want < 0) CW_FATAL("tramontane: the CPU's move is not among the picks");
  if (want == m->cursor) out->v[0] = (cw_action_value){ g_act[A_CONFIRM], 1.0f };
  else {
    int fwd = (want - m->cursor + n) % n;
    out->v[0] = (cw_action_value){ g_act[fwd <= n - fwd ? A_NEXT : A_PREV], 1.0f };
  }
  return true;
}

void match_tick(tm_match *m, const cw_action act[A_COUNT], tm_match_events *ev) {
  memset(ev, 0, sizeof *ev);
  memcpy(g_act, act, sizeof g_act);
  for (int side = 0; side < 2; side++) {
    if (m->cpu[side] < 0 || !g_cpu[side]) continue;
    bool live = m->phase == PH_WIND || m->phase == PH_SHIP || m->phase == PH_TARGET;
    cw_action_value v[4];
    int nv = live ? bk_cpu_tick(g_cpu[side], g_bm, side, v, 4) : 0;
    cw_input_set_actions(match_seat_of_side(m, side), v, nv);
  }
  if (m->help) {
    bool closed = false;
    for (int side = 0; side < 2 && !closed; side++) {
      if (m->cpu[side] >= 0) continue;
      int pl = match_seat_of_side(m, side);
      if (cw_action_just_pressed(pl, act[A_CONFIRM]) || cw_action_just_pressed(pl, act[A_BACK]) ||
          cw_action_just_pressed(pl, act[A_HELP]) || cw_action_just_pressed(pl, act[A_POINT]))
        closed = true;
    }
    if (closed) {
      m->help = 0;
      return;
    }
  }
  if (m->phase == PH_OVER) {
    m->over_ticks++;
    bool again = m->auto_rematch && m->over_ticks >= AUTO_REMATCH;
    for (int side = 0; side < 2 && m->over_ticks >= OVER_WAIT; side++)
      if (m->cpu[side] < 0 && cw_action_just_pressed(match_seat_of_side(m, side), act[A_CONFIRM])) again = true;
    if (again) {
      match_new_game(m);
      if (ev) ev->started = true;
    }
    return;
  }
  int side = m->st.to_move, pl = match_seat_of_side(m, side);
  if (m->help && m->cpu[side] < 0) return; /* a person reads the card; a CPU's turn goes on under it */
  int other = side ^ 1;
  if (m->cpu[other] < 0 && m->cpu[side] < 0) /* two people: the one waiting must not be heard */
    for (int a = 0; a < A_COUNT; a++)
      if (a != A_HELP && cw_action_just_pressed(match_seat_of_side(m, other), act[a])) m->stray++;
  if (m->cpu[side] < 0 && cw_action_just_pressed(pl, act[A_HELP])) {
    m->help = 1;
    return;
  }
  tm_pick p[MAX_PICKS];
  int n = match_picks(m, p, MAX_PICKS);
  if (n == 0) CW_FATAL("tramontane: a live turn with nothing to pick");
  if (m->cursor >= n) m->cursor = 0;
  if (cw_action_just_pressed(pl, act[A_POINT])) {
    int i = match_point_pick(cw_action_strength(pl, act[A_POINT]));
    if (i >= 0 && i < n) {
      m->cursor = i;
      take(m, p, n, i, ev);
    }
    return;
  }
  if (cw_action_just_pressed(pl, act[A_NEXT])) m->cursor = (m->cursor + 1) % n;
  if (cw_action_just_pressed(pl, act[A_PREV])) m->cursor = (m->cursor + n - 1) % n;
  static const float DIR[4][2] = { { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 } };
  for (int a = A_LEFT; a <= A_DOWN; a++)
    if (cw_action_just_pressed(pl, act[a])) {
      int j = nav(p, n, m->cursor, DIR[a][0], DIR[a][1]);
      if (j >= 0) m->cursor = j;
    }
  if (cw_action_just_pressed(pl, act[A_BACK]) && (m->phase == PH_SHIP || m->phase == PH_TARGET)) {
    /* one pick back, the cursor on what was picked */
    int was_card = m->card, was_from = m->from;
    if (m->phase == PH_TARGET) {
      m->phase = PH_SHIP;
      m->from = -1;
    } else {
      m->phase = PH_WIND;
      m->card = -1;
    }
    int k = match_picks(m, p, MAX_PICKS);
    m->cursor = 0;
    for (int i = 0; i < k; i++)
      if (m->phase == PH_SHIP ? p[i].cell == was_from : p[i].card == was_card) m->cursor = i;
    return;
  }
  if (cw_action_just_pressed(pl, act[A_CONFIRM])) take(m, p, n, m->cursor, ev);
}
