extends Node2D
## Runtime map editor: place roads / buildings / props while the game runs.
## Toggle with E (or F1). While active:
##   1 Road    - LMB-click control points along the route, double-click
##               or Enter to finish (Esc cancels, Ctrl+Z undoes last point).
##               Width via slider below. T / "Sharp corners" checkbox makes new points sharp
##               (straight joints, squares) instead of smooth curves
##               (circles); mix both in one road. X toggles the nearest
##               existing control point, C converts the whole nearest
##               road, Shift-click a point also toggles it. Hold Z to lock
##               the next segment to one axis (horizontal or vertical)
##               from the previous point; the dominant cursor axis wins.
##   2 Building- LMB-drag a footprint (or click for the preset size).
##               "Polygon outline" shape: LMB-click vertices, click the
##               first point / double-click / Enter to close (Esc cancels,
##               Ctrl+Z undoes a vertex).
##   3 Floor   - LMB-drag a concrete slab (or click for the preset size).
##               "Polygon outline" shape: LMB-click vertices, click the
##               first point / double-click / Enter to close (Esc cancels,
##               Ctrl+Z undoes a vertex). Joint-free pour with rounded
##               corners (radius slider); walkable, reads as a block
##               sidewalk under buildings.
##   4 Prop    - LMB-click to plant (palette below). R / Shift+R
##               rotates the pending yaw; hovering a prop rotates it too.
##   5 Eraser  - LMB-click/drag to delete prop -> island -> building ->
##               floor -> pavement -> crosswalk -> road.
##   6 Pavement - LMB-drag a flat asphalt/concrete/brick/grass/gravel lot
##               (or click for the preset). Polygon outline shape click-draws
##               vertices like floors.
##   7 Island  - LMB-drag a raised walkable island (or click preset). Polygon
##               shape; surface / colour / height / curb controls below.
##   RMB cancels a drag / quick-erases. MMB-drag or WASD/arrows pan,
##   wheel zooms (out to the whole island), F fits the map on screen.
##   F5 saves, F9 loads. G toggles grid snap.
## Layouts persist to user://von_city_map.json and auto-load on boot.

enum Tool { ROAD, BUILDING, FLOOR, PROP, ERASER, PAVEMENT, ISLAND }

# Shared layout constants (road shoulder, sidewalk math) with city.gd.
const CityLayout = preload("res://city.gd")

const SNAP_STEP := 160.0 * CityLayout.MAP_SCALE
const MIN_DRAG := 60.0 * CityLayout.MAP_SCALE
# Road-ghost geometry budget. The preview is redrawn every frame and Godot
# ear-clips its translucent ribbon fills (O(n²) in the vertex count), so a
# long Bezier drawn at the 60px build step produced thousands of samples and
# stalled the editor. The preview stretches its step to stay under this cap;
# the placed road is still sampled at full resolution by city.add_road().
const ROAD_PREVIEW_STEP := 60.0 * CityLayout.MAP_SCALE
const ROAD_PREVIEW_MAX_SAMPLES := 320
const MIN_ZOOM := 0.000625 / CityLayout.MAP_SCALE # far enough out to fit the x8 (~576k px) island
const MAX_ZOOM := 2.0

const ROOF_NAMES := ["Concrete", "Brick", "BlueGray", "Sand", "Sage", "Random"]

const ROOF_COLORS := [
	Color(0.58, 0.59, 0.62), # concrete gray (matches city.gd ROOFS)
	Color(0.66, 0.52, 0.42), # brick tan
	Color(0.5, 0.57, 0.62), # blue gray
	Color(0.6, 0.58, 0.5), # sand
	Color(0.52, 0.55, 0.5), # sage
]

var editing := false
var tool: int = Tool.ROAD
var snap_enabled := true

var b_preset := Vector2(1400.0, 1400.0) * CityLayout.MAP_SCALE
var b_height := 250.0 * CityLayout.MAP_SCALE
var b_color_idx := 0
# Placeable concrete floor slabs (block sidewalks): rect drag or preset
# click, corner radius rounds the pour (0 = sharp rect).
var f_preset := Vector2(2400.0, 2400.0) * CityLayout.MAP_SCALE
var f_radius := 320.0 * CityLayout.MAP_SCALE
# Floor shape mode: 0 = drag a rect (legacy), 1 = click outline
# vertices; double-click / Enter closes the polygon.
var f_shape_idx := 0
const F_SHAPE_NAMES := ["Rectangle", "Polygon outline"]
const FLOOR_SIZE_MIN := 200.0 * CityLayout.MAP_SCALE
const FLOOR_SIZE_MAX := 8000.0 * CityLayout.MAP_SCALE
const FLOOR_RADIUS_MAX := 2000.0 * CityLayout.MAP_SCALE
# Building shape mode: 0 = drag a rect (legacy), 1 = click outline
# vertices; double-click / Enter closes the polygon.
var b_shape_idx := 0
const B_SHAPE_NAMES := ["Rectangle", "Polygon outline"]

# Freeform pavement / island tools (Phase 1 road overhaul).
const SURFACE_SHAPE_NAMES := ["Rectangle", "Polygon"]
var p_preset := Vector2(2400.0, 1800.0) * CityLayout.MAP_SCALE
var p_shape_idx := 0
var p_material_idx := 0
var p_tint := ""
var i_preset := Vector2(1600.0, 1200.0) * CityLayout.MAP_SCALE
var i_shape_idx := 0
var i_surface_idx := 0
var i_color := "#a34a3f"
var i_height := CityLayout.ISLAND_HEIGHT_DEFAULT
var i_curb_idx := 0
var _p_pts: Array = []
var _p_last_click_msec := 0
var _p_last_click_pos := Vector2.ZERO
var _i_pts: Array = []
var _i_last_click_msec := 0
var _i_last_click_pos := Vector2.ZERO
var _pavement_box: VBoxContainer
var _island_box: VBoxContainer
var _p_poly_row: HBoxContainer
var _i_poly_row: HBoxContainer
var _i_height_label: Label

var road_width := 1500.0 * CityLayout.MAP_SCALE
var road_sharp := false # when true, newly clicked road points are sharp corners
var road_parking := false # curb parking bays; widens the road automatically

# Road cosmetics (extended attributes, see city.gd): applied to new roads
# and, via "Apply to hovered", to a placed road under the cursor.
var road_lanes := 2
var road_center_idx := 1 # ROAD_CENTER_KEYS: double_yellow, dashed_white, none
var road_median := false # divider == "median": raised center strip
var road_sidewalk_idx := 1 # ROAD_SIDEWALK_KEYS: none, both, left, right
var road_sidewalk_w := 630.0 * CityLayout.MAP_SCALE
# Crosswalk placement (armed mode inside the Road tab): LMB plants a
# manual zebra snapped to the nearest road; R rotates the hovered one.
var placing_crosswalk := false
var crosswalk_len := 360.0 * CityLayout.MAP_SCALE
const ROAD_CENTER_NAMES := ["Double yellow", "Dashed white", "None"]
const ROAD_CENTER_KEYS := ["double_yellow", "dashed_white", "none"]
const ROAD_SIDEWALK_NAMES := ["None", "Both", "Left", "Right"]
const ROAD_SIDEWALK_KEYS := ["none", "both", "left", "right"]

var prop_id := "palmtree"
var prop_rot := 0.0 # yaw degrees for the next planted prop; R rotates
var prop_hscale := 1.0 # height multiplier for the next planted palm; slider
const PROP_IDS := ["palmtree", "avenuelamp", "streetlight", "utilitypole",
	"stopsign", "yieldsign", "speed25", "speed35", "onewaysign",
	"donotenter", "keepright"]
# Vertical-plane panel signs (rotated-rect overlay + collider). Keep in sync
# with city.gd PROP_TYPES panel entries and city_3d.gd PANEL_SIGNS.
const PANEL_PROP_IDS := ["stopsign", "yieldsign", "speed25", "speed35",
	"onewaysign", "donotenter", "keepright"]
const PROP_ROT_STEP := 15.0
const PROP_HSCALE_MIN := 0.5
const PROP_HSCALE_MAX := 2.5

var city: Node2D = null
var player: CharacterBody2D = null
var crosshair: Node2D = null

var _dragging := false
var _drag_start := Vector2.ZERO
var _drag_cur := Vector2.ZERO
var _road_pts: Array = []
var _road_sharp: Array = [] # bool per entry in _road_pts; true = sharp corner
# In-progress custom building outline (world-space vertices).
var _b_pts: Array = []
var _b_last_click_msec := 0
var _b_last_click_pos := Vector2.ZERO
# In-progress custom floor outline (world-space vertices).
var _f_pts: Array = []
var _f_last_click_msec := 0
var _f_last_click_pos := Vector2.ZERO
var _last_click_msec := 0
var _last_click_pos := Vector2.ZERO
var _hover := Vector2.ZERO
var _hover_valid := false # last world point under the cursor (not over the panel)
var _panning := false
var _pan_last := Vector2.ZERO
var _status := ""

var _layer: CanvasLayer
var _panel: PanelContainer
var _panel_scroll: ScrollContainer
var _last_panel_h := -1.0
var _hint: Label
var _status_label: Label
var _w_slider: HSlider
var _d_slider: HSlider
var _h_slider: HSlider
var _road_width_slider: HSlider
var _prop_rot_slider: HSlider
var _prop_height_box: VBoxContainer
var _prop_height_label: Label
var _prop_height_slider: HSlider
var _height_hover_idx := -1 # hovered palm idx whose height the slider edits
# Prop previewer / layer editor (edits slice stacks + footprint data).
var _edit_mode := 0 # 0 = type default (future plants), 1 = hovered instance
var _edit_mode_opt: OptionButton
var _edit_info: Label
var _edit_list: VBoxContainer
var _edit_radius_label: Label
var _edit_radius_slider: HSlider
var _edit_foot_label: Label
var _edit_footw_slider: HSlider
var _edit_footh_slider: HSlider
var _add_slice_edit: LineEdit
var _add_slice_suggest: ItemList
var _edit_slices: Array = []
var _edit_radius := 35.0
var _edit_foot := Vector2.ZERO
var _edit_instance_idx := -1
var _slice_tex_cache: Dictionary = {}
var _refreshing_editor := false
const EDIT_SLICE_KEYS: Array = [
	"pt-1", "pt-1a", "pt-2", "pt-3", "pt-4", "pt-5",
	"st-1", "st-2", "st-3",
	"sl-1", "sl-2", "sl-3",
	"up-1", "up-2",
	"stopFront", "stopBack",
]
var _sharp_check: CheckButton
var _parking_check: CheckButton
var _road_width_label: Label
var _lanes_slider: HSlider
var _lanes_label: Label
var _center_opt: OptionButton
var _median_check: CheckButton
var _sidewalk_opt: OptionButton
var _sidewalk_w_slider: HSlider
var _sidewalk_w_label: Label
var _xw_button: Button
var _xw_len_slider: HSlider
var _xw_len_label: Label
var _tool_buttons: Array = []
var _road_box: VBoxContainer
var _building_box: VBoxContainer
var _floor_box: VBoxContainer
var _floor_w_slider: HSlider
var _floor_d_slider: HSlider
var _floor_r_slider: HSlider
var _floor_r_label: Label
var _floor_shape_opt: OptionButton
var _floor_poly_row: HBoxContainer
var _building_shape_opt: OptionButton
var _building_poly_row: HBoxContainer
var _prop_box: VBoxContainer


func bind(p_city: Node2D, p_player: CharacterBody2D, p_crosshair: Node2D = null) -> void:
	city = p_city
	player = p_player
	crosshair = p_crosshair
	if _edit_mode_opt != null:
		_load_editor_from_type()


func _ready() -> void:
	z_index = 200
	_build_ui()
	set_process_input(true)
	set_process(true)


# ---------------------------------------------------------------- UI

func _build_ui() -> void:
	_layer = CanvasLayer.new()
	_layer.layer = 50
	add_child(_layer)

	_panel = PanelContainer.new()
	_panel.position = Vector2(12, 84)
	_panel.custom_minimum_size = Vector2(292, 0)
	_layer.add_child(_panel)

	# Scrollable menu: the prop layer editor made the panel taller than
	# the window on small screens, so the whole menu scrolls. Height
	# tracks the viewport (see _fit_panel_height).
	_panel_scroll = ScrollContainer.new()
	_panel_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_panel_scroll.follow_focus = true
	_panel_scroll.custom_minimum_size = Vector2(292, 420)
	_panel.add_child(_panel_scroll)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_panel_scroll.add_child(vb)

	var title := Label.new()
	title.text = "MAP EDITOR  (E to toggle)"
	title.add_theme_font_size_override("font_size", 18)
	vb.add_child(title)

	# Seven tools no longer fit one 292 px row: two rows, but keep
	# _tool_buttons in enum order so _set_tool's index check stays valid.
	var group := ButtonGroup.new()
	for defs in [
			[["Road", Tool.ROAD], ["Build", Tool.BUILDING],
				["Floor", Tool.FLOOR], ["Prop", Tool.PROP]],
			[["Erase", Tool.ERASER], ["Pave", Tool.PAVEMENT],
				["Isle", Tool.ISLAND]]]:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)
		vb.add_child(row)
		for d in defs:
			var b := Button.new()
			b.text = String(d[0])
			b.toggle_mode = true
			b.button_group = group
			b.focus_mode = Control.FOCUS_NONE
			var t: int = d[1]
			b.pressed.connect(_on_tool_button.bind(t))
			row.add_child(b)
			_tool_buttons.append(b)
	_tool_buttons[0].button_pressed = true

	var snap := CheckButton.new()
	snap.text = "Snap 160px (G)"
	snap.button_pressed = true
	snap.focus_mode = Control.FOCUS_NONE
	snap.toggled.connect(func(on: bool) -> void: snap_enabled = on)
	vb.add_child(snap)

	_road_box = VBoxContainer.new()
	_road_box.add_theme_constant_override("separation", 6)
	vb.add_child(_road_box)
	_road_width_label = _opt_label("")
	_road_box.add_child(_road_width_label)
	_road_width_slider = _slider(_road_box, 300.0 * CityLayout.MAP_SCALE, 3000.0 * CityLayout.MAP_SCALE, road_width, 30.0 * CityLayout.MAP_SCALE)
	_road_width_slider.value_changed.connect(func(v: float) -> void:
		road_width = v
		_sync_road_width_label())
	_sync_road_width_label()

	_parking_check = CheckButton.new()
	_parking_check.text = "Curb parking (+%d)" % int(
		CityLayout.PARKING_LANE_W * 2.0)
	_parking_check.button_pressed = road_parking
	_parking_check.focus_mode = Control.FOCUS_NONE
	_parking_check.tooltip_text = "Parallel-parking bays on both curbs; adds their width automatically. Hover a road to toggle that road."
	_parking_check.toggled.connect(_on_parking_toggle)
	_road_box.add_child(_parking_check)

	_sharp_check = CheckButton.new()
	_sharp_check.text = "Sharp corners (T)"
	_sharp_check.button_pressed = false
	_sharp_check.focus_mode = Control.FOCUS_NONE
	_sharp_check.toggled.connect(func(on: bool) -> void: road_sharp = on)
	_road_box.add_child(_sharp_check)

	# Extended road attributes (see city.gd): lane paint, center line,
	# median divider and derived sidewalks. Kept in the Road tab so one
	# object per street stays easy to edit.
	_lanes_label = _opt_label("Lanes (2)")
	_road_box.add_child(_lanes_label)
	_lanes_slider = _slider(_road_box, 1.0, 6.0, float(road_lanes), 1.0)
	_lanes_slider.value_changed.connect(func(v: float) -> void:
		road_lanes = clampi(int(v), 1, 6)
		_lanes_label.text = "Lanes (%d)" % road_lanes)

	_road_box.add_child(_opt_label("Center line"))
	_center_opt = OptionButton.new()
	for n in ROAD_CENTER_NAMES:
		_center_opt.add_item(n)
	_center_opt.selected = road_center_idx
	_center_opt.focus_mode = Control.FOCUS_NONE
	_center_opt.item_selected.connect(func(i: int) -> void:
		road_center_idx = clampi(i, 0, ROAD_CENTER_KEYS.size() - 1))
	_road_box.add_child(_center_opt)

	_median_check = CheckButton.new()
	_median_check.text = "Median divider"
	_median_check.button_pressed = road_median
	_median_check.focus_mode = Control.FOCUS_NONE
	_median_check.tooltip_text = "Raised center strip (compose avenues manually)"
	_median_check.toggled.connect(func(on: bool) -> void: road_median = on)
	_road_box.add_child(_median_check)

	_road_box.add_child(_opt_label("Sidewalk"))
	_sidewalk_opt = OptionButton.new()
	for n in ROAD_SIDEWALK_NAMES:
		_sidewalk_opt.add_item(n)
	_sidewalk_opt.selected = road_sidewalk_idx
	_sidewalk_opt.focus_mode = Control.FOCUS_NONE
	_sidewalk_opt.item_selected.connect(func(i: int) -> void:
		road_sidewalk_idx = clampi(i, 0, ROAD_SIDEWALK_KEYS.size() - 1))
	_road_box.add_child(_sidewalk_opt)

	_sidewalk_w_label = _opt_label("Sidewalk width (%d)" % int(road_sidewalk_w))
	_road_box.add_child(_sidewalk_w_label)
	_sidewalk_w_slider = _slider(_road_box, 180.0 * CityLayout.MAP_SCALE, 1800.0 * CityLayout.MAP_SCALE, road_sidewalk_w, 15.0 * CityLayout.MAP_SCALE)
	_sidewalk_w_slider.value_changed.connect(func(v: float) -> void:
		road_sidewalk_w = v
		_sidewalk_w_label.text = "Sidewalk width (%d)" % int(v))

	var apply_style_b := Button.new()
	apply_style_b.text = "Apply style to hovered road"
	apply_style_b.focus_mode = Control.FOCUS_NONE
	apply_style_b.tooltip_text = "Push lanes / center / median / sidewalk onto the road under the cursor"
	apply_style_b.pressed.connect(_on_apply_road_style)
	_road_box.add_child(apply_style_b)

	var xw_sep := HSeparator.new()
	_road_box.add_child(xw_sep)
	_xw_button = Button.new()
	_xw_button.text = "Place crosswalks: OFF"
	_xw_button.toggle_mode = true
	_xw_button.focus_mode = Control.FOCUS_NONE
	_xw_button.tooltip_text = "Arm manual zebra placement: LMB plants snapped to the road, R rotates hovered"
	_xw_button.toggled.connect(_on_crosswalk_arm)
	_road_box.add_child(_xw_button)

	_xw_len_label = _opt_label("Crosswalk length (%d)" % int(crosswalk_len))
	_road_box.add_child(_xw_len_label)
	_xw_len_slider = _slider(_road_box, 120.0 * CityLayout.MAP_SCALE, 1200.0 * CityLayout.MAP_SCALE, crosswalk_len, 10.0 * CityLayout.MAP_SCALE)
	_xw_len_slider.value_changed.connect(func(v: float) -> void:
		crosswalk_len = v
		_xw_len_label.text = "Crosswalk length (%d)" % int(v))

	_building_box = VBoxContainer.new()
	_building_box.add_theme_constant_override("separation", 6)
	vb.add_child(_building_box)
	_building_box.add_child(_opt_label("Footprint W"))
	_w_slider = _slider(_building_box, 200.0 * CityLayout.MAP_SCALE, 4000.0 * CityLayout.MAP_SCALE, b_preset.x, 20.0 * CityLayout.MAP_SCALE)
	_w_slider.value_changed.connect(func(v: float) -> void: b_preset.x = v)
	_building_box.add_child(_opt_label("Footprint D"))
	_d_slider = _slider(_building_box, 200.0 * CityLayout.MAP_SCALE, 4000.0 * CityLayout.MAP_SCALE, b_preset.y, 20.0 * CityLayout.MAP_SCALE)
	_d_slider.value_changed.connect(func(v: float) -> void: b_preset.y = v)
	_building_box.add_child(_opt_label("Height"))
	_h_slider = _slider(_building_box, 60.0 * CityLayout.MAP_SCALE, 1200.0 * CityLayout.MAP_SCALE, b_height, 10.0 * CityLayout.MAP_SCALE)
	_h_slider.value_changed.connect(func(v: float) -> void: b_height = v)

	_building_box.add_child(_opt_label("Roof color"))
	var colors := OptionButton.new()
	for n in ROOF_NAMES:
		colors.add_item(n)
	colors.focus_mode = Control.FOCUS_NONE
	colors.item_selected.connect(func(i: int) -> void: b_color_idx = i)
	_building_box.add_child(colors)

	_building_box.add_child(_opt_label("Footprint shape"))
	_building_shape_opt = OptionButton.new()
	for n in B_SHAPE_NAMES:
		_building_shape_opt.add_item(n)
	_building_shape_opt.focus_mode = Control.FOCUS_NONE
	_building_shape_opt.item_selected.connect(_on_building_shape_selected)
	_building_box.add_child(_building_shape_opt)

	_building_poly_row = HBoxContainer.new()
	_building_poly_row.add_theme_constant_override("separation", 4)
	_building_box.add_child(_building_poly_row)
	var finish_b := Button.new()
	finish_b.text = "Finish (Enter)"
	finish_b.focus_mode = Control.FOCUS_NONE
	finish_b.tooltip_text = "Close the outline (needs 3+ points)"
	finish_b.pressed.connect(_finish_building_poly)
	_building_poly_row.add_child(finish_b)
	var undo_b := Button.new()
	undo_b.text = "Undo pt"
	undo_b.focus_mode = Control.FOCUS_NONE
	undo_b.tooltip_text = "Drop the last outline vertex (Ctrl+Z)"
	undo_b.pressed.connect(_undo_building_point)
	_building_poly_row.add_child(undo_b)
	var cancel_b := Button.new()
	cancel_b.text = "Cancel"
	cancel_b.focus_mode = Control.FOCUS_NONE
	cancel_b.tooltip_text = "Discard the in-progress outline (Esc)"
	cancel_b.pressed.connect(_cancel_building_poly)
	_building_poly_row.add_child(cancel_b)

	_floor_box = VBoxContainer.new()
	_floor_box.add_theme_constant_override("separation", 6)
	vb.add_child(_floor_box)
	_floor_box.add_child(_opt_label("Floor slab W"))
	_floor_w_slider = _slider(_floor_box, FLOOR_SIZE_MIN, FLOOR_SIZE_MAX,
		f_preset.x, 20.0 * CityLayout.MAP_SCALE)
	_floor_w_slider.value_changed.connect(func(v: float) -> void: f_preset.x = v)
	_floor_box.add_child(_opt_label("Floor slab D"))
	_floor_d_slider = _slider(_floor_box, FLOOR_SIZE_MIN, FLOOR_SIZE_MAX,
		f_preset.y, 20.0 * CityLayout.MAP_SCALE)
	_floor_d_slider.value_changed.connect(func(v: float) -> void: f_preset.y = v)
	_floor_r_label = _opt_label("Corner radius (%d)" % int(f_radius))
	_floor_box.add_child(_floor_r_label)
	_floor_r_slider = _slider(_floor_box, 0.0, FLOOR_RADIUS_MAX, f_radius, 10.0 * CityLayout.MAP_SCALE)
	_floor_r_slider.value_changed.connect(func(v: float) -> void:
		f_radius = v
		_floor_r_label.text = "Corner radius (%d)" % int(v))

	_floor_box.add_child(_opt_label("Slab shape"))
	_floor_shape_opt = OptionButton.new()
	for n in F_SHAPE_NAMES:
		_floor_shape_opt.add_item(n)
	_floor_shape_opt.focus_mode = Control.FOCUS_NONE
	_floor_shape_opt.item_selected.connect(_on_floor_shape_selected)
	_floor_box.add_child(_floor_shape_opt)

	_floor_poly_row = HBoxContainer.new()
	_floor_poly_row.add_theme_constant_override("separation", 4)
	_floor_box.add_child(_floor_poly_row)
	var ffinish_b := Button.new()
	ffinish_b.text = "Finish (Enter)"
	ffinish_b.focus_mode = Control.FOCUS_NONE
	ffinish_b.tooltip_text = "Close the outline (needs 3+ points)"
	ffinish_b.pressed.connect(_finish_floor_poly)
	_floor_poly_row.add_child(ffinish_b)
	var fundo_b := Button.new()
	fundo_b.text = "Undo pt"
	fundo_b.focus_mode = Control.FOCUS_NONE
	fundo_b.tooltip_text = "Drop the last outline vertex (Ctrl+Z)"
	fundo_b.pressed.connect(_undo_floor_point)
	_floor_poly_row.add_child(fundo_b)
	var fcancel_b := Button.new()
	fcancel_b.text = "Cancel"
	fcancel_b.focus_mode = Control.FOCUS_NONE
	fcancel_b.tooltip_text = "Discard the in-progress outline (Esc)"
	fcancel_b.pressed.connect(_cancel_floor_poly)
	_floor_poly_row.add_child(fcancel_b)

	_pavement_box = VBoxContainer.new()
	_pavement_box.add_theme_constant_override("separation", 6)
	vb.add_child(_pavement_box)
	_pavement_box.add_child(_opt_label("Pavement W"))
	var p_w := _slider(_pavement_box, 200.0 * CityLayout.MAP_SCALE,
		12000.0 * CityLayout.MAP_SCALE, p_preset.x, 20.0 * CityLayout.MAP_SCALE)
	p_w.value_changed.connect(func(v: float) -> void: p_preset.x = v)
	_pavement_box.add_child(_opt_label("Pavement D"))
	var p_d := _slider(_pavement_box, 200.0 * CityLayout.MAP_SCALE,
		12000.0 * CityLayout.MAP_SCALE, p_preset.y, 20.0 * CityLayout.MAP_SCALE)
	p_d.value_changed.connect(func(v: float) -> void: p_preset.y = v)
	_pavement_box.add_child(_opt_label("Shape"))
	var p_shape := OptionButton.new()
	for n in SURFACE_SHAPE_NAMES:
		p_shape.add_item(n)
	p_shape.focus_mode = Control.FOCUS_NONE
	p_shape.item_selected.connect(_on_pavement_shape_selected)
	_pavement_box.add_child(p_shape)
	_pavement_box.add_child(_opt_label("Material"))
	var p_mat := OptionButton.new()
	for n in CityLayout.PAVEMENT_MATERIALS:
		p_mat.add_item(String(n))
	p_mat.focus_mode = Control.FOCUS_NONE
	p_mat.item_selected.connect(func(i: int) -> void:
		p_material_idx = clampi(i, 0, CityLayout.PAVEMENT_MATERIALS.size() - 1))
	_pavement_box.add_child(p_mat)
	_pavement_box.add_child(_opt_label("Tint  #rrggbb (empty = default)"))
	var p_tint_edit := LineEdit.new()
	p_tint_edit.placeholder_text = "#9a9a9a"
	p_tint_edit.text = p_tint
	p_tint_edit.focus_mode = Control.FOCUS_ALL
	p_tint_edit.text_changed.connect(func(t: String) -> void: p_tint = t.strip_edges())
	_pavement_box.add_child(p_tint_edit)
	_p_poly_row = HBoxContainer.new()
	_p_poly_row.add_theme_constant_override("separation", 4)
	_pavement_box.add_child(_p_poly_row)
	var pfinish_b := Button.new()
	pfinish_b.text = "Finish (Enter)"
	pfinish_b.focus_mode = Control.FOCUS_NONE
	pfinish_b.tooltip_text = "Close the pavement outline (needs 3+ points)"
	pfinish_b.pressed.connect(_finish_pavement_poly)
	_p_poly_row.add_child(pfinish_b)
	var pundo_b := Button.new()
	pundo_b.text = "Undo pt"
	pundo_b.focus_mode = Control.FOCUS_NONE
	pundo_b.pressed.connect(_undo_pavement_point)
	_p_poly_row.add_child(pundo_b)
	var pcancel_b := Button.new()
	pcancel_b.text = "Cancel"
	pcancel_b.focus_mode = Control.FOCUS_NONE
	pcancel_b.pressed.connect(_cancel_pavement_poly)
	_p_poly_row.add_child(pcancel_b)

	_island_box = VBoxContainer.new()
	_island_box.add_theme_constant_override("separation", 6)
	vb.add_child(_island_box)
	_island_box.add_child(_opt_label("Island W"))
	var i_w := _slider(_island_box, 200.0 * CityLayout.MAP_SCALE,
		12000.0 * CityLayout.MAP_SCALE, i_preset.x, 20.0 * CityLayout.MAP_SCALE)
	i_w.value_changed.connect(func(v: float) -> void: i_preset.x = v)
	_island_box.add_child(_opt_label("Island D"))
	var i_d := _slider(_island_box, 200.0 * CityLayout.MAP_SCALE,
		12000.0 * CityLayout.MAP_SCALE, i_preset.y, 20.0 * CityLayout.MAP_SCALE)
	i_d.value_changed.connect(func(v: float) -> void: i_preset.y = v)
	_island_box.add_child(_opt_label("Shape"))
	var i_shape := OptionButton.new()
	for n in SURFACE_SHAPE_NAMES:
		i_shape.add_item(n)
	i_shape.focus_mode = Control.FOCUS_NONE
	i_shape.item_selected.connect(_on_island_shape_selected)
	_island_box.add_child(i_shape)
	_island_box.add_child(_opt_label("Surface"))
	var i_surf := OptionButton.new()
	for n in CityLayout.ISLAND_SURFACES:
		i_surf.add_item(String(n))
	i_surf.selected = i_surface_idx
	i_surf.focus_mode = Control.FOCUS_NONE
	i_surf.item_selected.connect(func(i: int) -> void:
		i_surface_idx = clampi(i, 0, CityLayout.ISLAND_SURFACES.size() - 1))
	_island_box.add_child(i_surf)
	_island_box.add_child(_opt_label("Colour  #rrggbb (empty = default)"))
	var i_color_edit := LineEdit.new()
	i_color_edit.placeholder_text = "#a34a3f"
	i_color_edit.text = i_color
	i_color_edit.focus_mode = Control.FOCUS_ALL
	i_color_edit.text_changed.connect(func(t: String) -> void: i_color = t.strip_edges())
	_island_box.add_child(i_color_edit)
	_i_height_label = _opt_label("Height (%d)" % int(i_height))
	_island_box.add_child(_i_height_label)
	var i_h := _slider(_island_box, CityLayout.ISLAND_HEIGHT_MIN,
		CityLayout.ISLAND_HEIGHT_MAX, i_height, 2.0)
	i_h.value_changed.connect(func(v: float) -> void:
		i_height = v
		_i_height_label.text = "Height (%d)" % int(v))
	_island_box.add_child(_opt_label("Curb"))
	var i_curb := OptionButton.new()
	for n in CityLayout.ISLAND_CURBS:
		i_curb.add_item(String(n).capitalize())
	i_curb.selected = i_curb_idx
	i_curb.focus_mode = Control.FOCUS_NONE
	i_curb.item_selected.connect(func(i: int) -> void:
		i_curb_idx = clampi(i, 0, CityLayout.ISLAND_CURBS.size() - 1))
	_island_box.add_child(i_curb)
	var i_solid := CheckButton.new()
	i_solid.text = "Solid (collision arrives in Phase 4)"
	i_solid.button_pressed = false
	i_solid.disabled = true
	i_solid.tooltip_text = "Stored only; collision arrives in Phase 4"
	_island_box.add_child(i_solid)
	_i_poly_row = HBoxContainer.new()
	_i_poly_row.add_theme_constant_override("separation", 4)
	_island_box.add_child(_i_poly_row)
	var ifinish_b := Button.new()
	ifinish_b.text = "Finish (Enter)"
	ifinish_b.focus_mode = Control.FOCUS_NONE
	ifinish_b.pressed.connect(_finish_island_poly)
	_i_poly_row.add_child(ifinish_b)
	var iundo_b := Button.new()
	iundo_b.text = "Undo pt"
	iundo_b.focus_mode = Control.FOCUS_NONE
	iundo_b.pressed.connect(_undo_island_point)
	_i_poly_row.add_child(iundo_b)
	var icancel_b := Button.new()
	icancel_b.text = "Cancel"
	icancel_b.focus_mode = Control.FOCUS_NONE
	icancel_b.pressed.connect(_cancel_island_poly)
	_i_poly_row.add_child(icancel_b)

	_prop_box = VBoxContainer.new()
	_prop_box.add_theme_constant_override("separation", 6)
	vb.add_child(_prop_box)
	_prop_box.add_child(_opt_label("Prop"))
	var props := OptionButton.new()
	for pid in PROP_IDS:
		props.add_item(pid)
	props.focus_mode = Control.FOCUS_NONE
	props.item_selected.connect(_on_prop_selected)
	_prop_box.add_child(props)

	_prop_box.add_child(_opt_label("Prop rotation (R)"))
	_prop_rot_slider = _slider(_prop_box, 0.0, 360.0, prop_rot, 5.0)
	_prop_rot_slider.value_changed.connect(func(v: float) -> void: prop_rot = fposmod(v, 360.0))

	# Palm height: only meaningful when a palm tree is selected
	# (palette = palmtree). Controls the pending plant height and, when
	# hovering an existing palm, retunes that palm live (like R does
	# for rotation). Range 0.5x..2.5x, default 1.0x.
	_prop_height_box = VBoxContainer.new()
	_prop_height_box.add_theme_constant_override("separation", 6)
	_prop_box.add_child(_prop_height_box)
	_prop_height_label = _opt_label("Palm height (1.00x)")
	_prop_height_box.add_child(_prop_height_label)
	_prop_height_slider = _slider(_prop_height_box, PROP_HSCALE_MIN,
		PROP_HSCALE_MAX, prop_hscale, 0.05)
	_prop_height_slider.value_changed.connect(_on_prop_hscale)

	_build_prop_layer_editor()

	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 4)
	vb.add_child(row2)
	for label_text in ["Save (F5)", "Load (F9)"]:
		var b := Button.new()
		b.text = label_text
		b.focus_mode = Control.FOCUS_NONE
		if label_text.begins_with("Save"):
			b.pressed.connect(_on_save)
		else:
			b.pressed.connect(_on_load)
		row2.add_child(b)

	var row3 := HBoxContainer.new()
	row3.add_theme_constant_override("separation", 4)
	vb.add_child(row3)
	var clear_b := Button.new()
	clear_b.text = "Clear"
	clear_b.focus_mode = Control.FOCUS_NONE
	clear_b.pressed.connect(_on_clear)
	row3.add_child(clear_b)
	var regen_b := Button.new()
	regen_b.text = "Regen city"
	regen_b.focus_mode = Control.FOCUS_NONE
	regen_b.pressed.connect(_on_regen)
	row3.add_child(regen_b)

	_status_label = Label.new()
	_status_label.text = ""
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status_label.custom_minimum_size = Vector2(240, 40)
	vb.add_child(_status_label)

	_hint = Label.new()
	_hint.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	_hint.offset_left = 12.0
	_hint.offset_right = -12.0
	_hint.offset_top = -46.0
	_hint.offset_bottom = -8.0
	_hint.add_theme_font_size_override("font_size", 16)
	_hint.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.9))
	_hint.add_theme_constant_override("shadow_offset_x", 1)
	_hint.add_theme_constant_override("shadow_offset_y", 1)
	_layer.add_child(_hint)

	_refresh_tool_options()
	_refresh_visibility()
	_fit_panel_height()


func _opt_label(t: String) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", 13)
	return l


func _slider(parent: Control, mn: float, mx: float, val: float, step: float) -> HSlider:
	var s := HSlider.new()
	s.min_value = mn
	s.max_value = mx
	s.value = val
	s.step = step
	s.focus_mode = Control.FOCUS_NONE
	s.custom_minimum_size = Vector2(240, 16)
	parent.add_child(s)
	return s


func _refresh_visibility() -> void:
	_panel.visible = editing
	_hint.visible = editing
	if crosshair != null and is_instance_valid(crosshair):
		crosshair.visible = not editing


func _refresh_tool_options() -> void:
	# Only show the sliders / dropdowns / switches for the active tab:
	# Road -> width + sharp, Build -> footprint + roof, Prop -> palette + rot,
	# Eraser -> none (common snap / save / load rows stay visible).
	if _road_box == null or _building_box == null or _prop_box == null:
		return
	_road_box.visible = (tool == Tool.ROAD)
	_building_box.visible = (tool == Tool.BUILDING)
	if _floor_box != null:
		_floor_box.visible = (tool == Tool.FLOOR)
	if _pavement_box != null:
		_pavement_box.visible = (tool == Tool.PAVEMENT)
	if _island_box != null:
		_island_box.visible = (tool == Tool.ISLAND)
	_prop_box.visible = (tool == Tool.PROP)
	_refresh_prop_height_visibility()
	_sync_building_poly_row()
	_sync_floor_poly_row()
	_sync_pavement_poly_row()
	_sync_island_poly_row()


func _on_building_shape_selected(i: int) -> void:
	b_shape_idx = clampi(i, 0, B_SHAPE_NAMES.size() - 1)
	_b_pts.clear()
	_sync_building_poly_row()
	queue_redraw()


func _sync_building_poly_row() -> void:
	if _building_poly_row == null:
		return
	_building_poly_row.visible = (b_shape_idx == 1)


func _on_floor_shape_selected(i: int) -> void:
	f_shape_idx = clampi(i, 0, F_SHAPE_NAMES.size() - 1)
	_f_pts.clear()
	_sync_floor_poly_row()
	queue_redraw()


func _sync_floor_poly_row() -> void:
	if _floor_poly_row == null:
		return
	_floor_poly_row.visible = (f_shape_idx == 1)


func _on_pavement_shape_selected(i: int) -> void:
	p_shape_idx = clampi(i, 0, SURFACE_SHAPE_NAMES.size() - 1)
	_p_pts.clear()
	_sync_pavement_poly_row()
	queue_redraw()


func _sync_pavement_poly_row() -> void:
	if _p_poly_row == null:
		return
	_p_poly_row.visible = (p_shape_idx == 1)


func _on_island_shape_selected(i: int) -> void:
	i_shape_idx = clampi(i, 0, SURFACE_SHAPE_NAMES.size() - 1)
	_i_pts.clear()
	_sync_island_poly_row()
	queue_redraw()


func _sync_island_poly_row() -> void:
	if _i_poly_row == null:
		return
	_i_poly_row.visible = (i_shape_idx == 1)


func _on_prop_selected(i: int) -> void:
	prop_id = PROP_IDS[clampi(i, 0, PROP_IDS.size() - 1)]
	_height_hover_idx = -1
	_refresh_prop_height_visibility()
	if _edit_mode == 0:
		_load_editor_from_type()
	else:
		_load_editor_from_hover()
	queue_redraw()


func _refresh_prop_height_visibility() -> void:
	# Height slider only applies to palm trees: hidden for lamps / signs.
	if _prop_height_box == null:
		return
	_prop_height_box.visible = (prop_id == "palmtree")


func _update_prop_height_label() -> void:
	if _prop_height_label != null:
		_prop_height_label.text = "Palm height (%.2fx)" % prop_hscale


func _on_prop_hscale(v: float) -> void:
	prop_hscale = clampf(v, PROP_HSCALE_MIN, PROP_HSCALE_MAX)
	_update_prop_height_label()
	# Like R for rotation: the slider sets the pending plant height and,
	# when hovering an existing palm, retunes that palm live.
	if city != null and city.has_method("set_prop_hscale") \
			and tool == Tool.PROP and prop_id == "palmtree":
		var w := _snap(get_global_mouse_position())
		if city.has_method("prop_at"):
			var idx: int = city.prop_at(w)
			if idx >= 0 and idx < (city.get("props") as Array).size():
				var d: Dictionary = (city.get("props") as Array)[idx]
				if String(d.get("id", "")) == "palmtree":
					city.set_prop_hscale(idx, prop_hscale)
					_height_hover_idx = idx
					_say("Palm #%d height %.2fx" % [idx, prop_hscale])
					queue_redraw()


# ------------------------------------------------- prop previewer / layer editor

func _build_prop_layer_editor() -> void:
	# Previewer + layer/data editor for props. Lives inside the Prop tab
	# below the plant palette: pick "Type default" to restyle future
	# placements, or "Hovered prop" to restyle one placed instance.
	# Layers = bottom->top slice stack (city_3d.gd quads); data = trunk
	# radius + rect footprint + the rot/hscale controls above.
	var sep := HSeparator.new()
	_prop_box.add_child(sep)
	var head := _opt_label("Prop previewer / layer editor")
	head.add_theme_font_size_override("font_size", 14)
	_prop_box.add_child(head)

	_edit_mode_opt = OptionButton.new()
	_edit_mode_opt.add_item("Type default", 0)
	_edit_mode_opt.add_item("Hovered prop", 1)
	_edit_mode_opt.focus_mode = Control.FOCUS_NONE
	_edit_mode_opt.item_selected.connect(_on_edit_mode_selected)
	_prop_box.add_child(_edit_mode_opt)

	_edit_info = _opt_label("—")
	_edit_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_prop_box.add_child(_edit_info)

	_prop_box.add_child(_opt_label("Layers bottom -> top (preview)"))
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(240, 190)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_prop_box.add_child(scroll)
	_edit_list = VBoxContainer.new()
	_edit_list.add_theme_constant_override("separation", 2)
	_edit_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(_edit_list)

	var add_row := HBoxContainer.new()
	add_row.add_theme_constant_override("separation", 4)
	_prop_box.add_child(add_row)
	# Type-to-add: a LineEdit with live substring suggestions instead of
	# a long dropdown. Enter (or + Layer) validates + appends.
	_add_slice_edit = LineEdit.new()
	_add_slice_edit.placeholder_text = "Type layer (pt-1, st-2, stopFront…)"
	_add_slice_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_add_slice_edit.clear_button_enabled = true
	_add_slice_edit.tooltip_text = "Type a layer key, Enter to add. Suggestions filter as you type."
	add_row.add_child(_add_slice_edit)
	_add_slice_edit.text_submitted.connect(_on_add_layer_submitted)
	_add_slice_edit.text_changed.connect(_on_add_layer_typed)
	var add_b := Button.new()
	add_b.text = "+ Layer"
	add_b.focus_mode = Control.FOCUS_NONE
	add_b.pressed.connect(_on_add_layer)
	add_row.add_child(add_b)
	_add_slice_suggest = ItemList.new()
	_add_slice_suggest.focus_mode = Control.FOCUS_NONE
	_add_slice_suggest.custom_minimum_size = Vector2(240, 0)
	_add_slice_suggest.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_add_slice_suggest.visible = false
	_add_slice_suggest.tooltip_text = "Click a suggestion to fill it in"
	_add_slice_suggest.item_selected.connect(_on_add_suggest_picked)
	_prop_box.add_child(_add_slice_suggest)

	_edit_radius_label = _opt_label("Trunk radius")
	_prop_box.add_child(_edit_radius_label)
	_edit_radius_slider = _slider(_prop_box, 5.0, 400.0, _edit_radius, 1.0)
	_edit_radius_slider.value_changed.connect(_on_edit_radius)

	_edit_foot_label = _opt_label("Footprint rect (0 = circle)")
	_prop_box.add_child(_edit_foot_label)
	_edit_footw_slider = _slider(_prop_box, 0.0, 800.0, 0.0, 5.0)
	_edit_footw_slider.value_changed.connect(_on_edit_footw)
	_edit_footh_slider = _slider(_prop_box, 0.0, 800.0, 0.0, 5.0)
	_edit_footh_slider.value_changed.connect(_on_edit_footh)

	var brow := HBoxContainer.new()
	brow.add_theme_constant_override("separation", 4)
	_prop_box.add_child(brow)
	var apply_t := Button.new()
	apply_t.text = "Apply type"
	apply_t.focus_mode = Control.FOCUS_NONE
	apply_t.tooltip_text = "Save layers + data as the default for new placements"
	apply_t.pressed.connect(_on_apply_type)
	brow.add_child(apply_t)
	var apply_h := Button.new()
	apply_h.text = "Apply hovered"
	apply_h.focus_mode = Control.FOCUS_NONE
	apply_h.tooltip_text = "Save layers + data onto the hovered placed prop"
	apply_h.pressed.connect(_on_apply_hovered)
	brow.add_child(apply_h)

	var brow2 := HBoxContainer.new()
	brow2.add_theme_constant_override("separation", 4)
	_prop_box.add_child(brow2)
	var apply_all := Button.new()
	apply_all.text = "Type -> all placed"
	apply_all.focus_mode = Control.FOCUS_NONE
	apply_all.tooltip_text = "Push the type default onto every placed prop of this type"
	apply_all.pressed.connect(_on_apply_all_of_type)
	brow2.add_child(apply_all)
	var reset_b := Button.new()
	reset_b.text = "Reset type"
	reset_b.focus_mode = Control.FOCUS_NONE
	reset_b.pressed.connect(_on_reset_type)
	brow2.add_child(reset_b)

	_load_editor_from_type()


func _slice_tex(key: String) -> Texture2D:
	if _slice_tex_cache.has(key):
		return _slice_tex_cache[key]
	var path := ""
	if key == "stopFront":
		path = "res://stopFront.svg"
	elif key == "stopBack":
		path = "res://stopBack.svg"
	else:
		path = "res://assets/objects/%s.svg" % key
	var tex: Texture2D = null
	if ResourceLoader.exists(path):
		tex = load(path) as Texture2D
	_slice_tex_cache[key] = tex
	return tex


func _on_edit_mode_selected(i: int) -> void:
	_edit_mode = clampi(i, 0, 1)
	if _edit_mode == 0:
		_load_editor_from_type()
	else:
		_load_editor_from_hover()
	queue_redraw()


func _load_editor_from_type() -> void:
	if _edit_mode_opt == null or _edit_list == null:
		return
	_edit_instance_idx = -1
	if city != null and city.has_method("get_prop_def"):
		var def: Dictionary = city.get_prop_def(prop_id)
		if not def.is_empty():
			_edit_slices = (def["slices"] as Array).duplicate()
			_edit_radius = float(def.get("radius", 35.0))
			_edit_foot = def.get("foot", Vector2.ZERO)
			_refresh_prop_editor()
			return
	# No city yet (pre-bind): fall back to empty working copy.
	_edit_slices = []
	_edit_radius = 35.0
	_edit_foot = Vector2.ZERO
	_refresh_prop_editor()


func _load_editor_from_hover() -> void:
	if _edit_list == null:
		return
	_edit_instance_idx = -1
	if city == null or not city.has_method("prop_at"):
		_edit_slices = []
		_refresh_prop_editor()
		return
	var idx: int = city.prop_at(_hover)
	if idx < 0:
		# Keep the last loaded instance so the list does not flicker
		# empty while the cursor travels; info line explains the state.
		if _edit_slices.is_empty():
			_refresh_prop_editor()
		else:
			_update_edit_info()
		return
	_load_editor_from_instance(idx)


func _load_editor_from_instance(idx: int) -> void:
	if city == null:
		return
	var arr: Array = city.get("props")
	if idx < 0 or idx >= arr.size():
		return
	var d: Dictionary = arr[idx]
	_edit_instance_idx = idx
	_edit_slices = (d.get("slices", []) as Array).duplicate()
	_edit_radius = float(d.get("radius", 35.0))
	_edit_foot = d.get("foot", Vector2.ZERO)
	_refresh_prop_editor()


func _refresh_prop_editor() -> void:
	if _edit_list == null:
		return
	_refreshing_editor = true
	# Drop row-edit focus first so the freed LineEdits never fire
	# focus_exited mid-rebuild (commits early-out on this flag anyway).
	var fo := get_viewport().gui_get_focus_owner()
	if fo != null and is_instance_valid(fo) and _edit_list.is_ancestor_of(fo):
		fo.release_focus()
	for c in _edit_list.get_children():
		_edit_list.remove_child(c)
		c.queue_free()
	for i in range(_edit_slices.size()):
		_edit_list.add_child(_make_layer_row(i, String(_edit_slices[i])))
	_edit_radius_label.text = "Trunk radius (%d)" % int(_edit_radius)
	_edit_radius_slider.set_value_no_signal(_edit_radius)
	_edit_foot_label.text = "Footprint rect %dx%d (0 = circle)" % [
		int(_edit_foot.x), int(_edit_foot.y)]
	_edit_footw_slider.set_value_no_signal(_edit_foot.x)
	_edit_footh_slider.set_value_no_signal(_edit_foot.y)
	_update_edit_info()
	_refreshing_editor = false


func _make_layer_row(i: int, key: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 3)
	var idx_l := Label.new()
	idx_l.text = "%02d" % i
	idx_l.custom_minimum_size = Vector2(24, 0)
	idx_l.add_theme_font_size_override("font_size", 12)
	row.add_child(idx_l)
	var thumb := TextureRect.new()
	thumb.custom_minimum_size = Vector2(52, 34)
	thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	thumb.texture = _slice_tex(key)
	row.add_child(thumb)
	# Editable in place: type a new key + Enter (or click away) to swap
	# the layer instead of delete + re-add.
	var name_e := LineEdit.new()
	name_e.text = key
	name_e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_e.tooltip_text = "Type a layer key, Enter to apply"
	name_e.add_theme_font_size_override("font_size", 12)
	row.add_child(name_e)
	name_e.text_submitted.connect(_on_row_submitted.bind(i))
	name_e.focus_exited.connect(_on_row_focus_exited.bind(i, name_e))
	var up_b := Button.new()
	up_b.text = "^"
	up_b.focus_mode = Control.FOCUS_NONE
	up_b.tooltip_text = "Move layer down (toward ground)"
	up_b.pressed.connect(_move_edit_layer.bind(i, -1))
	row.add_child(up_b)
	var dn_b := Button.new()
	dn_b.text = "v"
	dn_b.focus_mode = Control.FOCUS_NONE
	dn_b.tooltip_text = "Move layer up (toward sky)"
	dn_b.pressed.connect(_move_edit_layer.bind(i, 1))
	row.add_child(dn_b)
	var del_b := Button.new()
	del_b.text = "x"
	del_b.focus_mode = Control.FOCUS_NONE
	del_b.tooltip_text = "Remove layer"
	del_b.pressed.connect(_del_edit_layer.bind(i))
	row.add_child(del_b)
	return row


func _update_edit_info() -> void:
	if _edit_info == null:
		return
	if _edit_mode == 0:
		_edit_info.text = "Editing TYPE %s: %d layers. Apply type, then plant." % [
			prop_id, _edit_slices.size()]
	else:
		if _edit_instance_idx >= 0:
			var arr: Array = city.get("props") if city != null else []
			var pid := prop_id
			if _edit_instance_idx < arr.size():
				pid = String((arr[_edit_instance_idx] as Dictionary).get("id", ""))
			_edit_info.text = "Editing PLACED #%d (%s): %d layers. Apply hovered." % [
				_edit_instance_idx, pid, _edit_slices.size()]
		else:
			_edit_info.text = "Hover a placed prop to load its layers."


func _canonical_slice_key(raw: String) -> String:
	# Validated layer key (exact, else case-insensitive), or "".
	var t := raw.strip_edges()
	for k in EDIT_SLICE_KEYS:
		if t == String(k):
			return String(k)
	for k in EDIT_SLICE_KEYS:
		if t.to_lower() == String(k).to_lower():
			return String(k)
	return ""


func _on_add_layer_submitted(_text: String) -> void:
	_on_add_layer()


func _on_add_layer() -> void:
	if _add_slice_edit == null:
		return
	var key := _canonical_slice_key(_add_slice_edit.text)
	if key == "":
		var t := _add_slice_edit.text.strip_edges()
		if t != "":
			_say("Unknown layer '%s' — valid: %s" % [t, ", ".join(EDIT_SLICE_KEYS)])
		return
	_edit_slices.append(key)
	_add_slice_edit.text = ""
	if _add_slice_suggest != null:
		_add_slice_suggest.visible = false
	_refresh_prop_editor()
	# Keep focus so several layers can be typed in a row.
	if _add_slice_edit != null and is_instance_valid(_add_slice_edit):
		_add_slice_edit.grab_focus()


func _on_add_layer_typed(new_text: String) -> void:
	# Live substring suggestions under the add field; hidden when the
	# text is empty or already an exact key.
	if _add_slice_suggest == null:
		return
	var t := new_text.strip_edges()
	var tl := t.to_lower()
	var matches: Array = []
	if t != "":
		for k in EDIT_SLICE_KEYS:
			if tl in String(k).to_lower():
				matches.append(String(k))
	if t == "" or (matches.size() == 1 and matches[0].to_lower() == tl):
		_add_slice_suggest.visible = false
		return
	_add_slice_suggest.clear()
	for m in matches:
		_add_slice_suggest.add_item(m)
	_add_slice_suggest.visible = not matches.is_empty()
	_add_slice_suggest.custom_minimum_size.y = clampf(
		float(matches.size()) * 24.0 + 4.0, 28.0, 130.0)


func _on_add_suggest_picked(idx: int) -> void:
	if _add_slice_edit == null or _add_slice_suggest == null:
		return
	if idx < 0 or idx >= _add_slice_suggest.item_count:
		return
	var key := _add_slice_suggest.get_item_text(idx)
	_add_slice_edit.text = key
	_add_slice_suggest.visible = false
	_add_slice_edit.grab_focus()
	_add_slice_edit.caret_column = key.length()


func _on_row_submitted(new_text: String, i: int) -> void:
	_commit_row_edit(i, new_text)


func _on_row_focus_exited(i: int, field: LineEdit) -> void:
	if not is_instance_valid(field):
		return
	_commit_row_edit(i, field.text)


func _commit_row_edit(i: int, raw: String) -> void:
	if _refreshing_editor:
		return
	if i < 0 or i >= _edit_slices.size():
		return
	var key := _canonical_slice_key(raw)
	if key == "":
		_say("Unknown layer '%s' — valid: %s" % [raw.strip_edges(), ", ".join(EDIT_SLICE_KEYS)])
		_refresh_prop_editor()
		return
	if String(_edit_slices[i]) == key:
		return
	_edit_slices[i] = key
	_refresh_prop_editor()


func _move_edit_layer(i: int, dir: int) -> void:
	var j := i + dir
	if i < 0 or i >= _edit_slices.size() or j < 0 or j >= _edit_slices.size():
		return
	var tmp: String = _edit_slices[i]
	_edit_slices[i] = _edit_slices[j]
	_edit_slices[j] = tmp
	_refresh_prop_editor()


func _del_edit_layer(i: int) -> void:
	if i < 0 or i >= _edit_slices.size():
		return
	if _edit_slices.size() <= 1:
		_say("A prop needs 1+ layers")
		return
	_edit_slices.remove_at(i)
	_refresh_prop_editor()


func _on_edit_radius(v: float) -> void:
	if _refreshing_editor:
		return
	_edit_radius = clampf(v, 5.0, 400.0)
	_edit_radius_label.text = "Trunk radius (%d)" % int(_edit_radius)


func _on_edit_footw(v: float) -> void:
	if _refreshing_editor:
		return
	_edit_foot.x = clampf(v, 0.0, 800.0)
	_edit_foot_label.text = "Footprint rect %dx%d (0 = circle)" % [
		int(_edit_foot.x), int(_edit_foot.y)]


func _on_edit_footh(v: float) -> void:
	if _refreshing_editor:
		return
	_edit_foot.y = clampf(v, 0.0, 800.0)
	_edit_foot_label.text = "Footprint rect %dx%d (0 = circle)" % [
		int(_edit_foot.x), int(_edit_foot.y)]


func _current_edit_target_idx() -> int:
	# Instance the editor writes to in "Hovered prop" mode, or the
	# currently hovered prop for one-shot "Apply hovered" clicks.
	if city == null or not city.has_method("prop_at"):
		return -1
	if _edit_mode == 1 and _edit_instance_idx >= 0:
		var arr: Array = city.get("props")
		if _edit_instance_idx < arr.size():
			return _edit_instance_idx
	return city.prop_at(_hover)


func _on_apply_type() -> void:
	if city == null or not city.has_method("set_prop_def_slices"):
		return
	if _edit_slices.is_empty():
		_say("Nothing to apply: no layers")
		return
	city.set_prop_def_slices(prop_id, _edit_slices)
	city.set_prop_def_radius(prop_id, _edit_radius)
	city.set_prop_def_foot(prop_id, _edit_foot)
	_say("Type %s: %d layers r%d foot %dx%d (new plants)" % [prop_id,
		_edit_slices.size(), int(_edit_radius),
		int(_edit_foot.x), int(_edit_foot.y)])
	queue_redraw()


func _on_apply_hovered() -> void:
	if city == null:
		return
	var idx := _current_edit_target_idx()
	if idx < 0:
		_say("Nothing hovered to apply to")
		return
	if _edit_slices.is_empty():
		_say("Nothing to apply: no layers")
		return
	city.set_prop_slices(idx, _edit_slices)
	city.set_prop_radius(idx, _edit_radius)
	city.set_prop_foot(idx, _edit_foot)
	_edit_instance_idx = idx
	_update_edit_info()
	_say("Prop #%d: %d layers r%d foot %dx%d" % [idx,
		_edit_slices.size(), int(_edit_radius),
		int(_edit_foot.x), int(_edit_foot.y)])
	queue_redraw()


func _on_apply_all_of_type() -> void:
	if city == null or not city.has_method("apply_prop_def_to_placed"):
		return
	_on_apply_type()
	var n: int = city.apply_prop_def_to_placed(prop_id)
	_say("Type %s pushed to %d placed" % [prop_id, n])
	queue_redraw()


func _on_reset_type() -> void:
	if city == null or not city.has_method("reset_prop_def"):
		return
	city.reset_prop_def(prop_id)
	_edit_mode = 0
	if _edit_mode_opt != null:
		_edit_mode_opt.select(0)
	_load_editor_from_type()
	_say("Type %s reset to default" % prop_id)
	queue_redraw()


func _sync_prop_editor_hover() -> void:
	# In instance mode, hovering a new prop loads it (same pattern as
	# the palm-height slider). Paused while typing so the working copy
	# is never yanked mid-edit. In type mode the preview stays put.
	if _ui_typing():
		return
	if tool != Tool.PROP or _edit_mode != 1 or city == null:
		return
	if not city.has_method("prop_at"):
		return
	var idx: int = city.prop_at(_hover)
	if idx != _edit_instance_idx and idx >= 0:
		_load_editor_from_instance(idx)


func set_editing(on: bool) -> void:
	if editing == on:
		return
	editing = on
	_dragging = false
	_road_pts.clear()
	_road_sharp.clear()
	_b_pts.clear()
	_p_pts.clear()
	_i_pts.clear()
	_panning = false
	if player != null and is_instance_valid(player):
		player.set("input_enabled", not on)
		if on:
			player.velocity = Vector2.ZERO
			player.set("is_firing", false)
	_refresh_visibility()
	queue_redraw()


func _say(msg: String) -> void:
	_status = msg
	if _status_label != null:
		_status_label.text = msg


# ---------------------------------------------------------------- input

func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed:
		var ke := (event as InputEventKey)
		# Typing in a LineEdit (layer keys): let the GUI own every key
		# so E / R / 1-4 / WASD never fire shortcuts mid-word. Esc just
		# drops focus.
		if _ui_typing():
			if ke.physical_keycode == KEY_ESCAPE:
				get_viewport().gui_release_focus()
				get_viewport().set_input_as_handled()
			return
		var ctrl_held := ke.ctrl_pressed or Input.is_key_pressed(KEY_CTRL) \
			or Input.is_key_pressed(KEY_META)
		if ctrl_held and ke.physical_keycode == KEY_Z:
			if editing:
				if tool == Tool.ROAD and not _road_pts.is_empty():
					_undo_last_road_point()
				elif tool == Tool.ROAD:
					_say("No road points to undo")
				elif tool == Tool.BUILDING and not _b_pts.is_empty():
					_undo_building_point()
				elif tool == Tool.BUILDING:
					_say("No outline points to undo")
				elif tool == Tool.FLOOR and not _f_pts.is_empty():
					_undo_floor_point()
				elif tool == Tool.FLOOR:
					_say("No slab points to undo")
				elif tool == Tool.PAVEMENT and not _p_pts.is_empty():
					_undo_pavement_point()
				elif tool == Tool.PAVEMENT:
					_say("No pavement points to undo")
				elif tool == Tool.ISLAND and not _i_pts.is_empty():
					_undo_island_point()
				elif tool == Tool.ISLAND:
					_say("No island points to undo")
				get_viewport().set_input_as_handled()
			return
		if ke.echo:
			return
		var k := ke.physical_keycode
		if k == KEY_E or k == KEY_F1:
			set_editing(not editing)
			get_viewport().set_input_as_handled()
			return
		if editing:
			match k:
				KEY_1:
					_set_tool(Tool.ROAD)
				KEY_2:
					_set_tool(Tool.BUILDING)
				KEY_3:
					_set_tool(Tool.FLOOR)
				KEY_4:
					_set_tool(Tool.PROP)
				KEY_5:
					_set_tool(Tool.ERASER)
				KEY_6:
					_set_tool(Tool.PAVEMENT)
				KEY_7:
					_set_tool(Tool.ISLAND)
				KEY_G:
					snap_enabled = not snap_enabled
					_sync_snap_box()
				KEY_T:
					road_sharp = not road_sharp
					_sync_sharp_box()
					_say("Sharp corners " + ("ON" if road_sharp else "OFF"))
					queue_redraw()
				KEY_R:
					var dir := -PROP_ROT_STEP if Input.is_key_pressed(KEY_SHIFT) else PROP_ROT_STEP
					if tool == Tool.ROAD and placing_crosswalk:
						_rotate_crosswalk_hover(dir)
					else:
						_rotate_prop_hover_or_ghost(dir)
				KEY_X:
					if tool == Tool.ROAD:
						_toggle_point_sharp_at_hover()
				KEY_C:
					if tool == Tool.ROAD:
						_toggle_road_sharp_at_hover()
				KEY_F:
					_fit_map_view()
				KEY_F5:
					_on_save()
				KEY_F9:
					_on_load()
				KEY_ENTER, KEY_KP_ENTER:
					if tool == Tool.ROAD and not _road_pts.is_empty():
						_finish_road()
					elif tool == Tool.BUILDING and not _b_pts.is_empty():
						_finish_building_poly()
					elif tool == Tool.FLOOR and not _f_pts.is_empty():
						_finish_floor_poly()
					elif tool == Tool.PAVEMENT and not _p_pts.is_empty():
						_finish_pavement_poly()
					elif tool == Tool.ISLAND and not _i_pts.is_empty():
						_finish_island_poly()
				KEY_ESCAPE:
					if not _road_pts.is_empty():
						_road_pts.clear()
						_road_sharp.clear()
						queue_redraw()
					elif not _b_pts.is_empty():
						_cancel_building_poly()
					elif not _f_pts.is_empty():
						_cancel_floor_poly()
					elif not _p_pts.is_empty():
						_cancel_pavement_poly()
					elif not _i_pts.is_empty():
						_cancel_island_poly()
					elif _dragging:
						_dragging = false
						queue_redraw()
					else:
						set_editing(false)
	if not editing:
		return

	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if _mouse_over_ui():
			return
		match mb.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				if mb.pressed:
					_zoom(1.15)
			MOUSE_BUTTON_WHEEL_DOWN:
				if mb.pressed:
					_zoom(1.0 / 1.15)
			MOUSE_BUTTON_MIDDLE:
				_panning = mb.pressed
				_pan_last = mb.position
			MOUSE_BUTTON_RIGHT:
				if mb.pressed:
					if not _b_pts.is_empty() and tool == Tool.BUILDING \
							and b_shape_idx == 1:
						_cancel_building_poly()
					elif not _f_pts.is_empty() and tool == Tool.FLOOR \
							and f_shape_idx == 1:
						_cancel_floor_poly()
					elif not _p_pts.is_empty() and tool == Tool.PAVEMENT \
							and p_shape_idx == 1:
						_cancel_pavement_poly()
					elif not _i_pts.is_empty() and tool == Tool.ISLAND \
							and i_shape_idx == 1:
						_cancel_island_poly()
					elif _dragging:
						_dragging = false
						queue_redraw()
					else:
						_quick_erase()
			MOUSE_BUTTON_LEFT:
				if mb.pressed:
					_begin_stroke()
				else:
					_end_stroke()
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if not _mouse_over_ui():
			_hover = _world(mm.position)
			_hover_valid = true
		if _panning and player != null:
			var cam := _cam()
			var z := 1.0
			if cam != null:
				z = maxf(cam.zoom.x, MIN_ZOOM)
			player.global_position -= mm.relative / z
		if _dragging:
			_drag_cur = _snap(_world(mm.position))
			if tool == Tool.ERASER:
				_apply_erase(_drag_cur)
			queue_redraw()
		elif editing:
			queue_redraw()


func _process(_delta: float) -> void:
	if not editing:
		return
	_fit_panel_height()
	if not _mouse_over_ui():
		_hover = _axis_locked_point(_snap(get_global_mouse_position()))
		_hover_valid = true
	_sync_hovered_parking()
	_sync_hovered_palm_height()
	_sync_prop_editor_hover()
	_update_hint()
	# WASD / arrows pan while editing (player movement is disabled).
	# Suspended while typing in a text field so caret keys stay local.
	if player != null and is_instance_valid(player) and not _ui_typing():
		var dir := Vector2.ZERO
		if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
			dir.x -= 1.0
		if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
			dir.x += 1.0
		if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
			dir.y -= 1.0
		if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
			dir.y += 1.0
		if dir != Vector2.ZERO:
			var cam := _cam()
			var z := 1.0
			if cam != null:
				z = maxf(cam.zoom.x, MIN_ZOOM)
			player.global_position += dir.normalized() * (1600.0 / z) * _delta
	queue_redraw()


func _cam() -> Camera2D:
	if player != null and is_instance_valid(player):
		return player.get_node_or_null("Camera2D") as Camera2D
	return null


func _zoom(f: float) -> void:
	var cam := _cam()
	if cam == null:
		return
	var z: float = clampf(cam.zoom.x * f, MIN_ZOOM, MAX_ZOOM)
	cam.zoom = Vector2(z, z)


func _fit_map_view() -> void:
	# Zoom out (and recenter) so the whole island + beach fits on screen.
	var cam := _cam()
	if cam == null or city == null or player == null:
		return
	var polys: Array = city.beach_polygons()
	if polys.is_empty():
		return
	var first: PackedVector2Array = polys[0]
	var r := Rect2(first[0], Vector2.ZERO)
	for poly in polys:
		for v in poly:
			r = r.expand(v)
	# Small margin so the waterline is not glued to the window edge.
	r = r.grow(maxf(r.size.x, r.size.y) * 0.05)
	var vp := get_viewport().get_visible_rect().size
	if vp.x <= 1.0 or vp.y <= 1.0 or r.size.x <= 1.0 or r.size.y <= 1.0:
		return
	var z: float = clampf(minf(vp.x / r.size.x, vp.y / r.size.y),
		MIN_ZOOM, MAX_ZOOM)
	cam.zoom = Vector2(z, z)
	player.global_position = r.get_center()
	_say("Fit map (zoom %.3f)" % z)
	queue_redraw()


func _mouse_over_ui() -> bool:
	if not editing or _panel == null or not _panel.visible:
		return false
	return _panel.get_global_rect().has_point(get_viewport().get_mouse_position())


func _ui_typing() -> bool:
	# True while a text field owns keyboard focus (layer LineEdits).
	var fo := get_viewport().gui_get_focus_owner()
	return fo is LineEdit or fo is TextEdit


func _fit_panel_height() -> void:
	# Keep the scrollable menu inside the window: everything above the
	# hint bar, clamped to a usable range. Change-guarded so it does
	# not relayout every frame.
	if _panel_scroll == null:
		return
	var vh := get_viewport().get_visible_rect().size.y
	var want := clampf(vh - 220.0, 220.0, 780.0)
	if absf(_last_panel_h - want) < 1.0:
		return
	_last_panel_h = want
	_panel_scroll.custom_minimum_size.y = want


func _world(screen_pos: Vector2) -> Vector2:
	# get_global_mouse_position() only tracks the live cursor; for motion
	# events use the canvas transform explicitly.
	var xf := get_canvas_transform().affine_inverse()
	return xf * screen_pos


func _view_world_rect(margin: float = 0.0) -> Rect2:
	# Visible world rectangle. Custom _draw() commands are not culled per
	# command, so the overlay rejects off-screen footprints itself (the
	# shipped island otherwise submits thousands of prop/building outlines
	# every frame and drops the editor to single-digit FPS).
	var vp := get_viewport().get_visible_rect().size
	var a := _world(Vector2.ZERO)
	var b := _world(vp)
	return Rect2(a, b - a).abs().grow(margin)


static func _packed_bounds(pts: PackedVector2Array) -> Rect2:
	if pts.is_empty():
		return Rect2()
	var r := Rect2(pts[0], Vector2.ZERO)
	for i in range(1, pts.size()):
		r = r.expand(pts[i])
	return r


func _view_zoom() -> float:
	var cam := _cam()
	if cam == null:
		return 1.0
	return maxf(cam.zoom.x, MIN_ZOOM)


func _screen_width(world_w: float, screen_min: float) -> float:
	# Zoom-compensated line width: stays at least `screen_min` screen
	# pixels so outlines never shrink to sub-pixel when zoomed far out.
	return maxf(world_w, screen_min / _view_zoom())


func _road_preview_step(points: Array) -> float:
	# Bound the in-progress ghost's sample count: estimate the control
	# polyline length and stretch the sampling step so a long curve cannot
	# produce thousands of ribbon vertices. The ghost is an approximation;
	# _finish_road() hands the real control points to city.add_road(),
	# which builds the road at the normal 60px step.
	var length := 0.0
	for i in range(1, points.size()):
		length += (points[i] as Vector2).distance_to(points[i - 1] as Vector2)
	return maxf(ROAD_PREVIEW_STEP,
		length / float(ROAD_PREVIEW_MAX_SAMPLES))


func _flash_pulse(speed: float = 4.0) -> float:
	# 0..1 sine pulse for flashing active road outlines.
	return 0.5 + 0.5 * sin(float(Time.get_ticks_msec()) / 1000.0 * speed)


func _snap(p: Vector2) -> Vector2:
	if not snap_enabled:
		return p
	return Vector2(snappedf(p.x, SNAP_STEP), snappedf(p.y, SNAP_STEP))


func _axis_lock_active() -> bool:
	# Z held while drawing a road: constrain the next segment to a single
	# axis (horizontal or vertical) from the previous control point, like
	# the axis grip in CAD/drawing tools. Useful for clean grid roads.
	return editing and tool == Tool.ROAD and not placing_crosswalk \
		and _road_pts.size() >= 1 and Input.is_key_pressed(KEY_Z)


func _axis_locked_point(p: Vector2) -> Vector2:
	# Lock to the dominant cursor axis so the segment stays square to the
	# grid; crossing the diagonal flips the axis without releasing Z. The
	# free coordinate is already snapped by the caller, so placed points
	# remain on-grid.
	if not _axis_lock_active():
		return p
	var base: Vector2 = _road_pts[_road_pts.size() - 1]
	var d := p - base
	if absf(d.x) >= absf(d.y):
		return Vector2(p.x, base.y)
	return Vector2(base.x, p.y)


func _set_tool(t: int) -> void:
	tool = t
	_dragging = false
	_road_pts.clear()
	_road_sharp.clear()
	_b_pts.clear()
	_f_pts.clear()
	_p_pts.clear()
	_i_pts.clear()
	if t != Tool.ROAD and placing_crosswalk:
		placing_crosswalk = false
		_sync_xw_button()
	_height_hover_idx = -1
	for i in range(_tool_buttons.size()):
		(_tool_buttons[i] as Button).button_pressed = (i == t)
	_refresh_tool_options()
	queue_redraw()


func _on_tool_button(t: int) -> void:
	_set_tool(t)


func _sync_snap_box() -> void:
	# Snap box stays in the common area; match by text.
	for c in _panel.get_child(0).get_children():
		if c is CheckButton and String((c as CheckButton).text).begins_with("Snap"):
			(c as CheckButton).button_pressed = snap_enabled


func _sync_sharp_box() -> void:
	if _sharp_check != null and is_instance_valid(_sharp_check):
		_sharp_check.set_pressed_no_signal(road_sharp)


func _sync_hovered_parking() -> void:
	# Reflect the hovered road's actual parking state in the switch, so one
	# click always toggles that road. Empty ground keeps the new-road default.
	if _parking_check == null or not is_instance_valid(_parking_check):
		return
	if tool != Tool.ROAD or city == null or not _hover_valid:
		return
	var ri: int = city.road_at(_hover)
	if ri < 0:
		return
	var roads: Array = city.get("roads")
	if ri >= roads.size():
		return
	var has := float((roads[ri] as Dictionary).get("parking", 0.0)) > 0.0
	if has != road_parking:
		road_parking = has
		_parking_check.set_pressed_no_signal(has)
		_sync_road_width_label()


func _sync_road_width_label() -> void:
	if _road_width_label == null or not is_instance_valid(_road_width_label):
		return
	var bays := CityLayout.PARKING_LANE_W * 2.0 if road_parking else 0.0
	_road_width_label.text = "New road width (travel %d / total %d)" % [
		int(road_width), int(road_width + bays)]


func _on_parking_toggle(on: bool) -> void:
	# Also acts on the last road hovered outside the panel: the switch is the
	# editor's per-road parking toggle, not just a new-road default.
	road_parking = on
	_sync_road_width_label()
	if city == null or not city.has_method("set_road_parking"):
		return
	if not _hover_valid:
		_say("Parking bays %s for new roads" % ("ON" if on else "OFF"))
		return
	var ri: int = city.road_at(_hover)
	if ri < 0:
		_say("Parking bays %s for new roads" % ("ON" if on else "OFF"))
		return
	if city.set_road_parking(ri, on):
		_say("Road #%d: parking %s" % [ri, "ON" if on else "OFF"])
		queue_redraw()


func _on_crosswalk_arm(on: bool) -> void:
	placing_crosswalk = on
	_sync_xw_button()
	if on:
		_say("Crosswalk: LMB plants on road, R rotates hovered, RMB erases")
	else:
		_say("Crosswalk placement off")
	queue_redraw()


func _sync_xw_button() -> void:
	if _xw_button != null and is_instance_valid(_xw_button):
		_xw_button.set_pressed_no_signal(placing_crosswalk)
		_xw_button.text = "Place crosswalks: %s" % (
			"ON" if placing_crosswalk else "OFF")


func _on_apply_road_style() -> void:
	# Push the tab's lanes / center / median / sidewalk / parking onto the
	# road last hovered outside the panel (new roads already inherit them).
	if city == null or not city.has_method("apply_road_style"):
		return
	if not _hover_valid:
		_say("No road hovered to restyle")
		return
	var ri: int = city.road_at(_hover)
	if ri < 0:
		_say("No road hovered to restyle")
		return
	var ck: String = ROAD_CENTER_KEYS[clampi(road_center_idx, 0,
		ROAD_CENTER_KEYS.size() - 1)]
	var sk: String = ROAD_SIDEWALK_KEYS[clampi(road_sidewalk_idx, 0,
		ROAD_SIDEWALK_KEYS.size() - 1)]
	var bay: float = CityLayout.PARKING_LANE_W if road_parking else 0.0
	if city.apply_road_style(ri, road_lanes, ck,
			"median" if road_median else "none", sk, road_sidewalk_w, bay):
		_say("Road #%d: %d lanes %s%s sidewalk %s parking %s" % [
			ri, road_lanes, ck, " +median" if road_median else "", sk,
			"ON" if road_parking else "OFF"])
	queue_redraw()


# ---------------------------------------------------------------- strokes

func _begin_stroke() -> void:
	if city == null:
		return
	var w := _snap(get_global_mouse_position())
	_hover = w
	if tool == Tool.ROAD:
		if placing_crosswalk:
			_plant_crosswalk_at(w)
			queue_redraw()
			return
		# Shift-click near an existing control point toggles its sharp
		# flag instead of adding a new point (quick edit without keys).
		if Input.is_key_pressed(KEY_SHIFT):
			if _toggle_point_sharp_at(w):
				queue_redraw()
				return
		# Z: axis lock. Constrain the new point to a horizontal or vertical
		# line through the previous point (dominant cursor axis) so grids
		# and straight runs stay clean.
		if _axis_lock_active():
			w = _axis_locked_point(w)
			_hover = w
		# Click-to-draw: each click adds a control point; double-click
		# (or Enter) finishes the road through the collected points.
		# New points inherit the current sharp mode (T / checkbox), so
		# smooth and sharp corners can be mixed within one road.
		var now := Time.get_ticks_msec()
		if _road_pts.size() >= 1 and now - _last_click_msec < 400 \
				and w.distance_to(_last_click_pos) < 24.0:
			_finish_road()
		else:
			# A locked click directly on the last point would duplicate it
			# (a zero-length segment); ask for movement along either axis.
			if _axis_lock_active() \
					and w.distance_to(_road_pts[_road_pts.size() - 1]) < 1.0:
				_say("Axis lock: move along an axis to add a point")
				return
			_road_pts.append(w)
			_road_sharp.append(road_sharp)
			if road_sharp:
				_say("%d road points (%d sharp) (double-click / Enter to finish)" % [_road_pts.size(), _count_sharp(_road_sharp)])
			else:
				_say("%d road points (double-click / Enter to finish)" % _road_pts.size())
		_last_click_msec = now
		_last_click_pos = w
		queue_redraw()
		return
	if tool == Tool.PROP:
		if prop_id == "palmtree":
			city.add_prop(w, prop_id, prop_rot, prop_hscale)
			_say("Planted %s rot %d height %.2fx at (%d, %d)" % [prop_id, int(prop_rot), prop_hscale, int(w.x), int(w.y)])
		else:
			city.add_prop(w, prop_id, prop_rot)
			_say("Planted %s rot %d at (%d, %d)" % [prop_id, int(prop_rot), int(w.x), int(w.y)])
		return
	if tool == Tool.ERASER:
		_dragging = true
		_drag_start = w
		_drag_cur = w
		_apply_erase(w)
		return
	if tool == Tool.BUILDING and b_shape_idx == 1:
		_add_building_vertex(w)
		return
	if tool == Tool.FLOOR and f_shape_idx == 1:
		_add_floor_vertex(w)
		return
	if tool == Tool.PAVEMENT and p_shape_idx == 1:
		_add_pavement_vertex(w)
		return
	if tool == Tool.ISLAND and i_shape_idx == 1:
		_add_island_vertex(w)
		return
	_dragging = true
	_drag_start = w
	_drag_cur = w
	queue_redraw()


func _add_building_vertex(w: Vector2) -> void:
	# Click-to-draw outline: each click adds a vertex; double-click
	# (or Enter / Finish) closes the polygon. Clicking near the first
	# vertex with 3+ points also closes it.
	var now := Time.get_ticks_msec()
	if _b_pts.size() >= 3:
		if w.distance_to(_b_pts[0]) < 24.0:
			_b_last_click_msec = 0
			_finish_building_poly()
			return
		if now - _b_last_click_msec < 400 \
				and w.distance_to(_b_last_click_pos) < 24.0:
			# Double-click: close without stamping a duplicate vertex.
			_b_last_click_msec = 0
			_finish_building_poly()
			return
	_b_pts.append(w)
	_b_last_click_msec = now
	_b_last_click_pos = w
	_say("%d outline points (double-click first point / Enter to finish, Esc cancels)" % _b_pts.size())
	queue_redraw()


func _undo_building_point() -> void:
	if _b_pts.is_empty():
		_say("No outline points to undo")
		return
	_b_pts.pop_back()
	_b_last_click_msec = 0
	if _b_pts.is_empty():
		_say("Outline cleared")
	else:
		_say("%d outline points (double-click first point / Enter to finish, Esc cancels)" % _b_pts.size())
	queue_redraw()


func _cancel_building_poly() -> void:
	_b_pts.clear()
	_b_last_click_msec = 0
	_say("Outline discarded")
	queue_redraw()


func _finish_building_poly() -> void:
	if city == null:
		_b_pts.clear()
		return
	if _b_pts.size() < 3:
		_say("Outline needs 3+ points")
		return
	var col := _current_color()
	var idx: int = city.add_building_poly(_b_pts, b_height, col)
	if idx < 0:
		_say("Invalid outline (self-crossing or tiny)")
		queue_redraw()
		return
	_say("Building #%d outline %d pts h%d" % [idx, _b_pts.size(), int(b_height)])
	_b_pts.clear()
	_b_last_click_msec = 0
	queue_redraw()


func _add_floor_vertex(w: Vector2) -> void:
	# Click-to-draw slab outline: each click adds a vertex; double-click
	# (or Enter / Finish) closes the polygon. Clicking near the first
	# vertex with 3+ points also closes it.
	var now := Time.get_ticks_msec()
	if _f_pts.size() >= 3:
		if w.distance_to(_f_pts[0]) < 24.0:
			_f_last_click_msec = 0
			_finish_floor_poly()
			return
		if now - _f_last_click_msec < 400 \
				and w.distance_to(_f_last_click_pos) < 24.0:
			# Double-click: close without stamping a duplicate vertex.
			_f_last_click_msec = 0
			_finish_floor_poly()
			return
	_f_pts.append(w)
	_f_last_click_msec = now
	_f_last_click_pos = w
	_say("%d slab points (double-click first point / Enter to finish, Esc cancels)" % _f_pts.size())
	queue_redraw()


func _undo_floor_point() -> void:
	if _f_pts.is_empty():
		_say("No slab points to undo")
		return
	_f_pts.pop_back()
	_f_last_click_msec = 0
	if _f_pts.is_empty():
		_say("Slab outline cleared")
	else:
		_say("%d slab points (double-click first point / Enter to finish, Esc cancels)" % _f_pts.size())
	queue_redraw()


func _cancel_floor_poly() -> void:
	_f_pts.clear()
	_f_last_click_msec = 0
	_say("Slab outline discarded")
	queue_redraw()


func _finish_floor_poly() -> void:
	if city == null:
		_f_pts.clear()
		return
	if _f_pts.size() < 3:
		_say("Slab outline needs 3+ points")
		return
	var idx: int = city.add_floor_poly(_f_pts, f_radius)
	if idx < 0:
		_say("Invalid slab outline (self-crossing or tiny)")
		queue_redraw()
		return
	_say("Floor #%d outline %d pts r%d" % [idx, _f_pts.size(), int(f_radius)])
	_f_pts.clear()
	_f_last_click_msec = 0
	queue_redraw()


# ------------------------------------------------------ pavement / island

func _add_pavement_vertex(w: Vector2) -> void:
	var now := Time.get_ticks_msec()
	if _p_pts.size() >= 3:
		if w.distance_to(_p_pts[0]) < 24.0:
			_p_last_click_msec = 0
			_finish_pavement_poly()
			return
		if now - _p_last_click_msec < 400 \
				and w.distance_to(_p_last_click_pos) < 24.0:
			_p_last_click_msec = 0
			_finish_pavement_poly()
			return
	_p_pts.append(w)
	_p_last_click_msec = now
	_p_last_click_pos = w
	_say("%d pavement points (double-click first point / Enter to finish, Esc cancels)" % _p_pts.size())
	queue_redraw()


func _undo_pavement_point() -> void:
	if _p_pts.is_empty():
		_say("No pavement points to undo")
		return
	_p_pts.pop_back()
	_p_last_click_msec = 0
	if _p_pts.is_empty():
		_say("Pavement outline cleared")
	else:
		_say("%d pavement points (double-click first point / Enter to finish, Esc cancels)" % _p_pts.size())
	queue_redraw()


func _cancel_pavement_poly() -> void:
	_p_pts.clear()
	_p_last_click_msec = 0
	_say("Pavement outline discarded")
	queue_redraw()


func _finish_pavement_poly() -> void:
	if city == null:
		_p_pts.clear()
		return
	if _p_pts.size() < 3:
		_say("Pavement outline needs 3+ points")
		return
	var mat: String = String(CityLayout.PAVEMENT_MATERIALS[
		clampi(p_material_idx, 0, CityLayout.PAVEMENT_MATERIALS.size() - 1)])
	var idx: int = city.add_pavement(_p_pts, mat, p_tint)
	if idx < 0:
		_say("Invalid pavement outline (self-crossing or tiny)")
		queue_redraw()
		return
	_say("Pavement #%d %s outline %d pts" % [idx, mat, _p_pts.size()])
	_p_pts.clear()
	_p_last_click_msec = 0
	queue_redraw()


func _stamp_pavement(rect: Rect2) -> void:
	if city == null:
		return
	var r := rect.abs()
	if r.size.x < 1.0 or r.size.y < 1.0:
		return
	var pts := [r.position, Vector2(r.end.x, r.position.y), r.end,
		Vector2(r.position.x, r.end.y)]
	var mat: String = String(CityLayout.PAVEMENT_MATERIALS[
		clampi(p_material_idx, 0, CityLayout.PAVEMENT_MATERIALS.size() - 1)])
	var idx: int = city.add_pavement(pts, mat, p_tint)
	if idx < 0:
		_say("Invalid pavement rectangle")
		return
	_say("Pavement #%d %s %dx%d at (%d, %d)" % [idx, mat, int(r.size.x),
		int(r.size.y), int(r.get_center().x), int(r.get_center().y)])


func _add_island_vertex(w: Vector2) -> void:
	var now := Time.get_ticks_msec()
	if _i_pts.size() >= 3:
		if w.distance_to(_i_pts[0]) < 24.0:
			_i_last_click_msec = 0
			_finish_island_poly()
			return
		if now - _i_last_click_msec < 400 \
				and w.distance_to(_i_last_click_pos) < 24.0:
			_i_last_click_msec = 0
			_finish_island_poly()
			return
	_i_pts.append(w)
	_i_last_click_msec = now
	_i_last_click_pos = w
	_say("%d island points (double-click first point / Enter to finish, Esc cancels)" % _i_pts.size())
	queue_redraw()


func _undo_island_point() -> void:
	if _i_pts.is_empty():
		_say("No island points to undo")
		return
	_i_pts.pop_back()
	_i_last_click_msec = 0
	if _i_pts.is_empty():
		_say("Island outline cleared")
	else:
		_say("%d island points (double-click first point / Enter to finish, Esc cancels)" % _i_pts.size())
	queue_redraw()


func _cancel_island_poly() -> void:
	_i_pts.clear()
	_i_last_click_msec = 0
	_say("Island outline discarded")
	queue_redraw()


func _finish_island_poly() -> void:
	if city == null:
		_i_pts.clear()
		return
	if _i_pts.size() < 3:
		_say("Island outline needs 3+ points")
		return
	var surf: String = String(CityLayout.ISLAND_SURFACES[
		clampi(i_surface_idx, 0, CityLayout.ISLAND_SURFACES.size() - 1)])
	var curb: String = String(CityLayout.ISLAND_CURBS[
		clampi(i_curb_idx, 0, CityLayout.ISLAND_CURBS.size() - 1)])
	var idx: int = city.add_island(_i_pts, surf, i_color, i_height, curb, false)
	if idx < 0:
		_say("Invalid island outline (self-crossing or tiny)")
		queue_redraw()
		return
	_say("Island #%d %s %s curb %d pts" % [idx, surf, curb, _i_pts.size()])
	_i_pts.clear()
	_i_last_click_msec = 0
	queue_redraw()


func _stamp_island(rect: Rect2) -> void:
	if city == null:
		return
	var r := rect.abs()
	if r.size.x < 1.0 or r.size.y < 1.0:
		return
	var pts := [r.position, Vector2(r.end.x, r.position.y), r.end,
		Vector2(r.position.x, r.end.y)]
	var surf: String = String(CityLayout.ISLAND_SURFACES[
		clampi(i_surface_idx, 0, CityLayout.ISLAND_SURFACES.size() - 1)])
	var curb: String = String(CityLayout.ISLAND_CURBS[
		clampi(i_curb_idx, 0, CityLayout.ISLAND_CURBS.size() - 1)])
	var idx: int = city.add_island(pts, surf, i_color, i_height, curb, false)
	if idx < 0:
		_say("Invalid island rectangle")
		return
	_say("Island #%d %s %s %dx%d at (%d, %d)" % [idx, surf, curb,
		int(r.size.x), int(r.size.y), int(r.get_center().x),
		int(r.get_center().y)])


func _end_stroke() -> void:
	if not _dragging:
		return
	_dragging = false
	if _mouse_over_ui():
		queue_redraw()
		return # released over the panel: cancel, don't stamp
	if city == null:
		queue_redraw()
		return
	if tool == Tool.ERASER:
		queue_redraw()
		return
	var rect := _drag_rect()
	if rect.size.x < MIN_DRAG and rect.size.y < MIN_DRAG:
		# Click without a drag: buildings/floors stamp the preset.
		if tool == Tool.BUILDING:
			_stamp_building(Rect2(rect.get_center() - b_preset * 0.5, b_preset))
		elif tool == Tool.FLOOR and f_shape_idx == 0:
			_stamp_floor(Rect2(rect.get_center() - f_preset * 0.5, f_preset))
		elif tool == Tool.PAVEMENT and p_shape_idx == 0:
			_stamp_pavement(Rect2(rect.get_center() - p_preset * 0.5, p_preset))
		elif tool == Tool.ISLAND and i_shape_idx == 0:
			_stamp_island(Rect2(rect.get_center() - i_preset * 0.5, i_preset))
		queue_redraw()
		return
	if tool == Tool.BUILDING:
		_stamp_building(rect)
	elif tool == Tool.FLOOR and f_shape_idx == 0:
		_stamp_floor(rect)
	elif tool == Tool.PAVEMENT and p_shape_idx == 0:
		_stamp_pavement(rect)
	elif tool == Tool.ISLAND and i_shape_idx == 0:
		_stamp_island(rect)
	queue_redraw()


func _plant_crosswalk_at(w: Vector2) -> void:
	# Manual zebra snapped to the nearest road ribbon (heading + span
	# default to the road's); falls back to a raw stamp when no road
	# is near so plazas can still get crossings.
	if city == null or not city.has_method("add_crosswalk"):
		return
	var frame: Array = city.nearest_road_frame(w) \
		if city.has_method("nearest_road_frame") else []
	if frame.size() >= 3:
		var idx: int = city.add_crosswalk(frame[0], float(frame[1]),
			float(frame[2]), crosswalk_len)
		_say("Crosswalk #%d on road (w %d)" % [idx, int(float(frame[2]))])
	else:
		var idx2: int = city.add_crosswalk(w, prop_rot, 1000.0 * CityLayout.MAP_SCALE, crosswalk_len)
		_say("Crosswalk #%d (no road nearby, R rotates)" % idx2)


func _finish_road() -> void:
	# Stamp the collected control points as a curve road (double-click /
	# Enter). Needs 2+ points; anything less is discarded. Per-point
	# sharp flags travel along so smooth and angular joints can mix.
	if city == null:
		_road_pts.clear()
		_road_sharp.clear()
		return
	if _road_pts.size() < 2:
		_road_pts.clear()
		_road_sharp.clear()
		_say("Road needs 2+ points")
		queue_redraw()
		return
	var count := _road_pts.size()
	var n_sharp := _count_sharp(_road_sharp)
	var ck: String = ROAD_CENTER_KEYS[clampi(road_center_idx, 0,
		ROAD_CENTER_KEYS.size() - 1)]
	var sk: String = ROAD_SIDEWALK_KEYS[clampi(road_sidewalk_idx, 0,
		ROAD_SIDEWALK_KEYS.size() - 1)]
	var i: int = city.add_road(_road_pts, road_width, _road_sharp,
		road_lanes, ck, "median" if road_median else "none", sk,
		road_sidewalk_w, 0, false,
		CityLayout.PARKING_LANE_W if road_parking else 0.0)
	if n_sharp > 0:
		_say("Road #%d  %d points (%d sharp)  width %d%s" % [
			i, count, n_sharp, int(road_width),
			" +parking" if road_parking else ""])
	else:
		_say("Road #%d  %d points  width %d%s" % [
			i, count, int(road_width),
			" +parking" if road_parking else ""])
	_road_pts.clear()
	_road_sharp.clear()
	queue_redraw()


func _count_sharp(flags: Array) -> int:
	var n := 0
	for f in flags:
		if bool(f):
			n += 1
	return n


func _undo_last_road_point() -> void:
	# Ctrl+Z while drawing a road: drop the most recently placed control
	# point (plus its sharp flag). Double-click state is reset so the next
	# click near the removed point starts a fresh stroke instead of
	# instantly finishing the road.
	if _road_pts.is_empty():
		return
	_road_pts.pop_back()
	if not _road_sharp.is_empty():
		_road_sharp.pop_back()
	_last_click_msec = 0
	if _road_pts.is_empty():
		_say("Undid last point (road cleared)")
	elif _count_sharp(_road_sharp) > 0:
		_say("%d road points (%d sharp) (double-click / Enter to finish)" % [_road_pts.size(), _count_sharp(_road_sharp)])
	else:
		_say("%d road points (double-click / Enter to finish)" % _road_pts.size())
	queue_redraw()


func _toggle_point_sharp_at(w: Vector2) -> bool:
	# Flip the sharp flag of the nearest existing road control point.
	if city == null or not city.has_method("road_point_at"):
		return false
	var hit: Array = city.road_point_at(w)
	if hit.is_empty():
		_say("No road point nearby to toggle")
		return false
	var ri: int = hit[0]
	var pi: int = hit[1]
	var now_sharp: bool = city.is_road_point_sharp(ri, pi)
	city.set_road_point_sharp(ri, pi, not now_sharp)
	_say("Road #%d point %d %s" % [ri, pi, "sharp" if not now_sharp else "smooth"])
	queue_redraw()
	return true


func _toggle_point_sharp_at_hover() -> void:
	if city == null:
		return
	_toggle_point_sharp_at(_snap(get_global_mouse_position()))


func _rotate_prop_hover_or_ghost(delta_deg: float) -> void:
	# R / Shift+R: turn the pending placement yaw. When hovering an
	# existing prop, turn that prop too so placed props stay tunable.
	prop_rot = fposmod(prop_rot + delta_deg, 360.0)
	if _prop_rot_slider != null and is_instance_valid(_prop_rot_slider):
		_prop_rot_slider.set_value_no_signal(prop_rot)
	if city != null and city.has_method("prop_at") and city.has_method("rotate_prop"):
		var w := _snap(get_global_mouse_position())
		var idx: int = city.prop_at(w)
		if idx >= 0:
			city.rotate_prop(idx, delta_deg)
			_say("Prop #%d rot %d" % [idx, int(fposmod(float((city.get("props") as Array)[idx].get("rot", 0.0)), 360.0))])
			queue_redraw()
			return
	_say("Prop rotation %d deg" % int(prop_rot))
	queue_redraw()


func _rotate_crosswalk_hover(delta_deg: float) -> void:
	# R / Shift+R while placing crosswalks: turn the hovered manual zebra
	# (same pattern as prop rotation) so skewed junctions stay tunable.
	if city == null or not city.has_method("crosswalk_at"):
		return
	var w := _snap(get_global_mouse_position())
	var idx: int = city.crosswalk_at(w)
	if idx < 0:
		_say("No crosswalk hovered (LMB plants one)")
		queue_redraw()
		return
	var arr: Array = city.get("crosswalks")
	var cur := float((arr[idx] as Dictionary).get("angle", 0.0))
	city.set_crosswalk_angle(idx, cur + delta_deg)
	_say("Crosswalk #%d angle %d" % [idx,
		int(fposmod(cur + delta_deg, 360.0))])
	queue_redraw()


func _toggle_road_sharp_at_hover() -> void:
	# Flip a whole road between all-smooth and all-sharp (handy for
	# rectangular loops): if any corner is sharp, make it all smooth,
	# otherwise make it all sharp.
	if city == null or not city.has_method("road_at"):
		return
	var w := _snap(get_global_mouse_position())
	var ri: int = city.road_at(w)
	if ri < 0:
		_say("No road nearby to convert")
		return
	var d: Dictionary = (city.get("roads") as Array)[ri]
	var raw: Array = d.get("sharp", [])
	var any_sharp := false
	for f in raw:
		if bool(f):
			any_sharp = true
			break
	city.set_road_sharp_all(ri, not any_sharp)
	_say("Road #%d %s" % [ri, "all smooth" if any_sharp else "all sharp"])
	queue_redraw()


func _drag_rect() -> Rect2:
	var r := Rect2(_drag_start, Vector2.ZERO)
	r = r.expand(_drag_cur)
	return r.abs()


func _stamp_building(rect: Rect2) -> void:
	var col := _current_color()
	city.add_building(rect.get_center(), rect.size, b_height, col)
	_say("Building %dx%d h%d at (%d, %d)" % [int(rect.size.x),
		int(rect.size.y), int(b_height),
		int(rect.get_center().x), int(rect.get_center().y)])


func _stamp_floor(rect: Rect2) -> void:
	var idx: int = city.add_floor(rect.get_center(), rect.size, f_radius)
	_say("Floor #%d %dx%d r%d at (%d, %d)" % [idx, int(rect.size.x),
		int(rect.size.y), int(f_radius),
		int(rect.get_center().x), int(rect.get_center().y)])


func _current_color() -> Color:
	if b_color_idx < 0 or b_color_idx >= ROOF_COLORS.size():
		return ROOF_COLORS[0].darkened(randf() * 0.15)
	return ROOF_COLORS[b_color_idx]


func _apply_erase(w: Vector2) -> void:
	if city == null:
		return
	# Drag-erase applies on press and on motion; see _input motion branch.
	var what: String = city.erase_at(w)
	if what != "":
		_say("Erased " + what)


func _quick_erase() -> void:
	if city == null:
		return
	var w := _snap(get_global_mouse_position())
	var what: String = city.erase_at(w)
	_say("Erased " + what if what != "" else "Nothing to erase")


# ---------------------------------------------------------------- buttons

func _on_save() -> void:
	if city == null or not city.has_method("save_map"):
		return
	if city.save_map():
		var n := 0
		var fl := 0
		var m := 0
		var r := 0
		var x := 0
		var pv := 0
		var isl := 0
		if city.get("buildings") != null:
			n = (city.get("buildings") as Array).size()
		if city.get("floors") != null:
			fl = (city.get("floors") as Array).size()
		if city.get("props") != null:
			m = (city.get("props") as Array).size()
		if city.get("roads") != null:
			r = (city.get("roads") as Array).size()
		if city.get("crosswalks") != null:
			x = (city.get("crosswalks") as Array).size()
		if city.get("pavements") != null:
			pv = (city.get("pavements") as Array).size()
		if city.get("islands") != null:
			isl = (city.get("islands") as Array).size()
		_say("Saved %d buildings, %d floors, %d props, %d roads, %d crosswalks, %d pavement, %d islands -> user://von_city_map.json" % [n, fl, m, r, x, pv, isl])
	else:
		_say("Save FAILED")


func _on_load() -> void:
	if city == null or not city.has_method("load_map"):
		return
	if city.load_map():
		_say("Loaded user://von_city_map.json")
	else:
		_say("No saved map found")


func _on_clear() -> void:
	if city == null:
		return
	city.clear_map()
	_say("Cleared roads / buildings / floors / props / crosswalks / surfaces")


func _on_regen() -> void:
	if city == null:
		return
	city.regenerate_default()
	_say("Reset to empty grass")


func _counts() -> String:
	if city == null:
		return ""
	var nb := (city.get("buildings") as Array).size()
	var nf := (city.get("floors") as Array).size() \
		if city.get("floors") != null else 0
	var np := (city.get("props") as Array).size()
	var nr := (city.get("roads") as Array).size()
	var nx := (city.get("crosswalks") as Array).size() \
		if city.get("crosswalks") != null else 0
	var npav := (city.get("pavements") as Array).size() \
		if city.get("pavements") != null else 0
	var nisl := (city.get("islands") as Array).size() \
		if city.get("islands") != null else 0
	return "%d buildings  %d floors  %d props  %d roads  %d crosswalks  %d pavement  %d islands" % [
		nb, nf, np, nr, nx, npav, nisl]


func _update_hint() -> void:
	var names := ["ROAD", "BUILDING", "FLOOR", "PROP", "ERASER",
		"PAVEMENT", "ISLAND"]
	var build_tip := "LMB-drag footprint / click preset"
	if b_shape_idx == 1:
		build_tip = "LMB add vertex, click 1st pt / double-click / Enter finish, Ctrl+Z undo, RMB/Esc cancel"
	var floor_tip := "LMB-drag slab / click preset, corner radius slider rounds the pour"
	if f_shape_idx == 1:
		floor_tip = "LMB add vertex, click 1st pt / double-click / Enter finish, Ctrl+Z undo, RMB/Esc cancel"
	var pave_tip := "LMB-drag lot / click preset, material + tint below; Polygon: LMB add vertex, Enter finish"
	var isle_tip := "LMB-drag island / click preset, surface + colour + height + curb; Polygon: LMB add vertex, Enter finish"
	var tips := ["LMB add point, double-click/Enter finish, Ctrl+Z undo, Z axis lock, T sharp, X point, C road, Shift-click point, XWALK arm for zebras",
		build_tip, floor_tip,
		"LMB plant, R rotate, layer editor below: type default vs hovered prop",
		"LMB erase prop/island/building/floor/pavement/crosswalk/road",
		pave_tip, isle_tip]
	_hint.text = "EDITING  [%s: %s]  RMB erase  MMB/WASD pan  wheel zoom  F fit map  1-7 tools  G snap  F5 save  F9 load  E exit   |   %s" % [
		names[clampi(tool, 0, names.size() - 1)],
		tips[clampi(tool, 0, tips.size() - 1)], _counts()]


func _sync_hovered_palm_height() -> void:
	# Selecting an existing palm (hovering it with the palm palette
	# active) loads its height into the slider so it can be retuned.
	if tool != Tool.PROP or prop_id != "palmtree" or city == null:
		return
	if not city.has_method("prop_at"):
		return
	var idx: int = city.prop_at(_hover)
	var found := -1
	if idx >= 0 and idx < (city.get("props") as Array).size():
		var d: Dictionary = (city.get("props") as Array)[idx]
		if String(d.get("id", "")) == "palmtree":
			found = idx
	if found == _height_hover_idx:
		return
	_height_hover_idx = found
	if found >= 0:
		var dd: Dictionary = (city.get("props") as Array)[found]
		prop_hscale = clampf(float(dd.get("hscale", 1.0)),
			PROP_HSCALE_MIN, PROP_HSCALE_MAX)
		if _prop_height_slider != null and is_instance_valid(_prop_height_slider):
			_prop_height_slider.set_value_no_signal(prop_hscale)
		_update_prop_height_label()


# ---------------------------------------------------------------- overlay

func _draw() -> void:
	if not editing or city == null:
		return
	# Walkable edge (beach waterline) + grass edge so placements can
	# use the whole beach. Walkable draws wider/brighter.
	if city.has_method("beach_polygons"):
		for edge in city.beach_polygons():
			if edge.size() >= 2:
				var eclosed := PackedVector2Array(edge)
				eclosed.append(edge[0])
				draw_polyline(eclosed, Color(0.4, 0.8, 1.0, 0.7), 24.0)
	if city.has_method("island_polygons"):
		for shore in city.island_polygons():
			if shore.size() >= 2:
				var closed := PackedVector2Array(shore)
				closed.append(shore[0])
				draw_polyline(closed, Color(0.5, 1.0, 0.5, 0.6), 8.0)
	# Only the visible slice of the map is drawn: custom draw commands are
	# not culled individually, and the full island overlay costs thousands
	# of commands per frame.
	var view := _view_world_rect(600.0)
	# Faint collider outlines so the 2D footprints stay visible over the 3D.
	for d in (city.get("buildings") as Array):
		var bd: Dictionary = d
		var bb: Rect2
		if bd.has("points") and (bd["points"] as Array).size() >= 3:
			bb = _packed_bounds(PackedVector2Array(bd["points"] as Array))
		else:
			bb = Rect2((bd["pos"] as Vector2) - (bd["size"] as Vector2) * 0.5,
				bd["size"] as Vector2)
		if view.intersects(bb):
			_draw_building_outline(bd)
	# Placed floor slabs: rounded-rect outlines (block sidewalks).
	if city.get("floors") != null:
		for fd in (city.get("floors") as Array):
			var fdd: Dictionary = fd
			var fb: Rect2
			if fdd.has("points") and (fdd["points"] as Array).size() >= 3:
				fb = _packed_bounds(PackedVector2Array(fdd["points"] as Array))
			else:
				fb = Rect2((fdd["pos"] as Vector2) - (fdd["size"] as Vector2) * 0.5,
					fdd["size"] as Vector2)
			fb = fb.grow(float(fdd.get("radius", 0.0)))
			if view.intersects(fb):
				_draw_floor_outline(fdd)
	# Freeform pavement and raised island outlines.
	if city.get("pavements") != null:
		for sd in (city.get("pavements") as Array):
			var sp := CityLayout.surface_poly(sd as Dictionary)
			if sp.size() >= 3 \
					and view.intersects(CityLayout.surface_bounds(sp)):
				_draw_pavement_outline(sd as Dictionary)
	if city.get("islands") != null:
		for sd in (city.get("islands") as Array):
			var sp := CityLayout.surface_poly(sd as Dictionary)
			if sp.size() >= 3 \
					and view.intersects(CityLayout.surface_bounds(sp)):
				_draw_island_outline(sd as Dictionary)
	# Props: cull off-screen and skip them wholesale when they are smaller
	# than a pixel on screen (fit-island zoom draws nothing useful anyway).
	if 60.0 * _view_zoom() >= 1.0:
		var prop_view := view.grow(300.0)
		for d in (city.get("props") as Array):
			var pos2: Vector2 = d["pos"]
			if not prop_view.has_point(pos2):
				continue
			var rad := float(d.get("radius", 35.0))
			if String(d.get("id", "")) in PANEL_PROP_IDS and (d.get("foot", Vector2.ZERO) as Vector2).x > 0.0:
				# Panel footprint: rotated rect matching the 2D collider.
				var ff: Vector2 = d["foot"]
				var fr := deg_to_rad(-float(d.get("rot", 0.0)))
				draw_set_transform(pos2, fr, Vector2.ONE)
				draw_rect(Rect2(-ff * 0.5, ff), Color(0.5, 1, 0.5, 0.5), false, 3.0)
				draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
				draw_arc(pos2, 120.0, 0.0, TAU, 24, Color(0.5, 1, 0.5, 0.5), 3.0)
			else:
				draw_arc(pos2, maxf(rad, 60.0), 0.0, TAU, 24, Color(0.5, 1, 0.5, 0.5), 3.0)
			# Facing tick so planted rotations stay visible top-down.
			var pr := deg_to_rad(float(d.get("rot", 0.0)))
			var pdir := Vector2(sin(pr), cos(pr))
			var rr := maxf(rad, 60.0)
			draw_line(pos2, pos2 + pdir * (rr + 90.0), Color(0.5, 1, 0.5, 0.8), 3.0)
	var _pulse := _flash_pulse()
	var _road_active := (tool == Tool.ROAD)
	var _hover_road := -1
	if _road_active and city.has_method("road_at"):
		_hover_road = city.road_at(_hover)
	var _roads: Array = city.get("roads")
	# Cached centerlines: resampling every road in _draw() cost ~13 ms per
	# frame on the shipped island, on top of road_at()'s own full pass.
	var _road_polys: Array = city.get_road_polylines_cached() \
		if city.has_method("get_road_polylines_cached") else []
	# Road bounds are grown by the widest ribbon + sidewalks so a road whose
	# centerline is just off-screen still draws its edge into view.
	var road_view := view.grow(2500.0)
	for ri in range(_roads.size()):
		var rd: Dictionary = _roads[ri]
		var rp: PackedVector2Array
		if ri < _road_polys.size():
			rp = _road_polys[ri]["pts"] as PackedVector2Array
			if not road_view.intersects(_road_polys[ri]["bounds"] as Rect2):
				continue
		else:
			rp = city.sample_curve(rd["points"] as Array, 60.0,
				rd.get("sharp", []))
		if rp.size() >= 2:
			# Always visible: at least 6 screen px wide. Flashes while
			# the Road tool is active; the hovered road flashes harder.
			var w := _screen_width(6.0, 6.0)
			var a := 0.55
			if _road_active:
				a = 0.45 + 0.4 * _pulse
				w *= 1.0 + 0.35 * _pulse
				if ri == _hover_road:
					a = 0.7 + 0.3 * _pulse
					w *= 1.25
			draw_polyline(rp, Color(1, 0.9, 0.3, a), w, true)
		var pts_arr: Array = rd["points"] as Array
		var sharp_arr: Array = rd.get("sharp", [])
		var pt_r := maxf(10.0, 7.0 / _view_zoom())
		for pi in range(pts_arr.size()):
			var v: Vector2 = pts_arr[pi]
			var is_sharp := pi < sharp_arr.size() and bool(sharp_arr[pi])
			if is_sharp:
				# Sharp corners draw as squares; smooth stay circles.
				var sq := Vector2(pt_r, pt_r)
				draw_rect(Rect2(v - sq * 0.5 - sq * 0.3 * (_pulse if _road_active else 0.0), sq * (1.0 + 0.3 * (_pulse if _road_active else 0.0))),
					Color(1, 0.45, 0.2, 0.95), false, _screen_width(4.0, 3.0))
			else:
				var cc := Color(1, 0.9, 0.3, 0.9)
				if _road_active:
					cc.a = 0.6 + 0.4 * _pulse
				draw_circle(v, pt_r, cc)
	# Manual crosswalks: rotated rects (width across, length along).
	# Auto zebras are derived at build time and not drawn here.
	if city != null and city.has_method("get_crosswalks"):
		var xw_view := view.grow(2000.0)
		for cd in (city.get("crosswalks") as Array):
			var cp: Vector2 = (cd as Dictionary)["pos"]
			if not xw_view.has_point(cp):
				continue
			var cw := float((cd as Dictionary).get("width", 1000.0 * CityLayout.MAP_SCALE))
			var cl := float((cd as Dictionary).get("length", 360.0))
			var ca := deg_to_rad(-float((cd as Dictionary).get("angle", 0.0)))
			draw_set_transform(cp, ca, Vector2.ONE)
			draw_rect(Rect2(Vector2(-cw * 0.5, -cl * 0.5), Vector2(cw, cl)),
				Color(1, 1, 1, 0.35), false, _screen_width(4.0, 3.0))
			draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	# Armed crosswalk ghost: snapped frame at the cursor.
	if tool == Tool.ROAD and placing_crosswalk and city != null \
			and city.has_method("nearest_road_frame"):
		var frame: Array = city.nearest_road_frame(_hover)
		if frame.size() >= 3:
			var fp: Vector2 = frame[0]
			var fw := float(frame[2])
			var fa := deg_to_rad(-float(frame[1]))
			draw_set_transform(fp, fa, Vector2.ONE)
			draw_rect(Rect2(Vector2(-fw * 0.5, -crosswalk_len * 0.5),
				Vector2(fw, crosswalk_len)),
				Color(1, 1, 1, 0.5 + 0.3 * _pulse), false,
				_screen_width(5.0, 3.0))
			draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	# Snap grid patch around the cursor.
	if snap_enabled:
		var gc := Color(1, 1, 1, 0.07)
		var r := 2400.0
		var x0 := snappedf(_hover.x - r, SNAP_STEP)
		var x1 := snappedf(_hover.x + r, SNAP_STEP)
		var y0 := snappedf(_hover.y - r, SNAP_STEP)
		var y1 := snappedf(_hover.y + r, SNAP_STEP)
		var x := x0
		while x <= x1:
			draw_line(Vector2(x, y0), Vector2(x, y1), gc, 1.0)
			x += SNAP_STEP
		var y := y0
		while y <= y1:
			draw_line(Vector2(x0, y), Vector2(x1, y), gc, 1.0)
			y += SNAP_STEP
	# In-progress road: control points + sampled preview through the cursor.
	# Sharp points draw as squares so the corner style is visible pre-stamp.
	# The preview flashes and keeps a minimum screen width so it stays
	# visible while zoomed out to the whole island.
	# Width-accurate ghost: the full asphalt ribbon (+ sidewalks / median /
	# lane hints) is drawn so the footprint reads before the road is placed.
	if tool == Tool.ROAD and not placing_crosswalk:
		if _road_pts.is_empty():
			_draw_road_cursor_ghost(_hover, _pulse)
		else:
			var ipr := maxf(12.0, 8.0 / _view_zoom())
			for pi in range(_road_pts.size()):
				var v: Vector2 = _road_pts[pi]
				var is_sharp := pi < _road_sharp.size() and bool(_road_sharp[pi])
				if is_sharp:
					var sq := Vector2(ipr * 2.0, ipr * 2.0) * (1.0 + 0.25 * _pulse)
					draw_rect(Rect2(v - sq * 0.5, sq),
						Color(1, 0.45, 0.2, 0.95), false, _screen_width(4.0, 3.0))
				else:
					draw_circle(v, ipr, Color(1, 0.85, 0.2, 0.6 + 0.4 * _pulse))
			var prev: Array = _road_pts.duplicate()
			prev.append(_hover)
			var prev_sharp: Array = _road_sharp.duplicate()
			prev_sharp.append(road_sharp)
			var pp: PackedVector2Array = city.sample_curve(
				prev, _road_preview_step(prev), prev_sharp)
			if pp.size() >= 2:
				_draw_road_ghost(pp, _pulse)
				var pw := _screen_width(4.0, 5.0) * (1.0 + 0.35 * _pulse)
				draw_polyline(pp, Color(1, 0.85, 0.2, 0.45 + 0.4 * _pulse), pw, true)
	# Ghost for the in-progress drag, or a cursor marker.
	if _dragging and tool == Tool.BUILDING:
		var rect := _drag_rect()
		draw_rect(rect, Color(0.4, 0.8, 1.0, 0.25), true)
		draw_rect(rect, Color(0.4, 0.8, 1.0, 0.9), false, 3.0)
	elif _dragging and tool == Tool.FLOOR and f_shape_idx == 0:
		var frect := _drag_rect()
		var fpoly := _rounded_rect_points(frect.get_center(), frect.size,
			f_radius)
		if fpoly.size() >= 3:
			draw_colored_polygon(fpoly, Color(0.7, 0.7, 0.68, 0.25))
			fpoly.append(fpoly[0])
			draw_polyline(fpoly, Color(0.7, 0.7, 0.68, 0.9),
				_screen_width(4.0, 3.0), true)
	elif _dragging and tool == Tool.PAVEMENT and p_shape_idx == 0:
		var prect := _drag_rect()
		var pc := _surface_material_color(_current_pavement_material())
		draw_rect(prect, Color(pc.r, pc.g, pc.b, 0.22), true)
		draw_rect(prect, Color(pc.r, pc.g, pc.b, 0.9), false,
			_screen_width(4.0, 3.0))
	elif _dragging and tool == Tool.ISLAND and i_shape_idx == 0:
		var irect := _drag_rect()
		draw_rect(irect, Color(0.55, 1.0, 0.95, 0.18), true)
		draw_rect(irect, Color(0.55, 1.0, 0.95, 0.9), false,
			_screen_width(4.0, 3.0), true)
	elif tool == Tool.BUILDING and b_shape_idx == 1 and not _b_pts.is_empty():
		_draw_building_poly_ghost(_pulse)
	elif tool == Tool.FLOOR and f_shape_idx == 1 and not _f_pts.is_empty():
		_draw_floor_poly_ghost(_pulse)
	elif tool == Tool.PAVEMENT and p_shape_idx == 1 and not _p_pts.is_empty():
		_draw_pavement_poly_ghost(_pulse)
	elif tool == Tool.ISLAND and i_shape_idx == 1 and not _i_pts.is_empty():
		_draw_island_poly_ghost(_pulse)
	else:
		var c := Color(1, 1, 1, 0.8)
		if tool == Tool.ROAD:
			c = Color(1, 0.85, 0.2, 0.8)
		elif tool == Tool.BUILDING:
			c = Color(0.4, 0.8, 1.0, 0.8)
			if b_shape_idx == 0:
				var pre := Rect2(_hover - b_preset * 0.5, b_preset)
				draw_rect(pre, Color(0.4, 0.8, 1.0, 0.15), true)
				draw_rect(pre, Color(0.4, 0.8, 1.0, 0.5), false, 2.0)
		elif tool == Tool.FLOOR and f_shape_idx == 0:
			c = Color(0.7, 0.7, 0.68, 0.9)
			var fpre := _rounded_rect_points(_hover, f_preset, f_radius)
			if fpre.size() >= 3:
				draw_colored_polygon(fpre, Color(0.7, 0.7, 0.68, 0.15))
				fpre.append(fpre[0])
				draw_polyline(fpre, Color(0.7, 0.7, 0.68, 0.5),
					_screen_width(2.0, 2.0), true)
		elif tool == Tool.PAVEMENT:
			c = Color(1.0, 0.72, 0.25, 0.85)
			if p_shape_idx == 0:
				var ppre := Rect2(_hover - p_preset * 0.5, p_preset)
				var pmc := _surface_material_color(
					_current_pavement_material())
				draw_rect(ppre, Color(pmc.r, pmc.g, pmc.b,
					0.12 + 0.06 * _pulse), true)
				draw_rect(ppre, Color(pmc.r, pmc.g, pmc.b, 0.55),
					false, _screen_width(2.0, 2.0), true)
		elif tool == Tool.ISLAND:
			c = Color(0.55, 1.0, 0.95, 0.9)
			if i_shape_idx == 0:
				var ipre := Rect2(_hover - i_preset * 0.5, i_preset)
				draw_rect(ipre, Color(0.55, 1.0, 0.95,
					0.10 + 0.06 * _pulse), true)
				draw_rect(ipre, Color(0.55, 1.0, 0.95, 0.55), false,
					_screen_width(2.0, 2.0), true)
		elif tool == Tool.PROP:
			c = Color(0.5, 1, 0.5, 0.8)
			draw_arc(_hover, 120.0, 0.0, TAU, 24, c, 2.0)
			var gr := deg_to_rad(prop_rot)
			var gdir := Vector2(sin(gr), cos(gr))
			draw_line(_hover, _hover + gdir * 220.0, c, 3.0)
		elif tool == Tool.ERASER:
			c = Color(1, 0.3, 0.3, 0.9)
			_highlight_hovered(c)
		draw_line(_hover - Vector2(24, 0), _hover + Vector2(24, 0), c, 3.0)
		draw_line(_hover - Vector2(0, 24), _hover + Vector2(0, 24), c, 3.0)


func _draw_building_outline(d: Dictionary) -> void:
	# Placed footprints: custom polygons draw as closed polylines with a
	# translucent fill; legacy rects keep the rect outline.
	if d.has("points") and (d["points"] as Array).size() >= 3:
		var poly := PackedVector2Array(d["points"] as Array)
		if poly.size() >= 3:
			draw_colored_polygon(poly, Color(1, 1, 1, 0.08))
			var closed := PackedVector2Array(poly)
			closed.append(poly[0])
			draw_polyline(closed, Color(1, 1, 1, 0.25), 3.0, true)
		return
	var pos: Vector2 = d["pos"]
	var size: Vector2 = d["size"]
	draw_rect(Rect2(pos - size * 0.5, size), Color(1, 1, 1, 0.25), false, 3.0)


func _rounded_rect_points(center: Vector2, size: Vector2,
		radius: float) -> PackedVector2Array:
	# 2D mirror of the 3D rounded-slab outline (axis-aligned, 6 segs/corner).
	var h := size * 0.5
	var r := clampf(radius, 0.0, minf(h.x, h.y))
	var out := PackedVector2Array()
	if r <= 0.0:
		out.append_array([center + Vector2(-h.x, -h.y),
			center + Vector2(h.x, -h.y),
			center + Vector2(h.x, h.y),
			center + Vector2(-h.x, h.y)])
		return out
	var corners: Array = [
		{"c": center + Vector2(h.x - r, h.y - r), "a0": 0.0},
		{"c": center + Vector2(-h.x + r, h.y - r), "a0": PI * 0.5},
		{"c": center + Vector2(-h.x + r, -h.y + r), "a0": PI},
		{"c": center + Vector2(h.x - r, -h.y + r), "a0": PI * 1.5},
	]
	for cn in corners:
		var cc: Vector2 = cn["c"]
		var a0: float = cn["a0"]
		for k in range(7):
			var a := a0 + PI * 0.5 * float(k) / 6.0
			out.append(cc + Vector2(cos(a), sin(a)) * r)
	return out


func _draw_floor_outline(d: Dictionary) -> void:
	# Placed slabs: rounded outline with a translucent concrete fill.
	# Custom outlines pour through the same corner fillets as the 3D.
	var poly := PackedVector2Array()
	if d.has("points") and (d["points"] as Array).size() >= 3 \
			and city != null and city.has_method("rounded_poly_outline"):
		poly = city.rounded_poly_outline(
			PackedVector2Array(d["points"] as Array),
			float(d.get("radius", 0.0)))
	else:
		var pos: Vector2 = d["pos"]
		var size: Vector2 = d["size"]
		poly = _rounded_rect_points(pos, size, float(d.get("radius", 0.0)))
	if poly.size() < 3:
		return
	draw_colored_polygon(poly, Color(0.7, 0.7, 0.68, 0.08))
	poly.append(poly[0])
	draw_polyline(poly, Color(0.7, 0.7, 0.68, 0.35), 3.0, true)


func _current_pavement_material() -> String:
	return String(CityLayout.PAVEMENT_MATERIALS[
		clampi(p_material_idx, 0, CityLayout.PAVEMENT_MATERIALS.size() - 1)])


func _surface_material_color(material: String) -> Color:
	match material:
		"concrete":
			return Color(0.76, 0.76, 0.73)
		"brick":
			return Color(0.66, 0.32, 0.27)
		"grass":
			return Color(0.32, 0.62, 0.30)
		"gravel":
			return Color(0.55, 0.49, 0.38)
		_:
			return Color(0.58, 0.58, 0.58)


func _draw_pavement_outline(d: Dictionary) -> void:
	var poly := CityLayout.surface_poly(d)
	if poly.size() < 3:
		return
	var c := _surface_material_color(String(d.get("material", "asphalt")))
	var tint := String(d.get("tint", ""))
	if tint != "" and Color.html_is_valid(tint):
		c = Color.html(tint)
	draw_colored_polygon(poly, Color(c.r, c.g, c.b, 0.16))
	var closed := PackedVector2Array(poly)
	closed.append(poly[0])
	draw_polyline(closed, Color(c.r, c.g, c.b, 0.55), 3.0, true)


func _draw_island_outline(d: Dictionary) -> void:
	var poly := CityLayout.surface_poly(d)
	if poly.size() < 3:
		return
	var c := _surface_material_color(String(d.get("surface", "concrete")))
	var tint := String(d.get("color", ""))
	if tint != "" and Color.html_is_valid(tint):
		c = Color.html(tint)
	draw_colored_polygon(poly, Color(c.r, c.g, c.b, 0.22))
	var closed := PackedVector2Array(poly)
	closed.append(poly[0])
	draw_polyline(closed, Color(0.9, 1.0, 1.0, 0.65), 4.0, true)
	# Inward ticks read as a raised curb from above without a 3D preview.
	var center := Vector2.ZERO
	for q in poly:
		center += q
	center /= float(poly.size())
	for i in range(poly.size()):
		var a := poly[i]
		var b := poly[(i + 1) % poly.size()]
		var m := (a + b) * 0.5
		var inward := center - m
		if inward.length() < 0.001:
			continue
		var tick := minf(110.0, a.distance_to(b) * 0.18)
		draw_line(m, m + inward.normalized() * tick,
			Color(0.9, 1.0, 1.0, 0.45), 2.0)


func _draw_surface_poly_ghost(pts_arr: Array, col: Color,
		pulse: float) -> void:
	if pts_arr.is_empty():
		return
	var pts := PackedVector2Array(pts_arr)
	pts.append(_hover)
	var w := _screen_width(4.0, 3.0)
	var edge_c := Color(col.r, col.g, col.b, 0.55 + 0.3 * pulse)
	if pts.size() >= 3 and _polygon_fillable(pts):
		draw_colored_polygon(pts, Color(col.r, col.g, col.b,
			0.14 + 0.08 * pulse))
	if pts.size() >= 2:
		var closed := PackedVector2Array(pts)
		closed.append(pts[0])
		draw_polyline(closed, edge_c, w, true)
	var vr := maxf(12.0, 8.0 / _view_zoom())
	for v in pts_arr:
		draw_circle(v, vr, Color(col.r, col.g, col.b, 0.6 + 0.4 * pulse))
	draw_arc(pts_arr[0], vr * 1.8, 0.0, TAU, 24, edge_c, w, true)
	draw_line(_hover - Vector2(24, 0), _hover + Vector2(24, 0),
		Color(col.r, col.g, col.b, 0.8), 3.0)
	draw_line(_hover - Vector2(0, 24), _hover + Vector2(0, 24),
		Color(col.r, col.g, col.b, 0.8), 3.0)


func _draw_pavement_poly_ghost(pulse: float) -> void:
	var c := _surface_material_color(_current_pavement_material())
	var tint := p_tint
	if tint != "" and Color.html_is_valid(tint):
		c = Color.html(tint)
	_draw_surface_poly_ghost(_p_pts, c, pulse)


func _draw_island_poly_ghost(pulse: float) -> void:
	_draw_surface_poly_ghost(_i_pts, Color(0.55, 1.0, 0.95), pulse)


func _draw_building_poly_ghost(pulse: float) -> void:
	# In-progress custom outline: translucent fill through the cursor,
	# edges + vertex dots, first vertex ringed so the click-to-close
	# target reads. Minimum screen width while zoomed far out.
	if _b_pts.is_empty():
		return
	var pts := PackedVector2Array(_b_pts)
	pts.append(_hover)
	var w := _screen_width(4.0, 3.0)
	var edge_c := Color(0.4, 0.8, 1.0, 0.55 + 0.3 * pulse)
	if pts.size() >= 3:
		draw_colored_polygon(pts, Color(0.4, 0.8, 1.0, 0.14 + 0.08 * pulse))
	var closed := PackedVector2Array(pts)
	closed.append(pts[0])
	draw_polyline(closed, edge_c, w, true)
	var vr := maxf(12.0, 8.0 / _view_zoom())
	for v in _b_pts:
		draw_circle(v, vr, Color(0.4, 0.8, 1.0, 0.6 + 0.4 * pulse))
	# Ring the closing target.
	draw_arc(_b_pts[0], vr * 1.8, 0.0, TAU, 24, edge_c, w, true)
	# Cursor marker.
	draw_line(_hover - Vector2(24, 0), _hover + Vector2(24, 0),
		Color(0.4, 0.8, 1.0, 0.8), 3.0)
	draw_line(_hover - Vector2(0, 24), _hover + Vector2(0, 24),
		Color(0.4, 0.8, 1.0, 0.8), 3.0)


func _draw_floor_poly_ghost(pulse: float) -> void:
	# In-progress slab outline: translucent concrete fill through the
	# cursor, edges + vertex dots, first vertex ringed so the
	# click-to-close target reads. Corners fillet on stamp (radius slider).
	if _f_pts.is_empty():
		return
	var pts := PackedVector2Array(_f_pts)
	pts.append(_hover)
	var w := _screen_width(4.0, 3.0)
	var edge_c := Color(0.7, 0.7, 0.68, 0.55 + 0.3 * pulse)
	if pts.size() >= 3:
		draw_colored_polygon(pts, Color(0.7, 0.7, 0.68, 0.14 + 0.08 * pulse))
	var closed := PackedVector2Array(pts)
	closed.append(pts[0])
	draw_polyline(closed, edge_c, w, true)
	var vr := maxf(12.0, 8.0 / _view_zoom())
	for v in _f_pts:
		draw_circle(v, vr, Color(0.7, 0.7, 0.68, 0.6 + 0.4 * pulse))
	# Ring the closing target.
	draw_arc(_f_pts[0], vr * 1.8, 0.0, TAU, 24, edge_c, w, true)
	# Cursor marker.
	draw_line(_hover - Vector2(24, 0), _hover + Vector2(24, 0),
		Color(0.7, 0.7, 0.68, 0.9), 3.0)
	draw_line(_hover - Vector2(0, 24), _hover + Vector2(0, 24),
		Color(0.7, 0.7, 0.68, 0.9), 3.0)


func _road_preview_normals(samples: PackedVector2Array) -> Array:
	# Averaged 2D normals per sample for offset ribbon building.
	var normals: Array = []
	normals.resize(samples.size())
	for i in range(samples.size()):
		var a := samples[maxi(i - 1, 0)]
		var b := samples[mini(i + 1, samples.size() - 1)]
		var t := b - a
		if t.length() < 0.001:
			t = Vector2.RIGHT
		normals[i] = Vector2(-t.y, t.x).normalized()
	return normals


func _offset_polyline(samples: PackedVector2Array, normals: Array, offset: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in range(samples.size()):
		out.append(samples[i] + (normals[i] as Vector2) * offset)
	return out


func _polygon_fillable(poly: PackedVector2Array) -> bool:
	# draw_colored_polygon() ear-clips its input; a ribbon that folds over
	# itself on a tight kink is rejected with an engine error every frame.
	# Test first and drop just that fill (outlines still draw).
	return poly.size() >= 3 \
		and not Geometry2D.triangulate_polygon(poly).is_empty()


func _ribbon_polygon(samples: PackedVector2Array, normals: Array, half: float) -> PackedVector2Array:
	# Left edge forward + right edge reversed = closed ribbon outline.
	var poly := PackedVector2Array()
	for i in range(samples.size()):
		poly.append(samples[i] - (normals[i] as Vector2) * half)
	for i in range(samples.size() - 1, -1, -1):
		poly.append(samples[i] + (normals[i] as Vector2) * half)
	return poly


func _draw_road_ghost(samples: PackedVector2Array, pulse: float) -> void:
	# Full-width ghost of the pending road: asphalt fill + edges, derived
	# sidewalk footprint, median strip and lane / center hints. All
	# translucent so the map stays readable underneath.
	if samples.size() < 2:
		return
	var normals := _road_preview_normals(samples)
	# Asphalt footprint = authored width + the outward shoulder the 3D
	# ribbon paints; the sidewalk ring starts at that edge. Lane hints stay
	# on the authored width (paint is not widened).
	var paint_hw := road_width * 0.5
	var hw := paint_hw + CityLayout.ROAD_SHOULDER_W
	var edge_w := _screen_width(2.0, 2.0)
	# Sidewalk total footprint first (underneath the asphalt).
	var side_key: String = ROAD_SIDEWALK_KEYS[clampi(road_sidewalk_idx, 0, ROAD_SIDEWALK_KEYS.size() - 1)]
	if side_key != "none":
		# Match city_3d.gd widening (SIDEWALK_WIDEN) so the ghost matches
		# the built slab.
		var sw := road_sidewalk_w * 1.25
		var total_hw := hw + sw
		var side_poly := _ribbon_polygon(samples, normals, total_hw)
		if _polygon_fillable(side_poly):
			draw_colored_polygon(side_poly, Color(0.4, 0.8, 1.0, 0.10 + 0.05 * pulse))
		var left_side: String = side_key
		if left_side == "both" or left_side == "left":
			draw_polyline(_offset_polyline(samples, normals, -total_hw),
				Color(0.4, 0.8, 1.0, 0.45 + 0.25 * pulse), edge_w, true)
		if left_side == "both" or left_side == "right":
			draw_polyline(_offset_polyline(samples, normals, total_hw),
				Color(0.4, 0.8, 1.0, 0.45 + 0.25 * pulse), edge_w, true)
	# Asphalt fill + edges.
	var poly := _ribbon_polygon(samples, normals, hw)
	if _polygon_fillable(poly):
		draw_colored_polygon(poly, Color(1, 0.85, 0.2, 0.16 + 0.10 * pulse))
	var edge_c := Color(1, 0.85, 0.2, 0.55 + 0.30 * pulse)
	draw_polyline(_offset_polyline(samples, normals, -hw), edge_c, edge_w, true)
	draw_polyline(_offset_polyline(samples, normals, hw), edge_c, edge_w, true)
	# Round end caps showing the bulldozer footprint at the cursor.
	draw_circle(samples[samples.size() - 1], hw, Color(1, 0.85, 0.2, 0.14 + 0.08 * pulse))
	draw_arc(samples[samples.size() - 1], hw, 0.0, TAU, 32, edge_c, edge_w, true)
	# Median strip (fixed world width, mirrors CityLayout.MEDIAN_W).
	if road_median and road_width >= 990.0 * CityLayout.MAP_SCALE:
		var med_poly := _ribbon_polygon(samples, normals, 195.0)
		if _polygon_fillable(med_poly):
			draw_colored_polygon(med_poly, Color(0.55, 0.55, 0.53, 0.55))
	# Lane separators + center line hints (paint only, width stays master).
	# Lane joints stay faint white; the center line uses the configured
	# style so double-yellow vs dashed-white reads before stamping.
	if road_lanes > 1:
		var lane_c := Color(1, 1, 1, 0.35 + 0.20 * pulse)
		for k in range(1, road_lanes):
			var off := -paint_hw + road_width * float(k) / float(road_lanes)
			# Skip the middle joint on even lane counts: the center line
			# below covers it in the configured color.
			if road_lanes % 2 == 0 and k == road_lanes / 2:
				continue
			draw_polyline(_offset_polyline(samples, normals, off), lane_c, _screen_width(1.5, 1.5), true)
	var center_key: String = ROAD_CENTER_KEYS[clampi(road_center_idx, 0, ROAD_CENTER_KEYS.size() - 1)]
	if center_key != "none":
		var cc := Color(1, 1, 1, 0.45 + 0.25 * pulse)
		if center_key == "double_yellow":
			cc = Color(1.0, 0.85, 0.1, 0.55 + 0.25 * pulse)
		draw_polyline(_offset_polyline(samples, normals, 0.0), cc, _screen_width(1.5, 1.5), true)


func _draw_road_cursor_ghost(center: Vector2, pulse: float) -> void:
	# No points yet: show the road width as a disc so the footprint reads
	# before the first click. Sidewalk total shows as an outer ring.
	if placing_crosswalk:
		return
	var hw := road_width * 0.5 + CityLayout.ROAD_SHOULDER_W
	var edge_c := Color(1, 0.85, 0.2, 0.55 + 0.30 * pulse)
	draw_circle(center, hw, Color(1, 0.85, 0.2, 0.14 + 0.08 * pulse))
	draw_arc(center, hw, 0.0, TAU, 32, edge_c, _screen_width(2.0, 2.0), true)
	var side_key2: String = ROAD_SIDEWALK_KEYS[clampi(road_sidewalk_idx, 0, ROAD_SIDEWALK_KEYS.size() - 1)]
	if side_key2 != "none":
		var total_hw := hw + road_sidewalk_w * 1.25
		var side_c := Color(0.4, 0.8, 1.0, 0.45 + 0.25 * pulse)
		draw_arc(center, total_hw, 0.0, TAU, 40, side_c, _screen_width(2.0, 2.0), true)


func _highlight_hovered(c: Color) -> void:
	if city == null:
		return
	if city.has_method("prop_at") and city.prop_at(_hover) >= 0:
		draw_arc(_hover, 160.0, 0.0, TAU, 24, c, 4.0)
		return
	if city.has_method("building_at"):
		var i: int = city.building_at(_hover)
		if i >= 0:
			var d: Dictionary = (city.get("buildings") as Array)[i]
			if d.has("points") and (d["points"] as Array).size() >= 3:
				var poly := PackedVector2Array(d["points"] as Array)
				var closed := PackedVector2Array(poly)
				closed.append(poly[0])
				draw_polyline(closed, c, 5.0, true)
			else:
				var pos: Vector2 = d["pos"]
				var size: Vector2 = d["size"]
				draw_rect(Rect2(pos - size * 0.5, size), c, false, 5.0)
			return
	if city.has_method("floor_at") and city.get("floors") != null:
		var fi: int = city.floor_at(_hover)
		if fi >= 0 and fi < (city.get("floors") as Array).size():
			var fdd: Dictionary = (city.get("floors") as Array)[fi]
			var fpoly := _rounded_rect_points(
				fdd["pos"], fdd["size"], float(fdd.get("radius", 0.0)))
			if fpoly.size() >= 3:
				fpoly.append(fpoly[0])
				draw_polyline(fpoly, c, 5.0, true)
			return
	if city.has_method("island_at"):
		var ii: int = city.island_at(_hover)
		if ii >= 0 and city.get("islands") != null \
				and ii < (city.get("islands") as Array).size():
			var id: Dictionary = (city.get("islands") as Array)[ii]
			var ipoly := CityLayout.surface_poly(id)
			if ipoly.size() >= 3:
				ipoly.append(ipoly[0])
				draw_polyline(ipoly, c, 5.0, true)
			return
	if city.has_method("pavement_at"):
		var pi: int = city.pavement_at(_hover)
		if pi >= 0 and city.get("pavements") != null \
				and pi < (city.get("pavements") as Array).size():
			var pd: Dictionary = (city.get("pavements") as Array)[pi]
			var ppoly := CityLayout.surface_poly(pd)
			if ppoly.size() >= 3:
				ppoly.append(ppoly[0])
				draw_polyline(ppoly, c, 5.0, true)
			return
	if city.has_method("road_at"):
		var idx: int = city.road_at(_hover)
		if idx >= 0 and idx < (city.get("roads") as Array).size():
			var rd2: Dictionary = (city.get("roads") as Array)[idx]
			var hp2: PackedVector2Array = city.sample_curve(
				rd2["points"] as Array, 60.0, rd2.get("sharp", []))
			if hp2.size() >= 2:
				var hw := _screen_width(8.0, 7.0) * (1.0 + 0.35 * _flash_pulse())
				var hc := c
				hc.a = 0.6 + 0.4 * _flash_pulse()
				draw_polyline(hp2, hc, hw, true)
