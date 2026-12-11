class_name Bullet2D
extends Area2D
## Fast projectile with a lingering smoke trail plus the bullet.svg
## sprite and a one-shot impact burst.
##
## Movement is manual (position += velocity * delta) with a per-frame 2D
## raycast against layer 1 (building/prop/car footprints) so high-speed
## shots can't tunnel through thin walls. A hit on a car leaves a small
## permanent dimple (see TrafficCar.receive_bullet_impact); when the round's
## path crosses the driver seat the hit also knocks the driver out, and the
## traffic car rolls on with no throttle or brakes. Everything else just
## takes the impact burst.
## On death the tracer hides
## immediately but the node lives on until the already-emitted smoke
## puffs fade, then frees itself.
##
## Gameplay is 2D; the visible FX are not. The tracer, its world-space smoke
## trail and the impact burst are flat quads / CPU particles in the 3D world
## under City3D (see fx_3d.gd), parented to City3D while this node draws
## nothing itself. That "2D layer in 3D" is what lets towers occlude a shot -
## a CanvasItem overlay always painted over the whole 3D viewport - and it
## lets the sun/moon, building shadows and the night streetlight/headlight
## pools shade the smoke like the rest of the city.

const KIND_PISTOL := "pistol"
const KIND_AK := "ak-47"
const KIND_DYNAMITE := "dynamite"

const BULLET_TEX := preload("res://assets/objects/bullet.svg")
const Fx3D = preload("res://fx_3d.gd")

static var _smoke_tex: Texture2D = null

var kind: String = KIND_PISTOL
var velocity: Vector2 = Vector2.ZERO
var max_range: float = 3000.0
var life: float = 1.6
var drag: float = 0.0
var damage: int = 1
## NPC rounds are flagged hostile: their impact calls `harm` on the player
## instead of only denting the world. Player rounds stay friendly and are the
## only ones that can hit a pedestrian (see _pedestrian_hit).
var hostile: bool = false

var _traveled: float = 0.0
var _age: float = 0.0
var _dead: bool = false
var _despawn: float = 0.0
var _holder: Node3D = null # world-space FX holder under City3D
var _tracer: MeshInstance3D = null
var _trail: CPUParticles3D = null
var _impact: CPUParticles3D = null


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
		inherit_vel: Vector2 = Vector2.ZERO,
		p_hostile: bool = false) -> Bullet2D:
	var b := Bullet2D.new()
	b.kind = p_kind
	b.hostile = p_hostile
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
	# The visual tree was built in _ready, before the spawn pose was known;
	# sync it and only now start the trail so no puff is emitted at the
	# world origin on the spawn frame.
	b._sync_visual()
	b._begin_emitting()
	return b


func _ready() -> void:
	add_to_group("bullets")
	collision_layer = 0 # nobody needs to detect bullets via layers
	collision_mask = 1 # ...but bullets detect wall footprints
	monitoring = true
	var shape := CollisionShape2D.new()
	var circle := CircleShape2D.new()
	circle.radius = 8.0
	shape.shape = circle
	add_child(shape)
	body_entered.connect(_on_body_entered)
	_build_visual()


func _exit_tree() -> void:
	_free_visual()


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
	# Damage-only hurtboxes (e.g. the player's larger "Hurtbox" area) are
	# Areas on layer 1, so bodies alone would miss them. Bodies still stop
	# the shot at their own shape, and _deform_hit resolves an area to its
	# owning actor through the "damage_target" meta.
	query.collide_with_areas = true
	var hit: Dictionary = space.intersect_ray(query)
	# Player rounds can hit any pedestrian. Pedestrians have no physics body
	# (see AGENTS.md), so a bullet cannot find them in the raycast; test the
	# step segment against the live walkers and let a wall in front of them win
	# (the shot must not pass through a building to reach them).
	if not hostile:
		var ped_hit := _pedestrian_hit(global_position, global_position + step)
		if not ped_hit.is_empty():
			var wall_d := INF
			if not hit.is_empty():
				wall_d = global_position.distance_to(hit["position"])
			if float(ped_hit["dist"]) <= wall_d:
				var ped_pos: Vector2 = ped_hit["pos"]
				var ped_node: Node = ped_hit["node"]
				_die(ped_pos, true)
				if is_instance_valid(ped_node) and ped_node.has_method("receive_bullet"):
					ped_node.call("receive_bullet", ped_pos,
						velocity.normalized(), float(damage))
				return
	if not hit.is_empty():
		_die(hit["position"], true, hit.get("collider"))
		return
	global_position += step
	_sync_visual()
	_traveled += step.length()
	if _traveled >= max_range:
		_die(global_position, false)


func _process(delta: float) -> void:
	# After death only the lingering smoke is left; free once it faded.
	if _dead:
		_despawn -= delta
		if _despawn <= 0.0:
			_free_visual()
			queue_free()


func _die(pos: Vector2, impact: bool, collider: Object = null) -> void:
	if _dead:
		return
	_dead = true
	global_position = pos
	_sync_visual()
	if _tracer != null and is_instance_valid(_tracer):
		_tracer.visible = false
	set_deferred("monitoring", false)
	if _trail != null and is_instance_valid(_trail):
		_trail.emitting = false # already-emitted puffs linger and fade
	if impact and _impact != null and is_instance_valid(_impact):
		_impact.emitting = true
	if impact:
		_deform_hit(collider, pos)
	# Trail puffs live `lifetime` seconds; keep the node until they fade.
	var trail_life := 0.6
	if _trail != null and is_instance_valid(_trail):
		trail_life = _trail.lifetime
	_despawn = trail_life + 0.25


func _deform_hit(collider: Object, contact: Vector2) -> void:
	# Bullets only dimple what they hit; cars own their dent mesh and expose
	# receive_bullet_impact (see car.gd). Anything else ignores the call.
	if collider == null or not (collider is Node):
		return
	var node := collider as Node
	# A damage-only hurtbox Area (player.tscn "Hurtbox") forwards the hit to
	# the actor that owns it, so hostile rounds can call harm() on the player
	# while the physical body keeps its tighter movement capsule.
	if node is Area2D and node.has_meta("damage_target"):
		var target: Variant = node.get_meta("damage_target")
		if is_instance_valid(target):
			node = target as Node
	if hostile:
		# NPC round: a hit on the player's body subtracts HP and kicks the
		# camera. Traffic cars still take their normal dent (and a through
		# shot can still take out an AI driver).
		if node.has_method("harm"):
			# Pass the flight direction so the hurt actor's blood spray
			# follows the shot (see blood_fx.gd).
			node.call("harm", damage, velocity.normalized())
			if node.has_method("add_screen_shake"):
				node.call("add_screen_shake", 0.45)
	if node.is_in_group("parked_cars") \
			and not node.has_method("receive_bullet_impact") \
			and node.has_meta("spot_index"):
		# Still-parked curb car: the batched quad cannot dent, so City swaps
		# the slot to a frozen deformable visual at the same pose (see
		# City.dent_parked_car). Loose parked cars take the normal dent below.
		var holder := node.get_parent()
		if holder != null and holder.has_method("dent_parked_car"):
			var static_strength := 2.2 if kind == KIND_DYNAMITE else 1.0
			holder.call("dent_parked_car", int(node.get_meta("spot_index")),
				contact, static_strength, velocity.normalized())
		return
	if node == get_parent() or not node.has_method("receive_bullet_impact"):
		return
	var strength := 2.2 if kind == KIND_DYNAMITE else 1.0
	node.call("receive_bullet_impact", contact, strength, velocity.normalized())


## Closest pedestrian along a bullet step. Every walker is a valid target (not
## only active shooters), but the group is still just the small live fleet, so
## a bullet scans a few dozen nodes at most. Circles are generous enough to
## cover the body/head art at gameplay zoom.
func _pedestrian_hit(a: Vector2, b: Vector2) -> Dictionary:
	if not is_inside_tree():
		return {}
	var best: Dictionary = {}
	var best_d := INF
	for n in get_tree().get_nodes_in_group("pedestrians"):
		var ped := n as Node2D
		if ped == null or not is_instance_valid(ped):
			continue
		if ped.has_method("is_dead") and bool(ped.call("is_dead")):
			continue
		var radius := 42.0 * maxf(ped.scale.x, 0.5)
		var q := Geometry2D.get_closest_point_to_segment(
			ped.global_position, a, b)
		if q.distance_to(ped.global_position) > radius:
			continue
		var d := a.distance_to(q)
		if d < best_d:
			best_d = d
			best = {"node": ped, "pos": q, "dist": d}
	return best


func _on_body_entered(body: Node2D) -> void:
	# Backup for spawn-inside-wall / resting contact; the raycast catches
	# everything at speed.
	if not _dead:
		_die(global_position, true, body)


# ---------------------------------------------------------------- visuals

func _build_visual() -> void:
	# All visible geometry hangs off the shared world-space FX root, not off
	# this 2D node (a CanvasItem transform must not leak into the 3D pose).
	var root := Fx3D.root_for(self)
	if root == null:
		return
	_holder = Node3D.new()
	_holder.name = "BulletFX"
	root.add_child(_holder)
	_sync_visual()
	_build_tracer()
	_build_trail()
	_build_impact()


func _sync_visual() -> void:
	if _holder == null or not is_instance_valid(_holder):
		return
	_holder.position = Vector3(global_position.x, Fx3D.FX_Y, global_position.y)
	_holder.rotation = Vector3(0.0, -rotation, 0.0)


func _free_visual() -> void:
	if _holder != null and is_instance_valid(_holder):
		_holder.queue_free()
	_holder = null
	_tracer = null
	_trail = null
	_impact = null


func _begin_emitting() -> void:
	if _trail != null and is_instance_valid(_trail):
		_trail.emitting = true


func _tracer_scale() -> float:
	match kind:
		KIND_AK:
			return 1.46
		KIND_DYNAMITE:
			return 1.14
		_:
			return 1.3


## Night-only tracer glow: 0 by day, up to TRACER_NIGHT_EMISSION in deep
## night. Same 0.15/0.32 daylight band as car headlights and streetlights,
## sampled once at spawn (a tracer lives ~1.5 s, far shorter than the
## 20-minute day cycle). Kept dim so the tracer stays readable without
## glowing over dark asphalt: the lit albedo already carries the night
## streetlight/headlight pools, so emission only lifts the orange core.
func _tracer_night_glow() -> float:
	const TRACER_NIGHT_EMISSION := 0.12
	const FADE_LO := 0.15
	const FADE_HI := 0.32
	var daylight := 1.0
	var city: Node = null
	if is_inside_tree() and get_tree() != null \
			and get_tree().current_scene != null:
		city = get_tree().current_scene.get_node_or_null("City3D")
	if city != null and city.has_method("get_daylight"):
		daylight = clampf(float(city.call("get_daylight")), 0.0, 1.0)
	if daylight >= FADE_HI:
		return 0.0
	if daylight <= FADE_LO:
		return TRACER_NIGHT_EMISSION
	return TRACER_NIGHT_EMISSION * (FADE_HI - daylight) / (FADE_HI - FADE_LO)


func _build_tracer() -> void:
	# The bullet body itself: res://assets/objects/bullet.svg, whose nose
	# points +X, matching the flight direction. A flat lit quad, not a
	# CanvasItem, so towers can pass in front of it. Emission is night-only
	# (same dusk band as car headlights/streetlights): zero by day so the
	# lit albedo matches the environment instead of glowing over it, ramping
	# to a modest glow after dark so the tracer stays readable at night.
	_tracer = MeshInstance3D.new()
	_tracer.name = "Tracer"
	var mat := Fx3D.sprite_material(BULLET_TEX)
	mat.emission_enabled = true
	mat.emission = Color.WHITE
	mat.emission_texture = BULLET_TEX
	mat.emission_energy_multiplier = _tracer_night_glow()
	_tracer.material_override = mat
	var quad := QuadMesh.new()
	quad.size = BULLET_TEX.get_size() * _tracer_scale()
	_tracer.mesh = quad
	_tracer.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
	_tracer.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_holder.add_child(_tracer)


func _fade_ramp(start: Color) -> Gradient:
	var g := Gradient.new()
	g.set_color(0, start)
	var end := start
	end.a = 0.0
	g.set_color(1, end)
	return g


func _build_trail() -> void:
	# World-space smoke: puffs are left behind as the bullet moves
	# (local_coords = false), exactly like the old CPUParticles2D trail.
	_trail = CPUParticles3D.new()
	_trail.name = "Trail"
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
	_trail.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	_trail.emission_sphere_radius = 0.6
	_trail.direction = Vector3(-1.0, 0.0, 0.0) # backward along flight (local +X)
	_trail.spread = 6.0
	_trail.gravity = Vector3.ZERO # smoke hangs; no fall in top-down view
	_trail.initial_velocity_min = 20.0
	_trail.initial_velocity_max = 80.0
	_trail.damping_min = 50.0
	_trail.damping_max = 100.0
	_trail.mesh = Fx3D.puff_mesh()
	_trail.material_override = Fx3D.particle_material(smoke_texture(), false)
	_trail.rotation_degrees = Vector3(-90.0, 0.0, 0.0) # lie flat like actor quads
	_trail.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_trail.emitting = false # spawn() starts it once the spawn pose is set
	_holder.add_child(_trail)


func _build_impact() -> void:
	# One-shot burst fired at the wall face on death.
	_impact = CPUParticles3D.new()
	_impact.name = "Impact"
	_impact.amount = 30 if kind == KIND_DYNAMITE else 14
	_impact.lifetime = 0.55 if kind == KIND_DYNAMITE else 0.45
	_impact.one_shot = true
	_impact.explosiveness = 0.9
	_impact.local_coords = false
	_impact.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	_impact.emission_sphere_radius = 6.0
	_impact.direction = Vector3.ZERO
	_impact.spread = 180.0
	_impact.gravity = Vector3.ZERO
	_impact.initial_velocity_min = 100.0
	_impact.initial_velocity_max = 320.0
	_impact.damping_min = 120.0
	_impact.damping_max = 220.0
	_impact.scale_amount_min = 1.8
	_impact.scale_amount_max = 3.3
	_impact.color_ramp = _fade_ramp(Color(0.65, 0.64, 0.61, 0.29))
	_impact.mesh = Fx3D.puff_mesh()
	_impact.material_override = Fx3D.particle_material(smoke_texture(), false)
	_impact.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
	_impact.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_impact.emitting = false
	_holder.add_child(_impact)
