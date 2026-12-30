extends SceneTree
## Deterministic UI capture driver for the UI/UX assessment (AGENTS.md).
##
## Stages one named UI state through the real autoloads and the real main
## scene, waits for the pixels to stop changing, and saves the app's own
## rendered viewport as a PNG. This is the committed staging path the audits
## used to rewrite per run: the same state on the same build must come out
## pixel-identical, and `scripts/ui-capture-check` is what proves it.
##
##   scripts/ui-capture <state> <out-dir>          # private sandbox + PNG
##   scripts/ui-capture --list                    # the state names
##   scripts/ui-capture-check                     # determinism + locality test
##
## Raw form (the scripts add the sandbox):
##
##   godot --path godot --disable-vsync -s res://tests/bench/ui_capture.gd -- \
##       --state palette --out /tmp/captures
##
## Flags:
##   --state <name>     the state to stage (required; see STATES)
##   --out <dir>        write <dir>/<state>.png
##   --hold             stage and stay open instead of capturing, so
##                      `scripts/screenshot-gpty --state` can grab the window
##   --ready <path>     write this file once the state is staged and settled
##                      (the desktop grab waits on it; stdout may be buffered)
##   --perturb <name>   shift that one state's topmost overlay (or its first
##                      pane) by 16 px; `scripts/ui-capture-check` uses it to
##                      prove a capture diff is local to one state
##   --unpinned-arrival start a shipped arrival on a visible surface and do not
##                      pin it; the capture must refuse
##                      (`scripts/ui-capture-check`'s negative control)
##   --audit-focus      stage the state, print what keyboard traversal can
##                      reach (focus owner, every traversal component, the
##                      components/rings/reached totals, focus-none controls)
##                      and exit; `scripts/ui-capture --audit-focus <state>`
##   --audit-accessibility
##                      stage the state, print the accessible surface (names,
##                      descriptions, live modes, recorded values, glyph
##                      buttons with no name) and exit;
##                      `scripts/ui-capture --audit-accessibility <state>`
##   --audit-layout     stage the state, print every settings section's
##                      available width, its bands, and each row's minimum,
##                      label x and control x against the width it is offered,
##                      then exit 1 when a row does not fit (0 when all do);
##                      `scripts/ui-capture --audit-layout <state>`
##   --list             print the state names, one per line, and exit
##   --compare a b      compare two PNGs pixel for pixel and exit 0/1
##
## A real display driver is required: under `--headless` there is no redraw
## pass, `frame_post_draw` never fires, and a script awaiting it hangs.
## `--disable-vsync` keeps a vsync-locked present from blocking on a window
## the compositor never shows.
##
## Determinism, all of it needed:
##   - `GPTY_TEST_USER_DIR` must name an absolute directory (fresh per run):
##     the driver writes through `WorkspaceStore`, and the app binds its
##     control socket at launch. `scripts/ui-capture` owns the whole sandbox
##     (user dir, XDG dirs, HOME, socket); refuse to run without one rather
##     than seed a developer's real profile.
##   - Cursor blink off, so the caret is not mid-blink.
##   - Every GUI text field's caret is forced solid and displayed
##     (`_pin_carets`): the palette's search `LineEdit` blinks on the engine
##     clock, and the terminal cursor setting above does not reach it.
##   - A staged agent-state badge is pinned to its table glyph and its pane's
##     per-frame work is stopped (`_apply_agent_states`): the spinner cycles and
##     the attention pulse are wall-clock driven, so a live badge would never
##     repeat from one run to the next.
##   - A state that names a mid-motion fraction (`focus_sweep`, `guide_reveal`,
##     `empty_arrival`) is pinned there, never waited for: the pin rebuilds the
##     shipped curve and stops it at that fraction.
##   - A capture refuses while a visible `UiMotion.ARRIVAL_META` tween is still
##     running: a 100-120 ms ramp that happens to finish before the shot is
##     pixel-identical in two runs, so determinism alone cannot prove it was
##     pinned. `--unpinned-arrival` is the negative control.
##   - A state that names `backdrops` overrides the global backdrop setting per
##     terminal, in tile order, so one image can compare flat against gradient
##     over identical output.
##   - An effect state pins the ambient clock (`pin_effects`) and, when the
##     state names a cue, draws that cue's final frame (`pin_effect_cue`):
##     grain advances on a Timer and a cue is a tween, so either would differ
##     between two runs.
##   - The status bar's clock and FPS pinned (`StatusBar.freeze_readouts`);
##     they are the only readouts that move while nothing does.
##   - The capture waits for every terminal grid generation, every pane title
##     and the toast queue to stop changing, then parks the pointer so no
##     hover highlight depends on the desktop's mouse position.
##   - Every visible SubViewport-backed view (the wiki pane's orbital map and
##     the Settings preview's embedded sample, both VaultGraph3D) is pinned
##     (`pin_view`), so a desktop focus steal between its one render and the
##     shot cannot leave that SubViewport stale; the pin is released right
##     after the image is read (GUI-222, GUI-236).
##   - Window size comes from the state table, not the WM: the root viewport
##     is resized and the capture is of that render target, so a desktop that
##     clamps windows cannot change the image.

const DEFAULT_SIZE := Vector2i(1920, 1080)
## GUI-229: the narrowest drawn width a visible non-empty Label may have. A
## clipped label reports a ~0 minimum, so a shrink-end slot that clips it
## renders nothing the reader can see; anything at or under this floor is a
## sliver, ellipsis vocabulary included.
const LABEL_WIDTH_FLOOR := 4.0
## Two saved commands, one insert and one run. Shared by the two states that
## show this feature's surfaces: the Commands tab and the palette section.
const COMMAND_FIXTURE := [
	{"name": "Build", "command": "cargo build --workspace", "run": false},
	{"name": "Test", "command": "cargo test --workspace", "run": true},
]
## Pane count before the state's interaction runs. 0 leaves the workspace
## store empty: a first launch now has no workspace and no pane, and the guide
## is the whole view (the first pane creates the "Default" workspace). A
## multi-pane state may name `grid_cols`/`grid_rows` (default 2x2, the grid the
## terminal cells divide into) when its count is not one or four.
const STATES := {
	"first-launch": {"size": DEFAULT_SIZE, "panes": 0},
	"sidebar": {"size": DEFAULT_SIZE, "panes": 4},
	# The v0.8.8 titlebar (row *The titlebar carries the app mark, its wordmark,
	# and the active workspace*): borderless mode draws the bar, and the seeded
	# workspace's name is the pill's text.
	"titlebar-workspace": {"size": DEFAULT_SIZE, "panes": 4,
		"settings": {"cfg_window_mode": 1}},
	# Workspaces and Profiles folded to their headers, the Pane list holding the
	# height they gave back (row *The sidebar's three sections cannot be folded*).
	# The toggles are pressed through their own accessible names, the way a
	# reader reaches them.
	"sidebar-folded": {"size": DEFAULT_SIZE, "panes": 4, "fold": ["workspaces", "profiles"]},
	# The two sidebar positions and the icons-mode flyout. `sidebar-expanded` is
	# the default reference; `sidebar-icons` and `sidebar-icons-panes` hold the
	# two flyout subjects.
	"sidebar-expanded": {"size": DEFAULT_SIZE, "panes": 4},
	"sidebar-icons": {"size": DEFAULT_SIZE, "panes": 4,
		"settings": {"cfg_sidebar_mode": 1},
		"open": "sidebar-flyout", "flyout": "workspaces"},
	"sidebar-icons-panes": {"size": DEFAULT_SIZE, "panes": 4,
		"settings": {"cfg_sidebar_mode": 1},
		"open": "sidebar-flyout", "flyout": "panes"},
	"sidebar-icons-560x340": {"size": Vector2i(560, 340), "panes": 1,
		"settings": {"cfg_sidebar_mode": 1},
		"open": "sidebar-flyout", "flyout": "panes"},
	# The icons rail carrying the ambient effect (row *The ambient effects stop
	# at the pane edge*): sidebar-only, so the rail is the subject and the panes
	# stay plain. `sidebar_effect` pins the host's phase.
	"sidebar-icons-effect": {"size": DEFAULT_SIZE, "panes": 4,
		"settings": {"cfg_sidebar_mode": 1, "cfg_effect": "crt",
			"cfg_effect_intensity": 2, "cfg_effect_scope": 2},
		"sidebar_effect": true},
	"effect-sidebar": {"size": DEFAULT_SIZE, "panes": 4,
		"settings": {"cfg_effect": "grain", "cfg_effect_intensity": 2,
			"cfg_effect_scope": 2},
		"sidebar_effect": true},
	"settings": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings"},
	# `/`, not the sandbox home: the Pane Settings card prints the inherited
	# workspace directory, and a per-run `/tmp/gpty-ui.<random>` path would make
	# the capture differ between runs (the check's file-dialog state does the
	# same with its picker).
	"pane-settings": {"size": DEFAULT_SIZE, "panes": 1, "open": "pane-settings", "cwd": "/"},
	# The workspace-directory picker: the app's own header over the engine's
	# picker column (row *A FileDialog still wears Godot's stock grey frame*).
	"file-dialog": {"size": DEFAULT_SIZE, "panes": 1, "open": "file-dialog"},
	# The picker's page-side shadow over a non-black ground (row *A borderless
	# embedded dialog cannot cast a page shadow*). The shadow token is black at
	# 0.30, so like every floating surface it is only visible beside a ground that
	# is not black; gruvbox-dark's #282828 terminal is the same ground the
	# `elevation` state uses. The `file-dialog` state's own ground is the default
	# black terminal, where no halo can show.
	"dialog-shadow": {"size": DEFAULT_SIZE, "panes": 1, "open": "file-dialog",
		"settings": {"cfg_scheme_dark": "res://schemes/gruvbox-dark.json"}},
	"palette": {"size": DEFAULT_SIZE, "panes": 1, "open": "palette"},
	"empty-workspace": {"size": DEFAULT_SIZE, "panes": 1, "close_all": true},
	# The empty guide at the layout floor: the atlas must scroll inside the empty
	# surface instead of clipping. A zero-pane first launch is the store state
	# here; the close-all path is covered by `empty-workspace` at 1920x1080,
	# where the sidebar's trash is inside the synthetic click's reach.
	"empty-workspace-560x340": {"size": Vector2i(560, 340), "panes": 0},
	# The v0.8.7 motion rows: each holds a mid-motion frame, so the image is the
	# fade or sweep itself rather than only its final state.
	"focus-sweep": {"size": Vector2i(1280, 760), "panes": 2,
		"grid_cols": 2, "grid_rows": 1, "focus_sweep": 0.55},
	"guide-typewriter": {"size": DEFAULT_SIZE, "panes": 0, "guide_reveal": 0.5},
	# Full, so the empty state's arrival carries its 4 px rise; the first pane's
	# arrival is pinned at 30 % (a fade half-way is too faint to read in a still),
	# the second is the settled comparator.
	"chrome-arrival": {"size": Vector2i(1280, 760), "settings": {"cfg_motion": 2},
		"tiles": [
			{"col": 0, "row": 0, "cspan": 30, "rspan": 60,
				"settings": {"type": "code_viewer", "attachment_id": "capture-arrival"}},
			{"col": 30, "row": 0, "cspan": 30, "rspan": 60,
				"settings": {"type": "code_viewer", "attachment_id": "capture-arrival-settled"}}],
		"empty_arrival": 0.3},
	# The scheme backdrop, flat against gradient over the same output. The
	# global setting is Gradient and `backdrops` makes the left comparator
	# flat; gruvbox-dark's #282828 ground gives the ramp something to show.
	"backdrop-gradient": {"size": Vector2i(1280, 760), "settings": {
		"cfg_scheme_dark": "res://schemes/gruvbox-dark.json",
		"cfg_backdrop": 1},
		"tiles": [
			{"col": 0, "row": 0, "cspan": 30, "rspan": 60, "settings": {
				"type": "terminal", "attachment_id": "capture-backdrop-flat",
				"shell_args": ["-c", "printf '\\033[1;31mFAIL\\033[0m on the ground\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 10; sleep 600"]}},
			{"col": 30, "row": 0, "cspan": 30, "rspan": 60, "settings": {
				"type": "terminal", "attachment_id": "capture-backdrop-gradient",
				"shell_args": ["-c", "printf '\\033[1;31mFAIL\\033[0m on the ground\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 10; sleep 600"]}}],
		"backdrops": [0, 1]},
	# The palette card over a terminal: its contact shadow and top rim are the
	# subject. gruvbox-dark's #282828 ground is not black, so the shadow is
	# visible beside the card. Row *Floating surfaces sit above the page*.
	"elevation": {"size": Vector2i(1280, 760), "panes": 1, "open": "palette",
		"query": "new", "settings": {
			"cfg_scheme_dark": "res://schemes/gruvbox-dark.json"}},
	# The pane inset and the code viewer's empty state, side by side: four panes
	# that each have nothing to show (row *Pane chrome: distinct icons, a compact
	# action menu, padding and consistent empty states*). The measurement is the
	# gap between each pane's first line and its tile's 1 px border on all four
	# sides.
	"pane-empty-states": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 30, "rspan": 30,
			"settings": {"type": "code_viewer", "attachment_id": "capture-empty-code"}},
		{"col": 30, "row": 0, "cspan": 30, "rspan": 30,
			"settings": {"type": "cli_view", "attachment_id": "capture-empty-cli"}},
		{"col": 0, "row": 30, "cspan": 30, "rspan": 30,
			"settings": {"type": "reasoning", "attachment_id": "capture-empty-reasoning"}},
		{"col": 30, "row": 30, "cspan": 30, "rspan": 30,
			"settings": {"type": "inspector", "attachment_id": "capture-empty-inspector"}},
	]},
	# The File Tree's two "cannot be listed" states, side by side: it used to
	# render an empty list for both (row *The File Tree shows an empty list when
	# its root cannot be listed, and says nothing*).
	"file-tree-missing-root": {"size": Vector2i(1280, 520), "tiles": [
		{"col": 0, "row": 0, "cspan": 30, "rspan": 60,
			"settings": {"type": "file_tree", "attachment_id": "capture-tree-unset",
				"root_path": ""}},
		{"col": 30, "row": 0, "cspan": 30, "rspan": 60,
			"settings": {"type": "file_tree", "attachment_id": "capture-tree-missing",
				"root_path": "/gpty-capture-missing-root"}},
	]},
	# The size a fresh pane's child is born at: the program prints the PTY's
	# own dimensions, so the image and the grid agree. Row *A fresh pane's
	# child starts at 80x24 and only learns its real size 50 ms later*.
	"pane-spawn-size": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "terminal", "attachment_id": "capture-spawn-size",
				"shell_args": ["-c", 'set -- $(stty size); echo "born at $1 rows, $2 cols"; sleep 600']}},
	]},
	# The scrollback-return affordance: the pane is scrolled back so the
	# floating chevron draws (row *A scrolled-back pane returns to live output
	# in one click*).
	"scrollback-return": {"size": Vector2i(1280, 760), "open": "scrollback-return", "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "terminal", "attachment_id": "capture-scrollback",
				"shell_args": ["-c", "seq 1 300; sleep 600"]}},
	]},
	# The scrollback edge shadow (GUI-207): a scrolled terminal shows the soft
	# gradient on the edges with hidden content, the chevrons settled.
	"scrollback-hints": {"size": Vector2i(1280, 760), "open": "scrollback-return", "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "terminal", "attachment_id": "capture-scrollback-hints",
				"shell_args": ["-c", "seq 1 300; sleep 600"]}},
	]},
	# Audio-only media's waveform (GUI-204): the scope is pinned to a fixed peak
	# frame and the pane paused at zero, so the shot never depends on a decode.
	"media-audio": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "media", "attachment_id": "capture-media-audio",
				"file_path": AUDIO_FIXTURE}}],
		"audio_scope": true},
	# The scrollbar column: the Terminal tab's content is taller than the card,
	# so its ScrollContainer must show a real bar with a thumb inside a track
	# (row *Every scrollable surface has a 0 px scrollbar*). The 150 %
	# twin proves the same geometry under the window's content scale - the
	# column is layout pixels, so it scales with the rest of the chrome.
	"settings-terminal": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings", "tab": "Terminal",
		"cwd": "/", "settings": {"cfg_shell_env": "DEMO=1"}},
	"settings-terminal-150": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings", "tab": "Terminal",
		"ui_scale": 150, "cwd": "/", "settings": {"cfg_shell_env": "DEMO=1"}},
	# The two settings surfaces v0.8.6 added beyond the original eight: the
	# Reasoning turn caps and the Concepts table. Row *Close the loop:
	# recapture the assessment on the 0.8.5 build*.
	"settings-reasoning": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "Reasoning"},
	"settings-concepts": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "Concepts"},
	# The Performance section (GUI-189): preset, renderer, graph quality and
	# power rows. Scrolled to the low-processor block so the live rows, the
	# master/child pair and the sleep hint are all in frame. No opacity or
	# effect seeding: the active-costs line shows its scrollback part, which
	# is enough to prove the line. The 150 % twin proves the pending renderer
	# label wraps instead of widening the card.
	"settings-performance": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "Performance", "scroll_to": "LowProcessorCb", "cwd": "/"},
	"settings-performance-150": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "Performance", "scroll_to": "LowProcessorCb", "ui_scale": 150, "cwd": "/"},
	# The Performance section at its top (GUI-193): the graph quality rows
	# beside the scratch-graph preview that is the row's subject. The capture
	# pins every visible VaultGraph3D (GUI-236), so a focus steal cannot leave
	# the embedded sample stale.
	"v089-performance-preview": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "Performance", "cwd": "/",
		"settings": {"cfg_graph_scale": 75, "cfg_graph_upscale": "fsr"}},
	# The Motion section at the bottom of Appearance: the master switch, the
	# create/close/swap pickers and the selected animation's generated property
	# rows (rows *Panes animate when they are created, destroyed or swapped* and
	# *The transition library grows past fade and move*).
	"settings-motion": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "Appearance", "scroll_to": "MotionTitle"},
	# The Effects section: the closed ambient table, the intensity picker and
	# (after the reactive phase) the concept -> cue mapping. Row *Dynamic
	# Shaders*.
	"settings-effects": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "Appearance", "scroll_to": "EffectsTitle"},
	# The Settings rail itself (row *The Settings card is a navigation rail*):
	# the 960x640 card on System, with the rail, the Back/Forward pair and a
	# sticky section Reset.
	"settings-rail": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "System"},
	# The rail in its 48 px icon mode, seeded through the chrome setting: the
	# glyph column, the accent selected glyph and the mode control's state
	# (row *The Settings rail takes only its labels' width and folds to an icon
	# column*).
	"settings-rail-icons": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "System", "settings": {"cfg_settings_rail": 1}},
	# The Settings rail mid-width-ramp at 50 % (GUI-194): the rail folds from
	# text to icons over the arrival language, pinned so the shot is the curve.
	"settings-rail-width": {"size": DEFAULT_SIZE, "panes": 1,
		"open": "settings", "tab": "System",
		"settings": {"cfg_motion": 2}, "rail_width": 0.5},
	# The top of Appearance: the three atmosphere presets, the app link-map
	# theme row and the appearance mode (GUI-196; the Aurora preset was retired).
	"settings-atmosphere": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "Appearance"},
	# The shared sample mid-Pop at 45 % (row *The Motion pickers name their
	# animations but never show them*).
	"settings-preview-motion": {"size": DEFAULT_SIZE, "panes": 1,
		"open": "settings", "tab": "Appearance", "scroll_to": "MotionTitle",
		"settings": {"cfg_motion": 2, "cfg_pane_animation": {"create": "pop"}},
		"preview_motion": ["create", 0.2]},
	# A pane mid-dissolve at 50 % (GUI-208): the shipped runner's noise veil on
	# the Settings sample, pinned so the shot is the curve; the create picker
	# lists Dissolve.
	"pane-dissolve": {"size": DEFAULT_SIZE, "panes": 1,
		"open": "settings", "tab": "Appearance", "scroll_to": "MotionTitle",
		"settings": {"cfg_motion": 2, "cfg_pane_animation": {"create": "dissolve"}},
		"preview_motion": ["create", 0.5]},
	# Aurora at Full with scope both (row *The Effects and Reactive rows never
	# show what they play*): the sample and the sidebar strip, pinned.
	"settings-preview-effect": {"size": DEFAULT_SIZE, "panes": 1,
		"open": "settings", "tab": "Appearance", "scroll_to": "EffectsTitle",
		"settings": {"cfg_effect": "aurora", "cfg_effect_intensity": 2,
			"cfg_effect_scope": 1},
		"preview_effect": true, "sidebar_effect": true},
	# The scope picker beside the sidebar carrying the same grain (row *The
	# ambient effects stop at the pane edge*): canvas, Scope row and preview.
	"settings-sidebar-effect": {"size": DEFAULT_SIZE, "panes": 4,
		"open": "settings", "tab": "Appearance", "scroll_to": "EffectsTitle",
		"settings": {"cfg_effect": "grain", "cfg_effect_intensity": 2,
			"cfg_effect_scope": 1},
		"preview_effect": true, "sidebar_effect": true},
	# The ambient effects over real grid content: red, inverse and underlined
	# runs prove the text and non-default cells stay opaque while the ground
	# carries the effect. The light twin uses the light scheme, not just the
	# light chrome. Row *Dynamic Shaders*.
	"effect-crt": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-crt",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m scanlines behind text\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_effect": "crt", "cfg_effect_intensity": 2}},
	"effect-crt-light": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-crt-light",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m scanlines behind text\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_appearance_mode": 1,
		"cfg_scheme_light": "res://schemes/solarized-light.json",
		"cfg_effect": "crt", "cfg_effect_intensity": 1}},
	"effect-grain": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-grain",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m grain behind text\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_effect": "grain", "cfg_effect_intensity": 2}},
	# The two new static entries (row *The ambient effect table is two entries*):
	# the same grid shell as `effect-crt`, so only the ground differs.
	"effect-vignette": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-vignette",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m vignette behind text\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_effect": "vignette", "cfg_effect_intensity": 2}},
	"effect-dither": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-dither",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m dither behind text\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_effect": "dither", "cfg_effect_intensity": 2}},
	# GUI-200's two new entries: the same grid shell as `effect-crt`, so only
	# the ground differs.
	"effect-smoke": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-smoke",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m smoke behind text\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_effect": "smoke", "cfg_effect_intensity": 2}},
	# GUI-221's four weather entries: the same grid shell again, one state per
	# id, pinned by the driver's `_pin_effects`.
	"effect-fog": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-fog",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m fog behind text\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_effect": "fog", "cfg_effect_intensity": 2}},
	"effect-snow": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-snow",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m snow behind text\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_effect": "snow", "cfg_effect_intensity": 2}},
	"effect-rain": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-rain",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m rain behind text\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_effect": "rain", "cfg_effect_intensity": 2}},
	"effect-ember": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-ember",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m embers behind text\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_effect": "ember", "cfg_effect_intensity": 2}},
	"effect-blueprint": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-blueprint",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m blueprint behind text\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_effect": "blueprint", "cfg_effect_intensity": 2}},
	# GUI-186's two entries: the gradient backdrop under a static and an
	# animated effect - the same grid shell as `effect-crt`, so only the ground
	# differs. Row *Dynamic Shaders*.
	"effect-gradient-static": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-gradient-static",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m scanlines over the gradient\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_scheme_dark": "res://schemes/gruvbox-dark.json", "cfg_effect": "crt", "cfg_effect_intensity": 2, "cfg_backdrop": 1}},
	"effect-gradient-animated": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60, "settings": {
			"type": "terminal", "attachment_id": "capture-effect-gradient-animated",
			"shell_args": ["-c",
				"printf '\\033[1;31mFAIL\\033[0m aurora over the gradient\\n\\033[7m INVERSE \\033[0m \\033[4;32mUNDERLINE\\033[0m\\n'; seq -f 'line %g' 1 12; sleep 600"]}},
	], "settings": {"cfg_scheme_dark": "res://schemes/gruvbox-dark.json", "cfg_effect": "aurora", "cfg_effect_intensity": 2, "cfg_backdrop": 1}},
	# A pinned reactive cue on the source pane (the tint at its peak), with no
	# ambient effect, so the screenshot isolates the cue. Row *Reactive
	# Environments*.
	"effect-cue": {"size": Vector2i(1280, 760), "panes": 1,
		"settings": {"cfg_effect_intensity": 0,
			"cfg_reactive_effects": {"cat_command": {"shape": "tint", "tone": "DANGER"}}},
		"effects_cue": {"shape": "tint", "tone": "DANGER"}},
	# GUI-201's four pinned cue frames: one per shape/tone pair named by the
	# row, with no ambient effect so only the cue reads.
	"cue-tint-danger": {"size": Vector2i(1280, 760), "panes": 1,
		"focus_sweep": 0.0,
		"settings": {"cfg_effect_intensity": 0,
			"cfg_reactive_effects": {"cat_command": {"shape": "tint", "tone": "DANGER"}}},
		"effects_cue": {"shape": "tint", "tone": "DANGER"}},
	"cue-edge-sweep-accent": {"size": Vector2i(1280, 760), "panes": 1,
		"focus_sweep": 0.0,
		"settings": {"cfg_effect_intensity": 0,
			"cfg_reactive_effects": {"cat_command": {"shape": "edge_sweep", "tone": "ACCENT"}}},
		"effects_cue": {"shape": "edge_sweep", "tone": "ACCENT"}},
	"cue-smoke-puff-success": {"size": Vector2i(1280, 760), "panes": 1,
		"focus_sweep": 0.0,
		"settings": {"cfg_effect_intensity": 0,
			"cfg_reactive_effects": {"cat_command": {"shape": "smoke_puff", "tone": "SUCCESS"}}},
		"effects_cue": {"shape": "smoke_puff", "tone": "SUCCESS"}},
	"cue-corner-flare-warning": {"size": Vector2i(1280, 760), "panes": 1,
		"focus_sweep": 0.0,
		"settings": {"cfg_effect_intensity": 0,
			"cfg_reactive_effects": {"cat_command": {"shape": "corner_flare", "tone": "WARNING"}}},
		"effects_cue": {"shape": "corner_flare", "tone": "WARNING"}},
	# The v0.8.7 row *The Effects and Reactive rows never show what they play*
	# owns the preview surface; `pin_cue` now pins every shape's final frame.
	# The UI scale setting at its 125 % step, on the app's own first-launch
	# workspace. The only visual proof that the setting scales the chrome and
	# the terminal text together; GUI-198 recaptures it.
	"ui-scale-125": {"size": DEFAULT_SIZE, "panes": 0, "ui_scale": 125},
	# The same 125 % request in a small window. It used to be refused - a
	# 640x400 layout under the 540x560 Settings card forced 100 % - and since the
	# small-window work the surfaces clamp to the window, so 640x400 is above the
	# 560x340 floor and the request is honoured. The harness prints both numbers,
	# so the log and the image agree about which scale produced it.
	"ui-scale-125-800x500": {"size": Vector2i(800, 500), "panes": 0, "ui_scale": 125},
	# The light chrome, on the same workspace the dark states capture. Both
	# exist so the light theme is reproducible by name, and so the v0.8.5
	# recapture can use them instead of a scratch driver.
	"light-workspace": {"size": Vector2i(1280, 760), "panes": 4,
		"settings": {"cfg_appearance_mode": 1}},
	# The light chrome on Appearance, scrolled to the scheme rows the caption
	# names; at the default size they used to sit below the card's fold.
	"light-settings": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings", "tab": "Appearance",
		"scroll_to": "DarkschemePicker", "settings": {"cfg_appearance_mode": 1}},
	# The terminal's own colour scheme, dark and light. The chrome stays its
	# own palette: the two are independent, and these two states prove the
	# pairs land on the grid (gruvbox's `#282828` ground, solarized-light's
	# `#fdf6e3`) without touching the chrome tokens.
	"scheme-pair": {"size": Vector2i(1280, 760), "panes": 2,
		"settings": {"cfg_scheme_dark": "res://schemes/gruvbox-dark.json",
			"cfg_appearance_mode": 0}},
	"scheme-pair-light": {"size": Vector2i(1280, 760), "panes": 2,
		"settings": {"cfg_scheme_light": "res://schemes/solarized-light.json",
			"cfg_appearance_mode": 1}},
	# The search strip at the pane's top edge with a match count and the two
	# step controls. Filler output comes first so the strip's two rows do not
	# hide the matches themselves; three `alpha` lines then sit in view
	# (`-c` means no echoed command line, so the count is exactly three).
	# Row *Search, toasts and appearance swatches*.
	"search": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "terminal", "attachment_id": "capture-search",
				"shell_args": ["-c",
					'for i in 1 2 3 4 5 6 7 8; do echo "output line $i"; done; '
					+ 'printf "alpha one\\nalpha two\\nbeta three\\nalpha four\\n"; sleep 600']}},
	], "open": "search", "query": "alpha"},
	# The same strip in its History scope: FTS5 hits from this pane's own stored
	# scrollback, the scope reached with a real click on the toggle, and the
	# keyboard cursor on the first hit (Down). Row *The history search results
	# are mouse-only*.
	"search-history": {"size": Vector2i(1280, 760), "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "terminal", "attachment_id": "capture-search-history",
				"shell_args": ["-c",
					'for i in 1 2 3 4 5 6 7 8; do echo "output line $i"; done; '
					+ 'printf "alpha one\\nalpha two\\nbeta three\\nalpha four\\n"; sleep 600']}},
	], "open": "search-history", "query": "alpha"},
	# Row *The small chrome state changes still snap*: two chrome ramps pinned
	# mid-way, one pane's search strip and the divider's hover band. The left
	# tile is the search tile; the two half-width tiles give the divider.
	"small-chrome": {"size": Vector2i(1280, 760), "settings": {"cfg_motion": 1},
		"tiles": [
			{"col": 0, "row": 0, "cspan": 30, "rspan": 60, "settings": {
				"type": "terminal", "attachment_id": "capture-small-chrome",
				"shell_args": ["-c",
					'printf "alpha one\\nalpha two\\nbeta three\\nalpha four\\n"; sleep 600']}},
			{"col": 30, "row": 0, "cspan": 30, "rspan": 60, "settings": {
				"type": "terminal", "attachment_id": "capture-small-chrome-right",
				"shell_args": ["-c", "sleep 600"]}}],
		"open": "search", "query": "alpha",
		"search_reveal": 0.5, "divider_hover": 0.5},
	"workspace-1280x760": {"size": Vector2i(1280, 760), "panes": 4},
	# Eight tiles is the memory/repaint budget's many-pane case; 4x2 keeps each
	# terminal wide enough to settle with a prompt.
	"eight-panes": {"size": DEFAULT_SIZE, "panes": 8,
		"grid_cols": 4, "grid_rows": 2},
	# The window's own title bar: `apply_mode` hides it in the default decorated
	# mode, so without this state neither the focus audit nor an image can see
	# the three controls at all.
	"window-chrome-borderless": {"size": DEFAULT_SIZE, "panes": 1,
		"settings": {"cfg_window_mode": 1}},
	# The whole-canvas opacity veil. The viewport PNG carries the veil's alpha on
	# Compatibility; Forward+ captures the viewport as RGB, so the desktop grab
	# (scripts/screenshot-gpty) is the visual check there while the GL alpha and
	# test_window_chrome's veil assertions own the feature.
	"window-opacity": {"size": Vector2i(1280, 760), "panes": 1,
		"settings": {"cfg_window_opacity": 60}},
	# The two view panes' own toolbars. `pane-empty-states` seeds both empty,
	# where the toolbars are hidden, so these two states carry real content -
	# the audit cannot see a control that is not on screen.
	"code-viewer-content": {"size": DEFAULT_SIZE, "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "code_viewer", "attachment_id": "capture-code-content",
				"file_path": VIEWER_FIXTURE, "view_mode": "rendered"}}]},
	"cli-view-content": {"size": DEFAULT_SIZE, "tiles": [
		{"col": 0, "row": 0, "cspan": 60, "rspan": 60,
			"settings": {"type": "cli_view", "attachment_id": "capture-cli-content",
				"command": "/bin/sh", "shell_args": ["-c", "printf 'ready\\n'"]}}]},
	# The small-window row. Four tiles named with titles wider than their own
	# tile, so a title that ran under its three controls would show here: the
	# OSC title is set by the child itself, which is the one part of the title
	# this capture can make independent of the developer's shell.
	"window-800x500": {"size": Vector2i(800, 500), "tiles": [
		{"col": 0, "row": 0, "cspan": 30, "rspan": 30, "settings": {
			"type": "terminal", "attachment_id": "capture-small-1",
			"shell_args": ["-c", "printf '\\033]0;%s\\007' 'cachyos: ~/Projects/godot-pty/gpty'; sleep 600"]}},
		{"col": 30, "row": 0, "cspan": 30, "rspan": 30, "settings": {
			"type": "terminal", "attachment_id": "capture-small-2",
			"shell_args": ["-c", "printf '\\033]0;%s\\007' 'a second title long enough to overrun'; sleep 600"]}},
		{"col": 0, "row": 30, "cspan": 30, "rspan": 30, "settings": {
			"type": "terminal", "attachment_id": "capture-small-3",
			"shell_args": ["-c", "printf '\\033]0;%s\\007' 'vim ~/Projects/godot-pty/gpty/AGENTS.md'; sleep 600"]}},
		{"col": 30, "row": 30, "cspan": 30, "rspan": 30, "settings": {
			"type": "terminal", "attachment_id": "capture-small-4",
			"shell_args": ["-c", "printf '\\033]0;%s\\007' 'cargo test --workspace'; sleep 600"]}},
	]},
	"window-560x340": {"size": Vector2i(560, 340), "panes": 4},
	# The adapt-or-clip row's own surface: the Settings card in a small window,
	# with a pane behind it so the card, a title and the sidebar share a frame.
	"settings-800x500": {"size": Vector2i(800, 500), "panes": 1, "open": "settings"},
	"settings-560x340": {"size": Vector2i(560, 340), "panes": 1, "open": "settings"},
	# Window opacity at the layout floor: System is the default tab, and the
	# Window opacity row sits below the fold at 560x340. Row *Close the loop:
	# recapture the assessment on the 0.8.5 build*.
	"settings-opacity-560x340": {"size": Vector2i(560, 340), "panes": 1,
		"open": "settings", "scroll_to": "WindowOpacityOpt"},
	# The surfaces the October 2026 audit did not reach. Each seeds the real
	# content the surface needs (the bundled vault, a wiki tile, an untrusted
	# spawn plan) instead of a mock, so the capture shows the shipped UI.
	"wiki-list": {"size": DEFAULT_SIZE, "tiles": [WIKI_LIST_TILE]},
	"wiki-vault": {"size": DEFAULT_SIZE, "tiles": [WIKI_TILE]},
	"wiki-graph": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"orbit": true,
	},
	# The same surface in the planar fallback: proves the picker reaches the 2D
	# canvas and that the arrangement is presentable in both models.
	"wiki-graph-planar": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "2d",
	},
	# The explicit orbital map: auto also picks it on a hardware adapter, so this
	# state is the explicit-mode proof (and the one a software rasterizer can still
	# reach through the picker). Motion is off so the dust field is frozen and the
	# capture repeats; the map, labels and links stay as drawn.
	"wiki-graph-orbital": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "3d", "orbit": true, "settings": {"cfg_motion": 0},
	},
	# The GUI-192 render-scale gate: the same orbital map at the Performance
	# section's 75 % and 50 % graph-scale presets. Compared with
	# `wiki-graph-orbital` (the 100 % reference) at identical coordinates, these
	# crops decide whether Bilinear visibly softens the thin rings and link
	# edges enough to justify an FSR upscale row.
	"v089-graph-scale-75": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "3d", "orbit": true,
		"settings": {"cfg_motion": 0, "cfg_graph_scale": 75},
	},
	"v089-graph-scale-50": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "3d", "orbit": true,
		"settings": {"cfg_motion": 0, "cfg_graph_scale": 50},
	},
	# The same gate on the Planetary theme: lit spheres with planet rings are
	# the thin geometry the row names. The crops compare against
	# `wiki-graph-planetary` at 100 %.
	"v089-graph-planetary-75": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "3d", "graph_theme": "planetary", "orbit": true,
		"settings": {"cfg_motion": 0, "cfg_graph_scale": 75},
	},
	"v089-graph-planetary-50": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "3d", "graph_theme": "planetary", "orbit": true,
		"settings": {"cfg_motion": 0, "cfg_graph_scale": 50},
	},
	# The shipped GUI-192 choice: the Planetary map at 75 % with the FSR
	# upscale, the sibling of `v089-graph-planetary-75` for the row's capture.
	"v089-graph-upscale": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "3d", "graph_theme": "planetary", "orbit": true,
		"settings": {"cfg_motion": 0, "cfg_graph_scale": 75, "cfg_graph_upscale": "fsr"},
	},
	# The perspective dolly: an orbit plus two depth steps so the near layers are
	# visibly larger than the far ones. Motion off repeats the dust.
	"wiki-graph-depth": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "3d", "orbit": true, "depth": 2.5,
		"settings": {"cfg_motion": 0},
	},
	# The Planetary theme on both presentations, and its light set. The orbital
	# capture is the row's evidence; the flat and light states prove the table
	# reaches every presentation without a second implementation.
	"wiki-graph-planetary": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "3d", "graph_theme": "planetary", "orbit": true,
		"settings": {"cfg_motion": 0},
	},
	"wiki-graph-planetary-planar": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "2d", "graph_theme": "planetary",
	},
	"light-wiki-graph-planetary": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "3d", "graph_theme": "planetary", "orbit": true,
		"settings": {"cfg_appearance_mode": 1, "cfg_motion": 0},
	},
	# The orbital map on the light chrome: the halos switch to alpha blending
	# and the world glow is off (a white ground cannot bloom); motion is off for
	# the same deterministic dust.
	"light-wiki-graph": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"orbit": true, "settings": {"cfg_appearance_mode": 1, "cfg_motion": 0},
	},
	"light-wiki-graph-planar": {
		"size": DEFAULT_SIZE, "tiles": [WIKI_GRAPH_TILE], "open": "wiki-graph",
		"graph_mode": "2d", "settings": {"cfg_appearance_mode": 1},
	},
	# The selected node's ring is the subject (`select_node`): the engine picks
	# `panel_selected`/`titlebar_selected` from the node's own `selected`.
	"concept-editor": {"size": DEFAULT_SIZE, "panes": 1, "open": "concept-editor",
		"select_node": 0},
	# The divider grab band: a 12 px handle centred on the line between two
	# panes, highlighted on hover (row *Resizing a pane is smooth*). The pointer
	# is left on the band, so this state must not be parked.
	"resize-hover": {"size": DEFAULT_SIZE, "tiles": RESIZE_TILES,
		"open": "resize-hover", "keep_pointer": true},
	# The same divider mid-drag, button still down: the grown pane's text has
	# reflowed and the margin beside it is the terminal's own background.
	"resize-drag": {"size": DEFAULT_SIZE, "tiles": RESIZE_TILES,
		"open": "resize-drag", "keep_pointer": true},
	# The divider drag badge (GUI-206): the split a drag is about to commit,
	# staged at the half-way line with the left pane's fitted grid.
	"divider-drag": {"size": DEFAULT_SIZE, "tiles": RESIZE_TILES,
		"divider_drag": 50},
	# The Commands tab with two seeded commands: the list, the Insert/Run hint
	# each row carries, and the eight-tab bar that has to hold it. The entries
	# are written through the store's own API, so the image cannot show a state
	# the app cannot reach.
	"commands": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings", "tab": "Commands",
		"commands": COMMAND_FIXTURE},
	# The same commands in the palette, filtered to their own words: the section
	# heading, the Insert/Run hints and the row order are the half of this
	# feature the Settings tab cannot show, and the unfiltered list would put
	# them below the fold.
	"palette-commands": {"size": DEFAULT_SIZE, "panes": 1, "open": "palette",
		"query": "saved", "commands": COMMAND_FIXTURE},
	# The Settings > Shortcuts table (row *Discoverability: pane names,
	# shortcuts and the window-mode control*).
	"shortcuts": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings", "tab": "Shortcuts"},
	# The About tab's documentation viewer on its home page: both versions on
	# one row, the Back/Forward pair disabled at the root, and the bundled
	# README rendered by the shared Markdown view (row *The README and every
	# document it links are readable inside Settings*).
	"settings-about": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings", "tab": "About"},
	# The first heading with a fenced block under it, in both palettes (row *The
	# About capture stops at the README intro and never shows a code fence*).
	# `doc_fragment` is the heading's *rendered* text: MarkdownView scrolls by
	# the line it draws, so the Markdown `###` is not part of the needle.
	"settings-about-fence": {"size": DEFAULT_SIZE, "panes": 1,
		"open": "settings", "tab": "About", "doc_fragment": "Nightly builds"},
	"settings-about-fence-light": {"size": DEFAULT_SIZE, "panes": 1,
		"open": "settings", "tab": "About", "doc_fragment": "Nightly builds",
		"settings": {"cfg_appearance_mode": 1}},
	# The sidebar's section Help popup: the Add Pane glyph table, opened through
	# the section's own Help button (same row).
	"pane-help": {"size": DEFAULT_SIZE, "panes": 1, "open": "help"},
	"plugin-review": {"size": DEFAULT_SIZE, "panes": 1, "open": "plugin-review"},
	# The Save Profile form, whose command fields are the measured clipping
	# defect (69 px against `/bin/bash`'s 75). Two panes, so the form shows
	# the field widths it is judged on.
	"save-profile": {"size": DEFAULT_SIZE, "panes": 2, "open": "save-profile"},
	# `approve_seeded_plans: false`: the Workspace Trust dialog is this state's
	# subject, so its plan must stay unapproved - see the staging block.
	"workspace-trust": {"size": DEFAULT_SIZE, "tiles": [UNTRUSTED_TILE], "open": "workspace-trust",
		"approve_seeded_plans": false},
	# The running-work confirm at 800x500, the size where the card used to grow
	# past the window and put "Close anyway" below the bottom edge (row *A dialog
	# can grow past the window it opens in*). Four panes, each given a foreground
	# command through the real input path (a `-c` child runs in the shell's own
	# process group, which the foreground-job test correctly reads as no job), and
	# the close goes through the real action, so `_ask_running_then` builds the
	# card: the list of names it wraps is what made it tall.
	"running-work": {"size": Vector2i(800, 500), "open": "running-work", "tiles": [
		{"col": 0, "row": 0, "cspan": 30, "rspan": 30,
			"settings": {"type": "terminal", "attachment_id": "capture-work-1"}},
		{"col": 30, "row": 0, "cspan": 30, "rspan": 30,
			"settings": {"type": "terminal", "attachment_id": "capture-work-2"}},
		{"col": 0, "row": 30, "cspan": 30, "rspan": 30,
			"settings": {"type": "terminal", "attachment_id": "capture-work-3"}},
		{"col": 30, "row": 30, "cspan": 30, "rspan": 30,
			"settings": {"type": "terminal", "attachment_id": "capture-work-4"}},
	]},
	# The restart consent card (GUI-190): one busy pane staged through
	# `WorkspaceCloseGuard.stage_restart_dialog` - the real `_ask_running_then`
	# grammar answering "Restart anyway", with nothing spawned or quit behind
	# it. The row's capture; GUI-199 recaptures it at the release build.
	"restart-dialog": {"size": DEFAULT_SIZE, "panes": 1, "open": "restart-dialog",
		"cwd": "/"},
	# The four visible agent states side by side. The point of the state is the
	# glyph: `failed` (an X-circle) and `needs-attention` (a warning triangle)
	# differ in shape, so the distinction survives a protan/deutan view, a
	# monochrome screenshot and a greyscale print - red versus amber does not.
	"agent-badges": {
		"size": Vector2i(1280, 420),
		"agent_states": ["working", "completed", "failed", "needs-attention"],
		"settings": {"cfg_agent_aura": false},
		"tiles": [
			{"col": 0, "row": 0, "cspan": 15, "rspan": 60,
				"settings": {"type": "terminal", "attachment_id": "capture-badge-working"}},
			{"col": 15, "row": 0, "cspan": 15, "rspan": 60,
				"settings": {"type": "terminal", "attachment_id": "capture-badge-completed"}},
			{"col": 30, "row": 0, "cspan": 15, "rspan": 60,
				"settings": {"type": "terminal", "attachment_id": "capture-badge-failed"}},
			{"col": 45, "row": 0, "cspan": 15, "rspan": 60,
				"settings": {"type": "terminal", "attachment_id": "capture-badge-attention"}},
		],
	},
	# The same four states on a light title bar that is not a palette token:
	# the plate is the graded backdrop, so the tint does not depend on the bar.
	# v0.8.8's release images: the state names are stable for the release
	# page, so a later v0.8.9 recapture does not rewrite these rows' evidence.
	# The look the Aurora preset once wrote, applied directly: backdrop
	# Gradient, aurora at Subtle, motion Subtle, graph theme planetary. The
	# preset left the row in the 0.8.8 polish; the combination stays reachable
	# through the pickers below and this frame stays deterministic (no click
	# mid-transition). The presets sit at the top of Appearance, so no
	# `scroll_to` is needed; `preview_effect` pins the preview's sample the
	# way `settings-preview-effect` does - the card's open preview otherwise
	# breathes at the aurora's 30 Hz and the state is not deterministic.
	"v088-settings-atmosphere": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "Appearance",
		"settings": {"cfg_backdrop": 1, "cfg_effect": "aurora",
			"cfg_effect_intensity": 1, "cfg_motion": 1,
			"cfg_wiki_graph_theme": "planetary"},
		"preview_effect": true},
	"v088-titlebar-workspace": {"size": DEFAULT_SIZE, "panes": 4,
		"settings": {"cfg_window_mode": 1}},
	"v088-pane-settings": {"size": DEFAULT_SIZE, "panes": 1,
		"open": "pane-settings", "cwd": "/"},
	"v088-shortcuts": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "Shortcuts"},
	# GUI-189's release frame: the Performance section from the preset through
	# the power block. `scroll_to` lands on V-Sync so the graph rows above and
	# the low-processor rows below bracket the frame.
	"v089-performance": {"size": DEFAULT_SIZE, "panes": 1, "open": "settings",
		"tab": "Performance", "scroll_to": "VsyncOpt", "cwd": "/"},
	# GUI-191's frame: the power block whole - low-processor master, sleep
	# child and hint, the unfocused cap row and the status-bar switch.
	"v089-performance-power": {"size": Vector2i(1280, 720), "panes": 1, "open": "settings",
		"tab": "Performance", "scroll_to": "UnfocusedFpsOpt", "cwd": "/"},
	"v088-badge-contrast": {
		"size": Vector2i(1280, 420),
		"agent_states": ["working", "completed", "failed", "needs-attention"],
		"settings": {"cfg_title_bar_bg": Color("d6d7dd"), "cfg_agent_aura": false},
		"tiles": [
			{"col": 0, "row": 0, "cspan": 15, "rspan": 60,
				"settings": {"type": "terminal", "attachment_id": "capture-badge-working"}},
			{"col": 15, "row": 0, "cspan": 15, "rspan": 60,
				"settings": {"type": "terminal", "attachment_id": "capture-badge-completed"}},
			{"col": 30, "row": 0, "cspan": 15, "rspan": 60,
				"settings": {"type": "terminal", "attachment_id": "capture-badge-failed"}},
			{"col": 45, "row": 0, "cspan": 15, "rspan": 60,
				"settings": {"type": "terminal", "attachment_id": "capture-badge-attention"}},
		],
	},
	"v089-brand-contrast": {
		# GUI-220's evidence frame: a user-light bar under dark chrome. The
		# window bar carries the wordmark and pill over it and the four pane
		# bars their titles; every ink is derived, none is the theme fallback.
		"size": DEFAULT_SIZE, "panes": 4,
		"settings": {"cfg_window_mode": 1, "cfg_title_bar_bg": Color("d6d7dd")},
	},
	"v0810-sidebar-contrast": {
		# GUI-233's evidence frame: a user-light sidebar under dark chrome.
		# The headings, the Add Pane glyph grid, the row action glyphs and the
		# icon rail derive their ink from the sidebar colour; plated rows keep
		# their themed surface.
		"size": DEFAULT_SIZE, "panes": 4,
		"settings": {"cfg_sidebar_bg": Color("d6d7dd")},
	},
	# GUI-202's agent aura: a synthetic badge state and a pinned phase on one
	# pane, with the focus border pinned off so only the aura owns the frame.
	"agent-aura-working": {"size": Vector2i(1280, 760), "panes": 1,
		"agent_states": ["working"], "agent_aura_phase": 0.5,
		"settings": {"cfg_agent_aura": true}},
	"agent-aura-attention": {"size": Vector2i(1280, 760), "panes": 1,
		"agent_states": ["needs-attention"], "agent_aura_phase": 0.2083,
		"settings": {"cfg_agent_aura": true}},
	# GUI-203's three frames: a live turn with the capped chip row (nine calls:
	# eight chips + "+1"), a live turn card pinned mid-arrival, and the
	# Inspector's Thinking card over a real mock turn.
	"reasoning-tools": {"size": Vector2i(1280, 760),
		"settings": {"cfg_motion": 1},
		"tiles": [{"col": 0, "row": 0, "cspan": PaneTypes.GRID, "rspan": PaneTypes.GRID,
			"settings": {"type": "reasoning", "attachment_id": "capture-reasoning-tools"}}],
		"reasoning_events": [
			{"name": "agent.started"},
			{"name": "thinking.delta",
				"text": "Reading the failing test and the implementation it exercises before changing anything."},
			{"name": "tool.call", "tool_call_id": "call-1", "tool_name": "read"},
			{"name": "tool.finished", "tool_call_id": "call-1", "tool_name": "read", "is_error": false},
			{"name": "tool.call", "tool_call_id": "call-2", "tool_name": "grep"},
			{"name": "tool.finished", "tool_call_id": "call-2", "tool_name": "grep", "is_error": false},
			{"name": "tool.call", "tool_call_id": "call-3", "tool_name": "bash"},
			{"name": "tool.finished", "tool_call_id": "call-3", "tool_name": "bash", "is_error": true},
			{"name": "tool.call", "tool_call_id": "call-4", "tool_name": "edit"},
			{"name": "tool.call", "tool_call_id": "call-5", "tool_name": "write"},
			{"name": "tool.call", "tool_call_id": "call-6", "tool_name": "read"},
			{"name": "tool.call", "tool_call_id": "call-7", "tool_name": "grep"},
			{"name": "tool.call", "tool_call_id": "call-8", "tool_name": "bash"},
			{"name": "tool.call", "tool_call_id": "call-9", "tool_name": "edit"},
		],
		"reasoning_arrival": 1.0},
	"reasoning-turn-live": {"size": Vector2i(1280, 760),
		"settings": {"cfg_motion": 1},
		"tiles": [{"col": 0, "row": 0, "cspan": PaneTypes.GRID, "rspan": PaneTypes.GRID,
			"settings": {"type": "reasoning", "attachment_id": "capture-reasoning-turn-live"}}],
		"reasoning_events": [
			{"name": "agent.started"},
			{"name": "thinking.delta",
				"text": "Tracing the event path from the terminal through the dispatcher into the live turn card."},
		],
		"reasoning_arrival": 0.5},
	"inspector-thinking": {"size": Vector2i(1280, 760),
		"settings": {"cfg_motion": 1},
		"tiles": [{"col": 0, "row": 0, "cspan": PaneTypes.GRID, "rspan": PaneTypes.GRID,
			"settings": {"type": "inspector", "attachment_id": "capture-inspector-thinking",
				"backend": "mock"}}],
		"inspector_prompt": "error: connection refused at port 4430, retry count 3",
		"inspector_arrival": 1.0},
	# GUI-205: a workspace switch captured mid-arrival (Subtle motion, incoming
	# grid pinned at 50 %). Two workspaces make the switch a real view change,
	# each with a terminal printing its own line.
	"workspace-arrival": {"size": Vector2i(1280, 760),
		"settings": {"cfg_motion": 1},
		"workspaces": [
			{"name": "Workspace 1", "tiles": [{"col": 0, "row": 0,
				"cspan": PaneTypes.GRID, "rspan": PaneTypes.GRID,
				"settings": {"type": "terminal", "attachment_id": "capture-workspace-one",
					"shell_args": ["-c", "printf 'workspace one\\n'; sleep 600"]}}]},
			{"name": "Workspace 2", "tiles": [{"col": 0, "row": 0,
				"cspan": PaneTypes.GRID, "rspan": PaneTypes.GRID,
				"settings": {"type": "terminal", "attachment_id": "capture-workspace-two",
					"shell_args": ["-c", "printf 'workspace two\\n'; sleep 600"]}}]},
		],
		"workspace_arrival": 0.5,
		"open": "workspace-arrival"},
}
## Two side-by-side terminals with one divider between them: the resize states
## only need one line to grab, and each pane prints a line so the drag capture
## shows text in the grown pane rather than an empty prompt. `sleep 600` keeps
## the shells alive while the capture settles.
const RESIZE_TILES := [
	{"col": 0, "row": 0, "cspan": 30, "rspan": 60,
		"settings": {"type": "terminal", "attachment_id": "capture-resize-left",
			"shell_args": ["-c", "printf 'left pane\\n'; sleep 600"]}},
	{"col": 30, "row": 0, "cspan": 30, "rspan": 60,
		"settings": {"type": "terminal", "attachment_id": "capture-resize-right",
			"shell_args": ["-c", "printf 'right pane\\n'; sleep 600"]}},
]
## The bundled wiki is a real vault (notes on disk, indexed by the Rust side),
## so the Wiki and link-graph states need no fixture of their own.
## A saved note: the note-editor surface (Notes + Graph).
const WIKI_TILE := {
	"col": 0, "row": 0, "cspan": 60, "rspan": 60,
	"settings": {
		"type": "wiki", "attachment_id": "capture-wiki",
		"vault_path": "@knowledge", "view_mode": "split",
		"open_note": "index.md",
	},
}
## A saved list view: the note-list surface (Graph + New + Search).
const WIKI_LIST_TILE := {
	"col": 0, "row": 0, "cspan": 60, "rspan": 60,
	"settings": {
		"type": "wiki", "attachment_id": "capture-wiki-list",
		"vault_path": "@knowledge", "view_mode": "split",
		"graph": false,
	},
}
## No saved view: the new-pane default, the orbital/planar graph surface
## (Notes + Planar/Orbital + Arrows + Relayout, or Orbit on the orbital map).
const WIKI_GRAPH_TILE := {
	"col": 0, "row": 0, "cspan": 60, "rspan": 60,
	"settings": {
		"type": "wiki", "attachment_id": "capture-wiki-graph",
		"vault_path": "@knowledge", "view_mode": "split",
	},
}
## A saved tile whose program differs from the configured default: the restore
## gate must ask before it spawns anything. The dialog is the surface; the
## tile is never restored in a capture.
const UNTRUSTED_TILE := {
	"col": 0, "row": 0, "cspan": 60, "rspan": 60,
	"settings": {
		"type": "terminal", "attachment_id": "capture-untrusted",
		"pane_name": "Untrusted Terminal", "command": "/bin/sh",
	},
}
## A Markdown fixture written into the sandbox before the scene exists. A const
## state cannot compute a path and `TextRead` refuses a `res://` scheme, so a
## tile names this token and `_seed_workspace` substitutes the written path.
const VIEWER_FIXTURE := "@viewer-fixture"
## A committed audio fixture (the media crate's flac) for the audio-only media
## state; resolved to an absolute path the media backend accepts.
const AUDIO_FIXTURE := "@audio-fixture"
## How long a signature must stay unchanged before the state counts as settled.
const SETTLE_MS := 250
## Upper bound on waiting for a state to settle, so a stuck pane fails the run
## instead of hanging it.
const SETTLE_TIMEOUT_MS := 20000
## Upper bound on draining the toast queue. The queue serializes now, so the
## drain costs the sum of its messages rather than the longest: eight 8 s errors
## is the cap `ToastOverlay.MAX_QUEUE` sets.
const TOAST_TIMEOUT_MS := 70000

var _workspace: Control = null
## Autoloads are not compile-time identifiers for a `-s` script (measured:
## `Identifier not found: SettingsManager`), so they are resolved as nodes.
var _settings: Node = null
var _store: Node = null
## Every SubViewport-backed view a state pinned for its photo; unpinned right
## after the image read so no run leaves a capture pin latched (GUI-222,
## GUI-236). The wiki pane's orbital map and the Settings preview's embedded
## sample are both VaultGraph3D, so the tree walk covers both.
var _pinned_graphs: Array = []
## Set by `_fail` and checked after every staging call and await in `_run`:
## `quit(2)` is honoured at the next suspension point, so without the checks
## the synchronous work in between - further pins, perturbation, the capture -
## would still run (BUILD-185).
var _failed := false


func _initialize() -> void:
	var args := _parse_args(OS.get_cmdline_user_args())
	if args.has("error"):
		_fail(str(args["error"]))
		return
	if args.get("list", false):
		for state_name in STATES:
			print(state_name)
		quit(0)
		return
	if args.has("compare"):
		var pair: Array = args["compare"]
		quit(_compare(str(pair[0]), str(pair[1])))
		return

	var state_name := str(args.get("state", ""))
	if not STATES.has(state_name):
		_fail("--state %s is not a known state; --list prints them" % state_name)
		return
	var sandbox := OS.get_environment("GPTY_TEST_USER_DIR")
	if not BasePersistenceManager.is_real_absolute_path(sandbox):
		_fail(
			"GPTY_TEST_USER_DIR must name an absolute directory (got %s). "
			% sandbox
			+ "Run scripts/ui-capture, which owns the private sandbox; staging "
			+ "writes through WorkspaceStore and the app binds its control socket.")
		return
	if not args.has("out") and not args.get("hold", false) \
			and not args.get("audit_focus", false) \
			and not args.get("audit_accessibility", false) \
			and not args.get("audit_layout", false) \
			and not args.get("audit_labels", false):
		_fail(
			"--out <dir> is required unless --hold, --audit-focus, "
			+ "--audit-accessibility, --audit-layout or --audit-labels is given")
		return

	await _run(state_name, STATES[state_name], args)


func _run(state_name: String, state: Dictionary, args: Dictionary) -> void:
	var size: Vector2i = state["size"]
	# In-memory settings only: the sandbox already keeps the stores private,
	# and a capture may not rewrite the settings file it is capturing.
	_settings = root.get_node("SettingsManager")
	_store = root.get_node("WorkspaceStore")
	_settings.cfg_cursor_blink = false
	_settings.cfg_show_titlebar = true
	_settings.cfg_window_size = size
	_settings.cfg_check_updates = false
	# Before the scene exists: the workspace lays itself out against the
	# window's content scale on its first frame, so a scale applied later
	# would be a second layout rather than the one captured.
	_settings.cfg_ui_scale = int(state.get("ui_scale", 100))
	# A state may set any SettingsManager field through `settings`. The
	# appearance mode has to land before the scene exists, for the same reason
	# as the UI scale: the workspace builds its Theme on its first frame.
	for key in state.get("settings", {}):
		_settings.set(str(key), state["settings"][key])
	_settings.apply_ui_scale()
	_settings.apply_appearance()
	_seed_workspace(state)
	if _failed:
		return

	_workspace = load("res://scenes/main.tscn").instantiate()
	root.add_child(_workspace)
	await _settle_window(size)
	if _failed:
		return
	# The scale the window actually got. `ui-scale-125-800x500` exists to prove
	# the cap, and only a number can say which scale the image shows.
	print("ui_capture: window=%dx%d ui_scale requested=%d%% applied=%d%%" % [
		size.x, size.y, _settings.cfg_ui_scale,
		_settings.applied_ui_scale_percent()])
	# A seeded layout restores its panes unfocused; pin the active pane so the
	# status bar and the sidebar accent cannot depend on restore order. The
	# first-launch state keeps the app's own focus — that behaviour is audited.
	if int(state.get("panes", 0)) > 0 or not state.get("tiles", []).is_empty() \
			or not state.get("workspaces", []).is_empty():
		var bodies: Array = _workspace._session.pane_bodies(_workspace._session.active_workspace())
		if not bodies.is_empty():
			_workspace.activate_pane(bodies[0])
	await _settle()
	if _failed:
		return
	if not await _apply_state(state_name, state):
		return
	# `_apply_state` reports its own failures by returning false, but `_click`'s
	# null-control guard fails without telling it - the flag is the only record
	# that the run is already dead.
	if _failed:
		return
	_pin_empty_guide(state)
	_pin_arrivals(state)
	_pin_focus_sweep(state)
	_pin_backdrops(state)
	_pin_effects(state)
	if _failed:
		return
	await _pin_audio_scope(state)
	if _failed:
		return
	_pin_preview(state)
	if _failed:
		return
	_pin_views()
	_pin_width_tween(state)
	if _failed:
		return
	_pin_chrome(state)
	if _failed:
		return
	_pin_carets()

	if args.get("perturb", "") == state_name:
		_perturb(state_name)
		if _failed:
			return

	await _wait_toasts()
	if _failed:
		return
	await _settle()
	if _failed:
		return
	_workspace._status_bar.freeze_readouts()
	# Freeze last, then settle again: the pinned readout must not be the last
	# thing to change the pixels.
	await _settle()
	if _failed:
		return
	# A hover is the subject of `resize-hover`: parking the pointer would erase
	# exactly the state being captured.
	if not state.get("keep_pointer", false):
		_park_pointer()

	if args.get("audit_focus", false):
		# The keyboard half of the audit: this surface's reachability, printed
		# instead of captured. Same staged state, same sandbox.
		await _audit_focus(state_name)
		quit(0)
		return

	if args.get("audit_accessibility", false):
		# The accessible half of the audit: what a screen reader is offered by
		# this surface, printed instead of captured. Same staged state.
		await _audit_accessibility(state_name)
		quit(0)
		return

	if args.get("audit_layout", false):
		# The layout half of the audit: every settings row's own minimum
		# against the width it is offered. Its exit code is the verdict (the
		# focus and accessibility audits print and always quit 0; a geometry
		# regression has to fail a script). Same staged state.
		quit(await _audit_layout())
		return

	if args.get("audit_labels", false):
		# The visibility half of the audit (GUI-229): a capture proves the
		# pixels repeat, not that the widget is visible. Its exit code is the
		# verdict. Same staged state.
		quit(await _audit_labels())
		return

	if args.get("hold", false):
		_write_ready(str(args.get("ready", "")), state_name, size)
		if _failed:
			return
		print("ui_capture: ready state=%s size=%dx%d" % [state_name, size.x, size.y])
		while true:
			await process_frame
		return

	if args.get("unpinned_arrival", false):
		_start_unpinned_arrival()
		if _failed:
			return

	# A settings surface is not done staging until every visible label draws
	# its text (GUI-229): the sliver class passed the pixel-repeat gate for a
	# whole release, so the audit is a precondition of the capture itself, not
	# a separate run - the determinism and perturb legs get it for free.
	if str(state.get("open", "")) == "settings" and await _audit_labels() != 0:
		quit(1)
		return

	if await _capture(state_name, str(args.get("out", ""))):
		quit(0)
	else:
		quit(2)

## The three motion pins. The guide's typewriter is pinned at the state's
## fraction (1.0 completes it); an arrival is pinned on the first staged body,
## which leaves its neighbour as the settled comparator; the focus sweep is
## pinned on the active body. Untyped calls for the same reason as
## `_pin_effects` below.
func _pin_empty_guide(state: Dictionary) -> void:
	if _workspace._shortcut_guide != null and _workspace._empty_state.visible:
		_workspace._shortcut_guide.pin_animation(float(state.get("guide_reveal", 1.0)))

func _pin_arrivals(state: Dictionary) -> void:
	var progress := float(state.get("empty_arrival", -1.0))
	if progress < 0.0 or _workspace._tm.tiles.is_empty():
		return
	var body = _workspace._tm._find_body(_workspace._tm.tiles[0].wrapper)
	if body == null or not body.has_method("pin_arrival_at"):
		return
	var host = body.find_child("EmptyState", true, false)
	if host != null:
		body.pin_arrival_at(host, progress)

func _pin_focus_sweep(state: Dictionary) -> void:
	var alpha := float(state.get("focus_sweep", -1.0))
	var body = _workspace._tm.last_body
	if alpha >= 0.0:
		if body != null and body.has_method("pin_focus_sweep"):
			body.pin_focus_sweep(alpha)
		return
	# Every ordinary state shows the settled focus border on the focused pane;
	# the window's own desktop focus is external state (a background capture
	# run can be denied it), so pin each pane body's settled alpha. A state
	# whose own seam already pinned the border (the agent-aura states pin it
	# off) keeps its own frame.
	for tile in _workspace._tm.tiles:
		var pane = _workspace._tm._find_body(tile.wrapper)
		if pane == null or not pane.has_method("pin_focus_sweep"):
			continue
		if bool(pane.get("_focus_pinned")):
			continue
		pane.pin_focus_sweep(1.0 if pane.has_focus() else 0.0)

## Override the global backdrop per terminal, in tile order, for a comparison
## image. Untyped property checks for the same reason as `_pin_effects`.
func _pin_backdrops(state: Dictionary) -> void:
	var wanted: Array = state.get("backdrops", [])
	if wanted.is_empty():
		return
	var i := 0
	for tile in _workspace._tm.tiles:
		var body = _workspace._tm._find_body(tile.wrapper)
		if body == null or not ("backdrop" in body):
			continue
		body.backdrop = int(wanted[mini(i, wanted.size() - 1)])
		body._repaint_all()
		i += 1

## Freeze the effect clocks and pin a cue. Grain advances on a Timer and a cue
## is a tween, so either would differ between two runs. Untyped `has_method`
## calls only: this `-s` entry point compiles before autoloads exist, and naming
## `TerminalPane` pulls `PaneBody` -> `PaneCwdStore` in and the whole capture
## loads as bare Controls (see `_is_terminal`).
func _pin_effects(state: Dictionary) -> void:
	var cue = state.get("effects_cue", null)
	if cue != null and not (cue is Dictionary):
		_fail("effects_cue must be a {shape, tone} dictionary")
		return
	if cue is Dictionary and (str(cue.get("shape", "")) == ""
			or str(cue.get("tone", "")) == ""):
		_fail("effects_cue needs both shape and tone")
		return
	for tile in _workspace._tm.tiles:
		var body = _workspace._tm._find_body(tile.wrapper)
		if body == null or not body.has_method("pin_effects"):
			continue
		body.pin_effects()
		if cue is Dictionary and body.has_method("pin_effect_cue"):
			body.pin_effect_cue(str(cue.get("shape", "")), str(cue.get("tone", "")))

## The audio waveform is pinned, never decoded for the shot: the media pane is
## paused at zero (so the transport and time label are still) and the scope holds
## a fixed peak frame (GUI-204). A state that names `audio_scope` with no media
## pane, or whose media never reports a duration (a missing/unreadable fixture
## leaves the pane on its error card), fails the run instead of photographing it.
func _pin_audio_scope(state: Dictionary) -> void:
	if not state.get("audio_scope", false):
		return
	var pinned := false
	for tile in _workspace._tm.tiles:
		var body = _workspace._tm._find_body(tile.wrapper)
		if body == null or not body.has_method("pin_audio_scope"):
			continue
		# Pause first so a short fixture cannot finish mid-shot; the backend still
		# reports its duration while paused, so the time label settles to 0:00 / len.
		if not body._paused:
			body._toggle_pause()
		var ready := false
		for _i in 300:
			if not is_instance_valid(body):
				break
			if body._duration_us > 0:
				ready = true
				break
			await _wait_frames(1)
		if not ready:
			_fail("the audio-scope state's media never reported a duration")
			return
		# The backend can open after the first pause attempt; pause once it is
		# live (and restart-then-pause when a short clip already finished).
		for _try in 2:
			if body._paused:
				break
			body._toggle_pause()
		if not body._paused:
			_fail("the audio-scope state's media pane could not be paused")
			return
		body._seek_to(0)
		await _wait_frames(2)
		if not is_instance_valid(body):
			_fail("the audio-scope state's media pane went away while staging")
			return
		var peaks := PackedFloat32Array()
		peaks.resize(96)
		for b in 96:
			peaks[b] = 0.25 + 0.6 * absf(sin(float(b) * 0.35))
		body.pin_audio_scope(peaks)
		pinned = true
	if not pinned:
		_fail("the audio-scope state needs a media pane")

## Feed synthetic agent envelopes into the first Reasoning pane through its
## real `receive_agent_event` API, wait wall time for the coalesced Markdown
## render, then pin the turn's alpha-only arrival at the state's fraction.
## Untyped throughout: naming `UiMotion`/`MarkdownView` here compiles them
## before the autoloads exist (the `-s` entry-point trap).
func _stage_reasoning_state(state: Dictionary) -> bool:
	var body = null
	for tile in _workspace._tm.tiles:
		var candidate = _workspace._tm._find_body(tile.wrapper)
		if candidate != null and candidate.has_method("receive_agent_event"):
			body = candidate
			break
	if body == null:
		_fail("the state needs a Reasoning pane to receive events")
		return false
	for entry in state["reasoning_events"]:
		if not (entry is Dictionary):
			_fail("reasoning_events entries must be dictionaries")
			return false
		body.receive_agent_event({
			"omp_session_id": "capture",
			"event": (entry as Dictionary).duplicate(true),
		}, str(body.source_attachment_id))
	var view = null
	var fold = null
	var deadline := Time.get_ticks_msec() + 2000
	while Time.get_ticks_msec() < deadline:
		await process_frame
		fold = body._fold_at(0)
		if fold == null:
			continue
		view = fold.find_child("Display", true, false)
		if view != null and str(view.get_parsed_text()) != "":
			break
	if fold == null:
		_fail("the reasoning events produced no turn card")
		return false
	if view == null or str(view.get_parsed_text()) == "":
		_fail("the reasoning turn text never rendered")
		return false
	if state.has("reasoning_arrival"):
		if not fold.has_meta("gpty_arrival"):
			_fail("the Reasoning turn card has no arrival to pin")
			return false
		body.pin_arrival_at(fold, float(state["reasoning_arrival"]))
	return true

## Ask the Inspector pane one prompt through its real submit handler (the mock
## backend emits thinking, answer deltas and done), wait wall time for the
## answer and thinking text to finish rendering, then pin the answer arrival.
func _stage_inspector_state(state: Dictionary) -> bool:
	var body = null
	for tile in _workspace._tm.tiles:
		var candidate = _workspace._tm._find_body(tile.wrapper)
		if candidate != null and candidate.has_method("_on_prompt_submitted"):
			body = candidate
			break
	if body == null:
		_fail("the state needs an Inspector pane")
		return false
	body._on_prompt_submitted(str(state["inspector_prompt"]))
	var deadline := Time.get_ticks_msec() + 5000
	var done := false
	var thinking_ready := false
	while Time.get_ticks_msec() < deadline:
		await process_frame
		var status := str(body._status.text)
		if status.begins_with("Error"):
			break
		if status == "Done":
			done = true
		var thinking = body._thinking_display
		if thinking != null and str(thinking.get_parsed_text()) != "":
			thinking_ready = true
		if done and thinking_ready:
			break
	if not done:
		_fail("the mock Inspector turn did not reach Done (status: %s)" % str(body._status.text))
		return false
	if not thinking_ready:
		_fail("the Inspector thinking text never rendered")
		return false
	if state.has("inspector_arrival"):
		if not body._display.has_meta("gpty_arrival"):
			_fail("the Inspector answer has no arrival to pin")
			return false
		body.pin_arrival_at(body._display, float(state["inspector_arrival"]))
	return true

## The Settings rail mid-width-ramp (GUI-194): toggle the rail so the width
## tween starts, then freeze it at the state's fraction.
func _pin_width_tween(state: Dictionary) -> void:
	if not state.has("rail_width"):
		return
	var panel = _workspace._settings_panel
	if panel == null:
		_fail("the rail-width state needs the Settings card open")
		return
	panel._toggle_rail_mode()
	if not panel.pin_width_tween(float(state["rail_width"])):
		_fail("the rail-width state had no width ramp to pin")

## Freeze the Settings sample and/or the sidebar host for a reproducible state.
## A preview pin without an open Settings card is a state-table mistake, not a
## picture of anything, so it fails loudly.
func _pin_preview(state: Dictionary) -> void:
	var panel = _workspace._settings_panel
	if state.has("preview_motion"):
		var args: Array = state["preview_motion"]
		if panel == null or panel._preview == null:
			_fail("the preview_motion state did not open Settings")
			return
		var kind := str(args[0]) if not args.is_empty() else "create"
		var progress := float(args[1]) if args.size() > 1 else 0.45
		panel._preview.play_motion(kind)
		panel._preview.pin_motion(progress)
	if state.get("preview_effect", false):
		if panel == null or panel._preview == null:
			_fail("the preview_effect state did not open Settings")
			return
		panel._preview.play_effect()
		panel._preview.pin_effect()
	if state.get("sidebar_effect", false):
		_workspace._sidebar_coordinator.pin_effect()


## GUI-236: pin every visible SubViewport-backed view for the photo, not just
## the wiki pane's orbital map - the Settings preview embeds the same
## VaultGraph3D and its focus-out pause would leave that capture stale. The
## `has_method` walk keeps this `-s` entry point free of class references (see
## the file header) and reaches a view swapped in by any staging step.
func _pin_views() -> void:
	var stack: Array = [_workspace]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is CanvasItem and (node as CanvasItem).is_visible_in_tree() \
				and node.has_method("pin_view"):
			node.pin_view()
			_pinned_graphs.append(node)
		for child in node.get_children():
			stack.append(child)


## Pin the chrome ramps that are meant to be visible at their final frame, so a
## capture never depends on frame timing. A state that names a mid-ramp fraction
## (`search_reveal`, `divider_hover`) gets that frame instead. Untyped property
## reads and `has_method` calls only: this `-s` entry point compiles before
## autoloads exist, so naming `UiMotion` or `DividerHandles` here would compile
## them (and their `SettingsManager` reads) before the autoloads are registered.
func _pin_chrome(state: Dictionary) -> void:
	var reveal := float(state.get("search_reveal", 1.0))
	for tile in _workspace._tm.tiles:
		var body = _workspace._tm._find_body(tile.wrapper)
		if body == null or not body.has_method("pin_search_reveal"):
			continue
		if bool(body.get("_search_visible")):
			if not bool(body.pin_search_reveal(reveal)):
				_fail("the search strip is open without an arrival record")
				return
		if body.has_method("pin_scroll_indicator") \
				and float(body.get("_indicator_target")) > 0.0:
			body.pin_scroll_indicator(1.0)
	var layer = _workspace._grid.get_node_or_null("DividerHandles")
	if layer == null:
		return
	if state.has("divider_hover"):
		if layer._segments.is_empty():
			_fail("the state names a divider hover but the grid has no divider")
			return
		layer.pin_hover(0, float(state["divider_hover"]))
	elif layer._hovered >= 0:
		layer.pin_hover(layer._hovered, 1.0)
	if state.has("divider_drag"):
		if layer._segments.is_empty():
			_fail("the state names a divider drag but the grid has no divider")
			return
		var cr := Vector2i.ZERO
		var body = _workspace._tm._find_body(_workspace._tm.tiles[0].wrapper)
		if body != null and body.has_method("preview_grid_size"):
			cr = body.preview_grid_size(body.size)
		layer.pin_divider_drag(int(state["divider_drag"]), cr.x, cr.y)
	elif layer._drag_badge.visible:
		layer.pin_badge()


## GUI-222: a text field's caret blinks on the engine clock, and the terminal
## cursor pin (`cfg_cursor_blink`) does not reach a GUI field. Force every
## field's caret solid and displayed so the shot does not depend on the blink
## phase. `set` keeps the walk type-safe on this `-s` entry point.
func _pin_carets() -> void:
	var stack: Array = [_workspace]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is LineEdit or node is TextEdit:
			node.set("caret_blink", false)
			node.set("caret_force_displayed", true)
		for child in node.get_children():
			stack.append(child)


## Refuse a capture while a visible arrival is still moving. A short ramp that
## finishes before the shot is pixel-identical in two runs, so determinism
## alone cannot prove a ramp was pinned; the running tween is the evidence that
## this frame is a lucky one. The constant is read through a runtime `load` -
## naming `UiMotion` here would compile it before the autoloads exist (see
## `_pin_chrome`).
func _assert_arrivals_settled() -> bool:
	var motion: GDScript = load("res://scenes/ui/ui_motion.gd")
	if motion == null:
		_fail("cannot load UiMotion for the arrival check")
		return false
	var live: Array[String] = []
	_collect_live_arrivals(_workspace, motion.ARRIVAL_META, live)
	if live.is_empty():
		return true
	_fail("an arrival is still running at capture: %s - pin it in the state or _pin_chrome/_pin_arrivals" % ", ".join(live))
	return false

func _collect_live_arrivals(node: Node, meta: String, out: Array[String]) -> void:
	# A hidden ramp cannot change the image, so it is not a capture risk.
	if node is Control and node.is_visible_in_tree() and node.has_meta(meta):
		var record = node.get_meta(meta)
		if record is Dictionary:
			var tw = record.get("tween")
			if tw is Tween and (tw as Tween).is_running():
				out.append(_short_path(node))
	for child in node.get_children():
		_collect_live_arrivals(child, meta, out)


## Negative control for `_assert_arrivals_settled` (scripts/ui-capture-check):
## start the shipped arrival on a visible surface and do not pin it, so the
## capture must refuse. The 2 s duration is deliberate: a 120 ms ramp could
## finish in the frame before the check and let the control pass by luck.
func _start_unpinned_arrival() -> void:
	# UiMotion.FULL: the control must have a tween even if the state turned
	# motion off.
	_settings.cfg_motion = 2
	var motion: GDScript = load("res://scenes/ui/ui_motion.gd")
	if motion == null or _workspace._status_bar == null:
		_fail("the unpinned-arrival control cannot start (UiMotion or the status bar is missing)")
		return
	motion.arrive(_workspace._status_bar, 2000.0)


# ── Seeding ────────────────────────────────────────────────────────────

## Write the state's panes through the real store, exactly as a restore would
## find them. Tile settings go through `PaneTypes.sanitize_tile` at restore,
## so a state definition that drifts from the schema fails visibly instead of
## silently spawning something else.
func _seed_workspace(state: Dictionary) -> void:
	if state.has("commands"):
		# The real store API, in the order the state lists: the tab, the palette
		# and a later recapture all read the same file.
		var commands: Node = root.get_node("SavedCommandStore")
		for entry in state["commands"]:
			commands.add(str(entry.get("name", "")), str(entry.get("command", "")),
				bool(entry.get("run", false)))
	if state.has("workspaces"):
		var seeded: Array[Dictionary] = []
		var seeded_tiles: Array = []
		for raw_ws in state["workspaces"]:
			if not (raw_ws is Dictionary):
				continue
			var ws_tiles: Array = _resolve_seed_tiles(raw_ws.get("tiles", []))
			seeded.append({
				"name": str(raw_ws.get("name", "Workspace")),
				"cwd": str(raw_ws.get("cwd", state.get("cwd", ""))),
				"layout": ws_tiles,
			})
			seeded_tiles.append_array(ws_tiles)
		if seeded.is_empty():
			return
		_store.save(0, seeded)
		_approve_seed_plans(seeded_tiles, state)
		return
	var tiles: Array = []
	if state.has("tiles"):
		# A surface state names its exact tiles: the pane type and the settings
		# the real restore path sanitizes (a wiki's vault, an untrusted plan).
		tiles = state["tiles"]
	else:
		var panes := int(state.get("panes", 0))
		if panes <= 0:
			return
		var grid := PaneTypes.GRID
		if panes == 1:
			tiles.append(_tile(1, 0, 0, grid, grid))
		else:
			# The default 2x2 keeps every existing multi-pane state's image
			# unchanged; a state with another count names its grid.
			var cols := maxi(1, int(state.get("grid_cols", 2)))
			var rows := maxi(1, int(state.get("grid_rows", 2)))
			var cspan := maxi(1, grid / cols)
			var rspan := maxi(1, grid / rows)
			var index := 1
			for row in rows:
				for col in cols:
					tiles.append(_tile(index, col * cspan, row * rspan, cspan, rspan))
					index += 1
	if tiles.is_empty():
		return
	var resolved: Array = _resolve_seed_tiles(tiles)
	# A saved layout carries its panes' public ids; naming them here keeps the
	# Pane Settings capture free of a random `pane-…` handle.
	var workspaces: Array[Dictionary] = [
		{"name": "Workspace 1", "cwd": str(state.get("cwd", "")), "layout": resolved},
	]
	_store.save(0, workspaces)
	_approve_seed_plans(tiles, state)

## Resolve a seeded tile list's sandbox-local paths (the Markdown viewer
## fixture) without mutating the const state table.
func _resolve_seed_tiles(tiles: Array) -> Array:
	var resolved: Array = []
	for tile in tiles:
		if not (tile is Dictionary):
			continue
		var copy: Dictionary = (tile as Dictionary).duplicate(true)
		var tile_settings: Dictionary = copy.get("settings", {})
		if str(tile_settings.get("file_path", "")) == VIEWER_FIXTURE:
			tile_settings["file_path"] = _write_viewer_fixture()
			copy["settings"] = tile_settings
		if str(tile_settings.get("file_path", "")) == AUDIO_FIXTURE:
			tile_settings["file_path"] = _audio_fixture_path()
			copy["settings"] = tile_settings
		resolved.append(copy)
	return resolved

## The committed audio fixture's absolute path, checked readable before the
## media pane opens it: a missing asset fails the run instead of capturing the
## pane's error card.
func _audio_fixture_path() -> String:
	var path := ProjectSettings.globalize_path("res://").path_join(
		"../crates/gpty-media/tests/fixtures/flac.flac").simplify_path()
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		_fail("the audio fixture is not readable: %s" % path)
		return ""
	file.close()
	return path

## Approve the seeded tiles' spawn plans under a capture-owned name. A state may
## seed a tile that starts something other than the default shell (one prints
## its own PTY size); a trust dialog is not the state being captured unless
## `"approve_seeded_plans": false` opts out (workspace-trust).
func _approve_seed_plans(tiles: Array, state: Dictionary) -> void:
	if state.get("approve_seeded_plans", true) != true:
		return
	var plans: Array = []
	for td in tiles:
		if td is Dictionary:
			var key := PaneTypes.tile_plan_key(td)
			if key != "":
				plans.append(key)
	if not plans.is_empty():
		var trusted: Node = root.get_node("TrustedStore")
		trusted.approve_builtin("ui-capture", GptyTerminal.get_app_version(), plans)

func _tile(index: int, col: int, row: int, cspan: int, rspan: int) -> Dictionary:
	return {
		"col": col, "row": row, "cspan": cspan, "rspan": rspan,
		"settings": {"type": "terminal", "attachment_id": "capture-%d" % index},
	}

## The `VIEWER_FIXTURE` tile's document, written before the scene exists so the
## viewer restores its file the way a saved layout would. Returns the absolute
## path `TextRead` accepts (a `res://` path is refused by design).
func _write_viewer_fixture() -> String:
	var path := "user://ui-capture-viewer.md"
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_error("ui_capture: cannot write %s" % path)
		return ProjectSettings.globalize_path(path)
	f.store_string(
		"# Capture fixture\n\n"
		+ "A short Markdown document, so the viewer's toolbar sits over real "
		+ "content.\n\n"
		+ "| Column | Value |\n|---|---|\n| one | 1 |\n| two | 2 |\n")
	f.close()
	return ProjectSettings.globalize_path(path)

## `_chrome.restore_position()` runs deferred at launch and re-applies the
## saved window size through `DisplayServer`, which does not resize the root
## render target on every display server. The root viewport is the authority:
## set it, then wait until it reads back.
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


# ── The state's interaction ────────────────────────────────────────────

func _apply_state(state_name: String, state: Dictionary) -> bool:
	if state.has("agent_states"):
		if not await _apply_agent_states(state["agent_states"]):
			return false
	if state.has("agent_aura_phase"):
		if not _pin_agent_aura(float(state["agent_aura_phase"])):
			return false
	if state.has("reasoning_events"):
		if not await _stage_reasoning_state(state):
			return false
	if state.has("inspector_prompt"):
		if not await _stage_inspector_state(state):
			return false
	if state.has("fold"):
		for raw in state["fold"]:
			# By node name, not `Sidebar.SECTION_NAMES`: this script is a `-s`
			# SceneTree entry point, which compiles before autoloads exist, and a
			# static reference to `Sidebar` fails there (`SettingsManager` is not
			# an identifier yet).
			var toggle_name := str(raw).capitalize() + "FoldBtn"
			var toggle := _workspace._sidebar.find_child(toggle_name, true, false) as Button
			if toggle == null:
				_fail("the sidebar has no '%s' toggle" % toggle_name)
				return false
			await _click(toggle)
			await _wait_frames(2)
	match str(state.get("open", "")):
		"settings":
			# At a 340 px window the sidebar's column overflows, so the button
			# must be scrolled into the column before a real click can land on it.
			var settings_btn := _button_with_label(_workspace._sidebar, "Settings")
			var stack: ScrollContainer = _workspace._sidebar._content_scroll
			if stack != null and settings_btn != null:
				stack.ensure_control_visible(settings_btn)
				await _wait_frames(2)
			await _click(settings_btn)
			await _wait_frames(3)
			if _workspace._settings_panel == null or not _workspace._settings_panel.visible:
				_fail("clicking Settings did not open the Settings panel")
				return false
			# `"tab": "<name>"` opens the panel on that section instead of System.
			# The Appearance section is where the release's own controls live (the
			# appearance mode and the UI scale), so a capture of the theme that
			# cannot show them would be a picture of a card. The `true` puts the
			# focus ring on the selected rail row, matching the image.
			if state.has("tab"):
				var section_title := str(state["tab"])
				if not _workspace._settings_panel.show_section(section_title, true):
					_fail("the Settings panel has no '%s' section" % section_title)
					return false
				await _wait_frames(2)
				# `"scroll_to": "<node name>"` puts a section below the card's
				# fold at the top of the section: a control scrolled out of the
				# card is still real, and a capture that cannot reach it
				# proves nothing about it.
				if state.has("scroll_to"):
					var target := _workspace._settings_panel.find_child(
						str(state["scroll_to"]), true, false) as Control
					if target == null:
						_fail("the Settings panel has no '%s' control" % str(state["scroll_to"]))
						return false
					var sc: ScrollContainer = _workspace._settings_panel.section_scroll(section_title)
					if sc == null:
						_fail("the '%s' section has no scroll container" % section_title)
						return false
					# The target's own `position` is relative to its parent row
					# (a picker inside an HBox is at y=0), so scroll by its
					# global offset inside the scroller plus the current scroll:
					# that reaches a nested control and leaves a direct child
					# where the old `position.y` put it.
					var top := int(target.get_global_rect().position.y
						- sc.get_global_rect().position.y) + sc.scroll_vertical
					sc.scroll_vertical = max(top, 0)
					await _wait_frames(2)
				# `"doc_fragment": "<rendered heading>"` scrolls the About
				# viewer to a heading (which is how a code fence below the fold
				# gets an image). The viewer resolves it against the rendered
				# text, so the needle has no `###`.
				if state.has("doc_fragment"):
					# The viewer is reached untyped on purpose: `DocsViewer`
					# names the `ToastManager` autoload (directly, and through
					# `MarkdownView`'s `ExternalLink`), and an autoload-bearing
					# class compiled into this harness's dependency graph
					# breaks the script-mode load (the trap
					# `scripts/ui-capture --check` gates).
					var viewer = _workspace._settings_panel.find_child(
						"DocsViewer", true, false)
					if viewer == null:
						_fail("the About tab has no DocsViewer")
						return false
					viewer.ensure_loaded()
					# `DocsViewer.open` answers true for the page already on
					# screen even when the fragment misses, so the scroll
					# itself is the check.
					if not bool(viewer._view.scroll_to_heading(
							str(state["doc_fragment"]))):
						_fail("the bundled README has no '%s' heading"
							% str(state["doc_fragment"]))
						return false
					await _wait_frames(2)
		"sidebar-flyout":
			var flyout_id := str(state.get("flyout", ""))
			var flyout_names := {"workspaces": "Workspaces", "profiles": "Profiles",
				"panes": "Panes", "add_pane": "Add a pane"}
			if not flyout_names.has(flyout_id):
				_fail("the sidebar-flyout state names no known flyout")
				return false
			var flyout_name := str(flyout_names[flyout_id])
			var rail_btn := _button_with_accessible_name(_workspace._sidebar, flyout_name)
			if rail_btn == null:
				_fail("the icons rail has no '%s' button" % flyout_name)
				return false
			var rail: ScrollContainer = _workspace._sidebar._icon_rail
			if rail != null:
				rail.ensure_control_visible(rail_btn)
				await _wait_frames(2)
			await _click(rail_btn)
			await _wait_frames(3)
			var flyout: Control = _workspace._sidebar_coordinator._sidebar_flyout
			if flyout == null or not flyout.visible:
				_fail("clicking the %s icon did not open its flyout" % flyout_id)
				return false
		"file-dialog":
			var more_button := _button_with_accessible_name(_workspace._sidebar,
				"More workspace actions")
			if more_button == null:
				_fail("the sidebar has no workspace More button")
				return false
			await _click(more_button)
			await _wait_frames(2)
			var menu := _workspace.find_child("WorkspaceActionsMenu", true, false) as PopupMenu
			if menu == null:
				_fail("clicking the workspace More button did not open its menu")
				return false
			# Set Directory is item 1 (Rename Workspace is item 0); emitting the
			# press is what a click on the item sends (the modal dialogs use the
			# same seam).
			menu.index_pressed.emit(1)
			await _wait_frames(3)
			var picker := _visible_dialog(_workspace) as FileDialog
			if picker == null:
				_fail("the workspace menu's Set Directory did not open a picker")
				return false
			# A fixed directory: the picker opens in the sandbox's HOME, whose
			# per-run path made two captures differ in the path field. The root
			# listing is the same on both runs of one machine.
			picker.current_dir = "/"
			await _wait_frames(3)
		"help":
			var help_btn := _button_with_accessible_name(_workspace._sidebar, SectionHelp.NAME)
			if help_btn == null:
				_fail("the sidebar's Add Pane header has no Help button")
				return false
			await _click(help_btn)
			await _wait_frames(3)
			# The popup is parented to the sidebar's background rect (the sidebar
			# clips its content), so that is where the table lives.
			if _workspace._sidebar_bg.find_child(SectionHelp.TABLE_NAME, true, false) == null:
				_fail("clicking Help did not open the glyph table")
				return false
		"pane-settings":
			var wrapper: Control = _workspace._tm.tiles[0].wrapper
			var button := _button_with_tooltip(wrapper, "Pane settings")
			if button == null:
				_fail("the first pane has no Pane settings button")
				return false
			await _click(button)
			await _wait_frames(3)
			var panel: Control = _workspace._tm._pane_settings_panel
			if panel == null or not panel.visible:
				_fail("clicking Pane settings did not open the panel")
				return false
		"palette":
			await _press_key(KEY_P, true, true)
			await _wait_frames(3)
			if _workspace._palette == null or not _workspace._palette.visible:
				_fail("Ctrl+Shift+P did not open the command palette")
				return false
			# `"query": "<text>"` filters the list the way typing does, so a state
			# can show a section at the bottom of a long list without capturing
			# the list's top instead.
			if state.has("query"):
				var field: LineEdit = _workspace._palette._field
				field.text = str(state["query"])
				field.text_changed.emit(field.text)
				await _wait_frames(3)
		"search":
			var opened_live: bool = await _open_search(state_name, state, false)
			if not opened_live:
				return false
		"search-history":
			var opened_history: bool = await _open_search(state_name, state, true)
			if not opened_history:
				return false
		"wiki-graph":
			var wiki: Control = _workspace._tm.tiles[0].wrapper
			var list: ItemList = wiki.find_child("NoteList", true, false) as ItemList
			if list == null or list.item_count == 0:
				_fail("the bundled vault produced no notes for the wiki pane")
				return false
			var body = _workspace._tm._find_body(_workspace._tm.tiles[0].wrapper)
			if body == null:
				_fail("the wiki tile has no body")
				return false
			var wanted_mode := str(state.get("graph_mode", ""))
			if wanted_mode != "":
				body.apply_settings({"graph_mode": wanted_mode})
			var wanted_theme := str(state.get("graph_theme", ""))
			if wanted_theme != "":
				body.apply_settings({"graph_theme": wanted_theme})
			# WIKI_GRAPH_TILE has no saved view, so the pane opens the graph by
			# default. The click path remains for a state staged on a notes
			# surface; once the graph is up its Graph button is hidden.
			if body._graph_view == null or not body._graph_view.visible:
				var graph_button := _button_with_label(wiki, "Graph")
				if graph_button != null:
					await _click(graph_button)
			# The graph is queried, modelled and laid out on a worker thread:
			# the canvas arrives when the pane's poll sees the task done, which
			# under `--disable-vsync` can be many cheap frames later. Wait on
			# the task with a wall-clock budget rather than a frame count.
			var deadline := Time.get_ticks_msec() + 10000
			while body._graph_task != -1 and Time.get_ticks_msec() < deadline:
				await _wait_frames(1)
			await _wait_frames(1)
			var graph: Control = body._graph_view if body != null else null
			if graph == null or not graph.visible:
				_fail("the wiki pane did not open its default graph")
				return false
			if bool(state.get("orbit", false)) and graph.has_method("_orbit_by"):
				# A front view reads as a flat network; a small, synthetic
				# orbit shows the depth layers without moving any body. Depth
				# states then travel the target along that orbit's forward axis.
				graph._orbit_by(Vector2(70.0, 20.0))
				if state.has("depth"):
					graph._travel_depth(float(state["depth"]))
				graph._rebuild_links()
				await _wait_frames(2)
		"concept-editor":
			await _click(_button_with_label(_workspace._sidebar, "Settings"))
			await _wait_frames(3)
			var panel: Control = _workspace._settings_panel
			if panel == null or not panel.visible:
				_fail("clicking Settings did not open the Settings panel")
				return false
			if not panel.show_section("Concepts", true):
				_fail("the Settings panel has no Concepts section")
				return false
			await _wait_frames(2)
			var editor_button := _button_with_label(panel, "Open Visual Editor")
			if editor_button == null:
				_fail("the Concepts tab has no Open Visual Editor button")
				return false
			await _click(editor_button)
			await _wait_frames(3)
			if _workspace._concept_graph == null or not _workspace._concept_graph.visible:
				_fail("Open Visual Editor did not open the concept graph")
				return false
			if state.has("select_node"):
				var graph: GraphEdit = _workspace._concept_graph._graph
				var nodes: Array[GraphNode] = []
				for child in graph.get_children():
					if child is GraphNode:
						nodes.append(child)
				var pick := int(state["select_node"])
				if nodes.is_empty() or pick >= nodes.size():
					_fail("the concept graph has no node %d to select" % pick)
					return false
				graph.set_selected(nodes[pick])
				await _wait_frames(2)
		"resize-hover":
			var band: Control = _divider_band()
			if band == null:
				return false
			await _send_motion(root.get_final_transform() * _band_center(band))
			await _wait_frames(3)
			var layer = _workspace._grid.get_node("DividerHandles")
			if layer._hovered != 0:
				_fail("the pointer did not land on the divider handle")
				return false
		"resize-drag":
			var band: Control = _divider_band()
			if band == null:
				return false
			var at: Vector2 = root.get_final_transform() * _band_center(band)
			await _send_motion(at)
			await _send_button(at, true)
			await _send_motion(at + Vector2(60, 0))
			await _settle()
			if not _workspace._tm.drag_active():
				_fail("the press on the divider did not start a drag")
				return false
		"save-profile":
			var save_btn := _workspace._sidebar.find_child("SaveProfileBtn", true, false) as Button
			if save_btn == null:
				_fail("the sidebar has no save-profile button")
				return false
			await _click(save_btn)
			await _wait_frames(3)
			if _dialog_titled(_workspace, "Save Profile") == null:
				_fail("the save-profile dialog did not open")
				return false
		"plugin-review":
			# There is no in-app install button: the CLI sends the summary and
			# this is the handler's own seam (the IPC dispatch lands here). The
			# dialog is the surface; nothing is installed in a capture.
			_workspace._trust.show_plugin_review(1, _plugin_review_params(), 60000,
				func(id: int, ok: bool, payload: String) -> void:
					_workspace.send_ipc_answer.call(id, ok, payload))
			await _wait_frames(3)
			if _dialog_titled(_workspace, "Plugin Install Review") == null:
				_fail("the plugin install review did not open")
				return false
		"workspace-arrival":
			if _workspace._workspaces.size() < 2:
				_fail("the workspace-arrival state needs two seeded workspaces")
				return false
			_workspace._switch_workspace(1)
			if _workspace._active != 1:
				_fail("the workspace switch did not activate the second workspace")
				return false
			var grid: Control = _workspace._grid
			if grid == null or not grid.has_meta("gpty_arrival"):
				_fail("the switched workspace grid has no arrival to pin")
				return false
			var motion = load("res://scenes/ui/ui_motion.gd")
			if motion == null:
				_fail("cannot load UiMotion to pin the workspace arrival")
				return false
			motion.pin_arrival(grid, float(state["workspace_arrival"]))
		"workspace-trust":
			# The restore gate asks before it builds anything, so the dialog is
			# the whole state. Missing means the untrusted tile never tripped it.
			if _dialog_titled(_workspace, "Workspace Trust") == null:
				_fail("the untrusted tile did not raise the Workspace Trust dialog")
				return false
		"running-work":
			# The reported path: several busy panes in one workspace and the
			# workspace closed, so the card carries the intro and one line per
			# pane - the longest text the app wraps in a dialog.
			var work_bodies: Array = _workspace._session.pane_bodies(_workspace._session.active_workspace())
			if work_bodies.size() < 4:
				_fail("the running-work state needs four panes (got %d)" % work_bodies.size())
				return false
			# The child starts on the first layout pass, and `send_line` before
			# that would be buffered, not run: wait for the engine handle.
			var child_deadline := Time.get_ticks_msec() + 5000
			while Time.get_ticks_msec() < child_deadline:
				if work_bodies.all(func(b): return b._terminal != null):
					break
				await process_frame
			for b in work_bodies:
				if b._terminal == null:
					_fail("a capture pane never started its child")
					return false
				b._terminal.send_line("sleep 600")
			# `has_running_work` reads the engine's status sample, refreshed by
			# its own 200 ms child poll, and job control promotes the command to
			# the foreground group only once the shell has started it.
			var deadline := Time.get_ticks_msec() + 5000
			while Time.get_ticks_msec() < deadline:
				if work_bodies.all(func(b): return b.has_running_work()):
					break
				await process_frame
			if not work_bodies.all(func(b): return b.has_running_work()):
				var seen := []
				for b in work_bodies:
					seen.append(str(b._terminal.get_status()) if b._terminal != null else "no child")
				_fail("the capture panes never reported a foreground job: %s" % str(seen))
				return false
			# A workspace close needs a second workspace to exist, and the ask
			# is the workspace-scoped one (it qualifies every pane line only
			# through the intro, which is the wrap under test).
			_workspace._add_workspace()
			await _wait_frames(2)
			_workspace._close_workspace(0)
			await _wait_frames(4)
			if _dialog_titled(_workspace, "Stop running processes?") == null:
				_fail("closing a workspace of busy panes did not raise the running-work confirm")
				return false
		"restart-dialog":
			# GUI-190 through the real input path: without a reported
			# foreground job the walk would skip the dialog for a clean
			# workspace, exactly the grammar the running-work branch proves.
			var restart_body = _workspace._tm._find_body(_workspace._tm.tiles[0].wrapper)
			if restart_body == null:
				_fail("the restart-dialog pane has no body")
				return false
			var restart_child_deadline := Time.get_ticks_msec() + 5000
			while Time.get_ticks_msec() < restart_child_deadline:
				if restart_body._terminal != null:
					break
				await process_frame
			if restart_body._terminal == null:
				_fail("the restart-dialog pane never started its shell")
				return false
			restart_body._terminal.send_line("sleep 600")
			var restart_deadline := Time.get_ticks_msec() + 5000
			while Time.get_ticks_msec() < restart_deadline:
				if restart_body.has_running_work():
					break
				await process_frame
			if not restart_body.has_running_work():
				_fail("the restart-dialog pane never reported a foreground job")
				return false
			_workspace._close_guard.stage_restart_dialog()
			await _wait_frames(4)
			if _dialog_titled(_workspace, "Stop running processes?") == null:
				_fail("the restart consent card did not open")
				return false
		"scrollback-return":
			var scroll_body = _workspace._tm._find_body(_workspace._tm.tiles[0].wrapper)
			if not _is_terminal(scroll_body) or scroll_body._terminal == null:
				_fail("the scrollback-return state needs a terminal pane")
				return false
			# The wheel is measured against a fixed amount of output: wait for
			# it to finish, or a line arriving after the scroll would move the
			# offset this image is about.
			var filled := false
			var last_history := -1
			var quiet := 0
			for _i in 200:
				var size_now: int = scroll_body._terminal.get_history_size()
				if size_now > 40:
					filled = true
					# The wheel is measured against the whole program's fixed
					# output: stop once the history has stopped growing, or a
					# line arriving between the scroll and the frame would move
					# the offset this image is about.
					if size_now == last_history:
						quiet += 1
						if quiet >= 5:
							break
					else:
						quiet = 0
				last_history = size_now
				await process_frame
			if not filled:
				_fail("the capture pane never produced scrollback (history %d)"
					% scroll_body._terminal.get_history_size())
				return false
			await _send_wheel(scroll_body, MOUSE_BUTTON_WHEEL_UP, 5)
			await _wait_frames(4)
			var up_visible: bool = scroll_body._scroll_hints.top_button.visible
			var down_visible: bool = scroll_body._scroll_hints.bottom_button.visible
			if scroll_body._terminal.get_scroll_offset() <= 0 \
					or not down_visible or not up_visible:
				_fail("the chevrons did not both show (offset %d, up %s, down %s)" % [
					scroll_body._terminal.get_scroll_offset(), up_visible, down_visible])
				return false
	if state.get("close_all", false):
		# The panes title row's trash opens the inline check/cross; its check
		# is what asks about running work. A live shell counts as running work,
		# so the modal appears and is its own OS window: press its OK button's
		# signal, which is what a click on it emits.
		await _click(_button_with_accessible_name(
			_workspace._sidebar, "Close all panes in this workspace"))
		await _wait_frames(2)
		await _click(_button_with_accessible_name(
			_workspace._sidebar, "Confirm closing all panes"))
		await _wait_frames(2)
		var dialog := _workspace.get_node_or_null("RunningWorkConfirm")
		if dialog != null:
			dialog.get_ok_button().pressed.emit()
		await _wait_frames(4)
		if not _workspace._tm.tiles.is_empty():
			_fail("the panes title row's close-all left %d panes"
				% _workspace._tm.tiles.size())
			return false
	return true

## Put each pane into its named agent state through the real Tier 1 entry point
## (the same `set_agent_state` the capability event socket calls), wait for the
## badge to paint it, then freeze the badge's clock.
##
## The freeze is what makes the image repeat: the badge owns the animation (the
## `working` ring turns its notch, `needs-attention` pulses its alpha, both from
## wall-clock time), so two runs of the same state would differ. Re-applying the
## state pins the badge's phase to 0 - the frame a user sees when the badge
## appears - and stopping the badge's own per-frame work keeps it from moving
## that frame again. Stopping the pane alone no longer does this.
func _apply_agent_states(states: Array) -> bool:
	var tiles: Array = _workspace._tm.tiles
	if tiles.size() < states.size():
		_fail("this state needs %d panes, the restore built %d" % [states.size(), tiles.size()])
		return false
	var bodies: Array = []
	for i in states.size():
		var body = _workspace._tm._find_body(tiles[i].wrapper)
		if not _is_terminal(body) or body._terminal == null:
			_fail("pane %d is not a terminal" % i)
			return false
		body._terminal.set_agent_state(str(states[i]))
		bodies.append(body)
	var deadline := Time.get_ticks_msec() + 5000
	var painted := false
	while Time.get_ticks_msec() < deadline and not painted:
		await process_frame
		painted = true
		for i in states.size():
			# Untyped on purpose: naming `AgentBadge` compiles `agent_badge.gd`
			# into this `-s` entry point, which pulls `A11y` ->
			# `accessibility.gd` -> `PaneBody` -> the `PaneCwdStore` autoload -
			# and an autoload is not an identifier when the entry point itself
			# compiles (measured: `Identifier not found: PaneCwdStore`, and
			# every pane body then loaded as a bare `Control`). See
			# `_is_terminal`.
			var badge = tiles[i].wrapper.get_node_or_null("BodyVBox/TitleBar/StateBadge")
			# The state is what is painted; the tooltip alone would not prove
			# which silhouette is on the tile.
			if badge == null or not badge.visible or badge.state() != str(states[i]):
				painted = false
	if not painted:
		_fail("the badges did not paint their declared states within 5 s")
		return false
	for i in states.size():
		# The pane polls its terminal on a tick, so the badge on screen now is
		# the polled one. `_apply_badge` pins the badge's phase to 0; the badge
		# also stops its own frame work, because it animates on its own clock
		# and stopping the pane no longer stops it.
		var badge = tiles[i].wrapper.get_node_or_null("BodyVBox/TitleBar/StateBadge")
		bodies[i].on_agent_state_changed(str(states[i]))
		if badge != null:
			badge.set_process(false)
		bodies[i].set_process(false)
	return true

## Freeze an agent-state aura frame: release the pane's focus, hide the focus
## border and pin the aura phase through the pane's own capture seam. Untyped
## `has_method` calls because this `-s` entry point compiles before autoloads.
func _pin_agent_aura(phase: float) -> bool:
	var pinned := false
	for tile in _workspace._tm.tiles:
		var body = _workspace._tm._find_body(tile.wrapper)
		if body == null:
			continue
		if body.has_method("release_focus"):
			body.release_focus()
		if body.has_method("pin_focus_sweep"):
			body.pin_focus_sweep(0.0)
		if body.has_method("pin_agent_aura"):
			var badge_state := str(body._badge_state)
			if badge_state != "working" and badge_state != "needs-attention":
				_fail("agent_aura_phase needs a working or needs-attention badge state")
				return false
			body.pin_agent_aura(phase)
			pinned = true
	if not pinned:
		_fail("the agent_aura_phase state did not find a terminal body")
	return pinned

## Shift the one control that only this state shows, so a diff is attributable.
func _perturb(state_name: String) -> void:
	var target: Control = null
	if _workspace._settings_panel != null and _workspace._settings_panel.visible:
		target = _workspace._settings_panel
	elif _workspace._tm._pane_settings_panel != null and _workspace._tm._pane_settings_panel.visible:
		target = _workspace._tm._pane_settings_panel
	elif _workspace._palette != null and _workspace._palette.visible:
		target = _workspace._palette
	elif not _workspace._tm.tiles.is_empty():
		target = _workspace._tm.tiles[0].wrapper
	if target != null:
		target.offset_left += 16.0
		print("ui_capture: perturbed %s by 16 px" % target.name)
	else:
		_fail("state '%s' has no overlay or pane to perturb" % state_name)


# ── Input ──────────────────────────────────────────────────────────────

func _click(control: Control) -> void:
	if control == null or not is_instance_valid(control):
		_fail("cannot click an invalid control")
		return
	# `Input.parse_input_event` takes window coordinates while a Control's global
	# rect is in viewport (layout) coordinates. At a content scale other than
	# 100 % the two differ - measured 2026-11-08: the `settings-terminal-150`
	# state's click on the sidebar's Settings landed 2/3 of the way to its target
	# and the panel never opened, because the views are 1280x720 layout space in
	# a 1920x1080 window. The viewport's final transform is the one mapping
	# between them (identity at 100 %, so every 100 % capture is unchanged).
	var pos := root.get_final_transform() * control.get_global_rect().get_center()
	await _send_motion(pos)
	await _send_button(pos, true)
	await process_frame
	await _send_button(pos, false)
	await process_frame

func _send_motion(pos: Vector2) -> void:
	var motion := InputEventMouseMotion.new()
	motion.position = pos
	motion.global_position = pos
	Input.parse_input_event(motion)
	await process_frame

func _send_button(pos: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = pressed
	event.position = pos
	event.global_position = pos
	Input.parse_input_event(event)
	await process_frame

## Scroll a control with the wheel the way a pointer does: the same
## window-coordinate mapping as `_click`, one notch per press.
func _send_wheel(control: Control, button: MouseButton, times: int) -> void:
	if control == null or not is_instance_valid(control):
		_fail("cannot scroll an invalid control")
		return
	var pos := root.get_final_transform() * control.get_global_rect().get_center()
	for _i in times:
		var event := InputEventMouseButton.new()
		event.button_index = button
		event.pressed = true
		event.factor = 1.0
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

## Leave the pointer somewhere inert: a hover highlight must not depend on
## where the desktop happened to leave the mouse before the run.
func _park_pointer() -> void:
	await _send_motion(Vector2(root.size) - Vector2(4, 4))
	await _wait_frames(2)

## The first divider band a resize state grabs, or null after failing the run.
## Untyped: naming `DividerHandles` here would compile it (and `UiMotion`, and
## `SettingsManager`) before the autoloads exist.
func _divider_band() -> Control:
	var layer = _workspace._grid.get_node_or_null("DividerHandles")
	if layer == null or layer._pool.is_empty():
		_fail("the workspace grid has no divider handle")
		return null
	return layer._pool[0]

## A band's centre in the workspace viewport's coordinates.
func _band_center(band: Control) -> Vector2:
	return band.global_position + band.size * 0.5

func _button_with_label(node: Node, text: String) -> Button:
	if node is Button and _has_label(node, text):
		return node as Button
	for child in node.get_children():
		var found := _button_with_label(child, text)
		if found != null:
			return found
	return null

## An icon-only button has no text to match (its glyph is a child Label), so a
## state that clicks one names it the way a screen reader does.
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
	# A plain Button draws its own text (the sidebar's action buttons carry
	# Label children instead), so both spellings name the same control.
	if node is Button and (node as Button).text == text:
		return true
	for child in node.get_children():
		if _has_label(child, text):
			return true
	return false

func _button_with_tooltip(node: Node, tip: String) -> Button:
	if node is Button and (node as Button).tooltip_text == tip:
		return node as Button
	for child in node.get_children():
		var found := _button_with_tooltip(child, tip)
		if found != null:
			return found
	return null

func _wait_frames(count: int) -> void:
	for _i in count:
		await process_frame


# ── Settling ───────────────────────────────────────────────────────────

## Everything that can still change without user input: terminal grid
## generations, pane titles (the shell's OSC title lands after the prompt) and
## the status bar's left label.
func _settle() -> void:
	var last := "?"
	var changed_at := Time.get_ticks_msec()
	var deadline := changed_at + SETTLE_TIMEOUT_MS
	while Time.get_ticks_msec() < deadline:
		await process_frame
		var signature := _ui_signature()
		if signature != last:
			last = signature
			changed_at = Time.get_ticks_msec()
		elif Time.get_ticks_msec() - changed_at >= SETTLE_MS:
			return
	_fail("the UI did not settle within %d ms (last signature %s)" % [SETTLE_TIMEOUT_MS, last])

func _ui_signature() -> String:
	var parts := PackedStringArray()
	for tile in _workspace._tm.tiles:
		var body = _workspace._tm._find_body(tile.wrapper)
		var generation := -1
		if _is_terminal(body) and body._terminal != null:
			generation = body._terminal.get_grid_generation()
		var title := ""
		var label = tile.wrapper.get_node_or_null("BodyVBox/TitleBar/TitleLabel")
		if label is Label:
			title = (label as Label).text
		parts.append("%d/%s" % [generation, title])
	return "|".join(parts)

## The toast queue drains on its own timers; a spawn or restore notice left
## on screen would otherwise land in whichever capture raced it.
func _wait_toasts() -> void:
	var overlay: Node = _find_script(_workspace, "res://scenes/ui/toast_overlay.gd")
	if overlay == null:
		return
	var deadline := Time.get_ticks_msec() + TOAST_TIMEOUT_MS
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if overlay.get_child_count() == 0 and not overlay._active:
			await process_frame
			return
	_fail("toasts did not clear within %d ms" % TOAST_TIMEOUT_MS)

## The visible dialog with this window title. A ConfirmationDialog is an
## embedded subwindow, so it is in the captured viewport but is not part of
## the Control tree a button lookup walks.
func _dialog_titled(node: Node, title: String) -> AcceptDialog:
	if node is AcceptDialog:
		var dialog := node as AcceptDialog
		if dialog.title == title and dialog.visible:
			return dialog
	for child in node.get_children():
		var found := _dialog_titled(child, title)
		if found != null:
			return found
	return null

## The summary `gpty plugin install` sends for its review. It is display data
## only (the dialog is the surface under audit); the fields exercise every
## section the builder can render.
func _plugin_review_params() -> Dictionary:
	return {
		"id": "example/omp-events",
		"name": "OMP Events",
		"version": "0.2.0",
		"revision": "6a1f0c9e3b7d",
		"requested_ref": "v0.2.0",
		"source": "github.com/example/omp-events",
		"actions": [
			{"name": "start", "command": "new-pane", "args": {"type": "terminal"}},
			{"name": "inspect", "command": "pane-read", "args": {"pane": "omp"}},
		],
		"events": [{"name": "turns", "type": "agent.*"}],
		"link_handlers": [{"scheme": "omp", "command": ["omp", "--open"]}],
		"build": ["npm", "install"],
		"startup": ["node", "dist/index.js"],
		"concepts": [
			{"name": "Test failures", "enabled": true, "targets": ["reasoning"]},
			{"name": "Build errors", "enabled": false, "notify_only": true},
		],
		"profiles": [
			{"name": "OMP Workspace", "tiles": 3, "programs": ["omp"], "plans": ["omp"]},
			{"name": "OMP", "tiles": 1, "programs": ["omp"], "plans": ["omp"]},
		],
	}

## A class the harness needs only as data, loaded at runtime. A static `A11y`
## reference would compile `accessibility.gd`, which names the `PaneBody`
## class whose scripts read autoloads - and an autoload is not an identifier
## when a `-s` entry point compiles (see `_is_terminal`).
func _a11y_script() -> GDScript:
	return load("res://scenes/ui/accessibility.gd")

## Find a node by its script path. `is <Class>` would compile the script (and
## its autoload identifiers) into this one; see `_is_terminal`.
func _find_script(node: Node, path: String) -> Node:
	var script = node.get_script()
	if script != null and script.resource_path == path:
		return node
	for child in node.get_children():
		var found := _find_script(child, path)
		if found != null:
			return found
	return null

## A terminal body without naming the class: `is TerminalPane` would pull
## `terminal_pane.gd` into this script's compile, and that script reads the
## `PaneEnvStore` autoload by name — which is not an identifier yet when a
## `-s` script is first compiled (measured: `Identifier not found`).
func _is_terminal(body) -> bool:
	return body != null and is_instance_valid(body) and "_terminal" in body


# ── Keyboard reachability ──────────────────────────────────────────────

## Print what keyboard traversal reaches in the staged state: who owns focus,
## which visible controls are focusable, which interactive controls are
## FOCUS_NONE (mouse-only), and every traversal component — the first as
## `tab-order`, the rest as `ring[n]` (closed) or `flow[n]` (runs into a claimed
## control), plus the totals. A mouse-only control is declared with
## `KeyboardFocus.declare_mouse_only` when its action has a keyboard path
## elsewhere (the palette's rows, the search strip's step buttons), and a
## group option whose path is its group's Tab stop plus arrows is declared
## with `KeyboardFocus.declare_group_arrow_only` instead (GUI-218 - a radio
## option is not mouse-only); the report prints that reason and counts only
## the undeclared ones as `unaccounted`. An
## open overlay is snapshotted before the Escape that closes it, or its own rows
## would be counted as zero.
func _audit_focus(state_name: String) -> void:
	print("focus-audit: state=%s" % state_name)
	var owner: Control = _workspace.get_viewport().gui_get_focus_owner()
	print("focus-audit: focus-owner=%s" % ("<none>" if owner == null else _short_path(owner)))
	# An embedded dialog is its own viewport, so its focus is not the root
	# viewport's. Report both; otherwise "the dialog took focus" is unverifiable.
	var dialog := _visible_dialog(_workspace)
	if dialog != null:
		var dialog_owner: Control = dialog.get_viewport().gui_get_focus_owner()
		print("focus-audit: dialog=%s focus-owner=%s"
			% [dialog.title, "<none>" if dialog_owner == null else _short_path(dialog_owner)])
	# Does Escape close the surface the state opened? The overlay's own
	# mouse-only controls have to be snapshotted *before* it: a dialog
	# queue-frees itself and the palette hides, so a count taken afterwards is
	# blind to exactly the surface the state staged (the palette's rows were
	# reported as `focus-none-buttons=0`).
	var overlay = _visible_overlay(dialog)
	var mouse_only: Array[Dictionary] = []
	if overlay != null:
		mouse_only.append_array(_mouse_only_entries(overlay, "overlay"))
		var overlay_name := str(overlay.name)
		await _press_key(KEY_ESCAPE)
		await _wait_frames(3)
		# A canceled dialog queue_frees itself, so validity is part of "closed".
		var closed: bool = not is_instance_valid(overlay) or not overlay.visible
		print("focus-audit: escape overlay=%s closed=%s" % [overlay_name, closed])
	var controls := _all_controls(_workspace)
	var focusable: Array[Control] = []
	var canvases: Array[Control] = []
	for c in controls:
		if not c.is_visible_in_tree():
			continue
		if c.focus_mode != Control.FOCUS_NONE:
			focusable.append(c)
			continue
		if c is BaseButton:
			continue
		elif c.get_script() != null and (c.get_script() as Script).resource_path in [
			"res://scenes/ui/vault_graph_view.gd",
			"res://scenes/ui/vault_graph_3d.gd",
		]:
			canvases.append(c)
	# The workspace's own mouse-only buttons, after the escape. A control that is
	# still visible was already snapshotted from the overlay walk.
	var seen := {}
	for entry in mouse_only:
		seen[entry["path"]] = true
	for entry in _mouse_only_entries(_workspace, "workspace"):
		if not seen.has(entry["path"]):
			mouse_only.append(entry)
	var declared := 0
	for entry in mouse_only:
		if str(entry["reason"]) != "":
			declared += 1
			print("focus-audit: mouse-only button scope=%s text=%s tooltip=%s reason=%s path=%s"
				% [entry["scope"], entry["text"], entry["tooltip"], entry["reason"], entry["path"]])
		else:
			print("focus-audit: unaccounted button scope=%s text=%s tooltip=%s path=%s"
				% [entry["scope"], entry["text"], entry["tooltip"], entry["path"]])
	print("focus-audit: controls=%d focusable=%d focus-none-buttons=%d declared=%d unaccounted=%d"
		% [controls.size(), focusable.size(), mouse_only.size(), declared, mouse_only.size() - declared])
	for canvas in canvases:
		print("focus-audit: mouse-only canvas path=%s" % _short_path(canvas))
	# Every component, not just the one ring a single start sits inside: a
	# `focus_next` ring caps a walk, so walking from one control reported 5 of
	# this state's 178 controls. The focus owner goes first, so `tab-order` is
	# still the component the keyboard starts in.
	var ordered: Array[Control] = []
	if owner != null and is_instance_valid(owner) and owner.is_visible_in_tree():
		ordered.append(owner)
	for c in focusable:
		if c.is_visible_in_tree() and not ordered.has(c):
			ordered.append(c)
	var components := KeyboardFocus.tab_components(ordered)
	var reached := 0
	var rings := 0
	for index in components.size():
		var component: Array = components[index]["controls"]
		var closed: bool = components[index]["closed"]
		reached += component.size()
		if closed:
			rings += 1
		var paths: Array[String] = []
		for c in component:
			paths.append(_short_path(c))
		var key := "tab-order"
		if index > 0:
			key = "ring[%d]" % index if closed else "flow[%d]" % index
		print("focus-audit: %s=%s" % [key, ", ".join(paths)])
	print("focus-audit: components=%d rings=%d reached=%d"
		% [components.size(), rings, reached])

## Print the accessible surface the staged state exposes: every Control that
## carries a name, a description, a live mode or a recorded value, the count of
## live regions, and every glyph-only button that would be announced as its
## private-use codepoint instead of a word.
##
## A driver is not needed for this half — the editor build has none, so
## `A11y.screen_reader()` is false and no value reaches an element server; the
## recorded value meta is what this reads. The exposed tree itself is
## `scripts/accessibility-probe`'s job, against a rebuilt export.
func _audit_accessibility(state_name: String) -> void:
	print("a11y-audit: state=%s" % state_name)
	print("a11y-audit: support=%s driver=%s screen-reader-active=%d" % [
		str(ProjectSettings.get_setting("accessibility/general/accessibility_support")),
		str(ProjectSettings.get_setting("accessibility/general/accessibility_driver")),
		DisplayServer.accessibility_screen_reader_active()])
	var controls := _all_controls(_workspace)
	var live_regions := 0
	var glyph_buttons := 0
	var unnamed := 0
	for c in controls:
		if not c.is_visible_in_tree():
			continue
		var name_text: String = c.accessibility_name
		var desc: String = c.accessibility_description
		var live: int = c.accessibility_live
		var value := str(c.get_meta(_a11y_script().VALUE_META, ""))
		if name_text != "" or desc != "" or live != 0 or value != "":
			var line := "a11y-audit: %s name=%s desc=%s live=%d" % [
				c.get_class(), name_text, desc, live]
			if value != "":
				line += " value=%s" % value.left(80).replace("\n", "\\n")
			line += " path=%s" % _short_path(c)
			print(line)
		if live != 0:
			live_regions += 1
		if c is BaseButton:
			var glyph := _button_glyph(c as BaseButton)
			if glyph != "":
				glyph_buttons += 1
				if name_text == "" or name_text == glyph:
					unnamed += 1
					print("a11y-audit: unnamed-glyph text=%s tooltip=%s path=%s"
						% [glyph, (c as BaseButton).tooltip_text, _short_path(c)])
	print("a11y-audit: controls=%d live-regions=%d glyph-buttons=%d unnamed=%d"
		% [controls.size(), live_regions, glyph_buttons, unnamed])


## Every settings row's own minimum against the width it is offered: the
## packer's `_available` for a SettingBands section, the parent's rect for a
## card that is not one (Pane Settings). A row wider than its slot is the
## measured overflow that GUI-219 closed, and this is the script a later
## change fails instead of a screenshot review.
func _audit_layout() -> int:
	var over := 0
	var sections := 0
	var rows_seen := 0
	var settings_panel = _workspace._settings_panel if _workspace != null else null
	if settings_panel != null and settings_panel.visible:
		print("layout: content_host=%d" % int(settings_panel._content_host.size.x))
	for bands in _workspace.find_children("*", "SettingBands", true, false):
		var content := bands as SettingBands
		if not content.is_visible_in_tree():
			continue
		sections += 1
		# The audit reads the packer's own width; every other number below is
		# a public accessor or a node's own rect.
		var available := content._available
		if available <= 1.0:
			available = content.size.x
		print("layout: section=%s available=%d" % [content.name, int(available)])
		for band in content.bands():
			print("layout: band=%s children=%d" % [(band as Control).name,
				(band as Control).get_child_count()])
		for row in content.rows():
			rows_seen += 1
			over += _audit_row(row as Control, available)
	# A card that is not a packer (Pane Settings) holds setting_field rows
	# directly; measure each against the card that owns it.
	for node in _workspace.find_children("*", "Control", true, false):
		if not node.has_meta(UiWidgets.LABEL_NODE_META) or _inside_bands(node):
			continue
		var row := node as Control
		var host := row.get_parent() as Control
		if host == null:
			continue
		rows_seen += 1
		over += _audit_row(row, host.size.x)
	print("layout: sections=%d rows=%d over=%d" % [sections, rows_seen, over])
	return 0 if over == 0 else 1


func _inside_bands(node: Node) -> bool:
	var parent := node.get_parent()
	while parent != null:
		if parent is SettingBands:
			return true
		parent = parent.get_parent()
	return false


## `0` when the row fits, `1` when it does not; prints one line either way, with
## the label and control x so a column that drifts from its neighbours is a
## number in the log rather than a judgement about the screenshot.
func _audit_row(row: Control, limit: float) -> int:
	if row == null:
		return 0
	var min_width := row.get_combined_minimum_size().x
	var label := row.get_meta(UiWidgets.LABEL_NODE_META, null) as Control
	var control := row.get_meta(UiWidgets.CONTROL_META, null) as Control
	var fits := min_width <= limit + 0.5
	print("layout: row=%s min=%d limit=%d label_x=%d control_x=%d %s" % [
		str(row.get_meta(UiWidgets.LABEL_META)), int(min_width), int(limit),
		int(label.get_global_rect().position.x) if label != null else -1,
		int(control.get_global_rect().position.x) if control != null else -1,
		"fit" if fits else "over"])
	return 0 if fits else 1


## The visibility half of the capture (GUI-229): every visible Label with text
## is measured in the staged state. A width under `LABEL_WIDTH_FLOOR` is the
## clipped-label sliver (its minimum collapses to ~0 and a shrink-end slot
## gives it a pixel), and a non-clipped, non-wrapped label narrower than its
## own text is squeezed away from readable (a wrapped one is at its wrap
## column, which is a design, not a defect). The deliberate ellipsis vocabulary - rail
## rows, pane titles, `apply_label_column` columns - draws at column widths
## far above the floor, so it needs no exemption: a label at the floor is
## unreadable even with its ellipsis. `slivers=0` is the pass, and every
## `open: "settings"` capture refuses on anything else.
func _audit_labels() -> int:
	var labels := 0
	var slivers := 0
	for node in _workspace.find_children("*", "Label", true, false):
		var label := node as Label
		if label == null or not label.is_visible_in_tree():
			continue
		if label.text.strip_edges() == "":
			continue
		labels += 1
		# A wrapped label's own width is the wrap column, not the string's
		# single-line measure, so only a non-wrapping, non-clipping label can
		# be squeezed below its text; a clipped one is judged by the floor.
		var squeezed := (not label.clip_text) \
			and label.autowrap_mode == TextServer.AUTOWRAP_OFF \
			and label.size.x + 0.5 < UiWidgets.label_text_width(label)
		if label.size.x < LABEL_WIDTH_FLOOR or squeezed:
			slivers += 1
			print("label-audit: FAIL path=%s text=%s width=%d" % [
				_short_path(label), label.text, int(label.size.x)])
	print("label-audit: labels=%d slivers=%d" % [labels, slivers])
	return 0 if slivers == 0 else 1


## The private-use glyph a button renders: its own text, or a child Label's
## (the window controls paint the codepoint into a Label). "" for a text button.
func _button_glyph(button: BaseButton) -> String:
	if _is_glyph(button.text):
		return button.text
	for child in button.get_children():
		if child is Label and _is_glyph((child as Label).text):
			return (child as Label).text
	return ""


static func _is_glyph(text: String) -> bool:
	if text.length() != 1:
		return false
	var c := text.unicode_at(0)
	return c >= 0xE000 and c <= 0xF8FF


## Open the search strip through the pane's own chord and type the state's query
## the way a keystroke does. The History scope is reached with a real click on
## the strip's toggle; its results need the pane's scrollback committed (the
## writer flushes on its own interval), so the commit is asked for and then
## waited for rather than assumed.
func _open_search(state_name: String, state: Dictionary, history_scope: bool) -> bool:
	var body = _workspace._tm._find_body(_workspace._tm.tiles[0].wrapper)
	if not _is_terminal(body):
		_fail("the %s state's first tile is not a terminal" % state_name)
		return false
	# The child's output has to reach the grid before the search runs, or the
	# image would show 0/0 for a pane that does match.
	for _i in 300:
		if "alpha four" in str(body._terminal.get_plain_text(200)):
			break
		await process_frame
	# The pane answers `term:search` from its own `_gui_input`, so it has to own
	# the keyboard: `grab_focus()` (not a click) is what the harness can do
	# without depending on where the grid's centre lands.
	body.grab_focus()
	await _press_key(KEY_F, true, true)
	await _wait_frames(3)
	if not body._search_visible:
		_fail("Ctrl+Shift+F did not open the search strip")
		return false
	if history_scope:
		await _click(body._scope_btn)
		await _wait_frames(3)
		if not body._scope_history:
			_fail("clicking the scope toggle did not switch to the History scope")
			return false
		body._terminal.flush_history()
		var committed: bool = await _wait_for_history(body)
		if not committed:
			return false
	body._search_bar.text = str(state.get("query", ""))
	body._search_bar.text_changed.emit(body._search_bar.text)
	await _wait_frames(2)
	if history_scope:
		if body._history_results.is_empty():
			_fail("the History search returned no rows for '%s'"
				% str(state.get("query", "")))
			return false
		# One Down puts the cursor on the first hit, so the capture shows the
		# selected treatment instead of an empty list.
		await _press_key(KEY_DOWN)
	else:
		# One Enter selects the first match past the view, so the capture shows
		# `1/3` and the active highlight instead of `0/3`.
		await _press_key(KEY_ENTER)
	await _wait_frames(3)
	return true

## The scrollback writer commits on its own interval (200 ms), and a search can
## miss output still queued; `flush_history` asks for the commit, this waits for
## it to be visible to the store.
func _wait_for_history(body) -> bool:
	for _i in 300:
		var parsed = JSON.parse_string(str(body._terminal.search_history("alpha", 1)))
		if parsed is Dictionary and int(parsed.get("stored_lines", 0)) > 0:
			return true
		await process_frame
	_fail("the pane's scrollback never reached the history store")
	return false

## The topmost visible dialog the state opened, if any.
func _visible_dialog(node: Node) -> AcceptDialog:
	if node is AcceptDialog and (node as AcceptDialog).visible:
		return node as AcceptDialog
	for child in node.get_children():
		var found := _visible_dialog(child)
		if found != null:
			return found
	return null

## The overlay the rest of the state opened (dialog, concept editor, settings,
## pane settings or palette), or null for an ordinary workspace.
func _visible_overlay(dialog: AcceptDialog):
	if dialog != null:
		return dialog
	for candidate in [
		_workspace._concept_graph,
		_workspace._settings_panel,
		_workspace._tm._pane_settings_panel,
		_workspace._palette,
	]:
		if candidate is CanvasItem and (candidate as CanvasItem).visible:
			return candidate
	return null

func _all_controls(node: Node) -> Array[Control]:
	var out: Array[Control] = []
	if node is Control:
		out.append(node as Control)
	for child in node.get_children():
		out.append_array(_all_controls(child))
	return out

## The visible, enabled `FOCUS_NONE` buttons under `node`, as report lines. Every
## field is snapshotted as text: the audit must be able to name a control inside
## an overlay after the Escape that closes it has queue-freed it.
func _mouse_only_entries(node: Node, scope: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for c in _all_controls(node):
		if not c.is_visible_in_tree():
			continue
		if c.focus_mode != Control.FOCUS_NONE or not (c is BaseButton):
			continue
		var button := c as BaseButton
		if button.disabled:
			continue
		var reason := KeyboardFocus.mouse_only_reason(button)
		if reason == "":
			# A radio group's unselected option is not mouse-only: its keyboard
			# path is the group's Tab stop plus arrows (GUI-218), declared by
			# its own name so the audit can say which kind it found.
			reason = KeyboardFocus.group_arrow_reason(button)
		out.append({
			"scope": scope,
			"text": button.text,
			"tooltip": button.tooltip_text,
			"reason": reason,
			"path": _short_path(button),
		})
	return out

func _short_path(node: Node) -> String:
	return str(_workspace.get_path_to(node))


# ── Capture ────────────────────────────────────────────────────────────

## Stage the frame and write it. Answers whether the PNG was written: `_fail`
## already printed the reason, and `_run` must exit non-zero on false — a
## `quit(2)` inside here was overwritten by `_run`'s own `quit(0)`, so a
## refused or failed capture reported success to `scripts/ui-capture`.
func _capture(state_name: String, out_dir: String) -> bool:
	var focused: Control = _workspace._tm.last_body
	if _is_terminal(focused):
		focused.pin_cursor_blink(1.0)
	await process_frame
	if not _assert_arrivals_settled():
		return false
	await RenderingServer.frame_post_draw
	var image: Image = root.get_texture().get_image()
	for view in _pinned_graphs:
		if is_instance_valid(view):
			view.unpin_view()
	_pinned_graphs.clear()
	if image == null:
		_fail("the root viewport produced no image (a display driver is required)")
		return false
	if not out_dir.is_absolute_path():
		_fail("--out must be an absolute directory (got %s)" % out_dir)
		return false
	var err := DirAccess.make_dir_recursive_absolute(out_dir)
	if err != OK and err != ERR_ALREADY_EXISTS:
		_fail("cannot create %s (error %d)" % [out_dir, err])
		return false
	var path := out_dir.path_join("%s.png" % state_name)
	err = image.save_png(path)
	if err != OK:
		_fail("cannot write %s (error %d)" % [path, err])
		return false
	print("ui_capture: wrote %s (%dx%d)" % [path, image.get_width(), image.get_height()])
	return true

func _write_ready(path: String, state_name: String, size: Vector2i) -> void:
	if path == "":
		return
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		_fail("cannot write ready file %s" % path)
		return
	file.store_line("state=%s size=%dx%d" % [state_name, size.x, size.y])
	file.close()


# ── PNG comparison (scripts/ui-capture-check) ──────────────────────────

func _compare(a: String, b: String) -> int:
	var left: Image = Image.load_from_file(a)
	var right: Image = Image.load_from_file(b)
	if left == null or right == null:
		printerr("ui_capture: cannot load %s" % (a if left == null else b))
		return 2
	if left.get_size() != right.get_size():
		print("ui_capture: differ sizes %s=%s %s=%s" % [a, left.get_size(), b, right.get_size()])
		return 1
	var ldata := left.get_data()
	var rdata := right.get_data()
	if ldata == rdata:
		print("ui_capture: identical %s %s" % [a, b])
		return 0
	var width := left.get_width()
	var channels := maxi(ldata.size() / maxi(width * left.get_height(), 1), 1)
	var pixels := 0
	var first := Vector2i(-1, -1)
	var last := Vector2i.ZERO
	for i in ldata.size():
		if ldata[i] == rdata[i]:
			continue
		var pixel := i / channels
		var point := Vector2i(pixel % width, pixel / width)
		if pixels == 0:
			first = point
		last = point
		pixels += 1
	print("ui_capture: differ %s %s pixels=%d first=%s last=%s"
		% [a, b, pixels, first, last])
	return 1


# ── Usage ──────────────────────────────────────────────────────────────

func _parse_args(raw: PackedStringArray) -> Dictionary:
	var out := {}
	var i := 0
	while i < raw.size():
		match raw[i]:
			"--state":
				i += 1
				if i >= raw.size():
					return {"error": "--state needs a value"}
				out["state"] = raw[i]
			"--out":
				i += 1
				if i >= raw.size():
					return {"error": "--out needs a value"}
				out["out"] = raw[i]
			"--ready":
				i += 1
				if i >= raw.size():
					return {"error": "--ready needs a value"}
				out["ready"] = raw[i]
			"--perturb":
				i += 1
				if i >= raw.size():
					return {"error": "--perturb needs a state name"}
				out["perturb"] = raw[i]
			"--unpinned-arrival":
				out["unpinned_arrival"] = true
			"--hold":
				out["hold"] = true
			"--audit-focus":
				out["audit_focus"] = true
			"--audit-accessibility":
				out["audit_accessibility"] = true
			"--audit-layout":
				out["audit_layout"] = true
			"--audit-labels":
				out["audit_labels"] = true
			"--list":
				out["list"] = true
			"--compare":
				if i + 2 >= raw.size():
					return {"error": "--compare needs two image paths"}
				out["compare"] = [raw[i + 1], raw[i + 2]]
				i += 2
			_:
				return {"error": "unknown argument %s" % raw[i]}
		i += 1
	return out

func _fail(message: String) -> void:
	_failed = true
	printerr("ui_capture: " + message)
	quit(2)
