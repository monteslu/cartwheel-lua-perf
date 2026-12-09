# Pirates in C: the game's sources as more-cartwheel-examples has them at the commit in ../game.json (src/, copied
# unchanged), as cartwheel-engine-lua carries them at the commit there too, built against the engine release
# scripts/deps.lock pins, with the pack the Lua port (../lua) uses. ../../../build.sh builds it. The apps have the
# names the Lua port's carts have (pirates, pirates_auto).
#   pirates             the game
#   pirates_auto        four captains sailed by the game itself, no input
#   pirates_timed_auto  the same with its hooks timed (timed/bench.c includes src/main.c unchanged): what the Lua
#                       port's time is measured against
cmake_minimum_required(VERSION 3.20)
project(pirates_c C CXX)
find_package(cartwheel REQUIRED CONFIG)
set(GAME ${CMAKE_CURRENT_SOURCE_DIR}/../lua)
set(CW_PROGRAMS ${CMAKE_CURRENT_SOURCE_DIR}/programs/pirates.txt)
cw_add_app(pirates SOURCES src/main.c PACK ${GAME}/roots_c.txt)
cw_add_app(pirates_auto SOURCES src/main.c PACK ${GAME}/roots_c.txt)
target_compile_definitions(pirates_auto PRIVATE PIRATES_AUTO=1)
add_dependencies(pirates_auto_pack pirates_pack)
cw_add_app(pirates_timed_auto SOURCES timed/bench.c PACK ${GAME}/roots_c.txt)
target_compile_definitions(pirates_timed_auto PRIVATE PIRATES_AUTO=1)
add_dependencies(pirates_timed_auto_pack pirates_auto_pack)
