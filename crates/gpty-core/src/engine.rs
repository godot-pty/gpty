//! The terminal-task orchestrator.
//!
//! [`WorkspaceEngine`] is the runtime coordinator. It owns the concept
//! registry and spawns every terminal task (mock or real-PTY-backed) as an
//! isolated tokio task. Each task:
//!
//! 1. Feeds PTY output through [`crate::concept::match_line`]
//! 2. **Captures** output when a concept fires, buffering subsequent
//!    output until a stop condition (timeout or user input)
//! 3. Queues the captured block for GDScript to route to a receiver pane
//!
//! A capture still in flight when its pane is torn down is finalized by
//! [`SpawnedTerminal`]'s `Drop` into the engine's orphan queue, which
//! GDScript drains and routes the same way.
//!
//! Nothing here writes to a child's stdin except real user input
//! ([`PtyTerminalHandle::send_line`] / `send_text`) and the resize control.

use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::sync::mpsc;

use crate::agent_state::{AgentState, StateTier};
use crate::concept::ConceptMatcher;
use crate::lock::{lock_or_warn, read_or_warn, write_or_warn};
use crate::term::TermGrid;
use crate::types::{CaptureMode, CapturedOutput, Concept, ConceptNotice, TerminalConfig};

// ── Stdin input discrimination ────────────────────────────────────────

/// Cap on queued stdin commands. A child that stops reading blocks the task
/// inside `write_line`/`write_bytes`; this queue fills and `try_send` answers
/// `Full`, so a pane cannot grow the process with every later keystroke,
/// `inject` and `broadcast`. 256 messages is at most 16 MiB when every one is
/// a 64 KiB `Raw` (the inject API's own per-call cap), the same order as the
/// output queue's 256 chunks.
const STDIN_QUEUE_CAP: usize = 256;

/// Clamp a pane dimension to what the grid and the PTY can both represent:
/// at least one cell and at most `u16::MAX` (the width of `StdinInput::Resize`
/// and `PtySize`). Spawn and resize share this so the grid and the child's
/// window size can never disagree at the edges.
fn clamp_terminal_dimensions(rows: usize, cols: usize) -> (usize, usize) {
    (
        rows.clamp(1, u16::MAX as usize),
        cols.clamp(1, u16::MAX as usize),
    )
}

/// Commands sent to a PTY from the outside (keyboard or IPC injection).
enum StdinInput {
    Line(String),
    Raw(Vec<u8>),
    /// Resize the PTY — sends SIGWINCH to the child process.
    Resize {
        rows: u16,
        cols: u16,
    },
    /// Flush captured bytes to the grid (GDScript had no receiver).
    FlushCapture(u64),
    /// Discard captured bytes (GDScript routed them to a receiver).
    AcknowledgeCapture(u64),
}

/// A PTY write waiting for the writer thread's bounded queue to drain.
///
/// A child that stops reading leaves the queue full; the write stays here and
/// is retried from the terminal task's select loop instead of parking one
/// `select!` arm. Only one write is attempted at a time so bytes stay ordered.
enum PendingWrite {
    Line(String),
    Raw(Vec<u8>),
    Reply(Vec<u8>),
}

impl PendingWrite {
    fn what(&self) -> &'static str {
        match self {
            PendingWrite::Line(_) => "stdin",
            PendingWrite::Raw(_) => "raw",
            PendingWrite::Reply(_) => "reply",
        }
    }

    fn write(&self, pty_handle: &mut crate::pty::PtyHandle) -> Result<(), std::io::Error> {
        match self {
            PendingWrite::Line(line) => pty_handle.write_line(line),
            PendingWrite::Raw(data) | PendingWrite::Reply(data) => pty_handle.write_bytes(data),
        }
    }
}

// ── Public types ──────────────────────────────────────────────────────

pub struct WorkspaceEngine {
    concepts: Arc<std::sync::RwLock<ConceptMatcher>>,
    /// Captures finalized after their source pane was torn down. The pane's
    /// own queue dies with it, so this is the only way a capture that was
    /// still in flight when the pane closed reaches the workspace.
    orphaned_captures: Arc<Mutex<Vec<CapturedOutput>>>,
    /// How long PTY output after a resize is withheld from concept matching
    /// and capture buffers. [`POST_RESIZE_CONCEPT_SUPPRESS_MS`] outside tests;
    /// the tests in this module set it directly to exercise the window
    /// without racing its wall-clock expiry.
    post_resize_suppress: Duration,
}

/// A handle to a spawned PTY terminal, allowing the caller to inject input.
pub struct PtyTerminalHandle {
    pub id: u32,
    stdin_tx: mpsc::Sender<StdinInput>,
    /// Resize commands travel on their own bounded channel so a backed-up
    /// write cannot hold them behind the stdin backpressure gate; a full queue
    /// is reported by `resize_pty` so the caller keeps the grid and retries.
    resize_tx: mpsc::Sender<StdinInput>,
    /// Capture flush/acknowledge commands are mandatory: one is due per
    /// finalized capture (at most `MAX_BUFFERED_CAPTURES` live) and a drop
    /// loses the pane's replayed bytes or trailing prompt, with no retry from
    /// GDScript. Fixed-size commands, never user data, so the channel is
    /// unbounded and only fails once the terminal task has ended.
    capture_tx: mpsc::UnboundedSender<StdinInput>,
}

impl PtyTerminalHandle {
    /// Queue a line (Enter follows). `false` means the bounded queue is full,
    /// the child's writer thread is gone, or the task has ended, so nothing
    /// was sent.
    pub fn send_line(&self, text: &str) -> bool {
        self.stdin_tx
            .try_send(StdinInput::Line(text.to_string()))
            .is_ok()
    }

    /// Queue raw bytes (no newline). `false` means the queue is full, the
    /// child's writer thread is gone, or the task has ended, so nothing was
    /// sent.
    pub fn send_text(&self, text: &str) -> bool {
        self.stdin_tx
            .try_send(StdinInput::Raw(text.as_bytes().to_vec()))
            .is_ok()
    }

    /// Queue a PTY resize. `false` means the bounded resize queue is full, so
    /// nothing was sent and the caller must keep the grid at its old size for a
    /// later retry. A closed queue means the terminal task has ended: no PTY is
    /// left to keep in step, which is not a refusal — the caller may apply the
    /// grid half.
    pub fn resize_pty(&self, rows: u16, cols: u16) -> bool {
        match self.resize_tx.try_send(StdinInput::Resize { rows, cols }) {
            Ok(()) => true,
            Err(mpsc::error::TrySendError::Full(_)) => {
                log::debug!("[Pane {}] resize dropped: resize queue full", self.id);
                false
            }
            Err(mpsc::error::TrySendError::Closed(_)) => {
                log::debug!("[Pane {}] resize skipped: terminal task ended", self.id);
                true
            }
        }
    }

    /// Tell the terminal task to flush a captured buffer to the grid.
    ///
    /// Never dropped while the task is alive: the command channel is
    /// unbounded, so a full resize queue cannot discard it.
    pub fn flush_capture(&self, id: u64) {
        if self.capture_tx.send(StdinInput::FlushCapture(id)).is_err() {
            log::debug!(
                "[Pane {}] capture flush skipped: terminal task ended",
                self.id
            );
        }
    }

    /// Tell the terminal task to discard a captured buffer.
    ///
    /// Never dropped while the task is alive: the command channel is
    /// unbounded, so a full resize queue cannot discard it.
    pub fn acknowledge_capture(&self, id: u64) {
        if self
            .capture_tx
            .send(StdinInput::AcknowledgeCapture(id))
            .is_err()
        {
            log::debug!(
                "[Pane {}] capture acknowledge skipped: terminal task ended",
                self.id
            );
        }
    }
}

/// A spawned terminal with both input control and a renderable grid.
pub struct SpawnedTerminal {
    pub handle: PtyTerminalHandle,
    pub grid: Arc<Mutex<TermGrid>>,
    /// Queue of completed captures that GDScript drains.
    pub capture_queue: Arc<Mutex<Vec<CapturedOutput>>>,
    /// Queue of notify-only concept matches (`CaptureMode::SingleLine`) that
    /// GDScript drains and forwards to the event socket.
    pub notice_queue: Arc<Mutex<Vec<ConceptNotice>>>,
    /// Shared with the terminal task — see `Drop`.
    capture: CaptureSession,
    /// Sink for a capture that is still in flight when the pane goes away.
    orphaned: Arc<Mutex<Vec<CapturedOutput>>>,
    _task: tokio::task::JoinHandle<()>,
}

impl Drop for SpawnedTerminal {
    fn drop(&mut self) {
        // Aborting drops the task future, so the finalize-on-exit path at
        // the end of `run_terminal_task` — the one a closed pane relies on —
        // never runs. Finalize what the task had buffered into the engine's
        // orphan queue instead: the workspace keeps draining that queue and
        // routes the capture like any other.
        self._task.abort();
        self.capture.finalize_to(Arc::clone(&self.orphaned));
        // If the task did finalize on its own (a deadline or the byte cap
        // can fire between the abort and its next poll), the event sits on
        // the pane queue, which nothing polls for a pane that no longer
        // exists. Carry it over.
        if let Some(mut queue) = lock_or_warn(&self.capture_queue, "capture queue")
            && !queue.is_empty()
        {
            for event in queue.drain(..) {
                push_bounded(&self.orphaned, event);
            }
        }
    }
}

/// The pane API's status document, built in one place for a terminal that has a
/// session and one that has none, so the two shapes cannot drift.
///
/// Field order is the document's key order. `agent_state_tier` is a plain
/// `u8`: the wire shape carries the tier's discriminant, which is what a
/// caller compares against.
#[derive(serde::Serialize)]
struct StatusDocument {
    pid: Option<u32>,
    running: bool,
    exit_code: Option<i32>,
    exit_reason: Option<&'static str>,
    idle_ms: Option<u64>,
    foreground_job: Option<bool>,
    child_alive: bool,
    agent_state: &'static str,
    agent_state_tier: Option<u8>,
}

impl StatusDocument {
    fn json(self) -> String {
        serde_json::to_string(&self).unwrap_or_else(|_| String::from("{}"))
    }
}

impl SpawnedTerminal {
    /// Whether the terminal task has ended — for any reason: the child exited,
    /// the pane is being torn down, or **the task panicked**, which tokio
    /// catches by aborting it. Nothing else notices that last one, so this is
    /// the only signal that separates a dead pane from a busy one.
    ///
    /// `status.exit_code` is written by the task's own exit path alone, so
    /// "finished with no exit code" is the state that would otherwise report a
    /// dead pane as running; a clean exit records the code before the future
    /// ends, so the two never overlap.
    pub fn task_finished(&self) -> bool {
        self._task.is_finished()
    }

    /// The pane's status document, exactly as the `paneStatus` IPC method
    /// returns it.
    ///
    /// `running` needs both inputs, not just the exit code: a child that has
    /// not been reaped **and** a task that is still there to reap it. A task
    /// that ended without recording an exit code — it panicked, or the child
    /// closed its pty and outlived the pane — leaves `exit_code: null` forever,
    /// which on its own reads as "still running" and hangs every consumer that
    /// waits for exit. `exit_reason` is what makes the difference visible.
    ///
    /// `running` stays false in that last state on purpose: it answers "is an
    /// exit code still to come", which is what a waiter must not keep waiting
    /// for. Whether a process a close would destroy is still alive is the
    /// separate question `child_alive` answers, and the GUI's close
    /// confirmation is its consumer — a pane whose task died but whose child
    /// survives must still ask before teardown SIGKILLs that process group.
    pub fn status_json(&self, grid: &TermGrid) -> String {
        let s = &grid.status;
        let task_alive = !self.task_finished();
        let idle_ms = s.last_output_unix_ms.map(|t| unix_ms().saturating_sub(t));
        let running = s.exit_code.is_none() && task_alive;
        let exit_reason = match (s.exit_code, task_alive) {
            (Some(_), _) => Some("exited"),
            (None, false) => Some("task_ended"),
            (None, true) => None,
        };
        StatusDocument {
            pid: s.pid,
            running,
            exit_code: s.exit_code,
            exit_reason,
            idle_ms,
            foreground_job: s.foreground_job,
            child_alive: s.child_alive,
            agent_state: grid.agent_state.state.as_str(),
            agent_state_tier: grid.agent_state.tier.map(|t| t as u8),
        }
        .json()
    }

    /// Apply `rows × cols` to the grid and to the PTY — all-or-nothing.
    ///
    /// Dimensions are clamped to the `1..=u16::MAX` range the PTY window size
    /// can carry, the same range spawn uses. Returns whether the resize was
    /// applied (or already held the size), which is what the caller records: a
    /// resize that did not happen must not be remembered as one. A poisoned
    /// grid lock (a panic that died holding the guard) or a full PTY resize
    /// queue skips **both** halves — the child would otherwise reflow
    /// and take a SIGWINCH at a width the emulator never applied (or the grid
    /// would advance while the child kept its old size), and the
    /// equal-dimension fast path would never re-send the lost resize, leaving
    /// the pane permanently out of sync. A terminal task that has ended is not
    /// a refusal: no child is left to keep in step, so the grid still adopts
    /// the new dimensions and the call returns `true`.
    ///
    /// Unchanged dimensions are a success that touches nothing: re-sending
    /// SIGWINCH makes the shell redraw (and re-echo its input line) for
    /// nothing, which is exactly what a split's resize cascade produces.
    pub fn resize(&self, rows: usize, cols: usize) -> bool {
        let (rows, cols) = clamp_terminal_dimensions(rows, cols);
        let Some(mut grid) = lock_or_warn(&self.grid, "pane grid") else {
            return false;
        };
        if grid.num_rows() == rows && grid.num_cols() == cols {
            return true;
        }
        // Queue the PTY half before touching the grid: if the resize queue
        // is full, the grid stays at the old size and the caller's retry does
        // not hit the equal-dimension fast path with a stale PTY. A closed
        // queue (task ended) reports success: there is no PTY left to move.
        if !self.handle.resize_pty(rows as u16, cols as u16) {
            return false;
        }
        grid.resize(rows, cols);
        true
    }
}

/// The pane API's status document for a terminal with **no session**: never
/// spawned, or the spawn was refused.
///
/// Every terminal now spends its first frame here — a pane starts its child on
/// the first layout pass, so a fresh pane has no session until its container
/// sorts. Answering `{}` in that frame would make the documented nine-key
/// document appear late, and a `paneStatus` read taken in a pane's own spawn
/// frame would fail to parse instead of saying nothing is running yet.
pub fn unstarted_status_json() -> String {
    StatusDocument {
        pid: None,
        running: false,
        exit_code: None,
        exit_reason: None,
        idle_ms: None,
        foreground_job: None,
        child_alive: false,
        agent_state: AgentState::Idle.as_str(),
        agent_state_tier: None,
    }
    .json()
}

// ── WorkspaceEngine ───────────────────────────────────────────────────

impl WorkspaceEngine {
    pub fn new(concepts: Vec<Concept>) -> Self {
        Self {
            concepts: Arc::new(std::sync::RwLock::new(ConceptMatcher::new(concepts))),
            orphaned_captures: Arc::new(Mutex::new(Vec::new())),
            post_resize_suppress: Duration::from_millis(POST_RESIZE_CONCEPT_SUPPRESS_MS),
        }
    }

    /// Take the captures whose pane was torn down while they were still in
    /// flight. The events are complete — there is nothing to acknowledge or
    /// flush, because the pane, its grid, and its raw-byte store died with it.
    pub fn drain_orphaned_captures(&self) -> Vec<CapturedOutput> {
        lock_or_warn(&self.orphaned_captures, "orphaned captures")
            .map(|mut queue| std::mem::take(&mut *queue))
            .unwrap_or_default()
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn spawn_terminal_with_grid(
        &self,
        config: TerminalConfig,
        command: &str,
        args: &[&str],
        envs: &[String],
        trusted_envs: &[(String, String)],
        rows: usize,
        cols: usize,
    ) -> Result<SpawnedTerminal, Box<dyn std::error::Error + Send + Sync>> {
        self.spawn_terminal_with_grid_in(
            config,
            command,
            args,
            envs,
            trusted_envs,
            rows,
            cols,
            None,
        )
        .await
    }

    /// Like [`Self::spawn_terminal_with_grid`], but starts the child in `cwd`
    /// when given. The pane layer validates that directory before it gets
    /// here; `None` inherits gpty's own working directory.
    #[allow(clippy::too_many_arguments)]
    pub async fn spawn_terminal_with_grid_in(
        &self,
        config: TerminalConfig,
        command: &str,
        args: &[&str],
        envs: &[String],
        trusted_envs: &[(String, String)],
        rows: usize,
        cols: usize,
        cwd: Option<&std::path::Path>,
    ) -> Result<SpawnedTerminal, Box<dyn std::error::Error + Send + Sync>> {
        // Bounded on purpose: a flooding child must wait rather than grow
        // this process. See `OUTPUT_QUEUE_CHUNKS` for the sizing and why
        // dropping chunks is not an option.
        let (pty_tx, pty_rx) = mpsc::channel(crate::pty::OUTPUT_QUEUE_CHUNKS);
        // The pty opens at the size the pane chose, before the child exists:
        // this is the size the child's first window-size read answers. Sizing
        // it afterwards (portable-pty's 24x80 default, then a resize) is what
        // left a TUI that snapshots its size at startup at 80x24.
        let (rows, cols) = clamp_terminal_dimensions(rows, cols);
        let pty_rows = rows as u16;
        let pty_cols = cols as u16;
        let pty_handle = crate::pty::PtyHandle::spawn_with_cwd(
            config.id,
            command,
            args,
            envs,
            trusted_envs,
            pty_rows,
            pty_cols,
            cwd,
            pty_tx,
        )?;
        let (stdin_tx, stdin_rx) = mpsc::channel::<StdinInput>(STDIN_QUEUE_CAP);
        let (resize_tx, resize_rx) = mpsc::channel::<StdinInput>(STDIN_QUEUE_CAP);
        let (capture_tx, capture_rx) = mpsc::unbounded_channel::<StdinInput>();

        let mut grid = TermGrid::new(rows, cols);
        // The child exists from the spawn above, whether or not the task has
        // been polled yet — and this is the only liveness signal the document
        // has left if the task ends without reaping it.
        grid.status.child_alive = true;
        let grid = Arc::new(Mutex::new(grid));
        let grid_clone = Arc::clone(&grid);

        let capture_queue: Arc<Mutex<Vec<CapturedOutput>>> = Arc::new(Mutex::new(Vec::new()));
        let capture_buffers: Arc<Mutex<HashMap<u64, Vec<Vec<u8>>>>> =
            Arc::new(Mutex::new(HashMap::new()));
        let session = CaptureSession::new(capture_buffers, Arc::clone(&capture_queue));

        let notice_queue: Arc<Mutex<Vec<ConceptNotice>>> = Arc::new(Mutex::new(Vec::new()));

        let task_ctx = TaskContext::new(
            config.id,
            Arc::clone(&self.concepts),
            session.clone(),
            Arc::clone(&notice_queue),
            self.post_resize_suppress,
        );

        let task = tokio::spawn(run_terminal_task(
            task_ctx,
            pty_handle,
            pty_rx,
            stdin_rx,
            resize_rx,
            capture_rx,
            Some(grid_clone),
        ));

        Ok(SpawnedTerminal {
            handle: PtyTerminalHandle {
                id: config.id,
                stdin_tx,
                resize_tx,
                capture_tx,
            },
            grid,
            capture_queue,
            notice_queue,
            capture: session,
            orphaned: Arc::clone(&self.orphaned_captures),
            _task: task,
        })
    }

    /// Replace the concept set. The compiled matcher (and its prefilter) is
    /// rebuilt here, which is the only place the set changes.
    pub fn set_concepts(&self, concepts: Vec<Concept>) {
        if let Some(mut w) = write_or_warn(&self.concepts, "concepts") {
            *w = ConceptMatcher::new(concepts);
        }
    }

    pub fn get_concepts(&self) -> Vec<Concept> {
        read_or_warn(&self.concepts, "concepts")
            .map(|c| c.concepts().to_vec())
            .unwrap_or_default()
    }
}

// ── Shared terminal task ──────────────────────────────────────────────

/// How long the pty must stay silent after the child has exited before the
/// task ends.
///
/// Waiting for the read side to close is not enough on its own: ConPTY keeps
/// the pty pipe open after the child exits, so a Windows pane whose command had
/// finished reported `running: true` with no exit code — and `paneStatus`'s exit
/// code is exactly what `paneRun` promises. The quiet window keeps that from
/// truncating output: anything the pty still holds arrives within it and
/// re-arms the deadline.
const EXIT_DRAIN_QUIET_MS: u64 = 500;

/// How often the child is polled for its exit status.
const CHILD_POLL_MS: u64 = 200;

/// After SIGWINCH, TUIs redraw and re-emit visible screen content as fresh
/// PTY bytes. Skip concept matching on those lines — they are not new shell
/// events. User-initiated UntilStop triggers (typed Enter) are unaffected.
/// An active capture drops them too: it withholds output from the grid, so
/// the repaint draws a screen the grid never had.
const POST_RESIZE_CONCEPT_SUPPRESS_MS: u64 = 750;

/// Current wall-clock time in unix milliseconds, for status primitives.
fn unix_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}
fn concept_match_suppressed(
    deadline: Option<tokio::time::Instant>,
    now: tokio::time::Instant,
) -> bool {
    deadline.is_some_and(|d| now < d)
}

struct TaskContext {
    id: u32,
    concepts: Arc<std::sync::RwLock<ConceptMatcher>>,
    session: CaptureSession,
    /// Notify-only matches, drained by GDScript and forwarded to the event
    /// socket. Dropped oldest-first, like the capture queue: a broad trigger
    /// must not grow memory if nobody is polling.
    notices: Arc<Mutex<Vec<ConceptNotice>>>,
    suppress_pty_concept_match_until: Option<tokio::time::Instant>,
    /// How long a resize arms [`Self::suppress_pty_concept_match_until`] for.
    post_resize_suppress: Duration,
}

impl TaskContext {
    fn pty_concept_match_suppressed(&self, now: tokio::time::Instant) -> bool {
        concept_match_suppressed(self.suppress_pty_concept_match_until, now)
    }

    /// Apply a concept match.
    ///
    /// `CaptureMode::SingleLine` is notify-only: the match is queued for the
    /// event channel and nothing else happens — no capture, no grid
    /// suppression, no pane involvement. `CaptureMode::UntilStop` starts a
    /// capture and returns its deadline so the caller can re-arm its timeout.
    fn apply_match(
        &mut self,
        matched: Option<(String, CaptureMode, String)>,
    ) -> Option<tokio::time::Instant> {
        match matched? {
            (name, CaptureMode::SingleLine, _) => {
                self.push_notice(name);
                None
            }
            (
                name,
                CaptureMode::UntilStop {
                    stop_timeout_ms, ..
                },
                target,
            ) if !self.session.is_active() => {
                let deadline = tokio::time::Instant::now() + Duration::from_millis(stop_timeout_ms);
                self.session.begin(name, target, deadline);
                Some(deadline)
            }
            _ => None,
        }
    }

    /// Queue a notify-only match, dropping the oldest when nobody has polled.
    fn push_notice(&self, concept_name: String) {
        const MAX_NOTICES: usize = 64;
        if let Some(mut notices) = lock_or_warn(&self.notices, "concept notices") {
            if notices.len() >= MAX_NOTICES {
                notices.remove(0);
            }
            notices.push(ConceptNotice { concept_name });
        }
    }
    fn new(
        id: u32,
        concepts: Arc<std::sync::RwLock<ConceptMatcher>>,
        session: CaptureSession,
        notices: Arc<Mutex<Vec<ConceptNotice>>>,
        post_resize_suppress: Duration,
    ) -> Self {
        Self {
            id,
            concepts,
            session,
            notices,
            suppress_pty_concept_match_until: None,
            post_resize_suppress,
        }
    }
}

/// Feed raw bytes to the grid if present.
fn feed_grid(grid: &Option<Arc<Mutex<TermGrid>>>, bytes: &[u8]) {
    if let Some(g) = grid
        && let Some(mut locked) = lock_or_warn(g, "pane grid")
    {
        locked.feed(bytes);
    }
}

/// Store a line in the grid history.
fn store_line(grid: &Option<Arc<Mutex<TermGrid>>>, line: &str) {
    if let Some(g) = grid
        && let Some(mut locked) = lock_or_warn(g, "pane grid")
    {
        locked.store_line(line);
    }
}

/// Maximum raw bytes buffered per capture before it is finalized early.
/// Bounds memory when a capture-mode concept matches an output flood.
const MAX_CAPTURE_BYTES: usize = 4 * 1024 * 1024;

/// Maximum captures held by a queue nobody polls (a pane queue while
/// GDScript stalls, the engine's orphan queue). Drop-oldest.
const MAX_BUFFERED_CAPTURES: usize = 64;

/// Mutable capture state, shared between the terminal task and the
/// `SpawnedTerminal` handle.
///
/// The task buffers PTY output here; `SpawnedTerminal::drop` finalizes what
/// is still in flight, because aborting the task skips its own
/// finalize-on-exit path.
struct CaptureState {
    buffer: Vec<Vec<u8>>,
    bytes: usize,
    active_name: Option<String>,
    active_target: Option<String>,
    deadline: Option<tokio::time::Instant>,
    next_event_id: u64,
    /// Where finalized captures go: normally the pane's queue, which
    /// GDScript polls every frame.
    sink: Arc<Mutex<Vec<CapturedOutput>>>,
    /// Raw bytes of finalized captures, kept for flush/acknowledge.
    buffers: Arc<Mutex<HashMap<u64, Vec<Vec<u8>>>>>,
}

/// Shared handle to a pane's capture state machine: buffering, deadline, and
/// finalization into the sink and the raw-chunk store.
///
/// Extracted from `run_terminal_task` so the capture lifecycle is
/// unit-testable without a real PTY, and shared with `SpawnedTerminal` so
/// tearing a pane down can finalize a capture the task still holds.
#[derive(Clone)]
struct CaptureSession {
    state: Arc<Mutex<CaptureState>>,
}

/// Push onto a bounded capture queue, dropping the oldest.
fn push_bounded(queue: &Arc<Mutex<Vec<CapturedOutput>>>, event: CapturedOutput) {
    if let Some(mut queue) = lock_or_warn(queue, "capture queue") {
        if queue.len() >= MAX_BUFFERED_CAPTURES {
            queue.remove(0);
        }
        queue.push(event);
    }
}

/// Finalize the state behind an already-held lock: parse the buffered chunks
/// into plain-text lines, hand the raw bytes to the chunk store, and publish
/// the event to the sink. Resets all capture state.
fn finalize_state(state: &mut CaptureState) -> Option<CapturedOutput> {
    // Inactive session: nothing was buffered, nothing to emit.
    state.active_name.as_ref()?;
    let id = state.next_event_id;
    state.next_event_id += 1;

    // Extract plain-text lines from buffered raw bytes
    let mut lp = crate::parser::LineParser::new();
    let mut lines = Vec::new();
    for chunk in &state.buffer {
        let parsed = lp.feed(chunk);
        lines.extend(parsed);
    }

    let concept_name = state.active_name.take().unwrap_or_default();
    let target = state.active_target.take().unwrap_or_default();
    let raw_bytes = std::mem::take(&mut state.buffer);
    state.bytes = 0;
    // A capture that buffered no bytes has nothing to flush or restore;
    // storing an empty entry would also take a slot in the bounded store and
    // evict a real capture's chunks.
    if raw_bytes.iter().any(|chunk| !chunk.is_empty())
        && let Some(mut bufs) = lock_or_warn(&state.buffers, "capture buffers")
    {
        if bufs.len() >= MAX_BUFFERED_CAPTURES
            && let Some(oldest) = bufs.keys().min().copied()
        {
            bufs.remove(&oldest);
        }
        bufs.insert(id, raw_bytes);
    }

    let event = CapturedOutput {
        id,
        concept_name,
        lines,
        target_pane_type: target,
    };
    push_bounded(&state.sink, event.clone());

    state.deadline = None;
    Some(event)
}

impl CaptureSession {
    fn new(
        buffers: Arc<Mutex<HashMap<u64, Vec<Vec<u8>>>>>,
        sink: Arc<Mutex<Vec<CapturedOutput>>>,
    ) -> Self {
        Self {
            state: Arc::new(Mutex::new(CaptureState {
                buffer: Vec::new(),
                bytes: 0,
                active_name: None,
                active_target: None,
                deadline: None,
                next_event_id: 0,
                sink,
                buffers,
            })),
        }
    }

    fn is_active(&self) -> bool {
        lock_or_warn(&self.state, "capture state")
            .map(|state| state.active_name.is_some())
            .unwrap_or(false)
    }

    fn begin(&self, name: String, target: String, deadline: tokio::time::Instant) {
        if let Some(mut state) = lock_or_warn(&self.state, "capture state") {
            state.active_name = Some(name);
            state.active_target = Some(target);
            state.deadline = Some(deadline);
        }
    }

    fn deadline(&self) -> Option<tokio::time::Instant> {
        lock_or_warn(&self.state, "capture state").and_then(|state| state.deadline)
    }

    /// Feed PTY output while capturing. Returns true when the session
    /// finalized itself (byte cap exceeded or deadline passed).
    fn feed_output(&self, bytes: Vec<u8>, now: tokio::time::Instant) -> bool {
        let Some(mut state) = lock_or_warn(&self.state, "capture state") else {
            return false;
        };
        if state.active_name.is_none() {
            return false;
        }
        state.bytes += bytes.len();
        state.buffer.push(bytes);
        let over_cap = state.bytes > MAX_CAPTURE_BYTES;
        let past_deadline = state.deadline.is_some_and(|d| now >= d);
        if over_cap || past_deadline {
            finalize_state(&mut state);
            true
        } else {
            false
        }
    }

    /// Emit the completed capture to the sink and store raw bytes for
    /// later flush/acknowledge. Resets all capture state.
    fn finalize(&self) -> Option<CapturedOutput> {
        let mut state = lock_or_warn(&self.state, "capture state")?;
        finalize_state(&mut state)
    }

    /// Finalize an in-flight capture into `sink` instead of this session's
    /// own queue.
    ///
    /// `SpawnedTerminal::drop` uses this: the pane's queue dies with the
    /// struct, so the capture goes to the engine's orphan queue, which the
    /// workspace keeps draining.
    fn finalize_to(&self, sink: Arc<Mutex<Vec<CapturedOutput>>>) -> Option<CapturedOutput> {
        let mut state = lock_or_warn(&self.state, "capture state")?;
        state.sink = sink;
        finalize_state(&mut state)
    }

    /// True when the active concept's `UntilStop` mode stops on user input.
    fn stops_on_input(&self, matcher: &ConceptMatcher) -> bool {
        let Some(state) = lock_or_warn(&self.state, "capture state") else {
            return false;
        };
        let Some(name) = state.active_name.as_deref() else {
            return false;
        };
        matcher.concepts().iter().any(|c| {
            c.name == name
                && matches!(
                    c.capture_mode,
                    CaptureMode::UntilStop {
                        stop_on_input: true,
                        ..
                    }
                )
        })
    }

    /// Remove buffered chunks for a capture ID from the shared buffer map.
    fn take_chunks(&self, id: &u64) -> Option<Vec<Vec<u8>>> {
        let state = lock_or_warn(&self.state, "capture state")?;
        let mut bufs = lock_or_warn(&state.buffers, "capture buffers")?;
        bufs.remove(id)
    }
}

/// Handle a command (FlushCapture / AcknowledgeCapture) from GDScript.
fn handle_command(
    input: &StdinInput,
    grid: &Option<Arc<Mutex<TermGrid>>>,
    session: &CaptureSession,
) {
    match input {
        StdinInput::FlushCapture(id) => {
            if let Some(chunks) = session.take_chunks(id) {
                let mut lp = crate::parser::LineParser::new();
                for chunk in &chunks {
                    feed_grid(grid, chunk);
                    let parsed_lines = lp.feed(chunk);
                    for line in &parsed_lines {
                        store_line(grid, line);
                    }
                }
            }
        }
        StdinInput::AcknowledgeCapture(id) => {
            if let Some(chunks) = session.take_chunks(id) {
                let total: usize = chunks.iter().map(|c| c.len()).sum();
                let mut all_bytes = Vec::with_capacity(total);
                for chunk in &chunks {
                    all_bytes.extend_from_slice(chunk);
                }
                // The shell prompt has no trailing newline and was
                // never emitted by the line parser. Extract the raw
                // bytes after the last \n and feed them to the grid.
                if let Some(pos) = all_bytes.iter().rposition(|&b| b == b'\n') {
                    let prompt_bytes = &all_bytes[pos + 1..];
                    if !prompt_bytes.is_empty() {
                        // The \r\n from Enter was buffered with the trigger
                        // chunk and never reached the grid. Prepend \r\n so
                        // the prompt starts on a fresh line.
                        feed_grid(grid, b"\r\n");
                        feed_grid(grid, prompt_bytes);
                    }
                } else {
                    // No newline at all — entire buffer is the prompt
                    feed_grid(grid, b"\r\n");
                    feed_grid(grid, &all_bytes);
                }
            }
        }
        _ => {}
    }
}

/// Service a control command that never touches the PTY writer queue:
/// resize (SIGWINCH ioctl, bounded channel) and capture flush/acknowledge
/// (grid-only work, guaranteed delivery on the unbounded capture channel).
fn handle_control_input(
    input: StdinInput,
    pty_handle: &mut crate::pty::PtyHandle,
    grid: &Option<Arc<Mutex<TermGrid>>>,
    ctx: &mut TaskContext,
) {
    match input {
        StdinInput::Resize { rows, cols } => {
            if let Err(e) = pty_handle.resize(rows, cols) {
                log::error!("[Pane {}] PTY resize error: {e}", ctx.id);
            }
            if let Some(g) = grid
                && let Some(mut locked) = lock_or_warn(g, "pane grid")
            {
                locked.resize(rows as usize, cols as usize);
            }
            ctx.suppress_pty_concept_match_until =
                Some(tokio::time::Instant::now() + ctx.post_resize_suppress);
        }
        StdinInput::FlushCapture(id) => {
            handle_command(&StdinInput::FlushCapture(id), grid, &ctx.session);
        }
        StdinInput::AcknowledgeCapture(id) => {
            handle_command(&StdinInput::AcknowledgeCapture(id), grid, &ctx.session);
        }
        StdinInput::Line(_) | StdinInput::Raw(_) => {}
    }
}

/// How often the terminal task retries a queued PTY write that is backed up.
const WRITE_RETRY_MS: u64 = 1;

/// Cap on writes queued behind a full PTY writer queue.
///
/// While the child stops reading, the loop keeps draining PTY output so exit
/// detection and capture deadlines stay live; replies generated from that
/// output queue here. Past this cap the loop stops draining PTY output until
/// the writer catches up, restoring the output queue's own backpressure so a
/// query-flooding child cannot grow the process. Once the child has exited,
/// buffered output still drains, but generated replies are dropped: no child
/// remains to read them, so they cannot grow the queue past the cap.
const MAX_PENDING_WRITES: usize = 64;

/// Try to hand queued writes to the PTY's writer thread without blocking.
///
/// A child that stops reading leaves the writer queue full, so `PtyHandle::send`
/// answers `WouldBlock`. That is not an error: the write stays at the head of
/// `pending`, returns `true` (the writer is still alive), and the terminal task
/// goes back to its select loop, which keeps draining PTY output, polling child
/// exit and re-evaluating capture deadlines while the write waits. A later pass
/// (the retry timer or any loop event) tries again.
///
/// The writer thread exits on the same fatal error this sees. Closing the
/// ingress here is what stops `send_text`/`send_line` from answering `true`
/// for bytes no thread will write: their `try_send` then answers `Closed`
/// until the task ends. Buffered stdin input is still drained (tokio's
/// `close` refuses new sends but yields what was already queued) while the
/// read side finishes; control commands use their own channel.
///
/// Returns whether the writer is still alive; on `false` the pending queue is
/// dropped and `stdin_rx` is closed.
fn flush_pending_writes(
    pending: &mut VecDeque<PendingWrite>,
    mut write: impl FnMut(&PendingWrite) -> Result<(), std::io::Error>,
    stdin_rx: &mut mpsc::Receiver<StdinInput>,
    id: u32,
) -> bool {
    while let Some(op) = pending.front() {
        match write(op) {
            Ok(()) => {
                pending.pop_front();
            }
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => return true,
            Err(e) => {
                log::error!("[Pane {id}] PTY write error ({}): {e}", op.what());
                stdin_rx.close();
                pending.clear();
                return false;
            }
        }
    }
    true
}

async fn run_terminal_task(
    mut ctx: TaskContext,
    mut pty_handle: crate::pty::PtyHandle,
    mut pty_rx: mpsc::Receiver<Vec<u8>>,
    mut stdin_rx: mpsc::Receiver<StdinInput>,
    mut resize_rx: mpsc::Receiver<StdinInput>,
    mut capture_rx: mpsc::UnboundedReceiver<StdinInput>,
    grid: Option<Arc<Mutex<TermGrid>>>,
) {
    // Initialize status primitives: pid and start time are known at spawn.
    if let Some(g) = &grid
        && let Some(mut locked) = lock_or_warn(g, "pane grid")
    {
        locked.status.pid = pty_handle.process_id();
        locked.status.started_unix_ms = unix_ms();
    }

    let mut line_parser = crate::parser::LineParser::new();

    // A safe "inactive" deadline (1 year from now) that won't overflow.
    const INACTIVE_DURATION: Duration = Duration::from_secs(86400 * 365);

    let timeout_sleep = tokio::time::sleep(INACTIVE_DURATION);
    tokio::pin!(timeout_sleep);

    // Child-exit watch. `pty_rx` closing is the usual signal (Unix closes the
    // read side when the child exits); on Windows it may never close, so the
    // child is polled too — see `EXIT_DRAIN_QUIET_MS`.
    let mut child_exit: Option<i32> = None;
    let mut exit_quiet_until: Option<tokio::time::Instant> = None;
    let mut child_poll = tokio::time::interval(Duration::from_millis(CHILD_POLL_MS));
    child_poll.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);

    // The input gate. A terminal write error means the writer thread exited;
    // `flush_pending_writes` closes the receiver, so every later
    // `send_text`/`send_line` answers `false` instead of claiming delivery.
    // `ingress_open` only disables this select branch once the close has been
    // drained to `None`; the read side keeps running to the exit code.
    let mut ingress_open = true;
    let mut resize_open = true;
    let mut capture_open = true;
    let mut writer_alive = true;
    // PTY writes that answered `WouldBlock` wait here instead of stalling a
    // select arm: the loop keeps running while the writer queue is full.
    let mut pending_writes: VecDeque<PendingWrite> = VecDeque::new();
    let retry_sleep = tokio::time::sleep(Duration::from_millis(WRITE_RETRY_MS));
    tokio::pin!(retry_sleep);

    loop {
        let can_read_stdin = ingress_open && pending_writes.is_empty();
        let retry_writes = !pending_writes.is_empty();
        // Keep draining output while the writer is backed up, so exit status
        // and capture deadlines still advance - but bounded, so replies the
        // output generates cannot grow without limit. Once the child has
        // exited, finish draining its buffered output regardless; the reply
        // loop below drops what that output generates.
        let can_read_pty = pending_writes.len() < MAX_PENDING_WRITES || child_exit.is_some();
        tokio::select! {
            _ = &mut retry_sleep, if retry_writes => {}
            _ = child_poll.tick() => {
                let now = tokio::time::Instant::now();
                if child_exit.is_none() {
                    // Sample the terminal's foreground process group for the
                    // status document the close confirmation reads. Cheap on
                    // Unix; `None` (unknown) where the platform cannot tell.
                    if let Some(g) = &grid
                        && let Some(mut locked) = lock_or_warn(g, "pane grid")
                    {
                        locked.status.foreground_job = pty_handle.foreground_job();
                    }
                    // `try_wait` does not consume the status on either backend
                    // (std caches it on Unix, Windows reads the exit code), so
                    // the teardown below still reads the same answer.
                    child_exit = pty_handle.try_wait();
                    if child_exit.is_some() {
                        if let Some(g) = &grid
                            && let Some(mut locked) = lock_or_warn(g, "pane grid")
                        {
                            locked.status.child_alive = false;
                        }
                        exit_quiet_until =
                            Some(now + Duration::from_millis(EXIT_DRAIN_QUIET_MS));
                    }
                } else if exit_quiet_until.is_some_and(|deadline| now >= deadline) {
                    break;
                }
            }
            _ = &mut timeout_sleep => {
                // Capture timeout fired
                if ctx.session.is_active() {
                    ctx.session.finalize();
                }
                timeout_sleep.as_mut().reset(tokio::time::Instant::now() + INACTIVE_DURATION);
            }
            msg = pty_rx.recv(), if can_read_pty => {
                let Some(bytes) = msg else { break; };
                // The child is gone but the pty may still hand over what it
                // buffered; only silence ends the task.
                if child_exit.is_some() {
                    exit_quiet_until =
                        Some(tokio::time::Instant::now() + Duration::from_millis(EXIT_DRAIN_QUIET_MS));
                }
                // Update liveness: any PTY output means the pane was active.
                if let Some(g) = &grid
                    && let Some(mut locked) = lock_or_warn(g, "pane grid")
                {
                    locked.status.last_output_unix_ms = Some(unix_ms());
                }
                if ctx.session.is_active() {
                    // In capture mode: buffer raw bytes, don't feed grid.
                    // The line parser is withheld with the grid too: it keeps
                    // `current_line`/`cr_stash` across feeds, so feeding it
                    // withheld bytes would let a partial captured line merge
                    // into the first line parsed after the capture ends,
                    // contaminating stored history and concept matching.
                    // feed_output finalizes on byte cap or deadline.
                    let now = tokio::time::Instant::now();
                    if ctx.pty_concept_match_suppressed(now) {
                        // A capture withholds PTY output from the grid, so it
                        // never sees what it is buffering. Bytes printed right
                        // after SIGWINCH are the child's repaint of a screen
                        // the grid never had: not new output, and buffering
                        // them would put a duplicate prompt into the routed
                        // capture and spend the 4 MiB budget on redraws under
                        // repeated resizes. Drop them — the alternative,
                        // feeding the repaint into the frozen grid, paints it
                        // onto stale content.
                    } else if ctx.session.feed_output(bytes, now) {
                        timeout_sleep
                            .as_mut()
                            .reset(tokio::time::Instant::now() + INACTIVE_DURATION);
                    } else if let Some(deadline) = ctx.session.deadline() {
                        timeout_sleep.as_mut().reset(deadline);
                    }
                } else {
                    // Normal mode: match concepts against output lines. A
                    // match starts a capture — nothing is ever injected.
                    let (lines, line_ends) = line_parser.feed_with_ends(&bytes);
                    // Tier 2 OSC declaration — spoofable by design, display
                    // state only. Consumed only here; a batch that starts a
                    // capture discards the trailing declaration below, so
                    // replayed capture bytes cannot re-declare state and no
                    // stale declaration carries over.
                    let mut declared = line_parser.take_declared_state();
                    let now = tokio::time::Instant::now();
                    // Full-screen applications repaint themselves; their redraw
                    // lines are presentation, not shell output (e.g. an OMP TUI
                    // redrawing a transcript line containing "cat"). Never
                    // concept-match alternate-screen output.
                    let alt_screen = grid
                        .as_ref()
                        .and_then(|g| lock_or_warn(g, "pane grid"))
                        .is_some_and(|g| g.is_alt_screen());
                    let mut keep_lines = lines.len();
                    let mut capture_tail_start = None;
                    if !alt_screen && !ctx.pty_concept_match_suppressed(now) {
                        // One read lock for the batch rather than one per line:
                        // the matcher is pure, so the lock only has to keep a
                        // concept reload from landing mid-batch. The guard comes
                        // off a cloned handle, so it does not borrow `ctx` and
                        // `apply_match` can still take it mutably.
                        let concepts = Arc::clone(&ctx.concepts);
                        let matcher = read_or_warn(&concepts, "concepts");
                        for (index, line) in lines.iter().enumerate() {
                            if line.len() > crate::parser::MAX_LINE_LEN {
                                // Oversized line — skip concept matching to bound
                                // regex cost. Grid and history still get it.
                                continue;
                            }
                            let matched = matcher.as_ref().and_then(|m| m.match_line(line));
                            if let Some(deadline) = ctx.apply_match(matched) {
                                // A capture started mid-chunk: the parser
                                // already consumed the whole chunk, so reset
                                // its pending text and in-flight sequence
                                // state and stop treating the rest of this
                                // batch as normal output (parse/history/state/
                                // match). The bytes after the trigger line are
                                // buffered by the capture instead of reaching
                                // the grid or history.
                                line_parser.discard_partial();
                                declared = None;
                                keep_lines = index + 1;
                                capture_tail_start = Some(
                                    line_ends
                                        .get(index)
                                        .copied()
                                        .unwrap_or(bytes.len()),
                                );
                                timeout_sleep.as_mut().reset(deadline);
                                break;
                            }
                        }
                        let lines = &lines[..keep_lines];
                        // Tier 2: OSC `gpty_state=<value>` declarations.
                        // Rate-limited — a prompt that reprints the
                        // declaration (or pasted text) must not churn the
                        // display state.
                        if let Some(state) = declared
                            && let Some(g) = &grid
                            && let Some(mut locked) = lock_or_warn(g, "pane grid")
                        {
                            let ok = locked
                                .agent_state
                                .last_declaration_unix_ms
                                .map(|t| {
                                    unix_ms().saturating_sub(t)
                                        >= crate::agent_state::DECLARATION_MIN_INTERVAL_MS
                                })
                                .unwrap_or(true);
                            if ok {
                                locked
                                    .agent_state
                                    .observe(StateTier::Tier2, state, unix_ms());
                                locked.agent_state.last_declaration_unix_ms =
                                    Some(unix_ms());
                            }
                        }
                        // Tier 3: conservative failure patterns + TTL decay.
                        if let Some(g) = &grid
                            && let Some(mut locked) = lock_or_warn(g, "pane grid")
                        {
                            for line in lines {
                                if line.len() > crate::parser::MAX_LINE_LEN {
                                    continue;
                                }
                                if crate::agent_state::tier3_failure_match(line) {
                                    locked.agent_state.observe(
                                        StateTier::Tier3,
                                        AgentState::Failed,
                                        unix_ms(),
                                    );
                                    locked.agent_state.last_t3_signal_unix_ms =
                                        Some(unix_ms());
                                    break;
                                }
                            }
                            locked.agent_state.decay_t3(
                                unix_ms(),
                                crate::agent_state::TIER3_TTL_MS,
                            );
                        }
                    }
                    let grid_end = capture_tail_start.unwrap_or(bytes.len());
                    feed_grid(&grid, &bytes[..grid_end]);
                    for line in &lines[..keep_lines] {
                        store_line(&grid, line);
                    }
                    if let Some(tail_start) = capture_tail_start {
                        let tail = &bytes[tail_start..];
                        if !tail.is_empty()
                            && ctx.session.feed_output(tail.to_vec(), now)
                        {
                            timeout_sleep
                                .as_mut()
                                .reset(tokio::time::Instant::now() + INACTIVE_DURATION);
                        }
                    }
                }
            }
            msg = resize_rx.recv(), if resize_open => {
                let Some(input) = msg else {
                    resize_open = false;
                    continue;
                };
                handle_control_input(input, &mut pty_handle, &grid, &mut ctx);
            }
            msg = capture_rx.recv(), if capture_open => {
                let Some(input) = msg else {
                    capture_open = false;
                    continue;
                };
                handle_control_input(input, &mut pty_handle, &grid, &mut ctx);
            }
            msg = stdin_rx.recv(), if can_read_stdin => {
                let Some(input) = msg else {
                    // Every sender is gone, or a terminal write error closed
                    // the ingress. Stop polling the branch; the read side and
                    // the exit path still run.
                    ingress_open = false;
                    continue;
                };
                // Only real user input (typed lines or raw keys) reaches this
                // channel and may stop an active capture.
                if writer_alive && ctx.session.is_active() {
                    let matcher = read_or_warn(&ctx.concepts, "concepts");
                    let stops = matcher
                        .as_deref()
                        .is_some_and(|m| ctx.session.stops_on_input(m));
                    if stops {
                        ctx.session.finalize();
                        timeout_sleep
                            .as_mut()
                            .reset(tokio::time::Instant::now() + INACTIVE_DURATION);
                    }
                }
                match input {
                    StdinInput::Line(line) => {
                        // A queued line whose writer is already gone never
                        // reaches the child: skip the concept match that would
                        // otherwise fire on input that was not delivered.
                        if writer_alive
                            && !ctx.session.is_active()
                            && line.len() <= crate::parser::MAX_LINE_LEN
                        {
                            let matched = read_or_warn(&ctx.concepts, "concepts")
                                .as_deref()
                                .and_then(|m| m.match_line(&line));
                            if let Some(deadline) = ctx.apply_match(matched) {
                                timeout_sleep.as_mut().reset(deadline);
                            }
                        }
                        if writer_alive {
                            pending_writes.push_back(PendingWrite::Line(line));
                        }
                    }
                    StdinInput::Raw(data) => {
                        if writer_alive {
                            pending_writes.push_back(PendingWrite::Raw(data));
                        }
                    }
                    // Resize and capture commands arrive on their own
                    // channels (`resize_rx`, `capture_rx`).
                    StdinInput::Resize { .. }
                    | StdinInput::FlushCapture(_)
                    | StdinInput::AcknowledgeCapture(_) => {}
                }
            }
        }
        // Deliver emulator-generated replies (DSR cursor-position reports,
        // mode reports) to the child process. TUIs query the cursor after
        // SIGWINCH and fall back to broken re-anchoring without the answer.
        // Collect the replies under the lock, then queue them with the guard
        // dropped: writing them while holding the grid mutex would stall every
        // consumer of that grid — including the GDScript render poll —
        // whenever the child stops draining its stdin.
        //
        // Drain in batches that fit the remaining pending-write budget so a
        // single output chunk full of queries (up to READ_BUF_SIZE bytes can
        // produce hundreds of replies) cannot push `pending_writes` past
        // MAX_PENDING_WRITES; replies that do not fit stay queued in the grid.
        loop {
            let budget = if !writer_alive || child_exit.is_some() {
                usize::MAX
            } else {
                MAX_PENDING_WRITES.saturating_sub(pending_writes.len())
            };
            if budget == 0 {
                break;
            }
            let replies = match &grid {
                Some(g) => lock_or_warn(g, "pane grid")
                    .map(|mut locked| locked.drain_replies_up_to(budget))
                    .unwrap_or_default(),
                None => Vec::new(),
            };
            let drained = replies.len();
            for reply in replies {
                if !writer_alive {
                    break;
                }
                // No reader remains once the child has exited: dropping the reply
                // keeps the pending queue bounded even though buffered output keeps
                // draining past MAX_PENDING_WRITES.
                if child_exit.is_some() {
                    continue;
                }
                // A query's answer is not optional: dropping it leaves the TUI
                // re-anchoring against a cursor position it never learned. Queue it
                // behind any pending write so it keeps the same backpressure.
                pending_writes.push_back(PendingWrite::Reply(reply));
            }
            if !writer_alive || child_exit.is_some() || drained < budget {
                break;
            }
            // The batch filled the budget. Flush before draining the next one
            // so the cap holds throughout the drain; stop if the writer is
            // backed up.
            writer_alive = flush_pending_writes(
                &mut pending_writes,
                |op| op.write(&mut pty_handle),
                &mut stdin_rx,
                ctx.id,
            );
            if !writer_alive || pending_writes.len() >= MAX_PENDING_WRITES {
                break;
            }
        }
        if writer_alive {
            writer_alive = flush_pending_writes(
                &mut pending_writes,
                |op| op.write(&mut pty_handle),
                &mut stdin_rx,
                ctx.id,
            );
        }
        if !pending_writes.is_empty() {
            retry_sleep
                .as_mut()
                .reset(tokio::time::Instant::now() + Duration::from_millis(WRITE_RETRY_MS));
        }
    }

    // Task exit: the PTY read side closed, so the child has exited (or the
    // pane was torn down). A capture still in flight is finalized first: the
    // child is gone, so no timeout or keystroke will arrive to stop it and
    // its buffered output would otherwise be dropped unreported. This is the
    // `pane-run` case, where a command that triggers a concept and then exits
    // would lose the very output the concept was capturing.
    ctx.session.finalize();

    // Record the exit code for paneStatus/paneRun. The pty read side closing
    // is not the same instant as the process becoming reapable: a child that
    // closed its pty fds a moment before it exited answers a single
    // non-blocking probe with None, which reports "no exit code" for a command
    // that did exit — `paneRun`'s whole contract. Poll briefly instead; a
    // child that outlives its pty (a daemon that closed its fds) keeps None,
    // and the task is ending anyway.
    let mut exit_code = pty_handle.try_wait();
    for _ in 0..200 {
        if exit_code.is_some() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
        exit_code = pty_handle.try_wait();
    }
    if let Some(g) = &grid
        && let Some(mut locked) = lock_or_warn(g, "pane grid")
    {
        locked.status.exit_code = exit_code;
        // The final answer for the close guard: a reap that found nothing
        // means a process is still out there, even though nothing drains this
        // pane any more. (`running` stays false — see `status_json`.)
        locked.status.child_alive = exit_code.is_none();
        // Tier 3 exit heuristic (display only): a shell that died with a
        // non-zero code failed; zero exits fall back to Idle.
        if let Some(code) = locked.status.exit_code
            && code != 0
        {
            locked
                .agent_state
                .observe(StateTier::Tier3, AgentState::Failed, unix_ms());
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[cfg(unix)]
    use crate::types::Action;
    use crate::types::{CaptureMode, Concept, TerminalConfig};
    use regex::Regex;
    #[tokio::test]
    async fn test_spawn_terminal_and_resize() {
        let engine = WorkspaceEngine::new(vec![]);
        let config = TerminalConfig { id: 42 };

        #[cfg(windows)]
        let cmd = "cmd.exe";
        #[cfg(not(windows))]
        let cmd = "sh";

        let spawned = engine
            .spawn_terminal_with_grid(config, cmd, &[], &[], &[], 24, 80)
            .await
            .expect("Failed to spawn terminal");

        assert!(
            spawned.handle.resize_pty(50, 100),
            "the resize queue must accept the resize"
        );

        let resized = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| grid.num_rows() == 50 && grid.num_cols() == 100)
                .unwrap_or(false)
        })
        .await;
        assert!(resized, "the grid must follow the PTY resize");
        if let Ok(grid) = spawned.grid.lock() {
            assert_eq!(grid.num_rows(), 50);
            assert_eq!(grid.num_cols(), 100);
        }

        spawned.handle.send_line("echo hello");

        // The shell's *output* is a line that is exactly "hello". The typed
        // command line ("… echo hello") contains the word too, and a prompt
        // alone contains 'e' and 'h', so only a whole-line match shows the
        // command ran and its output reached the grid.
        let rendered = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| visible_lines(&grid).iter().any(|line| line == "hello"))
                .unwrap_or(false)
        })
        .await;
        assert!(
            rendered,
            "the output of `echo hello` must reach the grid as its own line"
        );
    }

    /// The resize a pane asks for moves both halves: the grid *and* the child's
    /// own window size. The child is the only witness for the second half —
    /// ask it, through the pty, for the size the kernel gave it.
    #[cfg(unix)]
    #[tokio::test]
    async fn a_resize_reaches_the_grid_and_the_child() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(TerminalConfig { id: 11 }, "sh", &[], &[], &[], 24, 80)
            .await
            .expect("spawn");

        assert!(
            spawned.resize(30, 90),
            "a fresh grid must take the new dimensions"
        );
        assert_eq!(
            spawned
                .grid
                .lock()
                .ok()
                .map(|g| (g.num_rows(), g.num_cols())),
            Some((30, 90)),
            "the grid must hold the new dimensions"
        );

        spawned.handle.send_line("stty size");
        let moved = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| grid.plain_text(2000).iter().any(|l| l.trim() == "30 90"))
                .unwrap_or(false)
        })
        .await;
        assert!(
            moved,
            "the child must see the new window size, not just the grid"
        );
    }

    /// A full resize queue must report a refused resize instead of moving only
    /// the grid; once the queue drains, the same call must succeed and reach
    /// the child. The default current-thread test runtime keeps the task from
    /// draining the channel between the synchronous sends below.
    #[cfg(unix)]
    #[tokio::test]
    async fn a_full_control_queue_reports_a_dropped_resize_and_the_retry_reaches_the_child() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(TerminalConfig { id: 13 }, "sh", &[], &[], &[], 24, 80)
            .await
            .expect("spawn");

        for queued in 0..(super::STDIN_QUEUE_CAP - 1) {
            assert!(
                spawned.handle.resize_pty(20, 60),
                "the resize queue must accept up to its cap (queued {queued})"
            );
        }
        // FIFO sentinel: when the task applies this last queued message the
        // whole backlog has drained.
        assert!(
            spawned.handle.resize_pty(25, 65),
            "the last queue slot must be usable"
        );

        assert!(
            !spawned.resize(30, 90),
            "a resize whose PTY enqueue is refused must report the refusal"
        );
        assert_eq!(
            spawned
                .grid
                .lock()
                .ok()
                .map(|g| (g.num_rows(), g.num_cols())),
            Some((24, 80)),
            "a refused resize must not advance the grid alone"
        );

        let drained = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .ok()
                .map(|g| (g.num_rows(), g.num_cols()))
                == Some((25, 65))
        })
        .await;
        assert!(drained, "the terminal task must drain the queued resizes");

        assert!(
            spawned.resize(30, 90),
            "a retry after the resize queue drains must succeed"
        );
        assert_eq!(
            spawned
                .grid
                .lock()
                .ok()
                .map(|g| (g.num_rows(), g.num_cols())),
            Some((30, 90)),
            "the retried resize must move the grid"
        );

        spawned.handle.send_line("stty size");
        let moved = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| {
                    grid.plain_text(2000)
                        .iter()
                        .any(|line| line.trim() == "30 90")
                })
                .unwrap_or(false)
        })
        .await;
        assert!(
            moved,
            "the retried resize must reach the child's window size"
        );
    }

    /// Once the terminal task has ended (its child exited), a resize has no PTY
    /// half left to keep in step: it must still adopt the new size in the grid
    /// and report success, or the pane's debounce retries forever while the
    /// grid stays frozen at its exit-time dimensions.
    #[cfg(unix)]
    #[tokio::test]
    async fn a_resize_after_the_terminal_task_ends_still_moves_the_grid() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 15 },
                "sh",
                &["-c", "exit 0"],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        let ended = wait_until(Duration::from_secs(10), || spawned.task_finished()).await;
        assert!(ended, "the child's exit must end the terminal task");

        assert!(
            spawned.resize(30, 90),
            "a resize after the task ends must be accepted, not refused forever"
        );
        assert_eq!(
            spawned
                .grid
                .lock()
                .ok()
                .map(|g| (g.num_rows(), g.num_cols())),
            Some((30, 90)),
            "the grid must adopt the new dimensions without a PTY to resize"
        );

        assert!(
            spawned.resize(40, 100),
            "every later resize must still converge after the task ended"
        );
        assert_eq!(
            spawned
                .grid
                .lock()
                .ok()
                .map(|g| (g.num_rows(), g.num_cols())),
            Some((40, 100)),
            "the second resize must move the grid too"
        );
    }

    #[test]
    fn terminal_dimensions_clamp_to_the_pty_window_range() {
        assert_eq!(clamp_terminal_dimensions(0, 0), (1, 1));
        assert_eq!(clamp_terminal_dimensions(30, 90), (30, 90));
        assert_eq!(
            clamp_terminal_dimensions(u16::MAX as usize + 5, u16::MAX as usize + 5),
            (u16::MAX as usize, u16::MAX as usize)
        );
    }

    /// A refused resize (poisoned grid lock) must not move the child either:
    /// resizing the PTY alone makes the shell reflow at a width the emulator
    /// never applied, and nothing re-sends the size it is already at. The grid
    /// cannot be read through a poisoned lock, so the child reports its own
    /// window size to a file — the pty is the only channel back, and it is the
    /// one being checked.
    #[cfg(unix)]
    #[tokio::test]
    async fn a_refused_resize_leaves_the_child_where_it_was() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(TerminalConfig { id: 12 }, "sh", &[], &[], &[], 24, 80)
            .await
            .expect("spawn");

        // Poison the grid exactly as a panic that died holding the guard does.
        let grid = Arc::clone(&spawned.grid);
        let poisoned = std::panic::catch_unwind(move || {
            let _guard = grid.lock().expect("a fresh grid is not poisoned");
            panic!("poison the pane grid");
        });
        assert!(poisoned.is_err(), "the closure must have panicked");
        assert!(spawned.grid.lock().is_err(), "the grid must be poisoned");

        assert!(
            !spawned.resize(30, 90),
            "a poisoned grid must report the refusal to the caller"
        );

        let tmp = tempfile::TempDir::new().expect("temp dir");
        let report = tmp.path().join("resize-report");
        spawned
            .handle
            .send_line(&format!("stty size > '{}'", report.display()));
        let observed = wait_until(Duration::from_secs(10), || {
            std::fs::read_to_string(&report)
                .map(|s| s.trim() == "24 80")
                .unwrap_or(false)
        })
        .await;
        assert!(
            observed,
            "the child must still report the size it was spawned at"
        );
    }

    /// A pane whose child closes its pty and keeps running ends its terminal
    /// task with no exit code — the same state a panicked task leaves, and the
    /// one `exit_code` alone reads as "still running". Nothing drains such a
    /// pane any more, so `paneStatus` has to say it stopped and why; a consumer
    /// waiting for exit would otherwise wait forever.
    #[cfg(unix)]
    #[tokio::test]
    async fn a_task_that_ends_without_an_exit_code_is_reported_as_stopped() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 13 },
                "sh",
                // Closing all three fds detaches the child from the pty: the
                // read side ends while `sleep` outlives it, so the reap finds
                // nothing to report and the task ends without an exit code.
                &["-c", "exec 0<&- 1>&- 2>&-; sleep 30"],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        let ended = wait_until(Duration::from_secs(20), || spawned.task_finished()).await;
        assert!(
            ended,
            "the task must end once the child stops using its pty"
        );

        let status = pane_status(&spawned);
        assert_eq!(
            status["running"],
            serde_json::json!(false),
            "a pane nothing drains must not report itself as running: {status}"
        );
        assert_eq!(status["exit_code"], serde_json::Value::Null);
        assert_eq!(
            status["exit_reason"],
            serde_json::json!("task_ended"),
            "the status must say why the pane stopped: {status}"
        );
        // `running` answers "is an exit code still to come", and that is what
        // keeps a waiter from hanging. The close guard asks the other
        // question — a close still SIGKILLs this process group — and this
        // field is its answer: the `sleep` outlived the task, so the child
        // was never reaped.
        assert_eq!(
            status["child_alive"],
            serde_json::json!(true),
            "the child outlived the task; a close would still kill it: {status}"
        );
    }

    /// The other branch of the same document: a pane that is up is running, and
    /// no reason is invented for it. `pane-status` in the smoke suite reads
    /// exactly this field.
    #[tokio::test]
    async fn a_live_pane_reports_running() {
        let engine = WorkspaceEngine::new(vec![]);
        #[cfg(windows)]
        let cmd = "cmd.exe";
        #[cfg(not(windows))]
        let cmd = "sh";
        let spawned = engine
            .spawn_terminal_with_grid(TerminalConfig { id: 14 }, cmd, &[], &[], &[], 24, 80)
            .await
            .expect("spawn");

        let status = pane_status(&spawned);
        assert_eq!(
            status["running"],
            serde_json::json!(true),
            "a live pane must report running: {status}"
        );
        assert_eq!(status["exit_reason"], serde_json::Value::Null);
        assert_eq!(
            status["child_alive"],
            serde_json::json!(true),
            "the spawned child has not been reaped: {status}"
        );
    }

    /// A pane now starts its child on the first layout pass, so every terminal
    /// reports one frame with no session at all. That frame must still answer
    /// the documented document — a status read taken in a pane's own spawn
    /// frame parses it instead of failing, and says nothing is running yet.
    #[tokio::test]
    async fn the_unstarted_status_document_has_the_keys_a_live_one_has() {
        let engine = WorkspaceEngine::new(vec![]);
        #[cfg(windows)]
        let cmd = "cmd.exe";
        #[cfg(not(windows))]
        let cmd = "sh";
        let spawned = engine
            .spawn_terminal_with_grid(TerminalConfig { id: 16 }, cmd, &[], &[], &[], 24, 80)
            .await
            .expect("spawn");

        let live = pane_status(&spawned);
        let unstarted: serde_json::Value =
            serde_json::from_str(&unstarted_status_json()).expect("unstarted status JSON");
        let live_object = live.as_object().expect("live status object");
        let unstarted_object = unstarted.as_object().expect("unstarted status object");
        assert_eq!(
            live_object.keys().collect::<Vec<_>>(),
            unstarted_object.keys().collect::<Vec<_>>(),
            "the no-session document must carry every key a live one does: {unstarted}"
        );
        assert_eq!(
            unstarted["running"],
            serde_json::json!(false),
            "{unstarted}"
        );
        assert_eq!(unstarted["pid"], serde_json::Value::Null, "{unstarted}");
        assert_eq!(
            unstarted["exit_code"],
            serde_json::Value::Null,
            "{unstarted}"
        );
        assert_eq!(
            unstarted["exit_reason"],
            serde_json::Value::Null,
            "{unstarted}"
        );
        assert_eq!(
            unstarted["foreground_job"],
            serde_json::Value::Null,
            "{unstarted}"
        );
        assert_eq!(
            unstarted["child_alive"],
            serde_json::json!(false),
            "{unstarted}"
        );
        assert_eq!(
            unstarted["agent_state"],
            serde_json::json!("idle"),
            "{unstarted}"
        );
        assert_eq!(
            unstarted["agent_state_tier"],
            serde_json::Value::Null,
            "{unstarted}"
        );
    }

    /// The close confirmation's observable: a shell at its prompt reports no
    /// foreground job, and a command typed at that prompt reports one.
    ///
    /// Unix only — Windows/ConPTY has no foreground-process-group notion, so
    /// the status answers `null` there and the GUI treats a running shell as
    /// possibly busy. `-m` forces job control, so the shell puts the command
    /// in its own process group the way the default interactive shell does.
    #[tokio::test]
    #[cfg(unix)]
    async fn foreground_job_follows_a_command_typed_at_the_prompt() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 15 },
                "sh",
                &["-i", "-m"],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        let at_prompt = wait_until(Duration::from_secs(20), || {
            spawned
                .grid
                .lock()
                .map(|g| {
                    g.status.last_output_unix_ms.is_some() && g.status.foreground_job == Some(false)
                })
                .unwrap_or(false)
        })
        .await;
        assert!(
            at_prompt,
            "a shell at its prompt must report no foreground job: {}",
            pane_status(&spawned)
        );

        spawned.handle.send_line("sleep 30");
        let running = wait_until(Duration::from_secs(20), || {
            spawned
                .grid
                .lock()
                .map(|g| g.status.foreground_job == Some(true))
                .unwrap_or(false)
        })
        .await;
        assert!(
            running,
            "a foreground command must be reported: {}",
            pane_status(&spawned)
        );
        assert_eq!(
            pane_status(&spawned)["foreground_job"],
            serde_json::json!(true),
            "the status document carries the field the GUI reads"
        );
    }

    /// A background job never took the terminal, so it must not turn the
    /// close confirmation on — the test is "foreground", not "a descendant
    /// exists". `READY` proves the background command was started before the
    /// assertion, so a permanently-false sample cannot pass it.
    #[tokio::test]
    #[cfg(unix)]
    async fn a_background_descendant_is_not_a_foreground_job() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 16 },
                "sh",
                &["-c", "sleep 30 & echo READY; wait"],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        let started = wait_until(Duration::from_secs(20), || {
            spawned
                .grid
                .lock()
                .map(|g| g.plain_text(50).join("\n").contains("READY"))
                .unwrap_or(false)
        })
        .await;
        assert!(started, "the background command must have started");

        // The status poll samples `foreground_job` every 200 ms; READY can be
        // in the grid before the first sample, so wait for one instead of
        // asserting against the initial `None`.
        let sampled = wait_until(Duration::from_secs(20), || {
            spawned
                .grid
                .lock()
                .map(|g| g.status.foreground_job.is_some())
                .unwrap_or(false)
        })
        .await;
        assert!(sampled, "the status poll must sample the foreground job");

        // Bind the value before the assert: the guard from `grid.lock()`
        // lives to the end of its statement, and the assertion's failure
        // message calls `pane_status`, which locks the same non-reentrant
        // mutex - a failing assert deadlocked its own message.
        let foreground = spawned.grid.lock().expect("grid").status.foreground_job;
        assert_eq!(
            foreground,
            Some(false),
            "a background descendant is not a foreground job: {}",
            pane_status(&spawned)
        );
    }

    /// Parse the pane's status document the way a consumer sees it.
    fn pane_status(spawned: &SpawnedTerminal) -> serde_json::Value {
        let grid = spawned.grid.lock().expect("grid");
        serde_json::from_str(&spawned.status_json(&grid)).expect("status JSON")
    }

    /// Wait for a state that a real PTY and a real child process produce.
    ///
    /// These budgets are wall-clock, so they must survive a loaded machine: a
    /// parallel `cargo test --workspace` run has the rest of the suite
    /// forking children at the same time, which slows spawn and the reader
    /// thread by an order of magnitude. A tight budget then reports a product
    /// bug that is not there — which is exactly how this suite flaked.
    async fn wait_until(budget: Duration, mut check: impl FnMut() -> bool) -> bool {
        let deadline = tokio::time::Instant::now() + budget;
        loop {
            if check() {
                return true;
            }
            if tokio::time::Instant::now() >= deadline {
                return false;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    }

    /// A pane whose shell exits must report that exit even when the pty stays
    /// open — a background job of the shell holds it, and on Windows ConPTY
    /// keeps it open whatever the child does. Waiting for the read side to close
    /// alone left `paneStatus.running` true with no exit code for a command that
    /// had finished, which is exactly what `paneRun` promises.
    #[tokio::test]
    async fn a_shell_that_exits_while_the_pty_is_held_open_is_still_reported() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 7 },
                "sh",
                // The grandchild ignores SIGHUP (which the kernel delivers to
                // the foreground group when the session leader exits) and
                // inherits the pty, so the read side never reaches EOF while
                // the shell is already gone — the Windows/ConPTY shape.
                &["-c", "echo BYE; (trap '' HUP; sleep 30) & exit 5"],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        let reported = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| grid.status.exit_code == Some(5))
                .unwrap_or(false)
        })
        .await;
        assert!(
            reported,
            "the exit code must be reported even while a descendant holds the pty"
        );

        // The third branch of the status document: a reap that *did* produce a
        // code is not a dead task, and the reason says so.
        let status = pane_status(&spawned);
        assert_eq!(status["running"], serde_json::json!(false), "{status}");
        assert_eq!(status["exit_code"], serde_json::json!(5), "{status}");
        assert_eq!(
            status["exit_reason"],
            serde_json::json!("exited"),
            "{status}"
        );
        // The shell was reaped; its background descendant never owned the
        // terminal, so it is not a foreground job and does not make the child
        // read as alive either.
        assert_eq!(status["child_alive"], serde_json::json!(false), "{status}");

        // Ending the task early is only correct if what the pty already held
        // was still delivered.
        let rendered = spawned
            .grid
            .lock()
            .map(|grid| grid.plain_text(50).join("\n"))
            .unwrap_or_default();
        assert!(
            rendered.contains("BYE"),
            "output that preceded the exit must not be truncated; got {rendered:?}"
        );
    }

    /// Poll the spawned terminal's agent state until it leaves Idle.
    #[cfg(unix)]
    async fn wait_for_state(spawned: &SpawnedTerminal) -> crate::agent_state::AgentState {
        let observed = wait_until(Duration::from_secs(20), || match spawned.grid.lock() {
            Ok(grid) => {
                grid.agent_state.state != crate::agent_state::AgentState::Idle
                    || grid.status.exit_code.is_some()
            }
            Err(_) => false,
        })
        .await;
        assert!(
            observed,
            "the pane never reached a non-Idle agent state or exited"
        );
        spawned
            .grid
            .lock()
            .map(|grid| grid.agent_state.state)
            .unwrap_or(crate::agent_state::AgentState::Idle)
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn osc_declaration_sets_tier2_state() {
        use crate::agent_state::AgentState;
        let engine = WorkspaceEngine::new(vec![]);
        let config = TerminalConfig { id: 51 };
        let spawned = engine
            .spawn_terminal_with_grid(
                config,
                "sh",
                &["-c", "printf '\\033]gpty_state=working\\007'; sleep 1"],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("Failed to spawn terminal");
        assert_eq!(
            wait_for_state(&spawned).await,
            AgentState::Working,
            "an OSC gpty_state=working declaration must set Tier 2 state"
        );
    }

    /// A declaration with a value outside the whitelist is ignored — and, as
    /// the test's own control, the parser keeps working around it.
    ///
    /// The old form of this test ran a lone bad declaration and expected
    /// `Idle`, which is also what a parser that handled *no* declaration
    /// would leave — it could not fail for the reason it was written. This
    /// one declares a valid state, then an unknown value, then another valid
    /// state, spaced past the 500 ms rate limit so the bad value is judged on
    /// its content and not discarded for arriving too soon. Sampling the state
    /// throughout shows the bad value neither reset it nor wedged the parser,
    /// and the grid shows the sequence was consumed rather than printed.
    #[cfg(unix)]
    #[tokio::test]
    async fn osc_declaration_ignores_unknown_values() {
        use crate::agent_state::AgentState;
        let engine = WorkspaceEngine::new(vec![]);
        let config = TerminalConfig { id: 52 };
        let spawned = engine
            .spawn_terminal_with_grid(
                config,
                "sh",
                &[
                    "-c",
                    "printf '\\033]gpty_state=working\\007'; sleep 0.7; \
                     printf '\\033]gpty_state=evi1\\007'; sleep 0.7; \
                     printf '\\033]gpty_state=completed\\007'; sleep 1",
                ],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("Failed to spawn terminal");
        assert_eq!(wait_for_state(&spawned).await, AgentState::Working);

        let mut seen = vec![AgentState::Working];
        let reached_completed = wait_until(Duration::from_secs(20), || {
            let state = spawned
                .grid
                .lock()
                .map(|grid| grid.agent_state.state)
                .unwrap_or(AgentState::Idle);
            if seen.last() != Some(&state) {
                seen.push(state);
            }
            state == AgentState::Completed
        })
        .await;
        assert!(
            reached_completed,
            "a valid declaration after the bad one must still be accepted (saw {seen:?})"
        );
        assert_eq!(
            seen,
            [AgentState::Working, AgentState::Completed],
            "the unknown value must not move the state through anything else"
        );
        let screen = visible_lines(&spawned.grid.lock().unwrap()).join("\n");
        assert!(
            !screen.contains("evi1") && !screen.contains("gpty_state"),
            "the declaration is consumed as an escape sequence, never printed: {screen:?}"
        );
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn tier3_failure_pattern_sets_failed() {
        use crate::agent_state::AgentState;
        let engine = WorkspaceEngine::new(vec![]);
        let config = TerminalConfig { id: 53 };
        let spawned = engine
            .spawn_terminal_with_grid(
                config,
                "sh",
                &[
                    "-c",
                    "echo 'test result: FAILED. 2 passed; 1 failed'; sleep 1",
                ],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("Failed to spawn terminal");
        assert_eq!(
            wait_for_state(&spawned).await,
            AgentState::Failed,
            "a Tier 3 failure pattern must set Failed"
        );
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn shell_exit_nonzero_sets_failed() {
        use crate::agent_state::AgentState;
        let engine = WorkspaceEngine::new(vec![]);
        let config = TerminalConfig { id: 54 };
        let spawned = engine
            .spawn_terminal_with_grid(config, "sh", &["-c", "exit 3"], &[], &[], 24, 80)
            .await
            .expect("Failed to spawn terminal");
        assert_eq!(
            wait_for_state(&spawned).await,
            AgentState::Failed,
            "a shell exiting non-zero must set Failed (Tier 3)"
        );
    }

    /// A terminal write error means the writer thread exited. The ingress must
    /// close with it: `send_text` answering `true` for bytes no thread will
    /// write is exactly what `inject`/`broadcast` promise callers.
    #[tokio::test]
    async fn a_terminal_write_error_closes_the_input_gate() {
        let (tx, mut rx) = tokio::sync::mpsc::channel::<StdinInput>(4);
        let (resize_tx, _resize_rx) = tokio::sync::mpsc::channel::<StdinInput>(4);
        let (capture_tx, _capture_rx) = tokio::sync::mpsc::unbounded_channel::<StdinInput>();
        let handle = PtyTerminalHandle {
            id: 7,
            stdin_tx: tx,
            resize_tx,
            capture_tx,
        };
        assert!(handle.send_text("queued before the error"));

        let mut pending = VecDeque::from([PendingWrite::Raw(b"queued before the error".to_vec())]);
        let writer_alive = flush_pending_writes(
            &mut pending,
            |_| {
                Err(std::io::Error::new(
                    std::io::ErrorKind::BrokenPipe,
                    "writer gone",
                ))
            },
            &mut rx,
            7,
        );
        assert!(!writer_alive, "a fatal write must report the writer gone");
        assert!(pending.is_empty(), "a fatal write drops the pending queue");
        assert!(
            !handle.send_text("after the writer died"),
            "input queued after the writer thread exited must be refused"
        );
        // Close drains, it does not discard: the task can still process what
        // was already queued while the read side finishes.
        assert!(matches!(rx.recv().await, Some(StdinInput::Raw(_))));
        assert!(rx.recv().await.is_none());
    }

    /// A transient backpressure answer must keep the gate open and leave the
    /// write queued for the next loop pass: only a fatal write ends the writer.
    #[tokio::test]
    async fn a_wouldblock_write_is_retried_and_keeps_the_input_gate_open() {
        let (tx, mut rx) = tokio::sync::mpsc::channel::<StdinInput>(4);
        let (resize_tx, _resize_rx) = tokio::sync::mpsc::channel::<StdinInput>(4);
        let (capture_tx, _capture_rx) = tokio::sync::mpsc::unbounded_channel::<StdinInput>();
        let handle = PtyTerminalHandle {
            id: 8,
            stdin_tx: tx,
            resize_tx,
            capture_tx,
        };
        let mut pending = VecDeque::from([PendingWrite::Raw(b"retry me".to_vec())]);
        let mut attempts = 0;
        let writer_alive = flush_pending_writes(
            &mut pending,
            |_| {
                attempts += 1;
                Err(std::io::Error::from(std::io::ErrorKind::WouldBlock))
            },
            &mut rx,
            8,
        );
        assert!(writer_alive, "WouldBlock must leave the writer alive");
        assert_eq!(attempts, 1, "one pass makes one attempt per queued write");
        assert_eq!(
            pending.len(),
            1,
            "an aborted pass leaves the write queued in order"
        );
        assert!(
            handle.send_text("next"),
            "a WouldBlock must leave the ingress open"
        );

        let writer_alive = flush_pending_writes(
            &mut pending,
            |_| {
                attempts += 1;
                Ok(())
            },
            &mut rx,
            8,
        );
        assert!(writer_alive, "a drained retry keeps the writer alive");
        assert_eq!(attempts, 2, "the next pass retries the queued write");
        assert!(pending.is_empty(), "the delivered write leaves the queue");
    }

    /// A child that never reads its stdin must not grow the process: the
    /// bounded ingress queue refuses the input that would have queued, and the
    /// handle reports it so `inject`/`broadcast` can answer the caller.
    /// `sleep` holds the PTY open without reading a byte.
    #[cfg(unix)]
    #[tokio::test]
    async fn a_child_that_stops_reading_refuses_input_instead_of_growing_the_queue() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 55 },
                "sh",
                &["-c", "stty raw -echo; echo READY; sleep 60"],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("Failed to spawn terminal");

        // A canonical-mode PTY discards the excess instead of blocking, so the
        // child has to be in raw mode before the send loop; wait for the
        // marker `stty` prints after it switches.
        let ready = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| visible_lines(&grid).join("\n").contains("READY"))
                .unwrap_or(false)
        })
        .await;
        assert!(
            ready,
            "the child must switch the PTY to raw mode before the sends"
        );

        // The burst is sent without yielding, so nothing drains the ingress
        // between calls and its fixed cap is what refuses. A yield let the
        // terminal task hand chunks to the writer thread, and a raw-mode
        // Linux master write absorbs megabytes into the tty flip buffers
        // before it blocks - measured 2026-11-21, 288 x 64 KiB accepted with
        // no write error - so a cumulative accepted count measured the
        // kernel's appetite, not the queue's growth.
        // 64 KiB per call is the inject API's own per-call cap.
        let payload = "x".repeat(64 * 1024);
        let mut accepted = 0;
        let mut refused = false;
        for _ in 0..(super::STDIN_QUEUE_CAP + 32) {
            if spawned.handle.send_text(&payload) {
                accepted += 1;
            } else {
                refused = true;
                break;
            }
        }
        assert!(
            refused,
            "a child that never reads must eventually refuse input \
             (accepted {accepted} calls)"
        );
        assert!(
            accepted <= super::STDIN_QUEUE_CAP,
            "the ingress queue must stay within its cap: accepted {accepted} \
             > {}",
            super::STDIN_QUEUE_CAP
        );
        assert!(
            accepted >= super::STDIN_QUEUE_CAP - 2,
            "the ingress must accept up to its cap (a closed channel would \
             pass vacuously): accepted {accepted}"
        );
    }

    /// A stalled stdin write must not freeze the task's select loop. While
    /// the child stops reading, pty output and child-exit polling must keep
    /// making progress: the write stays queued and is retried from the loop.
    ///
    /// The background grandchild holds the pty open after the shell exits, so
    /// only `child_poll` can observe the exit — the same shape as the ConPTY
    /// case. `stty raw` puts the pty in raw mode so the master is actually
    /// backpressured instead of discarding overflow.
    #[cfg(unix)]
    #[tokio::test]
    async fn a_stalled_stdin_write_keeps_pty_output_and_child_exit_flowing() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 56 },
                "sh",
                &[
                    "-c",
                    "stty raw -echo; echo READY; (trap '' HUP; sleep 30) & sleep 3; echo AFTER; exit 0",
                ],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("Failed to spawn terminal");

        let ready = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| grid.plain_text(200).join("\n").contains("READY"))
                .unwrap_or(false)
        })
        .await;
        assert!(ready, "the child must enter raw mode before the burst");

        // Path the terminal task into `WouldBlock` and fill both bounded
        // queues: yielding lets the task drain into the writer queue until the
        // writer thread blocks, and the next send fills the engine queue and
        // is refused only once a write is parked as pending.
        // A raw-mode Linux master absorbs a variable number of 64 KiB chunks
        // into the tty flip buffers before the writer thread blocks (measured
        // 288 on 2026-11-21; CORE-17 records that the count depends on prior
        // output), so the loop is bounded by time rather than a multiple of
        // the queue caps that could fall short of kernel absorption.
        let payload = "x".repeat(64 * 1024);
        let deadline = std::time::Instant::now() + Duration::from_secs(10);
        let mut refused = false;
        let mut sends = 0usize;
        while std::time::Instant::now() < deadline {
            sends += 1;
            if !spawned.handle.send_text(&payload) {
                refused = true;
                break;
            }
            tokio::task::yield_now().await;
        }
        assert!(
            refused,
            "a child that never reads must eventually refuse input \
             (after {sends} sends)"
        );

        let after = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| grid.plain_text(500).join("\n").contains("AFTER"))
                .unwrap_or(false)
        })
        .await;
        assert!(
            after,
            "PTY output must keep draining while a stdin write is stalled"
        );

        let ended = wait_until(Duration::from_secs(10), || spawned.task_finished()).await;
        assert!(
            ended,
            "child exit must still be detected while a stdin write is stalled"
        );
        let status = pane_status(&spawned);
        assert_eq!(status["exit_code"], serde_json::json!(0), "{status}");
    }

    /// Control commands must not wait behind a stalled PTY write. While the
    /// child stops reading, the stdin gate closes to bound queued data; a
    /// resize (and capture flush/acknowledge) still reaches the task and
    /// updates the grid instead of sitting unread in the bounded channel.
    #[cfg(unix)]
    #[tokio::test]
    async fn control_commands_are_serviced_while_a_stdin_write_is_stalled() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 57 },
                "sh",
                &["-c", "stty raw -echo; echo READY; sleep 60"],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("Failed to spawn terminal");

        let ready = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| grid.plain_text(200).join("\n").contains("READY"))
                .unwrap_or(false)
        })
        .await;
        assert!(ready, "the child must enter raw mode before the burst");

        let payload = "x".repeat(64 * 1024);
        let deadline = std::time::Instant::now() + Duration::from_secs(10);
        let mut refused = false;
        while std::time::Instant::now() < deadline {
            if !spawned.handle.send_text(&payload) {
                refused = true;
                break;
            }
            tokio::task::yield_now().await;
        }
        assert!(
            refused,
            "a child that never reads must eventually refuse input"
        );

        assert!(
            spawned.handle.resize_pty(12, 40),
            "control commands must still be accepted while stdin is stalled"
        );
        let resized = wait_until(Duration::from_secs(5), || {
            spawned
                .grid
                .lock()
                .map(|grid| grid.num_rows() == 12 && grid.num_cols() == 40)
                .unwrap_or(false)
        })
        .await;
        assert!(
            resized,
            "a control command must be serviced while a write is stalled"
        );
    }

    /// Capture flush and acknowledge are mandatory: dropping one loses the
    /// pane's replayed bytes or its trailing prompt, and GDScript has no retry
    /// path. Neither a full stdin data queue nor a full resize control queue
    /// may discard them.
    #[cfg(unix)]
    #[tokio::test]
    async fn capture_commands_are_not_dropped_when_input_and_resize_queues_are_full() {
        let engine = WorkspaceEngine::new(vec![]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 58 },
                "sh",
                &["-c", "stty -echo; echo READY; sleep 60"],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        // Disable echo first so the burst written to fill the stdin queue
        // does not land on the grid and blur the prompt assertion.
        let ready = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| visible_lines(&grid).iter().any(|line| line == "READY"))
                .unwrap_or(false)
        })
        .await;
        assert!(ready, "the child must disable echo before the burst");

        // No await inside either fill loop: the current-thread runtime cannot
        // poll the task between calls, so the queue caps are what refuse.
        let mut stdin_full = false;
        for _ in 0..(super::STDIN_QUEUE_CAP + 32) {
            if !spawned.handle.send_text("x") {
                stdin_full = true;
                break;
            }
        }
        assert!(stdin_full, "the stdin queue must fill");

        let mut resize_full = false;
        for _ in 0..(super::STDIN_QUEUE_CAP + 32) {
            if !spawned.handle.resize_pty(24, 80) {
                resize_full = true;
                break;
            }
        }
        assert!(resize_full, "the resize queue must fill");

        let now = tokio::time::Instant::now();
        let deadline = now + Duration::from_secs(60);
        spawned
            .capture
            .begin("flush_me".into(), "code_viewer".into(), deadline);
        spawned
            .capture
            .feed_output(b"flushed output\r\n".to_vec(), now);
        let flushed = spawned
            .capture
            .finalize()
            .expect("the flush capture must finalize");

        spawned
            .capture
            .begin("ack_me".into(), "code_viewer".into(), deadline);
        spawned
            .capture
            .feed_output(b"consumed by receiver\r\n$ trailing prompt".to_vec(), now);
        let acknowledged = spawned
            .capture
            .finalize()
            .expect("the acknowledge capture must finalize");

        spawned.handle.flush_capture(flushed.id);
        spawned.handle.acknowledge_capture(acknowledged.id);

        let delivered = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| {
                    let lines = visible_lines(&grid);
                    lines.iter().any(|line| line == "flushed output")
                        && lines.iter().any(|line| line == "$ trailing prompt")
                })
                .unwrap_or(false)
        })
        .await;
        assert!(
            delivered,
            "capture flush and acknowledge must survive full input and resize queues (grid: {:?})",
            spawned.grid.lock().map(|grid| visible_lines(&grid))
        );
    }

    type CaptureBufs = Arc<Mutex<HashMap<u64, Vec<Vec<u8>>>>>;
    type CaptureQueue = Arc<Mutex<Vec<CapturedOutput>>>;

    fn test_session() -> (CaptureSession, CaptureBufs, CaptureQueue) {
        let bufs: CaptureBufs = Arc::new(Mutex::new(HashMap::new()));
        let queue: CaptureQueue = Arc::new(Mutex::new(Vec::new()));
        let session = CaptureSession::new(Arc::clone(&bufs), Arc::clone(&queue));
        (session, bufs, queue)
    }

    #[test]
    fn test_take_capture_chunks_empty() {
        let (session, _, _) = test_session();
        assert!(session.take_chunks(&42).is_none());
    }

    #[test]
    fn test_take_capture_chunks_removes_entry() {
        let (session, bufs, _) = test_session();
        {
            let mut locked = bufs.lock().unwrap();
            locked.insert(7, vec![b"hello".to_vec(), b"world".to_vec()]);
            locked.insert(8, vec![b"other".to_vec()]);
        }
        assert_eq!(
            session.take_chunks(&7),
            Some(vec![b"hello".to_vec(), b"world".to_vec()]),
            "the chunks come back whole and in order"
        );
        assert!(
            bufs.lock().unwrap().get(&7).is_none(),
            "the entry is removed"
        );
        assert_eq!(
            bufs.lock().unwrap().get(&8),
            Some(&vec![b"other".to_vec()]),
            "taking one capture must not touch another"
        );
    }

    /// What the pane shows: each row as text, trailing blanks dropped, empty
    /// rows omitted. Asserting on whole lines — not on "some cell holds this
    /// letter" — is what tells "only the prompt is replayed" from "everything
    /// is".
    fn visible_lines(grid: &TermGrid) -> Vec<String> {
        grid.renderable_rows()
            .iter()
            .map(|row| {
                row.iter()
                    .map(|cell| cell.ch)
                    .collect::<String>()
                    .trim_end()
                    .to_string()
            })
            .filter(|line| !line.is_empty())
            .collect()
    }

    #[test]
    fn test_handle_command_flush_replays_to_grid() {
        let grid = Arc::new(Mutex::new(TermGrid::new(24, 80)));
        let grid_opt = Some(grid.clone());
        let (session, bufs, _) = test_session();
        {
            let mut locked = bufs.lock().unwrap();
            locked.insert(1, vec![b"hello\r\n".to_vec()]);
        }
        let input = StdinInput::FlushCapture(1);
        handle_command(&input, &grid_opt, &session);
        // After flush, chunks are consumed
        assert!(bufs.lock().unwrap().get(&1).is_none());
        // The flushed text, and only it, is on screen.
        assert_eq!(visible_lines(&grid.lock().unwrap()), ["hello"]);
    }

    /// A resize (SIGWINCH) must NOT finalize an active UntilStop capture.
    /// Regression: resize used to share the stdin channel with user input; the
    /// old code treated it as stop-on-input, which flushed the capture,
    /// replayed its bytes into the grid, and surfaced a spurious
    /// "no receiver" toast on every resize while a capture was live.
    #[cfg(unix)]
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn resize_does_not_finalize_active_capture() {
        let concept = Concept {
            name: "cat_test".into(),
            trigger_regex: Regex::new("cat").unwrap(),
            conditions: vec![],
            enabled: true,
            capture_mode: CaptureMode::UntilStop {
                stop_timeout_ms: 1000,
                stop_on_input: true,
            },
            destinations: vec![Action {
                target_label: "code_viewer".into(),
            }],
        };
        let engine = WorkspaceEngine::new(vec![concept]);
        let config = TerminalConfig { id: 77 };
        let spawned = engine
            .spawn_terminal_with_grid(config, "sh", &[], &[], &[], 24, 80)
            .await
            .expect("spawn");

        // Typed line matches the concept → capture begins (1 s timeout).
        spawned.handle.send_line("cat /dev/null");
        let capturing = wait_until(Duration::from_secs(10), || spawned.capture.is_active()).await;
        assert!(capturing, "the typed line must start a capture");

        // Resize while the capture is live must not finalize it. The settle
        // window stays far shorter than the capture's own timeout so a late
        // finalize cannot be mistaken for the resize's doing.
        assert!(
            spawned.handle.resize_pty(20, 60),
            "the resize control message must be accepted"
        );
        tokio::time::sleep(Duration::from_millis(300)).await;
        assert!(
            lock(&spawned.capture_queue).is_empty(),
            "resize must not finalize an active capture"
        );

        // The timeout still finalizes it normally.
        let finalized = wait_until(Duration::from_secs(20), || {
            !lock(&spawned.capture_queue).is_empty()
        })
        .await;
        assert!(finalized, "capture timeout should still finalize");
    }

    /// Bytes printed inside the post-SIGWINCH window are the child's repaint,
    /// not capture content. The window is stretched far past the wait budget
    /// below so the engine consuming the gated line cannot race its expiry,
    /// whatever the child-to-reader round trip costs under a loaded suite.
    #[cfg(unix)]
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn post_resize_window_is_not_buffered_into_a_capture() {
        let concept = Concept {
            name: "begin_marker".into(),
            trigger_regex: Regex::new("^BEGIN$").unwrap(),
            conditions: vec![],
            enabled: true,
            capture_mode: CaptureMode::UntilStop {
                stop_timeout_ms: 60_000,
                stop_on_input: true,
            },
            destinations: vec![Action {
                target_label: "code_viewer".into(),
            }],
        };
        let tmp = tempfile::TempDir::new().expect("temp dir");
        let during = tmp.path().join("during");
        let mut engine = WorkspaceEngine::new(vec![concept]);
        engine.post_resize_suppress = Duration::from_secs(60);
        let config = TerminalConfig { id: 80 };
        let spawned = engine
            .spawn_terminal_with_grid(
                config,
                "sh",
                &[
                    "-c",
                    &format!(
                        "stty -echo; printf 'BEGIN\\n'; \
                         while [ ! -f '{during}' ]; do sleep 0.02; done; \
                         printf 'DURING_WINDOW\\n'; sleep 10",
                        during = during.display(),
                    ),
                ],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        let capturing = wait_until(Duration::from_secs(10), || spawned.capture.is_active()).await;
        assert!(capturing, "BEGIN must start a capture");

        // The window opens when the resize is processed. The handler resizes
        // the grid and arms the deadline in the same synchronous step, before
        // it can read PTY output again, so seeing the grid resized proves the
        // next bytes read land inside the window.
        assert!(
            spawned.handle.resize_pty(20, 60),
            "the resize control message must be accepted"
        );
        let resized = wait_until(Duration::from_secs(10), || {
            let grid = lock(&spawned.grid);
            grid.num_rows() == 20 && grid.num_cols() == 60
        })
        .await;
        assert!(resized, "the resize must be applied to the grid");

        // Gate DURING_WINDOW on the resize so it cannot be printed before the
        // window opened, and wait for the engine to consume it (the output
        // timestamp updates before the suppression check).
        let before = lock(&spawned.grid).status.last_output_unix_ms.unwrap_or(0);
        // Advance past the millisecond `before` was stamped in, so the next
        // read's timestamp strictly differs without depending on the round trip
        // landing in a later millisecond.
        tokio::time::sleep(Duration::from_millis(2)).await;
        std::fs::write(&during, b"").expect("release during-window output");
        let during_read = wait_until(Duration::from_secs(10), || {
            lock(&spawned.grid)
                .status
                .last_output_unix_ms
                .is_some_and(|seen| seen > before)
        })
        .await;
        assert!(
            during_read,
            "the engine must consume the during-window output"
        );
        assert_eq!(
            lock(&spawned.capture.state).bytes,
            0,
            "output inside the post-resize window must not be buffered"
        );

        // The dropped bytes are gone for good: finalizing the capture must not
        // recover them as lines.
        spawned.handle.send_line("stop");
        let finalized = wait_until(Duration::from_secs(10), || {
            !lock(&spawned.capture_queue).is_empty()
        })
        .await;
        assert!(finalized, "the typed line must finalize the capture");
        let events: Vec<_> = lock(&spawned.capture_queue).drain(..).collect();
        assert_eq!(events.len(), 1, "the typed line must finalize the capture");
        assert!(
            events[0].lines.is_empty(),
            "repaint bytes inside the post-resize window must not reach the capture: {:?}",
            events[0].lines
        );
    }

    /// The post-SIGWINCH drop is scoped to the window: output read after it
    /// expired is captured normally. The window is set to zero, so the
    /// deadline is already past when the resize arms it - the state of any
    /// output that arrives after a real window - instead of sleeping out a
    /// wall-clock timer the suite could outrun.
    #[cfg(unix)]
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn output_after_the_post_resize_window_is_captured() {
        let concept = Concept {
            name: "begin_marker".into(),
            trigger_regex: Regex::new("^BEGIN$").unwrap(),
            conditions: vec![],
            enabled: true,
            capture_mode: CaptureMode::UntilStop {
                stop_timeout_ms: 60_000,
                stop_on_input: true,
            },
            destinations: vec![Action {
                target_label: "code_viewer".into(),
            }],
        };
        let tmp = tempfile::TempDir::new().expect("temp dir");
        let after = tmp.path().join("after");
        let mut engine = WorkspaceEngine::new(vec![concept]);
        engine.post_resize_suppress = Duration::ZERO;
        let config = TerminalConfig { id: 84 };
        let spawned = engine
            .spawn_terminal_with_grid(
                config,
                "sh",
                &[
                    "-c",
                    &format!(
                        "stty -echo; printf 'BEGIN\\n'; \
                         while [ ! -f '{after}' ]; do sleep 0.02; done; \
                         printf 'AFTER_WINDOW\\n'; sleep 10",
                        after = after.display(),
                    ),
                ],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        let capturing = wait_until(Duration::from_secs(10), || spawned.capture.is_active()).await;
        assert!(capturing, "BEGIN must start a capture");

        assert!(
            spawned.handle.resize_pty(20, 60),
            "the resize control message must be accepted"
        );
        let resized = wait_until(Duration::from_secs(10), || {
            let grid = lock(&spawned.grid);
            grid.num_rows() == 20 && grid.num_cols() == 60
        })
        .await;
        assert!(resized, "the resize must be applied to the grid");

        std::fs::write(&after, b"").expect("release after-window output");
        let after_buffered = wait_until(Duration::from_secs(10), || {
            lock(&spawned.capture.state).bytes >= "AFTER_WINDOW\n".len()
        })
        .await;
        assert!(
            after_buffered,
            "output after the post-resize window must be buffered by the active capture"
        );

        spawned.handle.send_line("stop");
        let finalized = wait_until(Duration::from_secs(10), || {
            !lock(&spawned.capture_queue).is_empty()
        })
        .await;
        assert!(finalized, "the typed line must finalize the capture");
        let events: Vec<_> = lock(&spawned.capture_queue).drain(..).collect();
        assert_eq!(events.len(), 1, "the typed line must finalize the capture");
        assert_eq!(
            events[0].lines,
            vec!["AFTER_WINDOW".to_string()],
            "only output read after the post-resize window is capture content"
        );
    }

    /// Bytes held by an active capture must not stay in the live line parser
    /// and merge with the first line completed after the capture ends. The
    /// parser keeps `current_line`/`cr_stash` across feeds, so feeding it
    /// during capture left a partial withheld line to contaminate
    /// `store_line` history (and concept matching) once output resumed.
    #[cfg(unix)]
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn capture_withheld_bytes_do_not_merge_into_history_after_capture_ends() {
        let concept = Concept {
            name: "begin_marker".into(),
            trigger_regex: Regex::new("^BEGIN$").unwrap(),
            conditions: vec![],
            enabled: true,
            capture_mode: CaptureMode::UntilStop {
                stop_timeout_ms: 60_000,
                stop_on_input: true,
            },
            destinations: vec![Action {
                target_label: "code_viewer".into(),
            }],
        };
        let tmp = tempfile::TempDir::new().expect("temp dir");
        let sent = tmp.path().join("sent");
        let go = tmp.path().join("go");
        let script = format!(
            "stty -echo; printf 'BEGIN\\n'; \
             while [ ! -f '{sent}' ]; do sleep 0.02; done; \
             printf 'WITHHELD_PART'; \
             while [ ! -f '{go}' ]; do sleep 0.02; done; \
             printf '_TAIL\\n'; sleep 5",
            sent = sent.display(),
            go = go.display(),
        );
        let engine = WorkspaceEngine::new(vec![concept]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 81 },
                "sh",
                &["-c", &script],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        let capturing = wait_until(Duration::from_secs(10), || spawned.capture.is_active()).await;
        assert!(capturing, "BEGIN must start a capture");
        // Gate the second printf on the capture already being active so the
        // two outputs cannot coalesce into one PTY read under reader lag:
        // the trailing partial of a chunk that starts the capture is dropped.
        std::fs::write(&sent, b"").expect("release the withheld bytes");
        // Wait until the engine has *consumed* the withheld bytes into the
        // active capture, not merely until the shell wrote them to the PTY:
        // a file the shell touches only proves the write, and the reader
        // thread can lag far behind it under a loaded suite. Stopping the
        // capture before the bytes were buffered would route them through
        // the normal branch and merge them with the tail regardless of the
        // parser-withholding fix.
        let partial_buffered = wait_until(Duration::from_secs(10), || {
            lock(&spawned.capture.state).bytes >= "WITHHELD_PART".len()
        })
        .await;
        assert!(
            partial_buffered,
            "the withheld bytes must be buffered by the active capture"
        );

        // End the capture before the shell completes the line: typing stops an
        // UntilStop capture (`stop_on_input`), and echo is off so the keystroke
        // itself produces no output.
        spawned.handle.send_line("stop");
        let finalized = wait_until(Duration::from_secs(10), || {
            !lock(&spawned.capture_queue).is_empty()
        })
        .await;
        assert!(finalized, "the typed line must finalize the capture");

        std::fs::write(&go, b"").expect("release the tail");
        let tail_stored = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| grid.recent_lines.iter().any(|line| line.contains("_TAIL")))
                .unwrap_or(false)
        })
        .await;
        assert!(tail_stored, "the post-capture tail must reach history");

        let lines: Vec<String> = spawned
            .grid
            .lock()
            .expect("grid")
            .recent_lines
            .iter()
            .cloned()
            .collect();
        assert!(
            lines.iter().any(|line| line == "_TAIL"),
            "the tail must stand alone after the capture, not carry withheld \
             bytes: {lines:?}"
        );
        assert!(
            !lines.iter().any(|line| line.contains("WITHHELD_PART")),
            "history must not contain withheld capture bytes: {lines:?}"
        );
    }

    /// When the trigger line and a trailing partial line arrive in the same
    /// PTY chunk, the trailing raw bytes are capture content and the parser's
    /// pending state (here ending mid-CSI) must be discarded so the partial
    /// cannot complete with, or swallow, the first line printed after the
    /// capture ends.
    #[cfg(unix)]
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn capture_trigger_chunk_discards_trailing_partial_line() {
        let concept = Concept {
            name: "begin_marker".into(),
            trigger_regex: Regex::new("^BEGIN$").unwrap(),
            conditions: vec![],
            enabled: true,
            capture_mode: CaptureMode::UntilStop {
                stop_timeout_ms: 60_000,
                stop_on_input: true,
            },
            destinations: vec![Action {
                target_label: "code_viewer".into(),
            }],
        };
        let tmp = tempfile::TempDir::new().expect("temp dir");
        let go = tmp.path().join("go");
        let script = format!(
            "stty -echo; printf 'BEGIN\\nWITHHELD_PART\\033[3'; \
             while [ ! -f '{go}' ]; do sleep 0.02; done; \
             printf '_TAIL\\n'; sleep 5",
            go = go.display(),
        );
        let engine = WorkspaceEngine::new(vec![concept]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 82 },
                "sh",
                &["-c", &script],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        let capturing = wait_until(Duration::from_secs(10), || spawned.capture.is_active()).await;
        assert!(capturing, "BEGIN must start a capture");

        // Gate the stop on the trailing bytes having been consumed into the
        // capture: the trigger chunk can arrive split across reads under
        // reader lag, and stopping before they are buffered sends them down
        // the normal branch where they merge with `_TAIL` regardless of the
        // parser reset.
        let withheld = b"WITHHELD_PART\x1b[3";
        let buffered = wait_until(Duration::from_secs(10), || {
            lock(&spawned.capture.state).bytes >= withheld.len()
        })
        .await;
        assert!(
            buffered,
            "the same-chunk trailing partial must be buffered by the active capture"
        );

        spawned.handle.send_line("stop");
        let finalized = wait_until(Duration::from_secs(10), || {
            !lock(&spawned.capture_queue).is_empty()
        })
        .await;
        assert!(finalized, "the typed line must finalize the capture");

        std::fs::write(&go, b"").expect("release the tail");
        let tail_stored = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| grid.recent_lines.iter().any(|line| line.contains("_TAIL")))
                .unwrap_or(false)
        })
        .await;
        assert!(tail_stored, "the post-capture tail must reach history");

        let lines: Vec<String> = spawned
            .grid
            .lock()
            .expect("grid")
            .recent_lines
            .iter()
            .cloned()
            .collect();
        assert!(
            lines.iter().any(|line| line == "_TAIL"),
            "the tail must stand alone after the capture, not carry the \
             same-chunk partial: {lines:?}"
        );
        assert!(
            !lines.iter().any(|line| line.contains("WITHHELD_PART")),
            "history must not contain the withheld same-chunk partial: {lines:?}"
        );
    }

    /// Lines printed after the trigger line in the same PTY read are capture
    /// content, not history and not only grid paint: the trigger line still
    /// reaches history while the trailing complete line is buffered for the
    /// capture and withheld from the grid/history.
    #[cfg(unix)]
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn capture_trigger_chunk_buffers_trailing_complete_lines() {
        let concept = Concept {
            name: "begin_marker".into(),
            trigger_regex: Regex::new("^BEGIN$").unwrap(),
            conditions: vec![],
            enabled: true,
            capture_mode: CaptureMode::UntilStop {
                stop_timeout_ms: 60_000,
                stop_on_input: true,
            },
            destinations: vec![Action {
                target_label: "code_viewer".into(),
            }],
        };
        let engine = WorkspaceEngine::new(vec![concept]);
        let spawned = engine
            .spawn_terminal_with_grid(
                TerminalConfig { id: 83 },
                "sh",
                &["-c", "stty -echo; printf 'BEGIN\\nDATA\\n'; sleep 5"],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        let buffered = wait_until(Duration::from_secs(10), || {
            lock(&spawned.capture.state).bytes >= "DATA\n".len()
        })
        .await;
        assert!(
            buffered,
            "the trailing complete line must be buffered by the active capture"
        );

        spawned.handle.send_line("stop");
        let finalized = wait_until(Duration::from_secs(10), || {
            !lock(&spawned.capture_queue).is_empty()
        })
        .await;
        assert!(finalized, "the typed line must finalize the capture");
        let events: Vec<_> = lock(&spawned.capture_queue).drain(..).collect();
        assert_eq!(events.len(), 1, "the typed line must finalize the capture");
        assert_eq!(
            events[0].lines,
            vec!["DATA".to_string()],
            "the trailing same-chunk line must be capture content"
        );

        let lines: Vec<String> = spawned
            .grid
            .lock()
            .expect("grid")
            .recent_lines
            .iter()
            .cloned()
            .collect();
        assert!(
            lines.iter().any(|line| line == "BEGIN"),
            "the trigger line must still reach history: {lines:?}"
        );
        assert!(
            !lines.iter().any(|line| line == "DATA"),
            "the trailing capture line must not be stored as history: {lines:?}"
        );
    }

    /// A `SingleLine` concept publishes the match and captures nothing: no
    /// capture event, no grid suppression, no pane involvement.
    #[cfg(unix)]
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn single_line_concept_notifies_without_capturing() {
        let concept = Concept {
            name: "notify_me".into(),
            trigger_regex: Regex::new("^notify me").unwrap(),
            conditions: vec![],
            enabled: true,
            capture_mode: CaptureMode::SingleLine,
            destinations: vec![],
        };
        let engine = WorkspaceEngine::new(vec![concept]);
        let config = TerminalConfig { id: 78 };
        let spawned = engine
            .spawn_terminal_with_grid(
                config,
                "sh",
                &["-c", "echo 'notify me now'; sleep 1"],
                &[],
                &[],
                24,
                80,
            )
            .await
            .expect("spawn");

        let notified = wait_until(Duration::from_secs(10), || {
            !spawned
                .notice_queue
                .lock()
                .map(|q| q.is_empty())
                .unwrap_or(true)
        })
        .await;
        assert!(notified, "the match must be published");
        {
            let notices = spawned.notice_queue.lock().unwrap();
            assert_eq!(notices.len(), 1, "the match must be published once");
            assert_eq!(notices[0].concept_name, "notify_me");
        }

        // Nothing was captured, and the matched line still reached the grid —
        // a notify-only match must not take the pane's output away. The notice
        // is queued and the grid is fed in the same task iteration but not
        // atomically, so this side has to wait for the grid rather than read
        // it the instant the notice shows up.
        assert_eq!(
            lock(&spawned.capture_queue).len(),
            0,
            "a notify-only concept must not start a capture"
        );
        let rendered = wait_until(Duration::from_secs(10), || {
            spawned
                .grid
                .lock()
                .map(|grid| {
                    grid.renderable_rows()
                        .iter()
                        .any(|r| r.iter().any(|c| c.ch == 'n'))
                })
                .unwrap_or(false)
        })
        .await;
        assert!(rendered, "the matched line must still land in the grid");
    }

    #[test]
    fn test_handle_command_acknowledge_restores_prompt() {
        let grid = Arc::new(Mutex::new(TermGrid::new(24, 80)));
        let grid_opt = Some(grid.clone());
        let (session, bufs, _) = test_session();
        {
            let mut locked = bufs.lock().unwrap();
            // Simulate buffered output with a trailing prompt line (no \n)
            locked.insert(2, vec![b"some output\nmore output\n$ prompt here".to_vec()]);
        }
        let input = StdinInput::AcknowledgeCapture(2);
        handle_command(&input, &grid_opt, &session);
        assert!(bufs.lock().unwrap().get(&2).is_none());
        // Acknowledged output was consumed by its receiver, so the pane gets
        // back the prompt line and nothing before it.
        assert_eq!(
            visible_lines(&grid.lock().unwrap()),
            ["$ prompt here"],
            "only the trailing prompt is replayed, on a fresh line"
        );
    }

    #[test]
    fn test_handle_command_acknowledge_no_newline() {
        let grid = Arc::new(Mutex::new(TermGrid::new(24, 80)));
        let grid_opt = Some(grid.clone());
        let (session, bufs, _) = test_session();
        {
            let mut locked = bufs.lock().unwrap();
            // Entire buffer has no newline -- prompt only
            locked.insert(3, vec![b"$ ".to_vec()]);
        }
        let input = StdinInput::AcknowledgeCapture(3);
        handle_command(&input, &grid_opt, &session);
        assert!(bufs.lock().unwrap().get(&3).is_none());
        assert_eq!(
            visible_lines(&grid.lock().unwrap()),
            ["$"],
            "a buffer that is all prompt is replayed whole"
        );
    }

    #[test]
    fn test_handle_command_acknowledge_with_no_prompt_replays_nothing() {
        let grid = Arc::new(Mutex::new(TermGrid::new(24, 80)));
        let grid_opt = Some(grid.clone());
        let (session, bufs, _) = test_session();
        {
            // Ends on a newline: there is no prompt after the last line, so
            // there is nothing to restore — and no stray blank line either.
            let mut locked = bufs.lock().unwrap();
            locked.insert(4, vec![b"captured\nlines\n".to_vec()]);
        }
        handle_command(&StdinInput::AcknowledgeCapture(4), &grid_opt, &session);
        assert!(bufs.lock().unwrap().get(&4).is_none());
        let locked = grid.lock().unwrap();
        assert_eq!(visible_lines(&locked), Vec::<String>::new());
        assert_eq!(
            locked.cursor_position(),
            Some((0, 0)),
            "nothing was fed, so the cursor did not move"
        );
    }

    #[test]
    fn test_handle_command_acknowledge_empty_capture_leaves_grid_untouched() {
        let grid = Arc::new(Mutex::new(TermGrid::new(24, 80)));
        let grid_opt = Some(grid.clone());
        let (session, _, _) = test_session();
        let now = tokio::time::Instant::now();
        session.begin(
            "empty_capture".into(),
            "code_viewer".into(),
            now + Duration::from_secs(60),
        );
        let event = session
            .finalize()
            .expect("finalize emits the capture event");
        handle_command(
            &StdinInput::AcknowledgeCapture(event.id),
            &grid_opt,
            &session,
        );
        let locked = grid.lock().unwrap();
        assert_eq!(
            visible_lines(&locked),
            Vec::<String>::new(),
            "an empty capture has nothing to restore"
        );
        assert_eq!(
            locked.cursor_position(),
            Some((0, 0)),
            "an empty capture must not insert a blank line or move the cursor"
        );
    }

    #[test]
    fn test_handle_command_unknown_variant_preserves_state() {
        let grid = Arc::new(Mutex::new(TermGrid::new(24, 80)));
        let grid_opt = Some(grid.clone());
        let (session, bufs, _) = test_session();
        // Pre-populate capture buffers with known data
        {
            let mut locked = bufs.lock().unwrap();
            locked.insert(1, vec![b"captured data".to_vec()]);
        }
        // Feed content into the grid so we can verify it's untouched
        feed_grid(&grid_opt, b"original content\r\n");
        let before = visible_lines(&grid.lock().unwrap());
        assert_eq!(before, ["original content"]);
        // Line variant is not FlushCapture or AcknowledgeCapture
        let input = StdinInput::Line("some command".into());
        handle_command(&input, &grid_opt, &session);
        // Buffers must be unchanged (unknown variant doesn't consume)
        assert_eq!(
            bufs.lock().unwrap().get(&1),
            Some(&vec![b"captured data".to_vec()]),
            "Unknown variant must not touch capture buffers"
        );
        // Grid content must be unchanged
        assert_eq!(
            visible_lines(&grid.lock().unwrap()),
            before,
            "Unknown variant must not alter the grid"
        );
    }

    // ── CaptureSession lifecycle ─────────────────────────────────

    #[test]
    fn session_begin_feed_finalize_queues_event() {
        let (session, bufs, queue) = test_session();
        let now = tokio::time::Instant::now();
        session.begin(
            "cat_cmd".into(),
            "code_viewer".into(),
            now + Duration::from_millis(300),
        );
        assert!(session.is_active());
        assert!(!session.feed_output(b"hi\n".to_vec(), now));
        let event = session.finalize().expect("finalize should emit event");
        assert_eq!(event.id, 0);
        assert_eq!(event.concept_name, "cat_cmd");
        assert_eq!(event.target_pane_type, "code_viewer");
        assert_eq!(event.lines, vec!["hi".to_string()]);
        assert!(!session.is_active());
        assert_eq!(queue.lock().unwrap().len(), 1);
        assert!(bufs.lock().unwrap().contains_key(&0));
    }

    #[test]
    fn session_feed_output_finalizes_on_deadline() {
        let (session, bufs, queue) = test_session();
        let now = tokio::time::Instant::now();
        session.begin("c".into(), "t".into(), now); // deadline == now
        assert!(session.feed_output(b"x".to_vec(), now));
        assert!(!session.is_active());
        assert_eq!(queue.lock().unwrap().len(), 1);
        assert!(bufs.lock().unwrap().contains_key(&0));
    }

    /// Lock one of the shared test queues. Recovers from poisoning so an
    /// assertion failure in an earlier test cannot cascade into later ones
    /// as a `PoisonError` instead of the failure being reported.
    fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
        mutex
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    #[test]
    fn session_finalize_to_publishes_into_the_orphan_sink() {
        let (session, bufs, queue) = test_session();
        let orphan: Arc<Mutex<Vec<CapturedOutput>>> = Arc::new(Mutex::new(Vec::new()));
        let now = tokio::time::Instant::now();
        session.begin(
            "cat_cmd".into(),
            "code_viewer".into(),
            now + Duration::from_secs(60),
        );
        assert!(!session.feed_output(b"orphaned output\n".to_vec(), now));

        let event = session
            .finalize_to(Arc::clone(&orphan))
            .expect("finalize should emit the in-flight capture");
        assert_eq!(event.concept_name, "cat_cmd");
        assert_eq!(event.lines, vec!["orphaned output".to_string()]);

        let orphaned = lock(&orphan);
        assert_eq!(
            orphaned.len(),
            1,
            "the orphan sink must receive the capture"
        );
        assert!(lock(&queue).is_empty(), "the pane queue must stay empty");
        assert!(lock(&bufs).contains_key(&0));
        assert!(!session.is_active());
    }

    /// Closing a pane mid-capture must not lose the capture: `SpawnedTerminal`
    /// aborts its task before the finalize-on-exit path can run, so `Drop`
    /// hands what the task had buffered to the engine's orphan queue, which
    /// the workspace keeps draining.
    #[cfg(unix)]
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn dropping_a_pane_finalizes_an_in_flight_capture() {
        let concept = Concept {
            name: "cat_test".into(),
            trigger_regex: Regex::new("cat").unwrap(),
            conditions: vec![],
            enabled: true,
            capture_mode: CaptureMode::UntilStop {
                stop_timeout_ms: 60_000,
                stop_on_input: true,
            },
            destinations: vec![Action {
                target_label: "code_viewer".into(),
            }],
        };
        let engine = WorkspaceEngine::new(vec![concept]);
        let config = TerminalConfig { id: 79 };
        let spawned = engine
            .spawn_terminal_with_grid(config, "sh", &[], &[], &[], 24, 80)
            .await
            .expect("spawn");

        // Typed line matches the concept → capture begins and stays live.
        spawned.handle.send_line("cat /dev/null");
        let capturing = wait_until(Duration::from_secs(10), || spawned.capture.is_active()).await;
        assert!(capturing, "the typed line must start a capture");

        drop(spawned);

        let orphaned = engine.drain_orphaned_captures();
        assert_eq!(
            orphaned.len(),
            1,
            "a capture in flight when the pane is dropped must survive it"
        );
        assert_eq!(orphaned[0].concept_name, "cat_test");
        assert_eq!(orphaned[0].target_pane_type, "code_viewer");
        assert!(
            engine.drain_orphaned_captures().is_empty(),
            "draining must consume the orphaned capture"
        );
    }

    #[test]
    fn session_feed_output_finalizes_on_cap() {
        let (session, _, queue) = test_session();
        let now = tokio::time::Instant::now();
        session.begin("c".into(), "t".into(), now + Duration::from_secs(60));
        let flood = vec![b'x'; MAX_CAPTURE_BYTES + 1];
        assert!(session.feed_output(flood, now));
        assert_eq!(queue.lock().unwrap().len(), 1);
    }

    #[test]
    fn session_feed_output_ignores_when_inactive() {
        let (session, bufs, queue) = test_session();
        let now = tokio::time::Instant::now();
        assert!(!session.feed_output(b"x".to_vec(), now));
        assert!(queue.lock().unwrap().is_empty());
        assert!(bufs.lock().unwrap().is_empty());
    }

    #[test]
    fn session_stops_on_input_matches_flag() {
        let mut c = Concept::new("cat", Regex::new("cat").unwrap(), vec![]);
        c.capture_mode = CaptureMode::UntilStop {
            stop_timeout_ms: 300,
            stop_on_input: true,
        };
        let mut c2 = Concept::new("other", Regex::new("other").unwrap(), vec![]);
        c2.capture_mode = CaptureMode::UntilStop {
            stop_timeout_ms: 300,
            stop_on_input: false,
        };
        let (session, _, _) = test_session();
        let deadline = tokio::time::Instant::now() + Duration::from_secs(1);
        session.begin("cat".into(), "t".into(), deadline);
        assert!(session.stops_on_input(&ConceptMatcher::new(vec![c])));
        assert!(!session.stops_on_input(&ConceptMatcher::new(vec![c2])));
    }

    #[test]
    fn concept_match_suppressed_honors_post_resize_deadline() {
        let now = tokio::time::Instant::now();
        assert!(!concept_match_suppressed(None, now));
        assert!(concept_match_suppressed(
            Some(now + Duration::from_millis(100)),
            now,
        ));
        assert!(!concept_match_suppressed(
            Some(now - Duration::from_millis(1)),
            now,
        ));
    }
}
