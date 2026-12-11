# Architecture — Pedestrians, traffic, driving and audio

Walker routes/attention/combat, traffic yielding and swerving, car entry and
physics, crash damage, and the engine/crash/wind audio systems. Read this before
touching `pedestrian*.gd`, `traffic.gd`, `car.gd` or `*_audio.gd`.

Part of the Von City agent docs; the index lives in `AGENTS.md`. Read only the
module your task needs, and trust the code over stale prose. Rule cross-references
like "see the ... rule" may point into a sibling module under `docs/`.

- **Pedestrians follow the road frame.** `pedestrians.gd` builds routes from the cached
  `City.get_road_frame()` and derives the sidewalk center with the exact `city_3d.gd`
  formula (`width/2 + SIDEWALK_GAP + sidewalk_w*1.25/2`). Zebras are matched to a road by
  projection plus tangent alignment; junction asphalt becomes a `blocks` arc range so
  walkers turn back instead of walking across a gapped sidewalk, unless a matched zebra
  (or one just inside the block) lets them cross. Junction arc positions are resolved
  through the route's AABB grown by the 180px hit threshold — never by projecting every
  route against every junction (Detroit is ~2.3k polylines x 1560 junctions and that
  quadratic pass dominated load; the prefilter is exact because a farther junction cannot
  pass the distance test). **Keep-right invariant:** walkers spread
  over both strips, but `side` always equals `dir_sign` (each sidewalk is one-way, travelling
  along its own tangent). Within its strip each walker also keeps to its own right half (per-spawn `_lane`, 6–30% of the strip width outward), so same-direction walkers spread instead of single-filing the centerline. Turning back is therefore a crossing to the other strip (at a
  zebra, the road end or the junction curb), never a U-turn in place; `_advance_cross()`
  flips both, and the only exception is a one-sided (`left`/`right`) road, which has no
  opposite strip and paces its single sidewalk. Do not hard-code sidewalk offsets or
  re-sample road curves in pedestrian code: edit the frame builder and both visuals and
  walkers follow. **Spawn spots are building-weighted.** `_build_spots()` indexes each
  building's footprint AABB into a coarse grid (`BLD_CELL`) and stores a static
  `spawn_weight` per spot from its distance to the nearest AABB: `building_density_max`
  (4.0) at a wall, easing to `building_density_min` (0.2) at `building_density_reach`
  (3000 px) and beyond. `_sample_spot()` picks candidates by cumulative weight (binary
  search), so recycled walkers cluster on sidewalks beside buildings while empty
  blocks/park/coast get only occasional walkers. Keep the weight on the spot (built once
  per map change, not per spawn) and keep the fleet size on `_desired_count()` — density
  is a where-to-place bias, not a population bump. Custom-outline buildings use their
  saved world `points` AABB; rect buildings use `pos`/`size`.

- **AI traffic yields to walkers at crossings.** Walkers have no physics body, so without
  this a car drives straight through them. `pedestrian.gd.crossing_segment()` hands the
  fixed curb-to-curb line a walker is waiting at / walking (empty while it just paces the
  sidewalk), and `pedestrians.gd` exposes the active lines as a 10 Hz `crossing_walkers()`
  feed (the line is static for the whole wait + cross, so the cache never lags anyone's
  path). `traffic.gd.crosswalk_speed_limit()` caps a car with the same constant-decel
  curve as a junction yield (`sqrt(2 * BRAKE_DECEL * room)`) after a route-tangent guard
  plus a ray/segment test: the car stops with its nose `PED_STOP_MARGIN` behind the line
  (the painted stop bar, not the zebra paint), and a car on the *cross* street straight
  through a junction is not caught by the other road's zebra. `car.gd._turn_physics` also
  holds a Bezier arc when a walker in the feed is within the nose + `PED_CROSS_CLEAR` of
  the arc's next pose — without arming `_turn_block_t`, so a slow cross never aborts the
  turn. Keep the yield as a speed cap (not a hard stop/teleport), and keep the segment
  line as the stop target rather than the moving walker node.

- **Walkers dodge fast cars they can see, and step around slow/stopped ones.** Cars have no pedestrian collision, so a
  player-driven car aimed at a sidewalk would otherwise pass through the walker. Each
  walker throttles a traffic scan (`DODGE_SCAN_HZ`, staggered per spawn) over
  `pedestrians.gd`'s `threat_cars()` feed (fast cars only, refreshed with the 10 Hz crossing
  feed; the car position is read live from the node so the cache never lags a pass). A
  threat must sit inside the body/head FOV (`_face + _look_yaw`, `DODGE_FOV_COS`) and be on
  a collision course: predicted closest approach inside `DODGE_HORIZON` with a miss distance
  under the car's swept half-width + `PED_CLEAR_RADIUS` + `DODGE_MARGIN`. The walker then
  enters `STATE_DODGE`: an eased sideways dash (`DODGE_SPEED_MULT`, clamped by the time
  left) to the side of the path it already stands on (its own sidewalk when dead centre),
  preferring a destination `dodge_spot_clear()` says is on land, outside a building AABB
  and not inside a car, then a short return dash projected back onto the nearest sidewalk.
  `DODGE_COOLDOWN` stops stutter. Fights (`STATE_SHOOT`/`STATE_BRAWL`) skip the scan; a dodge clears any crossing
  plan and resumes walk/flee/queued reaction through `_resume_walk_after_cross()`. Keep the
  check predictive (time to closest approach), not a plain distance: ordinary traffic is on
  the road and must not make sidewalks twitchy. Slow, stopped and parked cars never
  trigger the dodge, so walkers also run a throttled (`AVOID_SCAN_HZ`) oriented-box
  query (`pedestrians.gd car_block_at()`: live traffic + loose knocked cars + the indexed
  static curb rows minus the knocked set, plus the on-foot player as a small
  square footprint — skipped while riding, since the ridden car's own footprint
  already covers the driver) ahead of their path and ease a lateral sidestep
  around the blocker instead of clipping through it: along-sidewalk `_avoid_lat` while
  walking/fleeing (outward preferred, hold when both sides are blocked, but a
  `SIDEWALK_HOLD_TIMEOUT` 3 s hold crosses to the opposite strip via `_reverse()`
  instead of freezing forever — a static car/player would otherwise pin walk state
  with moving 0; fleeing walkers push through after `FLEE_HOLD_TIMEOUT` 1.2 s rather
  than reversing toward the threat), a wait at the curb
  while a car or the player stands on the zebra (`CROSS_WAIT_MAX` before skirting), and a road-axis bulge
  mid-cross that passes behind a moving car. The player is a point obstacle, so it gets
  its own dip shaping (`_pick_player_avoid`, `PLAYER_AVOID_*`): a smaller 170 px width, the
  bypass side picked away from the player measured at the walker's feet (the 650 px-ahead
  probe can already sit past them), the committed line re-verified geometrically at the
  player's own position each scan, and a slope-limited lateral rate (`PLAYER_AVOID_SLOPE`)
  so the walker keeps ~89% of its forward speed through the pass — a full-rate step would
  eat the whole frame budget laterally and draw the sharp in-place corners. Only a player
  already at the feet (`PLAYER_AVOID_URGENT_DIST`) keeps the full car rate. The bypass side is committed once per
  encounter and kept until the path is clear for `AVOID_CLEAR_SCANS` consecutive scans —
  re-picking the side every scan zigzagged once the walker had stepped aside. Release
  needs the whole lookahead span clear (`_avoid_span_clear` samples the strip, not just
  the far probe): releasing on one probe weaves back into a long/diagonal blocker that is
  still alongside, and the release/recapture switching then starves forward motion through
  the constant-speed tradeoff below, pacing the walker in place. A recapture within
  `AVOID_SIDE_MEMORY` retries the previous side first (both candidates still validated).
  The detour
  holds total speed constant (lateral motion trades against forward progress, capped at
  the walk/flee/cross speed), the crossing bulge peaks at the car's own position with a
  width sized from its real extents (`_cross_bump_c`/`_cross_bump_w`, plus `AVOID_SLACK`
  body clearance) instead of a fixed mid-cross peak, and a crossing walker faces its
  actual bulge direction while skirting. The bulge half-width also widens to hold
  `AVOID_MAX_SLOPE`, so a big sidestep becomes a long lazy S rather than a sharp V
  (a smoothstep fade over the last stretch absorbs any leftover landing offset).
  Keep the query throttled and the offset eased; do not teleport the walker or give it a physics body.

- **Pedestrian head look-at is a scored attention system.** `pedestrian_interest.gd`
  (`PedestrianInterest`, one per `pedestrians.gd`) answers "what nearby thing is most
  interesting?" for a walker whose gaze timer expired. The static side is a coarse grid of
  buildings (aimed at the nearest wall point, not the footprint center) and `floors` slabs
  ("empty spaces": plazas / unfilled blocks); the dynamic side is a fleet-wide
  `traffic.traffic_cars()` re-scan every `CAR_REFRESH` (0.4 s), so a walker's decision is
  one grid query plus a short car loop instead of a per-ped city walk. Kinds are ranked
  crash > off-road > moving car > building > open space, multiplied by distance falloff,
  motion and how far the target sits outside the walker's facing cone. Off-road detection
  is a `City.road_at()` point query, but it runs *only* for cars that already look abnormal
  (crashed, driver down, damaged, claimed or player-driven): rail traffic is always on the
  asphalt, and testing the whole fleet would walk the road polylines every refresh. A car
  candidate carries its node, so `pedestrian.gd` re-reads the live pose each frame and
  tracks the pass (with `look_lead_time`). The head is clamped to `head_look_max_yaw`
  (narrowed by `HEAD_WALK_YAW_SCALE` while walking) and eased with `head_look_rate`;
  standing walkers also swivel the torso by up to `body_look_max_yaw`, so they can face a
  wreck without walking backwards. Do not rotate `_body_pivot` from the gaze while
  `activity` is high: the body must stay on the sidewalk tangent and only the head turns.
  The pre-existing `head_scan_amp` sine stays as an idle underneath the target gaze.
  **The player is a live candidate.** `PedestrianInterest.setup()` also receives the player
  node; every sample includes its actual pose, worth `W_PLAYER` (a glance, above normal
  traffic) and `W_PLAYER_ARMED` (above a wreck) while `player.gd.my_weapon != "nothing"`.
  An armed player is scored even outside the walker's facing cone, so a walker will turn
  toward a drawn gun behind it. `pedestrian.gd` keeps that gaze sticky: while the target is
  a `player_armed` and the weapon stays out, the hold is continuously refreshed (and the
  walking head range opens to the full `head_look_max_yaw`); lowering the weapon or entering
  a car demotes it to an ordinary `player` glance. The player node is skipped entirely while
  driving because it is hidden and parked on the car.
  **Gunshots are answered according to bravery.** Each walker rolls a bravery tier per spawn
  (`pedestrian.gd._roll_bravery`: LOW 35 %, MED 45 %, HIGH 20 %). `player.gd._fire_bullet()`
  (pistol / AK only, not dynamite) calls
  `SceneTree.call_group("pedestrian_manager", "hear_gunshot", origin, dir)`; `pedestrians.gd`
  (added to that group) fans it out. A walker inside `GUN_HEAR_DIST`, or on the shot flight
  line within `GUN_TARGET_RADIUS` out to `GUN_TARGET_DIST`, reacts by tier:
  - **LOW** and **MED** always run. Running is `STATE_FLEE`:
    `FLEE_SPEED_MULT_*` movement along the sidewalk away from the last known
    threat position (`_flee_from`: the latest shot, blast or punch origin —
    every new threat updates it, even mid-run). The walker keeps running until
    it is `FLEE_SAFE_DIST` (6000 px) from that position (plus a live-player
    re-target while fleeing: the nearer of the stored threat and the on-foot
    player wins, so a chaser cannot wait out the burst), capped by
    `FLEE_MAX_TIME` (30 s) for cornered walkers and static craters. The escape
    direction is picked when the run starts and re-checked with
    `FLEE_DIRECTION_DEADZONE` hysteresis while fleeing (a threat beside the
    road cannot flip it), and further threats during the burst only extend the
    timer — they never cancel an in-progress curb wait/cross (`STATE_WAIT` /
    `STATE_CROSS` finish, then `_resume_walk_after_cross` starts the run, and
    a lapsed timer still bolts when the far curb is inside the threat radius).
    Dynamite broadcasts `hear_explosion()` so walkers within `EXP_HEAR_DIST`
    bolt from the exact blast position even outside the damage crater
    (`receive_blast()` carries that origin, never the contact-minus-1000
    reconstruction). At a junction corner
    the walker **crosses the side street on its zebra and keeps running along the same road**
    (`_flee_cross_side_street`, fed by each route's `links`: the side-street zebras recorded per
    junction by `pedestrians.gd._add_links`), staying on its own sidewalk and heading (a panic
    cross keeps `dir_sign` and reports the side street's tangent to the traffic yield guard, so
    that street's cars brake). Only a road end or a corner whose side street carries no zebra
    (an unsignalized/narrow street) **holds the corner in `STATE_FLEE`** until the timer
    expires, rather than ending the run and handing itself back to the crossing logic:
    shot-by-shot re-panic used to restart the run into the same crosswalk, producing the
    back-and-forth stutter. It is the one deliberate exception to keep-right (`dir_sign` may
    differ from `side` while fleeing); `_end_flee()` restores `dir_sign = side`, and a panic
    that expires mid-cross restores it on landing.
    `crossing_segment()` reports the active crossing (a normal zebra or a panic side-street
    cross) so traffic yields, and nothing while just running.
  - **HIGH** never flees. `hear_gunshot()` calls `retaliate(player)` on every HIGH walker
    within `GUN_RETALIATE_DIST` (capped by `GUN_RETALIATE_MAX` as a fairness limit); a walker
    that cannot answer (mid-crossing, or beyond that range) holds its ground and looks at the
    noise instead of running. `pedestrian.gd.retaliate()` enters `STATE_SHOOT`: the walker
    stops, turns the torso on the player, hides its normal hands, shows the shared
    `arms-pistol.svg` pose and fires `Bullet2D`s flagged `hostile` from the muzzle with a
    tight spread (4.2°) aimed at the player's pose from `shoot_aim_lag` (0.2 s) ago rather
    than a lead, so a player who keeps strafing walks out of the line. Hostility is
    permanent — no timeout and no out-of-range surrender: beyond `shoot_range` the shooter
    pursues the player at `_speed * CHASE_SPEED_MULT` (3.2×, ≈672–992 px/s — faster than a
    walk, near sprint pace), stepping free of walls/water (`soft_spot_clear`) and car
    footprints (`car_block_at`; the on-foot player counts clear so the pursuer can stand on
    the target's own tile), sliding along the other axis when a step is blocked and holding
    ground — still hostile — when fully blocked; a player-driven car simply outruns it. The
    fight ends only when the shooter or the player dies: on holster the route is re-seated
    under the body (`_reseat_route_to_body`) and the walk glides home over the decaying
    `_shove` instead of snapping. NPC rounds call `harm()` + screen shake on the player.
  **Drawn weapons scare without a shot.** `pedestrians.gd` caches an `armed_threats()`
  feed at the crossing-feed cadence (the on-foot player while `my_weapon != "nothing"` —
  pistol / AK / dynamite, never fists — plus every hostile NPC with its pistol out, with
  facing from `player.facing_dir()` / `pedestrian.threat_dir()`). Each LOW/MED walker runs a
  throttled (`WEAPON_SCARE_SCAN_HZ`) `_scan_weapon_scare()`: LOW bolts when it spots a threat
  inside `WEAPON_SPOT_DIST` within its body/head FOV with a clear layer-1 ray (walls/cars
  block it, like a punch); MED bolts when a threat's facing falls inside `WEAPON_AIM_COS`
  of the walker inside `WEAPON_AIM_DIST` with a clear ray, regardless of which way the walker
  faces. HIGH never scares: instead it tracks a sustained gun aim (see below).
  A HIGH walker that the on-foot player keeps a pistol/AK pointed at inside
  `AIM_INTIMIDATE_DIST` with a clear layer-1 ray builds `_aim_intimidate_t`; any
  break (holster, out of cone/range, blocked ray, riding/dead player) resets it,
  and past `AIM_INTIMIDATE_TIME` (5 s) it draws and `retaliate(player)`
  like a gunshot answer (mid-crossing/mid-dodge queues for the far curb, capped
  by `AIM_INTIMIDATE_MAX_SHOOTERS`). Both reuse `panic_from()`, so mid-crossing walkers queue the run
  for the far curb, brawls break like they do for gunfire, and a visible weapon extends a run.
  **Fist combat and health.** Every walker has `max_health` (10) and is punchable/shootable.
  `player.gd._throw_punch()` scans the forward melee cone (`punch_hit_range`, `PUNCH_ARC_DOT`)
  for the closest pedestrian and calls `receive_punch()`; bullets segment-test the whole
  `pedestrians` group in `bullet.gd._pedestrian_hit()` (bullets cannot raycast a bodyless
  walker) and call `receive_bullet()` with the round damage. Bravery decides the answer:
  LOW flees from both; MED flees from gunfire but stands and brawls (`STATE_BRAWL`, a standing
  fist fight that jabs the player inside `brawl_range`) when merely punched; HIGH brawls when
  punched and shoots when shot at, and never flees. Below `low_health_frac` (30 %) a walker
  loses one bravery point (MED → LOW, which abandons a brawl and runs); HIGH never loses nerve.
  At zero health the walker removes itself from the `pedestrians` group, puffs a short
  `CrashFX` burst and frees itself (pops out immediately, no shrinking animation). Every damage tick also
  calls `BloodFX.spawn()` at the walker's feet (see `blood_fx.gd`), scaled by the damage
  dealt, with the round/punch direction feeding the spray. Do not add a physics
  body to make them shootable.
  **Soft collision with the player.** Walkers still have no physics body: `player.gd`
  resolves the on-foot overlap positionally each physics tick (`_resolve_pedestrian_soft`),
  splitting the separation 30 % player / 70 % walker. The walker's share arrives via
  `pedestrian.gd apply_shove()` as a decaying `_shove` offset on top of the route/crossing/
  dodge pose (validated by `pedestrians.gd soft_spot_clear`, walls + water only, so the
  player itself never vetoes the push); the player's share moves the body directly, so a
  crowd both gives way and can nudge a standing player. Walkers repel each other the same
  way: `pedestrians.gd _resolve_actor_soft()` splits each overlapping ped-ped pair 50/50
  through `apply_shove`, so converging routes / zebra crowds / flee bursts cannot stack
  bodies (player-vs-ped stays in `player.gd`).

- **Junction turns are slow Bezier arcs, planned on approach.** `traffic.junction_speed_limit()`
  rolls the car's left/right/straight choice once (`_roll_turn`) while it is still up to
  `turn_plan_dist` away and stores it in `car._turn_plan`; the same speed limit brakes the car
  to `turn_speed` by the junction entry. The plan also stores an entry lead from the *crossing*
  road's half-width (its width sets the median gap/box edge on the old road).
  `car._check_junction()` commits at that lead + `turn_entry_pad` (just outside the asphalt)
  by calling `traffic.execute_turn()` → `car.begin_turn_arc()`. The exit lead uses the *old*
  road's half-width (how far the box extends along the new road). The car then follows a
  quadratic Bezier
  from its current pose into the new road's legal lane, heading always tangent to the path,
  and hands back to the new rail exactly at the end pose (`_finish_turn_arc`). Do not go back
  to switching rails at cruise speed and pivoting in place: that read as a sideways slide.
  `car._turn_physics()` probes each step with `test_move()` and stops for anything on the arc;
  a blocked arc is abandoned after `turn_block_timeout` (re-projected onto the old road, no
  teleport) so one obstacle cannot gridlock a junction. `traffic._switch_route_continuous()`
  is now only for split-road seams/route links: it projects the car onto the target road and
  passes its current lateral offset plus the legal lane target to `car.switch_route()`, which
  sweeps at `TURN_MERGE_RATE` / `TURN_ALIGN_RATE`. Never re-seat a turning car at the
  junction's precomputed `s`: that snapped it backwards and across the box (cars visibly
  vanished on one side and reappeared on the other). Lane offsets are measured on the raw
  route-frame right axis `(-tangent.y, tangent.x)` that `car._pose_at()` uses; only the
  legal sign depends on travel direction. Dead-end rule (`_straight_continues`): when the
  junction sits at the car's own road tip with no route-link seam onward, straight would
  leave the road for the end-of-road wrap/U-turn, so the roll must take an existing
  left/right turn (a cul-de-sac with no turn keeps the wrap/U-turn fallback).

- **AI cars swerve on the driven-car physics.** On its rails, an AI car runs a throttled
  (`SWERVE_TICK`) prediction pass over every nearby car's current heading and velocity
  (`_swerve_find_threat`): it tests the pair as two oriented boxes at the closest-approach
  instant. AI-vs-AI keeps the conservative `SWERVE_HORIZON` and the original follow-the-leader
  brake deferral (`SWERVE_BRAKE_FRACTION` of `BRAKE_DECEL`). Threats from the player's own car
  (`is_claimed()`, so driven or parked) are detected out to the longer `SWERVE_DETECT_HORIZON`
  and only defer to braking when they are genuinely being followed (ahead and travelling the
  same way); oncoming, crossing and rear-end player threats swerve immediately, because
  braking cannot shed a car the forward gap keeper never sees. `_swerve_pick_offset` samples
  the drivable band from `traffic.swerve_bounds()` plus the legal lane centres
  (`legal_lane_offsets()`) and keeps the candidate the prediction says is clear
  (`_swerve_clearance()`, which blends the lateral move over `SWERVE_MANEUVER_TIME` instead of
  teleporting sideways). For a player threat clearance is validated out to its own time to
  collision and weighted above the shortest move; if nothing fully clears an imminent hit the
  roomiest line is taken as a best effort instead of holding the lane. AI-vs-AI keeps the old
  nearest-clear-line choice so ordinary traffic does not start dodging every predicted curve
  convergence. The band keeps two-way swerves on their own side of the centre line and off a
  raised median, but is **not** limited to lane centres: a narrow street can still nudge
  toward the shoulder.
  `_begin_swerve` then hands the car to `_drive_step` — the exact steering-velocity + tire-grip
  model a player-driven car uses. `_swerve_steer_to` is a pure-pursuit controller toward the
  escape line (`SWERVE_STEER_GAIN`, plus a `SWERVE_BOUND_GAIN` correction if inertia overshoots
  the band) and throttle comes from a speed error (`SWERVE_THROTTLE_GAIN`). While off-rails,
  `_sync_rail_shadow` keeps `_s`/`_lane_offset` tracking the physical pose so other cars'
  scans, the gap keeper and junction queries see the real car; `get_crash_velocity()` reports
  the driven velocity. The escape line is held for `SWERVE_HOLD` after the threat clears, then
  the car steers back to `_base_lane` and `_swerve_rerail` rejoins the rails only within
  `SWERVE_RAIL_TOL`/`SWERVE_ALIGN_TOL` (absorbing the pose, no lateral teleport); a
  `SWERVE_MAX_TIME` safety valve stops an off-rail car getting stuck. Do not go back to
  interpolating `_lane_offset` directly: that read as a robotic sideways slide. Do not arm it
  inside turn arcs, crash slides or the post-hit upset — `_tick_swerve` is called only on the
  plain rail path — and no new swerve starts within `SWERVE_NO_JUNCTION_DIST` of a junction box,
  where a stopped queue is expected and `junction_speed_limit` owns the right-of-way braking.
  The scans iterate `traffic.traffic_cars()` (the manager's cached fleet list, refreshed
  after each spawn/relocate pass) and use `hitbox_half()` (cached extents) — do not
  reintroduce per-scan `get_children()`/`is_in_group()` walks or per-call texture-size
  queries. `_swerve_clearance()`/`_swerve_snapshot()` take one fleet snapshot per decision
  instead of re-asking every car at each of its five sample instants.
  **T-bone escape is a speed-up, not a swerve.** A predicted crossing conflict
  (`_swerve_find_threat` sets `tbone` when the two headings are more than ~60° apart) is a
  side hit: a lateral swerve cannot clear a car aimed across the body, but accelerating
  along the threatened car's own rail can. `_tick_swerve` therefore asks
  `_tbone_boost_clears` first, and if the whole-fleet clearance test says the faster rail
  path (from the current speed up to `_speed * TBONE_BOOST_SPEED_SCALE` at `TBONE_BOOST_ACCEL`)
  clears every car by `SWERVE_MARGIN` and beats coasting by `TBONE_CLEAR_GAIN`, it arms
  `_tbone_boost` (`TBONE_BOOST_TIME`) and returns without swerving. The boost lives in the
  rail speed step: while the timer runs and the gap keeper is at cruise, it overrides the
  `junction_speed_limit` (which would otherwise brake into the hit) up to the boosted
  target, at `TBONE_BOOST_ACCEL`; the crosswalk yield still caps it, and a leader ahead
  (`gap_target < _speed`) blocks the burst entirely. It may arm from a standstill (a car
  waiting at a junction with a player car bearing down on its flank), which is the main
  scenario; `_tbone_boost_clears` simulates the real acceleration ramp, so a striker that is
  already inside the lane is rejected and the normal swerve path runs. `_begin_swerve` and
  `_reset_swerve` clear the timer; it decays every physics frame, not on the 10 Hz scan.

- **F/CAR entry runs to the door side.** `player.gd.try_enter_car()` still boards
  immediately when the player is already hugging a car (`car.can_enter_from()`), but with no
  car at hugging range it scans `traffic_cars` for the nearest car whose `can_be_entered()`
  passes, inside `auto_enter_radius_frac` (0.4) of `render_distance_radius()` (the traffic
  culler's half-diagonal + 500 px). It locks the nearest local-Y side at press time, then
  **runs** (`sprint_mult`) toward `car.get_enter_side_point()` (body-side point at
  `ENTER_STAND_OFFSET`), probing ahead with `test_move()` and trying an ascending detour fan
  with a short side commitment (`AUTO_ENTER_AVOID_HOLD`) plus a stall flip, and boards on
  arrival. Movement keys already held do not cancel; a fresh movement press, `_hit_stun`, a
  dead/fast/unenterable car, or a second `F`/`CAR` press does. Keep `ENTER_STAND_OFFSET`
  inside `can_enter_from()`'s side band so the hand-off is a clean board (the side stance is
  the hook for a future entering animation); do not hard-code car half-extents in the player. Curb-parked slots are not traffic cars: hugging one opens the hijack minigame instead (`City.parked_can_enter_from()` gate, `steal_parked_car()` + `Traffic.spawn_stolen_car()` + `Player.enter_car()` on success), far slots get the same door-side auto-run (`City.parked_enter_side_point()`), and the minigame owns `Esc`/clicks while up.

- **Driven cars steer with yaw velocity.** `car.gd._drive_physics` must not write `rotation`
  straight from steer input. It keeps a signed steering yaw rate (`_steer_vel`,
  `DRIVE_STEER_ACCEL` / `DRIVE_STEER_DECEL`) and a world-space velocity
  (`_drive_speed` + `_knock`): the body rotates first, then tire grip (`DRIVE_TIRE_GRIP`,
  `_drive_grip_scale`) pulls the velocity toward the nose at a finite lateral rate. Asking
  for more yaw than the tires can hold makes the car drift, and at speed on full lock it
  spins out; the self-align term straightens it when the wheel is released. Keep the
  velocity in world space while changing this model — rotating it with the body removes the
  slip/spin state — and leave the AI rail/Bezier movement untouched (the evasive swerve is the
  one deliberate exception: it calls the same `_drive_step` while off-rails).

- **Crash damage also hurts the driver.** `car.gd._register_impact` (the single dent path,
  reached from `receive_crash_impulse` for wall and car-to-car hits) calls
  `player.gd.receive_car_crash(impact, contact)` whenever `driver != null`, and
  `receive_bullet_impact` does the same when a round's path crosses the cabin of a
  player-driven car (`_shot_could_hit_driver`; a parked claimed car has no driver and is
  skipped). The player method gates on its own short `car_crash_hurt_cooldown` (the resolver
  can fire on consecutive contact frames) and deals 1-3 HP scaled by `car_crash_hurt_ref`, so
  the same wall at full throttle costs more than a parking-lot nudge. Keep the injury on
  the player side (cooldown + severity + `harm()` blood/red-flash/death handling), not in
  the car, and keep AI cars unaffected. This also makes a rider vulnerable to hostile
  gunfire: while riding, the player Hurtbox is off, so a cabin shot reaches the car first.

- **The driven engine uses recorded RPM layers.** `vehicle_audio.gd.engine_streams()` owns
  six duplicated, forward-looping CC0 WAV resources; `player.gd` keeps six non-positional
  players running at one shared, narrowly trimmed pitch and equal-power crossfades only the
  adjacent RPM pair. Road speed supplies base RPM and `car.gd.drive_throttle` (the actual
  clamped keyboard/touch pedal) adds load/revs; idle is audible only while seated and every
  layer fades out on exit. Do not restart loops at layer boundaries, use a linear two-sample
  gain sum, or restore the old 0.72–1.65 pitch sweep over one synthesized oscillator. The
  engine bus has its own gentle lowpass; whoosh/crash synthesis and their buses are separate.

- **Crash audio follows impact energy and material.** Every physics resolver must pass its
  actual collider through `_crash_fx(contact, speed, collider)`; `car.gd._impact_surface()`
  maps cars, buildings/prop walls, metal props and palms to separate banks. Closing speed
  is continuous: `_play_impact()` equal-power crossfades the two adjacent cached severity
  layers (six pooled voices = three uninterrupted blended hits), with contact region and
  existing damage as smaller modifiers on top of the independently seeded event variants.
  Material dB offsets compensate for peak-normalized samples having different perceived
  loudness: a resonant sign/post ring cuts through much more than a broadband car crunch,
  so material gain staging keeps every secondary impact below a full car-to-car collision
  (currently −8 dB; masonry −3, wood −4.5), and its modes must not dominate the
  body/crunch. Keep the 4 surfaces × 4 layers × 3 variants
  prewarmed during the first car's `_ready`; do not synthesize on the collision frame or
  go back to one quantized light/medium/heavy sample. The event-based helpers in
  `vehicle_audio.gd` must keep independently seeded timing/resonance variation and click-free
  tails; there are deliberately no imported crash recordings to keep web/single-file export
  self-contained.

- **The wind bed is procedural, seamless and staged.** `wind_ambience.gd` (added by
  `main.gd` as the non-positional `WindAmbience` player) synthesizes one 16 s stereo loop
  from a shared two-pole low rumble plus independent per-channel mid/high noise bands,
  gusted by incommensurate LFOs. The buffer is generated `CROSSFADE_S` longer than the loop
  and that tail is equal-power blended into the head, so sample 0 continues the raw signal
  after the last frame; do not replace the seam handling with a plain fade-to-silence (that
  reintroduces a swell/dip every loop). Building it in one pass costs ~0.9 s on the reference
  machine, so the sampler/filter state is carried across `_process` chunks under
  `FRAME_BUDGET_US`; keep the build staged and keep the node a plain `AudioStreamPlayer`
  so `pause_menu.gd`'s stream park freezes it. No recording is imported, so the web export
  stays self-contained.
