extends StaticBody2D
## 2D collision footprint for a slice-stacked prop.
## Port of ObjectEditor.sprite3 (`3D Props` sprite, `render` custom block):
## each object is a Scratch clone holding id/x/y/zOff/detail/modelScale plus
## a `myData` list of costume slices bottom->top (see
## res://assets/objects/palmtree.txt, an export of that list for id="palmtree").
## On `renderProps` broadcast every clone stamps its slices with growing size
## and a parallax offset; here the visible stack is built as genuine 3D quads
## by city_3d.gd, so this node only owns the trunk footprint the 2D player
## collides with (same split as building.gd: invisible 2D body, 3D mesh in
## city_3d.gd). Footprint matches the 3D trunk collider 1:1.

@export var object_id: String = "palmtree":
	set(v):
		object_id = v
@export var trunk_radius: float = 35.0:
	set(v):
		trunk_radius = v
		_rebuild()
## Yaw in degrees around Y (used by city_3d.gd for the 3D mesh).
## Circle footprints ignore it; rect footprints rotate with it (the 2D
## node turns by -rot so the rect long axis matches the 3D panel: 3D yaw
## th maps local +X to (cos th, -sin th) in 2D x/y<=z, i.e. 2D rot -th).
var rot_deg: float = 0.0
## Optional rect footprint (Vector2.ZERO = trunk circle). Set for panel
## props like the stop sign so the player collides with the visible face,
## not just the pole.
var foot: Vector2 = Vector2.ZERO

# Slice keys bottom->top, e.g. ["pt-1", ..., "pt-5"]. Kept for city_3d.gd,
# which maps each key to res://assets/objects/<key>.svg.
var slices: Array = []

var _collision: CollisionShape2D
## Prop types a fast car can flatten. Streetlights, utility poles and the upright
## panel signs share the same knock-over path (see car.gd _try_knock_prop); palms
## / lamps stay solid. Keep in sync with city.gd PROP_TYPES and the city_3d.gd
## fallen-prop branches.
const KNOCKABLE_IDS: Array = [
	"streetlight",
	"utilitypole",
	"stopsign", "yieldsign", "speed25", "speed35",
	"onewaysign", "donotenter", "keepright",
]
## Set once a knockable prop has been flattened by a fast car. The visible
## part is replaced by City3D's fallen version and the 2D footprint is retired
## so the wreck no longer blocks traffic. Persisted through City.to_dict().
var knocked: bool = false


func _ready() -> void:
	_rebuild()


func setup(p_id: String, p_slices: Array, p_radius: float, p_rot: float = 0.0,
		p_foot: Vector2 = Vector2.ZERO) -> void:
	object_id = p_id
	slices = p_slices.duplicate()
	trunk_radius = p_radius
	rot_deg = fposmod(p_rot, 360.0)
	foot = p_foot
	_rebuild()


func set_rot(p_rot: float) -> void:
	rot_deg = fposmod(p_rot, 360.0)
	_rebuild()


## Layer / data setters for the prop previewer editor (map_editor.gd).
## Slices are visual-only here (city_3d.gd reads them from city.gd);
## radius / foot drive the 2D collider via _rebuild().
func set_slices(p_slices: Array) -> void:
	slices = p_slices.duplicate()


func set_trunk_radius(p_radius: float) -> void:
	trunk_radius = maxf(5.0, p_radius)


func set_footprint(p_foot: Vector2) -> void:
	foot = Vector2(maxf(0.0, p_foot.x), maxf(0.0, p_foot.y))
	_rebuild()


func _rebuild() -> void:
	if not is_inside_tree():
		return
	if _collision == null:
		_collision = CollisionShape2D.new()
		add_child(_collision)
	if foot.x > 0.0 and foot.y > 0.0:
		var rect := RectangleShape2D.new()
		rect.size = foot
		_collision.shape = rect
		rotation = deg_to_rad(-rot_deg)
	else:
		var circle := CircleShape2D.new()
		circle.radius = trunk_radius
		_collision.shape = circle
		rotation = 0.0
	_collision.position = Vector2.ZERO
	_collision.disabled = knocked


## Streetlights, utility poles and sign panels are the props a fast car can
## flatten (see car.gd _try_knock_prop). Everything else stays a solid little
## post. Already-down props still answer true so a second car in the same
## physics flush drives through the one-frame-deferred collision retire.
func can_knock_over() -> bool:
	return KNOCKABLE_IDS.has(object_id)


## Collapse this prop. The car only calls this above its own speed gate, so a
## slow nudge still behaves like an ordinary wall. Returns true once the prop
## is down (or was already), which tells the caller it may keep rolling.
func knock_over(velocity: Vector2) -> bool:
	if not KNOCKABLE_IDS.has(object_id):
		return false
	if knocked:
		return true
	knocked = true
	_set_collision_disabled(true)
	var city := get_parent()
	if city != null and city.has_method("knock_prop_over"):
		city.call("knock_prop_over", self, velocity)
	return true


## Restore/disable the footprint without going through a rebuild (used when a
## fallen prop is loaded from a save).
func set_knocked(value: bool) -> void:
	knocked = value
	_set_collision_disabled(knocked)


func _set_collision_disabled(value: bool) -> void:
	if _collision == null:
		return
	# The car is still inside the physics flush that reported this contact;
	# defer the shape change so the server is not mutated mid-query.
	_collision.set_deferred("disabled", value)
