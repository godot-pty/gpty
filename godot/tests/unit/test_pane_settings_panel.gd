extends GutTest
# Pane Settings cards share one label column across both light and heavy pane
# types, and every row keeps the three metas the Settings search reads.
#
# The card is 380 px wide; its content is the card less the 16 px margins. The
# rows are built off-tree and then laid out in that width, which is the moment
# `PaneBody._add_setting_row`'s deferred column fit measures the app theme.

class StubPanel extends Control:
	var _debounce_timer: Timer
	var _gather_func: Callable

	func _init():
		_debounce_timer = Timer.new()
		add_child(_debounce_timer)


func before_each():
	MockAutoloads.setup()
	SettingsManager.cfg_shell_command = SettingsManager.default_shell_command()


func after_each():
	MockAutoloads.teardown()


func _assert_card(content: Control, what: String) -> void:
	var host := Control.new()
	host.theme = UiTheme.build()
	host.size = Vector2(348, 388)
	add_child_autofree(host)
	host.add_child(content)
	content.size = Vector2(348, 388)
	await get_tree().process_frame
	await get_tree().process_frame

	var rows := UiWidgets.setting_rows(content)
	assert_gt(rows.size(), 1, "%s has setting rows" % what)
	var label_x := -1.0
	var control_x := -1.0
	for row in rows:
		var label := row.get_meta(UiWidgets.LABEL_NODE_META) as Label
		var control := row.get_meta(UiWidgets.CONTROL_META) as Control
		assert_not_null(label, "%s row has its label meta" % what)
		assert_not_null(control, "%s row has its control meta" % what)
		var expected := str(label.get_meta(&"base_text", label.text)) if label != null else ""
		assert_eq(str(row.get_meta(UiWidgets.LABEL_META)), expected,
			"%s row keeps its label text" % what)
		if label == null or control == null:
			continue
		if label_x < 0.0:
			label_x = label.get_global_rect().position.x
			control_x = control.get_global_rect().position.x
		assert_almost_eq(label.get_global_rect().position.x, label_x, 0.5,
			"%s labels share one column" % what)
		assert_almost_eq(control.get_global_rect().position.x, control_x, 0.5,
			"%s controls share one column" % what)
		assert_lte(control.get_global_rect().end.x,
			content.get_global_rect().end.x + 0.5,
			"%s control fits the card width" % what)


func test_a_file_tree_card_shares_one_label_column():
	var panel := StubPanel.new()
	add_child_autofree(panel)
	var body := FileTreePane.new()
	var content := body._build_pane_settings_ui(panel)
	await _assert_card(content, "the FileTree card")
	body.free()


func test_a_terminal_card_shares_one_label_column():
	var panel := StubPanel.new()
	add_child_autofree(panel)
	var body := TerminalPane.new()
	var content := body._build_pane_settings_ui(panel)
	await _assert_card(content, "the Terminal card")
	body.free()
