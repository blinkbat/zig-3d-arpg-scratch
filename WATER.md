# Water

A pond has one level surface. Every edge-sharing neighbour must belong to the same pond or stand at or above its surface. A pond touching the floor boundary drains. `Ground.build` applies this rule to loaded maps, including older saves with unsupported water.

## Editing

Click with **Water** to fill the basin to the highest whole level its rim holds. The tool refuses a basin that holds no water. Shift+click drains the connected pond. If a ground stroke, ramp move or floor resize opens the rim, `Editor.drainStranded` records the drainage in the same undo step. Undo restores both rim and water.

## Rendering

The pond, basin floor, brown earth banks, shore foam and movement queries share a faceted shoreline. Adjacent diagonal facets meet across cells. At open corners and tight bends, grid position and available space set their proportions.

Depth sets the water's tint and opacity. The translucent sheet draws after the ground and casts no shadow. Five long ripple trains travel at one eighth of their deep-water speed. Two drifting fields vary their heights, and the glints, foam, shore ridges and caustics follow their timing. The overhead view uses a minimum reflectance to keep the sky visible on the surface. The brightest glints bypass highlight compression.
