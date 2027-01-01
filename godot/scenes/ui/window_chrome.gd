class_name WindowChrome
## Titlebar + window-mode handling extracted from workspace.gd.
##
## Owns the custom titlebar, OS window-mode switching, fullscreen toggle,
## and window position persistence. The Workspace keeps `titlebar` for
## layout math and defers all mode changes here.

const HEIGHT = 30.0
const MIN_WINDOW_W = 500
const MIN_WINDOW_H = 300
## The brand cluster's two width rules: the pill needs room for a name and the
## window controls' 120 px reserve, and the wordmark keeps the mark readable.
const PILL_HIDE_BELOW := 420.0
const WORDMARK_HIDE_BELOW := 260.0
const PILL_MAX_WIDTH := 220.0

## Test seam: -1 asks the display server, 0 and 1 answer for it. The GUT
## runner is headless and this desktop's Forward+ window reports no
## transparency, so a test that reaches the supported branch pins it.
## App code never writes it.
static var force_transparency := -1

## Whether this display server can make the window per-pixel transparent.
## The engine answers false when `display/window/per_pixel_transparency/allowed`
## is off, when the renderer cannot, or when the OS compositor cannot — one
## answer for the three, and the Settings row is hidden for all of them.
static func transparency_supported() -> bool:
	if force_transparency >= 0:
		return force_transparency == 1
	return DisplayServer.is_window_transparency_available()

## The canvas alpha for `percent`, or 1.0 when the window cannot be
## transparent. `percent` is clamped to the settings vocabulary.
static func opacity_alpha(percent: int, supported: bool) -> float:
	if not supported:
		return 1.0
	return float(clampi(percent, SettingsManager.OPACITY_MIN, SettingsManager.OPACITY_MAX)) / 100.0

var titlebar: Control = null
var _ws: Control = null
## The titlebar's maximize/restore control, which acts as what it says: the
## glyph and the name follow the window mode.
var _max_btn: Button = null
## The three window controls as one keyboard ring; `focus_controls` enters it.
var _controls: HBoxContainer = null
## The brand cluster: mark, wordmark and the active workspace's pill.
var _brand: HBoxContainer = null
var _mark: TextureRect = null
var _wordmark: Label = null
var _pill: PanelContainer = null
var _pill_name: Label = null
var _workspace_name := ""
## The mode `apply_mode` last put the OS window into, or -1 before the first
## call. A mode change reaches here from the Settings control, the titlebar
## toggle and the startup apply; every other caller (a settings broadcast, a
## switch) asks for the mode already in effect, and `DisplayServer.window_set_mode`
## is a window-server round trip.
var _applied_mode: int = -1


func build(ws: Control) -> Control:
	_ws = ws
	DisplayServer.window_set_min_size(Vector2i(MIN_WINDOW_W, MIN_WINDOW_H))
	titlebar = Control.new()
	titlebar.name = "GlobalTitleBar"
	titlebar.mouse_filter = Control.MOUSE_FILTER_STOP
	titlebar.anchor_left = 0.0
	titlebar.anchor_right = 1.0
	titlebar.anchor_top = 0.0
	titlebar.offset_top = 0
	titlebar.offset_bottom = HEIGHT

	var bg = ColorRect.new()
	bg.name = "TitleBarBg"
	bg.color = SettingsManager.cfg_title_bar_bg
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	titlebar.add_child(bg)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE

	# The brand cluster replaces the old fixed `AppTitle` label: the app mark,
	# the wordmark and the active workspace's pill, in one box the bar's own
	# width rules trim (see `_sync_brand_visibility`).
	_brand = HBoxContainer.new()
	_brand.name = "Brand"
	_brand.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_brand.offset_left = 10
	_brand.offset_right = 400
	_brand.offset_top = 0
	_brand.offset_bottom = HEIGHT
	_brand.anchor_left = 0.0
	_brand.anchor_right = 0.0
	_brand.alignment = BoxContainer.ALIGNMENT_BEGIN
	_brand.add_theme_constant_override("separation", UiTokens.SPACE_LG)
	titlebar.add_child(_brand)

	_mark = TextureRect.new()
	_mark.name = "AppMark"
	_mark.texture = load("res://icon.png")
	_mark.custom_minimum_size = Vector2(16, 16)
	_mark.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_mark.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_mark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_brand.add_child(_mark)

	_wordmark = Label.new()
	_wordmark.name = "AppWordmark"
	_wordmark.text = "gPTY"
	_wordmark.add_theme_font_size_override("font_size", UiTokens.FS_BODY)
	_wordmark.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_wordmark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_wordmark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_wordmark.visible = true
	# The ink for the bar's own content is derived, not theme fallback: one
	# `apply_bar_colors` pass at the end of `build` and on every re-push.
	_brand.add_child(_wordmark)

	_pill = PanelContainer.new()
	_pill.name = "WorkspacePill"
	_pill.theme_type_variation = UiTheme.PILL
	_pill.visible = false
	_pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_pill.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_pill.custom_minimum_size.y = 20
	# PASS is what makes the pill's tooltip and the bar's drag both work: the
	# pill reports the hover (so its tooltip opens) and still propagates the
	# press to the bar, whose `gui_input` starts the window drag.
	_pill.mouse_filter = Control.MOUSE_FILTER_PASS
	_brand.add_child(_pill)

	_pill_name = Label.new()
	_pill_name.name = "WorkspaceName"
	_pill_name.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	_pill_name.clip_text = true
	_pill_name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_pill_name.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_pill_name.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pill_name.accessibility_live = A11y.LIVE_POLITE
	_pill.add_child(_pill_name)

	var btn_cont = HBoxContainer.new()
	btn_cont.name = "WinControls"
	_controls = btn_cont
	btn_cont.anchor_left = 1.0
	btn_cont.anchor_right = 1.0
	btn_cont.offset_left = -120
	btn_cont.offset_right = 0
	btn_cont.offset_top = 0
	btn_cont.offset_bottom = HEIGHT
	btn_cont.alignment = BoxContainer.ALIGNMENT_END

	var min_btn = _make_titlebar_button(Icons.MINIMIZE, func():
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MINIMIZED),
		"Minimize window")
	min_btn.name = "Minimize"
	btn_cont.add_child(min_btn)

	_max_btn = _make_titlebar_button(Icons.MAXIMIZE_WIN, toggle_fullscreen, "Maximize window")
	_max_btn.name = "Maximize"
	btn_cont.add_child(_max_btn)

	var close_btn = _make_titlebar_button(Icons.CLOSE, func(): _ws.request_quit(), "Close window")
	close_btn.name = "Close"
	btn_cont.add_child(close_btn)
	titlebar.add_child(btn_cont)

	ws.add_child(titlebar)
	titlebar.gui_input.connect(_on_titlebar_gui_input)
	titlebar.resized.connect(_sync_brand_visibility)
	# After the bar joins the tree: `ring` stores `get_path_to` results, which
	# are empty for nodes that are not yet in the same tree.
	KeyboardFocus.ring(KeyboardFocus.reachable_children(_controls))
	titlebar.visible = false
	# The anchor layout has run by now, so the first frame already shows the
	# right brand nodes; `resized` covers everything after.
	_sync_brand_visibility()
	# One ink pass for the bar's own content (wordmark, controls), GUI-220.
	apply_bar_colors()
	return titlebar


## The titlebar's workspace pill. `""` is a first launch with no workspace yet:
## the pill hides and the brand keeps the mark and the wordmark.
func set_workspace(name: String) -> void:
	_workspace_name = name
	if _pill_name != null:
		_pill_name.text = name
		_pill_name.accessibility_name = "Workspace " + name
		# A clipped Label has no minimum of its own, so the pill's width is the
		# measured name capped at PILL_MAX_WIDTH; the cap is what stops a long
		# workspace name from reaching the window controls.
		_pill_name.custom_minimum_size.x = minf(
			UiWidgets.label_text_width(_pill_name) + 1.0, PILL_MAX_WIDTH)
		_pill.tooltip_text = "Workspace: " + name
	_sync_brand_visibility()


## The two width rules. Called after the bar is in the tree and on every
## resize; a pre-layout call (size 0) leaves the built state alone.
func _sync_brand_visibility() -> void:
	if titlebar == null or titlebar.size.x < 1.0:
		return
	if _pill != null:
		_pill.visible = _workspace_name != "" and titlebar.size.x >= PILL_HIDE_BELOW
	if _wordmark != null:
		_wordmark.visible = titlebar.size.x >= WORDMARK_HIDE_BELOW


## Re-push the user's bar colour and the ink that must read on it (GUI-220).
## Called at the end of `build` and from `Workspace._apply_ui_colors`, the one
## funnel every bar-colour change and every palette switch goes through; the
## theme fallback is the page ink, which is graded against the page surfaces,
## not against a colour the user picked for the bar. The window controls join
## the pass: their glyphs sit on the bar itself.
func apply_bar_colors() -> void:
	if titlebar == null:
		return
	var ink := UiPalette.readable_ink(SettingsManager.cfg_title_bar_bg)
	var bg := titlebar.get_node_or_null("TitleBarBg") as ColorRect
	if bg != null:
		bg.color = SettingsManager.cfg_title_bar_bg
	UiWidgets.bar_ink(_wordmark, ink)
	if _controls != null:
		for b in _controls.get_children():
			UiWidgets.bar_ink(b as Control, ink)


## Put the configured window mode on the window. `force` re-applies it even
## when the setting has not moved: startup calls this twice - once while the
## scene builds, once deferred after the first frame - and the second is the
## one the window server is guaranteed to have a realized window for.
func apply_mode(force := false):
	if not force and _applied_mode == SettingsManager.cfg_window_mode:
		return
	_applied_mode = SettingsManager.cfg_window_mode
	DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
	match SettingsManager.cfg_window_mode:
		0:  # Decorated windowed
			DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_BORDERLESS, false)
			if titlebar: titlebar.visible = false
		1:  # Borderless windowed
			DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_BORDERLESS, true)
			if titlebar: titlebar.visible = true
		2:  # Fullscreen (with custom titlebar for mode control)
			DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_BORDERLESS, false)
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN)
			if titlebar: titlebar.visible = true
	_sync_max_button()
	# A `BoxContainer` does not re-sort children on the visibility transition,
	# and the bar spends its first frames hidden: show it, then pulse the
	# brand's pill so the cluster's rects are real before the first drawn
	# frame (the launch capture used to freeze the children stacked at the
	# box's origin). One no-op toggle when the state already matches.
	if titlebar != null and titlebar.visible and _pill != null:
		_pill.visible = false
		_pill.visible = _workspace_name != "" and titlebar.size.x >= PILL_HIDE_BELOW
	_ws._apply_layout()


## Put the configured opacity on the window. The workspace owns the one veil
## that rewrites the canvas alpha (a per-surface modulate compounds across the
## terminal's stacked backgrounds and reads almost opaque); this owns the
## window flag, which is what lets the compositor see that alpha at all.
##
## A 100 % choice (or a display server that cannot be transparent) leaves an
## opaque window: the flag is off so the compositor does no alpha work.
func apply_opacity() -> void:
	if _ws == null:
		return
	var win := _ws.get_window()
	if win == null:
		return
	var alpha := opacity_alpha(SettingsManager.cfg_window_opacity, transparency_supported())
	var on := alpha < 1.0
	if win.transparent != on:
		win.transparent = on
	if win.transparent_bg != on:
		win.transparent_bg = on
	_ws.apply_window_alpha(alpha)

## The maximize control swaps glyph and name with the mode, read from the
## setting rather than from the previous glyph: the glyph is a child Label, so
## comparing `Button.text` (always empty here) was why it never swapped.
func _sync_max_button() -> void:
	if _max_btn == null:
		return
	var fullscreen := SettingsManager.cfg_window_mode == 2
	# The name goes first so `set_glyph` mirrors it onto the glyph Label.
	_max_btn.accessibility_name = "Restore window" if fullscreen else "Maximize window"
	Icons.set_glyph(_max_btn, Icons.RESTORE_WIN if fullscreen else Icons.MAXIMIZE_WIN)

## Move the keyboard into the window's own title bar, the way pane chrome is
## entered. False when the bar is not on screen - the decorated mode hides it -
## or it offers no stop, so the chord that calls this is inert instead of
## focusing something invisible.
func focus_controls() -> bool:
	if titlebar == null or not titlebar.visible or _controls == null:
		return false
	var first := KeyboardFocus.first_reachable(_controls)
	if first == null:
		return false
	first.grab_focus()
	return true


func toggle_fullscreen():
	if SettingsManager.cfg_window_mode == 2:
		SettingsManager.cfg_window_mode = 1
		restore_position()
	else:
		save_position()
		SettingsManager.cfg_window_mode = 2
	apply_mode()
	SettingsManager.save_settings()


func on_window_mode_selected(mode: int):
	if mode == SettingsManager.cfg_window_mode:
		return
	if SettingsManager.cfg_window_mode == 0:
		save_position()
	if mode == 0:
		restore_position()
	SettingsManager.cfg_window_mode = mode
	apply_mode()
	SettingsManager.save_settings()


func save_position():
	if SettingsManager.cfg_window_mode == 0 or SettingsManager.cfg_window_mode == 1:
		SettingsManager.cfg_window_position = DisplayServer.window_get_position()
		SettingsManager.cfg_window_size = DisplayServer.window_get_size()


## Test seam: a headless display server ignores real window placement.
func _set_window_position(pos: Vector2i) -> void:
	DisplayServer.window_set_position(pos)


func restore_position():
	var pos = SettingsManager.cfg_window_position
	var sz = SettingsManager.cfg_window_size
	# Negative coordinates are legitimate: a monitor left of or above the
	# primary reports them. An absent or malformed store already falls back in
	# SettingsManager._window_vec, so there is no coordinate sentinel to filter.
	_set_window_position(pos)
	if sz.x >= MIN_WINDOW_W and sz.y >= MIN_WINDOW_H:
		DisplayServer.window_set_size(sz)


## A titlebar control is the shared icon-button treatment at the bar's own
## target size; `UiWidgets.icon_button` draws the glyph in a child Label (Button
## text with theme font overrides does not render PUA codepoints reliably) and
## names it. The size is set after construction so the bar's 36 px target wins
## over the shared floor.
func _make_titlebar_button(icon: String, callback: Callable, accessible_name: String) -> Button:
	var btn := UiWidgets.icon_button(icon, accessible_name)
	btn.mouse_filter = Control.MOUSE_FILTER_STOP
	btn.custom_minimum_size = Vector2(36, HEIGHT)
	btn.pressed.connect(callback)
	return btn


func _on_titlebar_gui_input(event: InputEvent):
	if event is InputEventMouseButton:
		# Godot sets `double_click` only on the second press, which also has
		# `pressed = true`, so this branch must win over the drag branch.
		if event.double_click and event.button_index == MOUSE_BUTTON_LEFT:
			toggle_fullscreen()
		elif event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			_start_window_drag()


## The OS drag call is a no-op headless; tests override this seam to prove a
## double-click press never reaches it.
func _start_window_drag():
	DisplayServer.window_start_drag()
