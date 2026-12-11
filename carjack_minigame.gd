extends Control
## NPC carjack struggle minigame: spam-click to pull the driver out.
##
## Pressing F/CAR next to an NPC-occupied traffic car calls
## player.start_carjack(), which freezes the player at the door and holds the
## car still (car.set_carjack_held). This HUD Control then runs a
## spam-click fight: every action press (left click / Space / F / E /
## gamepad A / touch tap) lands a pull, progress decays over time, and
## filling the bar before the timer runs out boards the car via
## player.finish_carjack(). Running out of time (or losing the car) aborts
## via player.cancel_carjack().
##
## Esc cancels. Losing gameplay input (editor / console / death / pause)
## clears the player's carjack flag, which this panel treats as an abort.

const REQUIRED_HITS := 40
const TIME_LIMIT := 6.0
const DECAY_PER_SEC := 0.032
const SUCCESS_HOLD := 0.6
const FAIL_HOLD := 1.0
const HIT_SHAKE := 0.18

const GOLD := Color(1.0, 0.855, 0.33)
const GOOD := Color(0.35, 0.85, 0.45)
const BAD := Color(0.9, 0.3, 0.28)
const TEXT := Color(0.93, 0.94, 0.95)
const MUTED := Color(0.70, 0.73, 0.78)
const PANEL_BG := Color(0.015, 0.020, 0.028, 0.92)
const PANEL_BORDER := Color(0.78, 0.81, 0.84, 0.55)

var player: Node = null

var _active := false
var _progress := 0.0
var _time_left := TIME_LIMIT
var _ending := 0 # 0 = fighting, 1 = won, -1 = lost
var _end_t := 0.0
var _flash := 0.0 # >0 pull flash, <0 timeout flash, decays

var _font: Font


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	visible = false
	_font = ThemeDB.fallback_font
	get_viewport().size_changed.connect(queue_redraw)


func bind(player_node: Node) -> void:
	player = player_node


func is_open() -> bool:
	return _active


func _player_carjacking() -> bool:
	return player != null and is_instance_valid(player) \
		and player.has_method("is_carjacking") \
		and bool(player.call("is_carjacking"))


func _process(delta: float) -> void:
	# Open when the player starts a struggle, abort when the flag clears
	# underneath us (editor / console / death / pause took input back).
	if not _active and _player_carjacking():
		_open()
		return
	if _active and not _player_carjacking() and _ending == 0:
		_close()
		return
	if not _active:
		return
	if _ending != 0:
		_end_t -= delta
		_flash = move_toward(_flash, 0.0, delta * 3.0)
		if _end_t <= 0.0:
			if _ending == 1:
				_win_board()
			else:
				_fail_abort()
		queue_redraw()
		return
	# Decay the struggle so slow taps lose ground: this must be spammed.
	_progress = maxf(0.0, _progress - DECAY_PER_SEC * delta)
	_time_left -= delta
	_flash = move_toward(_flash, 0.0, delta * 3.0)
	if _time_left <= 0.0:
		_ending = -1
		_end_t = FAIL_HOLD
		_flash = -1.0
	queue_redraw()


func _open() -> void:
	_active = true
	visible = true
	_progress = 0.0
	_time_left = TIME_LIMIT
	_ending = 0
	_end_t = 0.0
	_flash = 0.0
	if player != null and is_instance_valid(player) \
			and player.has_method("block_fire"):
		player.call("block_fire", 0.5)
	get_viewport().set_input_as_handled()
	queue_redraw()


func _close() -> void:
	_active = false
	visible = false
	_ending = 0
	if player != null and is_instance_valid(player) \
			and player.has_method("block_fire"):
		player.call("block_fire", 0.5)
	queue_redraw()


func _attempt() -> void:
	if not _active or _ending != 0:
		return
	if not _player_carjacking():
		return
	_progress += 1.0 / float(REQUIRED_HITS)
	_flash = 1.0
	if player != null and is_instance_valid(player) \
			and player.has_method("add_screen_shake"):
		player.call("add_screen_shake", HIT_SHAKE)
	if _progress >= 1.0:
		_progress = 1.0
		_ending = 1
		_end_t = SUCCESS_HOLD
	queue_redraw()


func _win_board() -> void:
	# Board first: finish_carjack clears the carjack flag itself, which
	# would otherwise make this close path read as an abort.
	if player != null and is_instance_valid(player) \
			and player.has_method("finish_carjack"):
		player.call("finish_carjack")
	_active = false
	visible = false
	_ending = 0
	if player != null and is_instance_valid(player) \
			and player.has_method("block_fire"):
		player.call("block_fire", 0.5)


func _fail_abort() -> void:
	if player != null and is_instance_valid(player) \
			and player.has_method("cancel_carjack"):
		player.call("cancel_carjack")
	_active = false
	visible = false
	_ending = 0
	if player != null and is_instance_valid(player) \
			and player.has_method("block_fire"):
		player.call("block_fire", 0.5)


func _cancel() -> void:
	if player != null and is_instance_valid(player) \
			and player.has_method("cancel_carjack"):
		player.call("cancel_carjack")
	_close()


func _input(event: InputEvent) -> void:
	if not _active:
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			_attempt()
			get_viewport().set_input_as_handled()
		return
	if event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			_attempt()
			get_viewport().set_input_as_handled()
		return
	if event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		if jb.pressed and not jb.echo \
				and jb.button_index == JOY_BUTTON_A:
			_attempt()
			get_viewport().set_input_as_handled()
		return
	if event is InputEventKey:
		var ke := event as InputEventKey
		if not ke.pressed or ke.echo:
			return
		match ke.physical_keycode:
			KEY_ESCAPE:
				_cancel()
				get_viewport().set_input_as_handled()
			KEY_SPACE, KEY_ENTER, KEY_KP_ENTER, KEY_F, KEY_E:
				_attempt()
				get_viewport().set_input_as_handled()


func _draw() -> void:
	if not _active:
		return
	var vp := get_viewport_rect().size
	var pw := minf(560.0, vp.x - 40.0)
	var ph := 300.0
	var origin := Vector2((vp.x - pw) * 0.5, (vp.y - ph) * 0.5)
	var rect := Rect2(origin, Vector2(pw, ph))
	draw_rect(rect, PANEL_BG, true)
	draw_rect(rect, PANEL_BORDER, false, 2.0)
	var cx := rect.position.x + rect.size.x * 0.5
	var fs := 22
	draw_string(_font, Vector2(cx - 70.0, rect.position.y + 38.0),
		"CARJACK", HORIZONTAL_ALIGNMENT_LEFT, -1, fs, GOLD)
	draw_string(_font, Vector2(cx - 70.0, rect.position.y + 60.0),
		"Pull the driver out!", HORIZONTAL_ALIGNMENT_LEFT, -1, 15, MUTED)
	# Struggle bar: progress vs decay.
	var bar := Rect2(rect.position + Vector2(36.0, 100.0),
		Vector2(rect.size.x - 72.0, 46.0))
	draw_rect(bar, Color(0, 0, 0, 0.65), true)
	var fill := Rect2(bar.position + Vector2(4.0, 4.0),
		Vector2((bar.size.x - 8.0) * clampf(_progress, 0.0, 1.0),
			bar.size.y - 8.0))
	var fcol := GOOD
	if _flash < -0.01:
		fcol = BAD
	elif _flash > 0.01:
		fcol = Color(0.55, 1.0, 0.6)
	draw_rect(fill, Color(fcol.r, fcol.g, fcol.b, 0.9), true)
	draw_rect(bar, PANEL_BORDER, false, 1.0)
	# Timer bar: drains to the fail.
	var tbar := Rect2(rect.position + Vector2(36.0, 158.0),
		Vector2(rect.size.x - 72.0, 12.0))
	draw_rect(tbar, Color(0, 0, 0, 0.65), true)
	var frac := clampf(_time_left / TIME_LIMIT, 0.0, 1.0)
	var tcol := MUTED if _ending == 0 else (GOOD if _ending == 1 else BAD)
	draw_rect(Rect2(tbar.position, Vector2(tbar.size.x * frac, tbar.size.y)),
		Color(tcol.r, tcol.g, tcol.b, 0.85), true)
	# Status line.
	var status := "SPAM CLICK / SPACE / F to wrestle the door open"
	if _ending == 1:
		status = "DRIVER OUT — TAKING THE WHEEL..."
	elif _ending == -1:
		status = "THEY SPED OFF — LOST THEM"
	var scol := MUTED
	if _ending == 1:
		scol = GOOD
	elif _ending == -1 or _flash < -0.01:
		scol = BAD
	draw_string(_font, Vector2(rect.position.x + 36.0, rect.position.y + 208.0),
		status, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, scol)
	# Hits readout.
	var hits_done := int(floor(_progress * float(REQUIRED_HITS)))
	draw_string(_font, Vector2(rect.position.x + 36.0, rect.position.y + 244.0),
		"GRIP %d / %d" % [mini(hits_done, REQUIRED_HITS), REQUIRED_HITS],
		HORIZONTAL_ALIGNMENT_LEFT, -1, 15, MUTED)
	# Hint.
	draw_string(_font, Vector2(rect.position.x + 36.0, rect.position.y + 276.0),
		"Esc cancels · keep spamming or they get away",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14, MUTED)
