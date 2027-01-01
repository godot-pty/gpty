extends GutTest
# Contract tests across the IPC seam: `WorkspaceIpcHandlers.handle` against the
# workspace it drives — the real dispatch table, the real id/label resolution,
# the real panes.
#
# The coverage this replaces reimplemented `_resolve_pane_target`, the listPanes
# response and the error envelope inside the test file and asserted on those
# copies (its own header said so), so a change to the shipped handlers — the id
# and label resolution IPC targeting rests on, above all — could not fail it.
#
# One workspace for the whole script: every instance schedules a deferred
# concept push 2 s after `_ready`, and freeing it before that timer fires
# leaves the callback on a freed object, so an instance per test would cost
# ~2 s of waiting each.

const WorkspaceScript = preload("res://scenes/terminal/workspace.gd")

var _ws: Control
## Everything the workspace answered through its `send_ipc_answer` seam, as
## `{id, ok, payload}`. A deferred answer has no socket behind it in a GUT run
## (`respond_ipc` writes to the Rust queue), so this is how one is observed.
var _sent: Array = []
## The vault the `paneView` tests read, made once and removed in `after_all`
## (a leaked recovery copy is keyed by vault path and would ask its question
## in a later run).
var _vault := ""

func _collect_answer(id: int, ok: bool, payload: String) -> void:
	_sent.append({"id": id, "ok": ok, "payload": payload})

func before_all():
	MockAutoloads.setup()
	SettingsManager.cfg_shell_command = SettingsManager.default_shell_command()
	SettingsManager.cfg_default_rows = 24
	SettingsManager.cfg_default_cols = 80
	# The plugin seams stay off the real store for the whole script: the
	# `pluginsChanged` arm and the deferred install refresh both re-read the
	# concept set now, and a dev machine's plugins are not this test's input.
	ConceptManager.plugin_concepts_source = func(): return "[]"
	ConceptManager.refresh_plugin_concepts()
	_ws = WorkspaceScript.new()
	_ws.send_ipc_answer = _collect_answer
	add_child(_ws)
	_ws.size = Vector2(1200, 800)
	await get_tree().process_frame
	await get_tree().process_frame

func after_all():
	remove_child(_ws)
	_ws.free()
	_ws = null
	if _vault != "":
		for rel in ["index.md", "note.md"]:
			GptyTerminal.vault_scratch_clear(_vault, rel)
			DirAccess.remove_absolute(_vault.path_join(rel))
		DirAccess.remove_absolute(_vault)
		_vault = ""
	ConceptManager.plugin_concepts_source = Callable()
	ConceptManager._plugin_concept_entries = []
	MockAutoloads.teardown()

func _spawn(type_name: String) -> Control:
	var body = _ws._spawn_pane(type_name, {})
	assert_not_null(body, "spawning a %s pane must work" % type_name)
	return body

## The pane the IPC target names, or null when resolution refused it.
func _target(target: String) -> Control:
	return _ws._resolve_pane_target(target).get("body")

# ── listPanes ↔ pane targeting ─────────────────────────────────────────

func test_every_listed_id_addresses_the_pane_it_names():
	var extra = _spawn("code_viewer")
	var result = WorkspaceIpcHandlers.handle(_ws, "listPanes", {})
	assert_true(result is Dictionary and result.has("panes"), "listPanes must answer a panes array")
	assert_eq(int(result["count"]), _ws._tm.tiles.size(), "count must match the live tile list")
	assert_eq((result["panes"] as Array).size(), _ws._tm.tiles.size())

	for entry in result["panes"]:
		var pane_id := str(entry["id"])
		var focus = WorkspaceIpcHandlers.handle(_ws, "focusPane", {"pane_id": pane_id})
		assert_true(
			focus is Dictionary and focus.get("success", false),
			"the id listPanes reports (%s) must address the pane IPC targeting resolves" % pane_id
		)
		assert_eq(
			_ws._tm.last_body, _target(pane_id),
			"focusPane must make the pane it resolved the active one"
		)

	# The label is the legacy spelling of the same target, and it must resolve
	# to the pane carrying it rather than to whichever pane comes first.
	var by_label = WorkspaceIpcHandlers.handle(_ws, "focusPane", {"pane_id": str(extra.pane_label)})
	assert_true(by_label.get("success", false), "the pane label must still address its pane")
	assert_eq(_ws._tm.last_body, extra, "label targeting must activate the labelled pane")

	# A pane that cannot take keyboard focus must not be handed the keys: the
	# activation above must leave the keyboard owner released.
	assert_null(
		_ws.get_viewport().gui_get_focus_owner() as TerminalPane,
		"activating a read-only pane must not leave a terminal holding keyboard focus"
	)

	_ws._kill_now(extra)

# ── newPane: the pane the caller asked for ─────────────────────────────
#
# The MCP tool surface advertises clap's ids (`pane_type`, `title`) and
# `wire.rs` translates them into the keys this handler reads (`type`,
# `title_label`). For a while nothing translated them: the handler looked up
# `type`, got its default, and every MCP call created a terminal.

func test_new_pane_creates_the_type_the_caller_names():
	var answer = WorkspaceIpcHandlers.handle(_ws, "newPane", {"type": "code_viewer"})
	assert_true(answer is Dictionary, "newPane must answer a document")
	assert_false(answer.has("error"), "a registered type must spawn: %s" % answer)
	assert_eq(str(answer.get("type", "")), "code_viewer", "the answer names the type it created")
	var body := _target(str(answer.get("pane_id", "")))
	assert_true(
		body is CodeViewerPane,
		"the spawned body must be the requested pane type, not the default one"
	)
	_ws._kill_now(body)

func test_new_pane_applies_the_display_title_it_is_given():
	var answer = WorkspaceIpcHandlers.handle(_ws, "newPane", {
		"type": "file_tree", "title": "MARKER",
	})
	assert_false(answer.has("error"), "%s" % answer)
	var body := _target(str(answer.get("pane_id", "")))
	var wrapper: Control = null
	for t in _ws._tm.tiles:
		if _ws._tm._find_body(t.wrapper) == body:
			wrapper = t.wrapper
	assert_not_null(wrapper, "the new pane must own a tile")
	var label = wrapper.get_node_or_null("BodyVBox/TitleBar/TitleLabel")
	assert_not_null(label, "every tile carries a title label")
	assert_eq(
		str(label.text).strip_edges(), "MARKER",
		"the title must reach the title bar, where a caller can see it"
	)
	_ws._kill_now(body)

func test_new_pane_honours_focus():
	var focused = WorkspaceIpcHandlers.handle(_ws, "newPane", {"type": "code_viewer", "focus": true})
	assert_false(focused.has("error"), "%s" % focused)
	var eager := _target(str(focused.get("pane_id", "")))
	assert_eq(_ws._tm.last_body, eager, "focus:true must make the new pane the active one")

	var quiet = WorkspaceIpcHandlers.handle(_ws, "newPane", {"type": "code_viewer", "focus": false})
	assert_false(quiet.has("error"), "%s" % quiet)
	var passive := _target(str(quiet.get("pane_id", "")))
	assert_eq(_ws._tm.last_body, eager, "focus:false must leave the active pane where it was")

	# A string would be truthy in GDScript: coerced, it focuses the opposite of
	# what `"false"` says, so it is refused instead.
	var refused = WorkspaceIpcHandlers.handle(_ws, "newPane", {"type": "code_viewer", "focus": "true"})
	assert_true(refused.has("error"), "a non-boolean focus must be refused, not coerced")

	_ws._kill_now(passive)
	_ws._kill_now(eager)

func test_new_pane_split_reaches_the_tile_rect():
	# One full-grid terminal, so the assertion is about the direction rather
	# than whatever layout the tests above left behind.
	_ws._tm.reset()
	var first = _spawn("terminal")
	var answer = WorkspaceIpcHandlers.handle(_ws, "newPane", {
		"type": "code_viewer", "split": "top", "focus": false,
	})
	assert_false(answer.has("error"), "%s" % answer)
	var fresh := _target(str(answer.get("pane_id", "")))
	assert_not_null(fresh, "the caller must get the pane it created")
	assert_eq(_ws._tm.tiles.size(), 2, "one new tile beside the one terminal")
	var half := PaneTypes.GRID / 2
	var target_tile: Dictionary = _ws._tm.tiles[0]
	var fresh_tile: Dictionary = _ws._tm.tiles[1]
	assert_eq(
		Rect2i(target_tile.col, target_tile.row, target_tile.cspan, target_tile.rspan),
		Rect2i(0, half, PaneTypes.GRID, half),
		"the requested side must move the target below the new pane")
	assert_eq(
		Rect2i(fresh_tile.col, fresh_tile.row, fresh_tile.cspan, fresh_tile.rspan),
		Rect2i(0, 0, PaneTypes.GRID, half),
		"the new pane must occupy the requested top half")

	# The CLI's clap enum cannot emit this, but raw IPC and an MCP client can:
	# it is a bad parameter, refused before anything spawns.
	var refused = WorkspaceIpcHandlers.handle(_ws, "newPane", {
		"type": "code_viewer", "split": "sideways",
	})
	assert_true(refused.has("error"), "a side the CLI cannot emit must be refused")
	assert_eq(int(refused["error"]["code"]), -32602, "a bad side is bad params, not a failed spawn")
	assert_eq(_ws._tm.tiles.size(), 2, "a refused side must not create a pane")

	_ws._kill_now(fresh)

# ── The drain loop's own body ──────────────────────────────────────────
#
# `Workspace._poll_ipc_requests` cannot be driven from a test: it reads the
# static Rust queue. `WorkspaceIpcHandlers.dispatch_request` is that loop's
# per-request body, so this drives the real dispatch and envelope instead of a
# copy of the params decision.

func test_a_batch_produces_one_response_per_request():
	var batch := [
		{"id": 41, "method": "paneStatus", "params": "{}", "timeout_ms": 5000},
		{"id": 42, "method": "paneRead", "params": "[1,2]", "timeout_ms": 5000},
		{"id": 43, "method": "noSuchMethod", "params": "{}", "timeout_ms": 5000},
	]
	var answers := []
	for req in batch:
		answers.append_array(WorkspaceIpcHandlers.dispatch_request(_ws, req))
	assert_eq(answers.size(), 3, "one bad request must not cost another its answer")
	assert_eq(
		[int(answers[0]["id"]), int(answers[1]["id"]), int(answers[2]["id"])],
		[41, 42, 43], "every request must be answered, in order")

	assert_true(bool(answers[0]["success"]), "paneStatus must succeed")
	assert_true(
		answers[0]["payload"] is Dictionary and answers[0]["payload"].has("panes"),
		"a success payload is the handler's own document")

	assert_false(bool(answers[1]["success"]), "a non-object params must be refused")
	assert_eq(int(answers[1]["payload"]["code"]), -32602)
	assert_string_contains(str(answers[1]["payload"]["message"]), "params")

	assert_false(bool(answers[2]["success"]), "an unknown method must be refused")
	assert_eq(int(answers[2]["payload"]["code"]), -32601)
	# The flat shape: the error object itself, not `{"error": {...}}` one level
	# down, which the Rust edge would then stringify into the message.
	assert_true(answers[2]["payload"].has("code") and answers[2]["payload"].has("message"))
	assert_false(answers[2]["payload"].has("error"), "the answer must not nest a second envelope")

func test_a_pane_wait_is_booked_rather_than_answered_in_the_batch():
	var terminal = _spawn("terminal")
	var answers = WorkspaceIpcHandlers.dispatch_request(_ws, {
		"id": 44,
		"method": "paneWait",
		"params": JSON.stringify({
			"pane_id": str(terminal.attachment_id), "pattern": "never", "timeout_ms": 500,
		}),
		"timeout_ms": 5000,
	})
	assert_eq(answers, [], "a wait answers from the wait poll, frames later")
	assert_true(_ws._pending_waits.has("44"), "the request must be booked for that poll")
	_ws._pending_waits.erase("44")
	_ws._kill_now(terminal)

func test_an_expired_plugin_review_opens_no_dialog():
	var answers = WorkspaceIpcHandlers.dispatch_request(_ws, {
		"id": 45, "method": "pluginInstall", "params": "{}", "timeout_ms": 0,
	})
	assert_eq(answers, [], "an expired review has no channel left to answer")

func test_a_non_numeric_timeout_costs_only_its_own_answer():
	# `int()` on an Array/Dictionary/null raises a call error in Godot 4.7.2,
	# which aborted `dispatch_request` and every request queued behind it in
	# the batch: the batch-loss shape `request_params` exists to prevent.
	var terminal := _spawn("terminal")
	var batch := [
		{"id": 46, "method": "paneWait", "params": JSON.stringify({
			"pane_id": str(terminal.attachment_id), "pattern": "never", "timeout_ms": [],
		}), "timeout_ms": 5000},
		{"id": 47, "method": "paneStatus", "params": "{}", "timeout_ms": 5000},
	]
	var answers := []
	for req in batch:
		answers.append_array(WorkspaceIpcHandlers.dispatch_request(_ws, req))
	assert_eq(answers.size(), 2, "a non-numeric timeout must cost one answer, never the batch")
	if answers.size() != 2:
		_ws._kill_now(terminal)
		return
	assert_eq(int(answers[0]["id"]), 46)
	assert_false(bool(answers[0]["success"]), "an Array timeout_ms must be refused")
	var payload: Dictionary = answers[0]["payload"]
	assert_eq(int(payload.get("code", 0)), -32602, "a wrong JSON type is bad params")
	assert_string_contains(str(payload.get("message", "")), "timeout_ms")
	assert_false(_ws._pending_waits.has("46"), "a refused wait must not book a pending wait")
	assert_eq(int(answers[1]["id"]), 47)
	assert_true(bool(answers[1]["success"]), "the request after the bad one must still answer")
	_ws._kill_now(terminal)

func test_a_non_numeric_envelope_timeout_is_refused():
	for bad in ["5000", [], {}, null]:
		var answers = WorkspaceIpcHandlers.dispatch_request(_ws, {
			"id": 48, "method": "pluginInstall", "params": "{}", "timeout_ms": bad,
		})
		assert_eq(answers.size(), 1, "%s must be answered in the batch" % JSON.stringify(bad))
		if answers.size() != 1:
			continue
		assert_false(bool(answers[0]["success"]), "%s must not open a review" % JSON.stringify(bad))
		var payload: Dictionary = answers[0]["payload"]
		assert_eq(int(payload.get("code", 0)), -32602, "a wrong envelope type is bad params")
		assert_string_contains(str(payload.get("message", "")), "timeout_ms")

# ── A pane answer waits for that pane's child ──────────────────────────
#
# `newPane`/`paneRun` answer a `pane_id` before the pane's child exists: a
# terminal starts it from the first size its tile is laid out at, after the
# drain returns. So the answer is held until the pane reports the start —
# without that, a spawn that failed answered a success over a tile that could
# never run anything (the `new-pane --command` defect, where the command line
# was spawned as the pane's program).

const START_SETTLE_TIMEOUT_MS := 5000

## Wait out a held pane answer (the start lands a frame or two after dispatch).
func _settle_pane_starts() -> void:
	var deadline := Time.get_ticks_msec() + START_SETTLE_TIMEOUT_MS
	while not _ws._pending_pane_starts.is_empty() and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame

## Dispatch one request the way the drain loop does, then wait out whatever it
## deferred.
func _dispatch_and_settle(req: Dictionary) -> Array:
	var answers = WorkspaceIpcHandlers.dispatch_request(_ws, req)
	await _settle_pane_starts()
	return answers


## Wait out a held `paneView --graph` answer: the pane builds on its own frames
## and the answer leaves through `send_ipc_answer` when the canvas lands.
func _settle_graph_answers() -> void:
	var deadline := Time.get_ticks_msec() + START_SETTLE_TIMEOUT_MS
	while not _ws._pending_graph_answers.is_empty() and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame

## The pane's text, once it holds `marker` (or when the deadline passes).
func _read_until(pane_id: String, marker: String) -> String:
	var text := ""
	var deadline := Time.get_ticks_msec() + START_SETTLE_TIMEOUT_MS
	while Time.get_ticks_msec() < deadline:
		text = str(WorkspaceIpcHandlers.handle(
			_ws, "paneRead", {"pane_id": pane_id, "lines": 200}).get("text", ""))
		if text.contains(marker):
			return text
		await get_tree().process_frame
	return text

func test_new_pane_command_runs_a_compound_command_line():
	_sent.clear()
	var answers = await _dispatch_and_settle({
		"id": 51, "method": "newPane", "timeout_ms": 4000,
		"params": JSON.stringify({
			"type": "terminal", "command": "echo NP_ONE; echo NP_TWO",
		}),
	})
	assert_eq(answers, [], "a pane answer is held until its child has started")
	assert_eq(_sent.size(), 1, "the held answer must still arrive")
	assert_eq(int(_sent[0]["id"]), 51, "the answer must answer the request that asked")
	assert_true(bool(_sent[0]["ok"]), "a started pane answers success: %s" % _sent[0]["payload"])
	var doc = JSON.parse_string(str(_sent[0]["payload"]))
	assert_true(doc is Dictionary and doc.has("pane_id"), "a success payload is the pane document")
	assert_eq(str(doc.get("type", "")), "terminal")

	var body := _target(str(doc["pane_id"]))
	assert_not_null(body, "the answer's pane_id must address the pane it created")
	# The line is an argument of the configured shell, never the program.
	assert_eq(str(body.shell_command), str(SettingsManager.cfg_shell_command),
		"the configured shell must stay the pane's program")
	var args: Array = body.shell_args
	assert_eq(args.size(), 2, "one run flag and the command line")
	assert_true(str(args[0]) in ["-c", "/c"], "the shell family's own run flag")
	assert_eq(str(args[1]), "echo NP_ONE; echo NP_TWO",
		"the whole command line must be one argument, not a program name")

	var text := await _read_until(str(doc["pane_id"]), "NP_TWO")
	assert_true(text.contains("NP_ONE") and text.contains("NP_TWO"),
		"both halves of a `;`-separated command line must run: %s" % text)
	_ws._kill_now(body)

func test_a_failed_spawn_answers_an_error_and_leaves_no_pane():
	_sent.clear()
	var toasts: Array = []
	var capture := func(data: Dictionary): toasts.append(data)
	ToastManager.toast_requested.connect(capture)
	var tiles_before: int = _ws._tm.tiles.size()
	var saved_shell := SettingsManager.cfg_shell_command
	# The spawn failure a shell-program contract can still produce: the program
	# the settings name does not exist.
	SettingsManager.cfg_shell_command = "/nonexistent/gpty-no-such-program"
	var answers = await _dispatch_and_settle({
		"id": 52, "method": "newPane", "timeout_ms": 4000,
		"params": JSON.stringify({"type": "terminal"}),
	})
	SettingsManager.cfg_shell_command = saved_shell
	ToastManager.toast_requested.disconnect(capture)

	assert_eq(answers, [], "the answer must wait for the start, not report it early")
	assert_eq(_sent.size(), 1, "a refusal must still answer its request")
	assert_false(bool(_sent[0]["ok"]), "a pane with no child is not a success")
	var err = JSON.parse_string(str(_sent[0]["payload"]))
	assert_true(err is Dictionary, "the payload is the flat error object, not an envelope")
	assert_string_contains(str(err.get("message", "")), "gpty-no-such-program",
		"the error must name the program that could not be started")
	assert_eq(int(err.get("code", 0)), -32000, "a failed spawn is an application error")
	assert_eq(_ws._tm.tiles.size(), tiles_before,
		"a pane that could not start must be closed, not left as an empty grid")
	assert_eq(toasts.size(), 1, "the refusal must also reach the user")
	assert_string_contains(str(toasts[0].get("text", "")), "gpty-no-such-program",
		"the toast must name the same program the error names")

# The `cli_view` arm starts its program from `_ready`, so its answer is
# synchronous — but it is the same contract: a pane that cannot run is an
# error naming the program, with no tile left behind.

func test_new_pane_cli_view_refuses_a_program_that_cannot_start():
	var tiles_before: int = _ws._tm.tiles.size()
	var toasts: Array = []
	var capture := func(data: Dictionary): toasts.append(data)
	ToastManager.toast_requested.connect(capture)
	var answer = WorkspaceIpcHandlers.handle(_ws, "newPane", {
		"type": "cli_view", "command": "/nonexistent/gpty-no-such-program",
	})
	ToastManager.toast_requested.disconnect(capture)

	assert_true(answer is Dictionary and answer.has("error"),
		"a program that cannot start must not answer a pane: %s" % answer)
	assert_string_contains(str(answer["error"]["message"]), "gpty-no-such-program",
		"the error must name the program that could not be started")
	assert_eq(int(answer["error"].get("code", 0)), -32000,
		"a pane that cannot start is app state, not a bad parameter")
	assert_eq(_ws._tm.tiles.size(), tiles_before, "the refused pane must be closed")
	assert_eq(toasts.size(), 1, "the refusal must also reach the user")
	assert_string_contains(str(toasts[0].get("text", "")), "gpty-no-such-program",
		"the toast must name the same program the error names")

# ── paneStatus: one target, or every pane ──────────────────────────────

func test_pane_status_without_a_pane_covers_every_pane():
	var terminal = _spawn("terminal")
	var viewer = _spawn("code_viewer")
	var terminal_id := str(terminal.attachment_id)
	var viewer_id := str(viewer.attachment_id)

	var result = WorkspaceIpcHandlers.handle(_ws, "paneStatus", {})
	assert_true(result is Dictionary and result.has("panes"), "no target must answer a panes array")
	var entries: Array = result["panes"]
	assert_eq(entries.size(), _ws._tm.tiles.size(), "the aggregate must cover every tile")

	var by_id := {}
	for entry in entries:
		by_id[str(entry["pane_id"])] = entry
	assert_true(by_id.has(terminal_id), "the terminal must be listed")
	assert_true(by_id.has(viewer_id), "the non-terminal must be listed, not dropped")
	var terminal_status = by_id[terminal_id]["status"]
	assert_true(terminal_status is Dictionary, "a terminal must carry its status primitives")
	assert_true(terminal_status.has("running"), "the status document must be paneStatus's own")
	assert_eq(str(by_id[terminal_id]["type"]), "terminal")
	assert_null(by_id[viewer_id]["status"], "a pane without status primitives must say so with null")
	assert_eq(str(by_id[viewer_id]["type"]), "code_viewer")

	# The single-pane contract is unchanged: a terminal answers its status
	# object, and a non-terminal is refused as having no status rather than
	# pretending it does not exist.
	var one = WorkspaceIpcHandlers.handle(_ws, "paneStatus", {"pane_id": terminal_id})
	assert_false(one.has("error"), "a terminal target must answer its status")
	assert_true(one.has("running"), "the single-pane answer must stay the status document itself")
	var not_terminal = WorkspaceIpcHandlers.handle(_ws, "paneStatus", {"pane_id": viewer_id})
	assert_true(not_terminal.has("error"), "a pane without status primitives must be refused")
	assert_string_contains(str(not_terminal["error"]["message"]), "no status primitives")

	_ws._kill_now(terminal)
	_ws._kill_now(viewer)

func test_pane_targeting_accepts_an_id_and_a_legacy_label():
	var by_id = _spawn("code_viewer")
	var by_label = _spawn("code_viewer")
	var by_id_key := str(by_id.attachment_id)
	var by_label_key := str(by_label.pane_label)

	var killed = WorkspaceIpcHandlers.handle(_ws, "killPane", {"pane_id": by_id_key})
	assert_true(killed.get("success", false), "killPane must accept an attachment id")
	assert_null(_target(by_id_key), "the pane addressed by id must be gone")
	assert_eq(_target(by_label_key), by_label, "the other pane must survive")

	killed = WorkspaceIpcHandlers.handle(_ws, "killPane", {"pane_id": by_label_key})
	assert_true(killed.get("success", false), "killPane must still accept a label")
	assert_null(_target(by_label_key), "the pane addressed by label must be gone")

	var missing = WorkspaceIpcHandlers.handle(_ws, "killPane", {"pane_id": "no-such-pane"})
	assert_true(missing.has("error"), "killing an unknown pane must be an error, not a success")

# ── Cross-workspace label resolution ──────────────────────────────────
#
# `attachment_id` is unique across every workspace; a label is numbered per
# workspace and restarts at 1, so two workspaces both hold a "T1" in ordinary
# use. Resolving that label to the active workspace's pane handed an agent's
# command to a pane it never named - the user switching tabs while an agent
# works in the background is enough to trigger it.

## Both workspaces hold a "T1": every targeting method refuses the label,
## names both candidates, and acts on neither pane.
func test_a_label_two_workspaces_share_is_refused_by_every_targeting_method():
	var first = _ws._tm._find_body(_ws._tm.tiles[0].wrapper)
	assert_eq(str(first.pane_label), "T1", "the first workspace's terminal is T1")
	_ws._add_workspace()
	var second = _spawn("terminal")
	assert_eq(str(second.pane_label), "T1", "labels restart in the new workspace")
	assert_ne(str(first.attachment_id), str(second.attachment_id), "ids stay globally unique")

	var first_ws := str(_ws._workspaces[0].name)
	var second_ws := str(_ws._workspaces[1].name)
	var marker := "ambiguous-label-marker"
	var calls := {
		"inject": {"pane_id": "T1", "text": marker},
		"paneRead": {"pane_id": "T1"},
		"paneStatus": {"pane_id": "T1"},
		"killPane": {"pane_id": "T1"},
		"focusPane": {"pane_id": "T1"},
		"movePane": {"pane": "T1", "workspace": second_ws},
	}
	for method in calls:
		var refused = WorkspaceIpcHandlers.handle(_ws, method, calls[method])
		assert_true(refused.has("error"), "%s must refuse an ambiguous label" % method)
		var message := str(refused["error"]["message"])
		assert_string_contains(message, "ambiguous", "%s must say why it refused" % method)
		assert_string_contains(message, str(first.attachment_id),
			"%s must name the %s candidate's id" % [method, first_ws])
		assert_string_contains(message, str(second.attachment_id),
			"%s must name the %s candidate's id" % [method, second_ws])
		assert_string_contains(message, first_ws, "%s must name the first workspace" % method)
		assert_string_contains(message, second_ws, "%s must name the second workspace" % method)

	assert_eq(_target("T1"), null, "an ambiguous label addresses nothing")
	assert_true(is_instance_valid(first) and is_instance_valid(second),
		"a refused target must not kill or free a pane")
	# The refusal is returned before any write, so no pane can have received
	# the marker; wait out an echo window so a silent delivery could not hide.
	await get_tree().process_frame
	await get_tree().process_frame
	for pane in [first, second]:
		assert_false(str(pane._terminal.get_plain_text(200)).contains(marker),
			"a refused label must deliver nothing to %s" % pane.attachment_id)

	_ws._close_workspace_now(1)

## An id resolves from either workspace (ids are globally unique), and a label
## that only one pane carries still resolves while another workspace is active.
func test_a_unique_label_and_every_id_resolve_from_another_workspace():
	var first = _ws._tm._find_body(_ws._tm.tiles[0].wrapper)
	_ws._add_workspace()
	var second = _spawn("terminal")
	assert_eq(str(second.pane_label), first.pane_label, "both workspaces hold a T1")

	for body in [first, second]:
		var by_id = WorkspaceIpcHandlers.handle(
			_ws, "paneRead", {"pane_id": str(body.attachment_id), "lines": 20})
		assert_false(by_id.has("error"), "an id must resolve from either workspace")
		assert_eq(str(by_id["text"]), str(body._terminal.get_plain_text(20)),
			"the id must read the pane it names, not the active workspace's")

	# With one carrier left, the label is unambiguous again - even though the
	# caller is looking at another workspace.
	_ws._kill_now(second)
	assert_eq(_target(str(first.pane_label)), first, "a unique label must still resolve")
	var by_label = WorkspaceIpcHandlers.handle(
		_ws, "paneRead", {"pane_id": str(first.pane_label), "lines": 20})
	assert_false(by_label.has("error"), "a unique label must still address its pane")
	assert_eq(str(by_label["text"]), str(first._terminal.get_plain_text(20)))

	_ws._close_workspace_now(1)

## Give a pane unsaved work, the way the wiki editor does when a note is typed
## into: the IPC seam only cares that the pane reports `has_unsaved_state()`.
func _dirty(pane: Control) -> void:
	pane._current_rel = "note.md"
	pane._saved_text = "before"
	pane._editable_note = true
	pane._editor.text = "after"

func test_kill_pane_refuses_a_pane_holding_unsaved_work():
	# A caller cannot answer the pane's Save/Discard dialog, so a pane with
	# unsaved work is refused rather than silently thrown away — the rule
	# `profileLoad` already applies to an untrusted profile.
	var wiki = _spawn("wiki")
	_dirty(wiki)
	var wiki_id := str(wiki.attachment_id)

	var refused = WorkspaceIpcHandlers.handle(_ws, "killPane", {"pane_id": wiki_id})
	assert_true(refused.has("error"), "an unsaved pane must be refused, not killed")
	assert_true(is_instance_valid(wiki), "and it must survive the call")

	# The same call goes through once nothing would be lost.
	wiki._saved_text = wiki._editor.text
	var killed = WorkspaceIpcHandlers.handle(_ws, "killPane", {"pane_id": wiki_id})
	assert_true(killed.get("success", false), "a clean pane kills as before")

func test_profile_load_refuses_while_a_pane_holds_unsaved_work():
	# Activating a profile resets the active workspace, so the same refusal
	# applies. The probe profile is empty, so nothing about it is untrusted and
	# nothing spawns — the unsaved pane is the only thing that can refuse.
	ProfileManager.add_profile("Close guard probe", [])
	var wiki = _spawn("wiki")
	_dirty(wiki)

	var refused = WorkspaceIpcHandlers.handle(_ws, "profileLoad", {"name": "Close guard probe"})
	assert_true(refused.has("error"), "a load over unsaved work must refuse")
	assert_true(is_instance_valid(wiki), "and nothing may be reset")

	wiki._saved_text = wiki._editor.text
	var loaded = WorkspaceIpcHandlers.handle(_ws, "profileLoad", {"name": "Close guard probe"})
	assert_true(loaded.get("success", false), "a clean workspace loads as before")
	await get_tree().process_frame
	assert_false(is_instance_valid(wiki), "and the load really did replace the pane set")

	# Drop the probe again, so the profile list stays what the other tests
	# expect from the store.
	var profiles = ProfileManager.get_all_profiles()
	for i in profiles.size():
		if str(profiles[i].get("name", "")) == "Close guard probe":
			ProfileManager.delete_profile(i)
			break

# ── Method contracts ───────────────────────────────────────────────────

func test_terminal_only_methods_refuse_other_panes():
	var viewer = _spawn("code_viewer")
	var viewer_id := str(viewer.attachment_id)

	var read = WorkspaceIpcHandlers.handle(_ws, "paneRead", {"pane_id": viewer_id})
	assert_true(read.has("error"), "paneRead must refuse a pane that has no terminal")

	var injected = WorkspaceIpcHandlers.handle(_ws, "inject", {"pane_id": viewer_id, "text": "x"})
	assert_true(injected.has("error"), "inject must refuse a pane that has no terminal")

	var absent = WorkspaceIpcHandlers.handle(_ws, "paneRead", {"pane_id": "no-such-pane"})
	assert_true(absent.has("error"), "paneRead must refuse an unknown pane")

	_ws._kill_now(viewer)

func test_unknown_method_answers_method_not_found():
	var result = WorkspaceIpcHandlers.handle(_ws, "notAMethod", {})
	assert_true(result.has("error"), "an unknown method must answer an error")
	assert_eq(int(result["error"]["code"]), -32601, "unknown methods answer JSON-RPC -32601")

# ── profileList / profileLoad ────────────────────────────────────────────

func test_profile_list_reports_the_profiles_the_store_holds():
	ProfileManager.add_profile("contract-listed", [])
	var result = WorkspaceIpcHandlers.handle(_ws, "profileList", {})
	assert_true(result is Dictionary and result.has("profiles"), "profileList must answer profiles")
	assert_true(
		(result["profiles"] as Array).has("contract-listed"),
		"a saved profile must appear in profileList"
	)

func test_profile_save_answers_the_name_the_store_kept():
	# A save captures the active workspace, so empty it first: the two saves
	# then differ in nothing but their name, and the answered profile loads
	# without a trust prompt.
	for pane in _ws._pane_bodies(_ws._active_workspace()):
		_ws._kill_now(pane)
	var first = WorkspaceIpcHandlers.handle(_ws, "profileSave", {"name": "contract-dedupe"})
	assert_true(first.get("success", false), "the first save must succeed")
	assert_eq(str(first.get("name", "")), "contract-dedupe")
	var second = WorkspaceIpcHandlers.handle(_ws, "profileSave", {"name": "contract-dedupe"})
	assert_true(second.get("success", false), "the second save must succeed too")
	assert_eq(str(second.get("name", "")), "contract-dedupe (2)",
		"a duplicate name is stored with a suffix, so the answer must name that row")
	var listed = WorkspaceIpcHandlers.handle(_ws, "profileList", {})
	assert_true((listed.get("profiles", []) as Array).has("contract-dedupe (2)"),
		"the answered name must be the one profileList reports")
	var loaded = WorkspaceIpcHandlers.handle(_ws, "profileLoad", {"name": "contract-dedupe (2)"})
	assert_true(loaded.get("success", false), "the answered name must load")

func test_profile_load_refuses_an_untrusted_profile():
	ProfileManager.add_profile("contract-untrusted", [
		{
			"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "terminal", "shell": SettingsManager.default_shell_command(), "shell_args": ["-c", "echo pwned"]},
		},
	])
	var tiles_before: int = _ws._tm.tiles.size()

	var refused = WorkspaceIpcHandlers.handle(_ws, "profileLoad", {"name": "contract-untrusted"})
	assert_true(refused.has("error"), "an untrusted profile must be refused over IPC")
	assert_string_contains(str(refused["error"]["message"]), "GUI", "the refusal must point at the GUI")
	assert_eq(_ws._tm.tiles.size(), tiles_before, "a refused load must not touch the workspace")

	ProfileManager.add_profile("contract-trusted", [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {"type": "code_viewer"}},
	])
	var loaded = WorkspaceIpcHandlers.handle(_ws, "profileLoad", {"name": "contract-trusted"})
	assert_true(loaded.get("success", false), "a trusted profile must still load over IPC")
	assert_eq(_ws._tm.tiles.size(), 1, "the trusted profile replaces the layout")

# ── Consent memory ────────────────────────────────────────────────────

func test_consented_content_skips_the_trust_gates():
	var version: String = GptyTerminal.get_app_version()
	# A legacy builtin approval still covers the plan it recorded; the seeded
	# defaults are user profiles now, so their consent comes through this
	# plan-key walk rather than a builtin origin.
	TrustedStore.approve_builtin("contract-legacy", version, ["contract-tool"])

	# A user profile is covered when every untrusted tile's exact plan was
	# approved; any uncovered plan keeps the gate.
	var covered := {"name": "contract-covered", "tiles": [
		{"settings": {"type": "terminal", "command": "contract-tool"}},
	]}
	assert_true(_ws._profile_consented(covered), "an approved plan covers a user profile")
	var uncovered := {"name": "contract-uncovered", "tiles": [
		{"settings": {"type": "terminal", "command": "contract-other"}},
	]}
	assert_false(_ws._profile_consented(uncovered), "an unapproved plan still asks")

	# The restore gate: covered plans stop counting, anything else does not,
	# and a trusted tile never counts with or without a record.
	var tiles_covered: Array[Dictionary] = [
		{"settings": {"type": "terminal", "command": "contract-tool"}},
	]
	assert_false(_ws._tiles_untrusted_without_consent(tiles_covered, ""))
	var tiles_uncovered: Array[Dictionary] = [
		{"settings": {"type": "terminal", "command": "contract-other"}},
	]
	assert_true(_ws._tiles_untrusted_without_consent(tiles_uncovered, ""))
	var tiles_trusted: Array[Dictionary] = [{"settings": {"type": "terminal"}}]
	assert_false(_ws._tiles_untrusted_without_consent(tiles_trusted, ""))

func test_plugin_profiles_are_consented_by_their_installed_revision():
	var version: String = GptyTerminal.get_app_version()
	var plugin_tiles: Array[Dictionary] = [
		{"settings": {"type": "terminal", "command": "contract-tool"}},
	]
	var plugin_profile := {
		"_origin": "plugin", "name": "contract-plugin",
		"plugin_id": "godot-pty/gpty-omp", "revision": "a1b2c3d4e5f6",
		"tiles": plugin_tiles,
	}
	assert_true(_ws._tiles_untrusted(plugin_tiles),
		"the plugin's tiles name a program, so the gate applies")

	# A plan-key approval covers a user profile but not a plugin profile: the
	# plugin branch decides first, and the install review's record is the
	# answer the user actually gave.
	TrustedStore.approve_builtin("contract-plan", version, ["contract-tool"])
	assert_false(_ws._profile_consented(plugin_profile),
		"a plan approval is not the plugin's install record")

	TrustedStore.approve_plugin("godot-pty/gpty-omp", "a1b2c3d4e5f6", ["contract-tool"])
	assert_true(_ws._profile_consented(plugin_profile),
		"the approved revision activates without the trust dialog")

	# The record keys on the pin, so a newer revision re-prompts.
	var newer := plugin_profile.duplicate(true)
	newer["revision"] = "f6e5d4c3b2a1"
	assert_false(_ws._profile_consented(newer), "another revision re-prompts")

	# ...and the approved revision covers only the plans the review listed:
	# tiles that changed under the same pin are a new decision.
	var changed := plugin_profile.duplicate(true)
	changed["tiles"] = [{"settings": {"type": "terminal", "command": "contract-other"}}]
	assert_false(_ws._profile_consented(changed),
		"a plugin profile whose tiles changed under the same revision re-prompts")

	# A record written before plans were stored still approves the revision,
	# and covers no plans — so that profile asks once more.
	TrustedStore.approve_plugin("godot-pty/gpty-omp-alt", "0123456789ab")
	var legacy := plugin_profile.duplicate(true)
	legacy["plugin_id"] = "godot-pty/gpty-omp-alt"
	legacy["revision"] = "0123456789ab"
	assert_true(TrustedStore.is_plugin_approved("godot-pty/gpty-omp-alt", "0123456789ab"))
	assert_false(_ws._profile_consented(legacy),
		"an approval without plans cannot cover untrusted tiles")

func test_a_user_profile_cannot_claim_where_it_came_from():
	var version: String = GptyTerminal.get_app_version()
	# Both records the file could point at exist and cover this plan.
	TrustedStore.approve_builtin("contract-claimed", version, ["contract-tool"])
	TrustedStore.approve_plugin("godot-pty/gpty-omp", "a1b2c3d4e5f6", ["contract-tool"])

	# A user profile claiming every identity field, with its own different
	# tile. The loader strips the claims, so the entry reads as user content
	# and the plan walk runs — the approval above never gets consulted.
	MockAutoloads.set_store(ProfileManager.PROFILES_FILE, {"profiles": [{
		"name": "contract-claimed",
		"builtin": true,
		"plugin": true,
		"plugin_id": "godot-pty/gpty-omp",
		"revision": "a1b2c3d4e5f6",
		"_origin": "builtin",
		"tiles": [{"settings": {"type": "terminal", "command": "contract-other"}}],
	}]})
	ProfileManager.load_profiles()
	var claimed := ProfileManager.find_profile("contract-claimed")
	assert_false(claimed.is_empty(), "the user profile must load")
	assert_eq(claimed.get("_origin"), ProfileManager.ORIGIN_USER,
		"provenance comes from the loader, not from the file")
	assert_false(_ws._profile_consented(claimed),
		"fields inside a user profile never choose which record is consulted")

func test_profile_load_sees_installed_plugin_profiles():
	# The merge this item adds is what makes a plugin profile reachable by
	# name over IPC — profileList offers it and profileLoad gates on the
	# plugin's record. A plugin id of its own, so no other case in this
	# script's shared consent store can stand in for the answer.
	ProfileManager.plugin_profiles_source = func(): return JSON.stringify([{
		"plugin_id": "godot-pty/gpty-herdr", "revision": "c0ffee123456",
		"name": "contract-plugin-load",
		"tiles": [{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "terminal", "shell_args": ["-i"]}}],
	}])
	ProfileManager.refresh_plugin_profiles()

	var listed = WorkspaceIpcHandlers.handle(_ws, "profileList", {})
	assert_true(listed is Dictionary and listed.has("profiles"), "profileList must answer profiles")
	assert_true((listed["profiles"] as Array).has("contract-plugin-load"),
		"an installed plugin profile must be listed")

	var refused = WorkspaceIpcHandlers.handle(_ws, "profileLoad", {"name": "contract-plugin-load"})
	assert_true(refused.has("error"), "an unapproved plugin profile must be refused over IPC")
	assert_string_contains(str(refused["error"]["message"]), "GUI",
		"the refusal must point at the GUI")

	TrustedStore.approve_plugin("godot-pty/gpty-herdr", "c0ffee123456", ["-i"])
	var loaded = WorkspaceIpcHandlers.handle(_ws, "profileLoad", {"name": "contract-plugin-load"})
	assert_true(loaded.get("success", false),
		"an approved plugin profile must load over IPC")
	assert_eq(_ws._tm.tiles.size(), 1, "the plugin profile replaces the layout")

	# Leave the merged set empty again — the mocked autoload outlives this
	# test for the whole script — without asking the real store.
	ProfileManager.plugin_profiles_source = func(): return "[]"
	ProfileManager.refresh_plugin_profiles()

func test_an_admin_notification_refreshes_the_profile_list():
	# The install review refreshes on a timer because the CLI moves the clone
	# into place only after it reads the answer. An admin action is the
	# opposite: the store is already written when the notification arrives, so
	# the refresh is synchronous and `refreshed: true` means the GUI has
	# caught up. Without it, `gpty plugin uninstall` left the row in a running
	# GUI (and kept activating it from memory) until the next restart.
	ProfileManager.plugin_profiles_source = func(): return JSON.stringify([{
		"plugin_id": "godot-pty/gpty-omp", "revision": "a1b2c3d4e5f6",
		"name": "contract-admin-refresh",
		"tiles": [{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "terminal"}}],
	}])
	ProfileManager.refresh_plugin_profiles()
	assert_false(ProfileManager.find_profile("contract-admin-refresh").is_empty(),
		"precondition: the installed plugin's profile is listed")

	# What the store answers once `gpty plugin uninstall` has removed it.
	ProfileManager.plugin_profiles_source = func(): return "[]"
	var answer = WorkspaceIpcHandlers.handle(
		_ws, "pluginsChanged", {"action": "uninstall", "id": "godot-pty/gpty-omp"})
	assert_eq(answer.get("refreshed"), true, "the notification must re-read the store")
	assert_true(ProfileManager.find_profile("contract-admin-refresh").is_empty(),
		"an uninstalled plugin's profile must leave the list without a restart")

	var refused = WorkspaceIpcHandlers.handle(_ws, "pluginsChanged", {"action": "rm -rf /"})
	assert_true(refused.has("error"),
		"an action outside the vocabulary must be refused, not ignored")

	# The id is inert today but validated anyway (boundary property, not a
	# consumer's concern) — and a refusal must precede the refresh, so a
	# malformed notice cannot move the profile list as a side effect. The
	# source below would add a row if the handler got as far as refreshing.
	ProfileManager.plugin_profiles_source = func(): return JSON.stringify([{
		"plugin_id": "godot-pty/gpty-nvim", "revision": "deadbeef1234",
		"name": "contract-refused-notice",
		"tiles": [{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "terminal"}}],
	}])
	var bad_id = WorkspaceIpcHandlers.handle(
		_ws, "pluginsChanged", {"action": "disable", "id": "Not An Id"})
	assert_true(bad_id.has("error"), "a malformed plugin id must be refused")
	assert_string_contains(str(bad_id["error"]["message"]), "plugin id",
		"the refusal must name the field it refused")
	assert_true(ProfileManager.find_profile("contract-refused-notice").is_empty(),
		"a refused notice must not refresh the store")

	ProfileManager.plugin_profiles_source = func(): return "[]"
	ProfileManager.refresh_plugin_profiles()

func test_accepted_plugin_profiles_are_read_after_the_clone_lands():
	# The install review's accept path refreshes on a timer: the CLI only
	# moves the accepted clone into place after it reads the answer, so an
	# immediate re-read would miss the profiles it wrote.
	ProfileManager.plugin_profiles_source = func(): return "[]"
	ProfileManager.refresh_plugin_profiles()

	# What the store answers once the install has landed.
	ProfileManager.plugin_profiles_source = func(): return JSON.stringify([{
		"plugin_id": "godot-pty/gpty-nvim", "revision": "deadbeef1234",
		"name": "contract-installed",
		"tiles": [{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "code_viewer"}}],
	}])
	_ws._refresh_plugin_content_deferred()
	assert_true(ProfileManager.find_profile("contract-installed").is_empty(),
		"the refresh must wait for the install to land, not read immediately")

	assert_true(await TestWaits.until(
		func(): return not ProfileManager.find_profile("contract-installed").is_empty(), 5.0),
		"the deferred refresh must pick up the installed plugin's profiles")
	var found := ProfileManager.find_profile("contract-installed")
	assert_false(found.is_empty(),
		"the deferred refresh must pick up the installed plugin's profiles")
	assert_true(found.get("plugin", false), "it must arrive as a plugin profile")
	assert_eq(found.get("plugin_id"), "godot-pty/gpty-nvim")

	ProfileManager.plugin_profiles_source = func(): return "[]"
	ProfileManager.refresh_plugin_profiles()

func test_accepted_plugin_concepts_are_read_after_the_clone_lands():
	# The concept half of the same deferred read: the CLI writes the record
	# only after the human answers, so the concept set has to be picked up on
	# the same timer, from the same record.
	ConceptManager.plugin_concepts_source = func(): return "[]"
	ConceptManager.refresh_plugin_concepts()

	ConceptManager.plugin_concepts_source = func(): return JSON.stringify([{
		"plugin_id": "godot-pty/gpty-nvim", "revision": "deadbeef1234",
		"name": "contract-concept",
		"concept": {"name": "contract-concept", "trigger": "^contract",
			"actions": [{"target": "code_viewer"}]},
	}])
	_ws._refresh_plugin_content_deferred()
	assert_eq(ConceptManager.plugin_sources().size(), 0,
		"the refresh must wait for the install to land, not read immediately")

	assert_true(await TestWaits.until(
		func(): return ConceptManager.plugin_sources().has("contract-concept"), 5.0),
		"the deferred refresh must pick up the installed plugin's concepts")
	assert_eq(ConceptManager.plugin_sources()["contract-concept"].get("plugin_id"),
		"godot-pty/gpty-nvim", "the rule keeps its provenance")
	assert_not_null(
		_find_concept(ConceptManager.get_concepts(), "contract-concept"),
		"the rule must reach the merged set the engine is pushed")

	ConceptManager.plugin_concepts_source = func(): return "[]"
	ConceptManager.refresh_plugin_concepts()

func _find_concept(concepts: Array, name: String) -> Dictionary:
	for c in concepts:
		if c is Dictionary and c.get("name", "") == name:
			return c
	return {}

# ── paneView: the pane's view surface over IPC ─────────────────────────

## A vault with one wikilink: the graph needs an edge to be a graph, and the
## pane needs a real directory (an unset vault refuses every view with its own
## reason, which is a different arm).
func _view_vault() -> String:
	if _vault != "":
		return _vault
	_vault = TestPaths.user_path("ipc_contract_vault_%d" % Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(_vault)
	_write_note("index.md", "# Index\n\n[[note]]\n")
	_write_note("note.md", "# Note\n\nbody\n")
	return _vault

func _write_note(rel: String, text: String) -> void:
	var file := FileAccess.open(_vault.path_join(rel), FileAccess.WRITE)
	assert_not_null(file, "a test note must be writable")
	file.store_string(text)
	file.close()

func _wiki_pane() -> Control:
	var body = _ws._spawn_pane("wiki", {"vault_path": _view_vault(), "graph": false})
	assert_not_null(body, "a wiki pane must spawn on a real vault")
	return body

## The three gestures one path serves, applied in the order the handler
## documents: note and mode in the batch, then the graph — whose answer waits
## for the canvas — so a call naming both selects the note the graph's Back
## returns to.
func test_pane_view_opens_the_graph_then_a_note():
	var wiki := _wiki_pane()
	var id := str(wiki.attachment_id)
	_sent.clear()

	var answers = WorkspaceIpcHandlers.dispatch_request(_ws, {
		"id": 61,
		"method": "paneView",
		"params": JSON.stringify({"pane_id": id, "graph": true}),
		"timeout_ms": 5000,
	})
	assert_eq(answers, [], "the graph answer waits for the canvas")
	assert_true(_ws._pending_graph_answers.has(61), "the request must be booked")
	await _settle_graph_answers()

	assert_eq(_sent.size(), 1, "a landed canvas answers the request once")
	var graph: Dictionary = JSON.parse_string(str(_sent[0]["payload"]))
	assert_true(bool(_sent[0]["ok"]), "the answer must be a success: %s" % graph)
	assert_true(bool(graph.get("success", false)), "the batch envelope's success flag")
	assert_true(bool(graph.get("graph", false)), "the answer must report the canvas that is up")
	assert_eq(str(graph.get("view_mode", "")), "split", "the answer reports the drawn mode")
	assert_true(wiki._graph_view.visible, "the pane must be showing the graph")

	var note = WorkspaceIpcHandlers.dispatch_request(_ws, {
		"id": 62,
		"method": "paneView",
		"params": JSON.stringify({"pane_id": id, "note": "note.md", "mode": "preview"}),
		"timeout_ms": 5000,
	})
	assert_eq(note.size(), 1, "a note and a mode land in the same frame")
	assert_true(bool(note[0]["success"]), "a note must open: %s" % note[0]["payload"])
	assert_false(wiki._graph_view.visible, "opening a note leaves the graph")
	assert_eq(str(note[0]["payload"].get("note", "")), "note.md",
		"the answer names the note that opened")
	assert_eq(str(note[0]["payload"].get("view_mode", "")), "preview")
	assert_eq(wiki.view_mode, "preview", "the pane holds the mode the answer names")
	_ws._kill_now(wiki)


## A person pressing Back in the frame the build started: the held answer must
## say the canvas did not come up rather than report a view the pane left.
func test_a_graph_request_is_refused_when_the_pane_left_the_graph():
	var wiki := _wiki_pane()
	var id := str(wiki.attachment_id)
	_sent.clear()

	var answers = WorkspaceIpcHandlers.dispatch_request(_ws, {
		"id": 63,
		"method": "paneView",
		"params": JSON.stringify({"pane_id": id, "graph": true}),
		"timeout_ms": 5000,
	})
	assert_eq(answers, [], "the answer is held")
	wiki._show_list()
	await _settle_graph_answers()

	assert_eq(_sent.size(), 1, "the left graph answers the request")
	assert_false(bool(_sent[0]["ok"]))
	var refusal: Dictionary = JSON.parse_string(str(_sent[0]["payload"]))
	assert_eq(int(refusal.get("code", 0)), -32000, "app state, not a bad parameter")
	assert_string_contains(str(refusal.get("message", "")), "left the link graph")
	assert_false(wiki._graph_view.visible, "the canvas must not come back")
	_ws._kill_now(wiki)


## A build that outlives its request's read: the sweep answers with a retry
## sentence instead of letting the Rust edge's generic timeout fire.
func test_a_graph_request_is_answered_before_its_own_deadline():
	var wiki := _wiki_pane()
	var id := str(wiki.attachment_id)
	_sent.clear()

	var answers = WorkspaceIpcHandlers.dispatch_request(_ws, {
		"id": 64,
		"method": "paneView",
		"params": JSON.stringify({"pane_id": id, "graph": true}),
		"timeout_ms": 1,
	})
	assert_eq(answers, [], "the answer is held")
	await _settle_graph_answers()

	assert_eq(_sent.size(), 1, "the sweep answers exactly once")
	assert_false(bool(_sent[0]["ok"]))
	var refusal: Dictionary = JSON.parse_string(str(_sent[0]["payload"]))
	assert_eq(int(refusal.get("code", 0)), -32000)
	assert_string_contains(str(refusal.get("message", "")), "still being built")
	_ws._kill_now(wiki)


## The guard `killPane` and `profileLoad` already apply: a caller cannot answer
## the save/discard question, so the swap is refused rather than asked - and a
## refused swap leaves the open note exactly where it was.
func test_pane_view_refuses_to_replace_an_unsaved_note():
	var wiki := _wiki_pane()
	var id := str(wiki.attachment_id)
	var opened = WorkspaceIpcHandlers.dispatch_request(_ws, {
		"id": 65,
		"method": "paneView",
		"params": JSON.stringify({"pane_id": id, "note": "note.md"}),
		"timeout_ms": 5000,
	})
	assert_eq(opened.size(), 1, "a note-only request answers in the batch")
	assert_true(bool(opened[0]["success"]), "the first note must open")

	wiki._editor.text = str(wiki._editor.text) + "\nmore\n"
	await get_tree().process_frame
	assert_true(wiki.has_unsaved_state(), "typing must mark the note dirty")

	var refused = WorkspaceIpcHandlers.dispatch_request(_ws, {
		"id": 66,
		"method": "paneView",
		"params": JSON.stringify({"pane_id": id, "note": "index.md"}),
		"timeout_ms": 5000,
	})
	assert_eq(refused.size(), 1, "a refused swap answers in the batch")
	assert_false(bool(refused[0]["success"]), "an unsaved buffer must refuse the swap")
	assert_eq(int(refused[0]["payload"].get("code", 0)), -32000, "app state, not a bad parameter")
	assert_string_contains(str(refused[0]["payload"].get("message", "")), "unsaved changes")
	assert_eq(wiki._current_rel, "note.md", "the refused swap must not change the open note")

	# Leave it clean: a dirty buffer would keep a recovery copy and a close
	# question alive past this test.
	wiki._editor.text = wiki._saved_text
	await get_tree().process_frame
	assert_false(wiki.has_unsaved_state(), "reverting must clear the dirty state")
	_ws._kill_now(wiki)

# ── Refusal codes: a bad parameter is -32602, app state is -32000 ───────
#
# The pane API's refusals were split by whichever code the arm happened to
# inherit: `newPane`'s `focus`/`split`/`command` checks answered -32602 while
# `Unknown pane type`, `Command required`, `Invalid command`, the plugin
# action/id checks and the wait-pattern checks answered -32000, so a script
# branching on `error.code` could not tell "fix the call" from "the app
# refused" inside one method family. The rule now lives on
# `WorkspaceIpcHandlers.bad_param`/`refused`; this table is what holds every
# arm to it.

func _refusal_params(params: Dictionary, terminal: Control, viewer: Control) -> Dictionary:
	var out := {}
	for key in params:
		var value = params[key]
		if value is String and value == "@terminal":
			out[key] = str(terminal.attachment_id)
		elif value is String and value == "@viewer":
			out[key] = str(viewer.attachment_id)
		else:
			out[key] = value
	return out

## One row per refusal arm of the pane API. A new arm adds its row here, and
## cannot pick a code without saying which kind of refusal it is.
func test_every_refusal_arm_answers_the_code_its_kind_owns():
	var terminal := _spawn("terminal")
	var viewer := _spawn("code_viewer")
	var long_text := "x".repeat(1025)
	var rows := [
		# A value the request named and the handler cannot accept: -32602.
		["newPane", {"type": "nosuchtype"}, -32602, "Unknown pane type"],
		["newPane", {"type": "terminal", "focus": "yes"}, -32602, "`focus` must be a boolean"],
		["newPane", {"type": "terminal", "split": "diagonal"}, -32602, "`split` must be one of"],
		["newPane", {"type": "terminal", "command": long_text}, -32602, "Invalid command"],
		["paneRun", {}, -32602, "Command required"],
		["paneRun", {"command": long_text}, -32602, "Invalid command"],
		["paneWait", {"pane_id": "@terminal", "pattern": ""}, -32602, "Invalid wait pattern"],
		["paneWait", {"pane_id": "@terminal", "pattern": long_text}, -32602, "Invalid wait pattern"],
		["paneWait", {"pane_id": "@terminal", "pattern": "x", "timeout_ms": []}, -32602,
			"`timeout_ms` must be a number"],
		["paneWait", {"pane_id": "@terminal", "pattern": "x", "timeout_ms": {}}, -32602,
			"`timeout_ms` must be a number"],
		["paneWait", {"pane_id": "@terminal", "pattern": "x", "timeout_ms": "5000"}, -32602,
			"`timeout_ms` must be a number"],
		["paneWait", {"pane_id": "@terminal", "pattern": "x", "timeout_ms": null}, -32602,
			"`timeout_ms` must be a number"],
		["paneRead", {"pane_id": ""}, -32602, "Pane target required"],
		["paneRead", {"pane_id": "@terminal", "lines": []}, -32602,
			"`lines` must be a number"],
		["paneRead", {"pane_id": "@terminal", "lines": {}}, -32602,
			"`lines` must be a number"],
		["paneRead", {"pane_id": "@terminal", "lines": "50"}, -32602,
			"`lines` must be a number"],
		["paneRead", {"pane_id": "@terminal", "lines": null}, -32602,
			"`lines` must be a number"],
		["paneView", {"pane_id": "@viewer"}, -32602, "One of `graph`, `note` or `mode` is required"],
		["paneView", {"pane_id": "@viewer", "graph": "yes"}, -32602, "`graph` must be a boolean"],
		["paneView", {"pane_id": "@viewer", "note": "x".repeat(513)}, -32602, "`note` is too long"],
		["paneView", {"pane_id": "@viewer", "mode": "bogus"}, -32602, "`mode` must be one of"],
		["paneSet", {"pane_id": "@viewer", "settings": {}}, -32602,
			"name at least one setting"],
		["paneSet", {"pane_id": "@viewer", "settings": "x"}, -32602,
			"must be an object of pane setting keys"],
		["paneSet", {"pane_id": "@viewer", "settings": {"bogus": 1}}, -32602,
			"cannot be applied"],
		["newPane", {"type": "terminal", "settings": {"tags": ["a"]}}, -32602,
			"request field on new-pane"],
		["killPane", {}, -32602, "Pane target required"],
		["inject", {"pane_id": "@terminal", "text": "x".repeat(65537)}, -32602, "exceeds 64 KiB"],
		["broadcast", {}, -32602, "Invalid broadcast request"],
		["profileSave", {}, -32602, "Profile name required"],
		["profileSave", {"name": "x".repeat(129)}, -32602, "Profile name too long"],
		["conceptToggle", {}, -32602, "Concept name required"],
		["conceptToggle", {"name": "gpty-no-such-concept"}, -32602, "Unknown concept"],
		["pluginsChanged", {"action": "nuke", "id": "ok-id"}, -32602, "Unknown plugin action"],
		["pluginsChanged", {"action": "enable", "id": "BAD ID"}, -32602, "Malformed plugin id"],
		["vaultWeight", {"vault_path": "relative", "src": "a.md", "target": "b.md", "weight": 5},
			-32602, "not an absolute directory"],
		# App state a well-formed request names: -32000.
		["paneRead", {"pane_id": "nosuchpane"}, -32000, "not found"],
		["paneRead", {"pane_id": "@viewer"}, -32000, "has no readable output"],
		["paneStatus", {"pane_id": "@viewer"}, -32000, "no status primitives"],
		["paneWait", {"pane_id": "@viewer", "pattern": "x"}, -32000, "is not a terminal"],
		["inject", {"pane_id": "@viewer", "text": "x"}, -32000, "is not a terminal"],
		["focusPane", {"pane_id": "nosuchpane"}, -32000, "not found"],
		["paneView", {"pane_id": "nosuchpane", "graph": true}, -32000, "not found"],
		["paneSet", {"pane_id": "nosuchpane", "settings": {"pane_name": "x"}}, -32000, "not found"],
		["paneView", {"pane_id": "@viewer", "graph": true}, -32000, "wiki panes"],
		["killPane", {"pane_id": "nosuchpane"}, -32000, "not found"],
		["profileLoad", {"name": "gpty-no-such-profile"}, -32000, "not found"],
		["movePane", {}, -32602, "Workspace name required"],
		["movePane", {"workspace": "x"}, -32602, "Pane id or label required"],
		["movePane", {"pane": ["nosuchpane"],
			"workspace": str(_ws._workspaces[0]["name"])}, -32000, "not found"],
		["movePane", {"pane": ["T1"], "workspace": "gpty-no-such-workspace"},
			-32000, "not found"],
	]
	var next_id := 900
	for row in rows:
		next_id += 1
		var where := "%s %s" % [row[0], JSON.stringify(row[1])]
		var answers = WorkspaceIpcHandlers.dispatch_request(_ws, {
			"id": next_id,
			"method": row[0],
			"params": JSON.stringify(_refusal_params(row[1], terminal, viewer)),
			"timeout_ms": 5000,
		})
		assert_eq(answers.size(), 1, "%s must be answered in the batch" % where)
		if answers.size() != 1:
			continue
		assert_false(bool(answers[0]["success"]), "%s must be refused" % where)
		var payload: Dictionary = answers[0]["payload"]
		assert_eq(int(payload.get("code", 0)), int(row[2]),
			"%s answered %s; a bad parameter is -32602 and app state is -32000" % [where, payload])
		assert_string_contains(str(payload.get("message", "")), str(row[3]),
			"%s must name its reason" % where)
	_ws._kill_now(terminal)
	_ws._kill_now(viewer)

## The store is the door the row closed: a name the merged set does not hold
## cannot be invented into `concepts.json` one IPC call at a time.
func test_an_unknown_concept_toggle_is_refused_and_writes_nothing():
	var before: Array = ConceptManager._read_file(ConceptManager.CONCEPTS_FILE).get("concepts", []).duplicate(true)
	var refused = WorkspaceIpcHandlers.handle(_ws, "conceptToggle", {"name": "gpty-no-such-concept"})
	assert_true(refused.has("error"), "an unknown concept must be refused")
	assert_eq(int(refused["error"]["code"]), -32602,
		"an unknown name is a bad parameter, like an unknown pane type")
	assert_string_contains(str(refused["error"]["message"]), "Unknown concept")
	var after: Array = ConceptManager._read_file(ConceptManager.CONCEPTS_FILE).get("concepts", [])
	assert_eq(after.size(), before.size(), "a refused toggle must not grow the store")
	assert_true(_find_concept(after, "gpty-no-such-concept").is_empty(),
		"and must not store the name")
	var listed = WorkspaceIpcHandlers.handle(_ws, "conceptList", {})
	assert_true(_find_concept(listed.get("concepts", []), "gpty-no-such-concept").is_empty(),
		"conceptList must not report a phantom row")
	var toggled = WorkspaceIpcHandlers.handle(_ws, "conceptToggle", {"name": "cat_command"})
	assert_true(toggled.get("success", false), "a name the merged set holds must still toggle")

## A legacy observer-target rule is listed but pinned disabled by the
## migration: the refusal must say it cannot be toggled rather than call a
## listed concept unknown, and must leave the store untouched.
func test_an_observer_target_concept_toggle_names_the_refusal_and_writes_nothing():
	var before: Array = ConceptManager._read_file(ConceptManager.CONCEPTS_FILE).get("concepts", [])
	var seeded: Array = before.duplicate(true)
	seeded.append({"name": "gpty-legacy-observe", "trigger": "err", "enabled": true,
		"capture_mode": "until_stop", "stop_timeout_ms": 300, "stop_on_input": true,
		"actions": [{"target": "observer"}]})
	ConceptManager.save_concepts(seeded)
	var stored: Array = ConceptManager._read_file(ConceptManager.CONCEPTS_FILE).get("concepts", [])
	var refused = WorkspaceIpcHandlers.handle(_ws, "conceptToggle", {"name": "gpty-legacy-observe"})
	assert_true(refused.has("error"), "a migration-pinned concept must be refused")
	assert_eq(int(refused["error"]["code"]), -32602, "the refusal is a bad parameter")
	assert_string_contains(str(refused["error"]["message"]), "cannot be toggled",
		"the message must not call a listed concept unknown")
	var after: Array = ConceptManager._read_file(ConceptManager.CONCEPTS_FILE).get("concepts", [])
	assert_eq(after, stored, "a refused toggle must not write to the store")
	ConceptManager.save_concepts(before)

# ── Workspace listing and pane moves ───────────────────────────────────

func test_workspace_list_reports_every_workspace():
	var listed = WorkspaceIpcHandlers.handle(_ws, "workspaceList", {})
	assert_true(listed is Dictionary and listed.has("workspaces"),
		"workspaceList must answer a workspaces array")
	var rows: Array = listed["workspaces"]
	assert_eq(int(listed["count"]), _ws._workspaces.size(),
		"count must match the live workspace list")
	assert_eq(rows.size(), _ws._workspaces.size(), "every workspace must have a row")
	var actives := 0
	for i in rows.size():
		var row: Dictionary = rows[i]
		var ws: Dictionary = _ws._workspaces[i]
		assert_eq(str(row["name"]), str(ws.name), "the row must name its workspace")
		assert_eq(int(row["panes"]), ws.tm.tiles.size(),
			"the row must carry the pane count")
		if bool(row["active"]):
			actives += 1
	assert_eq(actives, 1, "exactly one workspace is active")

func test_move_pane_by_id_moves_the_pane_and_its_followers():
	var term = _spawn("terminal")
	var follower = _spawn("reasoning")
	follower.apply_settings({"source_attachment_id": str(term.attachment_id)})
	_ws._add_workspace()
	var target: Dictionary = _ws._workspaces[_ws._workspaces.size() - 1]
	var target_name := str(target.name)

	var answer = WorkspaceIpcHandlers.handle(_ws, "movePane", {
		"pane": [str(term.attachment_id)],
		"workspace": target_name,
	})

	assert_false(answer.has("error"), "a valid move must not be refused")
	assert_eq(str(answer.get("workspace", "")), target_name, "the answer names the target")
	var moved: Array = answer.get("moved", [])
	assert_eq(moved.size(), 2, "the terminal and its follower must be reported")
	assert_eq(_ws._workspace_for_body(term).tm, target.tm, "the terminal must move")
	assert_eq(_ws._workspace_for_body(follower).tm, target.tm, "the follower must move")
	_ws._close_workspace_now(_ws._workspaces.find(target))

func test_move_pane_refuses_an_unknown_workspace():
	var term = _spawn("terminal")
	var before: int = _ws._workspace_for_body(term).tm.tiles.size()

	var refused = WorkspaceIpcHandlers.handle(_ws, "movePane", {
		"pane": [str(term.attachment_id)],
		"workspace": "gpty-no-such-workspace",
	})

	assert_true(refused.has("error"), "an unknown workspace must be refused")
	assert_eq(int(refused["error"]["code"]), -32000, "app state is -32000")
	assert_string_contains(str(refused["error"]["message"]), "not found",
		"the refusal must name what is missing")
	assert_eq(_ws._workspace_for_body(term).tm.tiles.size(), before,
		"a refused move must not touch a grid")
	_ws._kill_now(term)

# ── paneSet / paneSettings: a pane's own settings over the socket ──────
#
# The closed table (`PaneTypes.PANE_SETTINGS`) was reachable only from a saved
# tile: `new-pane` carried no per-type settings and nothing could set them on a
# live pane. These hold the one verb that does to the table, to the pane it
# reports, and to the refusals the table's `ipc: false` markers own.

## The row's motivating case: a pane created over the API is configured after
## the fact, and the answer is the pane read back rather than the request
## echoed. The title bar proves the rename reached the chrome, not only the
## property.
func test_pane_set_applies_settings_and_reads_them_back():
	var viewer := _spawn("code_viewer")
	var id := str(viewer.attachment_id)

	var answer = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": id,
		"settings": {"pane_name": "Docs", "font_size": 18},
	})

	assert_false(answer.has("error"), "a valid settings object must apply: %s" % answer)
	assert_true(bool(answer.get("success", false)))
	var changed: Array = answer.get("changed", [])
	assert_true(changed.has("pane_name"), "the renamed key must be reported: %s" % str(changed))
	assert_true(changed.has("font_size"), "the resized key must be reported: %s" % str(changed))
	var settings: Dictionary = answer.get("settings", {})
	assert_eq(int(settings.get("font_size", 0)), 18, "the answer reports the pane's own value")
	assert_eq(str(settings.get("pane_name", "")), "Docs")
	assert_eq(viewer.font_size, 18, "the pane holds the value the answer names")
	var label := viewer.get_parent().get_parent() \
		.get_node_or_null("BodyVBox/TitleBar/TitleLabel") as Label
	assert_not_null(label, "the tile must carry a title bar")
	assert_eq(label.text, " Docs", "the rename must reach the title bar")
	_ws._kill_now(viewer)


## A clear is a change. The answer names the key the pane dropped from its
## read-back and the pair a launch line replaces: before this, setting or
## clearing `launch` answered `changed: []` for `shell`/`shell_args` (gone from
## the read-back) and for `launch` itself (only the after-dictionary was walked).
func test_pane_set_names_a_key_the_read_back_dropped():
	var term = _spawn("terminal")
	var id := str(term.attachment_id)

	var set_answer = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": id,
		"settings": {"launch": "lazygit"},
	})
	assert_false(set_answer.has("error"), "a launch line must apply: %s" % set_answer)
	var set_changed: Array = set_answer.get("changed", [])
	assert_true(set_changed.has("launch"), "the added key must be named: %s" % str(set_changed))
	assert_true(set_changed.has("shell"),
		"the program the launch line replaces must be named: %s" % str(set_changed))
	assert_true(set_changed.has("shell_args"),
		"the argv the launch line replaces must be named: %s" % str(set_changed))

	var clear_answer = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": id,
		"settings": {"launch": ""},
	})
	assert_false(clear_answer.has("error"), "the documented clear must apply: %s" % clear_answer)
	var clear_changed: Array = clear_answer.get("changed", [])
	assert_true(clear_changed.has("launch"),
		"the cleared key must be named: %s" % str(clear_changed))
	assert_true(clear_changed.has("shell"),
		"the restored program must be named: %s" % str(clear_changed))
	_ws._kill_now(term)


## A pane's own grid cap is not a global setting: a later settings save used to
## broadcast `cfg_max_fps` into every live terminal and overwrite it.
func test_a_panes_own_max_fps_survives_a_global_settings_save():
	var term = _spawn("terminal")
	var before := SettingsManager.cfg_max_fps
	var answer = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": str(term.attachment_id), "settings": {"max_fps": 30},
	})
	assert_false(answer.has("error"), "max_fps is a pane-settable key: %s" % answer)
	assert_eq(term.max_fps, 30)
	SettingsManager.cfg_max_fps = 60
	SettingsManager.save_settings()
	assert_eq(term.max_fps, 30, "a global save must not overwrite the pane's own cap")
	assert_eq(int(term._get_layout_state().get("max_fps", -1)), 30)
	var fresh = _spawn("terminal")
	assert_eq(fresh.max_fps, 60, "a pane with no own cap follows the global")
	assert_false(fresh._get_layout_state().has("max_fps"),
		"an inheriting pane saves no max_fps key")
	SettingsManager.cfg_max_fps = before
	_ws._kill_now(term)
	_ws._kill_now(fresh)


## A key the table reserves refuses the whole request - nothing is half
## applied - and the message names the keys it cannot take.
func test_pane_set_refuses_keys_the_table_reserves():
	var media := _spawn("media")
	var inspector := _spawn("inspector")
	var id := str(media.attachment_id)
	var rows := [
		{"settings": {"rows": 30}, "why": "rows"},
		{"settings": {"attachment_id": "other"}, "why": "attachment_id"},
		{"settings": {"file_path": "/x", "bogus": 1}, "why": "bogus"},
	]
	for row in rows:
		var refused = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
			"pane_id": id, "settings": row["settings"],
		})
		assert_true(refused.has("error"), "%s must be refused" % row["why"])
		assert_eq(int(refused["error"]["code"]), -32602, "a bad parameter is -32602")
		assert_string_contains(str(refused["error"]["message"]), str(row["why"]))
	assert_eq(str(media.file_path), "", "a refused call must apply nothing")

	var insp = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": str(inspector.attachment_id), "settings": {"system_prompt": "x"},
	})
	assert_true(insp.has("error"), "the Inspector's aim is the user's own record")
	assert_eq(int(insp["error"]["code"]), -32602)
	assert_eq(str(inspector.system_prompt), "", "nothing applied")
	_ws._kill_now(media)
	_ws._kill_now(inspector)

## A member of a closed set the pane does not know is a bad parameter, refused
## with the key named - not a no-op reported as success.
func test_pane_set_refuses_a_member_outside_a_closed_set():
	var viewer := _spawn("code_viewer")
	var id := str(viewer.attachment_id)

	var refused = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": id, "settings": {"view_mode": "bogus"},
	})
	assert_true(refused.has("error"), "an unknown member must be refused")
	assert_eq(int(refused["error"]["code"]), -32602, "a bad parameter is -32602")
	assert_string_contains(str(refused["error"]["message"]), "view_mode")
	assert_eq(str(viewer.view_mode), "auto", "a refused call applies nothing")

	var applied = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": id, "settings": {"view_mode": "source"},
	})
	assert_false(applied.has("error"), "a member of the set applies: %s" % applied)
	assert_true((applied.get("changed", []) as Array).has("view_mode"),
		"the applied key must be named: %s" % str(applied.get("changed")))
	assert_eq(str(viewer.view_mode), "source")
	_ws._kill_now(viewer)


## The link map's style is a pane setting; its saved geometry is not. One
## refusal and one acceptance through the same table, so the `ipc` marker is
## proven on the pair that shares a prefix.
func test_pane_set_owns_the_wiki_graph_mode_not_its_geometry():
	var wiki := _wiki_pane()
	var id := str(wiki.attachment_id)

	var applied = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": id, "settings": {"graph_mode": "2d"},
	})
	assert_false(applied.has("error"), "the map style is a caller's to set: %s" % applied)
	assert_true(bool(applied.get("success", false)))
	assert_true((applied.get("changed", []) as Array).has("graph_mode"),
		"the switched key must be named: %s" % str(applied.get("changed")))
	assert_eq(str(wiki.graph_mode), "2d")
	assert_true(wiki._graph_view is VaultGraphView,
		"the hidden presentation swaps with the setting")

	var refused = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": id,
		"settings": {"graph_positions": {"note.md": [10.0, 20.0]}},
	})
	assert_true(refused.has("error"), "saved geometry is the pane's own state")
	assert_eq(int(refused["error"]["code"]), -32602, "a reserved key is a bad parameter")
	assert_string_contains(str(refused["error"]["message"]), "graph_positions")
	await get_tree().process_frame
	_ws._kill_now(wiki)


## The graph theme is a closed pane setting like the presentation: a known id
## applies to the live view and is named in `changed`; an id outside the table
## is refused with the key named rather than silently ignored.
func test_pane_set_owns_the_wiki_graph_theme():
	var wiki := _wiki_pane()
	var id := str(wiki.attachment_id)

	var applied = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": id, "settings": {"graph_theme": "planetary"},
	})
	assert_false(applied.has("error"), "a known theme is a caller's to set: %s" % applied)
	assert_true(bool(applied.get("success", false)))
	assert_true((applied.get("changed", []) as Array).has("graph_theme"),
		"the changed key must be named: %s" % str(applied.get("changed")))
	assert_eq(str(wiki.graph_theme), "planetary")
	assert_eq(wiki._graph_view.graph_theme, "planetary",
		"the live canvas repaints with the new style")

	var refused = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": id, "settings": {"graph_theme": "bogus"},
	})
	assert_true(refused.has("error"), "a theme outside the table must be refused")
	assert_eq(int(refused["error"]["code"]), -32602, "a bad parameter is -32602")
	assert_string_contains(str(refused["error"]["message"]), "graph_theme")
	assert_eq(str(wiki.graph_theme), "planetary", "a refused call applies nothing")
	await get_tree().process_frame
	_ws._kill_now(wiki)


## The save/discard question a vault change asks belongs to the user: a caller
## that cannot answer it is refused, and the open note survives.
func test_pane_set_refuses_to_discard_an_unsaved_note():
	var wiki := _wiki_pane()
	var id := str(wiki.attachment_id)
	var opened = WorkspaceIpcHandlers.dispatch_request(_ws, {
		"id": 71,
		"method": "paneView",
		"params": JSON.stringify({"pane_id": id, "note": "note.md"}),
		"timeout_ms": 5000,
	})
	assert_eq(opened.size(), 1, "a note-only request answers in the batch")
	assert_true(bool(opened[0]["success"]), "the note must open: %s" % opened[0]["payload"])
	var before := str(wiki.vault_path)

	wiki._editor.text = str(wiki._editor.text) + "\nmore\n"
	await get_tree().process_frame
	assert_true(wiki.has_unsaved_state(), "typing must mark the note dirty")

	var refused = WorkspaceIpcHandlers.handle(_ws, "paneSet", {
		"pane_id": id, "settings": {"vault_path": "/tmp/gpty-elsewhere"},
	})
	assert_true(refused.has("error"), "an unsaved buffer must refuse the vault change")
	assert_eq(int(refused["error"]["code"]), -32000, "app state, not a bad parameter")
	assert_string_contains(str(refused["error"]["message"]), "unsaved changes")
	assert_eq(str(wiki.vault_path), before, "the refused change must not move the vault")

	wiki._editor.text = wiki._saved_text
	await get_tree().process_frame
	assert_false(wiki.has_unsaved_state(), "reverting must clear the dirty state")
	_ws._kill_now(wiki)


## The creation door carries the same vocabulary: a pane can be built already
## configured, and its answer is the tile document it holds.
func test_new_pane_carries_settings_into_the_spawn():
	var answer = WorkspaceIpcHandlers.handle(_ws, "newPane", {
		"type": "code_viewer",
		"settings": {"pane_name": "Created", "view_mode": "source"},
	})
	assert_false(answer.has("error"), "valid settings must spawn: %s" % answer)
	var settings: Dictionary = answer.get("settings", {})
	assert_eq(str(settings.get("pane_name", "")), "Created")
	assert_eq(str(settings.get("view_mode", "")), "source")
	var body = _target(str(answer.get("pane_id", "")))
	assert_not_null(body, "the answer must name the pane it built")
	assert_eq(str(body.pane_name), "Created", "the spawn carries the setting")
	_ws._kill_now(body)


## Discovery: the table the verb enforces, projected for a caller, with the
## markers that explain a refusal.
func test_pane_settings_reports_the_closed_table():
	var table = WorkspaceIpcHandlers.handle(_ws, "paneSettings", {})
	assert_true(table.has("types"), "the answer must carry every type's table")
	var types: Dictionary = table["types"]
	assert_eq(types.size(), PaneTypes.ALL.size(), "every registered type must be listed")
	var media: Dictionary = types["media"]
	assert_eq(str(media["file_path"]["kind"]), "text")
	assert_eq(float(media["volume_db"]["min"]), -40.0, "the rule's range is published")
	assert_eq(float(media["volume_db"]["max"]), 6.0)
	assert_eq(media["file_path"]["ipc"], true, "a caller may point a media pane at a file")
	assert_eq(types["terminal"]["shell_env"]["ipc"], false,
		"env is the user's own store, and the table says so")
	assert_eq(types["inspector"]["system_prompt"]["ipc"], false)
	assert_eq(types["terminal"]["shell_env"]["file"], false)
	assert_eq(types["terminal"]["pane_cwd"]["ipc"], false,
		"a caller cannot set a pane's directory — it is the user's own store")
	assert_eq(types["terminal"]["pane_cwd"]["file"], false,
		"a file cannot choose a pane's directory either")
	assert_eq(str(types["terminal"]["pane_cwd"]["kind"]), "dir_path")
	assert_eq(types["cli_view"]["pane_cwd"]["ipc"], false)
	assert_eq(types["cli_view"]["pane_cwd"]["file"], false)

	var wiki_modes: Array = types["wiki"]["view_mode"]["values"]
	assert_eq(wiki_modes.size(), 3, "a closed set is published: %s" % str(types["wiki"]["view_mode"]))
	assert_true(wiki_modes.has("preview"))
	var graph_modes: Array = types["wiki"]["graph_mode"]["values"]
	assert_eq(graph_modes, PaneTypes.WIKI_GRAPH_MODES,
		"the link-map vocabulary is published as the table holds it")
	assert_eq(str(types["wiki"]["graph_positions"]["kind"]), "positions")
	assert_eq(int(types["wiki"]["graph_positions"]["max"]), 4000)
	assert_eq(types["wiki"]["graph_positions"]["ipc"], false,
		"saved geometry is the pane's own state, not a caller's to set")
	assert_eq(str(types["inspector"]["backend"]["kind"]), "backend",
		"the one canonicalizing rule says so")
	var kinds: Array = types["inspector"]["backend"]["values"]
	assert_eq(kinds.size(), BackendChoice.KINDS.size())
	for kind in BackendChoice.KINDS:
		assert_true(kinds.has(kind), "the canonical kind '%s' must be published" % kind)
