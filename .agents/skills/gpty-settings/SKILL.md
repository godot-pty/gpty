---
name: gpty-settings
description: "Pattern for adding new settings to gpty's SettingsManager, settings_panel.gd, workspace.gd + its workspace_* coordinators, and sidebar.gd."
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
- Add `"new_setting": cfg_NEW_SETTING` to the dictionary in `save_settings()`. A chrome-only value
  that no listener applies (`sidebar_mode`, `settings_rail`) writes through a setter calling
  `_save_settings_file()` so no pane sees a `settings_changed` round-trip; the owner applies it.

**Critical**: Always add the load + save lines as a pair. Missing `load_settings` means the value silently defaults on restart. Missing `save_settings` means it never persists.

## 2. Settings Panel (`godot/scenes/ui/settings_panel.gd`)

- Add a control function (e.g., `_add_NEW_control(v: SettingBands) -> Control`); every control
  comes from `UiWidgets` (`scripts/check-ui-widgets` fails a raw `OptionButton.new()` etc.), and the
  row is `v.field("Label:", control)`, which returns the band-packed, aligned
  label+control row and stamps the `setting_label`/`setting_control`/`setting_label_node` metas the
  Settings search reads. Non-field children go through `v.block(node)`, which closes the current
  band; a raw `add_child` in a `SettingBands` section is dropped on the next width reflow.
  - A list longer than four, or a numeric preset: the house shape is `_add_fps_control` —
    `UiWidgets.option(labels, selected_index)` with a `name`, a presets array, and a trailing
    `"(custom)"` entry when the stored value is not a preset (`find()` returns -1 and
    `selected = -1` leaves the dropdown blank).
  - Two to four values: `UiWidgets.radio_group(PackedStringArray([...]), selected, on_selected)`,
    which is **one** Tab stop: arrows move the selection with wrap in the option's `gui_input`,
    `radio_index` reads it, `set_radio_index` restores it silently (a reset or a chord moving the
    setting elsewhere), and `radio_step(group, delta)` is a user move. Never `.selected` or
    `item_selected` on such a group. A five-option group whose unwrapped row would widen the card
    takes `columns = 2`; HFlowContainer reports the sum of its options, so a plain flow row can
    force the section into an adjacent column.
  - A switch: `UiWidgets.toggle(text, pressed)` — a `CheckButton`, not a `CheckBox`.
  - `master_toggle(children)` is the builder for a section whose "Off" belongs above the radios;
    the master's sweep and the dimmed labels are its job, not the caller's (GUI-142). After a
    dynamically rebuilt child set, call `reapply_master` so the new children inherit the off state.
- In `_build_ui()`, call it from the owning section to get the control reference. If the control's
  items or a tracked row are populated after `SettingBands` first measures, call
  `_section_bands.request_relayout()` from the sync path (GUI-141).
- Delayed settings: write `SettingsManager.cfg_NEW_SETTING = name_of_control.value` in the
  `_debounce_timer.timeout` callback and connect the control's changed signal to
  `_debounce_timer.start()`. Immediate settings (anything the user judges by looking at the window,
  like the UI scale) write the `cfg_` and call `SettingsManager.save_settings()` on selection -
  `settings_changed` is what applies it - and need no debounce line
- A control whose default is not a fixed value takes a *provider* instead of a captured colour:
  the chrome and agent-state colour rows reset through `func() -> Color: return UiPalette.active().color(token)`,
  and `appearance_changed` re-points their swatches. A captured default silently restores the
  palette the panel was built under. Agent-state colour picks also cap the animated aura through
  their alpha while their badge ink stays opaque
- A cost tag on a row is the impact-badge vocabulary (GUI-189): `UiWidgets.setting_field(label,
  control, wide, badge)` stamps a muted `Label` after the control and registers it as
  `BADGE_META`; `_apply_band_compact` hides the tags below the compact threshold. Never give the
  tag `clip_text` - a clipped `Label` reports a ~0 minimum and a `SIZE_SHRINK_END` slot collapses
  it to a one-pixel sliver that still satisfies every text assertion (measured 2026-12-07;
  GUI-229 queues the visibility audit). The vocabulary is the closed `BADGE_TOOLTIPS` set
- A derived preset (GUI-189): the table is one `PERF_PRESETS` const on SettingsManager,
  `active_perf_preset()` compares the stored values on every read, and no preset id is stored -
  an edited row cannot leave the label lying. The picker follows `_add_fps_control`'s house shape
  (a trailing Custom entry only when none matches); values outside the picker's set never live in
  the store - the loader maps them to the default
- A live setting another surface reads on its own (the graph's MSAA/scale/upscale/glow/fog) connects
  `SettingsManager.settings_changed` in its own `_ready` (`VaultGraph3D._on_perf_settings_changed`)
  rather than waiting for a workspace walk; the handler guards "before the scene exists"
- A startup-pending setting gets its action in the section's sticky header, not inline: GUI-190's
  `RestartBtn` sits in `_add_section_reset`'s `reset_host` at index 0 (left of Reset, outside the
  scroll), visible exactly while `RendererInfo.pending_text` begins "Restart to apply", and defers
  to `Workspace.request_restart()` (the root facade over `WorkspaceCloseGuard.request_restart()`) -
  the consent walk and the spawn live in `workspace_close_guard.gd`, never in the panel
- A launch-time engine flag is invisible to scripts - `OS.get_cmdline_args()` has already lost
  the consumed ones (pitfalls-platform-ci): a row that must know one recorded the *effect* in
  `_on_init()` before anything could move it (`_startup_renderer_requested`,
  `_startup_vsync_disabled`)
- Add the reset to the owning tab's `_add_tab_reset(tab, func(): ...)` lambda **and** set the
  control's own value/selection there: the lambda restores the `cfg_` values, and the visible
  control does not follow by itself
- A tab that holds the user's own content gets **no** `_add_tab_reset`: Concepts (the concept list)
  and Commands (`user://commands.json`) have no footer, because "reset this tab" there would delete
  authored data rather than restore a shipped default. User-owned stores have their own write path
  (the tab's Add/Edit/Delete controls), not a reset lambda

## 3. Workspace (`godot/scenes/terminal/workspace.gd` + `workspace_*` coordinators)

- In `_on_settings_changed()`, add logic to apply the new setting; domain-specific application lives
  in the owning coordinator (`WorkspaceSidebarCoordinator` for sidebar mode/effects/colors,
  `WorkspacePerformanceController` for performance settings), which the root method calls
- A setting a terminal consumes (font size, the inner padding) goes in
  `SettingsManager.apply_to_terminal`'s dictionary instead: `_on_settings_changed` broadcasts it to every
  terminal in every workspace, and the pane's property setter does the live work. A colour that only
  the overlay draws (focus/selection/scrollback, agent aura) belongs in `OVERLAY_READ_SETTINGS`,
  not `DRAW_READ_SETTINGS`, so its change calls `_repaint_overlay()` instead of repainting every
  row; an `AgentBadge` colour can be read from `SettingsManager` at draw time, since the badge
  repaints on `settings_changed`
- A setting that switches a whole surface (the chrome palette) gets its own signal and listener
  rather than living in `_on_settings_changed`: `SettingsManager.apply_appearance()` resolves the
  mode and emits `appearance_changed`, and root `Workspace._on_appearance_changed()` rebuilds the
  `Theme`, the clear colour and every pushed colour. `save_settings()` resolves the appearance
  *before* it emits `settings_changed`, so a listener never reads the previous palette
- If the setting affects window state, use `DisplayServer` APIs (see window mode patterns); a whole-window
  visual goes through `WindowChrome.apply_opacity`, which owns the `Window.transparent`/`transparent_bg` pair
  and the workspace's opacity veil - a per-surface modulate compounds (see `pitfalls-gdscript.md`)
- For visual changes, call `_apply_layout()` if needed (its owner is `WorkspaceLayoutCoordinator.apply_layout()`)

## 4. Sidebar (`godot/scenes/ui/sidebar.gd`, wired by `WorkspaceSidebarCoordinator`)

- If the setting has a sidebar control, wire it to emit a request signal
- Connect `SettingsManager.settings_changed` to sync the sidebar control when settings change externally

## 5. Persistence notes

- On exit, `_exit_tree()` must call `SettingsManager.save_settings()` — `NOTIFICATION_WM_CLOSE_REQUEST` does NOT fire in Godot editor play mode
- Window mode changes in `_ready()` should use `call_deferred()` to let the window fully initialize first
- After `_restore()` loads panes, call `_sync_pane_titlebars()` to apply visibility settings to restored tiles
