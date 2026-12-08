---
title: gpty v0.8.9
date: 2026-12-08
---

v0.8.9 is the performance and power release: Settings gained a Performance section whose preset is
derived rather than stored, every row carries its measured impact, and the three presets now have
published memory prices. A backgrounded window learned to cap its own frames and stop animating,
a renderer change can restart the app in place instead of asking you to quit, and the vault graph
can render small and upscale through FSR. Chrome became readable over whatever colour you choose
for the title bar, and the release tooling grew gates that refuse stale screenshots, invisible
widgets and hand-driven approvals.

<!--more-->

![A fresh launch on v0.8.9](/images/v0.8.9_1.png)

**The Performance section, and a preset that is a conclusion.** One rail entry holds the whole
quality surface: renderer, the vault graph's anti-aliasing, render scale, upscale, glow and fog,
Max FPS, V-Sync, low-processor mode with its sleep slider, the unfocused cap and the status-bar
FPS switch. Each row carries a small `GPU` / `VRAM` / `CPU` / `Power` / `Restart` tag - hover
spells them out - and the Preset row never stores anything: it reads Quality, Balanced or Memory
saver when your settings match the table, and Custom the moment they do not, so experimenting with
a single row cannot silently orphan you from the preset you think you are on.

![The power rows: low-processor mode, the sleep arithmetic, the unfocused cap](/images/v0.8.9_2.png)

**Every preset now has a published price.** The README's cost table moved to per-preset
measurements: cold first launch and warm idle, median of three - Quality 1227 / 806 MB, Balanced
1237 / 813 MB, and the Compatibility-based Memory saver 387 / 324 MB, the same third-of-the-memory
gap the renderer bake-off showed, now selectable inside the app. The numbers are what make the
Memory saver a measurement rather than a guess, and the `7 ms sleep = at most 143 idle wakeups/s`
line puts the low-processor trade the same way.

**Backgrounded means spending less.** The Unfocused FPS row (default 30) caps an unfocused or
minimized window's frames, and the clock, the agent badge and the orbital graph pause while the
window is behind. Cursor blink keeps its rhythm at the capped rate.

**The graph renders small and grows back sharp.** Graph upscale joins render scale on the graph
rows: where the Forward+ renderer supports it, the vault graph can draw at 75 % and upscale
through FSR 1.0 instead of Bilinear. Measured at that scale the FSR pass costs at most 0.07 ms a
frame; Bilinear stays the default because the thinnest far links dash under FSR at the deep zoom,
and the preview column in Settings - a static eight-note fixture graph that answers your scale,
upscale, MSAA and fog rows without ever opening a vault - is where you can see the difference
before committing to it.

![The Performance section with its scratch-graph preview at 75 % and FSR](/images/v0.8.9_4.png)

![The Planetary map at 75 % with the FSR upscale](/images/v0.8.9_3.png)

**Restart applies startup-only changes in place.** Changing the renderer writes a pending state
and the Restart button appears beside "Restart to apply": a consent card names your busy panes,
the app saves settings and workspace, launches its successor with only your own arguments, and
quits - AppImage or executable on Linux, `open -n -a` on macOS, `start` on Windows. The successor
waits for the predecessor to actually exit before reading the stores, which closes a Windows race
that could catch a vault database mid-write.

![The restart consent card over a busy pane](/images/v0.8.9_5.png)

**Chrome takes readable ink over your colour.** The title-bar colour is yours to choose, and the
app takes it seriously now: the `gPTY` wordmark, every pane's title and the window and pane bar
controls derive an ink that clears 4.5:1 against whatever sits under them - your palette's ink
while it works, the other palette's when only that does. A light bar under dark chrome stopped
washing the product name away, and a pressed radio under the pointer in Light mode stopped
painting white on white.

![A user-light title bar under dark chrome: brand, pane titles and controls stay readable](/images/issue-v0.8.9-brand-contrast.png)

**The gates learned to distrust themselves.** Three releases taught the same lesson - a capture
proves the pixels repeat, not that the app is in them - so the release machinery now refuses the
failure modes by name. Preflight fails a release whose committed screenshots predate the newest
UI commit (the v0.8.8 set showed the previous version number for a day before a human noticed).
The capture harness refuses a settings frame that draws a label under four pixels - a replay of
the old clipped impact badge makes it name ten slivers by themselves. And `scripts/release-watch`
owns the three release-run verbs the v0.8.8 cut did by hand with throwaway watchers: follow the
tag's build, approve the `release` environment through the endpoint that actually records it and
read it back, and audit the six published assets by digest rather than by exit code, because an
empty attestation verify passes with nothing.

Under the same lamp: the waiting-restart and Wayland screen-index log floods are gone, closing a
window with an open orbital graph no longer errors per note or segfaults, `daemon stop` exits a
Windows GUI that was running the full smoke, a raw push cannot quietly record the maintainer as
the last pusher anymore, and `scripts/pr open` ends with the pull-request URL instead of gh's
preview boilerplate.
