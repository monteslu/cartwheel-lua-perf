/* boardkit: readable text colours (the contrast rule every game's HUD keeps).
 *
 * The rule: text drawn in any colour (a seat's colour above all) reaches at least 4.5:1 contrast (WCAG 2 relative
 * luminance) against the panel, band or table it sits on; 3:1 for large text. Large means 24 CSS px, the WCAG size,
 * at the couch: a 1080-line screen seen from the sofa makes a pixel about 0.57 CSS px of visual angle, so large is
 * BK_TEXT_LARGE_PX (42 px at 1080 lines) and up. Text with an outline of its own (outline_width at least
 * BK_OUTLINE_MIN of its size, mostly opaque) is read against the outline.
 *
 * Seat colours stay recognisable: bk_readable keeps the colour's hue and moves it toward white on a dark ground
 * (toward black on a light one) only as far as the rule needs, so the blue seat's name on a dark brown band is a
 * lighter blue, still the blue seat's.
 *
 *   cw_color ink = bk_seat_ink(seat, BAND);                 // the kit's seat colour, readable on BAND
 *   cw_color ink = bk_readable(MY_SEAT_RGB[seat], PANEL);   // a game's own colour, readable on PANEL
 *
 * The check: tests/contrast.mjs measures every HUD text of each game's rendered frames (the kit's audit, bk_audit.h,
 * says where each text was drawn and in which colour; the frame says what is behind it), with a control that must
 * fail. tests/boardkit.mjs holds the helpers to the rule and the kit's seat colours apart under the common colour
 * vision deficiencies. */
#ifndef BK_CONTRAST_H
#define BK_CONTRAST_H

#include <stdbool.h>

#include "cartwheel/render2d.h"

#ifdef __cplusplus
extern "C" {
#endif

#define BK_TEXT_CONTRAST 4.5f        /* body text: the floor */
#define BK_TEXT_CONTRAST_LARGE 3.0f  /* large text (BK_TEXT_LARGE_PX and up) */
#define BK_TEXT_LARGE_PX 42.0f       /* 24 CSS px at the couch, in px at 1080 lines */
#define BK_OUTLINE_MIN 0.08f         /* an outline this share of the text size and up is what the letters sit on */
#define BK_READABLE_AIM 5.0f         /* what bk_readable aims for: the floor plus room for a lit or blended ground */
#define BK_INKS_APART 12.0f          /* CIE76 distance two seat inks keep (bk_readable_set) */

/* WCAG relative luminance of an sRGB colour (alpha ignored), 0..1. */
float bk_luminance(cw_color c);
/* `top` (its alpha blended) over the opaque `under`. */
cw_color bk_over(cw_color top, cw_color under);
/* Contrast ratio 1..21 of text `fg` (its alpha blended over bg) on the opaque ground `bg`. */
float bk_contrast(cw_color fg, cw_color bg);
/* `c` with the same hue, moved toward white (bg dark) or black (bg light) just far enough to reach `ratio` on bg
 * (or as far as it goes: white or black, made more opaque when a dimmed colour cannot reach it at its alpha). Unchanged
 * when it already reaches it. */
cw_color bk_readable_ratio(cw_color c, cw_color bg, float ratio);
/* bk_readable_ratio at BK_READABLE_AIM: the call a HUD makes for any coloured text. */
cw_color bk_readable(cw_color c, cw_color bg);
/* A set of colours told apart by players (the seats), each made readable on bg and kept apart from the others with
 * normal vision and the common colour vision deficiencies (bk_cvd_min_distance >= BK_INKS_APART where the ground
 * leaves room): where two readable inks would meet (a lifted red reaching the lightness of a green, which
 * deuteranopia sees as one colour), the lighter one goes further toward white (the darker further toward black on a
 * light ground). n <= 8. The result for the last few palettes and grounds is kept, so a HUD may call it per text. */
void bk_readable_set(const cw_color *in, int n, cw_color bg, cw_color *out);
/* Element i of bk_readable_set(palette, n, bg): a game with its own seat colours calls this for a seat's text. */
cw_color bk_palette_ink(const cw_color *palette, int n, int i, cw_color bg);
/* The kit's seat colour (bk_seat_color) readable on bg, apart from the other three seats' (bk_readable_set). */
cw_color bk_seat_ink(int seat, cw_color bg);

/* Any text colour readable on ground: a colour of the palette (the seats' colours, n of them; NULL: the kit's four)
 * becomes that seat's ink (bk_palette_ink, kept apart from the other seats), any other colour bk_readable. Alpha kept.
 * A HUD helper that draws all its text can pass every colour through it: a colour that already reads is unchanged. */
cw_color bk_ink_on(cw_color c, cw_color ground, const cw_color *palette, int n);

/* Text over the 3D table (no panel of its own): gives the style an outline of BK_OUTLINE_TABLE of its size, dark
 * round light text and light round dark text, and the colour readable on that outline, so it reads over any board
 * or wood. A style that already has an outline keeps it, its colour made readable on it. */
#define BK_OUTLINE_TABLE 0.12f
void bk_text_outline(cw_text_style *st);

/* In a 2D pass (a card face being painted, or the HUD): `c` made readable on what this pass has painted under the
 * point `at` so far (the kit sees the fills: rects, rounded rects, circles, polygons, plain sprites), as the contrast
 * check judges it. Unchanged where nothing opaque is painted under it (the 3D table shows there: declare it with
 * bk_hud_ground, or use bk_ink_on with the ground you know) or over painted art (a texture). A painter passes each
 * text's colour and centre through it: a white number on a gold chip becomes a dark one. A seat colour becomes that
 * seat's ink (bk_hud_ground names the seats). */
cw_color bk_ink_here(cw_color c, cw_vec2 at);
/* What the HUD's see-through panels lie on: the table's usual colour where the panels sit (scene), and the game's
 * seat colours (NULL: the kit's). With it, bk_ink_here knows the ground of text on a translucent panel too (the panel
 * over the table), and makes a seat colour that seat's ink there. Call it once, or each frame before the HUD. Undeclared,
 * a panel at least 60% opaque is taken to lie on a lit table (#7a6b59: light text comes out lighter for it). */
void bk_hud_ground(cw_color scene, const cw_color *seats, int n);

/* Colour vision: `c` as seen with protanopia (kind 0), deuteranopia (1) or tritanopia (2), full severity
 * (Machado, Oliveira and Fernandes 2009). kind -1 returns c. */
cw_color bk_cvd(cw_color c, int kind);
/* CIE76 distance (Lab) between two opaque colours. */
float bk_delta_e(cw_color a, cw_color b);
/* The smallest distance between any two of n colours under normal vision and each deficiency above; *kind and
 * the pair (when not NULL) say where it was. */
float bk_cvd_min_distance(const cw_color *c, int n, int *kind, int *pa, int *pb);

#ifdef __cplusplus
}
#endif
#endif
