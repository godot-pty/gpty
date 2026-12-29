---
name: gpty-motion
description: "Implement UI and pane animations in gPTY using Tweens, UiMotion, Godot 4.7+ offset_transform_*, Tween.has_tweeners(), and ARRIVAL_META capture pinning. Use when adding transitions, fades, breathing frames, or arrival animations."
---

# UI Motion & Tweens in gPTY (Godot 4.7+)

> **When NOT to load:** Multi-frame frame-by-frame shader textures (`gpty-shaders`) or custom `_draw()` game loops (`gpty-game-pane`).

## 1. Mandatory gPTY `UiMotion` Rules

1. **Master toggle compliance:** Every UI/pane animation must route through `UiMotion` (`godot/scenes/ui/ui_motion.gd`). When motion is disabled, snap in one frame or apply the final state immediately — never leave hidden timers or long tweens running when Motion is Off.
2. **Arrival metadata for captures:** Tag arrival tweens with `UiMotion.ARRIVAL_META`. `scripts/ui-capture-check` runs a negative test (`--unpinned-arrival`) that refuses any capture while a visible `ARRIVAL_META` tween is still running. The instant paths record too: `UiMotion.hide`/`arrive` at Motion Off write a settled record (`from == to`, `tween == null`, the final colour/alpha/`base_y`) rather than leaving the node unrecorded, so a later `pin_arrival`/replay reads the final frame instead of latching alpha 0 (GUI-243). A caller test that asserts "no record at Off" is pinning the old contract — update it to expect the settled record.
3. **Deterministic capture pinning:** Any state added to `godot/tests/bench/ui_capture.gd` must pin or fast-forward animated tweens/ramps (`_pin_chrome`, `_pin_effects`) so two runs produce byte-identical PNGs.

## 2. Tween Ownership & Competing-Tween Hygiene

- Store the active `Tween` in a field (`var _tween: Tween`) and **kill the old tween** before starting a replacement on the same property — Godot does not auto-cancel competing tweens:

```gdscript
if _tween and _tween.is_valid():
	_tween.kill()
_tween = create_tween()
```

- **Godot 4.7+ `Tween.has_tweeners()`:** When appending steps conditionally, guard empty tweens before the frame ends:

```gdscript
var tween := create_tween()
_append_optional_steps(tween)
if not tween.has_tweeners():
	tween.kill()
```

- Bind tweens to the owning node via `create_tween()` so `queue_free()` stops them automatically; for fire-and-forget nodes, finish with `tween.tween_callback(queue_free)`.

## 3. Container-Safe UI Juice (`offset_transform_*`, Godot 4.7+)

Inside `VBoxContainer`, `HBoxContainer`, or `GridContainer`, animating `position` or `scale` triggers container relayout or fights parent positioning. Use **Godot 4.7+ `offset_transform_*`** (`offset_transform_position`, `offset_transform_scale`, `offset_transform_rotation`, `offset_transform_pivot_offset`) for visual-only hover nudges, focus pulses, or button bounce with **zero layout recalculation**:

```gdscript
var t := create_tween().set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
control.offset_transform_pivot_offset = control.size * 0.5
t.tween_property(control, "offset_transform_scale", Vector2(1.04, 1.04), 0.08)
t.tween_property(control, "offset_transform_scale", Vector2.ONE, 0.12)
```

## 4. Sequencing, Modifiers & Pause Semantics

- **Sequential vs. parallel:** Default is sequential; use `set_parallel(true)` for all steps, `parallel()` for just the next step, and `chain()` to return to sequential after a parallel group.
- **Modifiers on `PropertyTweener`:** `.from(start)` (applied when that tweener starts — set the initial value before starting if it must show immediately), `.from_current()`, `.as_relative()` (additive for one-shots; avoid `as_relative()` inside `set_loops()` because drift accumulates), `.set_delay(sec)`.
- **Default curves:** `Tween.TRANS_CUBIC` + `Tween.EASE_OUT` for workspace/card/drawer transitions; `TRANS_SINE` + `EASE_IN_OUT` for subtle breathing pulses (`GUI-202`). Avoid linear defaults for UI entrances.
- **Loops & signals:** `set_loops(0)` loops infinitely (`loop_finished(count)` fires after each cycle except the final one, where `finished` fires). Never let an infinite loop run on a hidden pane/workspace (`NOTIFICATION_VISIBILITY_CHANGED` → pause/kill).
- **Pause & time scale:** Use `set_pause_mode(Tween.TWEEN_PAUSE_PROCESS)` for UI overlays that animate while `get_tree().paused = true`; use `set_ignore_time_scale(true)` (4.4+) if `Engine.time_scale` is modified.

## 5. Checklist

- [ ] Routed through `UiMotion` (respects Motion Off / 1-frame snap)
- [ ] Arrival tweens tagged with `UiMotion.ARRIVAL_META` and pinned in `ui_capture.gd`
- [ ] Previous `_tween` killed before starting a competing tween on the same property
- [ ] Dynamic tweens checked with `tween.has_tweeners()` (4.7+)
- [ ] Container children animate `offset_transform_*` (4.7+) rather than layout properties
- [ ] Infinite pulses pause or stop when the pane/workspace is hidden
