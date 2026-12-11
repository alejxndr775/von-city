# Phase 4 — Advanced composition

**Status: proposed, not implemented.**
Depends on: Phases 1–3. Read [README.md](README.md),
[PHASE_1.md](PHASE_1.md), [PHASE_2.md](PHASE_2.md) and
[PHASE_3.md](PHASE_3.md) first.

## 1. Goal

Add the composition helpers that make the remaining reference cases practical:

- a **roundabout helper** (traffic ring or visual ring);
- a **taper helper** for acceleration / deceleration / turn lanes;
- **solid islands** with 2D collision;
- **decal paint** and optional **text paint** for complex imported markings.

These are helpers and opt-ins. They must not change the behaviour of any map
that does not use them.

## 2. Non-goals

- No roundabout traffic AI (no circulating priority, no yield logic, no spiral
  lane selection). The ring-road variant is a road graph; it is not a
  roundabout traffic controller.
- No variable-width road graph. Tapers are visual pavement + paint; AI still
  uses the authored constant road width.
- No walker pathfinding around solid islands. Pedestrians have no physics body;
  a solid island placed on a sidewalk route can still be walked through unless
  a later phase adds avoidance. The editor warns.
- No general texture-decal editor or UV painting. Decals are a textured quad.
- No imported vector paint (SVG strokes); use strokes/areas/stamps or a decal.

## 3. User-visible result

- A **Roundabout** command creates a ring road, a centre island, and optional
  approach legs. The user can choose traffic ring or visual ring.
- A **Taper** command adds a deceleration/acceleration lane wedge along a road
  edge, with a painted edge line, without changing the road's drive lanes.
- An island can be marked **Solid**, and the player / cars / bullets collide
  with its curb foot.
- A **Decal** stamp can place a painted intersection image from a PNG/SVG;
  optional **Text** stamps letters like `ONLY` with a project font.

## 4. Roundabout helper

### 4.1 Two variants

| Variant | Road | Junction | Traffic |
| --- | --- | --- | --- |
| **Traffic ring** | one closed-loop road, `paint:"auto"` or `"manual"` | legs cross the ring centreline and stamp junction discs | cars can enter the ring rails; no circulating priority |
| **Visual ring** | one closed-loop road, `paint:"none"` + manual paint, or a ring-shaped pavement composition | legs stop at the outer edge; no junction discs | cars do not use the ring |

Both use normal road/island data. Do not add a new top-level `roundabouts`
schema; the helper is an authoring action, not a stored object type.

### 4.2 Editor command

Add a **Roundabout** button to the Road tab. It opens a small panel:

- Variant: `Traffic ring` / `Visual ring`.
- Centre: picked by the next click.
- Ring radius (centreline): slider 2,000–20,000 px.
- Road width: slider 800–4,000 px.
- Lanes: 1–4.
- Centre island radius: derived `ring_radius - road_width/2 - 40`; editable.
- Island surface: concrete / brick / grass.
- Island colour: hex.
- Island curb: vertical / sloped.
- Ring paint: `auto` / `manual` / `none`.
- Add 4 approach legs: checkbox; leg width and leg count (2/3/4).
- Leg length: 4,000–30,000 px.

On confirm:

1. Sample `segments = clamp(24 + int(ring_radius / 800), 24, 96)` points around
   the centre at `ring_radius`.
2. Append the first point again so `_ribbon`'s `closed_path` test
   (`first.distance_to(last) < 2`) is true. Do **not** rely on the editor's
   normal road finish to close the loop; this action calls `add_road()`
   directly.
3. `add_road(points, road_width, sharp_flags, lanes, center, divider,
   "none", SIDEWALK_W_DEFAULT, 0, false, 0.0, paint_mode)`.
   (GDScript has no keyword arguments; pass them positionally.)
   - `sidewalk = "none"`: the generated sidewalk would run on the inside and
     fight the centre island. Add an outer sidewalk later with the island tool
     or a second ring if needed.
   - `center`: `double_yellow` for a two-way ring, `dashed_white` for a
     one-way ring, `none` for a visual ring.
   - `paint_mode`: `auto` for a traffic ring; `none` for a visual ring until
     the user paints it.
4. Add the centre island with `add_island(circle_points,
   island_surface, island_color, island_height, island_curb)`.
   - `circle_points` uses the same segment count and radius
     `centre_island_radius`.
5. If `add_legs`:
   - For each leg at angle `k * TAU / leg_count`, generate a straight road from
     `centre + dir * (ring_radius + leg_length)` to
     `centre + dir * ring_radius`
     (traffic ring) or `centre + dir * (ring_radius + road_width * 0.5)`
     (visual ring).
   - `sidewalk="none"` for generated legs; the user adds sidewalks manually.
   - `paint_mode` matches the ring for traffic; `none` for visual.
   - For the traffic ring, the leg endpoint at `radius` is the ring
     centreline, so the leg ribbon crosses the ring and the centre island hides
     the under-island part. This is what stamps a junction disc.
6. Select the new ring road and set the editor's hover/status to it.

### 4.3 Junction / fillet caveats

- `get_junctions_for()` skips same-road self-crossings, so the ring cannot
  junction itself.
- Opposite legs may cross each other at the centre; their junction disc is
  under the centre island and invisible. It can still add paint masks and
  fillets to the legs; keep the centre island large enough to cover the inner
  intersection.
- The ring's auto edge paint gaps at each leg junction; this is desired.
- The ring's auto centre line follows the circle. For a real roundabout the
  circulating lanes usually have no centre line and the entries have yield
  lines; use `paint:"manual"` + `bake_road_paint_to_strokes()` and edit.
- The junction fillet pass may build outer corner bulbs at each leg. Inner
  bulbs are hidden by the centre island. Check the result; if a fillet is
  wrong, set the ring/leg to `paint:"none"` and use a visual ring composition
  instead of fighting the fillet pass.

### 4.4 Roundabout probe

Add `roundabout_probe.gd`:

1. Load a minimal flat map.
2. Create a traffic ring at `(0,0)`, radius 4000, width 1200, 4 legs.
3. Assert:
   - the ring road is closed (`sample_curve` first ≈ last);
   - `get_road_frame()["polys"].size()` equals the expected count;
   - `get_junctions_for()` reports at least 3 junctions (one per leg, deduped);
   - no junction is formed solely by the ring against itself;
   - `road_path.gd` can route from one leg tip to the opposite leg tip (a
     connected component).
4. Repeat with a visual ring and assert junction count is lower / zero for the
   ring/leg pairs.
5. Print `PASS` / `quit(0)`.

## 5. Taper helper

### 5.1 Data

A taper is a one-shot composition of existing objects:

- a pavement wedge along one road edge;
- an optional white edge stroke along its outer edge;
- an optional channelizing stroke along its inner edge.

No new top-level key is required. If the user wants it editable as a shape, the
pavement and paint are already normal objects. Do not add a `tapers` array.

### 5.2 Editor command

Add **Taper** to the Road or Pavement tab:

- Hover a road edge; click to start, click again to finish the span.
- Side is taken from the first click.
- Start width: default 0 px (a point at the road edge).
- End width: default 500 px (a deceleration lane).
- `Paint outer edge`: checkbox.
- `Paint inner channelizing line`: checkbox.

`City.build_taper(road_idx, side, from_s, to_s, start_w, end_w,
paint_outer, paint_inner) -> Dictionary`:

1. `pd = get_road_frame()["polys"][road_idx]`, `cpath`, `hw =
   width/2 + ROAD_SHOULDER`.
2. Sample `n = clamp(8 + int((to_s - from_s) / 300), 8, 32)` steps.
3. For each step `t`:
   - `s = lerp(from_s, to_s, t)`;
   - `q = _point_at_road_s(cpath, s)`;
   - `normal = Vector2(-q.tangent.y, q.tangent.x) * side_sign`;
   - inner point = `q.point + normal * hw`;
   - outer point = `q.point + normal * (hw + lerp(start_w, end_w, t))`.
4. Build a polygon: inner points forward, outer points backward. Clean with
   `clean_surface_polygon`; call `add_pavement(poly, "asphalt", "")`.
5. If `paint_outer`: add a solid white stroke along the outer points, width
   `PAINT_EDGE_WIDTH`.
6. If `paint_inner`: add a solid white stroke along the inner points, width
   `PAINT_EDGE_WIDTH` (or dashed for a channelizing line; expose style).
7. Return `{"pavement": idx, "outer": idx, "inner": idx}`.

The taper pavement overlaps the road edge, so Phase 1's pavement mask removes
the road's auto edge line under it. That is why the outer manual edge stroke is
needed.

### 5.3 Limitations

- The road graph stays constant width. AI cars do not use the taper.
- Do not use a taper to “widen” a road for traffic. Use `set_road_parking()` or
  a separate slip road when AI must drive there.
- A taper over a junction disc or zebra will cover paint; the editor warns.

## 6. Solid islands

### 6.1 Data

`islands[].solid` already exists from Phase 1. Phase 4 makes it real.

### 6.2 Collision

In `city.gd`:

- Add `var _island_nodes: Array = []`.
- `_sync_island_bodies()`:
  - free the old nodes;
  - for each island with `solid == true`, create a `StaticBody2D` with
    `collision_layer = 1`, `collision_mask = 0`;
  - add a `CollisionPolygon2D` with the **base** outline (see below), `build_mode
    = BUILD_SOLIDS`, `polygon = base_points`;
  - add it as a child of `City`; store the node.
- Call `_sync_island_bodies()` from `add_island()`, `remove_island_at()`,
  `set_island_solid()`, `from_dict()` and `_free_all_nodes()`.
- `_free_all_nodes()` frees `_island_nodes` like the building/prop nodes.

Use the **base** outline, not the authored top outline: a sloped curb widens at
the bottom and a car should hit the curb foot. Add a shared static:

```gdscript
static func island_base_outline(poly: PackedVector2Array,
        curb: String, run: float) -> PackedVector2Array
```

- `vertical`: return `poly`.
- `sloped`: offset each vertex outward by the same miter math as
  `city_3d._poly_skirt()` (bisector, clamp `2.5 * run`).
- `flush`: return `poly`.

`city_3d._poly_skirt()` must use the same helper so the 2D collider and the
visible skirt cannot drift. This is the “keep 2D footprints and 3D meshes in
sync” rule.

### 6.3 Traffic and walkers

- Player, cars and bullets collide through layer 1. No extra code.
- AI traffic follows rails; a solid island in a travel lane will cause crashes.
  The editor must warn:
  - `City.solid_island_conflicts()` returns islands whose base outline
    intersects any road corridor within `width/2 + ROAD_SHOULDER`;
  - show `"Solid island overlaps a travel lane"` in the status line.
- Pedestrians have no physics body and can walk through a solid island. Do not
  place solid islands on a sidewalk route. The editor checks
  `City.island_solid_at(p)`? No route check is provided in this phase; add a
  status warning when a solid island overlaps a road with a sidewalk on that
  side.
- Do not add median-style traffic avoidance for arbitrary solid islands; that
  would require lane routing changes. Document the limitation.

### 6.4 Rendering

No change: islands already render. The collider is invisible. The curb cast
shadow remains.

## 7. Decal paint

### 7.1 Data

```json
{
  "kind": "decal",
  "texture": "res://assets/paint/decals/example.png",
  "pos": [4000, 3000],
  "angle": 0,
  "size": 2400,
  "aspect": 1.5,
  "alpha": true,
  "layer": 0
}
```

| Key | Type | Default | Rules |
| --- | --- | --- | --- |
| `texture` | string | required | `res://` or `user://` image path |
| `pos` | `[x, y]` | required | world position |
| `angle` | float | `0` | degrees |
| `size` | float | `1200` | width px, 100–20,000 |
| `aspect` | float | `1` | height = width / aspect |
| `alpha` | bool | `true` | alpha blend; false means opaque |
| `layer` | int | `0` | draw order hint |

`MAX_DECALS := 64` in `city.gd` and `city_3d.gd`; warn in the editor when a map
exceeds it. If more are needed, bake the art into one atlas texture instead of
adding dozens of transparent quads.

### 7.2 Loading and rendering

- For `res://`, use `load(path)` and require an imported `Texture2D`.
- For `user://`, load with `Image.load_from_file(path)` and
  `ImageTexture.create_from_image()`; cache by path + modified time if
  available.
- Missing texture: skip, push one warning, do not crash.
- Build a quad at `pos`, rotated by `angle`, with `size x size/aspect`.
- Clip to nearby paintable surfaces exactly like a stamp (Phase 2, 7.3).
- Material: `StandardMaterial3D`, `albedo_texture`, `transparency =
  ALPHA` (or `ALPHA_SCISSOR` if `alpha=false` and the art is cutout),
  `cull_mode = DISABLED`, `shading_mode` default, `vertex_color_use_as_albedo`
  for tint.
- Draw above manual paint but below crosswalks/actors. Decals are transparent;
  set a `render_priority` of 0 and rely on the Y layer. Do not use
  `no_depth_test`.
- Batch? Transparent decals cannot share one opaque mesh. Cache one material
  per texture and emit one quad per decal; cap at `MAX_DECALS = 64`. If a map
  needs more, bake the art into a single atlas texture.

### 7.3 Editor

Add a `Decal` mode to the Paint tool:

- Texture path `LineEdit` (or a small file picker in a later pass).
- Size slider.
- Angle via `R`/`Shift+R`.
- Click to place at `_hover`.
- The ghost draws a textured rectangle if the texture loads, otherwise a
  placeholder rect.

## 8. Text paint (optional)

If arbitrary text is needed beyond the SVG stamps:

- Add `kind: "text"` with `text`, `font` (resource path), `size`, `color`,
  `pos`, `angle`.
- Render with a flat `Label3D`:
  - `billboard = DISABLED`;
  - rotated `-90°` around X to lie on the ground;
  - `font` from `assets/fonts/` (`HWYGCOND.TTF` etc.);
  - `font_size`, `modulate`, `outline_size = 0`;
  - `pixel_size` derived from the world size.
- `Label3D` is not batched. Cap at `MAX_TEXT_PAINT = 64`; use the SVG stamps
  for common words like `ONLY` to keep the draw-call cost low.
- Text is a visual object; it is not part of the paint clip mesh. Place it on
  a surface; the editor still validates the position.

If this is not needed, keep the implementation out and use SVG text stamps.
Do not add a font-rasterizer/atlas system in this phase.

## 9. Tests and verification

### 9.1 `roundabout_probe.gd`

As described in 4.4. Also assert:
- the ring has no parking spots unless `parking` is enabled;
- the centre island is inside the ring inner edge;
- no generated leg sidewalk is left floating (generated legs use
  `sidewalk="none"`).

### 9.2 `solid_island_probe.gd`

1. Add a solid island; assert `City` has one `StaticBody2D` child with a
   `CollisionPolygon2D`.
2. Set `solid=false`; assert the body is freed.
3. Compare `island_base_outline()` for `vertical`, `sloped`, `flush`.
4. A player/car collision test is manual; a headless physics test is optional.

### 9.3 `decal_probe.gd`

1. Add a decal with a `res://` test texture; assert `paint_at()` (or a decal
   hit test) finds it.
2. Save/load; assert the texture path and quad survive.
3. A missing texture skips without crashing.

### 9.4 Manual checks

- Build a traffic ring with 4 legs; drive a car onto the ring. It should follow
  the ring rails; no crash into the centre island.
- Build a visual ring with a `paint:"none"` ring road; confirm it is scenery.
- Build a taper on a straight road; confirm the edge line follows the taper and
  the original edge line is masked.
- Mark an island solid in a gore; confirm the player and a car stop at the
  curb foot, bullets hit it, and walkers may pass through (documented).
- Place a decal and a text stamp; save/reload.

### 9.5 Regression

- All earlier probes pass.
- `profile_load.gd` no errors.
- `road_path_probe.gd` 24/24 on the shipped map.
- `traffic_probe.gd` unchanged.
- The shipped map still loads unchanged; no new data unless the phase
  deliberately edits it.

## 10. Acceptance criteria

- The roundabout command creates a closed ring road, a centre island, and
  optional legs; both variants are usable and documented.
- The taper command creates a pavement wedge and painted edge lines without
  changing the road graph.
- A solid island has a 2D collider that matches the visible curb foot and is
  freed when `solid` is turned off.
- Decals render, clip to surfaces and survive save/load.
- Optional text stamps work with a capped draw-call budget.
- No earlier phase regresses.

## 11. Implementation checklist

- [ ] `city.gd`: `island_base_outline`, `_island_nodes`,
      `_sync_island_bodies`, `solid_island_conflicts`
- [ ] `city.gd`: `build_taper`
- [ ] `city.gd`: decal entry validation and hit test
- [ ] `city_3d.gd`: `_poly_skirt` uses `island_base_outline`
- [ ] `city_3d.gd`: `_build_paint` decal path, decal material cache
- [ ] `city_3d.gd`: optional text path (Label3D) if included
- [ ] `map_editor.gd`: Roundabout panel, Taper tool, Decal mode,
      solid-island warning
- [ ] `roundabout_probe.gd`
- [ ] `solid_island_probe.gd`
- [ ] `decal_probe.gd`
- [ ] Docs update
