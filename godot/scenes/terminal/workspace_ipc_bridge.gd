class_name WorkspaceIpcBridge
extends RefCounted
# IPC bridge authority for GUI-157: the per-frame control-socket drain and
# answers, pending paneWaits / held pane starts / deferred graph answers and
# their deadlines, and startup shutdown. Owns the three pending dictionaries;
# panes resolve through the Session and all answers leave through the root's
# current `send_ipc_answer` seam.

## How long before a request's own fallback the graph sweep answers. The Rust
## edge's fallback (`GDS_RESPONSE_TIMEOUT`) fires on the same deadline, so a
## caller reads what happened instead of a generic timeout — the margin decides
## which sentence reaches it.
const GRAPH_ANSWER_MARGIN_MS := 250

## How long a pane answer waits for its pane's child before it answers an
## error. The child starts within a frame or two of the handler returning, so
## this is a guard against a wedged frame, not a latency anyone should see —
## and the Rust edge's own fallback (`GDS_RESPONSE_TIMEOUT`, 5 s) started
## earlier, so a request that waits this long has already been answered.
const PANE_START_ANSWER_TIMEOUT_MS := 5000

var session: WorkspaceSession
var trust: WorkspaceTrustGate
var _host_ref: WeakRef
var _callbacks: Dictionary = {}

## `paneWait` requests: request id -> `{attachment_id, pattern, deadline_ms}`.
var pending_waits: Dictionary = {}
## `paneView --graph` requests whose canvas is still being built: request id ->
## `{pane: WeakRef, deadline_ms: int}`. The answer leaves from `on_graph_answer`
## when the pane reports the canvas, or from the deadline sweep below when it
## never lands.
var pending_graph_answers: Dictionary = {}
## Pane answers held until their pane's child starts, keyed by the body's
## instance id: `{id: int, pane_id: String, body: Control, answer: Dictionary,
## deadline_ms: int}`. `newPane`/`paneRun` answer a `pane_id` before that pane's
## child exists, so the answer is only true once `child_started` (or an error,
## via `child_start_failed`) says what happened — `hold_pane_answer`.
var pending_pane_starts: Dictionary = {}

func _init(
		session_ref: WorkspaceSession,
		trust_ref: WorkspaceTrustGate,
		host: Node,
		callbacks: Dictionary = {},
) -> void:
	session = session_ref
	trust = trust_ref
	_host_ref = weakref(host) if host != null else null
	_callbacks = callbacks

func _host() -> Node:
	if _host_ref == null:
		return null
	var host = _host_ref.get_ref()
	return host if host is Node else null

## Invoke a root callback. Every callback is wired explicitly before `_ready`;
## a missing one is reported loudly rather than silently dropping an answer.
func _call(key: String, args: Array = []) -> void:
	var callback: Callable = _callbacks.get(key, Callable())
	if not callback.is_valid():
		push_error("WorkspaceIpcBridge: missing callback '%s'" % key)
		return
	callback.callv(args)

## Answer through the root's current seam at call time (tests replace
## `Workspace.send_ipc_answer` after construction).
func _answer(id: int, ok: bool, payload: String) -> void:
	_call("answer", [id, ok, payload])

## The deferred answers' refusal. Every caller names app state — a pane that
## went away, a child that never started, too many open reviews — so there is
## no code parameter: `WorkspaceIpcHandlers.refused` is the kind, and nothing
## here is a caller's bad value.
func _ipc_error(msg: String) -> Dictionary:
	return WorkspaceIpcHandlers.refused(msg)

func poll_ipc_requests() -> void:
	if GptyTerminal.take_shutdown_request():
		# A refusal to start (another window holds the control socket) quits
		# too, but closing without a word reads as a crash — say why first.
		# The toast is in-window and needs no external process: `OS.alert`
		# blocks on zenity/kdialog and hangs a headless run (measured), so
		# headless quits at once and a desktop gets a moment to read the line.
		var failure := GptyTerminal.take_startup_failure()
		if failure != "":
			ToastManager.warn(failure)
			if DisplayServer.get_name() != "headless":
				var settle: Callable = _callbacks.get("settle", Callable())
				if settle.is_valid():
					await settle.call(4.0)
				var live_host := _host()
				if live_host == null or not is_instance_valid(live_host) or not live_host.is_inside_tree():
					return
			# A refused instance never served a workspace, so there is no work
			# to ask about. The normal quit walk would raise a dialog nothing
			# can answer in a headless launch - and on Windows every live shell
			# is conservatively busy, so the refused second instance used to
			# hang instead of exiting.
			_call("quit", [true])
			return
		# A normal shutdown request keeps the per-pane walk - it must not drop
		# what a pane holds - but skips the running-work ask. A headless
		# Windows GUI counts every live shell as busy (`foreground_job` is
		# `None` under ConPTY), so that dialog could never be answered: the
		# TERM-66 stall, where `daemon stop` left the window up forever.
		_call("quit", [false])
		return
	# GptyTerminal is a GodotClass — call static methods on the class
	var reqs = GptyTerminal.drain_ipc_requests()
	if reqs.is_empty():
		return
	var host := _host()
	if host == null or not is_instance_valid(host):
		return
	# The drain passes the root Workspace facade to the static dispatch table;
	# the table's grammar lives in ipc_handlers.gd (pinned by Rust tests).
	for req in reqs:
		for answer in WorkspaceIpcHandlers.dispatch_request(host, req):
			var payload = answer["payload"]
			# A handler may already return its JSON as a string (`vaultRead`
			# does); everything else is serialized once, here.
			var text = payload if typeof(payload) == TYPE_STRING else JSON.stringify(payload)
			_answer(int(answer["id"]), bool(answer["success"]), text)

## Poll registered paneWait requests each frame: respond on first regex match
## or deadline. Matching happens in Rust (standard regex crate) per pane.
func poll_pending_waits() -> void:
	if pending_waits.is_empty():
		return
	var now = Time.get_ticks_msec()
	var done: Array = []
	for wid in pending_waits:
		var w = pending_waits[wid]
		var wbody = session.resolve_pane_target(str(w.get("attachment_id", ""))).get("body")
		if wbody == null or not (wbody is TerminalPane):
			_answer(int(wid), false, JSON.stringify(_ipc_error("Pane gone")["error"]))
			done.append(wid)
			continue
		var line = str(wbody._terminal.check_lines(w["pattern"]))
		if line != "":
			_answer(int(wid), true, JSON.stringify({"matched": true, "line": line}))
			done.append(wid)
		elif now >= w["deadline_ms"]:
			_answer(int(wid), true, JSON.stringify({"matched": false, "timed_out": true}))
			done.append(wid)
	for wid in done:
		pending_waits.erase(wid)

## Hold an answer that names a pane until that pane's child has started.
##
## A terminal starts its child from the first size its tile is laid out at,
## which happens after the IPC drain returns — so answering here would report a
## spawn that has not happened yet, and a spawn that then failed would have
## been reported as a success (the defect this exists for). Returns true when
## the answer was held, false when it can go out now: the target is not a
## terminal (nothing to wait for), it has already resolved its start, or its id
## names no pane at all — an answer is never swallowed.
func hold_pane_answer(id: int, answer: Dictionary) -> bool:
	var pane_id := str(answer.get("pane_id", ""))
	var body = session.resolve_pane_target(pane_id).get("body")
	if body == null or not (body is TerminalPane):
		return false
	if body.child_start_resolved():
		return false
	pending_pane_starts[body.get_instance_id()] = {
		"id": id,
		"pane_id": pane_id,
		"body": body,
		"answer": answer,
		"deadline_ms": Time.get_ticks_msec() + PANE_START_ANSWER_TIMEOUT_MS,
	}
	return true

## Answer a held pane request: its document on success, or the flat
## `{code, message}` error object the Rust edge turns into the JSON-RPC error.
func send_held_pane_answer(held: Dictionary, reason := "") -> void:
	if reason == "":
		_answer(int(held["id"]), true, JSON.stringify(held["answer"]))
	else:
		_answer(int(held["id"]), false, JSON.stringify(_ipc_error(reason)["error"]))

func on_pane_child_started(body: Control) -> void:
	var held = pending_pane_starts.get(body.get_instance_id())
	if held == null:
		return
	pending_pane_starts.erase(body.get_instance_id())
	send_held_pane_answer(held)

## The child refused to start: answer the caller with the reason, tell the
## user, and close the tile through the root's kill callback (a pane with no
## child can never run anything, so leaving it would hand the user an empty
## grid that looks like a hung shell). The kill is root-mediated: this bridge
## holds no PaneLifecycle reference and no callback cycle forms.
func on_pane_child_failed(body: Control, reason: String) -> void:
	var held = pending_pane_starts.get(body.get_instance_id())
	if held != null:
		pending_pane_starts.erase(body.get_instance_id())
		send_held_pane_answer(held, reason)
	ToastManager.warn(reason)
	_call("kill", [body])

## Deadline sweep: a pane that neither started nor failed (a pane closed in the
## frame before its first layout, a frame that never ran) must still answer its
## caller rather than leaving the request to the Rust edge's generic timeout.
func poll_pending_pane_starts() -> void:
	if pending_pane_starts.is_empty():
		return
	var now = Time.get_ticks_msec()
	var expired: Array = []
	for key in pending_pane_starts:
		var held = pending_pane_starts[key]
		var body = held["body"]
		if body != null and is_instance_valid(body) and now < int(held["deadline_ms"]):
			continue
		expired.append(key)
	for key in expired:
		var held = pending_pane_starts[key]
		pending_pane_starts.erase(key)
		send_held_pane_answer(held, "Pane '%s' never started" % str(held["pane_id"]))

# ── The link graph's deferred answer (paneView --graph) ───────────────
#
# A wiki pane builds its graph on a worker thread, so `paneView --graph`
# cannot answer in the frame it was called. The request is booked here and
# answered from the pane's `graph_built` — the same deferral `paneWait` and
# `pluginInstall` use — with a deadline sweep that answers first, so a caller
# reads a sentence instead of the Rust edge's generic timeout.

## Hold a `paneView --graph` answer until that pane's canvas is up.
##
## The connection is one-shot: a build reports exactly one outcome, and a
## request swept at its deadline leaves a connection that fires into a missing
## entry instead of answering twice.
func hold_graph_answer(id: int, pane: Control, remaining_ms: int) -> void:
	pending_graph_answers[id] = {
		"pane": weakref(pane),
		"deadline_ms": Time.get_ticks_msec() + maxi(0, remaining_ms - GRAPH_ANSWER_MARGIN_MS),
	}
	pane.graph_built.connect(on_graph_answer.bind(id), CONNECT_ONE_SHOT)

## The pane's build landed: answer this request with the canvas it opened, or
## with the pane's own reason it did not.
func on_graph_answer(ok: bool, reason: String, id: int) -> void:
	if not pending_graph_answers.has(id):
		return
	var held: Dictionary = pending_graph_answers[id]
	pending_graph_answers.erase(id)
	var pane = held["pane"].get_ref()
	if ok and pane != null and is_instance_valid(pane):
		_answer(id, true, JSON.stringify(WorkspaceIpcHandlers.view_answer(pane)))
	else:
		_answer(id, false, JSON.stringify(_ipc_error(reason)["error"]))

## Deadline sweep for a build that outlived its request's read: a pane still
## building gets a retry sentence, a pane that closed gets the close. Either
## way the caller is answered before the Rust edge's own fallback fires.
func poll_pending_graph_answers() -> void:
	if pending_graph_answers.is_empty():
		return
	var now = Time.get_ticks_msec()
	var expired: Array = []
	for rid in pending_graph_answers:
		if now >= int(pending_graph_answers[rid]["deadline_ms"]):
			expired.append(rid)
	for rid in expired:
		var held: Dictionary = pending_graph_answers[rid]
		pending_graph_answers.erase(rid)
		var pane = held["pane"].get_ref()
		var why := (
			"The link graph is still being built; retry in a moment"
			if pane != null and is_instance_valid(pane)
			else "Pane closed before its link graph was built"
		)
		_answer(int(rid), false, JSON.stringify(_ipc_error(why)["error"]))

## Open the plugin install review dialog. The review's pending state and expiry
## belong to WorkspaceTrustGate; the answer sink is the root's current seam so
## a test override set on `send_ipc_answer` is observed when the human answers.
func show_plugin_review(id: int, params: Dictionary, timeout_ms: int) -> void:
	var sink: Callable = _callbacks.get("answer", Callable())
	trust.show_plugin_review(id, params, timeout_ms, sink)
