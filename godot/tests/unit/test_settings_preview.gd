extends GutTest
# The Settings card's live sample: the transition runner and the effect host
# are the shipped implementations, so these tests check the preview is wired to
# them (and not to a second animation or shader model).

var _preview: SettingsPreview = null

func before_each():
	MockAutoloads.setup()
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	SettingsManager.cfg_pane_animation = {}
	SettingsManager.cfg_pane_animation_params = {}
	SettingsManager.cfg_effect = "crt"
	SettingsManager.cfg_effect_intensity = UiEffects.OFF
	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_PANES
	SettingsManager.cfg_reactive_effects = {}
	_preview = SettingsPreview.new()
	add_child_autofree(_preview)
	_preview.size = Vector2(232, 420)
	await wait_frames(2)
	_preview.refresh()
	await wait_frames(1)

func after_each():
	if is_instance_valid(_preview):
		_preview.pause()
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	SettingsManager.cfg_pane_animation = {}
	SettingsManager.cfg_pane_animation_params = {}
	SettingsManager.cfg_effect = "crt"
	SettingsManager.cfg_effect_intensity = UiEffects.OFF
	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_PANES
	SettingsManager.cfg_reactive_effects = {}
	MockAutoloads.teardown()

func _sample() -> SettingsSample:
	return _preview._sample_a

func _effect_clock() -> Timer:
	var surface: EffectSurface = _sample().effect_surface()
	var pane := surface.get_node_or_null("PaneEffects")
	if pane == null:
		return null
	return pane.get_node_or_null("EffectClock") as Timer

# ── Motion ─────────────────────────────────────────────────────────────

func test_play_motion_runs_the_selected_registry_entry():
	SettingsManager.cfg_motion = UiMotion.FULL
	SettingsManager.cfg_pane_animation = {"create": "pop"}
	_preview.play_motion("create")
	assert_eq(_preview._transitions.playing(), 1, "the Pop tween is the one playing")
	var sample := _sample()
	assert_true(sample != null, "the sample exists")
	if sample != null:
		assert_true(sample.scale.x < 1.0 or sample.modulate.a < 1.0,
			"the mid-Pop frame is scaled or faded")

func test_close_then_create_in_one_frame_rebuilds_the_sample():
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	SettingsManager.cfg_pane_animation = {"close": "fade", "create": "fade"}
	_preview.play_motion("close")
	var doomed := _sample()
	assert_false(doomed.is_queued_for_deletion(), "the close is still animating")
	_preview.play_motion("create")
	# finish_all snapped the close: the old sample is pending deletion, and the
	# replay must rebuild it rather than tween a doomed node into a blank stage.
	await get_tree().process_frame
	var sample := _sample()
	assert_true(is_instance_valid(sample), "the sample survives the same-frame replay")
	assert_false(sample.is_queued_for_deletion(), "the rebuilt sample is not pending deletion")
	assert_ne(sample, doomed, "the replay rebuilt the sample instead of reusing the freed one")
	assert_eq(sample.get_parent(), _preview._stage, "the rebuilt sample is on the stage")
	assert_gt(_preview._transitions.playing(), 0, "the create tween runs on the live sample")

func test_a_property_edit_reaches_the_next_preview_without_a_save():
	SettingsManager.cfg_motion = UiMotion.FULL
	SettingsManager.cfg_pane_animation = {"create": "pop"}
	SettingsManager.cfg_pane_animation_params = {
		"create:pop": {"duration_ms": 400.0},
	}
	_preview.play_motion("create")
	assert_string_contains(_preview.caption_text(), "400 ms",
		"the preview read the in-memory parameter, not a saved one")

## GUI-249: a swap requested while the card is narrowed out (so `set_available`
## is false) hits the unavailable early return; the rebuild must clear the swap
## layout flag instead of leaving the stage in the two-pane swap arrangement.
func test_swap_requested_while_unavailable_leaves_the_single_pane_layout():
	SettingsManager.cfg_motion = UiMotion.FULL
	SettingsManager.cfg_pane_animation = {"swap": "slide"}
	var full_h := _preview._stage.size.y - 2.0 * SettingsPreview.SLIDE_ROOM
	_preview.set_available(false)
	_preview.play_motion("swap")
	assert_false(_preview._swap_layout, "the unavailable early return clears the swap flag")
	assert_false(_preview._sample_b.visible, "the rebuild leaves only the single sample")
	assert_almost_eq(_sample().size.y, full_h, 0.5, "the sample fills the stage height")
	_preview.set_available(true)
	_preview.refresh()
	assert_false(_preview._swap_layout, "a later refresh does not inherit a swap layout")
	assert_false(_preview._sample_b.visible, "the stage stays single-pane after refresh")
	assert_almost_eq(_sample().size.y, full_h, 0.5)

## GUI-249: the second half of the early return (`not is_visible_in_tree()`)
## must clear the flag the same way.
func test_swap_requested_while_hidden_leaves_the_single_pane_layout():
	SettingsManager.cfg_motion = UiMotion.FULL
	SettingsManager.cfg_pane_animation = {"swap": "slide"}
	var full_h := _preview._stage.size.y - 2.0 * SettingsPreview.SLIDE_ROOM
	_preview.hide()
	_preview.play_motion("swap")
	assert_false(_preview._swap_layout, "the hidden early return clears the swap flag")
	assert_false(_preview._sample_b.visible, "the rebuild leaves only the single sample")
	assert_almost_eq(_sample().size.y, full_h, 0.5, "the sample fills the stage height")
	_preview.show()
	_preview.refresh()
	assert_false(_preview._swap_layout, "a later refresh does not inherit a swap layout")
	assert_false(_preview._sample_b.visible)

func test_motion_off_leaves_the_sample_final():
	SettingsManager.cfg_motion = UiMotion.OFF
	SettingsManager.cfg_pane_animation = {"create": "pop"}
	_preview.play_motion("create")
	assert_eq(_preview._transitions.playing(), 0, "Off starts no tween")
	var sample := _sample()
	if sample != null:
		assert_eq(sample.modulate.a, 1.0)
		assert_true(sample.scale.is_equal_approx(Vector2.ONE))
	assert_string_contains(_preview.caption_text(), "motion Off")

# ── Effects ────────────────────────────────────────────────────────────

func test_play_effect_adds_the_same_layer_a_pane_would():
	SettingsManager.cfg_effect = "grain"
	SettingsManager.cfg_effect_intensity = UiEffects.FULL
	_preview.play_effect()
	var effect := _sample().effect_surface()
	assert_true(effect.wants_backdrop(), "the sample carries the effect")
	assert_true(effect.uses_buffer(), "grain is the animated half-resolution path")
	assert_eq(effect.active_shader(), UiEffects.AMBIENT["grain"]["shader"],
		"the preview runs the table's shader, not a second one")

func test_off_draws_the_plain_ground():
	SettingsManager.cfg_effect = "aurora"
	SettingsManager.cfg_effect_intensity = UiEffects.OFF
	_preview.play_effect()
	var effect := _sample().effect_surface()
	assert_false(effect.wants_backdrop(), "Off leaves the scheme ground")
	assert_string_contains(_preview.caption_text(), "Off")

func test_the_scope_strip_appears_only_when_the_sidebar_carries_it():
	SettingsManager.cfg_effect = "crt"
	SettingsManager.cfg_effect_intensity = UiEffects.FULL
	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_PANES
	_preview.play_effect()
	assert_false(_preview._strip.visible, "panes-only has no sidebar strip")
	assert_true(_sample().effect_surface().wants_backdrop())

	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_BOTH
	_preview.play_effect()
	assert_true(_preview._strip.visible)
	assert_true(_preview._strip_effect.wants_backdrop())

	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_SIDEBAR
	_preview.play_effect()
	assert_true(_preview._strip.visible)
	assert_false(_sample().effect_surface().wants_backdrop(),
		"sidebar-only leaves the pane's ground plain")

## GUI-233: the strip stands in for the sidebar's text on the user's sidebar
## colour, so its bars follow the same derived ink instead of the theme's muted
## ink that washes out on a light sidebar under dark chrome.
func test_the_strip_bars_take_the_sidebar_derived_ink():
	SettingsManager.cfg_effect = "crt"
	SettingsManager.cfg_effect_intensity = UiEffects.FULL
	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_BOTH
	SettingsManager.cfg_sidebar_bg = Color("d6d7dd")
	_preview.refresh()
	assert_eq(_preview._strip_bars.size(), 3, "the preview draws three sample bars")
	if _preview._strip_bars.is_empty():
		return
	var ink := UiPalette.readable_ink(Color("d6d7dd"))
	assert_eq((_preview._strip_bars[0] as ColorRect).color, ink,
		"the sidebar strip bars use the sidebar's derived ink")
	assert_gte(UiTokens.contrast_ratio(ink, Color("d6d7dd")), 4.5,
		"the derived strip ink clears the pair minimum on the sidebar ground")

func test_a_cue_test_is_rate_limited_like_a_concept_fire():
	assert_true(_preview.play_cue("tint", "DANGER"), "the first cue starts")
	var cue := _sample().cue_layer()
	assert_eq(cue._cue_shape, "tint")
	assert_eq(cue._cue_tone, "DANGER")
	assert_false(_preview.play_cue("tint", "DANGER"),
		"the second inside 334 ms is dropped")
	await wait_seconds(1.0)
	assert_true(_preview.play_cue("edge_sweep", "WARNING"),
		"the gate reopens after 334 ms")
	assert_eq(cue._cue_shape, "edge_sweep")
	assert_eq(cue._cue_tone, "WARNING")

func test_the_preview_names_the_effect_the_scope_and_the_rate():
	SettingsManager.cfg_effect = "aurora"
	SettingsManager.cfg_effect_intensity = UiEffects.FULL
	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_BOTH
	_preview.play_effect()
	var caption := _preview.caption_text()
	assert_string_contains(caption, "Aurora")
	assert_string_contains(caption, "Full")
	assert_string_contains(caption, "30 Hz")
	assert_string_contains(caption, "Panes and sidebar")
	var sample := _sample()
	if sample != null:
		assert_string_contains(sample.accessibility_name, "Aurora")
		assert_string_contains(sample.accessibility_name, "Panes and sidebar")

func test_the_preview_plays_every_ambient_entry():
	SettingsManager.cfg_effect_intensity = UiEffects.FULL
	SettingsManager.cfg_effect_scope = UiEffects.SCOPE_PANES
	for id in UiEffects.AMBIENT_IDS:
		SettingsManager.cfg_effect = id
		_preview.play_effect()
		var effect := _sample().effect_surface()
		var entry: Dictionary = UiEffects.AMBIENT[id]
		assert_true(effect.wants_backdrop(), "%s paints a backdrop" % id)
		assert_eq(effect.active_shader(), entry["shader"],
			"%s plays the table's shader" % id)
		assert_eq(effect.uses_buffer(), bool(entry["animated"]),
			"%s's buffer path matches its animated flag" % id)

# ── Pins and pause ─────────────────────────────────────────────────────

func test_pin_motion_holds_a_fraction():
	SettingsManager.cfg_motion = UiMotion.FULL
	SettingsManager.cfg_pane_animation = {"create": "fade"}
	_preview.play_motion("create")
	_preview.pin_motion(0.5)
	assert_eq(_preview._transitions.playing(), 1,
		"a pinned transition is still the playing entry")
	var sample := _sample()
	if sample != null:
		assert_gt(sample.modulate.a, 0.05, "the pinned fade is past the start")
		assert_lt(sample.modulate.a, 0.95, "and before the end")

func test_pin_effect_stops_the_clock():
	SettingsManager.cfg_effect = "grain"
	SettingsManager.cfg_effect_intensity = UiEffects.FULL
	_preview.play_effect()
	var clock := _effect_clock()
	assert_not_null(clock, "grain owns the 30 Hz clock")
	if clock == null:
		return
	_preview.pin_effect()
	assert_true(clock.is_stopped(), "a pinned effect renders one frame and stops")

func test_pin_effect_with_a_cue_draws_the_cue_final_frame():
	assert_true(_preview.play_cue("tint", "DANGER"))
	_preview.pin_effect("tint", "DANGER")
	var cue := _sample().cue_layer()
	assert_almost_eq(float(cue.get("_cue_alpha")),
		PaneEffects.TINT_PEAK_ALPHA, 0.001,
		"the pinned cue is the table's peak so a capture repeats")
	assert_eq(str(cue.get("_cue_tone")), "DANGER",
		"the pinned cue keeps the rule's tone")

func test_pause_finishes_transitions_and_freezes_the_effect_clock():
	SettingsManager.cfg_motion = UiMotion.FULL
	SettingsManager.cfg_pane_animation = {"create": "pop"}
	SettingsManager.cfg_effect = "grain"
	SettingsManager.cfg_effect_intensity = UiEffects.FULL
	_preview.play_effect()
	_preview.play_motion("create")
	assert_eq(_preview._transitions.playing(), 1)
	var clock := _effect_clock()
	_preview.pause()
	assert_eq(_preview._transitions.playing(), 0, "pause snaps every tween")
	if clock != null:
		assert_true(clock.is_stopped(), "pause freezes the effect clock")

# ── Graph sample (GUI-193) ─────────────────────────────────────────────

func test_graph_sample_shows_a_static_fixture_graph():
	_preview.show_graph_sample()
	await wait_frames(3)
	var graph := _preview._graph
	assert_not_null(graph, "the Performance preview builds the real graph view")
	assert_true(graph.visible, "the fixture map fills the stage")
	assert_false(_preview._sample_a.visible, "the Appearance mocks yield the slot")
	assert_true(graph.is_settled(),
		"a fresh map settles at build: no simulation loop, so captures repeat")
	assert_true(_preview.caption_text().contains("scale 100 %"), _preview.caption_text())
	assert_eq(str(graph.accessibility_name), _preview.caption_text(),
		"the sample's accessible name is the caption the reader announces")

func test_the_graph_sample_pins_through_a_focus_steal():
	# GUI-236: the preview's embedded VaultGraph3D is the sibling view a
	# capture photographs; pin_view keeps its SubViewport renderable through a
	# desktop focus steal and unpinning hands the pause back.
	_preview.show_graph_sample()
	await wait_frames(3)
	var graph := _preview._graph
	assert_not_null(graph, "the Performance preview builds the real graph view")
	if graph == null:
		return
	graph.pin_view()
	graph.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	assert_ne(graph._viewport.render_target_update_mode, SubViewport.UPDATE_DISABLED,
		"the pinned preview sample keeps its render alive through a focus steal")
	graph.unpin_view()
	assert_eq(graph._viewport.render_target_update_mode, SubViewport.UPDATE_DISABLED,
		"unpinning hands the focus-out pause back to production behavior")

func test_graph_caption_follows_the_store():
	_preview.show_graph_sample()
	SettingsManager.cfg_graph_scale = 75
	SettingsManager.cfg_graph_msaa = 2
	_preview.refresh_graph_caption()
	var text := _preview.caption_text()
	assert_true(text.contains("75 %"), text)
	assert_true(text.contains("4×"), text)
	SettingsManager.cfg_graph_scale = 100
	SettingsManager.cfg_graph_msaa = 1

func test_refresh_hides_the_graph_and_pauses_it():
	_preview.show_graph_sample()
	await wait_frames(1)
	var graph := _preview._graph
	_preview.refresh()
	await wait_frames(2)
	assert_false(graph.visible, "returning to Appearance hides the map")
	assert_true(_preview._sample_a.visible, "and puts the mock back in the slot")
	assert_true(graph._hidden_paused,
		"the visibility pause takes over: a closed section pays nothing per frame")
