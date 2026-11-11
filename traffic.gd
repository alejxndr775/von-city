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
## decide_turn). Junction exits are derived from city.get_junctions, so
## cars follow the edited street graph instead of single-road ping-pong.

const CarScript := preload("res://car.gd")
const CityLayout := preload("res://city.gd")

@export var max_cars := 28
@export var meters_per_car := 12000.0
@export var max_per_road := 6
@export var speed_min := 1530.0
@export var speed_max := 2970.0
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
@export var turn_window := 120.0 # trigger a decision when a junction is this far behind
@export var turn_cooldown := 1200.0 # px travelled after a decision before the next one

const TINTS: Array = [
	Color(1.0, 1.0, 1.0), # stock white: car.svg as authored
	Color(1.0, 0.62, 0.62), # red
	Color(0.62, 0.8, 1.0), # blue
	Color(1.0, 1.0, 0.62), # taxi yellow
	Color(0.7, 0.72, 0.78), # silver
	Color(0.55, 0.55, 0.6), # dark gray
]

var _city: Node2D = null
var _city3d: Node3D = null
var _player: Node2D = null
var _rng := RandomNumberGenerator.new()
var _built_for := -1
var _maint_t := 0.0
# Cached routes from the last rebuild: [{pts, cum, width, lanes, len}].
# Cars hold their own copies, so this is only used for (re)placement.
var _routes: Array = []
# Junction graph: _junctions_global = [{pos, exits: [{road, s, tangent}]}],
# _road_junctions[ri] = sorted [{s, junc}] decision points along road ri.
var _junctions_global: Array = []
var _road_junctions: Array = []


func _ready() -> void:
	_rng.randomize()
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
			"lanes": int(pd.get("lanes", 2)), "len": road_len})
	if _routes.is_empty():
		return
	_build_junctions()
	_top_up()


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
		int(spot["dir"]), float(spot["offset"]), _random_tint())
	return true


func _place_existing(car: Node2D) -> bool:
	# Relocate a far car back into the ring (car is out of view already).
	var spot := _sample_ring_spot()
	if spot.is_empty():
		return false
	car.call("configure", _city3d, spot["pts"], int(spot["ri"]),
		float(spot["s"]), _rng.randf_range(speed_min, speed_max),
		int(spot["dir"]), float(spot["offset"]), _random_tint())
	return true


func _random_tint() -> Color:
	return TINTS[_rng.randi_range(0, TINTS.size() - 1)]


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
		var dir_sign := 1 if _rng.randf() < 0.5 else -1
		var offset := _pick_lane_offset(float(r["width"]), int(r["lanes"]), dir_sign)
		var pos := _pos_on_route(pts, road_len, s, offset)
		var d := pos.distance_to(p.global_position)
		if d < inner or d > outer:
			continue
		if is_in_view(pos):
			continue # belt and suspenders: rect check vs. radial ring
		if _violates_gap(pos):
			continue
		return {"pts": pts, "ri": ri, "s": s, "dir": dir_sign,
			"offset": offset}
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
			var dir_sign := 1 if _rng.randf() < 0.5 else -1
			var offset := _pick_lane_offset(float(r["width"]), int(r["lanes"]), dir_sign)
			var car: Node2D = CarScript.create(self)
			car.call("configure", _city3d, pts, ri, s,
				_rng.randf_range(speed_min, speed_max), dir_sign, offset,
				_random_tint())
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
	var sc := clampf(s, 0.0, maxf(road_len - 0.001, 0.0))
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


func _pick_lane_offset(width: float, lanes: int, dir_sign: int) -> float:
	# Keep the body inside the asphalt with a small curb margin.
	# 175 = 140 * 1.25 so the bigger body keeps the same curb clearance.
	var half := width * 0.5 - 175.0
	if half < 75.0:
		return 0.0
	if lanes <= 1:
		return 0.0
	var lane_w := width / float(maxi(lanes, 1))
	var centers: Array = []
	for i in range(lanes):
		centers.append(-width * 0.5 + (float(i) + 0.5) * lane_w)
	var side: Array = []
	for c in centers:
		if dir_sign > 0 and float(c) > 1.0:
			side.append(float(c))
		elif dir_sign < 0 and float(c) < -1.0:
			side.append(float(c))
	if side.is_empty():
		# Odd lane count: the middle lane (c == 0) serves both ways.
		return 0.0
	var pick: float = side[_rng.randi_range(0, side.size() - 1)]
	return clampf(pick, -half, half)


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
	var search_polys: Array = _city.call("get_road_polylines", junction_step)
	var hits: Array = _city.call("get_junctions_for", search_polys)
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
		_junctions_global.append({"pos": jp, "exits": exits})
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


func decide_turn(car: Node2D, junc_idx: int) -> void:
	# Random left / right / straight at junction junc_idx for car.
	# Straight (default) keeps the current road; a turn switches the car
	# onto the crossing road in the matching direction with a continuous
	# lane offset where possible (zero lateral snap), else the nearest
	# legal lane. Stale triggers (car already past) just set a cooldown.
	var car_pos := (car as Node2D).global_position
	if junc_idx < 0 or junc_idx >= _junctions_global.size():
		car.call("set_turn_cooldown", 300.0)
		return
	var J: Dictionary = _junctions_global[junc_idx]
	var jp: Vector2 = J["pos"]
	if car_pos.distance_to(jp) > 1500.0:
		car.call("set_turn_cooldown", 300.0)
		return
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
			var rel := wrapf((t * float(ds)).angle() - cur, -PI, PI)
			if rel >= 0.45 and rel <= 2.6:
				right.append({"road": int(ed["road"]),
					"s": float(ed["s"]), "dir": ds})
			elif rel <= -0.45 and rel >= -2.6:
				left.append({"road": int(ed["road"]),
					"s": float(ed["s"]), "dir": ds})
	var roll := _rng.randf()
	var cat := "straight"
	if roll < turn_left and not left.is_empty():
		cat = "left"
	elif roll < turn_left + (1.0 - turn_straight - turn_left) \
			and not right.is_empty():
		cat = "right"
	if cat == "straight":
		car.call("set_turn_cooldown", turn_cooldown)
		return
	var pool: Array = left if cat == "left" else right
	var pick: Dictionary = pool[_rng.randi_range(0, pool.size() - 1)]
	_turn_onto(car, int(pick["road"]), float(pick["s"]), int(pick["dir"]))


func _turn_onto(car: Node2D, road_idx: int, s: float,
		dir_sign: int) -> void:
	# Switch car onto road_idx at s heading dir_sign, preserving the
	# physical side of the street when it stays a legal lane (no snap),
	# else snapping to the nearest legal lane center.
	var nr: Dictionary = _routes[road_idx]
	var road_len := float(nr["len"])
	var ns := clampf(s, 0.0, maxf(road_len - 1.0, 0.0))
	var center := _pos_on_route(nr["pts"], road_len, ns, 0.0)
	var proj := _project_on_route(nr, (car as Node2D).global_position)
	var tt: Vector2 = proj["tangent"]
	var travel := (tt * float(dir_sign)).normalized()
	var right_new := Vector2(-travel.y, travel.x)
	var off := ((car as Node2D).global_position - center).dot(right_new)
	var half := float(nr["width"]) * 0.5 - 175.0
	var legal := half >= 75.0 and (
		(dir_sign > 0 and off > 1.0) or (dir_sign < 0 and off < -1.0))
	var new_off := 0.0
	if legal:
		new_off = clampf(off, -half, half)
	else:
		new_off = _pick_lane_offset(float(nr["width"]),
			int(nr["lanes"]), dir_sign)
	car.call("switch_route", nr["pts"], road_idx, ns, dir_sign, new_off)
