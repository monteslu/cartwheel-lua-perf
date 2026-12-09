/* Tramontane tooltips (bk_tip.h): whatever a person's cursor is on, or the pointer rests on, in words beside it.
 *
 * The inventory (KINDS):
 *   wind    a wind card (in a fleet's hand or waiting): its arrows as its holder sails them, whose it is, where it
 *           goes next, its pennant (its face, close up)
 *   ship    a ship on the chart or sunk beside it: whose, flagship or cutter, what it is for, where each of its
 *           fleet's winds can take it now
 *   square  a square of the chart: open water or a harbour, and what sailing there does when it is on offer
 *   seat    a fleet's panel: who sails it, ships afloat, wins
 *   fleet   the ship marks in a panel: the flagship and cutters afloat or sunk
 *   wins    a fleet's wins this match
 *
 * Tramontane's cursor is its own (match.c's picks), so the kit's select here only mirrors it: its targets are the
 * picks at their canvas points and the person's target is placed on the match's cursor each frame. It is never fed
 * or ticked: the match reads its own actions as before. */
#include "tips.h"

#include <math.h>
#include <stdio.h>
#include <string.h>

#include "art.h"
#include "boardkit/bk_select.h"
#include "boardkit/bk_tip.h"
#include "cartwheel/debug.h"
#include "cartwheel/render2d.h"

static const char *const KINDS[] = { "wind", "ship", "square", "seat", "fleet", "wins", NULL };
static const char *const FACES[] = { "wind", NULL };
static const char *const SIDE[2] = { "Crimson", "Cobalt" };

enum { TH_PICK, TH_CARD, TH_SHIP, TH_CELL, TH_SEAT, TH_FLEET, TH_WINS };
typedef struct thing { int16_t what, a; } thing;

static struct {
  bk_tip *tip;
  bk_select *sel;
  const tm_match *m;
  const tm_tips_view *v;
  tm_pick picks[MAX_PICKS];
  int npicks;
  thing reg[BK_TIP_REGIONS_MAX];
  int nreg;
} T;


/* the rules in words (bk_tip_rule_expect): every face with a rule says it in words, from the rules' own data; the
 * kit's control BK_TIP_DROP_RULE=<item> leaves one item's rule words out, which must fail */
static const char *rule_item(int id) {
  static char b[16];
  snprintf(b, sizeof b, "wind%d", id);
  return b;
}
static bool drop_rule(int id) { return bk_tip_rule_dropped(rule_item(id)); }

static cw_vec2 screen(t3_vec3 p) { return cw_camera3d_world_to_screen(T.v->view.camera, T.v->view.rect, p, NULL); }
static cw_rect box_of(t3_vec3 c, float hx, float hz) {
  cw_vec2 a = screen((t3_vec3){ c.x - hx, c.y, c.z - hz }), b = screen((t3_vec3){ c.x + hx, c.y, c.z + hz });
  cw_vec2 d = screen((t3_vec3){ c.x - hx, c.y, c.z + hz }), e = screen((t3_vec3){ c.x + hx, c.y, c.z - hz });
  float x0 = fminf(fminf(a.x, b.x), fminf(d.x, e.x)), x1 = fmaxf(fmaxf(a.x, b.x), fmaxf(d.x, e.x));
  float y0 = fminf(fminf(a.y, b.y), fminf(d.y, e.y)), y1 = fmaxf(fmaxf(a.y, b.y), fmaxf(d.y, e.y));
  return cw_rect_make(x0, y0, x1 - x0, y1 - y0);
}
static cw_color fleet_rgb(int side) {
  const float *c = art_fleet_color(side);
  return (cw_color){ c[0], c[1], c[2], 1 };
}
static int ship_side(int ship) { return ship < 5 ? 0 : 1; }
static bool ship_flag(int ship) { return ship == 0 || ship == 5; }
static int ship_on(int cell) {
  for (int i = 0; i < TM_TIP_SHIPS; i++)
    if (T.v->ship_cell[i] == cell) return i;
  return -1;
}
static bool in_hand(const tm_state *s, int card, int *side) {
  for (int p = 0; p < 2; p++)
    for (int j = 0; j < 2; j++)
      if (s->hand[p][j] == card) { *side = p; return true; }
  return false;
}

/* one arrow in words, as the holder sails it: "1 forward and 1 left" */
static void arrow_words(int dx, int dy, char *buf, size_t cap) {
  char a[32] = "", b[32] = "";
  if (dy) snprintf(a, sizeof a, "%d %s", dy > 0 ? dy : -dy, dy > 0 ? "forward" : "back");
  if (dx) snprintf(b, sizeof b, "%d %s", dx > 0 ? dx : -dx, dx > 0 ? "right" : "left");
  snprintf(buf, cap, "%s%s%s", a, a[0] && b[0] ? " and " : "", b);
}

/* a wind's arrows in words, from the rules' own table */
static void wind_moves(int card, char *moves, size_t cap) {
  const tm_wind *w = tm_wind_def(card);
  moves[0] = 0;
  for (int k = 0; k < w->n; k++) {
    char a[40];
    arrow_words(w->d[k][0], w->d[k][1], a, sizeof a);
    snprintf(moves + strlen(moves), cap - strlen(moves), "%s%s", k ? "; " : "", a);
  }
}

static void say_wind(const tm_state *s, int card, bk_tip_text *t) {
  const tm_wind *w = tm_wind_def(card);
  int side = -1;
  t->kind = "wind";
  bk_tip_title(t, "%s wind", w->name);
  char moves[112];
  wind_moves(card, moves, sizeof moves);
  if (!drop_rule(card)) bk_tip_line(t, "Sails a ship %s", moves);
  if (in_hand(s, card, &side)) {
    t->accent = fleet_rgb(side);
    bk_tip_line(t, "%s's; once used it goes to %s", SIDE[side], SIDE[1 - side]);
  } else if (s->side == card) bk_tip_line(t, "Waiting: %s takes it after the next sail", SIDE[s->to_move]);
  if (s->ply == 0) bk_tip_line(t, "Pennant %s: if it waits first, %s sails first", SIDE[w->pennant], SIDE[w->pennant]);
  bk_tip_card(t, T.v->card_face[card]);
  t->face_aspect = CARD_W / CARD_H;
}

/* squares a ship's fleet can reach with each of its winds now: "Crane 2, Ox none" */
static void ship_reach(const tm_state *s, int ship, bk_tip_text *t) {
  int side = ship_side(ship), from = T.v->ship_cell[ship];
  char b[112] = "";
  for (int j = 0; j < 2; j++) {
    int card = s->hand[side][j], n = 0, sink = 0;
    const tm_wind *w = tm_wind_def(card);
    for (int k = 0; k < w->n; k++) {
      int to = tm_target(side, card, k, from);
      if (to < 0 || tm_owner(s->cell[to]) == side) continue;
      n++, sink += tm_owner(s->cell[to]) == 1 - side;
    }
    char one[48];
    if (sink) snprintf(one, sizeof one, "%s %d (sinks %d)", w->name, n, sink);
    else if (n) snprintf(one, sizeof one, "%s %d", w->name, n);
    else snprintf(one, sizeof one, "%s none", w->name);
    snprintf(b + strlen(b), sizeof b - strlen(b), "%s%s", j ? ", " : "", one);
  }
  bk_tip_line(t, "Squares it can sail to: %s", b);
}

static void say_ship(const tm_state *s, int ship, bk_tip_text *t) {
  int side = ship_side(ship), cell = T.v->ship_cell[ship];
  t->kind = "ship";
  t->accent = fleet_rgb(side);
  bk_tip_title(t, "%s %s%s", SIDE[side], ship_flag(ship) ? "lead boat" : "boat", cell < 0 ? ", sunk" : "");
  if (ship_flag(ship)) {
    bk_tip_line(t, "Lose it and %s loses", SIDE[side]);
    bk_tip_line(t, "Sail it into the %s harbour to win", SIDE[1 - side]);
  } else bk_tip_line(t, "Sails by the winds like the lead boat; sinks an enemy boat by sailing onto it");
  if (cell < 0) {
    bk_tip_line(t, "Out of the game");
    return;
  }
  ship_reach(s, ship, t);
  if (T.m->phase == PH_SHIP && s->to_move == side)
    for (int i = 0; i < T.npicks; i++)
      if (T.picks[i].cell == cell) bk_tip_line(t, "Choose it to sail by %s", tm_wind_def(T.m->card)->name);
}

static void say_cell(const tm_state *s, int cell, bk_tip_text *t) {
  t->kind = "square";
  int h = cell == tm_harbour(0) ? 0 : cell == tm_harbour(1) ? 1 : -1;
  if (h >= 0) {
    t->accent = fleet_rgb(h);
    bk_tip_title(t, "%s's harbour", SIDE[h]);
    bk_tip_line(t, "%s wins by sailing its lead boat in here", SIDE[1 - h]);
  } else bk_tip_title(t, "Open water");
  int o = tm_owner(s->cell[cell]);
  if (o >= 0) bk_tip_line(t, "%s's %s stands here", SIDE[o], tm_is_flag(s->cell[cell]) ? "lead boat" : "boat");
  else bk_tip_line(t, "Empty");
  if (T.m->phase == PH_TARGET)
    for (int i = 0; i < T.npicks; i++)
      if (T.picks[i].cell == cell) {
        tm_move mv = T.picks[i].move;
        int from = tm_move_from(mv), cap = tm_move_captured(mv);
        bool flag = tm_is_flag(s->cell[from]);
        bk_tip_line(t, "On offer: the %s %s sails here by %s", SIDE[s->to_move], flag ? "lead boat" : "boat", tm_wind_def(tm_move_card(mv))->name);
        if (cap) bk_tip_line(t, "It sinks the %s %s", SIDE[1 - s->to_move], tm_is_flag(cap) ? "lead boat: that wins" : "boat");
        else if (flag && cell == tm_harbour(1 - s->to_move)) bk_tip_line(t, "It takes the harbour: that wins");
      }
}

static void say_pick(const tm_state *s, int i, bk_tip_text *t) {
  const tm_pick *p = &T.picks[i];
  if (T.m->phase == PH_WIND) {
    say_wind(s, p->card, t);
    if (p->move != BK_MOVE_NONE) bk_tip_line(t, "No sail is possible: choose it to give it away");
  } else if (T.m->phase == PH_SHIP) {
    int ship = ship_on(p->cell);
    if (ship >= 0) say_ship(s, ship, t);
    else say_cell(s, p->cell, t);
  } else say_cell(s, p->cell, t);
}

static bool say(thing x, bk_tip_text *t) {
  const tm_state *s = &T.m->st;
  switch (x.what) {
  case TH_PICK: say_pick(s, x.a, t); return true;
  case TH_CARD: say_wind(s, x.a, t); return true;
  case TH_SHIP: say_ship(s, x.a, t); return true;
  case TH_CELL: say_cell(s, x.a, t); return true;
  case TH_SEAT: {
    int side = x.a;
    t->kind = "seat";
    t->accent = fleet_rgb(side);
    bk_tip_title(t, "%s fleet%s", SIDE[side], s->to_move == side && T.m->phase != PH_OVER ? ", to sail" : "");
    bk_tip_line(t, "Sailed by %s", T.v->seat_label[side]);
    bk_tip_line(t, "Ships afloat: %d of 5", tm_ships(s, side));
    bk_tip_line(t, "Winds in hand: %s and %s", tm_wind_def(s->hand[side][0])->name, tm_wind_def(s->hand[side][1])->name);
    bk_tip_line(t, "Wins this match: %d", T.m->wins[side]);
    return true;
  }
  case TH_FLEET: {
    int side = x.a, flag = tm_flag_at(s, side) >= 0, cut = tm_ships(s, side) - flag;
    t->kind = "fleet";
    t->accent = fleet_rgb(side);
    bk_tip_title(t, "%s's ships", SIDE[side]);
    bk_tip_line(t, "Lead boat %s (the tall three-master): lose it and the game is lost", flag ? "afloat" : "sunk");
    bk_tip_line(t, "Boats afloat: %d of 4 (faded marks are sunk)", cut);
    return true;
  }
  default: {
    int side = x.a;
    t->kind = "wins";
    t->accent = fleet_rgb(side);
    bk_tip_title(t, "%s's wins: %d", SIDE[side], T.m->wins[side]);
    bk_tip_line(t, "Games won this match; %d drawn", T.m->wins[2]);
    bk_tip_line(t, "A game is won by sinking the other lead boat or taking its harbour");
    return true;
  }
  }
}

static bool describe(int th, bk_tip_text *t, void *user) {
  (void)user;
  if (!T.m || !T.v) { t->absent = true; return false; }
  if (th >= BK_TIP_REGION) {
    int id = th - BK_TIP_REGION;
    if (id >= T.nreg) { t->absent = true; return false; }
    return say(T.reg[id], t);
  }
  if (th >= T.npicks) { t->absent = true; return false; }
  return say((thing){ TH_PICK, (int16_t)th }, t);
}

static void region(thing x, cw_rect r) {
  if (!(r.w > 0) || !(r.h > 0)) return;
  cw_vec2 sz = cw_r2d_canvas_size();
  if (r.x + r.w < 0 || r.y + r.h < 0 || r.x > sz.x || r.y > sz.y) return;
  if (T.nreg >= BK_TIP_REGIONS_MAX) CW_FATAL("tramontane: more than %d tooltip regions", BK_TIP_REGIONS_MAX);
  T.reg[T.nreg] = x;
  bk_tip_region(T.tip, T.nreg++, r);
}

void tm_tips_init(const cw_action act[A_COUNT]) {
  T.sel = bk_select_new(&(bk_select_desc){ .left = act[A_LEFT], .right = act[A_RIGHT], .up = act[A_UP], .down = act[A_DOWN], .confirm = act[A_CONFIRM],
                                           .back = act[A_BACK] });
  T.tip = bk_tip_new(&(bk_tip_desc){ .describe = describe, .kinds = KINDS, .face_kinds = FACES, .radius = 40 });
}

static void audit_rules(const tm_state *s) {
  bk_tip_rules_reset();
  for (int c = 0; c < TM_CARDS; c++) {
    bk_tip_text t;
    char moves[112];
    memset(&t, 0, sizeof t);
    say_wind(s, c, &t);
    wind_moves(c, moves, sizeof moves);
    bk_tip_rule_expect(&t, rule_item(c), moves);
  }
}

void tm_tips_hide(float dt) {
  T.nreg = 0, T.npicks = 0;
  if (T.tip) bk_tip_hide(T.tip, dt);
}

void tm_tips_draw(const tm_match *m, const tm_tips_view *v, float dt) {
  T.m = m, T.v = v;
  T.nreg = 0;
  const tm_state *s = &m->st;
  cw_vec2 sz = cw_r2d_canvas_size();
  T.npicks = match_picks(m, T.picks, MAX_PICKS);
  if (bk_tip_rules_on()) audit_rules(s);
  /* the kit's cursor mirrors the match's: the picks at their canvas points */
  t3_vec3 pts[MAX_PICKS];
  for (int i = 0; i < T.npicks; i++) pts[i] = (t3_vec3){ v->pick_px[2 * i], v->pick_px[2 * i + 1], 0 };
  cw_cursors_set_points(bk_select_cursors(T.sel), pts, T.npicks);
  /* the table: the squares, the winds in play, then the ships (later wins under the pointer) */
  for (int c = 0; c < TM_CELLS; c++) {
    float x, z;
    match_cell_world(c, &x, &z);
    region((thing){ TH_CELL, (int16_t)c }, box_of((t3_vec3){ x, 0, z }, 0.47f, 0.47f));
  }
  for (int c = 0; c < TM_CARDS; c++) {
    int side;
    if (!in_hand(s, c, &side) && s->side != c) continue;
    region((thing){ TH_CARD, (int16_t)c }, box_of(v->card_at[c], CARD_W * 0.5f, CARD_H * 0.5f));
  }
  for (int i = 0; i < TM_TIP_SHIPS; i++) {
    t3_vec3 a = v->ship_at[i];
    region((thing){ TH_SHIP, (int16_t)i }, box_of((t3_vec3){ a.x, a.y + 0.15f, a.z }, 0.36f, 0.36f));
  }
  /* the panels: the whole panel, then the fleet's marks and the wins in it */
  float u = v->unit;
  for (int side = 0; side < 2; side++) {
    cw_rect r = v->panel[side];
    region((thing){ TH_SEAT, (int16_t)side }, r);
    region((thing){ TH_FLEET, (int16_t)side }, cw_rect_make(r.x + u * 0.5f, r.y + u * 2.1f, u * 9.0f, u * 2.0f));
    region((thing){ TH_WINS, (int16_t)side }, cw_rect_make(r.x + r.w - u * 4.0f, r.y + u * 2.2f, u * 3.6f, u * 1.4f));
  }
  bool person = m->phase != PH_OVER && !match_cpu_turn(m);
  int seat = person ? match_seat_of_side(m, s->to_move) : -1;
  if (seat >= 0) {
    bk_select_place(T.sel, seat, m->cursor < T.npicks ? m->cursor : -1);
    bk_tip_keepout(T.tip, v->panel[s->to_move]);
  }
  bk_tip_keepout(T.tip, cw_rect_make(sz.x * 0.18f, sz.y - u * 3.0f, sz.x * 0.64f, u * 1.9f)); /* the prompt */
  bk_tip_keepout(T.tip, cw_rect_make(sz.x * 0.3f, 0, sz.x * 0.4f, u * 3.6f));                 /* whose turn, the last move */
  bk_tip_draw(T.tip, T.sel, seat, dt);
}
