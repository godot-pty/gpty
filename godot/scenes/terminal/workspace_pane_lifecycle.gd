class_name WorkspacePaneLifecycle
extends RefCounted
# Pane lifecycle authority for GUI-157: spawning, pane requests, attachment,
# closing, swaps, resets, cross-workspace moves, followers/menu building and
# the active-pane search toggle. It owns no canonical workspace array and no
# overlay state; the Session is the one state authority and the root mediates
# UI, tab, IPC and agent-event seams through injected callbacks.

var session: WorkspaceSession
var layout: WorkspaceLayoutCoordinator
var close_guard: WorkspaceCloseGuard
var _host_ref: WeakRef
var _callbacks: Dictionary = {}

func _init(
		session_ref: WorkspaceSession,
		layout_ref: WorkspaceLayoutCoordinator,
		close_guard_ref: WorkspaceCloseGuard,
		host: Node,
		callbacks: Dictionary = {},
) -> void:
	session = session_ref
	layout = layout_ref
	close_guard = close_guard_ref
	_host_ref = weakref(host) if host != null else null
	_callbacks = callbacks

func _host() -> Node:
	if _host_ref == null:
		return null
	var host = _host_ref.get_ref()
	return host if host is Node else null

## Invoke a root callback. Every callback is wired explicitly before `_ready`;
## a missing one is reported loudly rather than silently dropping an update.
func _call(key: String, args: Array = []) -> void:
	var callback: Callable = _callbacks.get(key, Callable())
	if not callback.is_valid():
		push_error("WorkspacePaneLifecycle: missing callback '%s'" % key)
		return
	callback.callv(args)

## Whether the keyboard focus owner is `body` or a widget inside it. A pane can
## be closed while its own title-bar button holds the focus, and that pane is
## the one the user is working in even when `last_body` names another.
func _focus_owner_in(body: Control) -> bool:
	var host := _host()
	if host == null or not is_instance_valid(host) or not host.is_inside_tree():
		return false
	var owner: Control = host.get_viewport().gui_get_focus_owner()
	return owner != null and (owner == body or body.is_ancestor_of(owner))

## Close the pane settings popup when its target pane is torn down. The
## panel also self-closes via _process when its target is freed by other
## paths (swap, reset, restore, workspace close) — this is the immediate,
## explicit close on the primary kill path.
func _close_pane_settings_for(body: Control) -> void:
	var panel: Control = session.tm._pane_settings_panel
	if panel and panel.visible and panel._target == body:
		panel.close()

func spawn_pane(type_name: String, opts := {}, activate := true) -> Control:
	_call("close_flyout")
	var ws := session.active_workspace()
	if ws.is_empty():
		# Every pane belongs to a workspace: the first one the user creates
		# makes the implicit "Default" workspace.
		_call("tab_create")
		ws = session.active_workspace()
	if ws.is_empty():
		return null
	return spawn_pane_into(ws, type_name, opts, activate)

func spawn_pane_into(ws: Dictionary, type_name: String, opts := {}, activate := true) -> Control:
	var refused := session.pane_ceiling_refusal()
	if refused != "":
		ToastManager.warn(refused)
		return null
	var tm: TerminalManager = ws.tm
	var body = tm.spawn_pane(type_name, opts, str(ws.get("cwd", "")))
	if body == null:
		ToastManager.warn("Cannot add pane — grid is full")
		return null
	var w = tm.tiles[-1].wrapper
	var edge := str(tm.tiles[-1].get("edge", ""))
	add_body_to_grid_into(ws, w, body)
	layout.create_transition(w, ws.tm, edge)
	# A pane the user asked for is the pane they are working in: record it and
	# hand it the keyboard. Only the active workspace can take focus (a hidden
	# terminal's `grab_focus` is dropped by the engine), and a restore passes
	# `false` so rebuilding a layout does not move the user's focus.
	if activate and ws.tm == session.tm:
		_call("activate_pane", [body])
	return body

func add_body_to_grid_into(ws: Dictionary, w: Control, body: Control) -> void:
	if ws.is_empty():
		return
	attach_pane_into(ws, w, body)
	# The new bar already follows `cfg_show_titlebar` (`TerminalManager._add_title_bar`
	# reads it), so a spawn does not pay a whole-window sweep; the titlebar sync
	# stays for the settings change and the workspace switch.
	# The tile must hold its rect this frame - the child starts at that size - but
	# the divider bands are visual and can follow on the next idle: their
	# whole-model scan is the largest remaining create step at a full grid.
	_call("apply_layout", [false])
	layout.queue_divider_refresh()
	_call("list")

## Single choke point where a pane enters a workspace: adds the wrapper to
## the grid, wires activation tracking, and (for terminals) the dynamic
## title. Spawn, restore, and swap all funnel through here so a new pane
## type is wired correctly everywhere.
func attach_pane_into(ws: Dictionary, w: Control, body: Control) -> void:
	session.ensure_unique_attachment_id(body)
	# The pane's own directory is keyed by (workspace, pane), so the workspace
	# id must be on the body before it reads the store.
	body.workspace_id = str(ws.get("id", ""))
	# The id is final now, so the user's own per-pane state (the Inspector's
	# prompt and switches, the pane's own directory) can be overlaid on the
	# saved settings. Every entry route — spawn, restore, type swap — comes
	# through here.
	body.apply_user_state()
	ws.grid.add_child(w)
	# The handle layer is always the grid's topmost child: Godot picks the last
	# sibling first, and a divider's band must sit over the panes it separates.
	var dividers = ws.grid.get_node_or_null("DividerHandles")
	if dividers != null:
		ws.grid.move_child(dividers, -1)
	wire_pane_activation(body)
	# Panes never spawn panes: a body that needs another pane emits
	# `request_pane` and this workspace — the only spawner — answers it.
	# Identity, not the workspace dictionary: a pane can move to another grid.
	body.request_pane.connect(func(type_name: String, settings: Dictionary):
		request_pane_for(body, type_name, settings)
	)
	# Every pane may be renamed (pane settings, `paneSet`); only terminals used
	# to be wired for it, so a renamed viewer kept its old title.
	body.title_changed.connect(func(t: String): TerminalManager.set_title_label(w, t))
	if body is TerminalPane:
		# A pane answer is held until its child starts, so the outcome comes
		# back through here: success releases the answer, a refusal answers it
		# with the reason and closes the tile. Both are emitted a frame after
		# the start attempt, outside the container sort that caused it.
		body.child_started.connect(func(): _call("child_started", [body]))
		body.child_start_failed.connect(func(reason: String): _call("child_failed", [body, reason]))
		# Agent-state contract: this terminal is the source of its own state.
		# The state itself is dispatched by `WorkspaceEventRouter`'s
		# `prime_new_pane_observers` / `_dispatch_agent_state` — panes are
		# primed by the scan, not here, so every pane-entry route ends up
		# informed.
		body.agent_state_changed.connect(func(state: String):
			_call("agent_state", [body, state])
		)

func wire_pane_activation(body: Control) -> void:
	# Pane activation on plain clicks is handled in _input via wrapper
	# hit-testing — container ancestors skip gui_input propagation, so
	# wiring the wrapper does not work. This covers the focusable case.
	body.focus_entered.connect(func(): record_active_pane(body))

## Record `body` as its own workspace's active pane. The pane decides the
## workspace, so nothing has to be rewired when it moves between grids.
func record_active_pane(body: Control) -> void:
	var bws := session.workspace_for_body(body)
	if not bws.is_empty():
		bws.tm.last_body = body

func request_pane_for(body: Control, type_name: String, settings: Dictionary) -> void:
	var ws := session.workspace_for_body(body)
	if ws.is_empty():
		return
	request_pane_into(ws, type_name, settings)

## Answer a pane's `request_pane` (the file tree opening a file in a viewer,
## and any future origin). The type is held to the pane registry — the request
## is internal, but the spawn surface stays closed — and a `code_viewer`
## request for a file this workspace already shows is focused instead of
## duplicated: a viewer's scroll, selection and rendered/source mode belong to
## its document, so repointing one at another file is rejected, while a
## second view is a deliberate layout choice (spawn another viewer directly).
func request_pane_into(ws: Dictionary, type_name: String, settings: Dictionary) -> void:
	if ws.is_empty() or not PaneTypes.ALL.has(type_name):
		return
	var path: String = str(settings.get("file_path", ""))
	if path != "" and (type_name == "code_viewer" or type_name == "media"):
		for t in ws.tm.tiles:
			var shown = ws.tm._find_body(t.wrapper)
			if type_name == "code_viewer" and shown is CodeViewerPane and shown.file_path == path:
				_call("activate_pane", [shown])
				return
			# A second media pane playing the same file would double the sound
			# and the decode work; focus the one that already holds it.
			if type_name == "media" and shown is MediaPane and shown.file_path == path:
				_call("activate_pane", [shown])
				return
	spawn_pane_into(ws, type_name, settings)

## Move `bodies` (all in `src`) into `target`. Returns "" on success or a
## refusal; a refusal mutates nothing. No ceiling check (the live count is
## unchanged) and no Workspace Trust gate (nothing spawns).
func move_panes_into(bodies: Array, src: Dictionary, target: Dictionary) -> String:
	if src.is_empty() or target.is_empty() or src.tm == target.tm:
		return "That pane is already in '%s'" % str(target.get("name", ""))
	if bodies.is_empty():
		return "No pane to move"
	for body in bodies:
		if not is_instance_valid(body) or src.tm._tile_index_of(body) == -1:
			return "Pane is no longer open"
	var target_tm: TerminalManager = target.tm
	if not target_tm.plan_adopt(bodies.size()):
		return "Cannot move %d pane(s): the grid in '%s' is full" % [
			bodies.size(), str(target.get("name", ""))]
	for i in bodies.size():
		var body: Control = bodies[i]
		var w: Control = src.tm.detach(body).wrapper
		body.backend_preserved = true
		w.reparent(target.grid)
		body.backend_preserved = false
		if not target_tm.adopt(w):
			push_error("movePane: adopt failed after a successful plan")
		session.renumber_label_if_taken(target_tm, body)
		# The scan skips a record whose source id still matches, so a moved
		# pane would never be re-primed in its new workspace and its badge
		# would freeze.
		_call("forget_agent_prime", [body])
	_call("apply_layout")
	_call("list")
	_call("update_workspace_ui")
	_call("sync_titlebars")
	_call("clear_focus_cache")
	_call("save_workspaces")
	if session.tm.tiles.is_empty():
		session.tm.last_body = null
	elif session.tm.last_body == null or not is_instance_valid(session.tm.last_body):
		var fb := session.fallback_active_body()
		if fb != null:
			_call("activate_pane", [fb])
	_call("refresh_status_bar")
	return ""

## The GUI entry: this pane plus the panes that follow it, addressed by
## workspace name because an index would repoint if a workspace closed.
func move_panes_to(body: Control, target_name: String) -> void:
	var src := session.workspace_for_body(body)
	if src.is_empty():
		return
	var target: Dictionary = {}
	for ws in session.workspaces:
		if str(ws.name) == target_name:
			target = ws
			break
	if target.is_empty():
		ToastManager.warn("Workspace '%s' no longer exists" % target_name)
		return
	var moved: Array = [body]
	moved.append_array(session.followers_of(body, src))
	var refusal := move_panes_into(moved, src, target)
	if refusal != "":
		ToastManager.warn(refusal)
		return
	var labels: Array[String] = []
	for b in moved:
		labels.append(str(b.pane_label))
	ToastManager.info("Moved %s to \"%s\"" % [" + ".join(labels), target_name])
	warn_after_move(moved, target)

## Policy A moves a terminal with its followers; the two links it cannot infer
## are said out loud instead: a follower left without its source (moved on its
## own), and an auto-run Inspector that starts answering the target
## workspace's captures.
func move_notes(moved: Array, target: Dictionary) -> Array[String]:
	var notes: Array[String] = []
	var target_ids := {}
	var other_terminals := false
	for t in target.tm.tiles:
		var b = target.tm._find_body(t.wrapper)
		if b == null:
			continue
		target_ids[str(b.get("attachment_id"))] = true
		if b is TerminalPane and moved.find(b) == -1:
			other_terminals = true
	for body in moved:
		if not body.has_method("retarget_source"):
			continue
		var src_id := str(body.get("source_attachment_id"))
		if src_id != "" and not target_ids.has(src_id):
			notes.append("%s watches %s, which is in another workspace: it will observe nothing here." % [
				str(body.pane_label), src_id])
	if other_terminals:
		for body in moved:
			if str(body._pane_type()) == "inspector" and bool(body.get("auto_run")):
				notes.append("%s auto-runs, so it will answer captures from \"%s\"." % [
					str(body.pane_label), str(target.name)])
	return notes

func warn_after_move(moved: Array, target: Dictionary) -> void:
	var notes := move_notes(moved, target)
	if not notes.is_empty():
		ToastManager.warn(" ".join(notes), 8.0)

## Close one pane the user asked to close. Stopping a running command and
## discarding unsaved work are both questions; a Cancel leaves the pane.
func kill(body: Control) -> void:
	_call("close_flyout")
	var ws := session.workspace_for_body(body)
	if ws.is_empty():
		return
	close_guard.ask_close_then([body], func(): kill_now(body))

func kill_now(body: Control) -> void:
	# `_refresh_status_bar` keeps last_body synced to the focus owner, so this
	# tells us whether the pane being closed was the one holding the keyboard;
	# the second test also covers a closed pane's own title-bar button holding
	# the focus while another pane is "active".
	var ws := session.workspace_for_body(body)
	if ws.is_empty():
		return
	var held_focus: bool = ws.tm.last_body == body or _focus_owner_in(body)
	# The user discarded this Inspector pane, so its stored aim goes with it: a
	# later pane that reuses the id starts from the defaults, not from an
	# instruction the user removed. Only this explicit-close path removes it —
	# restart, profile activation, workspace close and layout restore reset the
	# manager directly (`tm.reset()`), so the aim still survives those.
	if body is InspectorPane:
		PaneInspectorStore.remove_state(str(body.attachment_id))
	# Decided before the pane leaves the tile list: the flood scan and the
	# divider-drag check both read the grid as it was while this pane lived.
	var animate := layout.motion_allowed(ws.tm)
	# Read the tile's split side before it leaves the model: a slide exit
	# moves the ghost toward it.
	var ti: int = ws.tm._tile_index_of(body)
	var edge: String = (str(ws.tm.tiles[ti].get("edge", "")) if ti >= 0 else "")
	ws.tm.kill(body, layout.close_transition.bind(edge, animate))
	_close_pane_settings_for(body)
	_call("apply_layout")
	if held_focus:
		# Otherwise the freed node takes focus with it and typing reaches
		# nothing until the user clicks a pane. The survivor is the last pane in
		# tile order - the one the tiling logic grows into the closed pane's
		# space - and it is activated before `_list()` so the sidebar accent
		# names it in this frame. A read-only survivor still becomes the active
		# pane (accent, status bar, "close active") and releases the keyboard
		# itself, the same rule a click applies.
		var survivor := session.last_pane_body(ws)
		if survivor != null:
			_call("activate_pane", [survivor])
	_call("list")

func kill_last() -> void:
	if not is_instance_valid(session.tm.last_body):
		return
	kill(session.tm.last_body)

## Change a pane's type. The old body is destroyed by the swap, so it answers
## first — for a running command as well as unsaved work.
func swap_pane(body: Control, new_type_name: String) -> void:
	var ws := session.workspace_for_body(body)
	if ws.is_empty():
		return
	close_guard.ask_close_then([body], func(): swap_pane_now(body, new_type_name), Callable(), true, "Switching the pane type")

func swap_pane_now(body: Control, new_type_name: String) -> void:
	var ws := session.workspace_for_body(body)
	if ws.is_empty():
		return
	var tm: TerminalManager = ws.tm
	var old_wrapper = null
	for t in tm.tiles:
		if tm._find_body(t.wrapper) == body:
			old_wrapper = t.wrapper
			break

	var new_body = tm.swap_pane(body, new_type_name)
	if new_body == null: return
	# The old body is freed by the swap; close its settings popup like a kill.
	_close_pane_settings_for(body)

	# Find the new wrapper (tile's wrapper was replaced in-place)
	var new_wrapper = null
	var new_edge := ""
	for t in tm.tiles:
		if tm._find_body(t.wrapper) == new_body:
			new_wrapper = t.wrapper
			new_edge = str(t.get("edge", ""))
			break

	# Remove old wrapper from grid, add new one.
	if old_wrapper:
		ws.grid.remove_child(old_wrapper)
	if new_wrapper:
		attach_pane_into(ws, new_wrapper, new_body)

	_call("apply_layout")
	# A type switch destroys the old body and builds the new one in the same
	# rect; the new pane arrives with the configured create transition.
	layout.create_transition(new_wrapper, tm, new_edge)
	_call("list")
	# The swapped-in body is the pane the user just acted on: record it and
	# apply the one focus rule (a terminal takes the keyboard, a read-only
	# pane releases it).
	_call("activate_pane", [new_body])

## The sidebar row's one menu — the same builder the title bar's overflow button
## opens, so both surfaces list the same actions and mark the same current type.
func on_pane_menu(body: Control, source_btn: Button) -> void:
	_call("close_flyout")
	var menu_parent := _host() as Control
	if menu_parent == null or not is_instance_valid(menu_parent):
		return
	session.tm.show_pane_actions_popup(
		body, menu_parent, source_btn.get_screen_position() + Vector2(0, source_btn.size.y))

## The reset primitive: every pane of the active workspace goes, no asking.
## Only the guarded entries below and the layout-rebuild internals call it.
func reset_now() -> void:
	session.tm.reset()
	_call("apply_layout")
	_call("list")

## The action phrase for a close-all: the palette's "Close all panes" names no
## workspace, so the confirmation has to.
func active_close_all_action() -> String:
	var ws_name := A11y.one_line(str(session.active_workspace().get("name", "")))
	return "Closing all panes in the '%s' workspace" % ws_name

## Reset the active workspace's panes — the user-facing paths (sidebar,
## shortcut, palette) and profile activation ask first.
func reset() -> void:
	close_guard.ask_close_then(
		session.pane_bodies(session.active_workspace()), reset_now, Callable(), true,
		active_close_all_action(), false)

## User-facing reset: clears the active workspace's panes AND the
## profile-accent state (a reset layout is no longer "that profile").
func do_reset() -> void:
	_call("close_flyout")
	close_guard.ask_close_then(
		session.pane_bodies(session.active_workspace()), do_reset_now, Callable(), true,
		active_close_all_action(), false)

func do_reset_now() -> void:
	reset_now()
	_call("clear_profile")

## The pane menu's "Move to workspace" submenu. Targets are addressed by
## workspace name, not index: a close or rename while the menu is open would
## repoint an index.
func append_move_menu(menu: PopupMenu, body: Control) -> void:
	var src := session.workspace_for_body(body)
	if src.is_empty() or session.workspaces.size() < 2:
		return
	var sub := PopupMenu.new()
	sub.name = "MoveToWorkspaceMenu"
	menu.add_child(sub)
	# `add_submenu_item`, not `set_item_submenu`: on 4.7.2 the setter accepts the
	# name and does nothing (the item opens no submenu), while the add form
	# binds it. No icon: the shared builder's item would need the setter.
	menu.add_submenu_item("Move to workspace", sub.name)
	menu.set_item_tooltip(menu.item_count - 1,
		"Move this pane, and the panes that follow it, to another workspace.")
	var followers := session.followers_of(body, src)
	for ws in session.workspaces:
		if ws.tm == src.tm:
			continue
		var label := "Move to \"%s\"" % str(ws.name)
		if not followers.is_empty():
			var names: Array[String] = []
			for f in followers:
				names.append(str(f.pane_label))
			label += " (with %s)" % " + ".join(names)
		sub.add_item(label)
		sub.set_item_metadata(sub.item_count - 1,
			{"kind": "move", "workspace": str(ws.name)})
	sub.index_pressed.connect(func(idx: int):
		var meta = sub.get_item_metadata(idx)
		menu.queue_free()
		if not (meta is Dictionary):
			return
		move_panes_to(body, str(meta.get("workspace", "")))
	)

func open_active_search() -> void:
	var ws := session.active_workspace()
	if ws.is_empty():
		return
	var body: Control = ws.tm.last_body if (ws.tm.last_body and is_instance_valid(ws.tm.last_body)) else null
	if not (body is TerminalPane):
		# Fall back to the first terminal in the active workspace.
		for t in ws.tm.tiles:
			var b = ws.tm._find_body(t.wrapper)
			if b is TerminalPane:
				body = b
				break
	if body is TerminalPane:
		body._toggle_search()
