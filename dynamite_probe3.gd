extends SceneTree

func _initialize() -> void:
	var Dyn = load("res://dynamite.gd")
	print("PROBE blast_scale=", Dyn.BLAST_SCALE, " show_time=", Dyn.BLAST_SHOW_TIME,
		" ash_scale=", Dyn.ASH_SCALE, " ash_opacity=", Dyn.ASH_OPACITY)
	assert(float(Dyn.BLAST_SCALE) == 8.125, "1.25x original-scale blast")
	assert(float(Dyn.BLAST_SHOW_TIME) == 0.1, "snappy 0.1 s blast")
	assert(float(Dyn.ASH_SCALE) == 2.2, "ash at 220%")
	assert(float(Dyn.ASH_OPACITY) == 0.3, "ash at 30% opacity")
	assert(float(Dyn.PLACED_Y) > float(Dyn.ASH_Y) + float(Dyn.MAX_ASH) * float(Dyn.ASH_Y_STEP), "stick above ash stack")
	var holder := Node2D.new()
	holder.name = "ProbeHolder3"
	root.add_child(holder)
	var d: Node2D = Dyn.spawn(holder, Vector2(100, 200))
	print("PROBE inside_tree=", d.is_inside_tree())
	# `_initialize()` runs before the tree starts processing, so the spawned
	# node has not had `_ready()` yet: build its 2D fallback now, because
	# `_explode()` swaps the fallback art and never runs `_ready()` again.
	if d.get("_fallback") == null:
		d.call("_build_fallback")
	var Fx = load("res://fx_3d.gd")
	var fx_root = Fx.root_for(d)
	print("PROBE fx_root=", fx_root)
	d.set("_age", 999.0)
	d.call("_explode")
	if d.get("_blast_light") != null:
		# Live 3D path: red additive flash light, fading out on an eased curve.
		var t0: float = float((d.get("_blast_light") as OmniLight3D).light_energy)
		assert(t0 == float(Dyn.BLAST_LIGHT_ENERGY), "light starts at full energy")
		assert((d.get("_blast_light") as OmniLight3D).light_color == Dyn.BLAST_LIGHT_COLOR, "light is red")
		var bmat := (d.get("_blast_quad") as MeshInstance3D).material_override as StandardMaterial3D
		assert(bmat.blend_mode == BaseMaterial3D.BLEND_MODE_ADD, "explosion is additive")
		d.set("_blast_t", float(Dyn.BLAST_SHOW_TIME) * 0.99)
		d.call("_process", 0.016)
		var t1: float = float((d.get("_blast_light") as OmniLight3D).light_energy)
		print("PROBE light energy ", t0, " -> ", t1)
		assert(t1 < t0 * 0.05, "light snaps out on the eased fade")
		print("PROBE blast alpha=", bmat.albedo_color.a)
		assert(bmat.albedo_color.a < 0.05, "flash quad fades out")
	else:
		# Headless path (no FX root outside a live tree): the 2D fallback
		# carries the same eased fade.
		print("PROBE headless: exercising 2D fallback fade")
		assert((d.get("_fallback") as Sprite2D).texture == Dyn.TEX_BLAST, "fallback shows blast")
		d.set("_blast_t", float(Dyn.BLAST_SHOW_TIME) * 0.99)
		d.call("_process", 0.016)
		var a: float = (d.get("_fallback") as Sprite2D).modulate.a
		print("PROBE fallback blast alpha=", a)
		assert(a < 0.05, "fallback flash fades out on the eased curve")
	d.set("_blast_t", 99.0)
	d.call("_leave_ash")
	if d.get("_holder") == null:
		var ash_fb := d.get("_fallback") as Sprite2D
		assert(ash_fb.texture == Dyn.TEX_ASH, "fallback leaves ash")
		print("PROBE fallback ash alpha=", ash_fb.modulate.a)
		assert(absf(ash_fb.modulate.a - 0.3) < 0.001, "ash at 30% opacity")
	print("PROBE3 ALL OK")
	quit(0)
