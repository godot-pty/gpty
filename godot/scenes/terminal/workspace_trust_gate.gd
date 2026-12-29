class_name WorkspaceTrustGate
extends RefCounted
# Trust authority for GUI-157: Workspace Trust plan checks and dialogs,
# plugin-install review/expiry, and post-install profile replacement. Created
# by `Workspace` before `_ready()` with the live Session, a weak host, and the
# host's settle/refresh callables; no autoload or tree work in the constructor
# and no reach-through to `Workspace` internals.

const PLUGIN_REVIEW_MAX_PENDING := 4

## Live canonical workspace state; re-bound when `Workspace._session` is
## replaced (a test fixture can inject a Session subclass).
var session: WorkspaceSession
var _host_ref: WeakRef
var _settle: Callable
var _refresh_profile_buttons: Callable
# pluginInstall reviews waiting on the dialog: id -> {dialog, timer}
var pending_plugin_reviews: Dictionary = {}
# Accepted installs that promised a same-name replacement: plugin id -> raw
# profile names the review named. Applied only after the plugin's record is
# visible, so a failed install deletes nothing.
var pending_profile_replacements: Dictionary = {}

func _init(
	session_ref: WorkspaceSession,
	host: Node,
	settle: Callable = Callable(),
	refresh_profile_buttons: Callable = Callable(),
) -> void:
	session = session_ref
	_host_ref = weakref(host) if host != null else null
	_settle = settle
	_refresh_profile_buttons = refresh_profile_buttons

func _host() -> Node:
	if _host_ref == null:
		return null
	var host = _host_ref.get_ref()
	return host if host is Node else null

## True when a saved tile would spawn other than this user's defaults: the
## program and arguments both decide, and env is stripped before any spawn.
static func tile_spawns_untrusted(td: Dictionary) -> bool:
	return PaneTypes.tile_spawns_untrusted(
		td, SettingsManager.cfg_shell_command)

static func tiles_untrusted(tiles: Array[Dictionary]) -> bool:
	for td in tiles:
		if tile_spawns_untrusted(td):
			return true
	return false

## The workspace's configured directory as the trust key names it: sanitized
## when usable, otherwise "" so a stale value cannot alias a spawn directory.
static func spawn_cwd(ws: Dictionary) -> String:
	var cwd := WorkspaceStore.sanitize_cwd(str(ws.get("cwd", "")))
	if cwd == "" or not DirAccess.dir_exists_absolute(cwd):
		return ""
	return cwd

## The restore gate with the consent memory applied: an untrusted tile whose
## exact spawn plan (program, argv, and the workspace directory) an approval
## covers no longer counts. Anything not covered keeps today's behavior.
static func tiles_untrusted_without_consent(tiles: Array[Dictionary], cwd: String) -> bool:
	return not plans_covered(
		tiles, TrustedStore.approved_plan_keys(GptyTerminal.get_app_version()), cwd)

## True when every untrusted tile's spawn plan in `cwd` is in `approved` — an
## Array of plan keys or a key->true dictionary (the two shapes the store
## answers in). A trusted tile needs no record; a tile whose untrusted spawn
## yields no key can never be covered, so it keeps asking.
static func plans_covered(tiles, approved, cwd: String) -> bool:
	for td in tiles:
		if not (td is Dictionary) or not tile_spawns_untrusted(td):
			continue
		var key := PaneTypes.tile_plan_key(td, cwd)
		if key == "" or not _plan_approved(approved, key):
			return false
	return true

static func _plan_approved(approved, key: String) -> bool:
	if approved is Dictionary or approved is Array:
		return approved.has(key)
	return false

## Consent check for profile activation (and the IPC profileLoad gate).
##
## Trust comes from `_origin` — the stamp `ProfileManager.get_all_profiles`
## puts on an entry — and never from fields inside the profile: a user file
## cannot claim `plugin_id` (the loader strips it), and an unstamped dict is
## user content. Each origin binds the approval to the content it covers:
##
## - plugin: the plugin id + revision the install review approved, AND every
##   untrusted tile's plan that review listed. A different revision re-prompts,
##   and so does different content under the same revision. The record stays
##   keyed on program + argv, without a directory: the review runs before any
##   workspace is chosen, and a plugin is arbitrary code either way.
## - user: every untrusted tile's plan covered by an approval recorded for a
##   pre-seed builtin at this directory — a workspace saved from one restores
##   the same way. Nothing is ever recorded for a user profile, so it asks
##   again.
func profile_consented(profile: Dictionary) -> bool:
	var tiles = profile.get("tiles", [])
	var cwd := spawn_cwd(session.active_workspace())
	match str(profile.get("_origin", ProfileManager.ORIGIN_USER)):
		ProfileManager.ORIGIN_PLUGIN:
			var plugin_id := str(profile.get("plugin_id", ""))
			var revision := str(profile.get("revision", ""))
			return (
				TrustedStore.is_plugin_approved(plugin_id, revision)
				and plans_covered(tiles, TrustedStore.plugin_plans(plugin_id, revision), "")
			)
	return plans_covered(
		tiles, TrustedStore.approved_plan_keys(GptyTerminal.get_app_version()), cwd)

## The trust dialog's consent is remembered only for a plugin pinned at an
## approved revision. A plugin profile whose tiles changed under that revision
## adds the plans the dialog just showed to the record (program + argv only:
## the install review approved those before any workspace directory existed) —
## the revision itself is only ever approved by the install review, which
## shows the whole manifest. User-authored profiles never record consent, so
## approving one does not make the next activation silent.
static func remember_profile_consent(profile: Dictionary, tiles: Array) -> void:
	match str(profile.get("_origin", ProfileManager.ORIGIN_USER)):
		ProfileManager.ORIGIN_PLUGIN:
			var plugin_id := str(profile.get("plugin_id", ""))
			var revision := str(profile.get("revision", ""))
			if not TrustedStore.is_plugin_approved(plugin_id, revision):
				return
			TrustedStore.approve_plugin(
				plugin_id, revision,
				TrustedStore.plugin_plans(plugin_id, revision)
					+ untrusted_plan_keys(tiles, ""))

## The plan keys the trust dialog just showed for `tiles` in `cwd`: only the
## tiles that needed the prompt, so a mostly-default layout cannot fill the
## store's plan cap with keys no gate consults.
static func untrusted_plan_keys(tiles, cwd: String) -> Array:
	var keys: Array = []
	for td in tiles:
		if not (td is Dictionary) or not tile_spawns_untrusted(td):
			continue
		var key := PaneTypes.tile_plan_key(td, cwd)
		if key != "" and not keys.has(key):
			keys.append(key)
	return keys

## What the untrusted tiles in `tiles` would run, for the trust dialog. `cwd`
## is the directory the spawn will start in; it is named first because it is
## part of the plan the user is approving. Capped in PaneTypes — the content
## is file data, not something we render raw.
static func untrusted_details(tiles: Array[Dictionary], cwd := "") -> String:
	var lines: Array[String] = []
	if cwd != "":
		lines.append("directory: " + PaneTypes._trust_text(cwd))
	for td in tiles:
		var plan := PaneTypes.untrusted_plan(
			td, SettingsManager.cfg_shell_command)
		if plan.is_empty():
			continue
		var settings = td.get("settings", {})
		var kind := "terminal" if not (settings is Dictionary) else str(settings.get("type", "terminal"))
		lines.append("%s pane:" % kind)
		for line in plan:
			lines.append("  " + line)
		if lines.size() >= PaneTypes.TRUST_MAX_DETAIL_LINES:
			lines.resize(PaneTypes.TRUST_MAX_DETAIL_LINES)
			lines.append("  … more panes not shown")
			break
	return "\n".join(lines)

## Indices of restored workspace entries whose layout needs the Workspace Trust
## dialog. The consent memory applies first: a tile whose exact spawn plan an
## approval covers does not count.
func untrusted_workspace_indices(entries: Array[Dictionary]) -> Array:
	var untrusted: Array = []
	for i in entries.size():
		if tiles_untrusted_without_consent(
			_tiles_from(entries[i].get("layout", [])), spawn_cwd(entries[i])):
			untrusted.append(i)
	return untrusted

## Gate a multi-workspace restore. Cancel keeps each trusted workspace's layout
## and empties only the untrusted ones before handing the set back.
func show_multi_trust_dialog(
	entries: Array[Dictionary],
	active: int,
	untrusted: Array,
	on_resolved: Callable,
) -> void:
	var host := _host()
	if host == null or not is_instance_valid(host):
		return
	var dialog := AppDialog.confirm(host, "Workspace Trust")
	# Grouped per workspace: the directory is workspace-scoped, so flattening
	# the tiles would show one workspace's panes under another's directory (or
	# no directory at all, which is exactly what this dialog has to name).
	var lines: Array[String] = []
	for i in untrusted:
		var header := "Workspace '%s'" % str(entries[i].get("name", "Workspace"))
		lines.append(header + ":")
		var details := untrusted_details(
			_tiles_from(entries[i].get("layout", [])), spawn_cwd(entries[i]))
		for line in details.split("\n"):
			if line == "":
				continue
			if lines.size() >= PaneTypes.TRUST_MAX_DETAIL_LINES:
				lines.append("  … more panes not shown")
				break
			lines.append("  " + line)
		if lines.size() >= PaneTypes.TRUST_MAX_DETAIL_LINES:
			break
	var details := "\n".join(lines)
	AppDialog.set_body(dialog, "This saved workspace set contains %d workspace(s) whose panes start a different program or pass extra arguments than your current default shell (%s).\n\n%s\n\nRestore them anyway?" % [untrusted.size(), SettingsManager.cfg_shell_command, details])
	dialog.ok_button_text = "Restore"
	dialog.cancel_button_text = "Cancel"
	dialog.confirmed.connect(func():
		on_resolved.call(entries, active)
		dialog.queue_free()
	)
	dialog.canceled.connect(func():
		for i in untrusted:
			var empty: Array[Dictionary] = []
			entries[i]["layout"] = empty
		on_resolved.call(entries, active)
		dialog.queue_free()
	)
	AppDialog.popup(dialog)

## `open_in_new` is carried through the consent step: the user approves the
## profile's programs once, and the approval must not silently redirect the
## click into the current workspace (or the other way round).
func show_profile_trust_dialog(
	profile: Dictionary,
	tiles: Array,
	open_in_new: bool,
	on_approved: Callable,
) -> void:
	var host := _host()
	if host == null or not is_instance_valid(host):
		return
	var dialog := AppDialog.confirm(host, "Workspace Trust")
	var details_tiles: Array[Dictionary] = []
	for td in tiles:
		if td is Dictionary:
			details_tiles.append(td)
	var details := untrusted_details(details_tiles, spawn_cwd(session.active_workspace()))
	AppDialog.set_body(dialog, "This profile contains panes that start a different program or pass extra arguments than your current default shell (%s).\n\n%s\n\nDo you want to activate it anyway?" % [SettingsManager.cfg_shell_command, details])
	dialog.ok_button_text = "Activate"
	dialog.cancel_button_text = "Cancel"
	dialog.confirmed.connect(func():
		remember_profile_consent(profile, details_tiles)
		on_approved.call(profile, open_in_new)
		dialog.queue_free()
	)
	dialog.canceled.connect(dialog.queue_free)
	AppDialog.popup(dialog)

## The picker's trust half: the workspace's own tiles keep running, but the
## layout saved from them will start in `clean_cwd` on the next restore. The
## dialog names both so the new directory is the decision, not a side note.
func ask_workspace_cwd_change(
	ws_name: String,
	clean_cwd: String,
	tiles: Array[Dictionary],
	on_confirmed: Callable,
) -> void:
	var host := _host()
	if host == null or not is_instance_valid(host):
		return
	var dialog := AppDialog.confirm(host, "Workspace Trust")
	AppDialog.set_body(dialog, "Workspace '%s' would start these panes in a new directory the next time it is restored.\n\n%s\n\nChange the directory anyway?" % [ws_name, untrusted_details(tiles, clean_cwd)])
	dialog.ok_button_text = "Change Directory"
	dialog.cancel_button_text = "Cancel"
	dialog.confirmed.connect(func():
		on_confirmed.call()
		dialog.queue_free()
	)
	dialog.canceled.connect(dialog.queue_free)
	AppDialog.popup(dialog)

## The summary's profile names that already exist as user profiles. Only
## those get the replacement consent line; a plugin-owned name is not a
## replacement target (the user profile would take the bare name and the
## plugin would re-derive with a suffix).
static func profile_names_colliding(params: Dictionary) -> Array[String]:
	var names: Array[String] = []
	var profiles = params.get("profiles", [])
	if not (profiles is Array):
		return names
	for entry in profiles:
		if not (entry is Dictionary):
			continue
		var name := str(entry.get("name", ""))
		if name == "" or names.has(name):
			continue
		if ProfileManager.find_user_profile(name) >= 0:
			names.append(name)
	return names

## Ask the user to review a plugin install. The IPC response is deferred:
## the answer lands when the dialog closes, and the Rust-side fallback
## deadline for this method is minutes, not seconds.
##
## A review must not outlive the request that asked for it: `timeout_ms` is
## that request's *remaining* fallback deadline (Rust hands it over with the
## request), and when it passes the dialog closes itself and says so. Without
## that, a click on a dialog whose request had already died would answer a
## channel nobody is listening on (`respond_ipc` no-ops) while the user
## believed the install happened.
func show_plugin_review(
	id: int,
	params: Dictionary,
	timeout_ms: int,
	send_answer: Callable,
) -> void:
	if timeout_ms <= 0:
		# The request expired before this frame drained it, so there is no
		# channel left to answer: do not open a dialog for it.
		return
	if pending_plugin_reviews.size() >= PLUGIN_REVIEW_MAX_PENDING:
		send_answer.call(id, false, JSON.stringify(WorkspaceIpcHandlers.refused("Too many pending plugin reviews")["error"]))
		return
	var host := _host()
	if host == null or not is_instance_valid(host):
		return
	var replaces := profile_names_colliding(params)
	var dialog := AppDialog.confirm(host, "Plugin Install Review")
	dialog.name = "PluginReviewDialog"
	AppDialog.set_body(dialog, PluginReviewText.build(params, replaces), AppDialog.REVIEW_BODY_SIZE)
	dialog.ok_button_text = "Install"
	dialog.cancel_button_text = "Decline"
	var expiry := Timer.new()
	expiry.name = "ReviewExpiry"
	expiry.one_shot = true
	# At least a frame, so a request drained with a sliver left still shows.
	expiry.wait_time = maxf(0.001, timeout_ms / 1000.0)
	expiry.timeout.connect(func(): _expire_plugin_review(id))
	host.add_child(expiry)
	expiry.start()
	pending_plugin_reviews[id] = {"dialog": dialog, "timer": expiry}

	dialog.confirmed.connect(func():
		# Consent made once counts: the accepted plugin is recorded at its
		# pinned revision with the spawn plans the review listed, so installed
		# content does not re-prompt forever (and a *new* revision re-prompts —
		# the record keys on the pin, while profiles whose tiles change under
		# it re-prompt because their plans are no longer covered).
		TrustedStore.approve_plugin(
			str(params.get("id", "")), str(params.get("revision", "")),
			PluginReviewText.plans(params))
		if not replaces.is_empty():
			pending_profile_replacements[str(params.get("id", ""))] = replaces.duplicate()
		_finish_plugin_review(id)
		send_answer.call(id, true, JSON.stringify({"accepted": true}))
		# The CLI only moves the clone into place after it reads this answer,
		# so the installed profiles and concepts are not on disk yet — pick
		# them up once they are (same wait the deferred concept push uses).
		refresh_plugin_content_deferred()
	)
	dialog.canceled.connect(func():
		_finish_plugin_review(id)
		send_answer.call(id, true, JSON.stringify({"accepted": false}))
	)
	AppDialog.popup(dialog)

## Drop a pending review's dialog and expiry timer (idempotent — the answer
## path and the expiry path both land here).
func _finish_plugin_review(id: int) -> void:
	var entry = pending_plugin_reviews.get(id)
	pending_plugin_reviews.erase(id)
	if not (entry is Dictionary):
		return
	var dialog = entry.get("dialog")
	if dialog != null and is_instance_valid(dialog):
		dialog.queue_free()
	var timer = entry.get("timer")
	if timer != null and is_instance_valid(timer):
		timer.queue_free()

## The request's fallback deadline passed. Nothing is answered — by the time
## this fires the request is gone, which is what the timer's deadline means.
func _expire_plugin_review(id: int) -> void:
	if not pending_plugin_reviews.has(id):
		return
	_finish_plugin_review(id)
	ToastManager.warn(
		"Plugin install review expired — the requesting command already timed out. Nothing was installed.",
		8.0)

## Re-read the installed plugins' content — profiles and concepts — once the
## CLI has had time to move the accepted clone into place and write its store
## record. Called from the install review's accept path; refreshing
## immediately would read the store before the install exists.
func refresh_plugin_content_deferred() -> void:
	if not _settle.is_valid():
		return
	await _settle.call()
	# The workspace may have been torn down (tests, quick quit) while waiting;
	# resuming on a freed instance would raise a script error.
	var host := _host()
	if host == null or not is_instance_valid(host) or not host.is_inside_tree():
		return
	ProfileManager.refresh_plugin_profiles()
	ConceptManager.refresh_plugin_concepts()
	apply_pending_profile_replacements()

## A plugin install was accepted with one or more same-name user profiles.
## Delete them only after the plugin's store record is visible and only for
## names the installed plugin actually ships; a failed install (or a store
## that has not caught up) therefore leaves every user profile intact.
func apply_pending_profile_replacements() -> void:
	if pending_profile_replacements.is_empty():
		return
	var pending := pending_profile_replacements.duplicate()
	pending_profile_replacements.clear()
	for plugin_id in pending:
		var names = pending[plugin_id]
		if not (names is Array):
			continue
		var shipped := ProfileManager.raw_plugin_profile_names(str(plugin_id))
		if shipped.is_empty():
			continue
		var kept: Array[String] = []
		for name in names:
			if not (name is String):
				continue
			if shipped.has(name) and ProfileManager.find_user_profile(name) >= 0:
				kept.append(name)
		if kept.is_empty():
			continue
		var removed := ProfileManager.delete_profiles_named(kept)
		if removed.is_empty():
			continue
		for ws in session.workspaces:
			if removed.has(str(ws.get("profile", ""))):
				ws["profile"] = ""
		if removed.has(session.active_profile):
			session.active_profile = ""
		ToastManager.info("Replaced profile(s) with the plugin's version: %s" % ", ".join(removed))
		if _refresh_profile_buttons.is_valid():
			_refresh_profile_buttons.call()

static func _tiles_from(raw: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for td in raw:
		if td is Dictionary:
			out.append(td)
	return out
