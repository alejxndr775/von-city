extends Node
## TEMPORARY perf bisect probe. Loads main.tscn in a real window, freezes traffic
## and pedestrians and parks the player, then re-samples the frame rate with one
## rendering feature disabled at a time. The static scene keeps the comparison
## honest (traffic used to shove the idle player around, which moved the camera
## and changed the visible content mid-run).
##
##   Godot_v4.7.2-stable_win64.exe --path . res://_perf_probe.tscn -- [--pos X Y] [--seconds N]

var _main: Node = null
var _player: Node2D = null
var _city3d: Node = null
var _sun: DirectionalLight3D = null

var _pos := Vector2(-47000, -56500) # metropolitan_park: densest prop view
var _secs := 2.5
var _only := "" # --config LABEL: run a single bisect config

var _sampling := false
var _deltas: PackedFloat64Array = PackedFloat64Array()
var _draw := 0.0
var _prims := 0.0
var _objs := 0.0
var _n := 0
var _saved_rims := {}
var _saved_aabbs := {}


func _process(delta: float) -> void:
	if not _sampling:
		return
	_deltas.append(delta)
	_draw += Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
	_prims += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
	_objs += Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)
	_n += 1


func _parse() -> void:
	var args := OS.get_cmdline_user_args()
	var i := 0
	while i < args.size():
		match args[i]:
			"--pos":
				_pos = Vector2(float(args[i + 1]), float(args[i + 2]))
				i += 2
			"--seconds":
				_secs = float(args[i + 1])
				i += 1
			"--config":
				_only = String(args[i + 1])
				i += 1
			"--quality":
				# Consumed by quality.gd; ignore the value here so the probe can
				# run against a preset without warning about an unknown arg.
				i += 1
			_:
				push_warning("_perf_probe: unknown arg " + str(args[i]))
		i += 1


func _ready() -> void:
	_parse()
	if DisplayServer.get_name() == "headless":
		push_error("_perf_probe: needs a window")
		get_tree().quit(2)
		return
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	DisplayServer.window_set_size(Vector2i(1280, 720))
	await get_tree().process_frame

	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	await get_tree().process_frame
	await get_tree().process_frame
	_player = _main.get_node_or_null("Player") as Node2D
	_city3d = _main.get_node_or_null("City3D")
	_player.set("input_enabled", false)
	_city3d.set("auto_cycle", false)
	_city3d.set("time_of_day", 12.0)
	var deadline := Time.get_ticks_msec() + 120000
	while _city3d != null and not bool(_city3d.get("_built")) \
			and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame

	_sun = _city3d.get_node_or_null("Sun") as DirectionalLight3D
	# Freeze the world: no traffic, no pedestrians, no 3D actor twins. The probe
	# then only varies City3D's rendering, which is what it reports on.
	(_main.get_node("Traffic") as Node).set_process(false)
	(_main.get_node("Pedestrians") as Node).set_process(false)
	for n in _main.find_children("*", "Node3D", true, false):
		if n == _city3d or _city3d.is_ancestor_of(n):
			continue
		(n as Node3D).visible = false
	_player.global_position = _pos
	_player.velocity = Vector2.ZERO
	await _wait(2.0)

	print("")
	print("=== perf bisect (static) @ ", _pos, " secs=", _secs, " ===")
	print("config                        fps    p50ms   draw   prims   objs")
	await _measure("baseline #1", func() -> void: pass, func() -> void: pass)

	await _measure("prop rim pass off",
		func() -> void: _props_rim(false),
		func() -> void: _props_rim(true))

	await _measure("prop shadows off",
		func() -> void: _set_cast("Props", GeometryInstance3D.SHADOW_CASTING_SETTING_OFF),
		func() -> void: _set_cast("Props", GeometryInstance3D.SHADOW_CASTING_SETTING_ON))

	await _measure("props: old world aabb",
		func() -> void: _props_old_aabb(true),
		func() -> void: _props_old_aabb(false))

	await _measure("props hidden",
		func() -> void: _city3d.get_node("Props").visible = false,
		func() -> void: _city3d.get_node("Props").visible = true)

	await _measure("baseline #2", func() -> void: pass, func() -> void: pass)

	await _measure("shadow atlas 2048",
		func() -> void: RenderingServer.directional_shadow_atlas_set_size(2048, true),
		func() -> void: RenderingServer.directional_shadow_atlas_set_size(4096, true))

	await _measure("shadow atlas 1024",
		func() -> void: RenderingServer.directional_shadow_atlas_set_size(1024, true),
		func() -> void: RenderingServer.directional_shadow_atlas_set_size(4096, true))

	await _measure("sun shadows off",
		func() -> void: _sun.shadow_enabled = false,
		func() -> void: _sun.shadow_enabled = true)

	await _measure("street shadows off",
		func() -> void: _set_cast_many(["Streets", "Towers"], GeometryInstance3D.SHADOW_CASTING_SETTING_OFF),
		func() -> void: _set_cast_many(["Streets", "Towers"], GeometryInstance3D.SHADOW_CASTING_SETTING_ON))

	await _measure("streets hidden",
		func() -> void: _set_visible_many(["Streets", "Towers"], false),
		func() -> void: _set_visible_many(["Streets", "Towers"], true))

	await _measure("ground hidden",
		func() -> void: _city3d.get_node("Ground").visible = false,
		func() -> void: _city3d.get_node("Ground").visible = true)

	await _measure("baseline #3", func() -> void: pass, func() -> void: pass)

	print("=== done ===")
	get_tree().quit()


func _props_old_aabb(on: bool) -> void:
	# Reproduce the pre-fix batching: one AABB spanning the whole world on
	# every prop batch, i.e. no frustum culling at all.
	var root := _city3d.get_node_or_null("Props")
	if root == null:
		return
	for n in root.find_children("*", "MultiMeshInstance3D", true, false):
		var mi := n as MultiMeshInstance3D
		if on:
			_saved_aabbs[mi] = mi.custom_aabb
			mi.custom_aabb = AABB(
				Vector3(-400000.0, -500.0, -400000.0),
				Vector3(800000.0, 4000.0, 800000.0))
		elif _saved_aabbs.has(mi):
			mi.custom_aabb = _saved_aabbs[mi]


func _props_rim(on: bool) -> void:
	var mats: Dictionary = _city3d.get("_prop_mats")
	for k in mats.keys():
		var m := mats[k] as StandardMaterial3D
		if m == null:
			continue
		if not on:
			if m.next_pass != null:
				_saved_rims[k] = m.next_pass
			m.next_pass = null
		elif _saved_rims.has(k):
			m.next_pass = _saved_rims[k]


func _set_cast(node_name: String, mode: int) -> void:
	var root := _city3d.get_node_or_null(node_name)
	if root == null:
		return
	for n in root.find_children("*", "GeometryInstance3D", true, false):
		(n as GeometryInstance3D).cast_shadow = mode


func _set_cast_many(node_names: Array, mode: int) -> void:
	for n in node_names:
		_set_cast(String(n), mode)


func _set_visible_many(node_names: Array, on: bool) -> void:
	for n in node_names:
		var root := _city3d.get_node_or_null(String(n))
		if root != null:
			root.visible = on


func _measure(label: String, off: Callable, on: Callable) -> void:
	if _only != "" and not label.begins_with(_only):
		return
	_player.global_position = _pos
	_player.velocity = Vector2.ZERO
	off.call()
	await _wait(0.4)
	_deltas.clear()
	_draw = 0.0
	_prims = 0.0
	_objs = 0.0
	_n = 0
	_sampling = true
	await _wait(_secs)
	_sampling = false
	on.call()
	await get_tree().process_frame

	var sum := 0.0
	for d in _deltas:
		sum += d
	var fps := 0.0
	var p50 := 0.0
	if _n > 0 and sum > 0.0:
		fps = float(_n) / sum
		var sorted := _deltas.duplicate()
		sorted.sort()
		p50 = sorted[int(sorted.size() * 0.5)] * 1000.0
	print("%-28s %6.1f %6.1f %6.0f %7.0f %6.0f" % [
		label, fps, p50,
		_draw / max(1.0, float(_n)), _prims / max(1.0, float(_n)),
		_objs / max(1.0, float(_n))])


func _wait(secs: float) -> void:
	await get_tree().create_timer(secs).timeout
