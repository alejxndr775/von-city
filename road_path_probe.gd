extends SceneTree
## Headless probe for the pause-map road A* (road_path.gd).
##
## Loads one map, builds the street graph, then routes between random road
## points plus a block / coast / water waypoint. Prints graph size, plan time
## and the street/off-road split, and warns if the planned polyline leaves the
## sampled road corridors — so regressions in junction linking or the
## reachable-goal snap show up without launching the game.
##
## Run: Godot --headless --path . --script res://road_path_probe.gd
##      [-- res://detroit_downtown.json]

const CityScript := preload("res://city.gd")
const RoadPath := preload("res://road_path.gd")

var _city: Node2D


func _initialize() -> void:
	_city = CityScript.new()
	_city.set("autoload_default", false)
	root.add_child(_city)
	var map_path := "res://large_city.json"
	var uargs := OS.get_cmdline_user_args()
	if uargs.size() > 0:
		map_path = String(uargs[0])
	_city.call("load_map", map_path)
	_city.set("map_ready", true)
	print("map_ready=", _city.call("is_map_ready"))
	# Pay the shared road-frame cost first: in the real game City3D has already
	# built and cached it before the pause menu exists.
	var ft0 := Time.get_ticks_msec()
	_city.call("get_road_frame")
	print("road frame %d ms" % (Time.get_ticks_msec() - ft0))

	var t0 := Time.get_ticks_msec()
	var path = RoadPath.new()
	path.bind(_city)
	path.ensure_ready()
	print("graph build %d ms nodes=%d edges=%d comps=%d roads=%d" % [
		Time.get_ticks_msec() - t0, (path.get("_nodes") as PackedVector2Array).size(),
		_count_edges(path), int(path.get("_component_count")),
		(path.get("_polys") as Array).size()])
	var road_ids: Array = path.get("_road_ids")
	var polys: Array = _city.call("get_road_polylines", 60.0)

	# Route between random points sampled from actual road centerlines.
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	var ok_count := 0
	var fail_count := 0
	var worst_ms := 0
	for i in range(24):
		var ra := rng.randi_range(0, road_ids.size() - 1)
		var rb := rng.randi_range(0, road_ids.size() - 1)
		var pa: PackedVector2Array = (polys[ra] as Dictionary)["pts"]
		var pb: PackedVector2Array = (polys[rb] as Dictionary)["pts"]
		var from: Vector2 = pa[rng.randi_range(0, pa.size() - 1)]
		var to: Vector2 = pb[rng.randi_range(0, pb.size() - 1)]
		# Offset the goal into the block so the nearest-street snap is tested.
		to += Vector2(rng.randf_range(-900.0, 900.0), rng.randf_range(-900.0, 900.0))
		var q0 := Time.get_ticks_msec()
		var route: Dictionary = path.compute_route(from, to)
		var ms := Time.get_ticks_msec() - q0
		worst_ms = maxi(worst_ms, ms)
		if not bool(route.get("ok", false)):
			fail_count += 1
			print("  FAIL from %s to %s reason=%s" % [from, to, route.get("reason", "?")])
			continue
		ok_count += 1
		var pts: PackedVector2Array = route["path"]
		if i < 6:
			print("  route %s -> %s : %d pts road=%.0f total=%.0f goal_off=%.0f start_road=%d goal_road=%d %dms" % [
				_from(from), _from(to), pts.size(), float(route["road_length"]),
				float(route["length"]), float(route["goal_offroad"]),
				int(route["start_road"]), int(route["goal_road"]), ms])
		if pts.size() < 2:
			print("  EMPTY PATH!")
		if float(route["length"]) < from.distance_to(to) - 1.0:
			print("  WARN route shorter than straight line!")
		# Every drawn point should sit inside some road corridor (a route point
		# off the sampled centerline means a bad graph edge/attachment).
		var off_count := 0
		for p in pts:
			if int(_city.call("road_at", p)) < 0:
				off_count += 1
		if off_count > 0:
			print("  WARN %d/%d path points outside every road corridor" % [
				off_count, pts.size()])
	print("routes ok=%d fail=%d worst_query=%dms" % [ok_count, fail_count, worst_ms])

	# Specific cases: center of a block, across the island, and water.
	for label in ["plaza", "block", "coast", "water"]:
		var from2 := Vector2.ZERO
		var to2 := Vector2.ZERO
		match label:
			"plaza":
				to2 = Vector2(0, 0)
			"block":
				to2 = Vector2(6000, 6000)
			"coast":
				to2 = _city.call("closest_point_on_island", Vector2(120000, 120000))
			"water":
				to2 = Vector2(400000, 400000)
		var route2: Dictionary = path.compute_route(from2, to2)
		print("%s ok=%s road=%.0f total=%.0f goal_snap_dist=%.0f roads=%d/%d" % [
			label, route2.get("ok", false), float(route2.get("road_length", 0.0)),
			float(route2.get("length", 0.0)), float(route2.get("goal_offroad", -1.0)),
			int(route2.get("start_road", -1)), int(route2.get("goal_road", -1))])

	quit()


func _count_edges(path) -> int:
	var n := 0
	for a in path.get("_adj"):
		n += (a as Array).size()
	return n / 2


func _from(v: Vector2) -> String:
	return "(%d,%d)" % [int(v.x), int(v.y)]
