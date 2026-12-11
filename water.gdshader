shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Fancy top-down ocean: vertex Gerstner-lite swells + fragment ripple
// normals, deep/shallow body color, whitecaps, sun glitter, and a
// procedural sky reflected in the surface.
//
// The CityCam3D looks straight down, so a real reflected skybox sample
// would just return the ground. Instead we fake the mirror: the
// world-space reflection vector R = reflect(-V, N) points back up at the
// sky that *would* be above the camera, and we evaluate a procedural
// gradient + sun + drifting FBM clouds along R. Wave normals tilt R, so
// clouds shimmer and break up exactly like a real reflection.
// Same smooth value-noise family as the grass/road/sand shaders, so
// nothing aliases when minified.

varying vec2 world_xz;
varying float wave_h; // -1..1 crest factor from the vertex swells

// Water body.
uniform vec3 deep_color : source_color = vec3(0.035, 0.17, 0.38);
uniform vec3 shallow_color : source_color = vec3(0.10, 0.42, 0.55);
uniform vec3 foam_color : source_color = vec3(0.92, 0.96, 0.98);

// Procedural sky seen in the reflection.
uniform vec3 sky_zenith : source_color = vec3(0.20, 0.45, 0.85);
uniform vec3 sky_horizon : source_color = vec3(0.65, 0.82, 0.95);
uniform vec3 cloud_color : source_color = vec3(1.0, 1.0, 1.0);
uniform vec3 cloud_shadow : source_color = vec3(0.55, 0.62, 0.75);
uniform vec3 sun_color : source_color = vec3(1.0, 0.95, 0.85);
// Points *toward* the sun (matches the scene DirectionalLight3D).
uniform vec3 sun_direction = vec3(0.45, 0.72, 0.35);

// swell: 0 = glassy, 1 = default, 2 = stormy.
uniform float swell = 1.0;
uniform float cloud_coverage = 0.48;
uniform float cloud_scale = 0.55;
uniform float reflection_strength = 0.65;
uniform vec2 wind_direction = vec2(1.0, 0.35);

// Procedural detail budget (quality.gd `shader_detail`): 2 = full 5-octave
// FBM cloud field + 3-octave ripple normal per pixel, 1/0 = single-octave
// value noise. The ocean fills the frame at the coast, and its cloud FBM is
// the most expensive single shader in the project.
uniform int detail_level = 2;

void vertex() {
	vec2 wxz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
	world_xz = wxz;

	// 4 directional swells, wavelengths ~700..6000px so they survive the
	// subdivided ocean mesh (see _build_water). Amplitudes sum to ~14px,
	// keeping crests well below the beach lip at y=-10.
	vec2 d1 = normalize(vec2(1.0, 0.3));
	vec2 d2 = normalize(vec2(-0.7, 1.0));
	vec2 d3 = normalize(vec2(0.5, -1.0));
	vec2 d4 = normalize(vec2(1.0, 1.0));
	float p1 = dot(d1, wxz) * 0.00105 + TIME * 1.1;
	float p2 = dot(d2, wxz) * 0.00196 + TIME * 1.6;
	float p3 = dot(d3, wxz) * 0.00419 + TIME * 2.2;
	float p4 = dot(d4, wxz) * 0.00898 + TIME * 2.9;
	float h = sin(p1) * 6.0 + sin(p2) * 4.0 + sin(p3) * 2.5 + sin(p4) * 1.5;
	VERTEX.y += h * swell;
	wave_h = h / 14.0;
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
	for (int i = 0; i < 5; i++) {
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
	vec2 w = world_xz;
	vec2 wind = normalize(wind_direction) * TIME * 160.0;

	// --- analytic swell slope (matches vertex) for the base normal ---
	vec2 d1 = normalize(vec2(1.0, 0.3));
	vec2 d2 = normalize(vec2(-0.7, 1.0));
	vec2 d3 = normalize(vec2(0.5, -1.0));
	vec2 d4 = normalize(vec2(1.0, 1.0));
	float p1 = dot(d1, w) * 0.00105 + TIME * 1.1;
	float p2 = dot(d2, w) * 0.00196 + TIME * 1.6;
	float p3 = dot(d3, w) * 0.00419 + TIME * 2.2;
	float p4 = dot(d4, w) * 0.00898 + TIME * 2.9;
	vec2 grad = d1 * (cos(p1) * 6.0 * 0.00105)
		+ d2 * (cos(p2) * 4.0 * 0.00196)
		+ d3 * (cos(p3) * 2.5 * 0.00419)
		+ d4 * (cos(p4) * 1.5 * 0.00898);
	grad *= swell;

	// --- fine ripple detail: two scrolling noises, small but visible ---
	// Full: 7 fbm3 evaluations (21 octaves). Mid/low: one value-noise sample
	// per axis, which keeps the swell normal alive at a fraction of the cost.
	float e = 18.0;
	vec2 q1 = w * 0.012 + wind * 0.012 + vec2(3.1, 7.7);
	vec2 q2 = w * 0.031 - wind * 0.021 + vec2(9.2, 1.7);
	float n0 = detail_level >= 2
		? fbm3(q1) * 0.65 + fbm3(q2) * 0.35
		: vnoise(q1) * 0.65 + vnoise(q2) * 0.35;
	if (detail_level >= 2) {
		float nx = fbm3(q1 + vec2(e * 0.012, 0.0)) * 0.65 + fbm3(q2 + vec2(e * 0.031, 0.0)) * 0.35 - n0;
		float nz = fbm3(q1 + vec2(0.0, e * 0.012)) * 0.65 + fbm3(q2 + vec2(0.0, e * 0.031)) * 0.35 - n0;
		grad += vec2(nx, nz) * (3.2 / max(e, 1.0)) * 6.0;
	} else {
		float nx = vnoise(q1 + vec2(e * 0.012, 0.0)) - n0;
		float nz = vnoise(q1 + vec2(0.0, e * 0.012)) - n0;
		grad += vec2(nx, nz) * (3.2 / max(e, 1.0)) * 6.0;
	}

	vec3 Nw = normalize(vec3(-grad.x, 1.0, -grad.y));
	vec3 world_pos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 Vw = normalize(CAMERA_POSITION_WORLD - world_pos);
	float ndv = max(dot(Nw, Vw), 0.0);

	// --- water body: depth-ish gradient from swell + large patchiness ---
	float patch = detail_level >= 2 ? fbm(w * 0.0006 + vec2(5.2, 1.7))
		: vnoise(w * 0.0006 + vec2(5.2, 1.7));

	float body_mix = clamp(0.5 + wave_h * 0.55 + (patch - 0.5) * 0.7, 0.0, 1.0);
	vec3 body = mix(deep_color, shallow_color, body_mix);

	// --- procedural sky along the mirror direction ---
	vec3 sundir = normalize(sun_direction);
	vec3 R = reflect(-Vw, Nw);
	R.y = abs(R.y) + 0.18;
	R = normalize(R);
	vec3 sky_grad = mix(sky_horizon, sky_zenith, pow(clamp(R.y, 0.0, 1.0), 0.6));
	float sun_d = max(dot(R, sundir), 0.0);
	sky_grad += sun_color * (pow(sun_d, 700.0) * 1.4 + pow(sun_d, 24.0) * 0.22);

	// --- clouds: drift with wind, distorted by the wave normal ---
	vec2 wdir = normalize(wind_direction + vec2(0.0001, 0.0));
	vec2 sky_uv = w * 0.00010 * cloud_scale
		+ (R.xz / max(R.y, 0.35)) * 0.55 * cloud_scale
		+ wdir * TIME * 0.008
		+ Nw.xz * 0.35;
	float cl = detail_level >= 2
		? fbm(sky_uv * 3.0 + fbm(sky_uv * 6.7) * 0.8)
		: vnoise(sky_uv * 3.0);
	float clouds = smoothstep(1.0 - cloud_coverage - 0.28, 1.0 - cloud_coverage + 0.28, cl);
	float cloud_shade = detail_level >= 2
		? fbm(sky_uv * 5.0 - wdir * TIME * 0.012)
		: vnoise(sky_uv * 5.0 - wdir * TIME * 0.012);

	vec3 cloud_col = mix(cloud_shadow, cloud_color, smoothstep(0.25, 0.85, cloud_shade * 0.6 + clouds * 0.55));
	// Silver lining toward the sun.
	cloud_col += sun_color * pow(sun_d, 8.0) * 0.35 * clouds;
	vec3 sky = mix(sky_grad, cloud_col, clouds);

	// --- fresnel: boosted so the top-down camera still sees the sky ---
	float fres = 0.28 + 0.72 * pow(1.0 - ndv, 3.0);
	fres = clamp(fres * reflection_strength + 0.12, 0.0, 1.0);
	vec3 col = mix(body, sky, fres);

	// --- whitecaps on crests + sun glitter ---
	float streak = detail_level >= 2
		? fbm3(vec2(dot(w, normalize(vec2(0.8, 0.6))) * 0.008 - TIME * 0.35, dot(w, normalize(vec2(-0.6, 0.8))) * 0.002))
		: vnoise(vec2(dot(w, normalize(vec2(0.8, 0.6))) * 0.008 - TIME * 0.35, dot(w, normalize(vec2(-0.6, 0.8))) * 0.002));
	float caps = smoothstep(0.55, 0.95, wave_h * 0.5 + 0.5 + (streak - 0.5) * 0.55);
	col = mix(col, foam_color, caps * 0.55);
	float glitter = pow(sun_d, 900.0) * 2.2 + pow(sun_d, 90.0) * 0.30;
	col += sun_color * glitter * (0.5 + 0.5 * n0);

	ALBEDO = col;
	// NOTE: NORMAL is view-space. The CityCam3D is fixed top-down
	// (pitch -90: world +X -> view +X, world +Z -> view -Y,
	// world +Y -> view +Z), so world tilt (nx, 1, nz) is written
	// here as view-space (nx, -nz, 1) — same as the road shader.
	NORMAL = normalize(vec3(-grad.x, grad.y, 1.0));
	ROUGHNESS = clamp(0.16 + (1.0 - fres) * 0.12 + (1.0 - n0) * 0.08, 0.05, 0.5);
	SPECULAR = 0.6;
	METALLIC = 0.0;
}
