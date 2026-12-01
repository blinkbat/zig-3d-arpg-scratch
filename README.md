# Cinder Court

A silent, top-down 3D action RPG encounter in Zig 0.14.1 and raylib. Clear a dark olive moss court dotted with weathered stone arches, fractured piers, and crumbling walls. Three Pibs, stout pink pig folk in grey trousers, wait out in the grove with two-handed swords. A Pib heaves its blade overhead and slams it down after a 0.5-second wind-up: 1.45 meters of reach and 14 damage. From 2.4 to 5.5 meters away it can crouch, then charge along the heading it locked in, for 18 damage on contact. The charge recharges over 5 seconds. A charge that misses trips the Pib 45% of the time, leaving it face down for 1.8 seconds. Three translucent mold slimes hop around the central court. A slime swells, then throws its mass forward, and each hit has a chance to poison you for a few seconds of damage over time. A blow that leaves a slime under half its health without killing it splits it into two smaller slimes, each with half the remaining health. Half slimes split into quarters, and quarters do not split. A Pib is worth 15 souls, and a slime 10, 6, or 4 by size. The hero wears a lavender wraparound overshirt over a brown undershirt and carries a wooden buckler. A brass-trimmed lantern hangs from the sword-side hip, swings with the stride, and lights the court from inside its amber panes. Chunky, worn pixel patterns cover the hero's hat, coat, and cape. A polished steel blade catches the light as it turns. The green cape is pinned at the shoulders and responds to movement, turns, and rolls.

The court has a 28-meter radius. Seeded trees grow around the central combat area, alongside twelve hand-placed snags and patches of grass. Foliage starts green, with small seeded variations inside the ranges set in the editor. Living trunks and snags block movement, pursuit, and enemy sight at their basal flare. Sword strikes follow the taper and lean of each trunk. Canopies cast shadows.

A Caustic Bloat floats in the grove at court coordinates (−5.2, 9). Its glossy, translucent purple sac hangs over a pale green glowing eye, and it drips a little as it moves. A sword hit pops the sac. If it gets close enough, the sac swells for a moment and bursts on its own. The cloud spreads to just over two meters and lingers for four seconds. Step clear to escape the poison, or lure another foe into it. The Model Editor lists the creature as **Bloat**, with separate dyes for its sac, tendrils, and eye.

## Play

Open `zig-out/bin/cinder-court.exe`, or run `.\run.cmd` to build and play. The executable embeds its font and shaders. The build wrapper finds Zig in the sibling `.zigtoolchain` directory or on PATH.

Choose **Play** on the title screen. Press **Esc** or the controller's **Menu** button during play to pause. Use left or right on the filter row to preview a preset, or open it to adjust individual effects. Drag a slider with the mouse or select it and press left or right on the keyboard or D-pad. A tap adjusts an effect by 1%. Shift or LB changes the step to 10%. Holding a direction glides after a short delay. The five preset rows, **Reset to Default**, and **All Off** apply immediately. The game keeps your settings for the session.

Open **Model Editor** from the title or pause menu. Pick a model and part from the left sidebar, then edit its material on the right. **Color** has hue shift, saturation, contrast, brightness, and RGB dye sliders. The gradient on each adjustment shows how it affects the current dye. **Reset adjustments** restores neutral color grading for that part and keeps its base dye. **Texture** contains the pattern swatches, smoothness, shade variance, and pixel size.

For bark, leaves, deadwood, and grass blades, **Variation** sets the minimum and maximum hue shift and brightness per tree, snag, or tuft. The color grid shows the combinations. Set both ends of each range to zero for a uniform dye.

Click a panel, or switch with **C / R3**. Drag a slider or press **G / LB** and use the arrows or D-pad. **M / RT** cycles models, **Tab / RB** cycles parts and the generator, and **E / X** cycles patterns. Increase shade variance to reveal the pattern on a flat-shaded part.

Drag the preview or use the arrows, D-pad, or left stick to orbit. On the hero, click the animation name or press **Enter / A** to cycle through twelve gameplay poses and actions. Switch models freely while editing. **Save** (**F / Y**) writes your edits to [src/assets/looks.json](src/assets/looks.json) in a checkout and applies them to the current encounter. Back discards changes since the last save. Builds embed the saved models as their defaults. A standalone copy keeps personal edits in the Cinder Court app-data folder and can read older `hero.json` outfits.

### Procedural models

Select **Tree**, **Snag**, or **Grass**, then choose **Generator** below the parts. Tab / RB cycles through those tabs. Each row shows the active rule. Click the left or right half of a row to change it, or use up/down to select a rule and left/right to change its value. Drag to orbit. G / LB switches directional input between orbit and rule editing.

| Model | Editable generation rules |
| --- | --- |
| Tree | Trunk bend, spiral/paired/whorled branching, crown silhouette, leaf shape, arrangement along the shoot, fullness, leaf size, and seed variation |
| Snag | Trunk shape, limb direction, split crown or spikes, root shape, and seed variation |
| Grass | Sprig or clump, blade arrangement, blade width, bend, and seed variation |

On a tree, choose **Inspect leaf spray** (Enter / A) to isolate one branch from the preview tree. Try lobed leaves in opposite pairs, lance-shaped leaves on alternating nodes, or fan leaves in whorls. Switch back to see the same branch in the crown. Saving a recipe rebuilds that model across the court at its existing sites. Seed variation changes the specimens within a recipe.

**Cinder** is the startup preset. It uses 50% bloom, 30% each of scanlines and vignette, 20% each of depth blur, pixelation and chroma fringe, 15% dither, 10% ink edges, 5% each of CGA, Palette 16, CRT curve and Amber CRT, 3% sepia, and 2% Game Boy. The other effects start off. **Original** turns all effects off, **Pixel** reduces scene resolution, and **CRT** adds scanlines. The LTTP and Soulslike siblings supplied the recipes for PS1 dithering, VHS color bleed and tape noise, and the four green Game Boy shades. The menus and HUD stay sharp across all presets.

Three optional sliders change the scene lighting and focus. **Depth Blur** keeps the hero's depth in focus and softens objects farther in front or behind. The blur eases off toward the center of the screen. **Bloom** adds a halo around bright surfaces and flames. **Vignette** darkens the corners.

| Action | Keyboard and mouse | Controller |
| --- | --- | --- |
| Move | WASD or arrow keys | Left stick |
| Aim independently | Point at the ground when using a mouse attack or guard | Right stick |
| Light strike | J or left click | RB |
| Heavy strike | K or Shift + left click | RT |
| Toggle lock-on | Tab or middle click | Click right stick |
| Switch locked target | Z / C or mouse wheel | Flick right stick or use D-pad left / right |
| Guard and parry | Hold L or right mouse | Hold LB |
| Run | Hold Shift while moving | Hold B while moving |
| Dodge | Space | Press B |
| Drink a flask | Q | X |
| Pause menu | Esc | Menu |
| View controls | F1 | Menu, then Controls |
| Advance time by six hours | T | D-pad up |
| Retry after victory or death | R | A |

The hero’s light reaches 9.5 meters by day and 5.5 meters at night. Unexplored ground fades to black beyond the light. Previously seen terrain stays dim blue until the encounter resets. Gateposts, standing masonry, trunks, and snags cast fog that softens with distance behind them. Open doorways admit sight for the hero and enemies. Nearby braziers extend visibility where the hero has a clear view. Enemies and their cast shadows fade together at the edge of sight. Stone, trunks, and foliage in front of the hero darken over the hidden hero, or lighten where the cover is already dark. Doorways also admit movement beneath their arches, and blades meet individual stones at the height of the swing. Lock-on selects the nearest visible living enemy in range. Flick the right stick toward another visible enemy to switch. The camera stays centered on the hero, including during lock-on. Running at full speed spends 14 stamina per second. An unaffordable action flashes the stamina bar amber and gives a short controller rumble. Movement strafes while attacks and guard face the selected foe. A moving dodge follows your movement direction.

Movement sets your facing when you have no independent aim. Watch a Pib's blade or a slime's swell. A raised sword or a glowing eye signals a committed attack. Raise your shield just before impact, then land a heavy strike during the stagger to riposte. An early guard spends stamina to block frontal hits. An empty guard breaks. Light and heavy attacks step forward 0.29 and 0.74 meters respectively. A short swoosh follows the sword tip during the cut. Pressing B launches a dodge immediately. Keep B held to run out of the landing. The dodge carries for roughly 3.3 meters on a released stick, and blends into the direction held on landing. Its opening grants invulnerability, and its recovery leaves you exposed. Two flasks each restore up to 55 HP.

Windows XInput controllers support dual-motor rumble. Other mapped controllers use raylib for input.

## Foundation

The LTTP sibling supplied the Zig/raylib build, fixed-step approach, camera orientation, and native XInput loader. The hero adapts the Soulslike sibling's directional gait, sword strokes, dodge and reactions to the paper model. The encounter and Model Editor use the same rig. The HUD typeface, Balthazar, also comes from Soulslike and includes its license in `src/assets/`. The raylib audio module is disabled at build time.

| File | Responsibility |
| --- | --- |
| `src/main.zig` | Game loop, camera, twenty-minute day/night clock, and hidden capture mode |
| `src/controls.zig`, `src/xinput.zig` | Keyboard, mouse, analog input, controller discovery, and dual-motor rumble |
| `src/game.zig` | 120 Hz combat, attack timing, stagger, stamina, enemy behavior, impulses, and contact resolution |
| `src/arena.zig` | Platform and prop geometry, movement bounds, and strike obstruction |
| `src/grove.zig`, `src/wardrobe.zig` | Seeded vegetation meshes, editable model parts, and saved materials |
| `src/melee.zig` | Shared sword pose and heavy-strike contact geometry |
| `src/fx.zig` | Bounded particle and decal pools, ballistic blood, and bouncing sparks |
| `src/hero.zig`, `src/hero_motion.zig`, `src/hero_view.zig` | Paper hero geometry, posed joints, cape springs, and 3D model viewer |
| `src/pib.zig` | Paper Pib geometry, waddle, overhead chop, lunge, and trip |
| `src/slime.zig` | Mold slime gel shell, veins and eye, hop, swell, and splat |
| `src/art.zig` | Procedural court and figures, weapon and shield poses, belt lantern lighting, smoke, and sword trails |
| `src/lighting.zig`, `src/court.vert`, `src/court.frag` | Sun and moon shadows, point-light attenuation, shadowed lantern, braziers, and depth fog |
| `src/hud.zig` | Health, stamina, healing flasks, souls, controls, and encounter results |
| `src/menu.zig`, `src/retro.zig`, `src/retro.frag` | Title and pause menus, filter selection, and scene post-processing |
| `src/masonry.zig` | Ruin sites, stone profiles for arches, piers and walls, and their footprints at body height |
| `src/trunks.zig` | Tree records, trunk growth, and the octagonal trunk foot |
| `src/generation.zig` | Tree, snag and grass recipes edited in the Model Editor's Generator tab |
| `src/vision.zig` | Fog-of-war grid, sight from the hero and braziers, and day/night reach |
| `src/bloat.zig` | Caustic Bloat geometry and motion |
| `src/paper.zig` | Paper-figure primitives and the uploadable figure mesh |
| `src/foe_layer.*`, `src/hero.*`, `src/hero_material.glsl`, `src/shadow.frag` | Foe layering, hero material, and shadow shaders |
| `src/capture.zig`, `src/render_target.zig` | Screen and sheet capture for `--shot`, and depth render targets |

Contributor notes are in [AGENTS.md](AGENTS.md). The planned hand-placement map editor is in [MAP_EDITOR.md](MAP_EDITOR.md).

## Verify

Run `.\check.cmd` to compile, `.\test.cmd` to execute the tests, and `.\build.cmd -Doptimize=ReleaseFast` to install the executable. Run `.\shot.cmd` to capture the menus, display presets, night lighting, a heavy impact, a parry, the ten-model editor sheet, a Pib encounter, generator close-ups, the edited grove, the six-angle hero sheet, and the sampled animation frames under `shots/` in a hidden window.
