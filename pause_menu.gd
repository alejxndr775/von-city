extends Control
## Pause menu: blurs the live game and shows a scrollable city map.
##
## Opens on Esc or when the window/tab loses focus, freezes the SceneTree
## (the menu itself runs with PROCESS_MODE_ALWAYS) and fades the game into a
## soft backdrop via pause_blur.gdshader. The map (pause_map.gd) starts at the
## player's position, pans by dragging / WASD / arrows and zooms with the wheel
## (or the +/- buttons), and clicking it drops a waypoint.
##
## Disabled while the title screen's loading gate owns the screen, and while the
## runtime map editor is active (the editor owns Esc and the viewport then).
##
## The route is planned by road_path.gd: a compact A* graph over the city
## street network. The waypoint is snapped to the closest street that is
## actually reachable from the player's road component, so a waypoint in the
## middle of a block (or across water) still gets a route to the nearest
## street access. The same route is mirrored to the HUD minimap (yellow line)
## and is kept live while playing: a light re-plan runs at most ~2 s apart and
## only after the player wanders off the drawn path.

signal route_changed(route: Dictionary, waypoint: Vector2, has_waypoint: bool)

const HudFont := preload("res://assets/fonts/Rubik-VariableFont_wght.ttf")
const LogoTexture := preload("res://assets/von_city_logo_horizontal.svg")
const BlurShader := preload("res://pause_blur.gdshader")
const PauseMapScript := preload("res://pause_map.gd")
const RoadPathScript := preload("res://road_path.gd")

const METERS_PER_WORLD_PX := 1.0 / 128.0 # same MUTCD-derived scale as pause_map
## `variation_opentype` wants the four-character axis tag as an integer code
## (0x77676874 == "wght"); a String key is silently ignored.
const WGHT_TAG := 0x77676874

enum State { CLOSED, OPENING, OPEN, CLOSING }
const OPEN_TIME := 0.36
const CLOSE_TIME := 0.22
## Blur radius in internal-render pixels per shader quality step
## (LOW / MEDIUM / HIGH). The map panel is the focus; the live game behind it
## reads as a soft colour field.
const BLUR_RADIUS := [12.0, 16.0, 20.0]
## Live re-plan cadence while the menu is closed and a waypoint is set. The
## route is only re-planned when the player has wandered off the planned path
## (or the map was edited), so following the yellow minimap line costs nothing.
const LIVE_REROUTE_INTERVAL := 2.0
const LIVE_REROUTE_DEVIATION := 6500.0
const LIVE_REROUTE_MIN_DIST := 7000.0
## Keyboard scroll speed in screen px/s while the menu is open.
const KEY_SCROLL_SPEED := 1300.0

const GOLD := Color(1.0, 0.855, 0.33)
const GOLD_BORDER := Color(1.0, 0.86, 0.38, 0.72)
const TEXT := Color(0.93, 0.94, 0.95)
const MUTED := Color(0.76, 0.74, 0.60, 0.92)
const HINT_TEXT := Color(0.60, 0.63, 0.66, 0.85)
const PANEL_BG := Color(0.020, 0.030, 0.042, 0.80)
const PANEL_BORDER := Color(0.78, 0.81, 0.84, 0.48)

var city: Node = null
var player: Node2D = null
var editor: Node = null
var console: Node = null
var mobile: CanvasLayer = null

var _state := State.CLOSED
var _enabled := true
var _t := 0.0
var _we_paused := false

var _waypoint_set := false
var _waypoint := Vector2.ZERO
var _route: Dictionary = {}
var _route_from := Vector2(1e20, 1e20)
var _reroute_t := 0.0
var _force_reroute := false
var _plan_gen := 0
var _pathfinder = null
var _mobile_was_visible := false
var _focus_lost := false
# Audio nodes parked while paused (the SceneTree pause does not stop playback).
var _paused_audio: Array = []

var _blur_rect: ColorRect
var _blur_mat: ShaderMaterial
var _content: Control
var _margin: MarginContainer
var _logo: TextureRect
var _title_label: Label
var _map_panel: PanelContainer
var _map: Control
var _col: VBoxContainer
var _status_title: Label
var _status_detail: Label
var _hint: Label
var _resume_button: Button
var _center_button: Button
var _clear_button: Button
var _zoom_in_button: Button
var _zoom_out_button: Button
var _mono: Font
var _disp: Font
var _display_spaced: FontVariation


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	process_mode = Node.PROCESS_MODE_ALWAYS
	visible = false
	_mono = _font_weight(400)
	_disp = _font_weight(700)
	_display_spaced = _font_weight(700)
	_display_spaced.spacing_glyph = 2
	_build_ui()
	_fit_ui()
	get_viewport().size_changed.connect(_fit_ui)
	var win := get_window()
	if win != null and not win.focus_exited.is_connected(_on_focus_lost):
		win.focus_exited.connect(_on_focus_lost)


## Hook the pause menu to the live game nodes.
func bind(city_node: Node, player_node: Node2D, editor_node: Node,
		console_node: Node, mobile_layer: CanvasLayer = null) -> void:
	city = city_node
	player = player_node
	editor = editor_node
	console = console_node
	mobile = mobile_layer
	if city != null and is_instance_valid(city):
		if not city.is_connected("map_changed", Callable(self, "_on_map_changed")):
			city.connect("map_changed", Callable(self, "_on_map_changed"))
	if _pathfinder == null:
		_pathfinder = RoadPathScript.new()
		_pathfinder.bind(city)
	_map.bind(city, player)


## The title screen parks input while the city builds; a focus loss during
## loading must not drop the player into a pause menu over a half-built city.
func set_enabled(on: bool) -> void:
	_enabled = on
	if not on and _state != State.CLOSED:
		_finish_close()


func is_open() -> bool:
	return _state != State.CLOSED


func toggle() -> void:
	if _state == State.CLOSED:
		open()
	elif _state == State.OPEN or _state == State.OPENING:
		close()


# ---------------------------------------------------------------- open / close

func open() -> void:
	if not _enabled or _state != State.CLOSED:
		return
	if _editor_active():
		return
	if not _scene_allows_pause():
		return
	if _pathfinder == null or city == null or not is_instance_valid(city):
		return
	# A focus-loss pause must not trap the hijack minigame behind the blur:
	# abort the attempt and show the pause map instead.
	_cancel_hijack()
	_state = State.OPENING
	_t = 0.0
	visible = true
	_content.modulate.a = 0.0
	_blur_mat.set_shader_parameter("detail_level", QualitySettings.shader_detail)
	_blur_mat.set_shader_parameter("radius_px",
		BLUR_RADIUS[clampi(QualitySettings.shader_detail, 0, 2)])
	_blur_mat.set_shader_parameter("blur_amount", 0.0)
	# Do not let a focused LineEdit (map editor name field) eat keys while the
	# menu is up; the game itself is frozen below.
	get_viewport().gui_release_focus()
	if player != null and is_instance_valid(player):
		player.set("is_firing", false)
	_we_paused = not get_tree().paused
	get_tree().paused = true
	# The touch layer sits on CanvasLayer 10 (above the HUD), so its buttons
	# would float over the pause map. Park it with the audio.
	if mobile != null and is_instance_valid(mobile):
		_mobile_was_visible = mobile.visible
		if mobile.has_method("reset_input"):
			mobile.call("reset_input")
		mobile.visible = false
	_pause_audio(true)
	_begin_open_view()


## The title screen keeps `current_scene` until its 0.45 s music fade ends,
## even though `game_ready` has already enabled this menu. Pausing during that
## window would freeze the title's fade tween (and leave the title covering the
## game), so only pause when the game scene is current (or a dev harness has
## no current scene at all).
func _scene_allows_pause() -> bool:
	var scene := get_tree().current_scene
	return scene == null or scene.is_ancestor_of(self)


## The runtime map editor owns Esc and the whole viewport while it is active;
## pausing over it would freeze the edit session and steal the editor's keys.
## Treat it like the console: while editing, Esc belongs to the editor.
func _editor_active() -> bool:
	return editor != null and is_instance_valid(editor) \
		and bool(editor.get("editing"))


## Parked-car hijack and the NPC carjack struggle own gameplay input while
## their minigames are up (see hijack_minigame.gd / carjack_minigame.gd).
## Esc cancels the attempt instead of pausing.
func _player_hijacking() -> bool:
	if player != null and is_instance_valid(player):
		if player.has_method("is_hijacking") \
				and bool(player.call("is_hijacking")):
			return true
		if player.has_method("is_carjacking") \
				and bool(player.call("is_carjacking")):
			return true
	return false


func _cancel_hijack() -> void:
	if player == null or not is_instance_valid(player):
		return
	if player.has_method("is_hijacking") \
			and bool(player.call("is_hijacking")) \
			and player.has_method("cancel_hijack"):
		player.call("cancel_hijack")
	if player.has_method("is_carjacking") \
			and bool(player.call("is_carjacking")) \
			and player.has_method("cancel_carjack"):
		player.call("cancel_carjack")


## The containers need one layout pass before the map knows its pixel size;
## centring/framing one frame later avoids the first-open zero-size view.
func _begin_open_view() -> void:
	await get_tree().process_frame
	if _state != State.OPENING:
		return
	_map.refresh()
	if _waypoint_set:
		_map.frame_route(_route)
		# Only re-plan on open when the saved route is missing/stale. Keeping
		# the previous plan avoids a graph/query hitch when the player pauses
		# again right after setting a waypoint.
		var pos := _player_pos()
		if _force_reroute or not bool(_route.get("ok", false)) \
				or pos.distance_squared_to(_route_from) \
					> LIVE_REROUTE_MIN_DIST * LIVE_REROUTE_MIN_DIST:
			_queue_plan()
		else:
			_refresh_status()
	else:
		_map.center_on_player()
		_refresh_status()
	_resume_button.grab_focus()


func close() -> void:
	if _state == State.CLOSED or _state == State.CLOSING:
		return
	_state = State.CLOSING
	_t = 0.0
	get_viewport().gui_release_focus()


func _finish_close() -> void:
	_state = State.CLOSED
	_t = 0.0
	visible = false
	_content.modulate.a = 1.0
	_blur_mat.set_shader_parameter("blur_amount", 0.0)
	if _we_paused:
		_we_paused = false
		get_tree().paused = false
	if mobile != null and is_instance_valid(mobile):
		mobile.visible = _mobile_was_visible
	_pause_audio(false)


func _process(delta: float) -> void:
	match _state:
		State.OPENING:
			_t = minf(_t + delta / OPEN_TIME, 1.0)
			_apply_reveal(_ease_out(_t))
			if _t >= 1.0:
				_state = State.OPEN
		State.OPEN:
			_key_scroll(delta)
		State.CLOSING:
			_t = minf(_t + delta / CLOSE_TIME, 1.0)
			_apply_reveal(1.0 - _ease_out(_t))
			if _t >= 1.0:
				_finish_close()
		State.CLOSED:
			# A focus loss can arrive while the title is still handing over;
			# hold it until the game scene is current (and drop it if the
			# player returned before then).
			if _focus_lost:
				var win := get_window()
				if win != null and win.has_focus():
					_focus_lost = false
				elif _enabled and not _editor_active() \
						and _scene_allows_pause():
					open()
					if _state != State.CLOSED:
						_focus_lost = false
			_live_reroute(delta)


func _apply_reveal(k: float) -> void:
	var a := clampf(k, 0.0, 1.0)
	_blur_mat.set_shader_parameter("blur_amount", a)
	_content.modulate.a = a


static func _ease_out(t: float) -> float:
	var u := 1.0 - clampf(t, 0.0, 1.0)
	return 1.0 - u * u * u


func _key_scroll(delta: float) -> void:
	var pan := Vector2.ZERO
	if Input.is_physical_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		pan.x += 1.0
	if Input.is_physical_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		pan.x -= 1.0
	if Input.is_physical_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		pan.y += 1.0
	if Input.is_physical_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		pan.y -= 1.0
	if pan == Vector2.ZERO:
		return
	_map.scroll_step(pan.normalized() * KEY_SCROLL_SPEED * delta)


# ---------------------------------------------------------------- live route

## While the menu is closed, keep the minimap route current without paying an
## A* query every frame. A re-plan is only needed after the player leaves the
## planned path (or the map was edited); walking along the yellow line costs
## nothing.
func _live_reroute(delta: float) -> void:
	if not _waypoint_set or _pathfinder == null:
		return
	if player == null or not is_instance_valid(player):
		return
	_reroute_t += delta
	if _reroute_t < LIVE_REROUTE_INTERVAL:
		return
	_reroute_t = 0.0
	var pos := _player_pos()
	if not _force_reroute:
		if not bool(_route.get("ok", false)):
			# A failed plan retries only after a long move (or a map edit).
			if pos.distance_squared_to(_route_from) \
					< (LIVE_REROUTE_MIN_DIST * 2.0) * (LIVE_REROUTE_MIN_DIST * 2.0):
				return
		elif _dist_to_route(pos) < LIVE_REROUTE_DEVIATION:
			return
	_queue_plan()


## Distance from a world point to the planned street polyline, sampled (the
## path can be thousands of points on a cross-city route). Only called at the
## live re-plan tick.
func _dist_to_route(p: Vector2) -> float:
	var path: PackedVector2Array = _route.get("path", PackedVector2Array())
	if path.size() < 2:
		return INF
	var step := maxi(1, path.size() / 160)
	var best := INF
	for i in range(0, path.size() - 1, step):
		var j := mini(i + step, path.size() - 1)
		var q := Geometry2D.get_closest_point_to_segment(p, path[i], path[j])
		best = minf(best, p.distance_squared_to(q))
	return sqrt(best)


## SceneTree.paused freezes simulation but not AudioStreamPlayers, so the
## engine loop and traffic whooshes would keep humming behind the menu. Park
## every stream that was playing and restore exactly those on resume.
func _pause_audio(on: bool) -> void:
	if on:
		_paused_audio.clear()
		for cls in ["AudioStreamPlayer", "AudioStreamPlayer2D",
				"AudioStreamPlayer3D"]:
			for n in get_tree().root.find_children("*", cls, true, false):
				if n == null or not is_instance_valid(n):
					continue
				if bool(n.get("playing")) and not bool(n.get("stream_paused")):
					n.set("stream_paused", true)
					_paused_audio.append(n)
	else:
		for n in _paused_audio:
			if n != null and is_instance_valid(n):
				n.set("stream_paused", false)
		_paused_audio.clear()


func _update_route() -> void:
	_force_reroute = false
	if not _waypoint_set or _pathfinder == null:
		_route = {}
		_map.set_route(_route)
		route_changed.emit(_route, _waypoint, false)
		return
	var from := _player_pos()
	_route = _pathfinder.compute_route(from, _waypoint)
	_route_from = from
	_map.set_route(_route)
	route_changed.emit(_route, _waypoint, true)
	if _state == State.OPEN:
		_refresh_status()


func _on_waypoint_pressed(world: Vector2) -> void:
	_waypoint = world
	_waypoint_set = true
	_map.set_waypoint(world)
	# Paint the pin first, then plan on the following frame: the graph build
	# is a one-time hitch on the first waypoint of the session.
	if _status_title != null:
		_status_title.text = "PLANNING ROUTE…"
		_status_detail.text = "Building the street graph — one moment."
	_queue_plan()


## Every plan is tagged; a second click/map edit makes the older plan a no-op.
func _queue_plan() -> void:
	_plan_gen += 1
	_plan_async(_plan_gen)


func _plan_async(gen: int) -> void:
	await get_tree().process_frame
	if gen != _plan_gen:
		return
	_update_route()
	if _state == State.OPEN or _state == State.OPENING:
		_refresh_status()


func _on_waypoint_cleared() -> void:
	if not _waypoint_set:
		return
	_plan_gen += 1
	_waypoint_set = false
	_route = {}
	_map.clear_waypoint()
	_route_from = Vector2(1e20, 1e20)
	_refresh_status()
	route_changed.emit(_route, _waypoint, false)


func _on_map_changed() -> void:
	_map.mark_dirty()
	if _pathfinder != null:
		_pathfinder.invalidate()
	if _waypoint_set:
		_force_reroute = true


func _player_pos() -> Vector2:
	if player != null and is_instance_valid(player):
		return (player as Node2D).global_position
	return Vector2.ZERO


func _refresh_status() -> void:
	if _status_title == null:
		return
	if not _waypoint_set:
		_status_title.text = "NO WAYPOINT"
		_status_detail.text = "Click the map to drop a waypoint."
		return
	if not bool(_route.get("ok", false)):
		_status_title.text = "NO STREET ROUTE"
		_status_detail.text = \
			"No reachable road from here — the city road network may be empty."
		return
	var road_m := float(_route.get("road_length", 0.0)) * METERS_PER_WORLD_PX
	var total_m := float(_route.get("length", 0.0)) * METERS_PER_WORLD_PX
	var goal_off := float(_route.get("goal_offroad", 0.0)) * METERS_PER_WORLD_PX
	var title := "ROUTE · %s" % _fmt_meters(total_m)
	var access := "nearest street is %s from the waypoint" % _fmt_meters(goal_off)
	if goal_off < 4.0:
		access = "waypoint is on a street"
	_status_title.text = title
	_status_detail.text = "A* street distance %s · %s" % [
		_fmt_meters(road_m), access]


static func _fmt_meters(m: float) -> String:
	if m < 950.0:
		return "%d m" % int(round(m))
	return "%.2f km" % (m / 1000.0)


# ---------------------------------------------------------------- input

func _input(event: InputEvent) -> void:
	if event is InputEventJoypadButton:
		var je := event as InputEventJoypadButton
		if not je.pressed or je.button_index != JOY_BUTTON_START:
			return
		if _state == State.CLOSED:
			if not _enabled:
				return
			if _editor_active():
				return
			if _player_hijacking():
				_cancel_hijack()
				get_viewport().set_input_as_handled()
				return
			if console != null and is_instance_valid(console) \
					and console.has_method("is_open") \
					and bool(console.call("is_open")):
				return
			open()
			get_viewport().set_input_as_handled()
		elif _state == State.OPEN or _state == State.OPENING:
			close()
			get_viewport().set_input_as_handled()
		return
	if not (event is InputEventKey):
		return
	var ke := event as InputEventKey
	if not ke.pressed or ke.echo:
		return
	if ke.physical_keycode != KEY_ESCAPE:
		return
	if _state == State.CLOSED:
		if not _enabled:
			return
		if _editor_active():
			return
		# A parked-car hijack owns Esc while it is up: the first press
		# cancels the minigame instead of pausing behind it.
		if _player_hijacking():
			_cancel_hijack()
			get_viewport().set_input_as_handled()
			return
		# The console owns Esc while it is open (it closes itself), and a
		# focused text field (map-editor layer name) owns it too.
		if console != null and is_instance_valid(console) \
				and console.has_method("is_open") \
				and bool(console.call("is_open")):
			return
		var fo := get_viewport().gui_get_focus_owner()
		if fo is LineEdit or fo is TextEdit:
			return
		open()
		get_viewport().set_input_as_handled()
	elif _state == State.OPEN or _state == State.OPENING:
		close()
		get_viewport().set_input_as_handled()


func _notification(what: int) -> void:
	# Desktop alt-tab / clicking another window. Web tab switches can arrive as
	# the application notification instead of a Window signal.
	if what == MainLoop.NOTIFICATION_APPLICATION_FOCUS_OUT:
		_on_focus_lost()


func _on_focus_lost() -> void:
	_focus_lost = true
	if _editor_active():
		_focus_lost = false
		return
	if _enabled and _state == State.CLOSED and _scene_allows_pause():
		open()
		if _state != State.CLOSED:
			_focus_lost = false


# ---------------------------------------------------------------- UI

func _build_ui() -> void:
	_blur_rect = ColorRect.new()
	_blur_rect.name = "Blur"
	_blur_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_blur_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_blur_rect.color = Color(1, 1, 1, 1)
	_blur_mat = ShaderMaterial.new()
	_blur_mat.shader = BlurShader
	_blur_mat.set_shader_parameter("blur_amount", 0.0)
	_blur_mat.set_shader_parameter("radius_px", BLUR_RADIUS[2])
	_blur_mat.set_shader_parameter("detail_level", 2)
	_blur_rect.material = _blur_mat
	add_child(_blur_rect)

	_content = Control.new()
	_content.name = "Content"
	_content.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_content)

	_margin = MarginContainer.new()
	_margin.name = "Margin"
	_margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_content.add_child(_margin)

	var col := VBoxContainer.new()
	col.name = "Column"
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_theme_constant_override("separation", 13)
	_margin.add_child(col)
	_col = col

	# Header -----------------------------------------------------------------
	# Horizontal VON CITY lockup on the left, PAUSE hard right (see the pause
	# mockup). The map panel below carries all the interaction.
	var head := HBoxContainer.new()
	head.name = "Header"
	head.mouse_filter = Control.MOUSE_FILTER_IGNORE
	head.add_theme_constant_override("separation", 24)
	col.add_child(head)

	_logo = TextureRect.new()
	_logo.name = "Logo"
	_logo.texture = LogoTexture
	_logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_logo.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_logo.custom_minimum_size = Vector2(640, 100)
	_logo.mouse_filter = Control.MOUSE_FILTER_IGNORE
	head.add_child(_logo)

	_title_label = Label.new()
	_title_label.name = "Title"
	_title_label.text = "PAUSE"
	_title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_title_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_title_label.add_theme_font_override("font", _display_spaced)
	_title_label.add_theme_font_size_override("font_size", 56)
	_title_label.add_theme_color_override("font_color", Color(0.97, 0.98, 0.99))
	_title_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.45))
	_title_label.add_theme_constant_override("shadow_offset_x", 0)
	_title_label.add_theme_constant_override("shadow_offset_y", 2)
	head.add_child(_title_label)

	# Map --------------------------------------------------------------------
	_map_panel = PanelContainer.new()
	_map_panel.name = "MapPanel"
	_map_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	# Low render scales shrink the logical viewport (0.6x on the Chromebook
	# preset), so the map must not claim a fixed 220 px there or the footer and
	# hint get pushed off-screen. EXPAND_FILL gives it all leftover height.
	_map_panel.custom_minimum_size = Vector2(0, 120)
	_map_panel.clip_contents = true
	_map_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_map_panel.add_theme_stylebox_override("panel", _panel_style())
	col.add_child(_map_panel)

	_map = PauseMapScript.new()
	_map.name = "Map"
	_map_panel.add_child(_map)
	_map.waypoint_pressed.connect(_on_waypoint_pressed)
	_map.waypoint_cleared.connect(_on_waypoint_cleared)

	# Footer -----------------------------------------------------------------
	var foot := HBoxContainer.new()
	foot.name = "Footer"
	foot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	foot.add_theme_constant_override("separation", 20)
	col.add_child(foot)

	var status_box := VBoxContainer.new()
	status_box.name = "Status"
	status_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_box.add_theme_constant_override("separation", 1)
	foot.add_child(status_box)

	_status_title = Label.new()
	_status_title.name = "StatusTitle"
	_status_title.text = "NO WAYPOINT"
	_status_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_status_title.add_theme_font_override("font", _disp)
	_status_title.add_theme_font_size_override("font_size", 21)
	_status_title.add_theme_color_override("font_color", GOLD)
	_status_title.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	_status_title.add_theme_constant_override("outline_size", 5)
	status_box.add_child(_status_title)

	_status_detail = Label.new()
	_status_detail.name = "StatusDetail"
	_status_detail.text = "Click the map to drop a waypoint."
	_status_detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_detail.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_status_detail.add_theme_font_override("font", _mono)
	_status_detail.add_theme_font_size_override("font_size", 12)
	_status_detail.add_theme_color_override("font_color", MUTED)
	status_box.add_child(_status_detail)

	var buttons := HBoxContainer.new()
	buttons.name = "Buttons"
	buttons.mouse_filter = Control.MOUSE_FILTER_IGNORE
	buttons.alignment = BoxContainer.ALIGNMENT_END
	buttons.add_theme_constant_override("separation", 8)
	foot.add_child(buttons)

	_zoom_out_button = _make_button("−", 15, false)
	_zoom_out_button.tooltip_text = "Zoom out"
	_zoom_out_button.pressed.connect(func() -> void: _map.zoom_by(1.0 / 1.35))
	buttons.add_child(_zoom_out_button)

	_zoom_in_button = _make_button("+", 15, false)
	_zoom_in_button.tooltip_text = "Zoom in"
	_zoom_in_button.pressed.connect(func() -> void: _map.zoom_by(1.35))
	buttons.add_child(_zoom_in_button)

	_center_button = _make_button("CENTRE", 12, false)
	_center_button.tooltip_text = "Centre the map on the player"
	_center_button.pressed.connect(func() -> void: _map.center_on_player(false))
	buttons.add_child(_center_button)

	_clear_button = _make_button("CLEAR", 12, false)
	_clear_button.tooltip_text = "Remove the waypoint"
	_clear_button.pressed.connect(_on_waypoint_cleared)
	buttons.add_child(_clear_button)

	_resume_button = _make_button("RESUME", 16, true)
	_resume_button.pressed.connect(close)
	buttons.add_child(_resume_button)

	# Hint -------------------------------------------------------------------
	_hint = Label.new()
	_hint.name = "Hint"
	_hint.text = "Click map: waypoint   ·   Drag / WASD: scroll   ·   Wheel: zoom   ·   Right-click: clear   ·   Esc: resume"
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hint.add_theme_font_override("font", _mono)
	_hint.add_theme_font_size_override("font_size", 12)
	_hint.add_theme_color_override("font_color", HINT_TEXT)
	col.add_child(_hint)


func _fit_ui() -> void:
	if _margin == null:
		return
	var vp := get_viewport_rect().size
	if vp.x <= 0.0 or vp.y <= 0.0:
		return
	var mx := clampi(int(vp.x * 0.045), 14, 88)
	var my := clampi(int(vp.y * 0.035), 8, 44)
	var mb := clampi(int(vp.y * 0.058), 10, 68)
	_margin.add_theme_constant_override("margin_left", mx)
	_margin.add_theme_constant_override("margin_right", mx)
	_margin.add_theme_constant_override("margin_top", my)
	_margin.add_theme_constant_override("margin_bottom", mb)
	if _col != null:
		_col.add_theme_constant_override("separation",
			clampi(int(vp.y * 0.032), 6, 14))
	_logo.custom_minimum_size = Vector2(
		clampi(int(vp.x * 0.340), 150, 900),
		clampi(int(vp.y * 0.105), 36, 160))
	_title_label.add_theme_font_size_override("font_size",
		clampi(int(vp.y * 0.049), 20, 60))
	_status_title.add_theme_font_size_override("font_size",
		clampi(int(vp.y * 0.022), 13, 28))
	_status_detail.add_theme_font_size_override("font_size",
		clampi(int(vp.y * 0.013), 9, 16))
	_hint.add_theme_font_size_override("font_size",
		clampi(int(vp.y * 0.013), 9, 15))
	if vp.x < 780.0:
		_clear_button.text = "CLR"
		_center_button.text = "MID"
		_hint.text = "Click map: waypoint   ·   Drag: scroll   ·   Esc: resume"
	elif vp.x < 980.0:
		_clear_button.text = "CLEAR"
		_center_button.text = "CENTRE"
		_hint.text = "Click map: waypoint   ·   Drag / WASD: scroll   ·   Wheel: zoom   ·   Esc: resume"
	else:
		_clear_button.text = "CLEAR"
		_center_button.text = "CENTRE"
		_hint.text = "Click map: waypoint   ·   Drag / WASD: scroll   ·   Wheel: zoom   ·   Right-click: clear   ·   Esc: resume"


func _make_button(text: String, font_size: int, primary: bool) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_ALL
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.custom_minimum_size = Vector2(0, 34 if primary else 30)
	b.add_theme_font_override("font", _disp if primary else _mono)
	b.add_theme_font_size_override("font_size", font_size)
	b.add_theme_color_override("font_color",
		GOLD if primary else TEXT)
	b.add_theme_color_override("font_hover_color",
		Color(1.0, 0.95, 0.70) if primary else Color(1, 1, 1))
	b.add_theme_color_override("font_pressed_color", Color(0.95, 0.82, 0.45))
	b.add_theme_color_override("font_focus_color",
		GOLD if primary else Color(1, 1, 1))
	var normal := _button_style(
		Color(0.035, 0.045, 0.055, 0.92) if not primary else Color(0.085, 0.070, 0.028, 0.94),
		GOLD_BORDER if primary else Color(0.52, 0.56, 0.60, 0.52))
	var hover := _button_style(
		Color(0.06, 0.075, 0.090, 0.96) if not primary else Color(0.16, 0.13, 0.045, 0.97),
		Color(1.0, 0.88, 0.46, 0.9) if primary else Color(0.78, 0.82, 0.86, 0.75))
	var pressed := _button_style(
		Color(0.10, 0.09, 0.045, 0.96) if primary else Color(0.08, 0.10, 0.12, 0.96),
		Color(1.0, 0.78, 0.28, 0.95) if primary else Color(0.62, 0.70, 0.78, 0.7))
	var focus := _button_style(Color(0, 0, 0, 0), Color(1.0, 0.90, 0.52, 0.85))
	focus.set_border_width_all(1)
	b.add_theme_stylebox_override("normal", normal)
	b.add_theme_stylebox_override("hover", hover)
	b.add_theme_stylebox_override("pressed", pressed)
	b.add_theme_stylebox_override("focus", focus)
	var pad := 16 if primary else 10
	b.add_theme_constant_override("h_separation", 0)
	normal.content_margin_left = pad
	normal.content_margin_right = pad
	hover.content_margin_left = pad
	hover.content_margin_right = pad
	pressed.content_margin_left = pad
	pressed.content_margin_right = pad
	focus.content_margin_left = 2
	focus.content_margin_right = 2
	return b


func _panel_style() -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = PANEL_BG
	s.border_color = PANEL_BORDER
	s.set_border_width_all(1)
	s.set_corner_radius_all(4)
	s.set_content_margin_all(2)
	s.shadow_color = Color(0.0, 0.0, 0.0, 0.30)
	s.shadow_size = 6
	return s


static func _button_style(bg: Color, border: Color) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.set_border_width_all(1)
	s.set_corner_radius_all(3)
	s.content_margin_top = 5
	s.content_margin_bottom = 5
	return s


## Rubik ships as one variable font; pick a weight per role so the menu does
## not need three static files.
static func _font_weight(weight: int) -> FontVariation:
	var f := FontVariation.new()
	f.base_font = HudFont
	f.variation_opentype = {WGHT_TAG: weight}
	return f
