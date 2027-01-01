extends GutTest
# WindowChrome — the titlebar's brand cluster (GUI-197).
#
# The bar carries the app mark, the wordmark and the active workspace's pill,
# and the cluster must not steal pointer or keyboard from what the bar is for:
# a press anywhere on it drags the window (the bar is STOP, the cluster IGNORE,
# and only the pill is PASS so its tooltip hovers while the drag still
# reaches). The pill's width and visibility are the bar's own two rules, and
# the window controls remain the only focus stops.

var _host: Control
var _chrome: WindowChrome
var _bar: Control


class MouseSpy extends WindowChrome:
	var drags := 0
	var toggles := 0

	func _start_window_drag():
		drags += 1

	func toggle_fullscreen():
		toggles += 1


class PositionSpy extends WindowChrome:
	var positions: Array[Vector2i] = []

	func _set_window_position(pos: Vector2i) -> void:
		positions.append(pos)


func before_each():
	UiPalette.use(UiPalette.MODE_DARK)
	_host = Control.new()
	_host.theme = UiTheme.build()
	add_child_autofree(_host)
	_host.size = Vector2(1280, 800)
	_chrome = WindowChrome.new()
	_bar = _chrome.build(_host)
	# Nothing to free in `after_each`: the autofreed host owns the bar, and
	# WindowChrome is a RefCounted. `build` only touches
	# `DisplayServer.window_set_min_size` and `KeyboardFocus.ring`, both safe
	# headless.


func test_the_brand_carries_the_wordmark_and_the_mark():
	var wordmark := _bar.find_child("AppWordmark", true, false) as Label
	assert_not_null(wordmark, "the bar carries the wordmark")
	assert_eq(wordmark.text, "gPTY", "the wordmark spells the display name")
	var mark := _bar.find_child("AppMark", true, false) as TextureRect
	assert_not_null(mark, "the bar carries the app mark")
	if mark != null:
		assert_not_null(mark.texture, "the mark loads the app icon")


func test_the_brand_takes_no_pointer():
	assert_eq(_bar.mouse_filter, Control.MOUSE_FILTER_STOP,
		"the bar is the drag surface")
	var brand := _bar.find_child("Brand", true, false) as HBoxContainer
	assert_not_null(brand, "the cluster is one box")
	_assert_pointer(brand)


func _assert_pointer(node: Node) -> void:
	for child in node.get_children():
		if not child is Control:
			continue
		var c := child as Control
		if c.name == &"WorkspacePill":
			# PASS: the pill reports the hover (its tooltip opens) and still
			# propagates the press to the bar's drag.
			assert_eq(c.mouse_filter, Control.MOUSE_FILTER_PASS,
				"the pill hovers and still lets the bar drag")
		else:
			assert_eq(c.mouse_filter, Control.MOUSE_FILTER_IGNORE,
				"%s takes no pointer" % c.name)
		_assert_pointer(c)


func test_set_workspace_shows_the_pill():
	await wait_frames(1)
	_chrome.set_workspace("Work")
	var pill := _bar.find_child("WorkspacePill", true, false) as PanelContainer
	var name_label := _bar.find_child("WorkspaceName", true, false) as Label
	assert_true(pill.visible, "a named workspace shows the pill")
	assert_eq(name_label.text, "Work", "the pill reads the workspace name")
	assert_eq(pill.tooltip_text, "Workspace: Work",
		"the pill's tooltip names what it is")
	assert_eq(name_label.accessibility_name, "Workspace Work",
		"the name is announced with its role word")
	assert_eq(name_label.accessibility_live, A11y.LIVE_POLITE,
		"switching workspaces announces politely")


func test_an_empty_workspace_hides_the_pill():
	await wait_frames(1)
	_chrome.set_workspace("Work")
	_chrome.set_workspace("")
	var pill := _bar.find_child("WorkspacePill", true, false)
	var name_label := _bar.find_child("WorkspaceName", true, false) as Label
	assert_false(pill.visible,
		"a first launch with no workspace keeps the brand plain")
	assert_eq(name_label.text, "", "the pill carries no stale name")


func test_the_narrow_bar_drops_the_pill_then_the_wordmark():
	await wait_frames(1)
	_chrome.set_workspace("Work")
	var pill := _bar.find_child("WorkspacePill", true, false)
	var wordmark := _bar.find_child("AppWordmark", true, false)
	assert_true(pill.visible and wordmark.visible, "wide shows both")
	_host.size = Vector2(419, 800)
	await wait_frames(1)
	assert_false(pill.visible, "the pill goes first: the controls need the room")
	assert_true(wordmark.visible, "the wordmark survives until 260")
	_host.size = Vector2(259, 800)
	await wait_frames(1)
	assert_false(wordmark.visible, "a very narrow bar keeps only the mark")
	_host.size = Vector2(500, 800)
	await wait_frames(1)
	assert_true(pill.visible and wordmark.visible,
		"widening again brings both back")


## GUI-220: the wordmark sits on the user's bar colour, so its ink is derived
## at build and re-pushed with the bar; the pill keeps its opaque plate.
func test_the_wordmark_ink_follows_the_bar_colour():
	var wordmark := _bar.find_child("AppWordmark", true, false) as Label
	assert_eq(wordmark.get_theme_color("font_color"),
		UiPalette.readable_ink(SettingsManager.cfg_title_bar_bg),
		"the wordmark answers with derived ink at build")
	var original: Color = SettingsManager.cfg_title_bar_bg
	SettingsManager.cfg_title_bar_bg = Color("d6d7dd")
	_chrome.apply_bar_colors()
	var ink := wordmark.get_theme_color("font_color")
	assert_eq(ink, UiPalette.readable_ink(Color("d6d7dd")),
		"a light bar under dark chrome gets the readable ink")
	assert_gte(UiTokens.contrast_ratio(ink, Color("d6d7dd")), 4.5,
		"the derived ink clears the pair minimum on the light bar")
	SettingsManager.cfg_title_bar_bg = original
	_chrome.apply_bar_colors()


## GUI-244: Godot marks only the second press of a double-click with
## `double_click`, and that press still carries `pressed = true`, so the
## handler must test the double-click branch before the drag branch.
func test_the_second_press_of_a_double_click_toggles_without_dragging():
	var spy := MouseSpy.new()
	var first := InputEventMouseButton.new()
	first.button_index = MOUSE_BUTTON_LEFT
	first.pressed = true
	spy._on_titlebar_gui_input(first)
	assert_eq(spy.drags, 1, "the first press starts the window drag")
	assert_eq(spy.toggles, 0, "a single press does not toggle fullscreen")

	var second := InputEventMouseButton.new()
	second.button_index = MOUSE_BUTTON_LEFT
	second.pressed = true
	second.double_click = true
	spy._on_titlebar_gui_input(second)
	assert_eq(spy.toggles, 1, "the double-click press toggles fullscreen")
	assert_eq(spy.drags, 1, "the double-click press must not start another drag")


## GUI-250: a monitor left of or above the primary reports negative global
## coordinates; the restore must apply them instead of letting the server pick
## a default.
func test_restore_position_accepts_negative_monitor_coordinates():
	var spy := PositionSpy.new()
	var saved_pos := SettingsManager.cfg_window_position
	var saved_size := SettingsManager.cfg_window_size
	SettingsManager.cfg_window_position = Vector2i(-1920, -200)
	SettingsManager.cfg_window_size = Vector2i(1200, 800)
	spy.restore_position()
	SettingsManager.cfg_window_position = saved_pos
	SettingsManager.cfg_window_size = saved_size
	assert_eq(spy.positions.size(), 1, "the saved position reaches the display server")
	assert_eq(spy.positions[0], Vector2i(-1920, -200),
		"a window on a negative-coordinate monitor restores there")


func test_the_bar_adds_no_focus_stop():
	_bar.visible = true
	await wait_frames(1)
	# The walk skips a hidden bar, and `build` rings the three controls while
	# they are still reachable; the brand must not join the ring.
	assert_eq(KeyboardFocus.reachable_children(_chrome._controls).size(), 3,
		"the window controls remain the bar's only stops")
