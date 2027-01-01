extends GutTest
# Inspector pane — receive_content starts a private mock session without a PTY.

var _pane

func before_each():
	_pane = InspectorPane.new()
	_pane.backend = "mock"
	_pane.auto_run = true
	add_child_autofree(_pane)
	await get_tree().process_frame

## The pane is a thin view over the `GptyAi` extension class; with it missing
## `_ai` is null and the pane does nothing, so every assertion below would be
## about a pane that never ran. The extension is a build requirement — CI
## builds it on every platform before this suite — so its absence is a failure
## to report, never a skip: a test that stands down here turns a broken build
## into a green run.
func _ai_ready() -> bool:
	assert_not_null(_pane._ai,
		"GptyAi must be registered: build and install the gpty-gdext extension")
	return _pane._ai != null

# ── What a file may not aim ────────────────────────────────────────────

func test_a_fresh_pane_starts_with_auto_send_off():
	# `before_each` switches auto-run on for the capture tests; the shipping
	# default is what a restored pane gets, and it must be off.
	var fresh = InspectorPane.new()
	assert_false(fresh.auto_run, "auto-send is opt-in")
	assert_false(fresh.accept_concept_captures, "captures are opt-in")
	assert_eq(fresh.system_prompt, "", "no prompt until the user writes one")
	fresh.free()

func test_layout_state_carries_no_prompt_or_auto_send():
	# Those three are runtime state: saving them would write keys the restore
	# path now refuses, and every restore would toast about dropped keys.
	_pane.system_prompt = "session only"
	_pane.accept_concept_captures = true
	var state: Dictionary = _pane._get_layout_state()
	for key in ["system_prompt", "auto_run", "accept_concept_captures"]:
		assert_false(state.has(key), "%s must not be saved into a layout" % key)
	assert_eq(state.get("backend"), "mock", "the backend choice is layout state")

func test_receive_content_starts_mock_turn():
	if not _ai_ready():
		return
	_pane.accept_concept_captures = true
	assert_true(_pane.receive_content("error: something broke"))
	assert_true(_pane._busy or _pane._session_id != "", "turn should start")
	var saw_done := false
	for _i in 30:
		await get_tree().process_frame
		if _pane._status.text == "Done":
			saw_done = true
			break
	assert_true(saw_done, "mock inspection should complete")
	assert_string_contains(_pane._assembled, "## Observation")
	assert_string_contains(_pane._assembled, "error: something broke")
	assert_true(_pane._display.bbcode_enabled)
	assert_string_contains(_pane._display.get_parsed_text(), "Observation")

	_pane._on_prompt_submitted("second observation")
	saw_done = false
	for _i in 30:
		await get_tree().process_frame
		if _pane._status.text == "Done" and "second observation" in _pane._assembled:
			saw_done = true
			break
	assert_true(saw_done, "a second observation should replace the first")
	assert_string_contains(_pane._assembled, "second observation")
	assert_false("error: something broke" in _pane._assembled)

func test_declines_routed_content_without_ai_bridge():
	var ai = _pane._ai
	_pane._ai = null
	assert_false(_pane.can_receive_content())
	assert_false(_pane.receive_content("must be flushed"))
	assert_eq(_pane._session_id, "")
	_pane._ai = ai

func test_declines_concept_captures_until_opt_in():
	if not _ai_ready():
		return
	_pane.accept_concept_captures = false
	assert_false(_pane.can_receive_content())
	assert_false(_pane.receive_content("terminal capture"))
	assert_eq(_pane._session_id, "")

func test_done_keeps_prompt_quote():
	if not _ai_ready():
		return
	_pane.accept_concept_captures = true
	_pane.receive_content("error: something broke")
	for _i in 30:
		await get_tree().process_frame
		if _pane._status.text == "Done":
			break
	assert_ne(_pane._prompt_quote, "", "quote must survive done")

func test_pane_type_is_inspector():
	assert_eq(_pane._pane_type(), "inspector")
	assert_eq(_pane._default_title(), "Inspector")

func test_cli_backend_requires_command():
	if not _ai_ready():
		return
	_pane.backend = "cli"
	_pane.command = []
	assert_false(_pane._ensure_session(), "cli without a command must not open")
	assert_string_contains(_pane._status.text, "requires a command")

func test_command_setting_roundtrips_through_layout_state():
	_pane.apply_settings({"command": ["my-adapter", "--model", "x y"]})
	var state = _pane._get_layout_state()
	assert_true(state.has("command"), "layout state must persist the command")
	assert_eq(state["command"], ["my-adapter", "--model", "x y"],
		"command must roundtrip as argv through the layout state")

func test_envelopes_from_other_runs_are_ignored():
	# A late delta from a finished or aborted turn carries that turn's run_id.
	# Once _finish_turn() cleared _run_id, the old guard only compared while
	# _run_id was non-empty and let the stale delta through, appending another
	# turn's tokens to the current answer.
	_pane._session_id = "s1"
	_pane._run_id = ""
	_pane._assembled = ""
	_pane._handle_envelope({
		"session_id": "s1", "run_id": "finished-run",
		"event": {"type": "delta", "text": "stale"},
	})
	assert_eq(_pane._assembled, "", "a finished turn's late delta must be dropped")

	_pane._run_id = "live-run"
	_pane._handle_envelope({
		"session_id": "s1", "run_id": "live-run",
		"event": {"type": "delta", "text": "fresh"},
	})
	assert_eq(_pane._assembled, "fresh", "the live run's deltas still apply")

	# Run-less notices (a dropped-events report, session status) carry no run
	# and must still reach the pane, or the gap would be announced and then
	# discarded here.
	_pane._run_id = ""
	_pane._handle_envelope({
		"session_id": "s1", "run_id": "",
		"event": {"type": "status", "message": "3 earlier events dropped"},
	})
	assert_string_contains(_pane._status.text, "3 earlier events dropped")

func test_cli_adapter_path_another_user_controls_is_refused():
	# The adapter command comes from pane settings, which a profile or
	# workspace file can supply, and it is executed as argv — so an absolute
	# path must not point at something another user could have written.
	if not _ai_ready():
		return
	var dir := OS.get_temp_dir().path_join("gpty_inspector_probe_%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(dir)
	var path := dir.path_join("adapter.sh")
	var f := FileAccess.open(path, FileAccess.WRITE)
	assert_true(f != null, "must write the probe adapter")
	f.store_string("#!/bin/sh\n")
	f.close()

	_pane.backend = "cli"
	# A file mode is a Unix notion: the world-writable case is Unix-only, and
	# a path that is not a regular file is refused on every platform.
	if OS.get_name() != "Windows":
		OS.execute("chmod", ["777", path])
		_pane.command = [path]
		assert_false(_pane._ensure_session(), "a world-writable adapter must not open")
		assert_string_contains(_pane._status.text, "rejected")

	_pane.command = [dir]
	assert_false(
		_pane._ensure_session(),
		"an adapter path that is not a regular file must not open"
	)
	assert_string_contains(_pane._status.text, "rejected")

	DirAccess.remove_absolute(path)
	DirAccess.remove_absolute(dir)

func test_cli_adapter_bare_name_path_another_user_controls_is_refused():
	# A bare adapter name is resolved through PATH before it runs, so the file
	# PATH actually selects must pass the same ownership/permission check as an
	# absolute adapter path. Validating only path-like values waved it through.
	if not _ai_ready():
		return
	if OS.get_name() == "Windows":
		pending("world-writable directories are a Unix notion")
		return
	var old_path := OS.get_environment("PATH")
	var dir := OS.get_temp_dir().path_join("gpty_inspector_path_probe_%d" % OS.get_process_id())
	DirAccess.make_dir_recursive_absolute(dir)
	var tool := dir.path_join("gpty-adapter-probe")
	var f := FileAccess.open(tool, FileAccess.WRITE)
	assert_true(f != null, "must write the probe adapter")
	f.store_string("#!/bin/sh\n")
	f.close()
	OS.execute("chmod", ["0755", tool])
	OS.execute("chmod", ["0777", dir])
	OS.set_environment("PATH", dir + ":" + old_path)
	_pane.backend = "cli"
	_pane.command = ["gpty-adapter-probe"]
	var opened: bool = _pane._ensure_session()
	OS.set_environment("PATH", old_path)
	if opened:
		_pane._close_session()
	assert_false(
		opened,
		"a bare adapter resolving into a world-writable PATH directory must not open"
	)
	assert_string_contains(_pane._status.text, "rejected")

	DirAccess.remove_absolute(tool)
	OS.execute("chmod", ["0700", dir])
	DirAccess.remove_absolute(dir)

func test_command_field_only_reparses_when_edited():
	# The Command field joins argv with spaces, so it cannot show an argument
	# containing a space. Gathering settings while that field is untouched --
	# which happens whenever any other setting is edited -- must not re-split
	# the argv, or the pane silently starts launching a different program and
	# persists the mangled value back to the profile.
	var argv = ["/opt/my adapters/run.sh", "--flag"]
	var shown = " ".join(argv)
	assert_eq(_pane._command_from_field(shown, shown, argv), argv,
		"an untouched Command field must keep the original argv")
	assert_eq(
		_pane._command_from_field("my-adapter --x", shown, argv),
		["my-adapter", "--x"],
		"an edited Command field is parsed as whitespace-separated argv")

func test_cli_backend_streams_from_fake_adapter():
	if not _ai_ready():
		return
	if OS.get_name() == "Windows":
		pending("fake adapter needs a POSIX shell")
		return
	var script := "#!/bin/sh\nread line\n" \
		+ "printf '%s\\n' '{\"type\":\"thinking\",\"text\":\"t\"}'\n" \
		+ "printf '%s\\n' '{\"type\":\"delta\",\"text\":\"cli said hi\"}'\n" \
		+ "printf '%s\\n' '{\"type\":\"done\",\"text\":\"cli said hi\"}'\n"
	var abs := TestPaths.user_path("fake_cli_adapter.sh")
	var f := FileAccess.open(abs, FileAccess.WRITE)
	assert_true(f != null, "must write the adapter script")
	f.store_string(script)
	f.close()
	OS.execute("chmod", ["0700", abs])
	_pane.backend = "cli"
	_pane.command = [abs]
	_pane.auto_run = false
	assert_true(_pane._start_turn("inspect this"), "cli turn must start")
	var saw_done := false
	for _i in 80:
		await get_tree().process_frame
		if _pane._status.text == "Done":
			saw_done = true
			break
	assert_true(saw_done, "the fake cli adapter must stream to completion")
	assert_string_contains(_pane._assembled, "cli said hi")
	DirAccess.remove_absolute(abs)

# ── Thinking card and arrival (GUI-203) ────────────────────────────────

func test_thinking_is_a_titled_card_visible_only_while_thinking_exists():
	var card: PanelContainer = _pane._thinking_card
	assert_not_null(card, "the thinking area is a turn card")
	if card == null:
		return
	assert_eq(card.theme_type_variation, UiTheme.RAISED_PANEL)
	assert_false(card.visible, "a fresh pane shows no thinking card")
	var title := UiWidgets.card_title(card)
	assert_not_null(title)
	if title != null:
		assert_eq(title.text, "Thinking")

	_pane._session_id = "s1"
	_pane._run_id = ""
	_pane._handle_envelope({
		"session_id": "s1", "run_id": "",
		"event": {"type": "thinking", "text": "weighing the options"},
	})
	assert_true(card.visible, "thinking text reveals the card")
	_pane._handle_envelope({
		"session_id": "s1", "run_id": "",
		"event": {"type": "answer_started"},
	})
	assert_true(card.visible, "answer_started keeps a non-empty thinking card")
	_pane._reset_stream_display()
	assert_false(card.visible, "a new turn clears and hides the card")
	_pane._handle_envelope({
		"session_id": "s1", "run_id": "",
		"event": {"type": "answer_started"},
	})
	assert_false(card.visible, "answer_started with no thinking keeps it hidden")

func test_a_new_inspector_turn_arrives_alpha_only():
	if not _ai_ready():
		return
	var previous := SettingsManager.cfg_motion
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	_pane.accept_concept_captures = true
	assert_true(_pane.receive_content("arrival probe"))
	assert_true(_pane._display.has_meta(UiMotion.ARRIVAL_META),
		"the answer view arrives on a new turn")
	UiMotion.pin_arrival(_pane._display, 0.5)
	var half: float = _pane._display.modulate.a
	assert_gt(half, 0.0, "the pinned frame is past the start")
	assert_lt(half, 1.0, "and before the end")
	SettingsManager.cfg_motion = previous
