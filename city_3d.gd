@tool
extends Node3D
## Genuine 3D city visuals for a top-down shooter: real BoxMesh towers
## seen straight from above through a perspective camera (tower faces
## show via natural perspective parallax toward the screen edges, like
## classic top-down shooters), lit by a shadow-casting sun.
## 2D gameplay (player, collisions, HUD) is untouched: one 2D unit maps
## to one 3D unit (x -> x, y -> z) and the Camera3D hovers directly over
## the player, mirroring the Camera2D (position + look-ahead + zoom) every
## frame, so the 3D towers stay aligned with their invisible 2D footprints.
##
## Day-night cycle: time_of_day (0-24h) advances automatically; a full
## day lasts cycle_duration_minutes (default 20). Scrub time_of_day in
## the inspector to preview/override lighting in the editor
## (preview_in_editor) or pause the cycle at runtime (auto_cycle=false).

@export_group("Day-Night Cycle")
## Master switch. Off = classic fixed noon lighting.
@export var day_night_enabled: bool = true:
	set(v):
		day_night_enabled = v
		if is_node_ready():
			_update_day_night()
## Full 24h day length in minutes (20 = ~50s per game-hour).
@export_range(1.0, 120.0, 0.5) var cycle_duration_minutes: float = 20.0:
	set(v):
		cycle_duration_minutes = maxf(0.5, v)
## Current time in hours. Scrub in the editor to preview lighting.
@export_range(0.0, 24.0, 0.1) var time_of_day: float = 12.0:
	set(v):
		time_of_day = clampf(fposmod(v, 24.0), 0.0, 24.0) if v >= 0.0 else 0.0
		if is_node_ready():
			_update_day_night()
	get:
		return time_of_day
## Advance time automatically in the running game.
@export var auto_cycle: bool = true
## Apply time_of_day lighting in the editor viewport (inspector scrub).
@export var preview_in_editor: bool = true
## Also advance time in the editor (for previewing the cycle unattended).
@export var animate_in_editor: bool = false

const CityLayout = preload("res://city.gd")
const ASPHALT_SHADER := preload("res://road_asphalt.gdshader")
const SIDEWALK_SHADER := preload("res://sidewalk.gdshader")
const GRASS_SHADER := preload("res://grass.gdshader")
const SAND_SHADER := preload("res://sand.gdshader")
const WATER_SHADER := preload("res://water.gdshader")
const SHORE_BLEND_SHADER := preload("res://shore_blend.gdshader")
const CROSSWALK_SHADER := preload("res://crosswalk.gdshader")

const BASE_Y = 48.0 # top of lot slabs; tower bases sit here
const SIDE_TOP = 26.0 # top of sidewalk / road slabs (raised above grass so streets read elevated)
const FOV = 50.0 # perspective field of view (degrees)

# Junction-aware road marking masks (see _ribbon / road_asphalt.gdshader).
# Outer edge paint lives EDGE_INSET px inside the asphalt edge (must match
# the shader's edge_inset); masks are evaluated at the paint-line positions
# so the white lines stop exactly at crossing asphalt instead of running
# through the junction. FADEs give a soft transverse cut so the line ends
# do not alias.
const EDGE_INSET := 60.0
const EDGE_MASK_FADE := 170.0
const CENTER_MASK_FADE := 170.0
# Centerline resample spacing for ribbons + derived strips. 60px (was 120px)
# halves chord error on curves; the error is magnified by the ~900px lateral
# offset of sidewalk outer edges, so 120px read as visibly polygonal while
# 60px stays smooth. Round joins below remove the remaining faceting.
const ROAD_SAMPLE_STEP := 60.0

# Palm prop stacking (port of ObjectEditor.sprite3 `render`): one flat quad
# per myData slice, bottom->top. Scratch stamps each slice bigger than the
# last (base size 90 + modelScale*6000 per slice, modelScale=0.0009) with a
# parallax offset; with a real perspective camera the same read comes from
# stacking the quads vertically, so no manual offset is needed.
#
# SVG import note: every prop svg is imported with svg/scale=4.0 (see
# *.svg.import), so Texture2D.get_size() returns 4x the native svg px.
# Quad sizes must divide that out (SVG_TEX_SCALE) before applying the
# logical Scratch scale, otherwise palms render ~8.9x too broad
# (4x import x 2/0.9 base) and the non-stacked stop sign 4x too broad.
const SVG_TEX_SCALE := 4.0 # must match svg/scale in the prop *.svg.import files
const PROP_BASE_Y = BASE_Y + 16.0 # plaza disc top; palms ring the plaza
const PROP_SLICE_H := 48 # 26.0 * 1.25; palms stand 0.25x taller
const PROP_BASE_SCALE := 0.9 # Scratch base size 90 (% -> x0.9 of native svg px)
const PROP_GROW := 0.054 # 0.0009 * 6000 / 100 per slice
const PROP_SWAY_SLICES := ["pt-4", "pt-5"] # frond slices the wind moves
# Lamp slices (st-*) use near-white #aaaaaa fills; under the bright sun +
# ambient that blows out to pure white on upward-facing quads while the dark
# palm browns stay balanced. Tint lamp quads down so the gray reads as gray.
const LAMP_TINT := Color(0.55, 0.55, 0.55)
const PALM_TEX := {
	"pt-1": preload("res://assets/objects/pt-1.svg"),
	"pt-1a": preload("res://assets/objects/pt-1a.svg"),
	"pt-2": preload("res://assets/objects/pt-2.svg"),
	"pt-3": preload("res://assets/objects/pt-3.svg"),
	"pt-4": preload("res://assets/objects/pt-4.svg"),
	"pt-5": preload("res://assets/objects/pt-5.svg"),
	"st-1": preload("res://assets/objects/st-1.svg"),
	"st-2": preload("res://assets/objects/st-2.svg"),
	"st-3": preload("res://assets/objects/st-3.svg"),
}
# Stop sign: one vertical plane per face (pole is baked into the svgs).
# Kept at project root (res://stopFront.svg / res://stopBack.svg).
const STOP_TEX := {
	"stopFront": preload("res://stopFront.svg"),
	"stopBack": preload("res://stopBack.svg"),
}
const STOP_SCALE := 4.0 # logical scale on NATIVE svg px: 53x113px svg -> ~212x453px sign, reads next to palms. Applied after dividing out SVG_TEX_SCALE.
const STOP_FACE_GAP := 3.0 # front/back quads offset so they never Z-fight
# NOTE: Godot's svg importer drops <text> elements, so the STOP lettering
# is baked into stopFront.svg as vector paths (Highway Gothic Condensed
# outlines generated from HWYGCOND.TTF at the artist's layout) instead of
# relying on a Label3D (default 12px outline + 500px layout box offset).
# Signs stand on the grass (top y=0), not on the old plaza disc: PROP_BASE_Y
# floats 64px up, which reads as hovering once a thin panel + detached
# shadow are involved. 1px lift avoids a coplanar bottom edge with the grass.
const SIGN_BASE_Y := 1.0

# Island ground (grass shape from res://assets/island_shape.svg via
# IslandShape, baked then x4 by MAP_SCALE): grass cap at y=0, sand beach ring slightly
# below, ocean plane beneath, plus a blend band straddling the grass
# edge that cross-fades grass<->sand. The beach is a true miter-clamped
# offset of the grass edge (CityLayout.beach_polygon), so sharp corners
# get clean bevels instead of scaled spikes. 2D gameplay
# (city.gd clamp_to_island) uses the same polygons so the walkable
# area matches the visuals 1:1.
const WATER_TOP := -46.0
const WATER_BOTTOM := -62.0
const BEACH_TOP := -10.0
const GRASS_TOP := 0.0
const ISLAND_BOTTOM := -70.0
# Shoreline blend band: closed ribbon centered on the grass edge that
# cross-fades grass<->sand (see _shore_band + shore_blend.gdshader).
const SHORE_BLEND_WIDTH := 7200.0 # 4x upscale to match the 4x beach ring
const SHORE_BLEND_Y := GRASS_TOP + 6.0
const SAND_COLOR := Color(0.76, 0.70, 0.50)
const WATER_COLOR := Color(0.11, 0.30, 0.55)

# Roadside furniture (Google-Maps-style derived layers).
const SIDEWALK_Y := SIDE_TOP - 6.0 # below asphalt lips, above grass
# Slightly elevated street slab: vertical curb skirts drop from the slab
# tops toward the grass so roads/sidewalks read raised (plus a thin
# shadow line on the grass). Drops are fixed so the tops stay inside the
# ground stack budget below the actor quads.
const ROAD_CURB_DROP := 30.0
const SIDEWALK_CURB_DROP := 28.0
const ROAD_CURB_COLOR := Color(0.13, 0.13, 0.14)
const SIDEWALK_CURB_COLOR := Color(0.42, 0.42, 0.40)
# Negative gap tucks the slab edge under the asphalt (sidewalks sit below
# the road ribbons, so the overlap hides with no Z-fight and no grass seam).
# the road ribbons, so the overlap hides with no Z-fight and no grass seam).
const SIDEWALK_GAP := -100.0 # curb overlap tucked under asphalt edge
# Sidewalks were ~20% too narrow vs. spec, so widths scale by 1/0.8.
const SIDEWALK_WIDEN := 1.25
const SIDEWALK_COLOR := Color(0.62, 0.62, 0.60) # legacy flat tint (shader now)
# Placeable concrete floor slabs (block sidewalks): joint-free poured
# concrete (same shader as sidewalks with joints off) with rounded
# corners and a curb skirt. Walkable: no collider, player passes over.
# Slabs sit just below the derived road sidewalks so overlapping road
# furniture layers cleanly on top; per-slab epsilon avoids z-fighting
# between stacked slabs.
const FLOOR_Y_BASE := SIDEWALK_Y - 2.0
const FLOOR_Y_STEP := 0.3
const FLOOR_STACK_BUDGET := 4.8
const FLOOR_CURB_DROP := 28.0
const FLOOR_CORNER_SEGS := 6 # arc steps per rounded corner
# Avenue medians build as slightly raised islands: a grass crown outlined
# by a flat concrete rim, with a sloped concrete skirt falling to the
# asphalt. Island top sits MEDIAN_Y_OFF above the topmost road asphalt.
const MEDIAN_Y_OFF := 30.0
# Concrete outline border each side of the grass crown.
const MEDIAN_RIM_W := 25.0
# Island run-up past crossing asphalt: island nose tips stop this far
# past the crossing asphalt (the straight skirt ends one nose length
# further out), so each segment ends just past the intersection and
# stays clear of the crosswalks waiting outside it (auto zebra near
# edges sit ~210px past the disc).
const MEDIAN_END_SETBACK := 100.0
# Nose tip clearance past a crossing road's full corridor (asphalt +
# sidewalks): tips stop this far outside the corridor edge.
const MEDIAN_END_MARGIN := 40.0
# A nearby road running nearly parallel (|tangent dot| above this) is a
# sibling carriageway, not a crossing: it never extends island gaps.
const MEDIAN_PARALLEL_DOT := 0.86
# Rounded intersection corners (real-road curb radii): road legs stay
# perfectly straight and constant-width through the junction; only the
# outer corner where two road edges meet is rounded with a curb radius,
# like the reference (straight legs, radiused outer corners, sharp
# crossing interior). Corner radius is clamped per corner from the two
# nominal half-widths (min*0.9) into [CORNER_RADIUS_MIN, CORNER_RADIUS_MAX].
const CORNER_RADIUS_MIN := 300.0
const CORNER_RADIUS_MAX := 900.0
# Corner fillets never extend deeper than this fraction of the smaller
# mouth half-width past the tip into the grass quadrant, so acute
# (oblique-crossing) corners stay compact instead of blobbing outward.
const CORNER_BITE_FRAC := 0.6
# Station tolerance (px) for deciding whether a junction sits at a road's
# end (terminating road: one outward arm) or mid-path (through road: two
# arms). Deliberately SMALL (one sample spacing + slack): the closest
# point's arclength is compared against the true path ends. A large
# tolerance (e.g. junction half-width) misclassifies short block segments
# — a mid-segment junction reads as "near an end" and emits a single arm
# pointing INTO the junction, building patches inside the crossing while
# the real outer corners stay sharp.
const CORNER_END_TOL := 200.0
# Horizontal run of the sloped concrete skirt around the island.
const MEDIAN_SLOPE_RUN := 60.0
# Per-road Y steps stay well below the actor quads (ActorMirror3D base_y
# 70 + z*2.5 -> player body ~70, head ~90, shortest tower top ~108): the
# old 10px step pushed later roads / crosswalks above the player so the
# zebra painted over them. 2px still separates overlapping junction
# asphalt (tight clip planes keep depth precision comfy) while even ~15
# roads stay under the player.
const ROAD_Y_STEP := 2.0
const SIDEWALK_Y_STEP := 1.0
const CROSSWALK_LIFT := 4.0 # above the topmost road ribbon
# Grade separation: one Y band per OSM layer. Step clears the tallest
# curb skirt below (road 30px + sidewalk 28px) plus the per-road stack, so
# a bridge deck never pierces the grade asphalt beneath it. Layer -5..5
# maps to bands; grade (0) stays at the legacy heights so hand-made maps
# (all layer 0) render byte-identical Y.
const LAYER_Y_STEP := 90.0
# Real imports carry ~2300 roads: the legacy per-road lift (budget/count)
# collapses to ~0.003px and stacked ribbons z-fight. Quantize to
# SUBLEVELS bands cycling by road index: overlaps almost always land on
# different sublevels (>=0.5px apart, resolvable with the tightened clip
# planes below) while the whole stack stays inside ROAD_STACK_BUDGET.
const ROAD_SUBLEVELS := 16
# Ground stack budget: road base (SIDE_TOP+2=28) + stack must stay below
# the lowest actor quad (~67.5, hands at rest) so paint never covers the
# player. Roads + crosswalks top out at 28 + 8 + 4 = 40; median islands
# poke above the zebras (28 + 8 + 30 = 66) so crossing stripes run up to
# the island edge instead of painting over the grass.
const ROAD_STACK_BUDGET := 8.0
const CROSSWALK_COLOR := Color(0.78, 0.78, 0.76)
const CROSSWALK_BAR := 140.0 # zebra bar width across the road
const CROSSWALK_GAP := 140.0 # gap between bars
# Crosswalk bars render 50% longer along the road (towards traffic),
# i.e. the along-road depth, not the across-road span.
const CROSSWALK_WIDEN := 1.5

var _cam: Camera3D
var _sun: DirectionalLight3D
var _fill: DirectionalLight3D
var _env: Environment
var _built := false
var _mats: Dictionary = {}
var _flat_mats: Dictionary = {}
var _road_mats: Dictionary = {}
var _prop_mats: Dictionary = {}
# Shared crosswalk paint material (one instance reused across rebuilds).
var _crosswalk_mat: ShaderMaterial = null
# Shared concrete roof material: the same sidewalk shader, so tower tops
# read as poured concrete matching the streets.
var _concrete_mat: ShaderMaterial = null
# Legacy shared corner material slot (kept so old member lookups never
# break; fillets now use the plain-asphalt _road_mat instance).
var _corner_grass_shared: ShaderMaterial = null
var _sway: Array = [] # {hold: Node3D, phase: float} for wind-swayed slices
var _city: Node = null
var _rebuild_pending := false
# Persistent ground (island + ocean): static, rebuilt once. Full rebuilds
# on every placement used to re-tessellate the 180x180 water plane,
# re-run the beach offset (Clipper on 1016 pts) and re-triangulate the
# island cap — the dominant cost of the placement lag spike.
var _ground: Node3D = null


func _ready() -> void:
	_build_sky_and_sun()
	_build_camera()
	_update_day_night()


func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		# Editor: never touch the game camera / gameplay follow.
		# Optionally animate the cycle for unattended preview.
		if preview_in_editor and animate_in_editor and day_night_enabled:
			time_of_day = fposmod(time_of_day + delta * 24.0 / maxf(cycle_duration_minutes * 60.0, 1.0), 24.0)
		elif preview_in_editor and day_night_enabled:
			_update_day_night()
		return
	# Runtime: advance the clock, then run the normal city visuals.
	if day_night_enabled and auto_cycle:
		time_of_day = fposmod(time_of_day + delta * 24.0 / maxf(cycle_duration_minutes * 60.0, 1.0), 24.0)
	else:
		_update_day_night()
	if not _built and not _rebuild_pending:
		_try_build()
	_follow_player()
	_animate_props()


## Public helpers for gameplay (e.g. headlights, lamp glow).
func get_time_of_day() -> float:
	return fposmod(time_of_day, 24.0)


func get_daylight() -> float:
	# 0 = deep night, 1 = full noon.
	return clampf(sin((fposmod(time_of_day, 24.0) - 6.0) / 12.0 * PI), 0.0, 1.0)


func is_night() -> bool:
	return get_daylight() < 0.25


func set_time_of_day(hours: float) -> void:
	time_of_day = hours # setter clamps + applies lighting


# ------------------------------------------------- day-night

func _update_day_night() -> void:
	if _sun == null or _fill == null or _env == null:
		return
	if not day_night_enabled:
		_apply_lighting(12.0)
		return
	_apply_lighting(fposmod(time_of_day, 24.0))


func _apply_lighting(t: float) -> void:
	# t: hours 0-24 (0 = midnight, 12 = noon).
	# day_factor: -1 (midnight) -> 0 (6h/18h horizon) -> +1 (noon).
	var day_factor := sin((t - 6.0) / 12.0 * PI)
	var daylight := clampf(day_factor, 0.0, 1.0)
	var soft_day := pow(daylight, 0.7) # wake up fast at sunrise
	# Warm band around sunrise/sunset (horizon glow on the sun itself).
	var dusk := clampf(1.0 - absf(day_factor) * 4.0, 0.0, 1.0)
	var night := 1.0 - soft_day

	var noon_sun := Color(1.0, 0.96, 0.90)
	var dusk_sun := Color(1.0, 0.52, 0.26)
	var moon := Color(0.55, 0.68, 1.0)
	var sun_col := noon_sun.lerp(dusk_sun, dusk)
	if day_factor < 0.0:
		sun_col = sun_col.lerp(moon, clampf(-day_factor * 3.0, 0.0, 1.0))
	var day_elev := day_factor * 65.0 # +65 noon, 0 horizon, -65 midnight
	if day_factor >= 0.0:
		_sun.rotation_degrees = Vector3(-maxf(day_elev, 4.0), _sun_azimuth(t), 0.0)
		_sun.light_color = sun_col
		_sun.light_energy = lerpf(0.0, 1.15, soft_day) + dusk * 0.1
	else:
		# Moon takes the sun slot at night: low bluish light so
		# shadows stay readable instead of pitch black.
		_sun.rotation_degrees = Vector3(-maxf(-day_elev * 0.6, 12.0), _sun_azimuth(t) + 180.0, 0.0)
		_sun.light_color = moon
		_sun.light_energy = lerpf(0.16, 0.05, clampf(-day_factor, 0.0, 1.0))

	_fill.light_energy = lerpf(0.08, 0.25, soft_day)
	_fill.light_color = Color(0.65, 0.72, 0.9).lerp(Color(1.0, 0.95, 0.88), soft_day)

	_env.ambient_light_energy = lerpf(0.14, 0.75, soft_day)
	_env.ambient_light_color = Color(0.28, 0.34, 0.58).lerp(Color(0.55, 0.6, 0.7), soft_day)
	_env.background_color = Color(0.03, 0.04, 0.07).lerp(Color(0.55, 0.72, 0.90), pow(soft_day, 0.6))
	# Keep any tonemapping/glow state the water shader expects stable.
	_env.background_energy_multiplier = lerpf(0.4, 1.0, soft_day)
	_env.ambient_light_sky_contribution = lerpf(0.2, 0.6, soft_day) * (1.0 - night * 0.0)


func _sun_azimuth(t: float) -> float:
	# Matches the classic -38 deg look at noon, sweeping east->west.
	return -38.0 + (t - 12.0) / 12.0 * 180.0


# ---------------------------------------------------------------- setup

func _build_sky_and_sun() -> void:
	# Reusable across editor previews: free stale nodes from a previous
	# @tool pass before building fresh ones.
	for child_name in ["WorldEnvironment", "Sun", "Fill"]:
		var old := get_node_or_null(child_name)
		if old != null:
			remove_child(old)
			old.queue_free()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.04, 0.05, 0.07)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.55, 0.6, 0.7)
	env.ambient_light_energy = 0.75
	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	we.environment = env
	add_child(we)
	_env = env

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-52, -38, 0)
	sun.light_energy = 1.15
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 1200000.0 # 4x upscale: covers the 4x island
	add_child(sun)
	_sun = sun

	# Soft fill from the opposite side so shaded faces are not pitch black.
	var fill := DirectionalLight3D.new()
	fill.name = "Fill"
	fill.rotation_degrees = Vector3(-30, 140, 0)
	fill.light_energy = 0.25
	fill.shadow_enabled = false
	add_child(fill)
	_fill = fill


func _build_camera() -> void:
	if _cam != null and is_instance_valid(_cam):
		return
	_cam = Camera3D.new()
	_cam.name = "CityCam3D"
	_cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	_cam.fov = FOV
	_cam.near = 200.0 # 4x upscale (overwritten every frame by _follow_player anyway)
	_cam.far = 1200000.0 # 4x upscale: must reach across the 4x island + water
	# Straight top-down: no tilt, so towers are seen from above and the
	# 2D/3D views stay pixel-aligned at the screen center.
	_cam.rotation_degrees = Vector3(-90, 0, 0)
	add_child(_cam)
	_cam.position = Vector3(0, 22400, 0) # 4x upscale (recomputed every frame by _follow_player)
	if not Engine.is_editor_hint():
		_cam.make_current()


# ---------------------------------------------------------------- build

## Map-editor live rebuild: clears Streets/Props and rebuilds everything
## from the City node. Called (deferred) whenever City.map_changed fires.
func rebuild() -> void:
	_clear_geo()
	_built = false
	_rebuild_pending = false
	_try_build()


func request_rebuild() -> void:
	if _rebuild_pending:
		return
	_rebuild_pending = true
	call_deferred("rebuild")


func _clear_geo() -> void:
	for child_name in ["Streets", "Props"]:
		var n := get_node_or_null(child_name)
		if n != null:
			remove_child(n)
			n.queue_free()
	_sway.clear()
	# NOTE: material caches (_mats/_flat_mats/_road_mats/_prop_mats) are
	# intentionally KEPT across rebuilds. Clearing them forced a new
	# ShaderMaterial/StandardMaterial3D per road/building on every
	# placement (shader re-bind churn); keys already encode color/size
	# so reuse is safe and edited colors still resolve to fresh entries.


func _try_build() -> void:
	var city := get_parent().get_node_or_null("City")
	if city == null:
		return
	if city.has_method("is_map_ready") and not city.is_map_ready():
		return # City._ready has not spawned yet; retry next frame.
	if _city == null:
		_city = city
		if city.has_signal("map_changed"):
			var cb := Callable(self, "request_rebuild")
			if not city.is_connected("map_changed", cb):
				city.connect("map_changed", cb)
	# Static ground builds once and is reused by every later placement.
	_ensure_ground()
	var data: Array = city.get_buildings()
	# NOTE: data may legitimately be empty (user erased everything);
	# ground + roads still build.
	var geo := Node3D.new()
	geo.name = "Streets"
	add_child(geo)
	print("PROF-IN try_build: buildings=%d" % [data.size()])
	var t_rb := Time.get_ticks_msec()
	_build_road_ribbons(geo, city)
	print("PROF-IN ribbons: %d ms" % (Time.get_ticks_msec() - t_rb))
	var t_fl := Time.get_ticks_msec()
	_build_floors(geo, city)
	print("PROF-IN floors: %d ms" % (Time.get_ticks_msec() - t_fl))
	var t_tw := Time.get_ticks_msec()
	_build_towers(geo, data)
	print("PROF-IN towers: %d ms" % (Time.get_ticks_msec() - t_tw))
	var props: Array = city.get_props()
	if not props.is_empty():
		var pgeo := Node3D.new()
		pgeo.name = "Props"
		add_child(pgeo)
		_build_props(pgeo, props)
	_built = true


func _ensure_ground() -> void:
	# Build the static island + ocean once; later placements reuse it.
	if _ground != null and is_instance_valid(_ground):
		return
	# Drop a stale Ground node from a previous @tool pass, if any.
	var old := get_node_or_null("Ground")
	if old != null:
		remove_child(old)
		old.queue_free()
	_ground = Node3D.new()
	_ground.name = "Ground"
	add_child(_ground)
	# Ground renders first so dynamic ribbons stack above it.
	move_child(_ground, 0)
	_build_ground(_ground)


func _mat(c: Color, rough: float = 0.9) -> StandardMaterial3D:
	var key := c.to_html() + "|" + str(rough)
	if _mats.has(key):
		return _mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	_mats[key] = m
	return m


func _flat_mat(c: Color, rough: float = 0.9) -> StandardMaterial3D:
	# Same as _mat but double-sided: hand-wound flat strips (_flat_strip,
	# _zebra) share the _ribbon winding, which the asphalt shader shows
	# with cull_disabled. Solid materials need the same treatment so the
	# slabs are visible from above regardless of winding.
	var key := c.to_html() + "|" + str(rough)
	if _flat_mats.has(key):
		return _flat_mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	_flat_mats[key] = m
	return m


func _box(parent: Node3D, center: Vector3, size: Vector3, c: Color, rough: float = 0.9) -> MeshInstance3D:
	var mesh := BoxMesh.new()
	mesh.size = size
	mesh.material = _mat(c, rough)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = center
	parent.add_child(mi)
	return mi


func _boxm(parent: Node3D, center: Vector3, size: Vector3, mat: Material) -> MeshInstance3D:
	# Box with an explicit material (e.g. the concrete shader for roof
	# slabs) instead of a flat color.
	var mesh := BoxMesh.new()
	mesh.size = size
	mesh.material = mat
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = center
	parent.add_child(mi)
	return mi


func _build_ground(geo: Node3D) -> void:
	# Island map: ocean plane + sand beach ring + grass cap, all from the
	# IslandShape polygon (baked from island_shape.svg). Falls back to the
	# old square lawn if triangulation ever fails so the map never goes
	# invisible.
	var ext: float = CityLayout.EXT
	_build_water(geo, ext)
	var poly := IslandShape.polygon()
	if poly.size() < 3:
		_build_square_grass(geo, ext)
		return
	var beach := CityLayout.beach_polygon()
	var grass_mat := ShaderMaterial.new()
	grass_mat.shader = GRASS_SHADER
	var sand_mat := ShaderMaterial.new()
	sand_mat.shader = SAND_SHADER
	var sand_wall := _mat(SAND_COLOR, 0.95)
	if Geometry2D.triangulate_polygon(beach).is_empty() \
			or Geometry2D.triangulate_polygon(poly).is_empty():
		_build_square_grass(geo, ext)
		return
	# Beach ring first (below), grass cap on top; 10px of height hides
	# any overlap without parallax (straight top-down camera).
	_flat_poly(geo, beach, BEACH_TOP, sand_mat, false)
	_flat_poly(geo, poly, GRASS_TOP, grass_mat, false)
	# Soft shoreline: a blend band straddling the grass edge covers the
	# hard cap lip with a noise-wobbled grass<->sand gradient.
	var blend_mat := ShaderMaterial.new()
	blend_mat.shader = SHORE_BLEND_SHADER
	_shore_band(geo, poly, SHORE_BLEND_WIDTH, SHORE_BLEND_Y, blend_mat)
	# Close the solids: grass lip down to the beach, beach cliffs down
	# below the surf so no gap is visible from any angle.
	_wall_poly(geo, poly, GRASS_TOP, BEACH_TOP, sand_wall)
	_wall_poly(geo, beach, BEACH_TOP, ISLAND_BOTTOM, sand_wall)


func _build_water(geo: Node3D, ext: float) -> void:
	# Fancy ocean: a densely subdivided plane so the vertex swells in
	# water.gdshader have geometry to displace, shaded with animated
	# waves + procedural sky/cloud reflections. A dark slab just below
	# seals the horizon so wave troughs never show the void.
	var water_mat := ShaderMaterial.new()
	water_mat.shader = WATER_SHADER
	var mesh := PlaneMesh.new()
	mesh.size = Vector2(ext * 4.0, ext * 4.0)
	mesh.subdivide_width = 180
	mesh.subdivide_depth = 180
	mesh.material = water_mat
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = Vector3(0, WATER_TOP, 0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	geo.add_child(mi)
	# Dark abyss floor: same footprint, far below the troughs.
	var deep := BoxMesh.new()
	deep.size = Vector3(ext * 4.0, 8.0, ext * 4.0)
	deep.material = _mat(Color(0.02, 0.08, 0.18), 1.0)
	var di := MeshInstance3D.new()
	di.mesh = deep
	di.position = Vector3(0, WATER_BOTTOM - 8.0, 0)
	di.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	geo.add_child(di)


func _build_square_grass(geo: Node3D, ext: float) -> void:
	var mesh := BoxMesh.new()
	mesh.size = Vector3(ext * 2.0, 16.0, ext * 2.0)
	var m := ShaderMaterial.new()
	m.shader = GRASS_SHADER
	mesh.material = m
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = Vector3(0, -8, 0)
	geo.add_child(mi)


func _flat_poly(parent: Node3D, poly: PackedVector2Array, y: float, mat: Material, cast: bool = false) -> void:
	# Horizontal triangulated cap, normal +Y. Grass/sand shaders read
	# world position; sidewalk/concrete caps additionally get world-space
	# UVs for their segment joints (see below).
	var tris := Geometry2D.triangulate_polygon(poly)
	if tris.is_empty():
		return
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	for v in poly:
		verts.append(Vector3(v.x, y, v.y))
		normals.append(Vector3.UP)
		# World-space UVs (UV2 carries world px, like _flat_strip) so any
		# world-scale shader patterning maps seamlessly onto caps. Caps
		# using shaders that ignore UVs are unaffected.
		uvs.append(Vector2(v.x / 400.0, v.y / 400.0))
		uv2s.append(Vector2(v.x, v.y))
	# Triangulation preserves the input orientation, but Godot front
	# faces are clockwise: one orientation triangulates to downward
	# faces. Detect via the first triangle's right-hand normal (Godot
	# front is its opposite) and mirror when needed so caps always
	# face +Y regardless of input winding.
	var idx := PackedInt32Array()
	var flip := false
	if tris.size() >= 3:
		var p0: Vector2 = poly[tris[0]]
		var p1: Vector2 = poly[tris[1]]
		var p2: Vector2 = poly[tris[2]]
		var e1 := Vector3(p1.x, y, p1.y) - Vector3(p0.x, y, p0.y)
		var e2 := Vector3(p2.x, y, p2.y) - Vector3(p0.x, y, p0.y)
		flip = e1.cross(e2).y > 0.0
	for ti in range(0, tris.size(), 3):
		if flip:
			idx.append_array([tris[ti], tris[ti + 2], tris[ti + 1]])
		else:
			idx.append_array([tris[ti], tris[ti + 1], tris[ti + 2]])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = normals
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_TEX_UV2] = uv2s
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	if not cast:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)


func _concrete_roof_mat() -> ShaderMaterial:
	# Lazily-built shared concrete material for tower tops and roof
	# sides: same shader as the sidewalks, but with the segment joints
	# switched off for a joint-free pour. Cached across rebuilds like
	# _crosswalk_mat.
	if _concrete_mat == null or not is_instance_valid(_concrete_mat):
		_concrete_mat = ShaderMaterial.new()
		_concrete_mat.shader = SIDEWALK_SHADER
		_concrete_mat.set_shader_parameter("show_joints", false)
	return _concrete_mat


func _shore_band(parent: Node3D, poly: PackedVector2Array, width: float, y: float, mat: Material) -> void:
	# Closed mitered ribbon centered on the polygon edge: one flat strip
	# whose UV.x runs 0 (sand/outer) to 1 (grass/inner) so
	# shore_blend.gdshader can cross-fade across the seam. Same miter
	# joints as _ribbon (no cut corners, no spike flaps); winding matches
	# _ribbon so faces point +Y.
	if poly.size() < 3:
		return
	var n := poly.size()
	var hw := width * 0.5
	# Per-edge tangents (edge i: poly[i] -> poly[i+1]).
	var tang: Array = []
	for i in range(n):
		var d: Vector2 = poly[(i + 1) % n] - poly[i]
		if d.length() < 0.001:
			d = Vector2.RIGHT
		tang.append(d.normalized())
	# Which side is grass? Probe the middle of edge 0: the side whose
	# +200px probe lands inside the polygon is the inner (grass) side.
	var e0t: Vector2 = tang[0]
	var e0n := Vector2(-e0t.y, e0t.x)
	var mid := (poly[0] + poly[1 % n]) * 0.5
	var plus_is_inside := Geometry2D.is_point_in_polygon(mid + e0n * 200.0, poly)
	# Cumulative center-line distance for the along-ribbon UV.
	var dists := PackedFloat32Array()
	dists.append(0.0)
	for i in range(1, n):
		dists.append(dists[i - 1] + poly[i].distance_to(poly[i - 1]))
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	for i in range(n):
		var p := poly[i]
		var t_in: Vector2 = tang[(i - 1 + n) % n]
		var t_out: Vector2 = tang[i]
		var n_in := Vector2(-t_in.y, t_in.x)
		var n_out := Vector2(-t_out.y, t_out.x)
		var m: Vector2 = n_in + n_out
		var off: Vector2
		if m.length() < 0.15:
			off = n_out # doubling back: butt cap instead of a spike
		else:
			var mn := m.normalized()
			var denom: float = maxf(mn.dot(n_in), 0.15)
			off = mn * minf(1.0 / denom, 3.0)
		var minus := Vector3(p.x - off.x * hw, y, p.y - off.y * hw)
		var plus := Vector3(p.x + off.x * hw, y, p.y + off.y * hw)
		verts.append(minus)
		verts.append(plus)
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		var along := dists[i] / 400.0
		# Emission order stays [minus, plus] so the winding below faces
		# +Y; only the UV.x assignment flips so 0 = sand, 1 = grass.
		var uv_minus := 0.0 if plus_is_inside else 1.0
		var uv_plus := 1.0 if plus_is_inside else 0.0
		uvs.append(Vector2(uv_minus, along))
		uvs.append(Vector2(uv_plus, along))
		uv2s.append(Vector2(-width * 0.5, dists[i]))
		uv2s.append(Vector2(width * 0.5, dists[i]))
	for i in range(n):
		var j := (i + 1) % n
		var b := i * 2
		var c := j * 2
		idx.append_array([b, c, b + 1, b + 1, c, c + 1])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = normals
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_TEX_UV2] = uv2s
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, mat)
	var band := MeshInstance3D.new()
	band.mesh = mesh
	band.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(band)


func _wall_poly(parent: Node3D, poly: PackedVector2Array, y_top: float, y_bottom: float, mat: Material) -> void:
	# Vertical skirt around the polygon so the slab has thickness down
	# into the water. Outward normals for correct sun shading.
	if poly.size() < 2:
		return
	# SVG path order is clockwise in Y-down 2D: exterior lies to the
	# right of each directed edge (positive shoelace sum below).
	var signed := 0.0
	for k in range(poly.size()):
		var p := poly[k]
		var q := poly[(k + 1) % poly.size()]
		signed += (q.x - p.x) * (q.y + p.y)
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var idx := PackedInt32Array()
	for i in range(poly.size()):
		var a := poly[i]
		var b := poly[(i + 1) % poly.size()]
		var edge := b - a
		var n2 := Vector2(-edge.y, edge.x)
		if n2.length() < 0.001:
			continue
		n2 = n2.normalized()
		if signed < 0.0:
			n2 = -n2 # CCW: exterior is to the left
		var base := verts.size()
		verts.append(Vector3(a.x, y_top, a.y))
		verts.append(Vector3(b.x, y_top, b.y))
		verts.append(Vector3(b.x, y_bottom, b.y))
		verts.append(Vector3(a.x, y_bottom, a.y))
		var n3 := Vector3(n2.x, 0.0, n2.y)
		for k in range(4):
			normals.append(n3)
		# Winding must match the outward normal: the order below faces
		# outward only for CCW outlines (signed < 0). CW outlines need
		# the mirror order, otherwise walls render inside-out (visible
		# from behind, culled from the front).
		if signed > 0.0:
			idx.append_array([base, base + 1, base + 2, base, base + 2, base + 3])
		else:
			idx.append_array([base, base + 2, base + 1, base, base + 3, base + 2])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = normals
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	parent.add_child(mi)


func _road_mat(width: float, lanes: int = 2, center_idx: int = 1) -> ShaderMaterial:
	# Genuine asphalt: one shared procedural shader, cached per road
	# width + lane config so lane/edge markings keep a constant pixel size.
	# Grain itself is world-scale (see _ribbon UV2), so it never stretches.
	var key := "%d|%d|%d" % [int(round(width)), lanes, center_idx]
	if _road_mats.has(key):
		return _road_mats[key]
	var m := ShaderMaterial.new()
	m.shader = ASPHALT_SHADER
	m.set_shader_parameter("road_width", width)
	m.set_shader_parameter("lane_count", lanes)
	m.set_shader_parameter("center_style", center_idx)
	_road_mats[key] = m
	return m


static func center_style_idx(center: String) -> int:
	match center:
		"double_yellow":
			return 0
		"none":
			return 2
		_: # "dashed_white" + unknown
			return 1


func _dist2_point_to_polyline(p: Vector2, pts: PackedVector2Array) -> float:
	# Squared shortest distance (no sqrt per segment; single sqrt by the
	# caller only when inside the fade band).
	if pts.is_empty():
		return 1e20
	if pts.size() == 1:
		return p.distance_squared_to(pts[0])
	var best := 1e20
	for i in range(pts.size() - 1):
		var q := Geometry2D.get_closest_point_to_segment(p, pts[i], pts[i + 1])
		best = minf(best, p.distance_squared_to(q))
	return best


func _marking_keep(p: Vector2, others: Array, fade: float) -> float:
	# Keep factor for a paint point p (0 = inside another road's asphalt,
	# 1 = clear of every other road, smooth ramp over `fade` px outside).
	# `others` entries are {pts, width, bounds}; bounds is the other
	# polyline's AABB grown by half-width + fade so far-away pairs skip
	# the segment loop entirely.
	var keep := 1.0
	for o in others:
		var b: Rect2 = o["bounds"]
		if not b.has_point(p):
			continue
		var opts: PackedVector2Array = o["pts"]
		if opts.is_empty():
			continue
		var half := float(o["width"]) * 0.5
		var reach := half + fade
		var d2 := _dist2_point_to_polyline(p, opts)
		if d2 >= reach * reach:
			continue
		var d := sqrt(d2) - half
		if d <= 0.0:
			return 0.0
		elif d < fade:
			var t := d / fade
			t = t * t * (3.0 - 2.0 * t) # smoothstep: soft transverse cut
			keep = minf(keep, t)
			if keep <= 0.01:
				return 0.0
	return keep


func _poly_bounds_grown(pts: PackedVector2Array, grow: float) -> Rect2:
	if pts.is_empty():
		return Rect2()
	var r := Rect2(pts[0], Vector2.ZERO)
	for q in pts:
		r = r.expand(q)
	return r.grow(grow)


func _clean_road_path(pts: PackedVector2Array, width: float, extra: float = 0.0) -> PackedVector2Array:
	# Shared centerline cleanup for the asphalt ribbon AND the derived
	# strips (sidewalks, medians): dedup plus the sharp-joint fold-zone
	# decimation. Every layer must build from the SAME path — when the
	# ribbon cut corners the strips did not follow, asphalt and sidewalks
	# diverged on curves, leaving grass wedges and sidewalk bands floating
	# in the grass with no asphalt alongside.
	# `extra` widens the fold zone to the widest derived layer (sidewalk
	# outer edge ≈ hw + sw + GAP). The old road-only zone left sidewalk
	# inner corners self-overlapping (bow-tie quads, z-fight shimmer)
	# while the asphalt looked clean.
	# The decimation zone is capped at one effective half-width plus the margin: a
	# near-180-degree kink (spline artifact on unevenly spaced OSM nodes,
	# or a true hairpin) must only clear its local neighborhood. Uncapped,
	# tan(turn/2) explodes near 180 degrees and one bad sample wipes out
	# the whole road, folding the ribbon into a self-overlapping bow-tie
	# whose paint streaks diagonally with no junction mask (self-overlap
	# is never masked). Real corners turn at most 90 degrees, where the
	# cap changes nothing.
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


func _curb_from_rows(parent: Node3D, rows: Array, lateral_offset: float, half: float, y_top: float, y_bottom: float, mat: Material) -> void:
	# Vertical curb skirts along both edges of a round-join strip.
	# Built from the SAME fan rows as the top surface so curb and slab
	# edges meet exactly even through tight fans (the old separate miter
	# recompute diverged on curves, leaving gaps / spikes).
	if mat == null or rows.size() < 2:
		return
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var idx := PackedInt32Array()
	for r in rows:
		var rd: Dictionary = r
		var p: Vector2 = rd["c"]
		var u: Vector2 = rd["u"]
		var center := p + u * lateral_offset
		var left_top := Vector3(center.x - u.x * half, y_top, center.y - u.y * half)
		var left_bot := Vector3(center.x - u.x * half, y_bottom, center.y - u.y * half)
		var right_top := Vector3(center.x + u.x * half, y_top, center.y + u.y * half)
		var right_bot := Vector3(center.x + u.x * half, y_bottom, center.y + u.y * half)
		var base := verts.size()
		verts.append_array([left_top, left_bot, right_top, right_bot])
		var ln := Vector3(-u.x, 0.0, -u.y)
		var rn := Vector3(u.x, 0.0, u.y)
		normals.append_array([ln, ln, rn, rn])
		if base > 0:
			idx.append_array([base - 4, base - 4 + 1, base, base, base - 4 + 1, base + 1])
			idx.append_array([base - 4 + 2, base + 2, base - 4 + 3, base - 4 + 3, base + 2, base + 3])
	var arr2 := []
	arr2.resize(Mesh.ARRAY_MAX)
	arr2[Mesh.ARRAY_VERTEX] = verts
	arr2[Mesh.ARRAY_NORMAL] = normals
	arr2[Mesh.ARRAY_INDEX] = idx
	var mesh2 := ArrayMesh.new()
	mesh2.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr2)
	mesh2.surface_set_material(0, mat)
	var mi2 := MeshInstance3D.new()
	mi2.mesh = mesh2
	mi2.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	parent.add_child(mi2)


func _ribbon(parent: Node3D, pts: PackedVector2Array, width: float, y: float, mat: Material, others: Array = [], cpath: PackedVector2Array = PackedVector2Array()) -> void:
	# Flat triangle-strip ribbon following the sampled road center line.
	# Receive-only for shadows: tower/prop shadows land on the asphalt,
	# but the ribbon top itself never casts (a flat strip hovering ~40px
	# over the grass would self-acne and throw a bogus offset shadow
	# below). Elevation reads via the curb skirts (_curb_from_rows), which do
	# cast a thin shadow line onto the grass.
	#
	# Joints use ROUND joins (fan via _island_rows, 12deg steps): on a
	# wide road through a tight corner the old clamped-miter cross-sections
	# overshot the inner corner and double-covered the same coplanar area
	# (Z-fighting shimmer) while the outer edge went polygonal. The fan
	# keeps unit-width cross-sections turning around the joint instead.
	# Fold-zone decimation in _clean_road_path still jumps straight from
	# outside the fold zone to the joint on near-hairpins.
	#
	# Junction-aware markings: each vertex carries a COLOR mask that the
	# asphalt shader multiplies into the paint (R = this side's outer
	# edge-line keep, G = center-dash keep). Masks are evaluated at the
	# paint-line positions against every *other* road's ribbon, so outer
	# white lines stop at intersection borders instead of following their
	# own road straight through the crossing. Asphalt itself still overlaps
	# (junction = overlapping asphalt, always exactly the road color).
	# `others` = [{pts, width, bounds}] for the other roads; empty means
	# "no junctions", i.e. the legacy always-paint behavior.
	# `cpath` is the pre-cleaned centerline from _build_road_ribbons (same
	# path the sidewalks use); when empty the ribbon cleans `pts` itself.
	# Roads stay perfectly straight and constant-width through junctions
	# (no bellmouth widening): corner rounding is handled separately by
	# asphalt fillets growing into the grass quadrants (see _build_junction_fillets).
	if pts.size() < 2:
		return
	var path := cpath if cpath.size() >= 2 else _clean_road_path(pts, width)
	if path.size() < 2:
		return
	var hw := width * 0.5
	var rows: Array = (_island_rows(path) as Dictionary)["rows"]
	if rows.size() < 2:
		return
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var cols := PackedColorArray()
	var idx := PackedInt32Array()
	# Paint-line lateral offset: the shader draws outer lines EDGE_INSET
	# inside the asphalt edge, so masks are evaluated there (not at the
	# asphalt lip) to stop the white paint exactly at crossing asphalt.
	var paint_hw := maxf(hw - EDGE_INSET, 0.0)
	var has_junctions := not others.is_empty()
	for r in rows:
		var rd: Dictionary = r
		var p: Vector2 = rd["c"]
		var off: Vector2 = rd["u"]
		var along: float = rd["along"]
		verts.append(Vector3(p.x - off.x * hw, y, p.y - off.y * hw))
		verts.append(Vector3(p.x + off.x * hw, y, p.y + off.y * hw))
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		# UV.x: 0/1 across (spare). UV2: world-scale pixels
		# (lateral -w/2..+w/2, along) so aggregate texels stay
		# square on any road width and markings get pixel sizes.
		uvs.append(Vector2(0.0, along / 400.0))
		uvs.append(Vector2(1.0, along / 400.0))
		uv2s.append(Vector2(-width * 0.5, along))
		uv2s.append(Vector2(width * 0.5, along))
		# Per-side junction masks. Left/right paint points are tested
		# independently so a T-junction gaps only the joining side while
		# the opposite outer line runs continuous; the center dash gaps
		# wherever the center sits on crossing asphalt. Round-join fans
		# emit several rows around one joint, so the mask ramp is sampled
		# per-fan-step instead of lerped across a 120px chord (which cut
		# paint diagonally).
		if has_junctions:
			var left_paint := p - off * paint_hw
			var right_paint := p + off * paint_hw
			var left_keep := _marking_keep(left_paint, others, EDGE_MASK_FADE)
			var right_keep := _marking_keep(right_paint, others, EDGE_MASK_FADE)
			var center_keep := _marking_keep(p, others, CENTER_MASK_FADE)
			cols.append(Color(left_keep, center_keep, 0.0, 1.0))
			cols.append(Color(right_keep, center_keep, 0.0, 1.0))
		else:
			cols.append(Color.WHITE)
			cols.append(Color.WHITE)
		var b := verts.size()
		if b > 2:
			# Same winding as before: front faces point UP (+Y).
			idx.append_array([b - 4, b - 2, b - 3, b - 3, b - 2, b - 1])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = normals
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_TEX_UV2] = uv2s
	arr[Mesh.ARRAY_COLOR] = cols
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	_curb_from_rows(parent, rows, 0.0, hw, y, y - ROAD_CURB_DROP, _flat_mat(ROAD_CURB_COLOR, 0.95))


func _ribbon_curb(parent: Node3D, path: PackedVector2Array, width: float, y_top: float, y_bottom: float) -> void:
	# Vertical curb skirts along both ribbon edges so the asphalt slab
	# reads slightly elevated above the grass. Outward normals give a
	# darker curb read; walls cast so a thin shadow lands on the grass.
	# Round-join version: builds from the same fan rows as _ribbon.
	if path.size() < 2:
		return
	var rows: Array = (_island_rows(path) as Dictionary)["rows"]
	if rows.size() < 2:
		return
	_curb_from_rows(parent, rows, 0.0, width * 0.5, y_top, y_bottom, _flat_mat(ROAD_CURB_COLOR, 0.95))


func _eff_road_step(count: int) -> float:
	# Quantized sublevel lift: ROAD_SUBLEVELS bands inside ROAD_STACK_BUDGET
	# (0.5px apart) cycled by road index. Small maps (<16 roads) keep the
	# legacy 2px steps; huge imports get stable, resolvable separation
	# instead of a 0.003px collapse that z-fights everywhere.
	if count <= 1:
		return ROAD_Y_STEP
	if count <= ROAD_SUBLEVELS:
		return minf(ROAD_Y_STEP, ROAD_STACK_BUDGET / float(maxi(count - 1, 1)))
	return ROAD_STACK_BUDGET / float(ROAD_SUBLEVELS)


func _road_y(i: int, count: int, layer: int = 0) -> float:
	# Final asphalt Y for road i: grade base + quantized sublevel + layer band.
	return SIDE_TOP + 2.0 + float(i % ROAD_SUBLEVELS) * _eff_road_step(count) \
		+ float(layer) * LAYER_Y_STEP


func _sidewalk_y(i: int, count: int, layer: int = 0) -> float:
	# Sidewalks ride below their road on the same layer band, quantized to
	# the same sublevels so the stack never overtakes the asphalt above.
	return SIDEWALK_Y + float(i % ROAD_SUBLEVELS) \
		* _eff_road_step(count) * 0.5 + float(layer) * LAYER_Y_STEP


# ------------------------------------------------- rounded intersection corners
# Real intersections keep straight, constant-width legs; only the outer
# corner where two road edges meet is rounded with a curb radius. This
# section derives per-junction incident arms (for corner geometry) and
# builds asphalt fillets growing into the grass quadrants plus curb
# skirts along the arcs, so the visible asphalt edge is smooth while the
# crossing interior stays a sharp overlapping square.

func _junction_arms(polys: Array, junctions: Array) -> Array:
	# Per junction: {pos, half, arms: [{dir (outward unit), half, road}]}.
	# A road passing through contributes TWO arms (+/- tangent); a road
	# ending at the junction contributes ONE. Incidence test mirrors the
	# corridor logic: the junction must sit within the road's ribbon
	# (plus a small tolerance for near-misses at OSM T-joints).
	var out: Array = []
	if junctions.is_empty() or polys.is_empty():
		for j in junctions:
			out.append({"pos": (j as Dictionary)["pos"],
				"half": float((j as Dictionary)["half"]), "arms": []})
		return out
	# Tight per-road bboxes in a grid so each junction only walks nearby
	# roads (exact: incidence implies bbox overlap within reach).
	var rrects: Array = []
	for pd in polys:
		var ppts: PackedVector2Array = (pd as Dictionary).get("cpath",
			(pd as Dictionary)["pts"])
		if ppts.is_empty():
			rrects.append(Rect2())
			continue
		var rb := Rect2(ppts[0], Vector2.ZERO)
		for q in ppts:
			rb = rb.expand(q)
		rrects.append(rb)
	var rgrid := CityLayout.build_rect_grid(rrects)
	for ji in range(junctions.size()):
		var jd: Dictionary = junctions[ji]
		var jp: Vector2 = jd["pos"]
		var jhalf: float = float(jd["half"])
		var jlayer := int(jd.get("layer", 0))
		var arms: Array = []
		var grown := Rect2(jp - Vector2(jhalf + 1200.0, jhalf + 1200.0),
			Vector2(jhalf + 1200.0, jhalf + 1200.0) * 2.0)
		var seen := {}
		for ri in CityLayout.query_rect_grid(rgrid, grown):
			if seen.has(ri):
				continue
			seen[ri] = true
			if not (rrects[ri] as Rect2).intersects(grown):
				continue
			var pd: Dictionary = polys[ri]
			if int(pd.get("layer", 0)) != jlayer:
				continue # grade-separated deck: not incident at this junction
			var cpath: PackedVector2Array = pd.get("cpath", pd["pts"])
			if cpath.size() < 2:
				continue
			var road_hw := float(pd["width"]) * 0.5
			var is_hw := String(pd.get("sidewalk", "both")) == "none"
			var hit := _closest_on_polyline(jp, cpath)
			var d2 := float(hit[0])
			var thr := jhalf + road_hw * 0.5 + 400.0
			if d2 > thr * thr:
				continue
			var tang: Vector2 = hit[1]
			if tang.length_squared() < 0.5:
				tang = Vector2.RIGHT
			else:
				tang = tang.normalized()
			# Arclength of the closest point: endpoint proximity decides
			# one arm (terminating road: the path starts/ends AT the
			# junction) vs two (through road). Compared against the true
			# path ends with a small tolerance (see CORNER_END_TOL).
			var cum := 0.0
			var total := 0.0
			for k in range(cpath.size() - 1):
				total += cpath[k].distance_to(cpath[k + 1])
			var ki: int = mini(int(hit[3]), cpath.size() - 2)
			cum = 0.0
			for k in range(ki):
				cum += cpath[k].distance_to(cpath[k + 1])
			var s_star: float = cum + float(hit[4]) \
				* cpath[ki].distance_to(cpath[ki + 1])
			if s_star <= CORNER_END_TOL:
				arms.append({"dir": tang, "half": road_hw, "road": ri,
					"hw": is_hw})
			elif s_star >= total - CORNER_END_TOL:
				arms.append({"dir": -tang, "half": road_hw, "road": ri,
					"hw": is_hw})
			else:
				arms.append({"dir": tang, "half": road_hw, "road": ri,
					"hw": is_hw})
				arms.append({"dir": -tang, "half": road_hw, "road": ri,
					"hw": is_hw})
		out.append({"pos": jp, "half": jhalf, "arms": arms})
	return out


func _corner_asphalt_mat() -> ShaderMaterial:
	# Shared plain-asphalt material for the corner-rounding fillets: the
	# asphalt grain lives in world space, so patches blend seamlessly
	# into the surrounding ribbons. lane_count=1 + center_style=2 emit
	# no paint; the huge road_width pushes edge lines far outside the
	# patch UVs. Cached across rebuilds like _crosswalk_mat (via _road_mat).
	return _road_mat(100000.0, 1, 2)


func _outward_remaining(s: Vector2, cpath: PackedVector2Array,
		outward: Vector2) -> float:
	# Arclength remaining on `cpath` from S's projection toward the far
	# end in the `outward` direction. Corner tangent points grow outward
	# (away from the junction, into the grass quadrant), so the host
	# road must still exist there — unlike the old inward check.
	if cpath.size() < 2:
		return 0.0
	var hit := _closest_on_polyline(s, cpath)
	var total := 0.0
	for k in range(cpath.size() - 1):
		total += cpath[k].distance_to(cpath[k + 1])
	var ki: int = mini(int(hit[3]), cpath.size() - 2)
	var cum := 0.0
	for k in range(ki):
		cum += cpath[k].distance_to(cpath[k + 1])
	var s_star: float = cum + float(hit[4]) \
		* cpath[ki].distance_to(cpath[ki + 1])
	var tang: Vector2 = hit[1]
	if outward.dot(tang) >= 0.0:
		return total - s_star
	return s_star


func _build_junction_fillets_layered(parent: Node3D, junctions: Array,
		arms_list: Array, polys: Array, rcount: int) -> void:
	# One fillet pass per grade layer: each junction's corners pave at that
	# layer's deck height (above its own ribbons, below its zebras). A single
	# shared Y would drag overpass corners down to grade (piercing the
	# surface) or lift grade corners into the air.
	if junctions.is_empty():
		return
	var top_sub := float(ROAD_SUBLEVELS - 1) * _eff_road_step(rcount)
	var by_layer := {}
	for ji in range(junctions.size()):
		if ji >= arms_list.size():
			continue
		var jl := int((junctions[ji] as Dictionary).get("layer", 0))
		if not by_layer.has(jl):
			by_layer[jl] = []
		(by_layer[jl] as Array).append(ji)
	for jl in by_layer.keys():
		var sub_j: Array = []
		var sub_a: Array = []
		for ji in (by_layer[jl] as Array):
			sub_j.append(junctions[ji])
			sub_a.append(arms_list[ji])
		_build_junction_fillets(parent, sub_j, sub_a, polys,
			SIDE_TOP + 2.0 + top_sub + 1.0 + float(jl) * LAYER_Y_STEP)


func _build_junction_fillets(parent: Node3D, junctions: Array,
		arms_list: Array, polys: Array, y: float) -> void:
	# Rounded outer corners between each pair of adjacent arms. The two
	# straight road edges meet at a sharp tip S; the corner is rounded by
	# paving the grass quadrant sliver [S, T1, arc, T2] with an asphalt
	# fillet (world-space grain, so it blends invisibly into the
	# ribbons) while a curb skirt runs along the arc. The tangent
	# points grow OUTWARD from S (away from the junction, into the
	# grass) and the arc sits outside S: rounding ADDS asphalt to the
	# grass quadrant. Covering the inward tip instead would cut the
	# diamond vertices off the crossing interior and round the inner
	# shape — the visible asphalt edge must become the outward arc,
	# leaving the sharp overlapping square untouched: smooth outer
	# corners on straight legs.
	# All corners batch into ONE asphalt mesh + ONE curb mesh (Detroit has
	# ~2k junctions x ~4 corners: per-corner MeshInstances cost ~11 s,
	# batched it is ms). Each corner is a flat asphalt fan [tip S, T1,
	# arc.., T2] at `y` (above all ribbons so seams never Z-fight)
	# plus a curb skirt along the arc. Straight continuations
	# (gap ~180deg) and near-duplicate parallel arms (gap ~0deg) get no
	# corner. Limited-access roads (sidewalk "none": freeways, ramps,
	# overpasses) get no corners: their crossings are bridges, not
	# intersections.
	if junctions.is_empty():
		return
	var top_verts := PackedVector3Array()
	var top_normals := PackedVector3Array()
	var top_uvs := PackedVector2Array()
	var top_uv2s := PackedVector2Array()
	var top_idx := PackedInt32Array()
	var curb_verts := PackedVector3Array()
	var curb_normals := PackedVector3Array()
	var curb_idx := PackedInt32Array()
	var corner_count := 0
	for ji in range(junctions.size()):
		if ji >= arms_list.size():
			continue
		var entry: Dictionary = arms_list[ji]
		var jp: Vector2 = entry["pos"]
		var raw_arms: Array = entry["arms"]
		if raw_arms.size() < 2:
			continue
		# Highway filter: arms tagged "hw" in _junction_arms come from
		# limited-access roads (freeways/ramps): their crossings are
		# bridges, not corners.
		var arms: Array = []
		var distinct := {}
		for a in raw_arms:
			if not bool((a as Dictionary).get("hw", false)):
				arms.append(a)
				distinct[int((a as Dictionary)["road"])] = true
		if arms.size() < 2 or distinct.size() < 2:
			continue
		# Nominal half-widths: legs stay perfectly straight through the
		# junction (no flare); only the grass quadrant outside the tip
		# is paved below.
		for a in arms:
			(a as Dictionary)["mouth"] = float((a as Dictionary)["half"])
			(a as Dictionary)["ang"] = atan2(
				((a as Dictionary)["dir"] as Vector2).x,
				((a as Dictionary)["dir"] as Vector2).y)
		arms.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return float(a["ang"]) < float(b["ang"]))
		for ai in range(arms.size()):
			var a1: Dictionary = arms[ai]
			var a2: Dictionary = arms[(ai + 1) % arms.size()]
			var d1: Vector2 = (a1["dir"] as Vector2).normalized()
			var d2: Vector2 = (a2["dir"] as Vector2).normalized()
			var gap := absf(d1.angle_to(d2))
			if gap < deg_to_rad(12.0) or gap > deg_to_rad(168.0):
				continue # parallel dup / straight-through: no corner
			var h1 := float(a1["mouth"])
			var h2 := float(a2["mouth"])
			var n1 := Vector2(-d1.y, d1.x)
			var n2 := Vector2(-d2.y, d2.x)
			var bvec: Vector2 = d1 + d2
			if bvec.length_squared() < 0.000001:
				continue
			bvec = bvec.normalized()
			var s1 := 1.0 if (n1.dot(bvec) >= 0.0) else -1.0
			var s2 := 1.0 if (n2.dot(bvec) >= 0.0) else -1.0
			var e1 := n1 * (s1 * h1)
			var e2 := n2 * (s2 * h2)
			# Intersection S of the two nominal road edge lines:
			# J + d1*t + e1 = J + d2*u + e2.
			var denom := d1.cross(d2)
			if absf(denom) < 0.000001:
				continue
			var rhs: Vector2 = e2 - e1
			var t := rhs.cross(d2) / denom
			var u := rhs.cross(d1) / denom
			if t < -50.0 or u < -50.0:
				continue
			var s_pt := jp + d1 * t + e1
			var radius := clampf(minf(h1, h2) * 0.9,
				CORNER_RADIUS_MIN, CORNER_RADIUS_MAX)
			# Bound the reach past the tip: the arc sits
			# R*(1/sin(gap/2)-1) outside the tip, which explodes at
			# acute (oblique-crossing) corners. Shrink R there so the
			# fillet stays a compact corner instead of blobbing far
			# into the grass.
			var bite_denom := 1.0 / maxf(sin(gap * 0.5), 0.2) - 1.0
			if bite_denom > 0.001:
				radius = minf(radius,
					minf(h1, h2) * CORNER_BITE_FRAC / bite_denom)
			if radius < 80.0:
				continue # negligible: leave the sharp tip
			# Tangent length from the tip: the S-T-C triangle has a
			# right angle at T and half-angle gap/2 at S, so adjacent
			# D = R / tan(gap/2) (cotangent, NOT tangent: identical
			# only at 90 degrees; tan() skews oblique corners).
			var tan_d := radius / maxf(tan(gap * 0.5), 0.05)
			# Keep tangent points on the outward rays (into the grass
			# quadrant); shrink the radius when the host road ends
			# before hosting it.
			var cpath1: PackedVector2Array = (polys[int(a1["road"])] as Dictionary).get(
				"cpath", (polys[int(a1["road"])] as Dictionary)["pts"])
			var cpath2: PackedVector2Array = (polys[int(a2["road"])] as Dictionary).get(
				"cpath", (polys[int(a2["road"])] as Dictionary)["pts"])
			var max_d := minf(_outward_remaining(s_pt, cpath1, d1),
				_outward_remaining(s_pt, cpath2, d2))
			if max_d < tan_d:
				if max_d < 40.0:
					continue
				radius *= max_d / tan_d
				tan_d = max_d
			var t1 := s_pt + d1 * tan_d
			var t2 := s_pt + d2 * tan_d
			# Fillet-circle center: R outward from either tangent
			# point (into the grass quadrant, away from the crossing
			# interior).
			var c1 := t1 + n1 * (s1 * radius)
			var c2 := t2 + n2 * (s2 * radius)
			var cc := (c1 + c2) * 0.5
			var v1: Vector2 = t1 - cc
			var v2: Vector2 = t2 - cc
			if v1.length() < 1.0 or v2.length() < 1.0:
				continue
			# Arc from T1 to T2 via the sharp-corner direction.
			var a_start := v1.angle()
			var a_end := v2.angle()
			var a_mid := (s_pt - cc).angle()
			while a_end < a_start:
				a_end += TAU
			var mid := a_mid
			while mid < a_start:
				mid += TAU
			while mid > a_end:
				mid -= TAU
			if not (mid >= a_start and mid <= a_end):
				var tmp := a_start
				a_start = a_end
				a_end = tmp + TAU
			var steps := clampi(ceili(radius / 130.0), 4, 8)
			var arc := PackedVector2Array()
			for k in range(steps + 1):
				var a := lerpf(a_start, a_end, float(k) / float(steps))
				arc.append(cc + Vector2(cos(a), sin(a)) * radius)
			# Only pave-adjacent tips get a patch: a stub ending short of
			# the corner leaves grass there already, and a floating patch
			# would draw a stray curb line across the lawn.
			if not _corner_tip_paved(s_pt, a1, a2, polys):
				continue
			# Micro lift per corner so overlapping fillets at tight
			# compound junctions never Z-fight (far below actors).
			var yc := y + float(corner_count % 16) * 0.12
			corner_count += 1
			_fillet_accum(top_verts, top_normals, top_uvs, top_uv2s,
				top_idx, curb_verts, curb_normals, curb_idx,
				s_pt, t1, t2, arc, yc)
	if top_idx.is_empty():
		return
	var mat := _corner_asphalt_mat()
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = top_verts
	arr[Mesh.ARRAY_NORMAL] = top_normals
	arr[Mesh.ARRAY_TEX_UV] = top_uvs
	arr[Mesh.ARRAY_TEX_UV2] = top_uv2s
	arr[Mesh.ARRAY_INDEX] = top_idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	if not curb_idx.is_empty():
		var arr2 := []
		arr2.resize(Mesh.ARRAY_MAX)
		arr2[Mesh.ARRAY_VERTEX] = curb_verts
		arr2[Mesh.ARRAY_NORMAL] = curb_normals
		arr2[Mesh.ARRAY_INDEX] = curb_idx
		var mesh2 := ArrayMesh.new()
		mesh2.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr2)
		mesh2.surface_set_material(0, _flat_mat(ROAD_CURB_COLOR, 0.95))
		var mi2 := MeshInstance3D.new()
		mi2.mesh = mesh2
		mi2.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		parent.add_child(mi2)


func _fillet_accum(top_verts: PackedVector3Array,
		top_normals: PackedVector3Array, top_uvs: PackedVector2Array,
		top_uv2s: PackedVector2Array, top_idx: PackedInt32Array,
		curb_verts: PackedVector3Array, curb_normals: PackedVector3Array,
		curb_idx: PackedInt32Array, tip: Vector2, t1: Vector2,
		t2: Vector2, arc: PackedVector2Array, y: float) -> void:
	# Append one asphalt corner fillet [tip S, T1, arc.., T2] to the
	# batched arrays (UV2 carries world coords; with the huge
	# plain-asphalt road_width no paint lines land on the patch, while
	# the world-space grain matches the ribbons) and its arc to the
	# batched curb-wall arrays. The fillet paves the grass quadrant
	# outside the sharp tip, leaving the arc as the smooth asphalt edge
	# and the crossing interior a sharp overlapping square.
	var base := top_verts.size()
	top_verts.append(Vector3(tip.x, y, tip.y))
	top_normals.append(Vector3.UP)
	top_uvs.append(Vector2(tip.x / 400.0, tip.y / 400.0))
	top_uv2s.append(Vector2(tip.x, tip.y))
	top_verts.append(Vector3(t1.x, y, t1.y))
	top_normals.append(Vector3.UP)
	top_uvs.append(Vector2(t1.x / 400.0, t1.y / 400.0))
	top_uv2s.append(Vector2(t1.x, t1.y))
	for k in range(arc.size()):
		if k == 0 or k == arc.size() - 1:
			continue # endpoints duplicate T1/T2
		var q := arc[k]
		top_verts.append(Vector3(q.x, y, q.y))
		top_normals.append(Vector3.UP)
		top_uvs.append(Vector2(q.x / 400.0, q.y / 400.0))
		top_uv2s.append(Vector2(q.x, q.y))
	top_verts.append(Vector3(t2.x, y, t2.y))
	top_normals.append(Vector3.UP)
	top_uvs.append(Vector2(t2.x / 400.0, t2.y / 400.0))
	top_uv2s.append(Vector2(t2.x, t2.y))
	for k in range(base + 1, top_verts.size() - 1):
		top_idx.append_array([base, k, k + 1])
	# Curb wall along the arc (y handled by caller via arrays below;
	# wall drops ROAD_CURB_DROP here).
	var cb := curb_verts.size()
	for k in range(arc.size()):
		var q2 := arc[k]
		curb_verts.append(Vector3(q2.x, y, q2.y))
		curb_verts.append(Vector3(q2.x, y - ROAD_CURB_DROP, q2.y))
		var tangent := Vector2.RIGHT
		if k == 0:
			tangent = (arc[1] - q2).normalized()
		elif k == arc.size() - 1:
			tangent = (q2 - arc[k - 1]).normalized()
		else:
			tangent = (arc[k + 1] - arc[k - 1]).normalized()
		if tangent.length_squared() < 0.5:
			tangent = Vector2.RIGHT
		var n2 := Vector2(-tangent.y, tangent.x)
		var n3 := Vector3(n2.x, 0.0, n2.y)
		curb_normals.append(n3)
		curb_normals.append(n3)
		if k < arc.size() - 1:
			curb_idx.append_array([cb + k * 2, cb + k * 2 + 2,
				cb + k * 2 + 1, cb + k * 2 + 1, cb + k * 2 + 2,
				cb + k * 2 + 3])


func _corner_tip_paved(s: Vector2, a1: Dictionary, a2: Dictionary,
		polys: Array) -> bool:
	# True when the sharp corner tip S lies on at least one of the two
	# corner roads' straight ribbons (within its nominal half-width and
	# road extent). A stub ending short of the corner leaves grass there
	# already, so no rounding patch is needed.
	for a in [a1, a2]:
		var ri := int((a as Dictionary)["road"])
		if ri < 0 or ri >= polys.size():
			continue
		var pd: Dictionary = polys[ri]
		var cpath: PackedVector2Array = pd.get("cpath", pd["pts"])
		if cpath.size() < 2:
			continue
		var mouth := float(pd["width"]) * 0.5 + 50.0
		var hit := _closest_on_polyline(s, cpath)
		if float(hit[0]) > mouth * mouth:
			continue
		var total := 0.0
		for k in range(cpath.size() - 1):
			total += cpath[k].distance_to(cpath[k + 1])
		var ki: int = mini(int(hit[3]), cpath.size() - 2)
		var cum := 0.0
		for k in range(ki):
			cum += cpath[k].distance_to(cpath[k + 1])
		var s_star: float = cum + float(hit[4]) \
			* cpath[ki].distance_to(cpath[ki + 1])
		if s_star >= -100.0 and s_star <= total + 100.0:
			return true
	return false




func _build_road_ribbons(geo: Node3D, city: Node) -> void:
	# Junctions are overlapping straight ribbons (constant width, sharp
	# crossing interior) with grass-rounded outer corners (plus curb
	# skirts), like real intersections. Ribbons are shadow receive-only
	# (see _ribbon), so tower and palm shadows visibly fall across the
	# asphalt.
	# Each distinct road width gets its own asphalt material instance
	# so painted lines keep a constant pixel width.
	# Junction-aware markings: each ribbon receives the other ribbons
	# (with grown AABBs for broadphase) so _ribbon can bake per-vertex
	# COLOR masks that stop outer edge lines / center dashes at crossing
	# asphalt instead of letting them run through the intersection.
	# Polylines + junctions are sampled ONCE here and shared with the
	# crosswalk pass: the old code re-sampled every curve and re-ran the
	# O(N^2) junction search inside get_auto_crosswalks(), roughly
	# tripling placement cost.
	var polys: Array = city.get_road_polylines(ROAD_SAMPLE_STEP)
	var t_rb := Time.get_ticks_msec()
	var t_poly := Time.get_ticks_msec()
	print("PROF-IN ribbons-sample: %d ms" % (t_poly - t_rb))
	var junctions: Array = []
	if city.has_method("get_junctions_for"):
		junctions = city.get_junctions_for(polys)
	elif city.has_method("get_junctions"):
		junctions = city.get_junctions(ROAD_SAMPLE_STEP)
	print("PROF-IN ribbons-junctions: %d ms (%d)" % [Time.get_ticks_msec() - t_poly, junctions.size()])
	# Grade separation: Y stacks by OSM layer so bridges fly over grade
	# streets instead of z-fighting them. LAYER_Y_STEP clears the curb
	# skirts (30px) plus the sidewalk stack below, so an overpass deck
	# (with its own skirts) never pierces the surface asphalt beneath.
	var max_fade := maxf(EDGE_MASK_FADE, CENTER_MASK_FADE)
	var grown: Array = []
	var grown_rects: Array = []
	for pd in polys:
		var ppts: PackedVector2Array = pd["pts"]
		var pw := float(pd["width"])
		# One shared cleaned centerline per road: the ribbon and all
		# derived strips build from it so layers never diverge.
		# Fold zone covers the sidewalk fringe too (see _clean_road_path).
		var fringe := 0.0
		if String(pd.get("sidewalk", "both")) != "none":
			fringe = maxf(0.0, float(pd.get("sidewalk_w", 420.0)) * SIDEWALK_WIDEN + SIDEWALK_GAP)
		pd["cpath"] = _clean_road_path(ppts, pw, fringe)
		var gb := _poly_bounds_grown(ppts, pw * 0.5 + max_fade)
		grown.append({"pts": ppts, "width": pw, "bounds": gb,
			"layer": int(pd.get("layer", 0))})
		grown_rects.append(gb)
	# Per-junction incident arms for the corner-rounding pass below.
	var t_cn := Time.get_ticks_msec()
	var arms_list := _junction_arms(polys, junctions)
	print("PROF-IN ribbons-corners: %d ms" % (Time.get_ticks_msec() - t_cn))
	# Paint-mask prefilter: a road's edge/center paint can only be cut by
	# a SAME-LAYER road whose grown bounds touch its own (exact: a paint
	# point sits inside both). Grade-separated crossings must NOT gap the
	# paint: an overpass deck flying overhead leaves the surface markings
	# continuous underneath. Per-vertex _marking_keep then tests a handful
	# of neighbors instead of all ~2300 roads.
	var paint_grid := CityLayout.build_rect_grid(grown_rects)
	var rcount := polys.size()
	for i in range(rcount):
		var pd: Dictionary = polys[i]
		var w := float(pd["width"])
		var ilayer := int(pd.get("layer", 0))
		var others: Array = []
		for j in CityLayout.query_rect_grid(paint_grid, grown_rects[i]):
			if j != i and (grown_rects[j] as Rect2).intersects(grown_rects[i]):
				if int((grown[j] as Dictionary).get("layer", 0)) != ilayer:
					continue
				others.append(grown[j])
		# Quantized sublevel + layer band (see _road_y): overlaps resolve
		# with tight clip planes while the stack stays under the player.
		_ribbon(geo, pd["pts"], w, _road_y(i, rcount, ilayer),
			_road_mat(w, int(pd.get("lanes", 2)),
				center_style_idx(String(pd.get("center", "dashed_white")))),
			others, pd["cpath"])
	print("PROF-IN ribbons-asphalt: %d ms" % (Time.get_ticks_msec() - t_rb))
	# Rounded outer corners sit above every ribbon of their own layer (one
	# shared Y per layer) so the fillets never Z-fight, still below zebras.
	_build_junction_fillets_layered(geo, junctions, arms_list, polys, rcount)
	print("PROF-IN ribbons-corners-build: %d ms" % (Time.get_ticks_msec() - t_rb))
	_build_sidewalks(geo, polys)
	# Zebra items are shared: medians gap at crossings (below), then the
	# crosswalk pass stamps the paint.
	var t_zx := Time.get_ticks_msec()
	var zebra_items := _crosswalk_items(city, polys, junctions)
	print("PROF-IN ribbons-zebraitems: %d ms" % (Time.get_ticks_msec() - t_zx))
	_build_medians(geo, polys, junctions, zebra_items)
	print("PROF-IN ribbons-sidewalk+median: %d ms" % (Time.get_ticks_msec() - t_rb))
	_build_crosswalks_cached(geo, city, polys, junctions, zebra_items)
	print("PROF-IN ribbons-crosswalks: %d ms" % (Time.get_ticks_msec() - t_rb))


# ---------------------------------------------------------------- derived street layers

func _flat_strip(parent: Node3D, pts: PackedVector2Array,
		lateral_offset: float, strip_w: float, y: float, mat: Material,
		curb_drop: float = 12.0, curb_mat: Material = null) -> void:
	# Flat concrete strip following a center line, offset laterally by
	# `lateral_offset` (signed, along the fan normal). Round joins via
	# _island_rows so sidewalks turn smoothly instead of miter-spiking.
	# Optional vertical curb skirts (curb_drop/curb_mat) drop from the
	# slab edges so the strip reads slightly elevated above the grass.
	if pts.size() < 2:
		return
	var rows: Array = (_island_rows(pts) as Dictionary)["rows"]
	if rows.size() < 2:
		return
	var hw := strip_w * 0.5
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	for r in rows:
		var rd: Dictionary = r
		var p: Vector2 = rd["c"]
		var u: Vector2 = rd["u"]
		var along: float = rd["along"]
		var c := p + u * lateral_offset
		verts.append(Vector3(c.x - u.x * hw, y, c.y - u.y * hw))
		verts.append(Vector3(c.x + u.x * hw, y, c.y + u.y * hw))
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		# UV.x across (spare). UV2: world-scale px (lateral -hw..+hw, along).
		uvs.append(Vector2(0.0, along / 400.0))
		uvs.append(Vector2(1.0, along / 400.0))
		uv2s.append(Vector2(-hw, along))
		uv2s.append(Vector2(hw, along))
		var b := verts.size()
		if b > 2:
			idx.append_array([b - 4, b - 2, b - 3, b - 3, b - 2, b - 1])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = normals
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_TEX_UV2] = uv2s
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	_strip_curb(parent, pts, lateral_offset, strip_w, y, y - curb_drop, curb_mat)


func _strip_curb(parent: Node3D, pts: PackedVector2Array, lateral_offset: float, strip_w: float, y_top: float, y_bottom: float, mat: Material) -> void:
	# Vertical curb skirts along both strip edges (see _ribbon_curb).
	# Round-join version: same fan rows as _flat_strip top.
	if mat == null or pts.size() < 2:
		return
	var rows: Array = (_island_rows(pts) as Dictionary)["rows"]
	if rows.size() < 2:
		return
	_curb_from_rows(parent, rows, lateral_offset, strip_w * 0.5, y_top, y_bottom, mat)


func _build_sidewalks(geo: Node3D, polys: Array) -> void:
	# Derived sidewalk slabs flanking each road (none/both/left/right).
	# Overlapping slabs at corners read as continuous rounded sidewalks;
	# per-road Y steps avoid Z-fighting, invisible to the top-down camera.
	# Grey noisy concrete (see sidewalk.gdshader, world-space so slabs
	# share one seamless surface). Inner edges tuck under the asphalt
	# (negative SIDEWALK_GAP + below-road Y) so no grass seam shows.
	# Strips build from the road's cleaned centerline (same path as the
	# ribbon) so they never diverge from the asphalt on curves.
	# The whole sidewalk stack stays below the lowest road asphalt: with
	# hundreds of roads the naive half-step stack would overtake early
	# roads and paint concrete over asphalt.
	var mat := ShaderMaterial.new()
	mat.shader = SIDEWALK_SHADER
	var curb := _flat_mat(SIDEWALK_CURB_COLOR, 0.95)
	var count := polys.size()
	for i in range(count):
		var pd: Dictionary = polys[i]
		var side: String = String(pd.get("sidewalk", "both"))
		if side == "none":
			continue
		var hw := float(pd["width"]) * 0.5
		var sw := float(pd.get("sidewalk_w", 420.0)) * SIDEWALK_WIDEN
		var y := _sidewalk_y(i, count, int(pd.get("layer", 0)))
		var cpath: PackedVector2Array = pd.get("cpath", pd["pts"])
		if side == "both" or side == "left":
			_flat_strip(geo, cpath, -(hw + SIDEWALK_GAP + sw * 0.5),
				sw, y, mat, SIDEWALK_CURB_DROP, curb)
		if side == "both" or side == "right":
			_flat_strip(geo, cpath, hw + SIDEWALK_GAP + sw * 0.5,
				sw, y, mat, SIDEWALK_CURB_DROP, curb)


func _floor_y(i: int) -> float:
	# Stacked just below the derived sidewalks: overlapping slabs
	# resolve without shimmer, still above the grass cap.
	return FLOOR_Y_BASE + minf(float(i) * FLOOR_Y_STEP, FLOOR_STACK_BUDGET)


func _rounded_rect_poly(center: Vector2, size: Vector2,
		radius: float) -> PackedVector2Array:
	# Axis-aligned rounded rect outline (CCW in Y-down 2D): straight
	# edges plus an arc fan per corner. Radius clamps to half the
	# smaller side (0 = sharp rect).
	var h := size * 0.5
	var r := clampf(radius, 0.0, minf(h.x, h.y))
	var out := PackedVector2Array()
	if r <= 0.0:
		out.append_array([center + Vector2(-h.x, -h.y),
			center + Vector2(h.x, -h.y),
			center + Vector2(h.x, h.y),
			center + Vector2(-h.x, h.y)])
		return out
	var corners: Array = [
		{"c": center + Vector2(h.x - r, h.y - r), "a0": 0.0},
		{"c": center + Vector2(-h.x + r, h.y - r), "a0": PI * 0.5},
		{"c": center + Vector2(-h.x + r, -h.y + r), "a0": PI},
		{"c": center + Vector2(h.x - r, -h.y + r), "a0": PI * 1.5},
	]
	for cn in corners:
		var cc: Vector2 = cn["c"]
		var a0: float = cn["a0"]
		for k in range(FLOOR_CORNER_SEGS + 1):
			var a := a0 + PI * 0.5 * float(k) / float(FLOOR_CORNER_SEGS)
			out.append(cc + Vector2(cos(a), sin(a)) * r)
	return out


func _build_floors(geo: Node3D, city: Node) -> void:
	# Placeable block-sidewalk slabs: rounded-corner concrete caps with
	# curb skirts, no colliders (walkable). Non-tiled: the shared
	# joint-free concrete material, so the pour reads as one slab.
	if not city.has_method("get_floors"):
		return
	var items: Array = city.get_floors()
	if items.is_empty():
		return
	var mat := _concrete_roof_mat()
	var curb := _flat_mat(SIDEWALK_CURB_COLOR, 0.95)
	for i in range(items.size()):
		var d: Dictionary = items[i]
		var size: Vector2 = d.get("size", Vector2(2400, 2400))
		size = Vector2(maxf(size.x, 200.0), maxf(size.y, 200.0))
		var rad := clampf(float(d.get("radius", 320.0)), 0.0,
			minf(size.x, size.y) * 0.5)
		var poly := PackedVector2Array()
		if d.has("points") and (d["points"] as Array).size() >= 3:
			# Custom outline: filleted copy of the control polygon so
			# polygon slabs pour with the same rounded corners as rects.
			poly = CityLayout.rounded_poly_outline(
				PackedVector2Array(d["points"] as Array), rad)
		else:
			var pos: Vector2 = d.get("pos", Vector2.ZERO)
			poly = _rounded_rect_poly(pos, size, rad)
		if poly.size() < 3:
			continue
		if Geometry2D.triangulate_polygon(poly).is_empty():
			continue
		var y := _floor_y(i)
		_flat_poly(geo, poly, y, mat, false)
		_wall_poly(geo, poly, y, y - FLOOR_CURB_DROP, curb)


func _build_medians(geo: Node3D, polys: Array, junctions: Array = [],
		zebras: Array = []) -> void:
	# Raised median islands for divider == "median" (manual avenues): a
	# slightly raised grass crown outlined by a flat concrete rim, with a
	# sloped concrete skirt falling to the asphalt on both sides.
	# Narrow enough to keep lanes clear. All islands sit above ALL road
	# asphalt (not just their own road): per-road stacking buried early
	# medians under later crossing roads at junctions. Invisible head-on
	# from the top-down camera; the raise reads via shading plus a thin
	# shadow line the skirt casts onto the asphalt.
	# Islands stop at intersections: the centerline is split at every
	# junction disc (grown by MEDIAN_END_SETBACK), so each island segment
	# ends just past the crossing asphalt and stays clear of the
	# crosswalks waiting outside it. Zebra crossings (auto + manual)
	# split the centerline too, so stripes never run under an island.
	# Rounded bullnoses close every segment.
	var grass_mat := ShaderMaterial.new()
	grass_mat.shader = GRASS_SHADER
	var concrete_mat := _concrete_roof_mat()
	var count := polys.size()
	var top_sub := float(ROAD_SUBLEVELS - 1) * _eff_road_step(count)
	var w := float(CityLayout.MEDIAN_W)
	var top_half := w * 0.5
	var grass_half := top_half - MEDIAN_RIM_W
	# Junction prefilter: one grown disc bbox per junction in a rect grid
	# so each avenue only circle-tests nearby discs.
	var jrects: Array = []
	var nose_len := top_half + MEDIAN_SLOPE_RUN
	for j in junctions:
		var jp: Vector2 = (j as Dictionary)["pos"]
		var jr: float = float((j as Dictionary)["half"]) + MEDIAN_END_SETBACK + nose_len
		jrects.append(Rect2(jp - Vector2(jr, jr), Vector2(jr, jr) * 2.0))
	var jgrid := CityLayout.build_rect_grid(jrects)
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
		max_half = maxf(max_half, float(pd2["width"]) * 0.5)
	var rgrid := CityLayout.build_rect_grid(rrects)
	var max_fringe := CityLayout.SIDEWALK_W_MAX * SIDEWALK_WIDEN + SIDEWALK_GAP
	var reach := max_half + max_fringe + nose_len + MEDIAN_END_MARGIN
	# Per-junction cache of discovered crossing roads (shared by every
	# avenue meeting at the same junction).
	var rctx := {"rects": rrects, "grid": rgrid, "reach": reach, "cross": {}}
	# Zebra prefilter: one grown paint-AABB per crossing (span + island +
	# nose clearance) in a rect grid so each avenue only tests nearby
	# paint. Boxes hug the oriented paint rect (not a max-extent square)
	# so long avenues don't collect every city-wide zebra. Without this
	# every avenue walks every zebra (~25 s on Detroit).
	var island_half := top_half + MEDIAN_SLOPE_RUN
	var zgrow := island_half + nose_len + MEDIAN_END_MARGIN
	var zrects: Array = []
	for z in zebras:
		var zd: Dictionary = z
		var zp: Vector2 = zd.get("pos", Vector2.ZERO)
		var zyaw := deg_to_rad(float(zd.get("angle", 0.0)))
		var zt := Vector2(sin(zyaw), cos(zyaw))
		var zu := Vector2(-zt.y, zt.x)
		var zhw := float(zd.get("width", 1000.0)) * 0.5
		var zhl := float(zd.get("length", 360.0)) * CROSSWALK_WIDEN * 0.5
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
		"grid": CityLayout.build_rect_grid(zrects)}
	for i in range(count):
		var pd: Dictionary = polys[i]
		if String(pd.get("divider", "none")) != "median":
			continue
		if float(pd["width"]) < w + MEDIAN_SLOPE_RUN * 2.0 + 400.0:
			continue # too narrow: island + skirt would eat the lanes
		# Median deck rides on its own road's layer band, above that
		# layer's asphalt stack (not the global top: a grade island must
		# not float up at bridge-deck height).
		var ilayer := int(pd.get("layer", 0))
		var y_base := SIDE_TOP + 2.0 + top_sub \
			+ float(ilayer) * LAYER_Y_STEP
		var y_top := y_base + MEDIAN_Y_OFF
		var cpath: PackedVector2Array = pd.get("cpath", pd["pts"])
		for run in _median_runs(cpath, _median_blocks(cpath, i, polys,
				nose_len, island_half, junctions, jrects,
				jgrid, rctx, zctx, ilayer)):
			_build_median_run(geo, run, y_top, y_base, top_half, grass_half,
				grass_mat, concrete_mat)


## Round-join centerline rows for the island builders: [{c, u, along}]
## plus tangents and the cleaned path. Interior joints fan the
## cross-section around the turn at unit width (no miter spikes, edges
## stay rounded through corners); ends are single butt rows. Every
## island layer MUST build from these same rows so grass, rim, and
## skirt edges meet exactly.
func _island_rows(cpath: PackedVector2Array) -> Dictionary:
	var clean := PackedVector2Array()
	for q in cpath:
		if clean.is_empty() or clean[clean.size() - 1].distance_to(q) > 1.0:
			clean.append(q)
	var out := {"rows": [], "tang": [], "clean": clean}
	var n := clean.size()
	if n < 2:
		return out
	var tang: Array = []
	for i in range(n - 1):
		var d: Vector2 = clean[i + 1] - clean[i]
		if d.length() < 0.001:
			d = Vector2.RIGHT
		tang.append(d.normalized())
	var rows: Array = []
	var along := 0.0
	for i in range(n):
		if i > 0:
			along += clean[i].distance_to(clean[i - 1])
		var p := clean[i]
		if i == 0 or i == n - 1:
			var t: Vector2 = tang[0] if i == 0 else tang[n - 2]
			rows.append({"c": p, "u": Vector2(-t.y, t.x), "along": along})
		else:
			var t_in: Vector2 = tang[i - 1]
			var t_out: Vector2 = tang[i]
			if (t_in + t_out).length() < 0.15:
				rows.append({"c": p, "u": Vector2(-t_out.y, t_out.x),
					"along": along})
			else:
				var turn := t_in.angle_to(t_out)
				var n_a := Vector2(-t_in.y, t_in.x)
				if absf(turn) < deg_to_rad(1.0):
					rows.append({"c": p, "u": n_a, "along": along})
				else:
					var steps := clampi(ceili(absf(turn) / deg_to_rad(12.0)), 1, 12)
					for s in range(steps + 1):
						rows.append({"c": p,
							"u": n_a.rotated(turn * float(s) / float(steps)),
							"along": along})
	out["rows"] = rows
	out["tang"] = tang
	return out


## Flat island strip (grass crown / concrete rim) with round joins: the
## _flat_strip equivalent for islands, built from shared _island_rows so
## its edges meet the skirt and nose exactly. Casts no shadow (top).
func _island_strip(parent: Node3D, cpath: PackedVector2Array,
		lateral_offset: float, strip_w: float, y: float, mat: Material) -> void:
	var rows: Array = (_island_rows(cpath) as Dictionary)["rows"]
	if rows.size() < 2:
		return
	var hw := strip_w * 0.5
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	for r in rows:
		var rd: Dictionary = r
		var c: Vector2 = (rd["c"] as Vector2) + (rd["u"] as Vector2) * lateral_offset
		var u: Vector2 = rd["u"]
		var along: float = rd["along"]
		var b := verts.size()
		verts.append(Vector3(c.x - u.x * hw, y, c.y - u.y * hw))
		verts.append(Vector3(c.x + u.x * hw, y, c.y + u.y * hw))
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		uvs.append(Vector2(0.0, along / 400.0))
		uvs.append(Vector2(1.0, along / 400.0))
		uv2s.append(Vector2(-hw, along))
		uv2s.append(Vector2(hw, along))
		if b > 0:
			idx.append_array([b - 2, b, b - 1, b - 1, b, b + 1])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = normals
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_TEX_UV2] = uv2s
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)


## One island segment: grass crown + concrete rim strips, sloped skirt
## with rounded noses (concrete, incl. the flat rim rings on top), and
## grass half-disc caps closing the crown at both ends.
func _build_median_run(geo: Node3D, run: PackedVector2Array, y_top: float,
		y_base: float, top_half: float, grass_half: float,
		grass_mat: Material, concrete_mat: Material) -> void:
	_island_strip(geo, run, 0.0, grass_half * 2.0, y_top, grass_mat)
	_island_strip(geo, run, -(grass_half + MEDIAN_RIM_W * 0.5),
		MEDIAN_RIM_W, y_top, concrete_mat)
	_island_strip(geo, run, grass_half + MEDIAN_RIM_W * 0.5,
		MEDIAN_RIM_W, y_top, concrete_mat)
	_median_slopes(geo, run, top_half, grass_half, MEDIAN_SLOPE_RUN,
		y_top, y_base, concrete_mat)
	_median_top_caps(geo, run, grass_half, y_top, grass_mat)


## Blocked centerline intervals for one median path: [Vector2(a, b)] in
## cumulative-s pixels, merged and sorted. Two rules, merged:
## Junction discs grown by the nose length (nose tips clear the crossing
## asphalt by MEDIAN_END_SETBACK), and crossing-road corridors (asphalt
## + that road's sidewalk fringe on the junction side, grown by nose +
## margin so tips clear the corridor edge too). Corridor radii divide by
## sin(crossing angle) so oblique crossings gap their true footprint;
## near-parallel roads are siblings, never crossings.
func _median_blocks(cpath: PackedVector2Array, road_idx: int, polys: Array,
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
	var rb := Rect2(cpath[0], Vector2.ZERO)
	for q in cpath:
		rb = rb.expand(q)
	var seen := {}
	var jnear: Array = []
	for ji in CityLayout.query_rect_grid(jgrid, rb):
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
			jd["pos"], float(jd["half"]) + MEDIAN_END_SETBACK + nose_len))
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
			blocks.append_array(_circle_path_blocks(cpath, cum, jp, r_b))
	# Zebra rule: any crossing whose paint span covers the island
	# footprint splits the centerline (see _zebra_path_blocks). The
	# grid prefilter keeps each avenue to nearby paint only.
	var near_zebras: Array = []
	if not (zctx["items"] as Array).is_empty():
		var zseen := {}
		for zi in CityLayout.query_rect_grid(zctx["grid"], rb):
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
func _junction_crossings(ji: int, jp: Vector2, polys: Array,
		rctx: Dictionary, nose_len: float, jlayer: int = 0) -> Array:
	var out: Array = []
	var rrects: Array = rctx["rects"]
	var reach: float = rctx["reach"]
	var grown := Rect2(jp - Vector2(reach, reach),
		Vector2(reach, reach) * 2.0)
	var seen := {}
	for rj in CityLayout.query_rect_grid(rctx["grid"], grown):
		if seen.has(rj):
			continue
		seen[rj] = true
		if not (rrects[rj] as Rect2).intersects(grown):
			continue
		var bd: Dictionary = polys[rj]
		if int(bd.get("layer", 0)) != jlayer:
			continue # stacked deck on another grade: not a crossing here
		var bpts: PackedVector2Array = bd["pts"]
		if bpts.size() < 2:
			continue
		var b_half := float(bd["width"]) * 0.5
		var b_sw := float(bd.get("sidewalk_w", 420.0)) * SIDEWALK_WIDEN
		var thr := b_half + maxf(0.0, b_sw + SIDEWALK_GAP) \
			+ nose_len + MEDIAN_END_MARGIN
		if _rect_point_dist2(rrects[rj], jp) > thr * thr:
			continue
		var b_hit := _closest_on_polyline(jp, bpts)
		if float(b_hit[0]) > thr * thr:
			continue
		var t_b: Vector2 = b_hit[1]
		# Which side of the road is the junction on? Only that side's
		# sidewalk fringe counts toward the footprint.
		var rel: Vector2 = jp - (b_hit[2] as Vector2)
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
func _rect_point_dist2(r: Rect2, p: Vector2) -> float:
	var dx := maxf(r.position.x - p.x, 0.0) \
		+ maxf(p.x - (r.position.x + r.size.x), 0.0)
	var dy := maxf(r.position.y - p.y, 0.0) \
		+ maxf(p.y - (r.position.y + r.size.y), 0.0)
	return dx * dx + dy * dy


## Circle overlap with a path as s-intervals (path + cumulative-s given).
func _circle_path_blocks(cpath: PackedVector2Array, cum: PackedFloat32Array,
		c: Vector2, r: float) -> Array:
	var out: Array = []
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
func _zebra_path_blocks(cpath: PackedVector2Array, cum: PackedFloat32Array,
		total: float, items: Array, island_half: float,
		nose_len: float) -> Array:
	var out: Array = []
	if cpath.size() < 2 or items.is_empty():
		return out
	for z in items:
		var zd: Dictionary = z
		var zp: Vector2 = zd.get("pos", Vector2.ZERO)
		var yaw := deg_to_rad(float(zd.get("angle", 0.0)))
		var zt := Vector2(sin(yaw), cos(yaw))
		var zu := Vector2(-zt.y, zt.x)
		var zw := float(zd.get("width", 1000.0))
		var zl := float(zd.get("length", 360.0)) * CROSSWALK_WIDEN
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
func _closest_on_polyline(p: Vector2, pts: PackedVector2Array) -> Array:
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
func _median_runs(cpath: PackedVector2Array, blocks: Array) -> Array:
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


func _median_subpath(pts: PackedVector2Array, cum: PackedFloat32Array,
		r0: float, r1: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.append(_point_at_s(pts, cum, r0))
	for k in range(pts.size()):
		if cum[k] > r0 + 1.0 and cum[k] < r1 - 1.0:
			out.append(pts[k])
	out.append(_point_at_s(pts, cum, r1))
	return out


func _point_at_s(pts: PackedVector2Array, cum: PackedFloat32Array,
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
func _circle_seg_hit(p0: Vector2, p1: Vector2, c: Vector2, r: float):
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


func _median_slopes(parent: Node3D, cpath: PackedVector2Array, top_half: float,
		grass_half: float, run: float, y_top: float, y_base: float,
		mat: Material) -> void:
	# Sloped concrete skirt around a median island: from the island top
	# edge (+/-top_half at y_top) outward-down to the base edge at y_base.
	# Same clamped miter joints as _flat_strip so the skirt follows curves
	# cleanly; face normals tilt with the slope for correct sun shading.
	# Both ends close with a rounded bullnose: a sloped frustum sector
	# from the top semicircle to the base semicircle, topped by a flat
	# rim ring (the grass half-discs live in _median_top_caps). The
	# concrete shader is double-sided, so winding only needs consistency.
	# Skirts cast (like curb walls) so a thin shadow lands on the asphalt.
	var data := _island_rows(cpath)
	var rows: Array = data["rows"]
	var tang: Array = data["tang"]
	var clean: PackedVector2Array = data["clean"]
	var n := clean.size()
	if rows.size() < 2:
		return
	var rise := y_top - y_base
	var base_half := top_half + run
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	for r in rows:
		var rd: Dictionary = r
		var p: Vector2 = rd["c"]
		var off: Vector2 = rd["u"]
		var dist: float = rd["along"]
		var lat := off
		var lt := Vector3(p.x - off.x * top_half, y_top, p.y - off.y * top_half)
		var lb := Vector3(p.x - off.x * base_half, y_base, p.y - off.y * base_half)
		var rt := Vector3(p.x + off.x * top_half, y_top, p.y + off.y * top_half)
		var rb := Vector3(p.x + off.x * base_half, y_base, p.y + off.y * base_half)
		var base := verts.size()
		verts.append_array([lt, lb, rt, rb])
		var ln := Vector3(-lat.x * rise, run, -lat.y * rise).normalized()
		var rn := Vector3(lat.x * rise, run, lat.y * rise).normalized()
		normals.append_array([ln, ln, rn, rn])
		uvs.append_array([
			Vector2(0.0, dist / 400.0), Vector2(1.0, dist / 400.0),
			Vector2(0.0, dist / 400.0), Vector2(1.0, dist / 400.0)])
		uv2s.append_array([
			Vector2(0.0, dist), Vector2(run, dist),
			Vector2(0.0, dist), Vector2(run, dist)])
		if base > 0:
			idx.append_array([base - 4, base - 3, base, base, base - 3, base + 1])
			idx.append_array([base - 2, base + 2, base - 1, base - 1, base + 2, base + 3])
	# Rounded bullnose at both ends: sloped frustum sector from the top
	# semicircle (r=top_half) to the base semicircle (r=base_half),
	# plus a flat rim ring (grass_half..top_half) closing the top. Arc
	# endpoints meet the side skirts exactly (same edge positions and
	# normals), so the nose reads as one continuous pour.
	# 14 arc steps keep the nose visibly round up close; the caps use
	# the same count so shared edges tessellate identically.
	var segs := 14
	for e in range(2):
		var i := 0 if e == 0 else n - 1
		var t: Vector2 = tang[0] if e == 0 else tang[n - 2]
		var p := clean[i]
		var tout := -t if e == 0 else t
		var lat := Vector2(-tout.y, tout.x)
		for k in range(segs + 1):
			var ang := -PI * 0.5 + PI * float(k) / float(segs)
			var dir := tout * cos(ang) + lat * sin(ang)
			var vbase := verts.size()
			verts.append(Vector3(p.x + dir.x * top_half, y_top, p.y + dir.y * top_half))
			verts.append(Vector3(p.x + dir.x * base_half, y_base, p.y + dir.y * base_half))
			verts.append(Vector3(p.x + dir.x * grass_half, y_top, p.y + dir.y * grass_half))
			var sn := Vector3(dir.x * rise, run, dir.y * rise).normalized()
			normals.append(sn)
			normals.append(sn)
			normals.append(Vector3.UP)
			uvs.append_array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
			uv2s.append_array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
			if k < segs:
				# Frustum quad (top_k, base_k, top_k+1, base_k+1) and the
				# flat ring quad (grass_k, top_k, grass_k+1, top_k+1).
				# Both quads split on a single shared diagonal so the two
				# triangles wind consistently; splitting on opposite
				# diagonals overlaps half the quad, leaves the other half
				# open, and flips one triangle to a backface (the black
				# starburst spikes on avenue medians).
				idx.append_array([vbase, vbase + 1, vbase + 4,
					vbase, vbase + 4, vbase + 3])
				idx.append_array([vbase + 2, vbase + 5, vbase,
					vbase, vbase + 5, vbase + 3])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = normals
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_TEX_UV2] = uv2s
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	# Receive-only: the skirt is a 30px fall over a 60px run, and its fan
	# noses self-shadow into radial acne stripes on the asphalt (the black
	# starburst on real-data medians). The surrounding curb walls still
	# cast the elevation read; the skirt itself shades via its normals.
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)


## Grass half-disc caps closing the island crown at both run ends (one
## mesh for both ends). Meets the grass strip end edge exactly; the rim
## ring and sloped nose around it live in _median_slopes.
func _median_top_caps(parent: Node3D, cpath: PackedVector2Array,
		grass_half: float, y: float, mat: Material) -> void:
	var clean := PackedVector2Array()
	for q in cpath:
		if clean.is_empty() or clean[clean.size() - 1].distance_to(q) > 1.0:
			clean.append(q)
	if clean.size() < 2:
		return
	var n := clean.size()
	var tang: Array = []
	for i in range(n - 1):
		var d: Vector2 = clean[i + 1] - clean[i]
		if d.length() < 0.001:
			d = Vector2.RIGHT
		tang.append(d.normalized())
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	var segs := 14 # must match the nose arc in _median_slopes
	for e in range(2):
		var i := 0 if e == 0 else n - 1
		var t: Vector2 = tang[0] if e == 0 else tang[n - 2]
		var p := clean[i]
		var tout := -t if e == 0 else t
		var lat := Vector2(-tout.y, tout.x)
		var center := verts.size()
		verts.append(Vector3(p.x, y, p.y))
		normals.append(Vector3.UP)
		uvs.append(Vector2.ZERO)
		uv2s.append(Vector2.ZERO)
		for k in range(segs + 1):
			var ang := -PI * 0.5 + PI * float(k) / float(segs)
			var dir := tout * cos(ang) + lat * sin(ang)
			verts.append(Vector3(p.x + dir.x * grass_half, y, p.y + dir.y * grass_half))
			normals.append(Vector3.UP)
			uvs.append(Vector2.ZERO)
			uv2s.append(Vector2.ZERO)
			if k < segs:
				idx.append_array([center, center + 1 + k, center + 2 + k])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = normals
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_TEX_UV2] = uv2s
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)


func _build_crosswalks(geo: Node3D, city: Node, road_count: int) -> void:
	# Legacy entry point (kept for compatibility): samples fresh and
	# delegates to the cached variant so there is exactly one code path.
	var polys: Array = city.get_road_polylines(ROAD_SAMPLE_STEP) if city.has_method("get_road_polylines") else []
	var junctions: Array = []
	if city.has_method("get_junctions_for"):
		junctions = city.get_junctions_for(polys)
	elif city.has_method("get_junctions"):
		junctions = city.get_junctions(ROAD_SAMPLE_STEP)
	_build_crosswalks_cached(geo, city, polys, junctions)


## Auto-derived junction-exit zebras + manual placements, shared by the
## median pass (islands gap at crossings) and the crosswalk paint pass.
func _crosswalk_items(city: Node, polys: Array, junctions: Array) -> Array:
	var items: Array = []
	if city.has_method("get_auto_crosswalks_for"):
		items.append_array(city.get_auto_crosswalks_for(polys, junctions))
	elif city.has_method("get_auto_crosswalks"):
		items.append_array(city.get_auto_crosswalks(ROAD_SAMPLE_STEP))
	if city.has_method("get_crosswalks"):
		items.append_array(city.get_crosswalks())
	return items


func _build_crosswalks_cached(geo: Node3D, city: Node, polys: Array,
		junctions: Array, items: Array = []) -> void:
	# Zebra crossings: auto-derived junction exits + manual placements.
	# One shared noisy paint material (same world-space aggregate grain as
	# the asphalt, see crosswalk.gdshader); single mesh per zebra.
	# Takes pre-sampled polys/junctions so the curve sampling +
	# junction search done for the ribbons is not repeated. Items may be
	# passed precomputed (median pass needs them first); empty falls back
	# to gathering them here with identical results.
	if items.is_empty():
		items = _crosswalk_items(city, polys, junctions)
	if items.is_empty():
		return
	# Above the topmost road ribbon so zebras never Z-fight, but still
	# below the actor quads (body ~70) so the player walks over the
	# paint. Median islands gap at crossings, so stripes run between
	# island noses instead of under them.
	var road_count := polys.size()
	var top_sub := float(ROAD_SUBLEVELS - 1) * _eff_road_step(road_count)
	# Zebras live on the grade deck (auto items are grade-only; manual
	# placements are grade too). Bridge decks carry no pedestrian paint.
	var y := SIDE_TOP + 2.0 + top_sub + CROSSWALK_LIFT
	if _crosswalk_mat == null or not is_instance_valid(_crosswalk_mat):
		_crosswalk_mat = ShaderMaterial.new()
		_crosswalk_mat.shader = CROSSWALK_SHADER
	var mat := _crosswalk_mat
	# Tiny per-zebra lift: overlapping zebras (dual carriageways, dense
	# junctions) otherwise share one Y and shimmer against each other.
	# 0.15px steps stay far below the actor quads.
	var k := 0
	for c in items:
		_zebra(geo, (c as Dictionary).get("pos", Vector2.ZERO),
			deg_to_rad(float((c as Dictionary).get("angle", 0.0))),
			float((c as Dictionary).get("width", 1000.0)),
			float((c as Dictionary).get("length", 360.0)) * CROSSWALK_WIDEN,
			y + float(k % 16) * 0.15, mat)
		k += 1


func _zebra(parent: Node3D, pos: Vector2, yaw_rad: float, width: float,
		length: float, y: float, mat: Material) -> void:
	# Bars run parallel to traffic (yaw = road tangent), spaced across.
	var t := Vector2(sin(yaw_rad), cos(yaw_rad))
	var u := Vector2(-t.y, t.x)
	var pitch := CROSSWALK_BAR + CROSSWALK_GAP
	var count := maxi(2, int(floor(width / pitch)))
	var span := float(count) * CROSSWALK_BAR + float(count - 1) * CROSSWALK_GAP
	var start := -span * 0.5 + CROSSWALK_BAR * 0.5
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var idx := PackedInt32Array()
	var along := t * (length * 0.5)
	for k in range(count):
		var cc := pos + u * (start + float(k) * pitch)
		var base := verts.size()
		verts.append(Vector3((cc - along - u * CROSSWALK_BAR * 0.5).x, y,
			(cc - along - u * CROSSWALK_BAR * 0.5).y))
		verts.append(Vector3((cc - along + u * CROSSWALK_BAR * 0.5).x, y,
			(cc - along + u * CROSSWALK_BAR * 0.5).y))
		verts.append(Vector3((cc + along + u * CROSSWALK_BAR * 0.5).x, y,
			(cc + along + u * CROSSWALK_BAR * 0.5).y))
		verts.append(Vector3((cc + along - u * CROSSWALK_BAR * 0.5).x, y,
			(cc + along - u * CROSSWALK_BAR * 0.5).y))
		for q in range(4):
			normals.append(Vector3.UP)
		idx.append_array([base, base + 2, base + 1, base, base + 3, base + 2])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = normals
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)


func _build_towers(geo: Node3D, data: Array) -> void:
	for d in data:
		if (d as Dictionary).has("points") \
				and ((d as Dictionary)["points"] as Array).size() >= 3:
			var poly := PackedVector2Array((d as Dictionary)["points"] as Array)
			_build_custom_tower(geo, poly, float(d["height"]),
				d["color"] as Color)
			continue
		var pos: Vector2 = d["pos"]
		var footprint: Vector2 = d["size"]
		var h: float = d["height"]
		var c: Color = d["color"]
		# Main tower volume; real height + real sun = real shadows.
		_box(geo, Vector3(pos.x, BASE_Y + h * 0.5, pos.y),
			Vector3(footprint.x, h, footprint.y), c, 0.85)
		# Matching 3D collider so aim/camera raycasts can hit the tower.
		var body := StaticBody3D.new()
		body.position = Vector3(pos.x, BASE_Y + h * 0.5, pos.y)
		var col := CollisionShape3D.new()
		var shape := BoxShape3D.new()
		shape.size = Vector3(footprint.x, h, footprint.y)
		col.shape = shape
		body.add_child(col)
		geo.add_child(body)
		# Concrete roof cap slab (same material as the sidewalks, top
		# and sides) + AC unit for a finished rooftop read.
		_boxm(geo, Vector3(pos.x, BASE_Y + h + 24, pos.y),
			Vector3(footprint.x + 64, 48, footprint.y + 64),
			_concrete_roof_mat())
		if footprint.x > 1200.0 and footprint.y > 1200.0:
			_box(geo, Vector3(pos.x - footprint.x * 0.5 + 440, BASE_Y + h + 48 + 32, pos.y - footprint.y * 0.5 + 400),
				Vector3(224, 64, 160), c.darkened(0.3), 0.9)


## Extruded tower from a world-space outline: vertical walls + flat top,
## an overhanging roof slab (offset outward 32px, like the rect +64 lip),
## and a concave 3D collider so aim raycasts hit custom shapes.
func _build_custom_tower(geo: Node3D, poly: PackedVector2Array, h: float, c: Color) -> void:
	if poly.size() < 3:
		return
	var clean := PackedVector2Array()
	for q in poly:
		if clean.is_empty() or clean[clean.size() - 1].distance_to(q) > 1.0:
			clean.append(q)
	if clean.size() < 3:
		return
	if Geometry2D.triangulate_polygon(clean).is_empty():
		return
	var wall_mat := _mat(c, 0.85)
	var concrete_mat := _concrete_roof_mat()
	_wall_poly(geo, clean, BASE_Y + h, BASE_Y, wall_mat)
	_flat_poly(geo, clean, BASE_Y + h, concrete_mat, true)
	# Roof overhang slab, concrete on top and sides.
	var lip := CityLayout.offset_polygon_outward(clean, 32.0)
	var roof_poly := clean
	if lip.size() >= 3 and not Geometry2D.triangulate_polygon(lip).is_empty():
		_flat_poly(geo, lip, BASE_Y + h + 48.0, concrete_mat, true)
		_wall_poly(geo, lip, BASE_Y + h + 48.0, BASE_Y + h, concrete_mat)
		roof_poly = lip
	else:
		_wall_poly(geo, clean, BASE_Y + h + 48.0, BASE_Y + h, concrete_mat)
		_flat_poly(geo, clean, BASE_Y + h + 48.0, concrete_mat, true)
	# AC unit on large roofs: must sit fully on the roof slab. The old
	# bounding-box corner offset (min + 440,400) lands outside the tower
	# for concave / triangular / L-shaped outlines, leaving the box
	# floating mid-air. Try the preferred spot first, then search for an
	# interior fit; skip the unit entirely when nothing fits.
	var r := Rect2(clean[0], Vector2.ZERO)
	for q in clean:
		r = r.expand(q)
	if r.size.x > 1200.0 and r.size.y > 1200.0:
		var ac_pos := _find_roof_ac_pos(roof_poly, r, Vector2(224, 160))
		if ac_pos.x < 1e19:
			_box(geo, Vector3(ac_pos.x, BASE_Y + h + 48 + 32,
				ac_pos.y), Vector3(224, 64, 160),
				c.darkened(0.3), 0.9)
	# Concave collider from wall quads + roof fan.
	var faces := PackedVector3Array()
	var n := clean.size()
	for i in range(n):
		var a := clean[i]
		var b2 := clean[(i + 1) % n]
		var a_top := Vector3(a.x, BASE_Y + h, a.y)
		var b_top := Vector3(b2.x, BASE_Y + h, b2.y)
		var a_bot := Vector3(a.x, BASE_Y, a.y)
		var b_bot3 := Vector3(b2.x, BASE_Y, b2.y)
		faces.append_array([a_top, a_bot, b_bot3, a_top, b_bot3, b_top])
	var tris := Geometry2D.triangulate_polygon(clean)
	for ti in range(0, tris.size(), 3):
		var p0 := clean[tris[ti]]
		var p1 := clean[tris[ti + 1]]
		var p2 := clean[tris[ti + 2]]
		faces.append_array([
			Vector3(p0.x, BASE_Y + h, p0.y),
			Vector3(p1.x, BASE_Y + h, p1.y),
			Vector3(p2.x, BASE_Y + h, p2.y)])
	if faces.is_empty():
		return
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(faces)
	var body := StaticBody3D.new()
	var col := CollisionShape3D.new()
	col.shape = shape
	body.add_child(col)
	geo.add_child(body)


func _roof_box_fits(poly: PackedVector2Array, center: Vector2, half: Vector2) -> bool:
	# Whole AC footprint (center + 4 corners) must be over the roof slab,
	# otherwise the box reads as floating mid-air next to the tower.
	if not Geometry2D.is_point_in_polygon(center, poly):
		return false
	for sx in [-1.0, 1.0]:
		for sy in [-1.0, 1.0]:
			if not Geometry2D.is_point_in_polygon(
					center + Vector2(sx * half.x, sy * half.y), poly):
				return false
	return true


func _find_roof_ac_pos(roof_poly: PackedVector2Array, bbox: Rect2,
		box_size: Vector2) -> Vector2:
	# Returns Vector2(1e20, 0) when no fully-supported spot exists (caller
	# skips the unit instead of floating it). Prefers the legacy corner
	# offset so rectangular-ish roofs look unchanged; otherwise takes the
	# interior fit closest to the bounding-box center.
	var half := box_size * 0.5
	var preferred := Vector2(bbox.position.x + 440.0, bbox.position.y + 400.0)
	if _roof_box_fits(roof_poly, preferred, half):
		return preferred
	var center := bbox.get_center()
	var best := Vector2(1e20, 0.0)
	var best_d2 := 1e30
	var step := 200.0
	var x0 := bbox.position.x + half.x
	var x1 := bbox.position.x + bbox.size.x - half.x
	var y0 := bbox.position.y + half.y
	var y1 := bbox.position.y + bbox.size.y - half.y
	if x1 < x0 or y1 < y0:
		return best
	var y := y0
	while y <= y1:
		var x := x0
		while x <= x1:
			var c := Vector2(x, y)
			if _roof_box_fits(roof_poly, c, half):
				var d2 := c.distance_squared_to(center)
				if d2 < best_d2:
					best_d2 = d2
					best = c
			x += step
		y += step
	return best


func _prop_mat(tex: Texture2D, shade: Color) -> StandardMaterial3D:
	var key := tex.resource_path + "|" + shade.to_html()
	if _prop_mats.has(key):
		return _prop_mats[key]
	var m := StandardMaterial3D.new()
	# Same lit alpha-scissored setup as ActorMirror3D quads: tower shadows
	# are received on the fronds and each slice casts a real silhouette.
	m.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	m.roughness = 1.0
	m.metallic = 0.0
	m.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	m.alpha_scissor_threshold = 0.5
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.albedo_color = shade
	m.albedo_texture = tex
	_prop_mats[key] = m
	return m


func _build_props(parent: Node3D, props: Array) -> void:
	for d in props:
		var pos: Vector2 = d["pos"]
		var pid := String(d.get("id", "palmtree"))
		var radius: float = d.get("radius", 35.0)
		var rot := deg_to_rad(float(d.get("rot", 0.0)))
		# Per-prop yaw root: flat palm stacks spin in-plane, vertical
		# sign planes face the stored direction. Sway below stays
		# relative so it composes with this base orientation.
		var root := Node3D.new()
		root.name = "prop_%s" % pid
		var base_y := PROP_BASE_Y
		if pid == "stopsign":
			base_y = SIGN_BASE_Y
		root.position = Vector3(pos.x, base_y, pos.y)
		root.rotation.y = rot
		parent.add_child(root)
		if pid == "stopsign":
			_build_sign(root)
			continue
		var slices: Array = d["slices"]
		# Palm height multiplier (1.0 = normal, up to 2.5x tall). Only
		# palms store it; lamps / other stacks ignore it and stay 1.0.
		var hs := 1.0
		if pid == "palmtree":
			hs = clampf(float(d.get("hscale", 1.0)), 0.5, 2.5)
		for i in range(slices.size()):
			var key := String(slices[i])
			if not PALM_TEX.has(key):
				push_warning("Prop slice missing texture: " + key)
				continue
			var tex: Texture2D = PALM_TEX[key]
			# Scratch brightness ramp: base slice starts at -20 and each
			# slice adds +12 clamped at 0, so only the first two trunk
			# slices render darkened.
			var shade := Color.WHITE
			if i == 0:
				shade = Color(0.8, 0.8, 0.8)
			elif i == 1:
				shade = Color(0.92, 0.92, 0.92)
			if key.begins_with("st-"):
				shade = shade * LAMP_TINT
			var hold := Node3D.new()
			hold.name = "slice_%d_%s" % [i, key]
			hold.position = Vector3(0, float(i) * PROP_SLICE_H * hs, 0)
			root.add_child(hold)
			var mi := MeshInstance3D.new()
			mi.name = "Quad"
			mi.material_override = _prop_mat(tex, shade)
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			mi.rotation_degrees = Vector3(-90, 0, 0) # lie flat, texture-up = screen-up
			var qm := QuadMesh.new()
			qm.size = tex.get_size() / SVG_TEX_SCALE * (PROP_BASE_SCALE + float(i) * PROP_GROW)
			mi.mesh = qm
			hold.add_child(mi)
			if key in PROP_SWAY_SLICES:
				_sway.append({"hold": hold, "phase": float(i) * 2.1})
		# Trunk collider on its own layer so the aiming raycast in
		# player.gd (mask 1, towers only) passes through palm crowns.
		# 2D movement collision still comes from prop.gd.
		# Height follows the same hscale so tall palms block correctly.
		var total_h := float(slices.size()) * PROP_SLICE_H * hs
		var body := StaticBody3D.new()
		body.collision_layer = 2
		body.collision_mask = 0
		body.position = Vector3(0, total_h * 0.5, 0)
		var col := CollisionShape3D.new()
		var cyl := CylinderShape3D.new()
		cyl.radius = radius
		cyl.height = total_h
		col.shape = cyl
		body.add_child(col)
		root.add_child(body)


func _build_sign(root: Node3D) -> void:
	# Stop sign: 2D plane standing upright (default QuadMesh orientation,
	# normal +Z), front face +Z and back face -Z so each side samples its
	# own svg. Quad bases sit on the ground (pole baked into the svgs).
	if not STOP_TEX.has("stopFront") or not STOP_TEX.has("stopBack"):
		push_warning("Stop sign textures missing")
		return
	var front_tex: Texture2D = STOP_TEX["stopFront"]
	var back_tex: Texture2D = STOP_TEX["stopBack"]
	var size := front_tex.get_size() / SVG_TEX_SCALE * STOP_SCALE
	var faces: Array = [
		{"tex": front_tex, "z": STOP_FACE_GAP, "ry": 0.0},
		{"tex": back_tex, "z": -STOP_FACE_GAP, "ry": 180.0},
	]
	for f in faces:
		var mi := MeshInstance3D.new()
		mi.name = "SignQuad"
		mi.material_override = _prop_mat(f["tex"], Color.WHITE)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		mi.position = Vector3(0, size.y * 0.5, float(f["z"]))
		mi.rotation_degrees = Vector3(0, float(f["ry"]), 0)
		var qm := QuadMesh.new()
		qm.size = size
		mi.mesh = qm
		root.add_child(mi)
	# Solid panel collider on layer 1 (like towers): unlike palm crowns the
	# sign face blocks the mask-1 aim/look-ahead raycast in player.gd, and
	# the 2D movement footprint in prop.gd is a matching rotated rect.
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	body.position = Vector3(0, size.y * 0.5, 0)
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(size.x, size.y, 12.0)
	col.shape = box
	body.add_child(col)
	root.add_child(body)


func _animate_props() -> void:
	# Wind sway for the frond slices (pt-4/pt-5). The Scratch original turns
	# them by sin((timer + slice*210)*100)*15 degrees (a ~16 Hz shimmer);
	# ported here as a readable breeze with the same 15-degree amplitude and
	# a per-slice phase so it stays stable at 60 fps.
	if _sway.is_empty():
		return
	var t := Time.get_ticks_msec() / 1000.0
	for s in _sway:
		var hold: Node3D = s["hold"]
		if is_instance_valid(hold):
			hold.rotation.y = sin(t * 3.0 + float(s["phase"])) * deg_to_rad(15.0)


# ---------------------------------------------------------------- follow

func _follow_player() -> void:
	if _cam == null:
		return
	var target := Vector2.ZERO
	var zoom := 0.55
	var player := get_parent().get_node_or_null("Player") as Node2D
	if player != null:
		target = player.global_position
		var pcam := player.get_node_or_null("Camera2D") as Camera2D
		if pcam != null:
			target += pcam.position # same look-ahead the 2D view uses
			zoom = pcam.zoom.x
	# Perspective match: hover height so the ground-plane frustum width
	# equals the 2D view size (viewport / zoom).
	var vp := get_viewport().get_visible_rect().size
	var dist := 5600.0
	if vp.y > 1.0 and zoom > 0.001:
		dist = (vp.y / zoom) / (2.0 * tan(deg_to_rad(FOV * 0.5)))
	_cam.position = Vector3(target.x, dist, target.y)
	# Tight tracking clip planes: depth precision is 1/near-weighted, so hug
	# the visible slab. Nothing renderable sits more than ~1200px above the
	# ground (tallest tower + actor quads) or below the water floor, and the
	# widest view (zoom 0.03) spans ~43k px — far corners sit ~dist*1.2 away.
	# near at half the hover height keeps the closest rooftop well outside
	# it; far hugs dist + margin. Close-up ratio ~25:1 (was ~5000:1 with
	# near=10), so the quantized 0.5px sublevel stack resolves instead of
	# shimmering. Bridge decks (+90px/layer) stay inside the slab.
	_cam.near = maxf(10.0, dist * 0.5)
	_cam.far = dist + 30000.0
