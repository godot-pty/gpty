shader_type canvas_item;
// Atmospheric smoke for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase`, never TIME: speed is independent of the frame rate,
// and a capture can pin one deterministic frame.
//
// Domain warping (iq's technique): the smoke field is `fbm(p + fbm(p))` - an
// fbm offsets the coordinate before the final fbm samples, which is what
// makes wisps curl instead of a plain fbm sliding as a grey cloud. Octaves
// rotate by a fixed matrix and scale by 2.02 so successive frequencies do not
// line up with the lattice. Two warp-field evaluations plus the final one per
// pixel at Full, amplitude 0.10, additive over the ground so it reads on
// black; `accent` tints the plumes with the live scheme.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform float phase = 0.0;
uniform vec3 accent = vec3(0.40, 0.65, 0.90);

const mat2 M = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8));

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float gnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	vec2 ga = vec2(cos(hash12(i) * 6.2831853), sin(hash12(i) * 6.2831853));
	vec2 gb = vec2(cos(hash12(i + vec2(1.0, 0.0)) * 6.2831853), sin(hash12(i + vec2(1.0, 0.0)) * 6.2831853));
	vec2 gc = vec2(cos(hash12(i + vec2(0.0, 1.0)) * 6.2831853), sin(hash12(i + vec2(0.0, 1.0)) * 6.2831853));
	vec2 gd = vec2(cos(hash12(i + vec2(1.0, 1.0)) * 6.2831853), sin(hash12(i + vec2(1.0, 1.0)) * 6.2831853));
	float na = dot(ga, f);
	float nb = dot(gb, f - vec2(1.0, 0.0));
	float nc = dot(gc, f - vec2(0.0, 1.0));
	float nd = dot(gd, f - vec2(1.0, 1.0));
	return mix(mix(na, nb, u.x), mix(nc, nd, u.x), u.y) * 0.7 + 0.5;
}

float fbm2(vec2 p) {
	return 0.6 * gnoise(p) + 0.4 * gnoise(M * p * 2.02);
}

void fragment() {
	// The ground under the effect: the animated buffer carries the two pane
	// backdrop stops as a texture on its TextureRect (GUI-186).
	vec3 base = texture(TEXTURE, UV).rgb;
	vec2 p = UV * vec2(3.2, 2.2);
	float rise = phase * 0.062;
	// One warp level: the offset field itself curls at two frequencies. A
	// second nested level looked no different at ambient amplitude and cost
	// three times the pixels (the 4K bench caught it).
	vec2 q = vec2(
		fbm2(p + vec2(0.0, rise)),
		fbm2(p + vec2(5.2, 1.3) - vec2(rise * 0.2, rise * 0.6)));
	float f = fbm2(p + 2.8 * q + vec2(sin(phase * 0.14) * 0.25, rise));
	float band = smoothstep(0.35, 0.95, clamp(f, 0.0, 1.0));
	vec3 tint = mix(accent, vec3(0.75), 0.55);
	COLOR = vec4(base + tint * band * 0.10 * strength, COLOR.a);
}
