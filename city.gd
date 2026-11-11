extends Node2D
## City layout + invisible 2D collision.
## All visuals live in city_3d.gd as genuine 3D meshes (real sun shadows).
## This node draws nothing so the 3D world shows through; it only owns
## the street grid math and spawns StaticBody2D footprints (building.gd)
## that the 2D player collides with. Footprints match the 3D boxes 1:1.
##
## Map-editor support: curve roads, buildings and props are all mutable
## at runtime. Every mutating method
## ends with _notify_changed(), which city_3d.gd listens to in order to
## rebuild the 3D meshes. Layouts persist as JSON via save_map/load_map.

signal map_changed

const EXT = 168000.0 # water half-extent (3D ocean plane, 4x ground upscale)
const EDGE = 152000.0 # city outer edge (blocks clamp here, 4x ground upscale)
const ISLAND_MARGIN := 0.0 # gameplay inset from the waterline; 0 = feet can touch the surf
const BEACH_WIDTH := 6400.0 # sand ring width outward from the grass edge (4x ground upscale)
const ROAD_W = 1520.0 # wide avenues so the player (~40px) reads as small
const ROAD_X = [-4800.0, 4800.0]
const ROAD_Y = [-4800.0, 4800.0]
const PLAZA_R = 1320.0 # open spawn plaza in the middle block

const SAVE_PATH := "user://von_city_map.json"
# Shipped OSM import (Detroit): boot map when no user save exists yet,
# e.g. first run or the web export (fresh browser profile = empty user://).
const DEFAULT_MAP_PATH := "res://detroit_downtown.json"

const ROOFS = [
	Color(0.58, 0.59, 0.62), # concrete gray
	Color(0.66, 0.52, 0.42), # brick tan
	Color(0.5, 0.57, 0.62), # blue gray
	Color(0.6, 0.58, 0.5), # sand
	Color(0.52, 0.55, 0.5), # sage
]

const BuildingScript := preload("res://building.gd")
const PropScript := preload("res://prop.gd")

# Slice stack for the palm tree object (id="palmtree" in ObjectEditor.sprite3).
# Mirrors res://assets/objects/palmtree.txt line-for-line: bottom->top costume
# keys stamped by the `render` custom block (3x pt-1 trunk base, 6x pt-1a
# trunk, pt-2 crown transition, pt-3/pt-4/pt-5 fronds).
const PALM_SLICES: Array = [
	"pt-1", "pt-1", "pt-1",
	"pt-1a", "pt-1a", "pt-1a", "pt-1a", "pt-1a", "pt-1a",
	"pt-2",
	"pt-3", "pt-3", "pt-4", "pt-3", "pt-4", "pt-5",
]
const PALM_RADIUS := 35.0 # trunk collision radius; matches pt-1 base width
# Slice stack for the avenue lamp (id="avenuelamp").
# Mirrors res://assets/objects/avenuelamp.txt bottom->top (17x st-1 pole,
# 2x st-3 + st-2 lamp head). Blank lines in the txt are separators, not slices.
const LAMP_SLICES: Array = [
	"st-1", "st-1", "st-1", "st-1", "st-1",
	"st-1", "st-1", "st-1", "st-1", "st-1",
	"st-1", "st-1", "st-1", "st-1", "st-1",
	"st-1", "st-1",
	"st-3", "st-3", "st-2",
]
const LAMP_RADIUS := 25.0 # pole collision radius; scales with st-1 base width
const STOP_SLICES: Array = ["stopFront", "stopBack"] # vertical sign faces
const STOP_RADIUS := 20.0 # pole footprint; grab radius stays generous
# 2D movement footprint for the sign: the panel reads ~213px wide
# (= city_3d.gd STOP_SCALE x 53.3px svg) so the rect covers the visible
# face, not just the pole. Rotates with the prop yaw (see prop.gd).
const STOP_FOOT := Vector2(220.0, 36.0)

# Registered prop types for the map editor palette.
# Each entry: { name, slices, radius }. Add new slice-sets here and drop
# matching svgs in res://assets/objects/ + textures in city_3d.gd PALM_TEX.
# "stopsign" renders as a vertical double-faced plane in city_3d.gd
# (stopFront.svg / stopBack.svg, pole included) instead of a flat stack.
const PROP_TYPES := {
	"palmtree": {"slices": PALM_SLICES, "radius": PALM_RADIUS},
	"avenuelamp": {"slices": LAMP_SLICES, "radius": LAMP_RADIUS},
	"stopsign": {"slices": STOP_SLICES, "radius": STOP_RADIUS, "foot": STOP_FOOT},
}
# Every slice key the layer editor can stamp. Must stay in sync with
# city_3d.gd PALM_TEX / STOP_TEX (plus matching svg files on disk).
const PROP_SLICE_KEYS: Array = [
	"pt-1", "pt-1a", "pt-2", "pt-3", "pt-4", "pt-5",
	"st-1", "st-2", "st-3",
	"stopFront", "stopBack",
]

# Mutable copy of PROP_TYPES edited by the prop previewer (map_editor.gd).
# {id: {"slices": Array, "radius": float, "foot": Vector2}}.
# add_prop() plants from here so tweaked defaults affect new placements.
# Reset by _init_prop_defs() / reset_prop_def().
var prop_defs: Dictionary = {}

# --- mutable map state (edited by map_editor.gd) ---
# Roads are open control-point paths with a width. city_3d.gd samples a
# Catmull-Rom spline through the points to build ribbon meshes,
# and computes junctions where ribbons cross.
# Each road: {"points": [Vector2, ...], "width": float,
#   "sharp": [bool, ...],
#   "lanes": int (1..6, paint only, width stays master),
#   "center": String ("double_yellow" | "dashed_white" | "none"),
#   "divider": String ("none" | "median"),
#   "sidewalk": String ("none" | "both" | "left" | "right"),
#   "sidewalk_w": float}.
# A sharp flag per control point (same size as points): true means that
# corner is a straight polyline joint instead of a rounded Catmull-Rom
# curve. Endpoints ignore the flag (no corner there).
# Missing keys (old saves) become defaults via _normalize_road().
# Roadside details (sidewalks, lane paint, medians) are DERIVED from
# these attributes at build time — Google-Maps-style — so the editor
# keeps one object per street instead of separate sidewalk ways.
var roads: Array = []

# Manually placed crosswalks (map_editor.gd, armed Road-tab mode).
# Auto zebras are derived from junctions (see get_auto_crosswalks);
# manual entries suppress nearby auto ones so placement is art-directable.
# Each: {"pos": Vector2, "angle": float (deg, road-tangent yaw like props:
#   dir = Vector2(sin, cos)), "width": float (across road),
#   "length": float (along road)}.
var crosswalks: Array = []

# Road attribute domains (shared with map_editor.gd dropdowns).
const ROAD_LANES_MIN := 1
const ROAD_LANES_MAX := 6
const ROAD_CENTERS: Array = ["double_yellow", "dashed_white", "none"]
const ROAD_DIVIDERS: Array = ["none", "median"]
const ROAD_SIDEWALKS: Array = ["none", "both", "left", "right"]
const SIDEWALK_W_DEFAULT := 420.0
const SIDEWALK_W_MIN := 120.0
const SIDEWALK_W_MAX := 1200.0
const MEDIAN_W := 260.0 # raised center strip when divider == "median"
const CROSSWALK_LENGTH_DEFAULT := 360.0 # along-road depth of the zebra
const CROSSWALK_SETBACK := 480.0 # auto zebra distance outside junction asphalt
const CROSSWALK_SUPPRESS_DIST := 700.0 # manual entry kills auto ones nearby

# Filled in _ready: Array of Dictionary {pos: Vector2, size: Vector2,
# height: float, color: Color}. city_3d.gd builds one BoxMesh per entry.
var buildings: Array = []

# Placeable concrete floor slabs (block sidewalks): flat joint-free
# concrete with rounded corners, walkable (no 2D collider).
# Each: {"pos": Vector2, "size": Vector2, "radius": float (corner radius px)}.
var floors: Array = []

# Floor slab domains (shared with map_editor.gd sliders).
const FLOOR_MIN_SIZE := 200.0
const FLOOR_MAX_SIZE := 8000.0
const FLOOR_DEFAULT_SIZE := Vector2(2400.0, 2400.0)
const FLOOR_DEFAULT_RADIUS := 320.0

# Filled in _ready: Array of Dictionary {pos: Vector2, id: String,
# slices: Array, radius: float, rot: float, foot: Vector2,
# hscale: float}. city_3d.gd builds one slice stack per entry (or one
# vertical sign plane for "stopsign"). rot = yaw in degrees around Y; 0
# faces +Z (screen-south / +Y in 2D). foot = rect 2D footprint
# (Vector2.ZERO = trunk circle). hscale = vertical height multiplier
# for palm trees (1.0 = normal, up to 2.5 = 2.5x tall).
var props: Array = []

# True once the initial layout (default or loaded) has been spawned.
# city_3d.gd waits on this instead of `not data.is_empty()` so an
# intentionally-emptied map still builds (empty ground + roads).
var map_ready := false

var _building_nodes: Array = []
var _prop_nodes: Array = []


func _ready() -> void:
	_init_prop_defs()
	# Auto-load the last saved map so edits survive restarts.
	if FileAccess.file_exists(SAVE_PATH):
		if load_map(SAVE_PATH):
			map_ready = true
			return
	# No save yet: start from the shipped Detroit OSM import instead
	# of a blank canvas.
	if FileAccess.file_exists(DEFAULT_MAP_PATH):
		if load_map(DEFAULT_MAP_PATH):
			map_ready = true
			return
	_spawn_default()
	map_ready = true


func _init_prop_defs() -> void:
	# Fresh mutable copy of the const defaults for the layer editor.
	prop_defs.clear()
	for k in PROP_TYPES.keys():
		var spec: Dictionary = PROP_TYPES[k]
		prop_defs[k] = {
			"slices": (spec["slices"] as Array).duplicate(),
			"radius": float(spec["radius"]),
			"foot": spec.get("foot", Vector2.ZERO),
		}


func _spawn_default() -> void:
	# Blank canvas: just grass. Roads, buildings and props are all
	# placed with the map editor (E).
	_free_all_nodes()
	buildings.clear()
	floors.clear()
	props.clear()
	roads.clear()
	crosswalks.clear()


func regenerate_default() -> void:
	_spawn_default()
	_notify_changed()


func clear_map() -> void:
	# Back to blank grass: no roads, buildings or props.
	_free_all_nodes()
	buildings.clear()
	floors.clear()
	props.clear()
	roads.clear()
	crosswalks.clear()
	_notify_changed()


# ---------------------------------------------------------------- queries

# ---------------------------------------------------------------- curves

func sample_curve(points: Array, step: float = 60.0, sharp: Array = []) -> PackedVector2Array:
	# Centripetal Catmull-Rom spline through control points, resampled to
	# ~`step` spacing. Two points give a straight line.
	# Centripetal (not uniform) parameterization: with unevenly spaced
	# control points — the norm for OSM imports, where a 60px cluster can
	# sit next to a 5000px span — uniform CR overshoots into loops and
	# near-180-degree hairpins even on visually straight roads. The ribbon
	# builder reads those kinks as sharp joints and decimates the road
	# into folded bow-tie ribbons, so the sampler must not produce them:
	# centripetal CR guarantees no loops or cusps inside a segment.
	# `sharp` (optional, same size as points): true at an interior
	# control point forces the two adjacent segments to be straight
	# lines meeting at a sharp corner instead of a rounded spline.
	# Missing / short arrays default to all-smooth (old behavior).
	# Near-duplicate control points (< 1px apart, common at OSM
	# intersections) are dropped up front with their sharp flags: a
	# zero-length span would divide by zero in the centripetal weights
	# and jitter the curve.
	var v: Array = []
	var vsharp: Array = []
	for i in range(points.size()):
		var q: Vector2 = points[i]
		if not v.is_empty() and (v[v.size() - 1] as Vector2).distance_to(q) < 1.0:
			continue
		v.append(q)
		if i < sharp.size() and typeof(sharp[i]) == TYPE_BOOL:
			vsharp.append(sharp[i])
		elif i < sharp.size() and typeof(sharp[i]) in [TYPE_INT, TYPE_FLOAT]:
			vsharp.append(bool(sharp[i]))
		else:
			vsharp.append(false)
	var out := PackedVector2Array()
	var n := v.size()
	if n == 0:
		return out
	if n == 1:
		out.append(v[0])
		return out
	if n == 2:
		# Straight line, resampled like the sharp path below.
		var a: Vector2 = v[0]
		var b: Vector2 = v[1]
		var divs := maxi(2, int(ceil(a.distance_to(b) / maxf(step, 1.0))))
		for j in range(divs + 1):
			out.append(a.lerp(b, float(j) / float(divs)))
		return out
	for i in range(n - 1):
		var p0: Vector2 = v[maxi(i - 1, 0)]
		var p1: Vector2 = v[i]
		var p2: Vector2 = v[i + 1]
		var p3: Vector2 = v[mini(i + 2, n - 1)]
		var divs := maxi(2, int(ceil(p1.distance_to(p2) / maxf(step, 1.0))))
		# Sharp interior joint on either end -> straight segment.
		var a_sharp: bool = i > 0 and i < n - 1 and bool(vsharp[i])
		var b_sharp: bool = i + 1 > 0 and i + 1 < n - 1 and bool(vsharp[i + 1])
		var straight: bool = a_sharp or b_sharp
		for j in range(divs + 1):
			if j == 0 and i > 0:
				continue # shared joint already appended
			if straight:
				out.append(p1.lerp(p2, float(j) / float(divs)))
			else:
				out.append(centripetal(p0, p1, p2, p3, float(j) / float(divs)))
	return out


func centripetal(p0: Vector2, p1: Vector2, p2: Vector2, p3: Vector2, t: float) -> Vector2:
	# Centripetal Catmull-Rom segment p1 -> p2 (Barry-Goldman, alpha 0.5).
	# Loop- and cusp-free for any control spacing; identical to the legacy
	# uniform `catmull` for evenly spaced points.
	var t0 := 0.0
	var t1 := t0 + pow(maxf(p0.distance_to(p1), 0.001), 0.5)
	var t2 := t1 + pow(maxf(p1.distance_to(p2), 0.001), 0.5)
	var t3 := t2 + pow(maxf(p2.distance_to(p3), 0.001), 0.5)
	var tt := lerpf(t1, t2, t)
	var a1 := p0.lerp(p1, (tt - t0) / maxf(t1 - t0, 0.0001))
	var a2 := p1.lerp(p2, (tt - t1) / maxf(t2 - t1, 0.0001))
	var a3 := p2.lerp(p3, (tt - t2) / maxf(t3 - t2, 0.0001))
	var b1 := a1.lerp(a2, (tt - t0) / maxf(t2 - t0, 0.0001))
	var b2 := a2.lerp(a3, (tt - t1) / maxf(t3 - t1, 0.0001))
	return b1.lerp(b2, (tt - t1) / maxf(t2 - t1, 0.0001))


func catmull(p0: Vector2, p1: Vector2, p2: Vector2, p3: Vector2, t: float) -> Vector2:
	var t2 := t * t
	var t3 := t2 * t
	return 0.5 * ((2.0 * p1) + (-p0 + p2) * t
		+ (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
		+ (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3)


func dist_to_polyline(p: Vector2, pts: PackedVector2Array) -> float:
	var best := 1e20
	for q in pts:
		best = minf(best, p.distance_to(q))
	return best


func seg_intersection(p1: Vector2, p2: Vector2, p3: Vector2, p4: Vector2) -> Variant:
	# 2D segment intersection: Vector2 or null.
	var d := (p2.x - p1.x) * (p4.y - p3.y) - (p2.y - p1.y) * (p4.x - p3.x)
	if absf(d) < 0.000001:
		return null
	var t := ((p3.x - p1.x) * (p4.y - p3.y) - (p3.y - p1.y) * (p4.x - p3.x)) / d
	var u := ((p3.x - p1.x) * (p2.y - p1.y) - (p3.y - p1.y) * (p2.x - p1.x)) / d
	if t >= 0.0 and t <= 1.0 and u >= 0.0 and u <= 1.0:
		return p1 + (p2 - p1) * t
	return null


func get_road_polylines(step: float = 60.0) -> Array:
	# [{pts: PackedVector2Array, width: float, lanes: int, center: String,
	#   divider: String, sidewalk: String, sidewalk_w: float,
	#   layer: int, bridge: bool}] for every road.
	var out: Array = []
	for r in roads:
		var d: Dictionary = r
		var n := _normalize_road(d)
		out.append({"pts": sample_curve(d["points"] as Array, step,
			_normalize_sharp(d)),
			"width": float(n["width"]), "lanes": int(n["lanes"]),
			"center": String(n["center"]), "divider": String(n["divider"]),
			"sidewalk": String(n["sidewalk"]),
			"sidewalk_w": float(n["sidewalk_w"]),
			"layer": int(n["layer"]), "bridge": bool(n["bridge"])})
	return out


func get_junctions(step: float = 60.0) -> Array:
	# Wrapper kept for compatibility; the 3D builder uses the faster
	# get_junctions_for() to reuse its already-sampled polylines.
	return get_junctions_for(get_road_polylines(step))


func get_junctions_for(polys: Array) -> Array:
	# Pairwise ribbon crossings (self-crossings skipped), deduped on a
	# 150px grid: [{pos: Vector2, half: float, layer: int}].
	# `half` = asphalt half-width (junction disc).
	# Grade separation: roads on different OSM layers (bridges / underpasses)
	# never junction — a freeway overpass is not an intersection. Pairs are
	# skipped before the segment test, so stacked crossings produce no disc,
	# no paint gaps, no zebras and no corner fillets.
	# Broadphase: a uniform grid over individual segments proposes only
	# segment pairs sharing a cell (exact: a crossing point sits inside
	# both segments' rects, hence in a shared cell). Road-level AABBs
	# overlap too heavily in a dense street grid (36s for Detroit);
	# ~120px segments in 2000px cells reduce the pair tests ~100x with
	# byte-identical results (same tests, same 150px dedupe).
	var found: Dictionary = {}
	if polys.is_empty():
		return []
	var segs := collect_segments(polys)
	var grid := build_segment_grid(segs)
	for s in range(segs.size()):
		var sa: Vector2 = segs[s]["a"]
		var sb: Vector2 = segs[s]["b"]
		var sroad := int(segs[s]["road"])
		# Layer fast-path: segments carry their road's layer so
		# different-grade pairs skip before any geometry work.
		var slayer := int((polys[sroad] as Dictionary).get("layer", 0))
		var shalf := float(polys[sroad]["width"]) * 0.5
		for t in query_segment_grid(grid, segs[s]["rect"]):
			if t <= s:
				continue # each unordered pair once (seg order == road order)
			var troad := int(segs[t]["road"])
			if troad == sroad:
				continue # self-crossings skipped
			if int((polys[troad] as Dictionary).get("layer", 0)) != slayer:
				continue # grade-separated: overpass, not an intersection
			var ta: Vector2 = segs[t]["a"]
			var tb: Vector2 = segs[t]["b"]
			var hit = seg_intersection(sa, sb, ta, tb)
			if hit != null:
				var hp: Vector2 = hit
				var half := maxf(shalf, float(polys[troad]["width"]) * 0.5)
				var key := Vector2i(int(floor(hp.x / 150.0)),
					int(floor(hp.y / 150.0)))
				# Dedupe key includes the grade so two stacked crossings
				# at the same x/y (already skipped above) could never merge.
				var dkey := Vector2i(key.x * 8 + slayer, key.y)
				if found.has(dkey):
					var prev: Dictionary = found[dkey]
					prev["half"] = maxf(float(prev["half"]), half)
				else:
					found[dkey] = {"pos": hp, "half": half, "layer": slayer}
	return found.values()


func get_buildings() -> Array:
	return buildings


func get_props() -> Array:
	return props


# ---------------------------------------------------------------- spatial index
# Uniform-grid acceleration for the O(roads^2) passes (junction search,
# paint masks, crosswalk derivation). With ~2300 Detroit streets the naive
# pairwise loops cost minutes; the grid returns the same pairs in ms.
# All queries are exact: a road is inserted into every cell its (padded)
# bounds touch, so any two interacting roads always share a cell, and
# candidates are re-checked with Rect2.intersects before the exact test.
const SPATIAL_CELL := 8000.0


static func cells_for_rect(r: Rect2, cell: float = SPATIAL_CELL) -> Array:
	var out: Array = []
	# Degenerate (zero-size) rects still map to their single cell.
	var x0 := int(floor(r.position.x / cell))
	var y0 := int(floor(r.position.y / cell))
	var x1 := int(floor((r.position.x + r.size.x) / cell))
	var y1 := int(floor((r.position.y + r.size.y) / cell))
	for cx in range(x0, x1 + 1):
		for cy in range(y0, y1 + 1):
			out.append(Vector2i(cx, cy))
	return out


## Grid over one Rect2 per road: {Vector2i cell: [road_idx, ...]}.
static func build_rect_grid(rects: Array, cell: float = SPATIAL_CELL) -> Dictionary:
	var grid := {}
	for i in range(rects.size()):
		var r: Rect2 = rects[i]
		for key in cells_for_rect(r, cell):
			if not grid.has(key):
				grid[key] = []
			(grid[key] as Array).append(i)
	return grid


## Road indices whose grid rects touch `rect` (superset; filter with
## Rect2.intersects for exactness).
static func query_rect_grid(grid: Dictionary, rect: Rect2,
		cell: float = SPATIAL_CELL) -> Array:
	var seen := {}
	for key in cells_for_rect(rect, cell):
		if grid.has(key):
			for i in (grid[key] as Array):
				seen[int(i)] = true
	return seen.keys()


## Tight AABB per polyline (no padding).
static func poly_bounds(polys: Array) -> Array:
	var bounds: Array = []
	bounds.resize(polys.size())
	for k in range(polys.size()):
		var pk: PackedVector2Array = polys[k]["pts"]
		if pk.is_empty():
			bounds[k] = Rect2()
			continue
		var r := Rect2(pk[0], Vector2.ZERO)
		for q in pk:
			r = r.expand(q)
		bounds[k] = r
	return bounds


# ---------------------------------------------------------------- segment index
# Finer grid over individual polyline segments for the exact
# all-pairs tests (junction crossings, paint masks). Road-level AABBs
# still overlap heavily in a dense grid (36s for Detroit); segments are
# ~120px so a 2000px cell holds only true neighbors.
const SEG_CELL := 2000.0


## Flat segment list: [{a: Vector2, b: Vector2, rect: Rect2, road: int}].
static func collect_segments(polys: Array) -> Array:
	var segs: Array = []
	for ri in range(polys.size()):
		var pts: PackedVector2Array = polys[ri]["pts"]
		for i in range(pts.size() - 1):
			var a := pts[i]
			var b := pts[i + 1]
			segs.append({"a": a, "b": b,
				"rect": Rect2(a, Vector2.ZERO).expand(b), "road": ri})
	return segs


## Grid over segments: {Vector2i cell: [seg_idx, ...]}.
static func build_segment_grid(segs: Array,
		cell: float = SEG_CELL) -> Dictionary:
	var grid := {}
	for si in range(segs.size()):
		var r: Rect2 = segs[si]["rect"]
		for key in cells_for_rect(r, cell):
			if not grid.has(key):
				grid[key] = []
			(grid[key] as Array).append(si)
	return grid


## Segment indices whose rects touch `rect`. Single-cell queries (the
## common case: segments are far smaller than a cell) skip the dedupe
## dictionary via the fast path.
static func query_segment_grid(grid: Dictionary, rect: Rect2,
		cell: float = SEG_CELL) -> Array:
	var x0 := int(floor(rect.position.x / cell))
	var y0 := int(floor(rect.position.y / cell))
	var x1 := int(floor((rect.position.x + rect.size.x) / cell))
	var y1 := int(floor((rect.position.y + rect.size.y) / cell))
	if x0 == x1 and y0 == y1:
		var key := Vector2i(x0, y0)
		if grid.has(key):
			return (grid[key] as Array).duplicate()
		return []
	var seen := {}
	for cx in range(x0, x1 + 1):
		for cy in range(y0, y1 + 1):
			var key := Vector2i(cx, cy)
			if grid.has(key):
				for si in (grid[key] as Array):
					seen[int(si)] = true
	return seen.keys()


func is_map_ready() -> bool:
	return map_ready


# ---------------------------------------------------------------- island
# Walkable ground is grass (IslandShape, baked from
# res://assets/island_shape.svg, centered on origin) plus the sand ring
# (beach_polygon, a true outward offset). 2D gameplay and the 3D island
# mesh share these helpers so visuals and collision agree.
# Both polygons are static: cache them so per-placement rebuilds and
# per-frame walkability checks don't re-bake 1016 pts / re-run the
# Clipper offset every call.
static var _island_cache := PackedVector2Array()
static var _beach_cache := PackedVector2Array()


static func island_polygon() -> PackedVector2Array:
	if _island_cache.is_empty():
		_island_cache = IslandShape.polygon()
	return _island_cache


static func is_on_island(p: Vector2) -> bool:
	return Geometry2D.is_point_in_polygon(p, island_polygon())


# The beach is a true geometric offset of the grass edge via
# Geometry2D.offset_polygon (Clipper): narrow inlets are filled and
# sharp corners get clean joins instead of the spikes that uniform
# centroid scaling produces.
static func offset_polygon_outward(poly: PackedVector2Array,
		dist: float) -> PackedVector2Array:
	if poly.size() < 3 or dist <= 0.0:
		return poly
	var rings: Array = Geometry2D.offset_polygon(poly, dist,
		Geometry2D.JOIN_MITER)
	if rings.is_empty():
		return poly
	# Outward offset of a simple polygon yields one ring; take the
	# largest by area to be safe.
	var best: PackedVector2Array = rings[0]
	var best_a := 0.0
	for r in rings:
		var a := absf(_signed_area(r))
		if a > best_a:
			best_a = a
			best = r
	return best


static func _signed_area(poly: PackedVector2Array) -> float:
	var s := 0.0
	for i in range(poly.size()):
		var p := poly[i]
		var q := poly[(i + 1) % poly.size()]
		s += p.x * q.y - q.x * p.y
	return s * 0.5


## Filleted copy of a simple polygon: every corner gets a tangent arc of
## (clamped) radius, straight runs pass through untouched. Works for both
## convex and reflex corners (centers fall inside/outside accordingly).
## `segs` = arc steps per corner. Radius 0 returns the cleaned polygon.
static func rounded_poly_outline(poly: PackedVector2Array, radius: float,
		segs: int = 6) -> PackedVector2Array:
	var clean := PackedVector2Array()
	for q in poly:
		if clean.is_empty() or clean[clean.size() - 1].distance_to(q) > 1.0:
			clean.append(q)
	if clean.size() >= 2 \
			and clean[0].distance_to(clean[clean.size() - 1]) < 1.0:
		clean.remove_at(clean.size() - 1)
	var n := clean.size()
	if n < 3 or radius <= 0.0:
		return clean
	var steps := maxi(1, segs)
	var out := PackedVector2Array()
	for i in range(n):
		var p := clean[(i - 1 + n) % n]
		var v := clean[i]
		var nx := clean[(i + 1) % n]
		var len_in := p.distance_to(v)
		var len_out := v.distance_to(nx)
		if len_in < 1.0 or len_out < 1.0:
			out.append(v)
			continue
		var u := (p - v) / len_in
		var w := (nx - v) / len_out
		var phi := absf(u.angle_to(w)) # wedge angle between edges (0..pi]
		if phi > PI - deg_to_rad(1.0):
			out.append(v) # straight run: no corner
			continue
		var bis := u + w
		if bis.length() < 0.05:
			out.append(v) # spike (doubling back): keep the tip
			continue
		var half_tan := tan(phi * 0.5)
		var t := minf(radius * half_tan, minf(len_in, len_out) * 0.5)
		if t < 1.0:
			out.append(v)
			continue
		var r_eff := t / half_tan
		var c := v + bis.normalized() * (r_eff / sin(phi * 0.5))
		var t1 := v + u * t
		var t2 := v + w * t
		out.append(t1)
		var a1 := (t1 - c).angle()
		var a2 := (t2 - c).angle()
		var tip := (v - c).angle()
		var sweep := wrapf(a2 - a1, -PI, PI)
		if absf(sweep) < 0.001:
			out.append(t2)
			continue
		# Pick the arc passing the corner-tip side of the chord.
		var mid := a1 + sweep * 0.5
		if absf(wrapf(tip - mid, -PI, PI)) > PI * 0.5:
			sweep = sweep - signf(sweep) * TAU
		for k in range(1, steps + 1):
			var a := a1 + sweep * float(k) / float(steps)
			out.append(c + Vector2(cos(a), sin(a)) * r_eff)
	return out


static func beach_polygon() -> PackedVector2Array:
	if _beach_cache.is_empty():
		_beach_cache = offset_polygon_outward(island_polygon(), BEACH_WIDTH)
	return _beach_cache


static func is_on_beach(p: Vector2) -> bool:
	# Walkable ground: grass plus the sand ring, i.e. inside the beach edge.
	return Geometry2D.is_point_in_polygon(p, beach_polygon())


static func is_on_walkable(p: Vector2) -> bool:
	return is_on_beach(p)


static func closest_point_on_island(p: Vector2) -> Vector2:
	# Nearest point on (or inside) the shoreline: closest projection onto
	# any polygon edge. Callers inset by ISLAND_MARGIN to stay dry.
	var poly := island_polygon()
	if poly.is_empty():
		return p
	if Geometry2D.is_point_in_polygon(p, poly):
		return p
	var best := poly[0]
	var best_d := 1e30
	for i in range(poly.size()):
		var a := poly[i]
		var b := poly[(i + 1) % poly.size()]
		var q := Geometry2D.get_closest_point_to_segment(p, a, b)
		var d := p.distance_squared_to(q)
		if d < best_d:
			best_d = d
			best = q
	return best


static func clamp_to_island(p: Vector2, margin: float = 0.0) -> Vector2:
	# Keep the player on walkable ground: grass AND beach. Outside points
	# snap to the beach (waterline) edge pushed `margin` inland; points
	# hugging the surf get the same nudge.
	# Correction runs along the shortest path (p <-> closest edge point),
	# i.e. perpendicular to the shoreline, so hugging the wall never drags
	# the player sideways. The old centroid-based push pointed at the
	# island middle and caused the diagonal "weird slide".
	var poly := beach_polygon()
	if poly.is_empty():
		return p
	var shore := poly[0]
	var best_d2 := 1e30
	for i in range(poly.size()):
		var a := poly[i]
		var b := poly[(i + 1) % poly.size()]
		var q := Geometry2D.get_closest_point_to_segment(p, a, b)
		var dd := p.distance_squared_to(q)
		if dd < best_d2:
			best_d2 = dd
			shore = q
	var inside := Geometry2D.is_point_in_polygon(p, poly)
	var dist := sqrt(best_d2)
	if inside:
		if dist >= margin:
			return p
		if dist < 0.001:
			# Practically on the edge (or degenerate): nothing to push
			# along; leave in place and let the next frame resolve.
			return p
		# (p - shore) points inland, perpendicular to the edge.
		var n_in := (p - shore) / dist
		return shore + n_in * margin
	# Outside: project onto the edge, then step inland along the edge
	# normal (which is exactly -(p - shore), perpendicular to the shore).
	if dist < 0.001:
		return shore
	var outward := (p - shore) / dist
	return shore - outward * margin


func building_at(p: Vector2) -> int:
	for i in range(buildings.size() - 1, -1, -1):
		var d: Dictionary = buildings[i]
		if d.has("points") and (d["points"] as Array).size() >= 3:
			var poly := PackedVector2Array(d["points"] as Array)
			if Geometry2D.is_point_in_polygon(p, poly):
				return i
			continue
		var pos: Vector2 = d["pos"]
		var size: Vector2 = d["size"]
		if Rect2(pos - size * 0.5, size).has_point(p):
			return i
	return -1


## World-space outline of a building (custom polygon or rect corners).
func building_poly_world(d: Dictionary) -> PackedVector2Array:
	if d.has("points") and (d["points"] as Array).size() >= 3:
		var out := PackedVector2Array()
		for q in (d["points"] as Array):
			out.append(q as Vector2)
		return out
	var pos: Vector2 = d["pos"]
	var size: Vector2 = d["size"]
	var h := size * 0.5
	return PackedVector2Array([
		pos - h, Vector2(pos.x + h.x, pos.y - h.y),
		pos + h, Vector2(pos.x - h.x, pos.y + h.y)])


func prop_at(p: Vector2) -> int:
	var best := -1
	var best_d := 1e20
	for i in range(props.size()):
		var d: Dictionary = props[i]
		var pos: Vector2 = d["pos"]
		var rad: float = maxf(float(d.get("radius", PALM_RADIUS)), 120.0)
		var dist := pos.distance_to(p)
		if dist <= rad and dist < best_d:
			best_d = dist
			best = i
	return best


func road_at(p: Vector2) -> int:
	# Nearest road whose ribbon (plus grab tolerance) contains p.
	var best := -1
	var best_d := 1e20
	for i in range(roads.size()):
		var d: Dictionary = roads[i]
		var pts := sample_curve(d["points"] as Array, 60.0, _normalize_sharp(d))
		if pts.is_empty():
			continue
		var dist := dist_to_polyline(p, pts)
		if dist <= float(d["width"]) * 0.5 + 60.0 and dist < best_d:
			best_d = dist
			best = i
	return best


# ---------------------------------------------------------------- sharp corners

func _normalize_sharp(d: Dictionary) -> Array:
	# Returns a bool array matching d["points"].size(); missing or
	# malformed "sharp" entries (old saves) become all-false.
	var pts: Array = d.get("points", [])
	var raw: Array = d.get("sharp", [])
	var out: Array = []
	out.resize(pts.size())
	for i in range(pts.size()):
		if i < raw.size():
			out[i] = bool(raw[i])
		else:
			out[i] = false
	return out


func normalize_sharp_flags(points: Array, sharp: Array) -> Array:
	# Public helper for the editor preview: pad / trim to points size.
	var out: Array = []
	out.resize(points.size())
	for i in range(points.size()):
		if i < sharp.size():
			out[i] = bool(sharp[i])
		else:
			out[i] = false
	return out


func is_road_point_sharp(road_idx: int, point_idx: int) -> bool:
	if road_idx < 0 or road_idx >= roads.size():
		return false
	var d: Dictionary = roads[road_idx]
	var flags := _normalize_sharp(d)
	if point_idx < 0 or point_idx >= flags.size():
		return false
	return bool(flags[point_idx])


func set_road_point_sharp(road_idx: int, point_idx: int, is_sharp: bool) -> bool:
	if road_idx < 0 or road_idx >= roads.size():
		return false
	var d: Dictionary = roads[road_idx]
	var flags := _normalize_sharp(d)
	if point_idx < 0 or point_idx >= flags.size():
		return false
	flags[point_idx] = is_sharp
	# Endpoints have no corner: keep the flag stored but harmless.
	d["sharp"] = flags
	_notify_changed()
	return true


func set_road_sharp_all(road_idx: int, is_sharp: bool) -> bool:
	# Convert a whole road between smooth curves and sharp polyline.
	if road_idx < 0 or road_idx >= roads.size():
		return false
	var d: Dictionary = roads[road_idx]
	var flags: Array = []
	flags.resize((d["points"] as Array).size())
	for i in range(flags.size()):
		flags[i] = is_sharp
	d["sharp"] = flags
	_notify_changed()
	return true


func nearest_road_frame(p: Vector2, step: float = 60.0) -> Array:
	# Snaps a cursor point to the nearest road ribbon: returns
	# [pos: Vector2, angle_deg: float, width: float] or [] when no road
	# is within ribbon + grab range. Used by the editor to plant
	# crosswalks with the road's heading and span by default.
	var best_d := 1e20
	var best: Array = []
	for r in roads:
		var d: Dictionary = r
		var pts := sample_curve(d["points"] as Array, step,
			_normalize_sharp(d))
		if pts.size() < 2:
			continue
		var w := float(_normalize_road(d)["width"])
		for i in range(pts.size() - 1):
			var q := Geometry2D.get_closest_point_to_segment(
				p, pts[i], pts[i + 1])
			var dist := p.distance_to(q)
			if dist < best_d and dist <= w * 0.5 + 800.0:
				var t: Vector2 = (pts[i + 1] - pts[i]).normalized()
				best_d = dist
				best = [q, rad_to_deg(atan2(t.x, t.y)), w]
	return best


func road_point_at(p: Vector2, max_dist: float = 160.0) -> Array:
	# Nearest road control point within max_dist: [road_idx, point_idx]
	# or [] when nothing is close. Used by the editor to toggle sharp.
	var best_road := -1
	var best_pt := -1
	var best_d := max_dist
	for i in range(roads.size()):
		var d: Dictionary = roads[i]
		for j in range((d["points"] as Array).size()):
			var q: Vector2 = (d["points"] as Array)[j]
			var dist := p.distance_to(q)
			if dist <= best_d:
				best_d = dist
				best_road = i
				best_pt = j
	if best_road < 0:
		return []
	return [best_road, best_pt]


# ---------------------------------------------------------------- road attributes

func _normalize_road(d: Dictionary) -> Dictionary:
	# Fill missing / out-of-range road keys with defaults (old saves).
	var lanes := clampi(int(d.get("lanes", 2)), ROAD_LANES_MIN, ROAD_LANES_MAX)
	var center := String(d.get("center", "dashed_white"))
	if not center in ROAD_CENTERS:
		center = "dashed_white"
	var divider := String(d.get("divider", "none"))
	if not divider in ROAD_DIVIDERS:
		divider = "none"
	var sidewalk := String(d.get("sidewalk", "both"))
	if not sidewalk in ROAD_SIDEWALKS:
		sidewalk = "both"
	var sw := clampf(float(d.get("sidewalk_w", SIDEWALK_W_DEFAULT)),
		SIDEWALK_W_MIN, SIDEWALK_W_MAX)
	# Vertical separation (OSM layer / bridge). Old saves lack the keys.
	var layer := clampi(int(d.get("layer", 0)), -5, 5)
	var bridge := bool(d.get("bridge", false))
	return {"width": clampf(float(d.get("width", ROAD_W)), 100.0, 3000.0),
		"lanes": lanes, "center": center, "divider": divider,
		"sidewalk": sidewalk, "sidewalk_w": sw,
		"layer": layer, "bridge": bridge}


func set_road_lanes(road_idx: int, lanes: int) -> bool:
	if road_idx < 0 or road_idx >= roads.size():
		return false
	(roads[road_idx] as Dictionary)["lanes"] = clampi(lanes,
		ROAD_LANES_MIN, ROAD_LANES_MAX)
	_notify_changed()
	return true


func set_road_center(road_idx: int, center: String) -> bool:
	if road_idx < 0 or road_idx >= roads.size():
		return false
	if not center in ROAD_CENTERS:
		return false
	(roads[road_idx] as Dictionary)["center"] = center
	_notify_changed()
	return true


func set_road_divider(road_idx: int, divider: String) -> bool:
	if road_idx < 0 or road_idx >= roads.size():
		return false
	if not divider in ROAD_DIVIDERS:
		return false
	(roads[road_idx] as Dictionary)["divider"] = divider
	_notify_changed()
	return true


func set_road_sidewalk(road_idx: int, sidewalk: String, sidewalk_w: float = -1.0) -> bool:
	if road_idx < 0 or road_idx >= roads.size():
		return false
	if not sidewalk in ROAD_SIDEWALKS:
		return false
	(roads[road_idx] as Dictionary)["sidewalk"] = sidewalk
	if sidewalk_w > 0.0:
		(roads[road_idx] as Dictionary)["sidewalk_w"] = clampf(sidewalk_w,
			SIDEWALK_W_MIN, SIDEWALK_W_MAX)
	_notify_changed()
	return true


func apply_road_style(road_idx: int, lanes: int, center: String,
		divider: String, sidewalk: String, sidewalk_w: float) -> bool:
	# One-shot cosmetic restyle of a placed road (editor "apply to hovered").
	if road_idx < 0 or road_idx >= roads.size():
		return false
	if not center in ROAD_CENTERS or not divider in ROAD_DIVIDERS:
		return false
	if not sidewalk in ROAD_SIDEWALKS:
		return false
	var d: Dictionary = roads[road_idx]
	d["lanes"] = clampi(lanes, ROAD_LANES_MIN, ROAD_LANES_MAX)
	d["center"] = center
	d["divider"] = divider
	d["sidewalk"] = sidewalk
	d["sidewalk_w"] = clampf(sidewalk_w, SIDEWALK_W_MIN, SIDEWALK_W_MAX)
	_notify_changed()
	return true


# ---------------------------------------------------------------- crosswalks

func get_crosswalks() -> Array:
	return crosswalks


func add_crosswalk(center: Vector2, angle_deg: float, width: float,
		length: float = CROSSWALK_LENGTH_DEFAULT) -> int:
	# Manual zebra. Width = across-road span, length = along-road depth.
	crosswalks.append({"pos": center, "angle": fposmod(angle_deg, 360.0),
		"width": clampf(width, 200.0, 4000.0),
		"length": clampf(length, 120.0, 1200.0)})
	_notify_changed()
	return crosswalks.size() - 1


func crosswalk_at(p: Vector2, max_dist: float = 400.0) -> int:
	var best := -1
	var best_d := max_dist
	for i in range(crosswalks.size()):
		var d: Dictionary = crosswalks[i]
		var dist := (d["pos"] as Vector2).distance_to(p)
		if dist <= best_d:
			best_d = dist
			best = i
	return best


func set_crosswalk_angle(idx: int, angle_deg: float) -> bool:
	if idx < 0 or idx >= crosswalks.size():
		return false
	(crosswalks[idx] as Dictionary)["angle"] = fposmod(angle_deg, 360.0)
	_notify_changed()
	return true


func remove_crosswalk_at(p: Vector2) -> bool:
	var i := crosswalk_at(p)
	if i < 0:
		return false
	crosswalks.remove_at(i)
	_notify_changed()
	return true


func get_auto_crosswalks(step: float = 60.0) -> Array:
	# Compatibility wrapper; the 3D builder passes its already-sampled
	# polys + junctions via get_auto_crosswalks_for() to avoid sampling
	# every curve and re-running junction search a second time per
	# placement.
	var polys := get_road_polylines(step)
	return get_auto_crosswalks_for(polys, get_junctions_for(polys))


func get_auto_crosswalks_for(polys: Array, junctions: Array) -> Array:
	# Derived zebras: where each road ribbon exits each junction disc,
	# set back CROSSWALK_SETBACK outside the asphalt. Through-roads yield
	# one zebra per arm (two exits); T-junctions yield matching arms.
	# Manual crosswalks suppress auto ones within CROSSWALK_SUPPRESS_DIST.
	# Grid prefilter: a road can only exit the disc if its bounds touch
	# the disc bbox (exact), so each junction tests a handful of roads
	# instead of all of them.
	var out: Array = []
	var bounds: Array = poly_bounds(polys)
	var grid := build_rect_grid(bounds)
	for j in junctions:
		var jd: Dictionary = j
		var jp: Vector2 = jd["pos"]
		var half: float = float(jd["half"])
		var jlayer := int(jd.get("layer", 0))
		var radius := half + CROSSWALK_SETBACK
		var disc := Rect2(jp - Vector2(radius, radius), Vector2(radius, radius) * 2.0)
		for pi in query_rect_grid(grid, disc):
			var pd: Dictionary = polys[pi]
			# Limited-access roads (motorway/trunk: imported with
			# sidewalk "none", like a hand-made freeway with sidewalks
			# off) get no pedestrian zebras: their "junctions" with
			# ramps and overpasses are not crossings.
			if String(pd.get("sidewalk", "both")) == "none":
				continue
			# Elevated decks get no at-grade zebras: a bridge mid-span is
			# not a crossing, and its exits would stamp stripes in the air.
			if int(pd.get("layer", 0)) != 0:
				continue
			if int(pd.get("layer", 0)) != jlayer:
				continue
			if not (bounds[pi] as Rect2).intersects(disc):
				continue
			var pts: PackedVector2Array = pd["pts"]
			var w := float(pd["width"])
			if pts.size() < 2:
				continue
			for i in range(pts.size() - 1):
				for hit in _seg_circle_exits(pts[i], pts[i + 1], jp, radius):
					var hp: Vector2 = hit
					var tangent: Vector2 = (pts[i + 1] - pts[i]).normalized()
					var ang := rad_to_deg(atan2(tangent.x, tangent.y))
					out.append({"pos": hp, "angle": ang, "width": w,
						"length": CROSSWALK_LENGTH_DEFAULT, "layer": jlayer})
	# Dedupe exits shared by overlapping parallel ribbons (dual
	# carriageways, frontage roads). 800px so the two arms of a divided
	# highway do not each stamp a full-width zebra on top of each other.
	var dedup: Array = []
	for c in out:
		var cp: Vector2 = (c as Dictionary)["pos"]
		var dup := false
		for k in dedup:
			if ((k as Dictionary)["pos"] as Vector2).distance_to(cp) < 800.0:
				dup = true
				break
		if not dup:
			dedup.append(c)
	# Manual suppression.
	var kept: Array = []
	for c in dedup:
		var cp2: Vector2 = (c as Dictionary)["pos"]
		var suppressed := false
		for m in crosswalks:
			if ((m as Dictionary)["pos"] as Vector2).distance_to(cp2) \
					< CROSSWALK_SUPPRESS_DIST:
				suppressed = true
				break
		if not suppressed:
			kept.append(c)
	return kept


func _seg_circle_exits(a: Vector2, b: Vector2, c: Vector2,
		radius: float) -> Array:
	# Exit points where segment a->b crosses the circle around c.
	var hits: Array = []
	var d := b - a
	var f := a - c
	var A := d.dot(d)
	if A < 0.001:
		return hits
	var B := 2.0 * f.dot(d)
	var C := f.dot(f) - radius * radius
	var disc := B * B - 4.0 * A * C
	if disc < 0.0:
		return hits
	var sq := sqrt(disc)
	for s in [(-B - sq) / (2.0 * A), (-B + sq) / (2.0 * A)]:
		if s >= 0.0 and s <= 1.0:
			hits.append(a + d * s)
	return hits


# ---------------------------------------------------------------- mutation (map editor)

func add_road(points: Array, width: float, sharp: Array = [],
		lanes: int = 2, center: String = "dashed_white",
		divider: String = "none", sidewalk: String = "both",
		sidewalk_w: float = SIDEWALK_W_DEFAULT, layer: int = 0,
		bridge: bool = false) -> int:
	if points.size() < 2:
		return -1
	var pts: Array = []
	for p in points:
		var q: Vector2 = p
		pts.append(q)
	var flags: Array = []
	flags.resize(pts.size())
	for i in range(pts.size()):
		if i < sharp.size():
			flags[i] = bool(sharp[i])
		else:
			flags[i] = false
	roads.append({"points": pts, "width": clampf(width, 100.0, 3000.0),
		"sharp": flags,
		"lanes": clampi(lanes, ROAD_LANES_MIN, ROAD_LANES_MAX),
		"center": center if center in ROAD_CENTERS else "dashed_white",
		"divider": divider if divider in ROAD_DIVIDERS else "none",
		"sidewalk": sidewalk if sidewalk in ROAD_SIDEWALKS else "both",
		"sidewalk_w": clampf(sidewalk_w, SIDEWALK_W_MIN, SIDEWALK_W_MAX),
		"layer": clampi(layer, -5, 5), "bridge": bridge})
	_notify_changed()
	return roads.size() - 1


func remove_road_at(p: Vector2) -> bool:
	var i := road_at(p)
	if i < 0:
		return false
	roads.remove_at(i)
	_notify_changed()
	return true


func add_building(center: Vector2, size: Vector2, height: float, color: Color) -> int:
	var sx := clampf(size.x, 200.0, 8000.0)
	var sy := clampf(size.y, 200.0, 8000.0)
	var h := clampf(height, 60.0, 900.0)
	var b = BuildingScript.new()
	b.position = center
	b.setup(Vector2(sx, sy), h, color)
	add_child(b)
	var d := {"pos": center, "size": Vector2(sx, sy), "height": h, "color": color}
	buildings.append(d)
	_building_nodes.append(b)
	_notify_changed()
	return buildings.size() - 1


## Custom-outline building from world-space vertices. Returns -1 when the
## polygon is degenerate (fewer than 3 distinct points, ~zero area, or
## untriangulatable). Rect buildings stay on add_building().
func add_building_poly(points_world: Array, height: float, color: Color) -> int:
	var clean := PackedVector2Array()
	for p in points_world:
		var q: Vector2 = p
		if clean.is_empty() or clean[clean.size() - 1].distance_to(q) > 1.0:
			clean.append(q)
	# Drop a duplicated closing point.
	if clean.size() >= 2 and clean[0].distance_to(clean[clean.size() - 1]) < 1.0:
		clean.remove_at(clean.size() - 1)
	if clean.size() < 3:
		return -1
	if absf(_signed_area(clean)) < 5000.0:
		return -1
	if Geometry2D.triangulate_polygon(clean).is_empty():
		return -1
	var h := clampf(height, 60.0, 900.0)
	var centroid := Vector2.ZERO
	for q in clean:
		centroid += q
	centroid /= float(clean.size())
	var local := PackedVector2Array()
	var r := Rect2(clean[0], Vector2.ZERO)
	for q in clean:
		local.append(q - centroid)
		r = r.expand(q)
	var b = BuildingScript.new()
	b.position = centroid
	b.setup_poly(local, h, color)
	add_child(b)
	var pts: Array = []
	for q in clean:
		pts.append(q)
	buildings.append({"pos": centroid, "size": r.size, "height": h,
		"color": color, "points": pts})
	_building_nodes.append(b)
	_notify_changed()
	return buildings.size() - 1


func remove_building_at(p: Vector2) -> bool:
	var i := building_at(p)
	if i < 0:
		return false
	buildings.remove_at(i)
	var n: Node = _building_nodes[i]
	_building_nodes.remove_at(i)
	if is_instance_valid(n):
		n.queue_free()
	_notify_changed()
	return true


# ---------------------------------------------------------------- floors
# Walkable concrete slabs (block sidewalks). No 2D collider: the player
# walks over them. Rounded corners sell the poured-curb read in 3D.

func get_floors() -> Array:
	return floors


func floor_at(p: Vector2) -> int:
	# Topmost slab first (later placements stack above earlier ones).
	for i in range(floors.size() - 1, -1, -1):
		var d: Dictionary = floors[i]
		var size: Vector2 = d["size"]
		var r := clampf(float(d.get("radius", 0.0)), 0.0,
			minf(size.x, size.y) * 0.5)
		if d.has("points") and (d["points"] as Array).size() >= 3:
			# Custom outline: test the rounded pour, not the raw control
			# polygon (reflex fillets add material into notches).
			var raw := PackedVector2Array(d["points"] as Array)
			var outline := rounded_poly_outline(raw, r) if r > 0.0 else raw
			if Geometry2D.is_point_in_polygon(p, outline):
				return i
			continue
		var pos: Vector2 = d["pos"]
		if _point_in_rounded_rect(p, pos, size, r):
			return i
	return -1


func _point_in_rounded_rect(p: Vector2, center: Vector2, size: Vector2,
		radius: float) -> bool:
	var h := size * 0.5
	var dx := absf(p.x - center.x)
	var dy := absf(p.y - center.y)
	if dx > h.x or dy > h.y:
		return false
	if radius <= 0.0:
		return true
	if dx <= h.x - radius or dy <= h.y - radius:
		return true
	var cx := h.x - radius
	var cy := h.y - radius
	return Vector2(dx - cx, dy - cy).length() <= radius


func add_floor(center: Vector2, size: Vector2,
		radius: float = FLOOR_DEFAULT_RADIUS) -> int:
	var sx := clampf(size.x, FLOOR_MIN_SIZE, FLOOR_MAX_SIZE)
	var sy := clampf(size.y, FLOOR_MIN_SIZE, FLOOR_MAX_SIZE)
	var r := clampf(radius, 0.0, minf(sx, sy) * 0.5)
	floors.append({"pos": center, "size": Vector2(sx, sy), "radius": r})
	_notify_changed()
	return floors.size() - 1


## Custom-outline floor from world-space vertices. Returns -1 when the
## polygon is degenerate (fewer than 3 distinct points, ~zero area, or
## untriangulatable). Rect slabs stay on add_floor().
func add_floor_poly(points_world: Array,
		radius: float = FLOOR_DEFAULT_RADIUS) -> int:
	var clean := PackedVector2Array()
	for p in points_world:
		var q: Vector2 = p
		if clean.is_empty() or clean[clean.size() - 1].distance_to(q) > 1.0:
			clean.append(q)
	# Drop a duplicated closing point.
	if clean.size() >= 2 and clean[0].distance_to(clean[clean.size() - 1]) < 1.0:
		clean.remove_at(clean.size() - 1)
	if clean.size() < 3:
		return -1
	if absf(_signed_area(clean)) < 5000.0:
		return -1
	if Geometry2D.triangulate_polygon(clean).is_empty():
		return -1
	var r := Rect2(clean[0], Vector2.ZERO)
	for q in clean:
		r = r.expand(q)
	var pts: Array = []
	for q in clean:
		pts.append(q)
	var rad := clampf(radius, 0.0, minf(r.size.x, r.size.y) * 0.5)
	floors.append({"pos": r.get_center(), "size": r.size,
		"radius": rad, "points": pts})
	_notify_changed()
	return floors.size() - 1


func set_floor_radius(floor_idx: int, radius: float) -> bool:
	if floor_idx < 0 or floor_idx >= floors.size():
		return false
	var d: Dictionary = floors[floor_idx]
	var size: Vector2 = d["size"]
	d["radius"] = clampf(radius, 0.0, minf(size.x, size.y) * 0.5)
	_notify_changed()
	return true


func remove_floor_at(p: Vector2) -> bool:
	var i := floor_at(p)
	if i < 0:
		return false
	floors.remove_at(i)
	_notify_changed()
	return true


func add_prop(center: Vector2, prop_id: String = "palmtree", rot_deg: float = 0.0, hscale: float = 1.0) -> int:
	if not prop_defs.has(prop_id):
		prop_id = "palmtree"
	if not prop_defs.has(prop_id):
		return -1
	var spec: Dictionary = prop_defs[prop_id]
	var slices: Array = (spec["slices"] as Array).duplicate()
	var radius := float(spec["radius"])
	var rot := fposmod(rot_deg, 360.0)
	var foot: Vector2 = spec.get("foot", Vector2.ZERO)
	# Palm height multiplier; only palmtree uses it (others stay 1.0).
	var hs := 1.0
	if prop_id == "palmtree":
		hs = clampf(hscale, 0.5, 2.5)
	var p = PropScript.new()
	p.position = center
	p.setup(prop_id, slices, radius, rot, foot)
	add_child(p)
	props.append({"pos": center, "id": prop_id,
		"slices": slices, "radius": radius, "rot": rot, "foot": foot,
		"hscale": hs})
	_prop_nodes.append(p)
	_notify_changed()
	return props.size() - 1


func set_prop_rot(prop_idx: int, rot_deg: float) -> bool:
	if prop_idx < 0 or prop_idx >= props.size():
		return false
	var rot := fposmod(rot_deg, 360.0)
	(props[prop_idx] as Dictionary)["rot"] = rot
	var n: Node = _prop_nodes[prop_idx]
	if is_instance_valid(n) and n.has_method("set_rot"):
		n.call("set_rot", rot)
	_notify_changed()
	return true


func rotate_prop(prop_idx: int, delta_deg: float) -> bool:
	if prop_idx < 0 or prop_idx >= props.size():
		return false
	var cur := float((props[prop_idx] as Dictionary).get("rot", 0.0))
	return set_prop_rot(prop_idx, cur + delta_deg)


func set_prop_hscale(prop_idx: int, hscale: float) -> bool:
	# Height multiplier for palm trees (clamped 0.5..2.5). No-op for
	# other prop types so lamp / sign heights stay fixed.
	if prop_idx < 0 or prop_idx >= props.size():
		return false
	if String((props[prop_idx] as Dictionary).get("id", "")) != "palmtree":
		return false
	(props[prop_idx] as Dictionary)["hscale"] = clampf(hscale, 0.5, 2.5)
	_notify_changed()
	return true


# ---------------------------------------------------------------- prop layer / data editor
# Mutable type defaults (prop_defs) + per-instance overrides, driven by
# the prop previewer in map_editor.gd.

func get_prop_def(pid: String) -> Dictionary:
	if prop_defs.has(pid):
		var d: Dictionary = prop_defs[pid]
		return {"slices": (d["slices"] as Array).duplicate(),
			"radius": float(d["radius"]),
			"foot": d.get("foot", Vector2.ZERO)}
	if PROP_TYPES.has(pid):
		var s: Dictionary = PROP_TYPES[pid]
		return {"slices": (s["slices"] as Array).duplicate(),
			"radius": float(s["radius"]),
			"foot": s.get("foot", Vector2.ZERO)}
	return {}


func set_prop_def_slices(pid: String, slices: Array) -> bool:
	if not prop_defs.has(pid):
		return false
	var clean: Array = []
	for s in slices:
		var k := String(s)
		if k in PROP_SLICE_KEYS:
			clean.append(k)
	if clean.is_empty():
		return false
	(prop_defs[pid] as Dictionary)["slices"] = clean
	return true


func set_prop_def_radius(pid: String, radius: float) -> bool:
	if not prop_defs.has(pid):
		return false
	(prop_defs[pid] as Dictionary)["radius"] = clampf(radius, 5.0, 400.0)
	return true


func set_prop_def_foot(pid: String, foot: Vector2) -> bool:
	if not prop_defs.has(pid):
		return false
	(prop_defs[pid] as Dictionary)["foot"] = Vector2(
		clampf(foot.x, 0.0, 800.0), clampf(foot.y, 0.0, 800.0))
	return true


func reset_prop_def(pid: String) -> bool:
	if not PROP_TYPES.has(pid):
		return false
	var spec: Dictionary = PROP_TYPES[pid]
	prop_defs[pid] = {
		"slices": (spec["slices"] as Array).duplicate(),
		"radius": float(spec["radius"]),
		"foot": spec.get("foot", Vector2.ZERO),
	}
	return true


func apply_prop_def_to_placed(pid: String) -> int:
	# Overwrite every placed prop of this type with the current default
	# layers + footprint. Returns the number of props touched.
	if not prop_defs.has(pid):
		return 0
	var def: Dictionary = prop_defs[pid]
	var n := 0
	for i in range(props.size()):
		var d: Dictionary = props[i]
		if String(d.get("id", "")) != pid:
			continue
		d["slices"] = ((def["slices"] as Array).duplicate())
		d["radius"] = float(def["radius"])
		d["foot"] = def.get("foot", Vector2.ZERO)
		_sync_prop_node(i)
		n += 1
	if n > 0:
		_notify_changed()
	return n


func set_prop_slices(prop_idx: int, slices: Array) -> bool:
	if prop_idx < 0 or prop_idx >= props.size():
		return false
	var clean: Array = []
	for s in slices:
		var k := String(s)
		if k in PROP_SLICE_KEYS:
			clean.append(k)
	if clean.is_empty():
		return false
	(props[prop_idx] as Dictionary)["slices"] = clean
	_sync_prop_node(prop_idx)
	_notify_changed()
	return true


func set_prop_radius(prop_idx: int, radius: float) -> bool:
	if prop_idx < 0 or prop_idx >= props.size():
		return false
	(props[prop_idx] as Dictionary)["radius"] = clampf(radius, 5.0, 400.0)
	_sync_prop_node(prop_idx)
	_notify_changed()
	return true


func set_prop_foot(prop_idx: int, foot: Vector2) -> bool:
	if prop_idx < 0 or prop_idx >= props.size():
		return false
	(props[prop_idx] as Dictionary)["foot"] = Vector2(
		clampf(foot.x, 0.0, 800.0), clampf(foot.y, 0.0, 800.0))
	_sync_prop_node(prop_idx)
	_notify_changed()
	return true


func _sync_prop_node(prop_idx: int) -> void:
	# Push the dict values into the live 2D collider node.
	if prop_idx < 0 or prop_idx >= props.size():
		return
	if prop_idx >= _prop_nodes.size():
		return
	var d: Dictionary = props[prop_idx]
	var n: Node = _prop_nodes[prop_idx]
	if not is_instance_valid(n):
		return
	if n.has_method("set_slices"):
		n.call("set_slices", d.get("slices", []))
	if n.has_method("set_trunk_radius"):
		n.call("set_trunk_radius", float(d.get("radius", PALM_RADIUS)))
	if n.has_method("set_footprint"):
		n.call("set_footprint", d.get("foot", Vector2.ZERO))


func remove_prop_at(p: Vector2) -> bool:
	var i := prop_at(p)
	if i < 0:
		return false
	props.remove_at(i)
	var n: Node = _prop_nodes[i]
	_prop_nodes.remove_at(i)
	if is_instance_valid(n):
		n.queue_free()
	_notify_changed()
	return true


func erase_at(p: Vector2) -> String:
	# Eraser priority: prop -> building -> floor -> crosswalk -> road.
	if remove_prop_at(p):
		return "prop"
	if remove_building_at(p):
		return "building"
	if remove_floor_at(p):
		return "floor"
	if remove_crosswalk_at(p):
		return "crosswalk"
	if remove_road_at(p):
		return "road"
	return ""


func _free_all_nodes() -> void:
	for n in _building_nodes + _prop_nodes:
		if is_instance_valid(n):
			(n as Node).queue_free()
	_building_nodes.clear()
	_prop_nodes.clear()


func _notify_changed() -> void:
	map_changed.emit()


# ---------------------------------------------------------------- save / load

func to_dict() -> Dictionary:
	var b: Array = []
	for d in buildings:
		var c: Color = d["color"]
		var be := {"pos": [d["pos"].x, d["pos"].y],
			"size": [d["size"].x, d["size"].y],
			"height": float(d["height"]), "color": c.to_html()}
		if d.has("points") and (d["points"] as Array).size() >= 3:
			var parr: Array = []
			for q in (d["points"] as Array):
				var v: Vector2 = q
				parr.append([v.x, v.y])
			be["points"] = parr
		b.append(be)
	var pr: Array = []
	for d in props:
		var foot_v: Vector2 = d.get("foot", Vector2.ZERO)
		pr.append({"pos": [d["pos"].x, d["pos"].y], "id": String(d["id"]),
			"rot": float(d.get("rot", 0.0)),
			"hscale": clampf(float(d.get("hscale", 1.0)), 0.5, 2.5),
			"slices": (d.get("slices", []) as Array).duplicate(),
			"radius": float(d.get("radius", PALM_RADIUS)),
			"foot": [foot_v.x, foot_v.y]})
	var rd: Array = []
	for r in roads:
		var d: Dictionary = r
		var parr: Array = []
		for p in (d["points"] as Array):
			var q: Vector2 = p
			parr.append([q.x, q.y])
		var sarr: Array = []
		for s in _normalize_sharp(d):
			sarr.append(bool(s))
		var n := _normalize_road(d)
		rd.append({"points": parr, "width": float(n["width"]), "sharp": sarr,
			"lanes": int(n["lanes"]), "center": String(n["center"]),
			"divider": String(n["divider"]), "sidewalk": String(n["sidewalk"]),
			"sidewalk_w": float(n["sidewalk_w"]),
			"layer": int(n["layer"]), "bridge": bool(n["bridge"])})
	var cw: Array = []
	for c in crosswalks:
		var cd: Dictionary = c
		cw.append({"pos": [(cd["pos"] as Vector2).x, (cd["pos"] as Vector2).y],
			"angle": float(cd.get("angle", 0.0)),
			"width": float(cd.get("width", 1000.0)),
			"length": float(cd.get("length", CROSSWALK_LENGTH_DEFAULT))})
	var fl: Array = []
	for f in floors:
		var fd: Dictionary = f
		var fe := {"pos": [(fd["pos"] as Vector2).x, (fd["pos"] as Vector2).y],
			"size": [(fd["size"] as Vector2).x, (fd["size"] as Vector2).y],
			"radius": float(fd.get("radius", FLOOR_DEFAULT_RADIUS))}
		if fd.has("points") and (fd["points"] as Array).size() >= 3:
			var fparr: Array = []
			for q in (fd["points"] as Array):
				var fv: Vector2 = q
				fparr.append([fv.x, fv.y])
			fe["points"] = fparr
		fl.append(fe)
	return {"version": 8, "roads": rd, "buildings": b, "props": pr,
		"crosswalks": cw, "floors": fl}


func save_map(path: String = SAVE_PATH) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_warning("City: cannot write " + path)
		return false
	f.store_string(JSON.stringify(to_dict(), "\t"))
	f.close()
	return true


func load_map(path: String = SAVE_PATH) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("City: bad map JSON in " + path)
		return false
	return from_dict(parsed as Dictionary)


func from_dict(d: Dictionary) -> bool:
	_free_all_nodes()
	buildings.clear()
	floors.clear()
	props.clear()
	roads.clear()
	crosswalks.clear()
	if d.has("roads"):
		for r in (d.get("roads", []) as Array):
			if typeof(r) != TYPE_DICTIONARY:
				continue
			var parr: Array = []
			for xy in (r.get("points", []) as Array):
				if xy is Array and (xy as Array).size() >= 2:
					parr.append(Vector2(float(xy[0]), float(xy[1])))
			if parr.size() >= 2:
				var sraw: Array = r.get("sharp", [])
				var sflags: Array = []
				sflags.resize(parr.size())
				for i in range(parr.size()):
					if i < sraw.size():
						sflags[i] = bool(sraw[i])
					else:
						sflags[i] = false
				# v5 attributes; missing (v4 and older) -> defaults.
				var lanes := clampi(int(r.get("lanes", 2)),
					ROAD_LANES_MIN, ROAD_LANES_MAX)
				var center := String(r.get("center", "dashed_white"))
				if not center in ROAD_CENTERS:
					center = "dashed_white"
				var divider := String(r.get("divider", "none"))
				if not divider in ROAD_DIVIDERS:
					divider = "none"
				var sidewalk := String(r.get("sidewalk", "both"))
				if not sidewalk in ROAD_SIDEWALKS:
					sidewalk = "both"
				var sww := clampf(float(r.get("sidewalk_w",
					SIDEWALK_W_DEFAULT)), SIDEWALK_W_MIN, SIDEWALK_W_MAX)
				# Grade separation (v7; older saves default to grade 0).
				var rlayer := clampi(int(r.get("layer", 0)), -5, 5)
				var rbridge := bool(r.get("bridge", false))
				roads.append({"points": parr,
					"width": clampf(float(r.get("width", ROAD_W)), 100.0, 3000.0),
					"sharp": sflags, "lanes": lanes, "center": center,
					"divider": divider, "sidewalk": sidewalk,
					"sidewalk_w": sww, "layer": rlayer, "bridge": rbridge})
	else:
		# v1 migration: avenues + rect slabs become straight 2-point roads.
		# 2-point roads are straight lines either way; store all-smooth.
		var ow := clampf(float(d.get("road_w", ROAD_W)), 100.0, 3000.0)
		for x in (d.get("road_xs", []) as Array):
			roads.append({"points": [Vector2(float(x), -EXT),
				Vector2(float(x), EXT)], "width": ow, "sharp": [false, false],
				"lanes": 2, "center": "dashed_white", "divider": "none",
				"sidewalk": "both", "sidewalk_w": SIDEWALK_W_DEFAULT})
		for y in (d.get("road_ys", []) as Array):
			roads.append({"points": [Vector2(-EXT, float(y)),
				Vector2(EXT, float(y))], "width": ow, "sharp": [false, false],
				"lanes": 2, "center": "dashed_white", "divider": "none",
				"sidewalk": "both", "sidewalk_w": SIDEWALK_W_DEFAULT})
		for r in (d.get("custom_roads", []) as Array):
			if typeof(r) != TYPE_DICTIONARY:
				continue
			var pos: Array = r.get("pos", [0, 0])
			var size: Array = r.get("size", [0, 0])
			var rr := Rect2(Vector2(float(pos[0]), float(pos[1])),
				Vector2(float(size[0]), float(size[1])))
			if rr.size.x >= rr.size.y:
				var cy := rr.position.y + rr.size.y * 0.5
				roads.append({"points": [Vector2(rr.position.x, cy),
					Vector2(rr.position.x + rr.size.x, cy)],
					"width": maxf(rr.size.y, 100.0), "sharp": [false, false],
					"lanes": 2, "center": "dashed_white", "divider": "none",
					"sidewalk": "both", "sidewalk_w": SIDEWALK_W_DEFAULT})
			else:
				var cx := rr.position.x + rr.size.x * 0.5
				roads.append({"points": [Vector2(cx, rr.position.y),
					Vector2(cx, rr.position.y + rr.size.y)],
					"width": maxf(rr.size.x, 100.0), "sharp": [false, false],
					"lanes": 2, "center": "dashed_white", "divider": "none",
					"sidewalk": "both", "sidewalk_w": SIDEWALK_W_DEFAULT})
	for cw in (d.get("crosswalks", []) as Array):
		if typeof(cw) != TYPE_DICTIONARY:
			continue
		var cpos: Array = cw.get("pos", [0, 0])
		crosswalks.append({"pos": Vector2(float(cpos[0]), float(cpos[1])),
			"angle": fposmod(float(cw.get("angle", 0.0)), 360.0),
			"width": clampf(float(cw.get("width", 1000.0)), 200.0, 4000.0),
			"length": clampf(float(cw.get("length",
				CROSSWALK_LENGTH_DEFAULT)), 120.0, 1200.0)})
	# v8 floor slabs (block sidewalks). Older saves have no key.
	for f in (d.get("floors", []) as Array):
		if typeof(f) != TYPE_DICTIONARY:
			continue
		var fpos: Array = f.get("pos", [0, 0])
		var fsize: Array = f.get("size", [2400, 2400])
		var fsx := clampf(float(fsize[0]), FLOOR_MIN_SIZE, FLOOR_MAX_SIZE)
		var fsy := clampf(float(fsize[1]), FLOOR_MIN_SIZE, FLOOR_MAX_SIZE)
		var frad := clampf(float(f.get("radius", FLOOR_DEFAULT_RADIUS)),
			0.0, minf(fsx, fsy) * 0.5)
		# v8 custom outline: world-space "points" (>= 3). Rect saves
		# have no points and load as plain rounded rects.
		var fwpts: Array = []
		if f.has("points") and f["points"] is Array:
			for xy in (f["points"] as Array):
				if xy is Array and (xy as Array).size() >= 2:
					fwpts.append(Vector2(float(xy[0]), float(xy[1])))
		if fwpts.size() >= 3:
			var frr := Rect2(fwpts[0], Vector2.ZERO)
			for q in fwpts:
				frr = frr.expand(q)
			floors.append({"pos": frr.get_center(), "size": frr.size,
				"radius": clampf(frad, 0.0,
					minf(frr.size.x, frr.size.y) * 0.5),
				"points": fwpts})
			continue
		floors.append({"pos": Vector2(float(fpos[0]), float(fpos[1])),
			"size": Vector2(fsx, fsy), "radius": frad})
	for b in (d.get("buildings", []) as Array):
		var pos: Array = b.get("pos", [0, 0])
		var size: Array = b.get("size", [1200, 1200])
		var col := Color.html(String(b.get("color", "94969e")))
		var center := Vector2(float(pos[0]), float(pos[1]))
		var bh := float(b.get("height", 250.0))
		# v6 custom outline: world-space "points" (>= 3). Old saves
		# have no points and load as plain rects.
		var wpts: Array = []
		if b.has("points") and b["points"] is Array:
			for xy in (b["points"] as Array):
				if xy is Array and (xy as Array).size() >= 2:
					wpts.append(Vector2(float(xy[0]), float(xy[1])))
		if wpts.size() >= 3:
			var cc := Vector2.ZERO
			for q in wpts:
				cc += q
			cc /= float(wpts.size())
			var loc := PackedVector2Array()
			for q in wpts:
				loc.append(q - cc)
			var bnode = BuildingScript.new()
			bnode.position = cc
			# setup() before add_child(): _rebuild() no-ops off-tree, so
			# _ready() then builds the collider exactly once instead of
			# twice (once with defaults, once with final values).
			bnode.setup_poly(loc, bh, col)
			add_child(bnode)
			var rr := Rect2(wpts[0], Vector2.ZERO)
			for q in wpts:
				rr = rr.expand(q)
			buildings.append({"pos": cc, "size": rr.size,
				"height": bh, "color": col, "points": wpts})
			_building_nodes.append(bnode)
			continue
		var bnode2 = BuildingScript.new()
		bnode2.position = center
		bnode2.setup(Vector2(float(size[0]), float(size[1])),
			float(b.get("height", 250.0)), col)
		add_child(bnode2)
		buildings.append({"pos": center,
			"size": Vector2(float(size[0]), float(size[1])),
			"height": float(b.get("height", 250.0)), "color": col})
		_building_nodes.append(bnode2)
	for p in (d.get("props", []) as Array):
		var pos2: Array = p.get("pos", [0, 0])
		var pid := String(p.get("id", "palmtree"))
		if not PROP_TYPES.has(pid):
			pid = "palmtree"
		var spec: Dictionary = PROP_TYPES[pid]
		var rot2 := fposmod(float(p.get("rot", 0.0)), 360.0)
		var center2 := Vector2(float(pos2[0]), float(pos2[1]))
		# Per-instance layer / footprint overrides (saved by to_dict).
		# Old saves without them fall back to the type defaults.
		var pslices: Array = (spec["slices"] as Array).duplicate()
		if p.has("slices") and p["slices"] is Array and not (p["slices"] as Array).is_empty():
			var clean: Array = []
			for s in (p["slices"] as Array):
				var k := String(s)
				if k in PROP_SLICE_KEYS:
					clean.append(k)
			if not clean.is_empty():
				pslices = clean
		var pradius := float(spec["radius"])
		if p.has("radius"):
			pradius = clampf(float(p["radius"]), 5.0, 400.0)
		var pfoot: Vector2 = spec.get("foot", Vector2.ZERO)
		if p.has("foot") and p["foot"] is Array and (p["foot"] as Array).size() >= 2:
			var fa: Array = p["foot"]
			pfoot = Vector2(clampf(float(fa[0]), 0.0, 800.0),
				clampf(float(fa[1]), 0.0, 800.0))
		var pnode = PropScript.new()
		pnode.position = center2
		pnode.setup(pid, pslices.duplicate(), pradius, rot2, pfoot)
		add_child(pnode)
		var phs := clampf(float(p.get("hscale", 1.0)), 0.5, 2.5)
		props.append({"pos": center2, "id": pid,
			"slices": pslices.duplicate(),
			"radius": pradius, "rot": rot2, "foot": pfoot,
			"hscale": phs})
		_prop_nodes.append(pnode)
	_notify_changed()
	return true
