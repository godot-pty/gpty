extends GutTest
# UiTheme — the one Theme the app runs on.
#
# What matters is that the theme is *complete*: every surface a control can be
# seen through is opaque, the type scale is the tokens' rather than the engine's
# 16 px, and a type that inherits another type's items (a ConfirmationDialog
# from AcceptDialog, an OptionButton from Button) resolves them without a second
# definition. The CheckBox case is a regression guard: it inherits Button's items
# through the class chain, so a themed Button would otherwise put a filled box
# behind every checkbox.

var _theme: Theme

func before_each():
	UiPalette.use(UiPalette.MODE_DARK)
	_theme = UiTheme.build()

func after_each():
	# The palette is process-global; a test that left it light would re-theme
	# every later suite.
	UiPalette.use(UiPalette.MODE_DARK)

func test_panels_are_opaque():
	for type in ["Panel", "PanelContainer", "PopupPanel", "AcceptDialog", "GraphEdit", "Tree", "ItemList"]:
		var box := _theme.get_stylebox("panel", type) as StyleBoxFlat
		assert_not_null(box, "%s has a panel stylebox" % type)
		assert_eq(box.bg_color.a, 1.0, "%s panel is opaque" % type)

func test_the_chrome_panels_use_the_surface_token():
	for type in ["Panel", "PanelContainer", "PopupPanel", "AcceptDialog", "GraphEdit"]:
		var box := _theme.get_stylebox("panel", type) as StyleBoxFlat
		assert_eq(box.bg_color, UiPalette.active().SURFACE, "%s panel is the surface token" % type)

func test_buttons_are_opaque_and_padded():
	# A StyleBoxFlat with no content margin collapses the button onto its label;
	# the stock box carried 4 px on every side.
	for state in ["normal", "hover", "pressed", "disabled"]:
		var box := _theme.get_stylebox(state, "Button") as StyleBoxFlat
		assert_not_null(box, "Button/%s is a StyleBoxFlat" % state)
		assert_eq(box.bg_color.a, 1.0, "Button/%s is opaque" % state)
		assert_eq(box.content_margin_left, UiTokens.SPACE_SM, "Button/%s keeps its padding" % state)
		if state == "pressed":
			# The press sinks the label by 1 px without changing the height.
			assert_eq(box.content_margin_top, UiTokens.SPACE_SM + 1, "Button/pressed sinks the label")
			assert_eq(box.content_margin_bottom, UiTokens.SPACE_SM - 1, "Button/pressed keeps the sum")
		else:
			assert_eq(box.content_margin_top, UiTokens.SPACE_SM, "Button/%s keeps its padding" % state)
			assert_eq(box.content_margin_bottom, UiTokens.SPACE_SM, "Button/%s keeps its padding" % state)

## The invariant that makes one style safe everywhere: a state change must never
## resize the control, or a hover would move the rows under the pointer.
func test_every_button_state_has_one_extent():
	var reference := UiTheme._button_box("normal")
	for state in UiTheme._button_states():
		var box := UiTheme._button_box(state)
		assert_eq(box.get_minimum_size(), reference.get_minimum_size(),
			"Button/%s keeps the normal box's extent" % state)
		assert_eq(box.content_margin_top + box.content_margin_bottom,
			reference.content_margin_top + reference.content_margin_bottom,
			"Button/%s keeps the normal box's vertical padding sum" % state)

func test_the_button_shadow_is_the_shared_elevation():
	var p := UiPalette.active()
	for state in UiTheme._button_states():
		var box := UiTheme._button_box(state)
		assert_eq(box.shadow_size, 2, "Button/%s keeps the shadow's extent" % state)
		assert_eq(box.shadow_offset, Vector2(0, 2), "Button/%s lights from above" % state)
		if state in ["normal", "hover"]:
			assert_eq(box.shadow_color, p.SHADOW, "Button/%s shows the contact shadow" % state)
		else:
			assert_eq(box.shadow_color.a, 0.0,
				"Button/%s keeps the extent without a second shadow" % state)

func test_checkboxes_keep_their_glyph_not_a_button_background():
	for type in ["CheckBox", "CheckButton"]:
		for state in ["normal", "hover", "pressed", "disabled", "focus",
				"hover_pressed", "hover_pressed_mirrored"]:
			var box := _theme.get_stylebox(state, type)
			assert_true(box is StyleBoxEmpty, "%s/%s stays empty" % [type, state])

func test_option_button_reserves_room_for_its_arrow():
	var box := _theme.get_stylebox("normal", "OptionButton") as StyleBoxFlat
	assert_eq(box.content_margin_right, UiTokens.SPACE_LG, "the arrow has its room")
	assert_eq(box.content_margin_left, UiTokens.SPACE_SM)

func test_the_type_scale_comes_from_the_tokens():
	assert_eq(_theme.default_font_size, UiTokens.FS_SMALL)
	assert_eq(_theme.get_font_size("font_size", "Label"), UiTokens.FS_SMALL)
	assert_eq(_theme.get_font_size("font_size", "Button"), UiTokens.FS_SMALL)
	assert_eq(_theme.get_font_size("font_size", "LineEdit"), UiTokens.FS_SMALL)
	assert_eq(_theme.get_font_size("normal_font_size", "RichTextLabel"), UiTokens.FS_SMALL)
	assert_eq(_theme.get_font_size("title_font_size", "Window"), UiTokens.FS_CONTROL)

func test_the_mono_font_is_a_system_font_family():
	var font := _theme.get_font("mono_font", "RichTextLabel") as SystemFont
	assert_not_null(font, "RichTextLabel's code font must be a family, not just a size")
	assert_eq(font.font_names[0], "monospace")
	assert_eq(font.antialiasing, TextServer.FONT_ANTIALIASING_GRAY)

## The Settings rail's row is now a factory button on the one text treatment
## (GUI-139); its own assertions live in `test_settings_panel.gd`.

func test_text_colours_come_from_the_tokens():
	assert_eq(_theme.get_color("font_color", "Label"), UiPalette.active().TEXT)
	assert_eq(_theme.get_color("font_color", "Button"), UiPalette.active().TEXT)
	assert_eq(_theme.get_color("font_placeholder_color", "LineEdit"), UiPalette.active().TEXT_MUTED)

func test_a_confirmation_dialog_resolves_the_accept_dialog_panel():
	# ConfirmationDialog defines no panel of its own; the class-chain fallback is
	# what keeps it from falling back to the engine's translucent grey.
	var dlg := ConfirmationDialog.new()
	dlg.theme = _theme
	add_child_autofree(dlg)
	await wait_frames(1)
	var box := dlg.get_theme_stylebox("panel") as StyleBoxFlat
	assert_not_null(box)
	assert_eq(box.bg_color, UiPalette.active().SURFACE)
	assert_eq(box.bg_color.a, 1.0)
	assert_eq(box.shadow_color, UiPalette.active().SHADOW,
		"a dialog carries the floating-surface shadow token")
	assert_eq(box.shadow_size, UiTheme.ELEVATION_SHADOW_SIZE)
	assert_eq(box.border_width_top, 1, "the dialog keeps the light top edge")

func test_the_dialog_panel_carries_its_own_padding():
	# `AppDialog` makes its modals borderless (the engine's embedded frame is
	# painted from Godot's default theme, not this one), so the panel is the
	# whole surface: it must be opaque and pad the content itself.
	var box := _theme.get_stylebox("panel", "AcceptDialog") as StyleBoxFlat
	assert_not_null(box)
	assert_eq(box.bg_color, UiPalette.active().SURFACE)
	assert_eq(box.bg_color.a, 1.0)
	for side in ["content_margin_left", "content_margin_top", "content_margin_right", "content_margin_bottom"]:
		assert_eq(box.get(side), UiTokens.SPACE_XXL, "the panel pads %s" % side)

func test_margins_sets_all_four_sides():
	var mc := MarginContainer.new()
	add_child_autofree(mc)
	UiTheme.margins(mc, UiTokens.SPACE_XXL)
	for side in ["left", "top", "right", "bottom"]:
		assert_eq(mc.get_theme_constant("margin_%s" % side), UiTokens.SPACE_XXL,
			"margin_%s" % side)

## The whole point of the split: the same builder, a second colour set, so a
## palette switch is a rebuild and not a second theme.
func test_the_light_set_builds_a_light_theme():
	UiPalette.use(UiPalette.MODE_LIGHT)
	_theme = UiTheme.build()
	var panel := _theme.get_stylebox("panel", "Panel") as StyleBoxFlat
	assert_eq(panel.bg_color, UiPalette.light().SURFACE)
	assert_eq(_theme.get_color("font_color", "Label"), UiPalette.light().TEXT)
	var button := _theme.get_stylebox("normal", "Button") as StyleBoxFlat
	assert_eq(button.bg_color, UiPalette.light().SURFACE_RAISED)
	var pressed := _theme.get_stylebox("pressed", "Button") as StyleBoxFlat
	assert_not_null(pressed)
	if pressed != null:
		assert_eq(pressed.border_color, UiPalette.light().ACCENT,
			"the pressed button's accent border follows the light accent")

## A role is how a widget asks for a colour it does not own: the theme answers,
## so a palette switch reaches it without the widget holding a token.
func test_role_variations_resolve():
	for role in [[UiTheme.MUTED_LABEL, "Label", _theme.get_color("font_color", UiTheme.MUTED_LABEL)],
			[UiTheme.DANGER_LABEL, "Label", _theme.get_color("font_color", UiTheme.DANGER_LABEL)],
			[UiTheme.WARNING_LABEL, "Label", _theme.get_color("font_color", UiTheme.WARNING_LABEL)],
			[UiTheme.SUCCESS_LABEL, "Label", _theme.get_color("font_color", UiTheme.SUCCESS_LABEL)]]:
		assert_eq(_theme.get_type_variation_base(role[0]), role[1],
			"%s is a %s variation" % [role[0], role[1]])
	assert_eq(_theme.get_color("font_color", UiTheme.MUTED_LABEL), UiPalette.dark().TEXT_MUTED)
	assert_eq(_theme.get_color("font_color", UiTheme.DANGER_LABEL), UiPalette.dark().DANGER)
	assert_eq(_theme.get_color("font_color", UiTheme.WARNING_LABEL), UiPalette.dark().WARNING)
	assert_eq(_theme.get_color("font_color", UiTheme.SUCCESS_LABEL), UiPalette.dark().SUCCESS)
	assert_eq(_theme.get_type_variation_base(UiTheme.ACCENT_BUTTON), "Button")
	assert_eq(_theme.get_color("font_color", UiTheme.ACCENT_BUTTON), UiPalette.dark().ACCENT)
	assert_eq(_theme.get_color("font_pressed_color", UiTheme.ACCENT_BUTTON), UiPalette.dark().ACCENT)

## And the resolution is live, not just the table: a Label that names the role
## reads the role's colour through its ancestor's theme.
func test_a_role_label_reads_the_themes_colour():
	var host := Control.new()
	host.theme = _theme
	add_child_autofree(host)
	var lbl := Label.new()
	lbl.theme_type_variation = UiTheme.MUTED_LABEL
	host.add_child(lbl)
	await wait_frames(1)
	assert_eq(lbl.get_theme_color("font_color"), UiPalette.dark().TEXT_MUTED)


## Tool-call chips: every state is a role-coloured border on the raised plate,
## so a palette switch reaches the chip through the one Theme.
func test_tool_chip_variations_carry_the_role_border():
	var p := UiPalette.active()
	for role in [[UiTheme.TOOL_CHIP_RUNNING, p.ACCENT],
			[UiTheme.TOOL_CHIP_DONE, p.SUCCESS],
			[UiTheme.TOOL_CHIP_ERROR, p.DANGER]]:
		assert_eq(_theme.get_type_variation_base(role[0]), "PanelContainer")
		var box := _theme.get_stylebox("panel", role[0]) as StyleBoxFlat
		assert_not_null(box, "%s has a panel box" % role[0])
		if box != null:
			assert_eq(box.bg_color, p.SURFACE_RAISED, "%s keeps the graded plate" % role[0])
			assert_eq(box.border_color, role[1], "%s border is the state role" % role[0])
			assert_eq(box.border_width_left, 1)
			assert_eq(box.border_width_top, 1)


## The icon-only treatment: nothing at rest, an accent wash under the pointer,
## and the same 1 px accent ring an input gets. Text buttons keep the filled
## base, so one variation cannot leak into the other.
func test_the_icon_button_variation_is_flat_until_pointed_at():
	assert_eq(_theme.get_type_variation_base(UiTheme.ICON_BUTTON), "Button")
	assert_true(_theme.get_stylebox("normal", UiTheme.ICON_BUTTON) is StyleBoxEmpty,
		"an icon button draws no box at rest")
	assert_true(_theme.get_stylebox("disabled", UiTheme.ICON_BUTTON) is StyleBoxEmpty)
	for state in ["hover", "pressed"]:
		var box := _theme.get_stylebox(state, UiTheme.ICON_BUTTON) as StyleBoxFlat
		assert_not_null(box, "%s is a fill, not an empty box" % state)
		assert_gt(box.bg_color.a, 0.0, "%s washes the glyph's background" % state)
		assert_eq(box.bg_color.r, UiPalette.dark().ACCENT.r, "%s is the accent" % state)
	var focus := _theme.get_stylebox("focus", UiTheme.ICON_BUTTON) as StyleBoxFlat
	assert_not_null(focus, "the keyboard ring is an outline, not a fill")
	assert_gt(focus.border_width_left, 0, "the ring draws a border")
	assert_eq(focus.border_color, UiPalette.dark().ACCENT)
	assert_eq(_theme.get_stylebox("normal", "Button").bg_color.r,
		UiPalette.dark().SURFACE_RAISED.r, "a text button keeps the filled base")


func test_the_accent_label_role_resolves_to_the_accent():
	assert_eq(_theme.get_type_variation_base(UiTheme.ACCENT_LABEL), "Label")
	assert_eq(_theme.get_color("font_color", UiTheme.ACCENT_LABEL), UiPalette.dark().ACCENT)


## Every scrollable surface used to reserve no column: the theme's track and
## grabber styleboxes were empty, and the engine reads a bar's thickness from
## the track's content margins plus the type's padding constants. This asserts
## the bar's own minimum, because that is what `ScrollContainer` subtracts from
## its content area.
func test_a_scrollbar_reserves_a_column():
	var vbar := VScrollBar.new()
	vbar.theme = _theme
	add_child_autofree(vbar)
	var hbar := HScrollBar.new()
	hbar.theme = _theme
	add_child_autofree(hbar)
	await wait_frames(1)
	assert_eq(vbar.get_minimum_size().x, UiTokens.SCROLLBAR_THICKNESS,
		"the vertical bar reserves its column")
	assert_eq(hbar.get_minimum_size().y, UiTokens.SCROLLBAR_THICKNESS,
		"the horizontal bar reserves its row")
	# The column has to be the theme's, not the engine fallback: an 8 px engine
	# bar carries no padding and no surface-coloured track.
	assert_eq(vbar.get_theme_constant("padding_left"), UiTokens.SCROLLBAR_INSET)
	assert_eq(vbar.get_theme_constant("padding_right"), UiTokens.SCROLLBAR_INSET)
	assert_eq(hbar.get_theme_constant("padding_top"), UiTokens.SCROLLBAR_INSET)
	assert_eq(hbar.get_theme_constant("padding_bottom"), UiTokens.SCROLLBAR_INSET)


func test_the_scrollbar_track_and_thumb_are_visible_controls():
	var track := _theme.get_stylebox("scroll", "ScrollBar") as StyleBoxFlat
	assert_not_null(track, "the track is a fill, not an empty box")
	if track == null:
		return
	assert_eq(track.bg_color, UiPalette.active().SURFACE_RAISED)
	var focus := _theme.get_stylebox("scroll_focus", "ScrollBar") as StyleBoxFlat
	assert_not_null(focus, "the focused track is a fill too")
	if focus == null:
		return
	assert_eq(focus.border_color, UiPalette.active().ACCENT)
	assert_eq(focus.border_width_left, 1, "focus is a 1 px accent outline")
	assert_eq((_theme.get_stylebox("grabber_highlight", "ScrollBar") as StyleBoxFlat).bg_color,
		UiPalette.active().ACCENT_HOVER)
	assert_eq((_theme.get_stylebox("grabber_pressed", "ScrollBar") as StyleBoxFlat).bg_color,
		UiPalette.active().ACCENT)
	for state in ["grabber", "grabber_highlight", "grabber_pressed"]:
		var thumb := _theme.get_stylebox(state, "ScrollBar") as StyleBoxFlat
		assert_not_null(thumb, "%s is a fill" % state)
		if thumb == null:
			continue
		assert_gt(thumb.bg_color.a, 0.0, "%s is visible" % state)
		assert_eq(thumb.get_minimum_size().y, UiTokens.SCROLLBAR_MIN_THUMB,
			"%s keeps a grabbable length" % state)


## The end of the defect: content taller than the container must produce a bar
## with a real width.
func test_an_overflowing_scroll_container_gets_a_real_bar():
	var host := Control.new()
	host.theme = _theme
	host.size = Vector2(200, 100)
	add_child_autofree(host)
	var sc := ScrollContainer.new()
	sc.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	host.add_child(sc)
	var content := Control.new()
	content.custom_minimum_size = Vector2(100, 400)
	sc.add_child(content)
	await wait_frames(2)
	var bar := sc.get_v_scroll_bar()
	assert_gt(bar.max_value, bar.page, "the content really overflows")
	assert_true(bar.visible, "the overflow shows a bar")
	assert_eq(bar.size.x, UiTokens.SCROLLBAR_THICKNESS, "the bar takes its own column")

## The command palette's keyboard cursor. It is a row state the widget toggles,
## not the "current item" role the sidebar's active row uses, and it marks the
## row with a leading edge as well as a wash so the cursor is not colour alone.
func test_the_selected_row_variation_is_a_cursor_not_a_button():
	assert_eq(_theme.get_type_variation_base(UiTheme.SELECTED_ROW), "Button")
	assert_true(_theme.get_stylebox("normal", UiTheme.SELECTED_ROW) is StyleBoxEmpty,
		"an unselected row draws nothing at rest")
	var cursor := _theme.get_stylebox("pressed", UiTheme.SELECTED_ROW) as StyleBoxFlat
	assert_not_null(cursor, "the cursor is a fill")
	assert_gt(cursor.bg_color.a, 0.0, "the cursor is visible")
	assert_eq(cursor.border_width_left, 2, "the cursor has a second, non-colour channel")
	assert_eq(cursor.border_color, UiPalette.active().ACCENT)

## The pressed+hovered state is the one a held toggle spends most of its time
## in: an unset `hover_pressed` makes Godot fall back to its default Button box
## and white ink, which turns a pressed Light-mode radio invisible in the light
## set (GUI-226). Every Button-typed surface answers it from the palette, both
## sets.
func test_the_hover_pressed_state_stays_on_the_palette():
	for pass_no in 2:
		if pass_no == 1:
			UiPalette.use(UiPalette.MODE_LIGHT)
			_theme = UiTheme.build()
		var p := UiPalette.active()
		assert_eq(_theme.get_color("font_hover_pressed_color", "Button"), p.ACCENT_HOVER,
			"a hovered pressed button keeps the hover ink, not the engine default")
		assert_eq(_theme.get_color("font_hover_pressed_color", UiTheme.ACCENT_BUTTON), p.ACCENT_HOVER,
			"the accent variation agrees")
		for type in ["Button", "OptionButton"]:
			var hp := _theme.get_stylebox("hover_pressed", type) as StyleBoxFlat
			assert_not_null(hp, "%s/hover_pressed is themed" % type)
			assert_eq(hp.bg_color, _theme.get_stylebox("pressed", type).bg_color,
				"%s keeps the pressed surface under the pointer" % type)
		for variation in [UiTheme.ICON_BUTTON, UiTheme.SELECTED_ROW]:
			var box := _theme.get_stylebox("hover_pressed", variation) as StyleBoxFlat
			assert_eq(box.bg_color, _theme.get_stylebox("pressed", variation).bg_color,
				"%s holds its pressed look while hovered" % variation)
		assert_eq(_theme.get_stylebox("hover_pressed_mirrored", "Button").bg_color,
			_theme.get_stylebox("pressed", "Button").bg_color,
			"the RTL mirror agrees")
	UiPalette.use(UiPalette.MODE_DARK)

## The v0.8.7 elevation rule: one floating-surface variation, so a card's
## shadow and its light top edge come from the theme rather than a per-widget
## stylebox that would pin the palette mode it was built under.
func test_a_floating_panel_gets_the_elevation_box():
	var p := UiPalette.active()
	var panel := Panel.new()
	panel.theme = _theme
	panel.theme_type_variation = UiTheme.FLOATING_PANEL
	add_child_autofree(panel)
	var box := panel.get_theme_stylebox("panel") as StyleBoxFlat
	assert_not_null(box, "the variation resolves a panel box")
	assert_eq(box.bg_color, p.SURFACE, "a floating card is the panel surface")
	assert_eq(box.shadow_color, p.SHADOW, "the contact shadow is the palette token")
	assert_between(box.shadow_size, 6, 10, "a soft 6-10 px shadow")
	assert_eq(box.shadow_size, UiTheme.ELEVATION_SHADOW_SIZE)
	assert_eq(box.shadow_offset, Vector2(2, 4), "one light direction: down-right")
	assert_eq(box.border_width_top, 1, "a 1 px inner top rim")
	assert_eq(box.border_color, p.SURFACE_RAISED, "the rim is the lit surface")
	assert_eq(box.border_width_left, 0, "the rim is the top edge only")
	assert_eq(box.border_width_bottom, 0)

## A toast keeps its severity border and gains the same contact shadow.
func test_the_toast_variations_carry_the_shadow_token():
	var p := UiPalette.active()
	for variation in [UiTheme.TOAST_PANEL, UiTheme.TOAST_WARN_PANEL, UiTheme.TOAST_ERROR_PANEL]:
		var box := _theme.get_stylebox("panel", variation) as StyleBoxFlat
		assert_not_null(box, "%s resolves" % variation)
		assert_eq(box.shadow_color, p.SHADOW, "%s carries the shadow token" % variation)
		assert_eq(box.shadow_size, UiTheme.ELEVATION_SHADOW_SIZE)
		assert_eq(box.shadow_offset, UiTheme.ELEVATION_SHADOW_OFFSET)

func test_the_selected_graph_node_carries_an_accent_ring():
	var body := _theme.get_stylebox("panel_selected", "GraphNode") as StyleBoxFlat
	var panel := _theme.get_stylebox("panel", "GraphNode") as StyleBoxFlat
	assert_not_null(body)
	assert_eq(body.border_width_left, 2)
	assert_eq(body.border_width_top, 2)
	assert_eq(body.border_width_right, 2)
	assert_eq(body.border_width_bottom, 2)
	assert_eq(body.border_color, UiPalette.active().ACCENT)
	assert_eq(body.content_margin_left, panel.content_margin_left,
		"selecting never resizes the node")
	assert_eq(body.content_margin_top, panel.content_margin_top)
	assert_eq(body.bg_color.a, 1.0, "the node stays opaque")
	var titlebar := _theme.get_stylebox("titlebar_selected", "GraphNode") as StyleBoxFlat
	assert_not_null(titlebar)
	assert_eq(titlebar.border_width_left, 2)
	assert_eq(titlebar.border_width_top, 2)
	assert_eq(titlebar.border_width_right, 2)
	assert_eq(titlebar.border_width_bottom, 0,
		"no doubled line under the title bar")
	assert_eq(titlebar.border_color, UiPalette.active().ACCENT)
	var focus := _theme.get_stylebox("panel_focus", "GraphEdit") as StyleBoxFlat
	assert_not_null(focus, "the canvas owns its focus box")
	assert_eq(focus.bg_color, Color.TRANSPARENT)
	assert_eq(focus.border_width_left, 1)
	assert_eq(focus.border_color, UiPalette.active().ACCENT)
	UiPalette.use(UiPalette.MODE_LIGHT)
	var light := UiTheme.build()
	var light_body := light.get_stylebox("panel_selected", "GraphNode") as StyleBoxFlat
	assert_eq(light_body.border_color, UiPalette.active().ACCENT,
		"the ring follows the active palette")
