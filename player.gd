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
const PlacedDynamite := preload("res://dynamite.gd")
const VehicleAudio := preload("res://vehicle_audio.gd")

## HP changes drive the HUD bar (player_hud.gd); `died` ends the run and
## raises the death overlay (death_screen.gd). Both are emitted by harm().
signal hp_changed(hp: int, max_hp: int)
signal died
signal respawned
## Emitted whenever the selected weapon actually changes (number keys, Q tap,
## gamepad Y, touch WPN or the hold-Q wheel). weapon_hud.gd listens for this to
## flash the bottom-centre icon + name strip.
signal weapon_changed(weapon: String)

## Weapon rotation order used by _cycle_weapon() and the hold-Q wheel.
const WEAPONS: Array[String] = ["nothing", "pistol", "ak-47", "dynamite"]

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
## Fist block (holding LMB unarmed): the lead (left) fist comes up in front of
## the face while the button is held, and punches cannot hurt the blocker.
## The pose lives in aim (head) space: forward of the rest line, on the face
## centerline. Only fists are blocked; bullets/cars/blasts ignore the guard.
@export var block_forward := 145.0 # lead-fist X (forward) while blocking
@export var block_lateral := 8.0 # lead-fist Y (left of center) while blocking
@export var cam_lead := 0.9 # fraction of player->mouse distance the camera shifts
@export var cam_max_offset := 99999.0 # clamp for camera look-ahead (px)
@export var cam_smoothing_speed := 8.0 # smoothing for look-ahead offset only
@export var cam_zoom_base := 0.4 # normal zoom while still / moving slow
@export var cam_zoom_out := 0.3 # zoomed out while running (fast)
@export var cam_zoom_drive := 0.2 # zoomed out while driving (fast car)
@export var cam_drive_full_speed := 4590.0 # car speed (px/s) at full drive zoom-out (1700 * 2.7)
@export var cam_zoom_speed := 2.5 # smoothing for zoom transitions
@export var cam_still_thresh := 60.0 # speed (px/s) below this counts as still
@export var cam_run_thresh := 900.0 # speed (px/s) at/above this counts as full run
@export var cam_drive_lead_time := 0.35 # seconds of car travel to look ahead (pan in front of heading)
@export var cam_drive_lead_min := 250.0 # px ahead at standstill so the nose stays visible
@export var cam_drive_lead_mult := 1.25 # car camera pans 1.25x (0.25x further) ahead vs the base lead
@export var cam_drive_zoom_mult := 1.8 # car camera zooms out 1.8x vs the drive zoom range
@export var shake_max_px := 12.0 # peak camera offset at full trauma
@export var shake_decay := 2.5 # trauma units drained per second
@export var shake_pistol := 0.35 # trauma added per pistol shot
@export var shake_ak := 0.22 # trauma added per ak-47 shot
@export var shake_dynamite := 0.6 # trauma added per dynamite throw
@export var punch_ready_radius := 48.0 # punching fist must return within this (px, head space) of its rest anchor before the next punch
@export var punch_rest_tween := 0.4 # fallback timer while pose history is invalid (first frames)
@export var chest_ready_radius := 60.0 # legacy, unused: punches now require the fist back at the side, not chambered at the chest
## Fist combat (see _throw_punch): the punch scan looks for the closest
## pedestrian in a forward arc of about +/-70 degrees inside this reach, then
## calls its receive_punch. Damage matches one pistol round in pedestrian HP
## terms (pedestrian.gd scales bullets separately).
@export var punch_hit_range := 330.0
@export var punch_damage := 2.0
const PUNCH_ARC_DOT := 0.34 # cos ~70 deg: generous melee cone
# Car-impact tuning: genuine fling scales with car speed. Hit velocity =
# away * (car_fling_away + car_speed * car_fling_speed_gain) + car_vel * car_fling_carry.
@export var car_fling_away := 1400.0 # base shove away from the car center (px/s)
@export var car_fling_speed_gain := 1.2 # extra away-shove per px/s of car speed
@export var car_fling_carry := 2.0 # how much of the car's own velocity is imparted
@export var car_fling_max := 5200.0 # hard cap on the resulting fling (px/s)
@export var car_hit_cooldown := 1.0 # i-frames after a car hit (s)
@export var car_hit_stun := 0.35 # input cut while tumbling (s)
@export var car_hit_min_speed := 120.0 # car slower than this just blocks, no fling
# Crashes while riding hurt the driver (see receive_car_crash): the body
# damage the car takes is also dealt to the player, scaled by closing speed
# and gated by a short cooldown so a pinned pile-up cannot drain all HP.
@export var car_crash_hurt_cooldown := 0.6 # i-frames between in-car crash injuries (s)
@export var car_crash_hurt_ref := 2400.0 # impact px/s worth one extra point of injury
# Auto-enter walk tuning (F/CAR with no car at hugging range).
@export var auto_enter_radius_frac := 0.4 # fraction of the camera's visible radius scanned
@export var auto_enter_arrive := 60.0 # distance to the door-side point that boards
@export var auto_enter_timeout := 12.0 # give up if the walk takes longer than this
@export var auto_enter_stall_flip := 1.2 # no-progress seconds before trying the other detour side
# NPC carjack struggle (F/CAR on an occupied traffic car): the camera punches
# in on the player and trembles while the spam-click minigame runs.
@export var carjack_zoom := 0.65 # resolution-compensated zoom held during the struggle
@export var carjack_shake_floor := 0.35 # trauma floor kept while struggling (slight tremble)
@export var carjack_break_dist := 450.0 # abort if the held car is ever this far away
# Engine audio: six recorded RPM loops crossfade with road speed and throttle.
# Only a small pitch trim is needed now; the recordings supply the actual rev
# change, intake/exhaust texture and mechanical irregularity (see vehicle_audio).
@export var engine_full_speed := 5130.0 # car speed (px/s) mapped to the highest RPM loop
@export var engine_gain_idle := 0.10 # quiet warm idle while seated, before throttle
@export var engine_gain_max := 0.42 # linear amplitude at full revs/load (~ -7.5 dB)
@export var engine_throttle_rev := 0.22 # extra rev range available from throttle alone
@export var engine_pitch_lo := 0.96 # subtle pitch trim at idle (not a synthetic RPM sweep)
@export var engine_pitch_hi := 1.06 # subtle pitch trim at maximum RPM
@export var engine_smooth := 7.0 # how quickly gain/RPM/pitch chase their targets
# NOTE: removed cam_y_boost / Y-aspect scaling: it created a camera->aim
# feedback loop (gain >1 on Y in widescreen) that rotated aim without mouse
# input. Camera must stay isotropic so offset stays collinear with aim.
# Soft collision with pedestrians (see _resolve_pedestrian_soft): walkers keep
# no physics body, so overlap with the on-foot player is resolved here as a
# positional split — the walker takes most of the push via apply_shove, the
# player keeps a smaller share so crowds both give way and shove back.
const PED_SOFT_PLAYER_RADIUS := 28.0
const PED_SOFT_PED_SHARE := 0.7
const PED_SOFT_PLAYER_SHARE := 0.3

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
var _wheel_open := false # hold-Q weapon wheel owns mouse aim / fire
var my_hp := 10
var is_dead := false # latched by _die(); the run ends at 0 HP
var spawn_point := Vector2.ZERO # where _die() returns the body and respawn() restarts
var bob_phase := 0.0
# Last-frame rest anchors in head space (written by _update_render, read by
# _can_throw_punch). Lets the punch cooldown compare the live fist position
# against where the hands rest against the torso.
var _rest_l_head := Vector2.ZERO
var _rest_r_head := Vector2.ZERO
var _rest_valid := false
var _car_hit_cd := 0.0 # counts down; blocks repeat car hits while > 0
var _crash_hurt_cd := 0.0 # counts down; blocks repeat in-car crash injuries while > 0
var _hit_stun := 0.0 # counts down; movement input ignored while > 0
var _fire_block := 0.0 # counts down; suppresses fire/punch (dev-mode UI clicks)
var _aim_hold := 0.0 # counts down; tap aim keeps facing until it lapses
var _shake := 0.0 # screen-shake trauma 0..1, added on fire, decays over time
var _mob: Node = null # cached MobileControls (touch twin-sticks), if present
var _city3d: Node = null # cached City3D, for the perspective aim un-projection
# Gamepad state (last-input-wins vs the mouse so a resting mouse never drags
# the camera while the sticks are in use). Times are Time.get_ticks_msec().
var _joy_right := Vector2.ZERO # last deflected right-stick vector (aim)
var _joy_move := Vector2.ZERO # last deflected left-stick vector (screen space)
var _joy_last_use_msec := -1000000 # any stick/trigger/button activity
var _joy_last_aim_msec := -1000000 # right-stick aim activity
var _mouse_last_pos := Vector2.ZERO
var _mouse_last_move_msec := -1000000
var _mouse_init := false
var _joy_a_prev := false # edge detect for A enter/exit (see _physics_process)
var _joy_y_prev := false # edge detect for Y weapon cycle
# Punch press edges: one click = one punch. Holding the button must not
# rapid-fire; each source tracks its own previous held level so releasing
# and pressing again is required for the next punch.
var _mouse_punch_prev := false
var _joy_punch_prev := false # gamepad X held level, previous frame
var _joy_fire_punch_prev := false # gamepad RT held level, previous frame
var _mob_hold_punch_prev := false # touch aim-stick hold level, previous frame
var _cam_base := Vector2.ZERO # smoothed look-ahead without shake
var _cam_base_init := false
var _cam_zoom_init := false # snap the first resolution-corrected zoom, no ease-in
var _flash_time := 0.0 # counts down while the muzzle flash is visible
var muzzle_flash: Sprite2D = null # fire.svg sprite glued to the muzzle tip
# Car enter/exit state: the traffic car we are riding, if any. `_riding_car`
# is a plain flag because a freed reference compares equal to null in Godot
# (is_instance_valid is the only reliable test), and a traffic rebuild can
# free the car under us.
var current_car: Node2D = null
var _riding_car := false
var _f_prev := false # edge detect for the F enter/exit key
# Auto-enter run: F/CAR with no car at hugging range picks the nearest
# enterable car and runs the player to its door side before boarding (the
# stance a future entering animation can take over from).
var _auto_enter_car: Node2D = null
var _auto_enter_side := 1.0 # chosen local-Y side of the car (+1/-1)
var _auto_enter_time := 0.0 # seconds spent running
var _auto_enter_avoid := 0.0 # committed detour side: +1 / -1 / 0 (none)
var _auto_enter_avoid_time := 0.0
var _auto_enter_best := INF # closest distance reached so far
var _auto_enter_stall := 0.0 # seconds without getting closer
var _auto_enter_move_held := false # movement input held when the walk began
# Parked-car hijack: F/CAR next to a curb-parked car opens the pop-the-lock
# minigame (hijack_minigame.gd) instead of boarding instantly. While the
# minigame runs the player stands still at the door and movement / fire /
# enter input is parked on this flag (input_enabled stays true so the
# editor/console auto-abort path keeps working: losing input aborts).
var _hijack_active := false
var _hijack_spot := -1
var _hijack_cooldown := 0.0 # blocks instant retry after a failed attempt
# NPC carjack struggle: F/CAR on an occupied traffic car (live NPC driver)
# holds that car and opens the spam-click minigame (carjack_minigame.gd)
# instead of boarding instantly. Same parking contract as the parked hijack:
# the player stands at the door while movement / fire / enter input is parked.
var _carjack_active := false
var _carjack_car: Node2D = null
# Auto-run to a distant parked slot: same door-side walk as traffic cars,
# then the minigame opens on arrival.
var _auto_enter_parked_spot := -1
var _auto_enter_parked_side := 1.0
var _engines: Array[AudioStreamPlayer] = [] # simultaneous recorded RPM layers
var _engine_gain := 0.0 # smoothed overall linear amplitude
var _engine_rpm := 0.0 # smoothed 0..1 position across the six recordings
var _engine_pitch := 0.96 # smoothed, deliberately narrow playback-rate trim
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
# Camera framing is authored for this content height (the project's default
# 1152x648 window). Camera2D.zoom is a pixel ratio, so without the compensation
# in _update_camera a bigger window would show more world and read as zoomed
# out; scaling the zoom by the live content height keeps the visible city slice
# -- and the 3D follow camera, which derives its height from the same rect --
# identical on every resolution and quality render scale.
const CAMERA_REFERENCE_VIEW_H := 648.0
const AIM_LOOKAHEAD_TOUCH := 500.0 # camera lead (px) ahead of touch walking
const AIM_HOLD_TIME := 1.5 # tap aim keeps facing this long before walk takes over
const LOOK_MIN_TOUCH_PX := 24.0 # taps nearer the screen center keep facing
const AUTO_ENTER_PROBE := 90.0 # obstacle probe length ahead of the auto-run
const AUTO_ENTER_AVOID_HOLD := 0.5 # keep a detour side this long after choosing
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
	# Main positions the player before add_child(), so this is the run spawn.
	spawn_point = global_position
	my_hp = max_hp
	my_weapon = "nothing"
	punch_tween = 0.0
	_update_weapon_visuals()
	_build_muzzle_flash()
	_build_engine_audio()
	# Damage-only hurtbox (player.tscn "Hurtbox"): a bigger circle than the
	# movement capsule so NPC rounds are easier to land. It is not a physics
	# body, so the player still moves/collides with the tight capsule; bullets
	# resolve the owning actor through this meta (see bullet.gd _deform_hit).
	var hurt := get_node_or_null("Hurtbox")
	if hurt != null:
		hurt.set_meta("damage_target", self)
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
	_city3d = layer
	if layer != null:
		layer.add_child(twin)
	else:
		get_parent().add_child(twin)


func _get_mobile() -> Node:
	# Touch twin-sticks (see mobile_controls.gd). Cached; null on desktop.
	if _mob != null and is_instance_valid(_mob):
		return _mob
	if get_tree() == null:
		return null
	_mob = get_tree().get_first_node_in_group("mobile_controls")
	return _mob


func _cycle_weapon() -> void:
	# Kept as the internal tap-Q / gamepad-Y / touch path; set_weapon() owns
	# the actual transition so every caller emits weapon_changed exactly once.
	var i := WEAPONS.find(my_weapon)
	set_weapon(WEAPONS[(i + 1) % WEAPONS.size()])


## Public cycle entry point for the HUD (Q tap, touch WPN, gamepad Y).
func cycle_weapon() -> void:
	_cycle_weapon()


## Select a weapon by name. Emits `weapon_changed` only on a real change, so
## polling callers (the 1-4 key checks below run every frame) cannot spam the
## HUD flash. The hold-Q wheel calls this on release.
func set_weapon(weapon: String) -> void:
	if not WEAPONS.has(weapon) or weapon == my_weapon:
		return
	my_weapon = weapon
	_update_weapon_visuals()
	weapon_changed.emit(my_weapon)


## The weapon wheel slows the game and moves the mouse freely; while it is up
## the player keeps walking but must not aim or fire at the wheel UI.
func set_weapon_wheel_open(open: bool) -> void:
	_wheel_open = open
	if open:
		is_firing = false


func facing_dir() -> Vector2:
	# Godot-space unit vector of my_direction (Scratch 0=up, 90=right).
	var a := deg_to_rad(my_direction)
	return Vector2(sin(a), -cos(a))


func touch_look_world(screen_pos: Vector2) -> Vector2:
	# World point under a screen touch, mirroring the desktop crosshair
	# (screen-center world + center-relative offset / zoom). Exact on foot;
	# while driving the crosshair is hidden instead (see main.gd).
	if cam == null:
		return global_position
	var center := get_viewport().get_visible_rect().size * 0.5
	var z := cam.zoom
	if absf(z.x) < 0.001 or absf(z.y) < 0.001:
		return global_position
	return cam.get_screen_center_position() \
		+ Vector2((screen_pos.x - center.x) / z.x, (screen_pos.y - center.y) / z.y)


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


## True while the lead fist is up blocking punches: unarmed, on foot and
## holding fire (LMB / gamepad RT / touch aim-stick). Bullets, cars and blasts
## ignore the guard; only `receive_punch` checks this.
func is_blocking() -> bool:
	if is_dead or my_weapon != "nothing" or not is_firing:
		return false
	if is_in_car():
		return false
	return true


## NPC-fist hit (pedestrian.gd brawl swing). A raised guard blocks the punch
## outright: no HP loss, no blood, no shake. Anything else still calls harm().
func receive_punch(contact: Vector2, dir: Vector2, damage: float = 1.0) -> void:
	if is_dead:
		return
	if is_blocking():
		return
	var from := dir
	if from.length_squared() < 0.0001:
		from = global_position - contact
		if from.length_squared() < 0.0001:
			from = Vector2.RIGHT
	harm(clampi(int(ceil(damage)), 1, 99), from.normalized())


func _can_throw_punch() -> bool:
	# Punch cooldown: the punching fist must be back at the body's side
	# before another punch is allowed. One click = one punch; holding the
	# button never re-fires on its own (see punch_pressed in _control_method).
	if not _rest_valid or hands_r == null or hands_l == null:
		return punch_tween <= punch_rest_tween # no pose history yet (first frames)
	if hands_r.position.distance_to(_rest_r_head) <= punch_ready_radius \
			and hands_l.position.distance_to(_rest_l_head) <= punch_ready_radius:
		return true # fists back at rest against the torso sides
	return false


## Start a punch and land it. The visual is the existing fist tween; the hit
## is a 2D scan because pedestrians have no physics body (see AGENTS.md).
func _throw_punch() -> void:
	punch_tween = 3.0
	body_direction = my_direction
	_punch_hit()


## Closest pedestrian inside the melee cone, ignoring anyone behind a wall.
## Only the live fleet is scanned and only until the fist is thrown, so this
## is a handful of nodes on the punch frame, not a per-frame cost.
func _punch_hit() -> void:
	if not is_inside_tree() or is_in_car():
		return
	var dir := facing_dir()
	if dir.length_squared() < 0.5:
		return
	dir = dir.normalized()
	var best: Node2D = null
	var best_d := punch_hit_range
	var space := get_world_2d().direct_space_state
	var exclude: Array[RID] = [get_rid()]
	for n in get_tree().get_nodes_in_group("pedestrians"):
		var ped := n as Node2D
		if ped == null or not is_instance_valid(ped):
			continue
		if ped.has_method("is_dead") and bool(ped.call("is_dead")):
			continue
		var to := ped.global_position - global_position
		var d := to.length()
		if d < 1.0 or d > best_d:
			continue
		if to.normalized().dot(dir) < PUNCH_ARC_DOT:
			continue
		# Walls win: a fist cannot reach through a building footprint.
		if space != null:
			var query := PhysicsRayQueryParameters2D.create(
				global_position, ped.global_position, 1, exclude)
			var hit: Dictionary = space.intersect_ray(query)
			if not hit.is_empty() and hit.get("collider") != ped:
				continue
		best = ped
		best_d = d
	if best != null and best.has_method("receive_punch"):
		best.call("receive_punch", global_position, dir, punch_damage)


## First connected gamepad, or -1 when none is present. Shared by the
## on-foot controls, the F/A enter/exit edge and the camera look-ahead so all
## three agree on which stick set owns the input.
func _get_joy_id() -> int:
	for id in Input.get_connected_joypads():
		return id
	for i in range(4):
		if Input.is_joy_known(i):
			return i
	return -1


## Suppress fire/punch for a moment. Dev-mode UI clicks (building texture
## export) land on the same left mouse button the player polls for firing, so
## the inspector calls this when it consumes a click.
func block_fire(seconds: float) -> void:
	_fire_block = maxf(_fire_block, seconds)


## Force a fresh press for the next punch. Called when input is parked
## (editor, hit-stun) so a button held through the interruption cannot
## fire on its own once control returns.
func _swallow_punch_press() -> void:
	_mouse_punch_prev = true
	_joy_punch_prev = true
	_joy_fire_punch_prev = true
	_mob_hold_punch_prev = true


func _control_method(delta: float) -> void:
	# Port of `Control Method`: keyboard+mouse, gamepad if connected.
	# The map editor disables gameplay input while placing things.
	if not input_enabled:
		is_firing = false
		_swallow_punch_press()
		return
	# Tumbling from a car hit: aim still tracks, but WASD can't
	# instantly cancel the fling momentum.
	if _hit_stun > 0.0:
		is_firing = false
		_swallow_punch_press()
		return
	var speed := 1.0
	# Touch devices have no mouse: the emulated mouse position follows the
	# fingers, so mouse aim/fire must stay off or the move stick would
	# steer the aim (taps aim through MobileControls instead).
	var mob := _get_mobile()
	var touch := mob != null and bool(mob.get("touch_mode"))
	# --- Gamepad poll (twin-stick): left stick moves screen-aligned, right
	# stick aims; B (or LB/RB) sprints, RT fires, X punches, A enters cars
	# (edge in _physics_process), Y cycles the weapon. Any deflection or
	# press stamps _joy_last_use_msec so the camera can prefer the sticks
	# over a resting mouse (last-input-wins, see _update_camera).
	var joy_id := _get_joy_id()
	var joy_move := Vector2.ZERO
	var joy_aim := Vector2.ZERO
	var joy_sprint := false
	var joy_fire := false
	var joy_punch_held := false
	var now_msec := Time.get_ticks_msec()
	if joy_id >= 0:
		var lx := Input.get_joy_axis(joy_id, JOY_AXIS_LEFT_X)
		var ly := Input.get_joy_axis(joy_id, JOY_AXIS_LEFT_Y)
		var rx := Input.get_joy_axis(joy_id, JOY_AXIS_RIGHT_X)
		var ry := Input.get_joy_axis(joy_id, JOY_AXIS_RIGHT_Y)
		joy_move = Vector2(lx, ly)
		joy_aim = Vector2(rx, ry)
		var rt_axis := clampf(Input.get_joy_axis(joy_id, JOY_AXIS_TRIGGER_RIGHT), 0.0, 1.0)
		joy_sprint = Input.is_joy_button_pressed(joy_id, JOY_BUTTON_B) \
			or Input.is_joy_button_pressed(joy_id, JOY_BUTTON_LEFT_SHOULDER) \
			or Input.is_joy_button_pressed(joy_id, JOY_BUTTON_RIGHT_SHOULDER)
		joy_fire = rt_axis > 0.3
		if joy_move.length() > 0.15 or joy_aim.length() > 0.2 \
				or rt_axis > 0.15 \
				or clampf(Input.get_joy_axis(joy_id, JOY_AXIS_TRIGGER_LEFT), 0.0, 1.0) > 0.15 \
				or joy_sprint or joy_fire \
				or Input.is_joy_button_pressed(joy_id, JOY_BUTTON_A) \
				or Input.is_joy_button_pressed(joy_id, JOY_BUTTON_X) \
				or Input.is_joy_button_pressed(joy_id, JOY_BUTTON_Y):
			_joy_last_use_msec = now_msec
		if joy_aim.length() > 0.2:
			_joy_last_aim_msec = now_msec
			_joy_right = joy_aim
		if joy_move.length() > 0.15:
			_joy_move = joy_move
		# Y edge: cycle weapon without holding. Disabled while the hold-Q
		# wheel is using the right stick to aim at a sector.
		var y_down := Input.is_joy_button_pressed(joy_id, JOY_BUTTON_Y)
		if y_down and not _joy_y_prev and not _wheel_open:
			_cycle_weapon()
		_joy_y_prev = y_down
		# X punch held level is recorded here; the actual throw happens
		# below on press edge (see punch_pressed), so holding X cannot
		# rapid-fire.
		if joy_id >= 0:
			joy_punch_held = Input.is_joy_button_pressed(joy_id, JOY_BUTTON_X)
	# --- Mouse activity stamp (last-input-wins vs the gamepad). A resting
	# mouse reports the same position every frame, so only a real move flips
	# ownership back to the mouse.
	if not touch:
		var mp := get_viewport().get_mouse_position()
		if not _mouse_init:
			_mouse_last_pos = mp
			_mouse_init = true
		elif mp.distance_to(_mouse_last_pos) > 2.0:
			_mouse_last_pos = mp
			_mouse_last_move_msec = now_msec
	if Input.is_physical_key_pressed(KEY_SHIFT) or joy_sprint:
		speed = sprint_mult
	# Aim priority: right stick (when it is the freshest input) > mouse >
	# left-stick travel. The right stick owns aim outright while deflected;
	# when it is released the facing holds instead of snapping to the mouse
	# or the move direction, and the camera uses the same ownership.
	var joy_aim_active := joy_id >= 0 and joy_aim.length() > 0.2
	var joy_move_active := joy_id >= 0 and joy_move.length() > 0.15
	var gamepad_owns_aim := joy_aim_active \
		or (joy_move_active and _joy_last_use_msec >= _mouse_last_move_msec)
	if joy_aim_active and not _wheel_open:
		my_direction = godot_to_scratch_dir(joy_aim)
	elif not touch and not gamepad_owns_aim and not _wheel_open:
		var to_mouse := get_stable_aim_vector()
		if to_mouse.length() > 1.0:
			my_direction = godot_to_scratch_dir(to_mouse)
	elif gamepad_owns_aim and not joy_aim_active and joy_move_active \
			and not _wheel_open and now_msec - _joy_last_aim_msec > 2500:
		# No fresh right-stick aim and the mouse is stale: face travel, so a
		# controller-only player still turns with the left stick. A recent
		# right-stick aim holds instead of snapping to the move direction.
		my_direction = godot_to_scratch_dir(joy_move)
	# Movement: keyboard is aim-relative (W = forward), sticks stay
	# screen-aligned (up = up on screen) like the touch stick. Keyboard
	# movement pauses while the wheel is open because WASD also picks a
	# sector; the slowed game resumes the moment Q is released.
	if not _wheel_open:
		if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
			step(step_base * speed * delta * 4.0, 0.0)
		if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
			step(-step_base * 0.5 * speed * delta * 4.0, 0.0)
		if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
			step(step_base * speed * delta * 4.0, 90.0)
		if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
			step(step_base * speed * delta * 4.0, -90.0)
	if joy_move_active:
		# Screen-aligned: +x right, +y down (north-up camera, Godot Y-down).
		# The stick vector already carries magnitude, so full deflection
		# matches a sprinted keyboard step.
		x_vel += joy_move.x * step_base * speed * delta * 4.0
		y_vel += -joy_move.y * step_base * speed * delta * 4.0

	# Touch overlay: floating left stick moves screen-aligned (up = up on
	# screen, independent of aim); bottom-right aim stick faces + holds fire
	# (guns) or throws one punch per fresh hold (fists), right-side taps aim
	# + fire once, swipes look around (see mobile_controls.gd). Facing priority: aim stick > swipe > tap >
	# walk direction > last aim, so walking with no aim input turns the
	# player ahead of travel.
	var mob_fire_once := false
	var mob_hold_fire := false
	if touch:
		var mob_move: Vector2 = mob.get("move_vec")
		var moving := mob_move.length() > 0.15
		if bool(mob.get("sprint_on")):
			speed = sprint_mult
		if moving:
			var target_s := godot_to_scratch_dir(mob_move)
			var ahead := return_degrees(my_direction, target_s)
			var msm: float = float(speed)
			step(step_base * msm * delta * 4.0 * minf(mob_move.length(), 1.0), ahead)
		var mob_aim: Vector2 = mob.get("aim_vec")
		if bool(mob.get("aim_active")) and mob_aim.length() > LOOK_MIN_TOUCH_PX:
			my_direction = godot_to_scratch_dir(mob_aim)
			_aim_hold = AIM_HOLD_TIME
		var mob_stick_aim: Vector2 = mob.get("aim_stick_vec")
		if bool(mob.get("aim_stick_active")) \
				and mob_stick_aim.length() >= 0.15:
			my_direction = godot_to_scratch_dir(mob_stick_aim)
			_aim_hold = AIM_HOLD_TIME
		mob_hold_fire = bool(mob.get("aim_holding"))
		if mob.has_method("consume_weapon_cycle") and not _wheel_open \
				and bool(mob.call("consume_weapon_cycle")):
			_cycle_weapon()
		if mob.has_method("consume_fire"):
			mob_fire_once = bool(mob.call("consume_fire"))
			if mob_fire_once:
				_aim_hold = AIM_HOLD_TIME
				if mob_aim.length() > LOOK_MIN_TOUCH_PX:
					my_direction = godot_to_scratch_dir(mob_aim)
		_aim_hold = maxf(_aim_hold - delta, 0.0)
		if _aim_hold <= 0.0 and moving:
			my_direction = godot_to_scratch_dir(mob_move)

	var mouse_down := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) \
		and not touch
	# One click = one punch. Each hold source is edge-detected against its
	# own previous level, so holding mouse / X / RT / aim-stick cannot
	# rapid-fire; a fresh press is required after the fist returns.
	var punch_pressed := (mouse_down and not _mouse_punch_prev) \
		or (joy_punch_held and not _joy_punch_prev) \
		or (joy_fire and not _joy_fire_punch_prev) \
		or (mob_hold_fire and not _mob_hold_punch_prev) \
		or mob_fire_once
	_mouse_punch_prev = mouse_down
	_joy_punch_prev = joy_punch_held
	_joy_fire_punch_prev = joy_fire
	_mob_hold_punch_prev = mob_hold_fire
	var want_fire := mouse_down or mob_fire_once or mob_hold_fire or joy_fire
	if _fire_block > 0.0 or _wheel_open:
		want_fire = false
		punch_pressed = false
	if my_weapon == "nothing":
		is_firing = want_fire
		if punch_pressed and _can_throw_punch():
			_throw_punch()
	else:
		is_firing = want_fire

	# Weapon switch (port of Switch items / Update Weapon): keys 1-4. The
	# wheel owns selection while it is open, so the poll is skipped then.
	if not _wheel_open:
		if Input.is_physical_key_pressed(KEY_1):
			set_weapon("nothing")
		elif Input.is_physical_key_pressed(KEY_2):
			set_weapon("pistol")
		elif Input.is_physical_key_pressed(KEY_3):
			set_weapon("ak-47")
		elif Input.is_physical_key_pressed(KEY_4):
			set_weapon("dynamite")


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
	# Soft pedestrian collision: walkers have no physics body, so resolve the
	# overlap here. The walker takes most of the separation as a decaying
	# shove offset (it steps aside and drifts back); the player keeps a smaller
	# share so a walking crowd can also nudge a standing player.
	_resolve_pedestrian_soft()

	# bodyDirection chases myDirection (Scratch `return degrees` * turnVelocity).
	var diff := return_degrees(body_direction, my_direction)
	var rate: float = lerpf(2.0, 10.0, avg_velocity)
	body_direction += diff * clampf(rate * delta, 0.0, 1.0)

	punch_tween *= exp(-10.0 * delta)
	if punch_tween < 0.001:
		punch_tween = 0.0
	weapon_cooldown = maxf(0.0, weapon_cooldown - delta * 10.0)

	# Firing (pistol/ak-47 spawn tracer + smoke-trail bullets; dynamite
	# places a fused stick at the player's feet that explodes after 4 s).
	if is_firing and weapon_cooldown <= 0.0 and my_weapon != "nothing":
		if my_weapon == "dynamite":
			weapon_cooldown = 2.0
			add_screen_shake(shake_dynamite)
			_place_dynamite()
		else:
			weapon_cooldown = 1.0 if my_weapon == "pistol" else 0.35
			audio.stream = snd_ak if my_weapon == "ak-47" else snd_pistol
			audio.pitch_scale = randf_range(0.95, 1.05)
			audio.play()
			add_screen_shake(1.0) # bullet fire snaps instantly to max shake
			_fire_bullet(my_weapon)


func _place_dynamite() -> void:
	# Drop a fused stick just ahead of the player. The stick itself owns the
	# 4-second fuse, the proximity blast and the lingering ash (see
	# dynamite.gd); placing is free and unlimited, paced only by cooldown.
	var holder := get_parent()
	if holder == null:
		holder = get_tree().current_scene
	if holder == null:
		return
	var a := deg_to_rad(my_direction)
	var dir := Vector2(sin(a), -cos(a)).normalized()
	var at := global_position + dir * 140.0
	at = CityLayout.clamp_to_island(at, CityLayout.ISLAND_MARGIN)
	PlacedDynamite.spawn(holder, at)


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
	# Pedestrians hear the shot (pedestrians.gd hear_gunshot fans it out to
	# the walkers). Dynamite is a thrown stick, not a gunshot.
	if kind != "dynamite":
		var tree := get_tree()
		if tree != null:
			tree.call_group("pedestrian_manager", "hear_gunshot", from, dir)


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


func render_distance_radius() -> float:
	# Mirrors traffic.gd/_view_radius(): half-diagonal of the live visible
	# world rect plus a small margin. Read live so the on-foot/run zoom and
	# the quality preset's internal render scale are both included.
	if cam == null:
		return 0.0
	var z := maxf(cam.zoom.x, 0.0001)
	var vp := get_viewport().get_visible_rect().size
	return (vp * 0.5 / z).length() + 500.0


func find_auto_enter_car() -> Node2D:
	# Nearest enterable traffic car inside 40% of the render radius. Speed
	# gate lives on the car (can_be_entered) so AI traffic with a driver or
	# a car moving too fast to grab is skipped instead of walked after.
	var radius := render_distance_radius() * auto_enter_radius_frac
	if radius <= 0.0:
		return null
	var best: Node2D = null
	var best_d := INF
	for n in get_tree().get_nodes_in_group("traffic_cars"):
		if not (n is Node2D):
			continue
		if not (n as Node).has_method("can_be_entered"):
			continue
		if not bool((n as Node).call("can_be_entered")):
			continue
		var d := global_position.distance_to((n as Node2D).global_position)
		if d > radius:
			continue
		if d < best_d:
			best_d = d
			best = n
	return best


func try_enter_car() -> bool:
	if is_in_car() or _hijack_active or _carjack_active:
		return false
	# Already alongside a slow car: empty/driverless cars board instantly, but
	# an NPC-occupied car starts the door struggle instead (spam-click to pull
	# the driver out).
	var hug := find_enterable_car()
	if hug != null:
		if _is_npc_occupied(hug):
			start_carjack(hug)
			return true
		enter_car(hug)
		return true
	# Hugging a curb-parked car: break in through the lockpick minigame
	# instead of boarding instantly.
	if _hijack_cooldown <= 0.0:
		var hug_parked := find_hugging_parked_spot()
		if hug_parked != -1:
			start_parked_hijack(hug_parked)
			return true
	# Otherwise pick the nearest car inside the local scan radius and walk
	# to its nearest door side. _auto_enter_tick() boards on arrival.
	var target := find_auto_enter_car()
	var parked_target := find_auto_enter_parked_spot()
	if target == null and parked_target == -1:
		return false
	# Prefer whichever is closer: traffic or a curb-parked slot.
	if target != null and parked_target != -1:
		var city := _get_city()
		var ppos: Vector2 = Vector2.ZERO
		if city != null:
			ppos = city.call("parked_enter_side_point",
				parked_target, global_position, 0.0)
		if global_position.distance_to(ppos) \
				< global_position.distance_to(
					(target as Node2D).global_position):
			_begin_auto_enter_parked(parked_target)
		else:
			_begin_auto_enter(target)
	elif target != null:
		_begin_auto_enter(target)
	else:
		_begin_auto_enter_parked(parked_target)
	return true


func _begin_auto_enter(car: Node2D) -> void:
	_auto_enter_car = car
	# Lock the local side chosen at press time: the door we run to should
	# not flip while the car turns or the player circles it.
	var local := (car as Node2D).to_local(global_position)
	_auto_enter_side = 1.0 if local.y >= 0.0 else -1.0
	_auto_enter_time = 0.0
	_auto_enter_avoid = 0.0
	_auto_enter_avoid_time = 0.0
	_auto_enter_best = INF
	_auto_enter_stall = 0.0
	# A movement key already held when F/CAR is pressed should not cancel the
	# walk; only a fresh press afterwards hands control back to the player.
	_auto_enter_move_held = _manual_move_input()
	is_firing = false


func _cancel_auto_enter() -> void:
	_auto_enter_car = null
	_auto_enter_time = 0.0
	_auto_enter_avoid = 0.0
	_auto_enter_avoid_time = 0.0


func is_auto_entering() -> bool:
	return _auto_enter_car != null or _auto_enter_parked_spot != -1


## Parked-car hijack helpers (see hijack_minigame.gd). Parked curb cars are
## static City blockers, not traffic cars, so they need their own scan and
## door-side walk before the lockpick minigame opens.
func _get_city() -> Node:
	var p := get_parent()
	if p != null and p.has_node("City"):
		return p.get_node("City")
	return null


func is_hijacking() -> bool:
	return _hijack_active


func find_hugging_parked_spot() -> int:
	var city := _get_city()
	if city == null or not city.has_method("parked_can_enter_from"):
		return -1
	var idx := -1
	var best_d := INF
	var spots: Array = city.call("get_parking_spots")
	for i in range(spots.size()):
		if not bool(city.call("parked_can_enter_from", i, global_position)):
			continue
		var d := global_position.distance_to((spots[i] as Dictionary)["pos"])
		if d < best_d:
			best_d = d
			idx = i
	return idx


func find_auto_enter_parked_spot() -> int:
	var city := _get_city()
	if city == null or not city.has_method("get_nearest_parked_spot"):
		return -1
	if _hijack_cooldown > 0.0:
		return -1
	var radius := render_distance_radius() * auto_enter_radius_frac
	if radius <= 0.0:
		return -1
	return int(city.call("get_nearest_parked_spot", global_position, radius))


func start_parked_hijack(spot_index: int) -> bool:
	if is_in_car() or _hijack_active or spot_index < 0:
		return false
	var city := _get_city()
	if city == null:
		return false
	_cancel_auto_enter()
	_cancel_auto_enter_parked()
	_hijack_active = true
	_hijack_spot = spot_index
	x_vel = 0.0
	y_vel = 0.0
	velocity = Vector2.ZERO
	is_firing = false
	return true


func cancel_hijack() -> void:
	if not _hijack_active:
		return
	_hijack_active = false
	_hijack_spot = -1
	x_vel = 0.0
	y_vel = 0.0
	velocity = Vector2.ZERO
	is_firing = false


## Minigame success: convert the curb slot into a claimed traffic car and
## board it. Returns true when the theft landed and the player is driving.
func finish_parked_hijack() -> bool:
	if not _hijack_active or _hijack_spot < 0:
		return false
	var city := _get_city()
	var traffic: Node = null
	var p := get_parent()
	if p != null:
		traffic = p.get_node_or_null("Traffic")
	if city == null or traffic == null:
		cancel_hijack()
		return false
	if not traffic.has_method("spawn_stolen_car") \
			or not city.has_method("steal_parked_car"):
		cancel_hijack()
		return false
	var spot: Dictionary = city.call("steal_parked_car", _hijack_spot)
	if spot.is_empty():
		cancel_hijack()
		return false
	var car: Node2D = traffic.call("spawn_stolen_car", spot["pos"],
		float(spot.get("yaw", 0.0)), int(spot.get("tint", 0)))
	var idx := _hijack_spot
	_hijack_active = false
	_hijack_spot = -1
	if car == null or not is_instance_valid(car):
		return false
	# Stand clear fix: the door stance sits inside the side band, so the
	# immediate board below always passes can_enter_from().
	enter_car(car)
	return true


func notify_hijack_failed(cooldown: float = 4.0) -> void:
	# Failed lockpick: close the UI and block instant retry on the same car.
	cancel_hijack()
	_hijack_cooldown = maxf(_hijack_cooldown, cooldown)


## True while the NPC door struggle owns gameplay input.
func is_carjacking() -> bool:
	return _carjack_active


## True when `car` still has a live NPC driver that must be wrestled out.
## Claimed cars (even driverless after exit) and driver-down wrecks board
## instantly; only pure AI traffic struggles.
func _is_npc_occupied(car: Node) -> bool:
	if car == null or not is_instance_valid(car):
		return false
	if car.has_method("is_npc_occupied"):
		return bool(car.call("is_npc_occupied"))
	return false


## Start the door struggle on an NPC-occupied car: hold the car at the door
## and let the spam-click minigame (carjack_minigame.gd) drive the outcome.
func start_carjack(car: Node2D) -> bool:
	if is_in_car() or _hijack_active or _carjack_active:
		return false
	if car == null or not is_instance_valid(car):
		return false
	if not _is_npc_occupied(car):
		return false
	_cancel_auto_enter()
	_cancel_auto_enter_parked()
	_carjack_active = true
	_carjack_car = car
	if (car as Node).has_method("set_carjack_held"):
		(car as Node).call("set_carjack_held", true)
	x_vel = 0.0
	y_vel = 0.0
	velocity = Vector2.ZERO
	is_firing = false
	return true


## Abort the struggle without boarding. Releases the car's hold.
func cancel_carjack() -> void:
	if not _carjack_active:
		_carjack_car = null
		return
	_release_carjack_hold()
	_carjack_active = false
	_carjack_car = null
	x_vel = 0.0
	y_vel = 0.0
	velocity = Vector2.ZERO
	is_firing = false


## Struggle won: the NPC driver bails out and flees on foot, then the
## player takes the wheel.
func finish_carjack() -> bool:
	if not _carjack_active or _carjack_car == null \
			or not is_instance_valid(_carjack_car):
		cancel_carjack()
		return false
	var car := _carjack_car
	_release_carjack_hold()
	_carjack_active = false
	_carjack_car = null
	if not is_instance_valid(car):
		return false
	# The beaten driver runs off on foot instead of vanishing: seat a fresh
	# fleeing walker at the door while the player still stands there (the
	# panicked walker runs away from this stance).
	_spawn_carjack_escapee(car as Node2D)
	# The door stance sits inside the side band, so the board below passes
	# can_enter_from() even though the car was NPC-held a frame ago.
	enter_car(car as Node2D)
	return true


## Ask the pedestrian manager for one fleeing driver at the car door. Fails
## silently when the manager is missing or no sidewalk is near the door
## (bridge / off-road): the struggle still boards normally.
func _spawn_carjack_escapee(car: Node2D) -> void:
	if get_tree() == null or car == null or not is_instance_valid(car):
		return
	for mgr in get_tree().get_nodes_in_group("pedestrian_manager"):
		if mgr != null and is_instance_valid(mgr) \
				and (mgr as Node).has_method("spawn_escapee"):
			(mgr as Node).call("spawn_escapee",
				(car as Node2D).global_position, global_position)
			return


func _release_carjack_hold() -> void:
	if _carjack_car != null and is_instance_valid(_carjack_car) \
			and (_carjack_car as Node).has_method("set_carjack_held"):
		(_carjack_car as Node).call("set_carjack_held", false)


## Per-frame validation while the struggle runs: stay frozen at the door,
## face the car, and keep the camera trembling (see _update_camera). Aborts
## if the car is gone, claimed out from under us, or dragged too far.
func _carjack_tick(_delta: float) -> void:
	if not _carjack_active:
		return
	if not input_enabled or is_in_car():
		cancel_carjack()
		return
	if _carjack_car == null or not is_instance_valid(_carjack_car):
		cancel_carjack()
		return
	if not _is_npc_occupied(_carjack_car):
		cancel_carjack()
		return
	if global_position.distance_to(
			(_carjack_car as Node2D).global_position) > carjack_break_dist \
			+ 600.0:
		cancel_carjack()
		return
	x_vel = 0.0
	y_vel = 0.0
	velocity = Vector2.ZERO
	is_firing = false
	# Face the door being wrestled so the pose reads as a struggle.
	var to: Vector2 = (_carjack_car as Node2D).global_position \
		- global_position
	if to.length_squared() > 1.0:
		my_direction = godot_to_scratch_dir(to.normalized())
	# Tremble floor: the camera trauma in _update_camera turns this into the
	# slight continuous shake of the fight. Struggle hits add kicks on top.
	_shake = maxf(_shake, carjack_shake_floor)
	_car_hit_cd = maxf(0.0, _car_hit_cd - _delta)
	_hit_stun = maxf(0.0, _hit_stun - _delta)


func _begin_auto_enter_parked(spot_index: int) -> void:
	_cancel_auto_enter()
	var city := _get_city()
	_auto_enter_parked_spot = spot_index
	if city != null and city.has_method("parked_enter_side_point"):
		var sp: Dictionary = (city.call("get_parking_spots") as Array)[spot_index]
		var local := (global_position - (sp["pos"] as Vector2)).rotated(
			-float(sp.get("yaw", 0.0)))
		_auto_enter_parked_side = 1.0 if local.y >= 0.0 else -1.0
	_auto_enter_time = 0.0
	_auto_enter_avoid = 0.0
	_auto_enter_avoid_time = 0.0
	_auto_enter_best = INF
	_auto_enter_stall = 0.0
	_auto_enter_move_held = _manual_move_input()
	is_firing = false


func _cancel_auto_enter_parked() -> void:
	_auto_enter_parked_spot = -1
	# Share the walk timers with the traffic auto-run.
	_auto_enter_time = 0.0
	_auto_enter_avoid = 0.0
	_auto_enter_avoid_time = 0.0


func _manual_move_input() -> bool:
	# Any manual move input cancels the auto-enter run so the player always
	# has the wheel (WASD/arrows, touch stick, gamepad left stick).
	if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_A) \
			or Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_D) \
			or Input.is_physical_key_pressed(KEY_UP) or Input.is_physical_key_pressed(KEY_DOWN) \
			or Input.is_physical_key_pressed(KEY_LEFT) or Input.is_physical_key_pressed(KEY_RIGHT):
		return true
	var mob := _get_mobile()
	if mob != null:
		var mv: Vector2 = mob.get("move_vec")
		if mv.length() > 0.15:
			return true
	for id in Input.get_connected_joypads():
		if Vector2(Input.get_joy_axis(id, JOY_AXIS_LEFT_X),
				Input.get_joy_axis(id, JOY_AXIS_LEFT_Y)).length() > 0.25:
			return true
	return false


func _auto_enter_clear_dir(want: Vector2) -> Vector2:
	# Local steering for the auto-enter run. Straight at the door side is
	# preferred; when a wall/prop/car blocks the probe it tries detours in
	# ascending angles, keeping the chosen side committed briefly so the
	# player follows an edge instead of dithering left/right each frame.
	if not test_move(global_transform, want * AUTO_ENTER_PROBE):
		return want
	var order: Array[float] = []
	var angles: Array[float] = [32.0, 64.0, 96.0, 128.0]
	for a in angles:
		if _auto_enter_avoid >= 0.0:
			order.append(a)
			order.append(-a)
		else:
			order.append(-a)
			order.append(a)
	for a in order:
		var d := want.rotated(deg_to_rad(a))
		if not test_move(global_transform, d * AUTO_ENTER_PROBE):
			_auto_enter_avoid = signf(a)
			_auto_enter_avoid_time = AUTO_ENTER_AVOID_HOLD
			return d
	# Fully boxed in: back off along the target and let the stall fallback
	# flip the detour side next tick.
	return -want


func _auto_enter_tick(delta: float) -> void:
	var car := _auto_enter_car
	if car == null or not is_instance_valid(car):
		_cancel_auto_enter()
		return
	if not input_enabled or _hit_stun > 0.0:
		_cancel_auto_enter()
		return
	# A new movement press after the run began cancels it (a key already
	# held when the player pressed F/CAR does not).
	var move_held := _manual_move_input()
	if move_held and not _auto_enter_move_held:
		_cancel_auto_enter()
		return
	_auto_enter_move_held = move_held
	_auto_enter_time += delta
	if _auto_enter_time > auto_enter_timeout:
		_cancel_auto_enter()
		return
	if (car as Node).has_method("can_be_entered") \
			and not bool((car as Node).call("can_be_entered")):
		_cancel_auto_enter()
		return
	var scan := render_distance_radius() * auto_enter_radius_frac
	if global_position.distance_to((car as Node2D).global_position) > scan * 1.25:
		_cancel_auto_enter()
		return
	var target: Vector2 = (car as Node).call("get_enter_side_point",
		global_position, _auto_enter_side)
	var to := target - global_position
	var dist := to.length()
	# Board once the door-side stance is reached and the car still accepts
	# a grab from there (the stand point sits inside its side band). An
	# NPC-occupied car starts the door struggle instead of boarding.
	if dist <= auto_enter_arrive \
			and bool((car as Node).call("can_enter_from", global_position)):
		_cancel_auto_enter()
		if _is_npc_occupied(car):
			start_carjack(car)
		else:
			enter_car(car)
		return
	# Detour commitment decays before choosing this frame's direction.
	_auto_enter_avoid_time = maxf(_auto_enter_avoid_time - delta, 0.0)
	if _auto_enter_avoid_time <= 0.0:
		_auto_enter_avoid = 0.0
	# Stall fallback: if the run stops getting closer, swap the detour side
	# so a concave corner (wall + car) is not a permanent dead end.
	if dist < _auto_enter_best - 6.0:
		_auto_enter_best = dist
		_auto_enter_stall = 0.0
	else:
		_auto_enter_stall += delta
		if _auto_enter_stall > auto_enter_stall_flip:
			_auto_enter_avoid = -1.0 if _auto_enter_avoid >= 0.0 else 1.0
			_auto_enter_avoid_time = AUTO_ENTER_AVOID_HOLD
			_auto_enter_best = dist
			_auto_enter_stall = 0.0
	var dir := to / maxf(dist, 0.001)
	var move_dir := _auto_enter_clear_dir(dir)
	my_direction = godot_to_scratch_dir(move_dir)
	# Run the whole way: getting to the car quickly reads better than a
	# leisurely stroll, and entry fires during the sprint at the door side.
	step(step_base * sprint_mult * delta * 4.0, 0.0)


func _auto_enter_parked_tick(delta: float) -> void:
	# Walk to a curb-parked slot's door side, then open the hijack minigame
	# instead of boarding. Mirrors _auto_enter_tick (static target, so no
	# speed gate beyond the hug test on arrival).
	var spot := _auto_enter_parked_spot
	var city := _get_city()
	if city == null or spot < 0:
		_cancel_auto_enter_parked()
		return
	if not input_enabled or _hit_stun > 0.0:
		_cancel_auto_enter_parked()
		return
	var move_held := _manual_move_input()
	if move_held and not _auto_enter_move_held:
		_cancel_auto_enter_parked()
		return
	_auto_enter_move_held = move_held
	_auto_enter_time += delta
	if _auto_enter_time > auto_enter_timeout:
		_cancel_auto_enter_parked()
		return
	if not city.has_method("parked_enter_side_point"):
		_cancel_auto_enter_parked()
		return
	var scan := render_distance_radius() * auto_enter_radius_frac
	var spots: Array = city.call("get_parking_spots")
	if spot < 0 or spot >= spots.size():
		_cancel_auto_enter_parked()
		return
	var spos: Vector2 = (spots[spot] as Dictionary)["pos"]
	if global_position.distance_to(spos) > scan * 1.25:
		_cancel_auto_enter_parked()
		return
	var target: Vector2 = city.call("parked_enter_side_point",
		spot, global_position, _auto_enter_parked_side)
	var to := target - global_position
	var dist := to.length()
	if dist <= auto_enter_arrive \
			and bool(city.call("parked_can_enter_from", spot, global_position)):
		_cancel_auto_enter_parked()
		start_parked_hijack(spot)
		return
	_auto_enter_avoid_time = maxf(_auto_enter_avoid_time - delta, 0.0)
	if _auto_enter_avoid_time <= 0.0:
		_auto_enter_avoid = 0.0
	if dist < _auto_enter_best - 6.0:
		_auto_enter_best = dist
		_auto_enter_stall = 0.0
	else:
		_auto_enter_stall += delta
		if _auto_enter_stall > auto_enter_stall_flip:
			_auto_enter_avoid = -1.0 if _auto_enter_avoid >= 0.0 else 1.0
			_auto_enter_avoid_time = AUTO_ENTER_AVOID_HOLD
			_auto_enter_best = dist
			_auto_enter_stall = 0.0
	var dir := to / maxf(dist, 0.001)
	var move_dir := _auto_enter_clear_dir(dir)
	my_direction = godot_to_scratch_dir(move_dir)
	step(step_base * sprint_mult * delta * 4.0, 0.0)


func enter_car(car: Node2D) -> void:
	_cancel_auto_enter()
	_cancel_auto_enter_parked()
	_release_carjack_hold()
	_carjack_active = false
	_carjack_car = null
	_hijack_active = false
	_hijack_spot = -1
	current_car = car
	_riding_car = true
	car.call("enter", self)
	_saved_layer = collision_layer
	_saved_mask = collision_mask
	collision_layer = 0
	collision_mask = 0
	var col := get_node_or_null("Collision")
	if col is CollisionShape2D:
		(col as CollisionShape2D).set_deferred("disabled", true)
	# The hidden body rides inside the car; its hurtbox must not keep taking
	# or blocking shots at the parked pose.
	var hurt := get_node_or_null("Hurtbox") as Area2D
	if hurt != null:
		hurt.set_deferred("collision_layer", 0)
	visible = false
	if _twin != null and is_instance_valid(_twin):
		(_twin as Node3D).visible = false
	x_vel = 0.0
	y_vel = 0.0
	velocity = Vector2.ZERO
	is_firing = false


func exit_car() -> void:
	if not is_in_car():
		# A traffic rebuild (map edit) frees the whole fleet, including a car
		# the player was riding. current_car is then a freed reference and
		# is_in_car() reports false: restore the parked body so the player is
		# not left invisible with collision disabled.
		if _riding_car:
			_riding_car = false
			current_car = null
			_restore_player_body()
			_car_hit_cd = 0.5
		return
	var car := current_car
	var pos: Vector2 = global_position
	if (car as Node).has_method("get_exit_pos"):
		pos = (car as Node).call("get_exit_pos")
	if (car as Node).has_method("exit_car"):
		(car as Node).call("exit_car")
	current_car = null
	_riding_car = false
	_restore_player_body()
	global_position = CityLayout.clamp_to_island(pos, CityLayout.ISLAND_MARGIN)
	_car_hit_cd = 0.5 # brief grace so the parked car doesn't instantly fling us


func _restore_player_body() -> void:
	# Undo enter_car's parked-body state. Shared by a normal exit and the
	# lost-car cleanup below.
	collision_layer = _saved_layer
	collision_mask = _saved_mask
	var col := get_node_or_null("Collision")
	if col is CollisionShape2D:
		(col as CollisionShape2D).set_deferred("disabled", false)
	var hurt := get_node_or_null("Hurtbox") as Area2D
	if hurt != null:
		hurt.set_deferred("collision_layer", 1)
	visible = true
	if _twin != null and is_instance_valid(_twin):
		(_twin as Node3D).visible = true
	x_vel = 0.0
	y_vel = 0.0
	velocity = Vector2.ZERO


func _f_just_pressed() -> bool:
	var down := Input.is_physical_key_pressed(KEY_F)
	var just := down and not _f_prev
	_f_prev = down
	return just


## Gamepad A edge for car entry/exit (mirrors F). Tracked here instead of
## _control_method so it also fires while hit-stunned or auto-running.
func _joy_button_down(btn: JoyButton) -> bool:
	var joy_id := _get_joy_id()
	if joy_id < 0:
		return false
	return Input.is_joy_button_pressed(joy_id, btn)


func _joy_enter_just_pressed() -> bool:
	var down := _joy_button_down(JOY_BUTTON_A)
	var just := down and not _joy_a_prev
	_joy_a_prev = down
	return just


func _physics_process(delta: float) -> void:
	_fire_block = maxf(_fire_block - delta, 0.0)
	_crash_hurt_cd = maxf(_crash_hurt_cd - delta, 0.0)
	_hijack_cooldown = maxf(0.0, _hijack_cooldown - delta)
	# A map edit rebuilds traffic and frees the whole fleet, a ridden car
	# included. is_in_car() already reports false (validity-checked), but the
	# parked body would stay hidden with its collision bits cleared, so undo
	# that before the on-foot branch.
	if _riding_car and not is_instance_valid(current_car):
		_riding_car = false
		current_car = null
		_restore_player_body()
		global_position = CityLayout.clamp_to_island(global_position,
			CityLayout.ISLAND_MARGIN)
		_car_hit_cd = 0.5
	# Dead: the run is over (death_screen.gd owns the screen). Keep the camera
	# and render state ticking so the last pose/frame stays coherent, but park
	# all movement, weapon and enter/exit handling.
	if is_dead:
		if _hijack_active:
			_hijack_active = false
			_hijack_spot = -1
		if _carjack_active:
			_release_carjack_hold()
			_carjack_active = false
			_carjack_car = null
		_cancel_auto_enter_parked()
		_swallow_punch_press()
		_tick_muzzle_flash(delta)
		_update_camera(delta)
		_update_render(delta)
		return
	# Hijacking: stand still at the door while the lockpick UI owns input.
	# Losing gameplay input (editor / console / death) aborts the attempt so
	# the player is never stuck frozen behind another overlay.
	if _hijack_active:
		if not input_enabled or is_in_car():
			_hijack_active = false
			_hijack_spot = -1
		else:
			x_vel = 0.0
			y_vel = 0.0
			velocity = Vector2.ZERO
			is_firing = false
			_swallow_punch_press()
			_car_hit_cd = maxf(0.0, _car_hit_cd - delta)
			_hit_stun = maxf(0.0, _hit_stun - delta)
			_tick_muzzle_flash(delta)
			_update_engine_audio(delta)
			_update_camera(delta)
			_update_render(delta)
			return
	# NPC carjack struggle: frozen at the door while the spam-click UI owns
	# input. The tick keeps the camera trembling and validates the held car.
	if _carjack_active:
		if not input_enabled or is_in_car():
			cancel_carjack()
			_tick_muzzle_flash(delta)
			_update_camera(delta)
			_update_render(delta)
			return
		_carjack_tick(delta)
		if not _carjack_active:
			# The tick aborted (car gone / dragged away): fall through to the
			# normal on-foot branch this frame instead of staying frozen.
			pass
		else:
			_swallow_punch_press()
			_tick_muzzle_flash(delta)
			_update_engine_audio(delta)
			_update_camera(delta)
			_update_render(delta)
			return
	# F/A enter/exit edge handling (skipped while the map editor owns input).
	# A on the gamepad mirrors F: board alongside a slow car, otherwise
	# auto-run to the nearest enterable car; a second press cancels the run.
	var f_pressed := false
	if input_enabled:
		f_pressed = _f_just_pressed()
		var joy_enter := _joy_enter_just_pressed()
		if joy_enter:
			f_pressed = true
		var mob := _get_mobile()
		if not f_pressed and mob != null \
				and mob.has_method("consume_interact"):
			f_pressed = bool(mob.call("consume_interact"))
	else:
		_f_prev = Input.is_physical_key_pressed(KEY_F)
		_joy_a_prev = _joy_button_down(JOY_BUTTON_A)
	if f_pressed and input_enabled:
		if is_in_car():
			exit_car()
		elif _auto_enter_car != null or _auto_enter_parked_spot != -1:
			_cancel_auto_enter() # second press cancels the auto-run
			_cancel_auto_enter_parked()
		else:
			try_enter_car()
	# Auto-run toward the chosen car's door side. A successful board lands
	# in the in-car branch below on this same tick.
	if not is_in_car() and _auto_enter_car != null:
		_auto_enter_tick(delta)
	elif not is_in_car() and _auto_enter_parked_spot != -1:
		_auto_enter_parked_tick(delta)
	if is_in_car():
		# Ride along: player body follows the car so the Camera2D (child
		# of the player) and the traffic view ring track the drive.
		if current_car != null and is_instance_valid(current_car):
			global_position = (current_car as Node2D).global_position
		is_firing = false
		_swallow_punch_press()
		# Flush tap-to-fire queued while driving; you can't shoot from a car.
		var _mob_flush := _get_mobile()
		if _mob_flush != null and _mob_flush.has_method("consume_fire"):
			_mob_flush.call("consume_fire")
		_car_hit_cd = maxf(_car_hit_cd - delta, 0.0)
		_hit_stun = maxf(_hit_stun - delta, 0.0)
		_tick_muzzle_flash(delta)
		_update_engine_audio(delta)
		_update_camera(delta)
		_update_render(delta)
		return
	if _auto_enter_car == null and _auto_enter_parked_spot == -1:
		_control_method(delta) # Player Controls -> Control Method
	else:
		_swallow_punch_press()
	# else: _auto_enter_tick() already applied this frame's run impulse.
	_general_actor_script(delta) # Player tick -> General Actor Script
	_tick_muzzle_flash(delta)
	_update_engine_audio(delta) # fades out on foot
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


func _build_engine_audio() -> void:
	# Keep all RPM recordings running continuously at a shared pitch and reveal
	# only the adjacent pair around the current rev position. Starting a new
	# sample whenever the RPM
	# crossed a band would restart its combustion phase and make gear/speed
	# changes click. Non-positional because the camera rides with the driver.
	if not _engines.is_empty():
		return
	var streams := VehicleAudio.engine_streams()
	var bus := VehicleAudio.ensure_engine_bus()
	_engine_pitch = engine_pitch_lo
	for i in range(streams.size()):
		var engine := AudioStreamPlayer.new()
		engine.name = "EngineRPM%d" % i
		engine.stream = streams[i]
		engine.bus = bus
		engine.volume_db = -80.0
		engine.pitch_scale = engine_pitch_lo
		add_child(engine)
		engine.play()
		_engines.append(engine)


func _update_engine_audio(delta: float) -> void:
	if _engines.is_empty():
		return
	var speed := 0.0
	var throttle := 0.0
	if is_in_car():
		# Engine note follows forward drive speed, not crash slide. The car's
		# already-clamped pedal value adds revs/load without duplicating keyboard
		# and touch input handling here.
		var ds: Variant = current_car.get("_drive_speed")
		if ds is float or ds is int:
			speed = absf(ds)
		elif (current_car as Node).has_method("get_crash_velocity"):
			speed = (current_car.call("get_crash_velocity") as Vector2).length()
		var pedal: Variant = current_car.get("drive_throttle")
		if pedal is float or pedal is int:
			throttle = absf(pedal)
	var frac := clampf(speed / maxf(engine_full_speed, 1.0), 0.0, 1.0)
	# Road speed is the base RPM (the transmission keeps the engine turning
	# while coasting); throttle can add a limited rev/load band above it.
	var target_rpm := clampf(frac + throttle * (1.0 - frac) \
		* engine_throttle_rev, 0.0, 1.0) if is_in_car() else 0.0
	var target_gain := lerpf(engine_gain_idle, engine_gain_max,
		clampf(target_rpm * 0.75 + throttle * 0.25, 0.0, 1.0)) \
		if is_in_car() else 0.0
	var target_pitch := lerpf(engine_pitch_lo, engine_pitch_hi, target_rpm)
	var w := 1.0 - exp(-engine_smooth * delta)
	_engine_gain = lerpf(_engine_gain, target_gain, w)
	_engine_rpm = lerpf(_engine_rpm, target_rpm, w)
	_engine_pitch = lerpf(_engine_pitch, target_pitch, w)

	# Equal-power crossfade keeps perceived loudness stable between recordings.
	# The six sources have slightly different lengths/phases, so a linear sum
	# would otherwise produce a noticeable gain bump halfway through each band.
	var layer_pos := _engine_rpm * float(_engines.size() - 1)
	var lower := clampi(int(floor(layer_pos)), 0, _engines.size() - 1)
	var upper := mini(lower + 1, _engines.size() - 1)
	var blend := layer_pos - float(lower)
	for i in range(_engines.size()):
		var weight := 0.0
		if lower == upper:
			weight = 1.0 if i == lower else 0.0
		else:
			if i == lower:
				weight = cos(blend * PI * 0.5)
			elif i == upper:
				weight = sin(blend * PI * 0.5)
		var engine := _engines[i]
		engine.volume_db = linear_to_db(maxf(_engine_gain * weight, 0.0001))
		engine.pitch_scale = _engine_pitch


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
	# The perspective 3D view foreshortens the ground away from screen centre,
	# so the plain canvas mapping (screen offset / zoom) would under-read the
	# ground and shear diagonal aim. Un-project the offset through the live 3D
	# camera (City3D.screen_aim_vector) so bullets follow the cursor exactly.
	# Both screen points share the camera translation, so the look-ahead still
	# cannot feed back into aim.
	if _city3d == null or not is_instance_valid(_city3d):
		var parent := get_parent()
		_city3d = parent.get_node_or_null("City3D") if parent != null else null
	if _city3d != null and is_instance_valid(_city3d) \
			and _city3d.has_method("screen_aim_vector"):
		var ground: Vector2 = _city3d.call("screen_aim_vector", mouse_screen, center)
		if ground.length() > 0.001:
			return ground
	return Vector2(
		(mouse_screen.x - center.x) / z.x,
		(mouse_screen.y - center.y) / z.y
	)


## Live stick pair for the camera (move, aim). Re-polled here because
## _control_method is skipped while hit-stunned or auto-running to a car.
func _poll_joy_sticks() -> Array:
	var joy_id := _get_joy_id()
	if joy_id < 0:
		return [Vector2.ZERO, Vector2.ZERO]
	return [Vector2(Input.get_joy_axis(joy_id, JOY_AXIS_LEFT_X),
		Input.get_joy_axis(joy_id, JOY_AXIS_LEFT_Y)),
		Vector2(Input.get_joy_axis(joy_id, JOY_AXIS_RIGHT_X),
		Input.get_joy_axis(joy_id, JOY_AXIS_RIGHT_Y))]


## True when the sticks own the look-ahead: a gamepad is connected and its
## last activity is newer than the last real mouse move. A resting mouse
## reports the same position every frame, so only genuine mouse motion flips
## ownership back (see _control_method).
func _gamepad_owns_camera() -> bool:
	if _get_joy_id() < 0:
		return false
	var sticks := _poll_joy_sticks()
	var move_active: bool = (sticks[0] as Vector2).length() > 0.15
	var aim_active: bool = (sticks[1] as Vector2).length() > 0.2
	if move_active or aim_active:
		_joy_last_use_msec = Time.get_ticks_msec()
		return true
	return _joy_last_use_msec >= _mouse_last_move_msec \
		and _joy_last_use_msec > -1000000


func _update_camera(delta: float) -> void:
	# The map editor drives the camera itself (pan/zoom); leave it alone.
	# Death disables input too, but the camera must settle back from the drive
	# zoom (and decay the last hit shake) behind the death overlay.
	if not input_enabled and not is_dead:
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
	# Car vs. on-foot look-ahead. On foot the camera follows the mouse;
	# while driving it pans automatically in front of where the car is
	# headed (direction of travel at speed, nose heading when slow).
	var in_car := is_in_car() and current_car != null and is_instance_valid(current_car)
	var car_speed := 0.0
	var car_fwd := Vector2.RIGHT
	if in_car:
		if (current_car as Node).has_method("get_crash_velocity"):
			var cv := (current_car as Node).call("get_crash_velocity") as Vector2
			car_speed = cv.length()
			if car_speed > 200.0:
				car_fwd = cv.normalized()
			else:
				car_fwd = Vector2.RIGHT.rotated((current_car as Node2D).rotation)
		else:
			if current_car.get("velocity") is Vector2:
				car_speed = (current_car.get("velocity") as Vector2).length()
			car_fwd = Vector2.RIGHT.rotated((current_car as Node2D).rotation)
	var desired := Vector2.ZERO
	if in_car:
		var lead := (cam_drive_lead_min + car_speed * cam_drive_lead_time) * cam_drive_lead_mult
		if lead > cam_max_offset:
			lead = cam_max_offset
		desired = car_fwd * lead
	else:
		# Touch: no mouse exists (its emulated position follows fingers).
		# Swipe mode pans the camera proportionally like the desktop mouse
		# (near = close look, screen edge = far look); the aim stick leads
		# toward where it points; walking looks ahead of travel; idle/taps
		# leave the camera where it is.
		var _mob2 := _get_mobile()
		if _mob2 != null and bool(_mob2.get("touch_mode")):
			var _drag := bool(_mob2.get("aim_active"))
			var _lp: Vector2 = _mob2.get("look_pos")
			var _ctr := get_viewport().get_visible_rect().size * 0.5
			var _lv := _lp - _ctr
			var _mv: Vector2 = _mob2.get("move_vec")
			var _av: Vector2 = _mob2.get("aim_stick_vec")
			if _drag and _lv.length() > 1.0 \
					and absf(cam.zoom.x) > 0.001 and absf(cam.zoom.y) > 0.001:
				desired = Vector2(_lv.x / cam.zoom.x, _lv.y / cam.zoom.y) * cam_lead
			elif bool(_mob2.get("aim_stick_active")) and _av.length() > 0.15:
				desired = _av.normalized() * AIM_LOOKAHEAD_TOUCH * cam_lead
			elif _mv.length() > 0.15:
				desired = _mv.normalized() * AIM_LOOKAHEAD_TOUCH * cam_lead
			else:
				desired = _cam_base # stay: taps never move the camera
		elif _gamepad_owns_camera():
			# Gamepad owns the camera (right stick moved more recently than
			# the mouse): lead toward the right-stick aim, else travel, else
			# hold so a resting mouse never drags the view.
			var joy_now := _poll_joy_sticks()
			var ra: Vector2 = joy_now[1]
			var ma: Vector2 = joy_now[0]
			if ra.length() > 0.2:
				desired = ra.normalized() * AIM_LOOKAHEAD_TOUCH * cam_lead
			elif ma.length() > 0.15:
				desired = ma.normalized() * AIM_LOOKAHEAD_TOUCH * cam_lead
			else:
				desired = _cam_base
		else:
			desired = get_stable_aim_vector() * cam_lead
	# The wheel moves the mouse to pick a sector; do not let that same cursor
	# drag the look-ahead around behind the blurred backdrop.
	if _wheel_open:
		desired = _cam_base
	# NPC carjack struggle: pin the look-ahead on the player (no mouse lead)
	# so the zoom below frames the fight, and add a small jitter so the
	# pinned frame trembles like a wrestling match even between shake kicks.
	if _carjack_active:
		desired = Vector2.ZERO
		desired += Vector2(randf_range(-14.0, 14.0), randf_range(-14.0, 14.0))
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
	# out while driving (cam_drive_zoom_mult = 1.8x zoomed out anytime in
	# a car). On foot the whole still->run range is 1.35x zoomed out. Keeps zoom
	# isotropic (Vector2 square) so aim
	# stays collinear. Driving uses the car's true velocity (player
	# x_vel/y_vel are zero while riding) and eases from run-zoom when
	# parked to drive-zoom at speed, so entering a car already zooms out.
	var speed := Vector2(x_vel, y_vel).length()
	var target_zoom := 0.0
	if _carjack_active:
		# Punch in on the struggle (larger zoom = closer). The shake floor in
		# _carjack_tick keeps the trauma trembling while this holds.
		target_zoom = carjack_zoom
	elif in_car:
		var td := clampf((car_speed - cam_still_thresh) / maxf(cam_drive_full_speed - cam_still_thresh, 1.0), 0.0, 1.0)
		target_zoom = lerpf(cam_zoom_out, cam_zoom_drive, td) / cam_drive_zoom_mult
	else:
		var t := clampf((speed - cam_still_thresh) / maxf(cam_run_thresh - cam_still_thresh, 1.0), 0.0, 1.0)
		target_zoom = lerpf(cam_zoom_base, cam_zoom_out, t) / 1.35
	# Resolution independence (see CAMERA_REFERENCE_VIEW_H): the authored zooms
	# are pixel ratios, so multiply by the live content height / reference. This
	# also folds in the quality preset's reduced render scale (VIEWPORT content
	# scaling shrinks the visible rect), keeping the world slice constant there
	# instead of zooming in on LOW.
	var view_h := maxf(get_viewport().get_visible_rect().size.y, 1.0)
	target_zoom *= view_h / CAMERA_REFERENCE_VIEW_H
	var wz := 1.0 - exp(-cam_zoom_speed * delta)
	if not _cam_zoom_init:
		# First frame: snap instead of easing in from the scene's authored zoom,
		# which would otherwise show a large high-res window zoomed way out.
		cam.zoom = Vector2(target_zoom, target_zoom)
		_cam_zoom_init = true
	else:
		cam.zoom = cam.zoom.lerp(Vector2(target_zoom, target_zoom), wz)


func _clamp_lookahead_to_walls(desired: Vector2) -> Vector2:
	# Raycast player -> look target in 3D; if a tower is between us and
	# where the camera wants to go, stop the look-ahead at the wall face so
	# neither camera (2D tracks this offset, 3D mirrors it) ends up inside
	# a building. Touch rays along the look-ahead itself, never the mouse
	# cursor (its emulated position follows fingers).
	if desired.length() < 1.0:
		return desired
	var cam3d := get_viewport().get_camera_3d()
	if cam3d == null:
		return desired
	var eye := Vector3(global_position.x, 120.0, global_position.y)
	var target := Vector3.ZERO
	var mob := _get_mobile()
	if mob != null and bool(mob.get("touch_mode")):
		target = eye + Vector3(desired.x, 0.0, desired.y)
	elif _gamepad_owns_camera():
		# Right stick aims in world space, never through the OS cursor: ray
		# along the look-ahead itself like the touch path.
		target = eye + Vector3(desired.x, 0.0, desired.y)
	else:
		var mp := get_viewport().get_mouse_position()
		var ro := cam3d.project_ray_origin(mp)
		var rn := cam3d.project_ray_normal(mp)
		if absf(rn.y) < 0.00001:
			return desired
		var t := -ro.y / rn.y
		if t <= 0.0:
			return desired
		target = ro + rn * t # mouse on the y=0 ground plane
	if (target - eye).length() < 1.0:
		return desired
	var query := PhysicsRayQueryParameters3D.create(eye, target)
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
		var blocking := is_blocking()
		var is_fist_l := punch_tween > 0.1 or blocking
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
		if blocking:
			# Guard up: the lead fist leaves the torso side and sits in front
			# of the face (aim-space center), while the rear fist stays cocked
			# at the side ready to punch.
			hands_l.position = Vector2(block_forward, block_lateral)
		else:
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


func harm(amount: int = 1, from_dir: Vector2 = Vector2.ZERO) -> void:
	# Port of `Harm Actor`: myHP -= 1. Unlike the Scratch respawn, reaching
	# 0 HP ends the run: the HUD bar empties and main/death_screen show the
	# death overlay (see _die). Every hit sprays blood at the player's feet
	# (blood_fx.gd); `from_dir` is the round/punch direction when known.
	if is_dead:
		return
	var before := my_hp
	my_hp = clampi(my_hp - amount, 0, max_hp)
	hp_changed.emit(my_hp, max_hp)
	var dealt := before - my_hp
	if dealt > 0:
		var dir := from_dir
		if dir.length_squared() < 0.0001:
			dir = Vector2.RIGHT.rotated(randf() * TAU)
		var strength := 2.6 if my_hp <= 0 \
			else clampf(0.8 + float(dealt) * 0.4, 0.8, 2.2)
		BloodFX.spawn(get_parent(), global_position, dir, strength)
		# Brief red tint on the mirrored body (ActorMirror3D.hurt_flash).
		if _twin != null and is_instance_valid(_twin) \
				and _twin.has_method("hurt_flash"):
			_twin.call("hurt_flash")
	if my_hp <= 0:
		_die()


func _die() -> void:
	# Latch the dead state, stop the player and tell the HUD. Idempotent so a
	# second bullet/car hit in the same frame cannot re-raise the overlay.
	if is_dead:
		return
	is_dead = true
	my_hp = 0
	hp_changed.emit(my_hp, max_hp)
	# Leave a driven car so the body is visible for the death screen and the
	# engine audio/steering hand back to the world.
	if is_in_car():
		exit_car()
	if _carjack_active:
		_release_carjack_hold()
		_carjack_active = false
		_carjack_car = null
	_cancel_auto_enter()
	input_enabled = false
	is_firing = false
	x_vel = 0.0
	y_vel = 0.0
	velocity = Vector2.ZERO
	# Go back to the spawn point immediately; the overlay covers the jump and
	# PLAY AGAIN resumes from here without rebuilding the city.
	global_position = CityLayout.clamp_to_island(spawn_point,
		CityLayout.ISLAND_MARGIN)
	# The run is over: tell the walkers to stand down at once instead of
	# shooting / brawling / fleeing at the respawn pose until their timers
	# lapse (see pedestrians.on_player_died).
	if get_tree() != null:
		get_tree().call_group("pedestrian_manager", "on_player_died")
	died.emit()


## PLAY AGAIN on the death screen: start a fresh run from the spawn point
## without reloading the scene. Restores HP/input and re-raises `respawned`
## so Main can hand the HUD/tools back.
func respawn() -> void:
	if not is_dead:
		return
	is_dead = false
	my_hp = max_hp
	global_position = CityLayout.clamp_to_island(spawn_point,
		CityLayout.ISLAND_MARGIN)
	x_vel = 0.0
	y_vel = 0.0
	velocity = Vector2.ZERO
	_car_hit_cd = 1.0 # grace so a car at the spawn does not instantly re-hit
	_hit_stun = 0.0
	_shake = 0.0
	is_firing = false
	input_enabled = true
	hp_changed.emit(my_hp, max_hp)
	respawned.emit()


func receive_car_crash(impact: float, from_pos: Vector2) -> void:
	# The car's own body damage lands on whoever is riding it: a hard hit
	# dents the body and hurts the driver (car.gd._register_impact calls this;
	# a cabin bullet hit in receive_bullet_impact calls it too). The short
	# cooldown dedupes the resolver firing across contact frames and keeps a
	# pinned pile-up from draining the whole bar; severity scales so the same
	# wall at full throttle costs more than a parking-lot nudge.
	if is_dead or not is_in_car() or _crash_hurt_cd > 0.0:
		return
	_crash_hurt_cd = car_crash_hurt_cooldown
	var hurt := clampi(1 + int(maxf(impact, 0.0) / car_crash_hurt_ref), 1, 3)
	var dir := global_position - from_pos
	if dir.length_squared() < 1.0:
		dir = Vector2.RIGHT
	harm(hurt, dir.normalized())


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


## Soft pedestrian collision (see the PED_SOFT_* constants). Walkers have no
## physics body by design, so this runs after move_and_slide while on foot:
## every live walker whose soft disc overlaps ours is separated positionally.
## The walker takes PED_SOFT_PED_SHARE via apply_shove (decaying offset, so it
## steps aside and eases back to its route); the player moves by the smaller
## share, so pushing through a crowd meets resistance and a walker can nudge a
## standing player. Skipped while driving, dead, or with no tree yet.
func _resolve_pedestrian_soft() -> void:
	if is_in_car() or is_dead:
		return
	if get_tree() == null:
		return
	var peds := get_tree().get_nodes_in_group("pedestrians")
	if peds.is_empty():
		return
	for n in peds:
		if not (n is Node2D):
			continue
		if not is_instance_valid(n):
			continue
		if (n as Node).is_queued_for_deletion():
			continue
		if (n as Node).has_method("is_dead") \
				and bool((n as Node).call("is_dead")):
			continue
		var ped := n as Node2D
		var pr := 55.0
		if (n as Node).has_method("soft_radius"):
			pr = float((n as Node).call("soft_radius"))
		var min_dist := pr + PED_SOFT_PLAYER_RADIUS
		var delta := global_position - ped.global_position
		if delta.length_squared() > min_dist * min_dist:
			continue
		var d := delta.length()
		var dir := Vector2.RIGHT
		if d > 0.01:
			dir = delta / d
		else:
			dir = Vector2.RIGHT.rotated(randf() * TAU)
		var overlap := min_dist - d
		if (n as Node).has_method("apply_shove"):
			(n as Node).call("apply_shove",
				-dir * overlap * PED_SOFT_PED_SHARE)
		global_position += dir * overlap * PED_SOFT_PLAYER_SHARE
