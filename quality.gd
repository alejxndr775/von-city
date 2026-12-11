class_name QualitySettings
extends Node
## Global performance/quality presets.
##
## The game is built for desktop GPUs, but it also has to be playable on a
## very weak integrated GPU (the target low-end device is a Dell Chromebook 11
## 3120: Intel Celeron N2840, 2-4 GB shared RAM, Intel HD Graphics Bay Trail
## with 4 EUs, 1366x768 panel). There, the cost is almost entirely per-pixel
## shader work (the asphalt/sidewalk/water shaders are procedural noise
## fields) plus the extra shadow + edge-light passes, so this module exposes
## one switch that dials all of that down together.
##
## Three presets:
##   LOW    - 0.6x internal render resolution, cheapest shader paths, no sun
##            shadow pass, no sprite rim pass, no prop shadows, no palm sway,
##            small traffic/pedestrian and streetlight budgets, 30 Hz physics.
##            Meant for Chromebook-class hardware and the Web export.
##   MEDIUM - 0.85x render resolution, mid shader paths, reduced budgets.
##   HIGH   - the authored look (full shader paths, 2048 shadows, all rim
##            lights, full budgets). This is the default on capable GPUs.
##   EXTREME - warm realistic grade above HIGH (detail_level 3 shader paths,
##            layered photorealistic grass + cracked/worn sidewalk + rougher
##            road asphalt, 4096 shadows, wider light/fleet budgets, denser
##            foliage, elevation-scaled shadow softening).
##            Opt-in only: auto-detection never picks it.
##
## Selection order:
##   1. `--quality low|medium|high|extreme` on the command line (after `--`)
##   2. the profile the player saved from the title screen (SETTINGS_PATH)
##   3. auto-detection from the GPU name / CPU / RAM / Web export
##   4. HIGH (auto-detection never returns EXTREME; it is opt-in only)
##
## Every preset is a base value table (PRESET_VALUES), and the title-screen
## settings panel can edit any individual knob listed in KNOBS. Those edits
## are stored in `overrides` and persisted in SETTINGS_PATH, so a profile stays
## a meaningful preset while "low with shadows on" (etc.) still works. Picking
## a profile clears the overrides; the menu's Reset button does the same.
##
## Modules read the static knobs (`shader_detail`, `prop_edge_light`, ...) at
## build time, so the values are resolved before the city builds. A runtime
## change (console `quality low`) re-applies the live knobs and rebuilds the
## city so material-dependent changes take effect; that console command uses
## the pure preset and ignores/saves nothing about the custom overrides.

enum Preset { LOW, MEDIUM, HIGH, EXTREME }

const PRESET_NAMES := ["low", "medium", "high", "extreme"]

## User-tunable knobs, in the order the title-screen settings panel lists them.
## The active profile supplies the base value (PRESET_VALUES); a saved override
## in `overrides` replaces it, so a profile stays a preset and every individual
## setting can still be edited.
##
## kind: "bool" | "int" | "float" | "option". "option" carries
## `options: [[label, value], ...]`; numeric kinds carry min/max/step.
## "format": "percent" renders render_scale as 0-100%; "unit" is appended.
const KNOBS := {
	"render_scale": {
		"label": "Render resolution", "kind": "float",
		"min": 0.4, "max": 1.0, "step": 0.05, "format": "percent"},
	"shader_detail": {
		"label": "Shader detail", "kind": "option",
		"options": [["Low", 0], ["Medium", 1], ["Full", 2], ["Extreme", 3]]},
	"sun_shadows": {
		"label": "Sun & moon shadows", "kind": "bool"},
	"shadow_atlas": {
		"label": "Shadow map resolution", "kind": "option",
		"options": [["1024", 1024], ["2048", 2048], ["4096", 4096]]},
	"prop_shadows": {
		"label": "Prop shadows", "kind": "bool"},
	"actor_edge_light": {
		"label": "Character edge light", "kind": "bool"},
	"prop_edge_light": {
		"label": "Prop edge light", "kind": "bool"},
	"prop_sway": {
		"label": "Palm sway", "kind": "bool"},
	# Traffic/pedestrian caps can only shrink the authored fleet (traffic.gd
	# and pedestrians.gd take mini(authored, preset)), so the sliders stop at
	# the EXTREME values instead of offering no-op increases.
	"max_cars": {
		"label": "Traffic density", "kind": "int", "min": 0, "max": 32, "step": 1},
	"max_peds": {
		"label": "Pedestrian density", "kind": "int", "min": 0, "max": 36, "step": 1},
	"street_lights": {
		"label": "Lit streetlights", "kind": "int", "min": 0, "max": 80, "step": 1},
	"car_headlights": {
		"label": "Car headlights", "kind": "int", "min": 0, "max": 10, "step": 1},
	"water_subdiv": {
		"label": "Water detail", "kind": "int", "min": 16, "max": 180, "step": 4},
	"minimap_hz": {
		"label": "Minimap refresh", "kind": "int", "min": 5, "max": 30, "step": 1,
		"unit": " Hz"},
	"edge_light_hz": {
		"label": "Edge-light refresh", "kind": "int", "min": 2, "max": 20, "step": 1,
		"unit": " Hz"},
	"physics_hz": {
		"label": "Physics rate", "kind": "option",
		"options": [["30 Hz", 30], ["45 Hz", 45], ["60 Hz", 60]]},
}

## Base values for each profile. Keys mirror KNOBS plus the internal batching
## knob `prop_cell` (not exposed in the menu). `apply()` copies one of these
## tables and then layers the user's overrides on top.
const PRESET_VALUES := {
	0: { # LOW
		"shader_detail": 0,
		"render_scale": 0.6,
		"sun_shadows": false,
		"shadow_atlas": 1024,
		"prop_shadows": false,
		"actor_edge_light": false,
		"prop_edge_light": false,
		"prop_sway": false,
		"street_lights": 36,
		"car_headlights": 4,
		"max_cars": 12,
		"max_peds": 12,
		"minimap_hz": 10.0,
		"water_subdiv": 56,
		"edge_light_hz": 4.0,
		"physics_hz": 30,
		"prop_cell": 49152.0,
	},
	1: { # MEDIUM
		"shader_detail": 1,
		"render_scale": 0.85,
		"sun_shadows": true,
		"shadow_atlas": 1024,
		"prop_shadows": true,
		"actor_edge_light": true,
		"prop_edge_light": true,
		"prop_sway": true,
		"street_lights": 46,
		"car_headlights": 6,
		"max_cars": 20,
		"max_peds": 22,
		"minimap_hz": 15.0,
		"water_subdiv": 120,
		"edge_light_hz": 6.0,
		"physics_hz": 45,
		"prop_cell": 16384.0,
	},
	2: { # HIGH
		"shader_detail": 2,
		"render_scale": 1.0,
		"sun_shadows": true,
		"shadow_atlas": 2048,
		"prop_shadows": true,
		"actor_edge_light": true,
		"prop_edge_light": true,
		"prop_sway": true,
		"street_lights": 56,
		"car_headlights": 8,
		"max_cars": 28,
		"max_peds": 30,
		"minimap_hz": 20.0,
		"water_subdiv": 180,
		"edge_light_hz": 10.0,
		"physics_hz": 60,
		"prop_cell": 12288.0,
	},
	3: { # EXTREME
		"shader_detail": 3,
		"render_scale": 1.0,
		"sun_shadows": true,
		"shadow_atlas": 4096,
		"prop_shadows": true,
		"actor_edge_light": true,
		"prop_edge_light": true,
		"prop_sway": true,
		"street_lights": 64,
		"car_headlights": 8,
		"max_cars": 32,
		"max_peds": 36,
		"minimap_hz": 30.0,
		"water_subdiv": 180,
		"edge_light_hz": 15.0,
		"physics_hz": 60,
		"prop_cell": 8192.0,
	},
}

## 0 = cheapest procedural shader path, 1 = mid, 2 = full authored look,
## 3 = extreme (adds the layered blade/normal-mapped turf in grass.gdshader,
## the cracked/worn photorealistic pour in sidewalk.gdshader and the rougher
## reference pour in road_asphalt.gdshader; the warm grade stays on every
## tier, not gated on this value).
static var shader_detail := 2

## Internal 3D render scale (1.0 = native window resolution).
static var render_scale := 1.0

## Directional sun/moon shadows.
static var sun_shadows := true
static var shadow_atlas := 2048
## Props (palms/lamps/signs) cast shadows. Towers always do when shadows are on.
static var prop_shadows := true

## Additive sprite rim pass on actors and stacked props (sprite_edge_light).
static var actor_edge_light := true
static var prop_edge_light := true

## Palm frond wind sway (rewrites MultiMesh transforms at SWAY_UPDATE_HZ).
static var prop_sway := true

## Night light budgets. street_lights is the ceiling on simultaneously lit
## streetlamps (every lamp whose pool can reach the view lights up — the
## selection reach adds the lamp's own omni range to the render distance — so
## the ceiling is sized to that count at each preset's typical resolution, not
## to a hand-picked near-player pool).
static var street_lights := 56
static var car_headlights := 8

## Fleet budgets.
static var max_cars := 28
static var max_peds := 30

## Minimap redraw rate (Hz).
static var minimap_hz := 20.0

## Water plane tessellation per axis (180 = the authored swells).
static var water_subdiv := 180

## Actor rim re-solve rate (Hz).
static var edge_light_hz := 10.0

## World-cell edge for the static street/tower batches (px). Smaller = more
## meshes but tighter frustum culling; larger = fewer draw calls but every
## bucket spans more of the island. Measured on a desktop GPU: splitting the
## streets into 24k cells cut submitted primitives from 2.0M to 1.0M but cost
## ~40% frame rate (767 small meshes vs 89 merged ones), so the default merges
## one mesh per material. Pass `--static-cell 24000` to test the culling mode
## on a device where vertex/driver cost may dominate instead.
static var static_cell := 1000000.0

## World cell for the batched prop MultiMeshes (see PROP_CELL). Merging cells
## trades frustum culling for fewer MultiMesh submissions; like the static
## batches, one big batch per texture wins on a draw-call-bound machine, so the
## quality preset widens it on LOW.
static var prop_cell := 12288.0

## Physics tick rate. The player, traffic and pedestrians all run gameplay
## logic in _physics_process, so halving the tick rate halves that CPU cost on
## a 2-core laptop (the delta-based motion stays identical, it just steps half
## as often, which a 30 fps target cannot resolve anyway).
static var physics_hz := 60

static var preset: int = Preset.HIGH
## True once boot() has run, so a second call from a harness is a no-op.
static var booted := false

## The player's profile choice from the title screen: "auto" or a preset name.
## Persisted in SETTINGS_PATH so the next launch keeps it.
static var choice := "auto"

## Per-knob edits layered on top of the active profile. Keys are KNOBS keys,
## values are the validated overrides. Persisted in the `[overrides]` section
## of SETTINGS_PATH. Choosing a profile clears them (a preset means its
## defaults); editing a single knob adds/updates one entry.
static var overrides: Dictionary = {}
const SETTINGS_PATH := "user://von_city_settings.cfg"
const OVERRIDES_SECTION := "overrides"

## While true the render scale is held at 1.0 (native). The title screen sets
## it so its logo and menu text stay crisp; starting the game clears it so the
## city renders at the profile's scale. Everything else in the profile still
## applies either way.
static var render_scale_suspended := false

static var _applied_viewport: Viewport = null


## Autoload entry point (see project.godot: QualityBoot). Called unqualified so
## the script does not depend on its own class_name being registered yet.
func _enter_tree() -> void:
	boot()


## Resolve and apply the effective preset. Precedence:
##   1. `--quality low|medium|high|extreme` on the command line (a dev harness
##      override; never written to disk),
##   2. the profile the player picked on the title screen (persisted),
##   3. auto-detection (see _detect_preset).
## Safe to call from any harness; repeated calls are ignored.
static func boot() -> void:
	if booted:
		return
	booted = true
	choice = load_choice()
	overrides = load_overrides()
	# A dev harness forcing a profile wants that profile's exact values, so
	# saved custom tweaks are ignored for the run (they stay on disk).
	if cli_choice() != "":
		overrides.clear()
	preset = resolve_preset()
	_prune_overrides()
	apply(preset)
	var cell := _arg_value("--static-cell")
	if cell != "":
		static_cell = maxf(float(cell), 1000.0)


## The preset the current settings would produce, without applying it.
static func resolve_preset() -> int:
	var forced := _arg_value("--quality")
	if forced != "":
		var idx := PRESET_NAMES.find(forced.to_lower())
		if idx >= 0:
			return idx
		push_warning("quality: unknown --quality '%s' (use low|medium|high|extreme)" % forced)
	if choice != "" and choice != "auto":
		var idx2 := PRESET_NAMES.find(choice)
		if idx2 >= 0:
			return idx2
	return auto_preset()


## What auto-detection picks on this machine. Also shown in the title-screen
## settings panel so "Auto" is not a mystery.
static func auto_preset() -> int:
	var saved := choice
	choice = "auto"
	var p := _detect_preset()
	choice = saved
	return p


# ---------------------------------------------------------------- profile choice

## Persist the player's pick and apply it. `name` is "auto" / "low" / "medium" /
## "high" / "extreme". Picking a profile means "start from this preset", so it clears any
## custom knob edits. Applying before the city builds (i.e. from the title
## screen) is the intended path; a mid-run change needs a city rebuild (console
## `quality`).
static func set_choice(name: String) -> void:
	var want := name.to_lower()
	if want != "auto" and not PRESET_NAMES.has(want):
		push_warning("quality: unknown profile '%s'" % name)
		return
	choice = want
	overrides.clear()
	save_settings()
	apply(resolve_preset())


## Short label for the current choice ("Auto (High)" when auto-detected,
## "High (custom)" once individual knobs are overridden).
static func choice_label() -> String:
	var base := "Auto (%s)" % PRESET_NAMES[auto_preset()].capitalize()
	if choice != "auto":
		base = choice.capitalize()
	return base + (" · custom" if has_overrides() else "")


## The preset `--quality` forces for this run (dev harnesses), or "" when the
## command line is not overriding the profile.
static func cli_choice() -> String:
	var v := _arg_value("--quality").to_lower()
	return v if PRESET_NAMES.has(v) else ""


static func load_choice() -> String:
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_PATH) != OK:
		return "auto"
	var v := String(cfg.get_value("quality", "profile", "auto")).to_lower()
	if v != "auto" and not PRESET_NAMES.has(v):
		return "auto"
	return v


## Load and validate the saved per-knob overrides. Unknown keys and values out
## of range are dropped, so a hand-edited or old cfg cannot corrupt a preset.
static func load_overrides() -> Dictionary:
	var out: Dictionary = {}
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_PATH) != OK:
		return out
	if not cfg.has_section(OVERRIDES_SECTION):
		return out
	for key in cfg.get_section_keys(OVERRIDES_SECTION):
		if not KNOBS.has(key):
			continue
		var v: Variant = _validate_knob(key, cfg.get_value(OVERRIDES_SECTION, key))
		if v != null:
			out[key] = v
	return out


## Persist the profile and every override together.
static func save_settings() -> void:
	var cfg := ConfigFile.new()
	# Keep unrelated sections/keys intact if the file already holds more.
	cfg.load(SETTINGS_PATH)
	cfg.set_value("quality", "profile", choice)
	if cfg.has_section(OVERRIDES_SECTION):
		cfg.erase_section(OVERRIDES_SECTION)
	for key in overrides:
		cfg.set_value(OVERRIDES_SECTION, key, overrides[key])
	var err := cfg.save(SETTINGS_PATH)
	if err != OK:
		push_warning("quality: could not save %s (err %d)" % [SETTINGS_PATH, err])


# ---------------------------------------------------------------- knob overrides

## True when at least one individual setting differs from the preset defaults.
static func has_overrides() -> bool:
	return not overrides.is_empty()


static func is_overridden(key: String) -> bool:
	return overrides.has(key)


## The base value the active preset defines for `key` (ignores overrides).
## Pass `p` to query another profile.
static func preset_knob_value(key: String, p: int = -1) -> Variant:
	var idx := preset if p < 0 else clampi(p, Preset.LOW, Preset.EXTREME)
	var table: Dictionary = PRESET_VALUES[idx]
	return table.get(key)


## All effective knob values, for the settings UI to populate its controls.
static func _knob_snapshot() -> Dictionary:
	return {
		"render_scale": render_scale,
		"shader_detail": shader_detail,
		"sun_shadows": sun_shadows,
		"shadow_atlas": shadow_atlas,
		"prop_shadows": prop_shadows,
		"actor_edge_light": actor_edge_light,
		"prop_edge_light": prop_edge_light,
		"prop_sway": prop_sway,
		"max_cars": max_cars,
		"max_peds": max_peds,
		"street_lights": street_lights,
		"car_headlights": car_headlights,
		"water_subdiv": water_subdiv,
		"minimap_hz": minimap_hz,
		"edge_light_hz": edge_light_hz,
		"physics_hz": physics_hz,
	}


## Public snapshot for UI code. Kept separate so the leading underscore on the
## internal builder does not make callers awkward.
static func settings_snapshot() -> Dictionary:
	return _knob_snapshot()


## Edit one knob. The value is validated against KNOBS and stored as an
## override on top of the active profile; the profile itself is unchanged.
## Applies immediately (before the city builds this is the whole job; a
## mid-run change to a build-time knob needs a city rebuild).
static func set_override(key: String, value: Variant) -> void:
	if not KNOBS.has(key):
		push_warning("quality: unknown setting '%s'" % key)
		return
	var v: Variant = _validate_knob(key, value)
	if v == null:
		push_warning("quality: invalid value for '%s'" % key)
		return
	# Editing a knob back to the profile's own value is not an override: drop
	# the entry so the row stops reading as edited.
	if v == preset_knob_value(key):
		overrides.erase(key)
	else:
		overrides[key] = v
	save_settings()
	apply(preset)


## Drop entries that match the active profile's value (they are not really
## custom) and persist the cleanup. Called after boot resolves the profile, so
## a cfg written against a different profile does not leave phantom overrides.
static func _prune_overrides() -> void:
	var changed := false
	for key in overrides.keys():
		if overrides[key] == preset_knob_value(key):
			overrides.erase(key)
			changed = true
	if changed:
		save_settings()


## Drop every custom edit and return to the active profile's defaults.
static func clear_overrides() -> void:
	if overrides.is_empty():
		return
	overrides.clear()
	save_settings()
	apply(preset)


## Clamp/coerce a stored or requested value to the knob's declared range.
## Returns null when `key` is not a known knob.
static func _validate_knob(key: String, value: Variant) -> Variant:
	if not KNOBS.has(key):
		return null
	var spec: Dictionary = KNOBS[key]
	match String(spec.get("kind", "")):
		"bool":
			return bool(value)
		"int":
			return clampi(int(value), int(spec["min"]), int(spec["max"]))
		"float":
			var lo := float(spec["min"])
			var hi := float(spec["max"])
			var step := float(spec.get("step", 0.0))
			var v := clampf(float(value), lo, hi)
			if step > 0.0:
				v = clampf(snappedf(v, step), lo, hi)
			return v
		"option":
			var options: Array = spec["options"]
			for opt in options:
				if int(opt[1]) == int(value):
					return int(value)
			return int(options[0][1])
	return null


## Re-apply a preset. `with_overrides` layers the player's custom edits on top
## (the normal path); dev tools pass false to get the pure profile. Live
## changes (render scale, shadow atlas, physics rate) land immediately;
## material-dependent changes need a city rebuild, which the caller owns (see
## console.gd `quality`).
static func apply(p: int, with_overrides := true) -> void:
	preset = clampi(p, Preset.LOW, Preset.EXTREME)
	var values: Dictionary = (PRESET_VALUES[preset] as Dictionary).duplicate()
	if with_overrides:
		for key in overrides:
			values[key] = overrides[key]
	_apply_values(values)
	_apply_live()


## Push one value table (a preset merged with overrides) into the static knobs.
static func _apply_values(v: Dictionary) -> void:
	shader_detail = int(v["shader_detail"])
	render_scale = float(v["render_scale"])
	sun_shadows = bool(v["sun_shadows"])
	shadow_atlas = int(v["shadow_atlas"])
	prop_shadows = bool(v["prop_shadows"])
	actor_edge_light = bool(v["actor_edge_light"])
	prop_edge_light = bool(v["prop_edge_light"])
	prop_sway = bool(v["prop_sway"])
	street_lights = int(v["street_lights"])
	car_headlights = int(v["car_headlights"])
	max_cars = int(v["max_cars"])
	max_peds = int(v["max_peds"])
	minimap_hz = float(v["minimap_hz"])
	water_subdiv = int(v["water_subdiv"])
	edge_light_hz = float(v["edge_light_hz"])
	physics_hz = int(v["physics_hz"])
	prop_cell = float(v["prop_cell"])


static func preset_name() -> String:
	return PRESET_NAMES[clampi(preset, 0, PRESET_NAMES.size() - 1)]


## True when the Extreme tier is active (detail_level 3: layered turf +
## cracked sidewalk + rougher road asphalt, 4096 shadow atlas, denser
## foliage, wider prop cells/fleet, elevation-scaled shadow softening in
## City3D). The warm color grade is on every tier, not gated here.
static func is_extreme() -> bool:
	return preset == Preset.EXTREME or shader_detail >= 3


## Knobs that can change under a running game without rebuilding geometry.
static func _apply_live() -> void:
	# Shadow atlas is a RenderingServer value, not a project setting, so it can
	# change at runtime (project.godot seeds the HIGH value at boot).
	RenderingServer.directional_shadow_atlas_set_size(shadow_atlas, true)
	Engine.physics_ticks_per_second = physics_hz
	_apply_render_scale()


## Override just the internal render scale (bench harnesses use this to
## separate per-pixel cost from the rest of the frame).
static func set_render_scale(scale: float) -> void:
	render_scale = clampf(scale, 0.2, 1.0)
	_apply_render_scale()


# ---------------------------------------------------------------- render scale

## Render the whole frame (2D HUD + 3D city) at `render_scale` x the window
## size and let the GPU upscale it to the panel. The Compatibility renderer
## does not implement `scaling_3d_scale`, so this is the one resolution knob
## that reliably cuts fragment work on every backend (desktop and WebGL2).
static func _apply_render_scale() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	var root := tree.root
	if root == null:
		return
	if _applied_viewport != root:
		_applied_viewport = root
		# Keep the project's "expand" aspect behaviour and just swap the
		# content scale mode; CANVAS_ITEMS (the project default) only scales
		# the 2D canvas, so the 3D scene would still render at full res.
		root.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
	if not root.size_changed.is_connected(_on_window_resized):
		root.size_changed.connect(_on_window_resized)
	_on_window_resized()


static func _on_window_resized() -> void:
	var root := _applied_viewport
	if root == null:
		return
	var scale := 1.0 if render_scale_suspended else render_scale
	if scale >= 0.999:
		# Native: hand sizing back to the project's default stretch mode so
		# the HUD and 2D view behave exactly as before.
		root.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
		root.content_scale_factor = 1.0
		root.content_scale_size = Vector2i.ZERO
		return
	var target := Vector2i(
		maxi(320, int(round(float(root.size.x) * scale))),
		maxi(180, int(round(float(root.size.y) * scale))))
	if root.content_scale_mode != Window.CONTENT_SCALE_MODE_VIEWPORT:
		root.content_scale_mode = Window.CONTENT_SCALE_MODE_VIEWPORT
	if root.content_scale_size != target:
		root.content_scale_size = target


## Hold the render scale at native (see render_scale_suspended). The title
## screen turns this on for crisp logo/menu text and turns it off when the game
## starts, so only the in-game frame pays the upscaling cost.
static func set_render_scale_suspended(on: bool) -> void:
	if render_scale_suspended == on:
		return
	render_scale_suspended = on
	_apply_render_scale()



# ---------------------------------------------------------------- detection

## Hardware auto-detection. Deliberately excludes the CLI and the saved choice;
## callers layer those on top (see resolve_preset).
static func _detect_preset() -> int:
	# The Web export is the most constrained target: single-threaded WASM
	# unless the page is cross-origin isolated, plus a browser compositor.
	if OS.has_feature("web"):
		return Preset.LOW
	var gpu := (RenderingServer.get_video_adapter_name() + " "
		+ RenderingServer.get_video_adapter_vendor()).to_lower()
	for probe in ["intel hd graphics", "hd graphics 4", "hd graphics 5",
			"hd graphics 6", "uhd graphics 6", "mali-4", "mali-7", "mali-t",
			"adreno 4", "adreno 5", "adreno 6", "powervr", "swiftshader",
			"llvmpipe", "gallium"]:
		if gpu.contains(probe):
			return Preset.LOW

	var cores := OS.get_processor_count()
	if cores <= 2:
		return Preset.LOW
	if cores <= 4:
		return Preset.MEDIUM

	# Very little physical RAM (Chromebook 2 GB / 4 GB class) also implies a
	# weak GPU; stay cheap.
	var mem := OS.get_memory_info()
	var total_mb := float(mem.get("physical", 0)) / (1024.0 * 1024.0)
	if total_mb > 0.0 and total_mb < 5000.0:
		return Preset.LOW
	if total_mb > 0.0 and total_mb < 9000.0:
		return Preset.MEDIUM
	return Preset.HIGH


static func _arg_value(flag: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == flag and i + 1 < args.size():
			return String(args[i + 1])
	return ""


# ---------------------------------------------------------------- shader LOD

## Push `detail_level` into a heavy procedural material. Only call this for
## materials whose shader declares that uniform (the ground/road/water family).
static func shade(mat: ShaderMaterial) -> void:
	if mat != null:
		mat.set_shader_parameter("detail_level", shader_detail)
