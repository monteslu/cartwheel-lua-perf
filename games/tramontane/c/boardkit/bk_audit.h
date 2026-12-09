/* boardkit: the text audit behind the contrast check (bk_contrast.h, tests/contrast.mjs).
 *
 * bk_add_app compiles every source of a game (and the kit's) with this header included first, so the game's
 * cw_r2d_text and cw_prompt_text calls go through the kit, which draws them exactly as the engine would and, while
 * the test switch BK_CONTRAST_AUDIT is "1", notes each text drawn to the window this frame: its box as a share of
 * the canvas, its colour, its outline, its size at 1080 lines, its first characters and the file and line that drew
 * it. The note is the debug field `bk.contrast` (JSON text), rewritten at the end of every window pass, so a test
 * that screenshots a frame and reads the field without stepping gets the boxes and colours of that very frame; the
 * frame's pixels say what each text sits on. Text drawn into a render target (a card face) is not HUD text and is
 * judged here instead, always on (faces are painted once, often before a test switch can arrive): the fills painted
 * into the target (rects, rounded rects, circles, polygons, plain sprites; a textured sprite or quad is an unknown
 * ground) say what each text sits on, and the debug field `bk.faces` lists the face texts under the contrast rule
 * (bk_contrast.h) with their file and line. Off (the default) the window audit costs a flag test per call.
 *
 * Nothing here reaches the simulation. A game needs no code for it. */
#ifndef BK_AUDIT_H
#define BK_AUDIT_H

#include "cartwheel/prompt.h"
#include "cartwheel/render2d.h"

#ifdef __cplusplus
extern "C" {
#endif

/* (file and line first: a call's arguments may hold compound literals, whose commas a fixed-arity macro would split) */
cw_text_metrics bk__audit_text(const char *file, int line, cw_font f, const char *s, cw_vec2 p, const cw_text_style *st);
cw_vec2 bk__audit_prompt_text(const char *file, int line, cw_font f, const char *text, int player, cw_vec2 pos, float size,
                              cw_color color, cw_text_align align);
/* set while the kit draws a text that fades in and out by design (a score popup): the check leaves it while it fades */
extern bool bk__audit_transient;
void bk__audit_register(void); /* (bk_lobby_desc calls it) */
void bk__audit_begin(const cw_r2d_pass_desc *d);
void bk__audit_end(void);
void bk__audit_set_transform(const cw_xform2d *m);
void bk__audit_rect(cw_rect r, cw_color c);
void bk__audit_round_rect(cw_rect r, float radius, int segments, cw_color c);
void bk__audit_circle(cw_vec2 center, float radius, int segments, cw_color c);
void bk__audit_polygon(const cw_vec2 *pts, int n, cw_color c);
void bk__audit_sprite(const cw_sprite *s);
void bk__audit_quad(cw_texture tex, const cw_vec2 pos[4], const cw_vec2 uv[4], cw_color c);
/* strokes and the rest: drawn as the engine would (the rules card, bk_rules.h, fades and moves them with the card) */
void bk__audit_rect_lines(cw_rect r, float width, cw_color c);
void bk__audit_round_rect_lines(cw_rect r, float radius, float width, int segments, cw_color c);
void bk__audit_line(cw_vec2 a, cw_vec2 b, float width, cw_color c);
void bk__audit_polyline(const cw_vec2 *pts, int n, float width, bool closed, cw_color c);
void bk__audit_circle_lines(cw_vec2 center, float radius, float width, int segments, cw_color c);
void bk__audit_polygon_lines(const cw_vec2 *pts, int n, float width, cw_color c);
void bk__audit_arc(cw_vec2 center, float r0, float r1, float a0, float a1, int segments, cw_color c);
void bk__audit_fan(cw_vec2 center, const cw_vec2 *pts, int n, bool closed, cw_color c);
/* the game's transform as last set (false: none), and a transform set without changing that note (bk_rules.c) */
bool bk__audit_transform(cw_xform2d *out);
void bk__audit_raw_transform(const cw_xform2d *m);

#ifdef __cplusplus
}
#endif

#ifndef BK_AUDIT_IMPL
#undef cw_r2d_text
#define cw_r2d_text(...) bk__audit_text(__FILE__, __LINE__, __VA_ARGS__)
#define cw_prompt_text(...) bk__audit_prompt_text(__FILE__, __LINE__, __VA_ARGS__)
#define cw_r2d_begin(...) bk__audit_begin(__VA_ARGS__)
#define cw_r2d_end() bk__audit_end()
#define cw_r2d_set_transform(...) bk__audit_set_transform(__VA_ARGS__)
#define cw_r2d_rect(...) bk__audit_rect(__VA_ARGS__)
#define cw_r2d_round_rect(...) bk__audit_round_rect(__VA_ARGS__)
#define cw_r2d_circle(...) bk__audit_circle(__VA_ARGS__)
#define cw_r2d_polygon(...) bk__audit_polygon(__VA_ARGS__)
#define cw_r2d_sprite(...) bk__audit_sprite(__VA_ARGS__)
#define cw_r2d_quad(...) bk__audit_quad(__VA_ARGS__)
#define cw_r2d_rect_lines(...) bk__audit_rect_lines(__VA_ARGS__)
#define cw_r2d_round_rect_lines(...) bk__audit_round_rect_lines(__VA_ARGS__)
#define cw_r2d_line(...) bk__audit_line(__VA_ARGS__)
#define cw_r2d_polyline(...) bk__audit_polyline(__VA_ARGS__)
#define cw_r2d_circle_lines(...) bk__audit_circle_lines(__VA_ARGS__)
#define cw_r2d_polygon_lines(...) bk__audit_polygon_lines(__VA_ARGS__)
#define cw_r2d_arc(...) bk__audit_arc(__VA_ARGS__)
#define cw_r2d_fan(...) bk__audit_fan(__VA_ARGS__)
#endif

#endif
