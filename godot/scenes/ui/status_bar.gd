class_name StatusBar
extends Control
# gpty Status Bar — bottom bar showing pane info, FPS, clock, and version.

const HEIGHT = 22.0

var _pane_label: Label
var _right_label: Label
var _bg: ColorRect = null
## Capture mode (see `tests/bench/ui_capture.gd`): a wall clock and a measured
## FPS are the only parts of this bar that change while nothing does, so two
## captures of one state would differ. Frozen readouts are display values
## only — nothing reads them back.
var _readouts_frozen := false

func _ready():
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size = Vector2(0, HEIGHT)

	_bg = ColorRect.new()
	_bg.name = "StatusBarBg"
	_bg.color = UiPalette.active().SURFACE_RAISED
	_bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_bg)

	# Left — active pane info
	_pane_label = Label.new()
	_pane_label.name = "PaneInfo"
	_pane_label.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	_pane_label.anchor_left = 0.0
	_pane_label.offset_left = 8
	_pane_label.offset_top = 2
	_pane_label.text = ""
	add_child(_pane_label)

	# Right — combined FPS + clock + version (single label, no layout drift)
	_right_label = Label.new()
	_right_label.name = "RightInfo"
	# 4.15:1 before the token set; TEXT_MUTED measures 6.35:1 on this bar.
	_right_label.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	_right_label.theme_type_variation = UiTheme.MUTED_LABEL
	_right_label.anchor_right = 1.0
	_right_label.offset_right = -8
	_right_label.offset_top = 2
	_right_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_right_label.text = ""
	add_child(_right_label)

	var clock_timer = Timer.new()
	clock_timer.name = "ClockTimer"
	clock_timer.wait_time = 1.0
	clock_timer.timeout.connect(_right_update)
	add_child(clock_timer)
	clock_timer.start()

	_version_text = "v" + GptyTerminal.get_app_version()
	_right_update()

## The bar's surface is a token, not a user colour, so a palette switch has to
## re-point it; the workspace calls this after rebuilding the Theme.
func apply_chrome_colors() -> void:
	if _bg:
		_bg.color = UiPalette.active().SURFACE_RAISED

func _right_update():
	if not _readouts_frozen:
		var t = Time.get_time_dict_from_system()
		_clock_text = "%02d:%02d:%02d" % [t.hour, t.minute, t.second]
	# Clock sits immediately left of the version; the FPS segment is the only
	# one that can still be empty (first frame, before the first sample) - and
	# the Performance tab can hide it entirely (`set_fps_visible`).
	var parts := PackedStringArray()
	if _fps_text != "" and _fps_visible:
		parts.append(_fps_text)
	parts.append(_clock_text)
	parts.append(_version_text)
	_right_label.text = "  |  ".join(parts)

var _fps_text: String = ""
var _fps: int = 0
## The Performance tab's "FPS in the status bar" switch (GUI-189). A
## customization, not a power lever: the workspace keeps sampling frames and the
## clock keeps its 1 Hz timer either way. The renderer note rides the segment.
var _fps_visible := true
## The renderer note that rides beside the FPS (empty on a GPU): on a software
## rasterizer the frame rate measures the CPU, and the number alone would be
## read as the app's paint cost.
var _render_note: String = ""
var _clock_text: String = ""
var _version_text: String = ""

func set_pane_info(label: String, type_name: String):
	var icon = PaneTypes.ALL.get(type_name, {}).get("icon", "?")
	_pane_label.text = "%s %s  %s" % [icon, label, type_name] if label != "" else ""

func set_fps(fps: int):
	if _readouts_frozen:
		return
	_fps = fps
	_refresh_fps_text()

## Show or hide the FPS segment (and the software-rasterizer note that rides
## it) per the Performance row, even while the live readouts are frozen for a
## capture.
func set_fps_visible(on: bool) -> void:
	if _fps_visible == on:
		return
	_fps_visible = on
	_right_update()

## Name the renderer the FPS was measured on. Called once at startup when the
## engine had to fall back to a software rasterizer; an empty note clears it.
func set_render_note(note: String):
	if note == _render_note:
		return
	_render_note = note
	if not _readouts_frozen:
		_refresh_fps_text()

func _refresh_fps_text():
	var text := "%d FPS" % _fps
	if _render_note != "":
		text += " · " + _render_note
	_fps_text = text
	_right_update()

## Pin the two live readouts so a viewport capture is repeatable.
##
## The clock ticks once a second and the FPS is whatever the frame produced,
## so the same state captured twice would otherwise never be pixel-identical.
## `tests/bench/ui_capture.gd` calls this before it saves the PNG; the values
## are placeholders, not measurements.
func freeze_readouts(clock_text := "00:00:00", fps_text := "60 FPS") -> void:
	_readouts_frozen = true
	_clock_text = clock_text
	_fps_text = fps_text
	var timer := get_node_or_null("ClockTimer")
	if timer:
		timer.stop()
	_right_update()