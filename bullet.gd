class_name Bullet2D
extends Area2D
## Fast projectile with a lingering smoke trail plus the bullet.svg
## sprite and a one-shot impact burst.
##
## Movement is manual (position += velocity * delta) with a per-frame 2D
## raycast against layer 1 (building/prop StaticBody2D footprints) so
## high-speed shots can't tunnel through thin walls. On death the tracer
## hides immediately but the node lives on until the already-emitted
## smoke puffs fade, then frees itself.
##
## The smoke uses CPUParticles2D with local_coords = false, so puffs stay
## in world space behind the bullet and form a real trail. Bullets render
## as 2D overlay (above the 3D city, below the crosshair) on purpose: like
## the crosshair/HUD they must stay readable even over tall towers.

const KIND_PISTOL := "pistol"
const KIND_AK := "ak-47"
const KIND_DYNAMITE := "dynamite"

const BULLET_TEX := preload("res://assets/objects/bullet.svg")

static var _smoke_tex: Texture2D = null

var kind: String = KIND_PISTOL
var velocity: Vector2 = Vector2.ZERO
var max_range: float = 3000.0
var life: float = 1.6
var drag: float = 0.0
var damage: int = 1 # stored for future enemies; nothing reads it yet

var _traveled: float = 0.0
var _age: float = 0.0
var _dead: bool = false
var _despawn: float = 0.0
var _trail: CPUParticles2D = null
var _impact: CPUParticles2D = null


static func smoke_texture() -> Texture2D:
	# Shared soft round puff so every bullet doesn't bake its own texture.
	if _smoke_tex != null:
		return _smoke_tex
	var size := 32
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var center := Vector2(size, size) * 0.5
	for y in range(size):
		for x in range(size):
			var d := Vector2(x + 0.5, y + 0.5).distance_to(center) / (size * 0.5)
			var a := clampf(1.0 - d, 0.0, 1.0)
			a = a * a # soft falloff instead of a hard disc
			img.set_pixel(x, y, Color(1, 1, 1, a))
	_smoke_tex = ImageTexture.create_from_image(img)
	return _smoke_tex


static func spawn(parent: Node, pos: Vector2, dir: Vector2, p_kind: String,
		inherit_vel: Vector2 = Vector2.ZERO) -> Bullet2D:
	var b := Bullet2D.new()
	b.kind = p_kind
	var d := dir.normalized()
	if d.length() < 0.5:
		d = Vector2.RIGHT
	match p_kind:
		KIND_AK:
			b.velocity = d * 8160.0 + inherit_vel
			b.max_range = 3600.0
			b.life = 1.4
			b.drag = 0.0
			b.damage = 1
		KIND_DYNAMITE:
			b.velocity = d * 2520.0 + inherit_vel * 0.6
			b.max_range = 1700.0
			b.life = 2.2
			b.drag = 0.9 # lobbed stick bleeds speed, hangs a long smoky arc
			b.damage = 3
		_: # pistol (default)
			b.kind = KIND_PISTOL
			b.velocity = d * 6720.0 + inherit_vel
			b.max_range = 3200.0
			b.life = 1.5
			b.drag = 0.0
			b.damage = 1
	parent.add_child(b)
	b.global_position = pos
	b.rotation = d.angle() # local +X = flight direction for tracer/trail
	return b


func _ready() -> void:
	add_to_group("bullets")
	z_index = 50 # above the city, below the crosshair (z 100) / HUD
	collision_layer = 0 # nobody needs to detect bullets via layers
	collision_mask = 1 # ...but bullets detect wall footprints
	monitoring = true
	var shape := CollisionShape2D.new()
	var circle := CircleShape2D.new()
	circle.radius = 8.0
	shape.shape = circle
	add_child(shape)
	body_entered.connect(_on_body_entered)
	_build_tracer()
	_build_trail()
	_build_impact()


func _physics_process(delta: float) -> void:
	if _dead:
		return
	_age += delta
	if _age >= life:
		_die(global_position, false)
		return
	if drag > 0.0:
		velocity *= exp(-drag * delta)
	var step: Vector2 = velocity * delta
	if step.length() < 0.001:
		_die(global_position, false)
		return
	# Raycast the step so fast shots stop at the wall face instead of
	# tunneling through thin footprints between physics frames.
	var space := get_world_2d().direct_space_state
	var query := PhysicsRayQueryParameters2D.create(global_position,
		global_position + step, 1)
	var hit: Dictionary = space.intersect_ray(query)
	if not hit.is_empty():
		_die(hit["position"], true)
		return
	global_position += step
	_traveled += step.length()
	if _traveled >= max_range:
		_die(global_position, false)


func _process(delta: float) -> void:
	# After death only the lingering smoke is left; free once it faded.
	if _dead:
		_despawn -= delta
		if _despawn <= 0.0:
			queue_free()


func _die(pos: Vector2, impact: bool) -> void:
	if _dead:
		return
	_dead = true
	global_position = pos
	for c in get_children():
		if c is Sprite2D or c is CollisionShape2D:
			(c as Node2D).visible = false
	set_deferred("monitoring", false)
	if _trail != null:
		_trail.emitting = false # already-emitted puffs linger and fade
	if impact and _impact != null:
		_impact.emitting = true
	# Trail puffs live `lifetime` seconds; keep the node until they fade.
	var trail_life := 0.6
	if _trail != null:
		trail_life = _trail.lifetime
	_despawn = trail_life + 0.25


func _on_body_entered(_body: Node2D) -> void:
	# Backup for spawn-inside-wall / resting contact; the raycast catches
	# everything at speed.
	if not _dead:
		_die(global_position, true)


func _build_tracer() -> void:
	# The bullet body itself: res://assets/objects/bullet.svg, whose nose
	# points +X, matching the flight direction. Scaled up a lot: the svg
	# is only ~8x3.4px and the camera sits at 0.3-0.4 zoom.
	var sprite := Sprite2D.new()
	sprite.texture = BULLET_TEX
	match kind:
		KIND_AK:
			sprite.scale = Vector2(1.46, 1.46)
		KIND_DYNAMITE:
			sprite.scale = Vector2(1.14, 1.14)
		_:
			sprite.scale = Vector2(1.3, 1.3)
	sprite.z_index = 1
	add_child(sprite)


func _fade_ramp(start: Color) -> Gradient:
	var g := Gradient.new()
	g.set_color(0, start)
	var end := start
	end.a = 0.0
	g.set_color(1, end)
	return g


func _build_trail() -> void:
	# World-space smoke: puffs are left behind as the bullet moves.
	_trail = CPUParticles2D.new()
	match kind:
		KIND_AK:
			_trail.amount = 20
			_trail.lifetime = 0.6
			_trail.scale_amount_min = 1.5
			_trail.scale_amount_max = 2.8
			_trail.color_ramp = _fade_ramp(Color(0.62, 0.62, 0.64, 0.19))
		KIND_DYNAMITE:
			_trail.amount = 50
			_trail.lifetime = 1.2
			_trail.scale_amount_min = 2.8
			_trail.scale_amount_max = 5.0
			_trail.color_ramp = _fade_ramp(Color(0.37, 0.36, 0.37, 0.25))
		_:
			_trail.amount = 30
			_trail.lifetime = 0.8
			_trail.scale_amount_min = 2.0
			_trail.scale_amount_max = 3.5
			_trail.color_ramp = _fade_ramp(Color(0.59, 0.59, 0.62, 0.21))
	_trail.local_coords = false
	_trail.emission_shape = CPUParticles2D.EMISSION_SHAPE_SPHERE
	_trail.emission_sphere_radius = 0.6
	_trail.direction = Vector2(-1, 0) # backward along flight (local +X)
	_trail.spread = 6.0
	_trail.gravity = Vector2.ZERO # smoke hangs; no fall in top-down view
	_trail.initial_velocity_min = 20.0
	_trail.initial_velocity_max = 80.0
	_trail.damping_min = 50.0
	_trail.damping_max = 100.0
	_trail.texture = smoke_texture()
	_trail.z_index = 0
	_trail.emitting = true
	add_child(_trail)


func _build_impact() -> void:
	# One-shot burst fired at the wall face on death.
	_impact = CPUParticles2D.new()
	_impact.amount = 30 if kind == KIND_DYNAMITE else 14
	_impact.lifetime = 0.55 if kind == KIND_DYNAMITE else 0.45
	_impact.one_shot = true
	_impact.explosiveness = 0.9
	_impact.local_coords = false
	_impact.emission_shape = CPUParticles2D.EMISSION_SHAPE_SPHERE
	_impact.emission_sphere_radius = 6.0
	_impact.direction = Vector2.ZERO
	_impact.spread = 180.0
	_impact.gravity = Vector2.ZERO
	_impact.initial_velocity_min = 100.0
	_impact.initial_velocity_max = 320.0
	_impact.damping_min = 120.0
	_impact.damping_max = 220.0
	_impact.scale_amount_min = 1.8
	_impact.scale_amount_max = 3.3
	_impact.color_ramp = _fade_ramp(Color(0.65, 0.64, 0.61, 0.29))
	_impact.texture = smoke_texture()
	_impact.z_index = 0
	_impact.emitting = false
	add_child(_impact)
