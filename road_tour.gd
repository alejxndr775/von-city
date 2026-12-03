extends Node
## Road-connection screenshot tour: load main.tscn, park the player at
## known problem spots, capture the viewport to PNG, then quit.
## Run: Godot_v4.7.2-stable_win64.exe --path . res://road_tour.tscn --resolution 1600x900 -- <out_dir>

const STOPS := [
	{"name": "civic_square", "pos": Vector2(0, 0), "zoom": 0.24},
	{"name": "downtown_wide", "pos": Vector2(0, 0), "zoom": 0.06},
	{"name": "downtown_core", "pos": Vector2(12000, -12000), "zoom": 0.18},
	{"name": "downtown_blocks", "pos": Vector2(-18000, 16000), "zoom": 0.22},
	{"name": "metropolitan_park", "pos": Vector2(-47000, -56500), "zoom": 0.10},
	{"name": "highway_east", "pos": Vector2(139359, 6808), "zoom": 0.045},
	{"name": "highway_south", "pos": Vector2(-11478, 125133), "zoom": 0.050},
	{"name": "stadium", "pos": Vector2(20000, 72000), "zoom": 0.12},
	{"name": "estate_northeast", "pos": Vector2(100000, -65000), "zoom": 0.10},
	{"name": "port", "pos": Vector2(-174000, 30000), "zoom": 0.07},
	{"name": "airport", "pos": Vector2(183000, -43000), "zoom": 0.07},
	{"name": "road_circuit", "pos": Vector2(170000, -120000), "zoom": 0.06},
	{"name": "southhaven", "pos": Vector2(22483, 164634), "zoom": 0.11},
	{"name": "northwick", "pos": Vector2(95012, -183647), "zoom": 0.11},
	{"name": "von_fair", "pos": Vector2(35000, 45000), "zoom": 0.10},
	{"name": "starlite_drivein", "pos": Vector2(100000, -65000), "zoom": 0.10},
	{"name": "seaview_resort", "pos": Vector2(95000, 118250), "zoom": 0.10},
	{"name": "prison", "pos": Vector2(18000, -82000), "zoom": 0.10},
	{"name": "outlets", "pos": Vector2(105000, 78000), "zoom": 0.10},
	{"name": "farm_belt", "pos": Vector2(-68000, 179000), "zoom": 0.045},
	{"name": "lake_district", "pos": Vector2(-70000, -150000), "zoom": 0.08},
]

var _main: Node = null


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var out_dir := "road_shots"
	if args.size() > 0:
		out_dir = String(args[0])
	DirAccess.make_dir_recursive_absolute("res://" + out_dir)
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	await get_tree().process_frame
	await get_tree().process_frame
	# A hidden pause overlay would freeze every teleport when an unattended
	# tour window loses focus, leaving every captured frame at the spawn view.
	get_tree().paused = false
	var pause_menu: Control = _main.get("pause_menu") as Control
	if pause_menu != null:
		pause_menu.call("set_enabled", false)
	var player := _main.get_node_or_null("Player")
	var city3d := _main.get_node_or_null("City3D")
	var hud := _main.get_node_or_null("HUD")
	if hud != null:
		(hud as CanvasLayer).visible = false
	if player == null:
		push_error("road_tour: no Player")
		get_tree().quit(1)
		return
	player.set("input_enabled", false)
	if city3d != null:
		city3d.set("auto_cycle", false)
		city3d.set("time_of_day", 12.0)
	var t0 := Time.get_ticks_msec()
	var deadline := t0 + 90000
	while city3d != null and not bool(city3d.get("_built")) \
			and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	await get_tree().process_frame
	print("road_tour: build_wait_ms=", Time.get_ticks_msec() - t0)
	get_tree().paused = false
	if pause_menu != null:
		pause_menu.call("set_enabled", false)
	# Let traffic populate around the spawn area before the wide shot.
	for i in range(240):
		await get_tree().process_frame
	for s in STOPS:
		# main._finish_loading() re-enables the pause menu after the city build;
		# keep an unattended tour unpaused at every stop as well as at startup.
		get_tree().paused = false
		if pause_menu != null:
			pause_menu.call("set_enabled", false)
		var pname: String = s["name"]
		player.global_position = s["pos"]
		player.velocity = Vector2.ZERO
		var cam := player.get_node_or_null("Camera2D") as Camera2D
		if cam != null:
			cam.zoom = Vector2(s["zoom"], s["zoom"])
			cam.position = Vector2.ZERO
			cam.reset_smoothing()
		for i in range(8):
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var img := get_viewport().get_texture().get_image()
		var path := "res://%s/%s.png" % [out_dir, pname]
		var err := img.save_png(path)
		print("road_tour: shot ", pname, " pos=", player.global_position,
			" cam_pos=", (cam.position if cam != null else Vector2.ZERO),
			" zoom=", (cam.zoom.x if cam != null else 0.0), " err=", err)
	print("road_tour: done")
	get_tree().quit()
