---
title: gpty v0.8.7
date: 2026-11-29
---

v0.8.7 is the finish pass on the visual identity. The app's motion becomes one policy instead of a
per-surface habit, the terminal ground can carry its scheme's own gradient, floating surfaces sit
above the page, a focus change is findable, and Settings stops naming a preview and plays it. The
vault graph gains depth travel and a theme system, the sidebar gains a third position, and the
effect table grows from two entries to five with a scope that reaches the sidebar.

None of it is a skin over the same behaviour: every animation reads the one Motion setting and Off
is a defined still frame, not a hope that nothing is mid-tween when a capture lands.

<!--more-->

![A fresh launch on v0.8.7](/images/v0.8.7_1.png)

**Motion is one policy, and Off is a picture.** `UiMotion` is the one clock. The agent badge, the
Getting Started keycap, the toast, the animated effect field, a reactive cue, the focus border and
every arrival take their duration from it and connect `settings_changed`, so a saved change reaches
the next frame without a restart. Off's result is defined per surface: the badge stops at its
phase-0 silhouette, the guide freezes at step 0 with every character drawn, the grain field renders
phase 0 once, a cue is a still 2 px border in its tone, and an arrival draws its final frame in one
frame. Subtle and Full share those declarations - only the declared overshoot differs.

The Getting Started guide now types each chord and caption in at 36 characters/s, set in full first
so a reveal clips drawing and never reflows. Hiding the guide completes the reveal, and a click on
the keycap mid-word finishes the word and spawns exactly once.

![The Getting Started step mid-typewriter](/images/issue-v0.8.7-guide-typewriter.png)

New chrome arrives instead of snapping: the shared empty state, a created sidebar row and the
incoming Settings section fade in over 120 ms with a 4 px rise at Full and a stagger capped at three
rows. A first render, a renumber, a switch and a restore fade nothing. The small chrome follows: the
search strip, scroll chevrons, scrollback indicator, divider hover band and the sidebar's mode
change all ramp, and an interrupted ramp resumes from the alpha on screen.

![A pane's empty state mid-fade beside a settled one](/images/issue-v0.8.7-chrome-arrival.png)

**The ground and the page.** `Settings -> Appearance -> Terminal backdrop` adds a two-stop gradient
taken from the active scheme: the stop is 6 % of the way toward white on a dark ground (toward black
on a light one) and the bottom is the exact scheme background. It is one per-vertex-coloured quad,
so the GPU interpolates it with no shader, texture or translucency, and default-background cell runs
skip their band while ANSI, inverse and selection paint as before. The shipped default foreground
measures 16.67:1 on the flat ground and 15.22:1 on its stop.

Floating surfaces get one elevation rule - an 8 px contact shadow at offset (2, 4) and a 1 px inner
top rim - applied to the command palette, the Settings card, Pane Settings, the concept-graph card
and toasts. A focus change now sweeps the pane's border in over 140 ms; the grid, text and every
rect stay put because the border is drawn over the overlay, not laid out. That row also fixed a real
hole: `focus_entered` previously triggered no overlay repaint, so the border only appeared at the
next cursor blink.

![The same terminal flat and with the gradient backdrop](/images/issue-v0.8.7-backdrop-gradient.png)

![The command palette's contact shadow over a terminal](/images/issue-v0.8.7-elevation.png)

![The new pane's border mid-sweep](/images/issue-v0.8.7-focus-sweep.png)

**Settings shows what it sets.** The eight-tab bar is gone. Settings is a 148 px rail of section
rows beside an independently scrollable content column, with a sticky header carrying Reset, Back
and Forward, and 232 px of live preview when the card has room. The card is 960 wide.

Every transition picker now has a Play button, and every ambient effect and reactive rule plays on
the same sample - a scratch control carrying a terminal ground, never a pane body - through the
shipped `PaneTransitions` and `EffectSurface`, so the preview is the implementation, not a copy. A
property edit reaches the next preview without a save, and Off leaves the ground.

![The Settings rail beside the System section](/images/issue-v0.8.7-settings-rail.png)

![The Pop transition pinned mid-play on the Motion sample](/images/issue-v0.8.7-settings-preview-motion.png)

**Five effects and a scope.** `Vignette`, `Aurora` and `Ordered dither` join `CRT scanlines` and
`Film grain`, all behind `preload` constants - a profile or plugin names an id, never a path.
Vignette and dither are static and redraw only on a pane change; grain and aurora run at 30 Hz in a
half-resolution buffer. Every entry declares a measured frame budget: on the RTX 5070 Ti at 1080p
and 4K on both renderers, every delta was at or under the harness's ~0.2 ms floor, so the table's
positive floor is 0.05 ms.

`Settings -> Appearance -> Effects` also gains a scope - panes, panes and sidebar, or sidebar only.
The sidebar gets its own effect host under the rows, with text and row surfaces opaque, and the
scope gates the pane layer even when a pane's own picker names an effect.

![The aurora effect on the Effects preview sample](/images/issue-v0.8.7-settings-preview-effect.png)

![The grain effect limited to the sidebar](/images/issue-v0.8.7-effect-sidebar.png)

**The sidebar has three positions.** Expanded is the full 180 px column; Icons is a 48 px rail whose
icons open one section flyout at a time without reflowing the pane grid; Collapsed is the 20 px
handle. `Ctrl+Shift+B` cycles them and the System tab's Sidebar row sets one directly, each mode
naming itself in its tooltip and accessible name.

![The icon rail and the Workspaces flyout](/images/issue-v0.8.7-sidebar-icons.png)

**The vault is deeper.** The orbital map's camera is 55° perspective instead of orthographic, zoom
is the world height at the orbit target, and Shift+wheel or Page Up/Page Down travel the target
along the camera's forward axis by 12 % of the visible height. Per-node units-per-pixel keeps drag
and hit-testing truthful at depth; the Orbit toggle is gone in favour of the one Planar/Orbital
button.

The graph also owns a theme system. `graph_theme.gd` is a closed table with a dark and a light set
per theme, and the first theme is Planetary: notes as lit worlds with deterministic hues, tilted
rings on the busiest notes, a starfield, gold accents on the related edges and stronger glow and fog.
The theme is per pane, with a **Link map theme** row in Pane Settings.

![The orbital map after an orbit and a depth travel](/images/issue-v0.8.7-graph-depth.png)

![The Planetary theme on the orbital map](/images/issue-v0.8.7-graph-planetary.png)

**The concept graph.** The selected node's ring is the theme's - one 2 px accent outline shared by
the title bar and body, so selecting never resizes a node - and the keyboard focus ring is the same
accent instead of the engine's stock blue. A new Frame All button fits the canvas at any zoom. Adding
a node now lands it under the pointer: the draft position used a half-viewport offset instead of
`GraphEdit`'s own formula, so at 50 % zoom a right-click placed the node off the canvas.

**Small fixes that matter.** Input now refuses once the PTY writer is gone: a write error closes the
ingress and `send_text`/`send_line` answer `false`, so `inject` and `broadcast` stop claiming
delivery for bytes no thread will write, while the read side still drains to the exit code. A window
moved to another display re-resolves its frame cap and every pane's cadence within two seconds
instead of keeping the launch display's rate. The capture gate now compiles the harness and refuses
a frame whose arrival is still running, and the site's `security.txt` is in the Pages artifact
instead of answering 404.

**A build that names itself.** `gpty-core` exposes `BUILD_VERSION`, filled from
`GPTY_BUILD_VERSION` by its build script (with `rerun-if-env-changed`, so a cached target cannot keep
yesterday's stamp), and the GUI's About tab, the IPC version reply and `gpty version` all read it. A
nightly is `0.8.7-nightly.YYYYMMDD+g<sha>`, and bug reports can name it. The release pipeline also
publishes a rolling nightly prerelease with its own attestation bundle, an SBOM that names all 145
compiled crates and digests every shipped file, and a machine-readable licence map (`REUSE.toml`)
enforced by `reuse lint`.

**Release**

- Download the standalone builds from [GitHub Releases](https://github.com/godot-pty/gpty/releases/tag/v0.8.7).
- Full changelog: [Changelog](https://github.com/godot-pty/gpty/blob/main/docs/content/docs/changelog/v0.8.7.md).
- Source: [github.com/godot-pty/gpty](https://github.com/godot-pty/gpty).
