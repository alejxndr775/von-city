# Phase 2 — Editable road paint

**Status: proposed, not implemented.**
Depends on: Phase 1. Read [README.md](README.md) and
[PHASE_1.md](PHASE_1.md) first.

## 1. Goal

Add explicit road markings as saved, editable geometry, and let a road switch
between generated paint, hand-authored paint and no paint.

At the end of this phase the editor can place:

- **strokes** — solid, dashed or double lines, white / yellow / custom colour;
- **areas** — solid fills, diagonal hatching and chevrons (gores, yellow
  diagonal transitions, crosshatch islands);
- **stamps** — arrows, “ONLY”, stop bars and symbols from a small SVG library.

A road can be set to:

- `auto` — the current shader paint (default);
- `manual` — shader paint off, explicit strokes only;
- `none` — plain asphalt.

A **Bake paint to strokes** action converts a road's generated edge / lane /
centre paint into editable strokes and switches the road to `manual`.

Paint lives in its own `Paint` node and rebuilds on its own signal. A brush
stroke must not rebuild the road ribbons, sidewalks, floors or towers.

## 2. Non-goals

- No parking-lot stalls (Phase 3).
- No roundabout / taper helpers (Phase 4).
- No decal textures or generated text stamps in this phase (Phase 4); stamps
  are pre-rendered SVG assets.
- No traffic-lane changes. A `manual` road still has the same lanes, one-way
  direction and AI behaviour; only the visible paint changes.
- No paint collision, no gameplay effect.
- No per-road per-span paint style; the mode is per road. A span override is
  achieved by splitting the road or by covering the unwanted paint with an
  asphalt base pad plus manual paint.

## 3. User-visible result

- Place a white stop bar, a left-turn arrow, a channelizing line and a yellow
  diagonal hatch in a gore, exactly where the user draws them.
- Set a road to `manual`, draw the double yellow and lane dashes, and see the
  generated paint disappear.
- Use `auto` on ordinary streets and `manual` only on the custom junction.
- Paint edits appear immediately without the multi-second full-city rebuild.

## 4. Data model

### 4.1 New top-level key

```json
{
  "version": 9,
  "paint": [
    {
      "kind": "stroke",
      "points": [[1000, 2000], [4000, 2000]],
      "width": 18,
      "color": "yellow",
      "style": "double",
      "gap": 28
    },
    {
      "kind": "area",
      "points": [[4000, 2000], [6000, 2400], [5800, 3200]],
      "pattern": "hatch",
      "color": "yellow",
      "angle": 45,
      "spacing": 140,
      "line_width": 14
    },
    {
      "kind": "stamp",
      "asset": "arrow_left",
      "pos": [3000, 2600],
      "angle": 90,
      "size": 320,
      "color": "white"
    }
  ]
}
```

`paint` is omitted from `to_dict()` when empty.

### 4.2 Paint entries

Every entry has `kind`. Unknown keys are ignored; missing keys normalize to the
defaults below.

#### `stroke`

| Key | Type | Default | Rules |
| --- | --- | --- | --- |
| `points` | `[x, y]` array | required | 2–256, consecutive duplicates cleaned |
| `width` | float | `18` | 2–400 px |
| `color` | string | `"white"` | `"white"`, `"yellow"` or `#rrggbb` |
| `style` | string | `"solid"` | `"solid"`, `"dash"`, `"double"` |
| `gap` | float | `28` | double-line centre spacing, 4–200 |
| `dash_period` | float | `1560` | 20–4000 px, shader dash |
| `dash_duty` | float | `0.25` | 0.05–0.95 |
| `layer` | int | `0` | grade/bridge hint |

#### `area`

| Key | Type | Default | Rules |
| --- | --- | --- | --- |
| `points` | `[x, y]` array | required | 3–128, polygon rules |
| `pattern` | string | `"solid"` | `"solid"`, `"hatch"`, `"chevron"` |
| `color` | string | `"white"` | as above |
| `angle` | float | `45` | degrees, hatch/chevron direction |
| `spacing` | float | `140` | 20–1000 px |
| `line_width` | float | `14` | 2–80 px |
| `layer` | int | `0` | |

#### `stamp`

| Key | Type | Default | Rules |
| --- | --- | --- | --- |
| `asset` | string | required | one of `PAINT_STAMP_ASSETS` |
| `pos` | `[x, y]` | required | world position |
| `angle` | float | `0` | degrees, screen/CAD convention: 0 points +Y (south/north? see below) |
| `size` | float | `320` | 20–2000 px |
| `color` | string | `"white"` | tint for the stamp |
| `layer` | int | `0` | |

Angle convention: use the same `deg_to_rad` yaw convention as props/crosswalks
(`dir = Vector2(sin(a), cos(a))`); `0` points +Y. Document this in the tooltip.

### 4.3 Stamp assets

Add `assets/paint/` (or `assets/road/` if a shared vehicle-marking folder is
preferred) and import at `svg/scale=4.0`, like the prop SVGs. The renderer
divides by the existing `SVG_TEX_SCALE` convention.

Minimum Phase 2 set:

```gdscript
const PAINT_STAMP_ASSETS: Array = [
    "arrow_straight", "arrow_left", "arrow_right", "arrow_uturn",
    "arrow_left_right", "only", "stop_bar", "yield_bar",
    "shield_6", "shield_route",
]
```

Art rules:

- one SVG per stamp, white fill, transparent background, no shadow;
- a `stop_bar` may be a simple white rectangle (it does not need art);
- arrows should be MUTCD-proportioned (long shaft, solid head);
- text stamps should be pre-rendered in the project's highway font
  (`HWYGCOND.TTF` / `HWYGEXPD.TTF`) rather than generated at runtime.

Phase 4 may add runtime text/decal support; Phase 2 must not depend on it.

### 4.4 Road paint mode

Add a road key:

```json
"paint": "auto"
```

`ROAD_PAINTS := ["auto", "manual", "none"]`.

- `auto` is the default and is **omitted from `to_dict()`** when set. This
  keeps the shipped map unchanged.
- `manual` and `none` are written.
- `from_dict()` defaults missing/invalid values to `auto`.

`add_road()` gains an optional final parameter:

```gdscript
func add_road(points: Array, width: float, sharp: Array = [],
        lanes: int = 2, center: String = "dashed_white",
        divider: String = "none", sidewalk: String = "both",
        sidewalk_w: float = SIDEWALK_W_DEFAULT, layer: int = 0,
        bridge: bool = false, parking: float = 0.0,
        paint_mode: String = "auto") -> int
```

Existing positional calls keep working. Update the editor's `_finish_road()`
call to pass the new mode.

`apply_road_style()` gains `paint_mode: String = ""` at the end; an empty value
leaves the mode unchanged.

## 5. `city.gd` API

Add:

```gdscript
signal paint_changed

var paint: Array = []

const PAINT_KINDS := ["stroke", "area", "stamp"]
const PAINT_COLORS := ["white", "yellow"]
const PAINT_STYLES := ["solid", "dash", "double"]
const PAINT_PATTERNS := ["solid", "hatch", "chevron"]
const PAINT_EDGE_INSET := 60.0
const PAINT_LANE_DASH_PERIOD := 1560.0
const PAINT_DOUBLE_GAP := 28.0
const PAINT_EDGE_WIDTH := 18.0
const PAINT_LANE_WIDTH := 16.0
const PAINT_CENTER_WIDTH := 9.0
```

Functions:

```gdscript
func add_paint(entry: Dictionary) -> int
func remove_paint_at(p: Vector2) -> bool
func paint_at(p: Vector2) -> int
func get_paint() -> Array
func set_paint_color(idx: int, color: String) -> bool
func set_paint_width(idx: int, width: float) -> bool
func set_paint_style(idx: int, style: String) -> bool
func set_road_paint_mode(idx: int, mode: String) -> bool
func bake_road_paint_to_strokes(idx: int) -> int   # returns strokes added
```

### 5.1 Validation

`add_paint()` normalizes a copy; never store the caller's dictionary directly.

- `kind` must be one of `PAINT_KINDS`.
- stroke: `points` cleaned by `clean_paint_points()` (dedupe consecutive points,
  require 2+), width clamp, style enum, color normalized (hex validated with
  `Color.html()`; invalid → white), gap / period / duty clamped.
- area: `CityLayout.clean_surface_polygon(points, 1000.0)` (a smaller minimum
  than pavement; road hatch triangles can be small), pattern enum, angle
  `fposmod`, spacing / line width clamped.
- stamp: `asset` in `PAINT_STAMP_ASSETS`, position as `Vector2`, angle
  `fposmod`, size clamped, color normalized.
- Return `-1` on failure.

`paint_at()`:

- Iterate in reverse order (later paint is on top).
- stroke: distance to the polyline ≤ `width * 0.5 + 20`.
- area: `Geometry2D.is_point_in_polygon`.
- stamp: rotated rect (`size` square) or a radius test; use the rotated rect.
- Use a bounds precheck for every entry.

### 5.2 Save / load

`to_dict()` adds `paint` only when non-empty. Serialize `pos`/`points` as
`[x, y]`, keep enums as strings, numbers as floats, and omit default-valued
optional keys (`gap`, `dash_period`, `dash_duty`, `angle`, `spacing`,
`line_width`, `color` when white, `layer` when 0) to keep saves compact.

`from_dict()`:

- Clear `paint` at the top.
- Parse `d.get("paint", [])` after crosswalks/floors.
- Call the same normalization as `add_paint()`, but do not emit
  `paint_changed` per entry; append directly and let the final
  `_notify_changed()` (or a single `paint_changed`) refresh the 3D.
- Normalize road `paint` keys in `_normalize_road()` and in the `from_dict`
  road loop.

### 5.3 Rebuild signal

```gdscript
func _notify_paint_changed() -> void:
    paint_changed.emit()
```

- `add_paint`, `remove_paint_at`, and paint property setters end with
  `_notify_paint_changed()` only.
- `set_road_paint_mode()` changes the asphalt shader uniforms, so it ends with
  `_notify_changed()` (full rebuild).
- `bake_road_paint_to_strokes()` appends paint and changes the road mode, so it
  calls both: `_notify_changed()` then `_notify_paint_changed()` (or a single
  full rebuild; the Paint node will be rebuilt as part of it).
- Do not make paint edits invalidate `_road_frame`; the road graph does not
  depend on paint.

### 5.4 Erase priority

Insert paint first:

```gdscript
if remove_paint_at(p): return "paint"
if remove_prop_at(p): return "prop"
if remove_island_at(p): return "island"
...
```

Paint is the topmost authored layer, so it erases before the surface under it.

## 6. Geometry helpers

Add to `city.gd` as static functions so the editor, renderer and probes share
them:

```gdscript
static func clean_paint_points(points: Array, min_points: int = 2,
        max_points: int = 256) -> PackedVector2Array

static func offset_polyline_points(pts: PackedVector2Array,
        offset: float) -> PackedVector2Array

static func project_on_polyline(p: Vector2, pts: PackedVector2Array) -> Dictionary
        # returns {s, dist, point, tangent}
```

`offset_polyline_points()`:

- For each vertex, average the two adjacent edge normals.
- `miter = offset / maxf(bisector.dot(n_prev), 0.35)`, clamp to `3 * abs(offset)`.
- Endpoints use the single adjacent normal.
- Preserve point count so a stroke's UV2 `along` stays stable.

This is used for edge/lane bake offsets and for double-line strokes.

## 7. Rendering

### 7.1 Paint node and rebuild

`city_3d.gd` adds a `Paint` child, separate from `Streets`:

- `_clear_geo()` clears `"Streets"`, `"Towers"`, `"Props"`, `"Paint"`.
- `_try_build()` builds `Streets` (roads, pavement, islands, floors), flushes,
  then creates `Paint`:
  ```gdscript
  var paint_geo := Node3D.new()
  paint_geo.name = "Paint"
  add_child(paint_geo)
  _batch_begin()
  _build_paint(paint_geo, city)
  _batch_flush(paint_geo)
  ```
  Do this before `Towers` if convenient; the node order does not matter for
  depth-tested opaque geometry.
- Connect `city.paint_changed` to `request_paint_rebuild()` in the same block
  that connects `map_changed` / `props_changed`.
- `request_paint_rebuild()`:
  - no-op when `_building`, `_rebuild_pending`, or `not _built` (the active or
    queued full build reads the live array);
  - set `_paint_rebuild_pending`, `call_deferred("_rebuild_paint_only")`;
  - `_rebuild_paint_only()` clears the old `Paint` node, `_batch_begin()`,
    `_build_paint()`, `_batch_flush()`.
- Do not rebuild `Streets` or `Towers` for a paint edit.

### 7.2 Y constants

```gdscript
const PAINT_Y_BASE := PAVEMENT_Y_BASE + 1.0 * MAP_SCALE   # ~11.6
const PAINT_ISLAND_LIFT := 1.0 * MAP_SCALE
const PAINT_ROAD_LIFT := 0.9 * MAP_SCALE
const PAINT_Y_STEP := 0.05 * MAP_SCALE
const PAINT_STACK_MAX := 0.6 * MAP_SCALE
```

`PAINT_Y_BASE` is below the existing crosswalk Y (~13.5) and far below actors
(70). Paint on an island uses
`_island_surface_y(i, island) + PAINT_ISLAND_LIFT`; paint on a road uses
`_road_y(i, road_count, layer) + PAINT_ROAD_LIFT`. Clamp per-object stacking so
many overlapping paint objects do not crawl upward.

### 7.3 Surface polygons for clipping

`_build_paint()` needs a list of paintable surfaces with polygons, bounds and
Y:

```gdscript
# {poly: PackedVector2Array, bounds: Rect2, y: float, kind: "road"|"pavement"|"island"}
var surfaces: Array
```

Build:

- **Roads**: for each `frame["polys"][i]`, compute
  `cpath = CityLayout.clean_road_path(pd["pts"], width, 0.0)` (the frame
  polyline does **not** carry the ribbon's `cpath`; that is added later by
  `_build_road_ribbons`), then
  `Geometry2D.offset_polyline(cpath, width * 0.5 + ROAD_SHOULDER,
  JOIN_ROUND)`. One or more polygons; add
  each with the road's `_road_y(i, count, layer)`.
- **Pavements**: `city.get_pavements()`, Y `_pavement_y(i)`.
- **Islands**: `city.get_islands()`, Y `_island_y(i)`.

This list is built once per paint rebuild. It is not saved.

Clip rules:

1. Bounds of the paint shape, grown by its width/size, collect nearby surfaces.
2. No nearby surface → skip the object (do not paint on grass).
3. If every shape vertex is inside one surface and the shape bounds are inside
   that surface's bounds, emit directly at that surface's Y.
4. Otherwise clip the shape polygon against each nearby surface with
   `Geometry2D.clip_polygons(shape, surface)`, then triangulate each result and
   emit at that surface's Y.

For strokes, the shape polygon is produced by
`Geometry2D.offset_polyline(pts, width * 0.5, JOIN_ROUND)`. For areas, it is the
area polygon. For stamps, the quad.

Clipping a dashed stroke:

- The shader needs `UV2.y = along` to keep the dash phase continuous.
- After clipping, compute UV2 per output vertex with
  `CityLayout.project_on_polyline(vertex, pts)` and use its `s` for `UV2.y` and
  its `dist` for `UV2.x`. The projection cost is fine for authored paint.
- Do not restart the dash at every clipped piece.

For double strokes, build two offset centre lines with
`offset_polyline_points(pts, ±gap/2)` and emit two independent strokes. Do not
try to encode the gap in the shader.

### 7.4 Paint materials

Add a new `road_paint.gdshader`, derived from `crosswalk.gdshader` so the
aggregate grain / chipped wear / glass-bead sheen match the road.

Uniforms:

```glsl
uniform vec3 paint_color;
uniform int pattern = 0;        // 0 solid, 1 dash, 2 hatch, 3 chevron
uniform float dash_period = 1560.0;
uniform float dash_duty = 0.25;
uniform float hatch_spacing = 140.0;
uniform float hatch_width = 14.0;
uniform float hatch_angle = 0.785398;
uniform vec3 asphalt_base;
uniform vec3 asphalt_dark;
uniform vec3 asphalt_light;
uniform int detail_level = 2;
```

Fragment:

- world-space grain and wear from `crosswalk.gdshader`;
- `pattern == 1`: `ph = fract(UV2.y / dash_period)`, cover
  `ph < dash_duty` with an anti-aliased edge;
- `pattern == 2`: stripe coordinate
  `dot(world_xz, vec2(cos(hatch_angle), sin(hatch_angle)))`, cover a strip of
  `hatch_width` every `hatch_spacing`;
- `pattern == 3`: chevron from `abs(fract(coord / spacing) - 0.5)`, mirrored
  around the stroke axis;
- solid covers the whole polygon.
- The wear reveals the `asphalt_*` tones; set them to the approximate surface
  tone. A neutral asphalt grey is acceptable for v1.

Material cache:

```gdscript
func _paint_mat(color: String, pattern: String,
        dash_period: float, dash_duty: float,
        hatch_spacing: float, hatch_width: float,
        hatch_angle: float) -> ShaderMaterial
```

Key includes every uniform. Do not create one material per stroke; reuse by
style. For `area` hatch/chevron, round `hatch_angle` to a few values (0, 45,
90, 135, -45) to bound the cache.

Color:

- `"white"` → the crosswalk/edge paint linear tone (`0.60, 0.60, 0.585`);
- `"yellow"` → `Color.html("#e0b32a").srgb_to_linear()`;
- `#rrggbb` → `Color.html(hex).srgb_to_linear()`.
- Invalid hex → white.

### 7.5 Stroke geometry

Add:

```gdscript
func _build_paint_stroke(parent: Node3D, entry: Dictionary,
        surfaces: Array, obj_index: int) -> void
func _build_paint_area(parent: Node3D, entry: Dictionary,
        surfaces: Array, obj_index: int) -> void
func _build_paint_stamp(parent: Node3D, entry: Dictionary,
        surfaces: Array, obj_index: int) -> void
```

Stroke:

1. Clean points.
2. For `double`, recurse with two offset point lists.
3. Build the offset outline polygon with
   `Geometry2D.offset_polyline(pts, width * 0.5, JOIN_ROUND)`.
4. Clip against nearby surfaces (see 7.3).
5. Triangulate each clipped polygon, emit `_emit_batch(mat, false, ...)` with
   `Vector3.UP` normals and UV2 from `project_on_polyline`.
6. `cast = false`; paint must not cast shadows.

Area:

1. Clean the polygon (lower minimum area).
2. Clip against nearby surfaces.
3. Triangulate each piece; emit with UV2 world coords (the shader uses
   `world_xz` for hatch, so UV2 is not critical).
4. `cast = false`.

Stamp:

1. Build a quad from `pos`, `angle`, `size`:
   `t = Vector2(sin(a), cos(a))`, `u = Vector2(-t.y, t.x)`,
   corners = `pos ± u*size/2 ± t*size/2`.
2. Clip the quad polygon against nearby surfaces; triangulate.
3. UVs from 0..1 across the quad; use a `StandardMaterial3D` with
   `albedo_texture`, `transparency = ALPHA_SCISSOR`, `cull_mode = DISABLED`,
   `shading_mode` default (lit), `vertex_color_use_as_albedo = true` for tint.
4. Cache stamp materials by `(asset, color)`.
5. `cast = false`.

Do not use `no_depth_test`; stamps must be occluded by actors and props.

### 7.6 Batching and cost

- All paint uses `_emit_batch()`; that puts it in the per-material, per-cell
  buckets and gets frustum culling for free.
- `Paint` has its own `_batch_begin()` / `_batch_flush()` so a paint edit never
  touches the Streets/Towers buckets.
- Expected cost: a few thousand quads for a busy custom junction. Measure with
  `profile_load.gd` and the editor stopwatch; target < 100 ms for a paint-only
  rebuild of a typical intersection.
- Cap `paint` at a sane number (e.g. 4,000 entries) and warn in the editor past
  a soft limit (2,000). The data is static, but JSON size and clip work grow.

## 8. Road shader changes

`road_asphalt.gdshader`:

```glsl
uniform float edge_on = 1.0;
uniform float wear_on = 1.0;
```

- Multiply `edge_worn` by `edge_on`:
  ```glsl
  edge_worn *= edge_on;
  edge_paint coverage *= edge_on;
  ```
- Multiply the tire-wear terms by `wear_on`:
  ```glsl
  wear *= wear_on;
  wear_rim *= wear_on;
  ```
- Do **not** gate lane dashes or the centre line on a new uniform; the road
  material already controls them through `lane_count` and `center_style`.
- `edge_on = 0` + `lane_count = 1` + `center_style = 2` + `wear_on = 0` is the
  `manual` / `none` configuration.

`city_3d.gd`:

- Extend `_road_mat(width, lanes, cstyle, median_half, parking, edge_on,
  wear_on)` and the cache key.
- In `_build_road_ribbons()`:
  ```gdscript
  var pm := String(pd.get("paint", "auto"))
  var auto_paint := pm == "auto"
  var lanes_eff := int(pd.get("lanes", 2)) if auto_paint else 1
  var edge_on := 1.0 if auto_paint else 0.0
  var wear_on := 1.0 if auto_paint else 0.0
  var cstyle := center_style_idx(...) if auto_paint else 2
  ```
- Keep the one-way double-yellow → white conversion for `auto` roads.
- `manual` and `none` look identical from the asphalt shader's point of view;
  the difference is only whether the user adds paint. `none` is a convenience
  label for “I will not paint this road”.

`_corner_asphalt_mat()` and junction helpers must set `edge_on = 0` and
`wear_on = 0` on their own instances if they reuse `_road_mat`; otherwise a
shared cached material could inherit the wrong flags. Prefer a separate
material instance for helper patches (as today's `_corner_asphalt_mat()` does).

## 9. Bake road paint to strokes

`City.bake_road_paint_to_strokes(road_idx)`:

1. Get `frame = get_road_frame()`, `pd = frame["polys"][road_idx]`,
   `pts = pd["pts"]`, and
   `cpath = CityLayout.clean_road_path(pts, width, 0.0)`.
   The frame polyline does not carry the ribbon's `cpath`; do not read
   `pd["cpath"]` here.
2. Compute `width`, `parking`, `drive_half = width/2 - parking`,
   `lanes`, `oneway`, `center`.
3. Edge lines:
   - `off = drive_half - PAINT_EDGE_INSET`;
   - two strokes at `offset_polyline_points(cpath, ±off)`;
   - width `PAINT_EDGE_WIDTH`, solid white.
4. Centre line:
   - if `divider == "median"` and `median_island_qualifies(width)`, skip
     (the island owns the centre band);
   - if `center == "double_yellow"` and not `oneway`: two solid yellow strokes
     at `±PAINT_DOUBLE_GAP/2`, width `PAINT_CENTER_WIDTH`;
   - if `center == "dashed_white"` or (`double_yellow` and `oneway`): one
     dashed white stroke at 0, width `PAINT_CENTER_WIDTH`, period
     `PAINT_LANE_DASH_PERIOD`;
   - `center == "none"`: skip.
5. Lane dividers:
   - `lane_w = drive_half * 2 / lanes`;
   - for `i in 1..lanes-1`, position `-drive_half + i*lane_w`;
   - skip when `abs(position) < 1` (centre handled above);
   - skip when the lane line would be inside the edge inset band;
   - on a divided avenue (`divider == "median"` and
     `median_island_qualifies(width)`), skip every divider with
     `abs(position) < MEDIAN_CLEAR_HALF`, and skip the centre line; the raised
     island owns that band;
   - dashed white, width `PAINT_LANE_WIDTH`.
6. Append each as a paint entry with `{"kind": "stroke", ...}`.
7. Set the road mode with `set_road_paint_mode(road_idx, "manual")` — do not
   write `pd["paint"]`, because `frame["polys"][i]` is a sampled copy and the
   edit would be lost.
8. `_notify_changed()` and `_notify_paint_changed()`.
9. Return the number of strokes added.

Limitations to state in the UI:

- The bake is a snapshot; it does not follow later road edits.
- It approximates the shader's width/inset/dash values. The shader uses
  `EDGE_INSET = 60`, `LANE_DASH_PERIOD = 1560`, two 9 px yellow beads 28 px
  apart; keep the constants above in sync.
- Parking bays are excluded (`drive_half` subtracts `parking`).
- A one-way road never gets a yellow centre line.

## 10. Editor

### 10.1 Tools and panel

Add `Tool.PAINT` to the enum (after Phase 1's `PAVEMENT`/`ISLAND`) and a
`Paint` button. Keyboard `KEY_8`.

Panel (`_paint_box`):

- Mode: `OptionButton` `["Stroke", "Area", "Stamp"]`.
- Colour: `OptionButton` `["White", "Yellow"]` + a hex `LineEdit` for custom.
- Stroke:
  - Style `["Solid", "Dash", "Double"]`.
  - Width slider 2–400.
  - Gap slider 4–200 (double only).
  - Dash period 20–4000, duty 0.05–0.95 (dash only).
- Area:
  - Pattern `["Solid", "Hatch", "Chevron"]`.
  - Angle slider 0–180.
  - Spacing 20–1000, line width 2–80.
- Stamp:
  - Asset `OptionButton` over `PAINT_STAMP_ASSETS`.
  - Size slider 20–2000.
  - `R` / `Shift+R` rotates the pending or hovered stamp, reusing the prop
    rotation helpers.
- `Cover auto paint` checkbox: when enabled, the tool first inserts an
  asphalt-coloured pad (a `stroke`/`area` of kind `area`, pattern `solid`,
  colour a special `"asphalt"` value? No — use a separate `base_pad` kind) or
  the user is told to set the road to `manual`. For Phase 2, keep it simple:
  no base-pad primitive. The road-level `manual`/`none` mode and the existing
  `_crosswalk_base()` are the override mechanisms. Do not add a fake paint
  colour.
- `Bake paint to strokes` button lives in the **Road** tab, next to
  `Apply style`.
- Road tab `Paint` OptionButton: `["Auto", "Manual", "None"]`, applied to the
  hovered road with `set_road_paint_mode()`.

### 10.2 Input

State:

```gdscript
var paint_mode_idx := 0        # 0 stroke, 1 area, 2 stamp
var paint_color_idx := 0
var paint_hex := ""
var paint_style_idx := 0
var paint_width := 18.0
var paint_gap := 28.0
var paint_dash_period := 1560.0
var paint_dash_duty := 0.25
var paint_pattern_idx := 0
var paint_angle := 45.0
var paint_spacing := 140.0
var paint_line_width := 14.0
var paint_stamp_idx := 0
var paint_size := 320.0
var _paint_pts: Array = []
var _paint_last_click_msec := 0
var _paint_last_click_pos := Vector2.ZERO
```

`_begin_stroke()`:

- Stroke mode: click-to-draw polyline, same double-click / Enter / first-point
  close rules as a road, but no sharp flags.
- Area mode: click-to-draw polygon, same rules as building/floor outlines.
- Stamp mode: plant immediately at `_hover`; no drag.

`_end_stroke()`: no drag behavior for paint; paint only uses clicks.

`Ctrl+Z`: drop the last `_paint_pts` point.
`Esc`: clear the in-progress paint, else close the editor.
`Enter`: finish the stroke/area.
`R` / `Shift+R`: rotate the stamp ghost or the hovered stamp.

`set_editing(false)` clears `_paint_pts`.

### 10.3 Drawing

- Paint tool active: draw thin outlines for nearby paint objects so the user
  can see what exists:
  - stroke: polyline at a screen-constant width;
  - area: closed polygon outline;
  - stamp: cross + bounds rect.
- Ghost: draw the pending stroke/area/stamp at `_hover` with the current
  colour, width and pattern. For a hatch area, draw a few preview hatch lines
  (not the full shader).
- Cull with `_view_world_rect(600)`.
- The paint preview must not call the 3D builder or allocate materials per
  frame.

### 10.4 Eraser

`paint_at()` is first in `erase_at()`; no editor-specific code beyond the
hover highlight. Show `"paint"` in the status line.

## 11. Tests and verification

### 11.1 Headless probe: `paint_probe.gd`

1. Build a minimal City with one road (`paint="auto"`).
2. Add a stroke, an area and a stamp; assert indices and `paint_at()` hits.
3. Save, reload in a fresh City; assert kinds, points, widths, colors.
4. Call `bake_road_paint_to_strokes(0)`; assert the return count is > 0,
   the road mode is `manual`, and the new strokes exist.
5. Set the road back to `auto`; assert the mode round-trips through save/load.
6. Invalid entries:
   - stamp with an unknown asset → `-1`;
   - area with a bow-tie → `-1`;
   - stroke with one point → `-1`.
7. Print `PASS` / `quit(0)`.

### 11.2 Manual editor check

1. Load the shipped map, open the editor.
2. Draw a yellow double line over a road, a white arrow, and a yellow hatch
   area in a gore.
3. Set the road to `Manual`. Confirm the generated edge/lane/centre paint is
   gone and the manual paint remains.
4. Set it back to `Auto`; confirm the shader paint returns and the manual
   paint stays on top.
5. Save (F5), reload (F9), confirm all paint.
6. Place a crosswalk over manual paint; confirm the crosswalk is above it.
7. Edit a stroke; confirm the city does not rebuild the road ribbons (check
   the status/timing; the Paint node should update quickly).

### 11.3 Regression checks

- `surface_probe.gd` still passes.
- `profile_load.gd`: no new errors; paint adds only its own build time.
- `road_path_probe.gd`: 24/24 routes.
- `traffic_probe.gd`: unchanged.
- `large_city.json` diff: empty (no paint, all roads `auto`).
- FPS at a junction with 200 paint objects: no measurable regression.

## 12. Acceptance criteria

- Strokes, areas and stamps can be created, hovered, erased, saved and loaded.
- Solid, dashed and double strokes render with the chosen colour and width.
- Hatch and chevron areas render with the chosen angle/spacing/line width.
- Stamps render with the chosen asset, size, rotation and tint.
- A road set to `manual` or `none` has no shader paint; `auto` restores it.
- Bake creates editable strokes and switches the road to `manual`.
- Paint-only edits rebuild the Paint node only, not the road/sidewalk/tower
  geometry.
- Paint is clipped to roads/pavement/islands and never paints on grass.
- Crosswalks remain above manual paint; actors remain above both.

## 13. Implementation checklist

- [ ] `road_paint.gdshader`
- [ ] Paint SVG assets and import settings
- [ ] `city.gd`: paint array, validation, add/remove/at, setters
- [ ] `city.gd`: `paint_changed`, road `paint` key, `set_road_paint_mode`
- [ ] `city.gd`: `bake_road_paint_to_strokes`, offset/projection helpers
- [ ] `city.gd`: save/load, erase priority
- [ ] `road_asphalt.gdshader`: `edge_on`, `wear_on`
- [ ] `city_3d.gd`: `_road_mat` signature + call site
- [ ] `city_3d.gd`: `Paint` node, `_build_paint`, stroke/area/stamp builders
- [ ] `city_3d.gd`: surface polygon collection and clipping
- [ ] `city_3d.gd`: paint materials, stamp materials, Y stacking
- [ ] `city_3d.gd`: `paint_changed` connection, paint-only rebuild
- [ ] `map_editor.gd`: Paint tool, panel, input, ghosts, erase
- [ ] `map_editor.gd`: Road-tab paint mode + bake button
- [ ] `paint_probe.gd`
- [ ] Docs update
