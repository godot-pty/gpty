class_name UiTheme
## The one Theme the app runs on, built from `UiPalette` and `UiTokens`, so a
## token is the only place a chrome colour or size is chosen.
##
## Applied on the `Workspace` scene root (`workspace.gd`) and rebuilt whenever
## the palette switches: every pane, overlay, popup and dialog is its
## descendant, and a `Window` inherits a theme from its parent Control (verified
## on 4.7.2), so nothing carries a second copy. Values are built here rather
## than stored in a `.tres` because a resource cannot read the palette — a
## `.tres` would be the second source of truth this module exists to remove.
##
## Stock Godot chrome is 60% opaque (`Color(0.1, 0.1, 0.1, 0.6)`) and 16 px, so
## the sidebars and the Settings cards showed the pane content behind them and
## the "built-in" text was larger than the app's own. Both are settled here.
##
## Content margins are set explicitly wherever the stock stylebox carried them:
## a `StyleBoxFlat` with no content margin collapses the control onto its text.

## Type-variation roles. A widget that needs a colour its type's default does
## not carry names one of these instead of pinning a token in an override, so
## the widget follows a palette switch through the theme.
const MUTED_LABEL := &"MutedLabel"
const DANGER_LABEL := &"DangerLabel"
const WARNING_LABEL := &"WarningLabel"
const SUCCESS_LABEL := &"SuccessLabel"
## A link-style button: the sidebar's active row and its accent glyphs.
const ACCENT_BUTTON := &"AccentButton"
## An icon-only Button: the glyph alone at rest, an accent-tinted hover/pressed
## and the keyboard focus ring. Text buttons keep the filled `Button` base.
## Applied by `Icons.icon_button`; a glyph that changes at runtime swaps its
## codepoint, never the variation.
const ICON_BUTTON := &"IconButton"
## A glyph in the accent colour: a Button's own font colours cannot reach the
## child `Label` that draws an icon-button glyph.
const ACCENT_LABEL := &"AccentLabel"
## The keyboard cursor of a list whose focus stays in one field (the command
## palette): a filled accent wash with a 2 px accent leading edge. Not
## `ACCENT_BUTTON`: that role means "this is the current item" (the sidebar's
## active row), and a cursor is not a state a row owns.
const SELECTED_ROW := &"SelectedRow"
## An opaque raised surface for a control that floats over the terminal grid
## (the search strip, its results list): the theme's `PanelContainer` base is
## opaque but carries no padding, and a `ScrollContainer` has no panel of its
## own, so live terminal text read through both.
const RAISED_PANEL := &"RaisedPanel"
## Tool-call chips (`UiWidgets.tool_chip`): the role colour is the border and
## ink while the plate stays `SURFACE_RAISED`, the surface the palette's
## contrast pairs grade every role against.
const TOOL_CHIP_RUNNING := &"ToolChipRunning"
const TOOL_CHIP_DONE := &"ToolChipDone"
const TOOL_CHIP_ERROR := &"ToolChipError"
## A toast's surface. The level is a 3 px leading edge plus the border, so
## severity does not rest on the label's ink alone.
const TOAST_PANEL := &"ToastPanel"
const TOAST_WARN_PANEL := &"ToastWarnPanel"
const TOAST_ERROR_PANEL := &"ToastErrorPanel"
## A floating surface's contact shadow. One light direction for every card:
## down-right, 8 px, from the palette's SHADOW token. A `StyleBoxFlat` shadow
## is one draw item; no blur shader.
const FLOATING_PANEL := &"FloatingPanel"
## The titlebar's workspace pill: the raised surface with no border and no
## shadow (it sits on the bar, not above the page).
const PILL := &"Pill"
const ELEVATION_SHADOW_SIZE := 8
const ELEVATION_SHADOW_OFFSET := Vector2(2, 4)

static func build() -> Theme:
	var p := UiPalette.active()
	var t := Theme.new()
	t.default_font_size = UiTokens.FS_SMALL

	# --- Text -----------------------------------------------------------------
	t.set_font_size("font_size", "Label", UiTokens.FS_SMALL)
	t.set_color("font_color", "Label", p.TEXT)

	for item in ["normal_font_size", "mono_font_size", "bold_font_size", "italics_font_size", "bold_italics_font_size"]:
		t.set_font_size(item, "RichTextLabel", UiTokens.FS_SMALL)
	# `[code]` reads this family, not `mono_font_size` alone; without it every
	# fence and inline code renders in the proportional UI font.
	var mono := SystemFont.new()
	mono.font_names = PackedStringArray([
		"monospace", "DejaVu Sans Mono", "Liberation Mono", "Menlo", "Consolas"])
	mono.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
	t.set_font("mono_font", "RichTextLabel", mono)
	t.set_color("default_color", "RichTextLabel", p.TEXT)
	t.set_color("selection_color", "RichTextLabel", p.SELECTION)

	t.set_font_size("font_size", "TooltipLabel", UiTokens.FS_CAPTION)
	t.set_color("font_color", "TooltipLabel", p.TEXT)
	t.set_stylebox("panel", "TooltipPanel", _padded(_flat(p.SURFACE_RAISED, p.BORDER, 1), UiTokens.SPACE_MD))

	# --- Buttons --------------------------------------------------------------
	t.set_font_size("font_size", "Button", UiTokens.FS_SMALL)
	t.set_color("font_color", "Button", p.TEXT)
	t.set_color("font_hover_color", "Button", p.ACCENT_HOVER)
	t.set_color("font_pressed_color", "Button", p.ACCENT)
	t.set_color("font_focus_color", "Button", p.TEXT)
	t.set_color("font_disabled_color", "Button", p.TEXT_DISABLED)
	# `hover_pressed` is the held-toggle state; left unset it resolves Godot's
	# default Button box and white ink, invisible on a light surface (GUI-226).
	# It is answered here and not added to `_button_states()` so the CheckBox
	# comment below (a filled hover-pressed box would shift its label) stays.
	t.set_color("font_hover_pressed_color", "Button", p.ACCENT_HOVER)
	for state in _button_states():
		t.set_stylebox(state, "Button", _button_box(state))
	for state in ["hover_pressed", "hover_pressed_mirrored"]:
		t.set_stylebox(state, "Button", _button_box("pressed"))

	# CheckBox/CheckButton fall back to Button's type for any item they don't
	# define, so their styleboxes are emptied explicitly: a checkbox keeps its
	# glyph, not a filled button behind it.
	for type in ["CheckBox", "CheckButton"]:
		t.set_font_size("font_size", type, UiTokens.FS_SMALL)
		t.set_color("font_color", type, p.TEXT)
		t.set_color("font_hover_color", type, p.ACCENT_HOVER)
		t.set_color("font_pressed_color", type, p.TEXT)
		t.set_color("font_disabled_color", type, p.TEXT_DISABLED)
		for state in _button_states():
			t.set_stylebox(state, type, StyleBoxEmpty.new())
		# `hover_pressed` is deliberately not in `_button_states()` (it would
		# give every Button a filled hover-pressed surface), so the checked+
		# hovered toggle must be emptied here: it otherwise resolves Godot's
		# default Button box, whose content margins shift the left-aligned
		# label under the pointer while the switch stays put.
		for state in ["hover_pressed", "hover_pressed_mirrored"]:
			t.set_stylebox(state, type, StyleBoxEmpty.new())
		t.set_color("font_hover_pressed_color", type, p.ACCENT_HOVER)

	# An OptionButton keeps Button's look but reserves room for its arrow; the
	# stock box carries 8 px of right content margin for exactly that.
	for state in _button_states():
		var box := _button_box(state)
		box.content_margin_right = UiTokens.SPACE_LG
		t.set_stylebox(state, "OptionButton", box)
	for state in ["hover_pressed", "hover_pressed_mirrored"]:
		var hp := _button_box("pressed")
		hp.content_margin_right = UiTokens.SPACE_LG
		t.set_stylebox(state, "OptionButton", hp)

	# --- Inputs ---------------------------------------------------------------
	t.set_font_size("font_size", "LineEdit", UiTokens.FS_SMALL)
	t.set_color("font_color", "LineEdit", p.TEXT)
	t.set_color("font_placeholder_color", "LineEdit", p.TEXT_MUTED)
	t.set_color("font_selected_color", "LineEdit", p.TEXT)
	# Read-only content is content: a path or a review text the user must read is
	# not a disabled control, so it keeps the primary ink.
	t.set_color("font_uneditable_color", "LineEdit", p.TEXT)
	t.set_color("caret_color", "LineEdit", p.ACCENT)
	t.set_color("selection_color", "LineEdit", p.SELECTION)
	t.set_stylebox("normal", "LineEdit", _padded(_flat(p.SURFACE_RAISED, p.BORDER, 1), UiTokens.SPACE_SM))
	t.set_stylebox("focus", "LineEdit", _padded(_flat(p.SURFACE_RAISED, p.ACCENT, 1), UiTokens.SPACE_SM))
	t.set_stylebox("read_only", "LineEdit", _padded(_flat(p.SURFACE, p.BORDER, 1), UiTokens.SPACE_SM))

	# TextEdit's items are inherited by CodeEdit.
	t.set_font_size("font_size", "TextEdit", UiTokens.FS_SMALL)
	t.set_color("font_color", "TextEdit", p.TEXT)
	t.set_color("font_readonly_color", "TextEdit", p.TEXT)
	t.set_color("font_selected_color", "TextEdit", p.TEXT)
	t.set_color("caret_color", "TextEdit", p.ACCENT)
	t.set_color("selection_color", "TextEdit", p.SELECTION)
	t.set_stylebox("normal", "TextEdit", _padded(_flat(p.BG, p.BORDER, 1), UiTokens.SPACE_SM))
	t.set_stylebox("focus", "TextEdit", _padded(_flat(p.BG, p.ACCENT, 1), UiTokens.SPACE_SM))
	t.set_stylebox("read_only", "TextEdit", _padded(_flat(p.SURFACE, p.BORDER, 1), UiTokens.SPACE_SM))

	# --- Menus ----------------------------------------------------------------
	t.set_font_size("font_size", "PopupMenu", UiTokens.FS_SMALL)
	t.set_color("font_color", "PopupMenu", p.TEXT)
	t.set_color("font_hover_color", "PopupMenu", p.TEXT)
	t.set_color("font_disabled_color", "PopupMenu", p.TEXT_DISABLED)
	t.set_color("font_accelerator_color", "PopupMenu", p.TEXT_MUTED)
	t.set_stylebox("panel", "PopupMenu", _padded(_flat(p.SURFACE, p.BORDER, 1), UiTokens.SPACE_MD))
	t.set_stylebox("hover", "PopupMenu", _padded(_flat(p.ACCENT.lerp(p.SURFACE, 0.75)), UiTokens.SPACE_MD))
	var line := StyleBoxLine.new()
	line.color = p.BORDER
	line.thickness = 1
	t.set_stylebox("separator", "PopupMenu", line)

	# --- Surfaces -------------------------------------------------------------
	for type in ["Panel", "PanelContainer", "PopupPanel"]:
		t.set_stylebox("panel", type, _flat(p.SURFACE, p.BORDER, 1))

	# Floating cards. A control that floats over the terminal grid (the search
	# strip, its results list) needs an opaque, padded surface; the base
	# `PanelContainer` box above is opaque but has no content margin, so its
	# child text sits on the border.
	t.set_type_variation(RAISED_PANEL, "PanelContainer")
	t.set_stylebox("panel", RAISED_PANEL,
		_padded(_flat(p.SURFACE_RAISED, p.BORDER, 1), UiTokens.SPACE_SM))
	for role in [[TOOL_CHIP_RUNNING, p.ACCENT], [TOOL_CHIP_DONE, p.SUCCESS],
			[TOOL_CHIP_ERROR, p.DANGER]]:
		t.set_type_variation(role[0], "PanelContainer")
		t.set_stylebox("panel", role[0],
			_padded(_flat(p.SURFACE_RAISED, role[1], 1), UiTokens.SPACE_SM))

	# The titlebar's workspace pill: the raised surface, no border, no shadow.
	# It sits on the bar, not above the page, so it gets no elevation and no
	# outline; the padding keeps the name off the pill's edges.
	t.set_type_variation(PILL, "PanelContainer")
	t.set_stylebox("panel", PILL,
		_padded(_flat(p.SURFACE_RAISED), UiTokens.SPACE_LG / 2))

	# Floating cards: one elevation rule, a type variation rather than a
	# per-widget stylebox. A soft contact shadow down-right plus a 1 px inner
	# top rim in SURFACE_RAISED (the lit edge); the stock `Panel` box stays flat
	# for inline panels.
	t.set_type_variation(FLOATING_PANEL, "Panel")
	t.set_stylebox("panel", FLOATING_PANEL, _elevated(p.SURFACE))

	# A toast is a message over whatever is running, so it needs a surface of its
	# own. The level is a 3 px leading edge plus the border: severity does not
	# rest on the label's ink alone.
	for role in [[TOAST_PANEL, p.BORDER], [TOAST_WARN_PANEL, p.WARNING],
			[TOAST_ERROR_PANEL, p.DANGER]]:
		t.set_type_variation(role[0], "PanelContainer")
		var box := _padded(_add_shadow(_flat(p.SURFACE_RAISED, role[1], 1)), UiTokens.SPACE_MD)
		box.border_width_left = 3
		box.content_margin_left = UiTokens.SPACE_MD + 3
		t.set_stylebox("panel", role[0], box)

	# --- Lists and trees (content surfaces: the background is BG) --------------
	for type in ["Tree", "ItemList"]:
		t.set_font_size("font_size", type, UiTokens.FS_SMALL)
		t.set_color("font_color", type, p.TEXT)
		t.set_stylebox("panel", type, _padded(_flat(p.BG, p.BORDER, 1), UiTokens.SPACE_SM))

	# The Settings rail has no variation of its own (GUI-139): a section row is
	# a factory button, so the rail, the sidebar and every dialog share one
	# pressed/hover/focus treatment and the current section is the pressed state.

	# --- Separators and scrolling ---------------------------------------------
	for type in ["HSeparator", "VSeparator"]:
		t.set_stylebox("separator", type, line)
	t.set_constant("separation", "HSeparator", UiTokens.SPACE_LG)
	t.set_constant("separation", "VSeparator", UiTokens.SPACE_LG)
	t.set_stylebox("panel", "ScrollContainer", StyleBoxEmpty.new())
	# A scrollbar is a control, not a hairline. `ScrollBar::get_minimum_size`
	# takes a bar's thickness from the track stylebox's content margins plus the
	# type's padding constants, and a thumb's minimum length from the grabber's
	# margins - so an empty track is a 0 px bar: nothing to see, nothing to
	# drag, and no column reserved beside the content. The track fills the
	# column; the padding constants inset the thumb inside it.
	var thumb_width := UiTokens.SCROLLBAR_THICKNESS - UiTokens.SCROLLBAR_INSET * 2
	var bar_track := _flat(p.SURFACE_RAISED)
	bar_track.set_content_margin_all(thumb_width / 2)
	var bar_track_focus := _flat(p.SURFACE_RAISED, p.ACCENT, 1)
	bar_track_focus.set_content_margin_all(thumb_width / 2)
	var bar_thumb := _flat(Color(p.TEXT_MUTED, 0.75))
	var bar_thumb_hl := _flat(p.ACCENT_HOVER)
	var bar_thumb_pressed := _flat(p.ACCENT)
	for box in [bar_thumb, bar_thumb_hl, bar_thumb_pressed]:
		box.set_content_margin_all(UiTokens.SCROLLBAR_MIN_THUMB / 2)
	t.set_stylebox("scroll", "ScrollBar", bar_track)
	t.set_stylebox("scroll_focus", "ScrollBar", bar_track_focus)
	t.set_stylebox("grabber", "ScrollBar", bar_thumb)
	t.set_stylebox("grabber_highlight", "ScrollBar", bar_thumb_hl)
	t.set_stylebox("grabber_pressed", "ScrollBar", bar_thumb_pressed)
	t.set_constant("padding_left", "VScrollBar", UiTokens.SCROLLBAR_INSET)
	t.set_constant("padding_right", "VScrollBar", UiTokens.SCROLLBAR_INSET)
	t.set_constant("padding_top", "HScrollBar", UiTokens.SCROLLBAR_INSET)
	t.set_constant("padding_bottom", "HScrollBar", UiTokens.SCROLLBAR_INSET)

	# --- Windows and dialogs ---------------------------------------------------
	# The embedded frame stylebox is left to the engine: a `Window`'s title band is
	# painted from Godot's default theme and a Control's theme cannot reach it
	# (measured 2026-11-04: a magenta `Window/embedded_border` painted nothing).
	# `AppDialog` therefore makes its modals and its file pickers borderless and
	# draws a header of its own (`AppDialog.picker` inserts one above the
	# engine-built column, so the picker's own controls stay where they are).
	t.set_font_size("title_font_size", "Window", UiTokens.FS_CONTROL)
	t.set_color("title_color", "Window", p.TEXT)
	t.set_stylebox("panel", "AcceptDialog", _padded(_elevated(p.SURFACE), UiTokens.SPACE_XXL))
	t.set_constant("buttons_separation", "AcceptDialog", UiTokens.SPACE_LG)

	# --- The concept graph -----------------------------------------------------
	t.set_stylebox("panel", "GraphEdit", _padded(_flat(p.SURFACE, p.BORDER, 1), UiTokens.SPACE_SM))
	# The canvas is focused while the editor is open; its own ring replaces the
	# engine's stock focus box (a 2 px blue outline the theme never named).
	t.set_stylebox("panel_focus", "GraphEdit", _flat(Color.TRANSPARENT, p.ACCENT, 1))
	t.set_stylebox("panel", "GraphNode", _graph_node_box(p.SURFACE_RAISED))
	t.set_stylebox("panel_selected", "GraphNode", _graph_node_selected_box(p.SURFACE_RAISED, false))
	t.set_stylebox("titlebar", "GraphNode", _graph_node_box(p.SURFACE))
	t.set_stylebox("titlebar_selected", "GraphNode", _graph_node_selected_box(p.SURFACE, true))

	# --- Roles ----------------------------------------------------------------
	# One registration per colour role, so no widget has to hold a token itself.
	for role in [[MUTED_LABEL, "Label", p.TEXT_MUTED],
			[DANGER_LABEL, "Label", p.DANGER],
			[WARNING_LABEL, "Label", p.WARNING],
			[SUCCESS_LABEL, "Label", p.SUCCESS],
			[ACCENT_LABEL, "Label", p.ACCENT]]:
		t.set_type_variation(role[0], role[1])
		t.set_color("font_color", role[0], role[2])
	t.set_type_variation(ACCENT_BUTTON, "Button")
	t.set_color("font_color", ACCENT_BUTTON, p.ACCENT)
	t.set_color("font_hover_color", ACCENT_BUTTON, p.ACCENT_HOVER)
	t.set_color("font_pressed_color", ACCENT_BUTTON, p.ACCENT)
	t.set_color("font_focus_color", ACCENT_BUTTON, p.ACCENT)
	t.set_color("font_hover_pressed_color", ACCENT_BUTTON, p.ACCENT_HOVER)

	# The icon-only treatment: no chrome at rest, an accent wash under the
	# pointer, and the same 1 px accent focus ring an input gets. `StyleBoxEmpty`
	# is what makes a glyph button read as a glyph instead of a filled text
	# button; the focus box is the only state with an outline.
	t.set_type_variation(ICON_BUTTON, "Button")
	t.set_stylebox("normal", ICON_BUTTON, StyleBoxEmpty.new())
	t.set_stylebox("disabled", ICON_BUTTON, StyleBoxEmpty.new())
	t.set_stylebox("hover", ICON_BUTTON, _flat(Color(p.ACCENT, 0.16)))
	t.set_stylebox("pressed", ICON_BUTTON, _flat(Color(p.ACCENT, 0.32)))
	t.set_stylebox("hover_pressed", ICON_BUTTON, _flat(Color(p.ACCENT, 0.32)))
	t.set_stylebox("hover_pressed_mirrored", ICON_BUTTON, _flat(Color(p.ACCENT, 0.32)))
	t.set_stylebox("focus", ICON_BUTTON, _padded(_flat(Color.TRANSPARENT, p.ACCENT, 1), UiTokens.SPACE_XS))

	# The palette's keyboard cursor: nothing at rest, a faint wash under a
	# parked pointer (hover never selects), and the filled cursor when pressed
	# (the row is a toggle whose pressed state *is* the selection).
	t.set_type_variation(SELECTED_ROW, "Button")
	t.set_stylebox("normal", SELECTED_ROW, StyleBoxEmpty.new())
	t.set_stylebox("disabled", SELECTED_ROW, StyleBoxEmpty.new())
	t.set_stylebox("focus", SELECTED_ROW, StyleBoxEmpty.new())
	t.set_stylebox("hover", SELECTED_ROW, _flat(Color(p.ACCENT, 0.10)))
	t.set_stylebox("pressed", SELECTED_ROW, _selected_row_box())
	t.set_stylebox("hover_pressed", SELECTED_ROW, _selected_row_box())
	t.set_stylebox("hover_pressed_mirrored", SELECTED_ROW, _selected_row_box())

	return t

## The four-side margin block every card sets by hand today.
static func margins(node: MarginContainer, px: int) -> void:
	node.add_theme_constant_override("margin_left", px)
	node.add_theme_constant_override("margin_top", px)
	node.add_theme_constant_override("margin_right", px)
	node.add_theme_constant_override("margin_bottom", px)

static func _button_states() -> Array:
	return ["normal", "hover", "pressed", "disabled", "focus"]

static func _button_box(state: String) -> StyleBoxFlat:
	var p := UiPalette.active()
	var box: StyleBoxFlat
	match state:
		"hover":
			box = _flat(p.SURFACE_RAISED.lerp(p.ACCENT, 0.12), p.ACCENT, 1)
		"pressed":
			box = _flat(p.SURFACE, p.ACCENT, 1)
		"disabled":
			box = _flat(p.SURFACE_RAISED, p.BORDER, 1)
		"focus":
			box = _flat(Color.TRANSPARENT, p.ACCENT, 1)
		_:
			box = _flat(p.SURFACE_RAISED, p.BORDER, 1)
	_padded(box, UiTokens.SPACE_SM)
	# One contact shadow for every state, from the palette's SHADOW token. The
	# extent is part of the control's minimum size, so pressed, disabled and
	# focus keep the same size and offset and only drop the shadow's alpha:
	# switching state never changes the control's height.
	box.shadow_size = 2
	box.shadow_offset = Vector2(0, 2)
	box.shadow_color = p.SHADOW if state in ["normal", "hover"] else Color(p.SHADOW, 0.0)
	if state == "pressed":
		# A press sinks the label 1 px. The top/bottom pair keeps its sum, so
		# the row below never moves; a top-only change would.
		box.content_margin_top += 1
		box.content_margin_bottom -= 1
	return box

## The palette's cursor: an accent wash plus a 2 px leading edge, so the row
## Enter would run is identifiable without colour alone.
static func _selected_row_box() -> StyleBoxFlat:
	var p := UiPalette.active()
	var box := _flat(Color(p.ACCENT, 0.22))
	box.border_width_left = 2
	box.border_color = p.ACCENT
	box.set_content_margin_all(UiTokens.SPACE_SM)
	return box

## GraphNode draws its body and its title bar with the same fat padding (the
## stock box carried 18 px horizontally and 12 px vertically); a node laid out
## with the engine default of zero would collapse onto its ports.
static func _graph_node_box(bg: Color) -> StyleBoxFlat:
	var p := UiPalette.active()
	var box := _flat(bg, p.BORDER, 1)
	box.content_margin_left = UiTokens.SPACE_XXL
	box.content_margin_right = UiTokens.SPACE_XXL
	box.content_margin_top = UiTokens.SPACE_XL
	box.content_margin_bottom = UiTokens.SPACE_XL
	return box

## The selected-node ring: 2 px of accent on the body, and top+left+right on the
## title bar with no bottom, because the title bar paints over the body's top
## edge - one continuous outline, not two adjacent lines. The content margins
## are `_graph_node_box`'s, so selecting a node never resizes it.
static func _graph_node_selected_box(bg: Color, titlebar: bool) -> StyleBoxFlat:
	var box := _graph_node_box(bg)
	box.border_width_left = 2
	box.border_width_right = 2
	box.border_width_top = 2
	box.border_width_bottom = 0 if titlebar else 2
	box.border_color = UiPalette.active().ACCENT
	return box

static func _padded(sb: StyleBoxFlat, px: int) -> StyleBoxFlat:
	sb.set_content_margin_all(px)
	return sb

## The shared contact shadow: one light direction for every floating surface.
static func _add_shadow(box: StyleBoxFlat) -> StyleBoxFlat:
	box.shadow_color = UiPalette.active().SHADOW
	box.shadow_size = ELEVATION_SHADOW_SIZE
	box.shadow_offset = ELEVATION_SHADOW_OFFSET
	return box

## A floating card: the surface, a 1 px inner top rim in SURFACE_RAISED and the
## shared contact shadow.
static func _elevated(bg: Color) -> StyleBoxFlat:
	var p := UiPalette.active()
	var box := _flat(bg)
	box.border_width_top = 1
	box.border_color = p.SURFACE_RAISED
	return _add_shadow(box)

static func _flat(bg: Color, border := Color.TRANSPARENT, width := 0) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.corner_radius_top_left = UiTokens.RADIUS
	sb.corner_radius_top_right = UiTokens.RADIUS
	sb.corner_radius_bottom_left = UiTokens.RADIUS
	sb.corner_radius_bottom_right = UiTokens.RADIUS
	if width > 0:
		sb.border_color = border
		sb.set_border_width_all(width)
	return sb
