shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Zebra paint that matches the road: same world-space aggregate grain family
// as road_asphalt.gdshader at half scale (2x denser, grainier read),
// tinted to worn white paint with patchy wear revealing the road beneath.

varying vec2 world_xz;

// Same linear-space values as the road shader so worn spots blend.
uniform vec3 paint_base = vec3(0.60, 0.60, 0.585);
uniform vec3 asphalt_base = vec3(0.21, 0.215, 0.23);
uniform vec3 asphalt_dark = vec3(0.09, 0.095, 0.105);
uniform vec3 asphalt_light = vec3(0.33, 0.33, 0.34);

// Procedural detail budget (quality.gd `shader_detail`); see road_asphalt.
// 3 = extreme (same stack; the warm grade is on every tier).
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

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 4; i++) {
		v += a * vnoise(p);
		p = p * 2.03 + vec2(17.3, 9.1);
		a *= 0.5;
	}
	return v;
}

float fbm3(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 3; i++) {
		v += a * vnoise(p);
		p = p * 2.11 + vec2(11.7, 5.3);
		a *= 0.5;
	}
	return v;
}

void fragment() {
	// Half-scale (2x denser) vs the road so the aggregate reads grainier.
	vec2 w = world_xz * 2.0;
	// --- same octaves as road_asphalt.gdshader, same offsets ---
	float patch;
	float mottle;
	float grain;
	float grain2;
	float stone;
	float stone_b;
	float sand;
	float sand_b;
	if (detail_level >= 2) {
		patch = fbm(w * 0.0011);
		mottle = vnoise(w * 0.011);
		grain = vnoise(w * 0.038 + vec2(7.7, 3.1));
		grain2 = vnoise(w * 0.085 + vec2(1.3, 9.7));
		stone = vnoise(w * 0.16 + vec2(3.1, 8.7));
		stone_b = vnoise(w * 0.16 + vec2(13.3, 1.1));
		sand = vnoise(w * 0.31 + vec2(9.2, 1.7));
		sand_b = vnoise(w * 0.31 + vec2(4.4, 11.9));
	} else {
		// Same lean path as the road: three samples feed every grain term.
		patch = vnoise(w * 0.0011);
		mottle = vnoise(w * 0.011);
		grain = vnoise(w * 0.038 + vec2(7.7, 3.1));
		grain2 = grain;
		stone = vnoise(w * 0.16 + vec2(3.1, 8.7));
		stone_b = stone;
		sand = stone;
		sand_b = grain;
	}

	// Paint base with the same tonal/grain multipliers as asphalt so the
	// bars share the road's brightness variation instead of reading flat.
	vec3 paint = paint_base;
	paint *= 0.94 + (patch - 0.5) * 0.14;
	paint *= 0.96 + (mottle - 0.5) * 0.10;
	paint *= 0.97 + (grain - 0.5) * 0.09;
	paint *= 0.98 + (grain2 - 0.5) * 0.05;
	paint *= 0.985 + (stone - 0.5) * 0.07;
	paint *= 0.99 + (sand - 0.5) * 0.05;
	paint *= 0.92 + 0.16 * mottle;

	// Asphalt underneath for worn spots (same treatment as the road).
	vec3 asphalt = asphalt_base;
	asphalt *= 0.94 + (patch - 0.5) * 0.14;
	asphalt *= 0.96 + (mottle - 0.5) * 0.10;
	asphalt *= 0.97 + (grain - 0.5) * 0.09;
	asphalt *= 0.98 + (grain2 - 0.5) * 0.05;
	asphalt *= 0.985 + (stone - 0.5) * 0.07;
	asphalt *= 0.99 + (sand - 0.5) * 0.05;

	// Same flecks/specks as the road so close-ups share the aggregate read.
	float light_fleck = smoothstep(0.68, 0.92, grain2 * 0.6 + grain * 0.4);
	float dark_fleck = smoothstep(0.32, 0.08, grain * 0.6 + grain2 * 0.4);
	paint = mix(paint, asphalt_light, light_fleck * 0.16);
	asphalt = mix(asphalt, asphalt_light, light_fleck * 0.16);
	paint = mix(paint, asphalt_dark, dark_fleck * 0.16);
	asphalt = mix(asphalt, asphalt_dark, dark_fleck * 0.16);
	float bright_speck = smoothstep(0.78, 0.95, sand * 0.55 + stone * 0.45);
	float dark_speck = smoothstep(0.22, 0.05, sand_b * 0.55 + stone * 0.45);
	paint = mix(paint, asphalt_light, bright_speck * 0.28);
	asphalt = mix(asphalt, asphalt_light, bright_speck * 0.28);
	paint = mix(paint, asphalt_dark, dark_speck * 0.28);
	asphalt = mix(asphalt, asphalt_dark, dark_speck * 0.28);

	// Patchy wear: paint thins to reveal asphalt, plus fine nibbling so
	// bar faces resolve crisply up close (same family as road paint wear).
	float chip = detail_level >= 2 ? fbm3(w * 0.006 + vec2(13.7, 5.2)) : mottle;
	float chip_fine = detail_level >= 2 ? vnoise(w * 0.05 + vec2(7.9, 21.3)) : stone;
	float keep = mix(0.55, 1.0, smoothstep(0.25, 0.75, chip + 0.18));
	vec3 col = mix(asphalt, paint, keep);
	col *= mix(0.75, 1.0, smoothstep(0.3, 0.7, chip_fine + 0.15));
	// Warm grade on every tier: match the road's warm tint.
	col *= vec3(1.035, 1.0, 0.93);

	// Asphalt underneath stays matte; the painted bars get the same broad,
	// rough glass-bead specular lobe as the road markings (see
	// road_asphalt.gdshader), fading back to asphalt where paint is thin.
	float paint_rough = 0.56;
	paint_rough += (chip - 0.5) * 0.18; // aged/burnished paint
	paint_rough += (mottle - 0.5) * 0.06;
	paint_rough += (stone - 0.5) * 0.09; // aggregate showing through thin paint
	paint_rough = clamp(paint_rough, 0.32, 0.86);

	float rough = 0.85 + (stone - 0.5) * 0.10 + (sand - 0.5) * 0.08;
	rough = mix(rough, paint_rough, keep);

	// Same micro normal perturbation as the road.
	float nx = (stone - 0.5) * 0.16 + (sand - sand_b) * 0.12;
	float nz = (stone_b - 0.5) * 0.16 + (sand_b - stone) * 0.10;
	NORMAL = normalize(vec3(nx, -nz, 1.0));

	ALBEDO = col;
	ROUGHNESS = clamp(rough, 0.0, 1.0);
	// Bead-loaded paint reflects more light than bare asphalt while the
	// rough lobe above keeps the highlight broad (no mirror sheen).
	float paint_spec = mix(0.42, 0.80, 1.0 - paint_rough);
	SPECULAR = mix(0.30, paint_spec, keep);
}
