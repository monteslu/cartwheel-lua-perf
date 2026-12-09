/* boardkit: tooltips. Whatever a person's pad cursor is on, or the pointer rests on, shows its full meaning in
 * words in a small box beside it: a short title, a few lines (what it does or is worth, its cost, whose it is, how
 * many) and, for a card or tile, a large close-up of its face above the words. A held "look closer" (an action
 * named "look", the pointer's second button, or a finger held still on the thing) enlarges the focused thing in
 * the middle of the screen until it is let go.
 *
 * The game keeps an inventory of every kind of thing that carries an icon (cards, tiles, spaces, pieces, market
 * slots, tracks, HUD icons and chips, seat panels: desc.kinds) and one describe function that gives each thing its
 * words. Things are the kit's select targets (bk_select: thing = target index) and HUD regions the game names each
 * frame (bk_tip_region: thing = BK_TIP_REGION + id), which the pointer can rest on.
 *
 *   init():    tip = bk_tip_new(&(bk_tip_desc){ .describe = describe, .kinds = KINDS, .face_kinds = FACES });
 *   render():  inside the HUD's cw_r2d pass, after the HUD:
 *              bk_tip_region(tip, 0, score_box);             // HUD things the pointer may rest on, this frame
 *              bk_tip_keepout(tip, my_panel);                // the person's own key information, never covered
 *              bk_tip_draw(tip, sel, person_seat, dt);       // the box (and the close look while held)
 *
 *   static bool describe(int thing, bk_tip_text *t, void *user) {
 *     if (thing < N_CARDS) {
 *       t->kind = "card";
 *       bk_tip_title(t, "%s", CARD_NAME[c]);
 *       bk_tip_line(t, "Costs %d coins, scores %d points", cost, vp);
 *       bk_tip_card(t, face_of(c));                          // its face drawn big (or t->face = painter)
 *       return true;
 *     }
 *     ...
 *   }
 *
 * Which thing: the pad cursor of `seat` when it moved last, the pointer's when the pointer moved last (a person's
 * mouse over a thing, at once: no wait). The box fades in and out gently (no flash), sits beside the thing with a
 * little pointer toward it, flips side to stay on screen, never covers the thing itself, keeps off the keep-out
 * rectangles where it can and, of the places left, takes the one that hides least of the other things on screen
 * (targets and HUD regions): another card of a row, another seat's panel. While it fades out it shows the thing's
 * words as they are now, and a thing gone from the table takes its box at once.
 *
 * Look closer: the "look" action (its glyph on the seat's device; the pad's button when the seat has no device yet),
 * the mouse's right button (unless a game's own action has that button, a back: then the pad's look button, so one
 * click never does two things), or a finger held still on the thing. The box's look closer line shows the control for
 * whoever pointed: the right button or the pad's look button for the mouse, the look action for the pad cursor (the
 * pad's button for a seat on the keyboard: games bind no keys, every host maps the keyboard to pad 0).
 *
 * Test switches (cw_test_env; the per-game tooltip gates):
 *   BK_TIP_SWEEP=1          every frame, describe every target and every HUD region: count the things with no words,
 *                           the face kinds with no close-up and the things the pointer cannot rest on (its hit test at
 *                           the thing's point finds nothing); the box cycles through the things so each is drawn.
 *                           Published as bk.tip_* debug fields; bk.tip_ok is 1 while every check holds and every kind
 *                           of the inventory has been described at least once.
 *   BK_TIP_DROP=<kind>      a control: that kind's words are dropped (bk.tip_ok must fall to 0)
 *   BK_TIP_DROP_ZOOM=<kind> a control: that kind's close-up is dropped (bk.tip_ok must fall to 0)
 *   BK_TIP_POINTER=x,y      screenshots: a mouse resting at x,y (shares of the canvas, 0..1)
 *   BK_TIP_LOOK=1           screenshots: the close look held
 *   BK_TIP_CHECK_STALE=1    every frame a box fades out, its words against the thing's words now: bk.tip_fade_frames,
 *                           bk.tip_stale_frames (those that differ) and bk.tip_fresh_ok (1: some fading frames, none stale)
 *   BK_TIP_TEST_STALE=1     a control: a fading box keeps the words of the moment its focus left (bk.tip_fresh_ok falls)
 *   BK_TIP_TEST_NO_AVOID=1  a control: the rectangles given bk_tip_avoid are left out (the box may cover another seat's
 *                           panel or the prompt bar again: tests/look-overlaps.mjs must catch it)
 * Debug fields every frame: bk.tip_focus (the thing the box shows, -1 none: a target index or BK_TIP_REGION + a region
 * id) and bk.tip_pointer (1 when the pointer picked it), so a test that rests the pointer on a thing can read it; bk.tip_box
 * (the box drawn this frame: x, y, w, h in canvas pixels, all zero for none, then the canvas width and height, then the
 * thing's own rectangle) */
#ifndef BK_TIP_H
#define BK_TIP_H

#include <stdbool.h>
#include <stddef.h>

#include "bk_contrast.h"
#include "bk_select.h"
#include "cartwheel/input.h"
#include "cartwheel/render2d.h"

#ifdef __cplusplus
extern "C" {
#endif

#define BK_TIP_LINES 6
#define BK_TIP_REGION 1024  /* things from here up are HUD regions: BK_TIP_REGION + the id given bk_tip_region */
#define BK_TIP_REGIONS_MAX 512
#define BK_TIP_KEEPOUTS_MAX 64
#define BK_TIP_KINDS_MAX 48

/* Draws a thing's face inside r (canvas px) in the HUD's 2D pass: the same picture the table shows, big. */
typedef void (*bk_tip_face_fn)(int thing, cw_rect r, void *user);

typedef struct bk_tip_text {
  const char *kind;              /* the inventory kind (one of desc.kinds): "card", "space", "score" ... */
  char title[64];                /* short: what it is ("Copper mine", "Blue's harbour") */
  char lines[BK_TIP_LINES][112]; /* a few short lines: does or is worth, cost, whose, how many */
  int nlines;
  cw_color accent;               /* the box's edge (a seat's or a suit's colour; alpha 0: the kit's brass) */
  bk_tip_face_fn face;           /* its face drawn big above the words (NULL: none); see also bk_tip_card */
  float face_aspect;             /* the face's width over height (0: a playing card, 0.716) */
  int card_face;                 /* with use_card: a bk_card face id the kit draws big with the game's own painter */
  bool use_card;
  cw_rect bounds;                /* the thing on screen (w 0: a square of desc.radius about its point) */
  bool absent;                   /* this target is not on the table now (an unused slot): no box, not a miss */
} bk_tip_text;

typedef struct bk_tip_desc {
  bool (*describe)(int thing, bk_tip_text *out, void *user); /* false (or no title): nothing to say, a miss */
  void *user;
  const char *const *kinds;      /* NULL-terminated: every kind of icon-bearing thing the game shows */
  const char *const *face_kinds; /* NULL-terminated: the kinds that show a close-up (cards, tiles) */
  const char *look_bind;         /* the look action's bindings (NULL: "pad:west"; a game that has west
                                    taken names another button) */
  cw_font font;                  /* (cw_ui_font_sans) */
  float radius;                  /* a target's half size about its point, canvas px at 1080 high, when describe gives
                                    no bounds; also how near the pointer must rest (48) */
  int (*seat_of)(int thing, void *user); /* the seat a thing belongs to, -1 none (NULL: none): bk_tip_avoid_seat */
  float max_width;               /* the box at its widest, canvas px at 1080 high (0: 560): a table whose free gaps are
                                    narrower (Larchmere's middle column between four estates) keeps the box inside them */
  bool no_look;                  /* no close look: no look action, and the second button and a finger held still do
                                    nothing here (a game whose things read at the table camera, or whose second button
                                    is its own) */
} bk_tip_desc;

typedef struct bk_tip bk_tip;

/* In init (after the game's own actions): adds the "look" action. */
bk_tip *bk_tip_new(const bk_tip_desc *d);
void bk_tip_free(bk_tip *t);
cw_action bk_tip_look_action(const bk_tip *t);
/* Each frame, before bk_tip_draw: a HUD thing the pointer may rest on (id 0..BK_TIP_REGIONS_MAX-1, the thing
 * BK_TIP_REGION + id), and a rectangle of the person's own key information the box keeps off. */
void bk_tip_region(bk_tip *t, int id, cw_rect r);
void bk_tip_keepout(bk_tip *t, cw_rect r);
/* Each frame, before bk_tip_draw: a rectangle the box covers only when every other place hides more (another seat's
 * panel, the prompt bar): it counts far above a card or a stretch of map, below a keep-out. A thing inside one (a card
 * on a seat's panel) has its box beside that whole rectangle. */
void bk_tip_avoid(bk_tip *t, cw_rect r);
/* bk_tip_avoid for a rectangle that is one seat's own (its plate): not avoided while the box shows a thing of that seat
 * (desc.seat_of), which may cover its own seat's words when no place spares every seat's */
void bk_tip_avoid_seat(bk_tip *t, cw_rect r, int seat);
/* In the HUD's 2D pass, last: the box for the focused thing of `seat` (its pad cursor in sel, or the pointer;
 * seat -1: the pointer alone, sel may be NULL: regions only), the close look while it is held. Ends the frame's
 * regions and keep-outs. */
void bk_tip_draw(bk_tip *t, bk_select *sel, int seat, float dt);
/* Nothing focused this frame (a menu over the table): the box goes. Ends the frame's regions and keep-outs. */
void bk_tip_hide(bk_tip *t, float dt);
int bk_tip_focus(const bk_tip *t);     /* the thing shown (-1 none) */
bool bk_tip_looking(const bk_tip *t);  /* the close look is up */

/* builders for describe */
void bk_tip_title(bk_tip_text *t, const char *fmt, ...);
void bk_tip_line(bk_tip_text *t, const char *fmt, ...); /* ignored past BK_TIP_LINES */
void bk_tip_card(bk_tip_text *t, int face);            /* the close-up is this bk_card face */
/* Draw a bk_card face big in r with the game's card painter (crisp at any size, not the small texture). */
void bk_tip_draw_card_face(int face, cw_rect r);

/* ── the rules in words (a game's check) ──
 * A card, tile, plaque or piece whose face is iconography for a rule says that rule in words, from the data the rules
 * read. A game's check builds each such item's tooltip words and names what they must say:
 *   bk_tip_rule_expect(&t, "tile 3", "4 crate")   one rule: some line (or the title) must hold every space-separated
 *                                                  token, case-insensitive; a number token matches a whole number only
 * Counts as debug fields: bk.tip_rules (rules checked), bk.tip_rules_missing, bk.tip_rules_ok (1: some checked, none
 * missing); bk_tip_rules_reset clears them. The control: BK_TIP_DROP_RULE=<item> makes bk_tip_rule_dropped(item)
 * true, and the game leaves that item's rule words out, so its check must fail. BK_TIP_RULES=1 (bk_tip_rules_on) asks a
 * game to run its check. */
bool bk_tip_says(const bk_tip_text *t, const char *needle);
void bk_tip_rule_expect(const bk_tip_text *t, const char *item, const char *needle);
bool bk_tip_rule_dropped(const char *item);
bool bk_tip_rules_on(void);
void bk_tip_rules_reset(void);
int bk_tip_rules_missing(void);

/* ── pure parts (tests) ── */
/* Where a w x h box goes beside `thing` on a canvas, with `gap` px between: right, left, above or below (the first
 * that fits on the canvas and covers no keep-out; else the side that fits with the least keep-out covered; else the
 * canvas corner farthest from the thing). Never overlaps thing when any side fits. *side: 0 right, 1 left, 2 above,
 * 3 below, 4 corner. */
cw_rect bk_tip_place(cw_vec2 canvas, cw_rect thing, cw_vec2 box, const cw_rect *keep, int nkeep, float gap, int *side);
/* bk_tip_place among other things: each side centred on the thing, then slid along it (still level with the thing's
 * middle); of the places on the canvas clear of the thing, the one that hides least: any share of a keep-out counts far
 * above all others (the person's own key information is covered last), then the shares of the others hidden (another
 * card, another seat's panel); a centred place wins a tie. No side fits: the corner that hides least. */
cw_rect bk_tip_place_among(cw_vec2 canvas, cw_rect thing, cw_vec2 box, const cw_rect *keep, int nkeep, const cw_rect *others,
                           int nothers, float gap, int *side);
/* bk_tip_place_among with avoided rectangles (bk_tip_avoid): each share of one hidden counts below a keep-out and far
 * above the others; a thing inside one is placed beside the whole of it. */
cw_rect bk_tip_place_avoiding(cw_vec2 canvas, cw_rect thing, cw_vec2 box, const cw_rect *keep, int nkeep, const cw_rect *avoid,
                              int navoid, const cw_rect *others, int nothers, float gap, int *side);
/* The look closer line's markup: pointer (touch: a finger) or the pad cursor of seat (-1: none). */
const char *bk_tip_look_prompt(const bk_tip *t, int seat, bool pointer, bool touch, char *buf, size_t cap);
/* Some action other than look has the mouse's right button (a game's back): the right button then never looks closer. */
bool bk_tip_right_button_taken(const bk_tip *t);
/* (the WCAG 2 contrast ratio, bk_contrast, is the kit's bk_contrast.h) */
/* the kit's box colours (tests check them against WCAG 4.5:1) */
cw_color bk_tip_paper(void);
cw_color bk_tip_ink(void);
cw_color bk_tip_ink_soft(void);
/* The sweep's audit once, now (BK_TIP_SWEEP runs it every frame in bk_tip_draw): describe every target and this
 * frame's regions (given before it), add to the bk.tip_* counts; returns bk.tip_ok. */
bool bk_tip_audit(bk_tip *t, bk_select *sel, int seat);
void bk_tip_audit_reset(bk_tip *t); /* the counts back to zero (tests) */
/* another inventory from now on (a game whose things differ by mode or map, such as a board with or without a sea):
 * the audit starts over, since "every kind seen" is about the new list. The list must outlive the tip */
void bk_tip_set_kinds(bk_tip *t, const char *const *kinds);

#ifdef __cplusplus
}
#endif
#endif
