extends Node
## Screenshot tour: loads main.tscn, teleports the player to stops across
## the Detroit map, captures the viewport to PNG, then quits.
## Run: Godot_v4.7.2-stable_win64.exe --path . res://tour.tscn --resolution 1280x720

const OUT_DIR := "tour_shots"
const STOPS := [
	{"name": "center_campus", "pos": Vector2(0, 0), "zoom": 0.296},
	{"name": "center_wide", "pos": Vector2(0, 0), "zoom": 0.03},
	{"name": "nw", "pos": Vector2(-40000, -25000), "zoom": 0.296},
	{"name": "ne", "pos": Vector2(35000, -25000), "zoom": 0.296},
	{"name": "sw", "pos": Vector2(-40000, 25000), "zoom": 0.296},
	{"name": "se", "pos": Vector2(35000, 25000), "zoom": 0.296},
	{"name": "west_wide", "pos": Vector2(-45000, 0), "zoom": 0.05},
	{"name": "east_wide", "pos": Vector2(40000, 0), "zoom": 0.05},
	{"name": "fold", "pos": Vector2(-38200, 21900), "zoom": 0.296},
	{"name": "fold_wide", "pos": Vector2(-39500, 24500), "zoom": 0.05},
	{"name": "band", "pos": Vector2(3000, -5400), "zoom": 0.296},
	{"name": "avenue", "pos": Vector2(0, -5000), "zoom": 0.296},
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
	# Wait for the city build (Detroit: 790 roads, junction search is slow).
	var t0 := Time.get_ticks_msec()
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
