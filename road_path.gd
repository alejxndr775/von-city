extends RefCounted
## Road-network A* for the pause map.
##
## The pause map lets the player drop a waypoint anywhere; this module turns
## that into a street route. It builds a compact graph from City.get_road_frame()
## once per map edit:
##
##   - one node per junction (shared by every road meeting there),
##   - one node per road endpoint,
##   - one node per extra "attachment" where an endpoint of another road lands
##     on a road's centerline (OSM block splits and shallow T junctions),
##   - plus a node at every junction/attachment projection along each road.
##
## Edges carry the real arclength between those key points and the road they
## were sampled on, so a reconstructed route can be resampled along the curve
## instead of cutting straight across the block. A* runs over that graph with
## a straight-line-to-goal heuristic and a binary heap.
##
## Both the player and the waypoint are snapped onto the nearest *reachable*
## street centerline first (60 px sampled, exact segment projection). If the
## clicked waypoint sits inside a block, the route ends at that nearest street
## access point and the UI reports the remaining off-road distance. Only roads
## in the start point's connected component are considered, so a disconnected
## service road across the water cannot steal the goal.
##
## The graph is small on purpose: the shipped island has ~171 roads / a few
## hundred junctions, so a query is a handful of milliseconds and the minimap
## can re-plan a live route while the player walks.

const CityLayout := preload("res://city.gd")

## Junction incidence: a junction position is an exact segment intersection on
## both centerlines, so a tight tolerance is enough and keeps parallel
## carriageways one block over from being wired into the same node.
const JUNCTION_REACH := 420.0
const JUNCTION_TOL := 320.0
## Endpoint attachments are looser: a stub normally ends at the other road's
## asphalt edge, i.e. up to half a wide avenue away from its centerline. The
## broadphase query is also the expensive part of the build on the big Detroit
## map, so keep it tight and skip ends that already met a junction.
const END_LINK_REACH := 1800.0
const END_LINK_TOL := 900.0
## An endpoint this close (along its own road) to a junction projection is
## already wired through that junction node and needs no attachment scan.
const END_AT_JUNCTION := 300.0
## Sampling used to snap a free point (player / waypoint) to a road. Matches
## City.get_road_polylines()'s default, so arclengths line up with the frame.
const SNAP_STEP := 60.0
## Resample step for the drawn route along a road curve.
const ROUTE_STEP := 110.0

## Road lane dash proportions in city_3d.gd: 10 ft + 30 ft at 1560 px, i.e.
## 1 m ~= 128 world px. Only used for the UI distance labels.
const METERS_PER_WORLD_PX := 1.0 / 128.0

var city: Node = null

var _dirty := true
var _built := false

# Sampled road frame (from City.get_road_frame) and its segment index.
var _polys: Array = []
var _idx: Dictionary = {}
var _road_bounds: Array = []
var _road_total := PackedFloat32Array()

# Graph storage.
var _nodes := PackedVector2Array()
var _node_road := PackedInt32Array()
var _adj: Array = [] # per node: Array of [to:int, weight:float, road:int, s_from:float, s_to:float]
var _road_s: Array = [] # per road: PackedFloat32Array of key arclengths
var _road_ids: Array = [] # per road: PackedInt32Array of node ids
var _road_component := PackedInt32Array()
var _component_count := 0

# A* scratch buffers, reused with a generation stamp so a query never has to
# clear N entries. `_seen`/`_closed` store the generation; `_g`/`_parent` are
# only valid where the stamp matches.
var _gen := 0
var _seen := PackedInt32Array()
var _closed := PackedInt32Array()
var _g := PackedFloat32Array()
var _parent := PackedInt32Array()


## Bind to the live City node. The graph is rebuilt lazily on the next query.
func bind(city_node: Node) -> void:
	if city == city_node:
		return
	city = city_node
	invalidate()


func invalidate() -> void:
	_dirty = true


## Build now if needed. The pause menu calls this when it opens so the first
## waypoint click does not pay the graph build while the player waits.
func ensure_ready() -> void:
	_ensure_built()


func is_ready() -> bool:
	return _built and not _dirty


## Plan a route between two free world positions.
##
## Returns {} on failure, otherwise:
##   ok: bool (false + reason when there is no street network / no route)
##   from, to: the requested positions
##   from_snap, to_snap: the street-access points
##   path: PackedVector2Array, road-only polyline from from_snap to to_snap
##   road_length: A* street distance
##   start_offroad / goal_offroad: connector distances
##   length: road_length + connectors
##   start_road / goal_road: road indices (for debugging / UI)
func compute_route(from_pos: Vector2, to_pos: Vector2) -> Dictionary:
	_ensure_built()
	if _nodes.is_empty() or _polys.is_empty():
		return {"ok": false, "reason": "no_roads"}
	var start := _nearest_road(from_pos, -1)
	if start.is_empty():
		return {"ok": false, "reason": "no_roads"}
	var comp := -1
	var start_road := int(start["road"])
	if start_road >= 0 and start_road < _road_component.size():
		comp = _road_component[start_road]
	if comp < 0:
		return {"ok": false, "reason": "unreachable"}
	# The goal is the nearest centerline point that is actually reachable
	# from the start point's component. Sorting by the road AABB's lower-bound
	# distance and stopping once that bound passes the best candidate keeps
	# this exact without scanning every segment of every road.
	var goal := _nearest_road(to_pos, comp)
	if goal.is_empty():
		return {"ok": false, "reason": "unreachable"}
	var search := _astar(start, goal)
	if search.is_empty():
		return {"ok": false, "reason": "unreachable"}
	var route := _assemble(start, goal, search)
	if route.is_empty():
		return {"ok": false, "reason": "unreachable"}
	var from_snap: Vector2 = start["point"]
	var to_snap: Vector2 = goal["point"]
	var start_offroad := from_pos.distance_to(from_snap)
	var goal_offroad := to_pos.distance_to(to_snap)
	route["ok"] = true
	route["from"] = from_pos
	route["to"] = to_pos
	route["from_snap"] = from_snap
	route["to_snap"] = to_snap
	route["start_offroad"] = start_offroad
	route["goal_offroad"] = goal_offroad
	route["road_length"] = float(search["length"])
	route["length"] = float(search["length"]) + start_offroad + goal_offroad
	route["start_road"] = start_road
	route["goal_road"] = int(goal["road"])
	return route


# ---------------------------------------------------------------- graph build

func _ensure_built() -> void:
	if not _dirty and _built:
		return
	if city == null or not is_instance_valid(city):
		return
	if city.has_method("is_map_ready") and not bool(city.call("is_map_ready")):
		return
	_build()


func _build() -> void:
	_dirty = false
	_built = true
	_nodes = PackedVector2Array()
	_node_road = PackedInt32Array()
	_adj = []
	_road_s = []
	_road_ids = []
	_road_bounds = []
	_road_total = PackedFloat32Array()
	_road_component = PackedInt32Array()
	_component_count = 0
	_polys = []
	_idx = {}
	if city == null or not is_instance_valid(city):
		return
	var frame: Dictionary = city.call("get_road_frame")
	var polys: Array = frame.get("polys", [])
	if polys.is_empty():
		return
	_polys = polys
	# The graph needs nearest-centerline projections per junction/endpoint.
	# Build the segment index here and drop it when the graph is done: the
	# frame deliberately does not retain it (it is huge on the Detroit map).
	_idx = CityLayout.build_segment_index(_polys)

	var rcount := _polys.size()
	_road_total.resize(rcount)
	for ri in range(rcount):
		var pd: Dictionary = _polys[ri]
		var pts: PackedVector2Array = pd["pts"]
		var cum: PackedFloat32Array = pd.get("cum", PackedFloat32Array())
		if cum.size() != pts.size():
			cum = CityLayout.cumulative_lengths(pts)
		_road_total[ri] = float(cum[cum.size() - 1]) if cum.size() > 0 else 0.0
		if pts.is_empty():
			_road_bounds.append(Rect2())
		else:
			var r := Rect2(pts[0], Vector2.ZERO)
			for p in pts:
				r = r.expand(p)
			_road_bounds.append(r)

	# One shared node per junction.
	var junctions: Array = frame.get("junctions", [])
	var jnode := PackedInt32Array()
	jnode.resize(junctions.size())
	var jinc: Array = [] # per junction: Array of {road, s}
	jinc.resize(junctions.size())
	for ji in range(junctions.size()):
		var jd: Dictionary = junctions[ji]
		var jp: Vector2 = jd.get("pos", Vector2.ZERO)
		var jlayer := int(jd.get("layer", 0))
		jnode[ji] = _add_node(jp, -1)
		var list: Array = []
		for e in CityLayout.project_roads_at(jp, _polys, _idx,
				JUNCTION_REACH):
			var ri2 := int(e.get("idx", -1))
			if ri2 < 0 or ri2 >= rcount:
				continue
			if float(e.get("d2", INF)) > JUNCTION_TOL * JUNCTION_TOL:
				continue
			if int((_polys[ri2] as Dictionary).get("layer", 0)) != jlayer:
				continue # grade separation: an overpass is not a junction
			list.append({"road": ri2, "s": float(e.get("s", 0.0))})
		jinc[ji] = list

	# Endpoint nodes (the graph has to have somewhere to start/end on every
	# road even when it touches nothing).
	var end_ids: Array = []
	end_ids.resize(rcount)
	for ri in range(rcount):
		var pd: Dictionary = _polys[ri]
		var pts: PackedVector2Array = pd["pts"]
		var ids := PackedInt32Array([-1, -1])
		if pts.size() >= 2:
			if float(_road_total[ri]) > 0.01:
				ids[0] = _add_node(pts[0], ri)
				ids[1] = _add_node(pts[pts.size() - 1], ri)
			else:
				# Degenerate (all samples on one spot): one node is enough.
				ids[0] = _add_node(pts[0], ri)
				ids[1] = ids[0]
		end_ids[ri] = ids

	# Extra keys contributed by other roads' endpoints landing on this road.
	# A stub that meets a through road at a shallow angle is skipped by the
	# crossing search (near-parallel), so without this pass the end of the
	# stub would be isolated from the road it visually joins.
	var road_extra: Array = []
	road_extra.resize(rcount)
	var road_junction_keys: Array = []
	road_junction_keys.resize(rcount)
	var end_at_junction: Array = []
	end_at_junction.resize(rcount)
	for ri in range(rcount):
		road_extra[ri] = []
		road_junction_keys[ri] = []
		end_at_junction[ri] = [false, false]
	for ji in range(junctions.size()):
		for item in jinc[ji]:
			var rji := int(item["road"])
			var sj := float(item["s"])
			(road_junction_keys[rji] as Array).append(
				{"s": sj, "id": jnode[ji]})
			var totalj := float(_road_total[rji])
			if totalj > 0.01:
				if sj <= END_AT_JUNCTION:
					(end_at_junction[rji] as Array)[0] = true
				if sj >= totalj - END_AT_JUNCTION:
					(end_at_junction[rji] as Array)[1] = true
	# Road-AABB broadphase for the endpoint attachment pass: one grid query
	# per endpoint instead of a 64-cell segment-grid walk.
	var rb_grid := CityLayout.build_rect_grid(_road_bounds)
	for ri in range(rcount):
		if float(_road_total[ri]) <= 0.01:
			continue
		var pd: Dictionary = _polys[ri]
		var pts: PackedVector2Array = pd["pts"]
		var own_layer := int(pd.get("layer", 0))
		for which in range(2):
			var from_id := int(end_ids[ri][which])
			if from_id < 0:
				continue
			if bool((end_at_junction[ri] as Array)[which]):
				continue # already connected through a junction node
			var pos: Vector2 = pts[0] if which == 0 else pts[pts.size() - 1]
			var pad := Vector2(END_LINK_REACH, END_LINK_REACH)
			var cand := CityLayout.query_rect_grid(rb_grid,
				Rect2(pos - pad, pad * 2.0))
			for rj in cand:
				rj = int(rj)
				if rj == ri or rj < 0 or rj >= rcount:
					continue
				var rd: Dictionary = _polys[rj]
				if int(rd.get("layer", 0)) != own_layer:
					continue
				var half := float(rd["width"]) * 0.5 \
					+ float(CityLayout.ROAD_SHOULDER_W)
				var lim := half + END_LINK_TOL
				if _rect_dist2(_road_bounds[rj], pos) > lim * lim:
					continue
				var proj := _project_on_road(rj, pos)
				if proj.is_empty() or float(proj["d2"]) > lim * lim:
					continue
				var q: Vector2 = proj["point"]
				var attach_id := _add_node(q, rj)
				_add_edge(from_id, attach_id, maxf(pos.distance_to(q), 0.01))
				(road_extra[rj] as Array).append(
					{"s": float(proj["s"]), "id": attach_id})

	# Build each road's ordered chain of key points and wire consecutive keys
	# with the arclength between them.
	for ri in range(rcount):
		var keys: Array = [] # Vector2(s, node_id)
		var total := float(_road_total[ri])
		if total > 0.01:
			keys.append(Vector2(0.0, float(end_ids[ri][0])))
			keys.append(Vector2(total, float(end_ids[ri][1])))
		for k in road_junction_keys[ri]:
			keys.append(Vector2(float(k["s"]), float(k["id"])))
		for k in road_extra[ri]:
			keys.append(Vector2(float(k["s"]), float(k["id"])))
		keys.sort_custom(func(a: Vector2, b: Vector2) -> bool:
			if absf(a.x - b.x) > 0.001:
				return a.x < b.x
			return a.y < b.y)
		var s_arr := PackedFloat32Array()
		var id_arr := PackedInt32Array()
		for k in keys:
			var id := int(k.y)
			if not id_arr.is_empty() and id_arr[id_arr.size() - 1] == id:
				continue # duplicate key from two junctions at one spot
			s_arr.append(k.x)
			id_arr.append(id)
		for k in range(s_arr.size() - 1):
			_add_edge(id_arr[k], id_arr[k + 1],
				maxf(s_arr[k + 1] - s_arr[k], 0.01), ri,
				s_arr[k], s_arr[k + 1])
		_road_s.append(s_arr)
		_road_ids.append(id_arr)

	# Connected components: used to pick the nearest *reachable* goal road and
	# to skip roads that are physically isolated (ramps, test tracks, ...).
	var comp_of := PackedInt32Array()
	comp_of.resize(_nodes.size())
	for i in range(comp_of.size()):
		comp_of[i] = -1
	var comp := 0
	for i in range(_nodes.size()):
		if comp_of[i] >= 0:
			continue
		var stack: Array = [i]
		comp_of[i] = comp
		while not stack.is_empty():
			var n := int(stack.pop_back())
			for e in _adj[n]:
				var to := int(e[0])
				if comp_of[to] < 0:
					comp_of[to] = comp
					stack.append(to)
		comp += 1
	_component_count = comp
	_road_component.resize(rcount)
	for ri in range(rcount):
		var ids: PackedInt32Array = _road_ids[ri]
		_road_component[ri] = comp_of[ids[0]] if ids.size() > 0 else -1
	# Release the segment grid; A* only needs the compact key-point graph.
	_idx = {}


func _add_node(p: Vector2, road: int) -> int:
	var id := _nodes.size()
	_nodes.append(p)
	_node_road.append(road)
	_adj.append([])
	return id


## Add an undirected edge. `road >= 0` marks it as running along that road
## between arclengths s0/s1 (used to resample the curve when drawing);
## road < 0 is a straight connector (endpoint attachment).
func _add_edge(a: int, b: int, w: float, road: int = -1,
		s0: float = 0.0, s1: float = 0.0) -> void:
	if a == b or a < 0 or b < 0:
		return
	(_adj[a] as Array).append([b, w, road, s0, s1])
	(_adj[b] as Array).append([a, w, road, s1, s0])


# ---------------------------------------------------------------- A*

## Nearest centerline point to `p`, optionally restricted to one connected
## component (-1 = any). Returns {} when no road qualifies.
func _nearest_road(p: Vector2, want_component: int) -> Dictionary:
	if _polys.is_empty():
		return {}
	var order: Array = []
	for ri in range(_polys.size()):
		if want_component >= 0:
			if ri >= _road_component.size() or _road_component[ri] != want_component:
				continue
		var pts: PackedVector2Array = (_polys[ri] as Dictionary)["pts"]
		if pts.size() < 2:
			continue
		order.append(Vector2(_rect_dist2(_road_bounds[ri], p), float(ri)))
	if order.is_empty():
		return {}
	order.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.x < b.x)
	var best := {}
	var best_d2 := INF
	for item in order:
		if not best.is_empty() and item.x > best_d2:
			break
		var ri := int(item.y)
		var proj := _project_on_road(ri, p)
		if proj.is_empty():
			continue
		if float(proj["d2"]) < best_d2:
			best_d2 = float(proj["d2"])
			best = {"road": ri, "s": float(proj["s"]),
				"point": proj["point"], "d2": best_d2}
	return best


## Closest centerline point on one road. Returns {s, point, d2} or {}.
func _project_on_road(ri: int, p: Vector2) -> Dictionary:
	if ri < 0 or ri >= _polys.size():
		return {}
	var pts: PackedVector2Array = (_polys[ri] as Dictionary)["pts"]
	if pts.size() < 2:
		return {}
	var best_d2 := INF
	var best_s := 0.0
	var best_q := pts[0]
	var cum := 0.0
	for i in range(pts.size() - 1):
		var a := pts[i]
		var b := pts[i + 1]
		var q := Geometry2D.get_closest_point_to_segment(p, a, b)
		var d2 := p.distance_squared_to(q)
		var seg := a.distance_to(b)
		if d2 < best_d2:
			var t := 0.0
			if seg > 0.001:
				t = clampf((q - a).dot(b - a) / (seg * seg), 0.0, 1.0)
			best_d2 = d2
			best_s = cum + seg * t
			best_q = q
		cum += seg
	return {"s": best_s, "point": best_q, "d2": best_d2}


## Key nodes bracketing arclength `s` on a road, with the distance from `s`.
## Returns [{id, s, delta}].
func _bracket(road: int, s: float) -> Array:
	var out: Array = []
	if road < 0 or road >= _road_s.size():
		return out
	var ss: PackedFloat32Array = _road_s[road]
	var ids: PackedInt32Array = _road_ids[road]
	if ss.is_empty():
		return out
	if ss.size() == 1:
		out.append({"id": ids[0], "s": ss[0], "delta": absf(s - ss[0])})
		return out
	var k := ss.bsearch(s)
	if k < ss.size() and absf(ss[k] - s) <= 0.01:
		out.append({"id": ids[k], "s": ss[k], "delta": 0.0})
		return out
	if k > 0:
		out.append({"id": ids[k - 1], "s": ss[k - 1], "delta": s - ss[k - 1]})
	if k < ss.size():
		out.append({"id": ids[k], "s": ss[k], "delta": ss[k] - s})
	return out


func _astar(start: Dictionary, goal: Dictionary) -> Dictionary:
	var n := _nodes.size()
	if n == 0:
		return {}
	var start_br := _bracket(int(start["road"]), float(start["s"]))
	var goal_br := _bracket(int(goal["road"]), float(goal["s"]))
	if start_br.is_empty() or goal_br.is_empty():
		return {}
	_ensure_search(n)
	_gen += 1
	var gen := _gen
	var goal_point: Vector2 = goal["point"]
	var goal_delta := {}
	for b in goal_br:
		goal_delta[int(b["id"])] = float(b["delta"])
	var heap: Array = []
	var best_total := INF
	var best_id := -1
	var best_direct := false
	# A direct same-road hop is always a valid route. A* can still find a
	# shorter way around a loop because it keeps exploring while its lower
	# bound is below this candidate.
	if int(start["road"]) == int(goal["road"]):
		var direct := absf(float(goal["s"]) - float(start["s"]))
		if direct < best_total:
			best_total = direct
			best_id = -1
			best_direct = true
	for b in start_br:
		var sid := int(b["id"])
		var g := float(b["delta"])
		_set_g(sid, g, -2, gen)
		_heap_push(heap, g + _nodes[sid].distance_to(goal_point), sid)
	while not heap.is_empty():
		var top := _heap_pop(heap)
		if top.x >= best_total:
			break
		var id := int(top.y)
		if _closed[id] == gen:
			continue
		_closed[id] = gen
		var g2 := _g[id]
		if goal_delta.has(id):
			var total := g2 + float(goal_delta[id])
			if total < best_total:
				best_total = total
				best_id = id
				best_direct = false
		for e in _adj[id]:
			var to := int(e[0])
			var ng := g2 + float(e[1])
			if _seen[to] == gen and ng >= _g[to]:
				continue
			_set_g(to, ng, id, gen)
			_heap_push(heap, ng + _nodes[to].distance_to(goal_point), to)
	if best_id == -1 and not best_direct:
		return {}
	return {"ok": true, "best_id": best_id, "best_direct": best_direct,
		"length": best_total, "start_br": start_br, "goal_br": goal_br}


func _assemble(start: Dictionary, goal: Dictionary,
		search: Dictionary) -> Dictionary:
	var pts := PackedVector2Array()
	var start_road := int(start["road"])
	var goal_road := int(goal["road"])
	var start_s := float(start["s"])
	var goal_s := float(goal["s"])
	_push_point(pts, start["point"])
	if bool(search["best_direct"]):
		_append_slice(pts, start_road, start_s, goal_s)
		_push_point(pts, goal["point"])
		return {"path": pts}
	var ids: Array = _reconstruct(int(search["best_id"]))
	if ids.is_empty():
		return {}
	var start_br: Array = search["start_br"]
	var goal_br: Array = search["goal_br"]
	var first_key_s := start_s
	for b in start_br:
		if int(b["id"]) == int(ids[0]):
			first_key_s = float(b["s"])
			break
	var last_key_s := goal_s
	for b in goal_br:
		if int(b["id"]) == int(ids[ids.size() - 1]):
			last_key_s = float(b["s"])
			break
	# The start snap and the first key node live on the same road; walk that
	# bit of curve instead of clipping across the block.
	_append_slice(pts, start_road, start_s, first_key_s)
	for i in range(ids.size() - 1):
		var a := int(ids[i])
		var b := int(ids[i + 1])
		var edge: Array = _find_edge(a, b)
		if edge.is_empty():
			_push_point(pts, _nodes[b])
		elif int(edge[2]) >= 0:
			_append_slice(pts, int(edge[2]), float(edge[3]), float(edge[4]))
		else:
			_push_point(pts, _nodes[b])
	_append_slice(pts, goal_road, last_key_s, goal_s)
	_push_point(pts, goal["point"])
	return {"path": pts}


func _reconstruct(best_id: int) -> Array:
	var out: Array = []
	var cur := best_id
	var guard := 0
	var gen := _gen
	while cur >= 0 and guard < _nodes.size() + 4:
		out.push_front(cur)
		if _seen[cur] != gen:
			break
		cur = _parent[cur]
		guard += 1
	return out


## Cheapest parallel edge a→b (A* only ever relaxes the cheapest one).
func _find_edge(a: int, b: int) -> Array:
	var best: Array = []
	var best_w := INF
	for e in _adj[a]:
		if int(e[0]) == b and float(e[1]) < best_w:
			best_w = float(e[1])
			best = e
	return best


func _ensure_search(n: int) -> void:
	if _seen.size() != n:
		_seen.resize(n)
		_closed.resize(n)
		_g.resize(n)
		_parent.resize(n)
		for i in range(n):
			_seen[i] = 0
			_closed[i] = 0
			_g[i] = INF
			_parent[i] = -1


func _set_g(id: int, g: float, parent: int, gen: int) -> void:
	_seen[id] = gen
	_g[id] = g
	_parent[id] = parent


func _heap_push(heap: Array, f: float, id: int) -> void:
	heap.append(Vector2(f, float(id)))
	var i := heap.size() - 1
	while i > 0:
		var p := (i - 1) >> 1
		if (heap[p] as Vector2).x <= (heap[i] as Vector2).x:
			break
		var tmp: Vector2 = heap[p]
		heap[p] = heap[i]
		heap[i] = tmp
		i = p


func _heap_pop(heap: Array) -> Vector2:
	var top: Vector2 = heap[0]
	var last: Vector2 = heap.pop_back()
	if not heap.is_empty():
		heap[0] = last
		var i := 0
		var count := heap.size()
		while true:
			var l := i * 2 + 1
			var r := l + 1
			var smallest := i
			if l < count and (heap[l] as Vector2).x < (heap[smallest] as Vector2).x:
				smallest = l
			if r < count and (heap[r] as Vector2).x < (heap[smallest] as Vector2).x:
				smallest = r
			if smallest == i:
				break
			var tmp: Vector2 = heap[i]
			heap[i] = heap[smallest]
			heap[smallest] = tmp
			i = smallest
	return top


# ---------------------------------------------------------------- geometry

static func _rect_dist2(r: Rect2, p: Vector2) -> float:
	if r.size.x <= 0.0 and r.size.y <= 0.0:
		return p.distance_squared_to(r.position)
	var dx := 0.0
	if p.x < r.position.x:
		dx = r.position.x - p.x
	elif p.x > r.end.x:
		dx = p.x - r.end.x
	var dy := 0.0
	if p.y < r.position.y:
		dy = r.position.y - p.y
	elif p.y > r.end.y:
		dy = p.y - r.end.y
	return dx * dx + dy * dy


## Append the road curve between two arclengths (excluding the start point,
## including the end point). Handles either travel direction.
func _append_slice(pts: PackedVector2Array, road: int, s0: float,
		s1: float) -> void:
	if road < 0 or road >= _polys.size():
		return
	var sign_dir := 1.0 if s1 >= s0 else -1.0
	var span := absf(s1 - s0)
	var count := int(span / ROUTE_STEP)
	var s := s0
	for _i in range(count):
		s += sign_dir * ROUTE_STEP
		_push_point(pts, _point_at(road, s))
	_push_point(pts, _point_at(road, s1))


func _point_at(road: int, s: float) -> Vector2:
	var pd: Dictionary = _polys[road]
	var pts: PackedVector2Array = pd["pts"]
	if pts.size() < 2:
		return pts[0] if not pts.is_empty() else Vector2.ZERO
	var cum: PackedFloat32Array = pd.get("cum", PackedFloat32Array())
	if cum.size() != pts.size():
		cum = CityLayout.cumulative_lengths(pts)
	var total := float(cum[cum.size() - 1])
	if s <= 0.0:
		return pts[0]
	if s >= total:
		return pts[pts.size() - 1]
	var k := cum.bsearch(s)
	if k <= 0:
		k = 1
	if k >= pts.size():
		k = pts.size() - 1
	var seg := cum[k] - cum[k - 1]
	var t := 0.0
	if seg > 0.001:
		t = (s - cum[k - 1]) / seg
	return pts[k - 1].lerp(pts[k], clampf(t, 0.0, 1.0))


static func _push_point(pts: PackedVector2Array, p: Vector2) -> void:
	if not pts.is_empty() and pts[pts.size() - 1].distance_squared_to(p) < 0.01:
		return
	pts.append(p)
