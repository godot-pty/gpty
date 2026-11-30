# Performance Monitors & SubViewport Checklist

Reference for [gpty-rendering-and-perf](../SKILL.md).

## 1. Sampling Engine Monitors in GDScript

```gdscript
static func sample_render_stats() -> Dictionary:
	return {
		"fps": Performance.get_monitor(Performance.TIME_FPS),
		"process_ms": Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
		"draw_calls": int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
		"primitives": int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
		"vram_mb": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1_048_576.0,
		"static_mb": Performance.get_monitor(Performance.MEMORY_STATIC) / 1_048_576.0,
		"peak_static_mb": Performance.get_monitor(Performance.MEMORY_STATIC_MAX) / 1_048_576.0,
		"objects": int(Performance.get_monitor(Performance.OBJECT_COUNT)),
		"nodes": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
	}
```

Watch `MEMORY_STATIC` and `OBJECT_COUNT` across repeated workspace switches or pane spawn/close cycles: monotonic growth indicates retained `RefCounted` cycles or unfreed nodes.

## 2. SubViewport Configuration Pattern

```gdscript
func configure_subviewport(vp: SubViewport, size_px: Vector2i, active: bool) -> void:
	vp.size = size_px
	# SubViewports do NOT inherit root AA or 3D scaling:
	vp.msaa_3d = Viewport.MSAA_2X
	if RenderingServer.get_current_rendering_method() == "forward_plus":
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2
	else:
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	vp.render_target_update_mode = (
		SubViewport.UPDATE_WHEN_VISIBLE if active else SubViewport.UPDATE_DISABLED
	)
```

Remember: on the first frame a `SubViewport` in a hidden or newly-shown pane appears, its size may still be `(0, 0)` — fall back to the enclosing `Control`'s rect until layout settles (`docs/content/docs/agents/pitfalls-gdscript.md`).

## 3. Windowed vs. Headless Verification Rule

- **Headless (`--headless`):** Dummy renderer; `draw_*`, VRAM, and frame-present timings are invalid/zero. Valid only for pure compute (`gdscript_probe.gd`, `graph_bench.gd` layout math, unit tests).
- **Windowed (`--disable-vsync`):** Required for `draw_bench.gd`, `switch_bench.gd`, `spawn_bench.gd`, and `effect_bench.gd`. Check the `[renderer]` startup line first so CPU rasterizers (`llvmpipe`, `softpipe`, `Microsoft Basic Render Driver`) are never mistaken for GPU performance.
