shader_type canvas_item;
// Animated aurora curtains for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// Three soft Gaussian curtains - vertical columns of light at drifting
// positions - carry fine ray striations inside their bright regions. Real
// auroras change over tens of seconds, not sub-second cycles, so every drift
// term runs at multipliers of 0.05-0.09 (periods of 9-16 s at GRAIN_RATE 8)
// and only the ray shimmer is faster. Curved-coordinate ribbons were tried
// first and read as concentric ripples from the corners: a curtain's shape
// lives in its cross-section (a soft Gaussian in x), not in a warped band.
// The spectrum follows the weather: teal at the top, a green core, a
// magenta-violet lower fringe and a rare crimson rim at the very top. The
// scheme accent only nudges the hue (v0.8.8: effects carry the accent), the
// spectrum dominates. Additive over the ground so it reads on black; the
// amplitude stays under 0.12 at Full so text and non-default cells remain
// legible above it.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform float phase = 0.0;
uniform vec3 accent = vec3(0.10, 0.45, 0.55);

void fragment() {
	// The ground under the effect: the animated buffer carries the two pane
	// backdrop stops as a texture on its TextureRect (GUI-186).
	vec3 base = texture(TEXTURE, UV).rgb;

	// Three curtains at slowly drifting centres, each a soft Gaussian column
	// of light: the cross-section is what makes a curtain read as a curtain.
	float c1 = 0.5 + 0.35 * sin(phase * 0.07 + 1.3);
	float c2 = 0.5 + 0.40 * sin(phase * 0.05 + 4.1);
	float c3 = 0.5 + 0.30 * sin(phase * 0.09 + 2.6);
	float band = exp(-pow((UV.x - c1) / 0.28, 2.0))
		+ 0.8 * exp(-pow((UV.x - c2) / 0.32, 2.0))
		+ 0.6 * exp(-pow((UV.x - c3) / 0.24, 2.0));
	// A soft base wash under the columns: narrow Gaussians alone leave the
	// gaps between curtains empty and the sky reads as isolated pillars.
	band = 0.35 + 0.65 * clamp(band / 2.4, 0.0, 1.0);

	// Ray striations inside the curtains: fine x-frequency wobbling slowly
	// along the curtain's height.
	float rays = 0.6 + 0.4 * sin(UV.x * 45.0 + sin(UV.y * 2.0 + phase * 0.13) * 2.5 + phase * 0.21);

	// The glow hangs from the top of the pane, full through the upper third,
	// then fades toward the bottom where the fringe lives.
	float profile = 1.0 - 0.75 * smoothstep(0.20, 0.95, UV.y);
	float glow = band * mix(0.60, 1.0, rays) * profile;

	// Spectrum by height: teal at the top, green core, magenta-violet at the
	// glow's lower fringe, and a rare faint crimson rim at the very top.
	vec3 spec = mix(vec3(0.14, 0.55, 0.70), vec3(0.16, 0.80, 0.40), smoothstep(0.05, 0.35, UV.y));
	spec = mix(spec, vec3(0.55, 0.20, 0.55), smoothstep(0.35, 0.70, UV.y));
	float rim = (1.0 - smoothstep(0.0, 0.18, UV.y)) * (0.5 + 0.5 * sin(UV.x * 5.0 + phase * 0.07));
	spec = mix(spec, vec3(0.65, 0.16, 0.20), rim * 0.40);

	// The scheme accent nudges the hue; the weather spectrum dominates.
	vec3 tint = mix(spec, accent, 0.15);
	COLOR = vec4(base + tint * glow * 0.12 * strength, COLOR.a);
}
