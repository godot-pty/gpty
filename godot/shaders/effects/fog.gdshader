shader_type canvas_item;
// Rolling fog for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// Two slow horizontal value-noise layers drift in opposite directions and pool
// toward the bottom, where fog settles. The haze is added to the base colour,
// so it lifts a black ground; the amplitude stays under 0.07 at Full so text
// and non-default cells remain legible above it.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform float phase = 0.0;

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
	float drift = phase * 0.08;
	float a = vnoise(UV * vec2(3.0, 5.0) + vec2(drift, 0.0));
	float b = vnoise(UV * vec2(2.0, 3.5) + vec2(-drift * 0.7, 2.7));
	float band = smoothstep(0.35, 0.85, 0.5 * (a + b));
	float pool = 0.35 + 0.65 * UV.y;
	vec3 haze = vec3(0.62, 0.68, 0.76);
	COLOR = vec4(base + haze * band * pool * 0.07 * strength, COLOR.a);
}
