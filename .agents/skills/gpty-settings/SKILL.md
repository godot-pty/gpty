---
name: gpty-settings
description: "Pattern for adding new settings to gpty's SettingsManager, settings_panel.gd, workspace.gd, and sidebar.gd."
---

# Adding a new setting to gpty

> **When NOT to load:** Per-pane-only settings that live in `PaneTypes.settings_schema` without a global `SettingsManager` key (`gpty-add-pane-type`), or audio/rendering implementation details (`gpty-audio`, `gpty-rendering-and-perf`).

When adding a new user-facing setting to the gpty terminal emulator, follow this checklist:

## 1. SettingsManager (`godot/scenes/autoloads/settings_manager.gd`)

- Add `var cfg_NEW_SETTING := DEFAULT_VALUE` with the other `cfg_*` vars
- Add `cfg_NEW_SETTING = _as_<type>(d, "new_setting", DEFAULT_VALUE)` in `load_settings()`
  (`_as_int`/`_as_bool`/`_as_float`/`_as_string`; a raw `d.get()` assigned to a typed var raises on a
  wrong-typed JSON value and aborts the loader, dropping every key after it). Clamp a bounded value
  in the same line with `clampi`/`clampf` - the store is a hand-editable file.
- Add `"new_setting": cfg_NEW_SETTING` to the dictionary in `save_settings()`

**Critical**: Always add the load + save lines as a pair. Missing `load_settings` means the value silently defaults on restart. Missing `save_settings` means it never persists.

## 2. Settings Panel (`godot/scenes/ui/settings_panel.gd`)

- Add a control function (e.g., `_add_NEW_control(v: VBoxContainer) -> Control`); every control
  comes from `UiWidgets` (`scripts/check-ui-widgets` fails a raw `OptionButton.new()` etc.), and the
  row is `v.add_child(UiWidgets.setting_field("Label:", control))`, which returns the aligned
  label+control row and stamps the `setting_label`/`setting_control`/`setting_label_node` metas the
  Settings search reads.
  - A list longer than four, or a numeric preset: the house shape is `_add_fps_control` —
    `UiWidgets.option(labels, selected_index)` with a `name`, a presets array, and a trailing
    `"(custom)"` entry when the stored value is not a preset (`find()` returns -1 and
    `selected = -1` leaves the dropdown blank).
  - Two to four values: `UiWidgets.radio_group(PackedStringArray([...]), selected, on_selected)`,
    which is **one** Tab stop: arrows move the selection with wrap in the option's `gui_input`,
    `radio_index` reads it, `set_radio_index` restores it silently (a reset or a chord moving the
    setting elsewhere), and `radio_step(group, delta)` is a user move. Never `.selected` or
    `item_selected` on such a group.
  - A switch: `UiWidgets.toggle(text, pressed)` — a `CheckButton`, not a `CheckBox`.
  - `master_toggle(children)` is the builder for a section whose "Off" belongs above the radios;
    the master's sweep and the dimmed labels are its job, not the caller's (GUI-142).
- In `_build_ui()`, call it from the owning tab to get the control reference
- Delayed settings: write `SettingsManager.cfg_NEW_SETTING = name_of_control.value` in the
  `_debounce_timer.timeout` callback and connect the control's changed signal to
  `_debounce_timer.start()`. Immediate settings (anything the user judges by looking at the window,
  like the UI scale) write the `cfg_` and call `SettingsManager.save_settings()` on selection -
  `settings_changed` is what applies it - and need no debounce line
- A control whose default is not a fixed value takes a *provider* instead of a captured colour:
  the seven chrome-colour rows reset through `func() -> Color: return UiPalette.active().color(token)`,
  and `appearance_changed` re-points their swatches. A captured default silently restores the
  palette the panel was built under
- Add the reset to the owning tab's `_add_tab_reset(tab, func(): ...)` lambda **and** set the
  control's own value/selection there: the lambda restores the `cfg_` values, and the visible
  control does not follow by itself
- A tab that holds the user's own content gets **no** `_add_tab_reset`: Concepts (the concept list)
  and Commands (`user://commands.json`) have no footer, because "reset this tab" there would delete
  authored data rather than restore a shipped default. User-owned stores have their own write path
  (the tab's Add/Edit/Delete controls), not a reset lambda

## 3. Workspace (`godot/scenes/terminal/workspace.gd`)

- In `_on_settings_changed()`, add logic to apply the new setting
- A setting a terminal consumes (font size, the inner padding) goes in
  `SettingsManager.apply_to_terminal`'s dictionary instead: `_on_settings_changed` broadcasts it to every
  terminal in every workspace, and the pane's property setter does the live work
- A setting that switches a whole surface (the chrome palette) gets its own signal and listener
  rather than living in `_on_settings_changed`: `SettingsManager.apply_appearance()` resolves the
  mode and emits `appearance_changed`, and `Workspace._on_appearance_changed()` rebuilds the
  `Theme`, the clear colour and every pushed colour. `save_settings()` resolves the appearance
  *before* it emits `settings_changed`, so a listener never reads the previous palette
- If the setting affects window state, use `DisplayServer` APIs (see window mode patterns); a whole-window
  visual goes through `WindowChrome.apply_opacity`, which owns the `Window.transparent`/`transparent_bg` pair
  and the workspace's opacity veil - a per-surface modulate compounds (see `pitfalls-gdscript.md`)
- For visual changes, call `_apply_layout()` if needed

## 4. Sidebar (`godot/scenes/ui/sidebar.gd`)

- If the setting has a sidebar control, wire it to emit a request signal
- Connect `SettingsManager.settings_changed` to sync the sidebar control when settings change externally

## 5. Persistence notes

- On exit, `_exit_tree()` must call `SettingsManager.save_settings()` — `NOTIFICATION_WM_CLOSE_REQUEST` does NOT fire in Godot editor play mode
- Window mode changes in `_ready()` should use `call_deferred()` to let the window fully initialize first
- After `_restore()` loads panes, call `_sync_pane_titlebars()` to apply visibility settings to restored tiles
