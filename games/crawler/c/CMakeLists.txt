# Crawler in C: the game's sources as its home repository has them at the commit in ../game.json (src/, copied
# unchanged), built against the engine release scripts/deps.lock pins, with the assets ../assets.lock lists.
# What the Lua port (../lua) is checked and timed against. ../../../build.sh builds it. The apps have the names
# the Lua port's carts have, so one set of checks runs either tree.
#   crawler        the game
#   crawler_auto   bots play it (no input)
#   crawler_bench  the bots on a crowded late floor with four players: the timed scene
#   crawler_timed_auto, crawler_timed_bench   the same two with the hooks timed (timed/timed.c includes src/main.c
#                  unchanged) and the state published for the identity check: what the Lua port is measured against
cmake_minimum_required(VERSION 3.20)
project(crawler_c C CXX)
find_package(cartwheel REQUIRED CONFIG)
set(ASSETS ${CMAKE_CURRENT_SOURCE_DIR}/../assets)
set(GAME src/sim.c src/bot.c src/view.c src/fx.c src/maze.c src/mazebuild.c)
set(CW_PROGRAMS ${CMAKE_CURRENT_SOURCE_DIR}/programs/crawler.txt)
set(BENCH CRAWLER_AUTOPILOT=1 CRAWLER_BENCH_FLOOR=58 CRAWLER_BENCH_CROWD=1800 CRAWLER_AUTO_PLAYERS=4)
cw_add_app(crawler SOURCES src/main.c ${GAME} PACK ${ASSETS}/roots.txt)
cw_add_app(crawler_auto SOURCES src/main.c ${GAME} PACK ${ASSETS}/roots.txt)
target_compile_definitions(crawler_auto PRIVATE CRAWLER_AUTOPILOT=1)
cw_add_app(crawler_bench SOURCES src/main.c ${GAME} PACK ${ASSETS}/roots.txt)
target_compile_definitions(crawler_bench PRIVATE ${BENCH})
cw_add_app(crawler_timed_auto SOURCES timed/timed.c ${GAME} PACK ${ASSETS}/roots.txt)
target_compile_definitions(crawler_timed_auto PRIVATE CRAWLER_AUTOPILOT=1)
cw_add_app(crawler_timed_bench SOURCES timed/timed.c ${GAME} PACK ${ASSETS}/roots.txt)
target_compile_definitions(crawler_timed_bench PRIVATE ${BENCH})
foreach(t crawler crawler_auto crawler_bench crawler_timed_auto crawler_timed_bench)
  target_compile_definitions(${t} PRIVATE CRAWLER_RENDER=1)
  target_include_directories(${t} PRIVATE src)
  if(NOT t STREQUAL crawler)
    add_dependencies(${t}_pack crawler_pack) # the packs share an import cache
  endif()
endforeach()
