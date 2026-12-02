shader_type canvas_item;
// Snowfall for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// Two depth layers of cells: each cell hashes to a flake with a random centre,
// radius and presence, and the whole grid scrolls down (`sp.y -= phase * fall`
// moves the content toward the bottom) while every flake sways on a cell-
// locked sine. The flakes are added to the base colour, so they read on a black
// ground; at most about half the cells carry one and the amplitude stays
// modest, so text and non-default cells remain legible above it.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform float phase = 0.0;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

void fragment() {
	vec3 base = COLOR.rgb;
	vec2 sp1 = UV * vec2(26.0, 16.0);
	sp1.y -= phase * 0.35;
	vec2 c1 = floor(sp1);
	vec2 f1 = fract(sp1) - 0.5;
	f1.x += sin((c1.y + phase * 0.5) * 1.3) * 0.18;
	float r1 = 0.16 + 0.10 * hash(c1 + 3.7);
	float cov = step(0.55, hash(c1)) * smoothstep(r1, r1 * 0.35, length(f1)) * 0.5;
	vec2 sp2 = UV * vec2(15.0, 9.0);
	sp2.y -= phase * 0.6;
	vec2 c2 = floor(sp2);
	vec2 f2 = fract(sp2) - 0.5;
	f2.x += sin((c2.y + phase * 0.7) * 1.1) * 0.22;
	float r2 = 0.20 + 0.12 * hash(c2 + 5.1);
	cov += step(0.52, hash(c2 + 11.3)) * smoothstep(r2, r2 * 0.3, length(f2));
	vec3 flake = vec3(0.92, 0.95, 1.0);
	COLOR = vec4(base + flake * min(cov, 1.0) * 0.45 * strength, COLOR.a);
}
