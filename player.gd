extends CharacterBody2D
## Port of Actors.sprite3 `player` script (Game Tick / Player Controls /
## General Actor Script / Control Method / Step / Adjust to camera).
##
## Scratch state ported:
##   myX,myY -> position, myDirection (aim, Scratch degrees),
##   bodyDirection (torso, Scratch degrees), xVelocity/yVelocity (Scratch units),
##   avgVelocity, turnVelocity, punchAnimTween, myWeapon, isFiringWeapon,
##   weaponCooldown, myHP.
## Scratch Y-up is mapped to Godot Y-down (position.y -= yVel).

const SCRATCH_TO_GODOT := PI / 180.0
const ActorMirror := preload("res://actor_3d.gd")
const CityLayout := preload("res://city.gd")
const Bullet := preload("res://bullet.gd")

# Tuning (Scratch Step used 4*speed per tick, decay *0.7 per tick).
@export var step_base := 700
@export var sprint_mult := 2.1
@export var damping := 6.0 # exponential decay approximating *0.7/tick
@export var turn_lerp := 8.0
@export var max_hp := 10
@export var bob_stride := 0.045 # rad of bob phase per pixel moved (freq scales with speed)
@export var bob_run_cap_mult := 1 # cap bob phase rate to walk speed * this while running
@export var bob_amp_body := 0.06 # fractional size pulse at full speed
@export var bob_amp_head := 0.08
@export var bob_phase_offset := PI # head counter-bobs against body
@export var punch_range_mult := 0.95 # how much further fists travel on a punch
@export var left_outward := 0.0 # lead-hand stagger (0 = straight across the shoulders)
@export var rest_back := 0.0 # pull hands back along the BODY forward axis at rest (0 = on shoulder line)
@export var rest_side := -8.0 # pad outside the BODY shoulder tips at rest (0 = on the tips, -8 = tucked in)
# Punch shape tuning.
@export var punch_reach := 100.0 # forward drive per punch unit
@export var punch_scale := 1.05 # overall punch distance multiplier
@export var hook_deg := 19.5 # slight-curve angle per punch unit
@export var hook_side := 0.42 # how much curve moves inward laterally
@export var guard_push := 12.0 # guard (non-punching) fist forward nudge at full punch
@export var tuck_back := 4.0 # guard retract per punch unit
@export var tuck_out := 2.0 # guard flare per punch unit
@export var cam_lead := 0.9 # fraction of player->mouse distance the camera shifts
@export var cam_max_offset := 99999.0 # clamp for camera look-ahead (px)
@export var cam_smoothing_speed := 8.0 # smoothing for look-ahead offset only
@export var cam_zoom_base := 0.4 # normal zoom while still / moving slow
@export var cam_zoom_out := 0.3 # zoomed out while running (fast)
@export var cam_zoom_drive := 0.2 # zoomed out while driving (fast car)
@export var cam_drive_full_speed := 3060.0 # car speed (px/s) at full drive zoom-out (1700 * 1.8)
@export var cam_zoom_speed := 2.5 # smoothing for zoom transitions
@export var cam_still_thresh := 60.0 # speed (px/s) below this counts as still
@export var cam_run_thresh := 900.0 # speed (px/s) at/above this counts as full run
@export var shake_max_px := 12.0 # peak camera offset at full trauma
@export var shake_decay := 2.5 # trauma units drained per second
@export var shake_pistol := 0.35 # trauma added per pistol shot
@export var shake_ak := 0.22 # trauma added per ak-47 shot
@export var shake_dynamite := 0.6 # trauma added per dynamite throw
@export var punch_ready_radius := 48.0 # punching fist must return within this (px, head space) of its rest anchor before the next punch
@export var punch_rest_tween := 0.4 # punch_tween at/below this counts as hands at rest
@export var chest_ready_radius := 60.0 # fist within this of the chest (HeadPivot origin) counts as chambered
# Car-impact tuning: genuine fling scales with car speed. Hit velocity =
# away * (car_fling_away + car_speed * car_fling_speed_gain) + car_vel * car_fling_carry.
@export var car_fling_away := 1400.0 # base shove away from the car center (px/s)
@export var car_fling_speed_gain := 1.2 # extra away-shove per px/s of car speed
@export var car_fling_carry := 2.0 # how much of the car's own velocity is imparted
@export var car_fling_max := 5200.0 # hard cap on the resulting fling (px/s)
@export var car_hit_cooldown := 1.0 # i-frames after a car hit (s)
@export var car_hit_stun := 0.35 # input cut while tumbling (s)
@export var car_hit_min_speed := 120.0 # car slower than this just blocks, no fling
# NOTE: removed cam_y_boost / Y-aspect scaling: it created a camera->aim
# feedback loop (gain >1 on Y in widescreen) that rotated aim without mouse
# input. Camera must stay isotropic so offset stays collinear with aim.

var my_direction := 90.0 # Scratch degrees, 90 = right
var body_direction := 90.0
var x_vel := 0.0
var y_vel := 0.0 # Scratch Y-up positive
var avg_velocity := 0.0
var punch_tween := 0.0
var my_weapon := "nothing" # nothing | pistol | ak-47 | dynamite
var is_firing := false
var input_enabled := true # map editor sets false to take over input
var weapon_cooldown := 0.0
var my_hp := 10
var bob_phase := 0.0
# Last-frame rest anchors in head space (written by _update_render, read by
# _can_throw_punch). Lets the punch cooldown compare the live fist position
# against where the hands rest against the torso.
var _rest_l_head := Vector2.ZERO
var _rest_r_head := Vector2.ZERO
var _rest_valid := false
var _car_hit_cd := 0.0 # counts down; blocks repeat car hits while > 0
var _hit_stun := 0.0 # counts down; movement input ignored while > 0
var _shake := 0.0 # screen-shake trauma 0..1, added on fire, decays over time
var _cam_base := Vector2.ZERO # smoothed look-ahead without shake
var _cam_base_init := false
var _flash_time := 0.0 # counts down while the muzzle flash is visible
var muzzle_flash: Sprite2D = null # fire.svg sprite glued to the muzzle tip
# Car enter/exit state: the traffic car we are riding, if any.
var current_car: Node2D = null
var _f_prev := false # edge detect for the F enter/exit key
var _twin: Node3D = null # ActorMirror3D twin, hidden while driving
var _saved_layer := 1
var _saved_mask := 1

# Dynamic grip: distance from center to weapon breech + derived base offsets.
# Recomputed from texture sizes so longer guns (AK-47) sit further out.
var arms_base_x := 130.0
var hands_base_x := 100.0
var hands_base_y := 16.0
const GRIP_MARGIN := 60
const MUZZLE_INSET := 12.0
const TEX_FIRE: Texture2D = preload("res://assets/actors/fire.svg")
const FLASH_DURATION := 0.06 # seconds the fire.svg stays visible per shot
const FLASH_FORWARD := 30.0 # px ahead of the Muzzle marker (about half the flash width scaled)

@onready var body_pivot: Node2D = $BodyPivot
@onready var head_pivot: Node2D = $HeadPivot
@onready var body_sprite: Sprite2D = $BodyPivot/Body
@onready var head_sprite: Sprite2D = $HeadPivot/Head
@onready var hands_l: Sprite2D = $HeadPivot/HandsL
@onready var hands_r: Sprite2D = $HeadPivot/HandsR
@onready var arms: Sprite2D = $HeadPivot/Arms
@onready var muzzle: Marker2D = $HeadPivot/Muzzle
@onready var cam: Camera2D = $Camera2D
@onready var audio: AudioStreamPlayer2D = $Gunshot
@onready var tex_hands_l: Texture2D = preload("res://assets/actors/hands-L.svg")
@onready var tex_hands_l_fist: Texture2D = preload("res://assets/actors/hands-L-FIST.svg")
@onready var tex_hands_r: Texture2D = preload("res://assets/actors/hands-R.svg")
@onready var tex_hands_r_fist: Texture2D = preload("res://assets/actors/hands-R-FIST.svg")
@onready var tex_arms_pistol: Texture2D = preload("res://assets/actors/arms-pistol.svg")
@onready var tex_arms_ak: Texture2D = preload("res://assets/actors/arms-ak-47.svg")
@onready var tex_arms_dyn: Texture2D = preload("res://assets/actors/arms-dynamite.svg")
@onready var snd_pistol: AudioStream = preload("res://assets/actors/pistol.wav")
@onready var snd_ak: AudioStream = preload("res://assets/actors/ak-47.wav")


func _ready() -> void:
	# Game Start equivalent: myHP=10, myWeapon=nothing, skin=PLAYER.
	my_hp = max_hp
	my_weapon = "nothing"
	punch_tween = 0.0
	_update_weapon_visuals()
	_build_muzzle_flash()
	if cam:
		cam.make_current()
		_cam_base = cam.position
		_cam_base_init = true
	# 2D layer in 3D: flat shadow-casting twin under City3D. The 2D sprites
	# stay the logic/visual-state model; their own rendering is hidden by
	# the twin (source root faded), so towers can properly occlude the actor.
	var twin := ActorMirror.new()
	twin.source = self
	_twin = twin
	var layer := get_parent().get_node_or_null("City3D")
	if layer != null:
		layer.add_child(twin)
	else:
		get_parent().add_child(twin)


func scratch_to_godot_rot(scratch_deg: float) -> float:
	# Scratch 0=up, 90=right. Godot 0=right, +clockwise.
	return deg_to_rad(scratch_deg - 90.0)


func godot_to_scratch_dir(godot_vec: Vector2) -> float:
	# Vector in Godot space -> Scratch degrees (directionTo equivalent).
	# Scratch angle = 90 + atan2(dy_down?, dx)? Derive: Godot angle 0=right.
	# Scratch = GodotDeg + 90.
	var g := rad_to_deg(godot_vec.angle())
	var s := g + 90.0
	while s > 180.0:
		s -= 360.0
	while s <= -180.0:
		s += 360.0
	return s


func return_degrees(from_deg: float, to_deg: float) -> float:
	# Port of `return degrees direction1 direction2` custom block.
	var d := to_deg - from_deg
	while d > 180.0:
		d -= 360.0
	while d < -180.0:
		d += 360.0
	return d


func step(step_amt: float, add_rotation_deg: float) -> void:
	# Port of `Step step addRotation`: xVel += sin, yVel += cos.
	var a := deg_to_rad(my_direction + add_rotation_deg)
	x_vel += sin(a) * step_amt
	y_vel += cos(a) * step_amt


func _can_throw_punch() -> bool:
	# Punch cooldown: only allow a new punch once the punching fist has
	# returned close to the chest, or the hands are back at rest.
	if punch_tween <= punch_rest_tween:
		return true # hands at rest (timer has decayed)
	if not _rest_valid or hands_r == null or hands_l == null:
		return true # no pose history yet (first frames)
	if hands_r.position.distance_to(_rest_r_head) <= punch_ready_radius \
			and hands_l.position.distance_to(_rest_l_head) <= punch_ready_radius:
		return true # hands at rest (pose has returned)
	if hands_r.position.length() <= chest_ready_radius:
		return true # punching fist chambered close to the chest
	return false


func _control_method(delta: float) -> void:
	# Port of `Control Method`: keyboard+mouse, gamepad if connected.
	# The map editor disables gameplay input while placing things.
	if not input_enabled:
		is_firing = false
		return
	# Tumbling from a car hit: aim still tracks, but WASD can't
	# instantly cancel the fling momentum.
	if _hit_stun > 0.0:
		is_firing = false
		return
	var speed := 1
	var joy_id := -1
	for i in range(4):
		if Input.is_joy_known(i):
			joy_id = i
			break
	if joy_id >= 0 and Input.get_joy_axis(joy_id, JOY_AXIS_LEFT_X) != 0.0:
		# Gamepad branch (simplified from Scratch Gamepad blocks).
		var lx := Input.get_joy_axis(joy_id, JOY_AXIS_LEFT_X)
		var ly := Input.get_joy_axis(joy_id, JOY_AXIS_LEFT_Y)
		var rx := Input.get_joy_axis(joy_id, JOY_AXIS_RIGHT_X)
		var ry := Input.get_joy_axis(joy_id, JOY_AXIS_RIGHT_Y)
		if Vector2(rx, ry).length() > 0.2:
			my_direction = godot_to_scratch_dir(Vector2(rx, ry))
		elif Vector2(lx, ly).length() > 0.2:
			my_direction = godot_to_scratch_dir(Vector2(lx, ly))
		x_vel += lx * step_base * speed * delta * 4.0
		y_vel += -ly * step_base * speed * delta * 4.0
		# Sprint on LB/RB, fire on A/RT-axis (Scratch buttons 7/8/5 port).
		if Input.is_joy_button_pressed(joy_id, JOY_BUTTON_LEFT_SHOULDER):
			speed = sprint_mult
		var rt := Input.get_joy_axis(joy_id, JOY_AXIS_TRIGGER_RIGHT)
		is_firing = Input.is_joy_button_pressed(joy_id, JOY_BUTTON_A) or rt > 0.3
		if Input.is_joy_button_pressed(joy_id, JOY_BUTTON_X) and my_weapon == "nothing":
			if _can_throw_punch():
				punch_tween = 3.0
				body_direction = my_direction
		return

	# Keyboard + mouse branch.
	if Input.is_physical_key_pressed(KEY_SHIFT):
		speed = sprint_mult
	# Mouse aim from screen-space (viewport center -> mouse), NOT from
	# get_global_mouse_position(). World-space aim includes the look-ahead
	# camera offset, so the camera moving re-aims the player (feedback loop).
	var to_mouse := get_stable_aim_vector()
	if to_mouse.length() > 1.0:
		my_direction = godot_to_scratch_dir(to_mouse)
	if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
		step(step_base * speed * delta * 4.0, 0.0)
	if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
		step(-step_base * 0.5 * speed * delta * 4.0, 0.0)
	if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
		step(step_base * speed * delta * 4.0, 90.0)
	if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
		step(step_base * speed * delta * 4.0, -90.0)

	var mouse_down := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	if my_weapon == "nothing":
		is_firing = mouse_down
		if mouse_down and _can_throw_punch():
			punch_tween = 3.0
			body_direction = my_direction
	else:
		is_firing = mouse_down

	# Weapon switch (port of Switch items / Update Weapon): keys 1-4.
	if Input.is_physical_key_pressed(KEY_1):
		my_weapon = "nothing"
		_update_weapon_visuals()
	elif Input.is_physical_key_pressed(KEY_2):
		my_weapon = "pistol"
		_update_weapon_visuals()
	elif Input.is_physical_key_pressed(KEY_3):
		my_weapon = "ak-47"
		_update_weapon_visuals()
	elif Input.is_physical_key_pressed(KEY_4):
		my_weapon = "dynamite"
		_update_weapon_visuals()


func _general_actor_script(delta: float) -> void:
	# Port of `General Actor Script`: decay, integrate, turn, punch/weapon timers.
	_car_hit_cd = maxf(0.0, _car_hit_cd - delta)
	_hit_stun = maxf(0.0, _hit_stun - delta)
	var decay_f := exp(-damping * delta)
	x_vel *= decay_f
	y_vel *= decay_f
	# Vector clamp (not per-axis): walking never nears the cap, but a
	# car fling needs headroom well above walk speed to feel genuine.
	var _spd := Vector2(x_vel, y_vel)
	if _spd.length() > car_fling_max:
		_spd = _spd.normalized() * car_fling_max
		x_vel = _spd.x
		y_vel = _spd.y
	# True speed (Scratch-space length == Godot-space length) drives
	# avg_velocity for torso turn rate.
	var vel_len := Vector2(x_vel, y_vel).length()
	avg_velocity = clampf(vel_len / 900.0, 0.0, 1.0)
	# Walk bob: quick sine phase advances with distance moved so both
	# frequency and amplitude scale with velocity (still = no bob).
	# Cap the phase rate to walk speed * bob_run_cap_mult so running
	# doesn't make the bobbing oscillate extremely fast.
	var walk_speed := step_base * 4.0 / maxf(damping, 0.01)
	var bob_vel := minf(vel_len, walk_speed * bob_run_cap_mult)
	bob_phase = fmod(bob_phase + bob_vel * bob_stride * delta, TAU)

	# myX += xVel, myY += yVel (Scratch Y-up -> Godot Y-down invert).
	# Use move_and_slide so StaticBody2D buildings block the player.
	velocity = Vector2(x_vel, -y_vel)
	move_and_slide()
	# Keep Scratch-space velocities in sync if we slid along a wall.
	x_vel = velocity.x
	y_vel = -velocity.y
	# Car impact from our side (covers the case where we run into the
	# car after it already moved this frame). The car also calls
	# apply_car_hit itself; the cooldown dedupes the same-frame double.
	for i in range(get_slide_collision_count()):
		var _sc := get_slide_collision(i)
		var _cc := _sc.get_collider()
		if _cc != null and (_cc as Node).is_in_group("traffic_cars"):
			# Hugging a slow car's side to enter it is not a hit.
			if (_cc as Node).has_method("can_enter_from"):
				if bool((_cc as Node).call("can_enter_from", global_position)):
					break
			var _cv := Vector2.ZERO
			if (_cc as Node).has_method("travel_velocity"):
				_cv = (_cc as Node).call("travel_velocity")
			if _cv.length() > car_hit_min_speed:
				apply_car_hit((_cc as Node2D).global_position, _cv)
			break
	# Island waterline: grass and beach are walkable, surf is not.
	var _pre_clamp := global_position
	global_position = CityLayout.clamp_to_island(global_position, CityLayout.ISLAND_MARGIN)
	# Treat the shoreline like a wall: kill the velocity component that
	# pushes out to sea (correction points inland, so -correction is the
	# outward normal). Tangential velocity is kept, so sliding along the
	# beach feels like sliding along any other wall instead of jittering
	# or getting dragged sideways by the clamp fighting next frame's move.
	var _corr := global_position - _pre_clamp
	if _corr.length_squared() > 0.000001:
		var _out := -_corr.normalized()
		var _vn := velocity.dot(_out)
		if _vn > 0.0:
			velocity -= _out * _vn
			x_vel = velocity.x
			y_vel = -velocity.y

	# bodyDirection chases myDirection (Scratch `return degrees` * turnVelocity).
	var diff := return_degrees(body_direction, my_direction)
	var rate: float = lerpf(2.0, 10.0, avg_velocity)
	body_direction += diff * clampf(rate * delta, 0.0, 1.0)

	punch_tween *= exp(-10.0 * delta)
	if punch_tween < 0.001:
		punch_tween = 0.0
	weapon_cooldown = maxf(0.0, weapon_cooldown - delta * 10.0)

	# Firing (pistol/ak-47 spawn tracer + smoke-trail bullets; dynamite
	# lobs a slow heavy-smoke stick).
	if is_firing and weapon_cooldown <= 0.0 and my_weapon != "nothing":
		if my_weapon == "dynamite":
			weapon_cooldown = 2.0
			add_screen_shake(shake_dynamite)
			_fire_bullet("dynamite")
		else:
			weapon_cooldown = 1.0 if my_weapon == "pistol" else 0.35
			audio.stream = snd_ak if my_weapon == "ak-47" else snd_pistol
			audio.pitch_scale = randf_range(0.95, 1.05)
			audio.play()
			add_screen_shake(1.0) # bullet fire snaps instantly to max shake
			_fire_bullet(my_weapon)


func _fire_bullet(kind: String) -> void:
	# Spawn a smoke-trailing projectile from the muzzle along the aim.
	var holder := get_parent()
	if holder == null:
		holder = get_tree().current_scene
	if holder == null:
		return
	if get_tree().get_nodes_in_group("bullets").size() > 220:
		return # too many live tracers/smoke emitters; drop this shot
	# Scratch aim (0=up, 90=right) -> Godot Y-down direction.
	var a := deg_to_rad(my_direction)
	var dir := Vector2(sin(a), -cos(a)).normalized()
	# Per-weapon spread so full-auto AK sprays a little.
	var spread_deg := 1.5
	if kind == "ak-47":
		spread_deg = 3.5
	elif kind == "dynamite":
		spread_deg = 1.0
	dir = dir.rotated(deg_to_rad(randf_range(-spread_deg, spread_deg)))
	var from := global_position + dir * 90.0
	if muzzle != null and kind != "dynamite":
		from = muzzle.global_position
	elif muzzle != null:
		from = global_position + dir * 90.0 # thrown from the hand
	Bullet.spawn(holder, from, dir, kind, Vector2(x_vel, -y_vel))
	_show_muzzle_flash(kind)


func add_screen_shake(amount: float) -> void:
	# Trauma-based shake: small hits stack, offset scales with trauma^2
	# so a single shot is slight but rapid fire still kicks.
	_shake = clampf(_shake + amount, 0.0, 1.0)


func is_in_car() -> bool:
	return current_car != null and is_instance_valid(current_car)


func find_enterable_car() -> Node2D:
	# Nearest traffic car whose side we are hugging (see car.can_enter_from).
	var best: Node2D = null
	var best_d := INF
	for n in get_tree().get_nodes_in_group("traffic_cars"):
		if not (n is Node2D):
			continue
		if not (n as Node).has_method("can_enter_from"):
			continue
		if not bool((n as Node).call("can_enter_from", global_position)):
			continue
		var d := global_position.distance_to((n as Node2D).global_position)
		if d < best_d:
			best_d = d
			best = n
	return best


func try_enter_car() -> bool:
	if is_in_car():
		return false
	var car := find_enterable_car()
	if car == null:
		return false
	enter_car(car)
	return true


func enter_car(car: Node2D) -> void:
	current_car = car
	car.call("enter", self)
	_saved_layer = collision_layer
	_saved_mask = collision_mask
	collision_layer = 0
	collision_mask = 0
	var col := get_node_or_null("Collision")
	if col is CollisionShape2D:
		(col as CollisionShape2D).set_deferred("disabled", true)
	visible = false
	if _twin != null and is_instance_valid(_twin):
		(_twin as Node3D).visible = false
	x_vel = 0.0
	y_vel = 0.0
	velocity = Vector2.ZERO
	is_firing = false


func exit_car() -> void:
	if not is_in_car():
		current_car = null
		return
	var car := current_car
	var pos: Vector2 = global_position
	if (car as Node).has_method("get_exit_pos"):
		pos = (car as Node).call("get_exit_pos")
	if (car as Node).has_method("exit_car"):
		(car as Node).call("exit_car")
	current_car = null
	collision_layer = _saved_layer
	collision_mask = _saved_mask
	var col := get_node_or_null("Collision")
	if col is CollisionShape2D:
		(col as CollisionShape2D).set_deferred("disabled", false)
	visible = true
	if _twin != null and is_instance_valid(_twin):
		(_twin as Node3D).visible = true
	global_position = CityLayout.clamp_to_island(pos, CityLayout.ISLAND_MARGIN)
	x_vel = 0.0
	y_vel = 0.0
	velocity = Vector2.ZERO
	_car_hit_cd = 0.5 # brief grace so the parked car doesn't instantly fling us


func _f_just_pressed() -> bool:
	var down := Input.is_physical_key_pressed(KEY_F)
	var just := down and not _f_prev
	_f_prev = down
	return just


func _physics_process(delta: float) -> void:
	# F enter/exit edge handling (skipped while the map editor owns input).
	var f_pressed := false
	if input_enabled:
		f_pressed = _f_just_pressed()
	else:
		_f_prev = Input.is_physical_key_pressed(KEY_F)
	if f_pressed and input_enabled:
		if is_in_car():
			exit_car()
		else:
			try_enter_car()
	if is_in_car():
		# Ride along: player body follows the car so the Camera2D (child
		# of the player) and the traffic view ring track the drive.
		if current_car != null and is_instance_valid(current_car):
			global_position = (current_car as Node2D).global_position
		is_firing = false
		_car_hit_cd = maxf(_car_hit_cd - delta, 0.0)
		_hit_stun = maxf(_hit_stun - delta, 0.0)
		_tick_muzzle_flash(delta)
		_update_camera(delta)
		_update_render(delta)
		return
	_control_method(delta) # Player Controls -> Control Method
	_general_actor_script(delta) # Player tick -> General Actor Script
	_tick_muzzle_flash(delta)
	_update_camera(delta) # Camera2D lead follows stable screen-space vector.
	_update_render(delta)


func _update_weapon_visuals() -> void:
	var unarmed := my_weapon == "nothing"
	hands_l.visible = unarmed
	hands_r.visible = unarmed
	arms.visible = not unarmed
	if muzzle_flash != null and (unarmed or my_weapon == "dynamite"):
		muzzle_flash.visible = false
		_flash_time = 0.0
	match my_weapon:
		"pistol":
			arms.texture = tex_arms_pistol
		"ak-47":
			arms.texture = tex_arms_ak
		"dynamite":
			arms.texture = tex_arms_dyn
		_:
			pass
	_layout_weapon()


func _layout_weapon() -> void:
	# Dynamic push-out: breech = torso half-width + margin,
	# arms center = breech + gun half-length, grip + muzzle follow.
	# Longer textures (AK-47) therefore sit further forward automatically.
	if my_weapon == "nothing":
		# Unarmed rest = shoulder tips: X on the shoulder line (0 forward),
		# Y at half the body length. rest_back/rest_side are zero-pad offsets.
		var body_h := 42.0
		if body_sprite != null and body_sprite.texture != null:
			body_h = body_sprite.texture.get_size().y * body_sprite.scale.y
		hands_base_x = 0.0
		hands_base_y = body_h * 0.5
		return
	if arms.texture == null:
		return
	var arms_w: float = arms.texture.get_size().x * arms.scale.x
	var body_w := 50.0
	if body_sprite.texture != null:
		body_w = body_sprite.texture.get_size().x * body_sprite.scale.x
	var breech: float = body_w * 0.5 + GRIP_MARGIN
	arms_base_x = breech + arms_w * 0.5
	hands_base_x = arms_base_x - arms_w * 0.2
	hands_base_y = 16.0
	muzzle.position = Vector2(arms_base_x + arms_w * 0.5 - MUZZLE_INSET, 0.0)


func _build_muzzle_flash() -> void:
	# Persistent fire.svg sprite parented to the Muzzle marker so it tracks
	# the gun tip through aim rotation and weapon layout automatically.
	# Created here (before the ActorMirror3D twin below) so the 3D twin
	# picks it up and mirrors its visibility each frame.
	if muzzle == null:
		return
	muzzle_flash = Sprite2D.new()
	muzzle_flash.name = "MuzzleFlash"
	muzzle_flash.texture = TEX_FIRE
	muzzle_flash.position = Vector2(FLASH_FORWARD, 0.0)
	muzzle_flash.z_index = 4 # above the gun, below nothing that matters
	muzzle_flash.visible = false
	# Additive blending: fire.svg's glow disc is a black-background raster,
	# so normal (mix) blending shows the black box fully opaque. Adding
	# makes black contribute zero (invisible) and the flame glow.
	var add_mat := CanvasItemMaterial.new()
	add_mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	muzzle_flash.material = add_mat
	muzzle.add_child(muzzle_flash)


func _show_muzzle_flash(kind: String) -> void:
	# Flash fire.svg at the muzzle tip for FLASH_DURATION. Each shot
	# re-randomizes rotation/scale so full-auto flickers instead of
	# sitting static. Guns only: dynamite throws don't flash.
	if muzzle_flash == null or kind == "dynamite":
		return
	var s := 2.0
	if kind == "ak-47":
		s = randf_range(2.2, 2.8)
	else:
		s = randf_range(1.8, 2.3)
	muzzle_flash.scale = Vector2(s, s)
	muzzle_flash.rotation = randf_range(-0.26, 0.26)
	muzzle_flash.flip_v = randi() % 2 == 0
	muzzle_flash.visible = true
	_flash_time = FLASH_DURATION


func _tick_muzzle_flash(delta: float) -> void:
	if _flash_time <= 0.0:
		return
	_flash_time -= delta
	if _flash_time <= 0.0 and muzzle_flash != null:
		muzzle_flash.visible = false


func get_stable_aim_vector() -> Vector2:
	# Screen-space player->mouse in world units, independent of camera offset.
	# get_global_mouse_position() = canvas_transform.inverse() * mouse_screen,
	# which moves when the look-ahead camera moves, even if the OS mouse is
	# still. Measuring from the viewport center instead breaks that loop, so
	# aim only changes when the mouse (or viewport size) actually changes.
	# With an isotropic camera offset this stays collinear with the true
	# player->crosshair vector, so aim still points at the crosshair.
	if cam == null:
		var fallback := get_global_mouse_position() - global_position
		return fallback
	var view_size := get_viewport().get_visible_rect().size
	var mouse_screen := get_viewport().get_mouse_position()
	var center := view_size * 0.5
	var z := cam.zoom
	if absf(z.x) < 0.001 or absf(z.y) < 0.001:
		return Vector2.ZERO
	return Vector2(
		(mouse_screen.x - center.x) / z.x,
		(mouse_screen.y - center.y) / z.y
	)


func _update_camera(delta: float) -> void:
	# The map editor drives the camera itself (pan/zoom); leave it alone.
	if not input_enabled:
		return
	# Mouse look-ahead driven by the stable screen-space vector (no feedback).
	# Only the relative offset is smoothed here. Do NOT use Camera2D
	# position_smoothing: it smooths the camera's global position, so it lags
	# behind parent (player) movement and injects sideways error into aim.
	if cam == null:
		return
	if not _cam_base_init:
		_cam_base = cam.position
		_cam_base_init = true
	cam.position_smoothing_enabled = false
	var desired := get_stable_aim_vector() * cam_lead
	if desired.length() > cam_max_offset:
		desired = desired.normalized() * cam_max_offset
	desired = _clamp_lookahead_to_walls(desired)
	var w := 1.0 - exp(-cam_smoothing_speed * delta)
	_cam_base = _cam_base.lerp(desired, w)
	# Trauma shake decays, offset scales with trauma^2 for a slight kick
	# that eases out. Applied to position (not offset) so City3D, which
	# mirrors pcam.position for its look-ahead, shakes in sync.
	_shake = maxf(0.0, _shake - shake_decay * delta)
	var shake_off := Vector2.ZERO
	if _shake > 0.0:
		var s := _shake * _shake * shake_max_px
		shake_off = Vector2(randf_range(-s, s), randf_range(-s, s))
	cam.position = _cam_base + shake_off
	# Speed-based zoom: base zoom when still, out when running, further
	# out while driving (1.4x zoomed out anytime in a car). On foot the
	# whole still->run range is 1.35x zoomed out. Keeps zoom
	# isotropic (Vector2 square) so aim
	# stays collinear. Driving uses the car's true velocity (player
	# x_vel/y_vel are zero while riding) and eases from run-zoom when
	# parked to drive-zoom at speed, so entering a car already zooms out.
	var speed := Vector2(x_vel, y_vel).length()
	var target_zoom := 0.0
	if is_in_car() and current_car != null and is_instance_valid(current_car):
		var car_speed := speed
		if (current_car as Node).has_method("get_crash_velocity"):
			car_speed = ((current_car as Node).call("get_crash_velocity") as Vector2).length()
		elif current_car.get("velocity") is Vector2:
			car_speed = (current_car.get("velocity") as Vector2).length()
		var td := clampf((car_speed - cam_still_thresh) / maxf(cam_drive_full_speed - cam_still_thresh, 1.0), 0.0, 1.0)
		target_zoom = lerpf(cam_zoom_out, cam_zoom_drive, td) / 1.4
	else:
		var t := clampf((speed - cam_still_thresh) / maxf(cam_run_thresh - cam_still_thresh, 1.0), 0.0, 1.0)
		target_zoom = lerpf(cam_zoom_base, cam_zoom_out, t) / 1.35
	var wz := 1.0 - exp(-cam_zoom_speed * delta)
	cam.zoom = cam.zoom.lerp(Vector2(target_zoom, target_zoom), wz)


func _clamp_lookahead_to_walls(desired: Vector2) -> Vector2:
	# Raycast player -> mouse in 3D; if a tower is between us and where the
	# camera wants to go, stop the look-ahead at the wall face so neither
	# camera (2D tracks this offset, 3D mirrors it) ends up inside a building.
	if desired.length() < 1.0:
		return desired
	var cam3d := get_viewport().get_camera_3d()
	if cam3d == null:
		return desired
	var mp := get_viewport().get_mouse_position()
	var ro := cam3d.project_ray_origin(mp)
	var rn := cam3d.project_ray_normal(mp)
	if absf(rn.y) < 0.00001:
		return desired
	var t := -ro.y / rn.y
	if t <= 0.0:
		return desired
	var mouse3 := ro + rn * t # mouse on the y=0 ground plane
	var eye := Vector3(global_position.x, 120.0, global_position.y)
	if (mouse3 - eye).length() < 1.0:
		return desired
	var query := PhysicsRayQueryParameters3D.create(eye, mouse3)
	query.collide_with_areas = false
	query.collide_with_bodies = true
	# Layer 1 only (towers): prop trunks live on layer 2 so thin palm
	# crowns never block aim or clamp the camera look-ahead.
	query.collision_mask = 1
	var hit: Dictionary = cam3d.get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return desired
	var hit_pos: Vector3 = hit["position"]
	var flat := Vector2(hit_pos.x - global_position.x, hit_pos.z - global_position.y)
	if flat.length() >= desired.length():
		return desired # wall is beyond where the camera goes
	return desired.normalized() * maxf(flat.length() - 40.0, 0.0)


func _update_render(_delta: float) -> void:
	# Port of `Render Actors`: BodyPivot follows bodyDirection (slow),
	# HeadPivot + hands/weapon follow myDirection (mouse) 1:1.
	# Walk bob: uniform size pulse via quick sine wave scaled by velocity.
	var body_bob := 1.0 + sin(bob_phase) * bob_amp_body * avg_velocity
	var head_bob := 1.0 + sin(bob_phase + bob_phase_offset) * bob_amp_head * avg_velocity
	body_pivot.position = Vector2.ZERO
	body_pivot.rotation = scratch_to_godot_rot(body_direction)
	body_pivot.scale = Vector2(body_bob, body_bob)
	head_pivot.position = Vector2.ZERO
	head_pivot.rotation = scratch_to_godot_rot(my_direction)
	head_pivot.scale = Vector2(head_bob, head_bob)
	if my_weapon == "nothing":
		# Unarmed: rest pose is glued to the BODY sides (hips/shoulder tips),
		# then punches extend in AIM (head) space toward the mouse.
		# NOTE: HandsL renders on +Y (left), HandsR on -Y (right).
		# Walk sway sin(timer*600deg)*avg*30 swings the arms fore/aft
		# in body space so it stays with the torso while aiming.
		var t := Time.get_ticks_msec() / 1000.0
		var sway := sin(deg_to_rad(t * 600.0)) * avg_velocity * 30.0
		var is_fist_l := punch_tween > 0.1
		var is_fist_r := punch_tween > 0.2
		hands_l.texture = tex_hands_l_fist if is_fist_l else tex_hands_l
		hands_r.texture = tex_hands_r_fist if is_fist_r else tex_hands_r
		hands_l.scale = Vector2.ONE
		hands_r.scale = Vector2.ONE
		# Layer under the body at rest (BodyPivot z 0 => hands global -1),
		# pop over it while punching. Heights map from z_index in the 3D twin.
		hands_l.z_index = 2 if is_fist_l else -6
		hands_r.z_index = 2 if is_fist_r else -6
		# Rest anchors in body-local space: X = forward, Y = lateral.
		var rest_l_body := Vector2(
			hands_base_x + left_outward + sway - rest_back,
			hands_base_y + rest_side)
		var rest_r_body := Vector2(
			hands_base_x - sway - rest_back,
			-(hands_base_y + rest_side))
		# Body-local -> head-local: pivots share origin, differ by
		# rotation (body - aim) plus the walk-bob scale ratio so the
		# fists stay glued to the torso sides while aim spins freely.
		var to_head := deg_to_rad(body_direction - my_direction)
		var bob_ratio := body_bob / maxf(head_bob, 0.001)
		var rest_l_head := (rest_l_body * bob_ratio).rotated(to_head)
		var rest_r_head := (rest_r_body * bob_ratio).rotated(to_head)
		_rest_l_head = rest_l_head
		_rest_r_head = rest_r_head
		_rest_valid = true
		# Punch offsets stay in aim space: R drives out, L (guard) nudges
		# forward with the punch. guard_push is full-punch px (tween max 3).
		var punch_k := clampf(punch_tween / 3.0, 0.0, 1.0)
		var tuck := Vector2(-punch_tween * tuck_back + guard_push * punch_k, punch_tween * tuck_out)
		var reach := punch_tween * punch_reach * punch_range_mult * punch_scale
		var hook := deg_to_rad(punch_tween * hook_deg)
		var drive := Vector2(reach * cos(hook), reach * sin(hook) * hook_side)
		hands_l.position = rest_l_head + tuck
		hands_r.position = rest_r_head + drive
	else:
		# Weapon stays on aim; only fire recoil so it reads held.
		var t := Time.get_ticks_msec() / 1000.0
		var recoil := 0.0
		if is_firing:
			recoil = 6.0 + sin(t * 60.0) * 2.0
		arms.position = Vector2(arms_base_x + recoil, 0.0)
		hands_l.scale = Vector2.ONE
		hands_r.scale = Vector2.ONE
		hands_l.position = Vector2(hands_base_x + recoil * 0.5, hands_base_y)
		hands_r.position = Vector2(hands_base_x + recoil * 0.5, -hands_base_y)


func harm(amount: int = 1) -> void:
	# Port of `Harm Actor`: myHP -= 1, death handling left to Main.
	my_hp -= amount
	if my_hp <= 0:
		my_hp = max_hp # respawn with full HP (player branch spawns Hit Indicator in Scratch)


func apply_car_hit(from_pos: Vector2, car_vel: Vector2) -> void:
	# Genuine traffic impact: fling the player away from the car while
	# carrying the car's momentum, so a front hit launches down-road and
	# a sideswipe throws diagonally. Called by the car on contact (and by
	# our own slide-collision check for the reverse move order).
	if is_in_car():
		return # driver rides along; no self-hit
	if _car_hit_cd > 0.0:
		return
	if car_vel.length() < car_hit_min_speed:
		return # parked / crawling: just block, no launch
	_car_hit_cd = car_hit_cooldown
	_hit_stun = car_hit_stun
	var away := global_position - from_pos
	if away.length() < 5.0:
		away = car_vel # dead-center overlap: push along travel
	if away.length() < 1.0:
		away = Vector2.RIGHT
	away = away.normalized()
	var speed := car_vel.length()
	var godot_hit := away * (car_fling_away + speed * car_fling_speed_gain) \
		+ car_vel * car_fling_carry
	if godot_hit.length() > car_fling_max:
		godot_hit = godot_hit.normalized() * car_fling_max
	# Godot-space hit -> Scratch-space velocities (Y-up positive).
	x_vel = godot_hit.x
	y_vel = -godot_hit.y
	velocity = godot_hit # used by move_and_slide next frame
	harm(1)
	add_screen_shake(0.7)
