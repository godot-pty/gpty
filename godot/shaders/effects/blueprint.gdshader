shader_type canvas_item;
// Blueprint dot grid for a terminal pane's ground. Static: PaneEffects draws
// one quad per pane change with `quad_px` and `cell_px` (the terminal's own
// cell height, so the grid tracks the type size); no `phase`, no TIME.
//
// The dots MIX toward the ink colour rather than add, so the grid stays legible
// on a light scheme (an additive dot would blow out) as well as on the default
// black ground (the lifted ink still reads). A faint hashed paper grain breaks
// the flat ground between the dots. `accent` arrives from the live palette.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform vec3 accent = vec3(0.40, 0.65, 0.90);
uniform vec2 quad_px = vec2(600.0, 400.0);
uniform float cell_px = 18.0;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

void fragment() {
	vec3 base = COLOR.rgb;
	float pitch = max(cell_px, 8.0);
	vec2 p = quad_px * UV / pitch;
	vec2 f = fract(p) - 0.5;
	float dot_cov = smoothstep(0.12, 0.06, length(f));
	float grain = hash(floor(quad_px * UV / 3.0));
	vec3 ink = mix(accent, vec3(0.85), 0.25);
	COLOR = vec4(mix(base, ink, dot_cov * 0.35 * strength)
		+ vec3(grain - 0.5) * 0.02 * strength, COLOR.a);
}
