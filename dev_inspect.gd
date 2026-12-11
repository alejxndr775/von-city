extends Control
## Developer inspect mode (`dev_mode on|off` in the runtime console).
##
## While enabled, the pedestrian or traffic car under the mouse pointer is
## ringed in the world and its live behavior state is printed in a top-right
## panel: route arc, state timers, head-look target, retaliation/flee state for
## walkers, and rail/junction/swerve/driver state for cars. Walkers also draw
## their walking paths as world-space outlines: every pedestrian shows a short
## faint stretch of its own sidewalk strip, and the hovered (sticky) walker
## adds its full route outline plus zebra ticks and its active crossing/dodge
## legs. Ctrl+C copies the
## readout to the OS clipboard so a live bug can be captured without adding
## print statements.
##
## Buildings are pickable too. Hovering one shows its footprint/height/texture
## state; a left click exports an editable, UV-unwrapped base texture
## (`user://building_textures/<id>/base.svg` + `layout.json`, see
## `building_texture.gd`), attaches it to the building and re-skins just the
## tower. After painting the sheet and saving it as `albedo.png` in the same
## folder, another click applies the painted image. X clears the texture (files
## are kept), Ctrl+click force-re-exports the base sheet, O opens the folder.
##
## Behavior is untouched: the inspector only formats the read-only snapshots
## exposed by `pedestrian.gd` / `car.gd` `debug_info()`, and maps the cursor to
## the 3D ground through `City3D.ground_point()` (the same un-projection the
## player's mouse aim uses). The selection is sticky until another body is
## hovered or dev mode is turned off, so a walker can keep moving while its
## readout is read and copied. Building hover is deliberately NOT sticky so a
## click can only ever export the building actually under the cursor.
##
## This Control is mouse-ignore and added before the pause menu, so it never
## takes GUI focus and the pause backdrop draws over it. Its `_input` handler
## consumes a left click only when a building is hovered (the texture export)
## and otherwise leaves events alone.

const BuildingTexture = preload("res://building_texture.gd")

const PANEL_MARGIN := 16.0
const PANEL_WIDTH := 520.0
const PANEL_FONT_SIZE := 13
## Pedestrian bodies are ~190 px tall at 1x; the ring test uses a radius around
## the root (body centre) rather than a physics shape (walkers have no body).
const PED_HIT_RADIUS := 170.0
## Cars are hit-tested as an oriented box using their own `hitbox_half()` plus
## this margin, so a long car is easy to pick without seeking its centre.
const CAR_HIT_MARGIN := 48.0
const COPY_FLASH_TIME := 1.6
## A dev click is the same left mouse button the player polls for firing; block
## the shot for this long so exporting a texture does not also shoot a wall.
const BUILDING_FIRE_BLOCK := 0.25
const BUILDING_COLOR := Color(0.45, 0.95, 1.0, 0.95)
const BUILDING_MSG_TIME := 4.0
## Walking-path outlines (see pedestrian.gd debug_path_*). Every walker draws
## its immediate strip window faintly; the hovered walker adds its full route,
## zebra ticks and active crossing/dodge legs on top.
const PED_PATH_COLOR := Color(0.45, 1.0, 0.62, 0.32)
const PED_PATH_WIDTH := 1.5
const PED_PATH_HOVER_WIDTH := 2.5
const PED_ZEBRA_COLOR := Color(1.0, 1.0, 1.0, 0.55)
const PED_CROSS_COLOR := Color(1.0, 0.9, 0.3, 0.95)
const PED_DODGE_COLOR := Color(1.0, 0.55, 0.2, 0.95)
const PED_PATH_MAX := 160
const PED_PATH_WINDOW_HALF := 2600.0
const PED_PATH_WINDOW_STEP := 300.0
const HINT_TEXT := "DEV MODE\nHover a pedestrian, traffic car or building.\nWalking paths draw as outlines.\nClick a building to export its texture.\nCtrl+C copies the readout."

var city3d: Node = null
var player: Node = null
var traffic: Node = null
var city: Node = null

var _enabled := false
var _panel: PanelContainer
var _label: Label
var _hover: Node2D = null
var _hover_fresh := false
var _hover_text := ""
var _hover_color := Color(0.45, 1.0, 0.62, 0.95)
var _hover_building := -1
var _building_msg := ""
var _building_msg_ok := true
var _building_msg_t := 0.0
var _copy_t := 0.0
var _copy_ok := false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	set_process_input(true)
	_build_ui()
	_panel.visible = false


## Hook the inspector to the live game nodes (main.gd passes City3D, Player,
## Traffic and City; all are optional and looked up lazily when missing).
func bind(city3d_node: Node, player_node: Node, traffic_node: Node,
		city_node: Node = null) -> void:
	city3d = city3d_node
	player = player_node
	traffic = traffic_node
	city = city_node


func is_enabled() -> bool:
	return _enabled


func set_enabled(enabled: bool) -> void:
	_enabled = enabled
	_copy_t = 0.0
	if not enabled:
		_hover = null
		_hover_building = -1
		_hover_text = ""
	_panel.visible = enabled
	_refresh()
	queue_redraw()


func _process(delta: float) -> void:
	if _copy_t > 0.0:
		_copy_t = maxf(_copy_t - delta, 0.0)
	if _building_msg_t > 0.0:
		_building_msg_t = maxf(_building_msg_t - delta, 0.0)
	if not _enabled:
		return
	if _hover != null and not is_instance_valid(_hover):
		_hover = null
	var world: Variant = _mouse_world()
	_hover_fresh = false
	if world != null:
		var hit := _pick_hover(world)
		_hover_fresh = hit != null
		if hit != null:
			_hover = hit
	# An actor under the cursor owns it; don't pick a building behind it.
	_hover_building = -1 if _hover_fresh else _pick_building_now()
	_refresh()
	queue_redraw()


func _input(event: InputEvent) -> void:
	if not _enabled:
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT \
				and not _ui_owns_input():
			var world: Variant = _mouse_world()
			# An actor under the cursor owns the click; never export a building
			# through a walker/car standing on it.
			if world != null and _pick_hover(world) == null:
				var idx := _pick_building_now()
				if idx >= 0:
					_export_building(idx, mb.ctrl_pressed or mb.meta_pressed)
					_block_player_fire()
					get_viewport().set_input_as_handled()
		return
	if not (event is InputEventKey):
		return
	var ke := event as InputEventKey
	if not ke.pressed or ke.echo:
		return
	# LineEdits (console, editor layer keys) own their keys, including Ctrl+C.
	var fo := get_viewport().gui_get_focus_owner()
	if fo is LineEdit or fo is TextEdit:
		return
	if ke.physical_keycode == KEY_C and (ke.ctrl_pressed or ke.meta_pressed):
		if _hover_text.is_empty():
			return
		DisplayServer.clipboard_set(_hover_text)
		_copy_ok = true
		_copy_t = COPY_FLASH_TIME
		_refresh()
		get_viewport().set_input_as_handled()
		return
	if _ui_owns_input():
		return
	if ke.physical_keycode == KEY_O and _hover_building >= 0:
		_open_building_folder()
		get_viewport().set_input_as_handled()
	elif ke.physical_keycode == KEY_X and _hover_building >= 0:
		_clear_building_texture()
		get_viewport().set_input_as_handled()


# ---------------------------------------------------------------- hit test

func _mouse_world() -> Variant:
	var c3 := _city3d()
	if c3 != null and c3.has_method("ground_point"):
		var hit: Variant = c3.call("ground_point",
			get_viewport().get_mouse_position())
		if hit != null:
			return hit
	# Fallback (headless harnesses / no 3D camera yet): the player's canvas
	# transform maps the cursor to the same 2D world the actors live in.
	var p := _player()
	if p is Node2D:
		return (p as Node2D).get_global_mouse_position()
	return null


func _pick_hover(world_v: Variant) -> Node2D:
	if world_v == null:
		return null
	var world: Vector2 = world_v
	var best: Node2D = null
	var best_d := INF
	for c in get_tree().get_nodes_in_group("pedestrians"):
		if not (c is Node2D) or (c as Node).is_queued_for_deletion():
			continue
		var ped := c as Node2D
		var radius := PED_HIT_RADIUS * maxf(ped.scale.x, 0.5)
		var d := ped.global_position.distance_to(world)
		if d <= radius and d < best_d:
			best_d = d
			best = ped
	var fleet: Array = []
	var t := _traffic()
	if t != null and t.has_method("traffic_cars"):
		fleet = t.call("traffic_cars")
	else:
		fleet = get_tree().get_nodes_in_group("traffic_cars")
	for c in fleet:
		if not (c is Node2D) or (c as Node).is_queued_for_deletion():
			continue
		var car := c as Node2D
		if not car.has_method("hitbox_half"):
			continue
		var half: Vector2 = car.call("hitbox_half")
		var local := (world - car.global_position).rotated(-car.rotation)
		if absf(local.x) <= half.x + CAR_HIT_MARGIN \
				and absf(local.y) <= half.y + CAR_HIT_MARGIN:
			var d := car.global_position.distance_to(world)
			if d < best_d:
				best_d = d
				best = car
	return best


# ---------------------------------------------------------------- buildings

## Building under the cursor right now (-1 when none). Unlike actors this pick
## is not sticky: a click may only ever export the building being hovered.
func _pick_building_now() -> int:
	var c := _city()
	if c == null or not c.has_method("building_at"):
		return -1
	var world: Variant = _mouse_world()
	if world == null:
		return -1
	return int(c.call("building_at", world as Vector2))


## True while another tool owns input (map editor placing, console typing), so
## a dev click cannot place a road and export a texture at the same time.
func _ui_owns_input() -> bool:
	var scene := get_tree().current_scene
	if scene != null:
		var ed := scene.get_node_or_null("MapEditor")
		if ed != null and bool(ed.get("editing")):
			return true
		var hj := scene.get_node_or_null("HijackMinigame")
		if hj != null and hj.has_method("is_open") and bool(hj.call("is_open")):
			return true
		var cj := scene.get_node_or_null("CarjackMinigame")
		if cj != null and cj.has_method("is_open") and bool(cj.call("is_open")):
			return true
	var parent := get_parent()
	var con := parent.get_node_or_null("Console") if parent != null else null
	return con != null and con.has_method("is_open") and bool(con.call("is_open"))


func _block_player_fire() -> void:
	var p := _player()
	if p != null and p.has_method("block_fire"):
		p.call("block_fire", BUILDING_FIRE_BLOCK)


## Export the editable UV sheet for building `idx` (or apply the existing one)
## and re-skin just the tower node. The building dict keeps the folder path, so
## a later F5 save remembers the texture.
func _export_building(idx: int, force: bool) -> void:
	var c := _city()
	if c == null:
		return
	var arr: Array = c.get("buildings") if c.get("buildings") != null else []
	if idx < 0 or idx >= arr.size():
		return
	var b: Dictionary = arr[idx]
	var c3 := _city3d()
	var height_scale := 1.0
	if c3 != null and c3.has_method("building_height_scale"):
		height_scale = float(c3.call("building_height_scale"))
	var res := BuildingTexture.export(b, idx, height_scale, force)
	var dir := String(res.get("dir", ""))
	if not bool(res.get("ok", false)):
		_set_building_msg("EXPORT FAILED: " + String(res.get("error", "?")), false)
		return
	c.call("set_building_texture", idx, dir)
	if c3 != null and c3.has_method("refresh_towers"):
		c3.call("refresh_towers")
	var tex := BuildingTexture.texture_file(dir)
	var tex_name := tex.get_file() if not tex.is_empty() else "no texture"
	var extra := ""
	var wrote: Array = res.get("wrote", [])
	if not wrote.is_empty():
		extra = "  (" + ", ".join(wrote) + ")"
	var atlas: Vector2i = res.get("atlas", Vector2i.ZERO)
	_set_building_msg("BUILDING %d -> %s  atlas %dx%d%s" % [
		idx, tex_name, atlas.x, atlas.y, extra], true)


func _open_building_folder() -> void:
	var c := _city()
	var arr: Array = c.get("buildings") if c != null and c.get("buildings") != null else []
	if _hover_building < 0 or _hover_building >= arr.size():
		return
	var b: Dictionary = arr[_hover_building] as Dictionary
	var dir := _building_texture_dir(b)
	if OS.has_feature("web"):
		_set_building_msg("FOLDER " + dir, true)
		return
	var err := OS.shell_open(ProjectSettings.globalize_path(dir))
	if err == OK:
		_set_building_msg("OPENED " + dir, true)
	else:
		_set_building_msg("CANNOT OPEN " + dir + " (err %d)" % err, false)


## Revert a building to the normal vertex-coloured tower. The exported files
## stay on disk, so re-clicking restores the texture without re-painting.
func _clear_building_texture() -> void:
	var c := _city()
	var idx := _hover_building
	var arr: Array = c.get("buildings") if c != null and c.get("buildings") != null else []
	if c == null or idx < 0 or idx >= arr.size():
		return
	var dir := _building_texture_dir(arr[idx] as Dictionary)
	c.call("set_building_texture", idx, "")
	var c3 := _city3d()
	if c3 != null and c3.has_method("refresh_towers"):
		c3.call("refresh_towers")
	_set_building_msg("TEXTURE CLEARED  " + dir, true)


func _set_building_msg(msg: String, ok: bool) -> void:
	_building_msg = msg
	_building_msg_ok = ok
	_building_msg_t = BUILDING_MSG_TIME
	_refresh()


## The building's attached folder when it has one (authoritative, and what
## City3D loads), else the folder a fresh export would use. Keeps the panel
## honest if the building was moved/scaled after the export.
func _building_texture_dir(b: Dictionary) -> String:
	var stored := String(b.get("texture", ""))
	if not stored.is_empty():
		return stored
	return BuildingTexture.dir_for(b)


# ---------------------------------------------------------------- readout

func _refresh() -> void:
	if _panel == null:
		return
	var text := ""
	_hover_color = Color(0.45, 1.0, 0.62, 0.95)
	var has_actor := _hover != null and is_instance_valid(_hover) \
		and _hover.has_method("debug_info")
	if has_actor and (_hover_fresh or _hover_building < 0):
		var info: Dictionary = _hover.call("debug_info")
		text = _format_info(info)
		if bool(info.get("hostile", false)):
			_hover_color = Color(1.0, 0.45, 0.40, 0.95)
		elif bool(info.get("derailed", false)) or bool(info.get("crashed", false)):
			_hover_color = Color(1.0, 0.78, 0.35, 0.95)
	elif _hover_building >= 0:
		# A building under the cursor takes priority over a previously picked
		# (sticky) actor, otherwise the building readout would be unreachable
		# after the first walker/car hover.
		text = _format_building(_hover_building)
		_hover_color = BUILDING_COLOR
	elif has_actor:
		var info: Dictionary = _hover.call("debug_info")
		text = _format_info(info)
		if bool(info.get("hostile", false)):
			_hover_color = Color(1.0, 0.45, 0.40, 0.95)
		elif bool(info.get("derailed", false)) or bool(info.get("crashed", false)):
			_hover_color = Color(1.0, 0.78, 0.35, 0.95)
	else:
		_hover = null
	_hover_text = text
	if text.is_empty():
		text = HINT_TEXT
	else:
		text += "\n\nCtrl+C  copy readout"
	if _building_msg_t > 0.0 and not _building_msg.is_empty():
		text += "\n" + ("> " if _building_msg_ok else "! ") + _building_msg
	if _copy_t > 0.0:
		text += "\n" + ("Copied to clipboard." if _copy_ok else "Clipboard copy failed.")
	if _label.text != text:
		_label.text = text
	var minimum := _panel.get_combined_minimum_size()
	var want := Vector2(maxf(PANEL_WIDTH, minimum.x), minimum.y)
	if _panel.size != want:
		_panel.size = want
	var vp := get_viewport_rect().size
	var target_pos := Vector2(
		maxf(PANEL_MARGIN, vp.x - want.x - PANEL_MARGIN), PANEL_MARGIN)
	if _panel.position != target_pos:
		_panel.position = target_pos


func _format_info(info: Dictionary) -> String:
	if String(info.get("kind", "")) == "pedestrian":
		return _format_ped(info)
	return _format_car(info)


func _format_building(idx: int) -> String:
	var c := _city()
	var arr: Array = c.get("buildings") if c != null and c.get("buildings") != null else []
	if idx < 0 or idx >= arr.size():
		return ""
	var b: Dictionary = arr[idx]
	var pos: Vector2 = b.get("pos", Vector2.ZERO)
	var size: Vector2 = b.get("size", Vector2.ZERO)
	var height := float(b.get("height", 0.0))
	var c3 := _city3d()
	var height_scale := 1.0
	if c3 != null and c3.has_method("building_height_scale"):
		height_scale = float(c3.call("building_height_scale"))
	var faces := BuildingTexture.face_count(b)
	var dir := _building_texture_dir(b)
	var tex := BuildingTexture.texture_file(dir)
	var layout := BuildingTexture.load_layout(dir)
	var lines := PackedStringArray()
	lines.append("BUILDING  #%d  %s" % [idx,
		"outline" if b.has("points") else "rect"])
	lines.append("centre   %s   player d %s" % [_fmt_vec(pos), _dist_label(pos)])
	lines.append("foot     %d x %d   h %d -> %d visual" % [
		int(round(size.x)), int(round(size.y)),
		int(round(height)), int(round(height * height_scale))])
	lines.append("faces    %d walls + roof" % maxi(faces - 1, 0))
	if tex.is_empty():
		lines.append("texture  none")
	else:
		var file_name := tex.get_file()
		var tex_size := BuildingTexture.image_size(dir)
		var atlas := BuildingTexture.atlas_size(dir)
		var tex_line := "texture  " + file_name
		if tex_size != Vector2i.ZERO:
			tex_line += "  %dx%d" % [tex_size.x, tex_size.y]
		if file_name.begins_with("base."):
			tex_line += "  (base sheet)"
		lines.append(tex_line)
		if file_name.begins_with("base."):
			lines.append("hint     save painted art as albedo.png")
		if atlas.x > 0:
			lines.append("atlas    %dx%d" % [atlas.x, atlas.y])
			if tex_size.x > 0 and tex_size.y > 0:
				var ar := float(tex_size.x) / float(tex_size.y)
				var ar_atlas := float(atlas.x) / float(atlas.y)
				if absf(ar - ar_atlas) > ar_atlas * 0.01:
					lines.append("WARNING  texture aspect != atlas")
					lines.append("         export %dx%d (or a plain 2x)" % [
						atlas.x, atlas.y])
		var saved: Array = layout.get("faces", []) if not layout.is_empty() else []
		if saved.is_empty():
			lines.append("layout   missing -> Ctrl+click re-export")
		elif saved.size() != faces:
			lines.append("layout   MISMATCH %d/%d -> Ctrl+click" % [
				saved.size(), faces])
	lines.append("folder   " + dir)
	lines.append("LMB export / apply   Ctrl+LMB re-export")
	lines.append("X clear texture   O open folder")
	return "\n".join(lines)


func _format_ped(d: Dictionary) -> String:
	var pos: Vector2 = d.get("pos", Vector2.ZERO)
	var step: Vector2 = d.get("step", Vector2.ZERO)
	var fps := maxf(float(Engine.get_frames_per_second()), 1.0)
	var route_len := float(d.get("route_len", 0.0))
	var s := float(d.get("s", 0.0))
	var pct := 100.0 * s / maxf(route_len, 1.0)
	var look_on := bool(d.get("look_has_target", false))
	var look_node := String(d.get("look_node", ""))
	var lines := PackedStringArray()
	lines.append("PEDESTRIAN  " + String(d.get("id", "?")))
	lines.append("pos      %s   player d %s" % [
		_fmt_vec(pos), _dist_label(pos)])
	lines.append("state    %-6s  %.2fs" % [
		String(d.get("state", "?")), float(d.get("state_t", 0.0))])
	lines.append("nerve    %-4s  hp %d/%d%s" % [
		String(d.get("bravery", "?")),
		int(round(float(d.get("health", 0.0)))),
		int(round(float(d.get("health_max", 0.0)))),
		"  broken" if bool(d.get("bravery_dropped", false)) else ""])
	lines.append("speed    %d px/s  moving %d" % [
		int(round(float(d.get("speed", 0.0)))),
		int(round(step.length() * fps))])
	lines.append("route    len %d  w %d  layer %d  %s" % [
		int(round(route_len)),
		int(round(float(d.get("route_width", 0.0)))),
		int(d.get("route_layer", 0)),
		String(d.get("sidewalk", "both"))])
	lines.append("arc      %d/%d (%.0f%%)  side %s  dir %s" % [
		int(round(s)), int(round(route_len)), pct,
		_signed(int(d.get("side", 1))), _signed(int(d.get("dir", 1)))])
	lines.append("marks    zebra %d  block %d  junction %d" % [
		int(d.get("zebra_count", 0)),
		int(d.get("block_count", 0)),
		int(d.get("junction_count", 0))])
	lines.append("cross    cd %.2fs  wait %.2fs  pending %s" % [
		float(d.get("cross_cd", 0.0)), float(d.get("wait_dur", 0.0)),
		"yes" if bool(d.get("pending_zebra", false)) else "no"])
	lines.append("avoid    hold %s %.2fs  target %d" % [
		"yes" if bool(d.get("avoid_hold", false)) else "no",
		float(d.get("avoid_hold_t", 0.0)),
		int(round(float(d.get("avoid_target", 0.0))))])
	lines.append("look     %s  score %.2f  hold %.2fs" % [
		String(d.get("look_kind", "")) if look_on else "none",
		float(d.get("look_score", 0.0)),
		float(d.get("look_hold", 0.0))])
	lines.append("head     %s deg  body %s deg" % [
		_fmt_deg(float(d.get("look_yaw", 0.0))),
		_fmt_deg(float(d.get("body_look", 0.0)))])
	lines.append("target   %s  %s" % [
		look_node if not look_node.is_empty() else "-",
		_fmt_vec(d.get("look_target", Vector2.ZERO)) if look_on else "-"])
	lines.append("combat   " + _ped_combat(d))
	return "\n".join(lines)


func _ped_combat(d: Dictionary) -> String:
	if bool(d.get("dead", false)):
		return "down"
	if bool(d.get("hostile", false)):
		var target := String(d.get("hostile_target", ""))
		var tail := ("  -> " + target) if not target.is_empty() else ""
		return "HOSTILE %.1fs  fire %.2fs%s" % [
			float(d.get("hostile_t", 0.0)),
			float(d.get("fire_cd", 0.0)), tail]
	if bool(d.get("brawl", false)):
		return "brawling  jab %.2fs" % float(d.get("brawl_cd", 0.0))
	var flee := float(d.get("flee_t", 0.0))
	if flee > 0.0:
		return "fleeing %.1fs  x%.1f" % [flee, float(d.get("flee_mult", 1.0))]
	return "calm"


func _format_car(d: Dictionary) -> String:
	var pos: Vector2 = d.get("pos", Vector2.ZERO)
	var vel: Vector2 = d.get("velocity", Vector2.ZERO)
	var route_len := float(d.get("route_len", 0.0))
	var s := float(d.get("s", 0.0))
	var pct := 100.0 * s / maxf(route_len, 1.0)
	var shown_speed := float(d.get("speed", 0.0))
	if bool(d.get("player_driven", false)):
		shown_speed = absf(float(d.get("drive_speed", 0.0)))
	var flags := PackedStringArray()
	if bool(d.get("claimed", false)):
		flags.append("claimed")
	if bool(d.get("oneway", false)):
		flags.append("oneway")
	if bool(d.get("derailed", false)):
		flags.append("derailed")
	if bool(d.get("crashed", false)):
		flags.append("crashed")
	var driver := "AI"
	if bool(d.get("player_driven", false)):
		driver = "player"
	elif bool(d.get("driver_down", false)):
		driver = "down"
	var lines := PackedStringArray()
	lines.append("CAR  " + String(d.get("id", "?")))
	lines.append("pos      %s   player d %s" % [
		_fmt_vec(pos), _dist_label(pos)])
	lines.append("speed    %d px/s  vel %d" % [
		int(round(shown_speed)), int(round(vel.length()))])
	lines.append("rail     route %d  s %d/%d (%.0f%%)  dir %s" % [
		int(d.get("route", -1)), int(round(s)), int(round(route_len)), pct,
		_signed(int(d.get("dir", 1)))])
	lines.append("lane     offset %s  base %s" % [
		_signed(int(round(float(d.get("lane_offset", 0.0))))),
		_signed(int(round(float(d.get("base_lane", 0.0)))))])
	lines.append("mode     " + _car_mode(d))
	lines.append("driver   " + driver)
	lines.append("flags    %s  damage %.2f" % [
		", ".join(flags) if not flags.is_empty() else "-",
		float(d.get("damage", 0.0))])
	lines.append("turn     " + _car_turn(d))
	lines.append("swerve   %s%s  hold %.2fs  tbone %.1fs" % [
		"on" if bool(d.get("swerve_on", false)) else "off",
		"/phys" if bool(d.get("swerve_phys", false)) else "",
		float(d.get("swerve_hold", 0.0)),
		float(d.get("tbone_boost", 0.0))])
	return "\n".join(lines)


func _car_mode(d: Dictionary) -> String:
	if bool(d.get("player_driven", false)):
		return "driver physics"
	if bool(d.get("driver_down", false)):
		return "driver down (coast)"
	if bool(d.get("derailed", false)):
		return "derailed slide"
	if bool(d.get("turn_active", false)):
		return "junction turn"
	if bool(d.get("swerve_phys", false)):
		return "evasive swerve"
	if bool(d.get("crashed", false)):
		return "crash upset"
	return "rail AI"


func _car_turn(d: Dictionary) -> String:
	var plan: Dictionary = d.get("turn_plan", {})
	if plan.is_empty():
		return "-"
	return "%s%s  junc %d  road %d  dir %s  block %.2fs" % [
		"ACTIVE " if bool(d.get("turn_active", false)) else "",
		String(plan.get("cat", "?")),
		int(plan.get("junc", -1)),
		int(plan.get("road", -1)),
		_signed(int(plan.get("dir", 1))),
		float(d.get("turn_block_t", 0.0))]


# ---------------------------------------------------------------- marker

func _draw() -> void:
	if not _enabled:
		return
	var c3 := _city3d()
	if c3 == null or not c3.has_method("world_to_screen"):
		return
	_draw_ped_paths(c3)
	var has_actor := _hover != null and is_instance_valid(_hover)
	if has_actor and (_hover_fresh or _hover_building < 0):
		_draw_actor_marker(c3)
		_draw_hover_ped_path(c3)
		return
	if _hover_building >= 0:
		_draw_building_marker(c3)
		return
	if has_actor:
		_draw_actor_marker(c3)
		_draw_hover_ped_path(c3)


## Walking-path outlines for every pedestrian: a short window of each walker's
## own sidewalk strip, drawn faintly under the actor markers. The hovered
## (sticky) walker's full route, zebra ticks and active crossing/dodge legs
## are drawn separately on top (see _draw_hover_ped_path).
func _draw_ped_paths(c3: Node) -> void:
	var vp := get_viewport_rect().size
	var margin := 1200.0
	for c in get_tree().get_nodes_in_group("pedestrians"):
		if not (c is Node2D) or (c as Node).is_queued_for_deletion():
			continue
		var ped := c as Node2D
		if not ped.has_method("debug_path_window"):
			continue
		var center: Vector2 = c3.call("world_to_screen", ped.global_position)
		if center.x < -margin or center.y < -margin \
				or center.x > vp.x + margin or center.y > vp.y + margin:
			continue
		var pts: PackedVector2Array = ped.call("debug_path_window",
			PED_PATH_WINDOW_HALF, PED_PATH_WINDOW_STEP)
		_draw_screen_polyline(c3, pts, PED_PATH_COLOR, PED_PATH_WIDTH)
		if ped.has_method("debug_path_extra"):
			_draw_ped_extra(c3, ped.call("debug_path_extra"),
				PED_PATH_WIDTH)


## Full route outline for the hovered walker (sticky selection): the whole
## sidewalk strip plus one tick per zebra on its road, the active
## crossing/dodge legs on top, and a short heading tick showing its current
## travel direction along the strip.
func _draw_hover_ped_path(c3: Node) -> void:
	if _hover == null or not is_instance_valid(_hover):
		return
	var ped := _hover as Node2D
	if ped == null or not ped.has_method("debug_path_full"):
		return
	var full: PackedVector2Array = ped.call("debug_path_full", PED_PATH_MAX)
	_draw_screen_polyline(c3, full, _hover_color, PED_PATH_HOVER_WIDTH)
	if ped.has_method("debug_zebra_ticks"):
		var ticks: PackedVector2Array = ped.call("debug_zebra_ticks")
		var i := 0
		while i + 1 < ticks.size():
			var a: Vector2 = c3.call("world_to_screen", ticks[i])
			var b: Vector2 = c3.call("world_to_screen", ticks[i + 1])
			draw_line(a, b, PED_ZEBRA_COLOR, 1.5, true)
			i += 2
	if ped.has_method("debug_path_extra"):
		_draw_ped_extra(c3, ped.call("debug_path_extra"),
			PED_PATH_HOVER_WIDTH)
	# Heading tick: the strip tangent times the walker's travel sign.
	if ped.has_method("route_tangent"):
		var tan: Vector2 = ped.call("route_tangent")
		if tan.length_squared() > 0.5:
			var dir := 1
			var dv: Variant = ped.get("dir_sign")
			if dv is int or dv is float:
				dir = 1 if int(dv) >= 0 else -1
			var from: Vector2 = c3.call("world_to_screen", ped.global_position)
			var to: Vector2 = c3.call("world_to_screen",
				ped.global_position + tan.normalized() * float(dir) * 600.0)
			draw_line(from, to, _hover_color, PED_PATH_HOVER_WIDTH, true)
			var tip := (to - from).normalized() * 10.0
			if tip.length_squared() > 0.01:
				var n := Vector2(-tip.y, tip.x) * 0.6
				draw_line(to, to - tip + n, _hover_color,
					PED_PATH_HOVER_WIDTH, true)
				draw_line(to, to - tip - n, _hover_color,
					PED_PATH_HOVER_WIDTH, true)


## Crossing (yellow) and dodge (orange) legs of a walking-path outline.
func _draw_ped_extra(c3: Node, extra: Dictionary, width: float) -> void:
	if extra.has("crossing"):
		var cross: PackedVector2Array = extra["crossing"]
		_draw_screen_polyline(c3, cross, PED_CROSS_COLOR, width + 0.5)
	if extra.has("dodge"):
		var dodge: PackedVector2Array = extra["dodge"]
		_draw_screen_polyline(c3, dodge, PED_DODGE_COLOR, width + 0.5)


## World-space polyline projected through City3D (top-down camera).
func _draw_screen_polyline(c3: Node, world: PackedVector2Array,
		color: Color, width: float) -> void:
	if world.size() < 2:
		return
	var pts := PackedVector2Array()
	pts.resize(world.size())
	for i in range(world.size()):
		pts[i] = c3.call("world_to_screen", world[i])
	draw_polyline(pts, color, width, true)


func _draw_actor_marker(c3: Node) -> void:
	if _hover.has_method("hitbox_half"):
		var half: Vector2 = _hover.call("hitbox_half")
		var rot := _hover.rotation
		var base := _hover.global_position
		var corners := [
			Vector2(-half.x, -half.y), Vector2(half.x, -half.y),
			Vector2(half.x, half.y), Vector2(-half.x, half.y),
			Vector2(-half.x, -half.y),
		]
		var pts := PackedVector2Array()
		for corner in corners:
			pts.append(c3.call("world_to_screen",
				base + (corner as Vector2).rotated(rot)))
		draw_polyline(pts, _hover_color, 2.0, true)
	else:
		var center: Vector2 = _hover.global_position
		var screen: Vector2 = c3.call("world_to_screen", center)
		var edge: Vector2 = c3.call("world_to_screen",
			center + Vector2(PED_HIT_RADIUS * maxf(_hover.scale.x, 0.5), 0.0))
		var radius := maxf(screen.distance_to(edge), 10.0)
		draw_arc(screen, radius, 0.0, TAU, 48, _hover_color, 2.0, true)
		draw_circle(screen, 3.0, _hover_color)


## Footprint outline of the hovered building, plus one short tick per wall
## showing the a -> b direction the texture is laid out along.
func _draw_building_marker(c3: Node) -> void:
	var c := _city()
	var arr: Array = c.get("buildings") if c != null and c.get("buildings") != null else []
	if _hover_building < 0 or _hover_building >= arr.size():
		return
	var b: Dictionary = arr[_hover_building]
	var poly := BuildingTexture.footprint(b)
	if poly.size() < 3:
		return
	var pts := PackedVector2Array()
	for q in poly:
		pts.append(c3.call("world_to_screen", q))
	pts.append(pts[0])
	draw_polyline(pts, BUILDING_COLOR, 2.0, true)
	for i in range(poly.size()):
		var a := poly[i]
		var bb := poly[(i + 1) % poly.size()]
		var mid := (a + bb) * 0.5
		var s: Vector2 = c3.call("world_to_screen", mid)
		var e: Vector2 = c3.call("world_to_screen",
			mid + (bb - a).normalized() * 260.0)
		draw_line(s, e, BUILDING_COLOR, 2.0, true)
		draw_circle(e, 3.0, BUILDING_COLOR)


# ---------------------------------------------------------------- helpers

func _fmt_vec(v: Vector2) -> String:
	return "(%d, %d)" % [int(round(v.x)), int(round(v.y))]


func _signed(v: int) -> String:
	return ("+%d" % v) if v >= 0 else str(v)


func _fmt_deg(rad: float) -> String:
	var deg := int(round(rad_to_deg(rad)))
	return ("+%d" % deg) if deg >= 0 else str(deg)


func _dist_label(pos: Vector2) -> String:
	var p := _player()
	if p is Node2D:
		return "%d" % int(round(
			pos.distance_to((p as Node2D).global_position)))
	return "?"


func _city3d() -> Node:
	if city3d != null and is_instance_valid(city3d):
		return city3d
	var scene := get_tree().current_scene
	return scene.get_node_or_null("City3D") if scene != null else null


func _city() -> Node:
	if city != null and is_instance_valid(city):
		return city
	var scene := get_tree().current_scene
	return scene.get_node_or_null("City") if scene != null else null


func _player() -> Node:
	if player != null and is_instance_valid(player):
		return player
	var scene := get_tree().current_scene
	return scene.get_node_or_null("Player") if scene != null else null


func _traffic() -> Node:
	if traffic != null and is_instance_valid(traffic):
		return traffic
	var scene := get_tree().current_scene
	return scene.get_node_or_null("Traffic") if scene != null else null


static func _mono_font() -> Font:
	var font := SystemFont.new()
	font.font_names = PackedStringArray([
		"Consolas", "Cascadia Mono", "Courier New", "monospace"])
	font.allow_system_fallback = true
	return font


func _build_ui() -> void:
	_panel = PanelContainer.new()
	_panel.name = "DevInspectPanel"
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.custom_minimum_size = Vector2(PANEL_WIDTH, 0.0)
	_panel.add_theme_stylebox_override("panel", _panel_style())
	add_child(_panel)

	_label = Label.new()
	_label.name = "Readout"
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	_label.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	_label.add_theme_font_override("font", _mono_font())
	_label.add_theme_font_size_override("font_size", PANEL_FONT_SIZE)
	_label.add_theme_color_override("font_color", Color(0.80, 1.0, 0.85))
	_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.85))
	_label.add_theme_constant_override("shadow_offset_x", 1)
	_label.add_theme_constant_override("shadow_offset_y", 1)
	_panel.add_child(_label)


func _panel_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.035, 0.05, 0.045, 0.92)
	style.border_color = Color(0.30, 0.72, 0.46, 0.85)
	style.set_border_width_all(1)
	style.set_corner_radius_all(4)
	style.set_content_margin_all(10)
	return style
