# Phase 1 — Freeform pavement and raised islands

**Status: implemented (schema v9).**
Depends on: none. Read [README.md](README.md) first.

## 1. Goal

Make asphalt and raised walkable surfaces first-class editable shapes, without
changing the road graph or traffic.

At the end of this phase the editor can place:

- an arbitrary **pavement** polygon (asphalt / concrete / brick / grass /
  gravel), and
- an arbitrary raised **island** polygon (sidewalk, curb, median, plaza,
  intersection island) with a concrete / brick / grass / asphalt top and a
  vertical, sloped or flush curb.

Both are saved in the map, both survive reload, and both affect the *derived*
road finish where they overlap:

- the road's automatic edge line stops at a pavement boundary;
- the road's curb wall stops there too;
- a generated sidewalk strip is cut where pavement covers it;
- ground foliage does not grow through pavement or islands.

This phase does **not** add manual paint. The existing shader paint stays the
only paint; the new pavement is a mask source for it.

## 2. Non-goals

- No manual paint strokes, arrows, hatching or road paint modes (Phase 2).
- No curb cuts / ramps / driveways (Phase 3; Phase 1 only cuts the sidewalk
  row, leaving a flat end).
- No parking stalls or lot cars (Phase 3).
- No roundabout helper (Phase 4).
- No collision on pavement or islands. Island `solid` is stored but ignored.
- No traffic, pedestrian-route or minimap changes.
- No holes in a pavement polygon. A ring/annulus needs a ring primitive or a
  boolean split, not naive ear clipping.
- No generator changes. `generate_realistic_city.py` and `large_city.json`
  stay unchanged.

## 3. User-visible result

A user can draw a parking lot overlapping a street edge far enough to reach the
edge line and see:

- the lot as continuous asphalt;
- the street's white edge line stop at the lot mouth;
- the raised sidewalk stop at the lot mouth (no concrete strip across the
  entrance);
- no foliage sprouting on the lot.

A user can draw a triangular island in a channelization gore, choose a
brick-red top and a sloped curb, and see it raised above the asphalt with a
cast curb shadow. The island is walkable (no collider) and does not affect
traffic.

## 4. Data model

### 4.1 Top-level keys

Add two optional arrays to the map:

```json
{
  "version": 9,
  "pavements": [
    {
      "points": [[1000, 2000], [5000, 2000], [5000, 6000], [1000, 6000]],
      "material": "asphalt",
      "tint": "#9a9a9a",
      "layer": 0
    }
  ],
  "islands": [
    {
      "points": [[3000, 3000], [4200, 3000], [3600, 3900]],
      "surface": "brick",
      "color": "#a34a3f",
      "height": 26,
      "curb": "sloped",
      "solid": false
    }
  ]
}
```

Both keys are omitted from `to_dict()` when their arrays are empty. That keeps
the shipped map and ordinary user saves unchanged.

### 4.2 Pavement entry

| Key | Type | Default | Rules |
| --- | --- | --- | --- |
| `points` | array of `[x, y]` | required | 3–128 points, world px, no self-crossing, signed area ≥ `PAVEMENT_MIN_AREA`, triangulatable |
| `material` | string | `"asphalt"` | one of `PAVEMENT_MATERIALS` |
| `tint` | string | `""` | optional `#rrggbb`; empty means the material's default |
| `layer` | int | `0` | stored and clamped to `-5..5`; Phase 1 renders grade only |

`PAVEMENT_MATERIALS`: `["asphalt", "concrete", "brick", "grass", "gravel"]`.

### 4.3 Island entry

| Key | Type | Default | Rules |
| --- | --- | --- | --- |
| `points` | array of `[x, y]` | required | same polygon rules as pavement; this is the **top** outline |
| `surface` | string | `"concrete"` | `ISLAND_SURFACES` = `["concrete", "brick", "grass", "asphalt"]` |
| `color` | string | `""` | tint for brick/asphalt/concrete; empty uses the surface default |
| `height` | float | `26` | curb height in px, clamped `ISLAND_HEIGHT_MIN..MAX` |
| `curb` | string | `"vertical"` | `ISLAND_CURBS` = `["vertical", "sloped", "flush"]` |
| `solid` | bool | `false` | stored; collision is Phase 4 |

`flush` means: no curb skirt, top laid at grade (`ROAD_Y_BASE + 0.5`), for a
coloured flush area. `height` is ignored for `flush`.

### 4.4 Constants

Add in `city.gd` near the road constants:

```gdscript
const PAVEMENT_MATERIALS: Array = ["asphalt", "concrete", "brick", "grass", "gravel"]
const ISLAND_SURFACES: Array = ["concrete", "brick", "grass", "asphalt"]
const ISLAND_CURBS: Array = ["vertical", "sloped", "flush"]
const PAVEMENT_MIN_POINTS := 3
const PAVEMENT_MAX_POINTS := 128
const PAVEMENT_MIN_AREA := 5000.0 * MAP_SCALE * MAP_SCALE
const ISLAND_MIN_AREA := 3000.0 * MAP_SCALE * MAP_SCALE
const ISLAND_HEIGHT_DEFAULT := 26.0 * MAP_SCALE
const ISLAND_HEIGHT_MIN := 8.0 * MAP_SCALE
const ISLAND_HEIGHT_MAX := 90.0 * MAP_SCALE
const ISLAND_SLOPE_RUN := 60.0 * MAP_SCALE
const SURFACE_MASK_FADE := 30.0 * MAP_SCALE
```

### 4.5 Versioning

- `to_dict()["version"]` becomes `9`.
- `from_dict()` does not reject versions; missing/old keys normalize to
  defaults. A v8 save with no `pavements`/`islands` loads with empty arrays.
- Do **not** change `DEFAULT_MAP_VERSION` (currently `16`) unless the shipped
  `large_city.json` itself gains surfaces.

## 5. `city.gd` API

Add mutable state next to `roads`:

```gdscript
var pavements: Array = []
var islands: Array = []
```

Each in-memory entry uses `Vector2` points:

```gdscript
{
    "points": Array,          # Array[Vector2]
    "material": String,       # pavements
    "tint": String,
    "layer": int,
}
{
    "points": Array,          # Array[Vector2]
    "surface": String,        # islands
    "color": String,
    "height": float,
    "curb": String,
    "solid": bool,
}
```

### 5.1 Validation

```gdscript
static func clean_surface_polygon(points: Array,
        min_area: float = PAVEMENT_MIN_AREA) -> PackedVector2Array
```

- Coerce each element to `Vector2`.
- Drop consecutive duplicates within 1 px.
- Drop a closing duplicate (`first ≈ last`).
- Require `3 <= size <= PAVEMENT_MAX_POINTS`.
- Reject `absf(_signed_area(poly)) < min_area`.
- Reject when `Geometry2D.triangulate_polygon(poly).is_empty()`.
- Return the cleaned `PackedVector2Array` or an empty one on failure.

Use `min_area = ISLAND_MIN_AREA` for islands.

### 5.2 Mutators

```gdscript
func add_pavement(points: Array, material: String = "asphalt",
        tint: String = "", layer: int = 0) -> int
func add_island(points: Array, surface: String = "concrete",
        color: String = "", height: float = ISLAND_HEIGHT_DEFAULT,
        curb: String = "vertical", solid: bool = false) -> int
func remove_pavement_at(p: Vector2) -> bool
func remove_island_at(p: Vector2) -> bool
func set_pavement_material(idx: int, material: String) -> bool
func set_pavement_tint(idx: int, hex: String) -> bool
func set_island_surface(idx: int, surface: String) -> bool
func set_island_color(idx: int, hex: String) -> bool
func set_island_height(idx: int, height: float) -> bool
func set_island_curb(idx: int, curb: String) -> bool
func set_island_solid(idx: int, on: bool) -> bool
func get_pavements() -> Array
func get_islands() -> Array
func pavement_at(p: Vector2) -> int
func island_at(p: Vector2) -> int
```

- `add_*` returns `-1` on invalid polygon.
- `*_at` scans **reverse** order (later objects are on top), using
  `Geometry2D.is_point_in_polygon` and a bounds precheck.
- All mutators end with `_notify_changed()`.
- `set_island_solid()` only stores the flag in Phase 1; the renderer ignores it.

### 5.3 Save / load

`to_dict()` currently returns a literal. Change it to build `out` first:

```gdscript
var out := {"version": 9, "roads": rd, "buildings": b, "props": pr,
    "crosswalks": cw, "floors": fl,
    "_meta": {"source": "user save", "map_version": DEFAULT_MAP_VERSION}}

if not pavements.is_empty():
    out["pavements"] = _pavements_to_dict()
if not islands.is_empty():
    out["islands"] = _islands_to_dict()
return out
```

Serialization:

- points → `[[x, y], ...]`
- material/surface/tint/color/curb as strings
- height/layer as numbers
- solid as bool, written only when `true` (optional key; default false)

`from_dict()`:

1. Clear `pavements` and `islands` at the top with the other arrays.
2. After `floors`, parse `d.get("pavements", [])` and
   `d.get("islands", [])`.
3. For each entry, read points, call `clean_surface_polygon`, normalize the
   enum values, clamp height/layer, then append.
4. Do not emit a warning for a missing key.
5. The final `_notify_changed()` already rebuilds the 3D.

`_free_all_nodes()` needs no change (surfaces have no 2D nodes), but clear any
surface mask cache if one is added.

### 5.4 Erase priority

Update `erase_at()`:

```gdscript
# Phase 2 inserts paint first.
if remove_prop_at(p): return "prop"
if remove_island_at(p): return "island"
if remove_building_at(p): return "building"
if remove_floor_at(p): return "floor"
if remove_pavement_at(p): return "pavement"
if remove_crosswalk_at(p): return "crosswalk"
if remove_road_at(p): return "road"
```

Rationale: props on an island go first; a raised island is the top visible
surface; a building or floor inside a paved area should be removed before the
pavement beneath it.

### 5.5 Surface maskers cache

Add a small cache so the renderer and editor share polygon bounds:

```gdscript
var _surface_maskers: Array = []
var _surface_mask_sig := -1

func get_pavement_maskers() -> Array:
    var sig := hash(pavements)
    if sig != _surface_mask_sig:
        _surface_mask_sig = sig
        _surface_maskers.clear()
        for d in pavements:
            var poly := PackedVector2Array(d["points"])
            _surface_maskers.append({"points": poly,
                "bounds": surface_bounds(poly)})
    return _surface_maskers
```

`surface_bounds()` is a tight AABB. Do not grow it in the cache; callers grow
by their own fade.

## 6. Shared geometry helpers

Implement in `city.gd` as static functions (the headless probe uses them too):

```gdscript
static func surface_bounds(poly: PackedVector2Array) -> Rect2

static func point_in_surface(p: Vector2, poly: PackedVector2Array) -> bool

static func surface_keep(p: Vector2, maskers: Array, fade: float) -> float:
    # 0 inside a pavement, smoothstep 0..1 over `fade` px outside.
    # AABB precheck first; then point-in-polygon; then distance to edges.

static func row_hits_surfaces(p: Vector2, u: Vector2, half_w: float,
        maskers: Array) -> bool:
    # Test p, p - u*half_w, p + u*half_w.
```

`surface_keep()`:

1. For each masker, skip when `not bounds.grow(fade).has_point(p)`.
2. If `Geometry2D.is_point_in_polygon(p, poly)` return `0.0`.
3. If `fade <= 0`, continue.
4. Compute the minimum distance to the polygon edges.
5. If `< fade`, `keep = minf(keep, smoothstep(0, 1, d / fade))`.

Distance to the polygon edge can use `Geometry2D.get_closest_point_to_segment`
per edge. Pavement counts are small; if a map grows past ~64 surfaces, add a
`Vector2i` bounds grid with cell size `PAVEMENT_MASK_CELL = 4000`.

## 7. `city_3d.gd` rendering

### 7.1 Constants

```gdscript
const PAVEMENT_Y_BASE := ROAD_Y_BASE + ROAD_STACK_BUDGET + 0.6 * MAP_SCALE
const PAVEMENT_Y_STEP := 0.08 * MAP_SCALE
const PAVEMENT_STACK_MAX := 0.8 * MAP_SCALE
const ISLAND_Y_BASE := SIDEWALK_Y + 2.0 * MAP_SCALE
const ISLAND_Y_STEP := 0.3 * MAP_SCALE
const ISLAND_STACK_MAX := 2.4 * MAP_SCALE
const ISLAND_CURB_RUN := CityLayout.ISLAND_SLOPE_RUN
```

`PAVEMENT_Y_BASE` ≈ 10.6, above the whole grade road stack (2 + 8) and below
the manual paint layer (Phase 2, ~11.6) and crosswalks (~13.5).
`ISLAND_Y_BASE` ≈ 28, just above the generated sidewalk top (26).

Per-object stacking:

```gdscript
func _pavement_y(i: int) -> float
func _island_y(i: int) -> float
func _island_surface_y(i: int, d: Dictionary) -> float
```

Clamp the stack so hundreds of surfaces cannot reach the actors.
`_island_surface_y()` returns `ROAD_Y_BASE + 0.5` for a `flush` island, else
`_island_y(i)`. Use it for both the top mesh and any paint on the island.

### 7.2 Materials

Add cached builders:

```gdscript
func _pavement_mat(material: String, tint: String) -> Material
func _island_top_mat(surface: String, color: String) -> Material
func _island_curb_mat(surface: String, color: String) -> Material
```

Cache keys: `"pavement|asphalt|#9a9a9a"`, `"island|brick|#a34a3f"`, etc.

**Asphalt pavement** uses a fresh `ShaderMaterial` on
`ASPHALT_SHADER`, not a shared `_road_mat()` instance:

```gdscript
m.shader = ASPHALT_SHADER
QualitySettings.shade(m)
m.set_shader_parameter("road_width", 100000.0)
m.set_shader_parameter("lane_count", 1)
m.set_shader_parameter("center_style", 2)
m.set_shader_parameter("tire_wear", 0.0)
m.set_shader_parameter("shoulder", 0.0)
```

The shader's world-space grain makes patches blend with adjacent ribbons. If
`tint` is set, convert with `Color.html(tint).srgb_to_linear()` and write:

```gdscript
base = tint_linear
dark = tint_linear * 0.44
light = tint_linear * 1.53
```

These ratios match the shader defaults. Do not write sRGB values directly into
the linear uniforms.

**Concrete** uses `SIDEWALK_SHADER` with `show_joints = true` and tinted
`concrete_base/dark/light` (defaults `0.32 / 0.20 / 0.45`, ratios ~1.0 / 0.625 /
1.4). **Brick** uses the shared `floor_pavers.gdshader`; the tint travels as
vertex COLOR through `_flat_poly(..., col)`. **Grass** uses the existing
`grass.gdshader`. **Gravel** uses `_flat_mat(tint, 1.0)` as a cheap rough fill.

**Island curbs** use `_concrete_roof_mat()` (sidewalk shader with joints off)
for concrete/brick/grass islands, or the asphalt material for an asphalt
island. The curb should read as a concrete edge even under a brick top.

### 7.3 Build passes

Add:

```gdscript
func _build_pavements(parent: Node3D, city: Node) -> void
func _build_islands(parent: Node3D, city: Node) -> void
func _poly_skirt(parent: Node3D, poly: PackedVector2Array,
        y_top: float, y_base: float, run: float, mat: Material) -> void
```

`_build_pavements()`:

1. `var list: Array = city.get_pavements()`.
2. For each entry, `_flat_poly(parent, poly, _pavement_y(i), mat, false, col)`.
3. `col` is the tint for brick; otherwise white.
4. `cast = false`: a flat pavement should not throw a floating shadow.
5. `_report_build` / `await _build_pump()` every ~16 polygons.

`_build_islands()`:

1. `top_y = _island_surface_y(i, entry)`.
2. `_flat_poly(parent, poly, top_y, top_mat, false, col)`.
3. If `curb != "flush"`, call `_poly_skirt(...)` with:
   - `vertical`: `run = 0`, `y_base = top_y - height`;
   - `sloped`: `run = ISLAND_CURB_RUN`, `y_base = top_y - height`;
   - `flush`: no skirt, top at `ROAD_Y_BASE + 0.5` instead of `top_y`.
4. The skirt casts shadows; the top is receive-only.

`_poly_skirt()` algorithm (no boolean polygons, no holes):

- Compute `cw := Geometry2D.is_polygon_clockwise(poly)`.
- For each vertex `i`, take the previous and next edges, compute their outward
  unit normals (`n = Vector2(d.y, -d.x)` for clockwise, flipped otherwise).
- `bisector = (n_prev + n_next).normalized()`.
- `miter = run / maxf(bisector.dot(n_prev), 0.35)`, clamped to `2.5 * run`.
- `base[i] = poly[i] + bisector * miter`.
- Build two triangles per edge between `(top[i], top[j])` and
  `(base[i], base[j])`, with the outward normal tilted by
  `Vector3(bisector.x * height, run, bisector.y * height).normalized()`.
- Use `_emit_batch(mat, true, ...)`, winding corrected like `_emit_quad_batch`.
- For `run == 0`, base[i] = poly[i] and the normal is horizontal.

This handles convex islands exactly. For a reflex (concave) island, the miter
clamps and may self-overlap; document that strongly concave islands should use
a vertical curb or be split into two convex pieces. Do not use
`Geometry2D.offset_polygon` here: it returns multiple polygons and can reorder
vertices, which makes the top/bottom correspondence fragile.

### 7.4 Build order

In `_try_build()`, after `await _build_road_ribbons(geo, city)` and before
`_build_floors(geo, city)`:

```gdscript
_report_build(0.88, "Pavement")
_build_pavements(geo, city)
_report_build(0.89, "Islands")
_build_islands(geo, city)
```

Then keep `_build_floors` and the existing `_batch_flush(geo)`.

Pavement is above the road stack (10.6 vs 2–10), so it covers road paint where
it overlaps. Islands are above sidewalks. Crosswalks (built inside the ribbon
pass at ~13.5) stay above pavement but below islands. Do not move actors.

### 7.5 Road paint and curb masking

`_build_road_ribbons()` gathers:

```gdscript
var surface_maskers: Array = city.get_pavement_maskers() \
    if city.has_method("get_pavement_maskers") else []
```

Pass it to `_ribbon()` as a new final parameter:

```gdscript
func _ribbon(..., parking: float = 0.0,
        surface_maskers: Array = []) -> void
```

Inside `_ribbon()`:

- Compute `surface_reach = SURFACE_MASK_FADE + paint_hw`.
- `need_detail` becomes true when the row is near any junction **or** any
  surface masker:
  ```gdscript
  for sm in surface_maskers:
      if (sm["bounds"] as Rect2).grow(surface_reach).has_point(p):
          need_detail = true
          break
  ```
- The mask block must run when `has_junctions or not surface_maskers.is_empty()`
  (not only when there are junctions).
- Multiply the masks:
  ```gdscript
  left_keep = minf(left_keep, CityLayout.surface_keep(
      left_paint, surface_maskers, SURFACE_MASK_FADE))
  right_keep = minf(right_keep, CityLayout.surface_keep(
      right_paint, surface_maskers, SURFACE_MASK_FADE))
  center_keep = minf(center_keep, CityLayout.surface_keep(
      p, surface_maskers, SURFACE_MASK_FADE))
  lcurb = lcurb and CityLayout.surface_keep(
      p - off * asphalt_hw, surface_maskers, 0.0) > 0.5
  rcurb = rcurb and CityLayout.surface_keep(
      p + off * asphalt_hw, surface_maskers, 0.0) > 0.5
  ```
- Keep the junction masks and surface masks independent; both can clamp to 0.

This is what makes a lot entrance open the edge line. If the pavement only
touches the outer lip without reaching the paint line, nothing is masked;
the Phase 3 apron is the exact-span tool. For Phase 1, draw the lot far enough
into the roadway to cover the edge line (at least
`ROAD_SHOULDER + EDGE_INSET`, ~120 px), or use the Phase 3 apron. Covering the
paint with the higher pavement is also valid; the shader mask is what removes
the curb wall and the paint where the pavement boundary does not cover it.

### 7.6 Sidewalk masking

`_build_sidewalks()` gets a new parameter:

```gdscript
func _build_sidewalks(geo: Node3D, polys: Array, grown: Array = [],
        maskers: Array = [], corner_trims: Array = [],
        near_roads: Array = [], surface_maskers: Array = []) -> void
```

Update the call site in `_build_road_ribbons()`.

`_sidewalk_row_keep()` gets the same final parameter. After the existing road
corridor test and corner-bite test:

```gdscript
if row_keep and not surface_maskers.is_empty() \
        and CityLayout.row_hits_surfaces(p, u, hw, surface_maskers):
    row_keep = false
```

The row centre and both edges are tested. A pavement that overlaps any part of
the strip band cuts the whole 60 px row. That is the same quantization the
junction gaps already use and is acceptable for a driveway mouth; Phase 3 adds
the exact ramp.

The curb drop is built by `_flat_strip` from the same `row_keep`, so the curb
disappears with the slab. Do not add a separate curb mask here.

### 7.7 Foliage rejection

`_build_foliage()` already rejects against roads, buildings and floors. Add a
surface grid:

```gdscript
func _foliage_surface_grid() -> Dictionary
```

- Build from `_city.get_pavements()` and `_city.get_islands()`.
- Entry: `{"rect": bounds, "poly": poly}`.
- Use `FOLIAGE_BUILD_CELL` (the existing cell size).
- In `_foliage_grass_ok()`, after the floor test:
  ```gdscript
  if surface_grid.has(bkey):
      for e in surface_grid[bkey]:
          if (e["rect"] as Rect2).has_point(p) \
                  and Geometry2D.is_point_in_polygon(p, e["poly"]):
              return false
  ```

Do not use an AABB-only test: a diagonal parking lot's bounds cover most of
the surrounding lawn and would sterilize it.

### 7.8 Batching and cost

All new geometry goes through `_emit_batch()`. That already splits by material
and 24k world cell, so no new culling code is needed.

- Pavement/island tops: one bucket per material/tint; no per-object nodes.
- Curb skirts: cast = true; they share the concrete bucket.
- Do not add `_build_pump()` inside the per-edge skirt loop; yield per island.

Expected cost: tens of polygons and a few hundred skirt edges are negligible
against the road ribbon pass. A map with 500 pavement polygons should still
build in the same order of magnitude; measure with `profile_load.gd` before
shipping.

## 8. Editor

### 8.1 Tools

Extend the enum (numeric order is not save data):

```gdscript
enum Tool { ROAD, BUILDING, FLOOR, PROP, ERASER, PAVEMENT, ISLAND }
```

Add two buttons to the tool row. With seven buttons the row may be too wide for
the 292 px panel; use two `HBoxContainer` rows or shorten the labels to
`Pave` and `Isle`. Keep the existing button-group behavior.

Keyboard shortcuts: `KEY_6` → Pavement, `KEY_7` → Island. Leave `1–5` as they
are.

### 8.2 Panel

Add `_pavement_box` and `_island_box` and show only the active one in
`_refresh_tool_options()`.

Pavement box:

- Shape: `OptionButton` `["Rectangle", "Polygon"]` (same as floors).
- Material: `OptionButton` over `PAVEMENT_MATERIALS`.
- Tint: a `LineEdit` for `#rrggbb` (empty = default) plus a `ColorPickerButton`
  if it fits; the LineEdit is the minimum.
- `Undo pt` / `Finish` buttons for polygon mode.

Island box:

- Shape: `["Rectangle", "Polygon"]`.
- Surface: `OptionButton` over `ISLAND_SURFACES`.
- Colour: `LineEdit` hex + optional picker.
- Height: `HSlider` `ISLAND_HEIGHT_MIN..MAX`, step 2.
- Curb: `OptionButton` over `ISLAND_CURBS`.
- `Solid` checkbox: disabled with a tooltip "collision arrives in Phase 4"
  (or hidden until Phase 4).
- `Undo pt` / `Finish`.

Panel state variables:

```gdscript
var p_material_idx := 0
var p_tint := ""
var p_shape_idx := 0
var i_surface_idx := 0
var i_color := "#a34a3f"
var i_height := CityLayout.ISLAND_HEIGHT_DEFAULT
var i_curb_idx := 0
var _p_pts: Array = []
var _i_pts: Array = []
var _p_last_click_msec := 0
var _p_last_click_pos := Vector2.ZERO
var _i_last_click_msec := 0
var _i_last_click_pos := Vector2.ZERO
```

### 8.3 Input

Mirror the floor/building polygon flow.

`_begin_stroke()`:

- If `tool == Tool.PAVEMENT`:
  - Polygon mode: `_add_pavement_vertex(w)`.
  - Rectangle mode: start `_dragging` like a floor.
- If `tool == Tool.ISLAND`: same, with `_add_island_vertex(w)`.

`_add_pavement_vertex()` / `_add_island_vertex()`:

- If 3+ points and the click is within 24 px of the first point, finish.
- Double-click within 400 ms and 24 px finishes.
- Otherwise append and update the status line.
- `Ctrl+Z` drops the last point.
- `Esc` cancels.
- `Enter` finishes.

`_end_stroke()`:

- For a drag shorter than `MIN_DRAG`, stamp the default rectangle
  (`p_preset = Vector2(2400, 1800)` for pavement; `1600 x 1200` for an island).
- Otherwise stamp `_drag_rect()`.
- Use `city.add_pavement(...)` / `city.add_island(...)`.
- On failure, show the existing "Invalid outline" status and keep the points.
- Clear the points on success.

`set_editing(false)` must clear `_p_pts` and `_i_pts` alongside the existing
arrays.

### 8.4 Drawing

In `_draw()`:

- Draw every pavement/island whose bounds intersect `_view_world_rect(600)`.
- Pavement: translucent fill + closed outline; colour keyed to the material
  (asphalt grey, concrete light grey, brick red, grass green, gravel brown).
- Island: a darker fill, a thicker outline, and a small inward tick on each
  edge to read as raised. Do not draw a 3D preview.
- Ghost: rectangle or polygon through the cursor, same colours, pulsing alpha.
- Status/cursor: amber for pavement, cyan/white for island (avoid the existing
  road yellow and building blue).
- Eraser highlight: outline the hovered surface using `_highlight_hovered()`
  or a surface-specific branch.

Cull off-screen objects exactly like roads/floors. Do not iterate every point
of every surface outside the view.

### 8.5 Eraser

`_apply_erase()` already calls `city.erase_at()`. No new editor code is needed
beyond the highlight. Confirm the status message returns `"pavement"` /
`"island"` and is shown.

## 9. Rebuild and performance

- Every mutator calls `_notify_changed()`; `City3D.request_rebuild()` runs the
  full passes. That is acceptable in Phase 1 because the editor commits on
  stroke finish, not during drawing.
- Do not add a new signal in Phase 1. Phase 2 adds `paint_changed`.
- The surface mask cache invalidates on `hash(pavements)`. Island edits do not
  change road paint masks, but they still trigger a full rebuild for visuals.
- Keep `_road_frame` road-only. Pavement/islands must not enter junction,
  crosswalk, median, parking or routing calculations.

## 10. Edge cases

- **Pavement over a sidewalk:** the sidewalk rows are cut. If the pavement only
  overlaps the outer edge, a 60 px row is still cut; that is intentional.
- **Pavement over a road:** the pavement covers the road paint because it is
  higher. The mask removes the auto paint under it. Do not also build a curb.
- **Two pavements overlap:** later entries are higher by `PAVEMENT_Y_STEP`.
  Both use world-space grain, so the seam is invisible.
- **Island over a sidewalk:** the island top is 2 px higher and wins. The
  generated sidewalk stays beneath it; do not boolean them in Phase 1.
- **Concave island + sloped curb:** the miter clamp can fold. Document; prefer
  vertical curb or split the shape.
- **Less than 3 points / zero area:** rejected; keep the editor points so the
  user can fix them.
- **Coincident points:** cleaned; a polygon with fewer than 3 distinct points is
  rejected.
- **Map editor off-screen:** all new loops must use the view rect; the shipped
  island has thousands of existing outlines and the editor is already
  draw-command bound.
- **Old save:** no arrays; load empty; no backup or version gate.
- **Shipped map:** no arrays; `to_dict()` omits them; the JSON stays
  byte-comparable.

## 11. Tests and verification

### 11.1 Headless probe: `surface_probe.gd`

Add a small probe next to `profile_load.gd`:

1. Create a `City` node with `autoload_default = false` and a minimal
   `from_dict` (one straight road, one floor).
2. `add_pavement` a 3000 x 2000 rect; assert index 0 and
   `pavement_at(center) == 0`.
3. `add_island` a triangle; assert index 0 and `island_at(center) == 0`.
4. Feed a self-crossing bow-tie to `add_pavement`; assert `-1`.
5. `surface_keep`:
   - center of the rect → `0.0`;
   - 500 px away → `1.0`;
   - just outside the edge → `0 < keep < 1`.
6. `save_map("user://surface_probe.json")`, create a fresh `City`, load it,
   assert both arrays and point counts match.
7. `erase_at` inside the island returns `"island"`; after removal, inside the
   pavement returns `"pavement"`.
8. Print `PASS` and `quit(0)`; `quit(1)` on any failure.

Run:

```bat
Godot_v4.7.2-stable_win64.exe --headless --path . --script res://surface_probe.gd
```

### 11.2 Manual editor check

1. Load the shipped map, open the editor (`E`).
2. Draw a rectangular asphalt lot across an urban curb. Confirm:
   - the lot covers the shoulder;
   - the white edge line stops at the lot;
   - the sidewalk and its curb line stop at the lot;
   - no foliage appears on the lot.
3. Draw a triangular island in a junction gore, surface `brick`, colour
   `#a34a3f`, curb `sloped`. Confirm it sits above the asphalt with a visible
   skirt, is walkable, and does not change traffic.
4. Try `vertical` and `flush` curbs.
5. Save with F5, reload with F9, confirm both shapes and their attributes.
6. Press `E` to exit; confirm the editor overlay is gone and the player can
   walk over the island.

### 11.3 Regression checks

- `profile_load.gd` on the shipped map: no new errors, total time within ~5%
  of the pre-phase baseline.
- `road_path_probe.gd`: 24/24 routes; surfaces must not affect routing.
- `traffic_probe.gd`: unchanged.
- `large_city.json` diff: empty.
- FPS at a busy junction: no measurable change (static batches only).

## 12. Acceptance criteria

- Pavement and island polygons can be drawn, selected by hover, erased, saved
  and reloaded.
- A pavement that overlaps a road opens its edge paint and curb at the overlap.
- A pavement that overlaps a generated sidewalk cuts that row.
- Islands render with concrete / brick / grass / asphalt tops, tinted, and with
  vertical / sloped / flush curbs.
- Islands are walkable by default; `solid` has no effect.
- Foliage never spawns inside a pavement or island.
- The shipped map loads unchanged; old saves load with empty arrays.
- No new per-frame cost outside the existing batched draws.

## 13. Implementation checklist

- [x] `city.gd`: constants, arrays, validation, add/remove/set/get, masker cache
- [x] `city.gd`: `surface_bounds`, `point_in_surface`, `surface_keep`,
      `row_hits_surfaces`
- [x] `city.gd`: `to_dict` / `from_dict`, version 9, erase priority
- [x] `city_3d.gd`: Y constants, material builders, `_build_pavements`,
      `_build_islands`, `_poly_skirt`
- [x] `city_3d.gd`: `_ribbon` surface masks, `_build_road_ribbons` masker pass
- [x] `city_3d.gd`: `_build_sidewalks` / `_sidewalk_row_keep` surface masks
- [x] `city_3d.gd`: foliage surface grid
- [x] `city_3d.gd`: `_try_build` ordering
- [x] `map_editor.gd`: tools, panel, state, input, draw, undo/cancel
- [x] `surface_probe.gd`
- [x] Docs: `architecture-roads.md`, `architecture-ui-tools.md`,
      `data-persistence.md`, `file-map.md`, `AGENTS.md`, `changelog.md`
