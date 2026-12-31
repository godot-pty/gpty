extends OverlayPanel
class_name SettingsPanel

## Asks the workspace to open the visual concept editor over this panel.
signal request_graph_editor

var _debounce_timer: Timer = null
var _workspace: Control
## The card's one size: the rail, the content column and the 232 px preview
## column at their design widths. Every section gets this size, so a section
## switch never re-lays the card out; only a smaller window shrinks it
## (`fit_card`), down to the window less `CARD_EDGE` per side.
const CARD_SIZE := Vector2(960, 640)
## The eight sections, in rail order. The ids are stable; `SECTION_TITLES` is
## the one display-name map the rail, the header, the deep links and the
## capture harness share.
const SETTINGS_SECTIONS := ["system", "performance", "terminal", "appearance",
	"shortcuts", "reasoning", "concepts", "commands", "about"]
const SECTION_TITLES := {
	"system": "System", "performance": "Performance",
	"terminal": "Terminal", "appearance": "Appearance",
	"reasoning": "Reasoning", "concepts": "Concepts", "commands": "Commands",
	"shortcuts": "Shortcuts", "about": "About",
}
## The sections that show the live sample: the Appearance mocks and the
## Performance scratch graph (GUI-193). The sample is hidden and paused on
## every other section.
const PREVIEW_SECTIONS := ["appearance", "performance"]
## The rail takes only the width its labels need, clamped; the icon mode is the
## sidebar's 48 px column. `RAIL_ICONS_WIDTH` must equal `Sidebar.ICONS_WIDTH`.
const RAIL_MIN_WIDTH := 96.0
const RAIL_MAX_WIDTH := 116.0
const RAIL_ICONS_WIDTH := 48.0
const SECTION_GLYPHS := {
	"system": Icons.SETTINGS,
	"performance": Icons.GAUGE,
	"terminal": Icons.TERMINAL_WINDOW,
	"appearance": Icons.PALETTE,
	"reasoning": Icons.BRAIN,
	"concepts": Icons.TREE_STRUCTURE,
	"commands": Icons.COMMAND,
	"shortcuts": Icons.KEYBOARD,
	"about": Icons.INFO,
}
const PREVIEW_WIDTH := 232.0
## Below this card width the preview column is hidden rather than squeezing the
## form: the 800x500 window clamps the card to 784 and lands here.
const PREVIEW_MIN_CARD_WIDTH := 800.0
## Below this card width every setting field is wide: at the 560 px floor the
## half column cannot hold a label and its control, so the packer stops pairing.
const COMPACT_CARD_WIDTH := 720.0
## The frame-cap picker's steps (GUI-189 moved it from System to Performance):
## the numbers, "Native" (follow the monitor) and "Unlimited". `cfg_max_fps`
## outside this list shows as its own trailing "(custom)" entry, house shape.
const FPS_PRESETS: Array[int] = [60, 120, 144, 165, 240, -1, 0]
const FPS_LABELS: Array[String] = ["60", "120", "144", "165", "240", "Native", "Unlimited"]
## The three one-click atmosphere presets at the top of Appearance. Each writes
## five settings and saves once; there is no active-preset state, because the
## controls below are the record of what was written. The backdrop values are
## integers because a const cannot read the SettingsManager autoload; the test
## compares them to BACKDROP_FLAT/GRADIENT so a drift fails.
const ATMOSPHERE_PRESETS := [
	{
		"id": "minimal", "label": "Minimal",
		"tooltip": "Flat ground, no effect, quiet motion. Writes these settings now; the controls below show the result.",
		"backdrop": 0, "effect": "crt",
		"intensity": UiEffects.OFF, "motion": UiMotion.SUBTLE,
		"graph_theme": "default",
	},
	{
		"id": "gradient", "label": "Gradient & Depth",
		"tooltip": "Scheme gradient with a soft vignette. Writes these settings now; the controls below show the result.",
		"backdrop": 1, "effect": "vignette",
		"intensity": UiEffects.SUBTLE, "motion": UiMotion.SUBTLE,
		"graph_theme": "default",
	},
	{
		"id": "phosphor", "label": "Phosphor CRT",
		"tooltip": "Gradient under CRT scanlines. Writes these settings now; the controls below show the result.",
		"backdrop": 1, "effect": "crt",
		"intensity": UiEffects.SUBTLE, "motion": UiMotion.SUBTLE,
		"graph_theme": "default",
	},
]
## The card itself, so a resize and every dialog can read its real width - below
## the design width plus the card edge the clamp makes it narrower.
var _card: Panel = null
## The rail's scroll/box and one button per section, by id.
var _rail_scroll: ScrollContainer = null
var _rail_width_tween: Tween = null
var _rail_width_initialized := false
var _rail: VBoxContainer = null
var _rail_mode_btn: Button = null
var _rail_buttons := {}
## The content host and one record per section:
## {host, header, reset_host, body, content, fill}.
var _content_host: Control = null
var _sections := {}
## The live sample (Appearance only) and the buttons that drive it. The buttons
## live in the sections, not the preview, so every one is registered here to be
## disabled when the column is hidden.
var _preview: SettingsPreview = null
var _preview_actions: Array[Button] = []
## Which section the rail shows and the back/forward trail over visited
## sections. The panel outlives a visit, so both survive a close.
var _current_section := "system"
var _history := NavHistory.new("system")
var _back_btn: Button = null
var _forward_btn: Button = null
## Set by `gui_input` when a rail row is activated from the keyboard, so Enter
## also enters the content while a mouse press leaves the keyboard on the rail.
var _rail_press_by_key := false
## The disk-usage row in the Terminal section; refreshed whenever the panel
## opens, because the panel outlives a single visit and scrollback keeps growing.
var _history_size_label: Label = null
## The scale row's "shown at N %" hint; see `_refresh_ui_scale_hint`.
var _ui_scale_hint: Label = null
## The UI colour rows (chrome and agent-state), kept so a palette switch can
## re-point their swatches: an untouched colour moves with the palette, and the
## picker must show the value the setting actually holds.
var _color_rows: Array[Dictionary] = []
## How the row reads the store size. Overridable so a test can pin a number:
## the real store grows while the suite runs (every pane has a writer thread).
var _history_stats_provider := Callable()
## The Performance section's rows (GUI-189), kept so `_sync_performance_rows`
## can make every label, hint and disabled state current when the section opens
## or a row writes: the preset derives from the values, and the pending renderer
## line depends on the file this process started with.
var _perf_preset_opt: OptionButton = null
var _perf_active_costs: Label = null
var _perf_renderer_opt: OptionButton = null
var _perf_renderer_running: Label = null
var _perf_renderer_pending: Label = null
var _perf_msaa_opt: OptionButton = null
var _perf_scale_opt: OptionButton = null
var _perf_upscale_opt: OptionButton = null
var _perf_glow_cb: CheckButton = null
var _perf_fog_cb: CheckButton = null
var _perf_fps_opt: OptionButton = null
var _perf_vsync_opt: OptionButton = null
var _perf_vsync_hint: Label = null
var _perf_lowproc_master: CheckButton = null
var _perf_sleep_spin: SpinBox = null
var _perf_sleep_hint: Label = null
var _perf_unfocused_opt: OptionButton = null
var _perf_show_fps_cb: CheckButton = null
var _perf_restart_btn: Button = null
## The scrollback cost hint under the Terminal history row (GUI-189).
var _history_memory_hint: Label = null
var _command_list: ItemList = null
var _command_empty: Label = null
## The Commands section's row buttons by role ("add", "edit", "delete", "up",
## "down"), so `_sync_command_buttons` enables them by what the selection is.
var _command_actions := {}
## The Motion section: the master switch, the Subtle/Full radios, one picker per
## transition kind, and the per-kind hosts the property rows are generated into.
var _motion_master: CheckButton = null
var _motion_level: Container = null
var _motion_bands: SettingBands = null
var _motion_pickers := {}
var _motion_params := {}
## The last non-off level, remembered for this panel visit: the master writes
## OFF when switched off and restores this value when switched back on. No new
## settings key is stored for it.
var _motion_last_level := UiMotion.SUBTLE
var _effects_master: CheckButton = null
## The reactive half's own switch: ambient intensity and reactive firing are
## independent, so each master sweeps only its own rows.
var _reactive_master: CheckButton = null
var _agent_aura_cb: CheckButton = null
var _effect_opt: Container = null
var _effect_intensity_opt: Container = null
## The two grids that spread three-across above the compact threshold and
## re-base to two at the floor: `_apply_band_compact` owns the switch.
var _effect_grid: GridContainer = null
var _scope_grid: GridContainer = null
var _effect_scope_opt: Container = null
var _effect_last_intensity := UiEffects.SUBTLE
var _scope_panes_hint: Label = null
var _backdrop_opt: Control = null
var _wiki_theme_opt: Control = null
var _reactive_rules_host: VBoxContainer = null
var _add_reactive_opt: OptionButton = null

func _init(workspace: Control):
	_workspace = workspace

func _ready():
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build_ui()

## The window can have changed size while the panel was hidden, so the clamp is
## recomputed on the way in as well as on a resize while it is open, and the
## rail/preview decide their narrow/visible forms from the fitted card.
func _before_open() -> void:
	_fit_settings_card()
	_apply_rail_mode()
	_apply_band_compact()
	_apply_preview_visibility()

## Give the card its one size, clamped to the window. Every section gets this
## size, so a section switch performs no layout and the header and rail stay
## put. Called on open and on a resize while open.
func _fit_settings_card() -> void:
	if _card == null:
		return
	fit_card(_card, CARD_SIZE)

## What the rail's narrow mode compares: the clamped target, not the card's
## last laid-out rect (a fit just called changes the target before the rect
## follows).
func _card_target_width() -> float:
	if _card != null and _card.custom_minimum_size.x > 0.0:
		return _card.custom_minimum_size.x
	return CARD_SIZE.x

## The rail is one measured text column or the 48 px icon column. The text
## width is the widest glyph+label plus the button's content margins, clamped
## 96-116; every row centers its group in the column (the sidebar's shape), so
## folding only hides the words. The content column takes the difference and
## the band packer reflows from its own resize signal.
func _apply_rail_mode() -> void:
	if _rail_scroll == null or _rail_mode_btn == null:
		return
	var icons := SettingsManager.cfg_settings_rail == SettingsManager.SETTINGS_RAIL_ICONS
	var target := RAIL_ICONS_WIDTH if icons else _rail_text_width()
	# The rail width ramps over the arrival language instead of snapping the
	# content column on one frame (GUI-194); the first layout snaps.
	if _rail_width_tween != null and _rail_width_tween.is_valid():
		_rail_width_tween.kill()
	_rail_width_tween = null
	var current := _rail_scroll.custom_minimum_size.x
	if UiMotion.enabled() and _rail_width_initialized and absf(current - target) > 0.5:
		var rd := UiMotion.duration_s(UiMotion.ARRIVAL_MS / 1000.0)
		_rail_width_tween = create_tween().set_parallel(true)
		_rail_width_tween.tween_property(_rail_scroll, "custom_minimum_size:x", target, rd)
		# The content column follows the moving rail width, not just the toggle.
		_rail_width_tween.tween_method(_reflow_bands, 0.0, 1.0, rd)
	else:
		_rail_scroll.custom_minimum_size.x = target
	_rail_width_initialized = true
	for id in SETTINGS_SECTIONS:
		var btn: Button = _rail_buttons.get(id)
		if btn == null:
			continue
		var text_label := UiWidgets.icon_text_label(btn)
		if text_label != null:
			text_label.visible = not icons
		btn.accessibility_name = str(SECTION_TITLES[id])
		btn.tooltip_text = str(SECTION_TITLES[id])
	var state_name := ("Settings rail: icons. Press to show labels." if icons
		else "Settings rail: text. Press to show icons.")
	_rail_mode_btn.accessibility_name = state_name
	_rail_mode_btn.tooltip_text = state_name
	Icons.set_glyph(_rail_mode_btn, Icons.EXPAND if icons else Icons.COLLAPSE)
	_sync_rail_glyphs()
	_apply_band_available()

## The measured text-mode width: the widest row's glyph + label + separation,
## plus the button's own left/right content margins, clamped.
func _rail_text_width() -> float:
	var widest := 0.0
	var margins := 0.0
	for id in SETTINGS_SECTIONS:
		var btn: Button = _rail_buttons.get(id)
		if btn == null:
			continue
		var text_label := UiWidgets.icon_text_label(btn)
		var glyph := UiWidgets.icon_text_glyph(btn)
		if text_label == null or glyph == null:
			continue
		widest = maxf(widest, UiWidgets.label_text_width(text_label)
			+ UiWidgets.label_text_width(glyph) + UiTokens.SPACE_MD)
		var box := btn.get_theme_stylebox("normal")
		if box != null:
			margins = maxf(margins,
				box.get_content_margin(SIDE_LEFT) + box.get_content_margin(SIDE_RIGHT))
	return clampf(widest + margins, RAIL_MIN_WIDTH, RAIL_MAX_WIDTH)

## Paint the selected rail row's glyph in the accent; the unselected glyph keeps
## the default label colour. Called after every render and mode change.
func _sync_rail_glyphs() -> void:
	for id in SETTINGS_SECTIONS:
		var btn: Button = _rail_buttons.get(id)
		if btn == null:
			continue
		var glyph := UiWidgets.icon_text_glyph(btn)
		if glyph == null:
			continue
		glyph.theme_type_variation = UiTheme.ACCENT_LABEL if btn.button_pressed else &""

## Re-apply the band width each frame of the rail ramp so the content column
## tracks the moving rail (GUI-194).
func _reflow_bands(_v: float) -> void:
	_apply_band_available()

## Capture only: freeze the rail width ramp at `progress` (0-1). Answers false
## when there is no live ramp to pin (a no-op toggle or Motion Off).
func pin_width_tween(progress: float) -> bool:
	if _rail_width_tween == null or not _rail_width_tween.is_valid():
		return false
	_rail_width_tween.pause()
	_rail_width_tween.custom_step(
		UiMotion.duration_s(UiMotion.ARRIVAL_MS / 1000.0) * clampf(progress, 0.0, 1.0))
	return true

func _toggle_rail_mode() -> void:
	var next := (SettingsManager.SETTINGS_RAIL_ICONS
		if SettingsManager.cfg_settings_rail == SettingsManager.SETTINGS_RAIL_TEXT
		else SettingsManager.SETTINGS_RAIL_TEXT)
	SettingsManager.set_settings_rail(next)
	_apply_rail_mode()
	_sync_settings_rail_row()

## The band packer pairs two short fields only while the half column is real.
## Below the compact threshold the panel asks every section for one wide field
## per band; the content's own resize signal makes the packer rebuild.
func _apply_band_compact() -> void:
	var compact := _card_target_width() < COMPACT_CARD_WIDTH
	for id in _sections:
		var content := _sections[id]["content"] as Control
		if content is SettingBands:
			(content as SettingBands).set_compact(compact)
			# Impact tags ride the row's natural width (a clipped tag reads a
			# ~0 minimum and collapses to a sliver), so below the threshold
			# they leave: the floor's job is the fields, the tooltip's job is
			# the vocabulary, and the row's minimum must fit the column.
			for row in (content as SettingBands).rows():
				if not row.has_meta(UiWidgets.BADGE_META):
					continue
				var tag: Variant = row.get_meta(UiWidgets.BADGE_META)
				if tag != null and is_instance_valid(tag):
					(tag as Label).visible = not compact
	# The three-across grids re-base at the floor: a three-column grid's
	# minimum is three options wide, and the 544 px card's Appearance column
	# cannot hold them (measured 2026-12-02: 425 against 395 for the effect
	# grid, 542 against 536 for the scope). Above the threshold the row
	# spreads as asked; below it the scope wraps two-across and the effect
	# list runs single-column (GUI-189).
	if _effect_grid != null:
		# One column at the floor (GUI-189): the grid's row also carries the
		# Play button, and with the rail sized by the widest section label
		# ("Performance", 108 px) the two-across minimum no longer fits the
		# 560 px card's column. Measured 2026-12-07: 350 against 348.
		_effect_grid.columns = 1 if compact else 3
	if _scope_grid != null:
		_scope_grid.columns = 2 if compact else 3

## The width a section's band area really has: the card less its margins and
## the rail, the preview when it is shown, and the section scroll's own margin
## and reserved bar. The content container's `size.x` can be inflated by a
## minimum-width band, so the packer must not measure against that.
func _apply_band_available() -> void:
	if _sections.is_empty():
		return
	var rail := RAIL_MIN_WIDTH
	if _rail_scroll != null and _rail_scroll.custom_minimum_size.x > 0.0:
		rail = _rail_scroll.custom_minimum_size.x
	var show_preview := _preview != null and _preview.visible
	var width := _card_target_width() - 2.0 * UiTokens.SPACE_XXL - rail
	width -= (PREVIEW_WIDTH + 2.0 * UiTokens.SPACE_LG) if show_preview \
		else UiTokens.SPACE_LG
	width -= 2.0 * UiTokens.SPACE_XXL + UiTokens.SCROLLBAR_THICKNESS
	for id in _sections:
		var content := _sections[id]["content"] as Control
		if content is SettingBands:
			(content as SettingBands).set_available_width(maxf(width, 1.0))

## The preview column is a design-width surface: show it on Appearance when the
## card is wide enough, hide and pause it otherwise. The buttons that drive it
## live in the sections, so they are disabled rather than left dead.
func _apply_preview_visibility() -> void:
	var show := PREVIEW_SECTIONS.has(_current_section) \
		and _card_target_width() >= PREVIEW_MIN_CARD_WIDTH
	if _preview != null:
		_preview.visible = show
		_preview.set_available(show)
		if not show:
			_preview.pause()
	for btn in _preview_actions:
		if not is_instance_valid(btn):
			continue
		btn.disabled = not show
		if not show:
			btn.tooltip_text = "Widen the window to preview"
		else:
			btn.tooltip_text = str(btn.get_meta("preview_tooltip", btn.tooltip_text))
	_preview_actions = _preview_actions.filter(func(b): return is_instance_valid(b))
	_apply_band_available()

func _register_preview_action(btn: Button) -> void:
	if btn == null or _preview_actions.has(btn):
		return
	btn.set_meta("preview_tooltip", btn.tooltip_text)
	_preview_actions.append(btn)
	var show := PREVIEW_SECTIONS.has(_current_section) \
		and _card_target_width() >= PREVIEW_MIN_CARD_WIDTH
	btn.disabled = not show
	if not show:
		btn.tooltip_text = "Widen the window to preview"

func _notification(what: int):
	if what == NOTIFICATION_VISIBILITY_CHANGED:
		if not visible:
			if _preview != null:
				_preview.pause()
			return
		_refresh_history_size()
		_refresh_ui_scale_hint()
		# The list outlives a visit: a command saved from the palette while the
		# panel was closed must be there on the next open.
		_refresh_command_list()
		# The Shortcuts section's chords are read from the registry, which a
		# workspace fills after this panel may already exist: re-read on every
		# show so the table cannot print a binding from before that happened.
		_refresh_shortcut_list()
		# The Motion pickers and generated property rows read the settings on
		# every show for the same reason: the panel outlives a visit.
		_sync_motion_rows()
		_sync_performance_rows()
		_sync_effect_rows()
		_sync_reactive_rows()
		_sync_backdrop_row()
		_sync_wiki_theme_row()
		_sync_sidebar_mode_row()
		_sync_settings_rail_row()
		_render_section(_current_section)
	elif what == NOTIFICATION_RESIZED:
		# The window (and with it the layout space) changed, so the scale it can
		# show may have moved while the panel is open - and the card that fitted
		# the old window may not fit this one.
		_refresh_ui_scale_hint()
		_fit_settings_card()
		_apply_rail_mode()
		_apply_band_compact()
		_apply_preview_visibility()

## Opening the card lands on the rail's current row, so Up/Down work
## immediately; the title row's Back/Forward/Close are one Tab away.
func _initial_focus() -> Control:
	var btn: Button = _rail_buttons.get(_current_section)
	if btn == null:
		btn = _rail_buttons.get("system")
	return btn

## A section id from its stable id or its display title, case-insensitive; ""
## for an unknown name (a deep link or a capture state that drifted).
func _section_id(name: String) -> String:
	var key := name.strip_edges().to_lower()
	if SETTINGS_SECTIONS.has(key):
		return key
	for id in SECTION_TITLES:
		if str(SECTION_TITLES[id]).to_lower() == key:
			return id
	return ""

## The display title of the section the rail is on (what the tests and the
## capture harness read; the ids stay machine-facing).
func current_section() -> String:
	return str(SECTION_TITLES.get(_current_section, ""))

func section_content(name: String) -> Control:
	var id := _section_id(name)
	if id == "":
		return null
	return _sections[id]["content"] as Control

## The section's own scroll, or null for the fill About section (its document
## viewer owns the scrollbar).
func section_scroll(name: String) -> ScrollContainer:
	var id := _section_id(name)
	if id == "":
		return null
	return _sections[id]["body"] as ScrollContainer

## The section's host column, for the layout floor test and the audit.
func section_host(name: String) -> Control:
	var id := _section_id(name)
	if id == "":
		return null
	return _sections[id]["host"] as Control

## Show a section by id or title. Pushes one history step only when the
## section changes; `focus_rail` is the palette-deep-link path (the keyboard
## lands on the rail row it selected), while a manual pick and Back/Forward
## leave the caller's focus alone.
func show_section(name: String, focus_rail := false) -> bool:
	var id := _section_id(name)
	if id == "":
		return false
	if id != _current_section:
		_history.push(id)
	_render_section(id)
	if focus_rail:
		var btn: Button = _rail_buttons.get(id)
		if btn != null:
			btn.grab_focus()
	return true

func _render_section(id: String) -> void:
	_current_section = id
	for key in _sections:
		(_sections[key]["host"] as Control).visible = key == id
	for key in _rail_buttons:
		var btn: Button = _rail_buttons[key]
		btn.button_pressed = key == id
	if _back_btn != null:
		_back_btn.disabled = not _history.can_back()
	if _forward_btn != null:
		_forward_btn.disabled = not _history.can_forward()
	_apply_rail_mode()
	_apply_preview_visibility()
	if id == "appearance" and _preview != null:
		_preview.refresh()
	if id == "performance":
		# The preset, the pending renderer line and the hints derive from store
		# and engine state that move while the card stays open (a deep link,
		# the capture harness, an external save): make them current on entry.
		_sync_performance_rows()
		if _preview != null:
			# The scratch graph (GUI-193) is what the quality rows change;
			# it reads the store live by itself, so showing it is enough.
			_preview.show_graph_sample()

func _go_back() -> void:
	if not _history.can_back():
		return
	_render_section(_history.back())

func _go_forward() -> void:
	if not _history.can_forward():
		return
	_render_section(_history.forward())

func _rail_index() -> int:
	return maxi(SETTINGS_SECTIONS.find(_current_section), 0)

func _rail_step(delta: int) -> void:
	var next := clampi(_rail_index() + delta, 0, SETTINGS_SECTIONS.size() - 1)
	if next == _rail_index():
		return
	var id := str(SETTINGS_SECTIONS[next])
	show_section(id)
	var btn: Button = _rail_buttons.get(id)
	if btn != null:
		btn.grab_focus()

func _on_rail_pressed(id: String) -> void:
	var by_key := _rail_press_by_key
	_rail_press_by_key = false
	show_section(id)
	if by_key:
		var content := section_content(id)
		var first := KeyboardFocus.first_reachable(content) if content != null else null
		if first != null:
			first.grab_focus()

func _on_rail_gui_input(event: InputEvent, _id: String) -> void:
	if not (event is InputEventKey) or not event.pressed or event.echo:
		return
	if event.is_action_pressed("ui_up"):
		_rail_step(-1)
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_down"):
		_rail_step(1)
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("ui_accept"):
		# Do not consume it: the Button's own accept handling emits `pressed`,
		# which runs `_on_rail_pressed` with this flag set.
		_rail_press_by_key = true

func _refresh_preview() -> void:
	if _preview == null:
		return
	if not visible:
		return
	if _current_section == "appearance":
		_preview.refresh()
	elif _current_section == "performance":
		# The graph sample reads the store itself; only the caption (and its
		# accessible name) is the panel's to keep current (GUI-193).
		_preview.refresh_graph_caption()
	else:
		return
	_apply_preview_visibility()

func _on_settings_changed() -> void:
	_refresh_preview()

func _build_ui():
	var cc = CenterContainer.new()
	add_child(cc)
	cc.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var bg = Panel.new()
	bg.name = "Card"
	# The design size: the rail, content and preview columns at their measured
	# widths. It is clamped to the window on every open and on a resize while
	# open (`fit_card`), never here - at construction the overlay's own rect may
	# not be laid out yet, and a transient size would pin a card far smaller than
	# the design for the rest of the panel's life.
	_card = bg
	_card.theme_type_variation = UiTheme.FLOATING_PANEL
	_card.custom_minimum_size = CARD_SIZE
	cc.add_child(bg)

	var mc = MarginContainer.new()
	UiTheme.margins(mc, UiTokens.SPACE_XXL)
	bg.add_child(mc)
	mc.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var v = VBoxContainer.new(); v.name = "VBox"
	v.add_theme_constant_override("separation", UiTokens.SPACE_MD)
	mc.add_child(v)

	_add_settings_header(v)
	v.add_child(HSeparator.new())

	var main = HBoxContainer.new()
	main.name = "MainRow"
	main.add_theme_constant_override("separation", UiTokens.SPACE_LG)
	main.size_flags_vertical = Control.SIZE_EXPAND_FILL
	v.add_child(main)

	var rail_sc := UiWidgets.scroll_area()
	rail_sc.name = "RailScroll"
	rail_sc.custom_minimum_size.x = RAIL_MIN_WIDTH
	main.add_child(rail_sc)
	_rail_scroll = rail_sc

	_rail = VBoxContainer.new()
	_rail.name = "RailList"
	_rail.add_theme_constant_override("separation", UiWidgets.RAIL_SEPARATION)
	_rail.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rail_sc.add_child(_rail)

	_rail_mode_btn = UiWidgets.icon_button(Icons.COLLAPSE,
		"Settings rail: text. Press to show icons.")
	_rail_mode_btn.name = "SettingsRailModeBtn"
	_rail_mode_btn.custom_minimum_size.y = 30
	_rail_mode_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rail_mode_btn.pressed.connect(_toggle_rail_mode)
	_rail.add_child(_rail_mode_btn)

	var group := ButtonGroup.new()
	group.allow_unpress = false
	for id in SETTINGS_SECTIONS:
		var title: String = SECTION_TITLES[id]
		var btn := UiWidgets.rail_button(title, group, SECTION_GLYPHS[id])
		btn.name = "%sSectionBtn" % title
		btn.pressed.connect(_on_rail_pressed.bind(id))
		btn.gui_input.connect(_on_rail_gui_input.bind(id))
		_rail.add_child(btn)
		_rail_buttons[id] = btn

	_content_host = Control.new()
	_content_host.name = "ContentHost"
	_content_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main.add_child(_content_host)

	_preview = SettingsPreview.new()
	_preview.name = "Preview"
	_preview.custom_minimum_size.x = PREVIEW_WIDTH
	_preview.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main.add_child(_preview)

	# Section 1: System. Every field owns its row: the window mode carries three
	# labels, and the two width pickers - the sidebar column and the Settings
	# pop-up's section menu - each name the column it sizes. The frame cap lives
	# on Performance now (GUI-189), beside the other dials that trade cost.
	var t_sys := _create_section("system") as SettingBands
	var win_mode_opt = _add_window_mode_control(t_sys)
	var sidebar_mode_opt = _add_sidebar_mode_control(t_sys)
	var settings_rail_opt = _add_settings_rail_mode_control(t_sys)
	var check_updates_cb = _add_check_updates_control(t_sys)
	_add_section_reset("system", func():
		SettingsManager.cfg_window_mode = 0
		SettingsManager.cfg_sidebar_mode = SettingsManager.SIDEBAR_EXPANDED
		SettingsManager.cfg_check_updates = true
		UiWidgets.set_radio_index(win_mode_opt, 0)
		UiWidgets.set_radio_index(sidebar_mode_opt, SettingsManager.SIDEBAR_EXPANDED)
		SettingsManager.set_settings_rail(SettingsManager.SETTINGS_RAIL_TEXT)
		UiWidgets.set_radio_index(settings_rail_opt, SettingsManager.SETTINGS_RAIL_TEXT)
		_apply_rail_mode()
		check_updates_cb.button_pressed = true
		SettingsManager.save_settings()
	)

	# Section 2: Performance (GUI-189). A preset plus individual rows,
	# game-menu grammar: restart-only rows labelled, unsupported rows disabled
	# with a reason, live rows applied at once, measured numbers in the hints.
	var t_perf := _create_section("performance") as SettingBands
	_add_performance_section(t_perf)

	# Section 3: Terminal
	var t_term := _create_section("terminal") as SettingBands
	var shape_opt = _add_cursor_control(t_term)
	var blink_cb = _add_blink_control(t_term)
	var blink_spin = _add_blink_speed_control(t_term)
	var cursor_px = _add_cursor_thickness_control(t_term)
	t_term.block(HSeparator.new())
	var dims = _add_dims_control(t_term)
	var scroll_spin = _add_scroll_control(t_term)
	var history_spin = _add_history_control(t_term)
	_add_history_size_row(t_term)
	t_term.block(HSeparator.new())
	var shell_le = _add_shell_control(t_term)
	var env_te = _add_env_control(t_term)
	_add_section_reset("terminal", func():
		SettingsManager.cfg_cursor_shape = 0
		SettingsManager.cfg_cursor_blink = true
		SettingsManager.cfg_cursor_blink_speed = 0.5
		SettingsManager.cfg_beam_width = 2
		SettingsManager.cfg_underline_height = 3
		SettingsManager.cfg_scroll_lines = 3
		SettingsManager.cfg_history_lines = 10000
		SettingsManager.cfg_default_rows = 24
		SettingsManager.cfg_default_cols = 80
		SettingsManager.cfg_shell_command = SettingsManager.default_shell_command()
		SettingsManager.cfg_shell_env = ""
		shape_opt.selected = 0
		blink_cb.button_pressed = true
		blink_spin.value = 0.5
		cursor_px[0].value = 2
		cursor_px[1].value = 3
		scroll_spin.value = 3
		history_spin.value = 10000
		dims[0].value = 24
		dims[1].value = 80
		shell_le.text = SettingsManager.default_shell_command()
		env_te.text = ""
		SettingsManager.save_settings()
	)

	# Section 4: Appearance
	var t_app := _create_section("appearance") as SettingBands
	_add_atmosphere_presets(t_app)
	_add_wiki_theme_control(t_app)
	var appearance_opt = _add_appearance_control(t_app)
	var font_btn = _add_font_picker(t_app)
	var fs_spin = _add_font_control(t_app)
	var pad_spin = _add_terminal_padding_control(t_app)
	var scale_opt = _add_ui_scale_control(t_app)
	t_app.block(HSeparator.new())
	var scheme_dark = _add_scheme_row(t_app, "Dark scheme:",
		SettingsManager.cfg_scheme_dark, "(built-in palette)", func(path: String):
			SettingsManager.cfg_scheme_dark = path
			SettingsManager.save_settings())
	var scheme_light = _add_scheme_row(t_app, "Light scheme:",
		SettingsManager.cfg_scheme_light, "(same as dark)", func(path: String):
			SettingsManager.cfg_scheme_light = path
			SettingsManager.save_settings())
	scheme_light.tooltip_text = "Used when the appearance resolves to light; empty follows the dark scheme."
	_add_backdrop_control(t_app)
	# The window's own translucency sits with the chrome it changes, beside the
	# backdrop rather than in the System tab.
	var opacity_opt = _add_window_opacity_control(t_app)
	t_app.block(HSeparator.new())
	# The pane titlebar on/off sits with the chrome it controls — next to the
	# "Title bar" colour and the border — instead of hiding in the System section,
	# where nobody looking for a titlebar setting would find it. It is a global
	# setting, so it is not in the per-pane settings popup.
	var show_tb_cb = _add_show_titlebar_control(t_app)
	var color_btns = _add_color_section(t_app)
	t_app.block(HSeparator.new())
	var motion_reset = _add_motion_section(t_app)
	var effects_reset = _add_effects_section(t_app)
	_add_section_reset("appearance", func():
		SettingsManager.cfg_font_path = "res://fonts/DejaVuSansMono.ttf"
		SettingsManager.cfg_font_size = 14
		SettingsManager.cfg_terminal_padding = PaneTypes.TERMINAL_PADDING_DEFAULT
		SettingsManager.cfg_ui_scale = 100
		SettingsManager.cfg_scheme_dark = ""
		SettingsManager.cfg_scheme_light = ""
		SettingsManager.cfg_show_titlebar = true
		SettingsManager.cfg_appearance_mode = SettingsManager.APPEARANCE_DARK
		# Resolve first: the rows below reset to the palette's own values, and
		# the mode just went back to dark.
		SettingsManager.apply_appearance()
		for key in SettingsManager.CHROME_COLOR_TOKENS:
			SettingsManager.set("cfg_" + key,
				UiPalette.active().color(SettingsManager.CHROME_COLOR_TOKENS[key]))
		font_btn.text = "DejaVuSansMono.ttf"
		scheme_dark.select_path("")
		scheme_light.select_path("")
		fs_spin.value = 14
		pad_spin.value = PaneTypes.TERMINAL_PADDING_DEFAULT
		scale_opt.selected = 0
		UiWidgets.set_radio_index(appearance_opt, SettingsManager.APPEARANCE_DARK)
		show_tb_cb.button_pressed = true
		_reset_colors(color_btns)
		motion_reset.call()
		SettingsManager.cfg_backdrop = SettingsManager.BACKDROP_FLAT
		_sync_backdrop_row()
		SettingsManager.cfg_window_opacity = SettingsManager.OPACITY_DEFAULT
		opacity_opt.selected = SettingsManager.OPACITY_PRESETS.find(
			SettingsManager.OPACITY_DEFAULT)
		SettingsManager.cfg_wiki_graph_theme = "default"
		_sync_wiki_theme_row()
		SettingsManager.cfg_effect = UiEffects.DEFAULT_AMBIENT
		SettingsManager.cfg_effect_intensity = UiEffects.OFF
		SettingsManager.cfg_effect_scope = UiEffects.SCOPE_PANES
		SettingsManager.cfg_reactive_effects = {}
		effects_reset.call()
		SettingsManager.save_settings()
	)

	# Section 5: Shortcuts — directly below Appearance, where the release's
	# keyboard vocabulary sits with the other chrome preferences.
	var t_keys = _create_section("shortcuts")
	_add_shortcut_section(t_keys)

	# Section 6: Reasoning
	var t_reas := _create_section("reasoning") as SettingBands
	var reason_spins = _add_reasoning_control(t_reas)
	_add_section_reset("reasoning", func():
		SettingsManager.cfg_reasoning_max_turns = 16
		SettingsManager.cfg_reasoning_max_turn_bytes = 65536
		reason_spins[0].value = 16
		reason_spins[1].value = 65536
		SettingsManager.save_settings()
	)

	# Section 7: Concepts
	var t_con = _create_section("concepts")
	_add_concept_section(t_con)

	# Section 8: Commands — before About, so the shipped sections keep their order
	var t_cmd = _create_section("commands")
	_add_command_section(t_cmd)

	# Section 9: About — the bundled README and the documents it links. A fill
	# section: the Markdown body owns its scrollbar inside the one card size.
	var t_about = _create_section("about", true)
	_add_about_section(t_about)

	v.add_child(HSeparator.new())

	_debounce_timer = Timer.new()
	_debounce_timer.name = "DebounceTimer"
	_debounce_timer.one_shot = true
	_debounce_timer.wait_time = 0.15
	_debounce_timer.timeout.connect(func():
		SettingsManager.cfg_cursor_shape = shape_opt.selected
		SettingsManager.cfg_cursor_blink = blink_cb.button_pressed
		SettingsManager.cfg_font_size = int(fs_spin.value)
		SettingsManager.cfg_terminal_padding = int(pad_spin.value)
		SettingsManager.cfg_cursor_blink_speed = blink_spin.value
		SettingsManager.cfg_scroll_lines = int(scroll_spin.value)
		SettingsManager.cfg_history_lines = int(history_spin.value)
		SettingsManager.cfg_default_rows = int(dims[0].value)
		SettingsManager.cfg_default_cols = int(dims[1].value)
		SettingsManager.cfg_beam_width = int(cursor_px[0].value)
		SettingsManager.cfg_underline_height = int(cursor_px[1].value)
		SettingsManager.cfg_show_titlebar = show_tb_cb.button_pressed
		SettingsManager.cfg_window_mode = UiWidgets.radio_index(win_mode_opt)
		SettingsManager.cfg_reasoning_max_turns = int(reason_spins[0].value)
		SettingsManager.cfg_reasoning_max_turn_bytes = int(reason_spins[1].value)
		SettingsManager.cfg_check_updates = check_updates_cb.button_pressed
		SettingsManager.save_settings()
	)
	bg.add_child(_debounce_timer)

	blink_cb.toggled.connect(func(_pressed): _debounce_timer.start())
	blink_spin.value_changed.connect(func(_v): _debounce_timer.start())
	fs_spin.value_changed.connect(func(_v): _debounce_timer.start())
	pad_spin.value_changed.connect(func(_v): _debounce_timer.start())
	scroll_spin.value_changed.connect(func(_v): _debounce_timer.start())
	history_spin.value_changed.connect(func(_v): _debounce_timer.start())
	reason_spins[0].value_changed.connect(func(_v): _debounce_timer.start())
	reason_spins[1].value_changed.connect(func(_v): _debounce_timer.start())
	show_tb_cb.toggled.connect(func(_pressed): _debounce_timer.start())
	check_updates_cb.toggled.connect(func(_pressed): _debounce_timer.start())
	SettingsManager.appearance_changed.connect(func(_dark: bool):
		_sync_color_rows()
		_refresh_preview())
	SettingsManager.settings_changed.connect(_on_settings_changed)
	# Build the rail's pressed state and the first section once every section
	# exists; the initial selection is System and emits nothing.
	_render_section("system")

## One section shell: a host named the display title, the sticky header (title
## and reset slot), then either a scroll body with 16 px inner padding or the
## About fill body whose document viewer owns the scrollbar. The returned VBox
## is the content column the existing `_add_*` builders fill.
func _create_section(id: String, fill := false) -> VBoxContainer:
	var title: String = SECTION_TITLES[id]
	var host := VBoxContainer.new()
	host.name = title
	host.add_theme_constant_override("separation", UiTokens.SPACE_SM)
	host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_content_host.add_child(host)
	host.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var header := HBoxContainer.new()
	header.name = "%sHeader" % title
	var lbl := Label.new()
	lbl.text = title
	lbl.add_theme_font_size_override("font_size", UiTokens.FS_HEADING)
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# The title yields before the reset button (the sidebar row's grammar):
	# at the 560 px floor a long section name must not widen the section's
	# minimum past the host (GUI-189's "Performance" is the widest name the
	# panel carries, and the sticky header is what pinned it).
	lbl.clip_text = true
	lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	header.add_child(lbl)
	var reset_host := HBoxContainer.new()
	reset_host.name = "%sResetHost" % title
	header.add_child(reset_host)
	host.add_child(header)

	var body: Control
	var content: VBoxContainer
	if fill:
		var m := MarginContainer.new()
		m.name = "%sBody" % title
		UiTheme.margins(m, UiTokens.SPACE_XXL)
		m.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		m.size_flags_vertical = Control.SIZE_EXPAND_FILL
		host.add_child(m)
		content = VBoxContainer.new()
		content.name = "%sContent" % title
		content.add_theme_constant_override("separation", UiTokens.SPACE_LG)
		content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		content.size_flags_vertical = Control.SIZE_EXPAND_FILL
		m.add_child(content)
		body = m
	else:
		var sc := UiWidgets.scroll_area()
		sc.name = "%sScroll" % title
		sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		host.add_child(sc)
		var m := MarginContainer.new()
		UiTheme.margins(m, UiTokens.SPACE_XXL)
		m.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sc.add_child(m)
		content = SettingBands.new()
		content.name = "%sContent" % title
		m.add_child(content)
		body = sc

	_sections[id] = {
		"host": host, "header": header, "reset_host": reset_host,
		"body": body, "content": content, "fill": fill,
	}
	host.visible = false
	return content

## Put a section's per-section Reset in its sticky header. The button is not in
## the scroll, so it stays reachable while the form is scrolled; sections with
## no reset (Commands, Shortcuts, About) simply have none.
func _add_section_reset(id: String, reset_func: Callable) -> void:
	var sec: Dictionary = _sections.get(id, {})
	if sec.is_empty():
		return
	var title: String = SECTION_TITLES[id]
	var btn := UiWidgets.button("Reset to defaults")
	btn.name = "%sResetBtn" % title
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.alignment = HORIZONTAL_ALIGNMENT_CENTER
	btn.tooltip_text = "Reset the %s section to its defaults" % title
	btn.pressed.connect(reset_func)
	(sec["reset_host"] as HBoxContainer).add_child(btn)

func _add_settings_header(v: VBoxContainer):
	var h = HBoxContainer.new()
	var t = Label.new(); t.text = "Settings"; t.add_theme_font_size_override("font_size", UiTokens.FS_TITLE)
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL; h.add_child(t)
	_back_btn = UiWidgets.icon_button(Icons.COLLAPSE, "Back to the previous settings section")
	_back_btn.name = "SettingsBackBtn"
	_back_btn.tooltip_text = "Back to the previous settings section"
	_back_btn.disabled = true
	_back_btn.pressed.connect(_go_back)
	h.add_child(_back_btn)
	_forward_btn = UiWidgets.icon_button(Icons.EXPAND, "Forward to the next settings section")
	_forward_btn.name = "SettingsForwardBtn"
	_forward_btn.tooltip_text = "Forward to the next settings section"
	_forward_btn.disabled = true
	_forward_btn.pressed.connect(_go_forward)
	h.add_child(_forward_btn)
	var x := UiWidgets.icon_button(Icons.CLOSE, "Close settings")
	x.pressed.connect(close); h.add_child(x)
	v.add_child(h)

func _lbl(t: String) -> Label:
	var l = Label.new(); l.text = t; return l

## The cursor shape: three options shown as buttons read oddly in the band, so
## this one is a dropdown again — the visible value names the shape it picks.
func _add_cursor_control(v: SettingBands) -> OptionButton:
	var opt := UiWidgets.option(["Block (█)", "Underline (_)", "Beam (|)"],
		SettingsManager.cfg_cursor_shape)
	opt.name = "ShapeOpt"
	opt.accessibility_name = "Cursor shape"
	opt.item_selected.connect(_on_row_pick)
	v.field("Cursor:", opt)
	return opt

func _add_blink_control(v: SettingBands) -> CheckButton:
	var cb := UiWidgets.toggle("Cursor blink", SettingsManager.cfg_cursor_blink)
	cb.name = "BlinkCb"
	v.block(cb)
	return cb

func _add_blink_speed_control(v: SettingBands) -> SpinBox:
	var spin := UiWidgets.number_field(SettingsManager.cfg_cursor_blink_speed,
		0.1, 2.0, 0.1)
	spin.name = "BlinkSpeedSpin"
	v.field("Blink speed:", spin)
	return spin

func _add_font_control(v: SettingBands) -> SpinBox:
	var spin := UiWidgets.number_field(float(SettingsManager.cfg_font_size), 8.0, 32.0)
	spin.name = "FontSpin"
	v.field("Font size:", spin)
	return spin

## The UI scale, in the percentage steps `UI_SCALE_PRESETS` offers. Written and
## saved on selection rather than through `_debounce_timer`: the point of the
## control is to see the change, and `settings_changed` applies it.
func _add_ui_scale_control(v: SettingBands) -> OptionButton:
	var presets: Array = SettingsManager.UI_SCALE_PRESETS.duplicate()
	var labels: Array = []
	for p in presets:
		labels.append("%d%%" % p)
	var scale_idx: int = presets.find(SettingsManager.cfg_ui_scale)
	if scale_idx < 0:
		# The same trap the FPS picker documents: `find()` returns -1 for a
		# stored value that is not a step, and `selected = -1` leaves the
		# dropdown blank with no way to see the current value.
		presets.append(SettingsManager.cfg_ui_scale)
		labels.append("%d%% (custom)" % SettingsManager.cfg_ui_scale)
		scale_idx = presets.size() - 1
	var scale_opt := UiWidgets.option(labels, scale_idx)
	scale_opt.name = "UiScaleOpt"
	scale_opt.item_selected.connect(func(idx: int):
		SettingsManager.cfg_ui_scale = presets[idx]
		SettingsManager.save_settings()
		_refresh_ui_scale_hint()
	)
	# The picker and its hint share one row's control slot, so the scale column
	# stays aligned with the rows above and below.
	var field := HBoxContainer.new()
	field.add_theme_constant_override("separation", UiTokens.SPACE_MD)
	field.add_child(scale_opt)
	# What the window actually shows, in the same row and on one line, so the
	# card's design size (540 x 560) does not move. Empty unless the clamp bites.
	_ui_scale_hint = Label.new()
	_ui_scale_hint.name = "UiScaleHint"
	_ui_scale_hint.theme_type_variation = UiTheme.MUTED_LABEL
	_ui_scale_hint.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_ui_scale_hint.mouse_filter = Control.MOUSE_FILTER_STOP  # a tooltip needs a hover target
	field.add_child(_ui_scale_hint)
	v.field("UI scale:", field)
	_refresh_ui_scale_hint()
	return scale_opt

## The scale row's second half: the scale the window shows, when the cap in
## `SettingsManager.applied_ui_scale_percent()` is below the picker's value.
func _refresh_ui_scale_hint() -> void:
	if _ui_scale_hint == null:
		return
	var requested := SettingsManager.cfg_ui_scale
	var applied := SettingsManager.applied_ui_scale_percent()
	_ui_scale_hint.text = ui_scale_hint(requested, applied)
	_ui_scale_hint.tooltip_text = ui_scale_hint_tooltip(requested, applied)

## The hint's text, pure so the wording is pinned without a window: empty when
## the window shows the request, otherwise the scale it does show.
static func ui_scale_hint(requested: int, applied: int) -> String:
	if requested == applied:
		return ""
	return "shown at %d %%" % applied

## The hint's tooltip, same shape and the same condition.
static func ui_scale_hint_tooltip(requested: int, applied: int) -> String:
	if requested == applied:
		return ""
	return (
		"This window shows the interface at %d %% instead of %d %%: at the larger "
		+ "scale the layout would be smaller than %d x %d px, the smallest the "
		+ "interface is laid out for. Make the window bigger to use the full scale."
	) % [applied, requested, int(UiTokens.MIN_LAYOUT.x), int(UiTokens.MIN_LAYOUT.y)]

## Why the opacity picker cannot act in this session. Pure, like the scale
## hint, so the wording is pinned without a window.
static func opacity_hint(driver: String) -> String:
	return "unavailable on the %s display server" % driver

static func opacity_hint_tooltip(driver: String) -> String:
	return ("This session's display server (%s) cannot make the window "
		+ "per-pixel transparent, so the window is drawn opaque. The Wayland "
		+ "driver can: start gPTY with --display-driver wayland.") % driver

func _add_reasoning_control(v: SettingBands) -> Array:
	var turns := UiWidgets.number_field(float(SettingsManager.cfg_reasoning_max_turns),
		1.0, 64.0)
	turns.name = "ReasonTurnsSpin"
	v.field("Max turns:", turns)

	var bytes := UiWidgets.number_field(float(SettingsManager.cfg_reasoning_max_turn_bytes),
		4096.0, 1048576.0, 4096.0)
	bytes.name = "ReasonBytesSpin"
	v.field("Max turn bytes:", bytes)
	return [turns, bytes]

func _add_scroll_control(v: SettingBands) -> SpinBox:
	var spin := UiWidgets.number_field(float(SettingsManager.cfg_scroll_lines), 1.0, 10.0)
	spin.name = "ScrollSpin"
	v.field("Scroll lines:", spin)
	return spin

func _add_history_control(v: SettingBands) -> SpinBox:
	var spin := UiWidgets.number_field(float(SettingsManager.cfg_history_lines),
		100.0, 100000.0, 100.0)
	spin.name = "HistorySpin"
	v.field("History lines:", spin)
	# The cost sentence (GUI-189): rows are memory and disk, and the renderer's
	# share is the Performance tab's. Refreshed with the disk-usage row.
	_history_memory_hint = Label.new()
	_history_memory_hint.name = "HistoryMemoryHint"
	_history_memory_hint.theme_type_variation = UiTheme.MUTED_LABEL
	_history_memory_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_history_memory_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.block(_history_memory_hint)
	_refresh_history_size()
	return spin

## What scrollback costs on disk.
##
## The store is bounded by rows *and* bytes, so the number cannot be derived
## from `History lines` — it depends on how long the lines actually were. Shown
## as a hint (refresh on open), not as a live gauge.
func _add_history_size_row(v: SettingBands) -> void:
	var size = Label.new()
	size.name = "HistorySizeLabel"
	# Its tooltip is the store's path; a Label defaults to MOUSE_FILTER_IGNORE,
	# which the tooltip lookup skips, so the path could never be read.
	size.mouse_filter = Control.MOUSE_FILTER_STOP
	v.field("On disk:", size)
	_history_size_label = size
	_refresh_history_size()

func _refresh_history_size() -> void:
	if _history_memory_hint != null and is_instance_valid(_history_memory_hint):
		_history_memory_hint.text = "Each pane keeps up to %d scrollback rows in " % \
			SettingsManager.cfg_history_lines + \
			"memory and on disk; halving this halves that cost. The renderer's " + \
			"share is on the Performance tab."
	if _history_size_label == null or not is_instance_valid(_history_size_label):
		return
	var raw := (
		str(_history_stats_provider.call())
		if _history_stats_provider.is_valid()
		else str(GptyTerminal.history_store_stats())
	)
	var stats = JSON.parse_string(raw)
	if not (stats is Dictionary):
		_history_size_label.text = "unavailable"
		return
	_history_size_label.text = format_bytes(int(stats.get("bytes", -1)))
	_history_size_label.tooltip_text = str(stats.get("path", ""))


## Human-readable byte count. Static and pure so the formatting is testable
## without a panel or a store.
static func format_bytes(bytes: int) -> String:
	if bytes < 0:
		return "unavailable"
	var units := ["B", "KiB", "MiB", "GiB", "TiB"]
	var value := float(bytes)
	var unit := 0
	while value >= 1024.0 and unit < units.size() - 1:
		value /= 1024.0
		unit += 1
	if unit == 0:
		return "%d B" % bytes
	return "%.1f %s" % [value, units[unit]]

func _add_dims_control(v: SettingBands) -> Array:
	var rspin := UiWidgets.number_field(float(SettingsManager.cfg_default_rows), 10.0, 100.0)
	var cspin := UiWidgets.number_field(float(SettingsManager.cfg_default_cols), 40.0, 200.0)
	var field := HBoxContainer.new()
	field.add_theme_constant_override("separation", UiTokens.SPACE_SM)
	field.add_child(rspin)
	field.add_child(_lbl("×"))
	field.add_child(cspin)
	v.field("Default size:", field)
	return [rspin, cspin]

## The three one-click atmosphere presets: the release's whole visual layer in
## one press. They are actions, not a radio group - there is no active-preset
## state and no Custom entry; the controls below show exactly what was written.
func _add_atmosphere_presets(v: SettingBands) -> void:
	var row := HFlowContainer.new()
	row.name = "AtmosphereRow"
	row.add_theme_constant_override("h_separation", UiTokens.SPACE_MD)
	row.add_theme_constant_override("v_separation", UiTokens.SPACE_MD)
	for preset in ATMOSPHERE_PRESETS:
		var btn := UiWidgets.button(str(preset["label"]))
		btn.name = "Atmosphere%sBtn" % str(preset["id"]).capitalize()
		btn.tooltip_text = str(preset["tooltip"])
		btn.pressed.connect(_apply_atmosphere.bind(preset))
		row.add_child(btn)
	var field := v.field("Atmosphere:", row, true)
	field.name = "AtmosphereField"
	# The row's name never said what a preset is; this says it once, in the
	# hint's own voice, so the three buttons need no per-button prose.
	var hint := Label.new()
	hint.name = "AtmosphereHint"
	hint.text = ("One press sets the window's whole look: backdrop, terminal effect, " +
		"motion and graph theme move together. The controls below stay yours to fine-tune.")
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.theme_type_variation = UiTheme.MUTED_LABEL
	v.block(hint)

## Write a preset's five settings in one save, then point every visible control
## at the new store. The preview replays the effect so the press is visible even
## before the next pane changes.
func _apply_atmosphere(preset: Dictionary) -> void:
	SettingsManager.cfg_backdrop = int(preset["backdrop"])
	SettingsManager.cfg_effect = str(preset["effect"])
	SettingsManager.cfg_effect_intensity = int(preset["intensity"])
	SettingsManager.cfg_motion = int(preset["motion"])
	SettingsManager.cfg_wiki_graph_theme = str(preset["graph_theme"])
	SettingsManager.save_settings()
	_sync_backdrop_row()
	_sync_effect_rows()
	_sync_motion_rows()
	_sync_wiki_theme_row()
	_preview.play_effect()

## The app default for a wiki pane's link map, beside the other whole-window
## looks. A pane's own picker still wins; Planetary is reachable here and in
## the pane settings since the preset row dropped it.
func _add_wiki_theme_control(v: SettingBands) -> void:
	var labels := PackedStringArray()
	for id in GraphTheme.IDS:
		labels.append(str(GraphTheme.LABELS[id]))
	var group := UiWidgets.radio_group(labels,
		maxi(GraphTheme.IDS.find(GraphTheme.normalize(SettingsManager.cfg_wiki_graph_theme)), 0),
		_on_wiki_theme_selected)
	group.name = "WikiGraphThemeOpt"
	group.accessibility_name = "Link map theme"
	group.tooltip_text = "The default theme for new wiki link maps; a pane's own choice wins"
	v.field("Link map theme:", group)
	_wiki_theme_opt = group

func _on_wiki_theme_selected(idx: int) -> void:
	if idx < 0 or idx >= GraphTheme.IDS.size():
		return
	SettingsManager.cfg_wiki_graph_theme = GraphTheme.IDS[idx]
	SettingsManager.save_settings()

## Read the stored app theme into the radio; a hand-edited file cannot leave the
## picker on a value the table does not know.
func _sync_wiki_theme_row() -> void:
	if _wiki_theme_opt == null:
		return
	SettingsManager.cfg_wiki_graph_theme = GraphTheme.normalize(
		str(SettingsManager.cfg_wiki_graph_theme))
	UiWidgets.set_radio_index(_wiki_theme_opt,
		maxi(GraphTheme.IDS.find(SettingsManager.cfg_wiki_graph_theme), 0))

## The chrome's colour mode. Its own row at the top of the tab: it decides the
## palette every other control on this page renders in. Three modes, so they are
## radios rather than a dropdown (GUI-140).
func _add_appearance_control(v: SettingBands) -> Control:
	var group := UiWidgets.radio_group(PackedStringArray(SettingsManager.APPEARANCE_LABELS),
		SettingsManager.cfg_appearance_mode, _on_appearance_mode_selected)
	group.name = "AppearanceOpt"
	group.tooltip_text = "Dark, light, or whatever the desktop is using"
	v.field("Appearance:", group)
	return group

## Immediate, not debounced: a mode is one decision, not a slider.
func _on_appearance_mode_selected(idx: int) -> void:
	SettingsManager.cfg_appearance_mode = idx
	SettingsManager.save_settings()

## The Motion section: the master switch, the Subtle/Full radios, one picker per
## transition, and the property rows of whichever animation each picker selected.
## The master owns the disabled sweep of everything below it; the rows come from
## `PaneTransitions`' schema, so adding an animation needs no code here.
## Returns the tab reset's motion half (the caller saves the file).
func _add_motion_section(v: SettingBands) -> Callable:
	var title := Label.new()
	title.name = "MotionTitle"
	title.text = "Motion"
	title.add_theme_font_size_override("font_size", UiTokens.FS_HEADING)
	v.block(title)
	var hint := Label.new()
	hint.text = UiMotion.HINT
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.theme_type_variation = UiTheme.MUTED_LABEL
	v.block(hint)

	var master := UiWidgets.master_toggle([], UiMotion.enabled())
	master.name = "MotionMaster"
	master.text = "Enabled"
	master.accessibility_name = "Motion"
	master.tooltip_text = "Off draws every pane change in one frame; on restores the last level"
	master.toggled.connect(_on_motion_master_toggled)
	v.block(master)
	_motion_master = master

	var kids: Array = []
	var level := UiWidgets.radio_group(PackedStringArray(["Subtle", "Full"]),
		maxi(UiMotion.level() - 1, 0), _on_motion_level_selected)
	level.name = "MotionLevelOpt"
	level.accessibility_name = "Motion level"
	kids.append(v.field("Level:", level))
	_motion_level = level

	for kind in PaneTransitions.KINDS:
		var k := str(kind)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", UiTokens.SPACE_MD)
		var kind_opt := UiWidgets.option()
		kind_opt.name = "%sAnimOpt" % k.capitalize()
		row.add_child(kind_opt)
		var play := UiWidgets.button("Play")
		play.name = "%sPlayBtn" % k.capitalize()
		play.tooltip_text = "Play %s on the preview" % k
		play.pressed.connect(func(): _preview.play_motion(k))
		row.add_child(play)
		_register_preview_action(play)
		kids.append(v.field(k.capitalize() + ":", row))
		var host := VBoxContainer.new()
		host.name = "%sParams" % k.capitalize()
		v.block(host)
		kids.append(host)
		_motion_pickers[k] = kind_opt
		_motion_params[k] = host
		kind_opt.item_selected.connect(func(idx: int):
			_on_motion_animation_selected(k, kind_opt, idx))

	master.set_meta(UiWidgets.MASTER_CHILDREN, kids)
	UiWidgets.reapply_master(master)
	_motion_bands = v
	_motion_last_level = maxi(UiMotion.level(), UiMotion.SUBTLE)
	_sync_motion_rows()
	return func():
		SettingsManager.cfg_motion = UiMotion.SUBTLE
		SettingsManager.cfg_pane_animation = PaneTransitions.sanitize_choices({})
		SettingsManager.cfg_pane_animation_params = {}
		_motion_last_level = UiMotion.SUBTLE
		_sync_motion_rows()

func _on_motion_master_toggled(on: bool) -> void:
	if on:
		SettingsManager.cfg_motion = _motion_last_level
	else:
		if UiMotion.level() != UiMotion.OFF:
			_motion_last_level = UiMotion.level()
		SettingsManager.cfg_motion = UiMotion.OFF
	SettingsManager.save_settings()
	_sync_motion_rows()
	_preview.play_motion("create")

func _on_motion_level_selected(idx: int) -> void:
	_motion_last_level = idx + 1
	SettingsManager.cfg_motion = _motion_last_level
	SettingsManager.save_settings()
	_sync_motion_rows()
	_preview.play_motion("create")

## The terminal's ground: the scheme background exactly, or the two-stop
## gradient. Immediate like the effects pickers - the user judges it by
## looking - so a selection saves and the broadcast repaints every pane.
func _add_backdrop_control(v: SettingBands) -> void:
	var group := UiWidgets.radio_group(PackedStringArray(SettingsManager.BACKDROP_LABELS),
		clampi(SettingsManager.cfg_backdrop,
			SettingsManager.BACKDROP_FLAT, SettingsManager.BACKDROP_GRADIENT),
		func(idx: int):
			SettingsManager.cfg_backdrop = idx
			SettingsManager.save_settings())
	group.name = "BackdropOpt"
	group.tooltip_text = "Flat paints the scheme's background; Gradient shifts the top stop 6 % and falls back to the exact background at the bottom"
	v.field("Terminal backdrop:", group)
	var hint := Label.new()
	hint.text = SettingsManager.BACKDROP_HINT
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.theme_type_variation = UiTheme.MUTED_LABEL
	v.block(hint)
	_backdrop_opt = group

## Read the stored value into the picker. Called on build, on a reset and on
## every show: the panel outlives a visit.
func _sync_backdrop_row() -> void:
	if _backdrop_opt == null:
		return
	SettingsManager.cfg_backdrop = clampi(SettingsManager.cfg_backdrop,
		SettingsManager.BACKDROP_FLAT, SettingsManager.BACKDROP_GRADIENT)
	UiWidgets.set_radio_index(_backdrop_opt, SettingsManager.cfg_backdrop)

## The ambient half of `Settings -> Appearance -> Effects`: the closed
## `UiEffects` table and its intensity. Both pickers are immediate settings -
## the user judges them by looking at the window - so a selection saves and
## applies to every terminal in every workspace through the normal broadcast.
## The reactive mapping rows live below the separator under their own master:
## turning ambient off must not hide the user's cue rules.
func _add_effects_section(v: SettingBands) -> Callable:
	var title := Label.new()
	title.name = "EffectsTitle"
	title.text = "Effects"
	title.add_theme_font_size_override("font_size", UiTokens.FS_HEADING)
	v.block(title)
	var hint := Label.new()
	hint.text = UiEffects.HINT
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.theme_type_variation = UiTheme.MUTED_LABEL
	v.block(hint)

	var master := UiWidgets.master_toggle([], UiEffects.level() != UiEffects.OFF)
	master.name = "EffectMaster"
	master.text = "Enabled"
	master.accessibility_name = "Terminal effects"
	master.tooltip_text = "Off draws no ambient effect; on restores the last intensity"
	master.toggled.connect(_on_effects_master_toggled)
	v.block(master)
	_effects_master = master

	var kids: Array = []
	var effect_labels := PackedStringArray()
	for id in UiEffects.AMBIENT_IDS:
		effect_labels.append(UiEffects.ambient_label(id))
	var ambient := UiEffects.sanitize_ambient(str(SettingsManager.cfg_effect))
	var effect_opt := UiWidgets.radio_group(effect_labels,
		maxi(UiEffects.AMBIENT_IDS.find(ambient), 0), _on_effect_selected, 3)
	effect_opt.name = "EffectOpt"
	_effect_grid = effect_opt as GridContainer
	effect_opt.tooltip_text = "The GPU effect behind terminal text; the intensity below draws none while it is Off"
	effect_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var effect_row := HBoxContainer.new()
	effect_row.add_theme_constant_override("separation", UiTokens.SPACE_MD)
	effect_row.add_child(effect_opt)
	var effect_play := UiWidgets.button("Play")
	effect_play.name = "EffectPlayBtn"
	effect_play.tooltip_text = "Replay the selected effect on the preview"
	effect_play.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	effect_play.pressed.connect(func(): _preview.play_effect())
	effect_row.add_child(effect_play)
	_register_preview_action(effect_play)
	kids.append(v.field("Terminal effect:", effect_row))
	_effect_opt = effect_opt

	var intensity_opt := UiWidgets.radio_group(PackedStringArray(["Subtle", "Full"]),
		maxi(UiEffects.level() - 1, 0), _on_effect_intensity_selected)
	intensity_opt.name = "EffectIntensityOpt"
	intensity_opt.tooltip_text = "Off is the master switch above; Subtle halves the shader's declared amplitude"
	kids.append(v.field("Intensity:", intensity_opt))
	_effect_intensity_opt = intensity_opt

	# The scope decides which ground carries the effect. It is a closed
	# vocabulary and the pane broadcast is gated by it (`pane_ambient_id`),
	# so the panes-only/excluded sentence here is the one a user needs.
	# Three labels at three columns; `_apply_band_compact` re-bases both grids
	# to two-across below the compact threshold, where three options' sum does
	# not fit the Appearance column at the 544 px card (test_small_window's
	# walk is that gate).
	var scope_opt := UiWidgets.radio_group(
		PackedStringArray(UiEffects.SCOPE_LABELS),
		UiEffects.scope(), _on_effect_scope_selected, 3)
	scope_opt.name = "ScopeOpt"
	_scope_grid = scope_opt as GridContainer
	scope_opt.tooltip_text = "The ground that carries the ambient effect; reactive cues always fire on panes"
	kids.append(v.field("Scope:", scope_opt))
	_effect_scope_opt = scope_opt

	var scope_hint := Label.new()
	scope_hint.name = "ScopeHint"
	scope_hint.text = UiEffects.SCOPE_HINT
	scope_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	scope_hint.theme_type_variation = UiTheme.MUTED_LABEL
	v.block(scope_hint)
	kids.append(scope_hint)
	_scope_panes_hint = Label.new()
	_scope_panes_hint.name = "ScopePanesHint"
	_scope_panes_hint.text = UiEffects.SCOPE_PANES_EXCLUDED_HINT
	_scope_panes_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_scope_panes_hint.theme_type_variation = UiTheme.MUTED_LABEL
	v.block(_scope_panes_hint)
	kids.append(_scope_panes_hint)

	v.block(HSeparator.new())
	var reactive_title := Label.new()
	reactive_title.name = "ReactiveTitle"
	reactive_title.text = "Reactive effects"
	reactive_title.add_theme_font_size_override("font_size", UiTokens.FS_HEADING)
	v.block(reactive_title)
	# The reactive half's own switch. The title stays visible while Off — it
	# names the control the sweep belongs to.
	var reactive_master := UiWidgets.master_toggle([],
		SettingsManager.cfg_reactive_effects_enabled)
	reactive_master.name = "ReactiveMaster"
	reactive_master.text = "Enabled"
	reactive_master.accessibility_name = "Reactive effects"
	reactive_master.tooltip_text = "Off stops concept cues from firing; your rules are kept"
	reactive_master.toggled.connect(_on_reactive_master_toggled)
	v.block(reactive_master)
	_reactive_master = reactive_master
	var rkids: Array = []
	var reactive_hint := Label.new()
	reactive_hint.text = UiEffects.REACTIVE_HINT
	reactive_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	reactive_hint.theme_type_variation = UiTheme.MUTED_LABEL
	v.block(reactive_hint)
	rkids.append(reactive_hint)
	_reactive_rules_host = VBoxContainer.new()
	_reactive_rules_host.name = "ReactiveRules"
	v.block(_reactive_rules_host)
	rkids.append(_reactive_rules_host)
	_add_reactive_opt = UiWidgets.option()
	_add_reactive_opt.name = "AddReactiveOpt"
	_add_reactive_opt.item_selected.connect(_on_add_reactive_selected)
	v.block(_add_reactive_opt)
	rkids.append(_add_reactive_opt)
	if not ConceptManager.concepts_changed.is_connected(_sync_reactive_rows):
		ConceptManager.concepts_changed.connect(_sync_reactive_rows)

	master.set_meta(UiWidgets.MASTER_CHILDREN, kids)
	UiWidgets.reapply_master(master)
	reactive_master.set_meta(UiWidgets.MASTER_CHILDREN, rkids)
	UiWidgets.reapply_master(reactive_master)
	# The agent aura is neither ambient nor reactive: it owns its own check so
	# neither master disables it.
	var aura_cb := UiWidgets.toggle("Agent aura", SettingsManager.cfg_agent_aura)
	aura_cb.name = "AgentAuraCb"
	aura_cb.accessibility_name = "Agent aura"
	aura_cb.toggled.connect(_on_agent_aura_toggled)
	v.block(aura_cb)
	_agent_aura_cb = aura_cb
	var aura_hint := Label.new()
	aura_hint.name = "AgentAuraHint"
	aura_hint.text = "A border breath while an agent works, and an amber pulse when it needs attention; off at Motion Off."
	aura_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	aura_hint.theme_type_variation = UiTheme.MUTED_LABEL
	v.block(aura_hint)
	_effect_last_intensity = maxi(UiEffects.level(), UiEffects.SUBTLE)
	_sync_effect_rows()
	_sync_reactive_rows()
	return func():
		_effect_last_intensity = UiEffects.SUBTLE
		SettingsManager.cfg_reactive_effects_enabled = true
		SettingsManager.cfg_agent_aura = true
		_sync_effect_rows()
		_sync_reactive_rows()

func _on_effects_master_toggled(on: bool) -> void:
	if on:
		SettingsManager.cfg_effect_intensity = _effect_last_intensity
	else:
		if UiEffects.level() != UiEffects.OFF:
			_effect_last_intensity = UiEffects.level()
		SettingsManager.cfg_effect_intensity = UiEffects.OFF
	SettingsManager.save_settings()
	_sync_effect_rows()
	_preview.refresh()
	_preview.play_effect()

## The reactive half's switch: an immediate setting - the user judges it by
## watching a match - so the press saves, and `UiEffects.reactive_for` gates
## every cue on the same key the button writes.
func _on_reactive_master_toggled(on: bool) -> void:
	SettingsManager.cfg_reactive_effects_enabled = on
	SettingsManager.save_settings()
	_sync_reactive_rows()
	_preview.refresh()

func _on_effect_selected(idx: int) -> void:
	if idx < 0 or idx >= UiEffects.AMBIENT_IDS.size():
		return
	SettingsManager.cfg_effect = UiEffects.AMBIENT_IDS[idx]
	SettingsManager.save_settings()
	_sync_effect_rows()
	_preview.refresh()
	_preview.play_effect()

func _on_effect_intensity_selected(idx: int) -> void:
	_effect_last_intensity = idx + 1
	SettingsManager.cfg_effect_intensity = _effect_last_intensity
	SettingsManager.save_settings()
	_sync_effect_rows()
	_preview.refresh()
	_preview.play_effect()

func _on_effect_scope_selected(idx: int) -> void:
	SettingsManager.cfg_effect_scope = idx
	SettingsManager.save_settings()
	_sync_effect_rows()
	_preview.refresh()
	_preview.play_effect()

## The Agent aura toggle is immediate: the user judges it by looking at a pane.
func _on_agent_aura_toggled(on: bool) -> void:
	SettingsManager.cfg_agent_aura = on
	SettingsManager.save_settings()

func _sync_agent_aura_row() -> void:
	if _agent_aura_cb != null:
		_agent_aura_cb.set_pressed_no_signal(SettingsManager.cfg_agent_aura)

## Read the stored effect and intensity into their pickers. Called on build, on
## a picker change and whenever the panel is shown: the panel outlives a visit,
## and a reset or a test may have moved the settings.
func _sync_effect_rows() -> void:
	_sync_agent_aura_row()
	if _effect_opt == null or _effect_intensity_opt == null:
		return
	SettingsManager.cfg_effect = UiEffects.sanitize_ambient(str(SettingsManager.cfg_effect))
	if _effects_master != null:
		_effects_master.set_pressed_no_signal(UiEffects.level() != UiEffects.OFF)
	UiWidgets.set_radio_index(_effect_opt,
		maxi(UiEffects.AMBIENT_IDS.find(SettingsManager.cfg_effect), 0))
	UiWidgets.set_radio_index(_effect_intensity_opt, maxi(UiEffects.level() - 1, 0))
	if _effect_scope_opt != null:
		UiWidgets.set_radio_index(_effect_scope_opt, UiEffects.scope())
	if _scope_panes_hint != null:
		_scope_panes_hint.visible = UiEffects.scope() == UiEffects.SCOPE_SIDEBAR
	if _effects_master != null:
		UiWidgets.reapply_master(_effects_master)

## Rebuild the concept -> cue rows from the store. One row per rule: the concept
## name, the cue picker (Off included) and a remove button. A rule whose concept
## is not in the current list still renders, because a disabled concept or an
## uninstalled plugin can come back; the rule is inert until then.
func _sync_reactive_rows() -> void:
	if _reactive_rules_host == null:
		return
	SettingsManager.cfg_reactive_effects = UiEffects.sanitize_reactive(
		SettingsManager.cfg_reactive_effects)
	var rules: Dictionary = SettingsManager.cfg_reactive_effects
	for child in _reactive_rules_host.get_children():
		_reactive_rules_host.remove_child(child)
		# Immediate: the rows are rebuilt inside a picker's own signal, and a
		# queued free would leave the old rows as orphans for a frame.
		child.free()
	if rules.is_empty():
		var empty := Label.new()
		empty.text = "No reactive effects. Add a rule to cue a pane when a concept matches."
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty.theme_type_variation = UiTheme.MUTED_LABEL
		_reactive_rules_host.add_child(empty)
	for concept in rules:
		var rule = rules[concept]
		if rule is Dictionary:
			_build_reactive_row(str(concept), rule)
	_sync_add_reactive(rules)
	# The table regrows its rows; the reactive master must press and disable
	# from the stored switch every sync, so an external write (a reset, a test)
	# cannot leave the button stale.
	if _reactive_master != null:
		_reactive_master.set_pressed_no_signal(SettingsManager.cfg_reactive_effects_enabled)
		UiWidgets.reapply_master(_reactive_master)

func _build_reactive_row(concept: String, rule: Dictionary) -> void:
	var shape := str(rule.get("shape", ""))
	var tone := str(rule.get("tone", ""))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", UiTokens.SPACE_MD)
	var label := Label.new()
	label.text = concept
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.tooltip_text = concept
	row.add_child(label)
	var shape_entries: Array = [{"label": "Off", "id": ""}]
	for id in UiEffects.REACTIVE_IDS:
		shape_entries.append({"label": UiEffects.reactive_label(id), "id": id})
	var shape_opt := UiWidgets.option(shape_entries,
		maxi(UiEffects.REACTIVE_IDS.find(shape) + 1, 0))
	shape_opt.tooltip_text = "The cue shape this concept fires when it matches"
	shape_opt.item_selected.connect(func(idx: int):
		_on_reactive_shape_selected(concept, str(shape_opt.get_item_metadata(idx))))
	row.add_child(shape_opt)
	var tone_entries: Array = []
	for id in UiEffects.TONES:
		tone_entries.append({"label": str(UiEffects.TONE_LABELS.get(id, id)), "id": id})
	var tone_opt := UiWidgets.option(tone_entries, maxi(UiEffects.TONES.find(tone), 0))
	tone_opt.tooltip_text = "The tone this cue wears"
	tone_opt.item_selected.connect(func(idx: int):
		_on_reactive_tone_selected(concept, str(tone_opt.get_item_metadata(idx))))
	row.add_child(tone_opt)
	var test := UiWidgets.button("Test")
	test.name = "CueTestBtn"
	test.tooltip_text = "Play this cue on the preview"
	test.pressed.connect(func(): _preview.play_cue(shape, tone))
	row.add_child(test)
	_register_preview_action(test)
	var remove := UiWidgets.icon_button(Icons.DELETE, "Remove rule")
	remove.pressed.connect(func(): _remove_reactive_rule(concept))
	row.add_child(remove)
	_reactive_rules_host.add_child(row)

## The "Add rule…" picker: enabled concepts first, registry order kept, names
## already mapped skipped. Hidden when the table is full or nothing is left.
func _sync_add_reactive(rules: Dictionary) -> void:
	if _add_reactive_opt == null:
		return
	_add_reactive_opt.clear()
	var enabled: Array[String] = []
	var disabled: Array[String] = []
	for entry in ConceptManager.get_concepts():
		if not (entry is Dictionary):
			continue
		var concept := str(entry.get("name", ""))
		if concept == "" or rules.has(concept):
			continue
		if enabled.has(concept) or disabled.has(concept):
			continue
		if entry.get("enabled", false) == true:
			enabled.append(concept)
		else:
			disabled.append(concept)
	var candidates := enabled + disabled
	if rules.size() >= UiEffects.MAX_RULES or candidates.is_empty():
		_add_reactive_opt.visible = false
		return
	_add_reactive_opt.visible = true
	_add_reactive_opt.add_item("Add rule…")
	_add_reactive_opt.set_item_metadata(0, "")
	for concept in candidates:
		_add_reactive_opt.add_item(concept)
		_add_reactive_opt.set_item_metadata(_add_reactive_opt.item_count - 1, concept)
	_add_reactive_opt.select(0)

func _on_add_reactive_selected(idx: int) -> void:
	var concept := str(_add_reactive_opt.get_item_metadata(idx))
	if concept == "":
		return
	SettingsManager.cfg_reactive_effects[concept] = {"shape": "pulse", "tone": "ACCENT"}
	SettingsManager.save_settings()
	_sync_reactive_rows()

func _on_reactive_shape_selected(concept: String, shape: String) -> void:
	if shape == "":
		SettingsManager.cfg_reactive_effects.erase(concept)
	else:
		var current = SettingsManager.cfg_reactive_effects.get(concept, {})
		var tone := str(current.get("tone", "")) if current is Dictionary else ""
		if not UiEffects.TONES.has(tone):
			tone = str(UiEffects.REACTIVE[shape]["default_tone"])
		SettingsManager.cfg_reactive_effects[concept] = {"shape": shape, "tone": tone}
	SettingsManager.save_settings()
	# The picker that emitted this lives in the row the rebuild frees; freeing
	# it inside its own signal is an engine error, so rebuild next frame.
	_sync_reactive_rows.call_deferred()

func _on_reactive_tone_selected(concept: String, tone: String) -> void:
	var current = SettingsManager.cfg_reactive_effects.get(concept, {})
	var shape := str(current.get("shape", "")) if current is Dictionary else ""
	if not UiEffects.REACTIVE.has(shape) or not UiEffects.TONES.has(tone):
		return
	SettingsManager.cfg_reactive_effects[concept] = {"shape": shape, "tone": tone}
	SettingsManager.save_settings()
	_sync_reactive_rows.call_deferred()

func _remove_reactive_rule(concept: String) -> void:
	SettingsManager.cfg_reactive_effects.erase(concept)
	SettingsManager.save_settings()
	# Same reason as the cue picker: the button's own row is freed.
	_sync_reactive_rows.call_deferred()

## Read the stored choices into the pickers and rebuild every property block.
## Called on build, on a picker change and whenever the panel is shown: the
## panel outlives a visit, and a test or a reset may have moved the settings.
func _sync_motion_rows() -> void:
	if _motion_master == null or _motion_level == null:
		return
	SettingsManager.cfg_pane_animation = PaneTransitions.sanitize_choices(
		SettingsManager.cfg_pane_animation)
	_motion_master.set_pressed_no_signal(UiMotion.enabled())
	UiWidgets.set_radio_index(_motion_level, maxi(UiMotion.level() - 1, 0))
	for kind in PaneTransitions.KINDS:
		var k := str(kind)
		var opt: OptionButton = _motion_pickers[k]
		opt.clear()
		var ids := PaneTransitions.animations_for(k)
		for id in ids:
			opt.add_item(PaneTransitions.animation_label(id))
			opt.set_item_metadata(opt.item_count - 1, id)
		opt.selected = maxi(ids.find(PaneTransitions.choice(k)), 0)
		_rebuild_motion_params(k)
	# The parameter rows were just rebuilt; re-run the master's sweep so they
	# inherit an Off section's disabled state.
	UiWidgets.reapply_master(_motion_master)
	# The pickers' items and the parameter rows just changed their minimum
	# widths; remeasure the bands at idle with the populated controls.
	if _motion_bands != null:
		_motion_bands.request_relayout()

func _on_motion_animation_selected(kind: String, opt: OptionButton, idx: int) -> void:
	SettingsManager.cfg_pane_animation[kind] = str(opt.get_item_metadata(idx))
	SettingsManager.save_settings()
	_rebuild_motion_params(kind)
	_preview.play_motion(kind)

## Regenerate one kind's property rows from the selected animation's schema:
## a label and a bounded SpinBox per declared property.
func _rebuild_motion_params(kind: String) -> void:
	var host: VBoxContainer = _motion_params.get(kind)
	if host == null:
		return
	for child in host.get_children():
		host.remove_child(child)
		# Immediate: the rows are rebuilt inside the picker's own signal, and a
		# queued free would leave the old rows as orphans for a frame.
		child.free()
	var id := PaneTransitions.choice(kind)
	var values := PaneTransitions.param_values(kind, id)
	for p in PaneTransitions.param_schema(kind, id):
		var param_key := str(p["key"])
		var spin := UiWidgets.number_field(float(values[param_key]),
			float(p["min"]), float(p["max"]), float(p["step"]))
		spin.name = "%s_%s" % [kind.capitalize(), param_key]
		spin.value_changed.connect(func(value: float):
			_store_motion_param(kind, id, param_key, value))
		var row := UiWidgets.setting_field(str(p["label"]) + ":", spin, true)
		host.add_child(row)
		if _motion_bands != null:
			_motion_bands.track(row)

## Store one property edit in memory and let the shared debounce timer write
## the file; a SpinBox drag must not rewrite settings.json on every tick.
func _store_motion_param(kind: String, id: String, param: String, value: float) -> void:
	var key := kind + ":" + id
	var stored := {}
	var existing = SettingsManager.cfg_pane_animation_params.get(key, {})
	if existing is Dictionary:
		stored = existing
	stored[param] = value
	SettingsManager.cfg_pane_animation_params[key] = stored
	if _debounce_timer != null:
		_debounce_timer.start()
	# The preview reads the in-memory params, so a property edit replays
	# immediately without waiting for the debounced save.
	_preview.play_motion(kind)

func _add_color_control(v: SettingBands, label: String, value: Color, setter: Callable, default_color: Callable) -> Array:
	var h = HBoxContainer.new()
	var lbl = _lbl(label)
	# Uniform label column: without a fixed width the expand-fill picker
	# stretches differently per row (long labels → short pickers).
	lbl.custom_minimum_size = Vector2(96, 0)
	h.add_child(lbl)
	var btn := UiWidgets.color_picker(value)
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.color_changed.connect(setter)
	btn.picker_created.connect(_attach_color_picker_buttons.bind(btn))
	ColorSwatch.attach(lbl, btn)
	h.add_child(btn)
	var reset := UiWidgets.icon_button(Icons.RESET, "Reset to default")
	reset.tooltip_text = "Reset to default"
	# ColorPickerButton.color assignment does not emit color_changed when set
	# programmatically — call the setter explicitly so cfg + debounced save run.
	# The default is a provider, not a captured colour: it is the active
	# palette's token, which moves when the mode does.
	reset.pressed.connect(func():
		var c: Color = default_color.call()
		btn.color = c
		ColorSwatch.sync(lbl, btn)
		setter.call(c)
	)
	h.add_child(reset)
	v.block(h)
	return [btn, lbl]

## Add explicit OK/Cancel buttons to a ColorPickerButton's popup pane.
## Colors apply live while picking; Cancel restores the pre-open color so
## dismissing by clicking elsewhere is never the only way out.
func _attach_color_picker_buttons(btn: ColorPickerButton):
	var picker := btn.get_picker()
	if picker == null:
		return
	var popup := btn.get_popup()
	popup.about_to_popup.connect(func():
		btn.set_meta("_pre_open_color", btn.color)
	)
	var hb = HBoxContainer.new()
	hb.alignment = BoxContainer.ALIGNMENT_END
	var cancel = UiWidgets.button("Cancel")
	cancel.pressed.connect(func():
		btn.color = btn.get_meta("_pre_open_color", btn.color)
		popup.hide()
	)
	var ok = UiWidgets.button("OK")
	ok.pressed.connect(func(): popup.hide())
	hb.add_child(cancel)
	hb.add_child(ok)
	picker.add_child(hb)

## The chrome and agent-state colours, one row each. A row is driven by its
## settings key, so the default it resets to and the value it shows are both
## the active palette's — never a colour captured when the panel was built.
func _add_color_section(v: SettingBands) -> Array:
	v.block(_lbl("UI Colors:"))
	_color_rows.clear()
	for item in [
		["Wrapper bg", "wrapper_bg"],
		["Title bar", "title_bar_bg"],
		["Border", "wrapper_border"],
		["Sidebar", "sidebar_bg"],
		["Focus", "focus_border"],
		["Selection", "selection"],
		["Scroll", "scrollback_indicator"],
	]:
		_add_color_row(v, item[0], item[1])
	v.block(_lbl("Agent State Colors:"))
	for item in [
		["Working", "agent_working"],
		["Attention", "agent_attention"],
		["Completed", "agent_completed"],
		["Failed", "agent_failed"],
	]:
		_add_color_row(v, item[0], item[1])
	return _color_rows

func _add_color_row(v: SettingBands, label: String, key: String) -> void:
	var setter := func(c: Color):
		SettingsManager.set("cfg_" + key, c)
		_debounce_timer.start()
	var default_color := func() -> Color:
		return UiPalette.active().color(SettingsManager.CHROME_COLOR_TOKENS[key])
	var row: Array = _add_color_control(v, label,
		SettingsManager.get("cfg_" + key), setter, default_color)
	var btn: ColorPickerButton = row[0]
	_color_rows.append({"label": label, "label_node": row[1], "key": key,
		"button": btn, "set": setter})

## Re-point every swatch at the value its setting now holds, after a palette
## switch carried the untouched ones. Assigning `color` emits nothing, so this
## cannot feed back into the debounced save.
func _sync_color_rows() -> void:
	for row in _color_rows:
		var btn := row["button"] as ColorPickerButton
		btn.color = SettingsManager.get("cfg_" + row["key"])
		ColorSwatch.sync(row["label_node"] as Label, btn)

func _add_file_picker(v: SettingBands, label: String, current_path: String, filters: Array, on_selected: Callable, reset_to_default: Callable = Callable()) -> Button:
	var btn := UiWidgets.button(current_path.get_file() if current_path != "" else "(none)")
	btn.clip_text = true
	btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.pressed.connect(func():
		var dlg := AppDialog.picker(self, label.trim_suffix(":"), FileDialog.FILE_MODE_OPEN_FILE)
		dlg.current_path = current_path
		for f in filters: dlg.add_filter(f[0], f[1])
		dlg.file_selected.connect(func(path: String):
			btn.text = path.get_file()
			on_selected.call(path)
			dlg.queue_free())
		dlg.canceled.connect(dlg.queue_free)
		AppDialog.popup(dlg))
	# The picker and its reset share the row's control slot, so the trailing
	# action keeps its natural width.
	var field := HBoxContainer.new()
	field.add_theme_constant_override("separation", UiTokens.SPACE_MD)
	field.add_child(btn)
	if reset_to_default.is_valid():
		var reset := UiWidgets.icon_button(Icons.RESET, "Reset to default")
		reset.tooltip_text = "Reset to default"
		reset.pressed.connect(func():
			btn.text = "(none)"
			reset_to_default.call()
		)
		field.add_child(reset)
	v.field(label, field)
	return btn

## The frame-cap steps as `UiWidgets.option` entries (`id` becomes the item
## metadata, so a sync can rebuild the list without stale captured indices).
func _fps_entries() -> Array:
	var entries: Array = []
	for i in FPS_PRESETS.size():
		entries.append({"label": FPS_LABELS[i], "id": FPS_PRESETS[i]})
	if not FPS_PRESETS.has(SettingsManager.cfg_max_fps):
		# Hand-edited / unsupported value: find() returns -1, and selected = -1
		# leaves the dropdown blank with no way to see the current value. Show
		# the actual setting as its own trailing entry instead.
		entries.append({"label": "%d (custom)" % SettingsManager.cfg_max_fps,
			"id": SettingsManager.cfg_max_fps})
	return entries

func _fps_index() -> int:
	for i in FPS_PRESETS.size():
		if FPS_PRESETS[i] == SettingsManager.cfg_max_fps:
			return i
	return FPS_PRESETS.size()  # the custom entry

func _add_fps_control(v: SettingBands, badge := "") -> OptionButton:
	var fps_opt := UiWidgets.option(_fps_entries(), _fps_index())
	fps_opt.name = "FpsOpt"
	fps_opt.item_selected.connect(func(idx: int):
		SettingsManager.cfg_max_fps = int(fps_opt.get_item_metadata(idx))
		SettingsManager.save_settings()
	)
	v.field("Max FPS:", fps_opt, false, badge)
	return fps_opt

## One muted, wrapping explanation line owned by the Performance section.
func _perf_muted_block(v: SettingBands, node_name: String) -> Label:
	var lbl := Label.new()
	lbl.name = node_name
	lbl.theme_type_variation = UiTheme.MUTED_LABEL
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	# Several of these lines carry tooltips (the running renderer names the
	# fallback), and a tooltip on a mouse-ignoring label cannot be read.
	lbl.mouse_filter = Control.MOUSE_FILTER_STOP
	return v.block(lbl) as Label

## Build the Performance section (GUI-189): the game-menu grammar - a preset
## plus individual rows, restart-only rows labelled, unsupported rows disabled
## with a reason, live rows applied at once, measured numbers in the hints.
func _add_performance_section(v: SettingBands) -> void:
	# The preset, derived from the values on every sync - never stored, so an
	# edited row cannot leave the label claiming a preset it no longer spells.
	var preset_ids := ["quality", "balanced", "memory_saver"]
	_perf_preset_opt = UiWidgets.option([], 0)
	_perf_preset_opt.name = "PerfPresetOpt"
	_perf_preset_opt.tooltip_text = "Writes the six quality rows below. The frame cap, V-Sync and the status-bar FPS stay as they are: display preferences outside the quality preset."
	_perf_preset_opt.item_selected.connect(func(idx: int):
		if idx < preset_ids.size():
			SettingsManager.apply_perf_preset(preset_ids[idx])
		_sync_performance_rows()
	)
	v.field("Preset:", _perf_preset_opt)
	_perf_active_costs = _perf_muted_block(v, "PerfActiveCosts")

	# The renderer: startup-only, so the row labels what restarts and the two
	# lines below tell what actually runs.
	_perf_renderer_opt = UiWidgets.option([], 0)
	_perf_renderer_opt.name = "RendererOpt"
	for id in SettingsManager.RENDERER_IDS:
		_perf_renderer_opt.add_item(str(SettingsManager.RENDERER_LABELS[id]))
	_perf_renderer_opt.tooltip_text = "Which GPU pipeline the window starts with; applying it takes a restart. Measured 0.8.9 (2026-12-07) warm, one pane: Forward+ 806 MB, Mobile 733 MB, Compatibility 324 MB; cold 1227 / 1027 / 387 MB. Compatibility and Mobile lose the vault graph's glow and 3D anti-aliasing."
	_perf_renderer_opt.set_item_tooltip(SettingsManager.RENDERER_IDS.find("mobile"),
		"a lighter GPU/VRAM pipeline for integrated and Apple-silicon GPUs; no glow. Measured 0.8.9: 733 MB warm with one pane, 324 for Compatibility - Mobile sits much closer to Forward+ than to Compatibility on a discrete GPU.")
	_perf_renderer_opt.item_selected.connect(func(idx: int):
		SettingsManager.cfg_renderer = str(SettingsManager.RENDERER_IDS[idx])
		SettingsManager.save_settings()
		_sync_performance_rows()
	)
	v.field("Renderer:", _perf_renderer_opt, false, "GPU · VRAM · Restart")
	_perf_renderer_running = _perf_muted_block(v, "RendererRunningLabel")
	_perf_renderer_pending = _perf_muted_block(v, "RendererPendingLabel")

	# Graph quality, live on an open graph: MSAA and render scale are Forward+
	# costs; glow and fog are passes the graph pays every frame it redraws.
	_perf_msaa_opt = UiWidgets.option(["Off", "2×", "4×", "8×"], SettingsManager.cfg_graph_msaa)
	_perf_msaa_opt.name = "GraphMsaaOpt"
	_perf_msaa_opt.item_selected.connect(func(idx: int):
		SettingsManager.cfg_graph_msaa = idx
		SettingsManager.save_settings()
		_sync_performance_rows()
	)
	v.field("Graph anti-aliasing:", _perf_msaa_opt, false, "GPU")
	_perf_scale_opt = UiWidgets.option(["100 %", "75 %", "50 %"], 0)
	_perf_scale_opt.name = "GraphScaleOpt"
	_perf_scale_opt.tooltip_text = "Renders the vault graph's 3D buffer smaller and upscales it. Thin rings and link edges soften first; the text overlay stays full-resolution."
	_perf_scale_opt.item_selected.connect(func(idx: int):
		SettingsManager.cfg_graph_scale = int(SettingsManager.GRAPH_SCALE_CHOICES[idx])
		SettingsManager.save_settings()
		_sync_performance_rows()
	)
	v.field("Graph render scale:", _perf_scale_opt, false, "GPU")
	_perf_upscale_opt = UiWidgets.option(["Bilinear", "FSR"], 0)
	_perf_upscale_opt.name = "GraphUpscaleOpt"
	_perf_upscale_opt.tooltip_text = "How the downscaled 3D buffer is enlarged. FSR keeps thin rings and link edges sharper than Bilinear at 75 % and 50 %; it is a Forward+ feature."
	_perf_upscale_opt.item_selected.connect(func(idx: int):
		SettingsManager.cfg_graph_upscale = str(SettingsManager.GRAPH_UPSCALE_IDS[idx])
		SettingsManager.save_settings()
		_sync_performance_rows()
	)
	v.field("Graph upscale:", _perf_upscale_opt, false, "GPU")
	_perf_glow_cb = UiWidgets.toggle("", SettingsManager.cfg_graph_glow)
	_perf_glow_cb.name = "GlowCb"
	_perf_glow_cb.toggled.connect(func(on: bool):
		SettingsManager.cfg_graph_glow = on
		SettingsManager.save_settings()
		_sync_performance_rows()
	)
	v.field("Glow:", _perf_glow_cb, false, "GPU")
	_perf_fog_cb = UiWidgets.toggle("", SettingsManager.cfg_graph_fog)
	_perf_fog_cb.name = "FogCb"
	_perf_fog_cb.tooltip_text = "Depth fog over the graph's ground. One environment pass per redraw."
	_perf_fog_cb.toggled.connect(func(on: bool):
		SettingsManager.cfg_graph_fog = on
		SettingsManager.save_settings()
		_sync_performance_rows()
	)
	v.field("Fog:", _perf_fog_cb, false, "GPU")

	# The frame cap moved from System (GUI-189): it is a cost dial now, not an
	# OS miscellany.
	_perf_fps_opt = _add_fps_control(v, "Power")

	# V-Sync plus the two hint rules: an unreachable cap and an uncapped redraw.
	var vsync_modes := [DisplayServer.VSYNC_ENABLED, DisplayServer.VSYNC_ADAPTIVE,
		DisplayServer.VSYNC_DISABLED]
	_perf_vsync_opt = UiWidgets.option(["On", "Adaptive", "Off"], 0)
	_perf_vsync_opt.name = "VsyncOpt"
	_perf_vsync_opt.item_selected.connect(func(idx: int):
		SettingsManager.cfg_vsync = int(vsync_modes[idx])
		SettingsManager.save_settings()
		_sync_performance_rows()
	)
	v.field("V-Sync:", _perf_vsync_opt, false, "Power")
	_perf_vsync_hint = _perf_muted_block(v, "PerfVsyncHint")

	# The low-processor switch: a master toggle whose sleep child disables with
	# it (GUI-142 grammar), the sleep length named in ms with its wakeup math.
	_perf_sleep_spin = UiWidgets.number_field(
		float(SettingsManager.cfg_low_processor_sleep_usec) / 1000.0, 1.0, 20.0, 1.0, " ms")
	_perf_sleep_spin.name = "LowProcessorSleepSpin"
	_perf_sleep_spin.tooltip_text = "How long an idle window sleeps between frames. Shorter sleep reacts to input faster; longer sleep draws less power."
	var sleep_row := UiWidgets.setting_field("Idle sleep:", _perf_sleep_spin, true)
	_perf_sleep_spin.value_changed.connect(func(value: float):
		SettingsManager.cfg_low_processor_sleep_usec = int(round(value * 1000.0))
		SettingsManager.save_settings()
		_sync_performance_rows()
	)
	_perf_lowproc_master = UiWidgets.master_toggle([sleep_row], SettingsManager.cfg_low_processor)
	_perf_lowproc_master.name = "LowProcessorCb"
	_perf_lowproc_master.text = "Low-processor mode"
	_perf_lowproc_master.tooltip_text = "Sleeps between frames while the window is idle - the biggest power switch here. Applies at once. A background window caps its frames on the Unfocused FPS row."
	_perf_lowproc_master.toggled.connect(func(on: bool):
		SettingsManager.cfg_low_processor = on
		SettingsManager.save_settings()
		_sync_performance_rows()
	)
	v.block(_perf_lowproc_master)
	v.block(sleep_row)
	v.track(sleep_row)
	_perf_sleep_hint = _perf_muted_block(v, "PerfSleepHint")

	# The unfocused cap (GUI-191): what a window behind another costs. The
	# picker's own values are the allowed set; anything else the file holds
	# fell back to 30 in the loader.
	var unfocused_values := SettingsManager.UNFOCUSED_FPS_CHOICES
	_perf_unfocused_opt = UiWidgets.option(["Unchanged", "30", "15", "5"], 1)
	_perf_unfocused_opt.name = "UnfocusedFpsOpt"
	_perf_unfocused_opt.tooltip_text = "The frame cap while gPTY is behind another window or minimized. Unchanged keeps the normal cap."
	_perf_unfocused_opt.item_selected.connect(func(idx: int):
		SettingsManager.cfg_unfocused_fps = int(unfocused_values[idx])
		SettingsManager.save_settings()
		_sync_performance_rows()
	)
	v.field("Unfocused FPS:", _perf_unfocused_opt, false, "Power")

	# The status-bar segment: a customization, not a power lever - the sample
	# and the clock keep running either way.
	_perf_show_fps_cb = UiWidgets.toggle("", SettingsManager.cfg_show_fps)
	_perf_show_fps_cb.name = "ShowFpsCb"
	_perf_show_fps_cb.tooltip_text = "Shows the frame rate in the status bar. The frame sample and the clock keep running either way: this is a display choice, not a power lever."
	_perf_show_fps_cb.toggled.connect(func(on: bool):
		SettingsManager.cfg_show_fps = on
		SettingsManager.save_settings()
		_sync_performance_rows()
	)
	v.field("FPS in the status bar:", _perf_show_fps_cb, false, "CPU")

	_add_section_reset("performance", func():
		SettingsManager.cfg_renderer = SettingsManager.RENDERER_DEFAULT
		SettingsManager.cfg_graph_msaa = 1
		SettingsManager.cfg_graph_scale = 100
		SettingsManager.cfg_graph_upscale = "bilinear"
		SettingsManager.cfg_graph_glow = true
		SettingsManager.cfg_graph_fog = true
		SettingsManager.cfg_low_processor = false
		SettingsManager.cfg_low_processor_sleep_usec = 6900
		SettingsManager.cfg_vsync = DisplayServer.VSYNC_ENABLED
		SettingsManager.cfg_max_fps = 0
		SettingsManager.cfg_show_fps = true
		SettingsManager.cfg_unfocused_fps = 30
		SettingsManager.save_settings()
		_sync_performance_rows()
	)

	# Restart now (GUI-190): the sticky header's second control, left of
	# Reset and outside the scroll, visible exactly while the pending line
	# says a startup setting waits. Consent still happens in the workspace's
	# running-process dialog, not here.
	_perf_restart_btn = UiWidgets.button("Restart now")
	_perf_restart_btn.name = "RestartBtn"
	_perf_restart_btn.tooltip_text = "Close every pane and start gPTY again with the pending settings"
	_perf_restart_btn.pressed.connect(func(): _workspace.request_restart())
	_perf_restart_btn.visible = false
	var restart_host := _sections["performance"]["reset_host"] as HBoxContainer
	restart_host.add_child(_perf_restart_btn)
	restart_host.move_child(_perf_restart_btn, 0)

## The passes the user pays for outside this section, named with their numbers
## so the preset is not the only cost on screen (GUI-189).
func perf_active_costs_text() -> String:
	var parts: Array[String] = []
	if SettingsManager.cfg_window_opacity < SettingsManager.OPACITY_MAX:
		parts.append("window opacity %d %% (System)" % SettingsManager.cfg_window_opacity)
	var ambient := UiEffects.ambient_id()
	var spec: Dictionary = UiEffects.AMBIENT.get(ambient, {})
	if UiEffects.level() > UiEffects.OFF and bool(spec.get("animated", false)):
		parts.append("%s at %d Hz (Appearance)" % [str(spec.get("label", ambient)), int(spec.get("hz", 0))])
	parts.append("scrollback %d rows per pane (Terminal)" % SettingsManager.cfg_history_lines)
	return "Active: %s." % "; ".join(parts)

## The two V-Sync hint rules: a cap the display refresh makes unreachable,
## and an uncapped compositor-free redraw. Empty means no line.
func perf_vsync_hint_text() -> String:
	var rate := int(DisplayRate.current_rate())
	if SettingsManager.cfg_vsync != DisplayServer.VSYNC_DISABLED \
			and SettingsManager.cfg_max_fps > 0 and rate > 0 \
			and SettingsManager.cfg_max_fps > rate:
		return "V-Sync holds the window to the display's %d Hz; the %d FPS cap cannot be reached." % [
			rate, SettingsManager.cfg_max_fps]
	if SettingsManager.cfg_vsync == DisplayServer.VSYNC_DISABLED \
			and SettingsManager.cfg_max_fps == 0 and not SettingsManager.cfg_low_processor:
		return "V-Sync is off and the cap is unlimited: the window redraws as fast as the GPU allows."
	return ""

## The sleep row's wakeup arithmetic, stated in ms and wakeups/s (GUI-189).
func perf_sleep_hint_text() -> String:
	var ms := maxi(int(round(float(SettingsManager.cfg_low_processor_sleep_usec) / 1000.0)), 1)
	return "%d ms sleep ≈ at most %d idle wakeups/s; a longer sleep saves more power and adds up to that much latency to the first frame after input." % [
		ms, roundi(1000.0 / float(ms))]

func _vsync_blocked_by_flag() -> bool:
	# The bench flag's effect, recorded at start-up before any apply could
	# move it (`OS.get_cmdline_args()` never shows the consumed flag).
	return SettingsManager._startup_vsync_disabled

## Make every Performance row current: the derived preset label, the running and
## pending renderer lines, the hints, and the disabled states with their
## reasons. Runs when the section opens and after each row's own write, like
## `_sync_motion_rows` (the panel outlives a visit; an external change must not
## show a stale picker).
func _sync_performance_rows() -> void:
	if _perf_preset_opt == null:
		return
	var preset_ids := ["quality", "balanced", "memory_saver"]
	var active := SettingsManager.active_perf_preset()
	_perf_preset_opt.clear()
	for id in preset_ids:
		_perf_preset_opt.add_item(str(SettingsManager.PERF_PRESET_LABELS[id]))
	if active == "custom":
		_perf_preset_opt.add_item(str(SettingsManager.PERF_PRESET_LABELS["custom"]))
	_perf_preset_opt.selected = preset_ids.find(active) if active != "custom" \
		else preset_ids.size()
	_perf_active_costs.text = perf_active_costs_text()

	_perf_renderer_opt.selected = maxi(SettingsManager.RENDERER_IDS.find(
		SettingsManager.cfg_renderer), 0)
	var launch := RendererInfo.launch_override(SettingsManager._startup_renderer_requested,
		SettingsManager._startup_renderer_cfg,
		RenderingServer.get_current_rendering_method())
	var running := "Running: " + RendererInfo.about_text()
	if not launch.is_empty():
		running += " - a renderer flag overrode this launch to %s" % str(
			SettingsManager.RENDERER_LABELS.get(str(launch.get("value", "")),
				str(launch.get("value", ""))))
	_perf_renderer_running.text = running
	if RendererInfo.is_software(RenderingServer.get_video_adapter_name()):
		_perf_renderer_running.tooltip_text = "No GPU context was created, so every frame is CPU-bound. The Compatibility renderer is the lighter path on this machine."
	else:
		_perf_renderer_running.tooltip_text = ""
	var pending := RendererInfo.pending_text(SettingsManager.cfg_renderer,
		RenderingServer.get_current_rendering_method(),
		SettingsManager._startup_renderer_requested, launch)
	_perf_renderer_pending.text = pending
	_perf_renderer_pending.visible = pending != ""
	# GUI-190: the button answers exactly the line's plain-restart state.
	# The engine-fallback line ("Requested X; this machine runs Y") hides it -
	# a restart cannot fix a fallback - and so does a matching renderer.
	_perf_restart_btn.visible = pending.begins_with("Restart to apply")

	_perf_msaa_opt.selected = SettingsManager.cfg_graph_msaa
	_perf_scale_opt.selected = maxi(SettingsManager.GRAPH_SCALE_CHOICES.find(
		SettingsManager.cfg_graph_scale), 0)
	_perf_upscale_opt.selected = maxi(SettingsManager.GRAPH_UPSCALE_IDS.find(
		SettingsManager.cfg_graph_upscale), 0)
	var method := RenderingServer.get_current_rendering_method()
	var fsr_ok := RendererInfo.supports_fsr(method)
	_perf_upscale_opt.disabled = not fsr_ok
	_perf_upscale_opt.tooltip_text = "" if fsr_ok \
		else "FSR needs the Forward+ renderer; this window runs %s." % str(
			SettingsManager.RENDERER_LABELS.get(method, method))
	_perf_glow_cb.button_pressed = SettingsManager.cfg_graph_glow
	var glow_ok := RendererInfo.supports_glow(RenderingServer.get_current_rendering_method())
	_perf_glow_cb.disabled = not glow_ok
	_perf_glow_cb.tooltip_text = "" if glow_ok \
		else "Glow is a Forward+ feature; the renderer this window runs ignores it."
	_perf_fog_cb.button_pressed = SettingsManager.cfg_graph_fog

	_sync_fps_opt()

	var blocked := _vsync_blocked_by_flag()
	var adaptive_off_on_renderer := RenderingServer.get_current_rendering_method() == "gl_compatibility"
	_perf_vsync_opt.disabled = blocked
	_perf_vsync_opt.tooltip_text = "The --disable-vsync launch flag owns V-Sync for this window." if blocked else ""
	_perf_vsync_opt.set_item_disabled(1, adaptive_off_on_renderer)
	_perf_vsync_opt.set_item_tooltip(1,
		"Adaptive V-Sync is unavailable on Compatibility" if adaptive_off_on_renderer else "")
	_perf_vsync_opt.selected = [DisplayServer.VSYNC_ENABLED, DisplayServer.VSYNC_ADAPTIVE,
		DisplayServer.VSYNC_DISABLED].find(SettingsManager.cfg_vsync)
	_perf_vsync_hint.text = perf_vsync_hint_text()
	_perf_vsync_hint.visible = _perf_vsync_hint.text != ""

	_perf_lowproc_master.set_pressed_no_signal(SettingsManager.cfg_low_processor)
	UiWidgets.reapply_master(_perf_lowproc_master)
	_perf_sleep_spin.value = float(SettingsManager.cfg_low_processor_sleep_usec) / 1000.0
	_perf_sleep_hint.text = perf_sleep_hint_text()
	_perf_unfocused_opt.selected = maxi(SettingsManager.UNFOCUSED_FPS_CHOICES.find(
		SettingsManager.cfg_unfocused_fps), 1)
	_perf_show_fps_cb.button_pressed = SettingsManager.cfg_show_fps

## Rebuild the moved frame-cap picker from the store, so a preset, a reset or a
## hand-edited value lands on the right item (the item's metadata carries the
## value the handler writes back).
func _sync_fps_opt() -> void:
	if _perf_fps_opt == null:
		return
	var entries := _fps_entries()
	_perf_fps_opt.clear()
	for i in entries.size():
		_perf_fps_opt.add_item(str(entries[i]["label"]))
		_perf_fps_opt.set_item_metadata(i, entries[i]["id"])
	_perf_fps_opt.selected = _fps_index()

func _add_show_titlebar_control(v: SettingBands) -> CheckButton:
	var cb := UiWidgets.toggle("Show titlebar", SettingsManager.cfg_show_titlebar)
	cb.name = "ShowTitlebarCb"
	v.block(cb)
	return cb

func _add_window_mode_control(v: SettingBands) -> Control:
	var group := UiWidgets.radio_group(PackedStringArray(SettingsManager.WINDOW_MODE_LABELS),
		SettingsManager.cfg_window_mode, _on_row_pick)
	group.name = "WindowModeOpt"
	# Same name and explanation as the sidebar's dropdown: the two select the
	# same setting, and three bare words never said what a mode draws.
	group.accessibility_name = SettingsManager.WINDOW_MODE_TITLE
	group.tooltip_text = SettingsManager.WINDOW_MODE_HINT
	# Wide: the mode owns its row, and Max FPS lands on the band below.
	v.field("Window Mode:", group, true)
	return group

## A radio group's "the setting moved, write it soon" callback.
func _on_row_pick(_index: int) -> void:
	if _debounce_timer != null:
		_debounce_timer.start()

## The sidebar's two positions, in the System section beside the window mode
## it belongs with. The header's caret and Ctrl+Shift+B reach the same
## setting; this row is how a user finds it, and the System reset restores
## Expanded.
func _add_sidebar_mode_control(v: SettingBands) -> Control:
	var group := UiWidgets.radio_group(PackedStringArray(SettingsManager.SIDEBAR_MODE_LABELS),
		clampi(SettingsManager.cfg_sidebar_mode, 0,
			SettingsManager.SIDEBAR_MODE_LABELS.size() - 1),
		_on_sidebar_mode_selected)
	group.name = "SidebarModeOpt"
	group.accessibility_name = "Sidebar mode"
	group.tooltip_text = "The sidebar's width: the full column or an icon rail with section flyouts"
	v.field("Sidebar:", group, true)
	return group

## The position is one decision, not a drag: it saves on the pick and reads the
## clamp back into the row, which is what the chord and the header control need
## too.
func _on_sidebar_mode_selected(idx: int) -> void:
	SettingsManager.cfg_sidebar_mode = clampi(idx, 0,
		SettingsManager.SIDEBAR_MODE_LABELS.size() - 1)
	SettingsManager.save_settings()
	_sync_sidebar_mode_row()

## Read the stored mode into the System row. Called on every show and from the
## workspace's mode_changed, so the chord cannot leave the row stale.
func _sync_sidebar_mode_row() -> void:
	var group := find_child("SidebarModeOpt", true, false) as Control
	if group == null:
		return
	SettingsManager.cfg_sidebar_mode = clampi(SettingsManager.cfg_sidebar_mode, 0,
		SettingsManager.SIDEBAR_MODE_LABELS.size() - 1)
	UiWidgets.set_radio_index(group, SettingsManager.cfg_sidebar_mode)

## The Settings window's own section menu, one row under the sidebar's: the same
## two positions, so the row reuses `SIDEBAR_MODE_LABELS` - "how wide is this
## column" spelled one way for both columns on purpose. The caret at the rail's
## head and this row write the same chrome setting; the panel owns it, so the
## pick applies without a broadcast.
func _add_settings_rail_mode_control(v: SettingBands) -> Control:
	var group := UiWidgets.radio_group(PackedStringArray(SettingsManager.SIDEBAR_MODE_LABELS),
		clampi(SettingsManager.cfg_settings_rail, 0,
			SettingsManager.SIDEBAR_MODE_LABELS.size() - 1),
		_on_settings_rail_mode_selected)
	group.name = "SettingsRailModeOpt"
	group.accessibility_name = "Settings pop-up"
	group.tooltip_text = "The Settings window's section menu: the full label column or the 48 px icon rail"
	v.field("Settings pop-up:", group, true)
	return group

## The pick writes the chrome setting and folds the rail live: the menu the row
## controls is the one beside the card, so the user judges it by looking.
func _on_settings_rail_mode_selected(idx: int) -> void:
	SettingsManager.set_settings_rail(clampi(idx, 0,
		SettingsManager.SIDEBAR_MODE_LABELS.size() - 1))
	_apply_rail_mode()
	_sync_settings_rail_row()

## Read the stored position into the System row. Called on every show and from
## the rail's own caret, so the two controls cannot disagree.
func _sync_settings_rail_row() -> void:
	var group := find_child("SettingsRailModeOpt", true, false) as Control
	if group == null:
		return
	UiWidgets.set_radio_index(group, clampi(SettingsManager.cfg_settings_rail, 0,
		SettingsManager.SIDEBAR_MODE_LABELS.size() - 1))

## The window's own opacity. The row is always present: where the display server
## cannot make the window transparent the picker is disabled and the row says
## why, because a hidden row made a shipped feature look unshipped.
func _add_window_opacity_control(v: SettingBands) -> OptionButton:
	var presets: Array = SettingsManager.OPACITY_PRESETS.duplicate()
	var idx := presets.find(SettingsManager.cfg_window_opacity)
	var custom := idx < 0
	if custom:
		presets.append(SettingsManager.cfg_window_opacity)
	var labels: Array = []
	for p in presets:
		labels.append("%d%%" % p)
	var opt := UiWidgets.option(labels, idx)
	opt.name = "WindowOpacityOpt"
	if custom:
		# The FPS picker's documented trap: find() returns -1 for a stored
		# value that is not a step, and `selected = -1` would leave the
		# dropdown blank with no way to see the current value.
		opt.set_item_text(opt.item_count - 1, "%d%% (custom)" % SettingsManager.cfg_window_opacity)
		idx = presets.size() - 1
		opt.selected = idx
	opt.accessibility_name = "Window opacity"
	opt.item_selected.connect(func(i: int):
		SettingsManager.cfg_window_opacity = int(presets[i])
		SettingsManager.save_settings()
	)
	# The picker and its unavailability hint share the row's control slot.
	var field := HBoxContainer.new()
	field.add_theme_constant_override("separation", UiTokens.SPACE_MD)
	if WindowChrome.transparency_supported():
		opt.tooltip_text = "Applies to the whole window where the display server supports a transparent window; menus and dialogs stay opaque."
		field.add_child(opt)
	else:
		# A pick that cannot reach the window would be a lie: disable it and
		# say what the session is missing, in the same row so the card does not
		# grow a second line for it.
		opt.disabled = true
		var driver := DisplayServer.get_name()
		opt.tooltip_text = opacity_hint_tooltip(driver)
		field.add_child(opt)
		var hint := Label.new()
		hint.name = "WindowOpacityHint"
		hint.theme_type_variation = UiTheme.MUTED_LABEL
		# The hint shares the row with the picker, and the row must fit the
		# content host: it takes the remaining width and wraps, so a
		# display-server name can never widen the section. The full sentence
		# stays on the tooltip.
		hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hint.mouse_filter = Control.MOUSE_FILTER_STOP  # a tooltip needs a hover target
		hint.text = opacity_hint(driver)
		hint.tooltip_text = opacity_hint_tooltip(driver)
		field.add_child(hint)
	v.field("Window opacity:", field)
	return opt

## The terminal grid's inset, per side. The value is a preference, not pane
## content: the fit spends it before it divides by the cell, so a change
## refits the live grid and the row/column count stays the count drawn.
func _add_terminal_padding_control(v: SettingBands) -> SpinBox:
	var spin := UiWidgets.number_field(float(SettingsManager.cfg_terminal_padding),
		0.0, float(PaneTypes.TERMINAL_PADDING_MAX), 1.0, " px")
	spin.name = "TerminalPaddingSpin"
	spin.accessibility_name = "Terminal padding in pixels"
	spin.tooltip_text = "Space between the pane edge and the terminal grid, on every side. The grid shrinks to keep the row and column count truthful."
	v.field("Terminal padding:", spin)
	return spin

func _add_check_updates_control(v: SettingBands) -> CheckButton:
	var cb := UiWidgets.toggle("Check for updates on startup", SettingsManager.cfg_check_updates)
	cb.name = "CheckUpdatesCb"
	v.block(cb)
	return cb

## One colour-scheme row. `empty_label` names what the first item means: the
## built-in palette for a global slot, "follow Settings" for a pane.
func _add_scheme_row(v: SettingBands, label: String, current: String,
		empty_label: String, on_chosen: Callable) -> SchemePicker:
	var picker := SchemePicker.new()
	picker.name = label.trim_suffix(":").replace(" ", "") + "Picker"
	picker.accessibility_name = label.trim_suffix(":")
	picker.setup(current, empty_label)
	picker.scheme_chosen.connect(on_chosen)
	v.field(label, picker)
	return picker

func _add_font_picker(v: SettingBands) -> Button:
	return _add_file_picker(v, "Font:", SettingsManager.cfg_font_path, [[PaneTypes.font_filter(), "Fonts"]], func(path: String):
		SettingsManager.cfg_font_path = path
		SettingsManager.save_settings()
	)

func _add_cursor_thickness_control(v: SettingBands) -> Array:
	var bspin := UiWidgets.number_field(float(SettingsManager.cfg_beam_width), 1.0, 8.0)
	var beam_field := HBoxContainer.new()
	beam_field.add_theme_constant_override("separation", UiTokens.SPACE_SM)
	beam_field.add_child(bspin)
	beam_field.add_child(_lbl("px"))
	v.field("Beam width (|):", beam_field)

	var uspin := UiWidgets.number_field(float(SettingsManager.cfg_underline_height), 1.0, 8.0)
	var uline_field := HBoxContainer.new()
	uline_field.add_theme_constant_override("separation", UiTokens.SPACE_SM)
	uline_field.add_child(uspin)
	uline_field.add_child(_lbl("px"))
	v.field("Underline height (_):", uline_field)

	return [bspin, uspin]

func _reset_colors(rows: Array) -> void:
	# Assigning `color` does not emit `color_changed`, so each row's setter runs
	# explicitly — that is what reaches cfg and the debounced save.
	for row in rows:
		var c: Color = UiPalette.active().color(SettingsManager.CHROME_COLOR_TOKENS[row["key"]])
		var btn := row["button"] as ColorPickerButton
		btn.color = c
		ColorSwatch.sync(row["label_node"] as Label, btn)
		(row["set"] as Callable).call(c)

func _add_shell_control(v: SettingBands) -> LineEdit:
	var le := UiWidgets.text_field(SettingsManager.cfg_shell_command,
		SettingsManager.default_shell_command())
	le.text_changed.connect(func(t: String):
		SettingsManager.cfg_shell_command = t
		_debounce_timer.start()
	)
	v.field("Shell:", le)
	return le

func _add_env_control(v: SettingBands) -> TextEdit:
	var te := UiWidgets.text_area(60.0)
	te.text = SettingsManager.cfg_shell_env
	te.placeholder_text = "KEY=value (one per line)"
	te.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	te.text_changed.connect(func():
		SettingsManager.cfg_shell_env = te.text
		_debounce_timer.start()
	)
	v.field("Environment:", te, true)
	return te

var _version_label: Label
var _protocol_label: Label
var _concept_list: VBoxContainer
var _concept_terminal: GptyTerminal  # any terminal for global concept FFI
## The Shortcuts section's table, which `_refresh_shortcut_list()` rebuilds on
## each open.
var _shortcut_list: VBoxContainer = null
## The About section's document viewer; its README loads on the first visit.
var _docs_viewer: DocsViewer = null
## The aligned chord column's floor: the widest chord in the list is
## "Ctrl+PageDown".
const SHORTCUT_CHORD_WIDTH := 108.0

## The About tab: one top-level row with both versions, then the bundled
## documentation. The repository URL row is gone - the README itself links the
## repository, and its links open the documents beside it.
func _add_about_section(v: VBoxContainer):
	var row := HBoxContainer.new()
	row.name = "VersionRow"
	row.add_theme_constant_override("separation", UiTokens.SPACE_XL)
	_version_label = Label.new()
	_version_label.name = "VersionLabel"
	_version_label.text = "gpty v" + GptyTerminal.get_app_version()
	_version_label.add_theme_font_size_override("font_size", UiTokens.FS_BODY)
	row.add_child(_version_label)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(spacer)
	row.add_child(_lbl("IPC protocol:"))
	# From the one definition (`gpty_ipc::protocol::PROTOCOL_VERSION`), not a
	# literal: the same value the wire carries and the CLI prints.
	_protocol_label = Label.new()
	_protocol_label.name = "ProtocolLabel"
	_protocol_label.text = GptyTerminal.get_ipc_protocol_version()
	row.add_child(_protocol_label)
	v.add_child(row)

	# The renderer is a support fact (which driver, and whether the GPU is
	# missing), so it sits under the versions rather than in a tab of its own.
	var renderer_label := Label.new()
	renderer_label.name = "RendererLabel"
	renderer_label.text = "Renderer: " + RendererInfo.about_text()
	renderer_label.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	renderer_label.theme_type_variation = UiTheme.MUTED_LABEL
	renderer_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(renderer_label)

	v.add_child(HSeparator.new())

	_docs_viewer = DocsViewer.new()
	_docs_viewer.name = "DocsViewer"
	_docs_viewer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_docs_viewer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	v.add_child(_docs_viewer)

## The Shortcuts tab: every registered binding, grouped, with the chords read
## from the registry.
func _add_shortcut_section(v: VBoxContainer):
	_shortcut_list = VBoxContainer.new()
	_shortcut_list.name = "ShortcutList"
	_shortcut_list.add_theme_constant_override("separation", UiTokens.SPACE_SM)
	v.add_child(_shortcut_list)
	_refresh_shortcut_list()

## Rebuild the shortcut table from the registry. Called when the tab is built,
## on `open_shortcuts()` and whenever the panel is shown: a chord is only known
## once the workspace has registered it, so the list is re-read rather than
## snapshotted here.
func _refresh_shortcut_list() -> void:
	if _shortcut_list == null:
		return
	# Freed immediately, not queued: this runs on every open, and a queued free
	# would leave the previous table on screen for the first frame.
	for child in _shortcut_list.get_children():
		_shortcut_list.remove_child(child)
		child.free()
	var group := ""
	var grid: GridContainer = null
	for row in ShortcutCatalog.rows(func(action: String): return ShortcutManager.chord(action)):
		if row["group"] != group:
			group = str(row["group"])
			var body := UiWidgets.group_card(_shortcut_list, group)
			grid = GridContainer.new()
			grid.columns = 2
			grid.add_theme_constant_override("h_separation", UiTokens.SPACE_XL)
			grid.add_theme_constant_override("v_separation", UiTokens.SPACE_XS)
			body.add_child(grid)
		var chord_lbl := Label.new()
		chord_lbl.text = str(row["chord"])
		chord_lbl.custom_minimum_size.x = SHORTCUT_CHORD_WIDTH
		chord_lbl.add_theme_font_size_override("font_size", UiTokens.FS_SMALL)
		grid.add_child(chord_lbl)
		var desc_lbl := Label.new()
		desc_lbl.text = str(row["label"])
		desc_lbl.add_theme_font_size_override("font_size", UiTokens.FS_SMALL)
		# The description wraps rather than reporting the whole sentence as its
		# minimum: at the 560x340 floor the table is inside the card, and a
		# label that cannot shrink would hold the section past the host
		# (GUI-219's measured 449 px came from exactly this column).
		desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		desc_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_child(desc_lbl)

func _add_concept_section(v: VBoxContainer):
	_concept_terminal = _workspace.get_terminal_for_ffi()

	# The visual editor is the primary authoring surface; this list stays the
	# quick index (toggle / delete / manual edit). Re-read on every save so a
	# graph edit is reflected without reopening the panel.
	ConceptManager.concepts_changed.connect(_refresh_concept_list)

	var graph_btn := UiWidgets.button("Open Visual Editor")
	graph_btn.tooltip_text = "Build rules as a node graph (trigger → conditions → action)"
	graph_btn.pressed.connect(func(): request_graph_editor.emit())
	v.add_child(graph_btn)

	var add_btn := UiWidgets.button("Add Concept")
	# No terminal → no FFI vehicle for concepts; adding would silently
	# no-op on save, so disable the button instead.
	add_btn.disabled = _concept_terminal == null
	add_btn.pressed.connect(_show_concept_dialog.bind(-1))
	v.add_child(add_btn)

	_concept_list = VBoxContainer.new()
	_concept_list.name = "ConceptList"
	v.add_child(_concept_list)
	_refresh_concept_list()

func _refresh_concept_list():
	if _concept_list == null:
		return
	for c in _concept_list.get_children():
		c.queue_free()
	var concepts = ConceptManager.get_concepts() if _concept_terminal else []
	# Provenance for the rows a plugin shipped, by the name the merged set
	# carries: a rule the user did not write should say where it came from,
	# and a deduped name like "cat (2)" needs it most.
	var plugin_sources: Dictionary = ConceptManager.plugin_sources() if _concept_terminal else {}
	for i in concepts.size():
		var c = concepts[i]
		var source: Dictionary = plugin_sources.get(str(c.get("name", "")), {})
		var provenance := ""
		if not source.is_empty():
			provenance = "From plugin %s (revision %s)" % [
				source.get("plugin_id", "?"), source.get("revision", "?")]
		_concept_list.add_child(_make_concept_row(c, bool(c.get("enabled", true)), provenance, i))

## One concept's row: the enabled toggle, the name and trigger, Edit and
## Delete. `row` indexes the concept in the list the buttons act on. Split out
## so the row - and the provenance tooltip on its label - is testable without a
## terminal, which is the only thing that makes `_refresh_concept_list` build
## anything.
func _make_concept_row(c: Dictionary, enabled: bool, provenance: String, row: int) -> HBoxContainer:
	var h = HBoxContainer.new()
	var toggle := UiWidgets.toggle("", enabled)
	toggle.toggled.connect(func(_on: bool):
		if _concept_terminal == null:
			return
		ConceptManager.toggle_concept(str(c.get("name", "")))
		_refresh_concept_list()
	)
	h.add_child(toggle)
	var lbl = Label.new()
	lbl.text = "%s  →  %s" % [c.get("name", "?"), c.get("trigger", "?")]
	lbl.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	# A trigger is a regex, and the row sits inside the card: the name clips
	# with an ellipsis (a clipped Label reports no width minimum, so one long
	# pattern cannot widen the section past the host - GUI-219's 460 px), and
	# the hover carries the whole text when there is nothing else to say.
	lbl.clip_text = true
	lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	if provenance != "":
		# The provenance belongs on the text a reader points at, and a Label
		# defaults to MOUSE_FILTER_IGNORE - which the tooltip lookup skips - so
		# the one sentence explaining where a concept came from could never show.
		lbl.tooltip_text = provenance
	else:
		lbl.tooltip_text = lbl.text
	lbl.mouse_filter = Control.MOUSE_FILTER_STOP
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if not enabled:
		lbl.theme_type_variation = UiTheme.MUTED_LABEL
	# A hit-testable name for the tests: a row's label is the tooltip carrier.
	lbl.name = "ConceptName"
	h.add_child(lbl)
	var edit_btn := UiWidgets.button("Edit")
	edit_btn.pressed.connect(_show_concept_dialog.bind(row))
	h.add_child(edit_btn)
	var del_btn := UiWidgets.icon_button(Icons.DELETE, "Delete concept")
	del_btn.pressed.connect(func(): _delete_concept(row))
	h.add_child(del_btn)
	return h

func _show_concept_dialog(idx: int):
	# The command dialog's shape: Save and Cancel. An alert carries only OK, so
	# a user who opened the form by mistake had no way out, and with no
	# `canceled` handler the hidden dialog was never freed.
	var dlg := AppDialog.confirm(self, "Edit Concept" if idx >= 0 else "Add Concept",
		"Save", "Cancel")
	# 90% of the card's own width — the default dialog is cramped for regex
	# triggers and target labels. Read from the card, not a constant: a small
	# window shrinks the card and the dialog follows it.
	dlg.min_size = Vector2i(int(_card.size.x * 0.9), 0)
	var v = VBoxContainer.new()
	AppDialog.content(dlg).add_child(v)
	var name_le := UiWidgets.text_field("", "Concept name")
	var regex_le := UiWidgets.text_field("", "Regex trigger")
	var target_row := _lbl("Target:"); var target_le := UiWidgets.text_field("",
		"Target pane type (e.g. code_viewer)")
	var enabled_cb := UiWidgets.toggle("Enabled", true)
	var stop_row := _lbl("Stop after (ms):")
	var timeout_spin := UiWidgets.number_field(300.0, 50.0, 5000.0, 50.0)
	var stop_on_input_cb := UiWidgets.toggle("Stop on input", true)
	# Conditions are extra regexes ANDed with the trigger on the same line.
	# Both modes show the field: a notify-only concept can be narrowed too.
	var conditions_te := UiWidgets.text_area(60.0)
	conditions_te.placeholder_text = "one regex per line"

	# Notify-only concepts have no receiver, so the target and the capture stop
	# conditions are meaningless for them — hide rather than collect.
	var _apply_capturing := func(capturing: bool):
		target_row.visible = capturing
		target_le.visible = capturing
		stop_row.visible = capturing
		timeout_spin.visible = capturing
		stop_on_input_cb.visible = capturing
	# Mode: capture-and-route, or notify-only (publish the match, keep output).
	# Two values, so they are radios rather than a dropdown (GUI-140).
	var mode_opt := UiWidgets.radio_group(PackedStringArray([
			"Capture output (route to a pane)",
			"Notify only (no capture, no routing)"]),
			0, func(idx: int): _apply_capturing.call(idx == 0))

	if idx >= 0:
		var concepts = ConceptManager.get_concepts()
		if idx < concepts.size():
			var c = concepts[idx]
			name_le.text = c.get("name", "")
			regex_le.text = c.get("trigger", "")
			enabled_cb.button_pressed = c.get("enabled", true)
			var acts = c.get("actions", [])
			if acts.size() > 0:
				target_le.text = acts[0].get("target", "")
			UiWidgets.set_radio_index(mode_opt,
				1 if c.get("capture_mode", "until_stop") == "single_line" else 0)
			timeout_spin.value = c.get("stop_timeout_ms", 300)
			stop_on_input_cb.button_pressed = c.get("stop_on_input", true)
			var conds = c.get("conditions", [])
			if conds is Array:
				var lines := PackedStringArray()
				for cond in conds:
					if cond is String:
						lines.append(cond)
				conditions_te.text = "\n".join(lines)
	v.add_child(_lbl("Name:")); v.add_child(name_le)
	v.add_child(_lbl("Regex:")); v.add_child(regex_le)
	v.add_child(_lbl("Conditions (one regex per line, all must match):")); v.add_child(conditions_te)
	v.add_child(_lbl("Mode:")); v.add_child(mode_opt)
	v.add_child(target_row); v.add_child(target_le)
	v.add_child(enabled_cb)
	v.add_child(stop_row); v.add_child(timeout_spin)
	v.add_child(stop_on_input_cb)
	_apply_capturing.call(UiWidgets.radio_index(mode_opt) == 0)
	dlg.confirmed.connect(func():
		_save_concept(idx, name_le.text, regex_le.text, target_le.text,
			enabled_cb.button_pressed,
			"single_line" if UiWidgets.radio_index(mode_opt) == 1 else "until_stop",
			int(timeout_spin.value), stop_on_input_cb.button_pressed,
			conditions_te.text.split("\n"))
		dlg.queue_free()
	)
	dlg.canceled.connect(func(): dlg.queue_free())
	AppDialog.popup(dlg)

## Persist a concept. Concepts capture-and-route or notify; they never carry a
## command, so no command field is collected.
func _save_concept(idx: int, p_name: String, regex_pat: String, target: String,
	p_enabled: bool = true, p_capture_mode: String = "until_stop",
	stop_ms: int = 300, stop_input: bool = true, conditions: Array = []):
	if p_name.strip_edges() == "":
		return
	var condition_lines: Array = []
	for raw_line in conditions:
		if not (raw_line is String):
			continue
		var line: String = raw_line
		line = line.strip_edges()
		if line == "":
			continue
		if condition_lines.size() >= ConceptManager.MAX_CONDITIONS:
			ToastManager.warn("Only the first %d conditions per concept are kept" % ConceptManager.MAX_CONDITIONS)
			break
		condition_lines.append(line)
	var entry: Dictionary = {
		"name": p_name.strip_edges(),
		"trigger": regex_pat,
		"enabled": p_enabled,
		"capture_mode": p_capture_mode,
		"actions": [{"target": target.strip_edges()}],
		# Always written, even when empty: the merge overlays user keys onto
		# the shipped defaults, so omitting the key would let a default
		# concept's conditions come back the moment the user cleared them.
		"conditions": condition_lines,
	}
	if p_capture_mode == "until_stop":
		entry["stop_timeout_ms"] = stop_ms
		entry["stop_on_input"] = stop_input
	ConceptManager._migrate_actions_target(entry)
	var user = ConceptManager._load_from_file()
	# The list index is the merged concept's position (shipped defaults first,
	# then plugins, then user entries), so resolve the original name from the
	# list rather than the entry's new name; a rename updates that entry in
	# place instead of appending beside it.
	var original_name := ""
	if idx >= 0:
		var listed = ConceptManager.get_concepts()
		if idx < listed.size() and listed[idx] is Dictionary:
			original_name = str(listed[idx].get("name", ""))
	var renamed := original_name != "" and str(entry["name"]) != original_name
	var old_is_shipped := false
	if original_name != "":
		old_is_shipped = ConceptManager._default_names(
			ConceptManager._load_defaults()).has(original_name) \
			or ConceptManager.plugin_sources().has(original_name)
	var old_index := -1
	if original_name != "":
		for i in user.size():
			if user[i] is Dictionary and user[i].get("name", "") == original_name:
				old_index = i
				break
	# A shipped or plugin rule has no user entry to replace, and even an
	# existing user override must leave the old name off after a rename: a
	# tombstone keeps the old rule from staying active beside the new one.
	var handled := false
	if old_index >= 0:
		if renamed and old_is_shipped:
			user[old_index] = {"name": original_name, "enabled": false}
		else:
			user[old_index] = entry
			if renamed:
				# A rename onto an existing name would leave two entries with
				# the same name; drop the shadowed one so the merge cannot pick it.
				var kept: Array = []
				for i in user.size():
					if i != old_index and user[i] is Dictionary \
						and user[i].get("name", "") == entry["name"]:
						continue
					kept.append(user[i])
				user = kept
			handled = true
	elif renamed and old_is_shipped:
		user.append({"name": original_name, "enabled": false})
	# Genuine inserts, renames, and a stale index fall back to matching by the
	# new name, then append.
	if not handled:
		for i in user.size():
			if user[i] is Dictionary and user[i].get("name", "") == entry["name"]:
				user[i] = entry
				handled = true
				break
	if not handled:
		user.append(entry)
	ConceptManager.save_concepts(user)
	_refresh_concept_list()

func _delete_concept(idx: int):
	var concepts = ConceptManager.get_concepts()
	if idx < 0 or idx >= concepts.size():
		return
	var concept_name: String = str(concepts[idx].get("name", ""))
	if concept_name == "":
		return
	var user = ConceptManager._load_from_file()
	var kept: Array = []
	for c in user:
		if c is Dictionary and c.get("name", "") == concept_name:
			continue
		kept.append(c)
	# A shipped default lives in a read-only file and a plugin's rule lives in
	# the plugin: neither can be removed by editing the user store, so
	# deleting one writes the disabled overlay that keeps it off (and that the
	# toggle flips back). The user's own rule is simply gone.
	var shipped := ConceptManager._default_names(ConceptManager._load_defaults()).has(concept_name)
	if shipped or ConceptManager.plugin_sources().has(concept_name):
		kept.append({"name": concept_name, "enabled": false})
	ConceptManager.save_concepts(kept)
	_refresh_concept_list()

# ── Commands ───────────────────────────────────────────────────────────

## The palette's "Save Command…" lands here: the Commands section, and, when
## asked, the add form already open so the next thing typed is the command.
func open_commands(add_now := false) -> void:
	open()
	show_section("commands", true)
	_refresh_command_list()
	if add_now:
		_show_command_dialog(-1)

## The palette's "Keyboard Shortcuts": the Shortcuts section, where the list
## lives. Opening, never toggling, so a second run cannot close what it just
## opened.
func open_shortcuts() -> void:
	open()
	show_section("shortcuts", true)
	# Read after the section is up: the workspace registers its bindings once,
	# and a panel built before that would otherwise show the previous set.
	_refresh_shortcut_list()

## Saved commands are the user's own list, so this tab is where they are
## authored and the palette only lists what is stored. There is deliberately no
## "reset tab to defaults" here: it would delete the one thing the tab holds.
func _add_command_section(v: VBoxContainer) -> void:
	var hint := Label.new()
	hint.text = "Saved commands appear in the command palette (Ctrl+Shift+P). " \
		+ "Choosing one types it into the active terminal; Run also presses Enter."
	hint.theme_type_variation = UiTheme.MUTED_LABEL
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", UiTokens.FS_SMALL)
	v.add_child(hint)

	_command_list = ItemList.new()
	_command_list.name = "CommandList"
	_command_list.custom_minimum_size = Vector2(0, 140)
	_command_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_command_list.item_selected.connect(func(_i: int): _sync_command_buttons())
	_command_list.item_activated.connect(func(_i: int): _edit_selected_command())
	v.add_child(_command_list)

	_command_empty = Label.new()
	_command_empty.name = "CommandEmpty"
	_command_empty.text = "No saved commands yet. Add\u2026 saves one here, and it appears in the palette."
	_command_empty.theme_type_variation = UiTheme.MUTED_LABEL
	_command_empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(_command_empty)

	var row := HBoxContainer.new()
	v.add_child(row)

	_command_actions["add"] = _command_button(row, "Add\u2026", "Append a command",
		func(): _show_command_dialog(-1))
	_command_actions["edit"] = _command_button(row, "Edit\u2026", "Edit the selected command",
		_edit_selected_command)
	var del_btn := _command_button(row, "", "Delete the selected command",
		_delete_selected_command)
	Icons.icon_button(del_btn, Icons.DELETE, "Delete the selected command")
	_command_actions["delete"] = del_btn
	_command_actions["up"] = _command_button(row, "Up", "Move the selected command up",
		func(): _move_selected_command(-1))
	_command_actions["down"] = _command_button(row, "Down", "Move the selected command down",
		func(): _move_selected_command(1))
	_refresh_command_list()

## One button in the Commands tab's row. `Add…` and `Edit…` take the generous
## share of the width and the icon/`Up`/`Down` buttons keep their natural size,
## so a long list never widens the card.
func _command_button(row: HBoxContainer, text: String, tooltip: String,
		pressed: Callable) -> Button:
	var btn := UiWidgets.button(text)
	btn.tooltip_text = tooltip
	if text != "":
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.pressed.connect(pressed)
	row.add_child(btn)
	return btn

## Rebuild the list from the store. The selection survives an edit (the row keeps
## its index) and lands on the neighbour after a delete.
func _refresh_command_list() -> void:
	if _command_list == null:
		return
	var selected := _command_list.get_selected_items()
	var keep := int(selected[0]) if not selected.is_empty() else -1
	_command_list.clear()
	var entries := SavedCommandStore.all()
	for entry in entries:
		var idx := _command_list.add_item("%s  (%s)" % [
			str(entry.get("name", "")),
			"Run" if bool(entry.get("run", false)) else "Insert",
		])
		# The command itself is the row's tooltip: the list is a name index, and
		# the text nobody can read at a glance is what a tooltip is for.
		_command_list.set_item_tooltip(idx, str(entry.get("command", "")))
	_command_list.visible = not entries.is_empty()
	_command_empty.visible = entries.is_empty()
	if keep >= 0 and keep < _command_list.item_count:
		_command_list.select(keep)
	_sync_command_buttons()

func _sync_command_buttons() -> void:
	if _command_list == null or _command_actions.is_empty():
		return
	var selected := _command_list.get_selected_items()
	var index := int(selected[0]) if not selected.is_empty() else -1
	var last := _command_list.item_count - 1
	(_command_actions["edit"] as Button).disabled = index < 0
	(_command_actions["delete"] as Button).disabled = index < 0
	(_command_actions["up"] as Button).disabled = index <= 0
	(_command_actions["down"] as Button).disabled = index < 0 or index >= last

## The add/edit form. `index` is -1 for a new command.
##
## The dialog does not close on OK by itself: a refusal (a duplicate name, an
## empty field) keeps the dialog and the text, and only a stored entry closes
## it. `run` starts off for a new command — the first encounter with a saved
## command is an insert the user can read before running.
func _show_command_dialog(index: int) -> void:
	var entries := SavedCommandStore.all()
	var editing := index >= 0 and index < entries.size()
	var existing: Dictionary = entries[index] if editing else {}
	var dlg := AppDialog.confirm(self, "Edit Command" if editing else "Add Command",
		"Save", "Cancel")
	# 90% of the card's own width, the concept dialog's size: the command
	# field has to hold a real command line, not a word.
	dlg.min_size = Vector2i(int(_card.size.x * 0.9), 0)
	dlg.dialog_hide_on_ok = false

	var v = VBoxContainer.new()
	AppDialog.content(dlg).add_child(v)

	var name_le := UiWidgets.text_field(str(existing.get("name", "")), "Name (e.g. Build)")
	name_le.name = "CommandName"
	var command_le := UiWidgets.text_field(str(existing.get("command", "")),
		"cargo build --workspace")
	command_le.name = "CommandText"
	var run_cb := UiWidgets.toggle("Press Enter after inserting (run it)",
		bool(existing.get("run", false)))
	run_cb.name = "CommandRun"

	v.add_child(_lbl("Name:"))
	v.add_child(name_le)
	v.add_child(_lbl("Command:"))
	v.add_child(command_le)
	v.add_child(run_cb)

	dlg.confirmed.connect(func():
		var problem := ""
		if editing:
			problem = SavedCommandStore.update(index, name_le.text, command_le.text,
				run_cb.button_pressed)
		else:
			problem = SavedCommandStore.add(name_le.text, command_le.text,
				run_cb.button_pressed)
		if problem != "":
			ToastManager.warn(problem)
			return
		_refresh_command_list()
		dlg.queue_free()
	)
	# Cancelling frees it too: a hidden dialog left in the tree would be a
	# second "Add Command" the next time the form opens.
	dlg.canceled.connect(func(): dlg.queue_free())
	AppDialog.popup(dlg)

func _edit_selected_command() -> void:
	var selected := _command_list.get_selected_items()
	if selected.is_empty():
		return
	_show_command_dialog(int(selected[0]))

func _delete_selected_command() -> void:
	var selected := _command_list.get_selected_items()
	if selected.is_empty():
		return
	SavedCommandStore.remove(int(selected[0]))
	_refresh_command_list()

func _move_selected_command(delta: int) -> void:
	var selected := _command_list.get_selected_items()
	if selected.is_empty():
		return
	var moved := SavedCommandStore.move(int(selected[0]), delta)
	_refresh_command_list()
	_command_list.select(moved)
	_sync_command_buttons()
