shader_type canvas_item;
// Rainfall for a terminal pane's ground.
//
// PaneEffects renders this in a half-resolution SubViewport at 30 Hz and draws
// the result stretched over the full-pane effect layer, the budget its table
// entry declares. `phase` is a uniform rather than a read of TIME: speed is
// independent of the frame rate, and a capture can pin one deterministic frame.
//
// One streak per column after a slight slant (steampunkdemon's parallax rain:
// `x - y * slant`), and the column hash decides that drop's length, width,
// speed and alpha - so no two streaks are alike and the sheet is sparse. Two
// layers (far: finer, dimmer, slower; near: longer, brighter, faster) with the
// wrap edges faded, since a streak that teleports at the seam is a giveaway.

uniform float strength : hint_range(0.0, 1.0) = 0.5;
uniform float phase = 0.0;

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

// One parallax layer of slanted streaks. `cols` is the column count; every
// other per-drop property comes from the column's hash.
float layer(vec2 uv, float cols, float slant, float fall, float len_lo, float len_hi, float seed, float bright) {
	vec2 skew = vec2(uv.x - uv.y * slant, uv.y);
	float colf = skew.x * cols;
	float ci = floor(colf);
	float fx = colf - ci;
	float rn = hash12(vec2(ci, seed));
	if (rn < 0.62) {
		return 0.0; // ~38 % of columns carry a streak
	}
	float len = mix(len_lo, len_hi, hash12(vec2(ci, seed + 1.3)));
	float width = 0.10 + 0.10 * hash12(vec2(ci, seed + 2.7));
	float speed = fall * (0.75 + 0.5 * hash12(vec2(ci, seed + 4.1)));
	float alpha = 0.35 + 0.65 * hash12(vec2(ci, seed + 6.9));
	// Scroll the phase origin per column, then run the cycle clock.
	float uy = fract(skew.y + hash12(vec2(ci, seed + 8.2)));
	float head = fract(uy - phase * speed);
	// Bright just behind the head, fading over `len` toward the tail.
	float tail = smoothstep(1.0 - len, 1.0, head);
	float core = smoothstep(1.0 - 0.012, 1.0, head) * 0.7;
	float thin = 1.0 - smoothstep(width, width + 0.16, abs(fx - 0.5));
	return (tail + core) * thin * alpha * bright;
}

void fragment() {
	// The ground under the effect: the animated buffer carries the two pane
	// backdrop stops as a texture on its TextureRect (GUI-186).
	vec3 base = texture(TEXTURE, UV).rgb;
	float cov = layer(UV, 150.0, 0.08, 0.035, 0.025, 0.055, 7.31, 0.45)
		+ layer(UV, 90.0, 0.11, 0.055, 0.05, 0.12, 2.17, 1.0);
	cov *= smoothstep(0.0, 0.05, UV.y) * (1.0 - smoothstep(0.95, 1.0, UV.y));
	vec3 drop = vec3(0.62, 0.76, 0.90);
	COLOR = vec4(base + drop * min(cov, 1.0) * 0.22 * strength, COLOR.a);
}
