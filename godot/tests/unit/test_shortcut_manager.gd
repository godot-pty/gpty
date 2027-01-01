extends GutTest
# ShortcutManager's chord spelling — the pair the palette prints.
#
# The formatter must mirror the parser `register` accepts, or a surface shows a
# chord that names no binding. Pure round trip; no InputMap mutation, so the
# suite's global input state is left alone.

func test_a_chord_round_trips_through_the_parser_and_the_formatter():
	for literal in ["Ctrl+Shift+W", "Ctrl+P", "F11", "Ctrl+Alt+Y"]:
		assert_eq(ShortcutManager.format_chord(ShortcutManager._parse_bind(literal)), literal,
			"'%s' survives the round trip" % literal)

func test_an_unregistered_action_has_no_chord():
	assert_eq(ShortcutManager.chord("app:does_not_exist"), "",
		"an unknown action names no shortcut instead of erroring")

func test_modifier_order_is_the_literal_order():
	assert_eq(ShortcutManager.format_chord(ShortcutManager._parse_bind("Shift+Ctrl+P")),
		"Ctrl+Shift+P",
		"the spelling is stable regardless of how the literal ordered its modifiers")


# ── Declared chords (the terminal's own keys) ──────────────────────────

func test_a_declared_chord_is_spelled_but_is_not_a_workspace_shortcut():
	# The terminal's chords live here so a surface can print them, while the
	# terminal's own handler stays the one that acts on them: `is_shortcut` is
	# the workspace's gate, and answering true would consume the key before the
	# pane sees it.
	assert_eq(ShortcutManager.chord("term:copy"), "Ctrl+Shift+C",
		"the declared chord is what Settings > Shortcuts prints")
	var ev := ShortcutManager._parse_bind(ShortcutManager.chord("term:copy"))
	ev.pressed = true
	assert_false(ShortcutManager.is_shortcut(ev),
		"a pane-local chord must reach the pane, not a workspace action")


func test_a_registered_action_is_a_workspace_shortcut_and_is_not_after_erasing():
	var action := "test:registry_probe"
	ShortcutManager.register(action, "Ctrl+Alt+F12", func(): pass)
	var ev := ShortcutManager._parse_bind("Ctrl+Alt+F12")
	ev.pressed = true
	assert_eq(ShortcutManager.chord(action), "Ctrl+Alt+F12")
	assert_true(ShortcutManager.is_shortcut(ev),
		"a callback action is what the workspace's gate claims")
	# Leave the process InputMap and the registry as they were: a stray
	# Ctrl+Alt+F12 in a later suite must not fire this test's lambda.
	ShortcutManager._actions.erase(action)
	ShortcutManager._survives_overlay.erase(action)
	InputMap.erase_action(action)
	assert_false(ShortcutManager.is_shortcut(ev), "and none once it is gone")


# ── Matcher flags: exact modifiers, no echo ────────────────────────────
#
# `InputEvent.is_action(action, exact_match)` and
# `InputEvent.is_action_pressed(action, allow_echo, exact_match)` take their
# booleans in different slots; a swap silently turns exact matching off and
# echo on. These tests pin both call sites: modifier variants are not a chord,
# and an echoed repeat does not fire the callback.

const _PROBE_ACTION := "test:matcher_probe"
var _fired := 0

func after_each():
	ShortcutManager._actions.erase(_PROBE_ACTION)
	ShortcutManager._survives_overlay.erase(_PROBE_ACTION)
	if InputMap.has_action(_PROBE_ACTION):
		InputMap.erase_action(_PROBE_ACTION)

func _register_probe():
	_fired = 0
	ShortcutManager.register(_PROBE_ACTION, "Ctrl+Alt+F12", func(): _fired += 1)

func _probe_event() -> InputEventKey:
	var ev := ShortcutManager._parse_bind("Ctrl+Alt+F12")
	ev.pressed = true
	return ev

func test_the_exact_chord_is_a_shortcut_and_fires_once():
	_register_probe()
	var ev := _probe_event()
	assert_true(ShortcutManager.is_shortcut(ev), "the exact chord belongs to the workspace")
	ShortcutManager._unhandled_input(ev)
	assert_eq(_fired, 1, "the exact chord fires its callback")

func test_an_echoed_repeat_is_claimed_but_does_not_fire():
	_register_probe()
	var ev := _probe_event()
	ev.echo = true
	assert_true(ShortcutManager.is_shortcut(ev), "a held chord is still withheld from panes")
	ShortcutManager._unhandled_input(ev)
	assert_eq(_fired, 0, "a key repeat must not fire the shortcut again")

func test_modifier_variants_neither_match_nor_fire():
	_register_probe()
	var extra := _probe_event()
	extra.shift_pressed = true
	assert_false(ShortcutManager.is_shortcut(extra),
		"Ctrl+Shift+Alt+F12 is not the Ctrl+Alt+F12 chord")
	ShortcutManager._unhandled_input(extra)
	var missing := _probe_event()
	missing.alt_pressed = false
	assert_false(ShortcutManager.is_shortcut(missing), "Ctrl+F12 is not the Ctrl+Alt+F12 chord")
	ShortcutManager._unhandled_input(missing)
	assert_eq(_fired, 0, "no modifier variant may fire the action")
