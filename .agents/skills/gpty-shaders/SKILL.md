---
name: gpty-shaders
description: "Author and debug Godot 4.7+ shaders and particle VFX in gPTY: canvas_item pane effects, BackBufferCopy post-passes, spatial VaultGraph3D shaders, CPUParticles2D/GPUParticles2D cues, and Shader Baker behavior. Use when writing .gdshader files, SubViewport shader pipelines, or 3D spatial materials."
---

# Shaders & Particle VFX in gPTY (Godot 4.7+)

> **When NOT to load:** Adding a new entry to the closed terminal effects table using the existing pattern — use `gpty-add-effect` directly.

## 1. gPTY Shader Layer Rules

- **Pane ambient shaders (`Layer.EFFECT`):** `PaneEffects` draws one `draw_rect` carrying the background tint in `COLOR` (`godot/scenes/terminal/pane_effects.gd`). Never apply a `ShaderMaterial` directly to the terminal grid canvas (that runs once per draw command with the font atlas as `TEXTURE`), and never read `TEXTURE` or `SCREEN_PIXEL_SIZE` inside ambient pane shaders.
- **Additive visibility on black grounds:** A multiply-only term disappears on `#000000`; include an additive term (`+ ...`) so combs, scanlines, and grids stay visible.
- **Deterministic animation (`phase`, not `TIME`):** Animated ambient shaders render in a half-resolution `SubViewport` (capped ≤ 30 Hz) driven by an explicit `phase` uniform rather than `TIME`, so `scripts/ui-capture-check` reproduces pixel-identical frames.
- **Whole-window post-passes:** Use a `BackBufferCopy` node above app surfaces with `render_mode blend_disabled;` (as in `godot/shaders/window_opacity.gdshader`). Per-surface `modulate.a` compounds stacked fills toward opaque.
- **Closed-table trust rule:** Shaders and effect IDs are always bundled code (`UiEffects.AMBIENT` / `res://shaders/effects/<id>.gdshader`), never loaded from user profiles, settings files, or plugins.

## 2. Shader Language & Render Modes Quick Reference

| Shader Type | Applied To | Key Built-ins |
|---|---|---|
| `canvas_item` | `Control`, `PaneEffects`, `ColorRect` | `UV`, `COLOR`, `VERTEX`, `SCREEN_UV`, `TEXTURE` (not on `Layer.EFFECT` rects) |
| `spatial` | `MeshInstance3D` (`VaultGraph3D`) | `ALBEDO`, `METALLIC`, `ROUGHNESS`, `EMISSION`, `NORMAL`, `ALPHA`, `VERTEX` |
| `particles` | `GPUParticles2D` / `GPUParticles3D` | `CUSTOM`, `VELOCITY`, `COLOR`, `TRANSFORM` |

Common `render_mode` flags:
- `canvas_item`: `unshaded`, `blend_mix`, `blend_add`, `blend_premul_alpha`, `blend_disabled`.
- `spatial`: `unshaded`, `cull_disabled`, `depth_draw_always`, `blend_add`.

Uniform hints for Inspector/code clarity: `hint_range(min, max, step)`, `source_color`, `filter_linear_mipmap`, `repeat_enable`, `hint_screen_texture` (`SCREEN_TEXTURE` was removed in Godot 4.0; declare `uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;` when sampling the screen).

Share one `Shader` resource across nodes and vary uniforms via distinct `ShaderMaterial` instances.

## 3. Particle VFX for Reactive Cues

- **Pool once, never spawn per trigger:** Pre-allocate `CPUParticles2D` / `GPUParticles2D` nodes at setup, set `one_shot = true`, and trigger through `PaneEffects.flash_at` (which enforces the 334 ms per-pane cooldown and skips hidden panes).
- **Prefer `CPUParticles2D` for simple UI cues** when Compatibility/software-rasterizer fallback consistency matters; reserve `GPUParticles2D` + `ParticleProcessMaterial` (per-axis 3D scale/rotation and local billboard alignment in 4.7+) for GPU-heavy bursts.
- **Warm-up / stutter:** On Compatibility or complex `GPUParticles2D`, pre-warm off-screen or at zero scale once if first emission hitches.

## 4. Godot 4.5–4.7 Traps & Advanced Passes

- ⚠️ **Godot 4.7 (`textureQueryLod`):** `textureQueryLod()` is restricted to `fragment()`; calling it in `vertex()` is a compile error.
- ⚠️ **Godot 4.7 (`VisualShader`):** `LinearToSRGB` no longer clamps to `[0, 1]` on Forward+ and Mobile — insert a `Clamp` node if your graph relies on clamped output.
- **Shader Baker (4.5+):** `shader_baker/enabled` in export presets converts shaders to SPIR-V/DXIL/Metal intermediate format at export time, shortening first-launch load on D3D12/Metal. It does **not** eliminate runtime pipeline-compilation stutter, does nothing on Compatibility, and only bakes for drivers the exporting OS supports (see `docs/content/docs/agents/pitfalls-platform-ci.md`).
- **`CompositorEffect` (4.3+) & `stencil_mode` (4.5+):** Reserve `CompositorEffect` (`RenderingDevice` callbacks) and `spatial` `stencil_mode` (`write` / `read, compare_equal`) for 3D multi-pass or depth/stencil effects where `WorldEnvironment` and `SubViewport` cannot express the pass.

## 5. Recipes & Benchmarking

- Dissolve noise veil, accent-aware blueprint/scanline, vignette, and spatial Fresnel recipes: [references/recipes.md](references/recipes.md).
- Always measure GPU shader cost with `godot/tests/bench/effect_bench.gd` (`BENCH_EFFECT=<id>`) at **4K** on a real GPU — at 1080p under `--disable-vsync`, frame time hits the ~215 µs CPU floor and understates shader cost; never record llvmpipe timings as GPU budgets.
- For the visual look of an effect tweak, `effect_bench.gd`'s `BENCH_LOOK=1` mode (`BENCH_EFFECT=<id>`, `BENCH_PHASES=0,2.7,5.3,8.0`, `BENCH_OUT=<abs dir>`) writes one PNG per pinned phase on the dark ground with the same Full uniforms the app passes (GUI-237); a static effect writes one `<effect>.png`.
