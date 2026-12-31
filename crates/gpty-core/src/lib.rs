// Unsafe is fenced at the crate boundary: an operation inside an `unsafe fn`
// needs its own block, and every unsafe block carries a `// SAFETY:` line, which
// `clippy -D warnings` enforces. The point is that a new block cannot land
// without the invariant it relies on being written down.
#![deny(unsafe_op_in_unsafe_fn)]
#![deny(clippy::undocumented_unsafe_blocks)]

//! # gpty-core
//!
//! The engine behind gpty: a cross-platform multi-PTY emulator.
//!
//! ## Module Map
//!
//! | Module | Role |
//! |--------|------|
//! | [`types`]  | Data vocabulary: `Concept`, `Event`, `Action`, `TerminalConfig` |
//! | [`concept`]| Regex trigger → labelled action routing (pure functions, no I/O) |
//! | [`agent_state`] | Tiered, display-only agent-state detection (events / OSC / heuristics) |
//! | [`engine`] | Central pub-sub orchestrator; spawns terminal tasks on the tokio runtime |
//! | [`pty`]    | Cross-platform PTY lifecycle via `portable-pty`; one OS thread per PTY |
//! | [`hardening`] | Keeps gPTY's own environment (the control secret) out of reach of pane programs |
//! | [`cli`]    | `cli_view` backend: one argv child, stdout+stderr merged into a bounded line queue |
//! | [`parser`] | Strips ANSI escape sequences from PTY output; extracts plain-text lines |
//! | [`escstring`] | Bounds an unterminated escape string so a pane program cannot grow parser memory |
//! | [`events`] | The adapter-neutral event vocabulary the event socket speaks (one copy, shared with the plugin validator) |
//! | [`term`]   | Full terminal grid via `alacritty_terminal`; cursor, colors, scrolling |
//! | [`scheme`] | Colour-scheme import: one validated `Scheme` from native JSON, Alacritty TOML/YAML, iTerm2, Base16 or legacy CSV |
//! | [`owner_only`] | Repairs a store's or a store directory's mode to owner-only, never through a symlink |
//! | [`store`] | Shared SQLite store plumbing for the scrollback and vault indexes: one process-wide write lock, an unreadable file quarantined to `<path>.corrupt` and replaced, and owner-only repair of a store and its WAL siblings |
//! | [`kanban`] | Versioned, source-span-preserving local Markdown board parser |
//!
//! ## Data Flow
//!
//! ```text
//! PTY bytes ──→ [pty] ──→ [term] ──→ grid cells ──→ Godot _draw()  (Phase 2+)
//!                     │
//!                     └──→ [parser] ──→ plain-text lines
//!                                              │
//!                     ┌────────────────────────┘
//!                     ▼
//!              [concept] ──→ regex match? ──→ [engine] broadcast Event
//!                                                     │
//!                                                     ▼
//!                                              other terminal tasks
//!                                              (check labels → inject command)
//! ```

/// The version this build was produced as: `CARGO_PKG_VERSION`, or the CI
/// stamp `<version>-nightly.<YYYYMMDD>+g<sha>` that `build.rs` supplies. The
/// GUI (the About tab and the IPC `version` reply) and the CLI (`gpty version`
/// and the stale-binary check) all read this one constant, so the two binaries
/// cannot disagree about the build they came from.
pub const BUILD_VERSION: &str = env!("GPTY_BUILD_VERSION");

pub mod agent_state;
pub mod cli;
pub mod color;
pub mod concept;
pub mod engine;
pub mod escstring;
pub mod events;
mod file;
pub mod hardening;
pub mod history;
pub mod kanban;
pub mod keymap;
pub mod links;
pub mod lock;
pub mod owner_only;
pub mod parser;
pub mod pty;
pub mod scheme;
pub mod store;
pub mod term;
pub mod types;
pub mod vault;
