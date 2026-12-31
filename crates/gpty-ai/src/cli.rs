//! Generic CLI session backend — a subprocess NDJSON bridge.
//!
//! Runs a user-configured command (argv, never shell-evaluated) and speaks
//! a minimal line-delimited JSON contract with it:
//!
//! **Request** — one JSON line per prompt on the child's stdin:
//! ```json
//! {"capture":"...","concept_name":"...","source_pane":"...",
//!  "system_prompt":"...","model":"..."}
//! ```
//!
//! **Response** — one JSON line per event on the child's stdout:
//! ```json
//! {"type":"thinking","text":"..."}
//! {"type":"delta","text":"..."}
//! {"type":"done","text":"..."}
//! {"type":"error","message":"..."}
//! {"type":"status","message":"..."}
//! ```
//! `done` and `error` are terminal: the bridge stops reading, closes the
//! child's stdin, and does not add an exit-status error (or a `Cancelled`
//! event) of its own after a terminal frame was relayed. A child that exits
//! without relaying a terminal frame ends the turn with a synthesized error
//! (or `Cancelled` when the turn was cancelled), so the session is never
//! left with an active run.
//!
//! Adapters (ecosystem) translate a CLI's documented hooks into this
//! contract — never tokens, never TUI scraping. One child process serves
//! one prompt; cancelling interrupts a blocked frame read or exit wait,
//! kills the child promptly and reports `Cancelled` unless a terminal frame
//! was already relayed (`kill_on_drop` guarantees no orphans when the
//! session closes), and the next prompt spawns a fresh child.

use std::process::Stdio;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use serde_json::Value;
use tokio::io::{AsyncWriteExt, BufReader};
use tokio::process::{Child, ChildStdin, ChildStdout, Command};
use tokio::sync::mpsc;
use tokio::time::timeout;

use crate::logtext::{StderrTail, spawn_drain};
use crate::prompt::truncate_utf8;
use crate::registry::{CancelSignal, EventSink, SessionCommand};
use crate::types::{AiEvent, BackendKind, SessionOpenRequest};

const PROMPT_TIMEOUT: Duration = Duration::from_secs(120);
/// Read timeout for a single frame line from the child.
const FRAME_TIMEOUT: Duration = Duration::from_secs(10);
/// How long to wait for a child to exit before killing it. Bounds the
/// post-terminal/EOF wait so a lingering adapter cannot hold the worker loop
/// or turn a delivered turn into a `PROMPT_TIMEOUT` Error.
const EXIT_WAIT: Duration = Duration::from_secs(2);
const MAX_FRAME_BYTES: usize = 64 * 1024;

pub struct CliBackend {
    pub timeout: Duration,
}

impl Default for CliBackend {
    fn default() -> Self {
        Self {
            timeout: PROMPT_TIMEOUT,
        }
    }
}

/// Split a saved command string into argv on whitespace. Never goes
/// through a shell — quoted arguments are not supported in v1.
pub fn argv_from_string(command: &str) -> Vec<String> {
    command.split_whitespace().map(str::to_string).collect()
}

pub(crate) async fn run_cli_session(
    mut commands: mpsc::UnboundedReceiver<SessionCommand>,
    sink: EventSink,
    config: SessionOpenRequest,
) {
    while let Some(command) = commands.recv().await {
        let SessionCommand::Prompt {
            turn_id,
            run_id,
            request,
            cancel,
        } = command
        else {
            break;
        };
        sink.emit(
            turn_id,
            &run_id,
            AiEvent::Started {
                backend: BackendKind::Cli.as_str().into(),
            },
        );
        sink.emit(
            turn_id,
            &run_id,
            AiEvent::Prompt {
                text: truncate_utf8(&request.capture, 400),
            },
        );
        let result = run_one_prompt(&config, &request, &cancel, turn_id, &run_id, &sink).await;
        if let Err(message) = result {
            sink.emit(
                turn_id,
                &run_id,
                AiEvent::Error {
                    message: message.to_string(),
                },
            );
        }
    }
}

/// One prompt = one child process run (spawn → request line → frames →
/// exit). Cancelling kills the child and reports Cancelled.
async fn run_one_prompt(
    config: &SessionOpenRequest,
    request: &crate::types::SessionPromptRequest,
    cancel: &CancelSignal,
    turn_id: u64,
    run_id: &str,
    sink: &EventSink,
) -> Result<(), String> {
    if config.command.is_empty() {
        return Err(
            "cli backend has no command configured (set it in Inspector pane settings)".into(),
        );
    }
    let child = spawn_child(config)?;
    let relayed_terminal = Arc::new(AtomicBool::new(false));
    let result = timeout(
        PROMPT_TIMEOUT,
        drive_child(
            child,
            config,
            request,
            cancel,
            turn_id,
            run_id,
            sink,
            &relayed_terminal,
        ),
    )
    .await;
    match result {
        Err(_) => {
            if relayed_terminal.load(Ordering::Relaxed) {
                Ok(())
            } else {
                Err(format!(
                    "cli backend timed out after {}s",
                    PROMPT_TIMEOUT.as_secs()
                ))
            }
        }
        Ok(Err(message)) => Err(message),
        Ok(Ok(relayed)) => {
            if !relayed {
                if cancel.is_cancelled() {
                    sink.emit(turn_id, run_id, AiEvent::Cancelled);
                } else {
                    // A clean exit with no terminal frame would leave the
                    // run active forever (every later prompt rejected).
                    sink.emit(
                        turn_id,
                        run_id,
                        AiEvent::Error {
                            message: "cli backend exited without a terminal frame".into(),
                        },
                    );
                }
            }
            Ok(())
        }
    }
}

fn spawn_child(config: &SessionOpenRequest) -> Result<Child, String> {
    let mut command = Command::new(&config.command[0]);
    command
        .args(&config.command[1..])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);
    // An adapter is a third-party CLI: never hand it workspace-control
    // credentials the GUI itself inherited (see `SessionOpenRequest::strip_env`).
    crate::types::strip_child_env(&mut command, &config.strip_env);
    if !config.cwd.is_empty() {
        command.current_dir(&config.cwd);
    }
    command
        .spawn()
        .map_err(|e| format!("failed to spawn {}: {e}", config.command[0]))
}

struct CliChild {
    child: Child,
    /// Closed (dropped) when a terminal frame ends the exchange.
    stdin: Option<ChildStdin>,
    stdout: BufReader<ChildStdout>,
    /// Keeps the adapter's stderr pipe drained for the child's whole life.
    stderr_task: tokio::task::JoinHandle<()>,
    /// Bounded, sanitized tail of that stderr, surfaced when the adapter exits
    /// non-zero (`crate::logtext::StderrTail`).
    stderr_tail: Arc<StderrTail>,
}

impl CliChild {
    /// The adapter's own account of a failure, for the exit-status error.
    fn stderr_summary(&self) -> String {
        self.stderr_tail.summary()
    }

    /// Kill the child and stop draining its stderr. `Child::kill` already
    /// awaits the reaped exit status, so no second `wait()` is needed.
    async fn stop(&mut self) {
        self.child.kill().await.ok();
        self.stderr_task.abort();
    }
}

/// Returns whether a terminal frame was relayed: a cancel that lands while
/// the worker is blocked reading interrupts the read and reports `Cancelled`,
/// while a cancel during the post-frame exit wait must not become a second
/// terminal `Cancelled` over the relayed frame.
#[allow(clippy::too_many_arguments)]
async fn drive_child(
    mut child: Child,
    config: &SessionOpenRequest,
    request: &crate::types::SessionPromptRequest,
    cancel: &CancelSignal,
    turn_id: u64,
    run_id: &str,
    sink: &EventSink,
    relayed_shared: &AtomicBool,
) -> Result<bool, String> {
    let mut stdin = child
        .stdin
        .take()
        .ok_or_else(|| "cli backend: no stdin".to_string())?;
    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| "cli backend: no stdout".to_string())?;
    let stderr = child
        .stderr
        .take()
        .ok_or_else(|| "cli backend: no stderr".to_string())?;
    let stderr_tail = Arc::new(StderrTail::new());
    let stderr_task = spawn_drain(stderr, "cli backend", Arc::clone(&stderr_tail));

    let request_line = serde_json::json!({
        "capture": request.capture,
        "concept_name": request.concept_name,
        "source_pane": request.source_pane,
        "system_prompt": config.system_prompt,
        "model": config.model,
    })
    .to_string();
    // An adapter that stops draining stdin fills the pipe buffer and a plain
    // write_all blocks: bound the request write by the cancel signal too, and
    // kill the child when it fires (a fresh child serves the next prompt).
    let written = {
        let write = async {
            stdin
                .write_all(request_line.as_bytes())
                .await
                .map_err(|e| format!("cli backend write: {e}"))?;
            stdin
                .write_all(b"\n")
                .await
                .map_err(|e| format!("cli backend write: {e}"))?;
            Ok::<(), String>(())
        };
        tokio::pin!(write);
        tokio::select! {
            biased;
            _ = cancel.notified() => None,
            result = &mut write => Some(result),
        }
    };
    let Some(written) = written else {
        let _ = child.kill().await;
        stderr_task.abort();
        return Ok(false);
    };
    written?;
    let mut bridge = CliChild {
        child,
        stdin: Some(stdin),
        stdout: BufReader::new(stdout),
        stderr_task,
        stderr_tail,
    };

    let mut relayed_terminal = false;
    loop {
        // Cancellation interrupts a blocked frame read; without this the
        // cancel stayed invisible until FRAME_TIMEOUT.
        let frame = tokio::select! {
            biased;
            _ = cancel.notified() => None,
            frame = timeout(
                FRAME_TIMEOUT,
                crate::frame::read_frame(&mut bridge.stdout, MAX_FRAME_BYTES, "cli"),
            ) => Some(frame),
        };
        let line = match frame {
            None => {
                bridge.stop().await;
                return Ok(false);
            }
            Some(Err(_)) => {
                bridge.stop().await;
                return Err("cli backend stopped emitting frames".into());
            }
            Some(Ok(Err(e))) => return Err(e),
            Some(Ok(Ok(None))) => break,
            Some(Ok(Ok(Some(line)))) => line,
        };
        if relay_frame(&line, turn_id, run_id, sink)? {
            // The adapter has delivered its final answer. Drop stdin so one
            // waiting for another request sees EOF and can exit, and stop
            // reading: its child's lingering stdout is not a missing frame.
            // (tokio's ChildStdin::shutdown is a no-op; dropping closes it.)
            relayed_terminal = true;
            relayed_shared.store(true, Ordering::Relaxed);
            drop(bridge.stdin.take());
            break;
        }
    }
    // Child exited (EOF). Surface a non-zero exit as an error, unless the
    // adapter already ended the turn with a terminal frame (an error frame
    // is commonly followed by a non-zero exit and must not produce a second
    // terminal event). Bound the wait: a child that lingers after a terminal
    // frame or after closing stdout must not hold the worker loop (and a
    // terminal frame must never become a second terminal Error via
    // PROMPT_TIMEOUT).
    // A cancel during this wait interrupts it and kills the child instead of
    // waiting out EXIT_WAIT; a terminal frame already relayed stays the turn's
    // only terminal event.
    let status = match tokio::select! {
        biased;
        _ = cancel.notified() => None,
        status = timeout(EXIT_WAIT, bridge.child.wait()) => Some(status),
    } {
        None => {
            bridge.stop().await;
            return Ok(relayed_terminal);
        }
        Some(Ok(Ok(status))) => status,
        Some(Ok(Err(e))) => {
            bridge.stderr_task.abort();
            if relayed_terminal {
                return Ok(true);
            }
            return Err(format!("cli backend wait: {e}"));
        }
        Some(Err(_)) => {
            bridge.stop().await;
            if relayed_terminal {
                return Ok(true);
            }
            return Err(format!(
                "cli backend did not exit within {}s after closing stdout",
                EXIT_WAIT.as_secs()
            ));
        }
    };
    if !relayed_terminal && !status.success() {
        let code = status
            .code()
            .map(|c| c.to_string())
            .unwrap_or_else(|| "signal".into());
        // The adapter's stderr is drained by its own task, and the child
        // exiting does not mean that task has read it yet: a summary taken
        // here could drop precisely the line that explains the failure. Give
        // the drain a bounded moment to reach EOF (the pipe closes with the
        // child, so it ends immediately) before summarizing.
        let _ = tokio::time::timeout(
            std::time::Duration::from_millis(500),
            &mut bridge.stderr_task,
        )
        .await;
        let detail = bridge.stderr_summary();
        return Err(if detail.is_empty() {
            format!("cli backend exited with {code}")
        } else {
            format!("cli backend exited with {code}: {detail}")
        });
    }
    Ok(relayed_terminal)
}

/// Validate one NDJSON frame line and relay it as an AiEvent, answering
/// whether the frame ended the turn. Unknown frame types are ignored
/// (forward-compatible); malformed lines error.
fn relay_frame(line: &str, turn_id: u64, run_id: &str, sink: &EventSink) -> Result<bool, String> {
    // Size is capped while reading (see read_frame); this only validates.
    let frame: Value =
        serde_json::from_str(line).map_err(|e| format!("cli backend frame not JSON: {e}"))?;
    let event = match frame.get("type").and_then(Value::as_str) {
        Some("thinking") => AiEvent::Thinking {
            text: frame
                .get("text")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
        },
        Some("delta") => AiEvent::Delta {
            text: frame
                .get("text")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
        },
        Some("done") => AiEvent::Done {
            text: frame
                .get("text")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
        },
        Some("error") => AiEvent::Error {
            message: frame
                .get("message")
                .and_then(Value::as_str)
                .unwrap_or("cli backend error")
                .to_string(),
        },
        Some("status") => AiEvent::Status {
            message: frame
                .get("message")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
        },
        _ => return Ok(false),
    };
    let terminal = event.is_terminal();
    sink.emit(turn_id, run_id, event);
    Ok(terminal)
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use crate::registry::AiSession;
    use crate::test_temp_script::TempScript;
    use crate::types::{AiEventEnvelope, SessionPromptRequest};

    /// Write a fake adapter script that speaks the NDJSON contract, returning
    /// its path and the argv to run it.
    ///
    /// The argv is `sh <path>`, never the path alone: nothing execs the script
    /// file itself, so the fixture cannot fail on the runner for reasons that
    /// have nothing to do with the protocol — a script whose write fd is still
    /// open in a leftover process (ETXTBSY), a `noexec` temp directory, or a
    /// missing exec bit. A CI-only failure of this test turned out to be
    /// exactly that: the session reported `Error { "failed to spawn ...:
    /// Permission denied" }` before a single frame, which `wait_terminal`
    /// treats as terminal, so no Thinking frame ever arrived.
    ///
    /// The script is private per call *and* per run: its own temporary
    /// directory, so parallel tests cannot read each other's script.
    fn fake_adapter(script: &str) -> (TempScript, Vec<String>) {
        let script = TempScript::write("fake_adapter.sh", script.as_bytes());
        let command = vec![
            "/bin/sh".to_string(),
            script.path().to_string_lossy().into_owned(),
        ];
        (script, command)
    }

    fn prompt(text: &str) -> SessionPromptRequest {
        SessionPromptRequest {
            capture: text.into(),
            concept_name: "test".into(),
            source_pane: "T1".into(),
        }
    }

    /// Wall-clock budget for one turn to reach a terminal event. Under a
    /// parallel CI run (`cargo test --workspace` with the rest of the suite
    /// spawning its own children) a child process can take seconds to start,
    /// and a turn queued behind the previous child's `EXIT_WAIT` (kill plus
    /// reap) needs budget left to spawn and serve its own child.
    const TERMINAL_WAIT: std::time::Duration = std::time::Duration::from_secs(12);

    /// Poll until a terminal event arrives. The deadline is wall-clock, so it
    /// has to survive a loaded machine: under a parallel CI run a child
    /// process can take seconds to start, and a tight budget made this look
    /// like a protocol failure.
    async fn wait_terminal(session: &AiSession) -> Vec<AiEventEnvelope> {
        let mut all = Vec::new();
        let deadline = tokio::time::Instant::now() + TERMINAL_WAIT;
        while tokio::time::Instant::now() < deadline {
            tokio::time::sleep(std::time::Duration::from_millis(5)).await;
            all.extend(session.poll(128));
            if all.iter().any(|event| event.event.is_terminal()) {
                return all;
            }
        }
        panic!("cli session did not finish");
    }

    #[tokio::test]
    async fn cli_session_relays_ndjson_frames() {
        let (_script, command) = fake_adapter(
            "#!/bin/sh\nread line\n\
             printf '%s\\n' '{\"type\":\"thinking\",\"text\":\"inspecting\"}'\n\
             printf '%s\\n' '{\"type\":\"delta\",\"text\":\"found one error\"}'\n\
             printf '%s\\n' '{\"type\":\"done\",\"text\":\"found one error\"}'\n",
        );
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                command,
                ..Default::default()
            },
        )
        .unwrap();
        let (turn, _run) = session.prompt(prompt("output here")).unwrap();
        let events = wait_terminal(&session).await;
        assert_eq!(turn, 1);
        // Every assertion carries the envelopes it saw: this test polls a real
        // child process, so a failure has to say whether a frame was relayed
        // late, mis-relayed, or never emitted at all.
        assert!(
            events
                .iter()
                .any(|e| matches!(e.event, AiEvent::Thinking { .. })),
            "no thinking frame among: {events:?}"
        );
        assert!(
            events.iter().any(|e| matches!(
                e.event,
                AiEvent::Delta { ref text } if text == "found one error"
            )),
            "no delta frame among: {events:?}"
        );
        assert!(
            events.iter().any(|e| matches!(
                e.event,
                AiEvent::Done { ref text } if text == "found one error"
            )),
            "no done frame among: {events:?}"
        );
        session.close();
    }

    #[tokio::test]
    async fn cli_session_surfaces_child_error_frame() {
        let (_script, command) = fake_adapter(
            "#!/bin/sh\nread line\n\
             printf '%s\\n' '{\"type\":\"error\",\"message\":\"adapter exploded\"}'\n\
             exit 1\n",
        );
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                command,
                ..Default::default()
            },
        )
        .unwrap();
        session.prompt(prompt("x")).unwrap();
        let mut events = wait_terminal(&session).await;
        // Give an uncoupled exit-status error a chance to land: the child
        // exits non-zero right after its error frame.
        let deadline = tokio::time::Instant::now() + std::time::Duration::from_millis(800);
        while tokio::time::Instant::now() < deadline
            && events.iter().filter(|e| e.event.is_terminal()).count() < 2
        {
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
            events.extend(session.poll(128));
        }
        let terminals: Vec<_> = events
            .iter()
            .filter(|e| e.event.is_terminal())
            .map(|e| &e.event)
            .collect();
        assert_eq!(
            terminals.len(),
            1,
            "an error frame followed by a non-zero exit must produce exactly one terminal event: {events:?}"
        );
        assert!(
            matches!(terminals[0], AiEvent::Error { message } if message == "adapter exploded"),
            "the adapter's own error frame must be the terminal event: {events:?}"
        );
        session.close();
    }

    /// A cancel while the worker is blocked waiting for the adapter's first
    /// frame must interrupt the read, kill the child and report `Cancelled`
    /// promptly - not wait out `FRAME_TIMEOUT` and surface a frame timeout.
    #[tokio::test]
    async fn cli_session_cancel_interrupts_blocked_read() {
        let (script, command) = fake_adapter(
            "#!/bin/sh\nread line\n\
             : > \"$(dirname \"$0\")/ready\"\n\
             exec sleep 30\n",
        );
        let ready = script.path().parent().unwrap().join("ready");
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                command,
                ..Default::default()
            },
        )
        .unwrap();
        session.prompt(prompt("x")).unwrap();
        // Wait for the adapter to take the prompt line and go silent, then
        // cancel: the worker is blocked reading a frame this adapter never
        // emits. A fixed sleep instead raced the 10s FRAME_TIMEOUT.
        let deadline = tokio::time::Instant::now() + TERMINAL_WAIT;
        while !ready.exists() {
            assert!(
                tokio::time::Instant::now() < deadline,
                "adapter never took the prompt line"
            );
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        assert!(session.cancel(), "the turn must still be active to cancel");
        let cancelled_at = tokio::time::Instant::now();
        let events = wait_terminal(&session).await;
        let elapsed = cancelled_at.elapsed();
        let terminals: Vec<_> = events
            .iter()
            .filter(|e| e.event.is_terminal())
            .map(|e| &e.event)
            .collect();
        assert_eq!(
            terminals.len(),
            1,
            "cancel must produce one terminal event: {events:?}"
        );
        assert!(
            matches!(terminals[0], AiEvent::Cancelled),
            "cancel must win over the frame timeout: {events:?}"
        );
        assert!(
            elapsed < Duration::from_secs(2),
            "cancel must kill the blocked read promptly, took {elapsed:?}: {events:?}"
        );
        session.close();
    }

    /// An adapter that never drains stdin fills the pipe buffer: the request
    /// write must observe cancel, kill the child and report `Cancelled`
    /// promptly instead of waiting out `PROMPT_TIMEOUT`.
    #[tokio::test]
    async fn cli_session_cancel_interrupts_blocked_write() {
        let (_script, command) = fake_adapter("#!/bin/sh\nexec sleep 30\n");
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                command,
                ..Default::default()
            },
        )
        .unwrap();
        session
            .prompt(SessionPromptRequest {
                capture: "\"".repeat(crate::types::MAX_CAPTURE_BYTES),
                concept_name: "test".into(),
                source_pane: "T1".into(),
            })
            .unwrap();
        tokio::time::sleep(Duration::from_millis(100)).await;
        let cancelled_at = tokio::time::Instant::now();
        assert!(session.cancel(), "the turn must still be active to cancel");
        let events = wait_terminal(&session).await;
        let elapsed = cancelled_at.elapsed();
        let terminals: Vec<_> = events
            .iter()
            .filter(|e| e.event.is_terminal())
            .map(|e| &e.event)
            .collect();
        assert_eq!(
            terminals.len(),
            1,
            "cancel must produce one terminal event: {events:?}"
        );
        assert!(
            matches!(terminals[0], AiEvent::Cancelled),
            "cancel must interrupt the blocked write: {events:?}"
        );
        assert!(
            elapsed < Duration::from_secs(2),
            "cancel must kill the blocked write promptly, took {elapsed:?}: {events:?}"
        );
        session.close();
    }

    /// A cancel after the adapter closes stdout but before it exits must
    /// interrupt the post-EOF exit wait and report `Cancelled` promptly
    /// instead of waiting out `EXIT_WAIT` and erroring.
    #[tokio::test]
    async fn cli_session_cancel_interrupts_post_eof_wait() {
        let (script, command) = fake_adapter(
            "#!/bin/sh\nread line\n\
             exec 1>&-\n\
             : > \"$(dirname \"$0\")/eof\"\n\
             exec sleep 30\n",
        );
        let eof = script.path().parent().unwrap().join("eof");
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                command,
                ..Default::default()
            },
        )
        .unwrap();
        session.prompt(prompt("x")).unwrap();
        let deadline = tokio::time::Instant::now() + TERMINAL_WAIT;
        while !eof.exists() {
            assert!(
                tokio::time::Instant::now() < deadline,
                "adapter never closed its stdout"
            );
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        // Cancel as soon as stdout is closed: whether the worker is still in
        // the frame read or already blocked in the child exit wait, the
        // cancel branch kills the child and yields a single Cancelled. A
        // fixed sleep could outlast the 2s EXIT_WAIT, after which the worker
        // had already emitted its exit-wait Error and cancel() returned false.
        assert!(session.cancel(), "the turn must still be active to cancel");
        let cancelled_at = tokio::time::Instant::now();
        let events = wait_terminal(&session).await;
        let elapsed = cancelled_at.elapsed();
        let terminals: Vec<_> = events
            .iter()
            .filter(|e| e.event.is_terminal())
            .map(|e| &e.event)
            .collect();
        assert_eq!(
            terminals.len(),
            1,
            "cancel must produce one terminal event: {events:?}"
        );
        assert!(
            matches!(terminals[0], AiEvent::Cancelled),
            "cancel must interrupt the post-EOF wait: {events:?}"
        );
        assert!(
            elapsed < Duration::from_secs(2),
            "cancel must interrupt the exit wait promptly, took {elapsed:?}: {events:?}"
        );
        session.close();
    }

    /// A cancel during the post-terminal exit wait must kill the lingering
    /// child without adding a second terminal `Cancelled` over the relayed
    /// terminal frame. Driven through the worker directly so the cancel lands
    /// after the frame was relayed, when the public session has no active run
    /// left to cancel.
    #[tokio::test]
    async fn cli_session_cancel_during_post_terminal_wait_keeps_done() {
        let (_script, command) = fake_adapter(
            "#!/bin/sh\nread line\n\
             printf '%s\\n' '{\"type\":\"done\",\"text\":\"delivered\"}'\n\
             exec sleep 30\n",
        );
        let config = SessionOpenRequest {
            backend: BackendKind::Cli,
            command,
            ..Default::default()
        };
        let (tx, rx) = mpsc::unbounded_channel();
        let sink = EventSink::test_sink();
        let worker = tokio::spawn(run_cli_session(rx, sink.clone(), config));
        let cancel = Arc::new(CancelSignal::new());
        tx.send(SessionCommand::Prompt {
            turn_id: 1,
            run_id: "run-1".into(),
            request: prompt("x"),
            cancel: Arc::clone(&cancel),
        })
        .unwrap();
        let mut events: Vec<AiEventEnvelope> = Vec::new();
        let deadline = tokio::time::Instant::now() + TERMINAL_WAIT;
        while !events.iter().any(|e| e.event.is_terminal()) {
            assert!(
                tokio::time::Instant::now() < deadline,
                "adapter never relayed a terminal frame"
            );
            tokio::time::sleep(Duration::from_millis(5)).await;
            events.extend(sink.take_queued());
        }
        // The adapter lingers in the post-terminal exit wait; cancel it there.
        cancel.cancel();
        let cancelled_at = tokio::time::Instant::now();
        tx.send(SessionCommand::Close).unwrap();
        tokio::time::timeout(TERMINAL_WAIT, worker)
            .await
            .expect("worker must stop after the lingering child is killed")
            .expect("worker panicked");
        let elapsed = cancelled_at.elapsed();
        events.extend(sink.take_queued());
        let terminals: Vec<_> = events
            .iter()
            .filter(|e| e.event.is_terminal())
            .map(|e| &e.event)
            .collect();
        assert_eq!(
            terminals.len(),
            1,
            "cancel must not add a second terminal event over the relayed frame: {events:?}"
        );
        assert!(
            matches!(terminals[0], AiEvent::Done { text } if text == "delivered"),
            "the relayed Done frame must stay the turn's terminal event: {events:?}"
        );
        assert!(
            elapsed < Duration::from_secs(2),
            "cancel must interrupt the post-terminal wait promptly, took {elapsed:?}: {events:?}"
        );
    }

    /// A terminal frame ends the exchange: an adapter that emits `done` and
    /// then never exits (`exec sleep`, so the lingering process is the direct
    /// child and can be reaped — no orphaned grandchild) must not hit the
    /// frame timeout, add a second terminal Error, or hold the worker loop.
    #[tokio::test]
    async fn cli_session_done_lingering_child_emits_only_done() {
        let (_script, command) = fake_adapter(
            "#!/bin/sh\nread line\n\
             printf '%s\\n' '{\"type\":\"done\",\"text\":\"delivered\"}'\n\
             exec sleep 300\n",
        );
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                command,
                ..Default::default()
            },
        )
        .unwrap();
        let (turn, _run) = session.prompt(prompt("x")).unwrap();
        let events = wait_terminal(&session).await;
        assert!(
            events
                .iter()
                .any(|e| matches!(&e.event, AiEvent::Done { text } if text == "delivered")),
            "expected the Done frame among: {events:?}"
        );
        // The lingering child is killed after EXIT_WAIT (2 s) and the worker
        // loop is free again: the next prompt must be served, well before the
        // 300 s sleep would end. Its deadline shares TERMINAL_WAIT with
        // `wait_terminal` because it has to cover the previous turn's
        // EXIT_WAIT (kill plus reap) before the fresh second child can even
        // start. An unbounded post-terminal wait hangs here; the old
        // frame-timeout loop emits a terminal Error for turn 1 first.
        let (second_turn, _run) = session.prompt(prompt("y")).unwrap();
        let deadline = tokio::time::Instant::now() + TERMINAL_WAIT;
        let mut second: Vec<AiEventEnvelope> = Vec::new();
        while tokio::time::Instant::now() < deadline
            && !second.iter().any(|e| e.event.is_terminal())
        {
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
            second.extend(session.poll(128));
        }
        let terminals: Vec<_> = second
            .iter()
            .filter(|e| e.event.is_terminal())
            .map(|e| (e.turn_id, &e.event))
            .collect();
        assert_eq!(
            terminals.len(),
            1,
            "the lingering child must not emit a terminal Error for turn {turn}: {second:?}"
        );
        assert_eq!(
            terminals[0].0, second_turn,
            "second prompt must be served: {second:?}"
        );
        assert!(
            matches!(terminals[0].1, AiEvent::Done { text } if text == "delivered"),
            "the Done frame must be the only terminal event: {second:?}"
        );
        session.close();
    }

    /// A child that exits cleanly without relaying a terminal frame must still
    /// end the turn; otherwise the run stays active forever and the next
    /// prompt is rejected with "a turn is already running".
    #[tokio::test]
    async fn cli_session_silent_exit_yields_terminal_event() {
        let (_script, command) = fake_adapter("#!/bin/sh\nread line\nexit 0\n");
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                command,
                ..Default::default()
            },
        )
        .unwrap();
        let (turn, _run) = session.prompt(prompt("x")).unwrap();
        let events = wait_terminal(&session).await;
        let terminals: Vec<_> = events
            .iter()
            .filter(|e| e.event.is_terminal())
            .map(|e| (e.turn_id, &e.event))
            .collect();
        assert_eq!(
            terminals.len(),
            1,
            "a silent exit must yield exactly one terminal event: {events:?}"
        );
        assert_eq!(terminals[0].0, turn);
        assert!(
            matches!(&terminals[0].1, AiEvent::Error { message }
                if message.contains("without a terminal frame")),
            "a silent exit must surface an error: {events:?}"
        );
        session
            .prompt(prompt("y"))
            .expect("a silent exit must not leave the turn active");
        session.close();
    }

    #[tokio::test]
    async fn cli_session_rejects_empty_command() {
        let result = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                ..Default::default()
            },
        );
        assert!(result.is_err(), "empty cli command must fail to open");
        match result {
            Err(message) => assert!(message.contains("requires a command")),
            Ok(_) => panic!("open must fail"),
        }
    }

    /// A frame larger than the cap must fail as soon as the cap is crossed,
    /// not after buffering the whole line. The adapter here never emits a
    /// newline, so an unbounded read would grow until the frame timeout
    /// fired ten seconds later.
    #[tokio::test]
    async fn cli_session_caps_oversized_frames_while_reading() {
        let (_script, command) = fake_adapter(
            "#!/bin/sh\nread line\n\
             yes x | tr -d '\\n'\n",
        );
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                command,
                ..Default::default()
            },
        )
        .unwrap();
        session.prompt(prompt("x")).unwrap();
        let events = wait_terminal(&session).await;
        assert!(
            events
                .iter()
                .any(|e| matches!(&e.event, AiEvent::Error { message }
                if message.contains("exceeds"))),
            "an oversized frame must fail on the cap, not on the timeout: {events:?}"
        );
        session.close();
    }

    #[test]
    fn argv_split_never_shell_evaluates() {
        assert_eq!(
            argv_from_string("my-adapter --model foo"),
            vec!["my-adapter", "--model", "foo"]
        );
        assert_eq!(argv_from_string("  a   b  "), vec!["a", "b"]);
        assert_eq!(argv_from_string(""), Vec::<String>::new());
    }

    /// An adapter that logs more than a pipe buffer to stderr before
    /// answering must still complete. Without a reader the child blocks on
    /// its next stderr write, never emits a frame, and the turn dies on the
    /// frame timeout instead of returning an answer.
    #[tokio::test]
    async fn cli_session_drains_adapter_stderr() {
        let (_script, command) = fake_adapter(
            "#!/bin/sh\nread line\n\
             i=0\n\
             while [ $i -lt 2000 ]; do\n\
               echo \"noise line $i padding padding padding padding padding\" >&2\n\
               i=$((i + 1))\n\
             done\n\
             printf '%s\\n' '{\"type\":\"done\",\"text\":\"survived\"}'\n",
        );
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                command,
                ..Default::default()
            },
        )
        .unwrap();
        session.prompt(prompt("output here")).unwrap();
        let events = wait_terminal(&session).await;
        assert!(
            events
                .iter()
                .any(|e| matches!(&e.event, AiEvent::Done { text } if text == "survived")),
            "adapter must answer after flooding stderr: {events:?}"
        );
        session.close();
    }

    /// A failing adapter's own diagnostics must reach the user instead of
    /// being discarded with the pipe.
    #[tokio::test]
    async fn cli_session_reports_adapter_stderr_on_failure() {
        let (_script, command) = fake_adapter(
            "#!/bin/sh\nread line\n\
             echo 'adapter: model backend unreachable' >&2\n\
             exit 3\n",
        );
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                command,
                ..Default::default()
            },
        )
        .unwrap();
        session.prompt(prompt("x")).unwrap();
        let events = wait_terminal(&session).await;
        assert!(
            events
                .iter()
                .any(|e| matches!(&e.event, AiEvent::Error { message }
                if message.contains("exited with 3")
                    && message.contains("model backend unreachable"))),
            "exit error must carry the adapter's stderr: {events:?}"
        );
        session.close();
    }

    /// What the adapter said reaches the failure message as text: its terminal
    /// control sequences are stripped and a line that runs for pages is cut at
    /// the cap. The line itself is logged at `debug` only, so this message is
    /// the one place a user still sees the adapter's own account of a failure.
    #[tokio::test]
    async fn cli_stderr_reaches_the_failure_message_stripped_and_bounded() {
        let flood = "x".repeat(4_000);
        let script = format!(
            "#!/bin/sh\nread line\n\
             printf '%b\\n' '\\0033[31mfailed: no model\\0033[0m' >&2\n\
             printf '%s\\n' '{flood}' >&2\n\
             exit 7\n"
        );
        let (_script, command) = fake_adapter(&script);
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Cli,
                command,
                ..Default::default()
            },
        )
        .unwrap();
        session.prompt(prompt("x")).unwrap();
        let events = wait_terminal(&session).await;
        let message = events
            .iter()
            .find_map(|e| match &e.event {
                AiEvent::Error { message } => Some(message.clone()),
                _ => None,
            })
            .unwrap_or_else(|| panic!("a non-zero exit must answer with an error: {events:?}"));
        assert!(
            message.contains("failed: no model"),
            "the adapter's text must survive stripping: {message}"
        );
        assert!(
            !message.contains('\u{1b}') && !message.contains("0033"),
            "an escape sequence must not reach the message: {message}"
        );
        assert!(
            message.contains("[truncated]"),
            "the cut line must be marked as cut: {message}"
        );
        assert!(
            message.len() < 3_000,
            "a 4000-byte stderr line must be bounded, got {} bytes",
            message.len()
        );
        session.close();
    }
}
