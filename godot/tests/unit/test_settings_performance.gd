extends GutTest
# Settings — Performance section (GUI-189).
# Defends: the derived preset table, renderer id validation, the startup
# override file's write/remove pair, the pending-label states, the V-Sync and
# sleep hint rules, the active-costs line, the impact-badge vocabulary, the
# Performance reset, `show_fps` persistence and the frame-cap row's new home.

const ProjectGodotFile = "res://project.godot"

class MockWorkspace extends Control:
	func get_terminal_for_ffi() -> Node:
		return null

var _ws: MockWorkspace
var _panel: SettingsPanel
var _saved_screen := Callable()
var _saved_rate := Callable()

func before_each():
	MockAutoloads.setup()
	_saved_screen = DisplayRate.window_screen
	_saved_rate = DisplayRate.screen_hz
	_ws = MockWorkspace.new()
	add_child_autofree(_ws)
	_panel = SettingsPanel.new(_ws)
	add_child_autofree(_panel)
	await get_tree().process_frame
	_panel.show_section("Performance")
	await get_tree().process_frame

func after_each():
	# Leave the store on shipped defaults for every later suite.
	SettingsManager.cfg_renderer = SettingsManager.RENDERER_DEFAULT
	SettingsManager.cfg_graph_msaa = 1
	SettingsManager.cfg_graph_scale = 100
	SettingsManager.cfg_graph_upscale = "bilinear"
	SettingsManager.cfg_graph_glow = true
	SettingsManager.cfg_graph_fog = true
	SettingsManager.cfg_low_processor = false
	SettingsManager.cfg_low_processor_sleep_usec = 6900
	SettingsManager.cfg_vsync = DisplayServer.VSYNC_ENABLED
	SettingsManager.cfg_show_fps = true
	SettingsManager.cfg_max_fps = 0
	SettingsManager.cfg_unfocused_fps = 30
	SettingsManager.cfg_window_opacity = SettingsManager.OPACITY_DEFAULT
	SettingsManager.cfg_effect = UiEffects.DEFAULT_AMBIENT
	SettingsManager.cfg_effect_intensity = UiEffects.OFF
	DisplayRate.window_screen = _saved_screen
	DisplayRate.screen_hz = _saved_rate
	MockAutoloads.teardown()

# ── Preset table ───────────────────────────────────────────────────────

func test_each_preset_round_trips_through_the_derived_label():
	for id in SettingsManager.PERF_PRESETS:
		SettingsManager.cfg_renderer = SettingsManager.PERF_PRESETS[id]["renderer"]
		SettingsManager.cfg_graph_msaa = SettingsManager.PERF_PRESETS[id]["graph_msaa"]
		SettingsManager.cfg_graph_scale = SettingsManager.PERF_PRESETS[id]["graph_scale"]
		SettingsManager.cfg_graph_glow = SettingsManager.PERF_PRESETS[id]["graph_glow"]
		SettingsManager.cfg_graph_fog = SettingsManager.PERF_PRESETS[id]["graph_fog"]
		SettingsManager.cfg_low_processor = SettingsManager.PERF_PRESETS[id]["low_processor"]
		assert_eq(SettingsManager.active_perf_preset(), id,
			"%s's column spells itself back" % id)

func test_an_edited_row_makes_the_preset_custom():
	SettingsManager.apply_perf_preset("balanced")
	assert_eq(SettingsManager.active_perf_preset(), "balanced")
	SettingsManager.cfg_graph_msaa = 2
	assert_eq(SettingsManager.active_perf_preset(), "custom",
		"a row outside the table never keeps a preset label lying")

func test_display_preferences_stay_outside_the_preset():
	SettingsManager.apply_perf_preset("quality")
	SettingsManager.cfg_max_fps = 60
	SettingsManager.cfg_vsync = DisplayServer.VSYNC_DISABLED
	SettingsManager.cfg_show_fps = false
	SettingsManager.cfg_low_processor_sleep_usec = 15000
	assert_eq(SettingsManager.active_perf_preset(), "quality",
		"the cap, V-Sync, the FPS segment and the sleep length are not preset columns")

func test_apply_perf_preset_writes_only_the_six_rows():
	SettingsManager.cfg_max_fps = 120
	SettingsManager.apply_perf_preset("memory_saver")
	assert_eq(SettingsManager.cfg_renderer, "gl_compatibility")
	assert_eq(SettingsManager.cfg_graph_msaa, 0)
	assert_eq(SettingsManager.cfg_graph_scale, 75)
	assert_eq(SettingsManager.cfg_graph_glow, false)
	assert_eq(SettingsManager.cfg_graph_fog, false)
	assert_eq(SettingsManager.cfg_low_processor, true)
	assert_eq(SettingsManager.cfg_max_fps, 120, "the preset must not move the frame cap")
	assert_eq(SettingsManager.active_perf_preset(), "memory_saver")

func test_graph_upscale_round_trips_and_stays_outside_the_preset():
	SettingsManager.cfg_graph_upscale = "fsr"
	SettingsManager.save_settings()
	var d: Dictionary = MockAutoloads.get_store(SettingsManager.SETTINGS_FILE)
	assert_eq(d["graph_upscale"], "fsr", "the writer persists the stored upscale")
	SettingsManager.cfg_graph_upscale = "bilinear"
	SettingsManager.load_settings()
	assert_eq(SettingsManager.cfg_graph_upscale, "fsr",
		"the loader re-reads it; a paired load/save line is what keeps the rest")
	for id in SettingsManager.PERF_PRESETS:
		SettingsManager.apply_perf_preset(id)
		assert_eq(SettingsManager.cfg_graph_upscale, "fsr",
			"%s is a quality preset, not an upscale override (GUI-192)" % id)
	SettingsManager.cfg_graph_upscale = "bilinear"

func test_the_panel_shows_the_derived_preset():
	SettingsManager.apply_perf_preset("quality")
	_panel._sync_performance_rows()
	var opt: OptionButton = _panel.find_child("PerfPresetOpt", true, false)
	assert_eq(opt.item_count, 3, "no Custom entry while a preset holds")
	assert_eq(opt.selected, 0)
	SettingsManager.cfg_graph_fog = false
	SettingsManager.cfg_graph_msaa = 0
	_panel._sync_performance_rows()
	assert_eq(opt.item_count, 4, "Custom appears when none matches")
	assert_eq(opt.selected, 3)

# ── Renderer store and override file ───────────────────────────────────

func test_renderer_default_matches_the_shipped_project_setting():
	var cf := ConfigFile.new()
	assert_eq(cf.load(ProjectGodotFile), OK)
	assert_eq(cf.get_value("rendering", "renderer/rendering_method", ""),
		SettingsManager.RENDERER_DEFAULT,
		"a release that flips the project default must move this constant and migrate the store")
	assert_eq(str(cf.get_value("application", "config/project_settings_override", "")),
		"user://override.cfg", "the startup file is what the engine reads")

func test_unknown_store_values_fall_back():
	MockAutoloads.set_store(SettingsManager.SETTINGS_FILE, {
		"renderer": "directx12",
		"graph_msaa": 9,
		"graph_scale": 80,
		"graph_upscale": "dlss",
		"vsync": 7,
		"low_processor_sleep_usec": 500,
	})
	SettingsManager.load_settings()
	assert_eq(SettingsManager.cfg_renderer, SettingsManager.RENDERER_DEFAULT)
	assert_eq(SettingsManager.cfg_graph_msaa, 3, "the msaa index clamps to 8x")
	assert_eq(SettingsManager.cfg_graph_scale, 100, "an unofferable scale falls back")
	assert_eq(SettingsManager.cfg_graph_upscale, "bilinear",
		"an upscale the picker cannot show falls back too (GUI-192)")
	assert_eq(SettingsManager.cfg_vsync, DisplayServer.VSYNC_ADAPTIVE, "the mode clamps to 0-2")
	assert_eq(SettingsManager.cfg_low_processor_sleep_usec, 1000, "the sleep clamps up to 1 ms")

func test_override_file_is_written_for_a_non_default_and_removed_for_the_default():
	SettingsManager.cfg_renderer = "gl_compatibility"
	SettingsManager.save_settings()
	var written := str(MockAutoloads.get_store("text:user://override.cfg"))
	assert_true(written.contains("[rendering]"), "the two-line section header is there")
	assert_true(written.contains("renderer/rendering_method=\"gl_compatibility\""),
			"the file names the chosen method: %s" % written)
	SettingsManager.cfg_renderer = SettingsManager.RENDERER_DEFAULT
	SettingsManager.save_settings()
	assert_false(MockAutoloads.has_store("text:user://override.cfg"),
		"the project default pins nothing: an untouched install has no override file")

func test_startup_override_is_readable_from_the_same_seam():
	MockAutoloads.set_store("text:user://override.cfg",
		"[rendering]\nrenderer/rendering_method=\"mobile\"\n")
	assert_eq(SettingsManager._read_override_renderer(), "mobile")
	MockAutoloads.set_store("text:user://override.cfg", "not a config file {{{")
	assert_eq(SettingsManager._read_override_renderer(), "",
		"an unparseable startup file reads as no request")
	MockAutoloads.remove_store("text:user://override.cfg")
	assert_eq(SettingsManager._read_override_renderer(), "",
		"a missing file reads as no request")

func test_perf_store_round_trips_through_the_json():
	SettingsManager.cfg_show_fps = false
	SettingsManager.cfg_renderer = "mobile"
	SettingsManager.cfg_low_processor_sleep_usec = 12000
	SettingsManager.save_settings()
	var d: Dictionary = MockAutoloads.get_store(SettingsManager.SETTINGS_FILE)
	assert_eq(d["show_fps"], false)
	assert_eq(d["renderer"], "mobile")
	assert_eq(d["low_processor_sleep_usec"], 12000)
	SettingsManager.cfg_show_fps = true
	SettingsManager.load_settings()
	assert_eq(SettingsManager.cfg_show_fps, false, "the loader re-reads what the writer stored")

# ── pending_text and launch override ───────────────────────────────────

func test_launch_override_is_decided_by_its_effect():
	# The engine consumes `--rendering-method`/`--rendering-driver` from
	# `OS.get_cmdline_args()` before any script runs (measured 4.7.2), so the
	# override is the start-up divergence, not an argv read.
	assert_true(RendererInfo.launch_override("mobile", "forward_plus", "forward_plus").is_empty(),
		"a file-backed start-up is the file's grammar, not a flag's")
	assert_true(RendererInfo.launch_override("", "forward_plus", "forward_plus").is_empty(),
		"a running method matching the store names nothing")
	var d := RendererInfo.launch_override("", "forward_plus", "gl_compatibility")
	assert_eq(d.get("value", ""), "gl_compatibility",
		"store says Forward+, the window runs Compatibility, no file: a flag")
	assert_eq(d.get("kind", ""), "method")

func test_pending_text_states():
	assert_eq(RendererInfo.pending_text("forward_plus", "forward_plus", "forward_plus", {}),
		"", "a matching renderer says nothing")
	assert_eq(RendererInfo.pending_text("gl_compatibility", "forward_plus", "forward_plus", {}),
		"Restart to apply", "an unapplied Settings choice asks for a restart")
	assert_eq(RendererInfo.pending_text("gl_compatibility", "forward_plus", "gl_compatibility", {}),
		"Requested Compatibility; this machine runs Forward+",
		"the engine falling back despite the file is reported, not blamed on the user")
	var o := RendererInfo.launch_override("", "forward_plus", "mobile")
	assert_eq(RendererInfo.pending_text("forward_plus", "forward_plus", "forward_plus", o),
		"A renderer flag overrode this launch to Mobile")
	assert_eq(RendererInfo.pending_text("mobile", "forward_plus", "forward_plus", o),
		"Restart to apply - a renderer flag overrode this launch to Mobile",
		"a launch override always names itself")

# ── Hints ──────────────────────────────────────────────────────────────

func _pin_rate(hz: float) -> void:
	DisplayRate.window_screen = func() -> int: return 0
	DisplayRate.screen_hz = func(_s: int) -> float: return hz

func test_vsync_hint_names_an_unreachable_cap():
	_pin_rate(144.0)
	SettingsManager.cfg_vsync = DisplayServer.VSYNC_ENABLED
	SettingsManager.cfg_max_fps = 240
	assert_eq(_panel.perf_vsync_hint_text(),
		"V-Sync holds the window to the display's 144 Hz; the 240 FPS cap cannot be reached.")

func test_vsync_hint_names_an_uncapped_redraw():
	_pin_rate(144.0)
	SettingsManager.cfg_vsync = DisplayServer.VSYNC_DISABLED
	SettingsManager.cfg_max_fps = 0
	SettingsManager.cfg_low_processor = false
	assert_eq(_panel.perf_vsync_hint_text(),
		"V-Sync is off and the cap is unlimited: the window redraws as fast as the GPU allows.")
	SettingsManager.cfg_low_processor = true
	assert_eq(_panel.perf_vsync_hint_text(), "",
		"the sleep loop already caps the redraw, so the warning is wrong")
	SettingsManager.cfg_max_fps = 60
	assert_eq(_panel.perf_vsync_hint_text(), "", "a reachable cap needs no line")

func test_sleep_hint_states_wakeups_and_latency():
	SettingsManager.cfg_low_processor_sleep_usec = 6900
	assert_eq(_panel.perf_sleep_hint_text(),
		"7 ms sleep ≈ at most 143 idle wakeups/s; a longer sleep saves more power " +
		"and adds up to that much latency to the first frame after input.")

func test_active_costs_line_names_every_external_pass():
	SettingsManager.cfg_window_opacity = SettingsManager.OPACITY_DEFAULT
	SettingsManager.cfg_effect_intensity = UiEffects.OFF
	assert_eq(_panel.perf_active_costs_text(),
		"Active: scrollback 10000 rows per pane (Terminal).")
	SettingsManager.cfg_window_opacity = 80
	SettingsManager.cfg_effect = "grain"
	SettingsManager.cfg_effect_intensity = UiEffects.SUBTLE
	var text := _panel.perf_active_costs_text()
	assert_true(text.contains("window opacity 80 % (System)"), text)
	assert_true(text.contains("Film grain at 30 Hz (Appearance)"), text)
	assert_true(text.contains("scrollback 10000 rows per pane (Terminal)"), text)
	assert_eq(text.count(";"), 2, "parts join with semicolons")

# ── Section, badges and reset ──────────────────────────────────────────

func test_the_frame_cap_row_moved_to_performance():
	var fps: OptionButton = _panel.find_child("FpsOpt", true, false)
	assert_not_null(fps, "the moved picker keeps its node name")
	assert_true(_panel.section_content("Performance").is_ancestor_of(fps),
		"Max FPS now lives on Performance")
	assert_false(_panel.section_content("System").is_ancestor_of(fps),
		"and no longer on System")

func test_the_badge_map_is_the_closed_vocabulary():
	var expected := {
		"RendererOpt": "GPU · VRAM · Restart",
		"GraphMsaaOpt": "GPU",
		"GraphScaleOpt": "GPU",
		"GraphUpscaleOpt": "GPU",
		"GlowCb": "GPU",
		"FogCb": "GPU",
		"FpsOpt": "Power",
		"VsyncOpt": "Power",
		"UnfocusedFpsOpt": "Power",
		"ShowFpsCb": "CPU",
	}
	for control_name in expected:
		var ctl := _panel.find_child(control_name, true, false)
		assert_not_null(ctl, control_name)
		if ctl == null:
			continue
		var badge := ""
		for c in ctl.get_parent().get_children():
			if c is Label and c != ctl and str(c.text) != "" \
					and SettingsPanel.SECTION_TITLES.values().find(str(c.text)) < 0 \
					and not str(c.text).ends_with(":"):
				badge = str(c.text)
		assert_eq(badge, expected[control_name], "%s carries its impact tag" % control_name)
		if badge != "":
			var cells: Array = ctl.get_parent().get_children()
			assert_gte(cells.size(), 3,
				"%s: a badged row is label + control + tag" % control_name)
			if cells.size() < 3:
				continue
			var words := String((cells[cells.size() - 1] as Label).tooltip_text)
			for part in badge.split(" · "):
				assert_true(UiWidgets.BADGE_TOOLTIPS.has(part),
					"badge token %s is outside the closed vocabulary" % part)
				assert_true(words.contains(str(UiWidgets.BADGE_TOOLTIPS[part])),
					"the tooltip names the resource in words")

func test_performance_reset_restores_every_default_the_section_owns():
	SettingsManager.cfg_renderer = "gl_compatibility"
	SettingsManager.cfg_graph_msaa = 3
	SettingsManager.cfg_graph_scale = 50
	SettingsManager.cfg_graph_upscale = "fsr"
	SettingsManager.cfg_graph_glow = false
	SettingsManager.cfg_graph_fog = false
	SettingsManager.cfg_low_processor = true
	SettingsManager.cfg_low_processor_sleep_usec = 15000
	SettingsManager.cfg_vsync = DisplayServer.VSYNC_DISABLED
	SettingsManager.cfg_max_fps = 60
	SettingsManager.cfg_show_fps = false

	var btn := _panel.find_child("PerformanceResetBtn", true, false) as Button
	assert_not_null(btn, "Performance owns a reset")
	btn.pressed.emit()

	assert_eq(SettingsManager.cfg_renderer, SettingsManager.RENDERER_DEFAULT)
	assert_eq(SettingsManager.cfg_graph_msaa, 1)
	assert_eq(SettingsManager.cfg_graph_scale, 100)
	assert_eq(SettingsManager.cfg_graph_upscale, "bilinear",
		"the reset restores Bilinear; the row itself is outside the preset table")
	assert_eq(SettingsManager.cfg_graph_glow, true)
	assert_eq(SettingsManager.cfg_graph_fog, true)
	assert_eq(SettingsManager.cfg_low_processor, false)
	assert_eq(SettingsManager.cfg_low_processor_sleep_usec, 6900)
	assert_eq(SettingsManager.cfg_vsync, DisplayServer.VSYNC_ENABLED)
	assert_eq(SettingsManager.cfg_max_fps, 0, "the moved frame cap resets here now")
	assert_eq(SettingsManager.cfg_show_fps, true)
	# The visible controls follow the store, and the reset spells the Quality
	# preset, so the derived label must say so.
	assert_eq(SettingsManager.active_perf_preset(), "quality")
	var preset: OptionButton = _panel.find_child("PerfPresetOpt", true, false)
	assert_eq(preset.selected, 0)
	var msaa: OptionButton = _panel.find_child("GraphMsaaOpt", true, false)
	assert_eq(msaa.selected, 1)
	var fps: OptionButton = _panel.find_child("FpsOpt", true, false)
	assert_eq(fps.selected, 6, "Unlimited")
	var show_fps: CheckButton = _panel.find_child("ShowFpsCb", true, false)
	assert_true(show_fps.button_pressed)

func test_the_upscale_row_gates_on_the_renderer_and_writes_its_ids():
	var opt: OptionButton = _panel.find_child("GraphUpscaleOpt", true, false)
	assert_not_null(opt, "GUI-192 adds the upscale row beside the scale row")
	var method := RenderingServer.get_current_rendering_method()
	assert_eq(opt.disabled, not RendererInfo.supports_fsr(method),
		"FSR is offered exactly where the renderer accepts the mode")
	assert_eq(opt.item_count, SettingsManager.GRAPH_UPSCALE_IDS.size(),
		"the picker shows the id list, not a second vocabulary")
	opt.item_selected.emit(1)
	assert_eq(SettingsManager.cfg_graph_upscale, "fsr",
		"the picker writes its own id list")
	_panel._sync_performance_rows()
	assert_eq(opt.selected, 1, "and shows what the store holds")
	SettingsManager.cfg_graph_upscale = "bilinear"
	_panel._sync_performance_rows()

func test_the_renderer_row_labels_the_restart_and_the_running_state():
	var running: Label = _panel.find_child("RendererRunningLabel", true, false)
	assert_true(running.text.begins_with("Running: "), running.text)
	SettingsManager.cfg_renderer = "gl_compatibility"
	SettingsManager.save_settings()
	_panel._sync_performance_rows()
	var pending: Label = _panel.find_child("RendererPendingLabel", true, false)
	var expected := RendererInfo.pending_text("gl_compatibility",
		RenderingServer.get_current_rendering_method(),
		SettingsManager._startup_renderer_requested, {})
	assert_eq(pending.text, expected, "the row shows the decision, not a second one")
	# GUI-190: the header's Restart now answers the same state as the line.
	var restart := _panel.find_child("RestartBtn", true, false) as Button
	assert_not_null(restart, "Restart now lives in the Performance sticky header")
	assert_eq(restart.get_parent().get_child(0), restart,
		"and sits left of Reset, outside the scroll")
	assert_true(restart.visible, "an unapplied startup setting offers the handoff")
	assert_eq(restart.tooltip_text,
		"Close every pane and start gPTY again with the pending settings")
	SettingsManager.cfg_renderer = SettingsManager.RENDERER_DEFAULT
	SettingsManager.save_settings()
	_panel._sync_performance_rows()
	assert_false(pending.visible, "a matching renderer hides the line")
	assert_false(restart.visible, "and the button with it - nothing to apply")

func test_the_low_processor_master_disables_its_sleep_child():
	SettingsManager.cfg_low_processor = false
	_panel._sync_performance_rows()
	var master: CheckButton = _panel.find_child("LowProcessorCb", true, false)
	var spin: SpinBox = _panel.find_child("LowProcessorSleepSpin", true, false)
	assert_false(master.button_pressed)
	assert_false(spin.editable, "the child of an off master is inert")
	master.button_pressed = true
	_panel._sync_performance_rows()
	assert_true(spin.editable)
	assert_eq(SettingsManager.cfg_low_processor, true)

func test_the_history_row_names_its_scrollback_cost():
	var hint: Label = _panel.find_child("HistoryMemoryHint", true, false)
	assert_not_null(hint, "GUI-189 puts the cost sentence under History lines")
	assert_true(hint.text.contains("10000 scrollback rows"), hint.text)
	assert_true(hint.text.contains("Performance tab"), hint.text)

# ── The unfocused cap (GUI-191) ────────────────────────────────────────

func test_unfocused_fps_validates_resets_and_stays_out_of_the_preset():
	MockAutoloads.set_store(SettingsManager.SETTINGS_FILE, {"unfocused_fps": 7})
	SettingsManager.load_settings()
	assert_eq(SettingsManager.cfg_unfocused_fps, 30,
		"a value the picker cannot show falls back to the default, never to itself")
	SettingsManager.apply_perf_preset("balanced")
	SettingsManager.cfg_unfocused_fps = 5
	assert_eq(SettingsManager.active_perf_preset(), "balanced",
		"the unfocused cap is a display preference, not a preset column")

	var btn := _panel.find_child("PerformanceResetBtn", true, false) as Button
	btn.pressed.emit()
	assert_eq(SettingsManager.cfg_unfocused_fps, 30)
	var opt: OptionButton = _panel.find_child("UnfocusedFpsOpt", true, false)
	assert_eq(opt.selected, 1, "and the row shows it")
	opt.selected = 3  # "5"
	opt.item_selected.emit(3)
	assert_eq(SettingsManager.cfg_unfocused_fps, 5, "the picker writes its own value list")
