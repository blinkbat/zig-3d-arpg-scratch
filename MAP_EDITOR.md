# Map editor plan

A hand-placement map editor for Cinder Court maps. You place every object yourself, one at a time; there are no scatter, pool or brush tools. Each new object gets random yaw, tilt and scale within per-kind bounds. Select it, and drags, the mouse wheel and sliders change those values live. Responsiveness comes before render quality: a transform edit never rebuilds geometry, and full quality catches up after a short pause.

Foundation: the editor in the sibling `../zig-soulslike` (`src/ui/editor.zig`, `src/world/worldfmt.zig`, `src/world/env.zig`; rules in its `AGENTS.md` under "The map is data"). Its file format and single-object model carry over. Its edit loop does not: every edit there replays the whole world, after a 0.28 s debounce.

## 1. Where this repo stands

Every placed thing is a comptime constant. Before the editor can exist, that data has to move to runtime.

| Data | Where it is baked in |
| --- | --- |
| Ruins (`masonry.sites`, 8) | `masonry.zig:81`, merged into AABB `arena.blocks` at comptime (`arena.zig:37`) |
| Snags (12) | `arena.snag_sites`, `arena.zig:111` |
| Leafy trees (up to 96) | Scattered at comptime by `treeSiteOpen` with a fixed seed (`arena.zig:126`) |
| Grass | Procedural meadow: a noise-thinned grid per 4 m patch (`grove.meadow`, `grove.zig:684`) |
| Braziers, gate pillars, lintel | `arena.zig:13-21` |
| Foe spawns, hero start | `arena.zig:79-89`; `game.zig:307` sizes the foe array from `foe_spawns.len` |
| Pursuit waypoints, route table | `arena.zig:565-607`, sized from `blocks.len` and `braziers.len` |
| Sight blockers | `arena.SightBlocks = StaticBitSet(blocks.len + trees.len)` |
| Court shader | `lighting.surface_fragment` (`lighting.zig:147`) writes the stone footprints, trunk feet and braziers into GLSL as `const` arrays |

Two geometry limits matter for random rotation:
- Ruins only rotate 90° (`Site.turned`), and collision, sight and routing all assume axis-aligned boxes.
- Trees have no transform: `trunks.Tree` holds only `x z radius scale seed snag`, and the vertices are baked in world space into one VBO per category (`grove.Mesh`).

The renderer already splits static from dynamic shadows. `sun_static` caches court and vegetation depth, and each frame's actors are drawn over a copy of it (`lighting.zig:280-342`). The editor's live tier uses that split (§5).

## 2. What carries over from the Souls-like

Taken:
- **`.world` text format.** One record per line in the form `key: positionals key=value`. `version:` comes first and older files migrate on load. Optional tails are written only when they differ from the default. Unknown keys are load errors. The writer and parser share one field table (`worldfmt.fieldsOf`).
- **Tilt as `lean` + `leanDir`.** Degrees off plumb plus a compass direction, pivoting about the ground origin so the base stays planted.
- **Atomic save:** write `path.tmp`, then rename it over the file. Tests may only write `test_*` paths.
- **Gauge slider behaviour** (`ui.zig:424`): a full-range track with −/+ step buttons. The track only moves after 4 px of drag, so a click never jumps the value, and values snap to the row's step.
- **Undo banked per gesture:** one entry per drag or slider gesture, not one per frame.
- **Orbit camera** (`editor.zig:1645`): wheel zoom ×(1−0.12·wheel), RMB-drag to look with pitch clamped to −1.45…−0.06, WASD pan at `dist*0.02`, F to focus.
- **F5 playtest from the camera target,** which flushes pending rebuilds first.
- **Picking:** a ray against a per-object bounding sphere centred at half height and shifted by the lean.

Left behind:
- Generator ops (`belt` / `disc` / `ring` / `line` / `ivy`), zones, density and coverage fields, re-roll and explode. That repo's own AGENTS.md calls generator ops a content mistake.
- Whole-map undo snapshots (24 copies of a 5.8 MB `Map`). Here, undo stores per-object before/after records.
- Index as identity (`Prop.op: u16`). Here, every object gets a runtime id that survives deletes and reorders.
- A full world replay on every place, move or delete.
- Transforms you can only edit as numbers in a panel.
- One 9.5k-line editor file. Here the code is split by concern from day one (§7).

## 3. Data model and file format

A placement is one flat record. Kind-specific fields are tails.

```zig
pub const Placement = struct {
    id: u32, // runtime only, assigned on load and on place; never written
    kind: Kind,
    x: f32,
    z: f32,
    yaw: f32 = 0, // degrees, 0 faces +Z
    lean: f32 = 0, // degrees off plumb
    lean_dir: f32 = 0, // compass degrees
    scale: f32 = 1,
    lift: f32 = 0, // metres off the floor; negative beds it in
    seed: u64 = 0,
    shape: Shape = .none, // ruins: w, d, top, missing, mirror
};
```

`Kind`: `tree`, `snag`, `grass`, `arch`, `pier`, `wall`, `brazier`, `gate`, `pib`, `slime`, `bloat`. The hero start is a header record.

```
version: 1
name: Cinder Court
start: 0 3.5 0
at: tree -11.2 6.4 212 1.04 lean=2.5 leanDir=140 seed=88213
at: snag -12.5 8 37 1 lean=6 leanDir=300 seed=4410
at: grass 3.1 -2.2 75 0.92 lean=9 leanDir=18 seed=120
at: arch -5.6 5.2 0 1 w=1.78 d=0.48 top=3.22
at: arch 9.8 -2.8 0 1 w=1.68 d=0.46 top=3.03 missing=4
at: brazier -3.6 -6.7 4 1
foe: pib -11.5 2 90
```

- **Files:** maps live in `worlds/*.world`.
- **Shipping map:** `worlds/cinder_court.world`, exported once from today's comptime values so the first map matches the current court exactly. That includes every meadow tuft as its own `at: grass` line.
- **Test maps:** `worlds/test_*.world`.
- **Map flag:** `--map <path>` boots a given map, next to the existing `--shot` and `--bench`.
- **Recipes:** generation recipes stay global in `looks.json`. Per-object variety comes from `seed`.

## 4. Placement and jitter

Clicking places the object under the cursor, at the ground hit on the floor plane `y = floor_y`. The placement ghost already carries the jitter that will be committed, so what you see is what lands. After each click the ghost re-rolls, ready for the next placement.

| Kind | Yaw | Lean | Scale | Seed |
| --- | --- | --- | --- | --- |
| tree | 0–360° | 0–4° | 0.78–1.28 | random |
| snag | 0–360° | 0–8° | 0.85–1.20 | random |
| grass | 0–360° | 0–12° | 0.80–1.25 | random |
| arch / pier / wall | 0–360° | 0–2° | 0.92–1.08 | — |
| brazier | 0–360° | 0–3° | 0.95–1.05 | — |
| gate | 0° | 0 | 1 | — |
| pib / slime / bloat | 0–360° | 0 | 1 | — |

- **Lean direction:** always 0–360°.
- **Origins of the ranges:** tree and snag scales match today's comptime ranges (`arena.zig:139` and `snag_sites`). The rest are starting values in one comptime table in `jitter.zig`, to tune by eye.
- **Foes:** they only get yaw, because scale and tilt would change gameplay.
- **Ruins:** lean is visual only. Collision uses the footprint at body height.
- **Trees:** lean rotates the growth about the base above walking height. `trunks.grow` already pins the basal flare up to `masonry.body_height`, so the trunk footprint, pursuit and sight stay exact.

## 5. Making edits feel instant

The rule: **a transform edit is a matrix, never a mesh.** Each object's geometry is built once in local space (base at the origin, identity transform) and cached by `(kind, seed, shape, recipe)`. Move, yaw, lean, scale and lift only change the matrix the object draws with, which costs nothing per frame.

The scene has two tiers.

- **Baked tier:** today's world-space batches (`grove.Mesh`: ruins, trees, grass). These are the play-quality, culled VBOs.
- **Live tier:** objects edited since the last bake. Each one draws from its cached local mesh with its own matrix, and its range in the baked batch is skipped. `Batch.draw` already walks per-item ranges, so skipping is a flag per `Item`.

| Edit | Same frame | After 0.25 s with no further edit |
| --- | --- | --- |
| Move, yaw, lean, scale, lift | Matrix update on the live object | Re-bake that batch on a worker thread, upload on the main thread, re-render `sun_static` |
| Seed, ruin shape, kind | Keep drawing the old mesh. Build the new local mesh on a worker and swap it in when ready | Same as above |
| Place | The ghost becomes a live object | Same as above |
| Delete | Skip its item range | Same as above |
| Undo / redo | Apply the record to the live tier | Same as above |

- **Shadows while dragging:** live objects draw into the per-frame actor layer of the sun shadow map, which already sits on top of the cached static depth. A dragged tree casts a correct shadow every frame, and the static cache is only re-rendered on bake.
- **Gameplay state is built only on F5 or when leaving the editor:** collision blocks, pursuit route table, sight blockers, and the shader's footprint and trunk data. The editor view does not draw the vision fog, so none of this needs to be current while editing.
- **Speed over quality while editing:** the retro post-filter stack is off in the editor viewport. P toggles a full-quality preview.
- **Measuring it:** a `--bench` scenario drags one tree and scrubs a slider for 360 frames and prints the frame time. The target is under 8 ms a frame while dragging.

## 6. Selection and manipulation

- **Pick:** a ray against bounding spheres, checking every object. A court-sized map has a few thousand objects at most, so no spatial grid is needed.
- **Selection:** click to select, Shift+click to add or remove, Esc to deselect.
- **Direct manipulation** (live, every frame):
    - LMB-drag the selection to move it on the floor.
    - Wheel: yaw. Shift+wheel: scale. Alt+wheel: lean. Ctrl+wheel: lean direction. Hold Ctrl for fine steps.
    - With nothing grabbed, the wheel zooms the camera.
- **Property panel:**
    - Gauge sliders for yaw, lean, lean dir, scale, lift and seed. The seed slider has a "new seed" button.
    - Ruins add w, d, top, missing and mirror.
    - With several objects selected, a slider shifts each object by the same delta.
- **Undo:** each gesture becomes one entry. The pre-edit records are banked on mouse-down and the post-edit records are pushed on release.
- **Keys:**
    - Del: delete.
    - Ctrl+D: duplicate in place with fresh jitter.
    - Ctrl+Z / Ctrl+Y: undo / redo.
    - Ctrl+S: save.
    - F5: playtest from the camera target, Esc to return.
- **Palette:** a list of kinds in a left sidebar, in the same style as the Model Editor's model list.

## 7. Build order

Each phase ends with a test that checks a number, not a screenshot.

1. **The world as runtime data.**
    - Add `world.zig` (`Placement`, `World`, parse and write) and export `worlds/cinder_court.world`.
    - Move every consumer in §1 from comptime to the loaded `World`:
        - `arena.blocks`, trees, spawns, waypoints and route table, `SightBlocks` (capped or dynamic bitset).
        - The foe array in `game.zig`.
        - `grove.Mesh` builders.
    - The court shader's footprints, trunks and braziers move from GLSL constants to a float data texture.
    - Add `--map`.
    - Test: the loaded world reproduces the old comptime blocks, trees, spawns, waypoints and grass vertices exactly. That test is written before the comptime code is deleted.
2. **Arbitrary orientation.**
    - `Site.turned` becomes yaw.
    - `Block` becomes an oriented box, through `clearWalk`, the waypoint corners, `sightCoverage`, `clearStrike` and the shader.
    - Tree lean is applied in `trunks.grow`, and trunk profiles follow it.
    - Tests: a wall at yaw 30° blocks a segment through its centre and admits one just past its rotated end. A tree at lean 4° keeps its trunk foot at `(x, z)`.
3. **Editor shell.**
    - A "Map Editor" entry on the title and pause menus.
    - Orbit camera, floor raycast, palette.
    - Place with jitter and a ghost; delete; save, open and new; per-record undo.
    - Files: `src/editor.zig` (state, input), `src/editor_panel.zig` (widgets), `src/jitter.zig`.
    - Test: placing in `test_place.world` writes, reloads and round-trips every field.
4. **Live tier.**
    - Local-space specimen cache, per-object matrix draw, dirty set.
    - Debounced bake on a worker thread, actor-layer shadows for live objects.
    - File: `src/editor_view.zig`.
    - Tests: the editor bench prints the drag frame time, and a baked object's vertices equal its live mesh under its matrix.
5. **Selection and manipulation.** Pick, drag, wheel modifiers, property panel, Shift+click multi-select.
6. **Playtest.** F5 rebuilds gameplay state and plays from the camera target. Esc restores the editor with selection and undo intact.

## 8. Open questions

- Is every map the 28 m twelve-sided court, or does a map need its own floor shape or terrain? This decides whether phase 1 adds a floor record, or terrain editing comes into scope.
- Grass: should the existing meadow be exported as individual tufts that you then edit by hand, or should maps start with no grass?
- Should the gate and braziers be placeable like everything else? The plan above assumes yes.
- Do you want R to re-roll the jitter on the selection?
- Do you want box (marquee) selection, or is Shift+click enough?
