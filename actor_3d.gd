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

@export var source: Node2D
@export var base_y := 70.0
@export var step := 2.5

var _pivots: Array = [] # {src: Node2D, dst: Node3D}
var _quads: Array = [] # {src: Sprite2D, hold: Node3D, mesh: MeshInstance3D, mat: StandardMaterial3D, last_tex: Texture2D, deform: bool, grid: Vector2i, base: PackedVector3Array, cur: PackedVector3Array, push: PackedVector2Array, nrm: PackedVector3Array, uv: PackedVector2Array, idx: PackedInt32Array, tex_size: Vector2, dmg: float}


func _ready() -> void:
	if source == null:
		push_warning("ActorMirror3D: no source assigned")
		return
	# Hide the 2D rendering only; children keep their local visible/modulate
	# state, which is what we mirror each frame.
	source.modulate = Color(1, 1, 1, 0)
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
		var mi := MeshInstance3D.new()
		mi.name = "Quad"
		mi.material_override = mat
		if is_flash:
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		else:
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		mi.rotation_degrees = Vector3(-90, 0, 0) # lie flat, texture-up = screen-up
		hold.add_child(mi)
		_quads.append({"src": n, "hold": hold, "mesh": mi, "mat": mat, "last_tex": null})
	elif n is Node2D and not (n is Camera2D) and not (n is CollisionShape2D) and not (n is AudioStreamPlayer2D):
		var piv := Node3D.new()
		piv.name = n.name
		dst_parent.add_child(piv)
		_pivots.append({"src": n, "dst": piv})
		for c in (n as Node2D).get_children():
			_mirror_node(c, piv)
	# Anything else (collision shapes, cameras, audio): no visual twin.


func _process(_delta: float) -> void:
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
