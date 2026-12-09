#!/usr/bin/env bash
# Build every pair: each game in C (games/<game>/c, compiled against the pinned engine SDK) and in Lua
# (games/<game>/lua, packed onto the pinned Lua player with no compile). The first run fetches the engine SDK, the
# Lua player's release and each game's assets (scripts/deps.lock, games/<game>/assets.lock).
#   ./build.sh                 development carts: games/<game>/{c,lua}/build/cart-wgpu/carts/
#   RELEASE=1 ./build.sh       the carts a comparison times (ThinLTO and wasm-opt for C; the release player and
#                              bytecode for Lua): games/<game>/{c,lua}/build-rel/cart-wgpu/carts/
#   GAMES="crawler" ./build.sh only these games;  ONLY=c|lua  one side
#   CEL_CHECKOUT=<dir> ./build.sh   pack onto the players a cartwheel-engine-lua checkout built (not released yet)
. "$(dirname "$0")/scripts/lib.sh"
check_tools
host=$(host_target)
native=$(sdk "$host")
cart=$(sdk cart-wgpu)
tools=$(cd "$(cel_tools)" && pwd -P) # the real path: pack.mjs runs only when argv[1] is its own path, and deps may be a link
dev=$([ -n "${RELEASE:-}" ] && echo OFF || echo ON)
kind=$([ -n "${RELEASE:-}" ] && echo release || echo dev)
tree=$([ -n "${RELEASE:-}" ] && echo build-rel || echo build)
tree=${BUILD:-$tree}
player=$(cel_player "$kind")
luac=$(cel_luac)

for g in ${GAMES:-$(games)}; do
  d="$ROOT/games/$g"
  [ -f "$d/assets.lock" ] && game_assets "$g" >/dev/null
  if [ "${ONLY:-c}" = c ]; then
    cmake -S "$d/c" -B "$d/c/$tree/cart-wgpu" -G Ninja -DCMAKE_BUILD_TYPE=Release \
      -Dcartwheel_DIR="$cart/lib/cmake/cartwheel" -DCMAKE_TOOLCHAIN_FILE="$cart/cmake/cart.cmake" \
      -DCW_CWPACK="$native/bin/cwpack" -DCW_CART_DEV="$dev" ${CMAKE_ARGS:-} >/dev/null
    ninja -C "$d/c/$tree/cart-wgpu"
    echo "built games/$g/c/$tree/cart-wgpu/carts ($kind, C)"
  fi
  if [ "${ONLY:-lua}" = lua ]; then
    mkdir -p "$d/lua/$tree/cart-wgpu/carts"
    # every roots*.txt is a cart: roots.txt the game (its `app`), roots_<variant>.txt <app>_<variant>; roots_c.txt is
    # the C side's pack list (the C game packs the Lua port's files and art), not a Lua cart
    app=$(sed -n 's/^app *= *"\{0,1\}\([A-Za-z_][A-Za-z0-9_]*\).*/\1/p' "$d/lua/project.cwproj" | head -1)
    for roots in "$d"/lua/roots*.txt; do
      v=$(basename "$roots" .txt); v=${v#roots}; name="$app$v"
      [ "$v" = _c ] && continue
      # shellcheck disable=SC2046
      node "$tools/pack.mjs" "$d/lua" --roots "$(basename "$roots")" --name "$name" -o "$d/lua/$tree/cart-wgpu/carts/$name.wasc" \
        --player "$player" --cwpack "$native/bin/cwpack" --work "$d/lua/$tree/packs/$name" -q \
        $([ -n "${RELEASE:-}" ] && echo --release --luac "$luac")
    done
    echo "built games/$g/lua/$tree/cart-wgpu/carts ($kind, Lua on the player $(cel_id))"
  fi
done
