class_name WorkspaceLayoutCoordinator
extends RefCounted
# Layout authority for GUI-157: the empty guide, tile pixel layout, divider
# handles and refresh queue, restored-workspace primer, pane transitions, and
# TerminalManager layout/drag signal wiring. Constructed before `_ready()`;
# receives the canonical `WorkspaceSession` and explicit frame inputs from the
# root, and never reaches back through `Workspace`.

var session: WorkspaceSession
## The scrollable "no panes" guide; one node over the active grid, synced by
## `apply_layout()` because every create and kill path reaches it. The guide
## itself is `shortcut_guide`, built once and re-read on every show.
var empty_state: ScrollContainer = null
## The guide's centre: its minimum height is set to the empty viewport so a
## guide shorter than the window is centred, while a taller one scrolls.
var empty_center: CenterContainer = null
var shortcut_guide: ShortcutGuide = null
## The pane transition runner. One instance per workspace, so a ghost or a
## tween dies with the grid it came from.
var transitions := PaneTransitions.new()
## Which restored workspace the launch primer supplies next.
var _prime_index := 0
## One deferred band refresh per frame, however many spawns queued it.
var _dividers_refresh_queued := false


func _init(session_ref: WorkspaceSession) -> void:
	session = session_ref

## Build the empty-state guide as a direct child of `parent`.
##
## The guide lists the live keycap demo (clickable, it starts the pane it
## shows) and every binding in `ShortcutCatalog`, read from the provider
## callables on every show so the shortcut text cannot drift from the binding
## it names. It starts hidden: the first `apply_layout` decides whether it is
## shown, so a restored workspace with panes must not flash the guide, and a
## first run gets the visibility transition that hands the keyboard to its one
## action.
func build_empty_state(parent: Node, spawn_pane: Callable, shortcut_rows: Callable, new_pane_entries: Callable) -> void:
	empty_state = UiWidgets.scroll_area()
	empty_state.name = "EmptyState"
	empty_state.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	empty_state.follow_focus = true
	# The first `apply_layout` decides whether it is shown: a restored
	# workspace with panes must not flash the guide, and a first run gets the
	# visibility transition that hands the keyboard to its one action.
	empty_state.visible = false
	parent.add_child(empty_state)

	var margin := MarginContainer.new()
	margin.name = "Margin"
	UiTheme.margins(margin, UiTokens.SPACE_XXL)
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	empty_state.add_child(margin)

	empty_center = CenterContainer.new()
	empty_center.name = "Center"
	empty_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	empty_center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	empty_center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	margin.add_child(empty_center)

	shortcut_guide = ShortcutGuide.new()
	shortcut_guide.name = "ShortcutGuide"
	shortcut_guide.accessibility_name = "Getting Started"
	shortcut_guide.configure(shortcut_rows, new_pane_entries)
	shortcut_guide.new_pane_requested.connect(spawn_pane)
	empty_center.add_child(shortcut_guide)

## Re-read the guide's bindings after the root registered its shortcuts.
func refresh_shortcut_guide() -> void:
	if shortcut_guide != null:
		shortcut_guide.refresh()

## Where the active workspace's tiles sit. `refresh_dividers_now` is false for a
## spawn, which queues the band refresh for the next idle
## (`queue_divider_refresh`): the bands are visual and their whole-model scan
## is O(grid x tiles), the largest remaining create step at a full grid.
##
## `frame` carries the explicit inputs: `grid`, `tm`, `sidebar_bg`, `sidebar`,
## `titlebar`, `status_bar`, and (optionally) the guide references owned here.
func apply_layout(frame: Dictionary, refresh_dividers_now := true) -> void:
	var grid: Control = frame.get("grid")
	if grid == null:
		return
	var tm: TerminalManager = frame.get("tm")
	if tm == null:
		return
	var sidebar_bg: ColorRect = frame.get("sidebar_bg")
	var sidebar: Sidebar = frame.get("sidebar")
	var titlebar: Control = frame.get("titlebar")
	var status_bar: StatusBar = frame.get("status_bar")
	var guide: ScrollContainer = frame.get("empty_state", empty_state)
	var center: CenterContainer = frame.get("empty_center", empty_center)
	var shortcuts: ShortcutGuide = frame.get("shortcut_guide", shortcut_guide)
	# A layout pass re-derives every tile rect, so a create or swap tween that
	# is still moving must snap to the rects this pass is about to write. A
	# close ghost is not in the tile list and its rect is already final.
	transitions.finish_layout_sensitive()
	var top_offset: float = WindowChrome.HEIGHT if (titlebar and titlebar.visible) else 0.0
	var bottom_offset: float = StatusBar.HEIGHT if status_bar else 0.0
	var m: float = sidebar_bg.size.x if (sidebar_bg and sidebar_bg.visible) else 0.0

	# The column starts below the bar when the bar is visible: the titlebar's
	# brand (GUI-197) is the window's brand row, so the sidebar never paints
	# over it (it used to cover the cluster whole), and the sidebar's own
	# header title yields while the bar shows it. Decorated mode is unchanged:
	# there the top offset is 0 and the sidebar keeps its title.
	if sidebar_bg:
		sidebar_bg.offset_top = top_offset
		if sidebar:
			sidebar.set_brand_shown(top_offset == 0.0)

	grid.offset_left = m; grid.offset_right = 0
	grid.offset_top = top_offset; grid.offset_bottom = -bottom_offset
	grid.anchor_left = 0.0; grid.anchor_right = 1.0
	grid.anchor_top = 0.0; grid.anchor_bottom = 1.0

	if guide:
		guide.offset_left = m; guide.offset_right = 0
		guide.offset_top = top_offset; guide.offset_bottom = -bottom_offset
		guide.anchor_left = 0.0; guide.anchor_right = 1.0
		guide.anchor_top = 0.0; guide.anchor_bottom = 1.0
		var was_visible := guide.visible
		guide.visible = tm.tiles.is_empty()
		# A guide scrolled to the atlas must come back at its title, not where
		# the previous empty workspace left it.
		if guide.visible and not was_visible:
			guide.scroll_vertical = 0
			# A first run has no terminal to inherit the keyboard, and closing
			# the last pane frees the focused one: the guide's keycap is the
			# surface's one action, so it is the empty state's first stop. Only
			# the visibility transition does this; a click elsewhere while the
			# guide stays up keeps the keyboard where the user put it.
			if shortcuts:
				shortcuts.focus_hero()
		# The centre's floor is the viewport height, so a guide shorter than the
		# window is centred; a taller one keeps its own minimum and scrolls.
		if center:
			center.custom_minimum_size.y = maxf(0.0,
				guide.size.y - UiTokens.SPACE_XXL * 2.0)
		if shortcuts:
			shortcuts.fit_width(grid.size.x)

	if status_bar:
		status_bar.anchor_left = 0.0; status_bar.anchor_right = 1.0
		status_bar.anchor_top = 1.0; status_bar.anchor_bottom = 1.0
		status_bar.offset_top = -StatusBar.HEIGHT; status_bar.offset_bottom = 0

	layout_tiles(grid, tm)
	# The divider grab bands follow the tiles: one refresh point for every
	# spawn, kill, swap, restore, workspace switch and window resize.
	if refresh_dividers_now:
		refresh_dividers()

## Give every tile of `tm` the rect its grid's own size implies. The active
## layout pass and the launch primer share it, so a restored workspace that
## has never been drawn still gets the geometry it will be drawn at.
func layout_tiles(grid: Control, tm: TerminalManager) -> void:
	# The grid unit comes from PaneTypes — the same constant the sanitizer and
	# the drag math use. A local copy once drifted and sized every restored
	# pane several times the grid.
	var cw = maxf(grid.size.x, 1.0) / PaneTypes.GRID
	var ch = maxf(grid.size.y, 1.0) / PaneTypes.GRID
	for t in tm.tiles:
		var x = t.col * cw; var y = t.row * ch
		var w = t.cspan * cw; var h = t.rspan * ch
		t.wrapper.offset_left = x; t.wrapper.offset_top = y
		t.wrapper.offset_right = x + w; t.wrapper.offset_bottom = y + h
		t.wrapper.anchor_left = 0.0; t.wrapper.anchor_right = 0.0
		t.wrapper.anchor_top = 0.0; t.wrapper.anchor_bottom = 0.0
		# The tile now holds the rect it is drawn at, so a pane that has not
		# started its child may start it at this size (a tile the grid has
		# never positioned is only the container's minimum).
		tm.mark_tile_laid_out(t)

## A restored workspace's panes are built without a rect (`WorkspaceTabCoordinator.restore_into` only
## attaches them) and `apply_layout` positions the active workspace's tiles
## alone, so a workspace that has never been visited has no layout and no
## started children - and the first visit to it paid both inside the switch
## (roadmap: "The first workspace switch after launch takes 551 ms", measured
## 551 ms against a 12.3 ms steady state). One workspace per frame after
## restore, off the launch frame: a switch into it becomes the same view change
## every later switch is, and its programs are already running.
##
## A pane whose program cannot start answers at launch the way it would on a
## visible workspace: a warning, and the tile closes.
func prime_restored_workspaces(show_titlebar: bool) -> void:
	if _prime_index >= session.workspaces.size():
		return
	var i := _prime_index
	_prime_index += 1
	if i == session.active:
		return
	var ws: Dictionary = session.workspaces[i]
	layout_tiles(ws.grid, ws.tm)
	for t in ws.tm.tiles:
		var body = ws.tm._find_body(t.wrapper)
		if body is TerminalPane and not body.child_start_resolved():
			body._start_child_if_ready(_primed_body_rect(t, show_titlebar))

## The rect `t` will give its body once the tile is drawn: the wrapper minus
## the panel's 1px borders and the title bar. A hidden workspace's container
## has not sorted the tile, so the primer asks with this rather than the body's
## own size.
func _primed_body_rect(t: Dictionary, show_titlebar: bool) -> Vector2:
	var wrapper: Control = t.wrapper
	var h := wrapper.size.y - 2.0
	if show_titlebar:
		h -= TerminalManager.TITLE_BAR_HEIGHT
	return Vector2(maxf(wrapper.size.x - 2.0, 0.0), maxf(h, 0.0))

## Re-derive the divider bands from the active workspace's tiles.
func refresh_dividers() -> void:
	_dividers_refresh_queued = false
	var grid := session.grid
	if grid == null or not is_instance_valid(grid):
		return
	var dividers := grid.get_node_or_null("DividerHandles")
	if dividers != null:
		dividers.refresh()

## Queue the band refresh a spawn would otherwise pay inside the create call.
func queue_divider_refresh() -> void:
	if _dividers_refresh_queued:
		return
	_dividers_refresh_queued = true
	refresh_dividers.call_deferred()

## A re-restore (reset, import, the trust dialog's retry) primes again.
func reset_primer() -> void:
	_prime_index = 0

## Build a workspace grid's divider grab bands: one transparent layer over the
## tiles, kept topmost by `WorkspacePaneLifecycle.attach_pane_into`, refreshed by `apply_layout`.
func attach_dividers(grid: Control, tm: TerminalManager) -> DividerHandles:
	var layer := DividerHandles.new(tm)
	grid.add_child(layer)
	layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return layer

## Wire a manager's callbacks and layout/drag signals.
##
## Host callbacks come from the root (`callbacks` keys: `on_close`, `on_swap`,
## `on_open_pane_settings`, `on_move_panes`, `on_layout`) and are bound Node
## methods, never lambdas capturing `tm`; layout signals bind a `WeakRef` to
## the manager so a manager's own signal slot cannot pin a `RefCounted`
## coordinator or the manager itself.
func wire_tm(tm: TerminalManager, callbacks: Dictionary = {}) -> void:
	if callbacks.has("on_close"):
		tm.on_close = callbacks["on_close"]
	if callbacks.has("on_swap"):
		tm.on_swap = callbacks["on_swap"]
	if callbacks.has("on_open_pane_settings"):
		tm.on_open_pane_settings = callbacks["on_open_pane_settings"]
	if callbacks.has("on_move_panes"):
		tm.on_move_panes = callbacks["on_move_panes"]
	# Every manager, not just the home pair's: the first workspace a session
	# creates is no longer workspace 0, so a manager without this connection
	# would stop relayouting after a divider drag.
	var on_layout: Callable = callbacks.get("on_layout", Callable())
	if on_layout.is_valid():
		tm.tiles_resized.connect(on_layout)
	tm.tiles_swapped.connect(_on_tiles_swapped.bind(weakref(tm)))
	# The panes must know a divider drag is in flight: that is what turns their
	# quiet-period resize debounce into a throttle, and what puts the axis's
	# pointer shape on the window while the divider moves.
	tm.divider_drag_started.connect(_on_divider_drag_started.bind(weakref(tm)))
	tm.divider_drag_finished.connect(_on_divider_drag_finished.bind(weakref(tm)))

## A position swap committed. `tiles_resized` has already laid both wrappers
## out at their new rects; the motion layer eases them there from `before`.
func _on_tiles_swapped(before: Dictionary, tm_ref: WeakRef) -> void:
	var tm: TerminalManager = tm_ref.get_ref() if tm_ref != null else null
	if tm == null:
		return
	transitions.swap(before, motion_allowed(tm))

## A divider drag started on `axis`. The panes of the dragging manager reflow at
## a throttled cadence, and the pointer takes the axis's resize shape for the
## whole drag - the handle under the pointer is left behind on the first motion,
## so `mouse_default_cursor_shape` alone cannot carry it.
func _on_divider_drag_started(axis: String, tm_ref: WeakRef) -> void:
	var tm: TerminalManager = tm_ref.get_ref() if tm_ref != null else null
	if tm == null:
		return
	_set_panes_drag_resizing(tm, true)
	Input.set_default_cursor_shape(
		Input.CURSOR_HSIZE if axis == "x" else Input.CURSOR_VSIZE)

## The drag committed (the grid is the released one): ask the panes for their
## one final reflow and give the pointer back to whatever it hovers.
func _on_divider_drag_finished(tm_ref: WeakRef) -> void:
	var tm: TerminalManager = tm_ref.get_ref() if tm_ref != null else null
	if tm != null:
		_set_panes_drag_resizing(tm, false)
	Input.set_default_cursor_shape(Input.CURSOR_ARROW)

func _set_panes_drag_resizing(tm: TerminalManager, active: bool) -> void:
	for t in tm.tiles:
		var body: Control = tm._find_body(t.wrapper)
		if body is TerminalPane:
			(body as TerminalPane).set_drag_resizing(active)

## Motion is on, the manager is the visible workspace's, no divider drag owns
## the grid, and no terminal in it is in its flood cadence (a swap resizes,
## and that pane's grid work is already being stretched).
func motion_allowed(tm: TerminalManager) -> bool:
	if not UiMotion.enabled() or tm == null or tm != session.tm:
		return false
	if tm.drag_active():
		return false
	for t in tm.tiles:
		var body = tm._find_body(t.wrapper)
		if body is TerminalPane and body.under_flood_load():
			return false
	return true

## Play the configured create transition for `w` on its split `edge`.
func create_transition(w: Control, tm: TerminalManager, edge: String) -> void:
	transitions.create(w, motion_allowed(tm), edge)

## Draw a dying pane above the sibling that is growing into its rect (or the
## fade would play underneath it) and below the divider bands, then play its
## exit. `edge` is the closed tile's split side, which a slide exit moves
## toward; `animate` is `motion_allowed` read before the tile left the list.
func close_transition(w: Control, edge: String, animate: bool) -> void:
	var grid := w.get_parent()
	if grid != null:
		var dividers := grid.get_node_or_null("DividerHandles")
		grid.move_child(w, dividers.get_index() if dividers != null else -1)
	transitions.close(w, animate, edge)

## Motion off (or a transition edit) applies without a restart: whatever is
## mid-flight snaps to its final state under the new setting.
func finish_all_transitions() -> void:
	transitions.finish_all()
