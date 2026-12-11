extends Node3D
## Yellow waypoint guide arrow, floating just ahead of the player/car.
##
## The pause menu owns the waypoint and its A* street route. main.gd mirrors
## that route here through the same `route_changed` signal the HUD minimap
## uses. While a waypoint is set this node draws a flat gold chevron in the 3D
## world, a little ahead of the actor and aimed at the next point along the
## planned route: the nearest route sample plus a speed-scaled look-ahead, or
## the waypoint itself once the street path runs out (the off-road connector
## the minimap draws). Near a corner the look-ahead reaches around the bend, so
## the arrow swings into the turn before the junction.
##
## It deliberately lives under City3D rather than in the HUD CanvasLayer: the
## top-down camera then sees it lying on the asphalt, towers and props occlude
## it like any world object, and the unshaded gold material stays readable in
## daylight and under the night lights. A dark casing keeps the silhouette
## legible over pale concrete and crosswalk paint.

## Matches the pause map / minimap route gold so the guide reads as the same
## feature.
const ROUTE_COLOR := Color(1.0, 0.855, 0.22)
const CASING_COLOR := Color(0.07, 0.05, 0.012, 0.92)

## Above the raised sidewalk top (SIDE_TOP = 26) and the median islands, but
## below the actor sprite quads (ActorMirror3D base_y = 70).
const GUIDE_Y := 34.0
const BOB_HEIGHT := 4.0
const BOB_HZ := 2.0
## Yaw easing, rad/s. Slow enough to read as a turn signal, fast enough that
## the arrow does not lag behind a corner.
const TURN_RATE := 9.0

## Arrow placement ahead of the actor. A car is ~594 px long and the driving
## camera zooms much farther out, so the guide reaches farther and scales up
## while riding.
const AHEAD_ON_FOOT := 560.0
const AHEAD_IN_CAR := 1150.0
const LOOKAHEAD_ON_FOOT := 900.0
const LOOKAHEAD_IN_CAR := 2000.0
const SCALE_ON_FOOT := 0.9
const SCALE_IN_CAR := 1.9

## Inside this distance of the waypoint the guide retires: pointing at the
## player's own feet adds nothing.
const ARRIVE_RADIUS := 420.0
## Route samples are ROUTE_STEP (~110 px) apart, so a local window of 80
## samples covers far more than the pause menu's 2 s live re-plan interval can
## move. The full scan only runs on the first query and after a teleport.
const SEARCH_WINDOW := 80

var player: Node2D = null

var _has_waypoint := false
var _route: Dictionary = {}
var _waypoint := Vector2.ZERO

var _fill: MeshInstance3D
var _casing: MeshInstance3D

# Cached route polyline and its cumulative arclengths. Rebuilt only when the
# pause menu re-plans, so the per-frame nearest-point search stays local.
var _path := PackedVector2Array()
var _cum := PackedFloat32Array()
var _last_idx := -1

var _riding := false
var _yaw := 0.0
var _shown := false
var _bob := 0.0


func _ready() -> void:
	# Position is written in world coordinates; ignore any parent transform
	# (City3D sits at the origin today, but this keeps the guide independent of
	# where the city node ends up).
	top_level = true
	_casing = _make_arrow(true)
	_fill = _make_arrow(false)
	add_child(_casing)
	add_child(_fill)
	scale = Vector3.ONE * SCALE_ON_FOOT
	visible = false
	set_process(false)


## Hook up the actor the guide follows. Kept separate from `_ready` so Main can
## create the node before the player exists.
func bind(player_node: Node2D) -> void:
	player = player_node


## Mirrors pause_menu.gd's `route_changed`. `route` is road_path.gd's result
## ({} or {ok:false, ...} when planning failed).
func set_route(route: Dictionary, waypoint: Vector2, has_waypoint: bool) -> void:
	_route = route
	_waypoint = waypoint
	_has_waypoint = has_waypoint
	_rebuild_path()
	_shown = false
	if not _has_waypoint:
		_hide()
		set_process(false)
	else:
		set_process(true)


func _process(delta: float) -> void:
	if not _has_waypoint or player == null or not is_instance_valid(player):
		_hide()
		return
	if player.get("is_dead") == true:
		_hide()
		return

	var pos: Vector2 = player.global_position
	if pos.distance_to(_waypoint) < ARRIVE_RADIUS:
		_hide()
		return

	var riding := player.has_method("is_in_car") and bool(player.call("is_in_car"))
	if riding != _riding:
		_riding = riding
		scale = Vector3.ONE * (SCALE_IN_CAR if riding else SCALE_ON_FOOT)

	var target := _next_target(pos, riding)
	var to := target - pos
	if to.length_squared() < 64.0:
		_hide()
		return
	var dir := to.normalized()
	# Local +X is the arrow's nose; a Y rotation of atan2(-z, x) points it
	# along a world (x, z) direction.
	var yaw_target := atan2(-dir.y, dir.x)
	if _shown:
		_yaw = lerp_angle(_yaw, yaw_target, 1.0 - exp(-TURN_RATE * delta))
	else:
		_yaw = yaw_target

	rotation = Vector3(0.0, _yaw, 0.0)
	# Place the arrow along its own smoothed heading, not the raw target
	# direction, so the body and the position swing through a corner together.
	var fwd := Vector2(cos(_yaw), -sin(_yaw))
	var ahead := AHEAD_IN_CAR if riding else AHEAD_ON_FOOT
	var p := pos + fwd * ahead
	_bob = fmod(_bob + delta * BOB_HZ, 1.0)
	global_position = Vector3(p.x, GUIDE_Y + sin(_bob * TAU) * BOB_HEIGHT, p.y)
	_show()


# ---------------------------------------------------------------- route query

## Next route point to aim at: the look-ahead point on the street path, or the
## waypoint once the path has run out (its off-road connector).
func _next_target(pos: Vector2, riding: bool) -> Vector2:
	var idx := _nearest_index(pos)
	if idx < 0 or _cum.is_empty():
		return _waypoint
	var look := LOOKAHEAD_IN_CAR if riding else LOOKAHEAD_ON_FOOT
	var s := _cum[idx] + look
	if s < _cum[_cum.size() - 1]:
		return _point_at_arc(s)
	return _waypoint


## Index of the closest cached route sample to `pos`. The first query (and a
## window that hits its edge, e.g. after a respawn or a big teleport) scans the
## whole route; otherwise only the neighbourhood of the last result is tested,
## which keeps the per-frame cost constant on cross-city routes.
func _nearest_index(pos: Vector2) -> int:
	var n := _path.size()
	if n == 0:
		return -1
	var lo := 0
	var hi := n - 1
	if _last_idx >= 0:
		lo = maxi(0, _last_idx - SEARCH_WINDOW)
		hi = mini(n - 1, _last_idx + SEARCH_WINDOW)
	var best := lo
	var best_d := INF
	for i in range(lo, hi + 1):
		var d := pos.distance_squared_to(_path[i])
		if d < best_d:
			best_d = d
			best = i
	if _last_idx >= 0 and best != lo and best != hi:
		_last_idx = best
		return best
	# A hit on an *interior* window edge means the nearest sample may lie just
	# outside the window (a respawn/teleport, or reversing faster than the
	# route was re-planned). Full-scan then. Landing on the route's own first
	# or last sample is a genuine endpoint, not a clipped window.
	var clipped := _last_idx >= 0 and ((best == lo and lo > 0) \
		or (best == hi and hi < n - 1))
	if _last_idx >= 0 and not clipped:
		_last_idx = best
		return best
	# First query or the local window ran out: search the whole polyline.
	best = 0
	best_d = INF
	for i in range(n):
		var d := pos.distance_squared_to(_path[i])
		if d < best_d:
			best_d = d
			best = i
	_last_idx = best
	return best


## Point on the cached route at arclength `s` (linear between samples).
func _point_at_arc(s: float) -> Vector2:
	var n := _path.size()
	if n == 0:
		return _waypoint
	if n == 1 or s <= 0.0:
		return _path[0]
	var k := _cum.bsearch(s)
	if k <= 0:
		return _path[0]
	if k >= n:
		return _path[n - 1]
	var a := _cum[k - 1]
	var seg := _cum[k] - a
	var t := 0.0 if seg <= 0.001 else (s - a) / seg
	return _path[k - 1].lerp(_path[k], clampf(t, 0.0, 1.0))


func _rebuild_path() -> void:
	_path = PackedVector2Array()
	_cum = PackedFloat32Array()
	_last_idx = -1
	var path: PackedVector2Array = _route.get("path", PackedVector2Array())
	if path.size() < 2:
		return
	_path = path
	_cum.resize(path.size())
	_cum[0] = 0.0
	var total := 0.0
	for i in range(1, path.size()):
		total += path[i - 1].distance_to(path[i])
		_cum[i] = total


# ---------------------------------------------------------------- visuals

func _show() -> void:
	if not _shown:
		_shown = true
		visible = true


func _hide() -> void:
	_shown = false
	visible = false


## One flat arrow mesh. `casing` expands the polygon so a dark underlay shows
## around the gold fill from the top-down camera.
func _make_arrow(casing: bool) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = "Casing" if casing else "Fill"
	mi.mesh = _poly_mesh(_arrow_polygon(casing))
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = CASING_COLOR if casing else ROUTE_COLOR
	# The polygon is a flat XZ shape; winding does not matter for a top-down
	# marker, so disable culling rather than reason about triangulation order.
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mi.material_override = mat
	if casing:
		mi.position = Vector3(0.0, -1.0, 0.0)
	return mi


## Arrow pointing along +X. The fill's tip is at x=200; the casing is the same
## shape grown by roughly 14 px all round.
static func _arrow_polygon(casing: bool) -> PackedVector2Array:
	if casing:
		return PackedVector2Array([
			Vector2(216.0, 0.0),
			Vector2(56.0, 144.0),
			Vector2(56.0, 70.0),
			Vector2(-166.0, 70.0),
			Vector2(-166.0, -70.0),
			Vector2(56.0, -70.0),
			Vector2(56.0, -144.0),
		])
	return PackedVector2Array([
		Vector2(200.0, 0.0),
		Vector2(42.0, 130.0),
		Vector2(42.0, 58.0),
		Vector2(-150.0, 58.0),
		Vector2(-150.0, -58.0),
		Vector2(42.0, -58.0),
		Vector2(42.0, -130.0),
	])


static func _poly_mesh(points: PackedVector2Array) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	var indices := Geometry2D.triangulate_polygon(points)
	if indices.is_empty():
		return mesh
	var verts := PackedVector3Array()
	for p in points:
		verts.append(Vector3(p.x, 0.0, p.y))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_INDEX] = indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh
