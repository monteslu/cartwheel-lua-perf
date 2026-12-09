/* Tramontane: the match. Seats, turns, what the cursor can point at, the CPU seats, the result.
 *
 * Every seat is read through actions only (cartwheel/input.h): a person's pad, keyboard or pointer, or a CPU that
 * presses the same actions with cw_input_set_actions. So the recording, a replay and the input hash carry every
 * move, the CPUs' included.
 *
 * A turn is three picks: WIND (one of the two winds in hand: its reachable squares glow on the chart), SHIP (one of
 * your ships that wind can sail) and TARGET (where it goes: the legal squares light up and a ghost shows the ship
 * there). Confirm takes the pick, back returns to the pick before. With no legal sail the WIND pick gives the wind
 * up (a pass). The d-pad hops to the nearest pick in that direction; the shoulders step through the picks in order.
 * A pointer click on a pick takes it straight away (action `point`, whose strength carries the pick's index, so it
 * is recorded like any press). */
#ifndef TRAMONTANE_MATCH_H
#define TRAMONTANE_MATCH_H

#include "rules.h"

#include "cartwheel/input.h"

enum { A_LEFT, A_RIGHT, A_UP, A_DOWN, A_CONFIRM, A_BACK, A_NEXT, A_PREV, A_HELP, A_POINT, A_COUNT };
enum { PH_WIND = 1, PH_SHIP, PH_TARGET, PH_OVER };
#define MAX_PICKS 32

/* one thing the cursor can point at */
typedef struct tm_pick {
  int32_t card;   /* the wind (WIND: the one picked; SHIP / TARGET: the chosen one) */
  int32_t cell;   /* SHIP: the ship's square; TARGET: the destination; WIND: -1 */
  float x, z;     /* where it is on the table (world metres), for the d-pad and the pointer */
  float hw, hd;   /* half its width and depth on the table: a click inside picks it */
  tm_move move;   /* TARGET (and a WIND pass): the move it makes */
} tm_pick;

typedef struct tm_match {
  tm_state st;
  int32_t seats;       /* 1 or 2 (a lone player gets a CPU opponent) */
  int32_t cpu[2];      /* -1 a person, else the CPU's level */
  int32_t phase;
  int32_t help;
  int32_t cursor;
  int32_t card, from;  /* the chosen wind and ship in SHIP / TARGET */
  int32_t over_ticks;
  int32_t wins[3];     /* Crimson, Cobalt, draws */
  int32_t games;
  int32_t cpu_moves, human_moves, stray;
  int32_t has_last;
  tm_move last_move;
  int32_t last_mover;
  uint64_t seed;
  int32_t auto_rematch;
  int32_t pad_;
} tm_match;

typedef struct tm_match_events {
  bool moved;
  tm_move move;
  tm_state before;
  bool game_over;
  bool started;
} tm_match_events;

void match_bind_actions(cw_action act[A_COUNT]);
bool match_cpu_thinking(int side);
tm_move match_cpu_intent(int side);
void match_start(tm_match *m, int seats, const int32_t cpu[2], uint64_t seed, bool autoplay);
void match_new_game(tm_match *m);
void match_tick(tm_match *m, const cw_action act[A_COUNT], tm_match_events *ev);
int match_picks(const tm_match *m, tm_pick *out, int cap);

/* the layout on the table (world metres), shared by the view */
#define TM_CELL_SIZE 1.0f
void match_cell_world(int cell, float *x, float *z);
/* where a wind card lies: in a fleet's hand (slot 0 or 1), or waiting beside the fleet that takes it next */
#define CARD_W 1.64f
#define CARD_H 2.16f
void match_hand_world(int side, int slot, float *x, float *z);
void match_wait_world(int side, float *x, float *z);
/* where card c lies in state s, and which fleet's view it is drawn for */
void match_card_world(const tm_state *s, int card, float *x, float *z, int *view_side);

bool match_cpu_turn(const tm_match *m);
int match_seat_of_side(const tm_match *m, int side);
float match_point_strength(int pick);
int match_point_pick(float strength);
uint32_t match_hash(const tm_match *m);

/* the kinds of move, for tests that drive each through the real input */
enum { MT_SAIL, MT_SINK, MT_HARBOUR, MT_PASS, MT_COUNT };
int match_move_type(const tm_state *before, tm_move mv);
/* a test position (debug command `setup`): "moves": Crimson to choose, able to sail, sink or reach the harbour;
 * "pass": Crimson has no sail and must give up a wind */
bool match_setup(tm_match *m, const char *name);

#endif
