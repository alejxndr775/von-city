extends Control
## Parked-car hijack minigame: smash the window, then pop-the-lock hotwire.
##
## Breaking into a curb-parked car (City static slot) is not instant like a
## traffic-car grab. Pressing F/CAR next to one calls
## player.start_parked_hijack(), which parks movement on the player's
## _hijack_active flag; this HUD Control then runs two phases while the
## player stands at the door:
##   1. SMASH: slide from the LEFT screen edge all the way to the RIGHT
##      screen edge, 3 repetitions, to shatter the window (mouse drag /
##      touch drag; one continuous run per repetition, lifting mid-swipe
##      restarts that run). Mashing the action (left click / Space / F / E /
##      gamepad A / touch tap) chips it instead so keyboard /
##      gamepad-only players can still break in.
##   2. HOTWIRE: the 8-stage circular pop-the-lock dial. Hit the action
##      while the orbiting dot is inside the green arc to turn one tumbler.
## Eight tumblers starts the engine (past stage 3 every stage repeats the
## final speed/width): the curb slot is stolen (City.steal_parked_car), a
## claimed TrafficCar spawns at that pose (Traffic.spawn_stolen_car) and
## the player boards it. Three hotwire misses aborts with a short retry
## cooldown.
##
## Esc cancels. Losing gameplay input (editor / console / death / pause)
## clears the player's hijack flag, which this panel treats as an abort.

const PHASE_SMASH := 0
const PHASE_HOTWIRE := 1

const STAGES := 8
const NEEDLE_SPEEDS: Array[float] = [0.85, 1.15, 1.5, 1.5, 1.5, 1.5, 1.5, 1.5] # revs/sec per stage
const ZONE_WIDTHS: Array[float] = [0.28, 0.22, 0.16, 0.16, 0.16, 0.16, 0.16, 0.16] # arc fraction per stage
const MAX_STRIKES := 3
const FAIL_COOLDOWN := 4.0
const SUCCESS_HOLD := 0.9
const FAIL_HOLD := 1.1

# Window-smash tuning: full left-edge to right-edge swipes needed. A swipe
# starts when the pointer enters the left edge band and completes when that
# same press/drag reaches the right edge band. Per-press nudge keeps a
# keyboard / gamepad / click-spam fallback working.
const SMASH_SWIPES_REQUIRED := 3
const SMASH_EDGE_FRAC := 0.12
const SMASH_SWIPE_TIMEOUT := 4.0
const SMASH_KEY_NUDGE := 0.12
const SMASH_CLICK_NUDGE := 0.06

const GOLD := Color(1.0, 0.855, 0.33)
const GOOD := Color(0.35, 0.85, 0.45)
const BAD := Color(0.9, 0.3, 0.28)
const TEXT := Color(0.93, 0.94, 0.95)
const MUTED := Color(0.70, 0.73, 0.78)
const PANEL_BG := Color(0.015, 0.020, 0.028, 0.92)
const PANEL_BORDER := Color(0.78, 0.81, 0.84, 0.55)
const GLASS_BG := Color(0.10, 0.14, 0.20, 1.0)
const GLASS_CRACK := Color(0.85, 0.90, 0.95, 0.9)

var player: Node = null

var _active := false
var _phase := PHASE_SMASH
var _smash_progress := 0.0 # 0..SMASH_SWIPES_REQUIRED; one full edge swipe = 1.0
var _swipe_active := false # a left-edge swipe is currently in flight
var _swipe_t := 0.0 # seconds since the swipe left the left edge
var _crack_angles: Array[float] = []
var _stage := 0
var _strikes := 0
var _needle := 0.0
var _needle_dir := 1.0
var _zone_center := 0.5
var _zone_width := 0.28
var _ending := 0 # 0 = playing, 1 = success, -1 = failed
var _end_t := 0.0
var _flash := 0.0 # >0 green flash, <0 red flash, decays
var _rng := RandomNumberGenerator.new()

var _font: Font


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	visible = false
	_rng.randomize()
	_font = ThemeDB.fallback_font
	get_viewport().size_changed.connect(queue_redraw)


func bind(player_node: Node) -> void:
	player = player_node


func is_open() -> bool:
	return _active


func _player_hijacking() -> bool:
	return player != null and is_instance_valid(player) \
		and bool(player.call("is_hijacking"))


func _process(delta: float) -> void:
	# Open when the player starts a hijack, abort when the flag clears
	# underneath us (editor / console / death / pause took input back).
	if not _active and _player_hijacking():
		_open()
		return
	if _active and not _player_hijacking() and _ending == 0:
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
	if _phase == PHASE_SMASH:
		# A swipe left sitting in the left edge too long goes stale so the
		# player must make a fresh left-to-right run for each repetition.
		if _swipe_active:
			_swipe_t += delta
			if _swipe_t > SMASH_SWIPE_TIMEOUT:
				_swipe_active = false
				_swipe_t = 0.0
		_flash = move_toward(_flash, 0.0, delta * 3.0)
		queue_redraw()
		return
	# Sweep the dot around the dial at the stage speed (revs/sec).
	var speed: float = NEEDLE_SPEEDS[clampi(_stage, 0, STAGES - 1)]
	_needle = fmod(_needle + _needle_dir * speed * delta, 1.0)
	if _needle < 0.0:
		_needle += 1.0
	_flash = move_toward(_flash, 0.0, delta * 3.0)
	queue_redraw()


func _open() -> void:
	_active = true
	visible = true
	_phase = PHASE_SMASH
	_smash_progress = 0.0
	_swipe_active = false
	_swipe_t = 0.0
	_crack_angles.clear()
	for i in range(8):
		_crack_angles.append(_rng.randf() * TAU)
	_stage = 0
	_strikes = 0
	_needle = 0.0
	_needle_dir = 1.0
	_ending = 0
	_end_t = 0.0
	_flash = 0.0
	_roll_zone()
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


func _roll_zone() -> void:
	_zone_width = ZONE_WIDTHS[clampi(_stage, 0, STAGES - 1)]
	var half := _zone_width * 0.5
	# Full-circle target, kept clear of the dot's current spot so no stage
	# starts as a free hit.
	_zone_center = _rng.randf()
	for i in range(8):
		var d: float = absf(_zone_center - _needle)
		d = minf(d, 1.0 - d)
		if d > half + 0.12:
			break
		_zone_center = _rng.randf()


## Smash-phase swipe tracking: one repetition is a single run from the left
## screen edge band to the right screen edge band.
func _smash_edges() -> Vector2:
	var w := get_viewport_rect().size.x
	var m := w * SMASH_EDGE_FRAC
	return Vector2(m, w - m)


func _smash_down(pos: Vector2) -> void:
	if not _active or _ending != 0 or _phase != PHASE_SMASH:
		return
	var edges := _smash_edges()
	if pos.x <= edges.x:
		_swipe_active = true
		_swipe_t = 0.0
	else:
		_swipe_active = false


func _smash_move(pos: Vector2) -> void:
	if not _active or _ending != 0 or _phase != PHASE_SMASH:
		return
	var edges := _smash_edges()
	if not _swipe_active:
		# Hovering / dragging into the left edge starts a run.
		if pos.x <= edges.x:
			_swipe_active = true
			_swipe_t = 0.0
		return
	if pos.x >= edges.y:
		_complete_swipe()


func _smash_up() -> void:
	# Lifting mid-swipe voids the run: each repetition must be one
	# continuous left-to-right slide.
	_swipe_active = false
	_swipe_t = 0.0


func _complete_swipe() -> void:
	if not _active or _ending != 0 or _phase != PHASE_SMASH:
		return
	_swipe_active = false
	_swipe_t = 0.0
	_smash_progress += 1.0
	_flash = 1.0
	if player != null and is_instance_valid(player) \
			and player.has_method("add_screen_shake"):
		player.call("add_screen_shake", 0.3)
	if _smash_progress >= float(SMASH_SWIPES_REQUIRED):
		_smash_progress = float(SMASH_SWIPES_REQUIRED)
		_phase = PHASE_HOTWIRE
		_flash = 1.0
		if player != null and is_instance_valid(player) \
				and player.has_method("add_screen_shake"):
			player.call("add_screen_shake", 0.5)
	queue_redraw()


## Mash fallback (keyboard / gamepad / click-spam): each press chips the
## window so controller-only players can still break in.
func _add_smash_nudge(amount: float) -> void:
	if not _active or _ending != 0 or _phase != PHASE_SMASH:
		return
	_smash_progress += amount
	_flash = minf(1.0, _flash + 0.25)
	if _smash_progress >= float(SMASH_SWIPES_REQUIRED):
		_smash_progress = float(SMASH_SWIPES_REQUIRED)
		_swipe_active = false
		_phase = PHASE_HOTWIRE
		_flash = 1.0
		if player != null and is_instance_valid(player) \
				and player.has_method("add_screen_shake"):
			player.call("add_screen_shake", 0.5)
	queue_redraw()


func _attempt() -> void:
	if not _active or _ending != 0:
		return
	if _phase != PHASE_HOTWIRE:
		return
	var half := _zone_width * 0.5
	var d: float = absf(_needle - _zone_center)
	d = minf(d, 1.0 - d)
	if d <= half:
		_flash = 1.0
		_stage += 1
		_needle_dir = -_needle_dir # pop-the-lock reverses each tumbler
		if _stage >= STAGES:
			_ending = 1
			_end_t = SUCCESS_HOLD
		else:
			_roll_zone()
	else:
		_flash = -1.0
		_strikes += 1
		if player != null and is_instance_valid(player) \
				and player.has_method("add_screen_shake"):
			player.call("add_screen_shake", 0.35)
		if _strikes >= MAX_STRIKES:
			_ending = -1
			_end_t = FAIL_HOLD
	queue_redraw()


func _win_board() -> void:
	# Board first: finish_parked_hijack clears the hijack flag itself, which
	# would otherwise make this close path read as an abort.
	if player != null and is_instance_valid(player) \
			and player.has_method("finish_parked_hijack"):
		player.call("finish_parked_hijack")
	_active = false
	visible = false
	_ending = 0
	if player != null and is_instance_valid(player) \
			and player.has_method("block_fire"):
		player.call("block_fire", 0.5)


func _fail_abort() -> void:
	if player != null and is_instance_valid(player) \
			and player.has_method("notify_hijack_failed"):
		player.call("notify_hijack_failed", FAIL_COOLDOWN)
	_active = false
	visible = false
	_ending = 0
	if player != null and is_instance_valid(player) \
			and player.has_method("block_fire"):
		player.call("block_fire", 0.5)


func _cancel() -> void:
	if player != null and is_instance_valid(player) \
			and player.has_method("cancel_hijack"):
		player.call("cancel_hijack")
	_close()


func _input(event: InputEvent) -> void:
	if not _active:
		return
	if event is InputEventMouseMotion:
		if _phase == PHASE_SMASH and _ending == 0:
			var mm := event as InputEventMouseMotion
			_smash_move(mm.position)
		return
	if event is InputEventScreenDrag:
		if _phase == PHASE_SMASH and _ending == 0:
			var drag := event as InputEventScreenDrag
			_smash_move(drag.position)
			get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if _phase == PHASE_SMASH and _ending == 0:
			if mb.pressed:
				_smash_down(mb.position)
			else:
				_smash_up()
		elif mb.pressed:
			_attempt()
		get_viewport().set_input_as_handled()
		return
	if event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if _phase == PHASE_SMASH and _ending == 0:
			if st.pressed:
				_smash_down(st.position)
			else:
				_smash_up()
		elif st.pressed:
			_attempt()
		get_viewport().set_input_as_handled()
		return
	if event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		if jb.pressed and not jb.echo \
				and jb.button_index == JOY_BUTTON_A:
			if _phase == PHASE_SMASH and _ending == 0:
				_add_smash_nudge(SMASH_KEY_NUDGE)
			else:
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
				if _phase == PHASE_SMASH and _ending == 0:
					_add_smash_nudge(SMASH_KEY_NUDGE)
				else:
					_attempt()
				get_viewport().set_input_as_handled()


func _draw() -> void:
	if not _active:
		return
	var vp := get_viewport_rect().size
	var pw := minf(560.0, vp.x - 40.0)
	var ph := 430.0
	var origin := Vector2((vp.x - pw) * 0.5, (vp.y - ph) * 0.5)
	var rect := Rect2(origin, Vector2(pw, ph))
	draw_rect(rect, PANEL_BG, true)
	draw_rect(rect, PANEL_BORDER, false, 2.0)
	if _phase == PHASE_SMASH and _ending == 0:
		_draw_smash(rect)
		return
	_draw_hotwire(rect)


## Phase 1: window-smash panel. Each full left-edge to right-edge slide
## counts one repetition; the glass cracks with progress while the meter
## fills; breaking it hands off to the hotwire dial.
func _draw_smash(rect: Rect2) -> void:
	var cx := rect.position.x + rect.size.x * 0.5
	draw_string(_font, Vector2(cx - 70.0, rect.position.y + 38.0),
		"BREAK IN", HORIZONTAL_ALIGNMENT_LEFT, -1, 22, GOLD)
	draw_string(_font, Vector2(cx - 70.0, rect.position.y + 60.0),
		"Smash the window to get inside", HORIZONTAL_ALIGNMENT_LEFT, -1, 15, MUTED)
	var frac := clampf(_smash_progress / float(SMASH_SWIPES_REQUIRED), 0.0, 1.0)
	# Swipe repetition pips (centred for any swipe count).
	var done := int(floor(_smash_progress))
	var pip_gap := 36.0
	var pip_x0 := cx - float(SMASH_SWIPES_REQUIRED - 1) * pip_gap * 0.5
	for i in range(SMASH_SWIPES_REQUIRED):
		var p := Vector2(pip_x0 + float(i) * pip_gap, rect.position.y + 84.0)
		draw_circle(p, 9.0, GOOD if i < done else Color(1, 1, 1, 0.15))
		draw_arc(p, 9.0, 0.0, TAU, 24, Color(0, 0, 0, 0.6), 2.0)
	# Glass pane with a left-to-right swipe arrow hint.
	var pane := Rect2(cx - 160.0, rect.position.y + 104.0, 320.0, 140.0)
	draw_rect(pane.grow(6.0), Color(0, 0, 0, 0.65), true)
	draw_rect(pane, GLASS_BG, true)
	var impact := pane.get_center()
	var cracks := 1 + int(frac * 7.0)
	for i in range(mini(cracks, _crack_angles.size())):
		var a: float = _crack_angles[i]
		var dir := Vector2(cos(a), sin(a))
		var length := 40.0 + frac * 110.0 + float(i % 3) * 8.0
		var tip := impact + dir * length
		# Clip the tip inside the pane so cracks stay on the glass.
		tip.x = clampf(tip.x, pane.position.x + 4.0, pane.position.x + pane.size.x - 4.0)
		tip.y = clampf(tip.y, pane.position.y + 4.0, pane.position.y + pane.size.y - 4.0)
		var w := 1.5 + frac * 2.0
		draw_line(impact, tip, GLASS_CRACK, w)
		# One short branch per crack once the pane is half gone.
		if frac > 0.4:
			var mid := impact.lerp(tip, 0.6)
			var ba := a + 0.6 * (1.0 if i % 2 == 0 else -1.0)
			var bdir := Vector2(cos(ba), sin(ba))
			draw_line(mid, mid + bdir * 22.0, GLASS_CRACK, 1.5)
	draw_rect(pane, PANEL_BORDER, false, 2.0)
	# Impact flash on fresh swipes.
	if _flash > 0.01:
		draw_circle(impact, 12.0 + _flash * 10.0,
			Color(1, 1, 1, 0.25 * _flash))
	# Swipe meter.
	var bar := Rect2(rect.position + Vector2(36.0, 278.0),
		Vector2(rect.size.x - 72.0, 30.0))
	draw_rect(bar, Color(0, 0, 0, 0.65), true)
	var fill := Rect2(bar.position + Vector2(4.0, 4.0),
		Vector2((bar.size.x - 8.0) * frac, bar.size.y - 8.0))
	draw_rect(fill, Color(GOOD.r, GOOD.g, GOOD.b, 0.9), true)
	draw_rect(bar, PANEL_BORDER, false, 1.0)
	draw_string(_font, Vector2(rect.position.x + 36.0, rect.position.y + 338.0),
		"SLIDE from the LEFT edge to the RIGHT edge (x%d)" % SMASH_SWIPES_REQUIRED,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 16, MUTED)
	draw_string(_font, Vector2(rect.position.x + 36.0, rect.position.y + 360.0),
		"or mash CLICK / SPACE / F / A",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14, MUTED)
	draw_string(_font, Vector2(rect.position.x + 36.0, rect.position.y + 406.0),
		"Esc cancels · lift mid-swipe restarts the run",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14, MUTED)


func _draw_hotwire(rect: Rect2) -> void:
	var cx := rect.position.x + rect.size.x * 0.5
	var fs := 22
	draw_string(_font, Vector2(cx - 70.0, rect.position.y + 38.0),
		"HOTWIRE", HORIZONTAL_ALIGNMENT_LEFT, -1, fs, GOLD)
	draw_string(_font, Vector2(cx - 70.0, rect.position.y + 60.0),
		"Break into the parked car", HORIZONTAL_ALIGNMENT_LEFT, -1, 15, MUTED)
	# Stage dots (spacing shrinks to fit the panel when stages grow).
	var dot_gap := minf(36.0, (rect.size.x - 60.0) / maxf(1.0, float(STAGES - 1)))
	var span := float(STAGES - 1) * dot_gap
	for i in range(STAGES):
		var p := Vector2(cx - span * 0.5 + float(i) * dot_gap, rect.position.y + 92.0)
		var col := MUTED
		if i < _stage or _ending == 1:
			col = GOOD
		elif i == _stage and _ending == 0:
			col = GOLD
		draw_circle(p, 9.0, col)
		draw_arc(p, 9.0, 0.0, TAU, 24, Color(0, 0, 0, 0.6), 2.0)
	# Circular pop-the-lock dial.
	var center := Vector2(cx, rect.position.y + 208.0)
	var radius := 84.0
	draw_circle(center, radius + 22.0, Color(0, 0, 0, 0.65))
	draw_circle(center, radius + 22.0, Color(0.09, 0.10, 0.12, 1.0), false, 2.0)
	draw_arc(center, radius + 14.0, 0.0, TAU, 64, PANEL_BORDER, 2.0)
	# Minute ticks around the face.
	for i in range(24):
		var ta := float(i) / 24.0 * TAU
		var tdir := Vector2(cos(ta), sin(ta))
		var inner: float = radius + 6.0 if i % 6 == 0 else radius + 10.0
		draw_line(center + tdir * inner, center + tdir * (radius + 13.0),
			Color(1, 1, 1, 0.22), 2.0 if i % 6 == 0 else 1.0)
	draw_circle(center, radius, Color(0, 0, 0, 0.65))
	var zcol := GOOD
	if _flash < -0.01:
		zcol = BAD
	elif _ending == 1:
		zcol = GOOD
	var zc := -PI * 0.5 + _zone_center * TAU
	var zhalf := _zone_width * 0.5 * TAU
	if _ending == 1:
		draw_arc(center, radius, 0.0, TAU, 64, Color(zcol.r, zcol.g, zcol.b, 0.9), 16.0)
	else:
		draw_arc(center, radius, zc - zhalf, zc + zhalf, 48,
			Color(zcol.r, zcol.g, zcol.b, 0.85), 16.0)
	# Orbiting dot (the "needle").
	var na := -PI * 0.5 + _needle * TAU
	var ndir := Vector2(cos(na), sin(na))
	var ncol := TEXT
	if _flash > 0.01 or _ending == 1:
		ncol = GOOD
	elif _flash < -0.01:
		ncol = BAD
	draw_line(center, center + ndir * radius, Color(ncol.r, ncol.g, ncol.b, 0.55), 4.0)
	var npos := center + ndir * radius
	draw_circle(npos, 10.0, ncol)
	draw_arc(npos, 10.0, 0.0, TAU, 24, Color(0, 0, 0, 0.6), 2.0)
	# Hub with stage count.
	draw_circle(center, 26.0, Color(0.09, 0.10, 0.12, 1.0))
	draw_arc(center, 26.0, 0.0, TAU, 32, PANEL_BORDER, 1.5)
	var count := "%d/%d" % [mini(_stage + 1, STAGES) if _ending == 0 else STAGES, STAGES]
	var tw := _font.get_string_size(count, HORIZONTAL_ALIGNMENT_LEFT, -1, 17).x
	draw_string(_font, center + Vector2(-tw * 0.5, 6.0),
		count, HORIZONTAL_ALIGNMENT_LEFT, -1, 17, TEXT)
	# Direction hint: small curved arrow just inside the ticks.
	var ahead := na + _needle_dir * 0.35
	draw_arc(center, radius - 14.0, minf(na, ahead), maxf(na, ahead), 12,
		Color(1, 1, 1, 0.35), 3.0)
	# Status line.
	var status := "SPACE / CLICK / TAP when the dot is in the green"
	if _ending == 1:
		status = "ENGINE RUNNING..."
	elif _ending == -1:
		status = "LOCKED — alarm almost tripped"
	elif _stage >= STAGES:
		status = "ENGINE RUNNING..."
	var scol := MUTED
	if _ending == 1:
		scol = GOOD
	elif _ending == -1 or _flash < -0.01:
		scol = BAD
	draw_string(_font, Vector2(rect.position.x + 36.0, rect.position.y + 338.0),
		status, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, scol)
	# Strikes.
	var sx := rect.position.x + 36.0
	var sy := rect.position.y + 374.0
	draw_string(_font, Vector2(sx, sy), "STRIKES ", HORIZONTAL_ALIGNMENT_LEFT,
		-1, 15, MUTED)
	for i in range(MAX_STRIKES):
		var p2 := Vector2(sx + 90.0 + float(i) * 30.0, sy - 5.0)
		draw_circle(p2, 8.0, BAD if i < _strikes else Color(1, 1, 1, 0.15))
	# Hint.
	draw_string(_font, Vector2(rect.position.x + 36.0, rect.position.y + 406.0),
		"Esc cancels · 3 misses locks it for a few seconds",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14, MUTED)
