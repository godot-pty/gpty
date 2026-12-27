extends GutTest
# The close contract end to end: every path that destroys a pane or quits the
# app asks the panes first (`PaneBody.request_close`), a refusal cancels the
# whole action, and the quit itself goes through the workspace's seam.
#
# One workspace for the whole script, like `test_ipc_dispatch_contract.gd`;
# its deferred settle timer is a child and is freed with it.

const WorkspaceScript = preload("res://scenes/terminal/workspace.gd")

var _ws: Control
var _quit_called := false


class ScriptedPane extends RefCounted:
	## A pane whose close answer is scripted: the walk asks `has_running_work`
	## once per action and `request_close` per pane, so a RefCounted stands in
	## for a pane and the walk's semantics are pinned here (the real dialog
	## behavior by the wiki pane's own tests and the live terminal below).
	## RefCounted, not a Node: no orphan per test.
	var proceeds := true
	var asks := 0
	var running := false
	var pane_label := "S"

	func request_close(answer: Callable) -> void:
		asks += 1
		answer.call(proceeds)

	func has_running_work() -> bool:
		return running


func before_all():
	MockAutoloads.setup()
	SettingsManager.cfg_shell_command = SettingsManager.default_shell_command()
	SettingsManager.cfg_default_rows = 24
	SettingsManager.cfg_default_cols = 80
	ConceptManager.plugin_concepts_source = func(): return "[]"
	ConceptManager.refresh_plugin_concepts()
	_ws = WorkspaceScript.new()
	add_child(_ws)
	_ws.size = Vector2(1200, 800)
	await get_tree().process_frame
	await get_tree().process_frame


func before_each():
	_quit_called = false
	_ws._close_guard.quit_action = func(): _quit_called = true


func after_all():
	remove_child(_ws)
	_ws.free()
	_ws = null
	ConceptManager.plugin_concepts_source = Callable()
	ConceptManager._plugin_concept_entries = []
	MockAutoloads.teardown()


func _spawn_wiki() -> Control:
	var body = _ws._pane_lifecycle.spawn_pane("wiki", {})
	assert_not_null(body, "spawning a wiki pane must work")
	return body


## Give a pane unsaved work. The guard only asks whether the pane would lose
## something; the buffer's provenance is the wiki pane's own business.
func _dirty(pane: Control) -> void:
	pane._current_rel = "note.md"
	pane._saved_text = "before"
	pane._editable_note = true
	pane._editor.text = "after"


func _ask_dialog(pane: Control) -> ConfirmationDialog:
	return pane.find_child("DiscardConfirm", false, false) as ConfirmationDialog

## The one question a running-work action must be asking. One dialog names
## every busy pane, so the actions that destroy many panes raise it once.
func _expect_running_ask() -> ConfirmationDialog:
	var dialog := _ws.find_child("RunningWorkConfirm", false, false) as ConfirmationDialog
	assert_not_null(dialog, "the action must ask before stopping running work")
	return dialog


## The question a pane must be asking. Asserting here keeps a missing dialog a
## clean test failure rather than a null dereference (a script error aborts the
## whole GUT run).
func _expect_ask(pane: Control) -> ConfirmationDialog:
	var dialog := _ask_dialog(pane)
	assert_not_null(dialog, "the pane must be asking before this answer")
	return dialog


func after_each():
	# One Workspace serves the whole script, so its panes outlive a test: drop
	# them all (the primitive, no asking). A leftover dirty pane would be asked
	# again by the next test's walk, and a second exclusive dialog cannot be
	# raised while a leftover question is still open.
	var leftover := _ws.find_child("RunningWorkConfirm", false, false) as ConfirmationDialog
	if leftover:
		leftover.hide()
		leftover.queue_free()
	for ws in _ws._workspaces:
		ws.tm.reset()
	await get_tree().process_frame


# ── The walk itself ────────────────────────────────────────────────────

func test_the_walk_asks_every_pane_before_it_continues():
	var a := ScriptedPane.new()
	var b := ScriptedPane.new()
	var c := ScriptedPane.new()
	var done := []
	_ws._close_guard.ask_close_then([a, b, c], func(): done.append(true))

	assert_eq([a.asks, b.asks, c.asks], [1, 1, 1], "every pane is asked once")
	assert_eq(done, [true], "the continuation runs after the last answer")

func test_a_refusing_pane_stops_the_walk():
	var a := ScriptedPane.new()
	var b := ScriptedPane.new()
	b.proceeds = false
	var c := ScriptedPane.new()
	var done := []
	var refused := []
	_ws._close_guard.ask_close_then([a, b, c], func(): done.append(true), func(): refused.append(true))

	assert_eq(a.asks, 1, "panes before the refusal are asked")
	assert_eq(b.asks, 1, "the refusing pane is asked")
	assert_eq(c.asks, 0, "panes after a refusal are never asked")
	assert_eq(done, [], "a refusal cancels the action")
	assert_eq(refused, [true], "the caller hears about the refusal")

func test_the_walk_skips_a_pane_that_was_freed_while_asking():
	var a := ScriptedPane.new()
	# An entry freed between the walk's start and its turn. A dead Node
	# reference is what `is_instance_valid` sees in the real case (and a
	# RefCounted cannot be freed by hand).
	var gone: Node = Node.new()
	gone.free()
	var b := ScriptedPane.new()
	var done := []
	_ws._close_guard.ask_close_then([a, gone, b], func(): done.append(true))

	assert_eq([a.asks, b.asks], [1, 1], "a freed pane is skipped, not fatal")
	assert_eq(done, [true])

## Stopping processes is the action's hazard, so it is asked once for the
## whole set — and before any per-pane question, so a Cancel stops the action
## before anything has been asked to throw work away.
func test_running_work_is_asked_once_for_the_whole_action():
	var idle := ScriptedPane.new()
	idle.pane_label = "T1"
	var busy_a := ScriptedPane.new()
	busy_a.pane_label = "T2"
	busy_a.running = true
	var busy_b := ScriptedPane.new()
	busy_b.pane_label = "T3"
	busy_b.running = true
	var done := []
	var refused := []
	_ws._close_guard.ask_close_then(
		[idle, busy_a, busy_b], func(): done.append(true), func(): refused.append(true))

	var dialog := _expect_running_ask()
	assert_string_contains(dialog.dialog_text, "T2", "every busy pane is named")
	assert_string_contains(dialog.dialog_text, "T3")
	assert_false(dialog.dialog_text.contains("T1"), "an idle pane is not named")
	assert_eq([idle.asks, busy_a.asks, busy_b.asks], [0, 0, 0],
		"no pane answers before the action's own consent")

	dialog.canceled.emit()
	await get_tree().process_frame
	assert_eq(refused, [true], "canceling the running ask cancels the action")
	assert_eq(done, [])
	assert_eq([idle.asks, busy_a.asks, busy_b.asks], [0, 0, 0],
		"nothing was asked to discard work either")

	_ws._close_guard.ask_close_then(
		[idle, busy_a, busy_b], func(): done.append(true), func(): refused.append(true))
	_expect_running_ask().confirmed.emit()
	await get_tree().process_frame
	assert_eq([idle.asks, busy_a.asks, busy_b.asks], [1, 1, 1],
		"consent to stopping processes moves the walk to the per-pane questions")
	assert_eq(done, [true])

func test_running_ask_intro_counts_busy_panes_against_the_action_set():
	assert_eq(WorkspaceCloseGuard.running_ask_intro("Closing the 'git' workspace", 1, 5),
		"Closing the 'git' workspace will stop a running process in 1 of 5 panes:")
	assert_eq(WorkspaceCloseGuard.running_ask_intro("Quitting", 2, 5),
		"Quitting will stop running processes in 2 of 5 panes:")
	assert_eq(WorkspaceCloseGuard.running_ask_intro("Quitting", 3, 3),
		"Quitting will stop running processes in all 3 panes:")
	assert_eq(WorkspaceCloseGuard.running_ask_intro("Closing", 1, 1),
		"Closing will stop a running process:")

func test_running_ask_entries_name_the_pane_and_its_workspace():
	assert_eq(WorkspaceCloseGuard.running_ask_entry("T1", "Terminal", "git", false),
		"T1 (Terminal)")
	assert_eq(WorkspaceCloseGuard.running_ask_entry("T1", "lazygit", "git", true),
		"'git': T1 (lazygit)")
	assert_eq(WorkspaceCloseGuard.running_ask_entry("T2", "", "git", true),
		"'git': T2")
	assert_eq(WorkspaceCloseGuard.running_ask_entry("T1", "a\nb", "git", false),
		"T1 (a b)", "a pane name cannot add a line to the confirmation")

## The live half: a command typed at the shell prompt is a foreground job, and
## closing the pane asks before killing it. A platform that cannot report one
## (Windows/ConPTY) treats a live shell as possibly busy — the documented
## fallback — so the same close still asks.
func test_closing_a_terminal_with_a_running_command_asks_first():
	if not ClassDB.class_exists("GptyTerminal"):
		pending("the GDExtension is not loaded")
		return
	var body = _ws._pane_lifecycle.spawn_pane("terminal")
	assert_not_null(body, "the test needs a real terminal")
	assert_true(body is TerminalPane)
	assert_true(await _wait_for_shell_output(body, 30000),
		"the shell must print before it is typed into: %s" % _status_text(body))
	if ShellFixtures.is_windows():
		assert_true(body.has_running_work(),
			"ConPTY cannot report a foreground group; a live shell must be treated conservatively")
	else:
		assert_true(await _wait_for_work_state(body, false, 10000),
			"a shell at its prompt runs nothing: %s" % _status_text(body))
		body._terminal.send_line("sleep 600")
		assert_true(await _wait_for_work_state(body, true, 10000),
			"a typed foreground command must be reported: %s" % _status_text(body))

	var tiles_before: int = _ws._tm.tiles.size()
	_ws._pane_lifecycle.kill(body)
	assert_true(is_instance_valid(body), "the pane stays until the running ask answers")
	assert_eq(_ws._tm.tiles.size(), tiles_before)
	var dialog := _expect_running_ask()
	assert_string_contains(dialog.dialog_text, body.pane_label)
	dialog.canceled.emit()
	await get_tree().process_frame
	assert_true(is_instance_valid(body), "canceling keeps the pane, and its command")

	_ws._pane_lifecycle.kill(body)
	_expect_running_ask().confirmed.emit()
	assert_true(await _wait_for_close(body), "confirming closes the pane")

func _wait_for_shell_output(body: Control, timeout_ms: int) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		var status = JSON.parse_string(str(body._terminal.get_status()))
		if status is Dictionary and status.get("idle_ms") != null:
			return true
		await get_tree().create_timer(0.05).timeout
	return false

func _wait_for_work_state(body: Control, running: bool, timeout_ms: int) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if body.has_running_work() == running:
			return true
		await get_tree().create_timer(0.05).timeout
	return false

## A close that loses nothing must show nothing: a shell at its prompt is
## closed at once. Windows is the documented exception — ConPTY cannot report
## a foreground group, so a live shell is conservatively busy and the close
## asks (covered by the test above).
func test_closing_an_idle_shell_does_not_ask():
	if ShellFixtures.is_windows():
		pending("ConPTY has no foreground process group; a live shell is conservatively busy")
		return
	if not ClassDB.class_exists("GptyTerminal"):
		pending("the GDExtension is not loaded")
		return
	var body = _ws._pane_lifecycle.spawn_pane("terminal")
	assert_not_null(body)
	assert_true(await _wait_for_shell_output(body, 30000),
		"the shell must print before it is closed: %s" % _status_text(body))
	assert_true(await _wait_for_work_state(body, false, 10000),
		"a shell at its prompt runs nothing: %s" % _status_text(body))

	_ws._pane_lifecycle.kill(body)
	assert_true(await _wait_for_close(body), "an idle shell closes without a question")
	assert_null(_ws.find_child("RunningWorkConfirm", false, false),
		"nothing was running, so nothing was asked")

## A close plays the configured pane transition before the body is freed (the
## ghost owns the free), so wait for it instead of assuming one frame.
func _wait_for_close(body: Control, timeout_ms := 2000) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if not is_instance_valid(body):
			return true
		await get_tree().create_timer(0.02).timeout
	return not is_instance_valid(body)

func _status_text(body: Control) -> String:
	return "status=%s" % str(body._terminal.get_status())

## The dead-task half of the same question: a child that closes its pty and
## keeps running outlives the terminal task, so nothing samples a foreground
## job for that pane any more and `running` says false (a waiter must stop).
## Teardown still SIGKILLs the surviving process group, so the guard has to
## fall back to the document's `child_alive` and ask.
func test_closing_a_terminal_whose_task_died_asks_first():
	if ShellFixtures.is_windows():
		pending("the pty-close idiom (exec 0<&- ...) has no cmd.exe equivalent")
		return
	if not ClassDB.class_exists("GptyTerminal"):
		pending("the GDExtension is not loaded")
		return
	var body = _ws._pane_lifecycle.spawn_pane("terminal", {
		"shell_command": "sh",
		"shell_args": ["-c", "exec 0<&- 1>&- 2>&-; sleep 30"],
	})
	assert_not_null(body, "the test needs a real terminal")
	assert_true(body is TerminalPane)
	assert_true(await _wait_for_task_end(body, 30000),
		"the task must end while its child survives: %s" % _status_text(body))
	var status = JSON.parse_string(str(body._terminal.get_status()))
	assert_false(bool(status.get("running", true)),
		"a pane nothing drains is not running: %s" % _status_text(body))
	assert_true(bool(status.get("child_alive", false)),
		"the child outlived the task: %s" % _status_text(body))
	assert_true(body.has_running_work(),
		"a surviving child is work a close would stop: %s" % _status_text(body))

	var tiles_before: int = _ws._tm.tiles.size()
	_ws._pane_lifecycle.kill(body)
	assert_true(is_instance_valid(body), "the pane stays until the running ask answers")
	assert_eq(_ws._tm.tiles.size(), tiles_before)
	var dialog := _expect_running_ask()
	assert_string_contains(dialog.dialog_text, body.pane_label)
	dialog.canceled.emit()
	await get_tree().process_frame
	assert_true(is_instance_valid(body), "canceling keeps the pane, and its child")

	_ws._pane_lifecycle.kill(body)
	_expect_running_ask().confirmed.emit()
	assert_true(await _wait_for_close(body), "confirming closes the pane")

func _wait_for_task_end(body: Control, timeout_ms: int) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		var status = JSON.parse_string(str(body._terminal.get_status()))
		if status is Dictionary and str(status.get("exit_reason", "")) == "task_ended":
			return true
		await get_tree().create_timer(0.05).timeout
	return false

# ── Quit (the workspace's seam) ────────────────────────────────────────

func test_quitting_a_clean_workspace_quits():
	_spawn_wiki()
	_ws.request_quit()
	assert_true(_quit_called, "a workspace with nothing to lose quits at once")

func test_a_dirty_pane_holds_the_quit_until_it_answers():
	var pane := _spawn_wiki()
	_dirty(pane)
	_ws.request_quit()
	assert_false(_quit_called, "the pane is asked before the window goes away")
	var dialog := _ask_dialog(pane)
	assert_not_null(dialog, "the quit must reach the pane's own question")

	dialog.custom_action.emit("discard")
	assert_true(_quit_called, "discarding lets the quit through")

func test_a_canceled_quit_can_be_asked_again():
	var pane := _spawn_wiki()
	_dirty(pane)
	_ws.request_quit()
	_expect_ask(pane).canceled.emit()
	await get_tree().process_frame
	assert_false(_quit_called, "canceling cancels the quit")

	# Clean the buffer by hand (this pane has no vault, so `_save` cannot
	# succeed), and the next request has nothing to ask.
	pane._saved_text = pane._editor.text
	_ws.request_quit()
	assert_true(_quit_called, "the next quit is not blocked by the canceled one")

## TERM-66: an IPC action's caller cannot answer a dialog, so `ask_running`
## is false and naming the action is the consent. The panes are still walked.
func test_an_ipc_action_skips_the_running_ask_but_still_walks_the_panes():
	var a := ScriptedPane.new()
	a.running = true
	var b := ScriptedPane.new()
	b.running = true
	var done := []
	_ws._close_guard.ask_close_then([a, b], func(): done.append(true), Callable(), false)
	assert_eq(done, [true], "skipping the running ask continues at once")
	assert_eq([a.asks, b.asks], [1, 1],
		"the per-pane unsaved-work walk still runs")
	assert_null(_ws.find_child("RunningWorkConfirm", false, false),
		"the skipped ask must not be raised, only passed over")

## The shutdown flag's exact state: every live shell is busy (Windows
## conservatively, Linux by a foreground command), and the quit must go
## through without a dialog nobody can answer in a headless GUI.
func test_the_shutdown_flag_quits_a_busy_workspace_without_a_dialog():
	if not ClassDB.class_exists("GptyTerminal"):
		pending("the GDExtension is not loaded")
		return
	var body = _ws._pane_lifecycle.spawn_pane("terminal")
	assert_not_null(body, "the test needs a real terminal")
	assert_true(await _wait_for_shell_output(body, 30000),
		"the shell must print before it is typed into: %s" % _status_text(body))
	if ShellFixtures.is_windows():
		assert_true(body.has_running_work(),
			"the TERM-66 state: ConPTY reports every live shell as busy")
	else:
		body._terminal.send_line("sleep 600")
		assert_true(await _wait_for_work_state(body, true, 10000),
			"a foreground command must be reported: %s" % _status_text(body))
	_quit_called = false
	_ws.request_quit(false)
	assert_true(_quit_called,
		"a shutdown quit past a busy pane must never wait on an answer")
	assert_null(_ws.find_child("RunningWorkConfirm", false, false),
		"the headless stall this pins was exactly this dialog left unanswered")

# ── Restart (GUI-190: the same walk, the restart's grammar) ────────────

func test_restarting_a_clean_workspace_spawns_and_quits_without_a_dialog():
	var spawned: Array = []
	_ws._close_guard.spawn_process = func(exe: String, args: Array) -> int:
		spawned.append([exe, args])
		return 4242
	_ws.request_restart()
	assert_eq(spawned.size(), 1, "a workspace with nothing running restarts at once")
	var expected: Array = _ws._close_guard.restart_command()
	assert_eq(str(spawned[0][0]), str(expected[0]),
		"the handoff spawns this host's builder shape (the matrix pins each form)")
	var joined := ""
	for a in (spawned[0][1] as Array):
		joined += str(a) + " "
	assert_true(joined.contains("--gpty-restart"),
		"the marker arms serve_retrying: " + joined)
	assert_true(joined.contains(str(OS.get_process_id())),
		"the wait names this pid, so the child boots only after this window is gone (GUI-231)")
	assert_true(_quit_called, "the old window quits once the child is started")

func test_a_failed_spawn_keeps_the_only_window_up():
	_ws._close_guard.spawn_process = func(_exe: String, _args: Array) -> int: return -1
	_ws.request_restart()
	assert_false(_quit_called, "a child that will not start must not cost the GUI")

func test_restart_asks_under_the_restart_grammar():
	var body := ScriptedPane.new()
	body.running = true
	var done := []
	_ws._close_guard.ask_running_then([body], func(): done.append(true), Callable(),
		"Restarting", true, "Restart anyway")
	var dialog := _expect_running_ask()
	assert_eq(str(dialog.ok_button_text), "Restart anyway",
		"the answer names the action, not a close")
	assert_true(str(dialog.dialog_text).ends_with("Restart anyway?"), dialog.dialog_text)
	assert_true(str(dialog.dialog_text).contains("Restarting will stop"),
		dialog.dialog_text)
	assert_eq(done, [], "nothing continues until consent")

func test_restart_respects_the_asking_guard():
	var spawned := []
	_ws._close_guard.spawn_process = func(_exe: String, _args: Array) -> int:
		spawned.append(1)
		return 1
	_ws._close_guard.quit_asking = true
	_ws.request_restart()
	assert_eq(spawned.size(), 0, "a second request during a walk is a no-op")
	_ws._close_guard.quit_asking = false

# ── The destruction funnels ────────────────────────────────────────────

func test_killing_a_dirty_pane_asks_first_and_a_refusal_keeps_it():
	var pane := _spawn_wiki()
	_dirty(pane)
	# A bare test workspace restores whatever the developer's real `user://`
	# holds, so only this pane's own tile is asserted on.
	var tiles_before: int = _ws._tm.tiles.size()

	_ws._pane_lifecycle.kill(pane)
	assert_true(is_instance_valid(pane), "the pane stays until it answers")
	assert_eq(_ws._tm.tiles.size(), tiles_before, "and its tile stays")
	var dialog := _ask_dialog(pane)
	assert_not_null(dialog, "a close over unsaved work asks")
	assert_string_contains(dialog.dialog_text, "note.md")

	dialog.canceled.emit()
	await get_tree().process_frame
	assert_true(is_instance_valid(pane), "canceling keeps the pane")

	_ws._pane_lifecycle.kill(pane)
	_expect_ask(pane).custom_action.emit("discard")
	assert_true(await _wait_for_close(pane), "discarding closes it")
	assert_eq(_ws._tm.tiles.size(), tiles_before - 1)

func test_kill_last_asks_through_the_same_guard():
	var pane := _spawn_wiki()
	_dirty(pane)
	_ws._tm.last_body = pane

	_ws._pane_lifecycle.kill_last()
	assert_true(is_instance_valid(pane), "the shortcut's kill asks too")
	_expect_ask(pane).canceled.emit()
	await get_tree().process_frame
	assert_true(is_instance_valid(pane), "and a cancel keeps the pane")

func test_resetting_the_workspace_asks_before_it_destroys_a_dirty_pane():
	var pane := _spawn_wiki()
	_dirty(pane)

	_ws._pane_lifecycle.do_reset()
	assert_true(is_instance_valid(pane), "the reset waits for the answer")
	_expect_ask(pane).canceled.emit()
	await get_tree().process_frame
	assert_true(is_instance_valid(pane), "canceling keeps the workspace as it is")

	_ws._pane_lifecycle.do_reset()
	_expect_ask(pane).custom_action.emit("discard")
	await get_tree().process_frame
	assert_false(is_instance_valid(pane), "discarding resets")

func test_swapping_a_dirty_pane_asks_before_the_old_body_goes():
	var pane := _spawn_wiki()
	_dirty(pane)

	_ws._pane_lifecycle.swap_pane(pane, "code_viewer")
	assert_true(is_instance_valid(pane), "the swap waits for the answer")
	_expect_ask(pane).canceled.emit()
	await get_tree().process_frame
	assert_true(is_instance_valid(pane), "canceling keeps the pane's type")

	_ws._pane_lifecycle.swap_pane(pane, "code_viewer")
	_expect_ask(pane).custom_action.emit("discard")
	await get_tree().process_frame
	assert_false(is_instance_valid(pane), "discarding replaces the old body")
	var swapped := false
	for t in _ws._tm.tiles:
		if _ws._tm._find_body(t.wrapper) is CodeViewerPane:
			swapped = true
	assert_true(swapped, "with the requested type")

func test_closing_a_workspace_asks_before_its_panes_go():
	_ws._add_workspace()
	var pane := _spawn_wiki()
	_dirty(pane)
	var workspaces: int = _ws._workspaces.size()

	_ws._close_workspace(_ws._active)
	assert_true(is_instance_valid(pane), "the workspace close waits too")
	_expect_ask(pane).canceled.emit()
	await get_tree().process_frame
	assert_eq(_ws._workspaces.size(), workspaces, "canceling keeps the workspace")

	_ws._close_workspace(_ws._active)
	_expect_ask(pane).custom_action.emit("discard")
	await get_tree().process_frame
	assert_false(is_instance_valid(pane), "discarding closes it")
	assert_eq(_ws._workspaces.size(), workspaces - 1)

## The reported case: closing a workspace whose terminal is running work must
## name the workspace, not just the pane label.
func test_closing_a_workspace_with_a_running_terminal_names_it():
	if not ClassDB.class_exists("GptyTerminal"):
		pending("the GDExtension is not loaded")
		return
	var before: int = _ws._workspaces.size()
	_ws._add_workspace()
	var ws_name := str(_ws._session.active_workspace().get("name", ""))
	_spawn_wiki()  # a second pane, so the count has a denominator
	var body = _ws._pane_lifecycle.spawn_pane("terminal")
	assert_not_null(body, "the test needs a real terminal")
	assert_true(await _wait_for_shell_output(body, 30000),
		"the shell must print before it is typed into: %s" % _status_text(body))
	if ShellFixtures.is_windows():
		assert_true(body.has_running_work(),
			"ConPTY cannot report a foreground group; a live shell is conservatively busy")
	else:
		body._terminal.send_line("sleep 600")
		assert_true(await _wait_for_work_state(body, true, 10000),
			"the typed command must be a foreground job: %s" % _status_text(body))

	_ws._close_workspace(_ws._active)
	assert_true(is_instance_valid(body), "the workspace close waits for the answer")
	var dialog := _expect_running_ask()
	assert_string_contains(dialog.dialog_text,
		"Closing the '%s' workspace will stop a running process in 1 of 2 panes:" % ws_name,
		"the dialog names the workspace and counts the panes")
	assert_string_contains(dialog.dialog_text, "%s (Terminal)" % body.pane_label,
		"the busy pane is named by label and type")
	assert_false(dialog.dialog_text.contains("'%s':" % ws_name),
		"the intro already named the workspace; the pane line does not repeat it")

	dialog.canceled.emit()
	await get_tree().process_frame
	assert_true(is_instance_valid(body), "canceling keeps the workspace")
	_ws._close_workspace_now(_ws._active)
	await get_tree().process_frame
	assert_eq(_ws._workspaces.size(), before, "the test removed its workspace")

## Clear Workspace on a hidden workspace runs the same running-work walk as a
## close, and clearing it never switches the active workspace.
func test_clearing_a_hidden_workspace_asks_for_its_running_terminal():
	if not ClassDB.class_exists("GptyTerminal"):
		pending("the GDExtension is not loaded")
		return
	var before: int = _ws._workspaces.size()
	var hidden: Dictionary = _ws._session.active_workspace()
	var hidden_name := str(hidden.get("name", ""))
	# Start the shell while its workspace is active: a hidden grid never starts
	# a child, so the pane is made busy first and only then hidden by the
	# switch to a second workspace.
	var body = _ws._pane_lifecycle.spawn_pane("terminal")
	assert_not_null(body, "the test needs a real terminal")
	assert_true(await _wait_for_shell_output(body, 30000),
		"the shell must print before it is typed into: %s" % _status_text(body))
	if ShellFixtures.is_windows():
		assert_true(body.has_running_work(),
			"ConPTY cannot report a foreground group; a live shell is conservatively busy")
	else:
		body._terminal.send_line("sleep 600")
		assert_true(await _wait_for_work_state(body, true, 10000),
			"the typed command must be a foreground job: %s" % _status_text(body))
	_ws._add_workspace()  # switch away; the first workspace is now hidden
	assert_eq(_ws._active, 1, "the second workspace is the active one")

	_ws._clear_workspace(0)
	var dialog := _expect_running_ask()
	assert_string_contains(dialog.dialog_text,
		"Closing all panes in the '%s' workspace will stop a running process" % hidden_name,
		"the clear names the workspace it is about to empty")
	assert_false(dialog.dialog_text.contains("'%s':" % hidden_name),
		"the intro already named the workspace; the pane line does not repeat it")
	dialog.canceled.emit()
	await get_tree().process_frame
	assert_eq(hidden.tm.tiles.size(), 1, "canceling keeps the hidden pane")
	assert_eq(_ws._active, 1, "canceling leaves the active workspace alone")

	_ws._clear_workspace(0)
	_expect_running_ask().get_ok_button().pressed.emit()
	await get_tree().process_frame
	assert_eq(hidden.tm.tiles.size(), 0, "confirming clears the hidden workspace")
	assert_eq(_ws._active, 1, "clearing never switches the active workspace")
	assert_eq(_ws._workspaces.size(), before + 1, "and never removes the workspace")
