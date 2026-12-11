shader_type canvas_item;
// Rolling fog for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// Three octaves of gradient noise drift sideways in opposite directions and
// pool toward the bottom, where fog settles. The threshold is wide and
// smoothed twice, so the haze edges are soft shoulders rather than hard
// iso-contours; the haze is added to the base colour, so it lifts a black
// ground, and the amplitude stays under 0.13 at Full so text and non-default
// cells remain legible above it.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform float phase = 0.0;

// Decorrelated avalanche hash: the classic sin-dot pair correlates
// neighbouring lattice cells and the haze then steps into rectangles.
float hash(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

// Gradient (Perlin-style) noise: quintic interpolation and directional
// gradients, so the haze washes continuously instead of stepping at the
// lattice cells the way value noise does.
float gnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	vec2 ga = vec2(cos(hash(i) * 6.2831853), sin(hash(i) * 6.2831853));
	vec2 gb = vec2(cos(hash(i + vec2(1.0, 0.0)) * 6.2831853), sin(hash(i + vec2(1.0, 0.0)) * 6.2831853));
	vec2 gc = vec2(cos(hash(i + vec2(0.0, 1.0)) * 6.2831853), sin(hash(i + vec2(0.0, 1.0)) * 6.2831853));
	vec2 gd = vec2(cos(hash(i + vec2(1.0, 1.0)) * 6.2831853), sin(hash(i + vec2(1.0, 1.0)) * 6.2831853));
	float na = dot(ga, f);
	float nb = dot(gb, f - vec2(1.0, 0.0));
	float nc = dot(gc, f - vec2(0.0, 1.0));
	float nd = dot(gd, f - vec2(1.0, 1.0));
	return mix(mix(na, nb, u.x), mix(nc, nd, u.x), u.y) * 0.7 + 0.5;
}

void fragment() {
	// The ground under the effect: the animated buffer carries the two pane
	// backdrop stops as a texture on its TextureRect (GUI-186).
	vec3 base = texture(TEXTURE, UV).rgb;
	float drift = phase * 0.06;
	float n = gnoise(UV * vec2(5.0, 2.5) + vec2(drift, 0.0)) * 0.55
		+ gnoise(UV * vec2(11.0, 5.0) + vec2(-drift * 1.3, 2.7)) * 0.30
		+ gnoise(UV * vec2(16.0, 7.0) + vec2(drift * 1.9, 5.3)) * 0.15;
	// Wide threshold plus a second smoothstep: fog edges are soft shoulders,
	// not iso-contours of a hard threshold.
	float band = smoothstep(0.42, 0.92, n);
	band = band * band * (3.0 - 2.0 * band);
	float pool = 0.40 + 0.60 * UV.y;
	vec3 haze = vec3(0.70, 0.75, 0.82);
	COLOR = vec4(base + haze * band * pool * 0.13 * strength, COLOR.a);
}
