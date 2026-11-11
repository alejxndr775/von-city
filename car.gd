class_name TrafficCar
extends CharacterBody2D
## A single traffic car: follows a road center-line polyline at a fixed
## lateral lane offset, looping around the city.
##
## Visuals: one Sprite2D sampling res://assets/vehicles/car.svg (nose +X,
## so rotation = travel direction) plus an ActorMirror3D twin under City3D
## so towers occlude the car and it casts/receives real sun shadows,
## exactly like the player (see actor_3d.gd). The 2D source is hidden by
## the twin; the 3D quad is the visible body.
##
## Collision: CharacterBody2D with a rect footprint ~ the visible body,
## so the 2D player (move_and_slide, mask 1) is blocked by cars AND cars
## block each other (car-to-car collision). Movement stays on rails via
## move_and_collide: small rail steps go through the physics server, so a
## car stops at contact instead of overlapping. A forward gap-keeping
## check brakes smoothly before contact and re-accelerates gently.
## Teleports
## (spawn / far relocate / loop wrap, all out of view) set position
## directly. The CollisionShape2D child is skipped by ActorMirror3D, so
## it never spawns a visual.
##
## Impact deformation: hard hits dent the visible body. The twin's quad is
## swapped for a subdivided mesh (see ActorMirror3D.make_body_deformable)
## and each impact crushes the mesh around the obstacle's real footprint:
## the collider's circle/rect shape is sampled in car-local space, so a
## palm trunk notches the bumper and the panel wraps around it instead of
## denting generically toward the middle. Unknown obstacles fall back to
## a gaussian crush at the contact UV. All of it accumulates; on top, the
## sprite scale takes a brief elastic squash along the impact axis
## (mirrored to 3D automatically) and the body permanently shortens a
## little with total damage (crumple). configure() clears all of it:
## respawned / relocated cars come back pristine.
##
## Crash particles: every hard contact spawns one world-space burst at the
## contact point via _crash_fx (see crash_fx.gd: additive sparks + hanging
## smoke + tumbling debris, counts scaled steeply by impact speed). The
## burst fires once per hit at the resolver — never inside
## receive_crash_impulse, which runs on both cars — and light rubs below
## CRASH_MIN_SPEED stay clean.
##
## Screenshake: the driver feels the full hit; the owner of a parked car
## feels a slight thump that fades with distance (see _shake_for).

const CAR_TEX: Texture2D = preload("res://assets/vehicles/car.svg")
const ActorMirror := preload("res://actor_3d.gd")

## Target world length of the car body (px). Scale is derived from the
## imported texture size so the result is independent of svg/scale.
## 593.75 = 475 * 1.25 (1.25x bigger again).
const TARGET_LENGTH := 593.75
## Hitbox shrink vs. the visible sprite (forgiving edges).
const HITBOX_SHRINK := Vector2(0.86, 0.78)
## Car-to-car gap keeping: extra bumper gap + lookahead per speed.
## Braking eases off like brakes (strong decel toward a gap-based target
## speed) and re-acceleration ramps back up gently instead of snapping.
const BUMPER_GAP := 100.0
const BRAKE_LOOKAHEAD := 0.6 # seconds of travel treated as stop distance
const LATERAL_SLACK := 30.0 # extra side margin before cars count as overlapping
const ACCEL := 1620.0 # px/s^2 gentle re-acceleration toward cruise (900 * 1.8)
const BRAKE_DECEL := 5040.0 # px/s^2 firm but smooth braking toward target (2800 * 1.8)
## Player impact: keep rolling through a pedestrian hit instead of
## stopping dead. Fraction of speed retained per blocked frame (the
## player is flung clear, so the way reopens and ACCEL recovers).
const PLAYER_HIT_KEEP := 0.65
## Below this travel speed a car just nudges the player (no fling call).
const PLAYER_HIT_MIN_SPEED := 120.0
## Entering: hug the SIDE of a slow car and press F. Front/back don't count.
const ENTER_SIDE_REACH := 170.0 # px beyond the side edge the player can stand
const ENTER_END_MARGIN := 130.0 # px beyond the bumpers still counted as alongside
const ENTER_SIDE_INSET := 60.0 # how far inside the body still counts as hugging
const MAX_ENTER_SPEED := 684.0 # cars faster than this can't be entered (380 * 1.8)
## Player driving tuning (arcade: speed scalar along heading, no drift).
const DRIVE_ACCEL := 2700.0 # (1500 * 1.8)
const DRIVE_BRAKE := 5040.0 # (2800 * 1.8)
const DRIVE_REVERSE_ACCEL := 1620.0 # (900 * 1.8)
const DRIVE_MAX_FWD := 3420.0 # (1900 * 1.8)
const DRIVE_MAX_REV := 1170.0 # (650 * 1.8)
const DRIVE_DRAG := 1980.0 # (1100 * 1.8)
const DRIVE_TURN_RATE := 2.0 # rad/s at full steer
## Skidmarks: rear-tire trails while drifting or cornering hard (see
## skid_marks.gd). Slip is the velocity component across the heading
## (crash knock gives driven cars a real lateral slide); hard cornering
## is full-ish lock at speed even with no slide (arcade grip).
const SKID_MIN_SPEED := 900.0 # total speed below this never marks
const SKID_SLIP_MIN := 260.0 # lateral px/s that counts as drifting
const SKID_YAW_MIN := 0.9 # rad/s of steering that counts as turning hard
const SKID_HARD_TURN_SPEED := 1350.0 # fwd px/s needed for a hard-turn mark
const SKID_SLIP_SCALE := 700.0 # lateral px/s above MIN for full darkness
## Crash physics: equal-mass momentum exchange with restitution.
## A hard contact no longer dead-stops the hitter and leaves the victim
## frozen. Instead both cars keep sliding: the normal components of the
## two velocities are mixed (elastic with RESTITUTION), tangential parts
## are kept, then friction bleeds the slide off. AI cars derail into a
## short free slide so a T-bone shoves them sideways; driven / parked
## cars keep a lateral slide velocity on top of arcade throttle.
const CRASH_MIN_SPEED := 180.0 # px/s closing speed that counts as a crash
const CRASH_RECOVER := 0.55 # brief throttle/steer upset after a hard hit
const CLAIMANT_SHAKE_RADIUS := 3000.0 # owner's parked car felt within this (px)
const CRASH_RESTITUTION := 0.28 # bounciness kept along the contact normal
const CRASH_SPIN := 1.4 # spin kick scale (rad/s per px/s of off-center hit)
const SLIDE_FRICTION := 1980.0 # px/s^2 linear bleed of crash slide velocity (1100 * 1.8)
const SLIDE_FRICTION_RAIL := 2520.0 # same, for derailed AI cars (1400 * 1.8)
const SPIN_DECAY := 5.0 # exponential decay of crash spin
const DERAIL_TIME := 2.2 # max seconds an AI car slides free before re-rail
const DERAIL_MIN_SLIDE := 120.0 # re-rail once free speed drops below this
const MERGE_RATE := 260.0 # px/s the lane offset eases back after a crash
const REALIGN_RATE := 3.2 # rad/s ease of heading back to rail travel
const MAX_OFFROAD := 3000.0 # clamp absorbed lateral offset (no snap, no runaway)
## Impact deformation tuning (see _register_impact).
const DEFORM_GRID := Vector2i(28, 14) # twin mesh subdivisions (x fwd, y side)
const DENT_RADIUS_UV := 0.16 # gaussian dent radius, fraction of body length
const DENT_RADIUS_GAIN := 0.05 # extra radius per unit of impact severity
const DENT_DEPTH_BASE := 6.0 # px of crush at the dent center, gentle hit
const DENT_DEPTH_GAIN := 22.0 # extra px at severity 1 (≈1200 px/s impact)
const SQUASH_BASE := 0.28 # peak elastic scale squash at severity 1
const SQUASH_BULGE := 0.10 # perpendicular bulge while squashed (volume keep)
const SQUASH_DECAY := 7.0 # exponential recovery rate of the elastic squash
const CRUMPLE_SHORTEN := 0.10 # permanent length loss at damage 1
const CRUMPLE_BULGE := 0.02 # permanent width gain at damage 1
const DEFORM_SPEED_REF := 3420.0 # speed (px/s) at full deformation scale (= DRIVE_MAX_FWD)
const DEFORM_SPEED_MIN := 0.35 # deformation scale at standstill (parked hits still dent)
const DEFORM_SPEED_MAX := 1.6 # deformation scale at top speed
const CityLayout := preload("res://city.gd")
const CrashBurst := preload("res://crash_fx.gd")
const SkidLayer := preload("res://skid_marks.gd")

var driver: Node2D = null # player ref while player is inside, else null
var claimed := false # set on first enter: traffic AI never reclaims this car
var claimant: Node2D = null # player who claimed the car (kept after exit)
var _drive_speed := 0.0 # signed forward speed while driven (px/s)
var _crash_t := 0.0 # counts down while wrecked (brief control upset)
var _knock := Vector2.ZERO # world-space slide velocity (driven/parked)
var _free_vel := Vector2.ZERO # world-space slide velocity (derailed AI)
var _ang_vel := 0.0 # crash spin (rad/s), decays fast
var _derailed_t := 0.0 # > 0 while an AI car slides free off its rails
var _impulse_frame := -1 # guard so a car pair resolves once per frame
var _skid_layer: Node2D = null # shared SkidMarks layer (see skid_marks.gd)

var _pts := PackedVector2Array()
var _cum := PackedFloat32Array()
var _total := 0.0
var _s := 0.0
var _speed := 1980.0 # cruise speed (target when road ahead is clear) (1100 * 1.8)
var _cur_speed := 0.0 # actual speed: eased toward cruise / gap target
var _dir := 1
var _lane_offset := 0.0 # current lateral offset (absorbs crash displacement)
var _base_lane := 0.0 # traffic lane offset: _lane_offset eases back to this
# Road-network state: index into traffic's route list + px to travel
# before the next junction decision may trigger (stops clustered
# crossings from deciding twice for one intersection).
var _route_idx := -1
var _cooldown_px := 0.0

var _sprite: Sprite2D = null
var _twin: Node3D = null
var _seg := 0
# Impact deformation state: _base_scale is the pristine sprite scale from
# _ready, _squash the decaying elastic squash (local axes, + = stretch),
# _damage the 0..1 permanent total mirrored from the twin's dent mesh.
var _base_scale := Vector2.ONE
var _squash := Vector2.ZERO
var _damage := 0.0
var _deform_init := false
## Night headlights: genuine light sources (no fake sprites).
## Two SpotLight3Ds per car (left/right lamps) as children of the 3D twin,
## so they inherit car position/heading automatically; brightness follows
## City3D daylight (on at night, off by day).
const HL_SPOT_ENERGY := 100.0
const HL_SPOT_RANGE := 2400.0
const HL_SPOT_ANGLE := 26.0
const HL_SPOT_HEIGHT := 130.0
const HL_SPOT_PITCH := -22.0
const HL_LATERAL := 85.0
const HL_FADE_LO := 0.15 # daylight below this = full headlights
const HL_FADE_HI := 0.32 # daylight above this = headlights off
var _hl_hold: Node3D = null
var _hl_spots: Array = []


static func create(parent: Node) -> Node2D:
	var c: Node2D = (load("res://car.gd") as GDScript).new()
	parent.add_child(c)
	c.add_to_group("traffic_cars")
	return c


func _ready() -> void:
	# Collision body: layer 1 / mask 1 like the player + buildings, so
	# cars collide with the player, walls AND each other via the physics
	# server. Top-down: floating mode, no floor snapping.
	collision_layer = 1
	collision_mask = 1
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	safe_margin = 4.0
	_sprite = Sprite2D.new()
	_sprite.name = "Body"
	_sprite.texture = CAR_TEX
	var sc := 1.0
	if CAR_TEX != null:
		var w := CAR_TEX.get_size().x
		if w > 1.0:
			sc = TARGET_LENGTH / w
			_sprite.scale = Vector2(sc, sc)
	add_child(_sprite)
	# 2D hitbox: rect ~ the visible body, rotates with the car.
	var col := CollisionShape2D.new()
	col.name = "Collision"
	var rect := RectangleShape2D.new()
	if CAR_TEX != null:
		var world := CAR_TEX.get_size() * sc
		rect.size = world * HITBOX_SHRINK
	else:
		rect.size = Vector2(TARGET_LENGTH * HITBOX_SHRINK.x, 200.0)
	col.shape = rect
	add_child(col)
	# 3D twin (hides this 2D source, shows a lit shadow-casting quad).
	_twin = ActorMirror.new()
	_twin.source = self
	var layer := get_tree().current_scene.get_node_or_null("City3D") if get_tree() != null and get_tree().current_scene != null else null
	if layer == null and get_parent() != null:
		layer = get_parent().get_node_or_null("City3D")
	if layer == null and get_tree() != null:
		# Main scene root holds City3D as a sibling of Traffic.
		var root := get_tree().current_scene
		if root != null:
			layer = root.get_node_or_null("City3D")
	if layer != null:
		layer.add_child(_twin)
	else:
		get_parent().add_child(_twin)
	_base_scale = _sprite.scale
	_install_deform()
	_build_headlights()


func _build_headlights() -> void:
	# Genuine headlight rig under the 3D twin (inherits position/heading).
	# Twin local frame: +X = car forward (see ActorMirror3D mapping),
	# y = height above ground (body ~70, ground ~34), z = lateral.
	# Two SpotLight3Ds (left/right lamps) do the actual road illumination;
	# no emissive meshes or additive cones — the lit shaders (asphalt,
	# sidewalks, grass, car bodies) respond to these real lights.
	if _twin == null or not is_instance_valid(_twin):
		return
	if _hl_hold != null and is_instance_valid(_hl_hold):
		return
	var he := _half_extents()
	var visual_half_x := he.x / maxf(HITBOX_SHRINK.x, 0.01)
	var nose_x := visual_half_x * 0.92
	var hold := Node3D.new()
	hold.name = "Headlights"
	_twin.add_child(hold)
	_hl_hold = hold
	_hl_spots.clear()
	for side in [-1.0, 1.0]:
		var spot := SpotLight3D.new()
		spot.name = "SpotL" if side < 0.0 else "SpotR"
		spot.light_color = Color(1.0, 0.95, 0.80)
		spot.light_energy = 0.0
		spot.spot_range = HL_SPOT_RANGE
		spot.spot_angle = HL_SPOT_ANGLE
		spot.spot_attenuation = 1.1
		spot.shadow_enabled = false
		spot.position = Vector3(nose_x, HL_SPOT_HEIGHT, side * HL_LATERAL)
		spot.rotation_degrees = Vector3(HL_SPOT_PITCH, -90.0, 0.0)
		hold.add_child(spot)
		_hl_spots.append(spot)
	hold.visible = false


func _headlight_level() -> float:
	# 0 = full day (off), 1 = deep night (full on), smooth ramp between.
	var daylight := 1.0
	var city3d: Node = null
	if _twin != null and is_instance_valid(_twin):
		var par := _twin.get_parent()
		if par != null and par.has_method("get_daylight"):
			city3d = par
	if city3d == null and get_tree() != null \
			and get_tree().current_scene != null:
		var root := get_tree().current_scene
		var alt := root.get_node_or_null("City3D")
		if alt != null and alt.has_method("get_daylight"):
			city3d = alt
	if city3d != null:
		daylight = clampf(float(city3d.call("get_daylight")), 0.0, 1.0)
	else:
		return 0.0
	if daylight >= HL_FADE_HI:
		return 0.0
	if daylight <= HL_FADE_LO:
		return 1.0
	return (HL_FADE_HI - daylight) / maxf(HL_FADE_HI - HL_FADE_LO, 0.001)


func _update_headlights() -> void:
	if _hl_hold == null or not is_instance_valid(_hl_hold):
		return
	# Rebuild once if the twin was not ready on the first _ready frame.
	if _hl_spots.is_empty():
		_build_headlights()
		if _hl_hold == null:
			return
	var f := _headlight_level()
	_hl_hold.visible = f > 0.02
	# Genuine spots only: energy follows the night factor. Far cars skip
	# the real lights so distant shadowless spots never all burn at once.
	var energy := HL_SPOT_ENERGY * f
	if f <= 0.02:
		energy = 0.0
	else:
		var cutoff := 7000.0
		var pp := _player_pos()
		if pp.x < 1e29 and global_position.distance_to(pp) > cutoff:
			energy = 0.0
	for s in _hl_spots:
		if s != null and is_instance_valid(s):
			(s as SpotLight3D).light_energy = energy


func _player_pos() -> Vector2:
	if get_tree() == null or get_tree().current_scene == null:
		return Vector2(1e30, 0.0)
	var p := get_tree().current_scene.get_node_or_null("Player")
	if p is Node2D and is_instance_valid(p):
		return (p as Node2D).global_position
	return Vector2(1e30, 0.0)


func configure(city3d: Node3D, route: PackedVector2Array, route_idx: int,
		s: float, speed: float, dir_sign: int, lane_offset: float,
		tint: Color) -> void:
	_pts = route
	_route_idx = route_idx
	_build_cum()
	_s = fposmod(s, maxf(_total, 1.0)) if _total > 0.0 else 0.0
	_speed = speed
	_cur_speed = speed # spawn at cruise: traffic already flows, no ramp-in
	_dir = 1 if dir_sign >= 0 else -1
	_lane_offset = lane_offset
	_base_lane = lane_offset
	_seg = 0
	_cooldown_px = 0.0
	_crash_t = 0.0
	_knock = Vector2.ZERO
	_free_vel = Vector2.ZERO
	_ang_vel = 0.0
	_derailed_t = 0.0
	_impulse_frame = -1
	_drive_speed = 0.0
	_clear_damage()
	if _sprite != null:
		_sprite.modulate = tint
	_apply_tint(tint)
	# Reparent twin under the given City3D if it landed elsewhere.
	if city3d != null and _twin != null and is_instance_valid(_twin):
		if _twin.get_parent() != city3d:
			_twin.get_parent().remove_child(_twin)
			city3d.add_child(_twin)
	_update_pose()


func switch_route(route: PackedVector2Array, route_idx: int, s: float,
		dir_sign: int, lane_offset: float) -> void:
	# Turn onto another road (called by traffic.decide_turn): same speed
	# and look, new rails. Cooldown covers the junction cluster so the
	# crossing just used cannot decide twice. Abort the turn if the
	# target pose overlaps another car (keeps car-to-car bodies apart).
	var old_pts := _pts
	var old_idx := _route_idx
	var old_s := _s
	var old_dir := _dir
	var old_off := _lane_offset
	var old_base := _base_lane
	var old_seg := _seg
	_pts = route
	_route_idx = route_idx
	_build_cum()
	_s = clampf(s, 0.0, maxf(_total - 1.0, 0.0)) if _total > 0.0 else 0.0
	_dir = 1 if dir_sign >= 0 else -1
	_lane_offset = lane_offset
	_base_lane = lane_offset
	_seg = 0
	_cooldown_px = 1200.0
	if _pose_overlaps_car(_pose_at(_s)):
		# Target occupied: stay on the current road (straight through).
		_pts = old_pts
		_route_idx = old_idx
		_build_cum()
		_s = old_s
		_dir = old_dir
		_lane_offset = old_off
		_base_lane = old_base
		_seg = old_seg
		_update_pose()
		return
	_update_pose()


func set_turn_cooldown(px: float) -> void:
	_cooldown_px = maxf(0.0, px)


func _exit_tree() -> void:
	# Twin lives under City3D (different parent): free it with the car
	# so map rebuilds never leak orphan quads.
	if _twin != null and is_instance_valid(_twin):
		_twin.queue_free()
	# Finish our skid strips so the shared layer doesn't hold a dead pair.
	if _skid_layer != null and is_instance_valid(_skid_layer) \
			and _skid_layer.has_method("forget"):
		_skid_layer.call("forget", self)


func _apply_tint(tint: Color) -> void:
	# ActorMirror3D does not copy Sprite2D.modulate into its material,
	# so tint the twin's quad material directly (persists: _sync_quad
	# only rewrites the texture, never the albedo color).
	# Headlights keep their warm-white additive materials untouched.
	if _twin == null or not is_instance_valid(_twin):
		return
	for hold in _twin.get_children():
		if not (hold is Node3D):
			continue
		if String((hold as Node).name) == "Headlights":
			continue
		for mi in (hold as Node3D).get_children():
			if mi is MeshInstance3D:
				var m := (mi as MeshInstance3D).material_override
				if m is StandardMaterial3D:
					(m as StandardMaterial3D).albedo_color = tint


func is_crashed() -> bool:
	return _crash_t > 0.0 or _derailed_t > 0.0


func get_crash_velocity() -> Vector2:
	# True world-space velocity used for momentum exchange.
	if not claimed and _derailed_t > 0.0:
		return _free_vel
	if driver != null:
		return Vector2.RIGHT.rotated(rotation) * _drive_speed + _knock
	if claimed:
		return _knock
	return Vector2.RIGHT.rotated(rotation) * _cur_speed


func _shake_for(impact: float) -> void:
	# Camera kick for the player whose car took the hit. The driver feels
	# the full hit; the owner of a parked car feels a slight thump that
	# fades with distance (nothing when far away). Light rubs shake
	# nobody.
	if impact < CRASH_MIN_SPEED:
		return
	if driver != null and driver.has_method("add_screen_shake"):
		driver.call("add_screen_shake", clampf(impact / 1900.0, 0.3, 1.0))
	elif claimed and claimant != null and is_instance_valid(claimant) \
			and claimant.has_method("add_screen_shake"):
		var d := claimant.global_position.distance_to(global_position)
		if d < CLAIMANT_SHAKE_RADIUS:
			var s := clampf(impact / 1900.0, 0.15, 0.5) \
				* (1.0 - d / CLAIMANT_SHAKE_RADIUS)
			if s > 0.02:
				claimant.call("add_screen_shake", s)


func _crash_fx(contact: Vector2, impact: float) -> void:
	# One-shot spark/smoke burst at the contact point (see crash_fx.gd).
	# Called once per hard contact by the resolver — never inside
	# receive_crash_impulse, which runs on BOTH cars for a single hit and
	# would double-spawn. Guards its own threshold so wall scrapes below
	# crash speed stay clean.
	if impact < CRASH_MIN_SPEED:
		return
	var parent := get_parent()
	if parent == null:
		return
	CrashBurst.spawn(parent, contact, impact)


func _skid_layer_get() -> Node2D:
	# Shared world-space strip layer under our parent (Traffic). Cached;
	# re-fetched if the layer was freed (map rebuilds).
	if _skid_layer != null and is_instance_valid(_skid_layer):
		return _skid_layer
	if get_parent() == null:
		return null
	_skid_layer = SkidLayer.layer_for(get_parent())
	return _skid_layer


func _emit_skids(hard: float) -> void:
	# Drop one sample per rear wheel into the shared layer.
	var layer := _skid_layer_get()
	if layer == null:
		return
	var half := _half_extents()
	var rear := Vector2(-half.x * 0.55, 0.0)
	var track := half.y * 0.75
	layer.call("skid_step", self,
		to_global(rear + Vector2(0.0, -track)),
		to_global(rear + Vector2(0.0, track)), hard)


func _tick_skids_driven(steer: float) -> void:
	# Driven car: mark when sliding sideways (crash knock) or steering
	# hard at speed, even though arcade grip itself doesn't slide.
	var fwd := Vector2.RIGHT.rotated(rotation)
	var vel := fwd * _drive_speed + _knock
	var speed := vel.length()
	if speed < SKID_MIN_SPEED:
		return
	var fwd_speed := fwd.dot(vel)
	var lat := (vel - fwd * fwd_speed).length()
	# Expected yaw from the same grip model the steering uses.
	var grip := clampf(speed / 400.0, 0.0, 1.0)
	grip *= 1.0 - clampf(speed / DRIVE_MAX_FWD, 0.0, 1.0) * 0.45
	var upset := 1.0
	if _crash_t > 0.0:
		upset = 0.45
	var yaw := absf(steer * DRIVE_TURN_RATE * grip * upset)
	var hard_turn := absf(steer) > 0.5 \
		and absf(fwd_speed) > SKID_HARD_TURN_SPEED and yaw > SKID_YAW_MIN
	if lat < SKID_SLIP_MIN and not hard_turn:
		return
	var hard := clampf((lat - SKID_SLIP_MIN) / SKID_SLIP_SCALE, 0.0, 1.0)
	if hard_turn:
		hard = maxf(hard, 0.45)
	_emit_skids(hard)


func _tick_skids_free(vel: Vector2) -> void:
	# Sliding wreck (derailed AI / shoved parked car): mark on lateral
	# slip alone — nobody is steering, so there is no hard-turn case.
	var speed := vel.length()
	if speed < SKID_MIN_SPEED:
		return
	var fwd := Vector2.RIGHT.rotated(rotation)
	var lat := (vel - fwd * fwd.dot(vel)).length()
	if lat < SKID_SLIP_MIN:
		return
	_emit_skids(clampf((lat - SKID_SLIP_MIN) / SKID_SLIP_SCALE, 0.15, 1.0))


func _spin_kick(contact: Vector2, impulse: Vector2) -> void:
	# Off-center hits yaw the car: torque ~ r x J. Scaled to feel right
	# for ~600px bodies, clamped so pile-ups don't helicopter.
	var r := contact - global_position
	var torque := r.x * impulse.y - r.y * impulse.x
	_ang_vel += clampf(torque * CRASH_SPIN / 90000.0,
		-3.2, 3.2)
	_ang_vel += randf_range(-0.25, 0.25) \
		* clampf(impulse.length() / 1200.0, 0.2, 1.0)


func crash(impact_speed: float, from_pos: Vector2) -> void:
	# Legacy entry kept for wall hits: reflect off the wall with
	# restitution and slide, instead of stopping dead.
	if impact_speed < CRASH_MIN_SPEED:
		return
	var n := global_position - from_pos
	if n.length() < 5.0:
		n = -get_crash_velocity()
	if n.length() < 1.0:
		return
	n = n.normalized()
	var v := get_crash_velocity()
	var vn := n.dot(v)
	if vn < 0.0:
		# Moving into the wall: kill most of the into-wall part.
		v -= n * vn * (1.0 + CRASH_RESTITUTION)
		receive_crash_impulse(v, from_pos, impact_speed)
		_crash_fx(from_pos, impact_speed)


func apply_car_crash(from_pos: Vector2, incoming_vel: Vector2) -> void:
	# Other car pushed us without a paired resolve (fallback): treat its
	# velocity as the hitter and mix along the contact normal.
	var self_vel := get_crash_velocity()
	var n := global_position - from_pos
	if n.length() < 5.0:
		n = -incoming_vel
	if n.length() < 1.0:
		return
	n = n.normalized()
	var rel := (self_vel - incoming_vel).dot(n)
	if rel > -CRASH_MIN_SPEED:
		return # separating or gentle touch: physics server handles it
	_resolve_pair(self_vel, incoming_vel, n, from_pos)


func _resolve_pair(self_vel: Vector2, other_vel: Vector2, n: Vector2,
		contact: Vector2) -> Array:
	# Equal-mass 1D elastic collision along n (n pushes SELF out).
	# Returns [new_self_vel, new_other_vel]. Tangential parts untouched.
	var v1n := n.dot(self_vel)
	var v2n := n.dot(other_vel)
	var e := CRASH_RESTITUTION
	var v1n_new := (1.0 - e) * 0.5 * v1n + (1.0 + e) * 0.5 * v2n
	var v2n_new := (1.0 - e) * 0.5 * v2n + (1.0 + e) * 0.5 * v1n
	var t1 := self_vel - n * v1n
	var t2 := other_vel - n * v2n
	return [t1 + n * v1n_new, t2 + n * v2n_new]


func receive_crash_impulse(new_vel: Vector2, contact: Vector2,
		impact: float, from: Object = null) -> void:
	# Take the post-impulse velocity from a paired resolve and enter the
	# matching slide state. Walls pass their reflected velocity here too.
	# `from` is the other collider (car / prop / building) when known, so
	# the dent can wrap around its real footprint (see _register_impact).
	_crash_t = maxf(_crash_t, CRASH_RECOVER)
	_shake_for(impact)
	_spin_kick(contact, new_vel - get_crash_velocity())
	_register_impact(contact, impact, from)
	if not claimed:
		# AI: derail into a free slide instead of snapping back to rails.
		_derailed_t = DERAIL_TIME
		_free_vel = new_vel
		_cur_speed = 0.0
		_cooldown_px = maxf(_cooldown_px, 600.0)
	elif driver != null:
		# Driven: split into forward drive + lateral slide so the car
		# keeps its heading speed but visibly drifts sideways.
		var fwd := Vector2.RIGHT.rotated(rotation)
		var f := clampf(fwd.dot(new_vel), -DRIVE_MAX_REV, DRIVE_MAX_FWD)
		_drive_speed = f
		_knock = new_vel - fwd * f
		if _knock.length() > 2200.0:
			_knock = _knock.normalized() * 3960.0
	else:
		_knock = new_vel
		if _knock.length() > 2200.0:
			_knock = _knock.normalized() * 3960.0


func _install_deform() -> void:
	# Swap the twin's quad for the dentable subdivided mesh. Retried in
	# _process until it sticks (twin may not exist on the very first frame
	# in odd parenting situations); harmless to call when already installed.
	if _deform_init or _sprite == null:
		return
	if _twin == null or not is_instance_valid(_twin):
		return
	if _twin.has_method("make_body_deformable"):
		if bool(_twin.call("make_body_deformable", _sprite, DEFORM_GRID)):
			_deform_init = true


func _clear_damage() -> void:
	# Pristine body: no dents, no squash, no crumple (spawn / relocate).
	_damage = 0.0
	_squash = Vector2.ZERO
	_install_deform()
	if _deform_init and _twin != null and is_instance_valid(_twin) \
			and _twin.has_method("reset_body_deformation"):
		_twin.call("reset_body_deformation", _sprite)
	_apply_deform()


func get_damage() -> float:
	return clampf(_damage, 0.0, 1.0)


func _register_impact(contact: Vector2, impact: float,
		collider: Object = null) -> void:
	# Deform the body where the hit landed: a permanent dent in the twin's
	# mesh conformed to the collider's real footprint (see
	# _impact_obstacle: a palm trunk notches the bumper and the panel wraps
	# around it) plus a brief elastic squash along the local impact axis.
	# Both scale with pre-impact travel speed: the same closing impact
	# dents a fast car more than a parked one. Light rubs leave no mark.
	if _sprite == null or CAR_TEX == null:
		return
	if impact < CRASH_MIN_SPEED:
		return
	var k := clampf(impact / 1200.0, 0.25, 1.5)
	# Pre-impact speed scale: get_crash_velocity() still holds the old
	# velocity here (callers assign the post-impulse slide afterwards).
	var spd := get_crash_velocity().length()
	var speed_t := clampf(spd / DEFORM_SPEED_REF, 0.0, 1.0)
	var speed_scale := lerpf(DEFORM_SPEED_MIN, DEFORM_SPEED_MAX, speed_t)
	var k_eff := k * speed_scale
	var tex_size := CAR_TEX.get_size()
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
		if _twin.has_method("body_damage"):
			_damage = clampf(float(_twin.call("body_damage", _sprite)),
				0.0, 1.0)
		else:
			_damage = clampf(_damage + 0.08 * k_eff, 0.0, 1.0)
	else:
		_damage = clampf(_damage + 0.08 * k_eff, 0.0, 1.0)
	# Elastic squash along the impact axis, bulge across it: a front hit
	# (local +X) briefly shortens the nose, a side hit narrows the flank.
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


func _to_mesh(local: Vector2) -> Vector2:
	# Car-local px -> dent-mesh px (mesh frame: x = texture px centered,
	# +y = texture up; see ActorMirror3D._build_deform_mesh).
	return Vector2(local.x / _base_scale.x, -local.y / _base_scale.y)


func _impact_obstacle(collider: Object) -> Dictionary:
	# Sample the collider's 2D footprint and return it in dent-mesh space
	# for ActorMirror3D.add_body_impact ({} when unknown: gaussian dent).
	# Circles cover palm trunks; oriented rects cover other cars, panel
	# props and buildings. World px convert with our own base scale (all
	# car bodies share the same texture mapping; static shapes are ~1:1).
	if collider == null or collider == self:
		return {}
	if not (collider is Node2D) or not is_instance_valid(collider):
		return {}
	var col := collider as Node2D
	var sc := _base_scale.x
	if sc < 0.01:
		return {}
	# Other traffic car: oriented rect from its hitbox.
	if (collider as Node).is_in_group("traffic_cars") \
			and (collider as Node).has_method("_half_extents"):
		var he: Vector2 = (collider as Node).call("_half_extents")
		return {"kind": "obb", "center": _to_mesh(to_local(col.global_position)),
			"half": he / sc,
			"angle": -(col.global_rotation - global_rotation)}
	# Prop: trunk circle, or its rect footprint for panel props.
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
	# Generic: first collision shape child (buildings, signs, ...).
	if collider is CollisionObject2D:
		for child in (collider as Node).get_children():
			if not (child is CollisionShape2D):
				continue
			var cs := child as CollisionShape2D
			if cs.shape == null:
				continue
			var c_world: Vector2 = col.to_global(cs.position)
			var center := _to_mesh(to_local(c_world))
			# World extent per axis: shape units scaled by the shape
			# node's own scale and the body's global scale.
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
	# Sprite scale = pristine x elastic squash x permanent crumple. The
	# twin mirrors sprite scale every frame, so the 3D body follows.
	if _sprite == null:
		return
	var crumple := Vector2(1.0 - CRUMPLE_SHORTEN * _damage,
		1.0 + CRUMPLE_BULGE * _damage)
	_sprite.scale = Vector2(
		_base_scale.x * (1.0 + _squash.x) * crumple.x,
		_base_scale.y * (1.0 + _squash.y) * crumple.y)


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


func _process(delta: float) -> void:
	_tick_deform(delta)
	_update_headlights()


func _physics_process(delta: float) -> void:
	# Player-owned cars leave the rails: driven cars run arcade physics,
	# parked (claimed, no driver) cars sit as solid bodies but can still
	# be shoved by crashes (knock slides them via the physics server).
	if claimed:
		if driver != null:
			_drive_physics(delta)
		else:
			_parked_physics(delta)
		return
	_crash_t = maxf(0.0, _crash_t - delta)
	if _derailed_t > 0.0:
		_derailed_physics(delta)
		return
	if _crash_t > 0.0:
		# Brief upset after a light tap: ease back to cruise instead of
		# snapping. Heavy hits derail above and never reach this.
		_cur_speed = move_toward(_cur_speed, 0.0, BRAKE_DECEL * delta)
		_cooldown_px = maxf(0.0, _cooldown_px - 200.0 * delta)
		return
	if _pts.size() < 2 or _total <= 0.0:
		return
	# Car-to-car gap keeping with brake-like easing: a gap-based target
	# speed ramps down as the bumper gap closes, and _cur_speed chases it
	# with firm braking / gentle acceleration. move_and_collide below is
	# the solid-body backstop at actual contact.
	var target_speed := _gap_target_speed()
	if target_speed > _cur_speed:
		_cur_speed = move_toward(_cur_speed, target_speed, ACCEL * delta)
	else:
		_cur_speed = move_toward(_cur_speed, target_speed, BRAKE_DECEL * delta)
	var traveled := _cur_speed * delta
	_cooldown_px = maxf(0.0, _cooldown_px - traveled)
	if traveled < 0.001:
		_check_junction()
		return
	var raw := _s + float(_dir) * traveled
	if raw < 0.0 or raw >= _total:
		# End of the line: wrap (loop) — unless the wrap target is
		# currently in the player's view, which would pop a car into
		# sight. Then U-turn instead: same road end, opposite lane, no
		# teleport at all (rare; only short stubs fully in view).
		var target_s := fposmod(raw, _total)
		if _wrap_target_in_view(target_s):
			_dir = -_dir
			_lane_offset = -_lane_offset
			_base_lane = -_base_lane
			_s = clampf(raw, 0.0, maxf(_total - 1.0, 0.0))
			_check_junction()
			_update_pose()
		else:
			# Loop wrap is a far teleport (both ends out of view):
			# set position directly, no physics sweep across the map.
			_s = target_s
			_check_junction()
			_update_pose()
		return
	var s_before := _s
	var pos_before := global_position
	_s = raw
	_check_junction()
	# Ease back toward the traffic lane after a crash-absorbed offset:
	# the car visibly merges instead of snapping sideways.
	_lane_offset = move_toward(_lane_offset, _base_lane, MERGE_RATE * delta)
	# Rail step through the physics server so cars are solid bodies:
	# contact with another car / player / wall stops the car instead
	# of overlapping it. _s is synced to the distance actually moved.
	var target := _pose_at(_s)
	var motion: Vector2 = (target[0] as Vector2) - global_position
	# Face travel, but lerp while merging so a spun car swings back
	# smoothly instead of snapping orientation in one frame.
	var want_ang := (target[1] as Vector2).angle()
	var lane_off := absf(_lane_offset - _base_lane)
	var align_rate := REALIGN_RATE if lane_off > 8.0 else 14.0
	rotation = lerp_angle(rotation, want_ang, clampf(align_rate * delta, 0.0, 1.0))
	if motion.length() < 0.001:
		return
	var col := move_and_collide(motion)
	if col != null:
		var desired := motion.length()
		var actual := 0.0
		if desired > 0.001:
			actual = (global_position - pos_before).dot(motion / desired)
		var frac := clampf(actual / desired, 0.0, 1.0) if desired > 0.001 else 0.0
		_s = s_before + float(_dir) * traveled * frac
		var collider := col.get_collider()
		if collider != null and (collider as Node).has_method("apply_car_hit"):
			# Pedestrian hit: fling them clear and keep rolling instead
			# of stopping dead. Speed dips (bumper drag) but never
			# zeroes, so the car pushes on through as the way reopens.
			# Side-hug exception: a slow car doesn't fling someone
			# standing alongside it, so the player can grab it with F.
			var cpos := (collider as Node2D).global_position
			if can_enter_from(cpos):
				_cur_speed *= PLAYER_HIT_KEEP
			else:
				var cvel := travel_velocity()
				if cvel.length() > PLAYER_HIT_MIN_SPEED:
					(collider as Node).call("apply_car_hit", global_position, cvel)
				_cur_speed *= PLAYER_HIT_KEEP
		elif collider != null and (collider as Node).is_in_group("traffic_cars"):
			# Car-to-car crash: paired momentum exchange. Both cars keep
			# sliding with their new velocities (AI cars derail free).
			var my_vel := get_crash_velocity()
			var other_vel: Vector2 = my_vel
			if (collider as Node).has_method("get_crash_velocity"):
				other_vel = (collider as Node).call("get_crash_velocity")
			var n: Vector2 = col.get_normal()
			if n.length() < 0.5:
				n = global_position - (collider as Node2D).global_position
			if n.length() < 1.0:
				n = -my_vel
			if n.length() < 1.0:
				_s = s_before + float(_dir) * traveled * frac
				return
			n = n.normalized()
			var closing := (my_vel - other_vel).dot(n)
			_s = s_before + float(_dir) * traveled * frac
			if closing < CRASH_MIN_SPEED and closing > -CRASH_MIN_SPEED:
				# Gentle kiss: brake to a stop over a few frames, no derail.
				_cur_speed = move_toward(_cur_speed, 0.0, BRAKE_DECEL * delta)
				_crash_t = maxf(_crash_t, 0.25)
				return
			var pair := _resolve_pair(my_vel, other_vel, n,
				col.get_position())
			_crash_fx(col.get_position(), absf(closing))
			receive_crash_impulse(pair[0], col.get_position(), absf(closing),
				collider)
			if (collider as Node).has_method("receive_crash_impulse"):
				(collider as Node).call("receive_crash_impulse",
					pair[1], col.get_position(), absf(closing), self)
		else:
			# Wall / building / prop: reflect the into-wall component with
			# restitution and derail into a slide (glance off, don't stop).
			var v := get_crash_velocity()
			var n2: Vector2 = col.get_normal()
			if n2.length() < 0.5:
				n2 = -v
			if n2.length() < 1.0:
				_s = s_before + float(_dir) * traveled * frac
				return
			n2 = n2.normalized()
			var into := n2.dot(v)
			_s = s_before + float(_dir) * traveled * frac
			if into > -CRASH_MIN_SPEED:
				_cur_speed = move_toward(_cur_speed, 0.0, BRAKE_DECEL * delta)
				return
			# v' = v - (1+e) * into * n (into is negative): bounce + slide.
			var reflected := v - n2 * into * (1.0 + CRASH_RESTITUTION)
			# Walls eat a bit of the tangential slide (scrape).
			reflected *= 0.88
			_crash_fx(col.get_position(), absf(into))
			receive_crash_impulse(reflected, col.get_position(), absf(into),
				collider)


func _derailed_physics(delta: float) -> void:
	# Free slide off the rails after a hard hit. Friction bleeds speed,
	# spin decays, further contacts keep exchanging momentum so pile-ups
	# push through each other instead of freezing.
	_crash_t = maxf(0.0, _crash_t - delta)
	_derailed_t = maxf(0.0, _derailed_t - delta)
	rotation += _ang_vel * delta
	_ang_vel *= exp(-SPIN_DECAY * delta)
	if absf(_ang_vel) < 0.02:
		_ang_vel = 0.0
	velocity = _free_vel
	move_and_slide()
	_free_vel = _free_vel.move_toward(Vector2.ZERO, SLIDE_FRICTION_RAIL * delta)
	_handle_free_contacts()
	_tick_skids_free(_free_vel)
	global_position = CityLayout.clamp_to_island(global_position,
		CityLayout.ISLAND_MARGIN)
	if _derailed_t <= 0.0 or _free_vel.length() < DERAIL_MIN_SLIDE:
		_rerail()


func _handle_free_contacts() -> void:
	# Momentum exchange while sliding free (derailed AI). Guarded per
	# frame pair so A->B doesn't immediately get re-resolved by B->A.
	var frame := Engine.get_physics_frames()
	for i in range(get_slide_collision_count()):
		var sc := get_slide_collision(i)
		var cc := sc.get_collider()
		if cc == null:
			continue
		if (cc as Node).has_method("apply_car_hit") \
				and not (cc as Node).is_in_group("traffic_cars"):
			var cvel := _free_vel
			if cvel.length() > PLAYER_HIT_MIN_SPEED \
					and not can_enter_from((cc as Node2D).global_position):
				(cc as Node).call("apply_car_hit", global_position, cvel)
			_free_vel *= 0.92
			continue
		if (cc as Node).is_in_group("traffic_cars"):
			if (cc as Node).has_method("get_crash_velocity") \
					and (cc as Node).has_method("receive_crash_impulse"):
				# Pair guard: resolve once per frame per car.
				if _impulse_frame == frame:
					continue
				_impulse_frame = frame
				var other_vel: Vector2 = (cc as Node).call("get_crash_velocity")
				var n: Vector2 = sc.get_normal()
				if n.length() < 0.5:
					n = global_position - (cc as Node2D).global_position
				if n.length() < 1.0:
					continue
				n = n.normalized()
				var closing := (_free_vel - other_vel).dot(n)
				if absf(closing) < CRASH_MIN_SPEED:
					# Light rub: share a little, keep sliding.
					_free_vel -= n * closing * 0.5
					continue
				var pair := _resolve_pair(_free_vel, other_vel, n,
					sc.get_position())
				var impulse: Vector2 = (pair[0] as Vector2) - _free_vel
				_free_vel = pair[0]
				_crash_t = maxf(_crash_t, CRASH_RECOVER)
				_shake_for(absf(closing))
				_crash_fx(sc.get_position(), absf(closing))
				_spin_kick(sc.get_position(), impulse)
				_register_impact(sc.get_position(), absf(closing), cc)
				(cc as Node).call("receive_crash_impulse",
					pair[1], sc.get_position(), absf(closing), self)
		else:
			# Wall scrape while derailed: reflect + keep sliding.
			var n2: Vector2 = sc.get_normal()
			if n2.length() < 0.5:
				continue
			n2 = n2.normalized()
			var into := n2.dot(_free_vel)
			if into < 0.0:
				_free_vel -= n2 * into * (1.0 + CRASH_RESTITUTION)
				_free_vel *= 0.9
				_ang_vel *= 0.7
				_shake_for(absf(into) * 0.5)
				_crash_fx(sc.get_position(), absf(into))
				_register_impact(sc.get_position(), absf(into), cc)


func _rerail() -> void:
	# Slide settled: rejoin the rails WITHOUT snapping. The nearest rail
	# frame becomes the new _s and the current displacement is absorbed
	# into _lane_offset, so the next rail pose equals the current position
	# and the car merges back to its lane over the following seconds.
	_derailed_t = 0.0
	if _pts.size() < 2 or _total <= 0.0:
		_free_vel = Vector2.ZERO
		_ang_vel = 0.0
		return
	var best_s := _s
	var best_q := global_position
	var best_t := Vector2.RIGHT
	var best_d := INF
	for i in range(_pts.size() - 1):
		var a := _pts[i]
		var b := _pts[i + 1]
		var q := Geometry2D.get_closest_point_to_segment(global_position, a, b)
		var d := global_position.distance_squared_to(q)
		if d < best_d:
			best_d = d
			var seg_len := a.distance_to(b)
			var t := 0.0
			if seg_len > 0.001:
				t = clampf((q - a).dot(b - a) / (seg_len * seg_len), 0.0, 1.0)
			best_s = float(_cum[i]) + t * seg_len if i < _cum.size() else _s
			best_q = q
			best_t = (b - a) / seg_len if seg_len > 0.5 else Vector2.RIGHT
	_s = clampf(best_s, 0.0, maxf(_total - 1.0, 0.0))
	# Keep the same side of the street while matching the spun heading:
	# flip rail direction (and lane side) if the car now faces backward.
	var heading := Vector2.RIGHT.rotated(rotation)
	if _free_vel.length() > 150.0:
		heading = _free_vel.normalized()
	if (best_t * float(_dir)).dot(heading) < 0.0:
		_dir = -_dir
		_base_lane = -_base_lane
	# Absorb the displacement so pose == position: no position snap.
	var right := Vector2(-best_t.y, best_t.x)
	var off := (global_position - best_q).dot(right)
	_lane_offset = clampf(off, -MAX_OFFROAD, MAX_OFFROAD)
	# Carry slide speed into rail speed: no speed snap, no launch.
	var travel := (best_t * float(_dir)).normalized()
	_cur_speed = clampf(_free_vel.dot(travel), 0.0, _speed)
	_free_vel = Vector2.ZERO
	_ang_vel *= 0.3
	# Keep the spun heading: the rail step lerps it back via REALIGN_RATE.
	_seg = 0
	_cooldown_px = maxf(_cooldown_px, 600.0)


func travel_velocity() -> Vector2:
	# Legacy accessor: true velocity including slide states.
	return get_crash_velocity()


func _check_junction() -> void:
	# Trigger a random turn decision when a junction on the current road
	# was just passed (sorted decision points from traffic). Cooldown
	# covers clustered crossings; stale triggers are re-checked by
	# traffic.decide_turn via distance.
	if _cooldown_px > 0.0 or _route_idx < 0:
		return
	var traffic := get_parent()
	if traffic == null or not traffic.has_method("get_junctions_for_road"):
		return
	var window: float = 120.0
	if not traffic.has_method("decide_turn"):
		return
	var turn_win: float = float(traffic.get("turn_window"))
	if turn_win > 0.0:
		window = turn_win
	var lst: Array = traffic.call("get_junctions_for_road", _route_idx)
	if lst.is_empty():
		return
	if _dir > 0:
		for e in lst:
			var es := float((e as Dictionary)["s"])
			if es > _s:
				break
			if es > _s - window:
				traffic.call("decide_turn", self,
					int((e as Dictionary)["junc"]))
				break
	else:
		for i in range(lst.size() - 1, -1, -1):
			var es2 := float((lst[i] as Dictionary)["s"])
			if es2 < _s:
				break
			if es2 < _s + window:
				traffic.call("decide_turn", self,
					int((lst[i] as Dictionary)["junc"]))
				break


func _wrap_target_in_view(target_s: float) -> bool:
	var traffic := get_parent()
	if traffic == null or not traffic.has_method("is_in_view"):
		return false
	var sample := _sample_at(target_s)
	var center: Vector2 = sample[0]
	var tangent: Vector2 = sample[1]
	var right := Vector2(-tangent.y, tangent.x)
	var target_pos := center + right * _lane_offset
	return bool(traffic.call("is_in_view", target_pos))


func _build_cum() -> void:
	_cum = PackedFloat32Array()
	_cum.append(0.0)
	var acc := 0.0
	for i in range(1, _pts.size()):
		acc += _pts[i - 1].distance_to(_pts[i])
		_cum.append(acc)
	_total = acc
	_seg = 0


func _sample_at(s_val: float) -> Array:
	# Center + tangent at arc distance s_val (no state change).
	var center := _pts[0]
	var tangent := Vector2.RIGHT
	if _pts.size() >= 2 and _total > 0.0:
		var s := clampf(s_val, 0.0, maxf(_total - 0.001, 0.0))
		var lo := 0
		var hi := _cum.size() - 2
		var seg := 0
		while lo <= hi:
			var mid := (lo + hi) >> 1
			if _cum[mid] <= s and s < _cum[mid + 1]:
				seg = mid
				break
			elif s < _cum[mid]:
				hi = mid - 1
			else:
				lo = mid + 1
		if lo > hi:
			seg = clampi(lo, 0, _cum.size() - 2)
		var a := _pts[seg]
		var b := _pts[seg + 1]
		var seg_len := _cum[seg + 1] - _cum[seg]
		var t := 0.0
		if seg_len > 0.001:
			t = clampf((s - _cum[seg]) / seg_len, 0.0, 1.0)
		center = a.lerp(b, t)
		var d := b - a
		if d.length() > 0.5:
			tangent = d.normalized()
	return [center, tangent]


func is_player_driven() -> bool:
	return driver != null


func is_claimed() -> bool:
	return claimed


func can_enter_from(pos: Vector2) -> bool:
	# Side-hug check: player must stand alongside the body (not front/back,
	# not far away) and the car must be slow enough to grab.
	# Sliding wrecks can't be grabbed mid-slide.
	if driver != null:
		return false
	if get_crash_velocity().length() > MAX_ENTER_SPEED:
		return false
	if _cur_speed > MAX_ENTER_SPEED and _drive_speed == 0.0:
		# Claimed parked cars have _cur_speed 0; AI cars report rail speed.
		# Use rail speed for AI, drive speed when driven (driven already
		# excluded above, but keep the check symmetric).
		return false
	if _drive_speed != 0.0 and absf(_drive_speed) > MAX_ENTER_SPEED:
		return false
	var local := to_local(pos)
	var half := _half_extents()
	if absf(local.x) > half.x + ENTER_END_MARGIN:
		return false # beyond bumpers: front/back, not the side
	var lat := absf(local.y)
	if lat > half.y + ENTER_SIDE_REACH:
		return false # too far from the car
	if lat < half.y - ENTER_SIDE_INSET:
		return false # deep inside / center: not hugging the side
	return true


func enter(p: Node2D) -> void:
	driver = p
	claimed = true
	claimant = p # stays set after exit: still the player's car
	_cur_speed = 0.0
	_drive_speed = 0.0
	_crash_t = 0.0
	_knock = Vector2.ZERO
	_free_vel = Vector2.ZERO
	_ang_vel = 0.0
	_derailed_t = 0.0
	velocity = Vector2.ZERO


func exit_car() -> void:
	driver = null
	_cur_speed = 0.0
	_drive_speed = 0.0
	_crash_t = 0.0
	_ang_vel = 0.0
	_derailed_t = 0.0
	# Keep residual knock so a wreck you jump out of can still settle.
	velocity = Vector2.ZERO


func get_exit_pos() -> Vector2:
	# Curbside drop: right of travel (+Y local), just clear of the body.
	var half := _half_extents()
	var side := Vector2(0.0, half.y + 130.0)
	var pos: Vector2 = to_global(side)
	return CityLayout.clamp_to_island(pos, CityLayout.ISLAND_MARGIN)


func _parked_physics(delta: float) -> void:
	# Claimed but driverless: solid body that slides when shoved.
	# Linear friction bleeds the slide; contacts exchange momentum so a
	# parked car hit by a speeder gets carried instead of staying frozen.
	_crash_t = maxf(0.0, _crash_t - delta)
	rotation += _ang_vel * delta
	_ang_vel *= exp(-SPIN_DECAY * delta)
	if _knock.length() < 5.0:
		_knock = Vector2.ZERO
		_ang_vel = 0.0
		velocity = Vector2.ZERO
		return
	velocity = _knock
	move_and_slide()
	_knock = _knock.move_toward(Vector2.ZERO, SLIDE_FRICTION * delta)
	var frame := Engine.get_physics_frames()
	for i in range(get_slide_collision_count()):
		var sc := get_slide_collision(i)
		var cc := sc.get_collider()
		if cc == null:
			continue
		if (cc as Node).is_in_group("traffic_cars") \
				and (cc as Node).has_method("get_crash_velocity") \
				and (cc as Node).has_method("receive_crash_impulse"):
			if _impulse_frame == frame:
				continue
			_impulse_frame = frame
			var other_vel: Vector2 = (cc as Node).call("get_crash_velocity")
			var n: Vector2 = sc.get_normal()
			if n.length() < 0.5:
				n = _knock
			if n.length() < 1.0:
				continue
			n = n.normalized()
			var closing := (_knock - other_vel).dot(n)
			if absf(closing) < CRASH_MIN_SPEED:
				_knock -= n * closing * 0.5
				continue
			var pair := _resolve_pair(_knock, other_vel, n, sc.get_position())
			_spin_kick(sc.get_position(), pair[0] - _knock)
			_knock = pair[0]
			_crash_t = maxf(_crash_t, CRASH_RECOVER)
			_shake_for(absf(closing))
			_crash_fx(sc.get_position(), absf(closing))
			_register_impact(sc.get_position(), absf(closing), cc)
			(cc as Node).call("receive_crash_impulse",
				pair[1], sc.get_position(), absf(closing), self)
		else:
			var n2: Vector2 = sc.get_normal()
			if n2.length() > 0.5:
				n2 = n2.normalized()
				var into := n2.dot(_knock)
				if into < 0.0:
					_knock -= n2 * into * (1.0 + CRASH_RESTITUTION)
					_knock *= 0.9
					_shake_for(absf(into))
					_crash_fx(sc.get_position(), absf(into))
					_register_impact(sc.get_position(), absf(into), cc)
	if _knock.length() < 30.0:
		_knock = Vector2.ZERO
	_tick_skids_free(_knock)
	global_position = CityLayout.clamp_to_island(global_position, CityLayout.ISLAND_MARGIN)


func _drive_physics(delta: float) -> void:
	# Arcade driving + crash slide. Throttle/steer stay alive through the
	# slide (upset briefly halves them) so a wreck keeps gliding instead
	# of locking up. Contacts resolve momentum along the contact normal:
	# the hitter keeps its tangential speed and hands its normal speed to
	# the victim — a T-bone shoves the victim sideways, a head-on shares
	# forward speed, nobody teleports backward.
	_crash_t = maxf(0.0, _crash_t - delta)
	var upset := 1.0
	if _crash_t > 0.0:
		upset = 0.45
	_knock = _knock.move_toward(Vector2.ZERO, SLIDE_FRICTION * delta * 0.55)
	rotation += _ang_vel * delta
	_ang_vel *= exp(-SPIN_DECAY * delta)
	var throttle := 0.0
	if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
		throttle += 1.0
	if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
		throttle -= 1.0
	var steer := 0.0
	if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
		steer -= 1.0
	if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
		steer += 1.0
	if throttle > 0.0:
		_drive_speed = move_toward(_drive_speed, DRIVE_MAX_FWD,
			DRIVE_ACCEL * upset * delta)
	elif throttle < 0.0:
		if _drive_speed > 60.0:
			_drive_speed = move_toward(_drive_speed, 0.0, DRIVE_BRAKE * delta)
		else:
			_drive_speed = move_toward(_drive_speed, -DRIVE_MAX_REV,
				DRIVE_REVERSE_ACCEL * upset * delta)
	else:
		_drive_speed = move_toward(_drive_speed, 0.0, DRIVE_DRAG * delta)
	var spd := Vector2.RIGHT.rotated(rotation) * _drive_speed + _knock
	if absf(_drive_speed) > 5.0:
		var grip := clampf(spd.length() / 400.0, 0.0, 1.0)
		grip *= 1.0 - clampf(spd.length() / DRIVE_MAX_FWD, 0.0, 1.0) * 0.45
		var dir_sign := 1.0 if _drive_speed >= 0.0 else -1.0
		rotation += steer * DRIVE_TURN_RATE * grip * dir_sign * upset * delta
	var fwd := Vector2.RIGHT.rotated(rotation)
	var pre_vel := fwd * _drive_speed + _knock
	velocity = pre_vel
	move_and_slide()
	var cvel := fwd * _drive_speed + _knock
	if cvel.length() > PLAYER_HIT_MIN_SPEED:
		for i in range(get_slide_collision_count()):
			var sc := get_slide_collision(i)
			var cc := sc.get_collider()
			if cc != null and cc != driver and (cc as Node).has_method("apply_car_hit"):
				(cc as Node).call("apply_car_hit", global_position, cvel)
	if get_slide_collision_count() > 0:
		var frame := Engine.get_physics_frames()
		for i in range(get_slide_collision_count()):
			var sc2 := get_slide_collision(i)
			var cc2 := sc2.get_collider()
			if cc2 == null or cc2 == driver:
				continue
			if (cc2 as Node).is_in_group("traffic_cars") \
					and (cc2 as Node).has_method("get_crash_velocity") \
					and (cc2 as Node).has_method("receive_crash_impulse"):
				if _impulse_frame == frame:
					continue
				_impulse_frame = frame
				var other_vel: Vector2 = (cc2 as Node).call("get_crash_velocity")
				var n: Vector2 = sc2.get_normal()
				if n.length() < 0.5:
					n = pre_vel - other_vel
				if n.length() < 1.0:
					continue
				n = n.normalized()
				var closing := (pre_vel - other_vel).dot(n)
				if absf(closing) < CRASH_MIN_SPEED:
					# Light rub: scrub a little of the into-object part,
					# keep sliding instead of wrecking.
					var into := n.dot(pre_vel)
					if into < 0.0:
						pre_vel -= n * into * 0.5
					continue
				var pair := _resolve_pair(pre_vel, other_vel, n,
					sc2.get_position())
				var impulse2: Vector2 = (pair[0] as Vector2) - pre_vel
				pre_vel = pair[0]
				_spin_kick(sc2.get_position(), impulse2)
				_crash_t = maxf(_crash_t, CRASH_RECOVER)
				_shake_for(absf(closing))
				_crash_fx(sc2.get_position(), absf(closing))
				_register_impact(sc2.get_position(), absf(closing), cc2)
				(cc2 as Node).call("receive_crash_impulse",
					pair[1], sc2.get_position(), absf(closing), self)
			elif not (cc2 as Node).is_in_group("traffic_cars"):
				# Wall / building / prop: reflect into-wall part, keep the
				# tangential slide so the car glances instead of sticking.
				var n2: Vector2 = sc2.get_normal()
				if n2.length() < 0.5:
					continue
				n2 = n2.normalized()
				var into2 := n2.dot(pre_vel)
				if into2 < -CRASH_MIN_SPEED:
					pre_vel -= n2 * into2 * (1.0 + CRASH_RESTITUTION)
					pre_vel *= 0.92
					_crash_t = maxf(_crash_t, CRASH_RECOVER)
					_shake_for(absf(into2) * 0.6)
					_spin_kick(sc2.get_position(), n2 * -into2 * 0.4)
					_crash_fx(sc2.get_position(), absf(into2))
					_register_impact(sc2.get_position(), absf(into2), cc2)
				elif into2 < 0.0:
					pre_vel -= n2 * into2 * 0.7
		# Write the post-resolve velocity back, split so throttle stays
		# meaningful: forward part into _drive_speed, rest into slide.
		var fwd2 := Vector2.RIGHT.rotated(rotation)
		var f := clampf(fwd2.dot(pre_vel), -DRIVE_MAX_REV, DRIVE_MAX_FWD)
		_drive_speed = f
		_knock = pre_vel - fwd2 * f
		if _knock.length() > 2200.0:
			_knock = _knock.normalized() * 3960.0
		if absf(_drive_speed) < 30.0 and _knock.length() < 30.0:
			_drive_speed = 0.0
			_knock = Vector2.ZERO
	_tick_skids_driven(steer)
	global_position = CityLayout.clamp_to_island(global_position, CityLayout.ISLAND_MARGIN)


func _half_extents() -> Vector2:
	# Half-size of the 2D hitbox (length along X, width along Y).
	var sc := 1.0
	if CAR_TEX != null:
		var w := CAR_TEX.get_size().x
		if w > 1.0:
			sc = TARGET_LENGTH / w
	if CAR_TEX != null:
		return CAR_TEX.get_size() * sc * HITBOX_SHRINK * 0.5
	return Vector2(TARGET_LENGTH * HITBOX_SHRINK.x * 0.5, 100.0)


func _pose_at(s_val: float) -> Array:
	# Rail pose (pos + travel tangent) at arc distance s_val. Pure: no
	# state change except the _seg cache. Shared by teleport placement
	# and the physics step so both agree on the rails.
	if _pts.size() < 2 or _total <= 0.0:
		return [global_position, Vector2.RIGHT.rotated(rotation)]
	# Binary search: cum[_seg] <= s_val < cum[_seg + 1].
	var lo := 0
	var hi := _cum.size() - 2
	if hi < 0:
		return [global_position, Vector2.RIGHT]
	# Fast path: cached segment still contains s_val (common: small steps).
	if _seg >= 0 and _seg <= hi and _cum[_seg] <= s_val and s_val < _cum[_seg + 1]:
		pass
	else:
		while lo <= hi:
			var mid := (lo + hi) >> 1
			if _cum[mid] <= s_val and s_val < _cum[mid + 1]:
				_seg = mid
				break
			elif s_val < _cum[mid]:
				hi = mid - 1
			else:
				lo = mid + 1
		if lo > hi:
			_seg = clampi(lo, 0, _cum.size() - 2)
	var a := _pts[_seg]
	var b := _pts[_seg + 1]
	var seg_len := _cum[_seg + 1] - _cum[_seg]
	var t := 0.0
	if seg_len > 0.001:
		t = clampf((s_val - _cum[_seg]) / seg_len, 0.0, 1.0)
	var center := a.lerp(b, t)
	var tangent := (b - a).normalized()
	if tangent.length() < 0.5:
		tangent = Vector2.RIGHT
	# Right of forward travel (Y-down): facing east, south (+Y) is right.
	var right := Vector2(-tangent.y, tangent.x)
	var travel := (tangent * float(_dir)).normalized()
	return [center + right * _lane_offset, travel]


func _update_pose() -> void:
	# Teleport placement (spawn / relocate / wrap / turn): both ends out
	# of view or a junction snap, so set position directly instead of
	# sweeping the physics body across the map.
	var p := _pose_at(_s)
	global_position = p[0]
	rotation = (p[1] as Vector2).angle()


func _nearest_ahead() -> float:
	# Forward center-distance to the nearest traffic car ahead in this
	# car's local frame (travel heading = forward). INF when no car
	# overlaps laterally. Cars strictly behind are ignored.
	var parent := get_parent()
	if parent == null:
		return INF
	var fwd := Vector2.RIGHT.rotated(rotation)
	if fwd.length() < 0.5:
		return INF
	fwd = fwd.normalized()
	var side := Vector2(-fwd.y, fwd.x)
	var half := _half_extents()
	var lookahead := half.x * 2.0 + BUMPER_GAP + maxf(_cur_speed, _speed) * BRAKE_LOOKAHEAD + 200.0
	var lat_thresh := half.y * 2.0 + LATERAL_SLACK
	var best := INF
	for c in parent.get_children():
		if c == self or not (c is Node2D) or not (c as Node).is_in_group("traffic_cars"):
			continue
		var rel: Vector2 = (c as Node2D).global_position - global_position
		var f := rel.dot(fwd)
		if f < -half.x or f > lookahead:
			continue
		if absf(rel.dot(side)) > lat_thresh:
			continue
		best = minf(best, f)
	return best


func _gap_target_speed() -> float:
	# Brake-like target: full cruise when clear, linear ramp down through
	# the braking zone, zero at/below the bumper gap. The caller eases
	# _cur_speed toward this with ACCEL / BRAKE_DECEL, giving smooth
	# braking AND gentle re-acceleration when the gap reopens.
	var f := _nearest_ahead()
	if f == INF:
		return _speed
	var half := _half_extents()
	var desired_gap := half.x * 2.0 + BUMPER_GAP
	var clearance := f - desired_gap
	if clearance <= 0.0:
		return 0.0
	var brake_range := maxf(300.0, _cur_speed * BRAKE_LOOKAHEAD + 200.0)
	return _speed * clampf(clearance / brake_range, 0.0, 1.0)


func _pose_overlaps_car(pose: Array) -> bool:
	# Would `pose` (pos) overlap another car right now? Used to abort a
	# junction turn into an occupied spot.
	var parent := get_parent()
	if parent == null:
		return false
	var pos: Vector2 = pose[0]
	var half := _half_extents()
	var min_d := half.x * 2.0 + BUMPER_GAP * 0.5
	for c in parent.get_children():
		if c == self or not (c is Node2D) or not (c as Node).is_in_group("traffic_cars"):
			continue
		if pos.distance_to((c as Node2D).global_position) < min_d:
			return true
	return false
