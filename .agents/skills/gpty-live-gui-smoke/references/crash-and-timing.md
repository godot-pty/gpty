# Crash Backtraces, Interaction Timing & Low-FPS Triage

Reference for [gpty-live-gui-smoke](../SKILL.md).

## Getting a Backtrace from a Crash

`gdb` in batch mode, with the trigger driven from a second shell:

```bash
cat > "$TMP/gdb.cmds" <<'EOF'
set pagination off
set confirm off
run
thread apply all bt 14
info threads
quit
EOF
( cd "$ROOT" && exec gdb -batch -x "$TMP/gdb.cmds" --args godot --headless --path godot >"$TMP/gdb.log" 2>&1 ) &
# then poll `gpty daemon status`, do the pane work, trigger the quit, wait for gdb
```

Frames in `?? ()` at a `0x7fff…` address, on a thread named `tokio-rt-worker` (or any gpty thread), mean the thread was executing code from an **unmapped** library — i.e. Godot unloaded the GDExtension while our threads lived in it. The extension pins itself with `RTLD_NODELETE` (`pin_library`, `InitStage::Core`); if that ever gets removed or a new platform is not covered, this is what it looks like.

## Timing an Interaction

"Switching workspaces is slow" becomes a number here. The cost is synchronous GDScript plus the frame it delays, so headless cannot measure it (no draw, no compositor round-trip), and one repetition is not a number (measured 2026-11-09: the first switch after launch was 551 ms, every later one 63-75 ms).

1. **Keep the reporter's layout, sandbox the rest.** Copy their store under a private `XDG_DATA_HOME` (`cp -r ~/.local/share/godot/app_userdata/gPTY …`) and delete `history.db` from the copy — a store copied while the live app holds it can answer `file is not a database`, and since v0.8.1 the sandbox moves that copy aside as `history.db.corrupt` (one warning, burying real ones, and the copied scrollback is unusable anyway).
2. **Isolate both sockets** with `GPTY_SOCKET` (the event socket derives from it); otherwise the live GUI owns the default path and this instance quits at startup.
3. **Run it in a window:** `env -u WAYLAND_DISPLAY DISPLAY=:0 godot --path godot --display-driver x11 --position 60,60`.
4. **Prefer the committed bench; add a probe only for a question it cannot answer.** `godot/tests/bench/switch_bench.gd` (`-s`, windowed, `--disable-vsync`) measures a workspace switch: `SWITCH_CMD_A`/`SWITCH_CMD_B` are the two payloads, `SWITCH_REPS` the repetitions, `SWITCH_WINDOW` the window, and it prints `sync_us frame_us fetch_ms draw_ms backoff_ms` per switch plus `apply_mode_us` and a median. A question no harness covers gets an env-gated coroutine called from `workspace.gd::_ready()` (`if OS.get_environment("GPTY_BENCH") != "": _bench.call_deferred()`), deleted before committing. Check what the bench's warm-up leaves behind before trusting a fast number: `switch_bench` switches away after one frame, so an incoming empty pane had nothing to shape and reported 37 ms for a switch whose real-store cost was 992 ms (2026-11-11). Populate and settle the pane, then re-measure.
5. **Attribute before theorising.** Time the call with `Time.get_ticks_usec()` marks around each step (and each sub-step), then `await get_tree().process_frame` four times and divide. Print one line per repetition and repeat at least three times, alternating direction. To measure the *before* side once the change is committed, `git stash push -- <paths>` is a no-op: check the old files out (`git checkout <pre-change-commit> -- <paths>`), run the same bench, restore with `git checkout HEAD -- <paths>`. A harness warm-up must end on the state the measured loop starts from, and a same-target switch must fail the run rather than reprint the previous timing.
6. **Seed content through the pane**, not the layout: `body._terminal.send_text("lazygit\n")` (or a redraw loop) puts a real TUI in the pane; wait a few seconds, then measure. `_fetch_ms`/`_draw_ms` are already recorded per pane and shown in the status bar.
7. **Typing latency is the pane's refresh cadence, not the key path.** A key writes to the PTY on the UI thread; the echo is painted at the pane's next grid sync (`TerminalPane._process`, gated by `_sync_interval + _sync_backoff`). An env-gated coroutine pushing `InputEventKey` events needs `keycode` **and** `physical_keycode` **and** `unicode`, then counts `_last_grid_gen` changes per 300 ms. Print `_sync_backoff`, `_fetch_ms`, `_draw_ms`, and `Engine.get_frames_per_second()` beside the count.
8. **Quit explicitly** (`get_tree().quit()`), or `timeout` kills the run and you get exit 124.

## An Input-Death Report (wheel, drag or typing unresponsive)

All input dead at once, then back, with nothing changed anywhere, is two mechanisms - tell them apart before theorising:

1. **The foreground child holds the mouse.** A TUI with DECSET 1000/1002/1003 tracking owns wheel and drag (xterm semantics; gPTY forwards them, `terminal_pane.gd::_handle_mouse`). In-pane discriminator: **Shift+wheel / Shift+drag** - gPTY's bypass. Shift restores them while plain input does not → tracking, by design, not a defect. `strings` on the child binary for `[?1000h` confirms it enables tracking.
2. **Input starvation** (Shift dead too): a main-thread stall or a shared-GPU/CPU burst. Continue below.

Then, in this order:

- **The reporter's effect settings first** (`settings.json` in their user dir): effect off ⇒ the effect path never ran, whatever the symptom.
- **`ps`'s `%CPU` is a lifetime average.** A 6-minute-old process at 137 % can be fully idle now; it proves a past burst, not a current spin. Live spin is per-thread `/proc/<pid>/task/*/stat` utime+stime deltas (parse after the last `)` - comm contains spaces and parentheses), two samples seconds apart, summed.
- **`yama ptrace_scope=1` blocks gdb/eu-stack attach** to any process that is not your child, and gPTY's own hardening clears `PR_SET_DUMPABLE` (`crates/gpty-core/src/hardening.rs`), so `/proc/<pid>/maps` is denied too. The `/proc` deltas and IPC are the observables, not a backtrace.
- **IPC reads the live session** when ptrace cannot: `gpty list-panes`, `gpty pane-status` (panes, focus, foreground job, child pid). A stale installed CLI warns about version skew but still speaks to a newer GUI.
- **Restarts leave a paper trail:** a new `godot<timestamp>.log` in the user dir means a restart; one old log means the same session carried the symptom.

## A Low-FPS / Idle-Power Report

Read the `[renderer]` line first (`RendererInfo.report`, printed once after the window restores). If the adapter is a CPU rasterizer (`llvmpipe`, `softpipe`, `SwiftShader`, `Microsoft Basic Render Driver`, `Apple Software Renderer`) or the status bar reads `… FPS · software`, stop: the frame rate is the CPU's, and the fix is the driver, not gPTY. On Linux check `nvidia-smi` and `modinfo nvidia` against `uname -r`; a kernel/package upgrade with no reboot leaves `Failed to initialize NVML: Driver/library version mismatch`.

Separate renderer cost from app cost and idle waste:

1. Sandbox a fresh `user://` and run `godot --path godot --print-fps --quit-after 900` at the reporter's window size, once with vsync and once with `--disable-vsync`.
2. Add the reporter's panes/effects via CLI (`gpty new-pane`, `--setting effect=…`) and compare.
3. Sample `Performance` monitors (`RENDER_TOTAL_DRAW_CALLS_IN_FRAME`, `RENDER_VIDEO_MEM_USED`, `OBJECT_COUNT`, `MEMORY_STATIC`) and verify hidden/unfocused `SubViewport`s pause via `render_target_update_mode = UPDATE_DISABLED` (see `gpty-rendering-and-perf`).
4. A desktop capture of the status bar OCRs the presented rate; `--print-fps` measures the engine loop and can read higher. On HiDPI, `[renderer]`'s `scale` is the display scale factor. Never attribute a software-renderer frame rate to gPTY paint or an effect.
