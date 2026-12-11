extends RigidBody2D
## A parked car that has been knocked loose from its curb slot.
##
## Parked cars live as cheap batched quads + invisible static blockers until a
## moving car hits one. City.knock_parked_car() then hides the batched quad and
## spawns this rigid body at the same pose with the impact velocity, so the car
## slides, spins, collides with traffic/buildings and comes to rest under
## friction instead of staying welded to the road.
##
## Visuals reuse the traffic-car Body/Lights art through ActorMirror3D exactly
## like car.gd: the 2D sprites are hidden, the mirror owns the lit 3D quads.

const CAR_BODY_TEX := preload("res://assets/vehicles/car_body.svg")
const CAR_LIGHTS_TEX := preload("res://assets/vehicles/car_lights.svg")
const CAR_PAINT_SHADER := preload("res://car_paint.gdshader")
const ActorMirror := preload("res://actor_3d.gd")

const TARGET_LENGTH := 593.75
const HITBOX_SHRINK := Vector2(0.86, 0.78)
const MASS := 1.6
const LINEAR_DAMP := 2.4
const ANGULAR_DAMP := 3.8
# Parked cars sit with their brakes on: after the impact throw, a fixed brake
# deceleration + spin decay stops them quickly instead of letting them coast.
const BRAKE_DECEL := 3200.0
const BRAKE_SPIN_DECEL := 5.0
const BRAKE_DELAY := 0.25
const MAX_LAUNCH := 2600.0
const MAX_SPIN := 4.0
## Impact deformation tuning: the same values TrafficCar uses (see car.gd),
## so a parked panel crumples exactly like a driven one.
const DEFORM_GRID := Vector2i(28, 14)
const DENT_RADIUS_UV := 0.16
const DENT_RADIUS_GAIN := 0.05
const DENT_DEPTH_BASE := 6.0
const DENT_DEPTH_GAIN := 22.0
const SQUASH_BASE := 0.28
const SQUASH_BULGE := 0.10
const SQUASH_DECAY := 7.0
const CRUMPLE_SHORTEN := 0.10
const CRUMPLE_BULGE := 0.02
const DEFORM_SPEED_REF := 5130.0
const DEFORM_SPEED_MIN := 0.35
const DEFORM_SPEED_MAX := 1.6
## Bullet impacts (see receive_bullet_impact): one shot leaves a tiny
## permanent dimple, far gentler than a crash dent and with no elastic
## squash. Repeated hits accumulate.
const BULLET_DENT_RADIUS_UV := 0.06
const BULLET_DENT_DEPTH := 4.0
const BULLET_DENT_DAMAGE := 0.004
const CRASH_MIN_SPEED := 180.0
const IMPACT_COOLDOWN := 0.3

## Shared parked-car paints. Keep in sync with city_3d.gd's batched materials
## (it reads this same table); the dynamic car must match the quad it replaces.
const TINTS: Array = [
	Color(1.0, 1.0, 1.0),
	Color(1.0, 0.70, 0.68),
	Color(0.70, 0.86, 1.0),
	Color(1.0, 1.0, 0.72),
	Color(0.84, 0.87, 0.94),
	Color(0.66, 0.69, 0.76),
]

var tint_index := 0
var spot_index := -1

var _sprite: Sprite2D = null
var _lights: Sprite2D = null
var _twin: Node3D = null
var _hit_cd := 0.0
# Impact deformation state (mirrors TrafficCar): _base_scale is the pristine
# sprite scale from _ready, _squash the decaying elastic squash (local axes),
# _damage the 0..1 permanent total mirrored from the twin's dent mesh.
var _base_scale := Vector2.ONE
var _squash := Vector2.ZERO
var _damage := 0.0
var _deform_init := false
var _impact_cd := 0.0
var _prev_vel := Vector2.ZERO
var _half_cached := Vector2.ZERO

## Same genuine-collision rule as car.gd: walkers have no physics body, so a
## sliding loose car scans the overlap itself. Below the walker's own
## CAR_HIT_MIN_SPEED apply_car_hit ignores it; above it the walker is injured
## or killed instantly (see pedestrian.gd).
const PED_SCAN_DIST := 900.0


func _physics_process(delta: float) -> void:
	_check_pedestrian_hits(linear_velocity)
	_hit_cd = maxf(0.0, _hit_cd - delta)
	_impact_cd = maxf(0.0, _impact_cd - delta)
	if _hit_cd > 0.0:
		_prev_vel = linear_velocity
		return
	# Brake friction: bleed the slide and spin hard once the impact throw has
	# played out. `receive_car_hit` pauses this for a quarter second so a
	# moving car can still shove an already-loose one.
	if linear_velocity.length_squared() > 1.0:
		linear_velocity = linear_velocity.move_toward(Vector2.ZERO,
			BRAKE_DECEL * delta)
	angular_velocity = move_toward(angular_velocity, 0.0,
		BRAKE_SPIN_DECEL * delta)
	_prev_vel = linear_velocity


func _process(delta: float) -> void:
	# Elastic squash recovery (and a retry if the twin was not ready on the
	# first frame).
	_tick_deform(delta)


func _ready() -> void:
	collision_layer = 1
	collision_mask = 1
	mass = MASS
	gravity_scale = 0.0
	linear_damp = LINEAR_DAMP
	angular_damp = ANGULAR_DAMP
	contact_monitor = true
	max_contacts_reported = 4
	can_sleep = true
	var pm := PhysicsMaterial.new()
	pm.friction = 4.0
	pm.bounce = 0.05
	physics_material_override = pm
	add_to_group("parked_cars")
	set_meta("parked_dynamic", true)
	body_entered.connect(_on_body_entered)

	_sprite = Sprite2D.new()
	_sprite.name = "Body"
	_sprite.texture = CAR_BODY_TEX
	var sc := 1.0
	if CAR_BODY_TEX != null:
		var w := CAR_BODY_TEX.get_size().x
		if w > 1.0:
			sc = TARGET_LENGTH / w
			_sprite.scale = Vector2(sc, sc)
	add_child(_sprite)

	_lights = Sprite2D.new()
	_lights.name = "Lights"
	_lights.texture = CAR_LIGHTS_TEX
	_lights.scale = _sprite.scale
	_lights.z_index = 1
	_lights.set_meta("no_edge_light", true)
	_lights.set_meta("no_cast_shadow", true)
	add_child(_lights)

	var col := CollisionShape2D.new()
	col.name = "Collision"
	var rect := RectangleShape2D.new()
	if CAR_BODY_TEX != null:
		rect.size = CAR_BODY_TEX.get_size() * sc * HITBOX_SHRINK
	else:
		rect.size = Vector2(TARGET_LENGTH, 200.0) * HITBOX_SHRINK
	col.shape = rect
	add_child(col)

	# 3D twin (hides the 2D source, shows the lit shadow-casting quads).
	_twin = ActorMirror.new()
	_twin.source = self
	var layer := _city3d()
	if layer != null:
		layer.add_child(_twin)
	else:
		add_child(_twin)
	_sprite.modulate = Color.WHITE
	_base_scale = _sprite.scale
	_apply_paint()
	_install_deform()
	# Match the batched parked cars' mip-filtered lamp/glass layer (see
	# City3D._parked_lights_mat) so a knocked car does not change brightness.
	var lights_hold := _twin.get_node_or_null("Lights") if _twin != null else null
	if lights_hold != null:
		for mi in lights_hold.get_children():
			if mi is MeshInstance3D:
				var lm := (mi as MeshInstance3D).material_override
				if lm is BaseMaterial3D:
					(lm as BaseMaterial3D).texture_filter = \
						BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
				break


func _city3d() -> Node3D:
	if get_tree() != null and get_tree().current_scene != null:
		var root := get_tree().current_scene
		var n := root.get_node_or_null("City3D") as Node3D
		if n != null:
			return n
	var p := get_parent()
	if p != null:
		var own := p.get_node_or_null("City3D") as Node3D
		if own != null:
			return own
		var pp := p.get_parent()
		if pp != null:
			return pp.get_node_or_null("City3D") as Node3D
	return null


func _tint() -> Color:
	return TINTS[clampi(tint_index, 0, TINTS.size() - 1)]


func _apply_paint() -> void:
	# Same paint material traffic cars use, including the actor rim next pass.
	if _twin == null or not is_instance_valid(_twin):
		return
	var hold := _twin.get_node_or_null("Body")
	if not (hold is Node3D):
		return
	for mi in (hold as Node3D).get_children():
		if not (mi is MeshInstance3D):
			continue
		var old := (mi as MeshInstance3D).material_override
		var mat := ShaderMaterial.new()
		mat.shader = CAR_PAINT_SHADER
		mat.set_shader_parameter("albedo_texture", CAR_BODY_TEX)
		mat.set_shader_parameter("tint", _tint())
		mat.set_shader_parameter("cloud_seed",
			Vector2(randf_range(0.0, 12.0), randf_range(0.0, 12.0)))
		if old != null:
			mat.next_pass = old.next_pass
		(mi as MeshInstance3D).material_override = mat
		return


## Called by City right after adding the body: the impact that freed it.
func launch(velocity_in: Vector2, spin: float) -> void:
	freeze = false
	linear_velocity = velocity_in.limit_length(MAX_LAUNCH)
	angular_velocity = clampf(spin, -MAX_SPIN, MAX_SPIN)
	_hit_cd = maxf(_hit_cd, BRAKE_DELAY)
	# The freeing hit already dented this body explicitly (see City's pending
	# dent); hold the contact cooldown so the first slide frames do not dent
	# it twice.
	_impact_cd = maxf(_impact_cd, IMPACT_COOLDOWN)
	_prev_vel = linear_velocity
	sleeping = false


## Moving traffic that hits an already-loose parked car transfers some shove.
## `impulse_cap` is the normal shove ceiling; the dynamite blast raises it so
## its stronger repulsion is not clipped (see BLAST_PUSH_SCALE in dynamite.gd).
func receive_car_hit(_from_pos: Vector2, car_vel: Vector2,
		impulse_cap: float = 900.0) -> void:
	if _hit_cd > 0.0 or car_vel.length() < 300.0:
		return
	if freeze:
		# A bullet-dented frozen visual (see City.dent_parked_car) takes its
		# first shove: go live and tell City the slot is a slider now.
		freeze = false
		_notify_loose()
	_hit_cd = 0.25
	var v := car_vel * 0.25
	apply_central_impulse(v.limit_length(impulse_cap) * mass)
	sleeping = false
	# The shove dents the panel too, like a crash at half the closing speed.
	_register_impact(_from_pos, car_vel.length() * 0.5, null)


## Tell City this slot stopped being a parked visual and is a free slider, so
## pedestrians stop treating its curb pose as blocked (see mark_parked_loose).
func _notify_loose() -> void:
	var p := get_parent()
	if p != null and p.has_method("mark_parked_loose"):
		p.call("mark_parked_loose", spot_index)


## A slide that carries this body into a wall, building or car dents the panel
## it lands on. Uses the pre-contact velocity: by signal time the solver may
## already have bled it off.
func _on_body_entered(body: Node) -> void:
	if freeze or _impact_cd > 0.0:
		return
	var speed := _prev_vel.length()
	if speed < CRASH_MIN_SPEED:
		return
	var contact := global_position
	if body is Node2D and is_instance_valid(body):
		var d: Vector2 = (body as Node2D).global_position - global_position
		if d.length() > 1.0:
			contact = global_position + d.normalized() \
				* minf(d.length() * 0.5, _half_extents().x)
	_impact_cd = IMPACT_COOLDOWN
	_register_impact(contact, speed, body)


func _half_extents() -> Vector2:
	if not _half_cached.is_zero_approx():
		return _half_cached
	var sc := 1.0
	if CAR_BODY_TEX != null:
		var w := CAR_BODY_TEX.get_size().x
		if w > 1.0:
			sc = TARGET_LENGTH / w
	if CAR_BODY_TEX != null:
		_half_cached = CAR_BODY_TEX.get_size() * sc * HITBOX_SHRINK * 0.5
	else:
		_half_cached = Vector2(TARGET_LENGTH * HITBOX_SHRINK.x * 0.5, 100.0)
	return _half_cached


func _install_deform() -> void:
	# Swap the twin's quads for the dentable subdivided meshes (see
	# ActorMirror3D.make_body_deformable). Retried until it sticks; harmless
	# once installed.
	if _deform_init or _sprite == null:
		return
	if _twin == null or not is_instance_valid(_twin):
		return
	if _twin.has_method("make_body_deformable"):
		if bool(_twin.call("make_body_deformable", _sprite, DEFORM_GRID)):
			if _lights != null:
				_twin.call("make_body_deformable", _lights, DEFORM_GRID)
			_deform_init = true


func get_damage() -> float:
	return clampf(_damage, 0.0, 1.0)


func _register_impact(contact: Vector2, impact: float,
		collider: Object = null) -> void:
	# Crash dent: a permanent crush in the twin's mesh conformed to the
	# collider's real footprint (see _impact_obstacle) plus a brief elastic
	# squash along the local impact axis. Scales with pre-impact travel speed
	# the same way TrafficCar does, so the same hit dents a parked panel and
	# a driven one alike. Light rubs leave no mark.
	_install_deform()
	if _sprite == null or CAR_BODY_TEX == null:
		return
	if impact < CRASH_MIN_SPEED:
		return
	var k := clampf(impact / 1200.0, 0.25, 1.5)
	var spd := linear_velocity.length()
	var speed_t := clampf(spd / DEFORM_SPEED_REF, 0.0, 1.0)
	var speed_scale := lerpf(DEFORM_SPEED_MIN, DEFORM_SPEED_MAX, speed_t)
	var k_eff := k * speed_scale
	var tex_size := CAR_BODY_TEX.get_size()
	if tex_size.x < 1.0 or tex_size.y < 1.0:
		return
	var local := to_local(contact)
	var uv := Vector2(local.x / (tex_size.x * _base_scale.x) + 0.5,
		local.y / (tex_size.y * _base_scale.y) + 0.5)
	uv.x = clampf(uv.x, 0.0, 1.0)
	uv.y = clampf(uv.y, 0.0, 1.0)
	var depth := (DENT_DEPTH_BASE + DENT_DEPTH_GAIN * k) * speed_scale
	var radius := DENT_RADIUS_UV + DENT_RADIUS_GAIN * k_eff
	if _deform_init and _twin != null and is_instance_valid(_twin):
		var ob := _impact_obstacle(collider)
		ob["wrap"] = clampf(k_eff, 0.0, 1.0)
		if _twin.has_method("add_body_impact"):
			_twin.call("add_body_impact", _sprite, uv, radius,
				depth, ob)
		elif _twin.has_method("add_body_dent"):
			_twin.call("add_body_dent", _sprite, uv, radius, depth)
		if _lights != null and _twin.has_method("mirror_body_deformation"):
			_twin.call("mirror_body_deformation", _sprite, _lights)
		if _twin.has_method("body_damage"):
			_damage = clampf(float(_twin.call("body_damage", _sprite)),
				0.0, 1.0)
		else:
			_damage = clampf(_damage + 0.08 * k_eff, 0.0, 1.0)
	else:
		_damage = clampf(_damage + 0.08 * k_eff, 0.0, 1.0)
	var n := local
	if n.length() < 1.0:
		n = Vector2(-1.0, 0.0)
	n = n.normalized()
	var ax := absf(n.x)
	var ay := absf(n.y)
	_squash += Vector2(-ax * SQUASH_BASE * k_eff + ay * SQUASH_BULGE * k_eff,
		-ay * SQUASH_BASE * k_eff + ax * SQUASH_BULGE * k_eff)
	_squash.x = clampf(_squash.x, -0.45, 0.35)
	_squash.y = clampf(_squash.y, -0.45, 0.35)
	_apply_deform()


func receive_bullet_impact(contact: Vector2, strength: float = 1.0,
		_shot_dir: Vector2 = Vector2.ZERO) -> void:
	# A shot leaves a small permanent dimple where it struck. Kept separate
	# from _register_impact on purpose: a bullet has no closing speed to scale
	# with, is far below CRASH_MIN_SPEED, and must never add the elastic
	# squash or a crash-sized dent. Repeated hits accumulate. Parked cars have
	# no driver to knock out, so there is no seat logic (see car.gd).
	_install_deform()
	if _sprite == null or CAR_BODY_TEX == null:
		return
	var tex_size := CAR_BODY_TEX.get_size()
	if tex_size.x < 1.0 or tex_size.y < 1.0:
		return
	var local := to_local(contact)
	var uv := Vector2(local.x / (tex_size.x * _base_scale.x) + 0.5,
		local.y / (tex_size.y * _base_scale.y) + 0.5)
	uv.x = clampf(uv.x, 0.0, 1.0)
	uv.y = clampf(uv.y, 0.0, 1.0)
	var s := clampf(strength, 0.25, 3.0)
	var depth := BULLET_DENT_DEPTH * s
	var radius := BULLET_DENT_RADIUS_UV * (0.85 + 0.15 * s)
	if _deform_init and _twin != null and is_instance_valid(_twin):
		if _twin.has_method("add_body_dent"):
			_twin.call("add_body_dent", _sprite, uv, radius, depth)
		if _lights != null and _twin.has_method("mirror_body_deformation"):
			_twin.call("mirror_body_deformation", _sprite, _lights)
		if _twin.has_method("body_damage"):
			_damage = clampf(float(_twin.call("body_damage", _sprite)),
				0.0, 1.0)
		else:
			_damage = clampf(_damage + BULLET_DENT_DAMAGE, 0.0, 1.0)
	else:
		_damage = clampf(_damage + BULLET_DENT_DAMAGE, 0.0, 1.0)
	_apply_deform()


func _to_mesh(local: Vector2) -> Vector2:
	# Car-local px -> dent-mesh px (mesh frame: x = texture px centered,
	# +y = texture up; see ActorMirror3D._build_deform_mesh).
	return Vector2(local.x / _base_scale.x, -local.y / _base_scale.y)


func _impact_obstacle(collider: Object) -> Dictionary:
	# Sample the collider's 2D footprint and return it in dent-mesh space
	# for ActorMirror3D.add_body_impact ({} when unknown: gaussian dent).
	# Same rules as TrafficCar._impact_obstacle (see car.gd).
	if collider == null or collider == self:
		return {}
	if not (collider is Node2D) or not is_instance_valid(collider):
		return {}
	var col := collider as Node2D
	var sc := _base_scale.x
	if sc < 0.01:
		return {}
	if (collider as Node).is_in_group("traffic_cars") \
			and (collider as Node).has_method("_half_extents"):
		var he: Vector2 = (collider as Node).call("_half_extents")
		return {"kind": "obb", "center": _to_mesh(to_local(col.global_position)),
			"half": he / sc,
			"angle": -(col.global_rotation - global_rotation)}
	var trunk: Variant = (collider as Node).get("trunk_radius")
	if trunk != null and float(trunk) > 0.0:
		var foot: Variant = (collider as Node).get("foot")
		if foot is Vector2 and (foot as Vector2).x > 0.0 \
				and (foot as Vector2).y > 0.0:
			return {"kind": "obb",
				"center": _to_mesh(to_local(col.global_position)),
				"half": (foot as Vector2) * 0.5 / sc,
				"angle": -(col.global_rotation - global_rotation)}
		return {"kind": "circle",
			"center": _to_mesh(to_local(col.global_position)),
			"radius": float(trunk) / sc}
	if collider is CollisionObject2D:
		for child in (collider as Node).get_children():
			if not (child is CollisionShape2D):
				continue
			var cs := child as CollisionShape2D
			if cs.shape == null:
				continue
			var c_world: Vector2 = col.to_global(cs.position)
			var center := _to_mesh(to_local(c_world))
			var gs: Vector2 = col.global_scale * cs.scale
			if cs.shape is CircleShape2D:
				var r := (cs.shape as CircleShape2D).radius \
					* maxf(absf(gs.x), absf(gs.y))
				if r > 0.5:
					return {"kind": "circle", "center": center,
						"radius": r / sc}
			elif cs.shape is RectangleShape2D:
				var sz: Vector2 = (cs.shape as RectangleShape2D).size \
					* gs.abs()
				if sz.x > 1.0 and sz.y > 1.0:
					return {"kind": "obb", "center": center,
						"half": sz * 0.5 / sc,
						"angle": -((col.global_rotation + cs.rotation) \
							- global_rotation)}
			elif cs.shape is CapsuleShape2D:
				var cap := cs.shape as CapsuleShape2D
				var r2 := (cap.radius + cap.height * 0.5) \
					* maxf(absf(gs.x), absf(gs.y))
				if r2 > 0.5:
					return {"kind": "circle", "center": center,
						"radius": r2 / sc}
			break
	return {}


func _apply_deform() -> void:
	# Sprite scale = pristine x elastic squash x permanent crumple. The twin
	# mirrors sprite scale every frame, so the 3D body follows.
	if _sprite == null:
		return
	var crumple := Vector2(1.0 - CRUMPLE_SHORTEN * _damage,
		1.0 + CRUMPLE_BULGE * _damage)
	_sprite.scale = Vector2(
		_base_scale.x * (1.0 + _squash.x) * crumple.x,
		_base_scale.y * (1.0 + _squash.y) * crumple.y)
	if _lights != null:
		_lights.scale = _sprite.scale


func _tick_deform(delta: float) -> void:
	_install_deform()
	if _squash.length_squared() < 0.0000004:
		if _squash != Vector2.ZERO:
			_squash = Vector2.ZERO
			_apply_deform()
		return
	_squash *= exp(-SQUASH_DECAY * delta)
	if _squash.length_squared() < 0.0000004:
		_squash = Vector2.ZERO
	_apply_deform()


## Overlap scan for walkers (see car.gd._check_pedestrian_hits). A sliding
## loose car injures or instantly kills a walker it covers.
func _check_pedestrian_hits(cvel: Vector2) -> void:
	if get_tree() == null or cvel.length() < 50.0:
		return
	var peds := get_tree().get_nodes_in_group("pedestrians")
	if peds.is_empty():
		return
	var sc := 1.0
	if CAR_BODY_TEX != null:
		var w := CAR_BODY_TEX.get_size().x
		if w > 1.0:
			sc = TARGET_LENGTH / w
	var half := Vector2(TARGET_LENGTH, 200.0) * 0.5
	if CAR_BODY_TEX != null:
		half = CAR_BODY_TEX.get_size() * sc * HITBOX_SHRINK * 0.5
	var scan2 := PED_SCAN_DIST * PED_SCAN_DIST
	for n in peds:
		if not (n is Node2D) or not is_instance_valid(n):
			continue
		if (n as Node).is_queued_for_deletion():
			continue
		if (n as Node).has_method("is_dead") \
				and bool((n as Node).call("is_dead")):
			continue
		var ped := n as Node2D
		if ped.global_position.distance_squared_to(global_position) > scan2:
			continue
		var local := to_local(ped.global_position)
		var pr := 55.0
		if (n as Node).has_method("soft_radius"):
			pr = float((n as Node).call("soft_radius"))
		if absf(local.x) > half.x + pr:
			continue
		if absf(local.y) > half.y + pr:
			continue
		if (n as Node).has_method("apply_car_hit"):
			(n as Node).call("apply_car_hit", global_position, cvel)


func _exit_tree() -> void:
	if _twin != null and is_instance_valid(_twin):
		_twin.queue_free()
