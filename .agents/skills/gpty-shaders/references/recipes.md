# Shader & Particle Recipes for gPTY

Reference for [gpty-shaders](../SKILL.md). Adapted natively for gPTY's `Layer.EFFECT` single-rect contract, palette accent uniforms, and `VaultGraph3D`.

## 1. Accent-Aware Dissolve Veil (`canvas_item`, e.g., `GUI-208`)

Drives a noise-threshold dissolve edge tinted by the active `UiPalette` accent via a `UiMotion`-driven `progress` uniform (`0.0` = visible, `1.0` = dissolved):

```glsl
shader_type canvas_item;
render_mode unshaded, blend_mix;

uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform float progress : hint_range(0.0, 1.0) = 0.0;
uniform float edge_width : hint_range(0.01, 0.25) = 0.06;
uniform vec4 edge_color : source_color = vec4(0.45, 0.72, 1.0, 1.0);

void fragment() {
    float n = texture(noise_tex, UV).r;
    float alpha = smoothstep(progress - edge_width, progress, n);
    float burn = smoothstep(progress - edge_width, progress, n)
               - smoothstep(progress, progress + edge_width, n);
    vec3 col = mix(COLOR.rgb, edge_color.rgb, burn);
    COLOR = vec4(col, COLOR.a * alpha);
}
```

*Note:* If applied over a `SubViewportContainer` instead of a tinted `draw_rect`, sample `texture(TEXTURE, UV)` for the base color instead of `COLOR.rgb`.

## 2. Accent-Tinted Blueprint / Scanline Comb (`Layer.EFFECT`)

Designed for `PaneEffects` (`draw_rect` where `COLOR` carries the background ground, so `TEXTURE` is unused and an additive term keeps lines visible on `#000000`):

```glsl
shader_type canvas_item;
render_mode unshaded;

uniform float strength : hint_range(0.0, 1.0) = 0.25;
uniform float rows = 24.0;
uniform vec2 quad_px = vec2(800.0, 600.0);
uniform vec4 accent_color : source_color = vec4(0.35, 0.65, 1.0, 1.0);
uniform float phase = 0.0; // Set explicitly from code, never TIME

void fragment() {
    vec2 px = UV * quad_px;
    float cell = max(quad_px.y / max(rows, 1.0), 8.0);
    float gx = step(0.94, fract(px.x / cell));
    float gy = step(0.94, fract((px.y + phase * cell) / cell));
    float grid = max(gx, gy) * strength;
    vec3 rgb = mix(COLOR.rgb, max(COLOR.rgb, accent_color.rgb), grid) + accent_color.rgb * (grid * 0.18);
    COLOR = vec4(rgb, COLOR.a);
}
```

## 3. Vignette Overlay (`ColorRect` / `Layer.EFFECT`)

```glsl
shader_type canvas_item;
render_mode unshaded;

uniform float intensity : hint_range(0.0, 1.0) = 0.35;
uniform float softness : hint_range(0.05, 0.8) = 0.45;

void fragment() {
    float d = distance(UV, vec2(0.5));
    float vig = smoothstep(0.25, 0.25 + softness, d) * intensity;
    COLOR = vec4(0.0, 0.0, 0.0, vig);
}
```

## 4. Spatial Rim / Fresnel Accent (`VaultGraph3D`)

```glsl
shader_type spatial;
render_mode unshaded;

uniform vec4 base_color : source_color = vec4(0.18, 0.22, 0.30, 1.0);
uniform vec4 rim_color : source_color = vec4(0.45, 0.78, 1.0, 1.0);
uniform float rim_power : hint_range(0.5, 8.0) = 3.0;
uniform float emission_boost : hint_range(0.0, 3.0) = 0.8;

void fragment() {
    float ndotv = clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
    float fresnel = pow(1.0 - ndotv, rim_power);
    ALBEDO = mix(base_color.rgb, rim_color.rgb, fresnel);
    EMISSION = rim_color.rgb * fresnel * emission_boost;
}
```

*Note:* Keep `EMISSION` moderate and check the scene under `gl_compatibility` too (`RendererInfo.supports_glow()` gates Forward+ bloom).

## 5. SubViewport Post-Processing Pipeline

When chaining multi-pass screen effects over a scene/widget:
1. Place the content inside a `SubViewport` (explicitly configure `msaa_2d`/`msaa_3d` and `render_target_update_mode`, because `SubViewport` does not inherit root AA/scaling).
2. Put the `ShaderMaterial` on the enclosing `SubViewportContainer`, which supplies the rendered output as `TEXTURE`.
3. Use `RenderingServer.get_current_rendering_method()` to disable effects that require Forward+ when running on `gl_compatibility`.
