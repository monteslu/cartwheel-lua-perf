/* Tramontane: the game. Two fleets on a chart table, five wind cards between them; sink the other lead boat or sail
 * yours into the other harbour.
 *
 * The shell (cartwheel/shell.h) runs the title, join, settings and pause screens; seats are people on pads, people
 * passing one pad (hot seats) or CPUs at Easy, Normal or Hard. match.c holds the rules state and reads every seat
 * through actions; this file draws the table, the chart, the ships and the wind cards with their motion, the
 * highlights, the HUD and the how-to-play card (in play, and as a page on the title beside the credits).
 *
 * Test switches (cw_test_env):
 *   TRAMONTANE_SEATS=a:b   skip the menus (read in the shell's menu tick): p a person on the next pad, h a hot
 *                          seat, c0..c2 a CPU at that level (the self-playing build starts c2:c1 by itself)
 *   TRAMONTANE_SEED=n      the match seed (default 2026)
 *   TRAMONTANE_NEWCOMER=1  a test player on Crimson's pad who uses only what the screen shows (=lost: the control)
 *   TRAMONTANE_TEST_NO_SHIPS=1  the ships hidden (the lead boat outline check takes the frame with and without them)
 *   TRAMONTANE_HELP=0      the how-to-play card stays shut at the start (tooltip screenshots)
 * Debug state: game.* fields (turn, ply, result, phase, picks, wins, cpu_moves, stray, state_hash, ...). */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "art.h"
#include "boardkit/bk_rules.h"
#include "boardkit/bk_card.h"
#include "boardkit/bk_contrast.h"
#include "boardkit/bk_shell.h"
#include "boardkit/bk_view.h"
#include "match.h"
#include "rules.h"
#include "sound.h"
#include "tips.h"

#include "cartwheel/core.h"
#include "cartwheel/debug.h"
#include "cartwheel/input.h"
#include "cartwheel/pick3d.h"
#include "cartwheel/platform.h"
#include "cartwheel/prompt.h"
#include "cartwheel/render2d.h"
#include "cartwheel/render3d.h"
#include "cartwheel/scene_file.h"
#include "cartwheel/shell.h"
#include "cartwheel/ui.h"

#ifndef TRAMONTANE_AUTO
#define TRAMONTANE_AUTO 0
#endif

#define SHIPS 10       /* 0 Crimson's lead boat, 1..4 its boats, 5 Cobalt's lead boat, 6..9 its boats */
#define TABLE_Y (-0.05f) /* the table top (the chart stands on it, its sea at y 0) */
#define CARD_Y (TABLE_Y + 0.016f) /* a card lying on the table */
#define SHIP_Y 0.0f    /* a ship standing on the chart */
#define MAX_DOTS 24

typedef struct ship_anim {
  bool on;
  int ship;
  t3_vec3 from, to;
  float t, dur, arc;
  int seat;           /* who to rumble on landing (-1 none) */
  bool sinking;       /* the ship sunk: it tips and is carried to the captor's side */
} ship_anim;

typedef struct card_anim {
  bool on;
  t3_vec3 from, to;
  float t, dur;
  int face_from, face_to;
} card_anim;

static struct {
  tm_match m;
  cw_action act[A_COUNT];
  cw_tree *tree;
  cw_node world, cam, ship[SHIPS], ghost[2][2], card[TM_CARDS], card_frame[3], ring[MAX_PICKS], sink_ring[MAX_PICKS], cursor_ring, dot[MAX_DOTS], last_ring;
  t3_material *ring_mat, *sink_mat, *cursor_mat, *dot_mat, *last_mat, *frame_mat, *frame_dim_mat;
  int node_at[TM_CELLS];      /* the ship standing on each square (-1 none): the view's own bookkeeping */
  int ship_cell[SHIPS];       /* each ship's square, -1 sunk */
  int sunk_slot[SHIPS];       /* where a sunk ship lies (its order among the sunk of its fleet) */
  t3_vec3 shown[SHIPS];
  float tip[SHIPS];           /* 0 upright .. 1 on its side */
  ship_anim an, sink;
  t3_vec3 card_shown[TM_CARDS];
  int card_face[TM_CARDS];
  card_anim can[TM_CARDS];
  bool fresh, started_by_env;
  int32_t ticks, phase, picks, turn, ply, result, cursor, state_hash, card_sel, end_reason;
  int32_t start_seats, start_cpu[2];
  int32_t replaying, replay_done, replay_match, replay_hash_match, pointer_picks;
  uint32_t want_state, want_input;
  uint8_t *recording;
  float pick_px[64];
  int32_t pick_code[32];       /* WIND 100 + wind; SHIP the square; TARGET 1000 + the move's kind (MT_*) */
  int32_t person_kinds[MT_COUNT];
  int32_t hands[5];            /* the winds: Crimson's two, Cobalt's two, the waiting one */
  float time;
  int32_t help_page;
  char last_label[120];
  float banner_t;
  bk_deltas deltas;
  int32_t snd_kinds, snd_plays; /* the sounds played since load: a bit per kind (ts_sound), and how many */
  int32_t begun;                /* games set out (the sounds start over on a new one) */
  /* what the sounds last heard (listen) */
  struct { bool have; int begun, ply, phase, cursor, to_move; } heard;
} G;

static const char *const SIDE_NAME[2] = { "Crimson", "Cobalt" };

/* ── scene building ───────────────────────────────────────────────────── */

static cw_node proc_node(const char *name, t3_geometry *geo, t3_material *mat, bool shadows) {
  cw_node n = cw_node_new("MeshInstance3D", name);
  cw_node_add_child(G.world, n);
  t3_mesh *mesh = t3_mesh_new(geo, mat);
  mesh->base.cast_shadow = shadows;
  mesh->base.receive_shadow = true;
  if (!cw_mesh3d_set_procedural(n, mesh)) CW_FATAL("tramontane: could not attach the mesh of %s", name);
  t3_release(mesh);
  return n;
}

static cw_node box_node(const char *name, t3_vec3 at, t3_vec3 size, float r, float g, float b, float rough, float metal) {
  cw_node n = cw_node_new("MeshInstance3D", name);
  cw_node_add_child(G.world, n);
  cw_node_set(n, "primitive", cw_val_enum("BOX"));
  cw_node_set(n, "size", cw_val_vec3(size.x, size.y, size.z));
  cw_node_set(n, "color", cw_val_color(r, g, b, 1));
  cw_node_set(n, "roughness", cw_val_float(rough));
  cw_node_set(n, "metalness", cw_val_float(metal));
  cw_node_set(n, "receive_shadow", cw_val_bool(true));
  cw_node3d_set_position(n, at);
  return n;
}

static void set_visible(cw_node n, bool on) { cw_node_set(n, "visible", cw_val_bool(on)); }

static t3_material *flat_mat(float r, float g, float b, float opacity) {
  t3_material *m = t3_mesh_basic_material_new(0xffffff);
  m->color = (t3_color){ r, g, b };
  if (opacity < 1) {
    m->transparent = true;
    m->opacity = opacity;
    m->depth_write = false;
  }
  return m;
}

/* ── the wind cards: faces painted once (bk_card) ─────────────────────── */

static int face_of(int card, int view) { return card * 2 + view; }

static void paint(int face, cw_vec2 px, void *user) {
  (void)user;
  float w = px.x, h = px.y;
  if (face >= BK_FACE_BACK) {
    cw_r2d_rect(cw_rect_make(0, 0, w, h), cw_hex(0x1c3a44ff));
    return;
  }
  int card = face / 2, view = face % 2;
  const tm_wind *wd = tm_wind_def(card);
  /* matte parchment, an ink border */
  cw_r2d_rect(cw_rect_make(0, 0, w, h), cw_hex(0xeee4ccff));
  cw_r2d_rect_lines(cw_rect_make(w * 0.04f, w * 0.04f, w * 0.92f, h - w * 0.08f), w * 0.016f, cw_hex(0x3b2f22ff));
  /* the name, big dark ink */
  cw_text_style st = { .size = h * 0.105f, .color = cw_hex(0x2a2018ff), .fixed_size = true, .own_backdrop = true };
  cw_text_metrics m = cw_font_measure(cw_ui_font_sans(), wd->name, &st);
  if (m.width > w * 0.84f) {
    st.size *= w * 0.84f / m.width;
    m = cw_font_measure(cw_ui_font_sans(), wd->name, &st);
  }
  cw_r2d_text(cw_ui_font_sans(), wd->name, cw_v2((w - m.width) * 0.5f, h * 0.07f), &st);
  /* the grid: the ship in the middle, the squares this wind reaches filled, drawn as the holder sails them */
  float gw = w * 0.84f, cell = gw / 5, gx = (w - gw) * 0.5f, gy = h * 0.27f;
  cw_r2d_rect(cw_rect_make(gx - 4, gy - 4, gw + 8, gw + 8), cw_hex(0x3b2f22ff));
  for (int y = 0; y < 5; y++)
    for (int x = 0; x < 5; x++) {
      int dx = x - 2, dy = 2 - y; /* screen up is +dy for Crimson */
      if (view) dx = -dx, dy = -dy;
      bool lit = false;
      for (int k = 0; k < wd->n; k++) lit = lit || (wd->d[k][0] == dx && wd->d[k][1] == dy);
      cw_rect r = cw_rect_make(gx + (float)x * cell + 2, gy + (float)y * cell + 2, cell - 4, cell - 4);
      cw_r2d_rect(r, lit ? cw_hex(0x1f6f7aff) : ((x + y) & 1 ? cw_hex(0xe2d6b8ff) : cw_hex(0xeadfc4ff)));
      if (lit) cw_r2d_circle(cw_v2(r.x + r.w * 0.5f, r.y + r.h * 0.5f), r.w * 0.16f, 20, cw_hex(0xf4eedcff));
      if (x == 2 && y == 2) { /* the ship: a bow pointing the way its fleet sails */
        float cx = r.x + r.w * 0.5f, cy = r.y + r.h * 0.5f, s = r.w * 0.36f, dir = view ? 1.0f : -1.0f;
        cw_vec2 t[3] = { { cx, cy + dir * s * 1.1f }, { cx + s * 0.75f, cy - dir * s * 0.8f }, { cx - s * 0.75f, cy - dir * s * 0.8f } };
        cw_r2d_polygon(t, 3, cw_hex(0x2a2018ff));
      }
    }
  /* the pennant: the fleet colour that sails first when this wind waits first */
  const float *fc = art_fleet_color(wd->pennant);
  float py = gy + gw + (h - gy - gw) * 0.5f;
  cw_vec2 pen[3] = { { w * 0.5f - h * 0.05f, py - h * 0.035f }, { w * 0.5f + h * 0.06f, py }, { w * 0.5f - h * 0.05f, py + h * 0.035f } };
  cw_r2d_rect(cw_rect_make(w * 0.5f - h * 0.058f, py - h * 0.05f, h * 0.008f, h * 0.1f), cw_hex(0x3b2f22ff));
  cw_r2d_polygon(pen, 3, (cw_color){ fc[0], fc[1], fc[2], 1 });
}

/* ── where things rest ────────────────────────────────────────────────── */

static int ship_side(int ship) { return ship < 5 ? 0 : 1; }

static t3_vec3 sunk_pos(int ship) {
  /* a ship sunk lies listing on the table beside the chart, on its captor's side, a size smaller */
  int side = ship_side(ship), k = G.sunk_slot[ship];
  float z = side == 1 ? 3.3f : -3.3f;
  return (t3_vec3){ -1.6f + 0.8f * (float)k, TABLE_Y + 0.11f, z };
}

static t3_vec3 rest_pos(int ship) {
  if (G.ship_cell[ship] < 0) return sunk_pos(ship);
  float x, z;
  match_cell_world(G.ship_cell[ship], &x, &z);
  return (t3_vec3){ x, SHIP_Y, z };
}

/* the view's ships from a state (a new game, a setup, a replay): flagships and cutters by square order */
static void ships_from_state(const tm_state *s) {
  int next[2][2] = { { 1, 0 }, { 6, 5 } }; /* the next cutter and the flagship of each fleet */
  for (int i = 0; i < TM_CELLS; i++) G.node_at[i] = -1;
  for (int i = 0; i < SHIPS; i++) G.ship_cell[i] = -1, G.sunk_slot[i] = 0, G.tip[i] = 0;
  bool flag_used[2] = { false, false };
  for (int i = 0; i < TM_CELLS; i++) {
    int c = s->cell[i], o = tm_owner(c);
    if (o < 0) continue;
    int ship;
    if (tm_is_flag(c)) ship = next[o][1], flag_used[o] = true;
    else ship = next[o][0]++;
    if (ship >= (o ? 10 : 5)) CW_FATAL("tramontane: more than four cutters of a fleet");
    G.ship_cell[ship] = i;
    G.node_at[i] = ship;
  }
  /* ships not on the chart lie sunk */
  int k[2] = { 0, 0 };
  for (int i = 0; i < SHIPS; i++)
    if (G.ship_cell[i] < 0) G.sunk_slot[i] = k[ship_side(i)]++, G.tip[i] = 1;
  (void)flag_used;
  for (int i = 0; i < SHIPS; i++) G.shown[i] = rest_pos(i);
  memset(&G.an, 0, sizeof G.an);
  memset(&G.sink, 0, sizeof G.sink);
}

static void cards_snap(const tm_state *s) {
  for (int c = 0; c < TM_CARDS; c++) {
    float x, z;
    int v;
    match_card_world(s, c, &x, &z, &v);
    G.card_shown[c] = (t3_vec3){ x, CARD_Y, z };
    G.card_face[c] = face_of(c, v);
    G.can[c].on = false;
    bk_card_set_front(G.card[c], G.card_face[c]);
  }
}

/* ── motion ───────────────────────────────────────────────────────────── */

static float smooth_tip(float u) { return u * u * (3 - 2 * u); }
static float ease_out(float t) { return 1 - (1 - t) * (1 - t) * (1 - t); }
static float ease_in_out(float t) { return t < 0.5f ? 4 * t * t * t : 1 - powf(-2 * t + 2, 3) / 2; }

static void start_moves(const tm_match_events *ev) {
  const tm_state *b = &ev->before;
  tm_move mv = ev->move;
  int side = b->to_move;
  if (tm_move_kind(mv) == TM_MOVE_SAIL) {
    int from = tm_move_from(mv), to = tm_move_to(mv);
    int ship = G.node_at[from], victim = G.node_at[to];
    if (ship < 0) CW_FATAL("tramontane: the view has no ship on the square a move left");
    if (victim >= 0) {
      int k = 0;
      for (int i = 0; i < SHIPS; i++) k += ship_side(i) == ship_side(victim) && G.ship_cell[i] < 0;
      G.ship_cell[victim] = -1;
      G.sunk_slot[victim] = k;
      G.sink = (ship_anim){ .on = true, .ship = victim, .from = G.shown[victim], .to = sunk_pos(victim), .t = -0.32f, .dur = 0.9f, .arc = 0.5f,
                            .seat = G.m.cpu[side ^ 1] < 0 ? match_seat_of_side(&G.m, side ^ 1) : -1, .sinking = true };
    }
    G.node_at[to] = ship;
    G.node_at[from] = -1;
    G.ship_cell[ship] = to;
    float dist = hypotf(G.shown[ship].x - rest_pos(ship).x, G.shown[ship].z - rest_pos(ship).z);
    ts_sound_play(TS_SAIL, G.m.cpu[side] < 0 ? 0.9f : 0.7f, 1);
    G.an = (ship_anim){ .on = true, .ship = ship, .from = G.shown[ship], .to = rest_pos(ship), .t = 0, .dur = 0.42f + 0.16f * dist,
                        .arc = 0.10f + 0.06f * dist, .seat = G.m.cpu[side] < 0 ? match_seat_of_side(&G.m, side) : -1 };
  }
  /* the cards: every card whose place or face changed flies there */
  const tm_state *s = &G.m.st;
  bool cards_fly = false;
  for (int c = 0; c < TM_CARDS; c++) {
    float x, z;
    int v;
    match_card_world(s, c, &x, &z, &v);
    t3_vec3 to = { x, CARD_Y, z };
    int face = face_of(c, v);
    if (fabsf(to.x - G.card_shown[c].x) + fabsf(to.z - G.card_shown[c].z) > 0.01f || face != G.card_face[c])
      G.can[c] = (card_anim){ .on = true, .from = G.card_shown[c], .to = to, .t = 0, .dur = 0.75f, .face_from = G.card_face[c], .face_to = face }, cards_fly = true;
  }
  if (cards_fly) ts_sound_later(TS_CARD, 0.85f, 1, 0.12f); /* the winds change hands */
}

static void update_motion(float dt) {
  for (int i = 0; i < SHIPS; i++) {
    if ((G.an.on && G.an.ship == i) || (G.sink.on && G.sink.ship == i)) continue;
    t3_vec3 r = rest_pos(i);
    float k = 1 - expf(-dt * 9);
    G.shown[i].x += (r.x - G.shown[i].x) * k;
    G.shown[i].y += (r.y - G.shown[i].y) * k;
    G.shown[i].z += (r.z - G.shown[i].z) * k;
    float tip = G.ship_cell[i] < 0 ? 1.0f : 0.0f;
    G.tip[i] += (tip - G.tip[i]) * k;
  }
  ship_anim *as[2] = { &G.an, &G.sink };
  for (int q = 0; q < 2; q++) {
    ship_anim *a = as[q];
    if (!a->on) continue;
    float was = a->t;
    a->t += dt;
    if (a->t < 0) continue; /* a sinking waits for the attacker to arrive */
    if (a->sinking && was < 0) ts_sound_play(TS_CAPTURE, 0.8f, 1); /* the attacker arrives: the ship is taken */
    float u = fminf(a->t / a->dur, 1);
    float e = a->sinking ? ease_in_out(u) : ease_out(u);
    G.shown[a->ship] = (t3_vec3){ a->from.x + (a->to.x - a->from.x) * e, a->from.y + (a->to.y - a->from.y) * e + a->arc * 4 * u * (1 - u),
                                  a->from.z + (a->to.z - a->from.z) * e };
    if (a->sinking) G.tip[a->ship] = smooth_tip(u);
    if (u >= 1) {
      a->on = false;
      G.shown[a->ship] = a->to;
      if (!a->sinking) ts_sound_play(TS_LAND, 0.7f, 1);
      if (a->seat >= 0) cw_input_rumble(a->seat, a->sinking ? 0.6f : 0.4f, a->sinking ? 0.25f : 0.12f, a->sinking ? 180 : 100);
    }
  }
  for (int c = 0; c < TM_CARDS; c++) {
    card_anim *a = &G.can[c];
    if (!a->on) continue;
    a->t += dt;
    float u = fminf(a->t / a->dur, 1), e = ease_in_out(u);
    G.card_shown[c] = (t3_vec3){ a->from.x + (a->to.x - a->from.x) * e, CARD_Y + 0.9f * 4 * u * (1 - u), a->from.z + (a->to.z - a->from.z) * e };
    int face = u < 0.5f ? a->face_from : a->face_to;
    if (face != G.card_face[c]) {
      G.card_face[c] = face;
      bk_card_set_front(G.card[c], face);
    }
    if (u >= 1) a->on = false, G.card_shown[c] = a->to;
  }
}

/* ── seats and the shell ──────────────────────────────────────────────── */

static uint64_t match_seed(void) {
  const char *s = cw_test_env("TRAMONTANE_SEED");
  return s && *s ? (uint64_t)strtoull(s, NULL, 10) : 2026;
}

static void after_reset(void) {
  G.begun++;
  ships_from_state(&G.m.st);
  cards_snap(&G.m.st);
  G.last_label[0] = 0;
  cw_shell_set_turn(G.m.st.to_move);
}

static void begin_match(int players) {
  int32_t cpu[2] = { -1, -1 };
  for (int side = 0; side < 2; side++) {
    cw_shell_cpu_level lv;
    if (side < players && cw_shell_seat_cpu(side, &lv)) cpu[side] = (int32_t)lv;
  }
  if (players < 2) cpu[1] = CW_SHELL_CPU_NORMAL; /* alone at the table: a CPU takes Cobalt */
  match_start(&G.m, players < 2 ? 1 : 2, cpu, match_seed(), TRAMONTANE_AUTO != 0);
  after_reset();
  G.fresh = true;
  G.help_page = 0;
  G.start_seats = players < 2 ? 1 : 2;
  G.start_cpu[0] = cpu[0], G.start_cpu[1] = cpu[1];
  G.replaying = G.replay_done = 0;
  cw_input_record_begin();
}

static void cmd_replay(int argc, const char **argv, cw_reply *r) {
  (void)argc, (void)argv;
  if (cw_shell_screen_now() != CW_SHELL_PLAY || !cw_input_recording_active()) {
    cw_reply_error(r, "replay needs a match in play (it replays the match from its start)");
    return;
  }
  G.want_state = match_hash(&G.m);
  cw_input_record_end();
  G.want_input = cw_input_record_hash();
  size_t len = 0;
  const uint8_t *d = cw_input_recording(&len);
  cw_free(G.recording);
  G.recording = cw_alloc(len ? len : 1, CW_MEM_GAME);
  memcpy(G.recording, d, len);
  match_start(&G.m, G.start_seats, G.start_cpu, match_seed(), TRAMONTANE_AUTO != 0);
  after_reset();
  if (!cw_input_replay_begin(G.recording, len)) {
    cw_reply_error(r, "the recording did not load");
    return;
  }
  G.replaying = 1;
  G.replay_done = G.replay_match = G.replay_hash_match = 0;
  cw_reply_printf(r, "{\"bytes\":%zu,\"state\":%u,\"input\":%u}", len, G.want_state, G.want_input);
}

static void cmd_setup(int argc, const char **argv, cw_reply *r) {
  if (cw_shell_screen_now() != CW_SHELL_PLAY) {
    cw_reply_error(r, "setup needs a match in play");
    return;
  }
  if (argc < 2 || !match_setup(&G.m, argv[1])) {
    cw_reply_error(r, "setup moves|pass");
    return;
  }
  after_reset();
  cw_reply_printf(r, "{\"setup\":\"%s\"}", argv[1]);
}

static void start(int players, void *user) {
  (void)user;
  begin_match(players);
}

static void pause_item(int index, void *user) {
  (void)user;
  if (index == 0) G.m.help = 1, G.help_page = 0;
}

/* ── the pointer ──────────────────────────────────────────────────────── */

static float pick_y(const tm_pick *p) {
  if (G.m.phase == PH_WIND) return CARD_Y;
  if (G.m.phase == PH_SHIP) return 0.26f;
  return 0.0f;
}

static int pointer_pick(void) {
  cw_pointer pt = cw_input_pointer();
  if (!pt.pressed) return -1;
  if (G.m.help) return 0;
  cw_vec2 at = cw_r2d_window_to_canvas(pt.pos);
  cw_view3d views[1];
  if (cw_canvas_views3d(G.tree, views, 1) < 1) return -1;
  cw_ray3d ray = cw_camera3d_screen_ray(views[0].camera, views[0].rect, at);
  tm_pick p[MAX_PICKS];
  int n = match_picks(&G.m, p, MAX_PICKS), best = -1;
  float bd = 1e9f;
  for (int i = 0; i < n; i++) {
    float y = pick_y(&p[i]);
    if (fabsf(ray.direction.y) < 1e-4f) continue;
    float t = (y - ray.origin.y) / ray.direction.y;
    float x = ray.origin.x + ray.direction.x * t, z = ray.origin.z + ray.direction.z * t;
    float dx = fabsf(x - p[i].x), dz = fabsf(z - p[i].z);
    if (dx > p[i].hw || dz > p[i].hd) continue;
    float d = dx + dz;
    if (d < bd) bd = d, best = i;
  }
  return best;
}

/* ── the newcomer: a test player who knows only what the screen shows ── */

/* TRAMONTANE_NEWCOMER=1: on Crimson's pad. It closes the card, then each turn steps through the lit winds, the lit
 * ships and their lit squares, preferring a kind of move it has not made yet (a sail onto open water, a sinking,
 * whose squares glow red): when a ship shows nothing new it puts the ship back and tries the next, then the next
 * wind; after trying everything it plays the first lit square. =lost only walks the cursor (the control). Its presses
 * go in as seat 0's actions, recorded like a pad's. */
static struct { int mode, wait, tried_card, tried_ship; int32_t moves, kinds; } NB;

static bool new_kind_in(const tm_pick *p, int n) {
  for (int i = 0; i < n; i++)
    if (!G.person_kinds[match_move_type(&G.m.st, p[i].move)]) return true;
  return false;
}

static void newcomer_tick(void) {
  if (!NB.mode) {
    const char *e = cw_test_env("TRAMONTANE_NEWCOMER");
    if (!e || !*e) return;
    NB.mode = strcmp(e, "lost") == 0 ? 2 : 1;
  }
  if (cw_shell_screen_now() != CW_SHELL_PLAY || G.fresh || G.m.cpu[0] >= 0) return;
  cw_action_value v[1];
  int nv = 0;
  bool want_more = !G.person_kinds[MT_SAIL] || !G.person_kinds[MT_SINK];
  if (NB.wait > 0) {
    NB.wait--;
  } else if (G.m.help) {
    v[nv++] = (cw_action_value){ G.act[A_CONFIRM], 1 };
    NB.wait = 10;
  } else if (G.m.st.to_move == 0 && (G.m.phase == PH_WIND || G.m.phase == PH_SHIP || G.m.phase == PH_TARGET)) {
    tm_pick p[MAX_PICKS];
    int n = match_picks(&G.m, p, MAX_PICKS), goal = 0;
    if (NB.mode == 2) {
      v[nv++] = (cw_action_value){ G.act[A_NEXT], 1 };
    } else if (G.m.phase == PH_WIND) {
      if (NB.tried_card >= n) want_more = false; /* tried every wind: just play */
      goal = want_more ? NB.tried_card : 0;
      v[nv++] = (cw_action_value){ G.act[G.m.cursor == goal ? A_CONFIRM : A_NEXT], 1 };
    } else if (G.m.phase == PH_SHIP) {
      if (want_more && NB.tried_ship >= n) { /* nothing new with this wind: back, the next wind */
        v[nv++] = (cw_action_value){ G.act[A_BACK], 1 };
        NB.tried_card++;
        NB.tried_ship = 0;
      } else {
        goal = want_more ? NB.tried_ship : 0;
        v[nv++] = (cw_action_value){ G.act[G.m.cursor == goal ? A_CONFIRM : A_NEXT], 1 };
      }
    } else {
      int first_new = -1;
      for (int i = 0; i < n && first_new < 0; i++)
        if (!G.person_kinds[match_move_type(&G.m.st, p[i].move)]) first_new = i;
      if (first_new < 0 && want_more && NB.tried_card < 2) { /* nothing new from this ship: back, the next ship */
        v[nv++] = (cw_action_value){ G.act[A_BACK], 1 };
        NB.tried_ship++;
      } else {
        goal = first_new >= 0 ? first_new : 0;
        v[nv++] = (cw_action_value){ G.act[G.m.cursor == goal ? A_CONFIRM : A_NEXT], 1 };
        if (G.m.cursor == goal) NB.moves++, NB.tried_card = 0, NB.tried_ship = 0;
      }
    }
    (void)new_kind_in;
    NB.wait = 8;
  }
  cw_input_set_actions(0, v, nv);
  NB.kinds = (G.person_kinds[MT_SAIL] > 0) + (G.person_kinds[MT_SINK] > 0);
}

/* ── the tick ─────────────────────────────────────────────────────────── */

static void say_move(const tm_state *s, tm_move m, char *buf, size_t cap) {
  int side = s->to_move, kind = tm_move_kind(m);
  const char *wind = tm_wind_def(tm_move_card(m))->name;
  if (kind == TM_MOVE_PASS) {
    snprintf(buf, cap, "%s could not sail and gave up %s", SIDE_NAME[side], wind);
    return;
  }
  int from = tm_move_from(m), to = tm_move_to(m);
  const char *what = tm_is_flag(s->cell[from]) ? "lead boat" : "boat";
  int victim = s->cell[to];
  if (victim) snprintf(buf, cap, "%s's %s sailed on %s and sank %s's %s", SIDE_NAME[side], what, wind, SIDE_NAME[side ^ 1], tm_is_flag(victim) ? "lead boat" : "boat");
  else if (tm_is_flag(s->cell[from]) && to == tm_harbour(side ^ 1)) snprintf(buf, cap, "%s's lead boat sailed on %s into %s's harbour", SIDE_NAME[side], wind, SIDE_NAME[side ^ 1]);
  else snprintf(buf, cap, "%s's %s sailed on %s", SIDE_NAME[side], what, wind);
}

static void fixed_update(void *user, double dt) {
  (void)user;
  newcomer_tick();
  bool play = cw_shell_update();
  G.time += (float)dt;
  if (G.replaying && !cw_input_replay_active()) {
    G.replay_match = match_hash(&G.m) == G.want_state;
    G.replay_hash_match = cw_input_replay_hash() == G.want_input;
    G.replaying = 0;
    G.replay_done = 1;
    cw_info("tramontane replay: state %s, input hash %s", G.replay_match ? "same" : "DIFFERENT", G.replay_hash_match ? "same" : "DIFFERENT");
  }
  if (play && !G.fresh) {
    int side = G.m.st.to_move;
    if (G.m.cpu[side] < 0 && (G.m.phase == PH_WIND || G.m.phase == PH_SHIP || G.m.phase == PH_TARGET || G.m.help)) {
      int pick = pointer_pick();
      if (pick >= 0 && cw_input_set_action(match_seat_of_side(&G.m, side), G.act[A_POINT], match_point_strength(pick))) G.pointer_picks++;
    }
    tm_match_events ev;
    int help_before = G.m.help;
    match_tick(&G.m, G.act, &ev);
    if (G.m.help && help_before)
      for (int s = 0; s < 2; s++) {
        if (cw_action_just_pressed(s, G.act[A_RIGHT])) G.help_page = 1;
        if (cw_action_just_pressed(s, G.act[A_LEFT])) G.help_page = 0;
      }
    if (ev.moved) {
      if (G.m.cpu[ev.before.to_move] < 0) G.person_kinds[match_move_type(&ev.before, ev.move)]++;
      say_move(&ev.before, ev.move, G.last_label, sizeof G.last_label);
      start_moves(&ev);
    }
    if (ev.game_over) G.banner_t = 0;
    if (ev.started) after_reset();
    cw_shell_set_turn(G.m.phase == PH_OVER ? -1 : G.m.st.to_move);
  }
  if (G.fresh) G.fresh = false;
  G.ticks++;
  G.turn = G.m.st.to_move;
  G.ply = G.m.st.ply;
  G.result = G.m.st.result;
  G.phase = G.m.phase;
  G.cursor = G.m.cursor;
  G.card_sel = G.m.card;
  G.end_reason = tm_end_reason(&G.m.st);
  G.state_hash = (int32_t)match_hash(&G.m);
  G.hands[0] = G.m.st.hand[0][0], G.hands[1] = G.m.st.hand[0][1], G.hands[2] = G.m.st.hand[1][0], G.hands[3] = G.m.st.hand[1][1];
  G.hands[4] = G.m.st.side;
}

/* ── the sounds: what changed since the last frame (sound.c makes them) ── */
static void listen(float dt) {
  ts_sound_update(dt);
  const tm_match *m = &G.m;
  int side = m->st.to_move;
  bool person = side >= 0 && side < 2 && m->cpu[side] < 0;
  float v = person ? 0.9f : 0.55f;
  if (G.heard.have && G.heard.begun == G.begun) {
    bool over = m->phase == PH_OVER, was_over = G.heard.phase == PH_OVER;
    if (m->st.ply != G.heard.ply) ts_sound_play(TS_CONFIRM, v, 1);
    else if (!over && !was_over && m->phase > G.heard.phase) ts_sound_play(TS_PICK, v, 1 + 0.06f * (float)(m->phase - PH_SHIP));
    else if (!over && !was_over && m->phase < G.heard.phase) ts_sound_play(TS_BACK, v, 1);
    else if (!over && m->cursor != G.heard.cursor && m->cursor >= 0 && G.heard.cursor >= 0) ts_sound_play(TS_MOVE, person ? 0.8f : 0.45f, 1);
    if (over && !was_over) ts_sound_later(TS_END, 0.9f, 1, 1.0f);
    else if (!over && side != G.heard.to_move) ts_sound_later(TS_TURN, person ? 0.8f : 0.4f, 1, 0.7f);
  }
  G.heard.have = true, G.heard.begun = G.begun, G.heard.ply = m->st.ply, G.heard.phase = m->phase, G.heard.cursor = m->cursor, G.heard.to_move = side;
  G.snd_kinds = ts_sound_kinds(), G.snd_plays = ts_sound_plays();
}

/* ── per-frame view ───────────────────────────────────────────────────── */

static void place(cw_node n, float x, float y, float z, float sx, float sz) {
  cw_node3d_set_position(n, (t3_vec3){ x, y, z });
  cw_node3d_set_scale(n, (t3_vec3){ sx, 1, sz });
  set_visible(n, true);
}

static void update_view(float dt) {
  bool play = cw_shell_screen_now() == CW_SHELL_PLAY || cw_shell_screen_now() == CW_SHELL_PAUSE;
  bool marks = play && cw_shell_hud_shown() && !bk_hud_hidden();
  const tm_state *s = &G.m.st;
  tm_pick p[MAX_PICKS];
  int n = play ? match_picks(&G.m, p, MAX_PICKS) : 0;
  G.picks = n;
  update_motion(dt);
  if (play) listen(dt);
  {
    cw_view3d views[1];
    bool v = cw_canvas_views3d(G.tree, views, 1) > 0;
    for (int i = 0; i < 32; i++) {
      G.pick_code[i] = i >= n ? -1 : G.m.phase == PH_WIND ? 100 + p[i].card : G.m.phase == PH_SHIP ? p[i].cell : 1000 + match_move_type(s, p[i].move);
      cw_vec2 sp = { -1, -1 };
      if (v && i < n) sp = cw_camera3d_world_to_screen(views[0].camera, views[0].rect, (t3_vec3){ p[i].x, pick_y(&p[i]), p[i].z }, NULL);
      G.pick_px[2 * i] = sp.x, G.pick_px[2 * i + 1] = sp.y;
    }
  }
  float bob = 0.5f + 0.5f * sinf(G.time * 4.0f);
  /* the ship picked (SHIP: under the cursor; TARGET: the one going) lifts a little */
  int lifted = -1;
  if (play && n > 0 && G.m.cursor < n) {
    if (G.m.phase == PH_SHIP) lifted = G.node_at[p[G.m.cursor].cell];
    else if (G.m.phase == PH_TARGET && G.m.from >= 0) lifted = G.node_at[G.m.from];
  }
  /* the test switch for the lead boat's outline check (tests/tramontane-lead.mjs): the same frame without the ships */
  const char *no_ships = cw_test_env("TRAMONTANE_TEST_NO_SHIPS");
  bool ships_shown = !(no_ships && *no_ships == '1');
  for (int i = 0; i < SHIPS; i++) {
    t3_vec3 at = G.shown[i];
    if (i == lifted && !(G.an.on && G.an.ship == i)) at.y += G.m.phase == PH_TARGET ? 0.12f : 0.04f + 0.03f * bob;
    cw_node3d_set_position(G.ship[i], at);
    float yaw = ship_side(i) ? 3.14159265f : 0, roll = G.tip[i] * 0.35f * (ship_side(i) ? -1.0f : 1.0f);
    cw_node3d_set_rotation(G.ship[i], (t3_vec3){ 0, yaw, roll });
    float sc = 1 - 0.25f * G.tip[i];
    cw_node3d_set_scale(G.ship[i], (t3_vec3){ sc, sc, sc });
    set_visible(G.ship[i], ships_shown);
  }
  /* the cards */
  for (int c = 0; c < TM_CARDS; c++) {
    t3_vec3 at = G.card_shown[c];
    bool held = false;
    for (int q = 0; q < 2; q++)
      for (int j = 0; j < 2; j++) held = held || s->hand[q][j] == c;
    bool in_play = held || s->side == c;
    if (marks && !G.can[c].on && G.m.phase != PH_OVER && (G.m.phase == PH_SHIP || G.m.phase == PH_TARGET) && G.m.card == c) at.y += 0.10f;
    if (marks && !G.can[c].on && G.m.phase == PH_WIND && n > 0 && G.m.cursor < n && p[G.m.cursor].card == c) at.y += 0.05f + 0.03f * bob;
    cw_node3d_set_position(G.card[c], at);
    set_visible(G.card[c], in_play || G.can[c].on);
  }
  /* card frames: the winds that can be taken (dim), the one under the cursor or chosen (bright) */
  for (int i = 0; i < 3; i++) set_visible(G.card_frame[i], false);
  if (marks && n > 0) {
    int used = 1;
    if (G.m.phase == PH_WIND) {
      for (int i = 0; i < n && used < 3; i++) {
        float x, z;
        int v;
        match_card_world(s, p[i].card, &x, &z, &v);
        if (i == G.m.cursor) place(G.card_frame[0], x, TABLE_Y + 0.004f, z, 1, 1);
        else place(G.card_frame[used++], x, TABLE_Y + 0.004f, z, 1, 1);
      }
    } else if (G.m.card >= 0) {
      float x, z;
      int v;
      match_card_world(s, G.m.card, &x, &z, &v);
      place(G.card_frame[0], x, TABLE_Y + 0.004f, z, 1, 1);
    }
  }
  /* rings under the picks (SHIP, TARGET), the cursor ring, and the preview dots */
  int used = 0, sunk = 0, dots = 0;
  if (marks && n > 0 && G.m.phase != PH_WIND) {
    for (int i = 0; i < n && used < MAX_PICKS; i++) {
      if (i == G.m.cursor) continue;
      bool sink = G.m.phase == PH_TARGET && s->cell[p[i].cell] != TM_EMPTY;
      place(sink ? G.sink_ring[sunk++] : G.ring[used++], p[i].x, 0.008f, p[i].z, 1, 1);
    }
  }
  for (int i = used; i < MAX_PICKS; i++) set_visible(G.ring[i], false);
  set_visible(G.cursor_ring, false);
  for (int side = 0; side < 2; side++)
    for (int f = 0; f < 2; f++) set_visible(G.ghost[side][f], false);
  if (marks && n > 0 && G.m.cursor < n) {
    tm_move mv[TM_MAX_MOVES];
    int k = tm_moves(s, mv, TM_MAX_MOVES);
    if (G.m.phase == PH_WIND || G.m.phase == PH_SHIP) {
      /* where the wind (WIND) or the ship under the cursor (SHIP) can go */
      int card = p[G.m.cursor].card, from = G.m.phase == PH_SHIP ? p[G.m.cursor].cell : -1;
      for (int i = 0; i < k && dots < MAX_DOTS; i++) {
        if (tm_move_kind(mv[i]) != TM_MOVE_SAIL || tm_move_card(mv[i]) != card || (from >= 0 && tm_move_from(mv[i]) != from)) continue;
        float x, z;
        match_cell_world(tm_move_to(mv[i]), &x, &z);
        bool dup = false;
        for (int j = 0; j < dots && !dup; j++) {
          t3_vec3 q = cw_node3d_position(G.dot[j]);
          dup = fabsf(q.x - x) + fabsf(q.z - z) < 0.01f;
        }
        if (dup) continue;
        if (s->cell[tm_move_to(mv[i])] && sunk < MAX_PICKS) place(G.sink_ring[sunk++], x, 0.008f, z, 1, 1); /* a ship it would sink: red */
        else place(G.dot[dots++], x, 0.009f, z, 1, 1);
      }
    }
    if (G.m.phase != PH_WIND) {
      float sc = 1.06f + 0.04f * bob;
      place(G.cursor_ring, p[G.m.cursor].x, 0.011f, p[G.m.cursor].z, sc, sc);
    }
    if (G.m.phase == PH_TARGET && G.m.from >= 0) {
      int c = s->cell[G.m.from];
      cw_node g = G.ghost[tm_owner(c)][tm_is_flag(c)];
      cw_node3d_set_position(g, (t3_vec3){ p[G.m.cursor].x, SHIP_Y + 0.004f, p[G.m.cursor].z });
      cw_node3d_set_rotation(g, (t3_vec3){ 0, tm_owner(c) ? 3.14159265f : 0, 0 });
      set_visible(g, true);
    }
  }
  for (int i = dots; i < MAX_DOTS; i++) set_visible(G.dot[i], false);
  for (int i = sunk; i < MAX_PICKS; i++) set_visible(G.sink_ring[i], false);
  /* the last move's starting square */
  if (marks && G.m.has_last && tm_move_kind(G.m.last_move) == TM_MOVE_SAIL && !G.an.on) {
    float x, z;
    match_cell_world(tm_move_from(G.m.last_move), &x, &z);
    place(G.last_ring, x, 0.007f, z, 1, 1);
  } else {
    set_visible(G.last_ring, false);
  }
}

/* ── HUD ──────────────────────────────────────────────────────────────── */

static cw_color rgba(float r, float g, float b, float a) { return (cw_color){ r, g, b, a }; }

static void text(const char *s, float x, float y, float size, cw_color c, cw_text_align al) {
  cw_text_style st = { .size = size, .color = c, .align = CW_ALIGN_LEFT };
  bk_text_outline(&st); /* it sits on the table: an outline it reads against (bk_contrast.h) */
  if (al != CW_ALIGN_LEFT) {
    cw_text_metrics tm = cw_font_measure(cw_ui_font_sans(), s, &(cw_text_style){ .size = size });
    x -= al == CW_ALIGN_CENTER ? tm.width * 0.5f : tm.width;
  }
  cw_r2d_text(cw_ui_font_sans(), s, ((cw_vec2){ x, y }), &st);
}

/* a fleet is named by its colour, a person's or a computer's alike; a computer's level is a smaller word beside the
 * name, never part of it */
static const char *seat_level(int side) {
  return G.m.cpu[side] >= 0 ? cw_shell_cpu_level_label((cw_shell_cpu_level)G.m.cpu[side]) : "";
}

/* a little ship mark for the HUD: a hull and a sail */
static void ship_icon(float x, float y, float s, cw_color c, bool flag, bool afloat) {
  cw_color col = afloat ? c : rgba(1, 1, 1, 0.18f);
  cw_vec2 hull[4] = { { x - s * 0.9f, y }, { x + s * 0.9f, y }, { x + s * 0.6f, y + s * 0.45f }, { x - s * 0.6f, y + s * 0.45f } };
  cw_r2d_polygon(hull, 4, col);
  cw_vec2 sail[3] = { { x - s * 0.05f, y - s * (flag ? 1.35f : 1.1f) }, { x + s * 0.65f, y - s * 0.12f }, { x - s * 0.05f, y - s * 0.12f } };
  cw_r2d_polygon(sail, 3, col);
  if (flag) {
    cw_vec2 sail2[3] = { { x - s * 0.2f, y - s * 0.95f }, { x - s * 0.2f, y - s * 0.12f }, { x - s * 0.75f, y - s * 0.12f } };
    cw_r2d_polygon(sail2, 3, col);
    /* the lead boat flies a gold flag at its masthead, as on the chart */
    cw_vec2 mast[4] = { { x - s * 0.09f, y - s * 1.75f }, { x - s * 0.01f, y - s * 1.75f }, { x - s * 0.01f, y - s * 1.3f }, { x - s * 0.09f, y - s * 1.3f } };
    cw_r2d_polygon(mast, 4, col);
    cw_vec2 pen[3] = { { x - s * 0.01f, y - s * 1.78f }, { x + s * 0.75f, y - s * 1.62f }, { x - s * 0.01f, y - s * 1.46f } };
    cw_r2d_polygon(pen, 3, afloat ? rgba(0.98f, 0.80f, 0.32f, 1) : col);
  }
}

static void draw_panel(int side, float x, float y, float w, float s) {
  const tm_state *st = &G.m.st;
  bool turn = G.m.phase != PH_OVER && st->to_move == side;
  float h = s * 4.4f;
  cw_r2d_round_rect((cw_rect){ x, y, w, h }, s * 0.5f, 8, rgba(0.04f, 0.05f, 0.06f, turn ? 0.82f : 0.6f));
  const float *fc = art_fleet_color(side);
  cw_color fleet = rgba(fminf(1, fc[0] * 1.5f + 0.1f), fminf(1, fc[1] * 1.5f + 0.1f), fminf(1, fc[2] * 1.4f + 0.12f), 1);
  if (turn) cw_r2d_round_rect_lines((cw_rect){ x, y, w, h }, s * 0.5f, s * 0.12f, 8, rgba(0.95f, 0.80f, 0.45f, 0.95f));
  text(SIDE_NAME[side], x + s * 0.7f, y + s * 0.45f, s * 1.0f, rgba(0.97f, 0.95f, 0.90f, 1), CW_ALIGN_LEFT);
  if (*seat_level(side)) {
    float nw = cw_font_measure(cw_ui_font_sans(), SIDE_NAME[side], &(cw_text_style){ .size = s * 1.0f }).width;
    text(seat_level(side), x + s * 0.7f + nw + s * 0.5f, y + s * 0.57f, s * 0.8f, rgba(0.93f, 0.90f, 0.84f, 0.95f), CW_ALIGN_LEFT);
  }
  /* the fleet: the lead boat first, then the four boats, faded when sunk */
  int afloat = tm_ships(st, side) - (tm_flag_at(st, side) >= 0 ? 1 : 0);
  ship_icon(x + s * 1.5f, y + s * 3.25f, s * 0.75f, fleet, true, tm_flag_at(st, side) >= 0);
  for (int k = 0; k < 4; k++) ship_icon(x + s * 3.6f + (float)k * s * 1.75f, y + s * 3.25f, s * 0.6f, fleet, false, k < afloat);
  char wins[32];
  snprintf(wins, sizeof wins, "wins %d", G.m.wins[side]);
  text(wins, x + w - s * 0.7f, y + s * 2.35f, s * 0.95f, rgba(0.93f, 0.90f, 0.84f, 0.95f), CW_ALIGN_RIGHT);
}

static const char *HOW_TO[2] = {
  "Sink the other lead boat (the tall three-master with the gold flag),\n"
  "or sail your own lead boat into the other fleet's harbour, to win.\n"
  "Each turn: choose one of your two winds, then a boat, then where it sails.\n"
  "A wind card shows a boat in the middle and the squares it can reach.\n"
  "Sail onto an enemy boat to sink it. Your own boats block you.\n"
  "The wind you used goes to the other fleet; you take the waiting one.",
  "Crimson's winds lie on the left, Cobalt's on the right.\n"
  "Every card is drawn the way it works for the fleet holding it.\n"
  "The waiting wind lies beside the fleet that takes it next.\n"
  "Its pennant at the start says which fleet sails first.\n"
  "With no legal sail you still give one wind away.\n"
  "Legal choices glow; red squares sink a ship. A ghost shows the boat first.",
};

static void draw_help(cw_vec2 sz, bool in_play) {
  float s = sz.y * 0.03f;
  cw_rect r = { sz.x * 0.14f, sz.y * 0.15f, sz.x * 0.72f, sz.y * 0.64f };
  cw_r2d_round_rect(r, s, 10, rgba(0.05f, 0.07f, 0.08f, 0.93f));
  cw_r2d_round_rect_lines(r, s, s * 0.12f, 10, rgba(0.90f, 0.75f, 0.42f, 0.9f));
  text(G.help_page == 0 ? "How to play  (1 of 2)" : "The winds  (2 of 2)", r.x + s, r.y + s * 0.8f, s * 1.3f, rgba(0.98f, 0.86f, 0.55f, 1), CW_ALIGN_LEFT);
  cw_text_style st = { .size = s * 0.95f, .color = rgba(0.94f, 0.92f, 0.86f, 1) };
  const char *t = HOW_TO[G.help_page];
  for (int line = 0; *t; line++) {
    const char *end = strchr(t, '\n');
    size_t len = end ? (size_t)(end - t) : strlen(t);
    char buf[160];
    if (len >= sizeof buf) CW_FATAL("tramontane: a how-to line is too long");
    memcpy(buf, t, len);
    buf[len] = 0;
    cw_r2d_text(cw_ui_font_sans(), buf, ((cw_vec2){ r.x + s * 1.2f, r.y + s * 3.0f + (float)line * s * 1.55f }), &st);
    t += len + (end ? 1 : 0);
  }
  cw_prompt_text(cw_ui_font_sans(), "Point at anything, or move the cursor to it, for its meaning;  hold {look} to look closer", -1, (cw_vec2){ sz.x * 0.5f, r.y + s * 16.6f }, s * 0.85f,
                 rgba(0.98f, 0.86f, 0.55f, 1), CW_ALIGN_CENTER);
  cw_prompt_text(cw_ui_font_sans(), in_play ? "{left|right} page    {confirm} play" : "{ui_left|ui_right} page", -1, (cw_vec2){ sz.x * 0.5f, r.y + r.h - s * 1.8f }, s * 0.95f,
                 rgba(1, 1, 1, 0.92f), CW_ALIGN_CENTER);
}

static const char *const CREDIT_LINES[] = {
  "Rules restated in our own words; winds, ships, chart and table made for this game, in code",
  "Built with cartwheel-engine (MIT)",
  "Code: MIT",
  NULL,
};
static const bk_credits CREDITS = { .title = "Tramontane", .inspired_by = "Inspired by Onitama", .lines = CREDIT_LINES };

static void draw_hud(void) {
  cw_vec2 sz = cw_r2d_canvas_size();
  float s = sz.y * 0.026f;
  draw_panel(0, s, s, s * 13.5f, s);
  draw_panel(1, sz.x - s * 14.5f, s, s * 13.5f, s);
  const tm_state *st = &G.m.st;
  int side = st->to_move;
  bool human = G.m.cpu[side] < 0;
  char line[160];
  if (G.m.phase == PH_OVER) {
    int why = tm_end_reason(st);
    const char *w = st->result == TM_DRAW ? (why == 3 ? "A draw: the same position came up three times" : "A draw: the voyage ran its full length")
                    : st->result == TM_WIN0 ? (why == 1 ? "Crimson wins: the Cobalt lead boat is sunk" : "Crimson wins: its lead boat took the Cobalt harbour")
                                           : (why == 1 ? "Cobalt wins: the Crimson lead boat is sunk" : "Cobalt wins: its lead boat took the Crimson harbour");
    float a = fminf(G.banner_t / 0.6f, 1);
    cw_r2d_round_rect((cw_rect){ sz.x * 0.2f, sz.y * 0.40f, sz.x * 0.6f, s * 4.6f }, s * 0.6f, 8, rgba(0.04f, 0.05f, 0.06f, 0.86f * a));
    text(w, sz.x * 0.5f, sz.y * 0.40f + s * 0.8f, s * 1.4f, rgba(0.98f, 0.86f, 0.55f, a), CW_ALIGN_CENTER);
    bool any_human = G.m.cpu[0] < 0 || G.m.cpu[1] < 0;
    if (any_human && G.m.over_ticks >= 60)
      cw_prompt_text(cw_ui_font_sans(), "{confirm} play again", -1, (cw_vec2){ sz.x * 0.5f, sz.y * 0.40f + s * 2.9f }, s * 1.0f, rgba(1, 1, 1, a), CW_ALIGN_CENTER);
    return;
  }
  tm_pick p[MAX_PICKS];
  int n = match_picks(&G.m, p, MAX_PICKS);
  bool pass = n > 0 && G.m.phase == PH_WIND && p[0].move != BK_MOVE_NONE;
  if (!human) snprintf(line, sizeof line, "%s is reading the wind", SIDE_NAME[side]);
  else if (G.m.phase == PH_WIND) snprintf(line, sizeof line, pass ? "%s cannot sail: give one wind away" : "%s to sail: choose a wind", SIDE_NAME[side]);
  else if (G.m.phase == PH_SHIP) {
    /* the boat under the cursor named when it is the lead boat */
    bool lead = n > 0 && G.m.cursor < n && tm_is_flag(st->cell[p[G.m.cursor].cell]);
    snprintf(line, sizeof line, lead ? "%s on %s: choose a boat (this is your lead boat)" : "%s on %s: choose a boat", SIDE_NAME[side], tm_wind_def(G.m.card)->name);
  } else
    snprintf(line, sizeof line, tm_is_flag(st->cell[G.m.from]) ? "%s on %s: where does the lead boat sail?" : "%s on %s: where does the boat sail?", SIDE_NAME[side],
             tm_wind_def(G.m.card)->name);
  text(line, sz.x * 0.5f, s * 0.9f, s * 1.15f, rgba(0.98f, 0.95f, 0.88f, 1), CW_ALIGN_CENTER);
  if (G.last_label[0]) text(G.last_label, sz.x * 0.5f, s * 2.55f, s * 0.9f, rgba(0.92f, 0.92f, 0.88f, 0.95f), CW_ALIGN_CENTER);
  if (human && !G.m.help) {
    const char *prompt = pass ? "{left|right} {up|down} choose a wind    {confirm} give it away"
                         : G.m.phase == PH_WIND ? "{up|down} choose a wind    {confirm} take it    {help} rules"
                         : G.m.phase == PH_SHIP ? "{left|right} {up|down} choose a boat    {confirm} take it    {back} another wind"
                                                : "{left|right} {up|down} choose a square    {confirm} sail    {back} another boat";
    cw_r2d_round_rect((cw_rect){ sz.x * 0.18f, sz.y - s * 3.0f, sz.x * 0.64f, s * 1.9f }, s * 0.5f, 8, rgba(0.03f, 0.04f, 0.05f, 0.6f));
    cw_prompt_text(cw_ui_font_sans(), prompt, match_seat_of_side(&G.m, side), (cw_vec2){ sz.x * 0.5f, sz.y - s * 2.55f }, s * 0.95f, rgba(1, 1, 1, 0.95f), CW_ALIGN_CENTER);
  }
}

/* the tooltips: where things are this frame, for tips.c */
static void draw_tips(bool on, float dt) {
  cw_view3d views[1];
  if (!on || cw_canvas_views3d(G.tree, views, 1) < 1) {
    tm_tips_hide(dt);
    return;
  }
  cw_vec2 sz = cw_r2d_canvas_size();
  float s = sz.y * 0.026f;
  static tm_tips_view v;
  v.view = views[0];
  v.pick_px = G.pick_px;
  for (int c = 0; c < TM_CARDS; c++) v.card_at[c] = G.card_shown[c], v.card_face[c] = G.card_face[c];
  for (int i = 0; i < SHIPS; i++) v.ship_at[i] = G.shown[i], v.ship_cell[i] = G.ship_cell[i];
  v.panel[0] = (cw_rect){ s, s, s * 13.5f, s * 4.4f };
  v.panel[1] = (cw_rect){ sz.x - s * 14.5f, s, s * 13.5f, s * 4.4f };
  v.unit = s;
  v.seat_label[0] = SIDE_NAME[0], v.seat_label[1] = SIDE_NAME[1];
  tm_tips_draw(&G.m, &v, dt);
}

static void how_to_play(cw_vec2 canvas, void *user) {
  (void)user;
  draw_help(canvas, false);
}

static void menu_update(cw_shell_screen screen, void *user) {
  (void)user;
  if (screen == CW_SHELL_TITLE) {
    G.help_page = 0;
    if (TRAMONTANE_AUTO && !G.started_by_env && !(cw_test_env("TRAMONTANE_SEATS") && *cw_test_env("TRAMONTANE_SEATS"))) {
      int cpu[2] = { 2, 1 };
      G.started_by_env = true;
      cw_shell_start_seats(2, cpu);
    }
  }
  if (screen == CW_SHELL_PAGE && cw_shell_page() == 0) {
    static cw_action left = -1, right = -1;
    if (left < 0) left = cw_action_find("ui_left"), right = cw_action_find("ui_right");
    if (left < 0 || right < 0) CW_FATAL("tramontane: the shell's ui_left / ui_right actions are missing");
    for (int p = 0; p < CW_INPUT_MAX_PLAYERS; p++) {
      if (cw_action_just_pressed(p, right)) G.help_page = 1;
      if (cw_action_just_pressed(p, left)) G.help_page = 0;
    }
  }
}

static const bk_title TITLE = { .test_env = "TRAMONTANE_SEATS", .credits = &CREDITS, .how_to_play = how_to_play, .menu_update = menu_update };

static void render(void *user, double alpha) {
  bk_prompt_pad(); /* a keyboard or mouse seat reads the pad's glyphs: the game binds no keys */
  (void)user, (void)alpha;
  static double last = 0;
  double now = cw_time();
  float dt = last > 0 ? (float)(now - last) : 1.0f / 60;
  last = now;
  update_view(fminf(dt, 0.1f));
  cw_r2d_begin(&(cw_r2d_pass_desc){ .clear = false });
  cw_vec2 sz = cw_r2d_canvas_size();
  bool play = cw_shell_screen_now() == CW_SHELL_PLAY;
  G.banner_t += fminf(dt, 0.1f);
  if (play && cw_shell_hud_shown() && !bk_hud_hidden()) {
    draw_hud();
    if (bk_rules_begin(G.m.help)) draw_help(sz, true), bk_rules_end(); /* the card grows out of its hint (bk_rules.h) */
  }
  draw_tips(play && cw_shell_hud_shown() && !bk_hud_hidden() && !G.m.help && G.m.phase != PH_OVER, fminf(dt, 0.1f));
  cw_r2d_end();
  cw_shell_draw();
}

/* ── init ─────────────────────────────────────────────────────────────── */

static void build_scene(void) {
  G.tree = cw_scene_app_tree();
  G.world = cw_node_get(cw_tree_root(G.tree), "World");
  G.cam = cw_node_get(G.world, "Camera");
  /* the table: walnut planks; the chart in a raised wooden frame with brass corners */
  box_node("Table", (t3_vec3){ 0, -0.31f, 0 }, (t3_vec3){ 60, 0.5f, 40 }, 0.20f, 0.11f, 0.06f, 0.62f, 0);
  {
    t3_material *wood = t3_mesh_standard_material_new(0xffffff), *sea = t3_mesh_standard_material_new(0xffffff);
    wood->vertex_colors = sea->vertex_colors = true;
    wood->metalness = sea->metalness = 0;
    wood->roughness = 0.55f, sea->roughness = 0.92f;
    t3_geometry *wg = art_wood_top_geometry(30, 20, 0.9f), *cg = art_chart_geometry();
    cw_node3d_set_position(proc_node("TableTop", wg, wood, false), (t3_vec3){ 0, -0.05f, 0 });
    proc_node("Chart", cg, sea, false);
    t3_release(wg), t3_release(cg), t3_release(wood), t3_release(sea);
    const float E = 2.5f, T = 0.22f;
    box_node("FrameN", (t3_vec3){ 0, -0.02f, -E - T * 0.5f }, (t3_vec3){ 2 * E + 2 * T, 0.12f, T }, 0.36f, 0.21f, 0.11f, 0.5f, 0);
    box_node("FrameS", (t3_vec3){ 0, -0.02f, E + T * 0.5f }, (t3_vec3){ 2 * E + 2 * T, 0.12f, T }, 0.36f, 0.21f, 0.11f, 0.5f, 0);
    box_node("FrameW", (t3_vec3){ -E - T * 0.5f, -0.02f, 0 }, (t3_vec3){ T, 0.12f, 2 * E }, 0.36f, 0.21f, 0.11f, 0.5f, 0);
    box_node("FrameE", (t3_vec3){ E + T * 0.5f, -0.02f, 0 }, (t3_vec3){ T, 0.12f, 2 * E }, 0.36f, 0.21f, 0.11f, 0.5f, 0);
    box_node("Base", (t3_vec3){ 0, -0.04f, 0 }, (t3_vec3){ 2 * E + 0.1f, 0.06f, 2 * E + 0.1f }, 0.05f, 0.12f, 0.14f, 0.9f, 0);
    for (int k = 0; k < 4; k++) {
      float x = (k & 1 ? 1 : -1) * (E + T * 0.5f), z = (k & 2 ? 1 : -1) * (E + T * 0.5f);
      char nm[16];
      snprintf(nm, sizeof nm, "Corner%d", k);
      box_node(nm, (t3_vec3){ x, 0.0f, z }, (t3_vec3){ T + 0.04f, 0.13f, T + 0.04f }, 0.80f, 0.62f, 0.30f, 0.35f, 0.8f);
    }
  }
  /* the ships */
  t3_geometry *geo[2][2];
  t3_material *mat = t3_mesh_standard_material_new(0xffffff), *gmat[2];
  mat->vertex_colors = true;
  mat->roughness = 0.6f;
  mat->metalness = 0;
  for (int side = 0; side < 2; side++) {
    geo[side][0] = art_ship_geometry(side, false);
    geo[side][1] = art_ship_geometry(side, true);
    gmat[side] = t3_mesh_standard_material_new(0xffffff);
    gmat[side]->vertex_colors = true;
    gmat[side]->transparent = true;
    gmat[side]->opacity = 0.5f;
    gmat[side]->depth_write = false;
  }
  for (int i = 0; i < SHIPS; i++) {
    char nm[16];
    snprintf(nm, sizeof nm, "Ship%d", i);
    int side = ship_side(i);
    G.ship[i] = proc_node(nm, geo[side][i == side * 5], mat, true);
  }
  for (int side = 0; side < 2; side++)
    for (int f = 0; f < 2; f++) {
      char nm[16];
      snprintf(nm, sizeof nm, "Ghost%d%d", side, f);
      G.ghost[side][f] = proc_node(nm, geo[side][f], gmat[side], false);
      set_visible(G.ghost[side][f], false);
    }
  for (int side = 0; side < 2; side++) t3_release(geo[side][0]), t3_release(geo[side][1]), t3_release(gmat[side]);
  t3_release(mat);
  /* the cards */
  bk_cards_init(G.tree, paint, NULL);
  for (int c = 0; c < TM_CARDS; c++) {
    char nm[16];
    snprintf(nm, sizeof nm, "Card%d", c);
    G.card[c] = bk_card_new(G.world, nm, &(bk_card_desc){ .width = CARD_W, .height = CARD_H, .thickness = 0.03f, .corner = 0.12f, .front = face_of(c, 0),
                                                          .back = BK_FACE_BACK, .face_px = 512 });
    G.card_face[c] = face_of(c, 0);
    set_visible(G.card[c], false);
  }
  /* markers */
  G.ring_mat = flat_mat(1.0f, 0.78f, 0.30f, 1);
  G.sink_mat = flat_mat(1.0f, 0.30f, 0.22f, 1);
  G.cursor_mat = flat_mat(1.0f, 0.98f, 0.90f, 1);
  G.dot_mat = flat_mat(1.0f, 0.85f, 0.45f, 0.85f);
  G.last_mat = flat_mat(0.55f, 0.78f, 0.90f, 1);
  G.frame_mat = flat_mat(1.0f, 0.92f, 0.62f, 1);
  G.frame_dim_mat = flat_mat(0.85f, 0.62f, 0.25f, 1);
  t3_geometry *ring = art_rect_ring_geometry(0.46f, 0.46f, 0.06f), *fat = art_rect_ring_geometry(0.5f, 0.5f, 0.09f), *dot = art_disc_geometry(0.13f);
  t3_geometry *frame = art_rect_ring_geometry(CARD_W * 0.5f + 0.12f, CARD_H * 0.5f + 0.12f, 0.08f);
  for (int i = 0; i < MAX_PICKS; i++) {
    char nm[16];
    snprintf(nm, sizeof nm, "Ring%d", i);
    G.ring[i] = proc_node(nm, ring, G.ring_mat, false);
    set_visible(G.ring[i], false);
    snprintf(nm, sizeof nm, "Sink%d", i);
    G.sink_ring[i] = proc_node(nm, ring, G.sink_mat, false);
    set_visible(G.sink_ring[i], false);
  }
  for (int i = 0; i < MAX_DOTS; i++) {
    char nm[16];
    snprintf(nm, sizeof nm, "Dot%d", i);
    G.dot[i] = proc_node(nm, dot, G.dot_mat, false);
    set_visible(G.dot[i], false);
  }
  G.cursor_ring = proc_node("Cursor", fat, G.cursor_mat, false);
  G.last_ring = proc_node("Last", ring, G.last_mat, false);
  for (int i = 0; i < 3; i++) {
    char nm[16];
    snprintf(nm, sizeof nm, "CardFrame%d", i);
    G.card_frame[i] = proc_node(nm, frame, i == 0 ? G.frame_mat : G.frame_dim_mat, false);
    set_visible(G.card_frame[i], false);
  }
  set_visible(G.cursor_ring, false);
  set_visible(G.last_ring, false);
  t3_release(ring), t3_release(fat), t3_release(dot), t3_release(frame);
  /* the camera: fixed over the chart and close, the chart taking the middle of the frame and the winds on both sides
   * filling it out to the edges (the chart is 1.4 times the share of the frame it had at 13.6 / 8.15) */
  cw_node3d_set_position(G.cam, (t3_vec3){ 0, 12.6f, 5.6f });
  cw_node3d_look_at(G.cam, (t3_vec3){ 0, 0, -0.9f }, (t3_vec3){ 0, 1, 0 });
}

static void init(void *user) {
  (void)user;
  cw_shell_desc d = { .title = "Tramontane", .subtitle = "sail by the winds you hold", .max_players = 2, .cpu_seats = true, .hot_seats = true,
                      .start = start, .pause_items = { "How to play" }, .pause_item = pause_item };
  const char *names[4] = { SIDE_NAME[0], SIDE_NAME[1], NULL, NULL };
  cw_color cols[4] = { { 0.80f, 0.22f, 0.18f, 1 }, { 0.22f, 0.42f, 0.85f, 1 }, { 1, 1, 1, 1 }, { 1, 1, 1, 1 } };
  bk_lobby_desc(&d, 2, names, cols);
  d.title = "Tramontane", d.subtitle = "sail by the winds you hold", d.start = start, d.pause_items[0] = "How to play", d.pause_item = pause_item;
  bk_title_desc(&d, &TITLE);
  cw_shell_init(&d);
  cw_input_pointer_channel(true);
  match_bind_actions(G.act);
  tm_tips_init(G.act);
  build_scene();
  ts_sound_init();
  tm_state s;
  tm_init_dealt(&s, 0, 1, 2, 3, 4);
  G.m.st = s;
  ships_from_state(&s);
  bk_deltas_init(&G.deltas);
  cw_debug_i32("game.turn", &G.turn);
  cw_debug_i32("game.ply", &G.ply);
  cw_debug_i32("game.result", &G.result);
  cw_debug_i32("game.end_reason", &G.end_reason);
  cw_debug_i32("game.phase", &G.phase);
  cw_debug_i32("game.picks", &G.picks);
  cw_debug_i32("game.cursor", &G.cursor);
  cw_debug_i32("game.card", &G.card_sel);
  cw_debug_field("game.hands", G.hands, CW_DBG_I32, 5);
  cw_debug_field("game.wins", G.m.wins, CW_DBG_I32, 3);
  cw_debug_i32("game.games", &G.m.games);
  cw_debug_i32("game.snd_kinds", &G.snd_kinds);
  cw_debug_i32("game.snd_plays", &G.snd_plays);
  cw_debug_i32("game.cpu_moves", &G.m.cpu_moves);
  cw_debug_i32("game.human_moves", &G.m.human_moves);
  cw_debug_i32("game.stray", &G.m.stray);
  cw_debug_i32("game.ticks", &G.ticks);
  cw_debug_i32("game.state_hash", &G.state_hash);
  cw_debug_i32("game.help", &G.m.help);
  cw_debug_i32("game.help_page", &G.help_page);
  cw_debug_i32("game.replaying", &G.replaying);
  cw_debug_i32("game.replay_done", &G.replay_done);
  cw_debug_i32("game.replay_match", &G.replay_match);
  cw_debug_i32("game.replay_hash_match", &G.replay_hash_match);
  cw_debug_i32("game.pointer_picks", &G.pointer_picks);
  cw_debug_field("game.pick_px", G.pick_px, CW_DBG_F32, 64);
  cw_debug_field("game.pick_code", G.pick_code, CW_DBG_I32, 32);
  cw_debug_i32("game.newcomer_moves", &NB.moves);
  cw_debug_i32("game.newcomer_kinds", &NB.kinds);
  cw_debug_field("game.person_kinds", G.person_kinds, CW_DBG_I32, MT_COUNT);
  cw_debug_command("setup", "setup moves|pass: go on from a test position, Crimson to choose (moves: sail, sink or reach the harbour; pass: only a pass)", cmd_setup);
  cw_debug_command("replay", "replay: replay the match from its start out of its own recording, then compare (game.replay_match)", cmd_replay);
}

cw_app_desc cw_main(int argc, char **argv) {
  (void)argc, (void)argv;
  static cw_app_desc base = { .title = "Tramontane", .width = 1280, .height = 720, .init = init, .fixed_update = fixed_update, .render = render, .debug = true };
  base.save = cw_shell_save_region();
  base.save_size = cw_shell_save_region_size();
  return cw_scene_app("main.cwscene", &base);
}
