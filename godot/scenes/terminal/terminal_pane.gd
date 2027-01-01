extends PaneBody
class_name TerminalPane
# gpty Terminal Pane — Control-based node for focus + rendering.

## The tiered agent state changed (emitted from the slow poll). The workspace
## is the only listener: it dispatches the pane contract
## (`PaneBody.on_agent_state_changed`) to this terminal and every pane that
## observes it. The badge is applied through that same hook, so there is one
## path from tracker to display.
signal agent_state_changed(state: String)

## The child started. Emitted once, from `_start_child_if_ready`, one idle
## frame after `start_shell` answered success (deferred out of the container
## sort that produced the first layout): a pane's IPC answer is held until
## then, so this is what releases it.
signal child_started
## The child could not be started; `reason` is `start_shell`'s own sentence
## naming what failed. The workspace toasts it and closes the pane. Deferred
## like `child_started`.
signal child_start_failed(reason: String)

const CURSOR_BLINK_INTERVAL = 0.5
const SCROLL_LINES = 3
@export var scroll_lines: int = SCROLL_LINES
## Inset between the tile edge and the grid, per side, in logical pixels. A
## settings broadcast (`SettingsManager.cfg_terminal_padding`) applies it; the
## fit spends `2 x` it on the cell count, so rows/cols stay the count drawn.
var terminal_padding: int = PaneTypes.TERMINAL_PADDING_DEFAULT:
	set(value):
		var v := clampi(value, 0, PaneTypes.TERMINAL_PADDING_MAX)
		if v == terminal_padding:
			return
		terminal_padding = v
		_recompute_cell_metrics()
## The smallest pane the grid asks a container for: `MIN_SIZE_COLS` cells wide
## and two rows tall, plus the padded inset. This is not the fit's floor (that
## is `MIN_COLS`/`MIN_ROWS`): it is what `custom_minimum_size` guarantees while
## a tile is being laid out.
const MIN_SIZE_COLS := 4
const FOCUS_BORDER_WIDTH = 2.0
## Inner halo steps just inside the focus border, as alpha multipliers of the
## border colour. Drawn as 1 px rings at half-pixel insets, inside the clip.
const FOCUS_RIM_FALLOFF := [0.45, 0.20, 0.07]
## How long a focus gain fades the border in (and a loss fades it out). The
## border is drawn in the overlay layer, so a sweep never repaints a row.
const FOCUS_SWEEP_S := 0.14
## Agent-state aura: a breathing border while the pane's agent works or needs
## attention, driven by a 30 Hz redraw accumulator (no Timer).
const AURA_HZ := 30.0
const AURA_PERIOD := 1.0 / AURA_HZ
const AURA_FLARE_SIZE := 24.0
## The search strip's arrival/dismissal and the scrollback indicator's ramp.
## Both are alpha only, drawn over the grid: no rect moves and no row repaints.
const SEARCH_STRIP_MS := 100.0
const INDICATOR_S := 0.1
const BEAM_CURSOR_WIDTH = 2
const UNDERLINE_CURSOR_HEIGHT = 3
const PRINTABLE_ASCII_MIN = 32
const PRINTABLE_ASCII_MAX = 126
## Cell attribute bits, packed by the Rust grid reader (`get_grid_updates_packed`).
## SGR 7 is deliberately absent: `CellInfo::paint_colors` has already swapped
## `fg`/`bg` before packing, so the color arrays are paint-ready and the draw
## pass must not swap them again.
const ATTR_BOLD := 1
const ATTR_ITALIC := 2
const ATTR_UNDERLINE := 4
## Set on the first cell of a wide character; the next cell is its spacer.
const ATTR_WIDE := 16

## The cursor colour a fresh pane carries. Compared against, not just seeded:
## while the pane's own colour is this default, a scheme's cursor fills in.
const CURSOR_COLOR_DEFAULT := Color(0.8, 0.8, 0.8, 0.7)
## A scheme's cursor and selection are drawn as overlays over the grid, so they
## keep an alpha that leaves the glyph or the cell readable. The scheme's hue
## is honoured; its (usually opaque) alpha is gpty's rendering choice.
const SCHEME_CURSOR_ALPHA := 0.75
const SCHEME_SELECTION_ALPHA := 0.45

## One repaintable slice of the grid. Godot rebuilds a CanvasItem's whole
## command list on any `queue_redraw()`, and a control draws before its
## children, so a partial repaint needs child items: every row's `BG` band, then
## every row's `TEXT` band in the same order - which is the order the old
## single-canvas two-pass paint used, so a glyph that overhangs its row keeps
## overhanging the next row's background - then `OVERLAY` above them all.
class Layer extends Node2D:
	const BG := 0
	const TEXT := 1
	const OVERLAY := 2
	const EFFECT := 3
	var pane = null
	var kind := BG
	var row := 0
	func _draw() -> void:
		if pane == null:
			return
		match kind:
			TEXT: pane._draw_row_text(self, row)
			OVERLAY: pane._draw_overlay(self)
			EFFECT: pane._draw_effect(self)
			_: pane._draw_row_background(self, row)

@export var beam_cursor_width: int = BEAM_CURSOR_WIDTH
@export var underline_cursor_height: int = UNDERLINE_CURSOR_HEIGHT
# No `= <constant>` defaults: a token is not a compile-time constant once the
# palette switches, so `_init` reads the active set and `apply_to_terminal`
# re-pushes these on every settings and appearance change.
@export var focus_border_color: Color
@export var selection_color: Color
@export var scrollback_indicator_color: Color
@export var agent_working_color: Color
@export var agent_attention_color: Color

func _init() -> void:
	focus_border_color = UiPalette.active().TERMINAL_FOCUS
	selection_color = UiPalette.active().SELECTION
	scrollback_indicator_color = UiPalette.active().SCROLLBACK_INDICATOR
	agent_working_color = UiPalette.active().ACCENT
	agent_attention_color = UiPalette.active().WARNING
## The global scheme the resolved appearance selected (pushed by
## `SettingsManager.apply_to_terminal`). A pane's own scheme
## (`PaneSchemeStore`, keyed by `attachment_id`) wins while it is set.
var color_scheme_path: String = "":
	set(value):
		# A settings broadcast passes this on every save, and an unchanged value
		# used to call `set_palette("")` -> a generation bump -> a whole-grid
		# repack of a pane that had not changed.
		if value == color_scheme_path:
			return
		var before := _scheme_path()
		color_scheme_path = value
		# Before the child exists there is no palette to set: the start path
		# applies the stored scheme itself.
		if _started and _scheme_path() != before:
			_apply_palette()

## The scheme this pane draws with: its own choice when it has one, else the
## global pair member.
func _scheme_path() -> String:
	var own := PaneSchemeStore.scheme_for(attachment_id)
	return own if own != "" else color_scheme_path

## The loaded scheme (`{}` for the built-in palette) and the path it came from,
## so a settings broadcast does not re-read and re-parse the file.
var _scheme: Dictionary = {}
var _scheme_loaded_path := ""
var _scheme_cursor := Color.TRANSPARENT
var _scheme_selection := Color.TRANSPARENT



## Defaults to this platform's shell: a pane built from nothing must still be
## spawnable, and `/bin/bash` is a path `validate_executable` refuses on Windows
## ("relative executable path") — the reset and the settings default both have to
## agree with what a fresh install would use.
@export var shell_command: String = SettingsManager.default_shell_command()
@export var shell_args: Array = []  # program arguments; ["-c", cmd] = run through shell
@export var shell_env := ""
## The launch line this pane runs at its next start: one shell line, expanded
## through the user's configured shell (`PaneTypes.spawn_argv`). Empty means
## "the program in `shell_command`". Spawn-time state, like `rows`/`cols`:
## setting it never changes the child already running here.
var launch: String = ""
## The grid a child is born at when its tile cannot hold the minimum grid
## (`_start_child_if_ready`). In every normal tile the fitted pixel size wins:
## these are the pre-layout fallback, never a size the pane keeps.
@export var rows: int = 24
@export var cols: int = 80

@export var font_path: String = "res://fonts/DejaVuSansMono.ttf":
	set(value):
		# Reloading the face and recomputing the cell metrics repacks the whole
		# grid; a settings broadcast that passes the same path must not.
		if value == font_path:
			return
		font_path = value
		if _font != null:
			_reload_fonts()
			_recompute_cell_metrics()
@export var font_bold_path: String = "res://fonts/DejaVuSansMono-Bold.ttf"
@export var font_italic_path: String = "res://fonts/DejaVuSansMono-Oblique.ttf"

@export var cursor_shape: int = 0
@export var cursor_color: Color = CURSOR_COLOR_DEFAULT
@export var cursor_blink: bool = true
@export var cursor_blink_speed: float = CURSOR_BLINK_INTERVAL

## The pane's own foreground. The default is the engine palette's white
## (`SYSTEM_COLORS[7]`), so a pane with no scheme draws exactly what it drew
## before this setting reached the grid.
@export var default_fg: Color = Color8(229, 229, 229):
	set(value):
		# Its own setter repacks the grid, like `default_bg`; listing it in
		# DRAW_READ_SETTINGS as well would paint the same grid twice.
		if value == default_fg:
			return
		default_fg = value
		_apply_palette()
## The pane's own background: pushed as the grid's default background
## (`Palette::background`), which is what every cell with the default
## background paints with, so the margin a resize exposes is the same colour as
## the cells beside it. Black matches the engine's own palette, so the default
## look is the one a terminal had before this setting reached the grid. A
## scheme's own background wins while one is set.
@export var default_bg: Color = Color(0, 0, 0):
	set(value):
		# A settings broadcast passes every field on each save, and re-applying
		# an unchanged background would re-set the palette - a generation bump
		# and a whole-grid repack of a pane that had not changed.
		if value == default_bg:
			return
		default_bg = value
		_apply_palette()

## The pane's own grid-sync cap. 0 (Unlimited) and -1 (Native, which the pane
## schema clamps to 0) both mean "as often as the display shows it". A pane
## that sets this keeps it across global settings saves; `set_global_max_fps`
## supplies the configured default. The render cap is `Engine.max_fps`, set from
## the global `cfg_max_fps`.
@export var max_fps: int = 0:
	set(value):
		# Every broadcast passes the FPS, and an unchanged value asked the display
		# server for the refresh rate twice per pane.
		if value == max_fps:
			return
		max_fps = value
		refresh_sync_interval()

## Re-derive the sync cadence from the cap and the window's display. A display
## move re-derives it too (`WorkspacePerformanceController._check_display_change`).
func refresh_sync_interval() -> void:
	_sync_interval = 1.0 / (float(max_fps) if max_fps > 0 else DisplayRate.follow_hz())

## Apply the configured global cap, unless this pane owns one.
func set_global_max_fps(value: int) -> void:
	max_fps = value if _max_fps_override < 0 else _max_fps_override

## The ambient effect (a `UiEffects` id) and its intensity, pushed by
## `SettingsManager.apply_to_terminal`. The id is kept while the intensity is
## Off, so turning it up returns the last choice. No path is ever read here: the
## only shaders are `UiEffects`' preloads.
@export var effect: String = "":
	set(value):
		if value == effect:
			return
		effect = value
		_sync_effects()

@export var effect_intensity: int = 0:
	set(value):
		if value == effect_intensity:
			return
		effect_intensity = value
		_sync_effects()

## The Appearance tab's terminal ground: `SettingsManager.BACKDROP_FLAT` or
## `BACKDROP_GRADIENT`, pushed by `apply_to_terminal`. The draw reads it per
## paint; `DRAW_READ_SETTINGS` turns a value change into one full repaint. Like
## `color_scheme_path` it is pushed state, never scene data.
var backdrop: int = SettingsManager.BACKDROP_FLAT

var _terminal: GptyTerminal
var _font: Font
var _font_bold: Font
var _font_italic: Font
var _cell_cache: Dictionary = {}
## The colour behind and around the grid: the grid's own background, read back
## from it (`_apply_palette`) rather than guessed, so a resize can never expose
## a band of a different grey between a pane's edge and its cells.
var _ground: Color = Color(0, 0, 0)
var _cell_w: float = 0.0
var _cell_h: float = 0.0
var _cursor_blink_timer: float = 0.0
## The focus border's own alpha: 1 while focused, faded on loss, swept on gain.
## `_focus_pinned` is the capture seam (`pin_focus_sweep`).
var _focus_alpha := 0.0
var _focus_tween: Tween = null
var _focus_pinned := false
## Whether the application window holds the OS focus. Pane focus survives a
## window switch, but a pane in a backgrounded window must not wear the border.
var _app_focused := true
## The agent aura's own clock state (GUI-202): phase in seconds, the 30 Hz
## accumulator, the capture pin and the 24 px warning corner flare texture.
var _aura_phase := 0.0
var _aura_accum := 0.0
var _aura_pinned := false
var _aura_flare_texture: GradientTexture2D = null
## The scrollback indicator's own alpha and the target it is ramping toward.
## `_indicator_text` keeps the last non-zero readout, so a fade-out never
## flashes "0/N"; a capture pins `_indicator_alpha` directly.
var _indicator_alpha := 0.0
var _indicator_target := 0.0
var _indicator_text := ""
var _indicator_tween: Tween = null
var _cursor_visible: bool = true
var _cursor_alpha: float = 1.0
var _cursor_pinned := false
var _last_title: String = ""
var _selecting: bool = false
## Selected cells for drawing, as packed (row, first column, last column)
## triples in viewport coordinates. The selection itself lives in the grid —
## alacritty rotates it with the text — so this is a projection of it for the
## current scroll offset, refreshed by `_refresh_selection`.
var _sel_cells: PackedInt32Array = PackedInt32Array()
var _last_grid_gen: int = -1
var _fetch_ms: int = 0
## Milliseconds the last frame's draws cost: the sum over the ground rect, both
## bands of every row that repainted and the overlay. The cadence budget
## compares it with `_fetch_ms`, so a one-row update reads as one row.
var _draw_ms: float = 0.0

## Paint layers, in child order: `_row_backgrounds[0..n-1]`, then
## `_row_texts[0..n-1]`, then `_overlay`. Each is its own CanvasItem, so a
## partial grid update repaints only the rows its damage covers.
var _row_backgrounds: Array[Node2D] = []
var _row_texts: Array[Node2D] = []
var _overlay: Node2D = null
## The effect layer: one full-pane quad under every band, present only while an
## ambient effect is active. `PaneEffects` owns its material and buffer; this
## layer carries the draw command (see `_draw_effect`).
var _effect_layer: Node2D = null
var _effects: PaneEffects = null
## The rows the last repaint queued, ascending. A full repaint queues every row;
## a partial update only the rows its damage covers. Read by `draw_bench` and
## asserted by `test_terminal_repaint.gd`.
var _painted_rows: PackedInt32Array = PackedInt32Array()
## How many full repaints this pane has queued. `_painted_rows` says which rows
## the last one covered, not how many times the grid was asked for one; a
## settings broadcast must queue none, and exactly one when a draw-read value
## moved, so the tests count this.
var _full_repaints := 0
## The row count the child order was last built for, so a full repaint only
## reorders the tree when that count actually changed.
var _layers_ordered := -1

var _resize_pending: bool = false
var _resize_timer: float = 0.0
## True while a workspace divider drag is resizing this pane. The owner is the
## workspace (via `TerminalManager.divider_drag_started`/`_finished`), because
## only it knows a drag is in flight; the flag turns the quiet-period debounce
## into the throttle above and asks for one last reflow when it clears.
var _drag_resizing: bool = false
## Whether the child's start has been attempted. False from `_ready` until the
## first layout pass (`_start_child_if_ready`): a fresh pane reports size (0,0)
## until its container sorts, and a grid chosen before that is the 24x80 guess
## a TUI snapshots and keeps. True after that attempt whether it succeeded or
## not — there is one attempt per pane, ever — so `child_start_resolved()`
## answers whether the pane's fate is known.
var _started := false
## What `start_shell` answered when it refused to spawn (`""` when it started).
var _start_error := ""
## Whether the grid has positioned this pane's tile (`mark_tile_laid_out`).
## A tile that was never positioned is only as big as the container's minimum,
## which is not a size to spawn a child at.
var _laid_out := false
## The process frame `WorkspaceLayoutCoordinator.apply_layout` marked the tile on. The container sorts at
## the end of that frame, so the body's size is only final on the next one -
## `_process` uses this to start a pane whose size never changed (a tile that
## clamps the body to its minimum) without ever reading a stale size.
var _laid_out_frame := -1
## Input that arrived before the child did, in order, with its kind
## (`{"line": bool, "text": String}`) and its cap (the inject API's own
## per-call limit). A queued line must go through `send_line` at flush, not
## raw bytes: `StdinInput::Line` is what feeds typed-input concept triggers
## (`engine.rs`), so re-sending it as text would quietly drop them. Flushed
## immediately after `start_shell`.
var _pending_input: Array[Dictionary] = []
var _pending_bytes := 0
const MAX_PENDING_INPUT := 65536
const RESIZE_DEBOUNCE = 0.05
## How often the grid reflows to a size that is still moving: a divider drag
## changes this pane's rect on every motion event, and the 50 ms quiet period
## never expires while the button is held, so it would never follow the
## divider. ~10 reflows a second keeps the text with the divider without a
## window-size signal to the child on every pixel of travel.
const RESIZE_DRAG_INTERVAL = 0.1
const MIN_COLS = 8
const MIN_ROWS = 3
var _time_since_sync: float = 0.0
var _search_bar: LineEdit
var _search_visible: bool = false
var _search_results: Dictionary = {}  # {count, rows: Array, cols: Array, current: int}
var _search_error: String = ""
var _scope_btn: Button
var _scope_history: bool = false
var _history_results: Array = []  # [[line_num, text], ...]
## The result row the keyboard cursor is on, or -1.
var _history_cursor: int = -1
## Lines persisted for this pane, so an empty result can say whether the pane
## has any history at all.
var _history_stored_lines: int = 0
var _history_panel: ScrollContainer
var _history_list: VBoxContainer
var _search_strip: PanelContainer
var _search_count: Label
var _search_prev: Button
var _search_next: Button
var _search_close: Button
## The two scroll chevrons, shown while the viewport is scrolled off live
## output. Real Button children, so a click is pane chrome even when the child
## owns the mouse.
var _scroll_hints: ScrollHints
var _sync_interval: float = 1.0 / 60.0
## -1 means this pane has no own cap and follows the global setting.
var _max_fps_override := -1
## Title and agent-state reads are FFI calls that allocate and take the grid
## mutex; they change on OSC title / event arrival, not per frame.
const SLOW_POLL_INTERVAL := 0.25
var _slow_poll_timer: float = 0.0

## Accessible-output cadence. Announcements are for a pane the user is NOT
## reading: the grid must be quiet for `A11Y_SETTLE_MS` (a command's output
## arrives over many frames), and a pane that is being worked in says nothing.
## The value follows the screen text instead and is limited only by
## `A11Y_PUSH_MS`, so a flood cannot become a speech flood and an idle pane
## does not re-push its unchanged screen.
const A11Y_SETTLE_MS := 500
const A11Y_PUSH_MS := 1000
## Where the pane's published text nodes live (see `A11y.announce_host`).
var _a11y_host: Control
## When the grid last changed. Gates the announcement only — the value is
## gated on the text (see `_a11y_tick`).
var _a11y_changed_ms: int = 0
var _a11y_push_ms: int = -A11Y_PUSH_MS
## The value last pushed, so an idle pane does not re-push every window.
var _a11y_last_value: String = ""

## Grid work (fetch + repaint) a pane may spend per frame **at the configured
## cadence**, in ms: a constant share of wall time, not an absolute cost. Under
## flood the damage covers the screen every frame: the fetch packs thousands of
## cells across the FFI and the merge rebuilds a row string per damaged cell —
## that, not the drawing, is what locks the UI thread up. A quarter of a 60 Hz
## frame, so four panes may each be at their limit and still leave the frame
## mostly free, and a stretched cadence earns a proportionally larger budget
## (`PANE_WORK_BUDGET_MS * cadence / _sync_interval`), so that share holds at
## every rate. The pane is unreadable at the ceiling, and the damage tracker
## coalesces everything into the newest grid state, so a slower cadence costs
## latency and nothing else.
const PANE_WORK_BUDGET_MS := 4
## Longest grid cadence the flood back-off may stretch a pane to (~10/s).
const MAX_SYNC_INTERVAL := 0.1
## How long a scroll or search jump keeps the pane exempt from the back-off.
const VIEW_INPUT_GRACE_MS := 500
## Stretch added to `_sync_interval` while a pane is over its share of wall
## time. Grows geometrically while a sync is over budget, shrinks while one
## fits it or finds nothing new.
var _sync_backoff: float = 0.0
## When the user last drove this pane themselves: scrolled it, or sent it
## input. Autonomous output must not push a pane the user is interacting with
## into the flood cadence - that work is bounded by what the user does, and it
## is the one case where the repaint rate is visible. Starts far in the past so
## a fresh pane is never exempt.
var _view_input_ms: int = -1_000_000

## Mark input the user asked for (wheel, PageUp/Down, search jump, a keystroke,
## a paste, mouse reporting). Also drops the flood back-off: a pane being typed
## into must look at its grid on the next frame, because a keystroke's echo is
## exactly what the user is watching for. Without this reset one streaming
## child holds the pane at the 10 Hz ceiling (measured 2026-11-11: a 60-line/s
## coloured stream pegged `_sync_backoff` at 93.9 ms and refreshed the grid 2-3
## times per 300 ms, so a typed character could appear ~100 ms late).
func _note_view_input():
	_view_input_ms = Time.get_ticks_msec()
	_sync_backoff = 0.0

## Walk the flood cadence back toward the configured interval, one step. A sync
## that found nothing new, or one whose cost fits its share of the wall clock
## at the current cadence, has budget to spare.
func _relax_sync_backoff() -> void:
	_sync_backoff = maxf(_sync_backoff * 0.5 - _sync_interval, 0.0)

## Whether this pane's repaint is in its flood back-off right now. Read by the
## pane transition layer: a swap resizes this grid, and its work is already
## stretched to the flood cadence.
func under_flood_load() -> bool:
	return _sync_backoff > 0.0

## Mouse reporting the child process has enabled, read from the grid
## (`GptyTerminal.get_mouse_mode`). The bit values are the FFI contract with
## `gpty_core::term::MOUSE_MODE_*`: click = DECSET 1000, drag = 1002,
## motion = 1003, SGR encoding = 1006. Zero — the common case — means the pane
## owns mouse events.
const MOUSE_MODE_CLICK := 1
const MOUSE_MODE_DRAG := 2
const MOUSE_MODE_MOTION := 4
const MOUSE_MODE_SGR := 8
## Protocol button codes. 64+ are the wheel; 3 is "no button" in a motion
## report, and the legacy encoding's release code.
const WHEEL_BUTTON_BASE := 64
const NO_BUTTON := 3
## Modifier bits for the encoder (the protocol adds 4/8/16 for shift/alt/ctrl).
const MOD_SHIFT := 1
const MOD_ALT := 2
const MOD_CTRL := 4
## Added to the button code of a motion report (xterm's "32 = motion" bit). It
## is what tells the app a report is the pointer *moving* rather than a button
## going down: without it a drag under 1002 is byte-for-byte a press, and the
## app re-presses at every cell instead of extending a drag.
const MOTION_FLAG := 32
## Highest cell the legacy X10 encoding can address.
const LEGACY_CELL_MAX := 223

## Encode one mouse report for the child process.
##
## `button` is the protocol button code, `cell` is 1-based, `mods` is the
## `MOD_*` bitmask, and `released` selects the release form. `motion` marks a
## pointer-moved report (a drag under 1002, any move under 1003) and adds
## `MOTION_FLAG`; a motion report is never a release. SGR (DECSET 1006)
## is used when the app asked for it; otherwise the legacy X10 form. Returns
## "" when the event cannot be expressed: X10 offsets coordinates by 32 and
## caps them at 223, and reporting a different cell than the one clicked would
## be worse than dropping the event.
static func encode_mouse_report(
	mode: int, released: bool, button: int, cell: Vector2i, mods: int,
	motion := false
) -> String:
	var addends := 0
	if mods & MOD_SHIFT != 0: addends += 4
	if mods & MOD_ALT != 0: addends += 8
	if mods & MOD_CTRL != 0: addends += 16
	if motion: addends += MOTION_FLAG
	if mode & MOUSE_MODE_SGR != 0:
		return "\u001b[<%d;%d;%d%s" % [
			button + addends, cell.x, cell.y, "m" if released else "M"]
	if cell.x > LEGACY_CELL_MAX or cell.y > LEGACY_CELL_MAX:
		return ""
	var cb := (NO_BUTTON if released else button) + addends
	return "\u001b[M%s%s%s" % [char(32 + cb), char(32 + cell.x), char(32 + cell.y)]

## Protocol button code for a Godot mouse button, or -1 when the button is not
## part of the mouse protocol.
static func _protocol_button(button_index: int) -> int:
	match button_index:
		MOUSE_BUTTON_LEFT: return 0
		MOUSE_BUTTON_MIDDLE: return 1
		MOUSE_BUTTON_RIGHT: return 2
		MOUSE_BUTTON_WHEEL_UP: return 64
		MOUSE_BUTTON_WHEEL_DOWN: return 65
		MOUSE_BUTTON_WHEEL_LEFT: return 66
		MOUSE_BUTTON_WHEEL_RIGHT: return 67
	return -1

## Protocol button code for the buttons held during a motion event.
static func _motion_button(button_mask: int) -> int:
	if button_mask & MOUSE_BUTTON_MASK_LEFT != 0: return 0
	if button_mask & MOUSE_BUTTON_MASK_MIDDLE != 0: return 1
	if button_mask & MOUSE_BUTTON_MASK_RIGHT != 0: return 2
	return NO_BUTTON

## Mouse reporting the child process has enabled (the grid's bitmask). A plain
## GDScript method so tests can drive the pane without a live child process.
func _mouse_mode() -> int:
	return _terminal.get_mouse_mode() if _terminal != null else 0

## Take keyboard focus if this pane is in the tree. Synthesized events (tests)
## and events during layout churn reach a pane that is not in the tree yet,
## where grab_focus() is an engine error and does nothing anyway.
func _take_focus():
	if is_inside_tree():
		grab_focus()

## Whether destroying this pane would stop work that is still running.
##
## Two liveness states count, and the status document keeps them apart. While
## the terminal task runs, the answer is its foreground sample: Unix reports
## the PTY's process group, so a background job does not count, and a platform
## that cannot report one (Windows/ConPTY) reads a live shell as possibly
## busy — the alternative is ending work silently. A task that ended can
## still leave its child running (`running: false`, `exit_reason:
## task_ended`): nothing samples a foreground job for that pane any more, and
## teardown still SIGKILLs its process group, so the process is known to be
## alive and the close asks.
##
## The status sample is refreshed by the engine's 200 ms child poll, so a
## command started and closed within that window reads as idle — the close is
## a human action measured in seconds, not a race the dialog has to win.
func has_running_work() -> bool:
	if _terminal == null:
		return false
	return running_work_from_status(JSON.parse_string(str(_terminal.get_status())))

## The pure half of `has_running_work`, so the decision is testable without a
## live child. `running` alone is not the answer: it means "an exit code is
## still to come" — deliberately false for a pane whose task died, so a
## waiter stops waiting — and such a pane can still own a running process.
static func running_work_from_status(status: Variant) -> bool:
	if not (status is Dictionary):
		return false
	if bool(status.get("running", false)):
		var foreground = status.get("foreground_job")
		return foreground == null or bool(foreground)
	return bool(status.get("child_alive", false))

## Commit buffered scrollback before the pane goes away. Output lines are
## queued and written by a background thread, and the process may exit without
## running Rust destructors, so the tail would otherwise be missing from the
## pane's restored scrollback on the next launch.
func _exit_tree():
	# The GptyTerminal child has already left the tree by the time the pane's
	# _exit_tree runs (children are notified first), so no inside-tree test.
	if _terminal != null:
		_terminal.flush_history()


func _ready():
	super._ready()
	var win := get_window()
	_app_focused = win == null or win.has_focus()
	# The published text lives on the tile's title bar: a pane body is a leaf in
	# the exposed tree (its own children are not published — measured on the
	# 4.7.2 export, 2026-11-05), while the bar's children are.
	_a11y_host = A11y.announce_host(self)
	# Entering the pane reads the screen that is on it; the tick announces
	# output only while the pane is not focused.
	focus_entered.connect(_on_a11y_focus_entered)
	# A focus change is drawn, not laid out: the border fades in on gain and out
	# on loss, and a second change takes over from the current alpha.
	focus_entered.connect(_animate_focus.bind(true))
	focus_exited.connect(_animate_focus.bind(false))
	if has_focus():
		_focus_alpha = 1.0
	_terminal = GptyTerminal.new()
	_terminal.name = "GptyTerminal"
	add_child(_terminal)
	# Per-pane env is the user's own store, keyed by this pane's id — final
	# here, because attachment-id renames run before the wrapper enters the
	# tree. The base below was applied by the settings pipeline (the user's
	# global env); the store entry, when present, overlays it.
	var own_env := PaneEnvStore.env_for(attachment_id)
	if own_env != "":
		shell_env = own_env

	_font = _load_font(font_path, "res://fonts/DejaVuSansMono.ttf")
	_font_bold = _load_font(font_bold_path, "res://fonts/DejaVuSansMono-Bold.ttf")
	_font_italic = _load_font(font_italic_path, "res://fonts/DejaVuSansMono-Oblique.ttf")

	_recompute_cell_metrics()

	# The display's rate, not the 1/60 field default: the settings pipeline only
	# reaches the setter when the value changes, and a fresh pane's
	# follow-the-display setting (Native clamps to 0) equals its field default.
	refresh_sync_interval()

	focus_mode = Control.FOCUS_CLICK
	clip_contents = true

	# Search strip (hidden by default) — anchored to the pane's TOP edge. It sat
	# on the bottom edge and covered the prompt and the last two output rows;
	# the top rows are the oldest visible output, and the prompt stays readable
	# while a search runs.
	_search_strip = PanelContainer.new()
	_search_strip.name = "SearchStrip"
	_search_strip.theme_type_variation = UiTheme.RAISED_PANEL
	_search_strip.visible = false
	_search_strip.anchor_left = 0.0; _search_strip.anchor_right = 1.0
	_search_strip.anchor_top = 0.0; _search_strip.anchor_bottom = 0.0
	_search_strip.offset_left = 6; _search_strip.offset_right = -6
	_search_strip.offset_top = 6; _search_strip.offset_bottom = 42
	add_child(_search_strip)
	var strip_row := HBoxContainer.new()
	strip_row.name = "SearchRow"
	strip_row.add_theme_constant_override("separation", UiTokens.SPACE_SM)
	_search_strip.add_child(strip_row)

	# Search scope toggle (Live grid / persisted history)
	_scope_btn = UiWidgets.button()
	_scope_btn.name = "ScopeBtn"
	_scope_btn.text = "Live"
	_scope_btn.tooltip_text = "Search scope: this screen, or the pane's saved history"
	_scope_btn.custom_minimum_size.x = 60
	# A tab stop, and `_on_scope_toggled` hands the field the keyboard back, so
	# reaching the History scope no longer needs the pointer.
	_scope_btn.focus_mode = Control.FOCUS_ALL
	_scope_btn.pressed.connect(_on_scope_toggled)
	strip_row.add_child(_scope_btn)

	_search_bar = UiWidgets.text_field("", "Search (regex)...")
	_search_bar.name = "SearchBar"
	_search_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_search_bar.text_changed.connect(_on_search_text_changed)
	_search_bar.text_submitted.connect(_on_search_submitted)
	_search_bar.gui_input.connect(_on_search_bar_input)
	strip_row.add_child(_search_bar)

	# `n/m`: the highlighted match's ordinal out of the count — `0/m` until the
	# first jump, `Invalid pattern` when the engine refused the expression (the
	# error was set and never shown before).
	_search_count = Label.new()
	_search_count.name = "SearchCount"
	_search_count.custom_minimum_size.x = 72
	_search_count.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_search_count.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	_search_count.theme_type_variation = UiTheme.MUTED_LABEL
	_search_count.mouse_filter = Control.MOUSE_FILTER_STOP  # the tooltip's hover target
	strip_row.add_child(_search_count)

	# Enter and Shift+Enter step from the field, and focus returns to the field
	# so typing never stops; the declaration is what makes the focus audit count
	# these two as answered rather than as oversights.
	_search_prev = UiWidgets.icon_button(Icons.COLLAPSE, "Previous match")
	_search_prev.name = "SearchPrev"
	_search_prev.focus_mode = Control.FOCUS_NONE
	KeyboardFocus.declare_mouse_only(_search_prev, "Enter / Shift+Enter step matches from the field")
	_search_prev.tooltip_text = "Previous match (Shift+Enter)"
	_search_prev.pressed.connect(_on_search_step.bind(-1))
	strip_row.add_child(_search_prev)

	_search_next = UiWidgets.icon_button(Icons.EXPAND, "Next match")
	_search_next.name = "SearchNext"
	_search_next.focus_mode = Control.FOCUS_NONE
	KeyboardFocus.declare_mouse_only(_search_next, "Enter / Shift+Enter step matches from the field")
	_search_next.tooltip_text = "Next match (Enter)"
	_search_next.pressed.connect(_on_search_step.bind(1))
	strip_row.add_child(_search_next)

	# The pointer's own way out: Escape closes only while the field owns the
	# keyboard, and re-clicking the sidebar Search is not the strip's control.
	_search_close = UiWidgets.icon_button(Icons.CLOSE, "Close search")
	_search_close.name = "SearchClose"
	_search_close.focus_mode = Control.FOCUS_ALL
	_search_close.tooltip_text = "Close search (Escape)"
	_search_close.pressed.connect(_close_search)
	strip_row.add_child(_search_close)

	# History search results panel (below the strip).
	_history_panel = UiWidgets.scroll_area()
	_history_panel.name = "HistoryResults"
	_history_panel.theme_type_variation = UiTheme.RAISED_PANEL
	_history_panel.visible = false
	_history_panel.anchor_left = 0.0; _history_panel.anchor_right = 1.0
	_history_panel.anchor_top = 0.0; _history_panel.anchor_bottom = 0.0
	_history_panel.offset_left = 6; _history_panel.offset_right = -6
	_history_panel.offset_top = 48; _history_panel.offset_bottom = 246
	_history_list = VBoxContainer.new()
	_history_list.name = "Results"
	_history_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_history_panel.add_child(_history_list)
	add_child(_history_panel)

	# The two scroll chevrons: one shared widget draws both, and the terminal
	# binds it to the grid instead of a scroll bar. Its buttons are real Button
	# children, so Godot's picking delivers a click before `_handle_mouse`
	# reaches the mouse-reporting branch - the arrow stays pane chrome in a TUI
	# that owns the mouse, the search strip's rule. The down chevron returns to
	# live output; the up one jumps to the oldest line the in-memory grid still
	# holds (the persisted store goes further back, a different surface).
	_scroll_hints = ScrollHints.attach(self, self,
		"Return to the start of the scrollback", "Return to live output")
	_scroll_hints.bind_custom(_can_scroll_start, _can_scroll_live,
		_jump_to_start, _jump_to_live)
	_scroll_hints.set_edge_shadow(true)

	# A restored pane or a test may have set the effect before `_ready`; the
	# broadcast that follows normally does it, but this makes the pane correct
	# on its own first frame either way.
	_sync_effects()
	_start_child_if_ready()

## The grid `size` can show, or `Vector2i.ZERO` when it cannot hold the minimum
## grid. The spawn and the resize debounce share it, so the size a child is born
## at is exactly the size the debounce would settle on, and both refuse the
## same transient layouts.
func _grid_for_size(px: Vector2) -> Vector2i:
	if _cell_w <= 0.0 or _cell_h <= 0.0:
		return Vector2i.ZERO
	var inset := float(terminal_padding) * 2.0
	var fitted_cols := int((px.x - inset) / _cell_w)
	var fitted_rows := int((px.y - inset) / _cell_h)
	if fitted_cols < MIN_COLS or fitted_rows < MIN_ROWS:
		return Vector2i.ZERO
	return Vector2i(fitted_cols, fitted_rows)

## The grid a body of `px` would fit, for the divider drag badge: the same maths
## the resize debounce settles on, read without resizing the PTY (GUI-206).
func preview_grid_size(px: Vector2) -> Vector2i:
	return _grid_for_size(px)

## Whether the child's start has been decided (`_started`, whether it
## succeeded or not). A held pane answer waits for this.
func child_start_resolved() -> bool:
	return _started

## Spawn the child at the size the pane is drawn at, once: called from `_ready`
## (a pane that already has a size), from `_on_resize` on the first laid-out
## size (no debounce - the tile has never had another size), from `_process` one
## frame after the layout marked the tile, from `Workspace`'s launch primer, and
## it is the only place `start_shell` is called. Reports the outcome through
## `child_started` / `child_start_failed`.
##
## `size_hint` is the rect the pane will be drawn at when its container has not
## sized it yet - a restored workspace that has never been shown. The pane's own
## size wins as soon as it has one.
func _start_child_if_ready(size_hint := Vector2.ZERO) -> void:
	if _started or _terminal == null or _cell_w <= 0.0:
		return
	var px := size
	if px.x <= 0.0 or px.y <= 0.0:
		px = size_hint
	var fitted := _grid_for_size(px)
	if fitted != Vector2i.ZERO:
		cols = fitted.x
		rows = fitted.y
	elif _laid_out and px.x > 0.0 and px.y > 0.0:
		# A tile too small to hold the minimum grid still gets a shell: born at
		# the pane's configured grid and corrected by the next real size. The
		# debounce refuses to *shrink* to such a size for the same reason, so
		# both paths use one threshold.
		pass
	else:
		# No laid-out size yet (the container has not sized the body, or the
		# grid has never positioned this tile): wait for one.
		return
	_started = true
	var plan := PaneTypes.spawn_argv(
		shell_command, shell_args, launch, SettingsManager.cfg_shell_command)
	var plan_program: String = plan["program"]
	var plan_args: Array = plan["args"]
	_start_error = str(_terminal.start_shell(
		plan_program, rows, cols, shell_env, attachment_id,
		SettingsManager.cfg_history_lines, JSON.stringify(plan_args), spawn_cwd()))
	if _start_error != "":
		# No child: nothing to flush into and no scheme to apply. Whoever
		# hears this closes the pane — a tile with no child would draw an
		# empty grid forever. Deferred because a pane's first layout runs
		# inside the container's sort (`_on_resize`), and the listener closes
		# the tile: a tree mutation must not happen mid-sort.
		child_start_failed.emit.call_deferred(_start_error)
		return
	# The grid exists now: push the palette and the default pair. This is the
	# first point a scheme (or the pane's own fg/bg) can reach the cells.
	_apply_palette()
	_flush_pending_input()
	# Deferred for the same reason, and so both outcomes arrive alike.
	child_started.emit.call_deferred()

## The pane's own scheme lives in `PaneSchemeStore` (keyed by attachment_id),
## so it is read here - once the id is final, like env and the directory - and
## applied to the grid. The global pair arrives separately through
## `apply_to_terminal`.
func apply_user_state():
	super.apply_user_state()
	_apply_palette()

## `WorkspaceLayoutCoordinator.apply_layout` gave this pane's tile the rect it is drawn at. The
## container sorts at the end of that frame, so `_process` waits for the next
## one before trusting `size`.
func mark_tile_laid_out() -> void:
	_laid_out = true
	_laid_out_frame = Engine.get_process_frames()

func _on_resize():
	# A size change moves the grid's origin and the ground rect covers the new
	# rect; the grid's own dimensions follow the debounce. No child is added or
	# removed here - the row count is written by the full-sync branch alone,
	# which never runs inside a resize notification.
	_repaint_all()
	if _terminal == null or _cell_w == 0: return
	if not _started:
		# The first real size a pane gets is the one it is drawn at: start the
		# child there instead of at the pre-layout guess, and arm no debounce -
		# the tile has never held another size, so there is nothing to settle.
		_start_child_if_ready()
		return
	# Transient layout states (collapsed sizes during splits, minimize, or
	# restore) must not collapse the grid into a tiny rewrap. Layout noise
	# computes to 4x2 cells; a real tile (grid layout guarantees >= 1/6 of
	# the window) is never below these floors, so reject anything smaller.
	if _grid_for_size(size) == Vector2i.ZERO:
		return
	# A divider drag changes the size on every motion event: restarting the
	# quiet period each time is what kept the text from following the divider.
	# The throttle accumulates instead and applies every RESIZE_DRAG_INTERVAL.
	_resize_pending = true
	if not _drag_resizing:
		_resize_timer = 0.0

## The workspace's divider drag started or ended for this pane (see
## `_drag_resizing`). The end asks for the one final reflow the drag's throttle
## may have left pending, so the committed geometry is applied on the next
## frame rather than after a quiet period.
func set_drag_resizing(active: bool) -> void:
	if _drag_resizing == active:
		return
	_drag_resizing = active
	if not active and _resize_pending:
		_resize_timer = maxf(_resize_timer, RESIZE_DEBOUNCE)

func _notification(what):
	match what:
		NOTIFICATION_RESIZED: _on_resize()
		NOTIFICATION_VISIBILITY_CHANGED:
			if not is_visible_in_tree() and not _aura_pinned:
				_aura_phase = 0.0
				_aura_accum = 0.0
				_repaint_overlay()
		NOTIFICATION_APPLICATION_FOCUS_OUT:
			_app_focused = false
			_repaint_overlay()
		NOTIFICATION_APPLICATION_FOCUS_IN:
			_app_focused = true
			_repaint_overlay()
		# The engine accepts `update_set_role`/`update_set_value` only while it
		# is updating this element, so the queued value is written here, not at
		# the call site (`A11y.set_text`).
		NOTIFICATION_ACCESSIBILITY_UPDATE: A11y.apply_update(self)

func _get_layout_state() -> Dictionary:
	var state = super._get_layout_state()
	# `shell_env` is deliberately absent: a saved file must not carry env.
	# The pane's own env lives in PaneEnvStore, keyed by attachment_id.
	var launch_line := PaneTypes.sanitize_launch(launch)
	# A launch line is the whole plan: its runner is the user's own shell, so
	# no saved program or argv can disagree with it.
	state.merge(
		{"launch": launch_line} if launch_line != ""
		else {"shell": shell_command, "shell_args": shell_args.duplicate()})
	state.merge({
		"rows": rows, "cols": cols,
		# `color_scheme_path` is deliberately absent: it is the global pair's
		# resolved member, pushed by `apply_to_terminal`. A pane's own scheme
		# lives in `PaneSchemeStore` (user-owned, keyed by attachment_id).
		"cursor_shape": cursor_shape, "cursor_blink": cursor_blink,
		"cursor_blink_speed": cursor_blink_speed, "cursor_color": cursor_color,
		"scroll_lines": scroll_lines,
		"default_fg": default_fg, "default_bg": default_bg,
		"beam_cursor_width": beam_cursor_width,
		"underline_cursor_height": underline_cursor_height,
	})
	# Only a pane that owns a cap saves one; an inheriting pane saves no key and
	# inherits again on restore.
	if _max_fps_override >= 0:
		state["max_fps"] = _max_fps_override
	# Only a font the user chose is saved: the bundled default is a `res://`
	# constant the pane already starts with, and a data value may not name one.
	if not font_path.begins_with("res://"):
		state["font_path"] = font_path
	return state

## The `apply_settings` keys that only the draw passes read, and whose own
## setters do not already repaint. `font_path`, `font_size`, `default_bg`,
## `color_scheme_path` and `terminal_padding` are deliberately absent: each
## setter repacks the grid when the value moves, and listing it here would paint
## the same grid twice. `default_fg` is absent because no draw pass reads it -
## the cell cache carries its own `fg` - so a change to it cannot alter a pixel.
const DRAW_READ_SETTINGS := [
	"cursor_shape", "cursor_blink", "cursor_blink_speed",
	"beam_cursor_width", "underline_cursor_height",
	"effect", "effect_intensity", "backdrop",
]

## The overlay-only draw keys: a change here repaints the overlay, not the grid.
const OVERLAY_READ_SETTINGS := [
	"focus_border_color", "selection_color", "scrollback_indicator_color",
	"agent_working_color", "agent_attention_color",
]

func _draw_read_values() -> Array:
	var out := []
	for key in DRAW_READ_SETTINGS:
		out.append(get(key))
	return out

func _overlay_read_values() -> Array:
	var out := []
	for key in OVERLAY_READ_SETTINGS:
		out.append(get(key))
	return out

func apply_settings(settings: Dictionary):
	# Restore serialized Color values from JSON round-trips.
	# Layout JSON stores Colors as "(r, g, b, a)" strings.
	_restore_color_strings(settings)
	# A carrier of `max_fps` is the pane's own choice; remember it so a later
	# global broadcast cannot overwrite it.
	if settings.has("max_fps"):
		_max_fps_override = int(settings["max_fps"])
	# A broadcast re-sends all fifteen keys on every save. Only a value the draw
	# passes read may cost a repaint, and one that did not move costs nothing:
	# the comparison is what makes `history_lines` or `shell_env` free, and what
	# makes the second broadcast of an appearance change (the appearance
	# listener's loop, then `_on_settings_changed`'s) a no-op.
	var before := _draw_read_values()
	var before_overlay := _overlay_read_values()
	super.apply_settings(settings)
	if _draw_read_values() != before:
		_repaint_all()
	elif _overlay_read_values() != before_overlay:
		_repaint_overlay()

func _restore_color_strings(dict: Dictionary):
	for key in ["default_fg", "default_bg", "cursor_color", "focus_border_color", "selection_color", "scrollback_indicator_color", "agent_working_color", "agent_attention_color"]:
		var v = dict.get(key)
		if not (v is String): continue
		var s: String = v.strip_edges()
		# Format from JSON: "(r, g, b, a)" — strip parens, parse floats
		if s.begins_with("(") and s.ends_with(")"):
			s = s.substr(1, s.length() - 2)
		var parts = s.split(",", false)
		if parts.size() >= 3:
			dict[key] = Color(float(parts[0]), float(parts[1]), float(parts[2]), float(parts[3]) if parts.size() > 3 else 1.0)
func _reload_fonts():
	_font = _load_font(font_path, "res://fonts/DejaVuSansMono.ttf")
	_font_bold = _load_font(font_bold_path, "res://fonts/DejaVuSansMono-Bold.ttf")
	_font_italic = _load_font(font_italic_path, "res://fonts/DejaVuSansMono-Oblique.ttf")

## Read and cache the scheme this pane draws with. A path change is what
## re-reads; a settings broadcast that passes the same global value does not.
func _load_scheme() -> void:
	var path := _scheme_path()
	if path == _scheme_loaded_path:
		return
	_scheme_loaded_path = path
	_scheme = SchemeLibrary.loaded(path)
	_scheme_cursor = Color.TRANSPARENT
	_scheme_selection = Color.TRANSPARENT
	if _scheme.is_empty():
		if path != "":
			push_warning("[TerminalPane] colour scheme did not load: %s" % path)
		return
	var cursor := SchemeLibrary.color(_scheme, "cursor", Color.TRANSPARENT)
	if cursor.a > 0.0:
		_scheme_cursor = Color(cursor, SCHEME_CURSOR_ALPHA)
	var selection := SchemeLibrary.color(_scheme, "selection", Color.TRANSPARENT)
	if selection.a > 0.0:
		_scheme_selection = Color(selection, SCHEME_SELECTION_ALPHA)

## Apply the pane's colours to the grid: the ANSI palette and the default
## foreground/background pair.
##
## With a scheme, the scheme's foreground and background are the grid's
## defaults, so a cell written with the terminal's own colours follows the
## scheme (`NamedColor::Foreground`/`Background` resolve to `Palette`'s
## fields). With none, the pane's own pair is the default. `_ground` is then
## read back from the grid rather than assumed, which is what makes the margin
## a resize exposes agree with the cells beside it.
##
## A scheme is parsed once by `SchemeLibrary` (capped, closed keys); the pane
## never reads the file itself. The grid does not exist before `start_shell`,
## so the pre-start branch paints the ground directly and the start path
## re-applies once the grid is there.
func _apply_palette():
	if _terminal == null or _terminal.get_rows() == 0:
		_load_scheme()
		_ground = SchemeLibrary.color(_scheme, "background", default_bg)
		_repaint_all()
		return
	_load_scheme()
	if _scheme.is_empty():
		_terminal.set_palette("")
		_terminal.set_default_colors(default_fg, default_bg)
	else:
		# Built first so the FFI call takes one plain argument.
		var palette_csv := ",".join(_scheme.get("palette", []))
		_terminal.set_palette(palette_csv)
		_terminal.set_default_colors(
			SchemeLibrary.color(_scheme, "foreground", default_fg),
			SchemeLibrary.color(_scheme, "background", default_bg))
	_ground = _terminal.get_background_color()
	_repaint_all()

## Re-read the pane's own scheme from `PaneSchemeStore`. The workspace calls
## this after the pane settings UI writes the store; an edit to another row
## leaves the path unchanged and costs no repaint.
func apply_scheme_override() -> void:
	if _scheme_path() != _scheme_loaded_path:
		_apply_palette()

## The colours the draw pass uses for the cursor and the selection. A pane's
## own cursor colour wins over a scheme; a scheme fills in while the colour is
## the shipped default. Selection has no per-pane UI, so a scheme's selection
## wins while one is active.
func _cursor_draw_color() -> Color:
	if cursor_color != CURSOR_COLOR_DEFAULT:
		return cursor_color
	return _scheme_cursor if _scheme_cursor.a > 0.0 else cursor_color

func _selection_draw_color() -> Color:
	return _scheme_selection if _scheme_selection.a > 0.0 else selection_color

## The colour the pane fills behind and around its grid. Always the grid's own
## background, so the draw pass and the cells agree by construction.
func ground_color() -> Color:
	return _ground

## Load one of the three font faces. `path` is data (a saved or global
## setting) and never reaches a resource loader: `TerminalFonts` reads bytes.
## `fallback` is a bundled `res://` constant and is the only `load()` path.
func _load_font(path: String, fallback: String) -> Font:
	var f := TerminalFonts.load_for(path, fallback)
	f.fixed_size = font_size
	return f

func _recompute_cell_metrics():
	if _font == null:
		return  # the setter runs at spawn, before _ready loads the faces
	_font.fixed_size = font_size
	_font_bold.fixed_size = font_size
	_font_italic.fixed_size = font_size
	_cell_w = _font.get_char_size('W'.unicode_at(0), font_size).x
	_cell_h = _font.get_height(font_size)
	if _effects != null:
		_effects.set_cell_height(_cell_h)
	custom_minimum_size = Vector2(MIN_SIZE_COLS * _cell_w + terminal_padding * 2.0,
		_cell_h * 2.0 + terminal_padding * 2.0)
	# Glyph metrics changed: existing cells must be redrawn even when the
	# derived rows/cols happen to be unchanged, and every band moves.
	_repaint_all()
	# A metric change can change how many cells fit (a padding or font-size
	# change). Re-ask the backend now instead of waiting for a tile resize:
	# rows/cols must stay the count the pane draws. A refusal is retried by
	# the resize debounce, like any other refused resize.
	if _started and _terminal != null:
		if not _resize_to_fit() and _grid_for_size(size) != Vector2i.ZERO:
			_resize_pending = true
			_resize_timer = 0.0

## Ask the backend for the grid the pane's current size fits. True when the
## grid already holds it (or now does); false when the tile cannot hold the
## minimum grid or the backend refused the resize (poisoned lock or a PTY
## resize that could not be queued) — the caller keeps `_resize_pending`
## armed so the debounce retries.
func _resize_to_fit() -> bool:
	if _terminal == null:
		return false
	var fitted := _grid_for_size(size)
	if fitted == Vector2i.ZERO:
		return false
	if fitted.x == cols and fitted.y == rows:
		return true
	if not _terminal.resize_grid(fitted.y, fitted.x):
		return false
	cols = fitted.x
	rows = fitted.y
	return true

func _process(delta):
	if not _started and _laid_out and Engine.get_process_frames() > _laid_out_frame:
		# The container sorts at the end of the frame that marked the tile, so
		# the body's size is final only now. This is also the only path that
		# starts a pane whose size never changes - a tile that cannot hold the
		# minimum grid clamps the body to its minimum, and laying that out
		# raises no resize. A hidden workspace does not process, so this never
		# fires for one.
		_start_child_if_ready()

	if not _cursor_pinned:
		if cursor_blink:
			_cursor_blink_timer += delta
			var toggled := false
			if _cursor_blink_timer > cursor_blink_speed:
				_cursor_blink_timer = 0.0
				_cursor_visible = not _cursor_visible
				toggled = true
			# The block fades between blink states instead of cutting; at Off it
			# snaps (GUI-207). The ramp rides _process, so a settled cursor adds
			# no redraw and no idle wakeup.
			var target := 1.0 if _cursor_visible else 0.0
			var prev := _cursor_alpha
			if not UiMotion.enabled():
				_cursor_alpha = target
			else:
				_cursor_alpha = move_toward(_cursor_alpha, target,
					delta / minf(0.08, cursor_blink_speed * 0.25))
			if toggled or _cursor_alpha != prev:
				_request_cursor_redraw()
		else:
			_cursor_visible = true
			if _cursor_alpha != 1.0:
				_cursor_alpha = 1.0
				_request_cursor_redraw()

	if _resize_pending:
		_resize_timer += delta
		var resize_threshold := RESIZE_DRAG_INTERVAL if _drag_resizing else RESIZE_DEBOUNCE
		if _resize_timer >= resize_threshold:
			if _grid_for_size(size) == Vector2i.ZERO:
				# Size collapsed between event and apply — keep waiting for
				# the stable geometry instead of applying a tiny grid.
				_resize_timer = 0.0
			else:
				# Recompute from the CURRENT size so the grid applies the
				# final stable geometry, never an intermediate cascade size.
				# `_resize_to_fit` writes cols/rows only when the backend took
				# the size; a refusal (poisoned grid lock or a dropped PTY
				# resize) leaves the debounce armed so the pane keeps asking,
				# and a panic in the call never returns at all — the GDScript
				# VM aborts this function at the FFI boundary — so cols/rows
				# can never claim a size the grid does not hold.
				_resize_pending = false
				if not _resize_to_fit():
					_resize_pending = true
					_resize_timer = 0.0

	_time_since_sync += delta
	if _time_since_sync >= _sync_interval + _sync_backoff:
		_time_since_sync = 0.0
		var gen = _terminal.get_grid_generation()
		if gen != _last_grid_gen:
			_last_grid_gen = gen
			_a11y_changed_ms = Time.get_ticks_msec()
			var t0 = Time.get_ticks_msec()
			# Damage tracking: fetch only modified cells unless the cache is empty (force full pack)
			var updates = _terminal.get_grid_updates_packed(_cell_cache.is_empty())
			var full: bool = updates.get("is_full", true)
			var damaged: Dictionary = {}
			if full:
				# Full grid sync (e.g. initial load, resize, or massive scroll)
				_cell_cache = updates
			else:
				# Partial sync: incrementally merge damaged cells into existing arrays
				var indices: PackedInt32Array = updates["indices"]
				var chars: Array = updates["chars"]
				var fg: PackedColorArray = updates["fg"]
				var bg: PackedColorArray = updates["bg"]
				var attrs: PackedInt32Array = updates["attrs"]
				var grid_cols: int = _cell_cache["cols"]
				var cc_chars: Array = _cell_cache["chars"]
				var cc_fg: PackedColorArray = _cell_cache["fg"]
				var cc_bg: PackedColorArray = _cell_cache["bg"]
				var cc_attrs: PackedInt32Array = _cell_cache["attrs"]
				for i in indices.size():
					var idx: int = indices[i]
					var r: int = int(idx / float(grid_cols))
					var c: int = idx % grid_cols
					var old_str: String = cc_chars[r]
					# Update the packed strings natively (bypasses full array recreation)
					cc_chars[r] = old_str.substr(0, c) + chars[i] + old_str.substr(c + 1)
					cc_fg[idx] = fg[i]
					cc_bg[idx] = bg[i]
					cc_attrs[idx] = attrs[i]
					damaged[r] = true
			_fetch_ms = Time.get_ticks_msec() - t0
			# The budget is a share of the wall clock, not of one 60 Hz frame:
			# at a stretched cadence the same sync is a smaller duty cycle, and
			# measuring it against the frame budget re-armed the back-off on
			# every sync, so a streaming pane parked at the ceiling (measured
			# 2026-11-13: 9 ms per sync is 2.25x a 60 Hz frame's budget and 9 %
			# of a 100 ms window). Over the scaled budget the cadence stretches;
			# under it, it walks back. A user-driven view is exempt from both.
			var user_driving := Time.get_ticks_msec() - _view_input_ms < VIEW_INPUT_GRACE_MS
			if not user_driving:
				var budget_ms := PANE_WORK_BUDGET_MS * (_sync_interval + _sync_backoff) / _sync_interval
				if _fetch_ms + _draw_ms > budget_ms:
					_sync_backoff = minf(
						maxf(_sync_backoff * 2.0, _sync_interval),
						maxf(MAX_SYNC_INTERVAL - _sync_interval, 0.0))
				else:
					_relax_sync_backoff()
			_cursor_visible = true
			_cursor_blink_timer = 0.0
			# The selection is grid-space: a scroll or new output moves its
			# viewport rows without changing the selection itself.
			_refresh_selection()
			_sync_scroll_hints()
			# Repaint what the update touched: a partial update queues the rows
			# its damage covers, a full one the whole grid. Every other visual
			# trigger queues its own layer (cursor blink, selection, search,
			# settings, metrics), and scroll/resize/palette all land on the
			# full branch because they bump the generation with new damage.
			if full:
				_repaint_all()
			else:
				_repaint_rows(damaged)
		else:
			# Nothing new since the last look: the pane has caught up.
			_relax_sync_backoff()
	_draw_ms = 0.0  # will be set on next _draw() call
	_slow_poll_timer += delta
	if _slow_poll_timer >= SLOW_POLL_INTERVAL:
		_slow_poll_timer = 0.0
		var t = _terminal.get_title()
		if t != _last_title and t != "":
			_last_title = t
			var display_title = pane_name if pane_name != "" else t
			title_changed.emit(display_title)
		_poll_agent_state()
	_advance_aura(delta, _aura_allowed())
	_a11y_tick(Time.get_ticks_msec())

# ── Accessible output ──────────────────────────────────────────────────
# A custom-drawn grid has no text element, so its content is exposed as the
# element's value (`A11y.set_text`) and published as text nodes on the tile's
# title bar (`A11y.publish`). `_cell_cache` is damage-tracked and already
# reflects the scroll offset and selection, so the value is the visible screen
# — no second read of the backend, and nothing that can disagree with the draw.

## The drawn grid as plain text: one line per viewport row, right-trimmed,
## trailing empty rows dropped.
func visible_text() -> String:
	var chars: Array = _cell_cache.get("chars", [])
	var lines: Array = []
	for i in chars.size():
		lines.append(str(chars[i]).strip_edges(false, true))
	while not lines.is_empty() and str(lines[lines.size() - 1]) == "":
		lines.remove_at(lines.size() - 1)
	return "\n".join(lines)


## The newest non-empty line — one sentence for a live announcement, never the
## whole buffer.
func _last_output_line() -> String:
	var chars: Array = _cell_cache.get("chars", [])
	for i in range(chars.size() - 1, -1, -1):
		var line := str(chars[i]).strip_edges()
		if line != "":
			return line
	return ""


func _a11y_tick(now: int) -> void:
	if not A11y.enabled():
		return
	# The value follows the screen and is limited only by `A11Y_PUSH_MS`. It is
	# deliberately NOT gated on the settle window: that window keys off the
	# grid's damage counter, which a repainting or resizing child refreshes
	# faster than the window elapses — so every pane that keeps changing never
	# published at all (measured 2026-11-13 on the v0.8.3 export: the pane's
	# element carried the description and a Text interface, and no `A11yText`
	# node existed for any pane). The screen text is what says whether there is
	# news; the counter is not.
	if now - _a11y_push_ms >= A11Y_PUSH_MS:
		_a11y_push_ms = now
		_push_accessibility_value()
	# The announcement says one line and waits for the grid to be quiet, so a
	# command's output arrives as one sentence instead of once per chunk. A
	# focused pane stays silent: its shell already echoes.
	if has_focus():
		return
	if now - _a11y_changed_ms < A11Y_SETTLE_MS:
		return
	A11y.publish(_a11y_host, A11y.LIVE_NAME,
		A11y.one_line(_last_output_line()), A11y.LIVE_POLITE)


func _on_a11y_focus_entered() -> void:
	# Focus asks "what is on this screen now": force the next push even when
	# the text has not changed since the last one.
	_a11y_last_value = ""
	_push_accessibility_value()


func _push_accessibility_value() -> void:
	# Resolved per push, not once in `_ready`: a tile rebuilt under the body (a
	# profile activation, a pane move) replaces the bar, and a host captured at
	# `_ready` then publishes into a freed node for the rest of the session.
	_a11y_host = A11y.announce_host(self)
	# Before the first sync the cache has no geometry: a "0 rows" description
	# is worse than none.
	var rows := int(_cell_cache.get("rows", 0))
	var cols := int(_cell_cache.get("cols", 0))
	if rows > 0 and cols > 0:
		accessibility_description = "%d rows, %d columns" % [rows, cols]
	var text := visible_text()
	if text == _a11y_last_value:
		return
	_a11y_last_value = text
	# The visible grid reaches AT as a readable text node (its name is the
	# content); the live line above is the announcement. `set_text` records the
	# value too, for the adapter that maps element values.
	A11y.set_text(self, text)
	A11y.publish(_a11y_host, A11y.TEXT_NAME, text)

# ── Agent-state badge (display only) ───────────────────────────────────
# Mirrors the tiered AgentState tracker from the engine. The badge never
# feeds decisions — it is a projection of what the terminal declared.
var _badge_state := ""

## Read the terminal's declared agent state. Called from the slow poll — the
## state changes on event arrival, not per frame, and each read crosses FFI.
##
## `_badge_state` is what this terminal's hook was last *delivered* (see
## `on_agent_state_changed`), so a read only reports a delta against it. The
## one read before any delivery is adopted silently: the workspace's prime
## scan owns the entry delivery, and announcing the spawn state here as well
## told every follower the same value twice.
func _poll_agent_state():
	var state := _terminal.get_agent_state()
	if state == _badge_state:
		return
	var delivered := _badge_state != ""
	_badge_state = state
	if delivered:
		agent_state_changed.emit(state)

## The terminal observes itself: the tiered tracker is this pane's own state.
func agent_state_source_id() -> String:
	return attachment_id

## Contract hook — the badge is applied here, not in the poll, so the badge
## and any custom pane's observation travel the same workspace dispatch. The
## delivery is recorded too: this hook is where the terminal learns what it
## has been told, and `_poll_agent_state` reports only deltas against it.
func on_agent_state_changed(state: String) -> void:
	_badge_state = state
	_apply_badge(state)

func _apply_badge(state: String):
	var badge := _resolve_badge()
	if badge != null:
		badge.show_state(state)
	_repaint_overlay()

func _resolve_badge() -> AgentBadge:
	var parent := get_parent()
	if parent == null:
		return null
	var tb := parent.get_node_or_null("TitleBar")
	if tb == null:
		return null
	return tb.get_node_or_null("StateBadge") as AgentBadge

func _request_cursor_redraw() -> void:
	_repaint_overlay()

## Capture only: freeze the cursor block at `alpha` (0-1) for a mid-fade shot;
## the blink clock holds still while pinned (GUI-207).
func pin_cursor_blink(alpha: float) -> void:
	_cursor_pinned = true
	_cursor_alpha = clampf(alpha, 0.0, 1.0)
	_repaint_overlay()

## Capture only: release the cursor pin and return to the visible blink state.
func unpin_cursor_blink() -> void:
	_cursor_pinned = false
	_cursor_visible = true
	_cursor_blink_timer = 0.0
	_cursor_alpha = 1.0
	_repaint_overlay()

func _grid_offset() -> Vector2:
	# Before the first grid sync the cache is empty; return a neutral
	# offset so mouse handling and hit-testing stay safe.
	var pad := float(terminal_padding)
	if _cell_cache.is_empty():
		return Vector2(pad, pad)
	var gc: int = _cell_cache["cols"]
	var gr: int = _cell_cache["rows"]
	var tw = gc * _cell_w; var th = gr * _cell_h
	return Vector2(pad + maxf((size.x - pad * 2.0 - tw) / 2.0, 0),
		pad + maxf((size.y - pad * 2.0 - th) / 2.0, 0))

## Create, free and order the paint layers for the grid the cache holds.
## Runs from a full repaint only: a partial update can never change the row
## count, and the tree is touched only when that count changed, so this is safe
## from `_on_resize`'s layout pass (the row count is written by the full-sync
## branch alone, which never runs inside a resize notification).
func _sync_layers():
	var n := int(_cell_cache.get("rows", 0))
	while _row_backgrounds.size() > n:
		var extra: Node2D = _row_backgrounds.pop_back()
		remove_child(extra)
		extra.queue_free()
	while _row_texts.size() > n:
		var extra_text: Node2D = _row_texts.pop_back()
		remove_child(extra_text)
		extra_text.queue_free()
	while _row_backgrounds.size() < n:
		_row_backgrounds.append(_new_layer(Layer.BG, _row_backgrounds.size()))
	while _row_texts.size() < n:
		_row_texts.append(_new_layer(Layer.TEXT, _row_texts.size()))
	_sync_effect_layer()
	if _overlay == null:
		_overlay = _new_layer(Layer.OVERLAY, 0)
	# The bands stay at the origin and draw at the grid's absolute coordinates.
	# A per-band transform would change the glyph subpixel phase: the text server
	# picks its raster from the position passed to `draw_string`, not from the
	# composed transform, so shifting the item instead of the pen repaints every
	# glyph with a different antialiasing than the single-canvas pass did.
	# The bands go to the front of the child list, so the search strip and the
	# scroll-hint buttons stay above the grid. Two separate passes: moving a
	# background band and then its text band interleaved leaves every text band
	# after the strip whenever the strip sits between the two groups, because
	# each `move_child` shifts the not-yet-placed siblings.
	#
	# The effect layer, when one is active, is first: it is the pane's ground,
	# and every band (and the overlay) draws above it. The ordering key covers
	# the layer's presence as well as the row count, because turning an effect
	# off frees it without changing `n`.
	var base := 1 if _effect_layer != null else 0
	var order_key := n * 2 + base
	if _layers_ordered != order_key:
		_layers_ordered = order_key
		if _effect_layer != null:
			move_child(_effect_layer, 0)
		for r in n:
			move_child(_row_backgrounds[r], base + r)
		for r in n:
			move_child(_row_texts[r], base + n + r)
		move_child(_overlay, base + 2 * n)

## Create, retire or re-parameterise the effect layer. Called from every layer
## sync; the material belongs to the layer alone (one draw command), which is
## why the effect cannot be a material on the grid's own canvas.
func _sync_effect_layer():
	# The one authoritative ground push: it runs from every full repaint, so a
	# direct `backdrop` write (the capture driver, a test) reaches the host too.
	if _effects == null and _gradient_backdrop():
		_ensure_effects()
	if _effects != null:
		_effects.set_backdrop_gradient(_gradient_backdrop())
		_effects.set_ground(_backdrop_top(), _ground)
	var wanted := _effects != null and _effects.wants_backdrop()
	if not wanted:
		if _effect_layer != null:
			remove_child(_effect_layer)
			_effect_layer.free()
			_effect_layer = null
		return
	if _effect_layer == null:
		_effect_layer = _new_layer(Layer.EFFECT, 0)
	_effect_layer.material = _effects.layer_material()
	_effect_layer.texture_filter = (
		CanvasItem.TEXTURE_FILTER_NEAREST if _effects.uses_buffer()
		else CanvasItem.TEXTURE_FILTER_LINEAR)

## One full-pane ground quad. The pane's own `_draw` skips its ground while this
## is active, and the row bands skip the default-background runs, so the effect
## is visible through the grid and every non-default cell stays opaque.
func _draw_effect(item: CanvasItem) -> void:
	if _effect_backdrop():
		_effects.paint(item, size)

## A buffer tick produced a frame; the layer's one draw must be re-issued to
## reference it.
func _repaint_effect() -> void:
	if _effect_layer != null:
		_effect_layer.queue_redraw()

## Freeze the ambient clock for a capture: grain is wall-clock driven, so a live
## buffer would never repeat between two runs of the same state.
func pin_effects() -> void:
	if _effects != null:
		_effects.pin(true)

## Fire a reactive cue on this pane. The host is created on demand: a pane with
## no ambient effect still answers a concept event.
func flash_effect(shape: String, tone: String) -> bool:
	_ensure_effects()
	return _effects.flash(shape, tone)

## Draw one cue's final frame for a capture.
func pin_effect_cue(shape: String, tone: String) -> void:
	_ensure_effects()
	_effects.pin_cue(shape, tone)

## True while an ambient effect owns the ground. The empty-cache guard keeps a
## pane that has not synced yet on today's behaviour (the wrapper's background).
func _effect_backdrop() -> bool:
	return (
		_effects != null
		and _effects.wants_backdrop()
		and not _cell_cache.is_empty()
		and int(_cell_cache.get("rows", 0)) > 0
	)

## True when the ground already paints this default-background cell - the
## ambient effect's quad or the gradient backdrop - so the row band must leave
## it uncovered.
func _backdrop_covers_background(bg: Color) -> bool:
	if bg != _ground:
		return false
	return _effect_backdrop() or _gradient_backdrop()

func _gradient_backdrop() -> bool:
	return backdrop == SettingsManager.BACKDROP_GRADIENT

## The gradient's upper stop: the scheme background moved toward white/black,
## or the ground itself under Flat - what the effect host paints as the quad's
## top edge and the buffer texture's first stop.
func _backdrop_top() -> Color:
	return UiTokens.backdrop_stop(_ground) if _gradient_backdrop() else _ground

func _sync_effects() -> void:
	if effect == "" or effect_intensity <= UiEffects.OFF:
		if _effects != null:
			_effects.configure("", UiEffects.OFF)
		return
	_ensure_effects()
	_effects.configure(effect, effect_intensity)

func _ensure_effects() -> void:
	if _effects != null:
		return
	_effects = PaneEffects.new()
	_effects.name = "PaneEffects"
	add_child(_effects)
	_effects.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_effects.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_effects.focus_mode = Control.FOCUS_NONE
	_effects.backdrop_frame.connect(_repaint_effect)
	_effects.set_ground(_backdrop_top(), _ground)
	_effects.set_backdrop_gradient(_gradient_backdrop())
	_effects.set_cell_height(_cell_h)

func _new_layer(kind: int, row: int) -> Node2D:
	var layer := Layer.new()
	layer.pane = self
	layer.kind = kind
	layer.row = row
	add_child(layer)
	return layer

## Repaint the whole grid: the ground rect, both bands of every row and the
## overlay. Anything that moves or recolours the grid calls this.
func _repaint_all():
	_full_repaints += 1
	_sync_layers()
	_painted_rows.resize(_row_texts.size())
	for r in _row_texts.size():
		_painted_rows[r] = r
		_row_backgrounds[r].queue_redraw()
		_row_texts[r].queue_redraw()
	if _effect_layer != null:
		_effect_layer.queue_redraw()
	queue_redraw()
	if _overlay != null:
		_overlay.queue_redraw()

## Repaint the rows a partial grid update damaged, and the overlay (the cursor
## may have moved onto one of them).
func _repaint_rows(damaged: Dictionary):
	_painted_rows.resize(damaged.size())
	var i := 0
	for r in damaged:
		_painted_rows[i] = r
		i += 1
	_painted_rows.sort()
	for r in _painted_rows:
		_repaint_row(r)
	if _overlay != null:
		_overlay.queue_redraw()

func _repaint_row(row: int):
	if row < 0 or row >= _row_texts.size():
		return
	_row_backgrounds[row].queue_redraw()
	_row_texts[row].queue_redraw()

## The band above the rows: a cursor blink or a highlight change never pays for
## a row.
func _repaint_overlay():
	if _overlay != null:
		_overlay.queue_redraw()

## Fade the border toward `gain`'s target. A second change kills the running
## tween and starts from the alpha on screen, so an interrupted sweep leaves
## exactly one border; Off writes the target and repaints once.
func _animate_focus(gain: bool) -> void:
	if _focus_pinned:
		return
	if _focus_tween != null and _focus_tween.is_valid():
		_focus_tween.kill()
	_focus_tween = null
	var target := 1.0 if gain else 0.0
	if not UiMotion.enabled():
		_focus_alpha = target
		_repaint_overlay()
		return
	var from := _focus_alpha
	var duration := UiMotion.duration_s(FOCUS_SWEEP_S)
	if duration <= 0.0:
		_focus_alpha = target
		_repaint_overlay()
		return
	_focus_tween = create_tween()
	_focus_tween.tween_method(func(value: float):
		_focus_alpha = value
		_repaint_overlay(), from, target, duration)

## Capture only: hold the border at `alpha` (0-1) and ignore later focus
## changes, so a staged `focus-sweep` state is pixel-identical between runs.
func pin_focus_sweep(alpha: float) -> void:
	_focus_pinned = true
	if _focus_tween != null and _focus_tween.is_valid():
		_focus_tween.kill()
	_focus_tween = null
	_focus_alpha = clampf(alpha, 0.0, 1.0)
	_repaint_overlay()

## Capture only: hold the search strip at `progress` of its arrival (0-1), so a
## staged state shows the shipped fade rather than only its final frame. Returns
## false when the strip has no arrival record to pin (a harness bug: an open
## strip is always an arrival).
func pin_search_reveal(progress: float) -> bool:
	if not _search_strip.has_meta(UiMotion.ARRIVAL_META):
		return false
	_search_strip.visible = true
	UiMotion.pin_arrival(_search_strip, progress)
	return true

## Capture only: hold the scrollback indicator's alpha (0-1). The indicator is
## drawn text, so this is the only seam a capture needs.
func pin_scroll_indicator(alpha: float) -> void:
	if _indicator_tween != null and _indicator_tween.is_valid():
		_indicator_tween.kill()
	_indicator_tween = null
	_indicator_alpha = clampf(alpha, 0.0, 1.0)
	_repaint_overlay()

func _draw():
	var t0 = Time.get_ticks_usec()
	# The pane's own canvas draws under every child, so it carries only the
	# ground: one fill that changes with the pane's size or the palette, never
	# with the grid's content. While an ambient effect or a Gradient backdrop
	# is active its layer paints the ground (with the effect in it), so this
	# fill is skipped - two alpha-bearing grounds would compound instead of
	# the scheme's own alpha.
	if not _cell_cache.is_empty() and int(_cell_cache.get("rows", 0)) > 0:
		if not _effect_backdrop():
			_draw_ground(self)
	_draw_ms += float(Time.get_ticks_usec() - t0) / 1000.0


## The pane's own ground fill: one flat rect. A Gradient backdrop or an
## ambient effect owns the ground through the effect layer (GUI-186), and
## `_draw` skips this fill while one does.
func _draw_ground(item: CanvasItem) -> void:
	item.draw_rect(Rect2(Vector2.ZERO, size), _ground)


## One row's background band. Consecutive cells of one colour merge into one
## rect, the merge the single-canvas pass ran. The band has no transform of its
## own (see `_sync_layers`), so every rect is at the grid's absolute position.
func _draw_row_background(item: CanvasItem, r: int):
	var t0 = Time.get_ticks_usec()
	var n_cols: int = _cell_cache.get("cols", 0)
	if n_cols > 0 and r < int(_cell_cache.get("rows", 0)):
		var bg_arr: PackedColorArray = _cell_cache["bg"]
		var off: Vector2 = _grid_offset()
		var row_y: float = off.y + r * _cell_h
		var c: int = 0
		while c < n_cols:
			var bg: Color = bg_arr[r * n_cols + c]
			var start_c: int = c
			c += 1
			while c < n_cols and bg_arr[r * n_cols + c] == bg:
				c += 1
			# While a backdrop paints the default background - an ambient
			# effect's quad or the gradient ground - a run at that same colour
			# would cover it; every other run (ANSI backgrounds, inverse
			# cells) still paints its own rect.
			if _backdrop_covers_background(bg):
				continue
			# One rect for the entire run of same-background cells
			item.draw_rect(Rect2(off.x + start_c * _cell_w, row_y, (c - start_c) * _cell_w, _cell_h), bg)
	_draw_ms += float(Time.get_ticks_usec() - t0) / 1000.0


## One row's text band. Consecutive cells that share font, colour and underline
## state go out as ONE `draw_string`: per-cell calls were the per-frame cost
## (a full 80×24 pane issued up to ~1 900 canvas items per repaint, nearly all
## of them a single glyph in a colour the neighbour already used).
func _draw_row_text(item: CanvasItem, r: int):
	var t0 = Time.get_ticks_usec()
	var n_cols: int = _cell_cache.get("cols", 0)
	if n_cols > 0 and r < int(_cell_cache.get("rows", 0)):
		var chars: Array = _cell_cache["chars"]
		var fg_arr: PackedColorArray = _cell_cache["fg"]
		var attrs: PackedInt32Array = _cell_cache["attrs"]
		var line: String = chars[r]
		var off: Vector2 = _grid_offset()
		var baseline: float = off.y + r * _cell_h + _font.get_ascent(font_size)
		var c := 0
		# The cell after a wide character is its zero-width spacer.
		var wide_prev := false
		while c < n_cols:
			var idx: int = r * n_cols + c
			var a: int = attrs[idx]
			var ch: String = line[c]
			if wide_prev or ch == " " or ch == "":
				# The old per-cell pass drew an underline for EVERY cell
				# carrying the attribute, spaces included; a text run stops at
				# a space, so an underlined space inside an underlined phrase
				# is drawn here. A wide character's spacer is not a cell of
				# its own and never was.
				if a & ATTR_UNDERLINE != 0 and not wide_prev:
					var seg_fg: Color = fg_arr[idx] as Color
					var seg_y: float = baseline + 2
					item.draw_line(Vector2(off.x + c * _cell_w, seg_y),
						Vector2(off.x + (c + 1) * _cell_w, seg_y), seg_fg, 1.0)
				wide_prev = a & ATTR_WIDE != 0
				c += 1
				continue
			var run_font = _font
			if a & ATTR_BOLD != 0: run_font = _font_bold
			if a & ATTR_ITALIC != 0: run_font = _font_italic
			var run_fg: Color = fg_arr[idx] as Color
			var run_underline: bool = a & ATTR_UNDERLINE != 0
			var text := ch
			var wide: bool = a & ATTR_WIDE != 0
			var run_end := c + 1
			# Extend while the next cell matches — and stop on a wide
			# character, whose spacer must not be drawn.
			while run_end < n_cols and not wide:
				var nidx: int = r * n_cols + run_end
				var nch: String = line[run_end]
				if nch == " " or nch == "": break
				var na: int = attrs[nidx]
				var nfg: Color = fg_arr[nidx] as Color
				if nfg != run_fg or (na & ATTR_UNDERLINE != 0) != run_underline: break
				var nfont = _font
				if na & ATTR_BOLD != 0: nfont = _font_bold
				if na & ATTR_ITALIC != 0: nfont = _font_italic
				if nfont != run_font: break
				text += nch
				wide = na & ATTR_WIDE != 0
				run_end += 1
			var x: float = off.x + c * _cell_w
			var y: float = baseline
			item.draw_string(run_font, Vector2(x, y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, run_fg)
			if run_underline:
				item.draw_line(Vector2(x, y + 2), Vector2(x + text.length() * _cell_w, y + 2), run_fg, 1.0)
			wide_prev = wide
			c = run_end
	_draw_ms += float(Time.get_ticks_usec() - t0) / 1000.0


## The band above the rows: everything the single-canvas paint drew after the
## cells, in the same order - focus border, cursor, scrollback indicator,
## selection, search highlights.
func _draw_overlay(item: CanvasItem):
	var t0 = Time.get_ticks_usec()
	if _terminal != null and not _cell_cache.is_empty() and int(_cell_cache.get("rows", 0)) > 0:
		var off: Vector2 = _grid_offset()
		var baseline: float = _font.get_ascent(font_size)
		# Focus border: an arrival, so it is drawn from its own alpha rather
		# than from `has_focus()` (a lost focus keeps fading out).
		if _focus_alpha > 0.0 and _focus_border_visible():
			_draw_focus_border(item)
		if _aura_visible():
			_draw_agent_aura(item)
		# Cursor: drawn from its own alpha so a blink fades the block instead of
		# cutting it (GUI-207).
		if _cursor_alpha > 0.01:
			_draw_cursor(item, off, baseline)
		# Scrollback indicator: text cached by `_sync_scroll_indicator`, drawn
		# from its own alpha so returning to live output fades it out instead of
		# dropping it in one frame.
		if _indicator_alpha > 0.0 and _indicator_text != "":
			# The search strip covers the pane's first two rows, so the indicator
			# moves below it while the strip is open instead of vanishing under it.
			var indicator_row := 2.5 if _search_strip.visible else 0.5
			item.draw_string(_font, Vector2(off.x + _cell_w * 0.5, off.y + _cell_h * indicator_row),
				_indicator_text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size,
				Color(scrollback_indicator_color,
					scrollback_indicator_color.a * _indicator_alpha))
		# Selection
		if not _sel_cells.is_empty():
			_draw_selection(item, off)
		# Search highlights
		_draw_search_highlights(item, off)
	_draw_ms += float(Time.get_ticks_usec() - t0) / 1000.0

## Whether the overlay paints the focus border: the pinned capture seam, or a
## focused pane in a focused application window.
func _focus_border_visible() -> bool:
	return _focus_pinned or _app_focused

## The focused frame: a 2 px border inset by half its stroke so the clip cannot
## halve it, plus a short inner accent rim so the pane reads as lit rather than
## merely outlined. Both live inside the pane bounds and never cover text ink
## beyond the thin edge cells.
func _draw_focus_border(item: CanvasItem) -> void:
	var alpha := focus_border_color.a * _focus_alpha
	var inset := FOCUS_BORDER_WIDTH * 0.5
	item.draw_rect(Rect2(inset, inset, size.x - FOCUS_BORDER_WIDTH,
		size.y - FOCUS_BORDER_WIDTH),
		Color(focus_border_color, alpha), false, FOCUS_BORDER_WIDTH)
	for i in FOCUS_RIM_FALLOFF.size():
		var edge := FOCUS_BORDER_WIDTH + 0.5 + float(i)
		var band := Rect2(edge, edge, size.x - edge * 2.0, size.y - edge * 2.0)
		if band.size.x <= 0.0 or band.size.y <= 0.0:
			break
		item.draw_rect(band,
			Color(focus_border_color, alpha * float(FOCUS_RIM_FALLOFF[i])),
			false, 1.0)

## The aura gate, pure so each false condition is assertable: the switch,
## Motion, an active badge state, visibility, window focus and a non-minimized
## window. A focused pane keeps its aura inside the focus frame.
func _aura_gate(aura_on: bool, motion_on: bool, state: String, visible: bool,
		window_focused: bool, minimized: bool) -> bool:
	return aura_on and motion_on \
		and (state == "working" or state == "needs-attention") \
		and visible and window_focused and not minimized

func _aura_allowed() -> bool:
	if _aura_pinned or not SettingsManager.cfg_agent_aura or not UiMotion.enabled():
		return false
	if _badge_state != "working" and _badge_state != "needs-attention":
		return false
	var win := get_window()
	var window_focused := win != null and win.has_focus()
	var minimized := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MINIMIZED
	return _aura_gate(true, true, _badge_state, is_visible_in_tree(),
		window_focused, minimized)

## Whether the overlay paints the aura: the live clock's gate, or a pinned
## capture frame that still obeys the switch, Motion and badge state.
func _aura_visible() -> bool:
	if _aura_pinned:
		return SettingsManager.cfg_agent_aura and UiMotion.enabled() \
			and (_badge_state == "working" or _badge_state == "needs-attention")
	return _aura_allowed()

## The border alpha for a badge state and phase (seconds).
func _aura_border_alpha(state: String, phase: float) -> float:
	if state == "working":
		return 0.25 + 0.18 * sin(phase * TAU * 0.5)
	if state == "needs-attention":
		return 0.45 + 0.35 * sin(phase * TAU * 1.2)
	return 0.0

func _ensure_aura_flare_texture() -> void:
	if _aura_flare_texture == null:
		_aura_flare_texture = UiEffects.radial_texture(int(AURA_FLARE_SIZE))

## A picked colour's alpha caps the animated aura, never brightens it past the
## chosen opacity. Pure so the cap is assertable without drawing.
static func capped_aura_alpha(base_alpha: float, colour: Color) -> float:
	return minf(base_alpha, colour.a)

func _draw_agent_aura(item: CanvasItem) -> void:
	var working := _badge_state == "working"
	var attention := _badge_state == "needs-attention"
	if not working and not attention:
		return
	var colour: Color = agent_working_color if working else agent_attention_color
	var alpha := capped_aura_alpha(_aura_border_alpha(_badge_state, _aura_phase), colour)
	# A centered 1 px stroke on the pane's exact bounds loses its outer half to
	# `clip_contents`, and a half-covered row/column rasterizes away on the top
	# and left edges. Inset by half a pixel so all four edges paint inside.
	# While the focus frame is on screen, slide the ring from the outer edge
	# (0.5 px) to the first slot inside the 2 px focus border (2.5 px) with the
	# focus fade, so the focused pane keeps a breathing inner accent without
	# changing the focus frame's own prominence.
	var edge := lerpf(0.5, FOCUS_BORDER_WIDTH + 0.5, _aura_focus_presence())
	var frame := Rect2(Vector2(edge, edge), size - Vector2(edge * 2.0, edge * 2.0))
	item.draw_rect(frame, Color(colour, alpha), false, 1.0)
	if attention:
		_ensure_aura_flare_texture()
		var shift := edge - 0.5
		item.draw_texture_rect(_aura_flare_texture,
			Rect2(size.x - AURA_FLARE_SIZE - shift, shift, AURA_FLARE_SIZE, AURA_FLARE_SIZE),
			false, Color(colour, alpha))

## The 30 Hz accumulator: one overlay redraw per elapsed period while allowed;
## when it stops, the phase resets to 0 and the frame clears.
func _advance_aura(delta: float, allowed: bool) -> void:
	if _aura_pinned:
		return
	if allowed:
		_aura_phase += delta
		_aura_accum += delta
		if _aura_accum >= AURA_PERIOD:
			_aura_accum = fmod(_aura_accum, AURA_PERIOD)
			_repaint_overlay()
	elif _aura_phase != 0.0 or _aura_accum != 0.0:
		_aura_phase = 0.0
		_aura_accum = 0.0
		_repaint_overlay()

## The aura ring's edge slides with the focus sweep, so a pinned aura frame
## ignores the live sweep unless the caller pinned focus too.
func _aura_focus_presence() -> float:
	if _aura_pinned:
		return _focus_alpha if _focus_pinned else 0.0
	return _focus_alpha if _focus_border_visible() else 0.0

## Capture only: freeze the aura phase and repaint one deterministic frame.
## The focus border keeps its own sweep (the ring ignores it once the aura is
## pinned); a caller needing the whole overlay static also calls
## `pin_focus_sweep()`.
func pin_agent_aura(phase: float) -> void:
	_aura_pinned = true
	_aura_phase = phase
	_aura_accum = 0.0
	if _badge_state == "needs-attention":
		_ensure_aura_flare_texture()
	_repaint_overlay()

func _draw_cursor(item: CanvasItem, off: Vector2, baseline: float):
	var cr = _terminal.get_cursor_row(); var cc = _terminal.get_cursor_col()
	if cr < 0 or cc < 0: return
	var cx = off.x + cc * _cell_w; var cy = off.y + cr * _cell_h
	var cursor_ch = ""
	if cr < _cell_cache.get("rows", 0) and cc < _cell_cache.get("cols", 0):
		var chars: Array = _cell_cache["chars"]
		cursor_ch = chars[cr][cc]
	var colour := _cursor_draw_color()
	colour.a *= _cursor_alpha
	var char_ink := Color(0, 0, 0, _cursor_alpha)

	match cursor_shape:
		0:
			item.draw_rect(Rect2(cx, cy, _cell_w, _cell_h), colour)
			if cursor_ch != " " and cursor_ch != "":
				item.draw_string(_font, Vector2(cx, cy + baseline), cursor_ch, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, char_ink)
		1:
			item.draw_rect(Rect2(cx, cy + _cell_h - underline_cursor_height, _cell_w, underline_cursor_height), colour)
		2:
			item.draw_rect(Rect2(cx, cy, beam_cursor_width, _cell_h), colour)
		_:
			item.draw_rect(Rect2(cx, cy, _cell_w, _cell_h), colour)
			if cursor_ch != " " and cursor_ch != "":
				item.draw_string(_font, Vector2(cx, cy + baseline), cursor_ch, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, char_ink)

func _draw_selection(item: CanvasItem, off: Vector2):
	for i in range(0, _sel_cells.size(), 3):
		var row: int = _sel_cells[i]
		var c0: int = _sel_cells[i + 1]
		var c1: int = _sel_cells[i + 2]
		item.draw_rect(Rect2(
			off.x + c0 * _cell_w, off.y + row * _cell_h,
			(c1 - c0 + 1) * _cell_w, _cell_h), _selection_draw_color())


## Selected text, read from the grid rows: text scrolled out of the viewport
## is still part of the copy.
func _get_selected_text() -> String:
	if _terminal == null:
		return ""
	return _terminal.get_selection_text()

func _gui_input(event):
	if event is InputEventKey and ShortcutManager.is_shortcut(event) and not _is_copy_paste(event):
		return
	if event is InputEventMouseButton or event is InputEventMouseMotion:
		_handle_mouse(event)
	elif event is InputEventKey and event.pressed:
		_handle_keyboard(event)

func _handle_mouse(event: InputEvent):
	# A child process that turned on mouse tracking (DECSET 1000/1002/1003)
	# owns these events: they are its input, not the pane's. Shift bypasses
	# reporting (the xterm convention) so text selection stays reachable, and
	# events the tracking mode does not cover fall through to the pane.
	var mode := _mouse_mode()
	if mode != 0 and not event.shift_pressed:
		if _report_mouse_event(event, mode):
			return
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				_take_focus(); _selecting = true
				_select_at(_mouse_to_cell(event.position))
			else: _selecting = false; _repaint_overlay()
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			_note_view_input()
			_terminal.scroll_up(scroll_lines)
			_sync_scroll_hints()
		if event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			_note_view_input()
			_terminal.scroll_down(scroll_lines)
			_sync_scroll_hints()
	if event is InputEventMouseMotion and _selecting:
		_extend_selection_to(_mouse_to_cell(event.position))

## Forward a mouse event to the child process. Returns true when the event
## went to the app — the pane then leaves selection and scrollback alone.
##
## Only the events the enabled tracking mode covers are forwarded: with 1000
## (click) a drag still selects text, with 1002 a drag belongs to the app, and
## 1003 additionally reports motion with no button held.
func _report_mouse_event(event: InputEvent, mode: int) -> bool:
	var tracking := mode & (MOUSE_MODE_CLICK | MOUSE_MODE_DRAG | MOUSE_MODE_MOTION)
	if tracking == 0:
		return false
	var cell := _mouse_to_cell(event.position)
	if cell.x < 0 or cell.y < 0:
		return false
	var mods := 0
	if event.shift_pressed: mods |= MOD_SHIFT
	if event.alt_pressed: mods |= MOD_ALT
	if event.ctrl_pressed: mods |= MOD_CTRL
	var point := cell + Vector2i.ONE  # the protocol is 1-based
	if event is InputEventMouseButton:
		var button := _protocol_button(event.button_index)
		if button < 0:
			return false
		if event.pressed:
			_take_focus()
		if button >= WHEEL_BUTTON_BASE:
			# Wheel events are press-only; their release is swallowed.
			if event.pressed:
				_send_to_term(encode_mouse_report(mode, false, button, point, mods))
			return true
		_send_to_term(encode_mouse_report(mode, not event.pressed, button, point, mods))
		return true
	if event is InputEventMouseMotion:
		var button := _motion_button(event.button_mask)
		var held := button != NO_BUTTON
		if held and mode & (MOUSE_MODE_DRAG | MOUSE_MODE_MOTION) == 0:
			return false
		if not held and mode & MOUSE_MODE_MOTION == 0:
			return false
		_send_to_term(encode_mouse_report(mode, false, button, point, mods, true))
		return true
	return false

## What a paste may carry: everything except C0 controls other than newline and
## tab, and DEL. Both branches of `build_paste_payload` go through this one
## filter, so they cannot drift apart.
##
## The bracketed branch needs it as much as the plain one. A bracketed paste is
## terminated by `ESC[201~`, and that terminator would come from the clipboard,
## so text containing it ends the paste early and everything after it - a
## newline included - arrives as typed input (the "pastejacking" shape, which
## any web page can plant with a copy-to-clipboard button). Dropping ESC removes
## that hole and every other sequence a bracketed application would interpret
## as input. A bare CR goes too: the PTY turns it into Enter. Newlines and tabs
## stay, because a multi-line paste into a shell is a normal thing to want.
static var _paste_control_re: RegEx = null

static func _paste_text(text: String) -> String:
	# Compiled once and cached: this runs on every paste, and the bracketed
	# branch is the common one (readline asks for DECSET 2004 by itself).
	if _paste_control_re == null:
		# C0 minus tab (0x09) and newline (0x0a), plus DEL.
		_paste_control_re = RegEx.create_from_string("[\\x00-\\x08\\x0b-\\x1f\\x7f]")
	return _paste_control_re.sub(text, "", true)

## Payload for a paste, given whether the application asked for bracketed
## paste (DECSET 2004).
##
## With bracketed paste the application receives the filtered text wrapped in
## `ESC[200~`/`ESC[201~` and can insert it as a block instead of treating
## newlines as Enter and control bytes as commands. Without it nothing can
## distinguish pasted text from typing, so the same filter is the whole guard.
static func build_paste_payload(text: String, bracketed: bool) -> String:
	var safe := _paste_text(text)
	if bracketed:
		return "\u001b[200~" + safe + "\u001b[201~"
	return safe

## Whether the child asked for bracketed paste. Split out so a test can
## drive the paste path without a live application on the other end (same
## shape as `_mouse_mode`).
func _is_bracketed_paste() -> bool:
	return _terminal != null and _terminal.is_bracketed_paste()

func _is_copy_paste(event: InputEventKey) -> bool:
	return _is_chord(event, &"term:copy") or _is_chord(event, &"term:paste")

## Whether `event` is a declared pane-local chord. `InputMap.has_action` is
## checked first: `InputEvent.is_action` on a missing action logs an engine
## error, which the GUT gate counts as a failure.
static func _is_chord(event: InputEvent, action: StringName) -> bool:
	return InputMap.has_action(action) and event.is_action(action, true)

func _get_clipboard_text() -> String:
	return DisplayServer.clipboard_get()

func _clear_selection():
	if _terminal != null:
		_terminal.selection_clear()
	_sel_cells = PackedInt32Array()
	_repaint_overlay()

## Start a selection at a viewport cell. A drag past the grid edge clamps to
## the nearest cell, and a pane with no grid yet ignores the press.
func _select_at(cell: Vector2i):
	var c := _clamp_to_grid(cell)
	if c.x < 0:
		return
	_terminal.selection_start(c.y, c.x)
	_refresh_selection()
	_repaint_overlay()

## Extend the live selection to a viewport cell.
func _extend_selection_to(cell: Vector2i):
	var c := _clamp_to_grid(cell)
	if c.x < 0:
		return
	_terminal.selection_extend(c.y, c.x)
	_refresh_selection()
	_repaint_overlay()

## Mouse coordinates outside the grid clamp to the nearest cell; a pane with
## no grid reports (-1, -1).
func _clamp_to_grid(cell: Vector2i) -> Vector2i:
	if cell.x < 0 or _terminal == null or _cell_cache.is_empty():
		return Vector2i(-1, -1)
	return Vector2i(
		clampi(cell.x, 0, int(_cell_cache["cols"]) - 1),
		clampi(cell.y, 0, int(_cell_cache["rows"]) - 1))

## Refresh the highlight's viewport cells from the grid selection. Scrolling
## and new output change these rows without touching the selection itself.
func _refresh_selection():
	if _terminal == null:
		_sel_cells = PackedInt32Array()
		return
	_sel_cells = _terminal.get_selection_cells()

## Return the viewport to live output. Split out so tests can observe when
## input asks for it: an unstarted grid makes the FFI call itself a no-op.
func _snap_to_bottom():
	_terminal.scroll_reset()
	_sync_scroll_hints()

## Re-read the grid offset. Which chevrons show (and where) is the widget's
## rule; this is the terminal's one sync point for both chrome readouts - the
## indicator fades on the same predicate, before the hints' own early return.
func _sync_scroll_hints() -> void:
	_sync_scroll_indicator()
	if _scroll_hints == null or _terminal == null:
		return
	_scroll_hints.sync()

## The scrollback indicator is drawn text, not a node, so it ramps its own
## alpha. `_indicator_text` is refreshed only while the view is off live output,
## so the last readable readout fades with the indicator instead of flipping to
## "0/N" on the way out.
func _sync_scroll_indicator() -> void:
	var so := 0 if _terminal == null else _terminal.get_scroll_offset()
	if so > 0:
		_indicator_text = "[Scroll: %d/%d lines]" % [so, _terminal.get_history_size()]
	var wanted := 1.0 if so > 0 else 0.0
	if wanted == _indicator_target:
		return
	_indicator_target = wanted
	if _indicator_tween != null and _indicator_tween.is_valid():
		_indicator_tween.kill()
	_indicator_tween = null
	if not UiMotion.enabled():
		_indicator_alpha = wanted
		_repaint_overlay()
		return
	_indicator_tween = create_tween()
	_indicator_tween.tween_method(func(v: float):
		_indicator_alpha = v
		_repaint_overlay(), _indicator_alpha, wanted, UiMotion.duration_s(INDICATOR_S))

## Up while any in-memory scrollback is above the viewport, and never while the
## search strip covers the pane's top edge (the strip owns that corner then).
func _can_scroll_start() -> bool:
	return _terminal != null and not _search_strip.visible \
		and _terminal.get_scroll_offset() < _terminal.get_history_size()

## Down while the view is off live output.
func _can_scroll_live() -> bool:
	return _terminal != null and _terminal.get_scroll_offset() > 0

## One jump to the oldest line the grid holds. The selection is grid-space, so
## the jump moves the highlight with its text; nothing here clears it.
func _jump_to_start() -> void:
	_note_view_input()
	_terminal.scroll_up(_terminal.get_history_size())
	_refresh_selection()
	_repaint_overlay()

## One click back to live output, with the same grid-space selection rule.
func _jump_to_live() -> void:
	_note_view_input()
	# The reset hides the control itself, so the two cannot disagree.
	_snap_to_bottom()
	_refresh_selection()
	_repaint_overlay()

## Answers whether the input was queued. `false` means the child has stopped
## reading and its bounded queue refused the text, so an IPC caller reports
## that instead of claiming success; keyboard callers may ignore it.
func _send_to_term(text: String) -> bool:
	_note_view_input()
	if not _started:
		return _buffer_input(text, false)
	return _terminal.send_text(text)

func _send_line_to_term(text: String) -> bool:
	_note_view_input()
	if not _started:
		return _buffer_input(text, true)
	return _terminal.send_line(text)

## Hold input for a child that does not exist yet: `inject`/`broadcast` can
## reach a pane in the frame it was created, and writing then would reach a
## terminal with no session and vanish. Queues the whole text or nothing - a
## partial line would reach the child cut in half, and the caller can be told
## the queue is full instead.
func _buffer_input(text: String, as_line: bool) -> bool:
	var room := MAX_PENDING_INPUT - _pending_bytes
	if text.length() > room:
		return false
	_pending_bytes += text.length()
	_pending_input.append({"line": as_line, "text": text})
	return true

func _flush_pending_input():
	if _pending_input.is_empty():
		return
	var queued := _pending_input
	_pending_input = []
	_pending_bytes = 0
	for seg in queued:
		if bool(seg["line"]):
			_terminal.send_line(str(seg["text"]))
		else:
			_terminal.send_text(str(seg["text"]))

func _handle_keyboard(event: InputEventKey):
	# Search bar escape — close search
	if _search_visible and event.keycode == KEY_ESCAPE:
		_close_search()
		accept_event(); return
	# The terminal's chords are declared in ShortcutManager (`term:*`), so this
	# handler and the About list read one spelling. Plain Ctrl+F is deliberately
	# NOT intercepted: it must keep flowing to the PTY (vim/less page-forward)
	# through the keymap/unicode path below — `is_action(…, true)` compares the
	# modifiers exactly, so only the chord reaches this branch. Auto-repeat is
	# consumed but ignored: holding the chord must not flip the bar on every
	# repeat.
	if _is_chord(event, &"term:search"):
		if not event.echo:
			_toggle_search()
		accept_event(); return
	if _is_chord(event, &"term:copy"):
		# Copy-only: always consume the event so it can never fall through
		# to a workspace shortcut. No selection → silent no-op.
		if not event.echo:
			var st = _get_selected_text()
			if st != "":
				DisplayServer.clipboard_set(st)
			_clear_selection()
		accept_event()
		return
	if _is_chord(event, &"term:paste"):
		# Consume repeats as well: falling through would reach _key_to_text
		# and send a literal ^V for every repeat of the chord.
		if not event.echo:
			var cl = _get_clipboard_text()
			if cl != "":
				_send_to_term(build_paste_payload(cl, _is_bracketed_paste()))
		accept_event(); return

	if event.keycode == KEY_PAGEUP:
		_note_view_input()
		_terminal.scroll_up(rows)
		_sync_scroll_hints(); accept_event(); return
	if event.keycode == KEY_PAGEDOWN:
		_note_view_input()
		_terminal.scroll_down(rows)
		_sync_scroll_hints(); accept_event(); return
	if event.keycode == KEY_ENTER or event.keycode == KEY_KP_ENTER:
		_clear_selection()
		_send_line_to_term(""); _snap_to_bottom(); accept_event(); return
	# Only input that reaches the child returns the view to live output: that
	# input is about to echo at the bottom. A bare modifier press (Ctrl or
	# Shift on the way to Shift+Ctrl+C) sends nothing, so a scrolled-back
	# view — and the selection anchored to what it shows — must stay put.
	# Try Rust keymap first (arrows, F-keys, Home, End, etc.)
	var bytes = _terminal.key_to_bytes(event.keycode, event.shift_pressed, event.alt_pressed, event.ctrl_pressed, event.meta_pressed)
	if bytes.size() > 0:
		_clear_selection()
		_snap_to_bottom()
		_send_to_term(bytes.get_string_from_ascii())
		accept_event(); return
	# Fall back to unicode + Ctrl+letter path
	var tx = _key_to_text(event)
	if tx != "":
		_clear_selection()
		_snap_to_bottom()
		if event.alt_pressed and not event.ctrl_pressed:
			tx = char(0x1b) + tx
		_send_to_term(tx)
	accept_event()

func _mouse_to_cell(pos: Vector2) -> Vector2i:
	if _cell_cache.is_empty() or _cell_w == 0:
		return Vector2i(-1, -1)
	var off = _grid_offset()
	return Vector2i(int((pos.x - off.x) / _cell_w), int((pos.y - off.y) / _cell_h))

func _key_to_text(event: InputEventKey) -> String:
	# Ctrl+letter → ASCII control character
	if event.ctrl_pressed and event.keycode >= KEY_A and event.keycode <= KEY_Z:
		return char(event.keycode - KEY_A + 1)
	# Printable unicode (handled by keymap if it was a special key)
	if event.unicode >= 32 and event.unicode != 127:
		return char(event.unicode)
	return ""
## The strip owns the arrow keys while it is open: letting them through reaches
## `_handle_keyboard`, which sends an arrow sequence to the child and snaps the
## view to the bottom. In the Live scope they are consumed and do nothing; in
## the History scope they move the results cursor.
func _on_search_bar_input(event):
	if not (event is InputEventKey) or not (event as InputEventKey).pressed:
		return
	var key := event as InputEventKey
	if key.keycode in [KEY_UP, KEY_DOWN]:
		if _scope_history:
			_move_history_cursor(-1 if key.keycode == KEY_UP else 1)
		_search_bar.accept_event()
		return
	if key.shift_pressed and key.keycode in [KEY_ENTER, KEY_KP_ENTER]:
		# Shift+Enter steps back; plain Enter stays the LineEdit's own submit.
		_jump_to_match(-1)
		_search_bar.accept_event()
		return
	if key.keycode == KEY_ESCAPE:
		_close_search()
		_search_bar.accept_event()
		return

## The strip arrives with the one fade every appearing surface uses; closing it
## fades it out and then hides it. The hide keeps `visible` true for the ramp
## (the surface is still on screen), and its callback is what returns the up
## chevron, because the strip owns the pane's top-right corner while visible.
func _show_search_strip() -> void:
	_search_strip.visible = true
	UiMotion.arrive(_search_strip, SEARCH_STRIP_MS)

func _hide_search_strip() -> void:
	if not _search_strip.visible:
		return
	UiMotion.dismiss(_search_strip, SEARCH_STRIP_MS, _on_search_strip_hidden)

func _on_search_strip_hidden() -> void:
	_sync_scroll_hints()
	_repaint_overlay()

func _toggle_search():
	_search_visible = not _search_visible
	if _search_visible:
		_show_search_strip()
	else:
		_hide_search_strip()
	_sync_scroll_hints()
	# The panel is visible iff the History scope has something to say; a fresh
	# open has no results in the list yet.
	_history_panel.visible = _scope_history and _history_list.get_child_count() > 0
	if _search_visible:
		_search_bar.grab_focus()
		_search_bar.select_all()
	else:
		_search_results.clear()
		_search_error = ""
		_clear_history_results()
		_repaint_overlay()
	_refresh_search_count()

func _close_search():
	_search_visible = false
	_hide_search_strip()
	_sync_scroll_hints()
	_search_results.clear()
	_search_error = ""
	_clear_history_results()
	_repaint_overlay()
	_refresh_search_count()
	grab_focus()

## Step through the matches from the strip's two buttons. Focus returns to the
## field so a click never stops the typing.
func _on_search_step(direction: int) -> void:
	_jump_to_match(direction)
	_search_bar.grab_focus()

## `n/m` on the strip: the highlighted ordinal out of the count, `0/m` before
## the first jump, or the engine's refusal. Hidden in the history scope, whose
## own results panel carries the answer.
func _refresh_search_count() -> void:
	var live := _search_visible and not _scope_history
	_search_count.visible = live
	_search_prev.visible = live
	_search_next.visible = live
	if not live:
		return
	if _search_error != "":
		_search_count.text = "Invalid pattern"
		_search_count.theme_type_variation = UiTheme.DANGER_LABEL
		_search_count.tooltip_text = _search_error
		return
	_search_count.theme_type_variation = UiTheme.MUTED_LABEL
	_search_count.tooltip_text = "Enter: next match · Shift+Enter: previous match"
	var count := int(_search_results.get("count", 0))
	var current := int(_search_results.get("current", -1))
	if count == 0:
		_search_count.text = "0/0"
	elif current < 0:
		_search_count.text = "0/%d" % count
	else:
		_search_count.text = "%d/%d" % [current + 1, count]

func _on_search_text_changed(new_text: String):
	_do_search(new_text)

func _on_search_submitted(_new_text: String):
	if _scope_history:
		# Enter copies the row the cursor shows, so the results never need the
		# pointer for the one action they exist for.
		if _history_cursor >= 0:
			_on_history_result_clicked(_history_cursor)
		return
	if _search_results.get("count", 0) == 0:
		return
	if int(_search_results.get("current", -1)) < 0:
		# First Enter after a search: select the first match *past* the
		# current view rather than index 0. Starting from 0 made the first
		# press look like a no-op whenever the opening match was already on
		# screen, which reads as "press Enter twice".
		_search_results["current"] = _first_unseen_match_index() - 1
	_jump_to_match(1)

## Index of the earliest match not already scrolled into view, or 0 when every
## match is visible. Mirrors `_jump_to_match`'s centering arithmetic so the two
## agree on where a match sits relative to the viewport.
func _first_unseen_match_index() -> int:
	var rows_arr: Array = _search_results.get("rows", [])
	var history: int = _terminal.get_history_size()
	var cur_offset: int = _terminal.get_scroll_offset()
	var half: int = int(rows / 2.0)
	for i in rows_arr.size():
		if history - int(rows_arr[i]) + half > cur_offset:
			return i
	return 0

func _on_scope_toggled():
	_scope_history = not _scope_history
	_scope_btn.text = "History" if _scope_history else "Live"
	_search_bar.placeholder_text = "Search (FTS5)..." if _scope_history else "Search (regex)..."
	_search_results.clear()
	_clear_history_results()
	_repaint_overlay()
	if _search_visible and _search_bar.text != "":
		_do_search(_search_bar.text)
	_refresh_search_count()
	# Toggling is a click on a tab stop; the keyboard goes back to the field so
	# the next keystroke keeps filtering.
	if _search_visible:
		_search_bar.grab_focus()

func _do_search(pattern: String):
	if pattern == "":
		_search_results.clear()
		_search_error = ""
		_clear_history_results()
		_repaint_overlay()
		_refresh_search_count()
		return
	if _scope_history:
		_do_history_search(pattern)
		return
	var result = _terminal.search_grid(pattern)
	if result.has("error"):
		_search_error = result["error"]
		_search_results.clear()
	else:
		_search_error = ""
		_search_results = result
		_search_results["current"] = -1
	_repaint_overlay()
	_refresh_search_count()

func _do_history_search(pattern: String):
	var parsed = JSON.parse_string(str(_terminal.search_history(pattern, 100)))
	if parsed == null or not parsed is Dictionary:
		_search_error = "History search returned an unreadable response"
		_history_results = []
		_history_stored_lines = 0
		_rebuild_history_panel()
		_refresh_search_count()
		return
	_search_error = str(parsed.get("error", ""))
	_history_stored_lines = int(parsed.get("stored_lines", 0))
	_history_results = parsed.get("results", [])
	_rebuild_history_panel()
	_refresh_search_count()

func _rebuild_history_panel():
	_clear_history_list()
	_history_cursor = -1
	if _history_results.is_empty():
		# A failed query, a missing store and a genuine no-match all used to
		# look identical: an empty panel that never even appeared. Say which.
		var msg := _search_error
		if msg == "":
			msg = (
				"No line in this pane's saved history matches."
				if _history_stored_lines > 0
				else "No history stored for this pane yet."
			)
		var lbl := Label.new()
		lbl.text = msg
		lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		lbl.custom_minimum_size = Vector2(0, 24)
		_history_list.add_child(lbl)
	else:
		for entry in _history_results:
			var index := _history_list.get_child_count()
			var line_num: int = int(entry[0])
			var full_text: String = str(entry[1])
			var btn := UiWidgets.button("line %d: %s" % [line_num, full_text.left(200)])
			btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
			# A tab stop with the palette's cursor: Up/Down walk the rows, Enter
			# copies the focused one, and `_history_cursor` holds the same value
			# whichever way the user got there.
			btn.focus_mode = Control.FOCUS_ALL
			btn.toggle_mode = true
			btn.theme_type_variation = UiTheme.SELECTED_ROW
			btn.tooltip_text = "Copy line %d to the clipboard (Enter)" % line_num
			btn.clip_text = true
			btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn.pressed.connect(_on_history_result_clicked.bind(index))
			btn.focus_entered.connect(_on_history_row_focused.bind(index))
			btn.gui_input.connect(_on_history_row_input.bind(btn))
			_history_list.add_child(btn)
	# Shown whenever the History scope is active with a query, so the
	# explanation for an empty list is visible rather than implied.
	_history_panel.visible = _scope_history and _search_visible

## The result rows in list order. The explanation row is a Label, not a row.
func _history_row_buttons() -> Array[Button]:
	var out: Array[Button] = []
	for c in _history_list.get_children():
		if c is Button:
			out.append(c as Button)
	return out

## Drop the list's children now rather than at the end of the frame: a queued
## child still reports as a child, and a cursor move in the same frame would
## count a row that is on its way out.
func _clear_history_list() -> void:
	for c in _history_list.get_children():
		_history_list.remove_child(c)
		c.queue_free()

## Show the cursor. A focused row sets the same cursor, so an arrow-walked list
## and a Tab-walked one cannot disagree about what Enter copies; the pressed
## state of `SELECTED_ROW` is the cursor, which is why the row's focus stylebox
## can stay empty.
func _apply_history_cursor() -> void:
	var rows := _history_row_buttons()
	for i in rows.size():
		rows[i].set_pressed_no_signal(i == _history_cursor)
	if _history_cursor >= 0 and _history_cursor < rows.size():
		_history_panel.ensure_control_visible(rows[_history_cursor])

## Up/Down from the field: move the cursor over the rows, clamped.
func _move_history_cursor(delta: int) -> void:
	var count := _history_row_buttons().size()
	if count == 0:
		return
	_history_cursor = KeyboardFocus.next_index(_history_cursor, count, delta)
	_apply_history_cursor()

func _on_history_row_focused(index: int) -> void:
	_history_cursor = index
	_apply_history_cursor()

## Up/Down on a focused row move focus, and with it the cursor, instead of
## reaching the child process as arrow keys.
func _on_history_row_input(event: InputEvent, row: Button) -> void:
	if not (event is InputEventKey) or not (event as InputEventKey).pressed:
		return
	var key := event as InputEventKey
	var step := 0
	match key.keycode:
		KEY_UP: step = -1
		KEY_DOWN: step = 1
		_: return
	row.accept_event()
	var rows := _history_row_buttons()
	var index := rows.find(row)
	if index < 0:
		return
	var next_i := KeyboardFocus.next_index(index, rows.size(), step)
	if next_i >= 0 and next_i != index:
		rows[next_i].grab_focus()

func _clear_history_results():
	_history_results.clear()
	_history_cursor = -1
	_clear_history_list()
	_history_panel.visible = false

## The one copy path: a click, a focused row's Enter and the field's Enter all
## arrive here, so the toast and the cursor always name the same row.
func _on_history_result_clicked(index: int) -> void:
	if index < 0 or index >= _history_results.size():
		return
	var entry: Array = _history_results[index]
	var line_num := int(entry[0])
	_history_cursor = index
	_apply_history_cursor()
	DisplayServer.clipboard_set(str(entry[1]))
	ToastManager.info("Copied line %d" % line_num)

func _jump_to_match(direction: int):
	var count: int = _search_results.get("count", 0)
	if count == 0: return
	var rows_arr: Array = _search_results["rows"]
	var current: int = _search_results.get("current", -1)
	current = (current + direction) % count
	if current < 0: current = count - 1
	_search_results["current"] = current

	# Scroll to center the matched line in the viewport
	var match_row: int = rows_arr[current]
	var history: int = _terminal.get_history_size()
	var target_offset: int = clampi(history - match_row + int(rows / 2.0), 0, history)
	var cur_offset: int = _terminal.get_scroll_offset()
	var delta: int = target_offset - cur_offset
	if delta > 0:
		_note_view_input()
		_terminal.scroll_up(delta)
	elif delta < 0:
		_note_view_input()
		_terminal.scroll_down(-delta)
	_sync_scroll_hints()
	_repaint_overlay()
	_refresh_search_count()

func _draw_search_highlights(item: CanvasItem, off: Vector2):
	if _search_results.is_empty(): return
	var count: int = _search_results.get("count", 0)
	if count == 0: return
	var rows_arr: Array = _search_results["rows"]
	var cols_arr: Array = _search_results["cols"]
	var current: int = _search_results.get("current", -1)
	var history: int = _terminal.get_history_size()
	var display_offset: int = _terminal.get_scroll_offset()
	var n_cols: int = _cell_cache.get("cols", 0)

	for i in count:
		var match_row: int = rows_arr[i]
		# Convert from scrollback-relative to display-relative
		# match_row=0 means top of scrollback = Line(-history)
		# Display top = Line(-display_offset)
		var display_row: int = match_row - (history - display_offset)
		if display_row < 0 or display_row >= rows: continue
		var match_col: int = cols_arr[i]
		if match_col < 0 or match_col >= n_cols: continue
		# Read at draw time: the palette switches at runtime.
		var p := UiPalette.active()
		var color = p.SEARCH_ACTIVE if i == current else p.SEARCH_HIGHLIGHT
		item.draw_rect(Rect2(off.x + match_col * _cell_w, off.y + display_row * _cell_h, _cell_w, _cell_h), color)

## The process/grid document the pane API promises, unchanged for terminals.
func status_document() -> Variant:
	if _terminal == null:
		return null
	var parsed = JSON.parse_string(str(_terminal.get_status()))
	return parsed if parsed is Dictionary else null

func _pane_type() -> String:
	return "terminal"

func _default_title() -> String:
	return shell_command.get_file() if shell_command else "terminal"

func _build_pane_settings_ui(panel: Control) -> Control:
	var v = VBoxContainer.new()
	v.add_theme_constant_override("separation", UiTokens.SPACE_MD)

	# ── Shared pane controls ──
	var name_le := UiWidgets.text_field(pane_name, _default_title())
	_make_row(v, "Name:", name_le, panel)

	var attach_le := UiWidgets.text_field(attachment_id, "agent-terminal")
	_make_row(v, "Attachment ID:", attach_le, panel)
	# The one field that needs a sentence: it is how a command, an MCP tool
	# or an agent names this pane, and the old panel showed `pane-…` with no
	# explanation of what would read it.
	var attach_hint = Label.new()
	attach_hint.text = "The id IPC, MCP and agent commands address this pane by."
	attach_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	attach_hint.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	attach_hint.theme_type_variation = UiTheme.MUTED_LABEL
	v.add_child(attach_hint)

	var font_spin := UiWidgets.number_field(font_size, PaneTypes.FONT_SIZE_MIN, PaneTypes.FONT_SIZE_MAX)
	_make_row(v, "Font size:", font_spin, panel)

	v.add_child(HSeparator.new())

	# ── Shell ──
	# The one writer of a spawn plan a user can reach. Spawn-time, not live:
	# the child already running is a different process, and replacing it would
	# discard its scrollback.
	var launch_le := UiWidgets.text_field(launch, "Your shell (%s)" % SettingsManager.cfg_shell_command)
	launch_le.name = "LaunchCommand"
	_make_row(v, "Launch command:", launch_le, panel)
	var launch_hint = Label.new()
	launch_hint.text = "Runs through your shell at this pane's next start — it does not change the program already running here."
	launch_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	launch_hint.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	launch_hint.theme_type_variation = UiTheme.MUTED_LABEL
	v.add_child(launch_hint)

	# The pane's own directory (`PaneCwdStore`): user-owned, spawn-time, and
	# the one place a single tile can point somewhere other than its workspace.
	var dir_block := _build_pane_dir_row(panel)
	v.add_child(dir_block)

	var env_te := UiWidgets.text_area(60.0)
	env_te.text = PaneEnvStore.env_for(attachment_id)
	env_te.placeholder_text = "KEY=value (one per line) — empty inherits the global environment"
	env_te.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	env_te.text_changed.connect(func(): panel._debounce_timer.start())
	_add_setting_row(v, "Environment:", env_te)

	v.add_child(HSeparator.new())

	# ── Cursor ──
	var cursor_shape_opt := UiWidgets.radio_group(
		PackedStringArray(["Block", "Underline", "Beam"]), cursor_shape,
		func(_i): panel._debounce_timer.start())
	cursor_shape_opt.name = "CursorShapeOpt"
	_make_row(v, "Cursor:", cursor_shape_opt, panel)

	var cursor_blink_cb := UiWidgets.toggle("Cursor blink", cursor_blink)
	cursor_blink_cb.toggled.connect(func(_p): panel._debounce_timer.start())
	v.add_child(cursor_blink_cb)

	var blink_spin := UiWidgets.number_field(cursor_blink_speed, 0.1, 2.0, 0.1)
	_make_row(v, "Blink speed:", blink_spin, panel)

	var cursor_color_btn := UiWidgets.color_picker(cursor_color)
	var cursor_lbl := _make_row(v, "Cursor color:", cursor_color_btn, panel)
	ColorSwatch.attach(cursor_lbl, cursor_color_btn)

	var beam_spin := UiWidgets.number_field(beam_cursor_width, 1, 8)
	_make_row(v, "Beam width:", beam_spin, panel)

	var uline_spin := UiWidgets.number_field(underline_cursor_height, 1, 8)
	_make_row(v, "Underline height:", uline_spin, panel)

	v.add_child(HSeparator.new())

	# ── Grid ──
	# No Rows/Cols controls: the pixel fit owns the grid. `rows`/`cols` are the
	# fallback for a tile that cannot hold the minimum grid, and they come from
	# a saved layout - not from a control that would look like it resizes the
	# live pane (it used to, and the next resize reverted it).
	var scroll_spin := UiWidgets.number_field(scroll_lines, 1, 10)
	_make_row(v, "Scroll lines:", scroll_spin, panel)

	v.add_child(HSeparator.new())

	# ── Appearance ──
	var fg_btn := UiWidgets.color_picker(default_fg)
	var fg_lbl := _make_row(v, "Default FG:", fg_btn, panel)
	ColorSwatch.attach(fg_lbl, fg_btn)

	var bg_btn := UiWidgets.color_picker(default_bg)
	var bg_lbl := _make_row(v, "Default BG:", bg_btn, panel)
	ColorSwatch.attach(bg_lbl, bg_btn)

	# Font path picker — stored as metadata to avoid closure capture issues
	var font_btn := UiWidgets.button(font_path.get_file())
	font_btn.set_meta("path", font_path)
	font_btn.clip_text = true
	font_btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	font_btn.pressed.connect(func():
		var dlg := AppDialog.picker(panel, "Font", FileDialog.FILE_MODE_OPEN_FILE)
		dlg.current_path = font_btn.get_meta("path", "")
		dlg.add_filter(PaneTypes.font_filter(), "Fonts")
		dlg.file_selected.connect(func(path: String):
			font_btn.set_meta("path", path)
			font_btn.text = path.get_file()
			panel._debounce_timer.start()
			dlg.queue_free())
		dlg.canceled.connect(dlg.queue_free)
		AppDialog.popup(dlg))
	_make_row(v, "Font:", font_btn, panel)

	# The pane's own scheme (PaneSchemeStore, keyed by attachment_id). The empty
	# item follows the global dark/light pair, so this row is the exception and
	# Settings -> Appearance is still the rule.
	var scheme_picker := SchemePicker.new()
	scheme_picker.name = "PaneSchemePicker"
	scheme_picker.tooltip_text = "This pane's own scheme; empty follows Settings"
	scheme_picker.setup(PaneSchemeStore.scheme_for(attachment_id), "(follow Settings)")
	scheme_picker.scheme_chosen.connect(func(_path: String): panel._debounce_timer.start())
	_make_row(v, "Color scheme:", scheme_picker, panel)

	# ── Gather func ──
	panel._gather_func = func():
		return {
			"pane_name": name_le.text.strip_edges(),
			"attachment_id": PaneTypes.sanitize_attachment_id(attach_le.text.strip_edges()),
			"font_size": int(font_spin.value),
			"launch": launch_le.text.strip_edges(),
			"pane_cwd": dir_block.get_meta("path", ""),
			"shell_env": env_te.text,
			"cursor_shape": UiWidgets.radio_index(cursor_shape_opt),
			"cursor_blink": cursor_blink_cb.button_pressed,
			"cursor_blink_speed": blink_spin.value,
			"cursor_color": cursor_color_btn.color,
			"beam_cursor_width": int(beam_spin.value),
			"underline_cursor_height": int(uline_spin.value),
			"scroll_lines": int(scroll_spin.value),
			"default_fg": fg_btn.color,
			"default_bg": bg_btn.color,
			"font_path": font_btn.get_meta("path", ""),
			"pane_scheme": scheme_picker.get_selected_path(),
		}

	return v

func _make_row(parent: VBoxContainer, label: String, control: Control, panel: Control) -> Label:
	var row := _add_setting_row(parent, label, control)
	if control is SpinBox:
		control.value_changed.connect(func(_v: float): panel._debounce_timer.start())
	elif control is LineEdit:
		control.text_changed.connect(func(_s: String): panel._debounce_timer.start())
	elif control is OptionButton:
		control.item_selected.connect(func(_idx: int): panel._debounce_timer.start())
	elif control is ColorPickerButton:
		control.color_changed.connect(func(_c: Color): panel._debounce_timer.start())
	return row.get_meta(UiWidgets.LABEL_NODE_META) as Label
