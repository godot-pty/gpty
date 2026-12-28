class_name WorkspaceTabCoordinator
extends RefCounted
# Tab authority for GUI-157: workspace create/switch/close/clear/rename/cwd,
# WorkspaceStore save/load/build/restore and restore-time tile attachment.
# Session remains the one canonical workspace/tab state authority: this module
# owns no duplicate workspace array and never copies the live list. Constructed
# before `_ready()` with explicit collaborators, a weak host for scene-tree UI
# and root callbacks for UI refresh; no autoload or tree work in the constructor.

## The first workspace a session creates is the default one; there is no
## seeded workspace to inherit a name or a directory from.
const IMPLIED_WORKSPACE_NAME := "Default"

var session: WorkspaceSession
var pane_lifecycle: WorkspacePaneLifecycle
var trust: WorkspaceTrustGate
var layout: WorkspaceLayoutCoordinator
var _host_ref: WeakRef
var _callbacks: Dictionary = {}

func _init(
		session_ref: WorkspaceSession,
		pane_lifecycle_ref: WorkspacePaneLifecycle,
		trust_ref: WorkspaceTrustGate,
		layout_ref: WorkspaceLayoutCoordinator,
		host: Node,
		callbacks: Dictionary = {},
) -> void:
	session = session_ref
	pane_lifecycle = pane_lifecycle_ref
	trust = trust_ref
	layout = layout_ref
	_host_ref = weakref(host) if host != null else null
	_callbacks = callbacks

func _host() -> Node:
	if _host_ref == null:
		return null
	var host = _host_ref.get_ref()
	return host if host is Node else null

## Invoke a root callback. Every callback is wired explicitly before `_ready`;
## a missing one is reported loudly rather than silently dropping a view update.
func _call(key: String, args: Array = []) -> void:
	var callback: Callable = _callbacks.get(key, Callable())
	if not callback.is_valid():
		push_error("WorkspaceTabCoordinator: missing callback '%s'" % key)
		return
	callback.callv(args)

## The close-walk consent lives in the root's CloseGuard; the coordinator
## forwards the continuation without holding a back-reference to it.
func _ask_close(
		bodies: Array,
		next: Callable,
		declined := Callable(),
		ask_running := true,
		action := "Closing",
		qualify_entries := true,
) -> void:
	_call("ask_close", [bodies, next, declined, ask_running, action, qualify_entries])

func new_workspace_container(ws_name: String, ws_cwd := "", ws_id := "") -> Dictionary:
	var host := _host()
	if host == null or not is_instance_valid(host):
		return {}
	var grid = Control.new()
	grid.name = "Grid%d" % session.workspaces.size()
	grid.anchor_left = 0.0; grid.anchor_right = 1.0
	grid.anchor_top = 0.0; grid.anchor_bottom = 1.0
	host.add_child(grid)
	var tm = TerminalManager.new()
	tm._pane_settings_panel = session.tm._pane_settings_panel
	layout.attach_dividers(grid, tm)
	_call("wire_tm", [tm])
	grid.visible = false
	grid.process_mode = Node.PROCESS_MODE_DISABLED
	return {"name": ws_name, "grid": grid, "tm": tm, "profile": "",
		# The id outlives a rename and is what a pane's own directory is keyed
		# by; a restored workspace keeps the one the store carried.
		"id": ws_id if ws_id != "" else PaneTypes.new_workspace_id(),
		"cwd": ws_cwd}

func apply_active_workspace_view() -> void:
	if session.workspaces.is_empty():
		apply_empty_workspace_view()
		return
	session.tm = session.workspaces[session.active].tm
	session.grid = session.workspaces[session.active].grid
	for i in session.workspaces.size():
		session.workspaces[i].grid.visible = (i == session.active)
		session.workspaces[i].grid.process_mode = (
			Node.PROCESS_MODE_INHERIT if i == session.active
			else Node.PROCESS_MODE_DISABLED)
	_call("update_workspace_ui")
	# The profile accent belongs to the workspace, not the app: a profile
	# activated in W1 must not stay lit while W2 (which never activated one)
	# is active. Each workspace records its own profile name, and every
	# switch, creation and restore re-derives the accent from it.
	var active_ws := session.active_workspace()
	session.active_profile = str(active_ws.get("profile", "")) if not active_ws.is_empty() else ""
	_call("refresh_profile_buttons")
	_call("apply_layout")
	_call("list")
	_call("sync_titlebars")
	_call("refresh_status_bar")
	# The same rule as every other activation path: a terminal takes the
	# keyboard, a read-only pane releases it. A bare `grab_focus()` here raised
	# an engine error for the latter on every workspace switch. When the
	# workspace has no remembered pane, pick its first terminal: `last_body`
	# is only ever set by a click, a spawn, or a focus event, and startup sets
	# none of them — leaving the first keystroke after launch with nowhere to
	# go (UX-01).
	var body: Control = session.tm.last_body
	if body == null or not is_instance_valid(body):
		body = session.fallback_active_body()
	if body:
		_call("activate_pane", [body])

## The state with no workspace: the home pair is an empty host, the guide owns
## the content area, and the sidebar shows no rows and no close-all trash.
func apply_empty_workspace_view() -> void:
	session.active = -1
	session.tm = session.home_tm
	session.grid = session.home_grid
	session.home_grid.visible = false
	session.home_grid.process_mode = Node.PROCESS_MODE_DISABLED
	session.active_profile = ""
	_call("refresh_profile_buttons")
	_call("update_workspace_ui")
	_call("apply_layout")
	_call("list")
	_call("refresh_status_bar")

func switch_workspace(idx: int) -> void:
	_call("close_flyout")
	if session.workspaces.is_empty() or idx < 0 or idx >= session.workspaces.size() \
			or idx == session.active:
		return
	save_to_store()
	var had_previous := session.active >= 0 and session.active < session.workspaces.size()
	var previous_grid: Control = session.grid
	if had_previous and previous_grid != null \
			and previous_grid.has_meta(UiMotion.ARRIVAL_META):
		# A switch during an arrival settles the outgoing grid: the hidden
		# grid keeps no live tween and returns at full alpha next time.
		UiMotion.arrive(previous_grid, 0.0, 0.0)
	session.active = idx
	# A view change only. Every setting already reached the hidden workspaces'
	# panes through `_on_settings_changed`; re-applying them here pushed the
	# palette into grids that had not changed and, through the window mode, paid
	# a window-server round trip on every switch (the measured second in
	# "A workspace switch costs about a second on the daily-use set").
	apply_active_workspace_view()
	if had_previous and session.grid != null and UiMotion.enabled():
		# Display-only after the layout: the outgoing grid is hidden and its
		# process mode disabled, so there is no crossfade and no second live
		# grid - only the incoming grid fades in (alpha only; a rise in a
		# full-rect grid would fight its anchors).
		UiMotion.arrive(session.grid, 90.0, 0.0)

func add_workspace() -> void:
	_call("close_flyout")
	if session.workspaces.size() >= WorkspaceSession.MAX_WORKSPACES:
		ToastManager.warn("Maximum %d workspaces" % WorkspaceSession.MAX_WORKSPACES)
		return
	# The first workspace a session creates is the default one; there is no
	# seeded workspace to inherit a name or a directory from.
	var ws_name = IMPLIED_WORKSPACE_NAME if session.workspaces.is_empty() \
		else "Workspace %d" % session.next_workspace_number()
	# A new workspace starts where the current one points, the way a new
	# terminal tab does; the folder menu changes it independently afterwards.
	var ws = new_workspace_container(
		ws_name, str(session.active_workspace().get("cwd", "")))
	if ws.is_empty():
		return
	session.workspaces.append(ws)
	# Blank slate: no auto-spawned terminal — the user decides what fills it.
	switch_workspace(session.workspaces.size() - 1)

## A blank workspace for `profile`, switched to so the session's active
## grid/TM follow it. Named after the profile (a second one from the same
## profile gets " 2", " 3" …) and pointing where the current workspace points,
## the same way a new tab inherits its directory. Returns {} at the cap; with
## no active workspace it simply starts without an inherited directory.
func create_workspace_for_profile(profile: Dictionary) -> Dictionary:
	if session.workspaces.size() >= WorkspaceSession.MAX_WORKSPACES:
		return {}
	var taken := {}
	for ws in session.workspaces:
		taken[str(ws.name)] = true
	var ws := new_workspace_container(
		WorkspaceStore.unique_name(str(profile.get("name", "Profile")), taken),
		str(session.active_workspace().get("cwd", "")))
	if ws.is_empty():
		return {}
	session.workspaces.append(ws)
	switch_workspace(session.workspaces.size() - 1)
	return ws

func close_workspace(idx: int) -> void:
	_call("close_flyout")
	if session.workspaces.is_empty() or idx < 0 or idx >= session.workspaces.size():
		return
	var ws: Dictionary = session.workspaces[idx]
	var ws_name := A11y.one_line(str(ws.get("name", "")))
	_ask_close(
		session.pane_bodies(ws), func(): close_workspace_now(idx), Callable(), true,
		"Closing the '%s' workspace" % ws_name, false)

func close_workspace_now(idx: int) -> void:
	# Re-checked: the ask is deferred, so the list it was made against may
	# have moved on (another close, a restore) by the time it is answered.
	if session.workspaces.is_empty() or idx < 0 or idx >= session.workspaces.size():
		return
	var ws: Dictionary = session.workspaces[idx]
	session.workspaces.remove_at(idx)
	ws.tm.reset()
	# A pane's own directory is keyed by workspace id, so a workspace that is
	# gone takes its entries with it.
	PaneCwdStore.drop_workspace(str(ws.get("id", "")))
	# The home pair is the empty host for the zero-workspace state; it is
	# never freed. Every other workspace owns its grid.
	if ws.grid != session.home_grid:
		ws.grid.queue_free()
	if session.workspaces.is_empty():
		apply_empty_workspace_view()
		save_to_store()
		return
	if idx == session.active:
		session.active = clampi(idx, 0, session.workspaces.size() - 1)
		apply_active_workspace_view()
		_call("on_settings_changed")
	elif idx < session.active:
		session.active -= 1
	_call("update_workspace_ui")
	save_to_store()

## The Workspaces title row's close-all. Every pane in every workspace is asked
## first, the same walk a workspace close uses; the entries name their workspace.
func close_all_workspaces() -> void:
	_call("close_flyout")
	if session.workspaces.is_empty():
		return
	_ask_close(
		session.all_pane_bodies(), close_all_workspaces_now, Callable(), true,
		"Closing all workspaces")

func close_all_workspaces_now() -> void:
	for ws in session.workspaces:
		PaneCwdStore.drop_workspace(str(ws.get("id", "")))
		ws.tm.reset()
		if ws.grid != session.home_grid:
			ws.grid.queue_free()
	session.workspaces.clear()
	session.home_tm.reset()
	apply_empty_workspace_view()
	save_to_store()

## The workspace More menu's Clear Workspace: empty `idx` without switching to
## it. The ask names the workspace and walks its panes (running work and unsaved
## edits), exactly as closing that workspace would.
func clear_workspace(idx: int) -> void:
	if idx < 0 or idx >= session.workspaces.size():
		return
	var ws: Dictionary = session.workspaces[idx]
	var ws_name := A11y.one_line(str(ws.get("name", "")))
	_ask_close(
		session.pane_bodies(ws), func(): clear_workspace_now(ws), Callable(), true,
		"Closing all panes in the '%s' workspace" % ws_name, false)

func clear_workspace_now(ws: Dictionary) -> void:
	if session.workspaces.find(ws) == -1:
		return
	ws.tm.reset()
	# A cleared workspace is no longer the profile it was built from, the same
	# rule `_do_reset_now` applies to the active one.
	ws["profile"] = ""
	if ws.tm == session.tm:
		session.active_profile = ""
		apply_active_workspace_view()
	save_to_store()

## The one workspace-row menu. Built per open and freed on close (the
## `show_pane_actions_popup` pattern), so it always names the current directory.
func on_workspace_menu(idx: int, source_btn: Button) -> void:
	if idx < 0 or idx >= session.workspaces.size():
		return
	var host := _host()
	if host == null or not is_instance_valid(host):
		return
	var ws: Dictionary = session.workspaces[idx]
	var menu := PopupMenu.new()
	menu.name = "WorkspaceActionsMenu"
	var dir := str(ws.get("cwd", ""))
	var dir_tip := "Working directory: %s" % (
		dir if dir != "" else "default (the user's home directory)")
	MenuItems.add(menu, Icons.PENCIL, "Rename Workspace",
		"Rename '%s'" % str(ws.get("name", "")),
		{"kind": "rename", "index": idx})
	MenuItems.add(menu, Icons.FOLDER, "Set Directory", dir_tip,
		{"kind": "cwd", "index": idx})
	MenuItems.add(menu, Icons.DELETE, "Clear Workspace",
		"Close every pane in '%s'" % str(ws.get("name", "")),
		{"kind": "clear", "index": idx})
	menu.index_pressed.connect(func(i: int):
		var meta = menu.get_item_metadata(i)
		menu.queue_free()
		if not (meta is Dictionary):
			return
		var action: Dictionary = meta
		var at := int(action.get("index", -1))
		if at < 0 or at >= session.workspaces.size():
			return
		match str(action.get("kind", "")):
			"rename": _call("begin_workspace_rename", [at])
			"cwd": open_workspace_cwd_dialog(at)
			"clear": clear_workspace(at)
	)
	host.add_child(menu)
	menu.position = source_btn.get_screen_position() + Vector2(0, source_btn.size.y)
	menu.reset_size()
	menu.popup()
	menu.popup_hide.connect(menu.queue_free)

func rename_workspace(idx: int, new_name: String) -> void:
	if session.workspaces.is_empty() or idx < 0 or idx >= session.workspaces.size():
		return
	var clean := WorkspaceStore.sanitize_name(new_name)
	if session.workspaces[idx].name == clean:
		return  # no-op — also absorbs the duplicate blur/enter commit
	session.workspaces[idx].name = clean
	_call("update_workspace_ui")
	save_to_store()

## Pick a workspace's default directory. It applies to terminals spawned
## after the change — a freshly activated profile included — and never moves
## a live shell, so the user's running work is untouched.
func open_workspace_cwd_dialog(idx: int) -> void:
	if idx < 0 or idx >= session.workspaces.size():
		return
	var host := _host()
	if host == null or not is_instance_valid(host):
		return
	var ws: Dictionary = session.workspaces[idx]
	var dialog := AppDialog.picker(host, "Working directory for %s" % str(ws.get("name", "")),
		FileDialog.FILE_MODE_OPEN_DIR)
	var start := str(ws.get("cwd", ""))
	if start == "":
		start = PaneCwdStore.home_dir()
	if start != "" and DirAccess.dir_exists_absolute(start):
		dialog.current_dir = start
	dialog.add_button("Use default", true, "default")
	dialog.custom_action.connect(func(action: StringName):
		if action == &"default":
			set_workspace_cwd(idx, "")
			dialog.queue_free()
	)
	dialog.dir_selected.connect(func(dir: String):
		set_workspace_cwd(idx, dir)
		dialog.queue_free()
	)
	dialog.canceled.connect(dialog.queue_free)
	AppDialog.popup(dialog, 0.6)

func set_workspace_cwd(idx: int, dir: String) -> void:
	if idx < 0 or idx >= session.workspaces.size():
		return
	var clean := WorkspaceStore.sanitize_cwd(dir)
	if dir != "" and clean == "":
		ToastManager.warn("That working directory is not a usable absolute path")
		return
	if clean != "" and not DirAccess.dir_exists_absolute(clean):
		ToastManager.warn("Working directory does not exist: %s" % clean)
		return
	var ws: Dictionary = session.workspaces[idx]
	if str(ws.get("cwd", "")) == clean:
		return
	# A directory is a trust input only where the spawn is already untrusted:
	# the plan keys this workspace will restore carry its directory (see
	# `PaneTypes.tile_plan_key`), so a new directory is a plan the consent
	# memory does not cover. A workspace whose tiles all run the default shell
	# changes directory without a prompt — the accepted case.
	var tiles := session.gather_tiles_from(ws.tm)
	if WorkspaceTrustGate.tiles_untrusted_without_consent(tiles, clean):
		trust.ask_workspace_cwd_change(
			str(ws.get("name", "")), clean, tiles,
			func(): apply_workspace_cwd(idx, clean))
		return
	apply_workspace_cwd(idx, clean)

func apply_workspace_cwd(idx: int, clean: String) -> void:
	if idx < 0 or idx >= session.workspaces.size():
		return
	var ws: Dictionary = session.workspaces[idx]
	if str(ws.get("cwd", "")) == clean:
		return
	ws["cwd"] = clean
	_call("update_workspace_ui")
	save_to_store()
	if clean == "":
		ToastManager.info("Workspace '%s' uses the default directory" % ws.name)
	else:
		ToastManager.info("Workspace '%s' starts new terminals in %s" % [ws.name, clean])

func save_to_store() -> void:
	# Zero workspaces is a saved state too: the next launch restores the guide.
	WorkspaceStore.save(session.active, session.all_layouts())

# ── Workspace (tab set) lifecycle ─────────────────────────────────────

func init_workspaces() -> void:
	teardown_workspaces()
	var store = WorkspaceStore.load()
	var wss: Array = store.get("workspaces", [])
	# No store and no legacy layout is a real state: a first run has no
	# workspace and no pane, and the first pane the user creates makes the
	# "Default" workspace. Only the legacy import synthesizes a workspace,
	# because it is migrating a layout the user actually saved - and only a
	# missing store migrates. An empty `wss` is also the saved "closed every
	# workspace" state; importing there resurrected the old layout on every
	# launch after a close-all.
	if wss.is_empty() and not WorkspaceStore.has_store():
		var legacy = WorkspaceStore.import_legacy_layout()
		if not legacy.is_empty():
			wss = [{"name": "Workspace 1", "layout": legacy}]
	var entries: Array[Dictionary] = []
	for entry in wss:
		if not (entry is Dictionary):
			continue
		# `WorkspaceStore.load` mints an id for a store that predates the
		# field; the legacy-import branch's synthesized entry has none, so it
		# gets one here. Either way the workspace owns it from now on.
		var entry_id := PaneTypes.sanitize_workspace_id(str(entry.get("id", "")))
		if entry_id == "":
			entry_id = PaneTypes.new_workspace_id()
		entries.append({
			"id": entry_id,
			"name": WorkspaceStore.sanitize_name(str(entry.get("name", ""))),
			"cwd": WorkspaceStore.sanitize_cwd(str(entry.get("cwd", ""))),
			# Already sanitized by `WorkspaceStore.load`; the legacy-import
			# branch's synthesized entry has no field and stays unknown.
			"grid_unit": int(entry.get("grid_unit", 0)),
			"layout": tiles_from(entry.get("layout", [])),
		})
	var active: int = clampi(int(store.get("active", 0)), 0, maxi(entries.size() - 1, 0))

	# A pane's own directory is keyed by workspace id, so an entry belonging to
	# a workspace that no longer exists is dead weight: a hand-edited store, or
	# a workspace closed while nothing pruned. This is the one place the window
	# knows the complete surviving set.
	var live_ids := PackedStringArray()
	for entry in entries:
		live_ids.append(str(entry.get("id", "")))
	PaneCwdStore.retain_workspaces(live_ids)

	# Workspace trust: warn if any saved shell differs from the configured
	# default. Cancel keeps the layout but swaps untrusted shells out —
	# every workspace is rebuilt with the default shell instead. The consent
	# memory applies first: a tile whose exact spawn plan an approval covers
	# does not count, so a workspace saved from an approved profile restores
	# without re-asking.
	var untrusted := trust.untrusted_workspace_indices(entries)
	if not untrusted.is_empty():
		trust.show_multi_trust_dialog(entries, active, untrusted, build_workspaces)
		return
	build_workspaces(entries, active)

func teardown_workspaces() -> void:
	for ws in session.workspaces:
		ws.tm.reset()
		if ws.grid != session.home_grid:
			ws.grid.queue_free()
	session.workspaces.clear()
	# A re-restore (reset, import, the trust dialog's retry) primes again.
	layout.reset_primer()
	# The home pair is the empty host. Resetting it here clears a workspace 0
	# from an earlier restore and removes the window where `tm`/`grid` could
	# point at a just-freed grid while the trust dialog is open.
	session.home_tm.reset()
	session.tm = session.home_tm
	session.grid = session.home_grid
	session.home_grid.visible = false
	session.home_grid.process_mode = Node.PROCESS_MODE_DISABLED
	_call("apply_layout")

func build_workspaces(entries: Array[Dictionary], active: int) -> void:
	for i in entries.size():
		var ws: Dictionary
		var ws_cwd := str(entries[i].get("cwd", ""))
		if i == 0:
			ws = {"name": entries[i].get("name", "Workspace 1"),
				"grid": session.home_grid, "tm": session.home_tm, "profile": "",
				"id": str(entries[i].get("id", "")), "cwd": ws_cwd}
		else:
			ws = new_workspace_container(
				str(entries[i].get("name", "")), ws_cwd, str(entries[i].get("id", "")))
			if ws.is_empty():
				continue
		session.workspaces.append(ws)
		var layout_tiles: Array = entries[i].get("layout", [])
		layout_tiles = TerminalManager.scale_layout(
			layout_tiles, int(entries[i].get("grid_unit", 0)))
		restore_into(ws, tiles_from(layout_tiles))
	session.active = -1 if session.workspaces.is_empty() \
		else clampi(active, 0, session.workspaces.size() - 1)
	apply_active_workspace_view()

func restore_into(ws: Dictionary, tiles: Array[Dictionary]) -> void:
	var tm: TerminalManager = ws.tm
	tm.reset()
	# Sanitize the whole set first: an id collision is a property of the set
	# (and of the panes already live in other workspaces), and a companion may
	# reference a terminal that appears later in the list. Resolving both
	# before a body exists is what keeps the companion on its own terminal —
	# renaming at attach time would leave it pointed at the other instance.
	var plans: Array[Dictionary] = []
	for td in tiles:
		if not (td is Dictionary): continue
		var st = PaneTypes.sanitize_tile(td, PaneTypes.GRID)
		if st.is_empty(): continue
		plans.append({"tile": st, "legacy_shell": td.get("shell", "")})
	session.resolve_tile_ids(plans)
	# The window's ceiling, applied where a file's tile count is spent: this
	# workspace's own panes were just reset, so the room is what the other
	# workspaces leave. A layout or profile with more tiles than that restores
	# the ones that fit and names the rest rather than starting a process per
	# tile until the machine gives out.
	var room := session.live_pane_room()
	var restored := 0
	var skipped_by_limit := 0
	var dropped_env: Array[String] = []
	var dropped_settings: Array[String] = []
	for plan_idx in plans.size():
		if restored >= room:
			skipped_by_limit = plans.size() - plan_idx
			break
		var plan: Dictionary = plans[plan_idx]
		var st: Dictionary = plan["tile"]
		var settings: Dictionary = st["settings"]
		var type_name: String = st["type_name"]

		# A file's settings went through the pane type's closed table; whatever
		# it refused is named here once, so a typo or a crafted layout is
		# visible instead of silently changing the pane.
		for key in st.get("dropped", PackedStringArray()):
			var label: String = str(settings.get("pane_name", type_name))
			dropped_settings.append("%s: %s" % [label, PaneTypes._trust_text(str(key))])

		# A file must not carry env. Legacy tiles may have one; it is dropped
		# here — named in the notice, never adopted into the pane-env store,
		# because adopting would launder a hostile file's payload into the
		# trusted map. The pane's own env comes from PaneEnvStore at spawn.
		var file_env := str(settings.get("shell_env", "")).strip_edges()
		if file_env != "":
			settings.erase("shell_env")
			var label: String = str(settings.get("pane_name", type_name))
			dropped_env.append("%s: %s" % [label, PaneTypes._trust_text(file_env)])

		var body = tm.create_body(type_name)
		if body == null: continue
		body.apply_settings(settings)

		# The workspace owns the directory; a tile cannot carry one. The pane's
		# own override is read at attach (`apply_user_state`), and `spawn_cwd()`
		# resolves the two at spawn. Every type that starts a child gets it,
		# so a restored `cli_view` runs where its terminal neighbour does.
		if "workspace_cwd" in body:
			body.workspace_cwd = str(ws.get("cwd", ""))

		# A terminal tile's program comes from `command` (a tool override such
		# as "lazygit"), then `shell`, then the tile's legacy `shell` key, and
		# falls back to the configured shell. `tile_program` is that one
		# derivation; the spawn itself expands a `launch` line instead.
		if type_name == "terminal":
			var sh := PaneTypes.tile_program(
				{"settings": settings, "shell": plan["legacy_shell"]},
				SettingsManager.cfg_shell_command)
			SettingsManager.apply_to_terminal(body)
			body.shell_command = sh

		var title = PaneTypes.ALL.get(type_name, {}).get("name", type_name)
		var w = tm._build_wrapper_body(body, title)

		pane_lifecycle.attach_pane_into(ws, w, body)
		tm.tiles.append({wrapper = w, col = st["col"], row = st["row"],
			cspan = st["cspan"], rspan = st["rspan"]})
		restored += 1
	# A workspace's saved layout is the whole state: an empty one stays empty
	# and `_apply_layout` shows the guide. There is no first-run seed.

	if skipped_by_limit > 0:
		ToastManager.warn(
			"Restored %d of %d panes. %s"
			% [restored, plans.size(), session.pane_ceiling_refusal()], 8.0)

	if not dropped_env.is_empty():
		var shown := dropped_env.slice(0, 3)
		var shown_ps := PackedStringArray()
		for s in shown:
			shown_ps.append(s)
		var more := dropped_env.size() - shown.size()
		var tail := ""
		if more > 0:
			tail = " (+%d more pane%s)" % [more, "s" if more > 1 else ""]
		ToastManager.warn(
			"Saved pane environment was dropped%s: %s. Files cannot supply environment — set it again in Pane Settings → Environment."
			% [tail, ", ".join(shown_ps)], 8.0)

	if not dropped_settings.is_empty():
		var shown_settings := dropped_settings.slice(0, 3)
		var shown_ps := PackedStringArray()
		for s in shown_settings:
			shown_ps.append(s)
		var more_settings := dropped_settings.size() - shown_settings.size()
		var tail_settings := ""
		if more_settings > 0:
			tail_settings = " (+%d more)" % more_settings
		ToastManager.warn(
			"Unsupported pane setting%s ignored in the saved layout%s: %s. A layout may only set the settings a pane saves; change the rest in Pane Settings."
			% ["" if dropped_settings.size() == 1 else "s", tail_settings, ", ".join(shown_ps)], 8.0)

func tiles_from(raw: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for td in raw:
		if td is Dictionary:
			out.append(td)
	return out

func restore() -> void:
	# Palette "load": reload the saved workspace set from disk. Every pane in
	# every workspace is about to be destroyed, so all of them are asked.
	_ask_close(
		session.all_pane_bodies(), init_workspaces, Callable(), true,
		"Restoring the saved workspaces")
