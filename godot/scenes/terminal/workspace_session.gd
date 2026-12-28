class_name WorkspaceSession
extends RefCounted
# Canonical workspace state authority for GUI-157: the live workspace list,
# active index/profile, home/active grid and TerminalManager, pane queries and
# counts, pane identity/re-keying, and IPC pane target resolution. Constructed
# by `Workspace` before `_ready()`; constructors do no autoload or tree work.

## The workspace cap: the sidebar's new-workspace button, the profile's
## "open in a new workspace" action and the store's clamped `active` index all
## use it, so a ninth tab can never be created by one path and refused by
## another.
const MAX_WORKSPACES := 8

## The live-pane ceiling for the whole window — every workspace, because a
## hidden workspace's panes keep their PTY, child process and grid alive. Every
## path that can create a pane shares `pane_ceiling_refusal`: the control
## socket (`newPane`, `paneRun`), the palette and sidebar spawns, a profile
## activation, and a workspace/profile restore from a file.
## Measured on the headless GUI (2026-10-30): a pane costs about 6 MB in its
## shell, and the GUI grows by under 1 MB per pane (279 MB with 64 panes, 323 MB
## with 128); creating panes spends about 40 ms each, so the most one operation
## can legitimately create here is 96 panes — about 0.9 GB (GUI 295 MB, shells
## 596 MB) and 3.9 s, which still fits inside a control-socket caller's 5 s
## timeout; a 128-tile restore overran that timeout and a 300-tile one left
## `list-panes` answering in seconds. One workspace holds 64 panes at the
## divider's `MIN_TILE` floor, so this is one and a half full grids — no
## hand-built layout comes near it — while a caller or a file can no longer
## spend a machine's processes and memory without end.
const MAX_LIVE_PANES := 96

## Canonical workspaces: {name: String, grid: Control, tm: TerminalManager,
## profile: String, id: String, cwd: String}. The dictionaries are live; tests
## and the root keep references to them across renames and switches.
var workspaces: Array[Dictionary] = []
var active: int = 0
## Active workspace's profile name (sidebar accent; re-derived on every switch).
var active_profile: String = ""
## The permanent empty host. `tm`/`grid` point at the active workspace, and at
## this pair when there is none; it is never freed.
var home_grid: Control
var home_tm: TerminalManager
var grid: Control
var tm: TerminalManager = TerminalManager.new()


## Live panes across every workspace: the number `MAX_LIVE_PANES` bounds.
## Tiles, not bodies, so a restore that is already placing wrappers counts
## against the ceiling exactly like a live pane does.
func live_pane_count() -> int:
	var n := 0
	for ws in workspaces:
		n += ws.tm.tiles.size()
	return n

## How many more panes may be created right now (never negative).
func live_pane_room() -> int:
	return maxi(MAX_LIVE_PANES - live_pane_count(), 0)

## "" while a pane may still be created, otherwise the refusal, naming the
## limit. The one decision behind every creation path: a toast, a caller's
## error and a restore notice all print this text, and the number in it comes
## from `MAX_LIVE_PANES` so none of them can state a different limit.
func pane_ceiling_refusal() -> String:
	var live := live_pane_count()
	if live < MAX_LIVE_PANES:
		return ""
	return "Pane limit reached: this window holds %d panes (the limit is %d). Close a pane to make room." % [live, MAX_LIVE_PANES]

## The bodies of one workspace, in tile order.
func pane_bodies(ws: Dictionary) -> Array:
	var bodies := []
	if ws.is_empty():
		return bodies
	for t in ws.tm.tiles:
		var body = ws.tm._find_body(t.wrapper)
		if body != null:
			bodies.append(body)
	return bodies

## The panes that follow `body` inside `ws`: today the Reasoning pane's
## `source_attachment_id` link (the one type implementing `retarget_source`).
## Same-workspace only, mirroring `retarget_companions`: a link into another
## workspace already observes nothing, and pulling it would take the pane from
## the workspace that owns it.
func followers_of(body: Control, ws: Dictionary) -> Array[Control]:
	var out: Array[Control] = []
	if ws.is_empty() or not (body is TerminalPane):
		return out
	var id := str(body.get("attachment_id"))
	if id == "":
		return out
	for t in ws.tm.tiles:
		var other = ws.tm._find_body(t.wrapper)
		if other == null or other == body or not other.has_method("retarget_source"):
			continue
		if str(other.get("source_attachment_id")) == id:
			out.append(other)
	return out

## A label is numbered per TerminalManager, so an admitted pane can collide
## with one already there and label-addressed IPC then refuses every match as
## ambiguous. The admitted pane takes the next free label of its type. Only on
## collision: a label is how the user knows the pane.
func renumber_label_if_taken(tm: TerminalManager, body: Control) -> void:
	var label := str(body.pane_label)
	for t in tm.tiles:
		var other = tm._find_body(t.wrapper)
		if other == null or other == body:
			continue
		if str(other.pane_label) == label:
			body.pane_label = tm._next_label(body._pane_type())
			return

## Every pane of every workspace — hidden workspaces keep live panes.
func all_pane_bodies() -> Array:
	var bodies := []
	for ws in workspaces:
		bodies.append_array(pane_bodies(ws))
	return bodies

## The last pane of `ws` in tile order — the survivor when the active pane
## closes (the tiling logic grows that tile into the freed space). Any type
## qualifies: a read-only pane owns the sidebar accent and "close active".
func last_pane_body(ws: Dictionary) -> Control:
	if ws.is_empty():
		return null
	var tiles: Array = ws.tm.tiles
	for i in range(tiles.size() - 1, -1, -1):
		var body = ws.tm._find_body(tiles[i].wrapper)
		if body != null:
			return body
	return null

## Every pane is addressed over IPC by its `attachment_id`, and resolution
## returns the first match — so two panes sharing an id make inject, read,
## status, wait, kill and focus silently act on the wrong one. Duplicates
## come from saved tiles (a profile or workspace file naming the same id
## twice) or ids typed into the pane settings; regenerate on collision.
func ensure_unique_attachment_id(body: Control) -> void:
	var id: String = str(body.get("attachment_id"))
	if id == "":
		return
	if not attachment_id_in_use(id, body):
		return
	var replacement := PaneTypes.generate_attachment_id()
	for _i in 32:
		if not attachment_id_in_use(replacement, body):
			break
		replacement = PaneTypes.generate_attachment_id()
	body.attachment_id = replacement
	on_duplicate_rename(id, replacement)

## A collision rename is not a user gesture: the user-owned state keyed by the
## old id is carried to the new one, and the change is reported (the id shows
## in the pane settings and addresses the pane over IPC). Shared by the
## attach-time check and the restore pre-pass so both paths behave the same.
func on_duplicate_rename(old_id: String, new_id: String) -> void:
	carry_pane_env(old_id, new_id)
	carry_pane_scheme(old_id, new_id)
	PaneInspectorStore.copy_state(old_id, new_id)
	ToastManager.warn("Duplicate pane id '%s' renamed to '%s'" % [old_id, new_id])

## True when any *other* pane in any workspace already carries `id`.
func attachment_id_in_use(id: String, except: Control) -> bool:
	for ws in workspaces:
		if ws.is_empty() or not ws.has("tm"):
			continue
		for t in ws.tm.tiles:
			var other = ws.tm._find_body(t.wrapper)
			if other == null or other == except:
				continue
			if str(other.get("attachment_id")) == id:
				return true
	return false

## Resolve every restored tile's `attachment_id` before any body exists, then
## rewrite the set's companion references through the same map.
##
## A profile can be activated in more than one workspace, so its saved ids
## (e.g. `agent-terminal`) collide with the instance already live elsewhere. The
## attach path renames the duplicate, but by then a later tile may already have
## stored the original id as its `source_attachment_id`: the Reasoning pane
## would follow the *other* workspace's terminal. Inside a workspace the first
## tile keeps a repeated id, matching IPC's first-match resolution.
func resolve_tile_ids(plans: Array[Dictionary]) -> void:
	var reserved := {}
	for ws in workspaces:
		if ws.is_empty() or not ws.has("tm"):
			continue
		for t in ws.tm.tiles:
			var other = ws.tm._find_body(t.wrapper)
			if other != null:
				reserved[str(other.get("attachment_id"))] = true
	var remap := {}
	var kept := {}
	for plan in plans:
		var settings: Dictionary = plan["tile"]["settings"]
		var id := str(settings.get("attachment_id", ""))
		if id == "":
			continue  # `apply_settings` generates one; nothing can reference it
		if not reserved.has(id):
			reserved[id] = true
			kept[id] = true
			continue
		var replacement := PaneTypes.generate_attachment_id()
		for _i in 32:
			if not reserved.has(replacement):
				break
			replacement = PaneTypes.generate_attachment_id()
		reserved[replacement] = true
		settings["attachment_id"] = replacement
		on_duplicate_rename(id, replacement)
		if not remap.has(id):
			remap[id] = replacement
	if remap.is_empty():
		return
	for plan in plans:
		var settings: Dictionary = plan["tile"]["settings"]
		var source := str(settings.get("source_attachment_id", ""))
		if source != "" and remap.has(source) and not kept.has(source):
			settings["source_attachment_id"] = remap[source]

## A collision rename is not a user gesture, so the old id's env is *copied*:
## the entry still belongs to the pane holding that id in the other workspace,
## and both instances of a profile's logical pane should spawn with the
## environment the user set for it. Runs before the body enters the tree, where
## `_ready` reads the store (a terminal's spawn env).
func carry_pane_env(old_id: String, new_id: String) -> void:
	if old_id == "" or new_id == "" or old_id == new_id:
		return
	if not PaneEnvStore.has_env(old_id) or PaneEnvStore.has_env(new_id):
		return
	PaneEnvStore.set_env(new_id, PaneEnvStore.env_for(old_id))

## A rename the user made in Pane Settings moves the entry: the old id is no
## longer the pane's, so it must not carry the env any more. The companion
## inspector store moves separately (`PaneInspectorStore.move_state`).
func move_pane_env(old_id: String, new_id: String) -> void:
	if old_id == "" or new_id == "" or old_id == new_id:
		return
	var own_env := PaneEnvStore.env_for(old_id)
	PaneEnvStore.remove_env(old_id)
	if own_env != "":
		PaneEnvStore.set_env(new_id, own_env)

## A rename the user made in Pane Settings moves the scheme entry: the old id
## is no longer the pane's, so it must not carry the look any more.
func move_pane_scheme(old_id: String, new_id: String) -> void:
	if old_id == "" or new_id == "" or old_id == new_id:
		return
	var owned := PaneSchemeStore.scheme_for(old_id)
	PaneSchemeStore.remove_scheme(old_id)
	if owned != "":
		PaneSchemeStore.set_scheme(new_id, owned)

## A collision rename copies rather than moves, for env's reason: both instances
## are the same logical pane, so the look the user gave it follows.
func carry_pane_scheme(old_id: String, new_id: String) -> void:
	if old_id == "" or new_id == "" or old_id == new_id:
		return
	if not PaneSchemeStore.has_scheme(old_id) or PaneSchemeStore.has_scheme(new_id):
		return
	PaneSchemeStore.set_scheme(new_id, PaneSchemeStore.scheme_for(old_id))

## Re-point the companions that follow a pane renamed in Pane Settings.
##
## The follow link (`source_attachment_id`) is a display link, not an IPC id,
## so it is rewritten inside the renamed pane's own workspace only: the same
## profile can be live in another workspace under its own ids, and a rename
## here must not steal that workspace's companion. Companions opt in by
## implementing `retarget_source` - the pane decides whether a rename keeps its
## session state, which `apply_settings` (a *different* source) resets.
func retarget_companions(body: Control, previous_id: String) -> void:
	var new_id := str(body.attachment_id)
	if previous_id == "" or new_id == "" or new_id == previous_id:
		return
	var ws := workspace_for_body(body)
	if ws.is_empty():
		return
	for t in ws.tm.tiles:
		var other = ws.tm._find_body(t.wrapper)
		if other == null or other == body:
			continue
		if not other.has_method("retarget_source"):
			continue
		if str(other.get("source_attachment_id")) != previous_id:
			continue
		other.retarget_source(new_id)

func active_workspace() -> Dictionary:
	if workspaces.is_empty() or active < 0 or active >= workspaces.size():
		return {}
	return workspaces[active]

func workspace_for_body(body: Control) -> Dictionary:
	for ws in workspaces:
		for t in ws.tm.tiles:
			if ws.tm._find_body(t.wrapper) == body:
				return ws
	return {}

func workspace_names() -> Array[String]:
	var out: Array[String] = []
	for ws in workspaces:
		out.append(str(ws.name))
	return out

func workspace_dirs() -> Array[String]:
	var out: Array[String] = []
	for ws in workspaces:
		out.append(str(ws.get("cwd", "")))
	return out

func next_workspace_number() -> int:
	var max_n := 0
	for ws in workspaces:
		var ws_name: String = str(ws.name)
		if ws_name.begins_with("Workspace "):
			max_n = maxi(max_n, ws_name.substr("Workspace ".length()).to_int())
	return max_n + 1

## The pane a workspace should activate when it has no remembered one — at
## launch, on switching to a workspace that was restored but never visited,
## and after a profile rebuild. A terminal wins because only terminals take
## keyboard focus: activating the first tile of a read-only-first layout would
## leave the first keystroke nowhere. The first tile is the fallback so a
## read-only workspace still has an active pane (sidebar accent, status bar,
## "close active").
func fallback_active_body() -> Control:
	var first: Control = null
	for t in tm.tiles:
		var body = tm._find_body(t.wrapper)
		if body == null:
			continue
		if first == null:
			first = body
		if body is TerminalPane:
			return body
	return first

func gather_tiles() -> Array[Dictionary]:
	return gather_tiles_from(tm)

func gather_tiles_from(tm: TerminalManager) -> Array[Dictionary]:
	var ts: Array[Dictionary] = []
	for t in tm.tiles:
		var body = tm._find_body(t.wrapper)
		var settings = body._get_layout_state() if body and body.has_method("_get_layout_state") else {}
		ts.append({
			"col": t.col, "row": t.row,
			"cspan": t.cspan, "rspan": t.rspan,
			"settings": settings,
		})
	return ts

func all_layouts() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for ws in workspaces:
		out.append({
			# The id a pane's own directory is keyed by, so a restore keeps
			# the entries belonging to this workspace.
			"id": str(ws.get("id", "")),
			"name": ws.name,
			"cwd": str(ws.get("cwd", "")),
			"layout": gather_tiles_from(ws.tm),
			# The unit the geometry was written in, so a layout saved by an
			# older build (a coarser grid) still restores to the same shares.
			"grid_unit": PaneTypes.GRID,
		})
	return out

## Resolve an IPC pane target to the pane it names.
##
## A target is either an `attachment_id` (the public id, unique across every
## workspace) or a display label ("T1"). Labels are numbered per workspace and
## restart at 1, so two workspaces routinely hold a "T1": resolving that label
## to the active workspace's pane would hand an agent's command to a pane it
## never named - the user switching tabs while an agent works in the
## background is ordinary use, not an edge case. So an id always wins (it
## cannot be ambiguous), a label that matches exactly one pane in one
## workspace still resolves, and a label that matches several is refused.
##
## Returns `{body: Control}` on success, `{error: String, code: int}` when the
## target names nothing or names several panes; the refusal lists every
## candidate's workspace and attachment id, which is what the caller needs to
## address the pane it meant. The code is the refusal's JSON-RPC kind, decided
## here so no handler re-decides it: a missing target is a malformed request
## (`-32602`), an unknown or ambiguous one is app state (`-32000`).
func resolve_pane_target(target: String) -> Dictionary:
	if target == "":
		return {
			"error": "Pane target required",
			"code": WorkspaceIpcHandlers.CODE_INVALID_PARAMS,
		}
	for ws in workspaces:
		if ws.is_empty() or not ws.has("tm"):
			continue
		for t in ws.tm.tiles:
			var body = ws.tm._find_body(t.wrapper)
			if body != null and str(body.get("attachment_id")) == target:
				return {"body": body}
	var matches: Array = []
	for ws in workspaces:
		if ws.is_empty() or not ws.has("tm"):
			continue
		for t in ws.tm.tiles:
			var body = ws.tm._find_body(t.wrapper)
			if body == null or str(body.get("pane_label")) != target:
				continue
			matches.append({"body": body, "workspace": str(ws.name)})
	if matches.size() == 1:
		return {"body": matches[0]["body"]}
	if matches.is_empty():
		return {
			"error": "Pane '%s' not found" % target,
			"code": WorkspaceIpcHandlers.CODE_SERVER_ERROR,
		}
	var candidates: Array[String] = []
	for hit in matches:
		candidates.append("%s (%s)" % [hit["workspace"], str(hit["body"].attachment_id)])
	return {
		"error": "Pane '%s' is ambiguous: it names %s - address the pane by its id" % [
			target, ", ".join(candidates),
		],
		"code": WorkspaceIpcHandlers.CODE_SERVER_ERROR,
	}
