shader_type canvas_item;
// Rising embers for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// Sparse live cells, each holding a jittered 1-2 px spark core with a soft
// halo (a lattice-centred spark reads as a grid; the jitter and the decorrelated
// hash are what make the field look scattered). Every spark wanders sideways
// on its own frequency and phase, flickers, and dims toward the top of the
// pane - embers cool as they rise, and the top fade also hides the seam where
// the scrolled grid wraps. The warm tone is deliberate weather colour, not the
// scheme accent: embers stay embers under every palette.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform float phase = 0.0;

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

vec2 hash22(vec2 p) {
	return vec2(hash12(p), hash12(p + vec2(31.7, 57.3)));
}

void fragment() {
	// The ground under the effect: the animated buffer carries the two pane
	// backdrop stops as a texture on its TextureRect (GUI-186).
	vec3 base = texture(TEXTURE, UV).rgb;
	vec2 sp = UV * vec2(34.0, 24.0);
	sp.y += phase * 0.30; // content rises; the screen-space fades hide the seam
	vec2 c = floor(sp);
	vec2 f = sp - c;
	vec2 h = hash22(c + 1.7);
	// Wander sideways on a per-spark frequency and phase.
	float meander = sin(phase * (0.5 + 1.3 * h.x) + h.y * 6.283 + sp.y * 0.25) * 0.22;
	vec2 ctr = vec2(0.5 + (h.x - 0.5) * 0.8 + meander, 0.5 + (h.y - 0.5) * 0.8);
	float r = 0.05 + 0.05 * h.y;
	float d = length((f - ctr) * vec2(1.0, 1.25)); // slightly stretched sparks
	float core = smoothstep(r, r * 0.2, d);
	float halo = smoothstep(r * 3.2, r, d) * 0.35;
	float flick = 0.55 + 0.45 * sin(phase * (2.5 + 4.5 * h.x) + h.y * 6.283);
	float live = step(0.80, hash12(c + 5.9)); // ~20 % of cells carry a spark
	// Cool as they rise, and fade through both wrap edges.
	float height = smoothstep(0.03, 0.55, UV.y);
	float seam = UV.y * (1.0 - smoothstep(0.85, 1.0, UV.y));
	vec3 spark = mix(vec3(1.0, 0.42, 0.10), vec3(1.0, 0.80, 0.38), hash12(c + 8.3));
	float cov = live * (core + halo) * flick * mix(0.15, 1.0, height) * (0.3 + 0.7 * min(seam * 6.0, 1.0));
	COLOR = vec4(base + spark * cov * 0.55 * strength, COLOR.a);
}
