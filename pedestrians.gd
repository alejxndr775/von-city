extends Node2D
## Procedural REDNECK pedestrians.
##
## They walk the raised sidewalk strips that city_3d.gd builds around each
## road and use the auto/manual zebra crossings from City.get_road_frame()
## to get to the other side. No pathfinding, no physics bodies: each ped
## owns a (road, side, arc position) state and derives its sidewalk point
## from the same road frame the visuals use, so they stay on the mesh even
## after a map edit.
##
## Keep-right: walkers appear on both sidewalks, but each strip only carries
## traffic in its own tangent direction (side == dir_sign). Turning back is a
## crossing to the opposite strip, so a U-turn never leaves a ped walking on
## the left of its own direction. One-sided roads are the only exception and
## pace back along their single sidewalk.
##
## Route model (built once per map change, shared read-only by every ped):
##   - A route is one sidewalk-capable road. `off` is the lateral distance
##     from the centerline to the sidewalk center and `sw` the strip width,
##     matching city_3d.gd's SIDEWALK_WIDEN strips.
##   - `zebras` are the crossings that belong to this road (position, center
##     and lateral axis). Matching is by projection + tangent alignment, so
##     the crossing road's own zebras at the same junction are ignored.
##   - `blocks` are the arc ranges over which a crossing road's asphalt cuts
##     the sidewalk (the raised rows are gapped there). Walkers turn back at
##     a block edge by crossing at the curb, unless a matched zebra lets them
##     turn back sooner.
##   - `links` are the junction corners on this road where a side street
##     carries a crosswalk (the zebras owned by another road at that
##     junction). A fleeing walker uses one to cross the side street and keep
##     running instead of holding the curb (pedestrian.gd
##     _flee_cross_side_street).
##
## Spawning follows traffic.gd: peds are recycled outside the camera view
## into a ring around the player, so no pedestrian pops in on screen. The
## very first build may seed a few visible walkers so the city is not empty
## when the player starts.
##
## Spawn spots are weighted by building proximity: a sidewalk running past
## towers/apartments/corner stores draws many more walkers than a road through
## an empty superblock, park or the coastal ring. The fleet size is unchanged;
## only where those walkers (re)appear shifts, so dense districts read busy and
## outskirts stay quiet.

const PedScript := preload("res://pedestrian.gd")
const CityLayout := preload("res://city.gd")
const SIDEWALK_WIDEN := 1.25 # must match city_3d.gd
const SPOT_CELL := 4096.0 * CityLayout.MAP_SCALE # spatial bucket size for spawn spots (px)
const BLD_CELL := 4096.0 * CityLayout.MAP_SCALE # spatial bucket for building footprints (px)
## Traffic yield feed (see _refresh_crossing_feed): the curb-to-curb segment a
## walker is about to cross is static for the whole curb wait + crossing, so a
## 10 Hz cache is far inside a car's braking margin and keeps each car's scan
## over a (usually empty) array instead of every pedestrian node every frame.
const CROSSING_FEED_HZ := 10.0
## Gunshot panic (hear_gunshot). A shot is heard well past the view edge;
## a shot whose flight line passes close by a walker spooks it at any range
## inside GUN_TARGET_DIST, even if the muzzle was out of earshot. Bravery
## decides the answer: LOW and MED run from any gunfire, HIGH draws and fires
## back (pedestrian.gd retaliate) until one of them dies (it pursues an
## escaping player; see pedestrian.gd _chase_target).
const GUN_HEAR_DIST := 11000.0
const GUN_TARGET_DIST := 16000.0
const GUN_TARGET_RADIUS := 420.0
## Armed retaliation is HIGH-bravery only. The cap is a fairness limit: a whole
## crowd of high-bravery walkers should not delete the player at once.
const GUN_RETALIATE_MAX := 4
const GUN_RETALIATE_DIST := 7000.0
## Dynamite blast panic (hear_explosion). The damage radius is only ~1100 px,
## but the boom carries: walkers well outside the crater still bolt from the
## blast position instead of strolling past it.
const EXP_HEAR_DIST := 12000.0
## On-foot player footprint for car_block_at (half-extents, px). The player
## capsule is ~15 px, but walkers keep a body radius (~50 px) plus slack, so a
## 70 px square reads as a person to the oriented-box test without needing a
## full car-sized sidestep.
const PLAYER_BLOCK_HALF := Vector2(70.0, 70.0)

@export var max_peds := 30
@export var min_peds := 10
@export var pixels_per_ped := 250000.0
@export var spawn_inner_pad := 250.0
@export var spawn_outer_band := 2600.0
@export var despawn_extra := 7000.0
@export var min_ped_gap := 900.0
@export var maintain_interval := 0.5
@export var spot_step := 600.0
@export var initial_visible_radius := 9000.0
## Building-proximity spawn weighting. A spot touching a building wall draws
## building_density_max relative picks; at building_density_reach px or farther
## it falls to building_density_min. The 0.2..4.0 default makes sidewalks beside
## buildings ~20x more likely per spot than empty blocks/coast/park.
@export var building_density_reach := 3000.0
@export var building_density_max := 4.0
@export var building_density_min := 0.2
## Carjack driver bail-out: farthest door-to-sidewalk gap that still issues a
## fleeing walker (a roadside door is normally within a few hundred px of a
## spawn spot; bridges/off-road have none nearby and skip the escapee).
@export var escapee_max_dist := 2500.0

var _city: Node2D = null
var _city3d: Node3D = null
var _player: Node2D = null
var _traffic: Node2D = null
## Shared head-look interest scorer (see pedestrian_interest.gd): one static
## index of buildings/empty slabs plus a fleet-wide car refresh, queried by
## each walker only when its gaze expires.
var _interest: PedestrianInterest = null
var _rng := RandomNumberGenerator.new()
var _built_for := -1
var _maint_t := 0.0
var _ever_built := false
var _serial := 0
var _routes: Array = []
var _spots: Array = []
var _spot_grid: Dictionary = {}
## Cumulative spawn weights for the flat _spots array, used when there is no
## player node yet (the very first seed). Rebuilt with the spots.
var _spot_cum := PackedFloat32Array()
var _spot_weight_total := 0.0
## Building footprint AABBs + their coarse spatial buckets, rebuilt with the
## routes. Only spawn weighting reads these (not collision or head look).
var _bld_rects: Array = []
var _bld_grid: Dictionary = {}
## Walkers waiting at / walking a crossing, with the segment they use. Read by
## traffic.gd (crosswalk_speed_limit) so cars stop at the zebra instead of
## driving through the walker.
var _crossing_feed: Array = []
var _crossing_feed_t := 0.0
## Fast cars in the fleet, refreshed with the crossing feed. Pedestrians read
## this in pedestrian.gd._scan_traffic to decide whether a car is about to hit
## them. Entries are {node, vel, half}; positions are read live from the node.
var _danger_feed: Array = []
## Drawn-weapon threats for pedestrian.gd._scan_weapon_scare, refreshed with
## the crossing/danger feed. Entries are {node, pos, dir}: the on-foot player
## while my_weapon != "nothing" (guns + dynamite, never fists) plus every
## hostile NPC with its pistol out. Positions/directions are snapshots; each
## walker re-reads nothing live here, it only raycasts for walls.
var _armed_feed: Array = []
## Static parked-car obstacles + loose dynamics (see car_block_at). Parked slots
## are indexed once per map build; knocked slots are filtered through a cached
## set refreshed with the danger feed. Traffic cars are read live from the
## fleet, so walkers see slow, stopped and player-driven cars — not just the
## fast ones that trigger the traffic dodge — and step around them.
## The on-foot player is a live obstacle too (see car_block_at): walkers step
## around a standing player instead of walking through them.
var _parked_obs: Array = []
var _parked_grid: Dictionary = {}
var _knocked_set: Dictionary = {}
var _loose_cars: Array = []


func _ready() -> void:
	_rng.randomize()
	# player.gd broadcasts every gunshot with SceneTree.call_group; the
	# manager is the one listener that fans it out to the walkers.
	add_to_group("pedestrian_manager")
	# Quality preset caps the pedestrian fleet (each walker scans its route's
	# zebra/junction arrays every frame, which is real CPU on a weak laptop).
	max_peds = mini(max_peds, QualitySettings.max_peds)
	min_peds = mini(min_peds, max_peds)
	_city = get_parent().get_node_or_null("City") as Node2D
	_city3d = get_parent().get_node_or_null("City3D") as Node3D
	_traffic = get_parent().get_node_or_null("Traffic") as Node2D
	_interest = PedestrianInterest.new()
	if _city != null and _city.has_signal("map_changed"):
		var cb := Callable(self, "_on_map_changed")
		if not _city.is_connected("map_changed", cb):
			_city.connect("map_changed", cb)
	call_deferred("_rebuild")


func _on_map_changed() -> void:
	call_deferred("_rebuild")


func _process(delta: float) -> void:
	if _interest != null:
		_interest.tick(delta)
	if _built_for < 0:
		_try_build()
		return
	# Keep the traffic yield feed fresh even while the fleet is being topped up:
	# walkers change state on their own process tick, not the maintenance pass.
	_crossing_feed_t += delta
	if _crossing_feed_t >= 1.0 / CROSSING_FEED_HZ:
		_crossing_feed_t = 0.0
		_refresh_crossing_feed()
		_refresh_danger_feed()
	# Walkers have no physics body, so overlapping fleet mates never collide
	# on their own: separate them here via the same decaying _shove channel the
	# player resolver uses (see pedestrian.gd apply_shove). Parent _process
	# runs before the children's, so the push lands on this same frame's pose.
	_resolve_actor_soft()
	_maint_t += delta
	if _maint_t >= maintain_interval:
		_maint_t = 0.0
		_maintain()


# ---------------------------------------------------------------- build

func _try_build() -> void:
	if _city == null or not _city.has_method("is_map_ready"):
		return
	if not bool(_city.call("is_map_ready")):
		return
	# The 3D builder adds cpath/rows and the sidewalk meshes; wait for it so
	# the first peds already stand on finished sidewalks rather than bare
	# ground during the initial build.
	if _city3d != null and not bool(_city3d.get("_built")):
		return
	_rebuild()


func _rebuild() -> void:
	for c in get_children():
		if c.is_in_group("pedestrians"):
			(c as Node).queue_free()
	_routes.clear()
	_spots.clear()
	_spot_grid.clear()
	_spot_cum = PackedFloat32Array()
	_spot_weight_total = 0.0
	_bld_rects.clear()
	_bld_grid.clear()
	_crossing_feed.clear()
	_crossing_feed_t = 0.0
	_danger_feed.clear()
	_armed_feed.clear()
	_parked_obs.clear()
	_parked_grid.clear()
	_knocked_set.clear()
	_loose_cars.clear()
	_built_for = 1
	if _city == null or _city3d == null:
		_city = get_parent().get_node_or_null("City") as Node2D
		_city3d = get_parent().get_node_or_null("City3D") as Node3D
	if _traffic == null or not is_instance_valid(_traffic):
		_traffic = get_parent().get_node_or_null("Traffic") as Node2D
	if _city == null or _city3d == null:
		_built_for = -1
		return
	if _city.has_method("is_map_ready") and not bool(_city.call("is_map_ready")):
		_built_for = -1
		return
	if _city3d != null and not bool(_city3d.get("_built")):
		_built_for = -1
		return
	# Refresh the head-look interest index alongside the routes: buildings and
	# empty slabs share this map-change cadence, cars are re-scanned by tick().
	if _interest == null:
		_interest = PedestrianInterest.new()
	_interest.setup(_city, _traffic, _player_node())
	if not _city.has_method("get_road_frame"):
		return
	var frame: Dictionary = _city.call("get_road_frame")
	var polys: Array = frame.get("polys", [])
	var junctions: Array = frame.get("junctions", [])
	var zebras: Array = frame.get("zebras", [])
	var hits: Array = []
	for pi in range(polys.size()):
		var r := _make_route(polys[pi] as Dictionary)
		if r.is_empty():
			continue
		# Road index in the frame's poly list: auto zebras carry the same
		# index in `road`, which is how _add_links tells our own crossings
		# from the side street's.
		r["road_idx"] = pi
		_routes.append(r)
		hits.append(_add_junctions(r, junctions))
	if _routes.is_empty():
		return
	_add_zebras(_routes, zebras)
	_add_links(_routes, hits, zebras)
	_build_spots()
	_build_parked_obstacles()
	_built_for = 1
	var first := not _ever_built
	_ever_built = true
	_top_up(first)
	print("PEDS routes=%d spots=%d zebras=%d count=%d" % [
		_routes.size(), _spots.size(), zebras.size(), _ped_count()])


func _make_route(pd: Dictionary) -> Dictionary:
	var sidewalk := String(pd.get("sidewalk", "both"))
	if sidewalk == "none":
		return {}
	var pts: PackedVector2Array = pd.get("cpath", pd.get("pts", PackedVector2Array()))
	if pts.size() < 2:
		return {}
	var total := _poly_len(pts)
	if total < 1200.0:
		return {}
	var hw := float(pd.get("width", CityLayout.ROAD_W)) * 0.5
	var sw := float(pd.get("sidewalk_w", CityLayout.SIDEWALK_W_DEFAULT)) * SIDEWALK_WIDEN
	# Same offset city_3d._build_sidewalks uses for the raised strip center:
	# the asphalt edge is grown outward by the shared shoulder, then the
	# sidewalk sits just past it.
	var asphalt_hw := hw + float(CityLayout.ROAD_SHOULDER_W)
	var off := asphalt_hw + float(CityLayout.SIDEWALK_GAP) + sw * 0.5
	off = maxf(off, asphalt_hw + 60.0)
	return {"pts": pts, "cum": _build_cum(pts), "len": total,
		"width": float(pd.get("width", CityLayout.ROAD_W)),
		"hw": asphalt_hw, "off": off, "sw": sw, "sidewalk": sidewalk,
		"layer": int(pd.get("layer", 0)),
		"zebras": [], "blocks": [], "junction_s": [], "links": []}


## Arc positions of this road's junctions + the blocked ranges where a
## crossing road's asphalt gaps the sidewalk. Returns one hit per junction
## ({j, s, a, b}) so _add_links can match the roads that share it.
func _add_junctions(route: Dictionary, junctions: Array) -> Array:
	# Arc positions of this road's junctions (any layer match) and the
	# blocked arc ranges where a crossing road's asphalt interrupts the
	# raised sidewalk. Junctions are actual centerline crossings, so a
	# projection within the road's own width is already a hit.
	# Bounds prefilter: a junction farther than the 180px projection
	# threshold from the route cannot match, so the route's AABB (grown by
	# that threshold) rejects almost every junction before the expensive
	# full-polyline projection. Detroit has ~1534 routes x 1560 junctions;
	# projecting each pair made the pedestrian build take ~20 s.
	var layer := int(route.get("layer", 0))
	var pts: PackedVector2Array = route.get("pts", PackedVector2Array())
	var rb := _poly_bounds(pts, 200.0)
	var raw: Array = []
	var hits: Array = []
	for ji in range(junctions.size()):
		var j: Dictionary = junctions[ji]
		if int(j.get("layer", 0)) != layer:
			continue
		if not rb.has_point(j.get("pos", Vector2.ZERO) as Vector2):
			continue
		var pr := _project(j.get("pos", Vector2.ZERO) as Vector2, pts)
		if float(pr["dist"]) > 180.0:
			continue
		var js := float(pr["s"])
		(route["junction_s"] as Array).append(js)
		var half := float(j.get("half", 0.0)) + 200.0
		raw.append({"a": js - half, "b": js + half})
		hits.append({"j": ji, "s": js, "a": js - half, "b": js + half})
	(route["junction_s"] as Array).sort()
	route["blocks"] = _merge_blocks(raw, float(route.get("len", 0.0)))
	return hits


## Junction connectivity for the panic corner crossing (see
## pedestrian.gd._flee_cross_side_street). Every route keeps, per junction it
## passes through, the zebras that belong to a DIFFERENT road at that junction
## — those are painted across the side street at this junction's corners. A
## fleeing walker that reaches the corner can then tell that a side street
## with a crosswalk is there and keep running across it instead of freezing
## at the curb. Auto zebras carry their owning road + junction index, so no
## route-to-route matching is needed (a short or unsidewalked side street can
## still carry a valid crosswalk).
func _add_links(routes: Array, hits: Array, zebras: Array) -> void:
	var by_j: Dictionary = {}
	for item in zebras:
		var z: Dictionary = item
		var ji := int(z.get("junction", -1))
		if ji < 0:
			continue # manual zebra: no junction/owner metadata
		var arr: Array = by_j.get(ji, [])
		arr.append(z)
		by_j[ji] = arr
	for ri in range(routes.size()):
		var r: Dictionary = routes[ri]
		var own := int(r.get("road_idx", -1))
		var links: Array = []
		for item in (hits[ri] as Array):
			var h: Dictionary = item
			var zs: Array = []
			for z in (by_j.get(int(h["j"]), []) as Array):
				var zd: Dictionary = z
				if int(zd.get("road", -1)) == own:
					continue # crosses our own road, not the side street
				# Zebra angle = the side street's tangent; the walking axis
				# across that street is its perpendicular.
				var yaw := deg_to_rad(float(zd.get("angle", 0.0)))
				var tangent := Vector2(sin(yaw), cos(yaw))
				zs.append({"center": zd["pos"] as Vector2,
					"tan": tangent, "u": Vector2(-tangent.y, tangent.x)})
			if zs.is_empty():
				continue # no crosswalk across a side street here
			links.append({"j": int(h["j"]), "s": float(h["s"]),
				"a": float(h["a"]), "b": float(h["b"]), "zebras": zs})
		r["links"] = links


func _merge_blocks(raw: Array, total: float) -> Array:
	if raw.is_empty():
		return []
	raw.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["a"]) < float(b["a"]))
	var out: Array = []
	for item in raw:
		var a := maxf(float((item as Dictionary)["a"]), 0.0)
		var b := minf(float((item as Dictionary)["b"]), total)
		if b <= a:
			continue
		if out.is_empty():
			out.append({"a": a, "b": b})
			continue
		var last: Dictionary = out[out.size() - 1]
		if a <= float(last["b"]):
			last["b"] = maxf(float(last["b"]), b)
		else:
			out.append({"a": a, "b": b})
	return out


func _add_zebras(routes: Array, zebras: Array) -> void:
	# Match each crossing to the road whose centerline it sits on AND whose
	# tangent it follows. Zebras belonging to the crossing road at the same
	# junction are offset laterally and rotated ~90 degrees, so they are
	# rejected by both tests.
	for route in routes:
		var r: Dictionary = route
		var pts: PackedVector2Array = r["pts"]
		var bounds := _poly_bounds(pts, 300.0)
		for item in zebras:
			var z: Dictionary = item
			var pos: Vector2 = z.get("pos", Vector2.ZERO)
			if not bounds.has_point(pos):
				continue
			var pr := _project(pos, pts)
			if float(pr["dist"]) > 240.0:
				continue
			var fr := _point_at(r, float(pr["s"]))
			var tangent: Vector2 = fr["tangent"]
			var ang := deg_to_rad(float(z.get("angle", 0.0)))
			var zt := Vector2(sin(ang), cos(ang))
			if absf(tangent.dot(zt)) < 0.8:
				continue
			var u := Vector2(-tangent.y, tangent.x)
			(r["zebras"] as Array).append({
				"s": float(pr["s"]), "center": fr["point"], "u": u})
		(r["zebras"] as Array).sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return float(a["s"]) < float(b["s"]))


func _build_spots() -> void:
	# Static spawn anchors along every walkable sidewalk, bucketed into big
	# spatial cells so ring sampling only touches nearby buckets. Each spot
	# carries a static building-proximity weight (see _sample_spot).
	_index_buildings()
	for r in _routes:
		var route: Dictionary = r
		var sides: Array = [1]
		match String(route.get("sidewalk", "both")):
			"both":
				sides = [1, -1]
			"left":
				sides = [-1]
			_:
				sides = [1]
		for side_v in sides:
			var side_i := int(side_v)
			var arc := spot_step * 0.5
			while arc < float(route.get("len", 0.0)):
				if not _in_blocks(route, arc):
					var pos := _route_offset_at(route, arc, side_i)
					var idx := _spots.size()
					_spots.append({"route": route, "side": side_i,
						"s": arc, "pos": pos,
						"spawn_weight": _building_spawn_weight(pos)})
					var key := _cell_key(pos)
					if not _spot_grid.has(key):
						_spot_grid[key] = []
					(_spot_grid[key] as Array).append(idx)
				arc += spot_step
	_build_spot_weights()


## Bucket every building footprint AABB into the coarse building grid. The
## spawn pass only needs distance-to-nearest-building, so a rectangle
## approximation is enough even for custom outlines (their saved `points`
## carry the true world AABB).
func _index_buildings() -> void:
	_bld_rects.clear()
	_bld_grid.clear()
	if _city == null or not _city.has_method("get_buildings"):
		return
	for item in (_city.call("get_buildings") as Array):
		var d: Dictionary = item
		if not d.has("pos"):
			continue
		var rect: Rect2
		var pts: Array = d.get("points", []) as Array
		if pts.size() >= 3:
			rect = Rect2(pts[0] as Vector2, Vector2.ZERO)
			for q in pts:
				rect = rect.expand(q as Vector2)
		else:
			var pos: Vector2 = d["pos"]
			var size: Vector2 = d.get("size", Vector2(400.0, 400.0))
			rect = Rect2(pos - size * 0.5, size)
		var idx := _bld_rects.size()
		_bld_rects.append(rect)
		var lo := _bld_cell(rect.position)
		var hi := _bld_cell(rect.end)
		for cx in range(lo.x, hi.x + 1):
			for cy in range(lo.y, hi.y + 1):
				var key := Vector2i(cx, cy)
				if not _bld_grid.has(key):
					_bld_grid[key] = []
				(_bld_grid[key] as Array).append(idx)


## Spawn weight for a sidewalk point: smooth 0..1 falloff over the nearest
## building gap, mapped onto the min/max density band.
func _building_spawn_weight(pos: Vector2) -> float:
	if _bld_rects.is_empty():
		return building_density_max
	var reach := maxf(building_density_reach, 1.0)
	var gap := _nearest_building_gap(pos, reach)
	if gap >= reach:
		return building_density_min
	var t := clampf(1.0 - gap / reach, 0.0, 1.0)
	t = t * t * (3.0 - 2.0 * t) # smoothstep: no visible banding at the edge
	return lerpf(building_density_min, building_density_max, t)


## Distance from a point to the nearest building AABB, capped at `reach`.
func _nearest_building_gap(pos: Vector2, reach: float) -> float:
	var lo := _bld_cell(pos - Vector2(reach, reach))
	var hi := _bld_cell(pos + Vector2(reach, reach))
	var best := reach
	for cx in range(lo.x, hi.x + 1):
		for cy in range(lo.y, hi.y + 1):
			var bucket: Array = _bld_grid.get(Vector2i(cx, cy), [])
			for idx in bucket:
				var r: Rect2 = _bld_rects[int(idx)]
				var q := Vector2(
					clampf(pos.x, r.position.x, r.end.x),
					clampf(pos.y, r.position.y, r.end.y))
				var gap := pos.distance_to(q)
				if gap < best:
					best = gap
					if best <= 0.0:
						return 0.0
	return best


func _build_spot_weights() -> void:
	_spot_cum.resize(_spots.size())
	var acc := 0.0
	for i in range(_spots.size()):
		acc += _spot_spawn_weight(_spots[i])
		_spot_cum[i] = acc
	_spot_weight_total = acc


func _spot_spawn_weight(spot: Dictionary) -> float:
	return maxf(float(spot.get("spawn_weight", 1.0)), 0.0001)


# ---------------------------------------------------------------- maintenance

func _maintain() -> void:
	if _routes.is_empty() or _spots.is_empty():
		return
	var p := _player_node()
	if p != null:
		var far := _view_radius() + despawn_extra
		for c in get_children():
			if not c.is_in_group("pedestrians"):
				continue
			if (c as Node2D).global_position.distance_to(p.global_position) > far:
				_place_existing(c as Node2D)
	_top_up(false)


func _desired_count() -> int:
	var total := 0.0
	for r in _routes:
		var route: Dictionary = r
		var mult := 2.0 if String(route.get("sidewalk", "both")) == "both" else 1.0
		total += float(route.get("len", 0.0)) * mult
	return clampi(int(total / maxf(pixels_per_ped, 1.0)) + min_peds,
		min_peds, max_peds)


func _ped_count() -> int:
	var n := 0
	for c in get_children():
		if c.is_in_group("pedestrians") and not c.is_queued_for_deletion():
			n += 1
	return n


## Actor-actor soft collision (ped vs ped). Walkers have no physics body, so
## two fleet mates on converging routes / zebra crossings / flee bursts would
## otherwise walk through each other. Each overlapping pair is split
## positionally via apply_shove (decaying offset on top of the route pose, so
## neither walker loses its route state). Player vs ped stays in
## player.gd._resolve_pedestrian_soft; this pass only handles the fleet
## against itself.
func _resolve_actor_soft() -> void:
	var live: Array = []
	for c in get_children():
		if not c.is_in_group("pedestrians"):
			continue
		if not (c is Node2D) or not is_instance_valid(c):
			continue
		if (c as Node).is_queued_for_deletion():
			continue
		if (c as Node).has_method("is_dead") \
				and bool((c as Node).call("is_dead")):
			continue
		live.append(c)
	var n := live.size()
	if n < 2:
		return
	for i in range(n):
		var a := live[i] as Node2D
		var ra := 55.0
		if (a as Node).has_method("soft_radius"):
			ra = float((a as Node).call("soft_radius"))
		for j in range(i + 1, n):
			var b := live[j] as Node2D
			var rb := 55.0
			if (b as Node).has_method("soft_radius"):
				rb = float((b as Node).call("soft_radius"))
			var min_dist := ra + rb
			var delta := a.global_position - b.global_position
			if delta.length_squared() > min_dist * min_dist:
				continue
			var d := delta.length()
			var dir := Vector2.RIGHT
			if d > 0.01:
				dir = delta / d
			else:
				dir = Vector2.RIGHT.rotated(randf() * TAU)
			var overlap := (min_dist - d) * 0.5
			if overlap <= 0.0:
				continue
			if (a as Node).has_method("apply_shove"):
				(a as Node).call("apply_shove", dir * overlap)
			if (b as Node).has_method("apply_shove"):
				(b as Node).call("apply_shove", -dir * overlap)


## Rebuild the traffic yield feed. Waiting walkers are included, not only the
## ones already on the asphalt: the curb wait is short, so a car needs that
## head start to shed cruise speed before the stop line.
func _refresh_crossing_feed() -> void:
	_crossing_feed.clear()
	for c in get_children():
		if not c.is_in_group("pedestrians") or c.is_queued_for_deletion():
			continue
		if not (c as Node).has_method("crossing_segment"):
			continue
		var seg: PackedVector2Array = (c as Node).call("crossing_segment")
		if seg.size() < 2:
			continue
		var tan := Vector2.ZERO
		if (c as Node).has_method("route_tangent"):
			tan = (c as Node).call("route_tangent") as Vector2
		_crossing_feed.append({"a": seg[0], "b": seg[1], "tan": tan,
			"pos": (c as Node2D).global_position})


## Curb-to-curb crossing segments of walkers waiting at / walking a crossing.
## traffic.gd reads this (crosswalk_speed_limit / pedestrian_crossing_near) to
## stop cars before the zebra. The segment is fixed for the whole cross, so
## the 10 Hz refresh never lags a walker's actual path.
func crossing_walkers() -> Array:
	return _crossing_feed


## Cache the fast cars in the fleet for pedestrian.gd._scan_traffic. Slow and
## parked cars can never force a dodge, so filtering them here keeps every
## walker's scan to a handful of entries. `travel_velocity` includes slide /
## derail states, which is exactly what a walker needs to see coming.
func _refresh_danger_feed() -> void:
	_danger_feed.clear()
	if _traffic == null or not is_instance_valid(_traffic):
		_traffic = get_parent().get_node_or_null("Traffic") as Node2D
	if _traffic == null or not _traffic.has_method("traffic_cars"):
		return
	for item in (_traffic.call("traffic_cars") as Array):
		# Validity before the cast: a map-edit rebuild can leave freed nodes
		# in the cached fleet until the next traffic pass.
		if not is_instance_valid(item) or (item as Node).is_queued_for_deletion():
			continue
		var car := item as Node2D
		if car == null:
			continue
		var vel := Vector2.ZERO
		if car.has_method("travel_velocity"):
			vel = car.call("travel_velocity") as Vector2
		if vel.length() < PedScript.DODGE_MIN_CAR_SPEED:
			continue
		var half := Vector2(160.0, 100.0)
		if car.has_method("hitbox_half"):
			half = car.call("hitbox_half") as Vector2
		_danger_feed.append({"node": car, "vel": vel, "half": half})
	_refresh_armed_feed()
	_refresh_parked_cache()


## Walker entry point: the cars that could actually force a dodge right now.
func threat_cars() -> Array:
	return _danger_feed


## Walker entry point for pedestrian.gd._scan_weapon_scare: the live drawn
## weapons (player + hostile NPCs) that can scare LOW/MED walkers.
func armed_threats() -> Array:
	return _armed_feed


## Cache the drawn weapons in the scene. The on-foot player counts while
## my_weapon != "nothing" (pistol / AK / dynamite; fists are "nothing" and never
## scare); a riding or dead player is hidden/parked and counts for nothing.
## NPCs count while they hold a pistol out (is_armed_threat: STATE_SHOOT).
## Brawling fists are not weapons and are excluded on purpose.
func _refresh_armed_feed() -> void:
	_armed_feed.clear()
	var pl := _player_node()
	if pl != null and is_instance_valid(pl) \
			and not (pl as Node).is_queued_for_deletion():
		var dead_v: Variant = pl.get("is_dead")
		var riding := pl.has_method("is_in_car") and bool(pl.call("is_in_car"))
		var w: Variant = pl.get("my_weapon")
		if dead_v == null or not bool(dead_v):
			if not riding and w != null and String(w) != "nothing":
				var pdir := Vector2.ZERO
				if pl.has_method("facing_dir"):
					pdir = (pl.call("facing_dir") as Vector2)
				_armed_feed.append({"node": pl,
					"pos": (pl as Node2D).global_position, "dir": pdir})
	for c in get_children():
		if not c.is_in_group("pedestrians") or (c as Node).is_queued_for_deletion():
			continue
		if not (c as Node).has_method("is_armed_threat"):
			continue
		if not bool((c as Node).call("is_armed_threat")):
			continue
		var tdir := Vector2.ZERO
		if (c as Node).has_method("threat_dir"):
			tdir = (c as Node).call("threat_dir") as Vector2
		_armed_feed.append({"node": c,
			"pos": (c as Node2D).global_position, "dir": tdir})


## Index every static parked-car slot once per map build. Traffic cars and
## loose (knocked) cars are read live; only the never-moving curb rows need an
## index. One entry per slot: {pos, yaw, half}.
func _build_parked_obstacles() -> void:
	_parked_obs.clear()
	_parked_grid.clear()
	if _city == null or not _city.has_method("get_parking_spots"):
		return
	var spots: Array = _city.call("get_parking_spots")
	var half := Vector2(CityLayout.PARKED_CAR_LENGTH,
		CityLayout.PARKED_CAR_WIDTH) * 0.5
	var shrink: Vector2 = CityLayout.PARKED_HITBOX_SHRINK
	half = Vector2(half.x * shrink.x, half.y * shrink.y)
	for i in range(spots.size()):
		var sp: Dictionary = spots[i]
		var pos: Vector2 = sp.get("pos", Vector2.ZERO)
		var yaw := float(sp.get("yaw", 0.0))
		_parked_obs.append({"pos": pos, "yaw": yaw, "half": half})
		var key := _cell_key(pos)
		if not _parked_grid.has(key):
			_parked_grid[key] = []
		(_parked_grid[key] as Array).append(i)
	_refresh_parked_cache()


## Refresh the knocked-slot filter + the loose-physics-car list. Runs with the
## 10 Hz danger feed: knocks happen on the physics frame, so caching them here
## keeps every walker's per-frame query to a dictionary lookup.
func _refresh_parked_cache() -> void:
	_knocked_set.clear()
	_loose_cars.clear()
	if _city == null or not is_instance_valid(_city):
		return
	if _city.has_method("get_parked_knocked"):
		for k in (_city.call("get_parked_knocked") as Array):
			_knocked_set[int(k)] = true
	var dyn: Variant = _city.get("_parked_dynamic")
	if dyn is Array:
		for c in (dyn as Array):
			if c is Node and is_instance_valid(c) \
					and not (c as Node).is_queued_for_deletion():
				_loose_cars.append(c)


## Oriented-box test shared by the car queries below. `half` is the car's
## (length/2, width/2) with local X forward, `margin` adds the walker's body
## radius plus a small slack.
static func _box_contains(c: Vector2, yaw: float, half: Vector2,
		p: Vector2, margin: float) -> bool:
	var d := p - c
	var co := cos(yaw)
	var si := sin(yaw)
	var lx := d.x * co + d.y * si
	var ly := -d.x * si + d.y * co
	return absf(lx) < half.x + margin and absf(ly) < half.y + margin


## First obstacle (traffic car, loose car, parked car or the on-foot player)
## whose expanded footprint contains `p`, or {}. Traffic is read live from the
## fleet so a player-driven or sliding car is seen at its real pose; static
## slots come from the map-build index minus the knocked set. The player counts
## only while on foot (a ridden car's own footprint already covers a driver),
## as a small square footprint plus the caller's margin. Returns
## {pos, yaw, half, vel}.
func car_block_at(p: Vector2, margin: float) -> Dictionary:
	if _traffic != null and is_instance_valid(_traffic) \
			and _traffic.has_method("traffic_cars"):
		for item in (_traffic.call("traffic_cars") as Array):
			if not is_instance_valid(item) \
					or (item as Node).is_queued_for_deletion():
				continue
			var car := item as Node2D
			if car == null:
				continue
			var cp := car.global_position
			var dx := p.x - cp.x
			var dy := p.y - cp.y
			if dx * dx + dy * dy > 900.0 * 900.0:
				continue
			var half := Vector2(160.0, 100.0)
			if car.has_method("hitbox_half"):
				half = car.call("hitbox_half") as Vector2
			if _box_contains(cp, car.rotation, half, p, margin):
				var vel := Vector2.ZERO
				if car.has_method("travel_velocity"):
					vel = car.call("travel_velocity") as Vector2
				return {"pos": cp, "yaw": car.rotation,
					"half": half, "vel": vel}
	for l in _loose_cars:
		if not is_instance_valid(l) or (l as Node).is_queued_for_deletion():
			continue
		var lc := l as Node2D
		if lc == null:
			continue
		var lp := lc.global_position
		var dx2 := p.x - lp.x
		var dy2 := p.y - lp.y
		if dx2 * dx2 + dy2 * dy2 > 800.0 * 800.0:
			continue
		var lh := Vector2(CityLayout.PARKED_CAR_LENGTH,
			CityLayout.PARKED_CAR_WIDTH) * 0.5
		var shrink2: Vector2 = CityLayout.PARKED_HITBOX_SHRINK
		lh = Vector2(lh.x * shrink2.x, lh.y * shrink2.y)
		if _box_contains(lp, lc.rotation, lh, p, margin):
			var lv := Vector2.ZERO
			if lc is RigidBody2D:
				lv = (lc as RigidBody2D).linear_velocity
			return {"pos": lp, "yaw": lc.rotation,
				"half": lh, "vel": lv}
	if not _parked_obs.is_empty():
		var cc := _cell_key(p)
		for ox in range(cc.x - 1, cc.x + 2):
			for oy in range(cc.y - 1, cc.y + 2):
				var bucket: Array = _parked_grid.get(Vector2i(ox, oy), [])
				for idx in bucket:
					var i := int(idx)
					if _knocked_set.has(i):
						continue
					if i < 0 or i >= _parked_obs.size():
						continue
					var o: Dictionary = _parked_obs[i]
					var op: Vector2 = o["pos"]
					var dx3 := p.x - op.x
					var dy3 := p.y - op.y
					if dx3 * dx3 + dy3 * dy3 > 700.0 * 700.0:
						continue
					if _box_contains(op, float(o["yaw"]),
							o["half"], p, margin):
						return {"pos": op, "yaw": float(o["yaw"]),
							"half": o["half"], "vel": Vector2.ZERO}
	# The on-foot player is a walk-around obstacle like a small parked car.
	# Skipped while riding: the ridden car's own footprint above already blocks
	# that spot, and the player node sits on the car (invisible) so it would
	# double-report the same position.
	var pl := _player_node()
	if pl != null and is_instance_valid(pl) \
			and not (pl as Node).is_queued_for_deletion():
		var riding := pl.has_method("is_in_car") and bool(pl.call("is_in_car"))
		if not riding:
			var pp: Vector2 = (pl as Node2D).global_position
			var pdx := p.x - pp.x
			var pdy := p.y - pp.y
			if pdx * pdx + pdy * pdy <= 900.0 * 900.0 \
					and _box_contains(pp, 0.0, PLAYER_BLOCK_HALF, p, margin):
				var pvel := Vector2.ZERO
				var pv: Variant = pl.get("velocity")
				if pv is Vector2:
					pvel = pv
				return {"pos": pp, "yaw": 0.0,
					"half": PLAYER_BLOCK_HALF, "vel": pvel, "player": true}
	return {}


## True when a dodge can end at `p`: on land, not inside a building footprint,
## and not inside a car or the on-foot player. Props have no collision for walkers and are ignored;
## the check exists so a walker does not dash through a tower wall, into the
## sea, or into a parked/traffic car. Uses the spawn pass's building AABB grid
## (conservative for custom outlines) instead of City.building_at, so a whole
## crowd dodging in one frame stays cheap.
func dodge_spot_clear(p: Vector2) -> bool:
	if _city == null or not is_instance_valid(_city):
		return true
	if not CityLayout.is_on_island(p):
		return false
	for idx in (_bld_grid.get(_bld_cell(p), []) as Array):
		if (_bld_rects[int(idx)] as Rect2).has_point(p):
			return false
	if not car_block_at(p, 60.0).is_empty():
		return false
	return true


## Soft-push landing test for pedestrian.gd apply_shove. Same as
## dodge_spot_clear minus the car/player occupancy test: the shove target sits
## right next to the player by construction, so the full test (which counts the
## on-foot player as a 130 px blocker) would reject every push. Walls and water
## still stop the shove; cars are deliberately ignored so a walker can be
## shoved off the sidewalk edge rather than sticking to the player.
func soft_spot_clear(p: Vector2) -> bool:
	if _city == null or not is_instance_valid(_city):
		return true
	if not CityLayout.is_on_island(p):
		return false
	for idx in (_bld_grid.get(_bld_cell(p), []) as Array):
		if (_bld_rects[int(idx)] as Rect2).has_point(p):
			return false
	return true


func _top_up(allow_visible: bool) -> void:
	var want := _desired_count() - _ped_count()
	var guard := 0
	while want > 0 and guard < max_peds + 4:
		guard += 1
		if _place_new(allow_visible):
			want -= 1
		else:
			break


# ---------------------------------------------------------------- head look

## Walker entry point: score the surroundings and return the most interesting
## gaze target it can turn to (see pedestrian_interest.gd).
func sample_look_target(pos: Vector2, face: float, max_yaw: float,
		activity: float, rng: RandomNumberGenerator) -> Dictionary:
	if _interest == null:
		return {}
	if _interest.player == null or not is_instance_valid(_interest.player):
		_interest.player = _player_node()
	return _interest.sample(pos, face, max_yaw, activity, rng)


# ---------------------------------------------------------------- gunshots

## player.gd broadcasts this via SceneTree.call_group("pedestrian_manager",
## ...) after every pistol/AK shot (dynamite is a thrown stick, not a shot).
## Fans the noise out to the walkers. Bravery decides the answer: LOW and MED
## always run from gunfire (a targeted walker runs regardless of distance),
## HIGH draws a pistol and fights back (pedestrian.gd retaliate), holding its
## ground when the shooter is out of retaliation range or too many walkers are
## already fighting. A drawn shooter never gives up: it stands and fires inside
## shoot_range and pursues the player beyond it until one of them dies.
func hear_gunshot(origin: Vector2, dir: Vector2) -> void:
	var shot_dir := dir
	if shot_dir.length_squared() > 0.0001:
		shot_dir = shot_dir.normalized()
	var player := _player_node()
	var have_player := player != null and is_instance_valid(player)
	var hostile_count := _hostile_count()
	for c in get_children():
		if not c.is_in_group("pedestrians") or (c as Node).is_queued_for_deletion():
			continue
		if not (c as Node).has_method("panic_from"):
			continue
		var ped := c as Node2D
		if ped.is_in_group("hostile_pedestrians"):
			continue # already shooting; another shot neither re-arms nor scares it
		var to := ped.global_position - origin
		var d := to.length()
		var targeted := false
		# Flight line test: in front of the muzzle and within a body's width of
		# the ray. The small rear allowance covers a walker beside the shooter.
		if d <= GUN_TARGET_DIST and shot_dir != Vector2.ZERO:
			var along := to.dot(shot_dir)
			if along > -160.0 and absf(to.cross(shot_dir)) <= GUN_TARGET_RADIUS:
				targeted = true
		if not targeted and d > GUN_HEAR_DIST:
			continue
		if int(ped.get("bravery")) == PedScript.BRAVERY_HIGH:
			# HIGH always fights back when it can. A mid-crossing walker queues
			# the answer until it reaches the far curb (retaliate refuses to
			# root it on the asphalt); otherwise it holds and watches.
			if have_player and d <= GUN_RETALIATE_DIST \
					and hostile_count < GUN_RETALIATE_MAX \
					and ped.has_method("react_to_gunshot"):
				if bool(ped.call("react_to_gunshot", player, origin)):
					hostile_count += 1
			elif ped.has_method("look_at_noise"):
				ped.call("look_at_noise", origin)
			continue
		# LOW and MED break and run from any gunfire.
		ped.call("panic_from", origin, targeted, 1.0)


## dynamite.gd broadcasts this via SceneTree.call_group after every blast
## (see _apply_damage). Walkers outside the damage crater still know the blast
## position and bolt from it: LOW and MED run, HIGH holds and watches (there
## is no shooter to retaliate against). Walkers inside the crater already
## reacted through receive_blast; re-panicking them just refreshes the same
## stored threat position.
func hear_explosion(origin: Vector2) -> void:
	for c in get_children():
		if not c.is_in_group("pedestrians") or (c as Node).is_queued_for_deletion():
			continue
		if not (c as Node).has_method("panic_from"):
			continue
		var ped := c as Node2D
		if ped.is_in_group("hostile_pedestrians"):
			continue # a shooter holds its duel; the boom does not re-arm it
		if ped.global_position.distance_to(origin) > EXP_HEAR_DIST:
			continue
		if int(ped.get("bravery")) == PedScript.BRAVERY_HIGH:
			if ped.has_method("look_at_noise"):
				ped.call("look_at_noise", origin)
			continue
		ped.call("panic_from", origin, true, 1.0)


func _hostile_count() -> int:
	var n := 0
	for c in get_children():
		if (c as Node).is_in_group("hostile_pedestrians") \
				and not (c as Node).is_queued_for_deletion():
			n += 1
	return n


## Player death (called from player.gd _die via call_group): the run is over,
## so every walker drops its player-directed aggravation at once instead of
## shooting / brawling / fleeing at the respawn pose until its timer lapses.
func on_player_died() -> void:
	for c in get_children():
		if not c.is_in_group("pedestrians") \
				or (c as Node).is_queued_for_deletion():
			continue
		if (c as Node).has_method("on_player_died"):
			(c as Node).call("on_player_died")


# ---------------------------------------------------------------- placement

func _place_new(allow_visible: bool) -> bool:
	var spot := _sample_spot(allow_visible)
	if spot.is_empty():
		return false
	var ped: Node2D = PedScript.new()
	_serial += 1
	ped.name = "Redneck%d" % _serial
	ped.add_to_group("pedestrians")
	add_child(ped)
	# Keep-right: the walker travels along its sidewalk's tangent, so the
	# spawning strip alone decides direction (no independent dir roll).
	ped.call("setup", _city3d, spot["route"], int(spot["side"]),
		float(spot["s"]), _rng.randi())
	return true


func _place_existing(ped: Node2D) -> bool:
	var spot := _sample_spot(false)
	if spot.is_empty():
		return false
	ped.call("reseat", spot["route"], int(spot["side"]),
		float(spot["s"]))
	return true


## NPC driver bailing out of a carjacked car (player.gd finish_carjack): seat
## a fresh walker on the sidewalk spot nearest the door and set it fleeing
## from the player, so the driver visibly runs off on foot instead of
## vanishing. The walker is forced LOW bravery so the panic always lands
## (HIGH would stand its ground and fight). The extra walker is owned by the
## normal fleet afterwards: the maintenance pass recycles it once it leaves
## the view. Returns true when a walker was issued.
func spawn_escapee(door_pos: Vector2, threat_pos: Vector2) -> bool:
	if _spots.is_empty() or _routes.is_empty():
		return false
	var best := {}
	var best_d := INF
	for spot in _spots:
		var d := (spot["pos"] as Vector2).distance_squared_to(door_pos)
		if d < best_d:
			best_d = d
			best = spot
	if best.is_empty():
		return false
	if best_d > escapee_max_dist * escapee_max_dist:
		return false # no sidewalk near the door (bridge / off-road)
	var ped: Node2D = PedScript.new()
	_serial += 1
	ped.name = "Redneck%d" % _serial
	ped.add_to_group("pedestrians")
	add_child(ped)
	# Keep-right: the walker travels along its sidewalk's tangent, so the
	# spawning strip alone decides direction (no independent dir roll).
	ped.call("setup", _city3d, best["route"], int(best["side"]),
		float(best["s"]), _rng.randi())
	# Scared driver: always bolts, never brawls or shoots back.
	ped.set("bravery", PedScript.BRAVERY_LOW)
	ped.call("panic_from", threat_pos, true, 1.0)
	return true


func _sample_spot(allow_visible: bool) -> Dictionary:
	var p := _player_node()
	if p == null:
		if _spots.is_empty():
			return {}
		return _pick_weighted(_spots, _spot_cum, _spot_weight_total)
	var radius := _view_radius()
	var inner := maxf(radius + spawn_inner_pad, 500.0)
	var outer := inner + spawn_outer_band
	if allow_visible:
		inner = maxf(700.0, radius * 0.12)
		outer = maxf(initial_visible_radius, inner + 2000.0)
	var found := _gather_spots(p.global_position, inner, outer, allow_visible)
	if found.is_empty() and not allow_visible:
		# Sparse ring (city edge, bridge, park): widen once but still keep
		# every candidate outside the view.
		found = _gather_spots(p.global_position,
			radius + spawn_inner_pad, radius + despawn_extra, false)
	if found.is_empty():
		return {}
	var cum := _cumulative_weights(found)
	var total := cum[cum.size() - 1]
	var tries := mini(found.size(), 48)
	for i in range(tries):
		# Weighted rather than uniform: building-adjacent spots come up far
		# more often, so the same fleet clusters in dense districts.
		var spot := _pick_weighted(found, cum, total)
		if _spot_clear(spot, p.global_position):
			return spot
	return {}


func _cumulative_weights(found: Array) -> PackedFloat32Array:
	var cum := PackedFloat32Array()
	cum.resize(found.size())
	var acc := 0.0
	for i in range(found.size()):
		acc += _spot_spawn_weight(found[i])
		cum[i] = acc
	return cum


## Pick one candidate by cumulative spawn weight (binary search so a large
## ring does not re-sum every spot on each retry).
func _pick_weighted(found: Array, cum: PackedFloat32Array, total: float) -> Dictionary:
	if found.is_empty():
		return {}
	if total <= 0.0 or cum.size() != found.size():
		return found[_rng.randi_range(0, found.size() - 1)]
	var r := _rng.randf() * total
	var lo := 0
	var hi := cum.size() - 1
	while lo < hi:
		var mid := (lo + hi) / 2
		if cum[mid] < r:
			lo = mid + 1
		else:
			hi = mid
	return found[lo]


func _gather_spots(center: Vector2, inner: float, outer: float,
		allow_visible: bool) -> Array:
	var out: Array = []
	var lo := _cell_key(center - Vector2(outer, outer))
	var hi := _cell_key(center + Vector2(outer, outer))
	var inner2 := inner * inner
	var outer2 := outer * outer
	for cx in range(lo.x, hi.x + 1):
		for cy in range(lo.y, hi.y + 1):
			var bucket: Array = _spot_grid.get(Vector2i(cx, cy), [])
			for idx in bucket:
				var spot: Dictionary = _spots[int(idx)]
				var d2 := (spot["pos"] as Vector2).distance_squared_to(center)
				if d2 < inner2 or d2 > outer2:
					continue
				if not allow_visible and is_in_view(spot["pos"]):
					continue
				out.append(spot)
	return out


func _spot_clear(spot: Dictionary, player_pos: Vector2) -> bool:
	var pos: Vector2 = spot["pos"]
	if pos.distance_to(player_pos) < 500.0:
		return false
	var min2 := min_ped_gap * min_ped_gap
	for c in get_children():
		if not c.is_in_group("pedestrians"):
			continue
		if (c as Node2D).global_position.distance_squared_to(pos) < min2:
			return false
	return true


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


func is_in_view(pos: Vector2, margin: float = 300.0) -> bool:
	if _player_node() == null:
		return false
	return _view_rect(margin).has_point(pos)


func _view_radius() -> float:
	var p := _player_node()
	if p == null:
		return 0.0
	var cam := p.get_node_or_null("Camera2D") as Camera2D
	var z := 1.0
	if cam != null:
		z = maxf(cam.zoom.x, 0.0001)
	var vp := get_viewport().get_visible_rect().size
	return (vp * 0.5 / z).length() + 400.0


# ---------------------------------------------------------------- math

func _build_cum(pts: PackedVector2Array) -> PackedFloat32Array:
	var cum := PackedFloat32Array()
	cum.append(0.0)
	var acc := 0.0
	for i in range(1, pts.size()):
		acc += pts[i - 1].distance_to(pts[i])
		cum.append(acc)
	return cum


func _poly_len(pts: PackedVector2Array) -> float:
	var acc := 0.0
	for i in range(1, pts.size()):
		acc += pts[i - 1].distance_to(pts[i])
	return acc


func _poly_bounds(pts: PackedVector2Array, grow: float = 0.0) -> Rect2:
	if pts.is_empty():
		return Rect2()
	var r := Rect2(pts[0], Vector2.ZERO)
	for q in pts:
		r = r.expand(q)
	return r.grow(grow)


func _point_at(route: Dictionary, arc: float) -> Dictionary:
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


func _project(p: Vector2, pts: PackedVector2Array) -> Dictionary:
	var best_d2 := INF
	var best_s := 0.0
	var best_q := p
	var acc := 0.0
	for i in range(pts.size() - 1):
		var a := pts[i]
		var b := pts[i + 1]
		var q := Geometry2D.get_closest_point_to_segment(p, a, b)
		var d2 := p.distance_squared_to(q)
		if d2 < best_d2:
			best_d2 = d2
			best_q = q
			var seg_len := a.distance_to(b)
			var t := 0.0
			if seg_len > 0.001:
				t = clampf((q - a).dot(b - a) / (seg_len * seg_len), 0.0, 1.0)
			best_s = acc + t * seg_len
		acc += a.distance_to(b)
	return {"s": best_s, "dist": sqrt(best_d2), "point": best_q}


func _route_offset_at(route: Dictionary, arc: float, side: int) -> Vector2:
	var fr := _point_at(route, arc)
	var tangent: Vector2 = fr["tangent"]
	var u := Vector2(-tangent.y, tangent.x)
	return (fr["point"] as Vector2) \
		+ u * float(route.get("off", 0.0)) * float(side)


func _in_blocks(route: Dictionary, arc: float) -> bool:
	for item in (route.get("blocks", []) as Array):
		var b: Dictionary = item
		if arc > float(b["a"]) and arc < float(b["b"]):
			return true
	return false


func _cell_key(p: Vector2) -> Vector2i:
	return Vector2i(int(floor(p.x / SPOT_CELL)), int(floor(p.y / SPOT_CELL)))


func _bld_cell(p: Vector2) -> Vector2i:
	return Vector2i(int(floor(p.x / BLD_CELL)), int(floor(p.y / BLD_CELL)))
