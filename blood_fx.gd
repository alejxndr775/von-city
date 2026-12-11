class_name BloodFX
extends Node2D
## One-shot blood burst for a hurt actor (player or pedestrian).
##
## Same "2D layer in 3D" rule as CrashFX / Bullet2D (see fx_3d.gd): this node
## is only the bookkeeper. The visible droplets are a CPUParticles3D and the
## splatter a MultiMeshInstance3D under City3D's shared FX root, so towers
## occlude the spray and the sun/moon/shadow/street-light passes shade it.
## The splats lie flat just above the raised sidewalk and its tactile bands
## (BLOOD_Y). The straight-down camera makes that height difference invisible;
## only depth ordering matters, and the actor quads start at 70.
##
## All splats of one burst share one material, so the slow fade is a single
## alpha ramp: the burst holds full colour for HOLD_LIFE seconds, fades over
## FADE_TIME, then frees its 3D holder. MAX_FX caps live bursts (group
## "blood_fx"): extra hits still damage, they just add no new spray.
##
## Hit direction is passed in from the damage entry point (bullet flight or
## punch direction) so the droplets and satellites spray along the shot; an
## empty direction gives an even splash. `strength` scales with the damage
## dealt (a fatal hit gets the biggest pool).

const Fx3D = preload("res://fx_3d.gd")
const MAX_FX := 20
## Above every walkable surface: asphalt tops out around 14 (ROAD_Y_BASE 2 +
## ROAD_STACK_BUDGET 8 + crosswalk lift 4), the raised sidewalk is SIDE_TOP 26
## and its tactile bands reach 32. 38 leaves a splat on the concrete with a
## clear depth margin (no z-fighting) while staying below the actor quads.
## Blood is visual only (no collision, no gameplay effect).
const BLOOD_Y := 38.0
## Full colour for a while, then a slow fade so a firefight leaves a readable
## trail that eventually clears itself.
const HOLD_LIFE := 22.0
const FADE_TIME := 9.0
const BLOOD_COLOR := Color(0.27, 0.012, 0.016, 0.92)

static var _splat_tex: Texture2D = null
static var _unit_quad: QuadMesh = null

var _age := 0.0
var _base_alpha := 1.0
var _mat: StandardMaterial3D = null
var _fx: Node3D = null


## Splat texture: one lumpy central pool plus a ring of satellite droplets,
## baked once and tinted through the material's albedo colour. White + alpha
## so the same image can be tinted by BLOOD_COLOR.
static func splat_texture() -> Texture2D:
	if _splat_tex != null:
		return _splat_tex
	var size := 64
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	# Fixed seed: every splat shares the same readable shape (with per-burst
	# rotation/scale variation) instead of baking noise per hit.
	var rng := RandomNumberGenerator.new()
	rng.seed = 0x5EEDB100D
	var blobs: Array[Vector3] = [Vector3(size * 0.5, size * 0.5, size * 0.27)]
	for i in range(7):
		var ang := rng.randf() * TAU
		var dist := rng.randf_range(size * 0.16, size * 0.44)
		var r := rng.randf_range(size * 0.045, size * 0.1)
		blobs.append(Vector3(size * 0.5 + cos(ang) * dist,
			size * 0.5 + sin(ang) * dist, r))
	var center := Vector2(size, size) * 0.5
	for y in range(size):
		for x in range(size):
			var p := Vector2(x + 0.5, y + 0.5)
			var a := 0.0
			for b in blobs:
				var d := p.distance_to(Vector2(b.x, b.y))
				# The central pool gets a lumpy edge so it does not read as a
				# perfect airbrush dot; satellites stay round droplets.
				var radius := b.z
				if b == blobs[0]:
					var rel := p - center
					var theta := rel.angle()
					radius *= 1.0 + 0.18 * sin(theta * 3.0 + 1.7) \
						+ 0.12 * sin(theta * 5.0 - 0.6)
				a = maxf(a, clampf(1.0 - d / radius, 0.0, 1.0))
			img.set_pixel(x, y, Color(1, 1, 1, a * a))
	_splat_tex = ImageTexture.create_from_image(img)
	return _splat_tex


static func _quad_mesh() -> QuadMesh:
	if _unit_quad == null:
		_unit_quad = QuadMesh.new()
		_unit_quad.size = Vector2.ONE
	return _unit_quad


## Spray a burst at `pos` (world space). `dir` is the hit direction (empty for
## an even splash), `strength` scales counts/sizes (damage dealt). Returns the
## bookkeeping holder, or null when skipped (not in tree, cap reached).
static func spawn(parent: Node, pos: Vector2, dir: Vector2 = Vector2.ZERO,
		strength: float = 1.0) -> BloodFX:
	if parent == null or strength <= 0.0:
		return null
	var tree: SceneTree = null
	if parent.is_inside_tree():
		tree = parent.get_tree()
	if tree != null \
			and tree.get_nodes_in_group("blood_fx").size() >= MAX_FX:
		return null
	var b := BloodFX.new()
	b.name = "BloodFX"
	parent.add_child(b)
	b.global_position = pos
	b.add_to_group("blood_fx")
	if not b._build(dir, strength):
		return null
	return b


func _build(dir: Vector2, strength: float) -> bool:
	var root := Fx3D.root_for(self)
	if root == null:
		queue_free()
		return false
	var k := clampf(strength, 0.5, 3.0)
	var d := Vector2.RIGHT
	if dir.length_squared() > 0.0001:
		d = dir.normalized()
	_base_alpha = BLOOD_COLOR.a
	_mat = _splat_material()
	_fx = Node3D.new()
	_fx.name = "BloodFX3D"
	_fx.position = Vector3(global_position.x, BLOOD_Y, global_position.y)
	root.add_child(_fx)
	_fx.add_child(_make_splats(d, k, _mat))
	var spray := _make_spray(d, k)
	_fx.add_child(spray)
	spray.emitting = true
	return true


func _exit_tree() -> void:
	if _fx != null and is_instance_valid(_fx):
		_fx.queue_free()
	_fx = null


func _process(delta: float) -> void:
	_age += delta
	if _age < HOLD_LIFE:
		return
	var t := clampf((_age - HOLD_LIFE) / FADE_TIME, 0.0, 1.0)
	if _mat != null and is_instance_valid(_mat):
		var c := BLOOD_COLOR
		c.a = _base_alpha * (1.0 - t)
		_mat.albedo_color = c
	if t >= 1.0:
		set_process(false)
		if _fx != null and is_instance_valid(_fx):
			_fx.queue_free()
		_fx = null
		queue_free()


func _splat_material() -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	# Lit like the rest of the world FX (CrashFX smoke); a flat ground quad
	# takes the sun/moon and the streetlight/headlight pools. Unshaded would
	# stay bright in a tower shadow and glow flat at night.
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_MIX
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	mat.albedo_texture = splat_texture()
	mat.albedo_color = BLOOD_COLOR
	mat.roughness = 1.0
	mat.metallic = 0.0
	mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	return mat


func _make_splats(dir: Vector2, k: float, mat: StandardMaterial3D) -> MultiMeshInstance3D:
	# One draw call per burst: instance 0 is the pool under the actor, the
	# rest are satellites thrown along the hit direction and slightly back.
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var n := clampi(int(round(3.0 + 3.5 * k)), 4, 14)
	var base := dir.angle()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = _quad_mesh()
	mm.instance_count = n
	mm.visible_instance_count = n
	for i in range(n):
		var off := Vector2.ZERO
		var size := 0.0
		if i == 0:
			size = 50.0 + 14.0 * k
			off = Vector2(rng.randf_range(-6.0, 6.0),
				rng.randf_range(-6.0, 6.0))
		else:
			var ang := base + rng.randf_range(-1.1, 1.1)
			var dist := rng.randf_range(16.0, 26.0 + 40.0 * k)
			size = rng.randf_range(15.0, 24.0 + 5.0 * k)
			off = Vector2(cos(ang), sin(ang)) * dist
		var spin := rng.randf() * TAU
		var x_axis := Vector3(cos(spin), 0.0, sin(spin)) * size
		var y_axis := Vector3(sin(spin), 0.0, -cos(spin)) * size
		mm.set_instance_transform(i, Transform3D(
			Basis(x_axis, y_axis, Vector3.UP),
			Vector3(off.x, 0.0, off.y)))
	var mmi := MultiMeshInstance3D.new()
	mmi.name = "Splats"
	mmi.multimesh = mm
	mmi.material_override = mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mmi


func _ramp(start: Color) -> Gradient:
	var g := Gradient.new()
	g.set_color(0, start)
	var end := start
	end.a = 0.0
	g.set_color(1, end)
	return g


func _make_spray(dir: Vector2, k: float) -> CPUParticles3D:
	# Directional droplets: fly out along the shot and a little up, then fall
	# back under gravity while the splats are already on the ground. Billboard
	# quads stay readable from the straight-down camera without needing the
	# -90 X rotation CrashFX uses for its (directionless) bursts.
	var p := CPUParticles3D.new()
	p.name = "Spray"
	p.amount = clampi(int(6.0 + 7.0 * k), 6, 26)
	p.lifetime = 0.4 + 0.05 * k
	p.one_shot = true
	p.explosiveness = 0.95
	p.local_coords = false
	p.position = Vector3(0.0, 14.0, 0.0)
	p.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	p.emission_sphere_radius = 14.0
	p.direction = Vector3(dir.x, 0.6, dir.y).normalized()
	p.spread = 42.0
	p.gravity = Vector3(0.0, -1700.0, 0.0)
	p.initial_velocity_min = 190.0
	p.initial_velocity_max = 380.0 + 120.0 * k
	p.damping_min = 30.0
	p.damping_max = 70.0
	p.scale_amount_min = 1.8
	p.scale_amount_max = 2.8 + 0.5 * k
	p.color_ramp = _ramp(Color(0.38, 0.015, 0.02, 0.95))
	p.mesh = Fx3D.puff_mesh()
	var mat := Fx3D.particle_material(CrashFX.puff_texture(), false)
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	p.material_override = mat
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	p.emitting = false
	return p
