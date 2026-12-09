/* What this repository adds round the C game so it can be checked and timed beside its Lua port, without touching the
 * game's sources: main.c is compiled with cw_scene_app renamed to harness_scene_app (CMakeLists.txt), which
 *   - times the game's own fixed_update and render with the clock the Lua player uses (debug fields
 *     host.game.us_total, host.game.us_frame, host.game.us_fixed, host.game.us_render), and the longest tick and frame
 *     of the run so far (host.game.us_fixed_max, host.game.us_frame_max: a computer seat's thinking shows there), and
 *     how long the game's init took (host.game.us_init: the scene built and the sounds made in code);
 *   - registers the `grounding` debug command (the starter game's grounding.c, harness/grounding.c), which the Lua port has
 *     from its grounding.lua,
 * then hands the app to the engine as the game would. */
#include "cartwheel/core.h"
#include "cartwheel/debug.h"
#include "cartwheel/platform.h"
#include "cartwheel/profile.h"
#include "cartwheel/scene_file.h"

void grounding_register(void); /* harness/grounding.c: cartwheel-starter 7dae3b4, src/grounding.c */

static cw_app_desc game;
static double us_total, frame_us;
static float us_frame, us_fixed, us_render, us_fixed_max, us_frame_max, us_init;
static double fixed_us;

static void init(void *user) {
  cw_debug_field("host.game.us_total", &us_total, CW_DBG_F64, 1);
  cw_debug_f32("host.game.us_frame", &us_frame);
  cw_debug_f32("host.game.us_fixed", &us_fixed);
  cw_debug_f32("host.game.us_render", &us_render);
  cw_debug_f32("host.game.us_fixed_max", &us_fixed_max);
  cw_debug_f32("host.game.us_frame_max", &us_frame_max);
  cw_debug_f32("host.game.us_init", &us_init);
  uint64_t t0 = cw_profile_now_ns();
  if (game.init) game.init(user);
  us_init = (float)((double)(cw_profile_now_ns() - t0) * 1e-3);
  grounding_register();
}
static void fixed_update(void *user, double dt) {
  uint64_t t0 = cw_profile_now_ns();
  game.fixed_update(user, dt);
  double us = (double)(cw_profile_now_ns() - t0) * 1e-3;
  fixed_us += us;
  if ((float)us > us_fixed_max) us_fixed_max = (float)us;
}
static void render(void *user, double alpha) {
  uint64_t t0 = cw_profile_now_ns();
  game.render(user, alpha);
  frame_us = (double)(cw_profile_now_ns() - t0) * 1e-3;
  us_render = (float)frame_us;
  us_fixed = (float)fixed_us;
  frame_us += fixed_us;
  fixed_us = 0;
  us_total += frame_us;
  us_frame = (float)frame_us;
  if (us_frame > us_frame_max) us_frame_max = us_frame;
  frame_us = 0;
}

cw_app_desc harness_scene_app(const char *main_scene, const cw_app_desc *base) {
  game = *base;
  static cw_app_desc app;
  app = game;
  app.init = init;
  app.fixed_update = fixed_update;
  app.render = render;
  return cw_scene_app(main_scene, &app);
}
