extends Control
## Standalone startup scene: light so it appears instantly.
## Plays the black-background godot splash fade, then shows a
## minimal title screen (game logo + Start button).
##
## The game scene (main.tscn) is instantiated under the tree root when Start
## is pressed, but the title screen stays on top and keeps the keyboard until
## the city build reports ready (main.gd `game_ready`). The heavy city build
## is staged across frames by city_3d.gd, and its `build_progress` feed drives
## the bar below the logo. This replaces the old hand-over, which switched
## scenes as soon as the .tscn resource loaded and left the player staring at
## an empty sky for the whole build.
##
## The Settings panel exposes the performance presets plus one generated row
## per QualitySettings.KNOBS entry, so any profile value can be overridden
## before the city builds; the rows and persistence live in quality.gd.

const MAIN_SCENE := "res://main.tscn"

@export var splash_fade_in := 1.2
@export var splash_hold := 0.5
@export var splash_fade_out := 0.6
@export var splash_width_fraction := 0.7
@export var title_logo_fraction := 0.5
@export var credit_hold := 4.0
@export var credit_fade := 1.0
@export var credit_slide := 0.9

@onready var splash_center: CenterContainer = $Layer/SplashCenter
@onready var splash_logo: TextureRect = $Layer/SplashCenter/SplashVBox/SplashLogo
@onready var made_with: Label = $Layer/SplashCenter/SplashVBox/MadeWith
@onready var title_center: CenterContainer = $Layer/TitleCenter
@onready var game_logo: TextureRect = $Layer/TitleCenter/VBox/GameLogo
@onready var start_button: Button = $Layer/TitleCenter/VBox/StartButton
@onready var settings_button: Button = $Layer/TitleCenter/VBox/SettingsButton
@onready var loading_bar: ProgressBar = $Layer/TitleCenter/VBox/LoadingBar
@onready var status_label: Label = $Layer/TitleCenter/VBox/StatusLabel
@onready var settings_scrim: ColorRect = $Layer/SettingsScrim
@onready var settings_center: CenterContainer = $Layer/SettingsCenter
@onready var settings_panel: PanelContainer = $Layer/SettingsCenter/Panel
@onready var profile_buttons: GridContainer = $Layer/SettingsCenter/Panel/VBox/Profiles
@onready var detected_label: Label = $Layer/SettingsCenter/Panel/VBox/Detected
@onready var description_label: Label = $Layer/SettingsCenter/Panel/VBox/Description
@onready var tweaks_scroll: ScrollContainer = $Layer/SettingsCenter/Panel/VBox/TweaksScroll
@onready var tweaks_box: VBoxContainer = $Layer/SettingsCenter/Panel/VBox/TweaksScroll/Tweaks
@onready var reset_button: Button = $Layer/SettingsCenter/Panel/VBox/Buttons/ResetButton
@onready var close_button: Button = $Layer/SettingsCenter/Panel/VBox/Buttons/CloseButton
@onready var music: AudioStreamPlayer = $Music
@onready var music_credit: HBoxContainer = $Layer/MusicCredit
@onready var credit_icon: TextureRect = $Layer/MusicCredit/CreditIcon
@onready var credit_label: Label = $Layer/MusicCredit/CreditLabel

## One-line explanation of each profile, shown under the preset buttons.
const PROFILE_TEXT := {
	"auto": "Picks a profile from this machine's graphics card, core count and memory.",
	"low": "Chromebook / integrated graphics: 60% render scale, cheapest shaders, no sun shadows, lighter traffic and lights.",
	"medium": "Modest dedicated or mid-range integrated GPU: 85% render scale, reduced shadows and traffic.",
	"high": "Full authored look: native resolution, full shadows, sprite rim lights, full traffic and effects.",
	"extreme": "Highest budgets above High: 4096 shadows, denser foliage, more lights and traffic. The warm grade is on every tier. Needs a strong discrete GPU.",
}

var _profile_buttons: Array[Button] = []
## Built from QualitySettings.KNOBS, so the menu always exposes exactly the
## knobs the profiles define. key -> control / row label / value label.
var _knob_controls: Dictionary = {}
var _knob_labels: Dictionary = {}
var _knob_value_labels: Dictionary = {}
## Guards the refresh pass from re-triggering control signals.
var _refreshing := false
var _loading := false
var _handover := false
var _main: Node = null
var _load_progress: Array = []
var _splash_tween: Tween
var _splash_done := false


## Before the first frame so the title is never briefly drawn at the profile's
## reduced render scale: the menu stays crisp, and the game applies the scale
## when Start is pressed.
func _enter_tree() -> void:
	QualitySettings.set_render_scale_suspended(true)


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	title_center.visible = false
	status_label.text = ""
	settings_scrim.hide()
	settings_center.hide()
	_fit_all()
	get_viewport().size_changed.connect(_fit_all)
	start_button.pressed.connect(_on_start_pressed)
	settings_button.pressed.connect(_open_settings)
	close_button.pressed.connect(_close_settings)
	reset_button.pressed.connect(_on_reset_pressed)
	for b in profile_buttons.get_children():
		var btn := b as Button
		if btn == null:
			continue
		var key := String(btn.name).to_lower()
		btn.pressed.connect(_on_profile_pressed.bind(key))
		_profile_buttons.append(btn)
	_build_tweaks()
	_refresh_settings()
	var mp3 := music.stream as AudioStreamMP3
	if mp3:
		mp3.loop = true
	music.play()
	# Credit text matches the icon's vertical height; gap is 2x (16px).
	credit_label.add_theme_font_size_override("font_size", int(credit_icon.custom_minimum_size.y))
	_play_splash()


func _unhandled_input(event: InputEvent) -> void:
	if settings_center.visible:
		# Esc / Back closes the panel instead of skipping anything.
		if event.is_action_pressed("ui_cancel"):
			_close_settings()
			get_viewport().set_input_as_handled()
		return
	if _splash_done or _loading or _handover:
		return
	var skip := false
	if event is InputEventKey and event.pressed and not event.echo:
		skip = true
	elif event is InputEventMouseButton and event.pressed:
		skip = true
	elif event is InputEventScreenTouch and event.pressed:
		skip = true
	if skip:
		_show_title()


# ---------------------------------------------------------------- settings menu

func _open_settings() -> void:
	if _loading or _handover:
		return
	_refresh_settings()
	settings_scrim.show()
	settings_center.show()
	var current := _current_button()
	if current != null:
		current.grab_focus()
	else:
		close_button.grab_focus()


func _close_settings() -> void:
	settings_center.hide()
	settings_scrim.hide()
	if settings_button.visible and not settings_button.disabled:
		settings_button.grab_focus()


func _on_profile_pressed(key: String) -> void:
	# Picking a profile means "use this preset": QualitySettings clears the
	# individual edits so the menu shows that profile's real defaults.
	QualitySettings.set_choice(key)
	_refresh_settings()


func _on_reset_pressed() -> void:
	QualitySettings.clear_overrides()
	_refresh_settings()


func _current_button() -> Button:
	for b in _profile_buttons:
		if String(b.name).to_lower() == QualitySettings.choice:
			return b
	return null


# ---------------------------------------------------------------- custom knobs
# The rows are generated from QualitySettings.KNOBS rather than laid out by
# hand in the .tscn, so every knob a profile defines is automatically editable
# here and the ranges/labels cannot drift from quality.gd.

func _build_tweaks() -> void:
	for key in QualitySettings.KNOBS:
		var spec: Dictionary = QualitySettings.KNOBS[key]
		var row := HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_theme_constant_override("separation", 10)

		var label := Label.new()
		label.text = String(spec.get("label", key))
		label.tooltip_text = label.text
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		label.add_theme_font_size_override("font_size", 14)
		row.add_child(label)
		_knob_labels[key] = label

		var kind := String(spec.get("kind", "float"))
		match kind:
			"bool":
				var check := CheckButton.new()
				check.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				check.toggled.connect(_on_knob_toggled.bind(key))
				row.add_child(check)
				_knob_controls[key] = check
			"option":
				var picker := OptionButton.new()
				picker.custom_minimum_size.x = 128
				var options: Array = spec.get("options", [])
				for i in options.size():
					picker.add_item(String(options[i][0]), i)
				picker.item_selected.connect(_on_knob_option.bind(key))
				row.add_child(picker)
				_knob_controls[key] = picker
			_:
				var slider := HSlider.new()
				slider.custom_minimum_size.x = 110
				slider.min_value = float(spec.get("min", 0.0))
				slider.max_value = float(spec.get("max", 1.0))
				slider.step = float(spec.get("step", 1.0))
				slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				slider.value_changed.connect(_on_knob_slider.bind(key))
				row.add_child(slider)
				var value_label := Label.new()
				value_label.custom_minimum_size.x = 44
				value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
				value_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
				value_label.add_theme_font_size_override("font_size", 13)
				row.add_child(value_label)
				_knob_controls[key] = slider
				_knob_value_labels[key] = value_label
		tweaks_box.add_child(row)


func _on_knob_toggled(on: bool, key: String) -> void:
	if _refreshing:
		return
	QualitySettings.set_override(key, on)
	_refresh_settings()


func _on_knob_slider(value: float, key: String) -> void:
	if _refreshing:
		return
	var spec: Dictionary = QualitySettings.KNOBS[key]
	var v: Variant = value
	if String(spec.get("kind", "")) == "int":
		v = int(round(value))
	QualitySettings.set_override(key, v)
	_refresh_settings()


func _on_knob_option(index: int, key: String) -> void:
	if _refreshing:
		return
	var spec: Dictionary = QualitySettings.KNOBS[key]
	var options: Array = spec.get("options", [])
	if index < 0 or index >= options.size():
		return
	QualitySettings.set_override(key, options[index][1])
	_refresh_settings()


func _format_knob_value(key: String, value: Variant) -> String:
	var spec: Dictionary = QualitySettings.KNOBS[key]
	if String(spec.get("format", "")) == "percent":
		return "%d%%" % int(round(float(value) * 100.0))
	return str(int(round(float(value)))) + String(spec.get("unit", ""))


func _refresh_settings() -> void:
	_refreshing = true
	for b in _profile_buttons:
		b.button_pressed = String(b.name).to_lower() == QualitySettings.choice
	# Pressing a toggle button does not emit `pressed` in every theme state, so
	# keep the radio state authoritative from the saved choice.
	detected_label.text = "Detected: %s · %d cores · %d MB RAM — Auto picks %s." % [
		_gpu_name(), OS.get_processor_count(), _ram_mb(),
		QualitySettings.PRESET_NAMES[QualitySettings.auto_preset()].capitalize()]
	var forced := QualitySettings.cli_choice()
	if forced != "":
		detected_label.text += " Command line forces %s this run." % forced.capitalize()

	var snapshot := QualitySettings.settings_snapshot()
	for key in _knob_controls:
		var spec: Dictionary = QualitySettings.KNOBS[key]
		var value: Variant = snapshot.get(key)
		match String(spec.get("kind", "")):
			"bool":
				(_knob_controls[key] as CheckButton).set_pressed_no_signal(bool(value))
			"option":
				var picker := _knob_controls[key] as OptionButton
				var options: Array = spec.get("options", [])
				for i in options.size():
					if int(options[i][1]) == int(value):
						picker.select(i)
						break
			_:
				(_knob_controls[key] as Range).set_value_no_signal(float(value))
				if _knob_value_labels.has(key):
					(_knob_value_labels[key] as Label).text = _format_knob_value(key, value)
		# Amber marks a value the player has edited away from the profile.
		var edited := QualitySettings.is_overridden(key)
		var tint := Color(0.96, 0.74, 0.26) if edited else Color(0.88, 0.9, 0.94)
		(_knob_labels[key] as Label).add_theme_color_override("font_color", tint)
		if _knob_value_labels.has(key):
			(_knob_value_labels[key] as Label).add_theme_color_override(
				"font_color", tint if edited else Color(0.7, 0.74, 0.8))

	var text := String(PROFILE_TEXT.get(QualitySettings.choice, ""))
	if QualitySettings.has_overrides():
		var base := "Auto (%s)" % QualitySettings.PRESET_NAMES[
			QualitySettings.auto_preset()].capitalize()
		if QualitySettings.choice != "auto":
			base = QualitySettings.choice.capitalize()
		text += "\nCustom settings are overriding the %s preset." % base
	description_label.text = text
	reset_button.disabled = not QualitySettings.has_overrides()
	_refreshing = false


func _gpu_name() -> String:
	var name := RenderingServer.get_video_adapter_name().strip_edges()
	return name if name != "" else "unknown GPU"


func _ram_mb() -> int:
	var mem := OS.get_memory_info()
	return int(float(mem.get("physical", 0)) / 1048576.0)


func _process(_delta: float) -> void:
	if not _loading or _main != null:
		return
	var status := ResourceLoader.load_threaded_get_status(MAIN_SCENE, _load_progress)
	if status == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
		if not _load_progress.is_empty():
			_set_progress(float(_load_progress[0]) * 5.0, "Loading")
		return
	if status == ResourceLoader.THREAD_LOAD_LOADED:
		var packed: PackedScene = ResourceLoader.load_threaded_get(MAIN_SCENE)
		_spawn_game(packed)
		return
	_fail_load()


# ---------------------------------------------------------------- loading
# The game scene is added under the tree root (not as a child of this
# Control) so its world/camera transforms stay independent. The title screen
# lives in a CanvasLayer above it, so the opaque background hides the
# half-built 3D city while the build runs.

func _on_start_pressed() -> void:
	if _loading:
		return
	_loading = true
	settings_button.disabled = true
	settings_button.hide()
	_close_settings()
	# The menu was rendered at native resolution; hand the profile's render
	# scale back before the city builds so the 3D pass starts cheap.
	QualitySettings.set_render_scale_suspended(false)
	start_button.disabled = true
	start_button.hide()
	loading_bar.value = 0.0
	loading_bar.show()
	_set_progress(0.0, "Loading")
	var err := ResourceLoader.load_threaded_request(MAIN_SCENE)
	if err != OK:
		_fail_load()


func _spawn_game(packed: PackedScene) -> void:
	if packed == null:
		_fail_load()
		return
	_main = packed.instantiate()
	if _main == null:
		_fail_load()
		return
	# Keep the title screen covering the game until the city build reports
	# ready. The HUD is a separate CanvasLayer, so hide it explicitly.
	_main.visible = false
	var hud := _main.get_node_or_null("HUD")
	if hud != null:
		hud.visible = false
	# Tell main.gd it is being booted behind the title screen (not by a dev
	# harness such as fps_bench) so it parks player/editor/console input until
	# the hand-over.
	_main.set_meta("loading_gate", true)
	# Connect before add_child so the first staged progress report is caught.
	if _main.has_signal("build_progress"):
		_main.connect("build_progress", _on_game_progress)
	if _main.has_signal("game_ready"):
		_main.connect("game_ready", _on_game_ready)
	# Show "Building city" before add_child: main.tscn's _ready loads the map
	# and spawns the player synchronously, so this frame would otherwise freeze
	# with the bar still at "Loading".
	_set_progress(5.0, "Building city")
	await get_tree().process_frame
	if _main == null or not is_instance_valid(_main):
		return
	get_tree().root.add_child(_main)
	if not _main.has_signal("game_ready"):
		_on_game_ready()


func _on_game_progress(ratio: float, label: String) -> void:
	if _handover:
		return
	_set_progress(5.0 + clampf(ratio, 0.0, 1.0) * 94.0, label)


func _on_game_ready() -> void:
	if _handover:
		return
	_handover = true
	_loading = false
	_set_progress(100.0, "Ready")
	# Let the full bar paint, then fade the title track so it does not cut
	# out mid-note when this scene is released.
	var fade := create_tween()
	fade.tween_property(music, "volume_db", -40.0, 0.45)
	await fade.finished
	if _main == null or not is_instance_valid(_main):
		return
	_main.visible = true
	var hud := _main.get_node_or_null("HUD")
	if hud != null:
		hud.visible = true
	var tree := get_tree()
	if tree == null:
		return
	# main.tscn is already instantiated and fully built: adopt that instance
	# as the current scene instead of asking the SceneTree to build a second
	# copy of the whole city.
	tree.current_scene = _main
	_main = null
	queue_free()


func _set_progress(pct: float, label: String) -> void:
	loading_bar.value = clampf(pct, 0.0, 100.0)
	status_label.text = "%s... %d%%" % [label, int(loading_bar.value)]


func _fail_load() -> void:
	_loading = false
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
		_main = null
	loading_bar.hide()
	status_label.text = "Failed to load. Retry?"
	# Back to the crisp title so the menu is readable while retrying.
	QualitySettings.set_render_scale_suspended(true)
	start_button.disabled = false
	start_button.show()
	settings_button.disabled = false
	settings_button.show()


# ---------------------------------------------------------------- splash / title

func _fit_all() -> void:
	_fit_logo(splash_logo, splash_width_fraction, 0.8)
	_fit_logo(game_logo, title_logo_fraction, 0.4)
	_fit_made_with()
	# Keep the loading bar inside narrow (touch/portrait) viewports.
	var vp_size := get_viewport().get_visible_rect().size
	if is_instance_valid(loading_bar) and vp_size.x > 0.0:
		loading_bar.custom_minimum_size = Vector2(
			minf(360.0, vp_size.x * 0.7), 16.0)
	# Same for the settings panel: it is wider than the logo on small screens.
	if is_instance_valid(settings_panel) and vp_size.x > 0.0:
		settings_panel.custom_minimum_size = Vector2(
			minf(460.0, maxf(280.0, vp_size.x * 0.86)), 0.0)
	# The custom-knob list scrolls, so let it absorb the leftover vertical
	# space instead of pushing the panel off a 768p (or smaller) screen.
	if is_instance_valid(tweaks_scroll) and vp_size.y > 0.0:
		tweaks_scroll.custom_minimum_size = Vector2(
			0.0, clampf(vp_size.y - 460.0, 120.0, 280.0))


func _fit_logo(logo: TextureRect, width_fraction: float, max_h_fraction: float) -> void:
	if not is_instance_valid(logo) or logo.texture == null:
		return
	var vp_size := get_viewport().get_visible_rect().size
	if vp_size.x <= 0.0 or vp_size.y <= 0.0:
		return
	var target_w: float = vp_size.x * width_fraction
	var tex_size: Vector2 = logo.texture.get_size()
	if tex_size.x <= 0.0:
		return
	var target_h: float = target_w * tex_size.y / tex_size.x
	var max_h: float = vp_size.y * max_h_fraction
	if target_h > max_h:
		target_h = max_h
		target_w = target_h * tex_size.x / tex_size.y
	logo.custom_minimum_size = Vector2(target_w, target_h)


func _fit_made_with() -> void:
	# Eyebrow subtext scales with the logo and keeps 1.5x character
	# advance (i.e. 0.5em extra glyph spacing). The label is forced to
	# exactly the logo width so its left-aligned text starts at the
	# same left edge as the logo image.
	if not is_instance_valid(made_with):
		return
	var logo_w: float = splash_logo.custom_minimum_size.x
	if logo_w <= 0.0:
		return
	made_with.custom_minimum_size = Vector2(logo_w, 0.0)
	var font_size := maxi(14, int(logo_w * 0.04))
	made_with.add_theme_font_size_override("font_size", font_size)
	var fv := made_with.get_theme_font("font") as FontVariation
	if fv:
		fv.spacing_glyph = int(font_size * 0.5)


func _fade_music_credit() -> void:
	# Track credit slides in from the left once the title is up,
	# holds, then fades out.
	music_credit.show()
	music_credit.modulate.a = 1.0
	var target_x := music_credit.position.x
	music_credit.position.x = -1000.0
	await get_tree().process_frame
	if not is_instance_valid(music_credit) or not is_inside_tree():
		return
	var slide := create_tween()
	slide.tween_property(music_credit, "position:x", target_x, credit_slide).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	var fade := create_tween()
	fade.tween_interval(credit_hold)
	fade.tween_property(music_credit, "modulate:a", 0.0, credit_fade)
	fade.tween_callback(music_credit.hide)


func _play_splash() -> void:
	splash_center.visible = true
	splash_center.modulate.a = 1.0
	splash_logo.modulate.a = 0.0
	made_with.modulate.a = 0.0
	if _splash_tween and _splash_tween.is_valid():
		_splash_tween.kill()
	_splash_tween = create_tween()
	_splash_tween.tween_property(splash_logo, "modulate:a", 1.0, splash_fade_in).set_ease(Tween.EASE_OUT)
	_splash_tween.parallel().tween_property(made_with, "modulate:a", 1.0, splash_fade_in).set_ease(Tween.EASE_OUT)
	_splash_tween.tween_interval(splash_hold)
	_splash_tween.tween_property(splash_center, "modulate:a", 0.0, splash_fade_out)
	_splash_tween.tween_callback(_show_title)


func _show_title() -> void:
	if _splash_done:
		return
	_splash_done = true
	if _splash_tween and _splash_tween.is_valid():
		_splash_tween.kill()
	splash_center.visible = false
	title_center.visible = true
	_fade_music_credit()
	title_center.modulate.a = 0.0
	var tween := create_tween()
	tween.tween_property(title_center, "modulate:a", 1.0, 0.4)
	start_button.grab_focus()
