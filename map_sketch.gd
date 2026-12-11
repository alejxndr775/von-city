extends RefCounted
## Geometry helpers shared by the HUD minimap and the full pause map.
##
## Both controls draw the same cached city data (island/beach outlines, road
## centerlines, building footprints) into a smaller panel, so they need the
## same AABB pre-test, Liang-Barsky segment clip and Sutherland-Hodgman polygon
## clip. Keeping them here means the two maps stay visually consistent and a
## fix to the clipping math lands in both.

static func bounds_of(pts: PackedVector2Array) -> Rect2:
	if pts.is_empty():
		return Rect2()
	var r := Rect2(pts[0], Vector2.ZERO)
	for p in pts:
		r = r.expand(p)
	return r


static func simplified(src: PackedVector2Array, step: int) -> PackedVector2Array:
	if src.size() <= step:
		return src
	var out := PackedVector2Array()
	var i := 0
	while i < src.size():
		out.append(src[i])
		i += step
	return out


## Liang-Barsky segment clip against a screen-space rect. Returns the clipped
## endpoints as (x0, y0, x1, y1), or a 1e30 sentinel when the segment misses
## the panel entirely. A Vector4 keeps this allocation-free in the per-frame
## road pass.
static func clip_segment(a: Vector2, b: Vector2, r: Rect2) -> Vector4:
	var d := b - a
	var t0 := 0.0
	var t1 := 1.0
	for i in range(4):
		var p := 0.0
		var q := 0.0
		match i:
			0:
				p = -d.x
				q = a.x - r.position.x
			1:
				p = d.x
				q = r.end.x - a.x
			2:
				p = -d.y
				q = a.y - r.position.y
			_:
				p = d.y
				q = r.end.y - a.y
		if absf(p) < 0.000001:
			if q < 0.0:
				return Vector4(1e30, 1e30, 1e30, 1e30)
		else:
			var t := q / p
			if p < 0.0:
				if t > t1:
					return Vector4(1e30, 1e30, 1e30, 1e30)
				if t > t0:
					t0 = t
			else:
				if t < t0:
					return Vector4(1e30, 1e30, 1e30, 1e30)
				if t < t1:
					t1 = t
	var p0 := a + d * t0
	var p1 := a + d * t1
	return Vector4(p0.x, p0.y, p1.x, p1.y)


## Sutherland-Hodgman clip of a polygon against a screen-space rect. Used for
## the island/beach fills and buildings that straddle the panel edge.
static func clip_polygon(poly: PackedVector2Array, r: Rect2) -> PackedVector2Array:
	var output := poly
	for edge in range(4):
		var input := output
		output = PackedVector2Array()
		if input.is_empty():
			break
		var prev := input[input.size() - 1]
		var prev_in := _inside_rect(prev, r, edge)
		for i in range(input.size()):
			var cur := input[i]
			var cur_in := _inside_rect(cur, r, edge)
			if cur_in:
				if not prev_in:
					output.append(_edge_cross(prev, cur, r, edge))
				output.append(cur)
			elif prev_in:
				output.append(_edge_cross(prev, cur, r, edge))
			prev = cur
			prev_in = cur_in
	return output


static func _inside_rect(p: Vector2, r: Rect2, edge: int) -> bool:
	match edge:
		0:
			return p.x >= r.position.x
		1:
			return p.x <= r.end.x
		2:
			return p.y >= r.position.y
		_:
			return p.y <= r.end.y


static func _edge_cross(a: Vector2, b: Vector2, r: Rect2, edge: int) -> Vector2:
	var d := b - a
	match edge:
		0:
			return Vector2(r.position.x, a.y + d.y * (r.position.x - a.x) / d.x)
		1:
			return Vector2(r.end.x, a.y + d.y * (r.end.x - a.x) / d.x)
		2:
			return Vector2(a.x + d.x * (r.position.y - a.y) / d.y, r.position.y)
		_:
			return Vector2(a.x + d.x * (r.end.y - a.y) / d.y, r.end.y)
