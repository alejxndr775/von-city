class_name PlacedDynamite
extends Node2D
## Placeable dynamite stick: sits on the ground with a 4-second fuse, then
## explodes — damaging people by proximity — and leaves a persistent ash mark.
## Any blast inside BLAST_RADIUS detonates the stick at once (chain reaction),
## regardless of remaining fuse time.
##
## The player places one with the dynamite weapon (see player.gd
## _place_dynamite); the old lobbed dynamite bullet is retired for the player.
## Gameplay is 2D; the visible stick / blast / ash are flat lit quads in the
## 3D world under City3D (see fx_3d.gd), so towers occlude them and the
## sun/moon/shadow/streetlight passes shade them. A 2D Sprite2D fallback is
## kept for headless parses where no 3D FX root exists.
##
## Damage model: linear falloff with distance inside BLAST_RADIUS. Point blank
## deals MAX_DAMAGE (a kill for the 10-HP player/pedestrian), the rim deals a
## scratch. Pedestrians take float damage through receive_blast (no bullet
## scaling); the player takes ceiled int damage through harm(); traffic cars
## take a dent plus a radial shove; parked cars are knocked loose and shoved;
## knockable street furniture inside PROP_KNOCK_RADIUS topples away from the
## blast (City.knock_props_in_radius).

const Fx3D = preload("res://fx_3d.gd")
const CrashFX = preload("res://crash_fx.gd")
const VehicleAudio = preload("res://vehicle_audio.gd")

const TEX_PLACED: Texture2D = preload("res://assets/weapons/dynamite_placed.svg")
const TEX_BLAST: Texture2D = preload("res://assets/weapons/dynamite_explosion.svg")
const TEX_ASH: Texture2D = preload("res://assets/weapons/dynamite_ash.svg")

## Seconds from placement to detonation.
const FUSE_TIME := 4.0
## Blast flash linger before the ash is laid down: 1.5x faster than the
## previous 0.15 s pass (itself 40% snappier than the first 0.25 s pass).
const BLAST_SHOW_TIME := 0.1
## World radius of the blast (px). Beyond this nobody is hurt.
const BLAST_RADIUS := 1100.0
## Damage at the centre. 12 kills a 10-HP actor; the rim deals ~1.
const MAX_DAMAGE := 12.0
## Below this a car is too far to dent/shove.
const CAR_EFFECT_RADIUS := 1100.0
## Blast repulsion multiplier. The shove velocities (and the receiving cars'
## slide clamp, so the falloff is not flattened by their crash cap) are scaled
## by this, making the blast throw bodies six times as hard as the original
## dynamite. Keep the damage/shake arguments at their unscaled values.
const BLAST_PUSH_SCALE := 6.0
## Prop knock-down radius: knockable street furniture (streetlights, utility
## poles, upright panel signs — see prop.gd KNOCKABLE_IDS) within this radius
## topples away from the blast through City.knock_props_in_radius. Palms /
## avenue lamps have no fallen art and stay solid. Matches the damage crater
## and the car-shove zone, so the whole blast zone flattens its street
## furniture.
const PROP_KNOCK_RADIUS := BLAST_RADIUS
## Placed stick quad scale: the SVG is ~25 px, the world needs ~110 px.
const PLACED_SCALE := 4.5
## Blast quad scale: 1.25x the original 6.5 street-covering flash.
const BLAST_SCALE := 8.125
## Blast flash growth: the eased pop expands to this multiple of the base
## BLAST_SCALE size by the end of BLAST_SHOW_TIME.
const BLAST_POP_GROW := 2.2
## Ash quad scale: 220% of the 195x224 art, laid as a ground scorch patch.
const ASH_SCALE := 2.2
## Ash opacity: a translucent scorch film, not an opaque sticker.
const ASH_OPACITY := 0.3
## Ash rides above the sidewalk (SIDE_TOP 26) but below actor quads (70).
const ASH_Y := 30.0
## Each new scorch patch sits one step above the last, so coplanar ash quads
## never z-fight and newer blasts read in front of older ones. MAX_ASH steps
## still stay below the live stick and the actor quads.
const ASH_Y_STEP := 0.5
## Live stick height: above the whole ash stack so a freshly placed stick is
## never hidden under an old scorch mark, still below actor quads (70).
const PLACED_Y := 52.0
## Blast flash light: hot red-orange, felt on the surrounding street.
const BLAST_LIGHT_COLOR := Color(1.0, 0.22, 0.08)
const BLAST_LIGHT_ENERGY := 6.0
const BLAST_LIGHT_RANGE := 1700.0
## Cap persistent ash quads so a long demolition session cannot leak nodes.
const MAX_ASH := 40

static var _ash_count := 0

var _age := 0.0
var _exploded := false
var _blast_t := 0.0
var _holder: Node3D = null
var _placed_quad: MeshInstance3D = null
var _blast_quad: MeshInstance3D = null
var _blast_light: OmniLight3D = null
var _fallback: Sprite2D = null


## Drop a fused stick at `pos` (world space). Returns the node, or null when
## the parent cannot hold it.
static func spawn(parent: Node, pos: Vector2) -> PlacedDynamite:
	if parent == null:
		return null
	var d := PlacedDynamite.new()
	d.name = "PlacedDynamite"
	parent.add_child(d)
	d.global_position = pos
	d.add_to_group("placed_dynamite")
	return d


func _ready() -> void:
	_build_fallback()
	# Deferred so a spawn during tree setup (scene boot, map rebuild) never
	# hits "parent busy setting up children" inside Fx3D.root_for; the fuse
	# still ticks meanwhile and every holder touch null-guards.
	call_deferred("_build_holder")


func _exit_tree() -> void:
	# Mid-fuse teardown (scene change): drop the stick visuals. Ash holders
	# are already released (_holder == null) so persistent scorch marks stay.
	if _holder != null and is_instance_valid(_holder) \
			and not _holder.has_meta("dynamite_ash"):
		_holder.queue_free()
	_holder = null


func _physics_process(delta: float) -> void:
	if _exploded:
		_blast_t += delta
		if _blast_t >= BLAST_SHOW_TIME:
			_leave_ash()
		return
	_age += delta
	# Last-second fuse tick: hard blink so the imminent blast reads. (A plain
	# visible toggle: the stick material stays opaque, so a transparency pulse
	# would scissor-pop instead of fading.)
	if _placed_quad != null and is_instance_valid(_placed_quad):
		if _age > FUSE_TIME - 1.0:
			_placed_quad.visible = sin(_age * 28.0) > -0.2
		else:
			_placed_quad.visible = true
	if _age >= FUSE_TIME:
		_explode()


func _build_fallback() -> void:
	# 2D sprite shown only when no 3D FX root exists (headless / parse).
	_fallback = Sprite2D.new()
	_fallback.name = "Fallback"
	_fallback.texture = TEX_PLACED
	_fallback.scale = Vector2(PLACED_SCALE, PLACED_SCALE)
	# Above fallback ash (which stacks z 0..MAX_ASH) so a fresh stick never
	# hides under an old scorch mark.
	_fallback.z_index = MAX_ASH + 10
	add_child(_fallback)


func _flat_quad(tex: Texture2D, world_size: Vector2, lit: bool,
		fade: bool = false, additive: bool = false) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = world_size
	mi.mesh = quad
	var mat := Fx3D.sprite_material(tex)
	if not lit:
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	if additive:
		# Fireball reads as light, not paper: adds over the street instead
		# of alpha-covering it. Alpha still scales the addition, so the
		# _process fade keeps working.
		mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	if fade or additive:
		# Explicit alpha blend with a fresh opaque alpha: the flash fades by
		# animating albedo_color.a in _process. (GeometryInstance3D
		# transparency on an opaque material would scissor-pop, not fade.)
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		var c := mat.albedo_color
		c.a = 1.0
		mat.albedo_color = c
	mi.material_override = mat
	mi.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


func _build_holder() -> void:
	# Deferred from _ready so a spawn during tree setup never hits "parent
	# busy" inside Fx3D.root_for. Safe to call twice; the first holder wins.
	if _holder != null and is_instance_valid(_holder):
		return
	var root := Fx3D.root_for(self)
	if root == null:
		return
	if _fallback != null:
		_fallback.visible = false
	_holder = Node3D.new()
	_holder.name = "DynamiteFX"
	root.add_child(_holder)
	_sync_holder()
	# Live stick: small lit quad flat on the ground (skipped when the fuse
	# already fired before this deferred build ran). It sits above the whole
	# ash stack (PLACED_Y) so old scorch marks never hide a fresh stick.
	if not _exploded:
		var placed_size := TEX_PLACED.get_size() * PLACED_SCALE
		_placed_quad = _flat_quad(TEX_PLACED, placed_size, true)
		_placed_quad.position = Vector3(0.0, PLACED_Y, 0.0)
		_holder.add_child(_placed_quad)
	# Blast flash: hidden until detonation, floats above actors so it reads.
	# Additive fireball, alpha-blended from birth so the fade is smooth.
	var blast_size := TEX_BLAST.get_size() * BLAST_SCALE
	_blast_quad = _flat_quad(TEX_BLAST, blast_size, false, true, true)
	_blast_quad.position = Vector3(0.0, Fx3D.FX_Y, 0.0)
	_blast_quad.visible = _exploded
	# Late transparent: blends last, so the flash always reads over smoke and
	# trails sharing the pixel (depth still lets towers occlude it).
	var bmat0 := _blast_quad.material_override as StandardMaterial3D
	if bmat0 != null:
		bmat0.render_priority = 4
	_holder.add_child(_blast_quad)


func _sync_holder() -> void:
	if _holder == null or not is_instance_valid(_holder):
		return
	_holder.position = Vector3(global_position.x, 0.0, global_position.y)


## Linear proximity damage: MAX_DAMAGE at the centre, ~1 at the rim, 0 beyond.
static func blast_damage(dist: float) -> float:
	if dist >= BLAST_RADIUS:
		return 0.0
	var t := 1.0 - dist / BLAST_RADIUS
	return maxf(1.0, MAX_DAMAGE * t) if dist > 1.0 else MAX_DAMAGE


func _explode() -> void:
	if _exploded:
		return
	_exploded = true
	_blast_t = 0.0
	# The 3D holder builds deferred; make sure it exists before the flash.
	_build_holder()
	_sync_holder()
	# The stick is done: free its quad (not just hide) so no placed art can
	# ever share pixels with the flash — with an additive blast anything left
	# underneath would read through as a silhouette "over" the explosion.
	if _placed_quad != null and is_instance_valid(_placed_quad):
		_placed_quad.queue_free()
	_placed_quad = null
	if _blast_quad != null and is_instance_valid(_blast_quad):
		_blast_quad.visible = true
		_blast_quad.scale = Vector3.ONE
		_set_blast_alpha(1.0)
	# Hot red flash light on the street: full energy now, faded out in
	# _process over BLAST_SHOW_TIME, freed with the blast quad.
	if _holder != null and is_instance_valid(_holder):
		_blast_light = OmniLight3D.new()
		_blast_light.name = "BlastFlash"
		_blast_light.light_color = BLAST_LIGHT_COLOR
		_blast_light.light_energy = BLAST_LIGHT_ENERGY
		_blast_light.omni_range = BLAST_LIGHT_RANGE
		_blast_light.shadow_enabled = false
		_blast_light.position = Vector3(0.0, Fx3D.FX_Y + 60.0, 0.0)
		_holder.add_child(_blast_light)
	if _fallback != null:
		_fallback.texture = TEX_BLAST
		_fallback.scale = Vector2(BLAST_SCALE, BLAST_SCALE)
		_fallback.modulate = Color(1, 1, 1, 1)
	_apply_damage()
	_play_boom()
	if is_inside_tree():
		CrashFX.spawn(get_parent(), global_position, 2500.0)


func _process(delta: float) -> void:
	# Violent eased pop: ease-out cubic expansion (most of the growth lands in
	# the first frames, so the same 0.25 s reads much quicker) with an
	# ease-in quad fade (holds bright, then snaps out), and the red light
	# dying on the fade curve.
	if not _exploded:
		return
	var t := clampf(_blast_t / maxf(BLAST_SHOW_TIME, 0.001), 0.0, 1.0)
	var pop := 1.0 - pow(1.0 - t, 3.0)
	var fade := t * t
	if _blast_quad != null and is_instance_valid(_blast_quad) \
			and _blast_quad.visible:
		var grow := lerpf(1.0, BLAST_POP_GROW, pop)
		_blast_quad.scale = Vector3(grow, grow, grow)
		_set_blast_alpha(1.0 - fade)
	if _blast_light != null and is_instance_valid(_blast_light):
		_blast_light.light_energy = BLAST_LIGHT_ENERGY * (1.0 - fade)
	if _fallback != null and _fallback.texture == TEX_BLAST:
		var c := _fallback.modulate
		_fallback.modulate = Color(c.r, c.g, c.b, 1.0 - fade)


## Blast flash opacity (the quad owns an alpha-blended material, see
## _flat_quad): 1 = full flash, 0 = gone.
func _set_blast_alpha(a: float) -> void:
	if _blast_quad == null or not is_instance_valid(_blast_quad):
		return
	var mat := _blast_quad.material_override as StandardMaterial3D
	if mat == null:
		return
	var c := mat.albedo_color
	c.a = clampf(a, 0.0, 1.0)
	mat.albedo_color = c


## Immediate detonation, regardless of fuse progress. Other blasts call this
## for a chain reaction (see _apply_damage); safe to call twice.
func detonate() -> void:
	if _exploded:
		return
	_explode()


func _apply_damage() -> void:
	if not is_inside_tree():
		return
	var tree := get_tree()
	if tree == null:
		return
	var origin := global_position
	# Loud boom: walkers outside the damage crater still learn the blast
	# position and run from it until far away (see hear_explosion).
	if tree != null:
		tree.call_group("pedestrian_manager", "hear_explosion", origin)
	# Chain reaction: any other fused stick inside this blast goes off at
	# once, regardless of its remaining fuse time. Guarded by _exploded so
	# the cascade cannot ping-pong back.
	for n in tree.get_nodes_in_group("placed_dynamite"):
		if n == self:
			continue
		var other := n as Node2D
		if other == null or not is_instance_valid(other):
			continue
		if origin.distance_to((other as Node2D).global_position) >= BLAST_RADIUS:
			continue
		if other.has_method("detonate"):
			other.call("detonate")
	# Walkers: float damage by proximity; receive_blast owns the bravery answer
	# (flee / brawl / shoot back), mirroring a bullet hit.
	for n in tree.get_nodes_in_group("pedestrians"):
		var ped := n as Node2D
		if ped == null or not is_instance_valid(ped):
			continue
		if ped.has_method("is_dead") and bool(ped.call("is_dead")):
			continue
		var d := origin.distance_to((ped as Node2D).global_position)
		var dmg := blast_damage(d)
		if dmg <= 0.0:
			continue
		var dir := (ped as Node2D).global_position - origin
		if dir.length_squared() < 1.0:
			dir = Vector2.RIGHT
		else:
			dir = dir.normalized()
		if ped.has_method("receive_blast"):
			ped.call("receive_blast", (ped as Node2D).global_position, dir, dmg,
				origin)
		elif ped.has_method("receive_bullet"):
			ped.call("receive_bullet", (ped as Node2D).global_position, dir,
				dmg / 2.0)
	# Player (on foot): ceiled int damage through harm(), plus shake by range.
	var scene: Node = tree.current_scene
	var player: Node2D = null
	if scene != null:
		player = scene.get_node_or_null("Player") as Node2D
	if player == null:
		player = tree.get_first_node_in_group("player") as Node2D
	if player != null and is_instance_valid(player) \
			and player.has_method("harm") \
			and not bool(player.get("is_dead")):
		# Riding actors are shielded by their car body: the car takes the hit.
		var riding := false
		if player.has_method("is_in_car"):
			riding = bool(player.call("is_in_car"))
		if not riding:
			var pd := origin.distance_to((player as Node2D).global_position)
			var pdmg := blast_damage(pd)
			if pdmg > 0.0:
				var pdir := (player as Node2D).global_position - origin
				if pdir.length_squared() < 1.0:
					pdir = Vector2.RIGHT
				else:
					pdir = pdir.normalized()
				player.call("harm", int(ceil(pdmg)), pdir)
				if player.has_method("add_screen_shake"):
					var shake := clampf(1.0 - pd / BLAST_RADIUS, 0.0, 1.0)
					player.call("add_screen_shake", shake)
	# Traffic cars: dent the panel and shove the body away from the blast.
	for n in tree.get_nodes_in_group("traffic_cars"):
		var car := n as Node2D
		if car == null or not is_instance_valid(car):
			continue
		var cd := origin.distance_to((car as Node2D).global_position)
		if cd > CAR_EFFECT_RADIUS:
			continue
		var away := (car as Node2D).global_position - origin
		if away.length_squared() < 1.0:
			away = Vector2.RIGHT
		else:
			away = away.normalized()
		var strength := clampf(1.0 - cd / CAR_EFFECT_RADIUS, 0.15, 1.0) * 3.0
		var push_speed := lerpf(2200.0, 500.0, cd / CAR_EFFECT_RADIUS)
		if car.has_method("receive_bullet_impact"):
			car.call("receive_bullet_impact", (car as Node2D).global_position,
				strength, away)
		if car.has_method("receive_crash_impulse"):
			# The velocity is scaled (repulsion); the impact argument stays at
			# the base speed so the blast's dent/shake are unchanged.
			car.call("receive_crash_impulse",
				away * push_speed * BLAST_PUSH_SCALE,
				(car as Node2D).global_position, push_speed, self,
				2200.0 * BLAST_PUSH_SCALE, 3960.0 * BLAST_PUSH_SCALE)
	# Parked cars: loose ones take the same shove through their rigid-body
	# hit entry point; static curb slots are knocked loose (City converts
	# the slot to a physics car) with a radial shove away from the blast.
	for n in tree.get_nodes_in_group("parked_cars"):
		var loose := n as Node2D
		if loose == null or not is_instance_valid(loose):
			continue
		var ld := origin.distance_to((loose as Node2D).global_position)
		if ld > CAR_EFFECT_RADIUS:
			continue
		var ldir := (loose as Node2D).global_position - origin
		if ldir.length_squared() < 1.0:
			ldir = Vector2.RIGHT
		else:
			ldir = ldir.normalized()
		if loose.has_method("receive_bullet_impact"):
			# Loose parked cars dent like traffic cars (see parked_car.gd).
			var dint := clampf(1.0 - ld / CAR_EFFECT_RADIUS, 0.15, 1.0) * 3.0
			loose.call("receive_bullet_impact",
				(loose as Node2D).global_position, dint, ldir)
		if loose.has_method("receive_car_hit"):
			# Arg order matches parked_car.receive_car_hit(_from_pos, car_vel):
			# the position is the contact, the direction*strength is the shove.
			loose.call("receive_car_hit",
				(loose as Node2D).global_position,
				ldir * lerpf(2000.0, 400.0, ld / CAR_EFFECT_RADIUS)
					* BLAST_PUSH_SCALE,
				900.0 * BLAST_PUSH_SCALE)
		elif loose.has_meta("spot_index"):
			var holder := loose.get_parent()
			if holder != null and holder.has_method("knock_parked_car"):
				var push := ldir * lerpf(2200.0, 500.0,
					ld / CAR_EFFECT_RADIUS) * BLAST_PUSH_SCALE
				holder.call("knock_parked_car",
					int(loose.get_meta("spot_index")), push,
					(loose as Node2D).global_position, null, push.length())
	# Props: knockable street furniture inside the crater topples away from
	# the epicenter (City.knock_props_in_radius reuses the car knock_over path:
	# the 2D footprint retires and City3D swaps in the fallen art). Palms /
	# avenue lamps have no fallen version and stay solid.
	var city: Node = null
	var par := get_parent()
	if par != null:
		city = par.get_node_or_null("City")
	if city == null and scene != null:
		city = scene.get_node_or_null("City")
	if city != null and is_instance_valid(city) \
			and city.has_method("knock_props_in_radius"):
		city.call("knock_props_in_radius", origin, PROP_KNOCK_RADIUS)


func _play_boom() -> void:
	# One-shot heavy impact voice (no imported recording): the top severity
	# class on masonry reads as a detonation at full gain.
	if not is_inside_tree():
		return
	var variant := randi() % VehicleAudio.impact_variant_count()
	var stream: AudioStream = VehicleAudio.impact_stream(
		VehicleAudio.impact_class_count() - 1, variant,
		VehicleAudio.IMPACT_SURFACE_MASONRY)
	var p := AudioStreamPlayer2D.new()
	p.name = "DynamiteBoom"
	p.stream = stream
	p.bus = VehicleAudio.ensure_impact_bus()
	p.volume_db = 4.0
	p.max_distance = 9000.0
	p.attenuation = 1.1
	add_child(p)
	p.global_position = global_position
	p.play()
	# Free the voice after the tail. Weakref-safe: the stick may be gone first.
	var self_ref: WeakRef = weakref(self)
	var player_ref: WeakRef = weakref(p)
	get_tree().create_timer(3.0).timeout.connect(
		func() -> void:
			var pl: Node = player_ref.get_ref()
			if pl != null:
				pl.queue_free()
			var slf: Node = self_ref.get_ref()
			if slf == null:
				return)


func _leave_ash() -> void:
	# Swap the flash for the persistent scorch patch, then retire the logic
	# node. The ash quad lives on inside the FX-root holder (which outlives
	# this node since it is parented to the root, not to us); the 2D fallback
	# path keeps the ash sprite on this node instead.
	_sync_holder()
	if _blast_quad != null and is_instance_valid(_blast_quad):
		_blast_quad.queue_free()
	_blast_quad = null
	if _blast_light != null and is_instance_valid(_blast_light):
		_blast_light.queue_free()
	_blast_light = null
	if _placed_quad != null and is_instance_valid(_placed_quad):
		_placed_quad.queue_free()
	_placed_quad = null
	if _holder != null and is_instance_valid(_holder):
		var ash_size := TEX_ASH.get_size() * ASH_SCALE
		var ash := _flat_quad(TEX_ASH, ash_size, true)
		ash.name = "Ash"
		# Newer scorch sits one step above older scorch (never coplanar, so
		# no z-fighting and no inverted front/back), still below the live
		# stick height so placed dynamite always reads on top of old ash.
		ash.position = Vector3(0.0, ASH_Y + float(_ash_count) * ASH_Y_STEP, 0.0)
		ash.rotation_degrees = Vector3(-90.0, randf() * 360.0, 0.0)
		# Translucent scorch film (ASH_OPACITY), not an opaque sticker.
		var ash_mat := ash.material_override as StandardMaterial3D
		if ash_mat != null:
			ash_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			var ac := ash_mat.albedo_color
			ac.a = ASH_OPACITY
			ash_mat.albedo_color = ac
		_holder.add_child(ash)
		_holder.set_meta("dynamite_ash", true)
		_ash_count += 1
		if _ash_count > MAX_ASH:
			_free_oldest_ash(Fx3D.root_for(self))
		_holder = null
		if _fallback != null:
			_fallback.queue_free()
			_fallback = null
		remove_from_group("placed_dynamite")
		set_physics_process(false)
		set_process(false)
		queue_free()
		return
	if _fallback != null:
		_fallback.texture = TEX_ASH
		_fallback.scale = Vector2(ASH_SCALE, ASH_SCALE)
		_fallback.modulate = Color(1, 1, 1, ASH_OPACITY)
		_fallback.z_index = mini(_ash_count, MAX_ASH)
		_fallback.visible = true
		_fallback.show_behind_parent = false
		_ash_count += 1
	remove_from_group("placed_dynamite")
	set_physics_process(false)
	set_process(false)
	# No 3D holder (headless): this node stays alive as the ash marker.


func _free_oldest_ash(root: Node3D) -> void:
	if root == null:
		_ash_count = 0
		return
	for c in root.get_children():
		if c is Node3D and (c as Node3D).has_meta("dynamite_ash"):
			(c as Node3D).queue_free()
			_ash_count -= 1
			return
