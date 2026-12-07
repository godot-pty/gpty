extends GutTest
# Status bar — version must appear in the right label as the rightmost entry.

var _bar: StatusBar

func before_each():
	MockAutoloads.setup()
	_bar = StatusBar.new()
	add_child_autofree(_bar)
	await get_tree().process_frame

func after_each():
	MockAutoloads.teardown()

# ── version in right label ─────────────────────────────────────────────

func test_right_label_contains_app_version():
	var expected := GptyTerminal.get_app_version()
	assert_string_contains(
		_bar._right_label.text,
		expected,
		"Right label must contain the live version from get_app_version()"
	)

func test_version_is_rightmost_segment():
	# The version segment must be the last pipe-delimited token.
	var parts := _bar._right_label.text.split("  |  ")
	assert_true(parts.size() >= 1, "Right label must have at least one segment")
	var last := parts[parts.size() - 1]
	assert_true(
		last.begins_with("v"),
		"Rightmost segment must begin with 'v' (got '%s')" % last
	)
	assert_string_contains(last, GptyTerminal.get_app_version())

func test_clock_sits_left_of_version_with_no_window_mode_segment():
	_bar.set_fps(60)
	var parts := _bar._right_label.text.split("  |  ")
	assert_eq(parts.size(), 3, "Right label must be exactly FPS | clock | version")
	var re := RegEx.new()
	re.compile("^\\d\\d:\\d\\d:\\d\\d$")
	assert_not_null(
		re.search(parts[1]),
		"Second segment must be the clock (got '%s')" % parts[1]
	)
	assert_true(
		parts[2].begins_with("v"),
		"Clock must immediately precede the version (got '%s')" % parts[2]
	)

func test_right_label_carries_no_ms_readout():
	# The pane's fetch/draw timings moved out of the bar; they belong to the
	# diagnostics pane, so nothing here may print a `ms` figure again.
	_bar.set_fps(60)
	for part in _bar._right_label.text.split("  |  "):
		assert_false(
			part.contains("ms"),
			"Right label segment must not carry a millisecond readout (got '%s')" % part
		)

func test_pane_label_starts_at_left_edge():
	# Restoring the original offset — pane info should not be displaced.
	assert_eq(_bar._pane_label.offset_left, 8.0)

func test_a_renderer_note_rides_with_the_fps_segment():
	_bar.set_render_note("software")
	_bar.set_fps(80)
	var parts := _bar._right_label.text.split("  |  ")
	assert_eq(parts.size(), 3, "the note must not add a segment")
	assert_eq(parts[0], "80 FPS · software")
	assert_true(parts[2].begins_with("v"), "the version stays rightmost")

func test_a_renderer_note_set_after_the_fps_updates_it():
	_bar.set_fps(80)
	_bar.set_render_note("software")
	assert_string_contains(_bar._right_label.text, "80 FPS · software")
	_bar.set_render_note("")
	assert_false(_bar._right_label.text.contains("software"),
		"an empty note clears the marker")

func test_hiding_the_fps_segment_drops_it_and_its_note():
	# The Performance row's "FPS in the status bar" (GUI-189): the segment and
	# the software note ride together, the clock and version stay.
	_bar.set_render_note("software")
	_bar.set_fps(80)
	_bar.set_fps_visible(false)
	var parts := _bar._right_label.text.split("  |  ")
	assert_eq(parts.size(), 2, "FPS and its note leave as one unit")
	assert_false(_bar._right_label.text.contains("software"))
	var re := RegEx.new()
	re.compile("^\\d\\d:\\d\\d:\\d\\d$")
	assert_not_null(re.search(parts[0]), "the clock is now the left segment")
	assert_true(parts[1].begins_with("v"), "the version stays rightmost")

func test_showing_the_fps_segment_restores_the_last_value():
	_bar.set_fps(80)
	_bar.set_fps_visible(false)
	_bar.set_fps_visible(true)
	assert_string_contains(_bar._right_label.text, "80 FPS",
		"hiding does not lose the sample")

func test_hiding_the_segment_keeps_the_clock_timer_running():
	# The switch is a customization, not a power lever: the 1 Hz clock timer
	# keeps ticking whether or not the FPS is on screen.
	var timer: Timer = _bar.get_node("ClockTimer")
	assert_eq(timer.wait_time, 1.0)
	_bar.set_fps_visible(false)
	assert_true(timer.is_stopped() == false, "the clock survives a hidden FPS segment")
