class_name WorkspaceProfileCoordinator
extends RefCounted
# Profile authority for GUI-157: save/activate/rename/delete/uninstall
# profiles, trust-gated activation and profile accent updates. Constructed
# before `_ready()` with explicit collaborators, a weak host for dialogs and
# root UI callbacks; no autoload or tree work in the constructor.

var session: WorkspaceSession
var tab_coordinator: WorkspaceTabCoordinator
var pane_lifecycle: WorkspacePaneLifecycle
var trust: WorkspaceTrustGate
var close_guard: WorkspaceCloseGuard
var _host_ref: WeakRef
var _close_flyout: Callable
var _update_profile_list: Callable
func _init(
		session_ref: WorkspaceSession,
		tab_ref: WorkspaceTabCoordinator,
		pane_lifecycle_ref: WorkspacePaneLifecycle,
		trust_ref: WorkspaceTrustGate,
		close_guard_ref: WorkspaceCloseGuard,
		host: Node,
		callbacks: Dictionary = {},
) -> void:
	session = session_ref
	tab_coordinator = tab_ref
	pane_lifecycle = pane_lifecycle_ref
	trust = trust_ref
	close_guard = close_guard_ref
	_host_ref = weakref(host) if host != null else null
	_close_flyout = callbacks.get("close_flyout", Callable())
	_update_profile_list = callbacks.get("update_profile_list", Callable())

## The one same-name confirmation used by Save Profile and the sidebar's
## rename. Callers hide their own dialog first when one is open; this helper
## only owns the question and its callbacks.
func _confirm_replace_profile(profile_name: String, on_replace: Callable, on_cancel := Callable()):
	var raw = _host_ref.get_ref() if _host_ref != null else null
	if raw == null or not is_instance_valid(raw) or not (raw is Node):
		return
	var host: Node = raw
	var dialog := AppDialog.confirm(host, "Replace Profile")
	AppDialog.set_text(dialog,
		"A profile named '%s' already exists. Replace it?" % A11y.one_line(profile_name))
	dialog.ok_button_text = "Replace"
	dialog.cancel_button_text = "Cancel"
	dialog.confirmed.connect(func():
		on_replace.call()
		dialog.queue_free()
	)
	dialog.canceled.connect(func():
		if on_cancel.is_valid():
			on_cancel.call()
		dialog.queue_free()
	)
	AppDialog.popup(dialog)

func save_current_as_profile():
	# Gather current tiles
	var ts = session.gather_tiles()

	if ts.is_empty():
		ToastManager.warn("No panes to save")
		return

	var raw = _host_ref.get_ref() if _host_ref != null else null
	if raw == null or not is_instance_valid(raw) or not (raw is Node):
		return
	var host: Node = raw

	# Build save dialog
	var dialog := AppDialog.confirm(host, "Save Profile")
	dialog.ok_button_text = "Save"
	dialog.cancel_button_text = "Cancel"

	var v = VBoxContainer.new()
	v.add_theme_constant_override("separation", UiTokens.SPACE_MD)
	AppDialog.content(dialog).add_child(v)

	var name_label = Label.new(); name_label.text = "Profile name:"
	v.add_child(name_label)
	var name_inp := UiWidgets.text_field("", "My Profile")
	name_inp.name = "ProfileName"
	name_inp.custom_minimum_size.x = 320
	v.add_child(name_inp)

	var panes_label = Label.new(); panes_label.text = "Launch commands (empty keeps each pane's program):"
	v.add_child(panes_label)
	# The form's widths are the dialog's widths: a ScrollContainer reports only
	# its own minimum, so the rows below it were laid out at the LineEdit's
	# 69 px minimum and `/bin/bash` clipped to `/bin/ba` (measured 2026-11-03 on
	# a 316 px dialog). Each row now carries a real minimum instead.
	var sc := UiWidgets.scroll_area(true)
	sc.custom_minimum_size = Vector2(340, 200)
	v.add_child(sc)
	var panes_v = VBoxContainer.new()
	sc.add_child(panes_v)

	# Only a terminal tile has a spawn plan a user can name. The field is the
	# execution line (`launch`), never a second spelling of the program: typing
	# `lazygit` here runs `lazygit` through the shell, exactly as the pane does.
	var launch_rows: Array[Dictionary] = []
	for i in ts.size():
		var s: Dictionary = ts[i].get("settings", {})
		if not (s is Dictionary) or str(s.get("type", "terminal")) != "terminal":
			continue
		var row = HBoxContainer.new()
		var named := str(s.get("pane_name", "")).strip_edges()
		var lbl = Label.new()
		lbl.text = "%s:" % (named if named != "" else "Pane %d" % (i + 1))
		lbl.custom_minimum_size = Vector2(90, 0)
		row.add_child(lbl)
		var le := UiWidgets.text_field(str(s.get("launch", "")),
			"Inherited — runs %s" % PaneTypes.tile_program(
				{"settings": s}, SettingsManager.cfg_shell_command))
		le.name = "LaunchRow%d" % i
		le.custom_minimum_size = Vector2(220, 0)
		le.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		launch_rows.append({"tile": i, "field": le})
		row.add_child(le)
		panes_v.add_child(row)
	if launch_rows.is_empty():
		var none = Label.new()
		none.text = "No terminal panes — this profile is geometry only."
		none.theme_type_variation = UiTheme.MUTED_LABEL
		panes_v.add_child(none)

	# OK only when name is non-empty
	name_inp.text_changed.connect(func(t: String):
		dialog.get_ok_button().disabled = (t.strip_edges() == "")
	)
	dialog.confirmed.connect(func():
		var profile_name = name_inp.text.strip_edges()
		if profile_name == "": return
		for entry in launch_rows:
			PaneTypes.apply_launch_field(
				ts[int(entry["tile"])], (entry["field"] as LineEdit).text)
		var existing := ProfileManager.find_user_profile(profile_name)
		if existing >= 0:
			dialog.hide()
			_confirm_replace_profile(profile_name, func():
				var current := ProfileManager.find_user_profile(profile_name)
				if current >= 0:
					ProfileManager.update_profile(current, profile_name, ts)
					ToastManager.info("Profile '%s' replaced" % profile_name)
				else:
					var stored := ProfileManager.add_profile(profile_name, ts)
					ToastManager.info("Profile '%s' saved" % stored)
				dialog.queue_free()
			, func():
				if is_instance_valid(dialog):
					AppDialog.popup(dialog)
					name_inp.grab_focus()
			)
			return
		var stored := ProfileManager.add_profile(profile_name, ts)
		ToastManager.info("Profile '%s' saved" % stored)
		dialog.queue_free()
	)
	dialog.canceled.connect(dialog.queue_free)

	AppDialog.popup(dialog)
	# Disable OK initially (empty name)
	name_inp.text_changed.emit("")

func activate_profile(p_name: String):
	if _close_flyout.is_valid():
		_close_flyout.call()
	var profile := ProfileManager.find_profile(p_name)
	if profile.is_empty():
		return

	# Workspace trust: a profile can change the program, its arguments, and its
	# environment. All three go through the same gate as the workspace restore
	# — with the consent memory applied: content the user already approved
	# (a builtin at this app version, or a profile whose every untrusted
	# spawn plan an approval covers) activates without re-asking.
	var profile_tiles := _profile_tiles(profile)

	if WorkspaceTrustGate.tiles_untrusted(profile_tiles):
		if trust.profile_consented(profile):
			_do_profile_activate(profile)
			return
		trust.show_profile_trust_dialog(
			profile, profile_tiles, false,
			func(p: Dictionary, in_new: bool): do_activate(p, true, in_new))
		return

	_do_profile_activate(profile)

## The profile section's second gesture: open `p_name` in a workspace of its
## own and leave the active workspace untouched. Because nothing live is
## replaced, the "replace your layout?" confirmation is skipped — but the
## Workspace Trust gate is not: the profile still chooses programs to spawn.
## Refused at the workspace cap before consent, so the user is not asked to
## approve a profile that then cannot open.
func open_profile_in_new_workspace(p_name: String):
	if _close_flyout.is_valid():
		_close_flyout.call()
	var profile := ProfileManager.find_profile(p_name)
	if profile.is_empty():
		return
	if session.workspaces.size() >= WorkspaceSession.MAX_WORKSPACES:
		ToastManager.warn("Maximum %d workspaces" % WorkspaceSession.MAX_WORKSPACES)
		return
	var profile_tiles := _profile_tiles(profile)
	if WorkspaceTrustGate.tiles_untrusted(profile_tiles):
		if trust.profile_consented(profile):
			do_activate(profile, true, true)
			return
		trust.show_profile_trust_dialog(
			profile, profile_tiles, true,
			func(p: Dictionary, in_new: bool): do_activate(p, true, in_new))
		return
	do_activate(profile, true, true)

## A profile's tiles as a typed array. `tiles` is untyped JSON at every entry
## point (the user file, a plugin record, the sidebar dictionary), so the
## conversion lives in one place instead of in each activation path.
func _profile_tiles(profile: Dictionary) -> Array[Dictionary]:
	var tiles: Array[Dictionary] = []
	for td in profile.get("tiles", []):
		if td is Dictionary:
			tiles.append(td)
	return tiles

func _do_profile_activate(profile: Dictionary):
	var raw = _host_ref.get_ref() if _host_ref != null else null
	if raw == null or not is_instance_valid(raw) or not (raw is Node):
		return
	var host: Node = raw
	# Confirm if workspace has existing panes
	if session.tm.tiles.size() > 0:
		var dialog := AppDialog.confirm(host, "Activate Profile")
		AppDialog.set_text(dialog, "Activating a profile will replace your current layout. Continue?")
		dialog.ok_button_text = "Activate"
		dialog.cancel_button_text = "Cancel"
		dialog.confirmed.connect(func():
			do_activate(profile)
			dialog.queue_free()
		)
		dialog.canceled.connect(dialog.queue_free)
		AppDialog.popup(dialog)
	else:
		do_activate(profile)

## Activate `profile` where the caller chose: `open_in_new` creates a
## workspace for it and switches there (so the reset and the restore run
## against that tab), otherwise it replaces the active workspace's layout.
## `ask_running` is false only for an IPC action, whose caller cannot answer a
## dialog and was already refused for unsaved work; a new workspace has no live
## panes, so that walk is skipped for the new-workspace branch.
func do_activate(profile: Dictionary, ask_running := true, open_in_new := false):
	if open_in_new:
		var fresh := tab_coordinator.create_workspace_for_profile(profile)
		if fresh.is_empty():
			return
		_activate_now(fresh, profile)
		return
	var ws := session.active_workspace()
	if ws.is_empty():
		# A profile is an explicit "give me this layout": with no workspace to
		# replace, create the default one and activate into it.
		tab_coordinator.add_workspace()
		ws = session.active_workspace()
	if ws.is_empty():
		return
	close_guard.ask_close_then(
		session.pane_bodies(ws), func(): _activate_now(ws, profile), Callable(), ask_running,
		"Activating the '%s' profile" % A11y.one_line(str(profile.get("name", ""))))

func _activate_now(ws: Dictionary, profile: Dictionary):
	pane_lifecycle.reset_now()
	var raw: Array = TerminalManager.scale_layout(
		profile.get("tiles", []),
		PaneTypes.sanitize_grid_unit(profile.get("grid_unit", 0)))
	var tiles: Array[Dictionary] = []
	for td in raw:
		if td is Dictionary:
			tiles.append(td)
	tab_coordinator.restore_into(ws, tiles)
	ws["profile"] = str(profile.get("name", ""))
	# Same refresh path as workspace switching: layout, pane list, titlebars,
	# focus, and the profile accent, which is re-derived from `ws` (never
	# carried across a switch).
	tab_coordinator.apply_active_workspace_view()
	ToastManager.info("Profile '%s' activated" % profile.get("name", ""))

## The sidebar's plugin-profile trash. The FFI removes the plugin record and
## its directories; this clears the accents of the profiles it provided,
## refreshes the sidebar and the engine's plugin concepts, and reports the
## result. Live panes stay: uninstalling removes the template, not the work.
func uninstall_profile_plugin(plugin_id: String):
	var removed: Array[String] = []
	for profile in ProfileManager.get_all_profiles():
		if profile.get("plugin", false) == true \
				and str(profile.get("plugin_id", "")) == plugin_id:
			removed.append(str(profile.get("name", "")))
	var result := ProfileManager.uninstall_plugin(plugin_id)
	if not bool(result.get("ok", false)):
		ToastManager.warn("Could not uninstall plugin '%s': %s" % [
			plugin_id, str(result.get("error", ""))])
		return
	for ws in session.workspaces:
		if removed.has(str(ws.get("profile", ""))):
			ws["profile"] = ""
	if removed.has(session.active_profile):
		session.active_profile = ""
	ProfileManager.refresh_plugin_profiles()
	ConceptManager.refresh_plugin_concepts()
	var warnings = result.get("warnings", [])
	if warnings is Array and not warnings.is_empty():
		ToastManager.warn("Uninstalled plugin '%s'; some files could not be removed: %s" % [
			plugin_id, ", ".join(warnings)])
	else:
		ToastManager.info("Uninstalled plugin '%s' (%d profile(s) removed)" % [
			plugin_id, removed.size()])

func delete_profile(idx: int):
	# The sidebar's index is a user-profile index (the `_user_index` it
	# received), so it addresses `get_profiles()` — `get_all_profiles()` puts
	# the built-in and installed-plugin profiles in front of it.
	var profiles := ProfileManager.get_profiles()
	var deleted_name := ""
	if idx >= 0 and idx < profiles.size():
		deleted_name = str(profiles[idx].get("name", ""))
	ProfileManager.delete_profile(idx)
	for ws in session.workspaces:
		if str(ws.get("profile", "")) == deleted_name:
			ws["profile"] = ""
	if deleted_name != "" and deleted_name == session.active_profile:
		session.active_profile = ""
	refresh_profile_buttons()
	ToastManager.info("Profile deleted")

func rename_profile(idx: int, new_name: String):
	# Same index space as the sidebar's rows: user profiles only.
	var profiles := ProfileManager.get_profiles()
	if idx < 0 or idx >= profiles.size():
		return
	var old_name := str(profiles[idx].get("name", ""))
	var trimmed := new_name.strip_edges()
	var target := -1
	if trimmed != "":
		target = ProfileManager.find_user_profile(trimmed)
	if target >= 0 and target != idx:
		_confirm_replace_profile(trimmed, func():
			_apply_profile_rename(idx, old_name, trimmed, true)
		, func():
			# The inline editor committed; rebuilding the row puts the
			# original name back after a cancel.
			refresh_profile_buttons()
		)
		return
	_apply_profile_rename(idx, old_name, new_name, false)

func _apply_profile_rename(idx: int, old_name: String, new_name: String, replace_existing: bool):
	# The sidebar's index can be stale after an IPC save; the old name is the
	# stable identity the user pointed at.
	var current := ProfileManager.find_user_profile(old_name)
	if current < 0:
		refresh_profile_buttons()
		return
	idx = current
	var replaced_name := new_name.strip_edges() if replace_existing else ""
	var renamed := ProfileManager.rename_profile(idx, new_name, replace_existing)
	if renamed == "":
		ToastManager.warn("Cannot rename profile")
		refresh_profile_buttons()
		return
	for ws in session.workspaces:
		if replace_existing and str(ws.get("profile", "")) == replaced_name:
			ws["profile"] = ""
		elif str(ws.get("profile", "")) == old_name:
			ws["profile"] = renamed
	if replace_existing and session.active_profile == replaced_name:
		session.active_profile = ""
	elif old_name != "" and session.active_profile == old_name:
		session.active_profile = renamed
	if replace_existing:
		ToastManager.info("Profile '%s' replaced by '%s'" % [replaced_name, renamed])
	else:
		ToastManager.info("Profile renamed to '%s'" % renamed)
	refresh_profile_buttons()

func clear_active_workspace_profile() -> void:
	var ws := session.active_workspace()
	if not ws.is_empty():
		ws["profile"] = ""
	session.active_profile = ""
	refresh_profile_buttons()

func refresh_profile_buttons():
	if _update_profile_list.is_valid():
		_update_profile_list.call(ProfileManager.get_all_profiles(), session.active_profile)

func apply_active_workspace_profile() -> void:
	var active_ws := session.active_workspace()
	session.active_profile = str(active_ws.get("profile", "")) if not active_ws.is_empty() else ""
	refresh_profile_buttons()
