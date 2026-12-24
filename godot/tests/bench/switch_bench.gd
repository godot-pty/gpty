extends SceneTree
## The workspace-switch bench (roadmap: "A workspace switch costs about a
## second on the daily-use set").
##
## Two workspaces, both restored through the real store, both with a live pane:
## switching between them must be a view change. The bench separates the three
## phases a "slow switch" can hide in - the synchronous GDScript in
## `_switch_workspace`, the window-mode round trip in `WindowChrome.apply_mode`,
## and the wait to the first painted frame (the incoming terminal's repack and
## `_draw`) - and prints the incoming pane's own fetch/draw/back-off so a
## full-screen TUI's frame cost is distinguishable from the switch's.
##
## The pane's readout is taken on its first grid sync after the switch, not on
## the arrival frame: a hidden pane keeps its CanvasItem command list, so
## becoming visible repaints nothing by itself and `draw_ms` read at the arrival
## frame was 0.00 on every rep. `first_sync_frame` is how many frames after the
## switch that sync landed (0 = still none within `SYNC_WAIT_MAX_FRAMES`, i.e.
## the pane needed no sync), and `first_sync_us` is the wall time from the
## switch to it.
##
## The first switch after launch is reported on its own (`cold`): a restored
## workspace that has never been visited has no tile rects and no started
## children, so that switch laid its tiles out and spawned their programs
## (roadmap: "The first workspace switch after launch takes 551 ms"). It used
## to be swallowed by the warm-up, so a regression there was invisible in a
## median of warm switches. `started=n/m` counts the arriving workspace's
## terminal panes whose child had already started at the switch.
##
##   . scripts/ui-sandbox && gpty_sandbox_init && \
##       SWITCH_CMD_A=omp SWITCH_CMD_B=btop godot --path godot \
##       --disable-vsync -s res://tests/bench/switch_bench.gd
##
## `scripts/ui-sandbox` is a sourced library, not a command: it owns the sandbox
## the app needs (a private `user://`, XDG dirs, HOME and control socket).
##
## Environment:
##   SWITCH_CMD_A   the first workspace's program (default: a quiet `sleep`)
##   SWITCH_CMD_B   the second workspace's program (default: a full-screen
##                  repaint loop, the `draw_bench` flood shape)
##   SWITCH_REPS    measured switches per direction (default 5, minimum 3)
##   SWITCH_WINDOW  "WxH" (default 2053x1382, the reporter's window)
##
## The reporter's own set is `SWITCH_CMD_A=omp SWITCH_CMD_B=btop`.
##
## Both panes are filled before the measured loop: a switch into a pane that
## has not painted yet skips exactly the focus-time work this bench exists to
## measure (measured 2026-11-11: the incoming pane held 0-24 characters at
## every switch, and the bench reported 37 ms for a switch whose real-store cost
## was 992 ms). An empty incoming pane is a failure, not a fast number.
##
## A real display driver is required: under `--headless` `frame_post_draw`
## never fires. POSIX only - the default payloads run through `/bin/sh -c`.

const SANDBOX_ENV := "GPTY_TEST_USER_DIR"

## The `draw_bench` flood shape: a full screen repaint every 0.4 s, so the
## incoming pane's frame is the expensive one.
const FLOOD := "while :; do printf '\\033[2J\\033[H'; seq -f 'row %g 0123456789 abcdefghijklmnopqrstuvwxyz' 1 70; sleep 0.4; done"
const QUIET := "echo quiet; sleep 600"

## A pane is settled once its screen is non-empty and its grid has not moved
## for this many frames - or once it has been filled for `SETTLE_MIN_MS`, which
## is how a payload that never goes quiet (the flood) settles.
const SETTLE_QUIET_FRAMES := 8
const SETTLE_MIN_MS := 1500
const SETTLE_MAX_MS := 20000
## How long the bench waits for the incoming pane's first grid sync after a
## switch: long enough to cover one `FLOOD` interval (0.4 s) plus the pane's
## `MAX_SYNC_INTERVAL` cadence ceiling, even unthrottled at 165 fps.
const SYNC_WAIT_MAX_FRAMES := 120

var _workspace: Control = null
var _settings: Node = null
var _store: Node = null
var _active := 0
## Set by `_fail` and checked after every await in the run flow: `quit(1)` is
## honoured at the next suspension point, so without the checks the synchronous
## work in between - seeding, switching, measuring - would still run (BUILD-184).
var _failed := false


func _initialize() -> void:
	if DisplayServer.get_name() == "headless":
		_fail("switch_bench needs a real display driver (frame_post_draw never fires headless)")
		return
	if OS.get_name() == "Windows":
		_fail("switch_bench is POSIX-only: its payloads run through /bin/sh -c")
		return
	var sandbox := OS.get_environment(SANDBOX_ENV)
	if not BasePersistenceManager.is_real_absolute_path(sandbox):
		_fail("%s must name an absolute directory; run scripts/ui-sandbox" % SANDBOX_ENV)
		return

	var reps := _reps()
	if _failed:
		return
	var size := _window_size()
	if _failed:
		return
	print("switch_bench: start sandbox=%s" % sandbox)
	_settings = root.get_node("SettingsManager")
	_store = root.get_node("WorkspaceStore")
	# In-memory settings only: the sandbox already keeps the stores private.
	_settings.cfg_cursor_blink = false
	_settings.cfg_check_updates = false
	_settings.cfg_show_titlebar = true
	_settings.cfg_window_size = size
	_settings.cfg_window_mode = 0
	_settings.cfg_max_fps = 165
	_settings.apply_ui_scale()
	_settings.apply_appearance()
	# The focus-time half of a switch is the accessibility publish of the screen
	# it arrives at (992 ms of the reporter's 992-1020 ms store), and it only
	# runs when the app's a11y gate is open - a developer's session usually has
	# no screen reader, so the bench would measure a switch with that work
	# switched off. Force it on for the run and say so.
	#
	# Loaded at runtime, not named `A11y`: a `-s` entry point compiles before
	# the autoloads exist, and the static name compiles `accessibility.gd` ->
	# `PaneBody` -> the `PaneCwdStore` autoload reference, failing the load with
	# `Identifier not found: PaneCwdStore` (BUILD-186 - the same trap the
	# untyped `tm` below documents). The loaded resource carries the same
	# statics the in-app `A11y` calls do.
	var a11y: GDScript = load("res://scenes/ui/accessibility.gd")
	a11y.force_enabled = 1
	_seed()
	print("switch_bench: seeded (a11y forced on)")

	_workspace = load("res://scenes/main.tscn").instantiate()
	root.add_child(_workspace)
	await _settle_window(size)
	if _failed:
		return
	print("switch_bench: window %s" % root.size)
	await _settle()
	if _failed:
		return

	# Untyped on purpose: a `TerminalManager` annotation makes GDScript compile
	# `terminal_manager.gd` (which names the autoloads) while a `-s` script is
	# still loading, before those singletons exist - the `ui_capture` rule.
	var tm = _workspace._tm
	print("switch_bench: window=%dx%d workspaces=%d panes=%d reps=%d" % [
		size.x, size.y, _workspace._workspaces.size(), tm.tiles.size(), reps])
	if _workspace._workspaces.size() < 2:
		_fail("the store must restore two workspaces (got %d)" % _workspace._workspaces.size())
		return

	# The mode round trip, measured without switching: 20 calls where one would
	# do. Before the idempotence guard this is the cost every switch paid.
	var mode_us := 0
	for _i in 20:
		var t := Time.get_ticks_usec()
		_workspace._chrome.apply_mode()
		mode_us += Time.get_ticks_usec() - t
	await process_frame
	if _failed:
		return
	print("switch_bench: apply_mode_us=%.1f (per call, %d calls)" % [float(mode_us) / 20.0, 20])

	# The first switch after launch is its own measurement, not a warm-up to
	# discard: a restored workspace that has never been visited has no tile
	# rects and no started children, so the switch into it lays its tiles out
	# and spawns their programs. Record the sample and print it in the clear.
	# The warm-up then carries on to the workspace the measured loop starts
	# from (0), or the loop's first switch is a no-op that re-prints these
	# numbers. Each workspace's pane is settled while it is on screen: switching
	# away one frame after arriving left the incoming grid empty, so the
	# focus-time work a real switch pays - the publish of the screen it arrives
	# at - was never there to measure.
	await _switch(1, false)
	if _failed:
		return
	var cold_sync_us := _last_sync_us
	var cold_frame_us := _last_frame_us
	var cold_first_sync_us := _last_first_sync_us
	var cold_started := _last_started
	var cold_panes := _last_panes
	print("switch_bench: cold to=1 (first switch after launch) sync_us=%d frame_us=%d first_sync_frame=%d first_sync_us=%d started=%d/%d chars=%d"
		% [cold_sync_us, cold_frame_us, _last_sync_frame, cold_first_sync_us,
			cold_started, cold_panes, _last_chars])
	await _settle_pane(1)
	if _failed:
		return
	await _switch(0)
	if _failed:
		return
	await _settle_pane(0)
	if _failed:
		return
	print("switch_bench: warm-up done at workspace %d" % _active)

	var forward: Array[int] = []
	var backward: Array[int] = []
	var forward_frame: Array[int] = []
	var backward_frame: Array[int] = []
	var forward_sync: Array[int] = []
	var backward_sync: Array[int] = []
	for rep in reps:
		await _switch(1)
		if _failed:
			return
		forward.append(_last_sync_us)
		forward_frame.append(_last_frame_us)
		forward_sync.append(_last_first_sync_us)
		print("switch_bench: rep=%d to=1 sync_us=%d frame_us=%d first_sync_frame=%d first_sync_us=%d sync_work_ms=%.2f chars=%d fetch_ms=%.2f draw_ms=%.2f backoff_ms=%.2f"
			% [rep + 1, _last_sync_us, _last_frame_us, _last_sync_frame, _last_first_sync_us,
				maxf(_last_fetch_ms, 0.0) + maxf(_last_draw_ms, 0.0),
				_last_chars, _last_fetch_ms, _last_draw_ms, _last_backoff_ms])
		await _switch(0)
		if _failed:
			return
		backward.append(_last_sync_us)
		backward_frame.append(_last_frame_us)
		backward_sync.append(_last_first_sync_us)
		print("switch_bench: rep=%d to=0 sync_us=%d frame_us=%d first_sync_frame=%d first_sync_us=%d sync_work_ms=%.2f chars=%d fetch_ms=%.2f draw_ms=%.2f backoff_ms=%.2f"
			% [rep + 1, _last_sync_us, _last_frame_us, _last_sync_frame, _last_first_sync_us,
				maxf(_last_fetch_ms, 0.0) + maxf(_last_draw_ms, 0.0),
				_last_chars, _last_fetch_ms, _last_draw_ms, _last_backoff_ms])

	print("switch_bench: median 0->1 sync_us=%d frame_us=%d first_sync_us=%d" % [
		_median(forward), _median(forward_frame), _median(forward_sync)])
	print("switch_bench: median 1->0 sync_us=%d frame_us=%d first_sync_us=%d" % [
		_median(backward), _median(backward_frame), _median(backward_sync)])
	# The row's question in one line: how much of the first switch is the launch
	# state rather than the switch path. The comparison is the cold switch's own
	# direction (0->1): the other one may not sync at all within the wait (a
	# quiet pane has nothing new), and a -1 in the average would fake a ratio.
	var steady_first_sync := float(_median(forward_sync))
	print("switch_bench: first_switch first_sync_us=%d steady_median_first_sync_us=%d ratio=%.2fx started=%d/%d"
		% [cold_first_sync_us, int(steady_first_sync),
			float(cold_first_sync_us) / maxf(steady_first_sync, 1.0), cold_started, cold_panes])
	quit(0)


# ── One switch ─────────────────────────────────────────────────────────

var _last_sync_us := 0
var _last_frame_us := 0
## Frames after the switch at which the incoming pane's grid synced (0 = none
## within `SYNC_WAIT_MAX_FRAMES`), and the wall time to that frame.
var _last_sync_frame := 0
var _last_first_sync_us := -1
var _last_fetch_ms := -1.0
var _last_draw_ms := -1.0
var _last_backoff_ms := -1.0
## Characters on the incoming pane's screen at the switch: the bench must never
## report a switch into an empty one.
var _last_chars := 0
## The arriving workspace's terminal panes, and how many already had their
## child, sampled at the switch instant.
var _last_started := 0
var _last_panes := 0


## The pane a workspace shows: the one its last switch left active, else its
## first tile's body. Null when the workspace has no pane at all.
func _pane_of(ws_index: int) -> Control:
	var tm = _workspace._workspaces[ws_index].tm
	if tm.last_body != null:
		return tm.last_body
	if tm.tiles.size() > 0:
		return tm._find_body(tm.tiles[0].wrapper)
	return null


## Wait until a workspace's pane has a screen worth switching into: non-empty,
## its grid quiet for `SETTLE_QUIET_FRAMES`, or filled for `SETTLE_MIN_MS` when
## the payload never goes quiet. An empty pane fails the run - that is the bug
## this bench was fixed for.
func _settle_pane(ws_index: int) -> bool:
	var pane := _pane_of(ws_index)
	if pane == null:
		_fail("workspace %d has no pane to settle" % ws_index)
		return false
	var start := Time.get_ticks_msec()
	var last_gen: int = pane._terminal.get_grid_generation()
	var quiet := 0
	while Time.get_ticks_msec() - start < SETTLE_MAX_MS:
		await process_frame
		var chars: int = pane.visible_text().length()
		var gen: int = pane._terminal.get_grid_generation()
		if chars > 0 and gen == last_gen:
			quiet += 1
		else:
			quiet = 0
		last_gen = gen
		if chars > 0 and (quiet >= SETTLE_QUIET_FRAMES \
				or Time.get_ticks_msec() - start >= SETTLE_MIN_MS):
			print("switch_bench: settled workspace %d chars=%d gen=%d" % [ws_index, chars, gen])
			return true
	_fail("workspace %d's pane never filled its screen (chars=%d)" % [
		ws_index, pane.visible_text().length()])
	return false

## Switch to a workspace and record what the frame cost. `require_screen` is
## false for the warm-up's first arrival, which is the one switch that may land
## on a pane that has not painted yet — its settle fills it right after.
func _switch(to: int, require_screen: bool = true) -> void:
	if to == _active:
		# A no-op would leave `_last_*` at the previous switch's numbers and the
		# loop would print them as a fresh measurement.
		_fail("asked to switch to workspace %d while it is already active" % to)
		return
	var pane := _pane_of(to)
	# The pane's own sync counter (`_last_grid_gen`), not the Rust grid's: a
	# hidden pane does not process, so its counter stands still while the grid
	# behind it keeps advancing, and a move is exactly one fetch+repaint.
	var gen0: int = int(pane.get("_last_grid_gen")) if pane != null else -1
	# A restored workspace arrives with no started children until the launch
	# primer has been through it; the count is what says whether the switch is a
	# view change or a setup.
	_last_started = 0
	_last_panes = 0
	# Duck-typed on purpose: naming `TerminalPane` here compiles
	# `terminal_pane.gd` while this `-s` script is still loading, before the
	# autoloads it reads exist (the trap `_initialize`'s untyped `tm` documents).
	for t in _workspace._workspaces[to].tm.tiles:
		var b = _workspace._workspaces[to].tm._find_body(t.wrapper)
		if b != null and b.has_method("child_start_resolved"):
			_last_panes += 1
			if b.child_start_resolved():
				_last_started += 1
	var t0 := Time.get_ticks_usec()
	_workspace._switch_workspace(to)
	_last_sync_us = Time.get_ticks_usec() - t0
	_active = to
	# The first frame that draws the incoming workspace, then the frame the pane
	# actually syncs. A hidden pane keeps its CanvasItem command list, so becoming
	# visible repaints nothing by itself: the fetch/repack lands on the pane's
	# next `_process`, in a later frame, and reading `_draw_ms` at the arrival
	# frame was 0.00 on every rep.
	var t1 := Time.get_ticks_usec()
	await RenderingServer.frame_post_draw
	_last_frame_us = Time.get_ticks_usec() - t1
	_last_sync_frame = 0
	_last_first_sync_us = -1
	for i in SYNC_WAIT_MAX_FRAMES:
		if pane != null and int(pane.get("_last_grid_gen")) != gen0:
			_last_sync_frame = i + 1
			_last_first_sync_us = Time.get_ticks_usec() - t0
			break
		await RenderingServer.frame_post_draw
	_last_fetch_ms = float(pane.get("_fetch_ms")) if pane and "_fetch_ms" in pane else -1.0
	_last_draw_ms = float(pane.get("_draw_ms")) if pane and "_draw_ms" in pane else -1.0
	_last_backoff_ms = float(pane.get("_sync_backoff")) if pane and "_sync_backoff" in pane else -1.0
	_last_chars = pane.visible_text().length() if pane != null else 0
	if require_screen and _last_chars == 0:
		_fail("workspace %d's pane was empty at the switch - a switch into an untouched pane skips the focus-time work this bench measures" % to)


# ── Seeding ────────────────────────────────────────────────────────────

## Two workspaces through the real store, so the panes are built by the restore
## path the app uses - a spawn would skip the layout parse under test.
func _seed() -> void:
	var tiles_a: Array = [_tile("switch-a", _cmd("SWITCH_CMD_A", QUIET))]
	var tiles_b: Array = [_tile("switch-b", _cmd("SWITCH_CMD_B", FLOOD))]
	var workspaces: Array[Dictionary] = [
		{"name": "A", "cwd": "", "layout": tiles_a},
		{"name": "B", "cwd": "", "layout": tiles_b},
	]
	_store.save(0, workspaces)
	# Both tiles name a program that is not the configured default shell, which
	# is the restore gate's decision to ask about; a trust dialog is not the
	# state this bench measures, so the plans it seeded are approved under a
	# bench-owned name (the `ui_capture` pattern).
	var plans: Array = []
	for td in tiles_a + tiles_b:
		var key := PaneTypes.tile_plan_key(td)
		if key != "":
			plans.append(key)
	if not plans.is_empty():
		var trusted: Node = root.get_node("TrustedStore")
		trusted.approve_builtin("switch-bench", GptyTerminal.get_app_version(), plans)


func _cmd(env_name: String, script: String) -> Dictionary:
	var program := OS.get_environment(env_name).strip_edges()
	if program != "":
		return {"command": program, "shell_args": []}
	return {"command": "/bin/sh", "shell_args": ["-c", script]}


func _tile(id: String, cmd: Dictionary) -> Dictionary:
	var settings := {"type": "terminal", "attachment_id": id}
	for key in cmd:
		settings[key] = cmd[key]
	return {
		"col": 0, "row": 0, "cspan": PaneTypes.GRID, "rspan": PaneTypes.GRID,
		"settings": settings,
	}


# ── Harness ────────────────────────────────────────────────────────────

func _reps() -> int:
	var raw := OS.get_environment("SWITCH_REPS").strip_edges()
	if raw == "":
		return 5
	if not raw.is_valid_int():
		_fail("SWITCH_REPS must be a whole number (got '%s')" % raw)
		return 5
	return clampi(int(raw), 3, 50)


func _window_size() -> Vector2i:
	var raw := OS.get_environment("SWITCH_WINDOW").strip_edges()
	if raw == "":
		return Vector2i(2053, 1382)
	var parts := raw.split("x")
	if parts.size() != 2 or not parts[0].is_valid_int() or not parts[1].is_valid_int():
		_fail("SWITCH_WINDOW must be WxH (got '%s')" % raw)
		return Vector2i(2053, 1382)
	return Vector2i(parts[0].to_int(), parts[1].to_int())


## The root viewport is the authority (the chrome's own restore may re-apply a
## saved size after launch), so set it and wait until it reads back.
func _settle_window(size: Vector2i) -> void:
	root.size = size
	for _i in 120:
		if Vector2i(root.size) == size:
			await process_frame
			await process_frame
			return
		await process_frame
	_fail("window did not reach %dx%d (root viewport is %s)" % [size.x, size.y, root.size])


func _settle() -> void:
	for _i in 4:
		await process_frame


func _median(values: Array[int]) -> int:
	if values.is_empty():
		return 0
	var sorted := values.duplicate()
	sorted.sort()
	return sorted[sorted.size() / 2]


func _fail(message: String) -> void:
	_failed = true
	push_error("switch_bench: " + message)
	print("switch_bench: FAIL " + message)
	quit(1)
