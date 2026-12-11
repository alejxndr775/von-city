class_name TrafficCar
extends CharacterBody2D
## A single traffic car: follows a road center-line polyline at a fixed
## lateral lane offset, looping around the city.
##
## Visuals: two stacked Sprite2Ds sampling the car layers (nose +X, so
## rotation = travel direction) plus an ActorMirror3D twin under City3D so
## towers occlude the car and it casts/receives real sun shadows, exactly
## like the player (see actor_3d.gd). The 2D source is hidden by the twin;
## the 3D quads are the visible car. "Body" is the painted shell and the
## only layer traffic tints; it runs car_paint.gdshader, a lit paint
## material that keeps the alpha-scissor silhouette and shadows while adding
## a faint procedural cloud/sky reflection (the sky that would sit above the
## camera). "Lights" (glass, head/tail lamps, trim) keeps its authored
## colors on top, so a paint color can never darken the windows and lenses
## into a nearly black car. The layer can also be emissive so the lamps stay
## bright after dark (_brighten_lights), but that is temporarily disabled
## (LIGHTS_EMISSIVE).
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
## respawned / relocated cars come back pristine. Gunfire is far gentler:
## each shot asks receive_bullet_impact for a small permanent dimple at
## the contact UV, with no elastic squash and no crash-sized crush. A
## round whose path crosses the driver seat also incapacitates the AI
## driver: the car loses the throttle and the brakes but keeps its
## momentum, coasting down under drag until a collision or the end of its
## rail stops it (following traffic brakes behind it via the gap check).
##
## Crash particles: every hard contact spawns one world-space burst at the
## contact point via _crash_fx (see crash_fx.gd: additive sparks + hanging
## smoke + tumbling debris, counts scaled steeply by impact speed). The
## burst fires once per hit at the resolver — never inside
## receive_crash_impulse, which runs on both cars — and light rubs below
## CRASH_MIN_SPEED stay clean. The same hook plays the layered collision
## sound (see _play_impact / vehicle_audio.gd), panned at the contact and
## continuously scaled/crossfaded by closing speed. Car, masonry, metal-pole
## and wooden-pole contacts use different material responses.
##
## Screenshake: the driver feels the full hit; the owner of a parked car
## feels a slight thump that fades with distance (see _shake_for).

const CAR_BODY_TEX: Texture2D = preload("res://assets/vehicles/car_body.svg")
const CAR_LIGHTS_TEX: Texture2D = preload("res://assets/vehicles/car_lights.svg")
## Paint shader for the Body layer: brighter tinted paint plus a faint
## procedural cloud/sky reflection (see car_paint.gdshader). Only the Body
## uses it; the untinted Lights layer keeps the generic flat material.
const CAR_PAINT_SHADER: Shader = preload("res://car_paint.gdshader")
## Brightness lift on top of the traffic tint. The batched parked cars (City3D
## `_parked_body_mat`) keep the shader's own 1.05 default; the moving fleet is
## seen against the darker travel lanes and their shadow/contact edges, so it
## reads a shade darker than a parked row on the same street. This lift brings
## a real car up to the parked cars' brightness. Retune it together with the
## parked batch (and `parked_car.gd`'s dynamic copies) rather than per car.
const PAINT_LIFT := 1.14
## Emissive "Lights" layer: temporarily disabled. Flip to true to make the
## lamp lenses stay at their authored brightness after dark (see
## _brighten_lights).
const LIGHTS_EMISSIVE := false
const ActorMirror := preload("res://actor_3d.gd")

## Target world length of the car body (px). Scale is derived from the
## imported texture size so the result is independent of svg/scale.
## 593.75 = 475 * 1.25 (1.25x bigger again).
const TARGET_LENGTH := 593.75
## Hitbox shrink vs. the visible sprite (forgiving edges).
const HITBOX_SHRINK := Vector2(0.86, 0.78)
## Car-to-car gap keeping: clear asphalt kept between stopped bumpers plus a
## lookahead per speed. The 2D hitbox is shrunk (HITBOX_SHRINK), so the
## resting spacing is measured off the *visible* body length; spacing off the
## hitbox alone left queued bumpers ~17 px apart (nose-to-tail). Half a car
## of clearance reads as a proper queue. Braking eases off like brakes
## (strong decel toward a gap-based target speed) and re-acceleration ramps
## back up gently instead of snapping.
const STOP_CLEARANCE := TARGET_LENGTH * 0.5 # clear bumper-to-bumper gap
const BRAKE_LOOKAHEAD := 0.6 # seconds of travel treated as stop distance
const LATERAL_SLACK := 30.0 # extra side margin before cars count as overlapping
## Split-road seam switch: minimum centre gap before the target pose counts
## as occupied. Deliberately smaller than the queue spacing — a car already
## rolling onto the linked piece must not block the seam merge.
const SEAM_CLEARANCE := 50.0
const ACCEL := 2430.0 # px/s^2 gentle re-acceleration toward cruise (900 * 2.7)
const BRAKE_DECEL := 11340.0 # px/s^2 firm but smooth braking (2800 * 4.05; 1.5x speed = 2.25x decel so the stop distance still fits the junction yield bands)
## Player impact: keep rolling through a pedestrian hit instead of
## stopping dead. Fraction of speed retained per blocked frame (the
## player is flung clear, so the way reopens and ACCEL recovers).
const PLAYER_HIT_KEEP := 0.65
## Below this travel speed a car just nudges the player (no fling call).
const PLAYER_HIT_MIN_SPEED := 120.0
## Pedestrian impact: walkers have no physics body, so the overlap scan below
## calls their apply_car_hit directly. The car keeps rolling with a shallow
## bumper-drag dip (pedestrians are flung clear, not run through as a wall).
const PED_HIT_KEEP := 0.90
const PED_SCAN_DIST := 900.0 # px: quick reject before the oriented-box test
## Entering: hug the SIDE of a slow car and press F. Front/back don't count.
const ENTER_SIDE_REACH := 170.0 # px beyond the side edge the player can stand
const ENTER_END_MARGIN := 130.0 # px beyond the bumpers still counted as alongside
const ENTER_SIDE_INSET := 60.0 # how far inside the body still counts as hugging
const ENTER_STAND_OFFSET := 95.0 # auto-run stand point outside the nearest side
const MAX_ENTER_SPEED := 1026.0 # cars faster than this can't be entered (380 * 2.7)
## Player driving tuning. Throttle/brake act along the nose, while the body
## carries a world-space velocity plus a separate steering yaw rate, so the
## car turns its nose first and the tires then pull the velocity around to
## match. Asking for more yaw than the tires can hold makes it drift and
## (at speed, on full lock) spin out.
const DRIVE_ACCEL := 4050.0 # (1500 * 2.7)
const DRIVE_BRAKE := 7560.0 # (2800 * 2.7)
const DRIVE_REVERSE_ACCEL := 2430.0 # (900 * 2.7)
const DRIVE_MAX_FWD := 5130.0 # (1900 * 2.7)
const DRIVE_MAX_REV := 1755.0 # (650 * 2.7)
const DRIVE_DRAG := 2970.0 # (1100 * 2.7)
const DRIVE_TURN_RATE := 2.6 # rad/s at full steer once the yaw rate spools up
## Steering velocity: input feeds a yaw rate with inertia instead of snapping
## the heading. It builds into a turn and coasts down when the wheel is
## released, so the nose can keep rotating after the driver stops steering.
const DRIVE_STEER_ACCEL := 14.0 # rad/s^2 toward the steer target
const DRIVE_STEER_DECEL := 9.0 # rad/s^2 back toward zero when releasing
## Self-aligning torque: the tires steer the nose back toward the direction
## of travel, which is what lets a drift recover instead of staying sideways.
## It fades with grip and is disabled once the car is genuinely travelling
## backwards relative to its nose, so a spin can complete.
const DRIVE_SELF_ALIGN := 1.4 # rad/s of yaw per rad of slip angle
const DRIVE_SELF_ALIGN_MAX := 1.2
const DRIVE_SELF_ALIGN_DEADBAND := 100.0 # px/s of forward speed needed
## Tire grip: the lateral force available to pull the velocity around to the
## nose, in px/s^2. Normal cornering stays under it; a locked turn at speed
## asks for more than the tires have, so lateral slip builds. Grip fades with
## the slip angle and is at its weakest during crash recovery.
const DRIVE_TIRE_GRIP := 4000.0 # px/s^2 max lateral scrub
const DRIVE_GRIP_BREAK_ANGLE := 0.25 # rad of slip where grip starts to fade
const DRIVE_GRIP_LOSS_ANGLE := 1.2 # rad of slip where grip bottoms out
const DRIVE_GRIP_MIN := 0.12 # fraction of grip left at full slide
const DRIVE_GRIP_CRASH_MULT := 0.45 # grip while recovering from a hit
## Steering grip ramps in quickly with speed so low-speed turns answer
## immediately, and only sheds a little at top speed so lock still bites.
const DRIVE_STEER_GRIP_SPEED := 240.0 # px/s for full steering grip
const DRIVE_STEER_TOP_FALLOFF := 0.30 # grip lost at DRIVE_MAX_FWD
## Skidmarks: rear-tire trails while drifting or cornering hard (see
## skid_marks.gd). Slip is the velocity component across the heading (the
## tire model gives driven cars a real lateral slide); hard cornering is
## full-ish lock at speed even before the slide crosses SLIP_MIN.
## The three trigger gates (MIN_SPEED, SLIP_MIN, hard-turn SPEED + YAW)
## are 2.25x their original values so marks fire noticeably less often;
## scale them together to retune how rarely cars leave rubber.
const SKID_MIN_SPEED := 2025.0 # total speed below this never marks (900 * 2.25)
const SKID_SLIP_MIN := 585.0 # lateral px/s that counts as drifting (260 * 2.25)
const SKID_YAW_MIN := 2.025 # rad/s of steering that counts as turning hard (0.9 * 2.25)
const SKID_HARD_TURN_SPEED := 3037.5 # fwd px/s needed for a hard-turn mark (1350 * 2.25)
const SKID_SLIP_SCALE := 1050.0 # lateral px/s above MIN for full darkness
## Crash physics: equal-mass momentum exchange with restitution.
## A hard contact no longer dead-stops the hitter and leaves the victim
## frozen. Instead both cars keep sliding: the normal components of the
## two velocities are mixed (elastic with RESTITUTION), tangential parts
## are kept, then friction bleeds the slide off. AI cars derail into a
## short free slide so a T-bone shoves them sideways; driven / parked
## cars keep a lateral slide velocity on top of arcade throttle.
const CRASH_MIN_SPEED := 180.0 # px/s closing speed that counts as a crash
## Streetlights flatten when a car hits one at or above this speed. Normal
## traffic cruises well above it; a slow nudge still reads as an ordinary
## wall/prop hit. See prop.gd knock_over / city_3d.gd fallen lamps.
const PROP_KNOCK_SPEED := 1400.0
const CRASH_RECOVER := 0.55 # brief throttle/steer upset after a hard hit
const CLAIMANT_SHAKE_RADIUS := 3000.0 # owner's parked car felt within this (px)
const CRASH_RESTITUTION := 0.28 # bounciness kept along the contact normal
const CRASH_SPIN := 1.4 # spin kick scale (rad/s per px/s of off-center hit)
const SLIDE_FRICTION := 1485.0 # px/s^2 linear bleed of crash slide velocity (1100 * 2.7 * 0.5)
const SLIDE_FRICTION_RAIL := 1890.0 # same, for derailed AI cars (1400 * 2.7 * 0.5)
const SPIN_DECAY := 5.0 # exponential decay of crash spin
const DERAIL_TIME := 2.2 # max seconds an AI car slides free before re-rail
const DERAIL_MIN_SLIDE := 120.0 # re-rail once free speed drops below this
const MERGE_RATE := 260.0 # px/s the lane offset eases back after a crash
const REALIGN_RATE := 3.2 # rad/s ease of heading back to rail travel
## Junction turns keep the car exactly where it is (no teleport) and then
## sweep it into the new road's lane while pivoting, so a turn reads as one
## continuous arc instead of "gone here, appeared over there". The
## switch_route sweep below is still used for split-road seams (route links);
## real junction turns use the slower Bezier arc state instead.
const TURN_MERGE_RATE := 1600.0 # px/s lateral sweep from the box into the lane
const TURN_ALIGN_RATE := 6.0 # rad/s pivot toward the new road while sweeping
const MAX_OFFROAD := 3000.0 # clamp absorbed lateral offset (no snap, no runaway)
## Junction turns: traffic rolls the left/right/straight choice on approach
## and calls begin_turn_arc at the junction entry. The car then follows a
## quadratic Bezier from its current pose to the new lane at a slow,
## constant speed, heading always tangent to the path. This replaces the old
## full-speed rail switch, which slid the body sideways while it pivoted.
## If the next step is blocked the car stops and waits; a blocked arc is
## abandoned after the timeout so traffic never deadlocks.
const TURN_ARC_SAMPLES := 24
const TURN_BLOCK_TIMEOUT := 6.0
## Crosswalk yield on a turn arc: walkers have no physics body, so test_move
## cannot see them. Hold the arc when a walker in the crossing feed is within
## the car's nose plus this clearance of the arc's next pose (see
## traffic.pedestrian_crossing_near). Waiting out a walker does not arm the
## turn-block timeout, so a slow crossing never aborts the turn.
const PED_CROSS_CLEAR := 160.0
## Evasive swerving: a prediction pass checks every other car's current
## trajectory (linear heading + velocity) against this car's body. A hit
## predicted inside the horizon is normally only swerved when the forward
## gap keeper's braking cannot clear it; threats from the player's ride use
## a longer look-ahead and always swerve unless they are simply a car ahead
## travelling the same way, because the player can close much faster and
## will not brake for us. The AI picks a clear escape offset anywhere in the
## drivable side of the road and hands the car over to the *driven-car
## physics* (the same steering-velocity + tire-grip model the player uses),
## steering toward that line with a pure pursuit controller. This is a
## genuine swerve: the nose turns first, the tires build lateral grip, and a
## hard one can slide. The escape line is held while the threat persists and
## for SWERVE_HOLD seconds after it clears; the car then steers back to
## _base_lane and re-rails only once it is back on the line and aligned (no
## lateral teleport). The drivable band comes from traffic.swerve_bounds, so
## a swerve can never cross the centre line or a raised median. Armed only
## while the AI is on its rails (not in a turn arc, crash slide or
## post-crash merge).
const SWERVE_HORIZON := 0.85 # s of path prediction used to validate an escape line
const SWERVE_DETECT_HORIZON := 1.25 # s of look-ahead used against the player's car
const SWERVE_SCAN_PAD := 1800.0 # px of range beyond one horizon of closing travel
const SWERVE_MARGIN := 55.0 # px clearance demanded around both bodies
const SWERVE_MIN_SPEED := 500.0 # px/s: a crawling car brakes instead of swerving
const SWERVE_BRAKE_FRACTION := 0.4 # share of BRAKE_DECEL that still counts as avoidable
const SWERVE_HOLD := 1.4 # s held on the escape line after the threat clears
const SWERVE_COOLDOWN := 1.2 # s before another escape decision (after re-railing)
const SWERVE_REPICK := 0.45 # s before a blocked escape line may pick a new one
const SWERVE_FALLBACK_T := 1.0 # s: imminent hit takes the clearest line even if it does not fully clear
const SWERVE_SETTLED := 170.0 # px: car must be this close to its own lane to arm
const SWERVE_MIN_SHIFT := 50.0 # px: smallest useful escape-line move
const SWERVE_TICK := 0.1 # s between prediction scans (staggered per car)
const SWERVE_AWAY_BIAS := 55.0 # px-equivalent score bonus for the side away from the threat
const SWERVE_NO_JUNCTION_DIST := 1500.0 # px: no new swerve this close to a junction box
const SWERVE_STEER_GAIN := 3.2 # rad of steer input per rad of pursuit error
const SWERVE_STEER_MAX := 1.0 # steer-input cap (the grip model still limits yaw)
const SWERVE_BOUND_GAIN := 0.004 # rad of steer per px outside the drivable band
const SWERVE_LOOKAHEAD_TIME := 0.30 # pure-pursuit preview, seconds of travel
const SWERVE_LOOKAHEAD_MIN := 700.0 # px
const SWERVE_LOOKAHEAD_MAX := 1500.0 # px
const SWERVE_THROTTLE_GAIN := 300.0 # px/s of speed error per unit of throttle
const SWERVE_ESCAPE_SPEED_SCALE := 0.6 # keep at least this much cruise while dodging
const SWERVE_MANEUVER_TIME := 0.5 # s for the predicted lateral move (clearance test)
const SWERVE_RAIL_TOL := 26.0 # px from _base_lane that can hand back to rails
const SWERVE_ALIGN_TOL := 0.09 # rad of heading error that can hand back to rails
const SWERVE_MAX_TIME := 5.0 # s: safety valve, re-rail even if the line is blocked
## T-bone escape: when the predicted conflict is a car crossing into this
## car's flank (headings roughly perpendicular), a lateral swerve cannot
## clear a hit that is aimed across the body — moving forward along the
## rails can. The threatened car briefly accelerates out of the crossing
## instead of swerving. A whole-fleet clearance test over the faster rail
## path must prove the burst actually clears the hit; otherwise the normal
## swerve decision runs. The burst is only reachable on the plain rail
## state (not turn arcs, crash slides or a shot driver), and the gap keeper
## still caps it so the car never rams a vehicle ahead.
const TBONE_PERP_DOT := 0.5 # |fwd·other_fwd| below this counts as a crossing conflict
const TBONE_BOOST_SPEED_SCALE := 1.4 # cruise multiplier for the escape burst
const TBONE_BOOST_ACCEL := 5400.0 # px/s^2: leaves the crossing harder than ACCEL
const TBONE_BOOST_TIME := 0.8 # s the burst is held after the last prediction
const TBONE_CLEAR_GAIN := 20.0 # px of clearance the boost must add over coasting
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
const DEFORM_SPEED_REF := 5130.0 # speed (px/s) at full deformation scale (= DRIVE_MAX_FWD)
const DEFORM_SPEED_MIN := 0.35 # deformation scale at standstill (parked hits still dent)
const DEFORM_SPEED_MAX := 1.6 # deformation scale at top speed
## Bullet impacts (see receive_bullet_impact): one shot leaves a tiny
## permanent dimple, far gentler than a crash dent and with no elastic
## squash. Repeated fire on the same panel slowly deepens it.
const BULLET_DENT_RADIUS_UV := 0.06 # gaussian dent radius, fraction of body length
const BULLET_DENT_DEPTH := 4.0 # mesh px of crush per shot at strength 1
const BULLET_DENT_DAMAGE := 0.004 # fallback permanent damage when no mesh yet
## Driver seat hit zone (see receive_bullet_impact / _shot_could_hit_driver):
## a shot whose path crosses this area incapacitates the driver, and the
## traffic car rolls on with no throttle or brakes (see _driver_down). The
## seat is expressed in car art UV (0..1, nose = +X): the sprite faces right
## and the left-hand-drive seat sits at the front-side window on the upper
## (left) half of the art.
const DRIVER_SEAT_UV := Vector2(0.61, 0.30) # seat centre, fraction of body size
const DRIVER_ZONE_HALF_UV := Vector2(0.10, 0.16) # hit zone half-extents, fraction of body size
const CityLayout := preload("res://city.gd")
const CrashBurst := preload("res://crash_fx.gd")
const SkidLayer := preload("res://skid_marks.gd")
const VehicleAudio := preload("res://vehicle_audio.gd")

var driver: Node2D = null # player ref while player is inside, else null
var claimed := false # set on first enter: traffic AI never reclaims this car
var claimant: Node2D = null # player who claimed the car (kept after exit)
var _drive_speed := 0.0 # signed forward speed while driven (px/s)
## Last clamped player pedal value (-1..1). Player audio reads this instead of
## duplicating keyboard/touch input, so recorded engine RPM responds to load too.
var drive_throttle := 0.0
var _steer_vel := 0.0 # steering yaw rate while driven (rad/s, spools in/out)
var _driver_down := false # shot through the seat: AI car coasts down under drag
## Carjack struggle hold: while the player wrestles an NPC driver through the
## door (see player.gd start_carjack / carjack_minigame.gd), the AI holds the
## car still instead of driving off mid-struggle. Visual only for the AI rail
## state; claimed/driven cars never set this.
var carjack_held := false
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
var _speed := 2970.0 # cruise speed (target when road ahead is clear) (1100 * 2.7)
var _cur_speed := 0.0 # actual speed: eased toward cruise / gap target
var _dir := 1
var _lane_offset := 0.0 # current lateral offset (absorbs crash displacement)
var _base_lane := 0.0 # traffic lane offset: _lane_offset eases back to this
var _turn_merge := false # true while sweeping from a junction box into lane
var _turn_plan: Dictionary = {} # junction choice rolled by traffic on approach
var _turn_active := false # following a Bezier turn arc (see begin_turn_arc)
var _turn_bez := PackedVector2Array() # [start, control, end]
var _turn_samples := PackedFloat32Array() # cumulative length per arc sample
var _turn_len := 0.0
var _turn_dist := 0.0
var _turn_speed := 650.0
var _turn_new_pts := PackedVector2Array()
var _turn_new_idx := -1
var _turn_new_s := 0.0
var _turn_new_dir := 1
var _turn_new_lane := 0.0
var _turn_new_oneway := false
var _turn_new_onedir := 1
var _turn_block_t := 0.0
var _turn_timeout := TURN_BLOCK_TIMEOUT
# Evasive swerve state (see SWERVE_*): the drivable band/escape offset
# currently targeted, how long it is still held, the cooldown/scan clocks
# and the cached road lanes/bounds for (_lane_centers_route, _lane_centers_dir).
# _swerve_phys means the car has left the rails and is running the genuine
# driven-car physics until it can re-rail on its own line.
var _swerve_on := false
var _swerve_phys := false
var _swerve_offset := 0.0
var _swerve_hold := 0.0
var _swerve_cool := 0.0
var _swerve_tick := 0.0
var _swerve_time := 0.0
# Seconds of T-bone escape acceleration left (see TBONE_*). Refreshed by
# every prediction that still reads a crossing conflict this car can clear
# by moving forward; decays on its own once the threat is past.
var _tbone_boost := 0.0
var _lane_centers := PackedFloat32Array()
var _lane_bounds := Vector2.ZERO
var _lane_centers_route := -1
var _lane_centers_dir := 0
# Road-network state: index into traffic's route list + px to travel
# before the next junction decision may trigger (stops clustered
# crossings from deciding twice for one intersection).
var _route_idx := -1
var _cooldown_px := 0.0
# Route direction rules: one-way roads never spawn or U-turn oncoming AI.
var _oneway := false
var _oneway_dir := 1

var _sprite: Sprite2D = null
var _lights: Sprite2D = null
var _twin: Node3D = null
## Current traffic tint. Kept so the paint material can be installed (and
## later repainted) without reading back the 2D sprite's modulate.
var _tint := Color.WHITE
## Body's custom paint material (null until the twin's quad exists).
var _paint: ShaderMaterial = null
var _seg := 0
# Impact deformation state: _base_scale is the pristine sprite scale from
# _ready, _squash the decaying elastic squash (local axes, + = stretch),
# _damage the 0..1 permanent total mirrored from the twin's dent mesh.
var _base_scale := Vector2.ONE
var _squash := Vector2.ZERO
var _damage := 0.0
var _deform_init := false
var _lights_bright := false
## Night headlights: genuine light sources (no fake sprites).
## Two SpotLight3Ds per car (left/right lamps) as children of the 3D twin,
## so they inherit car position/heading automatically; brightness follows
## City3D daylight (on at night, off by day).
const HL_SPOT_ENERGY := 400.0
const HL_SPOT_RANGE := 3600.0
const HL_SPOT_ANGLE := 26.0
const HL_SPOT_HEIGHT := 130.0
const HL_SPOT_PITCH := -22.0
const HL_LATERAL := 85.0
const HL_FADE_LO := 0.15 # daylight below this = full headlights
const HL_FADE_HI := 0.32 # daylight above this = headlights off
## Energy ramp (fraction of full energy per second) so a traffic-budget
## hand-off or a car entering/leaving the range fades instead of snapping.
const HL_ENERGY_FADE := 10.0
var _hl_hold: Node3D = null
var _hl_spots: Array = []
var _hl_energy := 0.0
var _hl_pushed_energy := -1.0 # last energy written to the spots (see _update_headlights)
var _hl_city: Node = null # cached City3D for the day factor
var _hl_level_t := 0.0
var _hl_level_factor := 0.0
## Traffic-level light budget: only the nearest cars get real SpotLights
## (see traffic.gd HEADLIGHT_BUDGET). Far cars keep the flag false and
## stay dark. Same on-screen result — beyond the budget distance the lamps
## are sub-pixel — but the forward renderer shades a handful of lights
## instead of ~56. Defaults to true so headless tests still light up.
var hl_priority := true
## Pass-by whoosh: a one-shot air-rush AudioStreamPlayer2D riding on each
## AI car. It starts a full swell ahead of the car sweeping past the
## player (closest approach predicted from relative velocity), so the rush
## is already audible while the car is still off-screen — you hear it
## coming, and its loudest point lands on the pass.
const WHOOSH_MIN_REL_SPEED := 520.0 # px/s of closing motion needed
const WHOOSH_MIN_CAR_SPEED := 400.0 # the car itself must be moving (not parked)
const WHOOSH_MAX_DIST := 5200.0 # no triggers beyond this range (px)
const WHOOSH_MAX_MISS := 1300.0 # predicted miss distance that still whooshes
const WHOOSH_COOLDOWN := 2.5 # seconds before this car can whoosh again
const WHOOSH_VOLUME_SMOOTH := 16.0 # fade-in rate (1/s) for mid-sample starts
## Manual Doppler: 2D audio has no built-in doppler, so the whoosh's
## playback rate follows the radial closing speed while it plays. The
## "speed of sound" is in world px/s and tuned for arcade car speeds.
const WHOOSH_SOUND_SPEED := 9000.0
const WHOOSH_DOPPLER_SMOOTH := 9.0
const WHOOSH_DOPPLER_MIN := 0.68
const WHOOSH_DOPPLER_MAX := 1.45
var _whoosh: AudioStreamPlayer2D = null
var _whoosh_cd := 0.0
var _whoosh_base_pitch := 1.0 # speed-derived base rate set on trigger
var _whoosh_pitch := 1.0 # smoothed base * doppler factor
var _whoosh_vol := -80.0 # smoothed base gain while the rush plays
var _whoosh_vol_target := -80.0
## Crash impacts: a small pool of one-shot players so a pile-up (or a second
## hit while debris still falls) layers instead of cutting the previous hit.
## A trigger uses up to two voices to equal-power crossfade adjacent severity
## layers, so six voices preserve three uninterrupted blended collisions.
## _crash_fx is the single resolver hook, covering AI and driven cars alike.
const IMPACT_VOICES := 6
const IMPACT_MAX_DIST := 9000.0 # no triggers beyond this range (px)
const IMPACT_REF_SPEED := 6000.0 # closing speed that maps to the heaviest layer
const IMPACT_MIN_DB := -18.0 # threshold bump: deliberately much quieter
const IMPACT_MAX_DB := -2 # flat-out head-on
## Global loudness trim on every crash voice. +5.8 dB is ~1.95x amplitude
## (1.3x on top of the old +3.5 dB trim); it is a flat offset so the min/max
## staging and the material gains stay intact.
const IMPACT_GAIN_DB := 15
## Equal sample peaks are not equal perceived loudness. A resonant sign/post
## ring cuts through much more than a broadband car crunch, so material gain
## staging keeps every secondary impact below a full car-to-car collision.
const IMPACT_MASONRY_DB := -3.0
const IMPACT_POLE_DB := -8.0
const IMPACT_WOOD_DB := -4.5
const IMPACT_COOLDOWN := 0.3 # per-car, stops wall-grinding machine-gun hits
const IMPACT_PITCH_JITTER := 0.035 # variants already differ; keep this subtle
var _impacts: Array[AudioStreamPlayer2D] = []
var _impact_next := 0
var _impact_cd := 0.0
var _last_impact_variant := -1
var _player_ref: Node2D = null # cached Player for whoosh + headlights
var _half_cached := Vector2.ZERO # lazily computed _half_extents result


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
	_sprite.texture = CAR_BODY_TEX
	var sc := 1.0
	if CAR_BODY_TEX != null:
		var w := CAR_BODY_TEX.get_size().x
		if w > 1.0:
			sc = TARGET_LENGTH / w
			_sprite.scale = Vector2(sc, sc)
	add_child(_sprite)
	# Untinted detail layer above the paint: glass, lamps, bumper trim and
	# badge keep the colors they were authored with. Same canvas as the
	# body, so the quads line up; z_index lifts the 3D twin as well.
	_lights = Sprite2D.new()
	_lights.name = "Lights"
	_lights.texture = CAR_LIGHTS_TEX
	_lights.scale = _sprite.scale
	_lights.z_index = 1
	# The detail layer is not a silhouette: its glass/lamp holes would trace
	# their own busy inner rims on top of the body's. Only the painted body
	# carries the stylized edge light. It also casts no shadow: it is the same
	# footprint as the painted body, which already casts the car's shadow, so
	# sending it to the shadow pass again only doubled the car's caster work.
	_lights.set_meta("no_edge_light", true)
	_lights.set_meta("no_cast_shadow", true)
	add_child(_lights)
	# 2D hitbox: rect ~ the visible body, rotates with the car.
	var col := CollisionShape2D.new()
	col.name = "Collision"
	var rect := RectangleShape2D.new()
	if CAR_BODY_TEX != null:
		var world := CAR_BODY_TEX.get_size() * sc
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
	_install_paint()
	_match_parked_light_filter()
	_install_deform()
	_brighten_lights()
	_build_headlights()
	_build_whoosh()
	_build_impact_audio()


func _match_parked_light_filter() -> void:
	# The batched parked cars' lamp/glass material (`City3D._parked_lights_mat`)
	# samples its texture with mipmaps, while ActorMirror3D builds every actor
	# layer with plain linear filtering. At the drive zoom the real car's fine
	# glass highlights then alias away into the dark end of the glass gradient,
	# so a moving car's windows read darker than a parked one's. Give the car's
	# Lights layer the same filter as the parked batch so the two match.
	if _twin == null or not is_instance_valid(_twin):
		return
	var hold := _twin.get_node_or_null("Lights")
	if hold == null:
		return
	for mi in hold.get_children():
		if mi is MeshInstance3D:
			var m := (mi as MeshInstance3D).material_override
			if m is BaseMaterial3D:
				(m as BaseMaterial3D).texture_filter = \
					BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
			break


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
		# Feed the stylized actor rim: nearby sprites pick these up as local
		# emitters while the lamps are on (see ActorMirror3D._pick_rim_lights).
		spot.add_to_group(ActorMirror.RIM_LIGHT_GROUP)
		spot.set_meta("rim_ref_energy", HL_SPOT_ENERGY)
		spot.position = Vector3(nose_x, HL_SPOT_HEIGHT, side * HL_LATERAL)
		spot.rotation_degrees = Vector3(HL_SPOT_PITCH, -90.0, 0.0)
		hold.add_child(spot)
		_hl_spots.append(spot)
	hold.visible = false


func _headlight_level() -> float:
	# 0 = full day (off), 1 = deep night (full on), smooth ramp between.
	# The City3D lookup is cached: resolving it with get_parent()/has_method()
	# per car per frame was pure overhead for a value that changes with the
	# 20-minute day cycle.
	var daylight := 1.0
	if _hl_city == null or not is_instance_valid(_hl_city):
		_hl_city = null
		if _twin != null and is_instance_valid(_twin):
			var par := _twin.get_parent()
			if par != null and par.has_method("get_daylight"):
				_hl_city = par
		if _hl_city == null and get_tree() != null \
				and get_tree().current_scene != null:
			var root := get_tree().current_scene
			var alt := root.get_node_or_null("City3D")
			if alt != null and alt.has_method("get_daylight"):
				_hl_city = alt
	if _hl_city == null:
		return 0.0
	daylight = clampf(float(_hl_city.call("get_daylight")), 0.0, 1.0)
	if daylight >= HL_FADE_HI:
		return 0.0
	if daylight <= HL_FADE_LO:
		return 1.0
	return (HL_FADE_HI - daylight) / maxf(HL_FADE_HI - HL_FADE_LO, 0.001)


func _update_headlights(delta: float) -> void:
	if _hl_hold == null or not is_instance_valid(_hl_hold):
		return
	# Rebuild once if the twin was not ready on the first _ready frame.
	if _hl_spots.is_empty():
		_build_headlights()
		if _hl_hold == null:
			return
	# Sample the day factor at 4 Hz per car (staggered by _hl_level_t), not
	# every frame: it is a tree lookup + dynamic call for a slowly moving value.
	_hl_level_t -= delta
	if _hl_level_t <= 0.0:
		_hl_level_t = 0.25
		_hl_level_factor = _headlight_level()
	var f := _hl_level_factor
	# Genuine spots only: energy follows the night factor. Far cars skip
	# the real lights so distant shadowless spots never all burn at once.
	# The holder hides whenever energy is zero (day, or beyond the cutoff):
	# a zero-energy SpotLight still costs a forward-renderer light slot on
	# every shaded pixel, while a hidden one is culled for free. Same
	# pixels, fewer active lights.
	var target := HL_SPOT_ENERGY * f
	if f <= 0.02:
		target = 0.0
	elif not hl_priority:
		# Outside the traffic light budget (nearest N cars only): lamps
		# stay dark so the night light count stays flat. Same pixels —
		# beyond the budget the lamps are sub-pixel anyway.
		target = 0.0
	else:
		var cutoff := 7000.0
		var pp := _player_pos()
		if pp.x < 1e29 and global_position.distance_to(pp) > cutoff:
			target = 0.0
	# Ease toward the target instead of snapping: the traffic budget can
	# hand a slot from one car to another, and a hard cut at that boundary
	# or at the range cutoff strobes like a failing lamp while driving.
	_hl_energy = move_toward(_hl_energy, target,
		HL_SPOT_ENERGY * HL_ENERGY_FADE * maxf(delta, 0.0001))
	if _hl_energy < 1.0:
		_hl_energy = 0.0
	if _hl_hold.visible != (_hl_energy > 0.0):
		_hl_hold.visible = _hl_energy > 0.0
	# Only push when the eased energy actually moved: 2 SpotLight3D writes per
	# car per frame in full daylight were a no-op renderer update otherwise.
	if not is_equal_approx(_hl_energy, _hl_pushed_energy):
		_hl_pushed_energy = _hl_energy
		for s in _hl_spots:
			if s != null and is_instance_valid(s):
				(s as SpotLight3D).light_energy = _hl_energy


func _player_pos() -> Vector2:
	var p := _player_node()
	if p == null:
		return Vector2(1e30, 0.0)
	return p.global_position


func _player_node() -> Node2D:
	# Cached player lookup: headlights and whoosh both ask every frame.
	if _player_ref != null and is_instance_valid(_player_ref):
		return _player_ref
	_player_ref = null
	if get_tree() == null or get_tree().current_scene == null:
		return null
	var p := get_tree().current_scene.get_node_or_null("Player")
	if p is Node2D:
		_player_ref = p as Node2D
	return _player_ref


func _player_velocity() -> Vector2:
	# Player's true travel velocity. While riding, the body follows the
	# car and its own velocity is zero, so use the car's crash velocity.
	var p := _player_node()
	if p == null:
		return Vector2.ZERO
	var pc: Variant = p.get("current_car")
	if pc is Node2D and is_instance_valid(pc) \
			and (pc as Node).has_method("get_crash_velocity"):
		return pc.call("get_crash_velocity") as Vector2
	if p is CharacterBody2D:
		return (p as CharacterBody2D).velocity
	return Vector2.ZERO


func _build_whoosh() -> void:
	# Shared one-shot stream; each car owns a player so panning and
	# distance attenuation follow that car automatically.
	if _whoosh != null and is_instance_valid(_whoosh):
		return
	_whoosh = AudioStreamPlayer2D.new()
	_whoosh.name = "Whoosh"
	_whoosh.stream = VehicleAudio.whoosh_stream()
	_whoosh.bus = VehicleAudio.ensure_bus()
	_whoosh.max_distance = 6000.0
	_whoosh.attenuation = 0.8
	_whoosh.volume_db = -80.0
	_whoosh.pitch_scale = 1.0
	add_child(_whoosh)


func _tick_whoosh(delta: float) -> void:
	# Start the rush a whole swell ahead of the predicted closest
	# approach, so the air noise is audible while the car is still
	# off-screen (a warning that it is coming) and the loudest point of
	# the sample lines up with the pass. Uses relative velocity, so
	# parked or matching-speed cars stay silent while overtakes and
	# oncoming traffic whoosh.
	_whoosh_cd = maxf(0.0, _whoosh_cd - delta)
	if _whoosh == null:
		return
	var p := _player_node()
	if p == null:
		return
	var to_p := p.global_position - global_position
	var dist := to_p.length()
	var my_vel := get_crash_velocity()
	var rel := my_vel - _player_velocity()
	# Manual Doppler while the rush is audible: radial closing speed
	# raises the rate on approach and lowers it as the car draws away.
	# The volume also fades in over a few dozen ms after play(), which
	# keeps a seeked mid-sample start (already-close car) from clicking.
	if _whoosh.playing:
		var vr := 0.0
		if dist > 1.0:
			vr = rel.dot(to_p / dist)
		var dop := WHOOSH_SOUND_SPEED \
			/ maxf(WHOOSH_SOUND_SPEED - vr, WHOOSH_SOUND_SPEED * 0.2)
		dop = clampf(dop, WHOOSH_DOPPLER_MIN, WHOOSH_DOPPLER_MAX)
		var target := _whoosh_base_pitch * dop
		var wd := 1.0 - exp(-WHOOSH_DOPPLER_SMOOTH * delta)
		_whoosh_pitch = lerpf(_whoosh_pitch, target, wd)
		_whoosh.pitch_scale = _whoosh_pitch
		var wv := 1.0 - exp(-WHOOSH_VOLUME_SMOOTH * delta)
		_whoosh_vol = lerpf(_whoosh_vol, _whoosh_vol_target, wv)
		_whoosh.volume_db = _whoosh_vol
	if claimed or driver != null:
		_whoosh_vol_target = -80.0
		return # only pure AI traffic whooshes; the player's ride doesn't
	if dist > WHOOSH_MAX_DIST:
		return
	if my_vel.length() < WHOOSH_MIN_CAR_SPEED:
		return # parked / crawling: the player moving past it is not a pass-by
	var rel_speed := rel.length()
	if rel_speed < WHOOSH_MIN_REL_SPEED:
		return
	# Closest approach: to_p = player - self, rel = self_vel - player_vel.
	# Time of closest approach is to_p·rel / |rel|^2 (positive = ahead).
	var t := to_p.dot(rel) / maxf(rel.length_squared(), 1.0)
	var peak_t := VehicleAudio.whoosh_peak_time()
	if t < -0.05 or t > peak_t:
		return
	var miss := (to_p - rel * maxf(t, 0.0)).length()
	if miss > WHOOSH_MAX_MISS:
		return
	if _whoosh_cd > 0.0:
		return
	_whoosh_cd = WHOOSH_COOLDOWN
	var k := clampf(rel_speed / 2600.0, 0.0, 1.0)
	_whoosh_base_pitch = lerpf(0.92, 1.12, k)
	_whoosh_pitch = _whoosh_base_pitch
	_whoosh.pitch_scale = _whoosh_base_pitch
	_whoosh_vol_target = lerpf(-9.0, -1.5, k)
	_whoosh_vol = _whoosh_vol_target - 24.0
	_whoosh.volume_db = _whoosh_vol
	# Already close (entered range late, or the player sped up)? Seek into
	# the sample so the peak still lands on the pass. The start volume
	# ramp above turns that jump into a clean fade-in.
	_whoosh.play(clampf(peak_t - t, 0.0, peak_t))


func _build_impact_audio() -> void:
	# Shared streams, one player per voice. Build every material, severity and
	# event variant during the first car's _ready (map load), not in the middle
	# of the first real crash, so no collision pays the synthesis cost.
	if not _impacts.is_empty():
		return
	for s in range(VehicleAudio.impact_surface_count()):
		for w in range(VehicleAudio.impact_class_count()):
			for v in range(VehicleAudio.impact_variant_count()):
				VehicleAudio.impact_stream(w, v, s)
	for i in range(IMPACT_VOICES):
		var p := AudioStreamPlayer2D.new()
		p.name = "Impact%d" % i
		p.stream = VehicleAudio.impact_stream(0, i, VehicleAudio.IMPACT_SURFACE_CAR)
		p.bus = VehicleAudio.ensure_impact_bus()
		p.max_distance = IMPACT_MAX_DIST
		p.attenuation = 1.4
		p.volume_db = -80.0
		add_child(p)
		_impacts.append(p)


func _play_impact(contact: Vector2, impact: float, collider: Object = null) -> void:
	# Closing speed continuously selects gain and a pair of adjacent structural
	# layers. Equal-power crossfading removes the old audible class boundary;
	# material, contact region and accumulated damage add smaller real-time
	# differences on top of the independently seeded event variants.
	# Triggered only from _crash_fx so paired resolutions never play twice.
	if _impacts.is_empty() or _impact_cd > 0.0:
		return
	# Distance gate before touching a voice: island-wide pile-ups would
	# otherwise keep hundreds of inaudible streams running.
	var pnode := _player_node()
	if pnode != null and pnode.global_position.distance_to(contact) \
			> IMPACT_MAX_DIST:
		return
	_impact_cd = IMPACT_COOLDOWN
	var severity := clampf((impact - CRASH_MIN_SPEED) \
		/ maxf(IMPACT_REF_SPEED - CRASH_MIN_SPEED, 1.0), 0.0, 1.0)
	var class_pos := severity * float(VehicleAudio.impact_class_count() - 1)
	var weight_lo := int(floor(class_pos))
	var weight_hi := mini(weight_lo + 1, VehicleAudio.impact_class_count() - 1)
	var blend := class_pos - float(weight_lo)
	var variant_count := VehicleAudio.impact_variant_count()
	var variant := randi() % variant_count
	if variant == _last_impact_variant and variant_count > 1:
		variant = (variant + 1 + randi() % (variant_count - 1)) % variant_count
	_last_impact_variant = variant
	var surface := _impact_surface(collider)
	var pitch := lerpf(1.035, 0.945, severity) \
		* randf_range(1.0 - IMPACT_PITCH_JITTER, 1.0 + IMPACT_PITCH_JITTER)
	var volume := lerpf(IMPACT_MIN_DB, IMPACT_MAX_DB, pow(severity, 0.45)) \
		+ IMPACT_GAIN_DB
	match surface:
		VehicleAudio.IMPACT_SURFACE_MASONRY:
			volume += IMPACT_MASONRY_DB
		VehicleAudio.IMPACT_SURFACE_POLE:
			volume += IMPACT_POLE_DB
		VehicleAudio.IMPACT_SURFACE_WOOD:
			volume += IMPACT_WOOD_DB
	# Side contact excites a door/quarter panel more than the crush structure;
	# an already damaged car is a little less solid on subsequent collisions.
	var local := to_local(contact)
	var half := _half_extents()
	if absf(local.y) * half.x > absf(local.x) * half.y:
		pitch *= 1.035
		volume -= 0.7
	else:
		pitch *= 0.985
	pitch *= lerpf(1.0, 1.045, clampf(_damage, 0.0, 1.0))
	if weight_hi == weight_lo or blend < 0.001:
		_impact_voice(contact, weight_lo, variant, surface, pitch, volume)
		return
	# Equal-power (rather than linear-amplitude) blending keeps unrelated
	# noise/event layers at a stable loudness through the whole transition.
	_impact_voice(contact, weight_lo, variant, surface, pitch,
		volume + linear_to_db(maxf(cos(blend * PI * 0.5), 0.0001)))
	_impact_voice(contact, weight_hi, variant, surface, pitch,
		volume + linear_to_db(maxf(sin(blend * PI * 0.5), 0.0001)))


func _impact_voice(contact: Vector2, weight: int, variant: int, surface: int,
		pitch: float, volume_db: float) -> void:
	var p := _impacts[_impact_next]
	_impact_next = (_impact_next + 1) % _impacts.size()
	p.stream = VehicleAudio.impact_stream(weight, variant, surface)
	p.position = to_local(contact)
	p.pitch_scale = pitch
	p.volume_db = volume_db
	p.play()


func _impact_surface(collider: Object) -> int:
	# Collision gameplay stays unchanged; the struck body only selects the
	# acoustic material. Unknown static bodies are city masonry/prop walls.
	if collider is Node:
		var node := collider as Node
		if node.is_in_group("traffic_cars") \
				or node.is_in_group("parked_cars"):
			return VehicleAudio.IMPACT_SURFACE_CAR
		var object_id: Variant = node.get("object_id")
		if object_id != null:
			if str(object_id) == "palmtree":
				return VehicleAudio.IMPACT_SURFACE_WOOD
			return VehicleAudio.IMPACT_SURFACE_POLE
	return VehicleAudio.IMPACT_SURFACE_MASONRY


func configure(city3d: Node3D, route: PackedVector2Array, route_idx: int,
		s: float, speed: float, dir_sign: int, lane_offset: float,
		tint: Color, oneway: bool = false, oneway_dir: int = 1) -> void:
	_pts = route
	_route_idx = route_idx
	_oneway = oneway
	_oneway_dir = 1 if oneway_dir >= 0 else -1
	_build_cum()
	_s = fposmod(s, maxf(_total, 1.0)) if _total > 0.0 else 0.0
	_speed = speed
	_cur_speed = speed # spawn at cruise: traffic already flows, no ramp-in
	_dir = 1 if dir_sign >= 0 else -1
	_lane_offset = lane_offset
	_base_lane = lane_offset
	_turn_merge = false
	_reset_turn_arc()
	_reset_swerve()
	_turn_plan = {}
	_seg = 0
	_cooldown_px = 0.0
	_crash_t = 0.0
	_knock = Vector2.ZERO
	_free_vel = Vector2.ZERO
	_ang_vel = 0.0
	_derailed_t = 0.0
	_impulse_frame = -1
	_drive_speed = 0.0
	_steer_vel = 0.0
	_driver_down = false
	_clear_damage()
	_tint = tint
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
		dir_sign: int, lane_offset: float, oneway: bool = false,
		oneway_dir: int = 1, base_lane: float = INF) -> void:
	# Continue onto another road piece at a split seam (route links) (called
	# by traffic.follow_route_link): same speed and look, new rails. traffic
	# passes the car's *current* physical lateral offset so the pose below
	# equals where the car already is; base_lane is the legal lane it should
	# sweep into afterwards. Without that, the snap teleported cars across the
	# box. Heading is not snapped either: _physics_process pivots toward the
	# new road while the lane merge plays out. Real junction turns use
	# begin_turn_arc instead; this fast sweep is only for the near-collinear
	# seam at a split road.
	# Abort the switch if the immediate pose overlaps another car (keeps
	# car-to-car bodies apart).
	var old_pts := _pts
	var old_idx := _route_idx
	var old_s := _s
	var old_dir := _dir
	var old_off := _lane_offset
	var old_base := _base_lane
	var old_seg := _seg
	var old_oneway := _oneway
	var old_onedir := _oneway_dir
	var old_turn := _turn_merge
	_pts = route
	_route_idx = route_idx
	_build_cum()
	_s = clampf(s, 0.0, maxf(_total - 1.0, 0.0)) if _total > 0.0 else 0.0
	_dir = 1 if dir_sign >= 0 else -1
	_lane_offset = lane_offset
	_base_lane = lane_offset if is_inf(base_lane) else base_lane
	_oneway = oneway
	_oneway_dir = 1 if oneway_dir >= 0 else -1
	_seg = 0
	_cooldown_px = 1200.0
	_turn_merge = absf(_lane_offset - _base_lane) > 1.0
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
		_oneway = old_oneway
		_oneway_dir = old_onedir
		_turn_merge = old_turn
		_update_pose()
		return
	# Keep the current heading and let the rail step ease it: an instant
	# 90-degree pivot at a fixed spot still reads as a pop.
	_reset_swerve()
	_update_pose(false)


func set_turn_cooldown(px: float) -> void:
	_cooldown_px = maxf(0.0, px)


## Begin a slow junction turn along a quadratic Bezier arc. traffic calls
## this at the junction entry with the exit pose already resolved on the new
## road's lane. The arc starts exactly at the current pose (no teleport) and
## ends exactly at the new rail pose, so rails resume seamlessly. Speed is
## capped to `speed` for the whole arc and the car stops if the next step is
## blocked by a car, the player, a wall or a prop.
func begin_turn_arc(route: PackedVector2Array, route_idx: int, s: float,
		dir_sign: int, lane_offset: float, oneway: bool, oneway_dir: int,
		exit_pos: Vector2, exit_dir: Vector2, speed: float,
		block_timeout: float) -> void:
	if route.size() < 2 or _pts.size() < 2 or _total <= 0.0:
		set_turn_cooldown(1200.0)
		return
	var start := global_position
	if start.distance_to(exit_pos) < 24.0:
		set_turn_cooldown(1200.0)
		return
	var d0 := Vector2.RIGHT.rotated(rotation)
	if d0.length_squared() < 0.5:
		d0 = Vector2.RIGHT
	var d1 := exit_dir.normalized()
	if d1.length_squared() < 0.5:
		set_turn_cooldown(1200.0)
		return
	# Control point = where the current heading line meets the new lane line.
	# A quadratic with that control starts along the old heading and ends
	# along the new one, which is a natural corner fillet (and stays on the
	# asphalt for a 90 degree junction turn).
	var ctrl := (start + exit_pos) * 0.5
	var cross := d0.x * d1.y - d0.y * d1.x
	if absf(cross) > 0.12:
		var diff := exit_pos - start
		var t := (diff.x * d1.y - diff.y * d1.x) / cross
		if t > 0.0 and t < start.distance_to(exit_pos) * 8.0:
			ctrl = start + d0 * t
	_turn_bez = PackedVector2Array([start, ctrl, exit_pos])
	# Sampled arc-length table: a Bezier's parameter speed is uneven, and the
	# turn should read as a constant slow crawl, not surge mid-corner.
	_turn_samples = PackedFloat32Array()
	_turn_samples.append(0.0)
	_turn_len = 0.0
	var prev := start
	for i in range(1, TURN_ARC_SAMPLES + 1):
		var p := _turn_bezier_at(float(i) / float(TURN_ARC_SAMPLES))
		_turn_len += prev.distance_to(p)
		_turn_samples.append(_turn_len)
		prev = p
	if _turn_len < 8.0:
		_turn_bez = PackedVector2Array()
		set_turn_cooldown(1200.0)
		return
	_turn_new_pts = route
	_turn_new_idx = route_idx
	_turn_new_s = s
	_turn_new_dir = 1 if dir_sign >= 0 else -1
	_turn_new_lane = lane_offset
	_turn_new_oneway = oneway
	_turn_new_onedir = 1 if oneway_dir >= 0 else -1
	_turn_speed = maxf(speed, 120.0)
	_turn_timeout = maxf(block_timeout, 0.5)
	_turn_dist = 0.0
	_turn_block_t = 0.0
	_turn_merge = false
	_turn_active = true
	_reset_swerve()
	_cur_speed = minf(_cur_speed, _turn_speed)
	_cooldown_px = maxf(_cooldown_px, 1200.0)


func _turn_bezier_at(u: float) -> Vector2:
	var v := 1.0 - u
	return _turn_bez[0] * v * v + _turn_bez[1] * 2.0 * v * u \
		+ _turn_bez[2] * u * u


func _turn_bezier_tangent(u: float) -> Vector2:
	return (_turn_bez[1] - _turn_bez[0]) * (1.0 - u) * 2.0 \
		+ (_turn_bez[2] - _turn_bez[1]) * u * 2.0


func _turn_u_for_dist(dist: float) -> float:
	# Invert the sampled arc-length table so constant speed maps to even
	# movement along the curve.
	var n := _turn_samples.size() - 1
	if n <= 0:
		return 1.0
	if dist <= 0.0:
		return 0.0
	if dist >= _turn_len:
		return 1.0
	var lo := 0
	var hi := n
	while lo < hi:
		var mid := (lo + hi) >> 1
		if _turn_samples[mid + 1] < dist:
			lo = mid + 1
		else:
			hi = mid
	var a := _turn_samples[lo]
	var b := _turn_samples[lo + 1]
	var t := 0.0 if b <= a else (dist - a) / (b - a)
	return (float(lo) + t) / float(n)


func _turn_physics(delta: float) -> void:
	# Crawl the arc at the traffic-supplied turn speed. The next step is
	# probed before moving: anything on the arc (car, player, wall, prop)
	# stops the car cleanly instead of letting it push through.
	_crash_t = maxf(0.0, _crash_t - delta)
	_cur_speed = move_toward(_cur_speed, _turn_speed, BRAKE_DECEL * delta)
	if _cur_speed <= 0.5:
		_cur_speed = 0.0
		velocity = Vector2.ZERO
		_turn_block_t += delta
		if _turn_block_t >= _turn_timeout:
			_abort_turn_arc()
		return
	var step := _cur_speed * delta
	var new_dist := minf(_turn_dist + step, _turn_len)
	var u := _turn_u_for_dist(new_dist)
	var tan := _turn_bezier_tangent(u)
	if tan.length_squared() > 1.0e-6:
		rotation = tan.angle()
	var target := _turn_bezier_at(u)
	var motion := target - global_position
	if motion.length() > 0.001:
		# Yield to a walker in the crossing the arc is about to sweep through.
		# Pedestrians have no physics body (test_move is blind to them), so the
		# shared crossing feed is the only way the arc can see them. Do not
		# touch _turn_block_t: a five-second cross is not a blocked junction.
		var turn_parent := get_parent()
		if turn_parent != null and turn_parent.has_method("pedestrian_crossing_near") \
				and bool(turn_parent.call("pedestrian_crossing_near", target,
					_half_extents().x + PED_CROSS_CLEAR)):
			_cur_speed = 0.0
			velocity = Vector2.ZERO
			return
		if test_move(global_transform, motion):
			# Way blocked: hold position and wait for it to clear.
			_cur_speed = 0.0
			velocity = Vector2.ZERO
			_turn_block_t += delta
			if _turn_block_t >= _turn_timeout:
				_abort_turn_arc()
			return
		global_position = target
	_turn_dist = new_dist
	_turn_block_t = 0.0
	# Walkers outside the crossing feed (jaywalking, fleeing, dodging) have no
	# physics body: run the same overlap scan as the rail path so a slow turn
	# still injures instead of passing through.
	if _check_pedestrian_hits(get_crash_velocity()):
		_cur_speed *= PED_HIT_KEEP
	if _turn_dist >= _turn_len - 0.5:
		_finish_turn_arc()


func _finish_turn_arc() -> void:
	# Hand back to the new road's rails exactly at the arc end: build the new
	# route frame first, then take the pose from it so position and heading
	# match the next rail step with no snap.
	_turn_active = false
	_pts = _turn_new_pts
	_route_idx = _turn_new_idx
	_build_cum()
	_s = clampf(_turn_new_s, 0.0, maxf(_total - 1.0, 0.0))
	_dir = _turn_new_dir
	_lane_offset = _turn_new_lane
	_base_lane = _turn_new_lane
	_oneway = _turn_new_oneway
	_oneway_dir = _turn_new_onedir
	_turn_merge = false
	_seg = 0
	_cooldown_px = maxf(_cooldown_px, 1200.0)
	_turn_bez = PackedVector2Array()
	_turn_samples = PackedFloat32Array()
	_turn_len = 0.0
	_turn_dist = 0.0
	_turn_block_t = 0.0
	var p := _pose_at(_s)
	global_position = p[0]
	rotation = (p[1] as Vector2).angle()


func _abort_turn_arc() -> void:
	# The arc stayed blocked for too long (a stopped wreck in the lane, a
	# wall the fillet clipped). Give up and drop back onto the road we were
	# leaving without a teleport: project the current position, absorb the
	# offset into the lane merge and let normal traffic continue, so a single
	# obstacle can never gridlock the junction forever.
	_turn_active = false
	_turn_block_t = 0.0
	_turn_bez = PackedVector2Array()
	_turn_samples = PackedFloat32Array()
	_turn_len = 0.0
	_turn_dist = 0.0
	_cooldown_px = maxf(_cooldown_px, 600.0)
	_cur_speed = 0.0
	if _pts.size() < 2 or _total <= 0.0:
		return
	var best_d := INF
	var best_s := _s
	var best_q := global_position
	var best_t := Vector2.RIGHT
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
			best_s = float(_cum[i]) + t * seg_len
			best_q = q
			best_t = (b - a) / seg_len if seg_len > 0.5 else Vector2.RIGHT
	_s = clampf(best_s, 0.0, maxf(_total - 1.0, 0.0))
	var right := Vector2(-best_t.y, best_t.x)
	_lane_offset = clampf((global_position - best_q).dot(right),
		-MAX_OFFROAD, MAX_OFFROAD)
	_turn_merge = true # prompt merge back into the lane
	_seg = 0


func _reset_turn_arc() -> void:
	_turn_active = false
	_turn_bez = PackedVector2Array()
	_turn_samples = PackedFloat32Array()
	_turn_len = 0.0
	_turn_dist = 0.0
	_turn_block_t = 0.0


func _exit_tree() -> void:
	# Twin lives under City3D (different parent): free it with the car
	# so map rebuilds never leak orphan quads.
	if _twin != null and is_instance_valid(_twin):
		_twin.queue_free()
	# Finish our skid strips so the shared layer doesn't hold a dead pair.
	if _skid_layer != null and is_instance_valid(_skid_layer) \
			and _skid_layer.has_method("forget"):
		_skid_layer.call("forget", self)


func _brighten_lights() -> void:
	# The "Lights" layer (glass, head/tail lamps, bumper trim) is emissive:
	# its lamp pixels keep their authored brightness at night instead of
	# being multiplied down by the moonlight/headlight falloff. Emission
	# follows the texture, so dark glass stays dark and only the bright
	# lenses glow. The actual road illumination still comes from the real
	# SpotLight rig (_build_headlights), never from this quad.
	if not LIGHTS_EMISSIVE:
		return # temporarily disabled
	if _lights_bright:
		return
	if _twin == null or not is_instance_valid(_twin):
		return
	var hold := _twin.get_node_or_null("Lights")
	if not (hold is Node3D):
		return
	for mi in (hold as Node3D).get_children():
		if mi is MeshInstance3D:
			var m := (mi as MeshInstance3D).material_override
			if m is StandardMaterial3D:
				m.emission_enabled = true
				m.emission_texture = CAR_LIGHTS_TEX
				m.emission = Color.WHITE
				m.emission_energy_multiplier = 1.0
				_lights_bright = true


func _apply_tint(tint: Color) -> void:
	# Only the painted body carries traffic color. ActorMirror3D does not
	# copy Sprite2D.modulate into its material, so tint the body quad
	# directly (persists: _sync_quad only rewrites the texture, never the
	# albedo color). The custom paint material takes it as a shader
	# parameter; the fallback StandardMaterial3D keeps working if the paint
	# install has not run yet. The "Lights" layer stays untinted so glass,
	# lamps and trim keep their authored brightness, and "Headlights" is the
	# real SpotLight rig, not a visual quad.
	if _twin == null or not is_instance_valid(_twin):
		return
	var hold := _twin.get_node_or_null("Body")
	if not (hold is Node3D):
		return
	for mi in (hold as Node3D).get_children():
		if mi is MeshInstance3D:
			var m := (mi as MeshInstance3D).material_override
			if m is ShaderMaterial:
				(m as ShaderMaterial).set_shader_parameter("tint", tint)
			elif m is StandardMaterial3D:
				(m as StandardMaterial3D).albedo_color = tint


func is_crashed() -> bool:
	return _crash_t > 0.0 or _derailed_t > 0.0


## Read-only state snapshot for the developer inspector (`dev_mode on` in the
## console; see dev_inspect.gd). The inspector formats it; nothing here
## mutates the car or its rail/physics state.
func debug_info() -> Dictionary:
	var plan: Dictionary = _turn_plan.duplicate()
	return {
		"kind": "car",
		"id": String(name),
		"pos": global_position,
		"rotation": rotation,
		"speed": _cur_speed,
		"drive_speed": _drive_speed,
		"velocity": get_crash_velocity(),
		"route": _route_idx,
		"s": _s,
		"route_len": _total,
		"dir": _dir,
		"lane_offset": _lane_offset,
		"base_lane": _base_lane,
		"claimed": claimed,
		"player_driven": driver != null,
		"driver_down": _driver_down,
		"turn_active": _turn_active,
		"turn_plan": plan,
		"turn_block_t": _turn_block_t,
		"swerve_on": _swerve_on,
		"swerve_phys": _swerve_phys,
		"swerve_hold": _swerve_hold,
		"tbone_boost": _tbone_boost,
		"derailed": _derailed_t > 0.0,
		"crashed": is_crashed(),
		"damage": _damage,
		"oneway": _oneway,
	}


func get_crash_velocity() -> Vector2:
	# True world-space velocity used for momentum exchange.
	if _swerve_phys:
		# Evading on the driven-car model: report its real world velocity so
		# other cars predict us correctly and contacts exchange momentum.
		return Vector2.RIGHT.rotated(rotation) * _drive_speed + _knock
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


func _crash_fx(contact: Vector2, impact: float, collider: Object = null) -> void:
	# One-shot spark/smoke burst at the contact point (see crash_fx.gd) and
	# the material-aware impact sound (see _play_impact). Called once per hard
	# contact by the resolver — never inside receive_crash_impulse, which
	# runs on BOTH cars for a single hit and would double-spawn. Guards its
	# own threshold so wall scrapes below crash speed stay clean.
	if impact < CRASH_MIN_SPEED:
		return
	var parent := get_parent()
	if parent == null:
		return
	CrashBurst.spawn(parent, contact, impact)
	_play_impact(contact, impact, collider)


func _try_knock_prop(collider: Object, vel: Vector2,
		contact: Vector2) -> bool:
	# A fast car flattens a streetlight, utility pole or panel sign instead of
	# bouncing off it: the prop retires its 2D footprint and City3D replaces the
	# batched standing prop with a fallen pole/sign (see prop.gd knock_over /
	# city_3d.gd fallen props).
	# Below PROP_KNOCK_SPEED the caller keeps the ordinary wall response.
	if collider == null or not (collider is Node):
		return false
	var node := collider as Node
	if not is_instance_valid(node) or not node.has_method("knock_over") \
			or not node.has_method("can_knock_over"):
		return false
	if vel.length() < PROP_KNOCK_SPEED:
		return false
	if not bool(node.call("can_knock_over")):
		return false
	if not bool(node.call("knock_over", vel)):
		return false
	# A pole is a glancing obstacle, not a wall: a light metal burst and a
	# shallow speed dip, so the car carries on through the gap.
	_crash_fx(contact, maxf(vel.length() * 0.55, CRASH_MIN_SPEED), node)
	_shake_for(vel.length() * 0.35)
	return true


func _knock_parked_if_any(collider: Object, vel: Vector2,
		contact: Vector2) -> void:
	# Static parked blockers convert to a physics car (City.knock_parked_car);
	# already-loose cars just take a shove. The caller keeps its normal wall
	# response this frame, so the striker still loses the into-wall component.
	if collider == null or not (collider is Node):
		return
	var node := collider as Node
	if not is_instance_valid(node) or not node.is_in_group("parked_cars"):
		return
	if node.has_method("receive_car_hit"):
		node.call("receive_car_hit", contact, vel)
		return
	if not node.has_meta("spot_index"):
		return
	var parent := node.get_parent()
	if parent != null and parent.has_method("knock_parked_car"):
		parent.call("knock_parked_car", int(node.get_meta("spot_index")),
			vel, contact, self, vel.length())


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
	# Driven car: mark when sliding sideways (the tire model's real lateral
	# slip, plus crash knock) or when the wheel is locked at speed. The yaw
	# rate is the actual steering velocity now, not an input estimate.
	var fwd := Vector2.RIGHT.rotated(rotation)
	var vel := fwd * _drive_speed + _knock
	var speed := vel.length()
	if speed < SKID_MIN_SPEED:
		return
	var fwd_speed := fwd.dot(vel)
	var lat := (vel - fwd * fwd_speed).length()
	var yaw := absf(_steer_vel)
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
		impact: float, from: Object = null,
		knock_limit: float = 2200.0, knock_cap: float = 3960.0) -> void:
	# Take the post-impulse velocity from a paired resolve and enter the
	# matching slide state. Walls pass their reflected velocity here too.
	# `from` is the other collider (car / prop / building) when known, so
	# the dent can wrap around its real footprint (see _register_impact).
	# `knock_limit`/`knock_cap` are the normal slide clamp; the dynamite blast
	# raises them alongside its stronger push so the falloff is not flattened
	# to the crash cap (see BLAST_PUSH_SCALE in dynamite.gd).
	_crash_t = maxf(_crash_t, CRASH_RECOVER)
	_shake_for(impact)
	_spin_kick(contact, new_vel - get_crash_velocity())
	_register_impact(contact, impact, from)
	# A hit cancels any turn arc: the slide/derail state owns movement now.
	_reset_turn_arc()
	_turn_plan = {}
	_turn_merge = false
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
		_steer_vel *= 0.45 # a hit knocks the wheel out of the driver's hands
		if _knock.length() > knock_limit:
			_knock = _knock.normalized() * knock_cap
	else:
		_knock = new_vel
		if _knock.length() > knock_limit:
			_knock = _knock.normalized() * knock_cap


func _install_paint() -> void:
	# Swap the Body quad's generic lit material for the paint shader: same
	# alpha-scissor silhouette, sun/moon lighting and shadow casting, plus
	# the subtle sky/cloud sheen from car_paint.gdshader. The quad's edge
	# light is a next_pass on the original material, so carry it across.
	if _paint != null and is_instance_valid(_paint):
		return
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
		mat.set_shader_parameter("tint", _tint)
		mat.set_shader_parameter("paint_lift", PAINT_LIFT)
		# Offset the cloud field per car so neighbouring cars do not mirror
		# the exact same patch of sky.
		mat.set_shader_parameter("cloud_seed",
			Vector2(randf_range(0.0, 12.0), randf_range(0.0, 12.0)))
		if old != null:
			mat.next_pass = old.next_pass
		(mi as MeshInstance3D).material_override = mat
		_paint = mat
		return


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
			# The untinted detail layer rides on the same canvas and is
			# dented in lockstep (see mirror_body_deformation).
			if _lights != null:
				_twin.call("make_body_deformable", _lights, DEFORM_GRID)
			_deform_init = true


func _clear_damage() -> void:
	# Pristine body: no dents, no squash, no crumple (spawn / relocate).
	_damage = 0.0
	_squash = Vector2.ZERO
	_install_deform()
	if _deform_init and _twin != null and is_instance_valid(_twin) \
			and _twin.has_method("reset_body_deformation"):
		_twin.call("reset_body_deformation", _sprite)
		if _lights != null:
			_twin.call("reset_body_deformation", _lights)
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
	if _sprite == null or CAR_BODY_TEX == null:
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
	# The body damage is also an injury: a crash hurts whoever is riding.
	# AI cars have no driver, and the player owns the injury cooldown (see
	# player.gd receive_car_crash), so the resolver may call this freely on
	# consecutive contact frames.
	if driver != null and driver.has_method("receive_car_crash"):
		driver.call("receive_car_crash", impact, contact)


func receive_bullet_impact(contact: Vector2, strength: float = 1.0,
		shot_dir: Vector2 = Vector2.ZERO) -> void:
	# A shot leaves a small permanent dimple where it struck. Kept separate
	# from _register_impact on purpose: a bullet has no closing speed to
	# scale with, is far below CRASH_MIN_SPEED, and must never add the
	# elastic squash or a crash-sized dent. Repeated hits accumulate.
	#
	# shot_dir is the round's world flight direction (see bullet.gd), used
	# only to decide whether the path crossed the driver seat: the visible
	# contact is on the outer panel, so a side/rear hit on the cabin line
	# still counts when the round would carry on into the driver.
	if _sprite == null or CAR_BODY_TEX == null:
		return
	_install_deform()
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
	# Only live traffic has a driver to knock out. Claimed cars belong to
	# the player (driven or parked), so a hit must not disable their ride.
	# A round whose path crosses the cabin still hurts the player riding it:
	# the car takes its dimple and the driver takes the injury.
	var seat_hit := _shot_could_hit_driver(contact, shot_dir)
	if not _driver_down and not claimed and seat_hit:
		_driver_down = true
	elif claimed and driver != null and seat_hit \
			and driver.has_method("receive_car_crash"):
		driver.call("receive_car_crash", CRASH_MIN_SPEED, contact)


func _shot_could_hit_driver(contact: Vector2, shot_dir: Vector2) -> bool:
	# Treat the seat as an ellipse in car-local space and test the whole
	# round path, not just the entry point: a shot into the door enters at
	# the panel edge but still crosses the seat if its line carries there.
	var center := _driver_seat_local()
	var half := _driver_zone_half()
	if half.x < 0.5 or half.y < 0.5:
		return false
	var local := to_local(contact)
	var p := (local - center) / half
	if p.length_squared() <= 1.0:
		return true # struck inside the seat area
	if shot_dir.length_squared() < 0.25:
		return false # no trajectory to trace (e.g. spawn-inside contact)
	var dir := global_transform.basis_xform_inv(shot_dir)
	if dir.length_squared() < 1e-6:
		return false
	dir = dir.normalized()
	# Scale space so the ellipse becomes a unit circle, then intersect the
	# ray p + t*dir with it. t is still measured in world px.
	var d := dir / half
	var a := d.length_squared()
	if a < 1e-6:
		return false
	var b := 2.0 * p.dot(d)
	var c := p.length_squared() - 1.0
	var disc := b * b - 4.0 * a * c
	if disc < 0.0:
		return false
	var t := (-b - sqrt(disc)) / (2.0 * a)
	if t < 0.0:
		return false # driver is behind the entry point; path misses
	# A round entering the car must be able to reach the seat: anything
	# farther than the body diagonal is not a real through-shot.
	var reach := _half_extents().length() * 2.0
	return t <= reach


func _driver_seat_local() -> Vector2:
	# UV (fraction of the car art) -> car-local px. _base_scale maps the
	# imported texture to the target world length; use the visible half
	# extents so the zone follows TARGET_LENGTH / svg import scale.
	var half := _half_extents() / HITBOX_SHRINK
	return Vector2((DRIVER_SEAT_UV.x - 0.5) * 2.0 * half.x,
		(DRIVER_SEAT_UV.y - 0.5) * 2.0 * half.y)


func _driver_zone_half() -> Vector2:
	var half := _half_extents() / HITBOX_SHRINK
	return Vector2(DRIVER_ZONE_HALF_UV.x * 2.0 * half.x,
		DRIVER_ZONE_HALF_UV.y * 2.0 * half.y)


func is_driver_incapacitated() -> bool:
	return _driver_down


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
	# twin mirrors sprite scale every frame, so the 3D body follows; the
	# untinted detail layer rides on top and must squash with it.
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
	_install_paint()
	_install_deform()
	_brighten_lights()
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
	_update_headlights(delta)
	_tick_whoosh(delta)
	_impact_cd = maxf(0.0, _impact_cd - delta)


func _physics_process(delta: float) -> void:
	# The T-bone escape burst is a short timer: refresh it while the
	# crossing threat is still predicted, let it run out once the car has
	# cleared the intersection (see TBONE_*).
	_tbone_boost = maxf(0.0, _tbone_boost - delta)
	# Player-owned cars leave the rails: driven cars run the throttle +
	# steering-velocity model (_drive_physics), parked (claimed, no driver)
	# cars sit as solid bodies but can still be shoved by crashes (knock
	# slides them via the physics server).
	if claimed:
		if driver != null:
			_drive_physics(delta)
		else:
			_parked_physics(delta)
		return
	# Carjack struggle: hold the car at the door while the player wrestles the
	# NPC driver (see player.gd). Brake to a stop and freeze the rail/turn
	# state; releasing resumes where it paused.
	if carjack_held:
		_tbone_boost = 0.0
		if _derailed_t > 0.0:
			_derailed_t = 0.0
			_free_vel = Vector2.ZERO
			_ang_vel = 0.0
		_reset_swerve()
		_cur_speed = move_toward(_cur_speed, 0.0, BRAKE_DECEL * delta)
		return
	if _swerve_phys:
		# Evading on the driven-car physics. A hard external hit derails the
		# AI car; hand it to the normal free-slide state instead of letting
		# the swerve controller ignore the wreck.
		if _derailed_t > 0.0:
			_reset_swerve()
			_drive_speed = 0.0
			_knock = Vector2.ZERO
			_steer_vel = 0.0
		else:
			_swerve_physics(delta)
			return
	_crash_t = maxf(0.0, _crash_t - delta)
	if _derailed_t > 0.0:
		_derailed_physics(delta)
		return
	if _turn_active:
		# Junction turn in progress: the arc owns position/heading/speed and
		# stops for obstacles (see _turn_physics).
		_turn_physics(delta)
		return
	if _crash_t > 0.0:
		# Brief upset after a light tap: ease back to cruise instead of
		# snapping. Heavy hits derail above and never reach this.
		_cur_speed = move_toward(_cur_speed, 0.0, BRAKE_DECEL * delta)
		_cooldown_px = maxf(0.0, _cooldown_px - 200.0 * delta)
		return
	if _pts.size() < 2 or _total <= 0.0:
		return
	# Evasive swerve: look for another car whose current trajectory would
	# hit this one and, where braking alone cannot clear it, pick a clear
	# escape line and hand over to the driven-car physics. Only the plain
	# rail state reaches here (turn arcs, crash slides and the post-hit
	# upset all return above), so the prediction never fights a Bezier arc
	# or a derail.
	_tick_swerve(delta)
	if _swerve_phys:
		_swerve_physics(delta)
		return
	# Car-to-car gap keeping with brake-like easing: a gap-based target
	# speed ramps down as the clearance to the leader closes, and _cur_speed
	# chases it with firm braking / gentle acceleration until the car rests
	# half a body length behind it (see _stop_spacing).
	# move_and_collide below is the solid-body backstop at actual contact.
	#
	# A shot through the driver's seat removes the driver entirely: no
	# throttle and no brakes. The car keeps the momentum it had, and the
	# same foot-off-the-pedal coast drag the driven model uses (DRIVE_DRAG)
	# slowly bleeds it down until a collision or the end of its rail stops
	# it. Nothing here adds speed. Following traffic still brakes behind it
	# via the gap check.
	if _driver_down:
		_cur_speed = move_toward(_cur_speed, 0.0, DRIVE_DRAG * delta)
	else:
		var gap_target := _gap_target_speed()
		var target_speed := gap_target
		# Junction right-of-way: brake before an occupied crossing instead of
		# driving into it (perpendicular traffic is invisible to the forward
		# gap check).
		var parent := get_parent()
		if parent != null and parent.has_method("junction_speed_limit"):
			target_speed = minf(target_speed,
				float(parent.call("junction_speed_limit", self)))
		if _tbone_boost > 0.0 and gap_target >= _speed:
			# T-bone escape burst (see TBONE_*): accelerating along this
			# car's own rail is what pulls its body out of a perpendicular
			# car's path, so it deliberately overrides the junction yield
			# that would otherwise brake straight into the hit. It only
			# fires while the lane ahead is fully clear (the gap keeper at
			# cruise), and the crosswalk yield below always wins over it.
			var boost_cap := minf(DRIVE_MAX_FWD,
				_speed * TBONE_BOOST_SPEED_SCALE)
			if boost_cap > target_speed:
				target_speed = boost_cap
		# Crosswalk yield: brake at the zebra for a walker waiting at / crossing
		# this road (see traffic.crosswalk_speed_limit). Walkers are not physics
		# bodies, so without this the car would drive straight through them.
		if parent != null and parent.has_method("crosswalk_speed_limit"):
			target_speed = minf(target_speed,
				float(parent.call("crosswalk_speed_limit", self)))
		if target_speed > _cur_speed:
			var accel := ACCEL
			if _tbone_boost > 0.0:
				accel = TBONE_BOOST_ACCEL
			_cur_speed = move_toward(_cur_speed, target_speed, accel * delta)
		else:
			_cur_speed = move_toward(_cur_speed, target_speed, BRAKE_DECEL * delta)
	var traveled := _cur_speed * delta
	_cooldown_px = maxf(0.0, _cooldown_px - traveled)
	if traveled < 0.001:
		if not _driver_down:
			_check_junction()
		return
	var raw := _s + float(_dir) * traveled
	if raw < 0.0 or raw >= _total:
		# Split-road seam: continue onto the linked road piece when one
		# exists (OSM block splits, scenic-loop arcs). This is what keeps
		# one-way loops flowing instead of teleport-wrapping mid-road, and
		# it carries a car whose driver is out across the seam on its
		# momentum instead of stopping it dead there.
		var traffic := get_parent()
		var end_idx := 1 if _dir > 0 else 0
		if traffic != null and traffic.has_method("get_route_link"):
			var link: Dictionary = traffic.call("get_route_link", _route_idx, end_idx)
			if not link.is_empty():
				traffic.call("follow_route_link", self, link)
				return
		if _driver_down:
			# Genuine end of the line: stop instead of wrapping/U-turning a
			# car whose driver is out; it rests here until recycled.
			_s = clampf(raw, 0.0, maxf(_total - 1.0, 0.0))
			_cur_speed = 0.0
			return
		# End of the line: wrap (loop) — unless the wrap target is
		# currently in the player's view, which would pop a car into
		# sight. Then U-turn instead: same road end, opposite lane, no
		# teleport at all (rare; only short stubs fully in view).
		# One-way roads never U-turn (that would send the car against
		# its legal flow): they always wrap in the same direction.
		var target_s := fposmod(raw, _total)
		if not _oneway and _wrap_target_in_view(target_s):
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
	if not _driver_down:
		_check_junction()
	# Ease back toward the traffic lane after a crash-absorbed offset or a
	# completed turn: the car visibly merges instead of snapping sideways.
	# A junction turn uses the faster sweep rate so the merge finishes
	# inside the intersection instead of dragging the car diagonally for
	# seconds. Swerving never reaches this path: it hands the car to
	# _swerve_physics and re-rails already on its lane.
	var merge_rate := TURN_MERGE_RATE if _turn_merge else MERGE_RATE
	_lane_offset = move_toward(_lane_offset, _base_lane, merge_rate * delta)
	if _turn_merge and absf(_lane_offset - _base_lane) <= 0.5:
		_lane_offset = _base_lane
		_turn_merge = false
	# Rail step through the physics server so cars are solid bodies:
	# contact with another car / player / wall stops the car instead
	# of overlapping it. _s is synced to the distance actually moved.
	var target := _pose_at(_s)
	var motion: Vector2 = (target[0] as Vector2) - global_position
	# Face travel, but lerp while merging so a spun car swings back
	# smoothly instead of snapping orientation in one frame.
	var want_ang := (target[1] as Vector2).angle()
	var lane_off := absf(_lane_offset - _base_lane)
	var align_rate := 14.0
	if _turn_merge:
		align_rate = TURN_ALIGN_RATE
	elif lane_off > 8.0:
		align_rate = REALIGN_RATE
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
			_crash_fx(col.get_position(), absf(closing), collider)
			receive_crash_impulse(pair[0], col.get_position(), absf(closing),
				collider)
			if (collider as Node).has_method("receive_crash_impulse"):
				(collider as Node).call("receive_crash_impulse",
					pair[1], col.get_position(), absf(closing), self)
		else:
			# Wall / building / prop: reflect the into-wall component with
			# restitution and derail into a slide (glance off, don't stop).
			var v := get_crash_velocity()
			_knock_parked_if_any(collider, v, col.get_position())
			if _try_knock_prop(collider, v, col.get_position()):
				# Flattened pole/sign: carry on with a small strike.
				_cur_speed *= 0.88
				return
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
			_crash_fx(col.get_position(), absf(into), collider)
			receive_crash_impulse(reflected, col.get_position(), absf(into),
				collider)
		# Genuine pedestrian collision (walkers have no physics body, so the
		# move above never reports them): overlap scan with a bumper-drag dip.
		if _check_pedestrian_hits(get_crash_velocity()):
			_cur_speed *= PED_HIT_KEEP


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
	if _check_pedestrian_hits(_free_vel):
		_free_vel *= PED_HIT_KEEP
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
				_crash_fx(sc.get_position(), absf(closing), cc)
				_spin_kick(sc.get_position(), impulse)
				_register_impact(sc.get_position(), absf(closing), cc)
				(cc as Node).call("receive_crash_impulse",
					pair[1], sc.get_position(), absf(closing), self)
		else:
			# Wall scrape while derailed: reflect + keep sliding.
			_knock_parked_if_any(cc, _free_vel, sc.get_position())
			if _try_knock_prop(cc, _free_vel, sc.get_position()):
				_free_vel *= 0.9
				continue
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
				_crash_fx(sc.get_position(), absf(into), cc)
				_register_impact(sc.get_position(), absf(into), cc)


func _rerail() -> void:
	# Slide settled: rejoin the rails WITHOUT snapping. The nearest rail
	# frame becomes the new _s and the current displacement is absorbed
	# into _lane_offset, so the next rail pose equals the current position
	# and the car merges back to its lane over the following seconds.
	_derailed_t = 0.0
	_reset_turn_arc()
	_turn_plan = {}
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
	var right := Vector2(-best_t.y, best_t.x)
	var off := (global_position - best_q).dot(right)
	if _oneway:
		# One-way: stay with the legal flow; every lane is valid.
		_dir = _oneway_dir
	elif absf(off) > 12.0:
		# Two-way: choose the travel direction whose right-hand lane is the
		# side the wreck actually ended up on. The old code kept the old
		# direction and merged across the centre line through oncoming
		# traffic (the source of secondary head-on pile-ups).
		var desired := 1 if off > 0.0 else -1
		if _dir != desired:
			_dir = desired
			_base_lane = absf(_base_lane) * float(desired)
	else:
		# Keep the same side of the street while matching the spun heading.
		var heading := Vector2.RIGHT.rotated(rotation)
		if _free_vel.length() > 150.0:
			heading = _free_vel.normalized()
		if (best_t * float(_dir)).dot(heading) < 0.0:
			_dir = -_dir
			_base_lane = -_base_lane
	# Absorb the displacement so pose == position: no position snap.
	_lane_offset = clampf(off, -MAX_OFFROAD, MAX_OFFROAD)
	_turn_merge = false # settled slide merges at the gentle crash rate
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
	# Commit the planned turn once the car reaches the junction entry. Traffic
	# rolled the choice earlier (traffic._ensure_turn_plan) while the car was
	# far enough out to brake; executing on approach, just outside the asphalt,
	# keeps the turn arc inside the junction instead of pivoting after the car
	# has already crossed it.
	if _cooldown_px > 0.0 or _route_idx < 0 or _turn_active:
		return
	var traffic := get_parent()
	if traffic == null or not traffic.has_method("next_junction_info") \
			or not traffic.has_method("execute_turn"):
		return
	var info: Dictionary = traffic.call("next_junction_info", self)
	if info.is_empty():
		return
	var pad := 160.0
	var entry_pad: Variant = traffic.get("turn_entry_pad")
	if entry_pad != null:
		pad = float(entry_pad)
	var entry := float(info["half"]) + pad
	var plan: Dictionary = get("_turn_plan")
	if not plan.is_empty() and int(plan.get("junc", -1)) == int(info["junc"]):
		entry = float(plan.get("entry", entry))
	if float(info["dist"]) > entry:
		return
	traffic.call("execute_turn", self, int(info["junc"]))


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


## True while a live NPC driver owns this car: pure AI traffic that was never
## claimed by the player and whose driver was not shot out. Those cars start
## the carjack struggle minigame instead of boarding instantly (see
## player.gd start_carjack). Claimed cars (even driverless after exit) and
## driver-down wrecks board instantly.
func is_npc_occupied() -> bool:
	return not claimed and not _driver_down and driver == null


## Hold (or release) this car for the carjack struggle. While held the AI
## rail state brakes to a stop and freezes instead of driving off.
func set_carjack_held(held: bool) -> void:
	carjack_held = held
	if held:
		_tbone_boost = 0.0


func can_be_entered() -> bool:
	# Public speed/driver gate for the player's auto-enter car scan. The
	# side hug itself is checked by can_enter_from() once the walk arrives.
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
	return true


func can_enter_from(pos: Vector2) -> bool:
	# Side-hug check: player must stand alongside the body (not front/back,
	# not far away) and the car must be slow enough to grab.
	# Sliding wrecks can't be grabbed mid-slide.
	if not can_be_entered():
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


func get_enter_side_point(from_pos: Vector2, side_hint: float = 0.0) -> Vector2:
	# World stand point just outside the side of the body nearest to
	# from_pos (side_hint forces the +1/-1 local-Y side). The player's
	# auto-enter walk targets this before boarding; it sits inside
	# can_enter_from()'s side band, so the hand-off is clean and a future
	# entering animation can start from a real door-side stance.
	var half := _half_extents()
	var local := to_local(from_pos)
	var side := side_hint
	if absf(side) < 0.5:
		side = 1.0 if local.y >= 0.0 else -1.0
	# Keep the nearest longitudinal point on the door side, but never past
	# the front/rear corner where the side check stops counting.
	var along := clampf(local.x, -half.x * 0.7, half.x * 0.7)
	var stand := Vector2(along, side * (half.y + ENTER_STAND_OFFSET))
	return CityLayout.clamp_to_island(to_global(stand), CityLayout.ISLAND_MARGIN)


func enter(p: Node2D) -> void:
	driver = p
	claimed = true
	claimant = p # stays set after exit: still the player's car
	_driver_down = false # the player takes the wheel of a shot-up car fine
	_cur_speed = 0.0
	_drive_speed = 0.0
	drive_throttle = 0.0
	_steer_vel = 0.0
	_crash_t = 0.0
	_knock = Vector2.ZERO
	_free_vel = Vector2.ZERO
	_ang_vel = 0.0
	_derailed_t = 0.0
	_reset_turn_arc()
	_turn_plan = {}
	_reset_swerve()
	velocity = Vector2.ZERO


func exit_car() -> void:
	driver = null
	_cur_speed = 0.0
	_drive_speed = 0.0
	drive_throttle = 0.0
	_steer_vel = 0.0
	_crash_t = 0.0
	_ang_vel = 0.0
	_derailed_t = 0.0
	_reset_turn_arc()
	_turn_plan = {}
	_reset_swerve()
	# Keep residual knock so a wreck you jump out of can still settle.
	velocity = Vector2.ZERO


func get_exit_pos() -> Vector2:
	# Curbside drop: right of travel (+Y local), just clear of the body.
	var half := _half_extents()
	var side := Vector2(0.0, half.y + 130.0)
	var pos: Vector2 = to_global(side)
	return CityLayout.clamp_to_island(pos, CityLayout.ISLAND_MARGIN)


## Configure this car as a stolen parked car: a claimed, driverless body
## parked at an exact curb pose. The claimed branch of _physics_process runs
## it as a solid-but-shovable body until enter() hands it a driver, so no
## rail route is needed. Called once by traffic.spawn_stolen_car().
func make_stolen(pos: Vector2, yaw: float, tint: Color,
		city3d: Node3D) -> void:
	_pts = PackedVector2Array()
	_cum = PackedFloat32Array()
	_total = 0.0
	_s = 0.0
	_seg = 0
	_route_idx = -1
	_speed = 2970.0
	_cur_speed = 0.0
	_drive_speed = 0.0
	drive_throttle = 0.0
	_steer_vel = 0.0
	_dir = 1
	_lane_offset = 0.0
	_base_lane = 0.0
	_turn_merge = false
	_reset_turn_arc()
	_turn_plan = {}
	_reset_swerve()
	_cooldown_px = 0.0
	_crash_t = 0.0
	_knock = Vector2.ZERO
	_free_vel = Vector2.ZERO
	_ang_vel = 0.0
	_derailed_t = 0.0
	_driver_down = false
	claimed = true
	driver = null
	_clear_damage()
	_tint = tint
	if _sprite != null:
		_sprite.modulate = tint
	_apply_tint(tint)
	global_position = CityLayout.clamp_to_island(pos, CityLayout.ISLAND_MARGIN)
	rotation = yaw
	velocity = Vector2.ZERO
	if city3d != null and _twin != null and is_instance_valid(_twin):
		if _twin.get_parent() != city3d:
			_twin.get_parent().remove_child(_twin)
			city3d.add_child(_twin)
	_update_pose()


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
			_crash_fx(sc.get_position(), absf(closing), cc)
			_register_impact(sc.get_position(), absf(closing), cc)
			(cc as Node).call("receive_crash_impulse",
				pair[1], sc.get_position(), absf(closing), self)
		else:
			_knock_parked_if_any(cc, _knock, sc.get_position())
			if _try_knock_prop(cc, _knock, sc.get_position()):
				_knock *= 0.9
				continue
			var n2: Vector2 = sc.get_normal()
			if n2.length() > 0.5:
				n2 = n2.normalized()
				var into := n2.dot(_knock)
				if into < 0.0:
					_knock -= n2 * into * (1.0 + CRASH_RESTITUTION)
					_knock *= 0.9
					_shake_for(absf(into))
					_crash_fx(sc.get_position(), absf(into), cc)
					_register_impact(sc.get_position(), absf(into), cc)
	if _knock.length() < 30.0:
		_knock = Vector2.ZERO
	if _check_pedestrian_hits(_knock):
		_knock *= PED_HIT_KEEP
	_tick_skids_free(_knock)
	global_position = CityLayout.clamp_to_island(global_position, CityLayout.ISLAND_MARGIN)


func _drive_physics(delta: float) -> void:
	# Player input → the shared driven-car step. AI evasive swerving calls
	# _drive_step with its own throttle/steer, so both use one physics model.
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
	# Touch overlay: on foot the left stick drives (Y = throttle, X = steer);
	# in a car the driving buttons do (see mobile_controls.gd). The buttons
	# also mirror into move_vec, so prefer the explicit getters when present.
	if get_tree() != null:
		var mob: Node = get_tree().get_first_node_in_group("mobile_controls")
		if mob != null and bool(mob.get("touch_mode")):
			if mob.has_method("get_drive_steer") and mob.has_method("get_drive_throttle") \
					and bool(mob.call("is_driving")):
				throttle += float(mob.call("get_drive_throttle"))
				steer += float(mob.call("get_drive_steer"))
			else:
				var mv: Vector2 = mob.get("move_vec")
				if mv.length() > 0.12:
					throttle += -mv.y
					steer += mv.x
	# Gamepad: right trigger = accelerate, left trigger = brake/reverse,
	# left stick X = steering (screen-aligned, camera is north-up).
	for joy_id in Input.get_connected_joypads():
		var rt := clampf(Input.get_joy_axis(joy_id, JOY_AXIS_TRIGGER_RIGHT), 0.0, 1.0)
		var lt := clampf(Input.get_joy_axis(joy_id, JOY_AXIS_TRIGGER_LEFT), 0.0, 1.0)
		if rt > 0.15:
			throttle += rt
		if lt > 0.15:
			throttle -= lt
		var lx := Input.get_joy_axis(joy_id, JOY_AXIS_LEFT_X)
		if absf(lx) > 0.12:
			steer += clampf(lx, -1.0, 1.0)
		break # one driver: first connected pad owns the car
	throttle = clampf(throttle, -1.0, 1.0)
	steer = clampf(steer, -1.0, 1.0)
	drive_throttle = throttle
	_drive_step(delta, throttle, steer)


func _drive_step(delta: float, throttle: float, steer: float) -> void:
	# Arcade driving + crash slide. Throttle/brake act along the nose, but
	# the body carries a world-space velocity and a separate steering yaw
	# rate. The nose can therefore rotate faster than the velocity vector,
	# which is what makes the car drift and (on a locked high-speed turn)
	# spin out; the tires then pull the velocity around at a finite grip.
	# Contacts resolve momentum along the contact normal: the hitter keeps
	# its tangential speed and hands its normal speed to the victim — a
	# T-bone shoves the victim sideways, a head-on shares forward speed,
	# nobody teleports backward.
	_crash_t = maxf(0.0, _crash_t - delta)
	var upset := 1.0
	if _crash_t > 0.0:
		upset = 0.45
	# Engine / brakes / drag act along the nose before this frame's momentum
	# is built, so throttle is a force and not a teleport of the velocity.
	if throttle > 0.0:
		_drive_speed = move_toward(_drive_speed, DRIVE_MAX_FWD,
			DRIVE_ACCEL * upset * delta * maxf(throttle, 0.25))
	elif throttle < 0.0:
		if _drive_speed > 60.0:
			_drive_speed = move_toward(_drive_speed, 0.0,
				DRIVE_BRAKE * delta * maxf(-throttle, 0.25))
		else:
			_drive_speed = move_toward(_drive_speed, -DRIVE_MAX_REV,
				DRIVE_REVERSE_ACCEL * upset * delta * maxf(-throttle, 0.25))
	else:
		# Foot off the pedal (player coasting, or a driver shot out of the
		# seat): coast drag bleeds the drive speed down, matching the rail
		# path's _driver_down handling.
		_drive_speed = move_toward(_drive_speed, 0.0, DRIVE_DRAG * delta)
	# World velocity before the yaw step. Keeping it as one vector means a
	# body rotation never rotates momentum with it: the nose can lead the
	# true travel direction, which is the drift/spin state.
	var fwd_pre := Vector2.RIGHT.rotated(rotation)
	var vel := fwd_pre * _drive_speed + _knock
	# Crash spin rotates the body only; the car keeps sliding its old way.
	rotation += _ang_vel * delta
	_ang_vel *= exp(-SPIN_DECAY * delta)
	# Steering velocity: spool the yaw rate toward this frame's target
	# (input + speed + slip) instead of snapping the heading each frame.
	var right_pre := Vector2(-fwd_pre.y, fwd_pre.x)
	var fwd_speed := vel.dot(fwd_pre)
	var lat_speed := vel.dot(right_pre)
	var slip := _drive_slip_angle(fwd_speed, lat_speed)
	var grip_scale := _drive_grip_scale(slip)
	var yaw_target := _drive_yaw_target(steer, vel.length(), fwd_speed,
		slip, grip_scale, upset)
	var yaw_rate := DRIVE_STEER_DECEL
	if absf(yaw_target) > absf(_steer_vel):
		yaw_rate = DRIVE_STEER_ACCEL
	_steer_vel = move_toward(_steer_vel, yaw_target, yaw_rate * delta)
	if absf(_steer_vel) < 0.001:
		_steer_vel = 0.0
	rotation += _steer_vel * delta
	# Tire grip: scrub the sideways part of the velocity at the available
	# grip. A normal turn is well inside it; a full-lock turn at speed asks
	# for more lateral force than the tires have, so slip grows and feeds
	# more yaw — the car drifts, then spins all the way around. The forward
	# component is never braked here, so this never feels like a handbrake.
	var fwd := Vector2.RIGHT.rotated(rotation)
	var right := Vector2(-fwd.y, fwd.x)
	fwd_speed = vel.dot(fwd)
	lat_speed = vel.dot(right)
	slip = _drive_slip_angle(fwd_speed, lat_speed)
	grip_scale = _drive_grip_scale(slip)
	if _crash_t > 0.0:
		grip_scale *= DRIVE_GRIP_CRASH_MULT
	lat_speed = move_toward(lat_speed, 0.0,
		DRIVE_TIRE_GRIP * grip_scale * delta)
	# Keep the true forward projection (do not clamp it): during a spin the
	# nose can point well away from the travel vector, and clamping would
	# discard real momentum. The throttle above already caps drive speed.
	_drive_speed = fwd_speed
	_knock = right * lat_speed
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
				_crash_fx(sc2.get_position(), absf(closing), cc2)
				_register_impact(sc2.get_position(), absf(closing), cc2)
				(cc2 as Node).call("receive_crash_impulse",
					pair[1], sc2.get_position(), absf(closing), self)
			elif not (cc2 as Node).is_in_group("traffic_cars"):
				# Wall / building / prop: reflect into-wall part, keep the
				# tangential slide so the car glances instead of sticking.
				_knock_parked_if_any(cc2, pre_vel, sc2.get_position())
				if _try_knock_prop(cc2, pre_vel, sc2.get_position()):
					pre_vel *= 0.9
					continue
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
					_crash_fx(sc2.get_position(), absf(into2), cc2)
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
	# Walkers have no physics body, so the slide collisions above never report
	# them: overlap scan with the same bumper-drag dip as the rail path.
	if _check_pedestrian_hits(get_crash_velocity()):
		_drive_speed *= PED_HIT_KEEP
		_knock *= PED_HIT_KEEP
	_tick_skids_driven(steer)
	global_position = CityLayout.clamp_to_island(global_position, CityLayout.ISLAND_MARGIN)


func _drive_yaw_target(steer: float, speed: float, fwd_speed: float,
		slip: float, grip_scale: float, upset: float) -> float:
	# Steering target for this frame. Low-speed turns answer immediately;
	# top speed sheds a little lock so a tap is still controllable. The
	# self-align term is the tires' weathervane torque: it pulls the nose
	# toward the actual travel direction, scaled by the same grip that is
	# scrubbing the slide. It fades out at big slip, so a locked high-speed
	# turn can keep rotating into a genuine spin instead of being caught
	# halfway by an artificial stabilizer.
	if speed < 4.0:
		return 0.0
	var grip := clampf(speed / DRIVE_STEER_GRIP_SPEED, 0.0, 1.0)
	grip *= 1.0 - clampf(speed / DRIVE_MAX_FWD, 0.0, 1.0) \
		* DRIVE_STEER_TOP_FALLOFF
	var target := steer * DRIVE_TURN_RATE * grip * upset
	if fwd_speed < -DRIVE_SELF_ALIGN_DEADBAND:
		target = -target # reversing: same input turns the nose the other way
	elif fwd_speed > DRIVE_SELF_ALIGN_DEADBAND:
		target += clampf(slip * DRIVE_SELF_ALIGN,
			-DRIVE_SELF_ALIGN_MAX, DRIVE_SELF_ALIGN_MAX) * grip_scale
	return target


func _drive_slip_angle(fwd_speed: float, lat_speed: float) -> float:
	# Signed angle from the nose towards the travel vector (+ = velocity is
	# right of the nose). abs() on forward speed keeps reverse stable: a car
	# backing straight up is not "slipping" just because its velocity points
	# opposite the nose.
	return atan2(lat_speed, maxf(absf(fwd_speed), 1.0))


func _drive_grip_scale(slip: float) -> float:
	# Full grip up to the break angle, fading to DRIVE_GRIP_MIN at full
	# slide. This is the positive feedback that allows a spin: the more
	# sideways the car is, the less the tires can pull it back.
	var t := clampf((absf(slip) - DRIVE_GRIP_BREAK_ANGLE) \
		/ maxf(DRIVE_GRIP_LOSS_ANGLE - DRIVE_GRIP_BREAK_ANGLE, 0.001),
		0.0, 1.0)
	return lerpf(1.0, DRIVE_GRIP_MIN, t)


func _half_extents() -> Vector2:
	# Half-size of the 2D hitbox (length along X, width along Y). Depends
	# only on the preloaded body texture and constants, but this is asked
	# for by every gap check, swerve scan and lane-clearance step of every
	# car, so compute it once instead of two Texture2D size calls per ask.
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


func hitbox_half() -> Vector2:
	# Public footprint accessor for a neighbouring car's swerve prediction
	# (see _swerve_find_threat / _swerve_clearance).
	return _half_extents()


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


func _update_pose(snap_rotation: bool = true) -> void:
	# Teleport placement (spawn / relocate / wrap / turn): both ends out
	# of view or a junction snap, so set position directly instead of
	# sweeping the physics body across the map. Turn entry passes
	# snap_rotation = false so the heading pivots over the next frames
	# instead of popping 90 degrees in place.
	var p := _pose_at(_s)
	global_position = p[0]
	if snap_rotation:
		rotation = (p[1] as Vector2).angle()


func _fleet() -> Array:
	# Cached traffic fleet from the manager (traffic.gd caches it after each
	# spawn pass). Scanning get_children() and calling is_in_group() per
	# child from every car every frame was a large slice of the per-frame
	# traffic cost at the fleet cap. The fallback keeps cars that are
	# parented outside a Traffic manager (tests, map editor sandbox) honest.
	var p := get_parent()
	if p != null and p.has_method("traffic_cars"):
		return p.call("traffic_cars")
	var out: Array = []
	if p != null:
		for c in p.get_children():
			if c != self and c is TrafficCar \
					and (c as Node).is_in_group("traffic_cars"):
				out.append(c)
	return out


func _stop_spacing() -> float:
	# Centre-to-centre distance kept behind another car at rest: the visible
	# body length (the hitbox is shrunk, see HITBOX_SHRINK) plus half a car
	# of clear asphalt. TARGET_LENGTH is the authored body target, so this
	# stays honest even if the imported texture size or hitbox shrink moves.
	return maxf(_half_extents().x * 2.0, TARGET_LENGTH) + STOP_CLEARANCE


func _nearest_ahead() -> float:
	# Forward center-distance to the nearest traffic car ahead in this
	# car's local frame (travel heading = forward). INF when no car
	# overlaps laterally. Cars strictly behind are ignored.
	var cars := _fleet()
	if cars.is_empty():
		return INF
	var fwd := Vector2.RIGHT.rotated(rotation)
	if fwd.length() < 0.5:
		return INF
	fwd = fwd.normalized()
	var side := Vector2(-fwd.y, fwd.x)
	var half := _half_extents()
	var lookahead := _stop_spacing() + maxf(_cur_speed, _speed) * BRAKE_LOOKAHEAD + 200.0
	var lat_thresh := half.y * 2.0 + LATERAL_SLACK
	var best := INF
	for c in cars:
		if c == self or not is_instance_valid(c):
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
	# the braking zone, zero at/below the resting queue spacing. The caller
	# eases _cur_speed toward this with ACCEL / BRAKE_DECEL, giving smooth
	# braking AND gentle re-acceleration when the gap reopens.
	var f := _nearest_ahead()
	if f == INF:
		return _speed
	var desired_gap := _stop_spacing()
	var clearance := f - desired_gap
	if clearance <= 0.0:
		return 0.0
	var brake_range := maxf(300.0, _cur_speed * BRAKE_LOOKAHEAD + 200.0)
	return _speed * clampf(clearance / brake_range, 0.0, 1.0)


func _pose_overlaps_car(pose: Array) -> bool:
	# Would `pose` (pos) overlap another car right now? Used to abort a
	# split-road seam switch into an occupied spot (real junction turns use
	# the Bezier arc's test_move probe instead).
	var cars := _fleet()
	if cars.is_empty():
		return false
	var pos: Vector2 = pose[0]
	var half := _half_extents()
	var min_d := half.x * 2.0 + SEAM_CLEARANCE
	for c in cars:
		if c == self or not is_instance_valid(c):
			continue
		if pos.distance_to((c as Node2D).global_position) < min_d:
			return true
	return false


## Genuine pedestrian collision: walkers have no physics body, so
## move_and_collide / slide collisions never report them. Scan the
## `pedestrians` group for an oriented-box overlap with this car's hitbox and
## call each walker's apply_car_hit. Returns true when at least one walker
## accepted the hit (the caller dips its speed like a bumper drag).
func _check_pedestrian_hits(cvel: Vector2) -> bool:
	if get_tree() == null:
		return false
	if cvel.length() < 50.0:
		return false # parked / queued: avoidance already handles the push
	var peds := get_tree().get_nodes_in_group("pedestrians")
	if peds.is_empty():
		return false
	var half := _half_extents()
	var hit_any := false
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
		var d := ped.global_position - global_position
		if d.length_squared() > scan2:
			continue
		var local := to_local(ped.global_position)
		var pr := 55.0
		if (n as Node).has_method("soft_radius"):
			pr = float((n as Node).call("soft_radius"))
		if absf(local.x) > half.x + pr:
			continue
		if absf(local.y) > half.y + pr:
			continue
		if not (n as Node).has_method("apply_car_hit"):
			continue
		if bool((n as Node).call("apply_car_hit", global_position, cvel)):
			hit_any = true
	return hit_any


# ---------------------------------------------------------------- evasive swerve

func _reset_swerve() -> void:
	# New rails / new car / player takeover: drop the escape line, the
	# physics handoff and the cached road lanes/bounds.
	_swerve_on = false
	_swerve_phys = false
	_swerve_hold = 0.0
	_swerve_cool = 0.0
	_tbone_boost = 0.0
	# Stagger the first scan across the fleet: every car reset to 0.0 meant all
	# ~28 of them ran the O(N) threat scan on the same physics frame every
	# SWERVE_TICK, turning a per-car cost into a synchronised spike.
	_swerve_tick = SWERVE_TICK * float(get_instance_id() % 8) / 8.0
	_swerve_time = 0.0
	_lane_centers = PackedFloat32Array()
	_lane_bounds = Vector2.ZERO
	_lane_centers_route = -1
	_lane_centers_dir = 0


func _tick_swerve(delta: float) -> void:
	# Rail-side decision pass, throttled to SWERVE_TICK. A decided swerve
	# hands the car to _swerve_physics; everything after that (hold timer,
	# re-picking, returning) lives in the physics controller.
	if _swerve_cool > 0.0:
		_swerve_cool = maxf(0.0, _swerve_cool - delta)
	_swerve_tick = maxf(0.0, _swerve_tick - delta)
	if _driver_down:
		return
	if _swerve_tick > 0.0:
		return
	_swerve_tick = SWERVE_TICK
	var threat := _swerve_find_threat()
	if threat.is_empty():
		return
	# T-bone escape first: for a crossing conflict the hit is aimed at this
	# car's flank, so the way out is forward along its own rail, not a
	# lateral swerve. Only take the burst when the predicted faster path
	# actually clears the fleet; otherwise fall through to the swerve.
	if bool(threat.get("tbone", false)) and _tbone_boost_clears(threat):
		_tbone_boost = TBONE_BOOST_TIME
		return
	if _cur_speed < SWERVE_MIN_SPEED:
		# A crawling car cannot swerve usefully; it can still have taken the
		# T-bone burst above (accelerating from a stop is the whole point).
		return
	if _swerve_cool > 0.0 or _turn_merge \
			or absf(_lane_offset - _base_lane) > SWERVE_SETTLED \
			or _junction_ahead_dist() <= SWERVE_NO_JUNCTION_DIST:
		# Do not arm from a wreck still merging across lanes, or right at a
		# junction where a stopped queue is expected (junction_speed_limit
		# owns that braking).
		return
	var offset := _swerve_pick_offset(threat)
	if not is_nan(offset):
		_begin_swerve(offset)


func _begin_swerve(offset: float) -> void:
	# Hand the car from the rails to the driven-car physics. The pose and
	# velocity are continuous (pose is already the rail pose, drive speed is
	# the rail speed along the nose), so the handoff is invisible; the AI
	# controller then steers toward the escape line using the same yaw
	# inertia + tire grip the player feels.
	_swerve_on = true
	_swerve_phys = true
	_swerve_offset = offset
	_swerve_hold = SWERVE_HOLD
	# A swerve supersedes any T-bone burst: the car is leaving the rails.
	_tbone_boost = 0.0
	# Off the rails the cooldown only spaces out mid-manoeuvre re-picks; a
	# fast closer must be able to abandon a blocked line well before 1 s.
	_swerve_cool = SWERVE_REPICK
	_swerve_time = 0.0
	_turn_merge = false
	_drive_speed = clampf(_cur_speed, 0.0, DRIVE_MAX_FWD)
	_knock = Vector2.ZERO
	_steer_vel = 0.0
	_ang_vel = 0.0
	_free_vel = Vector2.ZERO
	_derailed_t = 0.0
	_crash_t = 0.0
	velocity = Vector2.RIGHT.rotated(rotation) * _drive_speed


func _swerve_physics(delta: float) -> void:
	# Genuine evasion: stay on the player-like drive model until the car is
	# back on its own lane and aligned, then re-rail without a snap. The
	# threat scan keeps running here so a new car in the escape line can
	# force a different line mid-manoeuvre.
	if _pts.size() < 2 or _total <= 0.0:
		_reset_swerve()
		return
	_swerve_time += delta
	if _swerve_time >= SWERVE_MAX_TIME:
		# Safety valve: a wedged or endlessly re-threatened manoeuvre must
		# not leave the car outside the rail system forever.
		_swerve_rerail()
		return
	_swerve_tick = maxf(0.0, _swerve_tick - delta)
	if _swerve_cool > 0.0:
		_swerve_cool = maxf(0.0, _swerve_cool - delta)
	if _driver_down:
		# Shot mid-swerve: no new decisions, just straighten/coast back.
		_swerve_hold = 0.0
	elif _swerve_hold > 0.0:
		_swerve_hold = maxf(0.0, _swerve_hold - delta)
	if not _driver_down and _swerve_tick <= 0.0:
		_swerve_tick = SWERVE_TICK
		var threat := _swerve_find_threat()
		if not threat.is_empty():
			_swerve_hold = SWERVE_HOLD
			var snap := _swerve_snapshot()
			var horizon := SWERVE_HORIZON
			if bool(threat.get("player", false)):
				horizon = maxf(horizon,
					float(threat.get("t", horizon)))
			if _swerve_cool <= 0.0 \
					and _swerve_clearance(_swerve_offset, snap,
						horizon) < SWERVE_MARGIN:
				var next := _swerve_pick_offset(threat, snap)
				if not is_nan(next):
					_swerve_offset = next
					_swerve_cool = SWERVE_REPICK
		elif _swerve_hold <= 0.0 \
				and _swerve_clearance(_base_lane) < SWERVE_MARGIN:
			# Own lane still occupied: stay on the escape line a bit longer
			# instead of steering into the car beside us.
			_swerve_hold = SWERVE_TICK * 2.0
	var goal := _swerve_offset if _swerve_hold > 0.0 else _base_lane
	var steer := _swerve_steer_to(goal)
	# A driver shot mid-swerve has no throttle and no brakes: feed the drive
	# model a neutral pedal, which (see _drive_step) adds nothing and lets
	# coast drag slow the car while it steers back onto its rail.
	var throttle := 0.0
	if not _driver_down:
		var want := _speed
		# Escaping keeps momentum (a brake-to-zero swerve would stop short of
		# clearing the lane); returning uses the normal gap keeper fully.
		var gap := _gap_target_speed()
		if _swerve_hold > 0.0:
			want = maxf(gap, _speed * SWERVE_ESCAPE_SPEED_SCALE)
		else:
			want = minf(want, gap)
		var traffic := get_parent()
		if traffic != null and traffic.has_method("junction_speed_limit"):
			want = minf(want, float(traffic.call("junction_speed_limit", self)))
		throttle = clampf((want - _drive_speed) / SWERVE_THROTTLE_GAIN,
			-1.0, 1.0)
	_drive_step(delta, throttle, steer)
	_cur_speed = clampf(_drive_speed, 0.0, _speed)
	_sync_rail_shadow()
	# Re-rail only from the own line and nearly aligned; route ends hand
	# back immediately so the normal wrap/route-link logic takes over.
	if _s <= 1.0 or _s >= _total - 1.0:
		_swerve_rerail()
		return
	if _swerve_hold > 0.0:
		return
	var pose := _pose_at(_s)
	var travel: Vector2 = pose[1]
	var err := absf(wrapf(travel.angle() - rotation, -PI, PI))
	if absf(_lane_offset - _base_lane) <= SWERVE_RAIL_TOL \
			and err <= SWERVE_ALIGN_TOL \
			and _swerve_clearance(_base_lane) >= SWERVE_MARGIN:
		_swerve_rerail()


func _swerve_steer_to(goal: float) -> float:
	# Pure pursuit: aim at the road a fraction of a second ahead, at the
	# escape line's lateral offset, and steer by the angle to it. The drive
	# model turns that input into a yaw rate with inertia, and the tires
	# limit how hard the resulting path can bend.
	var speed := maxf(absf(_drive_speed), 200.0)
	var look := clampf(speed * SWERVE_LOOKAHEAD_TIME,
		SWERVE_LOOKAHEAD_MIN, SWERVE_LOOKAHEAD_MAX)
	var s_ahead := clampf(_s + float(_dir) * look, 0.0,
		maxf(_total - 1.0, 0.0))
	var seg_save := _seg
	var pose := _pose_at(s_ahead)
	_seg = seg_save
	var travel: Vector2 = pose[1]
	var raw_right := Vector2(-travel.y, travel.x) * float(_dir)
	var center: Vector2 = (pose[0] as Vector2) - raw_right * _lane_offset
	var target := center + raw_right * goal
	var to := target - global_position
	var err := 0.0
	if to.length_squared() >= 400.0:
		err = wrapf(to.angle() - rotation, -PI, PI)
	var steer := clampf(err * SWERVE_STEER_GAIN, -SWERVE_STEER_MAX,
		SWERVE_STEER_MAX)
	# Nose-in inertia can overshoot the chosen line. While escaping, nudge
	# the wheel back if the physical offset leaves the drivable band (toward
	# the centre line / median or the curb); returning to _base_lane is
	# exempt so a pre-existing lane centre stays reachable.
	if _swerve_hold > 0.0 and _lane_bounds.y > _lane_bounds.x:
		var corr := 0.0
		if _lane_offset < _lane_bounds.x:
			corr = _lane_bounds.x - _lane_offset
		elif _lane_offset > _lane_bounds.y:
			corr = _lane_bounds.y - _lane_offset
		if corr != 0.0:
			steer = clampf(steer + corr * SWERVE_BOUND_GAIN * float(_dir),
				-SWERVE_STEER_MAX, SWERVE_STEER_MAX)
	return steer


func _sync_rail_shadow() -> void:
	# Keep _s and _lane_offset tracking the physical pose while off-rails,
	# so the threat scan, junction lookup and re-rail all use reality. The
	# search is local (the car moves < ~100 px per frame), so this stays a
	# handful of segment projections instead of a whole-route walk.
	if _pts.size() < 2 or _total <= 0.0:
		return
	_pose_at(_s)
	var seg0 := _seg
	var lo := maxi(0, seg0 - 4)
	var hi := mini(_pts.size() - 2, seg0 + 5)
	var best_d := INF
	var best_i := seg0
	var best_s := _s
	var best_q := global_position
	var best_t := Vector2.RIGHT
	for i in range(lo, hi + 1):
		var a := _pts[i]
		var b := _pts[i + 1]
		var q := Geometry2D.get_closest_point_to_segment(global_position, a, b)
		var d := global_position.distance_squared_to(q)
		if d >= best_d:
			continue
		best_d = d
		best_i = i
		best_q = q
		var dvec := b - a
		var seg_len := dvec.length()
		if seg_len > 0.001:
			best_t = dvec / seg_len
			var t := clampf((q - a).dot(dvec) / (seg_len * seg_len), 0.0, 1.0)
			best_s = float(_cum[i]) + t * seg_len
	_s = clampf(best_s, 0.0, maxf(_total - 1.0, 0.0))
	_seg = best_i
	var right := Vector2(-best_t.y, best_t.x)
	_lane_offset = (global_position - best_q).dot(right)


func _swerve_rerail() -> void:
	# Rejoin the rails exactly where the car is: the nearest rail frame is
	# the new _s, the current displacement becomes _lane_offset, and the
	# normal rail step aligns the heading. No lateral teleport; the residual
	# offset is inside SWERVE_RAIL_TOL so the merge is a quick settle.
	var vel := Vector2.RIGHT.rotated(rotation) * _drive_speed + _knock
	var s := _s
	var off := _lane_offset
	var travel := (_pose_at(s)[1] as Vector2).normalized()
	var fwd_speed := clampf(vel.dot(travel), 0.0, _speed)
	_reset_swerve()
	_s = clampf(s, 0.0, maxf(_total - 1.0, 0.0))
	_lane_offset = clampf(off, -MAX_OFFROAD, MAX_OFFROAD)
	_cur_speed = fwd_speed
	_drive_speed = 0.0
	_knock = Vector2.ZERO
	_steer_vel = 0.0
	_ang_vel *= 0.3
	_free_vel = Vector2.ZERO
	_derailed_t = 0.0
	_turn_merge = true # settle the residual offset at the faster turn rate
	_seg = 0
	_cooldown_px = maxf(_cooldown_px, 300.0)
	_swerve_cool = SWERVE_COOLDOWN * 0.5
	_update_pose(false)


func _swerve_snapshot() -> Array:
	# One pose/velocity/footprint snapshot of the fleet per decision.
	var cars := _fleet()
	if cars.is_empty():
		return []
	var snap: Array = []
	for c in cars:
		if c == self or not is_instance_valid(c):
			continue
		var other := c as TrafficCar
		snap.append([other.global_position, other.travel_velocity(),
			other.rotation, other.hitbox_half()])
	return snap


func _swerve_find_threat() -> Dictionary:
	# Predict the closest approach of every nearby car under constant
	# heading + speed, and test the pair as two oriented boxes at that
	# instant. A predicted overlap only becomes a swerve threat when the
	# conflict is not simply a follow-the-leader case the existing gap
	# keeper can brake out of: for a mostly-ahead conflict the closing
	# speed must need more than SWERVE_BRAKE_FRACTION of BRAKE_DECEL over
	# the free bumper gap; a crossing / side-on conflict swerves at once.
	# The returned threat flags a roughly perpendicular conflict as
	# "tbone", which _tick_swerve tries to escape by accelerating before
	# falling back to the lateral swerve.
	var cars := _fleet()
	if cars.is_empty():
		return {}
	var my_vel := travel_velocity()
	var half := _half_extents()
	var fwd := Vector2.RIGHT.rotated(rotation)
	var best := {}
	var best_t := INF
	for c in cars:
		if c == self or not is_instance_valid(c):
			continue
		var other := c as TrafficCar
		# A threat from the player's ride (driven or parked) gets the longer
		# look-ahead and the aggressive evasion below: the player can close
		# much faster than traffic and will not brake for us. AI-vs-AI keeps
		# the conservative horizon so ordinary traffic does not start
		# dodging every predicted curve convergence.
		var player_threat := other.is_claimed()
		var detect_horizon := SWERVE_DETECT_HORIZON if player_threat \
			else SWERVE_HORIZON
		var rel := other.global_position - global_position
		var ovel := other.travel_velocity()
		var rv := ovel - my_vel
		var rv_len := rv.length()
		if rv_len < 1.0:
			continue
		# Cheap range gate: no pair can close farther than one horizon of
		# relative travel plus the fixed pad in that time.
		var reach := SWERVE_SCAN_PAD + rv_len * detect_horizon
		if rel.length_squared() > reach * reach:
			continue
		var tca := clampf(-rel.dot(rv) / (rv_len * rv_len), 0.0,
			detect_horizon)
		var ohalf := other.hitbox_half()
		var gap := _obb_gap(global_position, rotation, half,
			other.global_position + rv * tca, other.rotation, ohalf)
		if gap > SWERVE_MARGIN:
			continue
		if tca >= best_t:
			continue
		var can_brake := false
		if player_threat:
			var to_other := fwd
			if rel.length() > 1.0:
				to_other = rel / rel.length()
			# Only a car we are actually following — ahead of us AND
			# travelling roughly our way — can be handled by the forward
			# gap keeper's braking. A rear-end threat is behind us (braking
			# makes it worse) and oncoming traffic keeps closing whatever we
			# do, so both must swerve as soon as they are predicted.
			var ahead := to_other.dot(fwd) > 0.75
			var same_dir := ovel.length() < 1.0 \
				or ovel.dot(fwd) > 0.35 * ovel.length()
			can_brake = ahead and same_dir
		else:
			# AI traffic: preserve the original follow-the-leader rule so a
			# normal queue is still shed by braking.
			can_brake = absf((rel / maxf(rel.length(), 1.0)).dot(fwd)) > 0.75
		if can_brake:
			var free_gap := maxf(rel.length() - half.x - ohalf.x, 10.0)
			var need := rv_len * rv_len / (2.0 * free_gap)
			if need <= BRAKE_DECEL * SWERVE_BRAKE_FRACTION:
				continue
		# Crossing conflict: the other car's heading is roughly perpendicular
		# to ours, so a predicted overlap is aimed across this car's body — a
		# T-bone. Whether speeding up actually escapes it is proven by
		# _tbone_boost_clears before the burst is armed.
		var tbone := false
		var ofwd := Vector2.RIGHT.rotated(other.rotation)
		if absf(fwd.dot(ofwd)) < TBONE_PERP_DOT:
			tbone = true
		best_t = tca
		best = {"car": other, "rel": rel, "t": tca,
			"player": player_threat, "tbone": tbone}
	return best


func _swerve_pick_offset(threat: Dictionary,
		snap: Array = []) -> float:
	# Escape lines are not restricted to lane centres: any offset in the
	# road's drivable band is fair game, which is what a real swerve does on
	# a narrow street with no spare lane. Lane centres are added as natural
	# destinations, then the candidate the prediction says is clear of every
	# car wins (clearance scores above the shortest move; ties break away
	# from the threat / towards the curb). If nothing fully clears an
	# imminent hit, the roomiest line is taken as a best effort instead of
	# holding the lane. Never two-lane dive: the distance term keeps the
	# move as small as the clearance allows.
	_refresh_lane_centers()
	var candidates: Array = []
	var has_band := _lane_bounds.y > _lane_bounds.x
	if has_band:
		var steps := 6
		for i in range(steps + 1):
			candidates.append(lerpf(_lane_bounds.x, _lane_bounds.y,
				float(i) / float(steps)))
	for c in _lane_centers:
		# A legal lane centre outside the band (e.g. a highway lane that
		# already clips the median) is not an escape destination.
		if has_band and (float(c) < _lane_bounds.x
				or float(c) > _lane_bounds.y):
			continue
		candidates.append(c)
	if candidates.is_empty():
		return NAN
	if snap.is_empty():
		snap = _swerve_snapshot()
	var lateral := 0.0
	var rel: Vector2 = threat.get("rel", Vector2.ZERO)
	var tangent := Vector2.RIGHT.rotated(rotation)
	if tangent.length() > 0.5:
		# _lane_offset is on the raw route right axis, which flips for
		# reverse travel; compare the threat on the same axis.
		var raw_right := Vector2(-tangent.y, tangent.x) * float(_dir)
		lateral = rel.dot(raw_right)
	var best := NAN
	var best_score := -INF
	var fallback := NAN
	var fallback_score := -INF
	var fallback_clear := -INF
	var player_threat := bool(threat.get("player", false))
	# Player threats get the longer validation so the line clears until the
	# player's car is actually past; AI-vs-AI keeps the base horizon.
	var horizon := SWERVE_HORIZON
	if player_threat:
		horizon = maxf(SWERVE_HORIZON,
			float(threat.get("t", SWERVE_HORIZON)))
	for c in candidates:
		var d := absf(float(c) - _lane_offset)
		if d < SWERVE_MIN_SHIFT:
			continue # not enough of a move to help
		var clear := _swerve_clearance(float(c), snap, horizon)
		var away := 0.0
		if absf(lateral) > 1.0 \
				and signf(float(c) - _lane_offset) != signf(lateral):
			away = SWERVE_AWAY_BIAS
		elif absf(lateral) <= 1.0 \
				and absf(float(c)) > absf(_lane_offset):
			away = 20.0 # dead-ahead threat: prefer the curb side
		if player_threat:
			# Best-effort line: on a narrow street no offset may fully
			# clear a bumper-to-bumper hit, but the roomiest line still
			# dodges most of the overlap. Keep it in case the hit is
			# already imminent.
			var fb := clear + away * 0.5
			if fb > fallback_score:
				fallback_score = fb
				fallback_clear = clear
				fallback = float(c)
		if clear < SWERVE_MARGIN + 10.0:
			continue
		# Against the player, clearance is weighted above the shortest move:
		# a slightly longer shift that leaves more room is exactly what
		# dodging a fast, oncoming or rear-ending player needs. AI-vs-AI
		# keeps the old minimal-shift preference.
		var score := -d + clampf(clear, 0.0, 300.0) \
			* (0.35 if player_threat else 0.2) + away
		if score > best_score:
			best_score = score
			best = float(c)
	if not is_nan(best):
		return best
	if not is_nan(fallback) \
			and player_threat \
			and float(threat.get("t", INF)) <= SWERVE_FALLBACK_T \
			and fallback_clear > _swerve_clearance(_lane_offset, snap,
				horizon) + 5.0:
		# Nothing fully clears the predicted hit and it is too close to
		# brake out of: take the clearest line instead of holding the lane.
		return fallback
	return NAN


func _swerve_clearance(offset: float, snap: Array = [],
		horizon: float = SWERVE_HORIZON) -> float:
	# Worst body gap over `horizon` if the car moved onto `offset`: samples
	# the constant-velocity trajectory at a few instants, blending the
	# lateral move over SWERVE_MANEUVER_TIME so the path the car actually
	# takes is tested (not a sideways teleport), and tests every nearby
	# car's predicted box. Positive means clear by that many px; INF means
	# nothing is anywhere near. Callers pass the threat's own time to
	# collision (which can be longer than SWERVE_HORIZON) so the escape
	# line is validated until the threat is actually past, not only until
	# the short clearance horizon.
	#
	# The fleet is snapshotted once per decision/check (not per sample
	# step), so a candidate sweep pays one pose/velocity/half pass.
	if snap.is_empty():
		snap = _swerve_snapshot()
	if snap.is_empty():
		return INF
	var my_vel := travel_velocity()
	var half := _half_extents()
	var tangent := Vector2.RIGHT.rotated(rotation)
	var raw_right := Vector2(-tangent.y, tangent.x) * float(_dir)
	var shift := raw_right * (offset - _lane_offset)
	var worst := INF
	var steps := 4
	for i in range(steps + 1):
		var t := horizon * float(i) / float(steps)
		var k := clampf(t / SWERVE_MANEUVER_TIME, 0.0, 1.0)
		var p := global_position + my_vel * t + shift * k
		for e in snap:
			var op: Vector2 = (e[0] as Vector2) + (e[1] as Vector2) * t
			if p.distance_squared_to(op) > 64000000.0: # 8000 px
				continue
			worst = minf(worst, _obb_gap(p, rotation, half, op,
				float(e[2]), e[3] as Vector2))
	return worst


func _tbone_boost_clears(threat: Dictionary) -> bool:
	# Does flooring it actually pull this car out of the predicted hit?
	# Compare the whole-fleet clearance of the faster rail path (including
	# the burst's acceleration ramp) against staying at the current speed
	# over the same horizon. Only a path that fully clears every car by the
	# standard margin is worth overriding the junction yield for; if the
	# crossing car is in front of the nose, speeding up makes the overlap
	# worse and this returns false, leaving the normal swerve decision.
	var snap := _swerve_snapshot()
	if snap.is_empty():
		return false
	var horizon := maxf(SWERVE_HORIZON,
		float(threat.get("t", SWERVE_HORIZON)) + 0.2)
	# Simulate only a speed the rail step could actually reach. The burst
	# only fires with the lane ahead clear (the gap keeper at cruise) and
	# yields to the crosswalk like any other speed target. The junction
	# yield is the one cap deliberately overridden.
	if _gap_target_speed() < _speed:
		return false
	var top_speed := minf(DRIVE_MAX_FWD, _speed * TBONE_BOOST_SPEED_SCALE)
	var parent := get_parent()
	if parent != null and parent.has_method("crosswalk_speed_limit"):
		top_speed = minf(top_speed,
			float(parent.call("crosswalk_speed_limit", self)))
	if top_speed <= _cur_speed + 60.0:
		return false
	var boosted := _tbone_clearance(snap, top_speed, horizon)
	if boosted < SWERVE_MARGIN:
		return false
	# Same sample grid for the coasting path, so the comparison is direct.
	return boosted > _tbone_clearance(snap, _cur_speed, horizon) \
		+ TBONE_CLEAR_GAIN


func _tbone_clearance(snap: Array, top_speed: float,
		horizon: float) -> float:
	# Clearance of this car's own rail path while accelerating from its
	# current speed toward top_speed at TBONE_BOOST_ACCEL, sampled against
	# the fleet snapshot. Straight-line along the current heading over the
	# short burst, the same approximation the swerve clearance uses.
	var fwd := Vector2.RIGHT.rotated(rotation)
	var v0 := _cur_speed
	var ramp := maxf(top_speed - v0, 0.0) / TBONE_BOOST_ACCEL
	var half := _half_extents()
	var worst := INF
	var steps := 8
	for i in range(steps + 1):
		var t := horizon * float(i) / float(steps)
		var dist := 0.0
		if t <= ramp:
			dist = v0 * t + 0.5 * TBONE_BOOST_ACCEL * t * t
		else:
			dist = v0 * ramp + 0.5 * TBONE_BOOST_ACCEL * ramp * ramp \
				+ top_speed * (t - ramp)
		var p := global_position + fwd * dist
		for e in snap:
			var op: Vector2 = (e[0] as Vector2) + (e[1] as Vector2) * t
			if p.distance_squared_to(op) > 64000000.0: # 8000 px
				continue
			worst = minf(worst, _obb_gap(p, rotation, half, op,
				float(e[2]), e[3] as Vector2))
	return worst


func _obb_gap(a_pos: Vector2, a_rot: float, a_half: Vector2,
		b_pos: Vector2, b_rot: float, b_half: Vector2) -> float:
	# Separating-axis gap between two rotated rectangles: positive = clear
	# by at least that distance, negative = overlapping. The two bodies'
	# four axes are enough for 2D OBBs, and the largest per-axis gap is the
	# SAT separation when the pair is clear. Unrolled: the array-of-axes
	# loop allocated a 4-element Array per call, and every swerve decision
	# runs this ~10x per other car.
	var af := Vector2.RIGHT.rotated(a_rot)
	var aside := Vector2(-af.y, af.x)
	var bf := Vector2.RIGHT.rotated(b_rot)
	var bside := Vector2(-bf.y, bf.x)
	var d := b_pos - a_pos
	var afbf := absf(af.dot(bf))
	var afbs := absf(af.dot(bside))
	var asbf := absf(aside.dot(bf))
	var asbs := absf(aside.dot(bside))
	var best := absf(af.dot(d)) - a_half.x \
		- (afbf * b_half.x + afbs * b_half.y)
	best = maxf(best, absf(aside.dot(d)) - a_half.y \
		- (asbf * b_half.x + asbs * b_half.y))
	best = maxf(best, absf(bf.dot(d)) \
		- (afbf * a_half.x + asbf * a_half.y) - b_half.x)
	best = maxf(best, absf(bside.dot(d)) \
		- (afbs * a_half.x + asbs * a_half.y) - b_half.y)
	return best


func _junction_ahead_dist() -> float:
	# Distance to the next junction on this road; used to keep new swerves
	# out of the approach/box where a stopped queue is normal.
	var traffic := get_parent()
	if traffic == null or not traffic.has_method("next_junction_info"):
		return INF
	var info: Dictionary = traffic.call("next_junction_info", self)
	if info.is_empty():
		return INF
	return float(info.get("dist", INF))


func _refresh_lane_centers() -> void:
	# Cache the legal lane centres and the drivable lateral band for the
	# current route + travel direction; traffic owns the road maths so
	# placement, turns and swerving agree.
	if _lane_centers_route == _route_idx and _lane_centers_dir == _dir \
			and (not _lane_centers.is_empty() \
				or _lane_bounds.y > _lane_bounds.x):
		return
	_lane_centers_route = _route_idx
	_lane_centers_dir = _dir
	_lane_centers = PackedFloat32Array()
	_lane_bounds = Vector2.ZERO
	var parent := get_parent()
	if parent != null and parent.has_method("legal_lane_offsets"):
		_lane_centers = parent.call("legal_lane_offsets", _route_idx, _dir)
	if parent != null and parent.has_method("swerve_bounds"):
		_lane_bounds = parent.call("swerve_bounds", _route_idx, _dir)
	if _lane_centers.is_empty() and not (_lane_bounds.y > _lane_bounds.x):
		_lane_centers.append(_base_lane)
