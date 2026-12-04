# AGENTS.md — Wanderer

An open-world, top-down 3D action RPG in Zig 0.14.1 and raylib, built from the LTTP and Soulslike siblings. [README.md](README.md) covers the game, its controls, the Editor and the module table. [MAP_EDITOR.md](MAP_EDITOR.md) is the design the Editor was built from. Read it before touching world data, placement, `world.zig`, `arena.zig`, `grove.zig`, the `editor*.zig` files or the surface shader. [WATER.md](WATER.md) is the rule water follows; read it before touching ponds in `terrain.zig` or the water in `surface.frag`.

Keep this file lean. A rule earns a line only if an agent can't find it by opening the file it's about to edit.

Prefer no code comments. Reuse existing helpers. Ask before making product or design decisions. Don't commit, push or branch unless asked.

## Build and verify

- `zig` is not on PATH. `_zig.cmd` names the toolchain (`..\.zigtoolchain\zig-x86_64-windows-0.14.1\zig.exe`) once, and every script `call`s it:
  - `check.cmd`: type-check the exe and the tests with no LLVM codegen (`-fno-emit-bin`), so link errors only show in `test`/`build`. Loop on this.
  - `test.cmd`: run the tests.
  - `build.cmd`: build. Pass it `-Doptimize=ReleaseFast`, or `--prefix zig-out-dev` when the exe is open.
  - `run.cmd`: build and play.
  - `shot.cmd`: write captures to `shots\`, which is gitignored.
  - `bench.cmd`: print sim and draw ms for each scenario.
- `.cmd` files are CRLF (`.gitattributes`).
- Don't launch the interactive window. The owner plays the game and keeps the exe open.
- Verify with math. Write a test that asserts or prints the number. Take a shot only for changes that are genuinely new visually.
- Never build an autoplay bot to judge balance or difficulty.
- Tests live inline in each `src` file. A new file's tests only run once it is reachable from the `test {}` block in `main.zig`.
- CI (`.github/workflows/check.yml`) runs check, test and build as one `zig build` on `windows-2022` with pinned Zig 0.14.1, caching the toolchain and Zig's global cache.
- raylib's audio module is compiled out (`raudio = false` in `build.zig`), so no `rl` audio calls.
- `main.zig` accepts `--map <path>` for play. Its mutually exclusive hidden modes are `--shot`, `--bench` and `--ground-examples`, each using a bundled fixture.
- The exe reserves a 512 MB stack (`build.zig`): every `Game` carries its fog grid by value.

## Maps are data (`world.zig`, `arena.zig`)

- A map is a `worlds/*.world` text file of `at:` records. `world.fieldsOf` is the one field table the writer and parser share; unknown keys and non-finite or out-of-range values are load errors. The Object tab's gauges (`editor.kindFields`) are tested against it.
- `src/map_files.zig` names the folder, extension and `test_` prefix for both `build.zig` and `world.zig`.
- The build embeds every `worlds/*.world`. Names starting `test_` are fixtures, never shipping maps. Play boots the first shipping map by name (`worlds/start.world`), or an empty floor when there is none.
- Tests and `--shot`/`--bench` run on `worlds/test_fixture.world`. Test with your own `worlds/test_*.world`; never edit a shipping map to try something out. `world.writeFile` refuses non-`test_` paths under test.
- `arena.load(world)` builds stone footprints and the waypoint graph for play. Editor bakes use `arena.loadEditor` to skip pursuit routing. `arena.applyTrunks` builds profiles for the active recipes. Each successful load advances its arena's generation. Map-dependent render and sight caches use the active ground's globally unique build serial.
- Ground is a 0.5 m grid of levels, water, cover and border styles in `World.terrain` (`terrain.zig`), saved as `ground:`/`water:`/`cover:`/`border:` rows. Each `terrain.Cover` is drawn by the `wardrobe.Part` of the same name; the surface shader reads covers from the second plane of the ground texture and never blends one across a step. `Ground.build` bakes ramps and ladders into it. Everything stands on it through `Ground.seat`, which adds the ground's rise to `lift`: build geometry and gameplay from seated placements.
- The loader and editor share `arena.PlacementCap`. Ramp and ladder limits live in `terrain.zig`, and split foes must fit `game.foe_slots`. `SightBlocks` only touches the words the loaded map uses.
- Ruins turn by any yaw. Every `Block` is an oriented box (`masonry.Turn`); collision, sight, strikes, waypoints and the surface shader work in its frame via `local`/`world`. Quarter turns are exact, so axis-aligned maps stay bit-identical.
- Trees take yaw and lean in `trunks.grow`: the trunk is posed about its foot and then re-pinned, and the crown's vertices get the same `Tree.pose`.
- `trunks.grow` pins every trunk node below `masonry.body_height` inside the octagonal foot. That is why trunk collision, pursuit and sight are exact for every recipe. Keep that pin.
- A tuft's blades come from its own `seed`; `grove.tuft` keeps them on their original random stream even when blade counts change.

## Editor (`editor*.zig`, `jitter.zig`)

- Transform edits reuse a local specimen and hide the baked `grove` item. `grove.liveMatrices` poses tree and snag segments on the pinned trunk and gives other objects a single matrix. `editor_view` rebakes on a worker 0.25 s after the last edit.
- Every map mutation goes through `Editor` so it lands in `changes` for the live tier. Undo is per gesture: `beginGesture` banks the selection, `endGesture` pushes one entry; a refused drag uses `cancelGesture`.
- `Editor.changeLooks` groups live Look edits. `bankLooks` adds them to the shared undo stack when they settle or before the next map action. Ctrl+S saves the map and `looks.json` separately, each by its own location rules.
- Editor bakes refresh shader map data through `arena.loadEditor`. F5 uses `Arena.loadPlaytest` to validate the start before activation. Leaving uses `Arena.load`.
- Stone UVs pack the fog point in their fraction and the variation sample in whole steps of 2 (`art.stoneUV`); the surface shader unpacks both.

## Look data (`wardrobe.zig`, `looks_store.zig`, `generation.zig`)

- **Save location:** Save writes `src/assets/looks.json` when it is run from a checkout. A checkout is found by walking up from the cwd, then from the exe dir, until a folder holds both `build.zig.zon` and `src/wardrobe.zig`. Outside a checkout, Save writes to the app-data folder `Wanderer`.
- **Bundled defaults:** `looks.json` is `@embedFile`d as the build's defaults. Editing it changes the shipped models. It stays LF (`.gitattributes`).
- **Loading old saves:** older files load through `applySavedFields`, which falls back to the bundled defaults for missing fields. A new `Looks` field with no default value is `error.MissingField` on every existing save.
- **Generator rows:** the Generator panel's rows are the recipe struct's fields, in declaration order (`rowField` is `@enumFromInt(row)`). Reordering fields reorders the UI. A `u16` field displays and steps as a seed number. Tree and snag enum fields and their option names are also `.world` keys and values (`gen.Style`), so renaming one breaks saved maps.
- **Rebuilds:** `grove.Mesh.apply` rebuilds only the batches whose recipe changed. `arena.applyTrunks` caches trunk profiles against the tree and snag recipes.

## Rendering

- Keep the whole game low-poly, including terrain, props and characters. Round silhouettes with a few broad, flat-shaded facets. Vary shape, proportions, size, color and texture scale within each material or family. Keep variation stable across frames and map loads. Cliff faces are brown earth, and built ruins are stone.
- **Shadows:** the sun's shadow map caches the static casters in `sun_static` and draws actors over a copy of it whenever actors, the light or the snapped target change (`Renderer.sunlightMap`, `Renderer.drawShadows`). Anything that changes static geometry must call `Renderer.dropCachedShadows`.
- **Vegetation draws:** `grove.Batch` is one world-space VBO per category, drawn as contiguous runs of the visible `Item`s the view `sees`. Item order is draw-run order.
- **Map data:** stone footprints and frames, trunk feet and braziers reach the surface shader through the `mapData` float texture (`MapRow` rows), not GLSL constants. The surface shader's `model` uniform stays identity except during live editor draws.
- **Shaders:** GLSL 330 needs constant indices into sampler arrays, which is why `layer_fragment` unrolls `readLayer` per layer.
