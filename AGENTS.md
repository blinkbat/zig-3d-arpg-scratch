# AGENTS.md — Cinder Court

A top-down 3D action RPG in Zig 0.14.1 and raylib, built from the LTTP and Soulslike siblings. [README.md](README.md) covers the game, its controls, the Model Editor and the module table. [MAP_EDITOR.md](MAP_EDITOR.md) is the plan for the hand-placement map editor, which is not built yet. Read it before touching world data, placement, `arena.zig`, `grove.zig` or the court shader.

Keep this file lean. A rule earns a line only if an agent can't find it by opening the file it's about to edit.

Prefer no code comments. Reuse existing helpers. Ask before making product or design decisions. Don't commit, push or branch unless asked.

## Build and verify

- `zig` is not on PATH. `_zig.cmd` names the toolchain (`..\.zigtoolchain\zig-x86_64-windows-0.14.1\zig.exe`) once, and every script `call`s it:
  - `check.cmd`: type-check the exe and the tests. Loop on this.
  - `test.cmd`: run the tests.
  - `build.cmd`: build. Pass it `-Doptimize=ReleaseFast`, or `--prefix zig-out-dev` when the exe is open.
  - `run.cmd`: build and play.
  - `shot.cmd`: write captures to `shots\`, which is gitignored.
  - `bench.cmd`: print sim and draw ms for each scenario.
- `.cmd` files are CRLF (`.gitattributes`).
- Don't launch the interactive window. The owner plays the game and keeps the exe open.
- Verify with math. Write a test that asserts or prints the number. Take a shot only for changes that are genuinely new visually.
- Never build an autoplay bot to judge balance or difficulty.
- Tests live inline in each `src` file. A new file's tests only run once it is reachable from the `test {}` block at `main.zig:888`.
- CI (`.github/workflows/check.yml`) runs check, test and build on `windows-2022` with pinned Zig 0.14.1.
- raylib's audio module is compiled out (`raudio = false` in `build.zig`), so no `rl` audio calls.
- `main.zig` accepts `--shot` and `--bench`; any other argument is `error.UnknownArgument`. Dev entry points go there, e.g. `--map` from the map editor plan.

## The world is comptime (until map editor phase 1)

- Every placed thing is a constant, and moving or adding one ripples into derived comptime data, including the court shader's GLSL `const` arrays. [MAP_EDITOR.md §1](MAP_EDITOR.md#1-where-this-repo-stands) lists every consumer.
- Collision, sight, strikes and routing assume axis-aligned boxes. The only rotation a ruin gets is `Site.turned` (90°).
- `trunks.grow` pins every trunk node below `masonry.body_height` inside the octagonal foot. That is why trunk collision, pursuit and sight are exact for every recipe. Keep that pin.
- `grove.tuft` keeps the meadow on its original random stream even when blade counts change. Drawing extra randoms from that stream reshuffles every tuft on the court.
- Once maps are files, test with `worlds/test_*.world` and never edit the shipping map to try something out.

## Model Editor data (`wardrobe.zig`, `generation.zig`)

- **Save location:** Save writes `src/assets/looks.json` when it is run from a checkout. A checkout is found by walking up from the cwd, then from the exe dir, until a folder holds both `build.zig.zon` and `src/wardrobe.zig`. Outside a checkout, Save writes to the app-data folder `Cinder Court`.
- **Bundled defaults:** `looks.json` is `@embedFile`d as the build's defaults. Editing it changes the shipped models. It stays LF (`.gitattributes`).
- **Loading old saves:** older files load through `applySavedFields`, which falls back to the bundled defaults for missing fields. A new `Looks` field with no default value is `error.MissingField` on every existing save.
- **Generator rows:** the Generator tab's rows are the recipe struct's fields, in declaration order (`rowField` is `@enumFromInt(row)`). Reordering fields reorders the UI. A `u16` field displays and steps as a seed number.
- **Rebuilds:** `grove.Mesh.apply` rebuilds only the batches whose recipe changed. `arena.applyTrunks` caches trunk profiles against the tree and snag recipes.

## Rendering

- **Shadows:** the sun's shadow map caches the static casters in `sun_static` and draws actors over a copy of it each frame (`lighting.zig:280-342`). Anything that changes static geometry must clear `static_target`.
- **Vegetation draws:** `grove.Batch` is one world-space VBO per category, drawn as contiguous runs of the `Item`s the view `sees`. Item order is draw-run order.
- **Shaders:** GLSL 330 needs constant indices into sampler arrays, which is why `layer_fragment` unrolls `readLayer` per layer.
