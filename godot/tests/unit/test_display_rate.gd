extends GutTest
# DisplayRate's seam contract (GUI-191, bounds guard GUI-232): the window's
# screen and its rate resolve through one pair of replaceable callables, and
# an index the platform does not answer with is "no rate", never an engine
# error - Wayland logs `Index p_screen is out of bounds` per read otherwise.

func test_rate_for_answers_zero_outside_the_screen_list():
	# The default seam is the shipped guard: an index past the count (or a
	# negative one) returns the unknown-rate value without touching the
	# display server, so the watch keeps its last resolution.
	assert_eq(DisplayRate.rate_for(99), 0.0,
		"an out-of-range screen answers no rate, quietly")
	assert_eq(DisplayRate.rate_for(-1), 0.0)

func test_follow_hz_falls_back_on_an_unknown_screen():
	var saved := DisplayRate.window_screen
	var saved_hz := DisplayRate.screen_hz
	DisplayRate.window_screen = func() -> int: return 3
	DisplayRate.screen_hz = func(_s: int) -> float: return 0.0
	assert_eq(DisplayRate.follow_hz(), DisplayRate.FALLBACK_HZ,
		"a no-rate answer runs panes at the documented fallback")
	DisplayRate.window_screen = saved
	DisplayRate.screen_hz = saved_hz

func test_default_seam_uses_the_live_screen_count():
	# Headless reports a screen count; rate_for(0) must not error either way
	# (the guard reads the same DisplayServer the engine would).
	var count := DisplayServer.get_screen_count()
	assert_true(DisplayRate.rate_for(count) == 0.0,
		"one past the live count is out of bounds by definition")
