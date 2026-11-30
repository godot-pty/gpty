---
name: gpty-audio
description: "Implement audio in gPTY: AudioServer buses, linear-to-dB volume and mute guards, synthesized event sounds (AudioStreamGenerator), SFX pooling, media PCM/waveform playback, and Godot 4.7/4.8 audio pitfalls. Use when implementing event sounds (GUI-185), audio waveforms (GUI-204), media audio (gpty-media), or Game Pane SFX."
---

# Audio System in gPTY (Godot 4.7+)

> **When NOT to load:** FFmpeg C-API decoding inside Rust `crates/gpty-media/` (refer to `docs/content/docs/agents/rust.md` and `pitfalls-rust.md`).

## 1. Audio Bus Architecture & Volume Math

Use `AudioServer` buses (`Master` → `Events` / `UI`, `Media`, `Games`):
- Add `AudioEffectHardLimiter` on `Master` to prevent clipping across overlapping panes/events (never the deprecated `Limiter`).
- **Silent-fallback trap:** If `AudioStreamPlayer.bus` names a nonexistent/misspelled bus, Godot silently falls back to `Master`, bypassing per-bus mute and volume controls.
- **Linear-to-dB conversion:** Always store/display UI sliders linearly (`0.0`–`1.0`) and convert with `linear_to_db(linear)` / `db_to_linear(db)`. Mute explicitly at near-zero (`linear <= 0.001`) because `linear_to_db(0.0) == -inf`:

```gdscript
func apply_bus_volume(bus_name: StringName, linear: float, muted: bool) -> void:
	var idx: int = AudioServer.get_bus_index(bus_name)
	if idx < 0:
		push_warning("Audio bus not found: %s" % bus_name)
		return
	var silence: bool = muted or linear <= 0.001
	AudioServer.set_bus_mute(idx, silence)
	if not silence:
		AudioServer.set_bus_volume_db(idx, linear_to_db(linear))
```

## 2. Synthesized Event Sounds (`GUI-185` — Off by Default)

- **Zero binary-asset bloat:** Generate short chimes/ticks procedurally into an `AudioStreamWAV` or `AudioStreamGenerator` (`PackedVector2Array` frames via `push_buffer()`, matching `gpty-media` — never interleave audio samples in tight per-sample GDScript loops when Rust can supply a `PackedVector2Array`).
- **Prevent clicks and pops:** Always apply a 2–5 ms fade-in and fade-out envelope at the start/end of generated waveforms.
- **Off-by-default & zero-idle cost:** Gate all synthesis and playback behind `SettingsManager` (default `false`); when disabled, skip buffer generation and keep the `Events` bus muted.
- See [references/synth-and-pooling.md](references/synth-and-pooling.md) for the `AudioStreamGenerator` chime and fixed `AudioStreamPlayer` pool patterns.

## 3. Media Playback, Waveforms & Formats (`GUI-204`, `gpty-media`)

- **Audio-only waveforms (`GUI-204`):** Compute/downsample amplitude peaks on the Rust worker thread (`gpty-media`) or via `AudioEffectSpectrumAnalyzer` / pre-binned `PackedFloat32Array` peaks; draw in `_draw()` with `queue_redraw()` gated on playback progress.
- **Runtime WAV loading (4.4+):** `AudioStreamWAV.load_from_file(path)` / `load_from_buffer(bytes)` parses WAV headers at runtime — validate user paths with `BasePersistenceManager.is_real_absolute_path()` first.
- **Format trade-offs (for bundled/game assets):**
  - **WAV (PCM / QOA):** Best for short SFX (PCM = zero decode latency; 4.4+ defaults WAV import compression to QOA).
  - **OGG Vorbis:** Best for longer ambient/music loops (small size, clean looping).
  - **MP3:** Avoid for timing-critical SFX (encoder start-padding introduces initial silence).
- **Adaptive streams (4.3+):** `AudioStreamPlaylist`, `AudioStreamSynchronized`, and `AudioStreamInteractive` (⚠️ **4.7+:** `TRANSITION_TO_TIME_PREVIOUS_POSITION` lets clips resume from where they left off).

## 4. Settings, Headless CI & Version Pitfalls

- **gPTY persistence:** Persist audio preferences in `SettingsManager` (`BasePersistenceManager` JSON + `UiWidgets` toggle/slider per `gpty-settings`), **never** `ConfigFile`.
- **Headless GUT runs:** Under `--headless` (dummy audio driver), `AudioServer` exists, `play()` succeeds without hardware output, and `AudioStreamGenerator` / bus indices behave safely — still guard against missing buses (`idx < 0`) so GUT sees zero engine warnings/errors.
- ⚠️ **Godot 4.7 breaking change:** `AudioStreamPlayer2D` / `AudioStreamPlayer3D` default `area_mask` changed from `1` to `0` (disabled). Set `area_mask = 1` explicitly if an `Area` `audio_bus_override` is ever needed.
- **Godot 4.8+ forward watch:** `Theme.set_sound()` (`pressed_sound`, `hover_sound`, `focus_sound` on `BaseButton`, `Slider`, `LineEdit`, `TabBar`, `PopupMenu`, `Tree` via `audio/buses/gui_theme_bus`) + `Control.play_theme_sound()` enables zero-player UI theme sounds.
