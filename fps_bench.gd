extends Node
## FPS benchmark: loads main.tscn in a real (non-headless) window, teleports the
## player between representative spots on the shipped island and reports the
## average / 1%-low / worst frame rate at each one.
##
## Vsync and the engine FPS cap are switched off first, so the numbers show the
## frame budget the game actually leaves instead of the monitor refresh rate.
## Each spot is sampled only after a settle window, so traffic and pedestrians
## have time to spawn around the new position and the camera has caught up.
##
## Run (windowed — headless has no GPU and is rejected):
##   Godot_v4.7.2-stable_win64.exe --path . res://fps_bench.tscn
##   Godot_v4.7.2-stable_win64.exe --path . res://fps_bench.tscn -- --night
##
## Flags (everything after the standalone `--`):
##   --night            set time_of_day 0 instead of noon (streetlight pools +
##                      car headlights + rim lobes on, the expensive lit pass)
##   --seconds N        sampled seconds per spot (default 4.0)
##   --settle N         seconds to let a teleported view settle before sampling
##                      (default 3.5; traffic/pedestrians repopulate the view)
##   --warmup N         one-time shader/build warm-up seconds before spot #1 (default 3.0)
##   --width N          window width  (default 1280)
##   --height N         window height (default 720)
##   --json PATH        write the per-spot results as JSON (res:// or user://)
##   --verbose          print frame count / mean / min / max for each spot
##
## Frame times are the engine's own frame delta, recorded in `_process` for a
## fixed wall-clock window. Draw calls / objects / primitives come from the
## Performance monitors, averaged over the same frames.
##
## Traffic and pedestrians are randomized per run, so rerun before trusting a
## small delta. Keep the window focused (an occluded window still renders, but
## OS compositor behavior can skew timings) and don't move the mouse into the
## window: the player aims at the cursor.
##
## Note: launching through the Godot editor binary runs the project as a debug
## build, so an exported release build measures a few fps higher.

## Stops are chosen from the shipped `large_city.json` and verified to fall
## outside a building/prop footprint, so the player is never wedged inside
## collision while sampling. `spawn` is the real boot position.
const STOPS := [
	{"name": "spawn", "pos": Vector2(0, 0)},                   # civic square
	{"name": "downtown", "pos": Vector2(0, -8000)},            # densest tower cluster
	{"name": "downtown_east", "pos": Vector2(12000, -12000)},  # second office cluster
	{"name": "metropolitan_park", "pos": Vector2(-47000, -56500)}, # palm park
	{"name": "stadium", "pos": Vector2(20000, 72000)},         # stadium grounds
	{"name": "airport", "pos": Vector2(183000, -43000)},       # terminal / runway
	{"name": "road_circuit", "pos": Vector2(170000, -120000)}, # north-east circuit
	{"name": "coast_south", "pos": Vector2(22483, 164634)},    # Southhaven shoreline
	{"name": "coast_north", "pos": Vector2(95012, -183647)},   # Northwick shoreline
]

const BUILD_TIMEOUT_MS := 120000

var _main: Node = null
var _player: Node2D = null
var _city3d: Node = null
var _traffic: Node = null
var _peds: Node = null

var _time_of_day := 12.0
var _night := false
var _sample_secs := 4.0
var _settle_secs := 3.5
var _warmup_secs := 3.0
var _win_size := Vector2i(1280, 720)
var _json_path := ""
var _verbose := false
var _results: Array[Dictionary] = []


func _ready() -> void:
	_parse_args()
	if DisplayServer.get_name() == "headless":
		push_error("fps_bench: needs a real window; drop --headless.")
		get_tree().quit(2)
		return
	# Uncap the frame rate: with vsync on every measurement just reads the
	# monitor refresh (usually 60), which hides the real cost of a spot.
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	DisplayServer.window_set_size(_win_size)
	await get_tree().process_frame

	_main = load("res://main.tscn").instantiate()
	var load_t0 := Time.get_ticks_msec()
	add_child(_main)
	await get_tree().process_frame
	await get_tree().process_frame
	_player = _main.get_node_or_null("Player") as Node2D
	_city3d = _main.get_node_or_null("City3D")
	_traffic = _main.get_node_or_null("Traffic")
	_peds = _main.get_node_or_null("Pedestrians")
	if _player == null:
		push_error("fps_bench: main.tscn has no Player")
		get_tree().quit(1)
		return
	_player.set("input_enabled", false)
	if _city3d != null:
		_city3d.set("auto_cycle", false)
		_city3d.set("time_of_day", _time_of_day)

	_print_header()
	# main.tscn's City/City3D build synchronously on add_child; the wait still
	# covers a deferred build and gives a real load time to report.
	var deadline := load_t0 + BUILD_TIMEOUT_MS
	while _city3d != null and not bool(_city3d.get("_built")) \
			and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	if _city3d == null or not bool(_city3d.get("_built")):
		push_error("fps_bench: city build did not finish in %d ms" % BUILD_TIMEOUT_MS)
	print("city_build_ms=", Time.get_ticks_msec() - load_t0)
	# One-time warm-up at the first stop: build/compile the material and shader
	# variants the island uses before any sample, so spot #1 is not penalized by
	# a one-off first-draw hitch.
	_player.global_position = STOPS[0]["pos"]
	_player.velocity = Vector2.ZERO
	await _wait_secs(_warmup_secs)
	print("")
	print("%-14s %8s %7s %7s %7s %6s %7s %7s %6s %5s" % [
		"spot", "avg_fps", "1%low", "worst", "p50ms", "draw", "objs", "prims", "cars", "peds"])

	for s in STOPS:
		var sname: String = s["name"]
		var spos: Vector2 = s["pos"]
		_player.global_position = spos
		_player.velocity = Vector2.ZERO
		var cam := _player.get_node_or_null("Camera2D") as Camera2D
		if cam != null:
			cam.position = Vector2.ZERO
			cam.reset_smoothing()
		# Settle: camera catch-up, traffic/pedestrian respawn around the new
		# view, and a chance for the first-frame shader stutter to pass.
		await _wait_secs(_settle_secs)
		var r := await _sample_spot()
		r["name"] = sname
		r["pos"] = [spos.x, spos.y]
		_results.append(r)
		print("%-14s %8.1f %7.1f %7.1f %7.2f %6d %7d %6.2fM %6d %5d" % [
			sname, r["avg_fps"], r["low_1pct_fps"], r["worst_fps"],
			r["p50_ms"], int(r["draw_calls"]),
			int(r["objects"]), float(r["primitives"]) / 1e6,
			int(r["cars"]), int(r["peds"]),
		])
		if _verbose:
			print("  frames=%d eng_fps=%.1f mean=%.2fms min=%.2fms max=%.2fms fast=%d" % [
				int(r["frames"]), r["eng_fps"], 1000.0 / maxf(float(r["avg_fps"]), 0.001),
				r["min_ms"], r["max_ms"], int(r["fast_frames"]),
			])

	_print_summary()
	if _json_path != "":
		_write_json()
	print("fps_bench: done")
	get_tree().quit()


# ---------------------------------------------------------------- args / setup

func _parse_args() -> void:
	var args := OS.get_cmdline_user_args()
	var i := 0
	while i < args.size():
		var a := String(args[i])
		match a:
			"--night":
				_night = true
				_time_of_day = 0.0
			"--seconds":
				i += 1
				if i < args.size():
					_sample_secs = maxf(0.5, float(args[i]))
			"--settle":
				i += 1
				if i < args.size():
					_settle_secs = maxf(0.0, float(args[i]))
			"--warmup":
				i += 1
				if i < args.size():
					_warmup_secs = maxf(0.0, float(args[i]))
			"--width":
				i += 1
				if i < args.size():
					_win_size.x = maxi(320, int(args[i]))
			"--height":
				i += 1
				if i < args.size():
					_win_size.y = maxi(200, int(args[i]))
			"--json":
				i += 1
				if i < args.size():
					_json_path = String(args[i])
			"--verbose":
				_verbose = true
			_:
				push_warning("fps_bench: ignoring unknown arg '" + a + "'")
		i += 1


func _print_header() -> void:
	var renderer_name := "?"
	var api_version := "?"
	if RenderingServer.has_method("get_video_adapter_api_version"):
		api_version = String(RenderingServer.call("get_video_adapter_api_version"))
	renderer_name = "%s %s (%s)" % [
		RenderingServer.get_video_adapter_vendor(),
		RenderingServer.get_video_adapter_name(),
		api_version,
	]
	var mode := "night" if _night else "noon"
	print("=== Von City FPS benchmark ===")
	print("cpu=", OS.get_processor_name())
	print("gpu=", renderer_name)
	print("window=", _win_size.x, "x", _win_size.y,
		" vsync=off max_fps=0 time=", mode,
		" sample_s=", _sample_secs, " settle_s=", _settle_secs,
		" warmup_s=", _warmup_secs)


# ---------------------------------------------------------------- sampling

# Frame times are recorded in `_process` from the engine's own delta for a fixed
# wall-clock window. Do not poll `process_frame` in a coroutine for this: several
# resumes can land inside one rendered frame, which adds near-zero samples and
# skews the mean below the median.
var _sampling := false
var _deltas: Array[float] = []
var _draw_sum := 0.0
var _obj_sum := 0.0
var _prim_sum := 0.0


func _process(delta: float) -> void:
	if not _sampling:
		return
	_deltas.append(delta)
	_draw_sum += Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
	_obj_sum += Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)
	_prim_sum += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)


func _wait_secs(secs: float) -> void:
	if secs > 0.0:
		await get_tree().create_timer(secs).timeout


func _sample_spot() -> Dictionary:
	_deltas.clear()
	_draw_sum = 0.0
	_obj_sum = 0.0
	_prim_sum = 0.0
	_sampling = true
	await get_tree().create_timer(_sample_secs).timeout
	_sampling = false

	var n := _deltas.size()
	if n == 0:
		return {"avg_fps": 0.0, "low_1pct_fps": 0.0, "worst_fps": 0.0,
			"p50_ms": 0.0, "draw_calls": 0.0, "objects": 0.0,
			"primitives": 0.0, "frames": 0, "eng_fps": 0.0, "min_ms": 0.0,
			"max_ms": 0.0, "fast_frames": 0,
			"cars": _count_group("traffic_cars"),
			"peds": _count_group("pedestrians")}
	var ordered := _deltas.duplicate()
	ordered.sort()
	var total := 0.0
	var fast := 0
	for dt in ordered:
		total += dt
		if dt < 0.001:
			fast += 1
	# 1% low = average of the slowest 1% of frames (a steadier read than the
	# single worst frame, which is often a one-off hitch).
	var tail_n := maxi(1, int(round(float(n) * 0.01)))
	var tail_sum := 0.0
	for i in range(n - tail_n, n):
		tail_sum += ordered[i]
	var inv_n := 1.0 / float(n)
	return {
		"avg_fps": float(n) / total,
		"low_1pct_fps": float(tail_n) / tail_sum,
		"worst_fps": 1.0 / ordered[n - 1],
		"p50_ms": ordered[int(float(n) * 0.5)] * 1000.0,
		"min_ms": ordered[0] * 1000.0,
		"max_ms": ordered[n - 1] * 1000.0,
		"draw_calls": _draw_sum * inv_n,
		"objects": _obj_sum * inv_n,
		"primitives": _prim_sum * inv_n,
		"frames": n,
		"eng_fps": Engine.get_frames_per_second(),
		"fast_frames": fast,
		"cars": _count_group("traffic_cars"),
		"peds": _count_group("pedestrians"),
	}


func _count_group(group: String) -> int:
	var host: Node = _traffic if group == "traffic_cars" else _peds
	if host == null:
		return 0
	var count := 0
	for c in host.get_children():
		if c.is_in_group(group) and not c.is_queued_for_deletion():
			count += 1
	return count


# ---------------------------------------------------------------- reporting

func _print_summary() -> void:
	if _results.is_empty():
		return
	var sum_fps := 0.0
	var best: Dictionary = _results[0]
	var worst: Dictionary = _results[0]
	for r in _results:
		sum_fps += float(r["avg_fps"])
		if float(r["avg_fps"]) > float(best["avg_fps"]):
			best = r
		if float(r["avg_fps"]) < float(worst["avg_fps"]):
			worst = r
	print("")
	print("mean_avg_fps=", "%.1f" % (sum_fps / float(_results.size())),
		"  fastest=", best["name"], " (", "%.1f" % best["avg_fps"], ")",
		"  slowest=", worst["name"], " (", "%.1f" % worst["avg_fps"],
		" avg /", "%.1f" % worst["low_1pct_fps"], " 1% low)")


func _write_json() -> void:
	var payload := {
		"night": _night,
		"time_of_day": _time_of_day,
		"window": [_win_size.x, _win_size.y],
		"sample_secs": _sample_secs,
		"settle_secs": _settle_secs,
		"warmup_secs": _warmup_secs,
		"cpu": OS.get_processor_name(),
		"gpu": RenderingServer.get_video_adapter_name(),
		"results": _results,
	}
	var f := FileAccess.open(_json_path, FileAccess.WRITE)
	if f == null:
		push_error("fps_bench: cannot write " + _json_path)
		return
	f.store_string(JSON.stringify(payload, "  "))
	f.close()
	print("fps_bench: wrote ", _json_path)
