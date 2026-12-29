extends BasePersistenceManager

const SETTINGS_FILE = "user://settings.json"
const RENDERER_OVERRIDE_FILE = "user://override.cfg"

## The window modes, in the order the index means them: the desktop's own frame,
## gPTY's borderless title bar, fullscreen. The stored value is the index, so
## these labels are display-only and an old settings file needs no migration.
const WINDOW_MODE_LABELS := ["System Frame", "Borderless", "Fullscreen"]
## What the window-mode dropdown is, and one sentence per mode saying what it
## draws (`WindowChrome.apply_mode` is what the values actually do).
const WINDOW_MODE_TITLE := "Window Mode"
const WINDOW_MODE_HINT := "System Frame: the desktop draws the window frame and its controls. Borderless: gPTY's own title bar, with no desktop frame. Fullscreen: fills the screen and keeps that title bar."
## The chrome's colour mode: an index into `APPEARANCE_LABELS`.
const APPEARANCE_DARK := 0
const APPEARANCE_LIGHT := 1
const APPEARANCE_SYSTEM := 2
const APPEARANCE_LABELS := ["Dark", "Light", "Follow system"]
## The terminal's own ground: the scheme background exactly, or a two-stop
## gradient from `UiTokens.backdrop_stop`. The stored value is the index.
const BACKDROP_FLAT := 0
const BACKDROP_GRADIENT := 1
const BACKDROP_LABELS := ["Flat", "Gradient"]
const BACKDROP_HINT := "Flat paints the scheme's background behind the grid. Gradient moves the top stop 6 % toward white (dark ground) or black (light ground) and falls back to the exact background at the bottom; Gradient carries under an ambient effect, which adds its tint above it. Text, selection and coloured cells keep their exact colours."
## The UI colour settings that default to a token, keyed by settings key. A
## stored value equal to either set's default has never been customised, so a
## palette switch carries it instead of pinning the surface it was saved from.
const CHROME_COLOR_TOKENS := {
	"wrapper_bg": "BG",
	"title_bar_bg": "SURFACE_RAISED",
	"wrapper_border": "BORDER",
	"sidebar_bg": "SIDEBAR",
	"focus_border": "TERMINAL_FOCUS",
	"selection": "SELECTION",
	"scrollback_indicator": "SCROLLBACK_INDICATOR",
	"agent_working": "ACCENT",
	"agent_attention": "WARNING",
	"agent_completed": "SUCCESS",
	"agent_failed": "DANGER",
}
## The UI-scale steps the Appearance picker offers, in percent. 100 is the
## layout every measurement and screenshot was taken at; the ceiling matches the
## loader's clamp so a stored value cannot exceed what the picker can show.
const UI_SCALE_PRESETS := [100, 110, 125, 150, 175, 200]
## Window opacity, in percent: 100 is an opaque window, and below it the app is
## drawn at that alpha so the desktop shows through, where the display server
## can make the window per-pixel transparent
## (`WindowChrome.transparency_supported`). The picker, the loader clamp and
## `WindowChrome.opacity_alpha` read these.
const OPACITY_MIN := 40
const OPACITY_MAX := 100
const OPACITY_DEFAULT := 100
const OPACITY_PRESETS := [100, 95, 90, 85, 80, 75, 70, 60, 50, 40]
## The renderer ids gPTY offers, their display names, and the shipped project
## default. `RENDERER_DEFAULT` is the override writer's remove-on-default rule:
## a release that changes the project's `rendering/rendering_method` changes
## this constant and migrates the stored value in the same commit (a test pins
## the pair). The store and `user://override.cfg` keep the ids.
const RENDERER_DEFAULT := "forward_plus"
const RENDERER_IDS := ["forward_plus", "mobile", "gl_compatibility"]
const RENDERER_LABELS := {
	"forward_plus": "Forward+",
	"mobile": "Mobile",
	"gl_compatibility": "Compatibility",
}
## The Performance preset table (GUI-189): six quality columns, no stored
## preset. `active_perf_preset()` derives the label from the values so an
## edited row cannot leave a preset lying; the frame cap, V-Sync, the status
## bar FPS segment and the sleep length stay user choices outside the table.
const PERF_PRESET_LABELS := {
	"quality": "Quality",
	"balanced": "Balanced",
	"memory_saver": "Memory saver",
	"custom": "Custom",
}
const PERF_PRESETS := {
	"quality": {"renderer": "forward_plus", "graph_msaa": 1, "graph_scale": 100,
		"graph_glow": true, "graph_fog": true, "low_processor": false},
	"balanced": {"renderer": "forward_plus", "graph_msaa": 0, "graph_scale": 100,
		"graph_glow": true, "graph_fog": false, "low_processor": true},
	"memory_saver": {"renderer": "gl_compatibility", "graph_msaa": 0, "graph_scale": 75,
		"graph_glow": false, "graph_fog": false, "low_processor": true},
}
const GRAPH_SCALE_CHOICES := [100, 75, 50]
## How the downscaled graph buffer is enlarged again (GUI-192). Bilinear is
## the one mode every renderer accepts; FSR is the sharper upscale for the
## thin rings and link edges, but it is a Forward+ feature. Outside the
## preset table: no quality preset overrides the upscale choice.
const GRAPH_UPSCALE_IDS := ["bilinear", "fsr"]
## The unfocused frame-cap picker's steps (GUI-191). A value outside the set -
## a hand-edited file - falls back to 30, never to itself: the picker must be
## able to show what is stored. `0` means Unchanged (keep the focused cap).
const UNFOCUSED_FPS_CHOICES := [0, 30, 15, 5]

var cfg_cursor_shape := 0
var cfg_cursor_blink := true
var cfg_cursor_blink_speed := 0.5
var cfg_scroll_lines := 3
var cfg_history_lines := 10000
var cfg_default_rows := 24
var cfg_default_cols := 80
var cfg_beam_width := 2
var cfg_underline_height := 3
# The palette is not constant, so these defaults are `apply_appearance()`'s to
# re-derive: they start on the dark set (or whatever is active when the autoload
# is created) and follow the mode until the user picks a colour.
var cfg_wrapper_bg: Color = _chrome_default("wrapper_bg")
var cfg_title_bar_bg: Color = _chrome_default("title_bar_bg")
var cfg_wrapper_border: Color = _chrome_default("wrapper_border")
var cfg_sidebar_bg: Color = _chrome_default("sidebar_bg")
var cfg_focus_border: Color = _chrome_default("focus_border")
var cfg_selection: Color = _chrome_default("selection")
var cfg_scrollback_indicator: Color = _chrome_default("scrollback_indicator")
## The agent-state colours drive the title-bar badge, the pane aura and the
## attention flare together; a picked alpha caps the animated aura while the
## badge ink stays opaque.
var cfg_agent_working: Color = _chrome_default("agent_working")
var cfg_agent_attention: Color = _chrome_default("agent_attention")
var cfg_agent_completed: Color = _chrome_default("agent_completed")
var cfg_agent_failed: Color = _chrome_default("agent_failed")
## The terminal colour scheme the resolved appearance selects. Two slots
## rather than one: `Dark`/`Light`/`Follow system` already decides the chrome,
## and the terminal joins that decision instead of carrying a second switch.
## An empty light slot follows the dark one, so a single scheme still works.
var cfg_scheme_dark := ""
var cfg_scheme_light := ""
var cfg_max_fps := 0
## The Performance section's store (GUI-189). `cfg_renderer` is startup-only
## (it reaches the engine through `user://override.cfg`); the graph rows are
## applied live by `VaultGraph3D`, the rest by `WorkspacePerformanceController._apply_performance_settings`.
var cfg_renderer := RENDERER_DEFAULT
var cfg_graph_msaa := 1
var cfg_graph_scale := 100
var cfg_graph_upscale := "bilinear"
var cfg_graph_glow := true
var cfg_graph_fog := true
var cfg_low_processor := false
var cfg_low_processor_sleep_usec := 6900
var cfg_vsync := DisplayServer.VSYNC_ENABLED
var cfg_show_fps := true
## The frame cap while the window is behind another window or minimized
## (GUI-191). A display preference like the cap and V-Sync: outside the preset.
var cfg_unfocused_fps := 30
## True when the engine booted with V-Sync already off - the bench flag
## `--disable-vsync` is consumed from `OS.get_cmdline_args()` before any script
## can see it, so the flag's effect (a disabled window V-Sync at start-up,
## which Godot gives no other way) is the detector. Recorded in `_on_init`,
## before the first apply can move the mode. Headless runs answer a default
## mode and are never blocked, so the GUT suite always exercises the live path.
var _startup_vsync_disabled := false
## The method the `user://override.cfg` carried when this process started.
## Read once in `_on_init()` before the override writer can rewrite the file,
## so the pending label can tell a real engine fallback from "restart needed".
var _startup_renderer_requested := ""
## The stored renderer at start-up: the value the engine ran *without* a file
## or a flag. A running method that differs from it with no file is a launch
## flag's doing (`RendererInfo.launch_override`), because the engine hides
## its own flags from `OS.get_cmdline_args()`.
var _startup_renderer_cfg := RENDERER_DEFAULT
var cfg_font_path := "res://fonts/DejaVuSansMono.ttf"
var cfg_font_size := 14
## Inset between a terminal pane's tile edge and its grid, per side, logical
## px. Applied by shrinking the fitted grid, never by offsetting the draw.
var cfg_terminal_padding := PaneTypes.TERMINAL_PADDING_DEFAULT
var cfg_shell_command := default_shell_command()
var cfg_window_mode := 0
## The window's own opacity, in percent. Applied by `WindowChrome.apply_opacity`
## where the display server can make the window transparent; the System row is
## hidden where it cannot.
var cfg_window_opacity := OPACITY_DEFAULT
var cfg_show_titlebar := true
var cfg_window_position := Vector2i(100, 100)
var cfg_window_size := Vector2i(1920, 1080)
var cfg_shell_env := ""
var cfg_reasoning_max_turns := 16
var cfg_reasoning_max_turn_bytes := 65536
var cfg_check_updates := true
## Percent; the whole interface scales by this against the 100 % layout.
var cfg_ui_scale := 100
## Which chrome colour set is active: `APPEARANCE_DARK`, `APPEARANCE_LIGHT`, or
## `APPEARANCE_SYSTEM` (the desktop's own preference).
var cfg_appearance_mode := APPEARANCE_DARK
## Which pane animations play (Off/Subtle/Full) and which animation each
## transition uses. `PaneTransitions` resolves the stored ids and clamps the
## per-animation properties; the empty dictionaries here resolve to the
## registry defaults, which is also what a store without the keys means.
var cfg_motion := UiMotion.SUBTLE
var cfg_pane_animation := {}
var cfg_pane_animation_params := {}
## The ambient effect behind terminal text (a closed `UiEffects` id) and its
## intensity (Off/Subtle/Full). Off by default; the id is kept while the
## intensity is Off, so turning the intensity up restores the last choice.
var cfg_effect := UiEffects.DEFAULT_AMBIENT
var cfg_effect_intensity := UiEffects.OFF
## Which ground carries the ambient effect: `UiEffects.SCOPE_PANES`,
## `SCOPE_BOTH` or `SCOPE_SIDEBAR`. The pane broadcast is gated by it
## (`pane_ambient_id()`); reactive cues are not.
var cfg_effect_scope := UiEffects.SCOPE_PANES
## The terminal's ground: `BACKDROP_FLAT` (the scheme background exactly) or
## `BACKDROP_GRADIENT` (its two-stop backdrop). Pushed by `apply_to_terminal`.
var cfg_backdrop := BACKDROP_FLAT
## The default theme for a wiki pane's link map, loaded through
## `GraphTheme.normalize`; a pane's own `graph_theme` choice wins over it.
var cfg_wiki_graph_theme := "default"
## Concept name -> `{"shape", "tone"}` rule (`UiEffects.REACTIVE`/`TONES`),
## empty by default. `UiEffects.sanitize_reactive` owns the cap and the closed
## values, normalizing legacy string values on load.
var cfg_reactive_effects := {}
## Whether reactive cues fire at all. The Appearance tab's Reactive-effects
## master; ambient intensity is a separate decision, so one switch does not
## silence the other. True by default: a 0.8.7 store has no such key and cues
## always fired.
var cfg_reactive_effects_enabled := true
## Whether an agent-state aura breathes on the pane frame while a pane's badge
## is working or needs attention. A display preference: off draws nothing and
## Motion Off also silences it.
var cfg_agent_aura := true

## The foldable sidebar sections, in the order the sidebar stacks them. These ids
## are the `sidebar_folded` vocabulary: a stored value that is not in this list is
## a store written by another build and is dropped on load.
const SIDEBAR_SECTIONS := ["workspaces", "profiles", "panes"]
## The sidebar's two positions, persisted as the index: the full column and an
## icon rail whose icons open one section flyout. `Sidebar.set_mode` and the
## System tab's Sidebar row both read these.
const SIDEBAR_EXPANDED := 0
const SIDEBAR_ICONS := 1
const SIDEBAR_MODE_LABELS := ["Expanded", "Icons"]
## Which sections the user folded, by id (`SIDEBAR_SECTIONS`). The sidebar's
## own positions live in `cfg_sidebar_mode` below; this is only the
## per-section fold.
var cfg_sidebar_folded: Array[String] = []
## The sidebar's current position (`SIDEBAR_EXPANDED` by default). Chrome: no
## pane draw reads it, so a change writes the file without `settings_changed`.
var cfg_sidebar_mode := SIDEBAR_EXPANDED
## The Settings rail's two positions: its measured label column or the 48 px
## icon column. Chrome-only, like the sidebar mode; the panel applies it.
const SETTINGS_RAIL_TEXT := 0
const SETTINGS_RAIL_ICONS := 1
var cfg_settings_rail := SETTINGS_RAIL_TEXT

## Emitted when the resolved mode moves — a settings save, or the desktop theme
## flipping while `Follow system` is selected. The workspace rebuilds its Theme
## and re-pushes every colour it owns.
signal appearance_changed(is_dark: bool)

## The window mode as a reader hears it, from the same table the sidebar's
## dropdown fills from: the Feedback issue's build block names the mode without
## re-indexing the array, and it stays in step with the dropdown by construction.
func window_mode_label() -> String:
	return WINDOW_MODE_LABELS[clampi(cfg_window_mode, 0, WINDOW_MODE_LABELS.size() - 1)]

func is_sidebar_folded(section_id: String) -> bool:
	return cfg_sidebar_folded.has(section_id)

## Record one section's fold and write it. A fold is chrome: nothing a pane draws
## reads it, so the save stays off `settings_changed`.
func set_sidebar_folded(section_id: String, folded: bool) -> void:
	if not SIDEBAR_SECTIONS.has(section_id) or is_sidebar_folded(section_id) == folded:
		return
	if folded:
		cfg_sidebar_folded.append(section_id)
	else:
		cfg_sidebar_folded.erase(section_id)
	_save_settings_file()

## Record the sidebar's position and write it. Like a fold, a mode is chrome:
## no pane draw reads it, so the signature stays off `settings_changed`.
func set_sidebar_mode(mode: int) -> void:
	var clamped := clampi(mode, SIDEBAR_EXPANDED, SIDEBAR_ICONS)
	if cfg_sidebar_mode == clamped:
		return
	cfg_sidebar_mode = clamped
	_save_settings_file()

## Record the Settings rail's position and write it. Chrome-only, like the
## sidebar mode: no pane draw reads it, so the signature stays off
## `settings_changed`.
func set_settings_rail(mode: int) -> void:
	var clamped := clampi(mode, SETTINGS_RAIL_TEXT, SETTINGS_RAIL_ICONS)
	if cfg_settings_rail == clamped:
		return
	cfg_settings_rail = clamped
	_save_settings_file()

## A stored `sidebar_folded` list, reduced to ids this build has a section for, in
## registry order and without duplicates - a hand-edited file cannot fold a
## section that does not exist, and cannot make the list disagree with the panel.
static func _sidebar_folded_from(raw: Array) -> Array[String]:
	var out: Array[String] = []
	for id in SIDEBAR_SECTIONS:
		var section_id := str(id)
		if raw.has(section_id):
			out.append(section_id)
	return out

## The desktop's dark-mode answer. A seam, so a test can model a desktop that
## reports light, dark, or nothing at all — a platform or a session without the
## query answers `true`, the app's own default.
var system_is_dark: Callable = func() -> bool:
	return DisplayServer.is_dark_mode() if DisplayServer.is_dark_mode_supported() else true

## -1 until the first `apply_appearance()`, so that call always resolves.
var _applied_appearance := -1

## The shell a fresh install opens panes with.
##
## Windows ships no POSIX shell at a predictable path, so a `/bin/bash` default
## there made `GptyTerminal.start_shell` refuse every pane — the path contains a
## separator and is not absolute on Windows, which `validate_executable` rejects
## ("relative executable path") — and the user got a pane that never ran
## anything. `%COMSPEC%` is the interpreter Windows itself would use; the bare
## name is the fallback when it is unset.
static func default_shell_command() -> String:
	if OS.get_name() == "Windows":
		var comspec := OS.get_environment("COMSPEC")
		return comspec if comspec != "" else "cmd.exe"
	return "/bin/bash"

signal settings_changed

func _on_init():
	load_settings()
	if DisplayServer.get_name() != "headless":
		_startup_vsync_disabled = (
			DisplayServer.window_get_vsync_mode() == DisplayServer.VSYNC_DISABLED
		)
	# Read the file's request before the writer can rewrite it, so the pending
	# label can distinguish "the engine fell back" from "a restart is needed".
	_startup_renderer_requested = _read_override_renderer()
	_startup_renderer_cfg = cfg_renderer
	_write_renderer_override()
	apply_ui_scale()
	var window := get_window()
	if window != null and not window.size_changed.is_connected(_on_window_resized):
		window.size_changed.connect(_on_window_resized)
	apply_appearance()
	# The desktop theme flip arrives through the engine's message loop; the
	# dispatch is deferred so the palette switch runs on the main thread like
	# every other settings apply.
	if DisplayServer.is_dark_mode_supported():
		DisplayServer.set_system_theme_change_callback(_on_system_theme_changed)

func _on_system_theme_changed() -> void:
	if cfg_appearance_mode == APPEARANCE_SYSTEM:
		apply_appearance.call_deferred()

## The scheme path the resolved appearance selects. An empty light slot follows
## the dark one, so one chosen scheme styles both modes.
func active_scheme_path() -> String:
	if is_dark_appearance():
		return cfg_scheme_dark
	return cfg_scheme_light if cfg_scheme_light != "" else cfg_scheme_dark

## Parse a scheme file and keep a validated native copy under `user://schemes/`.
## Returns `{ok, path, error}`; the copy is what the picker lists and what a
## pane reads, so the source file can move or be deleted afterwards.
##
## The source is untrusted input: `TextRead.read_prefix` is the one gate for a
## real absolute path (regular file, capped read), and the parser owns the
## closed-key and format checks. The copy is written through `_write_text`, the
## same random-name + 0600 writer every store uses.
func import_scheme(source_path: String) -> Dictionary:
	if not BasePersistenceManager.is_real_absolute_path(source_path):
		return {"ok": false, "path": "", "error": "Choose a scheme file on disk."}
	var read := TextRead.read_prefix(source_path, SchemeLibrary.MAX_BYTES)
	if not read.ok:
		return {"ok": false, "path": "", "error": "The scheme file could not be read."}
	if read.truncated:
		return {"ok": false, "path": "", "error": "The file is larger than 16 KiB."}
	var parsed := SchemeLibrary.parse_text(str(read.text), source_path.get_file())
	if not parsed.get("ok", false):
		return {"ok": false, "path": "", "error": str(parsed.get("error", "This file is not a colour scheme."))}
	if not SchemeLibrary.ensure_user_dir():
		return {"ok": false, "path": "", "error": "The colour-scheme folder could not be created."}
	var id := SchemeLibrary.unique_user_id(str(parsed.get("name", "")))
	if id == "":
		return {"ok": false, "path": "", "error": "Too many imported schemes share that name."}
	var target := SchemeLibrary.user_dir.path_join(id + ".json")
	if not _write_text(target, str(parsed.get("json", ""))):
		return {"ok": false, "path": "", "error": "Could not write %s." % target}
	SchemeLibrary.reset()
	return {"ok": true, "path": target, "error": ""}

## Whether the chrome should be dark right now.
func is_dark_appearance() -> bool:
	match cfg_appearance_mode:
		APPEARANCE_LIGHT:
			return false
		APPEARANCE_SYSTEM:
			return bool(system_is_dark.call())
		_:
			return true

## Resolve the mode, select the palette, and carry every uncustomised chrome
## colour to it. Idempotent: the signal fires only when the answer moves, so a
## settings save that did not touch the appearance costs no theme rebuild.
func apply_appearance() -> void:
	var dark := is_dark_appearance()
	UiPalette.use(UiPalette.MODE_DARK if dark else UiPalette.MODE_LIGHT)
	_carry_chrome_defaults()
	if _applied_appearance != -1 and (_applied_appearance == 1) == dark:
		return
	_applied_appearance = 1 if dark else 0
	appearance_changed.emit(dark)

## A chrome colour equal to either set's default has never been chosen by the
## user, so it follows the new set instead of pinning the surface it was loaded
## from (a store written by a light run still switches back to dark).
func _carry_chrome_defaults() -> void:
	for key in CHROME_COLOR_TOKENS:
		var token: String = CHROME_COLOR_TOKENS[key]
		var current: Color = get("cfg_" + key)
		if current == UiPalette.dark().color(token) or current == UiPalette.light().color(token):
			set("cfg_" + key, UiPalette.active().color(token))

func load_settings():
	var d = _read_file(SETTINGS_FILE)
	if d.is_empty(): return
	# Every key goes through a typed read: the `_cfg_*` variables are typed, and
	# GDScript raises on assigning a wrongly typed JSON value to one, which
	# aborted the loader and silently dropped every key after it (and the next
	# save then wrote the defaults back over the file).
	cfg_cursor_shape = _as_int(d, "cursor_shape", 0)
	cfg_cursor_blink = _as_bool(d, "cursor_blink", true)
	cfg_cursor_blink_speed = _as_float(d, "cursor_blink_speed", 0.5)
	cfg_scroll_lines = _as_int(d, "scroll_lines", 3)
	cfg_history_lines = clampi(_as_int(d, "history_lines", 10000), 100, 100000)
	cfg_default_rows = _as_int(d, "default_rows", 24)
	cfg_default_cols = _as_int(d, "default_cols", 80)
	cfg_beam_width = _as_int(d, "beam_width", 2)
	cfg_underline_height = _as_int(d, "underline_height", 3)
	cfg_wrapper_bg = _color_from_hex(_as_string(d, "wrapper_bg", ""), _chrome_default("wrapper_bg"))
	cfg_title_bar_bg = _color_from_hex(_as_string(d, "title_bar_bg", ""), _chrome_default("title_bar_bg"))
	cfg_wrapper_border = _color_from_hex(_as_string(d, "wrapper_border", ""), _chrome_default("wrapper_border"))
	cfg_sidebar_bg = _color_from_hex(_as_string(d, "sidebar_bg", ""), _chrome_default("sidebar_bg"))
	cfg_focus_border = _color_from_hex(_as_string(d, "focus_border", ""), _chrome_default("focus_border"))
	cfg_selection = _color_from_hex(_as_string(d, "selection", ""), _chrome_default("selection"))
	cfg_scrollback_indicator = _color_from_hex(_as_string(d, "scrollback_indicator", ""), _chrome_default("scrollback_indicator"))
	cfg_agent_working = _color_from_hex(_as_string(d, "agent_working", ""), _chrome_default("agent_working"))
	cfg_agent_attention = _color_from_hex(_as_string(d, "agent_attention", ""), _chrome_default("agent_attention"))
	cfg_agent_completed = _color_from_hex(_as_string(d, "agent_completed", ""), _chrome_default("agent_completed"))
	cfg_agent_failed = _color_from_hex(_as_string(d, "agent_failed", ""), _chrome_default("agent_failed"))
	# `color_scheme` is the pre-0.8.6 single-path key: read it once as the dark
	# slot, so an existing choice survives the upgrade; the next save writes the
	# pair and drops the old key.
	cfg_scheme_dark = _as_string(d, "scheme_dark", _as_string(d, "color_scheme", ""))
	cfg_scheme_light = _as_string(d, "scheme_light", "")
	cfg_max_fps = _as_int(d, "max_fps", 0)
	cfg_renderer = _as_string(d, "renderer", RENDERER_DEFAULT)
	if not RENDERER_IDS.has(cfg_renderer):
		cfg_renderer = RENDERER_DEFAULT
	cfg_graph_msaa = clampi(_as_int(d, "graph_msaa", 1), 0, 3)
	cfg_graph_scale = _as_int(d, "graph_scale", 100)
	if not GRAPH_SCALE_CHOICES.has(cfg_graph_scale):
		cfg_graph_scale = 100
	cfg_graph_upscale = _as_string(d, "graph_upscale", "bilinear")
	if not GRAPH_UPSCALE_IDS.has(cfg_graph_upscale):
		cfg_graph_upscale = "bilinear"
	cfg_graph_glow = _as_bool(d, "graph_glow", true)
	cfg_graph_fog = _as_bool(d, "graph_fog", true)
	cfg_low_processor = _as_bool(d, "low_processor", false)
	cfg_low_processor_sleep_usec = clampi(_as_int(d, "low_processor_sleep_usec", 6900), 1000, 20000)
	cfg_vsync = clampi(_as_int(d, "vsync", DisplayServer.VSYNC_ENABLED), 0, 2)
	cfg_show_fps = _as_bool(d, "show_fps", true)
	var unfocused_fps := _as_int(d, "unfocused_fps", 30)
	cfg_unfocused_fps = unfocused_fps if UNFOCUSED_FPS_CHOICES.has(unfocused_fps) else 30
	cfg_window_mode = _as_int(d, "window_mode", 0)
	cfg_window_opacity = clampi(_as_int(d, "window_opacity", OPACITY_DEFAULT), OPACITY_MIN, OPACITY_MAX)
	cfg_show_titlebar = _as_bool(d, "show_titlebar", true)
	cfg_window_position = _window_vec(d, "window_position", Vector2i(100, 100))
	cfg_window_size = _window_vec(d, "window_size", Vector2i(1920, 1080))
	cfg_font_path = _as_string(d, "font_path", "res://fonts/DejaVuSansMono.ttf")
	cfg_font_size = _as_int(d, "font_size", 14)
	cfg_terminal_padding = clampi(_as_int(d, "terminal_padding", PaneTypes.TERMINAL_PADDING_DEFAULT),
		0, PaneTypes.TERMINAL_PADDING_MAX)
	cfg_shell_command = _as_string(d, "shell_command", default_shell_command())
	cfg_shell_env = _as_string(d, "shell_env", "")
	cfg_reasoning_max_turns = clampi(_as_int(d, "reasoning_max_turns", 16), 1, 64)
	cfg_reasoning_max_turn_bytes = clampi(_as_int(d, "reasoning_max_turn_bytes", 65536), 4096, 1048576)
	cfg_check_updates = _as_bool(d, "check_updates", true)
	# The floor is 100: the setting exists to make the interface bigger on a
	# dense display, and a stored value below it would lay the UI out smaller
	# than the layout was ever measured at.
	cfg_ui_scale = clampi(_as_int(d, "ui_scale", 100), 100, UI_SCALE_PRESETS.max())
	cfg_appearance_mode = clampi(_as_int(d, "appearance_mode", APPEARANCE_DARK), APPEARANCE_DARK, APPEARANCE_SYSTEM)
	cfg_sidebar_folded = _sidebar_folded_from(_as_array(d, "sidebar_folded", []))
	# A store written by the three-position build can hold `2` (the removed
	# collapsed handle): the clamp opens it as the icon rail, the closest
	# surviving position.
	cfg_sidebar_mode = clampi(_as_int(d, "sidebar_mode", SIDEBAR_EXPANDED),
		SIDEBAR_EXPANDED, SIDEBAR_ICONS)
	cfg_settings_rail = clampi(_as_int(d, "settings_rail", SETTINGS_RAIL_TEXT),
		SETTINGS_RAIL_TEXT, SETTINGS_RAIL_ICONS)
	# Motion is a closed vocabulary: an id this build does not know, or one that
	# serves another transition, falls back to the kind's default, and a
	# property outside its schema range is clamped. A store from another build
	# never reaches a tween.
	cfg_motion = clampi(_as_int(d, "motion", UiMotion.SUBTLE), UiMotion.OFF, UiMotion.FULL)
	cfg_pane_animation = PaneTransitions.sanitize_choices(_as_dict(d, "pane_animations", {}))
	cfg_pane_animation_params = PaneTransitions.sanitize_params_store(_as_dict(d, "pane_animation_params", {}))
	# Ambient effects are the same closed-vocabulary shape: an unknown id falls
	# back to the table's default, the intensity is clamped to the picker, and
	# a reactive map keeps only ids the table carries.
	cfg_effect = UiEffects.sanitize_ambient(_as_string(d, "effect", UiEffects.DEFAULT_AMBIENT))
	cfg_effect_intensity = clampi(_as_int(d, "effect_intensity", UiEffects.OFF),
		UiEffects.OFF, UiEffects.FULL)
	cfg_effect_scope = clampi(_as_int(d, "effect_scope", UiEffects.SCOPE_PANES),
		UiEffects.SCOPE_PANES, UiEffects.SCOPE_SIDEBAR)
	cfg_reactive_effects = UiEffects.sanitize_reactive(_as_dict(d, "reactive_effects", {}))
	cfg_reactive_effects_enabled = _as_bool(d, "reactive_effects_enabled", true)
	var raw_agent_aura = d.get("agent_aura", true)
	cfg_agent_aura = raw_agent_aura if raw_agent_aura is bool else true
	cfg_backdrop = clampi(_as_int(d, "backdrop", BACKDROP_FLAT),
		BACKDROP_FLAT, BACKDROP_GRADIENT)
	cfg_wiki_graph_theme = GraphTheme.normalize(
		_as_string(d, "wiki_graph_theme", "default"))

func save_settings():
	# The startup renderer rides its own two-line file, written atomically:
	# never from `_save_settings_file` (sidebar folds use that path), so the
	# override only moves when a real save happens.
	_write_renderer_override()
	_save_settings_file()
	# The palette follows the setting before anyone hears about the save, so a
	# listener that pushes colours reads the set this file just chose.
	apply_appearance()
	settings_changed.emit()

## Write the store without announcing it. Only state no listener acts on uses
## this (`set_sidebar_folded`): `settings_changed` re-applies terminal settings
## to every pane in every workspace and re-applies the window mode, which a
## sidebar fold has no part in.
func _save_settings_file():
	var d = {"cursor_shape": cfg_cursor_shape, "cursor_blink": cfg_cursor_blink, "cursor_blink_speed": cfg_cursor_blink_speed, "scroll_lines": cfg_scroll_lines, "default_rows": cfg_default_rows, "default_cols": cfg_default_cols, "beam_width": cfg_beam_width, "underline_height": cfg_underline_height, "wrapper_bg": cfg_wrapper_bg.to_html(), "title_bar_bg": cfg_title_bar_bg.to_html(), "wrapper_border": cfg_wrapper_border.to_html(), "sidebar_bg": cfg_sidebar_bg.to_html(), "focus_border": cfg_focus_border.to_html(), "selection": cfg_selection.to_html(), "scrollback_indicator": cfg_scrollback_indicator.to_html(), "max_fps": cfg_max_fps, "font_path": cfg_font_path, "font_size": cfg_font_size, "window_opacity": cfg_window_opacity, "terminal_padding": cfg_terminal_padding, "shell_command": cfg_shell_command, "shell_env": cfg_shell_env, "show_titlebar": cfg_show_titlebar, "window_mode": cfg_window_mode, "window_position": {"x": cfg_window_position.x, "y": cfg_window_position.y}, "window_size": {"x": cfg_window_size.x, "y": cfg_window_size.y}}
	# to_html(true): the alpha is the aura cap, so it must survive the store.
	d["agent_working"] = cfg_agent_working.to_html(true)
	d["agent_attention"] = cfg_agent_attention.to_html(true)
	d["agent_completed"] = cfg_agent_completed.to_html(true)
	d["agent_failed"] = cfg_agent_failed.to_html(true)
	d["reasoning_max_turns"] = cfg_reasoning_max_turns
	d["reasoning_max_turn_bytes"] = cfg_reasoning_max_turn_bytes
	d["check_updates"] = cfg_check_updates
	d["ui_scale"] = cfg_ui_scale
	d["appearance_mode"] = cfg_appearance_mode
	d["scheme_dark"] = cfg_scheme_dark
	d["scheme_light"] = cfg_scheme_light
	d["history_lines"] = cfg_history_lines
	d["sidebar_folded"] = cfg_sidebar_folded.duplicate()
	d["sidebar_mode"] = cfg_sidebar_mode
	d["settings_rail"] = cfg_settings_rail
	d["motion"] = cfg_motion
	d["pane_animations"] = cfg_pane_animation.duplicate(true)
	d["pane_animation_params"] = cfg_pane_animation_params.duplicate(true)
	d["effect"] = cfg_effect
	d["effect_intensity"] = cfg_effect_intensity
	d["effect_scope"] = cfg_effect_scope
	d["reactive_effects"] = cfg_reactive_effects.duplicate()
	d["reactive_effects_enabled"] = cfg_reactive_effects_enabled
	d["agent_aura"] = cfg_agent_aura
	d["backdrop"] = cfg_backdrop
	d["wiki_graph_theme"] = cfg_wiki_graph_theme
	d["renderer"] = cfg_renderer
	d["graph_msaa"] = cfg_graph_msaa
	d["graph_scale"] = cfg_graph_scale
	d["graph_upscale"] = cfg_graph_upscale
	d["graph_glow"] = cfg_graph_glow
	d["graph_fog"] = cfg_graph_fog
	d["low_processor"] = cfg_low_processor
	d["low_processor_sleep_usec"] = cfg_low_processor_sleep_usec
	d["vsync"] = cfg_vsync
	d["show_fps"] = cfg_show_fps
	d["unfocused_fps"] = cfg_unfocused_fps
	_write_file(SETTINGS_FILE, d)

## The preset the six quality columns currently spell, or `"custom"`. Derived
## on every read so an edited row can never leave a preset label lying.
func active_perf_preset() -> String:
	for id in PERF_PRESETS:
		var p: Dictionary = PERF_PRESETS[id]
		if cfg_renderer == p["renderer"] and cfg_graph_msaa == p["graph_msaa"] \
				and cfg_graph_scale == p["graph_scale"] and cfg_graph_glow == p["graph_glow"] \
				and cfg_graph_fog == p["graph_fog"] and cfg_low_processor == p["low_processor"]:
			return id
	return "custom"

## Write a preset's six values and save. The frame cap, V-Sync and the FPS
## segment stay as they are: display preferences outside the quality table.
func apply_perf_preset(id: String) -> void:
	if not PERF_PRESETS.has(id):
		return
	var p: Dictionary = PERF_PRESETS[id]
	cfg_renderer = p["renderer"]
	cfg_graph_msaa = p["graph_msaa"]
	cfg_graph_scale = p["graph_scale"]
	cfg_graph_glow = p["graph_glow"]
	cfg_graph_fog = p["graph_fog"]
	cfg_low_processor = p["low_processor"]
	save_settings()

func _perf_values() -> Dictionary:
	return {
		"renderer": cfg_renderer,
		"graph_msaa": cfg_graph_msaa,
		"graph_scale": cfg_graph_scale,
		"graph_glow": cfg_graph_glow,
		"graph_fog": cfg_graph_fog,
		"low_processor": cfg_low_processor,
	}

## The startup renderer file. Written through `_write_text` (the store's atomic
## temp+rename, 0600), never `ConfigFile.save`: a truncated startup file is read
## before any script can repair it. Removed when the value is the project
## default, so an untouched install pins nothing.
func _write_renderer_override() -> void:
	if cfg_renderer == RENDERER_DEFAULT:
		_remove_text(RENDERER_OVERRIDE_FILE)
		return
	_write_text(RENDERER_OVERRIDE_FILE,
		"[rendering]\nrenderer/rendering_method=\"%s\"\n" % cfg_renderer)

## The method the override file asked for at start-up; empty when the file is
## absent or unparseable (the engine ignores a broken override the same way).
func _read_override_renderer() -> String:
	var cf := ConfigFile.new()
	if cf.parse(_read_text(RENDERER_OVERRIDE_FILE)) != OK:
		return ""
	return str(cf.get_value("rendering", "renderer/rendering_method", ""))

func apply_to_terminal(body: Control):
	body.apply_settings({
		"cursor_shape": cfg_cursor_shape,
		"cursor_blink": cfg_cursor_blink,
		"cursor_blink_speed": cfg_cursor_blink_speed,
		"scroll_lines": cfg_scroll_lines,
		"beam_cursor_width": cfg_beam_width,
		"underline_cursor_height": cfg_underline_height,
		"focus_border_color": cfg_focus_border,
		"selection_color": cfg_selection,
		"scrollback_indicator_color": cfg_scrollback_indicator,
		"agent_working_color": cfg_agent_working,
		"agent_attention_color": cfg_agent_attention,
		"color_scheme_path": active_scheme_path(),
		"font_path": cfg_font_path,
		"font_size": cfg_font_size,
		"terminal_padding": cfg_terminal_padding,
		"effect": UiEffects.ambient_id(),
		# The pane schema's closed id list refuses "", so the scope gates the
		# layer through the existing intensity gate instead: sidebar-only
		# broadcasts Off and the pane frees its effect, while the id survives.
		"effect_intensity": (UiEffects.level() if UiEffects.panes_in_scope()
			else UiEffects.OFF),
		"backdrop": cfg_backdrop,
		"shell_command": cfg_shell_command,
		"shell_env": cfg_shell_env,
	})
	body.set_global_max_fps(cfg_max_fps)

func apply_pane_settings(body: Control, settings: Dictionary):
	body.apply_settings(settings)

## `cfg_ui_scale` as a factor: what the user asked for, before the window's cap.
func ui_scale_factor() -> float:
	return float(cfg_ui_scale) / 100.0

## The factor the window actually gets. See `applied_ui_scale_percent`.
func applied_ui_scale_factor() -> float:
	return float(applied_ui_scale_percent()) / 100.0

## `cfg_ui_scale`, capped so the layout space (`window pixels / scale`) never
## falls under `UiTokens.MIN_LAYOUT` - the smallest layout the chrome is asserted
## at. Never under 100 %: the cap only refuses a scale that would squeeze a
## legal window's layout below the floor. The setting keeps the user's request;
## the Appearance row prints `shown at N %` when this answers below it.
func applied_ui_scale_percent() -> int:
	var w := get_window()
	return capped_ui_scale_percent(cfg_ui_scale, w.size if w != null else Vector2i.ZERO)

## `requested` capped for a `window_size`-pixel window. Static and pure, so the
## rule is testable without a real window.
static func capped_ui_scale_percent(requested: int, window_size: Vector2i) -> int:
	var ceiling := UiTokens.ui_scale_ceiling(window_size)
	if ceiling < 0:
		return requested
	return clampi(requested, 100, maxi(ceiling, 100))

## Push the applied scale at the window.
##
## `content_scale_factor` is what "UI scale" has to mean here: Godot scales the
## whole interface uniformly, layout space shrinking while the pixel grid stays
## put, so hard-coded minimum sizes and margins grow with the type. Multiplying
## each token font size instead would leave every `custom_minimum_size` at its
## old pixel size, which is exactly the clipping a dense display produces. The
## resize this causes is what re-lays the workspace out. A no-change guard keeps
## the `size_changed` the assignment emits from re-entering this function.
func apply_ui_scale() -> void:
	var w := get_window()
	if w == null:
		return
	var factor := applied_ui_scale_factor()
	if is_equal_approx(w.content_scale_factor, factor):
		return
	w.content_scale_factor = factor

## A resize changes what the layout has room for, so the cap moves with it: a
## window dragged smaller steps the scale down and dragging it back restores the
## user's choice.
func _on_window_resized() -> void:
	apply_ui_scale()

## The user's colour for an agent badge/aura state (`Color.TRANSPARENT` for a
## state that has none). Its alpha caps the animated aura; badge ink stays
## opaque.
func agent_state_color(state: String) -> Color:
	match state:
		"working":
			return cfg_agent_working
		"needs-attention":
			return cfg_agent_attention
		"completed":
			return cfg_agent_completed
		"failed":
			return cfg_agent_failed
	return Color.TRANSPARENT

## A UI colour's default from the active palette, by settings key. The field
## initializers and `load_settings`' fallbacks both go through it, so one table
## says which token a setting defaults to and no initializer reads the palette
## directly (which would pin the mode it was created under --
## `scripts/check-theme-tokens`).
static func _chrome_default(key: String) -> Color:
	return UiPalette.active().color(CHROME_COLOR_TOKENS[key])

## A stored `{"x": .., "y": ..}` pair, or `fallback` when it is not one.
func _window_vec(d: Dictionary, key: String, fallback: Vector2i) -> Vector2i:
	var v = _as_dict(d, key, {})
	if v.is_empty():
		return fallback
	return Vector2i(_as_int(v, "x", fallback.x), _as_int(v, "y", fallback.y))

func _color_from_hex(hex: String, fallback: Color) -> Color:
	if hex == "": return fallback
	return Color.from_string(hex, fallback)
