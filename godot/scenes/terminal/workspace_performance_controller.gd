class_name WorkspacePerformanceController
extends RefCounted
# Performance authority for GUI-157: FPS cap, background/unfocused cap,
# V-Sync/low-processor application, the screen-change watch and the startup
# renderer report. Constructed before `_ready()` with the live Session, a weak
# host for Timer parenting and a live StatusBar callback; no autoload or tree
# work in `_init`.

## How often the window's screen is re-read. A window moved between displays
## keeps the refresh rate its cap and every pane's cadence were resolved
## against; Godot raises `Window.dpi_changed` only on macOS and Wayland and has
## no screen-change signal, so a low-frequency poll is the portable notice. It is
## a timer, never a per-frame read.
const SCREEN_POLL_SECONDS := 2.0

var session: WorkspaceSession
var _host_ref: WeakRef
var _status_bar_for: Callable

## The display the frame cap and every pane's cadence were last resolved
## against, and the poll that notices a move.
var _last_screen: int = -1
var _last_rate: int = 0
var _screen_watch: Timer = null
## Records the requested V-Sync mode under the headless display server instead
## of calling `window_set_vsync_mode`, so the GUT suite needs no display.
var _applied_vsync := -1
## True while the window is behind another window or minimized (GUI-191): the
## cap drops to the unfocused value and the animated surfaces pause.
var _backgrounded := false

func _init(session_ref: WorkspaceSession, host: Node, status_bar_for: Callable) -> void:
	session = session_ref
	_host_ref = weakref(host)
	_status_bar_for = status_bar_for

func _apply_fps_setting() -> void:
	# GUI-191: one resolution for the focused base and the background cap, so
	# a display-rate move and a settings change reach the same effective value.
	Engine.max_fps = _effective_fps()

## The frame cap this window should render at right now: the focused value
## (`Native` resolves through `DisplayRate`), and while backgrounded the
## unfocused cap as a ceiling (or as the value when the focused cap is
## unlimited). `cfg_unfocused_fps == 0` (Unchanged) disables the whole branch.
func _effective_fps() -> int:
	var base: int
	if SettingsManager.cfg_max_fps == -1:
		# The window's screen, not the primary one: on a multi-monitor setup
		# the two refresh rates can differ, and the window is the one being
		# drawn (`DisplayRate` is the one reader, and the one seam).
		var rr := DisplayRate.current_rate()
		base = int(rr) if rr > 0 else 0
	else:
		base = SettingsManager.cfg_max_fps
	if _backgrounded and SettingsManager.cfg_unfocused_fps > 0:
		return SettingsManager.cfg_unfocused_fps if base == 0 \
			else mini(base, SettingsManager.cfg_unfocused_fps)
	return base

## The backgrounded flag, idempotent: only a real transition re-resolves the
## cap. `_backgrounded` starts false so no headless test is affected unless it
## calls this itself.
func _set_backgrounded(on: bool) -> void:
	if _backgrounded == on:
		return
	_backgrounded = on
	_apply_fps_setting()

## The size-change path, headless-safe: a window that is not minimized is
## cleared back to foregrounded only when the display server really says it is
## focused (headless answers otherwise, so the suite never lands backgrounded
## by accident). Focus notifications take the direct route instead - a merely
## unfocused, un-minimized window is exactly what GUI-191 must catch.
func _sync_background_state() -> void:
	if DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MINIMIZED:
		_set_backgrounded(true)
	elif DisplayServer.window_is_focused():
		_set_backgrounded(false)

## The Performance tab's live rows (GUI-189): the low-processor loop, V-Sync
## and the status-bar FPS segment. The renderer row is startup-only and lives
## in `user://override.cfg`, not here; the frame cap stays inside
## `_apply_fps_setting`, which GUI-191 makes focus-aware.
func _apply_performance_settings() -> void:
	OS.low_processor_usage_mode = SettingsManager.cfg_low_processor
	OS.low_processor_usage_mode_sleep_usec = SettingsManager.cfg_low_processor_sleep_usec
	if not SettingsManager._startup_vsync_disabled:
		var mode: int = SettingsManager.cfg_vsync
		if mode == DisplayServer.VSYNC_ADAPTIVE \
				and RenderingServer.get_current_rendering_method() == "gl_compatibility":
			# Godot 4.7's renderer matrix has no adaptive path on Compatibility:
			# apply On and keep the stored choice for when it can run.
			mode = DisplayServer.VSYNC_ENABLED
		if DisplayServer.get_name() == "headless":
			_applied_vsync = mode
		else:
			DisplayServer.window_set_vsync_mode(mode)
	var bar: StatusBar = _status_bar_for.call()
	if bar != null:
		bar.set_fps_visible(SettingsManager.cfg_show_fps)
	_apply_fps_setting()

## Start the low-frequency screen poll. The launch display is the baseline: the
## cap and cadence were just resolved against it, and `_ready` records it after
## the saved window position has landed.
func _start_screen_watch() -> void:
	_last_screen = DisplayRate.current_screen()
	_last_rate = int(DisplayRate.current_rate())
	_screen_watch = Timer.new()
	_screen_watch.name = "ScreenWatch"
	_screen_watch.wait_time = SCREEN_POLL_SECONDS
	_screen_watch.one_shot = false
	_screen_watch.timeout.connect(_check_display_change)
	var host: Node = _host_ref.get_ref() if _host_ref != null else null
	if host == null or not is_instance_valid(host) or not host.is_inside_tree():
		return
	host.add_child(_screen_watch)
	_screen_watch.start()

## A display move, or a rate change on the same screen: re-resolve the frame cap
## and every live terminal's sync cadence against the window's screen now.
## Hidden workspaces keep live panes, so they are included
## (`_on_settings_changed`'s walk). An explicit cap re-applies unchanged; an
## unchanged display costs one screen and rate read and nothing else.
func _check_display_change() -> void:
	var screen := DisplayRate.current_screen()
	var rate := int(DisplayRate.current_rate())
	# An unknown rate (headless, a driver answering 0, an X11 monitor query that
	# failed) is not a change on the same screen: keep the last resolution
	# instead of dropping to unlimited on one bad read. On X11 the engine logs
	# the failed read itself; a second gPTY line would only double a benign
	# message.
	# A screen move with no rate is a new display: it applies the unknown answer
	# (unlimited cap, 60 Hz pane fallback) until a read succeeds.
	if screen == _last_screen and (rate <= 0 or rate == _last_rate):
		return
	_last_screen = screen
	_last_rate = rate
	_apply_fps_setting()
	for ws in session.workspaces:
		for t in ws.tm.tiles:
			var body = ws.tm._find_body(t.wrapper)
			if body is TerminalPane:
				body.refresh_sync_interval()

## One line names the renderer the frame rate is measured on; a software
## fallback also marks the FPS readout, because on it the number is the CPU's.
## Deferred from `_ready` so the window carries its restored size.
func _report_renderer() -> void:
	if RendererInfo.report(UiEffects.ambient_id(), UiEffects.level()):
		var bar: StatusBar = _status_bar_for.call()
		if bar != null:
			bar.set_render_note(RendererInfo.NOTE)
