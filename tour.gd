extends Node
## Screenshot tour: loads main.tscn, teleports the player to stops across
## the procedural island, captures the viewport to PNG, then quits.
## Run: Godot_v4.7.2-stable_win64.exe --path . res://tour.tscn --resolution 1280x720

const OUT_DIR := "tour_shots"
const STOPS := [
	{"name": "spawn_plaza", "pos": Vector2(0, 0), "zoom": 0.24},
	{"name": "spawn_wide", "pos": Vector2(0, 0), "zoom": 0.045},
	{"name": "downtown", "pos": Vector2(0, 0), "zoom": 0.060},
	{"name": "metropolitan_park", "pos": Vector2(-47000, -56500), "zoom": 0.09},
	{"name": "stadium", "pos": Vector2(20000, 72000), "zoom": 0.045},
	{"name": "road_circuit", "pos": Vector2(170000, -120000), "zoom": 0.030},
	{"name": "airport", "pos": Vector2(183000, -43000), "zoom": 0.055},
	{"name": "port", "pos": Vector2(-174000, 30000), "zoom": 0.060},
	{"name": "coast_south", "pos": Vector2(22483, 164634), "zoom": 0.11},
	{"name": "coast_north", "pos": Vector2(95012, -183647), "zoom": 0.11},
	{"name": "von_fair", "pos": Vector2(35000, 45000), "zoom": 0.06},
	{"name": "starlite_drivein", "pos": Vector2(100000, -65000), "zoom": 0.08},
	{"name": "seaview_resort", "pos": Vector2(95000, 118250), "zoom": 0.06},
	{"name": "prison", "pos": Vector2(18000, -82000), "zoom": 0.08},
	{"name": "outlets", "pos": Vector2(105000, 78000), "zoom": 0.06},
	{"name": "farm_belt", "pos": Vector2(-68000, 179000), "zoom": 0.040},
	{"name": "lake_district", "pos": Vector2(-70000, -150000), "zoom": 0.070},
]

var _main: Node = null


func _ready() -> void:
	DirAccess.make_dir_recursive_absolute("res://" + OUT_DIR)
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	await get_tree().process_frame
	await get_tree().process_frame
	var player := _main.get_node_or_null("Player")
	var city3d := _main.get_node_or_null("City3D")
	if player == null:
		push_error("tour: no Player")
		get_tree().quit(1)
		return
	player.set("input_enabled", false)
	if city3d != null:
		city3d.set("auto_cycle", false)
		city3d.set("time_of_day", 12.0)
	# Wait for the city build (the map is large; give it time instead of
	# guessing a frame count).
	var t0 := Time.get_ticks_msec()
	var deadline := t0 + 60000
	while city3d != null and not (city3d.get("_built") as bool) \
			and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	await get_tree().process_frame
	print("tour: build_wait_ms=", Time.get_ticks_msec() - t0)
	for s in STOPS:
		var pname: String = s["name"]
		player.global_position = s["pos"]
		player.velocity = Vector2.ZERO
		var cam := player.get_node_or_null("Camera2D") as Camera2D
		if cam != null:
			cam.zoom = Vector2(s["zoom"], s["zoom"])
			cam.position = Vector2.ZERO
			cam.reset_smoothing()
		# Let _follow_player catch up and the GPU finish the frame.
		for i in range(6):
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var img := get_viewport().get_texture().get_image()
		var path := "res://%s/%s.png" % [OUT_DIR, pname]
		var err := img.save_png(path)
		print("tour: shot ", pname, " pos=", s["pos"], " zoom=", s["zoom"], " err=", err)
	print("tour: done")
	get_tree().quit()
