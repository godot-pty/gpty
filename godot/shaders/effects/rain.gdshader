shader_type canvas_item;
// Rainfall for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// Sparse columns from a 1-D hash; each live column scrolls a bright head with
// a fading tail down (`fract(UV.y - phase * speed)` moves the band toward the
// bottom) at its own hashed speed, so the sheet never runs in lockstep. The
// drops are added to the base colour; the cool tint is fixed weather colour,
// not the scheme accent.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform float phase = 0.0;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

void fragment() {
	vec3 base = COLOR.rgb;
	float col = UV.x * 24.0;
	float ci = floor(col);
	float fx = col - ci;
	float present = step(0.55, hash(vec2(ci, 7.31)));
	float speed = 0.9 + 0.5 * hash(vec2(ci, 2.17));
	float y = fract(UV.y - phase * 0.18 * speed + hash(vec2(ci, 5.9)));
	float head = smoothstep(0.18, 0.0, y);
	float thin = 1.0 - smoothstep(0.18, 0.42, abs(fx - 0.5));
	vec3 drop = vec3(0.60, 0.75, 0.90);
	COLOR = vec4(base + drop * present * head * thin * 0.22 * strength, COLOR.a);
}
