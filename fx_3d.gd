extends RefCounted
## Shared helpers for short-lived world FX that should look like part of the
## 3D scene while the gameplay that drives them stays 2D.
##
## Bullets, their smoke trails/impacts and crash bursts used to be CanvasItems
## (z 50) drawn over the whole 3D viewport. A 2D canvas is always composited
## after the 3D render, so a tracer painted over tower roofs and the smoke
## never took the sun/moon, building shadows or the night streetlight /
## headlight pools; the old FxLight value was a flat hand-picked tint standing
## in for real lighting. They now live in the 3D world as the project's
## "2D layer in 3D" (see ActorMirror3D / SkidMarks): flat textured quads and
## CPU particles under City3D, at a low world height. Depth testing then puts
## buildings in front of shots, and the lit standard materials receive the
## same sun/moon and local lights as the rest of the city.
##
## Mapping follows the project convention (top-down camera): 2D (x, y) ->
## 3D (x, FX_Y, y). Quads and emitters are rotated -90 deg about X so they lie
## flat with the texture reading the same from above, exactly like an actor
## twin's sprite quad.
##
## Preloaded as `const Fx3D = preload("res://fx_3d.gd")`, like CityLayout /
## FxLight before it, so static state also resolves in headless parse checks.

## Every FX node hangs off one identity-transform holder under City3D.
const ROOT_GROUP := "fx_3d_root"
## Above the actor quads (ActorMirror3D base_y 70, head rim at 82.5) so a
## tracer and its smoke still read over cars and pedestrians, but far below
## the tower roofs, which is what makes a building occlude the shot.
const FX_Y := 96.0
## Soft round puff texture is 32x32 (see bullet.gd smoke_texture / crash_fx.gd
## puff_texture); the particle systems scale this shared quad.
const PUFF_PX := 32.0

static var _puff_quad: QuadMesh = null


## World-space holder for transient FX. Looks for the shared root first (one
## per scene), then creates it under City3D. Returns null outside the tree
## (headless probes), so callers degrade to gameplay-only.
static func root_for(ctx: Node) -> Node3D:
	if ctx == null or not ctx.is_inside_tree():
		return null
	var tree := ctx.get_tree()
	var root := tree.get_first_node_in_group(ROOT_GROUP) as Node3D
	if root != null and is_instance_valid(root):
		return root
	var city := _find_city3d(ctx)
	root = Node3D.new()
	root.name = "Fx3D"
	root.add_to_group(ROOT_GROUP)
	# Stored in world coordinates; ignore any parent transform on the holder.
	root.top_level = true
	if city != null:
		city.add_child(root)
	else:
		tree.root.add_child(root)
	return root


static func _find_city3d(ctx: Node) -> Node3D:
	var n: Node = ctx
	while n != null:
		var c := n.get_node_or_null("City3D")
		if c is Node3D:
			return c as Node3D
		n = n.get_parent()
	return null


## Shared unit puff mesh, sized in texture pixels so CPUParticles3D's
## scale_amount keeps the old 2D particle sizes.
static func puff_mesh() -> QuadMesh:
	if _puff_quad == null:
		_puff_quad = QuadMesh.new()
		_puff_quad.size = Vector2(PUFF_PX, PUFF_PX)
	return _puff_quad


## Lit, alpha-blended sprite quad (bullet tracer).
static func sprite_material(tex: Texture2D) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	mat.albedo_texture = tex
	mat.albedo_color = Color.WHITE
	mat.roughness = 1.0
	mat.metallic = 0.0
	mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	return mat


## Particle material. `additive` keeps the hot muzzle/crash flash unshaded and
## additive (it should stay bright at night); everything else is lit so smoke
## and chips pick up the time of day and local lights. The color ramp reaches
## the material through the mesh's vertex/instance color, which only shows
## when vertex_color_use_as_albedo is enabled.
static func particle_material(tex: Texture2D, additive: bool) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED if additive \
		else BaseMaterial3D.SHADING_MODE_PER_PIXEL
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if additive \
		else BaseMaterial3D.BLEND_MODE_MIX
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	mat.albedo_texture = tex
	mat.albedo_color = Color.WHITE
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 1.0
	mat.metallic = 0.0
	mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	return mat
