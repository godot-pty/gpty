extends GutTest
# Settings panel — per-tab resets, scheme reset, and per-color resets.
# Defends: reset buttons restore only their own scope and update both
# the cfg vars and the visible controls.

class MockWorkspace extends Control:
	func get_terminal_for_ffi() -> Node:
		return null

var _ws: MockWorkspace
var _panel: SettingsPanel
var _original_window_size := Vector2i.ZERO

func before_each():
	_original_window_size = get_window().size
	MockAutoloads.setup()
	_ws = MockWorkspace.new()
	add_child_autofree(_ws)
	_panel = SettingsPanel.new(_ws)
	add_child_autofree(_panel)
	await get_tree().process_frame

func after_each():
	# The palette is process-global; a picker test that left it light would
	# re-theme every later suite.
	SettingsManager.cfg_appearance_mode = SettingsManager.APPEARANCE_DARK
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	SettingsManager.cfg_sidebar_mode = SettingsManager.SIDEBAR_EXPANDED
	SettingsManager.cfg_settings_rail = SettingsManager.SETTINGS_RAIL_TEXT
	SettingsManager.cfg_window_opacity = SettingsManager.OPACITY_DEFAULT
	SettingsManager.cfg_terminal_padding = PaneTypes.TERMINAL_PADDING_DEFAULT
	WindowChrome.force_transparency = -1
	SettingsManager.cfg_pane_animation = {}
	SettingsManager.cfg_pane_animation_params = {}
	SettingsManager.cfg_effect = UiEffects.DEFAULT_AMBIENT
	SettingsManager.cfg_effect_intensity = UiEffects.OFF
	SettingsManager.cfg_reactive_effects = {}
	SettingsManager.cfg_agent_aura = true
	SettingsManager.cfg_backdrop = SettingsManager.BACKDROP_FLAT
	SettingsManager.cfg_wiki_graph_theme = "default"
	SettingsManager.apply_appearance()
	# A failed assertion must not leave a small window for the rest of the
	# process; the layout assertions in this file are the card's own minimums.
	get_window().size = _original_window_size
	MockAutoloads.teardown()

# ── Helpers ────────────────────────────────────────────────────────────

func _tab_reset_button(tab_name: String) -> Button:
	# The Reset button lives in the section's sticky header, not at the end of
	# the scroll, so it stays reachable while the form scrolls.
	return _panel.find_child("%sResetBtn" % tab_name, true, false) as Button

func _row_reset(label_text: String) -> Button:
	for lbl in _panel.find_children("*", "Label", true, false):
		if lbl.text != label_text:
			continue
		var row := lbl.get_parent()
		if row == null:
			continue
		for c in row.get_children():
			if c is Button and Icons.glyph(c) == Icons.RESET:
				return c
	return null

## Pin the window to the size an assertion measures the cap against, and prove
## it took: a headless or developer window of any other size would move the
## expected number.
func _pin_window(size: Vector2i) -> void:
	get_window().size = size
	assert_eq(get_window().size, size,
		"the test window must take a size the cap can be measured against")

# ── Per-tab resets ─────────────────────────────────────────────────────

func test_appearance_reset_restores_only_appearance_settings():
	SettingsManager.cfg_font_size = 22
	SettingsManager.cfg_terminal_padding = 20
	SettingsManager.cfg_wrapper_bg = Color(1.0, 0.0, 0.0)
	SettingsManager.cfg_agent_working = Color(1.0, 0.0, 0.0)
	SettingsManager.cfg_scheme_dark = "res://schemes/nord.json"
	SettingsManager.cfg_scheme_light = "res://schemes/one-light.json"
	SettingsManager.cfg_ui_scale = 175
	SettingsManager.cfg_backdrop = SettingsManager.BACKDROP_GRADIENT
	SettingsManager.cfg_wiki_graph_theme = "planetary"
	SettingsManager.cfg_shell_command = "/bin/zsh"  # Terminal-tab setting, must survive

	var btn := _tab_reset_button("Appearance")
	assert_not_null(btn, "Appearance tab must have a reset button")
	btn.pressed.emit()

	assert_eq(SettingsManager.cfg_font_size, 14, "font size must reset to default")
	assert_eq(SettingsManager.cfg_terminal_padding, PaneTypes.TERMINAL_PADDING_DEFAULT,
		"terminal padding must reset to default")
	assert_eq(SettingsManager.cfg_wrapper_bg, UiPalette.active().BG,
		"wrapper bg must reset to the active palette's background")
	assert_eq(SettingsManager.cfg_agent_working, UiPalette.active().ACCENT,
		"agent-state colours reset to the active palette too")
	assert_eq(SettingsManager.cfg_ui_scale, 100, "the UI scale must reset to 100 %")
	assert_eq(SettingsManager.cfg_scheme_dark, "", "the dark scheme must reset to empty")
	assert_eq(SettingsManager.cfg_scheme_light, "", "the light scheme must reset to empty")
	assert_eq(SettingsManager.cfg_backdrop, SettingsManager.BACKDROP_FLAT,
		"the terminal backdrop must reset to flat")
	assert_eq(UiWidgets.radio_index(_panel.find_child("BackdropOpt", true, false)),
		SettingsManager.BACKDROP_FLAT, "and the row must show it")
	assert_eq(SettingsManager.cfg_wiki_graph_theme, "default",
		"the app wiki graph theme resets to its default")
	assert_eq(UiWidgets.radio_index(_panel.find_child("WikiGraphThemeOpt", true, false)),
		0, "and the link-map theme row must show it")
	assert_eq(SettingsManager.cfg_shell_command, "/bin/zsh",
		"other tabs' settings must not be touched")

func test_terminal_reset_restores_only_terminal_settings():
	# The autoload outlives this file: a reset that left a hard-coded shell behind
	# is how the Windows run failed (later tests spawned panes with `/bin/bash`,
	# which gpty refuses to spawn there), so the value is put back either way.
	var original_shell := SettingsManager.cfg_shell_command
	SettingsManager.cfg_scroll_lines = 9
	SettingsManager.cfg_default_rows = 60
	SettingsManager.cfg_reasoning_max_turns = 33

	var btn := _tab_reset_button("Terminal")
	assert_not_null(btn, "Terminal tab must have a reset button")
	btn.pressed.emit()

	assert_eq(SettingsManager.cfg_scroll_lines, 3, "scroll lines must reset to default")
	assert_eq(SettingsManager.cfg_default_rows, 24, "default rows must reset to default")
	assert_eq(SettingsManager.cfg_reasoning_max_turns, 33,
		"other tabs' settings must not be touched")
	assert_eq(SettingsManager.cfg_shell_command, SettingsManager.default_shell_command(),
		"the reset must restore this platform's shell, not a POSIX path")
	SettingsManager.cfg_shell_command = original_shell

func test_system_reset_restores_system_settings():
	# The frame cap moved to Performance (GUI-189): the System reset restores
	# the chrome choices it still owns, and the Performance reset (its own test)
	# restores Max FPS.
	SettingsManager.cfg_window_mode = 2

	var btn := _tab_reset_button("System")
	assert_not_null(btn, "System tab must have a reset button")
	btn.pressed.emit()

	assert_eq(SettingsManager.cfg_window_mode, 0, "window mode must reset to OS")

func test_reasoning_reset_restores_reasoning_settings():
	SettingsManager.cfg_reasoning_max_turns = 3
	SettingsManager.cfg_reasoning_max_turn_bytes = 8192

	var btn := _tab_reset_button("Reasoning")
	assert_not_null(btn, "Reasoning tab must have a reset button")
	btn.pressed.emit()

	assert_eq(SettingsManager.cfg_reasoning_max_turns, 16, "max turns must reset")
	assert_eq(SettingsManager.cfg_reasoning_max_turn_bytes, 65536, "max bytes must reset")

func test_no_global_reset_button_remains():
	# The per-section buttons are the only resets: each is named "<Title>ResetBtn"
	# and lives in that section's sticky header, so no single button resets the
	# whole card.
	var found: Array[String] = []
	for btn in _panel.find_children("*", "Button", true, false):
		if btn.text == "Reset to defaults":
			found.append(str(btn.name))
	assert_eq(found.size(), 5,
		"System, Performance, Terminal, Appearance and Reasoning own the per-section resets")
	for name in found:
		assert_true(name.ends_with("ResetBtn"),
			"the only reset buttons are the section-header ones, not a global: %s" % name)

# ── Scheme rows ────────────────────────────────────────────────────────

func _picker_named(fragment: String) -> SchemePicker:
	for node in _panel.find_children("*", "OptionButton", true, false):
		if node is SchemePicker and str(node.name).contains(fragment):
			return node
	return null

func test_the_appearance_tab_offers_a_dark_and_a_light_scheme_row():
	var dark := _picker_named("Dark")
	var light := _picker_named("Light")
	assert_not_null(dark, "the Appearance tab must offer a dark scheme picker")
	assert_not_null(light, "the Appearance tab must offer a light scheme picker")
	# The empty item is the reset, so the row needs no reset button of its own.
	assert_eq(dark.get_selected_path(), "", "an unset dark slot starts empty")
	assert_eq(light.get_selected_path(), "", "an unset light slot starts empty")

func test_choosing_a_scheme_writes_its_slot_only():
	var dark := _picker_named("Dark")
	assert_not_null(dark, "dark picker must exist")
	var wanted := -1
	for index in dark.item_count:
		if dark.get_item_metadata(index) == "res://schemes/nord.json":
			wanted = index
			break
	assert_ne(wanted, -1, "nord must be listed in the library")
	if wanted == -1:
		return
	# Select the library entry the way a user would: by index, then emit.
	dark.selected = wanted
	dark.item_selected.emit(wanted)
	assert_eq(SettingsManager.cfg_scheme_dark, "res://schemes/nord.json",
		"the dark slot takes the pick")
	assert_eq(SettingsManager.cfg_scheme_light, "", "the light slot must not move")

# ── Per-color resets ───────────────────────────────────────────────────

func test_wrapper_bg_color_reset():
	SettingsManager.cfg_wrapper_bg = Color(0.9, 0.1, 0.2)
	var reset := _row_reset("Wrapper bg")
	assert_not_null(reset, "Wrapper bg row must have a reset button")
	reset.pressed.emit()
	assert_eq(SettingsManager.cfg_wrapper_bg, UiPalette.active().BG,
		"per-color reset must restore the active palette's background")

func test_scrollback_color_reset():
	SettingsManager.cfg_scrollback_indicator = Color(0.1, 0.2, 0.9)
	var reset := _row_reset("Scroll")
	assert_not_null(reset, "Scroll row must have a reset button")
	reset.pressed.emit()
	assert_eq(SettingsManager.cfg_scrollback_indicator,
		UiPalette.active().SCROLLBACK_INDICATOR,
		"per-color reset must restore the default scrollback indicator color")

func test_agent_state_color_rows_exist_and_reset():
	for pair in [
		["Working", "agent_working", "ACCENT"],
		["Attention", "agent_attention", "WARNING"],
		["Completed", "agent_completed", "SUCCESS"],
		["Failed", "agent_failed", "DANGER"],
	]:
		var lbl := _row_label_prefix(pair[0])
		assert_not_null(lbl, "%s agent colour row must exist" % pair[0])
		var reset := _row_reset_prefix(pair[0])
		assert_not_null(reset, "%s must have a reset button" % pair[0])
		SettingsManager.set("cfg_" + pair[1], Color(0.9, 0.1, 0.2, 0.5))
		reset.pressed.emit()
		assert_eq(SettingsManager.get("cfg_" + pair[1]),
			UiPalette.active().color(pair[2]),
			"reset must restore the active palette's %s token" % pair[2])

# ── Uniform picker width (issue: haphazard widths) ─────────────────────

func test_color_labels_have_uniform_minimum_width():
	for name in ["Wrapper bg", "Title bar", "Border", "Sidebar", "Focus", "Selection", "Scroll",
			"Working", "Attention", "Completed", "Failed"]:
		var lbl := _row_label_prefix(name)
		assert_not_null(lbl, "the %s row must exist" % name)
		assert_eq(lbl.custom_minimum_size.x, 96.0,
			"color row labels must share one minimum width so pickers align")
	assert_string_contains(_row_label_prefix("Selection").text, "(40%)",
		"a translucent swatch names its opacity in the row")
	assert_string_contains(_row_label_prefix("Focus").text, "(30%)")

## The swatch's reading is its label: a pick updates it and the reset restores
## both the palette's colour and the words.
func test_swatch_label_follows_a_pick_and_the_reset():
	# Selection starts at the palette's translucent value and says so.
	assert_eq(_row_label_prefix("Selection").text, "Selection (40%)")
	var sel: ColorPickerButton = null
	for c in _row_label_prefix("Selection").get_parent().get_children():
		if c is ColorPickerButton:
			sel = c
	assert_not_null(sel, "the Selection row carries a picker")
	sel.color = Color(0.9, 0.1, 0.2)
	sel.color_changed.emit(sel.color)          # assignment does not emit; a pick does
	assert_eq(_row_label_prefix("Selection").text, "Selection",
		"an opaque colour drops the reading")
	assert_eq(_row_label_prefix("Selection").tooltip_text, "")
	var reset := _row_reset_prefix("Selection")
	assert_not_null(reset)
	reset.pressed.emit()
	assert_almost_eq(SettingsManager.cfg_selection.a, 0.4, 0.001)
	assert_eq(_row_label_prefix("Selection").text, "Selection (40%)",
		"the reset restores the palette's colour and the label says so again")

# ── Reset button layout ────────────────────────────────────────────────

func test_reset_buttons_sit_in_their_section_headers():
	for tab_name in ["System", "Terminal", "Appearance", "Reasoning"]:
		var btn := _tab_reset_button(tab_name)
		assert_not_null(btn, "%s section must have a reset button" % tab_name)
		assert_eq(btn.size_flags_horizontal, Control.SIZE_EXPAND_FILL,
			"%s reset keeps the shared expand flag" % tab_name)
		assert_eq(btn.alignment, HORIZONTAL_ALIGNMENT_CENTER,
			"%s reset text must be centered" % tab_name)
		var header := btn.get_parent()
		assert_not_null(header, "%s reset has a parent" % tab_name)
		if header != null:
			assert_eq(header.name, "%sResetHost" % tab_name,
				"the reset lives in the section's sticky header, not the scroll")

## The Appearance section (the colour rows plus Motion and Effects)
## overflows the one card size, so the row *Every scrollable surface has a 0 px
## scrollbar* needs that overflow to have a real bar. The card keeps its design
## size here, so the column must not widen it.
func test_a_scrolling_settings_section_shows_a_scrollbar_column():
	SettingsManager.cfg_ui_scale = 100
	_pin_window(Vector2i(1920, 1080))
	SettingsManager.apply_ui_scale()
	# The suite host carries no app theme, and the engine's own default bar is
	# also 8 px: without this the width assertion could pass for the wrong reason.
	_panel.theme = UiTheme.build()
	_panel.open()
	await wait_frames(2)
	_panel.show_section("appearance")
	await wait_frames(2)
	var tab := _panel.section_scroll("appearance")
	assert_not_null(tab, "the Appearance section is a ScrollContainer")
	if tab == null:
		return
	var bar := tab.get_v_scroll_bar()
	assert_gt(bar.max_value, bar.page, "the Appearance section's content overflows the card")
	assert_true(bar.visible, "the overflow shows a bar")
	assert_eq(bar.size.x, UiTokens.SCROLLBAR_THICKNESS, "the bar reserves the column it draws in")
	var card := (_panel.get_child(0) as Control).get_child(0) as Control
	assert_eq(card.size, SettingsPanel.CARD_SIZE,
		"a tall section keeps the design height in a window that fits it")

# ── Window fit ─────────────────────────────────────────────────────────

## The row is always present: where the display server cannot make the window
## transparent the picker is disabled and the row says why. Hiding it made a
## shipped feature look unshipped (a Wayland session under XWayland).
func test_the_window_opacity_row_is_disabled_with_a_reason_when_unsupported():
	WindowChrome.force_transparency = 0
	var panel := SettingsPanel.new(_ws)
	add_child_autofree(panel)
	await get_tree().process_frame
	var opt := panel.find_child("WindowOpacityOpt", true, false) as OptionButton
	assert_not_null(opt, "an unsupported window must still show the row")
	if opt == null:
		return
	assert_true(opt.disabled, "a pick that cannot reach the window is refused")
	var hint := panel.find_child("WindowOpacityHint", true, false) as Label
	assert_not_null(hint, "the row says why it is unavailable")
	if hint == null:
		return
	assert_string_contains(hint.text, "unavailable")
	assert_string_contains(hint.text, DisplayServer.get_name(),
		"the hint names the display server the session actually runs")

## The hint's wording is pure, so it is pinned without a window.
func test_the_opacity_hint_names_the_driver_and_the_way_out():
	assert_string_contains(SettingsPanel.opacity_hint("X11"), "unavailable")
	assert_string_contains(SettingsPanel.opacity_hint("X11"), "X11")
	assert_string_contains(SettingsPanel.opacity_hint_tooltip("X11"),
		"--display-driver wayland")

func test_the_window_opacity_row_offers_the_presets_and_saves_a_pick():
	WindowChrome.force_transparency = 1
	var panel := SettingsPanel.new(_ws)
	add_child_autofree(panel)
	await get_tree().process_frame
	var opt := panel.find_child("WindowOpacityOpt", true, false) as OptionButton
	assert_not_null(opt, "a supported window must show the opacity picker")
	if opt == null:
		return
	assert_false(opt.disabled, "a supported window offers the pick")
	assert_null(panel.find_child("WindowOpacityHint", true, false),
		"and says nothing about being unavailable")
	assert_eq(opt.item_count, SettingsManager.OPACITY_PRESETS.size(),
		"the picker offers exactly the stored vocabulary")
	assert_eq(opt.get_item_text(0), "100%", "an opaque window is the first step")
	var idx := SettingsManager.OPACITY_PRESETS.find(80)
	opt.selected = idx
	opt.item_selected.emit(idx)
	assert_eq(SettingsManager.cfg_window_opacity, 80, "the pick must reach the setting")
	assert_eq(MockAutoloads.get_store(SettingsManager.SETTINGS_FILE).get("window_opacity"), 80,
		"the pick saves, so the choice survives a restart")

func test_the_terminal_padding_row_writes_and_saves():
	var spin := _panel.find_child("TerminalPaddingSpin", true, false) as SpinBox
	assert_not_null(spin, "the Appearance tab carries the terminal padding row")
	if spin == null:
		return
	assert_eq(spin.value, PaneTypes.TERMINAL_PADDING_DEFAULT,
		"a fresh install offers the default inset")
	spin.value = 12
	_panel._debounce_timer.timeout.emit()
	assert_eq(SettingsManager.cfg_terminal_padding, 12,
		"the spin must reach the setting")
	assert_eq(MockAutoloads.get_store(SettingsManager.SETTINGS_FILE).get("terminal_padding"), 12,
		"the debounced save must reach the store")

# ── Color picker OK/Cancel ─────────────────────────────────────────────

func _color_picker_for(label_text: String) -> ColorPickerButton:
	var lbl := _row_label(label_text)
	assert_not_null(lbl, "row label must exist: " + label_text)
	for c in lbl.get_parent().get_children():
		if c is ColorPickerButton:
			return c
	return null

func _row_label(label_text: String) -> Label:
	for lbl in _panel.find_children("*", "Label", true, false):
		if lbl.text == label_text:
			return lbl
	return null

## The colour row for `text`. Five rows read as their setting name; two carry
## their swatch's reading in brackets (`Selection (40%)`). The bracket guard
## keeps `Scroll` away from the Terminal tab's `Scroll lines:`.
func _row_label_prefix(text: String) -> Label:
	for lbl in _panel.find_children("*", "Label", true, false):
		if lbl.text == text or lbl.text.begins_with(text + " ("):
			return lbl
	return null

func _row_reset_prefix(text: String) -> Button:
	var lbl := _row_label_prefix(text)
	if lbl == null:
		return null
	for c in lbl.get_parent().get_children():
		if c is Button and Icons.glyph(c) == Icons.RESET:
			return c
	return null

func test_color_pickers_have_ok_cancel_buttons():
	var picker := _color_picker_for("Wrapper bg")
	assert_not_null(picker, "wrapper bg row must carry a ColorPickerButton")
	picker.pressed.emit()  # first press creates the picker pane
	assert_not_null(picker.get_picker(), "pressing must create the picker")
	var texts: Array[String] = []
	for b in picker.get_picker().find_children("*", "Button", true, false):
		texts.append(b.text)
	assert_has(texts, "OK", "picker pane must offer an OK button")
	assert_has(texts, "Cancel", "picker pane must offer a Cancel button")

func test_color_picker_cancel_restores_pre_open_color():
	var picker := _color_picker_for("Wrapper bg")
	assert_not_null(picker)
	var pre_open := picker.color
	picker.pressed.emit()
	assert_not_null(picker.get_picker())
	# Simulate the popup-open capture and a live pick.
	picker.set_meta("_pre_open_color", pre_open)
	picker.color = Color(0.9, 0.1, 0.2)
	var cancel: Button = null
	for b in picker.get_picker().find_children("*", "Button", true, false):
		if b.text == "Cancel":
			cancel = b
			break
	assert_not_null(cancel)
	cancel.pressed.emit()
	assert_eq(picker.color, pre_open, "Cancel must restore the pre-open color")

# ── Concept dialog width ───────────────────────────────────────────────

func _find_accept_dialog(node: Node) -> AcceptDialog:
	for c in node.get_children():
		if c is AcceptDialog:
			return c
		var found := _find_accept_dialog(c)
		if found != null:
			return found
	return null

func test_concept_dialog_is_90_percent_of_card_width():
	# The card is content-sized now, and this panel's own rect is the 64x64
	# headless viewport until it is given a size and refitted. A dialog whose
	# width is a share of the card needs the real card, not that transient.
	_panel.size = Vector2(1200, 800)
	_panel._fit_settings_card()
	await get_tree().process_frame
	await get_tree().process_frame
	assert_eq(_panel._card.size.x, SettingsPanel.CARD_SIZE.x,
		"the fixture needs a card at its design width")
	_panel._show_concept_dialog(-1)
	var dlg := _find_accept_dialog(_panel)
	assert_not_null(dlg, "concept dialog must exist after opening")
	assert_almost_eq(float(dlg.min_size.x), _panel._card.size.x * 0.9, 0.01,
		"concept dialog must be 90 percent of the settings card's own width")

func test_the_concept_dialog_offers_save_and_cancel():
	_panel.size = Vector2(1200, 800)
	_panel._fit_settings_card()
	await get_tree().process_frame
	_panel._show_concept_dialog(-1)
	var dlg := _find_accept_dialog(_panel)
	assert_not_null(dlg, "the dialog opens")
	if dlg == null:
		return
	var cancel: Button = dlg.get_cancel_button()
	assert_not_null(cancel, "the form carries a Cancel button, not only OK")
	dlg.canceled.emit()
	await get_tree().process_frame
	assert_null(_find_accept_dialog(_panel),
		"Cancel frees the dialog; ESC/close must not leave a hidden one behind")

# ── Titlebar toggle placement ──────────────────────────────────────────

## The pane titlebar on/off is a global setting with no per-pane equivalent, so
## the panel is the only place to find it — and it belongs with the chrome it
## switches, next to the Title bar colour, not in the System tab where a user
## looking for "titlebar" never looks.
func test_show_titlebar_toggle_lives_with_the_chrome_colors():
	var cb: CheckButton = _panel.find_child("ShowTitlebarCb", true, false)
	assert_not_null(cb, "the settings panel must expose a titlebar toggle")
	var tab := _tab_of(cb)
	assert_eq(tab, "Appearance",
		"the titlebar toggle belongs with the chrome colors, not in %s" % tab)

func test_show_titlebar_toggle_is_bound_to_the_setting():
	var cb: CheckButton = _panel.find_child("ShowTitlebarCb", true, false)
	SettingsManager.cfg_show_titlebar = true
	assert_true(cb.button_pressed, "the toggle must reflect the setting")
	cb.button_pressed = false
	_panel._debounce_timer.timeout.emit()  # the panel saves on a debounce
	assert_false(SettingsManager.cfg_show_titlebar,
		"toggling it off must reach the setting that hides every titlebar")

func test_appearance_reset_restores_the_titlebar():
	SettingsManager.cfg_show_titlebar = false
	_panel.find_child("ShowTitlebarCb", true, false).button_pressed = false
	var btn := _tab_reset_button("Appearance")
	assert_not_null(btn, "the Appearance tab must have a reset")
	btn.pressed.emit()
	assert_true(SettingsManager.cfg_show_titlebar,
		"resetting Appearance must bring the titlebars back")

## The section whose content column holds `node`.
func _tab_of(node: Node) -> String:
	for id in SettingsPanel.SETTINGS_SECTIONS:
		var title: String = SettingsPanel.SECTION_TITLES[id]
		var content := _panel.section_content(title)
		if content != null and (content == node or content.is_ancestor_of(node)):
			return title
	return ""

# ── Scrollback on disk ─────────────────────────────────────────────────

## The store is bounded by rows *and* bytes, so a user cannot work out what
## scrollback costs from the "History lines" setting — the panel has to say it.
func test_terminal_tab_reports_the_scrollback_store_size():
	var label: Label = null
	for candidate in _panel.find_children("*", "Label", true, false):
		if candidate.name == "HistorySizeLabel":
			label = candidate
			break
	assert_not_null(label, "the Terminal tab must carry a scrollback size row")
	assert_ne(label.text, "", "the row must show something, even with no store yet")
	assert_true(
		label.text.ends_with("B") or label.text == "unavailable",
		"the row must be a byte count; got '%s'" % label.text
	)
	# The path behind the number is worth a hover: it is where the user would
	# look (or delete) if the number got large - and a hover needs a target,
	# because the tooltip lookup skips a MOUSE_FILTER_IGNORE control.
	assert_string_contains(label.tooltip_text, "history.db")
	assert_eq(label.mouse_filter, Control.MOUSE_FILTER_STOP,
		"a MOUSE_FILTER_IGNORE label is never a hover target, so the tooltip would never show")

## The row must show what the store answers, in the units it answers in — the
## provider is pinned here because the real store grows while the suite runs.
func test_the_row_reports_what_the_store_answers():
	_panel._history_stats_provider = func():
		return '{"path": "/tmp/user/history.db", "bytes": 1536}'
	_panel._refresh_history_size()
	var label: Label = null
	for candidate in _panel.find_children("*", "Label", true, false):
		if candidate.name == "HistorySizeLabel":
			label = candidate
			break
	assert_not_null(label)
	assert_eq(label.text, "1.5 KiB")
	assert_string_contains(label.tooltip_text, "/tmp/user/history.db")

## Every label in the panel that carries a tooltip must be reachable by the
## pointer: the viewport's tooltip lookup skips a `MOUSE_FILTER_IGNORE` control,
## so the sentence is unreadable however good it is. The per-row fixes in this
## file are the concrete cases; this is the one assertion a new row cannot get
## past. (`Button`, `OptionButton` and the swatch rows are hover targets by
## construction, and their tooltips are not labels.)
func test_no_tooltip_label_ignores_the_mouse():
	for label in _panel.find_children("*", "Label", true, false):
		var lbl := label as Label
		if lbl == null or lbl.tooltip_text == "":
			continue
		assert_ne(lbl.mouse_filter, Control.MOUSE_FILTER_IGNORE,
			"the '%s' label carries a tooltip ('%s') but ignores the mouse"
			% [lbl.name, lbl.tooltip_text])

func test_format_bytes_scales_through_the_units():
	assert_eq(SettingsPanel.format_bytes(0), "0 B")
	assert_eq(SettingsPanel.format_bytes(999), "999 B")
	assert_eq(SettingsPanel.format_bytes(1024), "1.0 KiB")
	assert_eq(SettingsPanel.format_bytes(1536), "1.5 KiB")
	assert_eq(SettingsPanel.format_bytes(5 * 1024 * 1024), "5.0 MiB")
	assert_eq(SettingsPanel.format_bytes(3 * 1024 * 1024 * 1024), "3.0 GiB")
	assert_eq(SettingsPanel.format_bytes(-1), "unavailable")

# ── The UI scale picker ────────────────────────────────────────────────

func _ui_scale_opt() -> OptionButton:
	for opt in _panel.find_children("*", "OptionButton", true, false):
		if opt.name == "UiScaleOpt":
			return opt
	return null

func test_the_ui_scale_picker_offers_every_preset():
	var opt := _ui_scale_opt()
	assert_not_null(opt, "the Appearance tab carries a UI scale picker")
	assert_eq(opt.item_count, SettingsManager.UI_SCALE_PRESETS.size())
	for i in SettingsManager.UI_SCALE_PRESETS.size():
		assert_eq(opt.get_item_text(i), "%d%%" % SettingsManager.UI_SCALE_PRESETS[i])
	assert_eq(opt.selected, 0, "a fresh install sits at 100 %")

func test_selecting_a_scale_writes_and_saves_it():
	var opt := _ui_scale_opt()
	var idx := SettingsManager.UI_SCALE_PRESETS.find(150)
	opt.item_selected.emit(idx)
	assert_eq(SettingsManager.cfg_ui_scale, 150)
	assert_eq(MockAutoloads.get_store(SettingsManager.SETTINGS_FILE).get("ui_scale"), 150,
		"the picker saves, so the choice survives a restart")
	# Leave the shared autoload at its default for the suites that follow.
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()

func test_a_stored_value_that_is_not_a_preset_is_shown_as_its_own_entry():
	# The FPS picker's documented trap, in the same shape: `find()` returns -1
	# and `selected = -1` would leave the dropdown blank, hiding the value.
	# A second panel is built because the picker's items are fixed at
	# construction.
	SettingsManager.cfg_ui_scale = 133
	var panel := SettingsPanel.new(_ws)
	add_child_autofree(panel)
	await get_tree().process_frame
	var opt: OptionButton = null
	for o in panel.find_children("*", "OptionButton", true, false):
		if o.name == "UiScaleOpt":
			opt = o
			break
	assert_not_null(opt)
	assert_eq(opt.item_count, SettingsManager.UI_SCALE_PRESETS.size() + 1)
	assert_eq(opt.get_item_text(opt.item_count - 1), "133% (custom)")
	assert_eq(opt.selected, opt.item_count - 1, "the stored value is the visible selection")
	SettingsManager.cfg_ui_scale = 100

## The hint is the row's other half: the window can refuse a scale, and a
## picker that shows only the request would hide what is on screen.
func test_the_scale_hint_names_the_scale_the_window_shows():
	assert_eq(SettingsPanel.ui_scale_hint(125, 125), "",
		"no hint when the window shows the request")
	assert_eq(SettingsPanel.ui_scale_hint(125, 100), "shown at 100 %")
	assert_string_contains(SettingsPanel.ui_scale_hint_tooltip(125, 100), "560 x 340")
	assert_eq(SettingsPanel.ui_scale_hint_tooltip(125, 125), "")

func test_the_hint_follows_the_capped_scale():
	_pin_window(Vector2i(560, 340))
	SettingsManager.cfg_ui_scale = 125
	SettingsManager.apply_ui_scale()
	_panel._refresh_ui_scale_hint()
	var hint: Label = _panel.find_child("UiScaleHint", true, false)
	assert_not_null(hint, "the scale row carries the hint label")
	assert_eq(hint.text, "shown at 100 %")
	assert_eq(hint.theme_type_variation, UiTheme.MUTED_LABEL)
	assert_eq(hint.mouse_filter, Control.MOUSE_FILTER_STOP,
		"a MOUSE_FILTER_IGNORE label is never a hover target, so the tooltip would never show")
	# Leave the shared autoload at its default for the suites that follow.
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()

# ── Appearance mode ────────────────────────────────────────────────────

## The picker belongs to the tab whose colours it decides, and it must show the
## stored value rather than a fixed default - the panel reads it when it is
## built, which is what a restart on a stored Light mode looks like.
func test_the_appearance_picker_is_in_the_appearance_tab():
	SettingsManager.cfg_appearance_mode = SettingsManager.APPEARANCE_LIGHT
	SettingsManager.apply_appearance()
	var panel := SettingsPanel.new(_ws)
	add_child_autofree(panel)
	await get_tree().process_frame
	var opt: Control = panel.find_child("AppearanceOpt", true, false)
	assert_not_null(opt, "the Appearance section must expose the colour mode")
	var content := panel.section_content("appearance")
	assert_not_null(content)
	if opt != null and content != null:
		assert_true(content.is_ancestor_of(opt),
			"the picker lives in the Appearance section")
	assert_eq(opt.get_child_count(), 3, "Dark, Light, Follow system, on screen at once")
	assert_eq(UiWidgets.radio_index(opt), SettingsManager.APPEARANCE_LIGHT,
		"the picker reflects the stored mode")
	SettingsManager.cfg_appearance_mode = SettingsManager.APPEARANCE_DARK
	SettingsManager.apply_appearance()

func test_picking_light_applies_it():
	watch_signals(SettingsManager)
	var opt: Control = _panel.find_child("AppearanceOpt", true, false)
	UiWidgets.radio_step(opt, SettingsManager.APPEARANCE_LIGHT - UiWidgets.radio_index(opt))
	assert_eq(SettingsManager.cfg_appearance_mode, SettingsManager.APPEARANCE_LIGHT)
	assert_signal_emitted(SettingsManager, "appearance_changed")
	assert_eq(UiPalette.active().SURFACE, UiPalette.light().SURFACE,
		"the save resolves the palette the mode chose")
	SettingsManager.cfg_appearance_mode = SettingsManager.APPEARANCE_DARK
	SettingsManager.apply_appearance()

func test_appearance_reset_returns_to_dark():
	SettingsManager.cfg_appearance_mode = SettingsManager.APPEARANCE_LIGHT
	SettingsManager.apply_appearance()
	var btn := _tab_reset_button("Appearance")
	assert_not_null(btn, "the Appearance tab must have a reset")
	btn.pressed.emit()
	assert_eq(SettingsManager.cfg_appearance_mode, SettingsManager.APPEARANCE_DARK)
	assert_eq(UiPalette.active().SURFACE, UiPalette.dark().SURFACE)
	assert_eq(SettingsManager.cfg_wrapper_bg, UiPalette.active().BG,
		"the colour rows reset to the palette the reset just chose")

# ── Commands tab ───────────────────────────────────────────────────────

func _command_list() -> ItemList:
	return _panel.find_child("CommandList", true, false)

func _command_button(role: String) -> Button:
	return _panel._command_actions.get(role)

func _seed_commands() -> void:
	SavedCommandStore.add("Build", "cargo build", false)
	SavedCommandStore.add("Deploy", "make deploy", true)
	_panel._refresh_command_list()

func test_the_about_tab_names_the_renderer():
	var label := _panel.find_child("RendererLabel", true, false) as Label
	assert_not_null(label, "the About tab carries the renderer line")
	if label == null:
		return
	assert_true(label.text.begins_with("Renderer: "), "the line is labelled")
	assert_gt(label.text.length(), len("Renderer: "),
		"and names the live renderer, not just the label")

func test_the_commands_tab_lists_the_store_in_order():
	_seed_commands()
	var list := _command_list()
	assert_not_null(list, "the Commands tab carries the list")
	assert_eq(_tab_of(list), "Commands")
	assert_eq(list.item_count, 2)
	assert_eq(list.get_item_text(0), "Build  (Insert)", "a row says how it behaves")
	assert_eq(list.get_item_text(1), "Deploy  (Run)")
	assert_eq(list.get_item_tooltip(0), "cargo build", "the command itself is the tooltip")

func test_the_empty_state_says_how_to_start():
	var list := _command_list()
	assert_false(list.visible, "an empty store hides the list")
	var empty: Label = _panel.find_child("CommandEmpty", true, false)
	assert_true(empty.visible)
	assert_string_contains(empty.text, "Add")

func test_add_stores_the_typed_command_with_run_off():
	_panel._show_command_dialog(-1)
	var dlg := _find_accept_dialog(_panel)
	assert_not_null(dlg, "the form opens")
	var name_le: LineEdit = dlg.find_child("CommandName", true, false)
	var command_le: LineEdit = dlg.find_child("CommandText", true, false)
	var run_cb: CheckButton = dlg.find_child("CommandRun", true, false)
	assert_false(run_cb.button_pressed, "a new command inserts; pressing Enter is opt-in")
	name_le.text = "Build"
	command_le.text = "cargo build"
	dlg.confirmed.emit()
	assert_eq(SavedCommandStore.all(),
		[{"name": "Build", "command": "cargo build", "run": false}])
	assert_eq(_command_list().item_count, 1)
	await wait_frames(1)
	assert_false(is_instance_valid(dlg), "a stored entry closes the form")

## A refusal must not cost the text the user just typed: the dialog is built
## with `dialog_hide_on_ok = false` so only a stored entry closes it.
func test_a_duplicate_name_keeps_the_form_and_the_text():
	_seed_commands()
	_panel._show_command_dialog(-1)
	var dlg := _find_accept_dialog(_panel)
	assert_false(dlg.dialog_hide_on_ok, "a refusal has to be able to keep the dialog")
	var name_le: LineEdit = dlg.find_child("CommandName", true, false)
	name_le.text = "build"
	dlg.confirmed.emit()
	await wait_frames(1)
	assert_true(is_instance_valid(dlg), "the form stays open after a refusal")
	assert_eq(name_le.text, "build", "what the user typed survives")
	assert_eq(SavedCommandStore.all().size(), 2, "the store is unchanged")
	dlg.queue_free()

func test_edit_rewrites_the_selected_entry_in_place():
	_seed_commands()
	_panel._command_list.select(1)
	_panel._edit_selected_command()
	var dlg := _find_accept_dialog(_panel)
	assert_not_null(dlg, "Edit opens the form on the selected entry")
	assert_eq((dlg.find_child("CommandName", true, false) as LineEdit).text, "Deploy",
		"the form starts from the entry")
	(dlg.find_child("CommandText", true, false) as LineEdit).text = "make deploy PROD=1"
	(dlg.find_child("CommandRun", true, false) as CheckButton).button_pressed = false
	dlg.confirmed.emit()
	var entries := SavedCommandStore.all()
	assert_eq(entries.size(), 2, "the seeded pair is the store")
	if entries.size() < 2:
		return
	assert_eq(entries[1],
		{"name": "Deploy", "command": "make deploy PROD=1", "run": false})
	assert_eq(entries[0]["name"], "Build", "the other entry is untouched")

func test_delete_and_reorder_follow_the_store():
	_seed_commands()
	_panel._command_list.select(0)
	_panel._move_selected_command(1)
	assert_eq(SavedCommandStore.all().map(func(e): return e["name"]), ["Deploy", "Build"])
	assert_eq(Array(_panel._command_list.get_selected_items()), [1],
		"the moved row stays selected")
	_panel._delete_selected_command()
	assert_eq(SavedCommandStore.all().map(func(e): return e["name"]), ["Deploy"])

func test_the_row_buttons_follow_the_selection():
	_seed_commands()
	var list := _command_list()
	assert_eq(Array(list.get_selected_items()), [], "a fresh list selects nothing")
	_panel._sync_command_buttons()
	assert_true(_command_button("edit").disabled, "nothing selected, nothing to edit")
	assert_true(_command_button("delete").disabled)
	assert_false(_command_button("add").disabled, "Add works with nothing selected")
	list.select(0)
	_panel._sync_command_buttons()
	assert_false(_command_button("edit").disabled)
	assert_true(_command_button("up").disabled, "the first row cannot move up")
	assert_false(_command_button("down").disabled)
	list.select(1)
	_panel._sync_command_buttons()
	assert_false(_command_button("up").disabled)
	assert_true(_command_button("down").disabled, "the last row cannot move down")

func test_open_commands_lands_on_the_commands_section_and_can_open_the_form():
	_panel.open_commands()
	assert_true(_panel.visible)
	assert_eq(_panel.current_section(), "Commands")
	var rail_btn: Button = _panel._rail_buttons.get("commands")
	assert_not_null(rail_btn)
	if rail_btn != null:
		assert_true(rail_btn.has_focus(),
			"a deep link lands the keyboard on the rail row it selected")
	assert_null(_find_accept_dialog(_panel), "no form unless asked for")
	_panel.open_commands(true)
	assert_not_null(_find_accept_dialog(_panel), "add_now opens the form")

# ── Rail and sections ─────────────────────────────────────────────────

func test_every_section_is_a_rail_row():
	for id in SettingsPanel.SETTINGS_SECTIONS:
		var btn: Button = _panel._rail_buttons.get(id)
		assert_not_null(btn, "%s has a rail row" % id)
		if btn == null:
			continue
		var text_label := UiWidgets.icon_text_label(btn)
		assert_not_null(text_label, "%s draws an icon+text row" % id)
		if text_label != null:
			assert_eq(text_label.text, SettingsPanel.SECTION_TITLES[id])
		assert_eq(btn.text, "", "the words live in the row, not Button.text")
		assert_true(btn.toggle_mode, "%s is a selection row" % id)
		assert_eq(btn.accessibility_name, SettingsPanel.SECTION_TITLES[id])
		assert_true(btn.has_meta(UiWidgets.META),
			"%s is built by the widget factory" % id)
	assert_eq(_panel.current_section(), "System", "the first section is current on build")
	assert_true((_panel._rail_buttons["system"] as Button).button_pressed)

func test_the_rail_lists_the_sections_in_registry_order():
	assert_eq(_panel._rail.get_child(0), _panel._rail_mode_btn,
		"the fold control sits at the top of the rail")
	var titles: Array[String] = []
	for id in SettingsPanel.SETTINGS_SECTIONS:
		var btn: Button = _panel._rail_buttons.get(id)
		var text_label := UiWidgets.icon_text_label(btn)
		titles.append(text_label.text if text_label != null else "")
		assert_eq(SettingsPanel.SECTION_GLYPHS[id],
			UiWidgets.icon_text_glyph(btn).text if UiWidgets.icon_text_glyph(btn) != null else "")
	assert_eq(titles, ["System", "Performance", "Terminal", "Appearance",
		"Shortcuts", "Reasoning", "Concepts", "Commands", "About"],
		"Performance sits after System; Shortcuts stays directly below Appearance")

## GUI-139: the rail has no variation of its own any more. A section row is a
## factory button, so the sidebar's rows and the rail's rows resolve the same
## stylebox in the same state, and the current section is the pressed state.
func test_the_rail_uses_the_one_button_treatment():
	_panel.theme = UiTheme.build()
	var btn: Button = _panel._rail_buttons["system"]
	assert_eq(btn.theme_type_variation, &"", "the rail row is a plain button")
	var pressed := btn.get_theme_stylebox("pressed") as StyleBoxFlat
	assert_not_null(pressed, "the current row resolves the theme's pressed box")
	if pressed == null:
		return
	assert_eq(pressed.border_width_left, 1, "the rail no longer draws a 2 px leading edge")
	assert_eq(pressed.border_color, UiPalette.active().ACCENT)
	assert_eq(pressed.shadow_size, 2, "the pressed box keeps the shared extent")
	assert_eq(pressed.shadow_color.a, 0.0, "a pressed row does not cast a second shadow")
	var normal := btn.get_theme_stylebox("normal") as StyleBoxFlat
	assert_not_null(normal)
	if normal != null:
		assert_eq(normal.bg_color, UiPalette.active().SURFACE_RAISED)
		assert_eq(normal.shadow_color, UiPalette.active().SHADOW,
			"the resting row carries the same contact shadow as a sidebar row")

func test_a_section_switch_is_instant():
	_panel.open()
	await wait_frames(2)
	var first_size := _panel._card.size
	_panel.show_section("appearance")
	assert_eq(_panel._card.size, first_size, "a section switch never reflows the card")
	var app: Control = _panel._sections["appearance"]["host"]
	assert_eq(app.modulate.a, 1.0, "the incoming section is already on screen")
	assert_false(app.has_meta(UiMotion.ARRIVAL_META), "no arrival tween is recorded")
	assert_false((_panel._sections["system"]["host"] as Control).visible)
	_panel.show_section("concepts")
	var con: Control = _panel._sections["concepts"]["host"]
	assert_eq(con.modulate.a, 1.0)
	assert_false(con.has_meta(UiMotion.ARRIVAL_META))

func test_back_and_forward_walk_visited_sections():
	_panel.open()
	await wait_frames(2)
	_panel.show_section("appearance")
	_panel.show_section("concepts")
	assert_eq(_panel.current_section(), "Concepts")
	_panel._go_back()
	assert_eq(_panel.current_section(), "Appearance")
	_panel._go_back()
	assert_eq(_panel.current_section(), "System")
	assert_true(_panel._back_btn.disabled, "Back is disabled at the trail's root")
	assert_false(_panel._forward_btn.disabled)
	_panel._go_forward()
	assert_eq(_panel.current_section(), "Appearance")

func test_the_rail_remembers_the_last_section():
	_panel.open()
	await wait_frames(2)
	_panel.show_section("concepts")
	_panel.close()
	await wait_frames(1)
	_panel.open()
	await wait_frames(2)
	assert_eq(_panel.current_section(), "Concepts")
	assert_true(_panel.section_content("concepts").is_visible_in_tree())

func test_each_section_keeps_its_scroll_offset():
	_pin_window(Vector2i(1920, 1080))
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()
	_panel.open()
	await wait_frames(2)
	_panel.show_section("appearance")
	await wait_frames(2)
	var sc := _panel.section_scroll("appearance")
	assert_not_null(sc, "the Appearance section is scrollable")
	if sc == null:
		return
	sc.scroll_vertical = 30
	await wait_frames(1)
	var held := sc.scroll_vertical
	assert_gt(held, 0, "the Appearance column can scroll")
	_panel.show_section("system")
	await wait_frames(1)
	_panel.show_section("appearance")
	await wait_frames(1)
	assert_eq(sc.scroll_vertical, held, "a hidden section keeps its own offset")

func test_up_down_move_the_rail_and_enter_enters_the_content():
	_panel.open()
	await wait_frames(2)
	var system_btn: Button = _panel._rail_buttons["system"]
	system_btn.grab_focus()
	_panel._rail_step(1)
	assert_eq(_panel.current_section(), "Performance",
		"Performance is the row after System in the registry")
	assert_true((_panel._rail_buttons["performance"] as Button).has_focus(),
		"the rail cursor follows the section")
	var ev := InputEventKey.new()
	ev.pressed = true
	ev.keycode = KEY_ENTER
	ev.physical_keycode = KEY_ENTER
	_panel._on_rail_gui_input(ev, "terminal")
	assert_true(_panel._rail_press_by_key, "Enter is remembered as a keyboard activation")
	_panel._on_rail_pressed("terminal")
	var content := _panel.section_content("terminal")
	var first := KeyboardFocus.first_reachable(content)
	assert_not_null(first)
	if first != null:
		assert_true(first.has_focus(), "Enter enters the section's first control")

func test_the_rail_and_preview_use_the_design_widths():
	_pin_window(Vector2i(1920, 1080))
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()
	_panel.theme = UiTheme.build()
	_panel.open()
	await wait_frames(2)
	_panel.show_section("appearance")
	await wait_frames(2)
	assert_eq(_panel._card.size, SettingsPanel.CARD_SIZE)
	assert_gte(_panel._rail_scroll.size.x, SettingsPanel.RAIL_MIN_WIDTH)
	assert_lte(_panel._rail_scroll.size.x, SettingsPanel.RAIL_MAX_WIDTH)
	assert_true(_panel._preview.visible)
	assert_almost_eq(_panel._preview.size.x, SettingsPanel.PREVIEW_WIDTH, 0.5)
	var host := _panel._sections["appearance"]["host"] as Control
	assert_lte(host.size.x, _panel._content_host.size.x + 0.5,
		"the section never overflows into the preview column")
	var reset := _tab_reset_button("Appearance")
	assert_not_null(reset)
	if reset != null:
		assert_lte(reset.get_global_rect().end.x,
			_panel._preview.get_global_rect().position.x + 0.5,
			"the sticky Reset stops before the preview")
	var content := _panel.section_content("appearance")
	var sc := _panel.section_scroll("appearance")
	assert_not_null(content)
	assert_not_null(sc)
	if content != null and sc != null:
		assert_lte(content.get_combined_minimum_size().x, sc.size.x + 0.5,
			"the Appearance form fits beside the preview")

func test_the_preview_hides_below_the_wide_layout():
	_pin_window(Vector2i(800, 500))
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()
	_panel.theme = UiTheme.build()
	_panel.open()
	await wait_frames(2)
	_panel.show_section("appearance")
	await wait_frames(2)
	assert_false(_panel._preview.visible,
		"the 784 px card cannot hold the preview column")
	assert_almost_eq(_panel._card.size.x, 784.0, 0.5)

## GUI-143: the rail measures its labels, folds to the 48 px icon column, and
## the selected section's glyph is the accent one in both modes.
func test_the_rail_folds_to_icons_and_keeps_its_targets():
	_pin_window(Vector2i(1920, 1080))
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()
	_panel.theme = UiTheme.build()
	_panel.open()
	await wait_frames(2)
	var text_width := _panel._rail_scroll.size.x
	assert_gte(text_width, SettingsPanel.RAIL_MIN_WIDTH)
	assert_lte(text_width, SettingsPanel.RAIL_MAX_WIDTH, "the text rail takes its labels' width")
	assert_almost_eq(SettingsPanel.RAIL_ICONS_WIDTH, float(Sidebar.ICONS_WIDTH), 0.5,
		"the icon rail is the sidebar's 48 px column")
	var content := _panel.section_content("system")
	var text_content_width := content.size.x
	var mode_btn := _panel.find_child("SettingsRailModeBtn", true, false) as Button
	assert_not_null(mode_btn, "the rail carries its fold control")
	if mode_btn == null:
		return
	assert_gt(mode_btn.size.y, 0.0, "the fold control has a visible target")
	mode_btn.pressed.emit()
	assert_eq(SettingsManager.cfg_settings_rail, SettingsManager.SETTINGS_RAIL_ICONS,
		"the fold writes the chrome setting")
	await wait_seconds(0.2)
	assert_almost_eq(_panel._rail_scroll.size.x, SettingsPanel.RAIL_ICONS_WIDTH, 0.5)
	for id in SettingsPanel.SETTINGS_SECTIONS:
		var btn: Button = _panel._rail_buttons[id]
		var text_label := UiWidgets.icon_text_label(btn)
		var glyph := UiWidgets.icon_text_glyph(btn)
		assert_false(text_label.visible, "%s hides its words in icon mode" % id)
		assert_true(glyph.visible, "%s keeps its glyph" % id)
	var system_glyph := UiWidgets.icon_text_glyph(_panel._rail_buttons["system"])
	var terminal_glyph := UiWidgets.icon_text_glyph(_panel._rail_buttons["terminal"])
	assert_eq(system_glyph.theme_type_variation, UiTheme.ACCENT_LABEL,
		"the selected section's glyph is the accent")
	assert_ne(terminal_glyph.theme_type_variation, UiTheme.ACCENT_LABEL,
		"an unselected glyph is not")
	assert_eq(KeyboardFocus.reachable_children(_panel._rail).size(),
		SettingsPanel.SETTINGS_SECTIONS.size() + 1,
		"the fold control and every section are reachable")
	await wait_seconds(0.2)
	assert_gt(_panel.section_content("system").size.x, text_content_width,
		"the content column gains the rail's difference")

	var other := SettingsPanel.new(_ws)
	add_child_autofree(other)
	other.theme = UiTheme.build()
	other.open()
	await wait_frames(2)
	assert_almost_eq(other._rail_scroll.size.x, SettingsPanel.RAIL_ICONS_WIDTH, 0.5,
		"the icon mode survives a reload")

	mode_btn.pressed.emit()
	assert_eq(SettingsManager.cfg_settings_rail, SettingsManager.SETTINGS_RAIL_TEXT)
	await wait_seconds(0.2)
	assert_almost_eq(_panel._rail_scroll.size.x, text_width, 0.5,
		"the text mode comes back at its measured width")
	await wait_frames(2)
	assert_almost_eq(_panel.section_content("system").size.x, text_content_width, 0.5,
		"the content column gives the width back")


func test_the_rail_fits_the_560x340_floor():
	_pin_window(Vector2i(560, 340))
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()
	_panel.theme = UiTheme.build()
	await get_tree().process_frame
	_panel.open()
	await wait_frames(2)
	if not is_equal_approx(_panel._card.size.x, 544.0):
		# A headless/runner window that did not take the pinned size still has
		# to measure the card at the floor; give the overlay that rect directly.
		_panel.size = Vector2(560, 340)
		_panel._fit_settings_card()
		await wait_frames(1)
	assert_almost_eq(_panel._card.size.x, 544.0, 0.5,
		"the card clamps to 560 less the 8 px card edge on each side")
	assert_gte(_panel._rail_scroll.size.x, SettingsPanel.RAIL_MIN_WIDTH)
	assert_lte(_panel._rail_scroll.size.x, SettingsPanel.RAIL_MAX_WIDTH,
		"the measured rail stays inside its clamp at the floor")
	for id in SettingsPanel.SETTINGS_SECTIONS:
		_panel.show_section(id)
		await wait_frames(1)
		var content := _panel.section_content(id)
		if content == null:
			continue
		var body: Control = _panel.section_scroll(id)
		if body == null:
			var title: String = SettingsPanel.SECTION_TITLES[id]
			body = _panel.find_child("%sBody" % title, true, false) as Control
		assert_not_null(body, "%s has a visible body" % id)
		if body == null:
			continue
		assert_lte(content.get_combined_minimum_size().x, body.size.x + 0.5,
			"%s must not clip horizontally at the floor" % id)
	assert_false(_panel._preview.visible, "the preview hides at the floor")

# ── The aligned row grid ───────────────────────────────────────────────

## GUI-141: every setting field in a section starts its control at one x, and a
## short field pairs with the next short field instead of spending a whole line.
func test_settings_rows_share_one_control_column_and_pair_by_band():
	_pin_window(Vector2i(1920, 1080))
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()
	_panel.theme = UiTheme.build()
	_panel.open()
	await wait_frames(2)
	for title in ["Terminal", "Reasoning"]:
		_panel.show_section(title)
		await wait_frames(2)
		var content := _panel.section_content(title) as SettingBands
		assert_not_null(content, "%s is a SettingBands section" % title)
		if content == null:
			continue
		var bands: Array = content.bands()
		assert_gt(bands.size(), 0, "%s has bands to check" % title)
		var first_label_x := -1.0
		var first_control_x := -1.0
		var second_label_x := -1.0
		var second_control_x := -1.0
		var paired := false
		for band in bands:
			var band_ctl := band as Control
			assert_lte(band_ctl.get_child_count(), 2,
				"%s band holds at most two fields" % title)
			if band_ctl.get_child_count() == 2:
				paired = true
			for i in band_ctl.get_child_count():
				var row := band_ctl.get_child(i) as Control
				var label := row.get_meta(UiWidgets.LABEL_NODE_META) as Label
				var control := row.get_meta(UiWidgets.CONTROL_META) as Control
				assert_not_null(label)
				assert_not_null(control)
				if label == null or control == null:
					continue
				if i == 0:
					if first_label_x < 0.0:
						first_label_x = label.get_global_rect().position.x
						first_control_x = control.get_global_rect().position.x
					assert_almost_eq(label.get_global_rect().position.x, first_label_x, 0.5,
						"%s first label column stays on one x" % title)
					assert_almost_eq(control.get_global_rect().position.x, first_control_x, 0.5,
						"%s first control column stays on one x" % title)
				else:
					if second_label_x < 0.0:
						second_label_x = label.get_global_rect().position.x
						second_control_x = control.get_global_rect().position.x
					assert_almost_eq(label.get_global_rect().position.x, second_label_x, 0.5,
						"%s second label column stays on one x" % title)
					assert_almost_eq(control.get_global_rect().position.x, second_control_x, 0.5,
						"%s second control column stays on one x" % title)
				if i > 0:
					assert_false(bool(row.get_meta(UiWidgets.WIDE_META)),
						"a declared-wide field never shares its band")
		assert_true(paired, "%s pairs at least one short field" % title)


## GUI-141: below the compact threshold every field owns its line.
func test_below_720_card_every_field_is_wide():
	_pin_window(Vector2i(560, 340))
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()
	_panel.theme = UiTheme.build()
	_panel.open()
	await wait_frames(2)
	if not is_equal_approx(_panel._card.size.x, 544.0):
		_panel.size = Vector2(560, 340)
		_panel._fit_settings_card()
		await wait_frames(1)
	_panel.show_section("Terminal")
	await wait_frames(2)
	var content := _panel.section_content("Terminal") as SettingBands
	assert_not_null(content)
	if content == null:
		return
	for band in content.bands():
		assert_eq((band as Control).get_child_count(), 1,
			"a compact card gives every field its own band")


# ── Shortcuts: the keyboard-shortcut table ─────────────────────────────

## The chord the list prints for one description, read out of the Shortcuts
## tab's grids: each row is `[chord, description]`.
func _row_chord(description: String) -> String:
	var list := _panel.find_child("ShortcutList", true, false) as VBoxContainer
	if list == null:
		return ""
	for grid in list.find_children("*", "GridContainer", true, false):
		var kids := grid.get_children()
		for i in range(0, kids.size() - 1, 2):
			if (kids[i + 1] as Label).text == description:
				return (kids[i] as Label).text
	return ""

func test_open_shortcuts_lands_on_the_shortcuts_section():
	_panel.open_shortcuts()
	await wait_frames(2)
	assert_true(_panel.visible, "opening, never toggling")
	assert_eq(_panel.current_section(), "Shortcuts",
		"the palette's Keyboard Shortcuts row asks for this section")
	var rail_btn: Button = _panel._rail_buttons.get("shortcuts")
	assert_not_null(rail_btn)
	if rail_btn != null:
		assert_true(rail_btn.has_focus(), "and the rail row carries the keyboard")

func test_the_shortcut_list_prints_the_registry_spelling():
	_panel.open_shortcuts()
	await wait_frames(2)
	# `term:*` is declared by the autoload, so it is bound in a bare panel; the
	# workspace's own app:* rows need a workspace and are covered by
	# `test_discoverability.gd`.
	assert_eq(_row_chord("Copy the selection"), ShortcutManager.chord("term:copy"))
	assert_eq(_row_chord("Copy the selection"), "Ctrl+Shift+C",
		"a literal here would be the drift this table exists to prevent")
	assert_eq(_row_chord("Open the scrollback search bar"), "Ctrl+Shift+F")
	assert_eq(_row_chord("Paste the clipboard"), "Ctrl+Shift+V")

func test_a_second_open_rebuilds_the_list_instead_of_appending():
	_panel.open_shortcuts()
	await wait_frames(2)
	var list := _panel.find_child("ShortcutList", true, false) as VBoxContainer
	assert_not_null(list)
	var first := list.get_child_count()
	assert_gt(first, 0, "the declared chords give the list at least one row")
	_panel.open_shortcuts()
	await wait_frames(2)
	assert_eq(list.get_child_count(), first,
		"the previous table is freed, not stacked under the new one")

func test_every_group_caption_precedes_its_rows_and_no_heading_is_empty():
	_panel.open_shortcuts()
	await wait_frames(2)
	var list := _panel.find_child("ShortcutList", true, false) as VBoxContainer
	# Read the cards, not a fixed count: another suite in this process may have
	# registered the workspace's own app:* actions, so which groups appear
	# depends on the run order - the structure does not.
	assert_gt(list.get_child_count(), 0, "the registry contributes at least one group")
	for card in list.get_children():
		assert_true(card is PanelContainer, "a group is one bordered card")
		if not (card is PanelContainer):
			continue
		var margin := card.get_child(0) as MarginContainer
		assert_not_null(margin, "the card pads its body")
		if margin == null:
			continue
		var body := margin.get_child(0) as VBoxContainer
		assert_not_null(body, "the card body holds the heading and grid")
		if body == null:
			continue
		assert_eq(body.get_child_count(), 2, "one heading and one grid per card")
		var heading := body.get_child(0) as Label
		var grid := body.get_child(1) as GridContainer
		assert_not_null(heading, "a group starts with its heading")
		assert_not_null(grid, "a heading is followed by its rows")
		if heading == null or grid == null:
			continue
		assert_ne(heading.text, "")
		assert_eq(heading.theme_type_variation, UiTheme.MUTED_LABEL,
			"a heading recedes instead of competing with the chords")
		assert_gt(grid.get_child_count(), 0,
			"an unbound group contributes no heading, so no grid is ever empty")

# ── Motion ─────────────────────────────────────────────────────────────

func _find_option(node_name: String) -> OptionButton:
	return _panel.find_child(node_name, true, false) as OptionButton

## Select an animation by its registry id, through the picker's own signal so
## the panel runs the same handler a click does.
func _select_animation(picker: OptionButton, id: String) -> void:
	var idx := -1
	for i in picker.item_count:
		if str(picker.get_item_metadata(i)) == id:
			idx = i
			break
	assert_ne(idx, -1, "%s must offer %s" % [picker.name, id])
	if idx == -1:
		return
	picker.item_selected.emit(idx)

func _spin_in(host: Node, spin_name: String) -> SpinBox:
	for row in host.get_children():
		for c in row.get_children():
			if c is SpinBox and c.name == spin_name:
				return c
	return null

func test_the_motion_section_lists_every_kind_and_its_animations():
	var master := _panel.find_child("MotionMaster", true, false) as CheckButton
	assert_not_null(master, "the Appearance tab carries the Motion master")
	if master != null:
		assert_eq(master.text, "Enabled", "the heading names the section; the switch names its state")
		assert_true(master.button_pressed, "Subtle is on by default")
	var level := _panel.find_child("MotionLevelOpt", true, false) as Control
	assert_not_null(level, "the level radios sit below the master")
	if level != null:
		assert_eq(level.get_child_count(), 2, "Subtle and Full; Off is the master")
		assert_eq((level.get_child(0) as Button).text, "Subtle")
		assert_eq((level.get_child(1) as Button).text, "Full")
	for kind in PaneTransitions.KINDS:
		var k := str(kind)
		var picker := _find_option("%sAnimOpt" % k.capitalize())
		assert_not_null(picker, "%s has a picker" % k)
		assert_eq(picker.item_count, PaneTransitions.animations_for(k).size(),
			"%s lists exactly the animations that serve it" % k)

func test_selecting_an_animation_rebuilds_its_property_rows():
	var picker := _find_option("CreateAnimOpt")
	var host := _panel.find_child("CreateParams", true, false)
	assert_not_null(host)

	_select_animation(picker, "fade")
	assert_not_null(_spin_in(host, "Create_duration_ms"), "fade exposes its duration")
	assert_null(_spin_in(host, "Create_scale_from"), "fade has no scale property")

	_select_animation(picker, "slide")
	assert_not_null(_spin_in(host, "Create_distance_px"), "slide exposes its distance")
	assert_null(_spin_in(host, "Create_scale_from"), "slide has no scale property")

	_select_animation(picker, "fade_scale")
	assert_not_null(_spin_in(host, "Create_scale_from"), "fade_scale exposes its scale")

	_select_animation(picker, "none")
	assert_eq(host.get_child_count(), 0, "none declares no properties")

func test_a_property_edit_reaches_the_store_after_the_debounce():
	var picker := _find_option("CreateAnimOpt")
	_select_animation(picker, "fade_scale")
	var host := _panel.find_child("CreateParams", true, false)
	var spin := _spin_in(host, "Create_scale_from")
	assert_not_null(spin)

	spin.value = 0.85
	assert_almost_eq(
		float(SettingsManager.cfg_pane_animation_params["create:fade_scale"]["scale_from"]),
		0.85, 0.001, "the edit is in memory at once")
	var writes := MockAutoloads.write_count(SettingsManager.SETTINGS_FILE)
	await wait_seconds(0.2)
	assert_gt(MockAutoloads.write_count(SettingsManager.SETTINGS_FILE), writes,
		"the shared debounce timer writes the file")

func test_the_appearance_reset_restores_motion_defaults():
	SettingsManager.cfg_motion = UiMotion.FULL
	SettingsManager.cfg_pane_animation = {"create": "fade", "close": "fade", "swap": "move"}
	SettingsManager.cfg_pane_animation_params = {"create:fade": {"duration_ms": 300.0}}
	_panel._sync_motion_rows()

	var reset := _tab_reset_button("Appearance")
	assert_not_null(reset)
	reset.pressed.emit()

	assert_eq(SettingsManager.cfg_motion, UiMotion.SUBTLE)
	assert_eq(PaneTransitions.choice("create"), "fade_scale")
	assert_true(SettingsManager.cfg_pane_animation_params.is_empty())
	var master := _panel.find_child("MotionMaster", true, false) as CheckButton
	assert_true(master.button_pressed, "the reset turns Motion back on")
	assert_eq(UiWidgets.radio_index(_panel.find_child("MotionLevelOpt", true, false)),
		UiMotion.SUBTLE - 1, "the level radios show Subtle")

func test_the_effects_section_lists_the_closed_table_and_intensity():
	var effect_opt := _panel.find_child("EffectOpt", true, false) as Control
	assert_not_null(effect_opt, "the Appearance tab carries the terminal effect radios")
	if effect_opt == null:
		return
	assert_eq(effect_opt.get_child_count(), UiEffects.AMBIENT_IDS.size(),
		"one radio per effect in the closed table")
	for i in UiEffects.AMBIENT_IDS.size():
		assert_eq((effect_opt.get_child(i) as Button).text,
			UiEffects.ambient_label(UiEffects.AMBIENT_IDS[i]),
			"the radio's label is the table's label")
	assert_eq(UiWidgets.radio_index(effect_opt),
		UiEffects.AMBIENT_IDS.find(UiEffects.DEFAULT_AMBIENT),
		"the default effect is selected")
	var intensity_opt := _panel.find_child("EffectIntensityOpt", true, false) as Control
	assert_not_null(intensity_opt, "the intensity radios sit beside it")
	if intensity_opt != null:
		assert_eq(intensity_opt.get_child_count(), 2, "Subtle and Full; Off is the master")
	var master := _panel.find_child("EffectMaster", true, false) as CheckButton
	assert_not_null(master)
	if master != null:
		assert_false(master.button_pressed, "effects are off by default")

func test_the_appearance_reset_restores_the_effect_defaults():
	SettingsManager.cfg_effect = "grain"
	SettingsManager.cfg_effect_intensity = UiEffects.FULL
	SettingsManager.cfg_reactive_effects = {
		"cat_command": {"shape": "tint", "tone": "DANGER"}}
	SettingsManager.cfg_reactive_effects_enabled = false
	SettingsManager.cfg_agent_aura = false
	SettingsManager.cfg_window_opacity = 70
	_panel._sync_effect_rows()

	var reset := _tab_reset_button("Appearance")
	assert_not_null(reset)
	reset.pressed.emit()

	assert_eq(SettingsManager.cfg_effect, UiEffects.DEFAULT_AMBIENT)
	assert_eq(SettingsManager.cfg_effect_intensity, UiEffects.OFF)
	assert_true(SettingsManager.cfg_reactive_effects.is_empty(),
		"the reset clears the reactive mapping too")
	assert_true(SettingsManager.cfg_reactive_effects_enabled,
		"the reset turns the reactive switch back on")
	assert_true(SettingsManager.cfg_agent_aura,
		"the reset turns Agent aura back on")
	var aura_cb := _panel.find_child("AgentAuraCb", true, false) as CheckButton
	assert_not_null(aura_cb)
	if aura_cb != null:
		assert_true(aura_cb.button_pressed,
			"the Agent aura checkbox follows the reset")
	assert_eq(SettingsManager.cfg_window_opacity, SettingsManager.OPACITY_DEFAULT,
		"the row moved with the window chrome: the Appearance reset restores it")
	var opacity_opt := _panel.find_child("WindowOpacityOpt", true, false) as OptionButton
	assert_not_null(opacity_opt)
	if opacity_opt != null:
		assert_eq(opacity_opt.selected,
			SettingsManager.OPACITY_PRESETS.find(SettingsManager.OPACITY_DEFAULT),
			"the opacity picker reads the default back")
	var effect_opt := _panel.find_child("EffectOpt", true, false) as Control
	assert_eq(UiWidgets.radio_index(effect_opt),
		UiEffects.AMBIENT_IDS.find(UiEffects.DEFAULT_AMBIENT),
		"the visible radios follow the store")
	assert_eq(UiWidgets.radio_index(_panel.find_child("EffectIntensityOpt", true, false)),
		0, "the intensity radios read Subtle while the master is off")
	var master := _panel.find_child("EffectMaster", true, false) as CheckButton
	assert_false(master.button_pressed, "the reset turns Effects off")

func test_effects_offers_agent_aura_toggle_and_hint():
	var cb := _panel.find_child("AgentAuraCb", true, false) as CheckButton
	assert_not_null(cb, "Effects carries the Agent aura check button")
	if cb == null:
		return
	assert_true(cb.button_pressed, "Agent aura is on by default")
	assert_eq(cb.text, "Agent aura")
	var hint := _panel.find_child("AgentAuraHint", true, false) as Label
	assert_not_null(hint, "the Agent aura hint sits beside the toggle")
	if hint != null:
		assert_eq(hint.text,
			"A border breath while an agent works, and an amber pulse when it needs attention; off at Motion Off.")
	cb.button_pressed = false
	assert_false(SettingsManager.cfg_agent_aura, "the toggle writes the setting")
	var stored: Dictionary = MockAutoloads.get_store(SettingsManager.SETTINGS_FILE)
	assert_eq(stored.get("agent_aura", true), false, "the toggle saves the setting")
	cb.button_pressed = true
	assert_true(SettingsManager.cfg_agent_aura)

func test_atmosphere_presets_leave_agent_aura_untouched():
	SettingsManager.cfg_agent_aura = false
	_panel._sync_effect_rows()
	var cb := _panel.find_child("AgentAuraCb", true, false) as CheckButton
	for preset in SettingsPanel.ATMOSPHERE_PRESETS:
		var btn := _panel.find_child(
			"Atmosphere%sBtn" % str(preset["id"]).capitalize(), true, false) as Button
		assert_not_null(btn)
		if btn == null:
			continue
		btn.pressed.emit()
		assert_false(SettingsManager.cfg_agent_aura,
			"%s does not touch Agent aura" % str(preset["id"]))
		if cb != null:
			assert_false(cb.button_pressed,
				"the checkbox keeps the user's choice")

## GUI-142: the Motion master is the only Off, and it owns every child.
func test_motion_master_off_saves_off_and_disables_children():
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	_panel._sync_motion_rows()
	var master := _panel.find_child("MotionMaster", true, false) as CheckButton
	assert_not_null(master)
	if master == null:
		return
	var picker := _find_option("CreateAnimOpt")
	assert_not_null(picker)
	if picker == null:
		return
	var row := picker.get_parent().get_parent() as Control
	var label := row.get_meta(UiWidgets.LABEL_NODE_META) as Label
	var spin := _spin_in(_panel.find_child("CreateParams", true, false), "Create_scale_from")
	assert_false(picker.disabled, "on starts enabled")
	master.button_pressed = false
	assert_eq(SettingsManager.cfg_motion, UiMotion.OFF, "off writes OFF")
	assert_true(picker.disabled, "off disables a kind picker")
	if spin != null:
		assert_false(spin.editable, "off disables a rebuilt parameter field")
	if label != null:
		assert_lt(label.modulate.a, 1.0, "off dims the row label")
	master.button_pressed = true
	assert_eq(SettingsManager.cfg_motion, UiMotion.SUBTLE, "on restores the last level")
	assert_false(picker.disabled, "on enables the kind picker")
	if spin != null:
		assert_true(spin.editable, "on enables the parameter field")
	if label != null:
		assert_eq(label.modulate.a, 1.0, "on restores the label")


## GUI-142, split for 0.8.8: the Effects master owns only the ambient rows. The
## reactive half lives under its own switch, so one decision never silences
## the other.
func test_effects_master_off_saves_off_and_disables_children():
	SettingsManager.cfg_reactive_effects = {
		"cat_command": {"shape": "tint", "tone": "DANGER"}}
	SettingsManager.cfg_effect_intensity = UiEffects.FULL
	_panel._sync_effect_rows()
	_panel._sync_reactive_rows()
	var master := _panel.find_child("EffectMaster", true, false) as CheckButton
	assert_not_null(master)
	if master == null:
		return
	var effect_group := _panel.find_child("EffectOpt", true, false) as Control
	var scope_group := _panel.find_child("ScopeOpt", true, false) as Control
	var add := _find_option("AddReactiveOpt")
	master.button_pressed = false
	assert_eq(SettingsManager.cfg_effect_intensity, UiEffects.OFF, "off writes OFF")
	for i in effect_group.get_child_count():
		assert_true((effect_group.get_child(i) as Button).disabled,
			"off disables the effect radios")
	for i in scope_group.get_child_count():
		assert_true((scope_group.get_child(i) as Button).disabled,
			"off disables the scope radios")
	assert_false(add.disabled, "ambient off leaves the reactive Add picker live")
	assert_true(SettingsManager.cfg_reactive_effects_enabled,
		"ambient off does not touch the reactive switch")
	var row := _reactive_row("cat_command")
	if row != null:
		assert_false((row.get_child(1) as OptionButton).disabled,
			"ambient off keeps the cue picker editable")
	master.button_pressed = true
	assert_eq(SettingsManager.cfg_effect_intensity, UiEffects.FULL,
		"on restores the last intensity")
	assert_false((effect_group.get_child(0) as Button).disabled,
		"on enables the effect radios")


## The reactive half's own master: Off writes the store, sweeps its rows, and
## stops the runtime cue; the rules and the ambient intensity survive.
func test_the_reactive_master_off_gates_firing_and_its_rows():
	SettingsManager.cfg_reactive_effects = {
		"cat_command": {"shape": "tint", "tone": "DANGER"}}
	SettingsManager.cfg_reactive_effects_enabled = true
	SettingsManager.cfg_effect_intensity = UiEffects.FULL
	_panel._sync_reactive_rows()
	var master := _panel.find_child("ReactiveMaster", true, false) as CheckButton
	assert_not_null(master)
	if master == null:
		return
	assert_true(master.button_pressed, "on starts pressed")
	var add := _find_option("AddReactiveOpt")
	master.button_pressed = false
	assert_false(SettingsManager.cfg_reactive_effects_enabled, "off writes the store")
	var stored: Dictionary = MockAutoloads.get_store(SettingsManager.SETTINGS_FILE)
	assert_eq(stored.get("reactive_effects_enabled", true), false, "off persists")
	assert_true(add.disabled, "off disables the Add picker")
	var row := _reactive_row("cat_command")
	if row != null:
		assert_true((row.get_child(1) as OptionButton).disabled,
			"off disables the cue picker")
	assert_eq(UiEffects.reactive_for("cat_command"), {},
		"off stops the cue from firing")
	assert_eq(SettingsManager.cfg_effect_intensity, UiEffects.FULL,
		"reactive off does not touch the ambient intensity")
	master.button_pressed = true
	assert_eq(UiEffects.reactive_for("cat_command"),
		{"shape": "tint", "tone": "DANGER"},
		"on restores firing without touching the rules")
	assert_false(add.disabled, "on enables the Add picker")


func test_a_radio_selection_saves_and_applies():
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	_panel._sync_motion_rows()
	var level := _panel.find_child("MotionLevelOpt", true, false) as Control
	UiWidgets.radio_step(level, 1)
	assert_eq(SettingsManager.cfg_motion, UiMotion.FULL, "the level radio writes the store")
	assert_string_contains(_panel._preview.caption_text(), "Create",
		"the level change replays the create transition")

	SettingsManager.cfg_effect = "crt"
	SettingsManager.cfg_effect_intensity = UiEffects.SUBTLE
	_panel._sync_effect_rows()
	var effect_group := _panel.find_child("EffectOpt", true, false) as Control
	UiWidgets.radio_step(effect_group, 1)
	assert_eq(SettingsManager.cfg_effect, "grain", "the effect radio writes the closed id")
	assert_string_contains(_panel._preview.caption_text(), "Film grain",
		"the effect change replays the preview")


## The row for one concept in the reactive table, or null.
func _reactive_row(concept: String) -> HBoxContainer:
	for node in _panel.find_children("*", "HBoxContainer", true, false):
		var parent := node.get_parent()
		if parent == null or str(parent.name) != "ReactiveRules":
			continue
		var label := node.get_child(0) as Label
		if label != null and label.text == concept:
			return node as HBoxContainer
	return null

func _concept_choice(concept: String) -> int:
	var add := _find_option("AddReactiveOpt")
	if add == null:
		return -1
	for i in add.item_count:
		if str(add.get_item_metadata(i)) == concept:
			return i
	return -1

func test_adding_a_reactive_rule_stores_and_renders_it():
	var add := _find_option("AddReactiveOpt")
	assert_not_null(add, "the empty table offers an Add picker")
	var idx := _concept_choice("cat_command")
	assert_true(idx > 0, "a shipped concept is offered")
	add.item_selected.emit(idx)
	assert_eq(SettingsManager.cfg_reactive_effects.get("cat_command", {}),
		{"shape": "pulse", "tone": "ACCENT"},
		"a new rule starts on the pulse shape in the accent tone")
	var row := _reactive_row("cat_command")
	assert_not_null(row, "the rule renders as a row")
	if row == null:
		return
	var shape_opt := row.get_child(1) as OptionButton
	var tone_opt := row.get_child(2) as OptionButton
	assert_eq(str(shape_opt.get_item_metadata(shape_opt.selected)), "pulse")
	assert_eq(str(tone_opt.get_item_metadata(tone_opt.selected)), "ACCENT")
	assert_eq(_concept_choice("cat_command"), -1, "a mapped concept leaves the Add list")

func test_a_reactive_row_offers_shape_and_tone_and_test_plays_the_pair():
	_pin_window(Vector2i(1920, 1080))
	SettingsManager.cfg_reactive_effects = {
		"cat_command": {"shape": "tint", "tone": "DANGER"}}
	_panel.open()
	_panel.show_section("appearance")
	await get_tree().process_frame
	await get_tree().process_frame
	_panel._sync_reactive_rows()
	await get_tree().process_frame
	var row := _reactive_row("cat_command")
	assert_not_null(row)
	if row == null:
		return
	var shape_opt := row.get_child(1) as OptionButton
	var tone_opt := row.get_child(2) as OptionButton
	assert_not_null(shape_opt, "the row has a shape picker")
	assert_not_null(tone_opt, "the row has a tone picker")
	if shape_opt == null or tone_opt == null:
		return
	assert_eq(shape_opt.item_count, UiEffects.REACTIVE_IDS.size() + 1,
		"Off plus one entry per shape")
	assert_eq(tone_opt.item_count, UiEffects.TONES.size())
	var edge_idx := UiEffects.REACTIVE_IDS.find("edge_sweep") + 1
	shape_opt.select(edge_idx)
	shape_opt.item_selected.emit(edge_idx)
	await get_tree().process_frame
	await get_tree().process_frame
	var updated := _reactive_row("cat_command")
	assert_not_null(updated)
	if updated == null:
		return
	var new_tone := updated.get_child(2) as OptionButton
	assert_not_null(new_tone)
	if new_tone == null:
		return
	var warn_idx := UiEffects.TONES.find("WARNING")
	new_tone.select(warn_idx)
	new_tone.item_selected.emit(warn_idx)
	await get_tree().process_frame
	await get_tree().process_frame
	assert_eq(SettingsManager.cfg_reactive_effects.get("cat_command", {}),
		{"shape": "edge_sweep", "tone": "WARNING"})
	var final_row := _reactive_row("cat_command")
	assert_not_null(final_row)
	if final_row == null:
		return
	var test_btn: Button = null
	for child in final_row.get_children():
		if child is Button and (child as Button).text == "Test":
			test_btn = child as Button
			break
	assert_not_null(test_btn)
	if test_btn == null:
		return
	test_btn.pressed.emit()
	var cue = _panel._preview._sample_a.cue_layer()
	assert_eq(cue._cue_shape, "edge_sweep", "Test plays the row's shape")
	assert_eq(cue._cue_tone, "WARNING", "Test plays the row's tone")

func test_removing_a_reactive_rule_clears_it():
	SettingsManager.cfg_reactive_effects = {
		"cat_command": {"shape": "tint", "tone": "DANGER"}}
	_panel._sync_reactive_rows()
	var row := _reactive_row("cat_command")
	assert_not_null(row)
	var remove: Button = null
	if row != null:
		for child in row.get_children():
			if child is Button and Icons.glyph(child) == Icons.DELETE:
				remove = child
				break
	assert_not_null(remove, "the row carries its remove button")
	if remove == null:
		return
	remove.pressed.emit()
	await get_tree().process_frame
	assert_false(SettingsManager.cfg_reactive_effects.has("cat_command"),
		"the remove button erases the rule")
	assert_null(_reactive_row("cat_command"))

func test_off_clears_a_reactive_rule():
	SettingsManager.cfg_reactive_effects = {
		"cat_command": {"shape": "tint", "tone": "DANGER"}}
	_panel._sync_reactive_rows()
	var row := _reactive_row("cat_command")
	assert_not_null(row)
	if row == null:
		return
	var opt := row.get_child(1) as OptionButton
	opt.item_selected.emit(0)
	await get_tree().process_frame
	assert_false(SettingsManager.cfg_reactive_effects.has("cat_command"),
		"picking Off is the same as removing the rule")

func test_the_reactive_table_hides_add_at_the_cap():
	var rules := {}
	for i in UiEffects.MAX_RULES:
		rules["concept_%d" % i] = {"shape": "tint", "tone": "DANGER"}
	SettingsManager.cfg_reactive_effects = rules
	_panel._sync_reactive_rows()
	assert_false(_find_option("AddReactiveOpt").visible, "no ninth rule can be added")
	assert_eq(_panel.find_child("ReactiveRules", true, false).get_child_count(),
		UiEffects.MAX_RULES, "one row per stored rule")

## The System section's sidebar row: the two positions, an immediate save, and
## the System reset returning to Expanded. The header caret and the chord
## write the same field.
func test_the_sidebar_mode_row_offers_the_two_positions_and_resets():
	var group := _panel.find_child("SidebarModeOpt", true, false) as Control
	assert_not_null(group, "the System section must offer the sidebar mode")
	if group == null:
		return
	assert_eq(group.get_child_count(), SettingsManager.SIDEBAR_MODE_LABELS.size(),
		"the two positions are on screen, not behind a dropdown")
	for i in group.get_child_count():
		assert_eq((group.get_child(i) as Button).text, SettingsManager.SIDEBAR_MODE_LABELS[i])
	assert_eq(UiWidgets.radio_index(group), SettingsManager.SIDEBAR_EXPANDED)
	UiWidgets.radio_step(group, SettingsManager.SIDEBAR_ICONS - UiWidgets.radio_index(group))
	assert_eq(SettingsManager.cfg_sidebar_mode, SettingsManager.SIDEBAR_ICONS,
		"the picker writes the setting")
	SettingsManager.cfg_sidebar_mode = SettingsManager.SIDEBAR_ICONS
	_panel._sync_sidebar_mode_row()
	assert_eq(UiWidgets.radio_index(group), SettingsManager.SIDEBAR_ICONS,
		"the row reads the stored mode back (the chord can move it)")
	var reset := _tab_reset_button("System")
	assert_not_null(reset)
	if reset != null:
		reset.pressed.emit()
	assert_eq(SettingsManager.cfg_sidebar_mode, SettingsManager.SIDEBAR_EXPANDED,
		"the System reset returns the sidebar to Expanded")
	assert_eq(UiWidgets.radio_index(group), SettingsManager.SIDEBAR_EXPANDED)

## The System tab's second width picker: the same two positions, the row folds
## the rail live, the rail's caret writes back into the row, and the System
## reset restores the text column.
func test_the_settings_rail_row_folds_the_rail_and_the_caret_syncs_it():
	var group := _panel.find_child("SettingsRailModeOpt", true, false) as Control
	assert_not_null(group, "the System section must offer the pop-up width")
	if group == null:
		return
	assert_eq(group.get_child_count(), SettingsManager.SIDEBAR_MODE_LABELS.size(),
		"the pop-up row spells the sidebar's two positions")
	UiWidgets.radio_step(group, 1)
	assert_eq(SettingsManager.cfg_settings_rail, SettingsManager.SETTINGS_RAIL_ICONS,
		"the pick writes the chrome setting")
	await wait_seconds(0.2)
	assert_almost_eq(_panel._rail_scroll.custom_minimum_size.x,
		SettingsPanel.RAIL_ICONS_WIDTH, 0.5, "the rail folds live")
	_panel._toggle_rail_mode()
	assert_eq(UiWidgets.radio_index(group), SettingsManager.SETTINGS_RAIL_TEXT,
		"the caret writes back into the row")
	var reset := _tab_reset_button("System")
	assert_not_null(reset)
	if reset != null:
		reset.pressed.emit()
	assert_eq(SettingsManager.cfg_settings_rail, SettingsManager.SETTINGS_RAIL_TEXT,
		"the System reset restores the text rail")
	assert_eq(UiWidgets.radio_index(group), SettingsManager.SETTINGS_RAIL_TEXT)

## Every System field owns a band at the design card: the window mode, the
## sidebar width and the pop-up width never share a row (the frame cap moved to
## Performance, GUI-189).
func test_the_system_fields_own_their_rows():
	_pin_window(Vector2i(1920, 1080))
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()
	_panel.theme = UiTheme.build()
	_panel.open()
	await wait_frames(2)
	_panel.show_section("System")
	await wait_frames(3)
	var content := _panel.section_content("System") as SettingBands
	assert_not_null(content, "System is a SettingBands section")
	if content == null:
		return
	var bands: Array = content.bands()
	assert_eq(bands.size(), 3, "the three fields sit in three bands")
	for band in bands:
		var band_ctl := band as Control
		assert_eq(band_ctl.get_child_count(), 1,
			"no two System fields share a band at the design card")

## The v0.8.7 backdrop row: an immediate setting, like the Effects pickers -
## the selection writes the store and the broadcast repaints every pane.
func test_the_backdrop_picker_writes_the_setting():
	var group := _panel.find_child("BackdropOpt", true, false) as Control
	assert_not_null(group, "the Appearance tab must offer the terminal backdrop")
	assert_eq(group.get_child_count(), SettingsManager.BACKDROP_LABELS.size(),
		"Flat and Gradient, no third value")
	UiWidgets.radio_step(group, SettingsManager.BACKDROP_GRADIENT - UiWidgets.radio_index(group))
	assert_eq(SettingsManager.cfg_backdrop, SettingsManager.BACKDROP_GRADIENT,
		"the picker writes the setting")
	_panel._sync_backdrop_row()
	assert_eq(UiWidgets.radio_index(group), SettingsManager.BACKDROP_GRADIENT,
		"the picker reads the stored value back")

## GUI-196: each preset writes five settings in one save, and every visible row
## reads the result back. The preset is an action, so no row keeps a selection.
func test_each_atmosphere_preset_writes_its_five_settings():
	assert_eq(int(SettingsPanel.ATMOSPHERE_PRESETS[0]["backdrop"]),
		SettingsManager.BACKDROP_FLAT, "the table's 0 is Flat")
	assert_eq(int(SettingsPanel.ATMOSPHERE_PRESETS[1]["backdrop"]),
		SettingsManager.BACKDROP_GRADIENT, "the table's 1 is Gradient")
	for preset in SettingsPanel.ATMOSPHERE_PRESETS:
		var name := "Atmosphere%sBtn" % str(preset["id"]).capitalize()
		var btn := _panel.find_child(name, true, false) as Button
		assert_not_null(btn, "%s exists" % name)
		if btn == null:
			continue
		var writes := MockAutoloads.write_count(SettingsManager.SETTINGS_FILE)
		btn.pressed.emit()
		assert_eq(MockAutoloads.write_count(SettingsManager.SETTINGS_FILE), writes + 1,
			"%s saves once" % name)
		assert_eq(SettingsManager.cfg_backdrop, int(preset["backdrop"]))
		assert_eq(SettingsManager.cfg_effect, str(preset["effect"]))
		assert_eq(SettingsManager.cfg_effect_intensity, int(preset["intensity"]))
		assert_eq(SettingsManager.cfg_motion, int(preset["motion"]))
		assert_eq(SettingsManager.cfg_wiki_graph_theme, str(preset["graph_theme"]))
		assert_eq(UiWidgets.radio_index(_panel.find_child("BackdropOpt", true, false)),
			int(preset["backdrop"]), "the backdrop row follows the preset")
		assert_eq(UiWidgets.radio_index(_panel.find_child("EffectOpt", true, false)),
			UiEffects.AMBIENT_IDS.find(str(preset["effect"])),
			"the effect row follows the preset")
		var master := _panel.find_child("EffectMaster", true, false) as CheckButton
		assert_eq(master.button_pressed, int(preset["intensity"]) != UiEffects.OFF,
			"the Effects master follows the preset")
		assert_eq(UiWidgets.radio_index(_panel.find_child("MotionLevelOpt", true, false)),
			maxi(int(preset["motion"]) - 1, 0), "the Motion level follows the preset")
		assert_eq(UiWidgets.radio_index(_panel.find_child("WikiGraphThemeOpt", true, false)),
			GraphTheme.IDS.find(str(preset["graph_theme"])),
			"the link-map theme follows the preset")


func test_the_atmosphere_row_is_one_line_at_the_design_card():
	_pin_window(Vector2i(1920, 1080))
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()
	_panel.theme = UiTheme.build()
	_panel.open()
	_panel.show_section("appearance")
	await wait_frames(2)
	var first_y := -1.0
	for preset in SettingsPanel.ATMOSPHERE_PRESETS:
		var btn := _panel.find_child(
			"Atmosphere%sBtn" % str(preset["id"]).capitalize(), true, false) as Control
		assert_not_null(btn)
		if btn == null:
			continue
		if first_y < 0.0:
			first_y = btn.get_global_rect().position.y
		assert_almost_eq(btn.get_global_rect().position.y, first_y, 0.5,
			"all three presets share one line at the design card")


func test_the_link_map_theme_row_writes_the_app_default():
	var group := _panel.find_child("WikiGraphThemeOpt", true, false) as Control
	assert_not_null(group, "the Appearance tab offers the app link-map theme")
	if group == null:
		return
	assert_eq(UiWidgets.radio_index(group), 0, "Default is the app default")
	UiWidgets.radio_step(group, 1)
	assert_eq(SettingsManager.cfg_wiki_graph_theme, "planetary",
		"the row writes the app default")
	_panel._sync_wiki_theme_row()
	assert_eq(UiWidgets.radio_index(group), GraphTheme.IDS.find("planetary"),
		"the row reads the stored value back")


## The effect scope: a closed vocabulary, an immediate save, the panes-excluded
## hint only at Sidebar only, and the Appearance reset returns it to panes.
func test_the_scope_picker_offers_the_closed_vocabulary():
	var opt := _panel.find_child("ScopeOpt", true, false) as Control
	assert_not_null(opt, "the Effects section must offer a scope")
	if opt == null:
		return
	assert_eq(opt.get_child_count(), UiEffects.SCOPE_LABELS.size())
	for i in opt.get_child_count():
		assert_eq((opt.get_child(i) as Button).text, UiEffects.SCOPE_LABELS[i])
	assert_eq(UiWidgets.radio_index(opt), UiEffects.SCOPE_PANES, "panes is the default")
	var hint := _panel.find_child("ScopePanesHint", true, false) as Label
	assert_not_null(hint, "the panes-excluded sentence has a place")
	if hint == null:
		return
	assert_false(hint.visible, "panes-only needs no exclusion sentence")
	UiWidgets.radio_step(opt, UiEffects.SCOPE_SIDEBAR - UiWidgets.radio_index(opt))
	assert_eq(SettingsManager.cfg_effect_scope, UiEffects.SCOPE_SIDEBAR,
		"the radios write the setting")
	assert_true(hint.visible, "sidebar-only says panes draw no effect")
	var reset := _tab_reset_button("Appearance")
	assert_not_null(reset, "the Appearance reset exists")
	if reset != null:
		reset.pressed.emit()
	assert_eq(SettingsManager.cfg_effect_scope, UiEffects.SCOPE_PANES,
		"the Appearance reset returns the scope to panes")
	assert_false(hint.visible)

## The Play buttons in the sections are the preview's entry points: the create
## picker's button plays the transition, the effect row's button replays the
## effect, and both update the caption the card shows.
func test_the_play_buttons_drive_the_preview():
	_pin_window(Vector2i(1920, 1080))
	SettingsManager.cfg_ui_scale = 100
	SettingsManager.apply_ui_scale()
	_panel.theme = UiTheme.build()
	_panel.open()
	_panel.show_section("appearance")
	await wait_frames(2)
	assert_true(_panel._preview.visible, "the design width shows the preview")
	var create_play := _panel.find_child("CreatePlayBtn", true, false) as Button
	assert_not_null(create_play, "each transition row carries a Play button")
	if create_play != null:
		assert_false(create_play.disabled)
		create_play.pressed.emit()
		assert_string_contains(_panel._preview.caption_text(), "Create")
	SettingsManager.cfg_effect = "grain"
	SettingsManager.cfg_effect_intensity = UiEffects.FULL
	var effect_play := _panel.find_child("EffectPlayBtn", true, false) as Button
	assert_not_null(effect_play, "the effect row carries a Play button")
	if effect_play != null:
		effect_play.pressed.emit()
		assert_string_contains(_panel._preview.caption_text(), "Film grain")

func test_the_performance_section_offers_the_graph_sample():
	# GUI-193: the quality rows earn a live picture without a vault.
	assert_true(SettingsPanel.PREVIEW_SECTIONS.has("appearance"),
		"Appearance keeps its transition and effect sample")
	assert_true(SettingsPanel.PREVIEW_SECTIONS.has("performance"),
		"the Performance section joins the preview vocabulary")
	_panel.show_section("Performance")
	await get_tree().process_frame
	assert_not_null(_panel._preview, "the card carries one preview column")
	assert_not_null(_panel._preview._graph,
		"opening Performance hands the slot to the scratch map")
