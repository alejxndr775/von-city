shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Shoreline blend band: a soft grass<->sand transition centered on the
// grass edge. UV.x across the band is assigned on the CPU:
// 0 = sand side (outer), 1 = grass side (inner).
// Both sides reuse the exact grass/sand procedural recipes so the band
// melts seamlessly into the adjacent caps; the edge itself is wobbled in
// world space so it reads as an organic shoreline, not a ribbon seam.
// Same smooth value-noise family as the grass/sand/road shaders, so
// nothing aliases when minified.

varying vec2 world_xz;

// Base lawn color (matches grass.gdshader).
uniform vec3 grass_base = vec3(0.25, 0.46, 0.22);

// Worn/straw tint for the sparse dry patches (matches grass.gdshader).
uniform vec3 grass_dry = vec3(0.45, 0.42, 0.26);

// Beach colors (match sand.gdshader).
uniform vec3 sand_base = vec3(0.76, 0.70, 0.50);
uniform vec3 sand_dark = vec3(0.55, 0.48, 0.34);
uniform vec3 sand_light = vec3(0.92, 0.87, 0.72);

// Blend window in UV.x units (0 = full sand, 1 = full grass).
uniform float feather_low = 0.15;
uniform float feather_high = 0.85;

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

	// ---- grass side (verbatim from grass.gdshader) ----
	float g_patch = vnoise(w * 0.004 + vec2(3.7, 9.2));
	float g_grain = vnoise(w * 0.03 + vec2(8.1, 1.4));
	float g_micro = vnoise(w * 0.12 + vec2(5.5, 12.9));

	vec3 grass_col = grass_base;
	grass_col *= 1.0 + (g_patch - 0.5) * 0.08;
	grass_col *= 1.0 + (g_grain - 0.5) * 0.06;
	grass_col *= 1.0 + (g_micro - 0.5) * 0.03;

	float g_speck_a = vnoise(w * 0.22 + vec2(11.3, 6.7));
	float g_speck_b = vnoise(w * 0.22 + vec2(2.9, 14.1));
	float g_bright = smoothstep(0.72, 0.92, g_speck_a * 0.6 + g_micro * 0.4);
	float g_dark = smoothstep(0.28, 0.08, g_speck_b * 0.6 + g_micro * 0.4);
	grass_col = mix(grass_col, grass_base * 1.25, g_bright * 0.30);
	grass_col = mix(grass_col, grass_base * 0.70, g_dark * 0.35);

	float g_dry_low = vnoise(w * 0.035 + vec2(4.1, 17.3));
	float g_dry_fine = vnoise(w * 0.13 + vec2(13.7, 3.9));
	float g_dry = smoothstep(0.60, 0.82, g_dry_low * 0.62 + g_dry_fine * 0.38);
	float g_pale = smoothstep(0.54, 0.86, vnoise(w * 0.016 + vec2(9.3, 1.1)));
	grass_col = mix(grass_col, grass_dry, g_dry * 0.50);
	grass_col = mix(grass_col, grass_dry * 0.92, g_pale * 0.16);

	vec2 g_band_d = vec2(0.974, 0.225); // ~13 deg
	vec2 g_band_p = vec2(dot(w, g_band_d), dot(w, vec2(-g_band_d.y, g_band_d.x)));
	float g_bands = vnoise(vec2(g_band_p.x * 0.0011, g_band_p.y * 0.00015) + vec2(7.7, 3.3));
	grass_col *= 1.0 + (g_bands - 0.5) * 0.05;
	vec2 g_blade_d = vec2(0.799, 0.602); // ~37 deg
	vec2 g_blade_p = vec2(dot(w, g_blade_d), dot(w, vec2(-g_blade_d.y, g_blade_d.x)));
	float g_blades = vnoise(vec2(g_blade_p.x * 0.045, g_blade_p.y * 0.35) + vec2(1.2, 9.8));
	grass_col *= 1.0 + (g_blades - 0.5) * 0.05;

	float g_luma = dot(grass_col, vec3(0.2126, 0.7152, 0.0722));
	grass_col = mix(vec3(g_luma), grass_col, 0.82);

	// ---- sand side (verbatim from sand.gdshader) ----
	float s_patch = vnoise(w * 0.0016 + vec2(5.2, 1.7));
	float s_mottle = vnoise(w * 0.011 + vec2(9.4, 3.3));
	float s_grain = vnoise(w * 0.045 + vec2(2.6, 8.8));
	float s_micro = vnoise(w * 0.16 + vec2(7.1, 4.9));

	vec3 sand_col = sand_base;
	sand_col *= 1.0 + (s_patch - 0.5) * 0.14;
	sand_col *= 1.0 + (s_mottle - 0.5) * 0.10;
	sand_col *= 1.0 + (s_grain - 0.5) * 0.08;
	sand_col *= 1.0 + (s_micro - 0.5) * 0.05;

	float s_speck = vnoise(w * 0.09 + vec2(12.3, 6.1));
	float s_speck_b = vnoise(w * 0.09 + vec2(4.7, 13.5));
	float s_bright = smoothstep(0.70, 0.92, s_speck * 0.6 + s_micro * 0.4);
	float s_dark = smoothstep(0.30, 0.08, s_speck_b * 0.6 + s_micro * 0.4);
	sand_col = mix(sand_col, sand_light, s_bright * 0.35);
	sand_col = mix(sand_col, sand_dark, s_dark * 0.35);

	vec2 s_rip_d = vec2(0.866, 0.5); // ~30 deg
	vec2 s_rip_p = vec2(dot(w, s_rip_d), dot(w, vec2(-s_rip_d.y, s_rip_d.x)));
	float s_rip = vnoise(vec2(s_rip_p.x * 0.02, s_rip_p.y * 0.002) + vec2(3.1, 8.4));
	sand_col *= 1.0 + (s_rip - 0.5) * 0.07;

	// ---- wobbled cross-fade, in world space so the shoreline meanders ----
	// Large meander (~600px) + medium pockets (~125px) + fine nibble (~33px).
	float wob = (vnoise(w * 0.0016 + vec2(11.9, 4.3)) - 0.5) * 0.44
		+ (vnoise(w * 0.008 + vec2(1.2, 7.3)) - 0.5) * 0.16
		+ (vnoise(w * 0.03 + vec2(9.1, 2.8)) - 0.5) * 0.06;
	float m = smoothstep(feather_low, feather_high, UV.x + wob);

	ALBEDO = mix(sand_col, grass_col, m);
	ROUGHNESS = mix(0.95, 0.9, m);
	SPECULAR = mix(0.4, 0.5, m);
}
