extends Node3D
## Aim guide: small chevron that orbits the on-foot player and points where
## they aim (yellow), turning red while the aim ray would hit an NPC
## (pedestrian or traffic car) before any wall. Uses
## `assets/actors/aim_guide.svg` (Scratch `aim guide` costume): the texture
## already points +X with a transparent tail fading to an opaque tip, so the
## mesh keeps that orientation and the outer node yaws it onto the live aim
## direction.
##
## Lives under City3D (like RouteGuide) so the top-down camera sees it lying
## on the asphalt. Unlike the route guide it is always on top like a UI
## element: the material skips the depth test (towers never occlude it) and
## uses a late transparent render priority so it draws over world geometry.
## Unshaded so it reads day and night.

const AIM_TEX: Texture2D = preload("res://assets/actors/aim_guide.svg")

## Orbit radius from the player centre (world px). Clears the body (~170 long)
## plus the held gun, but stays well inside the crosshair range. Pushed out
## 30% from 370.3 so the smaller chevron keeps its breathing room.
const ORBIT_RADIUS := 481.39
## Flat height: above the raised sidewalk (SIDE_TOP = 26) and the route guide,
## below the actor quads (ActorMirror3D base_y = 70).
const GUIDE_Y := 38.0
## Yaw easing, rad/s. Snappy enough to track flicks, smooth enough to avoid
## jitter when the mouse sits still.
const TURN_RATE := 22.0
## Quad size in world px. Keeps the SVG's wide-chevron aspect (lateral ~2x
## the forward length) at a small on-screen read. 80% of the original
## 69.6 x 137.5.
const GUIDE_LEN := 55.68
const GUIDE_WIDE := 110.0
## Aim-hit test: gun ranges mirror Bullet2D spawn stats (pistol 3200,
## AK 3600, thrown dynamite 1700); fists use the player's melee cone.
const GUN_RANGES := {"pistol": 3200.0, "ak-47": 3600.0, "dynamite": 1700.0}
const GUN_FALLBACK_RANGE := 3600.0
const PED_RADIUS := 42.0
const CAR_PAD := 30.0
const PUNCH_FALLBACK_RANGE := 330.0
const PUNCH_FALLBACK_DOT := 0.34

var player: Node2D = null
var _overlay_hidden := false
var _quad: MeshInstance3D
var _mat: StandardMaterial3D
var _yaw := 0.0
var _has_yaw := false
## Cached red/white so the uniform is only rewritten on change (per-frame
## writes would dirty every twin's material each frame; see the throttle
## rules in AGENTS.md).
var _is_red := false


func _ready() -> void:
	top_level = true
	_quad = MeshInstance3D.new()
	_quad.name = "Chevron"
	_quad.mesh = _chevron_mesh()
	_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_texture = AIM_TEX
	mat.albedo_color = Color(1.0, 1.0, 1.0, 1.0)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	# Always on top like a UI element: skip the depth test so towers and
	# props never occlude the chevron, and draw late in the transparent
	# pass so it layers over other world-space transparents.
	mat.no_depth_test = true
	mat.render_priority = 10
	_mat = mat
	_quad.material_override = mat
	# Inner offset: the outer node sits on the player and yaws; the quad
	# rides the orbit radius ahead on local +X so the nose points outward.
	_quad.position = Vector3(ORBIT_RADIUS, 0.0, 0.0)
	add_child(_quad)
	visible = false
	set_process(true)


## Hook up the actor to follow. Kept separate from `_ready` so Main can
## create the node before the player exists.
func bind(player_node: Node2D) -> void:
	player = player_node


## Main drives this with the same editing/wheel state that hides the
## crosshair (map editor ghost, hold-Q wheel). Dead/riding are handled here.
func set_overlay_hidden(hidden: bool) -> void:
	_overlay_hidden = hidden


func _process(_delta: float) -> void:
	if player == null or not is_instance_valid(player):
		visible = false
		return
	if _overlay_hidden:
		visible = false
		return
	if bool(player.get("is_dead")):
		visible = false
		return
	if player.has_method("is_in_car") and bool(player.call("is_in_car")):
		visible = false
		return
	var dir := Vector2.ZERO
	if player.has_method("facing_dir"):
		dir = Vector2(player.call("facing_dir"))
	else:
		var a := deg_to_rad(float(player.get("my_direction")))
		dir = Vector2(sin(a), -cos(a))
	if dir.length_squared() < 0.0001:
		visible = false
		return
	dir = dir.normalized()
	var yaw_target := atan2(-dir.y, dir.x)
	if not _has_yaw:
		_yaw = yaw_target
		_has_yaw = true
	else:
		_yaw = lerp_angle(_yaw, yaw_target, 1.0 - exp(-TURN_RATE * _delta))
	rotation = Vector3(0.0, _yaw, 0.0)
	global_position = Vector3(player.global_position.x, GUIDE_Y, player.global_position.y)
	visible = true
	_set_red(_is_aiming_at_npc(player.global_position, dir))


## Red while the live aim ray would hit an NPC (pedestrian or traffic car)
## before any wall; yellow otherwise. The SVG art is yellow, so a white
## albedo keeps it yellow and a pure-red albedo multiplies it to red.
func _set_red(red: bool) -> void:
	if red == _is_red:
		return
	_is_red = red
	if _mat != null and is_instance_valid(_mat):
		_mat.albedo_color = Color(1.0, 0.0, 0.0, 1.0) if red \
			else Color(1.0, 1.0, 1.0, 1.0)


func _is_aiming_at_npc(origin: Vector2, dir: Vector2) -> bool:
	if player == null or not is_instance_valid(player):
		return false
	var tree := get_tree()
	if tree == null:
		return false
	var weapon := "pistol"
	if player.get("my_weapon") != null:
		weapon = str(player.get("my_weapon"))
	if weapon == "nothing":
		return _is_punch_target(origin, dir)
	var aim_range: float = float(GUN_RANGES.get(weapon, GUN_FALLBACK_RANGE))
	var best_d := INF
	for n in tree.get_nodes_in_group("pedestrians"):
		var ped := n as Node2D
		if ped == null or not is_instance_valid(ped):
			continue
		if ped.has_method("is_dead") and bool(ped.call("is_dead")):
			continue
		var to: Vector2 = ped.global_position - origin
		var t := to.dot(dir)
		if t < 0.0 or t > aim_range:
			continue
		var radius := PED_RADIUS * maxf(ped.scale.x, 0.5)
		if origin.distance_to(ped.global_position) <= radius:
			return not _is_walled(origin, ped.global_position)
		var closest := origin + dir * t
		if closest.distance_to(ped.global_position) > radius:
			continue
		if t < best_d:
			best_d = t
	for n in tree.get_nodes_in_group("traffic_cars"):
		var car := n as Node2D
		if car == null or not is_instance_valid(car):
			continue
		var to: Vector2 = car.global_position - origin
		var t := to.dot(dir)
		if t < 0.0 or t > aim_range:
			continue
		var half := Vector2(297.0, 100.0)
		if car.has_method("hitbox_half"):
			half = Vector2(car.call("hitbox_half"))
		var fwd := Vector2.RIGHT.rotated(car.rotation)
		var side := Vector2(-fwd.y, fwd.x)
		# Closest approach of the ray to the car centre, tested in the
		# car's oriented frame (expanded a little so a graze still reads).
		var closest := origin + dir * t
		var dvec: Vector2 = closest - car.global_position
		if absf(dvec.dot(fwd)) > half.x + CAR_PAD:
			continue
		if absf(dvec.dot(side)) > half.y + CAR_PAD:
			continue
		if t < best_d:
			best_d = t
	if best_d == INF:
		return false
	return not _is_walled(origin, origin + dir * best_d)


## Fists only reach the melee cone (mirrors player._punch_hit): closest
## walker inside punch range and the punch arc whose line is not walled.
func _is_punch_target(origin: Vector2, dir: Vector2) -> bool:
	var tree := get_tree()
	if tree == null:
		return false
	var punch_range := PUNCH_FALLBACK_RANGE
	if player.get("punch_hit_range") != null:
		punch_range = float(player.get("punch_hit_range"))
	var best: Node2D = null
	var best_d := punch_range
	for n in tree.get_nodes_in_group("pedestrians"):
		var ped := n as Node2D
		if ped == null or not is_instance_valid(ped):
			continue
		if ped.has_method("is_dead") and bool(ped.call("is_dead")):
			continue
		var to: Vector2 = ped.global_position - origin
		var d := to.length()
		if d < 1.0 or d > best_d:
			continue
		if to.normalized().dot(dir) < PUNCH_FALLBACK_DOT:
			continue
		if _is_walled(origin, ped.global_position):
			continue
		best = ped
		best_d = d
	return best != null


## True when a layer-1 wall footprint blocks the segment a -> b.
func _is_walled(a: Vector2, b: Vector2) -> bool:
	if player == null or not is_instance_valid(player):
		return false
	var state := player.get_world_2d().direct_space_state
	if state == null:
		return false
	var exclude: Array[RID] = []
	if player is CollisionObject2D:
		exclude.append((player as CollisionObject2D).get_rid())
	var query := PhysicsRayQueryParameters2D.create(a, b, 1, exclude)
	var hit: Dictionary = state.intersect_ray(query)
	if hit.is_empty():
		return false
	# A wall exactly at the NPC face does not count as cover: only a hit
	# clearly in front of the target blocks the aim.
	return a.distance_to(hit["position"]) < a.distance_to(b) - 4.0


## One flat XZ quad pointing +X, UV-mapped 0..1 onto the SVG so the
## transparent tail sits at the player side and the opaque tip faces out.
static func _chevron_mesh() -> ArrayMesh:
	var mesh := ArrayMesh.new()
	var hx := GUIDE_LEN * 0.5
	var hz := GUIDE_WIDE * 0.5
	var verts := PackedVector3Array([
		Vector3(-hx, 0.0, -hz),
		Vector3(hx, 0.0, -hz),
		Vector3(hx, 0.0, hz),
		Vector3(-hx, 0.0, hz),
	])
	var normals := PackedVector3Array([
		Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP,
	])
	var uvs := PackedVector2Array([
		Vector2(0.0, 0.0),
		Vector2(1.0, 0.0),
		Vector2(1.0, 1.0),
		Vector2(0.0, 1.0),
	])
	# Two up-facing triangles (seen from +Y with the top-down camera).
	var idx := PackedInt32Array([0, 2, 1, 0, 3, 2])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = idx
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh
