extends Node2D
## City layout + invisible 2D collision.
## All visuals live in city_3d.gd as genuine 3D meshes (real sun shadows).
## This node draws nothing so the 3D world shows through; it only owns
## the street grid math and spawns StaticBody2D footprints (building.gd)
## that the 2D player collides with. Footprints match the 3D boxes 1:1.
##
## Map-editor support: curve roads, buildings and props are all mutable
## at runtime. Road/building/floor/crosswalk mutations end with
## _notify_changed(), which city_3d.gd listens to in order to rebuild the
## 3D meshes; prop-only mutations emit props_changed so the expensive
## street/tower pass and the traffic/pedestrian route rebuilds are skipped.
## Layouts persist as JSON via save_map/load_map.

signal map_changed
## Narrow prop-only edit signal (place / rotate / restyle / remove). Props
## have no road or footprint geometry, so city_3d.gd rebuilds just its
## batched Props node and traffic/pedestrians (which only follow the road
## layout) ignore the edit entirely.
signal props_changed
## A streetlight was flattened by a fast car. City3D swaps that one lamp's
## batched standing instances for a fallen pole (see knock_prop_over); the
## road / traffic / pedestrian state is unaffected.
signal prop_knocked(prop_idx: int, fall_dir: Vector2)
## A parked car was hit and handed to physics. City3D hides that car's
## batched MultiMesh instances; City spawns the dynamic RigidBody itself.
signal parked_car_knocked(spot_index: int)
## A still-parked car took bullet damage (see dent_parked_car). City3D hides
## that slot's batched quad the same way; the slot keeps its curb pose and
## stays solid, so unlike a knock it is NOT added to the knocked set and
## pedestrians keep treating it as blocked.
signal parked_car_hidden(spot_index: int)

# The shipped island/city plan is authored at 1x world scale (see
# scale_map.py and large_city.json). Horizontal map dimensions below scale by
# this factor (currently 1.0, i.e. authored units are world units); prop
# instances keep their authored size by design.
const MAP_SCALE := 1.0
const EXT = 336000.0 * MAP_SCALE # ocean plane scale (city_3d.gd draws it 4*EXT across)
const EDGE = 304000.0 * MAP_SCALE # island outer edge (blocks clamp here)
const ISLAND_MARGIN := 0.0 # gameplay inset from the waterline; 0 = feet can touch the surf
const BEACH_WIDTH := 6400.0 * MAP_SCALE # sand ring width outward from the grass edge
const ROAD_W = 2280.0 * MAP_SCALE # wide avenues so the player (~40px) reads as small
const ROAD_X = [-4800.0 * MAP_SCALE, 4800.0 * MAP_SCALE]
const ROAD_Y = [-4800.0 * MAP_SCALE, 4800.0 * MAP_SCALE]
const PLAZA_R = 1320.0 * MAP_SCALE # open spawn plaza in the middle block

const SAVE_PATH := "user://von_city_map.json"
# Shipped procedural city: boot map when no user save exists yet,
# e.g. first run or the web export (fresh browser profile = empty user://).
const DEFAULT_MAP_PATH := "res://large_city.json"
# Bump when the shipped default city changes shape. Older user saves are
# backed up (not deleted) so a returning player still sees the new map
# instead of yesterday's auto-save hiding it forever.
const DEFAULT_MAP_VERSION := 15

const ROOFS = [
	Color(0.58, 0.59, 0.62), # concrete gray
	Color(0.66, 0.52, 0.42), # brick tan
	Color(0.5, 0.57, 0.62), # blue gray
	Color(0.6, 0.58, 0.5), # sand
	Color(0.52, 0.55, 0.5), # sage
]

const BuildingScript := preload("res://building.gd")
const PropScript := preload("res://prop.gd")
const ParkedCarScript := preload("res://parked_car.gd")
const MAX_DYNAMIC_PARKED := 48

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
# Slice stack for the modern streetlight (id="streetlight").
# Based on res://assets/objects/streetlight.txt bottom->top: 14x sl-1 pole
# shaft + sl-3 cobra head with a warm lens. The shipped stack drops the
# original 2x sl-2 arm stamps because the sl-3 art already carries the full
# cobra arm (so the old stamps only added two redundant flat layers). The
# dark steel art is pre-balanced, so city_3d.gd renders sl-* untinted
# (unlike st-*). Custom stacks may still use sl-2 stamps.
const STREET_SLICES: Array = [
	"sl-1", "sl-1", "sl-1", "sl-1", "sl-1",
	"sl-1", "sl-1", "sl-1", "sl-1", "sl-1",
	"sl-1", "sl-1", "sl-1", "sl-1",
	"sl-3",
]
const STREET_RADIUS := 30.0 # matches the low-poly plinth footprint (60 x 60)
# Slice stack for the wooden utility pole (id="utilitypole"). The shipped
# stack is 16 shaft stamp slices plus one crossarm slice; city_3d.gd collapses
# the up-1 run into a real low-poly wooden post and keeps the flat crossarm art
# (insulators, transformer can) on top, exactly like the streetlight's sl-1 /
# sl-3 split. The taller stack reads as the neighbourhood power pole next to
# the shorter modern cobra head. `rot` aims the crossarm; generated placements
# set it perpendicular to the street so the bar reads across the wire run.
const UTILITY_SLICES: Array = [
	"up-1", "up-1", "up-1", "up-1", "up-1",
	"up-1", "up-1", "up-1", "up-1", "up-1",
	"up-1", "up-1", "up-1", "up-1", "up-1",
	"up-1",
	"up-2",
]
const UTILITY_RADIUS := 40.0 # wooden post footprint; wide enough to read solid
const STOP_SLICES: Array = ["stopFront", "stopBack"] # vertical sign faces
const STOP_RADIUS := 20.0 # pole footprint; grab radius stays generous
# 2D movement footprint for the sign: the panel reads ~213px wide
# (= city_3d.gd STOP_SCALE x 53.3px svg) so the rect covers the visible
# face, not just the pole. Rotates with the prop yaw (see prop.gd).
const STOP_FOOT := Vector2(220.0, 36.0)
# Extra MUTCD panel signs (R1-2 yield, R2-1 speed, R6-1 one-way, R5-1
# do-not-enter, R4-7 keep-right). Same vertical-plane template as the stop
# sign: front face art + generic gray panel back (stopBack), pole baked into
# each *Front.svg at the project root. Art sources: Wikimedia Commons
# PD-MUTCD files (FHWA, public domain - see fetch_signs_tmp.py).
const YIELD_SLICES: Array = ["yieldFront", "yieldBack"]
const YIELD_RADIUS := 20.0
const YIELD_FOOT := Vector2(190.0, 36.0)
const SPEED25_SLICES: Array = ["speed25Front", "speed25Back"]
const SPEED25_RADIUS := 20.0
const SPEED25_FOOT := Vector2(190.0, 36.0)
const SPEED35_SLICES: Array = ["speed35Front", "speed35Back"]
const SPEED35_RADIUS := 20.0
const SPEED35_FOOT := Vector2(190.0, 36.0)
const ONEWAY_SLICES: Array = ["onewayFront", "onewayBack"]
const ONEWAY_RADIUS := 20.0
const ONEWAY_FOOT := Vector2(190.0, 36.0)
const DONOTENTER_SLICES: Array = ["donotenterFront", "donotenterBack"]
const DONOTENTER_RADIUS := 20.0
const DONOTENTER_FOOT := Vector2(190.0, 36.0)
const KEEPRIGHT_SLICES: Array = ["keeprightFront", "keeprightBack"]
const KEEPRIGHT_RADIUS := 20.0
const KEEPRIGHT_FOOT := Vector2(190.0, 36.0)

# Registered prop types for the map editor palette.
# Each entry: { name, slices, radius }. Add new slice-sets here and drop
# matching svgs in res://assets/objects/ + textures in city_3d.gd PALM_TEX.
# Panel signs ("stopsign" + the MUTCD set below) render as vertical
# double-faced planes in city_3d.gd (*Front.svg / stopBack.svg, pole
# included) instead of a flat stack.
const PROP_TYPES := {
	"palmtree": {"slices": PALM_SLICES, "radius": PALM_RADIUS},
	"avenuelamp": {"slices": LAMP_SLICES, "radius": LAMP_RADIUS},
	"streetlight": {"slices": STREET_SLICES, "radius": STREET_RADIUS},
	"utilitypole": {"slices": UTILITY_SLICES, "radius": UTILITY_RADIUS},
	"stopsign": {"slices": STOP_SLICES, "radius": STOP_RADIUS, "foot": STOP_FOOT},
	"yieldsign": {"slices": YIELD_SLICES, "radius": YIELD_RADIUS, "foot": YIELD_FOOT},
	"speed25": {"slices": SPEED25_SLICES, "radius": SPEED25_RADIUS, "foot": SPEED25_FOOT},
	"speed35": {"slices": SPEED35_SLICES, "radius": SPEED35_RADIUS, "foot": SPEED35_FOOT},
	"onewaysign": {"slices": ONEWAY_SLICES, "radius": ONEWAY_RADIUS, "foot": ONEWAY_FOOT},
	"donotenter": {"slices": DONOTENTER_SLICES, "radius": DONOTENTER_RADIUS, "foot": DONOTENTER_FOOT},
	"keepright": {"slices": KEEPRIGHT_SLICES, "radius": KEEPRIGHT_RADIUS, "foot": KEEPRIGHT_FOOT},
}
# Every slice key the layer editor can stamp. Must stay in sync with
# city_3d.gd PALM_TEX / panel-sign TEX dicts (plus matching svg files on disk).
const PROP_SLICE_KEYS: Array = [
	"pt-1", "pt-1a", "pt-2", "pt-3", "pt-4", "pt-5",
	"st-1", "st-2", "st-3",
	"sl-1", "sl-2", "sl-3",
	"up-1", "up-2",
	"stopFront", "stopBack",
	"yieldFront", "yieldBack", "speed25Front", "speed25Back",
	"speed35Front", "speed35Back", "onewayFront", "onewayBack",
	"donotenterFront", "donotenterBack", "keeprightFront", "keeprightBack",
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
const SIDEWALK_W_DEFAULT := 630.0 * MAP_SCALE
const SIDEWALK_W_MIN := 180.0 * MAP_SCALE
const SIDEWALK_W_MAX := 1800.0 * MAP_SCALE
# Sidewalk placement math shared with city_3d.gd: width multiplier and a
# small negative curb gap. Sidewalks are the RAISED layer (above the road
# and the floor slabs), so the tuck only needs to hide the seam; a deep
# underlap would paint concrete across the outer road edge line.
const SIDEWALK_WIDEN := 1.25
const SIDEWALK_GAP := -12.0 * MAP_SCALE
# Extra asphalt shoulder grown OUTSIDE each road's authored `width`, per
# side. The roadway, curbs, junction corners, zebras, sidewalks and their
# masks measure from width/2 + ROAD_SHOULDER_W; lane paint and the traffic
# lane graph stay on the authored width, so the road grows outward without
# eating into the painted carriageway. city_3d.gd's EDGE_INSET puts the
# outer edge line inside the authored edge, and the shoulder doubles the
# visible paint-to-curb distance (60px + 60px = 120px at 1x).
const ROAD_SHOULDER_W := 60.0 * MAP_SCALE

# Parallel-parking bay per curb on urban streets. The authored road `width`
# includes both bays; `parking` is the bay width per side, so the carriageway
# stays `width - 2 * parking` wide. The asphalt shader keeps lane/edge paint
# and tire wear on that carriageway (road_asphalt.gdshader `parking_w`), and
# traffic.gd lane centres/swerves stay inside it too. Parked cars themselves
# are rebuilt from this data on every layout change (see get_parking_spots).
const ROAD_WIDTH_MIN := 100.0 * MAP_SCALE
const ROAD_WIDTH_MAX := 4200.0 * MAP_SCALE # includes both parking bays
const ROAD_PARKING_MAX := 800.0 * MAP_SCALE
const PARKING_LANE_W := 360.0 * MAP_SCALE
# Dense parallel parking: one slot per car length plus a small bumper gap, so
# cars stack nose-to-tail. Empty stretches are scheduled as 1-3 car-space
# gaps every few slots instead of random per-slot occupancy.
const PARKING_PITCH := 650.0 * MAP_SCALE
const PARKING_GAP_CHANCE := 0.09
const PARKING_GAP_MIN := 1
const PARKING_GAP_MAX := 3
const PARKING_JUNCTION_CLEAR := 1300.0 * MAP_SCALE # along-road past the junction disc
const PARKING_END_CLEAR := 500.0 * MAP_SCALE
const PARKED_CAR_LENGTH := 593.75 # authored car art size (actors keep 1x)
const PARKED_CAR_WIDTH := 200.0
const PARKED_HITBOX_SHRINK := Vector2(0.86, 0.78) # matches car.gd
## Cap on bullet-dented frozen parked visuals (see dent_parked_car). Loose
## sliders have their own MAX_DYNAMIC_PARKED cap; dented visuals never move,
## so they only cost one twin each, but the count still stays bounded. Hits
## past the cap keep their spark but leave no mark.
const MAX_DENTED_PARKED := 64
const MEDIAN_W := 390.0 * MAP_SCALE # raised center strip when divider == "median"
# Horizontal run of the concrete skirt around a median island (city_3d.gd
# builds the slope). Paint and stop bars clear the whole footprint, not just
# the island top, so nothing peeks out from under the skirt.
const MEDIAN_SLOPE_RUN := 60.0 * MAP_SCALE
const MEDIAN_CLEAR_HALF := MEDIAN_W * 0.5 + MEDIAN_SLOPE_RUN
# Median run gapping (shared with city_3d.gd). Islands stop this far past a
# crossing's asphalt (grown by the nose length) and this far outside a
# crossing road's full corridor (asphalt + sidewalk fringe), so noses clear
# both the junction and the waiting zebra paint.
const MEDIAN_END_SETBACK := 100.0 * MAP_SCALE
const MEDIAN_END_MARGIN := 40.0 * MAP_SCALE
# Near-parallel roads (|tangent dot| above this) are sibling carriageways,
# never crossings, so they do not gap an avenue's medians.
const MEDIAN_PARALLEL_DOT := 0.86
const CROSSWALK_LENGTH_DEFAULT := 360.0 * MAP_SCALE # along-road depth of the zebra
const CROSSWALK_WIDEN := 1.5 # rendered bar length multiplier (matches city_3d)
const CROSSWALK_SETBACK := 480.0 * MAP_SCALE # auto zebra distance outside junction asphalt
const CROSSWALK_SUPPRESS_DIST := 700.0 * MAP_SCALE # manual entry kills auto ones nearby
const CROSSWALK_MIN_STREET_W := 900.0 * MAP_SCALE # auto zebras only on ribbons this wide;
	# 480px OSM alleys / 960px real streets become 72px / 144px after scaling.
# Junction arm incidence slack. A junction disc is stamped by a segment
# crossing of the authored centerlines, so every participating road's polyline
# passes through the junction point; a road that only grazes the (much wider)
# junction corridor can be hundreds of px off. The continuation/arm count
# proves participation against that authored centerline instead of the asphalt
# reach. Same invariant as city_3d.gd's CORNER_ARM_CENTERLINE_TOL: keep the
# two in sync (a real arm can sit a sample or a deduped crossing off the
# stored point; a grazing neighbour sits far outside it).
const JUNCTION_ARM_CENTERLINE_TOL := 25.0 * MAP_SCALE

# Filled in _ready: Array of Dictionary {pos: Vector2, size: Vector2,
# height: float, color: Color}. city_3d.gd builds one BoxMesh per entry.
var buildings: Array = []

# Placeable concrete floor slabs (block sidewalks): flat joint-free
# concrete with rounded corners, walkable (no 2D collider).
# Each: {"pos": Vector2, "size": Vector2, "radius": float (corner radius px)}.
var floors: Array = []

# Floor slab domains (shared with map_editor.gd sliders).
const FLOOR_MIN_SIZE := 200.0 * MAP_SCALE
const FLOOR_MAX_SIZE := 8000.0 * MAP_SCALE
const FLOOR_DEFAULT_SIZE := Vector2(2400.0, 2400.0) * MAP_SCALE
const FLOOR_DEFAULT_RADIUS := 320.0 * MAP_SCALE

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
# 2D collision feet for the procedurally parked cars. Visuals are batched by
# city_3d.gd from the same spot list (see get_parking_spots); these bodies are
# the gameplay layer so the player/vehicles/bullets treat a parked car as a
# solid obstacle. Rebuilt whenever the road layout signature changes.
var _parking_nodes: Array = []
var _parking_spots: Array = []
var _parking_sig := -1
# Physics cars spawned when a static parked blocker is hit, and the set of
# slots already converted (so a pile-up does not spawn duplicates).
var _parked_dynamic: Array = []
var _parked_knocked := {}
# Pending crash dents for deferred dynamic spawns: spot -> {contact, impact,
# from}. The freeing hit lands while the physics server is flushed, so the
# body spawns a frame later and applies this dent on arrival.
var _pending_parked_dent := {}
# Shared sampled road frame (polylines, junctions, crosswalks, median runs).
# Sampling/junction search is the expensive part of a map build; City3D
# reads this cache so it never computes it twice.
var _road_frame: Dictionary = {}
var _road_frame_dirty := true
var _road_sig := 0
# Lightweight sampled centerlines for hover/erase/crosswalk-snap queries.
# These used to resample every road on every call, which dominated the map
# editor's per-frame cost (~20 ms in road_at alone on the shipped island).
# Rebuilt only when the layout signature or the requested step changes.
var _road_hit_cache: Array = []
var _road_hit_sig := -1
var _road_hit_step := 0.0
## When false, _ready() does not auto-load the save/shipped map; a harness
## (profile_load.gd) loads its own map next. Gameplay leaves this true.
var autoload_default := true


func _ready() -> void:
	_init_prop_defs()
	if not autoload_default:
		map_ready = true
		return
	# Auto-load the last saved map so edits survive restarts. Saves from
	# an older shipped city are copied aside first, so upgrading the
	# default map does not get silently hidden by a stale auto-save.
	if FileAccess.file_exists(SAVE_PATH):
		if _map_file_version(SAVE_PATH) >= DEFAULT_MAP_VERSION:
			if load_map(SAVE_PATH):
				map_ready = true
				return
		else:
			_backup_stale_save()
	# No current save: start from the shipped procedural city instead
	# of a blank canvas.
	if FileAccess.file_exists(DEFAULT_MAP_PATH):
		if load_map(DEFAULT_MAP_PATH):
			map_ready = true
			return
	# Last resort: the shipped map is missing or unreadable (e.g. an
	# export filter dropped it). Prefer the player's older save over a
	# blank island; the layout is still playable even if it is not the
	# current default.
	if FileAccess.file_exists(SAVE_PATH):
		if load_map(SAVE_PATH):
			map_ready = true
			return
	_spawn_default()
	map_ready = true


func _map_file_version(path: String) -> int:
	# Reads only _meta.map_version from a map JSON. Saves written by
	# to_dict() now stamp DEFAULT_MAP_VERSION; old saves read as 0.
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return 0
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		return 0
	var meta: Variant = (parsed as Dictionary).get("_meta", {})
	if typeof(meta) != TYPE_DICTIONARY:
		return 0
	return int((meta as Dictionary).get("map_version", 0))


func _backup_stale_save() -> void:
	# Preserve the old layout next to the live save instead of deleting
	# player work. The next editor Save() stamps the current version.
	var backup := "%s.pre_v%d.bak" % [SAVE_PATH, DEFAULT_MAP_VERSION]
	var src := ProjectSettings.globalize_path(SAVE_PATH)
	var dst := ProjectSettings.globalize_path(backup)
	if DirAccess.copy_absolute(src, dst) == OK:
		push_warning("City: backed up older map to " + backup)
	else:
		push_warning("City: could not back up older map " + SAVE_PATH)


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


## Shared centerline cleanup for the asphalt ribbon and every derived layer
## (sidewalks, medians): dedup plus sharp-joint fold-zone decimation.
## city_3d.gd must build every derived layer from the SAME path;
## when the ribbon cut corners and the derived strips did not, asphalt and
## sidewalks/medians diverged on curves.
## `extra` widens the fold zone to the widest derived layer (sidewalk
## outer edge ≈ hw + sw + GAP), so sidewalk inner corners do not
## self-overlap (bow-tie quads, z-fight shimmer) while the asphalt looks
## clean. The decimation zone is capped at one effective half-width plus
## the margin: a near-180-degree kink (spline artifact on unevenly spaced
## OSM nodes, or a true hairpin) must only clear its local neighborhood.
static func clean_road_path(pts: PackedVector2Array, width: float,
		extra: float = 0.0) -> PackedVector2Array:
	if pts.size() < 2:
		return pts
	var clean := PackedVector2Array()
	for q in pts:
		if clean.is_empty() or clean[clean.size() - 1].distance_to(q) > 1.0:
			clean.append(q)
	if clean.size() < 2:
		return clean
	var hw := width * 0.5
	var eff_hw := hw + maxf(0.0, extra)
	var n := clean.size()
	# Per-segment tangents.
	var tang: Array = []
	for i in range(n - 1):
		var d: Vector2 = clean[i + 1] - clean[i]
		tang.append(d.normalized())
	# Turn angle at each interior sample.
	var turn: Array = []
	turn.resize(n)
	for i in range(n):
		turn[i] = 0.0
	for i in range(1, n - 1):
		var a: Vector2 = tang[i - 1]
		var b: Vector2 = tang[i]
		turn[i] = absf(a.angle_to(b))
	# Decimate samples trapped in a sharp joint's fold zone. Joints
	# themselves (and both endpoints) are always kept; a joint-to-joint
	# strip is exactly the straight segment, so zigzags stay valid.
	var keep: Array = []
	keep.resize(n)
	for i in range(n):
		keep[i] = true
	for i in range(1, n - 1):
		if float(turn[i]) > deg_to_rad(20.0):
			var zone := minf(eff_hw * tan(float(turn[i]) * 0.5) + 80.0, eff_hw + 80.0)
			for j in range(1, n - 1):
				if j != i and not bool(turn[j] > deg_to_rad(20.0)):
					if clean[j].distance_to(clean[i]) < zone:
						keep[j] = false
	var path := PackedVector2Array()
	for i in range(n):
		if bool(keep[i]):
			path.append(clean[i])
	if path.size() < 2:
		path = clean
	return path


func dist_to_polyline(p: Vector2, pts: PackedVector2Array) -> float:
	# True segment distance (not just nearest sample point): crosswalk
	# incidence and editor snapping must see the road between samples.
	if pts.is_empty():
		return 1e20
	if pts.size() == 1:
		return p.distance_to(pts[0])
	var best := 1e20
	for i in range(pts.size() - 1):
		var q := Geometry2D.get_closest_point_to_segment(p, pts[i], pts[i + 1])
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
		var pts := sample_curve(d["points"] as Array, step, _normalize_sharp(d))
		out.append({"pts": pts, "cum": cumulative_lengths(pts),
			"width": float(n["width"]), "parking": float(n["parking"]),
			"lanes": int(n["lanes"]),
			"center": String(n["center"]), "divider": String(n["divider"]),
			"sidewalk": String(n["sidewalk"]),
			"sidewalk_w": float(n["sidewalk_w"]),
			"layer": int(n["layer"]), "bridge": bool(n["bridge"]),
			"oneway": bool(n["oneway"]),
			"oneway_dir": int(n["oneway_dir"])})
	return out


func get_road_polylines_cached(step: float = 60.0) -> Array:
	# [{pts: PackedVector2Array, width: float, bounds: Rect2}] per road for
	# cheap point queries (road_at, nearest_road_frame, the editor overlay).
	# The map editor asks these every frame, so sampling the whole city on
	# each call (the old behavior) made hovering cost tens of milliseconds.
	# The AABB lets a query reject far roads before the segment-distance
	# walk. Invalidated by _notify_changed's layout signature.
	if _road_hit_sig == _road_sig and is_equal_approx(_road_hit_step, step) \
			and not _road_hit_cache.is_empty():
		return _road_hit_cache
	_road_hit_sig = _road_sig
	_road_hit_step = step
	_road_hit_cache = []
	for r in roads:
		var d: Dictionary = r
		var n := _normalize_road(d)
		var pts := sample_curve(d["points"] as Array, step, _normalize_sharp(d))
		var bounds := Rect2()
		if not pts.is_empty():
			bounds = Rect2(pts[0], Vector2.ZERO)
			for v in pts:
				bounds = bounds.expand(v)
		_road_hit_cache.append({"pts": pts,
			"width": float(n["width"]),
			"parking": float(n["parking"]),
			"bounds": bounds})
	return _road_hit_cache


## Cumulative arclength per vertex (total = last element), cached on each
## polyline so per-junction projection reports an arc position from a single
## nearby segment instead of walking the whole road.
static func cumulative_lengths(pts: PackedVector2Array) -> PackedFloat32Array:
	var cum := PackedFloat32Array()
	cum.resize(pts.size())
	for i in range(1, pts.size()):
		cum[i] = cum[i - 1] + pts[i - 1].distance_to(pts[i])
	return cum


func get_junctions(step: float = 60.0) -> Array:
	# Wrapper kept for compatibility; the 3D builder uses the faster
	# get_junctions_for() to reuse its already-sampled polylines.
	return get_junctions_for(get_road_polylines(step))


func get_junctions_for(polys: Array, seg_idx: Dictionary = {}) -> Array:
	# Pairwise ribbon crossings (self-crossings skipped), deduped on a
	# 150px grid: [{pos: Vector2, half: float, layer: int}].
	# `half` = asphalt half-width (junction disc).
	# Near-parallel pairs (< 20 deg) are not crossings: OSM block splits
	# touch end-to-end mid-block, and dual carriageways overlap.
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
	# Hot-loop packing: segments live in parallel packed arrays (no
	# per-segment Dictionaries) and road layer/half are pre-extracted once,
	# so the ~3M pair tests do indexed array reads instead of ~6M nested
	# Dictionary lookups. Same pairs, same intersections, far less GDScript.
	var found: Dictionary = {}
	if polys.is_empty():
		return []
	var rcount := polys.size()
	var road_layer := PackedInt32Array()
	var road_half := PackedFloat32Array()
	road_layer.resize(rcount)
	road_half.resize(rcount)
	for ri in range(rcount):
		var rd: Dictionary = polys[ri]
		road_layer[ri] = int(rd.get("layer", 0))
		# Asphalt half-width: the disc/junction math covers the shoulder the
		# 3D ribbon adds outside the authored width (see ROAD_SHOULDER_W).
		road_half[ri] = float(rd["width"]) * 0.5 + ROAD_SHOULDER_W
	if seg_idx.is_empty():
		seg_idx = build_segment_index(polys)
	var seg_a: PackedVector2Array = seg_idx["a"]
	var seg_b: PackedVector2Array = seg_idx["b"]
	var seg_road: PackedInt32Array = seg_idx["road"]
	var seg_rects: Array = seg_idx["rects"]
	var cross_cell := CROSS_CELL
	var grid: Dictionary
	if seg_idx.has("cross_grid"):
		grid = seg_idx["cross_grid"]
	else:
		# Hand-built index without the crossing grid: fall back to the
		# 2000px point grid, keeping the cell size in sync with it.
		grid = seg_idx["grid"]
		cross_cell = SEG_CELL
	var scount := int(seg_idx["count"])
	for s in range(scount):
		var sa := seg_a[s]
		var sb := seg_b[s]
		var sroad := seg_road[s]
		# Layer fast-path: segments carry their road's layer so
		# different-grade pairs skip before any geometry work.
		var slayer := road_layer[sroad]
		var shalf := road_half[sroad]
		# Inline single-cell grid walk (no per-call Array duplicate): a
		# crossing point is inside both segments' rects, hence in a shared
		# cell, so all candidates live in the cells this rect touches.
		var sr: Rect2 = seg_rects[s]
		var gx0 := int(floor(sr.position.x / cross_cell))
		var gy0 := int(floor(sr.position.y / cross_cell))
		var gx1 := int(floor((sr.position.x + sr.size.x) / cross_cell))
		var gy1 := int(floor((sr.position.y + sr.size.y) / cross_cell))
		for gx in range(gx0, gx1 + 1):
			for gy in range(gy0, gy1 + 1):
				var cell: Variant = grid.get(Vector2i(gx, gy))
				if cell == null:
					continue
				for t in (cell as Array):
					if t <= s:
						continue # each unordered pair once (seg order == road order)
					var troad := seg_road[t]
					if troad == sroad:
						continue # self-crossings skipped
					if road_layer[troad] != slayer:
						continue # grade-separated: overpass, not an intersection
					var ta := seg_a[t]
					var tb := seg_b[t]
					var hit = seg_intersection(sa, sb, ta, tb)
					if hit != null:
						# Near-parallel pairs are not intersections: OSM splits a
						# straight street into one way per block, so consecutive
						# collinear ways only touch end-to-end mid-block (or run
						# overlapping as dual carriageways). Stamping a junction
						# disc there cuts paint gaps, fillets and zebras into a
						# straight road. Require a real crossing angle
						# (>= 20 deg, i.e. |cross| >= sin(20 deg) ~= 0.342).
						var d1: Vector2 = sb - sa
						var d2: Vector2 = tb - ta
						if d1.length_squared() < 0.000001 \
								or d2.length_squared() < 0.000001:
							continue
						if absf(d1.normalized().cross(d2.normalized())) < 0.342:
							continue
						var hp: Vector2 = hit
						var half := maxf(shalf, road_half[troad])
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
	var out: Array = found.values()
	# A crossing stamped by two road *ends* is usually a continuation:
	# OSM ways and procedural scenic loops are split into one polyline per
	# block/arc, so consecutive pieces touch end-to-end mid-street. Those
	# bends are not intersections: they get no zebras, no stop-line gaps
	# and no random turn decisions. Count the actual arms at each disc
	# (1 per terminating road, 2 per road passing through); a real
	# intersection has at least three. Corner fillets still use the
	# returned disc so the asphalt outside a bend stays connected.
	for j in out:
		var jd: Dictionary = j
		jd["continuation"] = _junction_arm_count(polys, seg_idx,
			jd["pos"]) < 3
	return out


func _junction_arm_count(polys: Array, seg_idx: Dictionary,
		jp: Vector2) -> int:
	# Incidence is exact: the junction center sits on the authored centerline
	# of every road that stamped it, so a road farther than the sampling slack
	# is a neighbour that merely grazes the junction corridor (a parallel
	# street or a wide avenue across the block) and must not add arms. The old
	# `half + 300` reach counted those grazes, which inflated the arm count
	# and hid real continuation bends (split ways / scenic loops) behind a
	# fake intersection. Query the shared segment index with the tolerance as
	# the reach, so cost stays proportional to the segments at the junction.
	var arms := 0
	var tol2 := JUNCTION_ARM_CENTERLINE_TOL * JUNCTION_ARM_CENTERLINE_TOL
	for e in _project_roads_at(jp, polys, seg_idx, JUNCTION_ARM_CENTERLINE_TOL):
		if float(e["d2"]) > tol2:
			continue
		var at_end := bool(e["at_end"])
		arms += 1 if at_end else 2
	return arms


## Closest centerline frame to p: d2, arc s, tangent, point, at_end,
## end_sign (+1 when the junction sits at the path start, -1 at the end).
func _project_road(p: Vector2, pts: PackedVector2Array) -> Dictionary:
	var best := {
		"d2": INF, "s": 0.0, "tangent": Vector2.RIGHT,
		"point": pts[0] if not pts.is_empty() else p,
		"at_end": false, "end_sign": 0, "total": 0.0}
	if pts.size() < 2:
		return best
	# Single pass: `cum` is the arclength up to the current segment, so the
	# closest segment's arc position is known without a separate total pass
	# (this runs for every incident road at every junction, so the removed
	# pass was a measurable share of the frame build).
	var cum := 0.0
	var total := 0.0
	var best_d2 := INF
	var best_s := 0.0
	var best_t := Vector2.RIGHT
	var best_q := pts[0]
	for i in range(pts.size() - 1):
		var a := pts[i]
		var b := pts[i + 1]
		var q := Geometry2D.get_closest_point_to_segment(p, a, b)
		var d2 := p.distance_squared_to(q)
		if d2 < best_d2:
			best_d2 = d2
			best_q = q
			var seg := a.distance_to(b)
			var t := 0.0
			if seg > 0.001:
				t = clampf((q - a).dot(b - a) / (seg * seg), 0.0, 1.0)
			best_s = cum + t * seg
			best_t = Vector2.RIGHT
			if seg > 0.5:
				best_t = (b - a) / seg
		total += a.distance_to(b)
		cum = total
	var tol := 150.0
	var at_end := false
	var end_sign := 0
	var closed := pts[0].distance_to(pts[pts.size() - 1]) < 2.0
	if not closed:
		if best_q.distance_to(pts[0]) <= tol:
			at_end = true
			end_sign = 1
		elif best_q.distance_to(pts[pts.size() - 1]) <= tol:
			at_end = true
			end_sign = -1
	best["d2"] = best_d2
	best["s"] = best_s
	best["tangent"] = best_t
	best["point"] = best_q
	best["at_end"] = at_end
	best["end_sign"] = end_sign
	best["total"] = total
	return best


## Point on a polyline at arc distance s (clamped).
func _point_at_road_s(pts: PackedVector2Array, s: float) -> Dictionary:
	# {point, tangent}
	if pts.size() < 2:
		return {"point": pts[0] if not pts.is_empty() else Vector2.ZERO,
			"tangent": Vector2.RIGHT}
	var accum := 0.0
	var last_t := Vector2.RIGHT
	for i in range(pts.size() - 1):
		var a := pts[i]
		var b := pts[i + 1]
		var seg := a.distance_to(b)
		var d := b - a
		if seg > 0.5:
			last_t = d / seg
		if s <= accum + seg:
			var t := 0.0
			if seg > 0.001:
				t = clampf((s - accum) / seg, 0.0, 1.0)
			return {"point": a.lerp(b, t), "tangent": last_t}
		accum += seg
	return {"point": pts[pts.size() - 1], "tangent": last_t}


## Packed shared segment index for the frame build. One record per polyline
## segment: endpoints, owning road, local vertex index and a 2000px cell
## grid. get_junctions_for() uses it for crossing pairs, and every junction
## query (arm count, crosswalks) uses it to find nearby centerlines instead
## of scanning whole-road AABBs + full projections.
## {a, b: PackedVector2Array, road, local: PackedInt32Array,
##  rects: Array[Rect2], grid: Dictionary, count: int}
static func build_segment_index(polys: Array) -> Dictionary:
	var seg_a := PackedVector2Array()
	var seg_b := PackedVector2Array()
	var seg_road := PackedInt32Array()
	var seg_local := PackedInt32Array()
	var seg_rects: Array = []
	for ri in range(polys.size()):
		var pts: PackedVector2Array = (polys[ri] as Dictionary)["pts"]
		for i in range(pts.size() - 1):
			var a := pts[i]
			var b := pts[i + 1]
			seg_a.append(a)
			seg_b.append(b)
			seg_road.append(ri)
			seg_local.append(i)
			seg_rects.append(Rect2(a, Vector2.ZERO).expand(b))
	var grid := {}
	# Finer grid used only by the crossing search: 60px-sampled road
	# segments are much smaller than a SEG_CELL query cell, and a dense
	# downtown cell holds ~100+ segments, so the pair loop used to test
	# ~3M candidates. A 700px crossing grid holds a handful per cell while
	# still guaranteeing both segments of a crossing share the cell that
	# contains the crossing point (each segment is inserted into every
	# cell its AABB touches). Point queries keep the 2000px SEG_CELL so
	# their 2x2 cell walk stays cheap.
	var cross_grid := {}
	for si in range(seg_a.size()):
		for key in cells_for_rect(seg_rects[si], SEG_CELL):
			if not grid.has(key):
				grid[key] = []
			(grid[key] as Array).append(si)
		for key in cells_for_rect(seg_rects[si], CROSS_CELL):
			if not cross_grid.has(key):
				cross_grid[key] = []
			(cross_grid[key] as Array).append(si)
	return {"a": seg_a, "b": seg_b, "road": seg_road, "local": seg_local,
		"rects": seg_rects, "grid": grid, "cross_grid": cross_grid,
		"count": seg_a.size()}


## Public wrapper for the pause-map road graph (road_path.gd), which needs the
## same nearest-centerline-per-road projections the junction/crosswalk passes
## use. Keep the implementation in _project_roads_at.
static func project_roads_at(p: Vector2, polys: Array, idx: Dictionary,
		reach: float) -> Array:
	return _project_roads_at(p, polys, idx, reach)


## Nearest centerline frame per road for roads passing within `reach` of p.
## Uses the shared segment index so cost scales with nearby segments, not
## with road length (a 10 000px avenue used to cost a full polyline walk
## for every junction it touched). Entries match _project_road(): idx, d2,
## s, tangent, point, at_end, end_sign, total, half.
static func _project_roads_at(p: Vector2, polys: Array, idx: Dictionary,
		reach: float) -> Array:
	var out: Array = []
	if reach <= 0.0 or polys.is_empty():
		return out
	var seg_a: PackedVector2Array = idx["a"]
	var seg_b: PackedVector2Array = idx["b"]
	var seg_road: PackedInt32Array = idx["road"]
	var seg_local: PackedInt32Array = idx["local"]
	var seg_rects: Array = idx["rects"]
	var proj_cell := CROSS_CELL
	var grid: Dictionary
	if idx.has("cross_grid"):
		grid = idx["cross_grid"]
	else:
		grid = idx["grid"]
		proj_cell = SEG_CELL
	var by_road := {}
	var x0 := int(floor((p.x - reach) / proj_cell))
	var y0 := int(floor((p.y - reach) / proj_cell))
	var x1 := int(floor((p.x + reach) / proj_cell))
	var y1 := int(floor((p.y + reach) / proj_cell))
	var reach2 := reach * reach
	for cx in range(x0, x1 + 1):
		for cy in range(y0, y1 + 1):
			var cell: Variant = grid.get(Vector2i(cx, cy))
			if cell == null:
				continue
			for si in (cell as Array):
				# Cheap AABB lower bound before the native closest-point
				# call: a 2000px cell holds hundreds of segments but only a
				# few are within `reach`, and the exact call is the bulk of
				# the per-junction/arm/crosswalk cost.
				var sr: Rect2 = seg_rects[si]
				var bdx := 0.0
				if p.x < sr.position.x:
					bdx = sr.position.x - p.x
				elif p.x > sr.position.x + sr.size.x:
					bdx = p.x - (sr.position.x + sr.size.x)
				var bdy := 0.0
				if p.y < sr.position.y:
					bdy = sr.position.y - p.y
				elif p.y > sr.position.y + sr.size.y:
					bdy = p.y - (sr.position.y + sr.size.y)
				if bdx * bdx + bdy * bdy > reach2:
					continue
				var a := seg_a[si]
				var b := seg_b[si]
				var q := Geometry2D.get_closest_point_to_segment(p, a, b)
				var d2 := p.distance_squared_to(q)
				var ri := seg_road[si]
				if by_road.has(ri):
					var ei: int = by_road[ri]
					var prev: Dictionary = out[ei]
					if d2 >= float(prev["d2"]):
						continue
					prev["d2"] = d2
					prev["point"] = q
					prev["_seg"] = si
				else:
					by_road[ri] = out.size()
					out.append({"idx": ri, "d2": d2, "point": q, "_seg": si})
	# Resolve arc position / tangent / endpoint flags from the winning
	# segment and the road's cached cumulative lengths.
	for e in out:
		var ri := int((e as Dictionary)["idx"])
		var pd: Dictionary = polys[ri]
		var pts: PackedVector2Array = pd["pts"]
		var si := int((e as Dictionary)["_seg"])
		var a := seg_a[si]
		var b := seg_b[si]
		var seg := a.distance_to(b)
		var t := 0.0
		if seg > 0.001:
			var q: Vector2 = e["point"]
			t = clampf((q - a).dot(b - a) / (seg * seg), 0.0, 1.0)
		var cum: PackedFloat32Array = pd.get("cum", PackedFloat32Array())
		if cum.size() != pts.size():
			cum = cumulative_lengths(pts)
		var local := seg_local[si]
		e["s"] = float(cum[local]) + t * seg
		e["total"] = float(cum[cum.size() - 1])
		e["tangent"] = Vector2.RIGHT if seg <= 0.5 else (b - a) / seg
		# Asphalt half-width (authored half + outward shoulder): every
		# corridor/incidence query that asks "does this point sit on the
		# road" must include the shoulder the 3D ribbon paints.
		e["half"] = float(pd["width"]) * 0.5 + ROAD_SHOULDER_W
		var at_end := false
		var end_sign := 0
		var q2: Vector2 = e["point"]
		if pts[0].distance_to(pts[pts.size() - 1]) >= 2.0:
			if q2.distance_to(pts[0]) <= 150.0:
				at_end = true
				end_sign = 1
			elif q2.distance_to(pts[pts.size() - 1]) <= 150.0:
				at_end = true
				end_sign = -1
		e["at_end"] = at_end
		e["end_sign"] = end_sign
		e.erase("_seg")
	return out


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
const SPATIAL_CELL := 8000.0 * MAP_SCALE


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
const SEG_CELL := 2000.0 * MAP_SCALE
## Crossing-pair grid cell (see build_segment_index). Smaller than SEG_CELL
## so a dense road grid proposes far fewer segment pairs.
const CROSS_CELL := 700.0 * MAP_SCALE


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
static var _island_cache: Array = []
static var _beach_cache: Array = []


## Point-in-polygon for gameplay at island-scale coordinates.
##
## Do NOT use Geometry2D.is_point_in_polygon() for the island/beach tests:
## it casts its test segment toward a fixed bounding-box corner and runs the
## segment math in float32. At the map's ~1.5e5px extents that ray can graze
## a distant vertex and count (or miss) the crossing, so isolated interior
## points come back "outside". clamp_to_island() then projected the player
## to the nearest shoreline, which read as a random teleport to the edge of
## the map. This crossing-number test keeps its intermediates in GDScript
## doubles and uses the half-open (yi > py) != (yj > py) rule, so a vertex
## lying exactly on the test line is still counted once.
static func point_in_polygon(p: Vector2, poly: PackedVector2Array) -> bool:
	var n := poly.size()
	if n < 3:
		return false
	var inside := false
	var j := n - 1
	for i in range(n):
		var a := poly[i]
		var b := poly[j]
		if (a.y > p.y) != (b.y > p.y):
			var x := (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
			if p.x < x:
				inside = not inside
		j = i
	return inside


static func island_polygons() -> Array:
	# One ring per landmass (main island first). The shipped SVG is an
	# archipelago, so every walkability/visual test below scans all of them.
	if _island_cache.is_empty():
		_island_cache = IslandShape.polygons()
	return _island_cache


static func island_polygon() -> PackedVector2Array:
	# Main island only; kept for callers (generators, probes) that expect one
	# outline. Gameplay code should use island_polygons().
	var all := island_polygons()
	return all[0] if not all.is_empty() else PackedVector2Array()


static func is_on_island(p: Vector2) -> bool:
	for poly in island_polygons():
		if point_in_polygon(p, poly):
			return true
	return false


# The beach is a true geometric offset of the grass edge via
# Geometry2D.offset_polygon (Clipper): narrow inlets are filled and
# sharp corners get clean joins instead of the spikes that uniform
# centroid scaling produces.
static func offset_polygons_outward(poly: PackedVector2Array,
		dist: float) -> Array:
	if poly.size() < 3 or dist <= 0.0:
		return [poly]
	var rings: Array = Geometry2D.offset_polygon(poly, dist,
		Geometry2D.JOIN_MITER)
	if rings.is_empty():
		return [poly]
	return rings


static func offset_polygon_outward(poly: PackedVector2Array,
		dist: float) -> PackedVector2Array:
	# Largest outward ring for a single island (kept for one-outline callers).
	var rings := offset_polygons_outward(poly, dist)
	var best: PackedVector2Array = rings[0]
	var best_a := 0.0
	for r in rings:
		var a := absf(_signed_area(r))
		if a > best_a:
			best_a = a
			best = r
	return best


## Boolean union of overlapping offset rings. Tiny islets sit close enough
## that their sand rings can touch; merging them into one outline avoids two
## coplanar beach caps z-fighting over the overlap.
static func _union_outlines(rings: Array) -> Array:
	var out: Array = []
	for r in rings:
		var add: PackedVector2Array = r
		var keep: Array = []
		for existing in out:
			var res: Array = Geometry2D.merge_polygons(existing, add)
			if res.size() == 1:
				add = res[0]
			else:
				# Disjoint: merge_polygons hands both back unchanged.
				keep.append(existing)
		keep.append(add)
		out = keep
	return out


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


static func beach_polygons() -> Array:
	if _beach_cache.is_empty():
		var rings: Array = []
		for poly in island_polygons():
			for r in offset_polygons_outward(poly, BEACH_WIDTH):
				if r.size() >= 3:
					rings.append(r)
		_beach_cache = _union_outlines(rings)
	return _beach_cache


static func beach_polygon() -> PackedVector2Array:
	# Main island beach only; kept for one-outline callers.
	var all := beach_polygons()
	var best := PackedVector2Array()
	var best_a := 0.0
	for r in all:
		var a := absf(_signed_area(r))
		if a > best_a:
			best_a = a
			best = r
	return best


static func is_on_beach(p: Vector2) -> bool:
	# Walkable ground: grass plus the sand ring, i.e. inside a beach edge.
	for poly in beach_polygons():
		if point_in_polygon(p, poly):
			return true
	return false


static func is_on_walkable(p: Vector2) -> bool:
	return is_on_beach(p)


static func closest_point_on_island(p: Vector2) -> Vector2:
	# Nearest point on (or inside) any landmass shoreline: closest projection
	# onto any polygon edge. Callers inset by ISLAND_MARGIN to stay dry.
	var polys := island_polygons()
	if polys.is_empty():
		return p
	for poly in polys:
		if point_in_polygon(p, poly):
			return p
	var best: Vector2 = polys[0][0]
	var best_d := 1e30
	for poly in polys:
		for i in range(poly.size()):
			var a: Vector2 = poly[i]
			var b: Vector2 = poly[(i + 1) % poly.size()]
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
	var polys := beach_polygons()
	if polys.is_empty():
		return p
	# Determine which landmass contains p first, so the correction is drawn
	# to that island's own waterline (not a nearer island across a channel).
	var home: PackedVector2Array = PackedVector2Array()
	for poly in polys:
		if point_in_polygon(p, poly):
			home = poly
			break
	var scan: Array = [home] if not home.is_empty() else polys
	var shore: Vector2 = scan[0][0]
	var best_d2 := 1e30
	for poly in scan:
		for i in range(poly.size()):
			var a: Vector2 = poly[i]
			var b: Vector2 = poly[(i + 1) % poly.size()]
			var q := Geometry2D.get_closest_point_to_segment(p, a, b)
			var dd := p.distance_squared_to(q)
			if dd < best_d2:
				best_d2 = dd
				shore = q
	var inside := not home.is_empty()
	var dist := sqrt(best_d2)
	if not inside and dist > BEACH_WIDTH * 1.5:
		# A point this far from the beach boundary is not a shallow step into
		# the surf: it is either deep inland or deep out at sea. The beach
		# ring must contain the whole island, so if the island test says land
		# here, a beach-classification glitch must never project it to the
		# far shoreline. (A real offshore point fails this and still clamps.)
		if is_on_island(p):
			inside = true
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
			# AABB prefilter: the dev inspector calls this every frame and the
			# map editor on hover. A custom outline's `pos` is its centroid,
			# not its bbox centre, so derive the box from the points.
			var poly := PackedVector2Array(d["points"] as Array)
			var lo: Vector2 = poly[0]
			var hi: Vector2 = poly[0]
			for q in poly:
				lo = Vector2(minf(lo.x, q.x), minf(lo.y, q.y))
				hi = Vector2(maxf(hi.x, q.x), maxf(hi.y, q.y))
			if p.x < lo.x or p.y < lo.y or p.x > hi.x or p.y > hi.y:
				continue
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


## Dev-mode wall texture folder for a building (see building_texture.gd).
## Stored in the building dict so an F5 save preserves it; the folder itself
## lives under user:// and is machine-local. Deliberately does NOT emit
## map_changed: City3D refreshes just its Towers node, not the whole city.
func set_building_texture(i: int, texture_dir: String) -> bool:
	if i < 0 or i >= buildings.size():
		return false
	var d: Dictionary = buildings[i]
	if texture_dir.is_empty():
		d.erase("texture")
	else:
		d["texture"] = texture_dir
	return true


func get_building_texture(i: int) -> String:
	if i < 0 or i >= buildings.size():
		return ""
	return String((buildings[i] as Dictionary).get("texture", ""))


func prop_at(p: Vector2) -> int:
	var best := -1
	var best_d := 1e20
	for i in range(props.size()):
		var d: Dictionary = props[i]
		var pos: Vector2 = d["pos"]
		var rad: float = maxf(float(d.get("radius", PALM_RADIUS)), 120.0 * MAP_SCALE)
		var dist := pos.distance_to(p)
		if dist <= rad and dist < best_d:
			best_d = dist
			best = i
	return best


func road_at(p: Vector2) -> int:
	# Nearest road whose ribbon (plus grab tolerance) contains p. Runs on
	# every editor frame while the Road tool hovers, so use the cached
	# centerlines and reject far roads by AABB before the distance walk.
	var best := -1
	var best_d := 1e20
	var polys := get_road_polylines_cached(60.0)
	for i in range(polys.size()):
		var e: Dictionary = polys[i]
		var reach := float(e["width"]) * 0.5 + ROAD_SHOULDER_W + 60.0 * MAP_SCALE
		if not (e["bounds"] as Rect2).grow(reach).has_point(p):
			continue
		var dist := dist_to_polyline(p, e["pts"] as PackedVector2Array)
		if dist <= reach and dist < best_d:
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
	# crosswalks with the road's heading and span by default; the armed
	# ghost calls this every frame, so it shares the cached centerlines.
	var best_d := 1e20
	var best: Array = []
	for e in get_road_polylines_cached(step):
		var pts: PackedVector2Array = e["pts"]
		if pts.size() < 2:
			continue
		var w := float(e["width"]) + ROAD_SHOULDER_W * 2.0
		if not (e["bounds"] as Rect2).grow(w * 0.5 + 800.0).has_point(p):
			continue
		for i in range(pts.size() - 1):
			var q := Geometry2D.get_closest_point_to_segment(
				p, pts[i], pts[i + 1])
			var dist := p.distance_to(q)
			if dist < best_d and dist <= w * 0.5 + 800.0:
				var t: Vector2 = (pts[i + 1] - pts[i]).normalized()
				best_d = dist
				best = [q, rad_to_deg(atan2(t.x, t.y)), w]
	return best


func road_point_at(p: Vector2, max_dist: float = 160.0 * MAP_SCALE) -> Array:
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
	# Traffic direction. One-way roads keep a single legal travel direction
	# so AI never spawns oncoming cars in the same lanes. Existing maps
	# without the key infer only the unambiguous single-lane case (legacy
	# procedural data used dashed_white for two-way scenic roads too).
	var oneway := bool(d.get("oneway", lanes <= 1))
	var oneway_dir := 1 if int(d.get("oneway_dir", 1)) >= 0 else -1
	return {"width": clampf(float(d.get("width", ROAD_W)), ROAD_WIDTH_MIN, ROAD_WIDTH_MAX),
		"parking": clampf(float(d.get("parking", 0.0)), 0.0, ROAD_PARKING_MAX),
		"lanes": lanes, "center": center, "divider": divider,
		"sidewalk": sidewalk, "sidewalk_w": sw,
		"layer": layer, "bridge": bridge,
		"oneway": oneway, "oneway_dir": oneway_dir}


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


func set_road_parking(road_idx: int, on: bool) -> bool:
	# Toggle the curb parking bays on a placed road. Width follows the bays:
	# enabling adds PARKING_LANE_W per side, disabling removes exactly what was
	# there, so the travel carriageway keeps the width the author chose.
	if road_idx < 0 or road_idx >= roads.size():
		return false
	var d: Dictionary = roads[road_idx]
	var old_bay := clampf(float(d.get("parking", 0.0)), 0.0, ROAD_PARKING_MAX)
	var travel := clampf(float(d.get("width", ROAD_W)) - 2.0 * old_bay,
		ROAD_WIDTH_MIN, ROAD_WIDTH_MAX)
	var bay := PARKING_LANE_W if on else 0.0
	d["parking"] = bay
	d["width"] = clampf(travel + 2.0 * bay, ROAD_WIDTH_MIN, ROAD_WIDTH_MAX)
	_notify_changed()
	return true


func apply_road_style(road_idx: int, lanes: int, center: String,
		divider: String, sidewalk: String, sidewalk_w: float,
		parking: float = -1.0) -> bool:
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
	if parking >= 0.0:
		var old_bay := clampf(float(d.get("parking", 0.0)), 0.0,
			ROAD_PARKING_MAX)
		var travel := clampf(float(d.get("width", ROAD_W)) - 2.0 * old_bay,
			ROAD_WIDTH_MIN, ROAD_WIDTH_MAX)
		var bay := clampf(parking, 0.0, ROAD_PARKING_MAX)
		d["parking"] = bay
		d["width"] = clampf(travel + 2.0 * bay, ROAD_WIDTH_MIN, ROAD_WIDTH_MAX)
	_notify_changed()
	return true


# ---------------------------------------------------------------- crosswalks

func get_crosswalks() -> Array:
	return crosswalks


func add_crosswalk(center: Vector2, angle_deg: float, width: float,
		length: float = CROSSWALK_LENGTH_DEFAULT) -> int:
	# Manual zebra. Width = across-road span, length = along-road depth.
	crosswalks.append({"pos": center, "angle": fposmod(angle_deg, 360.0),
		"width": clampf(width, 200.0 * MAP_SCALE, 4000.0 * MAP_SCALE),
		"length": clampf(length, 120.0 * MAP_SCALE, 1200.0 * MAP_SCALE)})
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


func get_auto_crosswalks_for(polys: Array, junctions: Array,
		seg_idx: Dictionary = {}) -> Array:
	# One zebra per junction arm, set back just outside the *crossing*
	# road's asphalt (not the widest road at the junction). The old
	# circle-exit derivation stamped several overlapping zebras for every
	# nearby junction, painted them at arbitrary segment angles and pushed
	# crosswalks on narrow streets far past wide avenues. This version:
	#   * skips continuation discs (split OSM ways / scenic-loop bends),
	#   * places each zebra by arclength along the arm it belongs to,
	#   * derives clearance from the actual crossing roads' half-widths,
	#   * rejects any band that lands under another road or junction.
	# Manual crosswalks still suppress auto ones nearby.
	var out: Array = []
	if polys.is_empty():
		return out
	if seg_idx.is_empty():
		seg_idx = build_segment_index(polys)
	var max_half := 0.0
	for pd in polys:
		max_half = maxf(max_half, float((pd as Dictionary)["width"]) * 0.5
			+ ROAD_SHOULDER_W)
	# Junction grid for the overlap test.
	var jrects: Array = []
	var jpos := PackedVector2Array()
	for j in junctions:
		var jd: Dictionary = j
		var jp0: Vector2 = jd["pos"]
		jpos.append(jp0)
		var jr := float(jd["half"]) + 140.0
		jrects.append(Rect2(jp0 - Vector2(jr, jr), Vector2(jr, jr) * 2.0))
	var jgrid := build_rect_grid(jrects)
	var band_half := CROSSWALK_LENGTH_DEFAULT * CROSSWALK_WIDEN * 0.5
	for ji in range(junctions.size()):
		var jd: Dictionary = junctions[ji]
		if bool(jd.get("continuation", false)):
			continue # a bend in a split road, not an intersection
		var jp: Vector2 = jd["pos"]
		var jlayer := int(jd.get("layer", 0))
		var reach := max_half + CROSSWALK_SETBACK + CROSSWALK_LENGTH_DEFAULT
		var incident: Array = []
		# Nearby centerlines from the shared segment index: only roads that
		# actually pass through the disc get a full projection.
		for e in _project_roads_at(jp, polys, seg_idx, reach):
			var pi := int(e["idx"])
			var pd: Dictionary = polys[pi]
			# Limited-access roads get no pedestrian zebras.
			if String(pd.get("sidewalk", "both")) == "none":
				continue
			# Bridges / underpasses are never at-grade crossings.
			if int(pd.get("layer", 0)) != 0 or int(pd.get("layer", 0)) != jlayer:
				continue
			var qw := float(pd["width"])
			if qw < CROSSWALK_MIN_STREET_W:
				continue
			# Asphalt half-width including the outward shoulder: the zebra
			# must reach the curb and clear the whole widened box.
			var half := qw * 0.5 + ROAD_SHOULDER_W
			if float(e["d2"]) > (half + 300.0) * (half + 300.0):
				continue
			incident.append({"idx": pi, "proj": e,
				"half": half, "width": qw,
				"pts": pd["pts"] as PackedVector2Array,
				"oneway": bool(pd.get("oneway", false)),
				"divider": String(pd.get("divider", "none"))})
		if incident.size() < 2:
			continue
		for ai in range(incident.size()):
			var a: Dictionary = incident[ai]
			var a_t: Vector2 = (a["proj"] as Dictionary)["tangent"]
			# Required along-arm clearance from every crossing road:
			# its half-width projected onto our travel direction.
			var clear := 0.0
			for bi in range(incident.size()):
				if bi == ai:
					continue
				var b: Dictionary = incident[bi]
				if int(b["idx"]) == int(a["idx"]):
					continue
				var b_t: Vector2 = (b["proj"] as Dictionary)["tangent"]
				var sin_theta := maxf(absf(a_t.cross(b_t)), 0.35)
				clear = maxf(clear, float(b["half"]) / sin_theta)
			if clear <= 0.0:
				continue
			clear += band_half + 90.0
			var dirs: Array = []
			var aproj: Dictionary = a["proj"]
			if bool(aproj["at_end"]):
				dirs.append(int(aproj["end_sign"]))
			else:
				dirs = [1, -1]
			for ds in dirs:
				var s_c := float(aproj["s"]) + float(ds) * clear
				if s_c < 0.0 or s_c > float(aproj["total"]):
					continue
				var fr := _point_at_road_s(a["pts"] as PackedVector2Array, s_c)
				var center: Vector2 = fr["point"]
				var tang: Vector2 = fr["tangent"]
				var ang := rad_to_deg(atan2(tang.x, tang.y))
				var item := {"pos": center, "angle": ang,
					"width": float(a["width"]) + ROAD_SHOULDER_W * 2.0,
					"length": CROSSWALK_LENGTH_DEFAULT, "layer": jlayer,
					"_junction": ji, "_road": int(a["idx"])}
				# Stop bar on the approach half, just outside the stripes.
				var outward := tang * float(ds)
				var right := Vector2(outward.y, -outward.x)
				var oneway := bool(a.get("oneway", false))
				var stop_thick := 60.0 * MAP_SCALE
				# MUTCD: leave a clear gap between the crosswalk and the stop
				# line (about 4 ft / 1.2 m) so the bar is not mistaken for a
				# crosswalk edge.
				var stop_off := band_half + 120.0 * MAP_SCALE + stop_thick * 0.5
				var stop_w := float(a["width"]) + ROAD_SHOULDER_W * 2.0
				var stop_lo := -stop_w * 0.5 if oneway else 0.0
				var stop_hi := stop_w * 0.5
				var stop_spans: Array = [[stop_lo, stop_hi]]
				if String(a.get("divider", "none")) == "median":
					# Divided avenue: paint only the carriageways, never the
					# center band (the raised median's footprint).
					var gap := MEDIAN_CLEAR_HALF
					stop_spans = []
					if stop_lo < -gap:
						stop_spans.append([stop_lo, minf(-gap, stop_hi)])
					if stop_hi > gap:
						stop_spans.append([maxf(gap, stop_lo), stop_hi])
				item["_stop"] = {"pos": center + outward * stop_off,
					"t": outward, "u": right, "spans": stop_spans,
					"thick": stop_thick}
				if _crosswalk_band_blocked(item, polys, seg_idx, max_half,
						jrects, jpos, jgrid):
					continue
				out.append(item)
	# Dedupe exactly overlapping zebras (same arm reached by two nearby
	# junctions). Prefer the wider road's crossing.
	var kept: Array = []
	for c in out:
		var cd: Dictionary = c
		var cp: Vector2 = cd["pos"]
		var cang := deg_to_rad(float(cd["angle"]))
		var ct := Vector2(sin(cang), cos(cang))
		var dup := false
		for k in kept:
			var kd: Dictionary = k
			var kp: Vector2 = kd["pos"]
			if kp.distance_to(cp) > 120.0:
				continue
			var kang := deg_to_rad(float(kd["angle"]))
			var kt := Vector2(sin(kang), cos(kang))
			if absf(ct.dot(kt)) > 0.9:
				dup = true
				if float(cd["width"]) > float(kd["width"]):
					kd["pos"] = cp
					kd["angle"] = cd["angle"]
					kd["width"] = cd["width"]
				break
		if not dup:
			kept.append(cd)
	# Drop internal helper keys and suppress auto zebras near manual ones.
	var final: Array = []
	for c in kept:
		var cd2: Dictionary = c
		var cp2: Vector2 = cd2["pos"]
		var suppressed := false
		for m in crosswalks:
			if ((m as Dictionary)["pos"] as Vector2).distance_to(cp2) \
					< CROSSWALK_SUPPRESS_DIST:
				suppressed = true
				break
		if suppressed:
			continue
		var out_item := {"pos": cp2, "angle": float(cd2["angle"]),
			"width": float(cd2["width"]), "length": float(cd2["length"]),
			"layer": int(cd2.get("layer", 0))}
		# Owning road + junction indices are public now: city_3d.gd places
		# the tactile paver bands from the road's sidewalk and the junction's
		# rounded corner bites. Geometry consumers ignore them.
		out_item["road"] = int(cd2.get("_road", -1))
		out_item["junction"] = int(cd2.get("_junction", -1))
		if cd2.has("_stop"):
			out_item["stop"] = cd2["_stop"]
		final.append(out_item)
	return final


## True when a zebra band would overlap another road's asphalt or another
## junction's disc (the clustered-junction / oblique-arm spill case).
func _crosswalk_band_blocked(item: Dictionary, polys: Array,
		seg_idx: Dictionary, max_half: float,
		jrects: Array, jpos: PackedVector2Array, jgrid: Dictionary) -> bool:
	var zp: Vector2 = item["pos"]
	var yaw := deg_to_rad(float(item["angle"]))
	var zt := Vector2(sin(yaw), cos(yaw))
	var zu := Vector2(-zt.y, zt.x)
	var hw := float(item["width"]) * 0.5
	var hl := float(item["length"]) * CROSSWALK_WIDEN * 0.5
	var own_road := int(item.get("_road", -1))
	var own_j := int(item.get("_junction", -1))
	# Sample center + corners + edge midpoints.
	var samples: Array = [zp,
		zp + zt * hl, zp - zt * hl, zp + zu * hw, zp - zu * hw,
		zp + zt * hl + zu * hw, zp + zt * hl - zu * hw,
		zp - zt * hl + zu * hw, zp - zt * hl - zu * hw]
	var road_reach := max_half + 40.0
	for sp in samples:
		var p: Vector2 = sp
		# Another junction's asphalt?
		for ji2 in query_rect_grid(jgrid, Rect2(p, Vector2.ZERO)):
			var j2 := int(ji2)
			if j2 == own_j or j2 < 0 or j2 >= jpos.size():
				continue
			if p.distance_to(jpos[j2]) <= float((jrects[j2] as Rect2).size.x) * 0.5 - 140.0 + 40.0:
				return true
		# Another road's asphalt? Segment-index query: only centerlines
		# near the sample are tested (the old road-AABB scan ran a full
		# dist_to_polyline per candidate road for every sample).
		for e in _project_roads_at(p, polys, seg_idx, road_reach):
			if int(e["idx"]) == own_road:
				continue
			var th := float(e["half"]) + 40.0
			if float(e["d2"]) < th * th:
				return true
	return false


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


# ---------------------------------------------------------------- median islands

## Shared road frame for the 3D builder (and any road query):
## {polys, junctions, zebras, medians}. Cached until roads/crosswalks change.
## `polys` entries may carry a cleaned "cpath" afterward (get_median_runs
## stores it), which is also what City3D's ribbons and strips build from.
func get_road_frame() -> Dictionary:
	if _road_frame_dirty or _road_frame.is_empty():
		var t0 := Time.get_ticks_msec()
		var polys := get_road_polylines()
		var t1 := Time.get_ticks_msec()
		var seg_idx := build_segment_index(polys)
		var t2 := Time.get_ticks_msec()
		var junctions := get_junctions_for(polys, seg_idx)
		var t3 := Time.get_ticks_msec()
		var zebras := get_auto_crosswalks_for(polys, junctions, seg_idx)
		var t4 := Time.get_ticks_msec()
		zebras.append_array(crosswalks)
		var medians := get_median_runs(polys, junctions, zebras, seg_idx)
		var t5 := Time.get_ticks_msec()
		print("PROF frame polys=%d segidx=%d junc=%d zebra=%d median=%d ms" % [
			t1 - t0, t2 - t1, t3 - t2, t4 - t3, t5 - t4])
		# The shared frame stays lean: the pause-map road graph builds its own
		# segment index for its one-time graph pass, then drops it. Retaining
		# this grid (two cell dictionaries over every sampled segment) would
		# cost tens of MB on the Detroit map for no runtime benefit.
		_road_frame = {"polys": polys, "junctions": junctions,
			"zebras": zebras, "medians": medians}
		_road_frame_dirty = false
	return _road_frame


## Procedural parked cars for the current layout. One deterministic list feeds
## both the batched 3D car quads (city_3d.gd._build_parked_cars) and the 2D
## collision feet below, so the visible body and its blocker never drift apart.
## Recomputed lazily after a road edit; prop-only edits do not touch it.
func get_parking_spots() -> Array:
	if _parking_sig == _road_sig:
		return _parking_spots
	_clear_dynamic_parked()
	_parked_knocked.clear()
	var frame := get_road_frame()
	_parking_spots = build_parking_spots(frame["polys"],
		frame["junctions"], frame["zebras"])
	_sync_parking_bodies()
	_parking_sig = _road_sig
	return _parking_spots


## Deterministic parallel-parking slots along every road with a `parking` band.
## Both curbs get slots; occupancy is hashed (not RNG-ordered) so a rebuild
## puts the same cars back in the same places. Slots stay clear of junction
## boxes and zebra paint, where parking is illegal anyway.
static func build_parking_spots(polys: Array, junctions: Array,
		zebras: Array) -> Array:
	var out: Array = []
	if polys.is_empty():
		return out
	var jpos := PackedVector2Array()
	var jside := PackedFloat32Array()
	for j in junctions:
		var jd0: Dictionary = j
		jpos.append(jd0["pos"])
		jside.append(float(jd0["half"]) + 450.0 * MAP_SCALE)
	for ri in range(polys.size()):
		var pd: Dictionary = polys[ri]
		var lane := float(pd.get("parking", 0.0))
		if lane < 80.0 * MAP_SCALE:
			continue
		var pts: PackedVector2Array = pd["pts"]
		if pts.size() < 2:
			continue
		var cum: PackedFloat32Array = pd.get("cum", PackedFloat32Array())
		if cum.size() != pts.size():
			cum = cumulative_lengths(pts)
		var total := cum[cum.size() - 1]
		if total < PARKING_PITCH * 1.6:
			continue
		var width := float(pd["width"])
		var offset := width * 0.5 - lane * 0.5
		var oneway := bool(pd.get("oneway", false))
		var odir := 1.0 if int(pd.get("oneway_dir", 1)) >= 0 else -1.0
		# Junction keep-out ranges measured ALONG THIS ROAD (s, half-length).
		# A radial distance from the junction centre was not enough: a slot
		# on the crossing road only 1.4k along but 660px out into the parking
		# bay read as "far" while its tail sat inside the zebra. Project the
		# junction centre onto this centerline instead.
		var cuts: Array = []
		var rb := Rect2(pts[0], Vector2.ZERO)
		for vv in pts:
			rb = rb.expand(vv)
		for j in junctions:
			var jd: Dictionary = j
			var jp: Vector2 = jd["pos"]
			var jh := float(jd["half"])
			if not rb.grow(jh + PARKING_JUNCTION_CLEAR).has_point(jp):
				continue
			var proj := _parking_project(pts, cum, jp)
			if proj.y <= jh:
				cuts.append(Vector2(proj.x, jh + PARKING_JUNCTION_CLEAR))
		for side_i in range(2):
			var side := -1.0 if side_i == 0 else 1.0
			var slot := 0
			var gap_left := 0
			var filled := 0
			var s := PARKING_PITCH * 0.5 + PARKING_END_CLEAR
			while s <= total - PARKING_PITCH * 0.5 - PARKING_END_CLEAR:
				slot += 1
				if gap_left > 0:
					gap_left -= 1
					s += PARKING_PITCH
					continue
				# Dense nose-to-tail runs: after a couple of cars, occasionally
				# open a 1-3 car-space gap. This reads as a parked block with
				# driveways/loading gaps rather than random per-slot holes.
				if filled >= 2 \
						and _parking_rand(ri + 211, side_i + 13,
							slot + 5) < PARKING_GAP_CHANCE:
					var gl := PARKING_GAP_MIN + int(_parking_rand(
						ri + 17, side_i + 29, slot + 43)
						* float(PARKING_GAP_MAX - PARKING_GAP_MIN + 1))
					gap_left = clampi(gl, PARKING_GAP_MIN,
						PARKING_GAP_MAX) - 1
					filled = 0
					s += PARKING_PITCH
					continue
				var ok := true
				for cut in cuts:
					var c: Vector2 = cut
					if absf(s - c.x) < c.y:
						ok = false
						break
				var sample := _parking_sample(pts, cum, s)
				var p: Vector2 = sample["point"]
				var t: Vector2 = sample["tangent"]
				var n := Vector2(-t.y, t.x)
				var pos := p + n * offset * side
				# A junction on a nearby parallel/frontage road can still
				# spread its disc into this parking bay; the along-road cut
				# only sees junctions whose centre lies on this road.
				if ok:
					for ji in range(jpos.size()):
						var jc := jside[ji]
						if pos.distance_squared_to(jpos[ji]) < jc * jc:
							ok = false
							break
				if ok:
					for z in zebras:
						var zd: Dictionary = z
						# Auto zebras sit just outside their junction disc,
						# which the along-road clearance above already covers.
						if zd.has("junction"):
							continue
						var zr := maxf(float(zd.get("length", 360.0)) * 0.5,
								float(zd.get("width", 360.0)) * 0.5) \
							+ 1200.0 * MAP_SCALE
						if pos.distance_squared_to(zd["pos"]) < zr * zr:
							ok = false
							break
				if ok:
					var face := odir if oneway \
						else (1.0 if side > 0.0 else -1.0)
					var yaw := atan2(t.y, t.x)
					if face < 0.0:
						yaw = atan2(-t.y, -t.x)
					var tint := int(_parking_rand(ri + 91, side_i + 7,
						slot + 31) * 6.0) % 6
					out.append({"pos": pos, "yaw": yaw, "tint": tint,
						"road": ri})
					filled += 1
				else:
					filled = 0
				s += PARKING_PITCH
	return out


static func _parking_rand(a: int, b: int, c: int) -> float:
	# Stable integer hash in [0, 1); unlike randi() the slot list survives a
	# rebuild (and stays identical on every client) without storing cars.
	var h: int = (a * 73856093) ^ (b * 19349663) ^ (c * 83492791)
	h = (h ^ (h >> 13)) * 1274126177
	h = h & 0x7fffffff
	return float(h % 10000) / 10000.0


static func _parking_sample(pts: PackedVector2Array,
		cum: PackedFloat32Array, s: float) -> Dictionary:
	for i in range(pts.size() - 1):
		if s > cum[i + 1]:
			continue
		var seg := cum[i + 1] - cum[i]
		var k := 0.0 if seg <= 0.001 else clampf((s - cum[i]) / seg, 0.0, 1.0)
		var d := pts[i + 1] - pts[i]
		var t := d.normalized() if d.length() > 0.5 else Vector2.RIGHT
		return {"point": pts[i].lerp(pts[i + 1], k), "tangent": t}
	var last := pts[pts.size() - 1] - pts[pts.size() - 2]
	return {"point": pts[pts.size() - 1],
		"tangent": last.normalized() if last.length() > 0.5 else Vector2.RIGHT}


## Project a junction centre onto one road: returns (arclength s, distance).
static func _parking_project(pts: PackedVector2Array,
		cum: PackedFloat32Array, p: Vector2) -> Vector2:
	var best_s := 0.0
	var best_d2 := 1e20
	for i in range(pts.size() - 1):
		var a := pts[i]
		var b := pts[i + 1]
		var q := Geometry2D.get_closest_point_to_segment(p, a, b)
		var d2 := p.distance_squared_to(q)
		if d2 >= best_d2:
			continue
		best_d2 = d2
		var seg := a.distance_to(b)
		var k := 0.0 if seg <= 0.001 else clampf(
			(q - a).dot(b - a) / (seg * seg), 0.0, 1.0)
		best_s = cum[i] + k * seg
	return Vector2(best_s, sqrt(best_d2))


func _sync_parking_bodies() -> void:
	# 2D only: the visible quads are batched under City3D. Layer 1 makes the
	# player, AI cars and bullets treat a parked body as a solid obstacle.
	for n in _parking_nodes:
		if is_instance_valid(n):
			(n as Node).queue_free()
	_parking_nodes.clear()
	var col_size := Vector2(PARKED_CAR_LENGTH, PARKED_CAR_WIDTH) \
		* PARKED_HITBOX_SHRINK
	for i in range(_parking_spots.size()):
		var sp: Dictionary = _parking_spots[i]
		var body := StaticBody2D.new()
		body.name = "ParkedCar%d" % i
		body.position = sp["pos"]
		body.rotation = float(sp["yaw"])
		body.collision_layer = 1
		body.collision_mask = 1
		body.add_to_group("parked_cars")
		body.set_meta("parked_car", true)
		body.set_meta("spot_index", i)
		var cs := CollisionShape2D.new()
		var rect := RectangleShape2D.new()
		rect.size = col_size
		cs.shape = rect
		body.add_child(cs)
		add_child(body)
		_parking_nodes.append(body)


## Convert one static parked car into a RigidBody2D after a hit. The batched
## MultiMesh quad is hidden through `parked_car_knocked` (City3D) and the
## physics car spawns deferred so the physics server is not mutated mid-flush.
## `from` is the striker (for the dent footprint) and `impact` its closing
## speed; both are applied to the spawned body so the freeing hit dents it.
## A bullet-dented frozen visual already holding the slot (see
## dent_parked_car) is reused instead, keeping its earlier damage.
func knock_parked_car(spot_index: int, hit_vel: Vector2,
		contact: Vector2, from: Object = null, impact: float = -1.0) -> void:
	if spot_index < 0 or spot_index >= _parking_spots.size():
		return
	if _parked_knocked.has(spot_index):
		return
	for c in _parked_dynamic:
		if not (c is Node and is_instance_valid(c)):
			continue
		if not (c as Node).has_method("launch"):
			continue
		var sv: Variant = (c as Node).get("spot_index")
		if sv == null or int(sv) != spot_index:
			continue
		_parked_knocked[spot_index] = true
		parked_car_knocked.emit(spot_index)
		var lever0: Vector2 = contact - (c as Node2D).global_position
		if c is RigidBody2D:
			(c as RigidBody2D).freeze = false
		var lv := hit_vel * 0.55
		if lv.length() > 2600.0:
			lv = lv.normalized() * 2600.0
		(c as Node).call("launch", lv,
			(lever0.x * hit_vel.y - lever0.y * hit_vel.x) * 0.0012)
		var imp := impact if impact >= 0.0 else hit_vel.length()
		if (c as Node).has_method("_register_impact"):
			(c as Node).call("_register_impact", contact, imp, from)
		_evict_dynamic_if_needed()
		return
	_parked_knocked[spot_index] = true
	parked_car_knocked.emit(spot_index)
	if spot_index < _parking_nodes.size():
		var body: Variant = _parking_nodes[spot_index]
		if body is Node and is_instance_valid(body):
			(body as Node).queue_free()
		_parking_nodes[spot_index] = null
	_pending_parked_dent[spot_index] = {"contact": contact,
		"impact": impact if impact >= 0.0 else hit_vel.length(),
		"from": from}
	call_deferred("_spawn_parked_dynamic", spot_index, hit_vel, contact)


func _spawn_parked_dynamic(spot_index: int, hit_vel: Vector2,
		contact: Vector2) -> void:
	if spot_index < 0 or spot_index >= _parking_spots.size():
		return
	var sp: Dictionary = _parking_spots[spot_index]
	var car: RigidBody2D = ParkedCarScript.new()
	car.set("tint_index", int(sp.get("tint", 0)))
	car.set("spot_index", spot_index)
	car.position = sp["pos"]
	car.rotation = float(sp["yaw"])
	add_child(car)
	var launch_vel := hit_vel * 0.55
	if launch_vel.length() > 2600.0:
		launch_vel = launch_vel.normalized() * 2600.0
	var lever: Vector2 = contact - (sp["pos"] as Vector2)
	var spin := (lever.x * hit_vel.y - lever.y * hit_vel.x) * 0.0012
	car.call("launch", launch_vel, spin)
	# The freeing hit dents the new body (see knock_parked_car): a ram that
	# frees a parked car crumples its panel, not just the striker's.
	var dent: Dictionary = _pending_parked_dent.get(spot_index, {})
	_pending_parked_dent.erase(spot_index)
	if not dent.is_empty() and car.has_method("_register_impact"):
		car.call("_register_impact", dent.get("contact", car.position),
			float(dent.get("impact", 0.0)), dent.get("from"))
	_parked_dynamic.append(car)
	_evict_dynamic_if_needed()


## Evict the oldest free slider past the cap. Bullet-dented frozen visuals
## (see dent_parked_car) are never evicted here: they still hold a real curb
## slot, so freeing one would delete a parked car. Hits past
## MAX_DENTED_PARKED are ignored instead.
func _evict_dynamic_if_needed() -> void:
	while _parked_dynamic.size() > MAX_DYNAMIC_PARKED:
		var victim := -1
		for i in range(_parked_dynamic.size()):
			var c: Variant = _parked_dynamic[i]
			if c is Node and is_instance_valid(c):
				if c is RigidBody2D and (c as RigidBody2D).freeze:
					continue
				victim = i
				break
		if victim == -1:
			break
		var old: Variant = _parked_dynamic[victim]
		_parked_dynamic.remove_at(victim)
		if old is Node and is_instance_valid(old):
			(old as Node).queue_free()


func _clear_dynamic_parked() -> void:
	for car in _parked_dynamic:
		if car is Node and is_instance_valid(car):
			(car as Node).queue_free()
	_parked_dynamic.clear()
	_pending_parked_dent.clear()


## Bullet dent on a still-parked car. The batched MultiMesh quad cannot dent
## per instance, so the slot swaps to a frozen deformable body at the same
## pose (same tint/art): it stays parked and solid, shows the dimple, and
## converts to a loose slider with its damage when rammed or blasted (see
## knock_parked_car / receive_car_hit). The batch quad hides through
## `parked_car_hidden`; the slot is NOT marked knocked, so pedestrians keep
## treating the curb pose as blocked and the frozen body in _parked_dynamic
## covers the same pose for the live queries.
func dent_parked_car(spot_index: int, contact: Vector2,
		strength: float = 1.0, shot_dir: Vector2 = Vector2.ZERO) -> void:
	if spot_index < 0 or spot_index >= _parking_spots.size():
		return
	if _parked_knocked.has(spot_index):
		return
	for c in _parked_dynamic:
		if not (c is Node and is_instance_valid(c)):
			continue
		var sv: Variant = (c as Node).get("spot_index")
		if sv == null or int(sv) != spot_index:
			continue
		if (c as Node).has_method("receive_bullet_impact"):
			(c as Node).call("receive_bullet_impact", contact,
				strength, shot_dir)
		return
	var dented := 0
	for c2 in _parked_dynamic:
		if c2 is RigidBody2D and (c2 as RigidBody2D).freeze:
			dented += 1
	if dented >= MAX_DENTED_PARKED:
		return
	var sp: Dictionary = _parking_spots[spot_index]
	var car: RigidBody2D = ParkedCarScript.new()
	car.set("tint_index", int(sp.get("tint", 0)))
	car.set("spot_index", spot_index)
	car.position = sp["pos"]
	car.rotation = float(sp["yaw"])
	car.freeze = true
	add_child(car)
	if spot_index < _parking_nodes.size():
		var body: Variant = _parking_nodes[spot_index]
		if body is Node and is_instance_valid(body):
			(body as Node).queue_free()
		_parking_nodes[spot_index] = null
	_parked_dynamic.append(car)
	parked_car_hidden.emit(spot_index)
	if car.has_method("receive_bullet_impact"):
		car.call("receive_bullet_impact", contact, strength, shot_dir)


## A frozen dented visual started sliding (first shove/blast). Mark the slot
## knocked so pedestrians stop treating the old curb pose as blocked; the
## live body in _parked_dynamic covers its real pose from here on.
func mark_parked_loose(spot_index: int) -> void:
	if spot_index < 0 or spot_index >= _parking_spots.size():
		return
	if _parked_knocked.has(spot_index):
		return
	_parked_knocked[spot_index] = true
	parked_car_knocked.emit(spot_index)


## Slots whose car is currently a loose physics body. City3D re-hides these
## batched instances after a rebuild so a building-only edit cannot resurrect
## the static copy on top of the rigid body.
func get_parked_knocked() -> Array:
	return _parked_knocked.keys()


## Nearest static parked slot to p within max_dist (skips stolen / knocked
## slots). Returns the slot index, or -1 when none is close. Used by the
## player's F/CAR hijack scan so breaking into a curb car starts the lockpick
## minigame instead of boarding instantly like a traffic car.
func get_nearest_parked_spot(p: Vector2, max_dist: float) -> int:
	if _parking_spots.is_empty():
		get_parking_spots()
	if _parking_spots.is_empty() or max_dist <= 0.0:
		return -1
	var best := -1
	var best_d2 := max_dist * max_dist
	for i in range(_parking_spots.size()):
		if _parked_knocked.has(i):
			continue
		var sp: Dictionary = _parking_spots[i]
		var d2 := p.distance_squared_to(sp["pos"])
		if d2 < best_d2:
			best_d2 = d2
			best = i
	return best


## Side-hug test for a parked slot, mirroring TrafficCar.can_enter_from():
## the player must stand alongside the body (not front/back, not far away).
func parked_can_enter_from(spot_index: int, player_pos: Vector2) -> bool:
	if spot_index < 0 or spot_index >= _parking_spots.size():
		return false
	if _parked_knocked.has(spot_index):
		return false
	var sp: Dictionary = _parking_spots[spot_index]
	var center: Vector2 = sp["pos"]
	var yaw := float(sp["yaw"])
	var to := player_pos - center
	var local := to.rotated(-yaw)
	var half := Vector2(PARKED_CAR_LENGTH, PARKED_CAR_WIDTH) \
		* PARKED_HITBOX_SHRINK * 0.5
	if absf(local.x) > half.x + 130.0:
		return false
	var lat := absf(local.y)
	if lat > half.y + 170.0:
		return false
	if lat < half.y - 60.0:
		return false
	return true


## Door-side stance outside a parked slot, mirroring
## TrafficCar.get_enter_side_point() so the player's auto-run walks to a real
## door position before the hijack minigame opens.
func parked_enter_side_point(spot_index: int, from_pos: Vector2,
		side_hint: float = 0.0) -> Vector2:
	if spot_index < 0 or spot_index >= _parking_spots.size():
		return from_pos
	var sp: Dictionary = _parking_spots[spot_index]
	var center: Vector2 = sp["pos"]
	var yaw := float(sp["yaw"])
	var local := (from_pos - center).rotated(-yaw)
	var side := side_hint
	if absf(side) < 0.5:
		side = 1.0 if local.y >= 0.0 else -1.0
	var half := Vector2(PARKED_CAR_LENGTH, PARKED_CAR_WIDTH) \
		* PARKED_HITBOX_SHRINK * 0.5
	var along := clampf(local.x, -half.x * 0.7, half.x * 0.7)
	var stand_local := Vector2(along, side * (half.y + 95.0))
	return clamp_to_island(center + stand_local.rotated(yaw), ISLAND_MARGIN)


## Steal one static parked car for the hijack minigame's success path. Marks
## the slot knocked (so City3D hides the batched quad through the same
## parked_car_knocked signal the crash path uses), retires the static blocker
## and returns the spot dict. The caller spawns a claimed TrafficCar at that
## pose; no RigidBody is created here.
func steal_parked_car(spot_index: int) -> Dictionary:
	if spot_index < 0 or spot_index >= _parking_spots.size():
		return {}
	if _parked_knocked.has(spot_index):
		return {}
	var sp: Dictionary = (_parking_spots[spot_index] as Dictionary).duplicate()
	_parked_knocked[spot_index] = true
	parked_car_knocked.emit(spot_index)
	if spot_index < _parking_nodes.size():
		var body: Variant = _parking_nodes[spot_index]
		if body is Node and is_instance_valid(body):
			(body as Node).queue_free()
		_parking_nodes[spot_index] = null
	# A bullet-dented frozen visual may hold this slot (see dent_parked_car):
	# retire it so the hijacked TrafficCar does not overlap a twin.
	for i in range(_parked_dynamic.size() - 1, -1, -1):
		var c: Variant = _parked_dynamic[i]
		if c is Node and is_instance_valid(c):
			var sv: Variant = (c as Node).get("spot_index")
			if sv != null and int(sv) == spot_index:
				(c as Node).queue_free()
				_parked_dynamic.remove_at(i)
	return sp


## Raised median runs for divider == "median" avenues. Returns
## [{pts: PackedVector2Array, layer: int}] centerline segments; the gaps
## between them are junction discs and crossing roads/zebras. Medians are
## visual-only (no 2D collision): the 3D island mesh builds from this one
## function and AI swerve limits read the same footprint, so the visible
## island and the drive band never drift.
static func get_median_runs(polys: Array, junctions: Array,
		zebras: Array = [], seg_idx: Dictionary = {}) -> Array:
	var out: Array = []
	if polys.is_empty():
		return out
	if seg_idx.is_empty():
		seg_idx = build_segment_index(polys)
	var w := float(MEDIAN_W)
	var top_half := w * 0.5
	var island_half := top_half + MEDIAN_SLOPE_RUN
	var nose_len := top_half + MEDIAN_SLOPE_RUN
	# Junction prefilter: one grown disc bbox per junction in a rect grid
	# so each avenue only circle-tests nearby discs.
	var jrects: Array = []
	for j in junctions:
		var jp: Vector2 = (j as Dictionary)["pos"]
		var jr: float = float((j as Dictionary)["half"]) \
			+ MEDIAN_END_SETBACK + nose_len
		jrects.append(Rect2(jp - Vector2(jr, jr), Vector2(jr, jr) * 2.0))
	var jgrid := build_rect_grid(jrects)
	# Road corridor prefilter: plain road bboxes in a second grid so each
	# avenue only measures distance to nearby roads. Reach covers the
	# widest corridor (asphalt + max sidewalk fringe) plus the block
	# buffer, so no overlapping corridor is ever missed.
	var rrects: Array = []
	var max_half := 0.0
	for pd2 in polys:
		var ppts: PackedVector2Array = pd2["pts"]
		if ppts.is_empty():
			rrects.append(Rect2())
			continue
		var rb2 := Rect2(ppts[0], Vector2.ZERO)
		for q in ppts:
			rb2 = rb2.expand(q)
		rrects.append(rb2)
		max_half = maxf(max_half, float(pd2["width"]) * 0.5
			+ ROAD_SHOULDER_W)
	var rgrid := build_rect_grid(rrects)
	var max_fringe := SIDEWALK_W_MAX * SIDEWALK_WIDEN + SIDEWALK_GAP
	var reach := max_half + max_fringe + nose_len + MEDIAN_END_MARGIN
	# Per-junction cache of discovered crossing roads (shared by every
	# avenue meeting at the same junction).
	var rctx := {"rects": rrects, "grid": rgrid, "reach": reach,
		"max_half": max_half, "seg_idx": seg_idx, "cross": {}}
	# Zebra prefilter: one grown paint-AABB per crossing (span + island +
	# nose clearance) in a rect grid so each avenue only tests nearby
	# paint. Boxes hug the oriented paint rect (not a max-extent square)
	# so long avenues don't collect every city-wide zebra.
	var zgrow := island_half + nose_len + MEDIAN_END_MARGIN
	var zrects: Array = []
	for z in zebras:
		var zd: Dictionary = z
		var zp: Vector2 = zd.get("pos", Vector2.ZERO)
		var zyaw := deg_to_rad(float(zd.get("angle", 0.0)))
		var zt := Vector2(sin(zyaw), cos(zyaw))
		var zu := Vector2(-zt.y, zt.x)
		var zhw := float(zd.get("width", 1000.0 * MAP_SCALE)) * 0.5
		var zhl := float(zd.get("length", CROSSWALK_LENGTH_DEFAULT)) * CROSSWALK_WIDEN * 0.5
		var zmin := zp
		var zmax := zp
		for sx in [-1.0, 1.0]:
			for sy in [-1.0, 1.0]:
				var corner: Vector2 = zp + zt * (sx * zhl) + zu * (sy * zhw)
				zmin.x = minf(zmin.x, corner.x)
				zmin.y = minf(zmin.y, corner.y)
				zmax.x = maxf(zmax.x, corner.x)
				zmax.y = maxf(zmax.y, corner.y)
		zrects.append(Rect2(zmin - Vector2(zgrow, zgrow),
			(zmax - zmin) + Vector2(zgrow, zgrow) * 2.0))
	var zctx := {"items": zebras, "rects": zrects,
		"grid": build_rect_grid(zrects)}
	for i in range(polys.size()):
		var pd: Dictionary = polys[i]
		if String(pd.get("divider", "none")) != "median":
			continue
		if float(pd["width"]) < w + MEDIAN_SLOPE_RUN * 2.0 + 400.0 * MAP_SCALE:
			continue # too narrow: island + skirt would eat the lanes
		var ilayer := int(pd.get("layer", 0))
		var cpath: PackedVector2Array = pd.get("cpath", PackedVector2Array())
		if cpath.size() < 2:
			# Standalone callers (the 2D wall pass) sample raw polylines;
			# rebuild the same cleaned path the 3D ribbon/median pass uses.
			var fringe := 0.0
			if String(pd.get("sidewalk", "both")) != "none":
				fringe = maxf(0.0, float(pd.get("sidewalk_w", SIDEWALK_W_DEFAULT)) \
					* SIDEWALK_WIDEN + SIDEWALK_GAP) + ROAD_SHOULDER_W
			cpath = clean_road_path(pd["pts"] as PackedVector2Array,
				float(pd["width"]), fringe)
			pd["cpath"] = cpath # shared with City3D's ribbon/strip pass
		for run in _median_runs(cpath, _median_blocks(cpath, i, polys,
				nose_len, island_half, junctions, jrects,
				jgrid, rctx, zctx, ilayer)):
			out.append({"pts": run, "layer": ilayer})
	return out


## Blocked centerline intervals for one median path: [Vector2(a, b)] in
## cumulative-s pixels, merged and sorted. Two rules, merged:
## Junction discs grown by the nose length (nose tips clear the crossing
## asphalt by MEDIAN_END_SETBACK), and crossing-road corridors (asphalt
## + that road's sidewalk fringe on the junction side, grown by nose +
## margin so tips clear the corridor edge too). Corridor radii divide by
## sin(crossing angle) so oblique crossings gap their true footprint;
## near-parallel roads are siblings, never crossings.
static func _median_blocks(cpath: PackedVector2Array, road_idx: int, polys: Array,
		nose_len: float, island_half: float, junctions: Array, jrects: Array,
		jgrid: Dictionary, rctx: Dictionary, zctx: Dictionary,
		road_layer: int = 0) -> Array:
	var blocks: Array = []
	if cpath.size() < 2:
		return blocks
	var n := cpath.size()
	var cum := PackedFloat32Array()
	cum.append(0.0)
	for k in range(1, n):
		cum.append(cum[k - 1] + cpath[k].distance_to(cpath[k - 1]))
	var total: float = cum[n - 1]
	# Path-local segment grid for the circle-overlap rules: junctions and
	# crossing corridors only need the path segments around them.
	var cidx := build_segment_index([{"pts": cpath}])
	var rb := Rect2(cpath[0], Vector2.ZERO)
	for q in cpath:
		rb = rb.expand(q)
	var seen := {}
	var jnear: Array = []
	for ji in query_rect_grid(jgrid, rb):
		if seen.has(ji):
			continue
		seen[ji] = true
		if not (jrects[ji] as Rect2).intersects(rb):
			continue
		if int((junctions[ji] as Dictionary).get("layer", 0)) != road_layer:
			continue # overpass junction: not on this deck
		jnear.append(ji)
		var jd: Dictionary = junctions[ji]
		# Asphalt rule: nose tips stop SETBACK past the crossing asphalt.
		blocks.append_array(_circle_path_blocks(cpath, cum,
			jd["pos"], float(jd["half"]) + MEDIAN_END_SETBACK + nose_len,
			cidx))
	# Corridor rule, anchored at each nearby junction: which roads cross
	# there, and how wide is each crossing footprint (with sidewalks)?
	for ji in jnear:
		var jp: Vector2 = (junctions[ji] as Dictionary)["pos"]
		var jlayer: int = int((junctions[ji] as Dictionary).get("layer", 0))
		var cross: Array
		if (rctx["cross"] as Dictionary).has(ji):
			cross = (rctx["cross"] as Dictionary)[ji]
		else:
			cross = _junction_crossings(ji, jp, polys, rctx, nose_len, jlayer)
			(rctx["cross"] as Dictionary)[ji] = cross
		if cross.is_empty():
			continue
		var a_hit := _closest_on_polyline(jp, cpath)
		var t_a: Vector2 = a_hit[1]
		for cr in cross:
			var t_b: Vector2 = (cr as Dictionary)["t"]
			if absf(t_a.dot(t_b)) > MEDIAN_PARALLEL_DOT:
				continue # sibling carriageway, not a crossing
			var sin_theta := maxf(absf(t_a.cross(t_b)), 0.5)
			var r_b := (float((cr as Dictionary)["outer"]) + nose_len \
				+ MEDIAN_END_MARGIN) / sin_theta
			blocks.append_array(_circle_path_blocks(cpath, cum, jp, r_b,
				cidx))
	# Zebra rule: any crossing whose paint span covers the island
	# footprint splits the centerline (see _zebra_path_blocks). The
	# grid prefilter keeps each avenue to nearby paint only.
	var near_zebras: Array = []
	if not (zctx["items"] as Array).is_empty():
		var zseen := {}
		for zi in query_rect_grid(zctx["grid"], rb):
			if zseen.has(zi):
				continue
			zseen[zi] = true
			if ((zctx["rects"] as Array)[zi] as Rect2).intersects(rb):
				var zitem: Dictionary = (zctx["items"] as Array)[zi]
				if int(zitem.get("layer", 0)) != road_layer:
					continue
				near_zebras.append(zitem)
	blocks.append_array(_zebra_path_blocks(cpath, cum, total, near_zebras,
		island_half, nose_len))
	blocks.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.x < b.x)
	var merged: Array = []
	for b in blocks:
		var cur: Vector2 = b
		cur.x = clampf(cur.x, 0.0, total)
		cur.y = clampf(cur.y, 0.0, total)
		if cur.y - cur.x <= 1.0:
			continue
		if merged.is_empty() or cur.x > (merged[merged.size() - 1] as Vector2).y:
			merged.append(cur)
		else:
			var prev: Vector2 = merged[merged.size() - 1]
			merged[merged.size() - 1] = Vector2(prev.x, maxf(prev.y, cur.y))
	return merged


## Roads crossing at one junction: [{outer, t}] with the crossing
## road's corridor extent on the junction side (asphalt half-width plus
## that side's sidewalk fringe) and its tangent there. Computed once per
## junction and shared by every avenue meeting there. A cheap
## bbox-distance reject runs before any segment walk (exact: the closest
## polyline point lies inside the bbox, so bbox distance lower-bounds
## the true distance).
static func _junction_crossings(ji: int, jp: Vector2, polys: Array,
		rctx: Dictionary, nose_len: float, jlayer: int = 0) -> Array:
	var out: Array = []
	var reach: float = rctx["reach"]
	var seg_idx: Dictionary = rctx["seg_idx"]
	# Segment-index query: only centerlines inside the corridor are
	# projected. The old road-AABB scan walked every nearby road's whole
	# polyline (long avenues dominate this pass).
	for e in _project_roads_at(jp, polys, seg_idx, reach):
		var rj := int(e["idx"])
		var bd: Dictionary = polys[rj]
		if int(bd.get("layer", 0)) != jlayer:
			continue # stacked deck on another grade: not a crossing here
		var b_half := float(e["half"])
		var b_sw := float(bd.get("sidewalk_w", SIDEWALK_W_DEFAULT)) * SIDEWALK_WIDEN
		var thr := b_half + maxf(0.0, b_sw + SIDEWALK_GAP) \
			+ nose_len + MEDIAN_END_MARGIN
		if float(e["d2"]) > thr * thr:
			continue
		var t_b: Vector2 = e["tangent"]
		# Which side of the road is the junction on? Only that side's
		# sidewalk fringe counts toward the footprint.
		var rel: Vector2 = jp - (e["point"] as Vector2)
		var bn := Vector2(-t_b.y, t_b.x)
		var b_side := String(bd.get("sidewalk", "both"))
		var fringe := 0.0
		if b_side == "both" \
				or (b_side == "left" and rel.dot(bn) >= 0.0) \
				or (b_side == "right" and rel.dot(bn) < 0.0):
			fringe = maxf(0.0, b_sw + SIDEWALK_GAP)
		out.append({"outer": b_half + fringe, "t": t_b})
	return out


## Squared distance from a point to a rect (0 when inside).
static func _rect_point_dist2(r: Rect2, p: Vector2) -> float:
	var dx := maxf(r.position.x - p.x, 0.0) \
		+ maxf(p.x - (r.position.x + r.size.x), 0.0)
	var dy := maxf(r.position.y - p.y, 0.0) \
		+ maxf(p.y - (r.position.y + r.size.y), 0.0)
	return dx * dx + dy * dy


## Circle overlap with a path as s-intervals (path + cumulative-s given).
static func _circle_path_blocks(cpath: PackedVector2Array,
		cum: PackedFloat32Array, c: Vector2, r: float,
		cidx: Dictionary = {}) -> Array:
	var out: Array = []
	if not cidx.is_empty():
		# Indexed variant: only segments whose grid cell overlaps the
		# circle are tested. Long avenues cross many junctions, and the
		# old whole-path walk per junction was quadratic in path length.
		var seg_a: PackedVector2Array = cidx["a"]
		var seg_b: PackedVector2Array = cidx["b"]
		var seg_local: PackedInt32Array = cidx["local"]
		var grid: Dictionary = cidx["grid"]
		var x0 := int(floor((c.x - r) / SEG_CELL))
		var y0 := int(floor((c.y - r) / SEG_CELL))
		var x1 := int(floor((c.x + r) / SEG_CELL))
		var y1 := int(floor((c.y + r) / SEG_CELL))
		for gx in range(x0, x1 + 1):
			for gy in range(y0, y1 + 1):
				var cell: Variant = grid.get(Vector2i(gx, gy))
				if cell == null:
					continue
				for si in (cell as Array):
					var a := seg_a[si]
					var b := seg_b[si]
					var hit = _circle_seg_hit(a, b, c, r)
					if hit != null:
						var local := seg_local[si]
						var seg_len := a.distance_to(b)
						var t: Vector2 = hit
						out.append(Vector2(float(cum[local]) + t.x * seg_len,
							float(cum[local]) + t.y * seg_len))
		return out
	var s := 0.0
	for k in range(cpath.size() - 1):
		var seg_len := cpath[k].distance_to(cpath[k + 1])
		var hit = _circle_seg_hit(cpath[k], cpath[k + 1], c, r)
		if hit != null:
			var t: Vector2 = hit
			out.append(Vector2(s + t.x * seg_len, s + t.y * seg_len))
		s += seg_len
	return out


## Zebra overlap with a median path as s-intervals: every crossing
## (auto or manual) whose across-span covers the island footprint cuts
## the centerline for its along-depth plus nose clearance, so island
## noses stop outside the paint instead of straddling it.
static func _zebra_path_blocks(cpath: PackedVector2Array,
		cum: PackedFloat32Array, total: float, items: Array,
		island_half: float, nose_len: float) -> Array:
	var out: Array = []
	if cpath.size() < 2 or items.is_empty():
		return out
	for z in items:
		var zd: Dictionary = z
		var zp: Vector2 = zd.get("pos", Vector2.ZERO)
		var yaw := deg_to_rad(float(zd.get("angle", 0.0)))
		var zt := Vector2(sin(yaw), cos(yaw))
		var zu := Vector2(-zt.y, zt.x)
		var zw := float(zd.get("width", 1000.0 * MAP_SCALE))
		var zl := float(zd.get("length", CROSSWALK_LENGTH_DEFAULT)) * CROSSWALK_WIDEN
		var hit := _closest_on_polyline(zp, cpath)
		var s_pt: Vector2 = hit[2]
		# Paint span is a rect (across x along): block only when the
		# island footprint reaches it.
		var rel: Vector2 = s_pt - zp
		var dx := maxf(absf(rel.dot(zu)) - zw * 0.5, 0.0)
		var dy := maxf(absf(rel.dot(zt)) - zl * 0.5, 0.0)
		if Vector2(dx, dy).length() > island_half:
			continue
		var ki: int = mini(int(hit[3]), cpath.size() - 2)
		var s_star: float = cum[ki] + float(hit[4]) \
			* cpath[ki].distance_to(cpath[ki + 1])
		var ext := zl * 0.5 + nose_len + MEDIAN_END_MARGIN
		out.append(Vector2(s_star - ext, s_star + ext))
	return out


## Closest point on a polyline: [dist2, segment tangent, point,
## segment index, segment t]. Extra fields append-only so existing
## [0..2] readers are unaffected.
static func _closest_on_polyline(p: Vector2, pts: PackedVector2Array) -> Array:
	var best_d2 := 1e30
	var best_t := Vector2.RIGHT
	var best_c := p
	var best_k := 0
	var best_kt := 0.0
	for k in range(pts.size() - 1):
		var a := pts[k]
		var b2 := pts[k + 1]
		var c := Geometry2D.get_closest_point_to_segment(p, a, b2)
		var d2 := p.distance_squared_to(c)
		if d2 < best_d2:
			best_d2 = d2
			best_c = c
			best_k = k
			var seg := b2 - a
			if seg.length_squared() > 0.000001:
				best_kt = clampf((p - a).dot(seg) / seg.length_squared(), 0.0, 1.0)
				best_t = seg.normalized()
			else:
				best_kt = 0.0
				best_t = Vector2.RIGHT
	return [best_d2, best_t, best_c, best_k, best_kt]


## Complement of the blocked intervals as centerline runs (interpolated
## end points included). Slivers under 200px are skipped.
static func _median_runs(cpath: PackedVector2Array, blocks: Array) -> Array:
	var runs: Array = []
	var n := cpath.size()
	if n < 2:
		return runs
	var cum := PackedFloat32Array()
	cum.append(0.0)
	for k in range(1, n):
		cum.append(cum[k - 1] + cpath[k].distance_to(cpath[k - 1]))
	var total: float = cum[n - 1]
	var bounds: Array = [0.0]
	for b in blocks:
		var cur: Vector2 = b
		var a := clampf(cur.x, 0.0, total)
		var e := clampf(cur.y, 0.0, total)
		if e - a > 1.0:
			bounds.append_array([a, e])
	bounds.append(total)
	var k := 0
	while k + 1 < bounds.size():
		var r0: float = bounds[k]
		var r1: float = bounds[k + 1]
		if r1 - r0 >= 200.0:
			runs.append(_median_subpath(cpath, cum, r0, r1))
		k += 2
	return runs


static func _median_subpath(pts: PackedVector2Array, cum: PackedFloat32Array,
		r0: float, r1: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.append(_point_at_s(pts, cum, r0))
	for k in range(pts.size()):
		if cum[k] > r0 + 1.0 and cum[k] < r1 - 1.0:
			out.append(pts[k])
	out.append(_point_at_s(pts, cum, r1))
	return out


static func _point_at_s(pts: PackedVector2Array, cum: PackedFloat32Array,
		s: float) -> Vector2:
	var n := pts.size()
	if s <= 0.0:
		return pts[0]
	if s >= cum[n - 1]:
		return pts[n - 1]
	var lo := 0
	var hi := n - 1
	while hi - lo > 1:
		var mid := (lo + hi) / 2
		if cum[mid] <= s:
			lo = mid
		else:
			hi = mid
	var seg := cum[hi] - cum[lo]
	if seg < 0.001:
		return pts[lo]
	return pts[lo].lerp(pts[hi], (s - cum[lo]) / seg)


## Circle-segment overlap as normalized [t0, t1], or null on a miss.
static func _circle_seg_hit(p0: Vector2, p1: Vector2, c: Vector2, r: float):
	if p1.distance_squared_to(p0) < 0.0001:
		if p0.distance_to(c) <= r:
			return Vector2(0.0, 1.0)
		return null
	var d := p1 - p0
	var f := p0 - c
	var a := d.length_squared()
	var b := 2.0 * f.dot(d)
	var cc := f.length_squared() - r * r
	var disc := b * b - 4.0 * a * cc
	if disc < 0.0:
		return null
	var sq := sqrt(disc)
	var t0 := (-b - sq) / (2.0 * a)
	var t1 := (-b + sq) / (2.0 * a)
	if t1 < 0.0 or t0 > 1.0:
		return null
	return Vector2(clampf(t0, 0.0, 1.0), clampf(t1, 0.0, 1.0))


# ---------------------------------------------------------------- mutation (map editor)

func add_road(points: Array, width: float, sharp: Array = [],
		lanes: int = 2, center: String = "dashed_white",
		divider: String = "none", sidewalk: String = "both",
		sidewalk_w: float = SIDEWALK_W_DEFAULT, layer: int = 0,
		bridge: bool = false, parking: float = 0.0) -> int:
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
	# `width` is the travel carriageway; the parking bays are added on top so
	# the editor switch widens the road automatically.
	var bay := clampf(parking, 0.0, ROAD_PARKING_MAX)
	var full_w := clampf(width + 2.0 * bay, ROAD_WIDTH_MIN, ROAD_WIDTH_MAX)
	roads.append({"points": pts, "width": full_w,
		"parking": bay,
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
	var sx := clampf(size.x, 200.0 * MAP_SCALE, 8000.0 * MAP_SCALE)
	var sy := clampf(size.y, 200.0 * MAP_SCALE, 8000.0 * MAP_SCALE)
	var h := clampf(height, 60.0 * MAP_SCALE, 1200.0 * MAP_SCALE)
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
	if absf(_signed_area(clean)) < 5000.0 * MAP_SCALE * MAP_SCALE:
		return -1
	if Geometry2D.triangulate_polygon(clean).is_empty():
		return -1
	var h := clampf(height, 60.0 * MAP_SCALE, 1200.0 * MAP_SCALE)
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
		radius: float = FLOOR_DEFAULT_RADIUS,
		color_hex: String = "") -> int:
	var sx := clampf(size.x, FLOOR_MIN_SIZE, FLOOR_MAX_SIZE)
	var sy := clampf(size.y, FLOOR_MIN_SIZE, FLOOR_MAX_SIZE)
	var r := clampf(radius, 0.0, minf(sx, sy) * 0.5)
	var d := {"pos": center, "size": Vector2(sx, sy), "radius": r}
	if color_hex != "":
		d["color"] = color_hex
	floors.append(d)
	_notify_changed()
	return floors.size() - 1


## Custom-outline floor from world-space vertices. Returns -1 when the
## polygon is degenerate (fewer than 3 distinct points, ~zero area, or
## untriangulatable). Rect slabs stay on add_floor().
func add_floor_poly(points_world: Array,
		radius: float = FLOOR_DEFAULT_RADIUS,
		color_hex: String = "") -> int:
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
	var fd := {"pos": r.get_center(), "size": r.size,
		"radius": rad, "points": pts}
	if color_hex != "":
		fd["color"] = color_hex
	floors.append(fd)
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
	_notify_props_changed()
	return props.size() - 1


func set_prop_rot(prop_idx: int, rot_deg: float) -> bool:
	if prop_idx < 0 or prop_idx >= props.size():
		return false
	var rot := fposmod(rot_deg, 360.0)
	(props[prop_idx] as Dictionary)["rot"] = rot
	var n: Node = _prop_nodes[prop_idx]
	if is_instance_valid(n) and n.has_method("set_rot"):
		n.call("set_rot", rot)
	_notify_props_changed()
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
	_notify_props_changed()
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
		_notify_props_changed()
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
	_notify_props_changed()
	return true


func set_prop_radius(prop_idx: int, radius: float) -> bool:
	if prop_idx < 0 or prop_idx >= props.size():
		return false
	(props[prop_idx] as Dictionary)["radius"] = clampf(radius, 5.0, 400.0)
	_sync_prop_node(prop_idx)
	_notify_props_changed()
	return true


func set_prop_foot(prop_idx: int, foot: Vector2) -> bool:
	if prop_idx < 0 or prop_idx >= props.size():
		return false
	(props[prop_idx] as Dictionary)["foot"] = Vector2(
		clampf(foot.x, 0.0, 800.0), clampf(foot.y, 0.0, 800.0))
	_sync_prop_node(prop_idx)
	_notify_props_changed()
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


## A car flattened a knockable prop (streetlight, utility pole or panel sign;
## see prop.gd knock_over and car.gd _try_knock_prop). Only the prop's data and
## its 2D footprint change here; City3D listens to prop_knocked and replaces the
## standing batch instances. Returns false if the node is not one of our props.
func knock_prop_over(node: Node, velocity: Vector2) -> bool:
	var idx := _prop_nodes.find(node)
	if idx < 0 or idx >= props.size():
		return false
	var d: Dictionary = props[idx]
	if not PropScript.KNOCKABLE_IDS.has(String(d.get("id", ""))):
		return false
	if bool(d.get("fallen", false)):
		return true
	var dir := velocity.normalized()
	if dir.length_squared() < 0.001:
		dir = Vector2.RIGHT
	d["fallen"] = true
	d["fall_dir"] = dir
	prop_knocked.emit(idx, dir)
	return true


func remove_prop_at(p: Vector2) -> bool:
	var i := prop_at(p)
	if i < 0:
		return false
	props.remove_at(i)
	var n: Node = _prop_nodes[i]
	_prop_nodes.remove_at(i)
	if is_instance_valid(n):
		n.queue_free()
	_notify_props_changed()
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
	for n in _building_nodes + _prop_nodes + _parking_nodes:
		if is_instance_valid(n):
			(n as Node).queue_free()
	_building_nodes.clear()
	_prop_nodes.clear()
	_parking_nodes.clear()
	_parking_spots.clear()
	_parking_sig = -1
	_clear_dynamic_parked()
	_parked_knocked.clear()
	_road_frame.clear()
	_road_frame_dirty = true
	_road_hit_cache = []
	_road_hit_sig = -1
	_road_sig = 0


func _notify_changed() -> void:
	# Roads/crosswalks decide where the raised medians are, so a layout edit
	# invalidates the shared road frame. The signature check keeps
	# building/floor-only edits a no-op.
	var sig := hash(roads) ^ hash(crosswalks)
	if sig != _road_sig:
		_road_sig = sig
		_road_frame_dirty = true
	map_changed.emit()


## Prop-only edit: no road frame, street mesh, traffic or pedestrian state
## depends on props. Emitting only props_changed keeps a plant/rotate/erase
## from rebuilding the whole city (the road-ribbon pass alone cost seconds
## on the default island).
func _notify_props_changed() -> void:
	props_changed.emit()


# ---------------------------------------------------------------- save / load

func to_dict() -> Dictionary:
	var b: Array = []
	for d in buildings:
		var c: Color = d["color"]
		var be := {"pos": [d["pos"].x, d["pos"].y],
			"size": [d["size"].x, d["size"].y],
			"height": float(d["height"]), "color": c.to_html()}
		# Optional dev-mode wall texture folder (see building_texture.gd).
		# Machine-local user:// path; the shipped map never carries one.
		if d.has("texture") and not String(d["texture"]).is_empty():
			be["texture"] = String(d["texture"])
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
		var pe := {"pos": [d["pos"].x, d["pos"].y], "id": String(d["id"]),
			"rot": float(d.get("rot", 0.0)),
			"hscale": clampf(float(d.get("hscale", 1.0)), 0.5, 2.5),
			"slices": (d.get("slices", []) as Array).duplicate(),
			"radius": float(d.get("radius", PALM_RADIUS)),
			"foot": [foot_v.x, foot_v.y]}
		if bool(d.get("fallen", false)):
			var fd: Vector2 = d.get("fall_dir", Vector2.RIGHT)
			pe["fallen"] = true
			pe["fall_dir"] = [fd.x, fd.y]
		pr.append(pe)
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
			"parking": float(n["parking"]),
			"lanes": int(n["lanes"]), "center": String(n["center"]),
			"divider": String(n["divider"]), "sidewalk": String(n["sidewalk"]),
			"sidewalk_w": float(n["sidewalk_w"]),
			"layer": int(n["layer"]), "bridge": bool(n["bridge"]),
			"oneway": bool(n["oneway"]), "oneway_dir": int(n["oneway_dir"])})
	var cw: Array = []
	for c in crosswalks:
		var cd: Dictionary = c
		cw.append({"pos": [(cd["pos"] as Vector2).x, (cd["pos"] as Vector2).y],
			"angle": float(cd.get("angle", 0.0)),
			"width": float(cd.get("width", 1000.0 * MAP_SCALE)),
			"length": float(cd.get("length", CROSSWALK_LENGTH_DEFAULT))})
	var fl: Array = []
	for f in floors:
		var fd: Dictionary = f
		var fe := {"pos": [(fd["pos"] as Vector2).x, (fd["pos"] as Vector2).y],
			"size": [(fd["size"] as Vector2).x, (fd["size"] as Vector2).y],
			"radius": float(fd.get("radius", FLOOR_DEFAULT_RADIUS))}
		if fd.has("color"):
			fe["color"] = String(fd["color"])
		if fd.has("points") and (fd["points"] as Array).size() >= 3:
			var fparr: Array = []
			for q in (fd["points"] as Array):
				var fv: Vector2 = q
				fparr.append([fv.x, fv.y])
			fe["points"] = fparr
		fl.append(fe)
	return {"version": 8, "roads": rd, "buildings": b, "props": pr,
		"crosswalks": cw, "floors": fl,
		"_meta": {"source": "user save",
			"map_version": DEFAULT_MAP_VERSION}}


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
				var roneway := bool(r.get("oneway", lanes <= 1))
				var ronedir := 1 if int(r.get("oneway_dir", 1)) >= 0 else -1
				roads.append({"points": parr,
					"width": clampf(float(r.get("width", ROAD_W)), ROAD_WIDTH_MIN, ROAD_WIDTH_MAX),
					"parking": clampf(float(r.get("parking", 0.0)), 0.0, ROAD_PARKING_MAX),
					"sharp": sflags, "lanes": lanes, "center": center,
					"divider": divider, "sidewalk": sidewalk,
					"sidewalk_w": sww, "layer": rlayer, "bridge": rbridge,
					"oneway": roneway, "oneway_dir": ronedir})
	else:
		# v1 migration: avenues + rect slabs become straight 2-point roads.
		# 2-point roads are straight lines either way; store all-smooth.
		var ow := clampf(float(d.get("road_w", ROAD_W)), ROAD_WIDTH_MIN, ROAD_WIDTH_MAX)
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
			"width": clampf(float(cw.get("width", 1000.0 * MAP_SCALE)), 200.0 * MAP_SCALE, 4000.0 * MAP_SCALE),
			"length": clampf(float(cw.get("length",
				CROSSWALK_LENGTH_DEFAULT)), 120.0 * MAP_SCALE, 1200.0 * MAP_SCALE)})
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
		var fcolor := String(f.get("color", ""))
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
			var fpd := {"pos": frr.get_center(), "size": frr.size,
				"radius": clampf(frad, 0.0,
					minf(frr.size.x, frr.size.y) * 0.5),
				"points": fwpts}
			if fcolor != "":
				fpd["color"] = fcolor
			floors.append(fpd)
			continue
		var frd := {"pos": Vector2(float(fpos[0]), float(fpos[1])),
			"size": Vector2(fsx, fsy), "radius": frad}
		if fcolor != "":
			frd["color"] = fcolor
		floors.append(frd)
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
		var tex_dir := String(b.get("texture", ""))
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
			_building_nodes.append(bnode)
			var rr := Rect2(wpts[0], Vector2.ZERO)
			for q in wpts:
				rr = rr.expand(q)
			var pd := {"pos": cc, "size": rr.size,
				"height": bh, "color": col, "points": wpts}
			if not tex_dir.is_empty():
				pd["texture"] = tex_dir
			buildings.append(pd)
			continue
		var bnode2 = BuildingScript.new()
		bnode2.position = center
		bnode2.setup(Vector2(float(size[0]), float(size[1])),
			float(b.get("height", 250.0)), col)
		add_child(bnode2)
		var rd := {"pos": center,
			"size": Vector2(float(size[0]), float(size[1])),
			"height": float(b.get("height", 250.0)), "color": col}
		if not tex_dir.is_empty():
			rd["texture"] = tex_dir
		buildings.append(rd)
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
		var fallen := bool(p.get("fallen", false))
		var fall_dir := Vector2.RIGHT
		if p.has("fall_dir") and p["fall_dir"] is Array \
				and (p["fall_dir"] as Array).size() >= 2:
			var fda: Array = p["fall_dir"]
			fall_dir = Vector2(float(fda[0]), float(fda[1]))
			if fall_dir.length_squared() < 0.001:
				fall_dir = Vector2.RIGHT
			else:
				fall_dir = fall_dir.normalized()
		if fallen:
			pnode.set_knocked(true)
		var pdata := {"pos": center2, "id": pid,
			"slices": pslices.duplicate(),
			"radius": pradius, "rot": rot2, "foot": pfoot,
			"hscale": phs}
		if fallen:
			pdata["fallen"] = true
			pdata["fall_dir"] = fall_dir
		props.append(pdata)
		_prop_nodes.append(pnode)
	_notify_changed()
	return true
