shader_type spatial;
// Camera-facing billboard for the palm trunk slices (pt-1 / pt-1a).
//
// The palm is still a flat slice stack (see city_3d.gd `_build_props`), but the
// trunk slices are stamped cut-outs of a round trunk cross-section: drawn as
// flat quads they read as a stack of pancakes as soon as the camera tilts away
// from straight down (the temporary 3D CAM ORBIT slider / debug rig). This
// shader turns those quads into sprites that always turn their face toward the
// main camera, so the trunk keeps a solid silhouette at any tilt.
//
// IMPORTANT: the gameplay camera is straight down, where a camera-facing quad
// lies flat on the ground. That must stay pixel-identical to the old flat
// quad, so the sprite is only lifted (stood on its slice height instead of
// being centred on it) once the camera actually tilts; a standing offset under
// the straight-down camera would slide the trunk north by half a sprite and
// desync it from the 2D collision footprint in prop.gd.
//
// The shadow pass uses the same shader, but billboards against the MAIN
// camera (not the light), so each trunk slice casts the same silhouette the
// player sees. ALPHA is discarded below the scissor threshold in both passes.
render_mode world_vertex_coords, cull_disabled, diffuse_burley, specular_disabled;

// Slice texture (assigned per texture by city_3d.gd).
uniform sampler2D albedo_tex : source_color, filter_linear, repeat_disable;
// Per-slice Scratch brightness tint (same values the flat path passes).
uniform vec4 albedo_color : source_color = vec4(1.0);
// QuadMesh size in local units: the shader rebuilds the quad from UV instead
// of reading VERTEX, so the math never depends on how the engine hands VERTEX
// to a world-coordinate shader (the instance transform is in MODEL_MATRIX).
uniform vec2 sprite_size = vec2(1.0);
// Same 0.5 alpha scissor the batched prop material uses.
uniform float alpha_scissor : hint_range(0.0, 1.0) = 0.5;
// Stylized inner edge light, matching sprite_edge_light.gdshader (the flat
// prop slices get that shader as a next_pass). It is folded into this pass
// because a next_pass would draw the rim on the un-billboarded quad position.
// The direction is projected onto the camera plane in fragment(), so the glow
// stays on the light-facing side while the debug orbit camera tilts.
uniform vec4 edge_color : source_color = vec4(1.0, 0.96, 0.90, 1.0);
uniform float edge_strength : hint_range(0.0, 2.0) = 0.42;
uniform vec3 edge_dir = vec3(0.0, 0.9, 0.42);
// Source texture size in pixels (the quad is sized at tex_size / 4, see
// city_3d.gd), so the rim width can be expressed in texels.
uniform vec2 tex_size = vec2(1.0);
uniform float edge_width_px : hint_range(0.5, 64.0) = 4.5;
uniform float edge_softness : hint_range(0.0, 1.0) = 0.6;

// Camera right/up at the instance, handed to fragment() for the light-side
// projection. The billboard always faces this plane, so it is the sprite's
// true texture frame at every camera tilt.
varying vec3 cam_plane_right;
varying vec3 cam_plane_up;

void vertex() {
	mat3 cam = mat3(MAIN_CAM_INV_VIEW_MATRIX);
	vec3 cam_right = cam[0];
	vec3 cam_up = cam[1];
	vec3 cam_back = cam[2];
	cam_plane_right = cam_right;
	cam_plane_up = cam_up;
	// Local quad position straight from the mesh UV (0..1 across the quad).
	vec2 local = (UV - vec2(0.5)) * sprite_size;
	// Instance scale (the per-slice growth factor g). The flat path also yaws
	// the quad, but a camera-facing sprite ignores that rotation. The basis
	// carries the gap-fill stretch on local Y (see city_3d.gd _build_props).
	float sx = length(MODEL_MATRIX[0].xyz);
	float sy = length(MODEL_MATRIX[1].xyz);
	// 0 = straight down (sprite lies flat like the old disc, centred on its
	// slice, unstretched), 1 = camera looking sideways (sprite stands on its
	// slice and fills the gap to the slice above).
	float tilt = 1.0 - clamp(abs(cam_back.y), 0.0, 1.0);
	float stand = smoothstep(0.0, 0.08, tilt);
	float y_scale = mix(sx, sy, stand);
	vec3 origin = MODEL_MATRIX[3].xyz;
	VERTEX = origin
		+ cam_right * (local.x * sx)
		+ cam_up * (local.y * y_scale
			+ stand * sprite_size.y * y_scale * 0.5);
	NORMAL = cam_back;
}

// Project a world-space direction onto the camera/sprite plane (same math as
// sprite_edge_light.gdshader; UV v runs down, hence the negated Y).
vec2 light_side(vec3 wdir, vec3 ax, vec3 ay) {
	ax /= max(length(ax), 0.00001);
	ay /= max(length(ay), 0.00001);
	vec2 d = vec2(dot(wdir, ax), -dot(wdir, ay));
	float l = length(d);
	if (l < 0.00001) {
		return vec2(0.0);
	}
	return d / l;
}

// Broad half-lobe: full on the light-facing side, feathering just past the
// perpendicular so the rim wraps the shoulder instead of stopping hard.
float side_lobe(vec2 dir, vec2 side) {
	return smoothstep(-0.35, 1.0, dot(dir, side));
}

void fragment() {
	vec4 tex = texture(albedo_tex, UV);
	ALBEDO = albedo_color.rgb * tex.rgb;
	ALPHA = albedo_color.a * tex.a;
	if (ALPHA < alpha_scissor) {
		discard;
	}
	// Match the batched StandardMaterial3D props: rough, no specular.
	ROUGHNESS = 1.0;
	METALLIC = 0.0;
	// Stylized inner rim: two concentric 6-tap alpha rings, directional toward
	// the key light. Same band/falloff as the flat prop and actor passes, so a
	// trunk slice reads like the rest of the stack. Added as emission because
	// this is the single visible pass (no next_pass over a billboard).
	vec2 texel = 1.0 / max(tex_size, vec2(1.0));
	vec2 side = light_side(edge_dir, cam_plane_right, cam_plane_up);
	float band_total = 0.0;
	float band_key = 0.0;
	for (int i = 0; i < 6; i++) {
		float a = float(i) * TAU / 6.0;
		vec2 dir = vec2(cos(a), sin(a));
		float outer = texture(albedo_tex, UV + dir * edge_width_px * texel).a;
		float inner = texture(albedo_tex,
			UV + dir * (edge_width_px * 0.45) * texel).a;
		float band = (1.0 - outer) * 0.7 + (1.0 - inner) * 0.3;
		band_total += band;
		band_key += band * side_lobe(dir, side);
	}
	float inv = 1.0 / max(band_total, 0.0001);
	float edge_fade = smoothstep(0.0, 0.35, band_total);
	float sharp = mix(1.7, 0.55, edge_softness);
	float rim = pow(clamp(band_key * inv, 0.0, 1.0), sharp) * edge_fade;
	EMISSION = edge_color.rgb * edge_color.a * (rim * edge_strength);
	if (!FRONT_FACING) {
		NORMAL = -NORMAL;
	}
}
