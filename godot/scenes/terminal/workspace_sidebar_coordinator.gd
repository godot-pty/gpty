class_name WorkspaceSidebarCoordinator
extends RefCounted
# Sidebar authority for GUI-157: sidebar build, signals, pane/workspace/profile
# lists, mode/flyout/effects and sidebar settings/colors. Constructed before
# `_ready()` with the live Session, a weak host for scene-tree parenting and
# injected root-bound action callbacks; no autoload or tree work in `_init`.

## How long the sidebar shell fades on a mode change. The column's width and
## the grid's reflow are written in the same frame (no width tween, no text
## moving); only the shell's alpha ramps.
const SIDEBAR_SHELL_MS := 80.0

var session: WorkspaceSession
var _host_ref: WeakRef
var _callbacks: Dictionary = {}
var _sidebar: Sidebar
var _sidebar_bg: ColorRect
## The ambient effect under the sidebar's rows: a child of the background rect
## before the Sidebar, so the effect is above the ground and below every row.
var _sidebar_effects: EffectSurface = null
## The icons mode's section flyout and which section it currently holds. The
## flyout is created lazily and lives above the grid/sidebar.
var _sidebar_flyout: SidebarFlyout = null
var _flyout_section := ""

func _init(
		session_ref: WorkspaceSession,
		host: Node,
		callbacks: Dictionary = {},
) -> void:
	session = session_ref
	_host_ref = weakref(host) if host != null else null
	_callbacks = callbacks

## Build the background, effect host and sidebar in their exact tree order.
## The stored mode decides the column, rail or handle; the background rect
## follows before the first layout pass. The initial sync runs before the
## sidebar exists, then again after the stored mode is applied (no fade: mode
## signals are wired later in `wire_signals`).
func build() -> void:
	var host = _host_ref.get_ref() if _host_ref != null else null
	if host == null or not is_instance_valid(host) or not (host is Node):
		return
	_sidebar_bg = ColorRect.new()
	_sidebar_bg.name = "SidebarBg"
	_sidebar_bg.color = SettingsManager.cfg_sidebar_bg
	_sidebar_bg.anchor_top = 0.0; _sidebar_bg.anchor_bottom = 1.0
	_sidebar_bg.offset_right = Sidebar.WIDTH
	host.add_child(_sidebar_bg)
	_sidebar_effects = EffectSurface.new()
	_sidebar_effects.name = "SidebarEffects"
	_sidebar_bg.add_child(_sidebar_effects)
	_sidebar_effects.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	sync_effect()
	_sidebar = Sidebar.new()
	_sidebar.name = "Sidebar"
	_sidebar_bg.add_child(_sidebar)
	_sidebar.offset_right = Sidebar.WIDTH
	_sidebar.build(_sidebar_bg)
	_sidebar.set_mode(SettingsManager.cfg_sidebar_mode)
	_sidebar_bg.offset_right = _sidebar.offset_right
	sync_effect()

## Wire every sidebar signal to its root callback. The mode and width handlers
## keep their exact order: shell sync/effect -> layout notice -> shell arrival,
## then mode-dependent flyout close and Settings row sync. ProfileManager is an
## autoload: its `profiles_changed` connection binds the injected root-bound
## refresh callable, never a method of this RefCounted coordinator. The first
## `set_mode` already ran in `build`, before these connections exist.
func wire_signals() -> void:
	if _sidebar == null:
		return
	_sidebar.request_new_pane.connect(_callbacks["spawn_pane"])
	_sidebar.request_close.connect(_callbacks["close_pane"])
	# A direct rail action closes the flyout before the overlay opens, so the
	# full-window catcher never sits over the card that just opened.
	_sidebar.request_settings.connect(func():
		close_flyout()
		_callbacks["toggle_settings"].call())
	_sidebar.request_reset.connect(_callbacks["reset_panes"])
	_sidebar.request_focus.connect(func(body: Control):
		# Same uniform semantics as clicking the pane itself (see activate_pane).
		close_flyout()
		_callbacks["activate_pane"].call(body))
	_sidebar.request_pane_menu.connect(_callbacks["pane_menu"])
	_sidebar.request_pane_settings.connect(func(body: Control):
		close_flyout()
		_callbacks["pane_settings"].call(body))
	_sidebar.mode_changed.connect(func(mode: int):
		_sidebar_bg.offset_right = _sidebar.offset_right
		sync_effect()
		_callbacks["layout_changed"].call()
		UiMotion.arrive(_sidebar_bg, SIDEBAR_SHELL_MS)
		if mode != SettingsManager.SIDEBAR_ICONS:
			close_flyout(false)
		_callbacks["sync_settings_row"].call())
	_sidebar.width_ramped.connect(func(width: float):
		if _sidebar_bg != null:
			_sidebar_bg.offset_right = width
		_callbacks["layout_changed"].call())
	_sidebar.request_flyout.connect(open_flyout)
	_sidebar.request_profile.connect(_callbacks["activate_profile"])
	_sidebar.request_profile_in_new_workspace.connect(_callbacks["open_profile_in_new_workspace"])
	_sidebar.request_profile_rename.connect(_callbacks["rename_profile"])
	_sidebar.request_window_mode.connect(_callbacks["window_mode_selected"])
	_sidebar.request_search.connect(func():
		close_flyout()
		_callbacks["open_active_search"].call())
	_sidebar.request_workspace_switch.connect(_callbacks["workspace_switch"])
	_sidebar.request_workspace_add.connect(_callbacks["workspace_add"])
	_sidebar.request_workspace_close.connect(_callbacks["workspace_close"])
	_sidebar.request_workspaces_close_all.connect(_callbacks["close_all_workspaces"])
	_sidebar.request_workspace_menu.connect(_callbacks["workspace_menu"])
	_sidebar.request_workspace_rename.connect(_callbacks["workspace_rename"])
	_sidebar.request_save_profile.connect(_callbacks["save_profile"])
	_sidebar.request_delete_profile.connect(_callbacks["delete_profile"])
	_sidebar.request_profile_uninstall.connect(_callbacks["uninstall_profile"])
	ProfileManager.profiles_changed.connect(_callbacks["refresh_profile_buttons"])

## Rebuild the pane list from the live active workspace's manager.
func list() -> void:
	if _sidebar == null:
		return
	var tm: TerminalManager = session.tm
	if tm == null:
		return
	var panes: Array[Control] = []
	for t in tm.tiles:
		var body = tm._find_body(t.wrapper)
		if body:
			panes.append(body)
	var active_body: Control = tm.last_body if (tm.last_body and is_instance_valid(tm.last_body)) else null
	_sidebar.update_pane_list(panes, active_body)

func cycle_mode() -> void:
	if _sidebar != null:
		_sidebar.cycle_mode()

## Open the icons-mode flyout for one section. The section node is moved out of
## the sidebar's column (the same live node, never a copy), and the card sits
## beside the rail between the titlebar and the status bar; the grid is not
## re-laid out. Host is revalidated before add_child/move_child.
func open_flyout(section_id: String) -> void:
	if _sidebar == null or section_id == "":
		return
	var host = _host_ref.get_ref() if _host_ref != null else null
	if host == null or not is_instance_valid(host) or not (host is Node):
		return
	if _flyout_section == section_id and _sidebar_flyout != null and _sidebar_flyout.visible:
		close_flyout()
		return
	close_flyout(false)
	var node := _sidebar.take_section(section_id)
	if node == null:
		return
	if _sidebar_flyout == null:
		_sidebar_flyout = SidebarFlyout.new()
		_sidebar_flyout.name = "SidebarFlyout"
		host.add_child(_sidebar_flyout)
		_sidebar_flyout.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_sidebar_flyout.close_requested.connect(close_flyout)
	host.move_child(_sidebar_flyout, -1)
	_flyout_section = section_id
	var bounds: Vector2 = _callbacks["flyout_bounds"].call()
	_sidebar_flyout.open_for(node, bounds.x, bounds.y, _sidebar.rail_button(section_id))

func close_flyout(return_focus := true) -> void:
	if _sidebar_flyout != null and _sidebar_flyout.visible:
		_sidebar_flyout.close_flyout(return_focus)
	if _flyout_section != "":
		if _sidebar != null:
			_sidebar.release_section(_flyout_section)
		_flyout_section = ""

func flyout_visible() -> bool:
	return _sidebar_flyout != null and _sidebar_flyout.visible

## The sidebar's ambient layer: the selected effect when the scope includes the
## sidebar, otherwise the host hides. A repeat call is cheap (`configure` keys
## on id:intensity; the ground is a write).
func sync_effect() -> void:
	if _sidebar_effects == null:
		return
	var wanted := UiEffects.sidebar_in_scope() and _sidebar != null
	_sidebar_effects.visible = wanted
	_sidebar_effects.configure(UiEffects.ambient_id() if wanted else "", UiEffects.level())
	_sidebar_effects.set_ground(SettingsManager.cfg_sidebar_bg)
	_sidebar_effects.set_cell_height(UiTokens.FS_SMALL * 2.0)

## Freeze the sidebar effect's clock for a capture; the phase is already reset
## by `EffectSurface.pin`.
func pin_effect() -> void:
	if _sidebar_effects != null:
		_sidebar_effects.pin(true)

## Sidebar part of the root's `_on_settings_changed`: the System tab's Sidebar
## row and its reset reach the sidebar through the normal save; `set_mode` is
## idempotent, so an unrelated save costs nothing.
func apply_settings() -> void:
	if _sidebar != null:
		_sidebar.set_mode(SettingsManager.cfg_sidebar_mode)
	sync_effect()

## Sidebar part of the root's `_apply_ui_colors`: ground color, the ink
## derived from it (GUI-233), then effect sync.
func apply_colors() -> void:
	if _sidebar_bg != null:
		_sidebar_bg.color = SettingsManager.cfg_sidebar_bg
	if _sidebar != null:
		_sidebar.apply_colors()
	sync_effect()

func update_workspace_list() -> void:
	if _sidebar != null:
		_sidebar.update_workspace_list(
			session.workspace_names(), session.active, session.workspace_dirs())

func update_profile_list(profiles: Array[Dictionary], active_name: String) -> void:
	if _sidebar != null:
		_sidebar.update_profile_list(profiles, active_name)

func begin_workspace_rename(idx: int) -> void:
	if _sidebar != null:
		_sidebar.begin_workspace_rename.call_deferred(idx)
