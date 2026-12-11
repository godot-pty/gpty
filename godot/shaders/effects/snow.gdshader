shader_type canvas_item;
// Snowfall for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// Three parallax layers of cells; every live cell carries one flake. A flake
// is a soft round disc - the distance is aspect-corrected against the cell
// grid, so it never reads as an oval - whose centre is jittered inside its
// cell (a lattice-centred flake reads as a grid). Radius, presence, twinkle
// frequency and sway phase come from a decorrelated 2-axis hash; a quadratic
// size bias keeps most flakes fine while a rare larger, brighter flake stands
// in for one close to the pane. A coherent gust field sways the whole field
// together, so wind reads as wind rather than per-flake jitter. The far layers
// are smaller and slower than the near one. Wrap edges fade so a flake never
// pops when the cell grid scrolls it across the seam.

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

// One parallax layer: grid cells scroll down (`sp.y -= phase * fall`), each
// live cell carries a soft round flake at a hashed, jittered centre.
float layer(vec2 uv, vec2 grid, float fall, float presence, float r_lo, float r_hi, float seed, float bright, float gust) {
	vec2 sp = uv * grid;
	sp.y -= phase * fall;
	vec2 c = floor(sp);
	vec2 f = sp - c;
	vec2 h = hash22(c + seed);
	vec2 h2 = hash22(c + seed + 17.3);
	// Jitter the centre well inside the cell.
	vec2 ctr = 0.5 + (h - 0.5) * 0.9;
	// Per-flake sway phase so neighbours do not swing in lockstep, on top of
	// the shared gust passed in by the caller.
	float sway = sin(phase * (0.5 + 1.3 * h.y) + h2.x * 6.283 + c.y * 0.35) * 0.10
		+ gust * 0.05 * (0.4 + h.x);
	// Quadratic bias: most flakes fine, a rare one larger (and brighter).
	float big = step(0.90, hash12(c + seed + 9.7));
	float r = mix(r_lo, r_hi, h.y * h.y) * (1.0 + big * 1.5);
	// Aspect-correct: cells are not square, so a circle in cell space would
	// stretch on screen; scale x by the cell aspect to keep flakes round.
	vec2 q = (f - vec2(ctr.x + sway, ctr.y)) * vec2(grid.x / grid.y, 1.0);
	float d = length(q);
	// Soft bokeh-like falloff: a quintic core, squared.
	float x = clamp(d / r, 0.0, 1.0);
	float disc = 1.0 - x * x * (3.0 - 2.0 * x);
	disc *= disc;
	float twinkle = 0.80 + 0.20 * sin(phase * (0.8 + 2.0 * h.x) + h.y * 6.283);
	return step(1.0 - presence, hash12(c + seed + 3.1)) * disc * twinkle * bright * (1.0 + big * 0.6);
}

void fragment() {
	// The ground under the effect: the animated buffer carries the two pane
	// backdrop stops as a texture on its TextureRect (GUI-186).
	vec3 base = texture(TEXTURE, UV).rgb;
	// Coherent gust: wind shared across the pane, so flakes sway together.
	// Once per pixel - it depends on uv alone, not on the layer.
	float gust = sin(UV.y * 7.0 - phase * 0.22) + 0.6 * sin(UV.x * 4.0 + phase * 0.15);
	float cov = layer(UV, vec2(42.0, 27.0), 0.12, 0.32, 0.040, 0.070, 1.0, 0.60, gust)
		+ layer(UV, vec2(27.0, 17.0), 0.16, 0.30, 0.050, 0.085, 7.0, 0.80, gust)
		+ layer(UV, vec2(16.0, 10.0), 0.22, 0.24, 0.060, 0.100, 13.0, 1.0, gust);
	// Fade the wrap bands: flakes enter dim at the top, leave dim at the
	// bottom, so the grid seam never pops.
	cov *= smoothstep(0.0, 0.05, UV.y) * (1.0 - smoothstep(0.94, 1.0, UV.y));
	vec3 flake = vec3(0.92, 0.95, 1.0);
	COLOR = vec4(base + flake * min(cov, 1.0) * 0.50 * strength, COLOR.a);
}
