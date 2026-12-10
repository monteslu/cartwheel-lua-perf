# C against Lua, on real games

Graphics-heavy [cartwheel](https://github.com/monteslu/cartwheel-engine) games, each one twice: in C, as its home
repository has it, and in Lua, a source port that runs on the prebuilt player of
[cartwheel-engine-lua](https://github.com/monteslu/cartwheel-engine-lua). One command checks that each pair is the
same game and times it, so every release of the Lua player can say how close Lua is to C on games that draw a lot.

## What is here

| Path | What |
|---|---|
| `games/<game>/game.json` | the pair's manifest: the home repository, the commit and the path the C was copied from, what the identity check compares and what the suite times |
| `games/<game>/c/` | the C game: its sources copied unchanged at that commit (`src/`), its program table generated again for the pinned engine, and what this repository adds round it (`CMakeLists.txt`, `timed/`: the same game with its hooks timed) |
| `games/<game>/lua/` | the Lua port: the same functions in the same order with the same constants, one `.lua` file a C file |
| `games/<game>/assets.lock` | the game's art at that commit: one line a file, sha256 and path, fetched into `games/<game>/assets/` on the first build |
| `games/<game>/tests/` | the game's own checks, one set for both builds |
| `scripts/deps.lock` | the pins: one release of the Lua player (its tools and its player cart) and the engine release it is built on, as the C SDK |
| `build.sh` | builds both sides of every pair |
| `suite.mjs` | the suite |
| `tools/` | `identity.mjs` (two carts' state at the same frames), `measure.mjs` (one timing measurement), `pairs.mjs` (a paired log read back), `lib/romdev.mjs` (the client of the romdev server the carts run on) |
| `results/` | a table a player release |

The home repositories are never edited, and a copy is refreshed only on purpose (a new commit in `game.json`, the
files copied again, `assets.lock` written again), so the C side of a comparison never moves under the Lua side.

## Games

| Game | C from | What it draws | Lua port |
|---|---|---|---|
| Crawler | more-cartwheel-examples `85a992c`, `games/crawler` | a maze dungeon from above: hundreds of monsters steered by the engine's crowd over a navmesh, instanced walls and monsters, clustered torch lights over baked light, shots, particles | `games/crawler/lua`: a source port of all of it (sim, bots, view, effects, HUD, sound); the same state hash as C at every compared frame with the bots, the crowded floor and a pad schedule, the same pictures byte for byte |
| Pirates | more-cartwheel-examples `85a992c`, `games/pirates`, as cartwheel-engine-lua carries it at `f1f8104` | six sailing ships on the engine's water: cannonballs, crates, shorelines, wind-routing captains, particles, a volcano | `games/pirates/lua` (cartwheel-engine-lua's port at `f1f8104`) |
| Tramontane | cartwheel-boardgames `397b4bf`, `games/tramontane`, as cartwheel-engine-lua carries it at `f1f8104` | a board game whose computer seats run the engine's game-tree search over the game's own rules: the case where Lua code is called thousands of times a tick | `games/tramontane/lua` (cartwheel-engine-lua's port at `f1f8104`) |

## Build

Linux x64, with cmake, ninja, curl, unzip and Node 20 or later:

```sh
./build.sh              # development carts: games/<game>/{c,lua}/build/cart-wgpu/carts/
RELEASE=1 ./build.sh    # the carts the suite times: .../build-rel/cart-wgpu/carts/
```

The C side is compiled against the engine SDK. The Lua side is not compiled at all: the release's `tools/pack.mjs`
packs the `.lua` files and the assets onto the release's player cart (as bytecode with `RELEASE=1`).
`CEL_CHECKOUT=<a cartwheel-engine-lua checkout>` packs onto the players built there instead, for a player that is
not released yet; a results table names the player it was made with.

## The suite

```sh
node suite.mjs list                 # the pairs
node suite.mjs run [game ...]       # identity, then the timing on GL and WebGPU, then the table
node suite.mjs identity [game ...]  # the Lua cart's state against the C cart's, frame for frame
node suite.mjs gates [game ...]     # each game's own checks, both builds
node suite.mjs time [game ...]      # the paired timing alone;  --aa: the C cart against itself
node suite.mjs table                # results/<player>.md from the timing logs
```

Carts run on a [romdev](https://github.com/monteslu/romdev) server (`ROMDEV_URL`, default `http://127.0.0.1:7331`),
headless, on GL or WebGPU.

- **Identity.** Each game hashes its simulation every tick and publishes the number as a debug field. The C cart
  and the Lua cart must give the same numbers at every compared frame, with no input (the game's own bots) or one
  pad schedule for both. Every identity check has a control that must fail: a cart that is another game state.
- **Timing.** The two builds are measured in rounds that alternate (C then Lua, Lua then C), so drift cancels inside
  each pair: 900 frames a measurement, the last 600 counted, at High and 1920 x 1080. A line holds the frame
  (cart CPU then GPU) at p50 and p95, the cart's CPU time, the GPU time, the time inside the game's own hooks, the
  Lua collector's steps and the machine's CPU clock. A round whose clock fell under 85% of the 90th percentile of the
  rounds' clocks (so one round that caught a passing boost cannot leave the others out) is left
  out and run again. `PERF_AB` names a runner that holds one GPU for the whole pair (see the header of `suite.mjs`);
  without it the rounds run against `ROMDEV_URL` with no GPU held.
- **The table** gives, for each scene and backend: the frame at p50 and p95 for C and Lua, Lua minus C with its 95%
  interval, whether Lua is within 5% of C, Lua's share of its frame, what Lua adds inside the hooks, and the
  collector's longest step.

## Adding a game

1. Copy the game's sources from its home repository at one commit into `games/<game>/c/src`, unchanged; write
   `game.json` (the repository, the commit, the path) and `assets.lock` (sha256 and path of each asset file there).
2. `games/<game>/c/CMakeLists.txt`: the game, its self-playing variant, and a timed variant (`timed/`: the game's
   hooks wrapped with the engine's clock, published as `host.game.us_frame`, `us_fixed`, `us_render`). Generate the
   program table again for the pinned engine (`node deps/cartwheel-sdk/linux-x64/tools/programs.mjs --table <file>`).
3. Port it into `games/<game>/lua`: a file a C file, C's names, every float rounded as C holds it
   (`math.fround`), so the state hash is C's number at every tick.
4. Give `game.json` its `identity` and `timing` entries, and the game's own checks a `tests/run.mjs` that takes
   `--build c|lua`.

## License

MIT (see [LICENSE](LICENSE)). Each game keeps its own license and credits (`games/<game>/c`).
