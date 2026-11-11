extends Control
## Standalone startup scene: light so it appears instantly.
## Plays the black-background godot splash fade, then shows a
## minimal title screen (game logo + Start button).
## The heavy map (main.tscn) only loads after Start is pressed.

const MAIN_SCENE := "res://main.tscn"

@export var splash_fade_in := 1.2
@export var splash_hold := 0.5
@export var splash_fade_out := 0.6
@export var splash_width_fraction := 0.7
@export var title_logo_fraction := 0.5
@export var credit_hold := 4.0
@export var credit_fade := 1.0
@export var credit_slide := 0.9

@onready var splash_center: CenterContainer = $SplashCenter
@onready var splash_logo: TextureRect = $SplashCenter/SplashVBox/SplashLogo
@onready var made_with: Label = $SplashCenter/SplashVBox/MadeWith
@onready var title_center: CenterContainer = $TitleCenter
@onready var game_logo: TextureRect = $TitleCenter/VBox/GameLogo
@onready var start_button: Button = $TitleCenter/VBox/StartButton
@onready var status_label: Label = $TitleCenter/VBox/StatusLabel
@onready var music: AudioStreamPlayer = $Music
@onready var music_credit: HBoxContainer = $MusicCredit
@onready var credit_icon: TextureRect = $MusicCredit/CreditIcon
@onready var credit_label: Label = $MusicCredit/CreditLabel

var _loading := false
var _splash_tween: Tween
var _splash_done := false


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	title_center.visible = false
	status_label.text = ""
	_fit_all()
	get_viewport().size_changed.connect(_fit_all)
	start_button.pressed.connect(_on_start_pressed)
	var mp3 := music.stream as AudioStreamMP3
	if mp3:
		mp3.loop = true
	music.play()
	# Credit text matches the icon's vertical height; gap is 2x (16px).
	credit_label.add_theme_font_size_override("font_size", int(credit_icon.custom_minimum_size.y))
	_play_splash()


func _unhandled_input(event: InputEvent) -> void:
	if _splash_done or _loading:
		return
	var skip := false
	if event is InputEventKey and event.pressed and not event.echo:
		skip = true
	elif event is InputEventMouseButton and event.pressed:
		skip = true
	if skip:
		_show_title()


func _process(_delta: float) -> void:
	if not _loading:
		return
	var status := ResourceLoader.load_threaded_get_status(MAIN_SCENE)
	if status == ResourceLoader.THREAD_LOAD_LOADED:
		_loading = false
		var packed: PackedScene = ResourceLoader.load_threaded_get(MAIN_SCENE)
		if packed:
			get_tree().change_scene_to_packed(packed)
		else:
			status_label.text = "Failed to load. Retry?"
			start_button.disabled = false
	elif status == ResourceLoader.THREAD_LOAD_FAILED or status == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
		_loading = false
		status_label.text = "Failed to load. Retry?"
		start_button.disabled = false


func _fit_all() -> void:
	_fit_logo(splash_logo, splash_width_fraction, 0.8)
	_fit_logo(game_logo, title_logo_fraction, 0.4)
	_fit_made_with()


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


func _on_start_pressed() -> void:
	if _loading:
		return
	_loading = true
	start_button.disabled = true
	status_label.text = "Loading..."
	var err := ResourceLoader.load_threaded_request(MAIN_SCENE)
	if err != OK:
		_loading = false
		status_label.text = "Failed to load. Retry?"
		start_button.disabled = false
