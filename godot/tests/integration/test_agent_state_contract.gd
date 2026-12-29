extends GutTest
# Pane contract: agent-state observation (PaneBody.agent_state_source_id /
# on_agent_state_changed). These tests drive the real dispatcher in
# workspace.gd — a terminal's tiered tracker changes, the workspace routes the
# state to every pane that observes that terminal and to nothing else — rather
# than reimplementing the routing. Display only: see AGENTS.md for the rule,
# and PaneBody for the contract itself.

const WorkspaceScript = preload("res://scenes/terminal/workspace.gd")
const STATES := ["idle", "working", "needs-attention", "completed", "failed"]

## A custom pane in the shape a third-party pane has: it observes one terminal
## by stable id and records every state it is told.
class ProbePane extends PaneBody:
	var source := ""
	var seen: Array[String] = []
	var events: Array = []

	func agent_state_source_id() -> String:
		return source

	func on_agent_state_changed(state: String) -> void:
		seen.append(state)

	func receive_agent_event(envelope: Dictionary, source_id: String) -> void:
		events.append([envelope, source_id])

var _ws: Control

func before_each():
	MockAutoloads.setup()
	SettingsManager.cfg_shell_command = SettingsManager.default_shell_command()

func after_each():
	if _ws:
		if _ws.get_parent():
			_ws.get_parent().remove_child(_ws)
		_ws.free()
		_ws = null
	MockAutoloads.teardown()

func _make_workspace() -> Control:
	var ws: Control = WorkspaceScript.new()
	_ws = ws
	add_child(ws)
	ws.size = Vector2(1200, 800)
	await get_tree().process_frame
	await get_tree().process_frame
	return ws

func _first_body(ws: Control) -> Control:
	var tm: TerminalManager = ws._tm
	return tm._find_body(tm.tiles[0].wrapper)

func _badge(ws: Control) -> AgentBadge:
	var tm: TerminalManager = ws._tm
	return tm.tiles[0].wrapper.get_node_or_null("BodyVBox/TitleBar/StateBadge")

## A probe enters its workspace through the real attach path and owns a tile,
## like a themed pane: observation is workspace-scoped, so a pane outside every
## workspace has no source to observe.
func _add_probe(ws: Control, source_id: String, workspace := 0) -> ProbePane:
	var probe := ProbePane.new()
	probe.name = "Body"  # `_find_body` resolves tiles by this fixed child name
	probe.source = source_id
	probe.pane_label = "P%d" % (workspace + 1)
	var wsd: Dictionary = ws._workspaces[workspace]
	var w: Control = wsd.tm._build_wrapper_body(probe, "Probe")
	ws._pane_lifecycle.attach_pane_into(wsd, w, probe)
	wsd.tm.tiles.append({wrapper = w, col = 0, row = 0,
		cspan = PaneTypes.MIN_TILE, rspan = PaneTypes.MIN_TILE})
	return probe

## Real-time wait: a state change is observed on the terminal's slow poll
## (`SLOW_POLL_INTERVAL`), not on the next frame.
func _wait_until(predicate: Callable, timeout_s := 3.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
		if predicate.call():
			return true
	return false

# ── The terminal is its own source (the badge path) ────────────────────

func test_a_terminal_observes_itself_and_lights_its_badge():
	var ws := await _make_workspace()
	var body := _first_body(ws)
	assert_eq(
		body.agent_state_source_id(), body.attachment_id,
		"a terminal observes itself by its stable id")
	body._terminal.set_agent_state("working")
	assert_true(
		await _wait_until(func(): return _badge(ws).visible),
		"the terminal's own hook must apply the badge")

# ── A custom pane observing a terminal ─────────────────────────────────

func test_a_follower_is_primed_on_attach_and_told_every_change():
	var ws := await _make_workspace()
	var body := _first_body(ws)
	var probe := _add_probe(ws, body.attachment_id)
	assert_true(
		await _wait_until(func(): return probe.seen.size() >= 1),
		"a new observer must be told the current state once")
	assert_eq(probe.seen[0], "idle", "the primed state is the tracker's current one")

	body._terminal.set_agent_state("needs-attention")
	# Wait for the *value*, not for the list to grow: the entry prime and the
	# change are separate deliveries, and a same-value duplicate would satisfy
	# a size check and then fail the assertion below (measured on
	# windows-smoke before the poll stopped re-announcing the primed state).
	# The budget is many slow polls (`SLOW_POLL_INTERVAL`, 0.25 s) with room
	# for a loaded runner's frame pacing.
	assert_true(
		await _wait_until(func(): return not probe.seen.is_empty() and probe.seen[-1] == "needs-attention", 5.0),
		"a state change must reach the follower: %s" % str(probe.seen))
	assert_eq(probe.seen, ["idle", "needs-attention"],
		"one entry delivery and one change, with no duplicate")
	# Every value the hook can receive is in the published vocabulary — the
	# hook is third-party code and must be able to match exhaustively.
	for state in probe.seen:
		assert_true(state in STATES, "unexpected state '%s'" % state)

## A change that beats the entry prime — the same-frame race the dispatcher
## used to lose — must not reach an unsettled follower, or the scan's entry
## would deliver the same value a second time.
func test_a_change_dispatched_before_the_entry_prime_is_dropped():
	var ws := await _make_workspace()
	var body := _first_body(ws)
	var probe := _add_probe(ws, body.attachment_id)
	# The follower has just joined and the terminal's slow poll emitted before
	# the scan primed it: the change arrives first (dispatched directly here).
	ws._event_router._dispatch_agent_state(ws._workspaces[0], body.attachment_id, "working")
	assert_eq(probe.seen.size(), 0, "an unsettled observer must not hear a change")
	assert_true(
		await _wait_until(func(): return probe.seen.size() >= 1),
		"the scan must still deliver the entry state")
	assert_eq(probe.seen, ["idle"],
		"the entry is the tracker's current state, delivered once")

## The entry delivery goes to the new pane alone: attaching another follower
## must not re-tell a settled one the state it already holds.
func test_attaching_another_follower_does_not_re_tell_settled_ones():
	var ws := await _make_workspace()
	var body := _first_body(ws)
	var first := _add_probe(ws, body.attachment_id)
	assert_true(
		await _wait_until(func(): return first.seen.size() >= 1),
		"the first follower must be primed")
	var second := _add_probe(ws, body.attachment_id)
	assert_true(
		await _wait_until(func(): return second.seen.size() >= 1),
		"the second follower must be primed")
	assert_eq(first.seen, ["idle"],
		"a settled observer must not be re-told by another pane's entry")
	assert_eq(second.seen, ["idle"])

## Both delivery paths run through the same recorder: a repeat of the value an
## observer holds is dropped, while a real transition still lands.
func test_a_repeat_of_the_value_an_observer_holds_is_dropped():
	var ws := await _make_workspace()
	var body := _first_body(ws)
	var probe := _add_probe(ws, body.attachment_id)
	assert_true(await _wait_until(func(): return probe.seen.size() >= 1))
	ws._event_router._dispatch_agent_state(ws._workspaces[0], body.attachment_id, "idle")
	assert_eq(probe.seen, ["idle"], "a repeat of the held value must be dropped")
	ws._event_router._dispatch_agent_state(ws._workspaces[0], body.attachment_id, "working")
	assert_eq(probe.seen, ["idle", "working"], "a real transition still lands")
	ws._event_router._dispatch_agent_state(ws._workspaces[0], body.attachment_id, "working")
	assert_eq(probe.seen, ["idle", "working"], "and its repeat is dropped too")

func test_a_pane_that_observes_nothing_is_never_told():
	var ws := await _make_workspace()
	var body := _first_body(ws)
	var probe := _add_probe(ws, "")
	body._terminal.set_agent_state("working")
	await _wait_until(func(): return false, 0.6)
	assert_eq(probe.seen.size(), 0, "a pane with no source must not be called")

func test_a_follower_attached_before_its_terminal_is_primed_when_it_appears():
	# Restore order is not fixed: a layout may list the companion before the
	# terminal it follows, so priming has to work in both directions.
	var ws := await _make_workspace()
	var probe := _add_probe(ws, "late-terminal")
	assert_eq(probe.seen.size(), 0, "no terminal exists yet")
	var late = ws._spawn_pane("terminal", {"attachment_id": "late-terminal"})
	assert_not_null(late, "the late terminal must spawn")
	assert_true(
		await _wait_until(func(): return probe.seen.size() >= 1),
		"the terminal attaching later must prime its follower")
	assert_eq(probe.seen[0], "idle")

func test_a_follower_that_repoints_is_primed_for_the_new_source():
	# A custom pane's source is a setting, so it can change while the pane
	# lives; the dispatcher must not treat it as "already told".
	var ws := await _make_workspace()
	var body := _first_body(ws)
	var probe := _add_probe(ws, "")
	await _wait_until(func(): return false, 0.3)
	probe.source = body.attachment_id
	assert_true(
		await _wait_until(func(): return probe.seen.size() >= 1),
		"a re-pointed pane must be primed for its new source")
	assert_eq(probe.seen[0], "idle")

# ── Workspace scoping ──────────────────────────────────────────────────

## Reported 2026-10-28: the same profile activated in two workspaces left the
## second companion pointed at the first workspace's terminal. Observation is
## scoped to the observer's own workspace, so a stale pointer observes
## nothing, a source change never crosses over, and a hidden workspace still
## hears its own terminal.
func test_agent_state_never_crosses_workspaces_and_a_hidden_one_observes_its_own():
	var ws := await _make_workspace()
	var body_a := _first_body(ws)
	var probe_a := _add_probe(ws, body_a.attachment_id, 0)
	assert_true(await _wait_until(func(): return probe_a.seen.size() >= 1))

	ws._add_workspace()
	await get_tree().process_frame
	var body_b = ws._pane_lifecycle.spawn_pane_into(ws._workspaces[1], "terminal", {})
	assert_not_null(body_b, "the second workspace gets its own terminal")
	var probe_b := _add_probe(ws, body_b.attachment_id, 1)
	assert_true(await _wait_until(func(): return probe_b.seen.size() >= 1))

	# The reported state: a companion in W2 pointing at W1's terminal id. It
	# has no terminal in its own workspace, so it is never primed.
	var stray := _add_probe(ws, body_a.attachment_id, 1)
	await _wait_until(func(): return false, 0.3)
	assert_eq(stray.seen, [], "another workspace's terminal is not a source")

	# W1's change reaches its follower only.
	ws._switch_workspace(0)
	ws._event_router._dispatch_agent_state(ws._workspaces[0], body_a.attachment_id, "working")
	assert_eq(probe_a.seen[-1], "working")
	assert_eq(probe_b.seen, ["idle"], "W1's state must not leak into W2")

	# W2 is hidden now; its own change still lands on its own follower.
	ws._event_router._dispatch_agent_state(ws._workspaces[1], body_b.attachment_id, "needs-attention")
	assert_eq(probe_b.seen, ["idle", "needs-attention"],
		"a hidden workspace still observes its own terminal")
	assert_eq(probe_a.seen[-1], "working", "and W2's state must not leak into W1")
