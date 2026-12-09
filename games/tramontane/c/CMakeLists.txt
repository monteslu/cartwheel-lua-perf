# Tramontane in C: the board game the Lua port (../lua) is a source port of, copied from cartwheel-boardgames at
# the commit SOURCE names, with the board-game kit it is built on (boardkit/), as cartwheel-engine-lua carries it at
# the commit in ../game.json. ../../../build.sh builds it.
#   tramontane        the game
#   tramontane_auto   the self-playing cart (two computer seats, rematches by itself)
# The apps carry the names the Lua port's carts have, so one set of checks (../tests, when there is one) runs either build.
# The game's sources are as copied (SOURCE); harness.c is this repository's: it times the game's hooks and adds the
# grounding check, round the game, as the Lua player and the Lua port have them.
cmake_minimum_required(VERSION 3.20)
project(tramontane_c C CXX)
find_package(cartwheel REQUIRED CONFIG)

set(KIT ${CMAKE_CURRENT_SOURCE_DIR}/boardkit)
set(KIT_RULES ${KIT}/bk_game.c ${KIT}/bk_match.c ${KIT}/bk_pieces.c ${KIT}/bk_cpu.c)
set(KIT_VIEW ${KIT}/bk_view.c ${KIT}/bk_card.c ${KIT}/bk_select.c ${KIT}/bk_tip.c ${KIT}/bk_shell.c
  ${KIT}/bk_contrast.c ${KIT}/bk_audit.c ${KIT}/bk_rules.c)
set(TM_SRC src/main.c src/match.c src/rules.c src/art.c src/sound.c src/tips.c)
set(TM_ASSETS ${CMAKE_CURRENT_SOURCE_DIR}/assets)
set(CW_PROGRAMS ${CMAKE_CURRENT_SOURCE_DIR}/programs/tramontane.txt)

function(tm_add_app name)
  cw_add_app(${name} ${ARGN})
  target_sources(${name} PRIVATE ${KIT_RULES} ${KIT_VIEW})
  target_include_directories(${name} PRIVATE ${CMAKE_CURRENT_SOURCE_DIR} ${CMAKE_CURRENT_SOURCE_DIR}/src)
  # the text audit behind the contrast check (bk_audit.h): every source sees the kit's cw_r2d_text and cw_prompt_text
  target_compile_options(${name} PRIVATE "SHELL:-include ${KIT}/bk_audit.h")
endfunction()

set(TM_HARNESS harness.c harness/grounding.c)
tm_add_app(tramontane SOURCES ${TM_SRC} ${TM_HARNESS} ASSETS ${TM_ASSETS} TITLE "Tramontane")
tm_add_app(tramontane_auto SOURCES ${TM_SRC} ${TM_HARNESS} ASSETS ${TM_ASSETS} TITLE "Tramontane Self-Playing")
target_compile_definitions(tramontane_auto PRIVATE TRAMONTANE_AUTO=1)
set_source_files_properties(src/main.c PROPERTIES COMPILE_DEFINITIONS cw_scene_app=harness_scene_app)

