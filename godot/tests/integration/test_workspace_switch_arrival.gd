extends GutTest
# GUI-205: a workspace switch arrives alpha-only on the incoming grid instead
# of cutting. The outgoing grid stays hidden and disabled, Motion Off keeps the
# switch immediate, and a second switch mid-arrival settles the old tween.

const WorkspaceScript = preload("res://scenes/terminal/workspace.gd")

var _ws: Control

func before_each():
	MockAutoloads.setup()
	MockAutoloads.set_store(WorkspaceStore.FILE, {
		"active": 0,
		"workspaces": [
			{"name": "Workspace 1", "layout": []},
			{"name": "Workspace 2", "layout": []},
		],
	})
	SettingsManager.cfg_shell_command = SettingsManager.default_shell_command()
	SettingsManager.cfg_default_rows = 24
	SettingsManager.cfg_default_cols = 80
	SettingsManager.cfg_motion = UiMotion.SUBTLE

func after_each():
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	if _ws:
		if _ws.get_parent():
			_ws.get_parent().remove_child(_ws)
		_ws.free()
		_ws = null
	MockAutoloads.teardown()

func _make_workspace() -> Control:
	var ws = WorkspaceScript.new()
	_ws = ws
	add_child(ws)
	ws.size = Vector2(1200, 800)
	await get_tree().process_frame
	await get_tree().process_frame
	return ws

func test_a_workspace_switch_arrives_alpha_only_on_the_new_grid():
	var ws = await _make_workspace()
	assert_eq(ws._workspaces.size(), 2, "precondition: two workspaces restored")
	var grid_a: Control = ws._workspaces[0].grid
	var grid_b: Control = ws._workspaces[1].grid
	assert_true(grid_a.visible, "precondition: the first workspace is active")
	assert_false(grid_b.visible)

	ws._tab_coordinator.switch_workspace(1)

	assert_eq(ws._active, 1)
	assert_false(grid_a.visible, "only the active grid is visible")
	assert_true(grid_b.visible, "the incoming grid is visible")
	assert_eq(grid_a.process_mode, Node.PROCESS_MODE_DISABLED)
	assert_eq(grid_b.process_mode, Node.PROCESS_MODE_INHERIT)
	assert_true(grid_b.has_meta(UiMotion.ARRIVAL_META),
		"the incoming grid carries the arrival")
	if grid_b.has_meta(UiMotion.ARRIVAL_META):
		var record: Dictionary = grid_b.get_meta(UiMotion.ARRIVAL_META)
		assert_almost_eq(float(record.get("duration", 0.0)), 0.09, 0.0001,
			"the switch fades for 90 ms")
		assert_almost_eq(float(record.get("rise", 0.0)), 0.0, 0.0001,
			"the arrival is alpha-only")
	assert_almost_eq(grid_b.modulate.a, 0.0, 0.01, "the new grid starts transparent")
	await get_tree().create_timer(0.15).timeout
	assert_almost_eq(grid_b.modulate.a, 1.0, 0.01, "and settles at full alpha")

func test_motion_off_switches_without_an_arrival():
	SettingsManager.cfg_motion = UiMotion.OFF
	var ws = await _make_workspace()
	var grid_b: Control = ws._workspaces[1].grid

	ws._tab_coordinator.switch_workspace(1)

	assert_true(grid_b.visible, "the switch still happens")
	assert_almost_eq(grid_b.modulate.a, 1.0, 0.001,
		"Motion Off leaves the incoming grid at full alpha immediately")
	assert_false(grid_b.has_meta(UiMotion.ARRIVAL_META),
		"Motion Off records no arrival")

func test_a_switch_during_an_arrival_kills_the_outgoing_tween():
	var ws = await _make_workspace()
	var grid_a: Control = ws._workspaces[0].grid
	var grid_b: Control = ws._workspaces[1].grid

	ws._tab_coordinator.switch_workspace(1)
	assert_true(grid_b.has_meta(UiMotion.ARRIVAL_META))
	var first: Dictionary = grid_b.get_meta(UiMotion.ARRIVAL_META)
	var outgoing = first.get("tween")
	assert_true(outgoing is Tween, "the first switch started a tween")
	if not (outgoing is Tween):
		return
	assert_true((outgoing as Tween).is_valid(), "the tween is live before the second switch")

	ws._tab_coordinator.switch_workspace(0)

	assert_false((outgoing as Tween).is_valid(),
		"a second switch kills the arriving grid's tween")
	var settled: Dictionary = grid_b.get_meta(UiMotion.ARRIVAL_META)
	assert_null(settled.get("tween"), "the outgoing record has no live tween")
	assert_almost_eq(grid_b.modulate.a, 1.0, 0.001,
		"the outgoing grid settles at full alpha")
	assert_false(grid_b.visible, "and is hidden")
	assert_true(grid_a.visible)
	assert_true(grid_a.has_meta(UiMotion.ARRIVAL_META),
		"the incoming grid gets its own arrival")

func test_the_first_view_does_not_arrive():
	MockAutoloads.set_store(WorkspaceStore.FILE, {"active": 0, "workspaces": []})
	var ws = await _make_workspace()
	assert_eq(ws._workspaces.size(), 0, "precondition: a zero-workspace state")
	assert_eq(ws._active, -1)

	ws._tab_coordinator.add_workspace()

	assert_eq(ws._active, 0)
	var grid: Control = ws._workspaces[0].grid
	assert_true(grid.visible)
	assert_false(grid.has_meta(UiMotion.ARRIVAL_META),
		"there is no previous grid to switch from, so no arrival")
	assert_almost_eq(grid.modulate.a, 1.0, 0.001)
