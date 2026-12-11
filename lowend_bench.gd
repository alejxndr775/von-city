extends Node
## Low-end benchmark: predicts how the game will run on a weak Chromebook-class
## device (the reference target is a Dell Chromebook 11 3120: Intel Celeron
## N2840, 2-4 GB shared DDR3L, Intel HD Graphics Bay Trail with 4 EUs,
## 1366x768 panel, WebGL2 through ANGLE).
##
## This machine cannot be made as slow as that hardware, so the harness does
## three things instead:
##   1. Runs the real game at the real target resolution (1366x768) and with
##      the quality preset the device would select, so the *scene* is
##      identical to what a Chromebook would draw.
##   2. Measures the CPU and GPU share of each frame separately (Godot's own
##      script/physics timers vs the remaining frame time) and scales each by a
##      documented hardware ratio, then reports the predicted frame time and
##      the PASS/WARN/FAIL verdict against a frame budget.
##   3. Checks the memory footprint against the device's realistic tab budget.
##
## The ratios are the calibration knobs, not measurement noise:
##   --cpu-scale  time multiplier for main-thread script work. The N2840's
##                PassMark single-thread score (~667) is ~0.18x a current
##                desktop core (0.15x sustained in a fanless chassis), so the
##                default is 6.0 (1/0.18 rounded up toward pessimism).
##   --gpu-scale  fill/shader-throughput multiplier. Bay Trail's 4 EUs at
##                311-792 MHz are roughly 1/6 to 1/8 of a modern iGPU, so the
##                default is 7.0.
## Override both after measuring your own dev machine with `--calibrate`.
##
## Usage (windowed; headless has no GPU and is rejected):
##   Godot_v4.7.2-stable_win64.exe --path . res://lowend_bench.tscn
##   ... res://lowend_bench.tscn -- --quality low --seconds 4
##   ... res://lowend_bench.tscn -- --simulate        # feel the target pacing
##   ... res://lowend_bench.tscn -- --cpu-scale 5 --gpu-scale 8
##
## Flags (after the standalone `--`):
##   --quality low|medium|high  preset to test (default: the profile the game
##                      would actually use — the saved title-screen choice,
##                      else auto-detection)
##   --seconds N        sampled seconds per spot (default 3.0)
##   --settle N         settle seconds after each teleport (default 2.5)
##   --warmup N         one-time warm-up seconds (default 2.5)
##   --width/--height   window size (defaults 1366x768 = the target panel)
##   --cpu-scale N      main-thread CPU time multiplier (default 6.0)
##   --gpu-scale N      GPU time multiplier (default 7.0)
##   --budget-fps N     pass threshold (default 30)
##   --tab-mb N         memory budget for the whole tab (default 1400)
##   --video-mb N       video-memory budget (default 96)
##   --json PATH        write the results as JSON
##   --simulate         after measuring, replay the worst spot with a synthetic
##                      delay that reproduces the predicted frame time, so you
##                      can feel the pacing and check input still responds
##   --calibrate        measure this machine's single-thread score and print
##                      the implied ratios, then exit
##   --verbose          print per-spot frame counts and raw monitors
##
## Read the result as a screening tool: it answers "would this build hit the
## budget on the target class, and which subsystem is over budget", not "this
## is exactly the fps on that laptop". Validate on the device with
## chrome://gpu before trusting a PASS.

const STOPS := [
	{"name": "spawn", "pos": Vector2(0, 0)},
	{"name": "downtown", "pos": Vector2(0, -8000)},
	{"name": "metropolitan_park", "pos": Vector2(-47000, -56500)},
	{"name": "port", "pos": Vector2(-174000, 30000)},
	{"name": "airport", "pos": Vector2(183000, -43000)},
]

const BUILD_TIMEOUT_MS := 180000

## Documented hardware ratios (see the header). The N2840 is ~0.18x a current
## desktop core on PassMark single-thread; treat sustained clocks (~2.0 GHz
## fanless) as 0.15-0.18x, i.e. a 6x time multiplier.
const CHROMEBOOK_CPU_SCALE := 6.0
## Bay Trail: 4 EUs, 16 FP32 lanes, 311-792 MHz, shared DDR3L bandwidth.
## ~1/6-1/8 of a modern iGPU for shader/fill work.
const CHROMEBOOK_GPU_SCALE := 7.0

var _main: Node = null
var _player: Node2D = null
var _city3d: Node = null
var _traffic: Node = null
var _peds: Node = null

var _sample_secs := 3.0
var _settle_secs := 2.5
var _warmup_secs := 2.5
var _win_size := Vector2i(1366, 768)
var _cpu_scale := CHROMEBOOK_CPU_SCALE
var _gpu_scale := CHROMEBOOK_GPU_SCALE
var _budget_fps := 30.0
var _tab_mb := 1400.0
var _video_mb := 96.0
var _json_path := ""
var _simulate := false
var _calibrate := false
var _verbose := false
var _results: Array[Dictionary] = []

# ---------------------------------------------------------------- sampling
var _sampling := false
var _deltas: Array[float] = []
var _proc_ms := 0.0
var _phys_ms := 0.0
var _draw := 0.0
var _objs := 0.0
var _prims := 0.0
var _frames := 0


func _ready() -> void:
	_parse_args()
	if DisplayServer.get_name() == "headless":
		push_error("lowend_bench: needs a real window; drop --headless.")
		get_tree().quit(2)
		return
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	DisplayServer.window_set_size(_win_size)
	await get_tree().process_frame

	_print_header()
	if _calibrate:
		_run_calibration()
		get_tree().quit()
		return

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
		push_error("lowend_bench: main.tscn has no Player")
		get_tree().quit(1)
		return
	_player.set("input_enabled", false)
	if _city3d != null:
		_city3d.set("auto_cycle", false)
		_city3d.set("time_of_day", 12.0)

	var deadline := load_t0 + BUILD_TIMEOUT_MS
	while _city3d != null and not bool(_city3d.get("_built")) \
			and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	print("city_build_ms=", Time.get_ticks_msec() - load_t0)
	_print_scene_budget()

	_player.global_position = STOPS[0]["pos"]
	_player.velocity = Vector2.ZERO
	await _wait_secs(_warmup_secs)
	print("")
	print("%-12s %7s %7s %7s %7s %6s %6s %5s %5s" % [
		"spot", "avg", "p50ms", "1%low", "draw", "prims", "cars", "peds", "mb"])

	var worst: Dictionary = {}
	for s in STOPS:
		var spos: Vector2 = s["pos"]
		_player.global_position = spos
		_player.velocity = Vector2.ZERO
		var cam := _player.get_node_or_null("Camera2D") as Camera2D
		if cam != null:
			cam.position = Vector2.ZERO
			cam.reset_smoothing()
		await _wait_secs(_settle_secs)
		var r := await _sample()
		r["name"] = s["name"]
		r["pos"] = [spos.x, spos.y]
		_results.append(r)
		if worst.is_empty() or float(r["p50_ms"]) > float(worst["p50_ms"]):
			worst = r
		print("%-12s %7.1f %7.2f %7.1f %6d %6.2fM %5d %5d %7.0f" % [
			s["name"], r["fps"], r["p50_ms"], r["low_1pct_fps"],
			int(r["draw_calls"]), float(r["primitives"]) / 1e6,
			int(r["cars"]), int(r["peds"]), r["static_mb"]])
		if _verbose:
			print("  raw: frames=%d proc=%.2fms phys=%.2fms prims=%.2fM objs=%d video=%.0fMB nodes=%d" % [
				r["frames"], r["proc_ms"], r["phys_ms"],
				float(r["primitives"]) / 1e6, int(r["objects"]),
				r["video_mb"], int(r["nodes"])])

	# Resolution split for the worst spot: the only honest way to separate the
	# resolution-independent cost (script, draw calls, vertex/shadow work: what
	# a weak CPU/driver struggles with) from the per-pixel cost (what a 4-EU GPU
	# struggles with). Runs last so it cannot disturb the per-spot numbers.
	await _measure_cost_split(worst)
	if _simulate:
		await _run_simulated(worst)
	if _json_path != "":
		_write_json(worst)
	print("lowend_bench: done")
	get_tree().quit()


## Sample the same view twice at different render scales and solve
##     frame_ms = base_ms + fill_ms_per_mpx * pixels
## for `base_ms` (resolution-independent) and `fill` (per-pixel). Godot's
## TIME_PROCESS/TIME_PHYSICS monitors cannot do this: the swap wait lands in
## the idle step, so they report the whole frame and cannot separate GPU work.
func _measure_cost_split(worst: Dictionary) -> void:
	if worst.is_empty():
		return
	_player.global_position = Vector2(float(worst["pos"][0]), float(worst["pos"][1]))
	_player.velocity = Vector2.ZERO
	await _wait_secs(0.8)

	var keep := QualitySettings.render_scale
	# Use a wide scale spread: at 150+ fps the frame is only a few ms, so a
	# narrow spread is swallowed by sampling noise.
	var hi := clampf(maxf(keep, 0.8), 0.2, 1.0)
	var lo := clampf(hi * 0.45, 0.2, 0.9)
	var keep_secs := _sample_secs
	_sample_secs = maxf(_sample_secs, 3.0)
	var hi_s := await _fill_sample(hi)
	await _wait_secs(0.5)
	var lo_s := await _fill_sample(lo)
	_sample_secs = keep_secs
	QualitySettings.set_render_scale(keep)
	await _wait_secs(0.4)

	# Pixel counts must be the ones each sample actually ran at (reading the
	# viewport after restoring the scale mixes two different resolutions into
	# the slope and exaggerates it).
	var t_hi := float(hi_s[0])
	var mpx_hi := float(hi_s[1])
	var t_lo := float(lo_s[0])
	var mpx_lo := float(lo_s[1])
	var fill := 0.0
	if mpx_hi - mpx_lo > 0.0001 and t_hi > t_lo:
		fill = (t_hi - t_lo) / (mpx_hi - mpx_lo)
	var base := maxf(t_hi - fill * mpx_hi, 0.0)
	var target_mpx := float(worst.get("pixels_mpx", mpx_hi))
	worst["base_ms"] = base
	worst["fill_ms_mpx"] = fill
	worst["est_cpu_ms"] = base * _cpu_scale
	worst["est_gpu_ms"] = fill * target_mpx * _gpu_scale
	worst["est_ms"] = float(worst["est_cpu_ms"]) + float(worst["est_gpu_ms"])
	worst["est_fps"] = 1000.0 / maxf(float(worst["est_ms"]), 0.001)
	print("")
	print("cost split @ ", worst["name"], " (target ", "%.2f" % target_mpx, " Mpx):",
		" base=", "%.2f" % base, "ms (resolution-independent)",
		"  fill=", "%.2f" % fill, "ms/Mpx  [measured ",
		"%.2f" % t_hi, "ms @ ", "%.2f" % mpx_hi, "Mpx, ",
		"%.2f" % t_lo, "ms @ ", "%.2f" % mpx_lo, "Mpx]")
	if absf(t_hi - t_lo) < 0.5:
		# Either the frame is CPU/vertex bound on this machine or the OS
		# compositor is quantizing to the refresh rate (8.33 / 16.67 ms). Then
		# `base` is only an upper bound; re-run with a bigger --width/--height so
		# the fill term rises above the quantisation.
		print("  note: resolution had no measurable effect at this frame cost;",
			" the split is an upper bound (engine/compositor frame cap or CPU-bound).")
	_print_verdict(worst)


## One sample at a fixed render scale. Returns [p50_ms, megapixels] measured
## while that scale is actually applied.
func _fill_sample(scale: float) -> Array:
	QualitySettings.set_render_scale(scale)
	# Let the content-scale resize land before sampling.
	await get_tree().process_frame
	await get_tree().process_frame
	await _wait_secs(0.6)
	var r := await _sample()
	return [float(r["p50_ms"]), float(r["pixels_mpx"])]


## Pixels actually rasterised for the current content scale.
func _render_pixels() -> float:
	var sz := get_viewport().get_visible_rect().size
	return maxf(sz.x * sz.y, 1.0)



# ---------------------------------------------------------------- args

func _parse_args() -> void:
	var args := OS.get_cmdline_user_args()
	var i := 0
	while i < args.size():
		var a := String(args[i])
		match a:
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
			"--cpu-scale":
				i += 1
				if i < args.size():
					_cpu_scale = maxf(0.1, float(args[i]))
			"--gpu-scale":
				i += 1
				if i < args.size():
					_gpu_scale = maxf(0.1, float(args[i]))
			"--budget-fps":
				i += 1
				if i < args.size():
					_budget_fps = maxf(1.0, float(args[i]))
			"--tab-mb":
				i += 1
				if i < args.size():
					_tab_mb = maxf(64.0, float(args[i]))
			"--video-mb":
				i += 1
				if i < args.size():
					_video_mb = maxf(8.0, float(args[i]))
			"--json":
				i += 1
				if i < args.size():
					_json_path = String(args[i])
			"--simulate":
				_simulate = true
			"--calibrate":
				_calibrate = true
			"--verbose":
				_verbose = true
			_:
				pass # --quality is consumed by quality.gd; ignore the rest
		i += 1


# ---------------------------------------------------------------- reporting

func _print_header() -> void:
	print("=== Von City low-end benchmark ===")
	print("cpu=", OS.get_processor_name(), " cores=", OS.get_processor_count())
	print("gpu=", RenderingServer.get_video_adapter_vendor(), " ",
		RenderingServer.get_video_adapter_name())
	var mem := OS.get_memory_info()
	print("ram_mb=", int(float(mem.get("physical", 0)) / 1048576.0),
		" quality=", QualitySettings.preset_name(),
		" detail=", QualitySettings.shader_detail,
		" render_scale=", QualitySettings.render_scale,
		" shadows=", QualitySettings.sun_shadows,
		" atlas=", QualitySettings.shadow_atlas)
	print("window=", _win_size.x, "x", _win_size.y,
		" vsync=off cpu_scale=", _cpu_scale, " gpu_scale=", _gpu_scale,
		" budget=", _budget_fps, "fps (", "%.1f" % (1000.0 / _budget_fps), "ms )")


## Static scene cost: how many batches/materials/meshes the build produced.
## This is the number that decides draw-call cost on weak drivers.
func _print_scene_budget() -> void:
	if _city3d == null:
		return
	var streets := _city3d.get_node_or_null("Streets")
	var towers := _city3d.get_node_or_null("Towers")
	var props := _city3d.get_node_or_null("Props")
	print("scene: streets_nodes=", _count_mesh_nodes(streets),
		" tower_nodes=", _count_mesh_nodes(towers),
		" prop_nodes=", _count_mesh_nodes(props),
		" avenue_lamps=", int((_city3d.get("_street_lamps") as Array).size() if _city3d.get("_street_lamps") != null else 0),
		" materials=", (_city3d.get("_mats") as Dictionary).size(),
		" flat_mats=", (_city3d.get("_flat_mats") as Dictionary).size(),
		" vcol_mats=", (_city3d.get("_cmats") as Dictionary).size(),
		" road_mats=", (_city3d.get("_road_mats") as Dictionary).size(),
		" prop_mats=", (_city3d.get("_prop_mats") as Dictionary).size())


func _count_mesh_nodes(root: Node) -> int:
	if root == null:
		return 0
	var n := 0
	for c in root.get_children():
		if c is GeometryInstance3D:
			n += 1
		elif c is Node:
			n += _count_mesh_nodes(c)
	return n


func _print_verdict(worst: Dictionary) -> void:
	var budget_ms := 1000.0 / _budget_fps
	var est := float(worst["est_ms"])
	var est_fps := 1000.0 / maxf(est, 0.001)
	print("")
	print("worst spot: ", worst["name"],
		"  measured=", "%.1f" % worst["fps"], "fps",
		"  -> predicted ", "%.1f" % est_fps, "fps on the target",
		" (", "%.1f" % est, "ms vs ", "%.1f" % budget_ms, "ms budget)")
	print("  cpu share ", "%.1f" % worst["est_cpu_ms"], "ms",
		"  gpu share ", "%.1f" % worst["est_gpu_ms"], "ms",
		"  dominant=", "cpu" if float(worst["est_cpu_ms"]) >= float(worst["est_gpu_ms"]) else "gpu")
	var verdict := "PASS"
	if est > budget_ms * 1.66:
		verdict = "FAIL"
	elif est > budget_ms:
		verdict = "WARN"
	var video_mb := float(worst["video_mb"])
	var mem_note := "ok"
	if float(worst["static_mb"]) > _tab_mb:
		mem_note = "OVER (%.0f MB > %.0f MB)" % [worst["static_mb"], _tab_mb]
	if video_mb > _video_mb:
		mem_note = "video OVER (%.0f MB > %.0f MB)" % [video_mb, _video_mb]
		# Desktop imports S3TC; the Web export also carries ETC2 (4bpp), which
		# is what a Chromebook will actually upload. Both are 4bpp, so the
		# number is comparable - a real overrun means the prop/actor SVG art at
		# SVG import scale 4.0 is the lever (halving the import scale quarters
		# this), not the export format.
		mem_note += " - prop/actor SVG art dominates; see AGENTS.md"
	print("  verdict: ", verdict, "   memory: ", mem_note,
		"   draws=", int(worst["draw_calls"]), " prims=", "%.2fM" % (float(worst["primitives"]) / 1e6))


# ---------------------------------------------------------------- sampling

func _process(delta: float) -> void:
	if not _sampling:
		return
	_deltas.append(delta)
	_proc_ms += Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	_phys_ms += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
	_draw += Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
	_objs += Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)
	_prims += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
	_frames += 1


func _sample() -> Dictionary:
	_deltas.clear()
	_proc_ms = 0.0
	_phys_ms = 0.0
	_draw = 0.0
	_objs = 0.0
	_prims = 0.0
	_frames = 0
	_sampling = true
	await get_tree().create_timer(_sample_secs).timeout
	_sampling = false

	var n := _deltas.size()
	if n == 0:
		return _empty_result()
	var ordered := _deltas.duplicate()
	ordered.sort()
	var total := 0.0
	for dt in ordered:
		total += dt
	var avg_ms := total * 1000.0 / float(n)
	var tail_n := maxi(1, int(round(float(n) * 0.01)))
	var tail := 0.0
	for i in range(n - tail_n, n):
		tail += ordered[i]
	var inv_n := 1.0 / float(n)

	# CPU vs GPU split. TIME_PROCESS covers every _process in the main loop and
	# TIME_PHYSICS_PROCESS the fixed step; what is left of the frame is spent
	# waiting on the renderer, so it stands in for GPU cost.
	var proc := _proc_ms * inv_n
	var phys := _phys_ms * inv_n
	var cpu_ms := proc + phys
	var gpu_ms := maxf(avg_ms - cpu_ms, 0.0)
	return {
		"fps": float(n) / total,
		"low_1pct_fps": float(tail_n) / maxf(tail, 0.0001),
		"p50_ms": ordered[int(float(n) * 0.5)] * 1000.0,
		"avg_ms": avg_ms,
		"proc_ms": proc,
		"phys_ms": phys,
		"draw_calls": _draw * inv_n,
		"objects": _objs * inv_n,
		"primitives": _prims * inv_n,
		"frames": n,
		"pixels_mpx": _render_pixels() / 1e6,
		"static_mb": Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0,
		"video_mb": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
		"nodes": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
		"cars": _count_group("traffic_cars", _traffic),
		"peds": _count_group("pedestrians", _peds),
	}


func _empty_result() -> Dictionary:
	return {"fps": 0.0, "low_1pct_fps": 0.0, "p50_ms": 0.0, "avg_ms": 0.0,
		"proc_ms": 0.0, "phys_ms": 0.0,
		"draw_calls": 0.0, "objects": 0.0, "primitives": 0.0, "frames": 0,
		"pixels_mpx": 0.0,
		"static_mb": 0.0, "video_mb": 0.0, "nodes": 0,
		"cars": 0, "peds": 0}


func _count_group(group: String, host: Node) -> int:
	if host == null:
		return 0
	var count := 0
	for c in host.get_children():
		if c.is_in_group(group) and not c.is_queued_for_deletion():
			count += 1
	return count


# ---------------------------------------------------------------- simulation

## Replay the worst spot with the predicted frame time injected as a synthetic
## delay. This does not change any measured result (it runs last); it exists so
## a developer can feel the target pacing and confirm the game is still
## responsive at that budget.
func _run_simulated(worst: Dictionary) -> void:
	var target_ms := float(worst["est_ms"])
	var extra_ms := maxf(target_ms - float(worst["avg_ms"]), 0.0)
	print("")
	print("simulating ", worst["name"], " at ", "%.1f" % target_ms,
		"ms/frame (+%.1fms injected)" % extra_ms)
	var t0 := Time.get_ticks_msec()
	var frames := 0
	_sampling = false
	while Time.get_ticks_msec() - t0 < 4000:
		if extra_ms > 0.0:
			OS.delay_usec(int(extra_ms * 1000.0))
		await get_tree().process_frame
		frames += 1
	var secs := float(Time.get_ticks_msec() - t0) / 1000.0
	print("simulated: ", "%.1f" % (float(frames) / maxf(secs, 0.001)), "fps over ",
		"%.1f" % secs, "s (target ", "%.1f" % (1000.0 / maxf(target_ms, 0.001)), "fps)")


# ---------------------------------------------------------------- calibration

## Deterministic single-thread workload. Not an official benchmark: it only
## needs to be stable enough to compare this machine with the documented
## reference (the N2840 scores ~0.18x a current desktop core on PassMark).
func _run_calibration() -> void:
	var score := _cpu_score()
	print("cpu_score=", "%.2f" % score, "  (Mops/s of the fixed mix)")
	# Reference: a current desktop core measures ~7.5 on this mix (measured on
	# an AMD Ryzen AI 7 350). PassMark puts the N2840 at 0.18x of that class, so
	# the implied linear time multiplier is 1/0.18 ~= 5.6; the default 6.0
	# rounds toward pessimism for the fanless chassis.
	var ratio := 7.5 / maxf(score, 0.001)
	print("implied_cpu_scale=", "%.2f" % ratio, " (linear, same-work comparison)")
	print("note: use --cpu-scale ", "%.1f" % maxf(ratio, 1.0), " for this machine,",
		" or keep the 6.0 default for the target device")


func _cpu_score() -> float:
	# ~20M iterations of the mix GDScript actually runs per frame: float math,
	# a Vector2 op, a comparison and an index write.
	var t0 := Time.get_ticks_usec()
	var acc := 0.0
	var v := Vector2(1.0, 0.5)
	var buf: PackedFloat32Array = PackedFloat32Array()
	buf.resize(256)
	var i := 0
	while i < 2000000:
		v = Vector2(v.x * 1.000001 + 0.5, v.y * 0.999999 - 0.25).normalized()
		acc += v.x * 1.5 - v.y * 0.75
		buf[i & 255] = acc
		if acc > 1e9:
			acc = 0.0
		i += 1
	var secs := float(Time.get_ticks_usec() - t0) / 1000000.0
	return 2000000.0 / maxf(secs, 0.000001) / 1e6


func _wait_secs(secs: float) -> void:
	if secs > 0.0:
		await get_tree().create_timer(secs).timeout


func _write_json(worst: Dictionary) -> void:
	var payload := {
		"cpu": OS.get_processor_name(),
		"gpu": RenderingServer.get_video_adapter_name(),
		"quality": QualitySettings.preset_name(),
		"shader_detail": QualitySettings.shader_detail,
		"render_scale": QualitySettings.render_scale,
		"window": [_win_size.x, _win_size.y],
		"cpu_scale": _cpu_scale,
		"gpu_scale": _gpu_scale,
		"budget_fps": _budget_fps,
		"worst": worst,
		"results": _results,
	}
	var f := FileAccess.open(_json_path, FileAccess.WRITE)
	if f == null:
		push_error("lowend_bench: cannot write " + _json_path)
		return
	f.store_string(JSON.stringify(payload, "  "))
	f.close()
	print("lowend_bench: wrote ", _json_path)
