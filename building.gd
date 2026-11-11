extends StaticBody2D
## 2D collision footprint for a city building.
## The visible mesh is a genuine 3D box built by city_3d.gd
## (same position/footprint, real height + sun shadows).
## This node draws nothing so it never covers the 3D view.

@export var size: Vector2 = Vector2(220, 160):
	set(v):
		size = v
		_rebuild()
@export var height: float = 250.0:
	set(v):
		height = v
@export var base_color: Color = Color(0.55, 0.56, 0.6):
	set(v):
		base_color = v
## Custom outline (local to the node, XY plane). Empty = plain rect `size`.
## Set via setup_poly(); city.gd stores world-space points and converts.
var points: PackedVector2Array = PackedVector2Array()

var _collision: CollisionShape2D
var _poly_collision: CollisionPolygon2D


func _ready() -> void:
	_rebuild()


func setup(p_size: Vector2, p_height: float, p_color: Color) -> void:
	size = p_size
	height = p_height
	base_color = p_color
	points = PackedVector2Array()
	_rebuild()


## Custom polygon footprint. `p_local` is relative to the node origin.
func setup_poly(p_local: PackedVector2Array, p_height: float, p_color: Color) -> void:
	points = p_local
	# Keep a bounding-box size so legacy readers still see a footprint.
	if p_local.size() >= 3:
		var r := Rect2(p_local[0], Vector2.ZERO)
		for q in p_local:
			r = r.expand(q)
		size = r.size
	height = p_height
	base_color = p_color
	_rebuild()


func _rebuild() -> void:
	if not is_inside_tree():
		return
	if points.size() >= 3:
		if _poly_collision == null:
			_poly_collision = CollisionPolygon2D.new()
			add_child(_poly_collision)
		if _collision != null and is_instance_valid(_collision):
			_collision.queue_free()
			_collision = null
		_poly_collision.polygon = points
		_poly_collision.position = Vector2.ZERO
		return
	if _poly_collision != null and is_instance_valid(_poly_collision):
		_poly_collision.queue_free()
		_poly_collision = null
	if _collision == null:
		_collision = CollisionShape2D.new()
		add_child(_collision)
	var rect := RectangleShape2D.new()
	rect.size = size
	_collision.shape = rect
	_collision.position = Vector2.ZERO
