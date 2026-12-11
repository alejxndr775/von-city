shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Painted traffic-car shell (the "Body" layer from car_body.svg).
//
// Base pass preserved from the old flat material: texture alpha scissor,
// sun/moon lighting and shadows, cull disabled. On top of the paint this
// evaluates the sky that *would* be above the camera and lays a very faint
// cloud reflection over it - the same mirror trick as water.gdshader. The
// gameplay Camera3D looks straight down, so a real skybox reflection would
// just sample the ground; instead the world-space reflection vector points
// up at a procedural sky/cloud field, and a tiny orange-peel normal wobble
// breaks the reflection into paint-like glints rather than one flat mirror.
//
// The cloud pattern is anchored to the car's own UVs (with a per-car seed
// from car.gd) so it stays stable on the paint while driving instead of
// streaming/flickering past; a slow TIME drift keeps it alive. The
// reflection vector adds the panel-scale break-up. Reflection strength is
// deliberately low: this is a subtle sheen that lifts the paint, not a
// mirror. ActorMirror3D's edge-light next_pass is moved onto this material
// by car.gd, so the stylized rim still works.

uniform sampler2D albedo_texture : source_color, filter_linear, repeat_disable;
uniform vec4 tint : source_color = vec4(1.0);
// Gentle lift on top of the traffic tint (keeps cars from going muddy).
uniform float paint_lift : hint_range(0.8, 1.3) = 1.05;

// Procedural sky seen in the paint. Keep it close to the water shader's
// defaults so cars and the ocean around them reflect the same world.
uniform vec3 sky_color : source_color = vec3(0.58, 0.74, 0.95);
uniform vec3 cloud_color : source_color = vec3(1.0, 1.0, 1.0);
uniform vec3 cloud_shadow : source_color = vec3(0.60, 0.66, 0.78);
uniform vec3 sun_color : source_color = vec3(1.0, 0.95, 0.85);
// Points *toward* the sun (matches water.gdshader / the scene light).
uniform vec3 sun_direction = vec3(0.45, 0.72, 0.35);

// Per-car pattern offset (set by car.gd) so not every car mirrors the same
// cloud patch.
uniform vec2 cloud_seed = vec2(0.0);
uniform float cloud_scale : hint_range(0.2, 4.0) = 1.0;
uniform float reflection_strength : hint_range(0.0, 1.0) = 0.50;
uniform vec2 wind_direction = vec2(1.0, 0.35);
uniform float wind_speed = 0.02;

uniform float roughness : hint_range(0.0, 1.0) = 0.55;
uniform float specular : hint_range(0.0, 1.0) = 0.30;

varying vec3 world_pos;
varying vec3 world_normal;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
}

float hash21(vec2 p) {
	// Precision-safe for large world coords (see the road/water shaders).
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
	vec4 tex = texture(albedo_texture, UV);
	ALPHA = tex.a;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
	if (tex.a < 0.5) {
		discard;
	}

	vec3 paint = tex.rgb * tint.rgb * paint_lift;

	// Orange-peel clearcoat: a tiny local normal wobble so the reflected
	// sky breaks into soft glints across the panel instead of one flat
	// mirror patch. UV-anchored, so it stays with the car as it drives.
	vec3 N = normalize(world_normal);
	vec2 peel = UV * 18.0;
	float pe = 0.09;
	float pn = fbm3(peel);
	float pnx = fbm3(peel + vec2(pe, 0.0)) - pn;
	float pnz = fbm3(peel + vec2(0.0, pe)) - pn;
	N = normalize(N + vec3(pnx, 0.0, pnz) * 0.30);

	vec3 V = normalize(CAMERA_POSITION_WORLD - world_pos);
	float ndv = clamp(dot(N, V), 0.0, 1.0);

	// Mirror direction. Under the straight-down gameplay camera it points
	// back up at the sky above the camera; the clamped +Y keeps it there
	// if the debug orbit camera looks from the side.
	vec3 R = reflect(-V, N);
	R.y = abs(R.y) + 0.30;
	R = normalize(R);

	// Clouds: UV-anchored on the panel (with a per-car seed) so the pattern
	// stays put while driving; the slow wind drift keeps it alive, and the
	// reflection-vector offset adds car-local break-up.
	vec2 wind = normalize(wind_direction + vec2(0.0001, 0.0))
		* TIME * wind_speed;
	vec2 sky_uv = UV * vec2(3.2, 1.48) * cloud_scale
		+ cloud_seed
		+ wind
		+ R.xz * 0.60
		+ N.xz * 0.35;
	float cl = fbm(sky_uv + fbm(sky_uv * 2.3) * 0.6);
	float clouds = smoothstep(0.46, 0.66, cl);
	float shade = fbm(sky_uv * 2.7 - wind * 0.6);
	vec3 cloud_col = mix(cloud_shadow, cloud_color,
		smoothstep(0.25, 0.85, shade * 0.6 + clouds * 0.55));

	vec3 sundir = normalize(sun_direction);
	float sun_d = max(dot(R, sundir), 0.0);
	vec3 sky = mix(sky_color, cloud_col, clouds);
	sky += sun_color * pow(sun_d, 24.0) * 0.18;

	// Fresnel: a horizontal roof seen from straight above still catches a
	// little sky; angled panels/debug-camera views catch more.
	float fres = 0.30 + 0.70 * pow(1.0 - ndv, 3.0);
	float cloud_light = clamp(reflection_strength * (0.55 + 0.45 * fres)
		* (0.35 + 0.65 * clouds), 0.0, 0.60);
	// Brighten the paint first (hue-preserving, so a red car stays red in a
	// cloud), then add a small sky tint. Mixing straight toward the sky
	// washed the saturated paints out into pastel grey.
	paint *= 1.0 + cloud_light;
	paint += sky * cloud_light * 0.38;

	ALBEDO = paint;
	ROUGHNESS = roughness;
	SPECULAR = specular;
	METALLIC = 0.0;
}
