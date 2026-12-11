shader_type canvas_item;
// Snowfall for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// Three parallax layers of cells; every flake's centre is JITTERED inside its
// cell (a lattice-centred flake reads as a grid), its radius, presence,
// twinkle frequency and sway phase come from a decorrelated 2-axis hash, and
// the far layers are smaller and slower than the near one. Wrap edges fade so
// a flake never pops when the cell grid scrolls it across the seam - the
// three things open-source snow shaders (Lumine's Multilayer Snowfall) do and
// a plain cell-centre field does not.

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
// live cell carries a flake at a hashed centre with a hashed radius.
float layer(vec2 uv, vec2 grid, float fall, float presence, float r_lo, float r_hi, float seed, float bright) {
	vec2 sp = uv * grid;
	sp.y -= phase * fall;
	vec2 c = floor(sp);
	vec2 f = sp - c;
	vec2 h = hash22(c + seed);
	vec2 ctr = 0.5 + (h - 0.5) * 0.8;
	// per-cell sway phase so neighbours do not swing in lockstep
	float sway = sin(phase * (0.5 + 1.3 * h.y) + h.x * 6.283 + c.y * 0.35) * 0.14;
	float r = mix(r_lo, r_hi, h.y);
	float d = length(f - vec2(ctr.x + sway, ctr.y));
	float disc = smoothstep(r, r * 0.30, d);
	float twinkle = 0.70 + 0.30 * sin(phase * (1.5 + 4.0 * h.x) + h.y * 6.283);
	return step(1.0 - presence, hash12(c + seed + 3.1)) * disc * twinkle * bright;
}

void fragment() {
	// The ground under the effect: the animated buffer carries the two pane
	// backdrop stops as a texture on its TextureRect (GUI-186).
	vec3 base = texture(TEXTURE, UV).rgb;
	float cov = layer(UV, vec2(42.0, 27.0), 0.12, 0.32, 0.06, 0.10, 1.0, 0.60)
		+ layer(UV, vec2(27.0, 17.0), 0.16, 0.30, 0.07, 0.12, 7.0, 0.80)
		+ layer(UV, vec2(16.0, 10.0), 0.22, 0.24, 0.08, 0.15, 13.0, 1.0);
	// Fade the wrap bands: flakes enter dim at the top, leave dim at the
	// bottom, so the grid seam never pops.
	cov *= smoothstep(0.0, 0.05, UV.y) * (1.0 - smoothstep(0.94, 1.0, UV.y));
	vec3 flake = vec3(0.92, 0.95, 1.0);
	COLOR = vec4(base + flake * min(cov, 1.0) * 0.50 * strength, COLOR.a);
}
