extends GutTest
# ShortcutGuide — the empty workspace's shortcut surface. The card content comes
# from the caller (the workspace passes `ShortcutCatalog` and the registry), so
# what is asserted here is the surface's own contract: every row reaches a card,
# the clickable hero keycap emits its current pane type, the one clock cycles and
# pins, and the responsive width owns the column count. The real chords are
# pinned once in the integration test, so nothing is copied into a second list
# here.

var _rows := [
	{"group": "Workspace", "label": "Command palette", "chord": "Ctrl+Shift+P"},
	{"group": "Workspace", "label": "Next workspace", "chord": "Ctrl+PageDown"},
	{"group": "Panes", "label": "Close the active pane", "chord": "Ctrl+Shift+W"},
]
var _steps := [
	{"type": "terminal", "chord": "Ctrl+Shift+N", "label": "New Terminal"},
	{"type": "code_viewer", "chord": "Ctrl+Shift+D", "label": "New Code Viewer"},
]

func before_each():
	SettingsManager.cfg_motion = UiMotion.SUBTLE

func after_each():
	SettingsManager.cfg_motion = UiMotion.SUBTLE

func _make(rows: Array, steps: Array) -> ShortcutGuide:
	var guide := ShortcutGuide.new()
	guide.theme = UiTheme.build()
	guide.configure(
		func() -> Array: return rows,
		func() -> Array: return steps)
	add_child_autofree(guide)
	return guide

func _labels(guide: ShortcutGuide) -> Array:
	var out := []
	for label in guide.find_children("*", "Label", true, false):
		out.append((label as Label).text)
	return out

# ── Cards and action ───────────────────────────────────────────────────

func test_the_atlas_lists_every_row_in_its_group():
	var guide := _make(_rows, _steps)
	await get_tree().process_frame
	assert_eq(guide.rows(), _rows, "the surface reports the rows it was given")
	var texts := _labels(guide)
	for row in _rows:
		assert_true(texts.has(str(row["chord"])), "%s is on screen" % row["chord"])
		assert_true(texts.has(str(row["label"])), "%s is on screen" % row["label"])
	assert_true(texts.has("Workspace"), "the group heading is on screen")
	assert_true(texts.has("Panes"), "every group heading is on screen")
	assert_null(guide.find_child("Title", true, false), "the surface supplies no title")
	assert_null(guide.find_child("AtlasHeading", true, false), "and no shortcut heading")
	assert_null(guide.find_child("Subtitle", true, false),
		"the guide carries no subtitle")
	assert_null(guide.find_child("PrimaryAction", true, false),
		"the hero keycap is the only action")

func test_the_hero_action_emits_the_current_steps_type():
	var guide := _make(_rows, _steps)
	await get_tree().process_frame
	watch_signals(guide)
	var hero := guide.find_child("HeroKeycap", true, false) as Button
	assert_not_null(hero, "the keycap is a button")
	assert_eq(hero.tooltip_text, "New Terminal (Ctrl+Shift+N)")
	assert_eq(hero.accessibility_name, "New Terminal")
	hero.pressed.emit()
	assert_signal_emitted_with_parameters(guide, "new_pane_requested", ["terminal"])

	guide._process(ShortcutGuide.HERO_CYCLE + 0.01)
	assert_eq(hero.tooltip_text, "New Code Viewer (Ctrl+Shift+D)",
		"the action follows the step on screen")
	hero.pressed.emit()
	assert_signal_emit_count(guide, "new_pane_requested", 2)
	assert_signal_emitted_with_parameters(guide, "new_pane_requested", ["code_viewer"], -1)

## The report was that the keycap ignores a pointer press. Every container in
## the pick path is mouse-ignore or a pass-through box. Headless has no hover,
## so a Button cannot emit `pressed` from a synthetic pointer here
## (`docs/content/docs/agents/testing.md`); what this pins is the pick path:
## both halves of a real press reach the keycap itself, not an ancestor. The
## windowed probe in the row's record proves the spawn.
func test_a_real_pointer_press_reaches_the_hero():
	var guide := _make(_rows, _steps)
	guide.size = Vector2(800, 800)
	await get_tree().process_frame
	guide.pin_animation()
	var hero := guide.find_child("HeroKeycap", true, false) as Button
	var seen: Array = []
	hero.gui_input.connect(func(event): seen.append(event))
	var at := hero.get_global_rect().get_center()
	var motion := InputEventMouseMotion.new()
	motion.position = at
	motion.global_position = at
	Input.parse_input_event(motion)
	Input.flush_buffered_events()
	await get_tree().process_frame
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = at
	press.global_position = at
	Input.parse_input_event(press)
	Input.flush_buffered_events()
	await get_tree().process_frame
	var release := press.duplicate() as InputEventMouseButton
	release.pressed = false
	Input.parse_input_event(release)
	Input.flush_buffered_events()
	await get_tree().process_frame
	assert_eq(seen.size(), 2, "the hero receives both halves of a real press")
	assert_true(seen[0] is InputEventMouseButton and seen[0].pressed,
		"the press is not swallowed by an ancestor")
	assert_true(seen[1] is InputEventMouseButton and not seen[1].pressed,
		"the release reaches the same control")

func test_configure_again_replaces_the_atlas():
	var guide := _make([{"group": "A", "label": "One", "chord": "Ctrl+1"}], [])
	await get_tree().process_frame
	assert_eq(guide.rows().size(), 1)
	var next_rows := [
		{"group": "A", "label": "Two", "chord": "Ctrl+2"},
		{"group": "A", "label": "Three", "chord": "Ctrl+3"},
	]
	guide.configure(
		func() -> Array: return next_rows,
		func() -> Array: return [])
	assert_eq(guide.rows().size(), 2, "the new provider is read")
	var texts := _labels(guide)
	assert_true(texts.has("Ctrl+2"))
	assert_false(texts.has("Ctrl+1"), "the old atlas row is freed, not hidden")

# ── The one clock ──────────────────────────────────────────────────────

func test_the_hero_cycles_and_pins():
	var guide := _make(_rows, _steps)
	await get_tree().process_frame
	guide.pin_animation()
	assert_eq(guide._step, 0, "the pin always starts at the first step")
	var chord := guide.find_child("HeroChord", true, false) as Label
	assert_eq(chord.text, "Ctrl+Shift+N", "the first step is the terminal spawn")
	guide._process(ShortcutGuide.HERO_CYCLE + 0.01)
	assert_eq(guide._step, 1, "the clock advances one step per cycle")
	assert_eq(chord.text, "Ctrl+Shift+D", "the caption and chord follow the step")
	guide.pin_animation()
	assert_eq(guide._step, 0, "a second pin returns to the first frame")

func test_the_clock_stops_when_hidden():
	var guide := _make(_rows, _steps)
	await get_tree().process_frame
	assert_true(guide.is_processing(), "a visible guide animates")
	guide.visible = false
	await get_tree().process_frame
	assert_false(guide.is_processing(), "a hidden guide costs no frames")
	guide.visible = true
	await get_tree().process_frame
	assert_true(guide.is_processing(), "showing it restarts the clock")
	guide.pin_animation()


# ── The Motion setting ─────────────────────────────────────────────────

## Off is the frame a capture pins: the first step at phase 0, no press, no
## ripple, no frames. A second guide pinned by hand must be identical.
func test_motion_off_is_the_pinned_frame():
	SettingsManager.cfg_motion = UiMotion.OFF
	var off := _make(_rows, _steps)
	await get_tree().process_frame
	assert_false(off.is_processing(), "a static guide costs no frames")
	assert_eq(off._step, 0)
	assert_eq(off._phase, 0.0)
	assert_eq(off._hero_keycap.scale, Vector2.ONE, "the keycap is at rest")
	assert_eq(off._ripple.phase, 0.0, "the ripple is on its first frame")

	SettingsManager.cfg_motion = UiMotion.SUBTLE
	var pinned := _make(_rows, _steps)
	await get_tree().process_frame
	pinned.pin_animation()
	assert_eq(pinned._step, off._step)
	assert_eq(pinned._hero_keycap.scale, off._hero_keycap.scale)
	assert_eq(pinned._ripple.phase, off._ripple.phase)

## A settings save reaches the guide without a restart, in both directions.
func test_a_motion_change_starts_or_stops_the_clock():
	SettingsManager.cfg_motion = UiMotion.OFF
	var guide := _make(_rows, _steps)
	await get_tree().process_frame
	assert_false(guide.is_processing())

	SettingsManager.cfg_motion = UiMotion.SUBTLE
	SettingsManager.settings_changed.emit()
	assert_true(guide.is_processing(), "turning Motion on restarts the clock")
	assert_eq(guide._step, 0, "the demonstration restarts from its first step")

	SettingsManager.cfg_motion = UiMotion.OFF
	SettingsManager.settings_changed.emit()
	assert_false(guide.is_processing(), "and Off stops it again")
	assert_eq(guide._phase, 0.0, "frozen at the pinned frame")


# ── The typewriter ─────────────────────────────────────────────────────

func test_each_step_types_in_and_completes():
	var guide := _make(_rows, _steps)
	await get_tree().process_frame
	var chord := guide.find_child("HeroChord", true, false) as Label
	var caption := guide.find_child("HeroCaption", true, false) as Label
	assert_lt(chord.visible_characters, chord.text.length(),
		"a step does not appear all at once")
	assert_ne(chord.visible_characters, -1)
	assert_eq(chord.text, "Ctrl+Shift+N", "the text is set in full, so nothing reflows")
	var rect := chord.get_rect()
	guide._process(ShortcutGuide.REVEAL_CEIL_S)
	assert_eq(chord.visible_characters, -1, "the deadline shows every character")
	assert_eq(caption.visible_characters, -1)
	assert_eq(chord.get_rect(), rect, "typing never moves the label")
	assert_eq(chord.text, "Ctrl+Shift+N")

func test_the_reveal_finishes_by_its_deadline():
	var guide := _make(_rows, _steps)
	await get_tree().process_frame
	var chord := guide.find_child("HeroChord", true, false) as Label
	var caption := guide.find_child("HeroCaption", true, false) as Label
	# Twelve characters at the shipped rate, under the 0.6 s ceiling.
	var span := minf(ShortcutGuide.REVEAL_CEIL_S, 12.0 / ShortcutGuide.REVEAL_CPS)
	assert_lt(span, ShortcutGuide.HERO_CYCLE, "legible before the cycle turns")
	guide._process(span)
	assert_eq(chord.visible_characters, -1)
	assert_eq(caption.visible_characters, -1)

func test_a_click_mid_reveal_spawns_exactly_once():
	var guide := _make(_rows, _steps)
	await get_tree().process_frame
	watch_signals(guide)
	var hero := guide.find_child("HeroKeycap", true, false) as Button
	var chord := guide.find_child("HeroChord", true, false) as Label
	guide._process(0.1)
	assert_ne(chord.visible_characters, -1, "the reveal is still running")
	hero.pressed.emit()
	assert_signal_emit_count(guide, "new_pane_requested", 1,
		"skipping the text must not swallow or double the spawn")
	assert_signal_emitted_with_parameters(guide, "new_pane_requested", ["terminal"])
	assert_eq(chord.visible_characters, -1, "the click completed the reveal")

func test_motion_off_shows_every_character_at_frame_zero():
	SettingsManager.cfg_motion = UiMotion.OFF
	var guide := _make(_rows, _steps)
	await get_tree().process_frame
	var chord := guide.find_child("HeroChord", true, false) as Label
	var caption := guide.find_child("HeroCaption", true, false) as Label
	assert_eq(chord.visible_characters, -1)
	assert_eq(caption.visible_characters, -1)

func test_pin_animation_completes_the_reveal():
	var guide := _make(_rows, _steps)
	await get_tree().process_frame
	var chord := guide.find_child("HeroChord", true, false) as Label
	var caption := guide.find_child("HeroCaption", true, false) as Label
	guide.pin_animation()
	assert_eq(chord.visible_characters, -1)
	assert_eq(caption.visible_characters, -1)

	guide.pin_animation(0.5)
	var half := chord.visible_characters
	assert_gt(half, 0, "the pinned frame is mid-word")
	assert_lt(half, chord.text.length())
	await get_tree().process_frame
	await get_tree().process_frame
	assert_eq(chord.visible_characters, half, "a pinned reveal does not advance")

# ── Responsive columns ────────────────────────────────────────────────

func test_fit_width_clamps_and_switches_columns():
	var guide := _make(_rows, _steps)
	await get_tree().process_frame
	guide.fit_width(800.0)
	assert_almost_eq(guide.custom_minimum_size.x, 752.0, 0.01,
		"the width allowance is the margins plus the scrollbar")
	assert_eq(guide._columns, 2, "800 px of grid holds two columns")
	guide.fit_width(560.0)
	assert_almost_eq(guide.custom_minimum_size.x, 512.0, 0.01)
	assert_eq(guide._columns, 1, "560 px falls back to one column")
	guide.fit_width(200.0)
	assert_almost_eq(guide.custom_minimum_size.x, ShortcutGuide.MIN_WIDTH, 0.01,
		"a narrow grid clamps to the floor instead of shrinking to nothing")
	assert_eq(guide._columns, 1)

func test_split_groups_balances_the_shipped_shape():
	var rows := []
	var names := ["Workspace", "New Panes", "Panes", "Keyboard Focus", "Terminal"]
	var counts := [8, 4, 4, 4, 3]
	for i in counts.size():
		for j in counts[i]:
			rows.append({"group": names[i], "label": "x", "chord": "Ctrl+X"})
	var groups := ShortcutGuide.group_rows(rows)
	assert_eq(groups.size(), 5, "the first-seen group order is kept")
	var parts := ShortcutGuide.split_groups(groups, 2)
	assert_eq(parts.size(), 2)
	var first := 0
	for group in parts[0]:
		first += (group["rows"] as Array).size()
	var second := 0
	for group in parts[1]:
		second += (group["rows"] as Array).size()
	assert_eq(first, 12, "Workspace + New Panes fill the first column")
	assert_eq(second, 11, "the rest fill the second, not a short tail")
