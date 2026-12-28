---
name: gpty-rendering-and-perf
description: "Diagnose and optimize Godot 4.7+ rendering, SubViewports, FSR scaling, draw calls, memory, and GDScript CPU hot paths in gPTY. Use when changing renderer/quality settings, SubViewports, 3D vault rendering, frame budgets, idle power caps, or investigating FPS/memory regressions."
---

# Rendering Pipeline & Performance in gPTY (Godot 4.7+)

> **When NOT to load:** Pure GDScript string/FFI micro-benchmarking without renderer, `SubViewport`, or lifecycle changes — use `docs/content/docs/agents/gdscript-performance.md` (`scripts/gdscript-audit`, `gdscript_probe.gd`) directly.

## 1. Renderer Detection & Capability Gating

Always query the **live** renderer rather than reading `ProjectSettings` (which misses `--rendering-driver` flags and hardware fallback):

```gdscript
var method: String = RenderingServer.get_current_rendering_method()
var is_forward_plus: bool = (method == "forward_plus")
```

| Feature | `forward_plus` | `mobile` | `gl_compatibility` |
|---|---|---|---|
| Clustered lights | 512 clustered | 8 omni + 8 spot / mesh | 8 omni + 8 spot / object (32 / frame) |
| Glow / Bloom (`VaultGraph3D`) | Supported | Supported (engine) | **Gated off in gPTY** (`RendererInfo.supports_glow` — measured inert on 4.7.2) |
| FXAA / SMAA (4.5+) | Yes | Yes | No |
| TAA / FSR 1 & 2 | Yes | No | No |

Gate unsupported options in the Settings UI (`settings_panel.gd`) instead of writing unsupported modes to a `Viewport` (which logs warnings). ProjectSettings AA/scaling keys are read at startup only; live changes must mutate `get_viewport()` or the target `SubViewport`.

## 2. 3D Resolution Scaling (FSR 1/2 & 4.7 `Nearest`)

Standard AMD FSR scale presets (for `VaultGraph3D` / `SubViewport` scaling):
- `ultra_quality`: `0.77` · `quality`: `0.67` · `balanced`: `0.59` · `performance`: `0.50` · `native`: `1.0` (`SCALING_3D_MODE_BILINEAR`).
- On `forward_plus`, `Viewport.SCALING_3D_MODE_FSR` is the sharper upscale; gPTY ships the choice
  now (GUI-192): `VaultGraph3D._upscale_mode(method)` resolves `cfg_graph_upscale`
  ("bilinear"/"fsr", the Settings row `GraphUpscaleOpt` beside the 100/75/50 % scale row) through
  `RendererInfo.supports_fsr` - Bilinear on Mobile/Compatibility, FSR only on Forward+, default
  Bilinear, and no `PERF_PRESETS` column writes it. FSR2 stays rejected: temporal, needs jitter,
  and the orbit camera moves. Do not write an unsupported mode to a `Viewport` (it logs warnings) -
  the Settings row gates it.
- **Godot 4.7+:** `Viewport.SCALING_3D_MODE_NEAREST` supports crisp integer-divisor pixel scaling (`0.5`, `0.333`, `0.25`).

## 3. SubViewports & Idle Power / Frame Caps

- **SubViewports do NOT inherit** root `Viewport` `msaa_3d`, `msaa_2d`, or `scaling_3d_*` — set them explicitly on each `SubViewport`.
- Always choose `SubViewport.render_target_update_mode` deliberately:
  - `UPDATE_WHEN_VISIBLE` — active live views (`VaultGraph3D` while shown, animated `PaneEffects`).
  - `UPDATE_ONCE` — one-shot thumbnails/previews (e.g., Settings preview).
  - `UPDATE_DISABLED` — hidden workspaces, minimized panes, or paused views (`_hidden_paused`).
- **Idle/background frame capping:** shipped (GUI-191): `WorkspacePerformanceController._apply_fps_setting()` is the single
  writer of `Engine.max_fps`, resolving the focused cap (`Native` via `DisplayRate`) in `_effective_fps()` and clipping or replacing it by
  `cfg_unfocused_fps` while `NOTIFICATION_APPLICATION_FOCUS_OUT`/minimized - and the animated
  surfaces (effect clock, agent badge, vault graph) pause themselves on the same notifications.
  New animated surfaces gate on the application-focus notifications, not a workspace walk.
- **Shader compilation stutter:** Background ubershaders (4.4+) handle most Forward+ stalls; on Compatibility, avoid introducing unseen shader permutations mid-interaction.

## 4. Runtime Telemetry & Debug Draw

- Read metrics via `Performance.get_monitor(...)` (details in [references/monitors-and-subviewports.md](references/monitors-and-subviewports.md)).
- Toggle `get_viewport().debug_draw` (`DEBUG_DRAW_OVERDRAW`, `DEBUG_DRAW_UNSHADED`, `DEBUG_DRAW_LIGHTING`, `DEBUG_DRAW_WIREFRAME`) during local GPU investigations (`WIREFRAME` requires `RenderingServer.set_debug_generate_wireframes(true)` before meshes load).
- Use `VisibleOnScreenNotifier2D/3D` or workspace visibility hooks to pause off-screen nodes.

## 5. Memory, Lifecycle & GDScript Hot-Path Rules (4.7.2-Verified)

- **`queue_free()` vs `free()`:** Calling `free()` on a node currently emitting a signal errors in debug (`"Object is locked"`) and causes **undefined behavior in release exports**. Always prefer `queue_free()`.
- **Resource caching & security:** `load()`/`preload()` cache by path (shared across callers). Call `.duplicate()` before per-instance mutation or `ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)`. **Never** load `.tres`/`.res` from user-writable or untrusted paths (embedded GDScript executes on load).
- **Threaded loading:** Poll `ResourceLoader.load_threaded_get_status(path, progress)` until `THREAD_LOAD_LOADED` before calling `load_threaded_get(path)` (otherwise it blocks synchronously). Godot 4.7 fixed `load_threaded_get()` deadlocks and leaks.
- **Hot-path GDScript facts (reconciled with `gdscript-performance.md`):**
  - **Do:** Use `Packed*Array` for buffers/vertex lists, typed `Dictionary[K, V]` (4.4+), `StringName` (`&"..."`) for tight comparisons, `!= null` instead of `is_instance_valid()` (ObjectDB lookup) for non-freed `@onready` refs, and pool/diff UI rows instead of recreating nodes (`add_child` of a Phosphor `Label` costs 3.3–3.5 ms).
  - **Do NOT waste time optimizing non-defects on 4.7.2:** `range()` is flat (13.3 vs 13.5 ms / 1M), `Image` is copy-on-write (texture upload is the cost), and `Vector2`/`Vector3` are inline value types (do not hoist `Vector2` locals out of loops).
- **Measure windowed:** Headless draw timings read zero; prove render/interaction gains with `draw_bench.gd`, `switch_bench.gd`, `spawn_bench.gd`, `graph_bench.gd`, or `effect_bench.gd`.
