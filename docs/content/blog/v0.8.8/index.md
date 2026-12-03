---
title: gpty v0.8.8
date: 2026-12-03
---

v0.8.8 is the UI consistency pass: every button, row and card is built by one factory, Settings
rows sit on one aligned grid, the Settings rail and the sidebar fold with the same vocabulary, the
collapse caret says where the next click lands, and the titlebar carries the product's own name and
the workspace you are in. The atmosphere family arrives early: the effects table grows to eleven
entries, all tinted by the active scheme, with rows queued for v0.8.10 landing in this build. A
layout regression is now a script result instead of a screenshot review.

<!--more-->

![A fresh launch on v0.8.8](/images/v0.8.8_1.png)

**One factory builds every control, and a gate keeps it there.** `UiWidgets` is the single
constructor set for buttons, fields, pickers, switches, rows and cards; every control it builds
carries a stamp, and `scripts/check-ui-widgets` fails a raw control constructor anywhere under the
app's scenes unless the line names a reviewed exception. The gate also sees a hand-built copy of a
factory composite - a caller writing the icon-plus-text row by hand now gets named as a finding -
so the sidebar action, the Settings rail row and the pane-card row are literally the same widget,
glyph and text centered as one group.

![The pane settings card built through the factory](/images/v0.8.8_3_v088-pane-settings.png)

**Settings rows are one aligned grid.** Every section packs its fields onto a single measured label
column, two short fields per band, full-width rows where a field needs it, and the same grid reaches
each pane's own settings card. Motion and Effects gained master switches that disable - and dim -
only their own rows below, and their choices became horizontal radio groups instead of dropdowns
doing a switch's work. Placement follows what a setting changes: window opacity moved to Appearance
beside the backdrop it matches, the cursor shape returned to a dropdown, and the Add/Edit Concept
form is a Save/Cancel dialog that frees itself on Escape instead of parking a hidden copy.

![The Settings card on the System section](/images/v0.8.8_6_settings.png)

**Every section fits the smallest window.** At the 560x340 floor the System section used to hold
itself open with a hint sentence that could not wrap; now the hint takes the remaining width, the
band packer measures a pair against the width it is really offered, and a band that cannot fit two
rows moves the second underneath instead of widening the card. Shortcuts descriptions wrap, concept
rows ellipsize with the full rule on hover, and the floor walk covers every section.

**The two rails are one widget.** The Settings rail takes only its labels' width when the card has
room and folds to an icon column when it does not, sharing the sidebar's fold vocabulary and spaced
on one shared step. The System tab lists both widths on their own rows - `Sidebar:` and a new
`Settings pop-up:` picker that folds the rail live and stays in sync with its caret.

![The Settings navigation rail expanded](/images/v0.8.8_7_settings-rail.png)

![The Settings rail folded to its icon column](/images/v0.8.8_8_settings-rail-icons.png)

**The sidebar has two positions and one caret between them.** The collapsed 24 px handle is gone:
expanded shows a single caret pointing left, the icons rail a single caret pointing right, both in
the plain glyph ink like every other sidebar icon, and the header control, `Ctrl+Shift+B` and the
System tab's `Sidebar:` row all toggle the same pair.

![The expanded sidebar with its collapse caret](/images/v0.8.8_13_sidebar.png)

**The titlebar says who and where.** The 30 px bar is a brand cluster - the app mark, the `gPTY`
wordmark and a pill naming the active workspace - with the pill's tooltip and screen-reader
announcement following workspace switches, renames and restores. On a narrow window the bar drops
the pill first and the wordmark after it; the window controls stay its only stops.

![The borderless window, branded, on the desktop](/images/v0.8.8_2_titlebar.png)

**The agent badge reads on any title-bar colour.** The four state tints are graded against the
badge's own contrast plate rather than whatever colour the user chose, so a light bar cannot wash a
state away, and the needs-attention pulse keeps its tint above the contrast floor while it breathes.

![The four badge states on a light title bar](/images/v0.8.8_5_v088-badge-contrast.png)

**Headings and fenced code render through one Markdown renderer** on the About page and in every
Markdown surface - the same component, the same colours, both palettes - and the release's own
captures pin the first heading and its fenced block in dark and light so the fence never lives
below the fold unseen.

![The fenced block on the dark palette](/images/v0.8.8_10_settings-about-fence.png)

![The fenced block on the light palette](/images/v0.8.8_11_settings-about-fence-light.png)

**The atmosphere arrives early.** The effects table carries eleven entries: smoke, blueprint, fog,
snow, rain and ember joined CRT scanlines, film grain, vignette, aurora and ordered dither, and
every animated shader takes the active accent - aurora dropped its hardcoded teal, and embers
deliberately stay warm under every scheme. The first weather cuts were reworked after live use:
rain bars and lattice-centred snow blobs traced to constants sized against oversized hash cells, so
the fields now jitter their feature centres inside finer cells, slant rain in two hashed layers,
let embers meander and cool as they rise, and fade every field through its wrap edges. Smoke washes
with a one-level domain-warped gradient noise - the two-level warp looked the same at ambient
amplitude and measured 781 us at 4K; the shipped one costs 156 us. The preset row above the pickers
ships three presets; the Aurora preset was dropped and its look stays reachable through the pickers.

![The Appearance tab with the aurora atmosphere applied](/images/v0.8.8_1_v088-settings-atmosphere.png)

![Snowfall over a working terminal](/images/v0.8.10_4_effect-snow.png)

![Rainfall, slanted and two-layered](/images/v0.8.10_5_effect-rain.png)

**The layout audit is a script.** `scripts/ui-capture --audit-layout <state>` prints every section's
available width, its bands and each row's own minimum with the label and control positions, and
exits non-zero when a row does not fit the width it was offered - the measured shape of the overflow
this release closed, kept closed by a command. The focus audit can now tell an arrow-reachable radio
option from a mouse-only oversight by its named declaration, and the ten release surfaces report
`unaccounted=0`, `unnamed=0` and `reached == focusable`.

**Small fixes that matter.** A pane's own `max_fps` survives the next settings save instead of being
overwritten by the global value. The search strip closes from its own right-hand button instead of
leaving Escape as the only door. A stretched `CheckButton` drew its switch at the row's far edge and
shifted its label on hover; the factory now shrink-wraps every toggle, so the switch sits beside its
words and a hovered checked toggle stays put. The empty workspace stops explaining itself twice: the
guide's two redundant headings are gone, its hero keycap answers a real click, and every pane type's
empty state carries one heading.
