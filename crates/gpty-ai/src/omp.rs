//! Long-lived Oh-My-Pi (`omp --mode rpc`) session backend.

use std::process::Stdio;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use serde_json::{Value, json};
use tokio::io::{AsyncWriteExt, BufReader};
use tokio::process::{Child, ChildStdin, ChildStdout, Command};
use tokio::sync::mpsc;
use tokio::task::JoinHandle;

use crate::backend::BackendError;
use crate::binary::resolve_omp_binary;
use crate::logtext::{StderrTail, spawn_drain};
use crate::prompt::{build_user_message, resolve_system_prompt, truncate_utf8};
use crate::registry::{CancelSignal, EventSink, SessionCommand};
use crate::stream::events_from_rpc_frame;
use crate::types::{AiEvent, BackendKind, SessionOpenRequest, SessionPromptRequest};

const PROMPT_TIMEOUT: Duration = Duration::from_secs(120);
const START_TIMEOUT: Duration = Duration::from_secs(30);
const CANCEL_WAIT: Duration = Duration::from_secs(2);
/// How long a failed start waits for its stderr drain to finish reading.
const STDERR_SETTLE: Duration = Duration::from_millis(500);
const MAX_REASSEMBLED_FRAME_BYTES: usize = 64 * 1024 * 1024;
const MAX_CHUNKS: usize = 4096;
/// Most answer text one turn may assemble for its final `Done` event. Deltas
/// stream to the pane as they arrive; this bounds the copy kept alongside them,
/// so a backend that never stops talking cannot grow the GUI without limit.
const MAX_ASSEMBLED_ANSWER_BYTES: usize = 8 * 1024 * 1024;
static NEXT_COMMAND_ID: AtomicU64 = AtomicU64::new(1);

/// The outcome of one bounded write to the child's stdin.
enum WriteOutcome {
    Done(Result<(), BackendError>),
    Cancelled,
    TimedOut,
}

/// What `handle_extension_ui` did with a frame.
enum ExtensionUi {
    /// Not an `extension_ui_request`; dispatch it normally.
    NotRequest,
    /// The request was answered (or carried no id to answer).
    Handled,
    /// The reply write was cancelled; the child has been killed.
    Cancelled,
    /// The reply write did not land before the deadline; the child has been
    /// killed.
    TimedOut,
}

pub struct OmpBackend {
    pub extra_args: Vec<String>,
    pub timeout: Duration,
}

impl Default for OmpBackend {
    fn default() -> Self {
        Self {
            extra_args: Vec::new(),
            timeout: PROMPT_TIMEOUT,
        }
    }
}

pub(crate) async fn run_omp_session(
    mut commands: mpsc::UnboundedReceiver<SessionCommand>,
    sink: EventSink,
    config: SessionOpenRequest,
) {
    let mut process = OmpProcess::spawn(&config, &[]).await;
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

        // A prompt timeout or an unconfirmed cancel kills the child, and a
        // closed or self-exited child finishes it. Re-spawn before serving the
        // next turn so one bad turn degrades only itself instead of leaving
        // every later prompt writing into a corpse for the life of the session.
        let stale = match process.as_mut() {
            Ok(existing) => existing.is_dead(),
            Err(_) => true,
        };
        if stale {
            if process.is_ok() {
                log::warn!("omp child is gone; re-spawning for the next prompt");
            }
            process = OmpProcess::spawn(&config, &[]).await;
        }

        sink.emit(
            turn_id,
            &run_id,
            AiEvent::Started {
                backend: BackendKind::Omp.as_str().into(),
            },
        );
        sink.emit(
            turn_id,
            &run_id,
            AiEvent::Prompt {
                text: truncate_utf8(&request.capture, 400),
            },
        );

        let result = {
            let mut respawned = false;
            loop {
                let attempt = match process.as_mut() {
                    Ok(process) => {
                        process
                            .prompt(&config, &request, &cancel, turn_id, &run_id, &sink)
                            .await
                    }
                    Err(message) => Err(BackendError::Message(message.clone())),
                };
                // The liveness probe above can pass and the child still be
                // gone by the time the prompt is written: a child that answers
                // and exits closes its pipes on the way out, and it is not
                // reapable for that instant. Re-spawn and ask a fresh child
                // when no response frame arrived; a partial response is never
                // replayed into a second child.
                match attempt {
                    Err(error) if !respawned && error.is_child_gone() => {
                        log::warn!("omp child died before the prompt landed; re-spawning");
                        respawned = true;
                        if let Ok(stale) = process.as_mut() {
                            stale.kill_and_wait().await;
                        }
                        process = OmpProcess::spawn(&config, &[]).await;
                    }
                    result => break result,
                }
            }
        };
        if let Err(error) = result {
            sink.emit(
                turn_id,
                &run_id,
                AiEvent::Error {
                    message: error.to_string(),
                },
            );
        }
    }
    if let Ok(process) = process.as_mut() {
        process.shutdown().await;
    }
}

struct OmpProcess {
    child: Child,
    stdin: ChildStdin,
    stdout: BufReader<ChildStdout>,
    decoder: RpcFrameDecoder,
    stderr_task: JoinHandle<()>,
    /// Bounded, sanitized stderr of the child (`crate::logtext`). The lines are
    /// logged at `debug` - they are program output - so a start-up failure is
    /// the one place the child's own account of it is still visible.
    stderr_tail: Arc<StderrTail>,
    /// Set once the child can no longer serve a prompt: killed by an abort,
    /// its stdout closed, or a protocol error left the stream desynchronized.
    /// The session re-spawns before the next turn.
    dead: bool,
}

impl OmpProcess {
    /// True once the child can no longer serve a prompt: an abort killed it,
    /// its stdout closed, or it exited on its own after answering.
    fn is_dead(&mut self) -> bool {
        if self.dead {
            return true;
        }
        // A child that answers and then exits is never observed by the read
        // loop, so probe for a reaped process rather than trusting the flag.
        matches!(self.child.try_wait(), Ok(Some(_)))
    }

    async fn spawn(config: &SessionOpenRequest, extra_args: &[String]) -> Result<Self, String> {
        let binary = resolve_omp_binary().ok_or_else(|| {
            "omp binary not found (install Oh-My-Pi or set GPTY_OMP to an absolute path)"
                .to_string()
        })?;
        let observation = crate::types::ObservationRequest {
            backend: BackendKind::Omp,
            capture: String::new(),
            concept_name: String::new(),
            source_pane: String::new(),
            system_prompt: config.system_prompt.clone(),
            cwd: config.cwd.clone(),
            model: config.model.clone(),
        };
        let mut command = Command::new(&binary);
        command
            .arg("--mode")
            .arg("rpc")
            .arg("--no-session")
            .arg("--no-tools")
            .arg("--no-extensions")
            .arg("--no-skills")
            .arg("--no-rules")
            .arg("--system-prompt")
            .arg(resolve_system_prompt(&observation))
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .kill_on_drop(true);
        // The private omp child must not inherit workspace-control
        // credentials the GUI process itself was started with.
        crate::types::strip_child_env(&mut command, &config.strip_env);
        if !config.cwd.is_empty() {
            command.arg("--cwd").arg(&config.cwd);
            command.current_dir(&config.cwd);
        }
        if !config.model.is_empty() {
            command.arg("--model").arg(&config.model);
        }
        command.args(extra_args);

        let mut child = command
            .spawn()
            .map_err(|error| format!("failed to spawn omp at {}: {error}", binary.display()))?;
        let stdin = child
            .stdin
            .take()
            .ok_or_else(|| "omp stdin missing".to_string())?;
        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| "omp stdout missing".to_string())?;
        let stderr = child
            .stderr
            .take()
            .ok_or_else(|| "omp stderr missing".to_string())?;
        let stderr_tail = Arc::new(StderrTail::new());
        let stderr_task = spawn_drain(stderr, "omp", Arc::clone(&stderr_tail));
        let mut process = Self {
            child,
            stdin,
            stdout: BufReader::new(stdout),
            decoder: RpcFrameDecoder::default(),
            stderr_task,
            stderr_tail,
            dead: false,
        };
        match process.handshake().await {
            Ok(()) => Ok(process),
            Err(error) => Err(process.describe_failure(error).await),
        }
    }

    /// The `ready` frame and the protocol negotiation, in one place so a
    /// failure carries the child's own stderr.
    async fn handshake(&mut self) -> Result<(), String> {
        let deadline = tokio::time::Instant::now() + START_TIMEOUT;
        let ready = tokio::time::timeout_at(deadline, self.next_frame())
            .await
            .map_err(|_| "timeout waiting for omp ready".to_string())?
            .map_err(|error| error.to_string())?
            .ok_or_else(|| "omp stdout closed before ready".to_string())?;
        if ready.get("type").and_then(Value::as_str) != Some("ready") {
            self.wait_for_type("ready", deadline)
                .await
                .map_err(|error| error.to_string())?;
        }
        let command_id = next_id();
        match self
            .write_bounded(
                json!({
                    "id": &command_id,
                    "type": "negotiate_protocol",
                    "protocolVersion": 2
                }),
                deadline,
                None,
            )
            .await
        {
            WriteOutcome::Done(result) => result.map_err(|error| error.to_string())?,
            WriteOutcome::Cancelled | WriteOutcome::TimedOut => {
                return Err("timeout negotiating protocol with omp".to_string());
            }
        }
        loop {
            let frame = tokio::time::timeout_at(deadline, self.next_frame())
                .await
                .map_err(|_| "timeout negotiating protocol with omp".to_string())?
                .map_err(|error| error.to_string())?
                .ok_or_else(|| "omp stdout closed before negotiating protocol".to_string())?;
            match self
                .handle_extension_ui(&frame, deadline, None)
                .await
                .map_err(|error| error.to_string())?
            {
                ExtensionUi::NotRequest => {}
                ExtensionUi::Handled => continue,
                ExtensionUi::Cancelled | ExtensionUi::TimedOut => {
                    return Err("timeout negotiating protocol with omp".to_string());
                }
            }
            if frame.get("type").and_then(Value::as_str) == Some("response")
                && frame.get("id").and_then(Value::as_str) == Some(command_id.as_str())
            {
                if frame.get("success").and_then(Value::as_bool) == Some(true) {
                    return Ok(());
                }
                let detail = frame
                    .get("error")
                    .and_then(Value::as_str)
                    .unwrap_or("protocol version 2 rejected");
                return Err(format!("omp protocol negotiation failed: {detail}"));
            }
        }
    }

    /// A failure message that carries what the child said, when it said
    /// anything: the lines themselves are `debug`-level log text, and a bare
    /// "timeout waiting for omp ready" cannot tell a missing model from a
    /// broken install.
    ///
    /// The child is stopped first - otherwise its stderr pipe never reaches
    /// EOF - and the drain gets a bounded moment to finish, so the message is
    /// the child's account rather than a race against the reader.
    async fn describe_failure(mut self, error: String) -> String {
        let _ = self.child.kill().await;
        let _ = tokio::time::timeout(STDERR_SETTLE, &mut self.stderr_task).await;
        let detail = self.stderr_tail.summary();
        if detail.is_empty() {
            error
        } else {
            format!("{error} (omp stderr: {detail})")
        }
    }

    async fn prompt(
        &mut self,
        config: &SessionOpenRequest,
        request: &SessionPromptRequest,
        cancel: &CancelSignal,
        turn_id: u64,
        run_id: &str,
        sink: &EventSink,
    ) -> Result<(), BackendError> {
        if cancel.is_cancelled() {
            sink.emit(turn_id, run_id, AiEvent::Cancelled);
            return Ok(());
        }
        let message = build_user_message(&request.as_observation(config));
        let deadline = tokio::time::Instant::now() + PROMPT_TIMEOUT;
        match self
            .write_bounded(
                json!({"id": next_id(), "type": "prompt", "message": message}),
                deadline,
                Some(cancel),
            )
            .await
        {
            WriteOutcome::Done(result) => result?,
            WriteOutcome::Cancelled => {
                sink.emit(turn_id, run_id, AiEvent::Cancelled);
                return Ok(());
            }
            WriteOutcome::TimedOut => {
                return Err(BackendError::Message("omp prompt timed out".into()));
            }
        }
        let mut assembled = String::new();
        let mut saw_answer = false;
        let mut received_frame = false;
        loop {
            let frame = tokio::select! {
                biased;
                _ = cancel.notified() => {
                    self.abort_and_wait().await;
                    sink.emit(turn_id, run_id, AiEvent::Cancelled);
                    return Ok(());
                }
                _ = tokio::time::sleep_until(deadline) => {
                    self.abort_and_wait().await;
                    return Err(BackendError::Message("omp prompt timed out".into()));
                }
                frame = self.next_frame() => frame?,
            };
            let Some(frame) = frame else {
                return Err(if received_frame {
                    BackendError::Message("omp stdout closed early".into())
                } else {
                    BackendError::ChildGone
                });
            };
            received_frame = true;
            match self
                .handle_extension_ui(&frame, deadline, Some(cancel))
                .await?
            {
                ExtensionUi::NotRequest => {}
                ExtensionUi::Handled => continue,
                ExtensionUi::Cancelled => {
                    sink.emit(turn_id, run_id, AiEvent::Cancelled);
                    return Ok(());
                }
                ExtensionUi::TimedOut => {
                    return Err(BackendError::Message("omp prompt timed out".into()));
                }
            }
            match frame.get("type").and_then(Value::as_str) {
                Some("agent_start") | Some("message_update") => {
                    for event in events_from_rpc_frame(&frame, &mut saw_answer) {
                        if let AiEvent::Delta { text } = &event {
                            if assembled.len() + text.len() > MAX_ASSEMBLED_ANSWER_BYTES {
                                self.abort_and_wait().await;
                                return Err(BackendError::Message(format!(
                                    "omp answer exceeds {} MiB",
                                    MAX_ASSEMBLED_ANSWER_BYTES / (1024 * 1024)
                                )));
                            }
                            assembled.push_str(text);
                        }
                        sink.emit(turn_id, run_id, event);
                    }
                }
                Some("agent_end")
                    if frame.get("willContinue").and_then(Value::as_bool) != Some(true)
                        && frame.get("isTerminal").and_then(Value::as_bool) != Some(false) =>
                {
                    sink.emit(turn_id, run_id, AiEvent::Done { text: assembled });
                    return Ok(());
                }
                Some("prompt_result")
                    if frame.get("agentInvoked").and_then(Value::as_bool) == Some(false) =>
                {
                    sink.emit(turn_id, run_id, AiEvent::Done { text: assembled });
                    return Ok(());
                }
                Some("response")
                    if frame.get("success").and_then(Value::as_bool) == Some(false) =>
                {
                    let command = frame.get("command").and_then(Value::as_str).unwrap_or("?");
                    if command == "prompt" || command == "parse" {
                        let message = frame
                            .get("error")
                            .and_then(Value::as_str)
                            .unwrap_or("omp command failed");
                        return Err(BackendError::Message(format!("omp {command}: {message}")));
                    }
                }
                _ => {}
            }
        }
    }

    async fn abort_and_wait(&mut self) {
        // Even the small abort line can stall behind a full pipe if the child
        // stopped draining stdin: bound it like the prompt write and kill the
        // child when it does not land.
        let write_deadline = tokio::time::Instant::now() + CANCEL_WAIT;
        match self
            .write_bounded(
                json!({"id": next_id(), "type": "abort"}),
                write_deadline,
                None,
            )
            .await
        {
            WriteOutcome::Done(Ok(())) => {}
            WriteOutcome::Done(Err(_)) => {
                self.kill_and_wait().await;
                return;
            }
            // The helper already killed and retired the child.
            WriteOutcome::Cancelled | WriteOutcome::TimedOut => return,
        }
        let deadline = tokio::time::Instant::now() + CANCEL_WAIT;
        loop {
            let frame = tokio::select! {
                _ = tokio::time::sleep_until(deadline) => {
                    self.kill_and_wait().await;
                    return;
                }
                frame = self.next_frame() => frame,
            };
            match frame {
                Ok(Some(frame))
                    if matches!(
                        frame.get("type").and_then(Value::as_str),
                        Some("agent_end" | "prompt_result")
                    ) =>
                {
                    // The abort is acknowledged, but frames already in flight
                    // cannot be attributed to a turn -- omp's stream is typed,
                    // not id-correlated, so a trailing frame would be read as
                    // the next turn's first frame. Retire the process and let
                    // the session re-spawn, so each turn reads a clean stream.
                    self.dead = true;
                    return;
                }
                Ok(Some(_)) => {}
                Ok(None) | Err(_) => {
                    self.kill_and_wait().await;
                    return;
                }
            }
        }
    }

    async fn next_frame(&mut self) -> Result<Option<Value>, BackendError> {
        loop {
            // Bounded like the CLI bridge's frames: a backend that streams
            // bytes without a newline must not grow this process's memory.
            let line = match crate::frame::read_frame(
                &mut self.stdout,
                MAX_REASSEMBLED_FRAME_BYTES,
                "omp",
            )
            .await
            {
                Ok(Some(line)) => line,
                Ok(None) => {
                    self.dead = true;
                    return Ok(None);
                }
                Err(error) => {
                    self.dead = true;
                    return Err(BackendError::Message(error));
                }
            };
            if line.trim().is_empty() {
                continue;
            }
            let physical: Value = match serde_json::from_str(&line) {
                Ok(value) => value,
                Err(error) => {
                    self.dead = true;
                    return Err(BackendError::Message(format!(
                        "invalid omp RPC frame: {error}"
                    )));
                }
            };
            match self.decoder.push(physical) {
                Ok(Some(frame)) => return Ok(Some(frame)),
                Ok(None) => {}
                Err(error) => {
                    self.dead = true;
                    return Err(error);
                }
            }
        }
    }

    async fn wait_for_type(
        &mut self,
        wanted: &str,
        deadline: tokio::time::Instant,
    ) -> Result<Value, BackendError> {
        loop {
            let frame = tokio::time::timeout_at(deadline, self.next_frame())
                .await
                .map_err(|_| {
                    BackendError::Message(format!("timeout waiting for omp {wanted}"))
                })??;
            let Some(frame) = frame else {
                return Err(BackendError::Message(format!(
                    "omp stdout closed before {wanted}"
                )));
            };
            match self.handle_extension_ui(&frame, deadline, None).await? {
                ExtensionUi::NotRequest => {}
                ExtensionUi::Handled => continue,
                ExtensionUi::Cancelled | ExtensionUi::TimedOut => {
                    return Err(BackendError::Message(format!(
                        "timeout waiting for omp {wanted}"
                    )));
                }
            }
            if frame.get("type").and_then(Value::as_str) == Some(wanted) {
                return Ok(frame);
            }
        }
    }

    async fn handle_extension_ui(
        &mut self,
        frame: &Value,
        deadline: tokio::time::Instant,
        cancel: Option<&CancelSignal>,
    ) -> Result<ExtensionUi, BackendError> {
        if frame.get("type").and_then(Value::as_str) != Some("extension_ui_request") {
            return Ok(ExtensionUi::NotRequest);
        }
        if let Some(id) = frame.get("id").and_then(Value::as_str) {
            match self
                .write_bounded(
                    json!({
                        "type": "extension_ui_response",
                        "id": id,
                        "cancelled": true
                    }),
                    deadline,
                    cancel,
                )
                .await
            {
                WriteOutcome::Done(result) => result?,
                WriteOutcome::Cancelled => return Ok(ExtensionUi::Cancelled),
                WriteOutcome::TimedOut => return Ok(ExtensionUi::TimedOut),
            }
        }
        Ok(ExtensionUi::Handled)
    }

    /// The one path to the child's stdin. A child that stops draining stdin
    /// fills the pipe buffer and a plain write_all blocks forever, wedging
    /// the caller and hiding every deadline and cancel. Bound the write by
    /// `deadline` (and `cancel` where one exists); when either fires, kill
    /// and retire the child, because a partial JSON line left in its stdin
    /// would corrupt the next turn.
    async fn write_bounded(
        &mut self,
        value: Value,
        deadline: tokio::time::Instant,
        cancel: Option<&CancelSignal>,
    ) -> WriteOutcome {
        // Scope the write future so its borrow of `self` ends before the
        // child is killed when the deadline or cancel fires.
        let outcome = {
            let write = self.write(value);
            tokio::pin!(write);
            match cancel {
                Some(cancel) => tokio::select! {
                    biased;
                    _ = cancel.notified() => WriteOutcome::Cancelled,
                    _ = tokio::time::sleep_until(deadline) => WriteOutcome::TimedOut,
                    result = &mut write => WriteOutcome::Done(result),
                },
                None => tokio::select! {
                    biased;
                    _ = tokio::time::sleep_until(deadline) => WriteOutcome::TimedOut,
                    result = &mut write => WriteOutcome::Done(result),
                },
            }
        };
        if matches!(outcome, WriteOutcome::Cancelled | WriteOutcome::TimedOut) {
            self.kill_and_wait().await;
        }
        outcome
    }

    /// Raw framed write. Callers go through `write_bounded` so no stdin write
    /// can block the session unbounded.
    async fn write(&mut self, value: Value) -> Result<(), BackendError> {
        let mut line = serde_json::to_string(&value)
            .map_err(|error| BackendError::Message(error.to_string()))?;
        line.push('\n');
        self.stdin.write_all(line.as_bytes()).await?;
        self.stdin.flush().await?;
        Ok(())
    }

    async fn kill_and_wait(&mut self) {
        self.dead = true;
        let _ = self.child.kill().await;
        let _ = tokio::time::timeout(CANCEL_WAIT, self.child.wait()).await;
    }

    async fn shutdown(&mut self) {
        self.kill_and_wait().await;
        self.stderr_task.abort();
    }
}

impl Drop for OmpProcess {
    fn drop(&mut self) {
        let _ = self.child.start_kill();
        self.stderr_task.abort();
    }
}

fn next_id() -> String {
    format!("gpty-{}", NEXT_COMMAND_ID.fetch_add(1, Ordering::Relaxed))
}

#[derive(Default)]
struct RpcFrameDecoder {
    pending: Option<PendingChunks>,
}

struct PendingChunks {
    id: String,
    count: usize,
    byte_length: usize,
    next_index: usize,
    bytes: Vec<u8>,
}

impl RpcFrameDecoder {
    fn push(&mut self, frame: Value) -> Result<Option<Value>, BackendError> {
        if frame.get("type").and_then(Value::as_str) != Some("rpc_chunk") {
            if self.pending.take().is_some() {
                return Err(BackendError::Message(
                    "OMP rpc_chunk sequence was interrupted".into(),
                ));
            }
            return Ok(Some(frame));
        }
        let result = self.push_chunk(frame);
        if result.is_err() {
            self.pending = None;
        }
        result
    }

    fn push_chunk(&mut self, frame: Value) -> Result<Option<Value>, BackendError> {
        let id = required_str(&frame, "chunkId")?;
        let index = required_usize(&frame, "index")?;
        let count = required_usize(&frame, "count")?;
        let byte_length = required_usize(&frame, "byteLength")?;
        let data = required_str(&frame, "data")?;
        if count == 0
            || count > MAX_CHUNKS
            || byte_length == 0
            || byte_length > MAX_REASSEMBLED_FRAME_BYTES
            || index >= count
        {
            return Err(BackendError::Message(
                "invalid or oversized OMP rpc_chunk metadata".into(),
            ));
        }
        if self.pending.is_none() {
            if index != 0 {
                return Err(BackendError::Message(
                    "OMP rpc_chunk sequence did not start at index 0".into(),
                ));
            }
            self.pending = Some(PendingChunks {
                id: id.to_string(),
                count,
                byte_length,
                next_index: 0,
                bytes: Vec::with_capacity(byte_length),
            });
        }
        let pending = self.pending.as_mut().expect("pending initialized");
        if pending.id != id
            || pending.count != count
            || pending.byte_length != byte_length
            || pending.next_index != index
        {
            return Err(BackendError::Message(
                "invalid or interleaved OMP rpc_chunk sequence".into(),
            ));
        }
        decode_base64_into(data, &mut pending.bytes, pending.byte_length)?;
        pending.next_index += 1;
        if pending.next_index != pending.count {
            return Ok(None);
        }

        let pending = self.pending.take().expect("complete pending sequence");
        if pending.bytes.len() != pending.byte_length {
            return Err(BackendError::Message(
                "OMP rpc_chunk byteLength mismatch".into(),
            ));
        }
        let text = String::from_utf8(pending.bytes)
            .map_err(|_| BackendError::Message("OMP rpc_chunk payload is not UTF-8".into()))?;
        let logical = serde_json::from_str(&text).map_err(|error| {
            BackendError::Message(format!("invalid reassembled RPC JSON: {error}"))
        })?;
        Ok(Some(logical))
    }
}

fn required_str<'a>(value: &'a Value, key: &str) -> Result<&'a str, BackendError> {
    value
        .get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| BackendError::Message(format!("rpc_chunk missing {key}")))
}

fn required_usize(value: &Value, key: &str) -> Result<usize, BackendError> {
    value
        .get(key)
        .and_then(Value::as_u64)
        .and_then(|number| usize::try_from(number).ok())
        .ok_or_else(|| BackendError::Message(format!("rpc_chunk missing {key}")))
}

fn decode_base64_into(input: &str, output: &mut Vec<u8>, limit: usize) -> Result<(), BackendError> {
    if !input.len().is_multiple_of(4) {
        return Err(BackendError::Message("invalid rpc_chunk base64".into()));
    }
    for chunk in input.as_bytes().as_chunks::<4>().0 {
        let a = base64_value(chunk[0])?;
        let b = base64_value(chunk[1])?;
        let c_pad = chunk[2] == b'=';
        let d_pad = chunk[3] == b'=';
        if c_pad && !d_pad {
            return Err(BackendError::Message(
                "invalid rpc_chunk base64 padding".into(),
            ));
        }
        let c = if c_pad { 0 } else { base64_value(chunk[2])? };
        let d = if d_pad { 0 } else { base64_value(chunk[3])? };
        let needed = 1 + usize::from(!c_pad) + usize::from(!d_pad);
        if output.len().saturating_add(needed) > limit {
            return Err(BackendError::Message(
                "rpc_chunk decoded beyond advertised byteLength".into(),
            ));
        }
        output.push((a << 2) | (b >> 4));
        if !c_pad {
            output.push((b << 4) | (c >> 2));
        }
        if !d_pad {
            output.push((c << 6) | d);
        }
    }
    Ok(())
}

fn base64_value(byte: u8) -> Result<u8, BackendError> {
    match byte {
        b'A'..=b'Z' => Ok(byte - b'A'),
        b'a'..=b'z' => Ok(byte - b'a' + 26),
        b'0'..=b'9' => Ok(byte - b'0' + 52),
        b'+' => Ok(62),
        b'/' => Ok(63),
        _ => Err(BackendError::Message(
            "invalid rpc_chunk base64 character".into(),
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[cfg(unix)]
    use crate::test_temp_script::TempScript;

    /// Poll a session until a terminal event arrives.
    ///
    /// The budget is wall-clock, so it has to survive a loaded machine: a
    /// parallel `cargo test --workspace` run forks children from every module
    /// at once, and a spawned `sh` can take seconds to greet. A tight budget
    /// then reports a protocol failure that is not there.
    #[cfg(unix)]
    async fn drain_turn(
        session: &crate::registry::AiSession,
    ) -> Vec<crate::types::AiEventEnvelope> {
        let mut all = Vec::new();
        for _ in 0..2400 {
            tokio::time::sleep(std::time::Duration::from_millis(5)).await;
            all.extend(session.poll(128));
            if all.iter().any(|event| event.event.is_terminal()) {
                return all;
            }
        }
        panic!("omp session did not finish a turn");
    }

    #[test]
    fn rpc_chunks_reassemble_strictly() {
        let mut decoder = RpcFrameDecoder::default();
        let first = json!({
            "type":"rpc_chunk", "chunkId":"one", "index":0, "count":2,
            "byteLength":16, "data":"eyJ0eXBlIjoi"
        });
        let second = json!({
            "type":"rpc_chunk", "chunkId":"one", "index":1, "count":2,
            "byteLength":16, "data":"cmVhZHkifQ=="
        });
        assert!(decoder.push(first).unwrap().is_none());
        let frame = decoder.push(second).unwrap().unwrap();
        assert_eq!(frame, json!({"type":"ready"}));
    }

    #[test]
    fn rpc_chunks_reject_interleaving_and_oversize() {
        let mut decoder = RpcFrameDecoder::default();
        decoder
            .push(json!({
                "type":"rpc_chunk", "chunkId":"one", "index":0, "count":2,
                "byteLength":2, "data":"eA=="
            }))
            .unwrap();
        assert!(
            decoder
                .push(json!({"type":"ready"}))
                .unwrap_err()
                .to_string()
                .contains("interrupted")
        );
        assert!(
            RpcFrameDecoder::default()
                .push(json!({
                    "type":"rpc_chunk", "chunkId":"x", "index":0, "count":1,
                    "byteLength":MAX_REASSEMBLED_FRAME_BYTES + 1, "data":"eA=="
                }))
                .is_err()
        );
    }

    /// Every way a chunk sequence can end in an error must also clear the
    /// partial buffer: a later non-chunk frame has to decode cleanly instead
    /// of hitting the abandoned sequence and reporting it as interrupted.
    #[test]
    fn rpc_chunks_clear_pending_after_abandonment_and_decode_failure() {
        let chunk = json!({
            "type":"rpc_chunk", "chunkId":"one", "index":0, "count":2,
            "byteLength":4, "data":"eyJ0"
        });

        let mut decoder = RpcFrameDecoder::default();
        assert!(decoder.push(chunk.clone()).unwrap().is_none());
        assert!(
            decoder
                .push(json!({"type":"ready"}))
                .unwrap_err()
                .to_string()
                .contains("interrupted")
        );
        assert_eq!(
            decoder.push(json!({"type":"ready"})).unwrap(),
            Some(json!({"type":"ready"}))
        );

        let mut decoder = RpcFrameDecoder::default();
        assert!(decoder.push(chunk.clone()).unwrap().is_none());
        assert!(
            decoder
                .push(json!({
                    "type":"rpc_chunk", "chunkId":"one", "index":1, "count":2,
                    "byteLength":4, "data":"!!!!"
                }))
                .unwrap_err()
                .to_string()
                .contains("base64 character")
        );
        assert_eq!(
            decoder.push(json!({"type":"ready"})).unwrap(),
            Some(json!({"type":"ready"}))
        );

        let mut decoder = RpcFrameDecoder::default();
        assert!(decoder.push(chunk).unwrap().is_none());
        assert!(
            decoder
                .push(json!({
                    "type":"rpc_chunk", "index":1, "count":2,
                    "byteLength":4, "data":"eA=="
                }))
                .unwrap_err()
                .to_string()
                .contains("missing chunkId")
        );
        assert_eq!(
            decoder.push(json!({"type":"ready"})).unwrap(),
            Some(json!({"type":"ready"}))
        );
    }

    /// The OMP session tests both drive the OMP backend, which resolves its
    /// binary from the process-global `GPTY_OMP`. Tests run on parallel
    /// threads, so they must not clobber each other's override — without this
    /// lock one test's session spawns the other test's script.
    #[cfg(unix)]
    static OMP_ENV_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

    /// A child that answers and then exits must not brick the session. The
    /// next prompt has to re-spawn; without that, every later turn writes
    /// into a dead pipe and the pane only recovers by being reopened.
    #[cfg(unix)]
    #[tokio::test]
    async fn omp_session_respawns_after_child_exits() {
        let _guard = OMP_ENV_LOCK.lock().await;
        use crate::registry::AiSession;
        use crate::types::{SessionOpenRequest, SessionPromptRequest};
        use std::os::unix::fs::PermissionsExt;

        // A fake omp: greets, answers the handshake, answers one prompt, exits.
        // The guard removes the script and its directory on drop, including if
        // an assertion panics.
        let script = TempScript::write(
            "omp_respawn.sh",
            b"#!/bin/sh\n\
              echo '{\"type\":\"ready\"}'\n\
              while IFS= read -r line; do\n\
                case \"$line\" in\n\
                  *'\"negotiate_protocol\"'*)\n\
                    id=$(printf '%s' \"$line\" | sed -n 's/.*\"id\":\"\\([^\"]*\\)\".*/\\1/p')\n\
                    printf '{\"type\":\"response\",\"id\":\"%s\",\"command\":\"negotiate_protocol\",\"success\":true}\\n' \"$id\"\n\
                    ;;\n\
                  *'\"prompt\"'*) echo '{\"type\":\"agent_end\"}'; exit 0 ;;\n\
                esac\n\
              done\n",
        );
        std::fs::set_permissions(script.path(), std::fs::Permissions::from_mode(0o755)).unwrap();

        // resolve_omp_binary accepts GPTY_OMP when it is absolute and passes
        // the shared executable file rule (not group/other-writable, owner
        // trusted) — the helper satisfies it, and no other test in this crate
        // reads the override.
        // SAFETY: edition 2024 makes environment mutation unsafe because it can
        // race another thread; this test holds OMP_ENV_LOCK, which every test
        // that reads GPTY_OMP takes, so nothing else observes the change.
        unsafe { std::env::set_var("GPTY_OMP", script.path()) };

        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Omp,
                ..Default::default()
            },
        )
        .unwrap();

        let request = |text: &str| SessionPromptRequest {
            capture: text.into(),
            concept_name: "test".into(),
            source_pane: "T1".into(),
        };

        session.prompt(request("first")).unwrap();
        let first = drain_turn(&session).await;
        assert!(
            first
                .iter()
                .any(|e| matches!(e.event, AiEvent::Done { .. })),
            "first turn must answer: {first:?}"
        );

        session.prompt(request("second")).unwrap();
        let second = drain_turn(&session).await;
        assert!(
            second
                .iter()
                .any(|e| matches!(e.event, AiEvent::Done { .. })),
            "second turn must survive the child exiting: {second:?}"
        );

        session.close();
        // SAFETY: the paired set_var above ran under OMP_ENV_LOCK, which this
        // test still holds; the environment is not read by another thread.
        unsafe { std::env::remove_var("GPTY_OMP") };
    }

    /// EOF before any response frame is the other half of the exit race: the
    /// prompt write can succeed while the child is closing, so no BrokenPipe
    /// is raised. A fresh child must serve that turn once.
    #[cfg(unix)]
    #[tokio::test]
    async fn omp_session_retries_eof_before_a_response() {
        let _guard = OMP_ENV_LOCK.lock().await;
        use crate::registry::AiSession;
        use crate::types::{SessionOpenRequest, SessionPromptRequest};
        use std::os::unix::fs::PermissionsExt;

        let script = TempScript::write(
            "omp_eof_before_response.sh",
            b"#!/bin/sh\n\
              echo '{\"type\":\"ready\"}'\n\
              while IFS= read -r line; do\n\
                case \"$line\" in\n\
                  *'\"negotiate_protocol\"'*)\n\
                    id=$(printf '%s' \"$line\" | sed -n 's/.*\"id\":\"\\([^\"]*\\)\".*/\\1/p')\n\
                    printf '{\"type\":\"response\",\"id\":\"%s\",\"command\":\"negotiate_protocol\",\"success\":true}\\n' \"$id\"\n\
                    ;;\n\
                  *'\"prompt\"'*)\n\
                    if [ ! -e \"$0.answered\" ]; then\n\
                      : > \"$0.answered\"\n\
                      exec 1>&-\n\
                      exit 0\n\
                    fi\n\
                    echo '{\"type\":\"agent_end\"}'\n\
                    exit 0\n\
                    ;;\n\
                esac\n\
              done\n",
        );
        std::fs::set_permissions(script.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        // SAFETY: OMP_ENV_LOCK serializes every test that reads this override.
        unsafe { std::env::set_var("GPTY_OMP", script.path()) };

        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Omp,
                ..Default::default()
            },
        )
        .unwrap();
        session
            .prompt(SessionPromptRequest {
                capture: "retry".into(),
                concept_name: "test".into(),
                source_pane: "T1".into(),
            })
            .unwrap();
        let events = drain_turn(&session).await;
        assert!(
            events
                .iter()
                .any(|event| matches!(event.event, AiEvent::Done { .. })),
            "pre-response EOF must be retried by a fresh child: {events:?}"
        );
        session.close();
        // SAFETY: the paired override is removed under the same lock.
        unsafe { std::env::remove_var("GPTY_OMP") };
    }

    /// A malformed frame or chunk leaves the stream desynchronized even though
    /// the child is alive: the turn errors, and the next prompt must be served
    /// by a freshly spawned child instead of the disoriented one.
    #[cfg(unix)]
    #[tokio::test]
    async fn omp_session_respawns_after_protocol_errors() {
        let _guard = OMP_ENV_LOCK.lock().await;
        use crate::registry::AiSession;
        use crate::types::{SessionOpenRequest, SessionPromptRequest};
        use std::os::unix::fs::PermissionsExt;

        let script = TempScript::write(
            "omp_protocol_error.sh",
            b"#!/bin/sh\n\
              echo \"$$\" >> \"$0.pids\"\n\
              echo '{\"type\":\"ready\"}'\n\
              while IFS= read -r line; do\n\
                case \"$line\" in\n\
                  *'\"negotiate_protocol\"'*)\n\
                    id=$(printf '%s' \"$line\" | sed -n 's/.*\"id\":\"\\([^\"]*\\)\".*/\\1/p')\n\
                    printf '{\"type\":\"response\",\"id\":\"%s\",\"command\":\"negotiate_protocol\",\"success\":true}\\n' \"$id\"\n\
                    ;;\n\
                  *'\"prompt\"'*)\n\
                    if [ ! -e \"$0.bad_json\" ]; then\n\
                      : > \"$0.bad_json\"\n\
                      echo 'not json'\n\
                    elif [ ! -e \"$0.bad_chunk\" ]; then\n\
                      : > \"$0.bad_chunk\"\n\
                      echo '{\"type\":\"rpc_chunk\",\"chunkId\":\"x\",\"index\":1,\"count\":1,\"byteLength\":1,\"data\":\"eA==\"}'\n\
                    else\n\
                      echo '{\"type\":\"agent_end\"}'\n\
                      exit 0\n\
                    fi\n\
                    ;;\n\
                esac\n\
              done\n",
        );
        std::fs::set_permissions(script.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        // SAFETY: OMP_ENV_LOCK serializes every test that reads this override.
        unsafe { std::env::set_var("GPTY_OMP", script.path()) };

        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Omp,
                ..Default::default()
            },
        )
        .unwrap();
        let request = |text: &str| SessionPromptRequest {
            capture: text.into(),
            concept_name: "test".into(),
            source_pane: "T1".into(),
        };

        session.prompt(request("malformed json")).unwrap();
        let first = drain_turn(&session).await;
        assert!(
            first.iter().any(|event| matches!(
                &event.event,
                AiEvent::Error { message } if message.starts_with("invalid omp RPC frame:")
            )),
            "malformed frame must fail the turn: {first:?}"
        );

        session.prompt(request("malformed chunk")).unwrap();
        let second = drain_turn(&session).await;
        assert!(
            second.iter().any(|event| matches!(
                &event.event,
                AiEvent::Error { message } if message.contains("rpc_chunk")
            )),
            "malformed chunk must fail the turn: {second:?}"
        );

        session.prompt(request("healthy")).unwrap();
        let third = drain_turn(&session).await;
        assert!(
            third
                .iter()
                .any(|event| matches!(event.event, AiEvent::Done { .. })),
            "a protocol error must retire the child, not poison later turns: {third:?}"
        );

        let pids = std::fs::read_to_string(format!("{}.pids", script.path().display()))
            .expect("the stub recorded its child pids");
        let unique: std::collections::BTreeSet<&str> = pids.lines().collect();
        assert_eq!(
            unique.len(),
            3,
            "each protocol error must be followed by a fresh child: {pids:?}"
        );

        session.close();
        // SAFETY: the paired override is removed under the same lock.
        unsafe { std::env::remove_var("GPTY_OMP") };
    }

    /// Once any response frame arrived, retrying could execute a partially
    /// served prompt twice. EOF at that point is terminal, not child-gone.
    #[cfg(unix)]
    #[tokio::test]
    async fn omp_session_does_not_replay_a_partial_response() {
        let _guard = OMP_ENV_LOCK.lock().await;
        use crate::registry::AiSession;
        use crate::types::{SessionOpenRequest, SessionPromptRequest};
        use std::os::unix::fs::PermissionsExt;

        let script = TempScript::write(
            "omp_partial_response.sh",
            b"#!/bin/sh\n\
              echo '{\"type\":\"ready\"}'\n\
              while IFS= read -r line; do\n\
                case \"$line\" in\n\
                  *'\"negotiate_protocol\"'*)\n\
                    id=$(printf '%s' \"$line\" | sed -n 's/.*\"id\":\"\\([^\"]*\\)\".*/\\1/p')\n\
                    printf '{\"type\":\"response\",\"id\":\"%s\",\"command\":\"negotiate_protocol\",\"success\":true}\\n' \"$id\"\n\
                    ;;\n\
                  *'\"prompt\"'*)\n\
                    if [ ! -e \"$0.answered\" ]; then\n\
                      : > \"$0.answered\"\n\
                      echo '{\"type\":\"agent_start\"}'\n\
                      exec 1>&-\n\
                      exit 0\n\
                    fi\n\
                    echo '{\"type\":\"agent_end\"}'\n\
                    exit 0\n\
                    ;;\n\
                esac\n\
              done\n",
        );
        std::fs::set_permissions(script.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        // SAFETY: OMP_ENV_LOCK serializes every test that reads this override.
        unsafe { std::env::set_var("GPTY_OMP", script.path()) };

        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Omp,
                ..Default::default()
            },
        )
        .unwrap();
        session
            .prompt(SessionPromptRequest {
                capture: "partial".into(),
                concept_name: "test".into(),
                source_pane: "T1".into(),
            })
            .unwrap();
        let events = drain_turn(&session).await;
        assert!(
            events.iter().any(|event| matches!(
                &event.event,
                AiEvent::Error { message } if message == "omp stdout closed early"
            )),
            "partial response must fail rather than replay: {events:?}"
        );
        assert!(
            !events
                .iter()
                .any(|event| matches!(event.event, AiEvent::Done { .. })),
            "partial response was replayed into another child: {events:?}"
        );
        session.close();
        // SAFETY: the paired override is removed under the same lock.
        unsafe { std::env::remove_var("GPTY_OMP") };
    }

    /// A start-up failure must say what the child said. The line itself is a
    /// `debug` log (it is program output), so the message the Inspector pane
    /// shows is the one place a user can tell a missing model from a broken
    /// install - and it is sanitized, because the child renders its errors
    /// with escape codes.
    #[cfg(unix)]
    #[tokio::test]
    async fn omp_start_failure_carries_the_child_stderr() {
        let _guard = OMP_ENV_LOCK.lock().await;
        use crate::registry::AiSession;
        use crate::types::{SessionOpenRequest, SessionPromptRequest};
        use std::os::unix::fs::PermissionsExt;

        let script = TempScript::write(
            "omp_start_failure.sh",
            b"#!/bin/sh\n\
              printf '%b\\n' '\\0033[31moom: no model configured\\0033[0m' >&2\n\
              exit 2\n",
        );
        std::fs::set_permissions(script.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        // SAFETY: edition 2024 makes environment mutation unsafe because it can
        // race another thread; this test holds OMP_ENV_LOCK, which every test
        // that reads GPTY_OMP takes, so nothing else observes the change.
        unsafe { std::env::set_var("GPTY_OMP", script.path()) };

        // The session spawns its child on the first prompt, so the failure
        // arrives as that turn's error event rather than from `open`.
        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Omp,
                ..Default::default()
            },
        )
        .unwrap();
        session
            .prompt(SessionPromptRequest {
                capture: "x".into(),
                concept_name: "test".into(),
                source_pane: "T1".into(),
            })
            .unwrap();
        let events = drain_turn(&session).await;
        // SAFETY: the paired set_var above ran under OMP_ENV_LOCK, which this
        // test still holds; the environment is not read by another thread.
        unsafe { std::env::remove_var("GPTY_OMP") };

        let message = events
            .iter()
            .find_map(|e| match &e.event {
                AiEvent::Error { message } => Some(message.clone()),
                _ => None,
            })
            .unwrap_or_else(|| panic!("a child that never says ready must error: {events:?}"));
        assert!(
            message.contains("oom: no model configured"),
            "the child's own account must ride the error: {message}"
        );
        assert!(
            !message.contains('\u{1b}') && !message.contains("0033"),
            "the escape sequence must be stripped: {message}"
        );
        session.close();
    }

    /// A child that rejects protocolVersion 2 answers the handshake with a
    /// `response` carrying `success: false`. That rejection must fail start-up
    /// (with the child's stderr attached) instead of being swallowed by the
    /// prompt loop and surfacing later as an opaque timeout.
    #[cfg(unix)]
    #[tokio::test]
    async fn omp_handshake_rejects_failed_negotiation() {
        let _guard = OMP_ENV_LOCK.lock().await;
        use crate::registry::AiSession;
        use crate::types::{SessionOpenRequest, SessionPromptRequest};
        use std::os::unix::fs::PermissionsExt;

        let script = TempScript::write(
            "omp_reject_protocol.sh",
            b"#!/bin/sh\n\
              echo '{\"type\":\"ready\"}'\n\
              while IFS= read -r line; do\n\
                case \"$line\" in\n\
                  *'\"negotiate_protocol\"'*)\n\
                    id=$(printf '%s' \"$line\" | sed -n 's/.*\"id\":\"\\([^\"]*\\)\".*/\\1/p')\n\
                    echo 'omp: protocolVersion 2 unsupported' >&2\n\
                    printf '{\"type\":\"response\",\"id\":\"%s\",\"command\":\"negotiate_protocol\",\"success\":false,\"error\":\"unsupported protocolVersion 2\"}\\n' \"$id\"\n\
                    ;;\n\
                esac\n\
              done\n",
        );
        std::fs::set_permissions(script.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        // SAFETY: OMP_ENV_LOCK serializes every test that reads this override.
        unsafe { std::env::set_var("GPTY_OMP", script.path()) };

        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Omp,
                ..Default::default()
            },
        )
        .unwrap();
        session
            .prompt(SessionPromptRequest {
                capture: "x".into(),
                concept_name: "test".into(),
                source_pane: "T1".into(),
            })
            .unwrap();
        let events = drain_turn(&session).await;
        // SAFETY: the paired set_var above ran under OMP_ENV_LOCK, which this
        // test still holds; the environment is not read by another thread.
        unsafe { std::env::remove_var("GPTY_OMP") };

        let message = events
            .iter()
            .find_map(|e| match &e.event {
                AiEvent::Error { message } => Some(message.clone()),
                _ => None,
            })
            .unwrap_or_else(|| panic!("a rejected handshake must error: {events:?}"));
        assert!(
            message.contains("omp protocol negotiation failed: unsupported protocolVersion 2"),
            "the child's rejection must fail the handshake: {message}"
        );
        assert!(
            message.contains("omp: protocolVersion 2 unsupported"),
            "the child's own account must ride the handshake failure: {message}"
        );
        assert!(
            !message.contains("omp prompt timed out"),
            "a protocol mismatch must not wait for the prompt timeout: {message}"
        );
        session.close();
    }

    /// A child that stops draining stdin fills the pipe buffer: the prompt
    /// write must be cancellable and promptly kill the child (a partial JSON
    /// line would corrupt the next turn), leaving the session able to serve
    /// the next prompt on a fresh child.
    #[cfg(unix)]
    #[tokio::test]
    async fn omp_prompt_write_is_bounded_and_cancellable() {
        let _guard = OMP_ENV_LOCK.lock().await;
        use crate::registry::AiSession;
        use crate::types::{SessionOpenRequest, SessionPromptRequest};
        use std::os::unix::fs::PermissionsExt;

        // First invocation stops reading stdin after the handshake, so a
        // prompt larger than the pipe buffer blocks the write; the second
        // answers normally.
        let script = TempScript::write(
            "omp_blocks_stdin.sh",
            b"#!/bin/sh\n\
              echo '{\"type\":\"ready\"}'\n\
              if [ -e \"$0.blocked\" ]; then\n\
                while IFS= read -r line; do\n\
                  case \"$line\" in\n\
                    *'\"negotiate_protocol\"'*)\n\
                      id=$(printf '%s' \"$line\" | sed -n 's/.*\"id\":\"\\([^\"]*\\)\".*/\\1/p')\n\
                      printf '{\"type\":\"response\",\"id\":\"%s\",\"command\":\"negotiate_protocol\",\"success\":true}\\n' \"$id\"\n\
                      ;;\n\
                    *'\"prompt\"'*) echo '{\"type\":\"agent_end\"}'; exit 0 ;;\n\
                  esac\n\
                done\n\
              fi\n\
              : > \"$0.blocked\"\n\
              while IFS= read -r line; do\n\
                case \"$line\" in\n\
                  *'\"negotiate_protocol\"'*)\n\
                    id=$(printf '%s' \"$line\" | sed -n 's/.*\"id\":\"\\([^\"]*\\)\".*/\\1/p')\n\
                    printf '{\"type\":\"response\",\"id\":\"%s\",\"command\":\"negotiate_protocol\",\"success\":true}\\n' \"$id\"\n\
                    ;;\n\
                esac\n\
                break\n\
              done\n\
              exec sleep 30\n",
        );
        std::fs::set_permissions(script.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        // SAFETY: OMP_ENV_LOCK serializes every test that reads this override.
        unsafe { std::env::set_var("GPTY_OMP", script.path()) };

        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Omp,
                ..Default::default()
            },
        )
        .unwrap();

        // Quotes double under JSON encoding, so the line is ~128 KiB - past
        // the 64 KiB pipe buffer while inside MAX_CAPTURE_BYTES.
        session
            .prompt(SessionPromptRequest {
                capture: "\"".repeat(crate::types::MAX_CAPTURE_BYTES),
                concept_name: "test".into(),
                source_pane: "T1".into(),
            })
            .unwrap();
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        let started = std::time::Instant::now();
        assert!(
            session.cancel(),
            "a blocked prompt turn must be cancellable"
        );
        let events = drain_turn(&session).await;
        assert!(
            started.elapsed() < std::time::Duration::from_secs(2),
            "cancel must not wait for the blocked write: {:?}",
            started.elapsed()
        );
        assert!(
            events
                .iter()
                .any(|event| matches!(event.event, AiEvent::Cancelled)),
            "cancel on a blocked prompt write must emit Cancelled: {events:?}"
        );

        session
            .prompt(SessionPromptRequest {
                capture: "next".into(),
                concept_name: "test".into(),
                source_pane: "T1".into(),
            })
            .unwrap();
        let next = drain_turn(&session).await;
        assert!(
            next.iter()
                .any(|event| matches!(event.event, AiEvent::Done { .. })),
            "the killed child must be replaced for the next prompt: {next:?}"
        );

        session.close();
        // SAFETY: the paired override is removed under the same lock.
        unsafe { std::env::remove_var("GPTY_OMP") };
    }

    /// Every stdin write goes through `write_bounded`: a child that never
    /// drains its stdin must not hold the writer past the deadline, and the
    /// partial line it leaves behind retires the child.
    #[cfg(unix)]
    #[tokio::test]
    async fn omp_write_bounded_times_out_and_retires_child() {
        let mut child = tokio::process::Command::new("sleep")
            .arg("30")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .kill_on_drop(true)
            .spawn()
            .unwrap();
        let stdin = child.stdin.take().unwrap();
        let stdout = child.stdout.take().unwrap();
        let stderr = child.stderr.take().unwrap();
        let stderr_tail = Arc::new(StderrTail::new());
        let stderr_task = spawn_drain(stderr, "omp", Arc::clone(&stderr_tail));
        let mut process = OmpProcess {
            child,
            stdin,
            stdout: BufReader::new(stdout),
            decoder: RpcFrameDecoder::default(),
            stderr_task,
            stderr_tail,
            dead: false,
        };

        // Past the 64 KiB pipe buffer on every Unix platform, so a child that
        // never reads leaves write_all blocked.
        let started = std::time::Instant::now();
        let outcome = process
            .write_bounded(
                json!({"type": "prompt", "message": "x".repeat(128 * 1024)}),
                tokio::time::Instant::now() + Duration::from_millis(100),
                None,
            )
            .await;
        assert!(matches!(outcome, WriteOutcome::TimedOut));
        assert!(
            started.elapsed() < Duration::from_secs(2),
            "the write must be bounded: {:?}",
            started.elapsed()
        );
        assert!(process.dead, "a partial write must retire the child");
    }

    /// The window between "the child answered" and "the child is gone" is real:
    /// an exiting process closes its pipes before it becomes reapable, so the
    /// liveness probe sees a live child and the next write gets EPIPE. That
    /// turn must be served by a fresh child, not failed — the deterministic
    /// reproduction keeps the child alive with its pipes closed.
    #[cfg(unix)]
    #[tokio::test]
    async fn omp_session_survives_a_child_that_closed_its_pipes() {
        let _guard = OMP_ENV_LOCK.lock().await;
        use crate::registry::AiSession;
        use crate::types::{SessionOpenRequest, SessionPromptRequest};
        use std::os::unix::fs::PermissionsExt;

        let script = TempScript::write(
            "omp_pipes.sh",
            b"#!/bin/sh\n\
              echo '{\"type\":\"ready\"}'\n\
              while IFS= read -r line; do\n\
                case \"$line\" in\n\
                  *'\"negotiate_protocol\"'*)\n\
                    id=$(printf '%s' \"$line\" | sed -n 's/.*\"id\":\"\\([^\"]*\\)\".*/\\1/p')\n\
                    printf '{\"type\":\"response\",\"id\":\"%s\",\"command\":\"negotiate_protocol\",\"success\":true}\\n' \"$id\"\n\
                    ;;\n\
                  *'\"prompt\"'*)\n\
                    echo '{\"type\":\"agent_end\"}'\n\
                    exec 0<&- 1>&-\n\
                    exec sleep 30\n\
                    ;;\n\
                esac\n\
              done\n",
        );
        std::fs::set_permissions(script.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        // SAFETY: edition 2024 makes environment mutation unsafe because it can
        // race another thread; this test holds OMP_ENV_LOCK, which every test
        // that reads GPTY_OMP takes, so nothing else observes the change.
        unsafe { std::env::set_var("GPTY_OMP", script.path()) };

        let session = AiSession::open(
            &tokio::runtime::Handle::current(),
            SessionOpenRequest {
                backend: BackendKind::Omp,
                ..Default::default()
            },
        )
        .unwrap();
        let request = |text: &str| SessionPromptRequest {
            capture: text.into(),
            concept_name: "test".into(),
            source_pane: "T1".into(),
        };

        session.prompt(request("first")).unwrap();
        let first = drain_turn(&session).await;
        assert!(
            first
                .iter()
                .any(|e| matches!(e.event, AiEvent::Done { .. })),
            "first turn must answer: {first:?}"
        );

        session.prompt(request("second")).unwrap();
        let second = drain_turn(&session).await;
        assert!(
            second
                .iter()
                .any(|e| matches!(e.event, AiEvent::Done { .. })),
            "a turn whose prompt hit a closed pipe must be re-served: {second:?}"
        );

        session.close();
        // SAFETY: the paired set_var above ran under OMP_ENV_LOCK, which this
        // test still holds; the environment is not read by another thread.
        unsafe { std::env::remove_var("GPTY_OMP") };
    }
}
