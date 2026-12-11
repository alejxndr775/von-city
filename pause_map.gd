extends Control
## Interactive north-up city map used by the pause menu.
##
## Same data sources as the bottom-left minimap (City road centerlines,
## building footprints and the IslandShape outlines) but drawn into a large
## panel with its own pan/zoom, waypoint and A* route overlay. The control is
## static while the game is paused, so it only redraws on interaction:
## dragging, wheel zoom, waypoint changes or a map edit (map_changed).
##
## The panel is a window onto the world: `_center` is the world point at the
## control's center and `_scale` is screen px per world px. Everything is
## culled by cached AABBs and clipped against the panel before drawing, so a
## zoomed-out view of the whole island stays cheap.

signal waypoint_pressed(world: Vector2)
signal waypoint_cleared

const MapSketch := preload("res://map_sketch.gd")
const CityLayout := preload("res://city.gd")
const UiFont := preload("res://assets/fonts/Rubik-VariableFont_wght.ttf")

const ROAD_SAMPLE_STEP := 160.0
const ISLAND_SAMPLE_STEP := 8
## Default open zoom: this multiple of the fit-the-island scale. At the panel
## sizes the game uses it frames a district rather than the whole island.
const DEFAULT_ZOOM_MULT := 7.0
const MAX_SCALE := 0.26
## Buildings are only drawn when the visible width is small enough for them to
## read; at the island overview they would be thousands of sub-pixel specks.
const BUILDING_VIEW_WIDTH := 120000.0
const ROAD_MIN_PX := 1.1
const ROAD_MAX_PX := 60.0
## The authored road width is an asphalt corridor (plus a 60 px shoulder); at
## map scale a full-width draw reads as a fat bar. 0.55 keeps the hierarchy
## (avenues vs side streets) while letting the blocks read.
const ROAD_DRAW_SCALE := 0.55

## The lane-dash proportions in city_3d.gd (10 ft + 30 ft = 1560 px) put
## 1 metre at ~128 world px. Used by the scale bar (pause_menu.gd keeps the
## same constant for the route-distance labels).
const METERS_PER_WORLD_PX := 1.0 / 128.0

const WATER_COLOR := Color(0.024, 0.052, 0.048)
const BEACH_COLOR := Color(0.240, 0.224, 0.170)
const LAND_COLOR := Color(0.108, 0.160, 0.105)
const BUILDING_COLOR := Color(0.196, 0.208, 0.225, 0.90)
const ROAD_COLOR := Color(0.600, 0.628, 0.660)
const ROAD_MAJOR_COLOR := Color(0.745, 0.768, 0.796)
const BORDER_COLOR := Color(0.800, 0.835, 0.870, 0.52)
const PLAYER_COLOR := Color(1.0, 0.824, 0.243)
const PLAYER_OUTLINE := Color(0.035, 0.043, 0.055, 0.95)
const ROUTE_COLOR := Color(1.0, 0.855, 0.22)
const ROUTE_CASING := Color(0.055, 0.041, 0.008, 0.85)
const WAYPOINT_COLOR := Color(1.0, 0.365, 0.247)
const WAYPOINT_OUTLINE := Color(0.11, 0.031, 0.020, 0.95)
const MUTED_COLOR := Color(0.70, 0.75, 0.79, 0.72)

var city: Node = null
var player: Node2D = null

var _dirty := true
var _map_ready := false
var _center := Vector2.ZERO
var _scale := 0.01
var _roads: Array = []
var _buildings: Array = []
var _islands: Array = []
var _beaches: Array = []
var _island_bounds := Rect2()
var _beach_bounds := Rect2()

var _has_waypoint := false
var _waypoint := Vector2.ZERO
var _route: Dictionary = {}

var _panning := false
var _pan_moved := false
var _pan_button := MOUSE_BUTTON_NONE
var _pan_accum := 0.0

var _font: Font = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	clip_contents = true
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	resized.connect(_on_resized)
	_font = UiFont


## Hook the map to the live city and player. Safe to call once City is ready.
func bind(city_node: Node, player_node: Node2D) -> void:
	if city != city_node and city != null and is_instance_valid(city):
		if city.is_connected("map_changed", Callable(self, "_on_map_changed")):
			city.disconnect("map_changed", Callable(self, "_on_map_changed"))
	city = city_node
	player = player_node
	if city != null and not city.is_connected("map_changed",
			Callable(self, "_on_map_changed")):
		city.connect("map_changed", Callable(self, "_on_map_changed"))
	_dirty = true
	_center_on_player(true)
	queue_redraw()


func _on_map_changed() -> void:
	# Keep the waypoint; a road edit may move the route, so the menu recomputes
	# it on the next open (or the live minimap pass). The map geometry itself
	# is rebuilt lazily in _draw.
	_dirty = true
	queue_redraw()


func mark_dirty() -> void:
	_dirty = true
	queue_redraw()


func refresh() -> void:
	if _dirty:
		_rebuild()
	queue_redraw()


# ---------------------------------------------------------------- waypoint / route

func set_waypoint(world: Vector2) -> void:
	_has_waypoint = true
	_waypoint = world
	queue_redraw()


func clear_waypoint() -> void:
	_has_waypoint = false
	_route = {}
	queue_redraw()


func set_route(route: Dictionary) -> void:
	_route = route
	queue_redraw()


func has_waypoint() -> bool:
	return _has_waypoint


func get_waypoint() -> Vector2:
	return _waypoint


# ---------------------------------------------------------------- view control

func center_on_player(default_zoom := true) -> void:
	_center_on_player(default_zoom)
	queue_redraw()


func _center_on_player(default_zoom := true) -> void:
	if player != null and is_instance_valid(player):
		_center = player.global_position
	if _island_bounds.size.x <= 0.0:
		return
	if default_zoom:
		_scale = clampf(_min_scale() * DEFAULT_ZOOM_MULT,
			_min_scale(), MAX_SCALE)
	else:
		_scale = clampf(_scale, _min_scale(), MAX_SCALE)
	_clamp_view()


func fit_island() -> void:
	if _island_bounds.size.x <= 0.0:
		return
	_scale = _min_scale()
	_center = _island_bounds.get_center()
	_clamp_view()
	queue_redraw()


## Frame a route (player + street path + waypoint) inside the panel. Used on
## open when a waypoint already exists so the whole trip is visible.
func frame_route(route: Dictionary) -> void:
	var bounds := Rect2()
	var has := false
	if route.get("ok", false):
		var pts: PackedVector2Array = route.get("path", PackedVector2Array())
		for p in pts:
			bounds = Rect2(p, Vector2.ZERO) if not has else bounds.expand(p)
			has = true
		for key in ["from", "to", "to_snap"]:
			var q: Vector2 = route.get(key, Vector2.ZERO)
			bounds = Rect2(q, Vector2.ZERO) if not has else bounds.expand(q)
			has = true
	if not has and _has_waypoint:
		bounds = Rect2(_waypoint, Vector2.ZERO)
		has = true
	if not has:
		_center_on_player(true)
		queue_redraw()
		return
	var pad := Vector2(9000.0, 9000.0)
	bounds = bounds.grow(1000.0)
	var span := bounds.size + pad * 2.0
	var sx := size.x / maxf(span.x, 1.0)
	var sy := size.y / maxf(span.y, 1.0)
	_scale = clampf(minf(sx, sy) * 0.9, _min_scale(), MAX_SCALE)
	_center = bounds.get_center()
	_clamp_view()
	queue_redraw()


func pan_by(screen_delta: Vector2) -> void:
	if _scale <= 0.0:
		return
	_center -= screen_delta / _scale
	_clamp_view()
	queue_redraw()


## Zoom around a local control point (defaults to the panel center).
func zoom_by(factor: float, at := Vector2(-1.0, -1.0)) -> void:
	if _scale <= 0.0:
		return
	var local := at
	if local.x < 0.0 or local.y < 0.0:
		local = size * 0.5
	var before := _screen_to_world(local)
	_scale = clampf(_scale * factor, _min_scale(), MAX_SCALE)
	var after := _screen_to_world(local)
	_center += before - after
	_clamp_view()
	queue_redraw()


func _on_resized() -> void:
	_scale = clampf(_scale, _min_scale(), MAX_SCALE)
	_clamp_view()


func _min_scale() -> float:
	if _island_bounds.size.x <= 0.0 or _island_bounds.size.y <= 0.0:
		return 0.003
	if size.x <= 0.0 or size.y <= 0.0:
		return 0.003
	return minf(size.x / _island_bounds.size.x,
		size.y / _island_bounds.size.y) * 0.96


func _clamp_view() -> void:
	if _island_bounds.size.x <= 0.0:
		return
	_scale = clampf(_scale, _min_scale(), MAX_SCALE)
	var half := size * 0.5 / _scale
	var pad := half * 0.30
	var lo := _island_bounds.position - pad
	var hi := _island_bounds.end + pad
	if lo.x <= hi.x:
		_center.x = clampf(_center.x, lo.x, hi.x)
	if lo.y <= hi.y:
		_center.y = clampf(_center.y, lo.y, hi.y)


func _screen_to_world(p: Vector2) -> Vector2:
	return (p - size * 0.5) / _scale + _center


func _world_to_screen(p: Vector2) -> Vector2:
	return (p - _center) * _scale + size * 0.5


func _visible_world() -> Rect2:
	var half := size * 0.5 / _scale
	return Rect2(_center - half, half * 2.0)


# ---------------------------------------------------------------- input

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			zoom_by(1.22, mb.position)
			accept_event()
			return
		if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			zoom_by(1.0 / 1.22, mb.position)
			accept_event()
			return
		if mb.button_index == MOUSE_BUTTON_LEFT \
				or mb.button_index == MOUSE_BUTTON_MIDDLE:
			if mb.pressed:
				_panning = true
				_pan_moved = false
				_pan_button = mb.button_index
				_pan_accum = 0.0
			elif _panning and mb.button_index == _pan_button:
				var was_moved := _pan_moved
				_panning = false
				_pan_button = MOUSE_BUTTON_NONE
				# A short press is a click (drop/move the waypoint); dragging
				# pans instead and never overwrites the waypoint by accident.
				if not was_moved and mb.button_index == MOUSE_BUTTON_LEFT:
					waypoint_pressed.emit(_screen_to_world(mb.position))
			accept_event()
			return
		if mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			if _has_waypoint:
				waypoint_cleared.emit()
			accept_event()
			return
	if event is InputEventMouseMotion and _panning:
		var mm := event as InputEventMouseMotion
		_pan_accum += mm.relative.length()
		if _pan_accum > 4.0:
			_pan_moved = true
		if _pan_moved:
			pan_by(mm.relative)
		accept_event()


## Keyboard scrolling (pause_menu.gd polls WASD/arrows and feeds this).
func scroll_step(screen_delta: Vector2) -> void:
	pan_by(screen_delta)


# ---------------------------------------------------------------- cache

func _rebuild() -> void:
	_dirty = false
	_roads.clear()
	_buildings.clear()
	_map_ready = false
	if city == null or not is_instance_valid(city):
		return
	var polys: Array = city.call("get_road_polylines", ROAD_SAMPLE_STEP)
	for item in polys:
		var pts: PackedVector2Array = item.get("pts", PackedVector2Array())
		if pts.size() < 2:
			continue
		var width := float(item.get("width", 960.0))
		var lanes := int(item.get("lanes", 2))
		_roads.append({
			"pts": pts,
			"width": width,
			"bounds": MapSketch.bounds_of(pts),
			"major": lanes >= 4 or String(item.get("divider", "none")) == "median",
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
	var have_beach := false
	var have_island := false
	for beach_poly in CityLayout.beach_polygons():
		var bpts := MapSketch.simplified(beach_poly, ISLAND_SAMPLE_STEP)
		if bpts.size() < 3:
			continue
		var bb := MapSketch.bounds_of(bpts)
		_beaches.append({"pts": bpts, "bounds": bb})
		_beach_bounds = bb if not have_beach else _beach_bounds.merge(bb)
		have_beach = true
	for island_poly in CityLayout.island_polygons():
		var ipts := MapSketch.simplified(island_poly, ISLAND_SAMPLE_STEP)
		if ipts.size() < 3:
			continue
		var ib := MapSketch.bounds_of(ipts)
		_islands.append({"pts": ipts, "bounds": ib})
		_island_bounds = ib if not have_island else _island_bounds.merge(ib)
		have_island = true
	if not have_beach:
		_beach_bounds = _island_bounds
	if _scale <= 0.0:
		_scale = _min_scale()
	_clamp_view()
	_map_ready = true


# ---------------------------------------------------------------- drawing

func _draw() -> void:
	var panel := Rect2(Vector2.ZERO, size)
	draw_rect(panel, WATER_COLOR, true)
	if _dirty:
		_rebuild()
	if not _map_ready:
		_draw_chrome(panel)
		return
	var view := _visible_world()
	var origin := size * 0.5 - _center * _scale

	for beach in _beaches:
		_draw_filled_polygon(beach["pts"], beach["bounds"], view, origin,
			panel, BEACH_COLOR)
	for island in _islands:
		_draw_filled_polygon(island["pts"], island["bounds"], view, origin,
			panel, LAND_COLOR)
	if view.size.x <= BUILDING_VIEW_WIDTH:
		_draw_buildings(view, origin, panel)
	_draw_roads(view, origin, panel)
	_draw_route(view, origin, panel)
	_draw_waypoint(origin, panel)
	_draw_player(origin, panel)
	_draw_chrome(panel)


func _draw_filled_polygon(world_pts: PackedVector2Array, bounds: Rect2,
		view: Rect2, origin: Vector2, panel: Rect2, color: Color) -> void:
	if world_pts.size() < 3 or not bounds.intersects(view):
		return
	var local := PackedVector2Array()
	for p in world_pts:
		local.append(p * _scale + origin)
	if view.encloses(bounds):
		_safe_draw_polygon(local, color)
		return
	var clipped := MapSketch.clip_polygon(local, panel)
	_safe_draw_polygon(clipped, color)


func _draw_buildings(view: Rect2, origin: Vector2, panel: Rect2) -> void:
	for b in _buildings:
		var bounds: Rect2 = b["bounds"]
		if not bounds.intersects(view):
			continue
		var src: PackedVector2Array = b["pts"]
		var local := PackedVector2Array()
		for p in src:
			local.append(p * _scale + origin)
		if view.encloses(bounds):
			_safe_draw_polygon(local, BUILDING_COLOR)
		else:
			var clipped := MapSketch.clip_polygon(local, panel)
			_safe_draw_polygon(clipped, BUILDING_COLOR)


func _draw_roads(view: Rect2, origin: Vector2, panel: Rect2) -> void:
	for road in _roads:
		var bounds: Rect2 = road["bounds"]
		if not bounds.intersects(view):
			continue
		var pts: PackedVector2Array = road["pts"]
		var width := clampf(float(road["width"]) * _scale * ROAD_DRAW_SCALE,
			ROAD_MIN_PX, ROAD_MAX_PX)
		var color := ROAD_MAJOR_COLOR if bool(road["major"]) else ROAD_COLOR
		_draw_world_polyline(pts, origin, panel, color, width)


func _draw_world_polyline(pts: PackedVector2Array, origin: Vector2,
		panel: Rect2, color: Color, width: float) -> void:
	if pts.size() < 2:
		return
	var run := PackedVector2Array()
	for i in range(pts.size() - 1):
		var a := pts[i] * _scale + origin
		var b := pts[i + 1] * _scale + origin
		var seg := MapSketch.clip_segment(a, b, panel)
		if seg.x > 1e29:
			_flush_run(run, color, width)
			run = PackedVector2Array()
			continue
		var s0 := Vector2(seg.x, seg.y)
		var s1 := Vector2(seg.z, seg.w)
		if run.is_empty():
			run.append(s0)
		elif run[run.size() - 1].distance_squared_to(s0) > 1.0:
			_flush_run(run, color, width)
			run = PackedVector2Array()
			run.append(s0)
		run.append(s1)
		if s1.distance_squared_to(b) > 1.0:
			_flush_run(run, color, width)
			run = PackedVector2Array()
	_flush_run(run, color, width)


func _flush_run(run: PackedVector2Array, color: Color, width: float) -> void:
	if run.size() >= 2:
		draw_polyline(run, color, width, true)


func _draw_route(view: Rect2, origin: Vector2, panel: Rect2) -> void:
	if not bool(_route.get("ok", false)):
		return
	# Off-road connectors first (thin, dashed) so the solid street path reads
	# as the actual A* route.
	var from: Vector2 = _route.get("from", Vector2.ZERO)
	var from_snap: Vector2 = _route.get("from_snap", from)
	var to: Vector2 = _route.get("to", Vector2.ZERO)
	var to_snap: Vector2 = _route.get("to_snap", to)
	if from.distance_squared_to(from_snap) > 1.0:
		_draw_dashed_world(from, from_snap, origin, panel)
	if to_snap.distance_squared_to(to) > 1.0:
		_draw_dashed_world(to_snap, to, origin, panel)
	var path: PackedVector2Array = _route.get("path", PackedVector2Array())
	if path.size() >= 2:
		_draw_world_polyline(path, origin, panel, ROUTE_CASING, 7.0)
		_draw_world_polyline(path, origin, panel, ROUTE_COLOR, 3.4)
	# Street access point at the waypoint end.
	var q := to_snap * _scale + origin
	if panel.grow(-8.0).has_point(q):
		draw_circle(q, 6.0, ROUTE_CASING)
		draw_arc(q, 4.6, 0.0, TAU, 20, ROUTE_COLOR, 2.0, true)


func _draw_dashed_world(a: Vector2, b: Vector2, origin: Vector2,
		panel: Rect2) -> void:
	var pa := a * _scale + origin
	var pb := b * _scale + origin
	var seg := MapSketch.clip_segment(pa, pb, panel)
	if seg.x > 1e29:
		return
	draw_dashed_line(Vector2(seg.x, seg.y), Vector2(seg.z, seg.w),
		Color(ROUTE_COLOR.r, ROUTE_COLOR.g, ROUTE_COLOR.b, 0.75), 2.0, 5.0)


func _draw_waypoint(origin: Vector2, panel: Rect2) -> void:
	if not _has_waypoint:
		return
	var p := _waypoint * _scale + origin
	if panel.grow(-10.0).has_point(p):
		draw_circle(p, 9.0, Color(0.0, 0.0, 0.0, 0.35))
		draw_circle(p, 6.4, WAYPOINT_OUTLINE)
		draw_circle(p, 4.8, WAYPOINT_COLOR)
		draw_circle(p, 1.7, WAYPOINT_OUTLINE)
		return
	# Off-panel: a chevron on the border pointing towards the waypoint, so the
	# player always knows which way their marker lies.
	var center := size * 0.5
	var dir := p - center
	if dir.length_squared() < 0.01:
		return
	dir = dir.normalized()
	var inset := panel.grow(-11.0)
	var half := inset.size * 0.5
	var t := INF
	if absf(dir.x) > 0.0001:
		t = minf(t, half.x / absf(dir.x))
	if absf(dir.y) > 0.0001:
		t = minf(t, half.y / absf(dir.y))
	if t == INF:
		return
	var tip := center + dir * t
	var side := dir.orthogonal()
	draw_colored_polygon(PackedVector2Array([
		tip + dir * 7.0,
		tip - dir * 5.0 + side * 5.0,
		tip - dir * 5.0 - side * 5.0,
	]), WAYPOINT_COLOR)
	draw_polyline(PackedVector2Array([
		tip + dir * 7.0,
		tip - dir * 5.0 + side * 5.0,
		tip - dir * 5.0 - side * 5.0,
		tip + dir * 7.0,
	]), WAYPOINT_OUTLINE, 1.0, true)


func _draw_player(origin: Vector2, panel: Rect2) -> void:
	if player == null or not is_instance_valid(player):
		return
	var p := (player as Node2D).global_position
	var s := p * _scale + origin
	if not panel.grow(-4.0).has_point(s):
		return
	var dir := _player_dir()
	var side := dir.orthogonal()
	var tip := s + dir * 10.5
	var back := s - dir * 7.0
	var tri := PackedVector2Array([
		tip, back + side * 6.8, back - side * 6.8,
	])
	draw_circle(s, 12.0, Color(0.02, 0.03, 0.05, 0.45))
	draw_circle(s, 7.0, Color(PLAYER_COLOR.r, PLAYER_COLOR.g, PLAYER_COLOR.b, 0.22))
	draw_colored_polygon(tri, PLAYER_COLOR)
	draw_polyline(PackedVector2Array([tri[0], tri[1], tri[2], tri[0]]),
		PLAYER_OUTLINE, 1.5, true)


func _player_dir() -> Vector2:
	if player == null or not is_instance_valid(player):
		return Vector2.UP
	if player.has_method("is_in_car") and bool(player.call("is_in_car")):
		var car: Variant = player.get("current_car")
		if car != null and is_instance_valid(car) and car is Node2D:
			return Vector2.RIGHT.rotated((car as Node2D).rotation).normalized()
	var a := deg_to_rad(float(player.get("my_direction")))
	return Vector2(sin(a), -cos(a))


## Same guard as minimap.gd._safe_draw_polygon: the Sutherland-Hodgman clip
## can hand draw_colored_polygon duplicate points, NaN/INF or a zero-area
## sliver, which logs "Invalid polygon data, triangulation failed."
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
		return
	draw_colored_polygon(clean, color)


func _draw_chrome(panel: Rect2) -> void:
	draw_rect(panel, Color(0.02, 0.03, 0.05, 0.35), false, 4.0)
	draw_rect(panel.grow(-1.0), BORDER_COLOR, false, 1.5)
	if _font == null:
		return
	# North indicator, top-right.
	var n := Vector2(size.x - 30.0, 24.0)
	draw_colored_polygon(PackedVector2Array([
		n + Vector2(0.0, -9.0), n + Vector2(4.5, 2.0),
		n + Vector2(0.0, -1.0), n + Vector2(-4.5, 2.0),
	]), MUTED_COLOR)
	draw_string(_font, n + Vector2(-6.0, 22.0), "N", HORIZONTAL_ALIGNMENT_LEFT,
		-1, 13, MUTED_COLOR)
	# Scale bar, bottom-left.
	var max_px := clampf(size.x * 0.18, 80.0, 180.0)
	var max_m := max_px / maxf(_scale, 0.000001) * METERS_PER_WORLD_PX
	var nice := [1, 2, 5, 10, 20, 50, 100, 200, 250, 500, 1000, 2000, 5000, 10000, 20000]
	var meters := 1
	for m in nice:
		if float(m) <= max_m:
			meters = int(m)
		else:
			break
	var px := float(meters) / METERS_PER_WORLD_PX * _scale
	var base := Vector2(18.0, size.y - 18.0)
	# A dark plate keeps the tiny label readable over bright roadway/concrete.
	draw_rect(Rect2(base + Vector2(-6.0, -21.0), Vector2(px + 12.0, 28.0)),
		Color(0.0, 0.0, 0.0, 0.24), true)
	draw_line(base, base + Vector2(px, 0.0), MUTED_COLOR, 2.0)
	draw_line(base + Vector2(0.0, -4.0), base + Vector2(0.0, 4.0),
		MUTED_COLOR, 1.5)
	draw_line(base + Vector2(px, -4.0), base + Vector2(px, 4.0),
		MUTED_COLOR, 1.5)
	var label := "%d m" % meters if meters < 1000 else "%.0f km" % (meters / 1000.0)
	draw_string(_font, base + Vector2(0.0, -8.0), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12, MUTED_COLOR)
