class_name WorkspaceFocusCoordinator
extends RefCounted
# Focus authority for GUI-157: pane activation and focus-owner cache, pane and
# window toolbar keyboard rings, overlay stack ownership with lazy Settings and
# Concept Graph editors, pane-settings close/open interaction and raw-input
# Escape/left-click policy. Constructed before `_ready()` with the Session, a
# weak host and root callbacks; WindowChrome is wired explicitly once the root
# builds it. No autoload or tree work in the constructor.

var session: WorkspaceSession
var chrome: WindowChrome = null
var _host_ref: WeakRef
var _callbacks: Dictionary = {}
var _settings_panel: SettingsPanel = null
var _concept_graph: ConceptGraphEditor = null
## Focus owner -> owning pane. Called every frame from root status refresh, but
## the answer only changes when the focus owner does: walking every tile for
## every ancestor was O(depth x tiles) node lookups per frame.
var _focus_owner_cache: Control = null
var _focus_body_cache: Control = null
var _focus_cache_valid := false

func _init(
		session_ref: WorkspaceSession,
		host: Node,
		callbacks: Dictionary = {},
) -> void:
	session = session_ref
	_host_ref = weakref(host) if host != null else null
	_callbacks = callbacks

func _host() -> Node:
	if _host_ref == null:
		return null
	var host = _host_ref.get_ref()
	return host if host is Node and is_instance_valid(host) else null

## Invoke a root callback. Every callback is wired explicitly before `_ready`;
## a missing one is reported loudly rather than silently dropping behavior.
func _call(key: String, args: Array = []):
	var callback: Callable = _callbacks.get(key, Callable())
	if not callback.is_valid():
		push_error("WorkspaceFocusCoordinator: missing callback '%s'" % key)
		return null
	return callback.callv(args)

## Make `body` the active pane: the workspace that owns it records it (sidebar
## accent, status bar, keyboard routing), and only a pane that can hold
## keyboard focus receives focus — a read-only pane must not keep the keys the
## user just left on a terminal, and a pane that cannot take focus (or is not
## in the tree yet) must not raise an engine error. Shared by the three ways a
## pane is activated: a click, a sidebar row, and an IPC focus request.
func activate_pane(body: Control) -> void:
	if body == null:
		return
	_call("record_active", [body])
	# An open overlay owns the keyboard: a shortcut-spawned pane, an IPC
	# `focusPane` or a click behind it may change which pane is active, but
	# focus must not move to a terminal while the overlay is still there (the
	# overlay closes with Escape and only then hands the keyboard back).
	if _keyboard_overlay() != null:
		return
	if body is TerminalPane:
		body._take_focus()
	else:
		var host := _host()
		if host != null:
			var owner := host.get_viewport().gui_get_focus_owner()
			if owner:
				owner.release_focus()

## Uniform click-to-activate: any left click inside a pane (body, titlebar
## background, or an inner widget) makes that pane the active one. The
## sidebar/status bar are not tile wrappers, so their clicks are no-ops.
## The focus rule itself lives in `activate_pane`.
func _activate_pane_under_mouse(mouse: Vector2):
	var ws := session.active_workspace()
	if ws.is_empty():
		return
	# An open overlay owns the click as well as the keyboard: the raw stage runs
	# before GUI picking, so without this a click on the panel (or anywhere over
	# a tile) would re-focus the pane underneath and typing would reach the
	# shell while the overlay is still open.
	if _keyboard_overlay() != null:
		return
	for t in ws.tm.tiles:
		var w: Control = t.wrapper
		if not w.get_global_rect().has_point(mouse):
			continue
		var body = ws.tm._find_body(w)
		if body == null:
			continue
		activate_pane(body)
		return

## Invalidate the cached focus-owner walk after a pane move.
func clear_focus_cache() -> void:
	_focus_cache_valid = false
	_focus_owner_cache = null
	_focus_body_cache = null

## Focus owner → owning pane. A focusable child (e.g. the Inspector's input
## field) owns keyboard focus without firing the pane's focus_entered — walk
## up to the pane.
func _body_of_focus_owner(owner: Control) -> Control:
	if _focus_cache_valid and owner == _focus_owner_cache \
			and (_focus_body_cache == null or is_instance_valid(_focus_body_cache)):
		return _focus_body_cache
	var tm: TerminalManager = session.tm
	if tm == null:
		return null
	var found: Control = null
	var node = owner
	while node != null and found == null:
		for t in tm.tiles:
			var b = tm._find_body(t.wrapper)
			if b == node:
				found = b
				break
		node = node.get_parent()
	_focus_cache_valid = true
	_focus_owner_cache = owner
	_focus_body_cache = found
	return found

## Escape from a pane-chrome button hands the keyboard back to the pane. Chrome
## is a toolbar of focusable buttons (`TerminalManager._wire_chrome_keyboard`);
## a focused button has no typing and no other Escape meaning, so the key is
## claimed here, at the raw stage, rather than in `_gui_input` (delivered to the
## focused control only). A terminal's own Escape never gets here: its
## `_handle_keyboard` accepts the event first.
func _escape_pane_chrome() -> bool:
	var host := _host()
	if host == null:
		return false
	var owner := host.get_viewport().gui_get_focus_owner()
	if owner == null:
		return false
	var ws := session.active_workspace()
	if ws.is_empty():
		return false
	for t in ws.tm.tiles:
		var bar: Control = t.wrapper.get_node_or_null("BodyVBox/TitleBar")
		if bar == null or not bar.is_ancestor_of(owner):
			continue
		ws.tm._return_focus_to_body(ws.tm._find_body(t.wrapper))
		return true
	return false

## Move the keyboard from the active pane into its title bar. A focused
## terminal consumes Tab for its child, so this is the only way a keyboard user
## enters pane chrome; Escape in the bar returns to the pane, and the bar's
## buttons ring among themselves (`TerminalManager._wire_chrome_keyboard`). An
## open overlay keeps the keyboard: the shortcut does nothing while one is up.
func _focus_active_pane_chrome() -> void:
	if _keyboard_overlay() != null:
		return
	var ws := session.active_workspace()
	if ws.is_empty():
		return
	var body: Control = ws.tm.last_body
	if body != null and is_instance_valid(body):
		ws.tm.focus_title_bar(body)

## Escape from the window's own title bar hands the keyboard back to the active
## pane - the same one-level-out step pane chrome takes. `_escape_pane_chrome`
## never matches it: the bar is outside every tile.
func _escape_window_chrome() -> bool:
	if chrome == null or chrome.titlebar == null:
		return false
	var host := _host()
	if host == null:
		return false
	var owner := host.get_viewport().gui_get_focus_owner()
	if owner == null or not chrome.titlebar.is_ancestor_of(owner):
		return false
	var ws := session.active_workspace()
	if ws.is_empty():
		owner.release_focus()
	else:
		ws.tm._return_focus_to_body(ws.tm.last_body)
	return true

## Enter the window's own title bar from the keyboard. The bar is not a pane's
## chrome, so it has its own entry: the same overlay guard, then WindowChrome's
## own predicate for "the bar is on screen and has a stop".
func _focus_window_chrome() -> void:
	if _keyboard_overlay() != null or chrome == null:
		return
	chrome.focus_controls()

## Move the keyboard from a wiki note's buffer into that note's toolbar — the
## note view's counterpart to `Ctrl+Shift+E`. The toolbar is one ring
## (`WikiPane._wire_note_toolbar`), but a focused `CodeEdit` keeps Tab for
## indentation, so the chord is the way in; Escape in the toolbar returns to the
## buffer, and only the buffer's own Escape leaves the note.
##
## The pane is the one that owns the focus owner: the chord is typed from inside
## the note, and `last_body` can still name the pane the user last clicked —
## measured: a wiki pane opened from the list kept `last_body` on the startup
## terminal, so a `last_body`-only rule did nothing from the very buffer the
## chord exists for. The active pane is the fallback, so the chord has a target
## when nothing in the pane holds focus. Inert when that pane is not a wiki pane
## in a note, and while an overlay owns the keyboard.
func _focus_note_toolbar() -> void:
	if _keyboard_overlay() != null:
		return
	var wiki: WikiPane = null
	var host := _host()
	var owner: Control = host.get_viewport().gui_get_focus_owner() if host != null else null
	if owner != null:
		var focused := _body_of_focus_owner(owner)
		if focused is WikiPane:
			wiki = focused as WikiPane
	if wiki == null:
		var ws := session.active_workspace()
		if ws.is_empty():
			return
		var body: Control = ws.tm.last_body
		if body is WikiPane:
			wiki = body as WikiPane
	if wiki != null and is_instance_valid(wiki):
		wiki.focus_note_toolbar()

## Enter the active pane's own action bar (a code viewer's Reload and view
## toggle, a CLI view's Restart and Stop). The pane resolution is the note
## toolbar's: the pane that owns the focus owner, else the workspace's last
## active pane, because the chord may be typed while a read-only pane is active
## without holding a focus owner inside it.
func _focus_pane_toolbar() -> void:
	if _keyboard_overlay() != null:
		return
	var body: Control = null
	var host := _host()
	var owner: Control = host.get_viewport().gui_get_focus_owner() if host != null else null
	if owner != null:
		body = _body_of_focus_owner(owner)
	if body == null:
		var ws := session.active_workspace()
		if not ws.is_empty():
			body = ws.tm.last_body
	if body is PaneBody and is_instance_valid(body):
		(body as PaneBody).focus_toolbar()

## Escape inside a pane's own action bar returns to the pane's content - the
## same one-level-out step pane chrome takes, and the branch the Wiki pane's
## note toolbar shares instead of its own copy.
func _escape_pane_toolbar() -> bool:
	var host := _host()
	if host == null:
		return false
	var owner := host.get_viewport().gui_get_focus_owner()
	if owner == null:
		return false
	var body := _body_of_focus_owner(owner)
	if body == null or not body is PaneBody:
		return false
	if not (body as PaneBody).toolbar_has_focus(owner):
		return false
	(body as PaneBody).leave_toolbar()
	return true

## The overlay that owns the keyboard while it is visible, topmost first.
## Opening Settings closes Pane Settings, the concept editor opens over
## Settings and the palette can open over either, so this order is the stacking
## order (each opener moves its overlay to the last child).
func _keyboard_overlay() -> OverlayPanel:
	var candidates: Array = [
		_call("palette_overlay"),
		_concept_graph,
		_settings_panel,
	]
	var tm: TerminalManager = session.tm
	if tm != null:
		candidates.append(tm._pane_settings_panel)
	for candidate in candidates:
		if candidate is OverlayPanel and (candidate as OverlayPanel).visible:
			return candidate
	return null

## The overlay hid while it still owned the keyboard, and Godot drops focus for
## a hidden control, so put the keyboard back: to the overlay underneath when
## there is one (the concept editor opens over Settings, and that panel must
## keep the keyboard it had), otherwise to the workspace's active pane. A
## sidebar button that happened to open the overlay is not a restore target —
## Escape means the user is done with overlays and a focused button would
## swallow every letter typed next. A close caused by a click elsewhere never
## reaches here, so a click is never overridden.
func _on_overlay_keyboard_released(overlay: OverlayPanel) -> void:
	var target: Control = overlay.return_focus
	overlay.return_focus = null
	var below := _keyboard_overlay()
	if below != null:
		# Back to the overlay underneath, never to a pane: it is still open and
		# owns the keyboard. Its remembered control is the ideal target; when
		# that control is gone, or the closed overlay opened with no focus owner
		# at all, the overlay takes a control again rather than leaving the
		# terminal behind both with the keyboard while an overlay is visible.
		if target != null and is_instance_valid(target) \
				and target.is_visible_in_tree() and below.is_ancestor_of(target):
			target.grab_focus()
		else:
			below.grab_keyboard()
		return
	var ws := session.active_workspace()
	if ws.is_empty():
		return
	var body: Control = ws.tm.last_body
	if body != null and is_instance_valid(body) and body.is_visible_in_tree():
		activate_pane(body)

## Raw-input Escape precedence: open overlay, then a visible sidebar flyout,
## then pane chrome, window chrome and pane toolbar. Returns whether the event
## was claimed (the root marks it handled).
func handle_escape() -> bool:
	var overlay := _keyboard_overlay()
	if overlay != null:
		overlay.close()
		return true
	if bool(_call("flyout_visible")):
		_call("close_flyout")
		return true
	if _escape_pane_chrome():
		return true
	if _escape_window_chrome():
		return true
	if _escape_pane_toolbar():
		return true
	return false

## The global settings panel, created lazily on first use. Extracted from
## `_toggle_settings` so a palette command can open the panel on one of its
## tabs instead of toggling it blind.
func _ensure_settings_panel() -> SettingsPanel:
	if _settings_panel == null:
		var host := _host()
		if host == null or not (host is Control):
			return null
		_settings_panel = SettingsPanel.new(host as Control)
		_settings_panel.name = "SettingsPanel"
		_settings_panel.visible = false
		_settings_panel.z_index = 100
		host.add_child(_settings_panel)
		_settings_panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_settings_panel.request_graph_editor.connect(_open_concept_graph)
		_settings_panel.keyboard_released.connect(
			_on_overlay_keyboard_released.bind(_settings_panel))
	return _settings_panel

func _toggle_settings():
	var settings := _ensure_settings_panel()
	if settings == null:
		return
	if settings.visible:
		settings.close()
		return
	_raise_settings_panel(settings)
	settings.open()

## The palette's "Save Command…": the settings panel on its Commands tab with
## the add form already open. Opening, never toggling — the user asked for that
## tab, so a second palette run must not close what it just opened.
func _open_commands_settings() -> void:
	var settings := _ensure_settings_panel()
	if settings == null:
		return
	_raise_settings_panel(settings)
	settings.open_commands(true)

## The palette's "Keyboard Shortcuts": the Shortcuts tab, where the list lives.
## The panel reads the registry when it opens, so a chord rebound since the last
## look is spelled as it is now.
func _open_shortcuts_settings() -> void:
	var settings := _ensure_settings_panel()
	if settings == null:
		return
	_raise_settings_panel(settings)
	settings.open_shortcuts()

## Put the settings panel in front and close the pane settings overlay, so the
## two overlays never stack. Input picking uses reverse tree order (z_index is
## rendering-only), so the panel has to stay topmost even when workspaces were
## added after its first open.
func _raise_settings_panel(settings: SettingsPanel) -> void:
	var tm: TerminalManager = session.tm
	var panel: Control = tm._pane_settings_panel if tm != null else null
	if panel and panel.visible:
		panel.close()
	var host := _host()
	if host != null:
		host.move_child(settings, -1)

## Open the visual concept editor over the settings panel it was launched
## from. Created lazily; `open()` reloads the canvas, so an edit made in the
## manual dialog shows up when the editor is next opened.
func _open_concept_graph():
	var host := _host()
	if host == null:
		return
	if _concept_graph == null:
		_concept_graph = ConceptGraphEditor.new()
		_concept_graph.name = "ConceptGraphEditor"
		_concept_graph.visible = false
		_concept_graph.z_index = 100
		host.add_child(_concept_graph)
		_concept_graph.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_concept_graph.keyboard_released.connect(
			_on_overlay_keyboard_released.bind(_concept_graph))
	# Input picking uses reverse tree order (z_index is rendering-only); stay
	# topmost over workspaces added after the first open.
	host.move_child(_concept_graph, -1)
	_concept_graph.open()

## The pane settings popup and the global settings panel are sibling overlays;
## opening one closes the other so they never stack.
func _open_pane_settings_for(tm: TerminalManager, body: Control) -> void:
	if _settings_panel and _settings_panel.visible:
		_settings_panel.close()
	if tm._pane_settings_panel:
		tm._pane_settings_panel.open_for(body)
