class_name DividerHandles
extends Control
## The grab bands a workspace grid puts over its divider lines: one handle per
## divider segment, highlighted on hover.
##
## A divider is a *line*, not a pane edge. The old per-pane strips sat inside
## each wrapper's 1 px stylebox border, so two neighbouring panes left those two
## pixels dead between them and a divider was two 6 px targets with a hole in
## the middle. Here there is one band, centred on the line and spanning exactly
## the stretch of it where a tile sits on both sides, so a pane that spans
## across the line never has its content covered by a handle that could not
## move it.
##
## The layer itself is transparent to the mouse; only a handle that can move
## takes it (`TerminalManager.divider_limits`), which is what keeps a
## single-pane grid and a divider pinned at `MIN_TILE` from advertising a resize
## they cannot honour. A hover paints `HIGHLIGHT` px of the accent colour down
## the middle of the band, so the divider is visible even where the platform's
## cursor shape does not change; the band ramps in and out through [UiMotion]
## (one frame at Off), and a press that starts a drag clears it at once.
##
## Geometry is pure and static (`segments`, `handle_rect`), so it is testable
## without a scene tree; the instance half owns a pool of `Control`s that is
## grown, never freed mid-event (`refresh` can run inside input dispatch).

## Total grab band of a divider, px, centred on the line: 6 px of reach into
## each pane and no dead strip between them (the old pair of 6 px strips plus
## the two 1 px borders was a 14 px target with a 2 px hole).
const HIT := 12
## Thickness of the hover highlight, px.
const HIGHLIGHT := 2
## The hover ramp; the band is drawn, so this is an alpha per pool slot and Off
## writes it and repaints once. A drag clears it at once (the moving line is
## the feedback then).
const HOVER_MS := 100.0
## The drag badge's fade and its offset from the divider line, px (GUI-206).
const BADGE_MS := 80.0
const BADGE_OFFSET := 12.0

## The manager whose tiles the bands are drawn over, held weakly: the layer
## lives in a grid, the grid's workspace owns the manager, and a strong
## reference here would close a cycle neither side could release.
##
## Both the field and `_init`'s parameter are deliberately untyped. A
## `TerminalManager` annotation makes the global class registry compile
## `terminal_manager.gd` - which reads the `SettingsManager` autoload - before
## the autoloads exist, and in a `godot -s` launch that leaves every workspace
## with a Nil manager (`Nonexistent function 'new' in base 'GDScript'`).
var _tm_ref: WeakRef

var _tm:
	get:
		return _tm_ref.get_ref() if _tm_ref else null

## The segments currently on screen, in the order `refresh` laid them out.
var _segments: Array[Dictionary] = []
## One `Control` per segment, reused across refreshes.
var _pool: Array[Control] = []
## The segment each pool slot currently shows (`{}` when the slot is unused).
var _slot: Array[Dictionary] = []
## The pool slot the pointer is over, or -1.
var _hovered := -1
## One hover alpha and one ramp per pool slot. The band is drawn by the handle,
## so modulate cannot carry it; a slot that changes segment starts at zero (an
## alpha must not survive onto a different line).
var _hover_alpha: Array[float] = []
var _hover_tweens: Array[Tween] = []
## The drag badge: a raised panel naming the split a drag is about to commit
## (ratio, and the terminal grid under the pointer). Hidden outside a drag.
var _drag_badge: PanelContainer
var _drag_badge_label: Label
var _badge_closing := false

func _init(tm) -> void:
	_tm_ref = weakref(tm)
	name = "DividerHandles"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_drag_badge = PanelContainer.new()
	_drag_badge.name = "DragBadge"
	_drag_badge.theme_type_variation = UiTheme.RAISED_PANEL
	_drag_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_drag_badge.focus_mode = Control.FOCUS_NONE
	_drag_badge.visible = false
	add_child(_drag_badge)
	_drag_badge_label = Label.new()
	_drag_badge_label.name = "DragBadgeLabel"
	_drag_badge_label.add_theme_font_size_override("font_size", UiTokens.FS_CAPTION)
	_drag_badge_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_drag_badge_label.focus_mode = Control.FOCUS_NONE
	_drag_badge.add_child(_drag_badge_label)

func _ready() -> void:
	if _tm != null:
		_tm.divider_drag_moved.connect(_on_drag_moved)
		_tm.divider_drag_finished.connect(_on_drag_finished)

# ── Pure geometry ──────────────────────────────────────────────────────

## Every divider segment of a tile model, in grid units.
##
## `tiles` holds `{col, row, cspan, rspan}` ints; `grid` is `PaneTypes.GRID`.
## For each axis and each interior line, a segment is a maximal run along the
## line where some tile ends on it and another starts on it — the stretch where
## both sides exist, which is exactly what the drag moves.
##
## Returns `[{"axis": "x"|"y", "line": int, "from": int, "to": int}]` with `to`
## exclusive, sorted by axis, then line, then position along the line. One pane
## yields nothing (it has no divider); a layout whose tiles span a line on one
## side only yields no segment there.
static func segments(tiles: Array, grid: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if grid <= 1:
		return out
	for axis in ["x", "y"]:
		var horizontal: bool = axis == "x"
		for line in range(1, grid):
			# Along the line: which units have a tile ending on it, and which
			# have one starting on it. A unit where both hold is a divider.
			var ends := PackedByteArray()
			var starts := PackedByteArray()
			ends.resize(grid)
			starts.resize(grid)
			for t in tiles:
				if not (t is Dictionary):
					continue
				var along_start: int = int(t.get("col", 0)) if horizontal else int(t.get("row", 0))
				var along_span: int = int(t.get("cspan", 0)) if horizontal else int(t.get("rspan", 0))
				var perp_start: int = int(t.get("row", 0)) if horizontal else int(t.get("col", 0))
				var perp_span: int = int(t.get("rspan", 0)) if horizontal else int(t.get("cspan", 0))
				var touches_end: bool = along_start + along_span == line
				var touches_start: bool = along_start == line
				if not touches_end and not touches_start:
					continue
				for u in range(perp_start, perp_start + perp_span):
					if u < 0 or u >= grid:
						continue
					if touches_end:
						ends[u] = 1
					if touches_start:
						starts[u] = 1
			var run := -1
			for u in range(grid + 1):
				var both: bool = u < grid and ends[u] == 1 and starts[u] == 1
				if both and run < 0:
					run = u
				elif not both and run >= 0:
					out.append({"axis": axis, "line": line, "from": run, "to": u})
					run = -1
	return out

## A segment's band in pixels, inside a grid `size_px` across `grid` units.
## `HIT` wide across the line, centred on it, and exactly the segment's length
## along it.
static func handle_rect(segment: Dictionary, size_px: Vector2, grid: int) -> Rect2:
	var units := float(maxi(grid, 1))
	var from := int(segment.get("from", 0))
	var to := int(segment.get("to", 0))
	var line := int(segment.get("line", 0))
	if str(segment.get("axis", "x")) == "x":
		var ux := size_px.x / units
		var uy := size_px.y / units
		return Rect2(line * ux - HIT * 0.5, from * uy, HIT, (to - from) * uy)
	var ux2 := size_px.x / units
	var uy2 := size_px.y / units
	return Rect2(from * ux2, line * uy2 - HIT * 0.5, (to - from) * ux2, HIT)

# ── The layer ──────────────────────────────────────────────────────────

## Re-read the manager's tiles and re-place the bands.
##
## Called from `WorkspaceLayoutCoordinator.apply_layout`, which every create, kill, swap,
## restore, workspace switch and window resize reaches, so this is the one
## place the bands are derived from. Pixel space is the parent grid's: this
## layer is anchored to it, and the grid's size is valid a frame before the
## layer's own is.
func refresh() -> void:
	if _tm == null:
		return
	var host := get_parent() as Control
	if host == null:
		return
	var extent := host.size
	var model: Array = []
	for t in _tm.tiles:
		model.append({
			"col": int(t.col), "row": int(t.row),
			"cspan": int(t.cspan), "rspan": int(t.rspan),
		})
	_segments = segments(model, PaneTypes.GRID)
	_ensure_pool(_segments.size())
	if _hovered >= _segments.size():
		_hovered = -1
	for i in _pool.size():
		var handle: Control = _pool[i]
		if i >= _segments.size():
			_clear_hover(i)
			_slot[i] = {}
			handle.visible = false
			handle.mouse_filter = Control.MOUSE_FILTER_IGNORE
			handle.mouse_default_cursor_shape = Control.CURSOR_ARROW
			continue
		var seg: Dictionary = _segments[i]
		if _slot[i] != seg:
			# A layout shift under a stationary pointer must not blank the band:
			# mouse_entered never re-fires, so re-arm the ramp for the slot the
			# pointer is still over (GUI-256).
			if _hovered == i:
				_ramp_hover(i, 1.0)
			else:
				_clear_hover(i)
		_slot[i] = seg
		var rect := handle_rect(seg, extent, PaneTypes.GRID)
		handle.position = rect.position
		handle.size = rect.size
		handle.visible = true
		# Only a divider that can move is a resize target: a single-pane grid
		# has no line at all, and a divider with both sides at MIN_TILE has no
		# travel, so neither may show a cursor the press cannot honour.
		var movable := bool(_tm.divider_limits(str(seg["axis"]), int(seg["line"])).get("ok", false))
		handle.mouse_filter = Control.MOUSE_FILTER_STOP if movable else Control.MOUSE_FILTER_IGNORE
		handle.mouse_default_cursor_shape = (
			(Control.CURSOR_HSIZE if str(seg["axis"]) == "x" else Control.CURSOR_VSIZE)
			if movable else Control.CURSOR_ARROW)
		handle.queue_redraw()

func _ensure_pool(count: int) -> void:
	while _pool.size() < count:
		var i := _pool.size()
		var handle := Control.new()
		handle.name = "Divider%d" % i
		handle.visible = false
		handle.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(handle)
		handle.gui_input.connect(_on_handle_input.bind(i))
		handle.mouse_entered.connect(_set_hover.bind(i, true))
		handle.mouse_exited.connect(_set_hover.bind(i, false))
		handle.draw.connect(_draw_slot.bind(i))
		_pool.append(handle)
		_slot.append({})
		_hover_alpha.append(0.0)
		_hover_tweens.append(null)

func _on_handle_input(event: InputEvent, slot: int) -> void:
	if not (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT):
		return
	if not event.pressed:
		return
	var seg: Dictionary = _slot[slot]
	if seg.is_empty():
		return
	if _tm.begin_line_drag(str(seg["axis"]), int(seg["line"]), event.global_position):
		# The drag owns the divider from here; the hover affordance has served
		# its purpose and the moving divider is the feedback now. Cleared at
		# once, not ramped: the committed drag capture must not depend on a
		# frame clock.
		_hovered = -1
		_clear_hover(slot)
		_pool[slot].queue_redraw()

func _set_hover(slot: int, on: bool) -> void:
	if on:
		_hovered = slot
	elif _hovered == slot:
		_hovered = -1
	_ramp_hover(slot, 1.0 if on else 0.0)

## Fade one slot's band toward `target`. The alpha is per slot because the band
## is drawn, not modulated; a second hover change kills the running ramp, and
## Off writes the target and repaints once.
func _ramp_hover(slot: int, target: float) -> void:
	if slot < 0 or slot >= _pool.size():
		return
	var tw := _hover_tweens[slot]
	if tw is Tween and tw.is_valid():
		tw.kill()
	_hover_tweens[slot] = null
	var duration := UiMotion.duration_s(HOVER_MS / 1000.0)
	if duration <= 0.0:
		_hover_alpha[slot] = target
		_pool[slot].queue_redraw()
		return
	var from := _hover_alpha[slot]
	_hover_tweens[slot] = create_tween()
	_hover_tweens[slot].tween_method(func(v: float):
		_hover_alpha[slot] = v
		if slot < _pool.size():
			_pool[slot].queue_redraw(), from, target, duration)

## Kill a slot's ramp and drop its band to zero without a redraw (the caller
## either hides the slot or repaints).
func _clear_hover(slot: int) -> void:
	if slot < 0 or slot >= _hover_alpha.size():
		return
	var tw := _hover_tweens[slot]
	if tw is Tween and tw.is_valid():
		tw.kill()
	_hover_tweens[slot] = null
	_hover_alpha[slot] = 0.0

## Capture only: hold one band's alpha (0-1) for a staged hover.
func pin_hover(slot: int, alpha: float) -> void:
	if slot < 0 or slot >= _pool.size():
		return
	_clear_hover(slot)
	_hover_alpha[slot] = clampf(alpha, 0.0, 1.0)
	_pool[slot].queue_redraw()

## The hover highlight, drawn by the handle itself so it is clipped to the band.
## Drawn from the slot's alpha: the pointer can leave while the band fades, and
## the two must not disagree.
func _draw_slot(slot: int) -> void:
	if slot < 0 or slot >= _pool.size() or slot >= _slot.size():
		return
	if _slot[slot].is_empty():
		return
	var alpha := _hover_alpha[slot]
	if alpha <= 0.0:
		return
	var handle: Control = _pool[slot]
	var accent: Color = UiPalette.active().ACCENT
	var colour := Color(accent, accent.a * alpha)
	if str(_slot[slot]["axis"]) == "x":
		handle.draw_rect(
			Rect2(Vector2(handle.size.x * 0.5 - HIGHLIGHT * 0.5, 0.0),
				Vector2(HIGHLIGHT, handle.size.y)), colour)
	else:
		handle.draw_rect(
			Rect2(Vector2(0.0, handle.size.y * 0.5 - HIGHLIGHT * 0.5),
				Vector2(handle.size.x, HIGHLIGHT)), colour)

# ── The drag badge ─────────────────────────────────────────────────────

## A drag moved: name the split it is about to commit. The ratio is the preview
## line's share of the grid; the cols×rows are the terminal pane under the
## pointer's fitted grid at its preview size (ratio only when there is none).
func _on_drag_moved(axis: String, line: int) -> void:
	if _tm == null:
		return
	var ratio := roundi(100.0 * line / PaneTypes.GRID)
	var text := "%d %%" % ratio
	var cr := _terminal_grid_under_pointer()
	if cr != Vector2i.ZERO:
		text += "  ·  %d×%d" % [cr.x, cr.y]
	_drag_badge_label.text = text
	_place_badge(axis, line)
	_show_badge()

func _on_drag_finished() -> void:
	if not _drag_badge.visible:
		return
	_badge_closing = true
	UiMotion.dismiss(_drag_badge, BADGE_MS, func():
		_drag_badge.visible = false
		_badge_closing = false)

## The terminal pane under the pointer, fitted at its preview body size (the
## body's own rect: the wrapper minus its borders and a shown title bar);
## Vector2i.ZERO when no terminal is there.
func _terminal_grid_under_pointer() -> Vector2i:
	if _tm == null:
		return Vector2i.ZERO
	var at := get_global_mouse_position()
	for t in _tm.tiles:
		var w: Control = t.wrapper
		if not is_instance_valid(w) or not w.get_global_rect().has_point(at):
			continue
		var body: Control = _tm._find_body(w)
		if body != null and body.has_method("preview_grid_size"):
			return body.preview_grid_size(body.size)
	return Vector2i.ZERO

## Place the badge at the divider midpoint, offset along the axis and clamped
## inside the grid.
func _place_badge(axis: String, line: int) -> void:
	var bsize := _drag_badge.get_combined_minimum_size()
	_drag_badge.size = bsize
	var host := get_parent() as Control
	if host == null:
		return
	var extent := host.size
	var ux := extent.x / float(PaneTypes.GRID)
	var uy := extent.y / float(PaneTypes.GRID)
	var pos := Vector2.ZERO
	if axis == "x":
		pos = Vector2(line * ux + BADGE_OFFSET, extent.y * 0.5 - bsize.y * 0.5)
	else:
		pos = Vector2(extent.x * 0.5 - bsize.x * 0.5, line * uy + BADGE_OFFSET)
	pos.x = clampf(pos.x, 0.0, maxf(0.0, extent.x - bsize.x))
	pos.y = clampf(pos.y, 0.0, maxf(0.0, extent.y - bsize.y))
	_drag_badge.position = pos

## Fade the badge in once on the first move; later moves reposition and retext
## without restarting the fade (a re-arrival on every motion would flicker).
func _show_badge() -> void:
	if _drag_badge.visible and not _badge_closing:
		return
	_badge_closing = false
	_drag_badge.visible = true
	UiMotion.arrive(_drag_badge, BADGE_MS)

## Capture only: stage the badge at `ratio` with a terminal grid (0,0 for ratio
## only), settled at full alpha so the shot is the shipped frame.
func pin_divider_drag(ratio: int, cols: int, rows: int) -> void:
	var text := "%d %%" % ratio
	if cols > 0 and rows > 0:
		text += "  ·  %d×%d" % [cols, rows]
	_drag_badge_label.text = text
	_drag_badge.visible = true
	var line := roundi(float(ratio) * PaneTypes.GRID / 100.0)
	_place_badge("x", line)
	UiMotion.arrive(_drag_badge, BADGE_MS)
	UiMotion.pin_arrival(_drag_badge, 1.0)

## Capture only: settle a real drag's badge fade at full alpha.
func pin_badge() -> void:
	if _drag_badge.visible:
		UiMotion.pin_arrival(_drag_badge, 1.0)
