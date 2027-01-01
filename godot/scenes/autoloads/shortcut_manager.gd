extends Node

## Actions that keep firing while a workspace overlay owns the keyboard: the
## window actions (the palette and sidebar toggles and fullscreen) and nothing
## that changes the workspace the overlay is configuring.
var _survives_overlay: Dictionary = {}

## Whether an overlay owns the keyboard. `Workspace` injects its focus
## coordinator's `_keyboard_overlay()` - the one predicate - and a bare manager (the autoload
## before a workspace exists, a unit test) answers false.
var overlay_owns_keyboard: Callable = func() -> bool: return false

var _actions: Dictionary = {}

func _ready():
	process_mode = Node.PROCESS_MODE_ALWAYS
	# Pane-local chords: the terminal's handler owns the behaviour and the
	# registry owns the spelling, so a surface that names a chord (Settings >
	# About, a sidebar tooltip) cannot drift from the binding that works.
	declare("term:search", "Ctrl+Shift+F")
	declare("term:copy", "Ctrl+Shift+C")
	declare("term:paste", "Ctrl+Shift+V")

## Wire an action to the chord that fires it. `survives_overlay` is only for an
## action that acts on the window itself (the palette and sidebar toggles and
## fullscreen): every other chord is refused while an overlay owns the keyboard,
## so a spawn or a reset cannot land behind an open panel.
func register(action_name: String, default_bind: String, callback: Callable, survives_overlay := false):
	if not InputMap.has_action(action_name):
		InputMap.add_action(action_name)
		var event = _parse_bind(default_bind)
		if event:
			InputMap.action_add_event(action_name, event)
	_actions[action_name] = callback
	_survives_overlay[action_name] = survives_overlay

## Bind a chord in the InputMap without a workspace callback: a pane-local chord
## (the terminal's copy, paste and search) that the pane's own key handler reads
## with `InputEvent.is_action`. `is_shortcut` answers only for actions that carry
## a callback, so a declared chord still reaches the pane that declares it and
## never fires a workspace action behind it.
func declare(action_name: String, default_bind: String) -> void:
	if InputMap.has_action(action_name):
		return
	InputMap.add_action(action_name)
	var event = _parse_bind(default_bind)
	if event:
		InputMap.action_add_event(action_name, event)

## The chord an action is bound to, spelled the way `register` accepts it
## ("Ctrl+Shift+W"), so a surface that names a shortcut reads the binding it
## actually has. "" when the action is not registered or carries no key event.
func chord(action_name: String) -> String:
	if not InputMap.has_action(action_name):
		return ""
	for ev in InputMap.action_get_events(action_name):
		if ev is InputEventKey:
			return format_chord(ev)
	return ""

## One key event as a chord string: modifiers in the order `register`'s own
## literals use, then the key. Pure, so the parser/formatter pair is testable
## without an InputMap.
static func format_chord(ev: InputEventKey) -> String:
	var parts: Array[String] = []
	if ev.ctrl_pressed:
		parts.append("Ctrl")
	if ev.shift_pressed:
		parts.append("Shift")
	if ev.alt_pressed:
		parts.append("Alt")
	parts.append(OS.get_keycode_string(ev.keycode))
	return "+".join(parts)

func _parse_bind(bind_str: String) -> InputEventKey:
	if bind_str.strip_edges() == "":
		return null
	var parts = bind_str.split("+")
	var ev = InputEventKey.new()
	for p in parts:
		p = p.strip_edges().to_upper()
		if p == "CTRL": ev.ctrl_pressed = true
		elif p == "SHIFT": ev.shift_pressed = true
		elif p == "ALT": ev.alt_pressed = true
		else:
			var kc = OS.find_keycode_from_string(p)
			if kc == 0:
				push_error("Unknown keycode: ", p)
			ev.keycode = kc
	return ev

## Whether `event` is a chord a **callback** action owns. A declared action
## (`declare`) is deliberately not a shortcut here: it belongs to the pane that
## reads it, so the terminal is offered the key before the workspace refuses it.
## Exact modifiers only; echoed repeats and releases are still claimed here so a
## held chord is withheld from panes while `_unhandled_input` ignores repeats.
func is_shortcut(event: InputEvent) -> bool:
	if not event is InputEventKey: return false
	for action in _actions.keys():
		# is_action(action, exact_match): true keeps modifier variants out.
		if event.is_action(action, true):
			return true
	return false

func _unhandled_input(event):
	if not event is InputEventKey or not event.pressed: return
	for action in _actions.keys():
		# is_action_pressed(action, allow_echo, exact_match): no repeats, exact
		# modifiers only.
		if event.is_action_pressed(action, false, true):
			if not bool(_survives_overlay.get(action, false)) and _overlay_owns_keyboard():
				# Refused on purpose, and consumed: a chord typed into an open
				# panel must not land behind it as an action or as a keystroke.
				get_viewport().set_input_as_handled()
				return
			_actions[action].call()
			get_viewport().set_input_as_handled()
			return

## `overlay_owns_keyboard`, safe against a workspace that has already been freed
## (a test's workspace, or a shutting-down tree).
func _overlay_owns_keyboard() -> bool:
	return overlay_owns_keyboard.is_valid() and bool(overlay_owns_keyboard.call())
