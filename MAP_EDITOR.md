# Map editor plan

Status: built, phases 1–7. The Editor entry on the title and pause menus opens it; README.md documents its controls. §1 describes the code as it stood before phase 1.

A hand-placement map editor for Wanderer maps. You place every object yourself, one at a time; there are no scatter, pool or brush tools. Each new object gets random yaw, tilt and scale within per-kind bounds. Select it, and drags, the mouse wheel and sliders change those values live. Responsiveness comes before render quality: a transform edit never rebuilds geometry, and full quality catches up after a short pause.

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
| Surface shader | `lighting.surface_fragment` (`lighting.zig:147`) wrote the stone footprints, trunk feet and braziers into GLSL as `const` arrays |
| Floor shape | A twelve-sided platform: `arena.sides`, `top_radius` and `apothem` (`arena.zig:7-12`). Used by `floorClearance` and the `moveStep` edge clamp (`arena.zig:174-269`), the waypoint limit (`arena.zig:586`), the plinth (`art.zig:239`) and the vision grid size (`vision.zig:6`) |

Two geometry limits matter for random rotation:
- Ruins only rotate 90° (`Site.turned`), and collision, sight and routing all assume axis-aligned boxes.
- Trees have no transform: `trunks.Tree` holds only `x z radius scale seed snag`, and the vertices are baked in world space into one VBO per category (`grove.Mesh`).

The renderer already splits static from dynamic shadows. `sun_static` caches ground and vegetation depth, and each frame's actors are drawn over a copy of it (`lighting.zig:280-342`). The editor's live tier uses that split (§5).

## 2. What carries over from the Souls-like

Taken:
- **`.world` text format.** One record per line in the form `key: positionals key=value`. `version:` comes first and older files migrate on load. Optional tails are written only when they differ from the default. Unknown keys are load errors. The writer and parser share one field table (`worldfmt.fieldsOf`).
- **Tilt as `lean` + `leanDir`.** Degrees off plumb plus a compass direction, pivoting about the ground origin so the base stays planted.
- **Atomic save:** write `path.tmp`, then rename it over the file. Tests may only write `test_*` paths.
- **Gauge slider behaviour** (`ui.zig:424`): a full-range track with −/+ step buttons. The track only moves after 4 px of drag, so a click never jumps the value, and values snap to the row's step.
- **Undo banked per gesture:** one entry per drag or slider gesture, not one per frame.
- **Orbit camera** (`editor.zig:1645`): wheel zoom ×(1−0.12·wheel), RMB-drag to look with pitch clamped to −1.45…−0.3 here (the orthographic near plane cuts the ground off above that), WASD pan at `dist*0.02`, F to focus.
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
    id: u32 = unplaced_id, // 0 until placed; runtime only, never written
    kind: Kind,
    x: f32,
    z: f32,
    yaw: f32 = 0, // degrees, 0 faces +Z
    lean: f32 = 0, // degrees off plumb
    lean_dir: f32 = 0, // compass degrees
    scale: f32 = 1,
    lift: f32 = 0, // metres off the floor; negative beds it in
    seed: u64 = 0,
    shape: Shape = .{},
    style: ?gen.Style = null,
};
```

`Kind`: `tree`, `snag`, `grass`, `arch`, `pier`, `wall`, `brazier`, `gate`, `pib`, `slime`, `bloat`, `golem`, `ramp`, `ladder`, `bird`. The hero start is a header record, and so is `climate: showers`, which a map writes only when it opts into the weather cycle.

The ground is painted, not placed: a 128 × 128 grid of 0.5 m cells covering the largest floor, each with a level (-4 to 4, 2.4 m a step), an optional water level and a cover (`moss`, `loam`, `dirt`, `dark_dirt`, `light_grass`). Water stands only in a basin whose rim holds it; `Ground.build` dries any body that runs off. `ground: <row> <level>*<count> ...`, `water: <row> ...` (`_` for none) and `cover: <row> <name>*<count> ...` write only the rows that differ from flat, dry and moss. Ramps and ladders are placements that shape it.

```
version: 2
name: Example
floor: 54 54
start: 0 3.5 0
at: tree -11.2 6.4 212 1.04 lean=2.5 leanDir=140 seed=88213
at: snag -12.5 8 37 1 lean=6 leanDir=300 seed=4410
at: grass 3.1 -2.2 75 0.92 lean=9 leanDir=18 seed=120
at: arch -5.6 5.2 0 1 w=1.78 d=0.48 top=3.22
at: arch 9.8 -2.8 0 1 w=1.68 d=0.46 top=3.03 missing=4
at: brazier -3.6 -6.7 4 1
at: pib -11.5 2 90
```

- **Files:** maps live in `worlds/*.world`. Version 2 added the `ground:` and `water:` rows; version 1 files load as flat, dry ground. Version 3 added `cover:` rows; older files load as moss.
- **Floor:** every map is a rectangle centred on the origin, `floor: <width> <depth>` in metres. The old comptime layout became 54 × 54, the square around its 27.05 m apothem, so every object stays on the floor. The edge clamp, waypoint limit and ground slab work from the rectangle's half extents. The vision grid is sized for the largest floor (`world.max_floor`, 64 m), so a `Game` stays copyable.
- **Foes:** foes are `at:` records like every other kind, so one record type and one field table cover the whole map.
- **Shipping maps:** there will be several. Every `worlds/*.world` that isn't a `test_*` is a shipping map, and the build embeds them all, like `looks.json`. Play boots the first by name (`start`); with none, an empty floor. The old comptime layout was exported once to `worlds/test_fixture.world`, the fixture for tests, `--shot` and `--bench`. The meadow was not exported: every tuft is placed by hand. Save writes back to the checkout. Outside a checkout it writes to the `Wanderer` app-data folder, as `looks.json` does. `--map` overrides which map boots.
- **Trunk radius:** derived from scale, not stored: `0.205 × scale` for trees and `0.275 × scale` for snags (the midpoints of today's random ranges).
- **Test maps:** `worlds/test_*.world`.
- **Map flag:** `--map <path>` boots a given map, next to the existing `--shot` and `--bench`.
- **Recipes:** generation recipes stay global in `looks.json`. Per-object variety comes from `seed`. A tree or snag may also set any of its generator's option rows for itself (`Placement.style`, written as `crown=weeping leafShape=lance`); unset rows follow `looks.json`, and `Recipes.with` resolves them where the tree grows.
- **Own looks:** any placed object but a landform may override material traits of its model's parts (`Placement.tailoring`, written as `leaves.red=120 leaves.pattern=moss`); unset traits follow `looks.json`. Each distinct (part, overrides) pair is a cut in `arena`'s one `wardrobe.Cuts` table, at a slot that holds while any object wears it. A cut draws from its own band after the part bands (stone carries it in vertex alpha), and its material is a column of the `materialData` texture after the parts'. A map can hold `wardrobe.max_cuts` distinct cuts; the editor refuses an edit past that.

## 4. Placement and jitter

Clicking places the object under the cursor, at the ground hit: the floor plane `y = floor_y` on flat ground, otherwise the terrain top the ray marches to (`editor.groundHit`). The placement ghost already carries the jitter that will be committed, so what you see is what lands. After each click the ghost re-rolls, ready for the next placement.

| Kind | Yaw | Lean | Scale | Seed |
| --- | --- | --- | --- | --- |
| tree | 0–360° | 0–4° | 0.78–1.28 | random |
| snag | 0–360° | 0–8° | 0.85–1.20 | random |
| grass | 0–360° | 0–12° | 0.80–1.25 | random |
| arch / pier / wall | 0–360° | 0–2° | 1 | random |
| brazier | 0–360° | 0–3° | 0.95–1.05 | random |
| gate | 0° | 0 | 1 | random |
| pib / slime / bloat / golem | 0–360° | 0 | 1 | — |
| bird | 0–360° | 0 | 1 | random |
| ramp / ladder | 0° | 0 | 1 | — |

- **Lean direction:** always 0–360°.
- **Color jitter:** every prop gets a small seeded hue and brightness shift. Today only bark, leaves, deadwood and blades have a Variation range. Stone and bowl get one too, set in the Look tab's Variation panel, and the object's `seed` picks its point in that range. Grass tint comes from the seed, not from position noise. Foes get no color jitter.
- **Bounds:** placement and drags clamp to the floor's edge. Shrinking the floor is refused if a placement origin or the hero start would be outside it.
- **Overlap:** placement is refused when an existing object's footprint already covers 90% or more of the new object's footprint. Footprints are the ground shapes collision uses: trunk circles, ruin and gate-pillar boxes, bowl circles and a foe circle of its tuning's `girth`, plus a small circle per tuft and per bird. Ramps and ladders are ground, so they have none. Canopies don't count, so grass under a tree is fine. While the ghost is refused it tints red and a click does nothing. A drag that ends refused snaps back to where it started. The 90% threshold lives in `jitter.zig`.
- **Braziers:** at most 8. Every floor pixel runs firelight and an occlusion march per brazier (`surface.frag`, `sightRange` and `shade`).
- **Caps:** every capped kind (braziers, gates, ruins, trees, foes, ramps, ladders, birds) is refused past its `arena.PlacementCap` limit, and foes also once their splits would overflow `game.foe_slots` (`jitter.full`). Each gate's pillars and lintel are list entries.
- **Origins of the ranges:** tree and snag scales match the old comptime ranges. The rest are starting values in one comptime table, `jitter.bounds`, to tune by eye; it is the source for the table above.
- **Foes:** they only get yaw, because scale and tilt would change gameplay.
- **Ruins:** lean is visual only. Collision uses the footprint at body height. Ruins have no scale; `w`, `d` and `top` size them, so stones stay one size across every ruin.
- **Trees:** lean rotates the growth about the base above walking height. `trunks.grow` already pins the basal flare up to `masonry.body_height`, so the trunk footprint, pursuit and sight stay exact.

## 5. Making edits feel instant

The rule: **a transform edit is a matrix, never a mesh.** Each object's geometry is built once in local space (base at the origin, identity transform) and cached by `(kind, seed, shape, recipe, style, fitting)`. Move, yaw, lean, scale and lift only change the matrix the object draws with, which costs nothing per frame.

The scene has two tiers.

- **Baked tier:** today's world-space batches (`grove.Mesh`: ruins, trees, grass). These are the play-quality, culled VBOs.
- **Live tier:** objects edited since the last bake. Each one draws from its cached local mesh with its own matrix, and its range in the baked batch is skipped. `Batch.draw` already walks per-item ranges, so skipping is a flag per `Item`. Grass moves from one `Item` per 4 m patch to one per tuft, so it skips the same way.

| Edit | Same frame | After 0.25 s with no further edit |
| --- | --- | --- |
| Move, yaw, lean, scale, lift | Matrix update on the live object | After the gesture ends, rebuild the grove batches on a worker, upload them on the main thread and refresh `sun_static` |
| Seed, ruin shape, kind | Build the new local mesh on the main thread and draw it | Same as above |
| Place | The ghost becomes a live object | Same as above |
| Delete | Skip its item range | Same as above |
| Undo / redo | Apply the record to the live tier | Same as above |

- **Shadows while dragging.** When a baked tree or ruin first moves, the renderer refreshes the static depth to remove its old shadow. The moving object then casts into the actor layer. Fixture moves, terrain changes and completed bakes also invalidate the static cache.
- Editor bakes refresh collision blocks, sight blockers and shader map data through `arena.loadEditor`. Starting play or F5 also builds the pursuit waypoint graph. The editor view does not draw vision fog.
- **Speed over quality while editing:** the retro post-filter stack is off in the editor viewport. P toggles a full-quality preview.
- **Measuring it:** a `--bench` scenario drags one tree and scrubs its yaw for 360 frames and prints the frame time. The target is under 8 ms a frame while dragging.

## 6. Selection and manipulation

- **Pick:** a ray against bounding spheres, checking every object. A map has a few thousand objects at most, so no spatial grid is needed.
- **Selection:**
    - Click to select, Shift+click to add or remove, and Esc to deselect.
    - With no kind armed, LMB-drag on empty floor draws a selection box. Shift+box adds to the selection.
- **Direct manipulation** (live, every frame):
    - LMB-drag the selection to move it on the floor.
    - Wheel: yaw. Shift+wheel: scale. Alt+wheel: lean. Ctrl+wheel: lean direction. Ctrl with Shift or Alt takes fine scale or lean steps.
    - With nothing grabbed, the wheel zooms the camera.
- **Property panel:**
    - Gauge sliders for yaw, lean, lean dir, scale, lift and seed. The seed slider has a "new seed" button.
    - Ruins drop scale and add w, d, top, missing and mirror.
    - With several objects selected, a slider shifts each object by the same delta.
    - Trees and snags list their generator rows under the gauges. A step gives every selected tree of the lead's model the lead's new choice in that row.
- **Undo:** each gesture becomes one entry. The pre-edit records are banked on mouse-down and the post-edit records are pushed on release.
- **Keys:**
    - Del: delete.
    - Ctrl+D: duplicate in place with fresh jitter.
    - R: re-roll the selection's jitter (yaw, lean, scale, seed) as one undo entry.
    - Ctrl+Z / Ctrl+Y: undo / redo.
    - Ctrl+S: save.
    - F5: playtest from the camera target, Esc to return.
- **Palette:** a list of kinds in a left sidebar, in the same style as the Model Editor's model list.
- **Hero start:** a marker you select and drag like any object; it writes the `start:` header.

## 7. Build order

Each phase ends with a test that checks a number, not a screenshot.

1. **The world as runtime data.**
    - Add `world.zig` (`Placement`, `World`, parse and write) and export the comptime layout to `worlds/test_fixture.world`.
    - Move every consumer in §1 from comptime to the loaded `World`:
        - `arena.blocks`, trees, spawns, waypoints and route table, `SightBlocks` (capped or dynamic bitset).
        - The foe array in `game.zig`.
        - `grove.Mesh` builders.
    - The surface shader's footprints, trunks and braziers move from GLSL constants to a float data texture.
    - Add `--map`.
    - The floor becomes the map's rectangle: the edge clamp, waypoint limit, ground slab and vision grid.
    - Test: the loaded world reproduces the old comptime blocks, spawns and waypoints exactly, and every tree's position, scale and seed. That test is written before the comptime code is deleted.
2. **Arbitrary orientation.**
    - `Site.turned` becomes yaw.
    - `Block` becomes an oriented box, through `clearWalk`, the waypoint corners, `sightCoverage`, `clearStrike` and the shader.
    - Tree lean is applied in `trunks.grow`, and trunk profiles follow it.
    - Tests: a wall at yaw 30° blocks a segment through its centre and admits one just past its rotated end. A tree at lean 4° keeps its trunk foot at `(x, z)`.
3. **Editor shell.**
    - A "Map Editor" entry on the title and pause menus.
    - Orbit camera, floor raycast, palette.
    - Place with jitter and a ghost; delete; save, open and new; per-record undo.
    - New asks for the floor's width and depth. Selecting Floor tile in the palette puts width and depth sliders on the Object tab.
    - Leaving the editor with unsaved map or look edits prompts Save, Discard or Cancel.
    - Open and New prompt before replacing a map with unsaved edits. Look edits carry over to the next map.
    - Files: `src/editor.zig` (state, input), `src/editor_panel.zig` (palette, gauges, prompts), `src/editor_ui.zig` (widgets), `src/jitter.zig`.
    - Test: placing in `test_place.world` writes, reloads and round-trips every field.
4. **Live tier.**
    - Local-space specimen cache, per-object matrix draw, dirty set.
    - Debounced bake on a worker thread, actor-layer shadows for live objects.
    - File: `src/editor_view.zig`.
    - Tests: the editor bench prints the drag frame time, and a baked object's vertices equal its live mesh under its matrix.
5. **Selection and manipulation.** Pick, drag, wheel modifiers, property panel, Shift+click and box multi-select, R re-roll.
6. **Playtest.** F5 rebuilds gameplay state and plays from the camera target. Esc restores the editor with selection and undo intact.
7. **Model Editor fold-in** (§8).
    - Move the model screen out of `menu.zig` into `src/editor_look.zig`. Add the Look tab, isolate view, shared undo and dual save.
    - Replace the menus' "Map Editor" and "Model Editor" entries with one "Editor" entry, and remove `menu.Screen.model`.
    - Tests: undoing a Color slider gesture restores `Looks` exactly, and a generator rule change marks only that model's specimens dirty.

## 8. Folding in the Model Editor

Before phase 7 the Model Editor was a separate screen, `menu.Screen.model`, with its state, input and panels in `menu.zig`; `hero_view.Viewer` drew one model alone on a flat backdrop. Save wrote `looks.json`, and Back threw away everything since the last save. In the merged editor, models and props are styled inside the map editor.

- **One sidebar.** The palette lists the `wardrobe.Model`s with their placeable kinds under them: Ruins holds arch, pier, wall and gate. Units, Props and Ground tabs (`Model.Group`) each show one group's entries, following the Look tab's model. Picking a placeable entry arms placement and also points the Look tab at that model. Hero start selects the start marker. Floor tile opens its look and the floor width and depth sliders; Ground, Water, the five covers, Ramp and Ladder sit under it.
- **Two tabs on the right:**
    - **Object** holds the selected placement's sliders from §6.
    - **Look** edits the own look of the selected objects of the lead's model: the Color, Texture and Variation panels over the model's defaults, with a bar beside each trait they own. Use the default <part> clears a part's overrides. The hero and the ground have no own looks. Edit <Model> defaults, at the foot of the tab, isolates the model.
- **Isolate (I):** swaps the map view for today's `Viewer`, showing the model alone with orbit and the hero's pose cycling. This is where the model's defaults (`looks.json`) are edited, Generator included; every object without its own look follows them. The hero's animations and the generator close-up (`shoot_detail`) are only shown here. I or Esc returns to the map, and the camera does not move.
- **Cost of a Look edit in the map view:**
    - Color, Texture and Variation edits change only the `materialData` texture. Each shader uploads it when its applied looks or cuts change (`wardrobe.Finishes.apply`).
    - In play, `Renderer.draw` calls `grove.Mesh.apply` to rebuild the geometry affected by generator changes and invalidates cached shadows after a rebuild. In the editor the old meshes keep drawing, local specimens use the new recipe on their next draw, and the bake follows 0.25 s after the last edit. Both F5 and leaving the editor apply the current trunk recipes to gameplay collision (`arena.applyTrunks`).
- **Undo:** Look edits go on the same stack as map edits, one entry per gesture, holding the before and after `Material` or recipe. Undo replaces Back's discard-since-save.
- **Save:** Ctrl+S writes whatever is dirty: the map, `looks.json` or both. Each file keeps its own save-location rules (§3, and "Save location" in AGENTS.md).
- **Shots:** `captureEditors` and `captureGenerators` in `main.zig` drive the isolate view instead of building `menu.State{ .screen = .model }`.

## 9. Open questions

1. How does the player get from one map to the next: a fixed sequence, a map picker, or exits placed in the map? (TBD)
