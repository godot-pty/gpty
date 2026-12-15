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
## The scan also refuses a hand-written `IconTextRow`/`IconTextGlyph`/
## `IconTextLabel` name (or a `UiWidgets.ICON_TEXT_*` constant) outside this
## file: the composite's named shape belongs to `icon_text_button` alone.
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
## The closed impact-tag vocabulary for Settings rows (GUI-189): `setting_field`
## appends the tag as a muted Label and the tooltip says what it costs in words.
## A row outside this set is a vocabulary leak, not a new resource.
const BADGE_TOOLTIPS := {
	"GPU": "Graphics processor work",
	"VRAM": "Video memory",
	"CPU": "Processor work",
	"Power": "Power draw",
	"Restart": "Needs a restart to apply",
}
## The impact-tag `Label` `setting_field` appended to a row, when it appended
## one. The Settings packer hides these below the compact threshold.
const BADGE_META := &"setting_badge"
## The stable child names of `icon_text_button`'s row. They are deliberately
## different from `Icons.GLYPH_NAME`: `Icons.glyph`/`set_glyph` own the icon-only
## shape, and a composite action is not that shape.
const ICON_TEXT_ROW := &"IconTextRow"
const ICON_TEXT_GLYPH := &"IconTextGlyph"
const ICON_TEXT_LABEL := &"IconTextLabel"
## `radio_group` stamps the unwrapped width of its options here. A flow group
## wraps at narrow widths, so its own minimum width is only the widest option;
## the band packer reads this to decide whether the whole group is a short field.
const RADIO_NATURAL_WIDTH := &"radio_natural_width"
## The stable child names of `turn_card`'s title and content body.
const CARD_TITLE := &"Title"
const CARD_CONTENT := &"Content"

## The one label column every setting row starts at, and the dim a disabled row's
## labels take. The column is a floor, not a ceiling: a label wider than this
## keeps its natural width, and GUI-141 clamps the column per section.
const LABEL_COLUMN := 96.0
const LABEL_COLUMN_MAX := 180.0
const DISABLED_LABEL_ALPHA := 0.55
## The one gap both vertical rails give their buttons: the Settings section menu
## and the sidebar's icon rail space their rows alike, and the sidebar's expanded
## column already used this step (the 0.8.8 rail parity).
const RAIL_SEPARATION := UiTokens.SPACE_SM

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

## A button whose child row draws a Phosphor glyph and a text label: the one
## shape for a sidebar action and a Settings rail row that can fold to icons.
## `text` is the accessible name and is never `Button.text` (a codepoint in
## `text` reaches a screen reader as a raw codepoint). The row's children are
## named separately from `Icons.GLYPH_NAME`, so `Icons.glyph`/`set_glyph` keep
## reading only the icon-only shape. `font_size` sizes both labels: the rail
## reads one step below a sidebar action.
static func icon_text_button(text: String, glyph: String, variation := &"",
		alignment: HorizontalAlignment = HORIZONTAL_ALIGNMENT_CENTER,
		font_size := UiTokens.FS_HEADING) -> Button:
	var btn := button("", "", variation)
	btn.accessibility_name = text
	btn.custom_minimum_size.y = maxf(btn.custom_minimum_size.y, 28.0)
	var row := HBoxContainer.new()
	row.name = ICON_TEXT_ROW
	row.add_theme_constant_override("separation", UiTokens.SPACE_MD)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# Sit the group off the button's border: the stylebox pads only 4 px, and a
	# glyph drawn flush to it reads as touching the edge - visible in the
	# 96-116 px Settings rail, where the sidebar's wider column never showed it.
	row.offset_left = UiTokens.SPACE_MD
	row.offset_right = -UiTokens.SPACE_MD
	row.alignment = (BoxContainer.ALIGNMENT_CENTER
		if alignment == HORIZONTAL_ALIGNMENT_CENTER else BoxContainer.ALIGNMENT_BEGIN)
	btn.add_child(row)
	var glyph_label := Label.new()
	glyph_label.name = ICON_TEXT_GLYPH
	glyph_label.text = glyph
	glyph_label.add_theme_font_override("font", Icons.font_resource)
	glyph_label.add_theme_font_size_override("font_size", font_size)
	glyph_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	glyph_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(glyph_label)
	var text_label := Label.new()
	text_label.name = ICON_TEXT_LABEL
	text_label.text = text
	text_label.add_theme_font_size_override("font_size", font_size)
	text_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	text_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# The centered shape keeps the label's natural width, so the row's own
	# `ALIGNMENT_CENTER` centers glyph and text as one group: a clipped Label
	# drops its text from its minimum size, and an expanding label made the
	# group the row's whole width and pinned the glyph to the left edge (the
	# v0.8.8 regression against v0.8.7's sidebar action). The left-aligned rail
	# row fills and clips, so a long title ellipsizes in place.
	if alignment == HORIZONTAL_ALIGNMENT_CENTER:
		text_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	else:
		text_label.clip_text = true
		text_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		text_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		text_label.horizontal_alignment = alignment
	row.add_child(text_label)
	return btn

## The glyph child of an `icon_text_button`, or null for another button shape.
static func icon_text_glyph(btn: Button) -> Label:
	if btn == null or not is_instance_valid(btn):
		return null
	return btn.get_node_or_null(
		NodePath(str(ICON_TEXT_ROW) + "/" + str(ICON_TEXT_GLYPH))) as Label

## The row child of an `icon_text_button`, or null for another button shape:
## the group's alignment and inset are what the rail-parity claims read.
static func icon_text_row(btn: Button) -> HBoxContainer:
	if btn == null or not is_instance_valid(btn):
		return null
	return btn.get_node_or_null(NodePath(str(ICON_TEXT_ROW))) as HBoxContainer

## The text child of an `icon_text_button`, or null for another button shape.
static func icon_text_label(btn: Button) -> Label:
	if btn == null or not is_instance_valid(btn):
		return null
	return btn.get_node_or_null(
		NodePath(str(ICON_TEXT_ROW) + "/" + str(ICON_TEXT_LABEL))) as Label

## One section row in the Settings rail: a toggle in the caller's `ButtonGroup`,
## named by its own text, and built in the one centered icon+text shape the
## sidebar's action rows use - glyph and words sit centered as a group inside the
## button, so the rail and the sidebar read 1:1 (the 0.8.8 parity; the row folds
## to its glyph without a second construction). The row reads at `FS_BODY`, one
## scale step below a sidebar action, so the section menu does not crowd the
## rail.
static func rail_button(text: String, group: ButtonGroup, glyph := "") -> Button:
	var btn: Button
	if glyph == "":
		btn = button(text)
		btn.clip_text = true
		btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	else:
		btn = icon_text_button(text, glyph, &"", HORIZONTAL_ALIGNMENT_CENTER,
				UiTokens.FS_BODY)
	btn.toggle_mode = true
	btn.button_group = group
	btn.custom_minimum_size.y = 30
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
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
	# A CheckButton left-aligns its text and draws its switch at the right edge
	# of its own rect, so a stretched toggle pins the switch to the row's end.
	# Shrink-wrapping keeps the switch immediately after the text.
	cb.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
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
## construction or a programmatic `set_radio_index`. A positive `columns` lays
## the same radio buttons out in a grid instead of one flow row; five values do
## not fit one line at the design card, and a grid keeps its minimum width to
## two columns rather than the sum of all five.
static func radio_group(labels: PackedStringArray, selected: int,
		on_selected: Callable, columns := 0) -> Container:
	var box: Container
	if columns > 0:
		var grid := GridContainer.new()
		grid.columns = columns
		box = grid
	else:
		box = HFlowContainer.new()
	box.set_meta(META, true)
	box.add_theme_constant_override("h_separation", UiTokens.SPACE_XS)
	box.add_theme_constant_override("v_separation", UiTokens.SPACE_XS)
	box.set_meta(RADIO_BUTTONS, [])
	box.set_meta(RADIO_CALLBACK, on_selected)
	box.set_meta(RADIO_CURRENT, -1)
	box.set_meta(RADIO_NATURAL_WIDTH, 0.0)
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
	# The unwrapped width is what tells the band packer whether this is a short
	# field or a whole-row group; the flow box itself may wrap below it.
	var natural := UiTokens.SPACE_XS * float(maxi(buttons.size() - 1, 0))
	for btn in buttons:
		natural += (btn as Button).get_combined_minimum_size().x
	box.set_meta(RADIO_NATURAL_WIDTH, natural)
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
		# The unselected options are deliberately not Tab stops; the group's
		# arrows select them. Declare that path by its own name (GUI-218): a
		# group option is keyboard-reachable through the group, so it is not
		# the mouse-only case, and the focus audit counts the two apart.
		KeyboardFocus.declare_mouse_only(btn, "")
		KeyboardFocus.declare_group_arrow_only(btn, "" if i == clamped
			else "Radio option: the selected option and the group's arrow keys select it.")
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

## Ink for content that sits directly on the user's title-bar colour
## (GUI-220). A `Button` gets every state ink — its wash is the theme's
## translucent accent over the user's colour, so the ink must stay clear in
## all states — and a glyph `Label` child (the icon buttons paint the
## codepoint into one) gets the same derived ink. Plated children (the pill,
## the agent badge) are never passed here: their surface is themed and
## already graded in `CONTRAST_PAIRS`.
static func bar_ink(target: Control, ink: Color) -> void:
	if target == null or not is_instance_valid(target):
		return
	# theme-ok: the ink is derived per-bar by UiPalette.readable_ink and
	# re-pushed with the bar colour; nothing is pinned to a palette mode.
	if target is Label:
		(target as Label).add_theme_color_override("font_color", ink)  # theme-ok: derived per-bar, re-pushed with the colour (GUI-220)
	if target is Button:
		for item in ["font_color", "font_hover_color", "font_pressed_color",
				"font_focus_color", "font_hover_pressed_color"]:
			(target as Button).add_theme_color_override(item, ink)  # theme-ok: derived per-bar, re-pushed with the colour (GUI-220)
	for child in target.get_children():
		if child is Label:
			(child as Label).add_theme_color_override("font_color", ink)  # theme-ok: derived per-bar, re-pushed with the colour (GUI-220)

## The measured text width of a label, using the font and size it resolves now.
## Used by `fit_label_column` and the Settings rail; it reads `text`, so a
## `clip_text` label still measures the words it would draw.
static func label_text_width(label: Label) -> float:
	if label == null or not is_instance_valid(label):
		return 0.0
	var font := label.get_theme_font("font")
	if font == null:
		return 0.0
	return font.get_string_size(label.text, HORIZONTAL_ALIGNMENT_LEFT, -1,
		label.get_theme_font_size("font_size")).x

## Give one setting label the section's shared column width. Clipping is the
## fallback for a label wider than the clamp; the full text stays readable on
## hover.
static func apply_label_column(label: Label, width: float) -> void:
	if label == null or not is_instance_valid(label):
		return
	label.custom_minimum_size.x = width
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.tooltip_text = label.text if label_text_width(label) > width + 0.5 else ""

## The one label column for a group of `setting_field` rows: the widest label,
## clamped to `[LABEL_COLUMN, max_width]`, applied to every row so the control
## column starts at one x. Returns the width. The packer passes `LABEL_COLUMN`
## as the ceiling at compact widths, where the widest label's own column would
## leave too little room for the control.
static func fit_label_column(rows: Array, max_width := LABEL_COLUMN_MAX) -> float:
	var widest := LABEL_COLUMN
	for row in rows:
		if row == null or not is_instance_valid(row):
			continue
		var label := row.get_meta(LABEL_NODE_META, null) as Label
		if label != null and is_instance_valid(label):
			widest = maxf(widest, label_text_width(label))
	var width := clampf(widest, LABEL_COLUMN, max_width)
	for row in rows:
		if row == null or not is_instance_valid(row):
			continue
		var label := row.get_meta(LABEL_NODE_META, null) as Label
		if label != null and is_instance_valid(label):
			apply_label_column(label, width)
	return width

## The unwrapped width a control wants when nothing forces it to wrap. A plain
## control answers its combined minimum; a radio group answers its stamped
## natural width (its flow box only reports the widest option); an HBox answers
## the sum of its children plus separations, so a composite field that wraps a
## radio group is measured by the whole group rather than by its first row.
## The band packer uses this to decide whether a field can share a band.
static func natural_width(control: Control) -> float:
	if control == null or not is_instance_valid(control):
		return 0.0
	var stamped := float(control.get_meta(RADIO_NATURAL_WIDTH, -1.0))
	if stamped >= 0.0:
		return maxf(stamped, control.custom_minimum_size.x)
	var natural := maxf(control.custom_minimum_size.x,
		control.get_combined_minimum_size().x)
	if control is HBoxContainer:
		var total := 0.0
		var count := 0
		for child in control.get_children():
			if child is Control and (child as Control).visible:
				total += natural_width(child as Control)
				count += 1
		if count > 1:
			total += float((control as HBoxContainer).get_theme_constant("separation")) * float(count - 1)
		natural = maxf(natural, total)
	return natural

## The direct children of `parent` that are `setting_field` rows. A pane card's
## content is a plain VBox, so this is how its deferred column fit finds them.
static func setting_rows(parent: Node) -> Array:
	var rows: Array = []
	if parent == null or not is_instance_valid(parent):
		return rows
	for child in parent.get_children():
		if child.has_meta(LABEL_NODE_META):
			rows.append(child)
	return rows

## One settings row: a label in the shared column, the control filling the rest.
## The three metas are what GUI-166's search reads, so a keyword search needs no
## label-text parsing. `wide` records the row's intent for the band packer
## (GUI-141); the packer still measures a short field before pairing it.
static func setting_field(label: String, control: Control, wide := false, badge := "") -> HBoxContainer:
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
	if badge != "":
		# The impact tag rides at the row's right edge: the control keeps its
		# expand flag, so the tag never widens the card. Its tooltip spells the
		# abbreviations out (`BADGE_TOOLTIPS`, GUI-189). A clipped label would
		# report a ~0 minimum and collapse to a sliver in a shrink-end slot,
		# so the tag keeps its natural width and `_apply_band_compact` hides
		# the row tags below the compact threshold (a clipped tag ellipsize
		# proved invisible here, measured 2026-12-07).
		var tag := Label.new()
		tag.name = "ImpactTag"
		tag.text = badge
		tag.theme_type_variation = UiTheme.MUTED_LABEL
		# The tooltip is the whole point, so the label must take the mouse:
		# `Label` defaults to IGNORE and the tooltip lookup would skip it.
		tag.mouse_filter = Control.MOUSE_FILTER_STOP
		tag.size_flags_horizontal = Control.SIZE_SHRINK_END
		var words := PackedStringArray()
		for part in badge.split(" · "):
			words.append(str(BADGE_TOOLTIPS.get(part, part)))
		tag.tooltip_text = ", ".join(words)
		row.set_meta(BADGE_META, tag)
		row.add_child(tag)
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

## One turn card: the `RAISED_PANEL` surface with a single caption title row
## and the content body a caller fills (GUI-203). Returns the card; read the
## mutable title and the body through `card_title`/`card_content` rather than
## a hard-coded node path.
static func turn_card(title: String) -> PanelContainer:
	var card := PanelContainer.new()
	card.set_meta(META, true)
	card.theme_type_variation = UiTheme.RAISED_PANEL
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var body := VBoxContainer.new()
	body.name = &"Body"
	body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.add_theme_constant_override("separation", UiTokens.SPACE_SM)
	card.add_child(body)

	var title_row := HBoxContainer.new()
	title_row.name = &"TitleRow"
	title_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.add_child(title_row)
	var heading := section_header(title, UiTokens.FS_CAPTION)
	heading.name = CARD_TITLE
	heading.theme_type_variation = UiTheme.MUTED_LABEL
	heading.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_row.add_child(heading)

	var content := VBoxContainer.new()
	content.name = CARD_CONTENT
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.add_theme_constant_override("separation", UiTokens.SPACE_SM)
	body.add_child(content)
	return card

## The title `Label` of a `turn_card` (null for a card not built by it).
static func card_title(card: PanelContainer) -> Label:
	if card == null:
		return null
	return card.find_child(String(CARD_TITLE), true, false) as Label

## The content body of a `turn_card`; children added here follow the title row.
static func card_content(card: PanelContainer) -> VBoxContainer:
	if card == null:
		return null
	return card.find_child(String(CARD_CONTENT), true, false) as VBoxContainer

## One tool-call chip: the tool's name with its state carried by the role
## colour (ACCENT running, SUCCESS done, DANGER error), the accessible name
## `"Tool <name>, <state>"` and the call id as the tooltip when given.
static func tool_chip(tool_name: String, state: String, call_id := "") -> PanelContainer:
	var chip_state := state if state in ["running", "done", "error"] else "running"
	var chip := PanelContainer.new()
	chip.set_meta(META, true)
	chip.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	# PASS: a chip never eats a pane click or wheel, but the pointer can still
	# resolve its tooltip.
	chip.mouse_filter = Control.MOUSE_FILTER_PASS

	var label := Label.new()
	label.name = &"ChipLabel"
	label.text = tool_name
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	match chip_state:
		"done":
			chip.theme_type_variation = UiTheme.TOOL_CHIP_DONE
			label.theme_type_variation = UiTheme.SUCCESS_LABEL
		"error":
			chip.theme_type_variation = UiTheme.TOOL_CHIP_ERROR
			label.theme_type_variation = UiTheme.DANGER_LABEL
		_:
			chip.theme_type_variation = UiTheme.TOOL_CHIP_RUNNING
			label.theme_type_variation = UiTheme.ACCENT_LABEL
	chip.add_child(label)

	chip.accessibility_name = "Tool %s, %s" % [tool_name, chip_state]
	if call_id != "":
		chip.tooltip_text = call_id
	return chip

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
