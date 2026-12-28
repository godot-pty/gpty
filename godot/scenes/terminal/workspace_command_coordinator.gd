class_name WorkspaceCommandCoordinator
extends RefCounted
# Command authority for GUI-157: palette lifecycle, built-in command dispatch
# and saved-command target/refusal/delivery. Constructed before `_ready()` with
# explicit collaborators and a weak host; no autoload or tree work in `_init`.

## The three reasons a saved command has nowhere to go. One wording each: the
## palette shows the refused rows' tooltip from these same strings, so a hint
## and the toast that follows it cannot disagree.
const SAVED_NO_PANE := "Saved commands go to a terminal pane, and no pane is active"
const SAVED_NOT_TERMINAL := "Saved commands go to the active terminal pane, and the active pane is not a terminal"
const SAVED_MINIMIZED := "Saved commands go to the active terminal pane, and it is minimized"

var session: WorkspaceSession
var pane_lifecycle: WorkspacePaneLifecycle
var focus: WorkspaceFocusCoordinator
var tab_coordinator: WorkspaceTabCoordinator
var _host_ref: WeakRef
## The single palette instance, created lazily on the first toggle.
var _palette: CommandPalette = null

func _init(
		session_ref: WorkspaceSession,
		pane_lifecycle_ref: WorkspacePaneLifecycle,
		focus_ref: WorkspaceFocusCoordinator,
		tab_ref: WorkspaceTabCoordinator,
		host: Node,
) -> void:
	session = session_ref
	pane_lifecycle = pane_lifecycle_ref
	focus = focus_ref
	tab_coordinator = tab_ref
	_host_ref = weakref(host) if host != null else null

func _host() -> Node:
	if _host_ref == null:
		return null
	var host = _host_ref.get_ref()
	return host if host is Node and is_instance_valid(host) else null

## First toggle lazily creates the palette hidden, then opens it. `move_child`
## keeps it topmost for input picking (z_index is rendering-only).
func toggle_palette() -> void:
	var host := _host()
	if host == null:
		return
	if _palette == null:
		_palette = CommandPalette.new()
		_palette.name = "Palette"
		_palette.z_index = 100
		host.add_child(_palette)
		_palette.visible = false  # start hidden — the first toggle must OPEN it
		# Full rect: the palette centres its own card, so the workspace never
		# positions it (a centre preset here ran while the size was zero, which
		# put the card's top-left on the workspace centre).
		_palette.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_palette.command_chosen.connect(_execute_command)
		_palette.keyboard_released.connect(
			focus._on_overlay_keyboard_released.bind(_palette))
	if _palette.visible:
		_palette.close()
		return
	host.move_child(_palette, -1)
	# The palette reaches no store: the user's own commands and whether they
	# have anywhere to go are read here, on every open.
	_palette.set_saved_commands(SavedCommandStore.all(), saved_command_refusal())
	_palette.open()

## Dispatch one command id from `PaletteModel`; saved commands carry their name
## after `SAVED_PREFIX`. Unknown "new …" labels and unknown ids are no-ops.
func _execute_command(cmd: String):
	if cmd.begins_with(PaletteModel.SAVED_PREFIX):
		run_saved_command(cmd.substr(PaletteModel.SAVED_PREFIX.length()))
		return
	if cmd.begins_with("new "):
		var type_label = cmd.substr(4).strip_edges()
		for key in PaneTypes.ALL:
			if PaneTypes.ALL[key]["name"].to_lower() == type_label:
				pane_lifecycle.spawn_pane(key)
				return
		return
	match cmd:
		"close active": pane_lifecycle.kill_last()
		"settings": focus._toggle_settings()
		"shortcuts": focus._open_shortcuts_settings()
		"save command": focus._open_commands_settings()
		"close all": pane_lifecycle.reset()
		"save": tab_coordinator.save_to_store()
		"load": tab_coordinator.restore()

## A saved command (`user://commands.json`) is typed into the ACTIVE terminal
## pane and nowhere else: the text is the user's own words for the shell they
## are looking at, so it is never routed to another pane and never expanded.
## The palette asks `saved_command_refusal` before it opens and this asks again
## before it writes — one refusal, two readers.
func run_saved_command(name: String) -> void:
	var entry := SavedCommandStore.find(name)
	if entry.is_empty():
		ToastManager.warn("The saved command '%s' no longer exists" % name)
		return
	var body := saved_command_target()
	if body == null:
		ToastManager.warn(saved_command_refusal())
		return
	deliver_saved_command(body, entry)

## `run` writes a line (Enter included); an insert writes the bytes only, so
## the command is at the prompt, unexecuted, for the user to read and edit.
func deliver_saved_command(body: TerminalPane, entry: Dictionary) -> void:
	var text := str(entry.get("command", ""))
	if bool(entry.get("run", false)):
		body._send_line_to_term(text)
	else:
		body._send_to_term(text)
	# The command is about to appear at the prompt: a scrolled-back pane would
	# hide the only feedback an insert gets.
	body._snap_to_bottom()

## The pane a saved command may be written to, or null when there is none.
func saved_command_target() -> TerminalPane:
	if saved_command_refusal() != "":
		return null
	return session.tm.last_body as TerminalPane

## Why no pane can take a saved command right now, or "".
func saved_command_refusal() -> String:
	var body: Control = session.tm.last_body
	if body == null or not is_instance_valid(body):
		return SAVED_NO_PANE
	if not (body is TerminalPane):
		return SAVED_NOT_TERMINAL
	if not body.is_visible_in_tree():
		return SAVED_MINIMIZED
	return ""
