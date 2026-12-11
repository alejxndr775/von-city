class_name PedestrianInterest
extends RefCounted
## Scores nearby "points of interest" for pedestrian head look-at.
##
## One instance belongs to pedestrians.gd. Whenever a walker's current gaze
## expires it asks this helper for the most interesting thing it can see.
## Static candidates (buildings and the empty block slabs / lots that make up
## the `floors` layer) are indexed into a coarse grid once per map build, so a
## query only touches the cells within a few thousand px. The traffic fleet is
## dynamic, so it is re-scanned for the whole fleet at a fixed low rate
## (CAR_REFRESH) instead of once per walker: a pedestrian cannot notice a new
## car faster than that anyway.
##
## Candidates are ranked by kind (armed player > crashed / off-road car >
## player > moving car > building > empty space), distance, motion and how far
## they sit outside the walker's facing cone. Only the best score wins, so a
## wreck across the street beats the nearest facade. A moving car returns its
## node so the walker keeps tracking it while the glance is held (the head
## follows the real pose). The player is always a live candidate: an ordinary
## passer-by is worth a glance (a bit more than normal traffic), and a player
## holding a weapon outranks everything and is noticed even from behind.
##
## Cost: one grid query plus a short car scan and one player check per
## decision; pedestrians only re-decide a few times per second. The only City
## lookups are the off-road tests, and those run at the fleet refresh cadence
## for cars that already look abnormal (crashed, damaged, claimed or driven),
## never for ordinary rail traffic.

## Grid cell edge for the static candidates. Large enough that a query is a
## handful of cells even for the head-look reach.
const CELL := 8192.0
## Traffic re-scan period, shared by every walker.
const CAR_REFRESH := 0.4
## Look ranges. Cars are noticed a little closer than skyline-scale buildings.
const CAR_REACH := 3600.0
const STATIC_REACH := 7000.0
## The player is the one moving thing worth noticing across most of the view.
const PLAYER_REACH := 5200.0
## Permanent damage thresholds: > DENT notes a banged-up car, > WRECK reads
## as a proper wreck even if it is still rolling.
const DENT_DAMAGE := 0.15
const WRECK_DAMAGE := 0.45

## Kind weights. The ordering is the whole point: something wrong with a car
## outranks normal traffic, which outranks architecture, which outranks a
## blank lot. Distance and facing multiply these. A person is more interesting
## than traffic, and a person holding a gun outranks even a wreck: everyone
## stares at the armed stranger.
const W_CRASH := 2.0
const W_OFFROAD := 1.7
const W_PLAYER := 0.85
const W_PLAYER_ARMED := 2.9
const W_CAR := 0.55
const W_BUILDING := 0.30
const W_OPEN := 0.13

var city: Node2D = null
var traffic: Node2D = null
## The player node (player.gd). Read live each sample: gaze targets are the
## actual pose, and `my_weapon` decides the armed stare.
var player: Node2D = null

## Only abnormal cars can leave the asphalt, but a player-driven or claimed car
## is tested continuously; that City lookup walks the whole road list on a big
## map (Detroit), so re-use the last answer for ~1 s per car.
const OFFROAD_RECHECK := 1.2

var _static: Array = [] # {kind, pos, half, radius, weight, hold}
var _grid: Dictionary = {} # Vector2i -> [static index]
var _cars: Array = [] # {node, kind, base, speed}
var _car_t := 0.0
var _offroad_cache: Dictionary = {} # car instance id -> {t, off}


## Bind to the live city/traffic/player nodes and rebuild the static index.
func setup(city_ref: Node2D, traffic_ref: Node2D, player_ref: Node2D = null) -> void:
	city = city_ref
	traffic = traffic_ref
	player = player_ref
	rebuild()


## Re-index buildings and empty slabs after a map edit.
func rebuild() -> void:
	_static.clear()
	_grid.clear()
	_cars.clear()
	_offroad_cache.clear()
	_car_t = 0.0
	if city == null or not is_instance_valid(city):
		return
	if city.has_method("is_map_ready") and not bool(city.call("is_map_ready")):
		return
	if city.has_method("get_buildings"):
		for item in (city.call("get_buildings") as Array):
			_add_static("building", item as Dictionary)
	# The floor layer is the block-sized concrete slabs authored under blocks:
	# literally the "empty spaces" of the map (plazas, lots, unfilled blocks).
	if city.has_method("get_floors"):
		for item in (city.call("get_floors") as Array):
			_add_static("open", item as Dictionary)


## Manager tick: refresh the dynamic car candidates on the shared cadence.
func tick(delta: float) -> void:
	_car_t -= delta
	if _car_t > 0.0:
		return
	_car_t = CAR_REFRESH
	_refresh_cars()


# ---------------------------------------------------------------- static index

func _add_static(kind: String, d: Dictionary) -> void:
	if not d.has("pos"):
		return
	var pos: Vector2 = d["pos"]
	var size: Vector2 = d.get("size", Vector2(400.0, 400.0))
	var radius := maxf(size.x, size.y) * 0.5
	var half := size * 0.5
	var weight := W_OPEN
	var hold := 2.0
	if kind == "building":
		# Taller architecture is a stronger sight than a one-storey box.
		var height := clampf(float(d.get("height", 120.0)) / 700.0, 0.0, 1.0)
		weight = W_BUILDING + height * 0.28
		hold = 2.4
	var idx := _static.size()
	_static.append({"kind": kind, "pos": pos, "half": half, "radius": radius,
		"weight": weight, "hold": hold})
	# Index every cell the footprint touches (buildings are up to 8000 px and
	# the cell is 8192, so a query cell near a wall always finds the candidate).
	var lo := _cell(pos - half)
	var hi := _cell(pos + half)
	for cx in range(lo.x, hi.x + 1):
		for cy in range(lo.y, hi.y + 1):
			var key := Vector2i(cx, cy)
			if not _grid.has(key):
				_grid[key] = []
			(_grid[key] as Array).append(idx)


# ---------------------------------------------------------------- cars

func _refresh_cars() -> void:
	_cars.clear()
	if traffic == null or not is_instance_valid(traffic) \
			or not traffic.has_method("traffic_cars"):
		return
	var live_ids := {}
	for item in (traffic.call("traffic_cars") as Array):
		# Check validity BEFORE the cast: `as` on a freed instance raises
		# "Trying to cast a freed object." A map edit rebuilds the fleet, and
		# this manager may still hand us the old nodes until its next pass.
		if not is_instance_valid(item) or (item as Node).is_queued_for_deletion():
			continue
		var car := item as Node2D
		if car == null:
			continue
		live_ids[car.get_instance_id()] = true
		var pos := car.global_position
		var vel := Vector2.ZERO
		if car.has_method("travel_velocity"):
			vel = car.call("travel_velocity") as Vector2
		var crashed := false
		if car.has_method("is_crashed"):
			crashed = bool(car.call("is_crashed"))
		var down := false
		if car.has_method("is_driver_incapacitated"):
			down = bool(car.call("is_driver_incapacitated"))
		var damage := 0.0
		if car.has_method("get_damage"):
			damage = float(car.call("get_damage"))
		var claimed := false
		var claimed_v: Variant = car.get("claimed")
		if claimed_v != null:
			claimed = bool(claimed_v)
		var driven := false
		var driver_v: Variant = car.get("driver")
		if driver_v != null:
			driven = true
		var kind := "car"
		var base := W_CAR
		if crashed or down:
			kind = "crash"
			base = W_CRASH
		elif damage > WRECK_DAMAGE:
			kind = "crash" # visibly wrecked, even though it is still driving
			base = W_CAR * 1.6
		elif damage > DENT_DAMAGE:
			base = W_CAR * 1.12 # something happened to this one once
		# Only abnormal cars can be off the asphalt at all: rail traffic is
		# always inside the ribbon. The City lookup is the expensive bit, so
		# skip it for the ordinary fleet.
		if crashed or down or claimed or driven or damage > DENT_DAMAGE:
			if _off_road_cached(car, pos):
				# A wreck that also left the asphalt is the top sight, but keep
				# the crash kind so it gets the longer stare.
				if not (crashed or down):
					kind = "offroad"
				base = maxf(base, W_OFFROAD)
		if driven:
			base = maxf(base, W_CAR * 1.7) # the player's own car is notable
		_cars.append({"node": car, "kind": kind, "base": base,
			"speed": vel.length()})
	# Drop cache entries for cars that were relocated / recycled.
	for id in _offroad_cache.keys():
		if not live_ids.has(id):
			_offroad_cache.erase(id)


func _off_road_cached(car: Node2D, pos: Vector2) -> bool:
	var id := car.get_instance_id()
	var now := Time.get_ticks_msec() * 0.001
	var entry: Dictionary = _offroad_cache.get(id, {})
	if not entry.is_empty() and now - float(entry["t"]) < OFFROAD_RECHECK:
		return bool(entry["off"])
	var off := _is_off_road(pos)
	_offroad_cache[id] = {"t": now, "off": off}
	return off


func _is_off_road(pos: Vector2) -> bool:
	if city == null or not is_instance_valid(city) or not city.has_method("road_at"):
		return false
	# road_at() accepts any point on the asphalt (incl. the outward shoulder);
	# -1 means the body centre sits on a curb, sidewalk, median or lawn.
	return int(city.call("road_at", pos)) < 0


## The 2D player node is hidden and parked on the car while driving, so it is
## not a sight of its own then (the driven car already is one).
func _player_in_car() -> bool:
	return player.has_method("is_in_car") and bool(player.call("is_in_car"))


## True while the player is holding (not just carrying) a weapon. The weapon
## kind lives on player.gd as `my_weapon` ("nothing" | "pistol" | "ak-47" |
## "dynamite"); any other value counts as armed.
func _player_armed() -> bool:
	if player == null or not is_instance_valid(player):
		return false
	var w: Variant = player.get("my_weapon")
	return w != null and String(w) != "nothing"


# ---------------------------------------------------------------- sampling

## Return the best candidate the walker can see: {pos, kind, score, hold, node}.
## `activity` is 0 when standing and 1 when walking at full speed; walkers
## prefer targets ahead of them, idle walkers are happy looking to the side.
func sample(from_pos: Vector2, face: float, max_yaw: float,
		activity: float, rng: RandomNumberGenerator) -> Dictionary:
	var best: Dictionary = {}
	var best_score := 0.0
	var idle := 1.0 - clampf(activity, 0.0, 1.0)
	# --- dynamic: traffic cars ------------------------------------------------
	for e in _cars:
		# The cached fleet can outlive a map-edit rebuild by up to one
		# CAR_REFRESH; cast only after the validity test (casting a freed
		# instance errors with "Trying to cast a freed object.").
		var node_v: Variant = e["node"]
		if not is_instance_valid(node_v):
			continue
		var node := node_v as Node2D
		if node == null:
			continue
		var pos := node.global_position
		var d := pos.distance_to(from_pos)
		if d < 1.0 or d > CAR_REACH:
			continue
		var da := absf(wrapf((pos - from_pos).angle() - face, -PI, PI))
		if da > max_yaw:
			continue
		var kind := String(e["kind"])
		var fall := 1.0 - d / CAR_REACH
		fall *= fall
		var motion := 1.0
		if kind == "car":
			# A fast car sweeping past is far more noticeable than a parked one.
			motion = lerpf(0.80, 1.55,
				clampf(float(e["speed"]) / 4400.0, 0.0, 1.0))
		var score := float(e["base"]) * motion * fall \
			* _dir_factor(da, max_yaw, idle) * rng.randf_range(0.92, 1.08)
		if score > best_score:
			best_score = score
			best = {"pos": pos, "kind": kind, "score": score,
				"hold": _hold_for(kind, rng), "node": node}
	# --- dynamic: the player --------------------------------------------------
	# Everyone notices a person nearby; a person carrying a gun is the one
	# thing a walker will turn to even when it is behind them.
	if player != null and is_instance_valid(player) and not _player_in_car():
		var ppos := player.global_position
		var d := ppos.distance_to(from_pos)
		if d >= 1.0 and d <= PLAYER_REACH:
			var armed := _player_armed()
			var da := absf(wrapf((ppos - from_pos).angle() - face, -PI, PI))
			if armed or da <= max_yaw:
				var kind := "player_armed" if armed else "player"
				var fall := 1.0 - d / PLAYER_REACH
				fall *= fall
				var base := W_PLAYER_ARMED if armed else W_PLAYER
				var score := base * fall * _dir_factor(da, max_yaw, idle) \
					* rng.randf_range(0.94, 1.06)
				if score > best_score:
					best_score = score
					best = {"pos": ppos, "kind": kind, "score": score,
						"hold": _hold_for(kind, rng), "node": player}
	# --- static: buildings and empty slabs -----------------------------------
	var seen := {}
	for key in _cells_for_rect(from_pos, STATIC_REACH):
		var bucket: Array = _grid.get(key, [])
		for idx in bucket:
			var ii := int(idx)
			if seen.has(ii):
				continue
			seen[ii] = true
			var e: Dictionary = _static[ii]
			var pos: Vector2 = e["pos"]
			var kind := String(e["kind"])
			# Buildings are big: measure and aim at the nearest wall point, not
			# the center of a footprint that may be mostly behind the walker.
			var target := pos
			if kind == "building":
				target = _closest_rect_point(pos, e["half"] as Vector2, from_pos)
			var d := target.distance_to(from_pos)
			if d < 1.0 or d > STATIC_REACH:
				continue
			var da := absf(wrapf((target - from_pos).angle() - face, -PI, PI))
			if da > max_yaw:
				continue
			var fall := 1.0 - d / STATIC_REACH
			fall *= fall
			var score := float(e["weight"]) * fall \
				* _dir_factor(da, max_yaw, idle) * rng.randf_range(0.90, 1.10)
			if score > best_score:
				best_score = score
				best = {"pos": target, "kind": kind, "score": score,
					"hold": _hold_for(kind, rng), "node": null}
	# --- fallback: open space with nothing in it ------------------------------
	# Only used when the surroundings are genuinely uninteresting, so a walker
	# on a bare stretch still gets a natural gaze instead of locking forward.
	if best.is_empty() or best_score < 0.06:
		var open := _open_target(from_pos, face, max_yaw, rng)
		if not open.is_empty():
			return open
	return best


func _dir_factor(da: float, max_yaw: float, idle: float) -> float:
	# Walking peds mostly watch where they are going; standing peds are much
	# more willing to turn toward the edge of their head range.
	var k := clampf(da / maxf(max_yaw, 0.001), 0.0, 1.0)
	if idle > 0.5:
		return lerpf(1.0, 0.82, k)
	return lerpf(1.0, 0.45, k)


func _closest_rect_point(center: Vector2, half: Vector2, p: Vector2) -> Vector2:
	return Vector2(
		clampf(p.x, center.x - half.x, center.x + half.x),
		clampf(p.y, center.y - half.y, center.y + half.y))


func _hold_for(kind: String, rng: RandomNumberGenerator) -> float:
	match kind:
		"player_armed":
			return rng.randf_range(4.0, 6.5) # keep the eyes on the gun
		"crash":
			return rng.randf_range(2.6, 4.4) # something happened: stare a while
		"offroad":
			return rng.randf_range(2.2, 3.8)
		"player":
			return rng.randf_range(1.4, 2.6)
		"car":
			return rng.randf_range(1.1, 2.0)
		"building":
			return rng.randf_range(1.8, 3.2)
		_:
			return rng.randf_range(1.4, 2.8)


func _open_target(from_pos: Vector2, face: float, max_yaw: float,
		rng: RandomNumberGenerator) -> Dictionary:
	for _i in range(5):
		var ang := face + rng.randf_range(-max_yaw * 0.85, max_yaw * 0.85)
		var dist := rng.randf_range(1000.0, 2600.0)
		var pos := from_pos + Vector2.RIGHT.rotated(ang) * dist
		if _inside_building(pos):
			continue
		return {"pos": pos, "kind": "open", "score": 0.05,
			"hold": _hold_for("open", rng), "node": null}
	return {}


func _inside_building(pos: Vector2) -> bool:
	for idx in (_grid.get(_cell(pos), []) as Array):
		var e: Dictionary = _static[int(idx)]
		if String(e["kind"]) != "building":
			continue
		# Circle approximation is enough to reject a gaze point inside a tower.
		if pos.distance_to(e["pos"] as Vector2) <= float(e["radius"]):
			return true
	return false


# ---------------------------------------------------------------- grid helpers

func _cell(p: Vector2) -> Vector2i:
	return Vector2i(int(floor(p.x / CELL)), int(floor(p.y / CELL)))


func _cells_for_rect(center: Vector2, reach: float) -> Array:
	var lo := _cell(center - Vector2(reach, reach))
	var hi := _cell(center + Vector2(reach, reach))
	var out: Array = []
	for cx in range(lo.x, hi.x + 1):
		for cy in range(lo.y, hi.y + 1):
			out.append(Vector2i(cx, cy))
	return out
