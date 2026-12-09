/* Crawler in C with its hooks timed, for measuring the Lua port against (the game's source, ../src/main.c, is
 * included unchanged; nothing here changes what the game does).
 *
 * The hooks (fixed_update, render) are wrapped with the clock the Lua player times its own with. Debug fields, the
 * names the Lua player's have with `game` for `lua`: host.game.us_total (microseconds inside the hooks),
 * host.game.us_frame, and the last frame split by hook: host.game.us_fixed, host.game.us_render. */
#include "cartwheel/profile.h"
#include "cartwheel/core.h"
#include "cartwheel/debug.h"
#include "cartwheel/scene_file.h"
static cw_app_desc timed_scene_app(const char *main_scene, const cw_app_desc *base);
#define cw_scene_app timed_scene_app
#include "../src/main.c"
#undef cw_scene_app

static cw_app_desc game;
static double us_total, frame_us, fixed_us;
static float us_frame, us_fixed, us_render;

static void t_init(void *user) {
  cw_debug_field("host.game.us_total", &us_total, CW_DBG_F64, 1);
  cw_debug_f32("host.game.us_frame", &us_frame);
  cw_debug_f32("host.game.us_fixed", &us_fixed);
  cw_debug_f32("host.game.us_render", &us_render);
  if (game.init) game.init(user);
}
static void t_fixed_update(void *user, double dt) {
  uint64_t t0 = cw_profile_now_ns();
  game.fixed_update(user, dt);
  fixed_us += (double)(cw_profile_now_ns() - t0) * 1e-3;
}
static void t_render(void *user, double alpha) {
  uint64_t t0 = cw_profile_now_ns();
  game.render(user, alpha);
  frame_us = (double)(cw_profile_now_ns() - t0) * 1e-3;
  us_render = (float)frame_us;
  us_fixed = (float)fixed_us;
  frame_us += fixed_us;
  fixed_us = 0;
  us_total += frame_us;
  us_frame = (float)frame_us;
  frame_us = 0;
}
static cw_app_desc timed_scene_app(const char *main_scene, const cw_app_desc *base) {
  game = *base;
  static cw_app_desc app;
  app = game;
  app.init = t_init;
  app.fixed_update = t_fixed_update;
  app.render = t_render;
  return cw_scene_app(main_scene, &app);
}
