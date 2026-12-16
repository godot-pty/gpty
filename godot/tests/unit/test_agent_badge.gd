extends GutTest
# AgentBadge — the title bar's agent-state badge. The badge exists so a state
# is readable with the hue removed, so what is asserted here is the silhouette
# contract (`working` is a closed band with one notch, not the font's thin arc
# that measured at half its siblings' ink) and the two paths a user who cannot
# see the shape at all depends on: the pointer's tooltip and the reader's name.
# The state table's own contents (four shapes, three glyphs, roles, labels) are
# asserted once, in the integration test, so nothing is pinned twice.

func before_each():
	# The badge reads the live Motion setting; a developer's own store must not
	# decide whether these assertions see frames.
	SettingsManager.cfg_motion = UiMotion.SUBTLE

func after_each():
	SettingsManager.cfg_motion = UiMotion.SUBTLE


# ── Silhouette ─────────────────────────────────────────────────────────

func test_the_working_ring_is_a_closed_band_with_one_notch():
	var span := AgentBadge.ring_angles(0.0)
	assert_almost_eq(span.y - span.x, TAU - AgentBadge.RING_GAP, 0.001,
		"the band spans the whole circle but the notch")
	assert_lt(AgentBadge.RING_GAP, TAU / 3.0,
		"the gap is a notch, not half a ring: the open arc read as a smudge at badge size")

func test_the_notch_advances_with_the_animation_phase():
	assert_almost_eq(AgentBadge.ring_angles(0.4).x - AgentBadge.ring_angles(0.0).x, 0.4,
		0.0001, "the notch travels the phase it is given")

func test_only_the_two_animated_states_tick():
	assert_true(AgentBadge.animated("working"), "the working notch turns")
	assert_true(AgentBadge.animated("needs-attention"), "the attention triangle pulses")
	for state in ["completed", "failed", ""]:
		assert_false(AgentBadge.animated(state), "%s is a still silhouette" % state)


# ── The contrast plate ─────────────────────────────────────────────────

## The badge's tint is graded against `SURFACE_RAISED`; the title bar is a
## user-chosen colour behind it. The plate makes the graded backdrop the one
## the user actually sees, whatever the bar is.
func test_the_badge_paints_its_own_contrast_plate():
	assert_eq(AgentBadge.PLATE_ROLE, "SURFACE_RAISED")
	var badge := AgentBadge.new()
	add_child_autofree(badge)
	badge.size = Vector2(22, 26)
	assert_eq(badge.plate_rect(), Rect2(Vector2(0, 4), AgentBadge.SIZE),
		"the plate is the badge's 22x18 centre, not the stretched box")
	var before := SettingsManager.cfg_title_bar_bg
	for bar in [Color("d6d7dd"), Color("6b7280")]:
		SettingsManager.cfg_title_bar_bg = bar
		assert_eq(UiPalette.active().color(AgentBadge.PLATE_ROLE), UiPalette.active().SURFACE_RAISED,
			"the plate is the palette surface, independent of the title bar")
	SettingsManager.cfg_title_bar_bg = before

func test_every_state_tint_is_graded_on_the_plate():
	for state in AgentBadge.STATES:
		var role := str(AgentBadge.STATES[state]["role"])
		var found := false
		for pair in UiPalette.CONTRAST_PAIRS:
			if pair[0] == role and pair[1] == AgentBadge.PLATE_ROLE:
				found = true
		assert_true(found, "%s must be graded against %s" % [role, AgentBadge.PLATE_ROLE])

func test_every_badge_state_resolves_a_visible_agent_colour():
	for state in AgentBadge.STATES:
		var colour: Color = SettingsManager.agent_state_color(state)
		assert_true(colour.a > 0.0,
			"%s must resolve in agent_state_color to a non-transparent colour" % state)


## The pulse is a plate scale (GUI-213): the ink stays at full alpha, so the
## state's contrast against the plate is the graded pair at every phase, and the
## pinned phase-0 frame is unchanged.
func test_the_attention_ink_stays_opaque_and_graded():
	# Defaults are the palette's four roles; apply_appearance carries them with
	# the mode, and tint reads the user colour the way the palette blocks do.
	SettingsManager.cfg_appearance_mode = SettingsManager.APPEARANCE_DARK
	SettingsManager.apply_appearance()
	SettingsManager.cfg_agent_working = UiPalette.dark().ACCENT
	SettingsManager.cfg_agent_attention = UiPalette.dark().WARNING
	SettingsManager.cfg_agent_completed = UiPalette.dark().SUCCESS
	SettingsManager.cfg_agent_failed = UiPalette.dark().DANGER
	for mode in [SettingsManager.APPEARANCE_DARK, SettingsManager.APPEARANCE_LIGHT]:
		SettingsManager.cfg_appearance_mode = mode
		SettingsManager.apply_appearance()
		var plate := UiPalette.active().SURFACE_RAISED
		for state in AgentBadge.STATES:
			for phase in [0.0, 0.25, 0.5, 0.75, 1.0]:
				var colour := AgentBadge.tint(state, phase)
				assert_eq(colour.a, 1.0,
					"%s at phase %s keeps opaque ink" % [state, phase])
				assert_gte(UiTokens.contrast_ratio(colour, plate), 4.5,
					"%s at phase %s clears 4.5:1 on the plate (%s)"
					% [state, phase, UiTokens.contrast_ratio(colour, plate)])
	SettingsManager.cfg_appearance_mode = SettingsManager.APPEARANCE_DARK
	SettingsManager.apply_appearance()

func test_a_picked_agent_colour_recolours_the_badge_ink():
	for pair in [
		["working", "agent_working"],
		["needs-attention", "agent_attention"],
		["completed", "agent_completed"],
		["failed", "agent_failed"],
	]:
		var key: String = "cfg_" + pair[1]
		var before: Color = SettingsManager.get(key)
		SettingsManager.set(key, Color(0.8, 0.1, 0.2, 0.4))
		assert_eq(AgentBadge.tint(pair[0], 0.0), Color(0.8, 0.1, 0.2, 1.0),
			"%s takes the picked RGB and keeps opaque ink" % pair[0])
		SettingsManager.set(key, before)

func test_the_pulse_moves_the_plate_not_the_ink():
	assert_eq(AgentBadge.plate_growth(0.0), 0.0, "the frame a capture pins is the still plate")
	var crest := 0.5 / AgentBadge.PULSE_HZ
	assert_gt(AgentBadge.plate_growth(crest), 0.0, "half a period is the crest")
	assert_almost_eq(AgentBadge.plate_growth(crest), AgentBadge.PULSE_TRAVEL, 0.0001,
		"the crest is the declared travel")
	for phase in [0.0, 0.1, 0.25, 0.4, 0.5, 0.75, 1.0]:
		var growth := AgentBadge.plate_growth(phase)
		assert_between(growth, 0.0, AgentBadge.PULSE_TRAVEL,
			"phase %s stays inside the travel" % phase)
	assert_eq(AgentBadge.tint("needs-attention", 0.0),
		AgentBadge.tint("needs-attention", crest), "no phase dims the triangle")

# ── Words ──────────────────────────────────────────────────────────────

## A private-use codepoint is unreadable to a screen reader, so the state's
## words are the badge's accessible name; and a tooltip only resolves for the
## control under the pointer, which is what `mouse_filter` decides.
func test_a_state_names_itself_for_the_pointer_and_the_reader():
	var badge := AgentBadge.new()
	add_child_autofree(badge)
	badge.show_state("needs-attention")
	assert_true(badge.visible, "a declared state shows the badge")
	assert_eq(badge.state(), "needs-attention")
	assert_eq(badge.tooltip_text, "Needs attention", "the tooltip names the state")
	assert_eq(badge.accessibility_name, "Needs attention",
		"the accessible name names the state, not a codepoint")
	assert_eq(badge.accessibility_live, A11y.LIVE_POLITE,
		"a state change must reach a screen reader without focus")
	assert_ne(badge.mouse_filter, Control.MOUSE_FILTER_IGNORE,
		"a tooltip needs the badge to be the control under the pointer")
	assert_true(badge.is_processing(), "the pulse needs frames")

	badge.show_state("completed")
	assert_false(badge.is_processing(), "a still silhouette costs no frames")
	assert_eq(badge.tooltip_text, "Completed")

	badge.show_state("")
	assert_false(badge.visible, "idle hides the badge")
	assert_eq(badge.tooltip_text, "", "a hidden badge keeps no tooltip")
	assert_eq(badge.accessibility_name, "", "a hidden badge announces nothing")
	assert_false(badge.is_processing(), "a hidden badge costs no frames")


# ── The Motion setting ─────────────────────────────────────────────────

## Motion Off is a promise about the screen, not about the next restart: the
## badge keeps the silhouette a capture pins (phase 0) and gives up its frames
## the moment the setting moves.
func test_motion_off_stops_the_clock_at_the_pinned_frame():
	SettingsManager.cfg_motion = UiMotion.OFF
	var badge := AgentBadge.new()
	add_child_autofree(badge)
	badge.show_state("working")
	assert_false(badge.is_processing(), "Off draws a still notch")
	assert_eq(badge._phase, 0.0, "the frame a capture pins")
	assert_true(badge.visible)

	SettingsManager.cfg_motion = UiMotion.SUBTLE
	SettingsManager.settings_changed.emit()
	assert_true(badge.is_processing(), "turning Motion back on restarts the turn")

	SettingsManager.cfg_motion = UiMotion.OFF
	SettingsManager.settings_changed.emit()
	assert_false(badge.is_processing())
	assert_eq(badge._phase, 0.0)

func test_a_backgrounded_badge_earns_no_frames():
	# GUI-191: the application-focus notifications reach the badge directly,
	# a state change in the background keeps the phase-0 silhouette, and
	# focus-in restarts the clock.
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	var badge := AgentBadge.new()
	add_child_autofree(badge)
	badge.show_state("working")
	assert_true(badge.is_processing(), "the pulse runs in the foreground")
	badge.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	assert_false(badge.is_processing(), "no frames behind another window")
	assert_eq(badge._phase, 0.0, "focus-out alone does not advance the phase")
	badge.show_state("working")
	assert_false(badge.is_processing(),
		"a background state change keeps the silhouette, not a clock")
	badge.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
	assert_true(badge.is_processing(), "focus-in resumes the animation")
