# Water

Water is a flat surface that fills a basin, never a block.

## What it did before

- `terrain.Grid.water` was a per-cell level with no tie to the ground; a cell was wet when its surface stood above its own ground.
- The Water brush wrote one level into every cell under it, whatever the ground around it.
- `art.emitWalls` drew a water face down every edge where a wet cell stood above its neighbour, so level 1 on level-0 ground was a 2.15 m water cube.
- Erasing was an undocumented Shift+drag.

## How other games do it

| Game / engine | Model | What stops a freestanding block |
| --- | --- | --- |
| [Warcraft III World Editor](https://www.hiveworkshop.com/threads/wip-getting-started-with-the-we.85509) | Shallow and deep water tied to the cliff levels; the [`.w3e`](https://wiki.hiveworkshop.com/index.php/War3map.w3e_-_Terrain) stores a water height per tilepoint. | Water shows only where the ground is below it. Painting it [cuts the cliffs down](https://www.hiveworkshop.com/threads/water-on-any-height.293669) to make the basin. |
| [StarCraft II Editor](https://www.sc2mapster.com/forums/development/terrain/147300-terraining-faq) | A water plane at one height, painted in squares. | Ground above the plane hides it; water has no sides. |
| [Unreal Water plugin](https://dev.epicgames.com/documentation/unreal-engine/water-body-actors-in-unreal-engine) | A lake is a closed spline whose points share one height. | The lake carves the landscape under it. |
| Voxel games ([DwarfCorp](https://gamedeveloper.com/programming/how-water-works-in-dwarfcorp), Minecraft) | A simulated amount per cell that flows into lower neighbours. | Unheld water flows away until it pools. |

Common rule: water is a flat surface at one height, clipped by terrain. The ground makes every wall.

## What Wanderer does

Elevation works in whole levels for now, so a pond's surface is a level too.

- **One rule, in `terrain.zig`:** water stands only where every neighbour of the pond is the same pond or ground at or above its surface, and none of it touches the floor's edge. `Ground.build` dries any body that breaks it, so gameplay and drawing never see unheld water.
- **Fill to the rim:** the Water tool fills the clicked basin to the highest level its rim holds (`Ground.fill`), or refuses where no level holds. There is no water level to set.
- **Drain:** Shift+click drains the whole pond (`Ground.drain`).
- A ground stroke, ramp move or floor resize that breaks a rim drains the pond. Undo restores the rim and its water together (`Editor.drainStranded`).
- **Banks and cliffs** turn through broad facets. On diagonal runs, adjoining facets line up across cells. At open corners and tight bends, the available space and grid position set their proportions. The pond, basin floor, brown earth faces, shore foam and movement queries share that outline.
- **Surface motion** runs five long ripple trains at an eighth of their deep-water speed, their heights swayed by two drifting fields of calm and chop. Glints, shore ridges rolling in to the bank, lapping foam and caustics follow that timing. Facets mirror a sky that darkens toward the zenith, with a reflectance floor so the overhead view still reads as a mirror. The brightest glints skip the highlight knee. Depth sets the tint and opacity of the translucent sheet, which draws after the ground and casts no shadow.

Water already saved in a map that no rim holds stops showing in play, and the editor drops it with the next change.
