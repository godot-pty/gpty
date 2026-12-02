shader_type canvas_item;
// Atmospheric smoke for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// Three octaves of gradient noise drift upward, no loop beyond the octaves and no
// screen reads. The tint is added to the base colour so it reads on a black
// ground, and the amplitude stays at 0.08 at Full (GUI-200) so text and
// non-default cells remain legible above it. `accent` arrives from the live
// palette, so a warm scheme gets warm mist.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform float phase = 0.0;
uniform vec3 accent = vec3(0.40, 0.65, 0.90);

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

// Gradient (Perlin-style) noise: quintic interpolation and directional
// gradients, so an fbm of it reads as smooth media. Value noise plateaus at
// its lattice cells, which steps visibly at 0.08 amplitude.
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
	vec3 base = COLOR.rgb;
	vec2 drift = vec2(sin(phase * 0.55 + UV.y * 2.0) * 0.2, -phase * 0.12);
	float n = gnoise(UV * vec2(5.0, 3.5) + drift) * 0.5
		+ gnoise(UV * vec2(11.0, 8.0) + drift * 1.7) * 0.3
		+ gnoise(UV * vec2(23.0, 17.0) + drift * 2.6) * 0.2;
	float band = smoothstep(0.55, 0.90, n);
	vec3 tint = mix(accent, vec3(0.75), 0.55);
	COLOR = vec4(base + tint * band * 0.10 * strength, COLOR.a);
}
