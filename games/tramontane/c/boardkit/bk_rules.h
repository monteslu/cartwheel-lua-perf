/* boardkit: the rules card grows out of the button hint that opens it.
 *
 * A game's prompt line names the action that opens its how-to-play card ("{how_to_play} how to play",
 * "{help} rules"). The kit notes where that glyph was drawn: every cw_prompt_text of a game goes through the kit
 * (bk_audit.h), and a line holding one of the rules tokens (bk_rules_tokens; "how_to_play" and "help" unless the
 * game names others) has the screen rect of its glyph worked out with cw_prompt_text_size, the measure the engine
 * draws with: the text before the token on its line, then the glyph's own box. When the card opens, it grows from
 * there to its full size in about 0.3 s on an eased curve (leaving the icon gently, settling into place); its words
 * join once it is mostly open; closing plays the same path back into the icon. At rest the card is drawn exactly
 * as the game draws it: full size, no transform, crisp words.
 *
 * Where it grows from (bk.rules_from):
 *   1 BK_RULES_FROM_HINT   a rules glyph was drawn on screen in the last frames: that glyph
 *   2 BK_RULES_FROM_MENU   the pause menu was up (its "How to play" item): the middle of the screen, where the
 *                          menu's items stand
 *   3 BK_RULES_FROM_START  neither (the card opens as a match begins): the bottom middle of the screen, where the
 *                          prompt lines sit
 * Closing goes back into the rules glyph when one is on screen as it closes (a card opened at the start shrinks
 * into the hint that brings it back), else into where it came from.
 *
 * Use, in the HUD's 2D pass, in place of `if (help) draw_help(...)`:
 *
 *   if (bk_rules_begin(help)) { draw_help(...); bk_rules_end(); }
 *
 * bk_rules_begin is true while the card is open or still closing (draw it then even though help is false). The kit
 * sees what the card draws between the two calls: a fill over the whole canvas is the game's dim (drawn as it is,
 * its alpha eased with the card: it swells and fades, never blinks), the first other fill is the card's panel (its
 * rect is the card's rect unless bk_rules_card named one), and everything after is the card's contents. While the
 * card moves, the panel and contents are drawn through a 2D transform from the card's rect to the growing rect, the
 * panel fading in as it leaves the icon and the contents fading in from about 70% open.
 *
 * Debug fields: bk.rules_from (the last opening's source, 0 before any), bk.rules_opens, and bk.rules (f32 x 20):
 * from, t (0 closed .. 1 open), origin x y w h, the last rules glyph x y w h, card x y w h, the frames since that
 * glyph was drawn, the closing target's source, opens, the glyph's frame low bits, and whether the origin is that
 * glyph (1) (canvas pixels).
 * Test switches: BK_RULES_IGNORE_HINT=1 (the control: the glyph is never used), BK_RULES_CYCLE=<frames> (the card
 * opens and closes on its own every that many frames, drawn only: a photosensitivity check of the sequence),
 * BK_RULES_PROBE=1 (a panel of prompt lines with the rules glyph in them, their computed rects in bk.rules_probe:
 * tests/rules-grow.mjs checks them against the pixels). */
#ifndef BK_RULES_H
#define BK_RULES_H

#include <stdbool.h>

#include "cartwheel/render2d.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum { BK_RULES_FROM_NONE, BK_RULES_FROM_HINT, BK_RULES_FROM_MENU, BK_RULES_FROM_START } bk_rules_from;

/* the seconds the card takes to open (and to close) */
#define BK_RULES_SECONDS 0.3f

/* The action names whose glyph opens the rules (n <= 4; NULL/0: "how_to_play" and "help"). */
void bk_rules_tokens(const char *const *names, int n);
/* Each frame the HUD is drawn, with whether the rules card is open: true while it should be drawn. */
bool bk_rules_begin(bool open);
/* True while the card is open and at rest (whole): a game may skip drawing what it covers. */
bool bk_rules_whole(void);
/* The card's rect (canvas pixels), when its first fill is not its panel. Call after bk_rules_begin. */
void bk_rules_card(cw_rect r);
/* After the card is drawn (only when bk_rules_begin was true). */
void bk_rules_end(void);
/* The last opening's source (bk_rules_from). */
int bk_rules_last_from(void);

/* The screen rect of the glyph of {token} in a cw_prompt_text call's text (same font, player, pos, size, align):
 * false when the text has no {token} or it draws nothing. */
bool bk_rules_glyph_rect(cw_font f, const char *text, const char *token, int player, cw_vec2 pos, float size, cw_text_align align,
                         cw_rect *out);

/* The pure parts (tests/test_rules.c): the layout with a given measure. measure(text) is cw_prompt_text_size's
 * answer for one line, glyph(token) the drawn glyph's own size (no pad). */
typedef cw_vec2 (*bk_rules_measure_fn)(const char *text, void *user);
bool bk_rules_glyph_rect_with(const char *text, const char *token, cw_vec2 pos, cw_text_align align, bk_rules_measure_fn measure,
                              bk_rules_measure_fn glyph, void *user, cw_rect *out);
/* the eased share of the way open for a time share t (0..1) */
float bk_rules_ease(float t);
/* the growing rect at time share t from origin to card */
cw_rect bk_rules_rect_at(cw_rect origin, cw_rect card, float t);
/* alphas at time share t: the panel's, the contents', the dim's (a multiplier of the game's own dim) */
void bk_rules_alphas(float t, float *panel, float *content, float *dim);

/* (bk_audit.c) */
extern bool bk__rules_drawing;  /* between a moving card's bk_rules_begin and bk_rules_end */
extern bool bk__rules_inside;   /* between bk_rules_begin and bk_rules_end, moving or at rest */
float bk__rules_shape(cw_rect bounds, bool *dim); /* the alpha for a fill or stroke with these bounds; *dim: draw it untransformed */
float bk__rules_text_alpha(void);
bool bk__rules_text_fits(float size);            /* text of this em size, scaled with the card now, stays over the engine's floor */
void bk__rules_untransformed(bool on);           /* around a dim's draw */
void bk__rules_prompt(cw_font f, const char *text, int player, cw_vec2 pos, float size, cw_color color, cw_text_align align);
void bk__rules_pass(bool window);                /* every 2D pass begins */
void bk__rules_register(void);                   /* its debug fields, from the game's setup on (bk_audit.c) */
void bk__rules_menu(void);                       /* a pause item was chosen (bk_shell.c) */

#ifdef __cplusplus
}
#endif
#endif
