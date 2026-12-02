shader_type canvas_item;
// Rising embers for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// A cell grid scrolls up (`sp.y += phase * fall` moves the content toward the
// top); each live cell hashes to a small spark that flickers on the phase and
// wanders sideways on a shared sine. The warm tone is deliberate weather
// colour - embers stay embers under every scheme, so this shader is the one
// family member that does not read the accent.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform float phase = 0.0;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

void fragment() {
	vec3 base = COLOR.rgb;
	vec2 sp = UV * vec2(18.0, 12.0);
	sp.y += phase * 0.28;
	sp.x += sin(phase * 0.9 + UV.y * 4.0) * 0.35;
	vec2 c = floor(sp);
	vec2 f = fract(sp) - 0.5;
	float h = hash(c + 1.7);
	float r = 0.06 + 0.07 * hash(c + 4.9);
	float flick = 0.65 + 0.35 * sin(phase * 4.0 + h * 6.283);
	vec3 spark = mix(vec3(1.0, 0.45, 0.12), vec3(1.0, 0.85, 0.45), hash(c + 8.3));
	COLOR = vec4(base + spark * step(0.62, h) * smoothstep(r, r * 0.25, length(f)) * flick * 0.5 * strength, COLOR.a);
}
