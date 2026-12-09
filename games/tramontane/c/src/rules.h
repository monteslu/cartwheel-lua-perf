/* Tramontane: the rules, pure and headless.
 *
 * Two fleets on a five by five chart, Crimson (seat 0, the near edge) and Cobalt (seat 1, the far edge). Each has a
 * flagship in the middle of its home row, on its harbour, and four cutters beside it. Five wind cards are dealt from
 * sixteen: two to each fleet and one waiting at the side. On a turn a fleet picks one of its two winds and sails one
 * of its ships by one of that wind's arrows (forward is toward the other fleet), onto an empty square or onto an
 * enemy ship, which sinks. The wind used goes to the waiting place, and the fleet takes the wind that was waiting,
 * so a wind just used is the next one the other fleet gets.
 *
 * A fleet wins by sinking the other flagship, or by sailing its own flagship into the other fleet's harbour (the
 * square that flagship started on). A fleet with no legal sail still gives up one of its winds (a pass). The fleet
 * whose pennant colour is on the first waiting wind moves first. The same position (ships, winds, side to move)
 * coming up a third time is a draw, and so is reaching TM_MAX_PLY plies.
 *
 * Squares are 0..24, index y * 5 + x, x 0..4 left to right as Crimson sees it, y 0 Crimson's home row to 4 Cobalt's.
 * A wind's arrows (dx, dy) are as the fleet holding it sees them: Crimson sails (x + dx, y + dy), Cobalt
 * (x - dx, y - dy). The state is flat and fixed size. */
#ifndef TRAMONTANE_RULES_H
#define TRAMONTANE_RULES_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "boardkit/bk_game.h"
#include "cartwheel/core.h"
#include "cartwheel/search.h"

#ifdef __cplusplus
extern "C" {
#endif

#define TM_N 5
#define TM_CELLS 25
#define TM_CARDS 16
#define TM_MAX_PLY 200
#define TM_MAX_MOVES 48

/* a square's contents */
enum { TM_EMPTY = 0, TM_CUTTER0 = 1, TM_FLAG0 = 2, TM_CUTTER1 = 3, TM_FLAG1 = 4 };
static inline int tm_owner(int c) { return c == TM_EMPTY ? -1 : c <= TM_FLAG0 ? 0 : 1; }
static inline bool tm_is_flag(int c) { return c == TM_FLAG0 || c == TM_FLAG1; }

enum { TM_ONGOING, TM_WIN0, TM_WIN1, TM_DRAW };
enum { TM_MOVE_SAIL = 1, TM_MOVE_PASS = 2, TM_MOVE_DEAL = 3 };

/* the harbour of a side: where its flagship starts */
static inline int tm_harbour(int side) { return side == 0 ? 2 : 22; }

typedef struct tm_wind {
  const char *name;
  int n;              /* arrows */
  int8_t d[4][2];     /* (dx, dy), forward +dy, as the holder sees it */
  int pennant;        /* the fleet colour on its pennant (0 Crimson, 1 Cobalt): who moves first when it waits first */
} tm_wind;
const tm_wind *tm_wind_def(int card);

typedef struct tm_state {
  uint8_t cell[TM_CELLS];
  uint8_t hand[2][2];   /* each fleet's two winds, lower card number first */
  uint8_t side;         /* the waiting wind */
  uint8_t dealt;        /* 0..5: the opening deal (chance) is done at 5 */
  uint8_t to_move;
  uint8_t result;
  uint8_t reps;         /* how many times the current position has come up (1 = new) */
  uint8_t first;        /* who moved first */
  uint16_t ply;
  uint16_t irrev;       /* the ply of the last sinking (no position before it can come up again) */
  uint8_t pad[6];
  uint64_t key;         /* position hash (ships, winds, side to move) */
  uint32_t hist[TM_MAX_PLY + 1]; /* the key's low 32 bits after each ply, hist[0] at the end of the deal */
} tm_state;

/* A move: kind, the wind used, from, to, the wind taken in (the one that waited), what was on `to`, the irrev it
 * replaced; packed with bk_move_pack (field 7 stays 0, so a move is never BK_MOVE_NONE). A deal outcome is
 * (TM_MOVE_DEAL, card). A pass has from = to = 0xfe. */
typedef uint64_t tm_move;
static inline int tm_move_kind(tm_move m) { return bk_move_field(m, 0); }
static inline int tm_move_card(tm_move m) { return bk_move_field(m, 1); }
static inline int tm_move_from(tm_move m) { return bk_move_field(m, 2); }
static inline int tm_move_to(tm_move m) { return bk_move_field(m, 3); }
static inline int tm_move_took(tm_move m) { return bk_move_field(m, 4); }
static inline int tm_move_captured(tm_move m) { return bk_move_field(m, 5); }

/* the start position before the deal (the match deals through chance) */
void tm_init(tm_state *s);
/* a dealt position from chosen winds (tests, the how-to scenes, test setups): hands as given, `side` waiting */
void tm_init_dealt(tm_state *s, int c00, int c01, int c10, int c11, int side);
/* the ships cleared (for test positions; put them back with tm_put, then tm_refresh) */
void tm_clear(tm_state *s);
void tm_put(tm_state *s, int cell, int what);
/* recompute the key and restart the history from this position (after a hand-made setup) */
void tm_refresh(tm_state *s);

int tm_moves(const tm_state *s, tm_move *out, int cap);
void tm_apply(tm_state *s, tm_move m);
void tm_undo(tm_state *s, tm_move m);
bool tm_is_legal(const tm_state *s, tm_move m);
static inline bool tm_terminal(const tm_state *s) { return s->result != TM_ONGOING; }
static inline bool tm_dealing(const tm_state *s) { return s->dealt < 5; }
/* where a wind sends a ship of `side` from `from`: the destination square or -1 off the chart */
int tm_target(int side, int card, int arrow, int from);
/* the flagship square of a side, -1 when sunk */
int tm_flag_at(const tm_state *s, int side);
int tm_ships(const tm_state *s, int side);   /* ships afloat */
/* how a finished game was won: 1 the flagship sank, 2 a flagship reached the harbour, 3 a repetition draw, 4 the ply cap */
int tm_end_reason(const tm_state *s);

#define TM_WIN 1.0e6f
void tm_evaluate(const tm_state *s, float score[2]);
float tm_priority(const tm_state *s, tm_move m);

const bk_game *tramontane_bk_game(void);
void tramontane_level_options(int level, cw_search_options *o);
void tm_move_label(const tm_state *s, tm_move m, char *buf, size_t cap);

#ifdef __cplusplus
}
#endif
#endif
