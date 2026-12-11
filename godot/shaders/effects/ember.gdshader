shader_type canvas_item;
// Rising embers for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// Two superposed spark fields on different lattices, densities and rise
// speeds: two grids drifting past each other never settle into one visible
// pattern. Each field holds sparse live cells, and every spark's size,
// wander, flicker, colour temperature and life come from the cell's hash - a
// quadratic size bias keeps most sparks tiny with rare larger ones, and an
// ignition/extinction envelope makes sparks flare and die instead of riding
// the scroll forever. Sparks cool toward the top of the pane - embers cool as
// they rise - and the top fade also hides the seam where the scrolled grid
// wraps. The warm tone is deliberate weather colour, not the scheme accent:
// embers stay embers under every palette.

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

// One spark field: a lattice of cells scrolling upward at `rise`, each live
// cell carrying one jittered spark. Returns (coverage, colour temperature).
vec2 field(vec2 uv, vec2 grid, float rise, float live, float seed, float bright) {
	vec2 sp = uv * grid;
	sp.y += phase * rise; // content rises; the screen-space fades hide the seam
	vec2 c = floor(sp);
	vec2 f = sp - c;
	vec2 h = hash22(c + seed);
	vec2 h2 = hash22(c + seed + 11.9);
	// Wander sideways on a per-spark amplitude, frequency and phase.
	float meander = sin(phase * (0.5 + 1.3 * h.x) + h2.x * 6.283 + sp.y * 0.25) * (0.10 + 0.16 * h.y);
	vec2 ctr = vec2(0.5 + (h.x - 0.5) * 0.9 + meander, 0.5 + (h.y - 0.5) * 0.9);
	// Quadratic size bias: mostly tiny sparks, a rare larger one.
	float big = step(0.92, hash12(c + seed + 4.7));
	float r = (0.030 + 0.055 * h.y * h.y) * (1.0 + big * 1.6);
	float d = length((f - ctr) * vec2(1.0, 1.25)); // slightly stretched sparks
	float core = smoothstep(r, r * 0.2, d);
	float halo = smoothstep(r * 3.2, r, d) * 0.35;
	// Flicker with per-spark depth and frequency.
	float flick = 1.0 - (0.30 + 0.40 * h.y) * (0.5 + 0.5 * sin(phase * (2.5 + 4.5 * h.x) + h2.y * 6.283));
	// Ignition and extinction: each spark flares and dies on its own clock.
	float life = fract(hash12(c + seed + 2.9) + phase * (0.012 + 0.012 * h.x));
	float env = smoothstep(0.0, 0.10, life) * (1.0 - smoothstep(0.55, 0.80, life));
	float cov = step(1.0 - live, hash12(c + seed + 5.9)) * (core + halo) * flick * env;
	// Colour temperature: a warm range, with rare sparks white-hot.
	float temp = hash12(c + seed + 8.3);
	temp = mix(temp, 1.0, step(0.95, hash12(c + seed + 6.7)) * 0.8);
	return vec2(cov * bright, temp);
}

void fragment() {
	// The ground under the effect: the animated buffer carries the two pane
	// backdrop stops as a texture on its TextureRect (GUI-186).
	vec3 base = texture(TEXTURE, UV).rgb;
	// Two fields on different lattices, densities and rise speeds: two grids
	// drifting past each other never settle into one visible pattern.
	vec2 fa = field(UV, vec2(34.0, 24.0), 0.30, 0.20, 1.7, 1.0);
	vec2 fb = field(UV, vec2(21.0, 15.0), 0.185, 0.13, 23.5, 0.6);
	// Cool as they rise, and fade through both wrap edges.
	float height = smoothstep(0.03, 0.55, UV.y);
	float seam = UV.y * (1.0 - smoothstep(0.85, 1.0, UV.y));
	float fade = mix(0.15, 1.0, height) * (0.3 + 0.7 * min(seam * 6.0, 1.0));
	// The warm range is deliberate weather colour, not the scheme accent.
	vec3 sparkA = mix(vec3(1.0, 0.34, 0.07), vec3(1.0, 0.82, 0.40), fa.y);
	vec3 sparkB = mix(vec3(1.0, 0.30, 0.05), vec3(1.0, 0.72, 0.32), fb.y);
	vec3 glow = sparkA * fa.x + sparkB * fb.x;
	COLOR = vec4(base + glow * fade * 0.55 * strength, COLOR.a);
}
