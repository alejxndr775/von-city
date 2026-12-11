extends Control
## Small north-up minimap in the bottom-left HUD corner.
##
## The city is drawn from the same data the 2D layout owns: the island /
## beach outlines (CityLayout), road ribbons sampled from City.get_road_polylines()
## and building footprints from City.get_buildings(). Geometry is cached once
## per City.map_changed (map editor edits included) and projected each frame
## around the player, so the minimap pans with the player while staying cheap.
##
## Only roads / buildings whose cached bounds touch the visible window are
## considered, and partial shapes are clipped to the panel rectangle. The
## player marker is an arrow pointing along the player's facing (or the car's
## heading while driving). This is a HUD Control: it ignores mouse/touch input.

const CityLayout := preload("res://city.gd")
const MapSketch := preload("res://map_sketch.gd")

const PANEL_SIZE := Vector2(220.0, 148.0)
const SCREEN_MARGIN := Vector2(14.0, 14.0)
const VIEW_WORLD_WIDTH := 64000.0 * CityLayout.MAP_SCALE # world px across the panel width
const ROAD_SAMPLE_STEP := 500.0 * CityLayout.MAP_SCALE # coarse enough for the minimap, cheap to cache
const ISLAND_SAMPLE_STEP := 8 # simplify the 1000-point shoreline bake
# The map pans with the player, so every moving frame would otherwise re-project
# the shoreline, clip every building and re-run every road polyline. 20 Hz is
# sub-pixel pan on this panel (64k world px across 220 screen px) and still
# reads as smooth for the marker arrow. The live rate comes from quality.gd
# (`minimap_hz`, 10 Hz on LOW); this constant documents the authored rate.
const REDRAW_HZ := 20.0

const WATER_COLOR := Color(0.055, 0.16, 0.24)
const BEACH_COLOR := Color(0.48, 0.44, 0.32)
const LAND_COLOR := Color(0.18, 0.26, 0.21)
const BUILDING_COLOR := Color(0.26, 0.28, 0.31)
const ROAD_COLOR := Color(0.62, 0.64, 0.68)
const BORDER_COLOR := Color(0.88, 0.90, 0.94, 0.9)
const MARKER_COLOR := Color(1.0, 0.82, 0.24)
const MARKER_OUTLINE := Color(0.04, 0.05, 0.07, 0.95)
const ROUTE_COLOR := Color(1.0, 0.855, 0.22)
const ROUTE_CASING := Color(0.055, 0.041, 0.008, 0.88)
const WAYPOINT_COLOR := Color(1.0, 0.365, 0.247)
const WAYPOINT_OUTLINE := Color(0.11, 0.031, 0.020, 0.95)

var city: Node = null
var player: Node2D = null
var _roads: Array = []
var _buildings: Array = []
var _islands: Array = []
var _beaches: Array = []
var _map_ready := false
var _last_center := Vector2(1e20, 1e20)
var _last_dir := Vector2.ZERO
var _redraw_t := 0.0
# Waypoint + A* route mirrored from the pause menu (set_route below).
var _route: Dictionary = {}
var _has_waypoint := false
var _waypoint := Vector2.ZERO


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	clip_contents = true
	anchor_left = 0.0
	anchor_top = 1.0
	anchor_right = 0.0
	anchor_bottom = 1.0
	offset_left = SCREEN_MARGIN.x
	offset_top = -(PANEL_SIZE.y + SCREEN_MARGIN.y)
	offset_right = SCREEN_MARGIN.x + PANEL_SIZE.x
	offset_bottom = -SCREEN_MARGIN.y


## Hook the minimap to the live city and player. Safe to call after the city
## has loaded its map (City's own _ready finishes before Main's).
func bind(city_node: Node, player_node: Node2D) -> void:
	city = city_node
	player = player_node
	if city != null and not city.is_connected("map_changed",
			Callable(self, "_on_map_changed")):
		city.connect("map_changed", Callable(self, "_on_map_changed"))
	_rebuild_map()


func _on_map_changed() -> void:
	_rebuild_map()


## Route + waypoint mirrored from the pause menu. `route` is road_path.gd's
## result ({} or {ok:false, ...} when there is none); the minimap highlights
## the street path in yellow and shows the waypoint (or an edge chevron when
## it is outside the panel). Called on every waypoint change and on the pause
## menu's live re-plan while the player walks.
func set_route(route: Dictionary, waypoint: Vector2, has_waypoint: bool) -> void:
	_route = route
	_waypoint = waypoint
	_has_waypoint = has_waypoint
	# The panel pans with the player, so a route change while standing still
	# would otherwise wait for the next movement/turn redraw.
	_last_center = Vector2(1e20, 1e20)
	queue_redraw()


func _process(delta: float) -> void:
	if not _map_ready or player == null or not is_instance_valid(player):
		return
	# Throttle the map pass (see REDRAW_HZ). Direction alone changes whenever
	# the mouse aim drifts, which used to re-run the whole draw every frame
	# even while the player stood still.
	_redraw_t = minf(_redraw_t + delta, 1.0)
	if _redraw_t < 1.0 / maxf(QualitySettings.minimap_hz, 1.0):
		return
	# Redraw only when the view actually moves/turns; an idle player should
	# not cost a minimap pass at all.
	var c: Vector2 = player.global_position
	var d := _player_dir()
	if c.distance_squared_to(_last_center) > 0.25 \
			or d.distance_squared_to(_last_dir) > 0.0001:
		_redraw_t = 0.0
		_last_center = c
		_last_dir = d
		queue_redraw()


## Cache the map geometry. City.map_changed fires for roads, buildings,
## crosswalks and floors; this pass re-samples only what the minimap shows.
func _rebuild_map() -> void:
	_roads.clear()
	_buildings.clear()
	_map_ready = false
	if city == null or not is_instance_valid(city):
		queue_redraw()
		return

	var polys: Array = city.call("get_road_polylines", ROAD_SAMPLE_STEP)
	for item in polys:
		var pts: PackedVector2Array = item.get("pts", PackedVector2Array())
		if pts.size() < 2:
			continue
		_roads.append({
			"pts": pts,
			"width": float(item.get("width", 960.0)),
			"bounds": MapSketch.bounds_of(pts),
		})

	var blist: Array = city.call("get_buildings")
	for b in blist:
		var poly: PackedVector2Array = city.call("building_poly_world", b)
		if poly.size() < 3:
			continue
		_buildings.append({
			"pts": poly,
			"bounds": MapSketch.bounds_of(poly),
		})

	_islands.clear()
	_beaches.clear()
	for beach_poly in CityLayout.beach_polygons():
		var bpts := MapSketch.simplified(beach_poly, ISLAND_SAMPLE_STEP)
		if bpts.size() >= 3:
			_beaches.append({
				"pts": bpts,
				"bounds": MapSketch.bounds_of(bpts),
			})
	for island_poly in CityLayout.island_polygons():
		var ipts := MapSketch.simplified(island_poly, ISLAND_SAMPLE_STEP)
		if ipts.size() >= 3:
			_islands.append({
				"pts": ipts,
				"bounds": MapSketch.bounds_of(ipts),
			})
	_map_ready = true
	queue_redraw()


func _draw() -> void:
	var panel := Rect2(Vector2.ZERO, size)
	draw_rect(panel, WATER_COLOR, true)
	if _map_ready:
		var center := _view_center()
		var map_scale := size.x / VIEW_WORLD_WIDTH
		var half := size * 0.5 / map_scale
		var view := Rect2(center - half, half * 2.0)
		var origin := size * 0.5 - center * map_scale

		# Land first, then buildings, then roads so the street grid reads
		# clearly over the block shapes.
		for beach in _beaches:
			_draw_world_polygon(beach["pts"], beach["bounds"], origin,
				map_scale, view, panel, BEACH_COLOR)
		for island in _islands:
			_draw_world_polygon(island["pts"], island["bounds"], origin,
				map_scale, view, panel, LAND_COLOR)
		_draw_buildings(origin, map_scale, view, panel)
		_draw_roads(origin, map_scale, view, panel)
		_draw_route(origin, map_scale, panel)
		_draw_waypoint(origin, map_scale, panel)
		_draw_player_marker(size * 0.5)
	_draw_frame(panel)


func _view_center() -> Vector2:
	if player != null and is_instance_valid(player):
		return player.global_position
	return Vector2.ZERO


func _player_dir() -> Vector2:
	if player == null or not is_instance_valid(player):
		return Vector2.UP
	# While driving the sprite is hidden and the car is the thing moving;
	# show its heading instead of the mouse aim.
	if player.has_method("is_in_car") and bool(player.call("is_in_car")):
		var car: Variant = player.get("current_car")
		if car != null and is_instance_valid(car) and car is Node2D:
			return Vector2.RIGHT.rotated((car as Node2D).rotation)
	var a := deg_to_rad(float(player.get("my_direction")))
	return Vector2(sin(a), -cos(a))


func _draw_world_polygon(world_pts: PackedVector2Array, bounds: Rect2,
		origin: Vector2, map_scale: float, view: Rect2, panel: Rect2,
		color: Color) -> void:
	if world_pts.size() < 3:
		return
	if not bounds.intersects(view):
		return
	var local := PackedVector2Array()
	for p in world_pts:
		local.append(p * map_scale + origin)
	# The island is much larger than the panel, so clip it (and a concave
	# shoreline can otherwise paint outside the HUD rectangle).
	var clipped := MapSketch.clip_polygon(local, panel)
	_safe_draw_polygon(clipped, color)


func _draw_buildings(origin: Vector2, map_scale: float, view: Rect2,
		panel: Rect2) -> void:
	for b in _buildings:
		var bounds: Rect2 = b["bounds"]
		if not bounds.intersects(view):
			continue
		var src: PackedVector2Array = b["pts"]
		var local := PackedVector2Array()
		for p in src:
			local.append(p * map_scale + origin)
		if view.encloses(bounds):
			_safe_draw_polygon(local, BUILDING_COLOR)
		else:
			var clipped := MapSketch.clip_polygon(local, panel)
			_safe_draw_polygon(clipped, BUILDING_COLOR)


func _draw_roads(origin: Vector2, map_scale: float, view: Rect2,
		panel: Rect2) -> void:
	for road in _roads:
		var bounds: Rect2 = road["bounds"]
		if not bounds.intersects(view):
			continue
		var pts: PackedVector2Array = road["pts"]
		var width := clampf(float(road["width"]) * map_scale, 1.0, 9.0)
		var run := PackedVector2Array()
		for i in range(pts.size() - 1):
			var a := pts[i] * map_scale + origin
			var b := pts[i + 1] * map_scale + origin
			var seg := MapSketch.clip_segment(a, b, panel)
			if seg.x > 1e29:
				_flush_road_run(run, width)
				run = PackedVector2Array()
				continue
			var s0 := Vector2(seg.x, seg.y)
			var s1 := Vector2(seg.z, seg.w)
			if run.is_empty():
				run.append(s0)
			elif run[run.size() - 1].distance_squared_to(s0) > 1.0:
				_flush_road_run(run, width)
				run = PackedVector2Array()
				run.append(s0)
			run.append(s1)
			# If this segment left the panel, break the polyline run so we
			# never connect two separate visible stretches through the hole.
			if s1.distance_squared_to(b) > 1.0:
				_flush_road_run(run, width)
				run = PackedVector2Array()
		_flush_road_run(run, width)


func _flush_road_run(run: PackedVector2Array, width: float) -> void:
	if run.size() < 2:
		return
	draw_polyline(run, ROAD_COLOR, width, true)


## Yellow A* route overlay, drawn after the roads and under the player arrow.
func _draw_route(origin: Vector2, map_scale: float, panel: Rect2) -> void:
	if not bool(_route.get("ok", false)):
		return
	var from: Vector2 = _route.get("from", Vector2.ZERO)
	var from_snap: Vector2 = _route.get("from_snap", from)
	var to: Vector2 = _route.get("to", Vector2.ZERO)
	var to_snap: Vector2 = _route.get("to_snap", to)
	var connector := Color(ROUTE_COLOR.r, ROUTE_COLOR.g, ROUTE_COLOR.b, 0.45)
	_draw_connector(from, from_snap, origin, map_scale, panel, connector)
	_draw_connector(to_snap, to, origin, map_scale, panel, connector)
	var path: PackedVector2Array = _route.get("path", PackedVector2Array())
	if path.size() >= 2:
		# The panel is 220 px wide (64k world px across), so a 100 px route
		# sampling step is sub-pixel here. Decimating the drawn copy keeps the
		# 20 Hz minimap pass cheap on cross-city routes without changing the
		# visible line.
		var draw_path := path
		var stride := maxi(1, int(path.size() / 320))
		if stride > 1:
			draw_path = PackedVector2Array()
			var i := 0
			while i < path.size():
				draw_path.append(path[i])
				i += stride
			if draw_path.is_empty() or draw_path[draw_path.size() - 1] \
					.distance_squared_to(path[path.size() - 1]) > 0.01:
				draw_path.append(path[path.size() - 1])
		_draw_clipped_polyline(draw_path, origin, map_scale, panel, ROUTE_CASING, 5.0)
		_draw_clipped_polyline(draw_path, origin, map_scale, panel, ROUTE_COLOR, 2.6)


func _draw_connector(a: Vector2, b: Vector2, origin: Vector2,
		map_scale: float, panel: Rect2, color: Color) -> void:
	if a.distance_squared_to(b) < 1.0:
		return
	var pa := a * map_scale + origin
	var pb := b * map_scale + origin
	var seg := MapSketch.clip_segment(pa, pb, panel)
	if seg.x > 1e29:
		return
	draw_line(Vector2(seg.x, seg.y), Vector2(seg.z, seg.w), color, 1.4, true)


func _draw_clipped_polyline(pts: PackedVector2Array, origin: Vector2,
		map_scale: float, panel: Rect2, color: Color, width: float) -> void:
	var run := PackedVector2Array()
	for i in range(pts.size() - 1):
		var a := pts[i] * map_scale + origin
		var b := pts[i + 1] * map_scale + origin
		var seg := MapSketch.clip_segment(a, b, panel)
		if seg.x > 1e29:
			if run.size() >= 2:
				draw_polyline(run, color, width, true)
			run = PackedVector2Array()
			continue
		var s0 := Vector2(seg.x, seg.y)
		var s1 := Vector2(seg.z, seg.w)
		if run.is_empty():
			run.append(s0)
		elif run[run.size() - 1].distance_squared_to(s0) > 1.0:
			if run.size() >= 2:
				draw_polyline(run, color, width, true)
			run = PackedVector2Array()
			run.append(s0)
		run.append(s1)
		if s1.distance_squared_to(b) > 1.0:
			if run.size() >= 2:
				draw_polyline(run, color, width, true)
			run = PackedVector2Array()
	if run.size() >= 2:
		draw_polyline(run, color, width, true)


func _draw_waypoint(origin: Vector2, map_scale: float, panel: Rect2) -> void:
	if not _has_waypoint:
		return
	var p := _waypoint * map_scale + origin
	if panel.grow(-4.0).has_point(p):
		draw_circle(p, 5.2, Color(0, 0, 0, 0.40))
		draw_circle(p, 3.5, WAYPOINT_OUTLINE)
		draw_circle(p, 2.4, WAYPOINT_COLOR)
		return
	# Off-panel: a chevron on the border pointing at the waypoint, so the
	# yellow route always has an obvious destination direction.
	var center := size * 0.5
	var dir := p - center
	if dir.length_squared() < 0.01:
		return
	dir = dir.normalized()
	var half := panel.grow(-7.0).size * 0.5
	var t := INF
	if absf(dir.x) > 0.0001:
		t = minf(t, half.x / absf(dir.x))
	if absf(dir.y) > 0.0001:
		t = minf(t, half.y / absf(dir.y))
	if t == INF:
		return
	var tip := center + dir * t
	var side := dir.orthogonal()
	var tri := PackedVector2Array([
		tip + dir * 5.0,
		tip - dir * 4.0 + side * 4.0,
		tip - dir * 4.0 - side * 4.0,
	])
	draw_colored_polygon(tri, WAYPOINT_COLOR)
	draw_polyline(PackedVector2Array([tri[0], tri[1], tri[2], tri[0]]),
		WAYPOINT_OUTLINE, 1.0, true)


func _draw_player_marker(center: Vector2) -> void:
	var dir := _player_dir()
	var side := dir.orthogonal()
	var tip := center + dir * 8.0
	var back := center - dir * 5.0
	var tri := PackedVector2Array([
		tip, back + side * 5.0, back - side * 5.0,
	])
	draw_circle(center, 7.5, Color(0.02, 0.03, 0.05, 0.55))
	_safe_draw_polygon(tri, MARKER_COLOR)
	draw_polyline(PackedVector2Array([tri[0], tri[1], tri[2], tri[0]]),
		MARKER_OUTLINE, 1.0, true)


## Clipped (and tiny) polygons cannot go straight into draw_colored_polygon:
## Godot ear-clips that input, so duplicate consecutive points, NaN/INF from
## near-parallel clip edges, or a zero-area sliver logs "Invalid polygon data,
## triangulation failed." A death teleport jumps the view to the spawn in one
## frame, which is exactly when a panel-edge building straddle turns into such
## a sliver — hence the error showing up on dying. Dedup + finite + area guard
## here so no view jump can spam the debugger.
func _safe_draw_polygon(pts: PackedVector2Array, color: Color) -> void:
	if pts.size() < 3:
		return
	var clean := PackedVector2Array()
	clean.resize(pts.size())
	var n := 0
	for p in pts:
		if not is_finite(p.x) or not is_finite(p.y):
			return
		if n > 0 and clean[n - 1].distance_squared_to(p) < 0.0001:
			continue
		clean[n] = p
		n += 1
	if n < 3:
		return
	clean.resize(n)
	if clean[0].distance_squared_to(clean[clean.size() - 1]) < 0.0001:
		clean = clean.slice(0, clean.size() - 1)
		if clean.size() < 3:
			return
	var area := 0.0
	for i in range(clean.size()):
		var a := clean[i]
		var c := clean[(i + 1) % clean.size()]
		area += a.x * c.y - c.x * a.y
	if absf(area) < 0.5:
		return # sub-pixel sliver: nothing to triangulate
	draw_colored_polygon(clean, color)


func _draw_frame(panel: Rect2) -> void:
	draw_rect(panel, Color(0.02, 0.03, 0.05, 0.35), false, 4.0)
	draw_rect(panel.grow(-1.0), BORDER_COLOR, false, 2.0)


# ---------------------------------------------------------------- geometry
# bounds / simplify / clip helpers live in map_sketch.gd, shared with the
# pause map so both panels use identical clipping.
