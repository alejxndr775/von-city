shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Beach sand: warm base with world-space grain, shell speckles, soft
// patchiness and faint wind-ripple bands, so close-ups read as sand
// instead of a solid fill. Same smooth value-noise family as the grass
// and road shaders, so nothing aliases when minified.

varying vec2 world_xz;

uniform vec3 sand_base = vec3(0.76, 0.70, 0.50);
uniform vec3 sand_dark = vec3(0.55, 0.48, 0.34);
uniform vec3 sand_light = vec3(0.92, 0.87, 0.72);

// Procedural detail budget (quality.gd `shader_detail`); see road_asphalt.
uniform int detail_level = 2;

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

	// Broad tonal patches (damp vs dry sand) + medium mottling.
	float patch = vnoise(w * 0.0016 + vec2(5.2, 1.7));
	float mottle = detail_level >= 2 ? vnoise(w * 0.011 + vec2(9.4, 3.3)) : patch;
	// Fine grain down to a few px.
	float grain = vnoise(w * 0.045 + vec2(2.6, 8.8));
	float micro = detail_level >= 2 ? vnoise(w * 0.16 + vec2(7.1, 4.9)) : grain;

	vec3 col = sand_base;
	col *= 1.0 + (patch - 0.5) * 0.14;
	col *= 1.0 + (mottle - 0.5) * 0.10;
	col *= 1.0 + (grain - 0.5) * 0.08;
	col *= 1.0 + (micro - 0.5) * 0.05;

	// Sparse shell / pebble speckles: bright flecks + dark pits.
	float speck;
	float speck_b;
	if (detail_level >= 2) {
		speck = vnoise(w * 0.09 + vec2(12.3, 6.1));
		speck_b = vnoise(w * 0.09 + vec2(4.7, 13.5));
	} else {
		speck = grain;
		speck_b = patch;
	}
	float bright = smoothstep(0.70, 0.92, speck * 0.6 + micro * 0.4);
	float dark = smoothstep(0.30, 0.08, speck_b * 0.6 + micro * 0.4);
	col = mix(col, sand_light, bright * 0.35);
	col = mix(col, sand_dark, dark * 0.35);

	// Faint wind ripples: long soft bands along a fixed direction.
	vec2 rip_d = vec2(0.866, 0.5); // ~30 deg
	vec2 rip_p = vec2(dot(w, rip_d), dot(w, vec2(-rip_d.y, rip_d.x)));
	float rip = detail_level >= 1
		? vnoise(vec2(rip_p.x * 0.02, rip_p.y * 0.002) + vec2(3.1, 8.4))
		: patch;
	col *= 1.0 + (rip - 0.5) * 0.07;

	ALBEDO = col;
	ROUGHNESS = 0.95;
	SPECULAR = 0.4;
}
