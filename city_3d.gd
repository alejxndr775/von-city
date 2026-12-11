@tool
extends Node3D
## Genuine 3D city visuals for a top-down shooter: real BoxMesh towers
## seen straight from above through a perspective camera (tower faces
## show via natural perspective parallax toward the screen edges, like
## classic top-down shooters), lit by a shadow-casting sun.
## 2D gameplay (player, collisions, HUD) is untouched: one 2D unit maps
## to one 3D unit (x -> x, y -> z) and the Camera3D hovers directly over
## the player, mirroring the Camera2D (position + look-ahead + zoom) every
## frame, so the 3D towers stay aligned with their invisible 2D footprints.
##
## Day-night cycle: time_of_day (0-24h) advances automatically; a full
## day lasts cycle_duration_minutes (default 20). Scrub time_of_day in
## the inspector to preview/override lighting in the editor
## (preview_in_editor) or pause the cycle at runtime (auto_cycle=false).

## Emitted while the staged city build advances: `ratio` runs 0..1 and
## `label` names the pass (Roads, Sidewalks, …). The title screen shows this
## as a progress bar, so the first build is sliced across frames instead of
## freezing the window on one huge frame.
signal build_progress(ratio: float, label: String)
## Emitted once the city geometry is fully built (initial build or a rebuild).
signal build_finished

@export_group("Day-Night Cycle")
## Master switch. Off = classic fixed noon lighting.
@export var day_night_enabled: bool = true:
	set(v):
		day_night_enabled = v
		if is_node_ready():
			_update_day_night()
## Full 24h day length in minutes (20 = ~50s per game-hour).
@export_range(1.0, 120.0, 0.5) var cycle_duration_minutes: float = 20.0:
	set(v):
		cycle_duration_minutes = maxf(0.5, v)
## Current time in hours. Scrub in the editor to preview lighting.
@export_range(0.0, 24.0, 0.1) var time_of_day: float = 12.0:
	set(v):
		time_of_day = clampf(fposmod(v, 24.0), 0.0, 24.0) if v >= 0.0 else 0.0
		if is_node_ready():
			_update_day_night()
	get:
		return time_of_day
## Advance time automatically in the running game.
@export var auto_cycle: bool = true
## Apply time_of_day lighting in the editor viewport (inspector scrub).
@export var preview_in_editor: bool = true
## Also advance time in the editor (for previewing the cycle unattended).
@export var animate_in_editor: bool = false

const CityLayout = preload("res://city.gd")
const ASPHALT_SHADER := preload("res://road_asphalt.gdshader")
const SIDEWALK_SHADER := preload("res://sidewalk.gdshader")
const GRASS_SHADER := preload("res://grass.gdshader")
const SAND_SHADER := preload("res://sand.gdshader")
const WATER_SHADER := preload("res://water.gdshader")
const SHORE_BLEND_SHADER := preload("res://shore_blend.gdshader")
const CROSSWALK_SHADER := preload("res://crosswalk.gdshader")
const TACTILE_SHADER := preload("res://tactile_paving.gdshader")
const VERGE_SHADER := preload("res://sidewalk_verge.gdshader")
const FLOOR_PAVER_SHADER := preload("res://floor_pavers.gdshader")
# Parked cars reuse the traffic car art and paint shader (see
# _build_parked_cars). They are static, so their quads merge into the same
# per-material world-cell batches as the streets instead of spawning an
# ActorMirror3D per car.
const CAR_PAINT_SHADER := preload("res://car_paint.gdshader")
const CAR_BODY_TEX := preload("res://assets/vehicles/car_body.svg")
const CAR_LIGHTS_TEX := preload("res://assets/vehicles/car_lights.svg")
const ParkedCarScript := preload("res://parked_car.gd")
# Same stylized inner rim actors use (see actor_3d.gd); the flat prop
# MultiMeshes carry it as their StandardMaterial3D next_pass.
const PROP_EDGE_SHADER := preload("res://sprite_edge_light.gdshader")
# Palm trunk bark: a world-space noise pass fed with the pt-1a palette.
const PALM_TRUNK_SHADER := preload("res://palm_trunk.gdshader")
# Dev-mode building wall textures: shared UV layout + SVG export (see
# dev_inspect.gd). Buildings with a "texture" folder are built as their own
# textured mesh instead of the batched vertex-colored box.
const BuildingTexture = preload("res://building_texture.gd")
# Stacked prop slices show the same stylized rim as actors, but softer: half the
# opacity keeps the slice stack's many stacked outlines from reading as a
# double-drawn edge while still catching the sun/moon side.
const PROP_EDGE_OPACITY := 0.5

# Horizontal/vertical plan scale of the shipped island (see CityLayout).
const MAP_SCALE := CityLayout.MAP_SCALE

const BASE_Y = 48.0 * MAP_SCALE # top of lot slabs; tower bases sit here
# Global tower height multiplier applied when building meshes: data heights
# stay map-authored, the visual pass makes every tower this many times
# taller (roof slabs / AC units follow BASE_Y + h, so they scale with it).
const BUILDING_HEIGHT_SCALE := 2.5
const SIDE_TOP = 26.0 * MAP_SCALE # top of the raised sidewalk slabs (curb height above the roadway)
const FOV = 50.0 # perspective field of view (degrees)
## Camera near floor when the hover height is near/among tall rooftops. The
## near plane may never exceed the gap to the tallest roof or towers get their
## roofs and upper walls clipped (a textured wall then looks like it floats
## over a missing roof). 100 px keeps that clip to a thin sliver.
const MIN_CAM_NEAR := 100.0 * MAP_SCALE
# Directional shadow window, tracked in _fit_shadow_cascades(); map-scale px.
const SHADOW_RANGE_PAD := 3000.0 * MAP_SCALE # shadow range ends this far past the ground
# Frustum culling vs long shadows. A caster culled just off-screen takes its
# shadow with it, so a tall tower's dawn/dusk shadow would pop out while its
# 40k-px streak should still reach into view. extra_cull_margin expands only
# the cull box (never pixels); the margins below cover the lowest key-light
# elevation (4 deg day, 12 deg night): shadow length ~= height / tan(elev),
# ~14.3x height at dawn. Towers use the live _max_roof_top (see
# _tower_cull_margin); props/parked/street casters use fixed conservative caps.
const SHADOW_CULL_FACTOR := 14.5
const TOWER_SHADOW_PAD := 3000.0 * MAP_SCALE
const PROP_SHADOW_MARGIN := 15000.0 * MAP_SCALE
const PARKED_SHADOW_MARGIN := 3000.0 * MAP_SCALE
const STREET_SHADOW_MARGIN := 4000.0 * MAP_SCALE
# Extreme-tier contact softening (see _refresh_shadow_softness): the
# Compatibility renderer has no per-texel contact-hardening (PCSS) mode —
# `shadow_blur` is one uniform PCF radius — so Extreme fakes the real-world
# read (crisp contact, soft far penumbra) by scaling that single radius with
# the key-light elevation. High sun = short shadows = NEAR blur; low
# sun/moon = long shadows = FAR blur. Other tiers keep the engine default.
const SHADOW_BLUR_OFF := 1.0 # HIGH and below: engine default, no scaling
const SHADOW_BLUR_NEAR := 1.5 # Extreme, high sun/moon (short shadows)
const SHADOW_BLUR_FAR := 3.0 # Extreme, low sun/moon (long shadows)

# Junction-aware road marking masks (see _ribbon / road_asphalt.gdshader).
# Outer edge paint lives EDGE_INSET px inside the authored road half-width
# (must match the shader's edge_inset); the real asphalt edge is another
# ROAD_SHOULDER farther out, so the paint-to-curb band is their sum. Masks
# are evaluated at the paint-line positions so the white lines stop exactly
# at crossing asphalt instead of running through the junction. FADEs give a
# soft transverse cut so the line ends do not alias.
const EDGE_INSET := 60.0 * MAP_SCALE
const EDGE_MASK_FADE := 170.0 * MAP_SCALE
const CENTER_MASK_FADE := 170.0 * MAP_SCALE
# Fine resample step for the fallback ribbon path and the mask-end cuts.
# The shared City.get_road_frame() polylines supply the actual ribbon samples
# (at their 60px step), so this stays small and does
# not multiply the frame's geometry.
const ROAD_SAMPLE_STEP := 60.0 * MAP_SCALE
# Staged build: the first city build takes seconds (road ribbons, fillets,
# sidewalks and medians dominate), and doing it in one frame froze the title
# screen with a blank sky. Builders call _build_pump() at natural loop
# boundaries; once this much work has run in the current frame the coroutine
# yields so the progress bar keeps animating.
const BUILD_FRAME_BUDGET_MS := 16

# Palm prop stacking (port of ObjectEditor.sprite3 `render`): one flat quad
# per myData slice, bottom->top. Scratch stamps each slice bigger than the
# last (base size 90 + modelScale*6000 per slice, modelScale=0.0009) with a
# parallax offset; with a real perspective camera the same read comes from
# stacking the quads vertically, so no manual offset is needed.
#
# SVG import note: every prop svg is imported with svg/scale=4.0 (see
# *.svg.import), so Texture2D.get_size() returns 4x the native svg px.
# Quad sizes must divide that out (SVG_TEX_SCALE) before applying the
# logical Scratch scale, otherwise palms render ~8.9x too broad
# (4x import x 2/0.9 base) and the non-stacked stop sign 4x too broad.
const SVG_TEX_SCALE := 4.0 # must match svg/scale in the prop *.svg.import files
const PROP_BASE_Y = BASE_Y + 16.0 # plaza disc top; palms ring the plaza
const PROP_SLICE_H := 48 # 26.0 * 1.25; palms stand 0.25x taller
const PROP_BASE_SCALE := 0.9 # Scratch base size 90 (% -> x0.9 of native svg px)
const PROP_GROW := 0.054 # 0.0009 * 6000 / 100 per slice
const PROP_SWAY_SLICES := ["pt-4", "pt-5"] # frond slices the wind moves
# Spatial batching cell for props. Every prop slice stack used to land in one
# island-wide MultiMesh with a hand-set AABB spanning the whole world, so the
# 5085 props (and their shadow casters) were submitted every frame no matter
# where the camera was. Bucketing by world cell gives each batch a tight AABB,
# which lets the engine frustum-cull it in both the colour and shadow passes.
# 12k px keeps the node count in the hundreds while a normal gameplay view
# (~2.3k x 1.3k px) still only touches one or two cells.
const PROP_CELL := 12288.0 * MAP_SCALE
const PROP_AABB_MARGIN := 700.0 * MAP_SCALE # covers the widest slice quad + sway
# Palm trunks are real low-poly cylinders instead of the pt-1 / pt-1a slice
# quads. Those SVGs are just round cross-section stamps, and a stack of flat
# quads read as pancakes as soon as the debug orbit camera tilted off the
# straight-down gameplay view. One six-sided, flat-shaded cylinder spans a
# contiguous run of trunk slices (the fronds still start on its top rim), so
# the silhouette holds at any camera angle. The radii average the two stamp
# widths (52-58 px across) and taper slightly toward the crown like the art.
const PROP_TRUNK_SLICES := ["pt-1", "pt-1a"]
const TRUNK_SEGMENTS := 6
const TRUNK_BOTTOM_RADIUS := 28.0
const TRUNK_TOP_RADIUS := 24.0
# Fallback only: the real bark palette is sampled from the pt-1a slice at
# build time (_wood_palette), then scattered as noise by palm_trunk.gdshader.
const TRUNK_COLOR := Color(0.36, 0.25, 0.18)
# Noise cell size in world px. The base octave is this size, the fine octave
# ~2.2x smaller, close to the spot scale of the authored slice.
const TRUNK_NOISE_CELL := 10.0
# Trunks reach the grass (GRASS_TOP = 0), sunk a hair so the bottom cap leaves
# no seam. The old flat slice stack floated at PROP_BASE_Y (the legacy plaza
# disc top); that was invisible top-down but would read as a hovering trunk now
# that it is real geometry the debug orbit camera can look at from the side.
const TRUNK_BASE_Y := -2.0
# The first crown slice (pt-2) is a flat quad exactly level with the trunk top;
# drop the cylinder cap this much so the coplanar polygons cannot z-fight.
const TRUNK_TOP_INSET := 2.0
# Streetlight shaft. The sl-1 slices are round cross-section stamps (40 px
# circle art) exactly like the palm trunk stamps, so the pole is a real
# low-poly tapered prism standing on a rectangular base plate instead of a
# stack of flat discs. The cobra head art (sl-3, which already includes the
# arm; custom stacks may still layer sl-2 arm stamps) deliberately stays
# as the flat prop art on top: the head is authored as a horizontal sprite and
# reads correctly from the top-down gameplay camera. One shared unit mesh is
# Y-scaled per lamp, so the base plate's fraction of the mesh is baked against
# the standard stack height (44 px base on a 746 px pole).
const STREET_POLE_SEGMENTS := 6
const STREET_POLE_RADIUS_BOTTOM := 22.0
const STREET_POLE_RADIUS_TOP := 15.0
const STREET_BASE_HALF := 30.0 # rectangular plinth is 60 x 60 world px
const STREET_BASE_H := 44.0
# Sunk below the grass cap so the plinth never floats over a raised sidewalk
# (the pole body below the sidewalk surface is hidden inside the slab).
const STREET_BASE_BOTTOM := -2.0
# Pole continues this far above the topmost arm slice so the flat head never
# hangs unattached above the shaft.
const STREET_POLE_TOP_LAP := 8.0
const STREET_POLE_REF_H := 746.0 # shipped 15-slice stack (14 sl-1 + sl-3), base bottom to head
const STREET_STEEL := Color(0.227, 0.251, 0.282) # the sl-1 art's #3a4048
# Utility pole: the up-1 slices are round cross-section stamps like sl-1, so a
# contiguous run becomes one real low-poly wooden post (no plinth: a timber
# pole is planted straight in the ground) while the up-2 crossarm art stays a
# flat slice on top, carrying the insulators and transformer can. The post is
# taller and a little thicker than the streetlight shaft, and its wood grain
# comes from palm_trunk.gdshader with a palette sampled from up-1 (see
# _wood_palette), so the pole reads as weathered timber rather than steel.
const UTILITY_SHAFT_KEY := "up-1"
const UTILITY_POLE_SEGMENTS := 8
const UTILITY_POLE_RADIUS_BOTTOM := 26.0
const UTILITY_POLE_RADIUS_TOP := 21.0
const UTILITY_BASE_BOTTOM := -2.0
# Shaft continues this far above the crossarm slice so the flat bar never
# hovers over an open post top.
const UTILITY_POLE_TOP_LAP := 12.0
const UTILITY_WOOD := Color(0.42, 0.31, 0.20)
# Wider than the bark cell: sawn utility poles show long grain, not spotted bark.
const UTILITY_NOISE_CELL := 16.0
# Fallen pose (same treatment as the streetlight): pole topples flat and the
# crossarm drops face-up at its tip.
const UTILITY_FALL_TIME := 0.6
const UTILITY_FALLEN_POLE_Y := SIDE_TOP + UTILITY_POLE_RADIUS_BOTTOM
const UTILITY_FALLEN_HEAD_Y := SIDE_TOP + 2.0
# Crossarm. The up-2 slice now selects a real low-poly assembly instead of a
# flat sprite: a thin alpha-scissored bar loses its pixels to the scissor at
# gameplay zoom (its shadow still cast, the plank itself vanished), and a real
# beam reads from the orbit camera too. Dimensions are authored at the up-2
# stamp's native scale and the instance multiplies them by the stack's usual
# growth factor (PROP_BASE_SCALE + slice * PROP_GROW).
const UTILITY_ARM_LEN := 184.0
const UTILITY_ARM_H := 12.0
const UTILITY_ARM_D := 10.0
const UTILITY_ARM_INSULATOR_X := [-72.0, -28.0, 28.0, 72.0]
const UTILITY_ARM_INSULATOR_R := 6.5
const UTILITY_ARM_INSULATOR_H := 16.0
const UTILITY_ARM_CAN_X := 28.0
const UTILITY_ARM_CAN_R := 16.0
const UTILITY_ARM_CAN_H := 44.0
const UTILITY_ARM_H_SEGMENTS := 6
const UTILITY_ARM_WOOD_TOP := Color(0.49, 0.38, 0.26)
const UTILITY_ARM_WOOD_SIDE := Color(0.36, 0.26, 0.17)
const UTILITY_ARM_WOOD_BOTTOM := Color(0.27, 0.20, 0.13)
const UTILITY_ARM_GLASS_SIDE := Color(0.29, 0.33, 0.31)
const UTILITY_ARM_GLASS_TOP := Color(0.49, 0.54, 0.51)
const UTILITY_ARM_GLASS_BOTTOM := Color(0.20, 0.23, 0.22)
const UTILITY_ARM_CAN_SIDE := Color(0.38, 0.42, 0.41)
const UTILITY_ARM_CAN_TOP := Color(0.54, 0.58, 0.57)
const UTILITY_ARM_CAN_BOTTOM := Color(0.24, 0.27, 0.26)
# Overhead conductors. Every standing utility pole strings three wires across
# to its closest neighbouring pole: one per phase, seated on three of the
# crossarm's four insulators (local X on the up-2 bar, before the stack's
# growth scale). The span is a shallow catenary ribbon so it reads as a
# sagging line from the straight-down camera. A real ~39 m span sags about a
# metre, which is 3% of the span here, capped so a stray long cross-block span
# does not dip into the street. Wires are unshaded so the thin ribbon keeps a
# stable colour instead of vanishing into the night asphalt.
const UTILITY_WIRE_INSET := [-72.0, -28.0, 28.0]
const UTILITY_WIRE_SAG_FRAC := 0.03
const UTILITY_WIRE_SAG_MAX := 180.0
const UTILITY_WIRE_WIDTH := 5.0
const UTILITY_WIRE_SEGMENTS := 8
const UTILITY_WIRE_COLOR := Color(0.09, 0.10, 0.11)
# Isolated pairs (rural spur vs far village, lone survivor after prop edits)
# must not string kilometre spans across blocks/water: skip pairs past this.
const UTILITY_WIRE_MAX_SPAN := 8000.0 * MAP_SCALE
# Fallen lamp pose (see car.gd _try_knock_prop / city.gd knock_prop_over).
# A fast car retires the prop's 2D footprint and City3D swaps that one lamp's
# batched standing instances for this one-shot node: the pole topples onto the
# sidewalk/road while the cobra head drops flat at its tip. POLE_Y keeps the
# lying shaft's centre a radius above the raised slab so it does not sink.
const STREET_FALL_TIME := 0.55 # seconds from standing to flat
const STREET_FALLEN_POLE_Y := SIDE_TOP + STREET_POLE_RADIUS_BOTTOM
const STREET_FALLEN_HEAD_Y := SIDE_TOP + 2.0
# Lamp slices (st-*) use near-white #aaaaaa fills; under the bright sun +
# ambient that blows out to pure white on upward-facing quads while the dark
# palm browns stay balanced. Tint lamp quads down so the gray reads as gray.
const LAMP_TINT := Color(0.55, 0.55, 0.55)
# Procedural palm-frond breeze. The sway rewrites MultiMesh instance
# transforms, so it is the one per-frame city cost that scales with the prop
# count (thousands of fronds island-wide). Keep it bounded: run at 12 Hz (the
# breeze itself is 0.5 Hz) and only touch fronds inside the camera's visible
# radius, found through a bucket grid instead of scanning every frond.
const SWAY_UPDATE_HZ := 12.0
const SWAY_BUCKET := 4000.0 * MAP_SCALE # world-px bucket edge in the sway index grid
const SWAY_MIN_RADIUS := 6000.0 * MAP_SCALE # always refresh fronds this close...
const SWAY_MAX_RADIUS := 36000.0 * MAP_SCALE # ...and cap the map-editor zoom-out case
# Day/night lighting is throttled to one in-game minute (1/1440 of a cycle).
# The 20-minute default cycle moves the sun ~0.17 degrees per step, far below
# what the rim/shadows can show, and it collapses the per-frame sky + actor rim
# + prop rim uniform pushes to ~1 Hz.
const LIGHT_APPLY_STEP := 24.0 / 1440.0
# Active rim emitters (headlights/street lamps) only change when the traffic or
# streetlight budget re-seats, so rebuild the shared list on that cadence
# instead of walking the group and allocating an Array every rendered frame.
const RIM_LIGHT_REFRESH := 0.25
# Streetlight glow. The modern cobra-head streetlight (id="streetlight") is
# a genuine light source after dark: the sl-3 lens (#ffd9a0 bulb, tinted by
# STREET_LIGHT_LENS_TINT) is the emitter, and EVERY lamp whose prop sits inside
# the player's render distance gets a real OmniLight3D lighting the
# road/sidewalk below it. Props render as batched MultiMeshes with no per-lamp
# nodes, so the lamp head positions are collected during _build_props and the
# pool is re-seated onto all in-range heads. QualitySettings.street_lights is
# only a ceiling for pathological zoom levels (the map editor can pull out far
# enough to put hundreds of lamps in view), not a normal-play budget.
# Calibrated against car.gd's headlight rig (HL_SPOT_ENERGY 400 at 3600
# range): a streetlight pool is a little softer than a car's low beam.
# Brightened four times by +20% (1600 -> 1920 -> 2304 -> 2764.8 -> 3317.76) to
# lift the emitted pool.
const STREET_LIGHT_ENERGY := 3317.76
# Widened once by +20% (2600 -> 3120) alongside the energy bump.
const STREET_LIGHT_RANGE := 3120.0
const STREET_LIGHT_ATTENUATION := 1.35
# Deep orange sodium/LED-warm pool. The old (1.0, 0.82, 0.54) cream read too
# pale against the night palette; this keeps the same lamp hue but drops the
# green/blue so the asphalt picks up a deeper amber.
const STREET_LIGHT_COLOR := Color(1.0, 0.63, 0.26)
# The sl-3 bulb albedo (#ffd9a0 = 1.0, 0.851, 0.627) is multiplied by this so
# the visible head glows the same deeper orange as the pool below it instead
# of a pale cream bulb over orange pavement.
const STREET_LIGHT_LENS_TINT := Color(1.0, 0.74, 0.41)
# The light sits just under the horizontal sl-3 lens quad so the visible
# head reads as the source instead of a glowing plane in the way.
const STREET_LIGHT_HEAD_DROP := 8.0
# sl-3 native svg: head centre x=30, pole centre x=110.23 (220.46 wide canvas).
# Matches _prop_flat_xform()'s local +X -> 2D (cos yaw, -sin yaw) mapping.
const STREET_LIGHT_ARM_SVG := 80.23
# Lamps are selected out to the render distance PLUS their own omni range: one
# lamp paints STREET_LIGHT_RANGE world px, so a head that is still off screen can
# wash the edge of the view with its pool. Selecting only the heads inside the
# render distance let those pools fade in on screen. The pad covers one selection
# interval at the fastest view motion (a full mouse-aim camera pan or drive speed,
# DRIVE_MAX_FWD 5130 * STREET_LIGHT_UPDATE) plus the 500 px render-distance
# margin, so a newly seated lamp is always still off screen when it turns on. The
# fallback radius only covers a frame with no player (editor preview).
const STREET_LIGHT_SELECT_PAD := 2600.0
const STREET_LIGHT_FALLBACK_DIST := 12000.0 * MAP_SCALE
const STREET_LIGHT_UPDATE := 0.25 # seconds between budget re-seats
const STREET_LIGHT_FADE := 4.0 # energy fade (fraction per second)
# Same dusk band as car.gd's headlights: off by day, full in deep night.
const STREET_LIGHT_FADE_LO := 0.15 # daylight below this = full lamps
const STREET_LIGHT_FADE_HI := 0.32 # daylight above this = lamps off
# +20% four times (1.2 -> 1.44 -> 1.728 -> 2.0736 -> 2.48832) so the sl-3 bulb
# keeps matching the pool.
const STREET_LIGHT_LENS_EMISSION := 2.48832
# Lens-only emission mask: sl-3 albedo pixels dimmer than this stay dark, so
# the steel arm/pole disc does not glow along with the warm bulb.
const STREET_LIGHT_LENS_LUMA := 0.6
# Decorative ground foliage. These are not gameplay props (no 2D footprint,
# no map JSON entry): the prop pass scatters them deterministically around
# palms, lamps and utility poles so every grassy verge, park and woodland
# gets an understory. The art stays in the palm frond palette and rides the
# same lit/flat/batched quad pipeline as the palm slices, so it matches the
# trees at any camera height and costs a handful of extra MultiMeshes.
const FOLIAGE_TEX := {
	"fern": preload("res://assets/objects/foliage_fern.svg"),
	"shrub": preload("res://assets/objects/foliage_shrub.svg"),
	"grass": preload("res://assets/objects/foliage_grass.svg"),
}
const FOLIAGE_KINDS := ["fern", "shrub", "grass", "grass", "grass"]
const FOLIAGE_Y := 2.0 * MAP_SCALE # just above the grass cap, below the curbs
const FOLIAGE_RADIUS_MIN := 95.0 * MAP_SCALE
const FOLIAGE_RADIUS_MAX := 620.0 * MAP_SCALE
const FOLIAGE_LAMP_RADIUS_MIN := 110.0 * MAP_SCALE
const FOLIAGE_LAMP_RADIUS_MAX := 430.0 * MAP_SCALE
const FOLIAGE_SCALE_MIN := 1.1
const FOLIAGE_SCALE_MAX := 2.0
# Coarse grid for the foliage building/floor containment tests.
const FOLIAGE_BUILD_CELL := 4096.0 * MAP_SCALE
const PALM_TEX := {
	"pt-1": preload("res://assets/objects/pt-1.svg"),
	"pt-1a": preload("res://assets/objects/pt-1a.svg"),
	"pt-2": preload("res://assets/objects/pt-2.svg"),
	"pt-3": preload("res://assets/objects/pt-3.svg"),
	"pt-4": preload("res://assets/objects/pt-4.svg"),
	"pt-5": preload("res://assets/objects/pt-5.svg"),
	"st-1": preload("res://assets/objects/st-1.svg"),
	"st-2": preload("res://assets/objects/st-2.svg"),
	"st-3": preload("res://assets/objects/st-3.svg"),
	"sl-1": preload("res://assets/objects/sl-1.svg"),
	"sl-2": preload("res://assets/objects/sl-2.svg"),
	"sl-3": preload("res://assets/objects/sl-3.svg"),
	"up-1": preload("res://assets/objects/up-1.svg"),
	"up-2": preload("res://assets/objects/up-2.svg"),
}
# Stop sign: one vertical plane per face (pole is baked into the svgs).
# Kept at project root (res://stopFront.svg / res://stopBack.svg).
const STOP_TEX := {
	"stopFront": preload("res://stopFront.svg"),
	"stopBack": preload("res://stopBack.svg"),
}
const STOP_SCALE := 4.0 # logical scale on NATIVE svg px: 53x113px svg -> ~212x453px sign, reads next to palms. Applied after dividing out SVG_TEX_SCALE.
const STOP_FACE_GAP := 3.0 # front/back quads offset so they never Z-fight
# Extra MUTCD panel signs: front art + shape-matched gray back per type.
# Front/back svgs (*Front.svg/*Back.svg, pole baked, same 53x113 canvas as
# the stop sign) via rebuild_signs_tmp.py from Wikimedia Commons PD-MUTCD
# files (FHWA, public domain). Backs are gray silhouettes of the same face
# (flat <g> transform - Godot's importer does not render nested <svg>).
const YIELD_TEX := {
	"yieldFront": preload("res://yieldFront.svg"),
	"yieldBack": preload("res://yieldBack.svg"),
}
const SPEED25_TEX := {
	"speed25Front": preload("res://speed25Front.svg"),
	"speed25Back": preload("res://speed25Back.svg"),
}
const SPEED35_TEX := {
	"speed35Front": preload("res://speed35Front.svg"),
	"speed35Back": preload("res://speed35Back.svg"),
}
const ONEWAY_TEX := {
	"onewayFront": preload("res://onewayFront.svg"),
	"onewayBack": preload("res://onewayBack.svg"),
}
const DONOTENTER_TEX := {
	"donotenterFront": preload("res://donotenterFront.svg"),
	"donotenterBack": preload("res://donotenterBack.svg"),
}
const KEEPRIGHT_TEX := {
	"keeprightFront": preload("res://keeprightFront.svg"),
	"keeprightBack": preload("res://keeprightBack.svg"),
}
# Panel-sign registry: every vertical-plane prop id. The _build_props
# dispatch and _build_sign_batched read this so new signs need no new
# branches - just a PROP_TYPES entry in city.gd plus a row here.
const PANEL_SIGNS := {
	"stopsign": STOP_TEX,
	"yieldsign": YIELD_TEX,
	"speed25": SPEED25_TEX,
	"speed35": SPEED35_TEX,
	"onewaysign": ONEWAY_TEX,
	"donotenter": DONOTENTER_TEX,
	"keepright": KEEPRIGHT_TEX,
}
# NOTE: Godot's svg importer drops <text> elements, so the STOP lettering
# is baked into stopFront.svg as vector paths (Highway Gothic Condensed
# outlines generated from HWYGCOND.TTF at the artist's layout) instead of
# relying on a Label3D (default 12px outline + 500px layout box offset).
# Signs stand on the grass (top y=0), not on the old plaza disc: PROP_BASE_Y
# floats 64px up, which reads as hovering once a thin panel + detached
# shadow are involved. 1px lift avoids a coplanar bottom edge with the grass.
const SIGN_BASE_Y := 1.0
# Fallen panel sign (see car.gd _try_knock_prop): the same face art is laid
# flat at the sign's base, with the pole baked into the svg pointing along the
# fall line. The rest height is resolved from the surface under the sign
# (_panel_sign_rest_y), because generated roadside signs stand on the raised
# sidewalk (not the grass) and a fixed y buried the fallen panel in the slab.
const SIGN_FALL_TIME := 0.45
const SIGN_FALLEN_LIFT := 1.0

# Island ground (grass shape from res://assets/island_shape.svg via
# IslandShape, baked then x8 by its MAP_SCALE): grass cap at y=0, sand beach ring slightly
# below, ocean plane beneath, plus a blend band straddling the grass
# edge that cross-fades grass<->sand. The beach is a true miter-clamped
# offset of the grass edge (CityLayout.beach_polygon), so sharp corners
# get clean bevels instead of scaled spikes. 2D gameplay
# (city.gd clamp_to_island) uses the same polygons so the walkable
# area matches the visuals 1:1.
const WATER_TOP := -46.0 * MAP_SCALE
const WATER_BOTTOM := -62.0 * MAP_SCALE
const BEACH_TOP := -10.0 * MAP_SCALE
const GRASS_TOP := 0.0
const ISLAND_BOTTOM := -70.0 * MAP_SCALE
# Shoreline blend band: closed ribbon centered on the grass edge that
# cross-fades grass<->sand (see _shore_band + shore_blend.gdshader).
const SHORE_BLEND_WIDTH := 7200.0 * MAP_SCALE # matches the scaled beach ring
const SHORE_BLEND_Y := GRASS_TOP + 6.0 * MAP_SCALE
const SAND_COLOR := Color(0.76, 0.70, 0.50)
const WATER_COLOR := Color(0.11, 0.30, 0.55)

# Roadside furniture (Google-Maps-style derived layers).
# The roadway is flush with the ground: asphalt sits just above the grass
# cap (a 2px lift keeps the huge ground plane from Z-fighting the ribbons)
# and block floor slabs sit level with the street. Sidewalks are the raised
# layer, curb-topped above both the roadway and the floor slabs.
const ROAD_Y_BASE := 2.0 * MAP_SCALE # asphalt top: GRASS_TOP + lift, flush with the ground
const SIDEWALK_Y := SIDE_TOP # raised curb top, above the asphalt
# Curb skirts (vertical drops from the layer tops) still read as the
# elevation step. The sidewalk exposes a tall curb face down to the
# roadway; the road's own skirt now sinks below the grass and is hidden
# there, but the fixed drop is kept so bridge decks still show a deck edge.
# Drops are fixed so the tops stay inside the ground stack budget below the
# actor quads.
const ROAD_CURB_DROP := 30.0 * MAP_SCALE
const SIDEWALK_CURB_DROP := 28.0 * MAP_SCALE
const ROAD_CURB_COLOR := Color(0.13, 0.13, 0.14)
const SIDEWALK_CURB_COLOR := Color(0.42, 0.42, 0.40)

# Freeform surface Y stack (docs/specs/PHASE_1.md). Pavement sits above the
# whole grade road stack and below manual paint/crosswalks; islands sit just
# above the generated sidewalk top. Pavement constants follow ROAD_STACK_BUDGET.
const ISLAND_Y_BASE := SIDEWALK_Y + 2.0 * MAP_SCALE
const ISLAND_Y_STEP := 0.3 * MAP_SCALE
const ISLAND_STACK_MAX := 2.4 * MAP_SCALE
const ISLAND_CURB_RUN := CityLayout.ISLAND_SLOPE_RUN
const BRICK_DEFAULT_COLOR := Color(0.64, 0.29, 0.25)
const GRAVEL_DEFAULT_COLOR := Color(0.46, 0.42, 0.35)
# Inset curb line on the raised sidewalk: a thin darker band parallel to the
# road-facing (curb) edge, offset into the concrete, so the curb reads from
# the top-down camera instead of the slab blending straight into the asphalt.
# It uses the sidewalk shader (darker pour in _curb_line_mat) so it carries
# the same transverse section joints/cracks as the slab. Rounded corner
# bulbs continue the same offset as an arc (see _sidewalk_arc_line) and the
# strips' bands bridge the quantised row trim.
const CURB_LINE_INSET := 30.0 * MAP_SCALE # depth from the curb edge into the slab
const CURB_LINE_W := 8.0 * MAP_SCALE # line width
const CURB_LINE_LIFT := 1.2 * MAP_SCALE # above the slab top (below tactile pads)
const CURB_LINE_COLOR := Color(0.36, 0.36, 0.35) # sRGB target of the darker curb-line pour
# Worn dirt verge hugging the OUTER (grass-side) edge of each raised
# sidewalk: a wide EXTREME-only band (packed dirt lip breaking into patchy
# bare-soil islands, thin yellowed grass and scattered leaf litter, melting
# into the lawn with a noisy cutout edge) so the slab reads as sitting in
# worn dirt instead of floating on the lawn. Same row-gap rules as the slab,
# so it stops at junction mouths and corner bites like the concrete itself.
# Skipped below EXTREME (no geometry emitted there) and for grade-separated
# (bridge) sidewalks, where there is no grass beside the slab.
const DIRT_OUTLINE_W := 130.0 * MAP_SCALE # verge width on the grass
const DIRT_OUTLINE_TUCK := 6.0 * MAP_SCALE # tucks under the slab edge to hide the seam
const DIRT_OUTLINE_JITTER := 22.0 * MAP_SCALE # per-row organic wobble of the outer edge
const DIRT_OUTLINE_Y := 2.0 * MAP_SCALE # sits on the grass, under floors and asphalt
const DIRT_OUTLINE_TONE := Color(0.42, 0.35, 0.27) # per-row tone variation (vertex colour)
const DIRT_OUTLINE_FRINGE := Color(0.30, 0.38, 0.20) # legacy fringe (kept for the key)
# Negative gap tucks the slab edge just under the asphalt lip so the two
# meshes overlap with no seam. The sidewalk is the HIGHER layer now, so the
# tuck must stay small: a deep overlap would paint concrete over the outer
# road edge line (see EDGE_INSET).
const SIDEWALK_GAP := CityLayout.SIDEWALK_GAP # small curb overlap at the asphalt edge
# Extra asphalt shoulder outside each road's authored width, per side (see
# CityLayout.ROAD_SHOULDER_W). The ribbon grows outward by this much, the
# curb and sidewalk move with it, and the shader keeps the painted lane
# geometry on the authored width, so the visible paint-to-curb distance is
# EDGE_INSET + ROAD_SHOULDER (60 + 60 = 120px at 1x).
const ROAD_SHOULDER := CityLayout.ROAD_SHOULDER_W
# Parked-car quads sit at the same height the actor mirror uses for traffic
# cars (car.gd base_y 70), with the untinted lamp/glass layer 2.5px above so
# it never z-fights the painted body. The car art keeps its authored size.
const PARKED_CAR_Y := 70.0 * MAP_SCALE
const PARKED_CAR_LIGHT_Y := PARKED_CAR_Y + 2.5 * MAP_SCALE
const PARKED_CAR_TARGET_LENGTH := 593.75
# Sidewalks were ~20% too narrow vs. spec, so widths scale by 1/0.8.
const SIDEWALK_WIDEN := CityLayout.SIDEWALK_WIDEN
const SIDEWALK_COLOR := Color(0.62, 0.62, 0.60) # legacy flat tint (shader now)
# Placeable concrete floor slabs (block sidewalks): joint-free poured
# concrete (same shader as sidewalks with joints off) with rounded
# corners and a curb skirt. Walkable: no collider, player passes over.
# Slabs sit level with the street (just above the asphalt so a slab laid
# over a road edge never Z-fights it) and below the raised sidewalks;
# per-slab epsilon avoids z-fighting between stacked slabs.
const FLOOR_Y_BASE := ROAD_Y_BASE + 1.0 * MAP_SCALE
const FLOOR_Y_STEP := 0.3 * MAP_SCALE
const FLOOR_STACK_BUDGET := 4.8 * MAP_SCALE
const FLOOR_CURB_DROP := 28.0 * MAP_SCALE
const FLOOR_CORNER_SEGS := 6 # arc steps per rounded corner
# Smallest visible corner radius for block slabs, in world px. Authored
# radii below this (many blocks ship 60) read as a hard 90-degree point at
# the orbit camera; real block paving turns a wider corner.
const FLOOR_CORNER_VISUAL_MIN := 160.0 * MAP_SCALE
# Avenue medians build as slightly raised islands: a grass crown outlined
# by a flat concrete rim, with a sloped concrete skirt falling to the
# asphalt. Island top sits MEDIAN_Y_OFF above the topmost road asphalt.
const MEDIAN_Y_OFF := 30.0 * MAP_SCALE
# Concrete outline border each side of the grass crown.
const MEDIAN_RIM_W := 25.0 * MAP_SCALE
# Median run gapping (setback/margin/parallel threshold) lives in city.gd
# alongside the collision pass: CityLayout.get_median_runs() owns the split.
# Rounded intersection corners (real-road curb radii): road legs stay
# perfectly straight and constant-width through the junction; only the
# outer corner where two road edges meet is rounded with a curb radius,
# like the reference (straight legs, radiused outer corners, sharp
# crossing interior). Corner radius is clamped per corner from the two
# nominal half-widths (min*0.9) into [CORNER_RADIUS_MIN, CORNER_RADIUS_MAX].
const CORNER_RADIUS_MIN := 450.0 * MAP_SCALE
const CORNER_RADIUS_MAX := 1350.0 * MAP_SCALE
# Corner fillets never extend deeper than this fraction of the smaller
# mouth half-width past the tip into the grass quadrant, so acute
# (oblique-crossing) corners stay compact instead of blobbing outward.
const CORNER_BITE_FRAC := 0.6
# Hidden asphalt overlap under the fillet's two straight legs. The legs and
# the host ribbon edges are derived through different sampling paths; a
# subpixel mismatch lets the ground show as a hairline along the seam, so a
# short strip is paved into each ribbon (same asphalt, invisible).
const CORNER_SEAM_OVERLAP := 26.0
# Corner concrete pours beyond the corner square along each existing strip
# by this much: the per-row sidewalk trim is quantized to the 60px sample
# step, so a dropped row can leave a hairline just outside the square. The
# extension stays inside the other strip's band, never over grass.
const CORNER_PATCH_MARGIN := 90.0
# Station tolerance (px) for deciding whether a junction sits at a road's
# end (terminating road: one outward arm) or mid-path (through road: two
# arms). Deliberately SMALL (one sample spacing + slack): the closest
# point's arclength is compared against the true path ends. A large
# tolerance (e.g. junction half-width) misclassifies short block segments
# — a mid-segment junction reads as "near an end" and emits a single arm
# pointing INTO the junction, building patches inside the crossing while
# the real outer corners stay sharp.
const CORNER_END_TOL := 200.0
# A junction's own arms lie exactly on the sampled centerline (the disc is a
# segment crossing), so an arm farther than this from the *authored* centerline
# is a neighbouring road that merely passes close. Keeping this tight stops a
# wide parallel/nearby road from being used as a corner leg; the render path's
# cleaned `cpath` can be a chord off the original samples, so the loose
# `_junction_arms` broadphase still uses that, but participation is proven on
# these raw points.
const CORNER_ARM_CENTERLINE_TOL := 25.0 * MAP_SCALE
# Horizontal run of the sloped concrete skirt around the island (shared
# with city.gd so stop bars and center paint clear the same footprint).
const MEDIAN_SLOPE_RUN := CityLayout.MEDIAN_SLOPE_RUN
# Center band cleared of paint and tire wear on divider == "median" roads:
# island top plus its sloped skirt. Passed to road_asphalt.gdshader so the
# center line and center-lane wheel tracks stay gone even where the raised
# island gaps at junctions and crossings.
const MEDIAN_PAINT_HALF := CityLayout.MEDIAN_CLEAR_HALF
# Per-road Y steps stay well below the actor quads (ActorMirror3D base_y
# 70 + z*2.5). The authored 2px step keeps the whole road stack under the
# raised sidewalk and the actors (2px, comfortably above the depth-buffer
# precision at the camera distance). Even ~15 roads stay under the player.
const ROAD_Y_STEP := 2.0 * MAP_SCALE
const SIDEWALK_Y_STEP := 1.0 * MAP_SCALE
const CROSSWALK_LIFT := 4.0 * MAP_SCALE # above the topmost road ribbon
# Grade separation: one Y band per OSM layer. Step clears the tallest
# curb skirt below (scaled road + sidewalk drops) plus the per-road stack,
# so a bridge deck never pierces the grade asphalt beneath it. Layer -5..5
# maps to bands; grade (0) stays at the legacy heights so hand-made maps
# (all layer 0) render byte-identical Y.
const LAYER_Y_STEP := 90.0 * MAP_SCALE
# Real imports carry ~2300 roads: the legacy per-road lift (budget/count)
# collapses to ~0.003px and stacked ribbons z-fight. Quantize to
# SUBLEVELS bands cycling by road index: overlaps almost always land on
# different sublevels (>=0.5px apart, resolvable with the tightened clip
# planes below) while the whole stack stays inside ROAD_STACK_BUDGET.
const ROAD_SUBLEVELS := 16
# Ground stack budget: road base + stack must stay below the lowest actor
# quad so paint never covers the player. All of these values scale with
# MAP_SCALE; the raised sidewalk sits above the road/crosswalk stack, and
# median islands poke above the zebras so crossing stripes run up to the
# island edge instead of painting over the grass.
const ROAD_STACK_BUDGET := 8.0 * MAP_SCALE
# Pavement sits above the whole grade road stack (2 + 8 + 0.6 ~= 10.6) and
# below crosswalks (~13.5); per-object steps are clamped well below actors.
const PAVEMENT_Y_BASE := ROAD_Y_BASE + ROAD_STACK_BUDGET + 0.6 * MAP_SCALE
const PAVEMENT_Y_STEP := 0.08 * MAP_SCALE
const PAVEMENT_STACK_MAX := 0.8 * MAP_SCALE
const CROSSWALK_COLOR := Color(0.78, 0.78, 0.76)
# Zebra bar width across the road. The bar count adapts to the road width
# in _zebra, then ZEBRA_MIN_BARS/ZEBRA_MAX_BARS keep the crossing to a few
# broad bars instead of a dense comb.
const CROSSWALK_BAR := 240.0 * MAP_SCALE
const CROSSWALK_GAP := 140.0 * MAP_SCALE # gap between bars
# Every crossing paints 3 broad bars on an ordinary street and 4 on the
# widest avenues; the pitch spreads them evenly across the full roadway.
const ZEBRA_MIN_BARS := 3
const ZEBRA_MAX_BARS := 4
# Crosswalk bars render 50% longer along the road (towards traffic),
# i.e. the along-road depth, not the across-road span.
const CROSSWALK_WIDEN := CityLayout.CROSSWALK_WIDEN
# Tactile paving at zebra curb ramps: a brick-red truncated-dome band behind
# the curb (the reference's corner paving, in the old pad's relief). The band
# covers the zebra band across the curb and a share of the sidewalk depth
# behind it.
const TACTILE_BAND_FRAC := 0.62 # share of the zebra band depth the pad spans
const TACTILE_BAND_MIN := 200.0 * MAP_SCALE
const TACTILE_BAND_MAX := 560.0 * MAP_SCALE
# Depth into the sidewalk. The reference band is a shallow strip along the
# curb (~0.6 m), not a deep square: the old 0.32 share made a 1.9 m pad that
# straddled the rounded curb return and got shredded into triangles by the
# corner bite. Scaled 1.4x deeper into the sidewalk (0.16 -> 0.224).
const TACTILE_PAD_FRAC := 0.224
const TACTILE_PAD_MIN := 84.0 * MAP_SCALE
const TACTILE_PAD_MAX := 168.0 * MAP_SCALE
# Step used to slide a pad behind a rounded curb return when its base
# position crosses the corner bite (manual zebras with no corner descriptor).
const TACTILE_CLEAR_STEP := 30.0 * MAP_SCALE
# Pads ride above any overlapping raised slab: sidewalk corner pours sit up to
# ~4px above the owning strip, so this clears them everywhere.
const TACTILE_LIFT := 6.0 * MAP_SCALE

var _cam: Camera3D
var _sun: DirectionalLight3D
var _fill: DirectionalLight3D
var _env: Environment
var _built := false
## Tallest visible roof top (world y) for the camera near-plane fit; refreshed
## by _build_towers. Building heights are authored * BUILDING_HEIGHT_SCALE.
var _max_roof_top := 0.0
# Reusable per-row paint-mask candidate buffers (see _collect_mask_roads).
var _mask_road_buf: Array = []
var _mats: Dictionary = {}
## Vertex-coloured solid materials, shared per roughness (see _cmat). Kept
## across rebuilds like the other caches.
var _cmats: Dictionary = {}
var _flat_mats: Dictionary = {}
var _road_mats: Dictionary = {}
var _surface_mats: Dictionary = {} # "pavement|asphalt|#9a9a9a" / "island|brick|..."
var _surface_grass_mat: ShaderMaterial = null
var _verge_mat: Material = null # EXTREME-only worn-verge shader (see _dirt_outline_mat)
var _parked_body_mats: Dictionary = {} # tint index -> paint ShaderMaterial
var _parked_lights: StandardMaterial3D = null
# Per-slot batched MultiMesh records: [{body: [mm, idx], lights: [mm, idx]}].
# A knocked car hides just its instances (zero scale) instead of rebuilding.
var _parked_instances: Array = []
var _prop_mats: Dictionary = {}
var _prop_quads: Dictionary = {} # texture path -> shared QuadMesh
var _trunk_mesh: ArrayMesh = null # shared unit-height low-poly palm trunk
var _trunk_mat: ShaderMaterial = null
var _wood_pals: Dictionary = {} # slice key -> [dark, mid, light] palette
var _street_pole_shaft: ArrayMesh = null # shared unit-height streetlight shaft + plinth
var _street_pole_mat: StandardMaterial3D = null
var _utility_pole_shaft: ArrayMesh = null # shared unit-height wooden post
var _utility_pole_mat: ShaderMaterial = null
var _utility_arm_mesh: ArrayMesh = null # standing crossarm (beam/insulators/can)
var _utility_fallen_arm_cache: ArrayMesh = null # ground pose (no can)
var _utility_wire_mat: StandardMaterial3D = null
# Knocked poles must not keep live wires: prop index -> every span node that
# touches it (both endpoints), so one knock can hide just those spans.
var _wires_by_prop := {}
# Streetlight lamps collected during the prop pass (head world positions) and
# the persistent OmniLight3D pool that serves the nearest of them. Slots hold
# {light: OmniLight3D, lamp: int, level: float}; level fades so re-seats never
# snap a lit pool across the map.
var _street_lamps: Array = []
var _street_pool: Array = []
var _street_pool_root: Node3D = null
var _street_selected: Dictionary = {}
var _street_select_t := 0.0
var _street_level := 0.0 # 0 = day, 1 = full night (from _apply_lighting)
var _street_lens_mats: Array = []
var _street_lens_emit_tex: Texture2D = null
# Flattened props (car hit): prop index -> true while the standing version is
# gone. `_knock_prop_instances` maps a knocked prop index to the batched
# MultiMesh instances that render its standing geometry, so a knock can hide
# only that prop without rebuilding every prop batch. `_sign_bodies` tracks the
# layer-1 3D panel colliders so a fallen sign stops blocking aim raycasts.
var _fallen_props := {}
var _knock_prop_instances := {}
var _sign_bodies := {}
var _street_dead_mats := {}
# Per-frame throttles. The day cycle is 20 real minutes, so re-deriving the
# sun/sky/rim uniforms every rendered frame is pure waste (~120 RenderingServer
# writes plus the actor/prop rim pushes); LIGHT_APPLY_STEP is one in-game
# minute, which steps the sun by ~0.17 degrees. Rim light collection and the
# shadow cascade fit are change-driven for the same reason.
var _light_applied_t := -999.0
var _rim_refresh_t := 0.0
var _shadow_fit_dist := -1.0
# Mirrors the Extreme distance-softened shadow state last pushed to the sun
# (see _refresh_shadow_softness). Tracked so a preset switch re-pushes even
# when the clock has not advanced past LIGHT_APPLY_STEP.
var _shadow_soft_active := false
# Shared crosswalk paint material (one instance reused across rebuilds).
var _crosswalk_mat: ShaderMaterial = null
# Shared tactile-paving material (crosswalk curb ramps), reused across rebuilds.
var _tactile_mat: ShaderMaterial = null
# Shared concrete roof material: the same sidewalk shader, so tower tops
# read as poured concrete matching the streets.
var _concrete_mat: ShaderMaterial = null
# Shared inset curb-line material: the same sidewalk shader with a darker
# pour, so the curb outline carries the slab's transverse section joints
# (and Extreme cracks/grain via world space) instead of a solid color.
var _curb_line_mat_cache: ShaderMaterial = null
# Shared floor-slab paver material (see _floor_paver_mat()): detailed concrete
# brick courses with the sidewalk's grain/stain/crack/sheen stack. Per-floor
# tint travels as vertex COLOR, so every slab shares one bucket.
var _floor_paver_mat_cache: ShaderMaterial = null
# Legacy shared corner material slot (kept so old member lookups never
# break; fillets now use the plain-asphalt _road_mat instance).
var _corner_grass_shared: ShaderMaterial = null
var _sway: Array = [] # {hold: Node3D, phase: float} for wind-swayed slices (legacy node path)
var _sway_mm: Array = [] # {mm: MultiMesh, idx: int, pos: Vector3, yaw: float, g: float, phase: float} for batched sway fronds
var _sway_grid := {} # Vector2i bucket -> Array[int] of indexes into _sway_mm
var _sway_t := 0.0 # seconds left until the next sway refresh
var _sign_pending: Array = [] # {tex, pos: Vector3, yaw: float, s: float} stop-sign faces awaiting MultiMesh flush
var _city: Node = null
var _rebuild_pending := false
var _prop_rebuild_pending := false
# Staged-build state (see _try_build/_build_pump). `_building` keeps _process
# and a mid-build map edit from starting a second pass; `_build_again` queues
# one more pass after the current one because its data is already stale.
var _building := false
var _build_again := false
var _build_slice_started := 0
var _build_reported := -1.0
# The gameplay camera is always straight down and north-up, on foot and in a
# car alike. That keeps the 2D and 3D views exactly pixel-aligned and reads the
# city map-style. The runtime map editor also relies on it because its overlay
# draws in top-down 2D world space.
# Persistent ground (island + ocean): static, rebuilt once. Full rebuilds
# on every placement used to re-tessellate the 180x180 water plane,
# re-run the beach offset (Clipper on 1016 pts) and re-triangulate the
# island cap — the dominant cost of the placement lag spike.
var _ground: Node3D = null


func _ready() -> void:
	_build_sky_and_sun()
	_build_camera()
	if _cam != null:
		_fit_shadow_cascades(_cam.position.y)
	_ensure_street_light_pool()
	_update_day_night()


func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		# Editor: never touch the game camera / gameplay follow.
		# Optionally animate the cycle for unattended preview.
		if preview_in_editor and animate_in_editor and day_night_enabled:
			time_of_day = fposmod(time_of_day + delta * 24.0 / maxf(cycle_duration_minutes * 60.0, 1.0), 24.0)
		elif preview_in_editor and day_night_enabled:
			_update_day_night()
		_refresh_rim_lights()
		return
	# Runtime: advance the clock, then run the normal city visuals.
	if day_night_enabled and auto_cycle:
		time_of_day = fposmod(time_of_day + delta * 24.0 / maxf(cycle_duration_minutes * 60.0, 1.0), 24.0)
	else:
		_update_day_night()
	if not _built and not _rebuild_pending and not _building:
		_try_build()
	_follow_player(delta)
	_animate_props(delta)
	_update_street_lights(delta)
	_rim_refresh_t -= delta
	if _rim_refresh_t <= 0.0:
		_rim_refresh_t = RIM_LIGHT_REFRESH
		_refresh_rim_lights()


## Public helpers for gameplay (e.g. headlights, lamp glow).
func get_time_of_day() -> float:
	return fposmod(time_of_day, 24.0)


func get_daylight() -> float:
	# 0 = deep night, 1 = full noon.
	return clampf(sin((fposmod(time_of_day, 24.0) - 6.0) / 12.0 * PI), 0.0, 1.0)


func is_night() -> bool:
	return get_daylight() < 0.25


func set_time_of_day(hours: float) -> void:
	time_of_day = hours # setter clamps + applies lighting


# ------------------------------------------------- day-night

func _update_day_night() -> void:
	if _sun == null or _fill == null or _env == null:
		return
	if not day_night_enabled:
		_apply_lighting(12.0)
		return
	_apply_lighting(fposmod(time_of_day, 24.0))


func _apply_lighting(t: float) -> void:
	# t: hours 0-24 (0 = midnight, 12 = noon).
	# Throttled: the sun/sky/rim uniforms are derived from the clock, and the
	# day cycle is slow enough that re-deriving them every rendered frame only
	# re-pushes identical values into the renderer. A forced change
	# (day_night_enabled off, a console jump) is a big delta and always lands.
	# A preset switch also forces a pass so the Extreme shadow-softening state
	# re-pushes even when the clock has not moved.
	var want_soft := QualitySettings.is_extreme() and QualitySettings.sun_shadows
	if absf(t - _light_applied_t) < LIGHT_APPLY_STEP and want_soft == _shadow_soft_active:
		return
	_light_applied_t = t
	# day_factor: -1 (midnight) -> 0 (6h/18h horizon) -> +1 (noon).
	var day_factor := sin((t - 6.0) / 12.0 * PI)
	var daylight := clampf(day_factor, 0.0, 1.0)
	var soft_day := pow(daylight, 0.7) # wake up fast at sunrise
	# Warm band around sunrise/sunset (horizon glow on the sun itself).
	var dusk := clampf(1.0 - absf(day_factor) * 4.0, 0.0, 1.0)
	var night := 1.0 - soft_day

	var noon_sun := Color(1.0, 0.88, 0.74)
	var dusk_sun := Color(1.0, 0.48, 0.22)
	var moon := Color(0.62, 0.72, 1.0)
	# Warm-realistic grade on every tier (was Extreme-only): warm afternoon
	# sun so asphalt/concrete read golden instead of neutral.
	var sun_col := noon_sun.lerp(dusk_sun, dusk)
	if day_factor < 0.0:
		sun_col = sun_col.lerp(moon, clampf(-day_factor * 3.0, 0.0, 1.0))
	var day_elev := day_factor * 65.0 # +65 noon, 0 horizon, -65 midnight
	if day_factor >= 0.0:
		_sun.rotation_degrees = Vector3(-maxf(day_elev, 4.0), _sun_azimuth(t), 0.0)
		_sun.light_color = sun_col
		# Warm key on all tiers (~10% stronger than the old neutral look so
		# palm shadows stay deep while lit asphalt still glows).
		_sun.light_energy = lerpf(0.0, 1.28, soft_day) + dusk * 0.12
	else:
		# Moon takes the sun slot at night: lifted well above the old
		# near-black so the city stays readable (streetlights add pools on
		# top, they are not the only light).
		_sun.rotation_degrees = Vector3(-maxf(-day_elev * 0.6, 12.0), _sun_azimuth(t) + 180.0, 0.0)
		_sun.light_color = moon
		_sun.light_energy = lerpf(0.38, 0.22, clampf(-day_factor, 0.0, 1.0))

	# Extreme-only penumbra: the key elevation already sits on the sun node
	# (negative X rotation), so read it back for both the day and moon paths.
	_refresh_shadow_softness(-_sun.rotation_degrees.x)

	# Warm sky bounce on all tiers (golden, not steel blue), lifted at night.
	_fill.light_energy = lerpf(0.20, 0.28, soft_day)
	_fill.light_color = Color(0.62, 0.68, 0.86).lerp(Color(1.0, 0.90, 0.78), soft_day)

	_env.ambient_light_energy = lerpf(0.34, 0.75, soft_day)
	# No sun shadows on the low preset: lift the ambient a touch so the city
	# does not read as a flat fill where the contact shadows used to be.
	if not QualitySettings.sun_shadows:
		_env.ambient_light_energy *= 1.12
	_env.ambient_light_color = Color(0.38, 0.42, 0.60).lerp(Color(0.60, 0.58, 0.62), soft_day)
	_env.background_color = Color(0.10, 0.12, 0.18).lerp(Color(0.62, 0.72, 0.86), pow(soft_day, 0.6))
	# Warm frame grade on every tier (ACES + gentle saturation) so every
	# material shifts together. Night stays readable via the lifted
	# moon/fill/ambient above, not by disabling the tonemap.
	_env.tonemap_mode = Environment.TONE_MAPPER_ACES
	_env.tonemap_exposure = 1.06
	_env.tonemap_white = 1.0
	_env.adjustment_enabled = true
	_env.adjustment_brightness = 1.02
	_env.adjustment_contrast = 1.06
	_env.adjustment_saturation = 1.12
	# Keep any tonemapping/glow state the water shader expects stable.
	_env.background_energy_multiplier = lerpf(0.65, 1.0, soft_day)
	_env.ambient_light_sky_contribution = lerpf(0.2, 0.6, soft_day) * (1.0 - night * 0.0)

	# Stylized sprite edge light (sprite_edge_light.gdshader): one shared
	# tint per frame, mixed from the key (sun/moon) + fill so actor rims read
	# the same light that shades the city. Dimmer after dark so the glow does
	# not overpower the moonlit palette. The direction towards the key light
	# lets each sprite put its rim on the lit side (a DirectionalLight3D
	# shines along its local -Z, so +Z points at the sun/moon).
	var edge_col := _sun.light_color.lerp(_fill.light_color, 0.2)
	var edge_strength := lerpf(0.42, 0.85, soft_day) * 0.6
	var edge_dir := _sun.transform.basis.z
	ActorMirror3D.set_edge_light(edge_col, edge_strength, edge_dir)
	# Same rim values for the batched prop slices (palms, lamps, streetlights).
	_update_prop_edge_light(edge_col, edge_strength, edge_dir)

	# Streetlights share the car-headlight dusk band: off by day, full after
	# dark. The shared sl-3 lens material glows in step with the real pool
	# lights, so the visible head stays the apparent source of the pool.
	_street_level = clampf(
		(STREET_LIGHT_FADE_HI - daylight)
		/ maxf(STREET_LIGHT_FADE_HI - STREET_LIGHT_FADE_LO, 0.001),
		0.0, 1.0)
	for m in _street_lens_mats:
		(m as StandardMaterial3D).emission_energy_multiplier = \
			STREET_LIGHT_LENS_EMISSION * _street_level


func _sun_azimuth(t: float) -> float:
	# Matches the classic -38 deg look at noon, sweeping east->west.
	return -38.0 + (t - 12.0) / 12.0 * 180.0


## Extreme-only shadow penumbra (called from _apply_lighting, so throttled to
## one in-game minute like the rest of the sun uniforms).
##
## Real shadows harden at the contact point and soften with distance from the
## caster; a low key light throws long shadows whose far ends dissolve into a
## wide penumbra, while a high sun stamps short, crisp ones. The Compatibility
## renderer exposes no per-texel contact-hardening (PCSS) mode — `shadow_blur`
## is one uniform PCF radius for the whole ortho cascade — so Extreme maps
## that single radius onto the key elevation: high sun/moon (short shadows)
## stays near SHADOW_BLUR_NEAR, low sun/moon (long shadows) opens up to
## SHADOW_BLUR_FAR. Other tiers (and shadowless LOW) hold SHADOW_BLUR_OFF.
## Only writes when the value actually moved, like the other light throttles.
func _refresh_shadow_softness(elev_deg: float) -> void:
	if _sun == null:
		return
	var want_soft := QualitySettings.is_extreme() and QualitySettings.sun_shadows
	_shadow_soft_active = want_soft
	if not want_soft:
		if not is_equal_approx(_sun.shadow_blur, SHADOW_BLUR_OFF):
			_sun.shadow_blur = SHADOW_BLUR_OFF
		return
	# sin(elevation) tracks shadow length: ~0.91 at the 65-deg noon cap,
	# ~0.07 at the 4-deg sunrise clamp. Normalize to 0 (long/soft) .. 1
	# (short/crisp) and open the PCF radius for long shadows.
	var s := clampf(sin(deg_to_rad(clampf(elev_deg, 0.0, 90.0))), 0.0, 1.0)
	var crisp := clampf((s - 0.07) / (0.91 - 0.07), 0.0, 1.0)
	var target := lerpf(SHADOW_BLUR_FAR, SHADOW_BLUR_NEAR, crisp)
	if not is_equal_approx(_sun.shadow_blur, target):
		_sun.shadow_blur = target


# ---------------------------------------------------------------- setup

func _build_sky_and_sun() -> void:
	# Reusable across editor previews: free stale nodes from a previous
	# @tool pass before building fresh ones.
	for child_name in ["WorldEnvironment", "Sun", "Fill"]:
		var old := get_node_or_null(child_name)
		if old != null:
			remove_child(old)
			old.queue_free()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.04, 0.05, 0.07)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.55, 0.6, 0.7)
	env.ambient_light_energy = 0.75
	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	we.environment = env
	add_child(we)
	_env = env

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-52, -38, 0)
	sun.light_energy = 1.15
	# The low preset can drop the shadow pass entirely (the single biggest GPU
	# win after resolution); the whole look is authored around it, so it stays
	# on by default even on LOW (1024 atlas, no prop casters).
	sun.shadow_enabled = QualitySettings.sun_shadows
	# One cascade is enough: a straight-down camera sees a flat depth band
	# around the ground, so PSSM splits would only waste maps/passes. The
	# range is retuned every frame by _fit_shadow_cascades() to follow the
	# 2D zoom; this initial value only matters for editor previews (where
	# the follow loop does not run).
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_max_distance = 80000.0
	# The window is deliberately tight, so fading near its far edge would
	# dim on-screen shadows; nothing past the ground plane needs shadows.
	sun.directional_shadow_fade_start = 1.0
	# Extreme starts with the distance-softened radius (see
	# _refresh_shadow_softness); other tiers keep the engine default.
	sun.shadow_blur = SHADOW_BLUR_NEAR if QualitySettings.is_extreme() else SHADOW_BLUR_OFF
	_shadow_soft_active = QualitySettings.is_extreme() and QualitySettings.sun_shadows
	add_child(sun)
	_sun = sun

	# Soft fill from the opposite side so shaded faces are not pitch black.
	var fill := DirectionalLight3D.new()
	fill.name = "Fill"
	fill.rotation_degrees = Vector3(-30, 140, 0)
	fill.light_energy = 0.25
	fill.shadow_enabled = false
	add_child(fill)
	_fill = fill


func _build_camera() -> void:
	if _cam != null and is_instance_valid(_cam):
		return
	_cam = Camera3D.new()
	_cam.name = "CityCam3D"
	_cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	_cam.fov = FOV
	_cam.near = 200.0 # 4x upscale (overwritten every frame by _follow_player anyway)
	_cam.far = 1200000.0 # island bake: must reach across the x8 island + water
	# Straight top-down: no tilt, so towers are seen from above and the
	# 2D/3D views stay aligned.
	_cam.rotation_degrees = Vector3(-90, 0, 0)
	add_child(_cam)
	_cam.position = Vector3(0, 22400, 0) # 4x upscale (recomputed every frame by _follow_player)
	if not Engine.is_editor_hint():
		_cam.make_current()


# ---------------------------------------------------------------- build

## Map-editor live rebuild: clears Streets/Props and rebuilds everything
## from the City node. Called (deferred) whenever City.map_changed fires.
## Material caches outlive a rebuild, so a quality-preset change has to be
## re-pushed into them (or the console `quality` command would keep the old
## shader detail / rim pass until restart). No-op when the preset did not
## change, so ordinary map edits do not churn the prop material cache.
var _quality_key := ""


func _apply_quality_materials() -> void:
	var key := "%d|%s|%s|%d" % [QualitySettings.shader_detail,
		QualitySettings.prop_edge_light, QualitySettings.prop_shadows,
		QualitySettings.street_lights]
	if key == _quality_key:
		return
	_quality_key = key
	for m in _road_mats.values():
		QualitySettings.shade(m as ShaderMaterial)
	if _concrete_mat != null and is_instance_valid(_concrete_mat):
		QualitySettings.shade(_concrete_mat)
	if _crosswalk_mat != null and is_instance_valid(_crosswalk_mat):
		QualitySettings.shade(_crosswalk_mat)
	if _tactile_mat != null and is_instance_valid(_tactile_mat):
		QualitySettings.shade(_tactile_mat)
	if _verge_mat != null and is_instance_valid(_verge_mat):
		QualitySettings.shade(_verge_mat)
	if _curb_line_mat_cache != null and is_instance_valid(_curb_line_mat_cache):
		QualitySettings.shade(_curb_line_mat_cache)
	if _floor_paver_mat_cache != null and is_instance_valid(_floor_paver_mat_cache):
		QualitySettings.shade(_floor_paver_mat_cache)
	# Prop materials bake the rim pass into `next_pass`; drop the cache so the
	# prop pass rebuilds them with the current preset.
	_prop_mats.clear()
	# A runtime preset change can raise the streetlight ceiling; grow the pool
	# (surplus nodes added here start unseated and invisible).
	_ensure_street_light_pool()


func rebuild() -> void:
	if _building:
		# A staged pass is mid-flight and its inputs are already stale; let it
		# finish (it still owns the half-built nodes) and run once more after.
		_build_again = true
		_rebuild_pending = false
		return
	_apply_quality_materials()
	_clear_geo()
	_built = false
	_rebuild_pending = false
	_try_build()


func request_rebuild() -> void:
	if _rebuild_pending:
		return
	_rebuild_pending = true
	call_deferred("rebuild")


## Rebuild only the batched tower node. Dev-mode building texture apply uses
## this so re-skinning one building never pays for the road/floors/prop passes;
## layout edits still go through map_changed -> rebuild().
## Towers have their own node/batch for exactly this (see _try_build).
func refresh_towers() -> void:
	if _building or not _built:
		request_rebuild()
		return
	if _city == null:
		var parent := get_parent()
		_city = parent.get_node_or_null("City") if parent != null else null
	if _city == null or not _city.has_method("get_buildings"):
		return
	var old := get_node_or_null("Towers")
	if old != null:
		remove_child(old)
		old.queue_free()
	var towers := Node3D.new()
	towers.name = "Towers"
	add_child(towers)
	_batch_begin()
	_build_towers(towers, _city.get_buildings())
	_batch_flush(towers)


## Map-authored building heights are multiplied by this for the visible tower
## (see BUILDING_HEIGHT_SCALE); the texture exporter must unwrap the same
## height the mesh uses.
func building_height_scale() -> float:
	return BUILDING_HEIGHT_SCALE


## Prop-only edit (City.props_changed): streets, floors, towers and the
## ground do not depend on props, so rebuilding them (the dominant cost of
## the old placement lag) is skipped. A queued full rebuild already reads
## the live prop array, so it subsumes this request.
func request_prop_rebuild() -> void:
	if _prop_rebuild_pending or _rebuild_pending or not _built:
		return
	_prop_rebuild_pending = true
	call_deferred("_rebuild_props_only")


func _rebuild_props_only() -> void:
	_prop_rebuild_pending = false
	if not _built:
		return # a pending full build will pick up the new props
	if _city == null:
		return
	_apply_quality_materials()
	var old := get_node_or_null("Props")
	if old != null:
		remove_child(old)
		old.queue_free()
	_clear_prop_state()
	var props: Array = _city.get_props()
	if props.is_empty():
		return
	var pgeo := Node3D.new()
	pgeo.name = "Props"
	add_child(pgeo)
	_build_props(pgeo, props)


## Yield to the main loop once the current build slice has used its frame
## budget. Called at loop boundaries by the heavy builders so the staged
## build never freezes the window (the loading screen's bar keeps moving).
func _build_pump() -> void:
	if Time.get_ticks_msec() - _build_slice_started < BUILD_FRAME_BUDGET_MS:
		return
	await get_tree().process_frame
	_build_slice_started = Time.get_ticks_msec()


## Report staged-build progress. Throttled to visible steps so the per-road
## loops do not spam the title screen with hundreds of signals.
func _report_build(ratio: float, label: String) -> void:
	var r := clampf(ratio, 0.0, 1.0)
	if r < 1.0 and absf(r - _build_reported) < 0.002:
		return
	_build_reported = r
	build_progress.emit(r, label)


func _clear_geo() -> void:
	for child_name in ["Streets", "Towers", "Props"]:
		var n := get_node_or_null(child_name)
		if n != null:
			remove_child(n)
			n.queue_free()
	_clear_prop_state()
	# NOTE: material caches (_mats/_flat_mats/_road_mats/_prop_mats) are
	# intentionally KEPT across rebuilds. Clearing them forced a new
	# ShaderMaterial/StandardMaterial3D per road/building on every
	# placement (shader re-bind churn); keys already encode color/size
	# so reuse is safe and edited colors still resolve to fresh entries.


## Reset every piece of state the prop pass owns. Shared by the full and
## prop-only rebuilds so the streetlight pool, sway batches and pending
## signs never point at freed props.
func _clear_prop_state() -> void:
	_sway.clear()
	_sway_mm.clear()
	_sway_grid.clear()
	_sway_t = 0.0
	_sign_pending.clear()
	# Drop the old lamp-head list and retire any running pool before the
	# prop pass rebuilds it. The pool nodes themselves persist across edits.
	_street_lamps.clear()
	_street_selected.clear()
	_street_select_t = 0.0
	_fallen_props.clear()
	_knock_prop_instances.clear()
	_wires_by_prop.clear()
	_sign_bodies.clear()
	_street_dead_mats.clear()
	for slot in _street_pool:
		slot["lamp"] = -1
		slot["level"] = 0.0
		var light := slot["light"] as OmniLight3D
		if light != null and is_instance_valid(light):
			light.light_energy = 0.0
			light.visible = false


func _try_build() -> void:
	if _building:
		return
	var city := get_parent().get_node_or_null("City")
	if city == null:
		return
	if city.has_method("is_map_ready") and not city.is_map_ready():
		return # City._ready has not spawned yet; retry next frame.
	if _city == null:
		_city = city
		if city.has_signal("map_changed"):
			var cb := Callable(self, "request_rebuild")
			if not city.is_connected("map_changed", cb):
				city.connect("map_changed", cb)
		if city.has_signal("props_changed"):
			var pcb := Callable(self, "request_prop_rebuild")
			if not city.is_connected("props_changed", pcb):
				city.connect("props_changed", pcb)
		if city.has_signal("prop_knocked"):
			var kcb := Callable(self, "_on_prop_knocked")
			if not city.is_connected("prop_knocked", kcb):
				city.connect("prop_knocked", kcb)
		if city.has_signal("parked_car_knocked"):
			var pcb2 := Callable(self, "_on_parked_car_knocked")
			if not city.is_connected("parked_car_knocked", pcb2):
				city.connect("parked_car_knocked", pcb2)
		if city.has_signal("parked_car_hidden"):
			var pcb3 := Callable(self, "_on_parked_car_knocked")
			if not city.is_connected("parked_car_hidden", pcb3):
				city.connect("parked_car_hidden", pcb3)
	_building = true
	_build_slice_started = Time.get_ticks_msec()
	_build_reported = -1.0
	_report_build(0.0, "Ground")
	# Static ground builds once and is reused by every later placement.
	var t_gr := Time.get_ticks_msec()
	_ensure_ground()
	print("PROF-IN ground: %d ms" % (Time.get_ticks_msec() - t_gr))
	await _build_pump()
	var data: Array = city.get_buildings()
	# NOTE: data may legitimately be empty (user erased everything);
	# ground + roads still build.
	var geo := Node3D.new()
	geo.name = "Streets"
	add_child(geo)
	# Street/floor buckets accumulate here and flush once before the tower
	# pass, so the whole pass emits a few dozen meshes instead of thousands.
	_batch_begin()
	print("PROF-IN try_build: buildings=%d" % [data.size()])
	var t_rb := Time.get_ticks_msec()
	_report_build(0.02, "Roads")
	await _build_road_ribbons(geo, city)
	print("PROF-IN ribbons: %d ms" % (Time.get_ticks_msec() - t_rb))
	# Freeform surfaces ride above the road stack (pavement) and the raised
	# sidewalk (islands), before floors/buildings.
	_report_build(0.88, "Pavement")
	await _build_pavements(geo, city)
	_report_build(0.89, "Islands")
	await _build_islands(geo, city)
	_report_build(0.90, "Floors")
	var t_fl := Time.get_ticks_msec()
	_build_floors(geo, city)
	print("PROF-IN floors: %d ms" % (Time.get_ticks_msec() - t_fl))
	await _build_pump()
	_report_build(0.92, "Buildings")
	_batch_flush(geo)
	print("PROF-IN batch_flush: %d ms" % (Time.get_ticks_msec() - t_rb))
	# Towers live in their own node/batch so the dev-mode texture exporter can
	# re-skin one building without rebuilding the whole road/floors mesh (see
	# refresh_towers()). Cost is one extra node and the same handful of meshes.
	var towers := Node3D.new()
	towers.name = "Towers"
	add_child(towers)
	_batch_begin()
	var t_tw := Time.get_ticks_msec()
	_build_towers(towers, data)
	_batch_flush(towers)
	print("PROF-IN towers: %d ms" % (Time.get_ticks_msec() - t_tw))
	_report_build(0.95, "Meshes")
	await _build_pump()
	var props: Array = city.get_props()
	if not props.is_empty():
		_report_build(0.97, "Props")
		var t_pr := Time.get_ticks_msec()
		var pgeo := Node3D.new()
		pgeo.name = "Props"
		add_child(pgeo)
		_build_props(pgeo, props)
		print("PROF-IN props: %d ms (%d)" % [Time.get_ticks_msec() - t_pr, props.size()])
	_built = true
	_building = false
	_report_build(1.0, "Ready")
	build_finished.emit()
	if _build_again:
		_build_again = false
		rebuild()


func _ensure_ground() -> void:
	# Build the static island + ocean once; later placements reuse it.
	if _ground != null and is_instance_valid(_ground):
		return
	# Drop a stale Ground node from a previous @tool pass, if any.
	var old := get_node_or_null("Ground")
	if old != null:
		remove_child(old)
		old.queue_free()
	_ground = Node3D.new()
	_ground.name = "Ground"
	add_child(_ground)
	# Ground renders first so dynamic ribbons stack above it.
	move_child(_ground, 0)
	_batch_begin()
	_build_ground(_ground)
	_batch_flush(_ground)


func _mat(c: Color, rough: float = 0.9) -> StandardMaterial3D:
	var key := c.to_html() + "|" + str(rough)
	if _mats.has(key):
		return _mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	_mats[key] = m
	return m


func _flat_mat(c: Color, rough: float = 0.9) -> StandardMaterial3D:
	# Same as _mat but double-sided: hand-wound flat strips (_flat_strip,
	# _zebra) share the _ribbon winding, which the asphalt shader shows
	# with cull_disabled. Solid materials need the same treatment so the
	# slabs are visible from above regardless of winding.
	var key := c.to_html() + "|" + str(rough)
	if _flat_mats.has(key):
		return _flat_mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	_flat_mats[key] = m
	return m


func _curb_line_mat() -> ShaderMaterial:
	# Shared material for every inset sidewalk curb line (strips + rounded
	# corner arcs). Same sidewalk shader as the slabs, with a darker pour,
	# so the outline carries the same transverse section joints (UV2.y along
	# the strip, same joint spacing) and the same world-space grain/cracks
	# instead of a solid flat color. Double-sided via the shader's
	# cull_disabled, like the rest of the hand-wound flat geometry.
	if _curb_line_mat_cache != null and is_instance_valid(_curb_line_mat_cache):
		return _curb_line_mat_cache
	var m := ShaderMaterial.new()
	m.shader = SIDEWALK_SHADER
	QualitySettings.shade(m)
	# Darker twin of the sidewalk defaults (~0.58x, matching the old
	# 0.36 sRGB curb tint against the 0.62 slab) so the band still reads
	# as a curb seam while its joints/cracks stay legible.
	m.set_shader_parameter("concrete_base", Vector3(0.185, 0.185, 0.175))
	m.set_shader_parameter("concrete_dark", Vector3(0.115, 0.115, 0.11))
	m.set_shader_parameter("concrete_light", Vector3(0.26, 0.26, 0.25))
	m.set_shader_parameter("show_joints", true)
	_curb_line_mat_cache = m
	return m


func _dirt_outline_mat() -> Material:
	# Shared EXTREME-only material for the worn dirt verges outside each
	# sidewalk's grass edge (see sidewalk_verge.gdshader). The shader does the
	# dirt/thin-grass/leaf look from world noise + UV2.x across-verge, so the
	# per-row vertex colours below only carry a gentle tone wobble (every
	# verge on the island still merges into one bucket). Alpha-scissored
	# cutout, rough, no sheen.
	if _verge_mat != null and is_instance_valid(_verge_mat):
		return _verge_mat
	var m := ShaderMaterial.new()
	m.shader = VERGE_SHADER
	QualitySettings.shade(m)
	_verge_mat = m
	return m


func _hash01(x: float) -> float:
	# Deterministic 0..1 hash for organic per-row variation (dirt edge
	# wobble, tone). Sine-hash is fine for staging build-time geometry.
	var s := sin(x * 12.9898) * 43758.5453
	return s - floor(s)


# ------------------------------------------------- static batching
# Every opaque ground/street/tower triangle is appended to a per-material
# (+shadow-flag) bucket during the build and flushed into ONE ArrayMesh per
# bucket afterwards. Vertices, Y levels and emission order are unchanged so
# the pixels are identical, but thousands of one-draw MeshInstances collapse
# to a few dozen draws (and the shadow pass renders the same few meshes).
#
# Buckets are ALSO split by world cell. Without that split every bucket is one
# island-spanning mesh: a straight-down camera at gameplay zoom sees roughly
# 2.5k x 1.4k world px of a ~580k px island, yet the whole island's street and
# tower geometry was submitted (colour AND shadow pass) on every frame, which
# is why the frame carried ~2.7M primitives no matter where the player stood.
# A cell key gives each bucket a tight AABB so the engine's frustum culling can
# drop everything off-screen - the same trick the prop MultiMeshes use.
# Buckets live only for one build scope: _batch_begin() before emitting,
# _batch_flush(parent) to create the meshes.
const STATIC_CELL := 24000.0 * MAP_SCALE # world-px bucket edge for static batches
var _batch_buckets := {}
var _cell_edge := STATIC_CELL # QualitySettings.static_cell, read per build


func _batch_begin() -> void:
	_batch_buckets.clear()
	_cell_edge = maxf(QualitySettings.static_cell, 1000.0)


## World cell for one emitted piece of geometry, from the midpoint of its AABB.
## Emitters pass one road ribbon / box / wall each, so sampling ~16 vertices is
## enough to place it (a misassignment would only cost a slightly larger cull
## box, never a visual difference).
func _static_cell(verts: PackedVector3Array) -> Vector2i:
	var n := verts.size()
	if n == 0:
		return Vector2i.ZERO
	var lo := verts[0]
	var hi := lo
	var step := maxi(1, n / 16)
	var i := 0
	while i < n:
		var v := verts[i]
		lo.x = minf(lo.x, v.x)
		lo.z = minf(lo.z, v.z)
		hi.x = maxf(hi.x, v.x)
		hi.z = maxf(hi.z, v.z)
		i += step
	var last := verts[n - 1]
	lo.x = minf(lo.x, last.x)
	lo.z = minf(lo.z, last.z)
	hi.x = maxf(hi.x, last.x)
	hi.z = maxf(hi.z, last.z)
	return Vector2i(int(floor((lo.x + hi.x) * 0.5 / _cell_edge)),
		int(floor((lo.z + hi.z) * 0.5 / _cell_edge)))


func _batch_accum(mat: Material, cast: bool, cell: Vector2i) -> Dictionary:
	var key := "%d|%d|%d|%d" % [mat.get_instance_id(), 1 if cast else 0,
		cell.x, cell.y]
	if _batch_buckets.has(key):
		return _batch_buckets[key]
	var b := {"mat": mat, "cast": cast,
		"verts": PackedVector3Array(), "normals": PackedVector3Array(),
		"uvs": PackedVector2Array(), "uv2s": PackedVector2Array(),
		"cols": PackedColorArray(), "idx": PackedInt32Array()}
	_batch_buckets[key] = b
	return b


func _emit_batch(mat: Material, cast: bool,
		verts: PackedVector3Array, normals: PackedVector3Array,
		uvs: PackedVector2Array, uv2s: PackedVector2Array,
		cols: PackedColorArray, idx: PackedInt32Array) -> void:
	# Append one emitter's arrays into its bucket. Fast C++ append_array
	# paths when array presence matches (the common case: asphalt always
	# carries UVs+COLOR, curbs/boxes never do). Missing arrays stay missing
	# when the bucket has none (StandardMaterial without a texture ignores
	# UVs; shaders that ignore COLOR are unaffected), so curb/box buckets
	# pay zero per-vertex UV/COLOR cost. Mixed buckets (shouldn't happen
	# per-material) fall back to neutral defaults.
	if idx.is_empty() or verts.is_empty():
		return
	var b := _batch_accum(mat, cast, _static_cell(verts))
	# NOTE: bucket arrays are bound to locals first — appending through a
	# `(b["k"] as Packed...)` temporary silently discards the write.
	var bverts: PackedVector3Array = b["verts"]
	var bnormals: PackedVector3Array = b["normals"]
	var base := bverts.size()
	bverts.append_array(verts)
	bnormals.append_array(normals)
	var buvs: PackedVector2Array = b["uvs"]
	var buv2s: PackedVector2Array = b["uv2s"]
	var bcols: PackedColorArray = b["cols"]
	var n := verts.size()
	# UVs.
	if uvs.size() == n:
		buvs.append_array(uvs)
	elif uvs.is_empty():
		if not buvs.is_empty():
			for i in range(n):
				buvs.append(Vector2.ZERO)
	else:
		for i in range(n):
			buvs.append(uvs[i] if i < uvs.size() else Vector2.ZERO)
	# UV2s.
	if uv2s.size() == n:
		buv2s.append_array(uv2s)
	elif uv2s.is_empty():
		if not buv2s.is_empty():
			for i in range(n):
				buv2s.append(Vector2.ZERO)
	else:
		for i in range(n):
			buv2s.append(uv2s[i] if i < uv2s.size() else Vector2.ZERO)
	# COLORs (asphalt paint masks default to keep=white when mixed).
	if cols.size() == n:
		bcols.append_array(cols)
	elif cols.is_empty():
		if not bcols.is_empty():
			for i in range(n):
				bcols.append(Color.WHITE)
	else:
		for i in range(n):
			bcols.append(cols[i] if i < cols.size() else Color.WHITE)
	var bidx: PackedInt32Array = b["idx"]
	if base == 0:
		bidx.append_array(idx)
	else:
		bidx.resize(bidx.size() + idx.size())
		var start := bidx.size() - idx.size()
		for i in range(idx.size()):
			bidx[start + i] = base + idx[i]


func _emit_quad_batch(mat: Material, a: Vector3, b2: Vector3,
		c: Vector3, d: Vector3, n: Vector3, col: Color = Color.WHITE) -> void:
	# One outward-facing quad (a/b2/c/d around the face, normal n) into the
	# shadow-casting bucket. Winding is corrected at build time: Godot front
	# faces are clockwise, i.e. ((b-a)x(c-a)).dot(n) < 0 (same convention as
	# the proven _flat_poly flip below), so a reversed corner order can never
	# ship an inside-out box.
	#
	# The tint only travels as a vertex colour when the material reads vertex
	# colours (see _cmat); shader materials keep their own albedo and get an
	# empty array so no per-vertex colour cost is paid.
	var t := (b2 - a).cross(c - a)
	var p := [a, b2, c, d]
	if t.dot(n) > 0.0:
		p = [a, d, c, b2]
	var cols := PackedColorArray()
	if _wants_vertex_color(mat):
		cols = PackedColorArray([col, col, col, col])
	_emit_batch(mat, true,
		PackedVector3Array([p[0], p[1], p[2], p[3]]),
		PackedVector3Array([n, n, n, n]),
		PackedVector2Array(), PackedVector2Array(), cols,
		PackedInt32Array([0, 1, 2, 0, 2, 3]))


## True when the material multiplies its albedo by the mesh's vertex COLOR.
func _wants_vertex_color(mat: Material) -> bool:
	if mat is StandardMaterial3D \
		and (mat as StandardMaterial3D).vertex_color_use_as_albedo:
		return true
	# Floor pavers read the per-floor tint from COLOR (one shared material
	# for every slab, like the vertex-coloured solids).
	if mat is ShaderMaterial \
		and (mat as ShaderMaterial).shader == FLOOR_PAVER_SHADER:
		return true
	return false


func _emit_box_batch(mat: Material, center: Vector3, size: Vector3,
		col: Color = Color.WHITE) -> void:
	# Closed box with outward normals, equivalent to BoxMesh (flat faces).
	# Same pixels as the old per-tower BoxMesh, one shared bucket instead.
	var h := size * 0.5
	var x0 := center.x - h.x
	var x1 := center.x + h.x
	var y0 := center.y - h.y
	var y1 := center.y + h.y
	var z0 := center.z - h.z
	var z1 := center.z + h.z
	# +Y top
	_emit_quad_batch(mat, Vector3(x0, y1, z0), Vector3(x1, y1, z0),
		Vector3(x1, y1, z1), Vector3(x0, y1, z1), Vector3.UP, col)
	# -Y bottom
	_emit_quad_batch(mat, Vector3(x0, y0, z0), Vector3(x0, y0, z1),
		Vector3(x1, y0, z1), Vector3(x1, y0, z0), Vector3.DOWN, col)
	# +X
	_emit_quad_batch(mat, Vector3(x1, y0, z0), Vector3(x1, y0, z1),
		Vector3(x1, y1, z1), Vector3(x1, y1, z0), Vector3.RIGHT, col)
	# -X
	_emit_quad_batch(mat, Vector3(x0, y0, z0), Vector3(x0, y1, z0),
		Vector3(x0, y1, z1), Vector3(x0, y0, z1), Vector3.LEFT, col)
	# +Z
	_emit_quad_batch(mat, Vector3(x0, y0, z1), Vector3(x1, y0, z1),
		Vector3(x1, y1, z1), Vector3(x0, y1, z1), Vector3.BACK, col)
	# -Z
	_emit_quad_batch(mat, Vector3(x0, y0, z0), Vector3(x1, y0, z0),
		Vector3(x1, y1, z0), Vector3(x0, y1, z0), Vector3.FORWARD, col)


func _tower_cull_margin() -> float:
	# Longest tower shadow that can still reach the view: tallest roof height
	# over the lowest day elevation, plus the shadow-range pad. Keeps an
	# off-screen tower's caster alive while its streak is on-screen.
	var h := maxf(_max_roof_top, 3000.0 * MAP_SCALE)
	return h * SHADOW_CULL_FACTOR + TOWER_SHADOW_PAD


func _batch_flush(parent: Node3D) -> void:
	for key in _batch_buckets.keys():
		var b: Dictionary = _batch_buckets[key]
		if (b["idx"] as PackedInt32Array).is_empty():
			continue
		var verts: PackedVector3Array = b["verts"]
		var n := verts.size()
		if n == 0:
			continue
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = verts
		arr[Mesh.ARRAY_NORMAL] = b["normals"]
		# Optional arrays are only attached when their length matches the
		# vertex count. Emitters that don't need UVs/COLOR (curbs, boxes,
		# plain StandardMaterial) leave them empty so no per-vertex fill
		# cost is paid and no mismatched zero-length array ships.
		var uvs: PackedVector2Array = b["uvs"]
		if uvs.size() == n:
			arr[Mesh.ARRAY_TEX_UV] = uvs
		var uv2s: PackedVector2Array = b["uv2s"]
		if uv2s.size() == n:
			arr[Mesh.ARRAY_TEX_UV2] = uv2s
		var cols: PackedColorArray = b["cols"]
		if cols.size() == n:
			arr[Mesh.ARRAY_COLOR] = cols
		arr[Mesh.ARRAY_INDEX] = b["idx"]
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		mesh.surface_set_material(0, b["mat"])
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON \
			if bool(b["cast"]) \
			else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if bool(b["cast"]):
			# Off-screen casters still own on-screen shadows at low sun:
			# keep the batch alive past the screen edge by the longest
			# shadow it can throw (towers use the live roof height).
			if parent.name == "Towers":
				mi.extra_cull_margin = _tower_cull_margin()
			else:
				mi.extra_cull_margin = STREET_SHADOW_MARGIN
		parent.add_child(mi)
	_batch_buckets.clear()


func _cmat(rough: float, cull: bool = false) -> StandardMaterial3D:
	# Vertex-coloured solid material. Solid geometry (towers, roofs, curbs,
	# walls) is merged into one ArrayMesh per material *instance*, so a
	# distinct albedo per building used to mean a distinct material, a distinct
	# bucket and therefore a distinct draw call (plus its shadow pass) for
	# every tint on the island. Moving the tint into the vertex COLOR attribute
	# collapses all of them into one shared material per roughness value: the
	# city drops hundreds of draw calls with byte-identical pixels.
	# Godot multiplies ALBEDO by the vertex colour when
	# `vertex_color_use_as_albedo` is on, so albedo stays white here.
	var key := "%.3f|%d" % [rough, 1 if cull else 0]
	if _cmats.has(key):
		return _cmats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = Color.WHITE
	m.vertex_color_use_as_albedo = true
	m.roughness = rough
	if cull:
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
	_cmats[key] = m
	return m


func _box(parent: Node3D, center: Vector3, size: Vector3, c: Color, rough: float = 0.9) -> MeshInstance3D:
	# Batched: appends to the shared vertex-coloured bucket (flushed once per
	# build). `parent` only selects the build scope; the mesh lands on flush.
	_emit_box_batch(_cmat(rough), center, size, c)
	return null


func _boxm(parent: Node3D, center: Vector3, size: Vector3, mat: Material,
		c: Color = Color.WHITE) -> MeshInstance3D:
	# Box with an explicit material (e.g. the concrete shader for roof
	# slabs) into the shared bucket. `c` is only used when the material reads
	# vertex colours (see _cmat).
	_emit_box_batch(mat, center, size, c)
	return null



func _build_ground(geo: Node3D) -> void:
	# Island map: ocean plane + sand beach ring + grass cap, all from the
	# IslandShape rings (baked from island_shape.svg). The SVG is an
	# archipelago, so every landmass gets its own beach ring and grass cap;
	# all beaches are laid first so a neighboring islet's sand can never
	# paint over another island's grass. Falls back to the old square lawn
	# if triangulation ever fails so the map never goes invisible.
	var ext: float = CityLayout.EXT
	_build_water(geo, ext)
	var polys: Array = IslandShape.polygons()
	if polys.is_empty():
		_build_square_grass(geo, ext)
		return
	var beaches: Array = CityLayout.beach_polygons()
	var grass_mat := ShaderMaterial.new()
	grass_mat.shader = GRASS_SHADER
	QualitySettings.shade(grass_mat)
	var sand_mat := ShaderMaterial.new()
	sand_mat.shader = SAND_SHADER
	QualitySettings.shade(sand_mat)
	var sand_wall := _mat(SAND_COLOR, 0.95)
	var grass_rings: Array = []
	for poly in polys:
		if poly.size() >= 3 and not Geometry2D.triangulate_polygon(poly).is_empty():
			grass_rings.append(poly)
	var beach_rings: Array = []
	for beach in beaches:
		if beach.size() >= 3 \
				and not Geometry2D.triangulate_polygon(beach).is_empty():
			beach_rings.append(beach)
	if grass_rings.is_empty() or beach_rings.is_empty():
		_build_square_grass(geo, ext)
		return
	# Beach ring first (below), grass cap on top; 10px of height hides
	# any overlap without parallax (straight top-down camera).
	for beach in beach_rings:
		_flat_poly(geo, beach, BEACH_TOP, sand_mat, false)
	for poly in grass_rings:
		_flat_poly(geo, poly, GRASS_TOP, grass_mat, false)
	# Soft shoreline: a blend band straddling the grass edge covers the
	# hard cap lip with a noise-wobbled grass<->sand gradient.
	var blend_mat := ShaderMaterial.new()
	blend_mat.shader = SHORE_BLEND_SHADER
	for poly in grass_rings:
		_shore_band(geo, poly, SHORE_BLEND_WIDTH, SHORE_BLEND_Y, blend_mat)
	# Close the solids: grass lip down to the beach, beach cliffs down
	# below the surf so no gap is visible from any angle.
	for poly in grass_rings:
		_wall_poly(geo, poly, GRASS_TOP, BEACH_TOP, sand_wall)
	for beach in beach_rings:
		_wall_poly(geo, beach, BEACH_TOP, ISLAND_BOTTOM, sand_wall)


func _build_water(geo: Node3D, ext: float) -> void:
	# Fancy ocean: a densely subdivided plane so the vertex swells in
	# water.gdshader have geometry to displace, shaded with animated
	# waves + procedural sky/cloud reflections. A dark slab just below
	# seals the horizon so wave troughs never show the void.
	var water_mat := ShaderMaterial.new()
	water_mat.shader = WATER_SHADER
	QualitySettings.shade(water_mat)
	var mesh := PlaneMesh.new()
	mesh.size = Vector2(ext * 4.0, ext * 4.0)
	# Tessellation only exists so the vertex swells have geometry to
	# displace; 56 is plenty for the long-wavelength swells and saves the
	# vertex/index cost (and memory) on weak GPUs.
	mesh.subdivide_width = QualitySettings.water_subdiv
	mesh.subdivide_depth = QualitySettings.water_subdiv
	mesh.material = water_mat
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = Vector3(0, WATER_TOP, 0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	geo.add_child(mi)
	# Dark abyss floor: same footprint, far below the troughs.
	var deep := BoxMesh.new()
	deep.size = Vector3(ext * 4.0, 8.0, ext * 4.0)
	deep.material = _mat(Color(0.02, 0.08, 0.18), 1.0)
	var di := MeshInstance3D.new()
	di.mesh = deep
	di.position = Vector3(0, WATER_BOTTOM - 8.0, 0)
	di.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	geo.add_child(di)


func _build_square_grass(geo: Node3D, ext: float) -> void:
	var mesh := BoxMesh.new()
	mesh.size = Vector3(ext * 2.0, 16.0, ext * 2.0)
	var m := ShaderMaterial.new()
	m.shader = GRASS_SHADER
	QualitySettings.shade(m)
	mesh.material = m
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = Vector3(0, -8, 0)
	geo.add_child(mi)


func _build_pavements(parent: Node3D, city: Node) -> void:
	if city == null or not city.has_method("get_pavements"):
		return
	var list: Array = city.get_pavements()
	for i in range(list.size()):
		var d: Dictionary = list[i]
		var poly := CityLayout.surface_poly(d)
		if poly.size() < 3:
			continue
		var material := String(d.get("material", "asphalt"))
		var tint := String(d.get("tint", ""))
		var mat := _pavement_mat(material, tint)
		var col := _surface_vertex_color(material, tint)
		_flat_poly(parent, poly, _pavement_y(i), mat, false, col)
		if i % 16 == 15:
			await _build_pump()


func _build_islands(parent: Node3D, city: Node) -> void:
	if city == null or not city.has_method("get_islands"):
		return
	var list: Array = city.get_islands()
	for i in range(list.size()):
		var d: Dictionary = list[i]
		var poly := CityLayout.surface_poly(d)
		if poly.size() < 3:
			continue
		var surface := String(d.get("surface", "concrete"))
		var color := String(d.get("color", ""))
		var curb := String(d.get("curb", "vertical"))
		var top_y := _island_surface_y(i, d)
		var top_mat := _island_top_mat(surface, color)
		var col := _surface_vertex_color(surface, color)
		_flat_poly(parent, poly, top_y, top_mat, false, col)
		if curb != "flush":
			var height := clampf(float(d.get("height",
				CityLayout.ISLAND_HEIGHT_DEFAULT)),
				CityLayout.ISLAND_HEIGHT_MIN, CityLayout.ISLAND_HEIGHT_MAX)
			var run := ISLAND_CURB_RUN if curb == "sloped" else 0.0
			_poly_skirt(parent, poly, top_y, top_y - height, run,
				_island_curb_mat(surface, color))
		await _build_pump()


## Mitered curb skirt around a convex (or mildly concave) island top. No
## boolean polygons or holes: every top edge gets one quad down to its
## offset base. Strongly concave islands should use a vertical curb or be
## split into convex pieces (the miter clamp can fold).
func _poly_skirt(parent: Node3D, poly: PackedVector2Array, y_top: float,
		y_base: float, run: float, mat: Material) -> void:
	var n := poly.size()
	if n < 3:
		return
	var cw := Geometry2D.is_polygon_clockwise(poly)
	var normals: Array = []
	normals.resize(n)
	for i in range(n):
		var prev := poly[(i - 1 + n) % n]
		var next := poly[(i + 1) % n]
		var dp := poly[i] - prev
		var dn := next - poly[i]
		if dp.length() < 0.001:
			dp = Vector2.RIGHT
		if dn.length() < 0.001:
			dn = Vector2.RIGHT
		var np := Vector2(dp.y, -dp.x).normalized()
		var nn := Vector2(dn.y, -dn.x).normalized()
		if not cw:
			np = -np
			nn = -nn
		normals[i] = {"prev": np, "next": nn}
	var bis: Array = []
	bis.resize(n)
	var base := PackedVector2Array()
	base.resize(n)
	for i in range(n):
		var nprev: Vector2 = (normals[i] as Dictionary)["prev"]
		var nnext: Vector2 = (normals[i] as Dictionary)["next"]
		var b := (nprev + nnext)
		if b.length() < 0.001:
			b = nprev
		else:
			b = b.normalized()
		bis[i] = b
		var miter := 0.0
		if run > 0.0:
			miter = minf(run / maxf(b.dot(nprev), 0.35), 2.5 * run)
		base[i] = poly[i] + b * miter
	var height := maxf(y_top - y_base, 0.001)
	for i in range(n):
		var j := (i + 1) % n
		var bi: Vector2 = bis[i]
		var bj: Vector2 = bis[j]
		var bmid := (bi + bj)
		if bmid.length() < 0.001:
			bmid = bi
		else:
			bmid = bmid.normalized()
		var nrm := Vector3(bmid.x * height, run, bmid.y * height).normalized()
		var top_i := Vector3(poly[i].x, y_top, poly[i].y)
		var top_j := Vector3(poly[j].x, y_top, poly[j].y)
		var base_i := Vector3(base[i].x, y_base, base[i].y)
		var base_j := Vector3(base[j].x, y_base, base[j].y)
		_emit_quad_batch(mat, top_i, top_j, base_j, base_i, nrm)


func _flat_poly(parent: Node3D, poly: PackedVector2Array, y: float, mat: Material,
		cast: bool = false, col: Color = Color.WHITE,
		paver_angle: float = 0.0) -> void:
	# Horizontal triangulated cap, normal +Y. Grass/sand shaders read
	# world position; sidewalk/concrete caps additionally get world-space
	# UVs for their segment joints (see below). Floor paver caps instead
	# carry their slab's brick-course angle in UV (see _build_floors).
	var tris := Geometry2D.triangulate_polygon(poly)
	if tris.is_empty():
		return
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var is_paver := mat is ShaderMaterial \
		and (mat as ShaderMaterial).shader == FLOOR_PAVER_SHADER
	for v in poly:
		verts.append(Vector3(v.x, y, v.y))
		normals.append(Vector3.UP)
		# World-space UVs (UV2 carries world px, like _flat_strip) so any
		# world-scale shader patterning maps seamlessly onto caps. Caps
		# using shaders that ignore UVs are unaffected.
		if is_paver:
			uvs.append(Vector2(paver_angle, 0.0))
		else:
			uvs.append(Vector2(v.x / (400.0 * MAP_SCALE), v.y / (400.0 * MAP_SCALE)))
		uv2s.append(Vector2(v.x, v.y))
	# Triangulation preserves the input orientation, but Godot front
	# faces are clockwise: one orientation triangulates to downward
	# faces. Detect via the first triangle's right-hand normal (Godot
	# front is its opposite) and mirror when needed so caps always
	# face +Y regardless of input winding.
	var idx := PackedInt32Array()
	var flip := false
	if tris.size() >= 3:
		var p0: Vector2 = poly[tris[0]]
		var p1: Vector2 = poly[tris[1]]
		var p2: Vector2 = poly[tris[2]]
		var e1 := Vector3(p1.x, y, p1.y) - Vector3(p0.x, y, p0.y)
		var e2 := Vector3(p2.x, y, p2.y) - Vector3(p0.x, y, p0.y)
		flip = e1.cross(e2).y > 0.0
	for ti in range(0, tris.size(), 3):
		if flip:
			idx.append_array([tris[ti], tris[ti + 2], tris[ti + 1]])
		else:
			idx.append_array([tris[ti], tris[ti + 1], tris[ti + 2]])
	# Batched into the per-(material, shadow) bucket; identical triangles.
	var cols := PackedColorArray()
	if _wants_vertex_color(mat):
		cols.resize(poly.size())
		cols.fill(col)
	_emit_batch(mat, cast, verts, normals, uvs, uv2s,
		cols, idx)


## The roof slab tint for a district colour. Split out so the batched path can
## carry it as a vertex colour and merge every roof into one material.
func _roof_tint(c: Color) -> Color:
	# Darken hard, then pull the hue toward neutral roof-gray. The noon
	# sun is bright; a mild tint still renders as a white slab. This
	# keeps district colour legible from above and reads as roofing.
	return c.darkened(0.45).lerp(Color(0.32, 0.32, 0.34), 0.35)


func _concrete_roof_mat() -> ShaderMaterial:
	# Lazily-built shared concrete material for tower tops and roof
	# sides: same shader as the sidewalks, but with the segment joints
	# switched off for a joint-free pour. Cached across rebuilds like
	# _crosswalk_mat.
	if _concrete_mat == null or not is_instance_valid(_concrete_mat):
		_concrete_mat = ShaderMaterial.new()
		_concrete_mat.shader = SIDEWALK_SHADER
		QualitySettings.shade(_concrete_mat)
		_concrete_mat.set_shader_parameter("show_joints", false)
	return _concrete_mat


func _floor_paver_mat() -> ShaderMaterial:
	# Shared detailed brick flooring for every block floor slab (see
	# floor_pavers.gdshader). The per-floor map colour rides as vertex COLOR
	# so all tints merge into one bucket instead of one draw call each —
	# the same batching trick as _cmat, with the sidewalk's full grain /
	# stain / crack / sheen stack plus running-bond paver courses.
	if _floor_paver_mat_cache == null or not is_instance_valid(_floor_paver_mat_cache):
		_floor_paver_mat_cache = ShaderMaterial.new()
		_floor_paver_mat_cache.shader = FLOOR_PAVER_SHADER
		QualitySettings.shade(_floor_paver_mat_cache)
	return _floor_paver_mat_cache


func _surface_grass() -> ShaderMaterial:
	if _surface_grass_mat == null or not is_instance_valid(_surface_grass_mat):
		_surface_grass_mat = ShaderMaterial.new()
		_surface_grass_mat.shader = GRASS_SHADER
		QualitySettings.shade(_surface_grass_mat)
	return _surface_grass_mat


func _surface_tint_linear(tint: String, fallback: Color) -> Color:
	if tint != "" and Color.html_is_valid(tint):
		return Color.html(tint).srgb_to_linear()
	return fallback


## Asphalt fill for pavement / asphalt islands. Deliberately a fresh
## ShaderMaterial (never a shared _road_mat instance): no lanes/edge paint,
## no tire wear, no gutter. World-space grain makes it blend with ribbons.
func _asphalt_surface_mat(tint: String) -> ShaderMaterial:
	var key := "asphalt|" + tint
	if _surface_mats.has(key):
		return _surface_mats[key]
	var m := ShaderMaterial.new()
	m.shader = ASPHALT_SHADER
	QualitySettings.shade(m)
	m.set_shader_parameter("road_width", 100000.0)
	m.set_shader_parameter("lane_count", 1)
	m.set_shader_parameter("center_style", 2)
	m.set_shader_parameter("tire_wear", 0.0)
	m.set_shader_parameter("shoulder", 0.0)
	if tint != "" and Color.html_is_valid(tint):
		var base := Color.html(tint).srgb_to_linear()
		m.set_shader_parameter("asphalt_base", Vector3(base.r, base.g, base.b))
		m.set_shader_parameter("asphalt_dark",
			Vector3(base.r * 0.44, base.g * 0.44, base.b * 0.44))
		m.set_shader_parameter("asphalt_light",
			Vector3(base.r * 1.53, base.g * 1.53, base.b * 1.53))
	_surface_mats[key] = m
	return m


## Concrete fill for pavement / concrete islands (jointed sidewalk pour).
func _concrete_surface_mat(tint: String) -> ShaderMaterial:
	var key := "concrete|" + tint
	if _surface_mats.has(key):
		return _surface_mats[key]
	var m := ShaderMaterial.new()
	m.shader = SIDEWALK_SHADER
	QualitySettings.shade(m)
	m.set_shader_parameter("show_joints", true)
	if tint != "" and Color.html_is_valid(tint):
		var base := Color.html(tint).srgb_to_linear()
		m.set_shader_parameter("concrete_base", Vector3(base.r, base.g, base.b))
		m.set_shader_parameter("concrete_dark",
			Vector3(base.r * 0.625, base.g * 0.625, base.b * 0.625))
		m.set_shader_parameter("concrete_light",
			Vector3(base.r * 1.4, base.g * 1.4, base.b * 1.4))
	_surface_mats[key] = m
	return m


## Grass fill for pavement / grass islands.
func _grass_surface_mat(tint: String) -> ShaderMaterial:
	var key := "grass|" + tint
	if _surface_mats.has(key):
		return _surface_mats[key]
	var m := ShaderMaterial.new()
	m.shader = GRASS_SHADER
	QualitySettings.shade(m)
	if tint != "" and Color.html_is_valid(tint):
		var base := Color.html(tint).srgb_to_linear()
		m.set_shader_parameter("grass_base", Vector3(base.r, base.g, base.b))
	_surface_mats[key] = m
	return m


func _pavement_mat(material: String, tint: String) -> Material:
	match material:
		"concrete":
			return _concrete_surface_mat(tint)
		"brick":
			return _floor_paver_mat()
		"grass":
			return _grass_surface_mat(tint)
		"gravel":
			var c := Color.html(tint) if tint != "" \
				and Color.html_is_valid(tint) else GRAVEL_DEFAULT_COLOR
			return _flat_mat(c, 1.0)
		_:
			return _asphalt_surface_mat(tint)


func _island_top_mat(surface: String, color: String) -> Material:
	match surface:
		"brick":
			return _floor_paver_mat()
		"grass":
			return _grass_surface_mat(color)
		"asphalt":
			return _asphalt_surface_mat(color)
		_:
			return _concrete_surface_mat(color)


func _island_curb_mat(surface: String, color: String) -> Material:
	# Curbs read as a concrete edge even under a brick/grass top.
	if surface == "asphalt":
		return _asphalt_surface_mat(color)
	return _concrete_roof_mat()


## Per-object vertex colour for the one shared paver material (brick fills).
func _surface_vertex_color(material: String, tint: String) -> Color:
	if material == "brick":
		if tint != "" and Color.html_is_valid(tint):
			return Color.html(tint)
		return BRICK_DEFAULT_COLOR
	return Color.WHITE


func _pavement_y(i: int) -> float:
	return PAVEMENT_Y_BASE + minf(float(i) * PAVEMENT_Y_STEP,
		PAVEMENT_STACK_MAX)


func _island_y(i: int) -> float:
	return ISLAND_Y_BASE + minf(float(i) * ISLAND_Y_STEP, ISLAND_STACK_MAX)


func _island_surface_y(i: int, d: Dictionary) -> float:
	if String(d.get("curb", "vertical")) == "flush":
		return ROAD_Y_BASE + 0.5 * MAP_SCALE
	return _island_y(i)


func _shore_band(parent: Node3D, poly: PackedVector2Array, width: float, y: float, mat: Material) -> void:
	# Closed mitered ribbon centered on the polygon edge: one flat strip
	# whose UV.x runs 0 (sand/outer) to 1 (grass/inner) so
	# shore_blend.gdshader can cross-fade across the seam. Same miter
	# joints as _ribbon (no cut corners, no spike flaps); winding matches
	# _ribbon so faces point +Y.
	if poly.size() < 3:
		return
	var n := poly.size()
	var hw := width * 0.5
	# Per-edge tangents (edge i: poly[i] -> poly[i+1]).
	var tang: Array = []
	for i in range(n):
		var d: Vector2 = poly[(i + 1) % n] - poly[i]
		if d.length() < 0.001:
			d = Vector2.RIGHT
		tang.append(d.normalized())
	# Which side is grass? Probe the middle of edge 0: the side whose
	# +200px probe lands inside the polygon is the inner (grass) side.
	var e0t: Vector2 = tang[0]
	var e0n := Vector2(-e0t.y, e0t.x)
	var mid := (poly[0] + poly[1 % n]) * 0.5
	var plus_is_inside := Geometry2D.is_point_in_polygon(mid + e0n * 200.0 * MAP_SCALE, poly)
	# Cumulative center-line distance for the along-ribbon UV.
	var dists := PackedFloat32Array()
	dists.append(0.0)
	for i in range(1, n):
		dists.append(dists[i - 1] + poly[i].distance_to(poly[i - 1]))
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	for i in range(n):
		var p := poly[i]
		var t_in: Vector2 = tang[(i - 1 + n) % n]
		var t_out: Vector2 = tang[i]
		var n_in := Vector2(-t_in.y, t_in.x)
		var n_out := Vector2(-t_out.y, t_out.x)
		var m: Vector2 = n_in + n_out
		var off: Vector2
		if m.length() < 0.15:
			off = n_out # doubling back: butt cap instead of a spike
		else:
			var mn := m.normalized()
			var denom: float = maxf(mn.dot(n_in), 0.15)
			off = mn * minf(1.0 / denom, 3.0)
		var minus := Vector3(p.x - off.x * hw, y, p.y - off.y * hw)
		var plus := Vector3(p.x + off.x * hw, y, p.y + off.y * hw)
		verts.append(minus)
		verts.append(plus)
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		var along := dists[i] / (400.0 * MAP_SCALE)
		# Emission order stays [minus, plus] so the winding below faces
		# +Y; only the UV.x assignment flips so 0 = sand, 1 = grass.
		var uv_minus := 0.0 if plus_is_inside else 1.0
		var uv_plus := 1.0 if plus_is_inside else 0.0
		uvs.append(Vector2(uv_minus, along))
		uvs.append(Vector2(uv_plus, along))
		uv2s.append(Vector2(-width * 0.5, dists[i]))
		uv2s.append(Vector2(width * 0.5, dists[i]))
	for i in range(n):
		var j := (i + 1) % n
		var b := i * 2
		var c := j * 2
		idx.append_array([b, c, b + 1, b + 1, c, c + 1])
	# One blend band for the whole shoreline; batched like the caps.
	_emit_batch(mat, false, verts, normals, uvs, uv2s,
		PackedColorArray(), idx)


func _wall_poly(parent: Node3D, poly: PackedVector2Array, y_top: float, y_bottom: float,
		mat: Material, col: Color = Color.WHITE) -> void:
	# Vertical skirt around the polygon so the slab has thickness down
	# into the water. Outward normals for correct sun shading.
	if poly.size() < 2:
		return
	# SVG path order is clockwise in Y-down 2D: exterior lies to the
	# right of each directed edge (positive shoelace sum below).
	var signed := 0.0
	for k in range(poly.size()):
		var p := poly[k]
		var q := poly[(k + 1) % poly.size()]
		signed += (q.x - p.x) * (q.y + p.y)
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var idx := PackedInt32Array()
	for i in range(poly.size()):
		var a := poly[i]
		var b := poly[(i + 1) % poly.size()]
		var edge := b - a
		var n2 := Vector2(-edge.y, edge.x)
		if n2.length() < 0.001:
			continue
		n2 = n2.normalized()
		if signed < 0.0:
			n2 = -n2 # CCW: exterior is to the left
		var base := verts.size()
		verts.append(Vector3(a.x, y_top, a.y))
		verts.append(Vector3(b.x, y_top, b.y))
		verts.append(Vector3(b.x, y_bottom, b.y))
		verts.append(Vector3(a.x, y_bottom, a.y))
		var n3 := Vector3(n2.x, 0.0, n2.y)
		for k in range(4):
			normals.append(n3)
		# Winding must match the outward normal: the order below faces
		# outward only for CCW outlines (signed < 0). CW outlines need
		# the mirror order, otherwise walls render inside-out (visible
		# from behind, culled from the front).
		if signed > 0.0:
			idx.append_array([base, base + 1, base + 2, base, base + 2, base + 3])
		else:
			idx.append_array([base, base + 2, base + 1, base, base + 3, base + 2])
	# Skirt walls cast (thin shadow line on the grass); batched per material.
	var cols := PackedColorArray()
	if _wants_vertex_color(mat):
		cols.resize(verts.size())
		cols.fill(col)
	_emit_batch(mat, true, verts, normals,
		PackedVector2Array(), PackedVector2Array(), cols, idx)


func _road_mat(width: float, lanes: int = 2, center_idx: int = 1,
		median_half: float = 0.0, parking: float = 0.0) -> ShaderMaterial:
	# Genuine asphalt: one shared procedural shader, cached per road
	# width + lane config so lane/edge markings keep a constant pixel size.
	# Grain itself is world-scale (see _ribbon UV2), so it never stretches.
	var key := "%d|%d|%d|%d|%d" % [int(round(width)), lanes, center_idx,
		int(round(median_half)), int(round(parking))]
	if _road_mats.has(key):
		return _road_mats[key]
	var m := ShaderMaterial.new()
	m.shader = ASPHALT_SHADER
	QualitySettings.shade(m)
	m.set_shader_parameter("road_width", width)
	m.set_shader_parameter("lane_count", lanes)
	m.set_shader_parameter("center_style", center_idx)
	m.set_shader_parameter("median_half", median_half)
	# Parallel-parking bay per curb (0 = ordinary curbside travel lane). Lane
	# paint and tire wear are laid out inside width - 2 * parking.
	m.set_shader_parameter("parking_w", parking)
	# Unpainted shoulder outside the authored width (gutter placement only:
	# lane/edge paint still uses `road_width`).
	m.set_shader_parameter("shoulder", ROAD_SHOULDER)
	_road_mats[key] = m
	return m


static func center_style_idx(center: String) -> int:
	match center:
		"double_yellow":
			return 0
		"none":
			return 2
		_: # "dashed_white" + unknown
			return 1


func _dist2_point_to_polyline(p: Vector2, pts: PackedVector2Array) -> float:
	# Squared shortest distance (no sqrt per segment; single sqrt by the
	# caller only when inside the fade band).
	if pts.is_empty():
		return 1e20
	if pts.size() == 1:
		return p.distance_squared_to(pts[0])
	var best := 1e20
	for i in range(pts.size() - 1):
		var q := Geometry2D.get_closest_point_to_segment(p, pts[i], pts[i + 1])
		best = minf(best, p.distance_squared_to(q))
	return best


# Chunk size for paint-mask acceleration (segments per chunk). 8 keeps
# chunk AABBs tight (~480px at 60px sampling) so per-vertex checks skip
# ~7/8 of a nearby road's segments with cheap float compares instead of
# native closest-point calls. Same exact distances, far fewer calls.
# Packed chunk storage (no per-chunk Dictionaries in the hot loop):
# {min: PackedVector2Array, max: PackedVector2Array,
#  start: PackedInt32Array, end: PackedInt32Array,
#  grid: Dictionary (Vector2i -> PackedInt32Array chunk indices)}.
# The grid is what keeps long avenues cheap: a paint point only touches
# the handful of chunks around it instead of walking every chunk of a
# 10 000px road (the old linear scan was ~158 chunk compares per mask
# call on the procedural island, i.e. the single biggest load cost).
const PAINT_CHUNK_SEGS := 8
const PAINT_CHUNK_CELL := 1200.0 * MAP_SCALE


func _build_paint_chunks(pts: PackedVector2Array) -> Dictionary:
	# Per-road chunk bounds for _marking_keep, built once per rebuild.
	# Chunk i covers segments [start[i], end[i]) with AABB min[i]..max[i].
	var cmin := PackedVector2Array()
	var cmax := PackedVector2Array()
	var cstart := PackedInt32Array()
	var cend := PackedInt32Array()
	if pts.size() >= 2:
		var i := 0
		while i < pts.size() - 1:
			var e := mini(i + PAINT_CHUNK_SEGS, pts.size() - 1)
			var mn := pts[i]
			var mx := pts[i]
			for k in range(i + 1, e + 1):
				var q := pts[k]
				if q.x < mn.x:
					mn.x = q.x
				if q.y < mn.y:
					mn.y = q.y
				if q.x > mx.x:
					mx.x = q.x
				if q.y > mx.y:
					mx.y = q.y
			cmin.append(mn)
			cmax.append(mx)
			cstart.append(i)
			cend.append(e)
			i = e
	# Spatial grid over the chunk AABBs (see PAINT_CHUNK_CELL). Built from
	# the min/max we already have, so it costs one extra pass here and
	# saves the per-mask full scan of every chunk on long roads.
	var grid := {}
	for ci in range(cmin.size()):
		var r := Rect2(cmin[ci], cmax[ci] - cmin[ci])
		var x0 := int(floor(r.position.x / PAINT_CHUNK_CELL))
		var y0 := int(floor(r.position.y / PAINT_CHUNK_CELL))
		var x1 := int(floor((r.position.x + r.size.x) / PAINT_CHUNK_CELL))
		var y1 := int(floor((r.position.y + r.size.y) / PAINT_CHUNK_CELL))
		for cx in range(x0, x1 + 1):
			for cy in range(y0, y1 + 1):
				var key := Vector2i(cx, cy)
				if not grid.has(key):
					grid[key] = []
				(grid[key] as Array).append(ci)
	return {"min": cmin, "max": cmax, "start": cstart, "end": cend,
		"grid": grid}


func _dist2_point_to_chunks(p: Vector2, pts: PackedVector2Array,
		ch: Dictionary, reach: float, stop_at: float = 0.0) -> float:
	# Squared distance to a chunked polyline, visiting only the chunks whose
	# grid cell overlaps the query disc (p +/- reach), then skipping any
	# chunk AABB farther than the best segment distance found so far.
	# The skip uses the TRUE AABB distance (not the disc reach): reach only
	# bounds which chunks are worth visiting, while `best` is the exact
	# nearest segment so far, so a chunk whose box is farther than `best`
	# cannot contain a closer point. The old test grew the box by `reach`
	# (~800px) before comparing to `best`, which almost never skipped and
	# made near-junction masks scan most of the crossing road (8.5M segment
	# tests on the default island).
	# `stop_at`: when > 0, return as soon as a segment is at least that
	# close. Paint/sidewalk masks only care whether the point is inside the
	# other corridor (distance <= half), so finding one segment there is
	# enough and the remaining chunks need not be scanned.
	# Bit-identical to _dist2_point_to_polyline: skipped chunks cannot
	# contain a point within reach, and scanned chunks test every segment.
	var cmin: PackedVector2Array = ch["min"]
	var cmax: PackedVector2Array = ch["max"]
	var cstart: PackedInt32Array = ch["start"]
	var cend: PackedInt32Array = ch["end"]
	var grid: Dictionary = ch["grid"]
	var best := 1e20
	var x0 := int(floor((p.x - reach) / PAINT_CHUNK_CELL))
	var y0 := int(floor((p.y - reach) / PAINT_CHUNK_CELL))
	var x1 := int(floor((p.x + reach) / PAINT_CHUNK_CELL))
	var y1 := int(floor((p.y + reach) / PAINT_CHUNK_CELL))
	for cx in range(x0, x1 + 1):
		for cy in range(y0, y1 + 1):
			var cell: Variant = grid.get(Vector2i(cx, cy))
			if cell == null:
				continue
			for ci in (cell as Array):
				var mn := cmin[ci]
				var mx := cmax[ci]
				var dx := 0.0
				if p.x < mn.x:
					dx = mn.x - p.x
				elif p.x > mx.x:
					dx = p.x - mx.x
				var dy := 0.0
				if p.y < mn.y:
					dy = mn.y - p.y
				elif p.y > mx.y:
					dy = p.y - mx.y
				if dx * dx + dy * dy >= best:
					continue
				# Native closest-point call: inlining the math in GDScript
				# measured 3.3x slower (512 vs 156 us per 1000 segments), so
				# keep Geometry2D and only trim the surrounding work.
				for k in range(cstart[ci], cend[ci]):
					var q := Geometry2D.get_closest_point_to_segment(
						p, pts[k], pts[k + 1])
					var ddx := p.x - q.x
					var ddy := p.y - q.y
					var d2 := ddx * ddx + ddy * ddy
					if d2 < best:
						best = d2
						if best <= 0.0 or (stop_at > 0.0 and best <= stop_at):
							return best
	return best


func _collect_mask_roads(p: Vector2, others: Array, margin: float) -> Array:
	# Hoist the per-point broadphase out of the three (or five) mask tests
	# a row performs: a road can only affect this row if its grown AABB is
	# within `margin` of p (margin covers the paint/curb/band offsets).
	# The individual _marking_keep calls still apply their exact 0px/`
	# inflate` bounds test, so the result is identical to passing every
	# incident road — this only stops the same far-away roads being
	# rejected three times.
	var out := _mask_road_buf
	out.clear()
	for o in others:
		var b: Rect2 = (o as Dictionary)["bounds"]
		if p.x < b.position.x - margin \
				or p.x > b.position.x + b.size.x + margin \
				or p.y < b.position.y - margin \
				or p.y > b.position.y + b.size.y + margin:
			continue
		out.append(o)
	return out


func _marking_keep(p: Vector2, others: Array, fade: float,
		inflate: float = 0.0, flat_caps: bool = false) -> float:
	# Keep factor for a paint point p (0 = inside another road's asphalt,
	# 1 = clear of every other road, smooth ramp over `fade` px outside).
	# `others` entries are {pts, width, half, bounds, chunks}; bounds is
	# the other polyline's AABB grown by half-width + fade so far-away
	# pairs skip the segment loop entirely. Chunks (packed AABBs built by
	# _build_road_ribbons) skip ~7/8 of the remaining segments with float
	# compares — same exact distances as the legacy full scan.
	# `inflate` grows (or, when negative, shrinks) the corridor for callers
	# that need a deliberate overlap rather than an exact edge cut.
	# `flat_caps` replaces the capsule end caps with the real butt ends:
	# ribbons stop on a straight cross-section, so a road that ends just
	# past a crossing centerline must not erase the crossing road's far
	# sidewalk even though the capsule cap reached it.
	var keep := 1.0
	for o in others:
		var od := o as Dictionary
		var b: Rect2 = od["bounds"]
		# Inlined Rect2.grow(inflate).has_point(p): the mask pass calls this
		# ~124k times per build, and grow() allocated a Rect2 every call.
		if inflate > 0.0:
			if p.x < b.position.x - inflate \
					or p.x > b.position.x + b.size.x + inflate \
					or p.y < b.position.y - inflate \
					or p.y > b.position.y + b.size.y + inflate:
				continue
		elif not b.has_point(p):
			continue
		var opts: PackedVector2Array = od["pts"]
		if opts.is_empty():
			continue
		var half := maxf(float(od["half"]) + inflate, 0.0)
		var reach := half + fade
		if reach <= 0.0:
			continue
		if flat_caps:
			# Ribbons end on a straight cross-section (see _ribbon). The
			# capsule distance below treats the clamped end point as a
			# semicircular cap, which is deliberate for paint masking of
			# split roads meeting end-to-end but wrong for a T-junction stub
			# that stops just past the crossing centerline: its cap would
			# erase the crossing road's far sidewalk even though only grass
			# lies beyond the butt end. Reject points beyond either end
			# plane within the cap radius so only real asphalt counts.
			var on := opts.size()
			if on >= 2 and opts[0].distance_to(opts[on - 1]) >= 2.0:
				var reach2 := reach * reach
				var ed := opts[on - 1] - opts[on - 2]
				var eoff := p - opts[on - 1]
				if ed.length_squared() > 0.000001 and eoff.dot(ed) > 0.0 \
						and eoff.length_squared() <= reach2:
					continue
				var sd := opts[1] - opts[0]
				var soff := p - opts[0]
				if sd.length_squared() > 0.000001 and soff.dot(sd) < 0.0 \
						and soff.length_squared() <= reach2:
					continue
		var ch: Dictionary = od["chunks"]
		var d2 := _dist2_point_to_chunks(p, opts, ch, reach, half * half)
		if d2 >= reach * reach:
			continue
		var d := sqrt(d2) - half
		if d <= 0.0:
			return 0.0
		elif d < fade:
			var t := d / fade
			t = t * t * (3.0 - 2.0 * t) # smoothstep: soft transverse cut
			keep = minf(keep, t)
			if keep <= 0.01:
				return 0.0
	return keep


func _poly_bounds_grown(pts: PackedVector2Array, grow: float) -> Rect2:
	if pts.is_empty():
		return Rect2()
	var r := Rect2(pts[0], Vector2.ZERO)
	for q in pts:
		r = r.expand(q)
	return r.grow(grow)


## Centerline cleanup moved to CityLayout.clean_road_path() so every 3D
## pass rebuilds from the same path as the visual ribbons.
func _clean_road_path(pts: PackedVector2Array, width: float,
		extra: float = 0.0) -> PackedVector2Array:
	return CityLayout.clean_road_path(pts, width, extra)


func _curb_from_rows(parent: Node3D, rows: Array, lateral_offset: float, half: float, y_top: float, y_bottom: float, mat: Material, closed: bool = false, loop_total: float = 0.0, left_keep: Array = [], right_keep: Array = []) -> void:
	# Vertical curb skirts along both edges of a round-join strip.
	# Built from the SAME fan rows as the top surface so curb and slab
	# edges meet exactly even through tight fans (the old separate miter
	# recompute diverged on curves, leaving gaps / spikes).
	# `left_keep`/`right_keep` suppress curb segments whose edge lies
	# inside another road's asphalt at a junction (the higher ribbon's
	# skirt used to cut a dark diagonal line across the lower street).
	# Batched: one mesh per curb color for the whole map.
	if mat == null or rows.size() < 2:
		return
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var idx := PackedInt32Array()
	var nrows := rows.size()
	for ri in range(nrows):
		var rd: Dictionary = rows[ri]
		var p: Vector2 = rd["c"]
		var u: Vector2 = rd["u"]
		var center := p + u * lateral_offset
		var left_top := Vector3(center.x - u.x * half, y_top, center.y - u.y * half)
		var left_bot := Vector3(center.x - u.x * half, y_bottom, center.y - u.y * half)
		var right_top := Vector3(center.x + u.x * half, y_top, center.y + u.y * half)
		var right_bot := Vector3(center.x + u.x * half, y_bottom, center.y + u.y * half)
		var base := verts.size()
		# Direct appends beat append_array([...]) here: the latter builds a
		# throwaway Array per row (measured ~3.7x slower for six indices).
		verts.append(left_top)
		verts.append(left_bot)
		verts.append(right_top)
		verts.append(right_bot)
		var ln := Vector3(-u.x, 0.0, -u.y)
		var rn := Vector3(u.x, 0.0, u.y)
		normals.append(ln)
		normals.append(ln)
		normals.append(rn)
		normals.append(rn)
		var lk := left_keep.is_empty() or (ri < left_keep.size() and bool(left_keep[ri]))
		var rk := right_keep.is_empty() or (ri < right_keep.size() and bool(right_keep[ri]))
		var lprev := left_keep.is_empty() or (ri > 0 and bool(left_keep[ri - 1]))
		var rprev := right_keep.is_empty() or (ri > 0 and bool(right_keep[ri - 1]))
		if base > 0:
			if lk and lprev:
				idx.append(base - 4)
				idx.append(base - 3)
				idx.append(base)
				idx.append(base)
				idx.append(base - 3)
				idx.append(base + 1)
			if rk and rprev:
				idx.append(base - 2)
				idx.append(base + 2)
				idx.append(base - 1)
				idx.append(base - 1)
				idx.append(base + 2)
				idx.append(base + 3)
	if closed and loop_total > 0.0:
		# Close the loop back to the first cross-section (no butt-cap gap).
		var base2 := verts.size()
		verts.append(verts[0])
		verts.append(verts[1])
		verts.append(verts[2])
		verts.append(verts[3])
		normals.append(normals[0])
		normals.append(normals[1])
		normals.append(normals[2])
		normals.append(normals[3])
		var lk2 := left_keep.is_empty() or bool(left_keep[0]) \
			or bool(left_keep[nrows - 1])
		var rk2 := right_keep.is_empty() or bool(right_keep[0]) \
			or bool(right_keep[nrows - 1])
		if lk2:
			idx.append(base2 - 4)
			idx.append(base2 - 3)
			idx.append(base2)
			idx.append(base2)
			idx.append(base2 - 3)
			idx.append(base2 + 1)
		if rk2:
			idx.append(base2 - 2)
			idx.append(base2 + 2)
			idx.append(base2 - 1)
			idx.append(base2 - 1)
			idx.append(base2 + 2)
			idx.append(base2 + 3)
	_emit_batch(mat, true, verts, normals,
		PackedVector2Array(), PackedVector2Array(), PackedColorArray(), idx)


func _ribbon(parent: Node3D, pts: PackedVector2Array, width: float, y: float, mat: Material, others: Array = [], cpath: PackedVector2Array = PackedVector2Array(), jpos: PackedVector2Array = PackedVector2Array(), jhalf: PackedFloat32Array = PackedFloat32Array(), rows_cache: Array = [], parking: float = 0.0, surface_maskers: Array = []) -> void:
	# Flat triangle-strip ribbon following the sampled road center line.
	# Receive-only for shadows: tower/prop shadows land on the asphalt,
	# but the ribbon top itself never casts (a flat strip hovering just
	# over the grass would self-acne and throw a bogus offset shadow
	# below). Elevation now reads via the raised sidewalk curb; the road's
	# own skirt sinks below the grass but still casts on bridge decks.
	#
	# Joints use ROUND joins (fan via _island_rows, 12deg steps): on a
	# wide road through a tight corner the old clamped-miter cross-sections
	# overshot the inner corner and double-covered the same coplanar area
	# (Z-fighting shimmer) while the outer edge went polygonal. The fan
	# keeps unit-width cross-sections turning around the joint instead.
	# Fold-zone decimation in _clean_road_path still jumps straight from
	# outside the fold zone to the joint on near-hairpins.
	#
	# Junction-aware markings: each vertex carries a COLOR mask that the
	# asphalt shader multiplies into the paint (R = this side's outer
	# edge-line keep, G = center-dash keep). Masks are evaluated at the
	# paint-line positions against every *other* road's ribbon, so outer
	# white lines stop at intersection borders instead of following their
	# own road straight through the crossing. Asphalt itself still overlaps
	# (junction = overlapping asphalt, always exactly the road color).
	# `others` = [{pts, width, bounds}] for the other roads; empty means
	# "no junctions", i.e. the legacy always-paint behavior.
	# `cpath` is the pre-cleaned centerline from _build_road_ribbons (same
	# path the sidewalks use); when empty the ribbon cleans `pts` itself.
	# Roads stay perfectly straight and constant-width through junctions
	# (no bellmouth widening): corner rounding is handled separately by
	# asphalt fillets growing into the grass quadrants (see _build_junction_fillets).
	if pts.size() < 2:
		return
	var path := cpath if cpath.size() >= 2 else _clean_road_path(pts, width)
	if path.size() < 2:
		return
	var hw := width * 0.5
	# The ribbon grows outward past the authored width; the shader keeps
	# lane/edge geometry on `road_width` (authored) and treats this band as
	# unpainted shoulder (uniform `shoulder` only moves the gutter).
	var asphalt_hw := hw + ROAD_SHOULDER
	var closed_path := path.size() >= 4 \
		and path[0].distance_to(path[path.size() - 1]) < 2.0
	var loop_total := 0.0
	if closed_path:
		for i in range(path.size() - 1):
			loop_total += path[i].distance_to(path[i + 1])
	# Reuse the cached round-join rows when the caller passes them (the
	# ribbon + sidewalks share one cpath per road); else compute.
	var rows: Array = rows_cache if rows_cache.size() >= 2 \
		else (_island_rows(path) as Dictionary)["rows"]
	if rows.size() < 2:
		return
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var cols := PackedColorArray()
	var idx := PackedInt32Array()
	# Paint-line lateral offset: the shader draws outer lines EDGE_INSET
	# inside the travel carriageway (`road_width - 2 * parking`), so masks
	# are evaluated there (not at the authored half-width) to stop the white
	# paint exactly at crossing asphalt on parking streets too.
	var paint_hw := maxf(hw - parking - EDGE_INSET, 0.0)
	var has_junctions := not others.is_empty()
	# Pavement polygons are mask sources: paint/curb detail must run near
	# them even when the road has no crossing (a lot entrance mid-block).
	var surface_reach := CityLayout.SURFACE_MASK_FADE + paint_hw
	# Junction prefilter: paint masks only change near a same-layer
	# junction or merge nose (overlapping asphalt away from any crossing
	# is either hidden under the top ribbon or coincident
	# dual-carriageway paint, both pixel-identical unmasked).
	# `jpos/jhalf` are the nearby same-layer junction discs PLUS merge
	# noses for this road (built by _build_road_ribbons; a merge nose
	# carries radius host-half + join-half so the whole gore scans). Vertices
	# farther than jhalf + fade + paint_hw from every junction keep full
	# paint without scanning any other roads — same exact result for all
	# far vertices, ~7/8 of the work skipped in dense Detroit.
	var jn := jpos.size()
	var jreach := 0.0
	if has_junctions and jn > 0:
		jreach = maxf(EDGE_MASK_FADE, CENTER_MASK_FADE) + paint_hw
	var curb_l: Array = []
	var curb_r: Array = []
	for r in rows:
		var rd: Dictionary = r
		var p: Vector2 = rd["c"]
		var off: Vector2 = rd["u"]
		var along: float = rd["along"]
		verts.append(Vector3(p.x - off.x * asphalt_hw, y, p.y - off.y * asphalt_hw))
		verts.append(Vector3(p.x + off.x * asphalt_hw, y, p.y + off.y * asphalt_hw))
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		# UV.x: 0/1 across (spare). UV2: world-scale pixels
		# (lateral -(w/2+shoulder)..+(w/2+shoulder), along) so aggregate
		# texels stay square on any road width and markings keep pixel
		# sizes. The shader's `road_width` stays authored, so the shoulder
		# sits outside the lane/paint geometry.
		uvs.append(Vector2(0.0, along / (400.0 * MAP_SCALE)))
		uvs.append(Vector2(1.0, along / (400.0 * MAP_SCALE)))
		uv2s.append(Vector2(-asphalt_hw, along))
		uv2s.append(Vector2(asphalt_hw, along))
		# Per-side junction masks. Left/right paint points are tested
		# independently so a T-junction gaps only the joining side while
		# the opposite outer line runs continuous; the center dash gaps
		# wherever the center sits on crossing asphalt. Round-join fans
		# emit several rows around one joint, so the mask ramp is sampled
		# per-fan-step instead of lerped across a 120px chord (which cut
		# paint diagonally).
		var lcurb := true
		var rcurb := true
		var use_masks := has_junctions or not surface_maskers.is_empty()
		if use_masks:
			var need_detail := false
			if has_junctions:
				if jn > 0:
					for k in range(jn):
						var dx := p.x - jpos[k].x
						var dy := p.y - jpos[k].y
						var rr := jhalf[k] + jreach
						if dx * dx + dy * dy <= rr * rr:
							need_detail = true
							break
				else:
					need_detail = true
			if not surface_maskers.is_empty():
				for sm in surface_maskers:
					if (sm["bounds"] as Rect2).grow(surface_reach).has_point(p):
						need_detail = true
						break
			var left_keep := 1.0
			var right_keep := 1.0
			var center_keep := 1.0
			if need_detail:
				var left_paint := p - off * paint_hw
				var right_paint := p + off * paint_hw
				if has_junctions:
					var near_roads := _collect_mask_roads(p, others, hw)
					left_keep = _marking_keep(left_paint, near_roads, EDGE_MASK_FADE)
					right_keep = _marking_keep(right_paint, near_roads, EDGE_MASK_FADE)
					center_keep = _marking_keep(p, near_roads, CENTER_MASK_FADE)
					# Hide curb walls that would cross another road's asphalt.
					# The curb sits EDGE_INSET + ROAD_SHOULDER outside the paint
					# line, i.e. closer to the crossing road on approach: paint
					# can still be fully clear while the outboard lip has already
					# entered the crossing asphalt. Test it whenever near a
					# junction instead of gating on the paint fade.
					lcurb = _marking_keep(p - off * asphalt_hw, near_roads,
						0.0) > 0.5
					rcurb = _marking_keep(p + off * asphalt_hw, near_roads,
						0.0) > 0.5
				# A pavement polygon opens the auto edge paint and the curb
				# wall at the overlap, and owns the visible surface there.
				if not surface_maskers.is_empty():
					left_keep = minf(left_keep, CityLayout.surface_keep(
						left_paint, surface_maskers, CityLayout.SURFACE_MASK_FADE))
					right_keep = minf(right_keep, CityLayout.surface_keep(
						right_paint, surface_maskers, CityLayout.SURFACE_MASK_FADE))
					center_keep = minf(center_keep, CityLayout.surface_keep(
						p, surface_maskers, CityLayout.SURFACE_MASK_FADE))
					lcurb = lcurb and CityLayout.surface_keep(
						p - off * asphalt_hw, surface_maskers, 0.0) > 0.5
					rcurb = rcurb and CityLayout.surface_keep(
						p + off * asphalt_hw, surface_maskers, 0.0) > 0.5
			cols.append(Color(left_keep, center_keep, 0.0, 1.0))
			cols.append(Color(right_keep, center_keep, 0.0, 1.0))
		else:
			cols.append(Color.WHITE)
			cols.append(Color.WHITE)
		curb_l.append(lcurb)
		curb_r.append(rcurb)
		var b := verts.size()
		if b > 2:
			# Same winding as before: front faces point UP (+Y). Direct
			# appends: append_array([...]) allocates a throwaway Array per
			# row and measured ~3.7x slower for the same six indices.
			idx.append(b - 4)
			idx.append(b - 2)
			idx.append(b - 3)
			idx.append(b - 3)
			idx.append(b - 2)
			idx.append(b - 1)
	if closed_path and loop_total > 0.0:
		# Closing cross-section (duplicate of row 0 at the loop's total
		# arclength) and the quad that connects the last row to it.
		var b2 := verts.size()
		verts.append(verts[0])
		verts.append(verts[1])
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		uvs.append(Vector2(uvs[0].x, loop_total / (400.0 * MAP_SCALE)))
		uvs.append(Vector2(uvs[1].x, loop_total / (400.0 * MAP_SCALE)))
		uv2s.append(Vector2(uv2s[0].x, loop_total))
		uv2s.append(Vector2(uv2s[1].x, loop_total))
		if cols.size() >= 2:
			cols.append(cols[0])
			cols.append(cols[1])
		idx.append(b2 - 2)
		idx.append(b2)
		idx.append(b2 - 1)
		idx.append(b2 - 1)
		idx.append(b2)
		idx.append(b2 + 1)
	# Asphalt tops are receive-only (never cast); curb skirts still cast for
	# stacked (bridge) decks. Both land in their shared buckets.
	_emit_batch(mat, false, verts, normals, uvs, uv2s, cols, idx)
	_curb_from_rows(parent, rows, 0.0, asphalt_hw, y, y - ROAD_CURB_DROP, _flat_mat(ROAD_CURB_COLOR, 0.95), closed_path, loop_total, curb_l, curb_r)


func _ribbon_curb(parent: Node3D, path: PackedVector2Array, width: float, y_top: float, y_bottom: float) -> void:
	# Vertical curb skirts along both ribbon edges. On grade the asphalt is
	# flush with the ground, so this drop is mostly hidden below the grass;
	# on a bridge deck it gives the deck a visible edge. Outward normals
	# give a darker curb read; walls cast a thin shadow.
	# Round-join version: builds from the same fan rows as _ribbon.
	if path.size() < 2:
		return
	var rows: Array = (_island_rows(path) as Dictionary)["rows"]
	if rows.size() < 2:
		return
	_curb_from_rows(parent, rows, 0.0, width * 0.5, y_top, y_bottom, _flat_mat(ROAD_CURB_COLOR, 0.95))


func _eff_road_step(count: int) -> float:
	# Quantized sublevel lift: ROAD_SUBLEVELS bands inside ROAD_STACK_BUDGET
	# (0.5px apart) cycled by road index. Small maps (<16 roads) keep the
	# legacy 2px steps; huge imports get stable, resolvable separation
	# instead of a 0.003px collapse that z-fights everywhere.
	if count <= 1:
		return ROAD_Y_STEP
	if count <= ROAD_SUBLEVELS:
		return minf(ROAD_Y_STEP, ROAD_STACK_BUDGET / float(maxi(count - 1, 1)))
	return ROAD_STACK_BUDGET / float(ROAD_SUBLEVELS)


func _road_y(i: int, count: int, layer: int = 0) -> float:
	# Final asphalt Y for road i: flush grade base + quantized sublevel +
	# layer band.
	return ROAD_Y_BASE + float(i % ROAD_SUBLEVELS) * _eff_road_step(count) \
		+ float(layer) * LAYER_Y_STEP


func _sidewalk_y(i: int, count: int, layer: int = 0) -> float:
	# Sidewalks are the raised layer: same layer band, quantized to the
	# same sublevels so overlapping corner slabs never Z-fight. The stack
	# grows at half the road rate, so even the shortest curb stays above
	# every road sublevel.
	return SIDEWALK_Y + float(i % ROAD_SUBLEVELS) \
		* _eff_road_step(count) * 0.5 + float(layer) * LAYER_Y_STEP


# ------------------------------------------------- rounded intersection corners
# Real intersections keep straight, constant-width legs; only the outer
# corner where two road edges meet is rounded with a curb radius. This
# section derives per-junction incident arms (for corner geometry) and
# builds asphalt fillets growing into the grass quadrants plus curb
# skirts along the arcs, so the visible asphalt edge is smooth while the
# crossing interior stays a sharp overlapping square.

func _junction_arms(polys: Array, junctions: Array) -> Array:
	# Per junction: {pos, half, arms: [{dir (outward unit), half, road}]}.
	# A road passing through contributes TWO arms (+/- tangent); a road
	# ending at the junction contributes ONE. The cheap corridor broadphase
	# is followed by an authored-centerline incidence test below: a junction
	# stamped by a segment crossing belongs only to the roads that cross there.
	var out: Array = []
	if junctions.is_empty() or polys.is_empty():
		for j in junctions:
			out.append({"pos": (j as Dictionary)["pos"],
				"half": float((j as Dictionary)["half"]), "arms": []})
		return out
	# Tight per-road bboxes in a grid so each junction only walks nearby
	# roads (exact: incidence implies bbox overlap within reach).
	var rrects: Array = []
	for pd in polys:
		var ppts: PackedVector2Array = (pd as Dictionary).get("cpath",
			(pd as Dictionary)["pts"])
		if ppts.is_empty():
			rrects.append(Rect2())
			continue
		var rb := Rect2(ppts[0], Vector2.ZERO)
		for q in ppts:
			rb = rb.expand(q)
		rrects.append(rb)
	var rgrid := CityLayout.build_rect_grid(rrects)
	for ji in range(junctions.size()):
		var jd: Dictionary = junctions[ji]
		var jp: Vector2 = jd["pos"]
		var jhalf: float = float(jd["half"])
		var jlayer := int(jd.get("layer", 0))
		var arms: Array = []
		var grown := Rect2(jp - Vector2(jhalf + 1200.0 * MAP_SCALE, jhalf + 1200.0 * MAP_SCALE),
			Vector2(jhalf + 1200.0 * MAP_SCALE, jhalf + 1200.0 * MAP_SCALE) * 2.0)
		var seen := {}
		for ri in CityLayout.query_rect_grid(rgrid, grown):
			if seen.has(ri):
				continue
			seen[ri] = true
			if not (rrects[ri] as Rect2).intersects(grown):
				continue
			var pd: Dictionary = polys[ri]
			if int(pd.get("layer", 0)) != jlayer:
				continue # grade-separated deck: not incident at this junction
			var cpath: PackedVector2Array = pd.get("cpath", pd["pts"])
			if cpath.size() < 2:
				continue
			var road_hw := float(pd["width"]) * 0.5 + ROAD_SHOULDER
			var is_hw := String(pd.get("sidewalk", "both")) == "none"
			var hit := _closest_on_polyline(jp, cpath)
			var d2 := float(hit[0])
			var thr := jhalf + road_hw * 0.5 + 400.0 * MAP_SCALE
			if d2 > thr * thr:
				continue
			# Exact participation: a junction is stamped by a *segment
			# crossing*, so every real arm's authored centerline passes
			# through jp. The cleaned `cpath` used for rendering can be a chord
			# or a few px off, and the generous broadphase above then also
			# accepts a *neighbouring* wide road whose asphalt edge merely
			# grazes the disc. That built corner legs (and raised sidewalk
			# bulbs) against roads that do not actually meet here - a divided
			# avenue 1.7k away poured concrete across its lanes. Validate
			# against the authored sample points.
			var raw_d2 := float(_closest_on_polyline(
				jp, pd["pts"] as PackedVector2Array)[0])
			if raw_d2 > CORNER_ARM_CENTERLINE_TOL * CORNER_ARM_CENTERLINE_TOL:
				continue
			var tang: Vector2 = hit[1]
			if tang.length_squared() < 0.5:
				tang = Vector2.RIGHT
			else:
				tang = tang.normalized()
			# Arclength of the closest point: endpoint proximity decides
			# one arm (terminating road: the path starts/ends AT the
			# junction) vs two (through road). Compared against the true
			# path ends with a small tolerance (see CORNER_END_TOL).
			var cum := 0.0
			var total := 0.0
			for k in range(cpath.size() - 1):
				total += cpath[k].distance_to(cpath[k + 1])
			var ki: int = mini(int(hit[3]), cpath.size() - 2)
			cum = 0.0
			for k in range(ki):
				cum += cpath[k].distance_to(cpath[k + 1])
			var s_star: float = cum + float(hit[4]) \
				* cpath[ki].distance_to(cpath[ki + 1])
			if s_star <= CORNER_END_TOL:
				arms.append({"dir": tang, "half": road_hw, "road": ri,
					"hw": is_hw, "align": 1.0})
			elif s_star >= total - CORNER_END_TOL:
				arms.append({"dir": -tang, "half": road_hw, "road": ri,
					"hw": is_hw, "align": -1.0})
			else:
				arms.append({"dir": tang, "half": road_hw, "road": ri,
					"hw": is_hw, "align": 1.0})
				arms.append({"dir": -tang, "half": road_hw, "road": ri,
					"hw": is_hw, "align": -1.0})
		out.append({"pos": jp, "half": jhalf, "arms": arms})
	return out


func _corner_asphalt_mat() -> ShaderMaterial:
	# Shared plain-asphalt material for the corner-rounding fillets: the
	# asphalt grain lives in world space, so patches blend seamlessly
	# into the surrounding ribbons. lane_count=1 + center_style=2 emit
	# no paint; the huge road_width pushes edge lines far outside the
	# patch UVs. Cached across rebuilds like _crosswalk_mat (via _road_mat).
	# Tire wear is off: these patches have no lane geometry (their UV2 is
	# world coords or empty), so the tracks would land arbitrarily.
	var m := _road_mat(100000.0, 1, 2)
	m.set_shader_parameter("tire_wear", 0.0)
	# Helper patches carry world-space UV2 (or no UV2), so the shoulder
	# gutter term would key off world x instead of road-lateral distance
	# and paint phantom vertical bands at |x| ~= half+shoulder. No gutter.
	m.set_shader_parameter("shoulder", 0.0)
	return m


func _outward_remaining(s: Vector2, cpath: PackedVector2Array,
		outward: Vector2) -> float:
	# Arclength remaining on `cpath` from S's projection toward the far
	# end in the `outward` direction. Corner tangent points grow outward
	# (away from the junction, into the grass quadrant), so the host
	# road must still exist there — unlike the old inward check.
	if cpath.size() < 2:
		return 0.0
	var hit := _closest_on_polyline(s, cpath)
	var total := 0.0
	for k in range(cpath.size() - 1):
		total += cpath[k].distance_to(cpath[k + 1])
	var ki: int = mini(int(hit[3]), cpath.size() - 2)
	var cum := 0.0
	for k in range(ki):
		cum += cpath[k].distance_to(cpath[k + 1])
	var s_star: float = cum + float(hit[4]) \
		* cpath[ki].distance_to(cpath[ki + 1])
	var tang: Vector2 = hit[1]
	if outward.dot(tang) >= 0.0:
		return total - s_star
	return s_star


func _build_junction_fillets_layered(parent: Node3D, junctions: Array,
		arms_list: Array, polys: Array, rcount: int,
		clip_corridors: Array = [], clip_grid: Dictionary = {}) -> Array:
	# One fillet pass per grade layer: each junction's corners pave at that
	# layer's deck height (above its own ribbons, below its zebras). A single
	# shared Y would drag overpass corners down to grade (piercing the
	# surface) or lift grade corners into the air.
	# Returns the raised-sidewalk corner descriptors collected by the fillet
	# pass (rounded curb return + tactile-ready bulb), for the sidewalk trim
	# and the crosswalk ramp pads.
	var corners: Array = []
	if junctions.is_empty():
		return corners
	var top_sub := float(ROAD_SUBLEVELS - 1) * _eff_road_step(rcount)
	var by_layer := {}
	for ji in range(junctions.size()):
		if ji >= arms_list.size():
			continue
		var jl := int((junctions[ji] as Dictionary).get("layer", 0))
		if not by_layer.has(jl):
			by_layer[jl] = []
		(by_layer[jl] as Array).append(ji)
	var total := maxi(junctions.size(), 1)
	var done := 0
	for jl in by_layer.keys():
		var sub_j: Array = []
		var sub_a: Array = []
		var sub_idx := PackedInt32Array()
		for ji in (by_layer[jl] as Array):
			sub_j.append(junctions[ji])
			sub_a.append(arms_list[ji])
			sub_idx.append(int(ji))
		var p_lo := lerpf(0.34, 0.45, float(done) / float(total))
		done += sub_j.size()
		var p_hi := lerpf(0.34, 0.45, float(done) / float(total))
		corners.append_array(await _build_junction_fillets(parent, sub_j,
			sub_a, polys, ROAD_Y_BASE + top_sub + 1.0 + float(jl) * LAYER_Y_STEP,
			p_lo, p_hi, sub_idx, clip_corridors, clip_grid))
	return corners


func _build_junction_fillets(parent: Node3D, junctions: Array,
		arms_list: Array, polys: Array, y: float,
		p_lo: float = 0.34, p_hi: float = 0.45,
		jidx: PackedInt32Array = PackedInt32Array(),
		clip_corridors: Array = [], clip_grid: Dictionary = {}) -> Array:
	# Rounded outer corners between each pair of adjacent arms. The two
	# straight road edges meet at a sharp tip S; the corner is rounded by
	# paving the grass quadrant sliver [S, T1, arc, T2] with an asphalt
	# fillet (world-space grain, so it blends invisibly into the
	# ribbons) while a curb skirt runs along the arc. The tangent
	# points grow OUTWARD from S (away from the junction, into the
	# grass) and the arc sits outside S: rounding ADDS asphalt to the
	# grass quadrant. Covering the inward tip instead would cut the
	# diamond vertices off the crossing interior and round the inner
	# shape — the visible asphalt edge must become the outward arc,
	# leaving the sharp overlapping square untouched: smooth outer
	# corners on straight legs.
	# All corners batch into ONE asphalt mesh + ONE curb mesh (Detroit has
	# ~2k junctions x ~4 corners: per-corner MeshInstances cost ~11 s,
	# batched it is ms). Each corner is a flat asphalt fan [tip S, T1,
	# arc.., T2] at `y` (above all ribbons so seams never Z-fight)
	# plus a curb skirt along the arc. Straight continuations
	# (gap ~180deg) and near-duplicate parallel arms (gap ~0deg) get no
	# corner. Limited-access roads (sidewalk "none": freeways, ramps,
	# overpasses) get no corners: their crossings are bridges, not
	# intersections.
	var corners_out: Array = []
	if junctions.is_empty():
		return corners_out
	var top_verts := PackedVector3Array()
	var top_normals := PackedVector3Array()
	var top_uvs := PackedVector2Array()
	var top_uv2s := PackedVector2Array()
	var top_idx := PackedInt32Array()
	var curb_verts := PackedVector3Array()
	var curb_normals := PackedVector3Array()
	var curb_idx := PackedInt32Array()
	var corner_count := 0
	for ji in range(junctions.size()):
		if ji >= arms_list.size():
			continue
		var entry: Dictionary = arms_list[ji]
		var jp: Vector2 = entry["pos"]
		var raw_arms: Array = entry["arms"]
		if raw_arms.size() < 2:
			continue
		# Highway filter: arms tagged "hw" in _junction_arms come from
		# limited-access roads (freeways/ramps): their crossings are
		# bridges, not corners.
		var arms: Array = []
		var distinct := {}
		for a in raw_arms:
			if not bool((a as Dictionary).get("hw", false)):
				arms.append(a)
				distinct[int((a as Dictionary)["road"])] = true
		if arms.size() < 2 or distinct.size() < 2:
			continue
		# Nominal half-widths: legs stay perfectly straight through the
		# junction (no flare); only the grass quadrant outside the tip
		# is paved below.
		for a in arms:
			(a as Dictionary)["mouth"] = float((a as Dictionary)["half"])
			(a as Dictionary)["ang"] = atan2(
				((a as Dictionary)["dir"] as Vector2).x,
				((a as Dictionary)["dir"] as Vector2).y)
		arms.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return float(a["ang"]) < float(b["ang"]))
		for ai in range(arms.size()):
			var a1: Dictionary = arms[ai]
			var a2: Dictionary = arms[(ai + 1) % arms.size()]
			var d1: Vector2 = (a1["dir"] as Vector2).normalized()
			var d2: Vector2 = (a2["dir"] as Vector2).normalized()
			var gap := absf(d1.angle_to(d2))
			if gap < deg_to_rad(12.0) or gap > deg_to_rad(168.0):
				continue # parallel dup / straight-through: no corner
			var h1 := float(a1["mouth"])
			var h2 := float(a2["mouth"])
			var n1 := Vector2(-d1.y, d1.x)
			var n2 := Vector2(-d2.y, d2.x)
			var bvec: Vector2 = d1 + d2
			if bvec.length_squared() < 0.000001:
				continue
			bvec = bvec.normalized()
			var s1 := 1.0 if (n1.dot(bvec) >= 0.0) else -1.0
			var s2 := 1.0 if (n2.dot(bvec) >= 0.0) else -1.0
			var e1 := n1 * (s1 * h1)
			var e2 := n2 * (s2 * h2)
			# Intersection S of the two nominal road edge lines:
			# J + d1*t + e1 = J + d2*u + e2.
			var denom := d1.cross(d2)
			if absf(denom) < 0.000001:
				continue
			var rhs: Vector2 = e2 - e1
			var t := rhs.cross(d2) / denom
			var u := rhs.cross(d1) / denom
			if t < -50.0 or u < -50.0:
				continue
			var s_pt := jp + d1 * t + e1
			# Narrow lanes must not be forced up to an avenue-scale bulb:
			# the floor scales with the mouth so a farm track keeps a
			# compact corner instead of blobbing into lots/grass.
			var min_radius := minf(CORNER_RADIUS_MIN, minf(h1, h2) * 0.9)
			var radius := clampf(minf(h1, h2) * 0.9,
				min_radius, CORNER_RADIUS_MAX)
			# Bound the reach past the tip: the arc sits
			# R*(1/sin(gap/2)-1) outside the tip, which explodes at
			# acute (oblique-crossing) corners. Shrink R there so the
			# fillet stays a compact corner instead of blobbing far
			# into the grass.
			var bite_denom := 1.0 / maxf(sin(gap * 0.5), 0.2) - 1.0
			if bite_denom > 0.001:
				radius = minf(radius,
					minf(h1, h2) * CORNER_BITE_FRAC / bite_denom)
			if radius < 80.0:
				continue # negligible: leave the sharp tip
			# Tangent length from the tip: the S-T-C triangle has a
			# right angle at T and half-angle gap/2 at S, so adjacent
			# D = R / tan(gap/2) (cotangent, NOT tangent: identical
			# only at 90 degrees; tan() skews oblique corners).
			var tan_d := radius / maxf(tan(gap * 0.5), 0.05)
			# Keep tangent points on the outward rays (into the grass
			# quadrant); shrink the radius when the host road ends
			# before hosting it.
			var cpath1: PackedVector2Array = (polys[int(a1["road"])] as Dictionary).get(
				"cpath", (polys[int(a1["road"])] as Dictionary)["pts"])
			var cpath2: PackedVector2Array = (polys[int(a2["road"])] as Dictionary).get(
				"cpath", (polys[int(a2["road"])] as Dictionary)["pts"])
			var max_d := minf(_outward_remaining(s_pt, cpath1, d1),
				_outward_remaining(s_pt, cpath2, d2))
			if max_d < tan_d:
				if max_d < 40.0:
					continue
				radius *= max_d / tan_d
				tan_d = max_d
			var t1 := s_pt + d1 * tan_d
			var t2 := s_pt + d2 * tan_d
			# Fillet-circle center: R outward from either tangent
			# point (into the grass quadrant, away from the crossing
			# interior).
			var c1 := t1 + n1 * (s1 * radius)
			var c2 := t2 + n2 * (s2 * radius)
			var cc := (c1 + c2) * 0.5
			var v1: Vector2 = t1 - cc
			var v2: Vector2 = t2 - cc
			if v1.length() < 1.0 or v2.length() < 1.0:
				continue
			# Arc from T1 to T2 via the sharp-corner direction.
			var a_start := v1.angle()
			var a_end := v2.angle()
			var a_mid := (s_pt - cc).angle()
			while a_end < a_start:
				a_end += TAU
			var mid := a_mid
			while mid < a_start:
				mid += TAU
			while mid > a_end:
				mid -= TAU
			if not (mid >= a_start and mid <= a_end):
				var tmp := a_start
				a_start = a_end
				a_end = tmp + TAU
			var steps := clampi(ceili(radius / 130.0), 4, 8)
			var arc := PackedVector2Array()
			for k in range(steps + 1):
				var a := lerpf(a_start, a_end, float(k) / float(steps))
				arc.append(cc + Vector2(cos(a), sin(a)) * radius)
			# Only pave-adjacent tips get a patch: a stub ending short of
			# the corner leaves grass there already, and a floating patch
			# would draw a stray curb line across the lawn.
			if not _corner_tip_paved(s_pt, a1, a2, polys):
				continue
			# Micro lift per corner so overlapping fillets at tight
			# compound junctions never Z-fight (far below actors).
			var yc := y + float(corner_count % 16) * 0.12
			corner_count += 1
			_fillet_accum(top_verts, top_normals, top_uvs, top_uv2s,
				top_idx, curb_verts, curb_normals, curb_idx,
				s_pt, t1, t2, arc, yc)
			# Raised sidewalk corner on the same rounded curb return: a
			# concrete bulb above both strips, a curb face along its arc and
			# the bite polygon the sidewalk rows are trimmed against.
			var corner := _corner_sidewalk_patch(parent, jp, a1, a2, d1, d2,
				n1, n2, s1, s2, h1, h2, cc, radius, polys,
				clip_corridors, clip_grid)
			if not corner.is_empty():
				corner["junction"] = int(jidx[ji]) if ji < jidx.size() else ji
				corners_out.append(corner)
		_report_build(lerpf(p_lo, p_hi,
			float(ji + 1) / maxf(float(junctions.size()), 1.0)), "Junctions")
		await _build_pump()
	if top_idx.is_empty():
		return corners_out
	var mat := _corner_asphalt_mat()
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = top_verts
	arr[Mesh.ARRAY_NORMAL] = top_normals
	arr[Mesh.ARRAY_TEX_UV] = top_uvs
	arr[Mesh.ARRAY_TEX_UV2] = top_uv2s
	arr[Mesh.ARRAY_INDEX] = top_idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, mat)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	if not curb_idx.is_empty():
		var arr2 := []
		arr2.resize(Mesh.ARRAY_MAX)
		arr2[Mesh.ARRAY_VERTEX] = curb_verts
		arr2[Mesh.ARRAY_NORMAL] = curb_normals
		arr2[Mesh.ARRAY_INDEX] = curb_idx
		var mesh2 := ArrayMesh.new()
		mesh2.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr2)
		mesh2.surface_set_material(0, _flat_mat(ROAD_CURB_COLOR, 0.95))
		var mi2 := MeshInstance3D.new()
		mi2.mesh = mesh2
		mi2.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		parent.add_child(mi2)
	return corners_out


func _miter_hull(corners: PackedVector2Array) -> Array:
	# Convex hull + triangulation of a miter-patch footprint (the four
	# corners of two butt-ended cross-sections). Shared by the junction
	# continuation patches below and the end-to-end seam patches: same
	# geometry, same plain-asphalt material, same Y convention. Returns []
	# when the footprint is degenerate, else [hull, tris].
	var hull := Geometry2D.convex_hull(corners)
	if hull.size() >= 2 and hull[0].distance_to(hull[hull.size() - 1]) < 1.0:
		hull.remove_at(hull.size() - 1)
	if hull.size() < 3:
		return []
	var tris := Geometry2D.triangulate_polygon(hull)
	if tris.is_empty():
		return []
	return [hull, tris]


func _build_continuation_patches(parent: Node3D, junctions: Array,
		arms_list: Array, rcount: int) -> void:
	# Split roads (OSM block ends, scenic-loop arcs) meet end-to-end at a
	# bend. Two butt-ended ribbons leave a grass wedge on the outside of
	# the bend; the junction fillet pass cannot fill it because the sharp
	# tip sits beyond both road ends. A mitered asphalt patch over the
	# convex hull of the two end cross-sections closes that wedge (and
	# overlaps the road bodies where they already meet, so it is seam-free
	# with the world-space asphalt grain).
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var idx := PackedInt32Array()
	var top_sub := float(ROAD_SUBLEVELS - 1) * _eff_road_step(rcount)
	var k := 0
	for ji in range(junctions.size()):
		var jd: Dictionary = junctions[ji]
		if not bool(jd.get("continuation", false)):
			continue
		if ji >= arms_list.size():
			continue
		var entry: Dictionary = arms_list[ji]
		var arms: Array = entry.get("arms", []) as Array
		if arms.size() < 2:
			continue
		var a1: Dictionary = arms[0]
		var a2: Dictionary = arms[1]
		if int(a1.get("road", -1)) == int(a2.get("road", -2)):
			continue # self-touch loop: nothing to bridge
		var d1: Vector2 = (a1["dir"] as Vector2).normalized()
		var d2: Vector2 = (a2["dir"] as Vector2).normalized()
		var dot := absf(d1.dot(d2))
		if dot > 0.995:
			continue # perfectly straight split: no wedge
		var h1 := float(a1.get("half", 0.0))
		var h2 := float(a2.get("half", 0.0))
		var n1 := Vector2(-d1.y, d1.x)
		var n2 := Vector2(-d2.y, d2.x)
		var jp: Vector2 = entry["pos"]
		var corners := PackedVector2Array([
			jp + n1 * h1, jp - n1 * h1,
			jp + n2 * h2, jp - n2 * h2])
		var parts := _miter_hull(corners)
		if parts.is_empty():
			continue
		var hull: PackedVector2Array = parts[0]
		var tris: PackedInt32Array = parts[1]
		var y := ROAD_Y_BASE + top_sub + 1.0 \
			+ float(int(jd.get("layer", 0))) * LAYER_Y_STEP \
			+ 0.5 + float(k % 16) * 0.12
		k += 1
		var base := verts.size()
		for q in hull:
			var v: Vector2 = q
			verts.append(Vector3(v.x, y, v.y))
			normals.append(Vector3.UP)
		for ti in tris:
			idx.append(base + int(ti))
		await _build_pump()
	if idx.is_empty():
		return
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = normals
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, _corner_asphalt_mat())
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)


func _build_seam_patches(parent: Node3D, seams: Array,
		rcount: int) -> void:
	# Asphalt wedges at end-to-end street joints (frame["seams"], see
	# city.gd get_seam_points): two butt-ended ribbons meeting around a bend
	# get no junction disc, so no continuation patch fires there and their
	# end cross-sections leave a grass wedge between them. Same mitered
	# convex-hull geometry as _build_continuation_patches (same plain
	# asphalt material, same Y convention so the patch sits above every
	# ribbon of its layer and below the zebras), clipped to the wedge
	# sector between the two butt ends: ribbon A occupies
	# (X - pos_a) . dir_a <= 0 and ribbon B occupies
	# (X - pos_b) . dir_b >= 0, so keeping only
	# (X - pos_a) . dir_a >= 0 and (X - pos_b) . dir_b <= 0 leaves exactly
	# the gap and never overlaps either ribbon — every painted ribbon pixel
	# stays visible, and the raised median island (drawn on top, MEDIAN_Y_OFF
	# above) still covers the patch where the island runs through the seam.
	# No paint, no zebras, no stop bars, no fillets, no discs: the seam pass
	# only fills ground-shaped holes with road-colored asphalt.
	if seams.is_empty():
		return
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var idx := PackedInt32Array()
	var top_sub := float(ROAD_SUBLEVELS - 1) * _eff_road_step(rcount)
	var k := 0
	for s in seams:
		var sd: Dictionary = s
		var ea: Vector2 = sd["pos_a"]
		var eb: Vector2 = sd["pos_b"]
		var da: Vector2 = (sd["dir_a"] as Vector2).normalized()
		var db: Vector2 = (sd["dir_b"] as Vector2).normalized()
		if da.length_squared() < 0.5 or db.length_squared() < 0.5:
			continue
		var ha := float(sd.get("half_a", 0.0))
		var hb := float(sd.get("half_b", 0.0))
		if ha <= 0.0 or hb <= 0.0:
			continue
		var na := Vector2(-da.y, da.x)
		var nb := Vector2(-db.y, db.x)
		var corners := PackedVector2Array([
			ea + na * ha, ea - na * ha,
			eb + nb * hb, eb - nb * hb])
		var parts := _miter_hull(corners)
		if parts.is_empty():
			continue
		var hull: PackedVector2Array = parts[0]
		var wedge := _clip_poly_halfplane(hull, -da, -ea.dot(da))
		wedge = _clip_poly_halfplane(wedge, db, eb.dot(db))
		if wedge.size() < 3:
			continue
		var tris := Geometry2D.triangulate_polygon(wedge)
		if tris.is_empty():
			continue
		var y := ROAD_Y_BASE + top_sub + 1.0 \
			+ float(int(sd.get("layer", 0))) * LAYER_Y_STEP \
			+ 0.5 + float(k % 16) * 0.12
		k += 1
		var base := verts.size()
		for q in wedge:
			var v: Vector2 = q
			verts.append(Vector3(v.x, y, v.y))
			normals.append(Vector3.UP)
		for ti in tris:
			idx.append(base + int(ti))
		await _build_pump()
	if idx.is_empty():
		return
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = normals
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mesh.surface_set_material(0, _corner_asphalt_mat())
	var mi2 := MeshInstance3D.new()
	mi2.mesh = mesh
	mi2.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi2)


func _fillet_accum(top_verts: PackedVector3Array,
		top_normals: PackedVector3Array, top_uvs: PackedVector2Array,
		top_uv2s: PackedVector2Array, top_idx: PackedInt32Array,
		curb_verts: PackedVector3Array, curb_normals: PackedVector3Array,
		curb_idx: PackedInt32Array, tip: Vector2, t1: Vector2,
		t2: Vector2, arc: PackedVector2Array, y: float) -> void:
	# Append one asphalt corner fillet [tip S, T1, arc.., T2] to the
	# batched arrays (UV2 carries world coords; with the huge
	# plain-asphalt road_width no paint lines land on the patch, while
	# the world-space grain matches the ribbons) and its arc to the
	# batched curb-wall arrays. The fillet paves the grass quadrant
	# outside the sharp tip, leaving the arc as the smooth asphalt edge
	# and the crossing interior a sharp overlapping square.
	var base := top_verts.size()
	top_verts.append(Vector3(tip.x, y, tip.y))
	top_normals.append(Vector3.UP)
	top_uvs.append(Vector2(tip.x / (400.0 * MAP_SCALE), tip.y / (400.0 * MAP_SCALE)))
	top_uv2s.append(Vector2(tip.x, tip.y))
	top_verts.append(Vector3(t1.x, y, t1.y))
	top_normals.append(Vector3.UP)
	top_uvs.append(Vector2(t1.x / (400.0 * MAP_SCALE), t1.y / (400.0 * MAP_SCALE)))
	top_uv2s.append(Vector2(t1.x, t1.y))
	for k in range(arc.size()):
		if k == 0 or k == arc.size() - 1:
			continue # endpoints duplicate T1/T2
		var q := arc[k]
		top_verts.append(Vector3(q.x, y, q.y))
		top_normals.append(Vector3.UP)
		top_uvs.append(Vector2(q.x / (400.0 * MAP_SCALE), q.y / (400.0 * MAP_SCALE)))
		top_uv2s.append(Vector2(q.x, q.y))
	top_verts.append(Vector3(t2.x, y, t2.y))
	top_normals.append(Vector3.UP)
	top_uvs.append(Vector2(t2.x / (400.0 * MAP_SCALE), t2.y / (400.0 * MAP_SCALE)))
	top_uv2s.append(Vector2(t2.x, t2.y))
	for k in range(base + 1, top_verts.size() - 1):
		top_idx.append_array([base, k, k + 1])
	# Seam overlap into the host ribbons (see CORNER_SEAM_OVERLAP): pave a
	# short strip under each straight leg so the fillet/ribbon shared edge
	# cannot flash the ground through a subpixel crack.
	var legs: Array = [t1, t2]
	for li in range(2):
		var leg: Vector2 = legs[li]
		var other: Vector2 = legs[1 - li]
		var leg_dir := leg - tip
		if leg_dir.length_squared() < 1.0:
			continue
		leg_dir = leg_dir.normalized()
		var perp := Vector2(-leg_dir.y, leg_dir.x)
		var inward := -perp if perp.dot(other - tip) > 0.0 else perp
		var q_b := top_verts.size()
		for q in [tip, leg, leg + inward * CORNER_SEAM_OVERLAP,
				tip + inward * CORNER_SEAM_OVERLAP]:
			var qv: Vector2 = q
			top_verts.append(Vector3(qv.x, y, qv.y))
			top_normals.append(Vector3.UP)
			top_uvs.append(Vector2(qv.x / (400.0 * MAP_SCALE), qv.y / (400.0 * MAP_SCALE)))
			top_uv2s.append(Vector2(qv.x, qv.y))
		top_idx.append_array([q_b, q_b + 1, q_b + 2,
			q_b, q_b + 2, q_b + 3])
	# Curb wall along the arc (y handled by caller via arrays below;
	# wall drops ROAD_CURB_DROP here).
	var cb := curb_verts.size()
	for k in range(arc.size()):
		var q2 := arc[k]
		curb_verts.append(Vector3(q2.x, y, q2.y))
		curb_verts.append(Vector3(q2.x, y - ROAD_CURB_DROP, q2.y))
		var tangent := Vector2.RIGHT
		if k == 0:
			tangent = (arc[1] - q2).normalized()
		elif k == arc.size() - 1:
			tangent = (q2 - arc[k - 1]).normalized()
		else:
			tangent = (arc[k + 1] - arc[k - 1]).normalized()
		if tangent.length_squared() < 0.5:
			tangent = Vector2.RIGHT
		var n2 := Vector2(-tangent.y, tangent.x)
		var n3 := Vector3(n2.x, 0.0, n2.y)
		curb_normals.append(n3)
		curb_normals.append(n3)
		if k < arc.size() - 1:
			curb_idx.append_array([cb + k * 2, cb + k * 2 + 2,
				cb + k * 2 + 1, cb + k * 2 + 1, cb + k * 2 + 2,
				cb + k * 2 + 3])


func _corner_tip_paved(s: Vector2, a1: Dictionary, a2: Dictionary,
		polys: Array) -> bool:
	# True when the sharp corner tip S lies on at least one of the two
	# corner roads' straight ribbons (within its nominal half-width and
	# road extent). A stub ending short of the corner leaves grass there
	# already, so no rounding patch is needed.
	for a in [a1, a2]:
		var ri := int((a as Dictionary)["road"])
		if ri < 0 or ri >= polys.size():
			continue
		var pd: Dictionary = polys[ri]
		var cpath: PackedVector2Array = pd.get("cpath", pd["pts"])
		if cpath.size() < 2:
			continue
		var mouth := float(pd["width"]) * 0.5 + ROAD_SHOULDER + 50.0
		var hit := _closest_on_polyline(s, cpath)
		if float(hit[0]) > mouth * mouth:
			continue
		var total := 0.0
		for k in range(cpath.size() - 1):
			total += cpath[k].distance_to(cpath[k + 1])
		var ki: int = mini(int(hit[3]), cpath.size() - 2)
		var cum := 0.0
		for k in range(ki):
			cum += cpath[k].distance_to(cpath[k + 1])
		var s_star: float = cum + float(hit[4]) \
			* cpath[ki].distance_to(cpath[ki + 1])
		if s_star >= -100.0 and s_star <= total + 100.0:
			return true
	return false




func _corner_isect(jp: Vector2, d1: Vector2, n1: Vector2, s1: float, o1: float,
		d2: Vector2, n2: Vector2, s2: float, o2: float) -> Vector2:
	# Intersection of the two offset leg lines on the corner: J + d1*t + n1*s1*o1
	# = J + d2*u + n2*s2*o2. Offsets are measured from each road centerline
	# (used for the sidewalk corner square and the bite polygon).
	var e1 := n1 * (s1 * o1)
	var e2 := n2 * (s2 * o2)
	var denom := d1.cross(d2)
	if absf(denom) < 0.000001:
		return jp
	var t := (e2 - e1).cross(d2) / denom
	return jp + d1 * t + e1


func _clip_poly_halfplane(poly: PackedVector2Array, d: Vector2,
		c: float) -> PackedVector2Array:
	# Sutherland-Hodgman clip of a convex polygon against the half-plane
	# X . d <= c. Analytic over a few vertices: far cheaper than a
	# Geometry2D boolean per corner (Detroit has ~2k junctions x ~4
	# corners), and exact (no triangulation slivers). Points exactly on
	# the plane count as inside (small epsilon) so a tangent point sitting
	# right at its leg's road end survives the clip.
	var out := PackedVector2Array()
	var n := poly.size()
	if n == 0:
		return out
	var dl := d.length()
	if dl < 0.000001:
		return poly
	var dd := d / dl
	var cc := c / dl
	for i in range(n):
		var cur := poly[i]
		var prev := poly[(i + n - 1) % n]
		var cur_in := cur.dot(dd) <= cc + 0.01
		var prev_in := prev.dot(dd) <= cc + 0.01
		if cur_in:
			if not prev_in:
				_cross_append(out, _halfplane_cross(prev, cur, dd, cc))
			_cross_append(out, cur)
		elif prev_in:
			_cross_append(out, _halfplane_cross(prev, cur, dd, cc))
	return out


func _cross_append(out: PackedVector2Array, pt: Vector2) -> void:
	# Append a clip point unless it duplicates the previous one (a plane
	# passing exactly through a vertex otherwise emits zero-length edges,
	# which downstream triangulation does not need).
	if out.is_empty() \
			or out[out.size() - 1].distance_squared_to(pt) > 0.000001:
		out.append(pt)


func _same_poly(a: PackedVector2Array, b: PackedVector2Array) -> bool:
	# Exact vertex-wise equality (same order: both come from clipping the
	# same input square, so order is comparable).
	if a.size() != b.size():
		return false
	for i in range(a.size()):
		if a[i].distance_squared_to(b[i]) > 0.000001:
			return false
	return true


func _halfplane_cross(a: Vector2, b: Vector2, d: Vector2,
		c: float) -> Vector2:
	# Point where segment a->b crosses the plane X . d == c (d normalized).
	var denom := (b - a).dot(d)
	if absf(denom) < 0.000001:
		return a
	var t := (c - a.dot(d)) / denom
	return a + (b - a) * clampf(t, 0.0, 1.0)


func _sidewalk_on_side(kind: String, side: int) -> bool:
	# `side` follows the road path's lateral normal: +1 = the "right" strip
	# (off_r in _build_sidewalks), -1 = the "left" strip.
	if kind == "both":
		return true
	return (kind == "right" and side > 0) or (kind == "left" and side < 0)


func _corner_sidewalk_patch(parent: Node3D, jp: Vector2, a1: Dictionary,
		a2: Dictionary, d1: Vector2, d2: Vector2, n1: Vector2, n2: Vector2,
		s1: float, s2: float, h1: float, h2: float, cc: Vector2,
		radius: float, polys: Array, clip_corridors: Array = [],
		clip_grid: Dictionary = {}) -> Dictionary:
	# Raised concrete bulb filling the corner between two strips on the same
	# rounded curb return the asphalt fillet uses. Today the two strips cover
	# the fillet arc with a square concrete corner; this patch is the smooth
	# arc surface on top, and the returned `bite` is the asphalt side the
	# sidewalk rows are trimmed against so the curb curve stays visible.
	# The square is bounded by both inner curb lines and both outer sidewalk
	# edges, so it always lies inside at least one strip band (never grass).
	var r1 := int(a1.get("road", -1))
	var r2 := int(a2.get("road", -1))
	if r1 < 0 or r1 >= polys.size() or r2 < 0 or r2 >= polys.size():
		return {}
	var pd1: Dictionary = polys[r1]
	var pd2: Dictionary = polys[r2]
	var ps1 := (1 if s1 >= 0.0 else -1) \
		* (1 if float(a1.get("align", 1.0)) >= 0.0 else -1)
	var ps2 := (1 if s2 >= 0.0 else -1) \
		* (1 if float(a2.get("align", 1.0)) >= 0.0 else -1)
	var kind1 := String(pd1.get("sidewalk", "both"))
	var kind2 := String(pd2.get("sidewalk", "both"))
	var has1 := _sidewalk_on_side(kind1, ps1)
	var has2 := _sidewalk_on_side(kind2, ps2)
	if not has1 and not has2:
		return {}
	var sw1 := float(pd1.get("sidewalk_w", 630.0)) * SIDEWALK_WIDEN
	var sw2 := float(pd2.get("sidewalk_w", 630.0)) * SIDEWALK_WIDEN
	# Inner curb lines (tucked SIDEWALK_GAP into the asphalt) and the outer
	# sidewalk edges, on this corner's side of each leg.
	var i1 := h1 + SIDEWALK_GAP
	var i2 := h2 + SIDEWALK_GAP
	var o1 := i1 + sw1
	var o2 := i2 + sw2
	var sq := PackedVector2Array([
		_corner_isect(jp, d1, n1, s1, i1, d2, n2, s2, i2),
		_corner_isect(jp, d1, n1, s1, o1, d2, n2, s2, i2),
		_corner_isect(jp, d1, n1, s1, o1, d2, n2, s2, o2),
		_corner_isect(jp, d1, n1, s1, i1, d2, n2, s2, o2)])
	# Concrete curb arc: the asphalt fillet arc grown by the tuck overlap, so
	# it stays tangent to both inner curb lines (same pixels as the strips).
	var rin := radius - SIDEWALK_GAP
	var t1c := cc - n1 * (s1 * rin)
	var t2c := cc - n2 * (s2 * rin)
	var a0 := (t1c - cc).angle()
	var sweep := wrapf((t2c - cc).angle() - a0, -PI, PI)
	var steps := clampi(ceili(absf(sweep) * rin / 140.0), 4, 14)
	var bite := PackedVector2Array()
	bite.append(sq[0])
	bite.append(t1c)
	for k in range(1, steps):
		var ang := a0 + sweep * float(k) / float(steps)
		bite.append(cc + Vector2(cos(ang), sin(ang)) * rin)
	bite.append(t2c)
	# Corner concrete = square minus the asphalt bite (rounded curb return),
	# plus a margin along each existing strip. The margin is not a constant:
	# the bite's curb arc can bulge past the square along the strip by more
	# than one sampled row, and `_sidewalk_row_keep` drops a whole row as soon
	# as one of its three test points touches that bite. A fixed margin left a
	# full-width grass notch between the straight strip and the bulb (the
	# sidewalk visibly stopped short of the tactile corner). Extend each strip
	# just past the bite's own reach so the dropped rows are re-covered by the
	# bulb, then let the bite clip keep the asphalt clear.
	# The bulb must re-cover whole trimmed rows, not just the bite: a row
	# is dropped when any of its three test points (center +/- half band
	# width) touches the bite, so the first kept row center can sit up to
	# half a strip width plus one sample step beyond the bite edge. The old
	# fixed 90px margin left a grass notch across wide sidewalks.
	var need1 := sw2 * 0.5 + ROAD_SAMPLE_STEP + CORNER_PATCH_MARGIN
	var need2 := sw1 * 0.5 + ROAD_SAMPLE_STEP + CORNER_PATCH_MARGIN
	var m1 := need1
	var m2 := need2
	for q in bite:
		m1 = maxf(m1, (q - jp).dot(n1) * s1 - o1 + need1)
		m2 = maxf(m2, (q - jp).dot(n2) * s2 - o2 + need2)
	m1 = minf(m1, radius * 2.0)
	m2 = minf(m2, radius * 2.0)
	# Remaining road length past each tangent point, measured the same way
	# for the margins and the square below so "remaining length" means one
	# thing everywhere (arclength from the tangent's projection to the leg's
	# own end, along that leg's outward arm direction).
	var cpath1: PackedVector2Array = pd1.get("cpath", pd1["pts"])
	var cpath2: PackedVector2Array = pd2.get("cpath", pd2["pts"])
	var rem1 := _outward_remaining(t1c, cpath1, d1)
	var rem2 := _outward_remaining(t2c, cpath2, d2)
	# Never pave a strip past the end of its own road (a short stub at a
	# junction would otherwise get a stray concrete tongue on the grass).
	if has2:
		m1 = minf(m1, rem2)
	if has1:
		m2 = minf(m2, rem1)
	# Clamp the base square itself to the two legs. The margin strips above
	# are already road-end-clamped, but `sq` was poured whole: on a short
	# stub - or an acute corner whose outer-outer corner sits ~o/sin(gap)
	# from the junction - it laid a full-strip-width slab of concrete past
	# the end of the asphalt (the "floating slab over the grass"), and its
	# curb wall cast the hard black shadow edge. Clip the convex square
	# against one half-plane per leg of the form (X - Tic) . di <= the min
	# of two reaches: the compact-fillet reach (tangent reach from the
	# junction + the `need` margin that re-covers trimmed rows, floored by
	# the band's own outer edge o1/o2 so the margin-strip hand-off stays
	# covered) and the leg's remaining road length rem1/rem2 from the
	# tangent point (which sits at the leg's END, well past the tangent).
	# The two legs combine as a UNION, not an intersection: the kept region
	# is {along1 <= end1} OR {along2 <= end2}. An intersection would cut the
	# square at a stub's end and strand the through road's trimmed rows
	# there: a stub ending mid-mouth (past the edge tip S, before the
	# through strip's center) leaves the through strip's dropped segments
	# sitting past the stub's end plane, and only the square covers them
	# (the margins start at the square's own outer edges o1/o2). Every
	# existing strip row satisfies its OWN leg's plane - rows only exist
	# where their road exists, and the plane sits at-or-past the true end
	# (arclength >= chord) - so the union can never strand a trimmed row,
	# while the removed corner {past BOTH ends} is grass by construction.
	# The compactness cap is notch-safe for the same reason the margins
	# are: trimmed rows past the cap are covered by the uncapped margin
	# span [o, bite reach + need], and rows past that are untrimmed and
	# pour themselves. The clipped pieces tile edge-to-edge with the margin
	# strips by construction (the clip only ever removes the far corner, so
	# the square keeps its o1/o2 edges where each margin starts): no
	# coplanar overlap, so no Z-fighting. Every derived piece below
	# (patches, arc curb/line, dirt verge) keys off the clipped square or
	# its patches, so they all shrink together; the tactile corner band
	# keeps its own full-pad-depth probe and drops the whole arc when fewer
	# than three fifths survive, so a shrunken bulb degrades to a straight
	# landing pad, never a floating arc. Returns {} only when both legs'
	# clips empty the square (stub ends before the corner): the margins
	# degenerate the same way and every consumer below is guarded by empty
	# patches.
	var cap1 := minf(maxf(t1c.dot(d1) + need2, jp.dot(d1) + o2),
		t1c.dot(d1) + rem1)
	var cap2 := minf(maxf(t2c.dot(d2) + need1, jp.dot(d2) + o1),
		t2c.dot(d2) + rem2)
	var q1 := _clip_poly_halfplane(sq, d1, cap1)
	var q2 := _clip_poly_halfplane(sq, d2, cap2)
	var bases: Array = []
	if q1.size() >= 3 and q2.size() >= 3:
		bases.append(q1)
		if not _same_poly(q1, q2):
			# Union: pour q1 plus the part of q2 it does not already
			# cover. exclude_polygons runs only when a plane actually cut
			# (the common no-cut corner keeps one base and no boolean).
			for rp in Geometry2D.exclude_polygons(q2, q1):
				if (rp as PackedVector2Array).size() >= 3:
					bases.append(rp)
	elif q1.size() >= 3:
		bases.append(q1)
	elif q2.size() >= 3:
		bases.append(q2)
	if bases.is_empty():
		return {}
	# Reference square for the dirt verge below: the conservative core both
	# union pieces share (intersection). It may be degenerate while the
	# union still pours; the dirt guard (size == 4, patches non-empty, and
	# its own per-segment in-patches test) skips it safely then.
	sq = _clip_poly_halfplane(q1, d2, cap2)
	if has2:
		var mb1 := PackedVector2Array([
			_corner_isect(jp, d1, n1, s1, o1, d2, n2, s2, i2),
			_corner_isect(jp, d1, n1, s1, o1 + m1, d2, n2, s2, i2),
			_corner_isect(jp, d1, n1, s1, o1 + m1, d2, n2, s2, o2),
			_corner_isect(jp, d1, n1, s1, o1, d2, n2, s2, o2)])
		# The sheared margin parallelogram of an acute corner can run past
		# its own leg's end even with m width-clamped; clip it at that
		# end plane. Rows only exist short of the end, so - like the union
		# above - this cannot strand a trimmed row. No compactness cap
		# here: the full [o, bite reach + need] span is required cover.
		mb1 = _clip_poly_halfplane(mb1, d2, t2c.dot(d2) + rem2)
		if mb1.size() >= 3:
			bases.append(mb1)
	if has1:
		var mb2 := PackedVector2Array([
			_corner_isect(jp, d1, n1, s1, i1, d2, n2, s2, o2),
			_corner_isect(jp, d1, n1, s1, o1, d2, n2, s2, o2),
			_corner_isect(jp, d1, n1, s1, o1, d2, n2, s2, o2 + m2),
			_corner_isect(jp, d1, n1, s1, i1, d2, n2, s2, o2 + m2)])
		mb2 = _clip_poly_halfplane(mb2, d1, t1c.dot(d1) + rem1)
		if mb2.size() >= 3:
			bases.append(mb2)
	# Clip the corner square against every OTHER road's asphalt on this grade.
	# The two corner legs are already accounted for by `bite` (subtracting
	# their full corridors would shave the deliberate SIDEWALK_GAP tuck), but
	# a shallow-angle corner of two wide roads reaches far into the block and
	# can run over a third road passing there: the diagonal/avenue corner
	# poured concrete across the avenue lanes. This keeps the bulb compact and
	# off any live asphalt without changing its own curb-return shape.
	var clip_others: Array = []
	if not clip_corridors.is_empty() and not clip_grid.is_empty():
		var patch_bounds := _poly_bounds_grown(bases[0] as PackedVector2Array, 0.0)
		for base_i in range(1, bases.size()):
			patch_bounds = patch_bounds.merge(
				_poly_bounds_grown(bases[base_i] as PackedVector2Array, 0.0))
		var lyr := int(pd1.get("layer", 0))
		for ci in CityLayout.query_rect_grid(clip_grid, patch_bounds):
			var ccd: Dictionary = clip_corridors[int(ci)]
			var crow := int(ccd.get("road", -1))
			if crow == r1 or crow == r2 or crow < 0 or crow >= polys.size():
				continue
			if int((polys[crow] as Dictionary).get("layer", 0)) != lyr:
				continue
			if not (ccd["bounds"] as Rect2).intersects(patch_bounds):
				continue
			clip_others.append(ccd["poly"])
	var patches: Array = []
	for base_poly in bases:
		var pieces: Array = [base_poly]
		for cpoly in clip_others:
			var next: Array = []
			for piece in pieces:
				next.append_array(Geometry2D.clip_polygons(
					piece as PackedVector2Array, cpoly as PackedVector2Array))
			pieces = next
			if pieces.is_empty():
				break
		for piece in pieces:
			patches.append_array(Geometry2D.clip_polygons(
				piece as PackedVector2Array, bite))
	var count := polys.size()
	var y := -100000.0
	if has1:
		y = maxf(y, _sidewalk_y(r1, count, int(pd1.get("layer", 0))))
	if has2:
		y = maxf(y, _sidewalk_y(r2, count, int(pd2.get("layer", 0))))
	y += 0.5
	var mat := _concrete_roof_mat()
	for poly in patches:
		_flat_poly(parent, poly, y, mat, false)
	# The curb face only follows the arc where the arc is the actual concrete
	# edge: a radius wider than the sidewalk lets the arc run past the outer
	# edge, where the patch boundary is the straight outer edge instead.
	_sidewalk_arc_curb(cc, rin, a0, sweep, steps, patches, y,
		_flat_mat(SIDEWALK_CURB_COLOR, 0.95))
	# Inset curb line on the same rounded return: an offset arc pushed into
	# the bulb, with straight runs onto the adjoining strips so it links up
	# with their straight curb bands. Extension lengths follow the corner
	# patch's own margins (and stop where the host road ends).
	var line_ext := maxf(maxf(m1, m2), CORNER_PATCH_MARGIN)
	var ext1 := 0.0
	if has1:
		ext1 = minf(line_ext,
			_outward_remaining(t1c, cpath1, d1))
	var ext2 := 0.0
	if has2:
		ext2 = minf(line_ext,
			_outward_remaining(t2c, cpath2, d2))
	_sidewalk_arc_line(cc, rin, a0, sweep, steps, y, patches,
		d1, ext1, d2, ext2)
	# Worn dirt verge along the bulb's two outer edges (the grass-side
	# L around sq[2]), continuing the strip verges around the corner. Only
	# at grade (bridge bulbs have no grass beside them) and only on EXTREME.
	if sq.size() == 4 and not patches.is_empty() \
			and int(pd1.get("layer", 0)) == 0 \
			and int(pd2.get("layer", 0)) == 0 \
			and QualitySettings.shader_detail >= 3:
		_sidewalk_outer_dirt(sq[1], sq[2], n1 * s1, y, patches)
		_sidewalk_outer_dirt(sq[3], sq[2], n2 * s2, y, patches)
	var bb := Rect2(bite[0], Vector2.ZERO)
	for q in bite:
		bb = bb.expand(q)
	# `a0`/`sweep`/`y`/`patches` let the tactile pass lay its paver band on
	# this same fillet arc (see _tactile_corner_band), instead of re-deriving
	# the corner geometry.
	return {"cc": cc, "rin": rin, "bite": bite, "bounds": bb,
		"roads": [r1, r2], "sides": [ps1, ps2],
		"a0": a0, "sweep": sweep, "y": y, "patches": patches}


func _sidewalk_arc_curb(cc: Vector2, radius: float, a0: float, sweep: float,
		steps: int, inside: Array, y_top: float,
		mat: Material) -> void:
	# Vertical curb face along the raised corner's arc, dropping the sidewalk
	# curb height to the roadway (same read as _flat_strip's straight curbs).
	# Segments are emitted only where the arc lies inside an actually-poured
	# corner patch polygon (nudged toward the concrete side for the boundary
	# test), so a patch trimmed against a third road cannot leave a curb wall
	# standing across that road's asphalt.
	var drop := SIDEWALK_CURB_DROP
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var idx := PackedInt32Array()
	var prev := Vector2.ZERO
	for k in range(steps + 1):
		var ang := a0 + sweep * float(k) / float(steps)
		var p := cc + Vector2(cos(ang), sin(ang)) * radius
		if k > 0:
			var mid := (prev + p) * 0.5
			var inward := cc - mid
			if inward.length_squared() > 0.0001:
				mid += inward.normalized() * 2.0
			if _point_in_polys(mid, inside):
				var nr0 := (prev - cc).normalized()
				var nr1 := (p - cc).normalized()
				var base := verts.size()
				verts.append(Vector3(prev.x, y_top, prev.y))
				verts.append(Vector3(prev.x, y_top - drop, prev.y))
				verts.append(Vector3(p.x, y_top, p.y))
				verts.append(Vector3(p.x, y_top - drop, p.y))
				normals.append(Vector3(nr0.x, 0.0, nr0.y))
				normals.append(Vector3(nr0.x, 0.0, nr0.y))
				normals.append(Vector3(nr1.x, 0.0, nr1.y))
				normals.append(Vector3(nr1.x, 0.0, nr1.y))
				idx.append_array([base, base + 2, base + 1,
					base + 1, base + 2, base + 3])
		prev = p
	if not idx.is_empty():
		_emit_batch(mat, true, verts, normals, PackedVector2Array(),
			PackedVector2Array(), PackedColorArray(), idx)


func _sidewalk_arc_line(cc: Vector2, radius: float, a0: float, sweep: float,
		steps: int, y_top: float, patches: Array,
		ext1_dir: Vector2, ext1_len: float,
		ext2_dir: Vector2, ext2_len: float) -> void:
	# Inset curb line riding the rounded curb return of a raised corner: the
	# same concrete-edge arc the asphalt fillet uses, pushed CURB_LINE_INSET
	# into the bulb (the concrete sits on the smaller-radius side of that
	# arc). Segments are kept only where their midpoint lies in the actual
	# concrete patch polygons, so the line never runs out over the asphalt
	# bite or the corner square's trimmed slivers. Short straight extensions
	# continue past both tangent ends along the host strips, bridging the
	# quantised row trim so the arc line meets the straight strip bands
	# without a break.
	var r_near := radius - CURB_LINE_INSET
	var r_far := r_near - CURB_LINE_W
	if r_far <= 0.0:
		return
	# Quads carry [a_near, a_far, b_near, b_far, along_a, along_b, tangent]
	# so the curb-line pour gets the same transverse section joints as the
	# straight strips (UV2.y along the run, same joint spacing).
	var quads: Array = []
	var prev_near := Vector2.ZERO
	var prev_far := Vector2.ZERO
	var r_mid := (r_near + r_far) * 0.5
	var arc_len := r_mid * absf(sweep)
	var sweep_sign := 1.0 if sweep >= 0.0 else -1.0
	for k in range(steps + 1):
		var ang := a0 + sweep * float(k) / float(steps)
		var dir := Vector2(cos(ang), sin(ang))
		var pn := cc + dir * r_near
		var pf := cc + dir * r_far
		if k > 0:
			var mid := cc + dir * ((r_near + r_far) * 0.5)
			var inward := cc - mid
			if inward.length_squared() > 0.0001:
				mid += inward.normalized() * 2.0
			if _point_in_polys(mid, patches):
				var mid_ang := a0 + sweep * (float(k) - 0.5) / float(steps)
				var tang := Vector2(-sin(mid_ang), cos(mid_ang)) * sweep_sign
				var a_along := arc_len * float(k - 1) / float(steps)
				var b_along := arc_len * float(k) / float(steps)
				quads.append([prev_near, prev_far, pn, pf, a_along, b_along, tang])
		prev_near = pn
		prev_far = pf
	# Straight runs into the adjoining strips (the caller passes length 0
	# when that side has no strip / no road continuation).
	var d0 := Vector2(cos(a0), sin(a0))
	var pn0 := cc + d0 * r_near
	var pf0 := cc + d0 * r_far
	if ext1_len > 0.0:
		var qn0 := pn0 + ext1_dir * ext1_len
		var qf0 := pf0 + ext1_dir * ext1_len
		if _point_in_polys((pn0 + pf0 + qn0 + qf0) * 0.25, patches):
			var t1 := ext1_dir.normalized() if ext1_dir.length_squared() > 0.000001 else Vector2.RIGHT
			quads.append([qn0, qf0, pn0, pf0, -ext1_len, 0.0, t1])
	var a2 := a0 + sweep
	var d2 := Vector2(cos(a2), sin(a2))
	var pn2 := cc + d2 * r_near
	var pf2 := cc + d2 * r_far
	if ext2_len > 0.0:
		var qn2 := pn2 + ext2_dir * ext2_len
		var qf2 := pf2 + ext2_dir * ext2_len
		if _point_in_polys((pn2 + pf2 + qn2 + qf2) * 0.25, patches):
			var t2 := ext2_dir.normalized() if ext2_dir.length_squared() > 0.000001 else Vector2.RIGHT
			quads.append([pn2, pf2, qn2, qf2, arc_len, arc_len + ext2_len, t2])
	if quads.is_empty():
		return
	var y := y_top + CURB_LINE_LIFT
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	for q in quads:
		var a_near: Vector2 = q[0]
		var a_far: Vector2 = q[1]
		var b_near: Vector2 = q[2]
		var b_far: Vector2 = q[3]
		var a_along: float = q[4]
		var b_along: float = q[5]
		var tang: Vector2 = q[6]
		var base := verts.size()
		verts.append(Vector3(a_near.x, y, a_near.y))
		verts.append(Vector3(a_far.x, y, a_far.y))
		verts.append(Vector3(b_near.x, y, b_near.y))
		verts.append(Vector3(b_far.x, y, b_far.y))
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		uvs.append(tang)
		uvs.append(tang)
		uvs.append(tang)
		uvs.append(tang)
		uv2s.append(Vector2(0.0, a_along))
		uv2s.append(Vector2(0.0, a_along))
		uv2s.append(Vector2(0.0, b_along))
		uv2s.append(Vector2(0.0, b_along))
		idx.append(base)
		idx.append(base + 2)
		idx.append(base + 1)
		idx.append(base + 1)
		idx.append(base + 2)
		idx.append(base + 3)
	_emit_batch(_curb_line_mat(), false, verts, normals,
		uvs, uv2s, PackedColorArray(), idx)


func _sidewalk_outer_dirt(a: Vector2, b: Vector2, outward: Vector2,
		y_top: float, patches: Array) -> void:
	# Worn dirt verge along one outer edge of a raised corner bulb: tucks
	# under the concrete edge and runs ~130 px outward onto the grass with a
	# hashed per-segment wobble and per-segment tone, matching the straight
	# strip verges. `outward` points from the concrete onto the grass.
	# Segments are kept only when a probe just inside the concrete lies in
	# the poured patch polygons, so the verge never rings asphalt or trimmed
	# slivers. UV2.x is across-verge 0->1 for the verge shader.
	var edge := b - a
	var length := edge.length()
	if length < 1.0 or outward.length_squared() < 0.000001:
		return
	var dir := edge / length
	var n := outward.normalized()
	var step := 60.0 * MAP_SCALE
	var count := maxi(1, ceili(length / step))
	var y := DIRT_OUTLINE_Y + (y_top - SIDEWALK_Y) * 0.02
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uv2s := PackedVector2Array()
	var cols := PackedColorArray()
	var idx := PackedInt32Array()
	var prev_near := Vector2.ZERO
	var prev_far := Vector2.ZERO
	var prev_cn := Color.WHITE
	var prev_cf := Color.WHITE
	var prev_along := 0.0
	for k in range(count + 1):
		var base := a + dir * (length * float(k) / float(count))
		var along := length * float(k) / float(count)
		var wobble := (_hash01(base.x * 0.37 + base.y * 0.73) - 0.5) \
			* 2.0 * DIRT_OUTLINE_JITTER
		var tone := 0.85 + 0.20 * _hash01(base.x * 0.91 + base.y * 0.53 + 7.3)
		var pn := base - n * DIRT_OUTLINE_TUCK
		var pf := base + n * (DIRT_OUTLINE_W + wobble)
		var cn := DIRT_OUTLINE_TONE * tone
		var cf := DIRT_OUTLINE_FRINGE.lerp(DIRT_OUTLINE_TONE, tone * 0.65)
		if k > 0:
			# Probe just inside the concrete: only verge against poured
			# concrete is kept (never over the asphalt bite or bare grass).
			var mid_in := (base + (a + dir * (length * float(k - 1) / float(count)))) * 0.5 \
				- n * (DIRT_OUTLINE_TUCK + 4.0 * MAP_SCALE)
			if _point_in_polys(mid_in, patches):
				var vbase := verts.size()
				verts.append(Vector3(prev_near.x, y, prev_near.y))
				verts.append(Vector3(prev_far.x, y, prev_far.y))
				verts.append(Vector3(pn.x, y, pn.y))
				verts.append(Vector3(pf.x, y, pf.y))
				normals.append(Vector3.UP)
				normals.append(Vector3.UP)
				normals.append(Vector3.UP)
				normals.append(Vector3.UP)
				uv2s.append(Vector2(0.0, prev_along))
				uv2s.append(Vector2(1.0, prev_along))
				uv2s.append(Vector2(0.0, along))
				uv2s.append(Vector2(1.0, along))
				cols.append(prev_cn)
				cols.append(prev_cf)
				cols.append(cn)
				cols.append(cf)
				idx.append(vbase)
				idx.append(vbase + 2)
				idx.append(vbase + 1)
				idx.append(vbase + 1)
				idx.append(vbase + 2)
				idx.append(vbase + 3)
		prev_near = pn
		prev_far = pf
		prev_cn = cn
		prev_cf = cf
		prev_along = along
	if not idx.is_empty():
		_emit_batch(_dirt_outline_mat(), false, verts, normals,
			PackedVector2Array(), uv2s, cols, idx)


func _point_in_polys(p: Vector2, polys: Array) -> bool:
	for poly in polys:
		if Geometry2D.is_point_in_polygon(p, poly as PackedVector2Array):
			return true
	return false


func _poly_area(p: PackedVector2Array) -> float:
	# Signed shoelace area (orientation-independent magnitude).
	var a := 0.0
	var n := p.size()
	for i in range(n):
		var q0 := p[i]
		var q1 := p[(i + 1) % n]
		a += q0.x * q1.y - q1.x * q0.y
	return a * 0.5


func _poly_clear_of_bites(poly: PackedVector2Array, bites: Array) -> bool:
	# True when the polygon does not overlap any corner bite (the asphalt side
	# of a rounded curb return). Boundary touches (zero-area intersections)
	# count as clear so a pad may sit flush against the curb arc.
	for b in bites:
		for h in Geometry2D.intersect_polygons(poly, b as PackedVector2Array):
			if absf(_poly_area(h as PackedVector2Array)) > 1.0:
				return false
	return true


func _corner_trim_lists(corners: Array, rcount: int) -> Array:
	# Invert corner descriptors into per-road lists of bite polygons, tagged
	# with the road strip side they apply to (see _sidewalk_row_keep).
	var out: Array = []
	out.resize(rcount)
	for i in range(rcount):
		out[i] = []
	for c in corners:
		var cd: Dictionary = c
		var roads: Array = cd.get("roads", [])
		var sides: Array = cd.get("sides", [])
		for k in range(roads.size()):
			var ri := int(roads[k])
			if ri < 0 or ri >= rcount:
				continue
			(out[ri] as Array).append({"cc": cd["cc"], "rin": cd["rin"],
				"bite": cd["bite"], "bounds": cd["bounds"],
				"side": int(sides[k])})
	return out


func _corner_bites_for_side(list: Array, side: int) -> Array:
	var out: Array = []
	for c in list:
		if int((c as Dictionary)["side"]) == side:
			out.append(c)
	return out


func _row_hits_bite(p: Vector2, u: Vector2, hw: float, bites: Array) -> bool:
	# True when the sidewalk row (band center p, half-width hw across u) runs
	# through a corner bite (the asphalt side of a rounded curb return). The
	# AABB rejection is grown by hw because p itself can sit outside the
	# bite while one of the band edges is inside it.
	for c in bites:
		var b: Dictionary = c
		var r: Rect2 = b["bounds"]
		if p.x < r.position.x - hw or p.x > r.position.x + r.size.x + hw \
				or p.y < r.position.y - hw \
				or p.y > r.position.y + r.size.y + hw:
			continue
		var poly: PackedVector2Array = b["bite"]
		if Geometry2D.is_point_in_polygon(p, poly) \
				or Geometry2D.is_point_in_polygon(p - u * hw, poly) \
				or Geometry2D.is_point_in_polygon(p + u * hw, poly):
			return true
	return false


func _build_road_ribbons(geo: Node3D, city: Node) -> void:
	# Junctions are overlapping straight ribbons (constant width, sharp
	# crossing interior) with grass-rounded outer corners (plus curb
	# skirts), like real intersections. Ribbons are shadow receive-only
	# (see _ribbon), so tower and palm shadows visibly fall across the
	# asphalt.
	# Each distinct road width gets its own asphalt material instance
	# so painted lines keep a constant pixel width.
	# Junction-aware markings: each ribbon receives the other ribbons
	# (with grown AABBs for broadphase) so _ribbon can bake per-vertex
	# COLOR masks that stop outer edge lines / center dashes at crossing
	# asphalt instead of letting them run through the intersection.
	# Polylines + junctions + crosswalks + median runs are sampled ONCE in
	# City.get_road_frame() and shared with this builder. Re-sampling and
	# re-running the junction search in each pass roughly tripled placement
	# cost before.
	var frame: Dictionary = {}
	if city.has_method("get_road_frame"):
		frame = city.get_road_frame()
	var polys: Array = frame["polys"] if frame.has("polys") \
		else city.get_road_polylines(ROAD_SAMPLE_STEP)
	# Freeform pavement polygons mask the derived road finish (edge paint,
	# curb wall, sidewalk rows) where they overlap. Cached in City.
	var surface_maskers: Array = []
	if city.has_method("get_pavement_maskers"):
		surface_maskers = city.get_pavement_maskers()
	var t_rb := Time.get_ticks_msec()
	var t_poly := Time.get_ticks_msec()
	print("PROF-IN ribbons-sample: %d ms" % (t_poly - t_rb))
	var junctions: Array = []
	if frame.has("junctions"):
		junctions = frame["junctions"]
	elif city.has_method("get_junctions_for"):
		junctions = city.get_junctions_for(polys)
	elif city.has_method("get_junctions"):
		junctions = city.get_junctions(ROAD_SAMPLE_STEP)
	print("PROF-IN ribbons-junctions: %d ms (%d)" % [Time.get_ticks_msec() - t_poly, junctions.size()])
	# Grade separation: Y stacks by OSM layer so bridges fly over grade
	# streets instead of z-fighting them. LAYER_Y_STEP clears the curb
	# skirts (30px) plus the sidewalk stack below, so an overpass deck
	# (with its own skirts) never pierces the surface asphalt beneath.
	var max_fade := maxf(EDGE_MASK_FADE, CENTER_MASK_FADE)
	var grown: Array = []
	var grown_rects: Array = []
	for pd in polys:
		var ppts: PackedVector2Array = pd["pts"]
		var pw := float(pd["width"])
		# One shared cleaned centerline per road: the ribbon and all
		# derived strips build from it so layers never diverge.
		# Fold zone covers the sidewalk fringe (and the outward asphalt
		# shoulder) too (see _clean_road_path).
		var fringe := 0.0
		if String(pd.get("sidewalk", "both")) != "none":
			fringe = maxf(0.0, float(pd.get("sidewalk_w", 630.0)) * SIDEWALK_WIDEN + SIDEWALK_GAP) \
				+ ROAD_SHOULDER
		pd["cpath"] = _clean_road_path(ppts, pw, fringe)
		# Cache round-join rows once per road: the ribbon + both sidewalk
		# strips + curbs all build from the same cpath, and _island_rows
		# fans every joint (dicts per row). Shared, same vertices.
		pd["rows"] = (_island_rows(pd["cpath"]) as Dictionary)["rows"]
		# Masker corridors include the outward shoulder: paint/curb masks
		# and sidewalk gaps must follow the built asphalt edge. Built from
		# the cleaned cpath (what the ribbon actually pours), not the raw
		# samples, so hairpin fold zones don't leave phantom corridors.
		var cpath: PackedVector2Array = pd["cpath"]
		var gb := _poly_bounds_grown(cpath, pw * 0.5 + ROAD_SHOULDER + max_fade)
		grown.append({"pts": cpath, "width": pw,
			"half": pw * 0.5 + ROAD_SHOULDER,
			"bounds": gb, "chunks": _build_paint_chunks(cpath),
			"layer": int(pd.get("layer", 0))})
		grown_rects.append(gb)
		_report_build(lerpf(0.02, 0.08,
			float(grown.size()) / maxf(float(polys.size()), 1.0)), "Roads")
		await _build_pump()
	# Per-junction incident arms for the corner-rounding pass below.
	var t_cn := Time.get_ticks_msec()
	var arms_list := _junction_arms(polys, junctions)
	print("PROF-IN ribbons-corners: %d ms" % (Time.get_ticks_msec() - t_cn))
	# Paint-mask maskers are junction-incident roads only (not every
	# bounds-overlapping road): a paint point can only sit inside another
	# road's asphalt near a shared crossing, where both centerlines meet.
	# Bounds-overlapping-but-never-crossing pairs (parallel carriageways,
	# frontage roads merely passing by the disc) either hide under the top
	# ribbon (coincident paint, pixel-identical) or sit separate enough
	# that fading would be wrong. Incident-only keeps every visible gap
	# while cutting detailed scans from ~5-10 roads to the 2-4 that meet
	# here; roads with no junctions skip masks entirely.
	# Junction prefilter (load-time): paint only changes near a same-layer
	# junction disc, so each road also gathers its nearby junctions once.
	# Per-vertex, far-from-every-junction rows keep full paint without any
	# segment scans; near-junction rows run the exact chunked masks. Same
	# pixels, ~7/8 of the mask work skipped.
	var max_paint_hw := 0.0
	for pd0 in polys:
		max_paint_hw = maxf(max_paint_hw,
			maxf(float(pd0["width"]) * 0.5 - float(pd0.get("parking", 0.0)) - EDGE_INSET, 0.0))
	var max_jhalf := 0.0
	for jd0 in junctions:
		max_jhalf = maxf(max_jhalf, float((jd0 as Dictionary)["half"]))
	var jrects: Array = []
	for jd in junctions:
		var jp0: Vector2 = (jd as Dictionary)["pos"]
		var jr := float((jd as Dictionary)["half"]) + max_fade + max_paint_hw
		jrects.append(Rect2(jp0 - Vector2(jr, jr), Vector2(jr, jr) * 2.0))
	var jgrid := CityLayout.build_rect_grid(jrects)
	# Invert the incident arms into per-road masker sets: maskers[i] =
	# {other_road_idx: true} for every other road sharing a junction with i.
	var rcount := polys.size()
	var maskers: Array = []
	maskers.resize(rcount)
	for mi in range(rcount):
		maskers[mi] = {}
	for ji in range(junctions.size()):
		if ji >= arms_list.size():
			continue
		var entry: Dictionary = arms_list[ji]
		var roads_here: Array = []
		for a in (entry.get("arms", []) as Array):
			var ri := int((a as Dictionary)["road"])
			if ri >= 0 and ri < rcount and not roads_here.has(ri):
				roads_here.append(ri)
		for aa in range(roads_here.size()):
			for bb in range(roads_here.size()):
				if aa == bb:
					continue
				(maskers[int(roads_here[aa])] as Dictionary)[int(roads_here[bb])] = true
	# Merge-gore paint partners: a tangential slip-road nose stamps NO
	# junction disc (city.gd skips every crossing under 20 degrees on
	# purpose, so discs must never appear in a gore), which left the two
	# roads out of each other's paint-mask `others` set and the host's
	# double-yellow running straight through the flare. Each merge entry
	# is {pos, host, join, dir, host_dir, angle, half, join_half, layer}.
	# Built ONLY from frame["merges"]: never from the near_roads superset
	# below, so collinear split-way seams (beltway pieces touching end to
	# end, filtered out of the merges list by city.gd) keep their capsule
	# paint overlap and parallel carriageways never gap.
	# Dedupe: one nose appears twice (host=ramp/join=highway AND
	# host=highway/join=ramp). Group entries within 300 px and keep, per
	# nose, the entries whose HOST is the wide (through-traffic) road: that
	# is the centre line that needs the gore break; the narrow leg is the
	# ramp whose own paint tapers into it. Ties all pair up: a gateway nose
	# sits exactly on a beltway segment joint, so both adjoining pieces
	# need the break.
	var merge_partners: Array = []
	merge_partners.resize(rcount)
	for mpi in range(rcount):
		merge_partners[mpi] = {}
	var merge_noses: Array = [] # one entry per nose (ties included)
	if frame.has("merges"):
		var nose_groups: Array = [] # [{pos, members: []}]
		for m in (frame["merges"] as Array):
			var md := m as Dictionary
			var mp: Vector2 = md.get("pos", Vector2.ZERO)
			var gi := -1
			for g in range(nose_groups.size()):
				if (mp - ((nose_groups[g] as Dictionary)["pos"] as Vector2)).length() <= 300.0:
					gi = g
					break
			if gi < 0:
				nose_groups.append({"pos": mp, "members": [md]})
			else:
				((nose_groups[gi] as Dictionary)["members"] as Array).append(md)
		for g in nose_groups:
			var members: Array = (g as Dictionary)["members"]
			# Widest host wins: the through-traffic road carries the gore.
			# EVERY member tied at that width pairs up: a gateway nose lands
			# exactly on a beltway segment joint, so BOTH adjoining beltway
			# pieces (same authored width) meet the ramp at the nose and both
			# need the gore break. The narrow-host reverse entries (ramp as
			# host) sit below the max and are skipped; their pairs are the
			# same undirected pairs the wide entries already add.
			var maxw := -1.0
			for md2 in members:
				var hw2 := int((md2 as Dictionary).get("host", -1))
				if hw2 >= 0 and hw2 < rcount:
					maxw = maxf(maxw,
						float((polys[hw2] as Dictionary).get("width", 0.0)))
			for md2 in members:
				var mh := int((md2 as Dictionary).get("host", -1))
				var mb := int((md2 as Dictionary).get("join", -1))
				if mh < 0 or mb < 0 or mh >= rcount or mb >= rcount \
						or mh == mb:
					continue
				if float((polys[mh] as Dictionary).get("width", 0.0)) \
						< maxw - 1.0:
					continue
				merge_noses.append(md2)
				# Same grade layer only: an overpass endpoint above another
				# deck is not a merge (same rule as the junction grade rule).
				if int((polys[mh] as Dictionary).get("layer", 0)) \
						!= int((polys[mb] as Dictionary).get("layer", 0)):
					continue
				(merge_partners[mh] as Dictionary)[mb] = true
				(merge_partners[mb] as Dictionary)[mh] = true
	# Sidewalk row masking additionally needs every same-grade road whose
	# asphalt can overlap the strip band, not only junction-incident roads: a
	# ring road's outer strip runs straight through the mouth of an avenue arm
	# that starts inside the ring (no junction is stamped there at all), so the
	# raised concrete painted across the approach lanes. The exact row test in
	# _sidewalk_row_keep/_marking_keep only drops rows that really are inside
	# the other corridor (and honours flat butt caps), so this is a superset
	# that cannot invent gaps along parallel split-road seams.
	var road_grid := CityLayout.build_rect_grid(grown_rects)
	var near_roads: Array = []
	near_roads.resize(rcount)
	for i in range(rcount):
		var pd_n: Dictionary = polys[i]
		var hw_n := float(pd_n["width"]) * 0.5 + ROAD_SHOULDER
		var sw_n := float(pd_n.get("sidewalk_w", 630.0)) * SIDEWALK_WIDEN
		var lyr_n := int(pd_n.get("layer", 0))
		var q_n: Rect2 = (grown_rects[i] as Rect2).grow(hw_n + sw_n + 120.0)
		var out_n: Array = []
		for qri in CityLayout.query_rect_grid(road_grid, q_n):
			if qri == i or qri < 0 or qri >= grown.size():
				continue
			var rg: Dictionary = grown[qri]
			if int(rg["layer"]) != lyr_n:
				continue
			if not (rg["bounds"] as Rect2).intersects(q_n):
				continue
			out_n.append(qri)
		near_roads[i] = out_n
	for i in range(rcount):
		var pd: Dictionary = polys[i]
		var w := float(pd["width"])
		var ilayer := int(pd.get("layer", 0))
		var others: Array = []
		var seen_other := {}
		for rb in (maskers[i] as Dictionary).keys():
			var rbi := int(rb)
			if rbi == i or rbi < 0 or rbi >= grown.size():
				continue
			others.append(grown[rbi])
			seen_other[rbi] = true
		# Merge-gore partners join the same paint-mask set: the joining
		# road's capsule corridor (its centreline extends join_half past
		# the nose) opens the host's centre/lane/edge paint into a gore,
		# and the host's corridor stops the ramp's own paint where it
		# lands on the highway. Junction-incident only above; merges only
		# here; split-way seams in neither, so their paint stays whole.
		if i < merge_partners.size():
			for rb2 in (merge_partners[i] as Dictionary).keys():
				var rbi2 := int(rb2)
				if rbi2 == i or rbi2 < 0 or rbi2 >= grown.size():
					continue
				if seen_other.has(rbi2):
					continue
				seen_other[rbi2] = true
				others.append(grown[rbi2])
		# Nearby same-layer junctions for this road (generous query rect =
		# road bounds grown by max junction reach; exact per-vertex distance
		# check in _ribbon keeps this a safe superset). Merge noses ride
		# the same jpos/jhalf arrays with a gore radius of host half +
		# join half, so _ribbon's need_detail prefilter scans the whole
		# flare. The gate is on `others`, not on junctions: a road with a
		# merge but no junction incident still gets its noses.
		var jpos := PackedVector2Array()
		var jhalf := PackedFloat32Array()
		if not others.is_empty():
			if not junctions.is_empty():
				var qrect := (grown_rects[i] as Rect2).grow(
					max_paint_hw + max_jhalf)
				for qji in CityLayout.query_rect_grid(jgrid, qrect):
					var jd2: Dictionary = junctions[qji]
					if int(jd2.get("layer", 0)) != ilayer:
						continue
					jpos.append(jd2["pos"])
					jhalf.append(float(jd2["half"]))
			for mn in merge_noses:
				var mh := int((mn as Dictionary).get("host", -1))
				var mb := int((mn as Dictionary).get("join", -1))
				if i != mh and i != mb:
					continue
				if int((mn as Dictionary).get("layer", 0)) != ilayer:
					continue
				jpos.append((mn as Dictionary)["pos"])
				jhalf.append(float((mn as Dictionary).get("half", 0.0)) \
					+ float((mn as Dictionary).get("join_half", 0.0)))
		# Quantized sublevel + layer band (see _road_y): overlaps resolve
		# with tight clip planes while the stack stays under the player.
		# Two-way roads always get a yellow centre line; one-way roads get
		# a white lane divider (never a yellow "oncoming" line). This keeps
		# the paint truthful about the traffic direction AI now follows.
		var cstyle := center_style_idx(String(pd.get("center", "dashed_white")))
		var oneway_road := bool(pd.get("oneway", false))
		if oneway_road:
			if cstyle == 0:
				cstyle = 1
		else:
			cstyle = 0 if cstyle != 2 else 2
		# Divided avenues reserve their center for the raised median, so the
		# shader must not paint a center line or burnish center-lane tracks
		# there (visible where the island gaps at junctions/crossings).
		# Narrow medians build no island (see City.get_median_runs), so they
		# keep their paint instead of showing a bald unpainted band.
		var median_half := 0.0
		if String(pd.get("divider", "none")) == "median" \
				and CityLayout.median_island_qualifies(w):
			median_half = MEDIAN_PAINT_HALF
		var parking_w := float(pd.get("parking", 0.0))
		_ribbon(geo, pd["pts"], w, _road_y(i, rcount, ilayer),
			_road_mat(w, int(pd.get("lanes", 2)), cstyle, median_half,
				parking_w),
			others, pd["cpath"], jpos, jhalf, pd.get("rows", []), parking_w,
			surface_maskers)
		_report_build(lerpf(0.08, 0.34,
			float(i + 1) / maxf(float(rcount), 1.0)), "Roads")
		await _build_pump()
	print("PROF-IN ribbons-asphalt: %d ms" % (Time.get_ticks_msec() - t_rb))
	# Rounded outer corners sit above every ribbon of their own layer (one
	# shared Y per layer) so the fillets never Z-fight, still below zebras.
	_report_build(0.34, "Junctions")
	# Asphalt corridors at this grade, shared by the corner-patch clip: a wide
	# shallow-angle corner can reach into a block where a third road passes, so
	# the raised bulb must be trimmed against those lanes (see
	# _corner_sidewalk_patch). Built from the same cached cpath the ribbons use.
	var clip_corridors := _road_clip_corridors(polys)
	var clip_rects: Array = []
	for ccd in clip_corridors:
		clip_rects.append((ccd as Dictionary)["bounds"])
	var clip_grid := CityLayout.build_rect_grid(clip_rects)
	# Fillet pass also returns the raised sidewalk corner descriptors: the
	# rounded curb-return bulbs + the asphalt bites the sidewalk rows trim
	# against, and the corner set the crosswalk ramp pads clip to.
	var corners: Array = await _build_junction_fillets_layered(geo, junctions,
		arms_list, polys, rcount, clip_corridors, clip_grid)
	await _build_continuation_patches(geo, junctions, arms_list, rcount)
	# End-to-end seam wedges (beltway piece joints etc.): plain asphalt,
	# no paint or junction geometry. Guarded: older frames have no key.
	var seam_items: Array = frame["seams"] if frame.has("seams") else []
	await _build_seam_patches(geo, seam_items, rcount)
	print("PROF-IN ribbons-corners-build: %d ms" % (Time.get_ticks_msec() - t_rb))
	var t_sw := Time.get_ticks_msec()
	_report_build(0.45, "Sidewalks")
	await _build_sidewalks(geo, polys, grown, maskers,
		_corner_trim_lists(corners, rcount), near_roads, surface_maskers)
	print("PROF-IN ribbons-sidewalks: %d ms" % (Time.get_ticks_msec() - t_sw))
	# Zebra items are shared: medians gap at crossings (below), then the
	# crosswalk pass stamps the paint.
	var t_zx := Time.get_ticks_msec()
	var zebra_items: Array = frame["zebras"] if frame.has("zebras") \
		else _crosswalk_items(city, polys, junctions)
	print("PROF-IN ribbons-zebraitems: %d ms" % (Time.get_ticks_msec() - t_zx))
	var median_runs: Array = frame["medians"] if frame.has("medians") else []
	_report_build(0.66, "Medians")
	await _build_medians(geo, polys, junctions, zebra_items, median_runs)
	print("PROF-IN ribbons-sidewalk+median: %d ms" % (Time.get_ticks_msec() - t_rb))
	_report_build(0.89, "Crosswalks")
	await _build_crosswalks_cached(geo, city, polys, junctions, zebra_items)
	print("PROF-IN ribbons-crosswalks: %d ms" % (Time.get_ticks_msec() - t_rb))
	# Brick-red tactile bands on every zebra landing (the reference's curved
	# corner paving, in the old pads' truncated-dome relief). Built after the
	# crosswalks so they ride above the finished raised sidewalk and the
	# corner bulbs.
	_report_build(0.90, "Ramps")
	await _build_tactile_paving(geo, polys, zebra_items, corners, rcount)
	print("PROF-IN ribbons-ramps: %d ms" % (Time.get_ticks_msec() - t_rb))
	# Parked cars are static street furniture: merge their body/lamp quads
	# into the same material+cell batches as the asphalt and towers (no
	# per-car ActorMirror node, no per-car draw call).
	_report_build(0.91, "Parked Cars")
	var parked := _build_parked_cars(geo, city)
	print("PROF-IN parked-cars: %d ms (%d)" % [
		Time.get_ticks_msec() - t_rb, parked])


func _build_parked_cars(parent: Node3D, city: Node) -> int:
	if city == null or not city.has_method("get_parking_spots"):
		return 0
	if CAR_BODY_TEX == null:
		return 0
	var spots: Array = city.call("get_parking_spots")
	_parked_instances.clear()
	if spots.is_empty():
		return 0
	_parked_instances.resize(spots.size())
	var tex_size := CAR_BODY_TEX.get_size()
	if tex_size.x < 1.0:
		return 0
	var sc := PARKED_CAR_TARGET_LENGTH / tex_size.x
	var w := tex_size.x * sc
	var h := tex_size.y * sc
	var quad := QuadMesh.new()
	quad.size = Vector2(w, h)
	# One MultiMesh per paint tint for the body layer. A MultiMesh (rather than
	# an ArrayMesh) is what lets one knocked car hide just its own instances.
	var groups := {}
	for i in range(spots.size()):
		var spot: Dictionary = spots[i]
		var tint := clampi(int(spot.get("tint", 0)), 0,
			ParkedCarScript.TINTS.size() - 1)
		if not groups.has(tint):
			groups[tint] = []
		(groups[tint] as Array).append({"i": i, "pos": spot["pos"],
			"yaw": float(spot["yaw"])})
	for tint in groups.keys():
		var items: Array = groups[tint]
		var mm := _parked_multimesh(quad, items, PARKED_CAR_Y)
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "ParkedBodies%d" % int(tint)
		mmi.multimesh = mm
		mmi.material_override = _parked_body_mat(int(tint))
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		mmi.custom_aabb = _parked_items_aabb(items, PARKED_CAR_Y, w, h)
		# Same off-screen-caster rule as towers: a parked row just outside
		# the view still throws a shadow into it at low sun.
		mmi.extra_cull_margin = PARKED_SHADOW_MARGIN
		parent.add_child(mmi)
		for n in range(items.size()):
			_parked_instances[int((items[n] as Dictionary)["i"])] = {
				"body": [mm, n]}
	# Untinted lamp/glass layer: one MultiMesh for every slot.
	var litems: Array = []
	for i in range(spots.size()):
		var spot2: Dictionary = spots[i]
		litems.append({"i": i, "pos": spot2["pos"],
			"yaw": float(spot2["yaw"])})
	var lmm := _parked_multimesh(quad, litems, PARKED_CAR_LIGHT_Y)
	var lmmi := MultiMeshInstance3D.new()
	lmmi.name = "ParkedLights"
	lmmi.multimesh = lmm
	lmmi.material_override = _parked_lights_mat()
	lmmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	lmmi.custom_aabb = _parked_items_aabb(litems, PARKED_CAR_LIGHT_Y, w, h)
	parent.add_child(lmmi)
	for n in range(litems.size()):
		var rec: Dictionary = _parked_instances[n]
		rec["lights"] = [lmm, n]
	# A rebuild can happen after cars were knocked loose (building-only edits
	# keep their rigid bodies); keep those slots hidden.
	if city.has_method("get_parked_knocked"):
		for slot in city.call("get_parked_knocked"):
			_hide_parked_instances(int(slot))
	return spots.size()


func _parked_multimesh(quad: QuadMesh, items: Array, y: float) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = quad
	mm.instance_count = items.size()
	for n in range(items.size()):
		var e: Dictionary = items[n]
		mm.set_instance_transform(n, _parked_xform(e["pos"], float(e["yaw"]), y))
	return mm


func _parked_xform(pos: Vector2, yaw: float, y: float) -> Transform3D:
	# Same basis as the old baked quads / ActorMirror3D: +X is the car nose,
	# the image top points north, and the quad lies flat with a -90deg X tilt.
	var basis := Basis(Vector3.UP, -yaw) * Basis(Vector3.RIGHT, -PI * 0.5)
	return Transform3D(basis, Vector3(pos.x, y, pos.y))


func _parked_items_aabb(items: Array, y: float, w: float, h: float) -> AABB:
	if items.is_empty():
		return AABB()
	var r := maxf(w, h) * 0.5
	var lo := Vector3(1e20, y - 40.0, 1e20)
	var hi := Vector3(-1e20, y + 40.0, -1e20)
	for e in items:
		var p: Vector2 = (e as Dictionary)["pos"]
		lo = Vector3(minf(lo.x, p.x - r), lo.y, minf(lo.z, p.y - r))
		hi = Vector3(maxf(hi.x, p.x + r), hi.y, maxf(hi.z, p.y + r))
	return AABB(lo, hi - lo)


func _parked_body_mat(tint_idx: int) -> ShaderMaterial:
	if _parked_body_mats.has(tint_idx):
		return _parked_body_mats[tint_idx]
	var m := ShaderMaterial.new()
	m.shader = CAR_PAINT_SHADER
	m.set_shader_parameter("albedo_texture", CAR_BODY_TEX)
	m.set_shader_parameter("tint", ParkedCarScript.TINTS[tint_idx])
	# Same sky/cloud sheen as traffic, seeded per paint so a row of parked
	# cars does not mirror one identical patch.
	m.set_shader_parameter("cloud_seed",
		Vector2(2.3 * float(tint_idx), 1.7 * float(tint_idx) + 0.5))
	_parked_body_mats[tint_idx] = m
	return m


func _parked_lights_mat() -> StandardMaterial3D:
	if _parked_lights != null:
		return _parked_lights
	var m := StandardMaterial3D.new()
	m.albedo_texture = CAR_LIGHTS_TEX
	m.albedo_color = Color.WHITE
	m.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	m.roughness = 1.0
	m.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	m.alpha_scissor_threshold = 0.5
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	_parked_lights = m
	return m


## Hide the batched body + lamp quads of one knocked parked car. The dynamic
## RigidBody (parked_car.gd) takes over its visuals at the same pose.
func _hide_parked_instances(slot: int) -> void:
	if slot < 0 or slot >= _parked_instances.size():
		return
	var rec: Variant = _parked_instances[slot]
	if not (rec is Dictionary):
		return
	var body: Array = (rec as Dictionary).get("body", [])
	if body.size() >= 2:
		_hide_mm_instance(body[0] as MultiMesh, int(body[1]))
	var lights: Array = (rec as Dictionary).get("lights", [])
	if lights.size() >= 2:
		_hide_mm_instance(lights[0] as MultiMesh, int(lights[1]))


func _on_parked_car_knocked(slot: int) -> void:
	_hide_parked_instances(slot)


# ---------------------------------------------------------------- derived street layers

func _flat_strip(parent: Node3D, pts: PackedVector2Array,
		lateral_offset: float, strip_w: float, y: float, mat: Material,
		curb_drop: float = 12.0, curb_mat: Material = null,
		rows_cache: Array = [], row_keep: Array = [],
		curb_line: bool = false, dirt_apron: bool = false) -> void:
	# Flat concrete strip following a center line, offset laterally by
	# `lateral_offset` (signed, along the fan normal). Round joins via
	# _island_rows so sidewalks turn smoothly instead of miter-spiking.
	# Optional vertical curb skirts (curb_drop/curb_mat) drop from the
	# slab edges so the strip reads elevated above the roadway/grass.
	# `row_keep`: optional per-row booleans; false rows break the strip
	# (used to gap raised sidewalks where they cross a junction mouth, so
	# the higher concrete never paints over the crossing asphalt).
	# Rows are computed ONCE and shared with the curb walls: the old path
	# ran _island_rows twice per strip (top + _strip_curb recompute),
	# doubling fan + dict allocations for all ~4600 Detroit sidewalks.
	# Same vertices, half the CPU. Callers pass the road's cached rows
	# (same cpath as the ribbon) so all strips share one fan.
	# `dirt_apron`: EXTREME-only worn dirt verge on the grass outside the
	# outer edge (skipped for bridge sidewalks and below EXTREME, where no
	# verge geometry is emitted). Gated by the same `row_keep`, so it stops
	# exactly where the slab gaps.
	if pts.size() < 2:
		return
	var closed_path := pts.size() >= 4 \
		and pts[0].distance_to(pts[pts.size() - 1]) < 2.0
	var loop_total := 0.0
	if closed_path:
		for i in range(pts.size() - 1):
			loop_total += pts[i].distance_to(pts[i + 1])
	var rows: Array = rows_cache if rows_cache.size() >= 2 \
		else (_island_rows(pts) as Dictionary)["rows"]
	if rows.size() < 2:
		return
	var hw := strip_w * 0.5
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	# Optional inset curb line: a narrow band hugging the road-facing edge.
	# The road-facing edge is the one closer to lateral 0, so its inward
	# offset direction is the opposite sign of the strip offset. Built in
	# the same row loop as the slab so the line gaps exactly where the slab
	# gaps (junction mouths / corner bites).
	var line_near := 0.0
	var line_far := 0.0
	if curb_line:
		var inner_sign := -1.0 if lateral_offset > 0.0 else 1.0
		line_near = lateral_offset + inner_sign * (hw - CURB_LINE_INSET)
		line_far = line_near - inner_sign * CURB_LINE_W
	# Worn dirt verge on the grass outside the outer edge (EXTREME only):
	# tucks under the slab lip and runs ~130 px outward with a per-row
	# jittered edge. Same row loop and gaps as the slab.
	var dirt_tuck := 0.0
	var dirt_base := 0.0
	var dirt_y := 0.0
	if dirt_apron:
		var outer_sign := 1.0 if lateral_offset > 0.0 else -1.0
		dirt_tuck = lateral_offset + outer_sign * (hw - DIRT_OUTLINE_TUCK)
		dirt_base = lateral_offset + outer_sign * (hw + DIRT_OUTLINE_W)
		# Near-grass level with a sliver of per-road epsilon so overlapping
		# aprons at corners never sit coplanar and shimmer.
		dirt_y = DIRT_OUTLINE_Y + (y - SIDEWALK_Y) * 0.02
	var line_verts := PackedVector3Array()
	var line_normals := PackedVector3Array()
	var line_uvs := PackedVector2Array()
	var line_uv2s := PackedVector2Array()
	var line_idx := PackedInt32Array()
	var line_prev_kept := false
	var line_first_row0 := false
	var dirt_verts := PackedVector3Array()
	var dirt_normals := PackedVector3Array()
	var dirt_uv2s := PackedVector2Array()
	var dirt_cols := PackedColorArray()
	var dirt_idx := PackedInt32Array()
	var dirt_prev_kept := false
	var dirt_first_row0 := false
	for ri in range(rows.size()):
		var rd: Dictionary = rows[ri]
		var p: Vector2 = rd["c"]
		var u: Vector2 = rd["u"]
		var along: float = rd["along"]
		var c := p + u * lateral_offset
		verts.append(Vector3(c.x - u.x * hw, y, c.y - u.y * hw))
		verts.append(Vector3(c.x + u.x * hw, y, c.y + u.y * hw))
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		# UV carries the world-space +along tangent: `u` is the lateral fan
		# normal, so the tangent is (u.y, -u.x). The sidewalk shader uses it
		# to tilt the recessed joint walls the correct way through curves
		# and rotated roads (see sidewalk.gdshader); roof caps reuse the
		# same shader with show_joints=false and never read it.
		# UV2: world-scale px (lateral -hw..+hw, along).
		var tang := Vector2(u.y, -u.x)
		uvs.append(tang)
		uvs.append(tang)
		uv2s.append(Vector2(-hw, along))
		uv2s.append(Vector2(hw, along))
		var b := verts.size()
		var row_kept := b > 2 and (row_keep.is_empty() \
				or (bool(row_keep[ri]) and bool(row_keep[ri - 1])))
		if row_kept:
			# Direct appends: append_array([...]) allocates a throwaway
			# Array per row and measured ~3.7x slower for six indices.
			idx.append(b - 4)
			idx.append(b - 2)
			idx.append(b - 3)
			idx.append(b - 3)
			idx.append(b - 2)
			idx.append(b - 1)
			if curb_line:
				var ln := line_verts.size()
				var an := p + u * line_near
				var af := p + u * line_far
				var yl := y + CURB_LINE_LIFT
				line_verts.append(Vector3(an.x, yl, an.y))
				line_verts.append(Vector3(af.x, yl, af.y))
				line_normals.append(Vector3.UP)
				line_normals.append(Vector3.UP)
				# Same tangent + along as the slab row so the curb-line
				# pour carries the same transverse section joints (same
				# joint_spacing phase) instead of a solid color.
				line_uvs.append(tang)
				line_uvs.append(tang)
				line_uv2s.append(Vector2(0.0, along))
				line_uv2s.append(Vector2(0.0, along))
				# The line arrays are COMPACTED (skipped rows append
				# nothing), so only bridge to the previous pair when the
				# previous row was actually kept. Indexing the last pair
				# across a junction gap would draw a long band over the
				# intersection asphalt.
				if ln > 0 and line_prev_kept:
					line_idx.append(ln - 2)
					line_idx.append(ln)
					line_idx.append(ln - 1)
					line_idx.append(ln - 1)
					line_idx.append(ln)
					line_idx.append(ln + 1)
				if ri == 0:
					line_first_row0 = true
				line_prev_kept = true
			if dirt_apron:
				# Worn verge: tucks under the slab lip, runs ~130 px outward
				# with a hashed per-row wobble so the outer edge reads
				# organic. UV2.x is across-verge 0->1 for the verge shader's
				# dirt->thin-grass profile; tone varies per row.
				var seed := along * 0.73 + lateral_offset * 0.37
				var wobble := (_hash01(seed) - 0.5) * 2.0 * DIRT_OUTLINE_JITTER
				var tone := 0.85 + 0.20 * _hash01(seed * 1.71 + 13.7)
				var dn := dirt_verts.size()
				var dan := p + u * dirt_tuck
				var daf := p + u * (dirt_base + wobble)
				dirt_verts.append(Vector3(dan.x, dirt_y, dan.y))
				dirt_verts.append(Vector3(daf.x, dirt_y, daf.y))
				dirt_normals.append(Vector3.UP)
				dirt_normals.append(Vector3.UP)
				dirt_uv2s.append(Vector2(0.0, along))
				dirt_uv2s.append(Vector2(1.0, along))
				dirt_cols.append(DIRT_OUTLINE_TONE * tone)
				dirt_cols.append(DIRT_OUTLINE_FRINGE.lerp(
					DIRT_OUTLINE_TONE, tone * 0.65))
				# COMPACTED like the curb line: bridge only across kept
				# rows so no band crosses a junction gap.
				if dn > 0 and dirt_prev_kept:
					dirt_idx.append(dn - 2)
					dirt_idx.append(dn)
					dirt_idx.append(dn - 1)
					dirt_idx.append(dn - 1)
					dirt_idx.append(dn)
					dirt_idx.append(dn + 1)
				if ri == 0:
					dirt_first_row0 = true
				dirt_prev_kept = true
		else:
			line_prev_kept = false
			dirt_prev_kept = false
	if closed_path and loop_total > 0.0:
		var last := rows.size() - 1
		if row_keep.is_empty() \
				or (bool(row_keep[last]) and bool(row_keep[0])):
			var b2 := verts.size()
			verts.append(verts[0])
			verts.append(verts[1])
			normals.append(Vector3.UP)
			normals.append(Vector3.UP)
			uvs.append(uvs[0])
			uvs.append(uvs[1])
			uv2s.append(Vector2(uv2s[0].x, loop_total))
			uv2s.append(Vector2(uv2s[1].x, loop_total))
			idx.append(b2 - 2)
			idx.append(b2)
			idx.append(b2 - 1)
			idx.append(b2 - 1)
			idx.append(b2)
			idx.append(b2 + 1)
			if curb_line and line_first_row0 and line_prev_kept \
					and line_verts.size() >= 4:
				var ll := line_verts.size()
				line_idx.append(ll - 2)
				line_idx.append(0)
				line_idx.append(ll - 1)
				line_idx.append(ll - 1)
				line_idx.append(0)
				line_idx.append(1)
			if dirt_apron and dirt_first_row0 and dirt_prev_kept \
					and dirt_verts.size() >= 4:
				var dl := dirt_verts.size()
				dirt_idx.append(dl - 2)
				dirt_idx.append(0)
				dirt_idx.append(dl - 1)
				dirt_idx.append(dl - 1)
				dirt_idx.append(0)
				dirt_idx.append(1)
	# Sidewalk tops never cast; the curb walls do (batched separately).
	_emit_batch(mat, false, verts, normals, uvs, uv2s,
		PackedColorArray(), idx)
	if not line_idx.is_empty():
		_emit_batch(_curb_line_mat(), false, line_verts, line_normals,
			line_uvs, line_uv2s, PackedColorArray(),
			line_idx)
	if not dirt_idx.is_empty():
		_emit_batch(_dirt_outline_mat(), false, dirt_verts, dirt_normals,
			PackedVector2Array(), dirt_uv2s, dirt_cols,
			dirt_idx)
	if curb_mat != null:
		_curb_from_rows(parent, rows, lateral_offset, strip_w * 0.5,
			y, y - curb_drop, curb_mat, closed_path, loop_total,
			row_keep, row_keep)


func _strip_curb(parent: Node3D, pts: PackedVector2Array, lateral_offset: float, strip_w: float, y_top: float, y_bottom: float, mat: Material) -> void:
	# Vertical curb skirts along both strip edges (see _ribbon_curb).
	# Round-join version: same fan rows as _flat_strip top.
	if mat == null or pts.size() < 2:
		return
	var rows: Array = (_island_rows(pts) as Dictionary)["rows"]
	if rows.size() < 2:
		return
	_curb_from_rows(parent, rows, lateral_offset, strip_w * 0.5, y_top, y_bottom, mat)


func _build_sidewalks(geo: Node3D, polys: Array, grown: Array = [],
		maskers: Array = [], corner_trims: Array = [],
		near_roads: Array = [], surface_maskers: Array = []) -> void:
	# Derived sidewalk slabs flanking each road (none/both/left/right).
	# Sidewalks are the RAISED layer now (curb above the flush roadway and
	# the floor slabs), so overlapping slabs at corners would paint
	# concrete over a junction's asphalt. `maskers` (built by the ribbon
	# pass) names the roads sharing a junction with each road; rows whose
	# strip sits over one of those corridors are gapped, so the sidewalk
	# stops at the crossing curb. Per-road Y steps still avoid Z-fighting
	# between remaining overlaps.
	# Grey noisy concrete (see sidewalk.gdshader, world-space so slabs
	# share one seamless surface). Inner edges tuck just under the asphalt
	# lip (small negative SIDEWALK_GAP) so no seam shows without covering
	# the outer road edge line. The shader also gives the slab a broad
	# rough specular sheen and recesses the transverse expansion joints
	# (normal tilt + contact AO); _flat_strip packs the world +along
	# tangent into UV so those groove walls tilt correctly through curves.
	# Strips build from the road's cleaned centerline (same path as the
	# ribbon) so they never diverge from the asphalt on curves.
	var mat := ShaderMaterial.new()
	mat.shader = SIDEWALK_SHADER
	QualitySettings.shade(mat)
	var curb := _flat_mat(SIDEWALK_CURB_COLOR, 0.95)
	var count := polys.size()
	for i in range(count):
		var pd: Dictionary = polys[i]
		var side: String = String(pd.get("sidewalk", "both"))
		if side == "none":
			continue
		# Sidewalk strips start at the asphalt edge, which is grown outward
		# by the shoulder (see ROAD_SHOULDER).
		var hw := float(pd["width"]) * 0.5 + ROAD_SHOULDER
		var sw := float(pd.get("sidewalk_w", 630.0)) * SIDEWALK_WIDEN
		var y := _sidewalk_y(i, count, int(pd.get("layer", 0)))
		var cpath: PackedVector2Array = pd.get("cpath", pd["pts"])
		var rows_cache: Array = pd.get("rows", [])
		# Worn verges sit on the grass beside the slab, so only at-grade
		# roads get one (bridge sidewalks have no grass beside them) — and
		# only on EXTREME (detail_level 3). Lower tiers emit no verge
		# geometry at all and keep a clean lawn.
		var at_grade := int(pd.get("layer", 0)) == 0
		var verge := at_grade and QualitySettings.shader_detail >= 3
		# Crossing corridors for this road (same junction-incident set the
		# paint masks use), plus every same-grade road whose asphalt AABB can
		# reach this strip band. Only the incident set is useful for paint, but
		# a raised slab must also stop where a road overlaps it without a
		# stamped junction (roundabout ring vs. an arm starting inside it).
		var others: Array = []
		var seen_other := {}
		if i < maskers.size():
			for rb in (maskers[i] as Dictionary).keys():
				var rbi := int(rb)
				if rbi >= 0 and rbi < grown.size() and rbi != i:
					others.append(grown[rbi])
					seen_other[rbi] = true
		if i < near_roads.size():
			for rb2 in (near_roads[i] as Array):
				var rj := int(rb2)
				if rj == i or rj < 0 or rj >= grown.size() \
						or seen_other.has(rj):
					continue
				others.append(grown[rj])
				seen_other[rj] = true
		if side == "both" or side == "left":
			var off_l := -(hw + SIDEWALK_GAP + sw * 0.5)
			var bites_l: Array = []
			if i < corner_trims.size():
				bites_l = _corner_bites_for_side(corner_trims[i], -1)
			_flat_strip(geo, cpath, off_l, sw, y, mat, SIDEWALK_CURB_DROP,
				curb, rows_cache,
				_sidewalk_row_keep(rows_cache, off_l, sw, others, bites_l,
					true, surface_maskers), true, verge)
		if side == "both" or side == "right":
			var off_r := hw + SIDEWALK_GAP + sw * 0.5
			var bites_r: Array = []
			if i < corner_trims.size():
				bites_r = _corner_bites_for_side(corner_trims[i], 1)
			_flat_strip(geo, cpath, off_r, sw, y, mat, SIDEWALK_CURB_DROP,
				curb, rows_cache,
				_sidewalk_row_keep(rows_cache, off_r, sw, others, bites_r,
					true, surface_maskers), true, verge)
		_report_build(lerpf(0.45, 0.66,
			float(i + 1) / maxf(float(count), 1.0)), "Sidewalks")
		await _build_pump()


func _sidewalk_row_keep(rows: Array, lateral_offset: float, strip_w: float,
		others: Array, bites: Array = [], flat_caps: bool = true,
		surface_maskers: Array = []) -> Array:
	# Per-row keep mask for one raised sidewalk strip: drop rows whose
	# band lies over a crossing road's asphalt. The strip used to hide
	# *below* the ribbons, so that overlap was invisible; raising it means
	# the sidewalk would cover the junction mouth and its paint. Both strip
	# edges plus the center are tested so oblique crossings cut cleanly
	# instead of leaving a corner overhang. An empty result means "keep
	# every row" (no crossings).
	#
	# The row test is a cheap AABB broadphase against the incident crossing
	# corridors, then the exact shrunken corridor distance for the few rows
	# that pass it. Do NOT gate this on a junction-disc radius again: at a
	# skewed crossing the offset strip re-enters the crossing corridor far
	# beyond the disc, and the old prefilter left whole sidewalk blocks
	# painted across the other road.
	# The corridor is shrunk by one row step on purpose: rows are sampled
	# every ROAD_SAMPLE_STEP, so cutting exactly at the curb would leave a
	# grass sliver up to one step wide. A small deliberate overlap tucks
	# the sidewalk end under the crossing curb instead.
	# `flat_caps` keeps that crossing corridor honest at a T-junction: the
	# ending road's asphalt stops on a butt cross-section, so its corridor
	# must not reach around the end point and erase the crossing road's
	# opposite sidewalk (see _marking_keep).
	var keep: Array = []
	if (others.is_empty() and bites.is_empty() and surface_maskers.is_empty()) \
			or rows.is_empty():
		return keep
	var hw := strip_w * 0.5
	for rd in rows:
		var c: Vector2 = (rd as Dictionary)["c"]
		var u: Vector2 = (rd as Dictionary)["u"]
		var p := c + u * lateral_offset
		var row_keep := true
		# Broadphase first: a road can only affect this row if its grown AABB
		# is within one band half-width of the row center. This is a handful
		# of float compares against 2-4 incident roads, so it already skips
		# almost every row on a long block; the old junction-disc prefilter
		# was also *wrong* at skewed crossings (the offset strip re-enters the
		# crossing corridor far beyond the disc), leaving sidewalk blocks
		# painted across the other road.
		var near_roads := _collect_mask_roads(p, others, hw)
		if not near_roads.is_empty():
			# Flat caps: a T-junction stub that ends just past the crossing
			# centerline has a butt end, so its corridor must not erase the
			# crossing road's FAR sidewalk (no asphalt reaches out there).
			# The old capsule end cap left a grass notch in that sidewalk.
			var kin := _marking_keep(p - u * hw, near_roads, 0.0,
				-ROAD_SAMPLE_STEP, flat_caps)
			var kout := 1.0
			if kin > 0.5:
				kout = _marking_keep(p + u * hw, near_roads, 0.0,
					-ROAD_SAMPLE_STEP, flat_caps)
			row_keep = kin > 0.5 and kout > 0.5
		# Rounded sidewalk corners: a row that runs through a corner bite
		# would paint concrete over the asphalt curb return, so it is gapped
		# there. The smooth corner patch (built with the asphalt fillet)
		# fills the bulb above both strips.
		if row_keep and not bites.is_empty() \
				and _row_hits_bite(p, u, hw, bites):
			row_keep = false
		# A pavement polygon cuts the whole 60 px raised row it touches (the
		# same row quantization junction gaps use; Phase 3 adds the exact
		# driveway ramp). The curb drop follows the same row_keep.
		if row_keep and not surface_maskers.is_empty() \
				and CityLayout.row_hits_surfaces(p, u, hw, surface_maskers):
			row_keep = false
		keep.append(row_keep)
	return keep


func _floor_y(i: int) -> float:
	# Stacked just above the flush street surface: overlapping slabs
	# resolve without shimmer, still below the raised sidewalk curb.
	return FLOOR_Y_BASE + minf(float(i) * FLOOR_Y_STEP, FLOOR_STACK_BUDGET)


func _rounded_rect_poly(center: Vector2, size: Vector2,
		radius: float) -> PackedVector2Array:
	# Axis-aligned rounded rect outline (CCW in Y-down 2D): straight
	# edges plus an arc fan per corner. Radius clamps to half the
	# smaller side (0 = sharp rect).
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
		for k in range(FLOOR_CORNER_SEGS + 1):
			var a := a0 + PI * 0.5 * float(k) / float(FLOOR_CORNER_SEGS)
			out.append(cc + Vector2(cos(a), sin(a)) * r)
	return out


func _build_floors(geo: Node3D, city: Node) -> void:
	# Placeable block-sidewalk slabs: rounded-corner concrete brick caps with
	# curb skirts, no colliders (walkable). Detailed running-bond pavers
	# (see floor_pavers.gdshader) with the sidewalk's grain / stain / crack /
	# sheen stack, so the pour reads as brick flooring instead of a flat fill.
	# Floors are authored as block-sized rectangles on a city grid, which
	# means a diagonal avenue slices straight through them. Each stacked
	# floor can also rise above the lowest road sublevel, so an unclipped
	# slab paints concrete over live asphalt (the "sidewalk clipping into
	# the road" case). Clip every slab against the actual ribbon
	# corridors before pouring it.
	if not city.has_method("get_floors"):
		return
	var items: Array = city.get_floors()
	if items.is_empty():
		return
	var frame: Dictionary = {}
	if city.has_method("get_road_frame"):
		frame = city.get_road_frame()
	var road_polys: Array = frame.get("polys", []) as Array
	var corridors: Array = _road_clip_corridors(road_polys)
	# Junction discs/fillets extend past the ribbon corridors: a floor corner
	# touching a junction mouth would otherwise pour concrete over live
	# fillet/disc asphalt. Clip against the discs too (at their layer base
	# so decks above don't erase ground floors).
	for jd in frame.get("junctions", []) as Array:
		var jp: Vector2 = (jd as Dictionary)["pos"]
		var jr := float((jd as Dictionary)["half"]) + ROAD_SHOULDER
		var disc := PackedVector2Array()
		for sgi in range(16):
			var ang := TAU * float(sgi) / 16.0
			disc.append(jp + Vector2(cos(ang), sin(ang)) * jr)
		var dbb := Rect2(jp - Vector2(jr, jr), Vector2(jr, jr) * 2.0)
		var dy := ROAD_Y_BASE + float(int((jd as Dictionary).get("layer", 0))) * LAYER_Y_STEP
		corridors.append({"poly": disc, "bounds": dbb, "road": -1, "y": dy})
	var mat := _floor_paver_mat()
	var curb := _flat_mat(SIDEWALK_CURB_COLOR, 0.95)
	for i in range(items.size()):
		var d: Dictionary = items[i]
		var size: Vector2 = d.get("size", CityLayout.FLOOR_DEFAULT_SIZE)
		size = Vector2(maxf(size.x, CityLayout.FLOOR_MIN_SIZE),
			maxf(size.y, CityLayout.FLOOR_MIN_SIZE))
		var rad := clampf(float(d.get("radius", CityLayout.FLOOR_DEFAULT_RADIUS)), 0.0,
			minf(size.x, size.y) * 0.5)
		# Authored block slabs use a tiny radius (often 60 px), which reads as
		# a hard 90-degree point at an orbit angle. Real block sidewalks turn
		# a wider corner; round the pour a little without moving its edges.
		rad = maxf(rad, minf(FLOOR_CORNER_VISUAL_MIN, minf(size.x, size.y) * 0.5))
		var poly := PackedVector2Array()
		if d.has("points") and (d["points"] as Array).size() >= 3:
			# Custom outline: filleted copy of the control polygon so
			# polygon slabs pour with the same rounded corners as rects.
			poly = CityLayout.rounded_poly_outline(
				PackedVector2Array(d["points"] as Array), rad)
		else:
			var pos: Vector2 = d.get("pos", Vector2.ZERO)
			poly = _rounded_rect_poly(pos, size, rad)
		if poly.size() < 3:
			continue
		if Geometry2D.triangulate_polygon(poly).is_empty():
			continue
		# Optional per-slab tint: parks use it for ponds / lawns, and
		# map-editor layouts can paint plazas without a new shader.
		# The tint rides as vertex COLOR on the shared paver material, so
		# every slab shares one bucket instead of one draw call each.
		# Untinted slabs use the concrete pour tone to match the old
		# joint-free concrete; tinted slabs keep their Color.html tone.
		var top_col := Color(0.32, 0.32, 0.305)
		var col := String(d.get("color", ""))
		if col != "":
			top_col = Color.html(col)
		# Brick-course orientation: a 4-point (rect, possibly rotated) slab
		# lays its paver rows parallel to its top/bottom edge (points[0] to
		# points[1], the rect_pts top edge the generator rotates intact), so
		# the material reads in the slab's own direction. Custom outlines
		# and axis-aligned rect slabs stay world-aligned (angle 0). The angle
		# comes from the authored quad so every clipped piece of one slab
		# shares it and the courses run unbroken across the pieces.
		var paver_angle := 0.0
		if d.has("points") and (d["points"] as Array).size() == 4:
			var q := PackedVector2Array(d["points"] as Array)
			var edge: Vector2 = q[1] - q[0]
			if edge.length() > 1.0:
				paver_angle = edge.angle()
		var y := _floor_y(i)
		var pieces: Array = _clip_floor_to_roads(poly, corridors, y)
		for piece in pieces:
			var pp: PackedVector2Array = piece
			if pp.size() < 3 or absf(_poly_area(pp)) < 100.0:
				continue
			_flat_poly(geo, pp, y, mat, false, top_col, paver_angle)
			_wall_poly(geo, pp, y, y - FLOOR_CURB_DROP, curb)


func _road_clip_corridors(polys: Array) -> Array:
	# One asphalt-corridor polygon per road (centerline offset to the built
	# ribbon edges), plus that road's ribbon Y. Floor slabs only need
	# clipping against roads whose asphalt is at or below the slab: a road
	# stacked above already covers the slab by depth.
	var out: Array = []
	var count := polys.size()
	for ri in range(count):
		var pd: Dictionary = polys[ri]
		var half := float(pd["width"]) * 0.5 + ROAD_SHOULDER
		var pts: PackedVector2Array = pd.get("cpath", pd["pts"])
		if pts.size() < 2:
			continue
		var n := pts.size()
		var left := PackedVector2Array()
		var right := PackedVector2Array()
		for k in range(n):
			var t: Vector2
			if k == 0:
				t = pts[1] - pts[0]
			elif k == n - 1:
				t = pts[n - 1] - pts[n - 2]
			else:
				t = pts[k + 1] - pts[k - 1]
			if t.length_squared() < 0.0001:
				t = Vector2.RIGHT
			else:
				t = t.normalized()
			var u := Vector2(-t.y, t.x)
			left.append(pts[k] + u * half)
			right.append(pts[k] - u * half)
		var poly := PackedVector2Array()
		poly.resize(n * 2)
		for k in range(n):
			poly[k] = left[k]
			poly[n + k] = right[n - 1 - k]
		var bb := Rect2(poly[0], Vector2.ZERO)
		for v in poly:
			bb = bb.expand(v)
		out.append({"poly": poly, "bounds": bb, "road": ri,
			"y": _road_y(ri, count, int(pd.get("layer", 0)))})
	return out


func _clip_floor_to_roads(poly: PackedVector2Array, corridors: Array,
		floor_y: float) -> Array:
	# Difference of a floor slab against every road corridor stacked at or
	# below it. The floor pour is at ROAD_Y_BASE + 1 + stack, i.e. above the
	# lowest road sublevels: without this it paints concrete across live
	# asphalt where a diagonal avenue crosses a block slab.
	if corridors.is_empty():
		return [poly]
	var fb := Rect2(poly[0], Vector2.ZERO)
	for v in poly:
		fb = fb.expand(v)
	var pieces: Array = [poly]
	for cd in corridors:
		var c: Dictionary = cd
		if float(c["y"]) > floor_y + 0.4:
			continue
		if not fb.intersects(c["bounds"] as Rect2):
			continue
		var next: Array = []
		for piece in pieces:
			for r in Geometry2D.clip_polygons(piece as PackedVector2Array,
					c["poly"] as PackedVector2Array):
				next.append(r)
		pieces = next
		if pieces.is_empty():
			break
	return pieces


func _build_medians(geo: Node3D, polys: Array, junctions: Array = [],
		zebras: Array = [], runs: Array = []) -> void:
	# Raised median islands for divider == "median" (manual avenues): a
	# slightly raised grass crown outlined by a flat concrete rim, with a
	# sloped concrete skirt falling to the asphalt on both sides.
	# Narrow enough to keep lanes clear. All islands sit above ALL road
	# asphalt (not just their own road): per-road stacking buried early
	# medians under later crossing roads at junctions. Invisible head-on
	# from the top-down camera; the raise reads via shading plus a thin
	# shadow line the skirt casts onto the asphalt.
	# Islands stop at intersections: the centerline is split at every
	# junction disc (grown by MEDIAN_END_SETBACK), so each island segment
	# ends just past the crossing asphalt and stays clear of the
	# crosswalks waiting outside it. Zebra crossings (auto + manual)
	# split the centerline too, so stripes never run under an island.
	# Rounded bullnoses close every segment.
	# The run split lives in CityLayout.get_median_runs() so the mesh and
	# any other derived median geometry use byte-identical footprints.
	var grass_mat := ShaderMaterial.new()
	grass_mat.shader = GRASS_SHADER
	QualitySettings.shade(grass_mat)
	var concrete_mat := _concrete_roof_mat()
	var count := polys.size()
	var top_sub := float(ROAD_SUBLEVELS - 1) * _eff_road_step(count)
	var top_half := float(CityLayout.MEDIAN_W) * 0.5
	var grass_half := top_half - MEDIAN_RIM_W
	if runs.is_empty():
		runs = CityLayout.get_median_runs(polys, junctions, zebras)
	var run_total := maxf(float(runs.size()), 1.0)
	for ri in range(runs.size()):
		var item: Dictionary = runs[ri]
		# Median deck rides on its own road's layer band, above that
		# layer's asphalt stack (not the global top: a grade island must
		# not float up at bridge-deck height).
		var ilayer := int((item as Dictionary).get("layer", 0))
		var y_base := ROAD_Y_BASE + top_sub \
			+ float(ilayer) * LAYER_Y_STEP
		var y_top := y_base + MEDIAN_Y_OFF
		_build_median_run(geo, (item as Dictionary)["pts"] as PackedVector2Array,
			y_top, y_base, top_half, grass_half, grass_mat, concrete_mat)
		_report_build(lerpf(0.66, 0.89,
			float(ri + 1) / run_total), "Medians")
		await _build_pump()


## Round-join centerline rows for the island builders: [{c, u, along}]
## plus tangents and the cleaned path. Interior joints fan the
## cross-section around the turn at unit width (no miter spikes, edges
## stay rounded through corners); ends are single butt rows. Every
## island layer MUST build from these same rows so grass, rim, and
## skirt edges meet exactly.
func _island_rows(cpath: PackedVector2Array) -> Dictionary:
	var clean := PackedVector2Array()
	for q in cpath:
		if clean.is_empty() or clean[clean.size() - 1].distance_to(q) > 1.0:
			clean.append(q)
	# Closed loop (racetrack, roundabout, scenic loop split): drop the
	# duplicated endpoint and fan the seam like any other joint so the
	# strip has no butt-end wedge cut out of the asphalt.
	var closed := false
	if clean.size() >= 4 and clean[0].distance_to(clean[clean.size() - 1]) < 2.0:
		clean.remove_at(clean.size() - 1)
		closed = true
	var out := {"rows": [], "tang": [], "clean": clean, "closed": closed,
		"total": 0.0}
	var n := clean.size()
	if n < 2:
		return out
	if closed:
		var tang_c: Array = []
		for i in range(n):
			var d := clean[(i + 1) % n] - clean[i]
			if d.length() < 0.001:
				d = Vector2.RIGHT
			tang_c.append(d.normalized())
		var rows_c: Array = []
		var along_c := 0.0
		for i in range(n):
			if i > 0:
				along_c += clean[i].distance_to(clean[i - 1])
			var p := clean[i]
			var t_in: Vector2 = tang_c[(i - 1 + n) % n]
			var t_out: Vector2 = tang_c[i]
			if (t_in + t_out).length() < 0.15:
				rows_c.append({"c": p, "u": Vector2(-t_out.y, t_out.x),
					"along": along_c})
			else:
				var turn := t_in.angle_to(t_out)
				var n_a := Vector2(-t_in.y, t_in.x)
				if absf(turn) < deg_to_rad(1.0):
					rows_c.append({"c": p, "u": n_a, "along": along_c})
				else:
					var steps := clampi(ceili(absf(turn) / deg_to_rad(12.0)), 1, 12)
					for s in range(steps + 1):
						rows_c.append({"c": p,
							"u": n_a.rotated(turn * float(s) / float(steps)),
							"along": along_c})
		along_c += clean[0].distance_to(clean[n - 1])
		out["rows"] = rows_c
		out["tang"] = tang_c
		out["total"] = along_c
		return out
	var tang: Array = []
	for i in range(n - 1):
		var d: Vector2 = clean[i + 1] - clean[i]
		if d.length() < 0.001:
			d = Vector2.RIGHT
		tang.append(d.normalized())
	var rows: Array = []
	var along := 0.0
	for i in range(n):
		if i > 0:
			along += clean[i].distance_to(clean[i - 1])
		var p := clean[i]
		if i == 0 or i == n - 1:
			var t: Vector2 = tang[0] if i == 0 else tang[n - 2]
			rows.append({"c": p, "u": Vector2(-t.y, t.x), "along": along})
		else:
			var t_in: Vector2 = tang[i - 1]
			var t_out: Vector2 = tang[i]
			if (t_in + t_out).length() < 0.15:
				rows.append({"c": p, "u": Vector2(-t_out.y, t_out.x),
					"along": along})
			else:
				var turn := t_in.angle_to(t_out)
				var n_a := Vector2(-t_in.y, t_in.x)
				if absf(turn) < deg_to_rad(1.0):
					rows.append({"c": p, "u": n_a, "along": along})
				else:
					var steps := clampi(ceili(absf(turn) / deg_to_rad(12.0)), 1, 12)
					for s in range(steps + 1):
						rows.append({"c": p,
							"u": n_a.rotated(turn * float(s) / float(steps)),
							"along": along})
	out["rows"] = rows
	out["tang"] = tang
	out["total"] = along
	return out


## Flat island strip (grass crown / concrete rim) with round joins: the
## _flat_strip equivalent for islands, built from shared _island_rows so
## its edges meet the skirt and nose exactly. Casts no shadow (top).
func _island_strip(parent: Node3D, cpath: PackedVector2Array,
		lateral_offset: float, strip_w: float, y: float, mat: Material) -> void:
	var rows: Array = (_island_rows(cpath) as Dictionary)["rows"]
	if rows.size() < 2:
		return
	var hw := strip_w * 0.5
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	for r in rows:
		var rd: Dictionary = r
		var c: Vector2 = (rd["c"] as Vector2) + (rd["u"] as Vector2) * lateral_offset
		var u: Vector2 = rd["u"]
		var along: float = rd["along"]
		var b := verts.size()
		verts.append(Vector3(c.x - u.x * hw, y, c.y - u.y * hw))
		verts.append(Vector3(c.x + u.x * hw, y, c.y + u.y * hw))
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		uvs.append(Vector2(0.0, along / (400.0 * MAP_SCALE)))
		uvs.append(Vector2(1.0, along / (400.0 * MAP_SCALE)))
		uv2s.append(Vector2(-hw, along))
		uv2s.append(Vector2(hw, along))
		if b > 0:
			idx.append(b - 2)
			idx.append(b)
			idx.append(b - 1)
			idx.append(b - 1)
			idx.append(b)
			idx.append(b + 1)
	# Island tops never cast; skirts/curbs carry the elevation read.
	_emit_batch(mat, false, verts, normals, uvs, uv2s,
		PackedColorArray(), idx)


## One island segment: grass crown + concrete rim strips, sloped skirt
## with rounded noses (concrete, incl. the flat rim rings on top), and
## grass half-disc caps closing the crown at both ends.
func _build_median_run(geo: Node3D, run: PackedVector2Array, y_top: float,
		y_base: float, top_half: float, grass_half: float,
		grass_mat: Material, concrete_mat: Material) -> void:
	# Continuous concrete deck under the crown: guarantees the rim annulus
	# is filled even on short/rounded runs (thin edge strips could leave a
	# dark asphalt gap between crown and skirt).
	# Continuous concrete deck under the crown: guarantees the rim annulus
	# is filled even on short/rounded runs (thin edge strips could leave a
	# dark asphalt gap between crown and skirt).
	_island_strip(geo, run, 0.0, top_half * 2.0, y_top - 0.2, concrete_mat)
	_island_strip(geo, run, 0.0, grass_half * 2.0, y_top, grass_mat)
	_median_slopes(geo, run, top_half, grass_half, MEDIAN_SLOPE_RUN,
		y_top, y_base, concrete_mat)
	_median_top_caps(geo, run, top_half, grass_half, y_top, grass_mat,
		concrete_mat)

## Shared polyline closest-point query (CityLayout owns the implementation
## used by the median pass). Kept as a thin local wrapper for the paint and
## fillet passes that still call it here.
func _closest_on_polyline(p: Vector2, pts: PackedVector2Array) -> Array:
	return CityLayout._closest_on_polyline(p, pts)


func _median_slopes(parent: Node3D, cpath: PackedVector2Array, top_half: float,
		grass_half: float, run: float, y_top: float, y_base: float,
		mat: Material) -> void:
	# Sloped concrete skirt around a median island: from the island top
	# edge (+/-top_half at y_top) outward-down to the base edge at y_base.
	# Same clamped miter joints as _flat_strip so the skirt follows curves
	# cleanly; face normals tilt with the slope for correct sun shading.
	# Both ends close with a rounded bullnose: a sloped frustum sector
	# from the top semicircle to the base semicircle, topped by a flat
	# rim ring (the grass half-discs live in _median_top_caps). The
	# concrete shader is double-sided, so winding only needs consistency.
	# Skirts cast (like curb walls) so a thin shadow lands on the asphalt.
	var data := _island_rows(cpath)
	var rows: Array = data["rows"]
	var tang: Array = data["tang"]
	var clean: PackedVector2Array = data["clean"]
	var n := clean.size()
	if rows.size() < 2:
		return
	var rise := y_top - y_base
	var base_half := top_half + run
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	for r in rows:
		var rd: Dictionary = r
		var p: Vector2 = rd["c"]
		var off: Vector2 = rd["u"]
		var dist: float = rd["along"]
		var lat := off
		var lt := Vector3(p.x - off.x * top_half, y_top, p.y - off.y * top_half)
		var lb := Vector3(p.x - off.x * base_half, y_base, p.y - off.y * base_half)
		var rt := Vector3(p.x + off.x * top_half, y_top, p.y + off.y * top_half)
		var rb := Vector3(p.x + off.x * base_half, y_base, p.y + off.y * base_half)
		var base := verts.size()
		verts.append(lt)
		verts.append(lb)
		verts.append(rt)
		verts.append(rb)
		var ln := Vector3(-lat.x * rise, run, -lat.y * rise).normalized()
		var rn := Vector3(lat.x * rise, run, lat.y * rise).normalized()
		normals.append(ln)
		normals.append(ln)
		normals.append(rn)
		normals.append(rn)
		var u0 := Vector2(0.0, dist / (400.0 * MAP_SCALE))
		var u1 := Vector2(1.0, dist / (400.0 * MAP_SCALE))
		uvs.append(u0)
		uvs.append(u1)
		uvs.append(u0)
		uvs.append(u1)
		uv2s.append(Vector2(0.0, dist))
		uv2s.append(Vector2(run, dist))
		uv2s.append(Vector2(0.0, dist))
		uv2s.append(Vector2(run, dist))
		if base > 0:
			idx.append(base - 4)
			idx.append(base - 3)
			idx.append(base)
			idx.append(base)
			idx.append(base - 3)
			idx.append(base + 1)
			idx.append(base - 2)
			idx.append(base + 2)
			idx.append(base - 1)
			idx.append(base - 1)
			idx.append(base + 2)
			idx.append(base + 3)
	# Rounded bullnose at both ends: sloped frustum sector from the top
	# semicircle (r=top_half) to the base semicircle (r=base_half),
	# plus a flat rim ring (grass_half..top_half) closing the top. Arc
	# endpoints meet the side skirts exactly (same edge positions and
	# normals), so the nose reads as one continuous pour.
	# 14 arc steps keep the nose visibly round up close; the caps use
	# the same count so shared edges tessellate identically.
	var segs := 14
	for e in range(2):
		var i := 0 if e == 0 else n - 1
		var t: Vector2 = tang[0] if e == 0 else tang[n - 2]
		var p := clean[i]
		var tout := -t if e == 0 else t
		var lat := Vector2(-tout.y, tout.x)
		for k in range(segs + 1):
			var ang := -PI * 0.5 + PI * float(k) / float(segs)
			var dir := tout * cos(ang) + lat * sin(ang)
			var vbase := verts.size()
			verts.append(Vector3(p.x + dir.x * top_half, y_top, p.y + dir.y * top_half))
			verts.append(Vector3(p.x + dir.x * base_half, y_base, p.y + dir.y * base_half))
			verts.append(Vector3(p.x + dir.x * grass_half, y_top, p.y + dir.y * grass_half))
			var sn := Vector3(dir.x * rise, run, dir.y * rise).normalized()
			normals.append(sn)
			normals.append(sn)
			normals.append(Vector3.UP)
			uvs.append_array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
			uv2s.append_array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
			if k < segs:
				# Sloped frustum quad only. The flat rim annulus at the
				# nose is supplied by the concrete fan in _median_top_caps
				# (drawing it here as well produced a dark ring due to the
				# mixed UP/slope normals on a zero-width-height flat face).
				idx.append_array([vbase, vbase + 1, vbase + 4,
					vbase, vbase + 4, vbase + 3])
	# Receive-only: the skirt is a 30px fall over a 60px run, and its fan
	# noses self-shadow into radial acne stripes on the asphalt (the black
	# starburst on real-data medians). The surrounding curb walls still
	# cast the elevation read; the skirt itself shades via its normals.
	# Batched with the other non-casting tops.
	_emit_batch(mat, false, verts, normals, uvs, uv2s,
		PackedColorArray(), idx)


## Half-disc caps closing the island crown at both run ends. A concrete
## cap spans the full top radius (filling the rim annulus around the
## rounded nose, previously a black asphalt crescent inside the kerb);
## the grass cap sits on top and leaves the concrete rim visible.
func _median_top_caps(parent: Node3D, cpath: PackedVector2Array,
		top_half: float, grass_half: float, y: float, grass_mat: Material,
		concrete_mat: Material) -> void:
	var clean := PackedVector2Array()
	for q in cpath:
		if clean.is_empty() or clean[clean.size() - 1].distance_to(q) > 1.0:
			clean.append(q)
	if clean.size() < 2:
		return
	var n := clean.size()
	var tang: Array = []
	for i in range(n - 1):
		var d: Vector2 = clean[i + 1] - clean[i]
		if d.length() < 0.001:
			d = Vector2.RIGHT
		tang.append(d.normalized())
	var segs := 14 # must match the nose arc in _median_slopes
	var cv := PackedVector3Array()
	var cn := PackedVector3Array()
	var cuv := PackedVector2Array()
	var cuv2 := PackedVector2Array()
	var cidx := PackedInt32Array()
	var gv := PackedVector3Array()
	var gn := PackedVector3Array()
	var guv := PackedVector2Array()
	var guv2 := PackedVector2Array()
	var gidx := PackedInt32Array()
	for e in range(2):
		var i := 0 if e == 0 else n - 1
		var t: Vector2 = tang[0] if e == 0 else tang[n - 2]
		var p := clean[i]
		var tout := -t if e == 0 else t
		var lat := Vector2(-tout.y, tout.x)
		var cbase := cv.size()
		cv.append(Vector3(p.x, y - 0.2, p.y))
		cn.append(Vector3.UP)
		cuv.append(Vector2.ZERO)
		cuv2.append(Vector2.ZERO)
		for k in range(segs + 1):
			var ang := -PI * 0.5 + PI * float(k) / float(segs)
			var dir := tout * cos(ang) + lat * sin(ang)
			cv.append(Vector3(p.x + dir.x * top_half, y - 0.2,
				p.y + dir.y * top_half))
			cn.append(Vector3.UP)
			cuv.append(Vector2.ZERO)
			cuv2.append(Vector2.ZERO)
			if k < segs:
				cidx.append_array([cbase, cbase + 1 + k, cbase + 2 + k])
		var gbase := gv.size()
		gv.append(Vector3(p.x, y, p.y))
		gn.append(Vector3.UP)
		guv.append(Vector2.ZERO)
		guv2.append(Vector2.ZERO)
		for k in range(segs + 1):
			var ang2 := -PI * 0.5 + PI * float(k) / float(segs)
			var dir2 := tout * cos(ang2) + lat * sin(ang2)
			gv.append(Vector3(p.x + dir2.x * grass_half, y,
				p.y + dir2.y * grass_half))
			gn.append(Vector3.UP)
			guv.append(Vector2.ZERO)
			guv2.append(Vector2.ZERO)
			if k < segs:
				gidx.append_array([gbase, gbase + 1 + k, gbase + 2 + k])
	_emit_batch(concrete_mat, false, cv, cn, cuv, cuv2,
		PackedColorArray(), cidx)
	_emit_batch(grass_mat, false, gv, gn, guv, guv2,
		PackedColorArray(), gidx)


func _build_crosswalks(geo: Node3D, city: Node, road_count: int) -> void:
	# Legacy entry point (kept for compatibility): samples fresh and
	# delegates to the cached variant so there is exactly one code path.
	var polys: Array = city.get_road_polylines(ROAD_SAMPLE_STEP) if city.has_method("get_road_polylines") else []
	var junctions: Array = []
	if city.has_method("get_junctions_for"):
		junctions = city.get_junctions_for(polys)
	elif city.has_method("get_junctions"):
		junctions = city.get_junctions(ROAD_SAMPLE_STEP)
	await _build_crosswalks_cached(geo, city, polys, junctions)


## Auto-derived junction-exit zebras + manual placements, shared by the
## median pass (islands gap at crossings) and the crosswalk paint pass.
func _crosswalk_items(city: Node, polys: Array, junctions: Array) -> Array:
	var items: Array = []
	if city.has_method("get_auto_crosswalks_for"):
		items.append_array(city.get_auto_crosswalks_for(polys, junctions))
	elif city.has_method("get_auto_crosswalks"):
		items.append_array(city.get_auto_crosswalks(ROAD_SAMPLE_STEP))
	if city.has_method("get_crosswalks"):
		items.append_array(city.get_crosswalks())
	return items


func _build_crosswalks_cached(geo: Node3D, city: Node, polys: Array,
		junctions: Array, items: Array = []) -> void:
	# Zebra crossings: auto-derived junction exits + manual placements.
	# One shared noisy paint material (same world-space aggregate grain as
	# the asphalt, see crosswalk.gdshader); single mesh per zebra.
	# Takes pre-sampled polys/junctions so the curve sampling +
	# junction search done for the ribbons is not repeated. Items may be
	# passed precomputed (median pass needs them first); empty falls back
	# to gathering them here with identical results.
	if items.is_empty():
		items = _crosswalk_items(city, polys, junctions)
	if items.is_empty():
		return
	# Above the topmost road ribbon so zebras never Z-fight, but still
	# below the actor quads (body ~70) so the player walks over the
	# paint. Median islands gap at crossings, so stripes run between
	# island noses instead of under them.
	var road_count := polys.size()
	var top_sub := float(ROAD_SUBLEVELS - 1) * _eff_road_step(road_count)
	# Zebras live on the grade deck (auto items are grade-only; manual
	# placements are grade too). Bridge decks carry no pedestrian paint.
	var y := ROAD_Y_BASE + top_sub + CROSSWALK_LIFT
	if _crosswalk_mat == null or not is_instance_valid(_crosswalk_mat):
		_crosswalk_mat = ShaderMaterial.new()
		_crosswalk_mat.shader = CROSSWALK_SHADER
		QualitySettings.shade(_crosswalk_mat)
	var mat := _crosswalk_mat
	# Tiny per-zebra lift: overlapping zebras (dual carriageways, dense
	# junctions) otherwise share one Y and shimmer against each other.
	# 0.15px steps stay far below the actor quads.
	var k := 0
	for c in items:
		var cp: Vector2 = (c as Dictionary).get("pos", Vector2.ZERO)
		var cyaw := deg_to_rad(float((c as Dictionary).get("angle", 0.0)))
		var cw := float((c as Dictionary).get("width", 1000.0 * MAP_SCALE))
		var cl := float((c as Dictionary).get("length", CityLayout.CROSSWALK_LENGTH_DEFAULT)) * CROSSWALK_WIDEN
		# Fresh-asphalt pad under the paint: traffic markings (yellow
		# centre, lane dashes, edge lines) must stop at the crossing instead
		# of running through the zebra bars.
		_crosswalk_base(geo, cp, cyaw, cw, cl + 60.0 * MAP_SCALE, y - 1.0, mat)
		_zebra(geo, cp, cyaw, cw, cl, y + float(k % 16) * 0.15, mat)
		if (c as Dictionary).has("stop"):
			_stop_bar(geo, (c as Dictionary)["stop"] as Dictionary,
				y + 0.5, mat)
		k += 1
		_report_build(lerpf(0.89, 0.90,
			float(k) / maxf(float(items.size()), 1.0)), "Crosswalks")
		await _build_pump()


## Flat plain-asphalt pad beneath a zebra, covering any lane paint that
## would otherwise show between the bars.
func _crosswalk_base(parent: Node3D, pos: Vector2, yaw_rad: float,
		width: float, length: float, y: float, _mat: Material) -> void:
	var t := Vector2(sin(yaw_rad), cos(yaw_rad))
	var u := Vector2(-t.y, t.x)
	var hl := length * 0.5
	var hw := width * 0.5
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	var corners: Array = [
		pos - t * hl - u * hw,
		pos - t * hl + u * hw,
		pos + t * hl + u * hw,
		pos + t * hl - u * hw]
	for c in corners:
		var q: Vector2 = c
		verts.append(Vector3(q.x, y, q.y))
	idx.append_array([0, 2, 1, 0, 3, 2])
	_emit_batch(_corner_asphalt_mat(), false, verts,
		PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP]),
		PackedVector2Array(), PackedVector2Array(),
		PackedColorArray(), idx)


func _zebra(parent: Node3D, pos: Vector2, yaw_rad: float, width: float,
		length: float, y: float, mat: Material) -> void:
	# Bars run parallel to traffic (yaw = road tangent), spaced evenly
	# across the full asphalt width. The bar count adapts to the road, then
	# clamps to a few broad stripes rather than a dense comb.
	var t := Vector2(sin(yaw_rad), cos(yaw_rad))
	var u := Vector2(-t.y, t.x)
	var count := clampi(ceili(width / (CROSSWALK_BAR * 2.0)),
		ZEBRA_MIN_BARS, ZEBRA_MAX_BARS)
	var pitch := width / float(count)
	var bar_w := minf(CROSSWALK_BAR, pitch * 0.62)
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var idx := PackedInt32Array()
	var along := t * (length * 0.5)
	for k in range(count):
		var cc := pos + u * (-width * 0.5 + (float(k) + 0.5) * pitch)
		var base := verts.size()
		verts.append(Vector3((cc - along - u * bar_w * 0.5).x, y,
			(cc - along - u * bar_w * 0.5).y))
		verts.append(Vector3((cc - along + u * bar_w * 0.5).x, y,
			(cc - along + u * bar_w * 0.5).y))
		verts.append(Vector3((cc + along + u * bar_w * 0.5).x, y,
			(cc + along + u * bar_w * 0.5).y))
		verts.append(Vector3((cc + along - u * bar_w * 0.5).x, y,
			(cc + along - u * bar_w * 0.5).y))
		for q in range(4):
			normals.append(Vector3.UP)
		idx.append_array([base, base + 2, base + 1, base, base + 3, base + 2])
	# Per-zebra Y steps survive inside the shared bucket (baked per vertex),
	# so overlapping zebras still resolve without shimmer.
	_emit_batch(mat, false, verts, normals,
		PackedVector2Array(), PackedVector2Array(), PackedColorArray(), idx)


func _stop_bar(parent: Node3D, info: Dictionary, y: float,
		mat: Material) -> void:
	# Solid stop bar across the approaching half of the road (full width
	# on one-way streets), just outside the zebra. Divided avenues carry
	# lateral spans with the median footprint already gapped out, so the
	# bar paints both carriageways but never the center band.
	var t: Vector2 = info.get("t", Vector2.RIGHT)
	var u: Vector2 = info.get("u", Vector2.DOWN)
	var center: Vector2 = info.get("pos", Vector2.ZERO)
	var thick := float(info.get("thick", 60.0))
	var along := t * (thick * 0.5)
	var spans: Array = info.get("spans", [])
	for span in spans:
		var lo := float((span as Array)[0])
		var hi := float((span as Array)[1])
		if hi - lo < 1.0:
			continue
		var verts := PackedVector3Array([
			Vector3((center - along + u * lo).x, y, (center - along + u * lo).y),
			Vector3((center - along + u * hi).x, y, (center - along + u * hi).y),
			Vector3((center + along + u * hi).x, y, (center + along + u * hi).y),
			Vector3((center + along + u * lo).x, y, (center + along + u * lo).y)])
		_emit_batch(mat, false, verts,
			PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP]),
			PackedVector2Array(), PackedVector2Array(),
			PackedColorArray(), PackedInt32Array([0, 2, 1, 0, 3, 2]))


func _build_tactile_paving(geo: Node3D, polys: Array, items: Array,
		corners: Array, count: int) -> void:
	# Brick-red tactile bands at both ends of every zebra, sitting on the
	# raised sidewalk just behind the curb (the reference's corner paving in
	# the old pads' dome relief). A landing that reaches into a rounded curb
	# return is drawn as an arc band on that return instead of a square pad
	# straddling it, so the paving follows the corner exactly like the
	# reference band; a landing clear of a corner keeps a straight pad.
	if items.is_empty() or polys.is_empty():
		return
	# Junction -> corner descriptors, so auto zebras find their two corner
	# arcs with an O(1) lookup instead of scanning every corner.
	var by_junction := {}
	for ci in range(corners.size()):
		var cd: Dictionary = corners[ci]
		var ji := int(cd.get("junction", -1))
		if ji < 0:
			continue
		if not by_junction.has(ji):
			by_junction[ji] = []
		(by_junction[ji] as Array).append({"cd": cd, "id": ci})
	if _tactile_mat == null or not is_instance_valid(_tactile_mat):
		_tactile_mat = ShaderMaterial.new()
		_tactile_mat.shader = TACTILE_SHADER
		QualitySettings.shade(_tactile_mat)
	var mat: Material = _tactile_mat
	# Corners whose band is already poured: both zebra landings of one corner
	# resolve to the same arc, and it must only be drawn once.
	var drawn := {}
	var k := 0
	for item in items:
		var zd: Dictionary = item
		var pos: Vector2 = zd.get("pos", Vector2.ZERO)
		var yaw := deg_to_rad(float(zd.get("angle", 0.0)))
		var t := Vector2(sin(yaw), cos(yaw))
		var u := Vector2(-t.y, t.x)
		var w := float(zd.get("width", 1000.0 * MAP_SCALE))
		var cl := float(zd.get("length", CityLayout.CROSSWALK_LENGTH_DEFAULT)) * CROSSWALK_WIDEN
		# Auto zebras carry their owning road index; manual placements use the
		# nearest centerline (and its normal direction) for the sidewalk data.
		var ri := int(zd.get("road", -1))
		var u_align := 1.0
		if ri < 0 or ri >= polys.size():
			var nr := _nearest_road_at(pos, polys)
			if nr.is_empty():
				continue
			ri = int(nr[0])
			var nt: Vector2 = nr[1]
			u_align = 1.0 if u.dot(Vector2(-nt.y, nt.x)) >= 0.0 else -1.0
		var pd: Dictionary = polys[ri]
		var kind := String(pd.get("sidewalk", "both"))
		if kind == "none":
			continue
		var sw := float(pd.get("sidewalk_w", 630.0)) * SIDEWALK_WIDEN
		var ybase := _sidewalk_y(ri, count, int(pd.get("layer", 0)))
		var hw := w * 0.5
		var band := clampf(cl * TACTILE_BAND_FRAC,
			TACTILE_BAND_MIN, TACTILE_BAND_MAX)
		var depth := clampf(sw * TACTILE_PAD_FRAC,
			TACTILE_PAD_MIN, TACTILE_PAD_MAX)
		# Corner arcs this landing may touch (rounded curb returns).
		var near: Array = []
		var ji := int(zd.get("junction", -1))
		if ji >= 0 and by_junction.has(ji):
			near = (by_junction[ji] as Array).duplicate()
		else:
			for ci in range(corners.size()):
				var cd2: Dictionary = corners[ci]
				var cc: Vector2 = cd2["cc"]
				var reach: float = float(cd2["rin"]) + band + depth + 400.0 * MAP_SCALE
				if cc.distance_squared_to(pos) <= reach * reach:
					near.append({"cd": cd2, "id": ci})
		var bites: Array = []
		for n in near:
			bites.append(((n as Dictionary)["cd"] as Dictionary)["bite"])
		for side in [1, -1]:
			var road_side := int(side) * (1 if u_align >= 0.0 else -1)
			if not _sidewalk_on_side(kind, road_side):
				continue
			var out := u * float(side)
			var base_off := hw + SIDEWALK_GAP + depth * 0.5
			var half_t := t * (band * 0.5)
			var half_o := out * (depth * 0.5)
			var center := pos + out * base_off
			var poly := PackedVector2Array([
				center - half_t - half_o, center + half_t - half_o,
				center + half_t + half_o, center - half_t + half_o])
			# The landing runs into an arc-shaped curb return: pour the
			# corner's paver band in place of this rectangle. Sliding the pad
			# outward used to leave square pavers straddling the rounded
			# corner; the reference paves around it instead.
			if not bites.is_empty() and not _poly_clear_of_bites(poly, bites):
				var ni := _nearest_corner(near, center, depth)
				if ni >= 0:
					var cid := int((near[ni] as Dictionary)["id"])
					if not drawn.has(cid):
						drawn[cid] = true
						_tactile_corner_band(
							(near[ni] as Dictionary)["cd"] as Dictionary,
							depth, mat)
					continue
			# Straight landing: slide behind any remaining bite (a manual zebra
			# with no corner descriptor) and clip, so the pad stays a clean
			# rectangle rather than a triangular sliver.
			var max_shift := maxf(0.0, sw - depth - 24.0 * MAP_SCALE)
			var shift := 0.0
			var shifted := poly
			while not bites.is_empty() and not _poly_clear_of_bites(shifted, bites):
				if shift >= max_shift:
					break
				shift = minf(shift + TACTILE_CLEAR_STEP, max_shift)
				var c2 := pos + out * (base_off + shift)
				shifted = PackedVector2Array([
					c2 - half_t - half_o, c2 + half_t - half_o,
					c2 + half_t + half_o, c2 - half_t + half_o])
			var pieces: Array = [shifted]
			if not bites.is_empty() and not _poly_clear_of_bites(shifted, bites):
				for bp in bites:
					var next: Array = []
					for piece in pieces:
						next.append_array(Geometry2D.clip_polygons(
							piece, bp as PackedVector2Array))
					pieces = next
					if pieces.is_empty():
						break
			for piece in pieces:
				var pp: PackedVector2Array = piece
				if pp.size() < 3 or absf(_poly_area(pp)) < 400.0 * MAP_SCALE:
					continue
				_tactile_pad(pp,
					ybase + TACTILE_LIFT + float(k % 8) * 0.06, u, t, mat)
		k += 1
		if k % 24 == 0:
			await _build_pump()


func _nearest_corner(near: Array, p: Vector2, depth: float) -> int:
	# Index of the corner arc closest to a landing centre. Comparing the
	# distance to the band's own middle radius (not the corner centre) picks
	# the return the pad actually touches when two corners share a junction.
	var best := -1
	var best_d := INF
	for i in range(near.size()):
		var cd: Dictionary = (near[i] as Dictionary)["cd"]
		var cc: Vector2 = cd["cc"]
		var mid_r := float(cd["rin"]) - depth * 0.5
		var d := absf(cc.distance_to(p) - mid_r)
		if d < best_d:
			best_d = d
			best = i
	return best


func _tactile_corner_band(cd: Dictionary, depth: float, mat: Material) -> void:
	# Tactile dome band riding a rounded curb return from one host curb to the
	# other, on the same fillet circle the concrete bulb was poured on (the
	# concrete is the smaller-radius side). One quad per arc step, kept only
	# where its midpoint lies inside a poured corner patch: a shallow corner
	# trimmed by a third road must not paint domes across those lanes. UV2 =
	# (distance in from the curb, arc length), with one along coordinate per
	# angle shared by both edges, so the dome rows stay radial and the domes
	# stay round (see tactile_paving.gdshader).
	var cc: Vector2 = cd["cc"]
	var rin := float(cd["rin"])
	var a0 := float(cd.get("a0", 0.0))
	var sweep := float(cd.get("sweep", 0.0))
	var y := float(cd.get("y", 0.0)) + TACTILE_LIFT
	var patches: Array = cd.get("patches", [])
	# No concrete bulb means no tactile band: a corner whose bulb was clipped
	# away by a live lane must not leave the brick-red arc floating on asphalt.
	if absf(sweep) < 0.0001 or depth <= 0.0 or patches.is_empty():
		return
	var r_out := maxf(rin - 1.0 * MAP_SCALE, 1.0)
	var r_in := maxf(r_out - depth, 1.0)
	var band := r_out - r_in
	if band < 1.0:
		return
	var steps := clampi(ceili(absf(sweep) * rin / 55.0), 6, 48)
	var arc_len := absf(sweep) * rin
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uv2s := PackedVector2Array()
	var idx := PackedInt32Array()
	var prev_out := Vector2.ZERO
	var prev_in := Vector2.ZERO
	var prev_s := 0.0
	var kept := 0
	var total := 0
	for k in range(steps + 1):
		var ang := a0 + sweep * float(k) / float(steps)
		var dir := Vector2(cos(ang), sin(ang))
		var po := cc + dir * r_out
		var pi := cc + dir * r_in
		# One along coordinate for both edges of the strip. Deriving it from
		# each vertex's own radius looked "more correct" but sheared the grid
		# (outer and inner rows ended up a full dome pitch apart near the end
		# of the arc) and rendered every dome as an ellipse. A constant radius
		# keeps the rows radial and the domes round; the residual along-scale
		# across the band is the tiny r_out/r_in difference (~1.1x).
		var s := arc_len * float(k) / float(steps)
		if k > 0:
			total += 1
			var mid_ang := a0 + sweep * (float(k) - 0.5) / float(steps)
			var mid := cc + Vector2(cos(mid_ang), sin(mid_ang)) \
				* ((r_out + r_in) * 0.5)
			var toward := cc - mid
			if toward.length_squared() > 0.0001:
				mid += toward.normalized() * 2.0
			# Keep the quad only where the concrete bulb carries it all the
			# way past the pad's inner edge. A bulb clipped by a live lane can
			# leave a thin arc sliver under the band while the sidewalk itself
			# is gone; testing only the mid-radius painted domes over grass.
			var probe := cc + Vector2(cos(mid_ang), sin(mid_ang)) \
				* maxf(r_in - depth * 1.5, 1.0)
			if _point_in_polys(mid, patches) and _point_in_polys(probe, patches):
				kept += 1
				var base := verts.size()
				verts.append(Vector3(prev_out.x, y, prev_out.y))
				verts.append(Vector3(prev_in.x, y, prev_in.y))
				verts.append(Vector3(po.x, y, po.y))
				verts.append(Vector3(pi.x, y, pi.y))
				normals.append(Vector3.UP)
				normals.append(Vector3.UP)
				normals.append(Vector3.UP)
				normals.append(Vector3.UP)
				uv2s.append(Vector2(0.0, prev_s))
				uv2s.append(Vector2(band, prev_s))
				uv2s.append(Vector2(0.0, s))
				uv2s.append(Vector2(band, s))
				idx.append_array([base, base + 2, base + 1,
					base + 1, base + 2, base + 3])
		prev_out = po
		prev_in = pi
		prev_s = s
	# A corner bulb that only partly survived the live-lane clip should not
	# carry a broken arc of pavers: leave the landing unpaved instead of
	# floating a partial band over the road.
	if idx.is_empty() or kept < total * 3 / 5:
		return
	_emit_batch(mat, false, verts, normals, PackedVector2Array(), uv2s,
		PackedColorArray(), idx)


func _tactile_pad(poly: PackedVector2Array, y: float, u: Vector2,
		t: Vector2, mat: Material) -> void:
	# One clipped landing band: flat cap with local (across, along) px in UV2
	# so the dome grid stays aligned with the zebra (see
	# tactile_paving.gdshader).
	var tris := Geometry2D.triangulate_polygon(poly)
	if tris.is_empty():
		return
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	for v in poly:
		verts.append(Vector3(v.x, y, v.y))
		normals.append(Vector3.UP)
		uvs.append(Vector2.ZERO)
		uv2s.append(Vector2(v.dot(u), v.dot(t)))
	var idx := PackedInt32Array()
	var flip := false
	if tris.size() >= 3:
		var p0: Vector2 = poly[tris[0]]
		var p1: Vector2 = poly[tris[1]]
		var p2: Vector2 = poly[tris[2]]
		var e1 := Vector3(p1.x, y, p1.y) - Vector3(p0.x, y, p0.y)
		var e2 := Vector3(p2.x, y, p2.y) - Vector3(p0.x, y, p0.y)
		flip = e1.cross(e2).y > 0.0
	for ti in range(0, tris.size(), 3):
		if flip:
			idx.append_array([tris[ti], tris[ti + 2], tris[ti + 1]])
		else:
			idx.append_array([tris[ti], tris[ti + 1], tris[ti + 2]])
	_emit_batch(mat, false, verts, normals, uvs, uv2s,
		PackedColorArray(), idx)


func _nearest_road_at(p: Vector2, polys: Array) -> Array:
	# [road index, centerline tangent] for a manual crosswalk, whose item has
	# no owning-road index. Only used for editor-placed zebras (few items).
	var best := 1e30
	var bi := -1
	var bt := Vector2.RIGHT
	for i in range(polys.size()):
		var pd: Dictionary = polys[i]
		var cpath: PackedVector2Array = pd.get("cpath",
			pd.get("pts", PackedVector2Array()))
		if cpath.size() < 2:
			continue
		var hit := _closest_on_polyline(p, cpath)
		if float(hit[0]) < best:
			best = float(hit[0])
			bi = i
			var tang: Vector2 = hit[1]
			bt = tang if tang.length_squared() > 0.5 else Vector2.RIGHT
	if bi < 0 or best > (2400.0 * MAP_SCALE) * (2400.0 * MAP_SCALE):
		return []
	return [bi, bt]


func _build_towers(geo: Node3D, data: Array) -> void:
	# Tallest roof top in this map (authored height * the visual scale + the
	# roof lip/AC margin). The camera near-plane fit uses it so a camera that
	# hovers near a tall roof cannot clip that roof/upper wall.
	_max_roof_top = 0.0
	for d in data:
		var dh := float((d as Dictionary).get("height", 0.0)) * BUILDING_HEIGHT_SCALE
		_max_roof_top = maxf(_max_roof_top, BASE_Y + dh + 120.0 * MAP_SCALE)
	for d in data:
		# Dev-mode re-skin: a building whose map entry carries a texture folder
		# is built as its own textured mesh (walls + roof from base.svg /
		# albedo.*). The rest keep the batched vertex-coloured box.
		var tex := _building_texture(d as Dictionary)
		if tex != null:
			_build_textured_tower(geo, d as Dictionary, tex)
			continue
		if (d as Dictionary).has("points") \
				and ((d as Dictionary)["points"] as Array).size() >= 3:
			var poly := PackedVector2Array((d as Dictionary)["points"] as Array)
			_build_custom_tower(geo, poly,
				float(d["height"]) * BUILDING_HEIGHT_SCALE,
				d["color"] as Color)
			continue
		var pos: Vector2 = d["pos"]
		var footprint: Vector2 = d["size"]
		var h: float = float(d["height"]) * BUILDING_HEIGHT_SCALE
		var c: Color = d["color"]
		# Main tower volume; real height + real sun = real shadows.
		_box(geo, Vector3(pos.x, BASE_Y + h * 0.5, pos.y),
			Vector3(footprint.x, h, footprint.y), c, 0.85)
		# Matching 3D collider so aim/camera raycasts can hit the tower.
		var body := StaticBody3D.new()
		body.position = Vector3(pos.x, BASE_Y + h * 0.5, pos.y)
		var col := CollisionShape3D.new()
		var shape := BoxShape3D.new()
		shape.size = Vector3(footprint.x, h, footprint.y)
		col.shape = shape
		body.add_child(col)
		geo.add_child(body)
		# Tinted roof cap slab + AC unit for a finished rooftop read.
		_boxm(geo, Vector3(pos.x, BASE_Y + h + 24 * MAP_SCALE, pos.y),
			Vector3(footprint.x + 64 * MAP_SCALE, 48 * MAP_SCALE,
				footprint.y + 64 * MAP_SCALE),
			_cmat(0.95), _roof_tint(c))
		if footprint.x > 1200.0 * MAP_SCALE and footprint.y > 1200.0 * MAP_SCALE:
			_box(geo, Vector3(pos.x - footprint.x * 0.5 + 440 * MAP_SCALE,
				BASE_Y + h + (48 + 32) * MAP_SCALE,
				pos.y - footprint.y * 0.5 + 400 * MAP_SCALE),
				Vector3(224, 64, 160) * MAP_SCALE, c.darkened(0.3), 0.9)


## Extruded tower from a world-space outline: vertical walls + flat top,
## an overhanging roof slab (offset outward 32px, like the rect +64 lip),
## and a concave 3D collider so aim raycasts hit custom shapes.
func _build_custom_tower(geo: Node3D, poly: PackedVector2Array, h: float, c: Color) -> void:
	if poly.size() < 3:
		return
	var clean := PackedVector2Array()
	for q in poly:
		if clean.is_empty() or clean[clean.size() - 1].distance_to(q) > 1.0:
			clean.append(q)
	if clean.size() < 3:
		return
	if Geometry2D.triangulate_polygon(clean).is_empty():
		return
	var wall_mat := _cmat(0.85)
	var concrete_mat := _concrete_roof_mat()
	var roof_mat := _cmat(0.95)
	var roof_tint := _roof_tint(c)
	_wall_poly(geo, clean, BASE_Y + h, BASE_Y, wall_mat, c)
	_flat_poly(geo, clean, BASE_Y + h, roof_mat, true, roof_tint)
	# Roof overhang slab: tinted top for district colour, concrete sides.
	var lip := CityLayout.offset_polygon_outward(clean, 32.0 * MAP_SCALE)
	var roof_poly := clean
	if lip.size() >= 3 and not Geometry2D.triangulate_polygon(lip).is_empty():
		_flat_poly(geo, lip, BASE_Y + h + 48.0 * MAP_SCALE, roof_mat, true, roof_tint)
		_wall_poly(geo, lip, BASE_Y + h + 48.0 * MAP_SCALE, BASE_Y + h, concrete_mat)
		roof_poly = lip
	else:
		_wall_poly(geo, clean, BASE_Y + h + 48.0 * MAP_SCALE, BASE_Y + h, concrete_mat)
		_flat_poly(geo, clean, BASE_Y + h + 48.0 * MAP_SCALE, roof_mat, true, roof_tint)
	# AC unit on large roofs: must sit fully on the roof slab. The old
	# bounding-box corner offset (min + 440,400) lands outside the tower
	# for concave / triangular / L-shaped outlines, leaving the box
	# floating mid-air. Try the preferred spot first, then search for an
	# interior fit; skip the unit entirely when nothing fits.
	var r := Rect2(clean[0], Vector2.ZERO)
	for q in clean:
		r = r.expand(q)
	if r.size.x > 1200.0 * MAP_SCALE and r.size.y > 1200.0 * MAP_SCALE:
		var ac_pos := _find_roof_ac_pos(roof_poly, r,
			Vector2(224, 160) * MAP_SCALE)
		if ac_pos.x < 1e19:
			_box(geo, Vector3(ac_pos.x,
				BASE_Y + h + (48 + 32) * MAP_SCALE, ac_pos.y),
				Vector3(224, 64, 160) * MAP_SCALE,
				c.darkened(0.3), 0.9)
	# Concave collider from wall quads + roof fan.
	var faces := PackedVector3Array()
	var n := clean.size()
	for i in range(n):
		var a := clean[i]
		var b2 := clean[(i + 1) % n]
		var a_top := Vector3(a.x, BASE_Y + h, a.y)
		var b_top := Vector3(b2.x, BASE_Y + h, b2.y)
		var a_bot := Vector3(a.x, BASE_Y, a.y)
		var b_bot3 := Vector3(b2.x, BASE_Y, b2.y)
		faces.append_array([a_top, a_bot, b_bot3, a_top, b_bot3, b_top])
	var tris := Geometry2D.triangulate_polygon(clean)
	for ti in range(0, tris.size(), 3):
		var p0 := clean[tris[ti]]
		var p1 := clean[tris[ti + 1]]
		var p2 := clean[tris[ti + 2]]
		faces.append_array([
			Vector3(p0.x, BASE_Y + h, p0.y),
			Vector3(p1.x, BASE_Y + h, p1.y),
			Vector3(p2.x, BASE_Y + h, p2.y)])
	if faces.is_empty():
		return
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(faces)
	var body := StaticBody3D.new()
	var col := CollisionShape3D.new()
	col.shape = shape
	body.add_child(col)
	geo.add_child(body)


## One textured tower (dev-mode wall texture). Walls carry the face UVs from
## building_texture.gd; the roof slab's top carries the roof face. Geometry
## (footprint/height) still comes from the live building, so moving or resizing
## a building in the editor keeps the painted texture mapped by face index.
func _build_textured_tower(geo: Node3D, d: Dictionary, tex: Texture2D) -> void:
	var layout := BuildingTexture.build_layout(d, BUILDING_HEIGHT_SCALE)
	if layout.is_empty() or (layout["faces"] as Array).is_empty():
		return
	var poly: PackedVector2Array = layout["poly"]
	var h: float = float(layout["height"])
	var faces: Array = layout["faces"]
	var face_uvs := _textured_face_uvs(String(d.get("texture", "")), faces)
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = tex
	mat.albedo_color = Color.WHITE
	mat.roughness = 0.85
	mat.texture_repeat = false
	for i in range(faces.size()):
		var fd: Dictionary = faces[i]
		if String(fd["kind"]) != "wall":
			continue
		_textured_wall(geo, fd["a"], fd["b"], BASE_Y + h, BASE_Y,
			fd["normal"], mat, face_uvs[i])
	# Roof: the same overhang slab the untextured towers use (offset 32px on
	# each side = the rect +64 lip), concrete parapet sides + textured top.
	var lip := CityLayout.offset_polygon_outward(poly, 32.0 * MAP_SCALE)
	var roof_poly := poly
	if lip.size() >= 3 and not Geometry2D.triangulate_polygon(lip).is_empty():
		roof_poly = lip
	var roof_y: float = BASE_Y + h + 48.0 * MAP_SCALE
	_wall_poly(geo, roof_poly, roof_y, BASE_Y + h, _concrete_roof_mat())
	_textured_flat_poly(geo, roof_poly, roof_y, mat, face_uvs[faces.size() - 1])
	# AC unit on large roofs (same placement rules as the batched towers).
	var bbox := Rect2(poly[0], Vector2.ZERO)
	for q in poly:
		bbox = bbox.expand(q)
	if bbox.size.x > 1200.0 * MAP_SCALE and bbox.size.y > 1200.0 * MAP_SCALE:
		var c: Color = d.get("color", Color(0.55, 0.56, 0.6))
		var ac_pos := _find_roof_ac_pos(roof_poly, bbox,
			Vector2(224, 160) * MAP_SCALE)
		if ac_pos.x < 1e19:
			_box(geo, Vector3(ac_pos.x,
				BASE_Y + h + (48 + 32) * MAP_SCALE, ac_pos.y),
				Vector3(224, 64, 160) * MAP_SCALE, c.darkened(0.3), 0.9)
	# Concave collider from wall quads + roof fan (same as custom towers; only
	# textured buildings pay for a per-building collider).
	var collision := PackedVector3Array()
	var n := poly.size()
	for i in range(n):
		var a := poly[i]
		var b := poly[(i + 1) % n]
		collision.append_array([
			Vector3(a.x, BASE_Y + h, a.y), Vector3(a.x, BASE_Y, a.y),
			Vector3(b.x, BASE_Y, b.y), Vector3(a.x, BASE_Y + h, a.y),
			Vector3(b.x, BASE_Y, b.y), Vector3(b.x, BASE_Y + h, b.y)])
	var tris := Geometry2D.triangulate_polygon(poly)
	for ti in range(0, tris.size(), 3):
		var p0 := poly[tris[ti]]
		var p1 := poly[tris[ti + 1]]
		var p2 := poly[tris[ti + 2]]
		collision.append_array([
			Vector3(p0.x, BASE_Y + h, p0.y),
			Vector3(p1.x, BASE_Y + h, p1.y),
			Vector3(p2.x, BASE_Y + h, p2.y)])
	if collision.is_empty():
		return
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(collision)
	var body := StaticBody3D.new()
	var col := CollisionShape3D.new()
	col.shape = shape
	body.add_child(col)
	geo.add_child(body)


## Saved UV rects (layout.json) matched to the live face list by index. Falls
## back to the freshly packed rects when the saved layout is missing or no
## longer matches (same deterministic packing as the exported base.svg).
func _textured_face_uvs(texture_dir: String, faces: Array) -> Array:
	var out: Array = []
	var meta := BuildingTexture.load_layout(texture_dir)
	var saved: Array = meta.get("faces", []) if not meta.is_empty() else []
	var aligned := saved.size() == faces.size()
	if aligned:
		for i in range(faces.size()):
			var sd: Dictionary = saved[i]
			if String(sd.get("kind", "")) != String((faces[i] as Dictionary)["kind"]) \
					or (sd.get("uv", []) as Array).size() != 4:
				aligned = false
				break
	for i in range(faces.size()):
		var fd: Dictionary = faces[i]
		if aligned:
			var u: Array = (saved[i] as Dictionary)["uv"]
			out.append(Rect2(float(u[0]), float(u[1]), float(u[2]), float(u[3])))
		else:
			out.append(fd["uv"])
	return out


## One wall elevation with the face's atlas UV rect. Winding is corrected like
## _emit_quad_batch so the face can never ship inside-out.
func _textured_wall(parent: Node3D, a: Vector2, b: Vector2, y_top: float,
		y_bottom: float, normal: Vector2, mat: Material, uv: Rect2) -> void:
	var n3 := Vector3(normal.x, 0.0, normal.y)
	var v0 := Vector3(a.x, y_top, a.y)
	var v1 := Vector3(b.x, y_top, b.y)
	var v2 := Vector3(b.x, y_bottom, b.y)
	var v3 := Vector3(a.x, y_bottom, a.y)
	# v=0 is the image top, so the wall top edge takes the rect's top row.
	var t0 := Vector2(uv.position.x, uv.position.y)
	var t1 := Vector2(uv.position.x + uv.size.x, uv.position.y)
	var t2 := Vector2(uv.position.x + uv.size.x, uv.position.y + uv.size.y)
	var t3 := Vector2(uv.position.x, uv.position.y + uv.size.y)
	var verts := PackedVector3Array([v0, v1, v2, v3])
	var uvs := PackedVector2Array([t0, t1, t2, t3])
	var cross := (v1 - v0).cross(v2 - v0)
	if cross.dot(n3) > 0.0:
		verts = PackedVector3Array([v0, v3, v2, v1])
		uvs = PackedVector2Array([t0, t3, t2, t1])
	_emit_batch(mat, true, verts,
		PackedVector3Array([n3, n3, n3, n3]), uvs,
		PackedVector2Array(), PackedColorArray(),
		PackedInt32Array([0, 1, 2, 0, 2, 3]))


## Textured horizontal cap (roof). UVs are a bbox projection of the roof
## polygon onto the atlas roof rect, so a custom outline stretches only at its
## own edges (documented in the export README).
func _textured_flat_poly(parent: Node3D, poly: PackedVector2Array, y: float,
		mat: Material, uv: Rect2) -> void:
	var tris := Geometry2D.triangulate_polygon(poly)
	if tris.is_empty():
		return
	var bbox := Rect2(poly[0], Vector2.ZERO)
	for p in poly:
		bbox = bbox.expand(p)
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	for p in poly:
		verts.append(Vector3(p.x, y, p.y))
		normals.append(Vector3.UP)
		var tx := (p.x - bbox.position.x) / maxf(bbox.size.x, 0.001)
		var ty := (p.y - bbox.position.y) / maxf(bbox.size.y, 0.001)
		uvs.append(Vector2(uv.position.x + tx * uv.size.x,
			uv.position.y + ty * uv.size.y))
	var idx := PackedInt32Array()
	var flip := false
	if tris.size() >= 3:
		var p0: Vector2 = poly[tris[0]]
		var p1: Vector2 = poly[tris[1]]
		var p2: Vector2 = poly[tris[2]]
		var e1 := Vector3(p1.x, y, p1.y) - Vector3(p0.x, y, p0.y)
		var e2 := Vector3(p2.x, y, p2.y) - Vector3(p0.x, y, p0.y)
		flip = e1.cross(e2).y > 0.0
	for ti in range(0, tris.size(), 3):
		if flip:
			idx.append_array([tris[ti], tris[ti + 2], tris[ti + 1]])
		else:
			idx.append_array([tris[ti], tris[ti + 1], tris[ti + 2]])
	_emit_batch(mat, true, verts, normals, uvs, PackedVector2Array(),
		PackedColorArray(), idx)


func _building_texture(d: Dictionary) -> Texture2D:
	var dir := String(d.get("texture", ""))
	if dir.is_empty():
		return null
	return BuildingTexture.load_texture(dir)


func _roof_box_fits(poly: PackedVector2Array, center: Vector2, half: Vector2) -> bool:
	# Whole AC footprint (center + 4 corners) must be over the roof slab,
	# otherwise the box reads as floating mid-air next to the tower.
	if not Geometry2D.is_point_in_polygon(center, poly):
		return false
	for sx in [-1.0, 1.0]:
		for sy in [-1.0, 1.0]:
			if not Geometry2D.is_point_in_polygon(
					center + Vector2(sx * half.x, sy * half.y), poly):
				return false
	return true


func _find_roof_ac_pos(roof_poly: PackedVector2Array, bbox: Rect2,
		box_size: Vector2) -> Vector2:
	# Returns Vector2(1e20, 0) when no fully-supported spot exists (caller
	# skips the unit instead of floating it). Prefers the legacy corner
	# offset so rectangular-ish roofs look unchanged; otherwise takes the
	# interior fit closest to the bounding-box center.
	var half := box_size * 0.5
	var preferred := Vector2(bbox.position.x + 440.0 * MAP_SCALE,
		bbox.position.y + 400.0 * MAP_SCALE)
	if _roof_box_fits(roof_poly, preferred, half):
		return preferred
	var center := bbox.get_center()
	var best := Vector2(1e20, 0.0)
	var best_d2 := 1e30
	var step := 200.0 * MAP_SCALE
	var x0 := bbox.position.x + half.x
	var x1 := bbox.position.x + bbox.size.x - half.x
	var y0 := bbox.position.y + half.y
	var y1 := bbox.position.y + bbox.size.y - half.y
	if x1 < x0 or y1 < y0:
		return best
	var y := y0
	while y <= y1:
		var x := x0
		while x <= x1:
			var c := Vector2(x, y)
			if _roof_box_fits(roof_poly, c, half):
				var d2 := c.distance_squared_to(center)
				if d2 < best_d2:
					best_d2 = d2
					best = c
			x += step
		y += step
	return best


func _prop_mat(tex: Texture2D, shade: Color, edges := true) -> StandardMaterial3D:
	# The rim pass costs a second additive fragment pass with 13 texture taps
	# per visible prop pixel; the low preset turns it off entirely.
	edges = edges and QualitySettings.prop_edge_light
	var key := tex.resource_path + "|" + shade.to_html() + ("|e" if edges else "")
	if _prop_mats.has(key):
		return _prop_mats[key]
	var m := StandardMaterial3D.new()
	# Same lit alpha-scissored setup as ActorMirror3D quads: tower shadows
	# are received on the fronds and each slice casts a real silhouette.
	m.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	m.roughness = 1.0
	m.metallic = 0.0
	m.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	m.alpha_scissor_threshold = 0.5
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.albedo_color = shade
	m.albedo_texture = tex
	if edges:
		# Stacked prop slices get the same stylized rim as actors, as an
		# additive next pass (see sprite_edge_light.gdshader), scaled to
		# PROP_EDGE_OPACITY so the sliced stack's many outlines stay subtle.
		# Width is
		# derived from the imported (4x) texture so the rim keeps the same
		# world-space proportion the actor sprites use; the clamps are
		# scaled by SVG_TEX_SCALE for the same reason.
		var edge := ShaderMaterial.new()
		edge.shader = PROP_EDGE_SHADER
		var size := tex.get_size()
		edge.set_shader_parameter("sprite_tex", tex)
		edge.set_shader_parameter("tex_size", size)
		edge.set_shader_parameter("width_px", clampf(
			minf(size.x, size.y) * ActorMirror3D.EDGE_WIDTH_RATIO,
			ActorMirror3D.EDGE_WIDTH_MIN * SVG_TEX_SCALE,
			ActorMirror3D.EDGE_WIDTH_MAX * SVG_TEX_SCALE))
		edge.set_shader_parameter("key_color", ActorMirror3D.edge_light_color)
		edge.set_shader_parameter("key_strength",
			ActorMirror3D.edge_light_strength * PROP_EDGE_OPACITY)
		edge.set_shader_parameter("key_dir", ActorMirror3D.edge_light_dir)
		m.next_pass = edge
	_prop_mats[key] = m
	return m


func _trunk_cylinder_mesh() -> ArrayMesh:
	# Shared unit-height low-poly trunk: six flat-shaded facets plus top and
	# bottom caps. Instances scale Y to their stacked-trunk height, so one
	# ArrayMesh and one MultiMesh draw cover every palm on the island. Normals
	# are per-facet (the low-poly read); the bark colour comes from the
	# pt-1a-derived texture in _trunk_material, not baked vertex colours.
	if _trunk_mesh != null:
		return _trunk_mesh
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var hb := -0.5
	var ht := 0.5
	var rb := TRUNK_BOTTOM_RADIUS
	var rt := TRUNK_TOP_RADIUS
	for i in range(TRUNK_SEGMENTS):
		var a0 := TAU * float(i) / float(TRUNK_SEGMENTS)
		var a1 := TAU * float(i + 1) / float(TRUNK_SEGMENTS)
		var c0 := Vector3(cos(a0), 0.0, sin(a0))
		var c1 := Vector3(cos(a1), 0.0, sin(a1))
		var b0 := c0 * rb + Vector3(0.0, hb, 0.0)
		var b1 := c1 * rb + Vector3(0.0, hb, 0.0)
		var t0 := c0 * rt + Vector3(0.0, ht, 0.0)
		var t1 := c1 * rt + Vector3(0.0, ht, 0.0)
		var n := Vector3(cos((a0 + a1) * 0.5), 0.0,
			sin((a0 + a1) * 0.5)).normalized()
		st.set_normal(n)
		st.add_vertex(b0)
		st.add_vertex(b1)
		st.add_vertex(t1)
		st.add_vertex(b0)
		st.add_vertex(t1)
		st.add_vertex(t0)
		# Caps: the top one is what the straight-down gameplay camera sees.
		st.set_normal(Vector3.UP)
		st.add_vertex(Vector3(0.0, ht, 0.0))
		st.add_vertex(t0)
		st.add_vertex(t1)
		st.set_normal(Vector3.DOWN)
		st.add_vertex(Vector3(0.0, hb, 0.0))
		st.add_vertex(b1)
		st.add_vertex(b0)
	_trunk_mesh = st.commit()
	return _trunk_mesh


func _wood_palette(slice_key: String, fallback: Color) -> Array:
	# Sample a real round-slice texture and pull three tones out of its pixel
	# distribution (dark / mid / light, picked at the 10th / 50th / 85th
	# luminance percentile). A low-poly post then inherits the art's own tones
	# and their spread instead of an invented flat colour. The sampled sRGB
	# components are handed straight to the shader's vec3 uniforms: this
	# project defines stylized prop/material colours that way (no sRGB decode),
	# so the post reads with the same tones as the authored slice instead of
	# collapsing to near-black under the noon sun. Cached per slice key.
	if _wood_pals.has(slice_key):
		return _wood_pals[slice_key]
	var fallback_pal := [Vector3(fallback.r, fallback.g, fallback.b),
		Vector3(fallback.r, fallback.g, fallback.b),
		Vector3(fallback.r, fallback.g, fallback.b)]
	if not PALM_TEX.has(slice_key):
		return fallback_pal
	var tex: Texture2D = PALM_TEX[slice_key]
	var img: Image = tex.get_image() if tex != null else null
	if img == null:
		return fallback_pal
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_RGBA8)
	const BINS := 16
	var sr := PackedFloat32Array()
	var sg := PackedFloat32Array()
	var sb := PackedFloat32Array()
	var sw := PackedFloat32Array()
	sr.resize(BINS)
	sg.resize(BINS)
	sb.resize(BINS)
	sw.resize(BINS)
	# Step 2: the imported svg is 4x and opaque pixels are all we need, so
	# every other row/column keeps the palette statistics without sampling
	# all ~20k texels.
	var w := img.get_width()
	var h := img.get_height()
	for y in range(0, h, 2):
		for x in range(0, w, 2):
			var c := img.get_pixel(x, y)
			if c.a < 0.5:
				continue
			var bi := clampi(int(c.get_luminance() * float(BINS)), 0, BINS - 1)
			sr[bi] += c.r
			sg[bi] += c.g
			sb[bi] += c.b
			sw[bi] += 1.0
	var total := 0.0
	for i in range(BINS):
		total += sw[i]
	if total <= 0.0:
		return fallback_pal
	var pal: Array = []
	# 10% / 50% / 85% land in the art's three flat tones (the #442d22 dark
	# spots, the #693c27 body and the #684d43 light spots); a 15% cut skipped
	# the dark band entirely because the body tone is half the pixels.
	for q in [0.10, 0.5, 0.85]:
		var target := total * float(q)
		var acc := 0.0
		var pick := -1
		for i in range(BINS):
			acc += sw[i]
			if acc >= target and sw[i] > 0.0:
				pick = i
				break
		if pick < 0:
			return fallback_pal
		var band := Color(sr[pick] / sw[pick], sg[pick] / sw[pick],
			sb[pick] / sw[pick])
		pal.append(Vector3(band.r, band.g, band.b))
	_wood_pals[slice_key] = pal
	return pal


func _trunk_material() -> ShaderMaterial:
	# Bark palette sampled from pt-1a (see _wood_palette). The shader
	# (palm_trunk.gdshader) scatters those tones with world-space 3D noise, so
	# the mottle keeps a constant physical size on the tall non-uniformly
	# scaled instances and needs no UVs. Culling is disabled so a custom
	# one-sided stack can never show an inside-out trunk.
	if _trunk_mat != null:
		return _trunk_mat
	var pal := _wood_palette("pt-1a", TRUNK_COLOR)
	var m := ShaderMaterial.new()
	m.shader = PALM_TRUNK_SHADER
	m.set_shader_parameter("palette_dark", pal[0])
	m.set_shader_parameter("palette_mid", pal[1])
	m.set_shader_parameter("palette_light", pal[2])
	m.set_shader_parameter("noise_scale", 1.0 / TRUNK_NOISE_CELL)
	_trunk_mat = m
	return _trunk_mat


func _utility_pole_material() -> ShaderMaterial:
	# Same world-space grain shader as the palm trunks, but sampled from the
	# up-1 wood stamp and with a wider noise cell so it reads as sawn timber
	# rather than spotted bark. One shared material for every utility pole.
	if _utility_pole_mat != null:
		return _utility_pole_mat
	var pal := _wood_palette(UTILITY_SHAFT_KEY, UTILITY_WOOD)
	var m := ShaderMaterial.new()
	m.shader = PALM_TRUNK_SHADER
	m.set_shader_parameter("palette_dark", pal[0])
	m.set_shader_parameter("palette_mid", pal[1])
	m.set_shader_parameter("palette_light", pal[2])
	m.set_shader_parameter("noise_scale", 1.0 / UTILITY_NOISE_CELL)
	_utility_pole_mat = m
	return _utility_pole_mat


func _flush_prop_trunks(parent: Node3D, items: Array) -> void:
	# One batched MultiMesh for every palm trunk (same draw-call reasoning as
	# _flush_prop_group). Each instance sits at its trunk's mid-height and
	# scales the unit cylinder to the stacked trunk height.
	if items.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = _trunk_cylinder_mesh()
	mm.instance_count = items.size()
	for n in range(items.size()):
		var e: Dictionary = items[n]
		var h := float(e["height"])
		var basis := Basis(Vector3.UP, float(e["yaw"])) \
			* Basis.from_scale(Vector3(1.0, h, 1.0))
		mm.set_instance_transform(n, Transform3D(basis, e["pos"]))
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = _trunk_material()
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON \
		if QualitySettings.prop_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Tight per-cell bounds (the trunk instances stretch up to ~2.5x palm
	# height, hence the vertical margin) so off-screen palms are culled.
	var extra := 0.0
	var trunk_top := 0.0
	for e in items:
		var ed: Dictionary = e
		extra = maxf(extra, float(ed["height"]) * 0.5)
		trunk_top = maxf(trunk_top,
			float((ed["pos"] as Vector3).y) + float(ed["height"]) * 0.5)
	mmi.custom_aabb = _prop_batch_aabb(items, extra)
	# Long dawn/dusk shadows outlive the tight cell bounds: keep the batch
	# alive past the screen edge while its streak can reach into view.
	if mmi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
		mmi.extra_cull_margin = minf(
			trunk_top * SHADOW_CULL_FACTOR + 1000.0 * MAP_SCALE,
			PROP_SHADOW_MARGIN)
	parent.add_child(mmi)


func _trunk_entry(pos: Vector2, yaw: float, base_y: float, hs: float,
		i0: int, i1: int) -> Dictionary:
	# A contiguous run of trunk slices (normally the whole pt-1..pt-1a stack)
	# becomes ONE cylinder spanning the run's stacked height. Slice i sat at
	# base_y + i * PROP_SLICE_H, so the run tops out above i1; the fronds start
	# exactly at that rim. The bottom reaches the grass, not the floating
	# slice-stack base (see TRUNK_BASE_Y).
	var top := base_y + float(i1 + 1) * PROP_SLICE_H * hs - TRUNK_TOP_INSET
	var bottom := base_y + float(i0) * PROP_SLICE_H * hs
	if i0 == 0:
		# Normal palm stack: plant the trunk on the grass instead of the
		# legacy floating slice height (see TRUNK_BASE_Y).
		bottom = TRUNK_BASE_Y
	var height := top - bottom
	return {"pos": Vector3(pos.x, bottom + height * 0.5, pos.y),
		"yaw": yaw, "height": height}


func _street_pole_entry(pos: Vector2, yaw: float, base_y: float,
		shaft_start: int, top_i: int, prop_idx: int = -1) -> Dictionary:
	# A contiguous run of sl-1 shaft slices becomes ONE low-poly pole. It
	# starts at the base plate on the ground (not the floating slice-stack
	# height) and runs past the topmost arm slice so the flat cobra head always
	# sits on the shaft instead of hovering over it.
	var last := maxi(top_i, shaft_start)
	var top := base_y + float(last) * PROP_SLICE_H + STREET_POLE_TOP_LAP
	var height := top - STREET_BASE_BOTTOM
	return {"pos": Vector3(pos.x, STREET_BASE_BOTTOM + height * 0.5, pos.y),
		"yaw": yaw, "height": height, "prop": prop_idx}


func _utility_pole_entry(pos: Vector2, yaw: float, base_y: float,
		shaft_start: int, top_i: int, prop_idx: int = -1) -> Dictionary:
	# The up-1 run becomes one timber post planted on the ground, running past
	# the crossarm slice so the flat bar sits on the post instead of hovering.
	var last := maxi(top_i, shaft_start)
	var top := base_y + float(last) * PROP_SLICE_H + UTILITY_POLE_TOP_LAP
	var height := top - UTILITY_BASE_BOTTOM
	return {"pos": Vector3(pos.x, UTILITY_BASE_BOTTOM + height * 0.5, pos.y),
		"yaw": yaw, "height": height, "prop": prop_idx}


func _pole_entry_for(pid: String, pos: Vector2, yaw: float, base_y: float,
		shaft_start: int, top_i: int, prop_idx: int) -> Dictionary:
	if pid == "utilitypole":
		return _utility_pole_entry(pos, yaw, base_y, shaft_start, top_i,
			prop_idx)
	return _street_pole_entry(pos, yaw, base_y, shaft_start, top_i, prop_idx)


func _street_pole_mesh() -> ArrayMesh:
	# Shared unit-height streetlight: rectangular base plate + six-facet
	# tapered shaft. Instances scale Y to the real pole height, so the plinth
	# keeps a fixed world footprint while the pole stretches upwards. The
	# plinth's share of the unit mesh is baked against STREET_POLE_REF_H, which
	# is the standard stack's height (a custom stack shrinks it proportionally,
	# below the sidewalk surface where it is invisible anyway).
	if _street_pole_shaft != null:
		return _street_pole_shaft
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var hb := -0.5
	var ht := 0.5
	var base_top := hb + STREET_BASE_H / STREET_POLE_REF_H
	_st_add_box(st, Vector3(0.0, (hb + base_top) * 0.5, 0.0),
		Vector3(STREET_BASE_HALF, (base_top - hb) * 0.5, STREET_BASE_HALF))
	var rb := STREET_POLE_RADIUS_BOTTOM
	var rt := STREET_POLE_RADIUS_TOP
	_st_add_tapered_shaft(st, STREET_POLE_SEGMENTS, rb, rt, base_top, ht)
	_street_pole_shaft = st.commit()
	return _street_pole_shaft


## Shared low-poly tapered post body (flat per-facet normals + end caps).
## Used by the streetlight shaft and the solid wooden utility pole.
func _st_add_tapered_shaft(st: SurfaceTool, segments: int, rb: float,
		rt: float, y0: float, y1: float) -> void:
	for i in range(segments):
		var a0 := TAU * float(i) / float(segments)
		var a1 := TAU * float(i + 1) / float(segments)
		var c0 := Vector3(cos(a0), 0.0, sin(a0))
		var c1 := Vector3(cos(a1), 0.0, sin(a1))
		var b0 := c0 * rb + Vector3(0.0, y0, 0.0)
		var b1 := c1 * rb + Vector3(0.0, y0, 0.0)
		var t0 := c0 * rt + Vector3(0.0, y1, 0.0)
		var t1 := c1 * rt + Vector3(0.0, y1, 0.0)
		st.set_normal(Vector3(cos((a0 + a1) * 0.5), 0.0,
			sin((a0 + a1) * 0.5)).normalized())
		# Clockwise-from-outside winding (Godot front faces are clockwise).
		st.add_vertex(b0)
		st.add_vertex(b1)
		st.add_vertex(t1)
		st.add_vertex(b0)
		st.add_vertex(t1)
		st.add_vertex(t0)
		# The top cap is what the straight-down gameplay camera sees.
		st.set_normal(Vector3.UP)
		st.add_vertex(Vector3(0.0, y1, 0.0))
		st.add_vertex(t0)
		st.add_vertex(t1)
		st.set_normal(Vector3.DOWN)
		st.add_vertex(Vector3(0.0, y0, 0.0))
		st.add_vertex(b1)
		st.add_vertex(b0)


func _utility_pole_mesh() -> ArrayMesh:
	# A plain eight-facet tapered timber post, no plinth: the pole is planted
	# straight in the ground. Instances scale Y to the stack height, so the
	# shared unit-height mesh keeps a fixed physical radius.
	if _utility_pole_shaft != null:
		return _utility_pole_shaft
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_st_add_tapered_shaft(st, UTILITY_POLE_SEGMENTS,
		UTILITY_POLE_RADIUS_BOTTOM, UTILITY_POLE_RADIUS_TOP, -0.5, 0.5)
	_utility_pole_shaft = st.commit()
	return _utility_pole_shaft


## Standing timber crossarm: one box beam, four ceramic insulators and a
## transformer can. The up-2 flat sprite is far too thin for the alpha scissor
## at gameplay zoom (it vanished while its shadow kept drawing), so the bar is
## real low-poly geometry. Vertex colours let every pole share one material and
## one MultiMesh draw per world cell.
func _utility_crossarm_mesh() -> ArrayMesh:
	if _utility_arm_mesh != null:
		return _utility_arm_mesh
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_st_add_colored_box(st, Vector3.ZERO,
		Vector3(UTILITY_ARM_LEN * 0.5, UTILITY_ARM_H * 0.5,
			UTILITY_ARM_D * 0.5),
		UTILITY_ARM_WOOD_TOP, UTILITY_ARM_WOOD_SIDE,
		UTILITY_ARM_WOOD_BOTTOM)
	for x in UTILITY_ARM_INSULATOR_X:
		_st_add_colored_cylinder(st, float(x),
			UTILITY_ARM_H * 0.5 + UTILITY_ARM_INSULATOR_H * 0.5, 0.0,
			UTILITY_ARM_INSULATOR_R, UTILITY_ARM_INSULATOR_H,
			UTILITY_ARM_H_SEGMENTS, UTILITY_ARM_GLASS_SIDE,
			UTILITY_ARM_GLASS_TOP, UTILITY_ARM_GLASS_BOTTOM)
	_st_add_colored_cylinder(st, UTILITY_ARM_CAN_X,
		-UTILITY_ARM_H * 0.5 - UTILITY_ARM_CAN_H * 0.5 - 3.0, 0.0,
		UTILITY_ARM_CAN_R, UTILITY_ARM_CAN_H, UTILITY_ARM_H_SEGMENTS,
		UTILITY_ARM_CAN_SIDE, UTILITY_ARM_CAN_TOP,
		UTILITY_ARM_CAN_BOTTOM)
	_utility_arm_mesh = st.commit()
	return _utility_arm_mesh


## Ground pose of the same bar: no transformer can (it hangs below the beam and
## would bury itself), just the plank and its insulators lying face-up.
func _utility_fallen_arm_mesh() -> ArrayMesh:
	if _utility_fallen_arm_cache != null:
		return _utility_fallen_arm_cache
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	_st_add_colored_box(st, Vector3.ZERO,
		Vector3(UTILITY_ARM_LEN * 0.5, UTILITY_ARM_H * 0.5,
			UTILITY_ARM_D * 0.5),
		UTILITY_ARM_WOOD_TOP, UTILITY_ARM_WOOD_SIDE,
		UTILITY_ARM_WOOD_BOTTOM)
	for x in UTILITY_ARM_INSULATOR_X:
		_st_add_colored_cylinder(st, float(x),
			UTILITY_ARM_H * 0.5 + UTILITY_ARM_INSULATOR_H * 0.5, 0.0,
			UTILITY_ARM_INSULATOR_R, UTILITY_ARM_INSULATOR_H,
			UTILITY_ARM_H_SEGMENTS, UTILITY_ARM_GLASS_SIDE,
			UTILITY_ARM_GLASS_TOP, UTILITY_ARM_GLASS_BOTTOM)
	_utility_fallen_arm_cache = st.commit()
	return _utility_fallen_arm_cache


## Flat-per-face box with separate top / side / bottom vertex colours.
func _st_add_colored_box(st: SurfaceTool, c: Vector3, h: Vector3,
		top: Color, side: Color, bottom: Color) -> void:
	var x0 := c.x - h.x
	var x1 := c.x + h.x
	var y0 := c.y - h.y
	var y1 := c.y + h.y
	var z0 := c.z - h.z
	var z1 := c.z + h.z
	var p := [
		Vector3(x0, y0, z0), Vector3(x1, y0, z0),
		Vector3(x1, y1, z0), Vector3(x0, y1, z0),
		Vector3(x0, y0, z1), Vector3(x1, y0, z1),
		Vector3(x1, y1, z1), Vector3(x0, y1, z1),
	]
	# Godot front faces are clockwise, i.e. ((b-a)x(c-a)).dot(outward) < 0
	# (same convention as _emit_quad_batch). The corner order and the normal
	# must agree: the crossarm is drawn by a back-face-culled material, so a
	# reversed ring shows the inside of the box instead of its shell.
	var faces := [
		[3, 2, 6, 7, Vector3(0.0, 1.0, 0.0)],   # +Y top
		[0, 4, 5, 1, Vector3(0.0, -1.0, 0.0)],  # -Y bottom
		[1, 5, 6, 2, Vector3(1.0, 0.0, 0.0)],   # +X
		[0, 3, 7, 4, Vector3(-1.0, 0.0, 0.0)],  # -X
		[4, 7, 6, 5, Vector3(0.0, 0.0, 1.0)],   # +Z
		[0, 1, 2, 3, Vector3(0.0, 0.0, -1.0)],  # -Z
	]
	for f in faces:
		var n: Vector3 = f[4]
		var col := side
		if n.y > 0.5:
			col = top
		elif n.y < -0.5:
			col = bottom
		var a: Vector3 = p[int(f[0])]
		var b: Vector3 = p[int(f[1])]
		var cc: Vector3 = p[int(f[2])]
		var d: Vector3 = p[int(f[3])]
		st.set_color(col)
		st.set_normal(n)
		st.add_vertex(a)
		st.add_vertex(b)
		st.add_vertex(cc)
		st.add_vertex(a)
		st.add_vertex(cc)
		st.add_vertex(d)


## Flat-shaded six-sided cylinder with coloured sides / caps (insulators and
## the transformer can).
func _st_add_colored_cylinder(st: SurfaceTool, cx: float, cy: float,
		cz: float, radius: float, height: float, segments: int,
		side: Color, top: Color, bottom: Color) -> void:
	var y0 := cy - height * 0.5
	var y1 := cy + height * 0.5
	for i in range(segments):
		var a0 := TAU * float(i) / float(segments)
		var a1 := TAU * float(i + 1) / float(segments)
		var c0 := Vector3(cos(a0), 0.0, sin(a0))
		var c1 := Vector3(cos(a1), 0.0, sin(a1))
		var b0 := c0 * radius + Vector3(cx, y0, cz)
		var b1 := c1 * radius + Vector3(cx, y0, cz)
		var t0 := c0 * radius + Vector3(cx, y1, cz)
		var t1 := c1 * radius + Vector3(cx, y1, cz)
		st.set_color(side)
		st.set_normal(Vector3(cos((a0 + a1) * 0.5), 0.0,
			sin((a0 + a1) * 0.5)).normalized())
		# Clockwise-from-outside winding (Godot front faces are clockwise).
		st.add_vertex(b0)
		st.add_vertex(b1)
		st.add_vertex(t1)
		st.add_vertex(b0)
		st.add_vertex(t1)
		st.add_vertex(t0)
		st.set_color(top)
		st.set_normal(Vector3.UP)
		st.add_vertex(Vector3(cx, y1, cz))
		st.add_vertex(t0)
		st.add_vertex(t1)
		st.set_color(bottom)
		st.set_normal(Vector3.DOWN)
		st.add_vertex(Vector3(cx, y0, cz))
		st.add_vertex(b1)
		st.add_vertex(b0)


## Six-faced box used by the streetlight plinth (flat per-face normals).
func _st_add_box(st: SurfaceTool, c: Vector3, h: Vector3) -> void:
	var x0 := c.x - h.x
	var x1 := c.x + h.x
	var y0 := c.y - h.y
	var y1 := c.y + h.y
	var z0 := c.z - h.z
	var z1 := c.z + h.z
	var p := [
		Vector3(x0, y0, z0), Vector3(x1, y0, z0),
		Vector3(x1, y1, z0), Vector3(x0, y1, z0),
		Vector3(x0, y0, z1), Vector3(x1, y0, z1),
		Vector3(x1, y1, z1), Vector3(x0, y1, z1),
	]
	var faces := [
		[3, 2, 6, 7, Vector3(0.0, 1.0, 0.0)],   # +Y top
		[0, 4, 5, 1, Vector3(0.0, -1.0, 0.0)],  # -Y bottom
		[1, 5, 6, 2, Vector3(1.0, 0.0, 0.0)],   # +X
		[0, 3, 7, 4, Vector3(-1.0, 0.0, 0.0)],  # -X
		[4, 7, 6, 5, Vector3(0.0, 0.0, 1.0)],   # +Z
		[0, 1, 2, 3, Vector3(0.0, 0.0, -1.0)],  # -Z
	]
	for f in faces:
		var n: Vector3 = f[4]
		var a: Vector3 = p[int(f[0])]
		var b: Vector3 = p[int(f[1])]
		var cc: Vector3 = p[int(f[2])]
		var d: Vector3 = p[int(f[3])]
		st.set_normal(n)
		st.add_vertex(a)
		st.add_vertex(b)
		st.add_vertex(cc)
		st.add_vertex(a)
		st.add_vertex(cc)
		st.add_vertex(d)


func _street_pole_material() -> StandardMaterial3D:
	# One shared dark-steel material for every lamp on the island. Culling is
	# disabled (like the trunk) so a mirrored/edited stack can never show an
	# inside-out shaft.
	if _street_pole_mat != null:
		return _street_pole_mat
	var m := StandardMaterial3D.new()
	m.albedo_color = STREET_STEEL
	m.roughness = 0.65
	m.metallic = 0.15
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	_street_pole_mat = m
	return _street_pole_mat


func _flush_prop_street_poles(parent: Node3D, items: Array) -> void:
	_flush_prop_pole_batch(parent, items, _street_pole_mesh(),
		_street_pole_material())


func _flush_prop_utility_poles(parent: Node3D, items: Array) -> void:
	_flush_prop_pole_batch(parent, items, _utility_pole_mesh(),
		_utility_pole_material())


func _utility_arm_material() -> StandardMaterial3D:
	# Vertex-coloured solid: beam/insulator/can colours ride in the mesh, so
	# every crossarm on the island is one material and one draw per cell.
	return _cmat(0.9)


func _flush_prop_utility_arms(parent: Node3D, items: Array) -> void:
	# One MultiMesh of the shared low-poly crossarm, batched per world cell
	# (same culling reasoning as the trunks and poles). Each instance scales
	# the mesh by the stack's growth factor and yaws the bar across the wire
	# run. `instances` entries let a knock hide only that pole's standing arm.
	if items.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = _utility_crossarm_mesh()
	mm.instance_count = items.size()
	for n in range(items.size()):
		var e: Dictionary = items[n]
		var g := float(e["g"])
		var basis := Basis(Vector3.UP, float(e["yaw"])) \
			* Basis.from_scale(Vector3(g, g, g))
		mm.set_instance_transform(n, Transform3D(basis, e["pos"]))
		var pi := int(e.get("prop", -1))
		if pi >= 0:
			if not _knock_prop_instances.has(pi):
				_knock_prop_instances[pi] = {}
			if not _knock_prop_instances[pi].has("instances"):
				_knock_prop_instances[pi]["instances"] = []
			(_knock_prop_instances[pi]["instances"] as Array).append([mm, n])
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = _utility_arm_material()
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON \
		if QualitySettings.prop_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.custom_aabb = _prop_batch_aabb(items)
	if mmi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
		var arm_top := 0.0
		for e in items:
			arm_top = maxf(arm_top, float(((e as Dictionary)["pos"] as Vector3).y))
		mmi.extra_cull_margin = minf(
			arm_top * SHADOW_CULL_FACTOR + 1000.0 * MAP_SCALE,
			PROP_SHADOW_MARGIN)
	parent.add_child(mmi)


## Record one standing utility pole for the overhead wire pass. Called from the
## pole flush, before the up-2 arm slice (which adds arm_y/g) is seen.
func _wire_pole_record(d: Dictionary, pi: int, pos: Vector2, yaw: float,
		entry: Dictionary) -> void:
	var rec: Dictionary = d.get(pi, {})
	rec["pos"] = pos
	rec["yaw"] = yaw
	rec["top"] = float(entry["pos"].y) + float(entry["height"]) * 0.5
	d[pi] = rec


## String three overhead conductors from every standing utility pole to its two
## closest neighbouring poles. One span node per unique pair (a mesh holding all
## three wires), so the engine frustum-culls each span and a knock can hide
## only the spans touching the flattened pole. Nearest-neighbour pairing is the
## shipped line topology: poles are planted along a road at a fixed pitch, so
## the closest poles are normally the next ones down the same run; the second
## link carries the line around corners and down both directions of a street.
func _build_utility_wires(parent: Node3D, poles: Dictionary) -> void:
	if poles.size() < 2:
		return
	var ids: Array = poles.keys()
	ids.sort()
	var attach := {} # prop index -> Array[Vector3] of the three insulator tops
	for pi in ids:
		var rec: Dictionary = poles[pi]
		var pos: Vector2 = rec["pos"]
		var yaw := float(rec["yaw"])
		var bar := Vector2(cos(yaw), -sin(yaw)) # crossarm local +X in 2D
		var g := 1.0
		var y := float(rec["top"]) - 24.0 # custom stack with no up-2 arm
		if rec.has("arm_y"):
			g = float(rec.get("g", 1.0))
			y = float(rec["arm_y"]) \
				+ (UTILITY_ARM_H * 0.5 + UTILITY_ARM_INSULATOR_H) * g
		var pts: Array = []
		if rec.has("arm_y"):
			for x in UTILITY_WIRE_INSET:
				pts.append(Vector3(pos.x + bar.x * float(x) * g, y,
					pos.y + bar.y * float(x) * g))
		else:
			# Armless custom stack: single centre wire, no phantom offsets.
			pts.append(Vector3(pos.x, y, pos.y))
		attach[pi] = pts
	var holder := Node3D.new()
	holder.name = "Wires"
	parent.add_child(holder)
	var seen := {} # Vector2i(lo, hi) -> true, so an A<->B pair strings once
	for a in ids:
		var pa: Vector2 = (poles[a] as Dictionary)["pos"]
		# Two minima in one pass: every pole links to its two nearest poles.
		var best1 := -1
		var best2 := -1
		var d1 := INF
		var d2 := INF
		for b in ids:
			if b == a:
				continue
			var dd := pa.distance_squared_to((poles[b] as Dictionary)["pos"])
			if dd < d1:
				d2 = d1
				best2 = best1
				d1 = dd
				best1 = b
			elif dd < d2:
				d2 = dd
				best2 = b
		for other in [best1, best2]:
			if int(other) < 0:
				continue
			var pb: Vector2 = (poles[other] as Dictionary)["pos"]
			if pa.distance_to(pb) > UTILITY_WIRE_MAX_SPAN:
				continue
			var pair := Vector2i(mini(int(a), int(other)),
				maxi(int(a), int(other)))
			if seen.has(pair):
				continue
			seen[pair] = true
			var mi := _wire_span_mesh(attach[a], attach[other])
			holder.add_child(mi)
			for key in [int(a), int(other)]:
				if not _wires_by_prop.has(key):
					_wires_by_prop[key] = []
				(_wires_by_prop[key] as Array).append(mi)


## One span: three shallow-catenary ribbons (one per conductor) in one mesh.
## The ribbon is horizontal and double-sided, which is all the straight-down
## gameplay camera can see; the orbit camera sees the same thin line.
func _wire_span_mesh(a: Array, b: Array) -> MeshInstance3D:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var half := UTILITY_WIRE_WIDTH * 0.5
	for w in range(mini(a.size(), b.size())):
		var p0: Vector3 = a[w]
		var p1: Vector3 = b[w]
		var span := Vector2(p1.x - p0.x, p1.z - p0.z).length()
		var sag := minf(span * UTILITY_WIRE_SAG_FRAC, UTILITY_WIRE_SAG_MAX)
		var prev := p0
		for k in range(1, UTILITY_WIRE_SEGMENTS + 1):
			var t := float(k) / float(UTILITY_WIRE_SEGMENTS)
			var cur := p0.lerp(p1, t)
			# Parabolic approximation of the catenary: 4*t*(1-t) peaks at 1.
			cur.y -= sag * 4.0 * t * (1.0 - t)
			var dir := Vector3(cur.x - prev.x, 0.0, cur.z - prev.z)
			if dir.length_squared() < 1e-6:
				prev = cur
				continue
			dir = dir.normalized()
			var side := Vector3(-dir.z, 0.0, dir.x) * half
			st.set_normal(Vector3.UP)
			st.add_vertex(prev - side)
			st.add_vertex(prev + side)
			st.add_vertex(cur + side)
			st.add_vertex(prev - side)
			st.add_vertex(cur + side)
			st.add_vertex(cur - side)
			prev = cur
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _utility_wire_material()
	# A 5 px ribbon casts no useful shadow, so keep it out of the depth pass.
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


func _utility_wire_material() -> StandardMaterial3D:
	# Unshaded: the conductors are almost black anyway, and a shaded 5 px
	# ribbon flickers as its facet normal changes along the sag.
	if _utility_wire_mat != null:
		return _utility_wire_mat
	var m := StandardMaterial3D.new()
	m.albedo_color = UTILITY_WIRE_COLOR
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.roughness = 1.0
	_utility_wire_mat = m
	return _utility_wire_mat


## Batched low-poly pole posts (palm trunks share this reasoning): one draw per
## world cell, each instance Y-scaled to its pole height.
func _flush_prop_pole_batch(parent: Node3D, items: Array, mesh: ArrayMesh,
		mat: Material) -> void:
	if items.is_empty() or mesh == null:
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = items.size()
	var extra := 0.0
	for n in range(items.size()):
		var e: Dictionary = items[n]
		var h := float(e["height"])
		var basis := Basis(Vector3.UP, float(e["yaw"])) \
			* Basis.from_scale(Vector3(1.0, h, 1.0))
		mm.set_instance_transform(n, Transform3D(basis, e["pos"]))
		extra = maxf(extra, h * 0.5)
		var pi := int(e.get("prop", -1))
		if pi >= 0:
			if not _knock_prop_instances.has(pi):
				_knock_prop_instances[pi] = {}
			_knock_prop_instances[pi]["pole"] = [mm, n]
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON \
		if QualitySettings.prop_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.custom_aabb = _prop_batch_aabb(items, extra)
	if mmi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
		# Pole posts stand ~700 px tall: the dawn streak is ~10k px, far
		# below the tower cap but far above the tight cell bounds.
		var pole_top := 0.0
		for e in items:
			var ed: Dictionary = e
			pole_top = maxf(pole_top,
				float((ed["pos"] as Vector3).y) + float(ed["height"]) * 0.5)
		mmi.extra_cull_margin = minf(
			pole_top * SHADOW_CULL_FACTOR + 1000.0 * MAP_SCALE,
			PROP_SHADOW_MARGIN)
	parent.add_child(mmi)


func _update_prop_edge_light(color: Color, strength: float,
		dir: Vector3) -> void:
	# Props are batched per (texture, shade) across the whole island, so one
	# shared material serves every slice of that type. Push the key-light rim
	# only: local headlight/lamp lobes would glow on every prop on the map,
	# and the tower-shadow visibility probe is per-actor (a per-slice raycast
	# for ~9k palms is not affordable). Cheap: ~40 cached materials.
	for key in _prop_mats.keys():
		var m := _prop_mats[key] as StandardMaterial3D
		if m == null:
			continue
		var em := m.next_pass as ShaderMaterial
		if em == null:
			continue
		em.set_shader_parameter("key_color", color)
		em.set_shader_parameter("key_strength", strength * PROP_EDGE_OPACITY)
		em.set_shader_parameter("key_dir", dir)
	# Flattened lamp heads own a duplicated material (no lens emission) that is
	# not in _prop_mats, so push the key rim to them too.
	for key in _street_dead_mats.keys():
		var dm := _street_dead_mats[key] as StandardMaterial3D
		if dm == null:
			continue
		var dem := dm.next_pass as ShaderMaterial
		if dem == null:
			continue
		dem.set_shader_parameter("key_color", color)
		dem.set_shader_parameter("key_strength", strength * PROP_EDGE_OPACITY)
		dem.set_shader_parameter("key_dir", dir)


func _prop_flat_xform(pos: Vector3, yaw: float, g: float,
		sway_ang: float = 0.0) -> Transform3D:
	# Instance transform reproducing the old root/hold/quad node chain:
	# yaw root, slice height in the origin, quad laid flat (-90 deg X) and
	# scaled by the per-slice growth factor. Same quad, same pixels.
	var basis := Basis(Vector3.UP, yaw + sway_ang) \
		* Basis(Vector3.RIGHT, -PI * 0.5) \
		* Basis.from_scale(Vector3(g, g, 1.0))
	return Transform3D(basis, pos)


func _prop_sign_xform(pos: Vector3, yaw: float, s: float) -> Transform3D:
	# Upright sign panel (default QuadMesh orientation, normal +Z).
	var basis := Basis(Vector3.UP, yaw) * Basis.from_scale(Vector3(s, s, 1.0))
	return Transform3D(basis, pos)


func _flush_prop_group(parent: Node3D, tex: Texture2D, shade: Color,
		items: Array, sway: bool, flat: bool, edges := true) -> void:
	# One MultiMesh draw for a whole (texture, shade, cell) group of prop quads.
	if items.is_empty() or tex == null:
		return
	var qm: QuadMesh = _prop_quad(tex)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = qm
	mm.instance_count = items.size()
	var max_top := 0.0
	for n in range(items.size()):
		var e: Dictionary = items[n]
		var py: float = (e["pos"] as Vector3).y
		if flat:
			max_top = maxf(max_top, py)
			mm.set_instance_transform(n, _prop_flat_xform(
				e["pos"], float(e["yaw"]), float(e["g"])))
		else:
			# Upright sign panel: pos is the face centre, top adds half height.
			max_top = maxf(max_top,
				py + qm.size.y * float(e.get("s", 1.0)) * 0.5)
			mm.set_instance_transform(n, _prop_sign_xform(
				e["pos"], float(e["yaw"]), float(e["s"])))
		if e.has("prop"):
			# Streetlight head/arm slice or sign face: remember the exact batch
			# instance so a later knock can hide just this prop.
			var pi := int(e["prop"])
			if not _knock_prop_instances.has(pi):
				_knock_prop_instances[pi] = {}
			if not _knock_prop_instances[pi].has("instances"):
				_knock_prop_instances[pi]["instances"] = []
			(_knock_prop_instances[pi]["instances"] as Array).append([mm, n])
		if sway:
			# Static part of the instance basis, baked once: the frame
			# only left-multiplies the small sway yaw (see _animate_props).
			var sb := Basis(Vector3.UP, float(e["yaw"])) \
				* Basis(Vector3.RIGHT, -PI * 0.5) \
				* Basis.from_scale(Vector3(float(e["g"]), float(e["g"]), 1.0))
			_sway_mm.append({"mm": mm, "idx": n, "pos": e["pos"],
				"basis": sb, "phase": float(e.get("phase", 0.0))})
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = _prop_mat(tex, shade, edges)
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON \
		if QualitySettings.prop_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Tight per-cell bounds so the batch is frustum-culled (colour and shadow
	# passes). The old explicit world-spanning AABB kept every prop on the
	# island submitted forever. extra_cull_margin keeps the shadow alive when
	# only the streak reaches into view (same off-screen-caster rule as towers).
	mmi.custom_aabb = _prop_batch_aabb(items)
	if mmi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
		# Height-aware: a ground-level foliage clump throws a ~30 px streak,
		# a palm crown several thousand. Cap keeps a degenerate batch sane.
		mmi.extra_cull_margin = minf(
			max_top * SHADOW_CULL_FACTOR + 1000.0 * MAP_SCALE,
			PROP_SHADOW_MARGIN)
	parent.add_child(mmi)


## Shared unit quad per texture (prop slices all reuse the same artwork).
func _prop_quad(tex: Texture2D) -> QuadMesh:
	var key := tex.resource_path
	if _prop_quads.has(key):
		return _prop_quads[key]
	var qm := QuadMesh.new()
	qm.size = tex.get_size() / SVG_TEX_SCALE
	_prop_quads[key] = qm
	return qm


func _build_props(parent: Node3D, props: Array) -> void:
	# ~35k slice quads as individual MeshInstances cost ~35k draw calls
	# (times two with the shadow pass). Instead batch per (texture, shade,
	# world cell) into ONE MultiMesh each: identical quads, identical baked
	# transforms, same materials, same shadows, same pixels. The cell split is
	# what lets the engine frustum-cull a batch (the old single island-wide
	# MultiMesh had to claim the whole world as its AABB, so every prop was
	# submitted and shadow-cast on every frame).
	# Frond slices (pt-4/pt-5) keep their CPU wind sway via a second set of
	# MultiMeshes whose instance transforms are rewritten each frame
	# (see _animate_props). Palm trunks are the exception: their pt-1/pt-1a
	# slices are collapsed into one low-poly cylinder per palm (see
	# _trunk_entry / _flush_prop_trunks), also chunked per cell.
	# 2D movement collision still comes from prop.gd and the stop sign keeps
	# its layer-1 panel collider below.
	_sway_mm.clear()
	_sway_grid.clear()
	_sign_pending.clear()
	var static_groups := {} # key -> {tex, shade, items}
	var sway_groups := {} # key -> {tex, shade, items}
	var trunk_groups := {} # cell key -> Array of trunk entries
	var pole_groups := {} # pid|cell -> {pid, items} for streetlight / utility poles
	var arm_groups := {} # cell key -> Array of utility crossarm entries
	# prop index -> {pos, yaw, top, arm_y, g}: standing utility poles only.
	# Consumed once at the end of the pass to string the overhead wires.
	var wire_poles := {}
	for pi in range(props.size()):
		var d: Dictionary = props[pi]
		var pos: Vector2 = d["pos"]
		var pid := String(d.get("id", "palmtree"))
		var rot := deg_to_rad(float(d.get("rot", 0.0)))
		var base_y := PROP_BASE_Y
		if PANEL_SIGNS.has(pid):
			base_y = SIGN_BASE_Y
		if PANEL_SIGNS.has(pid):
			if bool(d.get("fallen", false)):
				# Already knocked flat: one static face-up panel, no upright
				# batch instances and no layer-1 panel collider.
				var sfdir: Vector2 = d.get("fall_dir", Vector2.RIGHT)
				_fallen_props[pi] = true
				var snode := _build_fallen_sign(pos, rot, pid, sfdir, false)
				if snode != null:
					parent.add_child(snode)
				continue
			_build_sign_batched(parent, pos, rot, pid, pi)
			continue
		var slices: Array = d["slices"]
		if pid == "streetlight" and bool(d.get("fallen", false)):
			# Already flattened (a car hit it earlier, or it was loaded from a
			# save): one static fallen node instead of the standing batches.
			var fdir: Vector2 = d.get("fall_dir", Vector2.RIGHT)
			_fallen_props[pi] = true
			var fnode := _build_fallen_streetlight(pos, rot, slices, fdir,
				false)
			if fnode != null:
				parent.add_child(fnode)
			continue
		if pid == "utilitypole" and bool(d.get("fallen", false)):
			var ufdir: Vector2 = d.get("fall_dir", Vector2.RIGHT)
			_fallen_props[pi] = true
			var unode := _build_fallen_utility_pole(pos, rot, slices, ufdir,
				false)
			if unode != null:
				parent.add_child(unode)
			continue
		# Round shaft stamps collapsed into one low-poly post. Streetlights use
		# sl-1 (steel cobra head on top); utility poles use up-1 (timber post
		# with a flat crossarm on top).
		var shaft_key := ""
		if pid == "streetlight":
			shaft_key = "sl-1"
		elif pid == "utilitypole":
			shaft_key = "up-1"
		var pole_top_i := -1
		var has_shaft := true
		if pid == "streetlight":
			has_shaft = slices.has("sl-1")
			# Record the sl-3 lens centre for the real-light pool only when a
			# shaft holds it: a head-only custom stack would otherwise float
			# with a live light and no pole.
			if has_shaft:
				_street_add_lamp(pos, rot, slices, pi)
		if shaft_key != "":
			# The shaft's low-poly pole runs up through the topmost flat
			# head/arm/crossarm slice, so remember where that is.
			for i in range(slices.size()):
				if String(slices[i]) != shaft_key:
					pole_top_i = i
		# Palm height multiplier (1.0 = normal, up to 2.5x tall). Only
		# palms store it; lamps / other stacks ignore it and stay 1.0.
		var hs := 1.0
		if pid == "palmtree":
			hs = clampf(float(d.get("hscale", 1.0)), 0.5, 2.5)
		var cell := _prop_cell(pos)
		var trunk_start := -1
		var pole_start := -1
		for i in range(slices.size()):
			var key := String(slices[i])
			if shaft_key != "" and key == shaft_key:
				# Shaft cross-section stamps: drawn as one low-poly pole
				# below instead of a stack of flat discs.
				if pole_start < 0:
					pole_start = i
				continue
			if pole_start >= 0:
				var pkey0 := pid + "|" + str(cell)
				if not pole_groups.has(pkey0):
					pole_groups[pkey0] = {"pid": pid, "items": []}
				var pe0 := _pole_entry_for(pid, pos, rot, base_y, pole_start,
					pole_top_i, pi)
				(pole_groups[pkey0]["items"] as Array).append(pe0)
				if pid == "utilitypole":
					_wire_pole_record(wire_poles, pi, pos, rot, pe0)
				pole_start = -1
			if key in PROP_TRUNK_SLICES:
				# Trunk runs are drawn as one cylinder below instead of a
				# stack of flat cross-section quads.
				if trunk_start < 0:
					trunk_start = i
				continue
			if trunk_start >= 0:
				var te := _trunk_entry(pos, rot, base_y, hs,
					trunk_start, i - 1)
				if not trunk_groups.has(cell):
					trunk_groups[cell] = []
				(trunk_groups[cell] as Array).append(te)
				trunk_start = -1
			if not PALM_TEX.has(key):
				push_warning("Prop slice missing texture: " + key)
				continue
			if pid == "streetlight" and not has_shaft and key == "sl-3":
				continue # head with no shaft would float: skip it entirely.
			var tex: Texture2D = PALM_TEX[key]
			# Scratch brightness ramp: base slice starts at -20 and each
			# slice adds +12 clamped at 0. Palm trunks are cylinders now, so
			# only the bottom of the lamp / streetlight stacks uses it.
			var shade := Color.WHITE
			if i == 0:
				shade = Color(0.8, 0.8, 0.8)
			elif i == 1:
				shade = Color(0.92, 0.92, 0.92)
			if key.begins_with("st-"):
				shade = shade * LAMP_TINT
			# sl-* streetlight / up-* utility art is pre-balanced and renders
			# untinted.
			var g := PROP_BASE_SCALE + float(i) * PROP_GROW
			var origin := Vector3(pos.x,
				base_y + float(i) * PROP_SLICE_H * hs, pos.y)
			if pid == "utilitypole" and key == "up-2":
				# Not a flat quad: the up-2 stamp selects the real low-poly
				# beam/insulator/can assembly (see _utility_crossarm_mesh).
				if not arm_groups.has(cell):
					arm_groups[cell] = []
				(arm_groups[cell] as Array).append({"pos": origin,
					"yaw": rot, "g": g, "prop": pi})
				# The wires land on this bar's insulator tops.
				if wire_poles.has(pi):
					wire_poles[pi]["arm_y"] = origin.y
					wire_poles[pi]["g"] = g
				continue
			var entry := {"pos": origin, "yaw": rot, "g": g,
				"phase": float(i) * 2.1}
			if pid == "streetlight" or pid == "utilitypole":
				# Lets a knock hide exactly this prop's batched instances.
				entry["prop"] = pi
			var gkey := tex.resource_path + "|" + shade.to_html() + "|" + str(cell)
			if key in PROP_SWAY_SLICES:
				if not sway_groups.has(gkey):
					sway_groups[gkey] = {"tex": tex, "shade": shade,
						"items": []}
				(sway_groups[gkey]["items"] as Array).append(entry)
			else:
				if not static_groups.has(gkey):
					static_groups[gkey] = {"tex": tex, "shade": shade,
						"items": []}
				(static_groups[gkey]["items"] as Array).append(entry)
		if trunk_start >= 0:
			var te2 := _trunk_entry(pos, rot, base_y, hs,
				trunk_start, slices.size() - 1)
			if not trunk_groups.has(cell):
				trunk_groups[cell] = []
			(trunk_groups[cell] as Array).append(te2)
		if pole_start >= 0:
			var pkey1 := pid + "|" + str(cell)
			if not pole_groups.has(pkey1):
				pole_groups[pkey1] = {"pid": pid, "items": []}
			var pe1 := _pole_entry_for(pid, pos, rot, base_y, pole_start,
				pole_top_i, pi)
			(pole_groups[pkey1]["items"] as Array).append(pe1)
			if pid == "utilitypole":
				_wire_pole_record(wire_poles, pi, pos, rot, pe1)
	for gkey in static_groups.keys():
		var gr: Dictionary = static_groups[gkey]
		_flush_prop_group(parent, gr["tex"], gr["shade"],
			gr["items"], false, true)
	for gkey in sway_groups.keys():
		var gr2: Dictionary = sway_groups[gkey]
		_flush_prop_group(parent, gr2["tex"], gr2["shade"],
			gr2["items"], true, true)
	for ckey in trunk_groups.keys():
		_flush_prop_trunks(parent, trunk_groups[ckey])
	for pkey in pole_groups.keys():
		var pg: Dictionary = pole_groups[pkey]
		if String(pg["pid"]) == "utilitypole":
			_flush_prop_utility_poles(parent, pg["items"])
		else:
			_flush_prop_street_poles(parent, pg["items"])
	for ckey in arm_groups.keys():
		_flush_prop_utility_arms(parent, arm_groups[ckey])
	_build_utility_wires(parent, wire_poles)
	# Stop-sign faces collected above, grouped by face texture and cell
	# (front/back sample different svgs) into upright MultiMeshes.
	var sign_groups := {} # tex path + cell -> {tex, items}
	for e in _sign_pending:
		var ed: Dictionary = e
		var sp: Vector3 = ed["pos"]
		var skey := (ed["tex"] as Texture2D).resource_path + "|" \
			+ str(_prop_cell(Vector2(sp.x, sp.z)))
		if not sign_groups.has(skey):
			sign_groups[skey] = {"tex": ed["tex"], "items": []}
		(sign_groups[skey]["items"] as Array).append(ed)
	_sign_pending.clear()
	for skey in sign_groups.keys():
		var gr3: Dictionary = sign_groups[skey]
		# Upright sign panels stay rimless: the rim's light projection assumes
		# a ground-facing sprite (a high sun would rim their bottom edge).
		_flush_prop_group(parent, gr3["tex"], Color.WHITE,
			gr3["items"], false, false, false)
	_collect_street_lens_materials()
	_build_sway_index()
	_build_foliage(parent, props)


## Decorative understory scattered on grass. Anchoring the clumps to existing
## palms and roadside furniture keeps them on the same authored verges the
## generator already groomed, instead of blanketing the whole island (which
## would need a full-map point rejection pass at load and hide the open lawns
## the parks are designed around). Every candidate is checked against the road
## corridor (including the raised sidewalk), building footprints and floor
## slabs, so nothing sprouts through concrete, asphalt or a tower. Positions
## are hashed from the anchor, so the same city always grows the same foliage.
func _build_foliage(parent: Node3D, props: Array) -> void:
	if _city == null or props.is_empty():
		return
	var t0 := Time.get_ticks_msec()
	var cand := 0
	var kept := 0
	var road_polys: Array = []
	if _city.has_method("get_road_polylines"):
		road_polys = _city.get_road_polylines(60.0)
	var road_bounds: Array = []
	var road_reach := PackedFloat32Array()
	road_reach.resize(road_polys.size())
	for i in range(road_polys.size()):
		var rd: Dictionary = road_polys[i]
		var pts: PackedVector2Array = rd["pts"]
		var bounds := Rect2()
		if not pts.is_empty():
			bounds = Rect2(pts[0], Vector2.ZERO)
			for v in pts:
				bounds = bounds.expand(v)
		road_bounds.append(bounds)
		# Keep the clump outside the asphalt AND the raised sidewalk, then
		# leave a little soil/grass margin at the curb.
		var reach := float(rd["width"]) * 0.5 + ROAD_SHOULDER + 60.0 * MAP_SCALE
		if String(rd.get("sidewalk", "none")) != "none":
			reach = maxf(reach, float(rd["width"]) * 0.5 + absf(SIDEWALK_GAP) \
				+ float(rd.get("sidewalk_w", 0.0)) * SIDEWALK_WIDEN \
				+ 45.0 * MAP_SCALE)
		road_reach[i] = reach
	var building_grid := _foliage_building_grid()
	var floor_grid := _foliage_floor_grid()
	var surface_grid := _foliage_surface_grid()
	var groups := {} # texture path + cell -> {tex, items}
	for pi in range(props.size()):
		var prop: Dictionary = props[pi]
		var pid := String(prop.get("id", ""))
		var is_palm := pid == "palmtree"
		if not is_palm and pid != "streetlight" \
				and pid != "utilitypole" and pid != "avenuelamp":
			continue
		var anchor: Vector2 = prop["pos"]
		var rng := RandomNumberGenerator.new()
		rng.seed = int(hash(anchor))
		var count := 5 + (int(hash(anchor + Vector2(17.0, 29.0))) & 2)
		if not is_palm:
			count = 2 + (int(hash(anchor + Vector2(11.0, 7.0))) & 1)
		# Extreme: fuller understory like the reference verge (more clumps,
		# same rejection rules so nothing sprouts on concrete/asphalt).
		if QualitySettings.is_extreme():
			if is_palm:
				count = 9 + (int(hash(anchor + Vector2(17.0, 29.0))) & 6)
			else:
				count = 4 + (int(hash(anchor + Vector2(11.0, 7.0))) & 3)
		for _k in range(count):
			var ang := rng.randf_range(0.0, TAU)
			var rad := rng.randf_range(FOLIAGE_RADIUS_MIN, FOLIAGE_RADIUS_MAX)
			if not is_palm:
				rad = rng.randf_range(FOLIAGE_LAMP_RADIUS_MIN,
					FOLIAGE_LAMP_RADIUS_MAX)
			var p := anchor + Vector2(cos(ang), sin(ang)) * rad
			cand += 1
			if not _foliage_grass_ok(p, road_polys, road_bounds, road_reach,
					building_grid, floor_grid, surface_grid):
				continue
			kept += 1
			var kind: String = FOLIAGE_KINDS[
				rng.randi_range(0, FOLIAGE_KINDS.size() - 1)]
			var tex: Texture2D = FOLIAGE_TEX[kind]
			var g := rng.randf_range(FOLIAGE_SCALE_MIN, FOLIAGE_SCALE_MAX)
			var yaw := rng.randf_range(0.0, TAU)
			var gkey := tex.resource_path + "|" + str(_prop_cell(p))
			if not groups.has(gkey):
				groups[gkey] = {"tex": tex, "items": []}
			(groups[gkey]["items"] as Array).append({"pos":
				Vector3(p.x, FOLIAGE_Y, p.y), "yaw": yaw, "g": g})
	for gkey in groups.keys():
		var gr: Dictionary = groups[gkey]
		_flush_prop_group(parent, gr["tex"], Color.WHITE, gr["items"],
			false, true)
	print("PROF-IN foliage: %d ms (%d cand, %d kept, %d groups)" % [
		Time.get_ticks_msec() - t0, cand, kept, groups.size()])


## World-cell index over building footprints for the foliage rejection test.
## The shipped map has ~1.5k buildings; a linear point-in-polygon scan for
## every candidate clump would dominate the foliage pass.
func _foliage_building_grid() -> Dictionary:
	var grid := {}
	if _city == null or not _city.has_method("get_buildings"):
		return grid
	var buildings: Array = _city.get_buildings()
	for i in range(buildings.size()):
		var poly: PackedVector2Array = _city.building_poly_world(buildings[i])
		if poly.size() < 3:
			continue
		var bounds := Rect2(poly[0], Vector2.ZERO)
		for v in poly:
			bounds = bounds.expand(v)
		var x0 := int(floor(bounds.position.x / FOLIAGE_BUILD_CELL))
		var x1 := int(floor(bounds.end.x / FOLIAGE_BUILD_CELL))
		var y0 := int(floor(bounds.position.y / FOLIAGE_BUILD_CELL))
		var y1 := int(floor(bounds.end.y / FOLIAGE_BUILD_CELL))
		for gx in range(x0, x1 + 1):
			for gy in range(y0, y1 + 1):
				var key := Vector2i(gx, gy)
				if not grid.has(key):
					grid[key] = []
				(grid[key] as Array).append({"rect": bounds, "poly": poly})
	return grid


## World-cell index over floor slabs. A candidate only needs to know whether
## it is standing on any slab, so store the exact test data (rect + radius or
## polygon) in the grid; a bare AABB test would keep shrubs out of whole park
## lawns, because a diagonal path ribbon's bounds cover far more than the path.
func _foliage_floor_grid() -> Dictionary:
	var grid := {}
	if _city == null or not _city.has_method("get_floors"):
		return grid
	var floors: Array = _city.get_floors()
	for i in range(floors.size()):
		var d: Dictionary = floors[i]
		var bounds := Rect2()
		var entry := {}
		if d.has("points") and (d["points"] as Array).size() >= 3:
			var poly := PackedVector2Array(d["points"] as Array)
			bounds = Rect2(poly[0], Vector2.ZERO)
			for v in poly:
				bounds = bounds.expand(v)
			entry = {"rect": bounds, "poly": poly}
		else:
			var size: Vector2 = d.get("size", CityLayout.FLOOR_DEFAULT_SIZE)
			var pos: Vector2 = d.get("pos", Vector2.ZERO)
			var radius := clampf(float(d.get("radius", 0.0)), 0.0,
				minf(size.x, size.y) * 0.5)
			bounds = Rect2(pos - size * 0.5, size)
			entry = {"rect": bounds, "pos": pos, "size": size,
				"radius": radius}
		var x0 := int(floor(bounds.position.x / FOLIAGE_BUILD_CELL))
		var x1 := int(floor(bounds.end.x / FOLIAGE_BUILD_CELL))
		var y0 := int(floor(bounds.position.y / FOLIAGE_BUILD_CELL))
		var y1 := int(floor(bounds.end.y / FOLIAGE_BUILD_CELL))
		for gx in range(x0, x1 + 1):
			for gy in range(y0, y1 + 1):
				var key := Vector2i(gx, gy)
				if not grid.has(key):
					grid[key] = []
				(grid[key] as Array).append(entry)
	return grid


## Rounded-rectangle containment (matches the visible floor pour).
## World-cell index over pavement and island polygons. The exact polygon test
## stays in _foliage_grass_ok: a diagonal lot's AABB covers most of the lawn
## around it, so an AABB-only rejection would sterilize the surrounding grass.
func _foliage_surface_grid() -> Dictionary:
	var grid := {}
	if _city == null:
		return grid
	var list: Array = []
	if _city.has_method("get_pavements"):
		list.append_array(_city.get_pavements())
	if _city.has_method("get_islands"):
		list.append_array(_city.get_islands())
	for d in list:
		var poly := CityLayout.surface_poly(d as Dictionary)
		if poly.size() < 3:
			continue
		var bounds := CityLayout.surface_bounds(poly)
		var x0 := int(floor(bounds.position.x / FOLIAGE_BUILD_CELL))
		var x1 := int(floor(bounds.end.x / FOLIAGE_BUILD_CELL))
		var y0 := int(floor(bounds.position.y / FOLIAGE_BUILD_CELL))
		var y1 := int(floor(bounds.end.y / FOLIAGE_BUILD_CELL))
		for gx in range(x0, x1 + 1):
			for gy in range(y0, y1 + 1):
				var key := Vector2i(gx, gy)
				if not grid.has(key):
					grid[key] = []
				(grid[key] as Array).append({"rect": bounds, "poly": poly})
	return grid


func _foliage_in_rounded_rect(p: Vector2, center: Vector2, size: Vector2,
		radius: float) -> bool:
	var h := size * 0.5
	var dx := absf(p.x - center.x)
	var dy := absf(p.y - center.y)
	if dx > h.x or dy > h.y:
		return false
	if radius <= 0.0:
		return true
	if dx <= h.x - radius or dy <= h.y - radius:
		return true
	var cx := h.x - radius
	var cy := h.y - radius
	return Vector2(dx - cx, dy - cy).length() <= radius


## True when p is grass: on the island, clear of every road/sidewalk corridor,
## outside every building footprint and not on a floor slab.
func _foliage_grass_ok(p: Vector2, road_polys: Array, road_bounds: Array,
		road_reach: PackedFloat32Array, building_grid: Dictionary,
		floor_grid: Dictionary, surface_grid: Dictionary = {}) -> bool:
	if not CityLayout.is_on_island(p):
		return false
	for i in range(road_polys.size()):
		if not (road_bounds[i] as Rect2).grow(road_reach[i]).has_point(p):
			continue
		var rd: Dictionary = road_polys[i]
		if _city.dist_to_polyline(p, rd["pts"] as PackedVector2Array) \
				<= road_reach[i]:
			return false
	var bkey := Vector2i(int(floor(p.x / FOLIAGE_BUILD_CELL)),
		int(floor(p.y / FOLIAGE_BUILD_CELL)))
	if building_grid.has(bkey):
		for e in (building_grid[bkey] as Array):
			var ed: Dictionary = e
			if not (ed["rect"] as Rect2).grow(20.0 * MAP_SCALE).has_point(p):
				continue
			if Geometry2D.is_point_in_polygon(p,
					ed["poly"] as PackedVector2Array):
				return false
	if floor_grid.has(bkey):
		for e in (floor_grid[bkey] as Array):
			var fd: Dictionary = e
			if not (fd["rect"] as Rect2).has_point(p):
				continue
			if fd.has("poly"):
				if Geometry2D.is_point_in_polygon(p,
						fd["poly"] as PackedVector2Array):
					return false
			elif _foliage_in_rounded_rect(p, fd["pos"] as Vector2,
					fd["size"] as Vector2, float(fd["radius"])):
				return false
	if surface_grid.has(bkey):
		for e in (surface_grid[bkey] as Array):
			var sd: Dictionary = e
			if not (sd["rect"] as Rect2).has_point(p):
				continue
			if Geometry2D.is_point_in_polygon(p,
					sd["poly"] as PackedVector2Array):
				return false
	return true


## World cell key used to split prop batches so each one gets a tight,
## frustum-cullable AABB (see PROP_CELL).
func _prop_cell(pos: Vector2) -> Vector2i:
	var edge := maxf(QualitySettings.prop_cell, 1024.0)
	return Vector2i(int(floor(pos.x / edge)), int(floor(pos.y / edge)))


## AABB covering a prop batch's instance positions plus the largest quad/slice
## extent. Margins are generous on purpose: a wrongly tight box pops a whole
## batch out at a screen edge, while an extra 700 px only costs a little
## over-submission at cell borders.
func _prop_batch_aabb(items: Array, y_extra := 0.0) -> AABB:
	var lo := Vector3(INF, INF, INF)
	var hi := Vector3(-INF, -INF, -INF)
	for e in items:
		var p: Vector3 = (e as Dictionary)["pos"]
		lo = lo.min(p)
		hi = hi.max(p)
	if lo.x == INF:
		return AABB()
	var m := PROP_AABB_MARGIN
	var pad := Vector3(m, PROP_AABB_MARGIN + y_extra, m)
	return AABB(lo - pad, (hi - lo) + pad * 2.0)


## Bucket the sway entries by world position so a frame only visits the fronds
## near the view instead of all ~9k island-wide (see _animate_props). Arrays
## are reference types, so appending to the fetched bucket mutates the stored
## one.
func _build_sway_index() -> void:
	_sway_grid.clear()
	for i in range(_sway_mm.size()):
		var sp: Vector3 = _sway_mm[i]["pos"]
		var key := Vector2i(int(floor(sp.x / SWAY_BUCKET)),
			int(floor(sp.z / SWAY_BUCKET)))
		if not _sway_grid.has(key):
			_sway_grid[key] = []
		(_sway_grid[key] as Array).append(i)


# ------------------------------------------------------------ streetlight glow

## Streetlight pool ceiling: the quality preset's omni budget. Every lamp
## inside the render distance is lit long before this matters; it only caps
## pathological zoom-out (the map editor can put hundreds of lamps in view) and
## keeps the Compatibility renderer's per-object light list bounded.
func _street_budget() -> int:
	return maxi(QualitySettings.street_lights, 0)


func _ensure_street_light_pool() -> void:
	# One persistent pool of real OmniLights, created once and re-seated onto
	# the in-range lamp heads each selection pass. Keeping the nodes alive
	# avoids churn on every map-editor placement, and the fixed size keeps the
	# forward renderer's light count flat regardless of how many lamps the map
	# holds. Grows (never shrinks) when a runtime preset change raises the
	# ceiling; the surplus nodes stay invisible.
	if _street_pool_root == null or not is_instance_valid(_street_pool_root):
		_street_pool_root = Node3D.new()
		_street_pool_root.name = "StreetLights"
		add_child(_street_pool_root)
		_street_pool.clear()
	while _street_pool.size() < _street_budget():
		var light := OmniLight3D.new()
		light.name = "StreetLamp%d" % _street_pool.size()
		light.light_color = STREET_LIGHT_COLOR
		light.light_energy = 0.0
		light.omni_range = STREET_LIGHT_RANGE
		light.omni_attenuation = STREET_LIGHT_ATTENUATION
		light.shadow_enabled = false
		light.visible = false
		# Also rim-light nearby sprites: the pool lights are the warm local
		# contribution at night, alongside car headlights (see actor_3d.gd).
		light.add_to_group(ActorMirror3D.RIM_LIGHT_GROUP)
		light.set_meta("rim_ref_energy", STREET_LIGHT_ENERGY)
		_street_pool_root.add_child(light)
		_street_pool.append({"light": light, "lamp": -1, "level": 0.0})


func _refresh_rim_lights() -> void:
	# One group walk per frame instead of every ActorMirror3D twin scanning the
	# tree: hand the twins only the local lights that are currently emitting.
	# Cars add their spotlight rigs to the group (car.gd); the streetlight pool
	# above does too. Filtering here keeps the per-actor loop tiny by day.
	var list: Array = []
	var tree := get_tree()
	if tree == null:
		ActorMirror3D.set_rim_lights(list)
		return
	for n in tree.get_nodes_in_group(ActorMirror3D.RIM_LIGHT_GROUP):
		var light := n as Light3D
		if light == null or not is_instance_valid(light):
			continue
		if light.light_energy <= 0.001 or not light.is_visible_in_tree():
			continue
		list.append(light)
	ActorMirror3D.set_rim_lights(list)


func _on_prop_knocked(prop_idx: int, fall_dir: Vector2) -> void:
	# Emitted from a car's physics contact; defer the node swap so no scene
	# tree/physics query is mutated mid-flush.
	call_deferred("_knock_prop_3d", prop_idx, fall_dir)


func _knock_prop_3d(prop_idx: int, fall_dir: Vector2) -> void:
	if not _built or _fallen_props.has(prop_idx):
		return
	var city := get_parent().get_node_or_null("City")
	if city == null or not city.has_method("get_props"):
		return
	var props: Array = city.call("get_props")
	if prop_idx < 0 or prop_idx >= props.size():
		return
	var d: Dictionary = props[prop_idx]
	if not bool(d.get("fallen", false)):
		return # stale index after an edit / rebuild
	var pid := String(d.get("id", ""))
	_fallen_props[prop_idx] = true
	_hide_knock_instances(prop_idx)
	var node: Node3D = null
	if pid == "streetlight":
		node = _build_fallen_streetlight(d["pos"],
			deg_to_rad(float(d.get("rot", 0.0))), d["slices"], fall_dir, true)
		# Drop the lamp from the active glow selection immediately so its pool
		# fades out with the rest of the 4 Hz re-seat pass.
		_street_select_t = 0.0
		var player := get_parent().get_node_or_null("Player") as Node2D
		if player != null:
			_refresh_street_selection(player.global_position)
	elif pid == "utilitypole":
		node = _build_fallen_utility_pole(d["pos"],
			deg_to_rad(float(d.get("rot", 0.0))), d["slices"], fall_dir, true)
	elif PANEL_SIGNS.has(pid):
		var body: Node = _sign_bodies.get(prop_idx, null)
		if body != null and is_instance_valid(body):
			body.queue_free()
		_sign_bodies.erase(prop_idx)
		node = _build_fallen_sign(d["pos"],
			deg_to_rad(float(d.get("rot", 0.0))), pid, fall_dir, true)
	if node != null:
		var holder := get_node_or_null("Props")
		if holder == null:
			holder = self
		holder.add_child(node)


## Hide the batched standing instances of one knocked prop (a zero-scale
## transform is cheaper and safer than rebuilding every prop batch).
func _hide_knock_instances(prop_idx: int) -> void:
	var rec: Dictionary = _knock_prop_instances.get(prop_idx, {})
	if rec.has("pole"):
		var pole: Array = rec["pole"]
		_hide_mm_instance(pole[0] as MultiMesh, int(pole[1]))
	var instances: Array = rec.get("instances", [])
	for s in instances:
		var pair: Array = s
		_hide_mm_instance(pair[0] as MultiMesh, int(pair[1]))
	# A flattened pole must not keep stringing live conductors: hide every
	# span whose endpoint is this prop.
	var spans: Array = _wires_by_prop.get(prop_idx, [])
	for s in spans:
		var node := s as MeshInstance3D
		if node != null and is_instance_valid(node):
			node.visible = false


func _hide_mm_instance(mm: MultiMesh, idx: int) -> void:
	if mm == null or idx < 0 or idx >= mm.instance_count:
		return
	mm.set_instance_transform(idx, Transform3D(
		Basis.from_scale(Vector3.ZERO), Vector3(0.0, -100000.0, 0.0)))


## One-off fallen streetlight: the pole (shared low-poly shaft) topples around
## its base while the flat cobra head drops to the ground at the tip. Built at
## load time in the final pose and at runtime with a short tween. Returns null
## for a stack with no sl-1 shaft and no recognisable head.
func _build_fallen_streetlight(pos: Vector2, yaw: float, slices: Array,
		fall_dir: Vector2, animate: bool) -> Node3D:
	return _build_fallen_pole(pos, yaw, slices, fall_dir, animate, {
		"name": "FallenStreetlight",
		"shaft": "sl-1",
		"base_bottom": STREET_BASE_BOTTOM,
		"top_lap": STREET_POLE_TOP_LAP,
		"pole_mesh": _street_pole_mesh(),
		"pole_mat": _street_pole_material(),
		"head_mat": Callable(self, "_street_dead_head_material"),
		"head_inset": STREET_LIGHT_ARM_SVG,
		"head_aim_fall": true,
		"fallen_head_y": STREET_FALLEN_HEAD_Y,
		"fallen_pole_y": STREET_FALLEN_POLE_Y,
		"fall_time": STREET_FALL_TIME,
	})


## One-off fallen utility pole: the timber post topples flat and the crossarm
## (already a flat quad) drops face-up at the tip. The bar's local +X stays
## square to the fall line because toppling turns around an axis parallel to it.
func _build_fallen_utility_pole(pos: Vector2, yaw: float, slices: Array,
		fall_dir: Vector2, animate: bool) -> Node3D:
	return _build_fallen_pole(pos, yaw, slices, fall_dir, animate, {
		"name": "FallenUtilityPole",
		"shaft": UTILITY_SHAFT_KEY,
		"base_bottom": UTILITY_BASE_BOTTOM,
		"top_lap": UTILITY_POLE_TOP_LAP,
		"pole_mesh": _utility_pole_mesh(),
		"pole_mat": _utility_pole_material(),
		"head_mat": Callable(self, "_fallen_prop_material"),
		"arm_mesh": _utility_fallen_arm_mesh(),
		"head_inset": 0.0,
		"head_aim_fall": false,
		"fallen_head_y": UTILITY_FALLEN_HEAD_Y,
		"fallen_pole_y": UTILITY_FALLEN_POLE_Y,
		"fall_time": UTILITY_FALL_TIME,
	})


func _fallen_prop_material(tex: Texture2D) -> Material:
	# A fallen crossarm keeps the ordinary lit prop material (no lens emission
	# to strip, unlike the dead streetlight head).
	return _prop_mat(tex, Color.WHITE, true)


func _build_fallen_pole(pos: Vector2, yaw: float, slices: Array,
		fall_dir: Vector2, animate: bool, cfg: Dictionary) -> Node3D:
	var shaft_key := String(cfg["shaft"])
	var base_bottom := float(cfg["base_bottom"])
	var top_lap := float(cfg["top_lap"])
	var head_inset := float(cfg["head_inset"])
	var head_aim_fall := bool(cfg["head_aim_fall"])
	var fallen_head_y := float(cfg["fallen_head_y"])
	var fallen_pole_y := float(cfg["fallen_pole_y"])
	# Poles stand on sidewalk, grass or asphalt: rest the lying shaft on the
	# same surface the sign query resolves instead of a fixed sidewalk height,
	# or grass/asphalt knockdowns float with a detached shadow.
	var surf_y := _panel_sign_rest_y(pos) - SIGN_FALLEN_LIFT
	fallen_pole_y = surf_y + (fallen_pole_y - SIDE_TOP)
	fallen_head_y = surf_y + (fallen_head_y - SIDE_TOP)
	var fall_time := float(cfg["fall_time"])
	var head_mat: Callable = cfg["head_mat"]
	var arm_mesh: ArrayMesh = cfg.get("arm_mesh", null)
	var fall := fall_dir
	if fall.length_squared() < 0.001:
		fall = Vector2.RIGHT
	else:
		fall = fall.normalized()
	var shaft_start := -1
	var top_i := -1
	for i in range(slices.size()):
		if String(slices[i]) == shaft_key:
			if shaft_start < 0:
				shaft_start = i
		else:
			top_i = i
	if shaft_start < 0 and top_i < 0:
		return null
	var root := Node3D.new()
	root.name = String(cfg["name"])
	root.position = Vector3(pos.x, base_bottom, pos.y)
	var pivot := Node3D.new()
	root.add_child(pivot)
	var height := 0.0
	var has_pole := shaft_start >= 0
	if has_pole:
		var last := maxi(top_i, shaft_start)
		var top := PROP_BASE_Y + float(last) * PROP_SLICE_H + top_lap
		height = top - base_bottom
		var pole := MeshInstance3D.new()
		pole.mesh = cfg["pole_mesh"] as ArrayMesh
		pole.material_override = cfg["pole_mat"] as Material
		# Standing pose inside the pivot; the pivot rotates it flat.
		pole.transform = Transform3D(
			Basis(Vector3.UP, yaw)
				* Basis.from_scale(Vector3(1.0, height, 1.0)),
			Vector3(0.0, height * 0.5, 0.0))
		pole.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON \
			if QualitySettings.prop_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if pole.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			pole.extra_cull_margin = STREET_SHADOW_MARGIN
		pivot.add_child(pole)
	var heads: Array = []
	for i in range(slices.size()):
		var key := String(slices[i])
		if key == shaft_key or not PALM_TEX.has(key):
			continue
		var tex: Texture2D = PALM_TEX[key]
		var g := PROP_BASE_SCALE + float(i) * PROP_GROW
		var stand_y := PROP_BASE_Y + float(i) * PROP_SLICE_H - base_bottom
		var head := Node3D.new()
		head.position = Vector3(0.0, stand_y, 0.0)
		head.rotation.y = yaw
		var head_mesh := MeshInstance3D.new()
		if arm_mesh != null:
			# Utility crossbar: real geometry stays horizontal and drops to the
			# ground; the small lift puts the plank's underside on the slab.
			head_mesh.mesh = arm_mesh
			head_mesh.material_override = _utility_arm_material()
			head_mesh.scale = Vector3(g, g, g)
			head_mesh.position.y = UTILITY_ARM_H * 0.5 * g
		else:
			head_mesh.mesh = _prop_quad(tex)
			head_mesh.material_override = head_mat.call(tex) as Material
			head_mesh.rotation.x = -PI * 0.5
			head_mesh.scale = Vector3(g, g, 1.0)
		head_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON \
			if QualitySettings.prop_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if head_mesh.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			head_mesh.extra_cull_margin = STREET_SHADOW_MARGIN
		head.add_child(head_mesh)
		root.add_child(head)
		# Streetlight art hangs its head inset from the pole centre, so seat
		# the quad where the head tip lands on the fallen pole tip. A utility
		# crossarm is centred, so it simply drops at the tip.
		var dist := maxf(height - head_inset * g, 0.0)
		var end_pos := Vector3(fall.x * dist,
			fallen_head_y - base_bottom, fall.y * dist)
		# Local +X -> (cos yaw, -sin yaw). The streetlight art head points
		# along local -X, so aim that down the fall line; the utility crossarm
		# keeps its original yaw (its long axis stays square to the fall line).
		var end_yaw := atan2(fall.y, -fall.x) if head_aim_fall else yaw
		heads.append({"node": head, "from": head.position,
			"to": end_pos, "yaw0": yaw, "yaw1": end_yaw})
	var axis := Vector3.UP.cross(Vector3(fall.x, 0.0, fall.y))
	if axis.length_squared() < 0.000001:
		axis = Vector3.RIGHT
	axis = axis.normalized()
	var y0 := 0.0 # standing pivot sits at the prop root
	var y1 := fallen_pole_y
	if not animate:
		pivot.basis = Basis(axis, PI * 0.5)
		pivot.position.y = y1
		for item in heads:
			var hn := item["node"] as Node3D
			hn.position = item["to"]
			hn.rotation.y = float(item["yaw1"])
		return root
	var step := func(t: float) -> void:
		pivot.basis = Basis(axis, PI * 0.5 * t)
		pivot.position.y = lerpf(y0, y1, t)
		for item in heads:
			var hn := item["node"] as Node3D
			hn.position = (item["from"] as Vector3).lerp(
				item["to"] as Vector3, t)
			hn.rotation.y = lerp_angle(float(item["yaw0"]),
				float(item["yaw1"]), t)
	var tw := create_tween()
	tw.set_trans(Tween.TRANS_QUAD)
	tw.set_ease(Tween.EASE_IN)
	tw.tween_method(step, 0.0, 1.0, fall_time)
	return root


## Fallen lamp head uses the same cobra-head art but no night lens emission
## (a dead lamp should not still glow). Duplicated from the shared prop
## material so the living sl-3 batch keeps its emission.
func _street_dead_head_material(tex: Texture2D) -> StandardMaterial3D:
	var key := tex.resource_path
	if _street_dead_mats.has(key):
		return _street_dead_mats[key] as StandardMaterial3D
	var src := _prop_mat(tex, Color.WHITE, true)
	var m: StandardMaterial3D = src.duplicate()
	m.emission_enabled = false
	_street_dead_mats[key] = m
	return m


## Fallen panel sign: the type's face art laid flat with its pole base still at
## the prop position. The car's travel direction picks which way it topples:
## hit from behind (velocity along the face normal) falls forward and shows the
## back panel; hit from the front falls backward and shows the face.
func _build_fallen_sign(pos: Vector2, yaw: float, pid: String,
		fall_dir: Vector2, animate: bool) -> Node3D:
	var texs: Dictionary = PANEL_SIGNS.get(pid, STOP_TEX)
	var tkeys: Array = texs.keys()
	var front_key := String(tkeys[0])
	var back_key := String(tkeys[1]) if tkeys.size() > 1 else front_key
	if not texs.has(front_key) or not texs.has(back_key):
		return null
	var face_dir := Vector2(sin(yaw), cos(yaw))
	var from_behind := fall_dir.dot(face_dir) > 0.0
	var tex: Texture2D = texs[back_key] if from_behind else texs[front_key]
	var size := tex.get_size() / SVG_TEX_SCALE * STOP_SCALE
	var rest_y := _panel_sign_rest_y(pos)
	var root := Node3D.new()
	root.name = "FallenSign"
	root.position = Vector3(pos.x, rest_y, pos.y)
	var pivot := Node3D.new()
	root.add_child(pivot)
	var yaw_node := Node3D.new()
	yaw_node.rotation.y = yaw
	pivot.add_child(yaw_node)
	var quad := MeshInstance3D.new()
	quad.mesh = _prop_quad(tex)
	quad.material_override = _prop_mat(tex, Color.WHITE, false)
	# Start the quad where the standing sign is (its base sits on SIGN_BASE_Y
	# even when the visible slab is higher); the pivot rotates it onto the real
	# surface instead of sweeping it through the sidewalk.
	quad.position = Vector3(0.0,
		size.y * 0.5 - (rest_y - SIGN_BASE_Y), 0.0)
	quad.scale = Vector3(STOP_SCALE, STOP_SCALE, 1.0)
	quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON \
		if QualitySettings.prop_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if quad.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
		quad.extra_cull_margin = STREET_SHADOW_MARGIN
	yaw_node.add_child(quad)
	# Topple around the panel's own base line (local X). This always ends with
	# the panel horizontal; the stored fall direction only chooses front/back.
	var axis := (Basis(Vector3.UP, yaw) * Vector3.RIGHT).normalized()
	var angle := PI * 0.5 if from_behind else -PI * 0.5
	if not animate:
		pivot.basis = Basis(axis, angle)
		return root
	var step := func(t: float) -> void:
		pivot.basis = Basis(axis, angle * t)
	var tw := create_tween()
	tw.set_trans(Tween.TRANS_QUAD)
	tw.set_ease(Tween.EASE_IN)
	tw.tween_method(step, 0.0, 1.0, SIGN_FALL_TIME)
	return root


## Resting Y for a fallen panel. Generated MUTCD signs sit 150 px outside the
## asphalt edge, which puts them on the raised sidewalk; editor-placed signs can
## be on grass. Reuse the shared road frame (same cpath/sidewalk_w the sidewalk
## builder reads) and the per-road sublevel so the flat panel lands exactly on
## the visible slab instead of inside it.
func _panel_sign_rest_y(pos: Vector2) -> float:
	var city := get_parent().get_node_or_null("City")
	if city == null or not city.has_method("get_road_frame"):
		return SIDE_TOP + SIGN_FALLEN_LIFT
	var frame: Dictionary = city.call("get_road_frame")
	var polys: Array = frame.get("polys", [])
	var best_d := INF
	var best_i := -1
	var best_half := 0.0
	var best_sw := 0.0
	for i in range(polys.size()):
		var pd: Dictionary = polys[i]
		var pts: PackedVector2Array = pd.get("cpath", pd["pts"])
		if pts.size() < 2:
			pts = pd["pts"]
		if pts.size() < 2:
			continue
		var b := Rect2(pts[0], Vector2.ZERO)
		for q in pts:
			b = b.expand(q)
		if not b.grow(3000.0 * MAP_SCALE).has_point(pos):
			continue
		for k in range(pts.size() - 1):
			var cp := Geometry2D.get_closest_point_to_segment(
				pos, pts[k], pts[k + 1])
			var d := pos.distance_to(cp)
			if d < best_d:
				best_d = d
				best_i = i
				best_half = float(pd["width"]) * 0.5 + ROAD_SHOULDER
				best_sw = 0.0
				if String(pd.get("sidewalk", "both")) != "none":
					best_sw = float(pd.get("sidewalk_w", 630.0)) \
						* SIDEWALK_WIDEN
	if best_i < 0:
		return GRASS_TOP + SIGN_FALLEN_LIFT
	var best_pd: Dictionary = polys[best_i]
	if best_d <= best_half:
		return _road_y(best_i, polys.size(),
			int(best_pd.get("layer", 0))) + SIGN_FALLEN_LIFT
	if best_sw > 0.0 \
			and best_d <= best_half + SIDEWALK_GAP + best_sw + 2.0:
		return _sidewalk_y(best_i, polys.size(),
			int(best_pd.get("layer", 0))) + SIGN_FALLEN_LIFT
	return GRASS_TOP + SIGN_FALLEN_LIFT


func _street_add_lamp(pos: Vector2, yaw: float, slices: Array,
		prop_idx: int = -1) -> void:
	# The sl-3 head sits 80.23 native svg px left of the pole centre; map the
	# slice-stack transform exactly (yaw maps local +X to 2D (cos, -sin)).
	var head_i := -1
	for i in range(slices.size()):
		if String(slices[i]) == "sl-3":
			head_i = i
			break
	if head_i < 0:
		return # custom stack without a cobra head: nothing to light
	var g := PROP_BASE_SCALE + float(head_i) * PROP_GROW
	var arm := STREET_LIGHT_ARM_SVG * g
	var head := Vector3(
		pos.x - cos(yaw) * arm,
		PROP_BASE_Y + float(head_i) * PROP_SLICE_H - STREET_LIGHT_HEAD_DROP,
		pos.y + sin(yaw) * arm)
	_street_lamps.append({"pos": head, "prop": prop_idx})


func _collect_street_lens_materials() -> void:
	# Enable emission on every cached sl-3 material (normally one shared
	# white-shade batch). The emission texture is a luminance-masked copy of
	# the albedo, so only the warm bulb glows after dark while the steel arm
	# and pole disc stay dark (emitting the raw albedo made the whole head
	# wash out white).
	_street_lens_mats.clear()
	if not PALM_TEX.has("sl-3"):
		return
	var tex: Texture2D = PALM_TEX["sl-3"]
	var emit := _street_lens_emission_texture(tex)
	var prefix := tex.resource_path + "|"
	for key in _prop_mats.keys():
		if not String(key).begins_with(prefix):
			continue
		var m := _prop_mats[key] as StandardMaterial3D
		if m == null:
			continue
		m.emission_enabled = true
		# Tint the bulb's own albedo so the visible head matches the deeper
		# orange pool (MULTIPLY below keeps the luminance mask intact).
		m.emission = STREET_LIGHT_LENS_TINT
		# ADD (the default) adds the white emission color to every texel and
		# washes the whole head white; MULTIPLY makes the mask the emission.
		m.emission_operator = BaseMaterial3D.EMISSION_OP_MULTIPLY
		m.emission_texture = emit
		m.emission_energy_multiplier = 0.0
		_street_lens_mats.append(m)


func _street_lens_emission_texture(tex: Texture2D) -> Texture2D:
	if _street_lens_emit_tex != null \
			and is_instance_valid(_street_lens_emit_tex):
		return _street_lens_emit_tex
	var src := tex.get_image()
	if src == null:
		return tex # fallback: at least emit the albedo
	var img := src.duplicate() as Image
	if img == null:
		return tex
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_RGBA8)
	for y in range(img.get_height()):
		for x in range(img.get_width()):
			var c := img.get_pixel(x, y)
			var luma := c.r * 0.299 + c.g * 0.587 + c.b * 0.114
			if luma < STREET_LIGHT_LENS_LUMA:
				img.set_pixel(x, y, Color(0.0, 0.0, 0.0, c.a))
	_street_lens_emit_tex = ImageTexture.create_from_image(img)
	return _street_lens_emit_tex


func _update_street_lights(delta: float) -> void:
	# Real streetlight pools: every lamp prop inside the render distance holds
	# a light, so nothing pops while the player walks/drives. Slots accept a new
	# lamp only after fading out, so a lamp leaving/entering view never drags a
	# lit pool across the screen.
	if _street_pool.is_empty():
		return
	var player := get_parent().get_node_or_null("Player") as Node2D
	if player == null:
		return
	_street_select_t -= delta
	var reseated := false
	if _street_select_t <= 0.0:
		_street_select_t = STREET_LIGHT_UPDATE
		_refresh_street_selection(player.global_position)
		reseated = true
	# Seat newly selected lamps into free slots only when the selection actually
	# ran: allocations and the used{} dictionary every night frame were constant
	# work for a set that changes 4x a second.
	if reseated and _street_level > 0.0:
		var used := {}
		for slot in _street_pool:
			if int(slot["lamp"]) >= 0:
				used[int(slot["lamp"])] = true
		for idx in _street_selected.keys():
			if used.has(idx):
				continue
			for slot2 in _street_pool:
				if int(slot2["lamp"]) >= 0 or float(slot2["level"]) > 0.001:
					continue
				slot2["lamp"] = idx
				var lamp: Dictionary = _street_lamps[int(idx)]
				var light2 := slot2["light"] as OmniLight3D
				light2.position = lamp["pos"]
				# Seat at the live night level instead of fading up from zero.
				# The selection reach includes the pool's full range plus a
				# travel pad, so a newly selected lamp is always still off
				# screen: its pool cannot appear before it is fully lit. The
				# old slow fade here was visible because a lamp's pool reaches
				# far into the view long before its head reaches the edge.
				slot2["level"] = _street_level
				light2.light_energy = STREET_LIGHT_ENERGY * _street_level
				light2.visible = _street_level > 0.002
				used[idx] = true
				break
	var fade := STREET_LIGHT_FADE * maxf(delta, 0.0001)
	for slot3 in _street_pool:
		var idx2 := int(slot3["lamp"])
		var target := 0.0
		if idx2 >= 0 and _street_selected.has(idx2) and _street_level > 0.0:
			target = _street_level
		var prev := float(slot3["level"])
		var lv := move_toward(prev, target, fade)
		# Steady state (full day or a settled night pool) must not re-notify
		# the renderer about the whole pool every frame.
		if lv == prev:
			continue
		slot3["level"] = lv
		var light := slot3["light"] as OmniLight3D
		light.light_energy = STREET_LIGHT_ENERGY * lv
		light.visible = lv > 0.002
		# Retire deselected lamps once their pool has faded out. Selected
		# lamps stay seated through the day so dusk fades back in in place.
		if idx2 >= 0 and not _street_selected.has(idx2) and lv <= 0.002:
			slot3["lamp"] = -1


func _refresh_street_selection(pp: Vector2) -> void:
	# Every lamp whose pool can touch the view is lit; there is no nearest-N
	# budget for normal play. A lamp is an OmniLight3D of STREET_LIGHT_RANGE, so
	# a head outside the render distance can still paint a pool onto the screen
	# edge: the reach adds the pool range (plus a view-motion pad) to the render
	# distance, measured from the live view centre. A newly seated lamp then
	# turns on while fully off screen. The quality ceiling only guards extreme
	# zoom-out (map editor, oversized viewports): nearest first.
	var budget := _street_budget()
	var selected := {}
	if budget <= 0:
		_street_selected = selected
		return
	var reach := _street_render_dist() + STREET_LIGHT_RANGE + STREET_LIGHT_SELECT_PAD
	var reach2 := reach * reach
	var center := _street_view_center(pp)
	var entries: Array = []
	for i in range(_street_lamps.size()):
		var lp: Vector3 = _street_lamps[i]["pos"]
		if _fallen_props.has(int(_street_lamps[i].get("prop", -1))):
			continue
		var dx := lp.x - center.x
		var dz := lp.z - center.y
		var d2 := dx * dx + dz * dz
		if d2 > reach2:
			continue
		entries.append({"i": i, "d2": d2})
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["d2"]) < float(b["d2"]))
	for e in entries:
		if selected.size() >= budget:
			break
		selected[int(e["i"])] = true
	_street_selected = selected


## Centre of the live 2D view: the player plus the Camera2D look-ahead. The
## mouse-aim camera (on foot) and the drive lead shift the view most of a screen
## away from the player, so selecting around the player would miss the lamps on
## the look-ahead side — their pools would then fade in from that screen edge.
func _street_view_center(pp: Vector2) -> Vector2:
	var player := get_parent().get_node_or_null("Player") as Node2D
	if player != null:
		var pcam := player.get_node_or_null("Camera2D") as Camera2D
		if pcam != null:
			return pp + pcam.position
	return pp


## Base light-selection radius: the same render distance traffic uses to cull
## (half-diagonal of the live visible world rect plus a margin). The street pass
## adds STREET_LIGHT_RANGE on top because a lamp's pool reaches far past its own
## prop. Read live so the driving zoom and the preset's internal render scale are
## both included.
func _street_render_dist() -> float:
	var player := get_parent().get_node_or_null("Player")
	if player != null and player.has_method("render_distance_radius"):
		var d := float(player.call("render_distance_radius"))
		if d > 0.0:
			return d
	return STREET_LIGHT_FALLBACK_DIST


func _build_sign_batched(parent: Node3D, pos: Vector2, rot: float,
		pid: String = "stopsign", prop_idx: int = -1) -> void:
	# Panel signs: 2D panel standing upright, front face +Z and back face -Z
	# so each side samples its own svg. Quad bases sit on the ground (pole
	# baked into the svgs). Instances join the shared sign MultiMeshes via
	# _build_sign_instances; the layer-1 panel collider stays per sign
	# (unlike palm crowns the sign face blocks the mask-1 aim/look-ahead
	# raycast in player.gd, and the 2D footprint in prop.gd is a matching
	# rotated rect). pid selects the TEX row from PANEL_SIGNS; back face is
	# the type's own gray silhouette panel.
	var texs: Dictionary = PANEL_SIGNS.get(pid, STOP_TEX)
	var tkeys: Array = texs.keys()
	var front_key := String(tkeys[0])
	var back_key := String(tkeys[1]) if tkeys.size() > 1 else front_key
	if not texs.has(front_key) or not texs.has(back_key):
		push_warning("Panel sign textures missing: " + pid)
		return
	# Two faces share the sign yaw root: front (+Z gap) samples the face,
	# back (-Z gap, turned 180 deg) samples the type's gray silhouette back.
	# Heights ride on the grass (SIGN_BASE_Y), matching the old per-node
	# placement exactly.
	var front_tex: Texture2D = texs[front_key]
	var back_tex: Texture2D = texs[back_key]
	var size := front_tex.get_size() / SVG_TEX_SCALE * STOP_SCALE
	var yaw_basis := Basis(Vector3.UP, rot)
	var root_pos := Vector3(pos.x, SIGN_BASE_Y, pos.y)
	_sign_pending.append({"tex": front_tex,
		"pos": root_pos + yaw_basis * Vector3(0, size.y * 0.5, STOP_FACE_GAP),
		"yaw": rot, "s": STOP_SCALE, "prop": prop_idx})
	_sign_pending.append({"tex": back_tex,
		"pos": root_pos + yaw_basis * Vector3(0, size.y * 0.5, -STOP_FACE_GAP),
		"yaw": rot + PI, "s": STOP_SCALE, "prop": prop_idx})
	# Solid panel collider on layer 1 (like towers).
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	body.position = Vector3(pos.x, SIGN_BASE_Y, pos.y) \
		+ yaw_basis * Vector3(0, size.y * 0.5, 0)
	body.rotation.y = rot
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(size.x, size.y, 12.0)
	col.shape = box
	body.add_child(col)
	parent.add_child(body)
	if prop_idx >= 0:
		# Knocked signs retire the invisible upright panel collider too.
		_sign_bodies[prop_idx] = body


func _build_sign(root: Node3D) -> void:
	# Legacy per-node sign builder (kept for compatibility; the batched
	# path in _build_props no longer calls it).
	if not STOP_TEX.has("stopFront") or not STOP_TEX.has("stopBack"):
		push_warning("Stop sign textures missing")
		return
	var front_tex: Texture2D = STOP_TEX["stopFront"]
	var back_tex: Texture2D = STOP_TEX["stopBack"]
	var size := front_tex.get_size() / SVG_TEX_SCALE * STOP_SCALE
	var faces: Array = [
		{"tex": front_tex, "z": STOP_FACE_GAP, "ry": 0.0},
		{"tex": back_tex, "z": -STOP_FACE_GAP, "ry": 180.0},
	]
	for f in faces:
		var mi := MeshInstance3D.new()
		mi.name = "SignQuad"
		mi.material_override = _prop_mat(f["tex"], Color.WHITE, false)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		mi.position = Vector3(0, size.y * 0.5, float(f["z"]))
		mi.rotation_degrees = Vector3(0, float(f["ry"]), 0)
		var qm := QuadMesh.new()
		qm.size = size
		mi.mesh = qm
		root.add_child(mi)
	# Solid panel collider on layer 1 (like towers): unlike palm crowns the
	# sign face blocks the mask-1 aim/look-ahead raycast in player.gd, and
	# the 2D movement footprint in prop.gd is a matching rotated rect.
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	body.position = Vector3(0, size.y * 0.5, 0)
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(size.x, size.y, 12.0)
	col.shape = box
	body.add_child(col)
	root.add_child(body)


func _animate_props(delta: float) -> void:
	# Wind sway for the frond slices (pt-4/pt-5). The Scratch original turns
	# them by sin((timer + slice*210)*100)*15 degrees (a ~16 Hz shimmer);
	# ported here as a readable breeze with the same 15-degree amplitude and
	# a per-slice phase so it stays stable at 60 fps. Sway instances live
	# in per-texture MultiMeshes, so the update rewrites instance transforms
	# instead of touching nodes.
	#
	# Cost control: rewriting a MultiMesh transform is a RenderingServer call,
	# and the island holds ~9k fronds, so a full pass is milliseconds of CPU
	# for a 0.5 Hz breeze. Two limits keep it cheap without a visible change:
	# refresh at SWAY_UPDATE_HZ (not every frame) and only touch fronds inside
	# the camera's visible radius, via the bucket grid built with the props.
	# Fronds outside it keep their baked static pose; they are off-screen, and
	# when they scroll back in the absolute-time phase puts them where they
	# would have been anyway.
	if _sway_mm.is_empty():
		return
	# The sway rewrites MultiMesh transforms; on the low preset the fronds stay
	# in their baked pose (the breeze is cosmetic and the CPU budget is spent
	# on traffic/pedestrian logic instead).
	if not QualitySettings.prop_sway:
		return
	_sway_t -= delta
	if _sway_t > 0.0:
		return
	_sway_t = 1.0 / SWAY_UPDATE_HZ
	if _sway_grid.is_empty():
		_build_sway_index()
	var player := get_parent().get_node_or_null("Player") as Node2D
	var center := Vector2.ZERO
	var z := 1.0
	if player != null:
		center = player.global_position
		var cam := player.get_node_or_null("Camera2D") as Camera2D
		if cam != null:
			center += cam.position
			z = maxf(cam.zoom.x, 0.001)
	# Visible half-diagonal + margin, clamped so a zoomed-out map-editor view
	# cannot creep back toward the full-island pass.
	var half := get_viewport().get_visible_rect().size * 0.5 / z
	var radius := clampf(half.length() * 1.2, SWAY_MIN_RADIUS, SWAY_MAX_RADIUS)
	var r2 := radius * radius
	var t := Time.get_ticks_msec() / 1000.0
	var x0 := int(floor((center.x - radius) / SWAY_BUCKET))
	var x1 := int(floor((center.x + radius) / SWAY_BUCKET))
	var y0 := int(floor((center.y - radius) / SWAY_BUCKET))
	var y1 := int(floor((center.y + radius) / SWAY_BUCKET))
	for cy in range(y0, y1 + 1):
		for cx in range(x0, x1 + 1):
			var key := Vector2i(cx, cy)
			if not _sway_grid.has(key):
				continue
			for i in (_sway_grid[key] as Array):
				var s: Dictionary = _sway_mm[i]
				var sp: Vector3 = s["pos"]
				var dx := sp.x - center.x
				var dz := sp.z - center.y
				if dx * dx + dz * dz > r2:
					continue
				var mm: MultiMesh = s["mm"]
				if mm == null:
					continue
				# One Basis multiply on top of the baked static basis (sway
				# yaw composes left of the yaw/flat/scale chain).
				var ang := sin(t * 3.0 + float(s["phase"])) * deg_to_rad(15.0)
				mm.set_instance_transform(int(s["idx"]),
					Transform3D(Basis(Vector3.UP, ang) * (s["basis"] as Basis),
						sp))


# ---------------------------------------------------------------- follow

## Follow the player with the gameplay camera. The view is always straight down
## and north-up (walking, driving and in the runtime map editor), so the 2D
## canvas and the 3D city share one exactly aligned projection.
func _follow_player(_delta: float = 0.0) -> void:
	if _cam == null:
		return
	var player := get_parent().get_node_or_null("Player") as Node2D
	var target := Vector2.ZERO
	var look := Vector2.ZERO
	var zoom := 0.55
	if player != null:
		target = player.global_position
		var pcam := player.get_node_or_null("Camera2D") as Camera2D
		if pcam != null:
			look = pcam.position # same look-ahead the 2D view uses
			zoom = pcam.zoom.x
	target += look
	# Perspective match: hover height so the ground-plane frustum width
	# equals the 2D view size (viewport / zoom).
	var vp := get_viewport().get_visible_rect().size
	var dist := 5600.0
	if vp.y > 1.0 and zoom > 0.001:
		dist = (vp.y / zoom) / (2.0 * tan(deg_to_rad(FOV * 0.5)))
	# North-up top-down basis: `dir` is camera -> target and `up` is the
	# screen-up axis in world space. This is built directly instead of via
	# look_at() so the exactly-straight-down view has no degenerate up-vector.
	var dir := Vector3(0.0, -1.0, 0.0)
	var up := Vector3(0.0, 0.0, -1.0)
	var right := up.cross(-dir)
	_cam.transform = Transform3D(Basis(right, up, -dir),
		Vector3(target.x, dist, target.y))
	# Tracking clip planes: depth precision is near-weighted, so a large near
	# plane helps the distant road sublevels. But buildings are scaled up
	# (BUILDING_HEIGHT_SCALE, up to ~2850 px) and the hover height can sit at or
	# near a tall roof: the old `dist * 0.5` near plane cut those roofs and the
	# upper wall (a textured wall then reads as floating over a missing roof).
	# Keep the half-distance plane when it already clears the tallest roof by a
	# margin; otherwise shrink it to 90% of that gap, never below MIN_CAM_NEAR.
	# The far plane still hugs the visible slab; the zoomed-out view keeps the
	# larger near (the original sublevel-shimmer fix).
	var roof_gap := dist - _max_roof_top
	var near := dist * 0.5
	if roof_gap * 0.9 < near:
		near = maxf(MIN_CAM_NEAR, roof_gap * 0.9)
		near = minf(near, dist * 0.5)
	_cam.near = maxf(10.0, near)
	_cam.far = dist + 30000.0 * MAP_SCALE
	_fit_shadow_cascades(dist)


## Ground-plane world point under a viewport position, seen through the live
## 3D camera. Null when the ray misses the ground plane (never true for the
## straight-down gameplay camera; the guard keeps the helper safe if the
## camera is ever pitched to the horizon).
func _ground_hit(screen_pos: Vector2) -> Variant:
	if _cam == null or not is_instance_valid(_cam):
		return null
	var origin := _cam.project_ray_origin(screen_pos)
	var dir := _cam.project_ray_normal(screen_pos)
	if absf(dir.y) < 0.00001:
		return null
	var t := -origin.y / dir.y
	if t <= 0.0:
		return null
	var p := origin + dir * t
	return Vector2(p.x, p.z)


## Aim vector for a screen-space offset (player.gd mouse aim). The perspective
## camera foreshortens the ground away from screen centre, so the plain
## 2D-canvas mapping (screen offset / zoom) would aim short of the ground the
## cursor covers. Un-projecting both screen points and subtracting keeps this
## feedback-free: a camera translation moves both hits equally, so the
## look-ahead cannot re-aim.
func screen_aim_vector(to_screen: Vector2, from_screen: Vector2) -> Vector2:
	var a: Variant = _ground_hit(from_screen)
	var b: Variant = _ground_hit(to_screen)
	if a == null or b == null:
		return Vector2.ZERO
	var va: Vector2 = a
	var vb: Vector2 = b
	return vb - va


## Public ground-plane hit for the developer inspector's hover test
## (dev_inspect.gd). Same un-projection as player aim, so the point under the
## cursor is the point the 3D view shows. Null when the ray misses the ground.
func ground_point(screen_pos: Vector2) -> Variant:
	return _ground_hit(screen_pos)


## Project a 2D world point back to the viewport (dev inspector marker). The
## gameplay camera is always straight down, so ground y = 0 is the plane the
## 2D actors live on.
func world_to_screen(world: Vector2) -> Vector2:
	if _cam == null or not is_instance_valid(_cam):
		return Vector2.ZERO
	return _cam.unproject_position(Vector3(world.x, 0.0, world.y))


## Keep the sun's shadow range centred on the visible ground.
##
## Godot derives the shadow range from [camera.near, min(max distance,
## camera.far)], so a fixed max distance only fits one hover height. The old
## fixed 80k window left the ground just inside split 2 at normal zoom and
## pushed it into split 3 whenever the camera pulled back to drive — where
## no shadow was drawn, so every building shadow vanished. A top-down camera
## only ever sees a shallow band at `dist`, so a single orthographic cascade
## with the range pinned just past that band keeps the whole screen shadowed
## at any zoom, with the full shadow map on it.
func _fit_shadow_cascades(dist: float) -> void:
	if _sun == null:
		return
	# Only re-fit when the hover distance actually moved. Rewriting the shadow
	# range dirties the light's shadow parameters (and re-allocates the ortho
	# fit) every frame otherwise, for a value that only changes with zoom.
	if absf(dist - _shadow_fit_dist) < 0.5:
		return
	_shadow_fit_dist = dist
	_sun.directional_shadow_max_distance = dist + SHADOW_RANGE_PAD
