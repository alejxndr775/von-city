shader_type canvas_item;
render_mode unshaded;

// Full-screen pause blur.
//
// The pause menu fades this ColorRect in over the whole screen: `amount` is
// the 0..1 open/close animation, so at 0 the shader returns the untouched
// screen (invisible overlay) and at 1 the game behind is a soft, desaturated
// backdrop for the map. The samples are a small two-ring disk blur; the
// `detail_level` switch (pushed from QualitySettings.shader_detail) drops the
// outer ring on LOW so the effect stays cheap on the Chromebook target.
//
// Godot 4's Compatibility renderer supports hint_screen_texture in canvas
// shaders; the back-buffer copy is inserted automatically when this material
// is drawn, so no BackBufferCopy node is needed.

uniform sampler2D screen_texture : hint_screen_texture, repeat_disable, filter_linear;
uniform float blur_amount : hint_range(0.0, 1.0) = 0.0;
uniform float radius_px = 20.0;
uniform float darken : hint_range(0.0, 1.0) = 0.62;
uniform float desaturate : hint_range(0.0, 1.0) = 0.62;
uniform int detail_level = 2;

vec4 blur_sample(vec2 uv, vec2 r) {
	// Ring of 8 taps at radius r (a unit-disk pattern, no sin/cos per pixel).
	vec4 s = texture(screen_texture, uv);
	float w = 1.0;
	s += texture(screen_texture, uv + vec2(r.x, 0.0)) * 0.8; w += 0.8;
	s += texture(screen_texture, uv + vec2(0.70710678 * r.x, 0.70710678 * r.y)) * 0.8; w += 0.8;
	s += texture(screen_texture, uv + vec2(0.0, r.y)) * 0.8; w += 0.8;
	s += texture(screen_texture, uv + vec2(-0.70710678 * r.x, 0.70710678 * r.y)) * 0.8; w += 0.8;
	s += texture(screen_texture, uv + vec2(-r.x, 0.0)) * 0.8; w += 0.8;
	s += texture(screen_texture, uv + vec2(-0.70710678 * r.x, -0.70710678 * r.y)) * 0.8; w += 0.8;
	s += texture(screen_texture, uv + vec2(0.0, -r.y)) * 0.8; w += 0.8;
	s += texture(screen_texture, uv + vec2(0.70710678 * r.x, -0.70710678 * r.y)) * 0.8; w += 0.8;
	return s / w;
}

void fragment() {
	vec2 px = SCREEN_PIXEL_SIZE * radius_px * blur_amount;
	vec4 col = texture(screen_texture, SCREEN_UV);
	if (blur_amount > 0.002) {
		col = blur_sample(SCREEN_UV, px * 0.52);
		if (detail_level > 0) {
			// Outer ring pushes the blur past the inner one; the quarter-radius
			// ring keeps the falloff from reading as eight discrete dots.
			vec4 outer = blur_sample(SCREEN_UV, px);
			vec4 mid = blur_sample(SCREEN_UV, px * 0.24);
			col = (col * 2.0 + outer + mid) * 0.25;
		}
	}
	float luma = dot(col.rgb, vec3(0.299, 0.587, 0.114));
	col.rgb = mix(col.rgb, vec3(luma), desaturate * blur_amount);
	col.rgb = mix(col.rgb, vec3(0.014, 0.016, 0.019), darken * blur_amount);
	COLOR = vec4(col.rgb, 1.0);
}
