class_name SkidMarks
extends Node2D
## Shared skidmark layer: dark fading tire trails left while cars drift or
## corner hard (see TrafficCar _tick_skids in car.gd).
##
## One instance lives as the first child of Traffic (layer_for creates it on
## demand), so marks sit in world space above the 2D road art but below the
## cars. Each skidding car owns a pair of Line2D strips (rear-left /
## rear-right); the car calls skid_step every physics frame while slipping
## and the manager auto-finalizes the pair once stepping stops. Finished
## strips linger, then fade out and free, with a cap so pile-ups can't grow
## unbounded geometry.

## Max live Line2D strips (2 per skidding car + fading). Oldest finished
## strips are dropped first when over budget.
const MAX_STRIPS := 160
## Points per strip before it rolls over into a fresh strip (keeps one
## Line2D from growing for a whole chase).
const STRIP_MAX_POINTS := 90
## Min travel between appended points (world px): filters jitter, keeps
## strips smooth without spamming vertices.
const POINT_GAP := 26.0
## Width of one tire mark (world px).
const LINE_WIDTH := 20.0
## A finished strip stays fully visible this long, then fades over FADE_TIME.
const HOLD_LIFE := 12.0
const FADE_TIME := 3.0
## Idle (no skid_step) before an active pair is finished automatically.
const IDLE_TIMEOUT := 0.35

var _active := {} # car Object -> {left: Line2D, right: Line2D, idle: float}
var _fading: Array = [] # [{line: Line2D, age: float}] oldest first


static func layer_for(host_parent: Node) -> SkidMarks:
	# Fetch (or create) the shared layer under the cars' parent. First
	# child so later siblings (the cars) draw on top of the marks.
	if host_parent == null:
		return null
	for c in host_parent.get_children():
		if c is SkidMarks:
			return c
	var layer := SkidMarks.new()
	layer.name = "SkidMarks"
	host_parent.add_child(layer)
	# set_owner keeps it out of the saved scene; move to back = under cars.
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
			or not is_instance_valid(e.get("left")) \
			or not is_instance_valid(e.get("right")):
		if not e.is_empty():
			_finish_locked(car)
		e = {
			"left": _new_strip(hard),
			"right": _new_strip(hard),
			"idle": 0.0,
		}
		_active[car] = e
	e["idle"] = 0.0
	_push_point(e["left"], to_local(left_global), hard)
	_push_point(e["right"], to_local(right_global), hard)
	# Roll over over-long strips so one endless drift doesn't build a
	# single giant Line2D; the old strip fades while the new one continues.
	for key in ["left", "right"]:
		var line := e[key] as Line2D
		if line != null and line.get_point_count() >= STRIP_MAX_POINTS:
			_fading.append({"line": line, "age": 0.0})
			var fresh := _new_strip(hard)
			# Continue without a gap: seed from the last point.
			if line.get_point_count() > 0:
				fresh.add_point(line.get_point_position(
					line.get_point_count() - 1))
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
		if not is_instance_valid(e.get("left")) \
				and not is_instance_valid(e.get("right")):
			done.append(car)
			continue
		e["idle"] = float(e.get("idle", 0.0)) + delta
		if float(e["idle"]) >= IDLE_TIMEOUT:
			done.append(car)
	for car in done:
		_finish_locked(car)
	var keep: Array = []
	for f in _fading:
		var line := (f as Dictionary).get("line") as Line2D
		if line == null or not is_instance_valid(line):
			continue
		(f as Dictionary)["age"] = float((f as Dictionary).get("age", 0.0)) \
			+ delta
		var age := float((f as Dictionary)["age"])
		if age >= HOLD_LIFE + FADE_TIME:
			line.queue_free()
			continue
		if age > HOLD_LIFE:
			var a := 1.0 - (age - HOLD_LIFE) / maxf(FADE_TIME, 0.01)
			var c := line.default_color
			c.a = line.get_meta("_base_a", 0.5) * clampf(a, 0.0, 1.0)
			line.default_color = c
		keep.append(f)
	_fading = keep


func _finish_locked(car) -> void:
	if not _active.has(car):
		return
	var e: Dictionary = _active[car]
	_active.erase(car)
	for key in ["left", "right"]:
		var line := e.get(key) as Line2D
		if line == null or not is_instance_valid(line):
			continue
		if line.get_point_count() < 2:
			line.queue_free()
			continue
		_fading.append({"line": line, "age": 0.0})
	_enforce_cap()


func _new_strip(hard: float) -> Line2D:
	var line := Line2D.new()
	line.width = LINE_WIDTH
	line.joint_mode = Line2D.LINE_JOINT_ROUND
	line.begin_cap_mode = Line2D.LINE_CAP_ROUND
	line.end_cap_mode = Line2D.LINE_CAP_ROUND
	line.antialiased = true
	var alpha := clampf(0.28 + 0.30 * hard, 0.15, 0.58)
	line.default_color = Color(0.07, 0.07, 0.08, alpha)
	line.set_meta("_base_a", alpha)
	# World-space points: the strip itself sits at the layer origin.
	line.position = Vector2.ZERO
	add_child(line)
	return line


func _push_point(line: Line2D, local: Vector2, hard: float) -> void:
	if line == null or not is_instance_valid(line):
		return
	var n := line.get_point_count()
	if n == 0:
		line.add_point(local)
		return
	var last := line.get_point_position(n - 1)
	if last.distance_to(local) < POINT_GAP:
		# Still refresh opacity so a sustained slide darkens in.
		var c := line.default_color
		var target := clampf(0.28 + 0.30 * hard, 0.15, 0.58)
		c.a = maxf(c.a, target * 0.85)
		line.default_color = c
		line.set_meta("_base_a", maxf(float(line.get_meta("_base_a", c.a)), c.a))
		return
	line.add_point(local)


func _enforce_cap() -> void:
	# Drop oldest finished strips first; never kill a car's live pair.
	while _total_strips() > MAX_STRIPS and not _fading.is_empty():
		var f: Dictionary = _fading.pop_front()
		var line := f.get("line") as Line2D
		if line != null and is_instance_valid(line):
			line.queue_free()


func _total_strips() -> int:
	var n := _fading.size()
	for car in _active.keys():
		if _active[car] is Dictionary:
			n += 2
	return n
