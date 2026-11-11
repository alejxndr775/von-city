shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Genuine asphalt for top-down road ribbons.
// UV2 = vec2(lateral_px, along_px): lateral -w/2..+w/2 drives the painted
// markings; along_px (cumulative center-line distance) spaces the dashes.
// Grain lives in WORLD space (world_xz) so overlapping ribbons at
// junctions share one continuous surface instead of showing seams.
// Multi-octave detail from ~900px tonal patches down to ~3px sand, plus
// micro normal perturbation, so close-ups read as crisp aggregate.
// All detail is smooth value noise (never per-pixel hash), so nothing
// aliases or reads as blocky pixels when minified.

varying vec2 world_xz;

// NOTE: uniforms below are LINEAR-space values (no source_color hint),
// so what is written is what the lighting math uses. (An sRGB-hinted
// 0.225 would convert to ~0.04 linear and render near-black.)

uniform vec3 asphalt_base = vec3(0.21, 0.215, 0.23);
uniform vec3 asphalt_dark = vec3(0.09, 0.095, 0.105);
uniform vec3 asphalt_light = vec3(0.33, 0.33, 0.34);

uniform vec3 edge_paint = vec3(0.60, 0.60, 0.585);
uniform vec3 center_paint = vec3(0.55, 0.38, 0.07);

uniform float road_width = 1520.0;
uniform int lane_count = 2; // 1..6 interior dividers derive from this
uniform int center_style = 1; // 0 = double yellow, 1 = dashed white, 2 = none

void vertex() {
	world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
}

float hash21(vec2 p) {
	// Precision-safe for large world coords: the small multiply first
	// keeps every intermediate tiny, so fine (~3px) octaves stay clean
	// even 13000px from the origin (a big-multiply-first hash
	// quantizes out there and the grain goes flat/blotchy).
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
	vec2 w = world_xz; // pixels == world units: seamless across ribbons
	float lateral = UV2.x;
	float along = UV2.y;
	float half_w = road_width * 0.5;

	// --- broad tonal patches: repairs, sun-bleaching, patchy wear ---
	float patch = fbm(w * 0.0011);
	// --- medium aggregate mottling, ~90px blobs ---
	float mottle = vnoise(w * 0.011);
	// --- coarse grain, ~26px soft blobs ---
	float grain = vnoise(w * 0.038 + vec2(7.7, 3.1));
	float grain2 = vnoise(w * 0.085 + vec2(1.3, 9.7));
	// --- fine aggregate stones, ~6px ---
	float stone = vnoise(w * 0.16 + vec2(3.1, 8.7));
	float stone_b = vnoise(w * 0.16 + vec2(13.3, 1.1));
	// --- very fine sand, ~3px ---
	float sand = vnoise(w * 0.31 + vec2(9.2, 1.7));
	float sand_b = vnoise(w * 0.31 + vec2(4.4, 11.9));

	vec3 col = asphalt_base;
	col *= 0.94 + (patch - 0.5) * 0.14;
	col *= 0.96 + (mottle - 0.5) * 0.10;
	col *= 0.97 + (grain - 0.5) * 0.09;
	col *= 0.98 + (grain2 - 0.5) * 0.05;
	col *= 0.985 + (stone - 0.5) * 0.07;
	col *= 0.99 + (sand - 0.5) * 0.05;

	// soft light/dark flecks: smoothstepped blobs, capped low so the
	// surface stays even instead of speckling into pixels
	float light_fleck = smoothstep(0.68, 0.92, grain2 * 0.6 + grain * 0.4);
	float dark_fleck = smoothstep(0.32, 0.08, grain * 0.6 + grain2 * 0.4);
	col = mix(col, asphalt_light, light_fleck * 0.16);
	col = mix(col, asphalt_dark, dark_fleck * 0.16);

	// individual aggregate stones glinting: high-frequency picks kept
	// small so they read as texture, not noise
	float bright_speck = smoothstep(0.78, 0.95, sand * 0.55 + stone * 0.45);
	float dark_speck = smoothstep(0.22, 0.05, sand_b * 0.55 + stone * 0.45);
	col = mix(col, asphalt_light, bright_speck * 0.28);
	col = mix(col, asphalt_dark, dark_speck * 0.28);

	// --- tire-polish bands: traffic subtly darkens two tracks ---
	float band_c = road_width * 0.22;
	float band_w = max(road_width * 0.10, 90.0);
	float band = 1.0 - smoothstep(band_w * 0.35, band_w, abs(abs(lateral) - band_c));
	col *= 1.0 - band * 0.06;
	float rough = 0.95 - band * 0.06 - (mottle - 0.5) * 0.04;
	// micro surface variation: stones polish / pits dull the finish
	rough += (stone - 0.5) * 0.10 + (sand - 0.5) * 0.08;

	// --- faint dusty film toward the gutters (kept subtle) ---
	float edge_d = half_w - abs(lateral);
	float gutter = 1.0 - smoothstep(0.0, 70.0, edge_d);
	col *= 1.0 - gutter * 0.07;
	rough += gutter * 0.015;

	// --- painted markings, gently worn ---
	float edge_inset = 60.0;
	float edge_w = 22.0;
	float edge_band = abs(abs(lateral) - (half_w - edge_inset));
	float edge_line = 1.0 - smoothstep(edge_w * 0.5 - 2.0, edge_w * 0.5 + 5.0, edge_band);

	// --- lane + center paint (procedural from lane_count) ---
	// Interior dividers sit at -half + i * lane_w. On even lane counts
	// one divider lands exactly at 0 and is styled as the center line;
	// all other dividers are dashed white lane lines.
	float lane_w = road_width / max(float(lane_count), 1.0);
	float lane_line = 0.0;
	float lane_hw = 8.0;
	for (int i = 1; i < 6; i++) {
		if (i >= lane_count) {
			break;
		}
		float div_pos = -half_w + float(i) * lane_w;
		if (abs(div_pos) < 1.0) {
			continue; // center divider: painted below as center_style
		}
		if (abs(lateral) > half_w - edge_inset - 24.0) {
			continue; // keep lane dashes clear of the edge lines
		}
		float b = abs(abs(lateral) - abs(div_pos));
		float ln = 1.0 - smoothstep(lane_hw - 1.0, lane_hw + 3.0, b);
		// dashes: 480px period, ~55% duty, soft ends so minification stays clean
		float ph = fract(along / 480.0);
		float dash = smoothstep(0.0, 0.05, ph) * (1.0 - smoothstep(0.52, 0.57, ph));
		lane_line = max(lane_line, ln * dash);
	}
	float center_line = 0.0;
	vec3 center_col = center_paint;
	if (center_style == 0) {
		// double yellow: two solid lines straddling the center
		float b = abs(abs(lateral) - 30.0);
		center_line = 1.0 - smoothstep(10.0, 15.0, b);
		center_col = center_paint;
	} else if (center_style == 1) {
		float b = abs(lateral);
		float ln = 1.0 - smoothstep(9.0, 14.0, b);
		float ph = fract(along / 560.0);
		float dash = smoothstep(0.0, 0.05, ph) * (1.0 - smoothstep(0.50, 0.55, ph));
		center_line = ln * dash;
		center_col = vec3(0.62, 0.62, 0.60); // worn white, not yellow
	}
	if (lane_count <= 1) {
		lane_line = 0.0;
	}

	// wear: paint stays bright, thinned in soft patches (never eaten to stubs)
	float chip_e = fbm3(w * 0.006 + vec2(13.7, 5.2));
	float chip_c = fbm3(w * 0.006 + vec2(4.1, 29.9));
	// fine nibbling along paint edges so markings resolve crisply up close
	float chip_fine_e = vnoise(w * 0.05 + vec2(7.9, 21.3));
	float chip_fine_c = vnoise(w * 0.05 + vec2(29.1, 3.7));
	// Junction-aware marking masks from vertex COLOR (see city_3d.gd _ribbon):
	// COLOR.r = outer edge-line keep factor for this side of the strip
	// (left verts carry the left paint-line mask, right verts the right one,
	// interpolated across so each paint line fades with its own side),
	// COLOR.g = center-dash keep factor. 1 = open road, 0 = inside another
	// road's asphalt so markings stop at intersection borders instead of
	// running through the junction. Meshes without COLOR default to white.
	float edge_worn = edge_line * COLOR.r * mix(0.62, 1.0, smoothstep(0.25, 0.75, chip_e + 0.18));
	float center_worn = center_line * COLOR.g * mix(0.62, 1.0, smoothstep(0.25, 0.75, chip_c + 0.18));
	float lane_worn = lane_line * COLOR.g * mix(0.62, 1.0, smoothstep(0.25, 0.75, chip_c + 0.18));
	edge_worn *= mix(0.75, 1.0, smoothstep(0.3, 0.7, chip_fine_e + 0.15));
	center_worn *= mix(0.75, 1.0, smoothstep(0.3, 0.7, chip_fine_c + 0.15));
	lane_worn *= mix(0.75, 1.0, smoothstep(0.3, 0.7, chip_fine_c + 0.15));

	vec3 edge_col = edge_paint * (0.92 + 0.16 * mottle);
	center_col = center_col * (0.92 + 0.16 * mottle);
	vec3 lane_col = edge_paint * (0.92 + 0.16 * mottle);
	col = mix(col, edge_col, clamp(edge_worn, 0.0, 1.0) * 0.92);
	col = mix(col, center_col, clamp(center_worn, 0.0, 1.0) * 0.92);
	col = mix(col, lane_col, clamp(lane_worn, 0.0, 1.0) * 0.92);
	float paint_mask = max(clamp(edge_worn, 0.0, 1.0), max(clamp(center_worn, 0.0, 1.0), clamp(lane_worn, 0.0, 1.0)));
	rough = mix(rough, 0.7, paint_mask * 0.5);

	// micro normal perturbation: fine aggregate relief catches the sun.
	// NOTE: NORMAL is view-space. The CityCam3D is fixed top-down
	// (pitch -90: world +X -> view +X, world +Z -> view -Y,
	// world +Y -> view +Z), so world tilt (nx, 1, nz) is written
	// here as view-space (nx, -nz, 1).
	float nx = (stone - 0.5) * 0.16 + (sand - sand_b) * 0.12;
	float nz = (stone_b - 0.5) * 0.16 + (sand_b - stone) * 0.10;
	NORMAL = normalize(vec3(nx, -nz, 1.0));

	ALBEDO = col;
	ROUGHNESS = clamp(rough, 0.0, 1.0);
	SPECULAR = 0.3;
}
