shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Truncated-dome tactile paving at crosswalk curb ramps and rounded corners,
// tinted the reference corner band's dusty brick red. The pads are flat quads
// clipped to the sidewalk corner; the dome relief is shaded, not modelled, so a
// corner full of ramps costs no extra geometry beyond the pad quads (the same
// relief pass the old yellow pads used).
//
// UV2 carries the pad's local px coordinates along its own two axes: the
// zebra's across/along directions on a straight landing, and (distance in from
// the curb, arc length) on a curved corner pad. The corner band uses one along
// coordinate per arc angle for both edges so the rows stay radial and the domes
// stay round instead of shearing into ellipses. World position drives the
// weathering noise, so pads share the city's ground-scale grain.

varying vec2 pad_uv;
varying vec2 world_xz;

// NOTE: uniforms below are LINEAR-space values (no source_color hint), like
// sidewalk.gdshader: 0.62 sRGB ~= 0.34 linear. The brick red therefore sits
// well below the old yellow pad's 0.68/0.55/0.05 so the band reads a little
// darker than the concrete, as in the reference.
uniform vec3 pad_base = vec3(0.405, 0.195, 0.160);
uniform vec3 pad_gap = vec3(0.310, 0.142, 0.116);
uniform vec3 pad_grime = vec3(0.240, 0.170, 0.145);
uniform float dome_pitch = 29.3333; // px between dome centres
uniform float dome_radius = 11.0; // px dome radius (< pitch/2)
uniform float dome_tilt = 0.62; // strength of the shaded dome normal
uniform float dome_fade_px = 2.5; // subpixel dome detail fades out below this

// Procedural detail budget (quality.gd `shader_detail`): 2 = full grain
// stack, 1/0 reuse one noise field for the fine terms.
uniform int detail_level = 2;

void vertex() {
	pad_uv = UV2;
	world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
}

float hash21(vec2 p) {
	// Precision-safe for large world coords (see the road shader).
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

	// Local dome grid. Each cell centres one truncated dome.
	vec2 g = pad_uv / dome_pitch;
	vec2 local = (fract(g) - 0.5) * dome_pitch;
	float r = length(local) / dome_radius;
	// Fade the relief out once a dome is only a couple of pixels across so
	// distant pads read as flat brick instead of shimmering dots.
	float px = max(fwidth(r), 0.0001);
	float vis = smoothstep(dome_fade_px, dome_fade_px * 0.35, px);

	// Rounded dome edge, anti-aliased. `side` also drives the shading.
	float aa = max(fwidth(r), 0.02);
	float mask = 1.0 - smoothstep(1.0 - aa, 1.0, r);
	float dome = sqrt(max(0.0, 1.0 - r * r));
	float side = smoothstep(0.42, 0.98, r) * mask;
	// Shade the dome skirt as a soft groove between bumps even when the dome
	// shape has faded out, so the band never reads as a flat fill.
	float groove = smoothstep(0.78, 1.0, r) * mix(0.35, 1.0, vis);

	// Weathering: broad grime + fine grain, shared with the concrete family.
	float grime = vnoise(w * 0.0022 + vec2(4.3, 9.1));
	float grain = vnoise(w * 0.031 + vec2(2.7, 5.9));
	float speck = vnoise(w * 0.11 + vec2(8.2, 3.4));

	vec3 col = mix(pad_gap, pad_base, mask);
	// Dome tops catch light; the gaps between them hold shadow.
	col *= 0.93 + 0.10 * dome * mix(0.35, 1.0, vis);
	col *= 1.0 - groove * 0.12 * mix(0.3, 1.0, vis);
	col *= 0.92 + grime * 0.18;
	if (detail_level >= 1) {
		col *= 0.95 + grain * 0.09;
		// Worn specks: a few dark scuffs reveal the concrete under the paint.
		col = mix(col, pad_gap * 1.25,
			smoothstep(0.80, 0.96, speck) * 0.16);
	}
	// A broad dust film settles on the band, the way street grit mutes the
	// reference's paving.
	col = mix(col, pad_grime,
		smoothstep(0.65, 0.98, grime * 0.7 + grain * 0.3) * 0.18);

	// World-space dome normal rotated into view space (top-down and the
	// debug orbit camera see the same relief).
	vec2 n_xz = (local / max(dome_radius, 1.0)) * side * dome_tilt * vis;
	vec3 n_world = normalize(vec3(n_xz.x, 1.0, n_xz.y));
	NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);

	float rough = 0.72 + grain * 0.10 + groove * 0.06;
	// 8-bit output dither, same reason as the sidewalk shader.
	float dither = hash21(FRAGCOORD.xy) - 0.5;
	ALBEDO = col + dither * (3.0 / 255.0);
	ROUGHNESS = clamp(rough, 0.0, 1.0);
	SPECULAR = clamp(0.40 + dome * 0.06, 0.0, 1.0);
}
