shader_type spatial;
// Bark for the low-poly palm trunk cylinders (city_3d.gd `_trunk_cylinder_mesh`).
// The cylinder replaced the pt-1 / pt-1a slice quads, and this pass reproduces
// that art's mottled browns: city_3d.gd `_trunk_palette` samples the real
// pt-1a slice into dark / mid / light tones and feeds them in here, while
// value noise scatters them.
//
// The noise is sampled in WORLD space on purpose. Trunk instances are one unit
// mesh stretched to a tall cylinder (non-uniform instance scale), so local /
// object-space UVs or triplanar projections would smear the pattern vertically
// and show projection seams. A 3D field keeps the spots the same physical size
// on the facets and on the top cap, and gives every palm its own patch.
render_mode cull_disabled, diffuse_burley, specular_disabled;

// Palette tones sampled from pt-1a (city_3d.gd `_trunk_palette`). Values are
// the art's sRGB components used directly as material colours, matching how
// the rest of the stylized city props define theirs.
uniform vec3 palette_dark = vec3(0.267, 0.176, 0.133);
uniform vec3 palette_mid = vec3(0.412, 0.235, 0.153);
uniform vec3 palette_light = vec3(0.408, 0.302, 0.263);
// 1 / noise cell size in world px (city_3d.gd TRUNK_NOISE_CELL).
uniform float noise_scale = 0.1;

varying vec3 world_pos;


float hash13(vec3 p) {
	p = fract(p * 0.3183099 + vec3(0.71, 0.113, 0.419));
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}


float value_noise(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float n000 = hash13(i);
	float n100 = hash13(i + vec3(1.0, 0.0, 0.0));
	float n010 = hash13(i + vec3(0.0, 1.0, 0.0));
	float n110 = hash13(i + vec3(1.0, 1.0, 0.0));
	float n001 = hash13(i + vec3(0.0, 0.0, 1.0));
	float n101 = hash13(i + vec3(1.0, 0.0, 1.0));
	float n011 = hash13(i + vec3(0.0, 1.0, 1.0));
	float n111 = hash13(i + vec3(1.0, 1.0, 1.0));
	return mix(
		mix(mix(n000, n100, f.x), mix(n010, n110, f.x), f.y),
		mix(mix(n001, n101, f.x), mix(n011, n111, f.x), f.y),
		f.z);
}


void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}


void fragment() {
	vec3 p = world_pos * noise_scale;
	// Two octaves: a broad bark mottle plus the finer speckle the slice art
	// carries. The offset breaks the lattice alignment between octaves.
	float n = value_noise(p) * 0.65
		+ value_noise(p * 2.17 + vec3(19.7, 7.3, 11.1)) * 0.35;
	// Soft thresholds keep the art's distinct dark / mid / light spot tones
	// instead of a smooth grey ramp.
	float t1 = smoothstep(0.30, 0.42, n);
	float t2 = smoothstep(0.60, 0.72, n);
	ALBEDO = mix(mix(palette_dark, palette_mid, t1), palette_light, t2);
	ROUGHNESS = 1.0;
	METALLIC = 0.0;
	SPECULAR = 0.0;
}
