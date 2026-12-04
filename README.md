# Wanderer

A silent, top-down 3D action RPG in Zig 0.14.1 and raylib. Explore moss-covered ruins with a sword, buckler and lantern, or build a world in the map editor.

## Play

Open `zig-out/bin/wanderer.exe`, or run `.\run.cmd` to build and play. The executable embeds its fonts and shaders. The build wrapper finds Zig in the sibling `.zigtoolchain` directory or on PATH.

Choose **Play** on the title screen. Press **Esc** or the controller's **Menu** button during play to pause. Use left or right on the filter row to preview a preset, or open it to adjust individual effects. Drag a slider with the mouse or select it and press left or right on the keyboard or D-pad. A tap adjusts an effect by 1%. Shift or LB changes the step to 10%. Holding a direction glides after a short delay. Presets, **Reset to Default**, and **All Off** apply immediately. Depth Blur keeps the hero in focus, Bloom adds halos, and Vignette darkens the corners. The HUD and menus stay sharp. The game keeps your settings for the session.

| Action | Keyboard and mouse | Controller |
| --- | --- | --- |
| Move | WASD or arrow keys | Left stick |
| Aim independently | Point at the ground when using a mouse attack or guard | Right stick |
| Light strike | J or left click | RB |
| Heavy strike | K or Shift + left click | RT |
| Toggle lock-on | Tab or middle click | Click right stick |
| Switch locked target | Z / C or mouse wheel | Flick right stick or use D-pad left / right |
| Guard | Hold L or right mouse | Hold LB / L1 |
| Parry | Tap U | Tap LT / L2 |
| Run | Hold Shift while moving | Hold B while moving |
| Dodge | Space | Press B |
| Drink a flask | Q | X |
| Interact: open a chest, pick up | Y | Y |
| Pause menu | Esc | Menu |
| View controls | F1 | Menu, then Controls |
| Toggle fullscreen | Alt + Enter | — |
| Advance time by six hours | T | D-pad up |
| Rise again after death | R | A |

The hero’s sight reaches 5.5 meters by lantern at night and widens with the sun to 13 meters at noon. Unexplored ground fades to black beyond the light. Previously seen terrain stays dim blue until you rise again. Gateposts, standing masonry, trunks, and snags cast fog that softens with distance behind them. Open doorways admit sight for the hero and enemies. Nearby braziers extend visibility where the hero has a clear view. Enemies and their cast shadows fade together at the edge of sight. Stone, trunks, and foliage in front of the hero darken over the hidden hero, or lighten where the cover is already dark. Doorways also admit movement beneath their arches, and blades meet individual stones at the height of the swing. Lock-on selects the nearest visible living enemy in range. Flick the right stick toward another visible enemy to switch. The camera stays centered on the hero, including during lock-on. The hero starts with 125 stamina, walks at 3.6 m/s, and runs at 6 m/s. Running at full speed spends 14 stamina per second. After the recovery delay, stamina returns at 36 per second, or 10 while guarding. An unaffordable action flashes the stamina bar amber and gives a short controller rumble. Movement strafes while attacks and guard face the selected foe. A moving dodge follows your movement direction.

Movement sets your facing when you have no independent aim. Watch a Pib's blade or a slime's swell. A raised sword or a glowing eye signals a committed attack. Tap parry just before impact, then land a heavy strike during the stagger to riposte. Holding guard spends stamina to block frontal hits. An empty guard breaks. Light and heavy attacks step forward 0.29 and 0.74 meters respectively. A short swoosh follows the sword tip during the cut. Pressing B launches a dodge immediately. Keep B held to run out of the landing. The dodge carries for roughly 3.3 meters on a released stick, and blends into the direction held on landing. Its opening grants invulnerability, and its recovery leaves you exposed. Two flasks each restore up to 55 HP.

Windows XInput controllers support dual-motor rumble. Other mapped controllers use raylib for input.

## World and encounters

Play opens the first shipping map by name, or an empty floor if there are none. Use `--map <path>` to open a specific map. Terrain rises in 2.4 m steps. Walk off a ledge to drop, take a ramp, or walk into a ladder to climb. Climbing lowers your guard. Water blocks movement. All ground foes take ramps and drops, and Pibs also climb ladders. A full step separates combatants from each other's blows.

| Encounter | What to watch for | Souls |
| --- | --- | --- |
| Pib | Its sword slam deals 14 damage after a half-second wind-up. From 2.4–5.5 m it can charge for 18 damage along a fixed heading. A missed charge has a 45% chance to leave it prone for 1.8 seconds. | 15 |
| Mold slime | It swells before lunging and can poison on contact. A surviving slime below half health splits in two, dividing its remaining health. Quarter slimes stay whole. | 10 / 6 / 4 by size |
| Caustic Bloat | It flies over cliffs and can rise beyond sword reach. A hit or its own close-range burst releases a poison cloud with a 3.75 m radius for eight seconds. Other foes caught inside take damage too. | 15 |
| Mud Golem | Its whack deals 16 damage and its sweep deals 24 out to 4 m. At 3.1–5.5 m it can start a leaping slam that deals 34 damage. Step aside or dodge the slam. It breaks through guard and parry, and its wind-up resists stagger. It has 40 HP and takes one eighth of its health from a riposte. | 60 |

Pibs have a 25% chance to drop a Cracked Soul in addition to their 15 souls. Look for a white light with rising trails and press Y nearby to gain 20 souls. The editor lists Cracked Soul under **Interactables**.

Chests block movement and blades but not sight. Stand at a chest's front and press Y: the lid swings open and a banner shows what was inside. A Cracked Soul gives 20 souls and a Flask adds one flask. Each chest opens once per life and closes again when you rise.

Place a **Bush** beneath **Tree** in the Props palette for a low, spreading canopy. Both use the tree generator. **Trunk height** changes stem length, and **Bough height** moves the branch attachments up or down the stem. Set shared defaults in Look or override a selected plant in Object.

Placed birds peck until you come within 3.2 m, then fly away. The starter map enables passing showers with `climate: showers`. Rain darkens the ground and ripples the water. Clearing skies bring daytime sunbeams and a passing flock.

## Editor

Open **Editor** from the title or pause menu. It edits a map and the models on it. The left sidebar's **Units**, **Props**, **Ground** and **Interactables** tabs list the models with their placeable kinds under them (Ruins holds Arch, Pier, Wall and Gate). A selected chest's **Item** row on the Object tab picks what it holds. Pick an entry and click the floor to place one. Every new object gets random yaw, lean and scale within its kind's bounds, and the ghost under the cursor already shows the roll that will land. A ghost turns red where an object's footprint would sit inside another's, and braziers and torches share eight fire slots. Under **Props**, **Standing torch** plants a wooden stake. Aim **Wall torch** near a wall or pier to snap its bracket to the face, then adjust its lift on the Object tab. **Hero start** moves the start marker; **Floor dimensions** puts floor width and depth sliders on the Object tab.

**Ground → Sculpt height** paints height levels on a half-meter grid. The Object tab sets the level (-4 to 4) and the brush radius. Shift paints back to level 0, and each stroke is one undo. **Water** fills the basin you click to the highest level its rim holds, or refuses where no rim holds; Shift+click drains the pond. Water stands only where ground holds it on every side, so a change that breaks a rim drains that pond in the same undo step. **Ramp** turns its run across the step nearest the cursor and climbs from the ground past one end to the ground past the other; its sliders are half run and half width. **Ladder** faces the wall beside it. Every object stands on the ground under it. **Ground → Paint terrain** opens the material swatches. Pick a material, choose Round, Square or Diamond, then click or drag the radius slider. The outline previews the brush on the map. Drag to paint and Shift+drag to restore moss. Each stroke is one undo. Pick a **Stroke border** to blend, fray, scallop or break up the edge where two materials meet. Repaint an existing material to change just its border. Borders save with the map and undo with the stroke. Picking a cover selects its brush and material. To edit that material, open the Look tab and choose **Edit Ground defaults**.

Click an object to select it, Shift+click to add or remove it, or drag a box over empty floor. Shift+drag adds the box to the selection. Esc clears the selection. Drag the selection to move it. Over a selected object the wheel turns it; Shift+wheel scales, Alt+wheel leans, Ctrl+wheel turns the lean direction, and Ctrl with Shift or Alt takes fine steps. Elsewhere the wheel zooms. Hold the right mouse button to look around, pan with WASD or the arrow keys, and press F to focus the selection. Ctrl+C copies the selected props. Point at the destination on the floor and press Ctrl+V to paste their center there, preserving spacing, orientation, seeds and appearance. With two or more objects selected, the **Group transform** panel moves them in half-meter steps, rotates them 15 degrees about their center, or scales their spacing and resizable geometry together. Each paste or group adjustment takes one undo step. A right-click without dragging opens a menu for what lies under the cursor: an object gets Delete, Duplicate, Re-roll, its New seed or Mirror, and Focus; the hero start gets Focus; the ground gets Fill basin or Drain pond, Paint ground and Flatten ground with the Ground brush, and Hero start here. **Del** deletes, **Ctrl+D** duplicates in place with fresh jitter, **R** re-rolls the selection's jitter, **Ctrl+Z / Ctrl+Y** undo and redo one gesture at a time, and **Ctrl+S** saves. **F5** playtests from the camera target; Esc returns to the editor with its selection and undo intact. **P** toggles the retro filters in the editor view.

The **Object** tab holds the selection's sliders: yaw, lean, lean direction, scale, lift and seed, with a **New seed** button. Ruins drop scale and add half length, half thickness, height and **Mirror**; arches also take missing stones. With several objects selected, a slider shifts each one by the same amount. **New**, **Open** and **Save** sit at the bottom of the sidebar. Maps save to `worlds/<name>.world` in a checkout, or to the Wanderer app-data folder in a standalone copy. Shrinking the floor requires every placement and the hero start to fit. Open and New ask whether to save pending map edits. Leaving with unsaved map or model edits asks to Save, Discard or Cancel.

The **Look** tab edits materials: on the map the selected objects' own look, and in isolation the defaults every object of a model wears. Pick a part from the strip at the top. **Color** has hue shift, saturation, contrast, brightness, and RGB dye sliders. The gradient on each adjustment shows how it affects the current dye. **Reset adjustments** restores neutral color grading for that part and keeps its base dye. **Texture** offers eight patterns for every editable material, including Rough grass, Wood grain, Pebbles, and Twill. Shade variance controls how strongly the pattern shows, and smoothness and pixel size control its edges and scale. For bark, leaves, deadwood, grass blades, stone and brazier bowls, **Variation** sets the minimum and maximum hue shift and brightness; each object's seed picks its point in that range. The color grid shows the combinations. Set both ends of each range to zero for a uniform dye. **Cliff** adds a **Strata** panel for its soil bands: band spacing, contrast and waviness, and grit.

In the Look tab, **C** switches material panels, **G** toggles arrow-key slider editing, and **E** cycles patterns. On the map, **Tab** cycles the selected model's parts. In isolation, **M** cycles models and **Tab** also visits the generator when the model has one. Look edits share the undo stack with map edits. **Ctrl+S** writes whatever is dirty: the map, [src/assets/looks.json](src/assets/looks.json) in a checkout, or both. Builds embed the saved models as their defaults. A standalone copy keeps personal edits in the Wanderer app-data folder and can read older `hero.json` outfits.

On the map, the Look tab colors the selected objects alone: a slider sets that trait for every selected object of the same model, a bar marks the traits they own, and **Use the default** clears a part. The map saves these on each object's `at:` record (`leaves.red=120`). Press **Edit <Model> defaults** or **I** to isolate the model on a plain backdrop and edit the look every other object of it wears. Drag or use the arrows to orbit. On the hero, click the animation name or press **Enter** to cycle through twelve gameplay poses and actions. I or Esc returns to the map without moving the camera.

**Reset to Game View**, at the top of the editor sidebar, restores the gameplay camera angle and zoom at the spot you’re editing. If you’ve panned off the map, it returns to the hero start.

### Procedural models

Select **Tree**, **Snag**, or **Grass**, then choose **Generator** in the Look tab's part strip. Each row shows the active rule. Click the left or right half of a row to change it, or use up/down to select a rule and left/right to change its value.

| Model | Editable generation rules |
| --- | --- |
| Tree | Trunk bend, spiral/paired/whorled branching, crown silhouette, leaf shape, arrangement along the shoot, fullness, leaf size, and seed variation |
| Snag | Trunk shape, limb direction, split crown or spikes, root shape, and seed variation |
| Grass | Sprig or clump, blade arrangement, blade width, bend, and seed variation |

On a tree, isolate it and choose **Inspect leaf spray** (Enter) to see one branch alone. Try lobed leaves in opposite pairs, lance-shaped leaves on alternating nodes, or fan leaves in whorls. A recipe change rebakes that model across the map in the background while the old meshes keep drawing. Seed variation changes the specimens within a recipe.

A selected tree or snag also lists its generator rows on the Object tab. Stepping a row there sets it for that tree alone, and for every selected tree of the same model; stepping past the last option returns the row to the Look tab's recipe. Highlighted rows are the tree's own, and the map saves them on its `at:` record (`crown=weeping leafShape=lance`).

## Foundation

The LTTP sibling supplied the Zig/raylib build, fixed-step approach, camera orientation, and native XInput loader. The hero adapts the Soulslike sibling's directional gait, sword strokes, dodge and reactions to the paper model. The game and the editor's Look tab use the same rig. The HUD uses Balthazar from Soulslike for labels and Source Sans 3 for readouts. Both font licenses are in `src/assets/`. The raylib audio module is disabled at build time.

| File | Responsibility |
| --- | --- |
| `src/main.zig` | Arguments and the game loop |
| `src/driver.zig` | Fixed-step input buffering and the ten-minute day/night clock |
| `src/play_view.zig` | Play camera, scene and menu drawing, and frozen menu frames |
| `src/editor_session.zig` | The editor session: save, discard, leave and the F5 playtest |
| `src/shot.zig`, `src/bench.zig` | The hidden `--shot`, `--ground-examples` and `--bench` modes |
| `src/controls.zig`, `src/xinput.zig` | Keyboard, mouse, analog input, controller discovery, and dual-motor rumble |
| `src/game.zig` | 120 Hz combat, attack timing, stagger, stamina, enemy behavior, impulses, and contact resolution |
| `src/world.zig`, `src/map_files.zig` | The `.world` map format, shipping and test maps, and map saves |
| `src/arena.zig` | Arena ownership, staged map loads, collision, floor bounds and strike obstruction |
| `src/calc.zig` | Easing ramps, unit-to-byte and random-range helpers, and ground-plane (XZ) distances and angles |
| `src/arena_navigation.zig` | Waypoints, pursuit routes and terrain path caches |
| `src/arena_sight.zig`, `src/arena_bits.zig` | Sight blocker selection and transmission over loaded geometry, and the word bitsets they share with navigation |
| `src/terrain.zig` | Ground levels, water, ramps and ladders, the stride and drop rules, and the route field across levels |
| `src/grove.zig`, `src/wardrobe.zig` | Seeded vegetation meshes, editable model parts, and materials |
| `src/looks_store.zig` | Finding the checkout, and loading and saving `looks.json` over the bundled defaults |
| `src/melee.zig` | Shared sword pose and heavy-strike contact geometry |
| `src/fx.zig` | Bounded particle and decal pools, ballistic blood, and bouncing sparks |
| `src/hero.zig`, `src/hero_motion.zig`, `src/hero_view.zig` | Paper hero geometry with its shield and belt lantern, posed joints, cape springs, and 3D model viewer |
| `src/pib.zig` | Paper Pib geometry, waddle, overhead chop, lunge, and trip |
| `src/slime.zig` | Mold slime gel shell, veins and eye, hop, swell, and splat |
| `src/art.zig` | Procedural gates, ruins, braziers and figures, hero poses, smoke, and sword trails |
| `src/ground_art.zig` | The baked ground mesh: tops, cliff walls, ponds and ladders, and the surface shader's land tags |
| `src/canvas.zig` | The pen that draws triangles immediately or bakes them into a vertex list |
| `src/lighting.zig`, `src/surface.vert`, `src/surface.frag` | Sun and moon shadows, point-light attenuation, shadowed lantern, braziers, and depth fog |
| `src/hud.zig` | Health, stamina, healing flasks, souls, controls, and the death screen |
| `src/hud_art.zig` | HUD frame textures, pixel icons, engraved text, and the shared font loader |
| `src/menu.zig`, `src/retro.zig`, `src/retro.frag` | Title and pause menus, filter selection, and scene post-processing |
| `src/editor.zig` | Editor state, per-gesture undo, selection and placement |
| `src/editor_tool.zig` | The editor's mouse tool: picking, ground hits, drags, box selection, brush strokes and wheel edits |
| `src/editor_input.zig` | The editor's per-frame mouse and keyboard sample and its key chords |
| `src/editor_ui.zig` | Shared editor colors, panel layout and widgets |
| `src/editor_view.zig` | The editor's live tier: per-object local meshes, the background bake, overlays |
| `src/editor_panel.zig`, `src/editor_look.zig` | Palette, Object tab gauges, prompts, and the Look tab's material and generator panels |
| `src/jitter.zig` | Per-kind jitter ranges, footprints and the 90% overlap refusal |
| `src/masonry.zig` | Ruin sites, stone profiles for arches, piers and walls, and their footprints at body height |
| `src/trunks.zig` | Tree records, trunk growth, and the octagonal trunk foot |
| `src/generation.zig` | Tree, snag and grass recipes edited in the editor's Generator panel |
| `src/vision.zig` | Fog-of-war grid, sight from the hero and braziers, and day/night reach |
| `src/bloat.zig` | Caustic Bloat geometry and motion |
| `src/golem.zig` | Mud Golem geometry, hobbling gait, and its whack, sweep and slam |
| `src/chest.zig` | Chest size, lid timing and its plank-and-trim model |
| `src/bird.zig` | Placed birds that peck and take flight, and the flyover flock's pose |
| `src/weather.zig` | The showers cycle: rain, ripples, sunbeams and passing flocks |
| `src/paper.zig` | Paper-figure primitives and the uploadable figure mesh |
| `src/foe_layer.*`, `src/hero.*`, `src/hero_material.glsl`, `src/shadow.frag` | Foe layering, the material library shared by the hero and surface shaders, and shadow shaders |
| `src/capture.zig`, `src/render_target.zig` | Screen and sheet capture for `--shot`, and depth render targets |

Contributor notes are in [AGENTS.md](AGENTS.md). The editor design is in [MAP_EDITOR.md](MAP_EDITOR.md), and the water rules in [WATER.md](WATER.md).

## Verify

Run `.\check.cmd` to type-check without code generation, `.\test.cmd` to execute the tests, and `.\build.cmd -Doptimize=ReleaseFast` to install the executable. Run `.\shot.cmd` to write the `--shot` captures (menus and presets, combat, night and fog, terrain, the Caustic Bloat, the editor's tabs, the model Look sheet, generator close-ups and the hero's turnaround and animation frames) to `shots/` from a hidden window.
