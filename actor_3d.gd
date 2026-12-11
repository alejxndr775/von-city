class_name ActorMirror3D
extends Node3D
## Renders a Node2D actor subtree as flat textured quads lying in 3D space
## (the "2D layer in 3D"): real depth testing, so towers can occlude the
## actor (it can go behind buildings), plus real sun shadows: the quads both
## cast (alpha-scissored silhouette) and receive (lit material) shadows,
## so towers darken the actor and the actor darkens the ground.
##
## The 2D source keeps running all gameplay/collision/render-state logic;
## only its 2D *rendering* is hidden (the source root is faded via modulate,
## which no gameplay code depends on). Generic: works for the player and any
## future actors (enemies, props) without touching their scripts.
##
## Mapping (straight top-down camera): 2D (x, y) -> 3D (x, h, y), 2D rotation
## -> rotation about Y (negated), 2D scale -> XZ scale, 2D z_index -> height.
##
## Every lit quad also gets a stylized inner edge light (sprite_edge_light
## .gdshader) as its material's next_pass: a soft directional rim on the
## inside of the sprite silhouette, tinted by the current key light and
## weighted toward that light's side. City3D pushes the daylight/moon colour
## plus the world direction towards the sun into the static set_edge_light()
## once per frame, so all actors share one update and no actor needs to poll
## the city. Each twin additionally probes the sun against the tower colliders
## so a sprite standing in a building shadow gets no key rim, and picks the
## two nearest local emitters (headlights, street lamps) for their own rim.

const EDGE_SHADER := preload("res://sprite_edge_light.gdshader")
# Inner rim band width, relative to the sprite's shorter texture side
# (clamped in texels). Raised 1.5x from the first pass (0.055/1.5/9.0).
const EDGE_WIDTH_RATIO := 0.0825
const EDGE_WIDTH_MIN := 2.25
const EDGE_WIDTH_MAX := 13.5

## Hurt flash: a brief additive red fill over the actor's whole silhouette,
## driven through the edge-light pass (the shader adds it across the sprite
## body, not just the rim) so no extra draw call is needed on presets with the
## rim enabled. LOW builds a flash-only pass lazily and removes it when the
## flash ends. Actors call hurt_flash() from their damage entry points.
const HURT_COLOR := Color(1.0, 0.06, 0.05, 1.0)
const HURT_TIME := 0.18
const HURT_PEAK := 0.85

## Lights that want to contribute a local rim join this group and declare
## their full-brightness energy in "rim_ref_energy"; City3D refreshes the
## static list once per frame (headlights, streetlight pool).
const RIM_LIGHT_GROUP := "rim_lights"
## Rim gain for local lights vs. their reference energy (subtle on purpose:
## the key light owns the main outline, headlights only bend it warm).
const RIM_LOCAL_GAIN := 0.45
## A light straight overhead has no azimuth, so skip it rather than spinning
## the rim around a degenerate direction.
const RIM_LOCAL_MIN_HORIZ := 80.0

## Sun-shadow probe toward the tower colliders. Three rays spread across the
## actor's silhouette (towers + sign panels, layer 1) and throttled; the
## result is smoothed so a rim does not pop when a shadow edge crosses.
const SHADOW_PROBE_Y := 120.0
const SHADOW_PROBE_SPREAD := 120.0
const SHADOW_PROBE_INTERVAL := 0.1 # seconds between probes per actor
const SHADOW_RAY_LEN := 60000.0
const SHADOW_MASK := 1
const SHADOW_FADE_RATE := 8.0 # visibility units per second

## Rim parameter pushes are throttled and de-duplicated. Every twin holds one
## ShaderMaterial per quad, so pushing the same ten uniforms on ~60 actors
## every frame was ~900 RenderingServer calls for values that only change with
## the (20 minute) day cycle or a lamp budget hand-off. 10 Hz is far above the
## rate the key light moves; the stagger keeps the actors off the same frame.
## The rate itself comes from quality.gd (`edge_light_hz`), which is 10 Hz on
## HIGH and drops to 4 Hz on LOW along with the rim pass being disabled.
## (Reflected in quality.gd, not a local constant, so a preset change moves it.)
## Quantized shadow visibility: the probe value eases continuously, but the
## rim only needs ~1/32 of that resolution to stop the push-de-dupe from
## re-firing every frame. Same for the local light weights.
const EDGE_VIS_QUANT := 32.0
const EDGE_WEIGHT_QUANT := 64.0

## Dominant key-light colour/strength/direction, written by City3D's day-night
## cycle (see City3D._apply_lighting). Static: player + every traffic car twin
## use the same light, and each twin only pushes changes to its own quads.
static var edge_light_color := Color(1.0, 0.96, 0.90)
static var edge_light_strength := 0.42
## World-space direction *towards* the sun/moon (noon default).
static var edge_light_dir := Vector3(0.0, 0.9, 0.42)
## Active local rim emitters, rebuilt once per frame by City3D.
static var rim_light_nodes: Array = []

@export var source: Node2D
@export var base_y := 70.0
@export var step := 2.5

var _pivots: Array = [] # {src: Node2D, dst: Node3D}
var _quads: Array = [] # {src: Sprite2D, hold: Node3D, mesh: MeshInstance3D, mat: StandardMaterial3D, edge: ShaderMaterial, last_tex: Texture2D, deform: bool, grid: Vector2i, base: PackedVector3Array, cur: PackedVector3Array, push: PackedVector2Array, nrm: PackedVector3Array, uv: PackedVector2Array, idx: PackedInt32Array, tex_size: Vector2, dmg: float}
# Sun-shadow probe state for the edge rim (see _update_edge_shadow).
var _shadow_vis := 1.0
var _shadow_target := 1.0
var _shadow_timer := 0.0
# Rim push throttle + last pushed signature (see _update_edge_light).
var _edge_timer := 0.0
var _edge_key: Array = []
# Hurt flash state (see hurt_flash): seconds left, total duration, peak gain.
var _hurt_t := 0.0
var _hurt_time := HURT_TIME
var _hurt_peak := HURT_PEAK
# Quads whose flash-only pass we created on a rim-less preset, paired with the
# material it was attached to so it can be removed when the flash ends.
var _flash_only: Array = []


static func set_edge_light(color: Color, strength: float,
		dir_towards_light := Vector3(0.0, 0.9, 0.42)) -> void:
	# Called by City3D whenever the sun/moon/fill changes. Applies to every
	# ActorMirror3D, including the editor @tool preview.
	edge_light_color = color
	edge_light_strength = clampf(strength, 0.0, 2.0)
	edge_light_dir = dir_towards_light


static func set_rim_lights(lights: Array) -> void:
	# City3D collects the active emitters once per frame so actors do not each
	# walk the groups. Entries are Light3D nodes; stale ones are filtered when
	# a twin uses them.
	rim_light_nodes = lights


## Quick red damage feedback. Flashes the actor's whole silhouette additively
## for `duration` seconds (repeated hits just restart the timer). Reuses the
## edge-light pass when the preset builds one; on rim-less presets a flash-only
## pass is attached for the duration and removed again (see _flash_material).
func hurt_flash(duration := HURT_TIME, peak := HURT_PEAK) -> void:
	if source == null or not is_instance_valid(source):
		return
	_hurt_time = maxf(duration, 0.02)
	_hurt_t = _hurt_time
	_hurt_peak = clampf(peak, 0.0, 2.0)
	for q in _quads:
		var em := _flash_material(q)
		if em == null:
			continue
		em.set_shader_parameter("hurt_color", HURT_COLOR)
		em.set_shader_parameter("hurt_strength", _hurt_peak)


func _ready() -> void:
	if source == null:
		push_warning("ActorMirror3D: no source assigned")
		return
	# Hide the 2D rendering only; children keep their local visible/modulate
	# state, which is what we mirror each frame.
	source.modulate = Color(1, 1, 1, 0)
	# Stagger the shadow probes so a street full of actors does not raycast on
	# the same frame every tenth of a second.
	_shadow_timer = SHADOW_PROBE_INTERVAL * float(get_instance_id() % 100) / 100.0
	for c in source.get_children():
		_mirror_node(c, self)


func _mirror_node(n: Node, dst_parent: Node3D) -> void:
	if String(n.name) == "Shadow":
		return # legacy 2D blob shadow: real shadows replace it
	if n is Sprite2D:
		var hold := Node3D.new()
		hold.name = n.name
		dst_parent.add_child(hold)
		var mat := StandardMaterial3D.new()
		var is_flash := String(n.name) == "MuzzleFlash"
		var edge: ShaderMaterial = null
		if is_flash:
			# Muzzle flash: unshaded additive so the black-background glow
			# disc in fire.svg adds light instead of drawing an opaque box.
			# Black contributes zero under ADD, flame colors glow.
			mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
			mat.cull_mode = BaseMaterial3D.CULL_DISABLED
			mat.albedo_color = Color.WHITE
		else:
			# Lit (not unshaded) so tower shadows are received on the actor.
			mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
			mat.roughness = 1.0
			mat.metallic = 0.0
			mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
			mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			mat.alpha_scissor_threshold = 0.5
			mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
			mat.cull_mode = BaseMaterial3D.CULL_DISABLED
			mat.albedo_color = Color.WHITE
			# Stylized inner edge light (additive next pass). Opt-out via
			# metadata for overlay layers whose holes would trace a busy
			# second outline (the car's glass/lamps "Lights" layer).
			if not bool((n as Sprite2D).get_meta("no_edge_light", false)) \
					and QualitySettings.actor_edge_light:
				edge = ShaderMaterial.new()
				edge.shader = EDGE_SHADER
				edge.set_shader_parameter("key_color", edge_light_color)
				edge.set_shader_parameter("key_strength", edge_light_strength)
				edge.set_shader_parameter("key_dir", edge_light_dir)
				mat.next_pass = edge
		var mi := MeshInstance3D.new()
		mi.name = "Quad"
		mi.material_override = mat
		if is_flash or bool((n as Sprite2D).get_meta("no_cast_shadow", false)):
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		else:
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		mi.rotation_degrees = Vector3(-90, 0, 0) # lie flat, texture-up = screen-up
		hold.add_child(mi)
		_quads.append({"src": n, "hold": hold, "mesh": mi, "mat": mat,
			"edge": edge, "last_tex": null})
	elif n is Node2D and not (n is Camera2D) and not (n is CollisionShape2D) and not (n is AudioStreamPlayer2D):
		var piv := Node3D.new()
		piv.name = n.name
		dst_parent.add_child(piv)
		_pivots.append({"src": n, "dst": piv})
		for c in (n as Node2D).get_children():
			_mirror_node(c, piv)
	# Anything else (collision shapes, cameras, audio): no visual twin.


func _process(delta: float) -> void:
	if source == null or not is_instance_valid(source):
		return
	position = Vector3(source.global_position.x, 0.0, source.global_position.y)
	rotation = Vector3(0.0, -source.rotation, 0.0)
	var s := source.scale
	scale = Vector3(s.x, 1.0, s.y)
	for p in _pivots:
		var src: Node2D = p["src"]
		if not is_instance_valid(src):
			continue
		var dst: Node3D = p["dst"]
		dst.position = Vector3(src.position.x, 0.0, src.position.y)
		dst.rotation = Vector3(0.0, -src.rotation, 0.0)
		var ss := src.scale
		dst.scale = Vector3(ss.x, 1.0, ss.y)
	for q in _quads:
		_sync_quad(q)
	_update_edge_light(delta)
	_update_hurt_flash(delta)


func _update_hurt_flash(delta: float) -> void:
	# Instant peak on the hit frame, then a squared ease-out so it reads as a
	# flash rather than a lingering red wash.
	if _hurt_t <= 0.0:
		return
	_hurt_t = maxf(_hurt_t - delta, 0.0)
	var t := _hurt_t / _hurt_time
	var k := _hurt_peak * t * t
	for q in _quads:
		var em: ShaderMaterial = q.get("edge")
		if em == null:
			em = q.get("flash")
		if em != null:
			em.set_shader_parameter("hurt_strength", k)
	if _hurt_t <= 0.0:
		_clear_flash_only()


func _flash_material(q: Dictionary) -> ShaderMaterial:
	# Prefer the existing rim pass (no extra draw call). Rim-less presets get a
	# temporary flash-only pass carrying the same sprite alpha silhouette, with
	# every light zeroed so it adds nothing but the hurt fill.
	var em: ShaderMaterial = q.get("edge")
	if em != null:
		return em
	em = q.get("flash")
	if em != null:
		return em
	var mi: MeshInstance3D = q.get("mesh")
	if mi == null or not is_instance_valid(mi):
		return null
	var mat: Material = mi.material_override
	if mat == null:
		return null
	var src: Sprite2D = q["src"]
	var tex: Texture2D = null
	if is_instance_valid(src):
		tex = src.texture
	if tex == null:
		return null
	em = ShaderMaterial.new()
	em.shader = EDGE_SHADER
	var size := tex.get_size()
	em.set_shader_parameter("sprite_tex", tex)
	em.set_shader_parameter("tex_size", size)
	em.set_shader_parameter("width_px",
		clampf(minf(size.x, size.y) * EDGE_WIDTH_RATIO,
			EDGE_WIDTH_MIN, EDGE_WIDTH_MAX))
	em.set_shader_parameter("key_strength", 0.0)
	em.set_shader_parameter("key_vis", 1.0)
	em.set_shader_parameter("local_strength_a", 0.0)
	em.set_shader_parameter("local_strength_b", 0.0)
	em.set_shader_parameter("hurt_color", HURT_COLOR)
	em.set_shader_parameter("hurt_strength", 0.0)
	# Never clobber another effect's next pass (the car paint carries the rim
	# there; this branch only runs when no rim pass was built).
	if mat is BaseMaterial3D:
		if (mat as BaseMaterial3D).next_pass != null:
			return null
		(mat as BaseMaterial3D).next_pass = em
	elif mat is ShaderMaterial:
		if (mat as ShaderMaterial).next_pass != null:
			return null
		(mat as ShaderMaterial).next_pass = em
	else:
		return null
	q["flash"] = em
	_flash_only.append({"q": q, "mat": mat})
	return em


func _clear_flash_only() -> void:
	# Drop the temporary passes created on rim-less presets so they cost no
	# draw call once the flash is over.
	for entry in _flash_only:
		var q: Dictionary = entry["q"]
		var fm: ShaderMaterial = q.get("flash")
		if fm == null:
			continue
		var mat: Material = entry["mat"]
		if mat is BaseMaterial3D:
			var bm := mat as BaseMaterial3D
			if bm.next_pass == fm:
				bm.next_pass = null
		elif mat is ShaderMaterial:
			var sm := mat as ShaderMaterial
			if sm.next_pass == fm:
				sm.next_pass = null
		q["flash"] = null
	_flash_only.clear()


func _update_edge_light(delta: float) -> void:
	# One rim solve per actor per frame. The shader still projects the world
	# directions into each quad's UV frame with MODEL_MATRIX, so rotated,
	# flipped and hand/weapon pivots all get the correct lit side for free.
	if not QualitySettings.actor_edge_light:
		return # quads were built without the rim pass; skip the local-light scan
	_update_edge_shadow(delta)
	# Only re-solve when the pushed uniforms would actually change. The key
	# light is throttled in City3D, and _shadow_vis eases, so quantizing it is
	# what lets a static-midday scene skip nearly all of this work.
	# The solve rate drops with the quality preset (it costs a rim-light group
	# scan per actor, and weak CPUs spend that budget on gameplay instead).
	_edge_timer -= delta
	if _edge_timer > 0.0:
		return
	_edge_timer = 1.0 / maxf(QualitySettings.edge_light_hz, 0.5)
	var kd := Vector3.UP
	if edge_light_dir.length_squared() > 0.000001:
		kd = edge_light_dir.normalized()
	var local := _pick_rim_lights()
	var a_dir: Vector3 = local["a_dir"]
	var a_col: Color = local["a_color"]
	var a_str := float(local["a_strength"])
	var b_dir: Vector3 = local["b_dir"]
	var b_col: Color = local["b_color"]
	var b_str := float(local["b_strength"])
	var vis := roundf(_shadow_vis * EDGE_VIS_QUANT) / EDGE_VIS_QUANT
	var key := [kd, edge_light_color, edge_light_strength, vis,
		a_dir, a_col, roundf(a_str * EDGE_WEIGHT_QUANT), b_dir, b_col,
		roundf(b_str * EDGE_WEIGHT_QUANT)]
	if key == _edge_key:
		return
	_edge_key = key
	for q in _quads:
		var em: ShaderMaterial = q.get("edge")
		if em == null:
			continue
		em.set_shader_parameter("key_dir", kd)
		em.set_shader_parameter("key_color", edge_light_color)
		em.set_shader_parameter("key_strength", edge_light_strength)
		em.set_shader_parameter("key_vis", vis)
		em.set_shader_parameter("local_dir_a", a_dir)
		em.set_shader_parameter("local_color_a", a_col)
		em.set_shader_parameter("local_strength_a", a_str)
		em.set_shader_parameter("local_dir_b", b_dir)
		em.set_shader_parameter("local_color_b", b_col)
		em.set_shader_parameter("local_strength_b", b_str)


func _update_edge_shadow(delta: float) -> void:
	_shadow_timer -= delta
	if _shadow_timer <= 0.0:
		_shadow_timer = SHADOW_PROBE_INTERVAL
		_shadow_target = _probe_sun_shadow()
	_shadow_vis = move_toward(_shadow_vis, _shadow_target,
		delta * SHADOW_FADE_RATE)


func _probe_sun_shadow() -> float:
	# Fraction of three rays (across the silhouette) that reach the sky. The
	# key rim is scaled by this, so a sprite under a tower shadow loses its
	# sun edge. Only the 3D tower/sign colliders exist (layer 1), which is
	# exactly the geometry that casts the visible shadows.
	if edge_light_dir.length_squared() < 0.000001:
		return 1.0
	if not is_inside_tree():
		return 1.0
	var world := get_world_3d()
	if world == null:
		return 1.0
	var space := world.direct_space_state
	if space == null:
		return 1.0
	var dir := edge_light_dir.normalized()
	var side := Vector3(-dir.z, 0.0, dir.x)
	if side.length_squared() < 0.000001:
		side = Vector3.RIGHT
	side = side.normalized() * SHADOW_PROBE_SPREAD
	var origin := Vector3(position.x, SHADOW_PROBE_Y, position.z)
	var clear := 0
	for off in [Vector3.ZERO, side, -side]:
		var from: Vector3 = origin + (off as Vector3)
		var query := PhysicsRayQueryParameters3D.create(
			from, from + dir * SHADOW_RAY_LEN, SHADOW_MASK)
		query.collide_with_areas = false
		query.collide_with_bodies = true
		if space.intersect_ray(query).is_empty():
			clear += 1
	return float(clear) / 3.0


func _pick_rim_lights() -> Dictionary:
	# Two strongest local emitters within reach, each with a world direction
	# towards it and an energy/cone/distance weight. Headlights and street
	# lamps register in RIM_LIGHT_GROUP; City3D hands us only the ones that
	# are currently on, so the list is empty in daylight.
	var out := {
		"a_dir": Vector3.ZERO, "a_color": Color.BLACK, "a_strength": 0.0,
		"b_dir": Vector3.ZERO, "b_color": Color.BLACK, "b_strength": 0.0,
	}
	if rim_light_nodes.is_empty():
		return out
	var eye := Vector3(position.x, SHADOW_PROBE_Y, position.z)
	var best_a := 0.0
	var best_b := 0.0
	for n in rim_light_nodes:
		var light := n as Light3D
		if light == null or not is_instance_valid(light):
			continue
		var energy := light.light_energy
		if energy <= 0.001 or not light.is_visible_in_tree():
			continue
		var lp := light.global_position
		var dx := lp.x - eye.x
		var dz := lp.z - eye.z
		var horiz := sqrt(dx * dx + dz * dz)
		if horiz < RIM_LOCAL_MIN_HORIZ:
			continue
		var dist := Vector3(dx, lp.y - eye.y, dz).length()
		var reach := 1.0
		var cone := 1.0
		if light is SpotLight3D:
			var spot := light as SpotLight3D
			reach = spot.spot_range
			var fwd := -light.global_transform.basis.z
			var to_actor := eye - lp
			var tl := to_actor.length()
			if tl < 0.001:
				continue
			var cosang := cos(deg_to_rad(spot.spot_angle))
			var c := to_actor.dot(fwd) / tl
			if c <= cosang:
				continue # behind or outside the headlight cone
			cone = smoothstep(cosang, cosang + (1.0 - cosang) * 0.35, c)
		elif light is OmniLight3D:
			reach = (light as OmniLight3D).omni_range
		var fall := clampf(1.0 - dist / maxf(reach, 1.0), 0.0, 1.0)
		var ref := maxf(float(light.get_meta("rim_ref_energy", 1.0)), 0.001)
		var w := clampf(energy / ref, 0.0, 1.0) * fall * fall * cone
		if w <= 0.001:
			continue
		var dir := Vector3(dx / horiz, 0.0, dz / horiz)
		if w > best_a:
			best_b = best_a
			out["b_dir"] = out["a_dir"]
			out["b_color"] = out["a_color"]
			out["b_strength"] = out["a_strength"]
			best_a = w
			out["a_dir"] = dir
			out["a_color"] = light.light_color
			out["a_strength"] = w * RIM_LOCAL_GAIN
		elif w > best_b:
			best_b = w
			out["b_dir"] = dir
			out["b_color"] = light.light_color
			out["b_strength"] = w * RIM_LOCAL_GAIN
	return out


func _sync_quad(q: Dictionary) -> void:
	var src: Sprite2D = q["src"]
	var hold: Node3D = q["hold"]
	var mi: MeshInstance3D = q["mesh"]
	if not is_instance_valid(src):
		hold.visible = false
		return
	hold.visible = src.visible
	if not src.visible:
		return
	hold.position = Vector3(src.position.x, base_y + _eff_z(src) * step, src.position.y)
	hold.rotation = Vector3(0.0, -src.rotation, 0.0)
	var sc := src.scale
	var fx := -1.0 if src.flip_h else 1.0
	var fz := -1.0 if src.flip_v else 1.0
	hold.scale = Vector3(sc.x * fx, 1.0, sc.y * fz)
	mi.position = Vector3(src.offset.x, 0.0, src.offset.y)
	var tex: Texture2D = src.texture
	if tex != q["last_tex"]:
		q["last_tex"] = tex
		_set_quad_texture(q, tex)


func _set_quad_texture(q: Dictionary, tex: Texture2D) -> void:
	var mi: MeshInstance3D = q["mesh"]
	var mat: StandardMaterial3D = q["mat"]
	if tex == null:
		mi.visible = false
		return
	mi.visible = true
	mat.albedo_texture = tex
	var size := tex.get_size()
	var band := clampf(minf(size.x, size.y) * EDGE_WIDTH_RATIO,
		EDGE_WIDTH_MIN, EDGE_WIDTH_MAX)
	var em: ShaderMaterial = q.get("edge")
	if em != null:
		# Feed the next pass the same canvas plus a rim width proportional to
		# the sprite so big cars and small hands read with the same band.
		em.set_shader_parameter("sprite_tex", tex)
		em.set_shader_parameter("tex_size", size)
		em.set_shader_parameter("width_px", band)
	var fm: ShaderMaterial = q.get("flash")
	if fm != null:
		# A temporary hurt-flash pass (rim-less preset) follows texture swaps
		# too, so e.g. a weapon change mid-flash keeps the right silhouette.
		fm.set_shader_parameter("sprite_tex", tex)
		fm.set_shader_parameter("tex_size", size)
		fm.set_shader_parameter("width_px", band)
	if bool(q.get("deform", false)):
		# Keep the subdivided dentable mesh, just re-fit it to the new
		# texture size (dents are discarded: different canvas).
		_build_deform_mesh(q, tex, q.get("grid", Vector2i(18, 10)))
	else:
		var qm := QuadMesh.new()
		qm.size = tex.get_size()
		mi.mesh = qm


# ---- Mesh deformation (impact dents) ----
# A quad is a single flat rect: impacts can't dent it. make_body_deformable
# swaps it for a subdivided mesh built analytically in the same frame as a
# QuadMesh (x = texture px centered, +y = texture up, uv origin top-left;
# derived from the twin's -90deg X lay-flat rotation + 2D (x,y)->3D (x,h,y)
# mapping, so the undeformed mesh renders pixel-identical to the quad).
# Dent centers are passed in texture UV (0..1, origin top-left) so callers
# only convert their 2D local point to UV and never deal with mesh signs.

func make_body_deformable(src: Sprite2D, subdiv := Vector2i(18, 10)) -> bool:
	var q := _find_quad(src)
	if q.is_empty():
		return false
	var tex: Texture2D = src.texture
	if tex == null:
		return false
	q["deform"] = true
	_build_deform_mesh(q, tex, subdiv)
	return true


func reset_body_deformation(src: Sprite2D) -> void:
	var q := _find_quad(src)
	if q.is_empty() or not bool(q.get("deform", false)):
		return
	var base: PackedVector3Array = q["base"]
	q["cur"] = base.duplicate()
	var n := base.size()
	var zero := PackedVector2Array()
	zero.resize(n)
	q["push"] = zero
	q["dmg"] = 0.0
	_rebuild_deform_surface(q)


func mirror_body_deformation(src: Sprite2D, dst: Sprite2D) -> void:
	# Copy dent state between two deformable quads that share a canvas (the
	# car's tinted Body and its untinted Lights layer), so glass and lenses
	# crumple with the panel they sit on instead of floating flat over it.
	var a := _find_quad(src)
	var b := _find_quad(dst)
	if a.is_empty() or b.is_empty():
		return
	if not bool(a.get("deform", false)) or not bool(b.get("deform", false)):
		return
	if a.get("grid", Vector2i.ZERO) != b.get("grid", Vector2i.ZERO):
		return
	b["cur"] = (a["cur"] as PackedVector3Array).duplicate()
	b["push"] = (a["push"] as PackedVector2Array).duplicate()
	b["dmg"] = a.get("dmg", 0.0)
	_rebuild_deform_surface(b)


func body_damage(src: Sprite2D) -> float:
	var q := _find_quad(src)
	if q.is_empty():
		return 0.0
	return clampf(float(q.get("dmg", 0.0)), 0.0, 1.0)


func add_body_dent(src: Sprite2D, uv_center: Vector2, radius_uv: float,
		depth_px: float) -> void:
	# Unshaped dent (unknown obstacle): crush toward the body middle.
	add_body_impact(src, uv_center, radius_uv, depth_px, {})


func add_body_impact(src: Sprite2D, uv_center: Vector2, radius_uv: float,
		depth_px: float, obstacle: Dictionary) -> void:
	# Precise impact deformation around a known obstacle footprint, given
	# in mesh px (same frame as the dent mesh: x = texture px centered,
	# +y = texture up). Supported footprints:
	#   {} (empty/unknown) -> gaussian crush toward the body middle.
	#   {"kind":"circle","center":Vector2,"radius":float,"wrap":float}
	#   {"kind":"obb","center":Vector2,"half":Vector2,"angle":float,
	#    "wrap":float}  (angle in mesh frame, radians, +CCW)
	# Vertices inside the footprint are projected out onto its surface
	# (scaled by wrap 0..1, so gentle taps only kiss it) — the panel
	# literally wraps around the obstacle, e.g. a bumper folding around a
	# palm trunk. Vertices outside take a crush field that decays with
	# distance from the obstacle SURFACE (not the contact point), directed
	# away from the surface, so the metal folds around the intruder.
	# Per-vertex travel is capped so repeated hits fold instead of
	# inverting the mesh.
	var q := _find_quad(src)
	if q.is_empty() or not bool(q.get("deform", false)):
		return
	if depth_px <= 0.0 or radius_uv <= 0.0:
		return
	var tex_size: Vector2 = q["tex_size"]
	if tex_size.x < 1.0 or tex_size.y < 1.0:
		return
	var uc := Vector2(clampf(uv_center.x, 0.0, 1.0),
		clampf(uv_center.y, 0.0, 1.0))
	var center := Vector3((uc.x - 0.5) * tex_size.x,
		(0.5 - uc.y) * tex_size.y, 0.0)
	var radius_px := radius_uv * maxf(tex_size.x, tex_size.y)
	if radius_px < 4.0:
		radius_px = 4.0
	var max_push := 0.22 * minf(tex_size.x, tex_size.y)
	var ob := _validate_obstacle(obstacle)
	var wrap := clampf(float(ob.get("wrap", 0.0)), 0.0, 1.0)
	var skin := 5.0 # mesh rests a hair off the intruder surface
	var cur: PackedVector3Array = q["cur"]
	var push: PackedVector2Array = q["push"]
	var to_middle := Vector2(-center.x, -center.y)
	if to_middle.length() < 1.0:
		to_middle = Vector2(-1.0, 0.0)
	to_middle = to_middle.normalized()
	var inv := 1.0 / (radius_px * radius_px)
	for i in range(cur.size()):
		var v := cur[i]
		var p := Vector2(v.x, v.y)
		# Obstacle-frame query: surface distance + outward direction +
		# conform target when inside.
		var surf := INF
		var out := to_middle
		var target := p
		var inside := false
		if ob.is_empty():
			var dx := p.x - center.x
			var dy := p.y - center.y
			surf = sqrt(dx * dx + dy * dy)
		elif String(ob["kind"]) == "circle":
			var mc: Vector2 = ob["center"]
			var mr := float(ob["radius"])
			var rel := p - mc
			var d := rel.length()
			var dir := to_middle
			if d > 0.001:
				dir = rel / d
			out = dir
			surf = d - mr
			if d < mr + skin:
				inside = true
				target = mc + dir * (mr + skin)
		else: # obb
			var mc2: Vector2 = ob["center"]
			var half: Vector2 = ob["half"]
			var ang := float(ob["angle"])
			var e := half + Vector2(skin, skin)
			var rel2 := p - mc2
			var qb := rel2.rotated(-ang)
			var cx := clampf(qb.x, -e.x, e.x)
			var cy := clampf(qb.y, -e.y, e.y)
			var closest := Vector2(cx, cy)
			if absf(qb.x) < e.x and absf(qb.y) < e.y:
				inside = true
				var penx := e.x - absf(qb.x)
				var peny := e.y - absf(qb.y)
				var tq := qb
				if penx < peny:
					var sx := 1.0 if qb.x >= 0.0 else -1.0
					tq = Vector2(sx * e.x, qb.y)
				else:
					var sy := 1.0 if qb.y >= 0.0 else -1.0
					tq = Vector2(qb.x, sy * e.y)
				target = mc2 + tq.rotated(ang)
				surf = 0.0
				var td := target - p
				out = td.normalized() if td.length() > 0.001 \
					else to_middle
			else:
				var diff := qb - closest
				surf = diff.length()
				out = diff.rotated(ang).normalized() \
					if surf > 0.001 else to_middle
		# Wrap: conform inside verts to the intruder surface.
		var step_vec := Vector2.ZERO
		if inside and wrap > 0.0:
			step_vec = (target - p) * wrap
		# Crush field around the surface (or the contact point fallback).
		var dd := maxf(surf, 0.0)
		var w := exp(-(dd * dd) * inv)
		if w >= 0.01:
			step_vec += out * (w * depth_px)
		if step_vec.length_squared() < 0.000001:
			continue
		var acc: Vector2 = push[i] + step_vec
		if acc.length() > max_push:
			acc = acc.normalized() * max_push
			step_vec = acc - push[i]
			if step_vec.length_squared() < 0.000001:
				continue
		push[i] = acc
		# Deterministic per-vertex crumple ripple (stable across hits).
		var h: float = fposmod(sin(float(i) * 12.9898) * 43758.5453, 1.0) - 0.5
		cur[i] = Vector3(v.x + step_vec.x, v.y + step_vec.y,
			v.z + h * step_vec.length() * 0.6)
	q["cur"] = cur
	q["push"] = push
	q["dmg"] = clampf(float(q.get("dmg", 0.0)) + depth_px / 900.0,
		0.0, 1.0)
	_rebuild_deform_surface(q)


func _validate_obstacle(ob: Dictionary) -> Dictionary:
	# Reject malformed footprints so a bad caller degrades to the plain
	# gaussian dent instead of erroring mid-loop.
	if ob.is_empty():
		return {}
	if not ob.has("center"):
		return {}
	var kind := String(ob.get("kind", ""))
	if kind == "circle":
		if not ob.has("radius"):
			return {}
		if not (ob["center"] is Vector2):
			return {}
		if float(ob["radius"]) <= 0.0:
			return {}
		return {"kind": "circle", "center": ob["center"],
			"radius": float(ob["radius"]),
			"wrap": clampf(float(ob.get("wrap", 0.75)), 0.0, 1.0)}
	if kind == "obb":
		if not ob.has("half"):
			return {}
		if not (ob["center"] is Vector2) or not (ob["half"] is Vector2):
			return {}
		var half: Vector2 = ob["half"]
		if half.x <= 0.0 or half.y <= 0.0:
			return {}
		return {"kind": "obb", "center": ob["center"], "half": half,
			"angle": float(ob.get("angle", 0.0)),
			"wrap": clampf(float(ob.get("wrap", 0.75)), 0.0, 1.0)}
	return {}


func _find_quad(src: Sprite2D) -> Dictionary:
	for q in _quads:
		if q["src"] == src and is_instance_valid(q["src"]):
			return q
	return {}


func _build_deform_mesh(q: Dictionary, tex: Texture2D,
		subdiv: Vector2i) -> void:
	var w := tex.get_size()
	var nx := clampi(int(subdiv.x), 4, 32)
	var ny := clampi(int(subdiv.y), 4, 32)
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()
	for j in range(ny + 1):
		var v := float(j) / float(ny)
		for i in range(nx + 1):
			var u := float(i) / float(nx)
			verts.append(Vector3((u - 0.5) * w.x, (0.5 - v) * w.y, 0.0))
			normals.append(Vector3(0.0, 0.0, 1.0))
			uvs.append(Vector2(u, v))
	for j in range(ny):
		for i in range(nx):
			var a := j * (nx + 1) + i
			var b := a + 1
			var c := a + nx + 1
			var d := c + 1
			idx.append_array(PackedInt32Array([a, c, b, b, c, d]))
	q["grid"] = Vector2i(nx, ny)
	q["base"] = verts.duplicate()
	q["cur"] = verts.duplicate()
	var zero := PackedVector2Array()
	zero.resize(verts.size())
	q["push"] = zero
	q["nrm"] = normals
	q["uv"] = uvs
	q["idx"] = idx
	q["tex_size"] = w
	q["dmg"] = 0.0
	_rebuild_deform_surface(q)


func _rebuild_deform_surface(q: Dictionary) -> void:
	var mi: MeshInstance3D = q["mesh"]
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = q["cur"]
	arr[Mesh.ARRAY_NORMAL] = q["nrm"]
	arr[Mesh.ARRAY_TEX_UV] = q["uv"]
	arr[Mesh.ARRAY_INDEX] = q["idx"]
	var am := mi.mesh
	if not (am is ArrayMesh):
		am = ArrayMesh.new()
		mi.mesh = am
	else:
		(am as ArrayMesh).clear_surfaces()
	(mi.mesh as ArrayMesh).add_surface_from_arrays(
		Mesh.PRIMITIVE_TRIANGLES, arr)


func _eff_z(n: CanvasItem) -> float:
	# Effective z_index walking up while each level is z_relative.
	var z := 0.0
	var cur: CanvasItem = n
	while cur != null:
		z += float(cur.z_index)
		if not cur.z_as_relative:
			break
		var par := cur.get_parent()
		if par == null or (par != source and not source.is_ancestor_of(par)):
			break
		cur = par as CanvasItem
		if cur == null:
			break
	return z
