shader_type spatial;
// Stylized edge light for the mirrored 2D actor sprites (player, traffic
// cars, REDNECK pedestrians) and the batched stacked prop slices (palms,
// avenue lamps, streetlights). Adds a soft rim on the *inside* of the sprite
// silhouette, tinted by the dominant scene light so the outline reads warm at
// noon, orange at dusk and cool blue under moonlight.
//
// The rim is directional: each light's contribution is weighted by how much
// that ring direction faces the light's side of the sprite, so the outline
// glows on the sun-facing side (a flat top-down quad has one normal, so a
// plain Fresnel rim would be uniform). The key light also carries a per-actor
// visibility probe (ActorMirror3D raycasts toward the sun against the tower
// colliders): a sprite in a building shadow gets no key rim at all. Up to two
// nearby local lights (car headlights, street lamps) add their own coloured
// lobe, so an actor lit from below by headlights reads warm on that side even
// after dark.
//
// ActorMirror3D assigns this as the `next_pass` of each quad's lit
// StandardMaterial3D; City3D does the same for the batched flat prop
// materials (city_3d.gd `_prop_mat`). The base pass (sun shadows, car tint,
// alpha scissor) is untouched and only an additive glow is layered on top.
// Palm trunks are low-poly cylinders now, so they carry no sprite rim at all:
// their facets are lit by the regular sun/moon lights instead.
// The sprite's own alpha makes the rim,
// so it follows animated frames, flips and the dented car mesh automatically.
// The glow stays inside the sprite: transparent pixels are discarded and
// every sample is alpha, never albedo, so paint colour does not affect the
// outline.
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled;

// Same texture as the base sprite pass (set by ActorMirror3D per quad).
uniform sampler2D sprite_tex : source_color, filter_linear, repeat_disable;
// Texture size in pixels, so the blur width can be expressed in texels.
uniform vec2 tex_size = vec2(1.0);
// Inner glow band width in texels (set relative to each sprite's size).
uniform float width_px : hint_range(0.5, 16.0) = 4.5;
// 0 = tighter, harder rim; 1 = wide, heavily blurred rim.
uniform float softness : hint_range(0.0, 1.0) = 0.6;

// Key light (sun by day, moon by night). key_dir points *towards* the light
// in world space; key_vis is the actor's shadow probe (0 = behind a tower,
// 1 = in the open) so a shadowed sprite shows no key rim. Batched prop
// materials leave it at 1.0: their shared material cannot probe per slice.
uniform vec3 key_dir = vec3(0.0, 0.9, 0.42);
// Current key-light colour (sun, moon or the warm fill at dusk).
uniform vec4 key_color : source_color = vec4(1.0, 0.96, 0.90, 1.0);
// Overall glow brightness (lowered at night so it does not fight the dark).
uniform float key_strength : hint_range(0.0, 2.0) = 0.42;
uniform float key_vis : hint_range(0.0, 1.0) = 1.0;

// The two strongest local emitters near the actor (headlights / street lamps).
// dirs point towards the light in world space; strengths are the distance and
// cone falloff ActorMirror3D already computed (0 = slot unused).
uniform vec3 local_dir_a = vec3(0.0);
uniform vec4 local_color_a : source_color = vec4(0.0, 0.0, 0.0, 1.0);
uniform float local_strength_a : hint_range(0.0, 2.0) = 0.0;
uniform vec3 local_dir_b = vec3(0.0);
uniform vec4 local_color_b : source_color = vec4(0.0, 0.0, 0.0, 1.0);
uniform float local_strength_b : hint_range(0.0, 2.0) = 0.0;

// Damage feedback (ActorMirror3D.hurt_flash): a short additive red fill over
// the whole sprite silhouette, not just the rim. It uses the sprite alpha, so
// the fill follows flips, weapon swaps and dented car meshes for free, and it
// stays zero for props and un-flashed actors.
uniform vec4 hurt_color : source_color = vec4(1.0, 0.06, 0.05, 1.0);
uniform float hurt_strength : hint_range(0.0, 2.0) = 0.0;

// Project a world-space direction onto the sprite's texture plane. The quad
// lies flat: model +X is texture +U and model +Y is texture-up, while UV v
// runs down, hence the negated Y component. Falls back to zero (an even,
// faint rim) when the light is straight overhead, where there is no side.
// MODEL_MATRIX is read in fragment() and passed in: Godot's shader language
// does not expose fragment built-ins inside user functions.
vec2 light_side(vec3 wdir, vec3 ax, vec3 ay) {
	ax /= max(length(ax), 0.00001);
	ay /= max(length(ay), 0.00001);
	vec2 d = vec2(dot(wdir, ax), -dot(wdir, ay));
	float l = length(d);
	if (l < 0.00001) {
		return vec2(0.0);
	}
	return d / l;
}

// Broad half-lobe: full on the light-facing side and feathering just past
// the perpendicular so the rim wraps the shoulder a little instead of
// stopping hard at the middle of the sprite.
float side_lobe(vec2 dir, vec2 side) {
	return smoothstep(-0.35, 1.0, dot(dir, side));
}

void fragment() {
	vec2 uv = UV;
	vec2 texel = 1.0 / max(tex_size, vec2(1.0));
	float own = texture(sprite_tex, uv).a;
	if (own <= 0.45) {
		discard;
	}
	vec2 side_key = light_side(key_dir, MODEL_MATRIX[0].xyz, MODEL_MATRIX[1].xyz);
	vec2 side_a = light_side(local_dir_a, MODEL_MATRIX[0].xyz, MODEL_MATRIX[1].xyz);
	vec2 side_b = light_side(local_dir_b, MODEL_MATRIX[0].xyz, MODEL_MATRIX[1].xyz);
	// Two concentric 6-tap alpha rings. The outer ring finds the silhouette
	// edge; the half-width inner ring softens the falloff, which is the
	// "blurred outline" read. Costs 12 taps per fragment and only runs on
	// visible sprite/prop fragments. Each light's share of the edge is
	// weighted by its directional lobe; normalising by the total keeps the
	// rim at full strength on the lit side instead of fading it overall.
	float band_total = 0.0;
	float band_key = 0.0;
	float band_a = 0.0;
	float band_b = 0.0;
	for (int i = 0; i < 6; i++) {
		float a = float(i) * TAU / 6.0;
		vec2 dir = vec2(cos(a), sin(a));
		float outer = texture(sprite_tex, uv + dir * width_px * texel).a;
		float inner = texture(sprite_tex, uv + dir * (width_px * 0.45) * texel).a;
		float band = (1.0 - outer) * 0.7 + (1.0 - inner) * 0.3;
		band_total += band;
		band_key += band * side_lobe(dir, side_key);
		band_a += band * side_lobe(dir, side_a);
		band_b += band * side_lobe(dir, side_b);
	}
	float inv = 1.0 / max(band_total, 0.0001);
	// Fade out away from the silhouette so no glow reaches the sprite middle.
	float edge_fade = smoothstep(0.0, 0.35, band_total);
	float sharp = mix(1.7, 0.55, softness);
	float rim_key = pow(clamp(band_key * inv, 0.0, 1.0), sharp) * edge_fade;
	float rim_a = pow(clamp(band_a * inv, 0.0, 1.0), sharp) * edge_fade;
	float rim_b = pow(clamp(band_b * inv, 0.0, 1.0), sharp) * edge_fade;
	// Fade in at the base pass's alpha-scissor edge (0.5) so the additive
	// pass adds no colour fringe outside the visible sprite.
	float body = smoothstep(0.45, 0.85, own);
	// Additive: ALBEDO is the summed light, ALPHA fades it into the sprite
	// edge. key_vis zeroes the key rim inside a tower shadow; local lights
	// are independent (headlights are unshadowed in this renderer).
	vec3 add = key_color.rgb * key_color.a * (rim_key * key_strength * key_vis)
		+ local_color_a.rgb * local_color_a.a * (rim_a * local_strength_a)
		+ local_color_b.rgb * local_color_b.a * (rim_b * local_strength_b)
		+ hurt_color.rgb * hurt_color.a * (hurt_strength * body);
	ALBEDO = add;
	ALPHA = body;
}
