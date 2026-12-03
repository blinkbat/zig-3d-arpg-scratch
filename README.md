# Wanderer

A silent, top-down, open-world 3D action RPG in Zig 0.14.1 and raylib. The world is dark olive moss dotted with weathered stone arches, fractured piers, crumbling walls, trees, snags and grass. Pibs, stout pink pig folk in grey trousers, carry two-handed swords. A Pib heaves its blade overhead and slams it down after a 0.5-second wind-up: 1.45 meters of reach and 14 damage. From 2.4 to 5.5 meters away it can crouch, then charge along the heading it locked in, for 18 damage on contact. The charge recharges over 5 seconds. A charge that misses trips the Pib 45% of the time, leaving it face down for 1.8 seconds. Translucent mold slimes hop about. A slime swells, then throws its mass forward, and each hit has a chance to poison you for a few seconds of damage over time. A blow that leaves a slime under half its health without killing it splits it into two smaller slimes, each with half the remaining health. Half slimes split into quarters, and quarters do not split. A Pib is worth 15 souls, and a slime 10, 6, or 4 by size. The hero wears a lavender wraparound overshirt over a brown undershirt and carries a wooden buckler. A brass-trimmed lantern hangs from the sword-side hip, swings with the stride, and lights the ground from inside its amber panes. Chunky, worn pixel patterns cover the hero's hat, coat, and cape. A polished steel blade catches the light as it turns. The green cape is pinned at the shoulders and responds to movement, turns, and rolls.

Maps are hand-placed in the map editor and saved as `worlds/*.world` (see [MAP_EDITOR.md](MAP_EDITOR.md)). Play boots the first shipping map by name (`worlds/start.world`), or an empty floor when there is none; `--map <path>` boots a given map. Foliage starts green, with small seeded variations inside the ranges set in the editor. Living trunks and snags block movement, pursuit, and enemy sight at their basal flare. Sword strikes follow the taper and lean of each trunk. Canopies cast shadows.

The ground rises and falls in steps of 2.4 m. A step is a wall going up, but you can walk off one and drop. Take a ramp, or walk into a ladder to climb it. Climbing lowers your guard. Water blocks. Every foe takes ramps and drops, and Pibs also climb ladders. Bodies a step apart can't trade blows. Ground more than a stride above you hides itself and whatever lies past it, from you and from foes alike.

Place a **Bird** from the editor's Units palette. Birds peck and shift their feet until the player comes within 3.2 meters, then flap up and fly away. The Look tab controls their plumage.

A Caustic Bloat cruises over gaps and flies up cliffs. As it closes in, it can climb out of sword reach before descending to attack. Its glossy, translucent purple sac hangs over a pale green glowing eye, and it drips a little as it moves. A sword hit pops the sac. If it gets close enough, the sac swells for a moment and bursts on its own. The cloud spreads to just over two meters and lingers for four seconds. Step clear to escape the poison, or lure another foe into it. A Bloat is worth 15 souls. The editor lists the creature as **Caustic Bloat**, with separate dyes for its sac, tendrils, and eye.

A Mud Golem is a hulking, hobbling heap of mud with 90 HP, worth 60 souls. It picks its blow by range: a whack up close for 16 damage, a wide sweep out to 4 meters for 24, and from up to 5.5 meters a leaping overhead slam down a lane for 34. A guard can't stop the slam and a parry can't turn it, but a step aside or a timed dodge escapes it, and it recharges for 5 seconds once it lands. The slam shakes the ground, fading with distance. Blows barely shove a Golem, never stagger it during the slam's wind-up, and a riposte takes an eighth of its health. The editor lists it as **Mud Golem**, with dyes for its mud and drips.

Wanderer's low-poly shapes use broad planes and visibly faceted curves. Shorelines and headlands follow the painted terrain with varied bends, and exposed cliffs show layers of brown earth. Shapes, proportions and texture sizes vary across the landscape.

The starter map has passing showers. Light rain sometimes builds into moderate rain, leaving small dark spots on land and ripples on water. When the sky clears, sunlight breaks through during the day, and a few birds cross high overhead before a quiet spell. Maps opt into this cycle with `climate: showers`.

## Play

Open `zig-out/bin/wanderer.exe`, or run `.\run.cmd` to build and play. The executable embeds its font and shaders. The build wrapper finds Zig in the sibling `.zigtoolchain` directory or on PATH.

Choose **Play** on the title screen. Press **Esc** or the controller's **Menu** button during play to pause. Use left or right on the filter row to preview a preset, or open it to adjust individual effects. Drag a slider with the mouse or select it and press left or right on the keyboard or D-pad. A tap adjusts an effect by 1%. Shift or LB changes the step to 10%. Holding a direction glides after a short delay. The five preset rows, **Reset to Default**, and **All Off** apply immediately. The game keeps your settings for the session.

Open **Editor** from the title or pause menu. It edits a map and the models on it. The left sidebar's **Units**, **Props** and **Ground** tabs list the models with their placeable kinds under them (Ruins holds Arch, Pier, Wall and Gate). Pick an entry and click the floor to place one. Every new object gets random yaw, lean and scale within its kind's bounds, and the ghost under the cursor already shows the roll that will land. A ghost turns red where an object's footprint would sit inside another's, and a ninth brazier is refused. **Hero start** moves the start marker; **Floor tile** puts floor width and depth sliders on the Object tab.

Under **Floor tile**, **Ground** paints height levels on a half-meter grid. The Object tab sets the level (-4 to 4) and the brush radius. Shift paints back to level 0, and each stroke is one undo. **Water** fills the basin you click to the highest level its rim holds, or refuses where no rim holds; Shift+click drains the pond. Water stands only where ground holds it on every side, so a change that breaks a rim drains that pond in the same undo step. **Ramp** turns its run across the step nearest the cursor and climbs from the ground past one end to the ground past the other; its sliders are half run and half width. **Ladder** faces the wall beside it. Every object stands on the ground under it. **Moss**, **Loamy tufts**, **Dirt**, **Dark dirt** and **Light grass** paint what covers the ground, with the brush radius on the Object tab; Shift paints moss back, and each stroke is one undo. Neighbouring covers meet in ragged pixel edges, cells of one cover join without seams, and a cover never spills over a step. Picking a cover also opens its material on the Look tab.

Click an object to select it, Shift+click to add or remove, or drag a box over empty floor. Drag the selection to move it. Over a selected object the wheel turns it; Shift+wheel scales, Alt+wheel leans, Ctrl+wheel turns the lean direction, and Ctrl with Shift or Alt takes fine steps. Elsewhere the wheel zooms. Hold the right mouse button to look around, pan with WASD or the arrow keys, and press F to focus the selection. A right-click without dragging opens a menu for what lies under the cursor: an object gets Delete, Duplicate, Re-roll, its New seed or Mirror, and Focus; the hero start gets Focus; the ground gets Fill basin or Drain pond, Paint ground and Flatten ground with the Ground brush, and Hero start here. **Del** deletes, **Ctrl+D** duplicates in place with fresh jitter, **R** re-rolls the selection's jitter, **Ctrl+Z / Ctrl+Y** undo and redo one gesture at a time, and **Ctrl+S** saves. **F5** playtests from the camera target; Esc returns to the editor with its selection and undo intact. **P** toggles the retro filters in the editor view.

The **Object** tab holds the selection's sliders: yaw, lean, lean direction, scale, lift and seed, with a **New seed** button. Ruins drop scale and add half length, half thickness, height, missing stones and **Mirror**. With several objects selected, a slider shifts each one by the same amount. **New**, **Open** and **Save** sit at the bottom of the sidebar. Maps save to `worlds/<name>.world` in a checkout, or to the Wanderer app-data folder in a standalone copy. Shrinking the floor requires every placement and the hero start to fit. Open and New ask whether to save pending map edits. Leaving with unsaved map or model edits asks to Save, Discard or Cancel.

The **Look** tab edits the selected object's model, or the sidebar's model when nothing is selected, and the edit applies to every object of that model. Pick a part from the strip at the top. **Color** has hue shift, saturation, contrast, brightness, and RGB dye sliders. The gradient on each adjustment shows how it affects the current dye. **Reset adjustments** restores neutral color grading for that part and keeps its base dye. **Texture** offers eight patterns for every editable material, including Rough grass, Wood grain, Pebbles, and Twill. Shade variance controls how strongly the pattern shows, and smoothness and pixel size control its edges and scale. For bark, leaves, deadwood, grass blades, stone and brazier bowls, **Variation** sets the minimum and maximum hue shift and brightness; each object's seed picks its point in that range. The color grid shows the combinations. Set both ends of each range to zero for a uniform dye. **Cliff** adds a **Strata** panel for its soil bands: band spacing, contrast and waviness, and grit.

In the Look tab, **C** switches panel, **G** toggles arrow-key slider editing, **M** cycles models, **Tab** cycles parts and the generator, and **E** cycles patterns. Look edits share the undo stack with map edits. **Ctrl+S** writes whatever is dirty: the map, [src/assets/looks.json](src/assets/looks.json) in a checkout, or both. Builds embed the saved models as their defaults. A standalone copy keeps personal edits in the Wanderer app-data folder and can read older `hero.json` outfits.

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

**Default** is the startup preset. It uses 50% bloom, 30% each of scanlines, vignette and Bright Highlights, 25% Deep Shadows, 20% each of depth blur, pixelation and chroma fringe, 15% dither, 10% ink edges, 5% each of CGA, Palette 16, CRT curve and Amber CRT, 3% sepia, and 2% Game Boy. The other effects start off. **Original** turns all effects off, **Pixel** reduces scene resolution, and **CRT** adds scanlines. The LTTP and Soulslike siblings supplied the recipes for PS1 dithering, VHS color bleed and tape noise, and the four green Game Boy shades. The menus and HUD stay sharp across all presets.

Three optional sliders change the scene lighting and focus. **Depth Blur** keeps the hero's depth in focus and softens objects farther in front or behind. The blur eases off toward the center of the screen. **Bloom** adds a halo around bright surfaces and flames. **Vignette** darkens the corners.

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
| Pause menu | Esc | Menu |
| View controls | F1 | Menu, then Controls |
| Advance time by six hours | T | D-pad up |
| Rise again after death | R | A |

The hero’s sight reaches 5.5 meters by lantern at night and widens with the sun to 13 meters at noon. Unexplored ground fades to black beyond the light. Previously seen terrain stays dim blue until you rise again. Gateposts, standing masonry, trunks, and snags cast fog that softens with distance behind them. Open doorways admit sight for the hero and enemies. Nearby braziers extend visibility where the hero has a clear view. Enemies and their cast shadows fade together at the edge of sight. Stone, trunks, and foliage in front of the hero darken over the hidden hero, or lighten where the cover is already dark. Doorways also admit movement beneath their arches, and blades meet individual stones at the height of the swing. Lock-on selects the nearest visible living enemy in range. Flick the right stick toward another visible enemy to switch. The camera stays centered on the hero, including during lock-on. The hero starts with 125 stamina, walks at 3.6 m/s, and runs at 6 m/s. Running at full speed spends 14 stamina per second. After the recovery delay, stamina returns at 36 per second, or 10 while guarding. An unaffordable action flashes the stamina bar amber and gives a short controller rumble. Movement strafes while attacks and guard face the selected foe. A moving dodge follows your movement direction.

Movement sets your facing when you have no independent aim. Watch a Pib's blade or a slime's swell. A raised sword or a glowing eye signals a committed attack. Tap parry just before impact, then land a heavy strike during the stagger to riposte. Holding guard spends stamina to block frontal hits. An empty guard breaks. Light and heavy attacks step forward 0.29 and 0.74 meters respectively. A short swoosh follows the sword tip during the cut. Pressing B launches a dodge immediately. Keep B held to run out of the landing. The dodge carries for roughly 3.3 meters on a released stick, and blends into the direction held on landing. Its opening grants invulnerability, and its recovery leaves you exposed. Two flasks each restore up to 55 HP.

Windows XInput controllers support dual-motor rumble. Other mapped controllers use raylib for input.

## Foundation

The LTTP sibling supplied the Zig/raylib build, fixed-step approach, camera orientation, and native XInput loader. The hero adapts the Soulslike sibling's directional gait, sword strokes, dodge and reactions to the paper model. The game and the editor's Look tab use the same rig. The HUD typeface, Balthazar, also comes from Soulslike and includes its license in `src/assets/`. The raylib audio module is disabled at build time.

| File | Responsibility |
| --- | --- |
| `src/main.zig` | Game loop, camera, ten-minute day/night clock, the editor screen and its F5 playtest, and the hidden `--shot` and `--bench` modes |
| `src/controls.zig`, `src/xinput.zig` | Keyboard, mouse, analog input, controller discovery, and dual-motor rumble |
| `src/game.zig` | 120 Hz combat, attack timing, stagger, stamina, enemy behavior, impulses, and contact resolution |
| `src/world.zig`, `src/map_files.zig` | The `.world` map format, shipping and test maps, and map saves |
| `src/arena.zig` | Arena ownership, staged map loads, collision, floor bounds and strike obstruction |
| `src/arena_navigation.zig` | Waypoints, pursuit routes and terrain path caches |
| `src/arena_sight.zig` | Sight blocker selection and transmission over loaded geometry |
| `src/terrain.zig` | Ground levels, water, ramps and ladders, the stride and drop rules, and the route field across levels |
| `src/grove.zig`, `src/wardrobe.zig` | Seeded vegetation meshes, editable model parts, and saved materials |
| `src/melee.zig` | Shared sword pose and heavy-strike contact geometry |
| `src/fx.zig` | Bounded particle and decal pools, ballistic blood, and bouncing sparks |
| `src/hero.zig`, `src/hero_motion.zig`, `src/hero_view.zig` | Paper hero geometry with its shield and belt lantern, posed joints, cape springs, and 3D model viewer |
| `src/pib.zig` | Paper Pib geometry, waddle, overhead chop, lunge, and trip |
| `src/slime.zig` | Mold slime gel shell, veins and eye, hop, swell, and splat |
| `src/art.zig` | Procedural ground, gates, braziers and figures, hero poses, smoke, and sword trails |
| `src/lighting.zig`, `src/surface.vert`, `src/surface.frag` | Sun and moon shadows, point-light attenuation, shadowed lantern, braziers, and depth fog |
| `src/hud.zig` | Health, stamina, healing flasks, souls, controls, and the death screen |
| `src/menu.zig`, `src/retro.zig`, `src/retro.frag` | Title and pause menus, filter selection, and scene post-processing |
| `src/editor.zig` | Editor state, per-gesture undo, selection, placement, drags and wheel edits |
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
| `src/bird.zig` | Placed birds that peck and take flight, and the flyover flock's pose |
| `src/weather.zig` | The showers cycle: rain, ripples, sunbeams and passing flocks |
| `src/paper.zig` | Paper-figure primitives and the uploadable figure mesh |
| `src/foe_layer.*`, `src/hero.*`, `src/hero_material.glsl`, `src/shadow.frag` | Foe layering, the material library shared by the hero and surface shaders, and shadow shaders |
| `src/capture.zig`, `src/render_target.zig` | Screen and sheet capture for `--shot`, and depth render targets |

Contributor notes are in [AGENTS.md](AGENTS.md). The design the map editor was built from is in [MAP_EDITOR.md](MAP_EDITOR.md), and the water rules in [WATER.md](WATER.md).

## Verify

Run `.\check.cmd` to type-check without code generation, `.\test.cmd` to execute the tests, and `.\build.cmd -Doptimize=ReleaseFast` to install the executable. Run `.\shot.cmd` to write the `--shot` captures (menus and presets, combat, night and fog, terrain, the Caustic Bloat, the editor's tabs, the model Look sheet, generator close-ups and the hero's turnaround and animation frames) to `shots/` from a hidden window.
