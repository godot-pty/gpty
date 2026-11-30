# Game Host & Mini-Game Code Skeletons

Reference for [gpty-game-pane](../SKILL.md).

## 1. Pure-Model + Seeded RNG Pattern

```gdscript
class_name SnakeModel
extends RefCounted

enum State { READY, PLAYING, PAUSED, ATTENTION_PAUSED, GAME_OVER }

var state: State = State.READY
var score: int = 0
var _rng := RandomNumberGenerator.new()
var _dir: Vector2i = Vector2i.RIGHT
var _input_queue: Array[Vector2i] = []

func reset(seed_val: int = 0) -> void:
	if seed_val != 0:
		_rng.seed = seed_val
	else:
		_rng.randomize()
	score = 0
	_dir = Vector2i.RIGHT
	_input_queue.clear()
	state = State.READY

func queue_direction(next_dir: Vector2i) -> void:
	if state != State.PLAYING or _input_queue.size() >= 2:
		return
	var ref_dir := _input_queue[-1] if not _input_queue.is_empty() else _dir
	if next_dir != ref_dir and next_dir != -ref_dir:
		_input_queue.append(next_dir)
```

## 2. Crisp 2D Grid `_draw()` with Draw-Time Palette

```gdscript
func _draw() -> void:
	var pal: Dictionary = UiPalette.active()
	var bg: Color = pal["SURFACE"]
	var grid_col: Color = pal["BORDER"]
	var accent: Color = pal["ACCENT_COLOR"]

	draw_rect(Rect2(Vector2.ZERO, size), bg, true)
	var lines := PackedVector2Array()
	for x in cols + 1:
		var px := floorf(origin.x + x * cell_px) + 0.5
		lines.append(Vector2(px, origin.y))
		lines.append(Vector2(px, origin.y + rows * cell_px))
	for y in rows + 1:
		var py := floorf(origin.y + y * cell_px) + 0.5
		lines.append(Vector2(origin.x, py))
		lines.append(Vector2(origin.x + cols * cell_px, py))
	if not lines.is_empty():
		draw_multiline(lines, grid_col, 1.0)
	# Draw active pieces with `accent`...
```

## 3. Visibility & Focus Lifecycle

```gdscript
func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree():
		_pause_for_hidden()

func _gui_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if _handle_game_key(event):
			accept_event()
```

## 4. Incremental High-Score Migration (`BasePersistenceManager`)

```gdscript
const SCHEMA_VERSION := 1

static func migrate(data: Dictionary) -> Dictionary:
	var ver: int = int(data.get("version", 0))
	if ver < 1:
		data = {"version": 1, "scores": data.get("scores", {})}
	return data
```
