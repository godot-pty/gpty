# Settings

Settings is the global panel for how gPTY looks and behaves. Its rail lists nine sections — System, Performance, Terminal, Appearance, Shortcuts, Reasoning, Concepts, Commands, and About — and writes to `user://settings.json`. The rail can show its labels or a 48 px icon column; that choice is saved as `settings_rail`.

## Opening, applying, resetting

Open it from the sidebar's Settings button or the command palette entry `settings`. Changes apply while you make them: the panel debounces edits for a fraction of a second, saves the settings file, and live panes re-read the values, so font size, colors, scrollback length, and FPS limits take effect without restarting.

Each section has its own **Reset to defaults** button in the sticky header above the rows. The reset is scoped to that tab — resetting Appearance does not touch your shell command, and resetting Terminal does not restore the default colors.

Per-pane settings are a separate popup reached from a sidebar pane row or a pane's titlebar. They are described below; the tabs here are global.

## System

| Setting | Default | Values |
|---|---|---|
| Window Mode | System Frame | System Frame, Borderless, Fullscreen |
| Sidebar | Expanded | Expanded, Icons |
| Settings pop-up | Expanded | Expanded, Icons |
| Check for updates on startup | On | On / Off |

Window Mode is the same value as the sidebar's window-mode dropdown, and the control's tooltip says what each value draws: `System Frame` keeps the operating system's window frame and its controls and hides gPTY's own titlebar, `Borderless` is a window with no desktop frame that draws gPTY's titlebar, and `Fullscreen` fills the screen and keeps that titlebar.

**Sidebar** and **Settings pop-up** set the two vertical columns the same way: `Expanded` is the full width (the sidebar's 180 px section column, the Settings card's label-measured section menu), `Icons` the 48 px glyph rail. Each picker stays in sync with the control that shares its setting - `Ctrl+Shift+B` and the sidebar's caret for the sidebar, the rail's own fold caret for the pop-up - and the System reset restores both to `Expanded`.

The update check is a startup query only; it installs nothing on its own.

## Performance

The Performance tab is the window's cost menu: one preset, the renderer choice, the vault graph's quality rows and the power switches. Every row carries an impact tag - `GPU`, `VRAM`, `CPU`, `Power`, `Restart` - and the tooltip says what it costs.

| Setting | Default | Values |
|---|---|---|
| Preset | derived | Quality, Balanced, Memory saver (Custom shows when a row is edited away from one) |
| Renderer (restart) | Forward+ | Forward+, Mobile, Compatibility - writes `user://override.cfg`, applied at the next start; `--rendering-method`/`--rendering-driver` stay the per-launch override |
| Graph anti-aliasing | 2x | Off, 2x, 4x, 8x (live on an open vault graph) |
| Graph render scale | 100 % | 100 / 75 / 50 % - the 3D buffer only; text overlay stays full resolution |
| Graph upscale | Bilinear | Bilinear, FSR - the sharper upscale for thin rings and link edges; a Forward+ feature, disabled with the reason on the other renderers, and no preset writes it |
| Glow | On | On / Off (a Forward+ feature; disabled with the reason on the other renderers) |
| Fog | On | On / Off |
| Max FPS | Unlimited (`0`) | 60, 120, 144, 165, 240, Native (`-1`, follows the window's current monitor), Unlimited |
| V-Sync | On | On, Adaptive, Off (Adaptive is unavailable on Compatibility; the `--disable-vsync` launch flag owns the row for that window) |
| Low-processor mode | Off | On / Off, with an Idle sleep child of 1-20 ms |
| Unfocused FPS | 30 | Unchanged (`0`, keeps the normal cap), 30, 15, 5 |
| FPS in the status bar | On | On / Off - a display choice; the frame sample and the clock keep running |

While the window is behind another or minimized, `Unfocused FPS` clips the frame cap to its own value (and replaces it when the focused cap is unlimited); the animated ambient clock, the agent badge pulse and the vault graph's orbital loop pause with the window and resume at focus-in. The preset derives from the six quality rows on every visit, so an edited row never leaves a preset label lying; the frame cap, V-Sync and the status-bar switch are display preferences and stay outside it. The measured renderer costs (0.8.9, 2026-12-07: Forward+ 806 MB warm with one pane, Mobile 733, Compatibility 324; cold 1227 / 1027 / 387) ride the row's tooltips; the idle-CPU floor on Forward+ is about 0.6 % of one core, and the frame cap moves it within a few clock ticks per 30 s (BUILD-149). The active-costs line names what is paid for outside the section: window opacity below 100 % (System), an animated ambient effect and its rate (Appearance), and the scrollback rows per pane (Terminal).

The card's preview column puts the graph rows in a picture: on Performance it shows a fixed scratch map, live at the stored MSAA, render scale, upscale and fog - it never opens a vault, the way the Appearance samples never spawn a pane.

While a startup setting waits ("Restart to apply"), the section's sticky header gains a **Restart now** button beside Reset (GUI-190). It closes every pane and starts gPTY again with the saved settings in place: the layout restores, the processes do not, so a busy pane earns the consent card first - it names them and answers "Restart anyway". The relaunch forwards only what came after `--`, never a launch-time renderer flag.

`Native` asks the display server for the window's current screen's refresh rate and caps there; on a multi-monitor setup that is the screen the window is on, not the primary one. Moving the window to another display re-resolves the cap within about two seconds, and every terminal's follow-the-display refresh cadence moves with it, so `Native` follows the window without a restart. `Unlimited` removes the cap entirely.

## Terminal

| Setting | Default | Range |
|---|---|---|
| Cursor shape | Block | Block, Underline, Beam |
| Cursor blink | On | On / Off |
| Blink speed | 0.5 s | 0.1–2.0 s, step 0.1 |
| Beam width | 2 px | 1–8 px |
| Underline height | 3 px | 1–8 px |
| Default size | 24 rows × 80 cols | rows 10–100, cols 40–200 |
| Scroll lines | 3 | 1–10 per wheel step |
| History lines | 10,000 | 100–100,000, step 100 |
| Shell | Platform default | Any command line |
| Environment | Empty | `KEY=value`, one per line |

These are the defaults for **new** terminals: a pane that already exists keeps the grid dimensions it was spawned with, though cursor and color changes are applied live. The default size is the initial terminal grid, not the pane's pixel size.

History lines caps how much scrollback each pane writes to the history database, which is also the text `Ctrl+Shift+F` searches. The tab shows an **On disk** readout for the history store; it is a snapshot taken when the panel opens, because the true size depends on how long the retained lines were, not just how many.

The shell field is the program a new terminal runs. On Linux and macOS it defaults to `/bin/bash`; on Windows to `%COMSPEC%`, falling back to `cmd.exe`. The environment box is the global environment for terminals, one `KEY=value` per line; it is separate from per-pane environment.

## Appearance

| Setting | Default | Notes |
|---|---|---|
| Atmosphere presets | - | Minimal / Gradient & Depth / Phosphor CRT - one click writes the backdrop, effect, intensity, motion and link-map theme defaults; there is no selected preset |
| Link map theme | Default | Default / Planetary - the app default a new Wiki pane follows; a pane's own choice wins |
| Settings rail | Expanded | Expanded / Icons - the System tab's `Settings pop-up:` row or the rail's fold control chooses; the icon column is 48 px |
| Appearance | Dark | Dark / Light / Follow system - Follow system uses the desktop's own dark-mode preference |
| Font | `DejaVuSansMono.ttf` | Any `.ttf` |
| Font size | 14 px | 8–32 px — the terminal's text, independent of the UI scale |
| Terminal padding | 4 px | 0–24 px per side — the space between a pane's edge and its grid |
| UI scale | 100 % | 100 / 110 / 125 / 150 / 175 / 200 %. Scales the whole interface, terminals included: every panel, dialog and control grows together, so a dense display does not need a magnifier. Capped by the window — see below |
| Color scheme | None | Two slots, dark and light; each lists the shipped and imported schemes, and the first item is the reset (built-in palette / same as dark) |
| Terminal backdrop | Flat | Flat / Gradient — Gradient shifts the top stop of the scheme background 6 % toward white (dark ground) or black (light ground) and keeps the exact background at the bottom; Gradient carries under an ambient effect, which adds its tint above it |
| Show titlebar | On | Per-pane title bars |

The UI scale is the window's content scale: text and every fixed size scale together, and the layout shrinks by the same factor, so no control is clipped. Font size is separate and only touches the terminal grid — use it when the terminal text should differ from the chrome. At 125 % on a 1920x1080 window the interface behaves like a 1536x864 one.

Terminal padding is the distance from a pane's edge to its text grid, on all four sides. It is spent on the fit, not painted as a nudge: the grid loses twice the padding before the cell count is divided, so the terminal's rows and columns are exactly what the pane shows, and every open terminal reflows when the value changes. A font-size change reflows the same way.

The applied scale is capped so the layout never falls under 560x340 layout pixels — the smallest layout the chrome is asserted at, and a size at which the Settings card still opens and scrolls its content (at that width the card clamps to 544 px and the eight-tab bar keeps all eight tabs on one row — the bar is 512 px and the tabs need 497). A window that cannot hold the requested scale gets the largest whole percentage it can show, never less than 100 %: the Appearance row then reads `shown at N %`, with the reason in its tooltip, while the picker keeps the request, and growing the window restores the full scale without a restart. The cap only refuses a scale, never the window: an 800x500 window holds 125 % (a 640x400 layout) since the small-window work, where it used to be forced to 100 %. Below the floor — a window near the app's own 500x300 minimum — the chrome adapts instead of clipping: the Settings and Pane Settings cards clamp to the window and scroll their content, the sidebar's sections scroll as one column, and a pane title ellipsizes. See *Small windows adapt instead of clipping*.

The chrome ships a complete dark and a complete light colour set (`godot/scenes/ui/ui_palette.gd`), so **Appearance** decides the whole interface at once: the sidebar, pane title bars, panels, dialogs, toasts and the status bar switch together, and the window's background with them. `Follow system` reads the desktop's dark-mode preference and re-themes live when it changes; a platform or session that cannot answer is treated as dark. Nothing restarts and nothing reopens.

Floating cards share one elevation rule in both modes: the command palette, the Settings and Pane Settings cards, the concept graph, toasts and dialogs carry a soft contact shadow down-right plus a 1 px light top edge, so a card reads as above the page rather than drawn on it.

**Terminal backdrop** is the grid's ground. `Flat` paints the scheme's background exactly. `Gradient` keeps that colour at the bottom and moves the top stop 6 % toward white on a dark ground or black on a light one, so the ground falls off without touching a cell: text, the selection, inverse cells and every non-default background still paint their own exact colours. An ambient effect layers over the gradient: its tint reads above the two stops, and under Flat it paints the exact scheme background.

**Window opacity** (default 100 %; 100, 95, 90, 85, 80, 75, 70, 60, 50, 40 %) draws the whole window at the chosen alpha. The row is always shown; where the display server cannot make the window transparent — the X11 driver on a Wayland desktop is the common case — the picker is disabled and says `unavailable on the <server> display server` beside it, with the Wayland way out in its tooltip. The app fades as one surface — the terminal, the chrome, the empty workspace and the overlays all take the same alpha — while engine dialogs, file pickers and popup menus are separate surfaces and stay opaque.

Below those, seven color pickers control the chrome: wrapper background, title-bar background, wrapper border, sidebar background, focus border, selection, and the scrollback indicator. A picker left at the palette's own value follows the mode - switching to Light carries it rather than pinning the dark surface - while a colour you picked stays yours in both modes, and each row's reset button returns it to the active set. Two of the seven are translucent by design (Focus 30 %, Selection 40 %), and a translucent swatch shows the engine's transparency checkerboard: the row's own label names the opacity (`Selection (40%)`) and its tooltip says what the checkerboard is, while a fully transparent colour - one a saved layout or profile carried in - reads `(unset)`; Pane Settings' Cursor colour, Default FG and Default BG rows use the same reading. The scheme file supplies the terminal's own palette; clearing it returns terminals to the built-in palette, which is applied live, and it is independent of the chrome's mode: a light window may well hold a dark terminal.

**Agent State Colors** adds four pickers - Working, Attention, Completed and Failed - that set the title-bar badge ink and the pane aura together (Working and Attention drive the two breathing auras, and Attention also paints the corner flare). They default to the active palette's accent, warning, success and danger tokens, follow the mode until picked, and each row's reset returns to the active set. A picked alpha caps the animated aura's opacity: the aura never draws brighter than the picked alpha. The badge ink stays opaque at the picked RGB, so a user-picked colour also carries its own contrast against the badge plate; the default palette's four roles remain graded at 4.5:1 against it.

A pane change is animated by default. **Motion** opens with an `Enabled` master switch; off draws every change in one frame, and on restores the last non-off level. The `Subtle` and `Full` radios choose the amplitude: Subtle eases without overshoot, Full allows each animation's declared overshoot, capped at 3 %. Each transition has its own animation picker - **Create**, **Close** and **Swap** - and every entry lists its own properties below the picker - duration, plus the animation's own start scale, overshoot or slide distance - so switching the animation switches the rows. While Motion is off, the pickers, Play buttons and generated property fields are disabled. The create and close pickers offer None, Fade, Fade and Scale (the default), Slide, Pop and Dissolve; the swap picker offers None, Move (the default) and Crossfade. A created pane with Fade and Scale fades and scales from 92 % into the rectangle the layout already reserved, so its neighbours do not move; Slide starts it displaced toward the seam it shares with its sibling (by its distance, clamped to the grid) and slides it into place; Pop scales up from 55 %; Dissolve covers the pane in the ground colour through a noise veil that recedes to reveal it (create) or closes over it (close), with softness and grain properties. A closing pane plays its animation in reverse over the sibling that grows into its place and is freed when the transition ends (a closed terminal's process therefore lives one transition longer); a position swap eases both panes between their old and new rectangles, or, with Crossfade, dissolves both out where they were drawn, trades their rectangles at the midpoint and dissolves them back in. A pane-type switch plays the Create animation on the new pane. Nothing animates on a hidden workspace, while a divider is being dragged, or while a terminal is streaming hard enough to be in its flood back-off; a launch or profile restore draws final rectangles. The same switch governs every other animation the app plays: the agent-state badge's turning notch and attention pulse, the Getting Started keycap (whose step also types in at 36 characters per second), a toast's fade, the 140 ms focus-border sweep, the shared empty state, a created sidebar row, the Settings tab when it changes, the terminal search strip and its scroll chevrons, the scrollback indicator, a divider's hover band and drag badge, the terminal cursor's blink fade, the scrollback edge shadow, the sidebar shell and the Settings rail width when their position changes, the concept graph's Frame All, and the effect field and reactive cue below. `Off` keeps each at its first or final frame - the badge's phase-0 silhouette, the guide's first step complete, a still cue border, grain frozen at its first frame - and a settings save applies at once, without a restart. **Reset tab to defaults** returns Motion to Subtle and every transition to its shipped animation.

**Effects** draws a GPU backdrop behind terminal text. Its `Enabled` master writes the intensity's off state, while **Intensity** offers `Subtle` (half the shader's amplitude) and `Full`; when the switch is off, the ambient choices are disabled - the reactive half below has its own switch and is untouched. **Terminal effect** offers `CRT scanlines` (a static comb, phosphor mask and vignette), `Film grain`, `Vignette`, `Aurora`, `Atmospheric mist`, `Rolling fog`, `Snowfall`, `Rainfall`, `Rising embers` (animated at 30 Hz), `Ordered dither` and `Blueprint grid` (a static dot grid on the terminal's cell pitch, legible in light mode); `Atmospheric mist` and `Blueprint grid` take the active scheme's accent, so a palette switch reaches the next frame; `Aurora` keeps its green-and-violet weather spectrum, with the accent only nudging the hue. **Scope** chooses `Panes`, `Panes and sidebar` or `Sidebar only`. The effect is painted on the pane's ground only: text, the selection, inverse cells and cells with a non-default background stay opaque, and a pane's own colour scheme supplies the base colour, so the pattern reads on both themes. It is display-only and never touches the shell or the grid; the static effect is evaluated only when the pane changes, and an animated one stops while its pane is hidden and freezes at its first frame under **Motion**'s `Off`. Glassmorphism is the Appearance tab's **Window opacity** (the whole window's alpha), not an effect row. **Agent aura** breathes a 1 px border on a pane whose agent is working or needs attention, with an amber pulse and a top-right corner flare for attention; it draws nothing while the pane has focus, at Motion Off or when the switch is off, and the atmosphere presets leave it untouched.

**Reactive effects** maps a concept to one short cue on the pane that fired it. Each rule chooses a **shape** and a **tone**: shapes are **Tint** (a wash), **Pulse** (a border pulse), **Particles** (a spark burst from the lower edge), **Edge sweep** (a border segment turning once in 420 ms), **Smoke puff** (soft particles drifting up for 1.2 s) and **Corner flare** (a top-right bloom); tones are Accent, Success, Warning and Danger, read from the active palette. Its own `Enabled` switch gates the half: off stops cues from firing while the rules are kept, and it neither touches the ambient layer nor the other switch's state. Each row picks the shape and tone (the shape's `Off` removes the rule), and there are no rules by default (eight at most). A pane cues at most three times a second; the cue is display-only and never feeds back into the concept engine. Under **Motion**'s `Off` a cue is one still border in its tone for 400 ms - no fade, no spark burst and the same three-a-second limit. The Effects and reactive rows reset with the Appearance tab.

## Reasoning

| Setting | Default | Range |
|---|---|---|
| Max turns | 16 | 1–64 |
| Max turn bytes | 65,536 | 4,096–1,048,576, step 4,096 |

These bound the Reasoning pane's retained session: how many turns it keeps and how much text one turn may carry before it is cut. Lowering them trims what the pane keeps in memory.

## Concepts

This tab lists the concept rules that are active for the terminal engine, with a button to open the visual graph editor and a button to add a rule. Each row can be enabled or disabled and deleted. Concepts are covered in [[concepts]]; nothing here executes commands — rules capture and route display content.

## Commands

Your own saved commands: a name, one line of shell text, and whether choosing it should also press Enter. They are listed in the command palette's own **Saved commands** section (`Ctrl+Shift+P`), and stored in `user://commands.json` — at most 200 entries, a 64-character name and a 1024-character command, with control characters stripped so an entry is always one line. `Run` is off for a new command, so the first time you use one it is typed at the prompt, unexecuted, for you to read before running it. `Add…`, `Edit…`, `Delete` and `Up`/`Down` manage the list; the order is the palette's order.

Choosing a saved command types it into the **active terminal pane** and nothing else. When the active pane is not a terminal (a code viewer, a note, a wiki page) the palette lists the commands greyed out with the reason as their tooltip, and refuses to send rather than picking another pane. Nothing expands: the text goes to the shell exactly as written, so `$HOME` and `$(…)` are the shell's business, not gPTY's. Saved commands are GUI-local — there is no IPC method, CLI verb or MCP tool for them, a plugin cannot supply them, and they never run at spawn (a pane's startup command is the layout/profile `launch` key, covered in [[layout]]).

## Shortcuts

Every binding the app knows, grouped as Workspace, New Panes, Panes, Keyboard Focus, and Terminal. Each group is a bordered card, and every row inside it is the chord and what it does; the chords are read from the binding registry rather than typed in, so the list cannot name a key that does nothing. The list is the in-app copy of [[keyboard-shortcuts]]; the palette's `Keyboard Shortcuts` row opens this section directly.

## About

The app version and the IPC protocol version gPTY speaks, on one line. The protocol number is useful when a CLI and a GUI from different builds disagree about the wire format. The line under it names the renderer the engine actually uses — the driver, the device, and when Godot had to fall back to a CPU rasterizer, that state. On a software rasterizer the status bar's FPS reads `… FPS · software`, because the number then measures the CPU rather than gPTY.

Below it is the README — generated from the repository's `README.md` — rendered in the panel. Every Markdown document it links (the guides, the roadmap and changelog pages, the agent rules) also ships inside the app, so a link opens that document in place instead of a browser. The two arrow buttons beside the document's path walk back and forward through what you opened; the oldest step is always the README, so pressing Back returns to the front page. A link the build does not carry is refused with a toast and the page you are reading stays. Images show as their alt text — the panel renders text, not media — and the badge header the repository's front page carries is left out.

## Global settings versus per-pane settings

| Scope | Where | What it covers |
|---|---|---|
| Global | Settings panel, `user://settings.json` | Fonts, colors, terminal defaults, shell program, global environment, FPS, window mode, window opacity, terminal padding, the Settings rail's label/icon mode, atmosphere presets, and the app link-map theme default |
| Per pane | Pane Settings popup; the Inspector's aim in `user://pane_inspector.json` | Name, attachment id, font size, environment override, type-specific view options, and the Inspector's prompt and switches |
| Workspace | More → Set Directory on the workspace row, `user://workspaces.json` | Default directory inherited by new terminals; changing it asks when the workspace holds a pane that names its own program |
| File-supplied | Layout or profile tile | Pane type, geometry, and a spawn plan (program and arguments) |
| Trust | Workspace Trust dialog, `user://trusted.json` | Approval memory for file-supplied spawn plans |

The Pane Settings popup is type-aware. For a terminal it edits the pane's name, public attachment id, font size, environment lines, launch line, own working directory, cursor shape, blink and blink speed, cursor color, beam width, underline height, scroll lines, default foreground and background colors, font file, and its own colour scheme (empty follows Settings; stored in `user://pane_schemes.json`, so a layout or profile cannot name it). The background is the terminal's own: it is written as the grid's default background (`Palette::background`), so the cells are painted on it and a resize never reveals a band of a different colour; a colour scheme's background takes it over while a scheme is set. It does **not** edit the shell program, its arguments, or tags — the program and arguments come from the creation call, a layout tile or a profile (and are exactly what Workspace Trust gates), and the launch line is how a portable profile starts something. Clearing the environment box removes that pane's override, so it inherits the global environment again.

Per-pane environment, the pane's own directory, its colour scheme and the Inspector's aim are the settings only you can supply. Environment is stored in `user://pane_env.json`, the directory in `user://pane_cwd.json` (keyed by the workspace and the pane's attachment id), the scheme in `user://pane_schemes.json` (keyed by the attachment id alone) and the aim (system prompt, auto-send, capture acceptance) in `user://pane_inspector.json` (keyed by the attachment id alone), and only the pane settings UI writes them. A saved layout or profile that carries environment has it stripped on restore with a notice — the file is never allowed to become spawn-time authority — and the Inspector's three keys are refused from files outright, so a restored pane takes its aim from your record, never from the layout; the directory is refused the same way and the workspace half of its key is generated locally, so no file can name one. Renaming a pane's attachment id moves all four entries to the new key; closing an Inspector removes its aim record, and closing a workspace removes its directories, while a restart or a profile re-activation keeps them.

Two related files are not part of settings: `user://trusted.json` holds Workspace Trust approvals, and `user://workspaces.json` and `user://profiles.json` hold the arrangements. See [[workspace-trust]], [[workspace]], and [[profile]].

## Related

[[gpty]] · [[sidebar]] · [[keyboard-shortcuts]] · [[profile]] · [[concepts]] · [[workspace-trust]]
