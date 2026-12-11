extends Control
## Top-right player HP bar.
##
## A plain HUD Control (mouse-ignore) in Main's HUD CanvasLayer. It binds to
## the live Player and mirrors `my_hp / max_hp`; player.gd emits `hp_changed`
## on every harm, so the bar also updates for damage that does not go through
## the HUD (hostile pedestrians, car impacts). The fill eases toward the new
## value so a hit reads as a drain instead of a jump.
##
## Just the track and fill: green #35824e on dark red #823535, no caption,
## number or backing plate.

const MARGIN := Vector2(18.0, 18.0)
const BAR_SIZE := Vector2(240.0, 18.0)
const FILL_COLOR := Color("#35824e")
const TRACK_COLOR := Color("#823535")
const BORDER_COLOR := Color(0.02, 0.03, 0.04, 0.85)
const FILL_RATE := 20.0 # HP per second the live fill chases

var player: Node = null
var _hp := 10
var _max_hp := 10
var _shown_hp := 10.0 # eased value drawn as the green fill


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	get_viewport().size_changed.connect(_on_viewport_resized)


func bind(player_node: Node) -> void:
	player = player_node
	if player != null and is_instance_valid(player):
		if player.has_signal("hp_changed") \
				and not player.is_connected("hp_changed",
					Callable(self, "_on_hp_changed")):
			player.connect("hp_changed", Callable(self, "_on_hp_changed"))
		_read_player()


func _read_player() -> void:
	if player == null or not is_instance_valid(player):
		return
	var hp: Variant = player.get("my_hp")
	var max_hp: Variant = player.get("max_hp")
	if hp != null and max_hp != null:
		_max_hp = maxi(int(max_hp), 1)
		_hp = clampi(int(hp), 0, _max_hp)
		_shown_hp = float(_hp)
		queue_redraw()


func _on_hp_changed(hp: int, max_hp: int) -> void:
	_max_hp = maxi(max_hp, 1)
	_hp = clampi(hp, 0, _max_hp)
	queue_redraw()


func _on_viewport_resized() -> void:
	queue_redraw()


func _process(delta: float) -> void:
	var target := float(_hp)
	if not is_equal_approx(_shown_hp, target):
		_shown_hp = move_toward(_shown_hp, target, FILL_RATE * delta)
		queue_redraw()


func _draw() -> void:
	var track := Rect2(
		Vector2(size.x - MARGIN.x - BAR_SIZE.x, MARGIN.y), BAR_SIZE)
	draw_rect(track, TRACK_COLOR)
	var frac := clampf(_shown_hp / float(maxi(_max_hp, 1)), 0.0, 1.0)
	if frac > 0.0:
		draw_rect(Rect2(track.position,
			Vector2(BAR_SIZE.x * frac, BAR_SIZE.y)), FILL_COLOR)
	draw_rect(track, BORDER_COLOR, false, 2.0)
