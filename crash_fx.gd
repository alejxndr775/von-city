class_name CrashFX
extends Node2D
## One-shot crash burst: additive spark flash + lingering gray smoke + dark
## debris chips. Spawned once per hard contact by TrafficCar (see car.gd
## _crash_fx) at the contact point in world space.
##
## All emitters use local_coords = false, so sparks/smoke stay where the hit
## happened while the cars slide away — same pattern as Bullet2D's trail /
## impact burst. The holder lives on layer z 50 like bullets: a 2D overlay
## above the 3D city (readable over towers) but below the crosshair (z 100).
## The holder auto-frees once the longest emitter (smoke) has faded.
##
## Pile-up guard: at most MAX_FX holders at once (group "crash_fx"); extra
## hits while the cap is reached still dent the cars, they just add no new
## emitters. Counts scale steeply with impact speed: a 180 px/s kiss puffs
## ~7 particles total, a 1200 px/s slam bursts ~44, a 2500+ px/s smash caps
## near 100. Speeds, sizes and smoke life scale gently on top of that.

const MAX_FX := 24
const MIN_IMPACT := 180.0 # px/s closing speed that counts as a crash

static var _puff_tex: Texture2D = null


static func puff_texture() -> Texture2D:
	# Shared soft round puff so every crash doesn't bake its own texture.
	if _puff_tex != null:
		return _puff_tex
	var size := 32
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var center := Vector2(size, size) * 0.5
	for y in range(size):
		for x in range(size):
			var d := Vector2(x + 0.5, y + 0.5).distance_to(center) / (size * 0.5)
			var a := clampf(1.0 - d, 0.0, 1.0)
			a = a * a # soft falloff instead of a hard disc
			img.set_pixel(x, y, Color(1, 1, 1, a))
	_puff_tex = ImageTexture.create_from_image(img)
	return _puff_tex


static func spawn(parent: Node, pos: Vector2, impact: float) -> Node2D:
	# Burst once at pos (world space). Returns the holder, null when skipped.
	if parent == null or impact < MIN_IMPACT:
		return null
	# get_tree() errors when the parent is not inside the tree yet
	# (headless tests); then there is no cap and no auto-free timer.
	var tree: SceneTree = null
	if parent.is_inside_tree():
		tree = parent.get_tree()
	if tree != null \
			and tree.get_nodes_in_group("crash_fx").size() >= MAX_FX:
		return null
	var k := clampf(impact / 1200.0, 0.25, 1.5)
	var holder := Node2D.new()
	holder.name = "CrashFX"
	holder.z_index = 50
	parent.add_child(holder)
	(holder as Node2D).global_position = pos
	# Group after entering the tree so the pile-up cap query sees it.
	holder.add_to_group("crash_fx")
	var smoke := _make_smoke(impact, k)
	holder.add_child(smoke)
	holder.add_child(_make_sparks(impact, k))
	holder.add_child(_make_debris(impact, k))
	for c in holder.get_children():
		if c is CPUParticles2D:
			(c as CPUParticles2D).emitting = true
	if tree != null:
		var keep := smoke.lifetime + 0.4
		tree.create_timer(keep).timeout.connect(
			func() -> void:
				if is_instance_valid(holder):
					holder.queue_free())
	return holder


static func _ramp(start: Color) -> Gradient:
	var g := Gradient.new()
	g.set_color(0, start)
	var end := start
	end.a = 0.0
	g.set_color(1, end)
	return g


static func _make_sparks(impact: float, k: float) -> CPUParticles2D:
	# Hot additive flash: fast, bright, gone in a blink. Count grows
	# steeply with speed: ~3 at a kiss, ~24 at a slam, 50 at a smash.
	var p := CPUParticles2D.new()
	p.name = "Sparks"
	p.amount = clampi(int(impact / 50.0), 3, 50)
	p.lifetime = 0.35 + 0.1 * k
	p.one_shot = true
	p.explosiveness = 0.92
	p.local_coords = false
	p.emission_shape = CPUParticles2D.EMISSION_SHAPE_SPHERE
	p.emission_sphere_radius = 30.0
	p.direction = Vector2.ZERO
	p.spread = 180.0
	p.gravity = Vector2.ZERO
	p.initial_velocity_min = 450.0
	p.initial_velocity_max = 950.0 + 650.0 * k
	p.damping_min = 900.0
	p.damping_max = 1600.0
	p.scale_amount_min = 1.0
	p.scale_amount_max = 2.2
	p.color_ramp = _ramp(Color(1.0, 0.88, 0.55, 1.0))
	p.texture = puff_texture()
	var add := CanvasItemMaterial.new()
	add.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	p.material = add
	p.z_index = 1
	p.emitting = false
	return p


static func _make_smoke(impact: float, k: float) -> CPUParticles2D:
	# Gray haze that hangs after the flash: slow, big, long-lived.
	# ~2 puffs at a kiss, ~12 at a slam, 30 at a smash; fast hits also
	# bloom wider and linger longer.
	var p := CPUParticles2D.new()
	p.name = "Smoke"
	p.amount = clampi(int(impact / 100.0), 2, 30)
	p.lifetime = 0.9 + 0.4 * k
	p.one_shot = true
	p.explosiveness = 0.85
	p.local_coords = false
	p.emission_shape = CPUParticles2D.EMISSION_SHAPE_SPHERE
	p.emission_sphere_radius = 35.0 + 15.0 * k
	p.direction = Vector2.ZERO
	p.spread = 180.0
	p.gravity = Vector2.ZERO
	p.initial_velocity_min = 60.0
	p.initial_velocity_max = 200.0 + 80.0 * k
	p.damping_min = 60.0
	p.damping_max = 140.0
	p.scale_amount_min = 3.0
	p.scale_amount_max = 4.0 + 2.5 * k
	p.color_ramp = _ramp(Color(0.42, 0.42, 0.45, 0.4))
	p.texture = puff_texture()
	p.emitting = false
	return p


static func _make_debris(impact: float, k: float) -> CPUParticles2D:
	# Dark chips knocked loose: fast, heavy, tumbling.
	# ~2 at a kiss, ~8 at a slam, 24 at a smash.
	var p := CPUParticles2D.new()
	p.name = "Debris"
	p.amount = clampi(int(impact / 150.0), 2, 24)
	p.lifetime = 0.55
	p.one_shot = true
	p.explosiveness = 0.9
	p.local_coords = false
	p.emission_shape = CPUParticles2D.EMISSION_SHAPE_SPHERE
	p.emission_sphere_radius = 25.0
	p.direction = Vector2.ZERO
	p.spread = 180.0
	p.gravity = Vector2.ZERO
	p.initial_velocity_min = 250.0
	p.initial_velocity_max = 700.0 + 300.0 * k
	p.damping_min = 500.0
	p.damping_max = 900.0
	p.angle_min = -180.0
	p.angle_max = 180.0
	p.angular_velocity_min = -540.0
	p.angular_velocity_max = 540.0
	p.scale_amount_min = 1.4
	p.scale_amount_max = 2.6
	p.color_ramp = _ramp(Color(0.15, 0.14, 0.15, 0.95))
	p.texture = puff_texture()
	p.emitting = false
	return p
