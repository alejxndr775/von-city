shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Worn verge outside raised sidewalks (EXTREME only): the packed-dirt lip and
// patchy dead/thin grass that fringes real curbs. Built by city_3d.gd as a
// wide band (outer edge ~130 px out, tucked under the slab lip) with UV2.x =
// across-verge 0 (slab edge) -> 1 (outer edge) and UV2.y = along-strip px.
// World-space noise breaks the band into blotchy bare-soil islands that thin
// outward into the lawn, plus scattered dry-leaf litter dense near the slab.
//
// The mesh is only emitted when QualitySettings.shader_detail >= 3, so this
// shader never runs on LOW/MEDIUM/HIGH (those tiers get a clean lawn with no
// verge geometry at all). detail_level is still honoured: < 3 discards.

varying vec2 world_xz;
varying vec2 verge_uv;

uniform int detail_level = 2;

// Packed soil directly against the concrete.
uniform vec3 dirt_dark = vec3(0.115, 0.088, 0.058);
uniform vec3 dirt_light = vec3(0.285, 0.225, 0.150);
// Sun-bleached thin grass between the soil islands.
uniform vec3 dry_grass = vec3(0.320, 0.300, 0.135);
uniform vec3 thin_green = vec3(0.155, 0.230, 0.070);
// Fallen leaf litter (dense near the slab, sparse outward).
uniform vec3 leaf_a = vec3(0.420, 0.200, 0.070);
uniform vec3 leaf_b = vec3(0.470, 0.320, 0.110);

void vertex() {
	world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
	verge_uv = UV2;
}

float hash21(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

void fragment() {
	if (detail_level < 3) {
		discard;
	}
	vec2 w = world_xz;
	float across = clamp(verge_uv.x, 0.0, 1.0);

	// Broad blotch fields (world-anchored so strips and corner bulbs agree).
	float blotch = vnoise(w * 0.018 + vec2(3.1, 9.4)) * 0.62
		+ vnoise(w * 0.055 + vec2(11.7, 4.2)) * 0.38;
	float grain = vnoise(w * 0.16 + vec2(7.3, 1.9));
	float fine = vnoise(w * 0.42 + vec2(2.2, 12.8));

	// Bare-soil cover: solid at the slab lip, breaking into islands outward.
	// The blotch threshold rises with `across` so dirt survives only in
	// patches past the midpoint and only as speckles at the far fringe.
	float cover_need = across * 0.78 + (blotch - 0.5) * 0.55 + (grain - 0.5) * 0.35;
	float bare = 1.0 - smoothstep(-0.08, 0.22, cover_need);
	// Second, smaller-scale breakup so even the solid lip has texture.
	float lump = vnoise(w * 0.30 + vec2(5.9, 15.1));
	bare *= 0.72 + lump * 0.28;

	vec3 soil = mix(dirt_dark, dirt_light,
		clamp(blotch * 0.7 + grain * 0.45 + fine * 0.15 - 0.15, 0.0, 1.0));
	// Packed lip reads a touch darker right against the concrete.
	soil *= 1.0 - (1.0 - smoothstep(0.0, 0.18, across)) * 0.18;

	// Thin lawn showing between the soil: yellowed near the slab, greener out.
	vec3 lawn = mix(dry_grass, thin_green,
		clamp(smoothstep(0.05, 0.9, across) * 0.75 + (grain - 0.5) * 0.5, 0.0, 1.0));
	lawn *= 0.9 + fine * 0.2;

	vec3 col = mix(lawn, soil, clamp(bare, 0.0, 1.0));

	// Dry-leaf litter: small elongated flecks, hash-placed per ~26 px cell,
	// denser in the inner half (photo shows leaves hugging the curb).
	vec2 cell = floor(w / 26.0);
	vec2 cell_rnd = vec2(hash21(cell + vec2(4.7, 1.3)), hash21(cell + vec2(9.1, 7.7)));
	float leaf_density = mix(0.30, 0.055, smoothstep(0.05, 0.85, across));
	float leaf_here = step(1.0 - leaf_density, cell_rnd.x);
	if (leaf_here > 0.5) {
		vec2 f = fract(w / 26.0) - 0.5;
		// Elongate along a pseudo-random leaf direction.
		float ang = cell_rnd.y * 6.2831853;
		vec2 ld = vec2(cos(ang), sin(ang));
		vec2 lp = vec2(dot(f, ld), dot(f, vec2(-ld.y, ld.x)));
		float leaf_mask = 1.0 - smoothstep(0.10, 0.22, length(lp * vec2(1.0, 2.6)));
		if (leaf_mask > 0.0) {
			vec3 leaf_col = mix(leaf_a, leaf_b, cell_rnd.y);
			leaf_col *= 0.9 + fine * 0.2;
			col = mix(col, leaf_col, leaf_mask);
			bare = max(bare, leaf_mask);
		}
	}

	// ragged outer edge: noisy cutoff melts the band into the lawn instead of
	// a visible straight seam. Inner half is always opaque.
	float edge_noise = (blotch - 0.5) * 0.55 + (grain - 0.5) * 0.30;
	float alpha = 1.0 - smoothstep(0.52, 0.98, across + edge_noise);
	alpha = max(alpha, bare * (1.0 - smoothstep(0.75, 1.0, across + edge_noise * 0.5)));
	ALPHA = alpha;
	ALPHA_SCISSOR_THRESHOLD = 0.5;

	float dither = hash21(FRAGCOORD.xy) - 0.5;
	ALBEDO = col + dither * (3.0 / 255.0);
	ROUGHNESS = 0.96;
	SPECULAR = 0.28;
}
