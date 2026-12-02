shader_type canvas_item;
// Atmospheric smoke for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// Two octaves of value noise drift upward, no loop beyond the octaves and no
// screen reads. The tint is added to the base colour so it reads on a black
// ground, and the amplitude stays at 0.08 at Full (GUI-200) so text and
// non-default cells remain legible above it. `accent` arrives from the live
// palette, so a warm scheme gets warm mist.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform float phase = 0.0;
uniform vec3 accent = vec3(0.40, 0.65, 0.90);

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), f.x),
		mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), f.x), f.y);
}

void fragment() {
	vec3 base = COLOR.rgb;
	vec2 drift = vec2(sin(phase * 0.35 + UV.y * 2.0) * 0.15, -phase * 0.22);
	float n = vnoise(UV * vec2(3.5, 2.5) + drift) * 0.6
		+ vnoise(UV * vec2(7.0, 5.0) + drift * 1.6) * 0.4;
	float band = smoothstep(0.45, 0.85, n);
	vec3 tint = mix(accent, vec3(0.75), 0.55);
	COLOR = vec4(base + tint * band * 0.08 * strength, COLOR.a);
}
