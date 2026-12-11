extends CanvasLayer
## Touch controls for mobile (Android/iOS).
## On foot, left side of the screen is a floating move stick — press anywhere
## left to plant it there, full deflection at STICK_RADIUS px of thumb travel.
## On foot the stick is screen-aligned (up = up on screen).
## Bottom-right: a second floating aim stick. Grab it in its corner zone; while
## it is deflected past the deadzone the player faces that direction and
## automatically fires as if the shoot button were held (an unarmed player
## throws one punch per fresh deflection instead: re-center and deflect again,
## and the fist must be back at the body's side).
## While driving (touch, or desktop in a car) the sticks are replaced by hold-
## to-drive buttons: two steering buttons (< >) bottom-left and gas (^) /
## brake (v) bottom-right. Car reads them via get_drive_steer/throttle.
## Right side taps aim + fire once, swipes look around (see below).
## Buttons: WPN (cycle weapon), CAR (enter/exit car), RUN (sprint toggle).
## Rest of the right side: a quick tap aims + fires ONCE (camera stays put);
## press and swipe past TAP_SLOP to enter look mode, where the camera follows
## the finger proportionally (near = close look, screen edge = far look).
## Buttons: WPN (cycle weapon), CAR (enter/exit car), RUN (sprint toggle).
## Player/car read this via group "mobile_controls" (see player.gd, car.gd),
## so desktop builds are unaffected. Visible only on touch devices
## (auto-enables on first ScreenTouch; force with `-- --touch`).

const STICK_SIZE := 220.0
const KNOB_SIZE := 96.0
const STICK_RADIUS := 90.0 # thumb travel (px) from plant point = full deflection
const KNOB_TRAVEL := 62.0 # knob visual travel: (STICK_SIZE - KNOB_SIZE) / 2
const DEADZONE := 0.15
const TAP_SLOP := 28.0 # drag beyond this from press = look/swipe mode
const MOVE_ZONE_FRAC := 0.45 # left fraction of the screen = move zone
const AIM_GRAB_FRAC := 0.65 # fraction of STICK_SIZE around the aim home = grab zone

## Driving buttons (touch driving only): two steering buttons
## on the left (left/right) and gas/brake buttons on the right. While the
## player rides a car the sticks are replaced by these hold-to-drive buttons.
var drive_left_held := false
var drive_right_held := false
var drive_gas_held := false
var drive_brake_held := false

var touch_mode := false
var move_vec := Vector2.ZERO # -1..1, y down (screen-aligned)
var aim_stick_vec := Vector2.ZERO # -1..1 analogue aim direction, y down
var aim_stick_active := false # true while an aim-stick thumb is down
var aim_holding := false # deflected past DEADZONE -> auto-fire (hold shoot)
var aim_vec := Vector2.ZERO # raw screen px, viewport-center -> look point
var look_pos := Vector2.ZERO # screen px of the look touch (live while held)
var aim_active := false # true only in look/swipe mode (past TAP_SLOP)
var sprint_on := false

var _move_touch := -1
var _move_origin := Vector2.ZERO
var _aim_touch := -1
var _aim_origin := Vector2.ZERO
var _look_touch := -1
var _look_start := Vector2.ZERO
var _fire_queued := false
var _interact_queued := false
var _weapon_queued := false

var _left_base: Panel
var _left_knob: Panel
var _aim_base: Panel
var _aim_knob: Panel
var _weapon_btn: Button
var _interact_btn: Button
var _sprint_btn: Button
var _drive_left_btn: Button
var _drive_right_btn: Button
var _drive_gas_btn: Button
var _drive_brake_btn: Button
var _player: Node = null # cached player (for the in-car driving-button mode)


func _ready() -> void:
	layer = 10
	add_to_group("mobile_controls")
	touch_mode = DisplayServer.is_touchscreen_available() \
		or OS.has_feature("mobile") or OS.has_feature("android") \
		or OS.has_feature("ios") or OS.has_feature("web_android") \
		or OS.has_feature("web_ios")
	if "--touch" in OS.get_cmdline_user_args():
		touch_mode = true
	_build_ui()
	visible = touch_mode


func consume_fire() -> bool:
	# One shot per tap. The player calls this every physics frame.
	if _fire_queued:
		_fire_queued = false
		return true
	return false


func consume_interact() -> bool:
	if _interact_queued:
		_interact_queued = false
		return true
	return false


func consume_weapon_cycle() -> bool:
	if _weapon_queued:
		_weapon_queued = false
		return true
	return false


## Driving-button API (read by car.gd). Each returns -1..1 from the held
## buttons so keyboard/gamepad/touch-stick code keeps working unchanged.
func get_drive_steer() -> float:
	var s := 0.0
	if drive_left_held:
		s -= 1.0
	if drive_right_held:
		s += 1.0
	return s


func get_drive_throttle() -> float:
	var t := 0.0
	if drive_gas_held:
		t += 1.0
	if drive_brake_held:
		t -= 1.0
	return t


## True while the player rides a car. The sticks are replaced by the driving
## buttons in this mode (touch driving only).
func is_driving() -> bool:
	return _player_in_car()


func _player_in_car() -> bool:
	if _player != null and is_instance_valid(_player):
		if _player.has_method("is_in_car"):
			return bool(_player.call("is_in_car"))
		return false
	_player = null
	var tree := get_tree()
	if tree == null:
		return false
	# MobileControls lives under Main next to the Player.
	var parent := get_parent()
	if parent != null:
		var sib: Node = parent.get_node_or_null("Player")
		if sib != null and sib.has_method("is_in_car"):
			_player = sib
			return bool(sib.call("is_in_car"))
	var n: Node = tree.get_first_node_in_group("mobile_controls_player")
	if n != null and n.has_method("is_in_car"):
		_player = n
		return bool(n.call("is_in_car"))
	# Fallback: Main keeps the player in its `player` var.
	var scene := tree.current_scene
	if scene != null and scene.get("player") is Node:
		var p: Node = scene.get("player")
		if is_instance_valid(p) and p.has_method("is_in_car"):
			_player = p
			return bool(p.call("is_in_car"))
	return false


func reset_input() -> void:
	# Called when the layer is hidden (e.g. the pause menu); a finger that
	# lifts while it is invisible never sends its release, so clear the
	# touch state here or the aim stick would keep firing on resume.
	_move_touch = -1
	_aim_touch = -1
	_look_touch = -1
	move_vec = Vector2.ZERO
	aim_stick_vec = Vector2.ZERO
	aim_stick_active = false
	aim_holding = false
	aim_active = false
	drive_left_held = false
	drive_right_held = false
	drive_gas_held = false
	drive_brake_held = false
	if is_instance_valid(_left_base) and is_instance_valid(_left_knob):
		_left_base.position = _home_pos()
		_center_knob(_left_knob, _left_base)
	if is_instance_valid(_aim_base) and is_instance_valid(_aim_knob):
		_aim_base.position = _aim_home_pos()
		_center_knob(_aim_knob, _aim_base)


func _circle_style(bg: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.set_corner_radius_all(int(STICK_SIZE * 0.5))
	sb.set_border_width_all(3)
	sb.border_color = Color(1, 1, 1, 0.35)
	return sb


func _home_pos() -> Vector2:
	var h := get_viewport().get_visible_rect().size.y
	return Vector2(36.0, h - 36.0 - STICK_SIZE)


func _aim_home_pos() -> Vector2:
	var rect := get_viewport().get_visible_rect().size
	return Vector2(rect.x - 36.0 - STICK_SIZE, rect.y - 36.0 - STICK_SIZE)


func _aim_grab_center() -> Vector2:
	return _aim_home_pos() + Vector2(STICK_SIZE, STICK_SIZE) * 0.5


func _aim_grab_radius() -> float:
	return STICK_SIZE * AIM_GRAB_FRAC


func _in_aim_grab(pos: Vector2) -> bool:
	return pos.distance_to(_aim_grab_center()) <= _aim_grab_radius()


func _build_ui() -> void:
	# Floating stick: top-left anchored, positioned explicitly (home corner
	# when idle, thumb plant point while held).
	_left_base = Panel.new()
	_left_base.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_left_base.position = _home_pos()
	_left_base.size = Vector2(STICK_SIZE, STICK_SIZE)
	_left_base.add_theme_stylebox_override("panel", _circle_style(Color(1, 1, 1, 0.12)))
	add_child(_left_base)
	_left_knob = Panel.new()
	var ksb := StyleBoxFlat.new()
	ksb.bg_color = Color(1, 1, 1, 0.35)
	ksb.set_corner_radius_all(int(KNOB_SIZE * 0.5))
	_left_knob.add_theme_stylebox_override("panel", ksb)
	_left_knob.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_left_knob.size = Vector2(KNOB_SIZE, KNOB_SIZE)
	_left_base.add_child(_left_knob)
	_center_knob(_left_knob, _left_base)
	# Secondary aim stick, bottom-right. Warm tint reads as the shoot control.
	_aim_base = Panel.new()
	_aim_base.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_aim_base.position = _aim_home_pos()
	_aim_base.size = Vector2(STICK_SIZE, STICK_SIZE)
	_aim_base.add_theme_stylebox_override("panel", _circle_style(Color(1, 0.5, 0.4, 0.12)))
	add_child(_aim_base)
	_aim_knob = Panel.new()
	var aksb := StyleBoxFlat.new()
	aksb.bg_color = Color(1, 0.62, 0.5, 0.4)
	aksb.set_corner_radius_all(int(KNOB_SIZE * 0.5))
	_aim_knob.add_theme_stylebox_override("panel", aksb)
	_aim_knob.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_aim_knob.size = Vector2(KNOB_SIZE, KNOB_SIZE)
	_aim_base.add_child(_aim_knob)
	_center_knob(_aim_knob, _aim_base)
	# Small utility column, top-right.
	_weapon_btn = _make_button("WPN", Control.PRESET_TOP_RIGHT,
		Vector4(-168.0, 84.0, -96.0, 156.0), 20)
	_weapon_btn.pressed.connect(func() -> void: _weapon_queued = true)
	_interact_btn = _make_button("CAR", Control.PRESET_TOP_RIGHT,
		Vector4(-168.0, 164.0, -96.0, 236.0), 20)
	_interact_btn.pressed.connect(func() -> void: _interact_queued = true)
	_sprint_btn = _make_button("RUN", Control.PRESET_TOP_RIGHT,
		Vector4(-168.0, 244.0, -96.0, 316.0), 20)
	_sprint_btn.pressed.connect(_toggle_sprint)
	# Driving buttons: steering pair bottom-left, gas/brake pair bottom-right.
	# Hold-to-drive (button_down/button_up), shown instead of the sticks while
	# the player rides a car on a touch device. Large targets, anchored to the
	# screen corners so rotation/resize keeps them in place.
	_drive_left_btn = _make_hold_button("<", Control.PRESET_BOTTOM_LEFT,
		Vector4(36.0, -196.0, 176.0, -56.0), 44)
	_drive_left_btn.button_down.connect(func() -> void: drive_left_held = true)
	_drive_left_btn.button_up.connect(func() -> void: drive_left_held = false)
	_drive_right_btn = _make_hold_button(">", Control.PRESET_BOTTOM_LEFT,
		Vector4(192.0, -196.0, 332.0, -56.0), 44)
	_drive_right_btn.button_down.connect(func() -> void: drive_right_held = true)
	_drive_right_btn.button_up.connect(func() -> void: drive_right_held = false)
	_drive_brake_btn = _make_hold_button("v", Control.PRESET_BOTTOM_RIGHT,
		Vector4(-332.0, -196.0, -192.0, -56.0), 44)
	_drive_brake_btn.button_down.connect(func() -> void: drive_brake_held = true)
	_drive_brake_btn.button_up.connect(func() -> void: drive_brake_held = false)
	_drive_gas_btn = _make_hold_button("^", Control.PRESET_BOTTOM_RIGHT,
		Vector4(-176.0, -196.0, -36.0, -56.0), 44)
	_drive_gas_btn.button_down.connect(func() -> void: drive_gas_held = true)
	_drive_gas_btn.button_up.connect(func() -> void: drive_gas_held = false)
	_update_drive_visibility()


func _make_button(text: String, rect_anchor: int, offsets: Vector4, font_size: int) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", font_size)
	b.set_anchors_preset(rect_anchor)
	b.offset_left = offsets.x
	b.offset_top = offsets.y
	b.offset_right = offsets.z
	b.offset_bottom = offsets.w
	add_child(b)
	return b


func _make_hold_button(text: String, rect_anchor: int, offsets: Vector4, font_size: int) -> Button:
	# Hold-to-drive button: same as _make_button but semi-transparent so the
	# road stays visible behind it. Callers bind button_down/button_up.
	var b := _make_button(text, rect_anchor, offsets, font_size)
	b.modulate = Color(1, 1, 1, 0.85)
	return b


## Show sticks on foot, driving buttons in a car. Called on build and every
## frame (cheap visibility flags) so entering/exiting swaps immediately.
func _update_drive_visibility() -> void:
	var driving := _player_in_car()
	var show_touch := touch_mode
	# Touch-only layer: nothing shows on desktop, including while driving
	# (desktop driving uses keyboard/gamepad).
	visible = show_touch
	var show_sticks := show_touch and not driving
	var show_drive := show_touch and driving
	if is_instance_valid(_left_base):
		_left_base.visible = show_sticks
	if is_instance_valid(_left_knob):
		_left_knob.visible = show_sticks
	if is_instance_valid(_aim_base):
		_aim_base.visible = show_sticks
	if is_instance_valid(_aim_knob):
		_aim_knob.visible = show_sticks
	for b in [_drive_left_btn, _drive_right_btn, _drive_gas_btn, _drive_brake_btn]:
		if is_instance_valid(b):
			(b as Button).visible = show_drive
	if is_instance_valid(_weapon_btn):
		_weapon_btn.visible = show_touch
	if is_instance_valid(_interact_btn):
		_interact_btn.visible = show_touch
	if is_instance_valid(_sprint_btn):
		_sprint_btn.visible = show_sticks
	if not driving:
		# A hold that ends mid-press (exit while gassing) never sends its
		# button_up, so drop stale holds here; the stick owns move_vec again.
		drive_left_held = false
		drive_right_held = false
		drive_gas_held = false
		drive_brake_held = false
		if _move_touch == -1:
			move_vec = Vector2.ZERO


func _toggle_sprint() -> void:
	sprint_on = not sprint_on
	_sprint_btn.modulate = Color(0.5, 1.0, 0.5) if sprint_on else Color.WHITE


func _on_button(pos: Vector2) -> bool:
	# Taps on buttons must not aim/fire (the buttons handle themselves).
	for b in [_weapon_btn, _interact_btn, _sprint_btn,
			_drive_left_btn, _drive_right_btn, _drive_gas_btn, _drive_brake_btn]:
		if is_instance_valid(b) and (b as Button).visible \
				and (b as Button).get_global_rect().has_point(pos):
			return true
	return false


func _has_real_touch() -> bool:
	# A real finger is down (id != 1000). While it is, Godot's
	# emulate-mouse-from-touch also emits duplicate mouse press/drag events
	# for the same thumb; those must be ignored or one aim-stick thumb would
	# open both _aim_touch and a duplicate _look_touch (id 1000) and the
	# camera would chase the touch point instead of the aim direction.
	for id in [_move_touch, _aim_touch, _look_touch]:
		if id != -1 and id != 1000:
			return true
	return false


func _input(event: InputEvent) -> void:
	# Hybrid laptops: a real touch enables the layer on demand.
	if event is InputEventScreenTouch and not touch_mode:
		touch_mode = true
		_update_drive_visibility()
	# The driving buttons are real Buttons (they handle their own press), so
	# stick/look handling stays touch-only; driving taps never reach here.
	if not touch_mode or not visible:
		return
	if _player_in_car():
		return
	if event is InputEventScreenTouch:
		if event.pressed:
			_press_at(event.index, event.position)
		else:
			_release(event.index)
	elif event is InputEventScreenDrag:
		_drag_to(event.index, event.position)
	elif event is InputEventMouseButton \
			and event.button_index == MOUSE_BUTTON_LEFT:
		if _has_real_touch():
			return # emulated duplicate of a real finger; ignore
		if event.pressed:
			_press_at(1000, event.position)
		else:
			_release(1000)
	elif event is InputEventMouseMotion:
		if _has_real_touch():
			return # emulated duplicate of a real finger drag; ignore
		_drag_to(1000, event.position)


func _move_zone(pos: Vector2) -> bool:
	return pos.x < get_viewport().get_visible_rect().size.x * MOVE_ZONE_FRAC


func _press_at(id: int, pos: Vector2) -> void:
	if _player_in_car():
		return # driving mode: the hold buttons own all touches
	if _move_touch == -1 and _move_zone(pos):
		# Floating stick: plant the origin under the thumb so full
		# deflection is always reachable from any touchdown point.
		_move_touch = id
		_move_origin = pos
		_left_base.position = pos - Vector2(STICK_SIZE, STICK_SIZE) * 0.5
		_drag_to(id, pos)
	elif _aim_touch == -1 and not _on_button(pos) and _in_aim_grab(pos):
		# Secondary aim stick: parking the thumb in its corner zone grabs
		# it automatically; deflection aims and holds fire.
		_aim_touch = id
		_aim_origin = _aim_grab_center()
		_aim_base.position = _aim_home_pos()
		_drag_to(id, pos)
	elif _look_touch == -1 and not _on_button(pos) \
			and not _in_aim_grab(pos) \
			and not (_move_touch != -1 and _move_zone(pos)):
		_look_touch = id
		_look_start = pos
		_set_look(pos)
		_fire_queued = true # one shot per tap; drags don't re-fire


func _center() -> Vector2:
	return get_viewport().get_visible_rect().size * 0.5


func _set_look(pos: Vector2) -> void:
	look_pos = pos
	aim_vec = pos - _center()


func _drag_to(id: int, pos: Vector2) -> void:
	if id == _move_touch:
		var v := (pos - _move_origin) / STICK_RADIUS
		if v.length() > 1.0:
			v = v.normalized()
		move_vec = v if v.length() >= DEADZONE else Vector2.ZERO
	elif id == _aim_touch:
		var v := (pos - _aim_origin) / STICK_RADIUS
		if v.length() > 1.0:
			v = v.normalized()
		aim_stick_vec = v
		aim_stick_active = true
		# Past the deadzone: face the stick and hold fire, exactly like
		# holding the desktop shoot button.
		aim_holding = v.length() >= DEADZONE
	elif id == _look_touch:
		_set_look(pos)
		# Past the slop this is a swipe: camera follows the finger.
		# Below it it's a tap: aim + fire, camera stays put.
		if (pos - _look_start).length() > TAP_SLOP:
			aim_active = true


func _release(id: int) -> void:
	if id == _move_touch:
		_move_touch = -1
		move_vec = Vector2.ZERO
		_left_base.position = _home_pos()
		_center_knob(_left_knob, _left_base)
	if id == _aim_touch:
		_aim_touch = -1
		aim_stick_vec = Vector2.ZERO
		aim_stick_active = false
		aim_holding = false
		_aim_base.position = _aim_home_pos()
		_center_knob(_aim_knob, _aim_base)
	if id == _look_touch:
		_look_touch = -1
		aim_active = false


func _center_knob(knob: Panel, base: Panel) -> void:
	if is_instance_valid(knob) and is_instance_valid(base):
		knob.position = (base.size - knob.size) * 0.5


func _process(_delta: float) -> void:
	_update_drive_visibility()
	if is_driving():
		# Keep the legacy move_vec in sync so any reader that only knows the
		# stick still drives: x = steer, y down = -(gas - brake).
		move_vec = Vector2(get_drive_steer(), -get_drive_throttle())
		aim_stick_vec = Vector2.ZERO
		aim_stick_active = false
		aim_holding = false
		aim_active = false
		return
	if not is_instance_valid(_left_knob) or not is_instance_valid(_left_base):
		return
	if _move_touch == -1:
		_left_base.position = _home_pos() # track rotation/resize
		_center_knob(_left_knob, _left_base)
	else:
		_left_knob.position = (_left_base.size - _left_knob.size) * 0.5 \
			+ move_vec * KNOB_TRAVEL
	if not is_instance_valid(_aim_knob) or not is_instance_valid(_aim_base):
		return
	if _aim_touch == -1:
		_aim_base.position = _aim_home_pos() # track rotation/resize
		_center_knob(_aim_knob, _aim_base)
	else:
		_aim_knob.position = (_aim_base.size - _aim_knob.size) * 0.5 \
			+ aim_stick_vec * KNOB_TRAVEL
