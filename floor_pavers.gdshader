shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Detailed concrete brick (paver) flooring for block floor slabs.
// Same procedural family as sidewalk.gdshader (world-space grain, aggregate,
// patchiness, staining, hairline cracks, pits, leaf flecks, broad rough
// specular sheen, height-derived world-space NORMAL), plus running-bond
// concrete paver courses with recessed mortar joints. Replaces the old flat
// solid _cmat pour for tinted floors: the per-floor map colour arrives as the
// mesh vertex COLOR (one shared material for every tint, so all slabs still
// merge into a single bucket) and multiplies the detailed pour, so a white
// slab reads as detailed pavers instead of a flat solid fill.
//
// UV2 carries world px (like _flat_poly caps); UV.x carries the slab's
// brick-course angle, so 4-point (rect) slabs lay their rows parallel to
// their own top/bottom edge while every clipped piece of one slab shares it.
// detail_level follows QualitySettings:
// 2 = full grain stack, 1/0 = cheap path, 3 = cracked/worn photorealistic
// pour (gradient-noise patchwork, staining, per-brick tone + polished wear,
// spalled mortar, tapered cracks + fine crazing, pits, leaf flecks,
// height-derived normal). Warm grade on every tier, like the sidewalks.

varying vec2 world_xz;

uniform vec3 concrete_base = vec3(0.32, 0.32, 0.305);
uniform vec3 concrete_dark = vec3(0.20, 0.20, 0.19);
uniform vec3 concrete_light = vec3(0.45, 0.45, 0.435);

// Paver courses (world px). Running bond: alternate rows offset by half a brick.
uniform vec2 brick_size = vec2(400.0, 200.0);
uniform float mortar_width = 14.0;
uniform float mortar_darken = 0.48;
uniform float mortar_depth = 0.30;

uniform int detail_level = 2;

void vertex() {
	world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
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

vec2 grad22(vec2 p) {
	vec2 g = vec2(hash21(p), hash21(p + vec2(31.73, 17.19))) * 2.0 - 1.0;
	return g * inversesqrt(max(dot(g, g), 1.0e-4));
}

float gnoise(vec2 p, float gain) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float a = dot(grad22(i), f);
	float b = dot(grad22(i + vec2(1.0, 0.0)), f - vec2(1.0, 0.0));
	float c = dot(grad22(i + vec2(0.0, 1.0)), f - vec2(0.0, 1.0));
	float d = dot(grad22(i + vec2(1.0, 1.0)), f - vec2(1.0, 1.0));
	float n = mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
	n = clamp(n * 1.4142136, -1.0, 1.0) * 0.5 + 0.5;
	return clamp((n - 0.5) * gain + 0.5, 0.0, 1.0);
}

float gfbm2(vec2 p, float gain) {
	mat2 rot = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8));
	float a = gnoise(p, gain);
	float b = gnoise(rot * p * 2.07 + vec2(19.7, 7.3), gain);
	return a * 0.64 + b * 0.36;
}

float fbm2(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 2; i++) {
		v += a * vnoise(p);
		p = p * 2.11 + vec2(11.7, 5.3);
		a *= 0.5;
	}
	return v;
}

float cell_border(vec2 p) {
	vec2 n = floor(p);
	vec2 f = fract(p);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 o = vec2(hash21(n + g + vec2(3.7, 1.3)),
				hash21(n + g + vec2(11.9, 7.1)));
			vec2 r = g + o - f;
			float d = dot(r, r);
			if (d < d1) {
				d2 = d1;
				d1 = d;
			} else if (d < d2) {
				d2 = d;
			}
		}
	}
	return sqrt(d2) - sqrt(d1);
}

void fragment() {
	vec2 w = world_xz;
	// Per-slab brick orientation (see city_3d.gd _build_floors): UV.x carries
	// the slab's top/bottom edge angle for 4-point (rect) slabs, 0 for custom
	// outlines. The course lattice runs in that rotated frame so the brick
	// rows sit parallel to the slab's own top/bottom edge; weathering stays
	// in world space so it remains seamless across slabs.
	float bang = UV.x;
	float ca = cos(bang);
	float sa = sin(bang);
	vec2 b = vec2(w.x * ca + w.y * sa, w.y * ca - w.x * sa);
	// Per-floor map tint from vertex COLOR (one shared material for all slabs).
	// Untinted slabs are emitted with COLOR = concrete_base so they match the
	// old joint-free pour; tinted slabs carry their Color.html tone, exactly
	// like the old flat _cmat path, now multiplied with the detailed pour.
	vec3 tint = COLOR.rgb;
	vec3 brick_albedo = tint / max(concrete_base, vec3(0.001));
	brick_albedo = clamp(brick_albedo, vec3(0.05), vec3(3.0));

	// Running-bond brick coords (slab-oriented frame, seamless across the
	// clipped pieces of one slab which all share its angle).
	float row = floor(b.y / brick_size.y);
	float off = (mod(row, 2.0) < 0.5) ? 0.0 : brick_size.x * 0.5;
	float bx = b.x + off;
	vec2 bid = vec2(floor(bx / brick_size.x), row);
	float lx = bx - bid.x * brick_size.x;
	float ly = b.y - row * brick_size.y;
	float dxm = min(lx, brick_size.x - lx);
	float dym = min(ly, brick_size.y - ly);
	float mortar_dist = min(dxm, dym);
	float hw = mortar_width * 0.5;

	if (detail_level >= 3) {
		float footprint = length(fwidth(w));
		float crack_aa = max(footprint * 0.70, 0.30);

		vec2 warp = vec2(gnoise(w * 0.006 + vec2(1.3, 9.7), 1.6),
			gnoise(w * 0.006 + vec2(14.9, 2.1), 1.6)) - 0.5;
		vec2 fw = w + warp * 34.0;
		vec2 dw = w + warp * 70.0;

		float macro = gfbm2(w * 0.00085 + vec2(2.7, 8.3), 1.9);
		float clumps = gfbm2(fw * 0.0085 + vec2(17.1, 3.8), 1.9);
		float meso = gnoise(fw * 0.031 + vec2(6.4, 13.9), 1.55);
		float grain = vnoise(w * 0.045 + vec2(2.6, 8.8));
		float micro = vnoise(w * 0.16 + vec2(7.1, 4.9));
		float speck = vnoise(w * 0.09 + vec2(12.3, 6.1));
		float speck_b = vnoise(w * 0.09 + vec2(4.7, 13.5));

		vec3 col = concrete_base * brick_albedo;
		col *= 1.0 + (macro - 0.5) * 0.22;
		col *= 1.0 + (clumps - 0.5) * 0.18;
		col *= 1.0 + (meso - 0.5) * 0.12;
		col *= 1.0 + (grain - 0.5) * 0.08;
		col *= 1.0 + (micro - 0.5) * 0.05;
		col *= vec3(1.04, 1.0, 0.92);
		col *= 1.0 + (macro - 0.5) * 0.08;

		float stain_field = gnoise(dw * 0.0032 + vec2(23.7, 5.4), 1.8) * 0.66
			+ gnoise(dw * 0.019 + vec2(4.8, 27.2), 1.5) * 0.34;
		float stain = smoothstep(0.52, 0.82, stain_field);
		vec3 stain_col = col * vec3(0.84, 0.82, 0.80);
		col = mix(col, stain_col, stain * 0.55);
		float blotch = smoothstep(0.68, 0.90, stain_field) * smoothstep(0.50, 0.75, meso);
		col *= 1.0 - blotch * 0.10;

		float bright = smoothstep(0.70, 0.92, speck * 0.6 + micro * 0.4);
		float dark = smoothstep(0.30, 0.08, speck_b * 0.6 + micro * 0.4);
		col = mix(col, concrete_light * brick_albedo, bright * 0.30);
		col = mix(col, concrete_dark * brick_albedo, dark * 0.30);

		float pit_n = vnoise(w * 0.21 + vec2(11.3, 6.7)) * 0.65 + micro * 0.35;
		float pit_fade = 1.0 - smoothstep(6.0, 14.0, footprint);
		float pit = smoothstep(0.82, 0.94, pit_n) * pit_fade;
		col *= 1.0 - pit * 0.35;

		float leaf_n = vnoise(w * 0.06 + vec2(3.1, 21.7));
		float leaf_zone = smoothstep(0.55, 0.75, gnoise(w * 0.004 + vec2(9.3, 1.1), 1.6));
		float leaf = smoothstep(0.76, 0.90, leaf_n * 0.7 + micro * 0.3) * leaf_zone;
		leaf *= 1.0 - smoothstep(10.0, 22.0, footprint);
		col = mix(col, vec3(0.30, 0.19, 0.10), leaf * 0.45);

		// Per-brick tone + polished wear in the brick centre.
		float brick_tone = hash21(bid * 1.37 + vec2(7.3, 2.9)) - 0.5;
		col *= 1.0 + brick_tone * 0.09;
		vec2 bcen = vec2(abs(lx / brick_size.x - 0.5) * 2.0,
			abs(ly / brick_size.y - 0.5) * 2.0);
		float wear = 1.0 - smoothstep(0.0, 0.9, max(bcen.x, bcen.y));
		wear *= 0.45 + 0.55 * smoothstep(0.30, 0.70, clumps);
		col *= 1.0 + wear * 0.045;

		// Recessed mortar joints, spalled like the sidewalk expansion joints.
		float chip_n = vnoise(vec2(bid.x * 3.1 + bid.y * 1.7, bid.y * 2.3 + bid.x * 0.7));
		float hw_eff = hw * (0.75 + 0.70 * chip_n);
		float x = clamp(mortar_dist / max(hw_eff, 0.5), 0.0, 1.0);
		float depth = 1.0 - x * x * (3.0 - 2.0 * x);
		float aa = max(fwidth(mortar_dist), 0.35);
		float keep = clamp(hw_eff / aa, 0.0, 1.0);
		depth *= keep * (1.0 - smoothstep(hw_eff - aa, hw_eff + aa, mortar_dist));
		float joint_depth_v = depth;
		col *= 1.0 - mortar_darken * (0.62 * depth + 0.38 * depth * depth);
		float lip = smoothstep(0.0, 0.10, x) * (1.0 - smoothstep(0.10, 0.42, x));
		col = mix(col, concrete_light * brick_albedo, lip * 0.05);
		float halo_r = hw_eff + 26.0 + chip_n * 22.0;
		float spall = (1.0 - smoothstep(hw_eff, halo_r, mortar_dist)) * smoothstep(0.55, 0.85, chip_n);
		spall *= 1.0 - depth;
		col = mix(col, concrete_light * brick_albedo * 0.92, spall * 0.28);
		col *= 1.0 - spall * 0.06;

		// Hairline cracks + fine crazing (same lattice as the sidewalk pour).
		float crack_zone = smoothstep(0.38, 0.62, fbm2(w * 0.0009 + vec2(43.1, 71.9)));
		vec2 crack_warp = (vec2(fbm2(w * 0.0016 + vec2(5.3, 19.7)),
			fbm2(w * 0.0016 + vec2(31.1, 7.9))) - vec2(0.44)) * 380.0;
		crack_warp += (vec2(vnoise(w * 0.0080 + vec2(3.3, 7.7)),
			vnoise(w * 0.0080 + vec2(9.9, 1.1))) - vec2(0.5)) * 30.0;
		float border_px = cell_border((w + crack_warp) * (1.0 / 640.0)) * 320.0;
		float crack_life = smoothstep(0.34, 0.60, fbm2(w * 0.0026 + vec2(53.1, 23.7)));
		float bead_n = vnoise(w * 0.0068 + vec2(61.3, 8.7));
		float bead_w = 1.6 + 1.6 * smoothstep(0.24, 0.76, bead_n);
		border_px += (vnoise(w * 0.045 + vec2(37.1, 8.3)) - 0.5) * 3.0;
		float crack_keep = clamp(bead_w / (crack_aa * 1.6), 0.25, 1.0);
		float crack = 1.0 - smoothstep(bead_w - crack_aa * 0.75,
			bead_w + crack_aa * 0.75, border_px);
		crack = clamp(crack * crack_life, 0.0, 1.0) * crack_zone * crack_keep;
		float fine_zone = smoothstep(0.31, 0.56, fbm2(w * 0.0031 + vec2(88.1, 15.7)));
		float fine_d = abs(fbm2(w * 0.0085 + vec2(3.7, 91.3)) - 0.50);
		float fine_hi = 0.030 + crack_aa * 0.012;
		float crazing = (1.0 - smoothstep(0.003, fine_hi, fine_d))
			* fine_zone * (0.45 + 0.55 * crack_zone) * 0.55
			* clamp(1.0 / (1.0 + crack_aa * 0.20), 0.30, 1.0);
		crazing *= 1.0 - smoothstep(10.0, 24.0, footprint);
		vec3 crack_col = concrete_dark * brick_albedo * 0.55;
		crack_col *= 0.85 + 0.30 * vnoise(w * 0.045 + vec2(8.3, 37.1));
		col = mix(col, crack_col, clamp(crack * 0.85 + crazing * 0.55, 0.0, 1.0));

		float sheen = smoothstep(0.34, 0.82,
			vnoise(w * 0.00055 + vec2(19.3, 7.1)) * 0.62 + macro * 0.38);
		float sheen_pick = smoothstep(0.55, 0.95, speck * 0.55 + micro * 0.45);
		float rough = 0.90 - sheen * 0.16 - sheen_pick * 0.06;
		float spec = 0.46 + sheen * 0.12 + sheen_pick * 0.06;
		col *= 1.0 - sheen * 0.035;
		rough -= wear * 0.06;
		spec += wear * 0.04;
		rough += joint_depth_v * 0.10 + crack * 0.12 + crazing * 0.08 + pit * 0.10;
		spec *= 1.0 - joint_depth_v * 0.30;
		spec *= 1.0 - clamp(crack + crazing * 0.5 + pit * 0.5, 0.0, 1.0) * 0.35;

		float height = clumps * 0.07 + meso * 0.05 + grain * 0.02 + micro * 0.012
			- joint_depth_v * 0.60 - crack * 0.45 - crazing * 0.15 - pit * 0.35
			+ wear * 0.03 + spall * 0.04 - stain * 0.02;
		vec2 dx = dFdx(w);
		vec2 dy = dFdy(w);
		float hx = dFdx(height);
		float hy = dFdy(height);
		float det = dx.x * dy.y - dx.y * dy.x;
		vec2 gradient = vec2(0.0);
		if (abs(det) > 0.00001) {
			gradient = vec2((hx * dy.y - hy * dx.y) / det,
				(dx.x * hy - dy.x * hx) / det);
		}
		vec3 n_world = normalize(vec3(-gradient.x * 3.0, 1.0, -gradient.y * 3.0));
		NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);

		float dither = hash21(FRAGCOORD.xy) - 0.5;
		ALBEDO = col + dither * (3.0 / 255.0);
		ROUGHNESS = clamp(rough, 0.0, 1.0);
		SPECULAR = clamp(spec, 0.0, 1.0);
	} else {
		float patch = vnoise(w * 0.0016 + vec2(5.2, 1.7));
		float mottle;
		float grain;
		float micro;
		float speck;
		float speck_b;
		if (detail_level >= 2) {
			mottle = vnoise(w * 0.011 + vec2(9.4, 3.3));
			grain = vnoise(w * 0.045 + vec2(2.6, 8.8));
			micro = vnoise(w * 0.16 + vec2(7.1, 4.9));
			speck = vnoise(w * 0.09 + vec2(12.3, 6.1));
			speck_b = vnoise(w * 0.09 + vec2(4.7, 13.5));
		} else {
			mottle = vnoise(w * 0.011 + vec2(9.4, 3.3));
			grain = vnoise(w * 0.045 + vec2(2.6, 8.8));
			micro = grain;
			speck = grain;
			speck_b = patch;
		}

		vec3 col = concrete_base * brick_albedo;
		col *= 1.0 + (patch - 0.5) * 0.14;
		col *= 1.0 + (mottle - 0.5) * 0.10;
		col *= 1.0 + (grain - 0.5) * 0.08;
		col *= 1.0 + (micro - 0.5) * 0.05;
		col *= vec3(1.04, 1.0, 0.92);
		col *= 1.0 + (patch - 0.5) * 0.08;

		float bright = smoothstep(0.70, 0.92, speck * 0.6 + micro * 0.4);
		float dark = smoothstep(0.30, 0.08, speck_b * 0.6 + micro * 0.4);
		col = mix(col, concrete_light * brick_albedo, bright * 0.30);
		col = mix(col, concrete_dark * brick_albedo, dark * 0.30);

		float brick_tone = hash21(bid * 1.37 + vec2(7.3, 2.9)) - 0.5;
		col *= 1.0 + brick_tone * 0.06;

		float sheen = smoothstep(0.34, 0.82,
			vnoise(w * 0.00055 + vec2(19.3, 7.1)) * 0.62 + patch * 0.38);
		float sheen_pick = smoothstep(0.55, 0.95, speck * 0.55 + micro * 0.45);
		float rough = 0.90 - sheen * 0.16 - sheen_pick * 0.06;
		float spec = 0.46 + sheen * 0.12 + sheen_pick * 0.06;
		col *= 1.0 - sheen * 0.035;

		// Recessed mortar joints (fade out once subpixel, like sidewalk joints).
		float x = clamp(mortar_dist / hw, 0.0, 1.0);
		float depth = 1.0 - x * x * (3.0 - 2.0 * x);
		float aa = max(fwidth(mortar_dist), 0.35);
		float keep = clamp(hw / aa, 0.0, 1.0);
		depth *= keep * (1.0 - smoothstep(hw - aa, hw + aa, mortar_dist));
		col *= 1.0 - mortar_darken * (0.62 * depth + 0.38 * depth * depth);
		float lip = smoothstep(0.0, 0.10, x) * (1.0 - smoothstep(0.10, 0.42, x));
		col = mix(col, concrete_light * brick_albedo, lip * 0.05);
		rough += depth * 0.10;
		spec *= 1.0 - depth * 0.30;

		vec2 n_xz = vec2((micro - 0.5) * 0.06 + (grain - 0.5) * 0.03,
			(speck - 0.5) * 0.05 + (grain - 0.5) * 0.03);
		// Tilt the mortar walls toward the joint centre (slab-oriented frame,
		// rotated back to world space): the wall normal leans outward, away
		// from the brick centre, so the joint reads recessed like the
		// sidewalk expansion grooves.
		vec2 bc = vec2(brick_size.x * 0.5, brick_size.y * 0.5);
		vec2 away = vec2(lx, ly) - bc;
		float al = length(away);
		vec2 to_joint = (al > 1.0) ? away / al : vec2(0.0);
		vec2 to_joint_w = vec2(to_joint.x * ca - to_joint.y * sa,
			to_joint.x * sa + to_joint.y * ca);
		float wall = 1.5 * sin(clamp(mortar_dist / max(hw, 0.5), 0.0, 1.0) * 3.14159);
		wall *= wall;
		n_xz += to_joint_w * (1.0 - clamp(mortar_dist / max(hw, 0.5), 0.0, 1.0)) * wall * mortar_depth;
		vec3 n_world = normalize(vec3(n_xz.x, 1.0, n_xz.y));
		NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);

		float dither = hash21(FRAGCOORD.xy) - 0.5;
		ALBEDO = col + dither * (3.0 / 255.0);
		ROUGHNESS = clamp(rough, 0.0, 1.0);
		SPECULAR = clamp(spec, 0.0, 1.0);
	}
}
