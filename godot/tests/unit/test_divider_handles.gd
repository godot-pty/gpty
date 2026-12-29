extends GutTest
# The divider grab bands are pure geometry: one band per stretch of a divider
# line that has a tile on both sides.
#
# Defends the shape the v0.8.3 resize row closed: the old per-pane strips were
# two 6 px targets with the two 1 px wrapper borders dead between them, and they
# existed even where nothing could move. A band here must span exactly the
# stretch where both sides exist (a pane that crosses the line must not have a
# handle over its own content) and be centred on the line. The one scene-tree
# test below covers the hover ramp, which is drawn (per-slot alpha), never laid
# out.

const GRID := PaneTypes.GRID

## A stand-in manager for refresh(): the tiles it reads and the limits it asks.
class MockTm:
	extends RefCounted
	signal divider_drag_moved(axis: String, line: int)
	signal divider_drag_finished()
	var tiles: Array = []
	func divider_limits(_axis: String, _line: int) -> Dictionary:
		return {"ok": true}

func _tile(col: int, row: int, cspan: int, rspan: int) -> Dictionary:
	return {"col": col, "row": row, "cspan": cspan, "rspan": rspan}

func _axes(segments: Array) -> Array:
	var out := []
	for s in segments:
		out.append("%s:%d:%d-%d" % [s["axis"], s["line"], s["from"], s["to"]])
	return out

func test_one_pane_has_no_divider():
	assert_eq(DividerHandles.segments([_tile(0, 0, GRID, GRID)], GRID), [],
		"a single pane fills the grid and has nothing to drag")

func test_two_side_by_side_panes_get_one_full_height_band():
	var segs := DividerHandles.segments([_tile(0, 0, 30, GRID), _tile(30, 0, 30, GRID)], GRID)
	assert_eq(_axes(segs), ["x:30:0-60"],
		"the divider between two full-height panes is one line, not two strips")

## The layout that ships as "Agent Workspace": a full-height pane beside two
## stacked ones. The vertical line runs the whole height; the horizontal one
## exists only where there is a pane on both sides of it.
func test_a_stacked_layout_gets_a_band_per_existing_stretch():
	var segs := DividerHandles.segments([
		_tile(0, 0, 35, GRID),
		_tile(35, 0, 25, 30),
		_tile(35, 30, 25, 30),
	], GRID)
	assert_eq(_axes(segs), ["x:35:0-60", "y:30:35-60"],
		"the horizontal divider must not run over the full-height pane")

func test_a_two_by_two_layout_gets_both_full_lines():
	var half := int(GRID * 0.5)
	var segs := DividerHandles.segments([
		_tile(0, 0, half, half), _tile(half, 0, GRID - half, half),
		_tile(0, half, half, GRID - half), _tile(half, half, GRID - half, GRID - half),
	], GRID)
	assert_eq(_axes(segs), ["x:%d:0-60" % half, "y:%d:0-60" % half],
		"both dividers run across the whole grid")

## A tile that spans across a line removes the divider where it crosses: a band
## there would grab a press and move a line that does not exist at that point.
func test_a_spanning_tile_leaves_no_band_beside_it():
	var segs := DividerHandles.segments([
		_tile(0, 0, 30, GRID),
		_tile(30, 0, 30, 30),
	], GRID)
	assert_eq(_axes(segs), ["x:30:0-30"],
		"the band covers only the rows where both sides have a tile")

func test_the_band_is_centred_on_the_line_and_as_long_as_the_segment():
	var seg: Dictionary = {"axis": "x", "line": 30, "from": 0, "to": GRID}
	var rect := DividerHandles.handle_rect(seg, Vector2(1200, 600), GRID)
	assert_almost_eq(rect.size.x, float(DividerHandles.HIT), 0.01, "one band, not two strips")
	assert_almost_eq(rect.position.x + rect.size.x * 0.5, 600.0, 0.01,
		"the band is centred on the divider line")
	assert_almost_eq(rect.position.y, 0.0, 0.01, "a full-height segment starts at the top")
	assert_almost_eq(rect.size.y, 600.0, 0.01, "a full-height segment spans the grid")

func test_a_short_segment_maps_to_its_own_stretch():
	var seg: Dictionary = {"axis": "y", "line": 30, "from": 35, "to": GRID}
	var rect := DividerHandles.handle_rect(seg, Vector2(1200, 600), GRID)
	assert_almost_eq(rect.position.x, 35.0 * 1200.0 / GRID, 0.01,
		"the band starts where the pane above it starts")
	assert_almost_eq(rect.size.y, float(DividerHandles.HIT), 0.01, "a horizontal band is HIT tall")
	assert_almost_eq(rect.position.y + rect.size.y * 0.5, 300.0, 0.01,
		"the band is centred on the line")
	assert_almost_eq(rect.size.x, (GRID - 35) * 1200.0 / GRID, 0.01,
		"the band ends with the panes it separates")

func test_the_drag_badge_formats_the_ratio_and_grid():
	var layer := DividerHandles.new(null)
	add_child_autofree(layer)
	layer.pin_divider_drag(50, 80, 24)
	assert_true(layer._drag_badge.visible, "the staged badge is shown")
	assert_eq(layer._drag_badge_label.text, "50 %  ·  80×24")
	assert_gt(layer._drag_badge.size.x, 0.0, "the badge gets a laid-out width")
	assert_gt(layer._drag_badge.size.y, 0.0, "the badge gets a laid-out height")
	layer.pin_divider_drag(25, 0, 0)
	assert_eq(layer._drag_badge_label.text, "25 %",
		"no terminal under the pointer shows the ratio only")

func test_the_drag_badge_is_hidden_when_not_dragging_and_no_tab_stop():
	var layer := DividerHandles.new(null)
	add_child_autofree(layer)
	assert_false(layer._drag_badge.visible, "the badge starts hidden")
	assert_eq(layer._drag_badge.focus_mode, Control.FOCUS_NONE, "the badge is not a tab stop")
	assert_eq(layer._drag_badge.mouse_filter, Control.MOUSE_FILTER_IGNORE)
	assert_eq(layer._drag_badge_label.focus_mode, Control.FOCUS_NONE)

func test_the_hover_band_ramps_and_off_is_instant():
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	var layer := DividerHandles.new(null)
	add_child_autofree(layer)
	layer._ensure_pool(1)
	layer._slot[0] = {"axis": "x", "line": 1, "from": 0, "to": 1}
	layer._pool[0].size = Vector2(DividerHandles.HIT, 100.0)
	layer._set_hover(0, true)
	assert_lt(layer._hover_alpha[0], 1.0, "the band fades in")
	var band_position: Vector2 = layer._pool[0].position
	var band_size: Vector2 = layer._pool[0].size
	await wait_seconds(0.2)
	assert_almost_eq(layer._hover_alpha[0], 1.0, 0.001)
	layer._set_hover(0, false)
	await wait_seconds(0.2)
	assert_almost_eq(layer._hover_alpha[0], 0.0, 0.001, "and fades out")
	assert_eq(layer._pool[0].position, band_position, "the band is drawn, never moved")
	assert_eq(layer._pool[0].size, band_size)
	layer.pin_hover(0, 0.5)
	await wait_seconds(0.2)
	assert_almost_eq(layer._hover_alpha[0], 0.5, 0.001, "a capture pin holds")
	SettingsManager.cfg_motion = UiMotion.OFF
	layer._set_hover(0, true)
	assert_eq(layer._hover_alpha[0], 1.0, "Off writes the band final")
	layer._set_hover(0, false)
	assert_eq(layer._hover_alpha[0], 0.0, "and clears it in one call")
	SettingsManager.cfg_motion = UiMotion.SUBTLE

func test_a_segment_change_under_the_pointer_rearms_the_hover():
	SettingsManager.cfg_motion = UiMotion.SUBTLE
	var tm := MockTm.new()
	tm.tiles = [
		{"col": 0, "row": 0, "cspan": 30, "rspan": GRID},
		{"col": 30, "row": 0, "cspan": 30, "rspan": GRID},
	]
	var host := Control.new()
	host.size = Vector2(1200, 600)
	add_child_autofree(host)
	var layer := DividerHandles.new(tm)
	host.add_child(layer)
	layer.refresh()
	layer._set_hover(0, true)
	await wait_seconds(0.15)
	assert_almost_eq(layer._hover_alpha[0], 1.0, 0.001, "the band ramps in")
	# Shift the divider while the pointer stays on slot 0: mouse_entered never
	# re-fires, so the band must re-arm rather than blank (GUI-256).
	tm.tiles = [
		{"col": 0, "row": 0, "cspan": 40, "rspan": GRID},
		{"col": 40, "row": 0, "cspan": 20, "rspan": GRID},
	]
	layer.refresh()
	assert_eq(layer._hovered, 0, "the pointer is still over slot 0")
	await wait_seconds(0.15)
	assert_almost_eq(layer._hover_alpha[0], 1.0, 0.001,
		"the band re-arms instead of staying blank under a stationary pointer")
	SettingsManager.cfg_motion = UiMotion.SUBTLE
