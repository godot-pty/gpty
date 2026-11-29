class_name UiWidgets
extends RefCounted
## The one constructor set for the app's interactive controls.
##
## Before this module every surface built its own `Button.new()` and styled it
## locally, which is how the sidebar, the Settings rail and the pane chrome
## ended up disagreeing about what a button looks like (v0.8.8 audit, GUI-139).
## Construction belongs here; *appearance* belongs to `UiTheme`, which owns the
## one `Theme` the app runs on. A builder therefore sets structure (node type,
## text, focus policy, size floor, accessible name) and the theme supplies the
## stylebox and colours, so a palette switch reaches every control built here.
##
## `scripts/check-ui-widgets` (run by `scripts/ci-check` and the CI static job)
## fails a raw `Button.new()`, `OptionButton.new()`, `CheckBox.new()`,
## `CheckButton.new()`, `LineEdit.new()`, `SpinBox.new()`, `TextEdit.new()`,
## `ScrollContainer.new()` or `ColorPickerButton.new()` anywhere under
## `godot/scenes/` unless the line carries `# widgets-ok: <why>`. Every control
## built here stamps `META`, which is what the scene-tree walk in
## `test_ui_widgets.gd` checks: a subclass that cannot be seen by the
## constructor scan (today: `SchemePicker`) stamps itself in its `_init`.
##
## `Label` and the plain containers (`VBoxContainer`, `HBoxContainer`,
## `GridContainer`, `MarginContainer`, `PanelContainer`, `HSeparator`,
## `CenterContainer`) stay raw: they are presentation, not interactive controls.
##
## No builder caches a palette colour: the chrome mode switches at runtime, and
## a colour copied here would keep the mode the control was built under (the
## rule `scripts/check-theme-tokens` enforces).

## The stamp every control built through this factory carries.
const META := &"ui_widgets"

## The row metas `setting_field` stamps, and the radio/master group metas. They
## are `StringName`s because a meta key is looked up on every settings rebuild.
const LABEL_META := &"setting_label"
const CONTROL_META := &"setting_control"
const LABEL_NODE_META := &"setting_label_node"
const WIDE_META := &"setting_wide"
const RADIO_BUTTONS := &"radio_buttons"
const RADIO_CURRENT := &"radio_current"
const RADIO_CALLBACK := &"radio_on_selected"
const RADIO_SYNCING := &"radio_syncing"
const MASTER_CHILDREN := &"master_children"

## The label column every setting row starts at, and the dim a disabled row's
## labels take. The column is a floor, not a ceiling: a label wider than this
## keeps its natural width, and GUI-141 clamps the column per section.
const LABEL_COLUMN := 96.0
const DISABLED_LABEL_ALPHA := 0.55

# --- Buttons -----------------------------------------------------------------

## The one text button. `icon` makes it an icon-only control, in which case
## `text` is its accessible name and never its label (a private-use codepoint in
## `Button.text` reaches a screen reader as a raw codepoint - see `Icons`).
## `variation` is a `UiTheme` type variation (`UiTheme.SELECTED_ROW`, for
## example) for a text button; an icon button takes `UiTheme.ICON_BUTTON`.
static func button(text := "", icon := "", variation := &"") -> Button:
	var btn := Button.new()
	btn.set_meta(META, true)
	if icon != "":
		style_icon_button(btn, icon, text)
		return btn
	btn.text = text
	if variation != &"":
		btn.theme_type_variation = variation
	return btn

## An icon-only button with a tinted glyph. `tint` is a `Label` variation
## (`UiTheme.ACCENT_LABEL`): a Button's own font colours cannot reach the child
## Label that draws the codepoint.
static func icon_button(icon: String, accessible_name: String, tint := &"") -> Button:
	var btn := button(accessible_name, icon)
	style_icon_button(btn, icon, accessible_name, tint)
	return btn

## The body that used to live in `Icons.icon_button`, which now delegates here.
## It styles an existing button so a caller that already holds one (a scene, a
## test) can take the same treatment; `icon_button`/`button` are the
## constructors. The Label is fully set up before it enters the tree, because an
## element's exposed name is the snapshot taken when it is created.
static func style_icon_button(btn: Button, icon: String, accessible_name: String,
		tint := &"") -> void:
	btn.set_meta(META, true)
	btn.text = ""
	btn.theme_type_variation = UiTheme.ICON_BUTTON
	btn.custom_minimum_size.x = maxf(btn.custom_minimum_size.x, UiTokens.BUTTON_MIN_WIDTH)
	btn.accessibility_name = accessible_name
	var label := Icons._labeled_glyph(btn)
	if label != null:
		Icons._fill(label, icon, accessible_name, tint)
		return
	label = Icons._new_glyph_label()
	Icons._fill(label, icon, accessible_name, tint)
	btn.add_child(label)

## One section row in the Settings rail: a toggle in the caller's `ButtonGroup`,
## ellipsized so a long title cannot widen the rail, and named by its own text.
static func rail_button(text: String, group: ButtonGroup) -> Button:
	var btn := button(text)
	btn.toggle_mode = true
	btn.button_group = group
	btn.custom_minimum_size.y = 30
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.clip_text = true
	btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	btn.accessibility_name = text
	btn.tooltip_text = text
	return btn

# --- Choices -----------------------------------------------------------------

## A yes/no row. `CheckButton` everywhere: `CheckBox` draws its box on the left
## of the label and reads as a list item, while a row's own label already names
## the switch, and the two spellings made Settings look like two forms (GUI-140).
static func toggle(text := "", pressed := false) -> CheckButton:
	var cb := CheckButton.new()
	cb.set_meta(META, true)
	cb.text = text
	cb.button_pressed = pressed
	return cb

## A dropdown. Only for a list longer than four or a numeric preset: a 2-4 choice
## enum belongs in `radio_group`, where every value is visible at once.
## An entry is a `String` label or `{"label": String, "id": Variant}`; an `id`
## becomes the item's metadata, which is what a caller maps back to a setting.
static func option(labels: Array = [], selected := 0) -> OptionButton:
	var opt := OptionButton.new()
	opt.set_meta(META, true)
	for i in labels.size():
		var entry = labels[i]
		if entry is Dictionary:
			opt.add_item(str(entry.get("label", "")))
			if entry.has("id"):
				opt.set_item_metadata(i, entry["id"])
		else:
			opt.add_item(str(entry))
	opt.selected = clampi(selected, 0, maxi(opt.item_count - 1, 0))
	return opt

## A horizontal radio group: one Tab stop, arrow keys move selection with it, and
## every value is on screen. A dropdown hid the two or three values a user was
## choosing between (GUI-139), and a group whose options are all `FOCUS_ALL`
## costs one Tab press per option.
##
## Exactly one option (the selected one) is `FOCUS_ALL`, so Tab enters and leaves
## the group once and the arrows are handled in `gui_input` (a `FOCUS_NONE`
## control is not a focus target, so `focus_neighbor_*` cannot walk them).
## `on_selected` fires on an arrow or pointer selection, never during
## construction or a programmatic `set_radio_index`.
static func radio_group(labels: PackedStringArray, selected: int,
		on_selected: Callable) -> HBoxContainer:
	var box := HBoxContainer.new()
	box.set_meta(META, true)
	box.add_theme_constant_override("separation", UiTokens.SPACE_XS)
	box.set_meta(RADIO_BUTTONS, [])
	box.set_meta(RADIO_CALLBACK, on_selected)
	box.set_meta(RADIO_CURRENT, -1)
	if labels.is_empty():
		return box
	var group := ButtonGroup.new()
	group.allow_unpress = false
	var clamped := clampi(selected, 0, labels.size() - 1)
	var buttons: Array = []
	for i in labels.size():
		var btn := button(labels[i])
		btn.toggle_mode = true
		btn.button_group = group
		btn.accessibility_name = labels[i]
		btn.set_meta(&"radio_index", i)
		btn.focus_mode = Control.FOCUS_ALL if i == clamped else Control.FOCUS_NONE
		box.add_child(btn)
		buttons.append(btn)
		btn.pressed.connect(_on_radio_pressed.bind(box, i))
		btn.focus_entered.connect(_on_radio_focus.bind(box, i))
		btn.gui_input.connect(_on_radio_gui_input.bind(box, i))
	box.set_meta(RADIO_BUTTONS, buttons)
	box.set_meta(RADIO_CURRENT, clamped)
	# The selection is applied after every option exists: a ButtonGroup with
	# `allow_unpress = false` would otherwise press the first one on its own.
	_select_radio(box, clamped, false)
	return box

## The option a radio group currently selects, `-1` for an empty group.
static func radio_index(group: Control) -> int:
	return int(group.get_meta(RADIO_CURRENT, -1))

## Move a radio group's selection without announcing it: the row's sync path
## (a reset, a chord that changed the setting elsewhere) restores a value the
## user did not choose.
static func set_radio_index(group: Control, index: int) -> void:
	_select_radio(group, index, false)

## Arrow-key and test entry point: move the selection by `delta` with wrap. A
## move that lands where it started (a one-option group, or `delta` a multiple of
## the count) is not a choice, so it announces nothing.
static func radio_step(group: Control, delta: int) -> void:
	var buttons: Array = group.get_meta(RADIO_BUTTONS, [])
	if buttons.is_empty():
		return
	var from := maxi(radio_index(group), 0)
	var next := posmod(from + delta, buttons.size())
	if next == from:
		_focus_radio(group, from)
		return
	_select_radio(group, next, true)

static func _on_radio_pressed(group: Control, index: int) -> void:
	if bool(group.get_meta(RADIO_SYNCING, false)):
		return
	if radio_index(group) == index:
		# Re-clicking the current option is not a change; keep the Tab stop on it.
		_focus_radio(group, index)
		return
	_select_radio(group, index, true)

static func _on_radio_focus(group: Control, index: int) -> void:
	if bool(group.get_meta(RADIO_SYNCING, false)):
		return
	if radio_index(group) != index:
		_select_radio(group, index, true)

static func _on_radio_gui_input(event: InputEvent, group: Control, index: int) -> void:
	if event is not InputEventKey or not event.pressed:
		return
	var delta := 0
	if event.is_action("ui_right") or event.is_action("ui_down"):
		delta = 1
	elif event.is_action("ui_left") or event.is_action("ui_up"):
		delta = -1
	if delta == 0:
		return
	group.accept_event()
	var buttons: Array = group.get_meta(RADIO_BUTTONS, [])
	if index >= buttons.size():
		return
	_select_radio(group, posmod(index + delta, buttons.size()), true)

## The single place a radio group's selection changes. The guard exists because
## `grab_focus` re-enters through `focus_entered`, and a second call would emit
## `on_selected` twice for one arrow press.
static func _select_radio(group: Control, index: int, emit: bool) -> void:
	var buttons: Array = group.get_meta(RADIO_BUTTONS, [])
	if buttons.is_empty():
		return
	var clamped := clampi(index, 0, buttons.size() - 1)
	var held := _group_holds_focus(group)
	group.set_meta(RADIO_SYNCING, true)
	for i in buttons.size():
		var btn := buttons[i] as Button
		btn.button_pressed = i == clamped
		btn.focus_mode = Control.FOCUS_ALL if i == clamped else Control.FOCUS_NONE
	group.set_meta(RADIO_CURRENT, clamped)
	if held:
		_focus_radio(group, clamped)
	group.set_meta(RADIO_SYNCING, false)
	if emit:
		var callback: Callable = group.get_meta(RADIO_CALLBACK, Callable())
		if callback.is_valid():
			callback.call(clamped)

static func _focus_radio(group: Control, index: int) -> void:
	var buttons: Array = group.get_meta(RADIO_BUTTONS, [])
	if index >= buttons.size():
		return
	var btn := buttons[index] as Button
	if btn.is_inside_tree():
		btn.grab_focus()

static func _group_holds_focus(group: Control) -> bool:
	for child in group.get_meta(RADIO_BUTTONS, []):
		if (child as Control).has_focus():
			return true
	return false

# --- Composite rows ----------------------------------------------------------

## The master switch of a settings group: one `CheckButton` that owns the
## disabled sweep and the dimmed labels of everything below it, so a section
## with an "Off" buried in a dropdown (GUI-142's Motion and Effects) reads as
## one control with children instead of six peers.
static func master_toggle(children: Array, pressed := true) -> CheckButton:
	var cb := toggle("", pressed)
	cb.set_meta(MASTER_CHILDREN, children)
	cb.toggled.connect(func(_on: bool): _apply_master(cb))
	_apply_master(cb)
	return cb

## Re-run a master's sweep after its children were rebuilt (the reactive-effects
## table regrows its rows on every concept change).
static func reapply_master(master: CheckButton) -> void:
	_apply_master(master)

static func _apply_master(master: CheckButton) -> void:
	var children: Array = master.get_meta(MASTER_CHILDREN, [])
	var on := master.button_pressed
	for child in children:
		if child is Node:
			_set_enabled(child as Node, on)

static func _set_enabled(node: Node, on: bool) -> void:
	if node is Label:
		(node as Label).modulate.a = 1.0 if on else DISABLED_LABEL_ALPHA
	if node is BaseButton:
		(node as BaseButton).disabled = not on
	elif node is LineEdit or node is TextEdit or node is SpinBox:
		node.set("editable", on)
	for child in node.get_children():
		_set_enabled(child, on)

## One settings row: a label in the shared column, the control filling the rest.
## The three metas are what GUI-166's search reads, so a keyword search needs no
## label-text parsing. `wide` records the row's intent for the band packer
## (GUI-141); until that lands every row is one per line.
static func setting_field(label: String, control: Control, wide := false) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.set_meta(META, true)
	row.add_theme_constant_override("separation", UiTokens.SPACE_MD)
	var lbl := Label.new()
	lbl.text = label
	lbl.custom_minimum_size.x = LABEL_COLUMN
	row.set_meta(LABEL_META, label)
	row.set_meta(CONTROL_META, control)
	row.set_meta(LABEL_NODE_META, lbl)
	row.set_meta(WIDE_META, wide)
	row.add_child(lbl)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(control)
	return row

## One bordered group card: the `RAISED_PANEL` surface the Getting Started
## guide's groups already use, so a card is one treatment rather than a
## per-site `PanelContainer` plus hand-set margins (GUI-140/145).
## Returns the body a caller fills; the card is added to `parent`.
static func group_card(parent: Container, title := "", min_width := 0.0) -> VBoxContainer:
	var card := PanelContainer.new()
	card.theme_type_variation = UiTheme.RAISED_PANEL
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# Informational only: a card that ate the wheel would stop the scroll
	# container it lives in.
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if min_width > 0.0:
		card.custom_minimum_size.x = min_width
	parent.add_child(card)

	var margin := MarginContainer.new()
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	UiTheme.margins(margin, UiTokens.SPACE_LG)
	card.add_child(margin)

	var body := VBoxContainer.new()
	body.set_meta(META, true)
	body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.add_theme_constant_override("separation", UiTokens.SPACE_MD)
	margin.add_child(body)
	if title != "":
		# `FS_CAPTION` in the muted role is the heading the Getting Started
		# groups already draw; the card keeps that so the conversion moves no
		# approved pixels.
		var heading := section_header(title, UiTokens.FS_CAPTION)
		heading.theme_type_variation = UiTheme.MUTED_LABEL
		body.add_child(heading)
	return body

## A group's title inside a card or a section.
static func section_header(text: String, size := UiTokens.FS_BODY) -> Label:
	var lbl := Label.new()
	lbl.text = text
	lbl.add_theme_font_size_override("font_size", size)
	return lbl

# --- Fields and surfaces -----------------------------------------------------

## A single-line text field.
static func text_field(text := "", placeholder := "") -> LineEdit:
	var le := LineEdit.new()
	le.set_meta(META, true)
	le.text = text
	le.placeholder_text = placeholder
	return le

## A numeric field with its range, step and unit.
static func number_field(value := 0.0, min_value := 0.0, max_value := 100.0,
		step := 1.0, suffix := "") -> SpinBox:
	var spin := SpinBox.new()
	spin.set_meta(META, true)
	spin.min_value = min_value
	spin.max_value = max_value
	spin.step = step
	spin.suffix = suffix
	spin.value = value
	return spin

## A multi-line text surface. `min_height` is the floor a caller wants when a
## one-line box would look empty.
static func text_area(min_height := 0.0) -> TextEdit:
	var te := TextEdit.new()
	te.set_meta(META, true)
	if min_height > 0.0:
		te.custom_minimum_size.y = min_height
	return te

## A scrolling region. Horizontal scrolling is off unless asked for: a chrome
## surface that can slide sideways is almost always a width bug (GUI-140).
static func scroll_area(horizontal := false) -> ScrollContainer:
	var sc := ScrollContainer.new()
	sc.set_meta(META, true)
	sc.horizontal_scroll_mode = (
		ScrollContainer.SCROLL_MODE_AUTO if horizontal
		else ScrollContainer.SCROLL_MODE_DISABLED)
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	return sc

## The one colour picker construction.
static func color_picker(color := Color.WHITE) -> ColorPickerButton:
	var btn := ColorPickerButton.new()
	btn.set_meta(META, true)
	btn.color = color
	return btn
