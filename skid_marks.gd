class_name SkidMarks
extends Node2D
## Shared skidmark layer: dark fading tire trails left while cars drift or
## corner hard (see TrafficCar _tick_skids in car.gd).
##
## The trails are real 3D quads lying just above the asphalt, NOT 2D
## Line2Ds: Godot draws the 2D canvas over the whole 3D viewport, and the
## cars are 3D twins, so a 2D trail always painted on top of them. The
## manager still lives under Traffic (one per traffic system), but its
## visible geometry hangs off City3D in world coordinates, where depth
## testing puts the marks under the cars and hides them behind buildings.
##
## Each skidding car owns a pair of strips (rear-left / rear-right). A strip
## is a MultiMesh of flat unit quads, one per trail segment: appending a
## point is O(1), and each strip stays a single draw call. Finished strips
## linger, then fade out and free, with a cap so pile-ups can't grow
## unbounded geometry.

## Max live strips (2 per skidding car + fading). Oldest finished strips
## are dropped first when over budget.
const MAX_STRIPS := 160
## Points per strip before it rolls over into a fresh strip (keeps one
## MultiMesh from growing for a whole chase).
const STRIP_MAX_POINTS := 90
## Min travel between appended points (world px): filters jitter, keeps
## strips smooth without spamming vertices.
const POINT_GAP := 26.0
## Width of one tire mark (world px).
const LINE_WIDTH := 20.0
## Height of the mark quads above grade. City3D lays road asphalt flush
## with the ground at ROAD_Y_BASE (2) + ROAD_STACK_BUDGET (8) and crosswalk
## paint +4, so 18 clears every grade paint while staying far below the
## actor quads (ActorMirror3D base_y 70 + z*2.5) and under the raised
## sidewalk curb. Grade-only like the rest of the 3D presentation (actor
## twins also ignore road layers).
const MARK_Y := 18.0
## A finished strip stays fully visible this long, then fades over FADE_TIME.
const HOLD_LIFE := 12.0
const FADE_TIME := 3.0
## Idle (no skid_step) before an active pair is finished automatically.
const IDLE_TIMEOUT := 0.35

const MARK_COLOR := Color(0.07, 0.07, 0.08)
const MAX_SEGMENTS := STRIP_MAX_POINTS - 1

static var _unit_quad: QuadMesh = null

var _active := {} # car Object -> {left: Dictionary, right: Dictionary, idle: float}
var _fading: Array = [] # [{strip: Dictionary, age: float}] oldest first
var _root3d: Node3D = null # world-space holder under City3D


static func layer_for(host_parent: Node) -> SkidMarks:
	# Fetch (or create) the shared layer under the cars' parent. The manager
	# itself draws nothing; _ensure_root3d() puts the visible strips in the
	# 3D world (see the header).
	if host_parent == null:
		return null
	for c in host_parent.get_children():
		if c is SkidMarks:
			return c
	var layer := SkidMarks.new()
	layer.name = "SkidMarks"
	host_parent.add_child(layer)
	# Keep it out of the saved scene; it owns no visible 2D content.
	host_parent.move_child(layer, 0)
	return layer


func skid_step(car, left_global: Vector2, right_global: Vector2,
		hard: float = 0.6) -> void:
	# NOTE: `car` is deliberately untyped: freed cars linger as dict keys
	# and passing them to a typed Object parameter throws, while
	# is_instance_valid still handles them fine.
	# Append one sample per rear wheel while the car slips. `hard` 0..1
	# scales the mark opacity (gentle cornering = faint, big slide = dark).
	if car == null or not is_instance_valid(car):
		return
	if not is_inside_tree():
		return
	var e: Dictionary = _active.get(car, {})
	if e.is_empty() \
			or not _strip_valid(e.get("left")) \
			or not _strip_valid(e.get("right")):
		if not e.is_empty():
			_finish_locked(car)
		e = {
			"left": _new_strip(hard),
			"right": _new_strip(hard),
			"idle": 0.0,
		}
		_active[car] = e
	e["idle"] = 0.0
	_push_point(e["left"], left_global, hard)
	_push_point(e["right"], right_global, hard)
	# Roll over over-long strips so one endless drift doesn't build a
	# single giant MultiMesh; the old strip fades while the new one
	# continues from its last point (no visible gap).
	for key in ["left", "right"]:
		var strip: Dictionary = e[key]
		if int(strip.get("count", 0)) >= MAX_SEGMENTS:
			_fading.append({"strip": strip, "age": 0.0})
			var fresh := _new_strip(hard)
			_push_point(fresh, strip.get("last", Vector2.ZERO), hard)
			e[key] = fresh
	_enforce_cap()


func forget(car) -> void:
	# Car is going away (or wants its marks finished now): move its pair
	# to the fading list instead of leaking active strips. Untyped for
	# the same freed-key reason as skid_step.
	_finish_locked(car)


func _process(delta: float) -> void:
	# Idle active pairs out, then age fading strips toward free.
	var done: Array = []
	for car in _active.keys():
		if car == null or not is_instance_valid(car):
			done.append(car)
			continue
		var e: Dictionary = _active[car]
		if not _strip_valid(e.get("left")) \
				and not _strip_valid(e.get("right")):
			done.append(car)
			continue
		e["idle"] = float(e.get("idle", 0.0)) + delta
		if float(e["idle"]) >= IDLE_TIMEOUT:
			done.append(car)
	for car in done:
		_finish_locked(car)
	var keep: Array = []
	for f in _fading:
		var strip: Dictionary = (f as Dictionary).get("strip", {})
		var mmi := strip.get("mmi") as MultiMeshInstance3D
		if mmi == null or not is_instance_valid(mmi):
			continue
		(f as Dictionary)["age"] = float((f as Dictionary).get("age", 0.0)) \
			+ delta
		var age := float((f as Dictionary)["age"])
		if age >= HOLD_LIFE + FADE_TIME:
			mmi.queue_free()
			continue
		if age > HOLD_LIFE:
			var a := 1.0 - (age - HOLD_LIFE) / maxf(FADE_TIME, 0.01)
			var mat := strip.get("mat") as StandardMaterial3D
			if mat != null and is_instance_valid(mat):
				var c := mat.albedo_color
				c.a = float(strip.get("base_a", 0.5)) \
					* clampf(a, 0.0, 1.0)
				mat.albedo_color = c
		keep.append(f)
	_fading = keep


func _finish_locked(car) -> void:
	if not _active.has(car):
		return
	var e: Dictionary = _active[car]
	_active.erase(car)
	for key in ["left", "right"]:
		var strip: Dictionary = e.get(key, {})
		if not _strip_valid(strip):
			continue
		if int(strip.get("count", 0)) < 1:
			# A lone sample makes no trail (old Line2D rule: <2 points).
			(strip["mmi"] as MultiMeshInstance3D).queue_free()
			continue
		_fading.append({"strip": strip, "age": 0.0})
	_enforce_cap()


func _new_strip(hard: float) -> Dictionary:
	# One MultiMeshInstance3D per trail: instance N is one segment quad.
	var alpha := _alpha_for(hard)
	var mat := StandardMaterial3D.new()
	# Unshaded keeps the old flat Line2D read and avoids paying for lit
	# transparent geometry on every skidding car.
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_MIX
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.albedo_color = Color(MARK_COLOR.r, MARK_COLOR.g, MARK_COLOR.b, alpha)

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = _quad_mesh()
	mm.instance_count = MAX_SEGMENTS
	mm.visible_instance_count = 0

	var mmi := MultiMeshInstance3D.new()
	mmi.name = "SkidStrip"
	mmi.multimesh = mm
	mmi.material_override = mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Segments are written in world coordinates while the instance stays at
	# the origin, so the AABB is grown with the trail in _push_point (a
	# default local AABB would cull the whole strip).
	mmi.custom_aabb = AABB(Vector3.ZERO, Vector3.ONE)
	_ensure_root3d().add_child(mmi)
	return {"mmi": mmi, "mm": mm, "mat": mat, "last": Vector2.ZERO,
		"count": 0, "started": false, "base_a": alpha,
		"lo": Vector2(INF, INF), "hi": Vector2(-INF, -INF)}


func _quad_mesh() -> QuadMesh:
	# Shared unit plane in local XY (normal +Z); instance bases lay it flat.
	if _unit_quad == null:
		_unit_quad = QuadMesh.new()
		_unit_quad.size = Vector2.ONE
	return _unit_quad


func _push_point(strip: Dictionary, p: Vector2, hard: float) -> void:
	var mmi := strip.get("mmi") as MultiMeshInstance3D
	if mmi == null or not is_instance_valid(mmi):
		return
	var base_a := maxf(float(strip.get("base_a", 0.0)), _alpha_for(hard))
	strip["base_a"] = base_a
	_set_alpha(strip, base_a)
	# Keep the strip's AABB tight around the trail it has actually drawn. The
	# old world-spanning box kept every strip submitted (and, once a car had
	# skidded, up to MAX_STRIPS of them) wherever the camera was.
	var lo: Vector2 = strip.get("lo", Vector2(INF, INF))
	var hi: Vector2 = strip.get("hi", Vector2(-INF, -INF))
	lo = lo.min(p)
	hi = hi.max(p)
	strip["lo"] = lo
	strip["hi"] = hi
	mmi.custom_aabb = AABB(
		Vector3(lo.x - LINE_WIDTH, MARK_Y - 20.0, lo.y - LINE_WIDTH),
		Vector3(hi.x - lo.x + LINE_WIDTH * 2.0, 40.0,
			hi.y - lo.y + LINE_WIDTH * 2.0))
	if not bool(strip.get("started", false)):
		strip["last"] = p
		strip["started"] = true
		return
	var last: Vector2 = strip["last"]
	var d := p - last
	var dist := d.length()
	if dist < POINT_GAP:
		# Still refresh opacity so a sustained slide darkens in.
		return
	var count := int(strip.get("count", 0))
	if count >= MAX_SEGMENTS:
		return
	# One flat quad per segment: local X runs along the trail length, local
	# Y is the tire width, local Z is world up (so +Z = +Y after the basis).
	var dir := d / dist
	var x_axis := Vector3(dir.x, 0.0, dir.y) * dist
	var y_axis := Vector3(dir.y, 0.0, -dir.x) * LINE_WIDTH
	var mid := (last + p) * 0.5
	var mm := strip["mm"] as MultiMesh
	mm.set_instance_transform(count, Transform3D(
		Basis(x_axis, y_axis, Vector3.UP),
		Vector3(mid.x, MARK_Y, mid.y)))
	mm.visible_instance_count = count + 1
	strip["count"] = count + 1
	strip["last"] = p


func _ensure_root3d() -> Node3D:
	if _root3d != null and is_instance_valid(_root3d):
		return _root3d
	var city3d: Node = null
	var host := get_parent()
	if host != null and host.get_parent() != null:
		city3d = host.get_parent().get_node_or_null("City3D")
	if city3d == null and is_inside_tree() \
			and get_tree().current_scene != null:
		city3d = get_tree().current_scene.get_node_or_null("City3D")
	var root := Node3D.new()
	root.name = "SkidMarks3D"
	# Segments are stored in world coordinates, so ignore any parent
	# transform on the holder.
	root.top_level = true
	if city3d is Node3D:
		(city3d as Node3D).add_child(root)
	else:
		add_child(root)
	_root3d = root
	return root


func _strip_valid(strip) -> bool:
	if not (strip is Dictionary):
		return false
	var mmi := (strip as Dictionary).get("mmi") as MultiMeshInstance3D
	return mmi != null and is_instance_valid(mmi)


func _set_alpha(strip: Dictionary, alpha: float) -> void:
	var mat := strip.get("mat") as StandardMaterial3D
	if mat == null or not is_instance_valid(mat):
		return
	var c := mat.albedo_color
	c.a = alpha
	mat.albedo_color = c


func _alpha_for(hard: float) -> float:
	return clampf(0.28 + 0.30 * hard, 0.15, 0.58)


func _enforce_cap() -> void:
	# Drop oldest finished strips first; never kill a car's live pair.
	while _total_strips() > MAX_STRIPS and not _fading.is_empty():
		var f: Dictionary = _fading.pop_front()
		var strip: Dictionary = f.get("strip", {})
		var mmi := strip.get("mmi") as MultiMeshInstance3D
		if mmi != null and is_instance_valid(mmi):
			mmi.queue_free()


func _total_strips() -> int:
	var n := _fading.size()
	for car in _active.keys():
		if _active[car] is Dictionary:
			n += 2
	return n
