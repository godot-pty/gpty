---
title: "Roadmap details - BUILD"
weight: 900
build:
  list: never
---

Every BUILD row, by ID and in allocation order. The queue and its priority live on the release chain pages; this page is the evidence behind each row.

## BUILD-1

**Standalone export** - first CI release producing self-contained binaries for Linux, macOS, and
Windows. No Godot editor or Rust toolchain required to run - just download and launch.

Commits: d17bac7

## BUILD-2

**Release-quality CI gate** - pre-push git hooks, local `scripts/ci-check` runner, and a Windows
compile job catching platform breakage before tagging

Commits: d17bac7

## BUILD-3

**Workspace cleanup script** - `scripts/clean` removes stale sockets, import caches, and build
outputs

Commits: d17bac7

## BUILD-4

**Standalone app builder** - `scripts/build` produces a runnable bundle for the host platform

Commits: d17bac7

## BUILD-5

**Test coverage expansion** - capture lifecycle, CLI mock-server roundtrips, concept routing, gdext
FFI smoke

Commits: d17bac7

## BUILD-6

**Live pane-API smoke** - exercise the v0.5.0 surface end-to-end against a running GUI: `new-pane` →
`inject` → `pane-read` → `pane-wait` → `broadcast` over tagged panes, plus `pane-status` exit codes
from `pane-run` (Unit/GUT covered, but not smoke-tested live).

Commits: d17bac7

## BUILD-7

**Event-socket smoke** - extend the live smoke to cover `subscribe`/`eventsPoll` on
`gpty-events.sock` (pane spawn/kill events). The control-socket pane API is smoke-covered; the event
socket is not.

Commits: d17bac7

## BUILD-8

**Palette test dedup** - `test_palette.gd` now asserts against `PaneTypes.build_palette_commands()`;
the command list lives in one place.

Commits: d17bac7

## BUILD-9

**App version & build info** - Settings gains an About tab showing `gpty v<get_app_version()>`, the
pinned IPC protocol version, and the repo URL; the status bar shows the live version as the
rightmost entry. (Deferred from v0.5.0.)

Commits: d17bac7

## BUILD-10

**CI least privilege** - every job inherited the repository default token scope; `ci.yml` now
declares `permissions: contents: read`.

Commits: d17bac7

## BUILD-11

**Parallel test job in CI** - `scripts/ci-check` ran only `cargo test --test-threads=1`, and that
serialisation hid a shared-static isolation bug in `crates/gpty-gdext/src/ipc.rs` until a
multi-threaded run surfaced it; step 4.2 now runs the workspace suite with default parallelism as
well. The intermittent failures it was left open for turned out to be five distinct causes, all
fixed here: (1) a pane's exit code was probed once when the pty read side closed, and a child that
closes its fds a moment before it is reapable answers that probe with `None` -
`paneStatus`/`paneRun` then reported no exit code at all (now polled briefly); (2) the OMP session's
liveness probe has the same window, so the next prompt could land in a closed pipe and fail the turn
(now re-spawned and re-served); (3) two OMP tests share the process-global `GPTY_OMP` and clobbered
each other under the default parallel runner (now serialised by a test lock - found by the new test
added with this work); (4) `fake_adapter` reused temp-script paths across runs, so a leftover child
from a killed run made `exec` fail with ETXTBSY (paths now carry a run-unique suffix); (5) the pty
tests' wall-clock budgets assumed an idle machine and reported product bugs under load (now a shared
`wait_until` / longer drains). Result: 12/12 clean `cargo test --workspace` runs on the development
machine, where the suite previously failed roughly one run in eight.

Commits: d17bac7

## BUILD-12

**Bundle layout & build pinning** - the release ships the CLI as `gpty` and the GUI as `gpty-gui`
(with Godot's generated `gpty-gui.sh` launcher on Linux, `gpty-gui.exe` on Windows), so the GUI no
longer shadows the CLI on `PATH` and the CLI can auto-spawn a sibling GUI; every bundle carries the
app icon (Godot 4.7 embeds the PE icon itself, `application/icon` in the Windows preset), and CI and
the export preset are pinned to Godot 4.7.2 with a fast-fail check when export templates do not
match the editor. Also shipped without a roadmap item.

Commits: d17bac7

## BUILD-13

**Pin the GDExtension on Windows** - `pin_library()` now has a `cfg(windows)` branch calling
`GetModuleHandleExW` with `GET_MODULE_HANDLE_EX_FLAG_PIN \| GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS`,
naming the module by the address of the function itself (nothing depends on the DLL's file name) and
reporting a failure through the `log` bridge instead of failing silently; the `libc`/`RTLD_NODELETE`
branch is unchanged, the call site is unconditional, and a no-op stub covers platforms with neither
loader. Raw `extern "system"` + `#[link(name = "kernel32")]` rather than a new `windows-sys`
dependency. Verified by compile: `cargo check --workspace --target x86_64-pc-windows-msvc` under
`-Dwarnings` passes locally through `ci-check`'s xwin/clang-cl step (the same target and flags as
the CI `rust-windows` job). Runtime is still unverified - the Windows smoke item below is what will
exercise the pin at exit.

Commits: d17bac7

## BUILD-14

**GUT aborts can pass CI** - the gate is now `scripts/gut-check`, which owns the GUT command
(`ci-check` and the `gut-tests` CI job call it, so the run and its guard cannot drift) and judges
the output instead of the process exit code: Godot parse/script-error lines fail it, the Run Summary
must be present and end in `All tests passed!`, the script count it reports must equal the
`test_*.gd` files the gdirs hold, and every collected script must contribute at least one test. A
`test_*.gd` nested below a gdir is listed as never-run, because GUT does not recurse
(`include_subdirectories` is off) - a suite that quietly stops covering a directory is the same
failure class. Reproduced before the fix: a parse error in one collected script made GUT break into
Godot's debugger, run 4 of 40 scripts, print no Run Summary, and exit 0 in 1.3 s (the live run takes
57 s) - the old step printed PASS off that exit code. Verified after: the clean run reports
`40 scripts, 406 tests, all passed` and exits 0; the same probe exits 1 with both parse-error lines
plus "no Run Summary in the output - the run stopped before it finished"; a `test_*.gd` that does
not extend `GutTest` and a nested `test_*.gd` each fail with the offending file named and the file
counts it contradicts. CONTRIBUTING and `docs/content/docs/overview/testing.md` now point at the
script; AGENTS.md's Testing section records why the raw command is not the gate.

Commits: d17bac7

## BUILD-15

**Seam contract tests** - each of the three named seams now has a test that reads *both* sides
instead of a copy of one side (the `#[func]` surface it starts from was already enforced by
`scripts/check-ffi-surface`, which `ci-check` runs). (a) **MCP tool → IPC method → dispatch**:
`crates/gpty-cli/src/commands/mcp.rs` no longer carries a hand-written method list; it parses the
real registrations out of `crates/gpty-gdext/src/ipc.rs`, the real dispatch arms out of
`ipc_handlers.gd`, the `method ==` requests `workspace.gd` intercepts before dispatching
(`paneWait`), and every `client.call`/`call_and_format` literal under `src/commands/`, then asserts
one vocabulary with the advertised MCP tools. It found the drift it was written for: `paneWait` was
registered but missing from the dispatcher (handled in the workspace's per-frame loop, which the
test now models) and `version`/`shutdown` carried dead GDScript arms for two methods the Rust server
answers locally - both arms deleted, so the partition is exact (registered = locally answered ⊎
GDScript-handled) and every registered method must be named by a CLI call site. (b) **Pane targeting
by id and legacy label**: the old `godot/tests/unit/test_ipc_routing.gd` reimplemented
`_find_pane_by_label`, the `listPanes` response and the error envelope inside the test and asserted
on those copies (its own header admitted it), so it could not fail when the shipped handlers
changed; it is deleted, and `godot/tests/integration/test_ipc_dispatch_contract.gd` drives
`WorkspaceIpcHandlers.handle` against a real `Workspace` - every id `listPanes` reports must address
the pane IPC resolves, a `T<n>` label must land on the labelled pane, terminal-only methods
(`paneRead`, `inject`) must refuse a non-terminal, an unknown method answers -32601, and
`layoutLoad` must refuse an untrusted profile while restoring a trusted one. It caught a real
defect: `focusPane` called `grab_focus()` unconditionally, so focusing a read-only pane raised an
engine error and activated nothing while still answering `success: true`; the activation rule
(record `last_body` in the body's own workspace, take keyboard focus for a terminal, release it
otherwise) is now `Workspace.activate_pane()`, shared by the click path, the sidebar row and IPC.
(c) **`paneRead`'s "screen plus scrollback" claim**: the smoke step only read back a marker that was
still on screen; it now fills the pane with 120 lines (≈5 screens) and requires the oldest marker as
well as the newest, so the documented claim is verified through CLI → socket → GDScript → grid where
output timing is real (the grid-side half stays pinned by `plain_text_includes_scrollback`). Docs:
`docs/content/docs/overview/testing.md` no longer claims `Workspace` cannot be instantiated headless
(three test files do) or that real PTY spawning is `#[ignore]` (nothing is); AGENTS.md records the
seam-test rule and `activate_pane`.

Commits: d17bac7

## BUILD-16

**Windows runtime smoke** - the `windows-smoke` job (`windows-latest`) now boots the GUI headless
and drives the CLI against it: the CLI and the GDExtension are built for Windows, Godot 4.7.2's
Windows editor is downloaded with its SHA512 pinned from the release's `SHA512-SUMS.txt`, and
`scripts/smoke_pane_api.py` - one harness for every platform, since only the transport differs (Unix
socket vs named pipe, `open()` on both) - runs the full flow: control-pipe round trip, the
**named-pipe event listener** (`subscribe`/`eventsPoll`, spawn and killed events), pane lifecycle,
inject → pane-wait → pane-read, scrollback, broadcast, `pane-run` exit code, kill-pane. GUT stayed
Linux-only at that point (`cfg_shell_command = "/bin/sh"` in the suite); it runs on Windows now -
see the next item. Writing the job surfaced two real Windows defects, both fixed here: the first-run
shell default was `/bin/bash` everywhere, which `validate_executable` refuses on Windows (not
absolute there) so **every pane of a fresh Windows install failed to start** - the default is now
`%COMSPEC%` (falling back to `cmd.exe`) through `SettingsManager.default_shell_command()`; and
`pane-run` always passed `-c`, which `cmd.exe` rejects - `PaneTypes.shell_run_args()` now picks `/c`
for the cmd family and `-c` otherwise (unit-tested; `pane-run` on Linux is unaffected). The harness
itself is verified on Linux (full PASS, and `GODOT=/bin/true` reports `FAIL [launch]` with the log
tail, exit 1); the Windows leg is observed by CI, which is the point of the job. `ci-check` step 5.5
runs the same file with `python3`, and the bash smoke + its Unix-only event client are gone.

Commits: d17bac7

## BUILD-17

**GUT on Windows** - the suite runs on both platforms now. Every test that spawns a pane takes its
program from `SettingsManager.default_shell_command()` (a literal `/bin/sh` is refused by
`validate_executable` on Windows and the failed spawn is an engine error, which GUT counts as a test
failure - so this was the blocker, not cosmetics), and the two tests that need exact bytes from a
*child* build their command line through the new `godot/tests/helpers/shell_fixtures.gd`: POSIX gets
`printf '%b'` with octal escapes, Windows gets PowerShell `[Console]::Write` with `[char]N`, and the
helper holds the child alive where the point of the bytes is a terminal mode that a returned prompt
would reset. `paneRun`'s `-c`/`/c` assertion and the inspector adapter probe went cross-platform too
(`OS.get_temp_dir()` instead of `/tmp`; a non-regular file is now refused on every platform, and the
world-writable case stays Unix-only inside the same test). The gate learned the difference between
the two non-passing kinds: `scripts/gut-check` prints every `[Pending]` test with its reason and
accepts a pending-only run (counted from GUT's own summary sentence, because GUT prints each pending
test twice), while `[Risky]` - a test that ran without asserting - fails it, so a Windows-only gap
cannot hide a suite that stopped asserting. The `windows-smoke` job runs the same gate under Git
Bash after its import step; the Linux path is unchanged and verified locally (40 scripts, 404 tests,
all passed). One test still pends on Windows with its reason in the source: the fake CLI adapter is
a POSIX shell script.

Commits: d17bac7

## BUILD-18

**gpty-ai's fake-`omp` fixture collides under parallel tests** - the parallel gate (`ci-check` step
4.2, `cargo test --workspace` with default threads) failed once with
`omp_session_respawns_after_child_exits` reporting "failed to spawn omp …: Text file busy": the
script path's uniqueness source was the clock's nanosecond fraction
(`gpty_fake_omp_{pid}_{subsec_nanos}.sh`), which a coarse clock repeats - exactly the
shared-temp-path class the parallel gate exists to catch. Fixed: `fake_script_path(kind)` builds the
path from pid + nanos + a process-global `AtomicU64` counter, so two creations in the same process
can never collide, and both fake-omp tests use it. Verified: `cargo test --workspace` (the gate
itself) 3/3 green with the fix; five solo `-p gpty-ai` runs before it were green, so the race only
showed under load. Found while the gate blocked the plugin-manifest commit.

Commits: d17bac7

## BUILD-19

**Parallel-safety audit (triggered by the fake-`omp` flake)** - swept the whole workspace for the
class the parallel gate catches: process-global env mutation, shared statics, fixed temp paths,
panic-path cleanup. Confirmed clean: transport's `EnvVar`/`EnvVars` lock, gdext ipc tests
(`#[serial]` + `clear_state()`), `omp_events` `QUEUES` + `reset()`, per-test-name socket/db paths
(`gpty-cli/tests.rs`, `daemon.rs`, `history.rs`, `ipc.rs`, `server.rs`), the smoke harness's
`mkdtemp`, the extension tests' mocked `fsModule`, the GDScript mock-store teardown, read-only
statics, `engine.rs`'s remove-before-use, and the spawn test's cleanup-before-assert. Two stragglers
fixed: (a) `client_authenticates_with_secret` mutated `GPTY_SECRET` raw, outside any lock - the
guard is now a shared `crate::test_env` module (`gpty-ipc/src/test_env.rs`, `LazyLock` +
restore-on-drop, panic-safe) used by both `transport.rs` and `client.rs`, and the test drops the
guard instead of `remove_var`; (b) two `pty.rs` tests left a world-writable `0777` file/dir in
`/tmp` until after their asserts - verdicts are now captured, permissions restored and paths removed
first, then asserted (the pattern the sibling test already used).
`cargo test -p gpty-ipc -p gpty-core` green.

Commits: d17bac7

## BUILD-20

**AUR package rework** - the bundle now ships the CLI as `gpty` and the GUI as `gpty-gui`, so
`dist/aur/PKGBUILD` must install both
(`/usr/lib/gpty/{gpty,gpty-gui,gpty-gui.pck,libgpty_gdext.linux.x86_64.so}`, with `gpty` and
`gpty-gui` on PATH), point the desktop entry at `Exec=gpty-gui`, install `godot/icon.png` as
`/usr/share/icons/hicolor/256x256/apps/gpty.png` with `Icon=gpty`, bump `pkgver`/`pkgrel`, and take
the tarball hash from the release's `SHA256SUMS` asset. Validate with `makepkg` before uploading; it
cannot be done before the tag because no `gpty-gui` asset exists until then. (Deferred from v0.5.4.)
**Closed post-tag:** pkgver 0.5.4 with the tarball hash taken from the release's `SHA256SUMS` asset
(and verified against it by downloading the published tarball: digest identical); the recipe
installs both halves - `gpty` (CLI) and `gpty-gui` (GUI) with `gpty-gui.pck` and the GDExtension
library - under `/usr/lib/gpty/`, with absolute symlinks for both on `PATH`; the desktop entry
launches `Exec=gpty-gui` with `Icon=gpty`; the shipped `godot/icon.png` is 494x494, so a 256x256
`dist/aur/gpty.png` derived from it installs at `hicolor/256x256/apps/gpty.png`; both license files
install under `/usr/share/licenses/gpty-bin/` straight from the tarball, so the recipe fetches
nothing from the source tree. `makepkg -f` builds `gpty-bin 0.5.4-1` with the source checksums
verified, and the packaged CLI reports `gpty 0.5.4` run out of the built package.

Commits: d17bac7

## BUILD-21

**`test_a_follower_is_primed_on_attach_and_told_every_change` flakes on `windows-smoke`** - one run
of `7c0f4f4` failed with `["idle"] expected to equal ["needs-attention"]` (491 tests, 1 failing) and
the same commit passed on the next rerun, while the two runs before it passed that step too. The
test sets the state through the FFI (`body._terminal.set_agent_state(...)`) and waits for the
follower's `seen` list to grow, so the observed `idle` was appended *after* the transition: either
the follower was re-primed with the tracker's current state (a source re-resolve appending a
duplicate late), or the transition did not reach it inside `_wait_until`'s 3 s budget and the last
value came from the priming alone. Both live in the dispatch chain (`TerminalPane._poll_agent_state`
on its slow cadence → `workspace._dispatch_agent_state` → `_prime_new_pane_observers`), which the
test observes only through the follower's own list. Fix direction: wait for the *value* rather than
the list size, with a budget sized for the slow poll on a loaded runner, and - if the investigation
shows a re-prime after a change - pin that separately, because a pane re-pointed at the same source
must not receive a stale duplicate. Evidence: windows-smoke in runs 35288934335 and 35289527651,
failing assertion in `test_agent_state_contract.gd`. **Closed:** the duplicate was the source's, not
the test's timing: `TerminalPane._poll_agent_state` compared the tracker against a shadow that
started empty, so the first slow poll after the entry prime re-announced the spawn state as a change
- every observer (and the badge) heard `idle` twice, which satisfied a size-based wait and then
failed the value assertion (run 35289527651 attempt 1:
`["idle"] expected to equal ["needs-attention"]`, failing at `test_agent_state_contract.gd:99`; the
other cited run's windows-smoke failure was the second-instance smoke step, not this flake). Fixed
at the source: `on_agent_state_changed` records the delivery in `_badge_state`, the poll reports
only deltas against it, and its first read before any delivery is adopted silently so the entry
prime stays the single delivery of the spawn state - true in either order, since the prime scan and
the poll can meet in the same frame. The test waits for the *value* (5 s, many 0.25 s slow polls)
and pins the exact sequence `["idle", "needs-attention"]` (one entry delivery + one change).
Evidence: a forced-ordering repro showed `["idle","idle"]` before the fix and `["idle"]` after;
`scripts/gut-check` green (48 scripts, 491 tests).

Commits: d17bac7

## BUILD-22

**A GUT run collides with a live gpty instance and dies without a summary** - the tests spawn real
`GptyTerminal` panes, each of which binds the shared control and event sockets, so running the gate
while a GUI is up makes the bind fail: every pane-spawning test logs
`another gpty instance is already listening on /run/user/1000/gpty-events.sock` (and the same for
`gpty.sock`), the instance's shutdown flag is set, and the process quits mid-suite - measured
2026-10-14, `gut-check`'s command against the default runtime dir stopped after 12 scripts with no
Run Summary (exit 1, which reads as a crash, not as "close the app"), while the identical command
with `XDG_RUNTIME_DIR` pointed at a 0700 temp dir ran all 27 unit scripts / 346 tests. Hit again
2026-10-15 on a single-file run (`-gtest=res://tests/unit/test_wiki_pane.gd`): same bind failure,
same mid-suite exit, and the sandboxed runtime dir was again the only way through (50 scripts / 555
tests). Fix direction: sandbox the runtime dir (and/or `GPTY_SOCKET`) for the test process in
`scripts/gut-check` and the GUT command, so a developer's running workspace can never collide with
the suite. `scripts/gut-check` hands the run a private endpoint and profile - one 0700 temp
directory the trap removes, with `GPTY_SOCKET` aimed into it,
`XDG_RUNTIME_DIR`/`XDG_DATA_HOME`/`XDG_STATE_HOME` set to it, and `GPTY_SECRET` cleared.
`GPTY_SOCKET` alone moves *both* listeners, because the event path is derived from the control one
(`default_event_socket_path()`), and on Windows that same variable carries the pipe name - so the
fix is not Unix-only. Verified against the reported failure itself (2026-10-16: the developer's GUI
held `/run/user/1000/gpty{,-events}.sock`): `./scripts/gut-check` ran green - 50 scripts, 560 tests
- where the same command had stopped after 12 scripts with two bind refusals and no Run Summary, and
`./scripts/ci-check` (what the pre-push hook runs) passed end to end with no hand-set environment,
the live GUI still answering the CLI. AGENTS.md records the rule on the gate bullet.

Commits: d17bac7

## BUILD-23

**A GUT run on Windows still touches the real user profile** - (the Unix half landed 2026-10-16; the
record is at the end of this item) the same class of leak one level down: a bare `Workspace` built
in a test runs `_init_workspaces`, which reads the *real* user data directory (`WorkspaceStore` is
mocked through `_read_file`/`_write_file`, but the legacy `import_legacy_layout()` path reaches the
file directly), so the pane set a test sees depends on the machine it runs on - measured 2026-10
while writing `test_pane_close_guard.gd`: a fresh workspace came up with one terminal tile restored
from a real `layout.json`, and the same assertions saw zero on a machine without one, which is why
that file asserts only on the panes it spawns. Fix direction: sandbox `XDG_DATA_HOME`/`APPDATA`
**and `XDG_STATE_HOME`/`LOCALAPPDATA`** for the test process in `scripts/gut-check` (the smoke
already does exactly this), or make the legacy import go through the same mocked readers. The state
directory belongs in that sandbox for the same reason: `vault_index` has always written probe-vault
rows into the developer's real `vaults.db`, and the recovery-copy tests (2026-10) now write
`state_dir()/scratch` files there too - they clean up in `after_each` and their keys carry the run's
ticks so a leaked copy is unreachable, but a crash mid-test still leaves a file in the developer's
own state directory (the 2026-10 prune narrows this: a copy whose probe vault is gone is reclaimed
by the next write anywhere, and the vaults are removed in `after_each` - but a run that dies
*before* its teardown leaves the vault and its copy together, so the sandbox is still what closes
this), and on Windows `XDG_STATE_HOME` does nothing at all (`state_dir()` reads `%LOCALAPPDATA%`).
**Narrowed (2026-10-16):** `scripts/gut-check` now sandboxes `XDG_DATA_HOME`/`XDG_STATE_HOME`
alongside the endpoint (`XDG_RUNTIME_DIR` + `GPTY_SOCKET`), so on Linux/macOS a suite run writes no
probe vault, no vault-index rows, no recovery copies and reads no `layout.json` from the real
profile - the machine-dependent `Workspace` restore this item was found with is gone there
(verified: a full run left the real data directory's entries and `vaults.db`'s mtime unchanged, and
the queued half this item's own note mentions - the recovery copies - rides the same sandbox).
Windows keeps the whole problem for Godot's `user://`: it resolves through the Known Folder API,
which no environment variable redirects (the live smoke documents the same limit and works around it
with a backup/restore of the real files - practical for the two stores it seeds, not for a suite
that writes a probe vault per test). The Rust state dir *is* env-based (`state_dir()` reads
`%LOCALAPPDATA%`), so a Windows run can take that half too. What remains: (a) route the legacy
`import_legacy_layout()` read through the mocked `_read_file`/`_write_file`, so a bare `Workspace`
in a test never sees a real `layout.json` on any platform, and (b) give the gdext-level `user://`
writes (probe vaults, settings churn) either an FFI-level test root or the smoke's backup/restore
discipline. the FFI-level test root, with one seam instead of two.
`BasePersistenceManager.resolve_store_path` translates every `user://` store path
(`_read_file`/`_write_file`) into `GPTY_TEST_USER_DIR` when that variable names an absolute
directory (empty/relative values are ignored, so a typo cannot send stores somewhere the app cannot
find again), and the gdext `history_db_path` resolves the scrollback database through the same
variable - pinned by `history_db_path_honors_only_an_absolute_test_root` and by
`test_the_test_user_root_redirects_the_history_store`, which drives the real FFI.
`scripts/gut-check` exports it on every platform (on Unix it overlaps the XDG sandbox on purpose:
the normal Linux gate exercises the seam), adds `LOCALAPPDATA`/`APPDATA` on Windows (via
`cygpath -w`; the Rust state/data dirs read them directly); the smoke passes `--log-file` for its
engine log, while GUT leaves Godot's file logging off (so there is none to move). Test-created paths
go through the new `TestPaths.user_path` helper (which asks the same `user_root_override()`),
replacing every `ProjectSettings.globalize_path("user://…")`; the live smoke uses the same seam, so
its concept/plugin backup-and-restore code is gone. The (a) half needed no change:
`import_legacy_layout()` has read through the mocked `_read_file` since the storage refactor
(`test_legacy_layout_import` pins it), and the seam means even an unmocked read reaches only the
sandbox. Verified: a pane-spawning GUT subset left `history.db` in the sandbox and no store outside
it; the full gate green (57 scripts / 737 tests); `cargo test -p gpty-core --lib` 259 passed and the
gdext history test passed; `ci-check --fast` green; the live smoke `PASS` on Linux with the real
`concepts.json`/`workspaces.json`/`layout.json`/`settings.json` mtimes unchanged. The Windows half
is the same code path the `windows-smoke` job now runs (GUT under Git Bash + the smoke).

Commits: d17bac7

## BUILD-24

**The release workflow's build jobs inherit their token scope instead of declaring it** - **re-read**,
and the live exposure is smaller than first reported. `release.yml` has no top-level `permissions:`;
only `export-release` declares one (contents, `id-token` and attestations write), while `ci.yml`
declared one and `docs.yml` declared one only on its single job. The audit could not check the
repository default; checked now through the API: default workflow permissions are **`read`** and
workflows cannot approve pull requests, so today the build jobs hold a read-only token and nothing
is exposed - the missing block is a latent trap (a flipped default, a transferred or forked
repository) rather than a live hole. Fix: `permissions: contents: read` at the top of `release.yml`,
writes only on the job that needs them; the `lint-workflows` job is the place to keep it from
regressing if it can express the rule. Also recorded, so it is not re-derived later: every
third-party action is pinned to a full SHA, and each SHA resolves into its action's tagged history
(compare API), except `dtolnay/rust-toolchain`, which reports "diverged" - expected, since that
action's `stable` revision is a commit its maintainer regenerates (authored by him on 2026-09-03,
"toolchain: stable"), so no pin is an impostor. **Not a code change, owner action:** `main` has no
branch protection and the repository has no rulesets (API: not protected, zero rulesets), and a
pushed `v*` tag starts a workflow that holds `id-token` and attestation write and creates the
release; a tag ruleset limiting who can create `v*` tags is the cheap guard and is tracked as its
own row below. **Fixed 2026-10-24:** GitHub's code scanning listed four findings on `release.yml` -
the workflow and its `build-linux`, `build-macos`, `bundle-macos` and `build-windows` jobs.
`permissions: contents: read` is now the top of both `release.yml` and `docs.yml`; code scanning
flagged `release.yml` alone because `docs.yml`'s one job carried its own block, but `docs.yml`
needed the same top-level block: a second job added there would have inherited the repository
default. `export-release` keeps exactly its three writes, which replace the workflow scope for that
job. Guard: `scripts/lint-workflows` validates the YAML and refuses any workflow without a top-level
`permissions` block, and `ci.yml` and `scripts/ci-check` both call that one script so the rule
cannot drift from its enforcement. Verified: the script names `release.yml` and `docs.yml` and exits
1 on the pre-fix tree, passes on this one, and `ci-check --fast` is green.

Commits: d17bac7, 6b45e50

## BUILD-25

**The Linux release's CLI ships non-executable** - measured on the v0.7.0 download: `gpty` is 0644
while `gpty-gui` is 0755, so `./gpty version` fails with `Permission denied (os error 13)` and the
bundle cannot provide a working CLI at all. The Linux packaging job copies the CLI out of
`actions/download-artifact`, which does not preserve file modes; the GUI is exported in that same
job, so it keeps `+x`. The job now `chmod 0755` s the CLI before tarring. Verified: the defect is
reproduced on the v0.7.0 tar contents and the workflow change passes the fast CI workflow lint; the
next release's tar is the end-to-end proof.

Commits: 43cfc7a

## BUILD-26

**CI's dependency audit failed with a permissions error instead of naming the advisory** - found
2026-10-24 on the first red run after RUSTSEC-2026-0386 (tokio 1.53.1, unsound: the `AsyncFd`
constructors violate I/O safety) entered the advisory database on 2026-10-13. Two faults stacked:
the pinned `rustsec/audit-check` publishes its finding as a Check Run, which needs `checks: write`,
and the least-privilege sweep (`01b26e7`) left this job with only the inherited `contents: read` -
so a clean audit never called the API (the job had been green for six weeks) and the first real
finding died with "Resource not accessible by integration" one line after "Found 1 unsound", never
printing the advisory. Granting the scope would not have been enough either: a fork PR's token is
read-only, so the action can never create a check there. Fix: the job installs `cargo-audit` with
`cargo install --locked --version 0.22.2` and runs `cargo audit --deny warnings` directly - no
token, no write scope, works on forks, and the advisory text is the failure. The version is pinned
because `taiki-e/install-action` has no cargo-audit entry and an unpinned tool could change its
policy under a green build; the cost is a couple of minutes on a job that runs in parallel anyway.
`scripts/ci-check` uses the same flag, because plain `cargo audit` treats `unsound` as an allowed
warning: the local gate passed on exactly the tree that turned CI red, which is how a red CI arrived
with no local warning. `Cargo.lock` moves tokio 1.53.1 to 1.54.1 (patched from 1.53.3); nothing in
`crates/` calls `AsyncFd`, so the unsound path was never reachable here. Tests: the audit is clean
under the new flag, and the local full suite now rejects any warning CI would reject.

Commits: 701b2b8

## BUILD-27

**A release offers three downloads, not thirty-six files** - closed 2026-11-01 by v0.7.1's published
asset list. v0.7.0 published 36 assets: the three platform archives plus every GDExtension and
pinned FFmpeg library copied out of the build artifacts (`dist/gdextension/*`), which each archive
already contains. Nothing consumed them (`update_checker.gd` reads a version string and nothing
else), they made the Releases page look like a build-artifact dump, and they made the project's only
install signal meaningless: v0.7.0's "73 downloads" were 7 real bundles. `export-release` no longer
stages or uploads them, so a release is the three archives plus `SHA256SUMS`, and the checksum,
attestation and upload lists cannot disagree about the asset set. No repository test covers a
release job; the check is the next tag's asset list (the three platform archives, `SHA256SUMS`, and
`install.sh` once that row has shipped) and the same three bundles still containing their libraries.
**Verified on the v0.7.1 release:** `gh release view v0.7.1 --json assets` reports exactly **4** -
`gpty-v0.7.1-linux-x86_64.tar.gz` (46 372 269 B), `gpty-v0.7.1-windows-x86_64.zip` (57 781 760 B),
`gpty-v0.7.1-macos.zip` (95 010 805 B) and `SHA256SUMS` (283 B) - where v0.7.0 published 36;
`sha256sum -c SHA256SUMS` passes for all three archives; every archive carries `LICENSE` and
`LICENSE-EXCEPTIONS.md`; both Linux binaries are `-rwxr-xr-x` and the shipped CLI prints
`gpty 0.7.1` / `protocol: 2.0`; and the SLSA provenance attestation's subject digest for the Linux
tarball (`c7cb951c67809fa52a97cead7dc06de7fa02684eb55b655df0cdc82a37a72513`) equals that file's
sha256.

Commits: 7d82adb, 69a133f

## BUILD-28

**The MCP registry entry names a package that can be installed** - the official registry
(`server.json` + `mcp-publisher`) is where MCP-client users browse for servers, and gPTY ships an
MCP server (`gpty mcp`, 22 tools). `server.json` declares `io.github.godot-pty/gpty`, version-synced
with `crates/gpty-cli`, as a `cargo` package, with `packageArguments` `mcp` so a client runs
`gpty mcp` rather than a bare `gpty`; the crates.io ownership token is visible text in
`crates/gpty-cli/README.md` (crates.io strips HTML comments, so the hidden-comment form the docs use
for PyPI/NuGet does not verify). `scripts/mcp-registry check` validates it offline in `ci-check`.
Published 2026-10-26 (run `40373452936`) after `gpty 0.7.0` reached crates.io: read back from
`registry.modelcontextprotocol.io/v0/servers?search=io.github.godot-pty`, the entry is
`active`/`isLatest` and stores the descriptor as written - cargo package `gpty` 0.7.0, the `mcp`
positional argument, the website at `gpty.dev`. Later releases publish themselves:
`.github/workflows/mcp-registry.yml` runs on `release: published` over OIDC (no secret), refusing to
run when `server.json` does not name the released version or the crate is missing from crates.io.

Commits: c44dcd4, c05a913, 0632b4e, 6cecfd6

## BUILD-29

**The knowledge base ships inside release builds** - the vault at `docs/content/wiki` was
repository-only, so a downloaded bundle had no copy of it. `scripts/build-wiki` now packs the notes
into `godot/knowledge.json` (52 notes, content hash), the exporter includes it, and `KnowledgeStore`
seeds it into `user://knowledge/` under the content hash on first use; the built-in **Knowledge
Base** profile opens that copy with the wiki pane through the `@knowledge` token, so no machine path
is stored. A changed bundle seeds a new hash directory instead of overwriting local edits; the
source vault stays authoritative (`scripts/build-wiki --check` in CI, `scripts/build`, and the
release export). Tests: GUT bundle/seed/index/graph, pane-token and shipped-profile tests.

Commits: eadd81a, 6cecfd6

## BUILD-30

**The MCP registry workflow never fires on its own, so every release's registry entry is a manual step** - found
2026-11-01 while cutting v0.7.1: `mcp-registry.yml` triggers on `release: [published]`, but
`release.yml` creates the release with the workflow's `GITHUB_TOKEN`, and GitHub does not start a
run for an event the default token produced - so that trigger cannot fire for any release this
repository publishes. v0.7.1's entry exists only because `gh workflow run mcp-registry.yml` was run
by hand after the crates were live, and the job's own guard (refuse when the crate is missing from
crates.io) means it could not have succeeded at release time anyway, since the crates.io publish is
manual too. Shipped 2026-11-01: the trigger is `workflow_run` on the Release workflow's completion
(`types: [completed]`), gated on a run whose `conclusion` is `success`; that run was started by the
tag push, so the token-suppression rule that killed `release: [published]` does not apply. The
`workflow_run` payload carries no release object, so a first step resolves one from
`github.event.workflow_run.head_branch` — measured on this repository's live runs, v0.7.1 and v0.7.0
each report that tag as `head_branch` with `event: push` — refuses a value that is not a `v*` tag,
fetches `releases/tags/<tag>`, and stops as `publish=false` for a prerelease (a job `if` cannot
query the API). Checkout is pinned to `steps.release.outputs.tag`, so `scripts/mcp-registry check`
reads the released tree's `server.json` rather than the default branch's; a dispatched run keeps its
selected ref and, having no tag, skips the version comparison exactly as before. The descriptor and
crates.io guards are unchanged, so a version whose crates are not live still fails with its named
reason, and the registry stays a separate workflow, so an outage cannot block the artifacts.
Verified locally: `scripts/lint-workflows` passes and the resolve step's three branches were run
against the live API — `v0.7.1` gave `publish=true`/`tag=v0.7.1`, a prerelease payload gave
`publish=false`, and `head_branch=main` gave its named refusal. End-to-end proof is the next tag:
v0.7.2's registry publish must appear with no manual dispatch. A release created outside the Release
workflow now needs the dispatch path, which the workflow's header states.

Commits: 3f129fe, 39085e9

## BUILD-31

**The local Windows cross-check compiles without `--tests`, so a test-only Windows breakage passes here and fails in CI** - found
2026-11-01 by the new `Run gpty-ipc tests` step's first run (`41327889612`): `gpty-ipc`'s test build
had never been compiled on Windows, and `-Dwarnings` failed the job on `test_env::EnvVars`, a
Unix-only guard that was dead code there (unused import plus `never constructed`).
`scripts/ci-check`'s "windows cross-check" runs
`cargo check --workspace --target x86_64-pc-windows-msvc`, which never builds a `--tests` profile,
so every crate's Windows test build is unverified locally - this class of breakage has to reach
GitHub to be seen. Shipped 2026-11-01: the step runs
`cargo check --workspace --tests --target x86_64-pc-windows-msvc` with the same env and
`-Dwarnings`, and CI's native `rust-windows` job runs the same command, so the full workspace's
Windows test profiles are checked on both sides. The new profile surfaced three latent breakages,
all fixed by gating each item the way its users already were: `gpty-ai`'s OMP tests declared the
`TempScript` import, `drain_turn`, `OMP_ENV_LOCK` and `fake_script_path` unconditionally while only
`#[cfg(unix)]` tests use them; `gpty-core`'s engine tests did the same with `Action` and
`wait_for_state`; and `gpty-gdext`'s refused-bind test binds a `tokio::net::UnixListener`, which
does not exist on Windows, so it is `#[cfg(unix)]`. The step also stopped depending on a cached
FFmpeg build-script output — it points `PKG_CONFIG_ALLOW_CROSS=1`/`PKG_CONFIG_PATH` at the host
media prefix `media-deps` already builds, because `cargo check` never links (the real Windows build
and link stay the native job), and it warns when that prefix is missing. Verified with a positive
control: a temporary `#[cfg(all(test, windows))]` module with an unused import passed the old
command and failed the new one in about a second; with it removed the workspace check is clean.

Commits: 8e7d570, 39085e9

## BUILD-32

**No ruleset limits who can create a `v*` tag, which starts the release workflow** - carried from
the row above; not a code change. The API reports `main` unprotected with zero rulesets, while
pushing a `v*` tag runs `export-release`, which holds `contents: write`, `id-token: write` and
`attestations: write` and creates the release, so anyone who can push a tag can publish a release
under the project's identity. Created 2026-11-02 and validated: ruleset `tag` (id 26369813, target
tag, enforcement active) blocks tag creation, update and deletion, blocks non-fast-forward pushes,
and requires signed tags; it covers `~ALL` tags and bypasses only `OrganizationAdmin` (always). The
security goal holds - nobody but an org admin can create a tag, and an admin's push is exactly the
release path. Decided 2026-11-02: `required_signatures` stays and signed tags become the release
procedure - the release skill now creates `git tag -s` and verifies with `git tag -v` before pushing
(and `git tag -f -s` when a tag must move). The clone had no `user.signingkey` configured, so the
first signed release needs a key. The remaining proposal stands: narrow
`conditions.ref_name.include` to `refs/tags/v*` if non-release tags are expected. Add a
`RepositoryRole` maintain bypass only if a non-admin maintainer is to cut releases, and if it is
added, signed tags become mandatory for them. Verification:
`gh api repos/godot-pty/gpty/rulesets/26369813` shows the active rules; no repository test can cover
it.

Commits: 6b45e50, 11f5274, 39085e9

## BUILD-33

**The default branch is protected; Branch-Protection is 6/10, with required checks and admin enforcement still open** - closed
2026-11-02. `main` now requires a pull request with one approving review (code-owner reviews
requested), blocks deletion and force-pushes, requires signed commits and conversation resolution,
and sets `strict` status checks with an empty check list. `enforce_admins` is `false`, so the
maintainer's direct push is the current trunk-based bypass; no CI/Docs/CodeQL check is required. The
first Scorecard run after the change reads **Branch-Protection 6/10** (was 0 on `a84311a`), overall
**7.7**, with "not maximal on development and all release branches"; the remaining work is the
v0.9.3 branch-protection row. Verification: the API returns the settings above; Scorecard's
published result carries the 6/10.

Commits: 39ef2cf, 6cecfd6

## BUILD-34

**Dependencies are checked for known advisories but not for source, licence or duplicate-version policy** - CI
runs `cargo-audit` on the committed `Cargo.lock` and nothing else; there is no `deny.toml`, so a git
or path dependency, a licence the release cannot ship, or a yanked crate passes. Shipped 2026-11-02:
`deny.toml` at the repository root is the policy - `[licenses]` allows the set the graph actually
uses (MIT, Apache-2.0 and its LLVM exception, BSD-2/3, ISC, MPL-2.0, Unicode-3.0, Unlicense, Zlib)
plus the project's own GPL-3.0-or-later, with two named exceptions for the WTFPL FFmpeg binding
crates (the C libraries' LGPLv3 is LICENSE-EXCEPTIONS.md's, not this file's); `[sources]` allows
only crates.io and denies unknown registries and git; `[advisories] yanked = deny`;
`[bans] multiple-versions = warn`; and `[graph] all-features = true` so the local gate and CI check
the same graph. `ci-check` gained a `cargo deny check` step (skips locally when the tool is absent,
fails under CI), and GitHub runs the pinned `EmbarkStudios/cargo-deny-action` (v2.1.1) as its own
job beside `cargo-audit`, which still owns advisories. Verified locally with a throwaway project: a
path dependency licensed BSD-4-Clause fails (`license is not explicitly allowed`) and a `file://`
git dependency fails the source rule (`detected 'git' source not explicitly allowed`); the workspace
itself reports `advisories ok, bans ok, licenses ok, sources ok`, with only duplicate-version
warnings.

Commits: d17bac7, 11f5274, 39085e9

## BUILD-35

**One full gate run leaves 1092 files and directories in `/tmp`, and nothing removes them** - measured
2026-10-31: `ls -d /tmp/gpty-ipc-* /tmp/gpty-plugin-store-*` returned 156 sockets and 936
directories, naming exactly 26 process ids (`gpty-ipc-<kind>-<pid>.sock`, six kinds;
`gpty-plugin-store-<pid>-<case>`, 36 cases) - the serial and parallel `cargo test` passes of one
day's gate runs. Nothing breaks today (the sockets are empty files, the directories a few KiB), but
the count only grows, a bound but never-unlinked `UnixListener` keeps its inode until reboot, and a
full `/tmp` eventually fails a spawn. Fix: one helper that creates a path under
`std::env::temp_dir()` and removes it on drop (a guard struct, or `tempfile::TempDir` if that
dev-dependency is acceptable), used by every test that binds a socket or builds a store, plus an
explicit unlink in the few tests that keep a listener open to prove a behaviour. The fuzz media
target has the same exposure: it writes `gpty-fuzz-media-<pid>.mkv` per input and removes it on
return, so an abort (the OOM it found) leaves one behind; its temp path belongs in the same guard.
Tests: the guard removes the path on success and on panic, and the gate asserts no new `gpty-*`
entries under `TMPDIR` after the suite (count before, count after). Shipped 2026-11-02: the guard is
`tempfile::TempDir` (the row's allowed option), now a dev-dependency of `gpty-ai`, `gpty-cli`,
`gpty-core`, `gpty-gdext`, `gpty-ipc` and `gpty-media`, and a plain dependency of the fuzz
workspace. Every test artifact is created inside one bound to the test body, so it is removed when
the test ends - on success and while a failed assertion unwinds - instead of by a hand-written
`remove_file` at the end that a panic skips. That covers the sockets (server, client, transport,
gdext), the plugin-store trees and plugin-move fixtures, the history and vault SQLite files, the
fake CLI/OMP/Godot scripts, the media fixture files (fifo, symlink, garbage), the CLI marker files,
and `flood_probe`'s database; helpers that used to hand back a bare path now hand back the guard
with it (`temp_vault`, `temp_db`, `temp_scratch`, `scratch`, `test_dir`, `start_server`, `serve_at`,
`start_test_server`, `spawn_socket`, `fake_gui`, `temp_file`), and the hand-rolled guards
(`TempScript`, the vault fixture's `Drop`) became `TempDir` owners. The few tests that keep a
listener open to prove a refusal need no separate unlink: the guard removes the socket after the
listener it owns has dropped, which is the same order a stale path is replaced in. The fuzz media
target writes its per-input MKV in one too; an abort or OOM still runs no destructor, so that one
case is libFuzzer's crash path and is documented in the target rather than papered over. The gate:
`scripts/ci-check` step 4 creates a `mktemp -d` directory and runs *both* cargo test passes with
`TMPDIR` pointing at it (an EXIT trap removes it if the run is interrupted), then step 4.3 fails
with the leftover paths if anything is still in it - an empty isolate rather than a before/after
count of `gpty-*`, so an artifact under any name is caught. Measured 2026-11-02: both passes leave
**0** entries, and a normal workspace run leaves the real `/tmp` count unchanged (429 pre-existing
entries before and after; the 1092 the row counted were accumulated across earlier days' runs). The
gate was also verified by planting a deliberately unguarded test (`std::fs::write` into
`std::env::temp_dir()`, no guard): `ci-check` failed at *temp artifacts* and named
`/tmp/gpty-gate-tmp.<rand>/gpty-leak-probe-<pid>` twice (serial and parallel passes), then passed
again once the plant was removed. Tests: `crates/gpty-ipc/tests/temp_paths.rs` (2 passed) pins
`the_guard_removes_a_bound_socket_on_success` and
`the_guard_removes_a_bound_socket_when_the_test_panics`; the `tempfile` addition costs three
packages in the lock (`tempfile`, `getrandom`, `r-efi`), all MIT/Apache-2.0, and `cargo deny`
reports the same policy as before. `testing.md` states the rule and the gate so a new test does not
have to rediscover it.

Commits: b3e653e, 39085e9, 86622a4

## BUILD-36

**No gate checks that the code a roadmap row cites still exists** - measured 2026-10-31: the chain
pages carry 45 `path:line` citations (40 distinct), and they resolve today only because a reader
checks them by hand - 5 name a repo-relative path, 34 name a bare file name that has to be matched
against the tree, and 1 is ambiguous (the `lib.rs` citation at line 250 in v0.8.md matches five
`lib.rs` files). `scripts/docs-check` validates links, anchors and row shape, but nothing inspects
the evidence inside a row, so a rename or a move turns a row's proof into an unverifiable claim with
every gate green. Existence is the honest test, not line content: tacit's staleness step measures
that the deletion of a subject a fact names is a useful signal while a changed line that merely
shares a name is not. Shipped 2026-11-02: `scripts/docs-check` indexes the repository once (skipping
`target/`, `dist/`, `godot/bin/`, `godot/.godot/`, `fuzz/target/` and the vendored addons), extracts
backticked `path:line` citations from every roadmap row, and resolves each: a token with `/` must
exist as a repo path, a bare basename must name exactly one file, and a missing or ambiguous one
fails with the fix spelled out (the ambiguity message prints the first real path). Existence only,
as the row argued: a line that moved is still evidence, a deleted subject is not. The current set
had three problems, all qualified: the v0.8.md cwd citation at lib.rs lines 250-269 now names the
gdext lib, and this row's own ambiguity example was reworded so the gate does not read its prose as
a citation. Verified with a three-row scratch table: a valid citation passed, a nonexistent file
failed with the missing-file message, and an ambiguous basename failed with the five-file message;
with the scratch removed the gate reports OK over 371 rows.

Commits: f460c31, 39085e9

## BUILD-37

**Supply-chain posture is asserted by our own rules and never read back the way an outside reviewer reads it** - the
repository pins every third-party action to a full SHA, attests every release asset and
checksum-verifies every CI download, but nothing turns those facts into a score. Run OpenSSF
Scorecard once ([ossf/scorecard](https://github.com/ossf/scorecard)) - `scorecard --local .` for the
checks that need no token, or the hosted run with a repository token for the API-backed ones - and
record the result in this row: the checks the existing work should already satisfy
(Pinned-Dependencies, Dangerous-Workflow, Token-Permissions, and Branch-Protection once the `v*` tag
ruleset row lands) read high or explain themselves, and the ones never examined (Signed-Releases
beyond attestation, Fuzzing, a dependency-update bot, Security-Policy) say what a reviewer would
still flag. Set up 2026-11-02: `.github/workflows/scorecard.yml` runs the pinned
`ossf/scorecard-action` v2.5.0 on a weekly schedule, on a push to main, on a branch-protection-rule
change and on dispatch; it uploads the SARIF through the same pinned `codeql-action/upload-sarif`
the CodeQL job uses, publishes the result to the OpenSSF API, and keeps the raw report as an
artifact. Top-level `permissions: read-all`, with only `security-events: write` and
`id-token: write` on the job; `scripts/lint-workflows` passes. The cheap item is done too:
`.github/dependabot.yml` opens one grouped weekly pull request per ecosystem (cargo, the fuzz
workspace's cargo, GitHub Actions), since SHA-pinned actions otherwise never move. The score itself
is the first run after the next push - the artifact and the public API hold it - and its flagged
checks become rows in priority order rather than edits here; that run is the baseline this row's
verification asked for. Baseline (first run, commit a84311a): **6.9**. Checks: Security-Policy 4
(the policy is detected, but Scorecard found no linked URL; the private-reporting URL is added in
this commit and the next run reads it), Signed-Releases 0, Code-Review 0, Branch-Protection 0,
CII-Best-Practices 0, Contributors 0, CI-Tests -1, Packaging -1. Deferred as structural to a
main-only, no-PR, single-maintainer repository rather than defects: Code-Review and CI-Tests need a
pull-request flow AGENTS deliberately does not use; Contributors needs multiple organizations;
CII-Best-Practices needs a badge application; Packaging needs a packaging workflow the release does
not use. The two actionable findings are queued as rows above: a branch ruleset for main, and a
signature/provenance asset on each release.

Commits: f460c31, 39085e9, 8ab21ed

## BUILD-38

**`gut-check` hung on a GDScript parse error instead of failing fast** - observed 2026-10-31 while a
`terminal_manager.gd` edit had a parse error (`Cannot infer the type of "horizontal" variable`): two
`./scripts/gut-check` runs were still alive at a 600 s cutoff, while `testing.md` records that path
as ~1.3 s (the collector breaks into Godot's debugger, exits 0, and the parse-error line is the
signal the script judges). The live smoke reported the same error at once, so the error itself is
visible; the gate's failure mode is the question. Not established: whether headless Godot waits at
the debugger break, or the runs were disturbed by the session's backgrounded shells (the sandbox is
per-run, so socket and user dirs are not shared). Fix: reproduce with a deliberate parse error under
a hard timeout, then run the collector non-interactively or give `gut-check` a watchdog that prints
the parse-error line and fails - a gate that waits hides the error it exists to report. Shipped
2026-11-02: `gut-check` owns the clock. It launches Godot in the background with its output in the
log file and streams that file with `tail -f`, then polls the process: the first `SCRIPT ERROR` /
`Parse Error` / `Failed to load script` line ends the run on the spot (the collector cannot be
judged after it), and `GUT_TIMEOUT` (validated as a whole number, default 600 s) ends it at the
deadline. Both paths escalate SIGTERM → one second → SIGKILL, because Godot does not die on SIGTERM
while a script waits - measured 2026-11-02, `timeout 300` was still alive with its Godot child after
seven minutes, which is exactly how two runs survived a 600 s cutoff. `timeout` is no longer used,
so stock macOS is bounded too; the external `STATUS 124` test became two explicit flags, so the
verdict says which path ended the run. Reproduced the row's failure first: a unit test with
`var horizontal := NotAType.new()` under `GUT_TIMEOUT=60` spent the whole 60 s and only the timeout
produced a FAIL. After: the same file fails in **2 s**, printing both parse-error lines and
`the run was aborted as soon as Godot reported a script/parse error - it cannot be judged`;
`GUT_TIMEOUT=2` on a healthy run returns in 2 s with `exceeded 2s` and leaves no Godot process; the
healthy suite passes (72 scripts, 913 tests, 134 s). `testing.md`'s GUT bullet states the
watch-the-log and SIGTERM→SIGKILL rules. The same session surfaced a separate flake, queued as its
own row below.

Commits: 7b4c782, 5b7e74e

## BUILD-39

**A documentation-only change pays for the whole suite** - measured on a green run: the code
workflow ran all eight jobs for any push (~4 minutes warm, up to ~30 when the Windows vcpkg tree
rebuilt), and `scripts/ci-check` ran nine gates - GUT and the live smoke included - for a roadmap
edit, on every pre-push. Both now make the same split: `ci.yml` ignores docs-only changes
(`docs/**`, `**/*.md`, `godot/knowledge.json`, `LICENSE`; `paths-ignore` skips only when every path
matches, so a mixed commit still runs everything), and the local gate detects the same set and runs
just `docs-check` + `build-wiki --check`. The docs-only push's gate is the Docs workflow, which now
also verifies the knowledge bundle - until this change that check existed only in the local
pre-commit hook, so a stale bundle could reach main with CI green. Local detection is conservative
and judges what is being validated: the push range from the pre-push hook (`CI_CHECK_RANGE_FROM`,
which wins over an exported `CI`), the index under `--fast`, the unpushed commits plus working tree
for a manual run, and the full suite whenever the set is empty or unknown; `CI_CHECK_FULL=1` forces
it. Verified: a docs-only commit starts no CI run and its Docs run passes; a docs-only pre-push
prints the banner and runs two gates; a code commit still runs the full local suite and all eight
jobs. Found on the way: the installed pre-push hook was a stale *copy*, so `githooks/` edits never
took effect - `scripts/install-hooks` replaced it with the symlink, and the contributing note says
so. Extended 2026-10-31 after a `scripts/docs-check` edit dragged the whole suite: the class is now
"only gates the Docs workflow runs", which adds `scripts/docs-check` and `scripts/build-wiki` to
both lists (the Docs job executes both), keeps every other script on the code side (each one builds
the app, drives Godot or runs a gate), and never splits Rust from Godot because the GDExtension is
one boundary; `./scripts/ci-check --classify` prints the changed set and the suite it selects
without running anything. Verified both ways in a scratch worktree: a docs-plus-gate-script commit
takes the two-gate path in seconds, a `crates/` commit takes the full suite.

Commits: f3d5343, f460c31

## BUILD-40

**CI spends most of its time rebuilding things it already built** - measured on a green run
(`5df60a0`, all eight jobs): wall clock 413 s, with `windows-smoke` 413 s, `gut-tests` 295 s,
`rust-tests` 204 s and `cargo-audit` 182 s. Three line items, and two of them were cache defects
rather than cost. (1) `windows-smoke` recompiled **every** dependency (150 s) *after a cache hit*:
its `target` cache shared a key with `rust-windows`, which populates it with `cargo check`
artifacts, and a check-shaped target can never satisfy a `cargo build` - a save only happens on a
miss, so the build-shaped snapshot was never written. The two jobs now use `-cargo-build-` and
`-cargo-check-` keys. (2) `gut-tests` and `rust-tests` each built the pinned FFmpeg from source
every run (~105 s and ~112 s); the 11 MB built prefix is now cached under
`hashFiles('scripts/media-deps', 'crates/gpty-media/components.txt')`, and `media-deps`'s `.stamp`
(version, components checksum, platform, assembler) still decides whether to skip, so a stale entry
costs a rebuild and never correctness. (3) `cargo-audit` spent 173 s of its 182 s job compiling
`cargo-audit` and 3 s running it; the pinned binary is cached under its version key and a miss still
builds it from crates.io with `--locked`. Measured on a rerun of the same commit (warm caches):
`windows-smoke` **268 s** (build 150 -> 28), `gut-tests` **197 s** (media deps 105 -> 0, cache
restore 2 s), `rust-tests` **93 s** (112 -> 0), `cargo-audit` **14 s** (173 -> 0), so wall clock
**413 -> 268 s** with no test removed and no pin relaxed - the FFmpeg tarball is still
SHA256-verified on a build, the audit tool's version is in its cache key, and every action SHA is
unchanged. What is left: `windows-smoke`'s GUT step (131 s) is now the largest single piece, and
splitting it would need `gut-check` to run and judge one directory at a time; the Linux Godot
download (7 s, and a network dependency that failed once) could be cached by its SHA512 while still
verifying the archive. Neither is worth the churn yet. The tell if a cache is evicted rather than
cold is the `Cache …` step's `Cache not found for input keys` line together with that step's time
coming back (`Build CLI and extension` 28 s -> 150 s, `Build media dependencies` 0 s -> 105 s);
`gh api repos/godot-pty/gpty/actions/caches` lists the live keys and sizes, and a miss right after a
`Cargo.lock` or `scripts/media-deps` change is expected rather than a fault. No alert is configured
for it: the miss is expected on every lock change, so a warning would be noise.

Commits: 6954091, 03ed949

## BUILD-41

**The README's health signals did not match the project's actual posture** - the first badge line
carried a Reddit subscriber badge (a community metric, now in the site's navbar) and no OpenSSF or
SLSA signal. Added a second centered line with the OpenSSF Best Practices badge (project 16201; the
badge read **in progress** at capture and now reads **passing**, 2026-11-02) and **SLSA Build Level
2** - the level GitHub documents for artifact attestations by themselves, which is what
`release.yml` uses (`actions/attest-build-provenance` in the same job, not the reusable-workflow
isolation that would claim L3). The SLSA badge links to a new `### Verifying releases` anchor, so
the claim points at the `gh attestation verify` instructions rather than the top of the README. The
Status section gains one paragraph naming OpenSSF Scorecard, Best Practices, SLSA L2 and the pending
LFX application, so the badges are not the only statement of intent. Evidence: both badge URLs
return 200 (`bestpractices.dev` aria-label is now `passing`; `slsa.dev` aria-label is `level 2`),
and `docs/assets/repo/README.md` is the mirrored copy.

Commits: 2ba3a60, 39ef2cf

## BUILD-42

**The release screenshot script captures a doomed second instance when a GUI is running** - fixed
2026-11-03: `scripts/ui-sandbox` creates one 0700 temp root and exports `HOME`,
`XDG_DATA_HOME`/`XDG_CONFIG_HOME`/`XDG_STATE_HOME`/`XDG_CACHE_HOME`/`XDG_RUNTIME_DIR`,
`GPTY_TEST_USER_DIR` and `GPTY_SOCKET`, and clears `GPTY_SECRET` plus
`BASH_ENV`/`ENV`/`PROMPT_COMMAND`/`PS1`/`PS2`/`CDPATH`/`HISTFILE` (a pane's shell no longer reads a
personal `.bashrc` into the image). `scripts/screenshot-gpty`, `scripts/ui-capture` and
`scripts/ui-capture-check` all source it, so a capture never depends on the developer's desktop
state. Verified 2026-11-03 while a real gPTY 0.7.2 GUI owned the desktop's control socket: the full
capture check (27 staged launches) ran normally, and `--state` waits for the harness's ready file so
the frame is captured after staging instead of on whatever frame the window first showed. Found
2026-10-19 while capturing the v0.6.0 screenshot.

Commits: d17bac7, 6cecfd6, 113afd7

## BUILD-43

**`ui-capture-check` refuses a state subset that leaves out `settings`** - found 2026-11-06 while
adding the `file-dialog` capture state: the usage line is
`scripts/ui-capture-check [--keep <dir>] [state...]`, but `PERTURB` is fixed to `settings`, so
naming any other state alone fails with `perturb state 'settings' is not in the state list` instead
of checking the state the caller named - the natural invocation for one new state cannot run. Fix:
default `PERTURB` to the first state in the list (or add a `--perturb` flag), so the locality half
stays meaningful for any subset. Fixed 2026-11-06: `PERTURB` defaults to `settings` when the list
has it and to the first named state otherwise (`--perturb` still overrides), and a perturbed capture
of a state with neither an overlay nor a pane no longer silently no-ops - `_perturb(state_name)`
fails with `state '<name>' has no overlay or pane to perturb`, and the check reports "no perturbed
capture produced an image" instead of restating that as "the perturbed control changed no image".
Verified on the development build: `scripts/ui-capture-check --keep <dir> file-dialog` passes (two
runs pixel-identical, only `file-dialog` changed, 11 s), `settings sidebar` still perturbs
`settings`, `empty-workspace` exits 1 with the harness's own sentence, and `bash -n` is clean.

Commits: 0681359, 5ce59b2

## BUILD-44

**The capture harness can hang forever with a blank, uncloseable window** - found 2026-11-04 by the
operator while `scripts/ui-capture-check` ran: one launch (`window-800x500`, the sixteenth of the
run) stalled during engine start-up - its log ends after the Vulkan device line, before any project
code runs - and left a blank 800x500 window whose event loop never ran, so the window ignored its
close request and the check had made no progress for 23 minutes. It does not reproduce (the same
state captures in 3 s, and nothing in the project is executing at that point), so the stall is an
engine/display start-up one; what was the harness's own defect is that nothing bounded it.
`scripts/ui-capture` now bounds each launch (`CAPTURE_TIMEOUT`, default 120 s) with TERM then KILL,
prints `produced no result in Ns - killing the launch`, and exits non-zero, which `ui-capture-check`
already reports as a failed state. Verified: a normal capture writes its PNG in about 3 s,
`CAPTURE_TIMEOUT=1` kills a launch and exits 1 with no process left behind, and the bound covers
both capture and `--audit-focus` launches (`--hold` stays unbounded on purpose: it waits for the
desktop grab).

Commits: cf9a0cc

## BUILD-45

**The focus audit stops inside the first keyboard ring** - closed 2026-11-06:
`KeyboardFocus.tab_components(controls)` maps the whole traversal - every control not yet claimed is
walked through `find_next_valid_focus()`, each walk stopping at null, at a control another component
claimed, or when it returns to its own first member (`closed`, i.e. an explicit ring) - and
`_audit_focus` prints the first component as `tab-order` and each later one as `ring[n]`/`flow[n]`,
then `components=/rings=/reached=`. Measured on `wiki-vault` with this build: 3 components, 1 closed
ring, 83 of 83 focusable controls reached (the old walk printed 5), with the pane-chrome ring and
the wiki note toolbar's flow named separately. `test_keyboard_focus.gd` pins two rings as two closed
components and a second start inside a ring adding nothing.

Commits: b499d7c, 6918477

## BUILD-46

**The colour-override census is a gate, not a convention** - closed 2026-11-05:
`scripts/check-theme-tokens` (python3, the `check-log-hygiene` mould: docstring, exit 0/1, reads
only) scans `godot/scenes/**/*.gd` and fails a line that calls `add_theme_color_override` or reads
`UiPalette.active()` at class-body level - field and `const` initializers, `@export` defaults,
inner-class fields, and a class-level lambda body, decided by an indentation stack that a `func`
opener interrupts, so an in-function read (the correct per-call read) passes. `# theme-ok: <why>` on
the line or within the three above is the reviewed exception, the way `// log-ok:` works.
`scripts/ci-check` runs it as step 3.3 in the fast suite, and `docs/content/docs/agents/gdscript.md`
names it next to the grep census. The check starts clean because the seven `settings_manager.gd`
chrome field initializers and the seven `load_settings` fallbacks now route through
`static func _chrome_default(key)`, which reads the existing `CHROME_COLOR_TOKENS` table, so that
table is the one place a setting's default token is written. No allowlist was needed for the two
sources the row anticipated: the palette's own tables are built inside functions and the contrast
test lives under `godot/tests`, so the `godot/scenes` scan is clean as it stands. Verified:
`check-theme-tokens: no cached palette colours in 57 GDScript files`, and a fixture self-test
reports the override, the indent-0 field read, an inner-class field and a class-level lambda body
while a `# theme-ok:` line and an in-function read report nothing. The gate runs only in the local
suite; closing that cloud gap is the v0.9.4 row **The static gates run only in the local pre-push
suite, never in CI**.

Commits: 017e1cb, 611b8f0, 8205717

## BUILD-47

**The screenshot script hung on a capture backend that cannot grab, and `set -e` hid it** - found
2026-11-06 while capturing this release: `scripts/screenshot-gpty` preferred ffmpeg's
`x11grab -window_id`, which on this XWayland session attaches to nothing and says nothing (measured:
no output in 30 s where ImageMagick's `import` produced the frame immediately), and the call sat
bare under `set -e`, so the `timeout` guard that was meant to bound it aborted the script instead of
letting the fallback run - a full run ended after the window wait with exit 124 and empty stderr.
Fixed 2026-11-06: the backends are a list tried under `CAPTURE_TIMEOUT` (`SCREENSHOT_TIMEOUT`,
default 20 s) inside an `if`, so a failing or timed-out backend hands over instead of aborting;
`SCREENSHOT_CAPTURE=ffmpeg\|import` pins one; and the failure names every backend tried. Verified by
capturing all six `v0.8.0_<n>.png` images on this machine (ffmpeg timed out, `import` captured).
Known, not fixed: a hard kill of the script (`timeout`, Ctrl-C at the wrong moment) still leaves the
sandboxed app running, because the `EXIT` trap does not run on `SIGTERM`; the leaked window was
killed by hand after this release's captures, and the hang that forced those kills is gone.

Commits: ae22ac5

## BUILD-48

**A CLI test depended on a process-global version-probe latch, so the parallel cargo pass failed** - found
2026-11-09 while running the full gate for the history-search keyboard work: `cargo test (parallel)`
failed in `crates/gpty-cli/src/tests.rs::plugin_commands_probe_the_gui_version_first` with
`probes == 0`. `daemon::VERSION_OBSERVED` was one process-wide `AtomicBool`, so whichever test read
a `version` response first silenced every later probe; `reset_version_latch` cleared it, but a
concurrently running test could set it again between that reset and the probe, and the assertion
(`== 1`) then saw zero. The latch is now keyed by endpoint (`Mutex<Vec<String>>`, the path every
call site already passes): production has one endpoint and still probes once, while a test's own
socket cannot be observed by another test's probe, so the test is deterministic. `VERSION_WARNED`
stays process-global - the mismatch is a property of the binaries, not of the command. Evidence:
`cargo test -p gpty --bin gpty` passes 112/112 with default parallelism three runs in a row (and
112/112 with `--test-threads=1`); the serial pass already passed, only the parallel one failed
before the fix.

Commits: 5f8e818

## BUILD-49

**Back-to-back docs pushes make the Docs workflow fail at its deploy step** - fixed 2026-11-10.
Found 2026-11-09 while closing the history-search keyboard work: three docs pushes in one session
produced two red `Docs` runs, both failing only at `Deploy to GitHub Pages` while every content step
passed (`check markdown`, the knowledge-bundle check, the Hugo build, the three render
verifications). Two distinct causes, one per failure: the newer run was refused with
`Deployment request failed … due to in progress deployment. Please cancel <sha> first or wait for it to complete`
(400), and the earlier one asks for artifact metadata immediately after `upload-pages-artifact`
reports success and gets `Found 0 artifact(s)` (runs 42688595589 on `ac5fd0a`, 42690667476 on
`71c04e8`). `gh run rerun --failed` was not a recovery path either: re-running the job uploaded a
second `github-pages` artifact into the same run, and the deploy then died with
`Multiple artifacts named "github-pages" were unexpectedly found … Artifact count is 2` (run
42690667476 on `71c04e8`); only a fresh run deployed. Fix: a workflow-level
`concurrency: group: pages, cancel-in-progress: false` queues runs instead of racing them; the
content steps and `Upload pages artifact` stay in `build` under `contents: read`, and the new
`deploy` job (`needs: build`, `timeout-minutes: 15`, `actions: read` + `contents: read` +
`pages: write` + `id-token: write`, `environment: github-pages`) holds only `actions/deploy-pages`,
so a `--failed` rerun touches it alone; a wait step polls the run's artifact list (30 × 2 s) for
exactly one `github-pages` artifact first, which is the 0.39 s case handled instead of met by luck -
run 42688595589 was the only live run when its deploy queried at 19:59:37.693 and answered
`Found 0 artifact(s)` at 19:59:37.790, the next run being created at 19:59:42. `workflow_dispatch`
was already present (added in `7d09e0c`), so no retry switch was added; both Pages actions keep
their pinned SHAs. Measured on the acceptance pair, pushed 10 s apart: run 42908063437 (`9cd8b13`)
created 21:45:11Z, build 21:45:14→21:45:28, deploy 21:45:36→21:45:49, `success`; run 42908091183
(`64866cb`) created 21:45:21Z but queued until the first finished, its build starting 21:45:52 - two
seconds after the first run ended - then deploy 21:46:09→21:46:56, `success`. No job of the two runs
overlapped, the `github-pages` deployments were recorded in order (`9cd8b13` at 21:45:28, `64866cb`
at 21:46:04), so the newer sha deployed last.

Commits: 0284b88, ba97924

## BUILD-50

**Rebuilding with a GUI open kills it with SIGBUS** - found 2026-11-13, twice in one session:
`scripts/build` copied the new `libgpty_gdext` over `godot/bin/` with `cp`, and a running
`godot --path godot` that had that library mapped died on the write
(`fish: Job 1, 'godot --path godot' terminated by signal SIGBUS (Misaligned address error)`), taking
every pane in it down. Fix: the install writes `$LIB_DST.new`, chmods it and renames it over the old
name, so a process that already mapped the library keeps its inode and no build can kill a GUI.
Verified by rebuilding with a dev GUI running.

Commits: 09c2da2

## BUILD-51

**The export still rewrites `dist/gpty` under a running export** - fixed 2026-11-13, found while
fixing **Rebuilding with a GUI open kills it with SIGBUS**: the library install was atomic, but
`scripts/build`'s Godot export wrote `dist/gpty`, `dist/gpty.pck`, the exported
`libgpty_gdext.linux.x86_64.so` and the bundled FFmpeg libraries in place, so a `dist/gpty` instance
(the accessibility probe's, a demo recording's, a user's copy) that had them mapped died with the
same SIGBUS. `scripts/build` now exports into `dist/.stage.XXXXXX` (on `dist/`'s own filesystem, so
every later `mv` is a rename), bundles the media runtime there, and installs the finished set entry
by entry through one `install_atomic` helper - a file renamed over the old name, a directory
(`dist/licenses`) renamed aside first and the old one then removed - which the `godot/bin/` install
uses too, so a failed export leaves the previous build untouched. `dist/` stays a mixed directory
(`aur/` tracked, `ffmpeg/` the pinned inputs), which is why the set is installed entry by entry
instead of swapping the directory. Verified against a sandboxed running export, its maps read with
`GPTY_ALLOW_DEBUG=1` (the app clears `PR_SET_DUMPABLE`): one pane created, then `./scripts/build`
under it - rc 0, process alive, `list-panes` still answering with that pane, all 7 files it had
mapped (`dist/gpty`, `libgpty_gdext`, the five `libav*`/`libsw*`) reading `(deleted)` in
`/proc/&lt;pid&gt;/maps` while the on-disk inodes moved (gpty 808996 → 809031, pck 808997 → 809032,
gdext 808999 → 809034), no `dist/.stage.*` left, `dist/aur` and `dist/ffmpeg` untouched; the
installed bundle then launched fresh, spawned a pane, injected and matched a marker through
`pane-wait`, and `daemon stop` exited cleanly with no error in its log. pitfalls.md carries the
trap.

Commits: af03ed0, fa51ab1

## BUILD-52

**The sandbox cleanup leaves the caller's shell without `HOME`** - fixed 2026-11-13:
`gpty_sandbox_init` records every variable it overrides or unsets (`HOME`, the five XDG paths,
`GPTY_TEST_USER_DIR`, `GPTY_SOCKET`, and the secret/prompt list), keeping the "was unset" case, and
`gpty_sandbox_cleanup` puts each back instead of unsetting it — so a shell that sandboxed and
cleaned up no longer meets `HOME: unbound variable` in the next `set -u` script (measured
2026-11-13: `./scripts/build` died at its export-template check, and the failed build is what left
`godot/bin` half-installed). Verified by a round trip that asserts `HOME` and `XDG_DATA_HOME` come
back exactly as found, including the unset case.

Commits: 3d0331a, 09c2da2

## BUILD-53

**The defect-class check is a manual release step, so a release can ship an undeclared fix** - found
2026-11-15 while wiring the check into the release; fixed in the same session:
`.github/workflows/release.yml`'s `export-release` checkout fetches full history (`fetch-depth: 0`)
and runs
`./scripts/fix-forensics --check --since "$(git describe --tags --abbrev=0 --match 'v*' HEAD^)"`
before the export, falling back to `--check` on the first release. A failure stops the export job
before any release archive is created, and the previous tag is computed, so every `v*` tag runs the
right range with no version to maintain.

Commits: d1ccbbb, bfa1803

## BUILD-54

**The capture harness compiles before autoloads, so pane-bearing states capture bare pane bodies** - found
and fixed 2026-11-16 (build 0.8.4), reproduced on `HEAD` as well as the fix build.
`godot/tests/bench/ui_capture.gd` is a `-s` SceneTree entry point, which compiles before autoloads
exist; a typed `AgentBadge` and a static `A11y.VALUE_META` pulled `agent_badge.gd` ->
`accessibility.gd` -> `PaneBody` -> the `PaneCwdStore` autoload, so the entry point failed with
`Identifier not found: PaneCwdStore` (reported at `pane_body.gd:201`). The image was still written,
with every pane body a bare `Control` (`Parameter "p_script->implicit_initializer" is null`, then
`Control (TerminalPane)` for `pane_label`), which is why `palette-commands`, `settings` and
`first-launch` captured the Getting Started guide where a terminal belongs; `ui-capture-check`
passed because it compared two equally broken images. Fixed: the badge lookup is untyped
(`get_node`) and the accessibility constant comes from `load("res://scenes/ui/accessibility.gd")` at
runtime, so the entry point's compile graph stops before a script that names an autoload;
`scripts/ui-capture` now keeps the engine log and exits 1 on `SCRIPT ERROR` or
`Failed to load script`, so a capture cannot be produced by a script that did not compile (tested
with a fake engine that prints one: exit 1). Verified: the `settings` and `palette-commands`
captures now show the restored terminal behind the overlay, and `ui-capture-check` passes both
states and the `settings` perturb.

Commits: c6d0d8f

## BUILD-55

**A release CLI is installed by linking the download, so an upgrade leaves a dangling `gpty` on PATH** - found
2026-11-15 from an OMP start-up failure,
`MCP server failed to connect: gpty [config: /…/mcp.json]: Executable not found in $PATH: "gpty"`:
`~/.local/bin/gpty` was a symlink into `/mnt/App/gpty-cli/`, a directory cleaned up months earlier,
so `ls` showed the link and `execvp` found nothing - the same message a missing binary prints.
`scripts/install-cli` owns one stable layout instead: it copies a bundle (an extracted directory or
the release `.tar.gz`) to `$GPTY_INSTALL_ROOT/<version>` (default `~/.local/opt/gpty`), repoints
`current` at it, and links `~/.local/bin/gpty` and `gpty-gui` through `current`, so an upgrade is
the same command with the newer bundle and no download path is ever a PATH entry; `--keep N` prunes
old versions (default 2), `--force` replaces a regular file or a different same-version bundle, and
`--check` prints the install, every `gpty` on PATH in order (dangling / behind / the one `execvp`
would run) and answers an MCP `initialize` through that CLI, exiting 1 when the lookup does not
reach the install. Verified 2026-11-15 in a scratch root: 0.8.3 → 0.8.2 → 0.8.0 rotated `current`
and pruned to the two newest, reinstalling the same tarball was a no-op, a 0.5.5 CLI placed earlier
on PATH made `--check` exit 1, a dangling-only PATH and a missing `bin/gpty` each exited 1, a
regular file at `bin/gpty` was refused without `--force`, and the real install
(`~/.local/bin/gpty -> ~/.local/opt/gpty/current/gpty`, 0.8.3) answered `initialize` and listed its
27 tools; `--check` then exits 0. Documented in CONTRIBUTING's CLI section, the README CLI section
and `skill://gpty-omp-integration`.

Commits: ad82705, a4248de

## BUILD-56

**`scripts/install-cli` has no syntax gate** - fixed 2026-11-16 (build 0.8.4): the installer joined
both tooling lists in `scripts/ci-check` - `run_tooling_scripts`' `bash -n` loop (the gate that
executes it) and `tooling_class_path` (the list that makes a change to it a tooling-class range
instead of a full suite that never runs it) - and the section comments now say "tooling scripts"
instead of "the measurement scripts". `docs/content/docs/agents/testing.md`'s tooling-class
paragraph lists all five scripts (it was already missing `scripts/fix-forensics`), says the shell
checks include the installer, and names the two lists that have to agree. `./scripts/ci-check` in
full prints `pass bash -n scripts/install-cli`, and `bash -n` on a copy with a planted `if then`
fails with a syntax error at that line.

Commits: 9f73b97, 3750b6f, 4abae25

## BUILD-57

**The docs module pins Go 1.26.5 and Hextra 0.12.3, so LFX lists its standard-library CVEs** - found
2026-11-16 from the LFX Security page: every open vulnerability pointed at `docs/go.mod`. Fixed
2026-11-16 (build 0.8.4): `docs/go.mod` declares `go 1.27.4` (current stable) and
`github.com/imfing/hextra v0.13.0`; `.github/workflows/docs.yml` installs Hugo 0.170.0 (extended,
SHA-256 `0930754ec22ad2dd1a252f8c31a5e57faccc9d15f1c3d381ddafcb96eeb8aef0`) instead of 0.164.0.
`hugo mod tidy` refreshed `docs/go.sum`; the site builds 206 pages on Hugo 0.170.0, the search
trigger renders, and the stale `docs/layouts/_partials/favicons.html` override was deleted so Hextra
0.13's dark-favicon script gets its `favicon-svg` id. Why: LFX scans the Go directive for
standard-library advisories; Hextra is the module's only dependency.

Commits: 54e1924

## BUILD-58

**The release flow commits straight to `main` because there is no integration branch** - found
2026-11-16 while wiring OSPS-AC-03.01: every commit landed on `main`, so the release branch was also
the development branch and a release PR had nothing to carry. Fixed 2026-11-16 (build 0.8.4):
`0.8.x` is the 0.8 integration branch; `.github/workflows/ci.yml` and `secret-scan.yml` run on `0.*`
pushes; `scripts/bot-token`, `scripts/bot-push` and `scripts/bot-pr` mint and use the `gpty-bot`
installation token without putting it in argv; and the release skill, `GOVERNANCE.md` and
`CONTRIBUTING.md` describe the release-train flow - day-to-day work on `0.8.x`, a bot-opened release
PR to `main`, a merge commit, a signed tag on `main`, and a fast-forward of `0.8.x` after the
release. The main ruleset that enforces it is the row **A direct push to `main` is still possible
because the only branch ruleset covers tags**.

Commits: 6ca4ee7

## BUILD-59

**The macOS bundle ships FFmpeg built for a newer macOS than the app declares** - fixed 2026-11-16
(build 0.8.4): the v0.8.3 macOS asset was measured by parsing its Mach-O load commands: arm64 FFmpeg
had minos 26.0.0 and x86_64 15.0.0, while the Godot app template itself is 11.0/10.13.
`scripts/media-deps` now builds FFmpeg with `-mmacosx-version-min` 11.0 (arm64) / 10.13 (x86_64) and
exports `MACOSX_DEPLOYMENT_TARGET`; `scripts/check-macos-minos` parses
`LC_BUILD_VERSION`/`LC_VERSION_MIN_MACOSX` and gates every slice in `scripts/bundle-media`; the
x86_64 preset minimum moves from 10.12 to 10.13; `macos_libs` lipos only canonical files and
recreates the alias symlinks instead of shipping three real copies per library (the v0.8.3 zip was
95.7 MB); a failed ad-hoc codesign now fails the job; the release runners are `macos-15` and
`macos-15-intel`. Tests: `check-macos-minos` exits 1 on the v0.8.3 `libavcodec` (26.0/15.0) and 0 on
the GDExtension (11.0/10.12); the next macOS release must report 10.13/11.0. **Correction
2026-11-16, measured on the published v0.8.4 archive:** the minos half is proven -
`scripts/check-macos-minos` reports 10.13/11.0 on every FFmpeg slice of `gpty-v0.8.4-macos.zip`, and
the extension at 10.12 is more permissive still - but the alias half did not reach the asset: the
zip carries three real copies of each library and grew from 95,698,840 to 96,084,344 bytes. Two
causes: `actions/upload-artifact` dereferences symlinks (visible on the `gpty-macos-ffmpeg` artifact
itself), and FFmpeg's unversioned `libavcodec.dylib` is a real file that `macos_libs` lipo'd as a
second canonical copy. The remaining work is **The macOS archive still carries three real copies of
every FFmpeg library**.

Commits: 33f1159, cbed056

## BUILD-60

**The 0.8.x integration branch runs no code gate and docs are validated only after merge** - fixed
2026-11-16 (build 0.8.4): the `integration protection` ruleset (id 27412444) blocks deletion and
non-fast-forward pushes and requires signed commits on `0.*`; `.github/workflows/ci.yml` and
`codeql.yml` now run on pull requests targeting `0.*`; the required `docs` job runs `docs-check`,
`check-capabilities` and the knowledge-bundle check; `.github/workflows/docs.yml` builds on pull
requests and `0.*` pushes with the Pages deploy guarded to `main`; the `commit-lint` job enforces
DCO and Conventional Commits on human commits. Tests: the workflow linter passes; `docs-check`,
`check-capabilities` and `build-wiki --check` pass; the next pull request to `0.8.x` shows the CI,
CodeQL and Docs runs.

Commits: 33f1159

## BUILD-61

**The platform and CI tail: Windows FFmpeg version, cache eviction, mcp-registry ref, concurrency/timeouts, artifact asserts, macOS dylib duplication and docs API rate limit** - fixed
2026-11-16 (build 0.8.4): the Windows build verifies the installed vcpkg FFmpeg version 9.0.2 before
packaging and records the actual port revision (the runner's vcpkg checkout cannot resolve a
manifest `builtin-baseline` commit, so the version is the enforced compatibility and licensing
contract); the `.stamp` skip path falls through to the vcpkg install when the vcpkg tree is missing;
`mcp-registry` refuses a dispatch outside `main`/`v*`, requires the exact `io.github.godot-pty/gpty`
server name and waits on the `release` environment; `ci`, `release`, `secret-scan` and `scorecard`
have concurrency groups; every job has a timeout; runners and toolchains are pinned (`ubuntu-24.04`,
`windows-2025`, `macos-15`, Rust 1.96.0, nightly 2026-11-01); the release staging step asserts the
expected GDExtension files; `scripts/check-macos-minos` and the dedupe are in
`scripts/bundle-media`; `docs/setup.sh` uses `GITHUB_TOKEN` when the Docs build provides it. Tests:
the workflow linter passes, the Python/bash syntax checks pass, and the API readbacks report the
pinned settings.

Commits: 33f1159, 68a34f1

## BUILD-62

**The tag ruleset forbade creating a tag, so no release could be tagged** - found and fixed
2026-11-16 while cutting v0.8.4: pushing `v0.8.4` was rejected with "Cannot create ref due to
creations being restricted". The `tag` ruleset (26369813) carried the `creation` rule with
`bypass_actors: []`, and `creation` restricts ref creation to bypass actors - with none, nobody can
create a tag, the admin included; `scripts/check-github-settings` asserted the wrong set in the
other direction (`TAG_RULES` *required* `creation`), so the gate passed while the policy it guards
made every release impossible. Fixed in the same session: the ruleset keeps
`deletion`/`non_fast_forward`/`update`/`required_signatures` - a tag must be signed and cannot be
moved or deleted - and drops `creation`, and `TAG_RULES` matches it, so the exact-set comparison
catches the drift in either direction. Verified: `./scripts/check-github-settings` prints OK over
all 30 checks and the `v0.8.4` tag pushes.

Commits: d8b8f9a, 8c58684

## BUILD-63

**The macOS archive still carries three real copies of every FFmpeg library** - found 2026-11-16
verifying the published v0.8.4 asset: `zipinfo` shows `libavcodec.dylib`, `libavcodec.63.dylib` and
`libavcodec.63.1.102.dylib` as three regular ~9.29 MB files, and the sizes differ (9,294,432 vs
9,294,384), so they are not even dereferenced copies of one file. `macos_libs` skips symlinked
source names, but FFmpeg ships the unversioned name as a real file and lipos it into a second
canonical, and `actions/upload-artifact` dereferences the `.63` alias on the way to `macos_zip`.
Fixed in code the same session, not yet proven: `scripts/bundle-media` gained `normalize_aliases`,
which derives `<name>.<major>.dylib` and `<name>.dylib` as symlinks from the canonical
`<name>.<major>.<minor>.<patch>.dylib`, replaces a real file sitting at an alias name, and runs both
at the end of `macos_libs` and in `macos_zip` after the transported tree is copied into the bundle;
the lipo loop now skips the unversioned name so it never becomes a second canonical. Verified
offline on a synthetic flattened tree - one real file, two symlinks, `libgpty_gdext.*` untouched -
and `bash -n` is clean. The proof is this release's macOS archive showing one real file and two
symlinks, now measured: **closed 2026-11-17 on the published `v0.8.5` archive** -
`zipinfo -l gpty-v0.8.5-macos.zip` shows `libavcodec.63.1.102.dylib` as the only real file with
`libavcodec.63.dylib` and `libavcodec.dylib` as `lrwxrwxrwx` (stored, 25 bytes), and all five
libraries follow the shape (5 real files, 10 links, where v0.8.4 had 15 real); the zip shrank
96,084,344 → 83,989,869 bytes, and `scripts/check-macos-minos` still reports 11.0 on every arm64
slice and 10.13 on 15 of 16 x86_64 (the extension itself is 10.12).

Commits: cbed056, 8c58684, 12020ad

## BUILD-64

**The test harness recursively deletes the working tree when a fixture path is empty** - fixed
2026-11-19: extracted `TestPaths.is_safe_user_path` and `TestPaths.remove_tree` in
`godot/tests/helpers/test_paths.gd`, which strictly validates that target paths are real absolute
paths inside `TestPaths.user_dir()` and refuses empty strings, whitespace, relative paths (`.`,
`..`), virtual schemes (`res://`, `user://`), filesystem roots (`/`, drive roots), and the
`TestPaths.user_dir()` root itself. Replaced all seven unsafe local `_remove_tree` copies
(`test_wiki_pane.gd`, `test_file_tree.gd`, `test_media_files.gd`, `test_pane_file_sinks.gd`,
`test_media_pane.gd`, `test_pane_open_request.gd`, `test_scroll_hints.gd`). Tests: 9 unit tests in
`godot/tests/unit/test_test_paths.gd` proving refusal on unsafe paths, safe non-existent path
handling, single-file deletion, and nested directory tree cleanup; all 184 tests across the 8
affected test files pass.

Commits: 80eebf6, f8d4419

## BUILD-65

**The Windows GUT gate failed because the fixture helper refused every path, not because of the runner image** - found
2026-11-20 by CI run `44648884305` (attempts 1 and 2) on `1d6f2e5`: `windows-smoke`'s GUT step fails
in `test_file_tree.gd` (`test_an_empty_folder_keeps_its_own_sentence` expects `This folder is empty`
and reads `""`, lines 81-82; then `[2] expected to equal [1]` and
`["a.txt"] expected to equal ["sub"]`), the note save/preview tests
(`the save must reach the file`), and `TestPaths.remove_tree`
(`remove_tree must succeed on fixture inside user_dir`,
`fixture directory must no longer exist after removal`); the suite then aborts with
`SCRIPT ERROR: Out of bounds get index '0' (on base: 'Array')`, which `gut-check` reports as an
untrustworthy run. Two variables moved since the last green CI (`44541260540`, `80eebf6`, image
20261103.629): the runner image is now 20261111.635, and `f8d4419` added
`godot/tests/helpers/test_paths.gd` with the `TestPaths.user_path`/`remove_tree` fixtures
`test_file_tree` and the note tests now use. The image was not the cause: `f8d4419` landed *after*
the last green Windows run, so the helper had never run on Windows, and the `:188` line in that log
is the GDScript backtrace of the expected `push_warning` from
`test_a_failed_write_leaves_the_previous_file_intact`, not a failure (the script tallied 7/13 with
the file-mode tests pending). Cause (`platform-parity`): `TestPaths.is_safe_user_path` compared
`_normalize_path(child)` with `_normalize_path(root)`; on Windows the root arrives from
`GPTY_TEST_USER_DIR` as `C:\...\user` (no `/` after the drive) and `path_join` appends `/`, and
`String.simplify_path()` keeps the drive separator exactly as written - the root normalised to
`C:/...` and every child to `C:\...`, so the prefix compare answered false for every fixture,
`remove_tree` deleted nothing, and each fixed-name fixture inherited every earlier test's files
(which is why `test_an_empty_folder_keeps_its_own_sentence` read a leftover `note.txt` and
`test_wiki_pane` read `alpha.md` where it wrote `note.md`). Fixed 2026-11-20:
`TestPaths.normalize_path` unifies the separator (`\` to `/` on Windows) and no longer trims a real
path's bytes before `simplify_path`, and `is_safe_path_under(path, root, windows)` is the one bounds
rule `is_safe_user_path` and `remove_tree` share; `TestPaths.fresh_dir` deletes a leftover fixture
before creating it, and twelve files' fixed-name fixtures use it (`test_file_tree`,
`test_wiki_pane`, `test_media_files`, `test_media_pane`, `test_pane_open_request`,
`test_pane_file_sinks`, `test_code_viewer_empty_state`, `test_vault_registry`, `test_link_weights`,
`test_gdext_ffi`, `test_layout_restore`, `test_title_bar_keyboard`); every test function that
indexes a confirmation dialog now asserts the count and returns before indexing (37 functions, 44
reads in `test_wiki_pane`, `test_workspace_cwd_trust`, `test_pane_file_sinks`, `test_palette`),
because three `dialogs[0]` reads after a failed count assert were the `SCRIPT ERROR`s
(`test_wiki_pane.gd:529/553/574`); and `gut-check` prints Godot's `at:`/backtrace lines with the
error it refuses to judge. Tests: `test_a_windows_drive_root_accepts_its_children` (the Windows
spelling pinned on Linux - it answered false before the change) and
`test_a_posix_root_compares_case_sensitively`. Measured: the same refusal reproduced on Linux by
handing the suite a root with a trailing space (`GPTY_TEST_USER_DIR="/tmp/gpty-dirty/user "`), which
the old `strip_edges()` compared away - 24 failing tests and three `SCRIPT ERROR`s before, 105/105
for that script after; the full Linux suite passes. `windows-smoke` green on this change (run
`44745805901`, job `136320671858`: 123 scripts / 1564 tests, 1545 passed and 19 pending on Windows
2025 - the documented platform gaps, none failed).

Commits: 0feae31, 931cc6b

## BUILD-66

**A test that indexes a list a failed precondition never filled still aborts the gate** - fixed
2026-11-20, both halves measured on this tree. (1) *The gate judges what it can*:
`scripts/gut-check` treated every `SCRIPT ERROR` as an abort, so one `Out of bounds get index '0'`
ended Godot and the verdict was "not trustworthy" with the rest of the suite unrun. It now aborts
only when a script/parse error appears **before the first `* <test>` line** - the collector/autoload
failure, still 2.3 s from launch to a named FAIL on a full-suite parse error, with the `at:` line -
and once a test has started the error is GUT's to attribute: the run finishes, and the verdict
splits into "not trustworthy" (a killed run, no Run Summary, a collection failure, a count that does
not add up) and "the suite ran and reported failures", which prints GUT's own failing-test block
(the region between `= Run Summary` and `Totals`, capped at 80 lines) and the first five `at:`
locations. A 64 MiB log cap bounds a repeating error now that the early kill no longer does.
Measured with `_dialogs_of` mutated to `[]`: before the guards, 105 tests ran and 31 failed with 4
located `SCRIPT ERROR`s, where the old gate killed at the first; after the guards, the same 31 fail
with their own assertion text and zero `SCRIPT ERROR`s. (2) *The shape is gone and gated*: all 44
integer indexes on a call's result across 11 `godot/tests/{unit,integration}` files hoist the call's
list, assert its size and `return` when it is short - including the eight dialog reads that only
looked guarded, where `assert_not_null(dialogs[0])` ran after the index that could abort - and
`scripts/check-test-guards` fails any line that indexes a call's result directly (127 test files,
`# guard-ok:` exemption, `ci-check` step 3.3b). Docs: `testing.md` carries the guard rule and the
split verdict, `quick-reference.md` the card, and `defect-classes.md` lists the new control under
`gate-lies`. Full gate: `./scripts/gut-check` 123 scripts / 1566 tests green,
`./scripts/ci-check --fast` green.

Commits: 0feae31, df089ac

## BUILD-67

**`docs-check` fails on ignored scratch markdown, so any commit waits for a blog draft** - found
2026-11-20 while closing the GUT gate row: the user's `TEMP/` scratch area (ignored by
`.gitignore`'s `TEMP*`, home to `gpty-blog-story` drafts and `fix-forensics` baselines) appeared
mid-session, and `scripts/docs-check`'s `markdown_files()` walks the worktree, so five drafts with
repo-relative links turned every gate run into `21 problem(s)` - and the pre-commit hook runs that
gate, so no commit could land without editing or moving someone else's files. The ignore rule and
the gate disagreed about what ships. Fixed 2026-11-20: `TEMP/` joins `docs-check`'s `SKIP_PREFIXES`
(the literal-prefix list that already skips `target/` and `godot/addons/`, and the same rule
`.gitignore`'s `TEMP*` states). Verified with the five drafts in place: `./scripts/docs-check`
green, and the fast gate green. Cause: missed-call-site.

Commits: df089ac

## BUILD-68

**An idle window costs 650-760 MB and the renderer is most of it, not the terminal** - measured
2026-11-11 on the shipped v0.8.1 Linux build (Godot 4.7.2, RTX 5070 Ti, Vulkan 1.4.357; `VmRSS` from
`/proc`, private sandbox): 647 MB with one pane idle (anon 291, file 250, shmem 106) and 655 MB
after every pane is killed, so the terminal is not where the memory is (the two runs differ by less
than the run-to-run spread); 30 000 lines pushed through a pane, past the 10 000-row `history_lines`
cap, add about 39 MB and then plateau, linearly with the cap. A bare Godot 4.7.2 Forward+ window
holding an empty `Control` is 540 MB; the same window on Compatibility (OpenGL3) is 264 MB (the
three OpenGL3 figures in this row are the ones that did not reproduce: re-measured 2026-11-13 on the
same machine - nvidia 620.70.06 and the Vulkan 1.4.363 loader had both been installed before this
capture - a v0.8.1 build measured 366 MB and a v0.8.2 build 363 MB on `--rendering-driver opengl3`,
so the 290 MB recorded here is a capture artefact rather than a stack or a code difference, and the
README now carries the reproducible row); `gpty-gui --rendering-driver opengl3` on this build is 290
MB warm and 356 MB on a cold cache, against 1076 MB on a cold Forward+ launch - about 430 MB of
first-run pipeline compilation that the driver keeps resident in that process, since runs 2 and 3
are 647 MB, so the 1 GB first launch is not a leak and should be documented rather than reported. A
post-reboot 2026-11-21 check on the Vulkan/Forward+ debug editor build (1720x1382, two panes with a
streamer and btop, grain Subtle) measured 1.09 GiB VmRSS (anon 529, file 409, shmem 175) and did not
grow between an idle single pane and the active pair (1.390 -> 1.392 GB in a clean sandbox), so the
user-visible 1.03 GB is the cold-launch/debug-build figure above, not pane growth; the shipped-build
warm figure remains the comparison. The warm gap is Vulkan host allocations (anon 291 vs 122) plus
78 MB more shmem; the rest is driver code pages shared with the desktop. `godot/project.godot` named
no `renderer/rendering_method`, so Forward+ was the implicit default on every platform and Windows
pays the same driver tax. This is a decision, not a one-line flip: Compatibility is 2.2x lighter and
the app draws a 2D canvas, but the 3D vault graph later in this release needs Forward+. Fix: run
both renderers on the same build through `scripts/ui-capture` (both themes, the effect shaders,
`draw_bench` at 90x30 and 200x60) and with an 8-pane layout, choose per platform, set it in
`project.godot` plus every export preset, and record the chosen numbers in the v0.9.0 performance
budget. If Compatibility wins, narrow **The vault graph is a physical 3D map you can push around**
to a 2D spring layout in a `SubViewport` instead of dropping it. Closed 2026-11-22: the bake-off ran
the same build on both renderers through the capture harness and the memory harness. Measured on the
shipped v0.8.5 Linux archive (same machine, `VmRSS`, MiB, warm = a launch in the sandbox): Forward+
667 MB with one pane, 669 with eight, 667 with zero, 1083 on a first launch, +52 MB for 30 000
lines; Compatibility 310 with one pane, 305 with eight, 363 on a first launch; Mobile 592 with one
pane (rejected: only 11% below Forward+). The captures (both themes, `crt`/`grain`, window opacity,
the orbital graph, an 8-pane layout) were taken on both renderers; Compatibility renders the orbital
map, the opacity veil's alpha and the effects, and only the graph's subtle bloom differs.
`draw_bench` (warm, median of three) puts a full repaint at 1.60/3.39 ms on Forward+ and 1.48/3.72
ms on Compatibility at 90x30/200x60, so there is no material repaint penalty; `effect_bench` at 4K
on both renderers measured a 237-249 us frame floor with a 0-13 us delta, so it still does not
isolate the shader and the v0.9 effect row keeps that work. Decision: Forward+ stays the default on
every platform, because the orbital graph's bloom and the v0.8.6 visual identity need it;
Compatibility is the documented opt-in (`--rendering-driver opengl3`) and 2.2x lighter warm / 3x
lighter on a first launch. `godot/project.godot` now pins `renderer/rendering_method="forward_plus"`
explicitly; no export preset carries a rendering-method key, and a future per-platform flip is one
verified project-setting override (`rendering/renderer/rendering_method.<os>`, verified on 4.7.2),
with the Windows ANGLE/WARP prerequisite owned by the Windows fallback row below. The graph's `auto`
rule changes with the decision: it now picks the orbital map on any hardware adapter (Compatibility
included) and the planar canvas only on a software rasterizer, superseding the v0.8.5 "Compatibility
resolves to planar" rule; `test_graph_mode_auto_follows_the_adapter_not_the_renderer` pins the
adapter cases. Harness: `scripts/ui-capture` and `scripts/ui-capture-check` gained `--renderer`;
`ui_capture.gd` gained `eight-panes` (4x2 via `grid_cols`/`grid_rows`), `wiki-graph-orbital` and
`window-opacity`; `scripts/measure-cost` warms the OpenGL3 arm with a discarded launch and records
the eight-pane row (the old 366 MB was a cold GL reading). README's Trade-offs table and the v0.9.0
Performance budget in `testing.md` carry the fresh figures; the budget also records the pending
frame/CPU/power/startup/input rows. Tests: the adapter test, the full GUT suite (130 scripts / 1657
tests), the full default-renderer `ui-capture-check` (59 states) and its Compatibility matrix subset
(10 states), and `measure-cost --check` (every row OK). The merged-main re-gate passed CI
45062060839 (every job, `windows-smoke` included), CodeQL, Docs and Secret scan on f15c79e.

Commits: da2fc47, 5b5d9ac, 062118f, d3a7b05, 6d29aa3

## BUILD-69

**The Windows build has no fallback above native OpenGL 3** - closed 2026-11-22. The premise was the
export-preset flags, not the build: Godot 4.7.2's official Windows template statically links ANGLE
(`EGL_STATIC`; the template carries `switching to ANGLE`, `EGL_PLATFORM_ANGLE_*` and the D3D11 WARP
device type) and compiles the D3D12 driver against the system `d3d12.dll` (the template has no
`D3D12Core.dll` reference; its loader falls back to `D3D12CreateDevice`), so
`application/export_angle=0`/`export_d3d12=0` are the enum's **Auto**, not Off: the exporter copies
optional `libEGL.<arch>.dll`/`D3D12Core.<arch>.dll` files from the template directory, the official
`.tpz` contains none, and setting them to 1 would copy nothing. The runtime chain was already Vulkan
-> D3D12 (WARP) -> native OpenGL 3 -> ANGLE by default; `godot/project.godot` now pins
`rendering_device/driver.windows="vulkan"`, `rendering_device/fallback_to_d3d12`,
`fallback_to_opengl3`, `gl_compatibility/driver.windows="opengl3"`, `fallback_to_angle` and
`fallback_to_native`, so the order is a project decision.
`scripts/smoke_pane_api.py --renderer-smoke d3d12 opengl3_angle` boots the real app without
`--headless` (120 s per launch), parses the startup `[renderer]` line, requires the named driver,
and requires the software-rasterizer warning to name a software adapter; `windows-smoke` runs it
after `Import project`. Measured locally on Linux:
`[renderer] vulkan (forward_plus) on NVIDIA GeForce RTX 5070 Ti` and
`[renderer] opengl3 (gl_compatibility) on NVIDIA GeForce RTX 5070 Ti`; the Windows run
(`windows-smoke` run 45077452383, green) reports
`d3d12 (forward_plus) on Microsoft Basic Render Driver` (WARP) for the default and the forced
`d3d12` launch, and
`opengl3_angle (gl_compatibility) on Google Inc. (Microsoft) ANGLE (Microsoft, Microsoft Basic Render Driver ...)`
for the forced ANGLE launch, with the software-rasterizer warning naming the same adapter. The
archive's file list and size are unchanged: no runtime DLLs are added. One deferral with its
evidence: the row's Intel-driver-with-no-Vulkan case is not reproducible on the attached hardware
(RTX 5070 Ti) or the CPU-only `windows-2025` runner, whose WARP adapter is the software case the row
asks to name; the forced `opengl3_angle` launch covers the GL path, and a physical Intel machine
remains unmeasured rather than claimed. The 2026-11-22 bake-off still decides the default
(Forward+), so the Windows rendering-method override stays unset; Compatibility remains the
documented opt-in (`--rendering-driver opengl3`).

Commits: 5d9c4ec, d3a7b05, 13c36ee

## BUILD-70

**A capture can break on a class reference and only a manual harness run notices** - closed
2026-11-25: `scripts/ui-capture --list` is the gate, run by `scripts/ci-check` after the Godot
import and by the Linux `gut-tests` job in `.github/workflows/ci.yml`. It is the real load, not a
static approximation: `godot -s` compiles the harness and every dependency before the autoloads
exist, so naming a project class fails exactly as it would fail a capture, and `--list` needs no
display. The list mode now judges the engine log for `SCRIPT ERROR`/`Failed to load script` and
requires at least one state; without that check Godot still printed all 85 state names and exited 0
while the typed probe's dependency failed to compile. Verified by adding `var _probe: UiMotion` to
the harness: `scripts/ui-capture --list` exited 1 and printed the compile errors; removing it
restored the 85 states and exit 0. The harness keeps its untyped/`has_method` reads (the v0.8.4
workaround); no fixture is committed, because the gate compiles the real graph.

Commits: a0e4bdd, 5b4a01d

## BUILD-71

**A capture cannot tell a pinned frame from a lucky one** - closed 2026-11-25:
`godot/tests/bench/ui_capture.gd` walks the staged tree before `frame_post_draw` and refuses a
capture while a visible `Control` carries a `UiMotion.ARRIVAL_META` record whose tween
`is_running()`; hidden nodes are skipped (they cannot change the image), and the constant is read
through a runtime `load("res://scenes/ui/ui_motion.gd")` so the harness still compiles before the
autoloads exist. `--unpinned-arrival` starts the shipped `UiMotion.arrive` on the status bar for 2 s
(a 120 ms ramp could finish in the frame before the check) after forcing `cfg_motion` to Full;
`scripts/ui-capture-check` runs that capture after its perturb verdict and requires a non-zero exit
whose message names the live arrival. `_capture` now returns whether the PNG was written and `_run`
exits 2 on false: a `quit(2)` inside `_capture` was overwritten by `_run`'s own `quit(0)`, so a
refused or failed capture reported success to the shell. Full run 2026-11-25:
`ui-capture-check: PASS (85 states)`, every state pixel-identical, only `settings` perturbed,
`PASS the live arrival was refused`.

Commits: a0e4bdd, 5b4a01d

## BUILD-72

**A performance budget is stated and gated** - the diagnostic numbers have no consequence without a
threshold. Fix: record a named build's idle frame time, full-repaint frame time at 90×30 and 200×60,
resident memory at 1, 8 and 32 panes *and the zero-pane idle figure* (the engine plus renderer
baseline - measured 2026-11-22 at 667 MB warm / 1083 MB cold on the v0.8.5 Forward+ build and 310 /
363 MB on Compatibility, so a per-pane number without it reads as if panes were the cost; the
renderer/memory/repaint rows now sit in the Performance budget table, and the
frame/CPU/power/startup/input rows plus the 10% gate are this row's remaining work), startup to
first frame, and the input-latency sample from the row above as a table in
`docs/content/docs/agents/testing.md`; the bench harness fails when a run exceeds the budget by more
than 10%. The budget is what the UI/UX claim is measured against, so a regression is a release
blocker.

## BUILD-73

**The v0.8.6 Forward+ baseline grew about 130 MB with no pane growth** - measured 2026-11-23 with
`scripts/measure-cost --record` on the v0.8.6 build: Forward+ is 798 MB with one, eight and zero
panes and 1226 MB on a first launch, against 667 / 669 / 667 and 1083 on the v0.8.5 bake-off - +131
MB warm and +143 MB cold - while OpenGL3 moved only 310 -> 321 MB (inside tolerance) and the
scrollback delta stayed +52 MB. The growth is renderer-specific and pane-independent, so it is a
startup resource, not the terminal: candidates are the 3840x2160 boot splash (33 MB decoded before
mipmaps and any GPU copy), the full-screen opacity veil (`BackBufferCopy` at the window size plus
the `WindowBg` ground), and the larger PCK (`godot/docs.json` and the v0.8.6 assets); the docs
bundle is lazy on the About tab, the effects are Off by default, and the 3D graph is not
instantiated in the default workspace. Fix: measure the v0.8.5 archive on the same machine with
`scripts/measure-cost --release-dir` to separate environment from tree, then profile the startup
allocations (the `[renderer]` line already names the driver, method and adapter) and release or
budget what the visual identity holds resident; re-record the ledger, the README table and the chart
when it moves.

## BUILD-74

**The GDScript performance sweep is a script and a page, not a memory** - shipped 2026-11-15:
`scripts/gdscript-audit` is a report-only cost-atom scanner over `godot/scenes` (function and loop
context, `--hot`, `--json`, not in `ci-check`), `godot/tests/bench/gdscript_probe.gd` measures the
idioms on the installed build (string indexing vs slicing, Dictionary defaults, `range`,
`get_string_size`, palette reads, Image reuse, audio interleave, NodePath lookup; median of 5,
headless), and `docs/content/docs/agents/gdscript-performance.md` owns the method and the
move-to-Rust rule, linked from the AGENTS.md guides table. The audit produced the fourteen open rows
here; the script is a floor, not a source of truth - it names cost atoms, and a reviewer still has
to read the hot function. Verified: `./scripts/gdscript-audit --top 20` names every queued row's
file, the probe prints all case pairs, and `./scripts/docs-check` passes. Evidence:
`TEMP/gdscript-opportunities.md`.

Commits: b11eb71

## BUILD-75

**OpenSSF Best Practices reaches passing** - verified 2026-11-02: the project 16201 badge's
`aria-label` is `openssf best practices: passing` (it read `in progress` at the v0.7.2 capture). The
README badge and the Project Health bullet already point at the project, so the badge updates
without a repository change.

Commits: 39ef2cf, 6cecfd6

## BUILD-76

**A nightly build ships the day's `main` as one rolling prerelease** - every downloadable artifact
comes from a tag, so a user who wants today's fix builds from source or waits for a release, and a
bug report cannot name the build it came from. Measured cost (run `43281605330`, v0.8.2): the
release pipeline is 37.1 job-minutes across six jobs with a 16.1 min wall, critical path
`build-macos` x86_64 at 13.7 min, and `release.yml` then carried no cache step at all - no cargo, no
`dist/ffmpeg/<platform>` prefix, no `C:\vcpkg` - while `ci.yml`'s cached jobs do comparable work in
3-6 min (the shared build now restores those caches; see **A tag release still builds every platform
cold** below). Owner's decisions (2026-11-13): **nightly in its standard sense** - one build a day
carrying whatever landed on `main` that day, not per commit and not hourly; Neovim's model
(`schedule` + `workflow_dispatch`, one rolling `nightly` prerelease) over Ghostty's per-green-commit
`tip`; and the new build must succeed before the old is replaced, so the download URL is never
absent and exactly one nightly release exists. Fix. (1) **Done 2026-11-17, pulled forward with the
cold-build row below:** `release-build.yml` holds `build-linux`, both `build-macos` arches,
`bundle-macos`, `build-windows` and `export` behind `workflow_call` plus `workflow_dispatch` (a
`version` input), and `release.yml` calls it, so the nightly path needs only a caller. This row
still goes ahead of the signature-asset and SBOM rows because they edit that same upload list. (2)
`nightly.yml` on `schedule: cron '17 5 * * *'` (off the hour; GitHub's cron queue is congested at
:00) plus `workflow_dispatch`, `concurrency: {group: nightly, cancel-in-progress: false}` (a cancel
mid-publish is the corruption Ghostty's own comment guards against), and a skip when `main`'s head
equals the release's current `--target`, so a quiet day costs one job. (3) Publish one `nightly`
**prerelease** with stable, version-free asset names (`gpty-linux-x86_64.tar.gz`), so
`releases/download/nightly/...` is a permanent URL: upload the three archives with
`gh release upload --clobber`, then `SHA256SUMS` computed over the new set, then move the tag with
`gh release edit nightly --target "$GITHUB_SHA"` and write the commit and build date into the body.
Never `gh release delete`: its recreate window is the 404 Neovim lives with, whereas `--clobber`
replaces each asset in about a second - a per-file gap on one night's swap instead of a missing
release. (4) Stamp a build identity - `option_env!("GPTY_BUILD_VERSION")` falling back to
`env!("CARGO_PKG_VERSION")` in `get_app_version` (`crates/gpty-gdext/src/bridge_api.rs:45`) and in
`gpty version` (`crates/gpty-cli/src/main.rs:478`), fed `<cargo-version>-nightly.<YYYYMMDD>+g<sha>`
so the GUI and CLI can never disagree (`daemon::warn_on_version_mismatch`) and a bug report names
its build; `godot/project.godot`'s `config/version` stays numeric because the export becomes the
macOS `CFBundleShortVersionString`. (5) **Partly done, with one correction to the plan:** a tag run
can restore only its own ref's and the default branch's caches (GitHub's cache scope), so
night-specific keys would have been a dead end - the nightly is the *writer* for the release keys
the tag restores (`cargo-release-<os>-<arch>-<lock>`, `<os>-ffmpeg-<hash>` - on Linux
`Linux-ubuntu22-ffmpeg-<hash>`, since the prefix must come from the release's own 22.04 image - and
`vcpkg-ffmpeg-<os>-9.0.2`). `release-build.yml` already gates every save on
`github.ref == 'refs/heads/main'`, so a scheduled or dispatched run on `main` fills them and a tag
run only reads; what is left here is `retention-days: 1` for the between-job artifacts (the shared
definition carries 3 for the tag path) and a budget check once the four release-target caches exist.
(6) `permissions: contents: read` at the top of `nightly.yml` with `attestations: write` and
`id-token: write` only on the publishing job, every action pinned to a commit SHA, and the
bundle-medium staging the tag path already uses, so `scripts/lint-workflows` passes. Accepted costs:
nightly pulls mix into the release badge's download count, the project's only install signal (the
Future telemetry row is the fix, not a reason to skip this), and the archives are unsigned like the
stable ones, so macOS 15+ quarantines a browser download - the docs point at `curl`/`install.sh`.
Acceptance: the nightly URL downloads and `gpty version` prints the stamped build matching `main`'s
head at that cron; `gh release list` shows exactly one `nightly` and it is a prerelease;
`/releases/latest` still resolves to the last stable, so `update_checker.gd` prompts no nightly
user; a deliberately failed platform build leaves the previous nightly downloadable (proved by a
`workflow_dispatch` run); the platform jobs exist once in the repository and both entry points
reference them; README gains a Nightly line beside the release badge; `./scripts/lint-workflows` and
`./scripts/ci-check` pass.

Commits: 3094302

## BUILD-77

**A tag release still builds every platform cold, and a cold build is where the release wall time goes** - **the
fix landed 2026-11-17; what remains is the first tag run's wall time, recorded here.** Baseline
measured on the last pre-split release (run `44003327988`, v0.8.5): 38 min wall, `build-windows`
34:51 with 27:45 in `Build media dependencies` after `Cache vcpkg FFmpeg` logged `Cache not found`
at 02:30 - main's own vcpkg entry was created at 02:41 by the post-merge CI run, so that was a cold
default branch rather than a scope rule - and `build-macos` x86_64 11:00, `build-linux` 4:54,
`export` 1:46. What landed: the five platform jobs moved into `.github/workflows/release-build.yml`
(`workflow_call` from `release.yml`, `workflow_dispatch` on `main`, a `version` input), which also
closes item (1) of the nightly row; every build job restores the FFmpeg prefix (Windows under
`ci.yml`'s exact key; Linux under an image-scoped `Linux-ubuntu22-ffmpeg-*` key, because `ci.yml`
builds the prefix on 24.04 and a 24.04-built `libav*.so` needs GLIBC_2.38, which a 22.04 link cannot
take - and that prefix ships in the archive), Windows restores the vcpkg tree only when that prefix
missed, and each job restores a `cargo-release-<os>-<arch>-<lock>` target that `ci.yml` never writes
- a release-profile target restored from a debug cache is dead weight, because Cargo keeps
build-script and proc-macro artifacts under the profile directory. Every save is gated on
`github.ref == 'refs/heads/main'`: a tag-scoped entry is unreadable by the next tag (GitHub's
documented cache scope), so a tag run only restores, and `media-deps`'s `.stamp` plus Cargo's
fingerprints still decide what is rebuilt, never what is correct. Expected on the first tag after it
lands: Windows' 27:45 media-deps step becomes a ~10 MB restore and the wall falls to `build-macos`
plus export, while Linux's 1:07 and macOS's ~11 min stay cold until a run on `main` writes their
prefixes (Linux's key is image-scoped and macOS has no `ci.yml` job, so neither has a writer yet) -
`gh workflow run release-build.yml --ref main -f version=vX.Y.Z`, documented in RELEASING.md §9,
does that and is also the build-definition proof before a tag. Warm expectation for `build-macos`
x86_64: 4-6 min. Left uncached on purpose: `export`'s Godot editor and template downloads (13 s + 23
s of its 1:46), because they would need their own writer on `main` and buy well under a minute once
the wall is ~8 - revisit with the nightly path.

Shipped in `752b78a` and recorded from the first tag after it, v0.8.6 release run
`45276452554`: the build half ran 2026-11-23T22:06:52Z -> 22:35:50Z, **28m58s** wall
against 38m before the split. `build-linux` 58s, `build-macos` arm64 12m32s and x86_64
13m19s, `build-windows` 25m47s, `export` 1m29s. Windows still spent 20m39s in
`Build media dependencies` because the restored prefix supplies DLLs but not vcpkg's
headers; that residual is BUILD-99. The `publish-crates` re-run the next day is not
part of the wall.

Commits: 43283c7, 18e42af, c7bbac7

## BUILD-78

**A patch release on an archived `X.Y.x` branch cannot pass the release gate** - found 2026-11-17
when creating the `0.1.x`-`0.7.x` archive branches: `release-gate` requires the tagged commit to be
an ancestor of `main` (`git merge-base --is-ancestor HEAD FETCH_HEAD`) and the tagged tree's crate
version to equal the tag, so a `v0.7.3` cut on `0.7.x` is refused while `main` carries the active
line's version. The branches are therefore backport and reproduction bases, not release bases. Fixed
2026-11-21: `release.yml` derives `release/vX.Y` from the tag and accepts a tag reachable from
`main` or from that branch. `release/v0.1`-`release/v0.7` now exist at their last tags with the
trigger backfill; the ancestry step passed for v0.8.5 on `main` and a local `v0.7.99-test` tag on
`release/v0.7`, and an unrelated-branch tag was refused in a throwaway repository. A v0.7.3 tagged
on `release/v0.7` is the supported maintenance path; the archived tree runs its own release
workflow, which is reviewed before the tag.

Commits: 697d75f, ed7f1a9

## BUILD-79

**A PR that edits a workflow file cannot use the bot as its last pusher** - found 2026-11-21 while
normalizing the branches: `main` requires an approval after the most recent push, and the only
reviewer is the maintainer, so the branch must be pushed by `gpty-bot` before approval. The app's
grant is contents, pull-requests and metadata only, and GitHub refuses an App push that creates or
updates a workflow file (measured 2026-11-17, `.omp/skills/commit/SKILL.md`), so a workflow-changing
branch is pushed with the maintainer's credential and the approval is self-approval. Measured again
2026-11-25 on the v0.8.7 fix branch: the same commit was pushed three times, each pre-push run took
~375 s, and both SSH pushes died with `SIGPIPE` (exit 141) right after the gate; pushing the
workflow-bearing commit over HTTPS with the maintainer's `gh` token (0600 temp file,
`GIT_ASKPASS=scripts/git-askpass-token`) and then pushing the final docs commit with
`scripts/bot-push` worked, and PR #51 merged with the bot as the last pusher. Measured again
2026-11-26 on PR #58: an empty commit pushed by the bot is not a reviewable push, so the approval
submitted after it still resolved to the last pusher's own and the merge box stayed "At least 1
approving review is required"; the bot-pushed commit after the split must carry a non-workflow diff.
Fix: create
`scripts/pr` with `push` and `open`, delete `scripts/bot-push`/`scripts/bot-pr`, and split the push
whenever `git diff --name-only origin/main...HEAD -- .github/workflows` is non-empty: push the
newest workflow-touching commit `W` with the maintainer's HTTPS credential, refuse when `W == HEAD`
(a non-workflow commit must follow so the bot can be last), then push `HEAD` as the bot; no new App
grant. Acceptance: a workflow-editing PR is opened, approved by someone other than its last pusher,
and merged with no ruleset change, and the next one is one `pr push` call. Tests: a temp-repo
fixture for the split and the `W == HEAD` refusal; `--dry-run` prints the two shas and makes no
network call.

Shipped in `scripts/pr push`: it computes the newest commit in the base..HEAD range
that touches `.github/workflows`, pushes that commit with the maintainer's `gh` token
through `GIT_ASKPASS`, then pushes HEAD as the bot, and refuses when the newest commit
is the workflow one (a non-workflow commit must follow). PR #62 was pushed that way:
maintainer `3af51f8`, bot `676ffd2`, and the approval after the bot's push was
accepted. The temp-repo `selftest` covers the split and the refusal without a network;
`push --dry-run` prints the two shas.

Commits: 1a1b2dd, 18e42af, 660399d, c03364e, c7bbac7

## BUILD-80

**Shipping a session is four manual steps with one trap** - the 2026-11-24 session committed two
commits directly on `main` (the roadmap skill's step 7 did not name a branch), then created
`feat/v087-backdrop-elevation`, moved `main` back to `origin/main`, and ran `scripts/bot-push`,
`scripts/bot-pr` and `gh pr merge --auto --merge` by hand; the skill now carries the branch step,
but the sequence is still four commands whose order matters and whose failure modes (push refused on
`main`, branch behind, PR opened by the wrong credential) are documented only in prose. The
2026-11-25 merge sequence was five hand-built steps (review, `gh pr merge --auto --merge`,
`scripts/pr-wait`, `scripts/branch-prune`, then reading Docs/Scorecard/Secret scan on the merge
commit), and the four scripts are one flow. Fix: one `scripts/pr` (bash) replacing `bot-push`,
`bot-pr`, `pr-wait` and `branch-prune` - `pr push` (above),
`pr open [--key K] [--base B] [--title T] [--body-file F]`, `pr wait N`, `pr land N [--approve]`
(refuse unless `app/gpty-bot` authored the PR; `--approve` posts the maintainer approval, otherwise
require `reviewDecision == APPROVED`; enqueue `--auto --merge`, wait, prune, print the merge SHA and
the post-merge Docs/Scorecard/Secret scan conclusions), and `pr prune`; `--help` lists them and an
unknown subcommand exits 2. Delete the four scripts, update every live reference (`AGENTS.md`,
`CONTRIBUTING.md`, `RELEASING.md`, `docs/content/docs/agents/{repo-map,testing}.md`, the four
skills, and `scripts/ci-check`'s two tooling lists) and leave closed roadmap history alone.
`githooks/pre-commit` refuses `main`/`master` before `ci-check --fast`. Acceptance: a session ships
a PR with `pr push`/`pr open`/`pr land` and no hand-built `gh` sequence; the four scripts are gone;
the pre-commit guard refuses on `main` and allows a feature branch; `pr land --dry-run` refuses a
non-bot author and an unapproved PR without network.

Shipped as one `scripts/pr` with `push`, `open`, `wait`, `land`, `prune` and
`selftest`; `land` refuses a non-bot author, posts the maintainer approval with
`--approve`, enqueues with `gh pr merge --auto --merge`, waits through the merge queue,
prunes and prints the merge SHA plus the post-merge Docs/Scorecard/Secret-scan
conclusions. `bot-push`, `bot-pr`, `pr-wait` and `branch-prune` are deleted and every
live reference points at the new command; `githooks/pre-commit` refuses `main`, and
`pr selftest` runs in `scripts/tooling-smoke`.

Commits: f1bbc7e, 3153852, 18e42af, c03364e, c7bbac7

## BUILD-81

**Crates.io publishing uses a manual token, not OIDC** - the v0.7.2 record says the crates.io
publish is manual; there is no trusted-publishing configuration or `crates-io-auth-action` in the
release flow. Fix: configure [crates.io Trusted
Publishing](https://crates.io/docs/trusted-publishing) for each crate's GitHub workflow, use
`rust-lang/crates-io-auth-action` + `cargo publish`, remove the long-lived `CARGO_REGISTRY_TOKEN`,
and make the MCP registry workflow depend on the published crates instead of a manual step.
Acceptance: a dry run or the next release publishes via OIDC with no registry token secret, and the
MCP registry job succeeds.

Closed 2026-11-26. `publish-crates` in `.github/workflows/release.yml` authenticates with
`rust-lang/crates-io-auth-action@v1.0.6` under `id-token: write` and the `release` environment; the
token is that action's step output and `gh secret list` is empty, so no long-lived registry secret
exists. The v0.8.6 tag contains the job, its release run finished `publish-crates` and
`mcp-registry / publish` successfully, and crates.io serves `gpty` and `gpty-core` 0.8.6 (published
2026-11-24). The registry workflow is chained from `release.yml` with `workflow_call` and polls
crates.io instead of a manual step.

Commits: 39ef2cf, 6cecfd6, 18e42af, 97d3d90

## BUILD-82

**Releases carry attestations but no signature asset, so Scorecard's Signed-Releases reads 0** - carried
from v0.7.2 (measured on `a84311a`; still 0 in the 2026-11-04 run, overall 7.8 - the `8.0` written
here on 2026-11-04 does not reproduce against that run's per-check table and was corrected on
2026-11-10). The three archives and `SHA256SUMS` are attested through
`actions/attest-build-provenance@v4.2.2`, but the attestation lives in GitHub's attestation API, not
in the release's asset list, and Scorecard reads assets (`.intoto.jsonl`, `.sig`, `.asc`,
`.sigstore`, ...). Fix: the attest step exposes a `bundle-path` output; give it an `id`, stage the
bundle as `dist/gpty-${VERSION}.intoto.jsonl`, and add it to the `softprops/action-gh-release`
`files:` list (the bundle covers the archives and `SHA256SUMS`; keep it out of the checksum it
attests), or backfill existing releases with `gh attestation download <asset> -R godot-pty/gpty` and
rename/upload the `.intoto.jsonl`. Acceptance: the next release's asset list contains the bundle,
`gh attestation verify` still passes, and Scorecard's Signed-Releases moves off 0. Worth: scorecard
v5.6.0 weights each check by risk (Critical 10, High 7.5, Medium 5, Low 2.5) and rounds the weighted
mean to one decimal, so the table that produces 7.8 is Code-Review 0, Signed-Releases 0,
Contributors 0 and CII-Best-Practices 5, Branch-Protection 8, Vulnerabilities 9, the rest 10, with
CI-Tests and Packaging inconclusive - 765/97.5 = 7.85. Signed-Releases scores `floor(sum/5)` over
the five most recent releases with provenance 10 and a signature 8 per release, so one release
carrying the bundle is 2 (+0.15 overall, back to 8.0) and all five backfilled is 10 (+0.77, overall
8.6); this is the largest lever left.

The first release built after the fix carries it: v0.8.7 (2026-11-29) publishes six assets, the three
archives, `SHA256SUMS`, the SBOM and `gpty-v0.8.7.intoto.jsonl`. `sha256sum -c` verifies the assets,
the provenance statement's subject digest equals the archive's SHA-256
(`sha256sum gpty-v0.8.7-linux-x86_64.tar.gz` = `7826f48f...e2da`), and the SBOM attestation verifies
with `--predicate-type https://spdx.dev/Document`.

The set repeats on v0.8.8 (2026-12-03): the same six assets on the release page, `sha256sum -c`
clean, the provenance statement's subject digest equal to the downloaded SHA-256 of every one of
the five checksummed assets (linux archive `9f99fee8...a51e`) with each certificate bound to
`refs/tags/v0.8.8` at `45027dc`, and the SBOM predicate verifying on the archive. The macOS asset
carries one real dylib per FFmpeg library with the `<major>` and unversioned aliases as symlinks,
every slice at or under the 10.13/11.0 floor, and the four crates publish through trusted
publishing with the registry serving the 0.8.8 descriptor.

Commits: 3094302

## BUILD-83

**The fuzz workspace's committed lockfile went stale and fed a vulnerable dependency to the dependency graph** - fixed
2026-11-10. Scorecard's Vulnerabilities check read 9/10 on `RUSTSEC-2026-0459` (SQLite
CVE-2026-119375, `libsqlite3-sys` 0.6.0-0.38.x) while `cargo audit` on the root lock was green:
`fuzz/Cargo.lock` still pinned `rusqlite` 0.31.0 and `libsqlite3-sys` 0.28.0, and
`cargo metadata --locked --manifest-path fuzz/Cargo.toml` refused the file as out of sync with
`gpty-core`'s `rusqlite = "0.41"`. GitHub's dependency graph reads that lockfile, so a graph no
build ever used was scoring the repository. Cause: dependabot PR #5 ("bump rusqlite from 0.31.0 to
0.41.1 in /fuzz") was closed rather than merged on 2026-11-06, and the `fuzz-build` job resolves
without `--locked`, so the drift could never fail a run. Fix: regenerate the lock (`rusqlite`
0.41.1, `libsqlite3-sys` 0.39.1) and gate the file in both runners - `cargo metadata --locked` plus
`cargo audit --file fuzz/Cargo.lock --deny warnings` in `scripts/ci-check` and the CI `cargo-audit`
job. Verified: the old file fails that audit with "1 vulnerability found" (reproduced from a
backup), the new one passes, and `--locked` resolves. Worth: Vulnerabilities 9 to 10, overall 7.8 to
7.9 - the weighted arithmetic is in the Signed-Releases row above.

Commits: d1e0cf7

## BUILD-84

**Dependabot cannot land a shared dependency bump as one green pull request, so the two-lockfile workspace pair arrives red every week** - measured
2026-11-22 on PRs #18 and #19: both raise `rusqlite` 0.41 -> 0.43 in `crates/gpty-core/Cargo.toml`,
because the fuzz workspace reaches that manifest through its path dependencies, but each dependabot
entry regenerates only its own directory's lockfile. #18 updated `fuzz/Cargo.lock` and failed every
root `--locked` job; #19 updated the root `Cargo.lock` and failed the fuzz lockfile verify and audit
steps. `cargo metadata --locked` fails in the untouched workspace on each branch (reproduced
locally). Fixed 2026-11-22: `.github/dependabot.yml` has one cargo entry over
`directories: ["/", "/fuzz"]` whose group sets `group-by: dependency-name`, so a dependency's
manifest edit and both lockfiles land in one pull request. The two open PRs were completed by adding
the missing lockfile to each branch instead of closing them (see the merge-ratio row above).
Confirmation is the next weekly run: one per-dependency PR whose root and fuzz
`cargo metadata --locked` both pass.

Commits: 402ec47

## BUILD-85

**Insights cannot read our required reviews or required status checks, so 4 of 8 security-practice points are unearned** - measured
2026-11-10 from `https://insights.linuxfoundation.org/api/project/godot-pty-gpty`:
`securityPracticesScore` is 4 with `securityPolicyEnabled` and `branchProtectionEnabled` set, but
`branchProtectionRequiredReviews` and `branchProtectionRequiresStatusChecks` are both null even
though `GET /repos/godot-pty/gpty/branches/main/protection` reports
`required_approving_review_count: 1` and eleven required contexts. The classic protection API needs
admin to read, which is the likely reason an ingest token sees nulls; the rulesets API
(`GET /repos/{owner}/{repo}/rulesets`) is readable with plain repository read. Fix: evaluate
mirroring the review and status-check rules into a repository ruleset, confirm the two fields
populate, and keep classic protection until then - Scorecard's Branch-Protection still reads the
classic API and must stay at 8. Risk: a ruleset-only repository could lose the Scorecard point it is
meant to complement. Acceptance: `securityPracticesScore` is 8 and Branch-Protection is unchanged.
The public-readability half landed in 0.8.4: the `main protection` branch ruleset carries the
required reviews and all 12 status checks, so a non-admin token can read them through
`GET /repos/{owner}/{repo}/rules/branches/main`. The remaining acceptance is the LFX
`securityPracticesScore` re-ingest to 8, which is asynchronous.

Dropped 2026-11-27 as superseded: the LFX project API no longer carries a
`securityPracticesScore` field (`GET /api/project/godot-pty-gpty` has no such key), so
the acceptance cannot be measured. The configuration it was meant to measure is now
publicly readable without an admin token:
`GET /repos/godot-pty/gpty/rules/branches/main` returns the `pull_request` rule (one
approval, last-push approval) and `required_status_checks` (`ci-gate`, `secret-scan`,
the four `Analyze` contexts). The ruleset half landed in 0.8.4; no code change remains.

## BUILD-86

**Four of the seven closed pull requests were closed unmerged, which caps the merge-ratio signal and cost the Scorecard vulnerability point** - measured
2026-11-10: Insights reports `merged12m` 3 and `closedUnmerged12m` 4 (43 percent, 1 point of 3) with
`prMergeScore` 3 of 5. The four closures are dependabot PRs #1, #2, #4 and #5, and #5 is exactly the
fuzz lockfile bump whose closure left `libsqlite3-sys` 0.28.0 in the dependency graph. Fix: merge a
dependency PR, or let the next one supersede it as a draft; never close one after hand-applying the
same bump - a closed PR stays in the 12-month window. Worth: the two remaining development points at
70 percent merged (worse than seven merges per three closures), and no repeat of the lockfile drift.

Closed 2026-11-26: measured with `gh pr list --state closed --limit 100 --json mergedAt` - 57 closed,
44 merged and 13 closed unmerged (77 percent merged), above the 70 percent the row named. The four
Dependabot closures remain in the 12-month window, so the practice is what changed: a dependency PR
is merged or left for its grouped successor (BUILD-84), never closed after a hand-applied bump.
Scorecard `Vulnerabilities` reads 10/10 (0 existing vulnerabilities) on the 2026-11-26 run, the point
the row blamed on the stale fuzz lockfile (BUILD-83). The Insights API no longer exposes
`prMergeScore`, so the GitHub count is the reproducible measurement.

Commits: d1e0cf7, 18e42af, 97d3d90

## BUILD-87

**No SBOM ships with a release** - `release.yml` uploads the three archives and `SHA256SUMS` but
generates no bill of materials, while the bundle contains Rust crates, Godot, the pinned FFmpeg
shared libraries and fonts. OSPS QA-02.02 asks for an SBOM with compiled assets. Fix: generate SPDX
or CycloneDX over `dist/` (`syft dir:dist -o spdx-json` or `cargo cyclonedx` plus a bundle scan),
attach it to the release and `SHA256SUMS`, and attest it with `actions/attest`'s `sbom-path` (the
current `actions/attest-build-provenance@v2` only produces provenance; v4 `actions/attest` takes the
SBOM). Acceptance: the next release has the SBOM, `gh attestation verify` sees the SBOM predicate,
and the FFmpeg/font components are listed.

Commits: 3094302

## BUILD-88

**`gpty-ai::omp_session_respawns_after_child_exits` flakes under the parallel gate with `omp stdout closed early`** - found
2026-11-12 while running the full `ci-check` for the profile-seeding work: one run of the parallel
Rust suite failed at `crates/gpty-ai/src/omp.rs:797` with
`second turn must survive the child exiting` and the event list ending in
`Error { message: "omp stdout closed early" }`; the test passed alone and the next full gate passed,
so it is timing/shared-fixture shaped rather than a deterministic assertion failure. The earlier
v0.5 row closed a different fake-`omp` path collision (`Text file busy`); this one is the second
turn reading a child that exited before its stdout was drained. Fix: make the fake `omp` fixture's
exit/write ordering deterministic (or bound the second-turn read) so the test states the same
contract every run. Acceptance: repeated `cargo test --workspace` (default parallelism) green,
including the fake-`omp` tests.

## BUILD-89

**Dependabot's first grouped cargo updates fail every Rust job on `getrandom` 0.3+** - fixed
2026-11-04: the direct dependency is now `getrandom = "0.4"` in `crates/gpty-gdext/Cargo.toml` and
`crates/gpty-gdext/src/omp_events.rs` calls `getrandom::fill`, the 0.3+ name.
`cargo test --workspace` and `cargo +nightly fuzz build` pass with the updated lockfile; the Windows
check and every Rust job pass in CI on the fix push. The closed #1/#4 groups are recreated by the
next weekly Dependabot run from a green base.

Commits: 74028d2, 3ec276b, 6cecfd6, 25adc85

## BUILD-90

**`check-ffi-surface` reads a comma inside a string literal as an argument separator** - `split_args`
and `balanced_args` now track single- and double-quoted literals and backslash escapes, so
`set_palette(",".join(...))` is one argument and a `)` inside a string no longer truncates the walk.
`--selftest` carries the failing-before cases - on the old walker `split_args('",".join(x)')`
returned two arguments and `balanced_args('f(")", x)', 1)` returned `"` - and
`scripts/tooling-smoke` runs it beside the real check. The pitfalls workaround is replaced by the
parser's new contract. Verified with `./scripts/check-ffi-surface --selftest`,
`./scripts/check-ffi-surface` and `./scripts/tooling-smoke`.

Commits: 9571f98, 18e42af, 9826a57

## BUILD-91

**The static gates run in the `docs` job, but the tooling scripts' own smoke does not** - updated
2026-11-24: the `docs` job (`.github/workflows/ci.yml:92-135`) now runs `check-ffi-surface`,
`check-log-hygiene`, `check-theme-tokens`, `check-test-guards`, `measure-cost --stamp` and
`render-cost-chart --check --require-current`, so the source-gate half of the original row is
closed. What remains is `run_tooling_scripts` (`scripts/ci-check:295`), called at
`scripts/ci-check:381` and `scripts/ci-check:559` but never by a workflow: a `bash -n` error in a
tooling script, a Python syntax error in a cost script, or a broken backfill plan is caught only by
the local pre-push suite. Fix: add `run_tooling_scripts` (or its GPU-free subset) to the `docs` job;
it needs bash and python3 only, both already present on the runner. Do not add a second job unless
its runtime justifies one. Tests: a deliberate `bash -n` error in `scripts/measure-cost` fails the
`docs` job; the green run's log lists the tooling checks.

Shipped: `scripts/tooling-smoke` is the extracted `bash -n`/`py_compile`/backfill/
secret-scan smoke plus `scripts/pr selftest`; `scripts/ci-check`'s
`run_tooling_scripts` calls it, and the `docs` CI job now runs it directly. The docs
job in PR #62 run `45921076617` (job `140251690374`) passed it; planting `if` in
`scripts/measure-cost` made the same script exit 1 with `bash -n scripts/measure-cost`
named.

Commits: 84be075, 18e42af, e376411, c7bbac7

## BUILD-92

**The post-merge Scorecard workflow cannot pull its pinned action image** - measured 2026-11-24 on
the first push after PR #43 merged: `Scorecard` run `45442576517` failed in `analysis` at
`Pull ghcr.io/ossf/scorecard-action:v2.6.0` with `manifest unknown` on three retries, while the same
push's `Docs` and `Secret scan` runs were green and the PR's required checks had passed. The
workflow pins `ossf/scorecard-action@23f22cd43608bae7a1f1fa2603d7314dee9538a5` with the comment
`# v2.6.0` (`.github/workflows/scorecard.yml:40`), and the action's `runs.image` names the missing
tag, so the pin resolves but the image does not. Fix: move the pin to a release whose
`ghcr.io/ossf/scorecard-action:<tag>` image is pullable (or pin the image digest in a fork), verify
the image with `docker manifest inspect` before the action runs, and record the new pin and the
green run. Do not add a retry loop around the pull: a manifest that does not exist is deterministic.
Tests: the post-merge `Scorecard` run completes; the image check fails fast with the tag named when
it is missing.

Resolved upstream: the pin is still `ossf/scorecard-action@23f22cd… # v2.6.0`, and the
workflow now completes. The first green run after the 2026-11-24 failure is
`45904273781` (2026-11-26T22:21:36Z); `45915037604` and `45917174196` followed in
about 40s. No retry loop was added: the manifest exists, so the pull is deterministic.

Commits: 9320554, 18e42af, c7bbac7

## BUILD-93

**CI caches raw `target/` trees on every OS, and the cache is the quota** - `ci.yml` has five cargo
caches that store `~/.cargo/registry` and the whole `target` directory: `rust-tests`
(`.github/workflows/ci.yml:183`), `gut-tests` (`.github/workflows/ci.yml:271`), `windows`
(`.github/workflows/ci.yml:349`), `macos` (`.github/workflows/ci.yml:481`) and `fuzz-build`
(`.github/workflows/ci.yml:626`). `rust-tests` and `gut-tests` share the exact
`${{ runner.os }}-cargo-${{ hashFiles('**/Cargo.lock') }}` key, so a target saved by one is restored
by the other; all five are keyed on a lockfile that changes on every dependency bump. A check-shaped
target cannot satisfy a build (the v0.7.2 lesson); `release-build.yml:13-25` already counts the 10
GB budget and limits saves to the default branch, which shows the pressure is known. The audit that
opened this row estimated 2-4 GB per OS; read the actual total first and record it. Fix: replace the
five cargo entries with `Swatinem/rust-cache` pinned to a full commit SHA with the version in a
trailing comment (the `github-actions` Dependabot group moves it), one distinct `key` per job
(tests, GUT, Windows build, macOS check, fuzz), and `save-if` limited to `refs/heads/main` so
PR-scoped caches stop competing for the quota; leave the FFmpeg and vcpkg entries alone. Measure the
repository total with `gh api repos/godot-pty/gpty/actions/caches --paginate` and the restore/save
time from a run before and after. Tests: a lockfile-only PR restores dependency artifacts and saves
no PR-scoped cache; the total after a week is below the recorded ceiling; `cargo test --workspace`
passes from the restored cache.

Shipped: the five raw `target/` caches are `Swatinem/rust-cache@v2.9.3` restore-only;
a new `Cache Warm` workflow is the writer on `main` (a PR/merge-scoped cache is
unreadable by the next PR) and saves one key per platform. Run `45923611984` warmed
Linux (3m09s), Windows (4m02s), macOS (3m56s) and the fuzz workspace (6m20s), writing
`v0-rust-linux-debug` 345 MB, `v0-rust-windows-debug` 340 MB, `v0-rust-macos-check`
187 MB and `v0-rust-fuzz` 351 MB. The cleanup removed every PR/merge entry and the old
`Linux-cargo` 1222 MB, `Windows-cargo` 431 MB and `Linux-fuzz` 1010 MB keys, taking the
repository from 32 entries / 9.25 GiB to **10 entries / 1.39 GiB**; the four rust keys
are main-scoped, and the old FFmpeg keys the changed `media-deps` hash retired were
deleted too. A second dispatch `45924435909` restored the exact keys
(`Restored from cache key "v0-rust-linux-debug-…" full match: true`): Linux 49s,
Windows 1m58s, macOS 39s, fuzz 1m07s, with `cargo test --workspace` passing on Linux.
A PR run restores these keys and saves nothing (`save-if: false` in
`ci.yml`). The session's release dispatch then added its release-profile caches: the
repository stood at 17 entries / 2.64 GiB, still below the 9-10 GiB baseline.

Commits: 84be075, 18e42af, e376411, c7bbac7

## BUILD-94

**The changed-path classifier is one `code` bit, so a GDScript edit pays for Rust, Windows and macOS** - the
`changes` job (`.github/workflows/ci.yml:38-77`) writes only `code`, and every job below reads it:
`rust-tests` (`.github/workflows/ci.yml:169`), `omp-events-tests` (`.github/workflows/ci.yml:234`),
`gut-tests` (`.github/workflows/ci.yml:250`), `windows` (`.github/workflows/ci.yml:332`), `macos`
(`.github/workflows/ci.yml:467`), `rust-fmt` (`.github/workflows/ci.yml:508`), `cargo-audit`
(`.github/workflows/ci.yml:526`), `cargo-deny` (`.github/workflows/ci.yml:592`) and `fuzz-build`
(`.github/workflows/ci.yml:612`). A `godot/**`-only PR therefore runs the 60-minute Windows job and
the 10x macOS job, and an `extensions/gpty-omp-events/**`-only PR runs the whole code matrix; the
only fast path is docs-only. Fix: replace `code` with `rust`, `godot` and `node` (the macOS row adds
`macos`), keeping the current default that an unclassified path sets every output true so a new
directory is never silently skipped. Gate `rust-tests`, `rust-fmt`, `cargo-audit`, `cargo-deny` and
`fuzz-build` on `rust`; `omp-events-tests` on `node`; `gut-tests` on `rust` or `godot` (GUT loads
the extension); `windows` on `rust` (a GDScript-only PR skips the Windows job on a PR, and the merge
queue runs it). On `merge_group`, set every output true and exit, so the queue is the full-suite
gate before `main`; `ci-gate` already treats a skipped job as success. Tests: record the job list
for a docs-only PR, a `godot/**`-only PR, an `extensions/gpty-omp-events/**`-only PR and the first
merge-group run; the first three must skip the jobs above, the merge-group run must run all of them,
and `ci-gate` must pass in each.

Shipped: `scripts/classify-changes` prints `rust`, `godot`, `node` and `macos` from the
one `scripts/ci-classes.env`; PR #62 run `45921076617`'s `changes` job (28 files)
printed all four true, and the merge-group run `45922481491` ran the full matrix
(`rust-tests`, `gut-tests`, `windows`, `macos`, `static`, `fuzz-build`, the audits) with
`commit-lint` skipped for the queue. The godot-only and node-only job lists are the
fixtures in `scripts/tooling-smoke` plus the one-expression `if:` per job; no extra
closed PRs were opened for them, because that spends the merge-ratio signal BUILD-86
owns.

Commits: 84be075, 18e42af, e376411, c7bbac7

## BUILD-95

**Licensing is not machine-readable** - the repo has LICENSE, LICENSE-EXCEPTIONS.md and per-crate
Cargo license fields, but no per-file SPDX metadata or REUSE lint; the bundled
`extensions/gpty-omp-events` (MIT), `godot/addons/gut` (MIT) and the data/default files (Apache-2.0)
make the boundary worth automating. Optional for this release. Fix: a `REUSE.toml` for the GPLv3
core and the permissive exceptions, SPDX headers where practical, and `reuse lint` in `ci-check` (no
headers in JSON). Acceptance: `reuse lint` passes and the license boundary is readable without
opening LICENSE-EXCEPTIONS.

Commits: f68dddf

## BUILD-96

**The backfill runner's archive branch has no test** - found 2026-11-13 while backfilling the cost
history: `scripts/backfill-cost-history` extracted the four archives that had no directory beside
them and skipped the two versions already in the ledger, and all nineteen measurements landed - but
the only automated exercise is `run_tooling_scripts`' planned run (`--dry-run`), which covers
argument parsing, `find` and the plan and stops before `tar -xzf`, the directory discovery that
falls back to the `.pck`'s parent, and the skip-unless-`--force` rule. Fix: a fixture under the
tooling step - a `tar.gz` wrapping a fake release directory (an executable with a `.pck` beside it),
a ledger holding that version, and a `--dry-run` run asserting the extraction, the skip message and
the version sort - kept under a second so it fits the tooling class it runs in. Worth: the script
runs by hand once per history backfill, where a silent skip reads as a release that was never
measured.

**Implemented 2026-11-27.** `scripts/backfill-cost-history` reads `GPTY_COST_LEDGER` (default the
committed ledger). `scripts/tooling-smoke` builds two archives (the canonical directory and a
`.pck`-parent fallback) and a ledger fixture, then asserts the extraction lines, the skip message,
`--force`, and the `0.9.9`/`0.10.0` version sort. The fixture passes in under a second and never
measures.

Commits: 4877268, 18e42af, f830b0d

## BUILD-97

**Half of every GUT run is fixed `create_timer(2.1)` sleeps** - measured 2026-11-02 on a green run:
72 scripts / 913 tests take 134 s, and the tree holds 31
`await get_tree().create_timer(2.1).timeout` waits across 9 test files - 65 s of wall clock, 49% of
the suite, spent on a fixed delay whose comment is usually "let the workspace's deferred concept
push land while it is still alive". The condition each one stands for is observable (a pane's spawn
reported, a deferred push landed, a profile list refreshed), so it can be a bounded predicate that
returns as soon as the condition holds instead of a sleep that always costs 2.1 s. Fix: one helper
under `godot/tests/helpers/` (`await TestWaits.until(callable, timeout)`, polling `process_frame`)
and each fixed sleep replaced by the condition it stands for, with a generous timeout so a real
failure still fails rather than hangs (the gate's stall guard is the backstop). Acceptance: the
Linux suite runs at least 40 s faster, each replaced wait fails when its condition never holds, and
three consecutive runs are green.

**Implemented 2026-11-27.** `godot/tests/helpers/test_waits.gd` supplies the bounded predicate;
`workspace.gd`'s three 2 s deferrals now use a child `Timer` that is freed with the workspace, so
teardown no longer resumes a coroutine. All 73 fixed `create_timer(2.1)` waits are gone: 69 removed,
four (the plugin-content refresh) rewritten as `TestWaits.until`. The new regression frees a
settling workspace and waits 2.2 s inside GUT. Measured: baseline 314.4 s (135/136 scripts, because
the new test file landed during that run), then 160.8 s, 155.8 s and 156.0 s, all green with 136
scripts / 1804 tests. The suite is at least 40 s faster on every run.

Commits: 73452fe, 6cecfd6, 18e42af, b028ee9

## BUILD-98

**The README links the Linux Foundation project page and carries the OpenSSF Scorecard badge** - added
2026-11-04. The LFX submission was approved: the [project
page](https://insights.linuxfoundation.org/project/godot-pty-gpty) and the health-score badge
resolve, and the crates.io packages are linked (`gpty`, `gpty-core`, `gpty-ipc`, ecosystem `cargo`).
The README now carries the official [OpenSSF Scorecard
badge](https://securityscorecards.dev/viewer/?uri=github.com/godot-pty/gpty) (7.8/10 at the
2026-11-04 run) next to SLSA 2 and OpenSSF Best Practices; the "application is in progress" wording
is gone. The generic Linux Foundation badge was replaced on 2026-11-10 with the official
health-score badge
(`https://insights.linuxfoundation.org/api/badge/health-score?project=godot-pty-gpty`, label
`Healthy`), verified against `api/project/godot-pty-gpty`: `healthScoreV2` 74 / `healthLabel`
healthy. The category split that produces 74 is Maintainer Health 20/40 (responsiveness 15/15, bus
factor 3/18 for one maintainer, company diversity 2/7), Security and Supply Chain 32/35 (open
advisories 10/10, Scorecard 7/7 at raw 7.9, security practices 4/8, dependency health 5/5) and
Development Activity 22/25 (release cadence 8/8, commits 5/5, PR merge 3/5); the only sub-signals
here that are not structural are the two Insights rows in v0.9.3 (required reviews and status
checks, and the pull-request merge ratio).

Commits: e986c20, d1e0cf7

## BUILD-99

**The Windows media-deps step rebuilds FFmpeg from source for 26 minutes whenever the vcpkg cache misses** - measured
2026-11-16 on the 0.8.x run for the v0.8.4 release commit (job 133738552552):
`Build media dependencies` ran 01:09:10 → 01:35:49 (26m39s) inside a 35-minute `windows-smoke`,
against 10m8s for the same job on the pull-request run of the same SHA. Cause read from the log:
`Cache vcpkg FFmpeg` reported `Cache not found for input keys: vcpkg-ffmpeg-Windows-9.0.2`, and at
job end
`Failed to save: Unable to reserve cache with key vcpkg-ffmpeg-Windows-9.0.2, another job may be creating this cache`
- the push and pull_request events both start `windows-smoke` for the same commit with the same key,
so neither finds the cache and vcpkg builds all seven ports including FFmpeg 9.0.2 from source. The
repo prefix cache did restore, so `media-deps` printed "FFmpeg 9.0.2 already built" from its
`.stamp` and then fell through to the install, which is why the log contradicts itself. The key
exists now (two entries, ~178 MB each, created 01:28 and 01:34), so this recurs only after an FFmpeg
version bump or a cache eviction. Fix: stop running the Windows legs twice for one commit (a
push-run gate the PR run can skip, or a shared concurrency group) and pre-warm the key on the
integration branch so a pull request never pays the cold build; also make the `media-deps` skip path
test the vcpkg tree before printing "already built". The release path no longer takes this route:
**A tag release still builds every platform cold** now restores the built
`dist/ffmpeg/windows-x86_64` prefix and consults vcpkg only when that misses, so the remaining cost
is the CI windows jobs' own.

Shipped: the Windows release job restores the vcpkg tree on every build and saves it
from main; `media-deps` checks the tree before printing "already built" and names the
install when it is missing. The v0.8.6 tag (run `45276452554`) reproduced the defect:
the prefix hit skipped the vcpkg restore, the step printed "already built" and then
spent 20m39s in `vcpkg install ffmpeg`. The post-merge dispatch on `20c74154` (run
`45924244247`, Windows job `140261792749`) restored the tree in 16s and `Build media
dependencies` completed in the same second; the save step skipped on the cache hit.
Linux and macOS are unchanged.

Commits: 8c58684, 18e42af, 3af51f8, c7bbac7

## BUILD-100

**Release builds ship unstripped, with no cross-crate inlining, and nobody recorded the size** - the
root `Cargo.toml` declares the workspace and no `[profile.release]`, so `cargo build --release` uses
Cargo's defaults (`lto = false`, `codegen-units = 16`, `strip = "none"`); measured 2026-11-24,
`dist/libgpty_gdext.linux.x86_64.so` is 13,381,112 bytes and `file` says "not stripped", and
`target/release/gpty` is 6,087,616 bytes and also not stripped. `dist/gpty` is the Godot export and
is already stripped; it is not this row's artifact, so do not claim its size as the win. Fix: add
`[profile.release]` with `opt-level = 3`, `lto = "thin"`, `strip = "symbols"` and the largest
`codegen-units` that keeps the tag build inside the existing 60-minute job timeouts - start at 1,
fall back to 4 then 16, and record the choice. Cargo fingerprints include the profile, so the first
tag run rebuilds the affected crates; measure the `.so` and CLI sizes and the `build-linux`,
`build-windows` and `build-macos` wall times before and after. Do not promise an IPC throughput win:
measure the IPC span only if the v0.9.0 timers show it. Tests: `file` reports the built `.so` as
stripped, the sizes and wall times are in the v0.9.4 changelog, `cargo test --workspace` passes, and
Godot loads the stripped extension (the pane-API smoke is the load proof).

**Implemented 2026-11-27.** `[profile.release]` now sets `opt-level = 3`, `lto = "thin"`,
`codegen-units = 1` and `strip = "symbols"`; `build-linux` asserts both release artifacts report
`stripped`. A clean release build here took 71.6 s (well inside the 1800 s fallback threshold, so
`codegen-units` stayed at 1). Sizes: `libgpty_gdext.so` 13,381,112 → 9,834,992 bytes (−26.5%) and
`gpty` 6,087,616 → 3,883,712 bytes (−36.2%); `file` reports both as stripped. Replacing
`godot/bin/libgpty_gdext.linux.x86_64.so` with the stripped library, `godot --import` and
`ui-capture --list` both succeed (85 states), so the exported `gdext_rust_init` survives. Release dispatch 46035681169: `build-linux` 158 s,
`build-windows` 422 s, `build-macos` arm64 449 s, `build-macos` x86_64 539 s, `export` 94 s; the
`build-linux` stripped assertion and the export gate both passed.

Commits: 84be075, 18e42af, b021fb4

## BUILD-101

**The dev inner loop links every crate with the system linker and keeps full debug info** - there is
no `.cargo/config.toml` and `CONTRIBUTING.md:73` documents `cargo build -p gpty-gdext` as the daily
command, so every incremental build pays the GNU `ld` link of all crates plus the gdext shim; the
audit reported 3-5 seconds in the link step, which is a figure to reproduce, not a repository
measurement. Fix: make the fast linker opt-in, not a hard dependency - document
`RUSTFLAGS="-C link-arg=-fuse-ld=mold"` on Linux and `-fuse-ld=lld` on Windows/macOS in
CONTRIBUTING, add a small `scripts/dev-linker` helper that detects `mold` then `ld.lld`, prints the
exact export, and with `--write` writes a gitignored `.cargo/config.toml`; add `.cargo/config.toml`
to `.gitignore` so a machine-specific linker is never committed. Add
`[profile.dev] split-debuginfo = "unpacked"` to the root `Cargo.toml` (macOS already defaults to it;
Windows ignores the key). Measure an edit-rebuild of `crates/gpty-gdext/src/lib.rs` before and after
with `/usr/bin/time -v` or `cargo build --timings`, and record the link time and the `.dwo` disk
cost. Tests: `scripts/dev-linker --check` fails with a clear message when neither linker exists and
passes when one does; a clean `cargo build -p gpty-gdext` works without running the helper; the
Windows check still parses the dev profile.

**Implemented 2026-11-27.** `scripts/dev-linker` detects mold then ld.lld (lld on macOS, lld-link on
Windows), prints the `RUSTFLAGS` export, and `--write` produces a gitignored `.cargo/config.toml`;
`DEV_LINKER_BIN_DIR` makes both outcomes testable. `[profile.dev] split-debuginfo = "unpacked"` is
in the root manifest. On this machine an incremental `gpty-gdext` rebuild took 0.654 s with the
system linker and 0.642 s with mold; a `gpty` rebuild took 0.416 s vs 0.436 s. The difference is
within noise at this project size, so the helper stays opt-in rather than a hard dependency. The
unpacked debug info costs 230,205,992 bytes of `.dwo` under `target/debug`.

Commits: 84be075, 18e42af, b021fb4

## BUILD-102

**Seven crate names resolve to two versions, and most are upstream pins** - measured 2026-11-24 in
`Cargo.lock`: `bitflags` 1.3.2 (from `portable-pty` 0.9 and `defmt`) against 2.13.1, `getrandom`
0.2.17 (from `redox_users` 0.5, a Redox-only path) against 0.4.3, `shlex` 1.3.0 (from `bindgen`
0.72) against 2.0.1, `syn` 2.0.119 (from `bindgen`, `defmt-macros`, `jiff-static` and
`thiserror-impl` 1) against 3.0.10, `thiserror` and `thiserror-impl` 1.0.69 (from `filedescriptor`
0.8, which `portable-pty` pulls) against 2.0.21, and `windows-sys` 0.59.0 (from `alacritty_terminal`
0.26) against 0.61.2. `indexmap`, `hashbrown` and `redox_syscall` each resolve to one version, so
the audit list that named them is stale. Fix: attribute every duplicate to its parent and bump the
parent when a released version drops the old pin (`portable-pty`, `alacritty_terminal`, `bindgen`
are the candidates); accept the build-only `syn`/`thiserror` pairs where no single version exists,
and never hand-edit a lockfile. Remove the runtime duplicates (`bitflags`, `windows-sys`) first;
measure `cargo build --release` time and the CI cache payload before and after. If no released
parent drops a pin, record the parent and version in this row and leave it, rather than replacing a
working crate for a duplicate.

**Attributed 2026-11-27.** `cargo tree --workspace --target all -i` shows: bitflags 1.3.2 ←
portable-pty 0.9.0; getrandom 0.2.17 ← dirs 7.0.0 → dirs-sys 0.5.0 → redox_users 0.5.2
(Redox-only); shlex 1.3.0 ← bindgen 0.72.1 ← ffmpeg-sys-the-third 6.0.0 (build-only); syn 2.0.119
← bindgen/defmt-macros/jiff-static/thiserror-impl 1; thiserror and thiserror-impl 1.0.69 ←
filedescriptor 0.8.3 ← portable-pty 0.9.0; windows-sys 0.59.0 ← alacritty_terminal 0.26.0.
`portable-pty` 0.9.0 and `alacritty_terminal` 0.26.0 are the latest releases, bindgen 0.73+ is not
pinned by any released ffmpeg-sys-the-third, and dirs 7.0.0 is latest: no parent bump removes a pin.
No dependency or lockfile change; the recorded skips live in BUILD-103.

Commits: 84be075, 18e42af, 96d3797

## BUILD-103

**`multiple-versions = "warn"` lets a new duplicate land with every gate green** - `deny.toml`'s
`[bans]` sets `multiple-versions = "warn"`, and `cargo-deny` is a required job
(`.github/workflows/ci.yml:592`), so the duplicates above are printed and the gate still passes.
Fix: after the attribution row lands, set `multiple-versions = "deny"` and add `[[bans.skip]]`
entries only for the pairs no released parent can remove (`syn` against `bindgen`/proc-macros,
`thiserror` against `portable-pty`, `getrandom` on the Redox-only path), each with a one-line
comment naming the parent and the condition that removes it. Keep the `cargo-deny` job in `ci-gate`;
do not silence the check globally. Tests: the committed lock passes `cargo deny check bans`;
temporarily adding a duplicate of an unskipped crate to a crate's dev-dependencies fails the check,
and the temporary change is reverted.

**Implemented 2026-11-27.** `deny.toml` sets `multiple-versions = "deny"` and
`multiple-versions-include-dev = true`; seven `[[bans.skip]]` entries pinned the recorded upstream
versions with their parent/removal comments at closure. `cargo deny check bans` is green. Proof:
adding `hashbrown = "=0.14.5"` as a dev-dependency produced `found 2 duplicate entries for crate
'hashbrown'` and exit 2; reverting the manifest and lockfile returned it to green.

**Extended 2026-12-27.** Dependabot PR #175 (tokio 1.54.2 -> 1.55.0) moved tokio to
`windows-link 0.101.0` directly while libloading 0.8.9, parking_lot_core 0.9.12 and windows-sys
0.61.2 still resolved `windows-link 0.2.1`, failing the bans check on the bump. No released parent
crosses yet (parking_lot_core 0.10.0 and libloading 0.9.1 still require `windows-link 0.2`;
windows-sys 0.101.0 pairs with 0.101 but its parents are on 0.61), so `deny.toml` gained the eighth
skip, `=0.2.1`, with its parents and removal condition (PR #178, commit 23fecdb); `cargo-deny` is
green on #175.

Commits: 84be075, 18e42af, f830b0d, 95a0db5

## BUILD-104

**The release export prints 288 script errors and the job cannot tell them from a broken script** - found
2026-11-16 in the v0.8.4 release run (job 133747610689, steps 8-11): 85 `SCRIPT ERROR` lines during
the import pass and 203 across the three exports, of four kinds - 144 `Could not resolve class`
(`BasePersistenceManager`), 136 `Identifier ... not declared` (`GptyTerminal`), 4
`Could not find type`, 4 `Cannot infer the type of "failure" variable`. They are import-pass noise:
the exported `gpty-gui` starts with zero script errors (measured by running the 0.8.4 linux archive
headless - its only errors are the expected "another gpty instance is already listening"). The
defect is that the step passes either way, so a script that genuinely does not compile would pass
too, and a real failure is invisible in the log. Fix: fail the export on a `SCRIPT ERROR` outside a
closed set of the four expected import classes, the same shape as `scripts/ui-capture`'s own log
gate, and name that set in the step so it stays a list rather than a threshold.

**Implemented 2026-11-27.** `scripts/export-check` runs a command through `tee`, passes its exit
status, and fails on any `SCRIPT ERROR`/`Failed to load script` outside the four named import-pass
classes and the 15 dependent script names those classes make unloadable. The import and all three
export steps call it; `--check-log` fixtures cover the known lines, an unknown parse error and an
unknown failed script. The first release dispatch (run 46033110660) rejected the `Failed to load
script` lines for `workspace.gd` and the 14 dependent autoloads; 290e470 added that closed list, and
replaying the real import log through `--check-log` now exits 0. A local
`godot --headless --path godot --import` also exits 0. Release dispatch 46035681169 passed the
import and all three exports through the gate; the `export` job succeeded.

Commits: 8c58684, 18e42af, b021fb4, f830b0d, 290e470

## BUILD-105

**The macOS export leaves the Metal shader baker off** - found 2026-11-21 while reviewing the
Windows/macOS GPU paths: the macOS preset sets `shader_baker/enabled=false`
(`godot/export_presets.cfg`), and `release-build.yml` builds the app on `macos-15` and
`macos-15-intel`, so the 3D vault graph's Metal pipelines compile on the user's first open instead
of at export. That first open is the visible stutter in the same class as the cold pipeline cache
recorded in **An idle window costs 650-760 MB and the renderer is most of it, not the terminal**.
Fix: enable the baker for the macOS preset and prove the release runner has a Metal device that can
bake (it may be virtualized; if it cannot, record the blocker and leave the setting off with the
reason); bake at export, check the generated shader cache lands in the `.app`, re-sign if the baker
writes after signing, and measure the graph's first-open time and the bundle size on a real Mac.
Linux and Windows stay unchanged until their backends demonstrate the same. Tests: a release-build
check asserts the macOS bundle carries the cache and the app opens the graph without the compile
hitch; record the numbers in the v0.9.0 budget table.

**Blocked 2026-11-27.** The export job (`release-build.yml`) runs on `ubuntu-24.04` and calls
`godot --headless --path godot --export-release "macOS"`. Godot 4.7's shader baker is not supported
under `--headless`, and a Linux editor can bake Vulkan only; the Metal baker requires a macOS editor,
so the export host cannot produce the cache at all. Godot 4.7.2 issue #123266 is a second blocker:
with `application/min_macos_version_arm64` below 14.00 (the preset has 11.00), a baked build aborts
on Apple Silicon; 14.00 works, and the export-side cache must be cleared between bakes. The preset
stays off; the macOS export move and the min-version decision are tracked by BUILD-138. No size or
first-open number can be claimed from this row.

Blocked by: BUILD-138.

## BUILD-106

**The macOS runner is billed at 10x and runs on every code PR** - the `macos` job
(`.github/workflows/ci.yml:467-506`) runs `cargo check --workspace --tests` on `macos-15` with a
60-minute cap and `needs.changes.outputs.code == 'true'`, so a PR that touches only shared Rust or
GDScript pays a 10x-minute check; the job is compile-only, and the runtime smoke is the coverage row
below. Fix: after the classifier split, add a `macos` output that is true on `merge_group` and, on
PRs, only for the macOS-relevant paths - `crates/gpty-ipc/**` (the macOS peer-credential arms at
`crates/gpty-ipc/src/server.rs:465` and `crates/gpty-ipc/src/server.rs:524`),
`crates/gpty-gdext/build.rs`, `crates/gpty-media/**`, `Cargo.toml`, `Cargo.lock`,
`scripts/install-rust`, `scripts/media-deps`, `dist/ffmpeg/**` and `.github/workflows/ci.yml`; gate
both the compile job and the coverage row's smoke on it. A GDScript-only PR therefore skips macOS on
the PR and still gets it in the merge queue. Do not substitute a Linux
`cargo check --target aarch64-apple-darwin` for the whole workspace: `libsqlite3-sys` and the FFmpeg
bindings build C for the host; if a subset (`gpty-ipc`, `gpty-ai`) checks cleanly, add it as a
PR-time signal, but do not block this row on it. Measure the macOS job minutes from
`gh run view --json jobs` before and after and record them. Tests: a shared-Rust PR's run skips
`macos`; a `crates/gpty-ipc/src/server.rs` PR runs it; a merge-group run always runs it.

Shipped: `macos` reads `needs.changes.outputs.macos`; the bit is set by
`crates/gpty-ipc/**`, `crates/gpty-gdext/build.rs`, `crates/gpty-media/**`, `Cargo.toml`,
`Cargo.lock`, `rust-toolchain.toml`, `scripts/install-rust`, `scripts/media-deps` and
`dist/ffmpeg/**`, and by any unclassified path. PR #62 run `45921076617`'s `macos` job
passed in 3m23s; the merge queue always runs it. The fixture `crates/gpty-ipc/src/server.rs`
sets both `rust` and `macos`.

Commits: 84be075, 18e42af, e376411, c7bbac7

## BUILD-107

**macOS has a compile job but no GUT or smoke, so runtime behavior is only release-tested** - found
2026-11-21 while reviewing the Windows/macOS paths, narrowed 2026-11-23: `ci.yml`'s `macos` job now
runs `cargo check --workspace --tests`, but the GDScript suite and pane-API smoke still run only on
Linux and Windows (`windows`), and macOS runtime behavior is only exercised by `release-build.yml`
(build and bundle) on tags; the platform-conditional code added this session (the Windows/macOS
`RendererInfo.hint()` else branch, `DisplayServer.screen_get_scale`/`window_get_current_screen`, the
Forward+-only glow, the About renderer line) is exercised on Windows but never on Darwin. Fix: the
compile job is in place; add a `macos-smoke` job on `macos-15` that reuses the compile cache, builds
the GDExtension (arm64) and the CLI, installs Godot headless, imports the project, runs `--dir unit`
plus the platform-specific tests and the pane-API smoke, and is gated by the `macos` classifier
output (the row above), so it runs on macOS-relevant PRs and always in the merge queue instead of on
every code PR; a headed GPU/Retina check remains a separate manual/release step because the runner
may be virtualized. Tests: the job's green run on this SHA; `RendererInfo`'s else branch and the
Retina scale path appear in the log; a GDScript-only PR's run skips it and a merge-group run
includes it.

**Implemented 2026-11-27.** `scripts/install-godot` resolves `macos-arm64` from the pinned universal
archive (SHA512 added to `godot-version.json`) and puts the nested `Godot.app/Contents/MacOS`
executable on PATH. The `macos` job (75-minute cap) now installs Godot, builds the CLI/extension,
imports, runs `ui-capture --check`, the pane-API smoke, `--dir unit` and the five platform-path
tests. `scripts/classify-changes` prints `macos=false` for a GDScript path and `macos=true` for
`Cargo.toml`. The first macOS run (46033100783) found the helpers were Bash 4-only: `ui-sandbox`
used `[[ -v ]]`, `gut-check` used `declare -A` and `ui-capture-check` used `mapfile`, which macOS
`/bin/bash` 3.2 rejects. 11c21b8 replaces them with an eval set test, an indexed file list and a
read loop. The next run (46035674994) reached GUT and failed only on the one legitimate `/proc`
pending test; 7a53397 allows the documented macOS pending test (printed) while Linux still fails an
accidental skip. The next run is the proof.

Commits: 68f0558, 18e42af, f830b0d, 11c21b8, 7a53397

## BUILD-108

**`measure-cost --check` still hard-fails on a stamp older than the workspace** - found 2026-11-23
after `--stamp` was relaxed to the newest ledger build: `scripts/measure-cost`'s final `--check`
block still compares the README stamp with `crate_version()`, so a weekly Bench run on a bumped
workspace fails its stamp line even when the rows match. The published table is allowed to name the
last measured build. Fix: compare the stamp with the newest release in
`docs/data/cost-history.json`, the same rule as `--stamp`; leave row drift as the check's signal.
Tests: a version bump with an unchanged ledger leaves the stamp line green; advancing the ledger
without moving the README stamp fails.

**Implemented 2026-11-27.** `scripts/measure-cost` has one `newest_ledger_version()` used by both
`--stamp` and a new early `--check` gate; the old final `crate_version()` comparison is gone.
`--stamp` is green. With the README stamp temporarily changed to v0.0.0, `--check` exits 1 with
`measure-cost: STAMP: README names v0.0.0, newest ledger build is v0.8.6 - ...` before any launch;
the README was restored.

Commits: 7923ac2, 18e42af, f830b0d

## BUILD-109

**The harness-load gate cannot prove it would fail** - the first `ui-capture --list` gate exited 0
and printed all 85 states while a typed dependency failed to compile; the fix added the engine-log
judge, but its negative proof was a temporary `var _probe: UiMotion` that was removed, so a future
Godot change that compiles the harness differently could leave the gate green with no self-test.
Fix: `ui-capture --check` runs the clean `--list` load (no `SCRIPT ERROR`/`Failed to load script`,
at least one state) and a generated probe at `godot/tests/bench/.gate-probe.gd`
(`extends SceneTree`, `var _probe: UiMotion`, `func _initialize(): quit(0)`), run with
`--headless --path godot -s res://tests/bench/.gate-probe.gd`; it passes only if the probe prints a
script error or exits non-zero, then removes the probe in a `trap` and gitignores it (fall back to
`_gate_probe.gd` if Godot refuses the dotfile). `scripts/ci-check` and the Linux `gut-tests` job
call `--check`; `ui-capture-check` keeps `--list` for the state names. Tests: `--check` prints
"harness loads (N states)" and "negative probe refused"; a scratch legal probe fails with "the load
gate no longer detects a typed app class".

**Implemented 2026-11-27.** `scripts/ui-capture --check` runs the clean `-s` harness load (85
states), then writes the typed-field probe, requires a `SCRIPT ERROR`, and removes the probe on
exit; the dotfile falls back to `_gate_probe.gd`. `--check` prints `harness loads (85 states)` and
`negative probe refused`; a clean scratch probe exits 1 with `the load gate no longer detects a
typed app class`, and no probe file remains. `ci-check` and the Linux CI job call `--check`.

Commits: 3153852, 18e42af, f830b0d

## BUILD-110

**The local gate cannot be narrowed, reused, or asked for help** - `./scripts/ci-check --help` ran
the full 388 s gate, there is no `--only` or `--list-steps`, and the same `90984b3` tree was gated
three times (~375 s each) across two failed SSH pushes and the HTTPS retry because the pre-push hook
always reruns the suite for the same SHA. Fix: `-h\|--help` prints the header and exits 0, an
unknown argument exits 2; split the linear steps into `step_<id>` functions in an ordered `STEPS`
list
(`media fmt workflows docs capabilities secrets theme guards ffi log tests gdext gut smoke audit deny cross cost`),
add `--list-steps` and `--only <id[,id]>`; `--stamp` writes `.git/gpty-ci-check.stamp` after a full
pass on a clean tree with the tree hash, the `ci-check` and `githooks/pre-push` hashes, and the
rustc/cargo/godot versions; `--stamped` skips the gate only when all match and the tree is clean,
otherwise runs it and stamps; `--stamp-check` reports validity without running; `githooks/pre-push`
calls `--stamped`. Tests in `run_tooling_scripts`: help and unknown-option exit codes, `--only docs`
runs only docs, and the stamp accepts a matching fixture while rejecting a changed tree, ci-check
hash, hook hash, tool version or dirty tree.

**Implemented 2026-11-27.** `scripts/ci-check` has the ordered `STEPS` list, `step_<id>` functions,
`--help`, `--list-steps`, `--only`, `--fast`, and the `.git/gpty-ci-check.stamp` fingerprint over the
tree, the gate script, the pre-push hook and the rustc/cargo/Godot versions. `--stamped` skips only
a matching clean tree, `--stamp-check` reports, and `--stamp` runs the full gate and writes. The
fast gate passes in 32.9 s; `--only docs` passes without reaching `cargo test`; the stamp fixture
accepts itself and rejects every changed field and a dirty tree.

Commits: 3153852, 18e42af, f830b0d

## BUILD-111

**The roadmap is read and closed by hand, and a row read is truncated** - shipped 2026-11-26: one
`scripts/roadmap` reads and writes the ledger; `next` prints the first open row (ID, release, title,
detail path), `show <ID>` prints the index line and the full `## <ID>` section, and the evidence
bodies are wrapped at 100 columns, so a read no longer hits the 768-byte display truncation (the
longest unbreakable code span is 433 bytes). `next-id` allocates, `close <ID>` flips the status and
writes the oldest-first `Commits:` line from `Roadmap: <ID>` trailers or the row's line history,
`rearea` moves an open row between areas and rewrites the capability `row` values, `stats` counts,
and `release-check` gates a release. The title-substring commands in the original fix direction are
gone: stable IDs replaced the text match that had to stay byte-identical, and `close --text-file` is
replaced by editing the evidence section directly before closing. Writes are atomic (a sibling temp
file plus `os.replace`). Tests: `./scripts/roadmap selftest` builds a throwaway fixture and
exercises next/show/close/rearea/stats/release-check, including a commit-less close and the empty
queue; `ci-check` and the Docs workflow run it, and `docs-check` checks index/detail agreement,
titles, section order and Commits.

Commits: 3153852, 18e42af

## BUILD-112

**The capture check launches 256 Godots serially** - the full `ui-capture-check` on 2026-11-25 ran
85 states x 3 captures plus the negative control = 256 launches in 1100 s, while a 3-state subset
took 43 s; every launch is independent (its own sandbox and viewport). Fix:
`ui-capture-check --jobs N` (default 1, positive integer) with a `wait -n` pool across the two
determinism runs per state and the perturb run across states; per-state runs stay sequential, logs
keep their names, the differing list is sorted, and the negative control is last. Tests: `--jobs 4`
passes; every `first/<state>.png` from a `--keep` serial run matches the parallel run through
`scripts/ui-capture --compare`; record the wall time and keep the default at 1 until it passes on
the bake-off display.

## BUILD-113

**A tooling script's `--help` can run it, and an unknown flag is ignored** - `./scripts/ci-check --help`
ran the full gate and `python3 scripts/build-wiki --help` rewrote the bundle (both 2026-11-25);
`build-docs`, `docs-check` and `ui-capture-check` have no help path and generally treat an unknown
flag as a state or path. Fix: every script in the tooling-class list plus `build-wiki`,
`build-docs`, `docs-check` and `ui-capture-check` answers `-h\|--help` with its usage (shell scripts
print the header comment, Python scripts use argparse) and exits 0, and prints usage to stderr and
exits 2 on an unknown option; `ci-check` is the row above. Tests in `run_tooling_scripts`: loop the
same set, `--help` exits 0 and prints usage, `--definitely-not-an-option` exits 2.

**Implemented 2026-11-27.** `check-secrets`, `bot-token`, `git-askpass-token` (help only),
`install-rust`, `ui-capture`, `ui-capture-check`, `build-wiki`, `build-docs`, `docs-check`,
`tooling-smoke`, `dev-linker`, `export-check` and `ci-check` now answer `--help` with usage and exit
0; every listed script except the git prompt helper rejects an unknown option with exit 2.
`tooling-smoke` loops the contract.

Commits: 3153852, 18e42af, f830b0d

## BUILD-114

**One command installs it** - every install today is "download a 43 MiB tarball, extract it, find
`gpty-gui.sh`, remember where the folder is". Fix: `install.sh` (POSIX `sh`, `set -eu`, no
`bash`-isms, because the script is piped into a shell and may assume nothing beyond that) that
resolves the release (`latest` redirect, or `GPTY_VERSION`), downloads the archive and `SHA256SUMS`,
verifies the sum (`sha256sum -c --ignore-missing`), extracts to `~/.local/share/gpty/<version>/`,
symlinks `gpty` and `gpty-gui` into `~/.local/bin`, prints the PATH line and the shell profile to
add when that directory is not on it, and re-runs as an upgrade (same version = no-op, older =
replace the symlink, the old directory stays until `--prune`). Published as a release asset so
`https://github.com/godot-pty/gpty/releases/latest/download/install.sh` is always the script of the
release it installs, and mirrored at `gpty.dev/install.sh` from the Pages build; macOS installs
`~/Applications/gPTY.app` and the CLI beside it, and curl writes no `com.apple.quarantine` xattr,
which is why this path runs an unsigned build while a browser download of the same build does not.
Windows is `install.ps1` (extract to `%LOCALAPPDATA%\gpty`, user PATH entry) and is second priority:
winget is the better Windows answer and lives in v1.0. Verified by running it on a fresh container
against the last release and by installing twice (idempotence) and one version back (upgrade). Owner
decision 2026-10-25: next minor release.

## BUILD-115

**The CLI finds a GUI that a package manager installed** - `find_gui_binary` searches only the CLI's
own directory (`gui_candidates`, `daemon.rs:427`), the macOS `.app` under `/Applications` and
`~/Applications`, plus the explicit `GPTY_GUI` override. That covers the tarball (which ships both
halves side by side) and nothing else: winget, Homebrew, the AUR and `cargo install gpty` each put
the CLI and the GUI in unrelated directories, and Windows compares the literal name `gpty-gui`,
which never matches the shipped `gpty-gui.exe`, so `gpty daemon start` cannot find the GUI on
Windows at all. This is the prerequisite for every distribution channel below and for the registry
entry: an MCP client launches a CLI with no GUI beside it. Additionally,
`crates/gpty-ipc/src/transport.rs:366`'s `validate_gui_binary` requires
`meta.uid() == libc::geteuid()`, refusing `meta.uid() == 0`: setting `GPTY_GUI=/usr/bin/gpty-gui` or
pointing at a global install owned by root fails validation with "ignoring GPTY_GUI override". Fix:
add `PATH` to the candidate list (after the bundle siblings, which are the exact version that
shipped) and carry the platform's executable suffix in the names; accept root-owned binaries
(`owner == me \|\| owner == 0`) in `validate_gui_binary` while keeping the mode `0o022` non-writable
checks; `GPTY_GUI` stays the explicit override and `launchable` keeps rejecting relative,
world-writable and non-file candidates. Tests: PATH hit, sibling precedence, root-owned GUI
validation, and the suffixed name.

## BUILD-116

**The MCP entry installs without a Rust toolchain** - the entry names a `cargo` package, so an MCP
client can only start `gpty mcp` after rustup and a C compiler have built the CLI. An `mcpb` package
removes that: a bundle carrying the three platform CLIs plus a `manifest.json`
(`server.type: binary`, `mcp_config.command` per platform through `platform_overrides`), published
as a release asset and described in `server.json` with its `fileSha256` (the registry requires the
hash, and the bundle URL must contain "mcp"). Two constraints: the bundle carries the CLI only - the
desktop app still comes from the release archives, so the entry's text has to say so - and the CLI
must find a GUI installed elsewhere, which is the row above. Verification: install the bundle in a
client on a machine with no Rust toolchain and run `list-panes` against a running GUI.

## BUILD-117

**Self-contained air-gapped installation archive** - enterprises operating in defense, banking, and
secure enclaves run in air-gapped networks with no outbound internet access. The current
distribution relies on runtime downloads for certain documentation references, external update
checks, and system font discovery. Fix: add a `make-enterprise-bundle` target producing a 100%
self-contained offline tarball/zip containing bundled font fallbacks, complete offline documentation
and wiki assets, pre-compiled FFmpeg shared libraries, and build-time flags that hard-disable update
checking (`cfg_telemetry=false`, `update_checker` disabled). Tests: verify that booting the
enterprise bundle in an `unshare -n` network-isolated namespace starts cleanly, renders fonts and
documentation without network timeouts, and logs zero connection attempts.

## BUILD-118

**FFI fuzz testing** - fuzzing *through* the GDExtension boundary itself (the binary interface and
its Godot-side callers) and a continuous run on an external fuzzing service. The Rust-side targets
(grid `feed`, line parser, IPC decode, Markdown and vault code) are built in v0.7.1; this is what
that leaves.

## BUILD-119

**Distribution** - Homebrew tap, winget, and the AUR package's release-time update (promoted from
Future: launch blockers), on top of the GitHub release bundles. `install.sh` moved to v0.9.6 (owner
decision 2026-10-25); what is left here is the package managers that put `gpty` on `PATH` with no
terminal step, and both depend on the CLI finding a GUI that was installed somewhere else (also
v0.9.6). The AUR half is validated and blocked on registration: `dist/aur/PKGBUILD` carries
`pkgver=0.8.3` and the v0.8.3 tarball's SHA-256, and `makepkg --noconfirm` builds `gpty-bin 0.8.3-1`
(re-validated for v0.8.3 on 2026-11-14), but `ssh -T aur@aur.archlinux.org` still answers
`Permission denied (publickey)` (re-probed 2026-11-12) because the AUR has paused account
registration. Owner decision 2026-11-12: releases keep the recipe current and validated but do not
probe or push to the AUR, and do not report the failure, until this row resolves an account.

## BUILD-120

**Code signing** - macOS notarization + Windows Authenticode (promoted from Future:
SmartScreen/Gatekeeper warnings are launch-killers). **Decided 2026-10-25:** Windows goes through
the SignPath Foundation (free for qualifying open source) rather than a paid certificate; the
application is submitted and on hold until the project has published articles/posts it can point at
as evidence of use, so Windows signing waits on that. macOS notarization is held to the same point,
and it is not needed for the installer: a curl-downloaded build carries no `com.apple.quarantine`
xattr, so `install.sh` runs an unsigned build while a browser download of the same build is refused
on macOS 15+. Do not buy an EV certificate in the meantime: since 2024 EV no longer bypasses
SmartScreen (Microsoft's own guidance).

## BUILD-121

**Desktop-control agents are not part of the capture pipeline** - evaluated
`agent-sh/computer-use-linux` (2026-10-31) for release screenshots, UI-audit evidence and demo
recordings; every job is already covered without a privileged input path. Evidence captures are the
app's own viewport (`root.get_texture().get_image()`, `godot/tests/bench/draw_bench.gd:112`), which
needs no compositor, portal, XWayland or window targeting, and `scripts/record-demo` records an
X11/XWayland window with ffmpeg while driving it through the `gpty` CLI, so the tool's AT-SPI
selectors and Wayland window targeting solve nothing here, its screenshots arrive bounded to 1920 px
/ 2 MiB and possibly JPEG (a KDE Wayland grab is either the same X11 root image or a portal capture
cropped after the fact), and it has no video capture at all. Its real cost is `/dev/uinput` or the
RemoteDesktop portal plus `destructiveHint` click/drag/type, which would repeal `record-demo`'s
documented "never touches your keyboard, pointer, or input permissions". Reopening evidence: capture
has to work on a pure-Wayland session without XWayland - the one gap both scripts carry, and the fix
there is a native recorder (`wf-recorder`, KDE ScreenCast into ffmpeg), not an MCP - or a UI defect
proves the OS input path itself, where `xdotool` against the XWayland client
(`--display-driver x11`) is the one-probe tool.

## BUILD-122

**Agent-config linters are not a CI gate (agnix evaluated)** - ran `agent-sh/agnix` 0.60.2
(2026-10-31) over `.omp/skills`, `crates/gpty-cli/skills/gpty/SKILL.md`, `AGENTS.md` and `mcp.json`:
0 errors on every real config, and 28 of the 32 whole-repo findings are false positives on the Hugo
guide pages under `docs/content/docs/agents/` (CC-AG-002/CC-AG-019 read their `title`/`weight`
frontmatter as a Claude Code subagent that is missing `description`), plus CDX-AG-002 firing on
`id-token: write` in the licensing paragraph. The signal that survives is four rules, all satisfied
today: frontmatter shape, name equals directory, description within 1024 chars, body under 500 lines
and ~5000 tokens (`release` is the largest at 212 lines / ~4800 tokens). Learnings kept from it: (1)
AS-020 wants the description to say when to load the skill - 10 of ours say only what it does, which
matters only outside OMP, because OMP caches generated trigger descriptions in
`~/.omp/agent/skill-descriptions.db` and injects those instead of the file text; (2) `$1`-`$9` and
`$ARGUMENTS` are substituted into skill bodies by clients with skill arguments (OMP does it for
slash commands, Claude Code for skills), so `gpty-live-gui-smoke`'s `awk ... $2` would lose its
field if the skill ever leaves OMP; (3) the reusable artifact is the machine-readable rules catalog
(`knowledge-base/rules.json`, with severity, normative level, source URL and good/bad example per
rule) - the 26 Agent Skills rules were applied here from it without installing anything. Reopening
evidence: a skill ships for a client other than OMP, or a skill approaches the body budget - then
add a dependency-free `scripts/check-skills` instead of the linter.

## BUILD-123

**A review pass repeats its own verification work: the adjudications have nowhere to live** - measured
2026-11-08 on this tree: 24 slices through three lenses (a 12-13B local model, about 14 minutes of
GPU) produced 195 findings, 165 distinct, 77 passing mechanical grounding, and after hand
adjudication one new defect (the plugin output cap, queued in v0.8.11) - while about a dozen claims
died on a *guard* worth remembering (`MAX_CAPTURE_BYTES` bounds the capture buffer, `note_path`
rejects every non-`Normal` component, the audio resampler checks its sample arithmetic before
allocating, IPC pending queues prune on timeout, `validate_program` refuses a relative PATH hit).
None of it survives: the next pass pays the same hour of reading to reject the same claims, and a
model cannot be told which ground is already settled. Scheduled for v0.9.4: (1) a one-line-per-entry
JSONL ledger of *settled* claims (claim, file, symbol, verdict `open`/`fixed`/`rejected`/`accepted`, the
refuting or protecting guard, the roadmap row for an `open` or `fixed` entry, and the model plus
commit it was anchored at) checked by `scripts/check-review-ledger`: closed keys, an `open` entry's
row title must exist on a chain page, a `fixed` entry's symbol and guard token must still exist, and
`rejected` entries stay informational so an intentional refactor cannot trip it; (2) a local-only
card runner - one file and one falsifiable question per call, accept only a JSON answer whose cited
symbol and guard token exist in that file, retry once with the failure text appended, and refuse a
card whose claim hash is already settled. Not committed: raw claims, evidence prose, line numbers or
transcripts; a row stays the outcome, the ledger is the evidence a row cites, and no audit document
is added. Entries anchor to a symbol and a commit because line numbers rot - the same pass produced
a citation that `docs-check` rejects. The gate has a home beside `check-log-hygiene` in `ci-check`
and in the gate table in `docs/content/docs/agents/testing.md`; the local profile stays in use for
triage or changelogs.

## BUILD-124

**Screenshot annotation is manual, and nothing records its style** - every screenshot on a
`## Screenshots` page needs numbered boxes drawn *into* the PNG, and there is no tool: the
2026-11-24 v0.8.7 captures copied the style by sampling an existing image (2 px `#ff8080` outline,
an 80x100 box, a 20 px number) and drew it with a throwaway PIL snippet that finds its way into no
commit. The caption's `Box 1`/`Box 2` and the drawn numbers are the only link, so a recapture
silently drops or misnumbers them. Scheduled for v0.9.4:
`scripts/annotate-capture <png> <x0,y0,x1,y1>=<n> ...` applies the style as constants and draws the
numbered boxes into the PNG; a per-state sidecar `godot/tests/bench/captures/<state>.json` is the
only style source. The `ui_capture` states already name their boxes in the chain page, so the
sidecar is the natural single source.

## BUILD-125

**`draw_bench` prints one run, so a row's number is a hand-taken median** - closed.

`godot/tests/bench/draw_bench.gd` gained `BENCH_REPEAT=N` (default 1 keeps the single `grid=…
draw_us=…` line byte-for-byte). With N > 1 the static path times the four modes N times and prints
one line per mode, `mode=<idle|forced|row|overlay|draw> repeat=N min_us=… median_us=… max_us=…`,
followed by one machine-readable `bench_json=` line (`JSON.stringify` over `{repeat, grid, cells,
rows, modes:{mode:{min_us,median_us,max_us}}}`). The median is the sorted middle, an even count
averaging the middle two - the same convention as `scripts/measure-cost`'s RSS sample. The stream
modes stay single-run by design: they report frames and cadence, not a median (the header comment
says so).

Measured 2026-12-07 on the RTX 5070 Ti (90x30, `--disable-vsync`): `BENCH_REPEAT=3` printed idle
281.9/282.3/301.0, forced 1657.4/1671.7/1673.5, row 335.5/347.8/349.5, overlay 293.3/297.1/301.3,
draw 1370.7/1375.5/1391.2 (min/median/max, µs) - the 2026-11-24 ±50 µs spread is now inside the
printed statistics instead of living in shell history, and a quoted figure names its statistic.
`grep bench_json | jq -e` parses; min ≤ median ≤ max for every mode.

Docs mirrors: `CONTRIBUTING.md`'s bench command block and
`docs/content/docs/agents/gdscript-performance.md`'s harness bullet now name `BENCH_REPEAT=N` and
the statistic lines. Rows that quote `draw_us` from here on cite the median and the repeat count.

Commits: 29cba7a

## BUILD-126

**The docs-class local gate skips `check-secrets`** - the 2026-11-26 docs-class change put
workflow-YAML and docs pushes on a 4.6 s path (workflow lint, docs-check, the catalogue, the ledger,
both bundles and the cost stamp), but `check-secrets` stayed in the full/tooling section. The
required remote Secret scan catches a key on the PR, yet a docs push can pass locally and fail
remotely. Fix: run `scripts/check-secrets` in the docs branch (about a second) or state the reliance
in `testing.md`; add a fixture that plants a fake key and expects the docs path to fail.

**Implemented 2026-11-27.** The docs-class branch of `ci-check` now runs `scripts/check-secrets`
(`SELECTED=(workflows docs capabilities secrets cost)`), and `check-secrets --root DIR` scans
another work tree's index so `scripts/tooling-smoke` can plant `sk_live_…` in a fixture and require
the gate to name the rule, then pass once it is unstaged.

Commits: 5fbf5b5, 3d4b544

## BUILD-127

**The CI docs class is five copies with no drift check** - the 2026-11-26 change had to update five
copies of the docs class: the `changes` case in `.github/workflows/ci.yml`, `docs_class_path` in
`scripts/ci-check`, the class paragraph in `docs/content/docs/agents/testing.md`, and the commit and
session-wrap-up skills. The two executable lists differ only in redundant entries
(`LICENSE-EXCEPTIONS.md` is already covered by `*.md`), so a drift check is cheap. Fix:
`scripts/check-ci-classes` canonicalises the two lists (path or glob, sorted) and fails on drift;
run it from `ci-check` and the Docs workflow.

Shipped: `scripts/ci-classes.env` is the one source for `DOCS_PATTERNS`,
`TOOLING_PATTERNS` and the classifier's path lists; `scripts/ci-check` sources it and
`scripts/classify-changes` reads it, while `testing.md` and the commit/session skills
point at it instead of copying the list. The drift the row described is structurally
impossible, so no `check-ci-classes` script was added; the classifier fixtures in
`scripts/tooling-smoke` exercise the patterns.

Commits: 5fbf5b5, e376411, c7bbac7

## BUILD-128

**Four tools parse the roadmap index row** - `docs-check`, `scripts/check-capabilities`,
`scripts/render-capabilities` and `scripts/roadmap` each carry the
`| status | [ID](details/area.md#id) | **Title** |` row regex, the ID rule and the detail path; the
2026-11-26 split edited all four and the wrapper added a fifth copy of the line-length rule. Fix:
one `scripts/roadmap_lib.py` with the row parser, ID regex, detail path and wrap helper, imported by
all four; the ledger selftest parses the same fixture through it.

**Implemented 2026-11-27.** `scripts/roadmap_lib.py` owns the row parser, the ID rule,
`detail_link`, `page_names`, `areas`, `front_matter`, `COMMIT_RE`/`COMMIT_LINE`, the 768-byte cap
and the `wrap` helper; `scripts/roadmap`, `scripts/docs-check`, `scripts/check-capabilities` and
`scripts/render-capabilities` import it, and the `❌`-row labelling bug the old renderer regex
carried is gone. `scripts/tooling-smoke` compiles the module, `DOCS_PATTERNS` and the `Docs`
workflow watch it, and the ledger selftest exercises the same parser on its fixture.

Commits: 5fbf5b5, 3d4b544

## BUILD-129

**docs-check does not enforce the evidence shape it relies on** - `docs-check` proves index/detail
set equality, titles, section order and the `Commits:` line, but not a detail line over 768 bytes
(BUILD-111's 7 KB line was wrapped by a one-off script), not a `screenshots/<page>.md` no page
links, and not a chain page that has captures but no page link. A new row or screenshot page can
regress the read or the links with every gate green. Fix: a max line length for detail and
screenshot pages, a screenshot-page link/orphan check, and a selftest fixture that trips each.

**Implemented 2026-11-27.** `docs-check` reads `DOCS_ROOT` and rejects a detail or screenshot line
over 768 bytes and a screenshot page no page outside `screenshots/` links; the one real offender
(`screenshots/v0.8.md`, 779 bytes) is wrapped. `scripts/tooling-smoke`'s `docs-check evidence
fixture` builds a passing tree, then trips each rule (`line is 800 bytes (cap 768)`, `screenshot
page is not linked from any markdown page`), so a gate that stopped catching them fails the smoke.

Commits: 5fbf5b5, 3d4b544

## BUILD-130

**The ledger has no add, move or record command** - `next-id` allocates, but adding a row still
hand-places the index row at the priority position, appends the `## ID` section and wraps the body
(BUILD-111's evidence was placed and wrapped by a TEMP script); moving a row between release
sections is a manual index edit, and the original BUILD-111 `close --text-file` became "edit the
detail first". Fix: `roadmap add` (allocate, index, detail, wrap), `roadmap move <ID> <release>`
(index only; the detail stays), and `roadmap record <ID> --body-file` (replace and wrap the
evidence).

**Implemented 2026-11-27.** `roadmap add` allocates the ID, writes the `## ID` section and places
the index row (default: the working section; `--after`/`--before`, `--chain`, `--dry-run`); `move
<ID> <release>` moves an open row between sections or chains without touching the detail page;
`record --body-file [--append]` rewrites the evidence, preserving `Commits:` and refusing a retitle
or a body that carries the line itself. All three wrap at 100 columns through `roadmap_lib.wrap` and
are exercised in `roadmap selftest` on fixture copies.

Commits: 5fbf5b5, 3d4b544

## BUILD-131

**The ledger's audit is a parse, not a check** - `docs-check` proves agreement and the `Commits:`
shape and `roadmap selftest` exercises the happy path, but nothing checks that a `Commits:` hash is
reachable, that a `🚫` row states why, that a detail line is under 768 bytes, or that an ID cited in
prose exists; the selftest misses `--json`, `--dry-run`, an unknown ID and a malformed fixture. Fix:
`roadmap audit` (local; hashes, line length, ID references, dropped reason) plus those selftest
cases; `release-check --open` is the queue-view row.

**Implemented 2026-11-27.** `roadmap audit` checks every recorded hash is reachable from a ref
(skipped with a printed note on a shallow clone), no detail or screenshot line is over 768 bytes,
every ID cited in prose is a row, a 🚫/❌ row opens a reason paragraph, and each `ROADMAP.md` chain
count matches. `ci-check`'s roadmap step and the `Docs` workflow run it; the selftest trips all five
rules plus a malformed index row, and covers `--json`, `--dry-run` and an unknown ID. Measured 0.1 s
on the full ledger.

Commits: 5fbf5b5, 3d4b544

## BUILD-132

**The local gate prints its whole test log on a pass** - the 2026-11-26 full gate printed 6,567
lines (~308 KB), mostly cargo/GUT/smoke output, while a reader needs the named PASS/FAIL lines; a
failed step still needs its log. Fix: `ci-check --summary` (or `--quiet`) captures each gate's
output to a log, prints the named result and the log path, and dumps the log only for a failure;
`--verbose` keeps today's stream. The pre-push hook prints the same summary.

**Implemented 2026-11-27.** `ci-check --summary` runs each step with its output in
`/tmp/gpty-ci-check/<step>.log`, prints the named PASS/FAIL/SKIP lines and the directory, and dumps
a failing step's log; an `if`-guarded brace group keeps `FAILED` and the media/Godot caches while
letting every gate in a step report. The pre-push hook passes it (`CI_CHECK_VERBOSE=1` streams).
Measured: `--only docs` prints 13 lines instead of the gate bodies, and the full gate's 6,567-line
stream becomes one result per gate.

Commits: 5fbf5b5, 3d4b544

## BUILD-133

**A workflow push still needs a hand-built token dance** - the 2026-11-26 branch edited
`.github/workflows/*`; `bot-push` cannot push it (no `workflows` permission), the SSH push died with
SIGPIPE after the 6-minute hook, and the working path was `gh auth token` plus a temporary
`GIT_ASKPASS` and an explicit `git push https://...`. `bot-token --check` also ignores the
conventional `~/.config/gpty/gpty-bot.pem`, so `--key` was needed on every bot call. Fix:
`scripts/maintainer-push` (one command, token via askpass) and a `bot-token` default to the
conventional key path; document the two-push order.

Shipped: `scripts/bot-token` defaults to `~/.config/gpty/gpty-bot.pem` (the key it
already documented), `scripts/git-askpass-token` carries either the maintainer's
`GPTY_GIT_TOKEN_FILE` or the bot's `GPTY_BOT_TOKEN_FILE`, and `scripts/pr push` is the
one command that performs the two-push order. `scripts/bot-token --check` passes with
no environment variable set.

Commits: 5fbf5b5, c03364e, c7bbac7

## BUILD-134

**The pre-push hook treats tags and deletes as full-suite pushes** - the new-branch fallback
classifies against the merge-base with `origin/main`; a tag ref or a zero local sha has no merge
base, so the hook falls back to the full suite. Tags and branch deletes never need the app matrix.
Fix: skip refs that are not `refs/heads/*` and a zero local sha; run the docs gates (or nothing for
a delete) and say so in the hook comment.

**Implemented 2026-11-27.** `githooks/pre-push` skips non-branch refs and all-zero local shas,
keeps the merge-base and multi-ref rules, and calls `ci-check --stamped`; `CI_CHECK_BIN` is the
test seam. Fixtures prove a tag and a delete exit 0 without invoking the gate and a branch invokes
`--stamped`.

Commits: 5fbf5b5, f830b0d

## BUILD-135

**The docs CI job runs code static checks on a docs-only PR** - the `docs` job in
`.github/workflows/ci.yml` runs the FFI surface, log hygiene, theme tokens, test guards, release
versions, the MCP descriptor and the cost stamp on every PR; a docs/workflow-only diff cannot change
any of them. They are seconds, but they are code checks on an unchanged tree and blur the docs-only
promise. Fix: move them behind `needs.changes.outputs.code == 'true'` (a `static` job) or into the
code jobs; keep the docs job to docs-check, the catalogue and the bundles.

Shipped: the source checks (release versions, the MCP descriptor, FFI surface, log
hygiene, theme tokens, test guards, the cost stamp/chart) moved to a `static` job gated
`rust || godot`; `docs` keeps docs-check, the catalogue and both bundles, plus
`scripts/tooling-smoke`. PR #62 run `45921076617`'s `static` job passed in 14s, and the
docs-only close-out PR runs only `changes`, `lint-workflows`, `docs`, `commit-lint` and
`ci-gate`.

Commits: 5fbf5b5, e376411, c7bbac7

## BUILD-136

**The queue has no summary or filter view** - `ROADMAP.md` lists the chains without open counts,
`roadmap next` has no `--limit`, `--chain` or `--area`, and `release-check` fails a release without
listing its remaining rows. A reader must run `stats` or open pages to plan. Fix: generate and check
the open counts in the release-chain list from `roadmap stats`; add `next --limit/--chain/--area`
and `release-check --open`; keep the index itself one line per row.

**Implemented 2026-11-27.** `ROADMAP.md`'s release-chain list now carries each page's open count (`-
planned, 114 open`); `stats --write` writes it and `add`/`move`/`close` refresh it, so the audit
only catches a hand edit. `next` takes `--limit`, `--chain` and `--area`, and `--json` is a list;
`release-check --open` prints `N open of M row(s)` and the open rows (id and title) instead of
failing on them. The counts and the drift trip (`says 9 open`) are in `roadmap selftest`.

Commits: 5fbf5b5, 3d4b544

## BUILD-137

**`scripts/roadmap show` prints the detail page path with the index row's line number** - measured
2026-11-26 while closing the v0.9.3 rows: `show SEC-55` printed
`docs/content/docs/roadmap/details/sec.md:94` above `| ✅ | [SEC-55]...`, where 94 is the index
line on `v0.9.md` and the detail section starts at 1122. `cmd_show` takes `page, sec =
ledger.section(row)` (the detail page) and prints `rel(page.path):{row.line}`, pairing one file's
path with another file's line. Fix: print `rel(row.page.path):{row.line}` (the index row the
second line quotes) and leave the detail page path out of the header. Test: extend the `selftest`
fixture so `show TEST-1` asserts the `v0.0.md` header.

**Implemented 2026-11-27.** `show` prints `rel(row.page.path):{row.line}` above the index row it
quotes, so the header names the page its line number belongs to. The selftest computes the row's
line from the written fixture and fails if the header differs or the detail page's path is paired
with the index line.

Commits: e398461, 3d4b544

## BUILD-138

**The macOS app export is headless on Linux, so the Metal shader baker cannot run** - the
`release-build.yml` `export` job runs on `ubuntu-24.04` and calls
`godot --headless --path godot --export-release "macOS"`. Godot 4.7's shader baker is not supported
under `--headless`, and a Linux editor can bake Vulkan only; the Metal baker requires a macOS
editor, so the export host cannot produce the Metal cache at all. Godot 4.7.2 issue #123266 also
aborts a baked build on Apple Silicon when `application/min_macos_version_arm64` is below 14.00
(ours is 11.00); 14.00 works, and the export-side cache must be cleared between bakes. Fix: move
the macOS app export to a non-headless macOS job (e.g. extend `bundle-macos`), raise
`min_macos_version_arm64` to 14.00 or wait for the engine fix, clear `.godot/exported`, verify the
shader cache lands in the `.app`, re-sign after baking, and measure the graph's first-open time and
bundle size on a real Mac. Tests: a release-build dispatch carries the cache and the app opens the
graph without the compile hitch; record the numbers in the v0.9.0 budget table.

## BUILD-139

**A second `scripts/pr push` fails when its workflow commit is already on the remote** - found
2026-11-27 on PR #71: after the first split push put `f830b0d` on `build/v094-hygiene`, a later push
of `88b2104` computed the newest workflow-touching commit in `origin/main..HEAD` (`f830b0d`) and
tried to push it again with the maintainer credential; git rejected it as non-fast-forward, so the
bot push never ran. Fix: in `cmd_push`, read the remote head and skip the maintainer push when
`git merge-base --is-ancestor "$w" "$remote"`; otherwise push it as today. Add a `scripts/pr
selftest` fixture for the already-remote case (the split plan is already pure; the remote decision
is the new seam). Tests: a fixture remote containing `w` goes straight to the bot push; a remote
behind `w` still performs the maintainer push; a branch whose newest commit touches
`.github/workflows` still refuses.

**Implemented 2026-11-27.** `needs_maintainer <w> <remote>` answers the split's second half from
`git merge-base --is-ancestor`; `cmd_push` reads the remote head before the dry-run branch, fetches
the object when it is absent locally, and skips the maintainer push when the remote already carries
the workflow commit (saying why). `pr selftest` builds a bare remote and covers already-remote,
behind and empty; the dry run stays offline-capable.

Commits: 46c80ea, 3d4b544

## BUILD-140

**GUT's intermediate-state assertions race the host's frame pace** - found 2026-11-27 on PR #73 and
the three dependabot PRs: `test_scroll_hints.gd::test_a_chevron_fades_in_and_out` failed on Windows
with `[1.0] expected to be < than [1.0]` (`it arrives from transparent`, sampled after one frame
whose delta exceeded the fade),
`test_concept_graph_editor.gd::test_frame_all_eases_and_off_lands_on_the_same_transform` failed on
Windows with `the camera moved off its start` (the tween's first step landed after the single
awaited frame), and `test_wiki_pane.gd::test_a_dragged_node_keeps_its_place_across_a_build` failed
on macOS with `[683.804138183594] expected to be < than [1.0]` (the drag was placed into a live
`RigidBody3D` simulation, and the extra physics ticks before the rebuild moved the body). None of
the four PRs changed GDScript, so the assertions depended on the runner, not the code under test.

Fix: sample an arrival's start before the first frame (`UiMotion.arrive` sets it synchronously),
wait on wall time rather than a frame count before asserting an ease advanced, and settle a 3D
graph's simulation (`_settle_now`) after placing a dragged body so the physics is not a second
author of the position. Tests: the three named tests, in the full suite on Linux and `--dir unit` on
macOS.

**Corrected 2026-11-27.** The macOS value is identical on every run (`683.804138183594`, two
separate runs including the merge-queue build), so this was not the frame pace: the second live
rebuild's *source* was a fresh layout rather than the view's export on that path, and the assertion
raced the view swap. The test now asserts the handoff at its seam - `export_positions()` into the
pane's own `_build_graph_document` - which is deterministic and is the contract the test names; the
settle stays because a finished drag is the state being exported.

Commits: e08a654

## BUILD-141

**The pre-push `--stamped` gate runs the full suite on a new tree** - the clean-tree stamp is now an
outcome, never a selection input: `--stamped` with no matching stamp classifies the pushed range
(`CI_CHECK_RANGE_FROM`) exactly like a hand run, selects the docs/tooling/code class, and writes the
stamp when that run passes on a clean tree. `--classify` prints the selected step ids.

Measured on one docs-only working tree with the same caches, `CI_CHECK_FULL=1` as the control: the
classified run took 5.4 s for `workflows docs capabilities secrets cost`; the forced full suite on
the same tree took 242.8 s. The step set, not the machine, is the difference, and the full-suite arm
matches the row's original 242 s first-push observation (when the class did not apply). The
temp-repository fixture asserts a docs range excludes `tests`/`gut`/`smoke` and a code range keeps
them.

Commits: e109329, 10ee851, 59dfac4

## BUILD-142

**A docs-only PR still pays the full matrix in the merge queue** - the `changes` job's classifier is
now `scripts/ci-changes`, which prints the four bits for the event's `BASE..HEAD`; the merge-group
branch that forced every bit true is gone, so a group classifies its own diff (`base_sha..head_sha`,
the union of the group's PRs). A missing base, a diff git cannot compute, an unclassified path, or a
diff that edits the classifier inputs still prints all true, so an unknown tree runs the full matrix
rather than skipping it.

The `ci-changes` fixture covers a docs diff (all false), a Rust diff (`rust=true`, `godot=false`), a
missing base (all true), an unclassified path (all true) and a classifier edit (all true). The
classifier has run on both code-class merge groups since it landed (14 and 8 changed files, each ran
the matrix); the queue's wall time includes the required CodeQL and Secret-scan runs and varies with
runner load (PR #75 954 s, PR #76 1511 s), so the row's measure is the docs-only group's skipped-job
list, recorded when the first such group runs.

Commits: e109329, 98c8f4f, 59dfac4

## BUILD-143

**`scripts/pr` cannot print a PR's check class, so the run is read by hand** - `scripts/pr checks
[PR] [--json]` now prints the PR head, the pull_request CI run with success/skipped/failed/pending
counts and the skipped names, and the required contexts read from the live `main protection` ruleset
matched against `gh pr checks`; it exits 0 when every required check passes, 1 when one does not
(including missing) and 2 on a read failure. `pr selftest` covers a docs-class document (10 skipped,
2/2 required), a failed `ci-gate` and a pending/missing set; the commit guide, `testing.md` and the
session wrap-up skill name the command. Measured on the merged PRs: `./scripts/pr checks 75` prints
`15 jobs: 5 success, 10 skipped, 0 failed` and `required 6/6 pass`, and `./scripts/pr checks 76
--json` reports a full run with `skipped: 0`. Verified with `bash -n scripts/pr`, `./scripts/pr
selftest`, `./scripts/tooling-smoke` and the two real PRs.

Commits: 2874b45

## BUILD-144

**`ci-check --fast` runs the whole fast set when the index is empty, and the guide says to run it before staging** - `ci-check`
now prints `--fast sees an empty index and runs the whole fast set. Stage first, or let the
pre-commit hook run it.` when `--fast` has no `CI_CHECK_RANGE_FROM` and `git diff --cached` is
empty; a hand run with a staged index still takes the docs/tooling class subset, and the pre-commit
hook runs on the staged index. The commit guide's step 1 and pre-commit bullet now name the hook as
the fast gate, and `testing.md` records the empty-index case. Measured: the two pre-staging manual
runs took 22-23 s each and ran media/fmt/clippy/cost/tooling, while a staged docs range takes the
docs subset; the clean-index run prints the note and exits 0. Verified with `bash -n
scripts/ci-check`, the clean-index `--fast` note, `./scripts/tooling-smoke`, `docs-check` and
`roadmap audit`.

Commits: 2874b45, e8b8937

## BUILD-145

**The ledger CLI cannot record and close in one call, and `show` piped to `head` reports a broken pipe** - `roadmap
close <ID> --record FILE` validates the body (the title must match the index row, a `Commits:` line
is refused) and writes it before closing, using the same loader as `record`; `roadmap show` now
flushes inside its `BrokenPipeError` handler and exits 0 via `os._exit`, so a reader that closes the
pipe is a normal end instead of `roadmap: [Errno 32] Broken pipe`. `roadmap selftest` covers a
mismatched title (the row stays open), a recorded body with `Commits: unrecorded`, and a 100 KB
`show` whose reader closes after one line (exit 0, no error); the roadmap guide and skill name the
one-call form. Verified with `python3 -m py_compile scripts/roadmap`, `./scripts/roadmap selftest`,
`./scripts/ci-check --only docs`, the manual `show BUILD-141 | head -3` (exit 0, no error),
`docs-check` and `roadmap audit`.

Commits: aaf3d22

## BUILD-146

**`docs-check` reads the caller's git index, so a hook's synthetic index fails an unchanged tree** - `docs-check`
now strips every `GIT_*` variable for its `git ls-files` call, so it lists the tree's own index
instead of a calling hook's synthetic one. Reproduced with an empty `GIT_INDEX_FILE` (exit 2,
`cannot list tracked paths with git`) and with a 12-entry index (378 false missing-path/citation
problems); after the change the same unchanged tree reports `docs-check: OK`.

The docs evidence fixture names a real path in its guide (so the file list is exercised) and runs
the pass tree with an empty `GIT_INDEX_FILE`, which must still pass. Found while committing PR #80,
where a hunk-level commit's pre-commit hook blocked the docs gates with those false problems.

Commits: 8b5059c

## BUILD-147

**The fixture git-environment rule is prose-only, so the next fixture can corrupt the caller's repository** - `scripts/tooling-smoke`
puts a `git` shim first on `PATH` that execs the real git under `env -u GIT_DIR -u GIT_WORK_TREE -u
GIT_INDEX_FILE -u GIT_COMMON_DIR -u GIT_OBJECT_DIRECTORY`, so every fixture and every copied gate in
the smoke uses the tree it names, even under a pre-commit hook. The `fixture git environment` check
runs `git -C <repo> status` with an empty `GIT_INDEX_FILE` and must succeed; the redundant
`fixture_env`/`fixture_git` helpers are gone, and `testing.md` describes the shim.

The incident: PR #80's fixtures ran under a hunk-level commit's hook, the roadmap selftest wrote
`core.worktree` into the real `.git/config`, the docs fixture wrote its file list into the real
index, and `docs-check` read the synthetic index. BUILD-146 and the sanitized fixtures fixed the
symptoms; this makes the rule structural.

Commits: cd41c9e

## BUILD-148

**A diff can classify its own edit to the classifier, so marking app paths docs skips the queue matrix** - `scripts/ci-changes`
forces every bit true when the diff names `scripts/ci-classes.env`, `scripts/classify-changes` or
`scripts/ci-changes`, so a pattern or classifier edit always runs the full matrix even if the edited
patterns would mark themselves docs. The `ci-changes` fixture commits an edit to `ci-classes.env`
after the docs and Rust commits and asserts `rust=godot=node=macos=true`; the commit skill states
the rule.

The remaining trust boundary is the workflow file: `pull_request` and `merge_group` both execute the
PR's `ci.yml`, so a workflow edit can still weaken its own gate; review is the control, and
`CODEOWNERS` names the maintainer for every path.

Commits: 5fec2ae

## BUILD-149

**Each performance preset has a measured cold and warm cost** - closed. The 0.8.5 bake-off figures
are replaced with this build's numbers (2026-12-07, RTX 5070 Ti, NVIDIA 620.85.02, release build
from `./scripts/build` after every scene change in this session; each figure is the median of three
`scripts/measure-cost` launches, min-max in brackets).

Table 1 - MiB, median of 3 [min-max]:

| Preset (renderer at boot) | Cold first launch | Warm, one pane, idle |
|---|---|---|
| Quality (vulkan forward_plus) | 1227 [1220-1233] | 806 [804-813] |
| Balanced (vulkan forward_plus) | 1237 [1217-1253] | 813 [806-813] |
| Mobile, manual (vulkan mobile) | 1027 [1024-1043] | 733 [732-733] |
| Memory saver (opengl3 gl_compatibility) | 387 [386-387] | 324 [322-326] |

Supporting medians: zero-pane 813 / 813 / 733 / 324; eight-pane 805 / 811 / 732 / 339; 30k-line
scrollback delta +32 / +34 / +32 / +37; GL-warm arm 325 / 325 / 324 / 330. The renderer actually
booted is proven per arm by the run's `[renderer]` line (Quality and Balanced `vulkan
(forward_plus)`, Mobile `vulkan (mobile)`, Memory saver `opengl3 (gl_compatibility)`): a preset's
`renderer` value in a seeded `settings.json` is inert at boot - the engine reads only
`override.cfg`/flags before scripts - so the matrix drives the renderer through
`--rendering-method`, the new passthrough. Mobile costs 733 MB warm on this discrete GPU - much
closer to Forward+ than to Compatibility, unlike the 0.8.5 bake-off's 592-vs-310 gap; that is why
the Mobile item's tooltip now says so.

Table 2 - idle CPU, Forward+ default, median of three 30 s utime+stime samples (measure-cost
`--idle-cpu`):

| Seed | idle_cpu_pct [min-max] |
|---|---|
| `low_processor:false` | 0.57 [0.57-0.60] |
| `low_processor:true` | 0.67 [0.67-0.67] |
| `low_processor:false, max_fps:30` | 0.53 [0.53-0.60] |
| `low_processor:true, max_fps:30` | 0.73 [0.70-0.73] |

At this floor (~0.16 s of CPU per 30 s) the arms differ by one to three clock ticks: the cap lowers
idle CPU slightly, and low-processor mode did not lower the measured figure on this machine (the
sleep loop trades wakeup count, which this sample counts identically to work; the power claim is the
row's GUI-147 half, and these are its numbers - not invented). No focus management: a 30 FPS cap
costs the same from the setting as from focus, so the focus transition stays the unit test's job
(GUI-191).

Script changes (`scripts/measure-cost`, tooling-class): `--rendering-method M` validated and
appended to every launch except the arms that already pass `--rendering-driver` (mobile + opengl3
exits the engine); `--seed-settings JSON` validated with `python3 -m json` and written to the
sandbox's `settings.json` before the first launch; `--idle-cpu` mode (one launch, settle, 30 s of
`/proc/PID/stat` utime+stime over `CLK_TCK`); `MEASURE_KEEP_SANDBOX=1` keeps the sandbox and `stdbuf
-oL`s launches so the `[renderer]` line survives a TERM stop (Godot block-buffers stdout). Flag
validation exits 2 on bad input; `bash -n` and `scripts/tooling-smoke` pass.

Ledger: `./scripts/measure-cost --record` replaced the v0.8.8 entry (2026-12-07: idle_forward 805,
idle_opengl3 323, cold 1216) and `render-cost-chart` redrew the SVG; `--check` and
`--require-current` pass unchanged - every README figure matched, including the scrollback delta:
the default (unseeded) arm - the one the README table quotes - measures +51 MB with spread 0 over 5
samples across three re-runs, so the published number stays; the +32/+34/+32/+37 deltas in Table 1's
supporting row belong to the seeded preset arms. Surfaces updated to the table: the RendererOpt
tooltip and Mobile item tooltip (`settings_panel.gd`), the wiki Settings cost sentence (bundle
rebuilt).

Commits: 434e11a

## BUILD-150

**The SBOM names no Rust crates** - `gpty-<tag>.spdx.json` lists gPTY, Godot 4.7.2, FFmpeg 9.0.2,
DejaVu Sans Mono, Phosphor Icons and the colour schemes, and digests every shipped file, but the
largest component set in the bundle is absent: the crates linked into `gpty` and `libgpty_gdext`.
OSPS QA-02.02 asks for a bill of materials of the compiled assets, and a reader cannot tell from
today's document whether the shipped binary carries a crate that was patched last week. Fix: build
the release binaries with `cargo auditable` in `release-build.yml`'s four build jobs (a pinned
install, like the other CI downloads), which embeds the dependency graph in the executable; then
teach `scripts/bundle-sbom` to read it back from the already-staged `gpty` - the `.dep-v0` section
is a zlib blob of the same JSON `cargo metadata` prints - and emit one package per crate with
`filesAnalyzed: false` and a `pkg:cargo/<name>@<version>` purl. A lockfile-derived list was
considered and rejected: `Cargo.lock` carries dev-only and other-platform edges, so it would name
components that are not in the shipped bytes. Verified by `bundle-sbom --self-test` growing a
fixture binary with two crates and by `spdx-tools` still validating the document; acceptance is the
next release's SBOM naming the crates the binary carries, with the count matching its own `cargo
tree` set, and the provenance and SBOM attestations still verifying.

**Delivered with a different mechanism, and why.** The crates come from
`cargo tree --locked -e normal,build --target <triple>` over the four shipped
targets, unioned, rather than from a `cargo auditable` build: it is the same
compiled set, it needs no special build in four jobs and no pinned installer,
and it leaves `bundle-sbom` without an ELF/PE/Mach-O section parser - the macOS
CLI is a universal binary, so reading `.dep-v0` there would have meant three
container formats with no way to exercise them in `--self-test`. The set is
179 `cargo tree` lines, 152 unique after `cargo`'s `(*)` dedupe markers, 145
after the seven workspace crates (which are the `gpty` package). `spdx-tools`
rejected two defects the first draft had and both are now asserted in
`--self-test`: crate ids must carry the version (bitflags ships at two) and a
crate named `godot` collided with the engine package, and older manifests spell
a disjunction with slashes (`Apache-2.0/MIT`) which is normalised to `OR`
while an unreadable expression degrades to `NOASSERTION` instead of failing a
release. Validated: 151 packages, 0 `NOASSERTION` licences, `pyspdxtools -i`
exit 0.

Commits: d871af5

## BUILD-151

**The nightly's first dispatch fails at publish because its job has no checkout** - found 2026-11-29
on the first `workflow_dispatch` of `nightly.yml` (run 46221638893): gate and all six build jobs
passed, then `publish` failed in *Create the release on its first night* with `failed to run git:
fatal: not a git repository`. Cause (`missed-call-site`): the publish job deliberately runs no
project code and therefore has no checkout, while `gh release view/create/upload/edit` resolve the
repository from the working directory unless told otherwise; every one of those calls assumed a
`.git`. Fix: `GH_REPO: ${{ github.repository }}` at the job's env, so the first night creates the
release and every later night replaces its assets.

Commits: 37c7425

## BUILD-152

**`roadmap close` can record commits that never touched the row** - fixed 2026-11-29: `close` now
reads `Roadmap: <ID>` trailers only. The `-S '**<title>**'` title search is opt-in under `--force`
and is printed in the refusal (`no commit carries Roadmap: ...; the title search would record ...`)
before anything is written, so a close with neither a trailer nor `--force` refuses. A trailer still
wins whenever one exists, including next to an earlier title history. Tests: `scripts/roadmap
selftest`'s `history-force` fixture (the refusal names the candidates, `--force` records the three
title-history commits, and the DOCS-56 fixture keeps a trailer-only close to the trailer commit);
`docs-check` and `roadmap audit` pass. The rule is documented in `roadmap-workflow.md` and
`skill://gpty-roadmap-task`.

Commits: d2b814c

## BUILD-153

**A wedged Actions run reads as "ci-gate: missing" for as long as you keep polling** - fixed
2026-11-29: `pr checks` reports a run's `idle` time when every job has recorded a conclusion but the
run is still `in_progress`, and past 10 minutes prints it as wedged with `gh run cancel <id>` and
`gh run rerun <id>`; a healthy tail adds no line. `pr checks --wait` polls the same document, prints
only when the required summary or the wedged state changes, and exits 0 all pass, 1 a failed
required check or a failed job, 2 a read failure, 3 timeout. `wait` and `land` retry a transient PR
read three times and print the queue state on a final failure. Tests: `scripts/pr selftest`'s wedged
fixtures (37 minutes names the run and its recovery commands, 2 minutes does not) and the tooling
smoke; exercised live against PR #90 (`required 6/6 pass`, `--wait` in 5 s).

Commits: a0ef1ab

## BUILD-154

**The release checklist is six hand-run gates that fail one at a time** - first `release-preflight`
on v0.8.7 at a068138: 8/8 pass; against the stale bundle it printed FAIL build-docs and the tail,
exit 1; `--selftest` names a missing screenshot and a missing blog image.

Commits: a068138

## BUILD-155

**The cost ledger dates a run in UTC while the release page dates it locally** - `./scripts/measure-cost
--date` is 2026-11-29 under TZ=Etc/GMT+12; the smoke picks a zone whose local date differs and fails
a local-clock regression.

Commits: a068138

## BUILD-156

**The AUR tail and the release screenshot have no mechanical check** - a 0.8.7 capture passed the
IPC probe (app 0.8.7 = tree 0.8.7); a missing reply or a mismatch exits 7; RELEASING names
ssh://aur@aur.archlinux.org/gpty-bin.git.

Commits: a068138

## BUILD-157

**A headed pointer probe answers the clicks the headless suite cannot** - found 2026-11-29 while
closing GUI-136. A synthetic left press on a `Button` reaches its `gui_input` under `--headless`,
but never emits `pressed` because `BaseButton` needs hover to complete the release
(`docs/content/docs/agents/testing.md` records the limit). The only proof that the empty guide's
hero spawns its pane was a temporary `v088-guide-click` state added to `ui_capture.gd` and removed
after the run; the harness already has the headed press routine (`_click`,
`ui_capture.gd:1530-1562`) and `scripts/ui-capture` has no way to call it. Add a reusable probe:
`scripts/ui-capture --click <node-path> <state>` (or a committed state action) that stages the
state, sends motion/press/release, prints the resulting pane/action count, and fails when the node
is missing or the action did not fire; document it in `testing.md`. The same seam should give
`ui-capture-check` a state-level perturb target: `first-launch` currently fails with "state has no
overlay or pane to perturb", and the hero keycap is the obvious target. Tests: a state that clicks
`HeroKeycap` and asserts a terminal was spawned; `scripts/ui-capture-check first-launch` with the
target; no production code change.

## BUILD-158

**Closing several roadmap rows still takes one command and one record per row** - found 2026-11-29
while closing GUI-188, GUI-184, GUI-136, GUI-137 and GUI-138. Each `./scripts/roadmap close <ID>
--record FILE` re-reads the index and detail and flips one row; a five-row batch cost five calls and
five `/tmp` files, and a release close-out often closes more. Extend `scripts/roadmap close` to take
several IDs and a `--record-dir` (or `ID=FILE` pairs): write each detail section, flip each index
row, read each fix commit's `Roadmap:` trailer, and print one summary; keep the single-ID form. Add
the batch to the script's fixture tests (a temporary roadmap with two rows and two trailers), then
`python3 scripts/docs-check` and `./scripts/roadmap audit`.

Commits: 65fd202

## BUILD-159

**`scripts/pr prune` keeps a branch it just proved merged when another branch is checked out** - found
2026-11-29 while closing the v0.8.8 UI batch, right after PR #96 merged. `./scripts/pr prune` prints
the correct decision (`delete feat/v088-ui-widgets (merged into origin/main)`), then the delete
fails: `git branch -d` tests merge into **HEAD**, and HEAD was the other branch
(`docs/commit-uid-companions`), so the branch the script had just verified is an ancestor of
`origin/main` survives and the run ends with git's hint to `git branch -D`. Reproduction: merge a PR
through the queue, check out a second branch that **does not contain the merged tip** (one created
before the merge landed, or a sibling off an older `main`), then run `pr prune`; the merged local
branch is kept. On `main` itself, or on a branch that already descends from the merge commit, the
same command deletes it - the outcome turns on the checkout's ancestry, which is the bug: the
decision was made against `origin/main` while `-d` tests HEAD. Fix direction: since the script
already gates the decision on `git merge-base
--is-ancestor <tip> origin/main`, delete those branches with `git branch -D` (the ancestry test is
the safety, not `-d`'s HEAD test), or run the delete from a detached `origin/main` checkout, and
keep `-d` for any branch the script did not prove merged. Test: a self-test case in `scripts/pr
selftest` that creates a repo, merges a branch into `main`, checks out a second branch **whose
history predates the merge**, and expects the merged one gone and the unmerged one kept.

Commits: 865c65d

## BUILD-160

**A code PR that is already up to date with main pays the full matrix twice: PR run and queue run** - found
2026-11-29 closing PR #96. `ci.yml` runs on both `pull_request` and `merge_group`, and a check is
keyed by (context, ref, sha), so the group must satisfy `ci-gate` on the `gh-readonly-queue/...` ref
even when its tree is byte-identical to the PR head's. #96 proved that case: run 46316754033
(`windows` 22:23→22:31) and run 46318937002 (`windows` 22:39→22:49) both tested tree
`4ade353af697…`, because the PR was based on main's tip (`0bb0b01`) and the merge commit added
nothing. BUILD-142 gave a *docs-only* group the classifier's fast path; a code group still runs
`windows`, `macos`, `gut-tests`, `rust-tests` and the rest, so every up-to-date merge pays the
Windows-bound ~10-minute critical path and the queue is serialized behind it. Fix direction: in the
`changes` job on `merge_group` only, parse the PR number out of `github.ref_name`
(`gh-readonly-queue/<base>/pr-<N>-<base_sha>`, so multi-PR groups never qualify), compare the group
head's `HEAD^{tree}` with PR N's head tree (fetched, `rev-parse`d), and when they are equal **and**
PR N's `ci-gate` concluded success on that tree, emit every classifier bit `false` so the matrix
skips and `ci-gate` passes on the cheap set; `secret-scan` and CodeQL are separate workflows and
still run. Needs `permissions: {checks: read, pull-requests: read}` scoped to `changes`. Do not
shortcut on "the PR's gate passed" without the tree comparison: identical tree is what makes the
reuse sound, and a moved base or a multi-PR group must keep the full run. Test: a `ci-changes`
fixture for the equal-tree and moved-base cases (the skip must fire for the first and never for the
second), plus one queued merge observed end to end.

Commits: 14ac0e0

## BUILD-161

**After a hand force-push, no command makes the bot the last pusher again, so nobody can approve** - found
2026-11-29 repairing PR #97. `scripts/pr push` refuses to force-push by design, so a branch rebuilt
on a new base (`reset`/`rebase`, which the merge queue's own no-update-branch rule makes routine)
must be pushed by hand with the maintainer credential. The ruleset's `require_last_push_approval`
then blocks the maintainer from approving, and `pr push` cannot undo it: on an up-to-date branch it
prints "already at HEAD; no push (a new commit is what makes the bot the last pusher)". The PR is
left `BLOCKED` with `reviewRequired` and no visible cause - the author is still `app/gpty-bot`, so
it reads as a self-approval refusal - and the only working move is an undocumented empty commit
pushed by the bot. Fix direction: an explicit `pr push --reclaim` that, when the remote already
equals HEAD, pushes a same-tree child commit (`git commit-tree "$(git rev-parse HEAD^{tree})" -p
HEAD -m "chore(ci): re-push as the bot"`) as the bot so the bot is the last pusher without changing
a file, and have `pr land` print that remedy (or run it) when the PR is `BLOCKED` on
`require_last_push_approval` rather than leaving the maintainer to discover it. Test: `scripts/pr
selftest` case for "remote == HEAD, reclaim produces a same-tree child pushed as the bot, and the
tree hash is unchanged", plus a `land` case that names the remedy.

Commits: f56a76a

## BUILD-162

**CodeQL runs all four analyses on a docs-only PR, and the Rust extractor is the whole cost** - found
2026-11-29 on PR #97 (documentation only): run 46325595209 reports `Analyze (actions)` 46 s,
`Analyze (javascript-typescript)` 49 s, `Analyze (python)` 54 s, and `Analyze (rust)` **7 min 34 s**
(23:51:58→23:59:32). CodeQL's four `Analyze (…)` jobs are required contexts on `main`, and the
workflow carries no path filter on purpose - a path-filtered workflow never reports its required
context, so the ruleset would wait on a check that never starts (`codeql.yml`'s header says exactly
this). The result is ~8 minutes of Rust extraction on every changeset that has no Rust at all, and
the same for JavaScript on a Rust-only diff. Fix direction: the `ci-gate` pattern, inside
`codeql.yml`. A classifier job emits one bit per language and each matrix entry is gated on its bit:
`actions` for `.github/workflows/**`, `.github/actions/**` and `action.yml`; `js` for
`extensions/**` and `*.js|mjs|ts`; `python` for `scripts/**` and `*.py`; `rust` for `crates/**`,
`*.rs` and `Cargo.toml|lock`. The patterns belong in `scripts/ci-changes` + `ci-classes.env`, which
already own every other class (BUILD-127), not in a second YAML copy. `schedule` and
`workflow_dispatch` run all four (the weekly run is how a dormant tree picks up a new query pack),
and a `merge_group` classifies `base_sha..head_sha` as `ci.yml` does. A `codeql-gate` job (`if:
always()`, `needs: [changes, analyze]`, failing anything but `success`/`skipped`) replaces the four
`Analyze (…)` names as the required context - `scripts/check-github-settings` and ruleset `main
protection` (27405614) must move in the same change, or every PR blocks on a context that never
appears. Note the Rust extractor is buildless (`build-mode: none`) and there is no cheaper mode, so
gating is the only lever. Acceptance: a docs-only PR reports the gate in under a minute with four
skipped analyses; a `crates/**` PR runs only `Analyze (rust)`; a `.github/workflows/**` PR runs only
`Analyze (actions)`; the weekly schedule still runs all four; and a fixture proves `codeql-gate`
fails when a needed analysis fails rather than passing a skip as a success.

Commits: 9e0aa6d

## BUILD-163

**A queue group that repeats a pull request's tree still runs the Rust CodeQL extractor** - found
2026-11-29 with BUILD-160. `scripts/ci-changes` reuses a pull request's `ci-gate` when the group
head's tree is byte-identical, so `ci.yml`'s matrix skips; `codeql.yml` passes no `GROUP_REF`, so
the same tree is analysed again and the buildless Rust extractor is the whole cost (7 min 34 s on
run 46325595209). The reuse argument is identical - same tree, and the pull request's analyses
already concluded there - so a group could skip what that pull request's `codeql-gate` covered. Fix
direction: pass `GROUP_REF` in codeql.yml's `changes` job and require the pull request's
`codeql-gate` to be green on the same tree in `scripts/ci-changes --codeql`; `schedule` and a
multi-PR group keep the full run.

Commits: 240152f

## BUILD-164

**The `ci-gate` body is inline in `ci.yml`, so the macOS exception has no fixture** - found
2026-11-30 with BUILD-162, which gave the new `codeql-gate` a script and a fixture and left the
older gate as it was. `ci-gate` computes the failures with a jq one-liner over `toJSON(needs)` and
then removes `macos: abandoned|cancelled` with a `grep -v`; both the failure filter and the
exception are prose in a workflow no fixture can reach, and the exception's shape (a queued runner
GitHub abandons before a step runs) is the case a hand edit breaks silently. Fix direction: move the
body to `scripts/ci-gate`, reading the `needs` JSON and the macOS result from the environment, keep
`ci.yml`'s step a one-line call, and add `tooling-smoke` cases - every-green passes, one failure
fails, `macos: abandoned` passes, `macos: failure` fails. Add the script to `TOOLING_PATTERNS`, the
`bash -n` list and the help contract.

Commits: 4bd9b83

## BUILD-165

**`roadmap add` wraps a long title, splitting the index row it writes** - found 2026-11-30 adding
BUILD-165: a `**Title**` span longer than the 100-column wrap came back split across two lines in
`docs/content/docs/roadmap/v0.9.md`, which `./scripts/roadmap audit` then rejects as `malformed
index row`. The body wrapper and the index-row writer share one title span, so the constraint is
only discoverable after the row exists; the recovery is to revert the page and re-add with a shorter
title, and an in-place retitle is refused (`record` compares the title to the index row's, which is
the broken one). Fix direction: refuse a `--body-file` whose title span exceeds what the index row
can hold (or measure the row, not the title, and report the limit), before writing anything; the
selftest gains the long-title case.

Commits: 23f4ce5

## BUILD-166

**`lint-workflows` never reads `.github/actions`, so a composite action's pins are unguarded** - found
2026-11-30 choosing the CodeQL job shape for BUILD-162: the four jobs were written out instead of
sharing a composite action, partly because `action.yml` files sit outside the linter that enforces
the SHA-pin floor and the vendored `uses:` lines would have had no gate. `.github/actions/**` does
not exist yet, so the first one to land would be unlinted by construction; a reusable workflow is
covered only because it lives under `workflows/`. Fix direction: have `scripts/lint-workflows` read
`.github/actions/*/action.yml` too - pin every `runs.steps[].uses`, require `shell` on `run` steps,
and point a fixture at a directory (`GPTY_WORKFLOW_DIR` or a sibling `GPTY_ACTION_DIR`) that proves
an unpinned action fails.

Commits: 4597de5

## BUILD-167

**A duplicated shell function is shadowed silently, and no gate looks for one** - found 2026-11-30
adding `pr status`: `scripts/pr` carried two `checks_report` bodies, and the first (from before
BUILD-153, so without the wedge line) was dead because bash keeps the last definition. A reader got
the stale copy, `bash -n` compiles both, and `pr selftest` exercises whichever one survived. Fix
direction: `tooling-smoke` reads every `scripts/*` shell for a function defined twice
(`^[A-Za-z_][A-Za-z0-9_]*\(\)`), names the pair, and its fixture is a copied script with a
duplicated body; a `grep`-only check needs no shellcheck, which the gate does not install.

Commits: 1b25b24

## BUILD-168

**`scripts/pr` reports `merge=UNKNOWN` on an already-merged pull request** - observed 2026-11-30
testing `scripts/pr status` against a merged PR: `build_checks_doc` (`scripts/pr:307`) forwards
`$pr.mergeStateStatus` verbatim into `merge`, and GitHub returns `UNKNOWN` for `mergeStateStatus`
once a PR is merged (`state == "MERGED"`), so `scripts/pr status` prints `merge=UNKNOWN` beside
`state=MERGED`. Fix direction: when `$pr.state == "MERGED"` (or `mergedAt != null`), omit `merge=`
or normalize it to `merged` / empty in `build_checks_doc` / `checks_report`, and add a merged-PR
fixture assertion in `scripts/pr selftest`.

Commits: 6711f0b

## BUILD-169

**`ci-gate`'s needs list is prose, so a new ci.yml job can escape the gate** - found 2026-11-30 with
BUILD-164: `ci.yml` tells the maintainer to "keep this `needs` list complete when a job is added",
and that comment is the only enforcement. A job added to `ci.yml` but not to `ci-gate.needs` still
runs, can fail, and `scripts/ci-gate` prints its pass line because it never saw the job;
`lint-workflows` has no rule about the job graph, and the ci-gate fixture hands the script whatever
`RESULTS` the test writes, so a hand edit to the list is silently unchecked. Fix direction: a gate
reads `ci.yml`'s job keys, subtracts `ci-gate` itself, and fails when the `needs` list differs - in
`scripts/lint-workflows` (a rule that also rejects a `needs` name that is not a job in the same
file) or a `tooling-smoke` fixture that parses the workflow; either way the fixture is a minimal
workflow with a job missing from `needs`, proving the refusal.

Commits: d51951d

## BUILD-170

**The docs bundles are rebuilt by habit, not by the gate** - closed by BUILD-170.

What shipped: `scripts/docs-stamp` (bash) is the mechanical rebuild. The `githooks/pre-commit` hook
calls it before delegating to `ci-check --fast`: when any staged path matches `DOCS_PATTERNS` (the
one source, `scripts/ci-classes.env`; the matcher mirrors `ci-check`'s `docs_class_path`), it runs
`python3 scripts/build-docs && python3 scripts/build-wiki` and `git add`s `godot/docs.json` and
`godot/knowledge.json` into the same commit. A builder failure exits non-zero and blocks the commit;
a stage with no docs path exits 0 without touching the bundles. `scripts/docs-stamp` joined
`TOOLING_PATTERNS`, the `bash -n` list, and the `--help`/unknown-option contracts.

Tests: the tooling-smoke `docs-stamp fixture` builds a fresh repository whose index answers `git
diff --cached` against the empty tree (the first-commit case) with a fixture `git` shim stripping
`GIT_*`; a staged doc edit rebuilds both bundles, stages `godot/docs.json`, and leaves `build-docs
--check` / `build-wiki --check` green; a code-only stage invents nothing. The hook dogfooded this on
the close commit below: the ledger edit staged a `docs/content/**` path and the bundles were folded
in without a hand rebuild.

Now closed: `./scripts/ci-check --fast` passed on both commits and `./scripts/tooling-smoke` is
green (docs-stamp fixture, help, unknown-option); `build-docs --check` / `build-wiki --check` remain
the remote assertion.

Commits: 03aa493

## BUILD-171

**A close-out capture set goes stale under later UI commits and no release gate notices** - closed
with BUILD-171, choosing the row's cheaper commit-timestamp option (no display needed; `ui-capture
--compare` stays the manual pixel tool).

What shipped: `scripts/release-preflight` gained `stale_assets(version, root)`, a second
release-asset gate beside `asset_offenders`. It names every committed
`docs/static/images/vX.Y.Z_*.png` whose own last commit predates the newest commit touching
`godot/scenes/ui/`, `godot/shaders/effects/` or `godot/tests/bench/ui_capture.gd`, and any release
image with no commit at all (untracked - the 2026-12-01 shape: the v0.8.8 set landed 2026-12-01,
`3e2477b` and `bf9c2e2` changed the UI under it on 2026-12-02, and no gate noticed). The boundary is
the release's own tag (`tag_time`): while untagged every UI commit counts - the set must show the
tree about to ship - and after it later commits belong to the next release, so a shipped set is not
re-judged forever; a history read that fails is itself an offender, never a silent pass. The gate
prints `preflight: FAIL release image freshness` with each file named and joins the `N/N` total
(`total = len(gates) + 3`).

Tests: `release-preflight --selftest` (run by `scripts/tooling-smoke`) builds a git fixture in the
temp tree - stripped-`GIT_*` env per testing.md, `core.hooksPath` to an empty dir,
`commit.gpgsign=false`, `GIT_AUTHOR_DATE`/`GIT_COMMITTER_DATE` pinned so the verdict is arithmetic.
Six cases: empty set silent, image-behind-UI named, recaptured image clean, a post-tag UI commit not
staling the tagged set, an uncommitted image named, and the untagged release judged against every
commit including post-tag ones. Measured live on this tree (version 0.8.8, tagged): `PASS release
image freshness` - the naive unbounded comparison had flagged all seventeen v0.8.8 images against
the v0.8.9 work, which is exactly the false positive the tag boundary exists to refuse. GUI-199's
recapture clears the untagged 0.8.9 set.

Commits: ac9e471

## BUILD-172

**The release run, its environment approvals and its attestation audit are hand-driven** - closed
with BUILD-172.

The v0.8.8 release paid for this by hand: four throwaway /tmp watcher scripts (the first died on
heredoc quoting), and three traps - `gh run approve` exits 0 without approving (the jobs stay
`waiting`; the approval must be POSTed to `/actions/runs/<run>/pending_deployments` with integer
`environment_ids`, and `-f` sends strings and 422s), `curl` against crates.io 403s without a
User-Agent, and `gh attestation verify --format json` puts the subjects at
`.[].verificationResult.statement.subject[]` and the binding workflow ref at
`.[].verificationResult.signature.certificate.githubWorkflowRef`, not under
`.attestation.statement`.

What shipped: `scripts/release-watch` (python3), one owned script with three subcommands. `watch
--tag` resolves the tag's `release.yml` run (`gh run list --json databaseId,headBranch,...`), polls
`gh run view --json status,conclusion,jobs` through transient gh API failures (3 retries per poll,
the RELEASING.md gotcha) and prints the job table, exiting on the conclusion. `approve --run` GETs
`pending_deployments`, prints the environment list with the `gpty-release-dist` review reminder
(three approvals expected on the shared `release` environment), continues only on the operator
typing `approve` exactly, POSTs `{"environment_ids": [ints], "state": "approved", ...}` as JSON
through `--input` (never `-f`), then re-reads the endpoint and proves the approval landed. `audit
--tag` runs nine checks without network (`--skip-crates` for the offline fixture): exactly six
assets, `sha256sum -c`, LICENSE/LICENSE-EXCEPTIONS.md inside each archive, per-asset subject-digest
equality and workflow-ref binding (an empty verify output exits 0 and is a FAIL - the digest is the
proof), the SBOM predicate check, and the crates.io loop with the `gpty-release (...)` UA; one
PASS/FAIL line per check, `N/M checks pass`, exit 1 on any FAIL.

Tests: `scripts/tooling-smoke` grew two fixtures over recorded API payloads - the approve fixture's
gh stub captures the `--input` body and the check asserts every `environment_ids` entry is a JSON
number plus `state == "approved"`, the readback proof, and the refusal path (stdin `no` exits 1 and
writes no body); the audit fixture builds real archives with real sums and drives the stub through
the clean run (9/9), a mismatched subject digest (FAIL naming the asset, 8/9) and an empty
attestation list (FAIL). `release-watch` joined the python compile list, the help/unknown-option
contract and `TOOLING_PATTERNS`. RELEASING.md §9/§10 lead with the three commands and keep the
by-hand forms under their own heading. The first live consumer is the v0.8.9 release run.

Live correction (v0.8.9 release run 48163851377, same day): the audit compared
`certificate.githubWorkflowRef` against the repo-prefixed workflow string the row evidence quoted,
but GitHub puts only `refs/tags/<tag>` there and carries the binding in
`buildSignerURI`/`subjectAlternativeName` - the first live run failed three correct archives (fixed
in 7211e99; the re-run reads 13/13 checks pass against the published assets, including all four
crates.io versions). `approve` read `pending_deployments` back immediately and refused both of its
approvals while GitHub was still settling them - the POSTs had worked and the jobs were running
(fixed in c745391 with a 12 s settle retry; the first approval was proven by hand at +20 s). The
tooling-smoke stub certificate now carries the measured shape. Release tail: the AUR recipe bumped
to 0.8.9-1 and validated with makepkg (2529c29); this machine has no aur.archlinux.org key, so it is
validated, not claimed published.

Commits: b0c411f, ccd5b60

## BUILD-173

**`scripts/pr open` ends with the `gh event listen` preview boilerplate instead of the PR URL** - closed
with BUILD-173.

What shipped: `cmd_open` no longer lets `gh pr create`'s raw stdout be the script's output. Two new
pure helpers: `pr_url_from_output` (last `https://github.com/…/pull/<n>` match in a captured
payload, exit 1 when absent) and `emit_created` (prints the raw payload only under the new
`--verbose` flag, then the bare URL as the script's last line). `gh pr create` runs with `2>&1`
captured: a non-zero exit dumps the payload to stderr and dies; a zero exit without a URL does the
same. The existing-PR branch now prints `pr: #<n>` then the URL on the final line.

Tests: `scripts/pr selftest` gained the recorded-payload case - the v0.8.8 release PR's actual tail
(URL line followed by the event-subscription help boilerplate) through the helper (extraction),
through `emit_created` default (final line is exactly the URL), through `emit_created` verbose
(boilerplate present, URL still last), and the no-URL payload (refusal). `./scripts/tooling-smoke`'s
existing `pr selftest` check runs it; `bash -n scripts/pr` stays in the shell list.

Measured before: the #121/#122 output ended in gh's preview text and confirming creation needed a
separate `gh pr list` call. Measured after: the script's final line is the PR URL (selftest
assertion).

Commits: 1b84122

## BUILD-174

**Scorecard's SAST check sits at 8: a docs-only pull request uploads no SARIF on its head** - found
2026-12-03 from Security code-scanning alert #22 (`SASTID`, "14 commits out of 30 are checked with a
SAST tool"). Scorecard (ossf/scorecard `checks/raw/sast.go`) ignores direct pushes, then for each of
the last 30 default-branch commits associated with a merged pull request counts it checked only when
a `github-code-scanning` or `github-advanced-security` check run concluded `success`/`neutral` on
the pull request's **head** SHA. Reconstructed on the live window: #122, #121, #118 and #117 comply
(their `Analyze (…)` jobs uploaded); #124, #123, #120, #119, #115 and #114 do not - BUILD-162's
classifier skips all four analyses on a docs-only diff, and four `skipped` job runs are not a
code-scanning run, so those heads stay invisible. A push-to-`main` trigger cannot fix this: the
check measures head SHAs, and a merge-commit landing is never a head. Fix direction:
`scripts/ci-changes --codeql` forces `actions=true` when the optional `EVENT` env names
`pull_request` - the buildless actions scan is ~50 s and every tree has `.github/workflows`, so the
upload is real - and `codeql.yml` passes `EVENT`. Acceptance: a fixture proves a docs-only
`--codeql` diff with `EVENT=pull_request` asks for exactly the actions analysis while one without it
still asks for none; every future merged pull request lands a `CodeQL` check run (success or
neutral) on its head; alert #22 closes on a later scorecard run once the covered 30-commit window
rolls over the six already-merged docs-only PRs (a fork pull request stays non-compliant by
construction - its token cannot upload SARIF, and nothing else can answer for the head after merge).

Commits: b117b6e

## BUILD-175

**`scripts/pr push` can record the maintainer as the last pusher while printing "bot push"** - found
2026-12-04 on PR #125: after `push --reclaim` printed `pr: reclaimed: bot push 5296f32`, the ruleset
still blocked the maintainer's approval with "New changes require approval from someone other than
1nv1n because they were the last pusher". `push_bot` relied on `GIT_ASKPASS` to supply the bot
token, but git consults `credential.helper` first, and the machine's global
`credential.https://github.com.helper=!/usr/bin/gh auth git-credential` answers fill with the
maintainer's token before the askpass runs - the push authenticates as the maintainer and BUILD-161
's whole reclaim path silently fails. Fix direction: run the push as `git -c credential.helper= push
...` so the helper list is empty, the URL's bare username forces `GIT_ASKPASS`, and only the bot
token can answer. Test: `scripts/pr selftest` exercises the reclaim push through the same
`push_bot`; the acceptance signal is GitHub crediting the app as the branch pusher after a reclaim
(approval by the maintainer stops being refused).

Commits: a4b8656

## BUILD-176

**The restart's boot leg is proven by a hand-typed probe, not by the smoke** - GUI-190's end-to-end
proof ran 2026-12-07 as an ad-hoc two-process bash sequence in a `scripts/ui-sandbox`: seed
`override.cfg` into the engine user directory (not `$GPTY_TEST_USER_DIR` - the split is now a
pitfall line), launch the parent while the stored renderer is still pending, launch the child in
exactly the `_restart_command_for` Unix form with `--gpty-restart`, stop the parent, then assert the
child took the socket and its `[renderer]` line names `opengl3 (gl_compatibility)`. It needed a
mid-flight fix - Godot block-buffers stdout under a pipe, so the assertion only works after the
child's clean stop - which is exactly what should not be re-typed per release. Fix direction: extend
`scripts/smoke_pane_api.py`'s `--renderer-smoke` dispatch with `renderer_restart_boot()`: seed via
the same engine-directory path `renderer_override_launch()` already writes, spawn the child through
the exact `/bin/sh -c 'sleep 1; exec "$@"' sh <exe> --headless --gpty-restart` argv, stop the parent
with `daemon stop`, and assert both the socket take-over and the child's `[renderer]` method line
from the closed run's log. Headless works (the existing case proves the renderer override boots
there); wire it into the Linux and Windows CI steps through the existing dispatch.

Commits: 3ab7741

## BUILD-177

**A raw `git push` of an open-PR branch records the maintainer as the last pusher and blocks their approval** - measured
2026-12-08 on PR #134: the session pushed with plain `git push` twice (initial branch push and the
ledger commit) before `scripts/pr open` ran, and GitHub's rule reported "New changes require
approval from someone other than 1nv1n because they were the last pusher". `scripts/pr push
--reclaim` (the BUILD-161 remedy) unblocked it in one step, which proves the tooling is right and
the *path* is unguarded. This is the third recurrence: BUILD-161 added `--reclaim`, BUILD-175 fixed
`push_bot` answering with the maintainer's key when a host credential helper is configured; every
one of them documented "push through `scripts/pr push`" in prose the agent may never load, and
nothing mechanically refuses the raw push.

Three gaps, all measurable:
- `githooks/pre-push` gates signatures and CI but not the credential, so a raw push to a branch that has (or will have) an open PR passes every local check and still strands the approval.
- `scripts/pr open` creates the PR against whatever the remote head is, even when the remote was last written by a hand push; it never reclaims.
- The advice text is contradictory: `.agents/skills/commit/SKILL.md` line 125 offers "or git push origin HEAD with your key" as the alternative to `scripts/pr push` - exactly the wrong instruction under the last-push ruleset.

Fix direction: `scripts/pr guard-push BRANCH` (pure `guard_plan` decision + gh probe) called from
`githooks/pre-push` - refuse a raw push when the branch has an open bot PR, naming `scripts/pr
push`/`--reclaim` as the way through; `scripts/pr push` marks its own child pushes so the guard
cannot refuse the split. `scripts/pr open` runs the reclaim step when the remote head equals a
locally-untouched branch head pushed by hand. Correct the skill line. A `pr selftest` case pins the
guard plan (refuse/allow) without a remote.

Commits: 2fdaecc

## BUILD-178

**`scripts/pr open` with only `--title` dies in a `gh pr create` usage dump** - measured 2026-12-08
during the v0.8.9 wrap-up: `cmd_open` passed `--title` and no body, and non-interactive gh answers
"must provide `--title` and `--body` (or `--fill` …)" - the exit status is loud but the output ends
in help text, and the branch was pushed with no PR. Fix: when `--title` is set and `--body-file` is
not, append `--fill` too - measured: the explicit title stands and gh fills the body from the branch
commits (verified on PR #135). `--body-file` and the no-title `--fill` paths are unchanged.

Commits: 983f02a

## BUILD-179

**A release capture set can silently contain identical frames, and no gate compares them** - found
2026-12-08 re-shooting the GUI-199 release set: `v089-performance` (scrolled to V-Sync),
`v089-performance-power` (scrolled to Unfocused FPS) and `v089-performance-preview` (section top)
rendered pixel-identical at 1080p because the shipped Performance section fits the card whole and
`scroll_to` is a no-op at that height; the first recapture produced five images of which three were
the same bytes, which would have shipped as three captions describing three surfaces.
`ui-capture-check` proves determinism (two runs of one state) and locality (perturbing one changes
exactly that one); nothing proves distinct named states are distinct frames, and the class was
caught only because three PNG sizes matched and someone ran `md5sum`. This session's remedy was
re-framing the two states (1280x720 power window, 75 %/FSR preview) rather than exempting anything.
Fix direction: `scripts/ui-capture-check` gains a uniqueness leg - after the determinism and perturb
legs, `ui-capture --compare` every pair of a named set (`--unique <state>...`, and by default the
release-named states when invoked in a close-out) and fail with the offending pair named. Test: a
fixture in which two state names stage the same frame must report the duplicate pair.

Fixed 2026-12-11. `scripts/ui-capture-check` grows the uniqueness leg: after the perturb leg it
pixel-compares every pair of a named set - `--unique <state>...`, by default the release-named
`v<ver>-*` states of the staged list (14 of 115 today, so 91 pairs on a full close-out run) - and
fails naming the offending pair; an `--unique` state outside the list is refused with exit 2 before
the run spends its captures. The row's fixture is `--selftest`: a stub comparator (byte compare) and
two state names staging the same frame must report the duplicate pair, and a distinct set must pass.
It needs no display and rides `scripts/tooling-smoke` beside the pr selftest, so the control is
mechanical from this commit. Red before: `--selftest` and `--unique` were unknown options (exit 2);
the real-world before is this row's own evidence - three of five re-shot images byte-identical,
caught only by matching PNG sizes and a human `md5sum`. Green after: `--selftest` passes, and a real
display run on `settings` + the three `v089-performance*` states is green end to end - determinism,
locality, 3 distinct pairs on real frames, and the arrival refusal, 65 s for 13 captures + 3
compares. Failure mode closed: a capture set with two identical frames now fails the audit gate by
name instead of shipping as two captions over one surface.

Commits: 3db8b60

## BUILD-180

**`scripts/pr push` prints the `bot push` success line even when the underlying push failed** - closed
with BUILD-180.

Root cause: `push_bot` ended with `bot_push_stamp` - added by BUILD-177's `2fdaecc` after the `||
die "bot push failed"` guards already existed (`f56a76a`) - so the function's exit status was the
stamp's, almost always 0, and under `set -e` the callers' `|| die` context suppressed the abort
inside the function. The 2026-12-08 evidence (`/tmp/pushe2.log`, `/tmp/pushe3.log`: a pre-push gate
blocking on a cargo-deny-yanked serde, then `pr: bot push <sha>` while `git ls-remote` proved the
remote head had not moved) fell through to the stamp: both guards stayed dead and the success line -
and the `--reclaim` leg's `pr: reclaimed: ...` - printed anyway.

What shipped: `push_bot` captures the push's exit status, stamps only what the remote accepted
(`open` trusts the stamp instead of reclaiming, so a stamp on a refused push is the same lie one
step later), and returns it. The existing call-site guards and success lines come alive unchanged,
on both the bot leg and the `--reclaim` leg. The row's fix direction suggested an `ls-remote` sha
check before the success line; not shipped, decided with the maintainer 2026-12-11: `git push`
exiting 0 already proves the ref is at the pushed sha (fast-forward or up-to-date; every other
outcome exits non-zero), so a round-trip per push would re-verify what the exit code proves.

Test: the selftest's failing-push case - a PATH `git` stub (the BUILD-161 reclaim-stub pattern)
failing every push like a blocked pre-push hook, a fixture `bot-token` stub, and a `pushfail` branch
through the bot leg only (no gh, no network). It asserts a non-zero exit, the `pr: bot push failed`
refusal, no `pr: bot push <sha>` success line, and no stamp. Red before the fix ("a refused bot push
was reported as success"), green after; the full selftest and `bash -n` pass.

Failure mode now closed: a refused push can no longer produce a success claim or a stamp - the
script exits non-zero naming the refusal, and `open` reclaims on the next run instead of trusting a
phantom stamp.

Commits: f05dfda

## BUILD-181

**A docs PR pays the full matrix once its branch carries a sync merge** - found 2026-12-08 landing
#142: the first push of the docs-only retro branch classified docs and ran the docs gates in
seconds; after integrating main (merge commit `d848aa5`, repeated by `91851b0`), the next push
classified **code** and ran the full suite for 380 s - including the cargo legs - because the
changed set is the raw `<remote-tip>..HEAD` range, and a sync merge makes it include the *other
branch's* files. Worse, the same range made the gate run `cargo deny` against a lock the branch
never edited (and it went red when serde was yanked mid-landing, blocking an innocent docs push
twice).

Fixed 2026-12-11. `scripts/ci-check`'s `range_changed_paths` detects a merge commit in the push
range (`git rev-list --merges --max-count=1`) and, when the range carries one, classifies the
branch's own base-head diff - `git diff "$(git merge-base origin/main HEAD)" HEAD` - the semantics
GitHub's pull-request diff uses, so the merged-in side's files never decide the class. Both range
paths share it: the pre-push hook's `CI_CHECK_RANGE_FROM` and the branch's own `@{u}`. Without a
resolvable `origin/main` the raw range stands; a merge-free range keeps the raw range, so an
already-gated push does not re-pay on the next one. The GitHub-side classifier needed no change:
measured on #142's head (the sync merge `91851b0` itself), the `changes` job skipped every matrix
job - the defect was the local pre-push gate only. Tests: the class-selection fixture
(`scripts/tooling-smoke`, "ci-check selection fixture") grows two cases - a docs-only branch
carrying a merge of main with code changes still classifies docs, and a merge-free range after an
already-pushed code commit still classifies its own new content only. The first case fails on the
unfixed gate ("a sync merge dragged main's code into a docs range": the full 21-step suite); the
fixture passes after, `tooling-smoke` exit 0 over 119 checks. Measured on a scratch repo mirroring
#142's shape: before, `code crates/gpty-core/src/lib.rs` -> the full 21 steps; after, `docs` ->
the six docs steps, on both the `CI_CHECK_RANGE_FROM` and the `@{u}` path. Failure mode closed: a
docs push that syncs main no longer runs the cargo legs or the full suite.

Commits: a0db8d0

## BUILD-182

**`scripts/pr land --approve` waits indefinitely on a CONFLICTING PR** - found 2026-12-08 landing
#142: after #141 landed, #142 went `mergeable=CONFLICTING` (both edited `details/build.md`); the
land loop kept printing `state=OPEN queue=none` for ~40 minutes and only died on its timeout. A
queue-blocked-on-conflict state is terminal until a human integrates the branch - the loop cannot
resolve it. Fix direction: in land's wait loop, read `gh pr view --json mergeable,mergeStateStatus`
alongside the queue state and exit non-zero immediately on `CONFLICTING`, naming the state and the
integration command (`git merge origin/main` - never **Update branch**). Test: extend `scripts/pr
selftest` with a stub `gh` whose `pr view` returns CONFLICTING; land must refuse with the conflict
line.

Fixed 2026-12-11. `wait_pr` - the loop `land` and `wait` share - now reads `mergeable` and
`mergeStateStatus` alongside the queue state on every iteration: `CONFLICTING`, or `DIRTY` (the
`mergeStateStatus` value for the same state, which also catches the window where `mergeable` is
still null while GitHub computes it), exits 2 - the closed-PR code - naming the state and the
integration (`git fetch origin && git merge origin/main`, resolve, `scripts/pr push`, re-run land)
and why not GitHub's **Update branch**: the clicker becomes the last pusher and the ruleset blocks
the approval. `read_pr` grew the `mergeable` field. Tests: `scripts/pr selftest` grows the row's
stub `gh` (the BUILD-168 PATH pattern) - a CONFLICTING fixture must refuse at once with the state
and `git merge origin/main` in the refusal and no timeout line, and a MERGEABLE/BLOCKED fixture
keeps waiting, so the refusal is for conflicts only. Red before the fix ("the conflict wait ran to
the timeout instead of refusing at once" - #142's shape), green after; the null-`mergeable` `DIRTY`
probe refuses through `pr wait` too. Failure mode closed: a conflicting PR is refused at once with
the integration command instead of being polled to the timeout.

Commits: 45db0b1

## BUILD-183

**test_env lock only serialises writers: unlocked readers race set_var/remove_var** - Follow-up to
BUILD-19 (closed). BUILD-19 declared the transport EnvVar/EnvVars lock clean on the rationale that
the guard makes the test the only one touching the variable; that claim is incomplete because the
lock serialises writers only, never readers. crates/gpty-ipc/src/test_env.rs:29-34,43-52 take
`lock()` around set_var/remove_var, but tests that read the same keys run unlocked on other test
threads — default_socket_path reads GPTY_SOCKET (transport.rs:82) via
default_socket_path_is_non_empty (transport.rs:396), and IpcClient::new reads GPTY_SECRET
(client.rs:59) — while ci-check runs a default-parallelism pass (scripts/ci-check:903), so
concurrent getenv/setenv on one key is reachable. That concurrent read/write is precisely why these
functions are unsafe on Rust 2024 (on glibc remove_var rebuilds environ while getenv walks it; on
Windows setenv is documented as unsafe in multithreaded processes), and EnvVars::apply has the same
gap across its whole loop. Fix: either make the invariant real by routing every env read through the
lock (e.g. a test_env::var_os(key) helper that acquires lock()) and converting all env-reading test
modules, or correct the comment to state the actual invariant (writers serialised; concurrent
readers a known, best-effort gap) instead of claiming exclusivity.

Reproduced 2026-12-15 on docs/ocr-triage-repro: `cargo test -p gpty-ipc --lib ocr_repro_24` observed
a reader seeing a concurrent writer's value after 1.29us while the writer held test_env.lock()
(readers bypass the writer-only lock); 2s of concurrent env churn survived on glibc, the UB
consequence is non-deterministic.

Commits: 4061293, 6f100df

## BUILD-184

**Halt switch_bench on _fail and gate the final exit code** - `_fail()`
(`godot/tests/bench/switch_bench.gd:410-413`) calls `quit(1)` and returns without halting its
caller, so `_initialize` keeps going after a failed settle, arg parse or fallback. Runtime check on
Godot 4.7.2 (2026-12-15): `SWITCH_REPS=abc` printed `switch_bench: FAIL SWITCH_REPS must be a whole
number (got 'abc')`, then continued to `start sandbox`/`seeded (a11y forced on)` before the engine
quit. The original exit-code-overwrite half was NOT observed: the engine honours the first `quit()`
at the next suspension and every path from such a `_fail` site to the final `quit(0)` (`:199`)
crosses a `process_frame`/`frame_post_draw` await, so the process exits 1 (observed). What remains:
the non-halting continuation and its wasted work after a failure. Fix: set a `_failed` flag in
`_fail()` and check it after each await (or return immediately from the failure sites) so the run
stops instead of seeding/measuring further. Gate: run with `SWITCH_REPS=abc` and assert no seeding
follows the FAIL line.

Commits: a48151c, 2671427

## BUILD-185

**Gate ui_capture exit code on _fail and skip the PNG on failure** - `_fail()`
(`godot/tests/bench/ui_capture.gd:1025-1028`) calls `quit(2)` and returns control; `_run` calls
`_pin_preview`, `_pin_chrome`, `_settle`, `_wait_toasts`, `_settle_window` and `_click`'s
null-control guard without checking their outcomes. Runtime check on Godot 4.7.2 (2026-12-15): a
throwaway copy of the harness whose state table forces `_pin_preview` to fail (a `preview_motion`
entry on `first-launch`, which never opens Settings) printed `ui_capture: the preview_motion state
did not open Settings`, exited 2 and wrote no PNG. The original exit-code-overwrite half was NOT
observed: `quit(2)` takes effect at the next suspension, before `_capture`/`quit(0)` (`:1021-1026`)
is reached. What remains: the non-halting continuation inside the same frame after a failed pin,
which can stage work and perform writes before the next await. Fix: set a `_failed` flag in
`_fail()` and check it after each awaited pin/settle so staging stops immediately while exit 2 stays
honoured.

Commits: 006e633, 381d881

## BUILD-186

**Run switch_bench under -s without the A11y compile trap** - `godot --headless --path godot -s
res://tests/bench/switch_bench.gd` fails to load with `SCRIPT ERROR: Compile Error: Identifier not
found: PaneCwdStore` and `Failed to load script "res://tests/bench/switch_bench.gd" with error
"Compilation failed"` (exit 1, observed 2026-12-15). `switch_bench.gd:109` references `A11y`
statically, which compiles `godot/scenes/ui/accessibility.gd` -> `PaneBody`
(`godot/scenes/panes/pane_body.gd:262` names the `PaneCwdStore` autoload), and `-s` compiles
dependencies before autoloads exist; `ui_capture.gd:1804-1806,2068-2075` documents the same trap and
loads A11y dynamically (`load("res://scenes/ui/accessibility.gd")`). No script or workflow invokes
switch_bench (grep of `scripts/` and `.github/`), so it is broken unseen. Fix: read the autoload at
runtime (`root.get_node("A11y").force_enabled = 1`) or use the `_a11y_script()` pattern, and add a
headless compile smoke for the bench entry points. Found 2026-12-15 while reproducing BUILD-184/185.

Commits: a0165a1, 2671427, fa46d0e

## BUILD-187

**Select the gdext build script's target from the target OS, not the host** - `crates/gpty-gdext/build.rs:10`
`#[cfg(target_os = ...)]` in `build.rs` is evaluated against the **host** target (build scripts are
compiled for the build machine), not the cargo target. When cross-compiling — e.g. building the
Linux GDExtension from macOS (common in CI) — the `linux` branch is compiled out and `macos` is
emitted, stamping `@loader_path` into a Linux binary (or vice versa), so the bundled FFmpeg
libraries will not be found at runtime. Use the target information cargo provides to build scripts
instead, e.g. `std::env::var("CARGO_CFG_TARGET_OS")`, and match on its value. Verified 2026-12-15:
Build scripts compile for the host, so `#[cfg(target_os)]` at lines 10-13 selects the host OS;
cross-compiling stamps the wrong rpath (`@loader_path` into a Linux binary), breaking bundled FFmpeg
discovery at runtime. Recipe: Cross-compile gpty-gdext for x86_64-unknown-linux-gnu from macOS and
inspect the emitted binary's rpath, which will be @loader_path instead of $ORIGIN. Consequence
inferred, not reproduced.

Commits: aa3e86c, 3e12912

## BUILD-188

**Stop demo_director after _fail so the exit code is not overwritten** - in
`godot/tests/bench/demo_director.gd:947-958` `_settle_window` calls `_fail(...)` (which prints and
calls `quit(2)`, `:1001`) and then returns; `_run` awaits it at `:143` with no check, seeds
workspaces, records frames, writes the timeline and ends at `quit(0)` (`:153`), overwriting the
intended non-zero exit code for a wrongly sized window — the same class as BUILD-184
(`switch_bench._fail`) and BUILD-185 (`ui_capture._fail`). Fix: a `_failed` flag checked at the top
of `_run`/after each await, or move the size-settle failure back into `_run`. Recipe: force
`_settle_window` to fail (unreachable window size, or a throwaway copy with a failing `_fail`) and
observe the run continue to exit 0. OCR sweep 2026-12-14 (local Qwen4-35B-A3B, no backticked
identifier), triaged 2026-12-15 by direct read; consequence inferred, not reproduced. Follow-up of
closed DOCS-71.

Commits: 6fd5326, ebb0653

## BUILD-189

**Only record frame metadata after FileAccess.open succeeds** - `godot/tests/bench/demo_director.gd:351`
_capture_frame() appends to _frames_meta and increments _frame_idx unconditionally, even when
FileAccess.open returns null (f == null branch skips writing but still records metadata).
timeline.json can then reference PPM files that were never written, breaking demo-compose. Move the
metadata append and _frame_idx increment inside the `if f != null:` block (or fail loudly) so the
manifest only lists frames that actually exist. Verified 2026-12-15: Lines 356-358 append to
_frames_meta and bump _frame_idx outside the `if f != null:` block at 352, so a failed
FileAccess.open still yields a timeline entry for a PPM that was never written. Recipe: Make the
frames output directory read-only so FileAccess.open at line 351 returns null, then inspect
timeline.json for entries with no matching frame file. Consequence inferred, not reproduced.

Commits: b52741b, ebb0653

## BUILD-190

**Keep the draw_bench sync denominator in step with accumulated samples** - `godot/tests/bench/draw_bench.gd:124`
`sync_us` denominator mismatch. `sync_work_us` accumulates only for damage syncs (the `first_sync`
initial load is excluded, only the `else` branch adds to it), but the divisor is `syncs`, which
counts every sync including the initial load. This understates the reported per-sync cost. The
docstring states `sync_us` is "fetch + repaint of the syncs that found damage", so the divisor
should be `tallied` (the damage-sync count that matches the accumulation), not `syncs`. Verified
2026-12-15: sync_work_us only accumulates in the else branch (117) while the divisor at line 124 is
`syncs`, which also counts the excluded first_sync (107/112), contradicting the comment at 109-111;
`tallied` is the matching count. Recipe: Run draw_bench and compare the printed sync_us against
sync_work_us/tallied; the divisor at line 124 includes the excluded initial sync and understates the
mean. Consequence inferred, not reproduced.

Commits: ad57c39, 5a4ee95

## BUILD-191

**Reject zero BENCH_FRAMES instead of indexing an empty sample list** - `godot/tests/bench/effect_bench.gd:101`
Boundary crash: `_env_int` clamps with `maxi(0, ...)`, so `BENCH_FRAMES=0` is an accepted input. In
that case the `i >= warmup` branch never appends to `samples`, leaving `sorted` empty, and
`sorted[sorted.size() / 2]` indexes an empty PackedFloat64Array — a hard "Index out of range"
runtime error that kills the bench before `quit()` runs. Guard the empty case (or reject `frames ==
0` as invalid like `_size_from_env` does for BENCH_SIZE). Verified 2026-12-15: _env_int clamps with
maxi(0, ...) at line 119, so BENCH_FRAMES=0 is accepted; with frames=0 no sample passes `i >=
warmup` (99), leaving `samples` empty and sorted[0] at line 103 out of range. Recipe: Run
effect_bench with BENCH_FRAMES=0 and observe the index-out-of-range error at line 103 before quit().
Consequence inferred, not reproduced.

Commits: 513d55d, 42a0ff1

## BUILD-192

**Remove the duplicated BENCH_KIB paragraph from markdown_bench** - `godot/tests/bench/markdown_bench.gd:16`
The `BENCH_KIB` usage paragraph is duplicated verbatim (it already appears near the top of the
header, above the headless/display note). Keeping two copies means edits to the default sizes have
to be made twice; drop this second copy. Verified 2026-12-15: Lines 16 and 25 are verbatim
duplicates of the BENCH_KIB usage paragraph in the same header block; the second copy is redundant
and must be edited in tandem with the first. Consequence inferred, not reproduced.

Commits: 46af156, 249e11a

## BUILD-193

**Resume a long ocr-triage run instead of losing completed batches** - `scripts/ocr-triage` sends
batches sequentially, validates returned ids, retries a failed batch once at temperature 0 and then
dies (`scripts/ocr-triage:183`), while results stay in memory and the merged array is written only
at the end (`scripts/ocr-triage:188-191`). A 419-item medium/low triage at `--batch 10` is 42 calls
(~40 minutes on the local Basalt server), so one transient failure late in the run discards every
completed batch; the 2026-12-15 session carried a manual split-and-merge contingency for that
reason. Fix: checkpoint each completed batch to the output path (or add `--resume` that loads
existing results by id and skips completed items) so a crash or timeout resumes from the first
missing id, keeping the id-validation contract; extend the `scripts/tooling-smoke` fixture that
already runs `ocr-triage --help` to cover resume. Found 2026-12-15 during the OCR medium/low triage
session.

Commits: 1df3c3e, 6b60fed

## BUILD-194

**A `.gd` commit without its `.uid` sidecar passes every local gate** - found 2026-12-15 during
GUI-205. `godot --headless --path godot --import` created
`godot/tests/integration/test_workspace_switch_arrival.gd.uid`, but the commit namespace landed only
the `.gd` and reported the sidecar as Unrecorded, so the commit needed an amend. The rule is
prose-only (`skill://commit` says `.uid` files MUST be committed, and `skill://gpty-feature-wrap-up`
says every new `.gd` pairs with its `.uid`; the warning names v0.8.8 shipping one broken) and
`BUILD-159` mentions an earlier `docs/commit-uid-companions` side branch that left no script on
main. Today 338 tracked `.gd` files all have their `.gd.uid`, with one orphan
`godot/addons/gut/menu_manager.gd.uid`. Fix direction: add `scripts/check-uid-pairs` (or extend the
test-guards check) that fails an added/changed `.gd` without its `.gd.uid` and names orphan
sidecars, run it in `ci-check` fast/full and the commit hook, register it in the gate tables, and
clean or justify the orphan.

Commits: dc8e871, 16102c5

## BUILD-195

**Bug: Unhandled crash on malformed JSON files.** - fixed 2026-12-15. `check_file()` now returns
`(counts, total)` so `main()` prints the record count without re-reading and re-parsing a file it
already rejected; malformed JSON, a non-object top level and a non-list `capabilities` reach the
problem list and exit 1 instead of raising `JSONDecodeError`/`TypeError`/`KeyError`. Reproduced
before the fix: feeding a temp capability directory with `{not json` raised `JSONDecodeError` out of
`main()`. Test: `check-capabilities malformed fixture` in `scripts/tooling-smoke` runs `main()` over
malformed and non-list-shape files and asserts exit 1 with both problems named;
`./scripts/check-capabilities` still reports 132 capabilities in 4 areas.

Commits: 76a7b27

## BUILD-196

**Fail-open on git grep errors.** - fixed 2026-12-15. `scripts/check-secrets` captures `git grep`'s
exit status per rule: 0 reports hits, 1 means no match, and anything above 1 exits 2 with `git grep
failed (exit N)` while keeping git's stderr visible. Reproduced before the fix: a copy of the script
run in a non-git temp directory exited 0 (PASS) despite `git grep` failing with 128; after the fix
it exits 2 naming the failure, and the repo scan still passes. Test: `check-secrets git error
fixture` in `scripts/tooling-smoke`; the planted-key fixture still refuses a `sk_live_` token and
clean indexes pass.

Commits: 4498e5e, ad3134f

## BUILD-197

**`slug()` collapses every non-alphanumeric run into a single `-`** - fixed 2026-12-15. File SPDX
ids now append a 12-hex SHA-256 of the stage-relative path (`SPDXRef-File-<slug>-<digest>`), and
`build()` refuses to return a document whose package and file SPDXIDs are not unique. Reproduced
before the fix: `slug("payload/a-b/x") == slug("payload/a/b-x") == "payload-a-b-x"`; self-test now
stages those two colliding paths and asserts every file id is distinct. Test: `bundle-sbom
--self-test` (run as `bundle-sbom self-test` in `scripts/tooling-smoke`) passes.

Commits: 7bb1819, 14ccbbe

## BUILD-198

**The early API calls abort the whole script on any endpoint error** - fixed 2026-12-15.
`check-github-settings` fetches each endpoint separately through `fetch()`: an unavailable resource
becomes a reported `FAIL` check with its HTTP status (or `exit N` from gh) and the remaining
endpoints still run; a 404 on classic `branches/main/protection` is a failed check rather than an
immediate exit 2, and missing ruleset names likewise fail the check. Reproduced before the fix: a
fake gh returning `HTTP 404` for every endpoint aborted after `rulesets` with exit 2; after the fix
it requests all five endpoints, reports five failures including the classic-protection one, and
exits 1. Test: `check-github-settings API failure fixture` in `scripts/tooling-smoke`.

Commits: cbfd393, caf3bce

## BUILD-199

**`repo` is interpolated straight into `repos/{repo}/...` with no validation.** - fixed 2026-12-15.
`valid_repo()` requires `OWNER/REPO` and rejects `.`/`..` path segments before any `gh` call;
`--repo` and `GH_REPO` both pass through it and invalid values exit 2 naming the offending value.
Test: `check-github-settings repo validation fixture` in `scripts/tooling-smoke` fakes `gh`, tries
`owner/repo/extra`, `owner/repo?x=1` and `GH_REPO=../repo`, and asserts exit 2 with `invalid
repository` and an empty gh call log.

Commits: 71d9f79, fa2d2e6

## BUILD-200

**Windows and BSD cross-check gates only warn when a toolchain is missing** - fixed 2026-12-15. Both
missing-toolchain branches of `step_cross` now call `skip_gate` instead of `warn`, so a local run
still prints SKIP while CI records FAIL and the gate exits nonzero. Test: `ci-check cross
missing-toolchain fixture` in `scripts/tooling-smoke` copies the gate with stubbed
`media-deps`/`release-prepare`, runs `--only cross` under CI=1 (expects both FAIL lines and exit 1)
and without CI (expects both SKIPs and exit 0).

Commits: e644f6b, 9853d25

## BUILD-201

**The gpty-gdext build is the only one without --locked** - fixed 2026-12-15.
`prepare_godot_runtime` now runs `cargo build --locked -p gpty-gdext` and derives the library
destination from the `platform.arch` entry in `godot/gpty.gdextension` (linux/macos/windows platform
from `uname -s`, arch from `uname -m`), linking the platform source name (`libgpty_gdext.so`,
`libgpty_gdext.dylib`, `gpty_gdext.dll`) instead of the hardcoded Linux symlink. Test: `ci-check
gdext library fixture` in `scripts/tooling-smoke` runs the gdext step for Linux/x86_64, Darwin/arm64
and MINGW64/x86_64, asserting `--locked` in the cargo log, the expected symlink target and the
import step. The fixture also exposed `ci-check` invoking literal `godot` for import while honouring
`GODOT=<path>` elsewhere; filed as BUILD-304.

Commits: 1a3bae1, 2693519

## BUILD-202

**The ffmpeg stdin write loop is not protected against mid-stream encoder failure.** - fixed
2026-12-15. `compose_video` checks stdin explicitly (no assert stripped by `-O`), catches
`BrokenPipeError`/`OSError` on frame writes and close, waits for the encoder and returns its code
with the tidy `mp4 encode failed (exit N)` diagnostic instead of a traceback. Reproduced before the
fix: a fake stdin raising `BrokenPipeError` produced an unhandled exception; after the fix
`compose_video` returns 1 with the diagnostic. Test: `demo-compose broken pipe fixture` in
`scripts/tooling-smoke` stubs Pillow and Popen and asserts the return code and stderr text.

Commits: c4ee689, 239eb24

## BUILD-203

**Alpha is silently dropped here.** - fixed 2026-12-15. `draw_progress()` builds a 2 px RGBA strip
filled `(*ACCENT, 145)` and `alpha_composite`s it at `(0, canvas_h - 2)` instead of drawing onto the
RGBA frame before `convert("RGB")` discarded alpha. Test: `demo-compose progress alpha fixture` in
`scripts/tooling-smoke` checks the composited pixel is strictly between accent and background and
stays inside the 2 px strip (or, when Pillow is absent, that a translucent RGBA strip is
alpha_composited).

Commits: afdf63b, 8a8c175

## BUILD-204

**`check()` always calls `range_args(args, everything=True)`** - fixed 2026-12-15. `check()` now
passes `everything=True` only when neither `--since` nor `--limit` was given, so explicit ranges
bound the commits it inspects while a bare `--check` still sees all history. Reproduced before the
fix: `./scripts/fix-forensics --check --limit 1` still reported the full history scan (`401 before
2026-11-15 skipped`, `declared causes: 154/154`); after the fix the throwaway-history fixture proves
`--limit 1` passes while `--limit 2`, `--since HEAD~2` and bare `--check` find the older undeclared
fix. Test: `fix-forensics check range fixture` in `scripts/tooling-smoke`.

Commits: a3aed9e, 12bbabd

## BUILD-205

**Loop-header lines are not treated as in-loop, mis-scoring loop-body findings** - fixed 2026-12-15.
A line matching a `for`/`while` header is now marked `in_loop`, so the header's `range-in-loop` gets
the 2x score and a one-line body (`for i in n: text += "x"`) yields its `string-append` hit; the
module docstring notes that multi-line headers/continuations remain an approximation. Test:
`gdscript-audit loop fixture` in `scripts/tooling-smoke` asserts the header's `range-in-loop` has
`in_loop: true`/score 2 and the one-line body's `string-append` has score 6.

Commits: 7565987

## BUILD-206

**`functions()` matches `FUNC` on the raw line, before any comment or string handling.** - fixed
2026-12-15. `code_lines()` strips comments and blanks single-line and triple-quoted string contents
(tracking block quotes across lines), and `functions()` matches signatures/boundaries on that view;
a signature inside a docstring no longer opens a bogus function, comments do not close one, and
adjacent signatures close the previous function at `i - 1`. Test: `gdscript-audit functions fixture`
in `scripts/tooling-smoke` places a docstring `func _process(delta):`, a commented-out signature and
a string literal alongside two real functions and asserts only `real` and `second` parse at lines
0..9/10..11.

Commits: 4ddb1bc, 78cd1d4

## BUILD-207

**`bundle_version` accepts anything the binary prints that loosely matches the glob** - closed
2026-12-15: versions are strict X.Y.Z.

`bundle_version` matched `gpty [0-9]*.[0-9]*.[0-9]*` with wildcard dots and a trailing `*`, so `gpty
1.0.0/../../../../tmp/escaped-version` passed and flowed into `$ROOT/$ver`, `rm -rf` and `ln -sfn`.
Reproduced by calling the extracted function against that fake binary (rc=0). A shared
`VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+$'` now anchors both `bundle_version` and `prune_versions`.

Test: `install-cli version fixture` rejects traversal and pre-release suffix strings and accepts
`1.2.3`.

Commits: 39cb020

## BUILD-208

**The script executes an untrusted downloaded binary with no integrity check** - closed 2026-12-15:
archives verify before extraction and the version comes from metadata.

`install-cli` extracted a `.tar.gz` without checking a digest, ran `chmod +x` and `$dir/gpty
version` inside the caller's download directory, and executed the binary before any verification.
Reproduced with a fake bundle: its source binary gained +x and ran, and a tarball needed no
checksum. A `.tar.gz` now verifies against a sibling `SHA256SUMS` (or `--sha256sums FILE` /
`--sha256 HEX`) before extraction; the version is read from `VERSION` metadata or a `gpty-vX.Y.Z-*`
name; release bundles ship `VERSION`; only the installed copy is chmod-ed. OCR follow-up: docs state
the sibling checksum checks integrity, not authenticity, and point to `gh attestation verify`;
`VERSION` is trimmed and accepts a leading `v`, falling back to the name when invalid; the installed
binary must report the same `gpty X.Y.Z` version as the metadata/name before linking.

Test: `install-cli version fixture` and `install-cli integrity fixture` cover refusal without a
checksum, mismatch refusal, verified install, explicit `--sha256`/`--sha256sums`,
missing/no-entry/malformed checksum guards, invalid digest, option exclusion, directory rejection, a
mislabeled binary, a no-execute metadata read and an untouched source directory (mode 0644, never
executed in place).

Commits: 6c59e14, 7df0e37

## BUILD-209

**The macOS godot alias symlink points at a target that does not exist** - refuted 2026-12-15 while
working the batch; dropped as a false positive.

**Dropped as a false positive**, not a defect. `ensure_alias` creates the alias at
`executable.parent / "godot"` (`scripts/install-godot:94`), not at `<dest>/godot`. For the macOS
archive entry `Godot.app/Contents/MacOS/Godot` (`scripts/godot-version.json`), that is
`<dest>/Godot.app/Contents/MacOS/godot -> Godot`, a sibling of the real executable: it resolves to
`<dest>/Godot.app/Contents/MacOS/Godot`, which exists. Reproduced by importing the module and
calling `ensure_alias` on a temp `Godot.app/Contents/MacOS/Godot`: `alias.is_symlink()` true,
`alias.exists()` true, `resolve()` the executable. The Linux layout likewise resolves `godot ->
Godot_v4.7.2-stable_linux.x86_64`. No code change remains.

## BUILD-210

**The per-job needs validation guards with `isinstance(wanted, list)`** - closed 2026-12-15: ci-gate
uses the same guard.

The per-job loop rejected a non-list `needs` with a named lint error, but the `ci-gate` aggregate
called `set(needs or [])` unchecked: `needs: 5` raised TypeError and aborted the lint with a
traceback, while a mapping coerced to its key set. Reproduced with probe workflows carrying
`ci-gate.needs: 5` and `{a: 1}`. The aggregate now validates string/list values, treats absent needs
as empty, and skips the missing-jobs check when the per-job loop already reported the type error.

Test: `lint-workflows action fixtures` asserts both malformed graphs exit nonzero with `needs must
be a job name or a list of them`, no traceback, and no coerced-key missing message.

Commits: 1078616

## BUILD-211

**`die` is called here but only defined below this block.** - closed 2026-12-15: `die` is defined
before argument parsing.

`die()` sat after the post-parse `--release-dir` check, so `measure-cost --check --release-dir DIR`
printed `die: command not found` and exited 127 instead of the diagnostic with status 2. Reproduced
with that command. The function now sits above the parse loop.

Test: `measure-cost die fixture` runs that misuse, asserts exit 2, the `--release-dir` diagnostic
and no command-not-found output.

Commits: e7663aa

## BUILD-212

**sample_rss degrades /proc read failures to 0 without checking the app is alive** - closed
2026-12-15; OCR follow-up added parent-shell status propagation.

`sample_rss` used `awk ... || echo 0`, turning a dead app or unreadable `/proc/$APP_PID/status` into
a zero reading that polluted the median, README table, ledger and qualitative ratio checks.
Reproduced against a dead PID (`0 0`, rc=0) and a live PID with a failing awk read. Each sample now
checks `kill -0` and a non-empty `VmRSS` and dies with `APP_LOG` (set by `launch`). The OCR review
found the failure was still swallowed by `record ... "$(sample_rss)"` command substitution, so
`sample_rss_into VAR` now captures the sample in the parent shell and exits with its status at every
call site.

Test: `measure-cost sample_rss fixture` covers dead PID, unreadable status with the launch-log path,
parent-shell propagation via `sample_rss_into`, and a live process returning a positive median
(guarded where `/proc` is absent).

Commits: cc8b0ee, 252ab02

## BUILD-213

**Rebuilds reuse `$PREFIX` without wiping it.** - closed 2026-12-15: both build branches start
installs from an empty, validated prefix.

`make install` only overwrites files a build still produces, so stale libraries, headers and
pkgconfig from an earlier component list or VERSION survived in `$PREFIX`. Reproduced with a stubbed
build into a prefix holding `libavcodec.so.63`, `avcodec.h` and `libavcodec.pc`: all survived the
successful install. The Unix branch now removes and recreates `$PREFIX` before `make install`, and
the Windows branch does the same before copying DLLs and licenses. OCR follow-up added prefix guards
before any delete: `GPTY_MEDIA_PREFIX` must be absolute, canonicalized, not `/`, not a parent of the
repository, and must not overlap the FFmpeg `src`/`build` trees.

Test: `media-deps stale prefix fixture` asserts stale files are gone, the fresh library is present,
and relative/ancestor/overlapping prefixes are refused without deleting the repository.

Commits: ad3a0bf, bc01ad3

## BUILD-214

**The Windows DLL and license copies are unchecked; a bundle can ship without them** - closed
2026-12-15: the Windows branch counts both copies and dies when either is empty.

The vcpkg branch copied `$VCPKG_PREFIX/bin/*.dll` with an unchecked glob (a changed layout surfaced
as a bare `cp` failure) and silently copied zero license files when `share/ffmpeg/copyright`,
`LICENSE*` and `COPYING*` were absent, allowing a bundle without LGPLv3 notices. Reproduced with an
empty DLL directory (bare cp error) and with a DLL but no license (rc=0, zero licenses). OCR
follow-up made the DLL and license arrays preflight before `rm -rf "$PREFIX"`, so a failed check
leaves the existing install intact; both loops copy the validated files and fail with an
expected-layout diagnostic when either set is empty.

Test: `media-deps Windows checks fixture` covers missing DLLs, missing licenses (both preserving the
prior prefix sentinel), and a complete install whose stale files are wiped.

Commits: 1b2e943, bc01ad3

## BUILD-215

**In range mode the mirror's base commit is built from the *tip* of `$target`** - closed 2026-12-15:
the GDScript mirror uses the merge-base.

`git diff target...head` selected files against the merge-base, but `mirror_base` was `$target`, so
once main advanced past the branch point shared GDScript files were mirrored against main's newer
content instead of the base. Reproduced with a fixture repo where main changed `foo.gd` after the
branch: the mirror base commit held `main-tip` rather than `base`. Range mode now uses `git
merge-base "$target" "$head_ref"`; staged mode names HEAD; a failed merge-base lookup skips mirror
construction/review entirely.

Test: `ocr-review merge-base fixture` reads the mirror's base commit and asserts the merge-base
content `base`.

Commits: c6e3577, 41fa351

## BUILD-216

**Failure classification is too broad** - closed 2026-12-15: only genuine failure conclusions abort
`land`.

`wait_pr` treated every completed non-success merge-group run as failed, so a path-filtered
workflow's skipped run, or neutral/action_required/stale, printed `a merge-group run failed` and
aborted `land`. Reproduced with a gh stub returning a completed skipped run: `wait_pr` exited 1 on
the first poll instead of reaching the merged state. The awk filter now matches only failure,
cancelled, timed_out and startup_failure (with the GitHub conclusion enum named in the comment).

Test: `pr selftest` loops skipped, neutral, action_required and stale through the merged state and
all four failure conclusions through the refusal with their conclusion.

Commits: dfd9b2a, dea3e66

## BUILD-217

**Sandbox leak on any failure path** - closed 2026-12-16: the sandbox is cleaned on every exit and
`all` continues past failures.

`record-demo` refuses an inherited `GPTY_SANDBOX`, installs EXIT/INT/TERM traps guarded by a
`SANDBOX_OWNED` flag that run `gpty_sandbox_cleanup` only for a sandbox this process created, so a
failure after `gpty_sandbox_init` (cp, ffmpeg, demo-compose, final ls) no longer leaves the
throwaway HOME/socket behind. `all` runs each scenario as a child process of the script: the child
keeps `set -e` inside `record_one`, skips the parent's preflight via `RECORD_DEMO_CHILD=1`, a
failing scenario does not stop the remaining ones, and the parent exits 1 naming the failed
scenarios.

Test: `record-demo failure fixture` stubs the toolchain, forces a post-init failure and asserts no
`gpty-ui.*` sandbox remains; it runs `all` with failing scenarios and asserts one banner per
`ALL_SCENARIOS` entry, exit 1, no leftover sandbox, and that an inherited sandbox is preserved.

Commits: b4c64e2, 7a3827a, c26d772

## BUILD-218

**The staleness gate fails open when a git history read errors.** - closed 2026-12-16: a failed
history read is an offender.

`last_commit_ts`/`tag_time` now raise `GitReadError` on any non-zero git read (tag_time treats only
`rev-parse --verify --quiet` rc 1 with empty stderr as untagged), and `stale_assets` returns a
`cannot read the release history - the stale gate fails closed` offender instead of collapsing to
None and returning [].

Test: `release-preflight --selftest` adds a tagged-repo shim whose `--before` log exits 128, a
second pass whose image-path log fails (per-image `GitReadError`), and an unreadable `.git` tree;
all must report an offender.

Commits: 0ccc1ce, 19d14f8

## BUILD-219

**No rollback: by the time `guard_lockfile_diff()` or `check()` can fail, every manifest** - closed
2026-12-16: a failed bump restores every target.

`bump()` snapshots the bytes of every `TARGETS` file before editing. A `SystemExit` from the bump
helpers or a non-zero `check()` restores the snapshot and reports `restored the release targets
after the failed bump` before returning or re-raising, so the tree is no longer left half-bumped.

OCR follow-up extracted `rollback()`, which catches a restore `OSError` and reports the failed
restore without masking the bump exception; the fixture's cargo stub rewrites lockfiles through
python3 rather than GNU `sed -i`.

Test: `release-prepare rollback fixture` triggers both a lockfile drift guard failure and a
post-bump check failure against a stub tree and asserts all targets match their originals
byte-for-byte.

Commits: 24f3681, 57b311f

## BUILD-220

**The dependency-drift guard silently disables when its git read fails** - closed 2026-12-16: an
unreadable HEAD lockfile fails the bump.

`guard_lockfile_diff()` used `continue` when `git show HEAD:<lockfile>` failed, skipping drift
validation silently. It now fails naming the lockfile and the git error; the BUILD-219 rollback
restores the tree.

Test: `release-prepare lockfile guard fixture` runs with a git shim whose `show` exits 128 and
asserts exit 1, the `cannot read Cargo.lock from HEAD` diagnostic, and restored targets.

Commits: 74ae656, 57b311f

## BUILD-221

**--ignore-missing turns missing archives into a checksum PASS** - closed 2026-12-16: missing assets
fail the checksum check.

`release-watch audit` now runs `sha256sum -c SHA256SUMS` without `--ignore-missing`, so a truncated
download or filtered asset set fails instead of reporting PASS for the files that arrived. A missing
`sha256sum` binary is caught (`FileNotFoundError`) and recorded as a FAIL rather than raising a
traceback; the failure detail names the sha256sum `FAILED` line (the archive). RELEASING.md's manual
checksum command was aligned with the gate.

Test: `release-watch audit fixture` adds a skipped-archive download case asserting the archive in
the checksum FAIL, and a restricted PATH without `sha256sum` asserting the recorded FAIL, an 8/9
tally, and no traceback.

Commits: e236691, 0631be3, f789101

## BUILD-222

**The deployment approve path never validates the environment name** - closed 2026-12-16: approve
refuses any environment other than `release`.

Added `RELEASE_ENVIRONMENT = "release"` (the deployment environment in release.yml and
mcp-registry.yml; `gpty-release-dist` is the artifact name). `approve` checks every pending
deployment's environment name before printing the prompt or POSTing, refuses a missing name
separately, and lists every offending environment in one mismatch refusal.

Test: `release-watch approve fixture` adds `staging` and missing-name pending deployment cases
asserting refusal, no prompt, and no POST body.

Commits: 1548d58, 0631be3

## BUILD-223

**The vault is mutated before any of its content is validated** - closed 2026-12-16: validation and
note building happen before the target is touched.

`render-capabilities` validates the catalogue up front (record shape, non-empty id/statement/status
strings, duplicate ids and area names, path-safe components), builds every note in memory via
`vault_files()`, rejects non-object catalogue files, and stages the vault in a sibling directory
that swaps into place so a failure never replaces a good vault or leaves a marked partial one.
Load/build/write failures report exit-1 messages instead of tracebacks.

Test: `render-capabilities fixture` feeds a record missing `status`, a non-object file, a missing
`area` and duplicate area names against an existing generated vault and asserts exit 1, the named
diagnostic, no traceback, and the existing vault files preserved.

Commits: d1630b5, 6c3ce32

## BUILD-224

**`count()` silently tolerates any status (`totals.get(record["status"], 0)`)** - closed 2026-12-16:
unknown statuses are rejected before any output.

`validate()` rejects a status outside `STATUS_ORDER` naming the vocabulary; `count()` raises the
same explicit `RenderError` and both sort sites use `status_rank()`, so table mode prints no partial
output and vault mode writes nothing before refusing.

Test: `render-capabilities fixture` runs both `--public` and `--vault` on a `bogus` status,
asserting exit 1, the vocabulary in the message, no partial table, no traceback, and an existing
vault preserved.

Commits: 1c54706

## BUILD-225

**Catalogue fields are concatenated into filesystem paths without validation** - closed 2026-12-16:
note paths are confined to the vault.

`area`, capability `id` and `row` fields must match one safe single-segment name
(`^[A-Za-z0-9][A-Za-z0-9._-]*$`); the reserved capability id `index` is rejected, duplicate note
paths raise `RenderError`, and each resolved output path is checked with `relative_to(stage)` (no
Python 3.9-only `is_relative_to`) before writing.

Test: `render-capabilities fixture` feeds `../evil` area names, `../../evil` ids and `../../evil`
row ids and asserts exit 1, no files outside the vault, and no target directory created.

Commits: 7df434c, 6c3ce32

## BUILD-226

**The panel maximums are hard-coded constants** - closed 2026-12-16: panel axes scale from the
ledger.

`render-cost-chart` derives each panel's y-axis maximum and grid step from its series values via
`panel_scale()`/`nice_step()` (1/2/2.5/3/4/5 x 10^n over five intervals), replacing the fixed
`IDLE_MAX=800`/`COLD_MAX=1200` that the live ledger (idle 810, cold 1230) overflowed. A peak on the
top gridline bumps to the next step for label headroom, and non-numeric values are skipped in both
scale and drawing. `docs/static/images/cost-history.svg` was regenerated: idle 810 -> 1000/200,
cold 1230 -> 1250/250.

Test: `render-cost-chart panel fixture` reads the panel boxes from the module, checks a synthetic
ledger including exact-boundary peaks has every point strictly inside its panel, and checks the
live ledger opportunistically; `render-cost-chart --check --require-current` passes.

Commits: 6daaf8a, 4bb5a0d

## BUILD-227

**The window-id lookup assignment kills the script under set -e** - closed 2026-12-16: missing
python3-xlib exits 3 with a diagnostic and a failed lookup is non-fatal.

`screenshot-gpty` checks `python3 -c 'import Xlib'` up front and exits 3 naming `python3-xlib`, and
makes the WID assignment non-fatal (`|| WID=""`); the lookup stderr is captured in the sandbox and
its tail printed with the exit-4 `gpty window not found` diagnostic.

Test: `screenshot-gpty xlib fixture` stubs python3 missing Xlib (asserts exit 3 and message) and a
failing heredoc lookup (asserts exit 4, not-found message, lookup error in the output, and no leaked
sandbox).

Commits: dbecdd2, 4861404

## BUILD-228

**`check_fails` treats any nonzero exit as "correctly refused"** - closed 2026-12-17: the tooling
help contract asserts exit 2.

`scripts/tooling-smoke`'s `check_fails` now takes the expected exit code and reports `exited X,
expected Y`; the unknown-option loop requires 2 while `dev-linker --check` keeps its documented 1.
Tightening it exposed two scripts exiting 1 on an unknown option (`scripts/render-cost-chart`,
`scripts/install-cli`), both now exit 2; their parse-time failures route through exit 2 too
(`die(..., 2)` / `usage_error`) and missing `--record`/`--require` values are named.

Test: `tooling check_fails contract` extracts the helper and asserts a 127 exit fails against
expected 2 while the expected code passes; the existing `unknown option` loop enforces exit 2 for
every tooling script; `tooling usage error fixture` covers the parse-time errors.

Commits: 8155a83, 2d773eb

## BUILD-229

**Empty-array expansion under `set -u` breaks on bash < 4.4.** - closed 2026-12-17: capture launches
use the safe empty-array expansion.

`scripts/ui-capture` now expands `RENDER_FLAGS` and `EXTRA` with the `${arr[@]+"${arr[@]}"}` idiom
at every launch site and for the probe-file cleanup, so the default audit/capture path no longer
aborts on bash 3.2 (macOS's system shell) under `set -u`.

Test: `ui-capture empty flags fixture` runs the default `--audit-focus` path with a stub Godot and
asserts the launch and sandbox cleanup. (bash 3.2 is not installed on this Linux host; the defect
mechanism is the documented pre-4.4 empty-array expansion rule.)

Commits: fb50913

## BUILD-230

**The perturbed-capture loop only guards that the *perturbed* PNG exists** - closed 2026-12-17:
missing baselines are reported as capture failures.

Fixed by 4b9d176 (the perturbed leg now guards `$WORK/first/$state.png` and
`$WORK/perturbed/$state.png` together, reports `has no captured baseline/perturbed frame to
compare`, and skips the pixel-diff verdict when a frame is missing) and pinned by 3e8f234.

Test: `ui-capture-check baseline fixture` fails the determinism leg's first capture while the
perturbed capture succeeds, asserting the baseline/perturbed diagnostic and no "expected only
'settings' to change" misattribution.

Commits: 3e8f234

## BUILD-231

**Both early-return paths SKIP the uniqueness leg without setting `FAILED`** - closed 2026-12-17: a
lone explicitly named state fails the uniqueness leg.

`scripts/ui-capture-check` refuses a single explicitly named state (`only 1 named state - a pair
needs at least two`, sets `FAILED`); the `--unique` parser requires at least two states and exits 2.
A single auto-derived release-named state is reported as `SKIP only one release-named state` instead
of failing an audit run that never asked for a pair; zero named states (a subset run) still SKIP.
Missing-frame and comparison-error failures from 4b9d176 stay, and the unreachable `pairs==0`
fallback was removed.

Test: `ui-capture-check selftest` adds the single-state refusal; `ui-capture-check unique fixture`
asserts `--unique only-one --selftest` exits 2; `ui-capture-check empty array fixture` adds a
one-release-named-state `--list` run and asserts the skip and PASS.

Commits: 11e1ccb, 51f3aac

## BUILD-232

**RENDER_ARGS and UNIQUE array expansions break on bash < 4.4** - closed 2026-12-17: the default
subset run expands empty arrays safely.

`scripts/ui-capture-check` uses the `${arr[@]+"${arr[@]}"}` idiom at the capture, uniqueness-leg and
unpinned-arrival call sites and initialises the `states` array empty before copying `$@`, so the
default subset run no longer aborts on bash 3.2 under `set -u`.

Test: `ui-capture-check empty array fixture` drives the real script through a default `settings`
subset with a stub capture, covering determinism, perturb, empty uniqueness SKIP and the unpinned
negative control.

Commits: b5ad6a9

## BUILD-233

**`mktemp -d` failure is not checked.** - closed 2026-12-17: failed sandbox creation stops before
touching paths.

`scripts/ui-sandbox`'s `gpty_sandbox_init` now checks `mktemp -d`, prints a diagnostic and returns 1
without setting `GPTY_SANDBOX`; it also checks chmod/mkdir/chmod failures explicitly (the caller's
`|| missing` suppresses errexit inside the function), removes the half-created sandbox, and only
exports `GPTY_SANDBOX` after setup succeeds. `gpty_sandbox_cleanup` uses the safe empty-array
expansion for `GPTY_SANDBOX_SAVED`, so cleanup after a failed init stays safe under `set -u` on bash
3.2.

Test: `ui-sandbox mktemp failure fixture` stubs a failing `mktemp` with logging `chmod`/`mkdir` and
asserts the diagnostic, `rc=1`, unset `GPTY_SANDBOX` and no `chmod`/`mkdir` call; it also covers
cleanup after failed init and a failing `chmod` that removes the sandbox.

Commits: fe717c1, 6d5ee06

## BUILD-234

**`scripts/accessibility-probe`: 7 verified sweep findings (5 medium, 2 low)** - closed 2026-12-17:
all seven members fixed.

- `flock` on a lock in a private per-user directory (0700, owned by this uid) under the caller's runtime dir serializes the session-wide `org.a11y.Status.IsEnabled` read/set/restore window; the wait is bounded by `PROBE_TIMEOUT` and a held lock exits 3 with a diagnostic.
- The registry application node is matched case-insensitively with an `A11Y_APP_NAME` override (empty treated as unset, default `gpty`).
- `GetRoleName` is tried once and its refusal cached, so 4.7.2 pays one roundtrip instead of one per node.
- REQUIRED names and the marker match per node name through `missing_names()` (no joined string); `marker-in-text` and `marker-in-value` are separate report fields.
- `scripts/ui-sandbox` is checked readable before sourcing; an explicit non-executable `GPTY_CLI` is a prerequisite failure, not a silent fallback.

Test: `accessibility-probe findings fixture` covers mixed-case app name, one GetRoleName call in
no-roles mode, separated marker fields, non-executable `GPTY_CLI` exit 3, missing ui-sandbox exit 3,
two concurrent probes never interleaving `IsEnabled`, and a held-lock timeout; `accessibility-probe
polling fixture` asserts the separated fields.

Commits: 88bbc0f, a4731b6

## BUILD-235

**`scripts/audit-probes.py`: 5 verified sweep findings (3 medium, 2 low)** - closed 2026-12-17: all
five members fixed.

- `pane_b` is shell-quoted with `shlex.quote` in the injected command.
- The Shape 1 answer list is `pipelined_answers` (no list-to-dict rebinding); Shape 2 checks `thread.is_alive()` after `join(timeout=40)` and fails on any live thread before reading the shared answers/failures.
- Dropped the unused `READY_TIMEOUT_S` import; `PROBES` is typed with `Callable[[], None]`.

Test: `audit-probes findings fixture` drives a pane id containing shell metacharacters through the
two-pane probe and proves an alive request thread fails with the liveness message.

Commits: 5051101, 1f0f0d5

## BUILD-236

**`scripts/backfill-cost-history`: 5 verified sweep findings (3 medium, 2 low)** - closed
2026-12-17: all five members fixed.

- A `render-cost-chart --record` failure is reported against its version (`recording/rendering failed - the ledger may already hold it`) and the remaining releases continue.
- Archive discovery uses the same `gpty-v*`/`godopty-v*` prefix as directories; a corrupt archive is warned and skipped, an archive with no `.pck` is named and skipped instead of falling back to `dirname` of an empty find, and the `.pck` pick is deterministic (sorted).
- The ledger reader catches missing/malformed ledgers and exits 2 with a message; `--help` derives from the leading comment block.

Test: `backfill archive fixture` covers the help body leak, missing-ledger exit 2, a broad archive
prefix ignored, corrupt and no-`.pck` archives refused; `backfill record failure fixture` proves the
next release is still recorded after a record failure.

Commits: fb7ca7d, b4e122b

## BUILD-237

**`scripts/bot-token`: 3 verified sweep findings (1 medium, 2 low)** - closed 2026-12-17: all three
members fixed.

- Installation lookup inspects curl/HTTP status: 200 validates the installation id, 404 reports not installed, and other HTTP codes or transport failures report that failure with a truncated body detail instead of claiming the app is not installed.
- `--help` derives from the leading comment block (no `set -euo pipefail` leak) and documents exit codes; the tools the script uses (`curl jq openssl date mktemp tr awk rm dirname`) are prerequisite-checked up front with exit 3 naming the missing tool.

Test: `bot-token fixture` stubs curl/openssl and covers the help leak, empty-PATH missing curl exit
3, 404 vs 500/network/200 outcomes, and a 200 response without a valid installation id. Remaining
app/token API diagnostics are filed as BUILD-315.

Commits: 34a0641, 0f6152f

## BUILD-238

**`scripts/build`: 1 verified sweep finding (1 medium, 0 low)** - closed 2026-12-17: the staged
library path is unique per build.

`scripts/build` stages the gdext library with `mktemp "$LIB_DST.XXXXXX"` beside the destination,
cleans the staging file on `cp`/`chmod`/install failure, and renames it into place via
`install_atomic`; the fixed `$LIB_DST.new` path that concurrent builds raced on is gone. The
EXIT/INT/TERM cleanup trap is installed before the library step and removes `LIB_STAGE`, so an
interrupt between mktemp and rename leaves no staged file.

Test: `build library staging fixture` runs two builds with a logging `cp` stub and asserts distinct
staging paths and no leftover staging file, then sends SIGTERM during a slow library copy and
asserts no staging file survives.

Commits: ec14a58, 84358b5

## BUILD-239

**`scripts/build-docs`: 11 verified sweep findings (5 medium, 6 low)** - closed 2026-12-17: all
eleven members fixed.

- Badge block removal balances nested `<div>` tags; an empty `transform()` fails; CommonMark backtick runs define inline code spans in linear time.
- Reads are capped at `MAX_DOC_BYTES` before decoding and `read_bundle()` is capped at `MAX_BUNDLE_BYTES + 1`; `read()`/`exists()` check realpath containment so a symlink cannot leave the repository; only same-repo `blob/main/` URLs resolve.
- Duplicate headings map GitHub `-1`, `-2`, ... suffixes; fragments are percent-decoded; the crawl uses `deque`.
- Writes use `fchmod` before data, flush/fsync, verify the written bytes, close the temp fd on a write error, and route I/O errors through `fail()`; `read_bundle()` reports missing/unreadable `godot/docs.json` without a traceback.

Test: `build-docs fixture` covers nested badges, a double-backtick code span around a bundled link,
duplicate/encoded anchors, main-vs-dev blobs, empty transforms, oversize reads, symlink escape,
unreadable README/docs.json and corrupt-write detection.

Commits: 3fdfbf5, 7c564a0

## BUILD-240

**`scripts/build-wiki`: 3 verified sweep findings (1 medium, 2 low)** - closed 2026-12-17: vault
symlinks are refused, depth is enforced, and the encoded bundle is capped.

- Symlink escape (medium/security): `collect()` rejects any visible symlink entry (`entry.is_symlink()`) before stat/walk and uses `is_dir`/`is_file` with `follow_symlinks=False`, materializing `os.scandir` inside its context manager. Reproduced before: `leak.md -> /etc/hostname` was packed into `godot/knowledge.json` with exit 0; now fails `symlinks are not allowed in the vault`.
- Depth (low/maintainability): `walk()` calls `fail()` naming the path when directory depth exceeds `MAX_DEPTH` instead of returning silently. Reproduced before: a note 17 levels deep exited 0 and was absent; now fails `nesting exceeds 16 levels`.
- Bundle cap (low/bug): `MAX_BUNDLE_BYTES` is checked on `len(encoded)` in `payload()` (the JSON that ships), not the raw note text sum. Reproduced before: 16 MiB of quotes passed the raw check while the written bundle was 33,555,359 bytes; now fails `encoded bundle ... over the 33554432 byte bundle cap`.

Test: tooling-smoke `build-wiki fixture` builds a plain vault and checks the symlink, depth and
encoded-cap refusals; `build-wiki --check` on the repo stays OK (52 notes).

Commits: da39875

## BUILD-241

**`scripts/bundle-media`: 3 verified sweep findings (3 medium, 0 low)** - closed 2026-12-17: rpath
and Linux-path checks fail loudly; temp cleanup already fixed.

- `install_name_tool -add_rpath` failure swallowing (medium/bug): `macos_libs()` asks `otool -l` for an existing `path @loader_path` rpath and only adds it when absent; the `2>/dev/null || true` is gone, so a failing add aborts under `set -e`.
- Temp-directory leak (medium/bug): already fixed on dev by e28fff6 (`MACOS_ZIP_WORK`/`MACOS_ZIP_NEW` globals consumed by `cleanup_macos_zip`, cleared after cleanup); `bundle-media zip fixture` asserts TMPDIR is empty after success and failure.
- Linux path (medium/bug): `bundle_linux()` copies each libav*/libsw* match with a `[ -e ] || [ -L ]` guard and dies with `no libav*.so* libraries` / `no libsw*.so* libraries` when a glob matched nothing; the extension loop counts validated `libgpty_gdext.*.so` files and dies `no GDExtension library found` when none is present instead of skipping the ldd check.

Test: `bundle-media deps fixture` covers existing-rpath skip and `-add_rpath`/`-change` failures;
new `bundle-media linux fixture` covers the copy plus symlink, empty-lib refusal and
missing-extension refusal.

Commits: 87faef4

## BUILD-242

**`scripts/bundle-sbom`: 6 verified sweep findings (5 medium, 1 low)** - closed 2026-12-17: licence
expressions are parsed, workspace filtering is exact, and payload/duplicates are checked.

- `spdx_expression()` now tokenizes parentheses/operators and parses the SPDX grammar (operands joined by AND/OR, optional WITH exception, balanced parens, 64-token cap) instead of accepting any word-like token; `Public Domain`, `MIT AND AND Apache-2.0` and unbalanced parens downgrade to NOASSERTION while `(MIT OR Apache-2.0) AND BSD-3-Clause` and `GPL-2.0+ WITH Classpath-exception-2.0` survive.
- Workspace crates are skipped by exact package names read from `crates/*/Cargo.toml` (tomllib) instead of `name.startswith("gpty")`; a third-party `gpty-sys` stays in the BOM.
- Duplicate `(name, version)` lines must agree; conflicting licences fail instead of overwriting the first decision.
- `payload/` must contain at least one real non-symlink file and no symlinked directory (rglob misses symlinked dirs and empty-dir trees would otherwise pass).
- The self-test asserts combined package+file SPDXID uniqueness and covers third-party gpty-prefixed crates, invalid/valid licence expressions, conflicting duplicates, empty payload directories and symlinked payload directories.
- `godot_version()` and `ffmpeg_version()` are read once into locals per document instead of three times each.

Test: `./scripts/bundle-sbom --self-test` (run by tooling-smoke) passes all cases above.

Commits: 040a9a0

## BUILD-243

**`scripts/check-conflict-markers`: 5 verified sweep findings (3 medium, 2 low)** - closed
2026-12-17: the gate scans untracked files once, decodes strictly, and scopes the escape marker.

- `tracked_files()` now lists `git ls-files -z --cached --others --exclude-standard`, covering staged-new and untracked non-ignored files; non-UTF-8 paths use `os.fsdecode()` and are rendered byte-safe (`os.fsencode().decode("utf-8", "backslashreplace")`) so reporting cannot raise UnicodeEncodeError; git failure exits 2 with a message.
- Each path is read once: the binary skip comes from the NUL check in the same bytes, directories/symlinks are skipped, and undecodable text files are reported as `not valid UTF-8` problems rather than decoded with U+FFFD.
- `conflict-marker-ok:` is honored only as a leading token (optionally after a comment prefix) on the line above, or inside a comment on the marker line; a prose mention or string no longer waives a marker.
- `violations()` returns a list from text with file I/O hoisted out.

Test: tooling-smoke `check-conflict-markers fixture` covers clean, tracked marker, leading vs prose
escape, inline comment marker, untracked marker, ignored file, Latin-1 refusal and non-UTF-8
filename; the gate paragraph in `docs/content/docs/agents/testing.md` updated and `godot/docs.json`
rebuilt.

Commits: 0a8d558

## BUILD-244

**`scripts/check-ffi-surface`: 8 verified sweep findings (5 medium, 3 low)** - closed 2026-12-17:
the Rust/GDScript lexers and export-surface checks are explicit and selftested.

- `strip_rust_code()` blanks comments (nested block), ordinary/raw/byte strings and char literals while preserving offsets before locating `#[godot_api]`/`#[func]`; impl blocks are bounded by their matching brace so a stray `#[func]` after a block is reported outside one.
- `surface_from_sources()` reports duplicate `#[func]` names per class across primary/secondary blocks and files with both arities instead of overwriting.
- `gdscript_handles()` detects `:=`, typed `var name: Type =`, untyped `var` and line-start assignment forms for `.new()`, `ClassDB.instantiate()` and `_terminal`/`get_terminal_for_ffi()`, escaping the class name.
- `strip_gdscript_comments()` skips single/double/triple-quoted strings so `#` inside a value cannot truncate a line carrying a real call.
- GDScript `.rs` sources, the README and `ipc_handlers.gd` are read once; missing/unreadable files become reported problems with exit 1 instead of tracebacks.
- Rust method signatures parse lifetimes/char literals (`balanced_args`/`split_args` rust mode), `FN_RE` tolerates generics, and receivers match `&'a mut self`/`self: &Self` via `RECEIVER_RE`.
- `--selftest` grew from 6 to 27 checks covering split/balanced walkers (including lifetimes), Rust stripping, impl blocks, arities/duplicates/stray, handle forms, triple-string comments, doc and refusal checks; tooling-smoke adds a missing-README case.

Test: `./scripts/check-ffi-surface --selftest` (27 checks), repo run (132 calls, 117 prose names),
tooling-smoke `check-ffi-surface refusal fixture` with nonexistent `GPTY_GEXT_README`.

Commits: 3f9ba3f

## BUILD-245

**`scripts/check-github-settings`: 4 verified sweep findings (2 medium, 2 low)** - closed
2026-12-17: payload shapes are validated, the reviewer default handled, and the pull-request policy
helper shared.

- Ruleset listing entries are validated as objects with a string `name` and integer `id`; malformed entries produce `FAIL rulesets: entries carry a string name and integer id` instead of unguarded indexing or silent omission.
- Blank `GPTY_RELEASE_REVIEWER` falls back to `1nv1n`; an explicit empty `--reviewer` exits 2 before API calls.
- The main and release pull-request expectations moved into `check_pull_request_policy(prefix, pr)` with identical check labels.
- Already fixed on dev before this batch: unguarded `item["name"]`/`item["id"]` indexing and non-object payload reporting landed in 7e7ce90/1c11ac3, and the reviewer `.get(...).get("login")` None crash was replaced by `field()`/string filtering in 7e7ce90.

Test: tooling-smoke `check-github-settings payload fixture` covers malformed ruleset entries,
blank-env fallback, and empty `--reviewer` exit 2; API failure and repo validation fixtures stay
green.

Commits: 7669654

## BUILD-246

**`scripts/check-log-hygiene`: 7 verified sweep findings (3 medium, 4 low)** - closed 2026-12-17:
the Rust lexer handles literals/comments, marker scope is tightened, and a selftest is added.

- `strip_comments()`/`comments_only()`/`balanced_call()` understand nested block comments, line comments, ordinary/byte strings, raw strings (`r#"..."#`) and char literals vs lifetimes, preserving newlines; a `)` in `')'` or `//` in a raw string no longer truncates a call scan.
- Allow markers must be in a comment (string-literal text does not waive) on the call's line or in the contiguous comment block immediately above it; code or a blank line breaks the window. The existing multi-line `// log-ok:` block in `crates/gpty-ai/src/logtext.rs` stays valid.
- Line numbers use `bisect` over precomputed newline offsets; files are read as UTF-8 with per-file OSError/UnicodeDecodeError reported.
- Missing `crates/` exits 2 with a layout message instead of FileNotFoundError.
- `--selftest` added (15 checks: raw strings, nested comments, char-literal paren, marker placement/window/block/string, line numbers, strip length); tooling-smoke runs it plus a missing-crates layout fixture.

Test: `./scripts/check-log-hygiene --selftest`, `./scripts/check-log-hygiene` (104 Rust files),
tooling-smoke `check-log-hygiene layout fixture`.

Commits: 796c56d

## BUILD-247

**`scripts/check-macos-minos`: 2 verified sweep findings (0 medium, 2 low)** - closed 2026-12-17:
build-version preference and header bounds checks.

- `slice_min()` scans all load commands, tracks the minimum of each kind and prefers `LC_BUILD_VERSION` over `LC_VERSION_MIN_MACOSX`; load-command payload bounds are checked against the slice.
- Fat-header parsing checks `len(data) >= 8`, the full slice table size and each entry's width before `struct.unpack_from`, reporting `truncated fat header` instead of a raw `struct.error`.

Test: tooling-smoke `check-macos-minos fixture` covers a slice carrying legacy 12.0 then build 10.13
(must pass a 10.13 floor), an over-floor LC_BUILD_VERSION, and a truncated fat header.

Commits: ec455a0

## BUILD-248

**`scripts/check-secrets`: 3 verified sweep findings (1 medium, 2 low)** - closed 2026-12-17:
accurate refusal text, strict arguments, colon-safe paths.

- The failure message now names the real escape hatch: remove the value, or add a path exclusion to the git grep pathspecs in `scripts/check-secrets` with a comment for a verified false positive (there is no allowlist mechanism).
- Argument parsing loops: `--root=`, `--root ""` and trailing arguments exit 2 with a message; `--root DIR` works as before.
- `git grep --null` output is written to a temp file and read as NUL-delimited path/line fields, so a filename containing `:` is reported intact.

Test: tooling-smoke `check-secrets fixture` adds empty `--root`, trailing argument and a
`with:colon.txt` leak assertion; git-error fixture and repo check remain green.

Commits: 56d08d8

## BUILD-249

**`scripts/check-test-guards`: 5 verified sweep findings (3 medium, 2 low)** - closed 2026-12-17:
layout failure, string/comment-aware scan, bench skip, explicit count.

- Missing `godot/tests` or zero GDScript tests exits 2 with a layout message instead of reporting clean; files are read as UTF-8.
- Lines pass through a string-aware code/comment split (single/double/triple strings across lines): trailing comments and string literals containing `)[0]` are ignored, and `guard-ok:` only counts inside a comment.
- Any `bench` component under `godot/tests` is skipped, including nested `unit/bench/`.
- Violations are counted explicitly instead of `len(reports) // 2`; unreadable files are reported.

Test: tooling-smoke `check-test-guards fixture` covers clean string/comment/nested-bench files, a
real violation, comment vs string marker, and missing-tests exit 2; repo check (149 test files)
passes.

Commits: d1713e3

## BUILD-250

**`scripts/check-theme-tokens`: 1 verified sweep finding (0 medium, 1 low)** - closed 2026-12-17:
single read per file.

- `violations()` returns `(line, reason, line_text)` from the one `read_text()` of each file; `main()` uses the returned text instead of reopening and splitting the file. Output format and repo check (93 GDScript files) unchanged.

Commits: 5afbfe4

## BUILD-251

**`scripts/check-ui-widgets`: 4 verified sweep findings (0 medium, 4 low)** - closed 2026-12-17: all
constructors per line, selftest cleanup, documented limits.

- `violations()` iterates `FIND.finditer(code_half)` so every gated constructor on a line is reported (e.g. Button and LineEdit).
- The self-test scans a dedicated two-file tree with expected findings derived from the fixture instead of hardcoded 14/9 totals, adds the two-constructors-on-one-line case, and calls `main(["--root", missing])` asserting exit 2 plus the stderr diagnostic.
- The docstring lists the dynamic routes the scan cannot see: `ClassDB.instantiate("Button")` and `preload("res://.../some_control.gd").new()` alongside subclass constructors.

Test: `./scripts/check-ui-widgets --self-test` (12 checks), `./scripts/check-ui-widgets` (93 files).

Commits: b4689fa

## BUILD-252

**`scripts/ci-changes`: 3 verified sweep findings (1 medium, 2 low)** - closed 2026-12-17: fail-open
classification and derived help shipped; the multi-PR doc claim is a verified false positive.

Closed 2026-12-17. Two of the three sweep findings shipped fixes; the third is a false positive and
stays documented here.

- Fail-open contract (:139-140): both `./scripts/classify-changes` calls now run
under `if ! ...`; a failing classifier routes to `all_true` and prints the full key=value set
(matrix or `--codeql`) instead of aborting under `set -e` with no output. Reproduced before the fix:
with a classifier exiting 1 the script exited 1 after only the stderr changed-file line. Covered in
`scripts/tooling-smoke`'s `check_ci_changes_fixture` (failing classifier stub, both modes).
- `usage()` (:40-42): captures an absolute `self` path before `cd` and extracts
every leading `#` header line with `awk`, so reflowing the header no longer drifts help and a
relative invocation (`cd scripts && ./ci-changes --help`) still prints it. Covered by the fixture's
help check.
- Declined (low/documentation, :81): the claim that a multi-PR queue ref such as
`gh-readonly-queue/main/pr-1-<sha>-pr-2-<sha>` matches the single-PR regex is false - `[[ "$ref" =~
^gh-readonly-queue/[^/]+/pr-([0-9]+)-[0-9a-f]+$ ]]` returns no match (verified in bash), and the
existing fixture's multi-PR case passes for that reason. The comment and the regex agree.

Commits: 004e1d1

## BUILD-253

**`scripts/ci-check`: 4 verified sweep findings (2 medium, 2 low)** - closed 2026-12-17: summary-dir
validation, merge-base selection, safe wrapper write, and a separate versions step.

Closed 2026-12-17. All four sweep findings fixed.

- `SUMMARY_DIR` (:158-159): `validate_summary_dir` now runs before `--summary`
clears the directory. It requires an absolute path, refuses symlinks, shared roots (`/`, `$HOME`,
the repo root, `/tmp`, `TMPDIR`) and directories not owned by this user, and accepts an existing
directory only when it carries the `.gpty-ci-check` marker or holds the legacy log shape (`*.log`,
`results`). The marker is written after creation. Covered in `check_ci_summary` with a non-summary
directory (content survives), a symlink and a relative path.
- Merge-sync base (:330-333): `resolve_base_ref` takes the range `from` and picks
the candidate ref that contains the merge's merged-in parent - a named `from` or the branch's
upstream (`@{u}`) for a release-branch upstream sync, then `origin/HEAD`/`origin/main` for a trunk
sync - falling back to the old `origin/HEAD`/`origin/main` order. Covered by a new
`check_ci_selection_fixture` case: a `release` branch tracking `origin/release`, merging an upstream
code commit, classifies its own docs commit as docs-only.
- Windows wrapper (:839-843): `write_xwin_cc` writes the clang-cl wrapper
atomically under the gitignored `target/` tree (mktemp + chmod + mv) instead of an unguarded
`$HOME/.local/bin` write, and a write failure records a FAIL and `check_failed` instead of aborting
mid-step.
- Step split (:890-891): the crate-version gate is its own `versions` step
(`step_versions`, listed in `STEPS` and the help step list); `cross` keeps the Windows and BSD
cross-checks, with the duplicated step numbering fixed (3.5 cost, 3.6 cross, 3.7 versions).
`check_ci_list_steps` asserts `versions` is listed and `--only versions` runs the crate-version gate
alone.

Commits: 27b232a

## BUILD-254

**`scripts/ci-classes.env`: 3 verified sweep findings (2 medium, 1 low)** - closed 2026-12-17:
embedded markdown runs the code gates, harness skill dirs match, and shared toolchain patterns are
expanded once.

Closed 2026-12-17. All three sweep findings fixed.

- Embedded markdown carve-out (:6): added `EMBEDDED_ASSET_PATTERNS=( 'crates/*/skills/*' )`
and checked it before `DOCS_PATTERNS` in both consumers (`classify-changes` matrix mode and
`docs_class_path` in `ci-check`), so `crates/gpty-cli/skills/gpty/SKILL.md` (pulled in by
`include_str!` in `crates/gpty-cli/src/main.rs`) runs the Rust gate instead of the docs fast path.
`--codeql` already matched `CODEQL_RUST_PATTERNS` before docs.
- Harness skill directories (:8-9): `.omp/skills/*`, `.pi/skills/*` and
`.github/skills/*` now carry the trailing `/*`, matching every sibling, so files under them keep the
docs fast path.
- Shared Rust/toolchain inputs (:45-55): moved the six duplicated entries into
`RUST_SHARED_PATTERNS` and expanded it into both `RUST_PATTERNS` and `MACOS_PATTERNS`, so a shared
input is added once.

Covered in `scripts/tooling-smoke`: `check_ci_selection_fixture` stages an embedded
`crates/gpty-cli/skills/gpty/SKILL.md` commit and asserts code-class steps;
`check_ci_changes_fixture` asserts `classify-changes` marks the embedded skill as rust (both modes),
keeps `.omp`/`.pi`/`.github` skill files docs, and still selects both `rust` and `macos` for
`Cargo.toml`.

Commits: 9f67df3

## BUILD-255

**`scripts/ci-gate`: 2 verified sweep findings (1 medium, 1 low)** - closed 2026-12-17: RESULTS must
be a non-empty object and usage is derived from the header.

Closed 2026-12-17. Both sweep findings fixed.

- RESULTS validation (:35-38): the gate now requires a non-empty JSON object
(`jq -e 'type == "object" and length > 0'`) and fails with `ci-gate: RESULTS must be a non-empty
JSON object` for empty input, `[]`, `{}`, strings, numbers and `null` - previously `[]` passed with
no job inspected and a scalar died in `jq` under `set -e`. Covered in `check_ci_gate` across `[]`,
`{}`, `"x"`, `1`, `null` and empty.
- `usage()` (:18): captures an absolute `self` path before `cd` and extracts the
leading comment block with `awk`, so the help text no longer drifts with the header and works from a
relative invocation. Covered by a `cd scripts && ./ci-gate --help` check in `check_ci_gate`.

Commits: c80a93e

## BUILD-256

**`scripts/classify-changes`: 6 verified sweep findings (3 medium, 3 low)** - closed 2026-12-17:
classify-changes keeps final paths, rejects extra args and whitespace patterns, shares
GODOT_PATTERNS, and has direct --codeql tests.

Closed 2026-12-17. All six sweep findings fixed.

- Direct `--codeql` coverage (:48-49): new `check_classify_changes_fixture` in
`scripts/tooling-smoke` asserts the `.github/workflows/*` actions bit, Rust, JS and Python
selection, docs-only all-false and the `godot/*` CODEQL_NONE fast path.
- Missing trailing newline (:71-73): both read loops now use
`while IFS= read -r path || [ -n "$path" ]`, so a final path without `\n` is classified; covered for
matrix and `--codeql`.
- Godot class (:80-85): moved into `GODOT_PATTERNS=( 'godot/*' )` in
`scripts/ci-classes.env` and matched with `match_any`, like every other class.
- `usage()` (:17-19): captures an absolute `self` path before `cd` and derives
the header with `awk`; covered by `cd scripts && ./classify-changes --help`.
- Extra arguments (:27-29): argument parsing loops over `$#` so a trailing
argument (`--codeql --rust`, `--codeql extra`) exits 2 instead of being ignored; covered in the
fixture.
- Pattern whitespace (:42-44): `validate_patterns` checks every classification
array loaded from `ci-classes.env` for whitespace and exits 2 with the offending pattern; covered by
a fixture copy with an appended bad pattern.

Commits: d591de9

## BUILD-257

**`scripts/clean`: 5 verified sweep findings (1 medium, 4 low)** - closed 2026-12-17: clean skips
sockets without a detector, parses ss/lsof correctly, normalizes TMPDIR, and derives help.

Closed 2026-12-17. All five sweep findings fixed.

- No detector (:84): tracks `LIVE_DETECT`; when neither `ss` nor `lsof` is
available, `clean_socket` prints `skip (no detector)` and counts the socket as skipped instead of
deleting it, and the warning now says live listeners cannot be detected and socket removal is
skipped. The header safety note records the behavior.
- Trailing-slash `TMPDIR` (:105): `TMP_DIR` strips trailing slashes before
globbing and path joins, so normalized listener paths match.
- Dry-run warning (:172): the `--all` "libraries removed" warning is gated on
`DRY_RUN != true`.
- Help (:48): captures an absolute `self` before `cd` and extracts the leading
comment block with a stateful `awk` (skipping the `set -euo pipefail` line that the old fixed range
leaked).
- `ss` parsing (:80): uses `ss -xlH` and takes only the local-address column
(`$5`) when it starts with `/`; `lsof` uses `-Fn` and keeps `n/...` names, so non-path columns no
longer enter `LISTENING`.

Covered by `check_clean_fixture` in `scripts/tooling-smoke`: no-detector socket preservation,
relative `--help` with no leaked code line, a stub `ss` with trailing-slash `TMPDIR` proving a decoy
trailing field is ignored while a live field-5 path is skipped, and `--dry-run --all` not claiming
removals.

Commits: 8ca3914

## BUILD-258

**`scripts/codeql-gate`: 2 verified sweep findings (1 medium, 1 low)** - closed 2026-12-17: gated
languages live in one table and usage derives from the header.

Closed 2026-12-17. Both sweep findings fixed.

- Gated-language table (:71-74): replaced the four hand-written
`gate_language` calls with one `LANGUAGES` table (`name:bit-var:result-var`) iterated with indirect
expansion, so the gated set and its env naming live in one place; the comment points at the matching
workflow jobs/outputs.
- `usage()` (:18-20): captures an absolute `self` path before `cd` and derives
the header with `awk`, removing the hard-coded `2,14p` range and the `$0` relative-invocation break.

`check_codeql_gate` in `scripts/tooling-smoke` now loops all four languages (bit true + result
skipped names the language), checks a malformed bit diagnostic, and verifies `cd scripts &&
./codeql-gate --help`.

Commits: 0212729

## BUILD-259

**`scripts/demo-compose`: 8 verified sweep findings (5 medium, 3 low)** - closed 2026-12-17:
demo-compose validates timelines and frames, reports transcode errors, and trims mask/backdrop work.

Closed 2026-12-17. All eight sweep findings fixed.

- Backdrop (:108-109): `build_studio_backdrop` builds a base gradient at most
128 px wide (canvas/16, aspect preserved) with precomputed x distances, so the Python loop is ~8k
pixels instead of canvas/4² (~100k+), then upscales.
- Keycap strip (:189-190): measures the `+` glyph advance (`bbox width + 6`)
and uses it for spacing; clamps `kx` to `PAD_X` and the caption `right_edge` to `PAD_X` so a long
chord never renders at negative coordinates.
- Timeline schema (:286-287): validates the JSON root object, required
`width`/`height` (positive integers), positive `fps`, positive finite `duration`/`poster_t`, list
`frames`/`captions`/`keycaps`, every frame's `t`/`file`, and rejects a frame time after the
effective duration with a clean `demo-compose:` diagnostic (exit 2) instead of a `KeyError` or a
silent drop.
- Frame size (:359-360): `get_raw` checks each frame against
`(win_w, win_h)` (the mask size) and raises `ComposeError`; the loop stops the encoder, discards
partial outputs and reports `frame X is WxH, expected WxH` (exit 1).
- Transcodes (:404-406): `run_transcode` wraps both WebM and GIF encodes and
reports `webm/gif encode failed (exit N)` or the `OSError` text instead of a `CalledProcessError`
traceback.
- Mask (:122): `build_rounded_mask` is 2x supersampled (1/4 the memory).
- Frame cache (:316-318): evicts the oldest cached frame (`pop(min(key))`)
instead of clearing the whole cache.
- Dead alpha expression (:369): computes `min(cap_alpha, key_alpha)` only when
both caption and chord are present, else the active side's alpha.

Coverage: new `check_demo_compose_validation_fixture` in `scripts/tooling-smoke` plus the existing
broken-pipe and progress-alpha fixtures (both green with the frame size check).

Commits: 60a12db

## BUILD-260

**`scripts/dev-linker`: 5 verified sweep findings (2 medium, 3 low)** - closed 2026-12-17:
dev-linker guards overwrites, rejects conflicting modes, cleans temp files, and derives help.

Closed 2026-12-17. All five sweep findings fixed.

- Temp file (:91): `mktemp` temp is stored in `tmp` with an EXIT trap that
removes it if `printf`, `chmod` or `mv` fails or the script is interrupted; the trap is disarmed
after a successful move.
- Overwrite guard (:93): `--write` now refuses when `.cargo/config.toml`
already exists unless `--force` (`-f`) is passed, naming the flag in the error; `--force` is added
to the usage header and `CONTRIBUTING.md` (docs bundle rebuilt).
- `usage()` (:21): captures an absolute `self` path before `cd` and derives
the leading comment block with `awk`, dropping the `2,14p` range and `$0` path.
- Conflicting modes (:33): `--check` and `--write` are mutually exclusive; a
second mode exits 2 with `choose only one of --check or --write`.
- File mode (:92): `chmod 644` before the rename so the generated config is
0644 rather than the mktemp default 0600.

Covered by `check_dev_linker_fixture` in `scripts/tooling-smoke`: existing config preserved without
`--force`, `--write --force` writes the linker config with mode 0644 and no temp leftover,
conflicting modes rejected exit 2, and relative `--help`.

Commits: 6de2292

## BUILD-261

**`scripts/docs-check`: 8 verified sweep findings (4 medium, 4 low)** - closed 2026-12-17:
docs-check reports missing paths, caches reads, checks anchors and containment, and handles dropped
rows.

Closed 2026-12-17. All eight sweep findings plus the folded `title_rows` item fixed.

- `title_rows` (:289, folded): computed once after the roadmap index loop, so a
tree with no chain pages no longer raises `NameError` in the caption check.
- Unguarded reads (:132-133): `read()` captures `OSError`/`UnicodeDecodeError`
into a `bad()` problem and caches its result (also the read-cache fix below); `list_dir()` does the
same for `os.listdir` on images, split-page sections, agents, roadmap, details and screenshots.
Missing dirs/files become listed problems with no traceback.
- Read cache (:129-131): `read()` is memoised in `_READ_CACHE` and the stripped
text in `_STRIPPED`, so the anchor, link/image and evidence-image passes no longer reopen/re-strip
every page.
- Headings (:95): `HEADING_RE` accepts up to three leading spaces and blockquote
prefixes, strips an optional closing `#` run, and emits duplicate anchors `slug`, `slug-1`,
`slug-2`, ... to match Hugo.
- Anchor fallback (:115): a link whose target is not in `ANCHORS` but ends in
`.md` parses the target directly (`anchors_of`), so fragments into skipped trees (e.g. `TEMP/`) are
validated.
- Containment (:110): relative links and images whose normalized path is `..`,
starts with `../`, or is absolute are reported as escaping the repository instead of probing the
host filesystem; `/images/...` targets are checked under `docs/static/images/`.
- Image regex (:99): `img_re` accepts an optional title, angle-bracket targets
and balanced parentheses in the path, so titled captures count as referenced.
- Dropped status (:346-348): `🚫` has an explicit branch forbidding a
`Commits:` line (like `❌`); the old catch-all is gone.
- `strip_code` (:88-89): strips balanced runs of backticks (` ``a | b`` `) on a
line, with a non-greedy backreference so double-backtick content no longer leaks into link/row
checks.

Covered by extended `check_docs_evidence_fixture` cases in `scripts/tooling-smoke`: repo-escaping
link, trimmed tree (no traceback + single cached missing-file report), no-roadmap-pages caption
check, indented / quoted / duplicate anchors, skipped-file anchors (valid and missing),
double-backtick code spans, titled/angle/paren images, and 🚫 rows with and without `Commits:`.

Commits: a59bb4b

## BUILD-262

**`scripts/docs-stamp`: 4 verified sweep findings (1 medium, 3 low)** - closed 2026-12-17:
docs-stamp sees non-ASCII and renamed docs paths, handles unborn HEAD, and names missing bundles.

Closed 2026-12-17. All four sweep findings fixed.

- Non-ASCII staged paths (:52): the staged diff runs with
`-c core.quotePath=false`, so a path like `docs/café.md` is not quoted and matches `DOCS_PATTERNS`
instead of exiting 0 with doc-drift.
- Unborn HEAD (:52-53): when `git rev-parse --verify HEAD` fails, the diff
compares the index against `git hash-object -t tree /dev/null` instead of failing `fatal: bad object
HEAD` under `set -e`.
- Renames (:58-61): `--no-renames` reports a rename as delete+add, so moving a
docs file to a non-docs path still triggers the bundle rebuild.
- Missing bundle (:67): after both builders run, each of `godot/docs.json` and
`godot/knowledge.json` is checked and a missing one reports `docs-stamp: scripts/build-<x> produced
no godot/<bundle>` before `git add`.

Covered by the new `check_docs_stamp_hardening_fixture` in `scripts/tooling-smoke` (unborn-HEAD base
stage, non-ASCII path with `core.quotePath=true`, docs-path rename, and a stub `build-wiki`
producing no bundle); the existing `check_docs_stamp_fixture` stays green.

Commits: dc2466f

## BUILD-263

**`scripts/export-check`: 4 verified sweep findings (2 medium, 2 low)** - closed 2026-12-17:
export-check labels log failures, exits explicitly, derives help, and documents its broad allowance.

Closed 2026-12-17. All four sweep findings fixed.

- Broad pattern (:21): `'Could not find type'` is documented as intentionally
broad (the import pass can name any class whose autoload failed to resolve first; tightening it
needs a captured release log) rather than silently appearing as a narrow match.
- `usage()` (:45-47): captures an absolute `self` path before `cd` and extracts
the leading comment block with `awk`, removing the `2,12p` range and the `$0` path dependence (works
from symlinks/copies and relative invocations).
- `--check-log` label (:87): passes `check-log` as the judge label instead of
the log path, so failures read `export-check: check-log: <line>` and do not repeat the filename as
label + context.
- Exit status (:87-88): `--check-log` captures `judge`'s status in a variable
and exits with it explicitly instead of relying on `set -e` plus an unreachable `exit $?`.

Covered by `check_export_gate_fixture` in `scripts/tooling-smoke`: failure label `check-log`, log
path absent from the diagnostic, exit status 1 under `set -e`, and relative `--help`.

Commits: f07e2de

## BUILD-264

**`scripts/fix-forensics`: 5 verified sweep findings (3 medium, 2 low)** - closed 2026-12-17 in
00ae315, with merge attribution corrected in 417bd07: git output decodes as UTF-8 with replacement;
`declared_class()` requires exactly one valid `Cause:` line; `--check-message` lets
`githooks/commit-msg` delegate the trailer rule and regex; merge commits stay out of file-based
reports by documented design (`--no-test` skips merge fixes) so a merge's branch delta is not
double-counted; `--check` reports validated/recent fixes instead of a tautology.

- `git()` decodes with `encoding="utf-8", errors="replace"`; a non-UTF-8 body is covered by `check_fix_forensics_sweep_fixture` in `scripts/tooling-smoke`.
- The failure message's promise now holds: bodies with zero, two, or an invalid `Cause:` line fail `--check`, and `commit-msg` runs one `fix-forensics --check-message` invocation (exit 1 blocks, other non-zero warns fail-open) with diagnostics on stderr; exit 2 is documented for an unreadable message or empty path.
- `--check --since/--limit` range honouring (BUILD-204) and the single class list (hook calls `--classes`) stay intact; `--hotspots`/`--no-test` fixture assertions prove a merge fix contributes no paths and is not listed as a no-test fix.

Commits: 00ae315

## BUILD-265

**`scripts/gdscript-audit`: 5 verified sweep findings (4 medium, 1 low)** - closed 2026-12-17 in
834e912: `--root` must resolve inside the repository; unreadable/undecodable files warn and are
skipped with a count; `--top` is non-negative; loop scope is computed once per function in one
forward pass (also fixing dedented lines scored out of an enclosing loop).

- Triple-quoted tracking was already fixed by BUILD-206's `code_lines` and stays covered by `check_gdscript_audit_functions_fixture`; the loop fixture still passes.
- New `check_gdscript_audit_sweep_fixture` covers an escaping/absolute root, a non-UTF-8 file alongside a good one, `--top -5`, and nested-loop dedent scope.
- A full `--top 0 --json` comparison against the previous script shows identical hits except the four dedented lines newly scored in-loop and two in-loop scores corrected (the intended stale-stack fix).

Commits: 834e912

## BUILD-266

**`scripts/git-askpass-token`: 2 verified sweep findings (1 medium, 1 low)** - closed 2026-12-17 in
0aa43b2: a set `GPTY_GIT_TOKEN_FILE`/`GPTY_BOT_TOKEN_FILE` that is missing, unreadable or empty now
exits 1 naming the variable instead of falling through to another identity; `--help` prints the
leading comment block through awk and no longer leaks `set -euo pipefail`.

- `check_git_askpass_token_fixture` covers valid/maintainer and bot files, missing and empty files with a fallback env var set (no fallback), and the help output.

Commits: 0aa43b2

## BUILD-267

**`scripts/gut-check`: 6 verified sweep findings (4 medium, 2 low)** - closed 2026-12-17 in 5ef4b50:
duplicate `-d` dirs are deduped; custom dirs normalize inside the Godot project and outside paths
exit 2; EXIT/INT/TERM share a teardown that signals the Godot process tree and stops `tail`; the
pre-test error scan latches off after the first test line; `--timeout 0` disables the deadline like
`--stall-timeout`; a path-like `-s` selector is echoed and flagged when it also matches outside its
intended directory.

- `check_gut_check_fixture` drives the gate with a stub Godot binary over duplicate `-gdir`, absolute/outside `-d`, `--timeout 0` with a delayed summary, unique/ambiguous path selectors, and a TERM teardown that leaves neither the stub nor its child running (signal check POSIX-only).

Commits: 5ef4b50

## BUILD-268

**`scripts/install-cli`: 5 verified sweep findings (4 medium, 1 low)** - closed 2026-12-17 in
42535d6: tar members with absolute or `..` paths are refused before extraction; a downloads folder
with several `gpty` binaries is refused with the list; the whole bundle is compared before reporting
"already installed"; a non-symlink `$ROOT/current` is refused unless `--force`; empty array
expansions are guarded under `set -u`.

- `check_install_cli_sweep_fixture` covers a changed `gpty-gui` reinstall (refused, then `--force`), real `current` directory (refused, then `--force`), ambiguous and single nested bundle dirs, and a traversal archive with a matching checksum. The existing version and integrity fixtures still pass.
- While testing this row, the command-substitution temp-dir leak was found and filed as BUILD-317.

Commits: 42535d6

## BUILD-269

**`scripts/install-godot`: 5 verified sweep findings (4 medium, 1 low)** - closed 2026-12-17 in
8e402d9: editor and export-template installs record a `.gpty-*` sha512 marker and re-install when a
cached/partial tree lacks it; the `godot` alias is re-pointed atomically even over a stale plain
file; downloads require https, retry transient failures and remove partial files; config/archive
keys validate with `install-godot:` messages; `NoReturn` is imported; `macos.zip` unpacks on cached
template runs.

- `check_install_godot_sweep_fixture` stubs the config and download to cover cache invalidation, stale alias replacement, partial templates, macos re-unpack, retry cleanup, URL scheme, and malformed config/entry diagnostics.

Commits: 8e402d9

## BUILD-270

**`scripts/install-hooks`: 3 verified sweep findings (1 medium, 2 low)** - closed 2026-12-17 in
f098bde: every `githooks/` source is checked before linking anything; replacing a plain hook numbers
the backup (`.bak`, `.bak.1`, ...) instead of overwriting; the verify hint is built from `HOOKS`.

- `check_install_hooks_fixture` covers a missing source hook (no partial link), an existing `.bak` preserved beside `.bak.1`, the derived verify list, and an idempotent rerun.

Commits: f098bde

## BUILD-271

**`scripts/install-rust`: 5 verified sweep findings (1 medium, 4 low)** - closed 2026-12-17 in
71cc6ed: components parse single- and multi-line arrays through awk into a quoted loop; `--help`
derives from the header; `--manifest-path` rejects an empty value and normalizes the directory; a
non-file `GITHUB_ENV` warns instead of aborting; `rustup toolchain list` must contain the channel
before `rustc` reports the version.

- `check_install_rust_fixture` uses stub `rustup`/`rustc` over a multi-line manifest, missing toolchain list entry, non-file `GITHUB_ENV`, normalized missing-manifest diagnostic, empty option value, help header, and network-free `--print-channel`.

Commits: 71cc6ed

## BUILD-272

**`scripts/lint-workflows`: 4 verified sweep findings (2 medium, 2 low)** - closed 2026-12-17 in
410f8fb: top-level permissions only accept `read-all` or read/none mappings; checkout credential
checks match any `actions/checkout` ref form, run inside composite actions, and accept only boolean
`false` or `"false"`; job-level `uses` goes through `check_uses` (Docker disallowed); negative
fixtures cover triggers, Docker digests, malformed permissions/concurrency/timeout and job-level
pins.

- The `ci-gate.needs` type guard (BUILD-210) remains; the good composite-action fixture now sets `persist-credentials: false`.
- `check_lint_workflows_sweep_fixture` and `check_lint_workflows_fixture` pass; `./scripts/lint-workflows` remains OK on all 12 repository workflows.

Commits: 410f8fb

## BUILD-273

**`scripts/mcp-registry`: 4 verified sweep findings (3 medium, 1 low)** - closed 2026-12-17 in
3e72c4b: `server.json` fields and nested packages/transport/arguments are type-checked so malformed
data yields diagnostics, not tracebacks; `packageArguments` must start with the positional `mcp`;
the `[package]` version parser handles spacing, quotes, trailing comments and table scope and fails
when missing; descriptor/manifest/README decode errors are caught.

- `check_mcp_registry_fixture` covers non-object packages/transport/repository, non-string name/version/registryType, reordered or non-list arguments, comment/spacing version parsing, missing `[package]` version, and non-UTF-8 files; `python3 scripts/mcp-registry check` still prints the repository descriptor.

Commits: 3e72c4b

## BUILD-274

**`scripts/measure-cost`: 6 verified sweep findings (4 medium, 2 low)** - closed 2026-12-17 in
7386740: `resolve_release_dir` clears `BIN` so `GPTY_GUI_BIN` cannot bypass the archive candidate
loop; `/proc/<pid>/stat` parses utime/stime after the last `)` and validates `CLK_TCK`; `--check
--json` exits 2; `cleanup` guards `GPTY_SANDBOX`; the flood label and `--check` pattern derive from
`MEASURE_FLOOD_LINES`; `ROW_*` indices name both layouts.

- `check_measure_cost_sweep_fixture` covers the rejected `--check --json`, stale `BIN`, comm with spaces/parens, malformed `CLK_TCK`, thousands formatting, and cleanup without/with a sandbox; the BUILD-211 die and BUILD-212 sample_rss fixtures still pass.

Commits: 7386740

## BUILD-275

**`scripts/media-deps`: 6 verified sweep findings (4 medium, 2 low)** - closed 2026-12-17 in
45ab609: `prefix_is_complete` validates the required shared libraries (or Windows DLL/license)
before honoring and before writing the stamp; builds serialize on a stale-detecting mkdir lock and
download to a per-PID `.part.$$`; the vcpkg status file and Version field are checked with clear
diagnostics; macOS ldflags add `@executable_path/../Frameworks`; `EXTRA` expands safely when empty;
a missing `sha256sum`/`shasum` fails early before curl.

- `check_media_deps_sweep_fixture` covers concurrent runs and stale lock, cache-hit missing-library rebuild, incomplete-install stamp refusal, macOS rpaths, the no-hash-tool refusal, and missing/empty vcpkg status. The BUILD-213 stale-prefix (updated for required libs) and Windows-checks fixtures pass.
- The omitted components.txt parser finding was filed as BUILD-318.

Commits: 45ab609

## BUILD-276

**`scripts/ocr-review`: 3 verified sweep findings (1 medium, 2 low)** - closed 2026-12-17 in
bc247d7: `--from`/`--to`/`--commit`/`--provider`/`--model` reject a missing or empty value with exit
2; the GDScript mirror's head-content loop and commit are wrapped so a failure skips the pass with
an advisory message instead of aborting; the `.py` to `.gd` mirror rename is applied inside jq to
the path field only, leaving finding content untouched.

- `check_ocr_review_sweep_fixture` in `scripts/tooling-smoke` covers the option-value refusal, path-only rename and advisory mirror failure, with the existing merge-base fixture still passing.

Commits: bc247d7

## BUILD-277

**`scripts/pr`: 8 verified sweep findings (3 medium, 5 low)** - closed 2026-12-17 in 7c931fe:
`queue_state` sends owner/name/base/pr as GraphQL variables and validates the PR number;
`build_checks_doc` guards empty jobs/required reads and validates `PR_WEDGE_MINUTES`; the gh stderr
hint filter runs as a synchronous pipeline; `reclaim_commit` guards an empty sign array; bot-push
stamps match with `grep -Fxq`; `merge` is a local; `prune` lists open PRs with `--limit 1000`;
`cmd_push` refuses a named branch that is not checked out.

- `./scripts/pr selftest` pins the parameterized queue query, invalid PR, empty jobs/required, malformed wedge window, synchronous gh wrapper, fixed-string stamp matching and branch-mismatch refusal.

Commits: 7c931fe

## BUILD-278

**`scripts/record-demo`: 2 verified sweep findings (1 medium, 1 low)** - closed 2026-12-17 in
7051195: showcase/profiles/appearance honour `GIF_WIDTH_OVERRIDE`/`GIF_FPS_OVERRIDE` in the same
`OVERRIDE -> GIF_* -> scenario default` order as the other branches, and the debug target PATH entry
is prepended once at script start instead of per scenario.

- `check_record_demo_gif_fixture` in `scripts/tooling-smoke` covers showcase, profiles, media and the unoverridden fallback; the existing failure fixture still passes.

Commits: 7051195

## BUILD-279

**`scripts/release-preflight`: 5 verified sweep findings (3 medium, 2 low)** - closed 2026-12-17 in
919307a: `run()` scrubs the caller's git environment and bounds every gate with `RUN_TIMEOUT_S`,
converting OSError and timeouts into per-gate FAIL lines; `IMAGE_RE` ignores absolute URLs'
`/images/` suffix; the stale-image committer-timestamp heuristic and strict `<` same-second
semantics are documented.

- The fail-closed UI history read and the single untagged UI-history query were already fixed by BUILD-218/BUILD-171; the selftest still covers both.
- The selftest also exercises a missing gate binary, a hung gate, `GIT_DIR` scrubbing and a remote image URL.

Commits: 919307a

## BUILD-280

**`scripts/release-prepare`: 10 verified sweep findings (6 medium, 4 low)** - closed 2026-12-17 in
5fdf682 (with OCR follow-ups in 8365b76): workspace crate names are discovered from `manifests()`
and the fuzz-lock set is derived from `fuzz/Cargo.toml` path dependencies (no hand-maintained list);
malformed manifests, workspace-inherited versions and server.json fields fail with named
diagnostics; `bump_manifests` edits only the `[package]` version and rewrites inline pins for every
workspace crate in either path/version order plus table-form pins; `refresh_lockfiles` verifies both
lockfiles carry the bumped workspace versions and turns cargo OSError/failure into a clean
diagnostic with a `cargo fetch`/`CARGO_NET_OFFLINE` hint; `lock_signature` is shared by the guard;
`NoReturn` is imported; mixed flag/version combinations exit 2.

- The rollback fixture now uses a table-form workspace dependency for the post-bump check failure; `check_release_prepare_sweep_fixture` covers the new behavior.

Commits: 5fdf682

## BUILD-281

**`scripts/release-watch`: 8 verified sweep findings (7 medium, 1 low)** - closed 2026-12-17 in
c845996: missing `databaseId` is diagnosed; permanent gh failures and a 10-failure streak abort
`watch`; `--interval`/`--timeout` require positive integers; stdin EOF is named before POST;
transient post-POST readback errors retry and a persistent one reports the approval as inconclusive
with the re-run command; the workflow ref compares exactly; crates.io checks parse and match the
published version; the default download directory is private per-run and cleaned, while explicit
`--dir` refuses symlinks/foreign owners and I/O errors record a FAIL.

- The approve, watch and audit fixtures in `scripts/tooling-smoke` cover each member, including the crates.io payload helper.

Commits: c845996

## BUILD-282

**`scripts/render-capabilities`: 4 verified sweep findings (3 medium, 1 low)** - closed 2026-12-17
in 4a1316f: row note filenames keep the raw ID and `put()` refuses case-insensitive path collisions;
`vault_files` rejects duplicate capability IDs across areas; malformed JSON and empty/unknown-area
states have distinct exit-1 diagnostics; statements are escaped in headings and wikilink labels;
symlink or non-directory vault targets are refused before writes.

- `check_render_capabilities_sweep_fixture` in `scripts/tooling-smoke` covers each case; the existing fixture still passes.

Commits: 4a1316f

## BUILD-283

**`scripts/render-cost-chart`: 6 verified sweep findings (4 medium, 2 low)** - closed 2026-12-17 in
072eb7b: `validate_ledger` checks series/release/value schema at load; omission reasons are escaped
once; the crate version is read with `tomllib` under a clean diagnostic; SVG and ledger writes are
atomic with `die()` errors; a missing series resets the delta chain; value labels collide-guard and
the legend wraps/truncates within `WIDTH` with canvas height growth;
`docs/static/images/cost-history.svg` was regenerated for the new label order/clamping.

- `check_render_cost_chart_sweep_fixture` covers schema errors, escaping, `--require-current`, write failure/temp cleanup, delta reset, legend wrapping and label collisions; the panel fixture and `--check --require-current` pass.

Commits: 072eb7b

## BUILD-284

**`scripts/roadmap`: 11 verified sweep findings (5 medium, 6 low)** - closed 2026-12-17 in 198d615:
writes stage unique per-process temp files and multi-file mutations roll back on failure; rows are
renumbered after page splices; `rearea` validates capability JSON before any write and includes
updates in the transaction; `audit` streams `rev-list --all` against recorded prefixes; `Commits:`
is only trailing metadata and recorded hashes are validated before git; `git log --reverse` + stable
sort handles timestamp ties and malformed lines are rejected; `subject` runs once per hash;
heading-less/future no-op moves are refused.

- `scripts/roadmap selftest` covers malformed capabilities, option-shaped hashes, prose `Commits:` preservation, `move --before/--after` and anchor failures, future-page no-op refusal and injected multi-file rollback.

Commits: 198d615

## BUILD-285

**`scripts/roadmap_lib.py`: 1 verified sweep finding (1 medium, 0 low)** - closed 2026-12-17 in
37527b8: `front_matter` skips lines with no non-empty colon-delimited key and strips only one
matching quote pair.

- `check_roadmap_lib_front_matter_fixture` in `scripts/tooling-smoke` covers colonless/continuation lines, doubled quotes and missing front matter.

Commits: 37527b8

## BUILD-286

**`scripts/screenshot-gpty`: 6 verified sweep findings (3 medium, 3 low)** - closed 2026-12-17 in
0d3cf48: window lookup matches the app's PID ancestry regardless of title (title fallback only when
PID is unavailable) and distinguishes app exit from missing window; tree version/sandbox paths
resolve from the script directory with whitespace-trimmed comparison; teardown signals the process
group, waits boundedly and escalates to KILL; durations validate; the `--state` guard matches actual
option positions and joined forms; capture writes a sandbox temp file and moves it to `OUT` only on
success.

- `check_screenshot_gpty_sweep_fixture` covers process-group child cleanup, stubborn-child bounded teardown, option values, joined forms, validated durations, script-relative version lookup and preserved `OUT`.

Commits: 0d3cf48

## BUILD-287

**`scripts/smoke_pane_api.py`: 5 verified sweep findings (4 medium, 1 low)** - closed 2026-12-17 in
e488fef: `cli_run` bounds every CLI call with `CLI_TIMEOUT_S`; `diag()` reads via `cli_run` with
failure-proof catches; Windows named-pipe event/control reads use a deadline helper;
`split_direction` validates integer rect keys and refuses a one-row target; `launch` closes the
parent log handle via `with`.

- `check_smoke_pane_api_sweep_fixture` in `scripts/tooling-smoke` covers CLI timeout, dead-pane diagnostics, pipe read deadline and split-rect validation.

Commits: e488fef

## BUILD-288

**`scripts/tooling-smoke`: 5 verified sweep findings (3 medium, 2 low)** - closed 2026-12-18:
derived tooling inventories, safe git shim quoting, marker preservation, duplicate detection
coverage and fixture tool guards.

Closed 2026-12-18. All five findings plus the session OCR follow-ups fixed and exercised by the
tooling-smoke fixtures.

- `bash -n`, Python compile and help-contract inventories now derive from `scripts/` shebangs (with an explicit `help_exempt` list for sourced libraries/harnesses and non-contract tools), so a new script is checked or must be classified instead of escaping a hard-coded list. Both help loops use the safe `${arr[@]+...}` expansion.
- The EXIT cleanup trap is installed before snapshotting `.gate-stamp-dirty`; a pre-existing readable marker is restored with its content, a failed/non-regular backup is left untouched instead of aborting and leaking `$tmp`, and a marker created only during the run is still removed.
- The `git` shim quotes the real git path POSIX-style for its `#!/bin/sh`; `check_fixture_git_env` proves a path containing a single quote and a tab runs.
- `dup_function_names` matches `function name` definitions and indented definitions with same-line braces; the fixture builds mixed-style copies with `printf`, and `scripts/ocr-review` collapses its conditional `diff_files` definitions into one case dispatch.
- The backfill fixture uses `tr`/`sed` instead of `paste`; the release-watch audit fixture checks for `zip`, `unzip` and `sha256sum` up front (failing in CI, loudly skipping locally).

Tests: `scripts/tooling-smoke` (253 ok lines on the session's last full run; baseline was 207).

Commits: 36efd56, 47dc718

## BUILD-289

**`scripts/ui-capture`: 2 verified sweep findings (2 medium, 0 low)** - closed 2026-12-18: validates
state names before any launch and derives the negative-probe class from source.

Closed 2026-12-18. Both findings fixed.

- `STATE` is validated against `^[a-z][a-z0-9-]*$` after argument parsing for capture and audit modes, before the Godot lookup, output path or sandbox; a path-like or uppercase state exits 2 with a diagnostic instead of reaching `$OUT/$STATE.png` or the launch command.
- The negative compile probe derives its typed project class from the `class_name` in `godot/scenes/ui/ui_motion.gd` and fails loudly if it cannot be derived, so a rename cannot turn the probe into an unrelated unknown-identifier refusal.

Tests: `ui-capture state and probe fixture` (`scripts/tooling-smoke`) covers invalid capture/audit
states, a stub `class_name RenamedMotion` proving the probe payload is derived rather than
hard-coded, and the missing-class-source refusal; `ui-capture empty flags fixture` still passes.

Commits: 9a1c580, 6447385

## BUILD-290

**`scripts/ui-capture-check`: 2 verified sweep findings (1 medium, 1 low)** - closed 2026-12-18:
`--keep` clears stale per-run outputs safely and `--help` derives from the leading comment block.

Closed 2026-12-18. Both findings fixed.

- `--keep` refuses `/` and the repository root with exit 2, and removes this script's own previous outputs (`first/`, `second/`, `perturbed/`, `unpinned/`, and its `*-first.log`/`*-second.log`/`*-perturbed.log`/`unpinned.log` files) only when at least one previous-run directory is present. Stale frames cannot satisfy a comparison for a failed capture, while a mistyped `--keep` at an unrelated directory leaves its files alone.
- `usage()` prints the leading `#` comment block from `${BASH_SOURCE[0]}` via awk instead of slicing physical lines 2-6 of `$0`, so the header stays current and relative invocations work.

Tests: `ui-capture-check keep/help fixture` (`scripts/tooling-smoke`) seeds stale files in every
per-run directory, proves they are cleared during a successful `--keep` run, proves an unrelated
directory keeps its files, refuses the repo root, and checks relative `--help` output has the
header/usage without `set -euo pipefail`.

Commits: b35a2b8, f9dea24

## BUILD-291

**`scripts/ui-sandbox`: 2 verified sweep findings (2 medium, 0 low)** - closed 2026-12-18: cleanup
validates the sandbox path before deleting; the empty-array iteration was already fixed in 6d5ee06.

Closed 2026-12-18. Both findings are closed.

- `gpty_sandbox_cleanup` accepts only a single `gpty-ui.<suffix>` component under the root remembered from `gpty_sandbox_init` (or `${TMPDIR:-/tmp}` for a caller-exported value), requires a real directory with init's seven subdirectories and no symlink, and otherwise warns and refuses to remove it. A path containing `/..` cannot match even with init's subdirectories, and a TMPDIR change between init and cleanup does not strand the sandbox. It deletes with `rm -rf --`.
- The `set -u` empty `GPTY_SANDBOX_SAVED` iteration was already fixed in 6d5ee06 (BUILD-233 fixup, safe `${arr[@]+...}` expansion); the failure fixture's cleanup-after-failed-init case remains as regression coverage.

Tests: `ui-sandbox mktemp failure fixture` (`scripts/tooling-smoke`) adds an arbitrary
`GPTY_SANDBOX`, a `gpty-ui.*` directory missing init's subdirectories, a traversal path
`$TMPDIR/gpty-ui.abc/../outside` carrying all seven subdirs, a changed TMPDIR between init and
cleanup, and a valid trailing-slash TMPDIR lifecycle.

Commits: 7befd70, 24a3a15

## BUILD-292

**The template directory is hardcoded for Linux on every platform** - found 2026-12-11 by the OCR
sweep of `scripts/` (open-code-review v1.13.13, finder: local basalt Qwen4-35B-A3B; every claim
verified against the cited code by a second model pass). `scripts/build`:143 [critical/bug]: This
hardcodes the Linux template location, but the script explicitly supports macOS and Windows. Godot
stores export templates under `~/Library/Application Support/Godot/export_templates` on macOS and
`%APPDATA%/Godot/export_templates` on Windows. On those two platforms the `[ ! -f ... ]` check
always fails, so the script aborts a perfectly valid build with a bogus "no export templates" error
and prints a download/unzip/mkdir command that would not help. Derive `TEMPLATES_DIR` per
`$PLATFORM`.

Verification: critical verified by direct code read. Consequence inferred, not reproduced. Fix
direction: repair as described; reproduce the failure mode first. Test: a case that fails before the
fix; scripts/tooling-smoke is the natural home where the script is smoke-covered.

Fixed 2026-12-11. `TEMPLATES_DIR` is derived per `$PLATFORM` in the same case that picks the
template file: XDG data on Linux, `~/Library/Application Support/Godot/export_templates` on macOS,
`%APPDATA%/Godot/export_templates` on Windows (`$HOME/AppData/Roaming` fallback - Git Bash and MSYS2
set `%APPDATA%`). The refusal and its install instructions name the platform's own directory.
Reproduced before the fix: a stubbed Darwin/arm64 host with templates correctly installed at the
macOS location aborted with the bogus error (exit 1) naming `~/.local/share`. Test: `build template
dirs fixture` in `scripts/tooling-smoke` - each platform completes with templates at its own
location and refuses naming that directory (never the Linux default) when they are missing; red on
macOS and Windows in both directions before the fix, Linux unchanged as the regression guard.
`scripts/build` joins `TOOLING_PATTERNS` (the fixture is its promised `run_tooling_scripts`
exercise). Failure mode closed: a valid macOS or Windows install no longer aborts on the Linux path.

Commits: 4061293

## BUILD-293

**The export archive is deleted before a subshell rebuild that can fail silently** - found
2026-12-11 by the OCR sweep of `scripts/` (open-code-review v1.13.13, finder: local basalt
Qwen4-35B-A3B; every claim verified against the cited code by a second model pass). `scripts/bundle-
media`:193-194 [critical/bug]: **The release artifact is destroyed before it is rebuilt.** `rm -f
"$zip"` deletes the export archive, and the rebuild runs in a subshell that has `cd`'d into
`$work/bundle`. Two problems: 1. If `<export.zip>` was given as a *relative* path, `zip -qry "$zip"
.` writes into `$work/bundle/<export.zip>` (or fails), so the original artifact is already gone and
nothing is left at the expected location — silently. 2. If `zip` fails for any reason, there is no
artifact at all, and no verification afterwards. Resolve the archive to an absolute path before
deleting, build to a temporary file, and only replace the original on success.

Verification: critical verified by direct code read [merged with scripts/bundle-media:194: same
macos-zip artifact handling]. Consequence inferred, not reproduced. Fix direction: repair as
described; reproduce the failure mode first. Test: a case that fails before the fix;
scripts/tooling-smoke is the natural home where the script is smoke-covered.

Fixed 2026-12-11. `macos_zip` resolves the archive to an absolute path before anything else (the
rebuild's `zip` runs in a subshell that has `cd`'d into the work tree, where a relative path wrote
the archive inside it), rebuilds into `$zip.rebuild.$$` beside the original, verifies the result
with `unzip -tq` and renames it over the original only on success; the exit trap reaps the temp
file, so a failed rebuild leaves the previous artifact in place. Reproduced before the fix: a
relative-path call exited 0 with the artifact gone from the caller's directory, and a failing `zip`
left no artifact at all. Test: `bundle-media zip fixture` in `scripts/tooling-smoke` - the
relative-path rebuild must land valid and carrying the injected runtime at the caller's location, a
failing `zip` must leave the original byte-identical, and the absolute path still rebuilds in place;
red on the first two before the fix. `scripts/bundle-media` joins `TOOLING_PATTERNS` (same promise).
Failure mode closed: the release archive survives every rebuild failure.

Commits: a48151c

## BUILD-294

**normalize_aliases deletes a major-only library file or lets a glob entry win** - `scripts/bundle-media`
now requires a full `libfoo.M.m.p.dylib` canonical stem before treating a real file as canonical and
skips the canonical path when deriving or removing the `libfoo.M.dylib` and `libfoo.dylib` aliases.
A major-only real file is left intact, and when a full canonical file is also present the canonical
owns the aliases instead of a major-only glob entry. Fixture: `bundle-media alias fixture` in
`scripts/tooling-smoke` (major-only-only archive preserves a real file; canonical plus major-only
keeps both and points the aliases at the canonical).

Commits: 006e633

## BUILD-295

**`check_failed` sets FAILED=1 and then `return 1`** - `check_failed` in `scripts/ci-check` now
returns 0 after setting `FAILED=1`; the default (non-summary) step runner no longer trips errexit on
the first failing step, so remaining selected steps run, the failure summary prints, and stamping
stays gated on `FAILED`. Fixture: `ci-check failure continuation fixture` in `scripts/tooling-smoke`
(two failing steps both report FAIL and the summary appears while the run exits nonzero).

Commits: a0165a1

## BUILD-296

**`trap restore EXIT` does not fire on an untrapped SIGINT/SIGTERM** - `scripts/accessibility-probe`
now routes INT and TERM to exit 130/143 so the existing `trap restore EXIT` handler runs: the app is
killed and reaped, `org.a11y.Status.IsEnabled` is restored to its old value, and the sandbox is
cleaned. Fixture: `accessibility-probe signal fixture` in `scripts/tooling-smoke` (SIGTERM during
startup logs the restore, exits nonzero, and leaves no app behind).

Commits: aa3e86c

## BUILD-297

**`PROBE_TIMEOUT` only bounds the 'adapter created' wait; nothing bounds the Python walk.** - `scripts/accessibility-probe`
carries the remaining deadline into the Python block via `A11Y_WALK_TIMEOUT`, checks it before every
DBus round-trip and retry pause, passes the remaining seconds as the `call_blocking` timeout, and
aborts with `a11y-fail: timed out`. Fixture: `accessibility-probe timeout fixture` in
`scripts/tooling-smoke` (stub bus blocks on every call; with `A11Y_PROBE_TIMEOUT=2` the probe exits
nonzero with the timed-out line instead of hanging).

Commits: 6fd5326

## BUILD-298

**Registry registration and the grid repaint are synchronised by fixed sleeps only.** - `scripts/accessibility-probe`
removed `sleep 3` and `sleep 2`: the Python walk polls the registry until gpty's application node
appears, runs the CLI marker injection (using `A11Y_CLI`), polls the tree until the required names
and marker are present, and re-checks the accessibility-refusal log after the walk. Fixture:
`accessibility-probe polling fixture` in `scripts/tooling-smoke` (fake dbus delays registry
registration and marker publication; a late refusal emitted during the walk fails the probe).

Commits: b52741b

## BUILD-299

**Operator precedence bug in the exit-code check parses as A or (B and C)** - `scripts/audit-probes.py`'s
paste probe now uses an explicitly grouped `load_failed or code != 0 or missing_hex` condition, so a
non-zero Godot exit is rejected even when both hex fields were printed. Fixture: `audit-probes paste
fixture` in `scripts/tooling-smoke` (exit 1 with valid hex output raises `SmokeFailure`; exit 0
still passes).

Commits: ad57c39

## BUILD-300

**The directory branch defeats the very guarantee the comment describes.** - `scripts/build`'s
`install_atomic` directory branch restores the old directory if the second rename fails and moves a
replaced directory into `.trash/` instead of `rm -rf`-ing it, keeping its inodes alive for running
processes. `.gitignore` and `scripts/clean` cover the new trash/manifest paths; the pitfalls guide
mirrors the behavior. Fixture: `build install_atomic fixture` in `scripts/tooling-smoke` (old
directory survives as trash; failed rename restores the destination with no stale backup).

Commits: 513d55d

## BUILD-301

**Entries are renamed into `dist/` one at a time and `dist/` is never cleaned first.** - `scripts/build`
validates the platform's expected artifacts before any rename and installs the staged set through
`install_stage`: previous manifest entries (including stale libraries) move to a backup, the new set
installs with rollback on any failure, and replaced entries move into `dist/.trash/` while
`.gpty-artifacts` records the installed set. Fixture: `build artifacts fixture` in
`scripts/tooling-smoke` (v1 install, failing v2 rename restores v1, clean v2 removes stale entries
into trash, missing `gpty.pck` fails before touching dist); `build template dirs fixture` still
covers the platform stub.

Commits: 46af156

## BUILD-302

**The safety check is silently skipped when the extension is missing.** - `scripts/bundle-media`'s
`macos_libs` now counts extension matches across both `libgpty_gdext*.dylib` globs and dies when
none is found, instead of skipping the absolute-path and `check-macos-minos` checks and reporting
success. Fixture: `bundle-media extension fixture` in `scripts/tooling-smoke` (missing extension is
refused; a valid extension passes).

Commits: 1df3c3e

## BUILD-303

**The dependency rewrite runs in a subshell and breaks on paths with spaces** - `scripts/bundle-media`'s
`macos_libs` captures `otool -L` output, parses full dependency paths with awk and a here-string
loop in the current shell, and runs `install_name_tool -change` outside any pipeline so failures
propagate under `set -e`. Fixture: `bundle-media deps fixture` in `scripts/tooling-smoke` (spaced
libav/libsw paths are rewritten intact, non-FFmpeg deps are ignored, and a failing `-change` fails
`macos-libs`).

Commits: dc8e871

## BUILD-304

**`ci-check` imports with PATH `godot` instead of the resolved `GODOT` binary** - closed 2026-12-15:
the import step now invokes `"$GODOT"`.

The gdext step resolved `GODOT="${GODOT:-$(command -v godot)}"` and passed it to the capture, demo
and GUT gates, but the import ran literal `godot` (`scripts/ci-check:1056`). With `GODOT` pointing
at a different binary and a PATH `godot` present, the PATH binary imported the project; with no PATH
godot, the step failed. The import now runs `"$GODOT" --headless --path godot --import`.

Test: `ci-check gdext library fixture` (`scripts/tooling-smoke`) runs with a minimal PATH that
carries no godot at all, sets `GODOT` to a logging fake, and asserts the fake receives `--import`.
OCR follow-up replaced hardcoded `/bin/bash` with the running `CI_BASH` and checks every symlinked
tool resolves.

Commits: c7c6aad, 6e45c41

## BUILD-305

**`check-github-settings` crashes on non-object or null API payloads** - closed 2026-12-15: every
fetched payload is type-checked and reported as a FAIL.

A ruleset, classic protection, environment, actions or repository response that was a list, string
or null, or a null nested field such as `conditions` or `protection_rules`, raised
AttributeError/TypeError and aborted with a traceback; an all-null response could skip every section
and report OK. `FETCH_FAILED` separates an endpoint error from a JSON null, a distinct
`RULESET_ABSENT` sentinel covers an absent ruleset, each section checks `isinstance(..., dict)` via
one `object_response` helper, and `field()`/`mapping()`/`listing()` guard nested chains and rule
lists.

Test: `check-github-settings API failure fixture` drives a fake `gh` returning `[]`, `"oops"`,
`null` and null nested fields, asserting exit 1, named FAILs (`main: covers the default branch`,
`release: response is an object`, `tag: response is an object`, `main classic: response is an
object`, `release: required reviewer`) and no traceback.

Commits: 7e7ce90, 1c11ac3

## BUILD-306

**`measure-cost` `die` prints its exit-status argument in the diagnostic** - closed 2026-12-16:
`die` prints only its message.

`die()` expanded `$*`, so every call passing a status appended it to the diagnostic (`measure-cost:
--release-dir measures one shipped build; --check and --stamp belong to the workspace 2`). It now
prints `$1` and keeps `exit "${2:-1}"`. Reproduced with `./scripts/measure-cost --check
--release-dir /tmp` (exit 2, diagnostic ends at `workspace`).

Test: `measure-cost die fixture` asserts the diagnostic is present and does not end in a trailing
status digit.

Commits: 98bd5b4, 3ad3eaa

## BUILD-307

**The four-skill session lifecycle runs as a factory loop, with an opt-in maintainer-approve mode** - filed
2026-12-15 and updated 2026-12-17 for the split lifecycle: a roadmap session is still a chain of
hand-driven steps across a human-started OMP session: `skill://gpty-session-plan` (branch off
current main, pick the head row and adjacent rows, write `TEMP/<slug>_PLAN.md`),
`skill://gpty-roadmap-task` (implement, scoped gates, branch OCR review, push as bot),
`skill://gpty-feature-wrap-up` (walk the docs mirrors; expected before closing),
`skill://gpty-session-close` (push `dev` as the bot and stop), the optional
`skill://gpty-session-retro` (file findings as rows), and `skill://gpty-merge` (open the `dev→main`
PR, watch the required checks, stop for maintainer approval, reset after the merge). Nothing chains
one round into the next: the queue drains only when a human opens a fresh OMP session and types the
canonical opening prompt again.

What exists today (measured against OMP 19.7.0 and the scripts at HEAD): OMP print mode (`omp -p`,
non-interactive) runs one session and exits, so a new process is a fresh context window;
`--output-schema FILE` makes the run end in a structured yield (strict mode exits 4 on a schema
violation), `--max-cost USD` stops at a spend cap (print mode exits 3), `--max-time` bounds wall
clock, `--auto-approve` skips tool approval prompts, `--wait-async` drains background jobs before
exit, and prompt files load with `@FILE`. `omp --mode rpc` exposes `new_session` and `clear_context`
if a warm process is ever preferred (`gpty-ai` already speaks that protocol). The queue and round
inputs are already durable outside context: `./scripts/roadmap next --json` is the queue pointer
(`--limit`, `--chain`, `--area`), closed rows carry `Commits:`/`Landed:`, `TEMP/` plans are
disposable working memory, and wrap-up or retro findings become rows at discovery, so a fresh
process loses nothing a round needs and no transcript history is required between rounds.

The gates are also already deterministic commands: the pre-push full `ci-check --stamped`,
`./scripts/ocr-review --from origin/main`, `./scripts/pr push` (bot push, splitting
workflow-touching commits to the maintainer key), `./scripts/pr open` (bot-authored PR),
`./scripts/pr checks <PR> --wait` (required set, names a wedged run), and `./scripts/pr land <PR>
--approve` (bot-author guard, maintainer approval through the local `gh auth token`, auto-merge
enqueue, merge wait, prune, post-merge runs). The ruleset requires the bot as last pusher and the
maintainer as approver, so the landing credential already exists locally.

Fix direction. Add `scripts/factory` (bash, `set -euo pipefail`, `--help`, sourceable pure helpers,
and `scripts/factory selftest` with PATH stubs for `omp`, `gh` and `git` in the style of `scripts/pr
selftest`). Register it in `scripts/ci-classes.env` `TOOLING_PATTERNS` and exercise it from
`scripts/tooling-smoke` (`bash -n` plus selftest), so an edit to it stays a tooling-class range;
`scripts/**` in `REUSE.toml` already covers the new files. One round is one fresh `omp -p
@scripts/factory-round.md` run. The round prompt is the canonical session-plan opening prompt (the
skill stays canonical; the prompt points at it) plus the strict order: plan the next row set, run
roadmap-task per row, run the session-diff OCR review, run feature-wrap-up (expected), run
session-retro when warranted (optional), run session-close to push `dev` and stop, then yield
`{status, rows, branch, commits, pr, blockers}` against a committed schema file (`status` in
`done|blocked|queue_empty|failed`; `pr` null unless a PR opened - a round ends at pushed `dev` and
never opens the `dev→main` PR). `skill://gpty-merge` is the separate maintainer-called step that
opens and watches the `dev→main` PR. The worker session must not call `scripts/pr land` or approve
its own PR: landing belongs to the driver so the gate sits outside the model.

Driver loop per iteration: refuse a dirty worktree or a checkout with a live round (one writer per
checkout; a lock under gitignored `TEMP/factory/`); read `./scripts/roadmap next --json` and exit 0
when no row is open; run the fresh OMP round with `--auto-approve --wait-async --output-schema`,
capturing the transcript tail and yielded JSON under `TEMP/factory/<timestamp>/` (never the repo
root, where untracked markdown fails `reuse lint`); on a yielded PR, re-check the local gates and
run `./scripts/pr checks <PR> --wait`, where a red required check stops the loop with the failing
job named and never reruns to fish for green; in default (handoff) mode print the round result
(commits on `dev`, and the paired `skill://gpty-merge` step for the merge to `main`) and stop for
the maintainer, as today.

`--autonomous`: after the round's required checks pass, the driver runs the merge step -
`skill://gpty-merge` opens the `dev→main` PR for the accumulated `dev` commits (row table from the
range's `Roadmap:` trailers), then the driver runs `./scripts/pr land <PR> --approve` (approves as
the maintainer from the local `gh auth token`, enqueues auto-merge, waits for the merge queue),
syncs `origin/main` back into `dev` per `skill://gpty-merge` §5, verifies the remote branch is gone
and `origin/dev` still exists, and starts the next fresh round. Advancement is gated on the merge
commit, not the model's report: a red gate, a schema violation (exit 4), the cost cap (exit 3), a
non-bot PR, a missing maintainer token or an unmergeable PR stops the loop with the reason and a
non-zero exit. `--rounds N` defaults to 1 and `--rounds 0` loops until the queue is empty or a stop
condition fires; `--model`, `--max-cost` and `--max-time` pass through per round; `--dry-run` prints
the exact `omp -p` command for the head row without running it.

Docs: add the factory section to `docs/content/docs/agents/roadmap-workflow.md` (flags, the
`--autonomous` contract, the single-writer rule, and that local plus remote gates are the
advancement criterion) and mirror the command in `CONTRIBUTING.md`'s command list.

Acceptance: `scripts/factory --help` documents every flag, and `scripts/factory selftest` proves an
empty queue exits 0 without invoking `omp`; one round invokes a stub `omp` with the schema,
cost-cap, time-limit and prompt-file arguments and parses the yielded result; a failing or
schema-invalid round propagates exit 4 and stops; `--autonomous` refuses to approve while checks are
red and calls `scripts/pr land <PR> --approve` only on green; a dirty worktree is refused before any
round starts; and `--rounds 0` stops when a stub round yields `queue_empty`. `scripts/factory
--dry-run` on a clean checkout prints the head row and the exact round command without invoking a
model. `python3 scripts/docs-check` and `./scripts/roadmap audit` pass after the doc edits;
`./scripts/build-docs` keeps `godot/docs.json` current.

## BUILD-308

**The Windows vcpkg FFmpeg port moved to 9.1 while media-deps pins 9.0.2, so a cold CI build fails** - found
2026-12-16 while landing PR #168: dropping the `vcpkg-ffmpeg-<os>-` restore-key fallback on the
Windows vcpkg cache forced a cold install, the runner's vcpkg installed `ffmpeg:x64-windows@9.1#3`
after a 20-minute source build (job 153764636488), and `scripts/media-deps` died with `vcpkg
installed ffmpeg 9.1, expected 9.0.2`. `scripts/media-deps` pins `VERSION="9.0.2"` and the
Linux/macOS FFmpeg tarballs are pinned to the same release. Prior Windows runs passed only because
they restored the cached `vcpkg-ffmpeg-Windows-9.0.2` tree, so cache eviction (or any key change)
breaks the cold Windows build today. Fix direction: pin the vcpkg FFmpeg port/baseline to 9.0.2 (or
reconcile `VERSION`, the Linux/macOS pins and the license/SBOM records on the new version) and
verify the `windows` job on a cold vcpkg cache.

Commits: bb4c643

## BUILD-309

**scripts/build mis-parses two-component engine versions** - measured 2026-12-16:
`scripts/build:213` reads the editor version with `cut -d. -f1-4`. Godot 4.8's `--version` is
two-component (`4.8.stable.official.<hash>`; the local Arch build prints
`4.8.stable.arch_linux.6b1d9928d`), so the cut yields `4.8.stable.official` or
`4.8.stable.arch_linux` where the export-template directory is named `4.8.stable` (built by
`scripts/install-godot`'s `install_templates` at `:138-150` as `f"{version}.{release}"`). The
template check then looks in a non-existent directory and `./scripts/build` fails on any 4.8 editor.
Latent today (the pin 4.7.2 is three-component; `cut -f1-4` yields `4.7.2.stable` correctly) and it
manifests at the 4.8 bump.

Fix: replace the cut at `scripts/build:213` with `awk -F. '{out=$1; for(i=2;i<=NF;i++){out=out"."$i;
if($i ~ /^(stable|beta|rc|dev|alpha)/) break} print out}'`, which yields `4.7.2.stable` for
`4.7.2.stable.official.<hash>` and `4.8.stable` for `4.8.stable.official.<hash>` and
`4.8.stable.arch_linux.<hash>`. The downstream `GODOT_RELEASE="${GODOT_VERSION/.stable/-stable}"`
(`:234`) then produces `4.8-stable`. Update the example comments at `:209` and `:233` to 4.8.

Test: in `scripts/tooling-smoke`, the stub godot's `--version` in
`check_build_template_dirs_fixture` (`:288`) and `check_build_artifacts_fixture` (`:433`) currently
echoes bare `$ver`; change it to echo `"$ver.official.stub"` and run each fixture over both
`ver=4.7.2.stable` and `ver=4.8.stable`, asserting the resolved template directory equals `$ver`.
The bare-version stub hides the bug (a 3-field `4.8.stable` survives `cut -f1-4`); the metadata
suffix exposes it.

Acceptance: `./scripts/tooling-smoke` passes with both version legs; after the bump row installs 4.8
templates, `GODOT=<4.8 editor> ./scripts/build` reaches the export with `GODOT_VERSION=4.8.stable`.

## BUILD-310

**Bump the pinned Godot engine to 4.8** - the uplift's pin change. `scripts/godot-version.json` is
the single source (`scripts/install-godot`, the CI jobs at `ci.yml:293,450,533` and
`release-build.yml:461,464`, and `scripts/bundle-sbom` read it; no workflow hardcodes a version).
Set `version` to `4.8`, `release` to `stable`, and the four archives to the 4.8-stable assets under
`https://github.com/godotengine/godot-builds/releases/download/4.8-stable/`, with the SHA512 values
from the official `SHA512-SUMS.txt` captured 2026-12-16: linux-x86_64
`Godot_v4.8-stable_linux.x86_64.zip` executable `Godot_v4.8-stable_linux.x86_64` sha512
3b56f9fe8f0ea24c9af9ed820d6f7897664aef4aa0fba5fa8cfc2ed6022782bba1a7a1ca69b940e680b0e942b3e154c651db1609c9eb9c96f31f2fad8352193b;
windows-x86_64 `Godot_v4.8-stable_win64.exe.zip` executable `Godot_v4.8-stable_win64.exe` sha512
77434f7784af1cdec189904028a8ba1fe491c101d95eed480f9fe09d960eb33c06bd1115b03f5ad70a644315973b869296eb1cc9b8be45940b0acce4a0dd9b7a;
macos-arm64 `Godot_v4.8-stable_macos.arm64.zip` (4.8 split the universal archive into arm64 and
x86_64) executable `Godot.app/Contents/MacOS/Godot` sha512
3df1db4f3b3ecfaf9d759166e3129881a3cf88e3c2ad9190cbd6d7831c42826aa13aa468e71d83c27368c6fabd0f5689b6902ce3ce350e60a04ac081ae8991b5;
export-templates `Godot_v4.8-stable_export_templates.tpz` sha512
1a9f118018565249d83751c9278940b08c1c00bf5c02951a55741a122cefed497fe7178832ec3818b3887f7adab03b0e4f07b0526080325292d2a08679f7e307.
Verify the macOS inner executable path by listing the zip after download and adjust the `executable`
field if 4.8 renamed it.

`godot/project.godot`: set `config/features=PackedStringArray("4.8")` at `:17`; under `[display]`
add `window/size/enable_toggle_fullscreen_shortcut=false` (4.8's built-in Alt+Enter and Ctrl+Cmd+F
fullscreen action would swallow a chord that must reach terminal panes; gPTY owns F11 and
Ctrl+Shift+M at `workspace.gd:307-308`); add a `[gui]` section with `common/auto_focus_strategy=0`
(Legacy) to make the pre-4.8 focus behavior explicit (the engine default for existing projects is
already Legacy=0; Balloon=1 is only the new-project template default, GH-120631, hint
Legacy,Balloon). Update the renderer-chain comment's "official 4.7.2 template" to 4.8 once the audit
row confirms the ANGLE static link.

No dependency bumps: gdext stays `godot 0.5.6` with `api-4-4` (runtime >= API guarantee; the
extension loads on 4.8 - the GUT suite ran with only the two app-side failures), GUT stays 9.7.1
(latest, ran on 4.8). Confirm a headless 4.8 launch stderr is free of GDExtension "already has
member" shadowing errors (4.8 GH-122751) and that no `godot/**/*.gd` calls the changed APIs
(`Image.compress` and `compress_from_channels` astc_format to profile, `ClassDB.can_instantiate`
global-class semantics, `DisplayServer.orientation_changed` int to enum) - grep found none
2026-12-16.

Doc mirrors in the same commit: `AGENTS.md:33` "Godot (4.7, ...)" to 4.8 (CLAUDE.md is a symlink);
`repo-map.md:160` "Godot 4.7 project" to 4.8; `CONTRIBUTING.md:6` "Godot 4.4+ (tested with 4.7.2)"
to "Godot 4.8 (tested with 4.8.stable)"; `./README.md:123` stack-table Godot 4.7.2 to 4.8;
`docs/content/wiki/gpty/contributing.md:50` template example 4.7.2 to 4.8 (rebuild the knowledge
bundle); `docs/content/docs/agents/testing.md:36` rewrite the pin note (the system Godot now matches
the pin; drop the 4.8-workaround clause once the two test-failure rows land);
`.agents/skills/gpty-session-plan/SKILL.md` Phase 0 drop the "set GODOT to the pinned 4.7.2 when the
system is 4.8" workaround. Dated "measured on 4.7.2" records stay as history.

Depends on the scripts/build version-parse row, the test_app_dialog row and the test_wiki_pane row
(the gate must be green on 4.8). Acceptance: `./scripts/install-godot --print-version` prints 4.8;
`./scripts/ci-check --summary` all pass on 4.8 with no GODOT override; `./scripts/build` exports
with the 4.8.stable templates; `python3 scripts/docs-check`, `./scripts/build-docs --check` and
`./scripts/roadmap audit` OK.

## BUILD-311

**Audit gPTY's engine surfaces on the 4.8 export** - post-bump verification of the surfaces a
headless suite cannot answer; depends on the engine bump row (needs the 4.8 export and templates).

AccessKit: run `./scripts/build` then `scripts/accessibility-probe` against the 4.8 export and read
the `a11y-values:` line (`text-interfaces`, `value-interfaces`, `marker-in-value`, `role-names`).
This answers the engine gate of future row TERM-55 ("an engine newer than 4.7.2 whose adapter
exposes a value or role path"). Pre-decided branch: if 4.8 carries a value or role path,
`./scripts/roadmap move TERM-55 v0.8.12` (the follow-up is to stop publishing text nodes where the
value now reaches AT) and update the `gpty-ui-review` skill's a11y-values note; if not,
`./scripts/roadmap record TERM-55 --append` a dated "4.8 tested, still not carried" paragraph and
leave it in future.md.

Windows renderer chain: list the 4.8 `export_templates.tpz` windows-template contents and confirm
ANGLE is still statically linked with no prefixed runtime DLLs (`libEGL`, `libGLESv2`, `D3D12Core`,
`d3d12SDKLayers`), so `application/export_angle` and `application/export_d3d12` stay 0. The windows
CI job's `smoke_pane_api.py --renderer-smoke d3d12 opengl3_angle` proves the Vulkan, D3D12/WARP,
OpenGL 3, ANGLE chain on 4.8. Update the `project.godot` renderer comment and the
`gpty-rendering-and-perf` skill if the template facts changed.

GDExtension: confirm the 4.8 export launches with no shadowing or member errors and the pane-API
smoke passes on all three platforms. Any new defect gets its own row (thread rule).

Acceptance: probe report recorded; TERM-55 moved or annotated; renderer-smoke green on the windows
job.

## BUILD-312

**Re-baseline the cost and GDScript perf ledger on 4.8** - the README cost table and the perf guides
are published claims tied to the measured engine; depends on the engine bump row (the 4.8 build).

Run `scripts/measure-cost` on the 4.8 build (GPU session, this machine's RTX 5070 Ti) and append the
new entry to `docs/data/cost-history.json` (the newest measured build owns the README figures);
update the `./README.md:128` cost-table environment and figures and the
`docs/content/docs/agents/testing.md:77` UI/UX figures where changed.

Run `godot --headless --path godot -s res://tests/bench/gdscript_probe.gd` on 4.8; update the
`gdscript-performance.md` numbers table (measured on 4.7.2 arch_linux 2026-11-15) where the 4.8
numbers differ, and the `gpty-rendering-and-perf` skill's "4.7.2-Verified" hot-path rules. Keep
4.7.2 numbers as dated history where they are records; the live "what costs" table takes the 4.8
measurement.

Acceptance: `scripts/measure-cost` rows recorded; `./scripts/render-cost-chart --check
--require-current` OK; `python3 scripts/docs-check` and `./scripts/build-docs --check` OK; the
README table matches the newest cost-history entry.

## BUILD-313

**Bump gPTY's oss-scanner enrolment to Godot 4.8** - the anthropics/oss-scanner enrolment
(`projects/gpty/Dockerfile`, external repository) pins Godot 4.7.2 with its SHA512 and is not synced
from this repository; depends on the engine bump row for the 4.8 hashes.

Per `.agents/skills/gpty-external-scanners/SKILL.md`: update the Dockerfile's Godot version and
SHA512 to the 4.8-stable linux archive `Godot_v4.8-stable_linux.x86_64.zip` sha512
3b56f9fe8f0ea24c9af9ed820d6f7897664aef4aa0fba5fa8cfc2ed6022782bba1a7a1ca69b940e680b0e942b3e154c651db1609c9eb9c96f31f2fad8352193b,
validate with `python3 tools/validate.py` in a clone, open a PR carrying the byte-exact OSS Scanner
terms acceptance line, satisfy the Terms, CLA, checklist and trusted-reporter checks, and confirm
the Build workflow's `tools/check --no-shell gpty` verdict. oss-fuzz needs no change (Rust-only, no
Godot pin). Update the skill's "pinned Godot 4.7.2 (SHA512 from ci.yml)" note to 4.8.

Acceptance: the external PR's Build workflow passes; the skill note matches.

## BUILD-314

**`scripts/install-cli` `--help` prints `set -euo pipefail`** - closed 2026-12-18: usage reads the
leading comment block and the help contract rejects body leaks.

Closed 2026-12-18.

- `scripts/install-cli` `usage()` now extracts the contiguous leading `#` comment block from `${BASH_SOURCE[0]}` with awk, stopping at the first non-comment line; `--help` prints through the coreutils line and no longer includes `set -euo pipefail`.
- The tooling help contract captures every derived help script's `--help` output and fails if any script prints `set -euo pipefail`, so the body-leak class is checked across all covered scripts.

Tests: `tooling usage error fixture` asserts install-cli's usage header and no `set -euo pipefail`;
the derived help loop in `scripts/tooling-smoke` runs the new `check_help` assertion for every help
script.

Commits: 10ee0ec

## BUILD-315

**`scripts/bot-token` reports every app/token API failure as auth or mint failure** - closed
2026-12-18: one request helper reports transport and HTTP status for all three API calls.

Closed 2026-12-18.

- Added `request()` around `curl -sS -o body -w '%{http_code}'`, returning the HTTP status in `REQUEST_CODE` with the body in a file and exiting with the endpoint label plus curl's diagnostic on transport failure.
- App lookup now reports `app lookup returned HTTP N` (status and bounded body) or `app lookup failed: ...` instead of blaming the app id/private key; token mint reports `token mint returned HTTP N` or `token mint failed: ...` instead of a generic message. Installation lookup keeps its 404 installation guidance.
- Token mint accepts any 2xx response (GitHub documents 201 Created), never dumps a success body (the freshly minted token), captures jq's stderr for a malformed 200 in the missing-token refusal, and prints a successful token.

Tests: `bot-token fixture` (`scripts/tooling-smoke`) adds stub app 500/transport, token
500/transport/201/success/missing/malformed-JSON cases and keeps the original installation modes.

Commits: 692dfd2, c76332b

## BUILD-316

**`scripts/docs-check` rejects duplicate-heading and percent-encoded fragments that build-docs accepts** - closed
2026-12-18: fragment lookup decodes percent escapes and duplicate suffixes follow build-docs's
collision map.

Closed 2026-12-18 (narrowed row).

- `docs-check` imports `urllib.parse.unquote` and checks link fragments with `unquote(frag)` against the anchor set, so `#hello%2Dworld` resolves like build-docs instead of failing on `slug(frag)`.
- `heading_anchors` uses build-docs's duplicate collision algorithm (`used` set plus per-base `seen` suffix): `Dup`, `Dup-1`, `Dup` yields `dup`, `dup-1`, `dup-2`.

Tests: the docs-check evidence fixture in `scripts/tooling-smoke` gains a fixture with
`#hello%2Dworld` and the `Dup`/`Dup-1`/`Dup` collision links.

Commits: aa8d0b7

## BUILD-317

**`scripts/install-cli` leaks its archive extraction temp directory** - closed 2026-12-18:
`resolve_bundle` runs in the parent shell so the cleanup trap sees `TMP_EXTRACT`.

Closed 2026-12-18.

- `resolve_bundle` now assigns its result to the global `RESOLVED_BUNDLE` instead of printing the path from a command-substitution subshell; `install_bundle` consumes it directly. `TMP_EXTRACT` (and `ARCHIVE_HINT`) are therefore visible to the parent's EXIT trap, which removes `gpty-install.*` after success or failure.

Tests: the install-cli integrity fixture runs a verified archive install under a private `TMPDIR`
and asserts no `gpty-install.*` remains; the archive extraction/verify cases in `install-cli sweep
fixture` continue to pass.

Commits: 8501a4b

## BUILD-318

**`scripts/media-deps` accepts lossy `components.txt` parses** - closed 2026-12-18: CR-stripping
parser rejects duplicates, empty values and continuation lines.

Closed 2026-12-18.

- Replaced `component()`'s `sed | head -1` with a CR-stripping Bash parser that reads every line, counts matches for the key, and fails with a clear diagnostic on a missing key, a duplicated key or an empty per-key value.
- Added `validate_components()` rejecting any non-comment line that is not one of the `decoders`/`demuxers`/`parsers` `key = value` lines, so continuation lines and stray text no longer pass silently; valid CRLF files parse without a trailing carriage return in configure arguments.

Tests: `media-deps sweep fixture` (`scripts/tooling-smoke`) adds duplicate-key, continuation-line,
empty-value and CRLF-empty-value rejection cases plus a CRLF components file that reaches configure
with all three `--enable-*` lists and no `\r`. The full fixture suite passes (253 ok on the
session's last run).

Commits: 746ef6b

## BUILD-319

**`scripts/clean`: 3 verified sweep findings (3 medium, 0 low)** - confirmed medium/low findings
from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim verified
against the current file), listed for batch fixing:

- :91-96 [medium/bug] `detect_ss` rejects only rows with fewer than five fields; a socket path containing whitespace splits into more fields, truncating `$5`, so `LISTENING` misses the live path and `clean_socket`'s exact `grep -Fqx` match fails and removes it.
- :99-104 [medium/bug] `detect_lsof` returns failure on any non-zero `lsof` exit, but `lsof` exits 1 when no files match; `LIVE_DETECT` then stays false and every socket clean is skipped on lsof-only hosts.
- :150-154 [medium/bug] only trailing slashes are normalised before the exact listener comparison; macOS `/var` and `/tmp` symlinks make listener tools report `/private/...` paths, so a live socket is not matched and is removed.
- Verified mechanisms; consequences inferred from the cited code.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 91689e7

## BUILD-320

**`scripts/ci-check`: 2 verified sweep findings (2 medium, 0 low)** - confirmed medium/low findings
from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim verified
against the current file), listed for batch fixing:

- :174-187 [medium/bug] `validate_summary_dir` passes raw `$dir` to the shared-directory `case`; trailing slashes, `/./`, `/../` or doubled slashes bypass the `/`, `$HOME`, `$REPO_ROOT`, `$tmp_root` and `/tmp` blocklist instead of matching a canonical path.
- :212-216 [medium/security] the legacy-shape branch accepts any owned directory whose entries all end in `.log` or are named `results` and then the caller runs `rm -rf` on it; pointing `CI_CHECK_LOG_DIR` at an unrelated step-log directory wipes it.
- Verified mechanisms; consequences inferred from the cited code.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 7d341e8

## BUILD-321

**`scripts/check-conflict-markers`: 1 verified sweep finding (1 medium, 0 low)** - confirmed
medium/low findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15;
each claim verified against the current file), listed for batch fixing:

- :99,109-118 [medium/bug] `candidate_files()` returns `git ls-files --cached` entries; when a listed path is absent from the work tree, `path.open` raises `OSError`, the gate appends `cannot read` to `unchecked` and exits 1, failing a clean sparse checkout or local unstaged delete with no marker to fix.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 571a0d2

## BUILD-322

**`scripts/check-log-hygiene`: 2 verified sweep findings (1 medium, 1 low)** - confirmed medium/low
findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim
verified against the current file), listed for batch fixing:

- :273-284 [medium/bug] the contiguity walk tests only `comment_lines`; a code line with a trailing comment is non-blank in the comment view, so a `// log-ok:` marker above that code line still waives a later `log::` call, contradicting the docstring, and the selftest lacks this case.
- :224-226 [low/maintainability] `comments_only()` has no caller: `violations_text()` calls `lex_views()` directly and the selftest exercises only `strip_comments`/`lex_views`, leaving dead helper code that can drift.
- Verified mechanisms; consequences inferred; the missing selftest member is the check to add.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 9f9f1cf

## BUILD-323

**`scripts/demo-compose`: 1 verified sweep finding (1 medium, 0 low)** - confirmed medium/low
findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim
verified against the current file), listed for batch fixing:

- :459-463 [medium/security] per-frame validation checks only that `file` is a non-empty string before joining it into `raw_dir / "frames" / file`; an absolute path or `../` escapes `frames/` and a later `Image.open` reads an arbitrary local image into the published asset.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 0abc604

## BUILD-324

**`scripts/docs-check`: 6 verified sweep findings (3 medium, 3 low)** - closed 2026-12-18: parsing
matches build-docs, Commits lines are scanned across the block, and unreadable inputs report once.

Closed 2026-12-18. All six findings fixed.

- `strip_code` and `heading_anchors` follow build-docs's CommonMark fence/code-span rules and its exact `^#{1,6} (.+)$` ATX rule on raw lines outside fenced code; closing hashes stay in the slug. An unclosed fence is reported as a problem instead of silently treating the rest of a file as code.
- Every detail block line is scanned for `Commits:` metadata: an open/dropped/won't-fix row with a mid-block line fails, and a closed row needs exactly one trailing line.
- `list_dir` caches a copy of each directory listing so one unreadable directory is reported once and callers cannot mutate the cache; the split-page loop calls `list_dir(d)` before checking `_UNREADABLE_DIRS`, so its guard suppresses spurious links-missing-page errors; `ANCHORS` is built after reading and excludes unreadable markdown files.

Tests: the docs-check evidence fixture (`scripts/tooling-smoke`) adds closing-hash/indented/quoted
headings, unmatched-backtick link leakage, an unclosed fence, mid-block and duplicate `Commits:`
lines, an unreadable roadmap directory, a missing agents directory and a non-UTF-8 markdown file.

Commits: 8baa3f7, e2cd5ce

## BUILD-325

**`scripts/bundle-media`: 2 verified sweep findings (1 medium, 1 low)** - confirmed medium/low
findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim
verified against the current file), listed for batch fixing:

- :68-81 [medium/bug] the guard requires only one `libav*.so*` and one `libsw*.so*` path, unlike `scripts/media-deps.prefix_is_complete`, so a stale/partial prefix with a single matching library can satisfy the guard and bundle an incomplete FFmpeg set; the `ldd` check is skipped when `ldd` is unavailable and does not cover Windows.
- :70-78 [low/bug] a dangling `libav*.so*` or `libsw*.so*` symlink satisfies `[ -L "$av" ]`, sets `matched_av`/`matched_sw` and is copied with `cp -a`, leaving a broken link in the bundle.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 7148c47

## BUILD-326

**`scripts/bundle-sbom`: 3 verified sweep findings (2 medium, 1 low)** - confirmed medium/low
findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim
verified against the current file), listed for batch fixing:

- :594-602 [medium/test] the `empty` fixture has only `payload/only-dirs/nested` and no `embedded/`; `build()` fails either at the new `payload_files` check or at missing embedded content, and the test catches any `SystemExit`, so deleting the intended payload-files emptiness check still leaves the test passing.
- :613-626 [medium/test] `link_stage` has no `embedded/` tree, so `build()` exits with `not staged: ...` even if the symlinked-directory check is removed; the test asserts only `SystemExit` and does not pin the symlink diagnostic.
- :554 [low/test] the self-test always calls `build(..., workspace={...})`, so the production default `workspace=None` -> `workspace_crate_names()` route and its glob/name parsing are never exercised.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 76bea6f

## BUILD-327

**`scripts/accessibility-probe`: 2 verified sweep findings (2 medium, 0 low)** - confirmed
medium/low findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15;
each claim verified against the current file), listed for batch fixing:

- :327-335 [medium/bug] `role_probe` becomes false on any `DBusException` from `GetRoleName`, including transient `NoReply`/timeout or vanished-node errors, not just an adapter that lacks the role method; every remaining node then reports no role in the report-only output.
- :117-119,130-134 [medium/bug] lock fd 9 is opened without close-on-exec and is inherited by the launched app and Python walker; `restore()` kills only `$APP_PID`, so a surviving pane or grandchild keeps the flock and the next probe times out with exit 3.
- Verified mechanisms; consequences inferred.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: f10214f

## BUILD-328

**`scripts/ocr-review`: 3 verified sweep findings (2 medium, 1 low)** - confirmed medium/low
findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim
verified against the current file), listed for batch fixing:

- :245 [medium/bug] `2>"$mirror/head-build.err"` creates the error file inside the mirror git work tree before the subshell runs `git add -A`, committing a stray empty file into the head diff; the redirect also creates the file on the success path and leaves it when the pass is skipped.
- :239-241 [medium/bug] the head mirror loop writes `$mirror/<dir>/<file>.py` without the base loop's `mkdir -p`; an added or renamed `.gd` file in a directory absent from the base mirror makes the redirect fail under `set -e` and skips the advisory GDScript pass for the whole changeset.
- :45-49 [low/bug] the option-value validator only rejects an empty `$2`; a flag in value position (for example `--model --strict`) is consumed as the model name and the flag is dropped instead of being rejected.
- Verified mechanisms; consequences inferred.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 9b5c125

## BUILD-329

**`scripts/gut-check`: 1 verified sweep finding (1 medium, 0 low)** - confirmed medium/low findings
from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim verified
against the current file), listed for batch fixing:

- :268-284 [medium/bug] on Windows `signal_tree` passes the MSYS job PID from `$!` to `taskkill //PID` (which expects a native Windows PID), and `|| true` swallows the failure; only the MSYS `kill` reaches the root, so the tree-kill that should reap pane children never runs, while the signal fixture skips this path on MINGW/MSYS/CYGWIN.
- Mechanism verified in code; platform consequence inferred.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: fa46d0e

## BUILD-330

**`scripts/install-godot`: 2 verified sweep findings (1 medium, 1 low)** - confirmed medium/low
findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim
verified against the current file), listed for batch fixing:

- :119-139 [medium/bug] `download()` catches `HTTPError`, `URLError` and `OSError` but not `http.client.HTTPException` subclasses such as `IncompleteRead` or `BadStatusLine` raised on truncated or malformed responses; those escape the retry wrapper as an uncaught traceback instead of a retry or clean `install-godot:` error.
- :204-210 [low/bug] `unpack_macos_templates` opens `macos.zip` with `zipfile.ZipFile` on the cached template fast path without catching `BadZipFile`/`OSError`, so a truncated or corrupt cached archive raises an uncaught traceback instead of a clean diagnostic.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 8542d3d

## BUILD-331

**`scripts/install-rust`: 2 verified sweep findings (1 medium, 1 low)** - confirmed medium/low
findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim
verified against the current file), listed for batch fixing:

- :97-126 [medium/bug] the awk components parser is not scoped to `[toolchain]`, never resets `in_array` on a new section header, and never prints an opened `components = [` array that lacks a closing `]`; with the trailing `|| true`, a malformed or truncated array silently installs a toolchain with no components.
- :63-66 [low/bug] `--target` requires two arguments but does not reject an empty value (unlike `--manifest-path`), so `--target ""` is appended and passed to `rustup target add`.
- Verified mechanisms; consequences inferred.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 5c0b3f3

## BUILD-332

**`scripts/release-preflight`: 2 verified sweep findings (1 medium, 1 low)** - confirmed medium/low
findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim
verified against the current file), listed for batch fixing:

- :199-230 [medium/bug] `run()` sets `start_new_session=True` on the gate but handles only `subprocess.TimeoutExpired`; an untrapped `KeyboardInterrupt` or SIGTERM to the preflight shell leaves the gate and its grandchildren running detached until the timeout.
- :210-230 [low/maintainability] the timeout handler discards `TimeoutExpired.stdout`/`stderr` (and the second `communicate()` result) and returns only the timeout message, so the FAIL line omits the partial gate output that other failures show.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 47dd215

## BUILD-333

**`scripts/render-cost-chart`: 2 verified sweep findings (1 medium, 1 low)** - confirmed medium/low
findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim
verified against the current file), listed for batch fixing:

- :330-338 [medium/bug] `validate_ledger()` accepts JSON float values, but when an integral delta comes from a float `delta`, the branch evaluates `f"{delta:+d}"` and `format(20.0, "+d")` raises `ValueError: Unknown format code 'd'`, crashing the render.
- :474-478,521-525 [low/bug] `--record` and `--check` catch only `FileNotFoundError` (and `JSONDecodeError` for the measurement), so `IsADirectoryError` or `PermissionError` from `record.read_text()` or `OUT.read_text()` escape as tracebacks instead of the existing clean diagnostics.
- Verified mechanisms; consequences inferred. Pre-existing unqueued full-sweep thread (not one of the 110 merge-scan findings): `--check --record FILE` is accepted and `--record` unconditionally sets `mode = "render"` at :496, so it rewrites the ledger and SVG instead of checking them; it should be tracked and fixed with this row or separately.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 1ce9299

## BUILD-334

**`scripts/roadmap`: 4 verified sweep findings (1 medium, 3 low)** - confirmed medium/low findings
from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim verified
against the current file), listed for batch fixing:

- :914-931 [medium/bug] `git rev-list --all` stdout is consumed to EOF before `proc.stderr.read()`; a child writing more than the pipe buffer to stderr deadlocks, and an exception in the loop leaves the Popen child and pipes unclosed.
- :142-147 [low/bug] `Section.clean()` checks the trailing `Commits:` line before popping trailing blank/whitespace-only lines, so a body ending in `Commits: ...` followed by a whitespace-only line emits the metadata as body text and `commit_line()` returns None.
- :82-92 [low/bug] rollback failures while restoring replaced files are swallowed by a bare `pass`; if a restore fails the ledger is left half-updated and the caller only sees the original replace error, with no hint that rollback was incomplete.
- :1008 [low/maintainability] `cmd_selftest` has a function-local `import tempfile` while the module already imports `tempfile` at line 18; the local import is redundant dead code.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 93090ba

## BUILD-335

**`scripts/backfill-cost-history`: 1 verified sweep finding (1 medium, 0 low)** - confirmed
medium/low findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15;
each claim verified against the current file), listed for batch fixing:

- :95-105 [medium/bug] the `.pck`-parent fallback accepts a directory whose basename has no version-shaped `gpty-v...-linux...` name; `scripts/measure-cost`'s `resolve_release_dir()` extracts `RELEASE_VERSION` from that basename and exits 3, so the plan prints a directory that can never be measured.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 4dcf13c

## BUILD-336

**`scripts/bot-token`: 2 verified sweep findings (0 medium, 2 low)** - closed 2026-12-18: the JWT
goes through a 0600 curl config and `stat` is a required prerequisite.

Closed 2026-12-18. Both findings fixed.

- `Authorization` and `Accept` headers now live in a 0600 curl config (`$tmp/curl-auth.conf`) passed with `--config` from the shared request helper, so the installation JWT never appears in curl's argv (`/proc/<pid>/cmdline`, `ps`).
- Added `stat` to the required-tool loop (exit 3 when missing). A mode read failure (empty output from both `stat -c` and `stat -f`) now warns that the key mode could not be read and must be 0600 instead of accepting the empty string in the permission check.

Tests: `bot-token fixture` (`scripts/tooling-smoke`) logs curl argv and config content and asserts
Authorization/Bearer never reaches argv while the config carries both headers; the no-stat PATH
exits 3 naming `stat` (and the fixture fails loudly if any prerequisite symlink cannot be built),
and a failing `stat` stub emits the mode warning.

Commits: 8feaa5c, 7ab183a

## BUILD-337

**`scripts/dev-linker`: 1 verified sweep finding (0 medium, 1 low)** - confirmed medium/low findings
from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim verified
against the current file), listed for batch fixing:

- :43-49 [low/maintainability] the `--check` and `--write` conflict branches duplicate the same diagnostic text verbatim, and the `MODE == print` guard rejects a repeated identical flag (for example `--check --check`) with the mutually-exclusive diagnostic even though no conflicting mode was chosen.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 0b4c737

## BUILD-338

**`scripts/install-cli`: 1 verified sweep finding (0 medium, 1 low)** - closed 2026-12-18: a
non-symlink `current` is refused before the bundle is copied.

Closed 2026-12-18.

- `install_bundle` validates a non-symlink `$ROOT/current` immediately after computing the target version, before `mkdir`/`cp` and before executing the bundle binary; without `--force` the refusal leaves no new `$ROOT/<version>` directory behind while `current` and BIN are untouched. The post-copy replacement branch remains for `--force`, and the shared refusal message lives in `refuse_non_symlink_current`.
- The sibling `$BIN/<binary>` regular-file refusal for binaries the bundle will link is preflighted at the same point instead of after the copy, and the later loop only links.

Tests: `install-cli sweep fixture` (`scripts/tooling-smoke`) asserts the refused non-symlink-current
install left no `1.2.3` version directory behind and a regular `BIN/gpty` is refused before any
install-root mutation; its existing `--force` replacement and idempotency cases still pass.

Commits: af71a1a, 4ee4376

## BUILD-339

**`scripts/media-deps`: 1 verified sweep finding (0 medium, 1 low)** - closed 2026-12-18: an
interrupted download removes its partial tarball and releases the lock.

Closed 2026-12-18.

- Track the per-PID download path in `PART_FILE` and the curl child in `CURL_PID`; curl runs as a waited child and INT/TERM traps exit 130/143 so the EXIT cleanup kills a still-running download, removes any `*.part.*` file and releases the FFmpeg lock. `PART_FILE` is cleared only after a successful `mv` to the final tarball path.

Tests: `media-deps interrupt fixture` (`scripts/tooling-smoke`) runs a stubbed download that writes
a partial and blocks, sends SIGTERM, requires exit 143, and asserts no `.part.*` file and no
`dist/ffmpeg/.lock` directory remain.

Commits: f05c194

## BUILD-340

**`scripts/release-watch`: 2 verified sweep findings (0 medium, 2 low)** - confirmed medium/low
findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim
verified against the current file), listed for batch fixing:

- :507-518 [low/security] an explicit `--dir` only rejects symlinks and foreign ownership; a pre-existing user-owned group/other-writable directory passes, allowing another local user to tamper with files between download and checksum/archive verification.
- :158-159 [low/bug] `--interval` and `--timeout` both use argparse `type=positive_int`, so argparse already rejects zero or negative values before `cmd_watch` runs; the guard is unreachable and is placed after the network `find_run()` lookup.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: 39f5924

## BUILD-341

**`scripts/render-capabilities`: 2 verified sweep findings (0 medium, 2 low)** - confirmed
medium/low findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15;
each claim verified against the current file), listed for batch fixing:

- :117-119 [low/bug] validation deliberately rejects non-string or empty `id`/`statement`/`status`, but an empty `row` passes because the check is `isinstance(row, str) and row and ...`; `vault_files()` then creates a `rows/.md` note and emits a dangling `[[rows/...]]` wikilink.
- :59-64 [low/bug] `load()` catches `json.JSONDecodeError` for malformed catalogues but not `UnicodeDecodeError` from `path.read_text(encoding="utf-8")`, so a non-UTF-8 catalogue escapes as a traceback instead of a `RenderError`.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: c268216

## BUILD-342

**`scripts/pr`: 2 verified sweep findings (0 medium, 2 low)** - confirmed medium/low findings from
the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim verified against
the current file), listed for batch fixing:

- :267-279 [low/maintainability] `queue_state` discards stderr from both `gh` and `jq` and ends with `|| true`, so an auth, rate-limit or missing-jq failure is indistinguishable from `queue=none` and the timeout advice misleads.
- :269-272,281-286 [low/bug] only `queue_state` validates the PR number as a positive integer; `cmd_wait`/`wait_pr` pass the caller-supplied argument to `merge_runs`, which interpolates it into the jq program (`contains("pr-$pr-")`), so a non-numeric or branch-style PR argument can break or inject the jq expression.
- Verified mechanisms; consequences inferred.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: ac436b4

## BUILD-343

**`scripts/ci-classes.env`: 1 verified sweep finding (0 medium, 1 low)** - confirmed medium/low
findings from the 2026-12-17 merge-scope OCR scan (basalt Qwen4-35B-A3B, ocr v1.14.15; each claim
verified against the current file), listed for batch fixing:

- :34-37,123-129 [low/documentation] `EMBEDDED_ASSET_PATTERNS=('crates/*/skills/*')` matches every file type under `crates/*/skills/*` although the comment describes embedded markdown, and `scripts/docs-stamp`'s `docs_path()` (:45-51) omits the `is_embedded_asset()` exclusion used by `ci-check` and `classify-changes`, so a staged embedded skill markdown file still triggers docs bundle rebuilds.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. Fix
top-down, one member per commit where independent; reproduce the failure mode before changing code.

Commits: cd8dda0

## BUILD-344

**`scripts/roadmap_lib.py`: 1 verified sweep finding (0 medium, 1 low)** - closed 2026-12-18:
`commit_line()` ignores trailing blank/whitespace-only lines.

Closed 2026-12-18.

- `roadmap_lib.commit_line()` pops trailing whitespace-only lines before testing the last line against `COMMIT_LINE`, so a body ending in `Commits: ...` followed by a blank or spaces-only line still returns its metadata line; a `Commits:` line followed by prose still returns None.

Tests: `roadmap_lib commit_line fixture` (`scripts/tooling-smoke`) covers trailing spaces/tabs/blank
lines, prose after Commits and an empty body.

Commits: 1c9b5f7

## BUILD-345

**`scripts/ui-capture`: 2 confirmed low review findings (0 medium, 2 low)** - confirmed low findings
from the 2026-12-18 session OCR scan of `origin/dev..HEAD` (open-code-review v1.14.15 on basalt
Qwen4-35B-A3B; mechanisms verified against the current code), clustered for a follow-up fix:

- :316-320 [low/maintainability] The negative compile probe derives its class from one hard-coded source file `godot/scenes/ui/ui_motion.gd`; moving or renaming that file makes `ui-capture --check` (and `scripts/ci-check`) fail on the probe even while the load gate is healthy. Consider deriving the class name from any project `class_name` source, keeping the hard failure only when none exists.
- :318-320 [low/maintainability] Deriving any project class does not guarantee the class whose compile fails on missing autoloads (currently `UiMotion` references `SettingsManager`); a refactor can silently point the probe at a leaf class. Keep that coupling explicit or check the source references an autoload.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced. The
pinning fixture now uses a stub `RenamedMotion` class.

Commits: 780a6e6

## BUILD-346

**`scripts/media-deps`: 1 confirmed low review finding (0 medium, 1 low)** - confirmed low finding
from the 2026-12-18 session OCR scan of `origin/dev..HEAD` (open-code-review v1.14.15 on basalt
Qwen4-35B-A3B; mechanism verified against the current code), filed for a follow-up fix:

- :52 [low/maintainability] `validate_components` hardcodes the key alternation `(decoders|demuxers|parsers)` while `component()` and the configure step read `DECODERS`, `DEMUXERS` and `PARSERS` separately. Adding or renaming a component key needs edits in several places, and a stale alternation reports an "unexpected line" instead of the intended key error. Derive the accepted keys and the three component calls from one list.

Mechanism verified against the cited code; consequence inferred.

Commits: 9190434

## BUILD-347

**`scripts/docs-check`: 1 confirmed low review finding (0 medium, 1 low)** - confirmed low finding
from the 2026-12-18 session OCR scan of `origin/dev..HEAD` (open-code-review v1.14.15 on basalt
Qwen4-35B-A3B; mechanism verified against the current code), filed for a follow-up fix:

- :118 [low/maintainability] `code_spans`, `fence_open`, `lines_of`, `FENCE` and the duplicate-suffix rule in `heading_anchors` duplicate `scripts/build-docs`'s CommonMark/anchor implementation verbatim. The anchor gate and the bundle builder must stay byte-for-byte in step, so a fix applied to one copy silently makes `docs-check` accept or reject a fragment the other resolves differently. Extract the shared rules into one helper module or one exported implementation.

Mechanism verified: the helpers are copied in `scripts/docs-check` and `scripts/build-docs`;
consequence inferred.

Commits: 4412104

## BUILD-348

**`scripts/ocr-review` `--help` prints the script body and an unknown option starts a review** - found
2026-12-18 while extending the tooling help contract from BUILD-314. `scripts/ocr-review --help`
prints the script body including `set -euo pipefail` (`usage` slices a fixed physical line range of
`$0`), and `scripts/ocr-review --definitely-not-an-option` is not rejected with exit 2: it resolves
a review range and reaches the ocr CLI's unknown-flag error with exit 1. `scripts/ocr-review` is
currently in the `help_exempt` list in `scripts/tooling-smoke` because it fails that contract.

Fix: derive help from the leading comment block, reject unknown options with exit 2 before any range
or ocr setup, and remove `scripts/ocr-review` from `help_exempt` so the derived help contract covers
it. Test: the generic help and unknown-option loops in `scripts/tooling-smoke`.

Commits: 9b5c125

## BUILD-349

**`scripts/clean` exits 1 instead of 2 for an unknown option** - found 2026-12-18 while auditing the
tooling help contract from BUILD-314. `scripts/clean --definitely-not-an-option` prints `unknown
argument` through `die` and exits 1; the tooling help contract requires unknown options to exit 2 so
a parse error is distinguishable from a gate finding. `scripts/clean` is currently in the
`help_exempt` list in `scripts/tooling-smoke`.

Fix: use the parse-error path (exit 2) for the unknown-argument branch and remove `scripts/clean`
from `help_exempt`; test via the generic unknown-option loop in `scripts/tooling-smoke`.

Commits: 91689e7

## BUILD-350

**`scripts/ui-sandbox`: 3 confirmed review findings (1 medium, 2 low)** - confirmed findings from
the 2026-12-18 final session OCR scan (`TEMP/ocr-review-dev-20261218-141602.json`, open-code-review
v1.14.15 on basalt Qwen4-35B-A3B; mechanisms verified against the cited code), clustered for a
follow-up fix:

- :113-122 [medium/bug] The seven-subdirectory check conflates a wrong path shape (refuse) with a sandbox of ours whose subdirectory was pruned or already removed; the latter leaks the sandbox and prints a misleading "unexpected sandbox path" warning, and a nonexistent sandbox path also warns. Keep the strict shape gate, but treat a missing/incomplete sandbox as safe to remove or distinguish the messages.
- :60 [low/maintainability] `GPTY_SANDBOX_ROOT` is set by init but not recorded in `GPTY_SANDBOX_SAVED`, so cleanup unsets it unconditionally, deviating from the file's contract to put back exactly what init found if a caller had it set.
- :104-106 [low/bug] When the recorded root is `/` (`TMPDIR=/` at init), the pattern expands to `//gpty-ui.*` and the trailing-slash branch strips `/` to an empty prefix, so a valid sandbox under `/` is refused and leaked. Normalize while preserving `/` and match both spellings.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 37b61bf

## BUILD-351

**`scripts/ui-capture-check`: 2 confirmed low review findings (0 medium, 2 low)** - confirmed low
findings from the 2026-12-18 final session OCR scan (`TEMP/ocr-review-dev-20261218-141602.json`,
open-code-review v1.14.15 on basalt Qwen4-35B-A3B; mechanisms verified against the cited code),
clustered for a follow-up fix:

- :320-322 [low/bug] The "previous run" heuristic keys on the mere presence of directories named `first`/`second`/`perturbed`/`unpinned`; an unrelated directory that happens to contain one (for example `docs/first/`) has entries deleted. A marker file written by the script would make the ownership decision authoritative.
- :309 [low/bug] The `--keep` root comparison uses bash's logical `$ROOT` path while `KEEP` is canonicalized with `realpath -m`, so invoking through a symlinked repository path bypasses the repo-root refusal. Canonicalize both sides before comparing.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 469c141

## BUILD-352

**`scripts/install-cli`: 2 confirmed low review findings (0 medium, 2 low)** - confirmed low
findings from the 2026-12-18 final session OCR scan (`TEMP/ocr-review-dev-20261218-141602.json`,
open-code-review v1.14.15 on basalt Qwen4-35B-A3B; mechanisms verified against the cited code),
clustered for a follow-up fix:

- :261 [low/style] `local b` inside `install_bundle` repeats `b` already declared by the function-local `local src=$1 ver dst b`; drop the redundant declaration.
- :296 [low/maintainability] After the early non-symlink `current` refusal, the later branch's `!FORCE` path is unreachable for a stable path (only `--force` replaces); reduce the block to the `FORCE` replacement or document the race guard.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 13169cf

## BUILD-353

**`scripts/bot-token`: 3 confirmed low review findings (0 medium, 3 low)** - confirmed low findings
from the 2026-12-18 final session OCR scan (`TEMP/ocr-review-dev-20261218-141602.json`,
open-code-review v1.14.15 on basalt Qwen4-35B-A3B; mechanisms verified against the cited code),
clustered for a follow-up fix:

- :204 [low/maintainability] A 2xx token response without a usable `.token` falls into the refusal without the HTTP status; `2>"$tmp/token.err"` also truncates the same file `request()` used for curl's stderr, discarding a transport diagnostic before jq's message lands there. Include `$REQUEST_CODE` and use a distinct jq stderr file.
- :106 [low/maintainability] `request()` mixes two error contracts: transport failures `exit 1` inside the helper while HTTP failures return via global `REQUEST_CODE`; document the top-level-only contract or return a transport status code instead of exiting.
- :125 [low/maintainability] HTTP-failure reporting (`detail=$(<file); detail=${detail:0:400}; printf ...; exit 1`) is copy-pasted for app, installation and token mint; a companion `report_http <label> <body-file>` would keep the formatter in one place (and also bound the transport detail).

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 26f6f9d

## BUILD-354

**`scripts/media-deps`: trailing component whitespace reaches FFmpeg flags** - confirmed low finding
from the 2026-12-18 final session OCR scan (`TEMP/ocr-review-dev-20261218-141602.json`,
open-code-review v1.14.15 on basalt Qwen4-35B-A3B; mechanism verified against the cited code), filed
for a follow-up fix:

- :63 [low/bug] The strict components parser strips a trailing CR but never trims surrounding whitespace from the value, so trailing spaces or tabs after a component list still reach FFmpeg verbatim in `--enable-*` arguments. Trim the value or reject stray trailing whitespace with a clear diagnostic.

Mechanism verified against the cited code; consequence inferred.

Commits: 9190434

## BUILD-355

**`scripts/tooling-smoke`: 7 confirmed review findings (1 medium, 6 low)** - confirmed findings from
the 2026-12-18 final session OCR scan (`TEMP/ocr-review-dev-20261218-141602.json`, open-code-review
v1.14.15 on basalt Qwen4-35B-A3B; mechanisms verified against the cited code), clustered for a
follow-up fix:

- :178 [medium/maintainability] The broader awk duplicate-function detector also sees function definitions inside heredocs (embedded fixture-generated scripts), while the comment still says "top-level definition"; a script that defines a helper both at top level and inside a heredoc would trip a bogus duplicate.
- :4243 [low/maintainability] The release-watch audit fixture's skip note goes to stderr, but `check` captures both streams and only prints them on failure, so a local skip looks like `ok` with the notice swallowed.
- :9442 [low/test] The media-deps interrupt fixture's fixed 50 x 0.1 s wait can miss a slow lock/stamp/curl start and hard-fail the gate; use a wall-clock deadline (for example ~30 s) and skip/fail with a clear timing diagnostic.
- :9450 [low/test] On the interrupt fixture's detection-failure path only the media-deps shell is killed; its backgrounded stub curl keeps looping and writing into the source tree the EXIT trap is about to remove. Record/reap the grandchild.
- :185 [low/test] The new awk duplicate detector requires `{` on the same line whereas the old grep matched a header wherever the brace was; a `foo()` with the brace on the next line is no longer reported and the fixture only exercises same-line forms.
- :771 [low/maintainability] The new bot-token error cases re-inline the `env PATH=... HOME=... bash scripts/bot-token` invocation and assertions eight times instead of extending the existing helper, so fixture environment changes need edits in many places.
- :11018 [low/style] `sandbox_path` in the ui-sandbox fixture is assigned without `local`, leaking a global into the gate shell; declare it local like the fixture's other variables.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 3735b47

## BUILD-356

**`scripts/docs-check`: 4 confirmed low review findings (0 medium, 4 low)** - confirmed low findings
from the 2026-12-18 final session OCR scan (`TEMP/ocr-review-dev-20261218-141602.json`,
open-code-review v1.14.15 on basalt Qwen4-35B-A3B; mechanisms verified against the cited code),
clustered for a follow-up fix:

- :93-94 [low/maintainability] `list_dir` returns a fresh `list(cached)` on a cache hit but the shared cached object on a cache miss; return a copy on both paths so the no-mutation contract is uniform.
- :238 [low/performance] `lines_of` computes `code_spans` for every non-fenced line, but `heading_anchors` only checks `coded is True` and discards the span list; a fence-only iterator would avoid the per-line allocation on large detail pages.
- :570-571 [low/maintainability] A closed row with one non-trailing `Commits:` line reports "needs exactly one `Commits:` line" even though the count is right and the line is misplaced; distinguish the missing/duplicate count from the non-trailing placement.
- :565-566 [low/bug] `commits` is collected from the raw detail block, so an example `Commits: ...` line inside a fenced code block counts as metadata for open/closed rows; scan the code-stripped block like the screenshot check does.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 4412104

## BUILD-357

**`scripts/pr push`'s maintainer leg leaks `GPTY_GIT_TOKEN_FILE` into `tooling-smoke`** - reproduced
2026-12-24 while pushing a workflow commit from dev (`scripts/pr push`, newest commit touching
`.github/workflows/**`, pushed range classifying as code).

- `scripts/pr` `push` runs the workflow-touching commit as `GIT_ASKPASS=scripts/git-askpass-token GPTY_GIT_TOKEN_FILE=$mt GPTY_BOT_TOKEN_FILE= git push https://…`. The pre-push hook runs `scripts/ci-check --stamped` inside that environment, and `scripts/tooling-smoke`'s `check_git_askpass_token_fixture` (`scripts/tooling-smoke:7524`) sets only `GPTY_BOT_TOKEN_FILE`/`GPTY_GIT_TOKEN` with `env VAR=…` — the inherited `GPTY_GIT_TOKEN_FILE` takes precedence in `scripts/git-askpass-token`, so the helper prints the maintainer token where the fixture expects `bot-token` and the full gate dies with "git-askpass-token returned the wrong bot credential".
- Trigger conditions: `scripts/pr push` with a maintainer leg (newest workflow-touching commit not yet on the remote) AND a push range classifying `tooling` or `code` (the full gate runs tooling-smoke; the docs-only class does not, which is why the earlier `--fast`/docs runs passed).
- Workaround used: push the workflow commit over HTTPS with a throwaway `GIT_ASKPASS` script that reads a 0600 token file directly (no `GPTY_*` exported, so the hook environment is clean), then push the remaining non-workflow commit with `scripts/pr push` (bot leg) or `--reclaim` for the last-pusher rule.
- Fix: clear inherited credential variables (`env -u GPTY_GIT_TOKEN -u GPTY_BOT_TOKEN -u GPTY_GIT_TOKEN_FILE -u GPTY_BOT_TOKEN_FILE …`) in the askpass fixture (and audit sibling fixtures for the same assumption), with a regression case that sets `GPTY_GIT_TOKEN_FILE` in the outer environment and runs the fixture; additionally consider having `scripts/pr` namespace the maintenance token instead of reusing the helper's public variable.

Commits: 3735b47

## BUILD-358

**`scripts/tooling-smoke`: 6 confirmed review findings (3 medium, 3 low)** - confirmed findings from
the 2026-12-23 merge-scope OCR scan (`TEMP/ocr-review-dev-20261223-222458.json`, open-code-review
v1.14.15 on basalt Qwen4-35B-A3B; mechanisms verified against the cited code), clustered for a
follow-up fix:

- :239 [medium/bug] `for f in ${shell_scripts[@]+"${shell_scripts[@]}"}` is unquoted, so the expansion word-splits and pathname-expands; a script path with a space or glob character breaks the loop. Quote the empty-safe form as `"${arr[@]+"${arr[@]}"}"`.
- :334 [medium/bug] `python_scripts` uses the same unquoted expansion as :239.
- :4565 [medium/bug] the second `help_scripts` loop (the unknown-option `check_fails`) uses the same unquoted expansion as :239.
- :4562 [low/maintainability] the first `help_scripts` loop uses the same unquoted expansion as :239.
- :4555 [low/test] `check_help` asserts exit 0 and the absence of `set -euo pipefail` but never that a usage header was printed, so a `usage()` that degenerates to empty output passes the whole help contract; it also re-implements the `ok`/`FAIL` bookkeeping instead of routing through `check`.
- :45 [low/bug] `stamp_dirty_left=1` is meant to leave a caller's un-backupable `.gate-stamp-dirty` alone, but `check_ci_stamp` runs `rm -f .gate-stamp-dirty` mid-run, so the fixture deletes the marker anyway and cleanup's guard only stops a re-create.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 3735b47

## BUILD-359

**`scripts/media-deps`: 2 confirmed review findings (1 medium, 1 low)** - confirmed findings from
the 2026-12-23 merge-scope OCR scan (`TEMP/ocr-review-dev-20261223-222458.json`, open-code-review
v1.14.15 on basalt Qwen4-35B-A3B; mechanisms verified against the cited code), clustered for a
follow-up fix:

- :63 [medium/bug] `validate_components` and `component()` accept `key [space] = value`, while `crates/gpty-media/tests/build_recipe.rs:19` parses the same file with `line.strip_prefix(&format!("{name}="))`; a `components.txt` written with spaces around `=` passes the script and panics the Rust recipe test ("components.txt has no decoders= line"). Make the accepted grammar identical on both sides.
- :64 [low/maintainability] `validate_components` skips only whole-line `#` comments and passes the captured value verbatim, so an inline comment (`decoders=h264 # ...`) survives into the configure flags (trailing whitespace is BUILD-354); reject or strip it in the parser.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 9190434

## BUILD-360

**`.github/workflows` nightly: 2 confirmed low review findings (0 medium, 2 low)** - confirmed
findings from the 2026-12-23 merge-scope OCR scan (`TEMP/ocr-review-dev-20261223-222458.json`,
open-code-review v1.14.15 on basalt Qwen4-35B-A3B; mechanisms verified against the cited code),
clustered for a follow-up fix:

- :.github/workflows/nightly.yml:234 [low/security] `Attest build provenance` passes `subject-path: dist/*`, which binds whatever the downloaded `gpty-release-dist` artifact holds rather than the enumerated shipped set; a file later added to `dist/` would be attested without a `SHA256SUMS` entry. Enumerate the shipped paths per `steps.assets.outputs.macos`.
- :.github/workflows/release-build.yml:670 [low/documentation] On the degraded path the SBOM lists only the Linux and Windows targets while the nightly release still serves the previous `gpty-macos.zip`, and nothing in the SBOM records the omitted macOS targets; stamp the reduced scope into the document.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 0508bd6, c51c684

## BUILD-361

**`crates/gpty-core/src/escstring.rs`: `osc_len` duplicates the `osc` payload length (0 medium, 1 low)** - confirmed
finding from the 2026-12-23 merge-scope OCR scan (`TEMP/ocr-review-dev-20261223-222458.json`,
open-code-review v1.14.15 on basalt Qwen4-35B-A3B; mechanism verified against the cited code):

- :76 [low/maintainability] `osc_len: Option<usize>` and `osc: Vec<u8>` encode the same fact (a string is open plus how many payload bytes it holds); every exit path has to keep both in sync, and `term::feed_parser`'s out-of-band parser reset makes a divergence easy to introduce. Model open state and payload as one `osc: Option<Vec<u8>>`.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: c30aefa

## BUILD-362

**`scripts/ui-capture-check` `--keep` accepts `$HOME` and shared temp roots** - confirmed finding
from the 2026-12-23 merge-scope OCR scan (`TEMP/ocr-review-dev-20261223-222458.json`,
open-code-review v1.14.15 on basalt Qwen4-35B-A3B; mechanism verified against the cited code):

- :309 [low/security] the repo-root refusal only checks `/` and `$ROOT`; `--keep ~` or `--keep /tmp` passes, and the previous-run cleanup then runs `rm -rf` on the generic per-run names (`first`, `second`, `perturbed`, `unpinned`, `*-first.log`, ...) an unrelated directory may hold. Refuse `$HOME` and shared temp roots, or at least warn when `--keep` names a shared directory.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 469c141

## BUILD-363

**`scripts/bot-token`: `chmod` is missing from the prerequisite list (0 medium, 1 low)** - confirmed
finding from the 2026-12-23 merge-scope OCR scan (`TEMP/ocr-review-dev-20261223-222458.json`,
open-code-review v1.14.15 on basalt Qwen4-35B-A3B; mechanism verified against the cited code):

- :38 [low/maintainability] `chmod` is used by the config-header code (`chmod 600 "$AUTH_CONFIG"`) but the prerequisite loop gates only `tr`, `rm`, `dirname` and `stat`; add it so the exit-3 contract covers every external command the script invokes.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 26f6f9d

## BUILD-364

**`scripts/docs-check`: `HEADING_RE` carries no `re.M` while the name invites whole-text use** - confirmed
finding from the 2026-12-23 merge-scope OCR scan (`TEMP/ocr-review-dev-20261223-222458.json`,
open-code-review v1.14.15 on basalt Qwen4-35B-A3B; mechanism verified against the cited code):

- :230 [low/maintainability] `HEADING_RE` is only `HEADING_RE.match(line)`d line by line and carries no `re.M`; the name mirrors `roadmap_lib.SECTION_RE` (used whole-text), so a future `finditer(text)` would silently match only line 1. Rename it or add `re.M`.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 4412104

## BUILD-365

**`scripts/bundle-sbom`: the ANSI strip matches only SGR sequences (0 medium, 1 low)** - confirmed
finding from the 2026-12-23 merge-scope OCR scan (`TEMP/ocr-review-dev-20261223-222458.json`,
open-code-review v1.14.15 on basalt Qwen4-35B-A3B; mechanism verified against the cited code):

- :145 [low/maintainability] `ANSI_ESCAPE = re.compile(r"\x1b\[[0-9;]*m")` strips SGR only; any other CSI sequence leaked into the cargo tree inventory (`\x1b[2K`, `\x1b[?25l`) survives, makes `CRATE_LINE` fail, and turns the release into a hard "unreadable crate inventory line" failure. Match any CSI terminator.

Each member: mechanism verified against the cited code; consequence inferred unless reproduced.

Commits: 76bea6f

## BUILD-366

**The 2026-12-24 sweep OCR review's medium findings** - confirmed medium findings from the session
review of the BUILD sweep (`TEMP/ocr-review-dev-20261224-110107.json`, open-code-review v1.14.15 on
basalt Qwen4-35B-A3B, 43 files, 53 comments: 3 high - fixed in the same session - 17 medium, 33
low). Each claim was read against the cited code; consequences inferred unless reproduced. Listed
for batch fixing, medium first:

- `scripts/media-deps:385` [medium/bug] the version probe is best-effort (`2>/dev/null || true`)
and reads only `version`/`version-string`: a missing jq, an unparsable `ports/ffmpeg/vcpkg.json` or
a `version-semver`/`version-date` manifest silently skips the baseline pin and lets the install
build the wrong FFmpeg. Die when jq is absent or the manifest cannot be read, and read all four
version fields (a manifest carries exactly one of `version`, `version-string`, `version-semver` or
`version-date`).
- `scripts/media-deps:392` [medium/bug] the baseline pin moves `$VCPKG_ROOT` irreversibly (a
shared checkout has `--depth 1` fetch + detached checkout with no record of the prior ref);
record/save the previous HEAD and restore or refuse when the checkout is not detached/clean.

- `scripts/check-uid-pairs:179` [medium/bug] the docstring promises exit 2 for a git/layout
failure, but `self_test()`'s end-to-end part calls git with `check=True` unwrapped: a missing `git`
raises a traceback instead of the documented exit 2.
- `scripts/release-preflight:251` [medium/bug] the SIGTERM/SIGINT handler calls `os._exit()`,
which skips flushing: under a block-buffered CI log pipe every PASS line printed so far is dropped.
Flush `sys.stdout`/`sys.stderr` before `os._exit`.
- `scripts/accessibility-probe:352` [medium/bug] keeping `role_probe` on for a non-UnknownMethod
failure removes the one-refusal cap and the warning is unbounded across the interface walk;
bound/summarize the warning (e.g. count once, cap lines).
- `scripts/ui-capture:338` [medium/bug] the coupling test strips only whole-line comments, so a
token match inside an inline comment or string satisfies "this class's code uses an autoload". Scan
comment-stripped code or anchor on a member reference.
- `scripts/ocr-triage:229` [medium/bug] `write_results()` runs inside the model-call `try` whose
`except (OSError, ValueError)` treats a checkpoint-write failure (disk full, read-only dir) as a
model failure and may blindly retry; write the checkpoint outside the call's exception scope or
distinguish write errors.
- `scripts/ocr-triage:115` [medium/bug] `--resume` accepts any prior JSON array whose entries
carry `id_key`; nothing ties it to the same `--input` (an entry already carries a different
schema/prompt version). At minimum require every resumed entry's id to exist (already checked) and
document/validate the expected shape or record a fingerprint of the input/instructions.
- `scripts/pr:387` [medium/bug] `wait_pr` maps only `qrc -eq 2`/`-eq 3`; any other non-zero rc
from `queue_state` falls through to the empty-queue branch. Treat every non-zero rc as unknown.
- `scripts/pr:273` [medium/bug] `cmd_status` still calls `queue_state ... || true`, so the new
rc 3 "queue state unknown" is reported as `none`; propagate it like `wait_pr`.
- `scripts/bundle-sbom:484` [medium/bug] `comment` is not a field of SPDX 2.3's `CreationInfo`;
the spec-defined place for free text is `creationInfo.creatorComment` (tag-value `CreatorComment`).
The existing `--note` self-test pins the wrong key.
- `scripts/clean:105` [medium/bug] the path reconstruction joins `$5..NF-3` with single spaces,
while awk splits on spaces and tabs and never rebuilds the original separators. Use a
separator-preserving reconstruction (e.g. `match`/`substr`) or document the limitation and reject
tabs.
- `scripts/clean:114` [medium/bug] lsof's exit status 1 means "an error occurred" as well as
"nothing matched"; accepting rc 1 as an empty listener list can treat a real detection failure as
"no live listeners" and remove live sockets. Distinguish by output/err or drop the lsof fallback
when ss is missing.
- `scripts/tooling-smoke:223` [medium/bug] the heredoc scan matches `<<TAG` anywhere on a line,
including comments and quoted strings (the file's own comment at :2352 carries `<<'PY'`). Skip
matches in comments/strings or anchor to unquoted shell heredoc positions.
- `scripts/gut-check:165` [medium/bug] the third compile-failure marker is `Failed to load
script` while Godot reports `ERROR: Failed loading resource: res://...` for a failed script load
(the fixture's fake-godot emits the former). Match both wordings and pin the engine wording in the
fixture.
- `scripts/tooling-smoke:3386` [medium/bug] the contract block `exec_module`s `scripts/docs-check`,
which has no `__main__` guard: importing runs the whole scan (subprocess `git` calls and
`sys.exit`). Guard docs-check's main body or run it as a subprocess in the fixture.

The 33 low findings remain in the same report; fold whichever are cheap into this row.

## BUILD-367

**Eleven tooling scripts still sit outside the help/exit-2 contract** - measured in the 2026-12-24
defect review (v0.8.9..HEAD, 269 fixes, 60.3% of 446 commits): `scripts/tooling-smoke`'s derived
help contract exempts 18 scripts (`help_exempt`, scripts/tooling-smoke:5701). Probing the exempt
check scripts with `--definitely-not-an-option` on 2026-12-24: `scripts/check-capabilities`,
`scripts/check-conflict-markers`, `scripts/check-ffi-surface`, `scripts/check-test-guards` and
`scripts/check-theme-tokens` ignore it, run the default check and exit 0 - a typo'd CI invocation
passes silently; `scripts/check-log-hygiene` and `scripts/check-macos-minos` exit 2 on an unknown
option but answer `--help` with exit 2. The mechanism is the BUILD-349 one (91689e7): an invocation
error that reaches neither the user nor the gate.

Fix direction: the seven check scripts adopt the house Python pattern
(`scripts/audit-probes.py:884`: `print(__doc__)` for `-h`/`--help`, exit 2 with a named message for
unknown arguments, existing flags like `--selftest` preserved) and leave `help_exempt`; the derived
contract then asserts them. Eleven remain: `scripts/accessibility-probe`, `scripts/build`,
`scripts/bundle-media`, `scripts/bundle-sbom`, `scripts/install-hooks`, `scripts/lint-workflows`,
`scripts/mcp-registry`, `scripts/media-deps`, `scripts/screenshot-gpty`,
`scripts/smoke_pane_api.py`, `scripts/ui-sandbox`. Each either adopts the contract and leaves the
list, or is classified in it as a sourced library/harness with a one-line reason. Read the argument
parsing of the side-effectful scripts (build, bundle-media, bundle-sbom, media-deps,
screenshot-gpty, ui-sandbox, accessibility-probe) before probing them - never a junk-argument
invocation that does work.

Acceptance: `help_exempt` holds only classified exceptions, and the derived contract asserts every
adopted script's `--help` (exit 0, non-empty usage, non-blank first line) and unknown-option exit 2.
The derivation already forces every new shebang script to be checked or classified, so the list can
only shrink; the gate is `./scripts/tooling-smoke` (the `tooling` step of `scripts/ci-check`).

Progress 2026-12-24: dd92a33 adopted the contract for the seven check scripts
(check-capabilities, check-conflict-markers, check-ffi-surface, check-log-hygiene,
check-macos-minos, check-test-guards, check-theme-tokens) and removed their exemptions;
probes rc 0/2, tooling-smoke exit 0 (299 checks). Eleven scripts remain.

## BUILD-368

**fix-forensics' no-test metric misses the tooling harness** - measured 2026-12-24 (defect review,
default `--no-test` range): 65 of 72 fixes "touched no test path", but `TEST_PATH`
(scripts/fix-forensics:77) matches only `tests/` dirs and `*_test.*` files - not
`scripts/tooling-smoke`, where the tooling fixes land their regression fixtures (22 of the
v0.8.9..HEAD range's fixes touched it, the top hotspot). A fix that added a fixture to the harness
is reported as test-less, so the metric undercounts exactly the class of fix this release range is
made of. `skill://gpty-defect-review` frames the rate as context, not a target - but a context
figure that mislabels the harness is wrong, not imprecise.

Fix direction: add `scripts/tooling-smoke` to `TEST_PATH` as an exact-path alternative (the harness
is one file with inline fixtures, not a `tests/` dir), and name it in the `--no-test` docstring so
the definition is discoverable. Do not widen further without a measured instance:
`scripts/ui-capture-check` and the bench harnesses are gates whose fixes are gate fixes; whether
their inline assertions count is the row's open question, answered by re-running `--no-test` and
reading the delta, not by guessing.

Acceptance: a fix commit that touches `scripts/tooling-smoke` counts as touched-test; `--no-test`
re-run over the same 100-commit range reports the corrected figure beside the old 65/72 in this
section; `python3 scripts/fix-forensics --check --since v0.8.9` still exits 0.

## BUILD-369

**The GUT gate silently runs a mismatched system Godot when GODOT is unset** - filed 2026-12-24
after GUI-264/GUI-265 were misfiled as defects: the defect-review session's pre-push gate ran with
system Godot 4.8, and the two failures it reported are the documented 4.8-only GUT failures
(testing.md's GUT-gate bullet names `test_app_dialog` and `test_wiki_pane`; both pass on the pinned
4.7.2). `scripts/gut-check:148` resolves `GODOT="${GODOT:-$(command -v godot)}"` and never compares
the resolved binary against `scripts/godot-version.json` (pin 4.7.2), so a gate run without the
export silently tests the wrong engine and its failures read as code defects. Fix direction:
gut-check (and ci-check's GUT step) reads the pin; when the resolved binary's `--version`
major.minor differs, auto-resolve the installed pinned binary (`scripts/install-godot`'s dest
convention, `$HOME/.local/opt/godot-<version>/`) or fail fast with a message naming
`scripts/install-godot editor --dest DIR`; never silently run the wrong engine. Acceptance: with
system 4.8 on PATH and no GODOT export, the gate uses 4.7.2 (or refuses with the install recipe);
`tooling-smoke` covers the resolution.

## BUILD-370

**Roadmap domain mutations share one validation library** - `scripts/roadmap` currently combines CLI
transport with ledger parsing and mutation, while the `.board` projection will need the same
invariants without invoking a subprocess for each operation. Extract lossless ledger reads and
validated domain operations into `scripts/roadmap_lib.py`, leaving the CLI as a thin adapter. This
is a behavior-preserving prerequisite, not a storage migration.

One implementation must own stable IDs, exact open/done/dropped/wontfix states, row-order priority,
title/detail agreement, commit provenance, Hugo metadata, open counts, release selection, 768-byte
limits, and audit/release-check validation. Preserve all current command output and error/refusal
behavior. Do not add an in-progress status, map dropped and wontfix together, move detail sections
between areas, or let a future UI close/edit index rows without domain authorization.

Expand `scripts/roadmap selftest` and library fixtures for every status, malformed references,
duplicate IDs, title mismatch, provenance, counts, and ordering. Record before/after JSON/output
parity for next, stats, audit, and release-check on the real ledger. Acceptance: the selftest,
`./scripts/roadmap audit`, and `python3 scripts/docs-check` pass with no queue/detail diff beyond
the code extraction. Projection generation and writer cutover are separate rows.

## BUILD-371

**Roadmap .board projection reproduces every existing Hugo source** - BUILD-370 supplies shared
domain semantics and CORE-60/61 the board source model and byte-round-trip writer. Create the
complete candidate `roadmap/` ledger: canonical `roadmap/roadmap.board`, chain `.board` files,
details, and screenshots, plus deterministic `scripts/roadmap sync-docs` generation of `ROADMAP.md`
and `docs/content/docs/roadmap/**`. Emit `board_version: 1`, `read_only: true`, and `detail_edit:
prose_only` in the root and every chain board. Index rows and nested board cards are read-only;
linked detail prose is guarded rather than read-only. Depends on CORE-60, CORE-61, and BUILD-370. Do
not switch existing writers or expose the projection in the GUI yet.

Define an explicit lossless adapter for `⬜`, `✅`, `🚫`, and `❌`; no in-progress state and no merged
dropped/wontfix value. Preserve every ID, row position, title, detail section, commit list, reason,
release heading/prose, Hugo title/weight, screenshot reference, section prose, and public link. Do
not preserve historical generated-table whitespace, line wrapping, or other formatting quirks in
`.board`: the normalized generator owns presentation. Cover hand-wrapped prose, varying table
spacing, and `future.md`'s table without a preceding `##` release heading. Add the new `roadmap/**`
REUSE coverage and generated-source notices in this row. GUI detail editing is limited by the
prose-only contract; no Kanban index add/close/status/title/order operation is introduced.

Acceptance is semantic and deterministic, not a byte comparison with pre-migration Hugo whitespace:
empty global ID-set/order/status/title/detail/Commits diffs; identical next, stats, audit, and
release-check results; clean `python3 scripts/docs-check` and `cd docs && hugo`; and a second
generator run byte-identical to the first normalized output with zero drift. Both Python and Rust
exercise the shared `crates/gpty-core/tests/fixtures/kanban/` corpus, and Python-emitted boards must
parse and byte-round-trip through CORE-60/61 before sync-docs succeeds. Golden fixtures include all
statuses, the concrete sigil/escaping grammar, read-only index/prose-only detail policy, malformed
IDs, title mismatch, stale mirrors, and drift refusal. Writer/CI cutover remains BUILD-372, so this
row cannot strand the project on two writable ledgers.

## BUILD-372

**Roadmap writers and CI consume only the .board ledger** - BUILD-371 proves a semantically lossless
deterministic candidate projection. Switch `scripts/roadmap` and the shared domain library to mutate
only `roadmap/`; generated Hugo/README files have no hand-edit path. Update docs-check, build-docs,
docs/setup.sh, check-capabilities, capability evidence paths, ci-classes, release/docs workflows,
and affected guides together so every reader and gate names the same source of truth.

`sync-docs` runs after domain mutations and in release/docs workflows; `--check` fails stale
generated output before commit/CI. Preserve stable AREA-N links and all existing CLI
commands/refusals. No Kanban index status/title/close mutation is introduced. Existing CLI domain
operations retain their validated staging/refusal behavior, but this row claims no new crash-atomic
cross-file transaction: authoritative domain writes complete before deterministic regeneration,
interruption leaves generated drift visible, and Kanban never invokes those multi-file domain
mutations. Guarded detail-prose writes use CORE-62's one-file transaction and cannot alter index
rows, ID headings, title prefixes, or Commits provenance.

Repeat the complete pre/post semantic evidence on the real repository: empty global
ID/order/status/title/detail/Commits diffs, identical next/stats/audit/release-check results, valid
capability evidence, successful add/move/record/close dry-run fixtures, clean docs-check and `cd
docs && hugo`, and a second generator run byte-identical to the first normalized output. Do not
require equality with historical generated whitespace or wrapping. Re-run the shared Rust/Python
`.board` conformance corpus after every domain-operation fixture so Python-written source still
parses and round-trips through the Rust reader/writer. Acceptance: roadmap selftest/audit,
docs-check, Hugo build, build-docs, check-capabilities, cross-language conformance, and sync drift
tests pass. The projected board is ready for read-only index browsing in GUI-274 and guarded
detail-prose editing in GUI-276.
