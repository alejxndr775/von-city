extends Node2D
## One REDNECK pedestrian NPC.
##
## The city is a 2D gameplay/3D visual split (see AGENTS.md): this node is
## the 2D logic/visual-state model and ActorMirror3D renders it as a flat,
## shadow-casting quad under City3D, exactly like the player and traffic cars.
##
## Assets sampled from `assets/actors/REDNECK1-*.svg` (body + head) plus the
## player's `hands-L/R.svg`, which are glued to the body's shoulder tips and
## swing fore/aft with the walk (same rest anchors and sway as the unarmed
## `player.gd` render pass). While brawling (`STATE_BRAWL`) both hands swap to
## the closed `hands-L/R-FIST.svg` art and pop over the body so the jab reads. The walk cycle otherwise uses the same torso/head
## bob as `player.gd`.
##
## Route state (built by pedestrians.gd, read-only here):
##   route = {pts, cum, len, width, hw, off, sw, sidewalk, layer, zebras, blocks}
##     pts/cum  sampled road centerline + cumulative arc lengths
##     off      lateral distance from the centerline to the sidewalk center
##              (matches city_3d.gd: width/2 + ROAD_SHOULDER + SIDEWALK_GAP
##              + sidewalk_w*1.25/2)
##     sw       the raised strip width (sidewalk_w*1.25, same strips)
##     zebras   [{s, center, u}] crossings of THIS road (u = lateral axis)
##     blocks   [{a, b}] arc ranges covered by a crossing road's asphalt; the
##              raised sidewalk is gapped there, so walkers turn back by
##              crossing at the curb unless a zebra (outside the block, or just
##              inside it) lets them turn back sooner.
## `s` is the arc position along the centerline; `side` is +1 = the raised
## strip on +u (right of the path tangent) and -1 = the strip on -u,
## matching city_3d.gd. `_lane` is the walker's own offset toward its right
## (outward, away from the roadway), so same-direction walkers spread over
## the right half of the strip instead of single-filing its centerline.
##
## Keep-right rule: a walker always uses the sidewalk on its own right, so
## `side` and `dir_sign` always agree (`side == +1` walks along +tangent,
## `side == -1` along -tangent). Turning back therefore means crossing to the
## opposite strip (see `_reverse()` and `_advance_cross()`), never a U-turn
## in place, so both sidewalks stay populated with one-way pedestrian flow.
## Within its strip the walker keeps to the right half (`_lane`, see
## `_roll_lane()`). One-sided roads (`sidewalk` left/right) have no opposite
## strip and are the only case that paces back along the same sidewalk.
##
## Head look-at: each walker periodically asks the shared PedestrianInterest
## scorer (owned by pedestrians.gd) for the most interesting thing around it —
## a wreck, an off-road car, passing traffic, a building or an empty slab —
## and eases its head toward that point while holding the glance for a beat.
## Standing walkers also swivel the torso a little; walking ones only turn the
## head and keep the body on the sidewalk tangent. A car target is re-read
## every frame, so the head tracks the pass instead of a frozen snapshot.
##
## Traffic dodge: while walking, waiting, crossing or fleeing, the walker also
## checks the manager's fast-car feed for a car on a collision course inside its
## facing cone. If one is about to hit it, it drops what it is doing, dashes
## sideways off the predicted path and then walks back onto the nearest
## sidewalk (see _scan_traffic / _advance_dodge). This is a reflex: bravery has
## no say in it, and it never starts a panic run.
##
## Retaliation (see pedestrians.hear_gunshot): HIGH-bravery walkers stop and
## pull a pistol instead of running. They stand their ground, turn the torso on
## the player, show the shared `arms-pistol.svg` held pose (the normal hands
## hide) and fire pistol bullets aimed at where the target was a moment ago
## (see SHOOT_AIM_LAG), with a little spread. Hostility is permanent: there is
## no give-up timer and no out-of-range surrender — once the player leaves
## shooting range the walker pursues it at chase speed (see _chase_target), and
## the fight ends only when the shooter or the target dies. A player round does
## not disarm them; it only brings their death closer. A sustained gun aim (see
## _scan_aim_intimidation) earns the same answer: HIGH walkers also draw after
## AIM_INTIMIDATE_TIME of continuous pistol/AK aim.
## The gun arm is a normal sprite under BodyPivot, so ActorMirror3D renders it
## exactly like the body/head quads (and the muzzle flash gets the additive
## pass by name). The bullet itself is the same Bullet2D the player fires,
## flagged hostile so its impact harms the player instead of just denting a
## wall or car.
##
## Bravery (rolled per spawn, see _roll_bravery): a walker reacts to violence
## according to its nerve. LOW always bolts (gunfire or fists). MED runs from
## gunfire but stands and brawls when merely punched. HIGH fights back with
## whatever is at hand — a pistol against gunfire or a sustained gun aim, fists
## against a punch. A shooter never gives up: it pursues until it or the target
## dies (see _chase_target); a brawler still wins when the player escapes its
## leave range. When health falls below `low_health_frac` a walker loses one
## point of bravery (MED -> LOW, which turns a brawl into a run); HIGH never
## loses nerve and fights to the death.
##
## Health: every walker has `max_health` and takes scaled bullet damage and
## player punch damage. At zero it pops out (the node frees itself), so the pedestrian group is the complete "someone a bullet or fist
## can hit" set rather than only active shooters.

const ActorMirror := preload("res://actor_3d.gd")
const Bullet := preload("res://bullet.gd")
const TEX_BODY: Texture2D = preload("res://assets/actors/REDNECK1-body.svg")
const TEX_HEAD: Texture2D = preload("res://assets/actors/REDNECK1-head.svg")
const TEX_HANDS_L: Texture2D = preload("res://assets/actors/hands-L.svg")
const TEX_HANDS_R: Texture2D = preload("res://assets/actors/hands-R.svg")
const TEX_HANDS_L_FIST: Texture2D = preload("res://assets/actors/hands-L-FIST.svg")
const TEX_HANDS_R_FIST: Texture2D = preload("res://assets/actors/hands-R-FIST.svg")
const TEX_ARMS: Texture2D = preload("res://assets/actors/arms-pistol.svg")
const TEX_FIRE: Texture2D = preload("res://assets/actors/fire.svg")
const TEX_PISTOL: AudioStream = preload("res://assets/actors/pistol.wav")

# Hand rest pose, matching the unarmed player (see player.gd _update_render):
# hands sit on the body's lateral tips, tucked in by HANDS_REST_SIDE, and
# swing fore/aft by up to HANDS_SWAY px at full walk speed (L and R in
# counter-phase).
const HANDS_REST_SIDE := -8.0
const HANDS_SWAY := 30.0
## Walking walkers glance, they do not stare sideways: the head range shrinks
## while the legs are moving and opens up again when they stop.
const HEAD_WALK_YAW_SCALE := 0.7

const STATE_WALK := "walk"
const STATE_WAIT := "wait"
const STATE_CROSS := "cross"
## Panic run (see panic_from): a walker that heard / was shot at runs along
## the sidewalk away from the shot for a few seconds, crossing a junction's
## side street on its zebra to keep going instead of holding the curb. This is
## the one deliberate exception to the keep-right rule (dir_sign may disagree
## with side while fleeing), because running away matters more than one-way
## flow.
const STATE_FLEE := "flee"
## Armed retaliation (see the header comment): stands still, faces the player
## and fires until the hostility timer expires / the target leaves range.
const STATE_SHOOT := "shoot"
## Fist fight (see _start_brawl): holds its ground, turns on the player and
## throws a punch whenever the player is within brawl_range. MED walkers use
## this when punched; HIGH walkers use it too and never lose their nerve.
const STATE_BRAWL := "brawl"
## Traffic dodge (see _scan_traffic): a fast car that the walker can see is
## going to hit it (the player's car, a swerving AI car or a sliding wreck).
## The walker dashes off the car's predicted path, then steps back onto the
## nearest sidewalk and resumes whatever it was doing. This is a reflex, not a
## panic run: it does not need bravery and does not change the walker's nerve.
const STATE_DODGE := "dodge"
const FLEE_SPEED_MULT_MIN := 1.9
const FLEE_SPEED_MULT_MAX := 2.4
## A shooter roughly beside the road leaves almost no tangential component
## for the escape direction. Below this many px of along-route separation the
## walker keeps its current heading instead of flipping on per-shot noise.
const FLEE_DIRECTION_DEADZONE := 250.0
## Last-threat memory (see panic_from / _advance_flee): a fleeing walker runs
## until it is this far (px, Euclidean) from the stored threat position,
## not just until a short timer lapses. Covers gunfire, blasts and the live
## player alike, so a chaser cannot wait out a 3 s burst.
const FLEE_SAFE_DIST := 6000.0
## Hard cap on one panic run (s): a cornered walker with no side-street zebra
## holds the curb instead of reversing toward the threat, and a static blast
## never moves away — without a cap either could hold FLEE forever.
const FLEE_MAX_TIME := 30.0
## Extension quantum (s) while still inside FLEE_SAFE_DIST once the entry
## burst lapses. Keeps the run going without re-rolling speed.
const FLEE_EXTEND_STEP := 0.5

## Traffic dodge tuning (see _scan_traffic / _begin_dodge). The scan is
## throttled and staggered (reseeded per walker in reseat), because a car's
## velocity changes slowly and a whole fleet re-scan every frame is wasteful.
const DODGE_SCAN_HZ := 9.0
## Below this the car is not "speeding" enough to spook a walker: ordinary
## traffic brakes at crossings and creeps past, only a real rush forces a dodge.
const DODGE_MIN_CAR_SPEED := 1400.0
## Only react to an impact this soon. Long enough to step off the path of a
## player car at full speed, short enough that parked/passing traffic is ignored.
const DODGE_HORIZON := 1.3
## Facing cone (cosine of the half-angle, ~81 deg) shared by the body and the
## current head gaze: a car behind the walker is not "in view".
const DODGE_FOV_COS := 0.15
## Waiting at / walking a crossing the walker is watching for traffic, and the
## cars on the road it is crossing arrive at ~90 deg from its facing. Open the
## awareness cone to both sides there (cos ~110 deg); a car behind is still out.
const DODGE_FOV_COS_CROSS := -0.34
## Body radius used for the predicted-miss test, plus the safety margin the
## dodge aims to open between the walker and the car's swept side.
const PED_CLEAR_RADIUS := 50.0
const DODGE_MARGIN := 90.0
## The dash: a multiple of walk speed, clamped so the step is readable but
## never a teleport.
const DODGE_SPEED_MULT := 3.6
const DODGE_MIN_DIST := 200.0
const DODGE_MAX_DIST := 560.0
## Quiet period after a dodge so one passing car cannot make a walker pace
## back and forth through the same threat.
const DODGE_COOLDOWN := 2.2
## Slow/static car avoidance (see _update_sidewalk_avoid / _update_cross_avoid):
## walkers also notice stopped and slow cars (parked rows, queued traffic, a
## player-parked car on the sidewalk) and the on-foot player that the fast-car
## dodge ignores, and step around them instead of clipping through. The scan
## is throttled like the dodge; the offset eases every frame so the detour
## reads as a sidestep.
const AVOID_SCAN_HZ := 8.0
const AVOID_LOOKAHEAD := 650.0
const AVOID_SHIFT := 280.0
const AVOID_MARGIN := 90.0
const AVOID_EASE_RATE := 900.0
const CROSS_AVOID_SHIFT := 300.0
const CROSS_WAIT_MAX := 4.0
const AVOID_CLEAR_SCANS := 2
## How long a walker holds the curb before giving up on a blocked sidewalk.
## _pick_sidewalk_avoid freezes forward motion while both sidesteps are
## blocked (a crashed car across the strip, a player camping the sidewalk);
## without a timeout a static obstacle freezes the walker forever (walk state
## with moving 0, seen as collective stillness). After this long the walker
## crosses to the opposite strip instead (see _advance_walk), which keeps the
## keep-right rule and bypasses the blockage. Fleeing walkers never reverse
## toward the threat, so they use the shorter FLEE_HOLD_TIMEOUT below and push
## through instead.
const SIDEWALK_HOLD_TIMEOUT := 3.0
## Panic-run equivalent: a fleeing walker blocked by a car pushes through
## after this long instead of holding (reversing would run toward the shot).
const FLEE_HOLD_TIMEOUT := 1.2
## Steepest allowed detour (lateral px per forward px). The bump half-width
## widens to hold this, so a big sidestep becomes a long lazy S instead of a
## sharp V — a tall offset squeezed into a short span is what drew corners.
const AVOID_MAX_SLOPE := 0.7
## Extra room beyond the blocker's own half-extent when sizing a sidestep:
## body radius (~50 px) plus clearance so bumpers and mirrors clear too.
const AVOID_SLACK := 90.0
## Easing response (1/s) for the avoidance offsets. The offset approaches its
## target exponentially instead of ramping linearly, so a detour starts as a
## gentle curve and settles without a kink — a linear ramp draws a straight
## diagonal that corners hard the moment it saturates or releases.
const AVOID_RESP := 4.5
## Release hysteresis: a blocker must be gone for this many consecutive scans
## before the sidestep eases back, and a committed bypass side is kept for the
## whole encounter instead of being re-picked every scan (re-picking is what
## made walkers zigzag: once stepped aside, the car reads as being on the
## other side and the next scan flips the target back).
## Release needs the whole lookahead span clear (see _avoid_span_clear), not
## just the far probe: a long/diagonal blocker reads "gone" at the far point
## while still alongside, and the release/recapture switching then eats the
## frame's motion budget laterally so the walker paces in place (see
## _release_sidewalk_avoid).
const AVOID_SPAN_SAMPLES := 5
## Fresh-encounter side memory (s): a recapture this soon after a release
## re-tries the previous bypass side first (both candidates are still
## validated), so a long blocker cannot flip-flop the detour side between
## encounters.
const AVOID_SIDE_MEMORY := 1.5
## Soft collision with the on-foot player (see apply_shove / soft_radius).
## Walkers keep no physics body (bullets use segment tests), so the player
## resolves the overlap manually each physics tick and hands each walker its
## share as a decaying positional offset. The offset rides on top of whatever
## the route/crossing/dodge step computed, so a shoved walker eases back onto
## its sidewalk instead of losing its route state.
const SOFT_BODY_RADIUS := 55.0
const SOFT_MAX_SHOVE := 340.0
const SOFT_DECAY := 4.5
## Player-specific sidestep shaping (see _pick_sidewalk_avoid). The player is a
## point obstacle, so a full car-sized 280 px sustained offset draws the sharp
## rectangular detour (hard out, straight parallel, hard back). A smaller width
## plus a slope-limited lateral rate instead draws a short lazy dip: the walker
## keeps most of its forward speed through the whole pass, so entry and exit
## are diagonals, never in-place sidesteps.
const PLAYER_AVOID_SHIFT := 170.0
## Steepest allowed player-detour slope (lateral px per forward px). The per-
## frame lateral step is capped so forward motion never starves: at this slope
## the walker keeps ~89% of its forward speed while easing out and back.
const PLAYER_AVOID_SLOPE := 0.5
## Gentler exponential response for the player dip (1/s). Cars keep the snappy
## AVOID_RESP; the player dip eases out and settles without a kink.
const PLAYER_AVOID_RESP := 2.5
## Close-range urgency (px): a blocker already at the walker's feet (the player
## stepped into the path) keeps the full car rate so the walker still shoves
## clear instead of clipping through at the gentle pace.
const PLAYER_AVOID_URGENT_DIST := 250.0

## Genuine vehicle collision (see apply_car_hit): walkers have no physics body,
## so cars cannot hit them through the physics server. Every car instead scans
## the `pedestrians` group for an oriented-box overlap each physics tick and
## calls apply_car_hit. Below CAR_HIT_MIN_SPEED the car just pushes (the
## avoidance/sidestep already handles it); above it the walker takes scaled
## damage plus a positional fling, and at or above CAR_KILL_SPEED it dies
## instantly regardless of health or bravery.
const CAR_HIT_MIN_SPEED := 350.0
const CAR_KILL_SPEED := 1800.0
const CAR_HIT_COOLDOWN := 1.0
const CAR_HIT_SHOVE := 700.0
const CAR_HIT_CARRY := 0.35
const CAR_MAX_SHOVE := 1100.0

## Keep-right lane (see _roll_lane): fraction of the strip width kept toward
## the walker's own right (outward, away from the roadway), so same-direction
## walkers spread over the right half instead of single-filing the strip
## center. Rolled per spawn/recycle from _rng, so the fleet does not march
## in lockstep.
const LANE_MIN_FRAC := 0.06
const LANE_MAX_FRAC := 0.30

## Bravery tiers (see _roll_bravery). LOW always flees; MED flees from gunfire
## but brawls when punched; HIGH always fights back and never loses nerve.
## Weapon scare (see _scan_weapon_scare): LOW also bolts at the sight of a
## drawn weapon (player or hostile NPC), MED bolts when one is pointed at it.
const BRAVERY_LOW := 0
const BRAVERY_MED := 1
const BRAVERY_HIGH := 2
## Spawn mix: 35% cowards, 45% ordinary, 20% die-hards.
const BRAVERY_LOW_CHANCE := 0.35
const BRAVERY_MED_CHANCE := 0.45
## Drawn-weapon scare (see _scan_weapon_scare / pedestrians.armed_threats).
## LOW spots any visible armed actor inside WEAPON_SPOT_DIST within its
## body/head FOV; MED only answers when an armed actor's facing falls inside
## WEAPON_AIM_COS of the walker inside WEAPON_AIM_DIST. Both need a clear
## layer-1 ray (walls/cars block the scare, like a punch). Guns + dynamite
## count (my_weapon != "nothing"); fists never scare.
const WEAPON_SCARE_SCAN_HZ := 3.0
const WEAPON_SPOT_DIST := 5200.0
const WEAPON_AIM_DIST := 6500.0
const WEAPON_SPOT_FOV_COS := 0.15
const WEAPON_SPOT_FOV_COS_CROSS := -0.34
const WEAPON_AIM_COS := 0.94
## Sustained-aim intimidation (see _scan_aim_intimidation): a HIGH walker that
## the on-foot player keeps a gun pointed at stops tolerating it and draws its
## own pistol. The aim must hold continuously for AIM_INTIMIDATE_TIME; any
## broken frame (holstered, out of cone/range, blocked ray, riding/dead player)
## resets the timer. Guns only (pistol/AK); dynamite and fists never intimidate.
const AIM_INTIMIDATE_TIME := 5.0
const AIM_INTIMIDATE_DIST := 6500.0
const AIM_INTIMIDATE_COS := 0.94
## Fairness cap for intimidation-triggered shooters, mirroring the gunshot
## fan-out limit (pedestrians.GUN_RETALIATE_MAX): one aimed gun should not
## raise a whole street of pistols at once.
const AIM_INTIMIDATE_MAX_SHOOTERS := 4

## Retaliation tuning. Hostility is permanent: a shooter never gives up, never
## times out and never surrenders an escape — it pursues until it or the
## target dies (see _advance_shoot / _chase_target).
@export var shoot_range := 3200.0 # within this the shooter stands and fires
## Pursuit speed multiple over walk speed (px/s). Walkers pace 210–310 px/s
## and the on-foot player reaches ~466 walking / ~980 sprinting, so the
## multiple keeps a chaser faster than a walk and near sprint pace; a
## player-driven car (traffic cruise 2295+) simply outruns it and the
## pursuer trails it instead (hostility still persists).
const CHASE_SPEED_MULT := 3.2
## Car clearance band for the pursuit step (px): the chaser will not walk
## into a car footprint (traffic or parked), but the on-foot player counts
## clear — it must be able to stand on the target's own tile to shoot.
const CHASE_CAR_MARGIN := 60.0
@export var shoot_interval_min := 0.55 # s between shots
@export var shoot_interval_max := 0.95
@export var shoot_spread_deg := 4.2 # aim jitter, both sides (was 7.0; 40% tighter grouping)
## NPC rounds aim at the target's pose from this many seconds ago instead of
## leading it: a strafing/sprinting player leaves the aim point behind, so
## movement spoils the shot (see _shoot_aim_point).
@export var shoot_aim_lag := 0.20 # s of target-position lag
## How much past-target pose history the lagged aim keeps, in seconds.
const AIM_HISTORY_SPAN := 0.5
const SHOOT_GRIP_MARGIN := 60.0 # same breech gap as player.gd GRIP_MARGIN
const SHOOT_MUZZLE_INSET := 12.0 # same as player.gd MUZZLE_INSET
const SHOOT_FLASH_TIME := 0.06

## Health + bravery tuning (see the header comment).
@export var max_health := 10.0
@export var low_health_frac := 0.30 # drop one bravery point below this
@export var bullet_damage_scale := 2.0 # pistol/AK 1 -> 2 health, dynamite 3 -> 6
## Fist fight. The walker stands its ground (no route advance), faces the
## player and lands a punch whenever the player is inside brawl_range. If the
## player leaves brawl_leave_range for brawl_lose_time the walker wins and
## goes back to its sidewalk.
@export var brawl_range := 350.0
@export var brawl_leave_range := 1500.0
@export var brawl_lose_time := 2.5
@export var brawl_interval_min := 0.75
@export var brawl_interval_max := 1.20
@export var brawl_damage := 1
const BRAWL_SWING_TIME := 0.22
const BRAWL_SWING_REACH := 58.0
## Fist block during brawls: while the walker is in STATE_BRAWL and not
## mid-swing its lead (left) fist comes up in front of the face and incoming
## punches are blocked outright. A swing drops the guard, so a punch that
## lands mid-swing still hurts (see receive_punch / is_blocking).
const BRAWL_BLOCK_X := 55.0 # lead-fist forward (body-local +X) while blocking
const BRAWL_BLOCK_Y := 8.0 # lead-fist lateral (left of center) while blocking
const BRAWL_BLOCK_SWING_MAX := 0.05 # above this the swing has left the guard

@export var walk_speed_min := 210.0
@export var walk_speed_max := 310.0
@export var cross_speed_mult := 1.22
@export var cross_chance := 0.72 # chance to turn back at a zebra; else walk past it
@export var turn_rate := 9.0 # exponential facing chase (body)
@export var head_scan_amp := 0.28 # idle head yaw (radians)
## Head look-at (see pedestrian_interest.gd): when the gaze timer expires the
## walker picks the most interesting nearby thing and turns its head toward it.
## The head can leave the body this far; while standing the torso also swivels
## a little, so a walker can face a passing wreck without walking backwards.
@export var head_look_max_yaw := 1.05 # radians (~60 deg)
@export var body_look_max_yaw := 0.52 # radians (~30 deg), idle only
@export var head_look_rate := 8.0 # rad/s exponential head chase
@export var body_look_rate := 3.2 # slower torso swivel while standing
@export var look_lead_time := 0.06 # s of lead when tracking a moving car
@export var look_lose_dist := 6500.0 # drop a target dragged farther than this
@export var look_lose_angle := 0.55 # rad outside head range before giving up
@export var look_lose_time := 0.45 # s spent outside range before giving up
@export var bob_stride := 0.045 # bob phase per pixel moved (player.gd parity)
@export var bob_amp_body := 0.055
@export var bob_amp_head := 0.075
@export var bob_phase_offset := PI

var route: Dictionary = {}
var side := 1
var s := 0.0
var dir_sign := 1
## Lateral keep-right offset (px, positive = toward the walker's own right /
## outward from the roadway). Rolled per spawn in reseat(), read by
## _route_pos_at() so every route/crossing/dodge pose carries it.
var _lane := 0.0

var _speed := 250.0
var _size_scale := 1.0
var _state := STATE_WALK
var _phase := 0.0
var _seed := 0.0
var _face := 0.0
var _face_target := 0.0
var _state_t := 0.0
var _cross_cd := 0.0
var _cross_from := Vector2.ZERO
var _cross_to := Vector2.ZERO
var _cross_t := 0.0
var _cross_dur := 0.2
var _cross_s := 0.0
var _cross_side := 1
var _wait_dur := 0.0
var _pending_zebra: Dictionary = {}
var _rng := RandomNumberGenerator.new()
var _last_pos := Vector2.ZERO

# Panic run state (seen/heard gunfire, see panic_from).
var _flee_t := 0.0
var _flee_from := Vector2.ZERO
var _flee_mult := 2.0
## Time spent in the current panic run (s). Caps it via FLEE_MAX_TIME so a
## cornered walker or a static blast crater cannot hold FLEE forever.
var _flee_elapsed := 0.0
## Side-street cross at a junction corner while fleeing (see
## _flee_cross_side_street): the crossing road's tangent feeds the traffic
## yield guard, and the walker keeps its panic heading / sidewalk across it.
var _cross_road_tan := Vector2.ZERO
var _cross_keep_dir := false

# Traffic dodge state (see _scan_traffic / _advance_dodge). Phase 0 is the
# side-step off the car's path, phase 1 walks back onto the nearest sidewalk.
var _dodge_cd := 0.0
var _dodge_scan_t := 0.0
## Drawn-weapon scare throttle (see _scan_weapon_scare). Staggered per spawn
## like the traffic scan so the fleet does not raycast in bursts.
var _weapon_scan_t := 0.0
## Sustained gun-aim timer for HIGH bravery (see AIM_INTIMIDATE_TIME). Builds
## only while the on-foot player keeps a gun pointed at this walker with a
## clear ray; any break resets it to zero.
var _aim_intimidate_t := 0.0
var _dodge_phase := 0
var _dodge_from := Vector2.ZERO
var _dodge_to := Vector2.ZERO
var _dodge_t := 0.0
var _dodge_dur := 0.2
var _dodge_s := 0.0
var _dodge_side := 1
# Slow/static car avoidance (see _update_sidewalk_avoid / _update_cross_avoid).
# _avoid_lat is a signed lateral offset from the sidewalk center along the
# route's lateral axis; _cross_avoid runs along the crossing's perpendicular
# (the road axis) so a walker skirts a car sitting on the zebra.
var _avoid_lat := 0.0
var _avoid_target := 0.0
var _avoid_hold := false
## How long the current hold has persisted (s). Reset whenever the walker is
## not held; _advance_walk/_advance_flee use it to give up on a static
## blockage instead of freezing forever (see SIDEWALK_HOLD_TIMEOUT).
var _avoid_hold_t := 0.0
var _avoid_scan_t := 0.0
## Committed bypass side (+1/-1 along the route lateral axis, 0 = none) and
## the consecutive-clear-scan count that releases it. The side is picked once
## per encounter and kept until the path is clearly free, so the walker makes
## one deliberate detour instead of flip-flopping.
var _avoid_sign := 0.0
var _avoid_clear_n := 0
## True while the committed encounter is the on-foot player (not a car): the
## dip uses PLAYER_AVOID_* shaping (smaller width, slope-limited rate) instead
## of the full car offset. _avoid_urgent lifts the slope limit when the player
## is already at the walker's feet.
var _avoid_player := false
var _avoid_urgent := false
## Previous bypass side + how long it stays preferred: a recapture right after
## a release retries the old side first instead of re-rolling from geometry.
var _avoid_prev_sign := 0.0
var _avoid_cool := 0.0
## Committed sidestep width (px): sized from the blocker's actual extent along
## the avoidance axis, so a sideways car reads full-size, not as a point.
var _avoid_mag := 280.0
## Soft-collision offset (px, world space) handed in by the player. Added on
## top of the route/crossing/dodge pose each frame and decayed back to zero,
## so contact shoves the walker aside and it drifts back onto its strip.
var _shove := Vector2.ZERO
## Per-walker car-hit i-frames (s). Dedupes the same-frame double (a car can
## overlap for several physics ticks) and stops a pinned pile-up from
## multi-hitting every frame.
var _car_hit_cd := 0.0
var _cross_avoid := 0.0
var _cross_avoid_target := 0.0
var _cross_avoid_scan_t := 0.0
## Same commitment for the mid-crossing skirt: one side per crossing.
var _cross_avoid_sign := 0.0
var _cross_clear_n := 0
## Committed bulge width (px), bump centre/half-width (unit k along the span)
## and the lateral offset actually applied last frame (for facing).
var _cross_mag := 300.0
var _cross_bump_c := 0.5
var _cross_bump_w := 0.0
var _cross_applied := 0.0

# Armed retaliation state (see retaliate / _advance_shoot). Hostility is
# permanent: `_hostile_t` only counts elapsed fight time (display/debug).
var _hostile := false
var _hostile_target: Node2D = null
var _hostile_t := 0.0
var _fire_cd := 0.0
var _recoil := 0.0
var _flash_t := 0.0
var _arms_base_x := 0.0
var _muzzle_x := 0.0
# Lagged target pose history for the NPC aim (see _record_aim_history).
var _aim_age := 0.0
var _aim_hist_t := PackedFloat64Array()
var _aim_hist_p := PackedVector2Array()

# Bravery / health (see the header comment).
var bravery := BRAVERY_MED
var health := 10.0
var _bravery_dropped := false
var _dead := false

# Fist fight state (see _start_brawl / _advance_brawl).
var _brawl_target: Node2D = null
var _brawl_lost_t := 0.0
var _brawl_cd := 0.0
var _brawl_swing := 0.0
# A punch / a shot that landed while the walker was mid-crossing: react as
# soon as it reaches the far sidewalk instead of freezing on the asphalt.
var _pending_brawl: Node2D = null
var _pending_retaliate: Node2D = null

# Head look-at state. The gaze target is a world point; for a car it is
# re-read from the node each frame so the head tracks the real pose. Holding
# a target for a couple of seconds is what makes it read as "noticing"
# something rather than a twitchy scan.
var _look_has_target := false
var _look_target := Vector2.ZERO
var _look_node: Node2D = null
var _look_kind := ""
var _look_score := 0.0
var _look_hold := 0.0
var _look_scan_t := 0.0
var _look_lost_t := 0.0
var _look_yaw := 0.0 # head offset relative to the body (radians)
var _body_look := 0.0 # idle torso attention offset (radians)

var _body_pivot: Node2D = null
var _head_pivot: Node2D = null
var _body: Sprite2D = null
var _head: Sprite2D = null
var _hands_l: Sprite2D = null
var _hands_r: Sprite2D = null
var _arms: Sprite2D = null
var _muzzle_flash: Sprite2D = null
var _shot_audio: AudioStreamPlayer2D = null
var _hands_base_y := 0.0
var _twin: Node3D = null


func _ready() -> void:
	_build_visuals()
	_last_pos = global_position


func _exit_tree() -> void:
	# Twin lives under City3D (different parent): free it with us so map
	# rebuilds / far-ped recycling never leak orphan quads.
	if _twin != null and is_instance_valid(_twin):
		_twin.queue_free()
		_twin = null


func _build_visuals() -> void:
	if _body_pivot != null:
		return
	_body_pivot = Node2D.new()
	_body_pivot.name = "BodyPivot"
	add_child(_body_pivot)
	_body = Sprite2D.new()
	_body.name = "Body"
	_body.texture = TEX_BODY
	_body_pivot.add_child(_body)
	# Hands live under the body pivot so they follow the torso (the player
	# parents them to the aim pivot only because its head spins freely).
	# rest side = body texture half-height, exactly like player.gd.
	_hands_base_y = TEX_BODY.get_size().y * 0.5
	_hands_l = Sprite2D.new()
	_hands_l.name = "HandsL"
	_hands_l.texture = TEX_HANDS_L
	# One step under the body at rest (player.gd's effective hands z).
	_hands_l.z_index = -1
	_body_pivot.add_child(_hands_l)
	_hands_r = Sprite2D.new()
	_hands_r.name = "HandsR"
	_hands_r.texture = TEX_HANDS_R
	_hands_r.z_index = -1
	_body_pivot.add_child(_hands_r)
	# Armed pose: the player's pistol arms, laid out with the same
	# breech/grip/muzzle math as player.gd so the gun reads at the same world
	# size. It stays under BodyPivot (not the head) because the hostile torso
	# turns to face the target; hidden until this walker retaliates.
	_arms = Sprite2D.new()
	_arms.name = "Arms"
	_arms.texture = TEX_ARMS
	_arms.z_index = 1
	_arms.visible = false
	var body_w := TEX_BODY.get_size().x
	var arms_w := TEX_ARMS.get_size().x
	_arms_base_x = body_w * 0.5 + SHOOT_GRIP_MARGIN + arms_w * 0.5
	_arms.position = Vector2(_arms_base_x, 0.0)
	_muzzle_x = body_w * 0.5 + SHOOT_GRIP_MARGIN + arms_w - SHOOT_MUZZLE_INSET
	_body_pivot.add_child(_arms)
	_muzzle_flash = Sprite2D.new()
	_muzzle_flash.name = "MuzzleFlash"
	_muzzle_flash.texture = TEX_FIRE
	_muzzle_flash.position = Vector2(_muzzle_x, 0.0)
	_muzzle_flash.z_index = 4
	_muzzle_flash.visible = false
	# Additive like player.gd's flash: fire.svg is a black-background glow
	# disc, so mix blending would draw an opaque box. ActorMirror3D also
	# special-cases this node name into an unshaded additive quad.
	var flash_mat := CanvasItemMaterial.new()
	flash_mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	_muzzle_flash.material = flash_mat
	_body_pivot.add_child(_muzzle_flash)
	# Non-positional 2D pistol report; ActorMirror3D ignores audio nodes.
	_shot_audio = AudioStreamPlayer2D.new()
	_shot_audio.name = "Gunshot"
	_shot_audio.stream = TEX_PISTOL
	_shot_audio.volume_db = -5.0
	add_child(_shot_audio)
	_head_pivot = Node2D.new()
	_head_pivot.name = "HeadPivot"
	_head_pivot.z_index = 5
	add_child(_head_pivot)
	_head = Sprite2D.new()
	_head.name = "Head"
	_head.z_index = 3
	_head.texture = TEX_HEAD
	_head_pivot.add_child(_head)


## Manager entry point: seat the ped on a route and build its 3D twin.
func setup(city3d: Node3D, p_route: Dictionary, p_side: int, p_s: float,
		p_seed: int) -> void:
	_build_visuals()
	_rng.seed = p_seed
	_seed = float(p_seed % 10000) * 0.017
	_size_scale = _rng.randf_range(0.92, 1.08)
	_speed = _rng.randf_range(walk_speed_min, walk_speed_max)
	reseat(p_route, p_side, p_s)
	scale = Vector2(_size_scale, _size_scale)
	_build_twin(city3d)


## Move an existing ped to a (usually far, out-of-view) sidewalk spot.
func reseat(p_route: Dictionary, p_side: int, p_s: float) -> void:
	_end_hostility(true) # recycling a shooter holsters it first
	route = p_route
	side = 1 if p_side >= 0 else -1
	s = clampf(p_s, 0.0, maxf(float(route.get("len", 0.0)) - 0.01, 0.0))
	# Keep-right: the chosen strip is the one the walker must keep on its
	# right, so travel always follows the strip's tangent. The lane offset
	# spreads same-direction walkers over the strip's right half instead of
	# single-filing its centerline (see _roll_lane).
	dir_sign = side
	_lane = _roll_lane()
	_state = STATE_WALK
	_state_t = 0.0
	_cross_cd = 0.0
	_pending_zebra = {}
	_flee_t = 0.0
	_flee_elapsed = 0.0
	_cross_keep_dir = false
	_cross_road_tan = Vector2.ZERO
	# Fresh spawn/recycle: clear any dodge state and stagger the first sense
	# tick so the fleet does not scan traffic in synchronized bursts.
	_dodge_cd = 0.0
	_dodge_phase = 0
	_dodge_t = 0.0
	_dodge_from = Vector2.ZERO
	_dodge_to = Vector2.ZERO
	_dodge_scan_t = _rng.randf_range(0.0, 1.0 / DODGE_SCAN_HZ)
	_weapon_scan_t = _rng.randf_range(0.0, 1.0 / WEAPON_SCARE_SCAN_HZ)
	_aim_intimidate_t = 0.0
	_car_hit_cd = 0.0
	_avoid_lat = 0.0
	_avoid_target = 0.0
	_avoid_hold = false
	_avoid_hold_t = 0.0
	_avoid_sign = 0.0
	_avoid_clear_n = 0
	_avoid_prev_sign = 0.0
	_avoid_cool = 0.0
	_avoid_player = false
	_avoid_urgent = false
	_avoid_mag = AVOID_SHIFT
	_avoid_scan_t = _rng.randf_range(0.0, 1.0 / AVOID_SCAN_HZ)
	_shove = Vector2.ZERO
	_cross_avoid = 0.0
	_cross_avoid_target = 0.0
	_cross_avoid_scan_t = 0.0
	_cross_avoid_sign = 0.0
	_cross_clear_n = 0
	_cross_mag = CROSS_AVOID_SHIFT
	_cross_bump_c = 0.5
	_cross_bump_w = 0.0
	_cross_applied = 0.0
	_cross_mag = CROSS_AVOID_SHIFT
	_cross_bump_c = 0.5
	_cross_bump_w = 0.0
	_cross_applied = 0.0
	_cross_avoid_sign = 0.0
	_cross_clear_n = 0
	# Fresh spawn/recycle: full health and a fresh nerve roll. A recycled
	# walker is re-issued as a new pedestrian, so the district's bravery mix
	# stays random instead of freezing the first fleet's distribution.
	_dead = false
	health = max_health
	bravery = _roll_bravery()
	_bravery_dropped = false
	_brawl_target = null
	_brawl_lost_t = 0.0
	_brawl_cd = 0.0
	_brawl_swing = 0.0
	_pending_brawl = null
	_pending_retaliate = null
	_face = _tangent_angle()
	_face_target = _face
	_clear_look()
	_look_yaw = 0.0
	_body_look = 0.0
	position = _route_pos()
	_last_pos = global_position


func _roll_bravery() -> int:
	var r := _rng.randf()
	if r < BRAVERY_LOW_CHANCE:
		return BRAVERY_LOW
	if r < BRAVERY_LOW_CHANCE + BRAVERY_MED_CHANCE:
		return BRAVERY_MED
	return BRAVERY_HIGH


## Keep-right lane offset (px): a per-walker shift toward its own right, drawn
## from the right half of the strip width so the fleet spreads instead of
## marching the centerline in single file. Positive reads outward (away from
## the roadway) on both strips, because the walker's right is +u*side.
func _roll_lane() -> float:
	var sw := float(route.get("sw", 700.0))
	if sw < 1.0:
		return 0.0
	return _rng.randf_range(LANE_MIN_FRAC, LANE_MAX_FRAC) * sw


func _build_twin(city3d: Node3D) -> void:
	if _twin != null and is_instance_valid(_twin):
		return
	_twin = ActorMirror.new()
	_twin.source = self
	if city3d != null and is_instance_valid(city3d):
		city3d.add_child(_twin)
	else:
		var holder := get_parent()
		if holder == null and get_tree() != null:
			holder = get_tree().current_scene
		if holder != null:
			holder.add_child(_twin)


func _process(delta: float) -> void:
	if _dead or route.is_empty():
		return
	_cross_cd = maxf(_cross_cd - delta, 0.0)
	_dodge_cd = maxf(_dodge_cd - delta, 0.0)
	_car_hit_cd = maxf(_car_hit_cd - delta, 0.0)
	_state_t += delta
	# Soft-collision offset decays back to the route pose, so a shove displaces
	# the walker for a beat and then lets it drift home.
	if _shove.length_squared() > 0.01:
		_shove *= exp(-SOFT_DECAY * delta)
		if _shove.length() < 0.5:
			_shove = Vector2.ZERO
	_tick_flash(delta)
	# Traffic awareness runs before the state step: a walker that notices a car
	# about to hit it switches to STATE_DODGE here and the dash starts this
	# frame. A walker already dodging (or in a fight) does not re-scan.
	if _state != STATE_DODGE:
		_scan_traffic(delta)
	# Drawn-weapon scare (see _scan_weapon_scare): LOW bolts at the sight of a
	# gun, MED bolts when one is pointed at it. Runs even mid-brawl so a drawn
	# gun breaks a fist fight the way gunfire does; HIGH never scares.
	_scan_weapon_scare(delta)
	match _state:
		STATE_WALK:
			_advance_walk(delta)
		STATE_WAIT:
			if _state_t >= _wait_dur:
				# A car sitting on the zebra (queued traffic, a player-parked
				# car): hold the curb until it clears instead of stepping
				# through the body. Gives up after CROSS_WAIT_MAX so a
				# permanently parked car does not freeze the walker forever —
				# the crossing itself then skirts around it.
				if _crossing_blocked() \
						and _state_t < _wait_dur + CROSS_WAIT_MAX:
					pass
				else:
					_begin_cross_move()
		STATE_CROSS:
			_advance_cross(delta)
		STATE_FLEE:
			_advance_flee(delta)
		STATE_SHOOT:
			_advance_shoot(delta)
		STATE_BRAWL:
			_advance_brawl(delta)
		STATE_DODGE:
			_advance_dodge(delta)
	# Ride on top of the route/crossing/dodge pose: the state steps above
	# recompute position from `s` every frame, so adding the decaying offset
	# here shoves the body aside without touching its route progress.
	if _shove.length_squared() > 0.01:
		position += _shove
	_update_render(delta)


# ---------------------------------------------------------------- walking

func _advance_walk(delta: float) -> void:
	var road_len := float(route.get("len", 0.0))
	if road_len < 1.0:
		return
	# Constant-speed detour: the sidestep's lateral motion eats into forward
	# progress, so skirting a car never sprints the walker past walk speed.
	var lat_step := _update_sidewalk_avoid(delta, _speed)
	if _avoid_hold:
		# No clear sidestep around the blocker this scan: hold with the
		# current offset instead of clipping through the car. A static
		# obstacle (crashed car across the strip, a player camping the
		# sidewalk) would otherwise freeze the walker here forever — walk
		# state with moving 0 — so after SIDEWALK_HOLD_TIMEOUT cross to the
		# opposite strip and carry on there (the keep-right turn-back).
		_avoid_hold_t += delta
		position = _route_pos_with_avoid()
		if _avoid_hold_t >= SIDEWALK_HOLD_TIMEOUT:
			_avoid_hold_t = 0.0
			if _can_cross():
				_reverse()
				position = _route_pos_with_avoid()
			else:
				dir_sign = -dir_sign
				_avoid_hold = false
				_avoid_hold_t = 0.0
				_avoid_sign = 0.0
				_avoid_target = 0.0
		return
	_avoid_hold_t = 0.0
	var allow := _speed * delta
	var step := sqrt(maxf(allow * allow - lat_step * lat_step, 0.0))
	var next_s := s + float(dir_sign) * step
	if next_s <= 0.0 or next_s >= road_len:
		s = clampf(next_s, 0.0, road_len)
		_reverse()
		position = _route_pos_with_avoid()
		return
	# Cross the zebra we are stepping onto. A crossing swaps to the other
	# sidewalk AND reverses travel, so the walker stays on its right. If the
	# roll says "keep going" (or crossing is on cooldown), walk past it.
	var z := _zebra_between(s, next_s)
	if not z.is_empty():
		s = float(z["s"])
		position = _route_pos_with_avoid()
		if _cross_cd <= 0.0 and _can_cross() and _rng.randf() < cross_chance:
			_begin_cross_wait(z)
		return
	# A zebra further ahead is the intended stop at a junction: sidewalk
	# rows are gapped over the crossing asphalt, but the zebra is painted
	# there, so walking to it is correct. Otherwise treat the junction
	# asphalt as a wall and turn back before it.
	if _nearest_zebra(3200.0).is_empty():
		var lim := _block_distance_ahead()
		if lim < step:
			s += float(dir_sign) * maxf(lim - 0.5, 0.0)
			_reverse()
			position = _route_pos_with_avoid()
			return
	s = next_s
	position = _route_pos_with_avoid()


## Turn back while keeping right. A walker cannot U-turn in place: the strip
## on the other side of the road is the one that becomes its right, so this
## starts a crossing at the current arc position (road end or junction curb).
func _reverse() -> void:
	if not _can_cross():
		# One-sided road: there is no opposite strip to keep right of, so
		# pacing back along the only sidewalk is the best available.
		dir_sign = -dir_sign
		return
	var fr := _point_at(s)
	var tangent: Vector2 = fr["tangent"]
	var u := Vector2(-tangent.y, tangent.x)
	var off := float(route.get("off", 0.0))
	var center: Vector2 = fr["point"]
	# Start from the walker's actual feet (lane + sidestep included) so the
	# crossing begins without a snap; land on the same keep-right lane of
	# the opposite strip.
	_cross_from = global_position
	_cross_to = center - u * float(side) * (off + _lane)
	_pending_zebra = {"s": s}
	_cross_road_tan = tangent
	_cross_keep_dir = false
	_cross_avoid = 0.0
	_cross_avoid_target = 0.0
	_cross_avoid_scan_t = 0.0
	_cross_avoid_sign = 0.0
	_cross_clear_n = 0
	_cross_mag = CROSS_AVOID_SHIFT
	_cross_bump_c = 0.5
	_cross_bump_w = 0.0
	_cross_applied = 0.0
	_face_target = (_cross_to - _cross_from).angle()
	_state = STATE_WAIT
	_state_t = 0.0
	_wait_dur = _rng.randf_range(0.25, 1.0)


func _can_cross() -> bool:
	if route.is_empty():
		return false
	# Crossing needs a sidewalk on the opposite side. One-sided roads keep
	# their walkers pacing the block instead of stepping onto bare ground.
	return String(route.get("sidewalk", "both")) == "both"


## Traffic yield query (see pedestrians.crossing_walkers and
## traffic.crosswalk_speed_limit): the fixed curb-to-curb segment this walker
## is about to walk, or is already walking across. Empty while the walker just
## paces the sidewalk. Waiting walkers are included on purpose: a car needs
## the whole curb wait as braking lead, and the segment (unlike the moving
## body) is where the car must stop.
func crossing_segment() -> PackedVector2Array:
	# A fleeing walker has abandoned any crossing plan: never hand traffic a
	# stale curb-to-curb segment.
	if _state != STATE_WAIT and _state != STATE_CROSS:
		return PackedVector2Array()
	if _cross_from.distance_squared_to(_cross_to) < 1.0:
		return PackedVector2Array()
	return PackedVector2Array([_cross_from, _cross_to])


## Direction of the road this walker is crossing, at its current arc position
## (route point order, not the walker's travel sign). traffic.gd compares it
## with the car's heading so a car on the cross street at an oblique junction
## is not stopped by this road's zebra.
func route_tangent() -> Vector2:
	# While waiting at / walking a crossing, report the road the zebra belongs
	# to: traffic on THAT road has to yield. A panic cross of a side street
	# (see _flee_cross_side_street) is therefore seen by the side street's
	# cars, not only by the ones on this walker's own road.
	if (_state == STATE_WAIT or _state == STATE_CROSS) \
			and _cross_road_tan.length_squared() > 0.5:
		return _cross_road_tan
	var fr := _point_at(s)
	return fr["tangent"] as Vector2


## Read-only state snapshot for the developer inspector (`dev_mode on` in the
## console; see dev_inspect.gd). Kept here so the debug surface stays beside
## the private state it describes; the inspector only formats it and never
## mutates behavior.
##
## Walking-path outlines for the same inspector (see debug_path_full /
## debug_path_window / debug_path_extra / debug_zebra_ticks below) are the
## other half of this surface: the window version draws every walker's
## immediate route faintly each frame, the full version draws the hovered
## walker's whole sidewalk strip plus its zebra ticks and active
## crossing/dodge segments.
func debug_info() -> Dictionary:
	var zebras: Array = route.get("zebras", [])
	var blocks: Array = route.get("blocks", [])
	var junction_s: Array = route.get("junction_s", [])
	var look_name := ""
	if _look_node != null and is_instance_valid(_look_node):
		look_name = String(_look_node.name)
	var hostile_name := ""
	if _hostile_target != null and is_instance_valid(_hostile_target):
		hostile_name = String(_hostile_target.name)
	return {
		"kind": "pedestrian",
		"id": String(name),
		"pos": global_position,
		"scale": _size_scale,
		"state": _state,
		"state_t": _state_t,
		"speed": _speed,
		"step": global_position - _last_pos,
		"side": side,
		"dir": dir_sign,
		"lane": _lane,
		"s": s,
		"route_len": float(route.get("len", 0.0)),
		"route_width": float(route.get("width", 0.0)),
		"route_layer": int(route.get("layer", 0)),
		"sidewalk": String(route.get("sidewalk", "both")),
		"zebra_count": zebras.size(),
		"block_count": blocks.size(),
		"junction_count": junction_s.size(),
		"cross_cd": _cross_cd,
		"wait_dur": _wait_dur,
		"pending_zebra": not _pending_zebra.is_empty(),
		"avoid_hold": _avoid_hold,
		"avoid_hold_t": _avoid_hold_t,
		"avoid_target": _avoid_target,
		"bravery": bravery_name(),
		"bravery_dropped": _bravery_dropped,
		"health": health,
		"health_max": max_health,
		"dead": _dead,
		"flee_t": _flee_t,
		"flee_elapsed": _flee_elapsed,
		"flee_from": _flee_from,
		"threat_dist": global_position.distance_to(_flee_from),
		"flee_mult": _flee_mult,
		"dodge_cd": _dodge_cd,
		"dodge_phase": _dodge_phase,
		"dodge_to": _dodge_to,
		"brawl": _state == STATE_BRAWL,
		"brawl_cd": _brawl_cd,
		"brawl_lost_t": _brawl_lost_t,
		"blocking": is_blocking(),
		"shove": _shove,
		"hostile": _hostile,
		"hostile_t": _hostile_t,
		"fire_cd": _fire_cd,
		"hostile_target": hostile_name,
		"aim_intimidate_t": _aim_intimidate_t,
		"look_has_target": _look_has_target,
		"look_kind": _look_kind,
		"look_score": _look_score,
		"look_hold": _look_hold,
		"look_yaw": _look_yaw,
		"body_look": _body_look,
		"look_target": _look_target,
		"look_node": look_name,
	}


## Walking-path outline for the developer inspector (dev_inspect.gd).
## Read-only: the sidewalk centerline of this walker's own strip, decimated so
## the hovered walker's whole route draws as one outline. Draws the strip
## center (`off * side`); the walker itself rides its keep-right `_lane`
## just outward of this line (see _route_pos_at).
func debug_path_full(max_points: int = 160) -> PackedVector2Array:
	var out := PackedVector2Array()
	if route.is_empty():
		return out
	var total := float(route.get("len", 0.0))
	if total < 1.0:
		return out
	var count := clampi(int(ceil(total / 500.0)) + 1, 2, maxi(max_points, 2))
	out.resize(count)
	var off := float(route.get("off", 0.0)) * float(side)
	for i in range(count):
		var arc := total * float(i) / float(count - 1)
		var fr := _point_at(arc)
		var tangent: Vector2 = fr["tangent"]
		var u := Vector2(-tangent.y, tangent.x)
		out[i] = (fr["point"] as Vector2) + u * off
	return out


## Short walking-path window around the current arc position, drawn faintly for
## every walker each frame while dev mode is on. Same strip offset as the full
## path above; `half_len`/`step` bound the point count so the fleet view stays
## cheap (default ~18 points per walker).
func debug_path_window(half_len: float = 2600.0, step: float = 300.0) -> PackedVector2Array:
	var out := PackedVector2Array()
	if route.is_empty():
		return out
	var total := float(route.get("len", 0.0))
	if total < 1.0:
		return out
	var a := maxf(0.0, s - half_len)
	var b := minf(total, s + half_len)
	if b - a < 1.0:
		out.append(_route_pos_at(clampf(s, 0.0, total)))
		return out
	var count := clampi(int((b - a) / maxf(step, 1.0)) + 1, 2, 32)
	var off := float(route.get("off", 0.0)) * float(side)
	for i in range(count):
		var arc := a + (b - a) * float(i) / float(count - 1)
		var fr := _point_at(arc)
		var tangent: Vector2 = fr["tangent"]
		var u := Vector2(-tangent.y, tangent.x)
		out.append((fr["point"] as Vector2) + u * off)
	return out


## Active crossing / dodge segments for the outline (empty legs when idle).
## Keys: "crossing" (curb-to-curb line while waiting/crossing) and "dodge"
## (side-step while dodging). The walker node itself is the third point: the
## inspector rings it already, so only the plan legs are returned.
func debug_path_extra() -> Dictionary:
	var out := {}
	if (_state == STATE_WAIT or _state == STATE_CROSS) \
			and _cross_from.distance_squared_to(_cross_to) > 1.0:
		out["crossing"] = PackedVector2Array([_cross_from, _cross_to])
	if _state == STATE_DODGE \
			and _dodge_from.distance_squared_to(_dodge_to) > 1.0:
		out["dodge"] = PackedVector2Array([_dodge_from, _dodge_to])
	return out


## One curb-to-curb tick per zebra on this walker's road, as point pairs packed
## flat ([a0, b0, a1, b1, ...]). Drawn under the hovered walker's full path so
## the available turn-back points read alongside the strip it paces.
func debug_zebra_ticks() -> PackedVector2Array:
	var ticks := PackedVector2Array()
	if route.is_empty():
		return ticks
	var off := float(route.get("off", 0.0))
	for item in (route.get("zebras", []) as Array):
		var z: Dictionary = item
		var center: Vector2 = z.get("center", Vector2.ZERO)
		var u: Vector2 = z.get("u", Vector2.RIGHT)
		ticks.append(center + u * off)
		ticks.append(center - u * off)
		if ticks.size() >= 256:
			break # long arterials: cap the tick batch, not the walk
	return ticks


func _begin_cross_wait(z: Dictionary) -> void:
	# Brief curb wait before stepping off, so crossings read as deliberate.
	_pending_zebra = z
	_state = STATE_WAIT
	_state_t = 0.0
	_wait_dur = _rng.randf_range(0.25, 1.15)
	_cross_avoid = 0.0
	_cross_avoid_target = 0.0
	_cross_avoid_scan_t = 0.0
	_cross_avoid_sign = 0.0
	_cross_clear_n = 0
	_cross_mag = CROSS_AVOID_SHIFT
	_cross_bump_c = 0.5
	_cross_bump_w = 0.0
	_cross_applied = 0.0
	var target_side := -side
	var center: Vector2 = z["center"]
	var u: Vector2 = z["u"]
	var off := float(route.get("off", 0.0))
	# Start from the walker's actual feet (lane + sidestep) so the crossing
	# begins without a snap; land on the same keep-right lane across.
	_cross_from = global_position
	_cross_to = center + u * float(target_side) * (off + _lane)
	# The zebra's own road tangent (recovered from its lateral axis): traffic
	# on that road must yield, see route_tangent.
	_cross_road_tan = Vector2(u.y, -u.x)
	_cross_keep_dir = false
	_face_target = (_cross_to - _cross_from).angle()


func _begin_cross_move() -> void:
	var dist := _cross_from.distance_to(_cross_to)
	_cross_dur = maxf(dist / maxf(_speed * cross_speed_mult, 1.0), 0.2)
	_cross_t = 0.0
	_cross_s = float(_pending_zebra.get("s", s))
	_cross_side = -side
	_cross_avoid = 0.0
	_cross_avoid_target = 0.0
	_cross_avoid_scan_t = 0.0
	_cross_avoid_sign = 0.0
	_cross_clear_n = 0
	_cross_mag = CROSS_AVOID_SHIFT
	_cross_bump_c = 0.5
	_cross_bump_w = 0.0
	_cross_applied = 0.0
	_state = STATE_CROSS
	_state_t = 0.0


func _advance_cross(delta: float) -> void:
	var span := _cross_to - _cross_from
	var dist := maxf(span.length(), 1.0)
	var cross_speed := _speed * cross_speed_mult
	# Constant-speed detour like the sidewalk sidestep: the bulge's lateral
	# motion eats into forward progress so the crossing never sprints.
	var lat_step := _update_cross_avoid(delta, cross_speed)
	var k := clampf(_cross_t / maxf(_cross_dur, 0.001), 0.0, 1.0)
	var eff_lat := lat_step * _cross_bump(k)
	var allow := cross_speed * delta
	var fwd := sqrt(maxf(allow * allow - minf(eff_lat * eff_lat, allow * allow), 0.0))
	_cross_t += _cross_dur * fwd / dist
	var k2 := clampf(_cross_t / maxf(_cross_dur, 0.001), 0.0, 1.0)
	# Skirt a car sitting on the zebra: bulge along the road axis, peaking at
	# the car's own position and zero at both curbs so the walker still lands
	# exactly on the sidewalk. A smoothstep fade over the last stretch absorbs
	# any leftover offset from a widened bump, so there is no landing pop.
	var base := _cross_from.lerp(_cross_to, k2)
	_cross_applied = 0.0
	if span.length_squared() > 1.0 and absf(_cross_avoid) > 0.5:
		var y := Vector2(-span.y, span.x).normalized()
		_cross_applied = _cross_avoid * _cross_bump(k2) * (1.0 - smoothstep(0.93, 1.0, k2))
		base += y * _cross_applied
	position = base
	if k2 < 1.0:
		return
	# Arrived on the opposite sidewalk. Keep-right: crossing the road also
	# reverses travel, so the strip we landed on is the one on our right (a
	# panic cross of a side street keeps the heading instead). `_cross_s` is
	# the target arc: the junction's far side for a panic cross, otherwise
	# the crossing's own arc.
	side = _cross_side
	s = clampf(_cross_s, 0.0, float(route.get("len", 0.0)))
	if not _cross_keep_dir:
		dir_sign = side
	_cross_keep_dir = false
	_resume_walk_after_cross()
	# The panic ended mid-cross: back to the one-way rule on the new strip.
	if _state == STATE_WALK:
		dir_sign = side
	_avoid_lat = 0.0
	_avoid_target = 0.0
	_avoid_hold = false
	_avoid_hold_t = 0.0
	_avoid_sign = 0.0
	_avoid_clear_n = 0
	_avoid_prev_sign = 0.0
	_avoid_cool = 0.0
	_avoid_player = false
	_avoid_urgent = false
	_avoid_mag = AVOID_SHIFT
	position = _route_pos_with_avoid()


func _resume_walk_after_cross() -> void:
	_state = STATE_WALK
	_state_t = 0.0
	_cross_cd = 1.0
	# A HIGH walker that was shot at while mid-crossing starts the fight now
	# that it is back on the concrete (retaliate cannot root it on asphalt).
	if _pending_retaliate != null and is_instance_valid(_pending_retaliate):
		var rt := _pending_retaliate
		_pending_retaliate = null
		if retaliate(rt):
			return
	# A shot fired while we were mid-crossing wins over a punch: bolt as soon
	# as we reach the far sidewalk instead of casually walking on. A lapsed
	# timer still bolts when the far curb is inside the threat radius, so a
	# slow crossing cannot wait out the burst on the asphalt.
	if _flee_t > 0.0 or global_position.distance_to(_flee_from) < FLEE_SAFE_DIST \
			and _flee_elapsed < FLEE_MAX_TIME:
		_pending_brawl = null
		_begin_flee()
		return
	# A punch landed mid-crossing: answer it from the far curb.
	if _pending_brawl != null and is_instance_valid(_pending_brawl):
		var bt := _pending_brawl
		_pending_brawl = null
		_start_brawl(bt)


# ---------------------------------------------------------------- panic

## Manager entry point (pedestrians.hear_gunshot / hear_explosion): this
## walker heard or was shot at. `chance` is the manager's roll for running
## (targeted shots are always 1.0). The rest just freeze long enough to look
## at the noise. The origin is stored as the last known threat position (see
## FLEE_SAFE_DIST): every new threat updates it, even mid-run, so the walker
## always runs from the latest blast, shot or player instead of a stale spot.
func panic_from(origin: Vector2, targeted: bool, chance: float) -> void:
	if _dead:
		return
	# HIGH never breaks: if some future caller tries to panic it, it just
	# looks at the noise and keeps its ground.
	if bravery == BRAVERY_HIGH:
		look_at_noise(origin)
		return
	if _rng.randf() > chance:
		look_at_noise(origin)
		return
	var dur := _rng.randf_range(2.2, 4.5) * (1.35 if targeted else 1.0)
	# Gunfire overrides a queued/active fist fight: MED and LOW both run.
	_pending_brawl = null
	if _state == STATE_FLEE:
		# Already bolting: remember the newest threat position and extend the
		# burst. The escape direction itself stays committed (see
		# _update_flee_dir hysteresis): re-picking it on every shot made a
		# shooter roughly beside the walker flip the tangent sign, and the
		# walker jittered back and forth in place.
		_flee_from = origin
		_flee_t = maxf(_flee_t, dur)
		return
	# Losing your nerve cancels a fist fight: drop the brawl and run.
	if _state == STATE_BRAWL:
		_end_brawl()
	_flee_from = origin
	_flee_t = maxf(_flee_t, dur)
	_flee_elapsed = 0.0
	_flee_mult = _rng.randf_range(FLEE_SPEED_MULT_MIN, FLEE_SPEED_MULT_MAX)
	if _state == STATE_CROSS:
		return # step off the asphalt first; _resume_walk_after_cross bolts
	if _state == STATE_DODGE:
		return # finish the sidestep; _finish_dodge starts the run
	if _state == STATE_WAIT:
		# Do not cancel a curb wait. Aborting it on every shot stuttered the
		# walker at the zebra; let the cross land, then _resume_walk_after_cross
		# starts the run (the flee timer is already armed above).
		return
	_begin_flee()


## Freeze and stare at where a shot came from without running. Used by MED
## walkers that did not roll to panic and by HIGH walkers (they are deciding
## how to answer instead of bolting).
func look_at_noise(origin: Vector2) -> void:
	_look_target = origin
	_look_node = null
	_look_kind = "gunshot"
	_look_has_target = true
	_look_hold = _rng.randf_range(1.6, 3.2)
	_look_lost_t = 0.0


func _begin_flee() -> void:
	if route.is_empty():
		_flee_t = 0.0
		return
	_state = STATE_FLEE
	_state_t = 0.0
	_flee_elapsed = 0.0
	_brawl_target = null
	_brawl_swing = 0.0
	_update_flee_dir()


## Live-threat tracking (see FLEE_SAFE_DIST): while fleeing, the closest of
## the stored threat and the live player wins, so a walker always knows the
## latest position of an approaching player instead of running from where the
## first shot landed. Only applies inside the safe radius — a far-away player
## never hijacks a blast run — and never while riding (hidden/parked driver).
func _track_live_threat() -> void:
	var pl := _find_player()
	if pl == null or not is_instance_valid(pl):
		return
	if pl.has_method("is_dead") and bool(pl.call("is_dead")):
		return
	if pl.has_method("is_in_car") and bool(pl.call("is_in_car")):
		return
	var pp: Vector2 = (pl as Node2D).global_position
	if pp.distance_to(global_position) >= FLEE_SAFE_DIST:
		return
	if pp.distance_to(global_position) \
			< _flee_from.distance_to(global_position):
		_flee_from = pp


## Pick the tangent direction that increases the distance from the stored
## threat (see _flee_from), which may be against the strip's one-way flow
## (the panic exception to keep-right); `side` is restored when the run ends.
## Hysteresis: a threat standing beside the road gives `along` a value near
## zero, and the sign of that noise used to flip the direction each time a new
## shot landed. Keep the current heading until the threat is clearly behind us.
func _update_flee_dir() -> void:
	if route.is_empty():
		return
	var route_tangent: Vector2 = _point_at(s)["tangent"]
	var away := global_position - _flee_from
	var along := route_tangent.dot(away)
	if absf(along) > FLEE_DIRECTION_DEADZONE:
		dir_sign = 1 if along > 0.0 else -1


## Manager feed query (pedestrians.armed_threats): true while this walker is
## itself a drawn-weapon threat (pistol out in STATE_SHOOT). Fists never count.
func is_armed_threat() -> bool:
	return _hostile and not _dead


## Facing this threat aims along, in Godot space. The hostile torso turns onto
## the target (see _advance_shoot), so _face is the barrel direction.
func threat_dir() -> Vector2:
	return Vector2.RIGHT.rotated(_face)


## Drawn-weapon scare (see the WEAPON_* consts). Throttled like the traffic
## scan; the manager's armed_threats feed is the only per-frame shared cost.
## LOW bolts when it can see a drawn weapon (victim FOV + clear ray); MED
## bolts when a drawn weapon is pointed at it (attacker aim cone + clear ray,
## regardless of which way the walker faces). HIGH never scares: it answers a
## sustained gun aim with its own pistol instead (see _scan_aim_intimidation).
## Reactions reuse panic_from so mid-crossing walkers queue the run for the far
## curb, brawls break like they do for gunfire, and an in-progress run extends.
func _scan_weapon_scare(delta: float) -> void:
	if _state == STATE_SHOOT:
		return # already answering; another gun neither re-arms nor scares it
	_weapon_scan_t -= delta
	if _weapon_scan_t > 0.0:
		return
	_weapon_scan_t = 1.0 / WEAPON_SCARE_SCAN_HZ
	if bravery == BRAVERY_HIGH:
		_scan_aim_intimidation()
		return
	var mgr := get_parent()
	if mgr == null or not mgr.has_method("armed_threats"):
		return
	var threats: Array = mgr.call("armed_threats")
	if threats.is_empty():
		return
	var body_fwd := Vector2.RIGHT.rotated(_face)
	var head_fwd := Vector2.RIGHT.rotated(_face + _look_yaw)
	var fov_cos := WEAPON_SPOT_FOV_COS
	if _state == STATE_WAIT or _state == STATE_CROSS:
		fov_cos = WEAPON_SPOT_FOV_COS_CROSS
	var here := global_position
	for e in threats:
		if not (e is Dictionary):
			continue
		var node_var: Variant = e.get("node", null)
		if node_var == null or not is_instance_valid(node_var):
			continue # hostile freed between feed refresh and this scan
		var node := node_var as Node2D
		if node == null or node == self:
			continue # never scare from your own muzzle
		var tpos: Vector2 = e.get("pos", Vector2.ZERO)
		var to := tpos - here
		var d := to.length()
		if d < 1.0:
			continue
		if bravery == BRAVERY_LOW:
			if d > WEAPON_SPOT_DIST:
				continue
			var to_norm := to / d
			if to_norm.dot(body_fwd) < fov_cos \
					and to_norm.dot(head_fwd) < fov_cos:
				continue # behind the walker: not spotted
			if not _has_line_of_sight(tpos, node, true):
				continue # walls/cars block the scare, like a punch
			panic_from(tpos, true, 1.0)
			return
		elif bravery == BRAVERY_MED:
			if d > WEAPON_AIM_DIST:
				continue
			var tdir: Vector2 = e.get("dir", Vector2.ZERO)
			if tdir.length_squared() < 0.5:
				continue
			var aim_at := (here - tpos) / d
			if tdir.normalized().dot(aim_at) < WEAPON_AIM_COS:
				continue # not pointed at this walker
			if not _has_line_of_sight(tpos, node, true):
				continue
			panic_from(tpos, true, 1.0)
			return


## Sustained-aim intimidation for HIGH bravery (see AIM_INTIMIDATE_*). While the
## on-foot player keeps a gun (pistol/AK) pointed at this walker inside
## AIM_INTIMIDATE_DIST with a clear layer-1 ray, the timer builds by one scan
## interval per successful check; any break (holstered, out of cone/range,
## blocked ray, riding/dead player, walker already fighting) resets it. Past
## AIM_INTIMIDATE_TIME the walker draws and retaliates (hostility is permanent,
## like a gunshot answer); a mid-crossing/mid-dodge walker queues the fight for the
## far curb instead of rooting on the asphalt. The fairness cap mirrors the
## gunshot fan-out: when too many walkers are already shooting, the timer holds
## at threshold and stares instead of stacking another pistol.
func _scan_aim_intimidation() -> void:
	if _dead or _hostile:
		_aim_intimidate_t = 0.0
		return
	var player := _find_player()
	if player == null or not is_instance_valid(player):
		_aim_intimidate_t = 0.0
		return
	if player.has_method("is_dead") and bool(player.call("is_dead")):
		_aim_intimidate_t = 0.0
		return
	if player.has_method("is_in_car") and bool(player.call("is_in_car")):
		_aim_intimidate_t = 0.0
		return
	var w: Variant = player.get("my_weapon")
	if w == null or (String(w) != "pistol" and String(w) != "ak-47"):
		_aim_intimidate_t = 0.0
		return
	var here := global_position
	var ppos: Vector2 = (player as Node2D).global_position
	var to_walker := here - ppos
	var d := to_walker.length()
	if d < 1.0 or d > AIM_INTIMIDATE_DIST:
		_aim_intimidate_t = 0.0
		return
	var pdir := Vector2.ZERO
	if player.has_method("facing_dir"):
		pdir = (player.call("facing_dir") as Vector2)
	if pdir.length_squared() < 0.5:
		_aim_intimidate_t = 0.0
		return
	if pdir.normalized().dot(to_walker / d) < AIM_INTIMIDATE_COS:
		_aim_intimidate_t = 0.0
		return # gun not pointed at this walker
	if not _has_line_of_sight(ppos, player, true):
		_aim_intimidate_t = 0.0
		return # walls/cars block the intimidation, like the MED scare
	_aim_intimidate_t += 1.0 / WEAPON_SCARE_SCAN_HZ
	if _aim_intimidate_t < AIM_INTIMIDATE_TIME:
		return
	# Timer full: try to draw. Mid-crossing/dodge queues for the far curb (see
	# react_to_gunshot); too many active shooters holds at threshold.
	if _state == STATE_CROSS or _state == STATE_DODGE:
		if _pending_retaliate == null or not is_instance_valid(_pending_retaliate):
			_pending_retaliate = player
		_aim_intimidate_t = AIM_INTIMIDATE_TIME
		look_at_noise(ppos)
		return
	if get_tree() != null \
			and get_tree().get_nodes_in_group("hostile_pedestrians").size() \
				>= AIM_INTIMIDATE_MAX_SHOOTERS:
		_aim_intimidate_t = AIM_INTIMIDATE_TIME
		look_at_noise(ppos)
		return
	if retaliate(player):
		_aim_intimidate_t = 0.0
	else:
		# Cannot draw here (no route / brawl race): hold and stare, retry next
		# scan instead of resetting the earned intimidation.
		_aim_intimidate_t = AIM_INTIMIDATE_TIME
		look_at_noise(ppos)


func _advance_flee(delta: float) -> void:
	_flee_t = maxf(_flee_t - delta, 0.0)
	_flee_elapsed += delta
	_track_live_threat()
	_update_flee_dir()
	if _flee_elapsed >= FLEE_MAX_TIME:
		_end_flee()
		return
	if _flee_t <= 0.0:
		# The entry burst lapsed: keep running while still inside the threat
		# radius, so a chaser or a nearby crater cannot wait out a 3 s timer.
		if global_position.distance_to(_flee_from) < FLEE_SAFE_DIST:
			_flee_t = FLEE_EXTEND_STEP
		else:
			_end_flee()
			return
	var road_len := float(route.get("len", 0.0))
	if road_len < 1.0:
		_end_flee()
		return
	var lat_step := _update_sidewalk_avoid(delta, _speed * _flee_mult)
	if _avoid_hold:
		# Panic must keep running away: unlike a casual walk it never
		# reverses toward the threat, so after a short hold it shoves through
		# with the current offset instead of freezing in place.
		_avoid_hold_t += delta
		position = _route_pos_with_avoid()
		if _avoid_hold_t >= FLEE_HOLD_TIMEOUT:
			_avoid_hold_t = 0.0
			_avoid_hold = false
			_avoid_sign = 0.0
		return
	_avoid_hold_t = 0.0
	var flee_allow := _speed * _flee_mult * delta
	# Same constant-speed tradeoff as the walk: panic is fast enough without
	# the sidestep adding to it.
	var step := sqrt(maxf(flee_allow * flee_allow - lat_step * lat_step, 0.0))
	var next_s := s + float(dir_sign) * step
	# The end of the block is a corner. Panic keeps running: cross the side
	# street on its zebra and carry on along this road (see
	# _flee_cross_side_street) instead of holding the curb for the rest of
	# the timer. Without a crosswalk there the walker still holds the corner,
	# because ending the run handed it back to the crossing logic and the next
	# shot restarted it — the "spazzing at the crosswalk" loop.
	if next_s <= 0.0 or next_s >= road_len:
		s = clampf(next_s, 0.0, road_len)
		position = _route_pos_with_avoid()
		_flee_cross_side_street()
		return
	var lim := _block_distance_ahead()
	if lim < step:
		s += float(dir_sign) * maxf(lim - 0.5, 0.0)
		position = _route_pos_with_avoid()
		_flee_cross_side_street()
		return
	s = next_s
	position = _route_pos_with_avoid()


## At a junction corner, cross the side street on the zebra painted across
## it and keep running along this road. The junction links were built by
## pedestrians.gd (_add_links), and only a corner whose crossing road carries
## a crosswalk qualifies; ties between the candidate roads are broken by the
## zebra nearest this corner. Returns true when the cross has started.
func _flee_cross_side_street() -> bool:
	var links: Array = route.get("links", [])
	if links.is_empty():
		return false
	var road_len := float(route.get("len", 0.0))
	for item in links:
		var link: Dictionary = item
		var js := float(link["s"])
		# The merged block that contains this junction: two junctions close
		# enough that their gapped sidewalk ranges touch share one hole, so
		# the walker must clear all of it, not only this junction's range.
		var blk_a := float(link["a"])
		var blk_b := float(link["b"])
		for bi in (route.get("blocks", []) as Array):
			var bd: Dictionary = bi
			if float(bd["a"]) - 0.5 <= js and js <= float(bd["b"]) + 0.5:
				blk_a = minf(blk_a, float(bd["a"]))
				blk_b = maxf(blk_b, float(bd["b"]))
		# Only the junction we just hit: the block edge we stopped against.
		var edge := blk_a if dir_sign > 0 else blk_b
		if absf(edge - s) > 120.0:
			continue
		var target := blk_b + 20.0 if dir_sign > 0 else blk_a - 20.0
		if target <= 0.5 or target >= road_len - 0.5:
			continue
		# Pick the crosswalk across a side street at this corner.
		var best_z: Dictionary = {}
		var best_d := INF
		for zi in (link["zebras"] as Array):
			var z: Dictionary = zi
			var d := (z["center"] as Vector2).distance_squared_to(global_position)
			if d < best_d:
				best_d = d
				best_z = z
		if best_z.is_empty():
			continue
		# Stay on this sidewalk and keep the panic heading: the walker is
		# running across the side street's crosswalk, not turning back.
		# `_cross_road_tan` is the side street's tangent so its cars yield.
		_cross_road_tan = best_z["tan"] as Vector2
		_cross_from = global_position
		_cross_to = _route_pos_at(target)
		_cross_s = target
		_cross_side = side
		_cross_keep_dir = true
		_pending_zebra = {}
		_cross_dur = maxf(_cross_from.distance_to(_cross_to) \
			/ maxf(_speed * _flee_mult, 1.0), 0.2)
		_cross_t = 0.0
		_cross_avoid = 0.0
		_cross_avoid_target = 0.0
		_cross_avoid_scan_t = 0.0
		_state = STATE_CROSS
		_state_t = 0.0
		return true
	return false


func _end_flee() -> void:
	_flee_t = 0.0
	_flee_elapsed = 0.0
	_state = STATE_WALK
	_state_t = 0.0
	# Back to the one-way rule: normal walking follows the strip's tangent.
	dir_sign = side


# ---------------------------------------------------------------- traffic dodge

## Look for a car that is about to run this walker over. The manager caches a
## feed of the fast cars in the fleet (pedestrians.threat_cars), so this is a
## short loop over nearby traffic rather than a per-walker city query. Scan on
## a staggered timer; the manager feed already filters out slow/parked cars.
##
## "In the FOV" means the car sits inside the walker's forward cone, either
## the body facing or the current head gaze (a walker waiting at a zebra looks
## sideways down the road). "Speeding towards them" means a predicted closest
## approach inside DODGE_HORIZON that passes within the car's swept half-width
## plus a walker radius. The most imminent threat wins, so a second car does
## not distract from the one that will arrive first.
func _scan_traffic(delta: float) -> void:
	if _state == STATE_SHOOT or _state == STATE_BRAWL:
		return # a fight holds the walker in place; do not break it here
	if _dodge_cd > 0.0:
		return
	_dodge_scan_t -= delta
	if _dodge_scan_t > 0.0:
		return
	_dodge_scan_t = 1.0 / DODGE_SCAN_HZ
	var mgr := get_parent()
	if mgr == null or not mgr.has_method("threat_cars"):
		return
	var cars: Array = mgr.call("threat_cars")
	if cars.is_empty():
		return
	var body_fwd := Vector2.RIGHT.rotated(_face)
	var head_fwd := Vector2.RIGHT.rotated(_face + _look_yaw)
	var fov_cos := DODGE_FOV_COS
	if _state == STATE_WAIT or _state == STATE_CROSS:
		fov_cos = DODGE_FOV_COS_CROSS
	var here := global_position
	var best: Dictionary = {}
	var best_t := INF
	for e in cars:
		var car_var: Variant = e.get("node", null)
		if car_var == null or not is_instance_valid(car_var):
			continue # car freed between feed refresh and this scan
		var car := car_var as Node2D
		if car == null:
			continue
		var vel: Vector2 = e.get("vel", Vector2.ZERO)
		var speed := vel.length()
		if speed < DODGE_MIN_CAR_SPEED:
			continue
		var car_pos := car.global_position
		var rel := here - car_pos
		var dist := rel.length()
		# Any car that could arrive inside the horizon, plus the clearance
		# band around the walker (a perpendicular pass can sit farther out
		# along the velocity line than speed * horizon from its bumper).
		if dist < 1.0 or dist > speed * DODGE_HORIZON + DODGE_MAX_DIST:
			continue
		var to_car := -rel / dist
		if to_car.dot(body_fwd) < fov_cos \
				and to_car.dot(head_fwd) < fov_cos:
			continue # behind the walker: it cannot see this one
		var along := rel.dot(vel)
		if along <= 0.0:
			continue # moving away
		var t := along / (speed * speed)
		if t > DODGE_HORIZON:
			continue
		var closest := car_pos + vel * t
		var half: Vector2 = e.get("half", Vector2(160.0, 100.0))
		var clearance := maxf(half.y, 160.0) + PED_CLEAR_RADIUS + DODGE_MARGIN
		if closest.distance_to(here) > clearance:
			continue # it will pass clear of the body
		if t < best_t:
			best_t = t
			best = {"pos": car_pos, "vel": vel, "half": half}
	if best.is_empty():
		return
	var bpos: Vector2 = best["pos"]
	var bvel: Vector2 = best["vel"]
	var bhalf: Vector2 = best["half"]
	_begin_dodge(bpos, bvel, bhalf)


## Commit to a side-step off the car's predicted path. The escape side is the
## one the walker already sits on (so it does not cross the bumper); when it
## stands on the centerline the sidewalk side wins. The step is clamped by the
## time left before the car arrives, so a distant car gets a full step and a
## close one still gets the best possible move.
func _begin_dodge(car_pos: Vector2, vel: Vector2, half: Vector2) -> void:
	var speed := vel.length()
	if speed < 1.0 or route.is_empty():
		return
	var dir := vel / speed
	var n := Vector2(-dir.y, dir.x)
	var rel := global_position - car_pos
	var along := rel.dot(dir)
	if along <= 0.0:
		return
	var t := clampf(along / speed, 0.08, DODGE_HORIZON)
	var closest := car_pos + dir * along
	var offset := global_position - closest
	var lat := offset.dot(n)
	var clearance := maxf(half.y, 160.0) + PED_CLEAR_RADIUS + DODGE_MARGIN
	var escape_sign := 1.0 if lat >= 0.0 else -1.0
	if absf(lat) < 10.0:
		# Almost dead centre: step toward the walker's own sidewalk (away from
		# the roadway) so the dash does not run into the lane it is escaping.
		var tan: Vector2 = _point_at(s)["tangent"]
		var u := Vector2(-tan.y, tan.x) * float(side)
		escape_sign = 1.0 if n.dot(u) >= 0.0 else -1.0
	var reach := maxf(_speed * DODGE_SPEED_MULT * t, DODGE_MIN_DIST)
	var escape := clampf(clearance - absf(lat), DODGE_MIN_DIST, DODGE_MAX_DIST)
	escape = minf(escape, reach)
	var tan2: Vector2 = _point_at(s)["tangent"] * float(dir_sign)
	var p := global_position
	# Prefer the pure lateral step. Fall back to a shorter one, then a run
	# along the sidewalk, then the far side of the path — and finally the
	# best-effort lateral step even if the city test dislikes it, because
	# being run over is worse than clipping a lawn.
	var candidates := [
		p + n * escape_sign * escape,
		p + n * escape_sign * maxf(escape * 0.6, DODGE_MIN_DIST * 0.7),
		p + tan2 * escape,
		p - tan2 * escape,
		p - n * escape_sign * escape,
	]
	var target := p + n * escape_sign * escape
	var mgr := get_parent()
	var can_check := mgr != null and mgr.has_method("dodge_spot_clear")
	for cand in candidates:
		var q: Vector2 = cand
		if not can_check or bool(mgr.call("dodge_spot_clear", q)):
			target = q
			break
	_dodge_phase = 0
	_dodge_from = p
	_dodge_to = target
	_dodge_t = 0.0
	_dodge_dur = clampf(p.distance_to(target) \
		/ maxf(_speed * DODGE_SPEED_MULT, 1.0), 0.12, 0.55)
	_dodge_side = side
	_dodge_s = s
	_pending_zebra = {}
	_cross_keep_dir = false
	_cross_road_tan = Vector2.ZERO
	_cross_from = Vector2.ZERO
	_cross_to = Vector2.ZERO
	_state = STATE_DODGE
	_state_t = 0.0
	_face_target = (target - p).angle()
	_clear_look()
	_look_yaw = 0.0
	_body_look = 0.0


## Phase 0 dashes to the escape point; phase 1 walks back to the nearest
## sidewalk point, so the walker never teleports when it resumes its route.
func _advance_dodge(delta: float) -> void:
	_dodge_t += delta
	var k := clampf(_dodge_t / maxf(_dodge_dur, 0.001), 0.0, 1.0)
	# Ease out: the first half of the dash covers most of the distance, which
	# reads as a reflex rather than a slow sidestep.
	var e := 1.0 - pow(1.0 - k, 2.0)
	position = _dodge_from.lerp(_dodge_to, e)
	if k < 1.0:
		return
	if _dodge_phase == 0:
		_dodge_phase = 1
		_begin_dodge_return()
	else:
		_finish_dodge()


func _begin_dodge_return() -> void:
	var snap := _nearest_route_snapshot(global_position)
	_dodge_s = float(snap["s"])
	_dodge_side = int(snap["side"])
	_dodge_from = global_position
	_dodge_to = snap["pos"]
	_dodge_t = 0.0
	var d := _dodge_from.distance_to(_dodge_to)
	_dodge_dur = clampf(d / maxf(_speed * DODGE_SPEED_MULT, 1.0), 0.08, 0.45)
	if d < 2.0:
		_finish_dodge()


func _finish_dodge() -> void:
	_dodge_phase = 0
	_dodge_cd = DODGE_COOLDOWN
	s = clampf(_dodge_s, 0.0,
		maxf(float(route.get("len", 0.0)) - 0.01, 0.0))
	side = _dodge_side
	dir_sign = side
	_cross_keep_dir = false
	_cross_road_tan = Vector2.ZERO
	_cross_from = Vector2.ZERO
	_cross_to = Vector2.ZERO
	_pending_zebra = {}
	_avoid_lat = 0.0
	_avoid_target = 0.0
	_avoid_hold = false
	_avoid_hold_t = 0.0
	_avoid_sign = 0.0
	_avoid_clear_n = 0
	_avoid_prev_sign = 0.0
	_avoid_cool = 0.0
	_avoid_player = false
	_avoid_urgent = false
	_avoid_mag = AVOID_SHIFT
	position = _route_pos_with_avoid()
	# Reuses the landing path: a queued retaliate / punch reaction or a still
	# running panic resumes normally, otherwise this puts us back in STATE_WALK.
	_resume_walk_after_cross()
	position = _route_pos_with_avoid()


## Slow/static car avoidance: the traffic dodge only fires for fast cars, so a
## stopped or creeping car (parked row, queued traffic, a player-parked car on
## the sidewalk) or the standing/walking player would otherwise be walked
## straight through. This keeps a
## throttled scan of the manager's car_block_at feed ahead of the walker and
## eases a lateral sidestep around the blocker. The bypass side is committed
## once per encounter and kept until the path is clearly free (see
## AVOID_CLEAR_SCANS); re-picking every scan zigzagged. `lat_cap` bounds the
## sidestep speed so the detour never outruns the walk itself; the frame's
## lateral travel is returned so the caller can trade forward progress for it
## and hold total speed constant. Returns through _avoid_target / _avoid_hold:
## a clear side to step to, or hold when both sides are blocked.
func _update_sidewalk_avoid(delta: float, lat_cap: float) -> float:
	_avoid_scan_t -= delta
	_avoid_cool = maxf(_avoid_cool - delta, 0.0)
	if _avoid_scan_t <= 0.0:
		_avoid_scan_t = 1.0 / AVOID_SCAN_HZ
		_pick_sidewalk_avoid()
	# Exponential approach, capped: gentle turn-in that steepens, then
	# settles asymptotically — no straight-line ramp, no saturation kink.
	# The cap only binds far from the target, where both forms agree, so
	# lateral velocity stays continuous throughout.
	var resp := AVOID_RESP
	var cap := minf(lat_cap, AVOID_EASE_RATE) * delta
	if _avoid_player and not _avoid_urgent:
		# Slope-limited player dip: lateral never eats the whole frame budget,
		# so the walker keeps striding forward through the pass (no in-place
		# sidestep, no sharp corners). Slope m takes a m/sqrt(1+m*m) share.
		resp = PLAYER_AVOID_RESP
		cap = minf(cap, lat_cap * delta * PLAYER_AVOID_SLOPE \
			/ sqrt(1.0 + PLAYER_AVOID_SLOPE * PLAYER_AVOID_SLOPE))
	var d := _avoid_target - _avoid_lat
	var exp_step := d * (1.0 - exp(-resp * delta))
	var applied := clampf(exp_step, -cap, cap)
	_avoid_lat += applied
	return applied


func _pick_sidewalk_avoid() -> void:
	_avoid_hold = false
	if route.is_empty():
		_avoid_target = 0.0
		_avoid_sign = 0.0
		_avoid_clear_n = 0
		_avoid_prev_sign = 0.0
		_avoid_cool = 0.0
		_avoid_player = false
		_avoid_urgent = false
		return
	var mgr := get_parent()
	if mgr == null or not mgr.has_method("car_block_at"):
		_avoid_target = 0.0
		_avoid_sign = 0.0
		_avoid_clear_n = 0
		_avoid_prev_sign = 0.0
		_avoid_cool = 0.0
		_avoid_player = false
		_avoid_urgent = false
		return
	var fr := _point_at(s)
	var tangent: Vector2 = fr["tangent"]
	var u := Vector2(-tangent.y, tangent.x)
	var road_len := float(route.get("len", 0.0))
	var ahead_s := clampf(s + float(dir_sign) * AVOID_LOOKAHEAD,
		0.0, maxf(road_len - 0.01, 0.0))
	var base_fut := _route_pos_at(ahead_s)
	var blocker: Dictionary = mgr.call("car_block_at", base_fut, AVOID_MARGIN)
	var ref_pt: Vector2 = base_fut
	if blocker.is_empty():
		blocker = mgr.call("car_block_at", global_position,
			AVOID_MARGIN * 0.7)
		if blocker.is_empty():
			_release_sidewalk_avoid(mgr, base_fut, road_len)
			return
		ref_pt = global_position
	_avoid_clear_n = 0
	# A committed side sticks for the whole encounter: re-picking every scan
	# is what zigzagged, because once stepped aside the car reads as being on
	# the other side. Just keep walking the committed detour; only verify it
	# is still free, and hold (never flip) if something new blocks it.
	if _avoid_sign != 0.0:
		var keep := _avoid_sign * _avoid_mag
		var q := base_fut + u * keep
		var can_check := mgr.has_method("dodge_spot_clear")
		var keep_ok := (not can_check or bool(mgr.call("dodge_spot_clear", q))) \
				and (mgr.call("car_block_at", q, 50.0) as Dictionary).is_empty()
		if _avoid_player and keep_ok \
				and bool(blocker.get("player", false)):
			# The future probe alone can read clear past a point obstacle while
			# the committed line still runs through the player: verify the line
			# at the player's own position too (pure geometry, no extra query).
			var cpos0: Vector2 = blocker["pos"]
			var lat_here0 := (cpos0 - global_position).dot(u)
			var bhalf0: Vector2 = blocker.get("half", Vector2(70.0, 70.0))
			var byaw0: float = float(blocker.get("yaw", 0.0))
			var bfx0 := Vector2(cos(byaw0), sin(byaw0))
			var bfy0 := Vector2(-sin(byaw0), cos(byaw0))
			var need := bhalf0.x * absf(bfx0.dot(u)) \
				+ bhalf0.y * absf(bfy0.dot(u)) + 60.0
			if absf(keep - lat_here0 - _avoid_lat) < need:
				keep_ok = false
		if keep_ok:
			_avoid_target = keep
			return
		if _avoid_player and not bool(blocker.get("player", false)):
			# Obstacle changed under us (the player left and a car now blocks
			# the line): re-pick fresh against the car instead of holding a
			# player-sized line against car-sized geometry. Falls through to
			# the car selection below with the same blocker.
			_avoid_sign = 0.0
			_avoid_player = false
			_avoid_urgent = false
		else:
			_avoid_target = _avoid_lat
			_avoid_hold = true
			return
	var cpos: Vector2 = blocker["pos"]
	if bool(blocker.get("player", false)):
		_pick_player_avoid(mgr, u, base_fut, blocker)
		return
	var lat := (cpos - ref_pt).dot(u)
	var cur := _avoid_lat
	# Size the sidestep from the blocker's real extent along the avoidance
	# axis (plus body radius and clearance): a car sitting sideways needs a
	# full car-length step, not the minimum nudge.
	var byaw: float = float(blocker.get("yaw", 0.0))
	var bhalf: Vector2 = blocker.get("half", Vector2(160.0, 100.0))
	var fx := Vector2(cos(byaw), sin(byaw))
	var fy := Vector2(-sin(byaw), cos(byaw))
	var ext := bhalf.x * absf(fx.dot(u)) + bhalf.y * absf(fy.dot(u))
	_avoid_mag = maxf(AVOID_SHIFT, ext + AVOID_SLACK)
	var cand := -signf(lat - cur) * _avoid_mag
	if absf(lat - cur) < 120.0:
		# Near-dead-centre on the strip: step outward (away from the roadway)
		# rather than into traffic.
		cand = float(side) * _avoid_mag
	var can_check2 := mgr.has_method("dodge_spot_clear")
	var order: Array = [cand, -cand]
	if _avoid_cool > 0.0 and _avoid_prev_sign != 0.0 \
			and signf(_avoid_prev_sign) != signf(cand):
		# Recaptured right after a release: retry the previous side first.
		# Both candidates are still validated below, so this only orders.
		order = [-cand, cand]
	for target in order:
		var t := float(target)
		if absf(t) < 0.5:
			continue
		var q2 := base_fut + u * t
		if can_check2 and not bool(mgr.call("dodge_spot_clear", q2)):
			continue
		if not (mgr.call("car_block_at", q2, 50.0) as Dictionary).is_empty():
			continue
		_avoid_target = t
		_avoid_sign = signf(t)
		return
	_avoid_target = cur
	_avoid_hold = true


## Player-dip encounter (see PLAYER_AVOID_*): the player is a point obstacle,
## so commit a smaller width and pick the side away from the player measured at
## the walker — the 650 px-ahead probe may already sit past them, and measuring
## there used to commit the walker's own side and march straight through. Each
## candidate must clear the future probe (dodge_spot_clear + car_block_at, like
## cars) AND pass geometrically clear of the player at the player's own
## position; the committed line is re-verified the same way every scan.
func _pick_player_avoid(mgr: Node, u: Vector2, base_fut: Vector2,
		blocker: Dictionary) -> void:
	_avoid_clear_n = 0
	_avoid_player = true
	var cpos: Vector2 = blocker.get("pos", global_position)
	_avoid_urgent = global_position.distance_to(cpos) <= PLAYER_AVOID_URGENT_DIST
	var bhalf: Vector2 = blocker.get("half", Vector2(70.0, 70.0))
	var byaw: float = float(blocker.get("yaw", 0.0))
	var bfx := Vector2(cos(byaw), sin(byaw))
	var bfy := Vector2(-sin(byaw), cos(byaw))
	var bext := bhalf.x * absf(bfx.dot(u)) + bhalf.y * absf(bfy.dot(u))
	_avoid_mag = maxf(PLAYER_AVOID_SHIFT, bext + AVOID_SLACK)
	var cur := _avoid_lat
	# Blocker lateral relative to the walker's actual (already offset) feet:
	# stepping away from this side always opens clearance, whatever the far
	# probe reads.
	var lat_here := (cpos - global_position).dot(u)
	var cand := -signf(lat_here) * _avoid_mag
	if absf(lat_here) < 120.0:
		# Near-dead-centre: step outward (away from the roadway) rather than
		# into traffic.
		cand = float(side) * _avoid_mag
	var need := bext + 60.0 # player half + strictest probe margin
	var order: Array = [cand, -cand]
	if _avoid_cool > 0.0 and _avoid_prev_sign != 0.0 \
			and signf(_avoid_prev_sign) != signf(cand):
		# Recaptured right after a release: retry the previous side first.
		order = [-cand, cand]
	var can_check := mgr.has_method("dodge_spot_clear")
	for target in order:
		var t := float(target)
		if absf(t) < 0.5:
			continue
		# The offset line at the player's own position must pass clear of
		# them: |line lateral - player lateral| in the walker's frame.
		if absf(t - lat_here - cur) < need:
			continue
		var q2 := base_fut + u * t
		if can_check and not bool(mgr.call("dodge_spot_clear", q2)):
			continue
		if not (mgr.call("car_block_at", q2, 50.0) as Dictionary).is_empty():
			continue
		_avoid_target = t
		_avoid_sign = signf(t)
		return
	_avoid_target = cur
	_avoid_hold = true


## Release path for the sidewalk sidestep (both probes clear). An uncommitted
## walker just stays centred; a committed one releases only once the whole
## lookahead span ahead reads clear (see _avoid_span_clear). Releasing on the
## far probe alone weaves back into a long/diagonal blocker that is still
## alongside, and the release/recapture switching then eats the frame's motion
## budget laterally (see _advance_walk's constant-speed tradeoff), so the
## walker paces in place instead of passing.
func _release_sidewalk_avoid(mgr: Node, base_fut: Vector2,
		road_len: float) -> void:
	if _avoid_sign == 0.0:
		_avoid_target = 0.0
		_avoid_clear_n = 0
		_avoid_player = false
		_avoid_urgent = false
		return
	var fr := _point_at(s)
	var tangent: Vector2 = fr["tangent"]
	var u := Vector2(-tangent.y, tangent.x)
	var keep := _avoid_sign * _avoid_mag
	var q := base_fut + u * keep
	var can_check := mgr.has_method("dodge_spot_clear")
	if (can_check and not bool(mgr.call("dodge_spot_clear", q))) \
			or not (mgr.call("car_block_at", q, 50.0) as Dictionary).is_empty():
		# Something new on the detour line: freeze on it, never flip sides.
		_avoid_clear_n = 0
		_avoid_target = _avoid_lat
		_avoid_hold = true
		return
	if not _avoid_span_clear(mgr, road_len):
		# Blocker still alongside: keep walking the committed detour.
		_avoid_clear_n = 0
		_avoid_target = keep
		return
	_avoid_clear_n += 1
	_avoid_target = keep
	if _avoid_clear_n >= AVOID_CLEAR_SCANS:
		_avoid_prev_sign = _avoid_sign
		_avoid_cool = AVOID_SIDE_MEMORY
		_avoid_target = 0.0
		_avoid_sign = 0.0
		_avoid_player = false
		_avoid_urgent = false


## True when no blocker sits on the walker's strip anywhere in the lookahead
## span ahead (sampled centreline points, not just the far probe). A single
## far-point probe reads clear while a long or diagonal obstacle is still
## alongside the walker.
func _avoid_span_clear(mgr: Node, road_len: float) -> bool:
	var dir := float(dir_sign)
	for i in range(AVOID_SPAN_SAMPLES + 1):
		var arc := s + dir * AVOID_LOOKAHEAD * float(i) / float(AVOID_SPAN_SAMPLES)
		arc = clampf(arc, 0.0, maxf(road_len - 0.01, 0.0))
		if not (mgr.call("car_block_at", _route_pos_at(arc),
				AVOID_MARGIN) as Dictionary).is_empty():
			return false
	return true


## Route point with the current sidewalk-avoidance offset applied. Walkers
## advance along `s` but render / collide (visually) off the centerline while
## skirting a car, then ease back once the path is clear.
func _route_pos_with_avoid() -> Vector2:
	return _route_pos_at_with_avoid(s)


func _route_pos_at_with_avoid(arc: float) -> Vector2:
	# Lane first (the walker's standing line), then the temporary car
	# sidestep on top; the detour eases back to the lane, not the center.
	var fr := _point_at(arc)
	var tangent: Vector2 = fr["tangent"]
	var u := Vector2(-tangent.y, tangent.x)
	return (fr["point"] as Vector2) \
		+ u * (float(side) * (float(route.get("off", 0.0)) + _lane) + _avoid_lat)


## True when a car sits anywhere on the fixed curb-to-curb segment this walker
## is about to walk. STATE_WAIT uses it to hold the curb instead of stepping
## into the body.
func _crossing_blocked() -> bool:
	if _cross_from.distance_squared_to(_cross_to) < 1.0:
		return false
	var mgr := get_parent()
	if mgr == null or not mgr.has_method("car_block_at"):
		return false
	var mid := (_cross_from + _cross_to) * 0.5
	for p in [_cross_from, mid, _cross_to]:
		if not (mgr.call("car_block_at", p, 70.0) as Dictionary).is_empty():
			return true
	return false


## Mid-crossing skirt: when a car sits on the zebra after the walker stepped
## off, bulge along the road axis to pass in front of / behind it instead of
## clipping through. Best effort only — the walker keeps moving so it never
## stops in the traffic lane. Like the sidewalk sidestep, the lateral motion
## is capped and returned so the crossing trades forward progress for it.
func _update_cross_avoid(delta: float, lat_cap: float) -> float:
	_cross_avoid_scan_t -= delta
	if _cross_avoid_scan_t <= 0.0:
		_cross_avoid_scan_t = 1.0 / AVOID_SCAN_HZ
		_pick_cross_avoid()
	# Same exponential approach as the sidewalk sidestep (see above).
	var d := _cross_avoid_target - _cross_avoid
	var exp_step := d * (1.0 - exp(-AVOID_RESP * delta))
	var cap := minf(lat_cap, AVOID_EASE_RATE) * delta
	var applied := clampf(exp_step, -cap, cap)
	_cross_avoid += applied
	return applied


## Cosine bump centred on the committed car position: 1 at the car, 0 a
## half-width away. The bulge peaks where the car actually sits instead of at
## mid-cross, so a car near either curb still gets full clearance.
static func _bump_fall(d: float) -> float:
	if absf(d) >= 1.0:
		return 0.0
	return 0.5 + 0.5 * cos(PI * d)


## Bulge weight at crossing position k (0..1) for the committed detour.
func _cross_bump(k: float) -> float:
	if _cross_bump_w <= 0.001:
		return sin(PI * clampf(k, 0.0, 1.0))
	return _bump_fall((k - _cross_bump_c) / _cross_bump_w)


func _pick_cross_avoid() -> void:
	if _cross_from.distance_squared_to(_cross_to) < 1.0:
		_cross_avoid_target = 0.0
		_cross_avoid_sign = 0.0
		_cross_clear_n = 0
		return
	var mgr := get_parent()
	if mgr == null or not mgr.has_method("car_block_at"):
		_cross_avoid_target = 0.0
		_cross_avoid_sign = 0.0
		_cross_clear_n = 0
		return
	var span := _cross_to - _cross_from
	if span.length_squared() < 1.0:
		_cross_avoid_target = 0.0
		_cross_avoid_sign = 0.0
		_cross_clear_n = 0
		return
	# A committed side is kept for the whole crossing: one deliberate bulge
	# around the car, never a mid-cross flip. The sin envelope in
	# _advance_cross lands the walker exactly on the far sidewalk. The
	# blocker query still runs first so a cleared path releases the detour.
	var x := span.normalized()
	var y := Vector2(-x.y, x.x)
	var k := clampf(_cross_t / maxf(_cross_dur, 0.001), 0.0, 1.0)
	var base := _cross_from.lerp(_cross_to, k)
	var ahead := _cross_from.lerp(_cross_to, clampf(k + 0.15, 0.0, 1.0))
	var blocker: Dictionary = mgr.call("car_block_at", ahead, 80.0)
	if blocker.is_empty():
		blocker = mgr.call("car_block_at", base, 70.0)
		if blocker.is_empty():
			_cross_clear_n += 1
			if _cross_clear_n >= AVOID_CLEAR_SCANS:
				_cross_avoid_target = 0.0
				_cross_avoid_sign = 0.0
			return
	_cross_clear_n = 0
	if _cross_avoid_sign != 0.0:
		_cross_avoid_target = _cross_avoid_sign * _cross_mag
		return
	var cpos: Vector2 = blocker["pos"]
	var vel: Vector2 = blocker.get("vel", Vector2.ZERO)
	var cyaw: float = float(blocker.get("yaw", 0.0))
	var chalf: Vector2 = blocker.get("half", Vector2(160.0, 100.0))
	var cfx := Vector2(cos(cyaw), sin(cyaw))
	var cfy := Vector2(-sin(cyaw), cos(cyaw))
	# Size the bulge AND centre it on the car: the offset peaks at the car's
	# own position along the span (with its real extent along both axes), so
	# a bumper near either curb gets full clearance instead of the mid-cross
	# peak of the old sin envelope.
	var ext_lat := chalf.x * absf(cfx.dot(y)) + chalf.y * absf(cfy.dot(y))
	_cross_mag = maxf(CROSS_AVOID_SHIFT, ext_lat + AVOID_SLACK)
	var L := span.length()
	var xc := clampf((cpos - _cross_from).dot(x) / maxf(L, 1.0), 0.0, 1.0)
	var ext_along := chalf.x * absf(cfx.dot(x)) + chalf.y * absf(cfy.dot(x))
	var bw := clampf(maxf((ext_along + AVOID_SLACK) / maxf(L, 1.0), _cross_mag * PI / (2.0 * maxf(L, 1.0) * AVOID_MAX_SLOPE)), 0.08, 0.9)
	var side_lat := (cpos - base).dot(y)
	var cand := -signf(side_lat) * _cross_mag
	if vel.length() > 250.0:
		var vlat := vel.normalized().dot(y)
		if absf(vlat) > 0.3:
			# Pass behind a moving car, not in front of it.
			cand = -signf(vlat) * _cross_mag
	elif absf(side_lat) < 100.0:
		cand = _cross_mag
	var can_check := mgr.has_method("dodge_spot_clear")
	for target in [cand, -cand]:
		var t := float(target)
		if absf(t) < 0.5:
			continue
		# Validate the real bulged path around the car, not just the middle.
		var ok := true
		for kk in [xc - bw, xc, xc + bw]:
			var kc := clampf(kk, 0.0, 1.0)
			var qb := _cross_from.lerp(_cross_to, kc) \
				+ y * t * _bump_fall((kc - xc) / bw)
			if can_check and not bool(mgr.call("dodge_spot_clear", qb)):
				ok = false
				break
			if not (mgr.call("car_block_at", qb, 70.0) as Dictionary).is_empty():
				ok = false
				break
		if not ok:
			continue
		_cross_avoid_target = t
		_cross_avoid_sign = signf(t)
		_cross_bump_c = xc
		_cross_bump_w = bw
		return


## Project a world point (the escape spot) back onto this walker's route so it
## can step onto the nearer sidewalk afterwards. Mirrors pedestrians.gd's route
## math: nearest segment, arclength, then the lateral side of that segment.
func _nearest_route_snapshot(p: Vector2) -> Dictionary:
	var pts: PackedVector2Array = route.get("pts", PackedVector2Array())
	var cum: PackedFloat32Array = route.get("cum", PackedFloat32Array())
	if pts.size() < 2 or cum.size() < pts.size():
		return {"s": s, "side": side, "pos": _route_pos()}
	var best_d := INF
	var best_s := s
	for i in range(pts.size() - 1):
		var a := pts[i]
		var b := pts[i + 1]
		var q := Geometry2D.get_closest_point_to_segment(p, a, b)
		var d := p.distance_squared_to(q)
		if d >= best_d:
			continue
		var seg := b - a
		var l2 := seg.length_squared()
		var f := 0.0
		if l2 > 0.0001:
			f = clampf((q - a).dot(seg) / l2, 0.0, 1.0)
		best_d = d
		best_s = cum[i] + (cum[i + 1] - cum[i]) * f
	var fr := _point_at(best_s)
	var tan: Vector2 = fr["tangent"]
	var u := Vector2(-tan.y, tan.x)
	var lateral := (p - (fr["point"] as Vector2)).dot(u)
	var snap_side := side
	if absf(lateral) > 8.0:
		snap_side = 1 if lateral > 0.0 else -1
	var off := float(route.get("off", 0.0))
	var snap_pos := (fr["point"] as Vector2) \
		+ u * float(snap_side) * (off + _lane)
	return {"s": best_s, "side": snap_side, "pos": snap_pos}


# ---------------------------------------------------------------- retaliation

## Manager query (pedestrians.hear_gunshot): walkers already shooting are not
## re-armed or panicked by another shot.
func is_hostile() -> bool:
	return _hostile


## True when this walker could take up a pistol right now (on the sidewalk,
## not mid-crossing). The manager uses it to pick a force-retaliation target.
func can_retaliate() -> bool:
	return not route.is_empty() and _state != STATE_CROSS and not _hostile


## Manager entry point: this walker decides to shoot back at `target`. Returns
## false when it has no route or is already occupied (a mid-crossing answer is
## queued by react_to_gunshot instead, so the walker is not rooted on asphalt).
## Hostility is permanent: the fight runs until the shooter or the target dies
## (there is no timer and no out-of-range surrender; see _chase_target).
func retaliate(target: Node2D) -> bool:
	if target == null or not is_instance_valid(target):
		return false
	if target.has_method("is_dead") and bool(target.call("is_dead")):
		return false
	if not can_retaliate():
		return false
	_aim_intimidate_t = 0.0 # a drawn gun earns a fresh 5 s after this fight
	_flee_t = 0.0 # the fight replaces any panic run
	_flee_elapsed = 0.0
	_brawl_target = null # and any fist fight / pending punch reaction
	_brawl_swing = 0.0
	_hostile = true
	_hostile_target = target
	_hostile_t = 0.0 # elapsed fight time (display only; fights never time out)
	_fire_cd = _rng.randf_range(0.25, 0.75)
	_recoil = 0.0
	_reset_aim_history()
	_state = STATE_SHOOT
	_state_t = 0.0
	_clear_look()
	_look_yaw = 0.0
	_body_look = 0.0
	if _arms != null:
		_arms.visible = true
	add_to_group("hostile_pedestrians")
	_face_target = (target.global_position - global_position).angle()
	return true


## Holster and hand control back to the walk/cross/flee logic. `silent` leaves
## the current state alone (used by reseat and by receive_bullet/receive_punch,
## which have just started a flee/brawl and must not be cancelled here). A
## pursuit may have carried the body off its sidewalk strip, so the route is
## re-seated under the body first (see _reseat_route_to_body): the state that
## takes over resumes from the nearest route point instead of snapping the
## walker back to its old arc. The walk path also glides home over the shove
## channel rather than teleporting.
func _end_hostility(silent: bool = false) -> void:
	if not _hostile:
		return
	_hostile = false
	_hostile_target = null
	_hostile_t = 0.0
	_fire_cd = 0.0
	_recoil = 0.0
	_flash_t = 0.0
	_reset_aim_history()
	remove_from_group("hostile_pedestrians")
	if _arms != null:
		_arms.visible = false
	if _muzzle_flash != null:
		_muzzle_flash.visible = false
	_reseat_route_to_body()
	if not silent:
		_state = STATE_WALK
		_state_t = 0.0
		_flee_t = 0.0
		_flee_elapsed = 0.0
		dir_sign = side
		_face_target = _tangent_angle()
		# Glide back onto the strip instead of snapping: the decaying shove
		# carries the body home while walking resumes from the re-seated arc.
		if not route.is_empty():
			var off := global_position - _route_pos()
			if off.length_squared() > 1.0:
				_shove = off


## Fight tick: face the target and hold fire while it is inside shoot_range;
## beyond the range the walker pursues it instead of holstering. Hostility has
## no timer and no out-of-range surrender — the fight ends only when the target
## dies (or this walker dies, see _die). `_hostile_t` is elapsed fight time,
## display/debug only.
func _advance_shoot(delta: float) -> void:
	if _hostile_target == null or not is_instance_valid(_hostile_target):
		_end_hostility()
		return
	# The run ends at 0 HP: a dead player is no longer a target. Holster at
	# once instead of tracking the respawn pose.
	if _hostile_target.has_method("is_dead") \
			and bool(_hostile_target.call("is_dead")):
		_end_hostility()
		return
	var target_pos := _hostile_target.global_position
	_record_aim_history(target_pos, delta)
	var to := target_pos - global_position
	var d := to.length()
	_face_target = to.angle()
	_hostile_t += delta
	if d > shoot_range:
		_chase_target(delta, to, d)
		return
	_fire_cd -= delta
	if _fire_cd > 0.0:
		return
	if not _has_line_of_sight(_hostile_target.global_position):
		_fire_cd = 0.2 # keep checking without wasting rounds into a wall
		return
	_fire_pistol()
	_fire_cd = _rng.randf_range(shoot_interval_min, shoot_interval_max)


## Pursuit step: close on the target at chase speed. The walker has no physics
## body and makes no route progress while chasing, so the step is free movement
## validated against walls/water (soft_spot_clear) and cars (car_block_at —
## traffic and parked cars block, but the on-foot player counts clear so the
## pursuer can stand on the target's own tile). A blocked step slides along the
## other axis; a fully blocked step holds ground. There is deliberately no
## stall timeout: a pursuer walled off from an unreachable target stays hostile
## and retries every frame until one of them dies.
func _chase_target(delta: float, to: Vector2, d: float) -> void:
	var dir := to / d
	var step := _speed * CHASE_SPEED_MULT * delta
	var here := global_position
	var want := here + dir * step
	var mgr := get_parent()
	if _chase_step_clear(mgr, want):
		position = want
		return
	var slide_x := Vector2(want.x, here.y)
	if _chase_step_clear(mgr, slide_x):
		position = slide_x
		return
	var slide_y := Vector2(here.x, want.y)
	if _chase_step_clear(mgr, slide_y):
		position = slide_y
		return


## True when a pursuit step can land at `p`: no wall/water (soft_spot_clear)
## and no car footprint — except the on-foot player, which the chaser must be
## able to reach (car_block_at flags it with "player": true).
func _chase_step_clear(mgr: Node, p: Vector2) -> bool:
	if mgr != null and mgr.has_method("soft_spot_clear") \
			and not bool(mgr.call("soft_spot_clear", p)):
		return false
	if mgr != null and mgr.has_method("car_block_at"):
		var blk: Dictionary = mgr.call("car_block_at", p, CHASE_CAR_MARGIN)
		if not blk.is_empty() and not bool(blk.get("player", false)):
			return false
	return true


## Re-seat the route under the body after a pursuit. A chase carries the walker
## off its sidewalk strip (free movement, no route progress), so whichever
## state takes over — walk, flee, brawl — must resume from the nearest route
## point instead of snapping the body back to its old arc. Projects the current
## position onto the route centerline (see _nearest_route_snapshot), adopts the
## nearest arc and the side the body actually sits on, and clears the stale
## sidestep offsets so walking starts fresh.
func _reseat_route_to_body() -> void:
	if route.is_empty():
		return
	var snap := _nearest_route_snapshot(global_position)
	s = clampf(float(snap["s"]), 0.0,
		maxf(float(route.get("len", 0.0)) - 0.01, 0.0))
	side = int(snap["side"])
	dir_sign = side
	_avoid_lat = 0.0
	_avoid_target = 0.0
	_avoid_hold = false
	_avoid_hold_t = 0.0
	_avoid_sign = 0.0
	_avoid_clear_n = 0
	_avoid_prev_sign = 0.0
	_avoid_cool = 0.0
	_avoid_player = false
	_avoid_urgent = false
	_avoid_mag = AVOID_SHIFT


## True when nothing solid stands between the muzzle (or the body centre for a
## fist fight) and the target. Layer 1 is the player body, cars and
## building/prop footprints, exactly what a bullet raycast stops on.
## `target_node` defaults to the shooter's own target so a brawler can test
## the player instead.
func _has_line_of_sight(target_pos: Vector2, target_node: Node2D = null,
		from_center: bool = false) -> bool:
	if not is_inside_tree():
		return false
	var space := get_world_2d().direct_space_state
	if space == null:
		return false
	var from := global_position
	if not from_center and _body_pivot != null:
		from = _body_pivot.to_global(Vector2(_muzzle_x, 0.0))
	var query := PhysicsRayQueryParameters2D.create(from, target_pos, 1)
	var hit: Dictionary = space.intersect_ray(query)
	if hit.is_empty():
		return true
	var t := target_node if target_node != null else _hostile_target
	return hit.get("collider") == t


## Drop the lagged-aim history so a fresh fight does not aim at a pose from a
## previous shoot-out. The first recorded frame becomes the fallback until the
## full lag window fills in.
func _reset_aim_history() -> void:
	_aim_age = 0.0
	_aim_hist_t.clear()
	_aim_hist_p.clear()


## Append the target's live pose to the lag buffer and drop anything older
## than AIM_HISTORY_SPAN. Sampled per frame with the real delta, so the lookback
## is a fixed wall-clock lag at any frame rate.
func _record_aim_history(target_pos: Vector2, delta: float) -> void:
	_aim_age += delta
	_aim_hist_t.append(_aim_age)
	_aim_hist_p.append(target_pos)
	var cutoff := _aim_age - AIM_HISTORY_SPAN
	var drop := 0
	while drop < _aim_hist_t.size() - 1 and _aim_hist_t[drop] < cutoff:
		drop += 1
	if drop > 0:
		_aim_hist_t = _aim_hist_t.slice(drop)
		_aim_hist_p = _aim_hist_p.slice(drop)


## The pose to aim a round at: the newest history sample at least
## `shoot_aim_lag` seconds old. Before that much history exists the oldest
## sample wins, so the first shot of a fight is not aimed at the map origin.
func _shoot_aim_point() -> Vector2:
	if _aim_hist_p.is_empty():
		if _hostile_target != null and is_instance_valid(_hostile_target):
			return _hostile_target.global_position
		return global_position
	var want := _aim_age - maxf(shoot_aim_lag, 0.0)
	for i in range(_aim_hist_t.size() - 1, -1, -1):
		if _aim_hist_t[i] <= want:
			return _aim_hist_p[i]
	return _aim_hist_p[0]


func _fire_pistol() -> void:
	if _hostile_target == null or not is_instance_valid(_hostile_target):
		return
	var from := global_position
	if _body_pivot != null:
		from = _body_pivot.to_global(Vector2(_muzzle_x, 0.0))
	# Aim where the target was a beat ago, not where it is now: a player who
	# keeps moving steps out of the line before the round arrives.
	var aim := _shoot_aim_point() - from
	if aim.length() < 1.0:
		return
	var dir := aim.normalized().rotated(
		deg_to_rad(_rng.randf_range(-shoot_spread_deg, shoot_spread_deg)))
	var holder := get_parent()
	if holder == null and get_tree() != null:
		holder = get_tree().current_scene
	if holder == null:
		return
	Bullet.spawn(holder, from, dir, Bullet.KIND_PISTOL, Vector2.ZERO, true)
	_recoil = 8.0
	_show_muzzle_flash()
	if _shot_audio != null:
		_shot_audio.pitch_scale = _rng.randf_range(0.94, 1.06)
		_shot_audio.play()


func _show_muzzle_flash() -> void:
	if _muzzle_flash == null:
		return
	var s := _rng.randf_range(1.8, 2.3)
	_muzzle_flash.scale = Vector2(s, s)
	_muzzle_flash.rotation = _rng.randf_range(-0.26, 0.26)
	_muzzle_flash.flip_v = _rng.randi() % 2 == 0
	_muzzle_flash.visible = true
	_flash_t = SHOOT_FLASH_TIME


func _tick_flash(delta: float) -> void:
	_recoil *= exp(-18.0 * delta)
	if _flash_t <= 0.0:
		return
	_flash_t -= delta
	if _flash_t <= 0.0 and _muzzle_flash != null:
		_muzzle_flash.visible = false


## Player-bullet hit (bullet.gd's pedestrian test). Every walker is shootable,
## not just active shooters; `damage` is the round's base damage (pistol/AK 1,
## dynamite 3), scaled by bullet_damage_scale. Reaction follows bravery:
## LOW/MED bolt from the shot; HIGH answers with its own pistol and fights
## until one of them dies (it pursues an escaping player; see _chase_target).
func receive_bullet(contact: Vector2, dir: Vector2, damage: float = 1.0) -> void:
	if _dead:
		return
	_damage(damage * bullet_damage_scale, dir)
	if _dead:
		return
	var from := contact
	if dir.length_squared() > 0.0001:
		from = contact - dir.normalized() * 1000.0
	if bravery == BRAVERY_HIGH:
		var player := _find_player()
		if player != null:
			# Mid-crossing / mid-dodge: answer from the far curb (see
			# _resume_walk_after_cross) instead of freezing on the asphalt.
			if _state == STATE_CROSS or _state == STATE_DODGE:
				_pending_retaliate = player
			else:
				retaliate(player)
		return
	# LOW and MED both break and run from gunfire.
	if _hostile:
		_end_hostility(true)
	panic_from(from, true, 1.0)


## Dynamite-blast hit (dynamite.gd proximity damage, already scaled by range).
## Unlike receive_bullet there is no bullet_damage_scale here: the blast hands
## over its final float damage. Reaction mirrors a bullet hit — LOW/MED bolt,
## HIGH answers with its pistol — so a blast that fails to kill still starts
## a fight or a panic run from the crater. `blast_origin` is the exact blast
## position (hear_explosion already fanned it out); when present the panic run
## stores that instead of the contact-minus-1000 reconstruction, which errs by
## up to a full BLAST_RADIUS for near-centre survivors.
func receive_blast(contact: Vector2, dir: Vector2, damage: float = 6.0,
		blast_origin: Vector2 = Vector2(1e30, 1e30)) -> void:
	if _dead:
		return
	_damage(damage, dir)
	if _dead:
		return
	var from := contact
	if blast_origin.x < 1e29:
		from = blast_origin
	elif dir.length_squared() > 0.0001:
		from = contact - dir.normalized() * 1000.0
	if bravery == BRAVERY_HIGH:
		var player := _find_player()
		if player != null:
			if _state == STATE_CROSS or _state == STATE_DODGE:
				_pending_retaliate = player
			else:
				retaliate(player)
		return
	if _hostile:
		_end_hostility(true)
	panic_from(from, true, 1.0)


## True while the walker's guard is up: brawling but not mid-swing. The
## lead fist sits in front of the face (see _update_render) and
## `receive_punch` blocks outright; once the swing starts the walker is
## vulnerable again.
func is_blocking() -> bool:
	if _dead or _state != STATE_BRAWL:
		return false
	return _brawl_swing <= BRAWL_BLOCK_SWING_MAX


## Player-fist hit (player.gd's punch scan). LOW flees; MED and HIGH stand
## their ground and brawl (HIGH never loses its nerve at low health).
func receive_punch(contact: Vector2, dir: Vector2, damage: float = 2.0) -> void:
	if _dead:
		return
	if is_blocking():
		return # guard up: no damage, the fight simply continues
	_damage(damage, dir)
	if _dead:
		return
	var player := _find_player()
	if bravery == BRAVERY_LOW:
		var from := contact
		if dir.length_squared() > 0.0001:
			from = contact - dir.normalized() * 1000.0
		if _hostile:
			_end_hostility(true)
		panic_from(from, true, 1.0)
		return
	if player != null:
		_start_brawl(player)


## Genuine vehicle impact (car.gd / parked_car.gd overlap scan). Walkers have
## no physics body, so cars call this directly when their oriented box covers
## the walker's feet. Below CAR_HIT_MIN_SPEED it returns false (no damage, no
## cooldown) so a crawling car just blocks and the avoidance sidestep handles
## it. Above that it deals speed-scaled damage plus a positional fling away
## from the car carrying some of the car's velocity; at or above
## CAR_KILL_SPEED the walker dies instantly regardless of health or bravery
## (being run over fast is fatal). Survivors always flee, even HIGH bravery
## (a car cannot be brawled or shot from the ground here), and fights/dodges
## are cancelled. Returns true when the hit was accepted so the car can dip
## its speed like a bumper drag.
func apply_car_hit(from_pos: Vector2, car_vel: Vector2) -> bool:
	if _dead:
		return false
	if _car_hit_cd > 0.0:
		return false
	var speed := car_vel.length()
	if speed < CAR_HIT_MIN_SPEED:
		return false
	_car_hit_cd = CAR_HIT_COOLDOWN
	var away := global_position - from_pos
	if away.length() < 5.0:
		away = car_vel
	if away.length() < 1.0:
		away = Vector2.RIGHT
	away = away.normalized()
	if speed >= CAR_KILL_SPEED:
		_damage(1000.0, away)
		return true
	var dmg := clampf(3.0 + speed / 600.0, 3.0, 9.0)
	_damage(dmg, away)
	if _dead:
		return true
	# Positional fling on top of the route pose (same channel as apply_shove,
	# but allowed a larger cap so a bumper hit reads as a launch, not a nudge).
	var fling := away * CAR_HIT_SHOVE + car_vel * CAR_HIT_CARRY
	if fling.length() > CAR_MAX_SHOVE:
		fling = fling.normalized() * CAR_MAX_SHOVE
	_shove += fling
	if _shove.length() > CAR_MAX_SHOVE:
		_shove = _shove.normalized() * CAR_MAX_SHOVE
	var mgr := get_parent()
	if mgr != null and mgr.has_method("soft_spot_clear"):
		var target := global_position + _shove
		if not bool(mgr.call("soft_spot_clear", target)):
			var tx := global_position + Vector2(_shove.x, 0.0)
			var ty := global_position + Vector2(0.0, _shove.y)
			var okx := bool(mgr.call("soft_spot_clear", tx))
			var oky := bool(mgr.call("soft_spot_clear", ty))
			if okx and not oky:
				_shove.y = 0.0
			elif oky and not okx:
				_shove.x = 0.0
			elif not okx and not oky:
				_shove *= 0.25
	# A hit ends any fight/dodge: holster, drop the brawl, suppress the next
	# dodge retrigger, then run from the impact (even HIGH flees a car).
	if _hostile:
		_end_hostility(true)
	if _state == STATE_BRAWL:
		_end_brawl()
	_pending_brawl = null
	_pending_retaliate = null
	_aim_intimidate_t = 0.0
	_dodge_cd = maxf(_dodge_cd, DODGE_COOLDOWN)
	_flee_from = from_pos
	_flee_t = maxf(_flee_t, _rng.randf_range(2.5, 4.5))
	_flee_mult = _rng.randf_range(FLEE_SPEED_MULT_MIN, FLEE_SPEED_MULT_MAX)
	if _state == STATE_FLEE:
		return true # newest impact stored; direction stays committed
	_flee_elapsed = 0.0
	if _state != STATE_CROSS and _state != STATE_DODGE and _state != STATE_WAIT:
		_begin_flee()
	return true


## HIGH-bravery answer to hearing a gunshot. Mid-crossing walkers queue the
## fight for the far curb (retaliate cannot root them on the asphalt); a
## walker that cannot draw (too many shooters, out of range) holds its ground
## and watches the noise instead of fleeing. Returns true when it will fight.
func react_to_gunshot(player: Node2D, origin: Vector2) -> bool:
	if _dead:
		return false
	if player != null and is_instance_valid(player):
		if _state == STATE_CROSS or _state == STATE_DODGE:
			_pending_retaliate = player
			return true
		if retaliate(player):
			return true
	look_at_noise(origin)
	return false


## Read-only bravery/health snapshot for dev_inspect.gd.
func is_dead() -> bool:
	return _dead


func bravery_name() -> String:
	match bravery:
		BRAVERY_LOW:
			return "low"
		BRAVERY_HIGH:
			return "high"
		_:
			return "med"


## Apply damage and handle the low-health nerve break. HIGH never drops a
## point: it keeps fighting at 1 HP. A MED brawler that just turned coward
## abandons the fist fight and runs. Every hit also sprays blood at the
## walker's feet (see blood_fx.gd); a fatal hit leaves the biggest pool.
func _damage(amount: float, dir: Vector2 = Vector2.ZERO) -> void:
	if _dead:
		return
	var dealt := maxf(amount, 0.0)
	health = maxf(health - dealt, 0.0)
	if dealt > 0.0:
		_bleed(dir, dealt, health <= 0.0)
		_hurt_flash()
	if health <= 0.0:
		_die()
		return
	if _bravery_dropped or bravery == BRAVERY_HIGH:
		return
	if health > max_health * low_health_frac:
		return
	_bravery_dropped = true
	bravery = maxi(bravery - 1, BRAVERY_LOW)
	if _state == STATE_BRAWL:
		var from := global_position
		if _brawl_target != null and is_instance_valid(_brawl_target):
			from = _brawl_target.global_position
		_end_brawl()
		panic_from(from, true, 1.0)


func _bleed(dir: Vector2, amount: float, fatal: bool) -> void:
	# Damage-scaled burst at the walker's feet; a punch throws less than a
	# round, and a killing hit gets a full pool regardless of the last hit's
	# size. The node is only the bookkeeper (blood_fx.gd draws in 3D).
	if get_parent() == null:
		return
	var strength := clampf(0.7 + amount * 0.45, 0.7, 2.4)
	if fatal:
		strength = 2.6
	BloodFX.spawn(get_parent(), global_position, dir, strength)


func _hurt_flash() -> void:
	# Brief red tint on the mirrored sprite (ActorMirror3D.hurt_flash).
	if _twin != null and is_instance_valid(_twin) \
			and _twin.has_method("hurt_flash"):
		_twin.call("hurt_flash")


## Fall over and free the node. Removing "pedestrians" immediately takes the
## body out of bullet queries and lets the manager top up the fleet; the twin
## goes with us in _exit_tree.
func _die() -> void:
	if _dead:
		return
	_dead = true
	_end_hostility(true)
	_brawl_target = null
	_pending_brawl = null
	_pending_retaliate = null
	_flee_t = 0.0
	_flee_elapsed = 0.0
	remove_from_group("pedestrians")
	if is_inside_tree():
		CrashFX.spawn(get_parent(), global_position, 420.0)
	# Pop out immediately: no shrinking animation, just disappear.
	queue_free()


func _find_player() -> Node2D:
	var mgr := get_parent()
	if mgr != null and mgr.has_method("_player_node"):
		return mgr.call("_player_node") as Node2D
	if get_tree() != null and get_tree().current_scene != null:
		return get_tree().current_scene.get_node_or_null("Player") as Node2D
	return null


# ---------------------------------------------------------------- fist fight

## Turn on the player and hold ground. Called when a punch lands (MED and
## HIGH alike; LOW never gets here). Mid-crossing punches wait for the far
## curb (see _resume_walk_after_cross) so a walker is never rooted in the
## traffic lane.
func _start_brawl(target: Node2D) -> void:
	if target == null or not is_instance_valid(target) or _dead:
		return
	if target.has_method("is_dead") and bool(target.call("is_dead")):
		return
	if _state == STATE_CROSS or _state == STATE_DODGE:
		_pending_brawl = target
		return
	if _hostile:
		_end_hostility(true)
	_flee_t = 0.0
	_flee_elapsed = 0.0
	_brawl_target = target
	_brawl_lost_t = 0.0
	_brawl_cd = _rng.randf_range(0.15, 0.40)
	_brawl_swing = 0.0
	_state = STATE_BRAWL
	_state_t = 0.0
	_clear_look()
	_look_yaw = 0.0
	_body_look = 0.0
	_face_target = (target.global_position - global_position).angle()


func _advance_brawl(delta: float) -> void:
	_brawl_swing = maxf(_brawl_swing - delta / BRAWL_SWING_TIME, 0.0)
	if _brawl_target == null or not is_instance_valid(_brawl_target):
		_end_brawl()
		return
	# The run ends at 0 HP: a dead player is no longer someone to punch.
	# Drop the fight at once instead of chasing the respawn pose.
	if _brawl_target.has_method("is_dead") \
			and bool(_brawl_target.call("is_dead")):
		_end_brawl()
		return
	var to := _brawl_target.global_position - global_position
	var d := to.length()
	_face_target = to.angle()
	_brawl_cd = maxf(_brawl_cd - delta, 0.0)
	# Climbing into a car ends a fist fight: there is nobody left to punch.
	if _brawl_target.has_method("is_in_car") \
			and bool(_brawl_target.call("is_in_car")):
		_end_brawl()
		return
	if d > brawl_leave_range:
		# The player broke away: that is the walker's victory, so it goes back
		# to its sidewalk instead of standing in a fighting stance forever.
		_brawl_lost_t += delta
		if _brawl_lost_t >= brawl_lose_time:
			_end_brawl()
		return
	_brawl_lost_t = 0.0
	if d > brawl_range or _brawl_cd > 0.0:
		return
	if not _has_line_of_sight(_brawl_target.global_position, _brawl_target, true):
		_brawl_cd = 0.2
		return
	_brawl_cd = _rng.randf_range(brawl_interval_min, brawl_interval_max)
	_brawl_swing = 1.0
	# A raised guard blocks the punch (see player/pedestrian receive_punch),
	# so only shake the camera when the hit actually landed.
	var _blocked := false
	if _brawl_target.has_method("is_blocking"):
		_blocked = bool(_brawl_target.call("is_blocking"))
	var tgt := _brawl_target
	if tgt.has_method("receive_punch"):
		tgt.call("receive_punch", global_position,
			(tgt.global_position - global_position).normalized(),
			float(brawl_damage))
	elif tgt.has_method("harm"):
		tgt.call("harm", brawl_damage)
	# The punch above can kill the player: harm() -> died -> on_player_died()
	# fans out to every walker and calls _end_brawl(), which nulls
	# _brawl_target re-entrantly. Do not touch it afterwards without a guard.
	if _brawl_target == null or not is_instance_valid(_brawl_target):
		return
	if not _blocked and _brawl_target.has_method("add_screen_shake"):
		_brawl_target.call("add_screen_shake", 0.35)


func _end_brawl() -> void:
	_brawl_target = null
	_brawl_lost_t = 0.0
	_brawl_cd = 0.0
	_brawl_swing = 0.0
	if _state != STATE_BRAWL:
		return
	_state = STATE_WALK
	_state_t = 0.0
	_face_target = _tangent_angle()


## Player death (pedestrians.on_player_died fans this out): the run is over,
## so drop any player-directed aggravation at once. Hostile shooters holster,
## brawlers step back, queued reactions are discarded and panic runs end
## instead of chasing the respawn pose until their timers lapse. A mid-crossing
## panic keeps its crossing (it is already on the asphalt) but will not re-flee
## on landing because _flee_t is cleared.
func on_player_died() -> void:
	if _dead:
		return
	_pending_brawl = null
	_pending_retaliate = null
	_aim_intimidate_t = 0.0
	if _hostile:
		_end_hostility()
	if _state == STATE_BRAWL:
		_end_brawl()
	elif _state == STATE_FLEE:
		_end_flee()
	else:
		_flee_t = 0.0
		_flee_elapsed = 0.0


# ---------------------------------------------------------------- route math

func _point_at(arc: float) -> Dictionary:
	var pts: PackedVector2Array = route.get("pts", PackedVector2Array())
	var cum: PackedFloat32Array = route.get("cum", PackedFloat32Array())
	if pts.size() < 2:
		return {"point": pts[0] if pts.size() == 1 else Vector2.ZERO,
			"tangent": Vector2.RIGHT}
	var total := float(route.get("len", 0.0))
	var sc := clampf(arc, 0.0, maxf(total - 0.001, 0.0))
	var lo := 0
	var hi := pts.size() - 1
	while lo + 1 < hi:
		var mid := (lo + hi) / 2
		if cum[mid] <= sc:
			lo = mid
		else:
			hi = mid
	var seg := pts[lo + 1] - pts[lo]
	var seg_len := cum[lo + 1] - cum[lo]
	var t := 0.0
	if seg_len > 0.001:
		t = clampf((sc - cum[lo]) / seg_len, 0.0, 1.0)
	var tangent := Vector2.RIGHT
	if seg.length() > 0.001:
		tangent = seg.normalized()
	return {"point": pts[lo].lerp(pts[lo + 1], t), "tangent": tangent}


func _route_pos() -> Vector2:
	return _route_pos_at(s)


func _route_pos_at(arc: float) -> Vector2:
	var fr := _point_at(arc)
	var tangent: Vector2 = fr["tangent"]
	var u := Vector2(-tangent.y, tangent.x)
	# Keep-right lane: the walker's right is +u*side (outward on both
	# strips), so the lane rides outward from the strip center.
	return (fr["point"] as Vector2) \
		+ u * float(side) * (float(route.get("off", 0.0)) + _lane)


## Soft-collision body radius (px) for the player resolver. Scaled with the
## walker's size variation so big/small walkers push correctly.
func soft_radius() -> float:
	return SOFT_BODY_RADIUS * _size_scale


## Take one frame's share of a player overlap. The offset is stored, clamped
## and applied on top of the route pose in _process, then decayed — so the
## walker is shoved aside and drifts back instead of teleporting or losing
## its route. A landing spot inside a wall/water keeps only the slidable
## axis (or a quarter of the push when fully blocked) instead of clipping.
func apply_shove(push: Vector2) -> void:
	if _dead:
		return
	if push.length_squared() < 0.01:
		return
	_shove += push
	if _shove.length() > SOFT_MAX_SHOVE:
		_shove = _shove.normalized() * SOFT_MAX_SHOVE
	var mgr := get_parent()
	if mgr != null and mgr.has_method("soft_spot_clear"):
		var target := global_position + _shove
		if not bool(mgr.call("soft_spot_clear", target)):
			var tx := global_position + Vector2(_shove.x, 0.0)
			var ty := global_position + Vector2(0.0, _shove.y)
			var okx := bool(mgr.call("soft_spot_clear", tx))
			var oky := bool(mgr.call("soft_spot_clear", ty))
			if okx and not oky:
				_shove.y = 0.0
			elif oky and not okx:
				_shove.x = 0.0
			elif not okx and not oky:
				_shove *= 0.25
	elif mgr != null and mgr.has_method("dodge_spot_clear"):
		var target := global_position + _shove
		if not bool(mgr.call("dodge_spot_clear", target)):
			var tx := global_position + Vector2(_shove.x, 0.0)
			var ty := global_position + Vector2(0.0, _shove.y)
			var okx := bool(mgr.call("dodge_spot_clear", tx))
			var oky := bool(mgr.call("dodge_spot_clear", ty))
			if okx and not oky:
				_shove.y = 0.0
			elif oky and not okx:
				_shove.x = 0.0
			elif not okx and not oky:
				_shove *= 0.25


func _tangent_angle() -> float:
	var fr := _point_at(s)
	var tangent: Vector2 = fr["tangent"]
	return (tangent * float(dir_sign)).angle()


func _zebra_between(a: float, b: float) -> Dictionary:
	var lo := minf(a, b)
	var hi := maxf(a, b)
	if hi - lo < 0.001:
		return {}
	var best: Dictionary = {}
	var best_d := INF
	for item in (route.get("zebras", []) as Array):
		var z: Dictionary = item
		var zs := float(z["s"])
		if absf(zs - a) <= 0.5:
			continue # exactly here: just left/arrived, do not re-cross at once
		if zs > lo and zs <= hi and not _junction_between(a, zs):
			var d := absf(zs - a)
			if d < best_d:
				best_d = d
				best = z
	return best


func _nearest_zebra(max_ahead: float) -> Dictionary:
	var best: Dictionary = {}
	var best_d := INF
	for item in (route.get("zebras", []) as Array):
		var z: Dictionary = item
		var d := (float(z["s"]) - s) * float(dir_sign)
		if d > 0.5 and d <= max_ahead and d < best_d:
			if _junction_between(s, float(z["s"])):
				continue # zebra on the far side of a junction: not reachable
			best_d = d
			best = z
	return best


func _junction_between(a: float, b: float) -> bool:
	# True when a junction center sits between arc positions a and b, so a
	# zebra on the far side of that junction is not the next crossing (the
	# sidewalk is gapped over the junction asphalt).
	var lo := minf(a, b)
	var hi := maxf(a, b)
	for item in (route.get("junction_s", []) as Array):
		var js := float(item)
		if js > lo + 0.5 and js < hi - 0.5:
			return true
	return false


func _block_distance_ahead() -> float:
	var blocks: Array = route.get("blocks", [])
	if blocks.is_empty():
		return INF
	var best := INF
	for item in blocks:
		var b: Dictionary = item
		var a := float(b["a"])
		var bb := float(b["b"])
		# A band we stand strictly inside can only happen just after
		# crossing a zebra painted inside the junction mouth. The crossing
		# reversed our travel, so walking on simply exits the band toward the
		# curb behind us; it is not a wall. The exact edges still count as
		# walls so a full step landing on one cannot slip through.
		if dir_sign > 0:
			if s <= a:
				best = minf(best, maxf(a - s, 0.0))
		elif s >= bb:
			best = minf(best, maxf(s - bb, 0.0))
	return best


# ---------------------------------------------------------------- head look

## Pick a new gaze target. Called only when the current hold expires; the
## actual scan is shared/cached in pedestrians.gd's PedestrianInterest.
func _pick_look_target(activity: float) -> void:
	_look_scan_t = _rng.randf_range(0.18, 0.5)
	_look_lost_t = 0.0
	var mgr := get_parent()
	if mgr == null or not mgr.has_method("sample_look_target"):
		_clear_look()
		_look_hold = _rng.randf_range(1.0, 2.0)
		return
	# Standing walkers can also swivel the torso, so the candidate cone is a
	# little wider than the head-only range while they are still.
	var idle := 1.0 - clampf(activity, 0.0, 1.0)
	var scan_yaw := _head_max_yaw(activity) + body_look_max_yaw * idle
	var res: Dictionary = mgr.call("sample_look_target", global_position,
		_face, scan_yaw, activity, _rng)
	if res.is_empty():
		_look_has_target = false
		_look_node = null
		_look_kind = ""
		_look_score = 0.0
		_look_hold = _rng.randf_range(0.9, 1.8)
		return
	_look_target = res.get("pos", global_position)
	_look_kind = String(res.get("kind", "open"))
	_look_score = float(res.get("score", 0.0))
	_look_node = res.get("node", null) as Node2D
	_look_has_target = true
	var hold := float(res.get("hold", _rng.randf_range(1.2, 2.4)))
	# A walker keeps moving past ordinary sights sooner, but still stops and
	# stares at a wreck / car in trouble — or at an armed player — for the
	# full beat.
	if _look_kind != "crash" and _look_kind != "offroad" \
			and _look_kind != "player_armed":
		hold *= lerpf(1.0, 0.65, clampf(activity, 0.0, 1.0))
	_look_hold = hold


func _head_max_yaw(activity: float) -> float:
	return head_look_max_yaw * lerpf(1.0, HEAD_WALK_YAW_SCALE,
		clampf(activity, 0.0, 1.0))


## True while this node is the player and is holding a weapon. Shared by the
## stare hold and the demote check so "armed" means exactly what the interest
## scorer means by it.
func _is_armed_player(node: Node2D) -> bool:
	if node.has_method("is_in_car") and bool(node.call("is_in_car")):
		return false
	var w: Variant = node.get("my_weapon")
	return w != null and String(w) != "nothing"


func _clear_look() -> void:
	_look_has_target = false
	_look_target = Vector2.ZERO
	_look_node = null
	_look_kind = ""
	_look_score = 0.0
	_look_hold = 0.0
	_look_scan_t = 0.0
	_look_lost_t = 0.0


## Drive the head (and the idle torso) toward the current gaze. `activity`
## is the walk-cycle activity from _update_render: 1 = walking, 0 = standing.
func _update_look(delta: float, activity: float) -> void:
	_look_hold = maxf(_look_hold - delta, 0.0)
	_look_scan_t = maxf(_look_scan_t - delta, 0.0)
	# Stare rule: while the player keeps a weapon out, keep the gaze locked on
	# them instead of letting the hold expire. Lowering it demotes the target
	# back to an ordinary passer-by so the walker can look elsewhere soon.
	if _look_has_target and _look_kind == "player_armed":
		if _look_node == null or not is_instance_valid(_look_node) \
				or not _is_armed_player(_look_node):
			_look_kind = "player"
			_look_hold = minf(_look_hold, 1.2)
		else:
			_look_hold = maxf(_look_hold, 1.0)
	var max_yaw := _head_max_yaw(activity)
	if _look_kind == "player_armed":
		max_yaw = head_look_max_yaw # stare even while walking
	var idle := clampf(1.0 - activity, 0.0, 1.0)
	var reach_yaw := max_yaw + body_look_max_yaw * idle
	if _look_has_target:
		if _look_node != null:
			if not is_instance_valid(_look_node):
				_clear_look() # recycled car: find something else
			else:
				# Track the live pose, with a touch of lead on a moving car so
				# the head leads the pass instead of chasing the bumper.
				_look_target = _look_node.global_position
				if _look_node.has_method("travel_velocity"):
					var vel: Vector2 = _look_node.call("travel_velocity")
					_look_target += vel * look_lead_time
		var to := _look_target - global_position
		if to.length() > look_lose_dist:
			_clear_look()
		else:
			var da := absf(wrapf(to.angle() - _face, -PI, PI))
			# An armed player is worth staring at even when it leaves the
			# facing cone; only distance or the weapon going away ends it.
			if da > reach_yaw + look_lose_angle and _look_kind != "player_armed":
				_look_lost_t += delta
				if _look_lost_t > look_lose_time:
					_clear_look()
			else:
				_look_lost_t = 0.0
	if _look_hold <= 0.0 and _look_scan_t <= 0.0:
		_pick_look_target(activity)
	# Desired world-space look direction relative to the body heading.
	var want := 0.0
	if _look_has_target:
		var to := _look_target - global_position
		if to.length_squared() > 1.0:
			want = wrapf(to.angle() - _face, -PI, PI)
	# Standing walkers lead with the torso a little; walking walkers keep the
	# body on the sidewalk direction and only turn the head.
	var body_goal := clampf(want, -body_look_max_yaw, body_look_max_yaw) * idle
	_body_look = lerp_angle(_body_look, body_goal,
		1.0 - exp(-body_look_rate * delta))
	var head_goal := clampf(want - _body_look, -max_yaw, max_yaw)
	_look_yaw = lerp_angle(_look_yaw, head_goal,
		1.0 - exp(-head_look_rate * delta))


# ---------------------------------------------------------------- render

func _update_render(delta: float) -> void:
	if _body_pivot == null:
		return
	var moved := position - _last_pos
	_last_pos = position
	var speed_px := moved.length() / maxf(delta, 0.0001)
	if (_state == STATE_WALK or _state == STATE_FLEE
			or _state == STATE_DODGE) and speed_px > 0.01:
		_face_target = moved.angle()
	elif _state == STATE_CROSS:
		# While skirting a car on the zebra the walker faces where it is
		# actually going (the bulge direction), not the straight span.
		if absf(_cross_applied) > 40.0 and speed_px > 0.01:
			_face_target = moved.angle()
		else:
			_face_target = (_cross_to - _cross_from).angle()
	var w := 1.0 - exp(-turn_rate * delta)
	_face = lerp_angle(_face, _face_target, w)
	var activity := clampf(speed_px / maxf(walk_speed_min, 1.0), 0.0, 1.0)
	# Points of interest: pick/track a gaze target and ease the head (plus an
	# idle torso swivel) toward it. This must run after _face is updated so
	# the head offset is relative to the body's final heading. A shooter has
	# already turned the whole torso on the player, so it centres the head
	# instead of glancing at passing cars.
	if _hostile or _state == STATE_BRAWL:
		_look_yaw = lerp_angle(_look_yaw, 0.0,
			1.0 - exp(-head_look_rate * delta))
		_body_look = lerp_angle(_body_look, 0.0,
			1.0 - exp(-body_look_rate * delta))
	else:
		_update_look(delta, activity)
	_phase = fmod(_phase + speed_px * bob_stride * delta, TAU)
	var body_bob := 1.0 + sin(_phase) * bob_amp_body * activity
	var head_bob := 1.0 + sin(_phase + bob_phase_offset) * bob_amp_head * activity
	# Base idle glance. It stays underneath the look-at system (a walking ped
	# keeps a little life even with no target) but is damped while holding one.
	var scan := sin(Time.get_ticks_msec() * 0.0008 + _seed) * head_scan_amp
	scan *= lerpf(1.0, 0.35, activity)
	if _look_has_target:
		scan *= 0.4
	if _hostile:
		scan = 0.0 # gun stance: no idle head wobble
	elif _state == STATE_BRAWL:
		scan = 0.0 # squared up: eyes on the player
	_body_pivot.rotation = _face + _body_look
	_body_pivot.scale = Vector2(body_bob, body_bob)
	_head_pivot.rotation = _face + _body_look + _look_yaw + scan
	_head_pivot.scale = Vector2(head_bob, head_bob)
	# Armed pose: hands hide behind the pistol arms (player.gd does the same
	# when a weapon is out) and the gun kicks back on every shot.
	if _arms != null:
		_arms.visible = _hostile
		_arms.position = Vector2(_arms_base_x - _recoil, 0.0)
	# Arm swing: counter-phase fore/aft of the shoulder tips (player.gd's
	# unarmed sway, driven by our own stride phase so it speeds up with the
	# walk instead of the wall clock).
	if _hands_l != null and _hands_r != null:
		_hands_l.visible = not _hostile
		_hands_r.visible = not _hostile
		# Fighting stance: closed fists instead of open hands (same FIST art
		# the player swaps to while punching), popped over the body so the
		# jab reads instead of hiding under the torso.
		var brawling := _state == STATE_BRAWL
		var want_l: Texture2D = TEX_HANDS_L_FIST if brawling else TEX_HANDS_L
		if _hands_l.texture != want_l:
			_hands_l.texture = want_l
		var want_r: Texture2D = TEX_HANDS_R_FIST if brawling else TEX_HANDS_R
		if _hands_r.texture != want_r:
			_hands_r.texture = want_r
		_hands_l.z_index = 1 if brawling else -1
		_hands_r.z_index = 1 if brawling else -1
		var sway := sin(_phase) * HANDS_SWAY * activity
		var rest_y := _hands_base_y + HANDS_REST_SIDE
		# Brawl jab: the right fist drives forward along the body's local +X
		# (the body pivot already faces the player). While the guard is up
		# (brawling but not mid-swing) the lead fist instead sits in front of
		# the face; the swing drops it so mid-punch reads vulnerable.
		var jab := _brawl_swing * BRAWL_SWING_REACH if _state == STATE_BRAWL else 0.0
		if is_blocking():
			_hands_l.position = Vector2(BRAWL_BLOCK_X, BRAWL_BLOCK_Y)
		else:
			_hands_l.position = Vector2(sway, rest_y)
		_hands_r.position = Vector2(-sway + jab, -rest_y)
