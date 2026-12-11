shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Grass background. LOW-HIGH keep a clean inexpensive lawn (broad
// patchiness + fine grain + speckles, no worn/dry/dead patches). EXTREME
// switches to a dense, layered turf:
// broad olive/straw patchwork, warped fibrous undergrowth and two scales of
// individually shaped, antialiased blades (four blades per lattice cell, so the
// field is 4x denser than the original single-blade turf), plus a third, coarser
// and lower-contrast blade layer that keeps a faint 3D blade grain on the lawn
// once the two close-up lattices are sub-pixel (driving and map-editor zoom).
// Blade roots are dark, tips catch the sun, and a height-derived normal gives
// the pile real directional-light response instead of merely drawing green
// noise. All patterns are anchored in world space, so the island cap and median
// strips share one seamless lawn. The broad patch fields use gradient (Perlin)
// noise rather than the value-noise lattice the cheap lawn draws: a bilinear
// value-noise cell reads as an axis-aligned square once the blades fade out at
// driving/editor zoom.

varying vec2 world_xz;

// Base lawn color (matches the previous flat albedo).
uniform vec3 grass_base = vec3(0.25, 0.46, 0.22);

// Worn/straw tint for the sparse dry patches.
uniform vec3 grass_dry = vec3(0.45, 0.42, 0.26);

// Procedural detail budget (quality.gd `shader_detail`); see road_asphalt.
// 3 = Extreme layered turf; 0-2 retain the original inexpensive lawn.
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

vec2 hash22(vec2 p) {
	float a = hash21(p);
	return vec2(a, hash21(p + vec2(19.19 + a * 31.7, 47.23)));
}

// Anisotropic noise reads as many fine, combed fibres rather than the square
// speckles produced by scaling isotropic noise. Rotation is world-space and
// continuous, so neighbouring road ribbons / medians cannot reveal a seam.
float grass_fibre(vec2 w, vec2 dir, vec2 freq, vec2 seed) {
	vec2 p = vec2(dot(w, dir), dot(w, vec2(-dir.y, dir.x)));
	return vnoise(p * freq + seed);
}

// Tapered, round-rooted blades: BLADES_PER_CELL blades share every nearby cell,
// each with its own hash-keyed jitter inside the cell, so the Extreme turf runs
// a blade field four times denser than the original one-blade grid while the
// blades keep their authored length. The Extreme layers call this at different
// pitches/phases. Return = coverage, root->tip parameter, per-blade colour
// variation, centre-ridge factor. Keeping the best blade (not adding every
// distance) avoids a white overdraw pile where tufts overlap.
const int BLADES_PER_CELL = 4;

// `fade_near`/`fade_far` are the pixel-footprint band where a layer is still
// resolvable; past `fade_far` its blades are sub-pixel and would only sparkle.
// The coarse distance layer gets a later band than the two close-up lattices.
// `footprint` is measured once by the caller: screen derivatives are undefined
// inside non-uniform branches, so the distance layer must not recompute it.
vec4 grass_blades(vec2 w, float cell_size, vec2 seed, float footprint,
		float fade_near, float fade_far) {
	vec2 gp = w / cell_size;
	vec2 base = floor(gp);
	// A pixel-footprint filter keeps sub-pixel tips from sparkling while the
	// camera moves. It grows with the footprint instead of capping low: past the
	// close gameplay zoom the blades are already sub-pixel, so the wider filter
	// is what lets the coarse distance layer dissolve into soft strokes rather
	// than a crawling speckle field.
	float aa = max(0.30, footprint * 0.62);
	vec4 best = vec4(0.0);
	for (int oy = -1; oy <= 1; oy++) {
		for (int ox = -1; ox <= 1; ox++) {
			vec2 cell = base + vec2(float(ox), float(oy));
			// Offset every blade's hash key by an irrational-ish step so the
			// per-cell sequence stays decorrelated instead of repeating.
			for (int b = 0; b < BLADES_PER_CELL; b++) {
				vec2 bkey = cell + seed + vec2(float(b) * 17.31, float(b) * 29.17);
				vec2 rnd = hash22(bkey);
				float angle_rnd = hash21(cell * 1.713 + seed + float(b) * 23.7 + 7.1);
				float length_rnd = hash21(cell * 0.917 + seed + float(b) * 31.3 + 19.7);
				float tone = hash21(cell * 2.131 + seed + float(b) * 12.9 + 41.3);
				vec2 centre = (cell + vec2(0.12) + rnd * 0.76) * cell_size;
				float angle = angle_rnd * 6.2831853;
				vec2 dir = vec2(cos(angle), sin(angle));
				float blade_len = cell_size * mix(0.58, 1.18, length_rnd);
				vec2 root = centre - dir * blade_len * 0.48;
				vec2 axis = dir * blade_len;
				float along = clamp(dot(w - root, axis) / dot(axis, axis), 0.0, 1.0);
				vec2 nearest = root + axis * along;
				float dist = length(w - nearest);
				// Broad at the root, needle-fine at the tip. The slight belly keeps
				// the blade from reading as a perfectly straight vector stroke.
				float width_shape = (1.0 - along * 0.78) * (0.88 + 0.12 * sin(along * 3.1415927));
				float half_width = cell_size * mix(0.085, 0.145, rnd.x) * width_shape;
				float cover = 1.0 - smoothstep(max(half_width - aa, 0.0), half_width + aa, dist);
				// Soften only the extreme root/tip, not the whole blade silhouette.
				cover *= smoothstep(0.0, 0.055, along) * (1.0 - smoothstep(0.94, 1.0, along));
				if (cover > best.x) {
					float ridge = 1.0 - clamp(dist / max(half_width, 0.001), 0.0, 1.0);
					best = vec4(cover, along, tone, ridge);
				}
			}
		}
	}
	// Beyond driving zoom the individual blades melt into the fibrous lawn
	// instead of turning into a sparkling random-pixel field in the map editor.
	best.x *= 1.0 - smoothstep(fade_near, fade_far, footprint);
	return best;
}

// Gradient (Perlin-style) noise for the broad Extreme turf fields. The value
// noise above interpolates four lattice samples, so every feature it draws
// stays inside an axis-aligned cell: a large soft patch reads as a rounded
// square, and once the blades fade out at driving/editor zoom those squares
// are the whole lawn. Gradient noise is zero at the lattice points and its
// iso-contours are round blobs. `gain` widens the distribution back to the
// value-noise spread the existing smoothstep thresholds were tuned for.
vec2 grad22(vec2 p) {
	vec2 g = vec2(hash21(p), hash21(p + vec2(31.73, 17.19))) * 2.0 - 1.0;
	return g * inversesqrt(max(dot(g, g), 1.0e-4));
}

float gnoise(vec2 p, float gain) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	// Quintic fade: the value-noise cubic smoothstep still leaves a faint
	// straight crease where two cells meet, readable as a grid at this scale.
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float a = dot(grad22(i), f);
	float b = dot(grad22(i + vec2(1.0, 0.0)), f - vec2(1.0, 0.0));
	float c = dot(grad22(i + vec2(0.0, 1.0)), f - vec2(0.0, 1.0));
	float d = dot(grad22(i + vec2(1.0, 1.0)), f - vec2(1.0, 1.0));
	float n = mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
	n = clamp(n * 1.4142136, -1.0, 1.0) * 0.5 + 0.5;
	return clamp((n - 0.5) * gain + 0.5, 0.0, 1.0);
}

// Two-octave gradient fbm. The detail lattice is rotated ~37 degrees so the
// two grids cannot line up into a cross-hatch, and the octave weights keep the
// mean at 0.5 for the threshold tests in extreme_turf().
float gfbm2(vec2 p, float gain) {
	mat2 rot = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8));
	float a = gnoise(p, gain);
	float b = gnoise(rot * p * 2.07 + vec2(19.7, 7.3), gain);
	return a * 0.64 + b * 0.36;
}

// rgb = turf albedo, a = pile height (screen derivatives turn this into a
// world-space normal in fragment()). The palette deliberately lives in deep
// olive / moss / straw tones: the warm sun supplies the yellow highlights, so
// starting with the old lime-green base would look synthetic and overexposed.
vec4 extreme_turf(vec2 w) {
	float macro = gfbm2(w * 0.00085 + vec2(2.7, 8.3), 1.9);
	float clumps = gfbm2(w * 0.0085 + vec2(17.1, 3.8), 1.9);
	float meso = gnoise(w * 0.031 + vec2(6.4, 13.9), 1.55);
	vec2 warp = vec2(gnoise(w * 0.006 + vec2(1.3, 9.7), 1.6),
		gnoise(w * 0.006 + vec2(14.9, 2.1), 1.6)) - 0.5;
	vec2 fw = w + warp * 34.0;
	float fibre_a = grass_fibre(fw, vec2(0.799, 0.602), vec2(0.028, 0.19), vec2(3.2, 8.7));
	float fibre_b = grass_fibre(fw, vec2(-0.316, 0.949), vec2(0.047, 0.28), vec2(12.6, 1.5));
	float fibre_c = vnoise(fw * 0.145 + vec2(7.3, 18.1));

	vec3 deep = vec3(0.085, 0.135, 0.040);
	vec3 moss = vec3(0.180, 0.280, 0.085);
	vec3 sunlit = vec3(0.320, 0.420, 0.140);
	vec3 col = mix(deep, moss, smoothstep(0.12, 0.88, macro));
	col = mix(col, sunlit, smoothstep(0.40, 0.84, clumps) * 0.48);
	col *= 0.82 + meso * 0.36;
	// Fine grain is smaller than a screen pixel once the camera pulls back;
	// fading it toward its mean keeps the mat smooth instead of letting the
	// lattice alias into blocky moiré (the same trade the blades make).
	float footprint = length(fwidth(w));
	float fine = 1.0 - smoothstep(6.0, 14.0, footprint);
	col *= 0.84 + (fibre_a * 0.23 + fibre_b * 0.12) * fine;
	col *= 0.74 + mix(0.5, fibre_c, fine) * 0.52;

	// The straw/bare zones are the largest flat areas on screen, so they get the
	// gradient fbm too and are domain-warped: a straight patch edge at this
	// scale is exactly what reads as a square.
	vec2 dw = w + warp * 70.0;
	float dry_field = gnoise(dw * 0.0032 + vec2(23.7, 5.4), 1.8) * 0.66
		+ gnoise(dw * 0.019 + vec2(4.8, 27.2), 1.5) * 0.34;
	float dry = smoothstep(0.56, 0.83, dry_field);
	vec3 straw = vec3(0.360, 0.320, 0.160);
	col = mix(col, straw, dry * (0.18 + meso * 0.18));
	float bare = smoothstep(0.72, 0.91, dry_field) * smoothstep(0.52, 0.79, meso);
	col = mix(col, vec3(0.145, 0.112, 0.061), bare * 0.35);

	vec4 long_blade = grass_blades(w, 39.0, vec2(11.3, 37.9), footprint, 5.0, 16.0);
	vec4 short_blade = grass_blades(w + vec2(13.7, -8.2), 23.0, vec2(53.1, 5.7), footprint, 5.0, 16.0);
	// Dark root -> olive body -> warm pale tip. Most of each blade remains
	// green; dry blades and dry neighbourhoods introduce the photo's straw.
	vec3 long_target = mix(col * 0.48, vec3(0.320, 0.420, 0.140),
		pow(long_blade.y, 0.72) * 0.78 + long_blade.z * 0.10);
	float long_straw = clamp(dry * 0.74 + smoothstep(0.86, 0.98, long_blade.z) * 0.65, 0.0, 1.0);
	long_target = mix(long_target, straw * (0.65 + long_blade.y * 0.65), long_straw);
	col = mix(col, long_target, long_blade.x * 0.88);
	col += long_blade.w * long_blade.x * vec3(0.022, 0.027, 0.008) * (1.0 - long_straw * 0.5);

	vec3 short_target = mix(col * 0.56, vec3(0.240, 0.350, 0.090),
		short_blade.y * 0.66 + short_blade.z * 0.16);
	float short_straw = clamp(dry * 0.55 + smoothstep(0.91, 0.99, short_blade.z) * 0.50, 0.0, 1.0);
	short_target = mix(short_target, straw * 0.88, short_straw);
	col = mix(col, short_target, short_blade.x * 0.72);

	// A third, coarser lattice carries the blades out to the driving and
	// map-editor zooms, where the two fine lattices are already sub-pixel. It
	// fades in as they fade out (`far_weight`, footprint 6.5-9) and out past
	// 36-58 (the blade layer's own fade), staying low-contrast with just a hint
	// of pile height so the normal pass shades it: the distant turf keeps a
	// faint blade grain instead of melting into flat fibre. The 84 px cell is
	// wide enough that the pixel-footprint filter turns each blade into a soft
	// stroke rather than a crawling speck. The guard skips the extra blade
	// evaluations at the close gameplay zoom, where the fine lattices already
	// cover the lawn (on foot the footprint never reaches it).
	vec4 far_blade = vec4(0.0);
	float far_weight = 0.0;
	if (footprint > 6.5 && footprint < 60.0) {
		far_blade = grass_blades(w + vec2(-26.3, 19.7), 84.0, vec2(71.3, 43.1),
			footprint, 36.0, 58.0);
		far_weight = smoothstep(6.5, 9.0, footprint);
		vec3 far_target = mix(col * 0.56, sunlit, far_blade.y * 0.66 + far_blade.z * 0.14);
		far_target = mix(far_target, straw * 0.9,
			clamp(dry * 0.5 + smoothstep(0.90, 0.99, far_blade.z) * 0.4, 0.0, 1.0));
		col = mix(col, far_target, far_blade.x * far_weight * 0.33);
	}

	// Ambient occlusion between dense tufts, plus a little centre-vein lift.
	float pile = max(long_blade.x, short_blade.x);
	col *= 0.88 + pile * 0.12;
	float height = clumps * 0.08 + fibre_a * 0.08 + fibre_b * 0.06
		+ long_blade.x * (0.30 + long_blade.y * 0.46 + long_blade.w * 0.16)
		+ short_blade.x * (0.20 + short_blade.y * 0.31 + short_blade.w * 0.11)
		+ far_blade.x * far_weight * (0.10 + far_blade.y * 0.14);
	return vec4(col, height);
}

void fragment() {
	vec2 w = world_xz;
	if (detail_level >= 3) {
		vec4 turf = extreme_turf(w);
		ALBEDO = turf.rgb;
		ROUGHNESS = 0.88;
		SPECULAR = 0.30;
		// Recover d(height)/d(world x,z) from the two screen differentials.
		// This costs no extra blade evaluations and works at every camera zoom.
		vec2 dx = dFdx(w);
		vec2 dy = dFdy(w);
		float hx = dFdx(turf.a);
		float hy = dFdy(turf.a);
		float det = dx.x * dy.y - dx.y * dy.x;
		vec2 gradient = vec2(0.0);
		if (abs(det) > 0.00001) {
			gradient = vec2((hx * dy.y - hy * dx.y) / det,
				(dx.x * hy - dy.x * hx) / det);
		}
		vec3 n_world = normalize(vec3(-gradient.x * 3.2, 1.0, -gradient.y * 3.2));
		NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);
	} else {
		// Clean lawn for LOW/MEDIUM/HIGH: broad patchiness + fine grain only.
		// No worn/dry/dead patches here — the sidewalk verge (packed dirt,
		// thin yellowed grass, leaf litter) is an EXTREME-only mesh
		// (sidewalk_verge.gdshader), so lower tiers stay a clean lawn.
		float patch = vnoise(w * 0.004 + vec2(3.7, 9.2));
		float grain = vnoise(w * 0.03 + vec2(8.1, 1.4));
		float micro;
		float speck_a;
		float speck_b;
		if (detail_level >= 2) {
			micro = vnoise(w * 0.12 + vec2(5.5, 12.9));
			speck_a = vnoise(w * 0.22 + vec2(11.3, 6.7));
			speck_b = vnoise(w * 0.22 + vec2(2.9, 14.1));
		} else {
			// Low: two fields carry tone and speckle. Grass is a
			// large ground area, so this is the same fill-rate trade as the road.
			micro = grain;
			speck_a = grain;
			speck_b = patch;
		}

		vec3 col = grass_base;
		col *= 1.0 + (patch - 0.5) * 0.08;
		col *= 1.0 + (grain - 0.5) * 0.06;
		col *= 1.0 + (micro - 0.5) * 0.03;

		// Aggregate-like speckles (as on the road): sparse light/dark
		// picks that read as texture, not noise.
		float bright_speck = smoothstep(0.72, 0.92, speck_a * 0.6 + micro * 0.4);
		float dark_speck = smoothstep(0.28, 0.08, speck_b * 0.6 + micro * 0.4);
		col = mix(col, grass_base * 1.25, bright_speck * 0.30);
		col = mix(col, grass_base * 0.70, dark_speck * 0.35);

		// Faint lines: wide mowing bands + fine combed blade strokes.
		// Each runs along its own fixed pseudo-random direction instead
		// of axis-aligned, so the striations read as organic growth.
		// (Rotation keeps the noise scale intact and stays seamless,
		// since it is just a linear re-mapping of world coords.)
		if (detail_level >= 1) {
			vec2 band_d = vec2(0.974, 0.225); // ~13 deg
			vec2 band_p = vec2(dot(w, band_d), dot(w, vec2(-band_d.y, band_d.x)));
			float bands = vnoise(vec2(band_p.x * 0.0011, band_p.y * 0.00015) + vec2(7.7, 3.3));
			col *= 1.0 + (bands - 0.5) * 0.05;
			vec2 blade_d = vec2(0.799, 0.602); // ~37 deg
			vec2 blade_p = vec2(dot(w, blade_d), dot(w, vec2(-blade_d.y, blade_d.x)));
			float blades = vnoise(vec2(blade_p.x * 0.045, blade_p.y * 0.35) + vec2(1.2, 9.8));
			col *= 1.0 + (blades - 0.5) * 0.05;
		}

		// Slightly muted so the lawn reads natural instead of poster-green.
		float luma = dot(col, vec3(0.2126, 0.7152, 0.0722));
		col = mix(vec3(luma), col, 0.82);
		// Warm grade on every tier: warm afternoon sun on the lawn.
		col *= vec3(1.045, 1.01, 0.92);
		col = mix(vec3(luma), col, 1.04);

		ALBEDO = col;
		ROUGHNESS = 0.9;
		SPECULAR = 0.5;
	}
}
