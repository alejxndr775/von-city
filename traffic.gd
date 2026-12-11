extends Node2D
## Procedural looping traffic: cars drive the road ribbons from city.gd
## and loop around the city.
##
## Spawning (no pop-in): cars only ever appear out of the player's view,
## in a ring around the player. Initial placement, top-ups and far-car
## relocation all use rejection sampling inside that ring; teleports only
## ever happen while the car itself is already out of view. Wrap-around at
## a road end is additionally guarded by the car (see car.gd): if the
## wrap target is in view it U-turns instead of teleporting. Both ends of
## a through-road usually sit far off-screen in the ocean anyway.
##
## Lane model (right-hand traffic, matches road_asphalt.gdshader which
## centers lanes at -half + (i+0.5)*lane_w):
##   forward cars (route start->end) ride lane centers with offset > 0
##   (right of forward travel); backward cars ride offsets < 0.
## Single-lane roads (lanes == 1) use offset 0 with a random direction.
## Counts scale with total asphalt length so big maps get more cars.
##
## Turning: at every road crossing the car randomly goes straight, turns
## left or turns right onto the crossing road (see _build_junctions /
## _roll_turn). When the crossing sits at the car's own road tip (no asphalt
## past the box and no route-link seam), straight would leave the road, so
## the car must turn if any turn exists (see _straight_continues). Junction exits are derived from city.get_junctions, so
## cars follow the edited street graph instead of single-road ping-pong.
## The choice is rolled while the car is still approaching (so it can brake
## into the turn), then executed at the junction entry: car.gd follows a
## short Bezier arc from the approach lane into the new road's lane at a
## slow, constant speed, stopping if anything blocks the arc. Turn entry is
## never a teleport — the arc starts at the car's current pose and hands
## back to the new rail exactly at its end pose.

const CarScript := preload("res://car.gd")
const CityLayout := preload("res://city.gd")

@export var max_cars := 28
@export var meters_per_car := 12000.0
@export var max_per_road := 6
## Traffic cruise speed band (px/s): 1.5x the previous 1530..2970 tuning.
@export var speed_min := 2295.0
@export var speed_max := 4455.0
@export var step := 60.0 # route resample spacing (finer than the 120px 3D ribbons)
## Out-of-view spawn ring around the player (world px, on top of the
## view radius): cars appear between inner_pad and inner_pad + band
## outside the visible rect, so they drive into sight instead of popping.
@export var spawn_inner_pad := 300.0
@export var spawn_outer_band := 4000.0
## Cars farther than view radius + this get relocated back into the ring
## (only while they are out of view, so the teleport stays invisible).
@export var despawn_extra := 6000.0
@export var maintain_interval := 0.5 # seconds between top-up / relocate passes
@export var min_car_gap := 1750.0 # min Euclidean spacing between cars at spawn (1400 * 1.25 for bigger bodies)
@export var placement_tries := 30 # rejection samples per spawn attempt
## Random-turn tuning: straight/left/right chance at each junction, turn
## buckets by relative heading, decision cooldown travelled afterwards.
@export var turn_straight := 0.5 # P(keep road) at a junction
@export var turn_left := 0.25 # P(left) — remainder goes right
@export var junction_step := 120.0 # resample used for junction detection
@export var participate_pad := 300.0 # road counts at a junction within half-width + this
@export var turn_cooldown := 1200.0 # px travelled after a decision before the next one
## Junction turns: plan early, brake into the box, then follow a short arc.
## turn_plan_dist is where the random choice is rolled (far enough out to
## shed cruise speed). turn_entry_pad starts the arc just outside the
## junction asphalt; turn_exit_pad hands back to rails just past the
## crossing centre. turn_speed is the (slow) arc speed; car.gd stops if
## anything blocks the arc and abandons it after turn_block_timeout.
@export var turn_plan_dist := 2600.0
@export var turn_entry_pad := 160.0
@export var turn_exit_pad := 120.0
@export var turn_speed := 650.0
@export var turn_block_timeout := 6.0
## Night headlight budget: at most this many nearest cars burn real
## SpotLights (see car.gd hl_priority). Same on-screen result, flat cost.
## NOTE: car.gd builds 2 spots per car. Keep 2 * headlight_budget and
## QualitySettings.street_lights inside the Compatibility light limits
## (rendering/limits/opengl/max_lights_per_object = 64 and
## max_renderable_lights = 80 in project.godot) or the renderer culls the
## extras and the pools pop/flicker.
@export var headlight_budget := 8
## Distance bands for that budget. A car inside headlight_on_dist may take a
## free slot; one already lit keeps it out to headlight_off_dist, so a car
## hovering at the budget edge cannot strobe as the player drives past.
@export var headlight_on_dist := 6000.0
@export var headlight_off_dist := 7000.0

const TINTS: Array = [
	# Bright, high-value paints: the body texture is near-white (#f5f5f5),
	# so these multiply into vivid paint that still reads after dusk and in
	# shadow (car_paint.gdshader adds a small lift plus a cloud sheen).
	Color(1.0, 1.0, 1.0), # stock white: car.svg as authored
	Color(1.0, 0.70, 0.68), # red
	Color(0.70, 0.86, 1.0), # blue
	Color(1.0, 1.0, 0.72), # taxi yellow
	Color(0.84, 0.87, 0.94), # silver
	Color(0.66, 0.69, 0.76), # graphite
]

var _city: Node2D = null
var _city3d: Node3D = null
var _player: Node2D = null
## Sibling pedestrian manager, resolved lazily (map builds/reloads may reorder
## _ready). Only the crosswalk-yield queries below read it.
var _peds: Node = null
var _rng := RandomNumberGenerator.new()
var _built_for := -1
var _maint_t := 0.0
# Cached routes from the last rebuild: [{pts, cum, width, lanes, len}].
# Cars hold their own copies, so this is only used for (re)placement.
var _routes: Array = []
# Cached traffic-car list, rebuilt after each spawn/relocate pass. car.gd
# reads this instead of walking the child list with is_in_group() per scan.
var _cars_cache: Array = []
# Junction graph: _junctions_global = [{pos, exits: [{road, s, tangent}]}],
# _road_junctions[ri] = sorted [{s, junc}] decision points along road ri.
var _junctions_global: Array = []
var _road_junctions: Array = []
# End-to-end links between split roads (OSM blocks, scenic-loop arcs):
# _route_links[Vector2i(route_idx, exit_end)] = {route, s, dir}.
var _route_links: Dictionary = {}
# Junction reservations are pairwise: cars compare distance/priority for
# the same box, so no global lock can be left behind by a parked wreck.
const YIELD_STOP_PAD := 520.0 # car half-length + bumper gap past the asphalt
## Crosswalk yield: stop this far ahead of the car's nose from the walker's
## curb-to-curb crossing segment, so the car sits behind the painted stop bar
## (the zebra band is ~270 px deep and the bar another ~120 px back), never on
## the crossing. The cap is measured to the segment (see
## crosswalk_speed_limit), which is why a walker stepping off the far curb is
## enough to stop the approach.
const PED_STOP_MARGIN := 420.0
const PED_YIELD_REACH := 9000.0 # ignore crossings farther than this along the ray
## Same-road guard: |dot(car heading, walker's route tangent)|. A walker
## crossing this road walks along it (or the other way), while the cross
## street's own zebras at an oblique junction can sit close enough for the
## ray test to clip them. Requires a fairly clear alignment, not exact.
const PED_ROAD_ALIGN := 0.7


func _ready() -> void:
	_rng.randomize()
	# Quality preset caps the fleet and the night light budget. The authored
	# defaults stay in the exports so the editor shows the full look; the
	# preset only ever shrinks them.
	max_cars = mini(max_cars, QualitySettings.max_cars)
	headlight_budget = mini(headlight_budget, QualitySettings.car_headlights)
	_city = get_parent().get_node_or_null("City") as Node2D
	_city3d = get_parent().get_node_or_null("City3D") as Node3D
	if _city != null and _city.has_signal("map_changed"):
		var cb := Callable(self, "_on_map_changed")
		if not _city.is_connected("map_changed", cb):
			_city.connect("map_changed", cb)
	call_deferred("_rebuild")


func _on_map_changed() -> void:
	call_deferred("_rebuild")


func _process(delta: float) -> void:
	# City._ready (map load) may run after us; build once it is ready so
	# an auto-loaded map still gets traffic on first boot.
	if _built_for < 0 and _city != null and _city.has_method("is_map_ready"):
		if bool(_city.call("is_map_ready")):
			_rebuild()
			return
	if _built_for < 0:
		return
	_maint_t += delta
	if _maint_t >= maintain_interval:
		_maint_t = 0.0
		_maintain()


# ---------------------------------------------------------------- player / view

func _player_node() -> Node2D:
	if _player != null and is_instance_valid(_player):
		return _player
	if get_parent() != null:
		_player = get_parent().get_node_or_null("Player") as Node2D
	if _player == null and get_tree() != null and get_tree().current_scene != null:
		_player = get_tree().current_scene.get_node_or_null("Player") as Node2D
	return _player


func _view_rect(margin: float = 0.0) -> Rect2:
	# Current visible world rect (camera look-ahead included). Falls back
	# to an empty rect when the player/camera is missing (tests).
	var p := _player_node()
	if p == null:
		return Rect2()
	var cam := p.get_node_or_null("Camera2D") as Camera2D
	var z := 1.0
	var center := p.global_position
	if cam != null:
		z = maxf(cam.zoom.x, 0.0001)
		center = p.global_position + cam.position
	var vp := get_viewport().get_visible_rect().size
	var half := vp * 0.5 / z
	return Rect2(center - half, vp / z).grow(margin)


func is_in_view(pos: Vector2, margin: float = 625.0) -> bool:
	# Margin ~ car half-length + slack so "out of view" means fully hidden.
	# 625 = 500 * 1.25 for the bigger bodies.
	if _player_node() == null:
		return false
	return _view_rect(margin).has_point(pos)


func _view_radius() -> float:
	# Half-diagonal of the visible rect + margin: distance beyond which a
	# point is guaranteed off-screen in every direction.
	var p := _player_node()
	if p == null:
		return 0.0
	var cam := p.get_node_or_null("Camera2D") as Camera2D
	var z := 1.0
	if cam != null:
		z = maxf(cam.zoom.x, 0.0001)
	var vp := get_viewport().get_visible_rect().size
	return (vp * 0.5 / z).length() + 500.0 # 400 * 1.25 for bigger bodies


# ---------------------------------------------------------------- build / maintain

func _rebuild() -> void:
	for c in get_children():
		if c.is_in_group("traffic_cars"):
			(c as Node).queue_free()
	_cars_cache.clear()
	_built_for = 1
	_routes.clear()
	if _city == null or _city3d == null:
		_city = get_parent().get_node_or_null("City") as Node2D
		_city3d = get_parent().get_node_or_null("City3D") as Node3D
	if _city == null or _city3d == null:
		return
	if _city.has_method("is_map_ready") and not bool(_city.call("is_map_ready")):
		_built_for = -1 # retry in _process once the map has spawned
		return
	if not _city.has_method("get_road_polylines"):
		return
	var polys: Array = _city.call("get_road_polylines", step)
	for pd in polys:
		var pts: PackedVector2Array = pd["pts"]
		if pts.size() < 2:
			continue
		var road_len := _poly_len(pts)
		if road_len < 2000.0:
			continue # stub: not worth a car
		_routes.append({"pts": pts, "cum": _build_cum(pts),
			"width": float(pd["width"]),
			"parking": float(pd.get("parking", 0.0)),
			"lanes": int(pd.get("lanes", 2)), "len": road_len,
			"divider": String(pd.get("divider", "none")),
			"oneway": bool(pd.get("oneway", false)),
			"oneway_dir": 1 if int(pd.get("oneway_dir", 1)) >= 0 else -1})
	if _routes.is_empty():
		return
	_build_junctions()
	_build_route_links()
	_top_up()
	_refresh_cars_cache()
	_update_headlight_budget()


func _maintain() -> void:
	if _routes.is_empty() or _city3d == null:
		return
	var p := _player_node()
	if p == null:
		return # no view to stay out of: leave cars looping as placed
	var radius := _view_radius()
	var far := radius + despawn_extra
	# Relocate cars that drifted far outside the bubble. The car itself
	# is out of view, and the target is out of view, so no visible pop.
	# Player-claimed cars (driven or parked) are never relocated: the
	# player's ride stays where it was left.
	for c in get_children():
		if not c.is_in_group("traffic_cars"):
			continue
		if _is_claimed(c):
			continue
		var car := c as Node2D
		if car.global_position.distance_to(p.global_position) > far:
			_place_existing(car)
	_top_up()
	_refresh_cars_cache()
	_update_headlight_budget()


func traffic_cars() -> Array:
	# Cached fleet list for car.gd's gap/swerve scans (car._fleet). Rebuilt
	# after each spawn/relocate pass, so the per-frame loops no longer walk
	# the child list and call is_in_group() on every sibling for every car.
	return _cars_cache


func _refresh_cars_cache() -> void:
	_cars_cache.clear()
	for c in get_children():
		# A rebuild queue_frees the old fleet and immediately re-fills this
		# cache; queued cars are still children (and still valid) this frame,
		# but they die at frame end. Never hand readers a node that is already
		# on its way out: pedestrian_interest.gd and car.gd hold this list
		# across frames.
		if c.is_queued_for_deletion():
			continue
		if c is TrafficCar and (c as Node).is_in_group("traffic_cars"):
			_cars_cache.append(c)


func _update_headlight_budget() -> void:
	# The budget is a *sticky* set, never a fresh nearest-N sort every tick.
	# Re-sorting alone re-ranks cars at the cutoff twice a second, so a car
	# at the budget edge strobes its lamps on/off while the player drives
	# past. Here a lit car keeps its slot until it is clearly out of range
	# or several other cars are closer; only then does the nearest unlit car
	# take the freed slot. Each car changes state at most once per pass.
	var p := _player_node()
	if p == null:
		return
	var pp := p.global_position
	var entries: Array = []
	for c in get_children():
		if c.is_in_group("traffic_cars"):
			entries.append({"car": c,
				"d2": (c as Node2D).global_position.distance_squared_to(pp)})
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["d2"]) < float(b["d2"]))
	var on2 := headlight_on_dist * headlight_on_dist
	var off2 := headlight_off_dist * headlight_off_dist
	var lit := {}
	var keep := headlight_budget
	for i in range(entries.size()):
		var e: Dictionary = entries[i]
		var car := e["car"] as Node
		if not bool(car.get("hl_priority")):
			continue
		# Keep the slot only while still near and not pushed far down the
		# ranking by newcomers (the slack is the hysteresis band).
		if keep <= 0 or float(e["d2"]) > off2 \
				or i >= headlight_budget + 3:
			continue
		lit[car.get_instance_id()] = true
		keep -= 1
	for e in entries:
		if lit.size() >= headlight_budget:
			break
		var car2 := e["car"] as Node
		if lit.has(car2.get_instance_id()):
			continue
		if float(e["d2"]) > on2:
			break # sorted by distance: everything left is farther
		lit[car2.get_instance_id()] = true
	for e in entries:
		var car3 := e["car"] as Node
		car3.set("hl_priority", lit.has(car3.get_instance_id()))


func _is_claimed(c: Node) -> bool:
	if c.has_method("is_claimed"):
		return bool(c.call("is_claimed"))
	return false


func _desired_count() -> int:
	var total := 0
	for r in _routes:
		total += clampi(int(float(r["len"]) / meters_per_car) + 1, 1, max_per_road)
	return mini(total, max_cars)


func _car_count() -> int:
	var n := 0
	for c in get_children():
		if c.is_in_group("traffic_cars") and not _is_claimed(c):
			n += 1
	return n


func _top_up() -> void:
	var want := _desired_count() - _car_count()
	var guard := 0
	while want > 0 and guard < max_cars + 4:
		guard += 1
		if _place_new():
			want -= 1
		else:
			break # ring has no room: stop instead of forcing pop-in


# ---------------------------------------------------------------- placement

func _place_new() -> bool:
	# Spawn one car via out-of-view ring sampling (falls back to anywhere
	# when there is no player, e.g. headless tests).
	if _player_node() == null:
		return _place_random_anywhere()
	var spot := _sample_ring_spot()
	if spot.is_empty():
		return false
	var car: Node2D = CarScript.create(self)
	car.call("configure", _city3d, spot["pts"], int(spot["ri"]),
		float(spot["s"]), _rng.randf_range(speed_min, speed_max),
		int(spot["dir"]), float(spot["offset"]), _random_tint(),
		bool(spot.get("oneway", false)), int(spot.get("oneway_dir", 1)))
	return true


func _place_existing(car: Node2D) -> bool:
	# Relocate a far car back into the ring (car is out of view already).
	var spot := _sample_ring_spot()
	if spot.is_empty():
		return false
	car.call("configure", _city3d, spot["pts"], int(spot["ri"]),
		float(spot["s"]), _rng.randf_range(speed_min, speed_max),
		int(spot["dir"]), float(spot["offset"]), _random_tint(),
		bool(spot.get("oneway", false)), int(spot.get("oneway_dir", 1)))
	return true


func _random_tint() -> Color:
	return TINTS[_rng.randi_range(0, TINTS.size() - 1)]


## Spawn a stolen parked car at an exact curb pose (hijack minigame success).
## The car is claimed but driverless, so it sits as a solid body until the
## player boards it; traffic maintenance never relocates claimed cars.
func spawn_stolen_car(pos: Vector2, yaw: float, tint_idx: int) -> Node2D:
	var tint: Color = TINTS[clampi(tint_idx, 0, TINTS.size() - 1)]
	var car: Node2D = CarScript.create(self)
	car.call("make_stolen", pos, yaw, tint, _city3d)
	_refresh_cars_cache()
	return car


func _sample_ring_spot() -> Dictionary:
	# Rejection-sample a (road, s, dir, offset) whose road position sits
	# inside the out-of-view ring around the player with spacing to cars.
	var p := _player_node()
	if p == null or _routes.is_empty():
		return {}
	var radius := _view_radius()
	var inner := radius + spawn_inner_pad
	var outer := radius + spawn_inner_pad + spawn_outer_band
	var total := 0.0
	for r in _routes:
		total += float(r["len"])
	if total <= 0.0:
		return {}
	for t in range(placement_tries):
		var pick := _rng.randf_range(0.0, total)
		var ri := 0
		for i in range(_routes.size()):
			pick -= float(_routes[i]["len"])
			if pick <= 0.0:
				ri = i
				break
		var r: Dictionary = _routes[ri]
		var pts: PackedVector2Array = r["pts"]
		var road_len := float(r["len"])
		var s := _rng.randf_range(0.0, maxf(road_len - 1.0, 1.0))
		var oneway := bool(r.get("oneway", false))
		var dir_sign := int(r.get("oneway_dir", 1)) if oneway \
			else (1 if _rng.randf() < 0.5 else -1)
		var offset := _pick_lane_offset(float(r["width"]),
			int(r["lanes"]), dir_sign, oneway,
			float(r.get("parking", 0.0)), String(r.get("divider", "none")))
		var pos := _pos_on_route(pts, road_len, s, offset)
		var d := pos.distance_to(p.global_position)
		if d < inner or d > outer:
			continue
		if is_in_view(pos):
			continue # belt and suspenders: rect check vs. radial ring
		if _violates_gap(pos):
			continue
		return {"pts": pts, "ri": ri, "s": s, "dir": dir_sign,
			"offset": offset, "oneway": oneway,
			"oneway_dir": int(r.get("oneway_dir", 1))}
	return {}


func _place_random_anywhere() -> bool:
	# Fallback without a player (tests): anywhere on a random road.
	if _routes.is_empty():
		return false
	var total := 0.0
	for r in _routes:
		total += float(r["len"])
	var pick := _rng.randf_range(0.0, maxf(total - 1.0, 1.0))
	for ri in range(_routes.size()):
		var r: Dictionary = _routes[ri]
		pick -= float(r["len"])
		if pick <= 0.0:
			var pts: PackedVector2Array = r["pts"]
			var s := _rng.randf_range(0.0, maxf(float(r["len"]) - 1.0, 1.0))
			var oneway := bool(r.get("oneway", false))
			var dir_sign := int(r.get("oneway_dir", 1)) if oneway \
				else (1 if _rng.randf() < 0.5 else -1)
			var offset := _pick_lane_offset(float(r["width"]),
				int(r["lanes"]), dir_sign, oneway,
				float(r.get("parking", 0.0)), String(r.get("divider", "none")))
			var car: Node2D = CarScript.create(self)
			car.call("configure", _city3d, pts, ri, s,
				_rng.randf_range(speed_min, speed_max), dir_sign, offset,
				_random_tint(), oneway, int(r.get("oneway_dir", 1)))
			return true
	return false
func _violates_gap(pos: Vector2) -> bool:
	for c in get_children():
		if c.is_in_group("traffic_cars"):
			if (c as Node2D).global_position.distance_to(pos) < min_car_gap:
				return true
	return false


func _pos_on_route(pts: PackedVector2Array, road_len: float, s: float,
		offset: float) -> Vector2:
	# Road point at arc distance s + lateral lane offset (matches the
	# right-of-forward convention in car.gd).
	if pts.size() < 2 or road_len <= 0.0:
		return pts[0] if pts.size() > 0 else Vector2.ZERO
	var sc := clampf(s, 0.0, maxf(road_len - 1.0, 0.001))
	var acc := 0.0
	for i in range(1, pts.size()):
		var seg := pts[i - 1].distance_to(pts[i])
		if acc + seg >= sc:
			var t := 0.0
			if seg > 0.001:
				t = (sc - acc) / seg
			var center := pts[i - 1].lerp(pts[i], t)
			var d := pts[i] - pts[i - 1]
			var tangent := Vector2.RIGHT
			if d.length() > 0.5:
				tangent = d.normalized()
			return center + Vector2(-tangent.y, tangent.x) * offset
		acc += seg
	var tangent2 := (pts[pts.size() - 1] - pts[pts.size() - 2]).normalized()
	return pts[pts.size() - 1] + Vector2(-tangent2.y, tangent2.x) * offset


func _poly_len(pts: PackedVector2Array) -> float:
	var acc := 0.0
	for i in range(1, pts.size()):
		acc += pts[i - 1].distance_to(pts[i])
	return acc


func _lane_centers(width: float, lanes: int, dir_sign: int,
		oneway: bool = false, parking: float = 0.0,
		divider: String = "none") -> PackedFloat32Array:
	# Legal lane-centre offsets in the raw route-frame right-axis convention
	# used by car.gd's _pose_at. Single source for placement, turn
	# projection and evasive swerving, so those three never disagree.
	# Keep the body inside the asphalt with a small curb margin.
	# 175 = 140 * 1.25 so the bigger body keeps the same curb clearance.
	# `parking` is the parallel-parking bay per curb: lane geometry lives on
	# the carriageway between the bays, exactly like road_asphalt.gdshader.
	# Divided avenues ("median") split the painted carriageway in two: the
	# raised island (MEDIAN_CLEAR_HALF per side, skirt included) carries no
	# lanes, so each travel side gets its own carriageway outside the island.
	var out := PackedFloat32Array()
	var drive_w := maxf(width - 2.0 * parking, 1.0)
	var half := drive_w * 0.5 - 175.0
	if half < 75.0 or lanes <= 1:
		out.append(0.0)
		return out
	if divider == "median" and CityLayout.median_island_qualifies(width):
		var median_clear := CityLayout.MEDIAN_CLEAR_HALF
		var carriageway_w := (drive_w - 2.0 * median_clear) * 0.5
		var lanes_per_side := int(lanes / 2)
		if lanes_per_side >= 1 \
				and carriageway_w / float(lanes_per_side) >= 300.0:
			var lane_w2 := carriageway_w / float(lanes_per_side)
			# Typed loop variable: an untyped `for s in [1.0, -1.0]` yields a
			# Variant, which makes the `c2` inference below fail to parse.
			for s: float in [1.0, -1.0]:
				# Two-way: only the carriageway on the right of travel is
				# legal. One-way divided: both carriageways run the same way.
				if not oneway:
					if dir_sign > 0 and s < 0.0:
						continue
					if dir_sign < 0 and s > 0.0:
						continue
				for i in range(lanes_per_side):
					var c2 := s * (median_clear \
						+ (float(i) + 0.5) * lane_w2)
					out.append(clampf(c2, -half, half))
			if out.is_empty():
				out.append(0.0)
			return out
		# Else fall through to the undivided formula below.
	var lane_w := drive_w / float(maxi(lanes, 1))
	for i in range(lanes):
		var c := -drive_w * 0.5 + (float(i) + 0.5) * lane_w
		# One-way: every lane runs the same direction, so any centre is
		# legal. Two-way: only lanes on the right of travel may be used.
		if oneway or (dir_sign > 0 and c > 1.0) \
				or (dir_sign < 0 and c < -1.0):
			out.append(clampf(c, -half, half))
	if out.is_empty():
		# Odd lane count: the middle lane (c == 0) serves both ways.
		out.append(0.0)
	return out


## Public wrapper used by car.gd's evasive swerve: the legal lane centres for
## a route and travel direction (empty when the route index is stale).
func legal_lane_offsets(road_idx: int, dir_sign: int) -> PackedFloat32Array:
	if road_idx < 0 or road_idx >= _routes.size():
		return PackedFloat32Array()
	var r: Dictionary = _routes[road_idx]
	return _lane_centers(float(r["width"]), int(r["lanes"]), dir_sign,
		bool(r.get("oneway", false)), float(r.get("parking", 0.0)),
		String(r.get("divider", "none")))


## Drivable lateral band for evasive swerving, in the same raw route-frame
## right-axis convention car.gd's _pose_at uses: x = inner bound, y = curb
## bound. Two-way roads stay on the travel side of the centre line (and off a
## raised median); one-way roads use the full carriageway width. Returns a
## zero Vector2 when the route is too narrow to swerve at all.
func swerve_bounds(road_idx: int, dir_sign: int) -> Vector2:
	if road_idx < 0 or road_idx >= _routes.size():
		return Vector2.ZERO
	var r: Dictionary = _routes[road_idx]
	var drive_w := maxf(float(r["width"]) - 2.0
		* float(r.get("parking", 0.0)), 1.0)
	var half := drive_w * 0.5 - 175.0
	if half < 60.0:
		return Vector2.ZERO
	if bool(r.get("oneway", false)):
		return Vector2(-half, half)
	# Car body half-width is ~107 px; 150 keeps its edge off the centre
	# line. On a divided avenue the raised island's clear half-width plus
	# the body is the real inner limit, so AI swerves stay off the median.
	var inner := 150.0
	if String(r.get("divider", "none")) == "median":
		inner = maxf(inner, CityLayout.MEDIAN_CLEAR_HALF + 130.0)
	inner = minf(inner, half - 60.0)
	return Vector2(inner, half) if dir_sign > 0 else Vector2(-half, -inner)


func _pick_lane_offset(width: float, lanes: int, dir_sign: int,
		oneway: bool = false, parking: float = 0.0,
		divider: String = "none") -> float:
	var centers := _lane_centers(width, lanes, dir_sign, oneway, parking,
		divider)
	if centers.size() <= 1:
		return centers[0] if centers.size() > 0 else 0.0
	return centers[_rng.randi_range(0, centers.size() - 1)]


## Snap a desired physical lateral offset to the nearest legal lane centre.
## Used when turning: a car left near the centre line must not "merge" into
## the oncoming lane (the old +1px legality test did exactly that).
func _nearest_lane_offset(width: float, lanes: int, dir_sign: int,
		oneway: bool, off: float, parking: float = 0.0,
		divider: String = "none") -> float:
	var centers := _lane_centers(width, lanes, dir_sign, oneway, parking,
		divider)
	var best := 0.0
	var best_d := INF
	for c in centers:
		var d := absf(c - off)
		if d < best_d:
			best_d = d
			best = c
	return best


# ---------------------------------------------------------------- junctions & turning

func _build_cum(pts: PackedVector2Array) -> PackedFloat32Array:
	var cum := PackedFloat32Array()
	cum.append(0.0)
	var acc := 0.0
	for i in range(1, pts.size()):
		acc += pts[i - 1].distance_to(pts[i])
		cum.append(acc)
	return cum


func _build_junctions() -> void:
	# Junction graph from the city's own crossing detection: for every
	# ribbon crossing, record per-road exits (arc position + tangent) so
	# cars can turn onto crossing roads. Single-road hits (a road passing
	# near another pair's crossing) are dropped — a turn needs 2+ roads.
	# Grid prefilter: only routes whose bounds (grown by half-width +
	# pad) contain the junction can participate, so each hit projects a
	# handful of routes instead of all of them.
	_junctions_global.clear()
	_road_junctions.clear()
	for i in range(_routes.size()):
		_road_junctions.append([])
	if not _city.has_method("get_road_polylines"):
		return
	# Reuse the city's shared road frame when available: the crossing search
	# is the expensive part of a map build, and it is already cached there
	# (profile_load measures junction detection at ~0.5-2s on the shipped
	# maps). Falling back to a local search keeps this usable without City.
	var hits: Array = []
	if _city.has_method("get_road_frame"):
		hits = (_city.call("get_road_frame") as Dictionary).get("junctions", [])
	if hits.is_empty():
		var search_polys: Array = _city.call("get_road_polylines", junction_step)
		hits = _city.call("get_junctions_for", search_polys)
	var pads: Array = []
	pads.resize(_routes.size())
	var rects: Array = []
	rects.resize(_routes.size())
	for ri in range(_routes.size()):
		var rpts: PackedVector2Array = (_routes[ri] as Dictionary)["pts"]
		var r := Rect2(rpts[0], Vector2.ZERO) if rpts.size() > 0 else Rect2()
		for q in rpts:
			r = r.expand(q)
		var pad := float((_routes[ri] as Dictionary)["width"]) * 0.5 + participate_pad
		pads[ri] = pad
		rects[ri] = r.grow(pad)
	var grid := CityLayout.build_rect_grid(rects)
	for h in hits:
		var jp: Vector2 = (h as Dictionary)["pos"]
		var exits: Array = []
		for ri in CityLayout.query_rect_grid(grid, Rect2(jp, Vector2.ZERO)):
			var r: Dictionary = _routes[ri]
			if not (rects[ri] as Rect2).has_point(jp):
				continue
			var proj := _project_on_route(r, jp)
			if float(proj["dist"]) <= float(r["width"]) * 0.5 + participate_pad:
				exits.append({"road": ri, "s": float(proj["s"]),
					"tangent": proj["tangent"], "point": proj["point"]})
		var distinct := {}
		for e in exits:
			distinct[int((e as Dictionary)["road"])] = true
		if distinct.size() < 2:
			continue
		var ji := _junctions_global.size()
		var jhalf := 0.0
		for e in exits:
			jhalf = maxf(jhalf,
				float((_routes[int((e as Dictionary)["road"])] as Dictionary)["width"]) * 0.5)
		_junctions_global.append({"pos": jp, "half": jhalf,
			"continuation": bool((h as Dictionary).get("continuation", false)),
			"exits": exits})
		for e in exits:
			var ed: Dictionary = e
			(_road_junctions[int(ed["road"])] as Array).append(
				{"s": float(ed["s"]), "junc": ji})
	for lst in _road_junctions:
		(lst as Array).sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return float(a["s"]) < float(b["s"]))


func _project_on_route(r: Dictionary, p: Vector2) -> Dictionary:
	# Nearest center-line frame to p: arc s, distance, tangent, point.
	var pts: PackedVector2Array = r["pts"]
	var cum: PackedFloat32Array = r["cum"]
	var best_d2 := 1e30
	var best_s := 0.0
	var best_t := Vector2.RIGHT
	var best_q := pts[0]
	for i in range(1, pts.size()):
		var a := pts[i - 1]
		var b := pts[i]
		var q := Geometry2D.get_closest_point_to_segment(p, a, b)
		var d2 := p.distance_squared_to(q)
		if d2 < best_d2:
			best_d2 = d2
			best_q = q
			var seg := a.distance_to(b)
			var t := 0.0
			if seg > 0.001:
				t = clampf((q - a).dot(b - a) / (seg * seg), 0.0, 1.0)
			best_s = float(cum[i - 1]) + t * seg
			best_t = Vector2.RIGHT
			if seg > 0.5:
				best_t = (b - a) / seg
	return {"s": best_s, "dist": sqrt(best_d2), "tangent": best_t,
		"point": best_q}


func get_junctions_for_road(road_idx: int) -> Array:
	# Sorted [{s, junc}] decision points along one road (defensive copy).
	if road_idx < 0 or road_idx >= _road_junctions.size():
		return []
	return (_road_junctions[road_idx] as Array).duplicate()


## Next junction ahead for a car: {junc, dist, route, heading, half}.
func _car_junction_info(car: Node2D) -> Dictionary:
	var ri := int(car.get("_route_idx"))
	if ri < 0 or ri >= _road_junctions.size():
		return {}
	var lst: Array = _road_junctions[ri]
	if lst.is_empty():
		return {}
	var s := float(car.get("_s"))
	var dir := int(car.get("_dir"))
	var best_j := -1
	var best_dist := INF
	for e in lst:
		var es := float((e as Dictionary)["s"])
		var d := 0.0
		if dir > 0:
			if es < s - 40.0:
				continue
			d = es - s
		else:
			if es > s + 40.0:
				continue
			d = s - es
		if d < best_dist:
			best_dist = d
			best_j = int((e as Dictionary)["junc"])
	if best_j < 0 or best_j >= _junctions_global.size():
		return {}
	var jd: Dictionary = _junctions_global[best_j]
	return {"junc": best_j, "dist": best_dist, "route": ri,
		"heading": Vector2.RIGHT.rotated((car as Node2D).rotation),
		"half": float(jd["half"]), "pos": jd["pos"]}

func _car_priority(a: Node2D, b: Node2D) -> bool:
	var ra := int(a.get("_route_idx"))
	var rb := int(b.get("_route_idx"))
	if ra != rb:
		return ra < rb
	return a.get_instance_id() < b.get_instance_id()


## Speed cap for the next junction. Pairwise right-of-way between cars
## aiming at the same box: the nearer / higher-priority car goes, the
## other brakes at its stop line. No global lock can be left behind by a
## parked or wrecked car.
func junction_speed_limit(car: Node2D) -> float:
	var info := _car_junction_info(car)
	if info.is_empty():
		_ensure_turn_plan(car, {})
		return INF
	var best_j := int(info["junc"])
	var best_dist := float(info["dist"])
	var half := float(info["half"])
	var jp: Vector2 = info["pos"]
	# Roll (once) whether this car will turn here. Doing it on approach lets
	# the speed cap below brake the car into the box instead of the old
	# full-speed pivot after the junction. While the post-turn decision
	# cooldown is still running the car cannot take this junction (car.gd
	# skips the commit), so do not brake for a turn it will not make.
	var can_plan := float(car.get("_cooldown_px")) <= 0.0
	_ensure_turn_plan(car, info if can_plan else {})
	if best_dist <= half + 80.0:
		return INF # already inside the asphalt: never stop in the box
	var stop_dist := half + YIELD_STOP_PAD
	var my_heading: Vector2 = info["heading"]
	var my_route := int(info["route"])
	var my_gd := (car as Node2D).global_position.distance_to(jp)
	var limit := INF
	# Iterate the manager's cached fleet (already filtered to traffic cars):
	# get_children() allocated a fresh Array and an is_in_group() check per car
	# on every one of these per-car per-frame calls.
	for other in _cars_cache:
		# The cache is refreshed after each fleet pass, but a map-edit rebuild
		# can leave the previous cars in it until that pass: test validity
		# before any typed cast (casting a freed instance errors out).
		if not is_instance_valid(other):
			continue
		if not (other is Node2D) or other == car:
			continue
		if bool((other as Node).get("claimed")):
			continue
		if float((other as Node).get("_derailed_t")) > 0.0:
			continue
		var op: Vector2 = (other as Node2D).global_position
		var other_gd := op.distance_to(jp)
		if other_gd <= half + 120.0:
			# A car physically inside our box always has right-of-way,
			# even when its own "next junction" pointer has moved on.
			if int(other.get("_route_idx")) == my_route:
				continue
			var oh_box: Vector2 = Vector2.RIGHT.rotated((other as Node2D).rotation)
			if absf(my_heading.dot(oh_box)) > 0.85:
				continue
			var room_box := best_dist - stop_dist
			if room_box <= 0.0:
				return 0.0
			limit = minf(limit, sqrt(2.0 * CarScript.BRAKE_DECEL * room_box))
			continue
		if other_gd > half + 1500.0:
			continue # too far to matter: skip the junction lookup entirely
		var oi := _car_junction_info(other as Node2D)
		if oi.is_empty():
			continue
		var ojp: Vector2 = oi["pos"]
		var same_box := int(oi["junc"]) == best_j \
			or jp.distance_to(ojp) <= half + float(oi["half"]) + 500.0
		if not same_box:
			continue
		if int(oi["route"]) == my_route:
			continue # same street: opposite lanes pass, followers gap-keep
		var oh: Vector2 = oi["heading"]
		if absf(my_heading.dot(oh)) > 0.85:
			continue # near-parallel paths at this box: no crossing conflict
		var o_inside := other_gd <= half + 100.0
		var i_have := false
		if o_inside:
			i_have = false
		elif absf(my_gd - other_gd) > 50.0:
			i_have = my_gd < other_gd
		else:
			i_have = _car_priority(car, other as Node2D)
		if i_have:
			continue
		var room := best_dist - stop_dist
		if room <= 0.0:
			return 0.0
		limit = minf(limit, sqrt(2.0 * CarScript.BRAKE_DECEL * room))
	var plan: Dictionary = car.get("_turn_plan")
	if can_plan and not plan.is_empty() \
			and int(plan.get("junc", -1)) == best_j \
			and String(plan.get("cat", "straight")) != "straight":
		# Planned turn: brake on a constant-decel curve (anchored so the car
		# arrives at the entry already doing turn_speed) instead of arriving
		# at cruise and pivoting.
		var entry_dist := half + turn_entry_pad
		if plan.has("entry"):
			entry_dist = float(plan["entry"])
		var room := maxf(best_dist - entry_dist, 0.0)
		var cap := sqrt(turn_speed * turn_speed \
			+ 2.0 * CarScript.BRAKE_DECEL * room)
		limit = minf(limit, cap)
	if best_dist < stop_dist + 600.0:
		# Ease off approaching any box, even with right-of-way: gives
		# crossing cars time to clear instead of a full-speed T-bone.
		limit = minf(limit, 2250.0)
	return limit
func _pedestrian_manager() -> Node:
	if _peds != null and is_instance_valid(_peds):
		return _peds
	var root := get_parent()
	if root != null:
		_peds = root.get_node_or_null("Pedestrians")
	return _peds


## Speed cap for a walker waiting at / walking through a crossing on this
## car's road. pedestrians.gd hands over the fixed curb-to-curb segment (see
## crossing_walkers), so the stop distance is measured to the crossing line
## and the car brakes behind the zebra instead of reacting to the moving body
## a moment before it would drive through it.
##
## The drawing road guard: the walker carries its route tangent, so only a
## car travelling roughly along that road brakes (a car on the cross street,
## or clipping an oblique junction's zebra, is ignored). The ray/segment test
## then measures to the actual crossing line, so the car brakes behind the
## zebra instead of reacting to the moving body a moment before it would
## drive through it.
func crosswalk_speed_limit(car: Node2D) -> float:
	var peds := _pedestrian_manager()
	if peds == null or not peds.has_method("crossing_walkers"):
		return INF
	var walkers: Array = peds.call("crossing_walkers")
	if walkers.is_empty():
		return INF
	var fwd := Vector2.RIGHT.rotated(car.rotation)
	if fwd.length_squared() < 0.5:
		return INF
	fwd = fwd.normalized()
	var origin := car.global_position
	var nose := float(CarScript.TARGET_LENGTH) * 0.5
	if car.has_method("hitbox_half"):
		nose = float((car.call("hitbox_half") as Vector2).x)
	var stop_clear := nose + PED_STOP_MARGIN
	var limit := INF
	for entry in walkers:
		var e: Dictionary = entry
		# Only the road this car is travelling on: a walker crossing the
		# cross street has a perpendicular route tangent and must not stop
		# this car (important at oblique junctions, where the ray/segment
		# test alone could clip that zebra).
		var tan: Vector2 = e.get("tan", Vector2.ZERO)
		if tan.length_squared() > 0.5 \
				and absf(fwd.dot(tan.normalized())) < PED_ROAD_ALIGN:
			continue
		var t := _ray_segment_t(origin, fwd, e["a"], e["b"])
		if t < 0.0 or t > PED_YIELD_REACH:
			continue
		var room := t - stop_clear
		if room <= 0.0:
			return 0.0
		limit = minf(limit, sqrt(2.0 * CarScript.BRAKE_DECEL * room))
	return limit


## True when a walker in the crossing feed is within `reach` of `pos`. A
## turning car (car.gd _turn_physics) uses this because walkers have no
## physics body, so test_move cannot see them on the Bezier arc.
func pedestrian_crossing_near(pos: Vector2, reach: float) -> bool:
	var peds := _pedestrian_manager()
	if peds == null or not peds.has_method("crossing_walkers"):
		return false
	var walkers: Array = peds.call("crossing_walkers")
	if walkers.is_empty():
		return false
	var r2 := reach * reach
	for entry in walkers:
		var p: Vector2 = (entry as Dictionary).get("pos", Vector2.ZERO)
		if p.distance_squared_to(pos) <= r2:
			return true
	return false


## Ray (origin + t*dir) against segment a-b: returns the forward distance t,
## or -1 when the ray misses the segment. Plain line algebra (no allocations),
## called by every car against the (usually empty) crossing feed.
func _ray_segment_t(origin: Vector2, dir: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var den := dir.cross(ab)
	if absf(den) < 1.0e-5:
		return -1.0
	var ao := a - origin
	var t := ao.cross(ab) / den
	var u := ao.cross(dir) / den
	if t < 0.0 or u < 0.0 or u > 1.0:
		return -1.0
	return t


## Road split into pieces end-to-end: continue onto the matching piece
## instead of wrapping/U-turning at the seam. This keeps one-way scenic
## loops flowing in a single direction and imported OSM blocks flowing.
func _build_route_links() -> void:
	_route_links.clear()
	var entries: Array = []
	for ri in range(_routes.size()):
		var r: Dictionary = _routes[ri]
		var pts: PackedVector2Array = r["pts"]
		if pts.size() < 2:
			continue
		var total := float(r["len"])
		for e in [0, 1]:
			if not _entry_allowed(r, e):
				continue
			var entry_travel: Vector2
			var ep: Vector2
			var es: float
			var edir: int
			if e == 0:
				ep = pts[0]
				entry_travel = (pts[1] - pts[0]).normalized()
				es = 0.0
				edir = 1
			else:
				ep = pts[pts.size() - 1]
				entry_travel = (pts[pts.size() - 2] - pts[pts.size() - 1]).normalized()
				es = total
				edir = -1
			entries.append({"ri": ri, "end": e, "p": ep,
				"travel": entry_travel, "s": es, "dir": edir})
	for ri in range(_routes.size()):
		var r: Dictionary = _routes[ri]
		var pts: PackedVector2Array = r["pts"]
		if pts.size() < 2:
			continue
		var total := float(r["len"])
		for e in [0, 1]:
			if not _exit_allowed(r, e):
				continue
			var exit_p: Vector2
			var exit_travel: Vector2
			if e == 0:
				exit_p = pts[0]
				exit_travel = (pts[0] - pts[1]).normalized()
			else:
				exit_p = pts[pts.size() - 1]
				exit_travel = (pts[pts.size() - 1] - pts[pts.size() - 2]).normalized()
			var best: Dictionary = {}
			var best_score := INF
			for ent in entries:
				var ed: Dictionary = ent
				if int(ed["ri"]) == ri and int(ed["end"]) == e:
					continue
				var ep2: Vector2 = ed["p"]
				var d: float = exit_p.distance_to(ep2)
				if d > 600.0:
					continue
				var et: Vector2 = ed["travel"]
				var dot := exit_travel.dot(et)
				if dot < 0.55:
					continue
				var score := d + (1.0 - dot) * 3000.0
				if score < best_score:
					best_score = score
					var nr: Dictionary = _routes[int(ed["ri"])]
					best = {"route": int(ed["ri"]), "s": float(ed["s"]),
						"dir": int(ed["dir"]), "oneway": bool(nr.get("oneway", false)),
						"oneway_dir": int(nr.get("oneway_dir", 1))}
			if not best.is_empty():
				_route_links[Vector2i(ri, e)] = best


func _entry_allowed(r: Dictionary, end: int) -> bool:
	if not bool(r.get("oneway", false)):
		return true
	return int(r.get("oneway_dir", 1)) == (1 if end == 0 else -1)


func _exit_allowed(r: Dictionary, end: int) -> bool:
	if not bool(r.get("oneway", false)):
		return true
	return int(r.get("oneway_dir", 1)) == (1 if end == 1 else -1)


func get_route_link(road_idx: int, end: int) -> Dictionary:
	if road_idx < 0:
		return {}
	return _route_links.get(Vector2i(road_idx, end), {})


func follow_route_link(car: Node2D, link: Dictionary) -> void:
	var ri := int(link.get("route", -1))
	if ri < 0 or ri >= _routes.size():
		return
	_switch_route_continuous(car, ri, int(link.get("dir", 1)))


func _route_tangent_at(nr: Dictionary, s: float) -> Vector2:
	# Tangent of the exact segment _pos_on_route / car._pose_at pick for s.
	# Using _project_on_route's tangent instead could disagree when s lands
	# on a segment boundary, which reflected/rotated the lateral offset and
	# left a small residual pop on the turn frame.
	var pts: PackedVector2Array = nr["pts"]
	var road_len := float(nr["len"])
	var sc := clampf(s, 0.0, maxf(road_len - 0.001, 0.0))
	var acc := 0.0
	for i in range(1, pts.size()):
		var seg := pts[i - 1].distance_to(pts[i])
		if acc + seg >= sc:
			var d := pts[i] - pts[i - 1]
			return d.normalized() if d.length() > 0.5 else Vector2.RIGHT
		acc += seg
	var dt := pts[pts.size() - 1] - pts[pts.size() - 2]
	return dt.normalized() if dt.length() > 0.5 else Vector2.RIGHT


## Switch a car onto another route without moving it: the nearest point on
## the new centre-line becomes its arc position and the perpendicular gap
## becomes a temporary lane offset. switch_route then sweeps that offset
## to the legal lane centre. Used for split-road seams / route links (a
## near-collinear continuation); real junction turns use the slow Bezier
## arc in execute_turn instead of this fast sweep.
func _switch_route_continuous(car: Node2D, road_idx: int,
		dir_sign: int) -> void:
	var nr: Dictionary = _routes[road_idx]
	var road_len := float(nr["len"])
	var car_pos: Vector2 = (car as Node2D).global_position
	var proj := _project_on_route(nr, car_pos)
	var ns := clampf(float(proj["s"]), 0.0, maxf(road_len - 1.0, 0.0))
	var center := _pos_on_route(nr["pts"], road_len, ns, 0.0)
	var tt := _route_tangent_at(nr, ns)
	# _pose_at applies _lane_offset along the *raw* route-frame right axis
	# (-tangent.y, tangent.x); only the legal sign depends on dir_sign
	# (forward traffic is positive, reverse traffic negative). Measuring
	# the gap along the travel-flipped axis reflected it across the
	# centre-line and doubled the jump (off applied the wrong way).
	var right_new := Vector2(-tt.y, tt.x)
	var lim := float(nr["width"]) * 0.5 + participate_pad
	var off := clampf((car_pos - center).dot(right_new), -lim, lim)
	var oneway := bool(nr.get("oneway", false))
	var target := _nearest_lane_offset(float(nr["width"]),
		int(nr["lanes"]), dir_sign, oneway, off,
		float(nr.get("parking", 0.0)), String(nr.get("divider", "none")))
	car.call("switch_route", nr["pts"], road_idx, ns, dir_sign, off,
		oneway, int(nr.get("oneway_dir", 1)), target)


func _route_allows_dir(road_idx: int, dir_sign: int) -> bool:
	if road_idx < 0 or road_idx >= _routes.size():
		return false
	var r: Dictionary = _routes[road_idx]
	if not bool(r.get("oneway", false)):
		return true
	return int(dir_sign) == int(r.get("oneway_dir", 1))
## True when driving straight through `junc_idx` keeps the car on its own
## road: the road's asphalt runs on past the junction box in the car's travel
## direction, or a route link carries it onto the next split-road piece. A
## junction stamped at (or past) the road's own tip in the direction of travel
## fails this: going straight would leave the road and hit the end-of-road
## wrap/U-turn, so the dead-end rule in _roll_turn forces a turn instead.
func _straight_continues(car: Node2D, junc_idx: int) -> bool:
	if junc_idx < 0 or junc_idx >= _junctions_global.size():
		return true
	var car_road := int(car.get("_route_idx"))
	if car_road < 0 or car_road >= _routes.size():
		return true
	var car_dir := int(car.get("_dir"))
	var car_s := float(car.get("_s"))
	# Split-road seam: the next piece continues straight even past this tip.
	var end := 1 if car_dir > 0 else 0
	if _route_links.has(Vector2i(car_road, end)):
		return true
	var J: Dictionary = _junctions_global[junc_idx]
	var total := float((_routes[car_road] as Dictionary)["len"])
	# Junction's arc position on this road ahead of the car (closest one wins
	# when a road touches the same box twice).
	var js := INF
	if car_dir > 0:
		for e in (J["exits"] as Array):
			var ed: Dictionary = e
			if int(ed["road"]) != car_road:
				continue
			var es := float(ed["s"])
			if es >= car_s - 40.0 and es < js:
				js = es
	else:
		js = -INF
		for e in (J["exits"] as Array):
			var ed2: Dictionary = e
			if int(ed2["road"]) != car_road:
				continue
			var es2 := float(ed2["s"])
			if es2 <= car_s + 40.0 and es2 > js:
				js = es2
	# No entry for this road (should not happen: the junction was found from
	# it): stay conservative and allow straight.
	if (car_dir > 0 and js == INF) or (car_dir < 0 and js == -INF):
		return true
	var remaining := total - js if car_dir > 0 else js
	return remaining > float(J.get("half", 0.0)) + 200.0


## Roll the random left / right / straight choice at a junction without
## touching the car's rails. Stored on the car as `_turn_plan` so the speed
## cap can brake for it and car.gd can execute it at the entry.
func _roll_turn(car: Node2D, junc_idx: int) -> Dictionary:
	var straight := {"junc": junc_idx, "cat": "straight", "road": -1, "dir": 1}
	if junc_idx < 0 or junc_idx >= _junctions_global.size():
		return straight
	var J: Dictionary = _junctions_global[junc_idx]
	if bool(J.get("continuation", false)):
		# Split-road bend, not a crossing: route links carry the car on.
		return straight
	var cur := (car as Node2D).rotation # travel heading (car faces +X)
	var car_road := int(car.get("_route_idx"))
	var left: Array = []
	var right: Array = []
	for e in (J["exits"] as Array):
		var ed: Dictionary = e
		if int(ed["road"]) == car_road:
			continue # straight = stay on the current road
		var t: Vector2 = ed["tangent"]
		for ds in [1, -1]:
			if not _route_allows_dir(int(ed["road"]), int(ds)):
				continue # one-way target: cannot enter against its flow
			var rel := wrapf((t * float(ds)).angle() - cur, -PI, PI)
			if rel >= 0.45 and rel <= 2.6:
				right.append({"road": int(ed["road"]), "dir": ds})
			elif rel <= -0.45 and rel >= -2.6:
				left.append({"road": int(ed["road"]), "dir": ds})
	var roll := _rng.randf()
	var cat := "straight"
	# Dead-end rule: staying straight past a junction that sits at (or past)
	# this road's end would leave the asphalt (wrap/U-turn at the tip), so a
	# car that *can* turn must turn. Straight stays valid when the road runs
	# on past the box, or when a route link carries it onto the next piece
	# (split-road seams), or when no turn exists (cul-de-sac: the end-of-road
	# wrap/U-turn below is the honest fallback).
	if not _straight_continues(car, junc_idx):
		if left.is_empty() and right.is_empty():
			return straight
		cat = "left" if right.is_empty() \
			else ("right" if left.is_empty() \
				else ("left" if _rng.randf() < 0.5 else "right"))
	elif roll < turn_left and not left.is_empty():
		cat = "left"
	elif roll < turn_left + (1.0 - turn_straight - turn_left) \
			and not right.is_empty():
		cat = "right"
	if cat == "straight":
		return straight
	var pool: Array = left if cat == "left" else right
	var pick: Dictionary = pool[_rng.randi_range(0, pool.size() - 1)]
	var target_road := int(pick["road"])
	# Entry lead belongs to the *crossing* road: the old road's median gap and
	# box edge are set by the target road's width, not the wider of the two.
	# Using the max width started turns outside the gap on wide avenues.
	var target_half := 0.0
	if target_road >= 0 and target_road < _routes.size():
		target_half = float((_routes[target_road] as Dictionary)["width"]) * 0.5
	return {"junc": junc_idx, "cat": cat, "road": target_road,
		"dir": int(pick["dir"]), "entry": target_half + turn_entry_pad}


func _ensure_turn_plan(car: Node2D, info: Dictionary) -> void:
	# Called from junction_speed_limit every AI frame. Roll exactly once per
	# junction (not every frame) and keep the result until executed or the
	# next junction takes over.
	if info.is_empty():
		# Do not replace an already-empty plan: that allocated a Dictionary per
		# car per frame for every car driving between junctions.
		if not (car.get("_turn_plan") as Dictionary).is_empty():
			car.set("_turn_plan", {})
		return
	var junc := int(info["junc"])
	var plan: Dictionary = car.get("_turn_plan")
	if not plan.is_empty() and int(plan.get("junc", -1)) == junc:
		return
	if float(info["dist"]) > turn_plan_dist:
		car.set("_turn_plan", {})
		return
	car.set("_turn_plan", _roll_turn(car, junc))


## Public wrapper used by car.gd to find the junction it is approaching.
func next_junction_info(car: Node2D) -> Dictionary:
	return _car_junction_info(car)


## Execute the stored plan (or roll one now if the car never got a planning
## pass). A turn installs a Bezier arc on the car; straight just cooldowns.
func execute_turn(car: Node2D, junc_idx: int) -> void:
	var plan: Dictionary = car.get("_turn_plan")
	car.set("_turn_plan", {})
	if plan.is_empty() or int(plan.get("junc", -1)) != junc_idx:
		plan = _roll_turn(car, junc_idx)
	if String(plan.get("cat", "straight")) == "straight" \
			and junc_idx >= 0 and junc_idx < _junctions_global.size() \
			and not _straight_continues(car, junc_idx):
		# Stale straight plan at a dead end (rolled before the rule or from
		# an older save): re-roll so the forced turn gets a chance.
		plan = _roll_turn(car, junc_idx)
	if junc_idx < 0 or junc_idx >= _junctions_global.size() \
			or String(plan.get("cat", "straight")) == "straight":
		car.call("set_turn_cooldown", turn_cooldown)
		return
	var road := int(plan.get("road", -1))
	var ds := int(plan.get("dir", 1))
	if not _route_allows_dir(road, ds):
		car.call("set_turn_cooldown", turn_cooldown)
		return
	var jd: Dictionary = _junctions_global[junc_idx]
	var jp: Vector2 = jd["pos"]
	var half := float(jd["half"])
	var nr: Dictionary = _routes[road]
	var total := float(nr["len"])
	var proj := _project_on_route(nr, jp)
	# Exit lead belongs to the *old* road: its width sets how far the junction
	# asphalt extends along the new road. Using jd["half"] (the wider of the
	# two) overshot the box when turning from a wide avenue onto a narrow
	# street and could hand the car back to rails far inside the new block.
	var old_half := half
	var old_road := int(car.get("_route_idx"))
	if old_road >= 0 and old_road < _routes.size():
		old_half = float((_routes[old_road] as Dictionary)["width"]) * 0.5
	var exit_s := clampf(float(proj["s"]) + float(ds) * (old_half + turn_exit_pad),
		0.0, maxf(total - 1.0, 0.0))
	var center := _pos_on_route(nr["pts"], total, exit_s, 0.0)
	var tt := _route_tangent_at(nr, exit_s)
	var right_new := Vector2(-tt.y, tt.x)
	var oneway := bool(nr.get("oneway", false))
	var lane := _nearest_lane_offset(float(nr["width"]), int(nr["lanes"]),
		ds, oneway, 0.0, float(nr.get("parking", 0.0)),
		String(nr.get("divider", "none")))
	var exit_pos: Vector2 = center + right_new * lane
	var exit_dir: Vector2 = (tt * float(ds)).normalized()
	car.call("begin_turn_arc", nr["pts"], road, exit_s, ds, lane, oneway,
		int(nr.get("oneway_dir", 1)), exit_pos, exit_dir, turn_speed,
		turn_block_timeout)
