---
title: "Roadmap details - DOCS"
weight: 900
build:
  list: never
---

Every DOCS row, by ID and in allocation order. The queue and its priority live on the release chain pages; this page is the evidence behind each row.

## DOCS-1

**Documentation hub** - docs sidebar restructure (crate READMEs under Overview), dev setup
consolidated into CONTRIBUTING.md

Commits: d17bac7

## DOCS-2

**Documentation overhaul** - MCP integration, crate README accuracy, testing guide with explicit
gaps

Commits: d17bac7

## DOCS-3

**ADE boundary & security rules in AGENTS.md** - layer model, non-goals, and OSC/plugin/broadcast
constraints (the "why not" record).

Commits: d17bac7

## DOCS-4

**Docs site** - the security policy is published (threat model, supported versions, reporting), the
GPL text and the license exceptions are rendered as pages, and the docs build verifies the mirrored
README actually baked into the overview (a wrong mirror fails the deploy instead of shipping
silently). Also shipped without a roadmap item.

Commits: d17bac7

## DOCS-5

**Stale `get_grid_rows()` references in the FFI docs** - closed: the three prose names are the real
ones, and the class is now unavailable to the next writer. `crates/gpty-gdext/README.md`'s tips
bullet and the `start_shell` / `get_grid_generation` doc comments name `get_rows()`/`get_cols()`
(ints; `0` when the lock is unavailable or no shell has started) and `get_grid_updates_packed()`,
whose lock-unavailable answer is an empty `Dictionary` - the old prose said `[]`, which was wrong
about the fallback as well as the name. The fix that outlives the typo is
`scripts/check-ffi-surface`'s new docs pass: a backticked `name(...)` in the crate's README or in
its `///`/`//!` comments must be an export, a plain `fn` in the crate, or a `DOC_ALLOWED_NAMES`
entry (the four Godot callbacks, `state_dir` from gpty-ipc, and `IpcServer::serve` - each with its
reason, the fail-closed shape `INHERITED_MEMBERS` already had). It found a second name on its first
run and reports the mutation that proves it bites: 78 doc names checked, `get_grid_rows()` fails it
with "not an export of this crate and not a plain fn". The crate README's mirror under
`docs/assets/repo/` moved with it, because `docs/setup.sh` copies that file verbatim at site-build
time.

Commits: d17bac7

## DOCS-6

**Wiki security notes in AGENTS.md** - vault content is user data but untrusted input to the
renderer: sanitized Markdown pipeline only; wikilinks resolve within the vault (no arbitrary file
reads). AGENTS.md now states the rule where the other security constraints live (the "Layout restore
trust" bullet) and beside the link vocabulary (the wikilinks bullet): note text reaches only the
sanitized Markdown pipeline, a mention is rendered by that renderer from the note's own text as a
percent-encoded `gpty-note:` URL (label escaped, scheme emitted by no other path - a document's
Markdown link still admits only http/https/mailto), `MarkdownView` announces the click instead of
opening anything, `vault_link_resolve` maps the target to a note in the index rather than a path,
and the pane opens it through `vault_note_read` - the same containment, 1 MiB cap and regular-file
gate as any other note read. The pane bullets carry the operational half (the parser's
fence/span/escape rules, ambiguity never silently picked, the panel's display caps) so a later
change has one place to read before touching it.

Commits: d17bac7

## DOCS-7

**The v0.7.1 changelog names the terminal selection fixes** - written 2026-11-01 as
`docs/content/docs/changelog/v0.7.1.md` (weight 0) and linked from `CHANGELOG.md`, with `docs-check`
holding the index and the page directory in bijection. It covers these user-visible changes from the
2026-10-26 fix: a bare `Ctrl` or `Shift` no longer snaps a scrolled-back pane to the bottom, so
`Ctrl+Shift+C` on scrollback works; the selection now stays on its text when the view scrolls
(wheel, PageUp/PageDown, search jump) and when output arrives, instead of holding a fixed screen
row; copy reads grid rows, so a selection scrolled out of view still copies in full; wrapped lines
copy joined instead of gaining a newline at each wrap; and the selection is dropped when the
terminal width changes or an app switches to the alternate screen (alacritty's rule - the old
highlight silently survived and landed on different text). Evidence: `term::tests::selection_*`
(view scroll, output at the bottom, output while scrolled back, off-screen copy, mid-drag rotation),
the `test_copy_routing` / `test_keyboard` / `test_gdext_ffi` GUT coverage, a live-pane smoke with a
real shell, and a full `./scripts/ci-check` run. It also covers the escape-string guard (**A program
can grow the GUI's memory without bound by opening an escape string and never closing it**): a
pane's output can no longer hold the grid's parser inside an OSC and grow the GUI, because the
string is closed at 64 KiB - on Linux and macOS, where gPTY sees the child's bytes directly. The
same page covers **A program can create panes without limit through the control socket**: a window
now holds at most 96 live panes across its workspaces, `new-pane`/`pane-run` past that answer with
the limit instead of starting a process per call, and a layout or profile with more tiles restores
what fits and says how many did not. It also names the v0.7 page's two store-and-log items: a store
written by an older build is repaired to owner-only when it is next read, the user directory is kept
at 0700 with its log files at 0600, and an agent backend's stderr no longer reaches the console or a
log file at `warn` (it is sanitized, bounded, `debug`-level, and shown in the failure message
instead). And it records the control-surface work closed the same day: `new-pane --split` places the
new pane on the named side (falling back to the larger-axis split when the grid cannot honour it), a
handler refusal reaches the CLI and MCP caller as its own sentence
(`error: rpc error -32000: Pane 'x' not found`) rather than a stringified JSON envelope, an MCP tool
failure is a successful response with `isError: true` and the sentence in `content` instead of a
protocol error, and the unused `gpty-ipc` typed request models are gone so the handlers'
`params.get(...)` keys are the wire vocabulary. The page must also name the two user-visible changes
this release's security rows added: `vault search`/`vault read`/`vault weight` now answer only for a
vault the user has opened in a Wiki pane's settings (a refused root says `not registered` and how to
fix it), and a media file that claims a pathological sample rate is refused with `too_large` instead
of decoding. One more user-visible fix belongs on that page: the close confirmation now also asks
when a terminal's I/O task has died while its child is still running — previously that pane read as
idle and closing it killed the surviving process group without a question. It also carries the two
fixes closed the same day (the Windows pipe claim and the non-blocking seek), the release asset set,
and the workspace-directory, Inspector-aim and profile-provenance work from the `v0.7.0..HEAD`
commit range.

Commits: 02343a4, 3823302, a2c5002, 20a903a, 69f1db3, e158f5f, 9630fb5, df2ba34

## DOCS-8

**The README and docs home show a scripted demo, not a screenshot** - `scripts/record-demo <scenario>`
launches a sandboxed gPTY (own data dir, HOME and IPC socket), seeds a workspace, drives it with the
`gpty` CLI the way an agent would, records the window with ffmpeg and burns in captions; output is
`docs/static/images/demo-<scenario>.{gif,mp4,webm}`. The README embeds the GIF; the docs home plays
the WebM/MP4 through a `video` shortcode. It simulates no keyboard or pointer input. Re-record it
when the UI changes. The two scenarios this row shipped (`hero`, `tour`) were replaced by seven
named ones in **Demo videos: one per workflow, not one hero GIF**; `demo-hero.*` is deleted, and
`demo-tour.*` now plays from the v0.7.2 post instead of the docs home. Found while building it: a
pane strips `GPTY_SOCKET`, so a CLI typed into a pane reaches whatever owns the default socket; the
script exports it from the sandbox's `.bashrc` so a recording can never drive a real session.

Commits: e090bfb, 6cecfd6, f6ff07a

## DOCS-9

**The v0.7.2 changelog records the hygiene work and the runtime fixes** - release-time work: write
`docs/content/docs/changelog/v0.7.2.md` and link it from `CHANGELOG.md`. Lead with the fixes a user
can act on - the Knowledge Base profile opens again, a `res://`/`user://` value is no longer
accepted where a real path is required, and the media pane no longer retains its read buffer per
open - then say plainly that the rest of the release is hygiene with no user-facing change and cover
what a reader can act on: the `v*` tag ruleset, the dependency-source and licence policy
(`deny.toml` and its CI job), OpenSSF Scorecard and the dependency-update bot, the fuzz targets and
how often CI runs them, and the `unsafe` fencing rule that now fails a build rather than a review.
Shipped 2026-11-02: `docs/content/docs/changelog/v0.7.2.md` is the page
(`title: "v0.7.2 - 2026-11-02"`, weight 0, with the ladder shifted one slot - v0.7.1 takes 10,
v0.1.0 160), linked first from `CHANGELOG.md`. It opens with the three fixes a user can act on - the
Knowledge Base profile opening again, a `res://`/`user://` value refused where a real path is
required, and the media pane no longer retaining its read buffer - states plainly that the rest is
hygiene with no runtime delta, and covers every item this row named: the `v*` tag ruleset (signed
tags required, org-admin bypass, `git tag -s` and `git tag -v` before the push), `deny.toml` with
its `cargo deny check` step and CI job, OpenSSF Scorecard (first baseline 7.7 overall,
Branch-Protection 6/10) and the grouped weekly dependency-update bot, the seven fuzz targets with
the per-PR build and nightly five-minute runs, and the `unsafe` fences (the two lints in five
crates, the CLI's `forbid(unsafe_code)`). The rest of the release a reader can act on is recorded
too - `main` protection, the docs-only path split, the cache-key and FFmpeg-prefix fixes, the
`tempfile` artifact guard, the citation gate, the MCP registry trigger, the Windows `--tests`
cross-check, the README badges and the docs-site icons, and the `gut-check` watchdog with its stall
attribution. `python3 scripts/docs-check` is green over the index/page pair, the weight ladder and
the citation set.

Commits: 39085e9, 81809dc

## DOCS-10

**The docs site still showed Hextra's favicon and had no Reddit link** - replaced the theme's
favicon set with the app icon. `assets/site-icons/` now holds `favicon.ico` (the app's 7-size ICO,
16-256), 16/32 PNGs, a 180px Apple touch icon, 192/512 Android icons, a traced `favicon.svg`
(potrace over the blue linework, 1.7 KB, so `/favicon.svg` is not the theme's mark), and
`site.webmanifest`; `docs/hugo.yaml` mounts the directory as a second `staticDir` and
`docs/layouts/_partials/favicons.html` is the one place the links are declared. The navbar gains a
Reddit icon left of GitHub. Because the pinned Hextra v0.12.3 has no remote icon provider (that
landed in v0.13.0), the Simple Icons `reddit` SVG (CC0) is vendored in `docs/data/icons.yaml` - a
build-time CDN fetch would add an unpinned dependency to every docs build, against the repo's
supply-chain rule. Verified by a full `hugo` build: every copied icon hash matches
`assets/site-icons/`, the head links are the new five, `/favicon.svg` is the trace, and the navbar
renders both `reddit` and `github`; `assets/site-icons/**` is in the Docs workflow's paths, both
code-workflow `paths-ignore` lists, and `ci-check`'s docs class, so an icon-only change is validated
by the build that consumes it.

Commits: 2ba3a60

## DOCS-11

**The v0.8.0 changelog records the audit baseline and the design system** - released 2026-11-06:
`docs/content/docs/changelog/v0.8.0.md` (linked from `CHANGELOG.md`; the weight ladder moved up one
step for every existing page so the new one takes 10, because Hugo reads `weight: 0` as unset and
dropped the page out of the section nav - caught by a local `hugo` build, not by the gates) covers
the re-baseline and the 21-state capture harness, the token module and the one `Theme`, the UI scale
and its window cap, the dark/light palette with `Appearance: follow system`, the accessibility
surface and its AT-SPI probe, the icon-button treatment and the picker frame, the keyboard rings,
and the fixes the audit's findings became. Six captures of the finished surfaces ship -
`v0.8.0_1.png` (a fresh launch) through `v0.8.0_6.png` (the four agent badges) - every one taken by
`scripts/screenshot-gpty` in its sandbox, and `docs/content/blog/v0.8.0/index.md` carries the
narrative.

Commits: 6cecfd6, ae22ac5, 697125c

## DOCS-12

**The v0.8.1 changelog records the chrome, palette and discoverability work** - released 2026-11-10:
`docs/content/docs/changelog/v0.8.1.md` (linked from `CHANGELOG.md`; the weight ladder moved up one
step for every existing page - 190 down to 20 - so the new page takes 10) covers the three-control
pane bar and its one action menu, the 15-entry palette with its glyphs, chords and keyboard cursor,
the saved-command store and its Settings tab, the Add Pane header and help table with the About
shortcut list, the search strip's `n/m` count and the toast contrast, the Feedback row, the
return-to-live-output chevron, the window and toolbar keyboard rings, the scrollbar geometry, the
`ExternalLink` refusal path, both stores' `.corrupt` recovery, the fitted spawn size, and the IPC
refusal-code rule; the captures are `v0.8.1_1.png` (home), `v0.8.1_2.png` (the palette with saved
commands), `v0.8.1_3.png` (the search strip), `v0.8.1_4.png` (the Add Pane help table),
`v0.8.1_5.png` (the four badges) and `v0.8.1_6.png` (return to live output).

Commits: 6cecfd6, e81de90, 88b9b06, aea17ed, 0b50855

## DOCS-13

**The v0.8.2 changelog records the interaction and responsiveness fixes** - released 2026-11-12:
`docs/content/docs/changelog/v0.8.2.md` (linked from `CHANGELOG.md`; the weight ladder moved up one
step for every existing page - now 200 down to 20 - so the new page takes 10) covers the
empty-workspace shortcut guide and its keycap action, the explicit workspace and pane close
affordances with the zero-workspace first run, the seeded default layouts and plugin-profile
uninstall, the active-pane, close-fallback and empty-restore repairs, the clamped dialogs, the flood
cadence under typing, the workspace-switch cost and its measured fixes, the FPS-only status bar, and
the sidebar rename and centering repairs.

Commits: 8dc74eb

## DOCS-14

**The IPC page says event subscribers receive agent state and the OMP event set** - fixed 2026-11-14
(build 0.8.3). `docs/content/wiki/gpty/ipc.md`'s second-socket paragraph now names the three types
`GptyTerminal.emit_event` actually fans out - pane spawn, pane kill and concept matches, a
notify-only match included - and says `state.declared` and the `omp.*` submissions are consumed by
the GUI's drain (Reasoning pane, agent-state badge) and never queued for a subscriber, leaving the
fan-out extension to the v0.10 row **Nothing streams workspace, pane and agent state to a
consumer**. `docs/content/wiki/gpty/omp-events.md`'s Vocabulary section carries the same
clarification where the event names are listed, so a reader of either page gets one answer. Gates:
`./scripts/build-wiki --check` (bundle rebuilt, 52 notes) and `python3 scripts/docs-check`.

Commits: 84013e8, 8572362

## DOCS-15

**The v0.8.3 changelog records the remaining window and pane work** - shipped 2026-11-14 with the
release. `docs/content/docs/changelog/v0.8.3.md` is linked from `CHANGELOG.md` and covers every item
this row named: the small-window layout (cards clamp, titles ellipsize, the sidebar scrolls, floor
560x340), the foldable Workspaces/Profiles/Panes sections (persisted in `sidebar_folded`), the
resize cursor and drag band, the spawn-cost and workspace-switch work, the toast queue (every
message in turn, bounded at eight), the two scroll chevrons and the terminal's jump-to-start arrow,
the pane-configuration verbs (`new-pane --setting` / `pane-set` / `pane-settings`, one vocabulary,
user-owned keys refused, the answer reads the pane back), and the row-granular repaint - plus the
pane move, `pane-view`, the Inspector backend dropdown, the first-switch primer and the OMP channel
fix the commit range added. The blog entry `docs/content/blog/v0.8.3/index.md` carries four
captures: `v0.8.3_1.png` (fresh launch), `_2.png` (Workspaces and Profiles folded), `_3.png` (four
panes at 560x340) and `_4.png` (the terminal's two chevrons). The changelog weight ladder was
shifted one slot so the new page sorts first (v0.8.2/v0.8.1/v0.8.0 now 20/30/40; unique 10..210
across 21 pages). Gates: `python3 scripts/docs-check`, `./scripts/build-wiki --check` and
`./scripts/ci-check`.

Commits: 8dc74eb, e0d1088, 6dd2b15, 4d035b5, b823d5f, 84af2bf

## DOCS-16

**The profile docs say one built-in and still describe the pre-plugin split** - fixed 2026-11-15
(build 0.8.4). `docs/content/wiki/gpty/profile.md` now describes two shipped profiles
(`Agent Workspace`, `Knowledge Base`) in `res://profiles.default.json`, wires the Agent Workspace to
`agent-terminal`/`agent-inspector`/`agent-reasoning`, and frames it as core geometry rather than an
OMP feature ("its terminal is a plain shell, and the Inspector's default backend happens to be OMP,
the first adapter the observability panes support"). The installed-with-a-plugin paragraph lists
`godot-pty/gpty-omp`'s **OMP Workspace** beside its single-pane **OMP** launcher with its own
`omp-ws-*` ids, keeps the `godot-pty/gpty-agent-workspace` / `gpty-knowledge-base` twins and the
"does not install the OMP event extension" caveat, and its Automation section is a plain
`gpty profile save\|load\|list` block with the `profile-*` MCP tools (the "layout commands operate
on profiles" preamble is gone). `docs/content/wiki/panes/reasoning.md` names the default source
`agent-terminal`, calls the stream an agent session, and says the session id is the envelope's
`omp_session_id`; `docs/content/wiki/panes/inspector.md` no longer claims to attach to "the OMP
conversation", and its Backends table now matches the three the panel offers (`omp`, `cli`, `mock`)
with a paragraph on the `GptyAi.list_backends()` dropdown, the ` (not found)` suffix and the kept
`Custom: <value>` row. `docs/content/docs/agents/inspector-reasoning-omp.md`'s two identity rows are
generic while the `@gpty/omp-events` row and the `omp_session_id` bullet stay adapter-accurate.
`godot/knowledge.json` regenerated: `./scripts/build-wiki --check` OK (52 notes, version
`7524e18476d60592`), `python3 scripts/docs-check` OK (193 files / 580 roadmap rows). The README's
five-preset paragraph is **The README's persistence and shipped-preset paragraphs describe v0.4**,
not this row.

Commits: 6232fd3, 6cecfd6, a2bfbb3

## DOCS-17

**`pitfalls.md` is 126 flat bullets with no index by failure class** - fixed 2026-11-15 (build
0.8.4): the 126 bullets that were flat now sit under `## By defect class` and one of the 14
`### <id>` headings (the old `## Agent tool notes` section is gone; each bullet's text is
byte-for-byte unchanged and its order inside a class preserved), and the CORE fix added a 127th
input-backpressure bullet under `unbounded`. Distribution of the 126: wrong-constant 18,
silent-failure 17, missed-call-site 14, input-ownership 11, untrusted-input 10, stale-state 10, race
10, unbounded 7, platform-parity 7, one-fact-two-copies 7, lifecycle 7, gate-lies 5, doc-drift 2,
external 1. The guide's control map links each prose-only class to its heading. Verified by a sorted
bullet-line diff against the previous file (identical) and 14 headings; `python3 scripts/docs-check`
validates the anchor links.

Commits: d1ccbbb

## DOCS-18

**Two demo clips show the command line the script no longer types** - recaptured 2026-11-16 (build
0.8.4) for `showcase`, `cli-view` and `profiles` from `scripts/record-demo` on this tree. The clips
now type `gpty new-pane -t cli_view -c git --arg=status --title status --split bottom >/dev/null`
(showcase), `… -c git --arg log --arg=--oneline --arg=-5 …` and
`… -c git --arg show --arg=--stat --arg=--oneline --arg=HEAD~3 …` (cli-view), and the profiles clip
contains no `gpty layout load`. The recapture found four script defects, fixed in the same change:
(1) the seeded workspace named no directory, so the showcase's `git status` pane ran in the GUI's
own `godot/` directory and listed the developer's checkout (first pass, measured in the capture) -
the seed now writes `"cwd": <sandbox home>` and both backends start in the sandbox repo; (2) an
inherited `GPTY_SECRET` made every typed CLI call answer "GUI requires GPTY_SECRET authentication"
while the clip still encoded, so the sandbox unsets it; (3) the cli-view spawns printed their JSON
reply over the terminal, so both now end `>/dev/null` like the showcase's lines; (4) `profile load`
replaces the workspace in the same frame, so its typed line is never painted - the scenario now
opens with `gpty profile list` (`Agent Workspace`, `Knowledge Base`), which is the vocabulary on
screen, and the toast names each load. Verified frame by frame from the kept `.raw.mkv` captures:
the showcase's status pane reports the sandbox repo (`modified: src/main.rs`), the cli-view panes
show the sandbox's four commits and the `git show --stat` file list, and the profiles clip shows the
list and the `Profile 'Agent Workspace' activated` toast. Assets: `demo-showcase` 667/362/376 KB,
`demo-cli-view` 221/97/113 KB, `demo-profiles` 638/261/237 KB (gif/mp4/webm). `README.md`'s cli-view
alt now reads `git log and git show --stat`; it named `git status`, which that pane does not run.
Recorded with `DEMO_KEEP=1` into a temp dir so no `.raw.mkv`/`.cues.tsv` entered the tree.

Commits: 52efe76, a2bfbb3, 47092ee

## DOCS-19

**The v0.8.4 changelog names the genericized workspace and the OMP plugin profile** - shipped
2026-11-16 (build 0.8.4): `docs/content/docs/changelog/v0.8.4.md` is written and linked from
`CHANGELOG.md` (the weight ladder shifted one step), covering the genericized built-in (id,
description, ids, dropped `backend`), the Inspector backend dropdown and its availability hint, and
the new `OMP Workspace` plugin profile; state that saved layouts and workspaces keep their own ids
and are unaffected by the rename. Also record the profile/layout nomenclature: the sidebar's "More
profiles \u2192" entry point, the workspace-set trust dialog's wording, the plugin review's
"(geometry only)" line, and the public verbs moving from `gpty layout save\|load\|list` and the
`layout-*` tools to `gpty profile save\|load\|list` and the `profile-*` tools, with a one-line
migration note for anything that called the old spelling (no alias stays behind). Screenshot change:
`issue-v0.8.4-palette-filtered.png` and `issue-v0.8.4-settings-short-tab.png` evidence the
content-sized cards and the harness fix; the Agent Workspace geometry is unchanged, so Pane Settings
is recaptured only if the backend dropdown is shown in the existing *Pane Settings* capture, and the
backend dropdown and the OMP Workspace profile are captured as `v0.8.4_<n>.png`. Also cover the
pre-release fixes pulled forward from v0.8.6 so that release stays feature work: the no-directory
spawn fallback (a terminal and a `cli_view` now start in the user's home), the short-scheme palette
reset, the content-sized Settings and palette cards, and the capture-harness compile fix that put
pane bodies back into every capture. Also cover the launch command work: the Launch command field in
Pane Settings, the profile editor's launch lines, the line-only saved tile, and the Workspace Trust
and install-review coverage of a launch line. The Inspector backend dropdown shipped in v0.8.3 (its
page and `backend_choice.gd` are both present at the `v0.8.3` tag), so the v0.8.4 page records the
closed-set refusal that followed it rather than re-claiming the dropdown as new.

Commits: 8dc74eb, d099a9f, c6d0d8f, e333e0b, 8c58684

## DOCS-20

**The v0.8.6 changelog records the visual identity work** - shipped 2026-11-23 with the release:
`docs/content/docs/changelog/v0.8.6.md` (linked from `CHANGELOG.md`) covers the closed effect table
and its Off/Subtle/Full intensity, the transition registry and its Motion switch, reactive
environments, the orbital vault graph and its adapter-driven auto mode, window opacity and terminal
padding, colour-scheme import with the terminal's light/dark pair, the branded launch frame, the
About docs viewer and the Getting Started guide. It records the renderer bake-off's decision:
Forward+ stays the default, and Compatibility is the 2.2x-lighter opt-in (310 against 667 MB warm on
the v0.8.5 bake-off build). The blog entry `docs/content/blog/v0.8.6/index.md` uses the
`v0.8.6_1..5.png` captures, recaptured 2026-11-23 on the 0.8.6 build.

Commits: 8c58684, d3a7b05, 5451047

## DOCS-21

**`RELEASING.md` has drifted from what a release actually does** - found 2026-11-16 while cutting
v0.8.4, two instances. (1) §3 says "The site's home page carries exactly one image: the current
release's `vX.Y.Z_1.png`", but `docs/content/_index.md` carries demo clips through the `video`
shortcode and no image at all, so the sentence is unexecutable - v0.8.4 left it alone rather than
adding a screenshot the page was never built to hold. (2) §8's `git add` list omits
`docs/data/cost-history.json` and `docs/static/images/cost-history.svg`, both of which
`scripts/measure-cost --record` writes, so following it verbatim ships a README naming the new build
while the published ledger and chart still stop at the previous release. Fixed 2026-11-21: §3 now
names the blog entry as the only carrier of `vX.Y.Z_1.png` and describes the home page's demo clips
instead of claiming a screenshot; §8's staging list includes `docs/data/cost-history.json` and
`docs/static/images/cost-history.svg`. `scripts/docs-check`, `build-docs --check` and the full gate
pass.

Commits: e333e0b, 1a1b2dd

## DOCS-22

**The v0.8.7 changelog records the finish pass** - release-time: write
`docs/content/docs/changelog/v0.8.7.md`, link it from `CHANGELOG.md`, cover the single Motion
switch, the Getting Started typewriter, the chrome arrivals, the scheme backdrop, elevation for
floating surfaces, the focus sweep, the Settings rail and its previews, the effect scope and the
expanded effect table, the sidebar's expanded/icons/collapsed modes, and use the captured images.

Commits: bf27130

## DOCS-23

**The v0.9.0 changelog records the instrumentation release** - release-time: write
`docs/content/docs/changelog/v0.9.0.md`, link it from `CHANGELOG.md`, cover the diagnostics pane,
the timer registry, the power-source rules, the idle render loop, the gated budget and the hot-path
scans, the benchmark statistics and `draw_bench` repeats, the PTY feed's second parse, and the
hidden-workspace agent measurement; capture the pane as `v0.9.0_<n>.png`.

## DOCS-24

**The v0.9.1 changelog records the rendering work** - release-time: write
`docs/content/docs/changelog/v0.9.1.md`, link it from `CHANGELOG.md`, cover the default shell, the
exit footer and restart, the drawn attributes, box/block/braille drawing, the font fallback chain
and the per-pane font fix, the TERM-25 fallback that moves row-run segmentation to Rust when the
gate misses, and capture them as `v0.9.1_<n>.png`.

## DOCS-25

**The v0.9.2 changelog records the protocol work** - release-time: write
`docs/content/docs/changelog/v0.9.2.md`, link it from `CHANGELOG.md`, cover the colour and text-area
replies, the bell, OSC 52, OSC 7, the kitty/focus/synchronized-output checks and the regression
suite, and use the `v0.9.2_<n>.png` captures.

## DOCS-26

**The v0.9.3 changelog records the security and release-integrity work** - release-time: write
`docs/content/docs/changelog/v0.9.3.md`, link it from `CHANGELOG.md`, and cover the repository
settings, the release-integrity controls that landed, the consolidated PR tooling and the
workflow-push path.

## DOCS-27

**The dependency and support policy is stated** - added 2026-11-04: CONTRIBUTING's "Dependencies"
section covers crates.io-only sources, the `deny.toml` licence allow-list and named FFmpeg
exceptions, the weekly grouped Dependabot pull requests, the `cargo audit`/`cargo deny` gates, and
the release artifacts (archives, `SHA256SUMS`, build-provenance attestations; the SBOM is tracked
separately in the v0.9.3 row "No SBOM ships with a release"). The supported-versions table already
states the latest-release and no-routine-backports policy in `SECURITY.md#supported-versions`.
`python3 scripts/docs-check` passes.

Commits: 25adc85

## DOCS-28

**The session workflow's own output is not budgeted** - `skill://commit` step 5 now prescribes
`silent=True` on `draft`/`only`/`take`/`drop`, one compact `d.commit` record per commit, and
`d.show(path)` only for a file that must be split; the new `Bulk migrations` section carries the
same rule with explicit selection and delta verification. The roadmap guide's `Handoff` section and
the roadmap skill state the plan convention - signatures, edge cases, exact commands and acceptance,
never code bodies - and the queue rules prefer `show <ID>`/`--json` over a whole page. The
`scripts/pr` half was already true, so no edit: `wait_pr` prints only a changed state/queue line,
the merge-group and post-merge runs print one line each, every `gh` read selects JSON fields, and
`git grep -n 'gh pr checks' -- scripts/` returns nothing. Verified with `python3
scripts/docs-check`.

Commits: 3153852, 18e42af, 04e689f

## DOCS-29

**The input-refusal causes are copied into the wiki and drift** - the wiki's `inject` and
`broadcast` rows now say the input was not accepted without enumerating causes; the causes stay in
the handler's sentence and the `send_text` README row. `scripts/check-ffi-surface` asserts both
places contain `not reading` and `writer` (the handler's inject refusal and the README's `send_text`
row), with `GPTY_GEXT_README` as the fixture seam, and `scripts/tooling-smoke` proves a copy missing
`writer` fails naming the copy and the token. `godot/knowledge.json` is rebuilt. Verified with
`./scripts/check-ffi-surface`, `./scripts/tooling-smoke`, `python3 scripts/docs-check` and
`./scripts/build-wiki --check`.

Commits: 3153852, 18e42af, f45a7bf

## DOCS-30

**The v0.9.4 changelog records the project-files and build-hygiene work** - release-time: write
`docs/content/docs/changelog/v0.9.4.md`, link it from `CHANGELOG.md`, and cover the project files,
the policies, the CI/test fixes, the release profile and dev linker, the CI cache and classifier
split, the macOS runner gating, the tooling-script smoke, the dependency-duplicate audit, the
session tooling (the stamped/narrowable local gate, the roadmap tool, the tooling help contract),
the capture-gate self-test and parallel check, the PTY writer-dead refusal and the input-refusal doc
seam, the review ledger and its gate, and the per-state capture annotation sidecar.

## DOCS-31

**The v0.8.11 changelog records the ergonomics work** - release-time: write
`docs/content/docs/changelog/v0.8.11.md`, link it from `CHANGELOG.md`, and cover input, sensitive
workspaces, clipboard and links, shell integration, notifications, pane rearrangement and
keybindings, project workspaces and recent directories. Pane rearrangement includes the minimized
pane's reclaimed grid space, sidebar marker and status count; the Float/Dock actions, title-bar drag
and edge/corner resize, z-order/raise and saved float rect/z-order; and the covered-pane pause. Name
the `pane-minimized` and `pane-floating` captures rather than re-deriving them. The changelog also
covers scrollback older than the grid cap, deleting a double-clicked word, optional event sounds,
and the Settings defaults tooltip/reset state.

The pane-rearrangement changelog also covers directional splitting, focused-pane splitting, layout
transpose, N-pane arrangement cycling, and the visual Layout Manager overlay (GUI-234, GUI-235).

## DOCS-32

**Demo videos: one per workflow, not one hero GIF** - the README's 704 KB `demo-hero.gif` shows a
script driving panes. It proves the API and shows no reason to install: a visitor cannot see why
anyone would want panes to be drivable. Needs several short captioned videos, each one workflow end
to end (parallel agents with state badges; `pane-run` + `pane-wait` as a build loop; a concept
capturing output into an adjacent pane; the bundled wiki vault), recorded from `scripts/record-demo`
against a seeded sandbox workspace, with one OMP-specific cut for the OMP community. Closed
2026-11-06 with the decision the row was waiting on (owner, in session): seven workflows, one
scenario each, CLI-driven from a seeded sandbox, plus the OMP cut as its own PLUGIN row below.
`scripts/record-demo` is now a scenario registry
(`showcase panes agents concepts wiki media cli-view`) with a `LAYOUTS` entry, a cue arm and a size
knob per scenario; a scenario needed three fixtures the old script could not express and now
carries: a `vaults.json` root for the wiki clip (the pane settings UI is the registry's only writer,
so a restored pane cannot register one and every `vault search` answered `vault is not registered`),
`git -C "$HOME"` in the cli_view cues (a cli_view child runs in the GUI's cwd, not the workspace
directory - folded into **A pane can choose its own directory, with the workspace directory as the
fallback**), and `testsrc` instead of `testsrc2` for the media fixture (a rotating pattern defeats a
GIF palette: 2.1 MB to 1.2 MB with the same proof of playback). Layout: `demo-hero.*` is deleted;
the README shows `demo-showcase.gif` (615 KB, the only GIF it loads) and puts the six feature clips
behind `<details>` + `<summary>`, so GitHub fetches one image at page load; the homepage lost
`demo-tour` and the `hextra/feature-grid`, gained seven `###` sections that play each clip as
WebM/MP4 through the `video` shortcode, and `docs/hugo.yaml` enables goldmark `unsafe` so the README
mirror's `<details>` and badge row render instead of `<!-- raw HTML omitted -->`; `demo-tour.*`
stays in git and now plays from the v0.7.2 post. Measured on the development build: 21 files, 6.73
MiB total (showcase 615 KB GIF/338 KB MP4/319 KB WebM, features 230-1210 KB GIF), durations 11-25 s;
every clip's frames read back for legibility and no cue prints an error. Verified with `hugo`: the
homepage lists all seven `demo-*.webm` and neither `demo-hero` nor `demo-tour`; `/docs/overview/`
has six `<details>` and seven `/images/demo-*.gif` with no omitted-HTML marker; `/blog/v0.7.2/`
plays `demo-tour.webm`; `scripts/docs-check` clean and the README mirror byte-identical.

Commits: c44dcd4, 6cecfd6, f6ff07a

## DOCS-33

**A first technical post exists to point at** - SignPath's open-source signing programme is on hold
for exactly this: it wants articles or posts that establish the project, and nothing published so
far is longer than a release note. The post to write: one real workflow end to end (four agent
panes, a state badge calling for attention, that pane's status read and answered through
`paneStatus`/`pane-read`), the same actions as the CLI and MCP calls a reader can copy, what the
concept engine does and does not do (display only, it never types into a shell), and a short honest
status paragraph (side project, LLM-assisted, unsigned binaries, install path). It shows only
behaviour that exists on a tagged build - no roadmap promises - and the commands it records become
the script for the demo-video row, so both ship from one sitting. **Not drafted yet (owner,
2026-10-25):** draft it together with the recording and the seed workspace, then point SignPath at
the published URL.

## DOCS-34

**The README's persistence and shipped-preset paragraphs describe v0.4** - `godot/README.md` still
says "Layout is auto-saved on close and auto-restored on startup via `user://layout.json`" (the
store is `WorkspaceStore`'s `user://workspaces.json`, one named pane set per workspace, and
`layout.json` survives only as a one-shot legacy import), and the paragraph below it says five
ecosystem presets (herdr, lazygit, nvim, claude, OMP) "ship alongside" the built-ins, while v0.5
moved them to plugin repos - `profiles.default.json` ships only Agent Workspace and Knowledge Base.
Found 2026-10-26 while adding the profile row's new-workspace action (the bullet added there is
correct; these two paragraphs were left as they were rather than silently rewritten). The
shipped-preset half was corrected on 2026-11-12 by the profile-seeding work. Fix: rewrite the
persistence paragraph against `WorkspaceStore`, and re-read the rest of the page for the same drift.

## DOCS-35

**The v0.9.6 changelog records the distribution and reach work** - release-time: write
`docs/content/docs/changelog/v0.9.6.md`, link it from `CHANGELOG.md`, and cover the installer, GUI
discovery, the MCP bundle and listings, the plugin registry metadata, the README corrections and the
recordings and posts.

## DOCS-36

**Enterprise compliance and deployment governance guide** - write
`docs/content/docs/enterprise/governance.md` covering enterprise threat modeling, SOC2 and ISO 27001
compliance controls (audit logging, least privilege, secret isolation), and air-gapped installation
procedures (updating with Group Policy / `policy.json` templates when SEC-59 lands in v0.11.1).

## DOCS-37

**The v0.9.7 changelog records the enterprise readiness release** - release-time: write
`docs/content/docs/changelog/v0.9.7.md`, link it from `CHANGELOG.md`, and cover the immutable
audit logging and air-gapped packaging (administrative guardrails and headless token authentication
ride in v0.11.1).

## DOCS-38

**The v0.11.0 changelog records the daemon extraction** - release-time: write
`docs/content/docs/changelog/v0.11.0.md`, link it from `CHANGELOG.md`, and cover the extraction, the
grid wire protocol and attach/reattach.

## DOCS-39

**The v0.11.1 changelog records the permission and validation work** - release-time: write
`docs/content/docs/changelog/v0.11.1.md`, link it from `CHANGELOG.md`, and cover the Rust-side
validation, caller permission model, administrative guardrails, and headless bearer-token auth.

## DOCS-40

**The v0.14.0 changelog records the game host and Snake** - release-time: write
`docs/content/docs/changelog/v0.14.0.md`, link it from `CHANGELOG.md`, and cover the pane type, the
host contract, Snake, focus and pause, and high scores.

## DOCS-41

**Docs, soak and a release gate** - A docs page for the game pane (games, keys, settings, control
surface), the host contract recorded in AGENTS.md, and a 10-minute headless soak per game with flat
memory and no frame stalls recorded here, with GUT coverage for all of the above in the gate.

## DOCS-42

**The v0.14.1 changelog records the games and release gate** - release-time: write
`docs/content/docs/changelog/v0.14.1.md`, link it from `CHANGELOG.md`, and cover Minesweeper,
falling blocks, the picker and settings, the attention pause, the control surface, the trust
boundary and the soak.

## DOCS-43

**Capability catalogue: AGENT** - record the agent surface the way TERM, IPC, GUI and WIKI are
recorded: the event socket's vocabulary and its capability scoping
(`crates/gpty-gdext/src/omp_events.rs`), the four badge silhouettes and what each is derived from
(`godot/scenes/ui/agent_badge.gd`), capture routing (`crates/gpty-core/src/concept.rs`,
`crates/gpty-gdext/src/capture_api.rs`), the private Inspector bridge
(`crates/gpty-gdext/src/ai.rs`, `godot/scenes/panes/inspector_pane.gd`) and the Reasoning
projection. Schema, statuses and gate are in `docs/content/docs/agents/testing.md`; acceptance is
`./scripts/check-capabilities` green with the new area.

## DOCS-44

**Capability catalogue: CONCEPT** - the concept engine is the one place gPTY acts on program output,
and no record states its contract: trigger matching and capture routing as pure functions
(`crates/gpty-core/src/concept.rs`), the capture state machine and its modes
(`crates/gpty-core/src/engine.rs`), the default concept set (`godot/concepts.default.json`), the
routing that decides which pane receives a capture (`godot/scenes/terminal/concept_router.gd`) and
the `gpty_state` OSC as the declaration path (`crates/gpty-core/src/parser.rs`).

## DOCS-45

**Two shipped GUI capabilities are still recorded as planned** - found 2026-11-21 while adding the
effects record: `docs/data/capabilities/GUI.json` says `gui.chrome.opacity` is planned ("neither
setting exists") and `gui.scheme.import` is planned ("only three schemes ship and no importer
exists"), while both owning rows closed in v0.8.6 (**Window fit: opacity and inner padding**,
**Colour schemes: import, and light mode that follows the system**). `scripts/check-capabilities`
validates shape, ids and evidence but never compares a record's `status` with its `row`'s ✅/⬜ mark,
so a closed row leaves a stale claim that the docs page and every catalogue reader repeat. Fix:
correct both records (status done, mechanism and evidence current), and teach `check-capabilities`
to fail a `planned` record whose roadmap row is ✅ (or a `done` record whose row is ⬜) by parsing the
roadmap pages it already joins against; then re-check the other three areas for the same drift.

## DOCS-46

**Capability catalogue: MEDIA** - the media backend's properties are its allowlists and its bounds,
not its features: the path gate and component allowlists (`crates/gpty-media/src/lib.rs`), stream
selection and demuxer aliases (`probe.rs`), the decode thread's bounded queues and seek epochs
(`session.rs`), the packed RGBA/PCM wire (`crates/gpty-gdext/src/media_api.rs`) and what the pane
refuses (`godot/scenes/panes/media_files.gd`). Several of these are security properties, so the
record is the place a regression would show up as a missing capability rather than a silent
widening.

## DOCS-47

**Capability catalogue: CLI** - the command surface is a published contract (27 MCP tools, a skill
printed by `gpty --skill`) with no inventory behind it: argv-only spawn and the stale-binary check
(`crates/gpty-cli/src/main.rs`), the argument translation and its refusals (`commands/wire.rs`), the
tool-name gate (`commands/schema.rs`), daemon start/stop/status, plugin verbs and the layout verbs.

## DOCS-48

**Capability catalogue: PLUGIN** - record what a plugin may and may not do: manifest validation and
its caps (`godot/scenes/terminal/plugin_review_text.gd` and the shipped validator), the
clone-review-consent handshake and the trust store (`godot/scenes/autoloads/trusted_store.gd`), the
registry index and its policies (`godot/assets/registry.json`), and the per-plugin config/state/log
directories. The record is the audit surface for the next `plugins.md` change.

## DOCS-49

**Capability catalogue: SEC** - the trust boundaries are currently described in prose in
`SECURITY.md` and `docs/content/docs/agents/security.md`, so a control can be weakened without a
record noticing: workspace trust, the plugin review, the vault root registry, the OSC 52 write
policy, owner-only store files (`crates/gpty-core/src/owner_only.rs`) and the log-hygiene rule. Each
becomes a record whose `mechanism` names the enforcement point and whose `evidence` is the code, so
deleting the enforcement breaks the gate rather than the documentation's accuracy.

## DOCS-50

**Capability catalogue: CORE** - the engine's own contract: PTY spawn and validation
(`crates/gpty-core/src/pty.rs`), the vte-to-grid feed and damage tracking (`term.rs`), capture modes
and the capture state machine (`engine.rs`), scrollback store plumbing and damaged-file recovery
(`store.rs`, `history.rs`), and the keymap. This is the area where a `partial` record is a fidelity
bug with a name.

## DOCS-51

**The agent-state page describes one declaration channel where there are now two** - `docs/content/wiki/gpty/agent-state.md`
lists Tier 2 as the private `gpty_state` OSC only and `docs/content/wiki/gpty/ipc.md`'s `paneStatus`
paragraph names the old nine fields, so a program author reading the wiki cannot discover the
generic channel and an API consumer cannot find `program_status`. Fix: the wiki gains the OSC 7501
Tier 2 channel (states, `kind`, `progress`, records and ids, lifetimes, projection and the
attention-first display rule, why the pty is the generic path and why it is still spoofable), the
`paneStatus` field list and the `get_program_status` display cap, and
`docs/content/docs/agents/security.md:41` plus the `parser.rs` comment name the reviewed second OSC
and its no-writeback/no-log rule; `AGENTS.md`'s data-flow block gains the line from a pane program's
OSC 7501 to the badge and sidebar. Acceptance: `./scripts/docs-check` and
`python3 scripts/build-wiki --check`.

## DOCS-52

**Docs** - agent guide, plugin authoring guide, socket API reference (from the existing schema
generator), 60-second quick start.

## DOCS-53

**The screenshot page is a flat wall with title-only captions** - `screenshots/v0.8.md` now has five
`##` capture groups (v0.8.6 close-out set, v0.8.7 motion captures, depth and backdrop, finish pass,
November 2026 re-baseline) under the `## Screenshots` anchor every detail link uses. All 73 captions
cite their rows as `ID · title` (87 references), including the former "the same row" caption, so a
retitle no longer strands a caption; the one line over 768 bytes after the IDs is wrapped at a
sentence boundary and the page's longest line is now 725 bytes. The v0.8 chain page's capture link
moved from the bottom to the top. Verified with `python3 scripts/docs-check` and a Hugo render of
the page: the TOC lists all six headings and the first caption reads `GUI-107 · The empty workspace
teaches every shortcut, with a living keycap`.

Commits: 5fbf5b5, 04e689f

## DOCS-54

**The commit and agent guides miss the bulk-commit and context-cost practices** - `skill://commit`
has a `Bulk migrations` section: draft silently, `drop("**")` then `take` the group, or `only(...)`,
and verify the commit's delta with `git diff <base>..HEAD --stat` / `git diff ORIG_HEAD..HEAD` after
an amend; step 5 spells out the silent calls. `testing.md`'s summary-gate bullet now covers a
hand-run gate (redirect it and read the tail), and the roadmap guide's queue rules read `show
<ID>`/`--json` instead of a whole page. Verified with `python3 scripts/docs-check`.

Commits: 5fbf5b5, 04e689f

## DOCS-55

**Gate-runner changes land inside content PRs and pay the full matrix** - `skill://commit` and the
roadmap guide now say gate-runner/workflow edits land as their own branch and PR, with the class
named in the PR body, so a content PR stays docs-class. This PR is the content half (`Class: docs`);
the `scripts/check-ffi-surface` work is kept for a separate gate PR. Verified with `python3
scripts/docs-check` and this PR's own class line.

Commits: 5fbf5b5, 04e689f

## DOCS-56

**`roadmap close` mixes title-line history into a trailer-based `Commits:` line** - `close` now
reads the row's `Roadmap:` trailers and runs the `-S "**Title**"` search only when no trailer
exists, keeping the oldest-first order. A row closed after ledger work therefore lists its work
commit instead of its creation; DOCS-28 and BUILD-90 keep their historical mixed lines, and the rule
governs future closes.

The selftest's `trailer-commits` fixture builds a repository whose title line changes across three
commits and then adds one commit carrying `Roadmap: TEST-1`, and asserts the written line is exactly
`Commits: <trailer>`. The fixture's git commands strip a caller's `GIT_*` variables, so a
pre-commit-hook context cannot point them at the real repository.

Commits: fbe0c4c

## DOCS-57

**The screenshot captions are not gated, so the next caption can drop its row ID** - `docs-check`
now reads each screenshot caption's `row:`/`rows:` sentence: an emphasized span that is exactly an
index title must carry its `AREA-N · ` prefix, and every `AREA-N · ` must name a row. On the current
corpus it found exactly the two 0.7.2 captions, whose `*Small windows adapt instead of clipping*`
now cites `GUI-77 · Small windows adapt instead of clipping`, and no unknown ID.

The docs evidence fixture runs three caption trees: the ID-cited `*TEST-1 · First fixture row*`
passes, a bare title fails with `without its row ID`, and `*TEST-9 · First fixture row*` fails with
`caption cites unknown row TEST-9`.

Commits: 5a45572, e109329

## DOCS-58

**The handoff and wiki-bundle guidance still invites pasted prose and a stale-bundle gate run** - the
roadmap guide's `Handoff` and the roadmap skill now say a plan names signatures, paths, edge cases,
exact commands and acceptance, never code or prose bodies; `testing.md` and the wiki skill state
that a wiki/docs edit rebuilds its bundle before the tooling smoke/docs gate, and the roadmap gate
table names `build-wiki` and `godot/knowledge.json` for a wiki edit. The session's 25.5 KB plan
(inlined again at approval) and its first smoke run failing on the stale knowledge bundle are the
evidence. Verified with `python3 scripts/docs-check`, `./scripts/build-docs --check`,
`./scripts/roadmap audit` and `./scripts/ci-check --only docs`.

Commits: aaf3d22, 6a49564

## DOCS-59

**The v0.8.9 changelog records the performance release** - release-time, done.

Shipped: `docs/content/docs/changelog/v0.8.9.md` in the v0.8.8 page's exact shape (front matter
`title: "v0.8.9 - 2026-12-08"` / `date: 2026-12-08`, no weight, compare link, Added/Changed/Fixed
with `**Claim.** detail (ID).` bullets), linked from CHANGELOG.md, and the release blog post
`docs/content/blog/v0.8.9/index.md` written beside it per RELEASING.md 6 so the preflight asset
check has its page and its images. Coverage follows the record: the Performance section and its
derived presets, the published per-preset cold/warm numbers (Quality 1227/806 MB, Balanced 1237/813
MB, Memory saver 387/324 MB - BUILD-149's table, not re-derived), the renderer override and restart
flow including the AppImage/`.app` launch target and the stripped engine args, the graph
scale/preview/FSR numbers, low-processor mode and the unfocused cap with the wakeups-per-second
arithmetic, the impact-tag vocabulary, the moved rows, the status-bar FPS toggle and the launch-flag
diagnosis line, and the release-tooling gates. The five close-out captures (GUI-199) are the
evidence images.

Accepted: `scripts/docs-check` passes - the changelog directory and CHANGELOG.md are enforced as a
bijection by it, which is the mechanical half of the "index and release page agree" clause (the
roadmap release page itself carries no changelog link and no script checks one: the phrase is
satisfied by the bijection, recorded here rather than implemented). `build-docs --check` and
`build-wiki --check` pass on the rebuilt bundles.

Commits: b9b6cec

## DOCS-60

**The v0.8.8 changelog records the UI consistency pass** - release-time: write
`docs/content/docs/changelog/v0.8.8.md`, link it from `CHANGELOG.md`, and cover the `UiWidgets`
factory and its gate, the aligned Settings and pane-settings rows, the toggle/radio vocabulary and
the radio group's one-tab-stop keyboard contract, the Settings rail's measured width and icon mode,
the sidebar's two-arrow step, the Shortcuts cards below Appearance, the About page and Markdown
panes' mono code path, the empty-workspace guide, the search strip's close button, the four
atmosphere presets, the agent badge's contrast plate, and the titlebar's app mark, wordmark and
workspace pill. Use the v0.8.8 close-out captures (GUI-198: `settings`, `settings-rail`, `sidebar`,
`pane-empty-states`, `ui-scale-125`, `v088-settings-atmosphere`, `v088-badge-contrast`,
`v088-titlebar-workspace`, `v088-pane-settings`, `v088-shortcuts`) rather than re-deriving them.

Acceptance: `python3 scripts/docs-check` and `./scripts/build-docs --check` pass; the changelog
index and the release page agree on the linked version.

**Landed:** `docs/content/docs/changelog/v0.8.8.md` dated the day the close-out lands (2026-12-01),
opened with the `v0.8.7...v0.8.8` compare link, and sections the release by theme in the v0.8.7
page's voice: the one widget vocabulary and its gates (GUI-139/140/215/216/218), the aligned row
grid, the master and radio rules, the packer that absorbs a bad row and the audit that keeps it
closed (GUI-141/142/219/217), the rail's icon column (GUI-143), the two-caret collapse ladder
(GUI-144), the atmosphere presets (GUI-196), the branded titlebar (GUI-197), the empty-state and
About/Markdown pass (GUI-136/137/214), the badge plates (GUI-184/213), the pane `max_fps` fix
(GUI-188) and the search strip's own close (GUI-138). Row IDs only, no implementation detail.
`CHANGELOG.md` links the page first; `scripts/docs-check` passes and the docs bundle carries it.
Commit `1174a08`.

Commits: 1174a08

## DOCS-61

**The v0.8.10 changelog records the atmosphere release** - release-time, done.

Shipped `docs/content/docs/changelog/v0.8.10.md` (front matter `title: "v0.8.10 - 2026-12-30"` /
`date: 2026-12-30`, compare link `v0.8.9...v0.8.10`, no weight) in the v0.8.8/v0.8.9 page shape:
intro, then `Added`, `Changed` and `Fixed` with `**Claim.** detail (ID).` bullets, linked from
`CHANGELOG.md` and folded into the rebuilt docs bundle.

Coverage follows the row checklist and the release's closed rows: the accent/smoke/blueprint ambient
entries with GUI-209's measured numbers (smoke 1080p Forward+ 197 -> 211 (+14) us, 4K Forward+ 195
-> 374 (+179) us, 1080p Compatibility 214 -> 199 (0) us, 4K Compatibility 217 -> 425 (+208) us;
blueprint 0/1/0/0 us; animated 0.05 ms floor, static 0, smoke 4K 0.2 ms); the weather family
(GUI-221, GUI-223); the reactive shape+tone split and the edge_sweep, smoke_puff and corner_flare
shapes (GUI-201); the agent aura and its colours and gate (GUI-202); the Reasoning/Inspector turn
cards and tool chips (GUI-203); the audio waveform (GUI-204); the workspace arrival (GUI-205); the
divider badge (GUI-206); the cursor fade and scrollback edge shadow (GUI-207); the noise-veil
dissolve (GUI-208); the rail/sidebar width tween (GUI-194); the three pre-v0.9 guardrails and the
23-state, 253-pair, audited catalog (GUI-209); the backdrop-under-effect and dialog-shadow fixes
(GUI-186, GUI-187); the capture determinism and uniqueness gates (GUI-222, BUILD-179); OMP EOF retry
(AGENT-48); and the pr/uid/factory tooling rows (BUILD-180, BUILD-181, BUILD-182, BUILD-194,
PROJECT-21, PROJECT-22).

Verification: `python3 scripts/docs-check` passed (272 markdown files, 1192 roadmap rows),
`./scripts/build-docs --check` passed on the rebuilt bundle, `./scripts/roadmap audit` passed (1192
rows on 16 pages).

Commits: 45c0219

## DOCS-62

**The v0.12.0 changelog records the knowledge-base follow-ups** - release-time: write
`docs/content/docs/changelog/v0.12.0.md`, link it from `CHANGELOG.md`, and cover the heading-anchor
fixes, related-note suggestions, user-customizable templates (daily notes are one use, defaults
decided at pickup), the moved-note link-weight re-link, and shared graph nodes. Capture the shipped
vault, template and graph states as `v0.12.0_<n>.png`. Acceptance: `python3 scripts/docs-check` and
`./scripts/build-docs --check` pass; the changelog index and the release page agree on the version.

## DOCS-63

**The v0.12.1 changelog records the Markdown authoring work** - release-time: write
`docs/content/docs/changelog/v0.12.1.md`, link it from `CHANGELOG.md`, and cover the lint, toolbar,
outline, find-in-note, image rendering, table editor, wikilink autocomplete, preview depth, editor
conveniences and the near-cap paused preview. Capture the authoring surface as `v0.12.1_<n>.png`.
Acceptance: `python3 scripts/docs-check` and `./scripts/build-docs --check` pass; the changelog
index and the release page agree on the version.

## DOCS-64

**The v0.13.0 changelog records the platform and media depth** - release-time: write
`docs/content/docs/changelog/v0.13.0.md`, link it from `CHANGELOG.md`, and cover the narrowed
Windows media build, hardware decode, `libdav1d`, FFI fuzzing, the X11 focus fix, Windows
foreground-job detection and translucent/blurred backgrounds. Capture the
platform/media surfaces as `v0.13.0_<n>.png`. Acceptance: `python3 scripts/docs-check` and
`./scripts/build-docs --check` pass; the changelog index and the release page agree on the version.

## DOCS-65

**The v0.10.0 changelog records the agent backends work** - release-time: write
`docs/content/docs/changelog/v0.10.0.md`, link it from `CHANGELOG.md`, and cover the mid-protocol
failure stderr, multi-provider `gpty-ai` and AGY Inspector adapter, the generalized event socket and
Reasoning layer, the multi-configuration provider picker and hybrid Agent Workspace flow, the guided
Agent Setup wizard, the `godot-pty/gpty-agy` plugin, the host-tools bridge, and OpenAI-compatible
HTTP. Capture the Inspector/Reasoning backend and setup surfaces as `v0.10.0_<n>.png`. Acceptance:
`python3 scripts/docs-check` and `./scripts/build-docs --check` pass; the changelog index and the
release page agree on the version.

## DOCS-66

**The v0.10.1 changelog records the agent-observability work** - release-time: write
`docs/content/docs/changelog/v0.10.1.md`, link it from `CHANGELOG.md`, and cover blocked/waiting
state, no-integration harnesses, state streaming, the attention queue, turn cost/context,
retry/fallback, the session title, the session list, transcript view, subscription limits, pane
identity and the subagent count chip. Use the v0.10.1 captures. Acceptance: `python3
scripts/docs-check` and `./scripts/build-docs --check` pass; the changelog index and the release
page agree on the version.

## DOCS-67

**The v0.10.2 changelog records the program-status work** - release-time: write
`docs/content/docs/changelog/v0.10.2.md`, link it from `CHANGELOG.md`, and cover OSC 7501 parsing
and bounds, the capability answer, primary device attributes, `paneStatus` program details, the
blocked title bar and inactive attention, and the Windows ConPTY passthrough mode (TERM-51) the
channel rides there. Use DOCS-51's agent-state page and the v0.10.2 captures.
Acceptance: `python3 scripts/docs-check` and `./scripts/build-docs --check` pass; the changelog
index and the release page agree on the version.

## DOCS-68

**The session workflow still spends tokens on output it can avoid** - observed 2026-11-29 on the
v0.8.8 defect batch: a 27 KB plan was echoed twice by the plan handoff, five full agent reports (~15
KB each) were read, every commit `take`/`drop` printed a full selection summary (the commit skill
documents `silent=True`, but the roadmap loop did not use it), and a full `ui-capture
--audit-accessibility` tail ran to hundreds of lines. The repeatable rules belong in the owning
guide, not in session memory: `docs/content/docs/agents/roadmap-workflow.md` should say to batch two
or three rows, ask scouts for a 2 KB file:line report (open the full report only for the row in
hand), pass `silent=True` to commit selection and use `show` only for a shared file, grep audit
summaries (`unnamed=0`, `unaccounted=0`) instead of tailing the control list, and run the full
`ci-check` once. Cross-check the existing `skill://commit` guidance and the `gpty-roadmap-task`
skill; add only what the guide does not already own. Verify with `python3 scripts/docs-check` and
`./scripts/build-docs`.

Commits: e669671

## DOCS-69

**The Settings wiki's System table omits the Sidebar row** - found 2026-12-01 in the 0.8.8 polish
batch: `docs/content/wiki/gpty/settings.md`'s System table lists Max FPS, Window Mode and Check for
updates, but never the `Sidebar:` row that sits beside them - the two-position picker behind the
sidebar caret and `Ctrl+Shift+B`. The tab's prose describes every other control, and the omission
survived the GUI-130/GUI-144 work because no doc change forced a re-read of the table. Fix: add the
row (default Expanded; values Expanded, Icons) and one sentence naming the shared caret/chord
behaviour. Evidence: the table at `## System` vs the built order in `SettingsPanel._build_ui`
(`_add_window_mode_control`, `_add_fps_control`, `_add_sidebar_mode_control`,
`_add_check_updates_control`).

Landed 2026-12-02: the table now lists Window Mode, Max FPS, Sidebar and Settings pop-up in
build order, and the sentence after it says what `Expanded` and `Icons` mean for each column
and which caret or chord writes the same setting live. The pop-up picker itself is this
batch's new System row (v0.8.8 changelog, "The Settings rail and the sidebar are one widget
now").

Commits: a6cad44

## DOCS-70

**Update agent, Inspector, Reasoning, and event-socket docs for multi-provider harnesses** - revise
`docs/content/docs/agents/inspector-reasoning-omp.md`, `docs/content/wiki/panes/inspector.md`,
`docs/content/wiki/panes/reasoning.md`, `docs/content/wiki/gpty/omp-events.md`,
`docs/content/wiki/gpty/profile.md`, and `docs/content/wiki/gpty/settings.md` to document multiple
`gpty-ai` providers (OMP, AGY, etc.), provider-specific Inspector tool-restriction adjustments,
generalized event-socket/Reasoning behavior, the standalone Agent Setup wizard, and the hybrid Agent
Workspace provider flow, then rebuild `godot/knowledge.json` and `godot/docs.json`. Acceptance:
`python3 scripts/docs-check`, `./scripts/build-wiki --check`, and `./scripts/build-docs --check`
pass.

## DOCS-71

**Dedicated Godot demo director, studio compositor, and refreshed demo suite** - replaced the
X11-only `x11grab`/`drawtext` pipeline in `scripts/record-demo` with
`godot/tests/bench/demo_director.gd` (Godot-native viewport capture from `root.get_texture()`,
working natively on both Wayland and X11/XWayland, driving human-paced PTY typing, non-blocking
`gpty` CLI calls, keyboard chords, Settings/Atmosphere/shader toggles, Light/Dark parity, sidebar
icon-rail flyouts, and smooth Planetary 3D graph orbits into raw RGB PPM frames + `timeline.json`)
and `scripts/demo-compose` (Pillow + `ffmpeg` studio stage: padded backdrop, rounded corners, drop
shadow, rim highlight, progress bar, non-colliding footer captions, keycap HUD pills, and
`.mp4`/`.webm`/`.gif`/`-poster.webp` encoding, plus `--frame-image` for stills). Added the
`appearance` scenario, updated `docs/layouts/shortcodes/video.html` to attach `-poster.webp`,
updated `docs/content/docs/agents/{testing,repo-map,pitfalls}.md`, `CONTRIBUTING.md`, `README.md`,
`docs/content/_index.md`, and skills (`gpty-ui-review`, `gpty-feature-wrap-up`, `gpty-blog-story`),
gated `record-demo --check` in `scripts/ci-check` and `record-demo`/`demo-compose` in
`scripts/tooling-smoke`, and refreshed all nine demo clips (36 files under
`docs/static/images/demo-*`). Visual inspection of the Light-mode Settings frame uncovered `GUI-226`
(hovered pressed `Button` text invisible in Light mode), logged to `v0.8.9`. Verified with
`./scripts/record-demo --check`, `./scripts/record-demo all`, `python3 scripts/docs-check` (244
markdown files), `./scripts/roadmap audit`, `./scripts/tooling-smoke`, and `./scripts/ci-check
--summary` + `--only tests,audit,deny`.

Commits: d10573c

## DOCS-72

**Website overhaul: hextra-home landing layout, parallax backdrop, alternating showcase, and brand polish** - Overhauled
`docs/content/_index.md` (`layout: hextra-home`) on Hugo + Hextra v0.13.0 with a Blueprint-inspired
scroll-parallax backdrop, `UiPalette`-aligned dark/light tokens, hero stage (`demo-showcase`),
4-card bento overview, alternating 2-column workflow demo rows (`demo-panes`, `demo-appearance`,
`demo-wiki`, `demo-agents`, `demo-concepts`, `demo-cli-view`, `demo-profiles`, `demo-media`),
interactive Theme & Shader gallery, CLI/JSON-RPC/MCP API switcher, Platform & Supply-Chain trust
strip, and navbar brand logo (`favicon.svg`).

- Added `docs/assets/css/custom.css` and `docs/layouts/_partials/custom/page-begin.html` (`--gpty-scroll` parallax tracking strictly on `.IsHome`, with `@media (prefers-reduced-motion: reduce)` guard).
- Added landing shortcodes (`hero.html`, `section-head.html`, `showcase-row.html`, `theme-gallery.html`, `api-doors.html`, `trust-strip.html`), upgraded `video.html` to `.gpty-media-frame`, and enabled `navbar.displayLogo` in `docs/hugo.yaml`.
- Verified `cd docs && ./setup.sh && hugo --gc --minify` (238 pages built in 602 ms; 33/33 landing asset URLs resolved in `docs/public/index.html`, compiled CSS confirmed, zero unintended `<pre><code>` blocks), `./scripts/build-docs --check`, `python3 scripts/docs-check`, `./scripts/roadmap audit`, and `./scripts/ci-check --fast --summary` (all green).

Commits: 5af9ca9

## DOCS-73

**The v0.8.13 changelog and captures record Kanban boards** - the release needs user-facing evidence
after the Godot 4.8 uplift and all Kanban slices land. Write the v0.8.13 changelog from the actual
commit range, covering source-preserving boards, accessible virtualized views, safe
editing/recovery, file routing, nested directories, read-only roadmap indexes, and guarded roadmap
detail-prose editing. Do not claim roadmap index/title/status/provenance editing, WikiPane policy
enforcement, folder moves, multi-file atomicity, or orchestration.

Capture the real bumped application through the release screenshot workflow: single-file board/list,
card/detail editing, dense virtualized lanes, directory breadcrumbs with the folder-lane read-only
explanation, and the gPTY roadmap with protected indexes and a guarded detail-prose edit. Include
both themes where card/label contrast matters, run a vision sanity pass, and link the final
screenshot references from the relevant roadmap details. Re-record after the version bump; never
substitute GUT, a mock scene, or pre-uplift captures.

Acceptance: `python3 scripts/docs-check`, `./scripts/build-docs`, the release capture/vision checks,
and the release runbook's preflight pass. Close only after the real screenshots and user-facing
behavior are verified on the bumped build. The changelog records semantic/deterministic roadmap
generation rather than historical whitespace preservation.
