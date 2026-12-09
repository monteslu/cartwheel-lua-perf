/* Pirates in C with its hooks timed and its pieces benchmarked, for measuring the Lua port against (the game's
 * source, ../src/main.c, is included unchanged; nothing here changes what the game does).
 *
 * The hooks (fixed_update, update, render) are wrapped with the clock the Lua player uses. Debug fields:
 * host.game.us_total (microseconds inside the hooks), host.game.us_frame, and the last frame split by hook:
 * host.game.us_fixed, host.game.us_update, host.game.us_render.
 *
 * pirates_bench <piece> [n]: runs one piece of the game n times and replies with the time it took, the same
 * request the Lua port has (examples/pirates/bench.lua), so a piece's cost an object can be read in both:
 *   tick    the whole fixed_update (an AI race from its start)
 *   ai      ai_input for the six ships (navigation every 15th call a ship, as in play)
 *   nav     nav_waypoint alone: one route across the map
 *   ships   move_ship for the six ships
 *   shots   step_shots with all 48 balls in flight over open water
 *   goods   step_goods (48 crates against four captains)
 *   coast   coast_distance at 256 points
 *   hash    debug_update
 *   sync    sync_visuals (the frame's node moves: six ships, the crates, 48 balls) */
#include "cartwheel/profile.h"
#include "cartwheel/scene_file.h"
static cw_app_desc timed_scene_app(const char *main_scene, const cw_app_desc *base);
#define cw_scene_app timed_scene_app
#include "../src/main.c"
#undef cw_scene_app

static cw_app_desc game;
static double us_total, frame_us, fixed_us, update_us;
static float us_frame, us_fixed, us_update, us_render;

static void bench_shots_arm(void) {
  for (int i = 0; i < SHOTS; i++) {
    shot *b = &G.shots[i];
    b->active = 1; b->owner = 5; b->life = SHOT_LIFE; b->aimed = 0;
    b->x = -41.0f + (float)(i % 8) * 0.5f; b->z = -20.5f + (float)(i / 8) * 0.5f; b->vx = 0; b->vz = 0;
  }
}
static void cmd_bench(int argc, const char **argv, cw_reply *r) {
  const char *what = argc > 1 ? argv[1] : "tick";
  int n = argc > 2 ? atoi(argv[2]) : 1000, objects = 1;
  if (n < 1 || n > 1000000) { cw_reply_error(r, "pirates_bench <piece> [n 1..1000000]"); return; }
  reset_match(RACE, 0);
  uint64_t t0 = 0, t1 = 0;
  if (!strcmp(what, "tick")) {
    t0 = cw_profile_now_ns();
    for (int k = 0; k < n; k++) fixed_update(NULL, DT);
    t1 = cw_profile_now_ns();
  } else if (!strcmp(what, "ai")) {
    objects = SHIPS;
    t0 = cw_profile_now_ns();
    for (int k = 0; k < n; k++) for (int i = 0; i < SHIPS; i++) { float turn = 0, sail = 0; int fire = 0, dock = 0; ai_input(i, &turn, &sail, &fire, &dock); }
    t1 = cw_profile_now_ns();
  } else if (!strcmp(what, "nav")) {
    t0 = cw_profile_now_ns();
    for (int k = 0; k < n; k++) nav_waypoint(&G.ships[0], PORT_X[1], PORT_Z[1]);
    t1 = cw_profile_now_ns();
  } else if (!strcmp(what, "ships")) {
    objects = SHIPS;
    t0 = cw_profile_now_ns();
    for (int k = 0; k < n; k++) for (int i = 0; i < SHIPS; i++) move_ship(i, 0.3f, 1);
    t1 = cw_profile_now_ns();
  } else if (!strcmp(what, "shots")) {
    objects = SHOTS;
    for (int k = 0; k < n; k++) {
      bench_shots_arm();
      uint64_t a = cw_profile_now_ns();
      step_shots();
      t1 += cw_profile_now_ns() - a;
    }
  } else if (!strcmp(what, "goods")) {
    objects = GOODS;
    t0 = cw_profile_now_ns();
    for (int k = 0; k < n; k++) step_goods();
    t1 = cw_profile_now_ns();
  } else if (!strcmp(what, "coast")) {
    objects = 256;
    float sum = 0;
    t0 = cw_profile_now_ns();
    for (int k = 0; k < n; k++) for (int i = 0; i < 256; i++) sum += coast_distance(-40.0f + (float)(i % 16) * 5.0f, -20.0f + (float)(i / 16) * 2.5f);
    t1 = cw_profile_now_ns();
    if (sum == 12345.0f) cw_info("%f", sum);
  } else if (!strcmp(what, "hash")) {
    t0 = cw_profile_now_ns();
    for (int k = 0; k < n; k++) debug_update();
    t1 = cw_profile_now_ns();
  } else if (!strcmp(what, "sync")) {
    bench_shots_arm();
    objects = SHIPS + GOOD_SPAWNS + SHOTS;
    t0 = cw_profile_now_ns();
    for (int k = 0; k < n; k++) sync_visuals();
    t1 = cw_profile_now_ns();
  } else { cw_reply_error(r, "pieces: tick ai nav ships shots goods coast hash sync"); return; }
  double us = (double)(t1 - t0) * 1e-3;
  uint32_t hash = G.hash;
  reset_match(RACE, 0); debug_update();
  cw_reply_printf(r, "{\"piece\":\"%s\",\"n\":%d,\"objects\":%d,\"us\":%.1f,\"ns_per_object\":%.1f,\"hash\":%u,\"tick\":%d}", what, n, objects, us, us * 1e3 / ((double)n * objects), hash, G.tick);
}

static void t_init(void *user) {
  cw_debug_field("host.game.us_total", &us_total, CW_DBG_F64, 1);
  cw_debug_f32("host.game.us_frame", &us_frame);
  cw_debug_f32("host.game.us_fixed", &us_fixed);
  cw_debug_f32("host.game.us_update", &us_update);
  cw_debug_f32("host.game.us_render", &us_render);
  if (game.init) game.init(user);
  cw_debug_command("pirates_bench", "pirates_bench <tick|ai|nav|ships|shots|goods|coast|hash|sync> [n]: time one piece of the game; resets the match", cmd_bench);
}
static void t_fixed_update(void *user, double dt) {
  uint64_t t0 = cw_profile_now_ns();
  game.fixed_update(user, dt);
  fixed_us += (double)(cw_profile_now_ns() - t0) * 1e-3;
}
static void t_update(void *user, double dt) {
  uint64_t t0 = cw_profile_now_ns();
  game.update(user, dt);
  update_us += (double)(cw_profile_now_ns() - t0) * 1e-3;
}
static void t_render(void *user, double alpha) {
  uint64_t t0 = cw_profile_now_ns();
  game.render(user, alpha);
  frame_us = (double)(cw_profile_now_ns() - t0) * 1e-3;
  us_render = (float)frame_us;
  us_fixed = (float)fixed_us;
  us_update = (float)update_us;
  frame_us += fixed_us + update_us;
  fixed_us = 0;
  update_us = 0;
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
  app.update = t_update;
  app.render = t_render;
  return cw_scene_app(main_scene, &app);
}
