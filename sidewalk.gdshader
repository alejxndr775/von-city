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
//
// Two finish rules sit on top of the tone:
//  - The slab keeps a broad, ROUGH specular lobe: weathered/polished
//    patches and the bright aggregate picks catch a little more light,
//    like the compacted fines on the asphalt. Concrete is porous, so the
//    lobe stays high-roughness (0.68..0.90): sun and headlights ruffle
//    across the surface instead of it reading dead flat, but it never
//    turns into wet gloss.
//  - The expansion joints are recessed grooves, not painted lines. A
//    rounded depth profile tilts NORMAL toward the groove centre, the
//    bottom is darkened by contact AO, and a faint chamfered lip catches
//    light on the slab edge. Top-down this reads as a physical dip; the
//    debug orbit camera sees the same walls under the sun.
//
// UV carries the world-space +along tangent on sidewalk strips (packed by
// city_3d.gd _flat_strip) so the groove walls point the right way even
// through curves and rotated roads. Roof caps keep their world-px UVs and
// never read it because show_joints is off.
//
// EXTREME (detail_level 3) switches to a cracked, worn photorealistic pour
// matching the reference: broad gradient-noise patchwork and damp/organic
// staining (no axis-aligned value-noise squares), per-slab tone plus a
// polished wear lift in the slab centres, hairline cell-border cracks with
// tapering life and a patchy fine-crazing mesh, pocks/pits, sparse brown
// leaf-litter flecks, and spalled (chipped, width-wandering) joint edges.
// Relief (grain, stains, cracks, pits, joints) feeds a height-derived
// world-space NORMAL via screen derivatives, so cracks and joints catch
// real directional light instead of being painted dark lines. Fine detail
// fades by the true pixel footprint so distant slabs never shimmer.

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
uniform float joint_darken = 0.48; // contact AO at the groove bottom
uniform float joint_depth = 0.30; // groove wall tilt (horizontal per up)

// Procedural detail budget (quality.gd `shader_detail`): 2 = full grain stack,
// 1/0 = one noise field reused across the grain terms. 3 = extreme cracked,
// worn photorealistic pour (see above). Sidewalks cover a
// large slice of a top-down frame, so their per-pixel noise is a real cost on
// fill-rate-bound hardware.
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

// Distance to the nearest border of a jittered cell lattice, in cell units:
// ~0 on a border, growing toward a cell middle. Cracks follow the borders,
// giving branching Y-junctions with no texture and no UV seams.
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

	if (detail_level >= 3) {
		float footprint = length(fwidth(w));
		float crack_aa = max(footprint * 0.70, 0.30);

		// Warped domain so weathering never reads as axis-aligned squares.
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

		vec3 col = concrete_base;
		col *= 1.0 + (macro - 0.5) * 0.22;
		col *= 1.0 + (clumps - 0.5) * 0.18;
		col *= 1.0 + (meso - 0.5) * 0.12;
		col *= 1.0 + (grain - 0.5) * 0.08;
		col *= 1.0 + (micro - 0.5) * 0.05;
		// Warm grade on every tier: warm poured-concrete cast + stronger
		// weathering variation.
		col *= vec3(1.04, 1.0, 0.92);
		col *= 1.0 + (macro - 0.5) * 0.08;

		// Damp/organic staining: broad soft blotches plus a darker damp core
		// where the patch field and the meso grain agree.
		float stain_field = gnoise(dw * 0.0032 + vec2(23.7, 5.4), 1.8) * 0.66
			+ gnoise(dw * 0.019 + vec2(4.8, 27.2), 1.5) * 0.34;
		float stain = smoothstep(0.52, 0.82, stain_field);
		vec3 stain_col = col * vec3(0.84, 0.82, 0.80);
		col = mix(col, stain_col, stain * 0.55);
		float blotch = smoothstep(0.68, 0.90, stain_field) * smoothstep(0.50, 0.75, meso);
		col *= 1.0 - blotch * 0.10;

		// Sparse aggregate speckles: bright flecks + dark pits.
		float bright = smoothstep(0.70, 0.92, speck * 0.6 + micro * 0.4);
		float dark = smoothstep(0.30, 0.08, speck_b * 0.6 + micro * 0.4);
		col = mix(col, concrete_light, bright * 0.30);
		col = mix(col, concrete_dark, dark * 0.30);

		// Small pocks: sparse dark pits that only resolve up close.
		float pit_n = vnoise(w * 0.21 + vec2(11.3, 6.7)) * 0.65 + micro * 0.35;
		float pit_fade = 1.0 - smoothstep(6.0, 14.0, footprint);
		float pit = smoothstep(0.82, 0.94, pit_n) * pit_fade;
		col *= 1.0 - pit * 0.35;

		// Sparse brown leaf-litter / rust flecks, like the verge debris that
		// collects along the curb in the reference.
		float leaf_n = vnoise(w * 0.06 + vec2(3.1, 21.7));
		float leaf_zone = smoothstep(0.55, 0.75, gnoise(w * 0.004 + vec2(9.3, 1.1), 1.6));
		float leaf = smoothstep(0.76, 0.90, leaf_n * 0.7 + micro * 0.3) * leaf_zone;
		leaf *= 1.0 - smoothstep(10.0, 22.0, footprint);
		col = mix(col, vec3(0.30, 0.19, 0.10), leaf * 0.45);

		// Per-slab tone + a polished wear lift in the slab centres where
		// foot traffic burnishes the pour (the reference slabs read lighter
		// mid-span and darker toward the joints).
		float along = UV2.y;
		float ph = fract(along / joint_spacing);
		float slab_id = floor(along / joint_spacing);
		float slab_tone = hash21(vec2(slab_id, 7.3)) - 0.5;
		col *= 1.0 + slab_tone * 0.09;
		float wear = 1.0 - smoothstep(0.0, 0.55, abs(ph - 0.5));
		wear *= 0.45 + 0.55 * smoothstep(0.30, 0.70, clumps);
		col *= 1.0 + wear * 0.045;

		// --- recessed expansion joints, spalled ---
		// Real joint edges chip: the groove width wanders along its length
		// and a torn lighter halo marks where the arris broke away.
		float joint_keep = 0.0;
		float joint_depth_v = 0.0;
		float spall = 0.0;
		if (show_joints) {
			float d = (ph < 0.5 ? ph : ph - 1.0) * joint_spacing;
			float ad = abs(d);
			float hw = joint_width * 0.5;
			float chip_n = vnoise(vec2(along * 0.06, dot(w, vec2(0.013, 0.017))));
			float hw_eff = hw * (0.75 + 0.70 * chip_n);
			float x = clamp(ad / max(hw_eff, 0.5), 0.0, 1.0);
			float depth = 1.0 - x * x * (3.0 - 2.0 * x);
			float aa = max(fwidth(ad), 0.35);
			float keep = clamp(hw_eff / aa, 0.0, 1.0);
			depth *= keep * (1.0 - smoothstep(hw_eff - aa, hw_eff + aa, ad));
			joint_keep = depth;
			joint_depth_v = depth;
			col *= 1.0 - joint_darken * (0.62 * depth + 0.38 * depth * depth);
			float lip = smoothstep(0.0, 0.10, x) * (1.0 - smoothstep(0.10, 0.42, x));
			col = mix(col, concrete_light, lip * 0.05);
			// Torn spall halo just outside the groove on chipped stretches.
			float halo_r = hw_eff + 26.0 + chip_n * 22.0;
			spall = (1.0 - smoothstep(hw_eff, halo_r, ad)) * smoothstep(0.55, 0.85, chip_n);
			spall *= 1.0 - depth;
			col = mix(col, concrete_light * 0.92, spall * 0.28);
			col *= 1.0 - spall * 0.06;
		}

		// --- hairline cracks: warped cell borders, tapered runs ---
		// One ~640 px lattice gives roughly one wandering crack per slab on
		// the stretches the zone field leaves broken; `crack_life` tapers
		// runs out so the web breaks into dead-ending branches instead of a
		// closed mud-crack lattice.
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
		// Fine crazing mesh between the main runs, gated to patches.
		float fine_zone = smoothstep(0.31, 0.56, fbm2(w * 0.0031 + vec2(88.1, 15.7)));
		float fine_d = abs(fbm2(w * 0.0085 + vec2(3.7, 91.3)) - 0.50);
		float fine_hi = 0.030 + crack_aa * 0.012;
		float crazing = (1.0 - smoothstep(0.003, fine_hi, fine_d))
			* fine_zone * (0.45 + 0.55 * crack_zone) * 0.55
			* clamp(1.0 / (1.0 + crack_aa * 0.20), 0.30, 1.0);
		crazing *= 1.0 - smoothstep(10.0, 24.0, footprint);
		vec3 crack_col = concrete_dark * 0.55;
		crack_col *= 0.85 + 0.30 * vnoise(w * 0.045 + vec2(8.3, 37.1));
		col = mix(col, crack_col, clamp(crack * 0.85 + crazing * 0.55, 0.0, 1.0));

		// --- broad rough specular sheen ---
		float sheen = smoothstep(0.34, 0.82,
			vnoise(w * 0.00055 + vec2(19.3, 7.1)) * 0.62 + macro * 0.38);
		float sheen_pick = smoothstep(0.55, 0.95, speck * 0.55 + micro * 0.45);
		float rough = 0.90 - sheen * 0.16 - sheen_pick * 0.06;
		float spec = 0.46 + sheen * 0.12 + sheen_pick * 0.06;
		col *= 1.0 - sheen * 0.035;
		// Foot-polished centres gloss up a touch; cracks, pits, crazing and
		// joints stay dusty and matte.
		rough -= wear * 0.06;
		spec += wear * 0.04;
		rough += joint_depth_v * 0.10 + crack * 0.12 + crazing * 0.08 + pit * 0.10;
		spec *= 1.0 - joint_depth_v * 0.30;
		spec *= 1.0 - clamp(crack + crazing * 0.5 + pit * 0.5, 0.0, 1.0) * 0.35;

		// Height-derived normal: grain + stain undulation minus the recessed
		// features, recovered from screen derivatives (no extra evaluations).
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
		// Broad tonal patches (weathering) + medium mottling.
		float patch = vnoise(w * 0.0016 + vec2(5.2, 1.7));
		float mottle;
		float grain;
		float micro;
		float speck;
		float speck_b;
		if (detail_level >= 2) {
			mottle = vnoise(w * 0.011 + vec2(9.4, 3.3));
			// Fine grain down to a few px.
			grain = vnoise(w * 0.045 + vec2(2.6, 8.8));
			micro = vnoise(w * 0.16 + vec2(7.1, 4.9));
			speck = vnoise(w * 0.09 + vec2(12.3, 6.1));
			speck_b = vnoise(w * 0.09 + vec2(4.7, 13.5));
		} else {
			// Low: the broad patch field plus one mid grain carry the read; the
			// sub-pixel octaves are invisible at gameplay zoom.
			mottle = vnoise(w * 0.011 + vec2(9.4, 3.3));
			grain = vnoise(w * 0.045 + vec2(2.6, 8.8));
			micro = grain;
			speck = grain;
			speck_b = patch;
		}

		vec3 col = concrete_base;
		col *= 1.0 + (patch - 0.5) * 0.14;
		col *= 1.0 + (mottle - 0.5) * 0.10;
		col *= 1.0 + (grain - 0.5) * 0.08;
		col *= 1.0 + (micro - 0.5) * 0.05;
		// Warm grade on every tier: warm poured-concrete cast + stronger
		// weathering variation.
		col *= vec3(1.04, 1.0, 0.92);
		col *= 1.0 + (patch - 0.5) * 0.08;

		// Sparse aggregate speckles: bright flecks + dark pits.
		float bright = smoothstep(0.70, 0.92, speck * 0.6 + micro * 0.4);
		float dark = smoothstep(0.30, 0.08, speck_b * 0.6 + micro * 0.4);
		col = mix(col, concrete_light, bright * 0.30);
		col = mix(col, concrete_dark, dark * 0.30);

		// --- broad rough specular sheen ---
		// The pour is matte overall, but compacted/rain-washed stretches and
		// the exposed aggregate picks keep a faint broad lobe. Drive it from
		// the same low-frequency fields as the tone so the sheen bands line
		// up with the weathering instead of reading as a separate layer. Keep
		// the roughness high (0.72..0.90) so this is diffuse concrete sheen,
		// not wet gloss.
		float sheen = smoothstep(0.34, 0.82,
			vnoise(w * 0.00055 + vec2(19.3, 7.1)) * 0.62 + patch * 0.38);
		float sheen_pick = smoothstep(0.55, 0.95, speck * 0.55 + micro * 0.45);
		float rough = 0.90 - sheen * 0.16 - sheen_pick * 0.06;
		float spec = 0.46 + sheen * 0.12 + sheen_pick * 0.06;
		// Sheen patches read a hair darker so the highlights lift them back
		// without lightening the whole slab.
		col *= 1.0 - sheen * 0.035;

		// --- recessed expansion joints ---
		// Signed world tilt along the strip (0 = flat slab surface).
		float joint_tilt = 0.0;
		vec2 tilt_dir = vec2(0.0);
		if (show_joints) {
			float along = UV2.y;
			float ph = fract(along / joint_spacing);
			// Signed px from the nearest joint; each slab runs from
			// -spacing/2 to +spacing/2 between two joints.
			float d = (ph < 0.5 ? ph : ph - 1.0) * joint_spacing;
			float ad = abs(d);
			float hw = joint_width * 0.5;
			// Rounded dish profile: 1 at the groove bottom, 0 at the surface.
			float x = clamp(ad / hw, 0.0, 1.0);
			float depth = 1.0 - x * x * (3.0 - 2.0 * x);
			// Real world-pixel footprint: fade the groove out once it is
			// subpixel so distant slabs do not shimmer or read as stripes.
			float aa = max(fwidth(ad), 0.35);
			float keep = clamp(hw / aa, 0.0, 1.0);
			depth *= keep * (1.0 - smoothstep(hw - aa, hw + aa, ad));
			// Wall slope: zero at the bottom and at the top lip (a smooth dish,
			// not a crease), steepest mid-wall, pointing toward the joint centre
			// on both sides as the surface falls away into the groove.
			float wall = 1.5 * sin(x * PI) * sin(x * PI);
			joint_tilt = -sign(d) * wall * joint_depth;
			tilt_dir = length(UV) > 1e-4 ? normalize(UV) : vec2(1.0, 0.0);

			// Slight per-slab tone shift sells the separate pavers.
			float slab_id = floor(along / joint_spacing);
			float slab_tone = hash21(vec2(slab_id, 7.3)) - 0.5;
			col *= 1.0 + slab_tone * 0.06;

			// Contact AO: darkest at the groove bottom, easing onto the slab.
			// Much deeper than the old flat 18% tint so the joint reads as a
			// physical dip rather than a drawn line.
			col *= 1.0 - joint_darken * (0.62 * depth + 0.38 * depth * depth);
			// Chamfered lip just outside the groove catches a little light.
			float lip = smoothstep(0.0, 0.10, x) * (1.0 - smoothstep(0.10, 0.42, x));
			col = mix(col, concrete_light, lip * 0.05);
			// Groove walls are dustier/rougher than the polished slab.
			rough += depth * 0.10;
			spec *= 1.0 - depth * 0.30;
		}

		// Micro relief + the recessed groove walls. NOTE: NORMAL is view-space;
		// build the normal in world space and rotate it through VIEW_MATRIX so
		// the debug orbit camera sees the same groove walls as the top-down
		// gameplay camera. (The old shader left NORMAL flat.)
		vec2 n_xz = vec2((micro - 0.5) * 0.06 + (grain - 0.5) * 0.03,
			(speck - 0.5) * 0.05 + (grain - 0.5) * 0.03);
		n_xz += tilt_dir * joint_tilt;
		vec3 n_world = normalize(vec3(n_xz.x, 1.0, n_xz.y));
		NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);

		// 8-bit output can band a shallow lighting ramp into contour lines (the
		// recessed joint is exactly such a ramp). A sub-LSB per-pixel dither
		// breaks those bands into harmless grain; concrete is grainy anyway.
		float dither = hash21(FRAGCOORD.xy) - 0.5;
		ALBEDO = col + dither * (3.0 / 255.0);
		ROUGHNESS = clamp(rough, 0.0, 1.0);
		SPECULAR = clamp(spec, 0.0, 1.0);
	}
}
