---
name: gpty-live-gui-smoke
description: "Verify a gpty change against the real app: launch the GUI headless in a sandbox, drive it with the gpty CLI, sample RSS and Performance monitors, check shutdown/persistence, time an interaction in a windowed run, triage a low-FPS/renderer report, and get a backtrace if it crashes."
---

# gPTY live GUI smoke

> **When NOT to load:** Pure unit logic or contract tests covered by `cargo test` / `./scripts/gut-check`, or static PNG capture audits (`gpty-ui-review`).

Use when a change must be proven against the running app (PTY behavior, IPC surface, scrollback, flood/RSS, idle frame caps, pane lifecycle, shutdown) rather than in unit tests. `python3 scripts/smoke_pane_api.py` covers the published pane API; this recipe is for *ad-hoc* verification.

## Sandboxed Headless Recipe

```bash
ROOT="$(git rev-parse --show-toplevel)"
TMP="$(mktemp -d)"
export XDG_DATA_HOME="$TMP/data"          # sandbox user:// (history.db, settings, workspaces)
export GPTY_SOCKET="$TMP/gpty.sock"       # sandbox both sockets (event socket derives from it)
export GPTY_SECRET="smoke-secret"         # every client must present it

( cd "$ROOT" && cargo build -p gpty-gdext -p gpty --quiet )
mkdir -p "$ROOT/godot/bin"
ln -sf ../../target/debug/libgpty_gdext.so "$ROOT/godot/bin/libgpty_gdext.linux.x86_64.so"

( cd "$ROOT" && exec godot --headless --path godot >"$TMP/godot.log" 2>&1 ) &
for _ in $(seq 1 60); do "$ROOT/target/debug/gpty" daemon status --json >/dev/null 2>&1 && break; sleep 0.5; done
sleep 1.5                                  # first frame + IPC poll settle

GPTY="$ROOT/target/debug/gpty"
ID="$("$GPTY" new-pane -t terminal --json | jq -r '.result.pane_id')"
"$GPTY" inject "$ID" --text 'echo MARKER' --json >/dev/null
"$GPTY" pane-wait "$ID" --pattern 'MARKER' --timeout-ms 15000 --json   # {"result":{"matched":true}}
"$GPTY" pane-read "$ID" --lines 50 --json | jq -r '.result.text'
"$GPTY" kill-pane "$ID" --json >/dev/null
```

RSS sampling off the **real** Godot pid (the `&` above is a subshell — `$!` is not Godot):

```bash
GODOT_PID="$(pgrep -f 'godot --headless --path godot' | head -1)"
rss_mib() { awk '/VmRSS/{printf "%d", $2/1024}' "/proc/$GODOT_PID/status"; }
```

`/proc/$PID/maps` is denied unless the process is dumpable (`crates/gpty-core/src/hardening.rs` clears `PR_SET_DUMPABLE`): launch with `GPTY_ALLOW_DEBUG=1` when inspecting mapped libraries. Always resolve PIDs from the OS (`pgrep -n -f ...` + `/proc/$PID/comm`), never `$!`, and kill cleanly so the socket does not outlive the test.

## Shutdown / Exit Claims

Check all three axes independently (`process::exit` passes the first and fails the rest):
1. **Reply:** `daemon stop --json` returns exit 0 with a JSON result (not `empty response`).
2. **Teardown:** `$XDG_DATA_HOME/godot/app_userdata/gPTY/` writes `settings.json` and `workspaces.json`.
3. **Buffered data:** The pane's last output reaches `history.db` (check with `sqlite3`).

Watch the shell stderr line too — a crashing GUI prints `Segmentation fault (core dumped)` *after* the exit status, while `wait` reports only the CLI's exit code.

## Crash Backtraces, Timing & Low-FPS / Idle Triage

See [references/crash-and-timing.md](references/crash-and-timing.md) for:
- Batch `gdb` backtraces (`tokio-rt-worker` `?? ()` unmapped-library symptom)
- Windowed interaction timing (`switch_bench.gd` pitfalls, `InputEventKey` `unicode` requirement, attribution rules)
- Low-FPS & idle-power triage (`[renderer]` software check, `Performance` monitors, `SubViewport` `UPDATE_DISABLED` verification — pair with `gpty-rendering-and-perf`)
- Input-death triage (mouse-tracking vs starvation: the Shift discriminator, `/proc` thread deltas when ptrace is blocked, lifetime-average `%CPU` trap)

## Gotchas (Each Cost a Debugging Round)

- **Never `pkill -f 'godot --headless --path godot'`** while `./scripts/ci-check` may be running: it kills CI's smoke GUI (`ConnectionRefusedError` in `smoke_event_client.py`). Kill by pid.
- **Sandboxed data** lives in `$XDG_DATA_HOME/godot/app_userdata/gPTY/` (`history.db` + `-wal`/`-shm`). Read WAL-backed rows with `sqlite3`, not `cat`.
- **A size or layout claim needs a window:** `godot --headless` leaves the root viewport at `0×0`, so every tile is `0×0` and terminals start at `24×80`. Use windowed `godot --path godot` or `scripts/ui-capture` for geometry claims.
- **Core `warn`+ logs reach Godot's console** (`diagnostics.rs` forwards `WARNING: [gpty_core::…]`); `info`/`debug` from core crates do not appear unless raised to `warn`.
- **SIGTERM/SIGKILL run no teardown:** only Godot's quit path (`--quit-after`) and GDScript `_exit_tree` hooks run (where `_terminal` has already left the tree — hook without `is_inside_tree()`).
- **Single-instance per socket:** two sandboxes run side by side only when both `GPTY_SOCKET` and `user://` are redirected.

## Cheaper Committed Harnesses First

- `python3 scripts/smoke_pane_api.py` — published pane API end to end (`ci-check`).
- `cargo run --release -p gpty-core --example flood_probe -- <seconds>` — throughput, store lag, RSS without GUI.
- `godot --headless --path godot -s res://tests/bench/draw_bench.gd` — render cost (`forced_us`, `row_us`, `overlay_us`; `BENCH_FLOOD=1` / `BENCH_SPARSE=1` with `--max-fps 60`).
- `godot --path godot --disable-vsync -s res://tests/bench/switch_bench.gd` — windowed workspace-switch cost (`cold` vs steady median).
- `godot --path godot --disable-vsync -s res://tests/bench/spawn_bench.gd` — windowed pane-spawn scaling up to `SPAWN_BENCH_MAX` (default 64).
- `godot --headless --path godot -s res://tests/bench/graph_bench.gd` — wiki link graph `WorkerThreadPool` build & layout cost.
