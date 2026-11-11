shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Grass background: the old flat albedo with slight world-space grain,
// aggregate-like speckles (as on the road), faint mowing bands + blade
// strokes, and exactly 10% extra saturation (luma-mix), so close-ups
// read as lawn instead of a solid fill. Same smooth value-noise family
// as the road shader, so nothing aliases when minified.

varying vec2 world_xz;

// Base lawn color (matches the previous flat albedo).
uniform vec3 grass_base = vec3(0.25, 0.46, 0.22);

void vertex() {
	world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
}

float hash21(vec2 p) {
	// Precision-safe for large world coords (see road shader).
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
	vec2 w = world_xz;

	// Slight noise: broad patchiness + fine grain, kept subtle.
	float patch = vnoise(w * 0.004 + vec2(3.7, 9.2));
	float grain = vnoise(w * 0.03 + vec2(8.1, 1.4));
	float micro = vnoise(w * 0.12 + vec2(5.5, 12.9));

	vec3 col = grass_base;
	col *= 1.0 + (patch - 0.5) * 0.08;
	col *= 1.0 + (grain - 0.5) * 0.06;
	col *= 1.0 + (micro - 0.5) * 0.03;

	// Aggregate-like speckles (as on the road): sparse light/dark
	// picks that read as texture, not noise.
	float speck_a = vnoise(w * 0.22 + vec2(11.3, 6.7));
	float speck_b = vnoise(w * 0.22 + vec2(2.9, 14.1));
	float bright_speck = smoothstep(0.72, 0.92, speck_a * 0.6 + micro * 0.4);
	float dark_speck = smoothstep(0.28, 0.08, speck_b * 0.6 + micro * 0.4);
	col = mix(col, grass_base * 1.25, bright_speck * 0.35);
	col = mix(col, grass_base * 0.70, dark_speck * 0.35);

	// Faint lines: wide mowing bands + fine combed blade strokes.
	// Each runs along its own fixed pseudo-random direction instead
	// of axis-aligned, so the striations read as organic growth.
	// (Rotation keeps the noise scale intact and stays seamless,
	// since it is just a linear re-mapping of world coords.)
	vec2 band_d = vec2(0.974, 0.225); // ~13 deg
	vec2 band_p = vec2(dot(w, band_d), dot(w, vec2(-band_d.y, band_d.x)));
	float bands = vnoise(vec2(band_p.x * 0.0011, band_p.y * 0.00015) + vec2(7.7, 3.3));
	col *= 1.0 + (bands - 0.5) * 0.05;
	vec2 blade_d = vec2(0.799, 0.602); // ~37 deg
	vec2 blade_p = vec2(dot(w, blade_d), dot(w, vec2(-blade_d.y, blade_d.x)));
	float blades = vnoise(vec2(blade_p.x * 0.045, blade_p.y * 0.35) + vec2(1.2, 9.8));
	col *= 1.0 + (blades - 0.5) * 0.05;

	// Exactly 10% more saturated than the flat color above.
	float luma = dot(col, vec3(0.2126, 0.7152, 0.0722));
	col = mix(vec3(luma), col, 1.1);

	ALBEDO = col;
	ROUGHNESS = 0.9;
	SPECULAR = 0.5;
}
