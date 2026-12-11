extends Control
## Runtime developer console (press `/` to open, `Esc` to close).
##
## A deliberately tiny command line for live tuning. It currently exposes the
## day/night clock: `set_time morning|noon|sunset|sunrise|night` snaps
## City3D's `time_of_day` to a named daylight state (the cycle keeps running
## afterwards), plus `show_coords [on|off]` which toggles a top-left debug
## readout of the player Node2D's world position, and `fraps [on|off]` which
## toggles a top-left FPS counter, and `dev_mode [on|off]` which enables the
## hover inspector for pedestrians / traffic cars (dev_inspect.gd; Ctrl+C
## copies the selected readout). Add new verbs as match arms in
## `_run_command()`.
##
## While the console is open it owns the keyboard: player input is disabled
## through the same `input_enabled` flag the map editor uses, and an active
## map-editor session is parked (then restored on close) so typed characters
## never place roads or fire the equipped weapon. The rest of the game keeps
## simulating behind the panel.

const MAX_LOG_LINES := 6
const PANEL_MAX_WIDTH := 840.0
const PANEL_HEIGHT := 180.0
const SCREEN_MARGIN := 16.0
## Height of one debug overlay line (coords / FPS), used to stack them.
const DEBUG_LINE_H := 24.0

## Named clock presets in hours (0 = midnight, 12 = noon). `sunset` and
## `sunrise` sit on the horizon, which is where City3D's warm dusk band peaks.
const TIME_PRESETS := {
	"morning": 8.0,
	"noon": 12.0,
	"sunset": 18.0,
	"sunrise": 6.0,
	"night": 0.0,
}
const TIME_PRESET_HINT := "morning|noon|sunset|sunrise|night"

var city3d: Node = null
var player: Node = null
var editor: Node = null

var _panel: PanelContainer
var _log: Label
var _entry: LineEdit
var _coords_label: Label
var _fps_label: Label
var _show_coords := false
var _show_fps := false
var _open := false
var _greeted := false
var _log_lines: Array[String] = []
var _player_input_was_enabled := true
var _editor_was_editing := false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	set_process_input(true)
	_build_ui()
	_panel.visible = false


## Hook the console to the live game nodes. All three are optional: the
## lookups fall back to the current scene's well-known child names.
func bind(city3d_node: Node, player_node: Node, editor_node: Node) -> void:
	city3d = city3d_node
	player = player_node
	editor = editor_node


func is_open() -> bool:
	return _open


func open() -> void:
	if _open:
		return
	_open = true
	# Park the map editor so typed keys and clicks stay in the console.
	_editor_was_editing = _editor() != null and bool(_editor().get("editing"))
	if _editor_was_editing and _editor().has_method("set_editing"):
		_editor().call("set_editing", false)
	_player_input_was_enabled = true
	var p := _player()
	if p != null:
		_player_input_was_enabled = bool(p.get("input_enabled"))
		p.set("input_enabled", false)
		p.set("is_firing", false)
	_panel.visible = true
	_entry.text = ""
	_entry.grab_focus()
	if not _greeted:
		_greeted = true
		_push_log("Von City console. Type `help` for commands.")
	_refresh_log()


func close() -> void:
	if not _open:
		return
	_open = false
	_panel.visible = false
	_entry.release_focus()
	_entry.text = ""
	if _editor_was_editing and _editor() != null \
			and _editor().has_method("set_editing"):
		# Restoring the editor also disables gameplay input again.
		_editor_was_editing = false
		_editor().call("set_editing", true)
	else:
		var p := _player()
		if p != null:
			p.set("input_enabled", _player_input_was_enabled)


func _input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var ke := event as InputEventKey
	if not ke.pressed or ke.echo:
		return
	if _open:
		if ke.physical_keycode == KEY_ESCAPE:
			close()
			get_viewport().set_input_as_handled()
		return
	if ke.physical_keycode != KEY_SLASH:
		return
	# Never steal `/` from another text field (e.g. the map editor's layer
	# name LineEdit).
	var fo := get_viewport().gui_get_focus_owner()
	if fo is LineEdit or fo is TextEdit:
		return
	open()
	get_viewport().set_input_as_handled()


# ---------------------------------------------------------------- commands

func _on_submit(text: String) -> void:
	var line := text.strip_edges()
	_entry.text = ""
	if line.is_empty():
		return
	_push_log("> " + line)
	_run_command(line)
	_entry.grab_focus()


func _run_command(line: String) -> void:
	if line.begins_with("/"):
		line = line.substr(1).strip_edges() # tolerate a leading slash
	var parts := line.split(" ", false)
	if parts.is_empty():
		return
	var cmd := parts[0].to_lower()
	match cmd:
		"set_time":
			if parts.size() < 2:
				_push_log("usage: set_time " + TIME_PRESET_HINT)
				return
			var preset := parts[1].to_lower()
			if not TIME_PRESETS.has(preset):
				_push_log("unknown time '%s' — use %s" % [preset, TIME_PRESET_HINT])
				return
			var city := _city3d()
			if city == null or not city.has_method("set_time_of_day"):
				_push_log("City3D is not available; cannot set the time.")
				return
			var hours: float = TIME_PRESETS[preset]
			city.call("set_time_of_day", hours)
			_push_log("time set to %s (%s)" % [preset, _format_hours(hours)])
		"time":
			var city := _city3d()
			if city == null or not city.has_method("get_time_of_day"):
				_push_log("City3D is not available; cannot read the time.")
				return
			var now := float(city.call("get_time_of_day"))
			_push_log("current time: %s" % _format_hours(now))
		"show_coords":
			var arg := ""
			if parts.size() >= 2:
				arg = parts[1].to_lower()
			match arg:
				"":
					set_show_coords(not _show_coords)
				"on", "1", "true", "show":
					set_show_coords(true)
				"off", "0", "false", "hide":
					set_show_coords(false)
				_:
					_push_log("usage: show_coords [on|off]")
					return
			_push_log("coords overlay %s" % ("on" if _show_coords else "off"))
		"fraps":
			var farg := ""
			if parts.size() >= 2:
				farg = parts[1].to_lower()
			match farg:
				"":
					set_show_fps(not _show_fps)
				"on", "1", "true", "show":
					set_show_fps(true)
				"off", "0", "false", "hide":
					set_show_fps(false)
				_:
					_push_log("usage: fraps [on|off]")
					return
			_push_log("fps overlay %s" % ("on" if _show_fps else "off"))
		"dev_mode":
			var darg := ""
			if parts.size() >= 2:
				darg = parts[1].to_lower()
			var inspector := _inspector()
			if inspector == null or not inspector.has_method("set_enabled") \
					or not inspector.has_method("is_enabled"):
				_push_log("developer inspector is unavailable.")
				return
			var want_on := not bool(inspector.call("is_enabled"))
			match darg:
				"", "toggle":
					pass
				"on", "1", "true", "show", "enable":
					want_on = true
				"off", "0", "false", "hide", "disable":
					want_on = false
				_:
					_push_log("usage: dev_mode [on|off]")
					return
			inspector.call("set_enabled", want_on)
			_push_log("dev mode %s" % ("on" if want_on else "off"))
			if want_on:
				_push_log("hover a pedestrian or traffic car; "
					+ "Ctrl+C copies the readout")
		"quality":
			if parts.size() < 2:
				_push_log("quality: %s (use low|medium|high|extreme)" % QualitySettings.preset_name())
				return
			var want := parts[1].to_lower()
			var idx := QualitySettings.PRESET_NAMES.find(want)
			if idx < 0:
				_push_log("unknown quality '%s' — use low|medium|high|extreme" % want)
				return
			# Session-only and deliberately pure: the command is a dev tool for
			# seeing one preset's exact values, so the player's saved knob
			# overrides are ignored for this run and nothing is written to disk.
			QualitySettings.apply(idx, false)
			# Material-dependent knobs (rim pass, prop shadows, shader detail,
			# water tessellation) are baked at build time, so rebuild the city.
			var c3 := _city3d()
			if c3 != null and c3.has_method("rebuild"):
				c3.call("rebuild")
			_push_log("quality set to %s (city rebuilding)" % QualitySettings.preset_name())
		"help":
			_push_log("commands: set_time " + TIME_PRESET_HINT
				+ " · time · show_coords [on|off] · fraps [on|off]"
				+ " · dev_mode [on|off] · quality [low|medium|high|extreme]"
				+ " · clear · help")
		"clear":
			_log_lines.clear()
			_refresh_log()
		_:
			_push_log("unknown command '%s' — type help" % cmd)


func _format_hours(hours: float) -> String:
	var h := fposmod(hours, 24.0)
	var hh := int(floor(h))
	var mm := int(round((h - float(hh)) * 60.0))
	if mm >= 60:
		mm = 0
		hh = (hh + 1) % 24
	return "%02d:%02d" % [hh, mm]


# ---------------------------------------------------------------- coords overlay

func set_show_coords(enabled: bool) -> void:
	_show_coords = enabled
	if _coords_label != null and is_instance_valid(_coords_label):
		_coords_label.visible = enabled
		if enabled:
			_refresh_coords()
		else:
			_coords_label.text = ""
	_layout_debug_labels()


func set_show_fps(enabled: bool) -> void:
	_show_fps = enabled
	if _fps_label != null and is_instance_valid(_fps_label):
		_fps_label.visible = enabled
		if enabled:
			_refresh_fps()
		else:
			_fps_label.text = ""
	_layout_debug_labels()


## Stack the top-left debug readouts so hiding one does not leave a blank line.
func _layout_debug_labels() -> void:
	var top := SCREEN_MARGIN
	if _fps_label != null and is_instance_valid(_fps_label) and _fps_label.visible:
		_fps_label.offset_top = top
		_fps_label.offset_bottom = top + DEBUG_LINE_H
		top += DEBUG_LINE_H
	if _coords_label != null and is_instance_valid(_coords_label) \
			and _coords_label.visible:
		_coords_label.offset_top = top
		_coords_label.offset_bottom = top + DEBUG_LINE_H


func _process(_delta: float) -> void:
	if _show_fps:
		_refresh_fps()
	if _show_coords:
		_refresh_coords()


func _refresh_fps() -> void:
	if _fps_label == null or not is_instance_valid(_fps_label):
		return
	_fps_label.text = "FPS: %d" % Engine.get_frames_per_second()


func _refresh_coords() -> void:
	if _coords_label == null or not is_instance_valid(_coords_label):
		return
	var p := _player()
	if p == null or not is_instance_valid(p):
		_coords_label.text = "player: (n/a)"
		return
	var pos: Vector2 = (p as Node2D).global_position
	_coords_label.text = "player: (%d, %d)" % [int(round(pos.x)), int(round(pos.y))]


# ---------------------------------------------------------------- log / UI

func _push_log(msg: String) -> void:
	_log_lines.append(msg)
	while _log_lines.size() > MAX_LOG_LINES:
		_log_lines.pop_front()
	_refresh_log()


func _refresh_log() -> void:
	if _log != null:
		_log.text = "\n".join(PackedStringArray(_log_lines))


func _city3d() -> Node:
	if city3d != null and is_instance_valid(city3d):
		return city3d
	var scene := get_tree().current_scene
	return scene.get_node_or_null("City3D") if scene != null else null


func _player() -> Node:
	if player != null and is_instance_valid(player):
		return player
	var scene := get_tree().current_scene
	return scene.get_node_or_null("Player") if scene != null else null


func _editor() -> Node:
	if editor != null and is_instance_valid(editor):
		return editor
	var scene := get_tree().current_scene
	return scene.get_node_or_null("MapEditor") if scene != null else null


## Sibling inspector Control created by main.gd under the same HUD CanvasLayer
## (see dev_inspect.gd). Kept as a lookup so the console needs no extra bind.
func _inspector() -> Node:
	var hud := get_parent()
	if hud == null:
		return null
	return hud.get_node_or_null("DevInspect")


static func _mono_font() -> Font:
	var font := SystemFont.new()
	font.font_names = PackedStringArray([
		"Consolas", "Cascadia Mono", "Courier New", "monospace"])
	font.allow_system_fallback = true
	return font


func _build_ui() -> void:
	var mono := _mono_font()

	_coords_label = Label.new()
	_coords_label.name = "CoordsLabel"
	_coords_label.anchor_left = 0.0
	_coords_label.anchor_top = 0.0
	_coords_label.anchor_right = 0.0
	_coords_label.anchor_bottom = 0.0
	_coords_label.offset_left = SCREEN_MARGIN
	_coords_label.offset_top = SCREEN_MARGIN
	_coords_label.offset_right = SCREEN_MARGIN + 400.0
	_coords_label.offset_bottom = SCREEN_MARGIN + DEBUG_LINE_H
	_coords_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_coords_label.focus_mode = Control.FOCUS_NONE
	_coords_label.add_theme_font_override("font", mono)
	_coords_label.add_theme_font_size_override("font_size", 14)
	_coords_label.add_theme_color_override("font_color", Color(0.85, 1.0, 0.88))
	_coords_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.8))
	_coords_label.add_theme_constant_override("shadow_offset_x", 1)
	_coords_label.add_theme_constant_override("shadow_offset_y", 1)
	_coords_label.visible = false
	add_child(_coords_label)

	_fps_label = Label.new()
	_fps_label.name = "FpsLabel"
	_fps_label.anchor_left = 0.0
	_fps_label.anchor_top = 0.0
	_fps_label.anchor_right = 0.0
	_fps_label.anchor_bottom = 0.0
	_fps_label.offset_left = SCREEN_MARGIN
	_fps_label.offset_top = SCREEN_MARGIN
	_fps_label.offset_right = SCREEN_MARGIN + 400.0
	_fps_label.offset_bottom = SCREEN_MARGIN + DEBUG_LINE_H
	_fps_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fps_label.focus_mode = Control.FOCUS_NONE
	_fps_label.add_theme_font_override("font", mono)
	_fps_label.add_theme_font_size_override("font_size", 14)
	_fps_label.add_theme_color_override("font_color", Color(0.85, 0.92, 1.0))
	_fps_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.8))
	_fps_label.add_theme_constant_override("shadow_offset_x", 1)
	_fps_label.add_theme_constant_override("shadow_offset_y", 1)
	_fps_label.visible = false
	add_child(_fps_label)

	_panel = PanelContainer.new()
	_panel.name = "ConsolePanel"
	_panel.anchor_left = 0.5
	_panel.anchor_right = 0.5
	_panel.anchor_top = 1.0
	_panel.anchor_bottom = 1.0
	_panel.offset_left = -PANEL_MAX_WIDTH * 0.5
	_panel.offset_right = PANEL_MAX_WIDTH * 0.5
	_panel.offset_top = -(PANEL_HEIGHT + SCREEN_MARGIN)
	_panel.offset_bottom = -SCREEN_MARGIN
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_panel.add_theme_stylebox_override("panel", _panel_style())
	add_child(_panel)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	_panel.add_child(col)

	_log = Label.new()
	_log.name = "Log"
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_log.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	_log.add_theme_font_override("font", mono)
	_log.add_theme_font_size_override("font_size", 14)
	_log.add_theme_color_override("font_color", Color(0.78, 0.95, 0.82))
	col.add_child(_log)

	_entry = LineEdit.new()
	_entry.name = "Entry"
	_entry.placeholder_text = "command… (help)"
	_entry.caret_blink = true
	_entry.clear_button_enabled = false
	_entry.add_theme_font_override("font", mono)
	_entry.add_theme_font_size_override("font_size", 16)
	_entry.add_theme_color_override("font_color", Color(0.92, 1.0, 0.94))
	_entry.add_theme_stylebox_override("normal", _entry_style())
	_entry.add_theme_stylebox_override("focus", _entry_style())
	_entry.text_submitted.connect(_on_submit)
	col.add_child(_entry)


func _panel_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.035, 0.05, 0.045, 0.90)
	style.border_color = Color(0.30, 0.72, 0.46, 0.85)
	style.set_border_width_all(1)
	style.set_corner_radius_all(4)
	style.set_content_margin_all(10)
	return style


func _entry_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.01, 0.02, 0.015, 0.85)
	style.border_color = Color(0.22, 0.52, 0.34, 0.85)
	style.set_border_width_all(1)
	style.set_corner_radius_all(3)
	style.content_margin_left = 8
	style.content_margin_right = 8
	style.content_margin_top = 3
	style.content_margin_bottom = 3
	return style
