# Shared by the scripts here: the tool check, the pinned dependencies (scripts/deps.lock, fetched into deps/ on
# first use) and each game's assets (games/<game>/assets.lock). Sourced, not run.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPS="$ROOT/deps"
SDKS="$DEPS/cartwheel-sdk"

missing=()
need() { command -v "$1" >/dev/null 2>&1 || missing+=("$1: $2"); }
check_tools() {
  need cmake "3.20 or newer: https://cmake.org"
  need ninja "https://ninja-build.org"
  need curl "for fetching the pinned releases"
  need tar "for unpacking the engine SDK"
  need unzip "for unpacking the Lua player's tools"
  need node "Node.js 20 or newer: https://nodejs.org"
  if [ ${#missing[@]} -gt 0 ]; then
    echo "missing tools:" >&2
    printf '  %s\n' "${missing[@]}" >&2
    exit 1
  fi
}

host_target() {
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) echo linux-x64 ;;
    *) echo "the C carts build on Linux x64 (the cart toolchain, wasi-sdk, runs there)" >&2; exit 1 ;;
  esac
}

sha_of() { if command -v sha256sum >/dev/null; then sha256sum; else shasum -a 256; fi | cut -c1-16; }
sha_check() { if command -v sha256sum >/dev/null; then sha256sum -c --quiet -; else shasum -a 256 -c --quiet -; fi; }
lock_line() { grep -E "^$1[[:space:]]" "$ROOT/scripts/deps.lock" || { echo "scripts/deps.lock pins no $1" >&2; exit 1; }; }

# fetch_file <lock name> <file>: one pinned file (sha256 checked), fetched once; again when the pin changes
fetch_file() {
  local name=$1 dst=$2 url ver sha
  read -r _ url ver sha <<< "$(lock_line "$name")"
  [ -f "$dst" ] && [ -f "$dst.version" ] && [ "$(cat "$dst.version")" = "$ver $sha" ] && return 0
  echo "fetching $name $ver" >&2
  mkdir -p "$(dirname "$dst")"
  curl -fsSL "$url" -o "$dst.part" || { echo "download failed: $url" >&2; exit 1; }
  echo "$sha  $dst.part" | sha_check || { echo "$dst: sha256 mismatch" >&2; rm -f "$dst.part"; exit 1; }
  mv -f "$dst.part" "$dst"
  echo "$ver $sha" > "$dst.version"
}

# fetch_dep <lock name> <dir>: a pinned .tar.gz unpacked into <dir> (once; again when the pin changes)
fetch_dep() {
  local name=$1 dst=$2 url ver sha tgz
  read -r _ url ver sha <<< "$(lock_line "$name")"
  [ -f "$dst/.version" ] && [ "$(cat "$dst/.version")" = "$ver $sha" ] && return 0
  echo "fetching $name $ver" >&2
  mkdir -p "$DEPS/.dl"
  tgz="$DEPS/.dl/${name##*:}-$ver.tar.gz"
  [ -f "$tgz" ] || { curl -fsSL "$url" -o "$tgz.part" && mv -f "$tgz.part" "$tgz"; } || { echo "download failed: $url" >&2; exit 1; }
  echo "$sha  $tgz" | sha_check || { echo "$tgz: sha256 mismatch" >&2; rm -f "$tgz"; exit 1; }
  rm -rf "$dst" && mkdir -p "$dst"
  tar -xzf "$tgz" -C "$dst" --strip-components=1
  rm -f "$tgz"
  echo "$ver $sha" > "$dst/.version"
}

# sdk <target>: the engine SDK's directory (cart-wgpu brings its own toolchain)
sdk() {
  local t=$1
  fetch_dep "cartwheel-sdk:$t" "$SDKS/$t"
  case "$t" in
    cart-wgpu) "$SDKS/$t/scripts/fetch-deps.sh" --only wasi-sdk,binaryen >/dev/null ;;
  esac
  echo "$SDKS/$t"
}

# The Lua player and its tools. By default the release scripts/deps.lock pins (deps/cel/<tag>). CEL_CHECKOUT names
# a cartwheel-engine-lua checkout instead, built there with ./build.sh and RELEASE=1 BUILD=build-rel ./build.sh:
# for a player that is not released yet. cel_id says which one a build used; the results tables carry it.
cel_tag() { local ver; read -r _ _ ver _ <<< "$(lock_line cel:tools)"; echo "$ver"; }
cel_dir() {
  if [ -n "${CEL_CHECKOUT:-}" ]; then echo "$CEL_CHECKOUT"; return; fi
  local tag d url ver sha
  tag="$(cel_tag)"; d="$DEPS/cel/$tag"
  fetch_file cel:tools "$d/tools.zip"
  if [ ! -f "$d/tools/pack.mjs" ] || [ "$d/tools.zip" -nt "$d/tools/pack.mjs" ]; then
    rm -rf "$d/unpack" "$d/tools" && mkdir -p "$d/unpack"
    unzip -q -o "$d/tools.zip" -d "$d/unpack"
    mv "$d"/unpack/*/tools "$d/tools" && rm -rf "$d/unpack" && touch "$d/tools/pack.mjs"
  fi
  mkdir -p "$d/build/player"
  fetch_file cel:player-release "$d/build/player/player-release.wasc"
  fetch_file cel:player-dev "$d/build/player/player-dev.wasc"
  echo "$d"
}
cel_tools() { echo "$(cel_dir)/tools"; }
cel_player() { # cel_player dev|release
  local f; f="$(cel_dir)/build/player/player-$1.wasc"
  [ -f "$f" ] || { echo "no $f (CEL_CHECKOUT: build it there: ./build.sh, and RELEASE=1 BUILD=build-rel ./build.sh)" >&2; exit 1; }
  echo "$f"
}
cel_luac() {
  local d; d="$(cel_dir)"
  if [ -f "$d/tools/luac.wasm" ]; then echo "$d/tools/luac.wasm"; else echo "$d/build/tools/luac.wasm"; fi
}
cel_id() { # the player's name for a results table: the release tag, or the checkout's commit
  if [ -n "${CEL_CHECKOUT:-}" ]; then
    echo "checkout $(git -C "$CEL_CHECKOUT" describe --tags --always --dirty 2>/dev/null || echo unknown)"
  else cel_tag; fi
}

# game_assets <game>: the game's art as its home repository has it at the recorded commit, one file at a time
# (games/<game>/assets.lock: sha256 and path a line) into games/<game>/assets. A file comes from a checkout of the
# home repository beside this one when there is one that has the commit (HOME_REPOS names another directory of
# checkouts; read only, by git show), else from the lock's base URL. Every file is checked against its sha256.
game_assets() {
  local g=$1 d lock base commit repo sub sha path src
  d="$ROOT/games/$g/assets"; lock="$ROOT/games/$g/assets.lock"
  base="$(sed -n 's/^base //p' "$lock")"; commit="$(sed -n 's/^commit //p' "$lock")"
  if [ ! -f "$d/.version" ] || [ "$(cat "$d/.version")" != "$(sha_of < "$lock")" ]; then
    echo "fetching $g's assets at ${commit:0:7}" >&2
    repo="$(echo "$base" | sed -E 's|^https://raw.githubusercontent.com/[^/]+/([^/]+)/[^/]+/.*$|\1|')"
    sub="$(echo "$base" | sed -E 's|^https://raw.githubusercontent.com/[^/]+/[^/]+/[^/]+/(.*)$|\1|')"
    src="${HOME_REPOS:-$ROOT/..}/$repo"
    git -C "$src" cat-file -e "$commit^{commit}" 2>/dev/null || src=""
    while read -r sha path; do
      case "$sha" in '#'*|commit|base|'') continue ;; esac
      if [ ! -f "$d/$path" ] || ! echo "$sha  $d/$path" | sha_check 2>/dev/null; then
        mkdir -p "$(dirname "$d/$path")"
        if [ -n "$src" ]; then git -C "$src" show "$commit:$sub/$path" > "$d/$path.part"
        else curl -fsSL "$base/$path" -o "$d/$path.part" || { echo "download failed: $base/$path" >&2; exit 1; }; fi
        echo "$sha  $d/$path.part" | sha_check || { echo "$d/$path: sha256 mismatch" >&2; rm -f "$d/$path.part"; exit 1; }
        mv -f "$d/$path.part" "$d/$path"
      fi
    done < "$lock"
    sha_of < "$lock" > "$d/.version"
  fi
  echo "$d"
}

# games: every game here (a directory of games/ with a game.json)
games() { local f; for f in "$ROOT"/games/*/game.json; do [ -f "$f" ] && basename "$(dirname "$f")"; done; }
