# Phase 3 — Aprons, curb cuts and parking lots

**Status: proposed, not implemented.**
Depends on: Phases 1–2. Read [README.md](README.md),
[PHASE_1.md](PHASE_1.md) and [PHASE_2.md](PHASE_2.md) first.

## 1. Goal

Connect freeform pavement to the road network and make parking lots behave like
parking lots.

Two new objects:

- **apron** — an exact span on one side of a road where the generated sidewalk,
  curb, inset curb line and autopaint edge line are removed, optionally replaced
  by a concrete ramp. This is the driveway / lot entrance.
- **parking area** — one or more rows of stalls on a pavement polygon, with
  derived stall paint and derived parked-car slots that reuse the existing
  parked-car blocker / dent / knock system.

At the end of this phase a user can draw a lot, cut a proper entrance, add two
rows of stalls, and see cars parked in them, all without touching the road
graph.

## 2. Non-goals

- No new traffic routes through the lot. AI cars stay on roads.
- No lot entry/exit AI, no drive-through, no valet behaviour.
- No angled-parking traffic simulation; stall cars are static until knocked.
- No automatic stall detection from a painted line; rows are explicit.
- No roundabout helper or solid islands (Phase 4).
- No lane-width tapers (Phase 4; Phase 3 ramps are curb ramps, not lane tapers).

## 3. User-visible result

- A parking lot meets the street through a clean apron: no raised sidewalk
  across the entrance, no curb wall, no white edge line through the mouth, and
  a concrete ramp down to the roadway.
- A parking area row with 12 stalls paints 12 stall separators and spawns a
  deterministic row of parked cars. The cars can be shot, dented, rammed and
  knocked loose exactly like curb-parked cars.
- The lot and its rows survive save/load.

## 4. Data model

### 4.1 Apron entry

```json
{
  "aprons": [
    {
      "road": 12,
      "side": "right",
      "from_s": 4200,
      "to_s": 5400,
      "ramp": true
    }
  ]
}
```

| Key | Type | Default | Rules |
| --- | --- | --- | --- |
| `road` | int | required | valid road index at add time; re-resolve/clamp on load |
| `side` | string | `"right"` | `"left"` or `"right"` |
| `from_s` | float | required | arclength along the road's cleaned centerline, px |
| `to_s` | float | required | arclength; order-normalized so `from_s < to_s` |
| `ramp` | bool | `true` | build a concrete ramp down to the roadway |

`APRON_MIN_LEN := 300.0 * MAP_SCALE`. Clamp the span to the road's sampled
length; reject spans shorter than the minimum after clamping.

Side convention matches the renderer:

- `"left"` = the `-u` side (the `_build_sidewalks` `off_l` side);
- `"right"` = the `+u` side (`off_r`).

### 4.2 Parking area entry

```json
{
  "parking_areas": [
    {
      "points": [[10000, 8000], [16000, 8000], [16000, 12000], [10000, 12000]],
      "paint": true,
      "cars": true,
      "rows": [
        {
          "from": [10400, 8600],
          "to": [15600, 8600],
          "stalls": 12,
          "depth": 550,
          "angle": 0,
          "side": "left"
        }
      ]
    }
  ]
}
```

| Key | Type | Default | Rules |
| --- | --- | --- | --- |
| `points` | `[x, y]` array | `[]` | optional lot outline; if present, must be a valid polygon |
| `paint` | bool | `true` | emit derived stall paint |
| `cars` | bool | `true` | emit derived parked-car spots |
| `rows` | array | required | 1–64 rows |

Row:

| Key | Type | Default | Rules |
| --- | --- | --- | --- |
| `from` | `[x, y]` | required | baseline start |
| `to` | `[x, y]` | required | baseline end, `distance > 100` |
| `stalls` | int | `8` | 1–200 |
| `depth` | float | `550` | 180–1200 px |
| `angle` | float | `0` | degrees from the row's perpendicular; `0` = 90° stalls, `90` = parallel |
| `side` | string | `"left"` | which side of the baseline the stalls occupy |

Angle convention:

- `dir = (to - from).normalized()`;
- `normal = Vector2(-dir.y, dir.x) * side_sign`;
- `yaw = atan2(normal.y, normal.x) + deg_to_rad(angle)`;
- the stall centre is `baseline_point + normal * depth * 0.5`.

This means `angle = 0` makes the car nose point along the row's normal
(perpendicular parking); `angle = 90` makes it parallel to the baseline. The
car art uses the same `yaw` convention as `_parked_xform()`.

### 4.3 Constants

```gdscript
const APRON_MIN_LEN := 300.0 * MAP_SCALE
const APRON_SPAN_SNAP := 60.0 * MAP_SCALE
const PARKING_STALL_MIN := 1
const PARKING_STALL_MAX := 200
const PARKING_DEPTH_MIN := 180.0 * MAP_SCALE
const PARKING_DEPTH_MAX := 1200.0 * MAP_SCALE
const PARKING_ANGLE_MIN := -90.0
const PARKING_ANGLE_MAX := 90.0
const PARKING_LOT_EMPTY_CHANCE := 0.08
const PARKING_LOT_MAX_SPOTS := 1200
const PARKING_STALL_LINE_W := 14.0 * MAP_SCALE
```

### 4.4 Versioning

Both keys are optional and omitted when empty. Schema stays `version: 9`.
`DEFAULT_MAP_VERSION` changes only if the shipped map gains aprons or parking
areas.

## 5. `city.gd` API

Add:

```gdscript
var aprons: Array = []
var parking_areas: Array = []

func add_apron(road_idx: int, side: String, from_s: float,
        to_s: float, ramp: bool = true) -> int
func remove_apron_at(p: Vector2) -> bool
func apron_at(p: Vector2) -> int
func get_aprons() -> Array
func aprons_for_road(road_idx: int) -> Array

func add_parking_area(points: Array, rows: Array,
        paint: bool = true, cars: bool = true) -> int
func remove_parking_area_at(p: Vector2) -> bool
func parking_area_at(p: Vector2) -> int
func get_parking_areas() -> Array
func get_lot_stall_strokes() -> Array

func nearest_road_station(p: Vector2) -> Dictionary
```

### 5.1 Apron validation

`add_apron()`:

1. Validate `road_idx`; get `pd` from `get_road_frame()["polys"][road_idx]`.
2. `side` must be `"left"` or `"right"`.
3. `lo = minf(from_s, to_s)`, `hi = maxf(from_s, to_s)`.
4. Clamp to `0..total` where `total` is the last `cum` value (or the summed
   sampled length).
5. Require `hi - lo >= APRON_MIN_LEN`; return `-1` otherwise.
6. Reject an apron that overlaps an existing apron on the same road/side; merge
   them instead if the overlap is large, or return `-1` and let the editor
   nudge. Prefer merging contiguous spans within `APRON_SPAN_SNAP`.
7. Append `{"road": road_idx, "side": side, "from_s": lo, "to_s": hi,
   "ramp": ramp}`.
8. `_notify_changed()`.

`aprons_for_road()` returns the sorted spans for the render pass; do not scan
the whole array per row.

`nearest_road_station(p)`:

- Use `get_road_polylines_cached()` (already used by the editor).
- Prefer the same cleaned path the ribbon builds, not the raw sampled points:
  add `City.road_cpath(pd)`, which mirrors `_build_road_ribbons()`'s
  `clean_road_path(pts, width, fringe)` call, where
  `fringe = maxf(0, sidewalk_w * SIDEWALK_WIDEN + SIDEWALK_GAP) +
  ROAD_SHOULDER` when the road has a sidewalk (else `0`). Apron arclengths
  must match the `rows` the renderer masks; a raw-`pts` station drifts on
  curves.
- For each road whose bounds contain `p` grown by width, call
  `_project_road(p, pts)`.
- Return `{road, s, side, dist, point, tangent, total}`.
- `side` is `"left"` when `(p - point).dot(Vector2(-t.y, t.x)) < 0`, else
  `"right"`. Keep this consistent with the renderer's `-u` / `+u`.

### 5.2 Parking area validation

`add_parking_area()`:

- `points`: optional; if present, clean with
  `CityLayout.clean_surface_polygon(points, 2000.0)`. An empty array is allowed
  (a row-only area).
- `rows`: 1–64. For each row:
  - coerce `from`/`to` to `Vector2`, require `distance > 100`;
  - clamp `stalls`, `depth`, `angle`, normalize `side`;
  - require the row's stall band to be inside the `points` polygon when a
    polygon is given. Test the four corners of the band
    (`from`/`to` ± `normal * depth`) with `Geometry2D.is_point_in_polygon`.
    Reject with `-1` if a row leaves the lot.
- `paint`/`cars` bools.
- Append, `_notify_changed()`.

`parking_area_at(p)`:

- reverse order;
- if `points` present, test the polygon;
- otherwise test distance to each row baseline ≤ `depth + 80`.

### 5.3 Save / load

- `to_dict()` adds `aprons` / `parking_areas` only when non-empty.
- Aprons serialize `road`, `side`, `from_s`, `to_s`, `ramp` (omit `ramp` when
  true to save space, or write it always; be consistent).
- Parking areas serialize `points`, `rows`, `paint`, `cars`; omit defaults.
- `from_dict()`:
  - clear both arrays at the top;
  - load after roads so apron road indices can be validated;
  - clamp apron spans to the current road length; drop entries whose road no
    longer exists;
  - validate parking rows; drop invalid ones rather than failing the whole map;
  - final `_notify_changed()` rebuilds the 3D and the parking spots.

### 5.4 Erase priority

```gdscript
if remove_paint_at(p): return "paint"
if remove_prop_at(p): return "prop"
if remove_island_at(p): return "island"
if remove_parking_area_at(p): return "parking"
if remove_building_at(p): return "building"
if remove_floor_at(p): return "floor"
if remove_pavement_at(p): return "pavement"
if remove_apron_at(p): return "apron"
if remove_crosswalk_at(p): return "crosswalk"
if remove_road_at(p): return "road"
```

An apron is narrow and sits at the curb; test it after the broad surfaces so a
click inside the lot still removes the lot.

`remove_road_at()` must keep apron road indices honest: drop every apron whose
`road` is the removed index, and decrement `road` by one for every apron with a
larger index. Do the same in any future reorder/delete path. Parking areas do
not reference road indices, so they are unaffected.

### 5.5 Parking spot signature

`get_parking_spots()` currently compares `_parking_sig` to `_road_sig`.
Introduce:

```gdscript
func _layout_parking_sig() -> int:
    return hash(roads) ^ hash(crosswalks) ^ hash(parking_areas)
```

Set `_parking_sig = _layout_parking_sig()` after rebuilding. This makes a
parking-area edit rebuild the spots, while a paint-only edit does not.

## 6. Apron rendering

### 6.1 Road edge and curb masks

`_build_road_ribbons()` builds `aprons_by_road`:

```gdscript
var aprons_by_road: Array = []
aprons_by_road.resize(polys.size())
for a in city.get_aprons():
    var ri := int(a["road"])
    if ri >= 0 and ri < aprons_by_road.size():
        (aprons_by_road[ri] as Array).append(a)
```

Pass `aprons_by_road[i]` to `_ribbon()` as a new final parameter
`aprons: Array = []`.

In the `_ribbon()` row loop, `along` is the row arclength:

```gdscript
var ap_l := _apron_covers(aprons, along, -1)
var ap_r := _apron_covers(aprons, along, 1)
```

`_apron_covers(aprons, along, side_sign)` returns true when an apron's
`side` matches the sign and `from_s <= along <= to_s`.

When covered:

- `left_keep = 0.0` / `right_keep = 0.0` (kills the edge line);
- `lcurb = false` / `rcurb = false` (kills the curb wall);
- do **not** kill the centre line. A driveway does not open the road centre.

The masks are per-row, so the cut follows the 60 px sampling. Blend the last
row with a 1-row ramp if the cut looks too abrupt at the edge; do not add a
second arclength test.

### 6.2 Sidewalk rows and curb line

`_build_sidewalks()` receives `aprons: Array` for the current road (add a
parameter or pass `aprons_by_road`). After building `keep` with
`_sidewalk_row_keep()`:

```gdscript
_apply_apron_rows(keep, rows, aprons, side_sign)
```

`_apply_apron_rows()` sets `keep[ri] = false` for rows whose `along` lies in an
apron span on that side. Because `_flat_strip` builds the slab, the inset curb
line, and the curb drop from the same keep array, all three stop together.

Do not test the apron only at the row centre; a row is 60 px long and the span
ends can fall inside a row. Use the row's `along` and, when the apron edge is
within one sample of the row, include that row. A simple `along` test is
acceptable; the editor shows the quantized span.

### 6.3 Ramp geometry

Add a static wrapper in `city.gd` (the existing `_point_at_road_s` is an
instance method):

```gdscript
static func point_at_road_s(pts: PackedVector2Array, s: float) -> Dictionary
        # {point, tangent}; have _point_at_road_s() delegate to it
```

Add:

```gdscript
func _build_apron_ramps(parent: Node3D, polys: Array,
        aprons_by_road: Array) -> void
func _surface_y_at(p: Vector2) -> float
```

For each apron with `ramp == true`:

1. Get `pd = polys[road]`, `cpath`, `hw = width/2 + ROAD_SHOULDER`,
   `sw = sidewalk_w * SIDEWALK_WIDEN`, `side_sign = -1` for left, `+1` for
   right. Skip when the road has no sidewalk on that side.
2. `a = CityLayout.point_at_road_s(cpath, from_s)`,
   `b = CityLayout.point_at_road_s(cpath, to_s)`.
3. `na = Vector2(-a.tangent.y, a.tangent.x) * side_sign`,
   `nb` likewise.
4. The sidewalk band is `hw + SIDEWALK_GAP` (inner) to
   `hw + SIDEWALK_GAP + sw` (outer). The ramp replaces the cut band:
   - outer top at A: `a.point + na * (hw + SIDEWALK_GAP + sw)`,
     `y = _surface_y_at(outer_A)`;
   - outer top at B: `b.point + nb * (hw + SIDEWALK_GAP + sw)`,
     `y = _surface_y_at(outer_B)`;
   - inner bottom at A: `a.point + na * hw`, `y = road_top`;
   - inner bottom at B: `b.point + nb * hw`, `y = road_top`.
   `road_top = _road_y(road, polys.size(), layer) + 0.5`.
5. `_surface_y_at()` returns the top of the pavement/island polygon containing
   the point, else `PAVEMENT_Y_BASE`. A driveway into an asphalt lot therefore
   rises from the road to the lot surface, not to the sidewalk top.
6. Emit the sloped quad with concrete material (`_concrete_roof_mat()`), cast
   false. Normal = cross product of the two edges, flipped toward +Y.
7. Cheek walls: at A and B, emit a vertical quad across the sidewalk band from
   `SIDEWALK_Y` down to the ramp surface (or `road_top` when `ramp=false`).
   Use concrete, cast true. This seals the cut sidewalk ends and reads as a
   dropped curb.
8. If `ramp == false`, skip the sloped quad but still build the two cheek walls
   and leave the lot pavement to meet the road at grade.

If the road is on a bridge / non-zero OSM layer, cut the sidewalk and curb but
skip the ramp: there is no grade lot to ramp to. If the road has no sidewalk on
that side (`sidewalk == "none"`, or the wrong single side), skip the ramp too.
The apron still cuts the edge paint and curb.

Do not build a ramp over a crosswalk; if the span contains a zebra, the zebra
wins (it is at a higher Y) and the ramp will look odd. The editor should warn
when an apron overlaps a manual or auto zebra within `CROSSWALK_SUPPRESS_DIST`.

### 6.4 Build order

Call `_build_apron_ramps()` after `_build_sidewalks()` and before
`_build_crosswalks_cached()` inside `_build_road_ribbons()`. The sidewalk rows
are already cut; the ramp replaces the cut band. Crosswalks stay above it.

## 7. Parking-area rendering and cars

### 7.1 Derived stall spots

Add:

```gdscript
static func build_lot_spots(areas: Array) -> Array
```

For each area, if `cars == false`, skip. For each row:

1. `a = Vector2(from)`, `b = Vector2(to)`, `dir = (b - a).normalized()`,
   `len = a.distance_to(b)`.
2. `side_sign = -1` for `"left"`, `+1` for `"right"`.
3. `normal = Vector2(-dir.y, dir.x) * side_sign`.
4. For `i in range(stalls)`:
   - `t = (i + 0.5) / stalls`;
   - `base = a.lerp(b, t)`;
   - `pos = base + normal * depth * 0.5`;
   - `yaw = atan2(normal.y, normal.x) + deg_to_rad(angle)`;
   - occupancy hash: if `_parking_rand(area_idx + 701, row_idx + 37,
     i + 11) < PARKING_LOT_EMPTY_CHANCE`, skip;
   - `tint = int(_parking_rand(area_idx + 13, row_idx + 29, i + 7) * 6) % 6`;
   - `out.append({"pos": pos, "yaw": yaw, "tint": tint,
     "lot": area_idx})`.
5. Stop at `PARKING_LOT_MAX_SPOTS` total; log a warning in the editor when a
   map exceeds the cap.

`get_parking_spots()` appends this list after the road-derived list. The rest
of the parked-car pipeline is unchanged:

- `_sync_parking_bodies()` creates the static blocker per spot;
- `city_3d.gd._build_parked_cars()` batches the visuals by tint;
- `knock_parked_car()`, `dent_parked_car()`, `steal_parked_car()` and the
  loose-car cap work by index and do not need a `road` field.

Do not create a second parked-car system.

### 7.2 Derived stall paint

Add:

```gdscript
func get_lot_stall_strokes() -> Array
```

For each area with `paint == true`, each row:

- For `i in 0..stalls` (inclusive), a short stroke from the baseline point
  `a.lerp(b, i/stalls)` to `base + normal * depth`, width
  `PARKING_STALL_LINE_W`, solid white.
- A front line from `a + normal*depth` to `b + normal*depth`, same width.
- Optionally a centre arrow per few stalls; leave that to manual paint.

These strokes are **derived**, not saved. `_build_paint()` prepends them to the
saved paint list so the user's arrows and hatching draw above them. If the user
wants to edit a stall line, they can bake the derived strokes into the `paint`
array (Phase 2 `add_paint` loop) and set `paint = false`.

### 7.3 Paint clipping

The stall strokes are clipped like any manual stroke, so they only appear on
the lot pavement. Because they are generated from the row, they follow a row
edit without extra work.

### 7.4 Rebuild

- Apron edits change the road ribbon/sidewalk, so they are full
  `map_changed` edits.
- Parking area edits change the parked spots and the derived paint, so they are
  also full `map_changed` edits. The existing `map_changed` -> `request_rebuild`
  path handles them; do not add a narrow signal.
- A paint-only edit still uses `paint_changed` and does not rebuild cars.

## 8. Editor

### 8.1 Tools

Add:

```gdscript
enum Tool { ROAD, BUILDING, FLOOR, PROP, ERASER, PAVEMENT, ISLAND,
    PAINT, APRON, PARKING }
```

Shortcuts: Phase 1 uses `6`/`7`; Phase 2 uses `8`; Phase 3 uses `9` (apron)
and `0` (parking).

The tool row may need a second row by now. Keep the buttons compact:
`Road | Build | Floor | Prop | Erase` and
`Pave | Isle | Paint | Apron | Park`.

### 8.2 Apron panel

- `Side`: read-only label showing the side picked by the first click.
- `Ramp`: checkbox, default true.
- `Span`: label showing `from_s..to_s` and length.
- `Clear`: button to discard the pending first click.

Input:

1. First click on a road: `station = city.nearest_road_station(_hover)`.
   Store `{road, s, side}`. If no road within `width + 300`, say "hover a road
   edge".
2. Second click on the same road: `station2`. Use `station.s` and `station2.s`
   as the span; keep the first side. If the second click is on the other side,
   reject with "stay on the same curb".
3. Ctrl+Z / Esc cancels the pending span.
4. Call `city.add_apron(road, side, from_s, to_s, ramp)`.

Draw:

- A thick highlight band along the road edge between the two arclengths, on the
  chosen side.
- End ticks perpendicular to the road.
- A small arrow pointing into the lot if `ramp`.
- A status line with the span length in px.

### 8.3 Parking panel

- `Stalls`: slider 1–200.
- `Depth`: slider 180–1200.
- `Angle`: slider -90..90.
- `Side`: OptionButton left/right.
- `Paint stalls`: checkbox.
- `Spawn cars`: checkbox.
- `Row`: after the first drag, show the row length and pitch.

Input:

- Drag a baseline across the lot (like a floor rectangle, but only the line
  matters). On release, use the drag start/end as `from`/`to`.
- If the drag is shorter than `MIN_DRAG`, reject with "drag a row baseline".
- Call `city.add_parking_area([], [row], paint, cars)`.
- To add a second row, drag again. The area's optional polygon is left empty
  for editor-created single rows; the pavement itself is the visual lot.
- Optionally support a rectangle mode: drag a rectangle, then split it into
  `floor(width / stall_width)` stalls. Keep that as a convenience, not a
  requirement.

Draw:

- The baseline in amber.
- Each stall line and the front line as thin white previews.
- Stall centre arrows (small ticks) showing the parking angle.
- The row's depth band as a translucent fill.

### 8.4 Eraser

`apron_at()`:

- Find the nearest road station within `width + 200`;
- test the arclength against every apron span on that road/side; return the
  index.

`parking_area_at()`:

- polygon test, or distance to a row baseline ≤ depth.

Add both to `erase_at()` as described in 5.4. Highlight the apron span or the
row band in the editor.

## 9. Tests and verification

### 9.1 Headless probe: `lot_probe.gd`

1. Build a minimal City with one straight road (width 1500, sidewalk both).
2. `add_apron(0, "right", 1000, 1800, true)`; assert index 0,
   `aprons_for_road(0).size() == 1`, and the span is clamped.
3. Add a parking area with one 3000 px row and `stalls=10`:
   - assert `build_lot_spots([area]).size()` is 8–10 (empty chance);
   - assert every spot lies within `depth` of the baseline;
   - assert `get_parking_spots()` includes the lot spots.
4. Save, reload, assert the apron and parking area round-trip and the spot
   count is stable (deterministic hash).
5. `erase_at` inside the lot returns `"parking"`; inside the pavement returns
   `"pavement"`; on the apron returns `"apron"`.
6. Invalid rows:
   - `stalls=0` → `-1`;
   - a row whose band leaves the `points` polygon → `-1`;
   - an apron shorter than `APRON_MIN_LEN` → `-1`.
7. Print `PASS` / `quit(0)`.

### 9.2 Manual editor check

1. Draw a lot and a pavement entrance that overlaps the sidewalk.
2. Add an apron on the same span. Confirm:
   - the sidewalk is gone over the exact span;
   - the inset curb line is gone;
   - the white edge line is gone;
   - the asphalt curb wall is gone;
   - a concrete ramp slopes from the sidewalk height to the road.
3. Add a parking row along the lot; confirm the stall lines and cars.
4. Shoot a lot car, then ram it; confirm it dents and converts to a loose
   `parked_car.gd` body like a curb car.
5. Save/reload; confirm the lot, apron, row and car slots are identical.
6. Remove the apron; confirm the sidewalk and edge line return (full rebuild).

### 9.3 Regression checks

- `surface_probe.gd`, `paint_probe.gd` still pass.
- `profile_load.gd` no errors.
- `traffic_probe.gd` unchanged.
- `road_path_probe.gd` 24/24.
- A lot with 200 cars does not exceed the existing parked-car caps or cause a
  noticeable frame drop.

## 10. Acceptance criteria

- An apron removes the sidewalk, curb, curb line and edge paint over exactly
  its span, on one side only.
- An apron with `ramp=true` builds a visible concrete ramp down to the roadway.
- Parking rows produce deterministic stall paint and parked cars.
- Lot cars use the existing blocker/dent/knock/dynamic path.
- Saving and loading preserves aprons, rows, stall paint and car slots.
- Removing an apron restores the generated sidewalk and edge line on the next
  rebuild.
- The shipped map still loads unchanged.

## 11. Implementation checklist

- [ ] `city.gd`: `aprons`, `parking_areas`, constants
- [ ] `city.gd`: add/remove/at/get, `nearest_road_station`,
      `point_at_road_s`, `road_cpath`
- [ ] `city.gd`: validation, save/load, erase priority
- [ ] `city.gd`: `build_lot_spots`, `get_parking_spots` merge,
      `_layout_parking_sig`
- [ ] `city.gd`: `get_lot_stall_strokes`
- [ ] `city_3d.gd`: `aprons_by_road`, `_ribbon` apron masks
- [ ] `city_3d.gd`: `_build_sidewalks` apron row gap
- [ ] `city_3d.gd`: `_build_apron_ramps`
- [ ] `city_3d.gd`: `_build_paint` derived stall strokes
- [ ] `map_editor.gd`: Apron and Parking tools, panels, input, draw, erase
- [ ] `lot_probe.gd`
- [ ] Docs update
