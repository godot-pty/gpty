extends GutTest
# Integration tests: Sidebar popup menu and pane type listing.

var _scene: Control
var _sidebar: Sidebar
var _saved_open: Callable
var _saved_copy: Callable

func before_each():
	MockAutoloads.setup()
	SettingsManager.cfg_sidebar_mode = SettingsManager.SIDEBAR_EXPANDED
	# The link seams are process-global statics: this suite replaces them, so
	# it puts back what it found.
	_saved_open = ExternalLink.open_external
	_saved_copy = ExternalLink.copy_text
	_scene = TestScene.create()
	# The chrome's one Theme, as the workspace applies it: the sidebar's accent
	# rows name a theme role now, so the colour only resolves under it.
	_scene.theme = UiTheme.build()
	add_child(_scene)

	# Build a minimal Sidebar (requires a bg ColorRect for parent)
	var bg = ColorRect.new()
	bg.name = "SidebarBg"
	bg.color = Color(0.12, 0.12, 0.15)
	bg.offset_right = 180
	_scene.add_child(bg)

	_sidebar = Sidebar.new()
	_sidebar.name = "Sidebar"
	bg.add_child(_sidebar)
	_sidebar.offset_right = 180
	_sidebar.build(bg)

func after_each():
	ExternalLink.open_external = _saved_open
	ExternalLink.copy_text = _saved_copy
	MockAutoloads.teardown()
	if _scene:
		for c in _scene.get_children():
			_scene.remove_child(c)
			c.free()
		remove_child(_scene)
		_scene.free()

func test_a_row_label_never_claims_more_width_than_the_panel():
	# The sidebar is a fixed 180 px panel (16 px of margins) whose right edge is
	# covered by the workspace grid, so a row that sizes itself to its text is
	# not wrapped or scrolled — it is cut, and it also drags the centring of the
	# rows above it out of view. Measured before the fix: the catalog hint
	# claimed 220 px and a 52-character profile name 415 px, and the profile row
	# then read "Agent Workspac" (it had fit in the previous release).
	# `clip_text` is the mechanism — it drops the text from the button's minimum
	# width (220 -> 8 px) so the row stays inside the panel and the overrun
	# ellipsizes instead of being sliced.
	# The hint row is always built, so an empty list is enough to measure it.
	_sidebar.update_profile_list([], "")
	var hint = _sidebar.find_child("CatalogHintBtn", true, false)
	assert_not_null(hint, "the catalog hint row must exist")
	assert_lte((hint as Button).get_combined_minimum_size().x, 164.0,
		"the hint row must not claim more width than the panel offers")
	# By identity, not by index: `update_profile_list` frees the previous rows
	# with `queue_free()`, so within one frame the list still holds the row the
	# first call built and index 0 is not the profile row at all.
	var long_name := "a user profile name long enough to stretch the panel"
	var profiles: Array[Dictionary] = [{"name": long_name}]
	_sidebar.update_profile_list(profiles, "")
	var btn: Button = null
	for row in _sidebar._profile_list.get_children():
		var candidate := row.get_child(0) as Button
		if candidate != null and candidate.text == long_name:
			btn = candidate
			break
	assert_not_null(btn, "the profile row must have a label button")
	assert_lte(btn.get_combined_minimum_size().x, 164.0,
		"a user-authored name must ellipsize, not stretch the row")

## The footer buttons are a `Button` holding an icon Label and a text Label;
## find one by its text.
func _icon_text_button(label: String) -> Button:
	for b in _sidebar.find_children("*", "Button", true, false):
		var row = b.get_node_or_null("IconTextRow")
		if row == null:
			continue
		for l in row.get_children():
			if l is Label and l.text == label:
				return b
	return null

func test_sidebar_text_buttons_center_their_content():
	for label in ["Search", "Settings", "Feedback"]:
		var btn := _icon_text_button(label)
		assert_not_null(btn, "%s must exist" % label)
		if btn == null:
			continue
		var row := btn.get_node_or_null("IconTextRow") as HBoxContainer
		assert_not_null(row, "%s must hold its icon+text row" % label)
		if row == null:
			continue
		assert_eq(row.alignment, BoxContainer.ALIGNMENT_CENTER,
			"%s centres its glyph and text as one group" % label)
		assert_eq(row.offset_left, UiTokens.SPACE_MD,
			"%s sits its centred group off the button's edge" % label)
		assert_eq(row.offset_right, -UiTokens.SPACE_MD,
			"%s insets the group symmetrically" % label)
		assert_eq(btn.custom_minimum_size.y, 28.0,
			"%s keeps the action row's measured height" % label)

	_sidebar.update_workspace_list(["Workspace 1"], 0)
	var ws_row = _sidebar._workspace_list.get_child(0)
	var ws_btn: Button = ws_row.get_child(0)
	assert_eq(ws_btn.alignment, HORIZONTAL_ALIGNMENT_CENTER,
		"section row labels keep the same centred alignment")

func test_build_offers_one_add_button_per_pane_type():
	var row = _sidebar.find_child("PaneTypeRow", true, false)
	assert_not_null(row, "the Add Pane row must exist after build")
	assert_eq(row.get_child_count(), PaneTypes.ALL.size(),
		"one button per registered pane type")
	assert_lte(row.get_combined_minimum_size().x, 164.0,
		"the pane buttons must fit the sidebar's content width (eight in one row clipped the last icon)")
	for i in PaneTypes.ALL.size():
		var info: Dictionary = PaneTypes.ALL[PaneTypes.ALL.keys()[i]]
		assert_string_contains((row.get_child(i) as Button).tooltip_text, info["name"],
			"button %d must be labelled for its pane type" % i)
	_sidebar.update_pane_list([])
	assert_eq(_sidebar._pane_list.get_child_count(), 0, "no panes, no rows")

## These press the real buttons. They used to call `signal.emit()` themselves
## and assert it was emitted, which proves Godot emits signals and nothing
## about whether a button is wired to one.
func test_each_add_pane_button_requests_its_own_pane_type():
	var row = _sidebar.find_child("PaneTypeRow", true, false)
	var keys := PaneTypes.ALL.keys()
	watch_signals(_sidebar)
	for i in keys.size():
		(row.get_child(i) as Button).pressed.emit()
		assert_eq(get_signal_emit_count(_sidebar, "request_new_pane"), i + 1,
			"pressing button %d emits exactly one request" % i)
		assert_eq(get_signal_parameters(_sidebar, "request_new_pane"), [keys[i]],
			"button %d asks for %s, not a neighbour's type" % [i, keys[i]])

func test_the_settings_button_requests_settings_and_nothing_else():
	var btn := _icon_text_button("Settings")
	assert_not_null(btn, "the Settings button must exist")
	watch_signals(_sidebar)
	btn.pressed.emit()
	assert_signal_emit_count(_sidebar, "request_settings", 1)
	assert_signal_not_emitted(_sidebar, "request_reset")

func test_the_panes_title_row_close_asks_first():
	var body = autofree(PaneBody.new())
	body.pane_label = "T1"
	_sidebar.update_pane_list([body])
	var close_all := _sidebar.find_child("PanesCloseAllBtn", true, false) as Button
	assert_not_null(close_all, "the panes title row carries a close-all button")
	# The bulk close uses the discard glyph, not the old counter-clockwise
	# arrow that looked like a refresh.
	assert_eq(Icons.glyph(close_all), Icons.DELETE)
	watch_signals(_sidebar)
	close_all.pressed.emit()
	assert_signal_not_emitted(_sidebar, "request_reset",
		"the trash only opens the inline question")
	var confirm := _sidebar.find_child("PanesCloseAllConfirm", true, false) as HBoxContainer
	assert_not_null(confirm)
	assert_true(confirm.visible, "the check/cross replaces the row's actions")
	assert_false(close_all.visible, "the trash hides while the question is open")
	(confirm.get_child(1) as Button).pressed.emit()
	assert_signal_not_emitted(_sidebar, "request_reset", "the cross cancels")
	close_all.pressed.emit()
	(confirm.get_child(0) as Button).pressed.emit()
	assert_signal_emit_count(_sidebar, "request_reset", 1)
	assert_true(close_all.visible, "the question reverted to the row's actions")

func test_a_pane_rows_buttons_each_act_on_that_pane():
	var body = autofree(PaneBody.new())
	body.pane_label = "T1"
	_sidebar.update_pane_list([body])
	var row = _sidebar._pane_list.get_child(0)
	assert_eq(row.get_child_count(), 5,
		"label + three actions + the check/cross pair")
	var actions := ["request_focus", "request_pane_settings", "request_pane_menu"]
	watch_signals(_sidebar)
	for i in actions.size():
		(row.get_child(i) as Button).pressed.emit()
		assert_eq(get_signal_emit_count(_sidebar, actions[i]), 1,
			"button %d must emit %s" % [i, actions[i]])
		var params: Array = get_signal_parameters(_sidebar, actions[i])
		assert_gt(params.size(), 0, "the action carries its pane")
		if params.is_empty():
			return
		assert_eq(params[0], body,
			"%s must carry this row's pane" % actions[i])
		var total := 0
		for a in actions:
			total += get_signal_emit_count(_sidebar, a)
		assert_eq(total, i + 1, "button %d must not also fire another action" % i)

	var close_btn := row.get_child(3) as Button
	assert_eq(Icons.glyph(close_btn), Icons.DELETE,
		"the row's close is the discard glyph")
	close_btn.pressed.emit()
	assert_signal_not_emitted(_sidebar, "request_close",
		"the row's close asks in place first")
	await get_tree().process_frame
	row = _sidebar._pane_list.get_child(0)
	var confirm := row.get_child(4) as HBoxContainer
	assert_true(confirm.visible, "the check/cross is in the row")
	(confirm.get_child(0) as Button).pressed.emit()
	assert_signal_emitted_with_parameters(_sidebar, "request_close", [body])


func test_update_pane_list_shows_label():
	var mock_body = PaneBody.new()
	mock_body.pane_label = "T1"
	_sidebar.update_pane_list([mock_body])

	var pane_list = _sidebar._pane_list
	assert_not_null(pane_list, "_pane_list should exist after build")
	assert_gt(pane_list.get_child_count(), 0, "update_pane_list should add rows")

	# First row's first button should show the pane label
	var row = pane_list.get_child(0)
	var focus_btn = row.get_child(0)
	assert_true(focus_btn is Button, "first child should be focus Button")
	assert_eq(focus_btn.text, "T1", "focus button should show pane label")

func test_workspace_row_double_click_renames():
	_sidebar.update_workspace_list(["Workspace 1", "Workspace 2"], 0)
	var row = _sidebar._workspace_list.get_child(0)
	var btn: Button = row.get_child(0)

	var ev = InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = true
	ev.double_click = true
	_sidebar._on_workspace_row_input(0, btn, ev)

	# The label button swaps for an inline LineEdit.
	var found_edit := false
	for c in row.get_children():
		if c is LineEdit:
			found_edit = true
			break
	assert_true(found_edit, "double-click must open an inline rename editor")
	assert_true(not btn.visible, "the label button must hide during rename")

	# Submitting emits request_workspace_rename with the index and new name.
	watch_signals(_sidebar)
	var le: LineEdit = null
	for c in row.get_children():
		if c is LineEdit:
			le = c
			break
	le.text = "Renamed"
	le.text_submitted.emit("Renamed")
	assert_signal_emitted_with_parameters(_sidebar, "request_workspace_rename", [0, "Renamed"])

	# A subsequent blur (focus_exited fires again after the list rebuild
	# frees the editor) must NOT corrupt the rebuilt rows — regression for
	# the "rows disappear after Enter" bug.
	le.focus_exited.emit()
	await get_tree().process_frame
	assert_eq(_sidebar._workspace_list.get_child_count(), 2,
		"workspace rows must survive the post-commit blur")

func test_an_unchanged_or_cancelled_workspace_rename_restores_the_row():
	_sidebar.update_workspace_list(["Workspace 1"], 0)
	var row = _sidebar._workspace_list.get_child(0)
	var btn: Button = row.get_child(0)
	var ev = InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = true
	ev.double_click = true
	_sidebar._on_workspace_row_input(0, btn, ev)
	var le := row.get_node_or_null("InlineRename") as LineEdit
	assert_not_null(le, "double-click opens the inline editor")
	assert_false(btn.visible, "the label hides during rename")
	if le == null:
		return

	# The More menu's Rename is the second entry route; it must focus the open
	# editor, not stack a second one in the row.
	_sidebar.begin_workspace_rename(0)
	var editors := 0
	for c in row.get_children():
		if c is LineEdit:
			editors += 1
	assert_eq(editors, 1, "the menu and double-click share one editor")
	assert_true(row.get_node_or_null("InlineRename") == le,
		"starting again focuses the editor already open")

	# Enter with the same name is a workspace no-op: no list rebuild happens,
	# so the sidebar must restore the row itself.
	le.text_submitted.emit("Workspace 1")
	await get_tree().process_frame
	assert_true(btn.visible, "an unchanged name brings the label back")
	assert_null(row.get_node_or_null("InlineRename"),
		"and removes the editor instead of leaving it editable")

	# Escape is the other no-change commit path.
	_sidebar._on_workspace_row_input(0, btn, ev)
	le = row.get_node_or_null("InlineRename") as LineEdit
	assert_not_null(le, "the second edit opens a fresh editor")
	if le == null:
		return
	var key := InputEventKey.new()
	key.pressed = true
	key.keycode = KEY_ESCAPE
	le.gui_input.emit(key)
	await get_tree().process_frame
	assert_true(btn.visible, "Escape restores the label too")
	assert_null(row.get_node_or_null("InlineRename"),
		"and removes the editor")

func test_a_workspace_row_opens_the_menu():
	_sidebar.update_workspace_list(["Repo"], 0, ["/tmp/repo"])
	var row = _sidebar._workspace_list.get_child(0)
	var more_btn: Button = row.get_node_or_null("WorkspaceMoreBtn")
	assert_not_null(more_btn, "each workspace row carries a More button")
	assert_eq(Icons.glyph(more_btn), Icons.MORE)
	var close_btn: Button = row.get_node_or_null("WorkspaceCloseBtn")
	assert_not_null(close_btn, "the close is always present, even for one workspace")
	assert_eq(Icons.glyph(close_btn), Icons.DELETE,
		"the workspace's close is the discard glyph")
	watch_signals(_sidebar)
	more_btn.pressed.emit()
	assert_signal_emitted_with_parameters(_sidebar, "request_workspace_menu", [0, more_btn])
	assert_signal_not_emitted(_sidebar, "request_workspace_close")

func test_a_workspace_rows_close_asks_first():
	_sidebar.update_workspace_list(["Repo"], 0, ["/tmp/repo"])
	var row = _sidebar._workspace_list.get_child(0)
	var close_btn: Button = row.get_node_or_null("WorkspaceCloseBtn")
	watch_signals(_sidebar)
	close_btn.pressed.emit()
	assert_signal_not_emitted(_sidebar, "request_workspace_close",
		"the trash only opens the inline question")
	await get_tree().process_frame
	row = _sidebar._workspace_list.get_child(0)
	var confirm := row.get_child(3) as HBoxContainer
	assert_true(confirm.visible)
	(confirm.get_child(1) as Button).pressed.emit()
	assert_signal_not_emitted(_sidebar, "request_workspace_close", "the cross cancels")
	await get_tree().process_frame
	row = _sidebar._workspace_list.get_child(0)
	(row.get_node("WorkspaceCloseBtn") as Button).pressed.emit()
	await get_tree().process_frame
	row = _sidebar._workspace_list.get_child(0)
	confirm = row.get_child(3) as HBoxContainer
	(confirm.get_child(0) as Button).pressed.emit()
	assert_signal_emitted_with_parameters(_sidebar, "request_workspace_close", [0])

func test_profile_row_double_click_renames():
	var profiles: Array[Dictionary] = [
		{"name": "Mine", "description": "", "_user_index": 0},
	]
	_sidebar.update_profile_list(profiles, "")
	var row = _sidebar._profile_list.get_child(0)
	var btn: Button = row.get_child(0)

	var ev = InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = true
	ev.double_click = true
	btn.gui_input.emit(ev)

	var le: LineEdit = null
	for c in row.get_children():
		if c is LineEdit:
			le = c
			break
	assert_not_null(le, "double-click must open an inline rename editor on user profiles")

	watch_signals(_sidebar)
	le.text = "NewName"
	le.text_submitted.emit("NewName")
	assert_signal_emitted_with_parameters(_sidebar, "request_profile_rename", [0, "NewName"])

func test_update_pane_list_replaces_previous():
	var body1 = autofree(PaneBody.new()); body1.pane_label = "T1"
	var body2 = autofree(PaneBody.new()); body2.pane_label = "C1"

	_sidebar.update_pane_list([body1, body2])
	var pane_list = _sidebar._pane_list
	assert_eq(pane_list.get_child_count(), 2, "one row per pane")

	# The old rows are `queue_free()`d, so they are still children until the
	# frame ends: the replacement has to be judged after it, or "the old rows
	# were never cleared" and "they were" read the same.
	_sidebar.update_pane_list([body1])
	await get_tree().process_frame
	assert_eq(pane_list.get_child_count(), 1, "the previous rows are gone")
	var labels := []
	for row in pane_list.get_children():
		labels.append((row.get_child(0) as Button).text)
	assert_eq(labels, ["T1"], "only the replacement's pane is listed — no stale 'C1'")

func test_update_pane_list_accents_active_body():
	var b1 = PaneBody.new(); b1.pane_label = "T1"
	var b2 = PaneBody.new(); b2.pane_label = "T2"
	_sidebar.update_pane_list([b1, b2], b2)

	var rows = _sidebar._pane_list.get_children()
	var btn1: Button = rows[0].get_child(0)
	var btn2: Button = rows[1].get_child(0)
	assert_false(btn1.button_pressed, "inactive pane row must not be pressed")
	assert_true(btn2.button_pressed, "active pane row must be pressed")
	assert_eq(btn2.theme_type_variation, UiTheme.ACCENT_BUTTON,
		"active pane row names the accent role")
	assert_eq(btn2.get_theme_color("font_color"), UiPalette.active().ACCENT,
		"active pane row renders the accent")
	assert_eq(btn2.get_theme_color("font_pressed_color"), UiPalette.active().ACCENT,
		"pressed active row must keep the accent (font_pressed_color falls back to theme otherwise)")
	assert_eq(btn1.theme_type_variation, &"", "inactive pane row does not name the accent role")

func test_set_active_pane_moves_accent_without_rebuild():
	var b1 = PaneBody.new(); b1.pane_label = "T1"
	var b2 = PaneBody.new(); b2.pane_label = "T2"
	_sidebar.update_pane_list([b1, b2], b1)
	var rows = _sidebar._pane_list.get_children()

	_sidebar.set_active_pane(b2)
	assert_false((rows[0].get_child(0) as Button).button_pressed)
	assert_true((rows[1].get_child(0) as Button).button_pressed)
	# Same row instances — the accent moved, the list was not rebuilt.
	assert_eq(rows, _sidebar._pane_list.get_children())

func test_update_profile_list_accents_active_profile():
	var profiles: Array[Dictionary] = [
		{"name": "A", "description": "", "_user_index": 0},
		{"name": "B", "description": "", "_user_index": 1},
	]
	_sidebar.update_profile_list(profiles, "B")

	var rows = _sidebar._profile_list.get_children()
	assert_false((rows[0].get_child(0) as Button).button_pressed, "unactivated profile must not be pressed")
	assert_true((rows[1].get_child(0) as Button).button_pressed, "active profile row must be pressed")
	var active: Button = rows[1].get_child(0)
	assert_eq(active.theme_type_variation, UiTheme.ACCENT_BUTTON,
		"active profile row names the accent role")
	assert_eq(active.get_theme_color("font_color"), UiPalette.active().ACCENT,
		"active profile row renders the accent")
	assert_eq(active.get_theme_color("font_pressed_color"), UiPalette.active().ACCENT,
		"pressed active profile row must keep the accent")

## The row names both destinations, and they stay separate signals: the label
## applies the profile in place, the trailing arrow opens it in a workspace of
## its own. One click must never emit both - the in-place path can replace live
## panes, so it stays a deliberate choice rather than a side effect.
func test_profile_row_offers_both_destinations_as_separate_actions():
	var profiles: Array[Dictionary] = [
		{"name": "Agent Workspace", "_user_index": 0},
		{"name": "Mine", "_user_index": 1},
	]
	_sidebar.update_profile_list(profiles, "")
	watch_signals(_sidebar)

	for i in 2:
		var action := _sidebar._profile_list.get_child(i).get_child(1) as Button
		assert_eq(action.name, "ProfileNewWorkspaceBtn",
			"profile row %d must offer open-in-new-workspace" % i)
		assert_string_contains(action.tooltip_text, "new workspace",
			"the glyph must say what it does without a modifier key")

	var row := _sidebar._profile_list.get_child(0)
	var name_btn := row.get_child(0) as Button
	var new_btn := row.get_child(1) as Button

	name_btn.pressed.emit()
	assert_signal_emitted_with_parameters(_sidebar, "request_profile", ["Agent Workspace"])
	assert_signal_not_emitted(_sidebar, "request_profile_in_new_workspace",
		"activating in place must not also open a workspace")

	new_btn.pressed.emit()
	assert_signal_emitted_with_parameters(_sidebar, "request_profile_in_new_workspace",
		["Agent Workspace"])
	assert_signal_emit_count(_sidebar, "request_profile", 1,
		"opening in a new workspace must not also replace the current layout")

# ── Installed-plugin profiles in the section ───────────────────────────

func _plugin_profile(name := "OMP") -> Dictionary:
	return {
		"name": name, "plugin": true,
		"plugin_id": "godot-pty/gpty-omp", "revision": "a1b2c3d4e5f6",
		"tiles": [{"col": 0, "row": 0, "cspan": 60, "rspan": 60}],
	}

func test_plugin_profile_row_shows_provenance_and_uninstall():
	var profiles: Array[Dictionary] = [_plugin_profile()]
	_sidebar.update_profile_list(profiles, "")

	assert_eq(_sidebar._profile_list.get_child_count(), 2,
		"the plugin row plus the catalog hint")
	var row = _sidebar._profile_list.get_child(0)
	var btn := row.get_child(0) as Button
	assert_eq(btn.text, "OMP")
	assert_eq(row.get_child_count(), 4,
		"label + new-workspace + uninstall + the hidden confirm")
	assert_eq((row.get_child(1) as Button).name, "ProfileNewWorkspaceBtn",
		"a plugin profile must still open in a new workspace")
	var trash := row.get_node_or_null("ProfileUninstallBtn") as Button
	assert_not_null(trash, "a plugin profile carries its plugin's trash")
	assert_eq(Icons.glyph(trash), Icons.DELETE)
	assert_string_contains(trash.tooltip_text, "godot-pty/gpty-omp")
	assert_eq((_sidebar._profile_list.get_child(1).get_child(0) as Button).name,
		"CatalogHintBtn", "the catalog hint must stay the last row")
	assert_string_contains(btn.tooltip_text, "Installed from godot-pty/gpty-omp@a1b2c3d4e5f6",
		"the tooltip must name where the profile came from")
	assert_string_contains(btn.tooltip_text, "plugin profiles follow the plugin",
		"the tooltip must say why the row cannot be edited")

func test_plugin_profile_trash_asks_before_uninstalling():
	_sidebar.update_profile_list([_plugin_profile()], "")
	watch_signals(_sidebar)
	var row = _sidebar._profile_list.get_child(0)
	var trash := row.get_node_or_null("ProfileUninstallBtn") as Button
	assert_not_null(trash)
	trash.pressed.emit()
	assert_signal_not_emitted(_sidebar, "request_profile_uninstall",
		"the trash opens the inline question first")

	await get_tree().process_frame
	row = _sidebar._profile_list.get_child(0)
	var confirm := row.get_node_or_null("CloseConfirm") as HBoxContainer
	assert_not_null(confirm)
	assert_true(confirm.visible, "the check/cross replaces the row's actions")
	assert_false((row.get_node("ProfileUninstallBtn") as Button).visible)
	(confirm.get_child(1) as Button).pressed.emit()
	assert_signal_not_emitted(_sidebar, "request_profile_uninstall", "the cross cancels")

	await get_tree().process_frame
	row = _sidebar._profile_list.get_child(0)
	trash = row.get_node_or_null("ProfileUninstallBtn") as Button
	trash.pressed.emit()
	await get_tree().process_frame
	row = _sidebar._profile_list.get_child(0)
	confirm = row.get_node_or_null("CloseConfirm") as HBoxContainer
	(confirm.get_child(0) as Button).pressed.emit()
	assert_signal_emitted_with_parameters(_sidebar, "request_profile_uninstall",
		["godot-pty/gpty-omp"])

func test_plugin_profile_without_an_id_has_no_uninstall():
	var profile := _plugin_profile()
	profile["plugin_id"] = ""
	_sidebar.update_profile_list([profile], "")
	var row = _sidebar._profile_list.get_child(0)
	assert_null(row.get_node_or_null("ProfileUninstallBtn"),
		"a malformed plugin row has no id to uninstall")
	assert_null(row.get_node_or_null("CloseConfirm"))

func test_a_user_row_has_delete_but_no_uninstall():
	_sidebar.update_profile_list([{"name": "Mine", "_user_index": 0}], "")
	var row = _sidebar._profile_list.get_child(0)
	assert_null(row.get_node_or_null("ProfileUninstallBtn"))
	assert_eq(row.get_child_count(), 3, "label + new-workspace + user delete")
	assert_eq(Icons.glyph(row.get_child(2) as Button), Icons.DELETE)

func test_plugin_profile_row_does_not_offer_rename():
	var profiles: Array[Dictionary] = [_plugin_profile()]
	_sidebar.update_profile_list(profiles, "")
	var row = _sidebar._profile_list.get_child(0)
	var btn := row.get_child(0) as Button

	var ev = InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = true
	ev.double_click = true
	btn.gui_input.emit(ev)

	for c in row.get_children():
		assert_false(c is LineEdit, "a plugin profile must not open a rename editor")

func test_catalog_hint_row_is_last_with_and_without_plugin_profiles():
	var profiles: Array[Dictionary] = [
		{"name": "Agent Workspace", "_user_index": 0},
		{"name": "Mine", "description": "", "_user_index": 1},
	]
	_sidebar.update_profile_list(profiles, "")

	assert_eq(_sidebar._profile_list.get_child_count(), 3, "two profiles plus the catalog hint")
	var hint := _sidebar._profile_list.get_child(2).get_child(0) as Button
	# Against the constant, not a literal: this test is about the hint being a
	# row of its own, and pinning the wording made a one-word copy change fail
	# a placement test.
	assert_eq(hint.text, Sidebar.CATALOG_HINT_TEXT)
	assert_eq(_sidebar._profile_list.get_child(2).get_child_count(), 1,
		"the hint is a row of its own, with no delete button")
	# The height cap must still see the hint as a row: the measured section
	# height covers all three rows, so nothing is clipped at the row limit.
	var expected := float(_sidebar._profile_list.get_theme_constant("separation")) * 2.0
	for i in _sidebar._profile_list.get_child_count():
		expected += _sidebar._profile_list.get_child(i).get_combined_minimum_size().y
	var sc = _sidebar._profile_list.get_parent() as ScrollContainer
	assert_almost_eq(float(sc.custom_minimum_size.y), expected, 1.0,
		"the section height must cover every rendered row, the hint included")

	# With an installed plugin profile the hint must NOT disappear (the
	# reported bug): the plugin row comes first and the catalog row stays last.
	_sidebar.update_profile_list([_plugin_profile()], "")
	await get_tree().process_frame  # the previous rows are queue_free()d
	assert_eq(_sidebar._profile_list.get_child_count(), 2,
		"the plugin profile plus the catalog hint")
	assert_eq(_sidebar._profile_list.get_child(0).get_child(0).text, "OMP")
	assert_eq(_sidebar._profile_list.get_child(1).get_child(0).name,
		"CatalogHintBtn", "the catalog hint must be the last row")

func test_the_workspaces_title_row_close_all_asks_first():
	_sidebar.update_workspace_list([], -1)
	var close_all := _sidebar.find_child("WorkspacesCloseAllBtn", true, false) as Button
	assert_not_null(close_all)
	assert_false(close_all.visible, "no workspace, no close-all")
	assert_true(_sidebar._workspaces_add_btn.visible, "the add button stays")
	_sidebar.update_workspace_list(["Repo"], 0, [""])
	assert_true(close_all.visible, "one workspace is enough to close all")
	watch_signals(_sidebar)
	close_all.pressed.emit()
	assert_signal_not_emitted(_sidebar, "request_workspaces_close_all")
	var confirm := _sidebar.find_child("WorkspacesCloseAllConfirm", true, false) as HBoxContainer
	assert_true(confirm.visible)
	assert_false(_sidebar._workspaces_add_btn.visible,
		"the add hides with the trash while the question is open")
	(confirm.get_child(0) as Button).pressed.emit()
	assert_signal_emit_count(_sidebar, "request_workspaces_close_all", 1)

func test_the_panes_heading_hides_with_an_empty_list():
	# A fresh workspace showed a "Panes:" section title over nothing; the
	# heading belongs to the list, not to the section.
	assert_not_null(_sidebar._pane_heading, "the builder captures the heading")
	_sidebar.update_pane_list([])
	assert_false(_sidebar._pane_heading.visible, "no panes, no heading")

	var body = PaneBody.new()
	body.pane_label = "T1"
	add_child_autofree(body)
	_sidebar.update_pane_list([body], body)
	assert_true(_sidebar._pane_heading.visible, "a pane brings the heading back")

# ── Add Pane header: names, Help, registry chords ──────────────────────

func _pane_tile(idx: int) -> Button:
	var row := _sidebar.find_child("PaneTypeRow", true, false) as GridContainer
	assert_not_null(row, "the grid exists")
	return row.get_child(idx) as Button

func test_the_add_pane_header_carries_the_section_help_button():
	var btn := _sidebar.find_child(SectionHelp.BUTTON_NAME, true, false) as Button
	assert_not_null(btn, "the section header carries the shared Help affordance")
	assert_eq(btn.accessibility_name, SectionHelp.NAME)
	assert_eq(Icons.glyph(btn), Icons.QUESTION)
	# Before the fix the heading was a bare Label and the names lived only in
	# per-tile tooltips.
	var heading := _sidebar.find_child("AddPaneHeading", true, false) as Label
	assert_not_null(heading)
	assert_eq(heading.text, Sidebar.ADD_PANE_TITLE)
	# The heading renames itself, so it must never claim the section's width.
	assert_true(heading.clip_text, "a renaming heading cannot widen the section")

func test_hovering_a_pane_tile_names_it_beside_the_heading():
	var heading := _sidebar.find_child("AddPaneHeading", true, false) as Label
	var tile := _pane_tile(0)  # registry order: terminal first
	tile.mouse_entered.emit()
	assert_eq(heading.text, " Add a Terminal Pane")
	tile.mouse_exited.emit()
	assert_eq(heading.text, Sidebar.ADD_PANE_TITLE, "the heading reverts on exit")

func test_the_pointer_wins_over_the_keyboard_cursor_and_hands_back():
	var heading := _sidebar.find_child("AddPaneHeading", true, false) as Label
	var first := _pane_tile(0)
	var second := _pane_tile(1)
	first.focus_entered.emit()
	assert_eq(heading.text, " Add a Terminal Pane")
	second.mouse_entered.emit()
	assert_eq(heading.text, " Add a Code Viewer Pane",
		"the tile under the pointer is the one the user is asking about")
	second.mouse_exited.emit()
	assert_eq(heading.text, " Add a Terminal Pane",
		"handing the pointer back falls to the tile the keyboard cursor is on")
	first.focus_exited.emit()
	assert_eq(heading.text, Sidebar.ADD_PANE_TITLE)

func test_the_add_pane_help_lists_every_glyph_and_the_action_it_takes():
	var btn := _sidebar.find_child(SectionHelp.BUTTON_NAME, true, false) as Button
	btn.pressed.emit()
	# Parented to the sidebar's background rect, not the sidebar itself: the
	# sidebar clips its content, which would cut a modal in half.
	var table := _sidebar.bg.find_child(SectionHelp.TABLE_NAME, true, false) as GridContainer
	assert_not_null(table, "the popup opens over the panel")
	assert_eq(table.get_child_count(), PaneTypes.ALL.size() * 3,
		"one row per registry entry, in grid order")
	assert_eq((table.get_child(0) as Label).text, str(PaneTypes.ALL["terminal"]["icon"]),
		"the glyph the tile draws")
	assert_eq((table.get_child(1) as Label).text, "Add a Terminal pane",
		"the words say what the press adds")
	assert_eq((table.get_child(2) as Label).text,
		ShortcutManager.chord("app:new_terminal"),
		"the chord is the binding the tile's tooltip names, not a literal")

# ── Section folds ──────────────────────────────────────────────────────

func test_folding_a_section_drops_its_minimum_to_the_header():
	_sidebar.update_workspace_list(["Repo", "build"], 0, ["/tmp", ""])
	await get_tree().process_frame
	await get_tree().process_frame
	var s: Dictionary = _sidebar._fold_sections["workspaces"]
	var host: VBoxContainer = s["host"]
	var scroll: ScrollContainer = s["scroll"]
	var header: Control = host.get_node("WorkspaceHeader")
	var open_min := host.get_combined_minimum_size().y
	assert_gt(open_min, header.get_combined_minimum_size().y + 20.0,
		"an open section reserves its rows")
	_sidebar._toggle_section_fold("workspaces")
	await get_tree().process_frame
	await get_tree().process_frame
	assert_false(scroll.visible, "the fold hides the list")
	assert_eq(host.get_combined_minimum_size().y, header.get_combined_minimum_size().y,
		"a folded section reserves only its header")

func test_an_update_while_folded_does_not_reopen_the_list():
	var profiles: Array[Dictionary] = [{"name": "A"}, {"name": "B"}]
	_sidebar.update_profile_list(profiles, "")
	_sidebar._toggle_section_fold("profiles")
	var scroll: ScrollContainer = _sidebar._fold_sections["profiles"]["scroll"]
	assert_false(scroll.visible)
	_sidebar.update_profile_list(profiles, "B")
	await get_tree().process_frame
	assert_false(scroll.visible, "a refresh redraws rows, it does not unfold")
	assert_eq(_sidebar._profile_list.get_child_count(), profiles.size() + 1,
		"the rows are still rendered while the section is folded")

func test_the_fold_toggle_swaps_glyph_tooltip_and_name():
	var toggle: Button = _sidebar._fold_sections["panes"]["toggle"]
	assert_eq(Icons.glyph(toggle), Icons.CARET_DOWN)
	assert_eq(toggle.tooltip_text, "Fold the Panes section")
	assert_eq(toggle.accessibility_name, toggle.tooltip_text)
	assert_eq(toggle.focus_mode, Control.FOCUS_ALL, "the keyboard can reach the fold")
	toggle.pressed.emit()
	assert_eq(Icons.glyph(toggle), Icons.CARET_UP)
	assert_eq(toggle.tooltip_text, "Show the Panes section")
	assert_eq(toggle.accessibility_name, toggle.tooltip_text)
	toggle.pressed.emit()
	assert_eq(Icons.glyph(toggle), Icons.CARET_DOWN, "pressing again opens it")

func test_the_pane_section_gives_up_its_expand_while_folded():
	var host: Control = _sidebar._fold_sections["panes"]["host"]
	assert_eq(host.size_flags_vertical, Control.SIZE_EXPAND_FILL,
		"an open Pane section takes the height the others leave over")
	_sidebar._toggle_section_fold("panes")
	assert_eq(host.size_flags_vertical, Control.SIZE_FILL,
		"a folded Pane section must not hold an empty band open")

func test_a_fold_survives_a_second_build():
	_sidebar._fold_sections["profiles"]["toggle"].pressed.emit()
	var stored: Dictionary = MockAutoloads.get_store(SettingsManager.SETTINGS_FILE)
	assert_eq(stored.get("sidebar_folded"), ["profiles"])
	# The store is the state a launch starts from: forget the in-memory list,
	# reload it, and build a second sidebar from the setting.
	SettingsManager.cfg_sidebar_folded.clear()
	SettingsManager.load_settings()
	assert_true(SettingsManager.is_sidebar_folded("profiles"))
	var bg2 := ColorRect.new()
	_scene.add_child(bg2)
	var second := Sidebar.new()
	bg2.add_child(second)
	second.build(bg2)
	var scroll: ScrollContainer = second._fold_sections["profiles"]["scroll"]
	assert_false(scroll.visible, "a stored fold is what build() starts with")
	assert_eq(Icons.glyph(second._fold_sections["profiles"]["toggle"]), Icons.CARET_UP)

# ── A refresh that changes nothing allocates no rows ───────────────────

func test_a_switch_with_an_unchanged_workspace_list_allocates_no_rows():
	_sidebar.update_workspace_list(["Repo", "build"], 0, ["/tmp", ""])
	var rows := _sidebar._workspace_list.get_children()
	assert_eq(rows.size(), 2)
	_sidebar.update_workspace_list(["Repo", "build"], 1, ["/tmp", ""])
	var after := _sidebar._workspace_list.get_children()
	assert_eq(after.size(), 2,
		"a rebuild would leave the freed rows in the list for a frame")
	assert_same(after[0], rows[0], "the row is the same node, not a rebuild")
	assert_same(after[1], rows[1])
	assert_false((after[0].get_child(0) as Button).button_pressed)
	assert_true((after[1].get_child(0) as Button).button_pressed,
		"the accent followed the active workspace")

func test_a_renamed_workspace_rebuilds_the_row():
	_sidebar.update_workspace_list(["Repo"], 0)
	_sidebar.update_workspace_list(["Repo renamed"], 0)
	var live := _live_rows(_sidebar._workspace_list)
	assert_eq(live.size(), 1, "the renamed list is one row, not two")
	assert_eq((live[0].get_child(0) as Button).text, "Repo renamed")

func test_an_unchanged_profile_list_moves_only_the_accent():
	var profiles: Array[Dictionary] = [{"name": "A"}, {"name": "B"}]
	_sidebar.update_profile_list(profiles, "")
	var rows := _sidebar._profile_list.get_children()
	_sidebar.update_profile_list(profiles, "B")
	var after := _sidebar._profile_list.get_children()
	assert_same(after[0], rows[0], "no row was freed or built")
	assert_true((after[1].get_child(0) as Button).button_pressed,
		"the active profile's accent moved")
	assert_false((after[0].get_child(0) as Button).button_pressed)
	# The catalog hint is the last row and is never accented.
	var hint := after[after.size() - 1].get_child(0) as Button
	assert_false(hint.toggle_mode, "the hint row is not a state row")

func test_a_changed_pane_list_still_shows_the_new_set():
	# `add_child_autofree` only: the bodies live in the tree, so a plain
	# `autofree` on the same object would free it twice.
	var a := PaneBody.new()
	a.pane_label = "T1"
	add_child_autofree(a)
	var b := PaneBody.new()
	b.pane_label = "T2"
	add_child_autofree(b)
	_sidebar.update_pane_list([a], a)
	var live := _live_rows(_sidebar._pane_list)
	assert_eq(live.size(), 1)
	_sidebar.update_pane_list([a, b], b)
	live = _live_rows(_sidebar._pane_list)
	assert_eq(live.size(), 2, "a spawn adds its row")
	assert_eq((live[1].get_child(0) as Button).text, "T2")
	assert_true((live[1].get_child(0) as Button).button_pressed, "the new pane is active")
	_sidebar.update_pane_list([a], a)
	live = _live_rows(_sidebar._pane_list)
	assert_eq(live.size(), 1, "a close drops its row")
	assert_eq((live[0].get_child(0) as Button).text, "T1")

## The growth fix: a spawn builds one row and leaves every attached row alone.
## The old clear-and-rebuild rebuilt all of them at 7-10.4 ms each, so a create
## cost grew with the live pane count (roadmap: "Creating a pane gets slower as
## the window fills").
func test_a_spawn_adds_one_row_and_keeps_the_attached_ones():
	var a := PaneBody.new()
	a.pane_label = "T1"
	add_child_autofree(a)
	var b := PaneBody.new()
	b.pane_label = "T2"
	add_child_autofree(b)
	_sidebar.update_pane_list([a])
	var first := _sidebar._pane_list.get_child(0)
	_sidebar.update_pane_list([a, b])
	assert_eq(_sidebar._pane_list.get_child_count(), 2)
	assert_same(_sidebar._pane_list.get_child(0), first,
		"the attached row is the same node, not a rebuild")
	assert_eq((_sidebar._pane_list.get_child(1).get_child(0) as Button).text, "T2",
		"the spawned pane is the row that was built")

func test_a_closed_pane_row_leaves_in_the_same_call():
	var a := PaneBody.new()
	a.pane_label = "T1"
	add_child_autofree(a)
	var b := PaneBody.new()
	b.pane_label = "T2"
	add_child_autofree(b)
	_sidebar.update_pane_list([a, b])
	var survivor := _sidebar._pane_list.get_child(0)
	_sidebar.update_pane_list([a])
	# No frame wait: the row is detached from the list, not queued behind a
	# later frame. A queued-free row would still answer 2 here.
	assert_eq(_sidebar._pane_list.get_child_count(), 1)
	assert_same(_sidebar._pane_list.get_child(0), survivor)

func test_a_renumbered_pane_rewrites_its_row_label():
	var a := PaneBody.new()
	a.pane_label = "T1"
	add_child_autofree(a)
	var b := PaneBody.new()
	b.pane_label = "T2"
	add_child_autofree(b)
	_sidebar.update_pane_list([a, b])
	var row := _sidebar._pane_list.get_child(1)
	b.pane_label = "T7"
	_sidebar.update_pane_list([a, b])
	assert_same(_sidebar._pane_list.get_child(1), row,
		"a renumber must not rebuild the row")
	assert_eq((row.get_child(0) as Button).text, "T7",
		"the row wears the label the pane now has")


# ── The arrival ────────────────────────────────────────────────────────

## Only a row appended to an existing list arrives. The first render, a
## renumber, a switch and a restore are not fades.
func test_a_spawn_fades_only_the_created_row():
	var a := PaneBody.new()
	a.pane_label = "T1"
	add_child_autofree(a)
	var b := PaneBody.new()
	b.pane_label = "T2"
	add_child_autofree(b)
	_sidebar.update_pane_list([a])
	var row_a := _sidebar._pane_list.get_child(0)
	assert_eq(row_a.modulate.a, 1.0, "the first render is not an arrival")
	_sidebar.update_pane_list([a, b])
	assert_eq(row_a.modulate.a, 1.0, "an attached row keeps its alpha")
	var row_b := _sidebar._pane_list.get_child(1)
	assert_lt(row_b.modulate.a, 0.5, "the created row fades in")
	await wait_seconds(0.2)
	assert_almost_eq(row_b.modulate.a, 1.0, 0.001)

func test_a_renumber_creates_no_arrival():
	var a := PaneBody.new()
	a.pane_label = "T1"
	add_child_autofree(a)
	var b := PaneBody.new()
	b.pane_label = "T2"
	add_child_autofree(b)
	_sidebar.update_pane_list([a, b])
	var row := _sidebar._pane_list.get_child(1)
	b.pane_label = "T7"
	_sidebar.update_pane_list([a, b])
	assert_eq(row.modulate.a, 1.0, "a renumber is an update, not an arrival")

func test_a_list_replacement_fades_no_rows():
	var a := PaneBody.new()
	a.pane_label = "T1"
	add_child_autofree(a)
	var c := PaneBody.new()
	c.pane_label = "T9"
	add_child_autofree(c)
	_sidebar.update_pane_list([a])
	_sidebar.update_pane_list([c])
	var row := _sidebar._pane_list.get_child(0)
	assert_eq((row.get_child(0) as Button).text, "T9")
	assert_eq(row.modulate.a, 1.0, "a switch or restore never cascades fades")

func test_motion_off_inserts_the_row_final():
	SettingsManager.cfg_motion = UiMotion.OFF
	var a := PaneBody.new()
	a.pane_label = "T1"
	add_child_autofree(a)
	var b := PaneBody.new()
	b.pane_label = "T2"
	add_child_autofree(b)
	_sidebar.update_pane_list([a])
	_sidebar.update_pane_list([a, b])
	assert_eq(_sidebar._pane_list.get_child(1).modulate.a, 1.0,
		"Off draws the row final in one frame")
	SettingsManager.cfg_motion = UiMotion.SUBTLE

func test_an_appended_workspace_fades_only_the_created_row():
	_sidebar.update_workspace_list(["A"], 0)
	await get_tree().process_frame
	for row in _sidebar._workspace_list.get_children():
		assert_false(row.has_meta(UiMotion.ARRIVAL_META),
			"the first render is not an arrival")
	_sidebar.update_workspace_list(["A", "B"], 0)
	var list := _sidebar._workspace_list
	var created: Control = list.get_child(list.get_child_count() - 1)
	assert_true(created.has_meta(UiMotion.ARRIVAL_META), "the appended row is an arrival")
	assert_almost_eq(created.modulate.a, 0.0, 0.001,
		"the created row starts transparent, before any frame")
	await get_tree().process_frame
	assert_same(list.get_child(list.get_child_count() - 1), created,
		"the arrival row is the one the list keeps")
	var position: Vector2 = created.position
	var size: Vector2 = created.size
	await wait_seconds(0.2)
	assert_almost_eq(created.modulate.a, 1.0, 0.001)
	assert_eq(created.position, position, "the arrival never moves the row")
	assert_eq(created.size, size)
	_sidebar.update_workspace_list(["C", "B"], 1)
	await get_tree().process_frame
	for row in _sidebar._workspace_list.get_children():
		assert_false(row.has_meta(UiMotion.ARRIVAL_META), "a rename creates no arrival")
	_sidebar.update_workspace_list(["C", "B", "D", "E", "F", "G"], 0)
	await get_tree().process_frame
	for row in _sidebar._workspace_list.get_children():
		assert_false(row.has_meta(UiMotion.ARRIVAL_META),
			"more than three new rows is a content change, not an arrival")

func test_an_appended_profile_fades_only_the_created_row():
	_sidebar.update_profile_list([{"name": "One", "description": ""}], "")
	await get_tree().process_frame
	_sidebar.update_profile_list([
		{"name": "One", "description": ""},
		{"name": "Two", "description": ""},
	], "")
	var created: Control = null
	for row in _sidebar._profile_list.get_children():
		if str(row.get_meta("profile_name", "")) == "Two":
			created = row
	assert_not_null(created, "the appended profile has a row")
	assert_true(created.has_meta(UiMotion.ARRIVAL_META), "the appended profile is an arrival")
	assert_almost_eq(created.modulate.a, 0.0, 0.001,
		"the created profile starts transparent, before any frame")
	await get_tree().process_frame
	assert_true(is_instance_valid(created) and created.is_inside_tree(),
		"the arrival row is the one the list keeps")
	var hint: Control = _sidebar._profile_list.get_child(
		_sidebar._profile_list.get_child_count() - 1)
	assert_false(hint.has_meta(UiMotion.ARRIVAL_META),
		"the catalog hint is a section row, not a created profile")
	await wait_seconds(0.2)
	assert_almost_eq(created.modulate.a, 1.0, 0.001)

func test_motion_off_inserts_the_workspace_row_final():
	SettingsManager.cfg_motion = UiMotion.OFF
	_sidebar.update_workspace_list(["A"], 0)
	await get_tree().process_frame
	_sidebar.update_workspace_list(["A", "B"], 0)
	var row: Control = _sidebar._workspace_list.get_child(
		_sidebar._workspace_list.get_child_count() - 1)
	assert_true(row.has_meta(UiMotion.ARRIVAL_META),
		"Off records the settled final frame instead of running a ramp")
	var record: Dictionary = row.get_meta(UiMotion.ARRIVAL_META)
	assert_almost_eq(float(record["to"]), 1.0, 0.001, "the record names the settled alpha")
	assert_null(record["tween"], "no ramp runs at Off")
	assert_eq(row.modulate.a, 1.0, "Off draws the row final")
	SettingsManager.cfg_motion = UiMotion.SUBTLE

func test_a_close_confirm_swaps_only_its_rows_actions():
	var a := PaneBody.new()
	a.pane_label = "T1"
	add_child_autofree(a)
	var b := PaneBody.new()
	b.pane_label = "T2"
	add_child_autofree(b)
	_sidebar.update_pane_list([a, b])
	var row_a := _sidebar._pane_list.get_child(0)
	var row_b := _sidebar._pane_list.get_child(1)
	(row_b.get_child(3) as Button).pressed.emit()
	assert_same(_sidebar._pane_list.get_child(0), row_a,
		"the neighbouring row is untouched by this pane's question")
	assert_same(_sidebar._pane_list.get_child(1), row_b,
		"the asking row is still the same node")
	assert_true((row_b.get_child(4) as HBoxContainer).visible,
		"the check/cross replaces this row's actions")
	assert_true((row_a.get_child(3) as Button).visible,
		"another row keeps its own actions")
	((row_b.get_child(4) as HBoxContainer).get_child(1) as Button).pressed.emit()
	assert_false((row_b.get_child(4) as HBoxContainer).visible)
	assert_true((row_b.get_child(3) as Button).visible,
		"cancel puts the asking row's actions back")

## The rows a rebuild has not queued for freeing: `queue_free` leaves the old
## rows in the list for the rest of the frame, so a raw child count is not the
## row count.
func _live_rows(list: Node) -> Array:
	var live: Array = []
	for row in list.get_children():
		if not row.is_queued_for_deletion():
			live.append(row)
	return live

# ── Feedback ───────────────────────────────────────────────────────────

var _opened: Array = []
var _copied: Array = []
var _open_result: Error = OK

func _record_open(uri: String) -> Error:
	_opened.append(uri)
	return _open_result

func _record_copy(text: String) -> void:
	_copied.append(text)

func _use_recorders() -> void:
	_opened.clear()
	_copied.clear()
	_open_result = OK
	ExternalLink.open_external = _record_open
	ExternalLink.copy_text = _record_copy

func test_the_feedback_row_is_the_last_action_below_settings():
	var settings := _icon_text_button("Settings")
	var feedback := _icon_text_button("Feedback")
	assert_not_null(settings, "Settings must exist")
	assert_not_null(feedback, "the Feedback row must exist")
	assert_eq(feedback.get_parent(), settings.get_parent(),
		"both are footer actions in the same column")
	assert_eq(feedback.get_index(), settings.get_index() + 1,
		"Feedback sits directly below Settings")
	var row := feedback.get_node_or_null("IconTextRow")
	assert_eq((row.get_child(0) as Label).text, Icons.FEEDBACK,
		"the row draws its own glyph, not a neighbour's")

func test_the_feedback_button_opens_a_prefilled_issue():
	_use_recorders()
	_icon_text_button("Feedback").pressed.emit()
	assert_eq(_opened.size(), 1, "one link, one open")
	assert_true(str(_opened[0]).begins_with(FeedbackText.ISSUE_URL),
		"the blank issue editor, not a template form")
	var decoded := str(_opened[0]).uri_decode()
	assert_string_contains(decoded, GptyTerminal.get_app_version(),
		"the body names this build")
	assert_string_contains(decoded, SettingsManager.window_mode_label())
	assert_eq(_copied.size(), 0, "a successful open does not touch the clipboard")

func test_a_failed_open_copies_the_text_and_says_so():
	_use_recorders()
	_open_result = ERR_CANT_OPEN
	watch_signals(ToastManager)
	_icon_text_button("Feedback").pressed.emit()
	assert_eq(_copied.size(), 1, "the text is the fallback")
	assert_eq(str(_copied[0]), FeedbackText.body(_sidebar.feedback_about()),
		"exactly the body the URL would have carried")
	assert_signal_emit_count(ToastManager, "toast_requested", 1)
	var toast_params: Array = get_signal_parameters(ToastManager, "toast_requested")
	assert_eq(toast_params.size(), 1, "the refusal raises one toast")
	if toast_params.is_empty():
		return
	var toast: Dictionary = toast_params[0]
	assert_eq(toast["level"], ToastManager.WARN)
	assert_string_contains(str(toast["text"]), "copied",
		"the toast says where the text went")

func test_a_refused_catalog_open_copies_the_url_and_warns():
	_use_recorders()
	_open_result = ERR_CANT_OPEN
	watch_signals(ToastManager)
	_sidebar.update_profile_list([], "")
	var hint := _sidebar.find_child("CatalogHintBtn", true, false) as Button
	assert_not_null(hint, "the catalog hint row must exist")
	hint.pressed.emit()
	assert_eq(_opened, [Sidebar.PLUGINS_CATALOG_URL], "the registry page, not a profile")
	assert_eq(_copied, [Sidebar.PLUGINS_CATALOG_URL],
		"the URL itself is the fallback text, not the row's label")
	assert_signal_emit_count(ToastManager, "toast_requested", 1)
	var toast_params: Array = get_signal_parameters(ToastManager, "toast_requested")
	assert_eq(toast_params.size(), 1, "the refusal raises one toast")
	if toast_params.is_empty():
		return
	var toast: Dictionary = toast_params[0]
	assert_eq(toast["level"], ToastManager.WARN)
	assert_string_contains(str(toast["text"]), "gpty.dev/plugins",
		"the toast names the link that could not open")

## GUI-233: the sidebar's user colour (cfg_sidebar_bg) is arbitrary, so every
## ink drawn directly on it - the headings, the Add Pane glyph grid, the row
## action glyphs and the icon rail - derives from UiPalette.readable_ink, in
## both palettes. Plated controls keep their themed surface ink, and a section
## taken into the icons-mode flyout card uses the card's ink instead.
func test_the_sidebar_ink_follows_the_user_sidebar_colour():
	var original := SettingsManager.cfg_sidebar_bg
	var heading := _sidebar.find_child("AddPaneHeading", true, false) as Label
	var section_heading := _sidebar.find_child("WorkspacesHeading", true, false) as Label
	var pane_row := _sidebar.find_child("PaneTypeRow", true, false)
	assert_not_null(heading, "the Add Pane heading exists")
	assert_not_null(section_heading, "a section heading exists")
	assert_not_null(pane_row, "the Add Pane grid exists")
	if heading == null or section_heading == null or pane_row == null \
			or pane_row.get_child_count() == 0:
		return
	var grid_glyph := (pane_row.get_child(0) as Button).get_node_or_null(
		NodePath(Icons.GLYPH_NAME)) as Label
	var action_glyph := _sidebar._workspaces_add_btn.get_node_or_null(
		NodePath(Icons.GLYPH_NAME)) as Label
	var rail_glyph := (_sidebar._rail_buttons["add_pane"] as Button).get_node_or_null(
		NodePath(Icons.GLYPH_NAME)) as Label
	var search_text := UiWidgets.icon_text_label(_icon_text_button("Search"))
	assert_not_null(grid_glyph, "an Add Pane glyph is a child Label")
	assert_not_null(action_glyph, "a section action glyph is a child Label")
	assert_not_null(rail_glyph, "an icon rail glyph is a child Label")
	assert_not_null(search_text, "the plated Search row carries its text Label")
	for which in [UiPalette.MODE_DARK, UiPalette.MODE_LIGHT]:
		UiPalette.use(which)
		_scene.theme = UiTheme.build()
		var bg := Color("d6d7dd") if which == UiPalette.MODE_DARK else Color("1a1a1a")
		SettingsManager.cfg_sidebar_bg = bg
		_sidebar.apply_colors()
		var ink := UiPalette.readable_ink(bg)
		var mode := "dark" if which == UiPalette.MODE_DARK else "light"
		assert_gte(UiTokens.contrast_ratio(ink, bg), 4.5,
			"%s: the derived sidebar ink clears the pair minimum" % mode)
		assert_eq(heading.get_theme_color("font_color"), ink,
			"%s: the Add Pane heading follows the sidebar colour" % mode)
		assert_eq(section_heading.get_theme_color("font_color"), ink,
			"%s: a section heading follows the sidebar colour" % mode)
		if grid_glyph != null:
			assert_eq(grid_glyph.get_theme_color("font_color"), ink,
				"%s: the Add Pane grid glyph follows the sidebar colour" % mode)
		if action_glyph != null:
			assert_eq(action_glyph.get_theme_color("font_color"), ink,
				"%s: a section action glyph follows the sidebar colour" % mode)
		if rail_glyph != null:
			assert_eq(rail_glyph.get_theme_color("font_color"), ink,
				"%s: an icon rail glyph follows the sidebar colour" % mode)
		if search_text != null:
			assert_eq(search_text.get_theme_color("font_color"), UiPalette.active().TEXT,
				"%s: a plated row keeps the theme ink" % mode)
		_sidebar.take_section("workspaces")
		assert_eq(section_heading.get_theme_color("font_color"),
			UiPalette.readable_ink(UiPalette.active().SURFACE),
			"%s: the flyout section takes the card ink" % mode)
		_sidebar.release_section("workspaces")
		assert_eq(section_heading.get_theme_color("font_color"), ink,
			"%s: returning to the column restores the sidebar ink" % mode)

		var card_ink := UiPalette.readable_ink(UiPalette.active().SURFACE)
		_sidebar.take_section("workspaces")
		_sidebar.update_workspace_list(["Detached %s" % mode], 0, ["/tmp/%s" % mode])
		var ws_glyph := _last_row_glyph(_sidebar._workspace_list, 1)
		assert_not_null(ws_glyph, "%s: the rebuilt workspace row has an action glyph" % mode)
		if ws_glyph != null:
			assert_eq(ws_glyph.get_theme_color("font_color"), card_ink,
				"%s: a workspace row rebuilt in the flyout takes the card ink" % mode)
		_sidebar.release_section("workspaces")
		if ws_glyph != null:
			assert_eq(ws_glyph.get_theme_color("font_color"), ink,
				"%s: the released workspace row returns to the sidebar ink" % mode)

		_sidebar.take_section("panes")
		var detached_body = autofree(PaneBody.new())
		detached_body.pane_label = "Detached %s" % mode
		_sidebar.update_pane_list([detached_body])
		var pane_glyph := _last_row_glyph(_sidebar._pane_list, 1)
		assert_not_null(pane_glyph, "%s: the rebuilt pane row has an action glyph" % mode)
		if pane_glyph != null:
			assert_eq(pane_glyph.get_theme_color("font_color"), card_ink,
				"%s: a pane row rebuilt in the flyout takes the card ink" % mode)
		_sidebar.release_section("panes")

		_sidebar.take_section("profiles")
		var detached_profiles: Array[Dictionary] = [{"name": "Detached %s" % mode}]
		_sidebar.update_profile_list(detached_profiles, "")
		var profile_glyph := _last_row_glyph(_sidebar._profile_list, 1)
		assert_not_null(profile_glyph,
			"%s: the rebuilt profile row has an action glyph" % mode)
		if profile_glyph != null:
			assert_eq(profile_glyph.get_theme_color("font_color"), card_ink,
				"%s: a profile row rebuilt in the flyout takes the card ink" % mode)
		_sidebar.release_section("profiles")
	SettingsManager.cfg_sidebar_bg = original
	UiPalette.use(UiPalette.MODE_DARK)
	_sidebar.apply_colors()

## The gate reads sources; this walk reads the tree the sidebar actually builds,
## including nodes a scene scan would miss.
func test_every_button_the_sidebar_builds_comes_from_the_factory():
	var checked := _assert_factory_controls(_sidebar)
	assert_gt(checked, 10, "the walk actually reached the sidebar's controls")

## The glyph Label inside the newest row of a sidebar list whose `child_index`
## child is an action button.
func _last_row_glyph(list: Node, child_index: int) -> Label:
	for i in range(list.get_child_count() - 1, -1, -1):
		var row := list.get_child(i)
		if row.is_queued_for_deletion() or child_index >= row.get_child_count():
			continue
		var btn := row.get_child(child_index) as Button
		if btn != null:
			return btn.get_node_or_null(NodePath(Icons.GLYPH_NAME)) as Label
	return null

func _assert_factory_controls(root: Node) -> int:
	var seen := 0
	for child in root.get_children():
		if child is Button:
			seen += 1
			assert_true((child as Button).has_meta(UiWidgets.META),
				"%s (%s) is built outside UiWidgets" % [child.name, child.get_class()])
		seen += _assert_factory_controls(child)
	return seen
