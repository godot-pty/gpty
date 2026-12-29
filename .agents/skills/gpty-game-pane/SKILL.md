---
name: gpty-game-pane
description: "Build embedded mini-games for gPTY's Game Pane (v0.14): GameHost contract, pure-model FSM, 2D custom _draw() grids, strict keyboard focus/input isolation, visibility pausing, seeded RNG tests, and BasePersistenceManager high scores. Use when implementing GameHost or adding games (Snake, Minesweeper, falling blocks)."
---

# Embedded Game Pane in gPTY (`v0.14`, Godot 4.7+)

> **When NOT to load:** Registering a brand-new top-level pane type in Rust/GDScript (`gpty-add-pane-type`), or building terminal shaders (`gpty-shaders`).

## 1. Architecture, Trust Boundary & Host Contract

- **Closed built-in game registry (`SEC-61`):** Games are bundled code indexed by a closed game-id allowlist (Snake, Minesweeper, falling blocks). Never load arbitrary `.tscn`/`.gd` paths from profiles, layouts, or plugins.
- **No daemon/PTY state (`CORE-31`, `IPC-42`):** Game panes hold no `GptyTerminal` child and report honest game-pane state over IPC (`paneStatus`, `paneRead`).
- **Pure-model separation:** Follow the `godot-graph-edit-canvas` split:
  - `class_name <Game>Model extends RefCounted`: board state, tick rules, collision, scoring, deterministic `RandomNumberGenerator` (zero `Control` or autoload dependencies → fast headless GUT tests).
  - `PaneBody` / `GameHost` `Control` view: maps model state to `_draw()`, forwards input, manages focus/visibility pause, and persists high scores.

## 2. Game Lifecycle State Machine

Use an explicit enum FSM (`State { READY, PLAYING, PAUSED, ATTENTION_PAUSED, GAME_OVER }`):
- Only tick game simulation while `state == State.PLAYING` **and** `is_visible_in_tree()` is `true`.
- **`GUI-174` (pause when hidden):** Override `_notification(NOTIFICATION_VISIBILITY_CHANGED)` — when `!is_visible_in_tree()`, transition `PLAYING -> PAUSED` and call `set_process(false)`.
- **`GUI-178` (step aside on attention):** When another pane requests attention or an overlay opens (`WorkspaceFocusCoordinator._keyboard_overlay()`), transition `PLAYING -> ATTENTION_PAUSED` so the user never loses a run while answering an agent prompt.

## 3. 2D Custom Drawing (`_draw()`) & Palette Compliance

- **Event-driven redraws:** Call `queue_redraw()` only when a game tick advances, input changes cursor/preview, or the theme switches — zero idle per-frame redraws.
- **Crisp pixel lines:** Offset odd-width (`1 px`) grid lines by `Vector2(0.5, 0.5)` and batch lines with `draw_multiline()`.
- **Draw-time palette reads:** Read `UiPalette.active()` at the top of `_draw()` (never cache colors at `_ready()` or class scope) so Light/Dark switches apply immediately.
- **Shared pane chrome:** Use `PaneBody._fill_content()` (`CONTENT_INSET = 6 px`), `UiWidgets` for picker/restart controls, and `A11y` announcements on state/score milestones.

## 4. Explicit Keyboard Focus & Input Isolation (`GUI-173`)

- **Explicit activation:** Game canvas sets `focus_mode = Control.FOCUS_ALL` and gains focus only when clicked or activated via `Workspace.activate_pane(body)`; activating another pane releases focus so game keys never steal terminal input.
- **Consume gameplay events locally:** Handle directional/action keys inside `_gui_input(event)` and call `accept_event()` while `PLAYING` so arrow keys/Space do not bubble into workspace/tab navigation, while leaving global `ShortcutManager` chords (`Ctrl+Shift+*`) and Escape-to-pane-chrome intact.
- **Discrete input buffering:** Queue up to 2–3 directional/rotation taps in a short ring buffer (or `0.1 s` buffer) between fixed tick intervals so rapid turns (Snake, falling blocks) never drop or reverse into self.
- ⚠️ **Godot 4.7+ Input device IDs:** `InputEvent.device` changed from `0` to `InputEvent.DEVICE_ID_MOUSE` (`32`) and `InputEvent.DEVICE_ID_KEYBOARD` (`16`). Always check `event is InputEventKey` / constants, never `event.device == 0`.
- **Godot 4.8+ forward watch:** `ui_toggle_fullscreen` (`Alt+Enter`) is built in (`display/window/size/enable_toggle_fullscreen_shortcut`), and `ignore_joypad_on_unfocused_application` stops joypad events when unfocused.

## 5. High-Score Persistence (`CORE-30`) & Patterns

- Store high scores through a `BasePersistenceManager` JSON store (`0600`, atomic temp-file rename, `"version": 1` with incremental `_migrate()` helper). Never use `ConfigFile` or `.tres`/`.res`.
- See [references/game-host-patterns.md](references/game-host-patterns.md) for the FSM + input-buffer + `_draw()` grid + versioned high-score store skeleton.
