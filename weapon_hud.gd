extends Control
## Weapon switcher flash + hold-Q weapon wheel (HUD Control).
##
## Tap Q to cycle to the next weapon (fists -> pistol -> AK-47 -> dynamite).
## Every real weapon change flashes a bottom-centre black card with the weapon
## icon and name for about a second, so a number-key or gamepad/touch switch is
## readable without looking away from the action.
##
## Hold Q for HOLD_DELAY seconds to open a radial wheel over a blurred,
## slowed-down game (Engine.time_scale, restored on release/close/cancel, with
## a muffling Master-bus lowpass while slow motion lasts). The
## four weapon slots sit at top/right/bottom/left; the pointer direction (or a
## held WASD/arrow/gamepad stick when the mouse is still) picks the sector, the
## centre shows the highlighted weapon and its ammo line, and releasing Q
## selects it. The wheel is deliberately thin over the live frame, matching the
## mockup: a soft blur/dim backdrop, dark ring and gold selection wedge.
##
## Like the pause menu, the blur uses pause_blur.gdshader with
## hint_screen_texture. Q is ignored while the console, map editor, a text
## field, the title loading gate, the pause/death overlays or a car owns input.

const ArchivoFont: Font = preload("res://assets/fonts/Archivo-Variable.ttf")
const BlurShader: Shader = preload("res://pause_blur.gdshader")

const ICONS := {
	"nothing": preload("res://assets/weapons/weapon_icons/fists.svg"),
	"pistol": preload("res://assets/weapons/weapon_icons/starterpistol.svg"),
	"ak-47": preload("res://assets/weapons/weapon_icons/ak.svg"),
	"dynamite": preload("res://assets/weapons/weapon_icons/dynamite.svg"),
}
const SLOT_ORDER: Array[String] = ["nothing", "pistol", "ak-47", "dynamite"]
## Screen-space slot centres in degrees (Godot Y-down): top, right, bottom, left.
const SLOT_ANGLES: Array[float] = [-90.0, 0.0, 90.0, 180.0]
const LABELS := {
	"nothing": "Fists",
	"pistol": "Pistol",
	"ak-47": "AK-47",
	"dynamite": "Dynamite",
}
const AMMO_LINES := {
	"nothing": "MELEE",
	"pistol": "AMMO UNLIMITED",
	"ak-47": "AMMO UNLIMITED",
	"dynamite": "AMMO UNLIMITED",
}

const HOLD_DELAY := 0.22 # seconds before a held Q opens the wheel
const OPEN_TIME := 0.14 # wheel/blur fade-in
const FLASH_TIME := 1.25 # quick-switch card lifetime
const FLASH_FADE_IN := 0.10
const FLASH_FADE_OUT := 0.34
const WHEEL_TIME_SCALE := 0.25 # gameplay slow-down while the wheel is open
const WHEEL_LOWPASS_HZ := 700.0 # slow-motion muffle while the wheel is open
const WHEEL_LOWPASS_RESONANCE := 0.3
const POINTER_MOVE_PX := 6.0 # mouse travel that hands selection to the pointer
const DIR_DEADZONE := 10.0 # pixels of pointer/stick deflection ignored
const BLUR_RADIUS := [12.0, 16.0, 20.0]

const GOLD := Color(1.0, 0.855, 0.33)
const WHITE := Color(0.94, 0.95, 0.97)
const MUTED := Color(0.68, 0.71, 0.76)
const DARK := Color(0.015, 0.019, 0.024, 0.72)
const RIM := Color(0.92, 0.94, 0.97, 0.85)

var player: Node = null
var editor: Node = null
var console: Node = null

var _enabled := true
var _q_held := false
var _q_time := 0.0
var _q_consumed := false
var _wheel_open := false
var _open_t := 0.0
var _selected := "nothing"
var _pointer_used := false
var _pointer_anchor := Vector2.ZERO

var _flash_weapon := ""
var _flash_t := 0.0

var _blur: ColorRect
var _blur_mat: ShaderMaterial
var _band_rect: TextureRect
var _canvas: Control
var _font: FontVariation
var _band_tex: Texture2D
var _last_ms := 0
var _time_scale_applied := false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	process_mode = Node.PROCESS_MODE_ALWAYS
	visible = false
	_last_ms = Time.get_ticks_msec()
	# Archivo variable face at semibold, matching the reference switcher label.
	# `variation_opentype` needs the four-character axis tag as an integer
	# (0x77676874 == "wght"); a String key is silently ignored.
	_font = FontVariation.new()
	_font.base_font = ArchivoFont
	_font.variation_opentype = {0x77676874: 600}
	# Black side-gradient behind the switcher bar: fully opaque right at the
	# bar edge, fading to transparent at the outer ends. The bar covers the
	# middle 2/3 of the band, so each visible side is 1/6 of the texture.
	var band_img := Image.create(256, 1, false, Image.FORMAT_RGBA8)
	var edge := 1.0 / 6.0
	for x in range(256):
		var t := float(x) / 255.0
		var alpha := 0.0
		if t < edge:
			alpha = smoothstep(0.0, 1.0, t / edge)
		elif t > 1.0 - edge:
			alpha = smoothstep(0.0, 1.0, (1.0 - t) / edge)
		# Transparent under the bar itself: if the band stayed opaque there,
		# the bar would fade more slowly than its side gradients during the
		# flash-out (bar over band = double opacity) and the edges would look
		# out of sync.
		band_img.set_pixel(x, 0, Color(0.0, 0.0, 0.0, alpha))
	_band_tex = ImageTexture.create_from_image(band_img)
	# Backdrop first, wheel/flash canvas second: a parent Control's own _draw()
	# runs before its children, so the overlay needs its own CanvasItem above
	# the blur or the blur would cover the wheel.
	_blur = ColorRect.new()
	_blur.name = "Blur"
	_blur.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_blur.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_blur.color = Color(1, 1, 1, 1)
	_blur_mat = ShaderMaterial.new()
	_blur_mat.shader = BlurShader
	_blur_mat.set_shader_parameter("blur_amount", 0.0)
	_blur_mat.set_shader_parameter("radius_px", BLUR_RADIUS[2])
	_blur_mat.set_shader_parameter("detail_level", 2)
	_blur_mat.set_shader_parameter("darken", 0.42)
	_blur_mat.set_shader_parameter("desaturate", 0.30)
	_blur.material = _blur_mat
	_blur.visible = false
	add_child(_blur)
	_band_rect = TextureRect.new()
	_band_rect.name = "FlashBand"
	_band_rect.texture = _band_tex
	_band_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_band_rect.stretch_mode = TextureRect.STRETCH_SCALE
	_band_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_band_rect.visible = false
	add_child(_band_rect)
	_canvas = Control.new()
	_canvas.name = "Overlay"
	_canvas.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_canvas.focus_mode = Control.FOCUS_NONE
	_canvas.draw.connect(_draw_overlay)
	add_child(_canvas)
	get_viewport().size_changed.connect(_on_resized)


## Hook the live player and the input owners that must suppress Q.
func bind(player_node: Node, editor_node: Node = null,
		console_node: Node = null) -> void:
	player = player_node
	editor = editor_node
	console = console_node
	if player != null and is_instance_valid(player):
		if player.has_signal("weapon_changed") \
				and not player.is_connected("weapon_changed",
					Callable(self, "_on_weapon_changed")):
			player.connect("weapon_changed", Callable(self, "_on_weapon_changed"))
		_selected = str(player.get("my_weapon"))


## The title loading gate / death overlay parks this layer; closing the wheel
## must always restore the time scale first.
func set_enabled(on: bool) -> void:
	_enabled = on
	if not on:
		_q_held = false
		_q_consumed = false
		_flash_t = 0.0
		_flash_weapon = ""
		if _band_rect != null:
			_band_rect.visible = false
		_cancel_wheel()


func is_wheel_open() -> bool:
	return _wheel_open


func _on_resized() -> void:
	_canvas.queue_redraw()


func _on_weapon_changed(weapon: String) -> void:
	_selected = weapon
	_flash_weapon = weapon
	_flash_t = FLASH_TIME
	if not _wheel_open:
		visible = true
	_canvas.queue_redraw()


# ---------------------------------------------------------------- input

func _input(event: InputEvent) -> void:
	if not _enabled or _wheel_open or _q_held:
		return
	if not (event is InputEventKey):
		return
	var ke := event as InputEventKey
	if not ke.pressed or ke.echo:
		return
	if ke.physical_keycode != KEY_Q:
		return
	if not _can_use():
		return
	_q_held = true
	_q_time = 0.0
	_q_consumed = false
	get_viewport().set_input_as_handled()


func _can_use() -> bool:
	if player == null or not is_instance_valid(player):
		return false
	if bool(player.get("is_dead")):
		return false
	if not bool(player.get("input_enabled")):
		return false
	if get_tree().paused:
		return false
	if player.has_method("is_in_car") and bool(player.call("is_in_car")):
		return false
	if player.has_method("is_hijacking") and bool(player.call("is_hijacking")):
		return false
	if player.has_method("is_carjacking") and bool(player.call("is_carjacking")):
		return false
	if editor != null and is_instance_valid(editor) and bool(editor.get("editing")):
		return false
	if console != null and is_instance_valid(console) \
			and console.has_method("is_open") and bool(console.call("is_open")):
		return false
	var fo := get_viewport().gui_get_focus_owner()
	if fo is LineEdit or fo is TextEdit:
		return false
	return true


func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	var dt := clampf(float(now - _last_ms) / 1000.0, 0.0, 0.1)
	_last_ms = now
	# Real-time timers: Engine.time_scale grows the frame delta, but the flash
	# and the wheel opening must keep their authored durations in slow motion.
	if _flash_t > 0.0:
		_flash_t = maxf(_flash_t - dt, 0.0)
		if _flash_t <= 0.0:
			_flash_weapon = ""
			if not _wheel_open:
				visible = false
		_canvas.queue_redraw()
	_update_flash_band()

	if _q_held:
		if not Input.is_physical_key_pressed(KEY_Q):
			_q_held = false
			if _wheel_open:
				_finish_wheel(true)
			elif not _q_consumed and _can_use():
				# Short tap: cycle + flash (the wheel was never opened).
				if player != null and is_instance_valid(player):
					player.call("cycle_weapon")
				_q_consumed = true
			_q_consumed = false
		elif not _wheel_open:
			if not _can_use():
				_q_time = 0.0
			else:
				_q_time += dt
				if _q_time >= HOLD_DELAY:
					_open_wheel()

	if not _wheel_open:
		return
	# A pause, focus loss, death, editor/console takeover or car entry while
	# the wheel is up cancels it without selecting anything.
	if get_tree().paused or not _can_use():
		_cancel_wheel()
		return
	_open_t = minf(_open_t + dt / OPEN_TIME, 1.0)
	_update_hover()
	_blur_mat.set_shader_parameter("blur_amount", _ease_out(_open_t))
	_canvas.queue_redraw()


func _open_wheel() -> void:
	_wheel_open = true
	_q_consumed = true
	_open_t = 0.0
	_selected = str(player.get("my_weapon")) if player != null \
		and is_instance_valid(player) else "nothing"
	_pointer_used = false
	_pointer_anchor = get_viewport().get_mouse_position()
	visible = true
	_blur.visible = true
	if _band_rect != null:
		_band_rect.visible = false
	_blur_mat.set_shader_parameter("detail_level", QualitySettings.shader_detail)
	_blur_mat.set_shader_parameter("radius_px",
		BLUR_RADIUS[clampi(QualitySettings.shader_detail, 0, 2)])
	_blur_mat.set_shader_parameter("blur_amount", 0.0)
	if player != null and is_instance_valid(player):
		player.call("set_weapon_wheel_open", true)
	_apply_time_scale(true)


func _finish_wheel(apply: bool) -> void:
	var pick := _selected
	var had_wheel := _wheel_open
	_wheel_open = false
	_open_t = 0.0
	_blur.visible = false
	_blur_mat.set_shader_parameter("blur_amount", 0.0)
	if player != null and is_instance_valid(player):
		player.call("set_weapon_wheel_open", false)
	_apply_time_scale(false)
	if apply and had_wheel and player != null and is_instance_valid(player):
		player.call("set_weapon", pick)
	if _flash_t <= 0.0:
		visible = false
	_canvas.queue_redraw()


func _cancel_wheel() -> void:
	if not _wheel_open:
		# Still make sure a stale slow-motion value cannot survive.
		_apply_time_scale(false)
		if _flash_t <= 0.0:
			visible = false
		return
	_wheel_open = false
	_open_t = 0.0
	_blur.visible = false
	_blur_mat.set_shader_parameter("blur_amount", 0.0)
	if player != null and is_instance_valid(player):
		player.call("set_weapon_wheel_open", false)
	_apply_time_scale(false)
	if _flash_t <= 0.0:
		visible = false
	_canvas.queue_redraw()


func _apply_time_scale(on: bool) -> void:
	if on:
		Engine.time_scale = WHEEL_TIME_SCALE
		_time_scale_applied = true
		_set_wheel_lowpass(true)
	elif _time_scale_applied:
		Engine.time_scale = 1.0
		_time_scale_applied = false
		_set_wheel_lowpass(false)


## Muffled slow-motion audio while the wheel is open: one Master-bus lowpass,
## enabled only while the time scale is dropped. It is tagged with a meta so
## the lookup never collides with other bus filters (e.g. the vehicle buses).
func _wheel_lowpass_idx() -> int:
	var bus := AudioServer.get_bus_index("Master")
	if bus < 0:
		return -1
	for i in range(AudioServer.get_bus_effect_count(bus)):
		var fx := AudioServer.get_bus_effect(bus, i)
		if fx is AudioEffectLowPassFilter and fx.has_meta("wheel_slowmo"):
			return i
	return -1


func _ensure_wheel_lowpass() -> int:
	var bus := AudioServer.get_bus_index("Master")
	if bus < 0:
		return -1
	var idx := _wheel_lowpass_idx()
	if idx >= 0:
		var fx := AudioServer.get_bus_effect(bus, idx)
		if fx is AudioEffectLowPassFilter:
			fx.cutoff_hz = WHEEL_LOWPASS_HZ
			fx.resonance = WHEEL_LOWPASS_RESONANCE
		return idx
	var lp := AudioEffectLowPassFilter.new()
	lp.cutoff_hz = WHEEL_LOWPASS_HZ
	lp.resonance = WHEEL_LOWPASS_RESONANCE
	lp.set_meta("wheel_slowmo", true)
	AudioServer.add_bus_effect(bus, lp)
	var fresh := AudioServer.get_bus_effect_count(bus) - 1
	AudioServer.set_bus_effect_enabled(bus, fresh, false)
	return fresh


func _set_wheel_lowpass(on: bool) -> void:
	var bus := AudioServer.get_bus_index("Master")
	if bus < 0:
		return
	var idx := _wheel_lowpass_idx()
	if on and idx < 0:
		idx = _ensure_wheel_lowpass()
	if idx < 0:
		return
	AudioServer.set_bus_effect_enabled(bus, idx, on)


func _update_hover() -> void:
	var mp := get_viewport().get_mouse_position()
	if mp.distance_to(_pointer_anchor) > POINTER_MOVE_PX:
		_pointer_used = true
	var dir := Vector2.ZERO
	if _pointer_used:
		dir = mp - _canvas.size * 0.5
	else:
		# Keyboard wheel: W/A/S/D or the arrows aim at a sector. This makes a
		# mouse-less hold-Q usable instead of silently keeping the current slot.
		if Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP):
			dir.y -= 1.0
		if Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN):
			dir.y += 1.0
		if Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT):
			dir.x -= 1.0
		if Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT):
			dir.x += 1.0
		if dir == Vector2.ZERO:
			var joy := _joy_aim_vector()
			if joy.length() > 0.35:
				dir = joy
	if dir.length() <= DIR_DEADZONE:
		return
	_selected = SLOT_ORDER[_slot_for_dir(dir)]


func _joy_aim_vector() -> Vector2:
	for id in Input.get_connected_joypads():
		var v := Vector2(Input.get_joy_axis(id, JOY_AXIS_RIGHT_X),
			Input.get_joy_axis(id, JOY_AXIS_RIGHT_Y))
		if v.length() > 0.2:
			return v
	return Vector2.ZERO


func _slot_for_dir(dir: Vector2) -> int:
	var deg := rad_to_deg(atan2(dir.y, dir.x))
	return wrapi(int(round((deg + 90.0) / 90.0)), 0, SLOT_ORDER.size())


# ---------------------------------------------------------------- drawing

func _draw_overlay() -> void:
	if _wheel_open:
		_draw_wheel()
	if _flash_t > 0.0 and not _wheel_open and _flash_weapon != "":
		_draw_flash()


func _draw_wheel() -> void:
	var s := _canvas.size
	if s.x <= 1.0 or s.y <= 1.0:
		return
	var e := _ease_out(_open_t)
	var c := s * 0.5
	var outer := clampf(minf(s.x, s.y) * 0.36, 180.0, 460.0) \
		* lerpf(0.90, 1.0, e)
	var inner := outer * 0.40
	var mid := (outer + inner) * 0.5
	var icon_sz := outer * 0.22
	var slot_font := clampi(int(round(outer * 0.043)), 11, 18)

	# Backdrop disk + gold selection wedge.
	_canvas.draw_circle(c, outer, Color(DARK.r, DARK.g, DARK.b, DARK.a * e))
	var sel := SLOT_ORDER.find(_selected)
	if sel >= 0:
		var a0 := SLOT_ANGLES[sel] - 45.0
		var poly := _sector_polygon(c, inner + 3.0, outer - 3.0, a0, a0 + 90.0)
		_canvas.draw_colored_polygon(poly, Color(GOLD.r, GOLD.g, GOLD.b, 0.15 * e))
		var arc_a := deg_to_rad(SLOT_ANGLES[sel])
		_canvas.draw_arc(c, outer - 3.0, arc_a - PI * 0.25, arc_a + PI * 0.25,
			32, Color(GOLD.r, GOLD.g, GOLD.b, 0.90 * e), 5.0, true)

	# Ring borders + slot dividers.
	_canvas.draw_arc(c, outer, 0.0, TAU, 128, Color(RIM.r, RIM.g, RIM.b, RIM.a * e),
		3.0, true)
	_canvas.draw_arc(c, inner, 0.0, TAU, 96, Color(RIM.r, RIM.g, RIM.b, 0.72 * e),
		2.5, true)
	for i in range(SLOT_ORDER.size()):
		var ang := deg_to_rad(SLOT_ANGLES[i] - 45.0)
		var d := Vector2(cos(ang), sin(ang))
		_canvas.draw_line(c + d * inner, c + d * outer,
			Color(RIM.r, RIM.g, RIM.b, 0.55 * e), 2.0, true)

	# Slots: icon + name around the ring.
	for i in range(SLOT_ORDER.size()):
		var weapon := SLOT_ORDER[i]
		var ang := deg_to_rad(SLOT_ANGLES[i])
		var pos := c + Vector2(cos(ang), sin(ang)) * mid
		var is_sel := weapon == _selected
		var tint := Color(1, 1, 1, e * (1.0 if is_sel else 0.70))
		var rect := _fit_rect(ICONS[weapon], pos, Vector2(icon_sz, icon_sz))
		_canvas.draw_texture_rect(ICONS[weapon], rect, false, tint)
		var col := GOLD if is_sel else MUTED
		_text_center(LABELS[weapon], pos + Vector2(0, icon_sz * 0.62),
			slot_font, Color(col.r, col.g, col.b, e * (1.0 if is_sel else 0.82)))

	# Centre: selected icon, name, ammo line.
	_canvas.draw_circle(c, inner, Color(0.012, 0.015, 0.020, 0.74 * e))
	_canvas.draw_arc(c, inner, 0.0, TAU, 96, Color(RIM.r, RIM.g, RIM.b, 0.80 * e),
		2.5, true)
	var centre_icon := inner * 0.72
	var ic_rect := _fit_rect(ICONS[_selected],
		c - Vector2(0, inner * 0.30), Vector2(centre_icon, centre_icon))
	_canvas.draw_texture_rect(ICONS[_selected], ic_rect, false, Color(1, 1, 1, e))
	var name_size := clampi(int(round(outer * 0.075)), 17, 30)
	var ammo_size := clampi(int(round(outer * 0.040)), 10, 16)
	_text_center(LABELS[_selected], c + Vector2(0, inner * 0.10), name_size,
		Color(WHITE.r, WHITE.g, WHITE.b, e))
	_text_center(AMMO_LINES[_selected], c + Vector2(0, inner * 0.52), ammo_size,
		Color(MUTED.r, MUTED.g, MUTED.b, e))


func _draw_flash() -> void:
	var s := _canvas.size
	if s.x <= 1.0 or s.y <= 1.0:
		return
	var a := _flash_alpha()
	var box := _flash_bar_rect()
	# Wide, short black plate with hard edges. The side gradient is the
	# dedicated `FlashBand` child, so it is already behind this draw pass.
	_canvas.draw_rect(box, Color(0.004, 0.005, 0.007, a))
	# White silhouette icon, aspect-fit above the name.
	var icon_size := box.size.y * 0.56
	var icon_center := Vector2(box.get_center().x,
		box.position.y + box.size.y * 0.40)
	var icon_rect := _fit_rect(ICONS[_flash_weapon], icon_center,
		Vector2(icon_size * 1.35, icon_size))
	_canvas.draw_texture_rect(ICONS[_flash_weapon], icon_rect, false,
		Color(1, 1, 1, a))
	# Name directly on the black bar in Archivo (reference has no white plate).
	var font_size := clampi(int(round(box.size.y * 0.12)), 12, 24)
	_text_center(LABELS[_flash_weapon],
		Vector2(box.get_center().x, box.position.y + box.size.y * 0.82),
		font_size, Color(0.95, 0.96, 0.97, a))


func _flash_bar_rect() -> Rect2:
	var s := _canvas.size
	# 10% smaller than the previous bar, anchored closer to the bottom edge.
	var bar_h := clampf(s.y * 0.185, 90.0, 200.0) * 0.9
	var bar_w := bar_h * 2.4
	var margin := clampf(s.y * 0.02, 10.0, 24.0)
	return Rect2(Vector2((s.x - bar_w) * 0.5,
		s.y - bar_h - margin), Vector2(bar_w, bar_h))


func _flash_alpha() -> float:
	var elapsed := FLASH_TIME - _flash_t
	return minf(smoothstep(0.0, FLASH_FADE_IN, elapsed),
		smoothstep(0.0, FLASH_FADE_OUT, _flash_t))


func _update_flash_band() -> void:
	if _band_rect == null:
		return
	var on := _flash_t > 0.0 and not _wheel_open \
		and _flash_weapon != "" and visible
	_band_rect.visible = on
	if not on:
		return
	var box := _flash_bar_rect()
	var band_w := box.size.x * 1.5
	var band_h := box.size.y
	_band_rect.position = Vector2(box.get_center().x - band_w * 0.5,
		box.get_center().y - band_h * 0.5)
	_band_rect.size = Vector2(band_w, band_h)
	_band_rect.modulate = Color(1, 1, 1, _flash_alpha())


func _fit_rect(texture: Texture2D, center: Vector2,
		max_size: Vector2) -> Rect2:
	# Icons have wildly different aspect ratios (the AK is ~3.3:1, the fist
	# ~1:1), so scale each to fit rather than stretching it into a square.
	var ts := texture.get_size()
	if ts.x <= 0.0 or ts.y <= 0.0:
		return Rect2(center, Vector2.ZERO)
	var k := minf(max_size.x / ts.x, max_size.y / ts.y)
	var rs := ts * k
	return Rect2(center - rs * 0.5, rs)


func _text_center(text: String, center: Vector2, font_size: int,
		color: Color) -> void:
	var w := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1,
		font_size).x
	_canvas.draw_string(_font, Vector2(center.x - w * 0.5,
		center.y + font_size * 0.35), text, HORIZONTAL_ALIGNMENT_LEFT, -1,
		font_size, color)


func _sector_polygon(center: Vector2, r_in: float, r_out: float,
		start_deg: float, end_deg: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	var steps := 20
	for i in range(steps + 1):
		var a := deg_to_rad(lerpf(start_deg, end_deg, float(i) / float(steps)))
		pts.append(center + Vector2(cos(a), sin(a)) * r_out)
	for i in range(steps + 1):
		var a := deg_to_rad(lerpf(end_deg, start_deg, float(i) / float(steps)))
		pts.append(center + Vector2(cos(a), sin(a)) * r_in)
	return pts


func _ease_out(t: float) -> float:
	var x := clampf(t, 0.0, 1.0)
	return 1.0 - pow(1.0 - x, 3.0)


func _exit_tree() -> void:
	# Never leave the whole game in slow motion if the scene is torn down while
	# the wheel is up (map rebuild, title restart, quit).
	_apply_time_scale(false)
