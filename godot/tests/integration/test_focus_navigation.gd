extends GutTest
# GUI-239: Alt+Arrow focus navigation ranks only panes visible in the tree.
#
# Hidden workspaces keep their panes in the `panes` group, and their layout
# survives the switch, so a hidden pane can sit geometrically between the two
# visible panes of the active workspace. Ranking it picks a pane the user
# cannot see (grab_focus is a no-op or an engine error) instead of the visible
# neighbour; the candidate filter must exclude it before ranking.

const WorkspaceScript = preload("res://scenes/terminal/workspace.gd")

var _ws: Control

func before_each():
	MockAutoloads.setup()
	MockAutoloads.set_store(WorkspaceStore.FILE, {
		"active": 1,
		"workspaces": [
			{"name": "Active", "layout": [
				{"col": 0, "row": 0, "cspan": 30, "rspan": PaneTypes.GRID,
				 "settings": {"type": "terminal"}},
				{"col": 30, "row": 0, "cspan": 30, "rspan": PaneTypes.GRID,
				 "settings": {"type": "terminal"}},
			]},
			{"name": "Hidden", "layout": [
				{"col": 0, "row": 0, "cspan": PaneTypes.GRID,
				 "rspan": PaneTypes.GRID, "settings": {"type": "terminal"}},
			]},
		],
	})
	SettingsManager.cfg_shell_command = SettingsManager.default_shell_command()
	SettingsManager.cfg_default_rows = 24
	SettingsManager.cfg_default_cols = 80
	SettingsManager.cfg_motion = UiMotion.OFF

func after_each():
	SettingsManager.cfg_motion = UiMotion.SUBTLE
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

func _bodies(ws: Control, workspace: int) -> Array:
	var tm: TerminalManager = ws._workspaces[workspace].tm
	var out := []
	for t in tm.tiles:
		out.append(tm._find_body(t.wrapper))
	return out

## The hidden workspace was active first (so its grid was laid out), then
## switched away: workspace 0 is active with its two side-by-side panes.
func _two_workspaces() -> Array:
	var ws = await _make_workspace()
	assert_eq(ws._workspaces.size(), 2, "precondition: two workspaces restored")
	ws._switch_workspace(0)
	await get_tree().process_frame
	var active := _bodies(ws, 0)
	var hidden := _bodies(ws, 1)
	assert_eq(active.size(), 2, "precondition: the active workspace has two panes")
	assert_eq(hidden.size(), 1, "precondition: the hidden workspace has one pane")
	var left: Control = active[0]
	var right: Control = active[1]
	var hidden_pane: Control = hidden[0]
	assert_true(left.is_visible_in_tree(), "left pane is visible in the active workspace")
	assert_true(right.is_visible_in_tree(), "right pane is visible in the active workspace")
	assert_false(hidden_pane.is_visible_in_tree(), "the other workspace's pane is hidden")
	# The hidden pane's laid-out centre sits between the visible pair, so it
	# ranks closer than the visible neighbour unless visibility filters it.
	var left_center := left.get_global_rect().get_center()
	var right_center := right.get_global_rect().get_center()
	var hidden_center := hidden_pane.get_global_rect().get_center()
	assert_lt(hidden_center.distance_to(right_center), left_center.distance_to(right_center),
		"precondition: the hidden pane would win the ranking before filtering")
	return [ws, left, right, hidden_pane]

func _focus(body: Control) -> void:
	body._take_focus()
	await get_tree().process_frame

func _press_alt(keycode: Key) -> void:
	var down := InputEventKey.new()
	down.keycode = keycode
	down.physical_keycode = keycode
	down.alt_pressed = true
	down.pressed = true
	Input.parse_input_event(down)
	Input.flush_buffered_events()
	await get_tree().process_frame
	var up: InputEventKey = down.duplicate()
	up.pressed = false
	Input.parse_input_event(up)
	Input.flush_buffered_events()
	await get_tree().process_frame

func test_alt_left_lands_on_the_visible_left_pane():
	var setup := await _two_workspaces()
	var ws: Control = setup[0]
	var left: Control = setup[1]
	var right: Control = setup[2]
	await _focus(right)
	assert_eq(ws.get_viewport().gui_get_focus_owner(), right,
		"precondition: the right visible pane holds focus")

	await _press_alt(KEY_LEFT)

	var owner := ws.get_viewport().gui_get_focus_owner()
	assert_not_null(owner, "Alt+Left leaves a focus owner")
	if owner == null:
		return
	assert_eq(owner, left,
		"Alt+Left lands on the visible left pane of the active workspace")
	assert_true(owner.is_visible_in_tree(),
		"the focus owner after Alt+Left is visible in the active workspace")

func test_alt_right_lands_on_the_visible_right_pane():
	var setup := await _two_workspaces()
	var ws: Control = setup[0]
	var left: Control = setup[1]
	var right: Control = setup[2]
	await _focus(left)
	assert_eq(ws.get_viewport().gui_get_focus_owner(), left,
		"precondition: the left visible pane holds focus")

	await _press_alt(KEY_RIGHT)

	var owner := ws.get_viewport().gui_get_focus_owner()
	assert_not_null(owner, "Alt+Right leaves a focus owner")
	if owner == null:
		return
	assert_eq(owner, right,
		"Alt+Right lands on the visible right pane of the active workspace")
	assert_true(owner.is_visible_in_tree(),
		"the focus owner after Alt+Right is visible in the active workspace")
