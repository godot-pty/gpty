// Unsafe is fenced at the crate boundary: an operation inside an `unsafe fn`
// needs its own block, and every unsafe block carries a `// SAFETY:` line, which
// `clippy -D warnings` enforces. Panics are a separate, already-closed door:
// `godot-core` wraps every GDScript-callable method varcall and virtual callback
// in `handle_panic`, so a panic here is reported to Godot rather than unwinding
// into the engine.
#![deny(unsafe_op_in_unsafe_fn)]
#![deny(clippy::undocumented_unsafe_blocks)]

//! Godot 4 GDExtension for gpty — bridges the Rust terminal engine
//! to Godot's rendering pipeline.
//!
//! ## Architecture
//!
//! - A **global tokio runtime** is started at extension init and shared
//!   across all terminal nodes.
//! - Each [`GptyTerminal`] node wraps a [`SpawnedTerminal`], which runs
//!   a background task feeding PTY output into a renderable grid.
//! - GDScript polls the grid in `_process()` and renders it in `_draw()`.
//! - Keyboard input flows GDScript → Rust → PTY stdin.

use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, LazyLock};

use godot::init::InitStage;
use godot::prelude::*;

use godot::global::Key;
use gpty_core::engine::{SpawnedTerminal, WorkspaceEngine};
use gpty_core::types::TerminalConfig;

mod ai;
mod bridge_api;
mod capture_api;
mod cli_view;
mod diagnostics;
mod grid_api;
mod history_api;
mod ipc;
pub mod markdown;
mod media_api;
mod omp_events;
mod scheme_api;
mod store_api;
mod vault_api;
mod vault_ipc;

// ═══════════════════════════════════════════════════════════════════════
// Constants
// ═══════════════════════════════════════════════════════════════════════

const TOKIO_WORKERS: usize = 2;
const MIN_DIM: i64 = 1;
/// Upper bounds for a grid allocated through the FFI. Saved tiles carry their
/// own `rows`/`cols` and are untrusted input: with no ceiling, a crafted
/// `{"rows": 1000000, "cols": 1000000}` tile allocates 10^12 cells and takes
/// the process down before a frame is drawn. 500×2000 is several times the
/// largest grid a real window produces at a readable font size.
const MAX_ROWS: i64 = 500;
const MAX_COLS: i64 = 2000;
/// Terminal ids identify a pane in engine state, capture lookups, and logs.
/// They must stay unique across the process (a per-instance counter once gave
/// every pane id 1 — one GptyTerminal is created per pane and each is
/// started once).
static NEXT_TERMINAL_ID: AtomicU32 = AtomicU32::new(1);
const RGB_SCALE: f32 = 1.0 / 255.0;

// ═══════════════════════════════════════════════════════════════════════
// Global tokio runtime + engine
// ═══════════════════════════════════════════════════════════════════════

static RUNTIME: LazyLock<tokio::runtime::Runtime> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(TOKIO_WORKERS)
        .enable_all()
        .build()
        .expect("failed to start tokio runtime")
});

static ENGINE: LazyLock<WorkspaceEngine> = LazyLock::new(|| WorkspaceEngine::new(Vec::new()));

/// The GDScript shape of a capture event, shared by `drain_concept_events`
/// and `drain_orphaned_captures`.
fn capture_event_dict(ev: &gpty_core::types::CapturedOutput) -> Variant {
    let mut obj = Dictionary::<Variant, Variant>::new();
    obj.set("id", &Variant::from(ev.id as i64));
    obj.set("concept_name", &Variant::from(ev.concept_name.clone()));
    let lines_arr = PackedStringArray::from_iter(ev.lines.iter().map(GString::from));
    obj.set("lines", &Variant::from(lines_arr));
    obj.set(
        "target_pane_type",
        &Variant::from(ev.target_pane_type.clone()),
    );
    Variant::from(obj)
}

// ═══════════════════════════════════════════════════════════════════════
// GptyTerminal — a Godot node backed by a Rust PTY session
// ═══════════════════════════════════════════════════════════════════════

#[derive(GodotClass)]
#[class(base = Node2D)]
struct GptyTerminal {
    spawned: Option<SpawnedTerminal>,
    capture_queue: Option<Arc<std::sync::Mutex<Vec<gpty_core::types::CapturedOutput>>>>,
    terminal_session_id: String,
}

#[godot_api]
impl INode2D for GptyTerminal {
    fn init(_base: Base<Node2D>) -> Self {
        Self {
            spawned: None,
            capture_queue: None,
            terminal_session_id: String::new(),
        }
    }
}

impl Drop for GptyTerminal {
    fn drop(&mut self) {
        if !self.terminal_session_id.is_empty() {
            omp_events::unregister_terminal(&self.terminal_session_id);
        }
    }
}

#[godot_api]
impl GptyTerminal {
    /// Start a shell in this terminal pane.
    ///
    /// Spawns a PTY at `rows × cols`. Call once during `_ready()`.
    ///
    /// `pane_id` is the pane's stable `attachment_id` from GDScript. It is
    /// injected as `GPTY_PANE_ID` so agents running inside the shell can
    /// identify the pane they are in. If empty, the function falls back to
    /// the per-PTY session id used for `GPTY_TERMINAL_SESSION_ID`.
    ///
    /// `history_lines` caps persisted scrollback per pane (clamped to
    /// 100..=100_000). History is keyed by the stable `attachment_id`
    /// ONLY — when `pane_id` is empty, no persistent store is attached
    /// (ephemeral session ids must never write rows that orphan across
    /// restarts). The newest `history_lines` rows are restored into the
    /// grid's scrollback on spawn.
    ///
    /// `args_json` is a JSON array of strings passed as the program's
    /// arguments (e.g. `["-c", "echo hi && exit 7"]` for shell wrapping).
    /// Capped at 32 args of ≤4096 chars each.
    ///
    /// `cwd` is the directory the pane resolved (`PaneCwdStore.resolve`:
    /// its own, its workspace's, or the user's home). Empty means the caller
    /// resolved none, so the child inherits gpty's own directory; a
    /// non-absolute path, one that is not an existing directory, or one
    /// carrying a NUL is ignored with a warning rather than failing the
    /// pane, so a workspace restored after its directory moved still opens
    /// a shell.
    ///
    /// Returns `""` when the child started, otherwise one sentence naming what
    /// could not be started and why. GDScript shows that sentence to the user
    /// (a toast) and answers its own control-API request with it: a caller
    /// told a pane had started, over a tile with no child, is a success answer
    /// over a dead pane.
    ///
    /// A refusal is printed at plain `godot_print!` level, not logged as an
    /// engine warning or error: it is a handled outcome the caller answers and
    /// the user is told about, while Godot's warn/error levels mean "something
    /// unexpected happened" (and GUT fails a test on either of them, so a
    /// deliberately bad shell program in a test would read as a bug).
    ///
    /// # Edge cases
    /// - Calling twice replaces the previous session.
    /// - A failed spawn leaves the grid empty (`get_rows()` and `get_cols()`
    ///   answer `0`, `get_grid_updates_packed()` returns an empty dictionary)
    ///   and answers the reason instead of `""`: nothing is left running.
    /// - `rows` and `cols` are clamped to ≥1.
    // FFI boundary: GDScript callers pass positionally; no object to group into.
    #[allow(clippy::too_many_arguments)]
    #[func]
    fn start_shell(
        &mut self,
        command: GString,
        rows: i64,
        cols: i64,
        envs: GString,
        pane_id: GString,
        history_lines: i64,
        args_json: GString,
        cwd: GString,
    ) -> GString {
        let command = command.to_string();
        if command.is_empty() || command.len() > 1024 || command.contains('\0') {
            let reason = "Cannot start a pane: the shell program is empty, over 1024 characters, or contains a NUL";
            godot_print!("{reason}");
            return GString::from(reason);
        }
        // Saved tiles and profiles choose this program, so an absolute path
        // must not name a file another user could have written.
        if let Err(e) = gpty_core::pty::validate_executable(&command) {
            let reason = format!("Cannot start the pane's shell: {e}");
            godot_print!("{reason}");
            return GString::from(reason.as_str());
        }

        let id = NEXT_TERMINAL_ID.fetch_add(1, Ordering::Relaxed);

        if !self.terminal_session_id.is_empty() {
            omp_events::unregister_terminal(&self.terminal_session_id);
            self.terminal_session_id.clear();
        }
        omp_events::ensure_server_started();
        let event_registration = omp_events::register_terminal().ok();

        let mut trusted_envs: Vec<(String, String)> = Vec::new();

        // OMP event-channel vars — injected on every platform, conditional on
        // successful registration (the listener serves a Unix socket or a
        // Windows named pipe from `default_event_socket_path()`).
        if let Some((session_id, capability)) = &event_registration {
            trusted_envs.push((
                "GPTY_EVENT_SOCKET".to_string(),
                gpty_ipc::transport::default_event_socket_path(),
            ));
            trusted_envs.push(("GPTY_EVENT_PROTOCOL".to_string(), "1".to_string()));
            trusted_envs.push(("GPTY_TERMINAL_SESSION_ID".to_string(), session_id.clone()));
            trusted_envs.push(("GPTY_EVENT_CAPABILITY".to_string(), capability.clone()));
        }

        // Pane-marker vars: always injected as trusted runtime values so agents
        // inside the shell can prove they are running inside a gpty pane.
        // BLOCKED_ENV_KEYS prevents untrusted env (pane settings / layouts /
        // profiles) from spoofing these values.
        trusted_envs.push(("GPTY_ENV".to_string(), "1".to_string()));

        // GPTY_PANE_ID: prefer the stable attachment_id; fall back to the
        // per-PTY ephemeral session_id when no attachment_id was supplied.
        let pane_id_str = pane_id.to_string();
        // History persistence key: the stable attachment_id ONLY (see doc).
        let history_key = pane_id_str.clone();
        let pane_id_value = if !pane_id_str.is_empty() {
            pane_id_str
        } else if let Some((session_id, _)) = &event_registration {
            session_id.clone()
        } else {
            String::new()
        };
        if !pane_id_value.is_empty() {
            trusted_envs.push(("GPTY_PANE_ID".to_string(), pane_id_value));
        }

        let config = TerminalConfig { id };

        let rows = rows.clamp(MIN_DIM, MAX_ROWS) as usize;
        let cols = cols.clamp(MIN_DIM, MAX_COLS) as usize;

        // Parse "KEY=value" lines into Vec<String> — capped so hostile
        // layout data cannot blow up the env list.
        let env_list: Vec<String> = envs
            .to_string()
            .lines()
            .map(|l| l.trim().to_string())
            .filter(|l| !l.is_empty() && l.contains('=') && l.len() <= 4096)
            .take(64)
            .collect();

        // Program arguments (JSON array) — capped like other untrusted input.
        let args: Vec<String> = serde_json::from_str::<Vec<String>>(&args_json.to_string())
            .unwrap_or_default()
            .into_iter()
            .filter(|a| !a.is_empty() && a.len() <= 4096)
            .take(32)
            .collect();
        let args_refs: Vec<&str> = args.iter().map(|a| a.as_str()).collect();

        // Workspace working directory. It is user-originated, but the store
        // it comes from can be stale or hand-edited, so an unusable path is
        // dropped here instead of turning every pane in that workspace into
        // a spawn failure.
        let cwd = {
            let raw = cwd.to_string();
            if raw.is_empty() {
                None
            } else if raw.len() > 4096 || raw.contains('\0') {
                godot_warn!("Ignoring workspace working directory: invalid path");
                None
            } else {
                let path = std::path::PathBuf::from(&raw);
                if !path.is_absolute() {
                    godot_warn!("Ignoring workspace working directory (not absolute): {raw}");
                    None
                } else if !path.is_dir() {
                    godot_warn!("Workspace working directory is not a directory: {raw}");
                    None
                } else {
                    Some(path)
                }
            }
        };

        match RUNTIME.block_on(ENGINE.spawn_terminal_with_grid_in(
            config,
            &command,
            &args_refs,
            &env_list,
            &trusted_envs,
            rows,
            cols,
            cwd.as_deref(),
        )) {
            Ok(spawned) => {
                // Attach the scrollback and restore its tail. All inside one
                // grid lock so the engine's store_line cannot interleave
                // between the line-number read and the restored feed.
                if let Some(mut grid) = gpty_core::lock::lock_or_warn(&spawned.grid, "pane grid") {
                    let history_lines = history_lines.clamp(100, 100_000) as u32;
                    if !history_key.is_empty() {
                        let db_path = history_db_path();
                        match gpty_core::history::PaneHistory::open(
                            &db_path,
                            &history_key,
                            history_lines,
                        ) {
                            Ok(history) => {
                                let max_ln = match history.store().lock() {
                                    Ok(h) => match h.max_line_num() {
                                        Ok(n) => Some(n),
                                        Err(e) => {
                                            godot_warn!(
                                                "[GDExt] Could not read history for pane {history_key}: {e}"
                                            );
                                            None
                                        }
                                    },
                                    Err(_) => None,
                                };
                                if let Some(max_ln) = max_ln {
                                    let start = (max_ln - history_lines as i64).max(1);
                                    let restored: Vec<String> = history
                                        .store()
                                        .lock()
                                        .ok()
                                        .and_then(|h| h.get_lines(start, max_ln).ok())
                                        .map(|rows| {
                                            rows.into_iter().map(|(_, text)| text).collect()
                                        })
                                        .unwrap_or_default();
                                    grid.seed_line_count(max_ln as u64);
                                    grid.feed_restore_lines(&restored);
                                }
                                grid.history = Some(Arc::new(history));
                            }
                            Err(e) => {
                                godot_warn!(
                                    "[GDExt] Could not open history store for pane {history_key}: {e}"
                                );
                            }
                        }
                    }
                }
                self.capture_queue = Some(Arc::clone(&spawned.capture_queue));
                self.spawned = Some(spawned);
                if let Some((session_id, _)) = event_registration {
                    self.terminal_session_id = session_id;
                }
            }
            Err(e) => {
                if let Some((session_id, _)) = event_registration {
                    omp_events::unregister_terminal(&session_id);
                }
                let reason = format!("Cannot start '{command}': {e}");
                godot_print!("{reason}");
                return GString::from(reason.as_str());
            }
        }
        // The child is running: no reason to hand back.
        GString::from("")
    }

    /// Send raw text to the PTY — NO newline appended.
    ///
    /// Use this for interactive keyboard input. The shell's line discipline
    /// handles echo, backspace, and line buffering. For submitting a command
    /// (Enter key), use `send_line()`.
    ///
    /// Answers `false` when the pane's bounded input queue is full (a child
    /// that stopped reading), the child's PTY writer thread is gone, or the
    /// task has ended; nothing was sent.
    #[func]
    fn send_text(&self, text: GString) -> bool {
        self.spawned
            .as_ref()
            .is_some_and(|spawned| spawned.handle.send_text(&text.to_string()))
    }

    /// Send a complete line to the PTY (appends `\r` = the Enter key).
    ///
    /// Use this for the Enter key to submit a command, or for concept-triggered
    /// action commands. Answers `false` when the input queue is full, the
    /// child's PTY writer thread is gone, or the task has ended; nothing was
    /// sent.
    #[func]
    fn send_line(&self, text: GString) -> bool {
        self.spawned
            .as_ref()
            .is_some_and(|spawned| spawned.handle.send_line(&text.to_string()))
    }

    // ── Grid access helpers ─────────────────────────────────────────

    /// Lock the grid immutably, call `f`, return its result.
    ///
    /// Returns `default` if no shell started, or if the mutex is poisoned by a
    /// panic that died holding it. The poison is reported through
    /// `lock_or_warn` — once per process, sharing the engine's own name for
    /// this lock — because these helpers are polled every frame by the
    /// renderer, and one line per frame buries the reason it is there.
    fn with_grid<T>(&self, f: impl FnOnce(&gpty_core::term::TermGrid) -> T, default: T) -> T {
        match self
            .spawned
            .as_ref()
            .and_then(|s| gpty_core::lock::lock_or_warn(&s.grid, "pane grid"))
        {
            Some(g) => f(&g),
            None => default,
        }
    }
    fn with_grid_mut_ret<T>(
        &self,
        f: impl FnOnce(&mut gpty_core::term::TermGrid) -> T,
        default: T,
    ) -> T {
        match self
            .spawned
            .as_ref()
            .and_then(|s| gpty_core::lock::lock_or_warn(&s.grid, "pane grid"))
        {
            Some(mut g) => f(&mut g),
            None => default,
        }
    }

    /// Lock the grid mutably and call `f`. No-op if no shell or lock poisoned
    /// (reported once per process — see [`Self::with_grid`]).
    fn with_grid_mut(&self, f: impl FnOnce(&mut gpty_core::term::TermGrid)) {
        if let Some(mut g) = self
            .spawned
            .as_ref()
            .and_then(|s| gpty_core::lock::lock_or_warn(&s.grid, "pane grid"))
        {
            f(&mut g);
        }
    }

    /// Resize the terminal grid and PTY to `rows × cols`.
    /// Sends SIGWINCH to the child process so bash/zsh reflows.
    ///
    /// Returns whether the grid holds the new size, so the caller can record
    /// the dimensions only when they were applied. `false` means the resize was
    /// refused (the grid lock is poisoned by a panic that died holding it, or
    /// the bounded PTY resize control queue is full) and **nothing** moved, the
    /// PTY included; the caller retries with the same dimensions. A pane with
    /// no shell has no grid to refuse, and a pane whose terminal task has ended
    /// (its child exited, so no PTY is left to keep in step) resizes its grid
    /// and answers `true`: both have nothing to retry, and a caller that
    /// retried forever would never converge.
    ///
    /// No-op when the grid already has these dimensions: re-sending SIGWINCH
    /// makes the shell redraw (and re-echo its input line) for nothing, which
    /// surfaces as scrollback churn during resize cascades.
    #[func]
    fn resize_grid(&mut self, rows: i64, cols: i64) -> bool {
        let rows = rows.clamp(MIN_DIM, MAX_ROWS) as usize;
        let cols = cols.clamp(MIN_DIM, MAX_COLS) as usize;
        match &self.spawned {
            Some(spawned) => spawned.resize(rows, cols),
            None => true,
        }
    }

    /// Process status primitives as JSON: pid, running, exit_code, idle_ms,
    /// exit_reason, foreground_job, child_alive, agent_state, agent_state_tier.
    /// Built in core (`SpawnedTerminal::status_json`) so the document the pane
    /// API promises is the one under test. A terminal with no session (never
    /// spawned, or the spawn was refused) answers the same document with
    /// nothing running, never `{}`: a pane reports its first frame before it
    /// starts its child.
    #[func]
    fn get_status(&self) -> GString {
        let unstarted = || GString::from(gpty_core::engine::unstarted_status_json().as_str());
        let Some(spawned) = self.spawned.as_ref() else {
            return unstarted();
        };
        self.with_grid(
            |g| GString::from(spawned.status_json(g).as_str()),
            unstarted(),
        )
    }

    /// Display-only agent state for this terminal: idle, working,
    /// needs-attention, completed, or failed. Cheap string getter — the
    /// badge layer polls it every frame.
    #[func]
    fn get_agent_state(&self) -> GString {
        self.with_grid(
            |g| GString::from(g.agent_state.state.as_str()),
            GString::from("idle"),
        )
    }

    /// Tier 1 (authoritative) agent-state observation from a
    /// capability-authenticated event. Values outside the whitelist are
    /// ignored. Display state only — never a decision input.
    #[func]
    fn set_agent_state(&self, state: GString) {
        let Some(state) = gpty_core::agent_state::AgentState::from_declaration(&state.to_string())
        else {
            return;
        };
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as u64)
            .unwrap_or(0);
        self.with_grid_mut(|g| {
            g.agent_state
                .observe(gpty_core::agent_state::StateTier::Tier1, state, now);
        });
    }

    /// Load a color scheme from a comma-separated string of 16 hex colors.
    /// Example: "#002b36,#dc322f,...". Empty string resets to default.
    ///
    /// A scheme replaces the whole palette: entries it does not carry (or
    /// carries malformed) take the system default instead of the colour the
    /// previous scheme left in that slot. The default foreground and
    /// background follow entries 7 and 0 (the legacy CSV meaning) until
    /// `set_default_colors` names the scheme's own pair. The generation moves
    /// only when the result differs, so re-applying the current scheme costs
    /// no repaint.
    #[func]
    fn set_palette(&mut self, hex_csv: GString) {
        let spawned = match &self.spawned {
            Some(s) => s,
            None => return,
        };
        let mut grid = match spawned.grid.lock() {
            Ok(g) => g,
            Err(_) => return,
        };
        let ansi = if hex_csv.is_empty() {
            gpty_core::color::SYSTEM_COLORS
        } else {
            gpty_core::color::palette_from_csv(&hex_csv.to_string())
        };
        let next = gpty_core::color::Palette::from_ansi(ansi);
        if grid.palette != next {
            grid.palette = next;
            grid.generation += 1;
            grid.palette_changed = true;
        }
    }

    /// The grid's background colour, which every cell with the default
    /// background paints with (`NamedColor::Background` resolves to
    /// `Palette::background`). A renderer reads it instead of guessing, so the
    /// area a pane grows into during a resize is the same colour as the cells
    /// beside it.
    #[func]
    fn get_background_color(&self) -> Color {
        self.with_grid(
            |g| {
                let bg = g.palette.background;
                Color::from_rgb(
                    bg[0] as f32 * RGB_SCALE,
                    bg[1] as f32 * RGB_SCALE,
                    bg[2] as f32 * RGB_SCALE,
                )
            },
            Color::BLACK,
        )
    }

    /// Set the grid's default foreground and background together: the colours
    /// `NamedColor::Foreground`/`Background` resolve to, separate from ANSI
    /// black and white. Forces a full repaint, so every cell re-resolves
    /// through `CellInfo::from_cell` against the new palette instead of keeping
    /// the colour it was written under.
    ///
    /// A no-op before a child exists - `start_shell` creates the grid - so a
    /// pane applies this once its shell has started.
    #[func]
    fn set_default_colors(&mut self, foreground: Color, background: Color) {
        let to_byte = |v: f32| (v * 255.0).round().clamp(0.0, 255.0) as u8;
        let fg = [
            to_byte(foreground.r),
            to_byte(foreground.g),
            to_byte(foreground.b),
        ];
        let bg = [
            to_byte(background.r),
            to_byte(background.g),
            to_byte(background.b),
        ];
        self.with_grid_mut(|g| {
            if g.palette.foreground == fg && g.palette.background == bg {
                return;
            }
            g.palette.foreground = fg;
            g.palette.background = bg;
            g.generation += 1;
            g.palette_changed = true;
        });
    }

    /// Convert a Godot key event to the raw PTY bytes (escape sequences for
    /// special keys, empty for unhandled keys that should use the unicode path).
    #[func]
    fn key_to_bytes(
        &self,
        keycode: i64,
        shift: bool,
        alt: bool,
        ctrl: bool,
        meta: bool,
    ) -> PackedByteArray {
        // Printable ASCII keys (letters, digits, punctuation) are handled by
        // the GDScript unicode path (`_key_to_text`). Routing them through the
        // evdev keymap fabricates scancodes that collide with special keys —
        // 'z' → 55 = KP_MULTIPLY, ';' → 59 = F1, '`' → 96 = KP_ENTER — which
        // silently swallowed those characters. Space stays in the keymap for
        // Ctrl+Space → NUL.
        if (0x21..=0x7E).contains(&(keycode as u32)) {
            return PackedByteArray::new();
        }

        let mut m: u8 = 0;
        if shift {
            m |= gpty_core::keymap::Modifiers::SHIFT;
        }
        if alt {
            m |= gpty_core::keymap::Modifiers::ALT;
        }
        if ctrl {
            m |= gpty_core::keymap::Modifiers::CTRL;
        }
        if meta {
            m |= gpty_core::keymap::Modifiers::SUPER;
        }

        // Translate Godot KEY_* constants to evdev scancodes
        let evdev = godot_key_to_evdev(keycode);
        // The numpad's byte sequence depends on whether the running
        // application enabled DECPAM; the grid tracks that mode.
        let app_keypad = self.with_grid(|g| g.is_app_keypad(), false);
        match gpty_core::keymap::key_event_to_bytes(evdev, m, app_keypad) {
            Some(bytes) => PackedByteArray::from(bytes.as_slice()),
            None => PackedByteArray::new(),
        }
    }

    // ── IPC bridge ────────────────────────────────────────────
    // Polled from GDScript each frame. Requests arrive via the
    // IpcServer → PENDING_REQUESTS → drain_ipc_requests.

    /// Whether a client asked the GUI to quit.
    #[func]
    fn take_shutdown_request() -> bool {
        crate::ipc::take_shutdown_request()
    }

    /// Why this instance is shutting itself down, if it could not serve the
    /// pane API (empty string when the quit came from a client).
    ///
    /// Taken once, then gone. The GUI shows it as it quits: a refused control
    /// socket means another instance holds the path, and a window that
    /// vanishes without a word reads as a crash.
    #[func]
    fn take_startup_failure() -> GString {
        GString::from(
            crate::ipc::take_startup_failure()
                .unwrap_or_default()
                .as_str(),
        )
    }

    /// Stable opaque identifier for the current PTY lifetime.
    #[func]
    fn get_terminal_session_id(&self) -> GString {
        GString::from(&self.terminal_session_id)
    }
}

/// The SQLite file every pane's scrollback is persisted to.
///
/// `user://history.db`, globalized once so the spawn path and the settings
/// panel's size query cannot disagree about which file is meant.
///
/// A test harness may redirect it with `GPTY_TEST_USER_DIR` — the same
/// variable `BasePersistenceManager.resolve_store_path` uses for the GDScript
/// stores. Godot's `user://` resolves through the OS (the Known Folder API on
/// Windows), which no environment variable redirects, so without this seam a
/// GUT run writes every pane's scrollback into the developer's real profile.
fn history_db_path() -> String {
    let default = godot::classes::ProjectSettings::singleton()
        .globalize_path("user://history.db")
        .to_string();
    history_db_path_for(
        std::env::var("GPTY_TEST_USER_DIR").ok().as_deref(),
        &default,
    )
}

/// Resolve the history database from an optional test root.
///
/// Split from the Godot call so the rule is unit-testable: only an absolute,
/// non-empty root redirects the file; anything else keeps the default path.
fn history_db_path_for(test_root: Option<&str>, default_path: &str) -> String {
    let Some(root) = test_root else {
        return default_path.to_string();
    };
    let root = std::path::Path::new(root);
    if root.as_os_str().is_empty() || !root.is_absolute() {
        return default_path.to_string();
    }
    root.join("history.db").to_string_lossy().into_owned()
}

/// Shape the plugin store into `installed_plugin_profiles`' JSON.
///
/// Split from the file read so the shaping rules are testable without a state
/// dir. `Err` names why the store was unusable; the caller logs it and still
/// answers `[]`, because a GUI that cannot offer profiles must not also fail
/// to start. Records and profile entries the store cannot be trusted to
/// describe are dropped one at a time — a single unreadable entry must not
/// hide every plugin, and the store is edited outside this process.
fn profiles_json(store_text: &str) -> Result<String, String> {
    let root: serde_json::Value =
        serde_json::from_str(store_text).map_err(|e| format!("not JSON: {e}"))?;
    let records = root
        .get("plugins")
        .and_then(|v| v.as_array())
        .ok_or("no `plugins` array")?;
    let mut out: Vec<serde_json::Value> = Vec::new();
    for record in records {
        // Only enabled plugins are offered; a record whose `enabled` is
        // missing or not a boolean is not an enabled plugin.
        if record.get("enabled").and_then(|v| v.as_bool()) != Some(true) {
            continue;
        }
        // A profile is only meaningful under the plugin it came from — the
        // GUI installs through `plugin_id` — so a record without a string
        // `id` contributes nothing. `revision` is display-only.
        let Some(plugin_id) = record.get("id").and_then(|v| v.as_str()) else {
            continue;
        };
        let revision = record
            .get("revision")
            .and_then(|v| v.as_str())
            .unwrap_or_default();
        let Some(profiles) = record.get("profiles").and_then(|v| v.as_array()) else {
            continue;
        };
        for profile in profiles {
            let Some(name) = profile.get("name").and_then(|v| v.as_str()) else {
                continue;
            };
            let Some(tiles) = profile.get("tiles").and_then(|v| v.as_array()) else {
                continue;
            };
            let mut entry = serde_json::Map::new();
            entry.insert("plugin_id".into(), plugin_id.into());
            entry.insert("revision".into(), revision.into());
            entry.insert("name".into(), name.into());
            // Tiles pass through as they were stored: the manifest validator
            // already capped them, and the GUI re-sanitizes every field it
            // turns into a pane, so re-validating here would only mean two
            // rules to keep in sync.
            entry.insert("tiles".into(), serde_json::Value::Array(tiles.clone()));
            // The unit the tiles are written in travels with them, so a
            // profile authored in a coarser grid activates to the same
            // shares. A record written before the field existed has none and
            // the GUI infers it, exactly as it always did.
            if let Some(unit) = profile.get("grid_unit") {
                entry.insert("grid_unit".into(), unit.clone());
            }
            out.push(serde_json::Value::Object(entry));
        }
    }
    Ok(serde_json::Value::Array(out).to_string())
}

/// Shape the plugin store into `installed_plugin_concepts`' JSON.
///
/// The concepts counterpart of `profiles_json`: same rules (enabled records
/// only, one unreadable entry skipped rather than truncating the list, the
/// store's text the only input) and the same reason for splitting it from the
/// file read. Each entry carries its provenance beside the validated concept
/// object, because the GUI merges concepts from several plugins by name and
/// must be able to say where one came from.
fn plugin_concepts_json(store_text: &str) -> Result<String, String> {
    let root: serde_json::Value =
        serde_json::from_str(store_text).map_err(|e| format!("not JSON: {e}"))?;
    let records = root
        .get("plugins")
        .and_then(|v| v.as_array())
        .ok_or("no `plugins` array")?;
    let mut out: Vec<serde_json::Value> = Vec::new();
    for record in records {
        if record.get("enabled").and_then(|v| v.as_bool()) != Some(true) {
            continue;
        }
        let Some(plugin_id) = record.get("id").and_then(|v| v.as_str()) else {
            continue;
        };
        let revision = record
            .get("revision")
            .and_then(|v| v.as_str())
            .unwrap_or_default();
        let Some(concepts) = record.get("concepts").and_then(|v| v.as_array()) else {
            continue;
        };
        for concept in concepts {
            let Some(name) = concept.get("name").and_then(|v| v.as_str()) else {
                continue;
            };
            // The trigger is what the engine matches on; an entry without a
            // string one can never do anything, so it is not offered.
            if concept.get("trigger").and_then(|v| v.as_str()).is_none() {
                continue;
            }
            let mut entry = serde_json::Map::new();
            entry.insert("plugin_id".into(), plugin_id.into());
            entry.insert("revision".into(), revision.into());
            entry.insert("name".into(), name.into());
            entry.insert("concept".into(), concept.clone());
            out.push(serde_json::Value::Object(entry));
        }
    }
    Ok(serde_json::Value::Array(out).to_string())
}

/// Map Godot `Key` enum values to Linux evdev scancodes.
///
/// Convert a Godot 4 Key ordinal to a Linux evdev scancode.
///
/// Only special keys are mapped — printable ASCII is handled by the
/// GDScript unicode path and never reaches this function (see
/// `key_to_bytes`). The exception is Space, which the keymap needs for
/// Ctrl+Space → NUL.
///
/// Special keys compare against [`godot::global::Key`] ordinals.
fn godot_key_to_evdev(kc: i64) -> u32 {
    let k = kc as u32;
    if k == 0x20 {
        return 57; // Space
    }

    // Special keys — use Godot 4 Key enum ordinals so we stay correct
    // across engine upgrades.
    if k == Key::ESCAPE.ord() as u32 {
        return 1;
    }
    if k == Key::TAB.ord() as u32 {
        return 15;
    }
    if k == Key::BACKSPACE.ord() as u32 {
        return 14;
    }
    if k == Key::ENTER.ord() as u32 {
        return 28;
    }
    if k == Key::KP_ENTER.ord() as u32 {
        return 96;
    }
    if k == Key::DELETE.ord() as u32 {
        return 111;
    }
    if k == Key::INSERT.ord() as u32 {
        return 110;
    }
    if k == Key::HOME.ord() as u32 {
        return 102;
    }
    if k == Key::END.ord() as u32 {
        return 107;
    }
    if k == Key::LEFT.ord() as u32 {
        return 105;
    }
    if k == Key::UP.ord() as u32 {
        return 103;
    }
    if k == Key::RIGHT.ord() as u32 {
        return 106;
    }
    if k == Key::DOWN.ord() as u32 {
        return 108;
    }
    if k == Key::PAGEUP.ord() as u32 {
        return 104;
    }
    if k == Key::PAGEDOWN.ord() as u32 {
        return 109;
    }
    if k == Key::PAUSE.ord() as u32 {
        return 119;
    }

    // Function keys
    if k == Key::F1.ord() as u32 {
        return 59;
    }
    if k == Key::F2.ord() as u32 {
        return 60;
    }
    if k == Key::F3.ord() as u32 {
        return 61;
    }
    if k == Key::F4.ord() as u32 {
        return 62;
    }
    if k == Key::F5.ord() as u32 {
        return 63;
    }
    if k == Key::F6.ord() as u32 {
        return 64;
    }
    if k == Key::F7.ord() as u32 {
        return 65;
    }
    if k == Key::F8.ord() as u32 {
        return 66;
    }
    if k == Key::F9.ord() as u32 {
        return 67;
    }
    if k == Key::F10.ord() as u32 {
        return 68;
    }
    if k == Key::F11.ord() as u32 {
        return 87;
    }
    if k == Key::F12.ord() as u32 {
        return 88;
    }

    // Numpad
    if k == Key::KP_MULTIPLY.ord() as u32 {
        return 55;
    }
    if k == Key::KP_DIVIDE.ord() as u32 {
        return 98;
    }
    if k == Key::KP_SUBTRACT.ord() as u32 {
        return 74;
    }
    if k == Key::KP_ADD.ord() as u32 {
        return 78;
    }
    if k == Key::KP_PERIOD.ord() as u32 {
        return 83;
    }
    if k == Key::KP_7.ord() as u32 {
        return 71;
    }
    if k == Key::KP_8.ord() as u32 {
        return 72;
    }
    if k == Key::KP_9.ord() as u32 {
        return 73;
    }
    if k == Key::KP_4.ord() as u32 {
        return 75;
    }
    if k == Key::KP_5.ord() as u32 {
        return 76;
    }
    if k == Key::KP_6.ord() as u32 {
        return 77;
    }
    if k == Key::KP_1.ord() as u32 {
        return 79;
    }
    if k == Key::KP_2.ord() as u32 {
        return 80;
    }
    if k == Key::KP_3.ord() as u32 {
        return 81;
    }
    if k == Key::KP_0.ord() as u32 {
        return 82;
    }

    // Fallback: return as-is (won't match keymap but won't crash)
    k
}

// ═══════════════════════════════════════════════════════════════════════
// Extension entry point
// ═══════════════════════════════════════════════════════════════════════

struct GptyExtension;

/// Keep this library mapped for the life of the process.
///
/// Godot unloads a GDExtension at exit, and this extension owns threads that
/// live inside it: the tokio runtime's workers, one PTY reader per pane, one
/// history writer per pane. Once the mapping is gone, any of them that gets
/// scheduled faults on its next instruction — which is exactly what quitting
/// during IPC activity produced (SIGSEGV in a `tokio-rt-worker`, its stack
/// pointing at an unmapped address; see the roadmap entry for `daemon stop`).
/// `RTLD_NODELETE` adds a reference `dlclose` cannot drop, so the code stays
/// mapped and a surviving thread is harmless while the process ends.
#[cfg(unix)]
fn pin_library() {
    use std::sync::Once;
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        // SAFETY: `dladdr` only fills the struct it is given. `dlopen` on our
        // own path finds the object already loaded and running this code; the
        // returned handle is deliberately leaked so the reference stays.
        unsafe {
            let mut info: libc::Dl_info = std::mem::zeroed();
            if libc::dladdr(pin_library as *const () as *const libc::c_void, &mut info) == 0
                || info.dli_fname.is_null()
            {
                return;
            }
            libc::dlopen(info.dli_fname, libc::RTLD_NOW | libc::RTLD_NODELETE);
        }
    });
}

/// The Windows side of [`pin_library`]: Godot calls `FreeLibrary` on the
/// extension, which has the same "threads still executing inside the DLL"
/// hazard. `GetModuleHandleExW` with `GET_MODULE_HANDLE_EX_FLAG_PIN`
/// increments the module's load count permanently (the pin cannot be undone),
/// which is exactly what `RTLD_NODELETE` gives the Unix branch. The module is
/// named by the address of this function, so nothing depends on the DLL's
/// file name.
#[cfg(windows)]
fn pin_library() {
    use std::ffi::c_void;
    use std::sync::Once;

    const GET_MODULE_HANDLE_EX_FLAG_PIN: u32 = 0x0000_0001;
    const GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS: u32 = 0x0000_0004;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetModuleHandleExW(flags: u32, module_name: *const u16, module: *mut *mut c_void)
        -> i32;
    }

    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        let mut module: *mut c_void = std::ptr::null_mut();
        // SAFETY: with FROM_ADDRESS the name argument is an address inside
        // this DLL (`pin_library` itself); the call only writes the module
        // handle it is given. A failure is reported, never fatal — the
        // extension still runs, it just keeps the old unload hazard.
        let ok = unsafe {
            GetModuleHandleExW(
                GET_MODULE_HANDLE_EX_FLAG_PIN | GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
                pin_library as *const () as *const u16,
                &mut module,
            )
        };
        if ok == 0 {
            log::warn!(
                "could not pin the GDExtension module (GetModuleHandleExW: {}); a quit with \
                 extension threads still running may crash",
                std::io::Error::last_os_error()
            );
        }
    });
}

/// No pin on other platforms: the hazard is Godot unloading the library with
/// threads inside it, and only the Unix and Windows loaders do that here.
#[cfg(not(any(unix, windows)))]
fn pin_library() {}

// SAFETY: `ExtensionLibrary` may be implemented once per library; this is the
// extension's only implementation, and `#[gdextension]` generates the entry
// point the engine loads. `GptyExtension` is the crate's sole class registry.
#[gdextension]
unsafe impl ExtensionLibrary for GptyExtension {
    fn on_stage_init(stage: InitStage) {
        if stage == InitStage::Core {
            // Before anything can spawn a thread.
            pin_library();
            // And before the first background thread can warn: without this,
            // every `log::warn!` from the gpty crates is dropped on the floor.
            diagnostics::install();
            // This process holds `GPTY_SECRET`, and every pane shell is its
            // child, so hide the environment from same-user programs before
            // the first pane exists. A failure is a diagnostic: the process
            // still works, it is only as exposed as it was before.
            if let Err(error) = gpty_core::hardening::harden_process() {
                log::warn!("process hardening failed: {error}");
            }
        }
    }
}

// ── Tests ────────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::{history_db_path_for, plugin_concepts_json, profiles_json};

    /// The test seam is deliberately narrow: an absolute directory redirects
    /// the history database, while an unset, empty or relative value keeps
    /// Godot's `user://history.db` — a malformed harness variable must not
    /// silently send scrollback somewhere the app cannot find it again.
    #[test]
    fn history_db_path_honors_only_an_absolute_test_root() {
        let root = std::env::temp_dir().join("gpty-test-history");
        let root_text = root.to_str().expect("temp dir is UTF-8");
        let expected = root.join("history.db").to_string_lossy().into_owned();

        assert_eq!(
            history_db_path_for(Some(root_text), "user://history.db"),
            expected
        );
        assert_eq!(
            history_db_path_for(Some("relative/root"), "user://history.db"),
            "user://history.db"
        );
        assert_eq!(
            history_db_path_for(Some(""), "user://history.db"),
            "user://history.db"
        );
        assert_eq!(
            history_db_path_for(None, "user://history.db"),
            "user://history.db"
        );
    }

    /// What `installed_plugin_profiles` hands GDScript: an unusable store is
    /// an empty list (the FFI logs the reason), so only a store the reader
    /// accepts produces entries.
    fn emitted(store_text: &str) -> String {
        profiles_json(store_text).unwrap_or_else(|_| "[]".to_string())
    }

    fn parsed(store_text: &str) -> serde_json::Value {
        serde_json::from_str(&emitted(store_text)).expect("emitted JSON parses")
    }

    /// Only the enabled record's profiles, in store order, one entry per
    /// profile, tiles passed through untouched.
    #[test]
    fn profiles_json_lists_enabled_records_only() {
        let store = r#"{
            "plugins": [
                {
                    "id": "acme/off", "revision": "aaa1111", "enabled": false,
                    "installed_at": 1,
                    "profiles": [{"name": "Hidden", "tiles": [{"col": 9}]}]
                },
                {
                    "id": "acme/on", "revision": "bbb2222", "enabled": true,
                    "installed_at": 2,
                    "profiles": [
                        {"name": "OMP", "tiles": [{"col": 0, "row": 0, "cspan": 1,
                         "rspan": 2, "settings": {"pane_type": "omp"}}]},
                        {"name": "Logs", "tiles": [{"col": 1, "row": 0}]}
                    ]
                }
            ]
        }"#;
        assert_eq!(
            parsed(store),
            serde_json::json!([
                {
                    "plugin_id": "acme/on",
                    "revision": "bbb2222",
                    "name": "OMP",
                    "tiles": [{"col": 0, "row": 0, "cspan": 1, "rspan": 2,
                               "settings": {"pane_type": "omp"}}]
                },
                {
                    "plugin_id": "acme/on",
                    "revision": "bbb2222",
                    "name": "Logs",
                    "tiles": [{"col": 1, "row": 0}]
                }
            ])
        );
    }

    /// A profile authored in a coarser grid travels with its unit, so the GUI
    /// can scale the tiles instead of inferring the unit from their furthest
    /// edge. A record written before the field existed stays without it and
    /// keeps the old inference.
    #[test]
    fn profiles_json_forwards_a_declared_grid_unit() {
        let store = r#"{"plugins": [{
            "id": "acme/grid", "revision": "eee5555", "enabled": true,
            "installed_at": 5,
            "profiles": [
                {"name": "Coarse", "grid_unit": 12,
                 "tiles": [{"col": 0, "row": 0, "cspan": 3, "rspan": 3}]},
                {"name": "Old", "tiles": [{"col": 0, "row": 0}]}
            ]
        }]}"#;
        assert_eq!(
            parsed(store),
            serde_json::json!([
                {"plugin_id": "acme/grid", "revision": "eee5555",
                 "name": "Coarse", "tiles": [{"col": 0, "row": 0, "cspan": 3, "rspan": 3}],
                 "grid_unit": 12},
                {"plugin_id": "acme/grid", "revision": "eee5555",
                 "name": "Old", "tiles": [{"col": 0, "row": 0}]}
            ])
        );
    }

    /// A plugin installed before the profile migration declares no key at
    /// all; that is not an error.
    #[test]
    fn profiles_json_ignores_records_without_profiles() {
        let store = r#"{"plugins": [{"id": "acme/old", "revision": "ccc3333",
                        "enabled": true, "installed_at": 3}]}"#;
        assert_eq!(parsed(store), serde_json::json!([]));
    }

    /// One broken entry is skipped while its neighbours still reach the GUI —
    /// truncating the list at the first bad entry would hide every later
    /// plugin behind one stray edit.
    #[test]
    fn profiles_json_skips_malformed_entries_and_keeps_the_rest() {
        let store = r#"{"plugins": [{
            "id": "acme/part", "revision": "ddd4444", "enabled": true,
            "installed_at": 4,
            "profiles": [
                {"name": "Good", "tiles": [{"col": 0}]},
                {"tiles": [{"col": 1}]},
                {"name": 7, "tiles": [{"col": 2}]},
                {"name": "NoTiles"},
                {"name": "BadTiles", "tiles": "nope"},
                {"name": "Also Good", "tiles": [{"col": 3}]}
            ]
        }]}"#;
        assert_eq!(
            parsed(store),
            serde_json::json!([
                {"plugin_id": "acme/part", "revision": "ddd4444",
                 "name": "Good", "tiles": [{"col": 0}]},
                {"plugin_id": "acme/part", "revision": "ddd4444",
                 "name": "Also Good", "tiles": [{"col": 3}]}
            ])
        );
    }

    /// A profile the GUI cannot attribute to a plugin is not offered: every
    /// install action it triggers needs `plugin_id`.
    #[test]
    fn profiles_json_ignores_records_without_string_id() {
        let store = r#"{"plugins": [
            {"revision": "eee5555", "enabled": true,
             "profiles": [{"name": "Orphan", "tiles": []}]},
            {"id": "acme/on", "revision": "fff6666", "enabled": true,
             "installed_at": 5,
             "profiles": [{"name": "Kept", "tiles": []}]}
        ]}"#;
        assert_eq!(
            parsed(store),
            serde_json::json!([
                {"plugin_id": "acme/on", "revision": "fff6666",
                 "name": "Kept", "tiles": []}
            ])
        );
    }

    /// A store with no `plugins` array, and text that is not JSON at all,
    /// each name why the list is empty instead of failing the call.
    #[test]
    fn profiles_json_rejects_a_store_without_the_plugins_array() {
        let err = profiles_json(r#"{"version": 1}"#).unwrap_err();
        assert!(err.contains("`plugins`"), "{err}");
        assert_eq!(emitted(r#"{"version": 1}"#), "[]");
    }

    #[test]
    fn profiles_json_rejects_empty_text() {
        let err = profiles_json("").unwrap_err();
        assert!(err.contains("not JSON"), "{err}");
        assert_eq!(emitted(""), "[]");
    }

    /// What `installed_plugin_concepts` hands GDScript: the same contract as
    /// `emitted` — an unusable store is an empty list.
    fn concepts_emitted(store_text: &str) -> String {
        plugin_concepts_json(store_text).unwrap_or_else(|_| "[]".to_string())
    }

    fn concepts_parsed(store_text: &str) -> serde_json::Value {
        serde_json::from_str(&concepts_emitted(store_text)).expect("emitted JSON parses")
    }

    /// Only enabled records' concepts, in store order, each with the
    /// provenance the GUI needs to attribute and remove it, and the concept
    /// object passed through exactly as the engine will read it.
    #[test]
    fn plugin_concepts_json_lists_enabled_records_only() {
        let store = r#"{
            "plugins": [
                {
                    "id": "acme/off", "revision": "aaa1111", "enabled": false,
                    "installed_at": 1,
                    "concepts": [{"name": "Hidden", "trigger": "hidden"}]
                },
                {
                    "id": "acme/on", "revision": "bbb2222", "enabled": true,
                    "installed_at": 2,
                    "concepts": [
                        {"name": "cat", "trigger": "^cat\\s",
                         "actions": [{"target": "code_viewer"}]},
                        {"name": "notify", "trigger": "done",
                         "capture_mode": "single_line", "enabled": false}
                    ]
                }
            ]
        }"#;
        assert_eq!(
            concepts_parsed(store),
            serde_json::json!([
                {
                    "plugin_id": "acme/on",
                    "revision": "bbb2222",
                    "name": "cat",
                    "concept": {"name": "cat", "trigger": "^cat\\s",
                                "actions": [{"target": "code_viewer"}]}
                },
                {
                    "plugin_id": "acme/on",
                    "revision": "bbb2222",
                    "name": "notify",
                    "concept": {"name": "notify", "trigger": "done",
                                "capture_mode": "single_line", "enabled": false}
                }
            ])
        );
    }

    /// A record written before concepts were stored declares no key at all;
    /// that is not an error.
    #[test]
    fn plugin_concepts_json_ignores_records_without_concepts() {
        let store = r#"{"plugins": [{"id": "acme/old", "revision": "ccc3333",
                        "enabled": true, "installed_at": 3}]}"#;
        assert_eq!(concepts_parsed(store), serde_json::json!([]));
    }

    /// One broken entry is skipped while its neighbours still reach the GUI;
    /// an entry without a string trigger could never match anything and is
    /// not offered.
    #[test]
    fn plugin_concepts_json_skips_malformed_entries_and_keeps_the_rest() {
        let store = r#"{"plugins": [{
            "id": "acme/part", "revision": "ddd4444", "enabled": true,
            "installed_at": 4,
            "concepts": [
                {"name": "Good", "trigger": "good"},
                {"trigger": "nameless"},
                {"name": 7, "trigger": "numbered"},
                {"name": "NoTrigger"},
                {"name": "BadTrigger", "trigger": 9},
                {"name": "Also Good", "trigger": "also"}
            ]
        }]}"#;
        assert_eq!(
            concepts_parsed(store),
            serde_json::json!([
                {"plugin_id": "acme/part", "revision": "ddd4444", "name": "Good",
                 "concept": {"name": "Good", "trigger": "good"}},
                {"plugin_id": "acme/part", "revision": "ddd4444", "name": "Also Good",
                 "concept": {"name": "Also Good", "trigger": "also"}}
            ])
        );
    }

    /// A concept the GUI cannot attribute to a plugin is not offered: the
    /// concepts list names its source, and uninstall has to know whose rule
    /// went away.
    #[test]
    fn plugin_concepts_json_ignores_records_without_string_id() {
        let store = r#"{"plugins": [
            {"revision": "eee5555", "enabled": true,
             "concepts": [{"name": "Orphan", "trigger": "orphan"}]},
            {"id": "acme/on", "revision": "fff6666", "enabled": true,
             "installed_at": 5,
             "concepts": [{"name": "Kept", "trigger": "kept"}]}
        ]}"#;
        assert_eq!(
            concepts_parsed(store),
            serde_json::json!([
                {"plugin_id": "acme/on", "revision": "fff6666", "name": "Kept",
                 "concept": {"name": "Kept", "trigger": "kept"}}
            ])
        );
    }

    /// A store with no `plugins` array, and text that is not JSON at all,
    /// each name why the list is empty instead of failing the call.
    #[test]
    fn plugin_concepts_json_rejects_a_store_without_the_plugins_array() {
        let err = plugin_concepts_json(r#"{"version": 1}"#).unwrap_err();
        assert!(err.contains("`plugins`"), "{err}");
        assert_eq!(concepts_emitted(r#"{"version": 1}"#), "[]");
    }

    #[test]
    fn plugin_concepts_json_rejects_empty_text() {
        let err = plugin_concepts_json("").unwrap_err();
        assert!(err.contains("not JSON"), "{err}");
        assert_eq!(concepts_emitted(""), "[]");
    }

    /// The pane grid ceiling is declared three times - here for the FFI clamp,
    /// in `PaneTypes` for the store, and in the plugin manifest for a profile's
    /// geometry - and nothing compared them. A tile saved under one cap and
    /// restored under another is the `one-fact-two-copies` class: the numbers
    /// agree today, and the next edit to one of them is silent. There is no FFI
    /// for a constant, so this reads both declarations, the way the markdown cap
    /// test reads `TextRead.DEFAULT_MAX_BYTES`.
    #[test]
    fn the_grid_caps_are_declared_once() {
        const PANE_TYPES: &str = include_str!("../../../godot/scenes/panes/pane_types.gd");
        const PLUGIN_MANIFEST: &str =
            include_str!("../../../crates/gpty-cli/src/plugin_manifest.rs");

        fn declared<'a>(source: &'a str, prefix: &str) -> &'a str {
            source
                .lines()
                .find_map(|line| line.trim().strip_prefix(prefix))
                .unwrap_or_else(|| panic!("missing declaration: {prefix}"))
                .trim()
                .trim_end_matches(';')
                .trim()
        }

        fn number(source: &str, prefix: &str, file: &str) -> i64 {
            let text = declared(source, prefix);
            text.parse::<i64>()
                .unwrap_or_else(|_| panic!("{file}: {prefix} {text} is not an integer"))
        }

        let pane = (
            number(
                PANE_TYPES,
                "const PANE_MAX_ROWS :=",
                "godot/scenes/panes/pane_types.gd",
            ),
            number(
                PANE_TYPES,
                "const PANE_MAX_COLS :=",
                "godot/scenes/panes/pane_types.gd",
            ),
        );
        let manifest = (
            number(
                PLUGIN_MANIFEST,
                "pub const PANE_MAX_ROWS: i64 =",
                "crates/gpty-cli/src/plugin_manifest.rs",
            ),
            number(
                PLUGIN_MANIFEST,
                "pub const PANE_MAX_COLS: i64 =",
                "crates/gpty-cli/src/plugin_manifest.rs",
            ),
        );
        let expected = (super::MAX_ROWS, super::MAX_COLS);
        let where_ = "godot/scenes/panes/pane_types.gd, crates/gpty-gdext/src/lib.rs, \
                      crates/gpty-cli/src/plugin_manifest.rs";
        assert_eq!(
            pane, expected,
            "PaneTypes {pane:?} vs gdext {expected:?} vs plugin manifest {manifest:?}; \
             declarations in {where_}"
        );
        assert_eq!(
            manifest, expected,
            "PaneTypes {pane:?} vs gdext {expected:?} vs plugin manifest {manifest:?}; \
             declarations in {where_}"
        );
    }
}
