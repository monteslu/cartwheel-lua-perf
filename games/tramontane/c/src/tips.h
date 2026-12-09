/* Tramontane tooltips (boardkit/bk_tip.h): whatever a person's cursor is on, or the pointer rests on, in words beside
 * it (tips.c). main.c hands over where things are this frame. */
#ifndef TRAMONTANE_TIPS_H
#define TRAMONTANE_TIPS_H

#include "match.h"

#include "cartwheel/pick3d.h"
#include "cartwheel/render3d.h"

#define TM_TIP_SHIPS 10 /* 0 Crimson's flagship, 1..4 its cutters, 5 Cobalt's flagship, 6..9 its cutters */

typedef struct tm_tips_view {
  cw_view3d view;                   /* the table's camera and the rectangle it fills (canvas px) */
  const float *pick_px;             /* each pick's canvas point (x, y pairs) */
  t3_vec3 card_at[TM_CARDS];        /* where each wind card lies now */
  int card_face[TM_CARDS];          /* its face (bk_card), as the table shows it */
  t3_vec3 ship_at[TM_TIP_SHIPS];    /* where each ship stands (or lies sunk) now */
  int ship_cell[TM_TIP_SHIPS];      /* its square, -1 sunk */
  cw_rect panel[2];                 /* each fleet's panel on the canvas */
  float unit;                       /* the HUD's unit (canvas px) the panels are drawn in */
  const char *seat_label[2];        /* who sails each fleet, as the panel says it */
} tm_tips_view;

void tm_tips_init(const cw_action act[A_COUNT]); /* in init, after the game's actions */
void tm_tips_draw(const tm_match *m, const tm_tips_view *v, float dt); /* in the HUD pass, last */
void tm_tips_hide(float dt);       /* a card, a menu or the result over the table */

#endif
