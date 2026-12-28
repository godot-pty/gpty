extends SceneTree
## Deterministic, Godot-native demo director for gPTY (scripts/record-demo).
##
## Launches the real main scene inside a private sandbox (`GPTY_TEST_USER_DIR`),
## seeds realistic settings and workspaces, executes choreographed scenarios
## combining real PTY typing (`_type_human`), non-blocking `gpty` CLI calls,
## keyboard shortcuts, Settings/Atmosphere/theme transitions, and Planetary 3D
## graph orbiting, and records raw RGB PPM frames plus a `timeline.json`
## manifest for `scripts/demo-compose`.
##
##   scripts/record-demo <scenario|all> [out-dir]
##   scripts/record-demo --list
##
## Raw form (scripts/record-demo owns the sandbox):
##
##   godot --path godot --disable-vsync -s res://tests/bench/demo_director.gd -- \
##       --scenario showcase --out-dir /tmp/demo-raw --fps 20
##
## Script-mode invariant (testing.md): `-s` compiles before autoloads exist,
## so this script never names an autoload or an autoload-referencing class at
## compile time; autoloads are resolved via `root.get_node(...)` and pane
## bodies are duck-typed.

const DEFAULT_WIDTH := 1280
const DEFAULT_HEIGHT := 760
const DEFAULT_FPS := 20
const DEFAULT_FONT := 18

const SCENARIOS := [
	"showcase",
	"panes",
	"agents",
	"concepts",
	"wiki",
	"media",
	"cli-view",
	"profiles",
	"appearance",
]

var _workspace: Control = null
var _settings: Node = null
var _store: Node = null
## Set by `_fail` and checked after every await in `_run`: `quit(2)` is
## honoured at the next suspension point, so without the checks the run would
## still record frames, write the timeline and end at `quit(0)` over a failed
## settle or a frame write that failed (BUILD-188/189).
var _failed := false
var _out_dir := ""
var _frames_dir := ""
var _fps := DEFAULT_FPS
var _width := DEFAULT_WIDTH
var _height := DEFAULT_HEIGHT
var _home_dir := ""
var _gpty_bin := ""

var _recording := false
var _capture_start_usec := 0
var _next_capture_usec := 0
var _frame_period_usec := 50000
var _frame_idx := 0
var _frames_meta: Array = []
var _captions: Array = []
var _keycaps: Array = []
var _active_caption := {}
var _poster_t := -1.0
var _cli_seq := 0


func _initialize() -> void:
	var args := _parse_args(OS.get_cmdline_user_args())
	if args.has("error"):
		_fail(str(args["error"]))
		return
	if args.get("list", false):
		for name in SCENARIOS:
			print(name)
		quit(0)
		return

	var scenario := str(args.get("scenario", ""))
	if not SCENARIOS.has(scenario):
		_fail("--scenario '%s' is not known; --list prints them" % scenario)
		return

	var sandbox := OS.get_environment("GPTY_TEST_USER_DIR")
	if not BasePersistenceManager.is_real_absolute_path(sandbox):
		_fail("GPTY_TEST_USER_DIR must name an absolute directory; run scripts/record-demo")
		return

	_out_dir = str(args.get("out_dir", ""))
	if not _out_dir.is_absolute_path():
		_fail("--out-dir must be an absolute directory (got %s)" % _out_dir)
		return

	_fps = clampi(int(args.get("fps", DEFAULT_FPS)), 8, 60)
	_width = clampi(int(args.get("width", DEFAULT_WIDTH)), 560, 3840)
	_height = clampi(int(args.get("height", DEFAULT_HEIGHT)), 340, 2160)
	_frame_period_usec = int(round(1000000.0 / float(_fps)))
	_home_dir = OS.get_environment("HOME")
	_gpty_bin = OS.get_environment("GPTY_CLI")
	if _gpty_bin == "":
		_gpty_bin = "gpty"

	_frames_dir = _out_dir.path_join("frames")
	var err := DirAccess.make_dir_recursive_absolute(_frames_dir)
	if err != OK and err != ERR_ALREADY_EXISTS:
		_fail("cannot create frames dir %s (err %d)" % [_frames_dir, err])
		return

	await _run(scenario)


func _run(scenario: String) -> void:
	var size := Vector2i(_width, _height)
	_settings = root.get_node("SettingsManager")
	_store = root.get_node("WorkspaceStore")

	# Modern defaults highlighting v0.8.6-v0.8.10 craft: borderless branded
	# titlebar, scheme gradient backdrop, curated dark/light schemes, Full motion,
	# Planetary 3D graph theme.
	_settings.cfg_window_size = size
	_settings.cfg_show_titlebar = true
	_settings.cfg_window_mode = 1  # Borderless
	_settings.cfg_appearance_mode = 0  # Dark
	_settings.cfg_scheme_dark = "res://schemes/catppuccin-mocha.json"
	_settings.cfg_scheme_light = "res://schemes/catppuccin-latte.json"
	_settings.cfg_backdrop = 1  # Gradient
	_settings.cfg_motion = 2  # Full
	_settings.cfg_effect = "vignette"
	_settings.cfg_effect_intensity = 1  # Subtle
	_settings.cfg_effect_scope = 0  # Panes
	_settings.cfg_wiki_graph_theme = "planetary"
	_settings.cfg_font_size = DEFAULT_FONT
	_settings.cfg_max_fps = 60
	_settings.cfg_cursor_blink = true
	_settings.cfg_check_updates = false
	_settings.cfg_ui_scale = 100
	_settings.cfg_sidebar_mode = 0  # Expanded

	_configure_scenario_prelaunch(scenario)
	_settings.apply_ui_scale()
	_settings.apply_appearance()
	_seed_workspace(scenario)

	_workspace = load("res://scenes/main.tscn").instantiate()
	root.add_child(_workspace)
	await _settle_window(size)
	if _failed:
		return
	Engine.max_fps = 60
	await _wait_initial_ready(scenario)
	if _failed:
		return

	_start_recording()
	if _failed:
		return
	await _execute_scenario(scenario)
	if _failed:
		return
	_stop_recording()
	_write_timeline(scenario)

	print("demo_director: recorded %s (%d frames -> %s)" % [scenario, _frame_idx, _out_dir])
	quit(0)


func _configure_scenario_prelaunch(scenario: String) -> void:
	match scenario:
		"panes":
			_settings.cfg_scheme_dark = "res://schemes/tokyo-night.json"
			_settings.cfg_effect_intensity = 0
		"agents":
			_settings.cfg_scheme_dark = "res://schemes/gruvbox-dark.json"
			_settings.cfg_effect_intensity = 0
		"concepts":
			_settings.cfg_scheme_dark = "res://schemes/catppuccin-mocha.json"
			_settings.cfg_reactive_effects = {"git_diff": {"shape": "tint", "tone": "DANGER"}}
			_settings.cfg_reactive_effects_enabled = true
			_settings.cfg_effect_intensity = 0
		"showcase":
			_settings.cfg_scheme_dark = "res://schemes/catppuccin-mocha.json"
			_settings.cfg_reactive_effects = {
				"cat_command": {"shape": "tint", "tone": "DANGER"},
				"git_diff": {"shape": "tint", "tone": "DANGER"},
			}
			_settings.cfg_reactive_effects_enabled = true
		"wiki", "profiles":
			_settings.cfg_scheme_dark = "res://schemes/tokyo-night.json"
		"cli-view":
			_settings.cfg_scheme_dark = "res://schemes/gruvbox-dark.json"
			_settings.cfg_effect_intensity = 0
		"appearance":
			_settings.cfg_scheme_dark = "res://schemes/catppuccin-mocha.json"
			_settings.cfg_scheme_light = "res://schemes/catppuccin-latte.json"
			_settings.cfg_effect_intensity = 0


func _seed_workspace(scenario: String) -> void:
	var tiles: Array = []
	match scenario:
		"showcase":
			tiles = [
				_tile(0, 0, 34, 60, {
					"type": "terminal", "pane_name": "agent", "attachment_id": "demo-agent",
					"font_size": DEFAULT_FONT,
				}),
				_tile(34, 0, 26, 30, {
					"type": "code_viewer", "pane_name": "viewer", "attachment_id": "demo-viewer",
					"font_size": DEFAULT_FONT,
					"file_path": _home_dir.path_join("src/main.rs"),
				}),
				_tile(34, 30, 26, 30, {
					"type": "wiki", "pane_name": "knowledge", "attachment_id": "demo-wiki",
					"vault_path": "@knowledge", "view_mode": "preview",
					"open_note": "index.md", "font_size": DEFAULT_FONT,
				}),
			]
		"panes", "agents", "cli-view", "profiles":
			tiles = [
				_tile(0, 0, 60, 60, {
					"type": "terminal", "pane_name": "agent", "attachment_id": "demo-agent",
					"font_size": DEFAULT_FONT,
				}),
			]
		"concepts":
			tiles = [
				_tile(0, 0, 32, 60, {
					"type": "terminal", "pane_name": "agent", "attachment_id": "demo-agent",
					"font_size": DEFAULT_FONT,
				}),
				_tile(32, 0, 28, 60, {
					"type": "code_viewer", "pane_name": "viewer", "attachment_id": "demo-viewer",
					"font_size": DEFAULT_FONT,
					"file_path": _home_dir.path_join("src/main.rs"),
				}),
			]
		"wiki":
			var vault_dir := _home_dir.path_join("vault")
			var vaults: Node = root.get_node("VaultRegistry")
			vaults.register(vault_dir)
			tiles = [
				_tile(0, 0, 26, 60, {
					"type": "terminal", "pane_name": "agent", "attachment_id": "demo-agent",
					"font_size": DEFAULT_FONT,
				}),
				_tile(26, 0, 34, 30, {
					"type": "wiki", "pane_name": "notes", "attachment_id": "demo-notes",
					"vault_path": vault_dir, "open_note": "index.md",
					"view_mode": "split", "font_size": DEFAULT_FONT,
				}),
				_tile(26, 30, 34, 30, {
					"type": "wiki", "pane_name": "graph", "attachment_id": "demo-graph",
					"vault_path": vault_dir, "graph": true, "font_size": DEFAULT_FONT,
				}),
			]
		"media":
			tiles = [
				_tile(0, 0, 36, 60, {
					"type": "media", "pane_name": "clip", "attachment_id": "demo-clip",
					"file_path": _home_dir.path_join("clip.mp4"), "loop": true,
				}),
				_tile(36, 0, 24, 60, {
					"type": "terminal", "pane_name": "agent", "attachment_id": "demo-agent",
					"font_size": DEFAULT_FONT,
				}),
			]
		"appearance":
			# Start on empty workspace so Getting Started living keycap is visible first!
			tiles = []

	if tiles.is_empty():
		var empty_ws: Array[Dictionary] = []
		_store.save(0, empty_ws)
		return

	var workspaces: Array[Dictionary] = [
		{"name": "Workspace 1", "cwd": _home_dir, "layout": tiles, "grid_unit": 60},
	]
	_store.save(0, workspaces)

	var plans: Array = []
	for td in tiles:
		var key := PaneTypes.tile_plan_key(td)
		if key != "":
			plans.append(key)
	if not plans.is_empty():
		var trusted: Node = root.get_node("TrustedStore")
		trusted.approve_builtin("demo-director", GptyTerminal.get_app_version(), plans)


func _tile(col: int, row: int, cspan: int, rspan: int, tile_settings: Dictionary) -> Dictionary:
	return {"col": col, "row": row, "cspan": cspan, "rspan": rspan, "settings": tile_settings}


func _wait_initial_ready(scenario: String) -> void:
	await _wait_frames(8)
	if scenario == "appearance":
		await _wait_s(0.4)
		return
	var bodies: Array = _workspace._session.pane_bodies(_workspace._session.active_workspace())
	if not bodies.is_empty():
		_workspace.activate_pane(bodies[0])
	# Wait for terminal shells to paint their prompt and wiki graphs to finish building.
	var deadline := Time.get_ticks_msec() + 8000
	while Time.get_ticks_msec() < deadline:
		var ready := true
		for body in bodies:
			if _is_terminal(body):
				if body._terminal == null or str(body._terminal.get_plain_text(5)).strip_edges() == "":
					ready = false
					break
			elif "_graph_task" in body and int(body._graph_task) != -1:
				ready = false
				break
		if ready:
			break
		await process_frame
	await _wait_s(0.4)


# ── Recording ──────────────────────────────────────────────────────────

func _start_recording() -> void:
	_capture_start_usec = Time.get_ticks_usec()
	_next_capture_usec = _capture_start_usec
	_frame_idx = 0
	_frames_meta.clear()
	_captions.clear()
	_keycaps.clear()
	_active_caption = {}
	_recording = true
	if not RenderingServer.frame_post_draw.is_connected(_on_frame_post_draw):
		RenderingServer.frame_post_draw.connect(_on_frame_post_draw)
	_capture_frame()


func _stop_recording() -> void:
	_end_caption()
	_recording = false
	if RenderingServer.frame_post_draw.is_connected(_on_frame_post_draw):
		RenderingServer.frame_post_draw.disconnect(_on_frame_post_draw)


func _on_frame_post_draw() -> void:
	if not _recording or _failed:
		return
	var now := Time.get_ticks_usec()
	if now < _next_capture_usec:
		return
	_capture_frame()
	if _failed:
		return
	while _next_capture_usec <= now:
		_next_capture_usec += _frame_period_usec


func _capture_frame() -> void:
	if _failed:
		return
	var image: Image = root.get_texture().get_image()
	if image == null:
		return
	if image.get_format() != Image.FORMAT_RGB8:
		image.convert(Image.FORMAT_RGB8)
	var w := image.get_width()
	var h := image.get_height()
	var filename := "frame_%06d.ppm" % _frame_idx
	var path := _frames_dir.path_join(filename)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		# The timeline must list only frames that exist: an entry for a frame
		# that was never written breaks demo-compose (BUILD-189).
		_fail("frame write failed: %s" % path)
		return
	f.store_buffer(("P6\n%d %d\n255\n" % [w, h]).to_ascii_buffer())
	f.store_buffer(image.get_data())
	f.close()
	var t := float(Time.get_ticks_usec() - _capture_start_usec) / 1000000.0
	_frames_meta.append({"file": filename, "t": snappedf(t, 0.001)})
	_frame_idx += 1


func _now_s() -> float:
	return snappedf(float(Time.get_ticks_usec() - _capture_start_usec) / 1000000.0, 0.001)


func _caption(text: String) -> void:
	_end_caption()
	_active_caption = {"t0": _now_s(), "text": text}


func _end_caption() -> void:
	if not _active_caption.is_empty():
		_active_caption["t1"] = _now_s()
		_captions.append(_active_caption)
		_active_caption = {}


func _keycap(chord: String, label := "", hold_s := 1.4) -> void:
	var t0 := _now_s()
	_keycaps.append({"t0": t0, "t1": snappedf(t0 + hold_s, 0.001), "chord": chord, "label": label})


func _write_timeline(scenario: String) -> void:
	var total_s := _now_s()
	if _poster_t < 0.0:
		_poster_t = snappedf(total_s * 0.55, 0.001)
	var payload := {
		"scenario": scenario,
		"width": _width,
		"height": _height,
		"fps": _fps,
		"duration": total_s,
		"poster_t": _poster_t,
		"frames": _frames_meta,
		"captions": _captions,
		"keycaps": _keycaps,
	}
	var path := _out_dir.path_join("timeline.json")
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(payload, "  "))
		f.close()


# ── Scenarios ──────────────────────────────────────────────────────────

func _execute_scenario(scenario: String) -> void:
	match scenario:
		"showcase":
			await _sc_showcase()
		"panes":
			await _sc_panes()
		"agents":
			await _sc_agents()
		"concepts":
			await _sc_concepts()
		"wiki":
			await _sc_wiki()
		"media":
			await _sc_media()
		"cli-view":
			await _sc_cli_view()
		"profiles":
			await _sc_profiles()
		"appearance":
			await _sc_appearance()


func _sc_showcase() -> void:
	var agent = _first_terminal()
	_caption("A tiling workspace built on Rust & Godot — real PTYs, not webviews")
	await _wait_s(1.2)
	await _type_human(agent, "python3 -m unittest -q", 34.0)
	await _wait_s(1.8)

	_caption("Concepts match terminal output and route it with reactive cues")
	await _type_human(agent, "cat <(git diff)", 34.0)
	await _wait_s(2.4)

	_caption("One design system: Atmosphere presets, shaders, and live Light/Dark parity")
	_keycap("Ctrl+Shift+P", "Command Palette", 1.5)
	await _press_key(KEY_P, true, true)
	await _wait_s(0.6)
	var field: LineEdit = _workspace._palette._field
	await _type_into_field(field, "Settings", 22.0)
	await _wait_s(0.4)
	await _press_key(KEY_ENTER)
	await _wait_s(0.4)
	var panel = _workspace._settings_panel
	if panel != null and panel.visible:
		panel.show_section("Appearance", true)
		await _wait_s(0.7)
		var phosphor_btn := _find_named_button(panel, "AtmospherePhosphorBtn")
		if phosphor_btn != null:
			await _click(phosphor_btn)
		await _wait_s(1.0)
		var light_radio := _radio_option(panel, "AppearanceOpt", 1)
		if light_radio != null:
			await _click(light_radio)
		await _wait_s(1.1)
		var dark_radio := _radio_option(panel, "AppearanceOpt", 0)
		if dark_radio != null:
			await _click(dark_radio)
		await _wait_s(0.6)
		var minimal_btn := _find_named_button(panel, "AtmosphereGradientBtn")
		if minimal_btn != null:
			await _click(minimal_btn)
		await _wait_s(0.4)
	await _press_key(KEY_ESCAPE)
	await _wait_s(0.4)

	_caption("Built-in Markdown vault with a physical Planetary 3D link graph")
	var kb = _first_pane_of_type("wiki")
	if kb != null:
		await _run_cli(["pane-view", kb.pane_label, "--graph"])
		await _wait_graph_ready(kb)
		_poster_t = _now_s() + 0.8
		var graph = kb._graph_view
		if graph != null and graph.has_method("_orbit_by"):
			await _smooth_orbit(graph, Vector2(140.0, 28.0), 0.14, 1.8)
	await _wait_s(0.5)

	_caption("Fold the sidebar to an icon rail with flyouts — zero grid reflow")
	_keycap("Ctrl+Shift+B", "Sidebar Rail", 1.6)
	await _press_key(KEY_B, true, true)
	await _wait_s(0.6)
	var panes_rail := _button_with_accessible_name(_workspace._sidebar, "Panes")
	if panes_rail != null:
		await _click(panes_rail)
	await _wait_s(1.6)

	_caption("gPTY — github.com/godot-pty/gpty")
	await _wait_s(1.3)


func _sc_panes() -> void:
	var agent = _first_terminal()
	_caption("One shell, and a tiling grid that splits on demand")
	await _wait_s(1.4)

	_caption("Spawn a second shell beside it via CLI or shortcut")
	var files_label := await _spawn_cli(["new-pane", "-t", "terminal", "--title", "files", "--split", "right", "--json"])
	await _wait_s(1.0)
	if files_label != "":
		await _run_cli(["inject", files_label, "--text", "ls -la --color=always"])
	await _wait_s(1.6)

	_caption("Split a third pane below — focus border sweeps in")
	var log_label := await _spawn_cli(["new-pane", "-t", "terminal", "--title", "log", "--split", "bottom", "--json"])
	await _wait_s(1.0)
	if log_label != "":
		await _run_cli(["inject", log_label, "--text", "git log --oneline --graph --color=always"])
	_poster_t = _now_s() + 1.0
	await _wait_s(2.0)

	_caption("Close one; the grid reflows cleanly")
	_keycap("Ctrl+Shift+W", "Close Pane", 1.4)
	await _type_human(agent, "gpty kill-pane active", 32.0)
	await _wait_s(1.8)

	_caption("gPTY — github.com/godot-pty/gpty")
	await _wait_s(1.2)


func _sc_agents() -> void:
	var agent = _first_terminal()
	_caption("Spawn tagged panes from a script or AI agent")
	var a_label := await _spawn_cli(["new-pane", "-t", "terminal", "--title", "build-a", "--tags", "build", "--split", "right", "--json"])
	await _wait_s(1.1)
	var b_label := await _spawn_cli(["new-pane", "-t", "terminal", "--title", "build-b", "--tags", "build", "--split", "bottom", "--json"])
	await _wait_s(1.1)

	_caption("One broadcast reaches every tagged pane")
	await _type_human(agent, "gpty broadcast --tags build --text 'for i in 1 2 3; do echo \"job $i\"; sleep 0.6; done'", 42.0)
	await _wait_s(2.8)

	_caption("Agents declare state with contrast-plated silhouette badges")
	if a_label != "":
		await _run_cli(["inject", a_label, "--text", "gpty state working"])
	await _wait_s(1.4)
	if b_label != "":
		await _run_cli(["inject", b_label, "--text", "gpty state failed"])
	await _wait_s(1.1)
	if a_label != "":
		await _run_cli(["inject", a_label, "--text", "gpty state needs-attention"])
	_poster_t = _now_s() + 0.6
	await _wait_s(1.8)

	_caption("Read every pane's status over the JSON-RPC / MCP API")
	await _type_human(agent, "gpty pane-status", 34.0)
	await _wait_s(2.4)

	_caption("gPTY — github.com/godot-pty/gpty")
	await _wait_s(1.1)


func _sc_concepts() -> void:
	var agent = _first_terminal()
	_caption("Regex triggers watch terminal output without scraping")
	await _wait_s(1.2)
	await _type_human(agent, "gpty concept list", 32.0)
	await _wait_s(2.0)

	_caption("Enable git_diff from the CLI")
	await _type_human(agent, "gpty concept toggle git_diff", 32.0)
	await _wait_s(1.5)

	_caption("Output routes into the adjacent viewer with a reactive border cue")
	await _type_human(agent, "git diff", 30.0)
	_poster_t = _now_s() + 1.2
	await _wait_s(3.2)

	_caption("gPTY — github.com/godot-pty/gpty")
	await _wait_s(1.2)


func _sc_wiki() -> void:
	var agent = _first_terminal()
	var graph_pane = _first_pane_of_type("wiki", 1)
	if graph_pane != null:
		await _wait_graph_ready(graph_pane)
	_caption("Plain Markdown notes: live preview, backlinks, and Planetary 3D graph")
	if graph_pane != null and graph_pane._graph_view != null and graph_pane._graph_view.has_method("_orbit_by"):
		await _smooth_orbit(graph_pane._graph_view, Vector2(95.0, 20.0), 0.1, 1.8)
	else:
		await _wait_s(1.8)

	_caption("The CLI and MCP server search the exact vault you view")
	await _type_human(agent, "gpty vault search $HOME/vault agent", 34.0)
	_poster_t = _now_s() + 0.5
	if graph_pane != null and graph_pane._graph_view != null and graph_pane._graph_view.has_method("_orbit_by"):
		await _smooth_orbit(graph_pane._graph_view, Vector2(85.0, -14.0), 0.0, 1.6)
	else:
		await _wait_s(1.8)

	_caption("And read linked notes back by path")
	await _type_human(agent, "gpty vault read $HOME/vault agents.md", 34.0)
	await _wait_s(2.4)

	_caption("gPTY — github.com/godot-pty/gpty")
	await _wait_s(1.2)


func _sc_media() -> void:
	var agent = _first_terminal()
	_caption("Local audio and video play in a pane through pinned FFmpeg")
	_poster_t = _now_s() + 1.5
	await _wait_s(3.4)

	_caption("Terminals beside it stay live and responsive")
	await _type_human(agent, "git log --oneline --color=always", 34.0)
	await _wait_s(2.6)

	_caption("gPTY — github.com/godot-pty/gpty")
	await _wait_s(1.2)


func _sc_cli_view() -> void:
	var agent = _first_terminal()
	_caption("Stream any command's output into its own pane")
	await _wait_s(1.4)
	await _type_human(agent, "gpty new-pane -t cli_view -c git --arg log --arg=--oneline --arg=-6 --title history >/dev/null", 42.0)
	await _wait_s(2.0)

	_caption("Direct argv execution — plugins add custom UI with zero Godot SDK")
	await _type_human(agent, "gpty new-pane -t cli_view -c git --arg show --arg=--stat --arg=--oneline --arg=HEAD~2 --title last-commit --split right >/dev/null", 44.0)
	_poster_t = _now_s() + 1.2
	await _wait_s(2.4)

	_caption("gPTY — github.com/godot-pty/gpty")
	await _wait_s(1.2)


func _sc_profiles() -> void:
	var agent = _first_terminal()
	_caption("Shipped workspace profiles launch whole workflows in one click")
	await _type_human(agent, "gpty profile list", 32.0)
	await _wait_s(2.0)

	_caption("Agent Workspace: Terminal + Inspector + Reasoning")
	await _type_human(agent, "gpty profile load 'Agent Workspace'", 34.0)
	_poster_t = _now_s() + 1.2
	await _wait_s(2.6)

	agent = _first_terminal()
	_caption("Knowledge Base: bundled docs & terminal foundations vault")
	await _type_human(agent, "gpty profile load 'Knowledge Base'", 34.0)
	await _wait_s(2.4)

	var kb = _first_pane_of_type("wiki")
	if kb != null:
		await _wait_graph_ready(kb)
		if kb._graph_view != null and kb._graph_view.has_method("_orbit_by"):
			await _smooth_orbit(kb._graph_view, Vector2(90.0, 18.0), 0.1, 1.6)

	_caption("gPTY — github.com/godot-pty/gpty")
	await _wait_s(1.2)


func _sc_appearance() -> void:
	_caption("Getting Started teaches bindings with a clickable living keycap")
	await _wait_s(2.0)

	_keycap("Ctrl+Shift+N", "New Terminal", 1.2)
	await _press_key(KEY_N, true, true)
	await _wait_s(1.2)

	var agent = _first_terminal()
	if agent != null:
		await _type_human(agent, "git log --oneline -4", 36.0)
		await _wait_s(0.9)

	_caption("Settings rail with live sample previews and one-click Atmosphere presets")
	_keycap("Ctrl+Shift+P", "Settings", 1.4)
	var settings_btn := _button_with_label(_workspace._sidebar, "Settings")
	if settings_btn != null:
		await _click(settings_btn)
	await _wait_s(0.5)
	var panel = _workspace._settings_panel
	if panel != null and panel.visible:
		panel.show_section("Appearance", true)
		await _wait_s(0.8)
		var ph := _find_named_button(panel, "AtmospherePhosphorBtn")
		if ph != null:
			await _click(ph)
		await _wait_s(0.9)

		_caption("Accent-reactive ambient shaders behind opaque terminal text")
		_scroll_settings_to(panel, "Appearance", "EffectsTitle")
		await _wait_s(0.4)
		var bp := _radio_option(panel, "EffectOpt", 5)  # Blueprint
		if bp != null:
			await _click(bp)
		await _wait_s(1.0)
		var em := _radio_option(panel, "EffectOpt", 10)  # Embers
		if em != null:
			await _click(em)
		await _wait_s(1.0)

		_caption("Full Light & Dark theme parity across chrome and terminal schemes")
		_scroll_settings_to(panel, "Appearance", "AtmosphereField")
		await _wait_s(0.3)
		var light_radio := _radio_option(panel, "AppearanceOpt", 1)
		if light_radio != null:
			await _click(light_radio)
		_poster_t = _now_s() + 0.7
		await _wait_s(1.3)
	await _press_key(KEY_ESCAPE)
	await _wait_s(1.4)

	_caption("gPTY — github.com/godot-pty/gpty")
	await _wait_s(1.2)


# ── Choreography helpers ───────────────────────────────────────────────

func _wait_s(seconds: float) -> void:
	var deadline := Time.get_ticks_msec() + int(round(seconds * 1000.0))
	while Time.get_ticks_msec() < deadline:
		await process_frame


func _wait_frames(count: int) -> void:
	for _i in count:
		await process_frame


func _type_human(body, line: String, cps := 32.0) -> void:
	if body == null or not is_instance_valid(body) or not ("_terminal" in body) or body._terminal == null:
		return
	var delay_s := 1.0 / maxf(cps, 8.0)
	for i in line.length():
		body._terminal.send_text(line.substr(i, 1))
		await _wait_s(delay_s)
	await _wait_s(0.14)
	body._terminal.send_text("\r")


func _type_into_field(field: LineEdit, text: String, cps := 24.0) -> void:
	if field == null or not is_instance_valid(field):
		return
	var delay_s := 1.0 / maxf(cps, 8.0)
	for i in text.length():
		field.text = text.substr(0, i + 1)
		field.caret_column = field.text.length()
		field.text_changed.emit(field.text)
		await _wait_s(delay_s)


func _run_cli(argv: Array) -> String:
	_cli_seq += 1
	var out_file := _out_dir.path_join(".cli_%d.out" % _cli_seq)
	var done_file := _out_dir.path_join(".cli_%d.done" % _cli_seq)
	var parts := PackedStringArray()
	parts.append(_shell_quote(_gpty_bin))
	for a in argv:
		parts.append(_shell_quote(str(a)))
	var cmd := "%s >%s 2>&1; echo $? >%s" % [" ".join(parts), _shell_quote(out_file), _shell_quote(done_file)]
	var pid := OS.create_process("/bin/bash", PackedStringArray(["-c", cmd]))
	if pid <= 0:
		return ""
	var deadline := Time.get_ticks_msec() + 10000
	while Time.get_ticks_msec() < deadline:
		if FileAccess.file_exists(done_file):
			break
		await process_frame
	var content := ""
	if FileAccess.file_exists(out_file):
		var f := FileAccess.open(out_file, FileAccess.READ)
		if f != null:
			content = f.get_as_text()
			f.close()
	DirAccess.remove_absolute(out_file)
	DirAccess.remove_absolute(done_file)
	return content


func _spawn_cli(argv: Array) -> String:
	var raw := await _run_cli(argv)
	var parsed = JSON.parse_string(raw)
	if parsed is Dictionary:
		var r = parsed.get("result", parsed)
		if r is Dictionary:
			return str(r.get("label", ""))
	return ""


func _shell_quote(s: String) -> String:
	return "'" + s.replace("'", "'\"'\"'") + "'"


func _smooth_orbit(graph, delta: Vector2, depth_step: float, duration_s: float) -> void:
	var steps := maxi(int(round(duration_s * float(_fps))), 8)
	var step_delta := delta / float(steps)
	var step_depth := depth_step / float(steps)
	var step_s := duration_s / float(steps)
	for _i in steps:
		if graph == null or not is_instance_valid(graph):
			return
		graph._orbit_by(step_delta)
		if absf(step_depth) > 0.0001 and graph.has_method("_travel_depth"):
			graph._travel_depth(step_depth)
		if graph.has_method("_rebuild_links"):
			graph._rebuild_links()
		await _wait_s(step_s)


func _wait_graph_ready(wiki_body) -> void:
	if wiki_body == null:
		return
	var deadline := Time.get_ticks_msec() + 10000
	while Time.get_ticks_msec() < deadline:
		if wiki_body._graph_task == -1 and wiki_body._graph_view != null and wiki_body._graph_view.visible:
			break
		await process_frame
	await _wait_frames(3)


func _first_terminal():
	for tile in _workspace._tm.tiles:
		var body = _workspace._tm._find_body(tile.wrapper)
		if _is_terminal(body):
			return body
	return null


func _first_pane_of_type(ptype: String, skip := 0):
	var seen := 0
	for tile in _workspace._tm.tiles:
		var body = _workspace._tm._find_body(tile.wrapper)
		if body != null and body.has_method("_pane_type") and str(body._pane_type()) == ptype:
			if seen == skip:
				return body
			seen += 1
	return null


func _is_terminal(body) -> bool:
	return body != null and is_instance_valid(body) and "_terminal" in body


func _click(control: Control) -> void:
	if control == null or not is_instance_valid(control):
		return
	var pos := root.get_final_transform() * control.get_global_rect().get_center()
	await _send_motion(pos)
	await _send_button(pos, true)
	await _send_button(pos, false)
	await _park_pointer()
	await _wait_frames(2)


func _park_pointer() -> void:
	await _send_motion(Vector2(root.size) - Vector2(4, 4))


func _send_motion(pos: Vector2) -> void:
	var event := InputEventMouseMotion.new()
	event.position = pos
	event.global_position = pos
	Input.parse_input_event(event)
	await process_frame


func _send_button(pos: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = pressed
	event.position = pos
	event.global_position = pos
	Input.parse_input_event(event)
	await process_frame


func _press_key(keycode: Key, ctrl := false, shift := false) -> void:
	var down := InputEventKey.new()
	down.keycode = keycode
	down.physical_keycode = keycode
	down.ctrl_pressed = ctrl
	down.shift_pressed = shift
	down.pressed = true
	Input.parse_input_event(down)
	await process_frame
	var up: InputEventKey = down.duplicate()
	up.pressed = false
	Input.parse_input_event(up)
	await process_frame


func _scroll_settings_to(panel, section_title: String, target_name: String) -> void:
	var target := panel.find_child(target_name, true, false) as Control
	var sc: ScrollContainer = panel.section_scroll(section_title)
	if target == null or sc == null:
		return
	var top := int(target.get_global_rect().position.y - sc.get_global_rect().position.y) + sc.scroll_vertical
	sc.scroll_vertical = max(top, 0)


func _find_named_button(node: Node, btn_name: String) -> Button:
	var found := node.find_child(btn_name, true, false)
	return found as Button if found is Button else null


func _radio_option(node: Node, group_name: String, index: int) -> Button:
	var group := node.find_child(group_name, true, false)
	if group == null:
		return null
	var btns: Array[Button] = []
	for child in group.get_children():
		if child is Button:
			btns.append(child as Button)
	if index >= 0 and index < btns.size():
		return btns[index]
	return null


func _button_with_label(node: Node, text: String) -> Button:
	if node is Button and _has_label(node, text):
		return node as Button
	for child in node.get_children():
		var found := _button_with_label(child, text)
		if found != null:
			return found
	return null


func _button_with_accessible_name(node: Node, accessible_name: String) -> Button:
	if node is Button and (node as Button).accessibility_name == accessible_name:
		return node as Button
	for child in node.get_children():
		var found := _button_with_accessible_name(child, accessible_name)
		if found != null:
			return found
	return null


func _has_label(node: Node, text: String) -> bool:
	if node is Label and (node as Label).text == text:
		return true
	if node is Button and (node as Button).text == text:
		return true
	for child in node.get_children():
		if _has_label(child, text):
			return true
	return false


func _settle_window(size: Vector2i) -> void:
	for _i in 120:
		if Vector2i(root.size) == size:
			return
		await process_frame
	root.size = size
	for _i in 120:
		if Vector2i(root.size) == size:
			await process_frame
			return
		await process_frame
	_fail("window did not reach %dx%d (root viewport is %s)" % [size.x, size.y, root.size])


func _parse_args(raw: PackedStringArray) -> Dictionary:
	var out := {}
	var i := 0
	while i < raw.size():
		match raw[i]:
			"--list":
				out["list"] = true
			"--scenario":
				i += 1
				if i >= raw.size():
					return {"error": "--scenario needs a value"}
				out["scenario"] = raw[i]
			"--out-dir":
				i += 1
				if i >= raw.size():
					return {"error": "--out-dir needs a value"}
				out["out_dir"] = raw[i]
			"--fps":
				i += 1
				if i >= raw.size():
					return {"error": "--fps needs a value"}
				out["fps"] = int(raw[i])
			"--width":
				i += 1
				if i >= raw.size():
					return {"error": "--width needs a value"}
				out["width"] = int(raw[i])
			"--height":
				i += 1
				if i >= raw.size():
					return {"error": "--height needs a value"}
				out["height"] = int(raw[i])
			_:
				return {"error": "unknown argument %s" % raw[i]}
		i += 1
	return out


func _fail(message: String) -> void:
	_failed = true
	printerr("demo_director: " + message)
	quit(2)
