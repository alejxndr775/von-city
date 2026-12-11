extends Control
## Full-screen death overlay.
##
## Main adds this after the pause menu so it draws above every other HUD layer
## when the player's HP reaches zero. It binds to the Player's `died` signal,
## picks one of the canned sign-off lines, and offers a PLAY AGAIN button that
## returns to the title screen (which rebuilds the city and starts a fresh run).
##
## The overlay does not pause the SceneTree: traffic and pedestrians keep
## living behind the dim backdrop, while the player is parked by player.gd's
## dead branch. PLAY AGAIN / Enter / Space respawns the player at the run's
## spawn point without reloading the city (see player.gd `respawn`).

const HudFont := preload("res://assets/fonts/Rubik-VariableFont_wght.ttf")
const WGHT_TAG := 0x77676874
const TITLE_SCENE := "res://title_screen.tscn"

const PHRASES := [
	"It's over!",
	"That's a wrap!",
	"And cut!",
	"Finished!",
	"End of the road!",
	"That's all she wrote!",
	"Time's up!",
	"Dead end!",
	"Show's over!",
	"Better luck next time!",
	"\"Our time has passed, Miguel.\"",
	"YOU DIED",
]

const ACCENT := Color("#823535")
const TEXT_COLOR := Color(0.95, 0.95, 0.93)
const MUTED_COLOR := Color(0.72, 0.75, 0.78)
const BACKDROP := Color(0.015, 0.022, 0.028, 0.84)

var _phrase: Label
var _button: Button
var _caption: Label
var _player: Node = null
var _restarting := false
var _hiding := false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	process_mode = Node.PROCESS_MODE_ALWAYS
	visible = false
	_build_ui()
	_fit_ui()
	get_viewport().size_changed.connect(_fit_ui)


## Hook the overlay to the player whose `died` signal raises it.
func bind(player_node: Node) -> void:
	_player = player_node
	if _player != null and is_instance_valid(_player):
		if _player.has_signal("died") \
				and not _player.is_connected("died",
					Callable(self, "_on_player_died")):
			_player.connect("died", Callable(self, "_on_player_died"))
		if _player.has_signal("respawned") \
				and not _player.is_connected("respawned",
					Callable(self, "_on_player_respawned")):
			_player.connect("respawned",
				Callable(self, "_on_player_respawned"))


func _on_player_died() -> void:
	if visible or _hiding:
		return
	_phrase.text = PHRASES[randi() % PHRASES.size()]
	visible = true
	modulate.a = 0.0
	_button.disabled = false
	_restarting = false
	var tween := create_tween()
	tween.tween_property(self, "modulate:a", 1.0, 0.28)
	_button.grab_focus()


func _on_player_respawned() -> void:
	# player.respawn() emits this after restoring HP/input; fade the overlay
	# out and hand the frame back. Runs synchronously from _restart, so the
	# fade starts while the respawn teleport is already done.
	if not visible or _hiding:
		return
	_hiding = true
	_restarting = true
	var tween := create_tween()
	tween.tween_property(self, "modulate:a", 0.0, 0.22)
	tween.tween_callback(_finish_hide)


func _finish_hide() -> void:
	visible = false
	modulate.a = 1.0
	_hiding = false
	_restarting = false
	_button.disabled = false


func _input(event: InputEvent) -> void:
	if not visible or _restarting:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		var key := (event as InputEventKey).physical_keycode
		if key == KEY_ENTER or key == KEY_KP_ENTER or key == KEY_SPACE:
			_restart()
			get_viewport().set_input_as_handled()


func _restart() -> void:
	if _restarting:
		return
	# Normal path: respawn in place at the run's spawn point (no city reload).
	if _player != null and is_instance_valid(_player) \
			and _player.has_method("respawn"):
		_restarting = true
		_button.disabled = true
		_player.call("respawn")
		return
	# Fallback (player gone): return to the title screen.
	_restarting = true
	_button.disabled = true
	var tree := get_tree()
	if tree == null:
		return
	var err := tree.change_scene_to_file(TITLE_SCENE)
	if err != OK:
		_restarting = false
		_button.disabled = false


# ---------------------------------------------------------------- UI

func _build_ui() -> void:
	var backdrop := ColorRect.new()
	backdrop.color = BACKDROP
	backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(backdrop)

	var center := CenterContainer.new()
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 14)
	center.add_child(box)

	_caption = Label.new()
	_caption.text = "GAME OVER"
	_caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_caption.add_theme_font_override("font", _font_weight(600))
	_caption.add_theme_font_size_override("font_size", 15)
	_caption.add_theme_color_override("font_color", Color(0.72, 0.34, 0.34))
	box.add_child(_caption)

	_phrase = Label.new()
	_phrase.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_phrase.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_phrase.add_theme_font_override("font", _font_weight(700))
	_phrase.add_theme_font_size_override("font_size", 64)
	_phrase.add_theme_color_override("font_color", TEXT_COLOR)
	box.add_child(_phrase)

	var rule_center := CenterContainer.new()
	rule_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rule_center.add_child(_rule())
	box.add_child(rule_center)

	var button_center := CenterContainer.new()
	button_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_button = Button.new()
	_button.text = "PLAY AGAIN"
	_button.focus_mode = Control.FOCUS_ALL
	_button.custom_minimum_size = Vector2(240.0, 52.0)
	_button.add_theme_font_override("font", _font_weight(700))
	_button.add_theme_font_size_override("font_size", 20)
	_button.add_theme_color_override("font_color", TEXT_COLOR)
	_button.add_theme_color_override("font_hover_color", Color.WHITE)
	_button.add_theme_color_override("font_pressed_color", Color.WHITE)
	_button.add_theme_color_override("font_focus_color", Color.WHITE)
	_button.add_theme_stylebox_override("normal", _button_box(0.10, 0.11, 0.12))
	_button.add_theme_stylebox_override("hover", _button_box(0.16, 0.17, 0.18))
	_button.add_theme_stylebox_override("pressed", _button_box(0.06, 0.065, 0.07))
	_button.add_theme_stylebox_override("focus",
		_button_box(0.16, 0.17, 0.18))
	_button.pressed.connect(_restart)
	button_center.add_child(_button)
	box.add_child(button_center)

	var hint := Label.new()
	hint.text = "ENTER"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_override("font", _font_weight(400))
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", MUTED_COLOR)
	box.add_child(hint)


func _rule() -> ColorRect:
	var rule := ColorRect.new()
	rule.color = ACCENT
	rule.custom_minimum_size = Vector2(120.0, 3.0)
	rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return rule


func _button_box(r: float, g: float, b: float) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = Color(r, g, b, 0.96)
	box.border_color = ACCENT
	box.set_border_width_all(2)
	box.set_corner_radius_all(4)
	box.content_margin_left = 26.0
	box.content_margin_right = 26.0
	box.content_margin_top = 12.0
	box.content_margin_bottom = 12.0
	return box


static func _font_weight(weight: int) -> FontVariation:
	var f := FontVariation.new()
	f.base_font = HudFont
	f.variation_opentype = {WGHT_TAG: weight}
	return f


func _fit_ui() -> void:
	if _phrase == null:
		return
	var vp := get_viewport_rect().size
	var phrase_size := clampi(int(minf(vp.x * 0.075, vp.y * 0.12)), 30, 78)
	_phrase.add_theme_font_size_override("font_size", phrase_size)
	_phrase.custom_minimum_size.x = clampf(vp.x * 0.78, 240.0, 900.0)
	if _button != null:
		_button.custom_minimum_size = Vector2(
			clampf(vp.x * 0.22, 190.0, 280.0), 52.0)
