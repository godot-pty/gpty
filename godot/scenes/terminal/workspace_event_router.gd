class_name WorkspaceEventRouter
extends RefCounted
# Event routing authority for GUI-157: agent event drain/routing, agent-state
# observer priming and delivery shadow, concept capture/notice routing, orphan
# capture routing and concept flashes. Constructed before `_ready()` with the
# live Session and an injected root-bound `panes` group query; no autoload or
# tree work in `_init`.

var session: WorkspaceSession
var _panes: Callable

## The workspace is the only dispatcher for the pane contract
## (`PaneBody.agent_state_source_id` / `on_agent_state_changed`): a terminal
## emits its tiered state change and every pane observing that terminal hears
## it, at most once per delivery. Panes are found through the `panes` group,
## not the tile lists, so hidden workspaces keep observing their own; the
## source is resolved inside the observer's own workspace, so a companion left
## pointing at another workspace's id observes nothing rather than that
## terminal. Display only — a Tier 2 state is spoofable and Tier 3 is a
## heuristic, so nothing here may feed a decision.

## What every observer was last told, by instance id: `[source_id, state]`.
## The source half keeps a pane re-pointed at another terminal (a settings
## edit) from counting as settled — it is primed again — and the state half is
## the delivery shadow that makes the entry prime and a same-frame change emit
## impossible to deliver twice (the dispatcher-side mirror of the terminal's
## own `_badge_state` rule). A pane entering the tree by ANY route — spawn,
## restore, swap, a future pane SDK — is primed on the next frame once it owns
## a tile in a workspace, instead of only on the tile-attach path, and a
## follower whose terminal has not appeared yet is retried until it does. The
## scan is O(panes); only new or re-pointed panes pay the workspace lookup.
var _agent_state_primed := {}

func _init(session_ref: WorkspaceSession, panes: Callable) -> void:
	session = session_ref
	_panes = panes

func poll_agent_events() -> void:
	var raw := str(GptyTerminal.drain_agent_events())
	if raw == "" or raw == "[]":
		return
	var events = JSON.parse_string(raw)
	if not (events is Array):
		return
	_route_agent_events(events)

## Route one drained batch to the panes that observe the emitting terminal.
##
## The source is resolved by FFI session id — a pane's `attachment_id` is
## reassigned when it collides, the session id never is — and the envelope goes
## only to receivers in that terminal's own workspace. A profile activated in
## two workspaces names the same logical companion in both, and only one
## instance can keep the id, so the unscoped fan-out showed one workspace's
## stream inside the other. Hidden workspaces still hear their own terminals
## (their PTYs stay alive). Split from the drain so GUT can feed synthetic
## envelopes without an agent extension behind them.
func _route_agent_events(events: Array):
	# One pass per drain: session → source (with its workspace index), and the
	# receivers grouped by workspace, so each event no longer re-scans every
	# tile twice (O(E×T²) → O(T + E×R)).
	var source_by_session := {}
	var receivers_by_ws: Array = []
	for i in session.workspaces.size():
		var ws: Dictionary = session.workspaces[i]
		var receivers: Array[Control] = []
		for t in ws.tm.tiles:
			var body = ws.tm._find_body(t.wrapper)
			if body == null:
				continue
			if body.has_method("receive_agent_event"):
				receivers.append(body)
			if body is TerminalPane and body.get("_terminal") != null:
				var session_id := str(body._terminal.get_terminal_session_id())
				if session_id != "":
					source_by_session[session_id] = {"body": body, "workspace": i}
		receivers_by_ws.append(receivers)
	for envelope in events:
		if not (envelope is Dictionary):
			continue
		var src = source_by_session.get(str(envelope.get("terminal_session_id", "")), null)
		if src == null:
			continue
		var source: Control = src["body"]
		var event = envelope.get("event", {})
		# Tier 1 (authoritative): capability-authenticated events set the
		# terminal's agent state before routing. Display state only.
		var state: String = WorkspaceEventRouter.agent_state_for_event(event)
		if state != "" and source.get("_terminal") != null:
			source._terminal.set_agent_state(state)
		var source_id: String = source.attachment_id if source.attachment_id != "" else source.pane_label
		var receivers: Array = receivers_by_ws[int(src["workspace"])]
		for receiver in receivers:
			receiver.receive_agent_event(envelope, source_id)

func prime_new_pane_observers() -> void:
	for body in _panes.call():
		if not (body is PaneBody):
			continue
		var key: int = body.get_instance_id()
		var source_id: String = body.agent_state_source_id()
		var record = _agent_state_primed.get(key)
		if record != null and str(record[0]) == source_id:
			continue  # already settled for this source
		if source_id == "":
			_agent_state_primed[key] = ["", ""]  # observes nothing, ever
			continue
		# Observation is workspace-scoped: the terminal must live in the
		# observer's own workspace. A pane not attached to a tile yet (mid-swap,
		# mid-restore) is retried next frame.
		var ws := session.workspace_for_body(body)
		if ws.is_empty():
			continue
		var terminal := _terminal_for_agent_state(ws, source_id)
		if terminal == null or terminal._terminal == null:
			continue  # the source is not attached yet: try again next frame
		# The entry delivery is this scan's job and goes to *this* pane alone:
		# it used to broadcast to every observer of the source, re-telling
		# settled panes the state they already held whenever one pane attached.
		_agent_state_primed[key] = [source_id, ""]
		_tell_observer(body, source_id, terminal._terminal.get_agent_state())

func _terminal_for_agent_state(ws: Dictionary, source_id: String) -> Control:
	if source_id == "" or ws.is_empty():
		return null
	for t in ws.tm.tiles:
		var body = ws.tm._find_body(t.wrapper)
		if body is TerminalPane and body.attachment_id == source_id:
			return body
	return null

func dispatch_agent_state_for(body: Control, state: String) -> void:
	var ws := session.workspace_for_body(body)
	if ws.is_empty():
		return
	_dispatch_agent_state(ws, str(body.attachment_id), state)

func forget_agent_prime(body: Control) -> void:
	_agent_state_primed.erase(body.get_instance_id())

func _dispatch_agent_state(ws: Dictionary, source_id: String, state: String):
	if source_id == "" or ws.is_empty():
		return
	for t in ws.tm.tiles:
		var body = ws.tm._find_body(t.wrapper)
		if not (body is PaneBody) or body.agent_state_source_id() != source_id:
			continue
		# Only a pane the scan has already settled hears a change: delivering
		# to one it has not would make the scan's entry the duplicate instead
		# (the scan runs every frame, so an entry lags at most a frame).
		var record = _agent_state_primed.get(body.get_instance_id())
		if record == null or str(record[0]) != source_id:
			continue
		_tell_observer(body, source_id, state)

## One delivery to one observer, dropped when it already holds this value.
## Both paths — the scan's entry prime and a change emit — come through here,
## so the same state can never be delivered twice in a row; that is the same
## rule the terminal's own hook applies for itself through `_badge_state`.
func _tell_observer(body: PaneBody, source_id: String, state: String):
	var record = _agent_state_primed.get(body.get_instance_id())
	if record == null or str(record[0]) != source_id or str(record[1]) == state:
		return
	record[1] = state
	body.on_agent_state_changed(state)

## Map a generic-vocabulary event to the Tier 1 agent state it declares.
## `state.declared` carries the state in its own field — an explicit
## declaration from the pane's program (`gpty state`), which is how a program
## declares state on Windows, where ConPTY consumes the `gpty_state` OSC
## before the pane's parser can see it. Empty string = nothing declared.
static func agent_state_for_event(event: Dictionary) -> String:
	if not (event is Dictionary):
		return ""
	match str(event.get("name", "")):
		"agent.started":
			return "working"
		"agent.settled":
			return "completed"
		"session.bound", "session.shutdown":
			return "idle"
		"tool.finished":
			if bool(event.get("is_error", false)):
				return "needs-attention"
		"state.declared":
			# The event socket already held the value to the declaration
			# vocabulary; the terminal re-checks it on the way in.
			return str(event.get("state", ""))
	return ""

func poll_concept_events():
	# Hidden workspaces keep routing captures: UntilStop timeouts run in
	# Rust regardless of process_mode, and routing stays within each
	# workspace's pane set.
	for ws in session.workspaces:
		_poll_concept_events_for(ws)
	_poll_orphaned_captures()

## Route captures whose source pane was torn down mid-capture (closed,
## swapped, or the layout reset). Rust finalizes those into the engine's
## orphan queue; there is no source terminal left to acknowledge or flush —
## its grid and raw-byte store went with the pane — so a missed route means
## only that the captured output is gone.
func _poll_orphaned_captures():
	var events = GptyTerminal.drain_orphaned_captures()
	if events.is_empty():
		return
	# Which workspace the capture came from is unknown. Offer the active one
	# first: a visible receiver is the likeliest home for it.
	var order: Array[int] = []
	if session.active >= 0 and session.active < session.workspaces.size():
		order.append(session.active)
	for i in session.workspaces.size():
		if i != session.active:
			order.append(i)
	var bodies: Array[Control] = []
	for i in order:
		var ws: Dictionary = session.workspaces[i]
		for t in ws.tm.tiles:
			var body = ws.tm._find_body(t.wrapper)
			if body != null:
				bodies.append(body)
	for ev in events:
		if not (ev is Dictionary):
			continue
		if not ConceptRouter.route_orphaned_capture(bodies, ev):
			var target := str(ev.get("target_pane_type", ""))
			var pane_label := str(PaneTypes.ALL.get(target, {}).get("name", target))
			ToastManager.warn("No %s pane open for '%s' output (the source pane closed)" % [
				pane_label, ev.get("concept_name", "")])
		# `source` is empty: the pane that produced the capture no longer
		# exists, and the event schema keeps the same keys for subscribers.
		GptyTerminal.emit_event(JSON.stringify({
			"type": "concept",
			"name": str(ev.get("concept_name", "")),
			"source": "",
			"target": str(ev.get("target_pane_type", "")),
		}))

func _poll_concept_events_for(ws: Dictionary):
	var all_bodies: Array[Control] = []
	var terms: Array[Control] = []
	for t in ws.tm.tiles:
		var body = ws.tm._find_body(t.wrapper)
		if body == null:
			continue
		all_bodies.append(body)
		if body is TerminalPane:
			terms.append(body)
	for body in terms:
		var term = body.get("_terminal")
		if term == null:
			continue
		var events = term.drain_concept_events()
		for ev in events:
			if not (ev is Dictionary):
				continue
			var ok = ConceptRouter.route_capture_event(all_bodies, ev, term)
			if not ok:
				var target := str(ev.get("target_pane_type", ""))
				var pane_label := str(PaneTypes.ALL.get(target, {}).get("name", target))
				var source := str(body.pane_label) if body.get("pane_label") != null else "?"
				ToastManager.warn("No %s pane open for '%s' output (from %s)" % [
					pane_label, ev.get("concept_name", ""), source])
			GptyTerminal.emit_event(JSON.stringify({
				"type": "concept",
				"name": str(ev.get("concept_name", "")),
				"source": str(body.attachment_id),
				"target": str(ev.get("target_pane_type", "")),
			}))
			flash_concept(body, str(ev.get("concept_name", "")))
		# Notify-only concepts (`capture_mode: single_line`): the trigger fired,
		# nothing was captured and no pane received anything. Subscribers get the
		# match; the output stays in the terminal. Metadata only — the matched
		# line is deliberately not published.
		for notice in term.drain_concept_notices():
			if not (notice is Dictionary):
				continue
			GptyTerminal.emit_event(JSON.stringify({
				"type": "concept",
				"event": "matched",
				"mode": "single_line",
				"name": str(notice.get("concept_name", "")),
				"source": str(body.attachment_id),
			}))
			flash_concept(body, str(notice.get("concept_name", "")))

## Ambient feedback for a concept event: a mapped concept cues the pane it
## fired in. Display only - nothing here acknowledges, flushes or publishes;
## the rate limit lives in `PaneEffects`, and a hidden pane is skipped so an
## off-screen workspace pays no GPU work. `has_method` is the receiver
## contract `ConceptRouter` already uses for content delivery.
func flash_concept(body: Control, concept_name: String) -> void:
	if concept_name == "" or body == null or not body.has_method("flash_effect"):
		return
	if not body.is_visible_in_tree():
		return
	var rule := UiEffects.reactive_for(concept_name)
	if not rule.is_empty():
		body.flash_effect(str(rule["shape"]), str(rule["tone"]))
