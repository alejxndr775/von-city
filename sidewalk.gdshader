shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Concrete sidewalk: warm grey base with world-space grain, aggregate
// speckles, soft patchiness and transverse segment joints, so close-ups
// read as poured concrete slabs instead of a flat fill. Same smooth
// value-noise family as the grass/sand/road shaders, so nothing aliases
// when minified. Grain reads world position (seamless across overlapping
// slabs); joints read UV2.y (along-strip px from _flat_strip) so they stay
// perpendicular to the road even through curves. Roof caps reuse this
// shader with show_joints=false for a joint-free pour.

varying vec2 world_xz;

// NOTE: uniforms below are LINEAR-space values (no source_color hint),
// so they must be much lower than the old sRGB flat tint to match it:
// 0.62 sRGB ~= 0.34 linear. (A linear 0.60 renders near-white under the
// sun + ambient, which is why the first pass blew out.)
uniform vec3 concrete_base = vec3(0.32, 0.32, 0.305);
uniform vec3 concrete_dark = vec3(0.20, 0.20, 0.19);
uniform vec3 concrete_light = vec3(0.45, 0.45, 0.435);

// Transverse segment joints (expansion grooves across the slab).
// Disabled by roof caps, which want a joint-free pour.
uniform bool show_joints = true;
uniform float joint_spacing = 520.0; // px along the strip per slab
uniform float joint_width = 14.0; // groove width in px
uniform float joint_darken = 0.18; // how much darker the groove reads vs slab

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

	// Broad tonal patches (weathering) + medium mottling.
	float patch = vnoise(w * 0.0016 + vec2(5.2, 1.7));
	float mottle = vnoise(w * 0.011 + vec2(9.4, 3.3));
	// Fine grain down to a few px.
	float grain = vnoise(w * 0.045 + vec2(2.6, 8.8));
	float micro = vnoise(w * 0.16 + vec2(7.1, 4.9));

	vec3 col = concrete_base;
	col *= 1.0 + (patch - 0.5) * 0.14;
	col *= 1.0 + (mottle - 0.5) * 0.10;
	col *= 1.0 + (grain - 0.5) * 0.08;
	col *= 1.0 + (micro - 0.5) * 0.05;

	// Sparse aggregate speckles: bright flecks + dark pits.
	float speck = vnoise(w * 0.09 + vec2(12.3, 6.1));
	float speck_b = vnoise(w * 0.09 + vec2(4.7, 13.5));
	float bright = smoothstep(0.70, 0.92, speck * 0.6 + micro * 0.4);
	float dark = smoothstep(0.30, 0.08, speck_b * 0.6 + micro * 0.4);
	col = mix(col, concrete_light, bright * 0.30);
	col = mix(col, concrete_dark, dark * 0.30);

	// Transverse segment joints: grooves across the slab every
	// joint_spacing px along the strip (UV2.y), with soft edges so
	// minification stays clean. Slight per-slab tone shift sells pavers.
	float joint = 0.0;
	if (show_joints) {
		float along = UV2.y;
		float ph = fract(along / joint_spacing);
		float joint_d = min(ph, 1.0 - ph) * joint_spacing;
		joint = 1.0 - smoothstep(joint_width * 0.5 - 2.0, joint_width * 0.5 + 3.0, joint_d);
		float slab_id = floor(along / joint_spacing);
		float slab_tone = hash21(vec2(slab_id, 7.3)) - 0.5;
		col *= 1.0 + slab_tone * 0.06;
		// Slightly darker than the slab itself (tracks the per-slab tone).
		col *= 1.0 - clamp(joint, 0.0, 1.0) * joint_darken;
	}

	ALBEDO = col;
	ROUGHNESS = 0.95 + joint * 0.03;
	SPECULAR = 0.4;
}
