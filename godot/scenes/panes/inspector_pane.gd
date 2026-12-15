extends PaneBody
class_name InspectorPane
## Private, tool-free, iterative Q&A. Owns one in-memory GptyAi session.
## Does not attach to the agent conversation hosted in a terminal.

@export var backend := "omp"
## Auto-send is off by default, and a file cannot turn it on (the settings
## table marks `auto_run`, `accept_concept_captures` and `system_prompt`
## `file: false`). A capture then waits for the user until they enable it in
## the pane panel, so the first auto-send of a capture is always their choice.
@export var auto_run := false
@export var accept_concept_captures := false
@export var system_prompt := ""
@export var model := ""
## Backend == "cli": the adapter command as argv (whitespace-split,
## sanitized like shell_args — never shell-evaluated).
@export var command: Array = []

const CLI_EMPTY_HINT := "The CLI backend needs an adapter command; a session cannot open without one."

var _display: MarkdownView
var _status: Label
var _prompt: LineEdit
var _thinking_display: MarkdownView
var _thinking_card: PanelContainer
var _ai: Node
## The two scroll chevrons over the answer body.
var _scroll_hints: ScrollHints
var _session_id := ""
var _run_id := ""
var _assembled := ""
var _prompt_quote := ""
var _thinking_assembled := ""
var _pending_capture := ""
var _pending_prompt := ""
var _busy := false

func _ready():
	super._ready()

	var root = VBoxContainer.new()
	_fill_content(root)
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(root)

	_status = Label.new()
	_status.name = "Status"
	_status.text = "Inspector idle — private Q&A, not the terminal session"
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	root.add_child(_status)

	_thinking_card = UiWidgets.turn_card("Thinking")
	_thinking_card.name = "ThinkingCard"
	_thinking_card.visible = false
	_thinking_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_thinking_card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_thinking_card.size_flags_stretch_ratio = 0.4
	root.add_child(_thinking_card)

	_thinking_display = MarkdownView.new()
	_thinking_display.name = "ThinkingDisplay"
	_thinking_display.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_thinking_display.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var thinking_content := UiWidgets.card_content(_thinking_card)
	if thinking_content != null:
		thinking_content.add_child(_thinking_display)
	_thinking_display.scroll_following = true

	_display = MarkdownView.new()
	_display.name = "Display"
	_display.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_display.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(_display)
	_display.scroll_following = true

	_prompt = UiWidgets.text_field("", "Ask (private Inspector session)…")
	_prompt.text_submitted.connect(_on_prompt_submitted)
	root.add_child(_prompt)

	# The two scroll chevrons over the answer. The thinking fold and the prompt
	# keep their own behaviour; the answer is the pane's primary body.
	_scroll_hints = ScrollHints.attach(self, _display)
	_scroll_hints.bind_bar(_display.get_v_scroll_bar())

	_apply_font_sizes()

	_ai = ClassDB.instantiate("GptyAi")
	if _ai == null:
		_status.text = "GptyAi unavailable (rebuild gdext)"
		return
	_ai.name = "GptyAi"
	add_child(_ai)
	if not _ai.has_method("session_open"):
		_status.text = "Stale GDExtension — rebuild gpty-gdext and restart Godot"
		push_error("GptyAi is missing session_open; Godot is loading an old libgpty_gdext")
		_ai = null

func _exit_tree():
	# A move re-parents the wrapper and fires this too; the session and its
	# conversation survive the move.
	if backend_preserved:
		return
	_close_session()

func _recompute_cell_metrics():
	_apply_font_sizes()

func _apply_font_sizes():
	if _display:
		_display.add_theme_font_size_override("normal_font_size", font_size)
		_display.add_theme_font_size_override("mono_font_size", font_size)
	if _thinking_display:
		_thinking_display.add_theme_font_size_override("normal_font_size", font_size)
		_thinking_display.add_theme_font_size_override("mono_font_size", font_size)

func _process(_delta):
	if _ai == null or _session_id == "" or not _ai.has_method("session_poll"):
		return
	var raw = str(_ai.session_poll(JSON.stringify({
		"session_id": _session_id,
		"max_events": 128,
	})))
	if raw == "" or raw == "[]":
		return
	var events = JSON.parse_string(raw)
	if not (events is Array):
		return
	for ev in events:
		if ev is Dictionary:
			_handle_envelope(ev)

func _handle_envelope(env: Dictionary):
	if str(env.get("session_id", "")) != _session_id:
		return
	var run_id := str(env.get("run_id", ""))
	# Envelopes belong to a run, and a turn that has finished (or was aborted)
	# leaves frames in flight carrying its own run_id. _finish_turn() clears
	# _run_id, so the previous guard -- which only compared while _run_id was
	# non-empty -- let those through and appended another turn's tokens to the
	# current answer. Run-less notices (dropped events, session status) still
	# arrive because they carry no run.
	if run_id != "" and run_id != _run_id:
		return
	var event = env.get("event", {})
	if not (event is Dictionary):
		return
	match str(event.get("type", "")):
		"started":
			_status.text = "Inspecting via %s…" % str(event.get("backend", backend))
			_busy = true
		"status":
			_status.text = str(event.get("message", ""))
		"prompt":
			_prompt_quote += "\n\n> %s\n\n" % str(event.get("text", ""))
			_render_markdown(_prompt_quote + _assembled)
		"thinking":
			_append_thinking(str(event.get("text", "")))
		"answer_started":
			_status.text = "Answering…"
			if _thinking_assembled == "":
				_thinking_card.visible = false
		"delta":
			_assembled += str(event.get("text", ""))
			_render_markdown(_prompt_quote + _assembled)
		"done":
			_assembled = str(event.get("text", _assembled))
			_render_markdown(_prompt_quote + _assembled, true)
			_status.text = "Done"
			_finish_turn()
		"error":
			_status.text = "Error: %s" % str(event.get("message", "unknown"))
			_finish_turn()
		"cancelled":
			_status.text = "Cancelled"
			_finish_turn()

func _append_thinking(text: String):
	if text == "":
		return
	_thinking_assembled += text
	_thinking_display.set_markdown(_thinking_assembled)
	_thinking_card.visible = true
	_status.text = "Reasoning…"

func _reset_stream_display():
	_assembled = ""
	_prompt_quote = ""
	_thinking_assembled = ""
	_display.clear_markdown()
	_thinking_display.clear_markdown()
	_thinking_card.visible = false

func _finish_turn():
	_busy = false
	_run_id = ""
	if _pending_prompt != "":
		var next = _pending_prompt
		_pending_prompt = ""
		_start_turn(next)

func can_receive_content(_event: Dictionary = {}) -> bool:
	if not accept_concept_captures:
		return false
	if not auto_run:
		return true
	return _ai != null and _ai.has_method("session_prompt")

func receive_content(text: String, event: Dictionary = {}) -> bool:
	if not can_receive_content(event):
		return false
	_pending_capture = text
	if auto_run:
		return _start_turn(text)
	_status.text = "Capture ready — submit from the prompt box or enable auto-run"
	_render_markdown(text, true)
	return true

func _on_prompt_submitted(text: String):
	var t = text.strip_edges()
	if t == "":
		return
	_prompt.clear()
	_start_turn(t)

func _ensure_session() -> bool:
	if _ai == null or not _ai.has_method("session_open"):
		return false
	if _session_id != "":
		return true
	var raw = str(_ai.session_open(JSON.stringify({
		"backend": backend if backend != "" else "omp",
		"system_prompt": system_prompt,
		"cwd": "",
		"model": model,
		"command": command,
	})))
	var resp = JSON.parse_string(raw)
	if resp is Dictionary and bool(resp.get("ok", false)):
		_session_id = str(resp.get("session_id", ""))
		return _session_id != ""
	var err = ""
	if resp is Dictionary:
		err = str(resp.get("error", "failed to open session"))
	else:
		err = "failed to open session"
	_status.text = err
	return false

func _close_session():
	if _ai == null or _session_id == "":
		return
	var payload := JSON.stringify({"session_id": _session_id})
	if _ai.has_method("session_cancel"):
		_ai.session_cancel(payload)
	if _ai.has_method("session_close"):
		_ai.session_close(payload)
	_session_id = ""
	_run_id = ""
	_busy = false
	_pending_prompt = ""

func _start_turn(text: String) -> bool:
	if not _ensure_session():
		return false
	if _busy:
		_pending_prompt = text
		if _ai.has_method("session_cancel"):
			_ai.session_cancel(JSON.stringify({"session_id": _session_id}))
		return true
	_reset_stream_display()
	UiMotion.arrive(_display, UiMotion.ARRIVAL_MS, 0.0)
	var raw = str(_ai.session_prompt(JSON.stringify({
		"session_id": _session_id,
		"capture": text,
		"concept_name": "",
		"source_pane": pane_label,
	})))
	var resp = JSON.parse_string(raw)
	if not (resp is Dictionary) or not bool(resp.get("ok", false)):
		var err = "Failed to start Inspector turn"
		if resp is Dictionary:
			err = str(resp.get("error", err))
		_status.text = err
		_busy = false
		return false
	_run_id = str(resp.get("run_id", ""))
	_busy = true
	_status.text = "Started turn %s" % str(resp.get("turn_id", ""))
	return true

func _render_markdown(md: String, immediate := false):
	if immediate:
		_display.render_now(md)
	else:
		_display.set_markdown(md)

func _pane_type() -> String:
	return "inspector"

func _default_title() -> String:
	return "Inspector"

func _get_layout_state() -> Dictionary:
	# `system_prompt`, `auto_run` and `accept_concept_captures` are runtime
	# state, not layout state: the settings table refuses them from files
	# (`file: false`), so saving them here would only write keys the restore
	# path drops with a notice. The pane panel sets them for the live pane,
	# and `PaneInspectorStore` carries the user's own values across restarts
	# (`apply_user_state`), never a file.
	var state = super._get_layout_state()
	state.merge({
		"backend": backend,
		"model": model,
		"command": command.duplicate(),
	})
	return state

## The user's own aim, applied at attach (see `PaneBody.apply_user_state`).
## The record is keyed by the pane's public id, written only by the pane
## settings panel, so restored values always come from the user's own gesture;
## a layout or profile that names the trio is still refused by the settings
## table before this runs.
func apply_user_state():
	super.apply_user_state()
	var state := PaneInspectorStore.state_for(attachment_id)
	if state.is_empty():
		return
	system_prompt = str(state.get("system_prompt", ""))
	auto_run = state.get("auto_run", false) == true
	accept_concept_captures = state.get("accept_concept_captures", false) == true

func apply_settings(settings: Dictionary):
	# The closed table (PaneTypes) assigns every value; this override only
	# notices when the aim moved, because a change to the backend, model,
	# prompt or argv makes the open session ask the wrong thing.
	var prev_backend = backend
	var prev_model = model
	var prev_prompt = system_prompt
	var prev_command = command.duplicate()
	super.apply_settings(settings)
	if is_inside_tree() and (
		backend != prev_backend or model != prev_model or system_prompt != prev_prompt
		or command != prev_command
	):
		_close_session()

func _build_pane_settings_ui(panel: Control) -> Control:
	var v = VBoxContainer.new()
	v.add_theme_constant_override("separation", UiTokens.SPACE_MD)

	var hint = Label.new()
	hint.text = "Private Q&A. Does not follow the terminal session."
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(hint)

	var name_le = UiWidgets.text_field(pane_name, "Inspector")
	name_le.text_changed.connect(func(_s): panel._debounce_timer.start())
	_add_setting_row(v, "Name:", name_le)

	var attach_le = UiWidgets.text_field(attachment_id, "agent-inspector")
	attach_le.text_changed.connect(func(_s): panel._debounce_timer.start())
	_add_setting_row(v, "Attachment ID:", attach_le)

	var font_spin = UiWidgets.number_field(font_size, 8, 32)
	font_spin.value_changed.connect(func(_v): panel._debounce_timer.start())
	_add_setting_row(v, "Font size:", font_spin)

	v.add_child(HSeparator.new())

	var backend_rows := BackendChoice.options(_backend_roster(), backend)
	var backend_labels := PackedStringArray()
	var backend_kinds: Array = []
	for row in backend_rows:
		backend_labels.append(str(row["label"]))
		backend_kinds.append(str(row["kind"]))
	# The radio callback defers through a Dictionary: a lambda captures a local
	# by value, so it cannot see a Callable assigned after it was built.
	var backend_changed := {"fn": Callable()}
	var backend_select := UiWidgets.radio_group(backend_labels,
			maxi(0, backend_kinds.find(BackendChoice.selected_kind(backend))),
			func(_idx): backend_changed["fn"].call(_idx))
	backend_select.name = "BackendSelect"
	_add_setting_row(v, "Backend:", backend_select)

	var backend_hint = Label.new()
	backend_hint.name = "BackendHint"
	backend_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	backend_hint.theme_type_variation = UiTheme.WARNING_LABEL
	v.add_child(backend_hint)

	var model_le = UiWidgets.text_field(model, "optional model override")
	model_le.text_changed.connect(func(_s): panel._debounce_timer.start())
	_add_setting_row(v, "Model:", model_le)

	var command_le = UiWidgets.text_field(" ".join(command),
			"cli backend: adapter command (argv, no shell)")
	command_le.name = "CommandEdit"
	var command_row: HBoxContainer = _add_setting_row(v, "Command:", command_le)
	command_row.name = "CommandRow"
	var command_hint = Label.new()
	command_hint.name = "CommandHint"
	command_hint.text = CLI_EMPTY_HINT
	command_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	command_hint.theme_type_variation = UiTheme.WARNING_LABEL
	v.add_child(command_hint)
	# The field renders argv joined by spaces, which cannot represent an
	# argument that contains a space. Re-splitting it on every gather would
	# therefore fragment such an argument whenever any *other* setting was
	# edited; keep the argv and only re-parse a field the user actually changed.
	var command_text: String = command_le.text
	var command_argv: Array = command.duplicate()

	# The Command row and both hints follow the selected backend: a pane that
	# is not the cli bridge has no command to show, and a hint only speaks
	# when it has something to say (a missing program, an unknown name, a cli
	# session with no command).
	var sync_backend_fields := func():
		var row: Dictionary = backend_rows[maxi(0, UiWidgets.radio_index(backend_select))]
		var hint_text := str(row.get("hint", ""))
		backend_hint.text = hint_text
		backend_hint.visible = hint_text != ""
		var is_cli := str(row.get("kind", "")) == "cli"
		command_row.visible = is_cli
		command_hint.visible = is_cli and command_le.text.strip_edges() == ""
	backend_changed["fn"] = func(_i):
		sync_backend_fields.call()
		panel._debounce_timer.start()
	command_le.text_changed.connect(func(_s):
		sync_backend_fields.call()
		panel._debounce_timer.start()
	)
	sync_backend_fields.call()

	var auto_cb = UiWidgets.toggle("", auto_run)
	auto_cb.toggled.connect(func(_on): panel._debounce_timer.start())
	_add_setting_row(v, "Auto-run:", auto_cb)

	var capture_cb = UiWidgets.toggle("Accept terminal concept captures (opt-in)",
			accept_concept_captures)
	capture_cb.toggled.connect(func(_on): panel._debounce_timer.start())
	v.add_child(capture_cb)

	var sys_te = UiWidgets.text_area(60)
	sys_te.text = system_prompt
	sys_te.placeholder_text = "(default Inspector system prompt)"
	sys_te.text_changed.connect(func(): panel._debounce_timer.start())
	var sys_lbl = Label.new()
	sys_lbl.text = "System prompt:"
	v.add_child(sys_lbl)
	v.add_child(sys_te)

	var run_btn = UiWidgets.button("Run on last capture")
	run_btn.pressed.connect(func():
		if _pending_capture != "":
			_start_turn(_pending_capture)
	)
	v.add_child(run_btn)

	panel._gather_func = func():
		return {
			"pane_name": name_le.text.strip_edges(),
			"attachment_id": PaneTypes.sanitize_attachment_id(attach_le.text.strip_edges()),
			"font_size": int(font_spin.value),
			"backend": str(backend_rows[maxi(0, UiWidgets.radio_index(backend_select))]["kind"]),
			"model": model_le.text.strip_edges(),
			"command": _command_from_field(command_le.text, command_text, command_argv),
			"auto_run": auto_cb.button_pressed,
			"accept_concept_captures": capture_cb.button_pressed,
			"system_prompt": sys_te.text,
		}

	return v

## The dropdown's roster, read on every panel build: availability is a property
## of this machine right now (an `omp` installed since the pane opened), and the
## panel rebuilds its content on every open, so a cached list would go stale.
func _backend_roster() -> Array:
	if _ai == null or not _ai.has_method("list_backends"):
		return []
	return BackendChoice.roster(str(_ai.list_backends()))

## Parse the Command field back into argv.
##
## The field shows argv joined by spaces, so an argument containing a space
## cannot be represented in it. When the text is still exactly what was
## rendered, the original argv is authoritative and is returned unchanged;
## only an actual edit is parsed, with the documented v1 limitation of
## whitespace separation and no quoting.
func _command_from_field(text: String, shown_text: String, shown_argv: Array) -> Array:
	if text.strip_edges() == shown_text:
		return shown_argv.duplicate()
	return text.strip_edges().split(" ", false)
