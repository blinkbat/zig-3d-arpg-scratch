# Map editor design

Wanderer stores hand-placed objects and painted terrain in the same map. The editor draws a changed object immediately and rebuilds the static scene after the gesture settles. For controls, see the [editor guide](README.md#editor).

## Map format

A `.world` file starts with its version. The floor width and depth are in metres, centred on the origin. Each `at:` record carries a kind, position in the x/z plane and yaw in degrees (0 faces +Z). Optional fields describe scale, lean, lift, seed, shape and appearance. Lean pivots about the foot. Lift is measured from the ground under the object. Runtime IDs survive edits and undo and are omitted on save.

```text
version: 5
name: Example
floor: 54 54
start: 0 3.5 0
at: tree -11.2 6.4 212 1.04 lean=2.5 leanDir=140 seed=88213
at: arch 9.8 -2.8 0 1 w=1.68 d=0.46 top=3.03 missing=4
at: pib -11.5 2 90
```

The writer and parser share the kind-specific fields in `world.fieldsOf`. Unknown keys fail to load. Trees and snags can override individual generator rows, such as `crown=weeping`. A chest names its contents with `item=flask`; a chest without one holds a Cracked Soul. A placement can override material traits such as `leaves.red=120` on its model. Unset options and traits inherit the model defaults in `looks.json`. The optional `climate: showers` header enables the weather cycle.

The largest floor is 256 m across. Terrain uses 0.5 m cells, with levels from −4 to 4 and a rise of 2.4 m per level. Rows use runs of `value*count`. Version 2 added `ground:` and `water:` rows, with `_` for dry cells. Version 3 added named `cover:` rows. Version 4 expands the centred grid from 128 to 512 cells per side. Version 5 adds named `border:` rows for the edge style painted on each cell. Omitted border rows inherit the soft terrain blend. Older rows load at their original world coordinates. Omitted rows default to level zero, dry ground and moss, so older maps retain their appearance. Ramps and ladders are placements. Pond containment and drainage follow the [water rules](WATER.md).

## Placement

Leaning a ruin tilts the visible stones. Walking, sight, strikes and flight use upright geometry at the ruin’s yaw and lift.

The ghost shows the exact transform the next click will place. A successful placement rolls the next ghost. A refused click keeps the current roll. Each kind's yaw, lean and scale ranges live in `jitter.bounds`. Ruins take width, thickness and height to keep their stones a consistent size. Foes use yaw alone to preserve combat dimensions.

One existing footprint must cover at least 90% of the candidate's footprint to refuse placement. This test is directional. Grass can sit beneath a canopy or inside an archway when its footprint clears the trunk or posts. A refused drag restores the selection. Shrinking the floor requires every placement origin and the hero start to fit. The editor and loader share per-kind caps and reserve room for every possible slime split.

## Live edits and baking

Unedited objects draw from world-space batches. When an object changes, the editor hides its baked vertex range and draws a local specimen under the new transform. The specimen cache keys on kind, seed, shape, recipe, style and fitting. Moving, turning, leaning, scaling or lifting the object reuses that geometry.

Live trees and snags use separate transforms for trunk segments and crown attachments. The base ring stays horizontal on its collision footprint as the tree turns, leans or scales. The bake uses the same trunk pose.

After 0.25 seconds without another edit and once the gesture ends, a worker rebuilds the batches. The main thread uploads the result. Objects edited while the worker ran stay live across the swap. Moving a baked caster invalidates its old static shadow, and the live object casts into the actor layer. Fixture moves, terrain changes and completed bakes also invalidate static depth. The editor benchmark drags a tree and scrubs its yaw for 360 frames, with a target under 8 ms per frame.

Editor loads refresh collision, sight blockers and shader map data. F5 validates the playtest start and builds the pursuit graph. Returning restores the editor selection, camera and undo history.

## Materials and undo

On the map, Look edits apply to selected objects of the lead selection's model. Isolating the model edits its shared defaults. Each distinct set of overrides for a part occupies a stable slot in `wardrobe.Cuts` while any object uses it. Material edits update the `materialData` texture. Stone carries the slot in vertex alpha because its UVs already encode fog and variation. An edit that exceeds `wardrobe.max_cuts` rolls back.

Generator edits change geometry. The editor keeps the old meshes visible until the worker finishes. Playtest and play apply the current trunk recipes to collision.

Map gestures and Look edits share one undo stack. Placement edits store the affected records, preserving their IDs and order. Save writes dirty map and model files independently. New and Open prompt for unsaved map changes and carry model edits forward.

Travel between shipping maps remains an open design question.
