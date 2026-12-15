extends GutTest
# UiWidgets — the one constructor set for interactive controls (GUI-139/140).
#
# What is defended here is the vocabulary, not the paint: every builder stamps the
# factory meta (the seam `scripts/check-ui-widgets` and the scene-tree walk read),
# an icon button keeps the child-`Glyph`/name split `Icons` established, a radio
# group is **one** Tab stop whose arrows move the selection, and a master toggle
# owns the disabled sweep of its children. The button stylebox's equal extent is
# `test_ui_theme.gd`'s subject.

## A radio group's callback sink. A GDScript lambda cannot capture an outer
## primitive, so the record lives in an object the lambda closes over.
class Selection extends RefCounted:
	var calls: Array = []

	func record(index: int) -> void:
		calls.append(index)


var _host: Control
var _cards: VBoxContainer
var _selection: Selection


func before_each():
	UiPalette.use(UiPalette.MODE_DARK)
	_host = Control.new()
	_host.theme = UiTheme.build()
	add_child_autofree(_host)
	# A card is a `PanelContainer`, so its parent is a container that lays it out.
	_cards = VBoxContainer.new()
	_host.add_child(_cards)
	_selection = Selection.new()


func after_each():
	UiPalette.use(UiPalette.MODE_DARK)


func _group(labels: PackedStringArray, selected: int = 0) -> Container:
	var box := UiWidgets.radio_group(labels, selected, func(index: int): _selection.record(index))
	_host.add_child(box)
	return box


# ── The stamp ──────────────────────────────────────────────────────────

func test_every_builder_stamps_the_factory_meta():
	var cases: Array = [
		UiWidgets.button("Save"),
		UiWidgets.icon_button(Icons.CLOSE, "Close"),
		UiWidgets.rail_button("System", ButtonGroup.new()),
		UiWidgets.icon_text_button("Search", Icons.SEARCH),
		UiWidgets.toggle("Blink", true),
		UiWidgets.option(["a", "b"]),
		UiWidgets.text_field("x"),
		UiWidgets.number_field(2.0),
		UiWidgets.text_area(20.0),
		UiWidgets.scroll_area(),
		UiWidgets.color_picker(Color.RED),
		UiWidgets.radio_group(["a", "b"], 0, Callable()),
		UiWidgets.setting_field("Font size:", UiWidgets.number_field(14.0)),
		UiWidgets.group_card(_cards, "Group"),
		UiWidgets.turn_card("Turn 1"),
		UiWidgets.tool_chip("bash", "running"),
	]
	for control in cases:
		assert_true((control as Control).has_meta(UiWidgets.META),
			"%s carries the factory meta" % (control as Object).get_class())


# ── Buttons ────────────────────────────────────────────────────────────

func test_a_text_button_keeps_its_text_and_variation():
	var plain := UiWidgets.button("Save")
	_host.add_child(plain)
	assert_eq(plain.text, "Save")
	assert_eq(plain.theme_type_variation, &"", "a plain button takes the base treatment")
	var cursor := UiWidgets.button("", "", UiTheme.SELECTED_ROW)
	_host.add_child(cursor)
	assert_eq(cursor.theme_type_variation, UiTheme.SELECTED_ROW,
		"the palette's cursor row is reachable through the same constructor")


func test_an_icon_button_names_itself_and_draws_the_glyph():
	var btn := UiWidgets.icon_button(Icons.CLOSE, "Close pane")
	_host.add_child(btn)
	assert_eq(btn.text, "", "a codepoint in `text` is what AT reads as the name")
	assert_eq(btn.accessibility_name, "Close pane")
	assert_eq(btn.theme_type_variation, UiTheme.ICON_BUTTON)
	assert_eq(btn.custom_minimum_size.x, float(UiTokens.BUTTON_MIN_WIDTH),
		"the shared icon floor comes with the constructor")
	assert_eq(Icons.glyph(btn), Icons.CLOSE)
	# `button(text, icon)` is the same control: the text is the name.
	var inline := UiWidgets.button("Close pane", Icons.CLOSE)
	_host.add_child(inline)
	assert_eq(inline.accessibility_name, "Close pane")
	assert_eq(Icons.glyph(inline), Icons.CLOSE)


func test_a_tinted_icon_button_tints_only_the_glyph():
	var btn := UiWidgets.icon_button(Icons.FOLDER, "Choose directory", UiTheme.ACCENT_LABEL)
	_host.add_child(btn)
	var label := btn.get_node(NodePath(Icons.GLYPH_NAME)) as Label
	assert_eq(label.theme_type_variation, UiTheme.ACCENT_LABEL)
	assert_eq(btn.theme_type_variation, UiTheme.ICON_BUTTON, "the button keeps its treatment")


func test_a_rail_button_is_a_titled_toggle():
	var group := ButtonGroup.new()
	var btn := UiWidgets.rail_button("Appearance", group)
	_host.add_child(btn)
	assert_true(btn.toggle_mode)
	assert_eq(btn.button_group, group)
	assert_eq(btn.text, "Appearance")
	assert_eq(btn.accessibility_name, "Appearance")
	assert_eq(btn.tooltip_text, "Appearance")
	assert_true(btn.clip_text, "a long title ellipsizes instead of widening the rail")


# ── Radio groups ───────────────────────────────────────────────────────

func test_a_radio_group_is_one_tab_stop():
	var box := _group(PackedStringArray(["Dark", "Light", "Follow system"]), 1)
	var stops := KeyboardFocus.reachable_children(box)
	assert_eq(stops.size(), 1, "Tab enters and leaves the group once")
	assert_eq(stops[0], box.get_child(1), "the stop is the selected option")
	for i in box.get_child_count():
		assert_eq((box.get_child(i) as Button).accessibility_name,
			["Dark", "Light", "Follow system"][i], "every option names itself")
	assert_eq(UiWidgets.radio_index(box), 1)
	assert_true((box.get_child(1) as Button).button_pressed)
	assert_false((box.get_child(0) as Button).button_pressed)
	assert_eq(_selection.calls, [], "construction announces nothing")


func test_arrows_move_the_selection_and_wrap():
	var box := _group(PackedStringArray(["A", "B", "C"]))
	UiWidgets.radio_step(box, 1)
	assert_eq(UiWidgets.radio_index(box), 1, "one step is one option")
	UiWidgets.radio_step(box, 1)
	UiWidgets.radio_step(box, 1)
	assert_eq(UiWidgets.radio_index(box), 0, "the group wraps instead of falling off")
	UiWidgets.radio_step(box, -1)
	assert_eq(UiWidgets.radio_index(box), 2, "and wraps backwards too")
	assert_eq(_selection.calls, [1, 2, 0, 2], "every arrow emits exactly one selection")
	assert_eq(KeyboardFocus.reachable_children(box).size(), 1,
		"the single Tab stop follows the selection")


func test_radio_siblings_declare_the_group_keyboard_path():
	var box := _group(PackedStringArray(["A", "B", "C"]), 1)
	for i in box.get_child_count():
		var btn := box.get_child(i) as Button
		if i == 1:
			assert_eq(btn.focus_mode, Control.FOCUS_ALL, "the selected option is the Tab stop")
			assert_eq(KeyboardFocus.group_arrow_reason(btn), "",
				"the focusable option is not declared away")
		else:
			assert_eq(btn.focus_mode, Control.FOCUS_NONE,
				"an unselected option is not a second Tab stop")
			assert_ne(KeyboardFocus.group_arrow_reason(btn), "",
				"its arrow-key path is declared to the focus audit by its own name")
		assert_eq(KeyboardFocus.mouse_only_reason(btn), "",
			"a group option is never the mouse-only case (GUI-218)")
	UiWidgets.set_radio_index(box, 2)
	assert_eq((box.get_child(1) as Button).focus_mode, Control.FOCUS_NONE)
	assert_ne(KeyboardFocus.group_arrow_reason(box.get_child(1)), "",
		"the previous stop becomes an arrow-only sibling")
	assert_eq((box.get_child(2) as Button).focus_mode, Control.FOCUS_ALL)
	assert_eq(KeyboardFocus.group_arrow_reason(box.get_child(2)), "")


func test_programmatic_selection_does_not_announce():
	var box := _group(PackedStringArray(["A", "B", "C"]))
	UiWidgets.set_radio_index(box, 2)
	assert_eq(UiWidgets.radio_index(box), 2)
	assert_true((box.get_child(2) as Button).button_pressed)
	assert_eq(KeyboardFocus.reachable_children(box).size(), 1)
	assert_eq(_selection.calls, [],
		"a row restored from the store is not a user choice")
	UiWidgets.set_radio_index(box, 99)
	assert_eq(UiWidgets.radio_index(box), 2, "an out-of-range value clamps, never crashes")


func test_an_empty_radio_group_is_harmless():
	var box := UiWidgets.radio_group(PackedStringArray(), 0, Callable())
	_host.add_child(box)
	assert_eq(box.get_child_count(), 0)
	assert_eq(UiWidgets.radio_index(box), -1)
	UiWidgets.radio_step(box, 1)
	UiWidgets.set_radio_index(box, 0)
	assert_eq(UiWidgets.radio_index(box), -1, "a group with no options has no selection")


## A step that lands where it started is not a choice: `delta` 0 (what a caller
## computes when the row already holds the wanted value) and a one-option group
## must not write the setting.
func test_a_step_that_changes_nothing_announces_nothing():
	var box := _group(PackedStringArray(["One"]))
	UiWidgets.radio_step(box, 1)
	assert_eq(_selection.calls, [], "one option cannot be moved off itself")
	assert_eq(UiWidgets.radio_index(box), 0)
	var three := _group(PackedStringArray(["A", "B", "C"]), 1)
	UiWidgets.radio_step(three, 0)
	assert_eq(_selection.calls, [], "delta 0 is not a selection")
	assert_eq(UiWidgets.radio_index(three), 1)


func test_pressing_the_current_option_reasserts_it_once():
	var box := _group(PackedStringArray(["A", "B"]))
	# The ButtonGroup already pressed the option, so the handler must compare
	# against the group's own record rather than the pressed state.
	(box.get_child(0) as Button).pressed.emit()
	assert_eq(_selection.calls, [], "re-pressing the current option is not a change")
	(box.get_child(1) as Button).pressed.emit()
	assert_eq(_selection.calls, [1], "a new option is")


# ── Dropdowns, fields, surfaces ────────────────────────────────────────

func test_an_option_keeps_labels_metadata_and_selection():
	var opt := UiWidgets.option([
		"Flat",
		{"label": "Gradient", "id": "gradient"},
	], 1)
	_host.add_child(opt)
	assert_eq(opt.item_count, 2)
	assert_eq(opt.get_item_text(1), "Gradient")
	assert_eq(str(opt.get_item_metadata(1)), "gradient")
	assert_eq(opt.selected, 1)
	var empty := UiWidgets.option()
	assert_eq(empty.selected, -1, "an unpopulated dropdown selects nothing")
	var overshot := UiWidgets.option(["a", "b"], 7)
	assert_eq(overshot.selected, 1, "a stored index beyond the list clamps")


func test_a_toggle_is_a_check_button():
	var cb := UiWidgets.toggle("Cursor blink", true)
	_host.add_child(cb)
	assert_true(cb is CheckButton, "the settings switch vocabulary is CheckButton (GUI-140)")
	assert_true(cb.button_pressed)
	assert_eq(cb.text, "Cursor blink")
	assert_eq(cb.size_flags_horizontal, Control.SIZE_SHRINK_BEGIN,
		"the switch follows the text instead of riding the row's far edge")


func test_a_field_and_its_surface_floors():
	var le := UiWidgets.text_field("bash", "your shell")
	assert_eq(le.text, "bash")
	assert_eq(le.placeholder_text, "your shell")
	var spin := UiWidgets.number_field(14.0, 8.0, 32.0, 0.5, " px")
	assert_eq(spin.value, 14.0)
	assert_eq(spin.min_value, 8.0)
	assert_eq(spin.max_value, 32.0)
	assert_eq(spin.step, 0.5)
	assert_eq(spin.suffix, " px")
	assert_eq(UiWidgets.text_area().custom_minimum_size.y, 0.0, "no floor by default")
	assert_eq(UiWidgets.text_area(60.0).custom_minimum_size.y, 60.0)
	assert_eq(UiWidgets.color_picker(Color.RED).color, Color.RED)


func test_a_scroll_area_disables_horizontal_scrolling_unless_asked():
	var v := UiWidgets.scroll_area()
	assert_eq(v.horizontal_scroll_mode, ScrollContainer.SCROLL_MODE_DISABLED)
	assert_eq(v.size_flags_vertical, Control.SIZE_EXPAND_FILL)
	var both := UiWidgets.scroll_area(true)
	assert_ne(both.horizontal_scroll_mode, ScrollContainer.SCROLL_MODE_DISABLED)


func test_a_setting_field_stamps_the_row_metas():
	var control := UiWidgets.number_field(12.0)
	var row := UiWidgets.setting_field("Font size:", control, true)
	_host.add_child(row)
	assert_eq(row.get_meta(UiWidgets.LABEL_META), "Font size:")
	assert_same(row.get_meta(UiWidgets.CONTROL_META), control)
	var label := row.get_meta(UiWidgets.LABEL_NODE_META) as Label
	assert_not_null(label)
	if label != null:
		assert_eq(label.text, "Font size:")
		assert_eq(label.custom_minimum_size.x, UiWidgets.LABEL_COLUMN,
			"the label column is the shared floor, so rows align on one x")
	assert_true(bool(row.get_meta(UiWidgets.WIDE_META)))
	assert_same(row.get_child(1), control, "the control fills the rest of the row")


func test_an_icon_text_button_owns_the_glyph_and_text_row():
	var btn := UiWidgets.icon_text_button("Search", Icons.SEARCH)
	_host.add_child(btn)
	assert_true(btn.has_meta(UiWidgets.META))
	assert_eq(btn.text, "", "the words are the accessible name, not Button.text")
	assert_eq(btn.accessibility_name, "Search")
	assert_eq(btn.custom_minimum_size.y, 28.0, "the action row keeps its measured height")
	var row := btn.get_node_or_null("IconTextRow") as HBoxContainer
	assert_not_null(row, "the factory owns the child row")
	if row == null:
		return
	assert_eq(row.get_child_count(), 2, "the row holds the glyph then the text label")
	var glyph := row.get_child(0) as Label
	var text := row.get_child(1) as Label
	assert_eq(glyph.text, Icons.SEARCH)
	assert_same(glyph.get_theme_font("font"), Icons.font_resource,
		"the glyph uses the one Phosphor font")
	assert_eq(text.text, "Search")
	assert_eq(Icons.glyph(btn), "",
		"the composite is not the icon-only shape `Icons.glyph` owns")
	assert_same(UiWidgets.icon_text_glyph(btn), glyph)
	assert_same(UiWidgets.icon_text_label(btn), text)
	assert_eq(text.size_flags_horizontal & Control.SIZE_EXPAND, 0,
		"the centered shape keeps the label natural, so the row centers glyph " +
		"and text as one group (v0.8.7's sidebar action)")
	assert_false(text.clip_text,
		"a clipped Label has no text width to centre - it would vanish")
	assert_eq(row.offset_left, UiTokens.SPACE_MD,
		"the group sits off the button's border, not flush to it")
	assert_eq(row.offset_right, -UiTokens.SPACE_MD,
		"the inset is symmetric")
	assert_eq(text.get_theme_font_size("font_size"), UiTokens.FS_HEADING,
		"the default shape reads at the heading size")


## The 0.8.8 parity: a rail row IS the sidebar action shape - centered group,
## same inset, no expand and no clip - one scale step down in type.
func test_a_rail_button_takes_the_sidebar_shape():
	var btn := UiWidgets.rail_button("Appearance", ButtonGroup.new(), "\uE138")
	_host.add_child(btn)
	var text := UiWidgets.icon_text_label(btn)
	assert_not_null(text, "the rail row is the icon+text shape")
	if text == null:
		return
	assert_eq(text.size_flags_horizontal & Control.SIZE_EXPAND, 0,
		"the rail row centers its group in the column instead of filling it")
	assert_false(text.clip_text, "a centered rail label keeps its text width")
	assert_eq(text.get_theme_font_size("font_size"), UiTokens.FS_BODY,
		"the section menu reads one scale step below a sidebar action")
	var row := UiWidgets.icon_text_row(btn)
	assert_not_null(row)
	if row != null:
		assert_eq(row.alignment, BoxContainer.ALIGNMENT_CENTER,
			"the rail column centers its rows in both fold modes")


func test_fitting_a_label_column_aligns_the_control_column():
	var host := VBoxContainer.new()
	_host.add_child(host)
	var short := UiWidgets.setting_field("A:", UiWidgets.number_field())
	var long := UiWidgets.setting_field(
		"A label long enough to pass the default column width:", UiWidgets.number_field())
	host.add_child(short)
	host.add_child(long)
	var width := UiWidgets.fit_label_column([short, long])
	assert_gt(width, UiWidgets.LABEL_COLUMN, "the long label widens the shared column")
	assert_lte(width, UiWidgets.LABEL_COLUMN_MAX, "the column is clamped")
	for row in [short, long]:
		var label := row.get_meta(UiWidgets.LABEL_NODE_META) as Label
		assert_eq(label.custom_minimum_size.x, width,
			"every label takes the one measured column")
	await get_tree().process_frame
	assert_eq((short.get_meta(UiWidgets.CONTROL_META) as Control).get_global_rect().position.x,
		(long.get_meta(UiWidgets.CONTROL_META) as Control).get_global_rect().position.x,
		"the controls start at one x")


func test_a_group_card_is_the_raised_surface():
	var body := UiWidgets.group_card(_cards, "Terminal", 180.0)
	var margin := body.get_parent() as MarginContainer
	assert_not_null(margin, "the card pads its body")
	var card := margin.get_parent() as PanelContainer
	assert_not_null(card, "the card is the surface")
	if card != null:
		assert_eq(card.theme_type_variation, UiTheme.RAISED_PANEL)
		assert_eq(card.mouse_filter, Control.MOUSE_FILTER_IGNORE,
			"a card must not eat the wheel from its scroller")
		assert_eq(card.custom_minimum_size.x, 180.0)
	assert_eq(body.get_child_count(), 1, "the title is the body's first row")
	var heading := body.get_child(0) as Label
	assert_not_null(heading)
	if heading != null:
		assert_eq(heading.text, "Terminal")
		assert_eq(heading.theme_type_variation, UiTheme.MUTED_LABEL)
	var plain := UiWidgets.group_card(_cards)
	assert_eq(plain.get_child_count(), 0, "a card without a title has no empty label")


## A turn card is the raised surface with one caption title row and a content
## body the caller fills through the accessor, not a guessed node path.
func test_turn_card_is_the_raised_surface_with_a_title_and_body():
	var card := UiWidgets.turn_card("Turn 1 · Reasoning…")
	assert_eq(card.theme_type_variation, UiTheme.RAISED_PANEL)
	assert_eq(card.mouse_filter, Control.MOUSE_FILTER_IGNORE,
		"a card must not eat the wheel from its scroller")
	var title := UiWidgets.card_title(card)
	assert_not_null(title, "the card carries its title label")
	if title != null:
		assert_eq(title.text, "Turn 1 · Reasoning…")
		assert_eq(title.theme_type_variation, UiTheme.MUTED_LABEL,
			"the caption takes the muted role")
	var content := UiWidgets.card_content(card)
	assert_not_null(content, "the card carries a content body")
	if content != null:
		var child := Label.new()
		content.add_child(child)
		assert_eq(child.get_parent(), content, "content goes in the body")


## A tool chip maps its state to the role pair and names itself for a screen
## reader; the call id is the hover text.
func test_tool_chip_maps_state_to_role_and_names_itself():
	var states := {
		"running": [UiTheme.TOOL_CHIP_RUNNING, UiTheme.ACCENT_LABEL],
		"done": [UiTheme.TOOL_CHIP_DONE, UiTheme.SUCCESS_LABEL],
		"error": [UiTheme.TOOL_CHIP_ERROR, UiTheme.DANGER_LABEL],
	}
	for state in states:
		var chip := UiWidgets.tool_chip("bash", state, "call-7")
		assert_eq(chip.theme_type_variation, states[state][0], "%s chip role" % state)
		assert_eq(chip.accessibility_name, "Tool bash, %s" % state)
		assert_eq(chip.tooltip_text, "call-7", "the tooltip carries the call id")
		var label := chip.find_child("ChipLabel", true, false) as Label
		assert_not_null(label)
		if label != null:
			assert_eq(label.text, "bash", "the visible chip text is the tool name")
			assert_eq(label.theme_type_variation, states[state][1])
	var fallback := UiWidgets.tool_chip("x", "unknown")
	assert_eq(fallback.theme_type_variation, UiTheme.TOOL_CHIP_RUNNING,
		"an unknown state falls back to running")


# ── The master toggle ──────────────────────────────────────────────────

func test_a_master_toggle_disables_its_children_and_dims_labels():
	var btn := UiWidgets.button("Play")
	var le := UiWidgets.text_field("x")
	var lbl := Label.new()
	lbl.text = "Pane transitions:"
	var children: Array = [btn, le, lbl]
	var master := UiWidgets.master_toggle(children, false)
	_host.add_child(master)
	assert_true(btn.disabled, "off disables a child button")
	assert_false(le.editable, "off leaves a child field unreadable-but-visible")
	assert_lt(lbl.modulate.a, 1.0, "an off group's labels dim rather than vanish")
	master.button_pressed = true
	assert_false(btn.disabled)
	assert_true(le.editable)
	assert_eq(lbl.modulate.a, 1.0)


func test_a_master_toggle_recovers_a_rebuilt_child_list():
	var btn := UiWidgets.button("Play")
	var children: Array = [btn]
	var master := UiWidgets.master_toggle(children, false)
	_host.add_child(master)
	var late := UiWidgets.text_field("x")
	children.append(late)
	UiWidgets.reapply_master(master)
	assert_true(btn.disabled, "the stored array is live, so a rebuild is covered")
	assert_false(late.editable, "a row added after construction takes the sweep")
	master.button_pressed = true
	assert_true(late.editable)


# ── The live tree ──────────────────────────────────────────────────────

## A workspace stand-in: `SettingsPanel._add_concept_section` asks for the FFI
## terminal, and nothing else in the panel's construction reaches the workspace.
class MockWorkspace extends Control:
	func get_terminal_for_ffi() -> Node:
		return null


## The gate reads sources; this walk reads the tree a user actually tabs through,
## including nodes a scene file builds and a source scan would miss.
func test_every_button_the_settings_panel_builds_comes_from_the_factory():
	MockAutoloads.setup()
	var ws := MockWorkspace.new()
	add_child_autofree(ws)
	var panel := SettingsPanel.new(ws)
	add_child_autofree(panel)
	await get_tree().process_frame
	var checked := _assert_factory_controls(panel)
	assert_gt(checked, 20, "the walk actually reached the panel's controls")
	MockAutoloads.teardown()


func test_a_button_without_the_stamp_is_a_finding():
	var stray := Button.new()
	_host.add_child(stray)
	assert_false(stray.has_meta(UiWidgets.META),
		"the walk fails a raw button, which is the point of the assertion")


func _assert_factory_controls(root: Node) -> int:
	var seen := 0
	for child in root.get_children():
		if child is Button:
			seen += 1
			assert_true((child as Button).has_meta(UiWidgets.META),
				"%s (%s) is built outside UiWidgets" % [child.name, child.get_class()])
		seen += _assert_factory_controls(child)
	return seen
