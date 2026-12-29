shader_type canvas_item;
// A pane dissolve veil (GUI-208): a full-rect quad over the wrapper that covers
// it in the ground colour through a 2D value-noise mask. `progress` 0 covers the
// pane (mask ~1), 1 reveals it (mask ~0); create tweens 0->1, close 1->0, so the
// pane emerges from / dissolves into the ground. The noise is derived from the
// quad's own pixels (`quad_px`/`grain_px`), never TIME, so a pinned frame is the
// shipped curve and a settled veil costs nothing per frame.

uniform vec3 ground = vec3(0.125, 0.129, 0.157);
uniform float progress : hint_range(0.0, 1.0) = 0.0;
uniform float softness : hint_range(0.05, 0.8) = 0.35;
uniform float grain_px = 3.0;
uniform vec2 quad_px = vec2(100.0, 100.0);

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453123);
}

float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash(i);
	float b = hash(i + vec2(1.0, 0.0));
	float c = hash(i + vec2(0.0, 1.0));
	float d = hash(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

void fragment() {
	float noise = value_noise(UV * quad_px / max(grain_px, 1.0));
	float mask = smoothstep(progress - softness, progress + softness, noise);
	COLOR = vec4(ground, mask);
}
