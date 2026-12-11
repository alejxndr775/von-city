extends Node
## One-shot screenshot of main.tscn for road debugging.
## Run: Godot --path . res://quick_shot.tscn -- <x> <y> <zoom> <out_png>

var _main: Node = null


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var px := 0.0
	var py := -8000.0
	var zoom := 1.0
	var out := "quick.png"
	if args.size() >= 4:
		px = float(args[0])
		py = float(args[1])
		zoom = float(args[2])
		out = String(args[3])
	_main = load("res://main.tscn").instantiate()
	add_child(_main)
	await get_tree().process_frame
	await get_tree().process_frame
	var player := _main.get_node_or_null("Player")
	var city3d := _main.get_node_or_null("City3D")
	var hud := _main.get_node_or_null("HUD")
	if hud != null:
		(hud as CanvasLayer).visible = false
	if player == null:
		get_tree().quit(1)
		return
	player.set("input_enabled", false)
	player.set_physics_process(false)
	player.set_process(false)
	if city3d != null:
		city3d.set("auto_cycle", false)
		city3d.set("time_of_day", 12.0)
	var t0 := Time.get_ticks_msec()
	var deadline := t0 + 90000
	while city3d != null and not bool(city3d.get("_built")) \
			and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	await get_tree().process_frame
	player.global_position = Vector2(px, py)
	var cam := player.get_node_or_null("Camera2D") as Camera2D
	if cam != null:
		cam.zoom = Vector2(zoom, zoom)
		cam.position = Vector2.ZERO
		cam.reset_smoothing()
	for i in range(10):
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var path := "res://" + out
	var err := img.save_png(path)
	print("quick_shot: ", path, " pos=", player.global_position,
		" zoom=", zoom, " err=", err)
	get_tree().quit()
