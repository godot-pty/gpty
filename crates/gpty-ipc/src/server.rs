//! JSON-RPC over IPC server.
//!
//! Binds a platform socket and accepts connections in a loop.
//! Each connection reads one newline-delimited JSON-RPC request,
//! dispatches to a registered handler, and writes back the response.

use std::collections::HashMap;
use std::future::Future;
use std::io;
use std::pin::Pin;
use std::sync::Arc;

use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};

use crate::protocol;
use crate::protocol::{JsonRpcError, Request};

/// Maximum request line length in bytes; oversize requests get an error.
const MAX_REQUEST_LEN: usize = 64 * 1024; // 64 KiB
/// Maximum in-flight connections; excess connections are dropped.
const MAX_CONNECTIONS: usize = 16;
/// Deadline for the I/O phases of one connection: reading the request line
/// and writing the response. A slow or stalled client cannot hold a slot
/// forever. It deliberately does **not** bound the handler — see
/// [`DEFAULT_DISPATCH_TIMEOUT`].
const IO_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(30);
/// The dispatch budget for a handler that does not declare its own.
///
/// This is a backstop, not the normal deadline. A handler whose answer is
/// deliberately held (`paneWait`, `pluginInstall`) declares a budget that
/// outlives its own fallback via [`IpcServer::register_with_timeout`], so the
/// fallback answers a clean JSON-RPC error first and this only frees the
/// connection when the handler is wedged. It also covers the slowest ordinary
/// handler: the GUI's native `vaultSearch` may re-index a vault before it
/// queries, and its client waits 25 s.
pub const DEFAULT_DISPATCH_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(30);
/// How long the bind-time probe waits for a connect to an existing socket.
///
/// A listening Unix socket accepts immediately; this only matters when its
/// backlog is saturated, and the outcome then is `Unknown` — which fails
/// closed rather than replacing a path that may belong to a running server.
#[cfg(unix)]
const SOCKET_PROBE_TIMEOUT: std::time::Duration = std::time::Duration::from_millis(500);

/// Retry interval for a failed accept in either platform's accept loop.
#[cfg(any(unix, windows))]
const ACCEPT_RETRY_INTERVAL: std::time::Duration = std::time::Duration::from_millis(100);

/// Consecutive fatal accept failures allowed before the loop gives up instead
/// of spinning.
///
/// ~5 s at [`ACCEPT_RETRY_INTERVAL`]: long enough for a genuinely transient
/// failure to clear, short enough that a persistently broken listener (on
/// Windows, a pipe name owned by another process) stops the loop instead of
/// burning a core and flooding the log. On Windows it bounds startup creates
/// and accept-loop connects (resource exhaustion gets a larger bounded budget
/// on both, see `RESOURCE_EXHAUSTION_CAP_ATTEMPTS`); on Unix it bounds
/// consecutive fatal `accept()` errors after bind. Resource exhaustion
/// (`EMFILE`/`ENFILE`/`ENOMEM`/`ENOBUFS`) and
/// per-connection errors (`ECONNABORTED`, `EINTR`, `EAGAIN`) are retried
/// without counting on Unix: they say nothing about whether the already-bound
/// listener itself is usable, and letting them run out the cap would close the
/// whole GUI over a temporary fd shortage.
#[cfg(any(unix, windows))]
const ACCEPT_FAILURE_ATTEMPTS: u32 = 50;

/// Multiplier on [`ACCEPT_FAILURE_ATTEMPTS`] for the resource-exhaustion retry
/// budget shared by the Windows startup create path and the pipe connect path.
#[cfg(any(windows, test))]
const RESOURCE_EXHAUSTION_CAP_MULTIPLIER: u32 = 60;

/// Retry budget in attempts when resource exhaustion is latched: the single
/// definition behind [`failure_exceeds_cap`].
#[cfg(any(windows, test))]
const RESOURCE_EXHAUSTION_CAP_ATTEMPTS: u32 =
    ACCEPT_FAILURE_ATTEMPTS * RESOURCE_EXHAUSTION_CAP_MULTIPLIER;

/// Whether a Windows retry loop (startup create or pipe connect) has failed
/// enough times in a row to give up.
///
/// Both Windows paths share one budget, and the connect path shares
/// [`ACCEPT_FAILURE_ATTEMPTS`] and [`ACCEPT_RETRY_INTERVAL`] with the Unix
/// fatal accept loop. Ordinary failures stop at [`ACCEPT_FAILURE_ATTEMPTS`];
/// once resource exhaustion is latched the cap is
/// [`RESOURCE_EXHAUSTION_CAP_ATTEMPTS`] (about five minutes at
/// [`ACCEPT_RETRY_INTERVAL`] instead of about five seconds), still bounded so
/// a persistently broken pipe or a permanently starved start stops the loop
/// instead of leaving a window with no working control surface alive forever.
/// `resource_exhaustion` is latched across attempts by
/// [`record_startup_failure`] or [`ConnectBackoff::failed`], so one later
/// unrelated error cannot trip the shorter cap and discard the longer budget.
/// Per-connection churn ([`pipe_connect_is_transient`]) never counts toward
/// this cap on connect.
#[cfg(any(windows, test))]
fn failure_exceeds_cap(failures: u32, resource_exhaustion: bool) -> bool {
    let cap = if resource_exhaustion {
        RESOURCE_EXHAUSTION_CAP_ATTEMPTS
    } else {
        ACCEPT_FAILURE_ATTEMPTS
    };
    failures > cap
}

/// Record one failed Windows startup create, latching resource exhaustion once
/// any attempt has been classified as such.
#[cfg(any(windows, test))]
fn record_startup_failure(
    failures: &mut u32,
    resource_exhaustion: &mut bool,
    this_is_resource_exhaustion: bool,
) {
    *failures = failures.saturating_add(1);
    *resource_exhaustion |= this_is_resource_exhaustion;
}

/// First-failure-plus-periodic logging for a retry loop that keeps running.
///
/// At [`ACCEPT_RETRY_INTERVAL`] one reminder per 100 retries is a line every
/// ~10 s: a persistent failure stays visible without flooding the log, which
/// the capped fatal paths already avoid. A loop bounded at
/// [`ACCEPT_FAILURE_ATTEMPTS`] uses the capped cadence, which falls below
/// that cap so failures 2..=50 are not silent; a loop that starts bounded
/// that way and then keeps running switches with
/// [`Self::use_steady_cadence`]. Reset on success with [`Self::reset`].
#[cfg(any(unix, windows))]
struct FailureLogGate {
    failures: u32,
    log_every: u32,
}

#[cfg(any(unix, windows))]
impl FailureLogGate {
    /// Cadence for a retry loop that keeps running indefinitely.
    const LOG_EVERY: u32 = 100;
    /// Cadence for a loop bounded at [`ACCEPT_FAILURE_ATTEMPTS`]: the first
    /// failure and every tenth retry, so a 50-attempt run still logs reminders
    /// before it gives up.
    #[cfg(any(windows, test))]
    const CAPPED_LOG_EVERY: u32 = 10;

    fn new() -> Self {
        Self::with_cadence(Self::LOG_EVERY)
    }

    #[cfg(any(windows, test))]
    fn capped() -> Self {
        Self::with_cadence(Self::CAPPED_LOG_EVERY)
    }

    /// Use the steady ~10 s cadence for a loop that is no longer bounded at
    /// [`ACCEPT_FAILURE_ATTEMPTS`].
    ///
    /// The capped cadence only fits a run that gives up at that cap (~5 s): a
    /// loop that keeps retrying, or that has a much larger budget, would
    /// otherwise log one line per second for its whole life.
    #[cfg(any(windows, test))]
    fn use_steady_cadence(&mut self) {
        self.log_every = Self::LOG_EVERY;
    }

    fn with_cadence(log_every: u32) -> Self {
        debug_assert!(log_every > 0);
        Self {
            failures: 0,
            log_every,
        }
    }

    /// Record a failure; true when this one should be logged.
    fn record(&mut self) -> bool {
        self.failures = self.failures.saturating_add(1);
        self.failures == 1 || self.failures.is_multiple_of(self.log_every)
    }

    fn reset(&mut self) {
        self.failures = 0;
    }
}

/// True when an `accept()` error leaves the listener itself usable.
///
/// Resource exhaustion and per-connection failures clear on their own; the
/// accept loop must keep retrying those rather than propagating an error that
/// the control surface treats as "the listener is dead". Only errors that
/// describe the listening socket (`EBADF`, `EINVAL`, `ENOTSOCK`) count toward
/// [`ACCEPT_FAILURE_ATTEMPTS`].
#[cfg(unix)]
fn accept_error_is_transient(error: &io::Error) -> bool {
    let Some(code) = error.raw_os_error() else {
        return false;
    };
    let transient = [
        libc::EMFILE,
        libc::ENFILE,
        libc::ENOMEM,
        libc::ENOBUFS,
        libc::ECONNABORTED,
        libc::EINTR,
        libc::EAGAIN,
        libc::EWOULDBLOCK,
    ];
    transient.contains(&code)
}

/// Consecutive-failure state for the Windows pipe connect loop.
///
/// A fatal failed connect sleeps [`ACCEPT_RETRY_INTERVAL`] before retrying
/// and gives up once more than [`ACCEPT_FAILURE_ATTEMPTS`] happen in a row; a
/// successful connect resets the count. Transient per-connection errors retry
/// with the same delay but never touch the count, and their log line is gated
/// by a steady [`FailureLogGate`] so a persistent connect/close churn cannot
/// flood the log. Resource exhaustion counts toward [`failure_exceeds_cap`]'s
/// larger but still bounded budget with `resource_exhaustion` latched across
/// attempts, mirroring the Windows startup create path.
#[cfg(any(windows, test))]
struct ConnectBackoff {
    fatal_log: FailureLogGate,
    transient_log: FailureLogGate,
    resource_exhaustion: bool,
}

#[cfg(any(windows, test))]
impl ConnectBackoff {
    fn new() -> Self {
        Self {
            fatal_log: FailureLogGate::capped(),
            transient_log: FailureLogGate::new(),
            resource_exhaustion: false,
        }
    }

    fn connected(&mut self) {
        self.fatal_log = FailureLogGate::capped();
        self.transient_log.reset();
        self.resource_exhaustion = false;
    }

    /// Record a failed connect: `Err` once the cap is passed, otherwise the
    /// delay the loop must sleep before retrying.
    fn failed(
        &mut self,
        error: io::Error,
        socket_path: &str,
    ) -> Result<std::time::Duration, io::Error> {
        // Classify resource exhaustion by its raw Windows code before the
        // kind-based transient check: on a non-Windows test host those raw
        // codes collide with Unix errno values (4 is EINTR).
        let resource_exhaustion = pipe_error_is_resource_exhaustion(&error);
        if !resource_exhaustion && pipe_connect_is_transient(&error) {
            if self.transient_log.record() {
                log::warn!(
                    "IPC pipe connect transient error on {socket_path}: {error} (retrying in {ACCEPT_RETRY_INTERVAL:?}; {} in a row)",
                    self.transient_log.failures
                );
            }
            return Ok(ACCEPT_RETRY_INTERVAL);
        }
        if resource_exhaustion && !self.resource_exhaustion {
            // The resource-exhaustion budget outlives the ACCEPT_FAILURE_ATTEMPTS
            // cap the capped cadence is sized for; steady reminders keep the log
            // at ~10 s.
            self.resource_exhaustion = true;
            self.fatal_log.use_steady_cadence();
        }
        if self.fatal_log.record() {
            log::error!(
                "IPC pipe connect error: {error} ({} in a row)",
                self.fatal_log.failures
            );
        }
        if failure_exceeds_cap(self.fatal_log.failures, self.resource_exhaustion) {
            let reason = if self.resource_exhaustion {
                format!(
                    "IPC pipe connect failed {} times in a row on {socket_path}: {error}; the system may be out of resources",
                    self.fatal_log.failures
                )
            } else {
                format!(
                    "IPC pipe connect failed {} times in a row on {socket_path}: {error}",
                    self.fatal_log.failures
                )
            };
            return Err(io::Error::new(error.kind(), reason));
        }
        Ok(ACCEPT_RETRY_INTERVAL)
    }
}

/// True when a Windows pipe connect failed for a reason that does not say the
/// listener is unusable.
///
/// A client that connects and closes before `ConnectNamedPipe` completes
/// yields `ERROR_NO_DATA` (232), which std maps to `BrokenPipe`; a cancelled
/// or aborted handshake surfaces as `Interrupted` / `ConnectionAborted`. Each
/// of these belongs to one connection, not the listener — counting them lets
/// 51 connect/close churns on fresh pipe instances close the whole GUI, the
/// same hazard the Unix accept loop exempts. Resource exhaustion is not
/// per-connection noise: [`ConnectBackoff`] retries it with the larger budget
/// of [`failure_exceeds_cap`] instead of the ~5 s fatal connect cap.
#[cfg(any(windows, test))]
fn pipe_connect_is_transient(error: &io::Error) -> bool {
    matches!(
        error.kind(),
        io::ErrorKind::BrokenPipe | io::ErrorKind::ConnectionAborted | io::ErrorKind::Interrupted
    ) || matches!(error.raw_os_error(), Some(232) | Some(233))
}

/// Consecutive-failure state for the Unix accept loop.
///
/// A fatal failed `accept()` sleeps [`ACCEPT_RETRY_INTERVAL`] before retrying
/// and gives up once more than [`ACCEPT_FAILURE_ATTEMPTS`] happen in a row; a
/// successful accept resets the count. Transient errors retry with the same
/// delay but never touch the count, and their log line is gated by
/// [`FailureLogGate`] so a persistent shortage cannot flood the log.
#[cfg(unix)]
struct AcceptBackoff {
    consecutive_failures: u32,
    transient_log: FailureLogGate,
}

#[cfg(unix)]
impl AcceptBackoff {
    fn new() -> Self {
        Self {
            consecutive_failures: 0,
            transient_log: FailureLogGate::new(),
        }
    }

    fn accepted(&mut self) {
        self.consecutive_failures = 0;
        self.transient_log.reset();
    }

    /// Record a failed accept: `Err` once the cap is passed, otherwise the
    /// delay the loop must sleep before retrying.
    fn failed(
        &mut self,
        error: io::Error,
        socket_path: &str,
    ) -> Result<std::time::Duration, io::Error> {
        if accept_error_is_transient(&error) {
            if self.transient_log.record() {
                log::warn!(
                    "IPC accept transient error on {socket_path}: {error} (retrying in {ACCEPT_RETRY_INTERVAL:?}; {} in a row)",
                    self.transient_log.failures
                );
            }
            return Ok(ACCEPT_RETRY_INTERVAL);
        }
        self.consecutive_failures += 1;
        if self.consecutive_failures > ACCEPT_FAILURE_ATTEMPTS {
            return Err(io::Error::new(
                error.kind(),
                format!(
                    "IPC accept failed {} times in a row on {socket_path}: {error}",
                    self.consecutive_failures
                ),
            ));
        }
        log::error!(
            "IPC accept error on {socket_path}: {error} (consecutive failure {}/{ACCEPT_FAILURE_ATTEMPTS})",
            self.consecutive_failures
        );
        Ok(ACCEPT_RETRY_INTERVAL)
    }
}

/// A boxed, cloneable async handler function.
///
/// Receives the parsed `params` value (or `Value::Null` when absent)
/// and returns either a result value or a JSON-RPC error.
pub type HandlerFn = Arc<
    dyn Fn(
            serde_json::Value,
        ) -> Pin<Box<dyn Future<Output = Result<serde_json::Value, JsonRpcError>> + Send>>
        + Send
        + Sync,
>;

/// A registered handler and how long the server waits for it.
#[derive(Clone)]
struct RegisteredHandler {
    handler: HandlerFn,
    /// The server-side backstop. A handler that holds its answer sets its own
    /// (shorter) internal deadline and answers a JSON-RPC error there; this
    /// value only stops a wedged handler from holding a connection slot.
    timeout: std::time::Duration,
}

/// The IPC server — binds a socket and dispatches JSON-RPC requests.
pub struct IpcServer {
    handlers: HashMap<String, RegisteredHandler>,
    socket_path: String,
    /// Optional shared secret; when set, requests must carry a matching gpty_secret.
    secret: Option<String>,
    /// Windows: whether a pipe instance has ever been created for this
    /// endpoint.
    ///
    /// `FILE_FLAG_FIRST_PIPE_INSTANCE` fails when any instance of the name
    /// exists, which is the only thing that stops another process from owning
    /// it — but it must be set exactly once per name: on every create it would
    /// fail against our own previous instance and the accept loop would never
    /// run. The scope therefore has to be the endpoint, not the process: one
    /// process runs two servers (control and event) under different names, and
    /// a process-global flag let whichever created first consume the claim, so
    /// the second one created a pipe on a name another instance already owned
    /// — silently, because Windows allows several instances of a name.
    ///
    /// The flag records a *successful* create, not an attempt: consuming it
    /// before the create means a transient failure leaves every later attempt
    /// non-first, so a racing process can own the name and the restarted GUI
    /// attaches to it instead of refusing.
    #[cfg(any(windows, test))]
    any_instance_created: std::sync::atomic::AtomicBool,
}

impl IpcServer {
    /// Create a new server that will bind to `socket_path`.
    pub fn new(socket_path: impl Into<String>) -> Self {
        Self {
            handlers: HashMap::new(),
            socket_path: socket_path.into(),
            secret: None,
            #[cfg(any(windows, test))]
            any_instance_created: std::sync::atomic::AtomicBool::new(false),
        }
    }

    /// Run one create attempt, spending the first-instance claim only when it
    /// succeeds.
    ///
    /// `first_pipe_instance(true)` makes the create fail when the name already
    /// has an owner; a failed attempt created nothing, so the next attempt must
    /// still claim it. Both halves of that invariant live here so a test can
    /// drive the sequence without a pipe.
    #[cfg(any(windows, test))]
    fn create_with<T, F>(&self, create: F) -> io::Result<T>
    where
        F: FnOnce(bool) -> io::Result<T>,
    {
        use std::sync::atomic::Ordering;
        let first = !self.any_instance_created.load(Ordering::SeqCst);
        let value = create(first)?;
        self.any_instance_created.store(true, Ordering::SeqCst);
        Ok(value)
    }

    /// Require clients to present this shared secret (GPTY_SECRET).
    pub fn set_secret(&mut self, secret: String) {
        self.secret = Some(secret);
    }

    /// Register a handler for a named JSON-RPC method.
    ///
    /// It dispatches under [`DEFAULT_DISPATCH_TIMEOUT`].
    pub fn register(&mut self, method: &str, handler: HandlerFn) {
        self.register_with_timeout(method, handler, DEFAULT_DISPATCH_TIMEOUT);
    }

    /// Register a handler with its own dispatch budget.
    ///
    /// The budget must **outlive** the handler's internal deadline: a method
    /// that holds its answer (a pane wait, a human-answered review dialog)
    /// should answer a JSON-RPC error at its own deadline, and this value is
    /// only the backstop that frees the connection when the handler is
    /// wedged. A budget shorter than the handler's own wait converts every
    /// held answer into a dropped connection, which is what a single
    /// connection-wide timeout used to do.
    pub fn register_with_timeout(
        &mut self,
        method: &str,
        handler: HandlerFn,
        timeout: std::time::Duration,
    ) {
        self.handlers
            .insert(method.to_string(), RegisteredHandler { handler, timeout });
    }

    /// Bind the socket and accept connections forever.
    ///
    /// Cleans up the socket file on Unix before binding.
    /// Never returns unless an unrecoverable I/O error occurs.
    pub async fn serve(&self) -> io::Result<()> {
        #[cfg(unix)]
        {
            // Clean up a stale socket from a previous run — but only one that
            // is ours, and only when nothing is listening on it. The /tmp
            // fallback path is predictable, so another user can plant
            // something there first; unlinking blindly would delete their file
            // (and hide the squat), and following a symlink would delete
            // whatever it points at. Anything else is left alone and the bind
            // below fails closed.
            use std::os::unix::fs::FileTypeExt;
            match std::fs::symlink_metadata(&self.socket_path) {
                Ok(meta) if !meta.file_type().is_socket() => {
                    return Err(io::Error::new(
                        io::ErrorKind::AlreadyExists,
                        format!(
                            "{} exists and is not a socket; refusing to replace it",
                            self.socket_path
                        ),
                    ));
                }
                Ok(meta) if !owned_by_current_uid(&meta) => {
                    return Err(io::Error::new(
                        io::ErrorKind::PermissionDenied,
                        format!(
                            "{} is a socket owned by another user; refusing to replace it",
                            self.socket_path
                        ),
                    ));
                }
                Ok(_) => match probe_socket(std::path::Path::new(&self.socket_path)).await {
                    // A leftover from a crash: replacing it is what makes a
                    // restart work.
                    SocketState::Stale | SocketState::Absent => {
                        let _ = std::fs::remove_file(&self.socket_path);
                    }
                    SocketState::Live => {
                        return Err(io::Error::new(
                            io::ErrorKind::AlreadyExists,
                            format!(
                                "another gpty instance is already listening on {}; refusing to \
                                 replace its socket",
                                self.socket_path
                            ),
                        ));
                    }
                    SocketState::Unknown => {
                        return Err(io::Error::new(
                            io::ErrorKind::AlreadyExists,
                            format!(
                                "{} did not answer a probe; refusing to replace a socket that may \
                                 belong to a running instance (remove it only if you are sure)",
                                self.socket_path
                            ),
                        ));
                    }
                },
                Err(_) => {}
            }

            let listener = tokio::net::UnixListener::bind(&self.socket_path)?;

            // Restrict the socket file to the owning user (default umask leaves 0755).
            {
                use std::os::unix::fs::PermissionsExt;
                std::fs::set_permissions(
                    &self.socket_path,
                    std::fs::Permissions::from_mode(0o600),
                )?;
            }
            log::info!("IPC server listening on {}", self.socket_path);

            let semaphore = Arc::new(tokio::sync::Semaphore::new(MAX_CONNECTIONS));
            let mut backoff = AcceptBackoff::new();
            loop {
                match listener.accept().await {
                    Ok((stream, _addr)) => {
                        backoff.accepted();
                        if !peer_uid_matches(&stream) {
                            log::warn!("IPC connection rejected: peer UID mismatch");
                            drop(stream);
                            continue;
                        }
                        let permit = match semaphore.clone().try_acquire_owned() {
                            Ok(p) => p,
                            Err(_) => {
                                log::warn!("IPC connection rejected: connection limit reached");
                                drop(stream);
                                continue;
                            }
                        };
                        let handlers = self.handlers.clone();
                        let secret = self.secret.clone();
                        tokio::spawn(async move {
                            let _permit = permit;
                            // No deadline around the whole connection: the
                            // handler's own budget is chosen per method, and
                            // a held answer must outlive the old 30 s cap.
                            if let Err(e) =
                                handle_connection(stream, &handlers, secret.as_deref()).await
                            {
                                log::warn!("IPC connection error: {e}");
                            }
                        });
                    }
                    Err(e) => {
                        let delay = backoff.failed(e, &self.socket_path)?;
                        tokio::time::sleep(delay).await;
                    }
                }
            }
        }

        #[cfg(windows)]
        {
            log::info!("IPC server listening on {}", self.socket_path);

            // A pipe name owned by another process makes every create fail;
            // these bound that case so the caller refuses instead of looping.
            let mut startup_failures: u32 = 0;
            let mut startup_resource_exhaustion = false;
            let mut created_any = false;
            // Capped for the bounded startup run (`!created_any`): the create
            // path switches to the steady cadence once that bound no longer
            // applies.
            let mut create_log = FailureLogGate::capped();
            let mut connect_backoff = ConnectBackoff::new();
            let semaphore = Arc::new(tokio::sync::Semaphore::new(MAX_CONNECTIONS));
            loop {
                // A Windows named pipe instance serves exactly one client.
                // Create a fresh instance, wait for a client, then spawn its
                // handler and prepare the next instance. Multiple instances
                // of the same pipe name may coexist, so in-flight connections
                // do not block new ones.
                let server = match self.create_pipe_instance() {
                    Ok(s) => s,
                    Err(e) if pipe_name_is_taken(&e) => {
                        // The Unix branch refuses the same way. Without this,
                        // `first_pipe_instance` only *logged* the conflict, so
                        // a second GUI kept running with no control surface
                        // while the loop spun on the taken name.
                        return Err(io::Error::new(
                            io::ErrorKind::AlreadyExists,
                            format!(
                                "another gpty instance is already listening on {}; refusing to \
                                 replace its pipe",
                                self.socket_path
                            ),
                        ));
                    }
                    Err(e) => {
                        // The shape of "another instance owns the name" is not
                        // fully trustworthy across Windows versions (the
                        // documented answer is ERROR_ACCESS_DENIED, matched
                        // above), so a startup that can never create an
                        // instance gives up rather than spinning: a first
                        // instance creating a free name does not fail fifty
                        // times in a row, and a window with no control surface
                        // must not look alive. Resource exhaustion gets a
                        // longer (~5 min) but still bounded budget.
                        if !created_any {
                            record_startup_failure(
                                &mut startup_failures,
                                &mut startup_resource_exhaustion,
                                pipe_error_is_resource_exhaustion(&e),
                            );
                            if startup_resource_exhaustion {
                                // The resource-exhaustion budget outlives the
                                // ACCEPT_FAILURE_ATTEMPTS cap the capped cadence
                                // is sized for; steady reminders keep the log at
                                // ~10 s.
                                create_log.use_steady_cadence();
                            }
                            if failure_exceeds_cap(startup_failures, startup_resource_exhaustion) {
                                let (kind, reason) = if startup_resource_exhaustion {
                                    (
                                        e.kind(),
                                        format!(
                                            "could not create the pipe {} after \
                                             {startup_failures} attempts ({e}); the system may be \
                                             out of resources",
                                            self.socket_path
                                        ),
                                    )
                                } else {
                                    (
                                        io::ErrorKind::AlreadyExists,
                                        format!(
                                            "could not create the pipe {} after \
                                             {startup_failures} attempts ({e}); another gpty \
                                             instance may own it",
                                            self.socket_path
                                        ),
                                    )
                                };
                                return Err(io::Error::new(kind, reason));
                            }
                        }
                        if create_log.record() {
                            log::error!(
                                "IPC pipe create error: {e} (raw {:?}; {} in a row)",
                                e.raw_os_error(),
                                create_log.failures
                            );
                        }
                        tokio::time::sleep(ACCEPT_RETRY_INTERVAL).await;
                        continue;
                    }
                };
                created_any = true;
                // A create failure past the first success retries forever (no
                // startup cap), so the steady ~10 s cadence applies from here.
                create_log.use_steady_cadence();
                create_log.reset();
                if let Err(e) = server.connect().await {
                    let delay = connect_backoff.failed(e, &self.socket_path)?;
                    tokio::time::sleep(delay).await;
                    continue;
                }
                connect_backoff.connected();
                if !peer_uid_matches(&server) {
                    log::warn!("IPC connection rejected: peer user mismatch");
                    drop(server);
                    continue;
                }
                let permit = match semaphore.clone().try_acquire_owned() {
                    Ok(p) => p,
                    Err(_) => {
                        log::warn!("IPC connection rejected: connection limit reached");
                        drop(server);
                        continue;
                    }
                };
                let handlers = self.handlers.clone();
                let secret = self.secret.clone();
                tokio::spawn(async move {
                    let _permit = permit;
                    // The handler's budget is per method (see the Unix arm).
                    if let Err(e) = handle_connection(server, &handlers, secret.as_deref()).await {
                        log::warn!("IPC connection error: {e}");
                    }
                });
            }
        }

        #[cfg(not(any(unix, windows)))]
        {
            Err(io::Error::new(
                io::ErrorKind::Unsupported,
                "unsupported platform for IPC server",
            ))
        }
    }

    /// Bind the socket, retrying a single-instance refusal for up to `timeout`.
    ///
    /// GUI-190's restart handoff: a window relaunched with `--gpty-restart`
    /// starts while its predecessor is still finishing `_exit_tree` and its
    /// store writes, so the predecessor's live listener can refuse this bind
    /// for a moment. Only [`io::ErrorKind::AlreadyExists`] is retried - the one
    /// kind every single-instance refusal in [`IpcServer::serve`] returns; any
    /// other error is returned at once. Once the deadline passes the last
    /// refusal is returned unchanged, so a still-live predecessor still
    /// produces today's "already listening" sentence and the window closes
    /// rather than orphaning it.
    pub async fn serve_retrying(&self, timeout: std::time::Duration) -> io::Result<()> {
        let deadline = tokio::time::Instant::now() + timeout;
        loop {
            match self.serve().await {
                Ok(()) => return Ok(()),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {
                    if tokio::time::Instant::now() >= deadline {
                        return Err(error);
                    }
                    tokio::time::sleep(std::time::Duration::from_millis(100)).await;
                }
                Err(error) => return Err(error),
            }
        }
    }

    #[cfg(windows)]
    fn create_pipe_instance(&self) -> io::Result<tokio::net::windows::named_pipe::NamedPipeServer> {
        use tokio::net::windows::named_pipe;

        // Named pipes are network-reachable by default; this daemon is
        // local-only, so reject remote clients.
        self.create_with(|first| {
            named_pipe::ServerOptions::new()
                .reject_remote_clients(true)
                .first_pipe_instance(first)
                .create(&self.socket_path)
        })
    }
}

/// True when a named-pipe create failed because another process owns the name.
///
/// `FILE_FLAG_FIRST_PIPE_INSTANCE` answers `ERROR_ACCESS_DENIED` (5) when the
/// name already has an owner; every other failure is transient and the accept
/// loop retries. Matching on the raw code as well as the kind keeps this
/// correct if the mapping into `ErrorKind` ever changes.
#[cfg(windows)]
fn pipe_name_is_taken(error: &io::Error) -> bool {
    error.kind() == io::ErrorKind::PermissionDenied || error.raw_os_error() == Some(5)
}

/// True when a pipe create or connect failed for lack of OS resources rather
/// than a taken name or a dead listener.
///
/// `ERROR_TOO_MANY_OPEN_FILES` (4), `ERROR_NOT_ENOUGH_MEMORY` (8),
/// `ERROR_OUTOFMEMORY` (14), `ERROR_NO_SYSTEM_RESOURCES` (1450),
/// `ERROR_COMMITMENT_LIMIT` (1455) and `ERROR_NOT_ENOUGH_QUOTA` (1816) are
/// transient like the Unix accept-loop resource errors; on create and connect
/// they get the much larger but still bounded budget of
/// [`RESOURCE_EXHAUSTION_CAP_ATTEMPTS`] and report a resource error rather
/// than making a shortage look like another gpty instance owning the pipe or a
/// broken listener.
#[cfg(any(windows, test))]
fn pipe_error_is_resource_exhaustion(error: &io::Error) -> bool {
    let Some(code) = error.raw_os_error() else {
        return false;
    };
    let transient = [4, 8, 14, 1450, 1455, 1816];
    transient.contains(&code)
}

/// What an existing socket path says about a server behind it.
///
/// The distinction is the whole point: replacing a *stale* socket file (a crash
/// left it behind) is right, replacing a *live* one orphans the running server
/// — it keeps its listener on an unlinked inode while every client is
/// redirected to the newcomer. Measured before this existed: two `gpty-gui`
/// processes, two listeners on `/run/user/1000/gpty.sock`, the older one
/// unreachable, and a CLI command that had gone to the wrong workspace.
#[cfg(unix)]
#[derive(Debug, PartialEq, Eq)]
enum SocketState {
    /// Nothing at the path.
    Absent,
    /// A socket file with nothing listening behind it.
    Stale,
    /// A server accepted the connection: it must not be replaced.
    Live,
    /// The probe could not tell (a timeout, an unexpected error): fail closed.
    Unknown,
}

/// Probe an existing socket path by connecting to it.
///
/// Only a refused connection proves nothing is listening. A successful connect
/// means a server is there; a timeout or any other error means the path *may*
/// belong to one, which is enough to refuse the bind.
#[cfg(unix)]
async fn probe_socket(path: &std::path::Path) -> SocketState {
    match tokio::time::timeout(SOCKET_PROBE_TIMEOUT, tokio::net::UnixStream::connect(path)).await {
        Ok(Ok(_stream)) => SocketState::Live,
        Ok(Err(e)) if e.kind() == io::ErrorKind::ConnectionRefused => SocketState::Stale,
        Ok(Err(e)) if e.kind() == io::ErrorKind::NotFound => SocketState::Absent,
        Ok(Err(_)) | Err(_) => SocketState::Unknown,
    }
}

/// True when `meta` describes a file this process owns.
///
/// Used before replacing a stale socket on the shared-`/tmp` fallback path:
/// only the owner may unlink entries in a sticky directory, and a socket
/// someone else created is a squatted path, not a leftover from a crash.
#[cfg(unix)]
fn owned_by_current_uid(meta: &std::fs::Metadata) -> bool {
    use std::os::unix::fs::MetadataExt;
    // SAFETY: geteuid takes no arguments and cannot fail.
    meta.uid() == unsafe { libc::geteuid() }
}

/// True when the peer process runs as the same effective UID as the server.
/// Fails closed: any credential-lookup error rejects the connection.
#[cfg(any(target_os = "linux", target_os = "android"))]
fn peer_uid_matches(stream: &tokio::net::UnixStream) -> bool {
    match stream.peer_cred() {
        // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
        Ok(cred) => cred.uid() == unsafe { libc::geteuid() },
        Err(e) => {
            log::warn!("IPC peer credential lookup failed: {e}");
            false
        }
    }
}

/// macOS and the BSDs answer the same question through `getpeereid`.
#[cfg(any(
    target_os = "macos",
    target_os = "freebsd",
    target_os = "dragonfly",
    target_os = "netbsd",
    target_os = "openbsd",
))]
fn peer_uid_matches(stream: &tokio::net::UnixStream) -> bool {
    use std::os::fd::AsRawFd;
    let mut uid: libc::uid_t = u32::MAX;
    let mut gid: libc::gid_t = u32::MAX;
    let rc = unsafe { libc::getpeereid(stream.as_raw_fd(), &mut uid, &mut gid) };
    if rc != 0 {
        log::warn!("IPC peer credential lookup failed (getpeereid rc={rc})");
        return false;
    }
    uid == unsafe { libc::geteuid() }
}

/// illumos and Solaris hand the credentials over as an allocated `ucred`.
#[cfg(any(target_os = "solaris", target_os = "illumos"))]
fn peer_uid_matches(stream: &tokio::net::UnixStream) -> bool {
    use std::os::fd::AsRawFd;
    let mut cred: *mut libc::ucred_t = std::ptr::null_mut();
    // SAFETY: `cred` is a valid out-pointer; on success the kernel allocates a
    // ucred that `ucred_free` releases.
    let rc = unsafe { libc::getpeerucred(stream.as_raw_fd(), &mut cred) };
    if rc != 0 || cred.is_null() {
        log::warn!("IPC peer credential lookup failed (getpeerucred rc={rc})");
        return false;
    }
    // SAFETY: non-null and owned by this call until it is freed below.
    let uid = unsafe { libc::ucred_geteuid(cred) };
    unsafe { libc::ucred_free(cred) };
    uid == unsafe { libc::geteuid() }
}

/// Peer check for the named-pipe server: the client process is identified by
/// the id the pipe reports, and its token's user SID is compared with ours.
///
/// Windows has no `SO_PEERCRED`, and a named pipe's default ACL (owner,
/// SYSTEM, Administrators) is inherited rather than verified — so the check
/// has to be made here. Fails closed on every error, like the Unix paths.
#[cfg(windows)]
fn peer_uid_matches(server: &tokio::net::windows::named_pipe::NamedPipeServer) -> bool {
    use std::os::windows::io::AsRawHandle;
    win_peer::client_is_current_user(server.as_raw_handle().cast())
}

/// Remaining Unix platforms have no peer-credential API wired up here.
///
/// Accurate, not lazy: the socket's own mode (0600) and the owning-user check
/// on the path remain the gate, and SECURITY.md says so. Platforms that do
/// have an API — Linux, Android, macOS, the BSDs, illumos — are all covered
/// above.
#[cfg(all(
    unix,
    not(any(
        target_os = "linux",
        target_os = "android",
        target_os = "macos",
        target_os = "freebsd",
        target_os = "dragonfly",
        target_os = "netbsd",
        target_os = "openbsd",
        target_os = "solaris",
        target_os = "illumos",
    ))
))]
fn peer_uid_matches(_stream: &tokio::net::UnixStream) -> bool {
    true
}

/// Raw Win32 calls behind [`peer_uid_matches`] on Windows.
///
/// Kept to `extern "system"` declarations rather than a `windows-sys`
/// dependency, the same way `gpty-gdext` pins its own module: three functions
/// from kernel32 and three from advapi32 do not justify a dependency tree the
/// release builds would carry on every platform.
#[cfg(windows)]
mod win_peer {
    use core::ffi::{c_int, c_void};

    const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
    const TOKEN_QUERY: u32 = 0x0008;
    const TOKEN_USER_CLASS: u32 = 1;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetNamedPipeClientProcessId(pipe: *mut c_void, client_pid: *mut u32) -> c_int;
        fn OpenProcess(desired_access: u32, inherit_handle: c_int, process_id: u32) -> *mut c_void;
        fn GetCurrentProcess() -> *mut c_void;
        fn CloseHandle(handle: *mut c_void) -> c_int;
    }

    #[link(name = "advapi32")]
    unsafe extern "system" {
        fn OpenProcessToken(process: *mut c_void, access: u32, token: *mut *mut c_void) -> c_int;
        fn GetTokenInformation(
            token: *mut c_void,
            class: u32,
            info: *mut c_void,
            info_len: u32,
            returned_len: *mut u32,
        ) -> c_int;
        fn EqualSid(a: *mut c_void, b: *mut c_void) -> c_int;
    }

    /// The user SID of `process`, returned with the buffer that holds it.
    ///
    /// `TOKEN_USER` is a `SID_AND_ATTRIBUTES`, so the SID pointer is the first
    /// machine word of the returned buffer — the buffer must outlive the
    /// pointer, which is why both are handed back together.
    fn user_sid(process: *mut c_void) -> Option<(Vec<u8>, *mut c_void)> {
        let mut token: *mut c_void = core::ptr::null_mut();
        // SAFETY: `process` is a handle the caller obtained and has not closed;
        // `token` is an out-pointer this function owns.
        if unsafe { OpenProcessToken(process, TOKEN_QUERY, &mut token) } == 0 {
            return None;
        }

        // First call sizes the buffer, the second fills it. A zero-sized answer
        // means the query itself failed, not that a zero-length token is valid.
        let mut needed: u32 = 0;
        unsafe {
            GetTokenInformation(
                token,
                TOKEN_USER_CLASS,
                core::ptr::null_mut(),
                0,
                &mut needed,
            )
        };
        if needed == 0 {
            unsafe { CloseHandle(token) };
            return None;
        }

        let mut buffer = vec![0u8; needed as usize];
        let ok = unsafe {
            GetTokenInformation(
                token,
                TOKEN_USER_CLASS,
                buffer.as_mut_ptr().cast(),
                needed,
                &mut needed,
            )
        };
        unsafe { CloseHandle(token) };
        if ok == 0 {
            return None;
        }

        // SAFETY: the query filled `buffer` with a TOKEN_USER whose first field
        // is the SID pointer.
        let sid = unsafe { *(buffer.as_ptr() as *const *mut c_void) };
        if sid.is_null() {
            return None;
        }
        Some((buffer, sid))
    }

    /// True when the client on `pipe` runs under the same user as this process.
    pub(super) fn client_is_current_user(pipe: *mut c_void) -> bool {
        let mut pid: u32 = 0;
        // SAFETY: `pipe` is a connected server-side pipe handle.
        if unsafe { GetNamedPipeClientProcessId(pipe, &mut pid) } == 0 || pid == 0 {
            log::warn!("IPC peer lookup failed: the pipe did not report its client");
            return false;
        }

        // SAFETY: a plain process-id lookup; the handle is closed below.
        let client = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) };
        if client.is_null() {
            log::warn!("IPC peer lookup failed: cannot open client process {pid}");
            return false;
        }

        // SAFETY: GetCurrentProcess returns a pseudo-handle that must not be
        // closed, and `client` is a real handle that must be.
        let ours = user_sid(unsafe { GetCurrentProcess() });
        let theirs = user_sid(client);
        unsafe { CloseHandle(client) };

        let (Some((_ours_buffer, ours_sid)), Some((_theirs_buffer, theirs_sid))) = (ours, theirs)
        else {
            log::warn!("IPC peer lookup failed: no user token for client {pid}");
            return false;
        };
        // SAFETY: both SIDs point into buffers that are still alive here.
        unsafe { EqualSid(ours_sid, theirs_sid) != 0 }
    }
}

/// Byte-wise equality that does not short-circuit on the first mismatch.
///
/// Defence-in-depth for the local control socket: it keeps a presented
/// `GPTY_SECRET` from being recovered a byte at a time by timing the
/// comparison. Access to the socket is still gated by the peer-UID check and
/// file permissions — this only removes the timing side channel.
fn constant_time_eq(provided: &[u8], expected: &[u8]) -> bool {
    if provided.len() != expected.len() {
        return false;
    }
    provided
        .iter()
        .zip(expected)
        .fold(0_u8, |diff, (a, b)| diff | (a ^ b))
        == 0
}

/// Write one response line under the I/O bound.
///
/// Shared by every path that answers a connection, so a client that stops
/// reading cannot hold a slot forever and the bound is written once.
async fn write_response<W>(writer: &mut W, resp: &protocol::Response) -> io::Result<()>
where
    W: tokio::io::AsyncWrite + Unpin,
{
    let json = serde_json::to_string(resp).unwrap_or_default();
    tokio::time::timeout(IO_TIMEOUT, async {
        writer.write_all(json.as_bytes()).await?;
        writer.write_all(b"\n").await
    })
    .await
    .map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "response write timed out"))?
}

/// Name the JSON type of a value, for the `params` error message. Naming the
/// type rather than echoing the value keeps a megabyte of client input out of
/// the response.
fn json_kind(value: &serde_json::Value) -> &'static str {
    match value {
        serde_json::Value::Null => "null",
        serde_json::Value::Bool(_) => "a boolean",
        serde_json::Value::Number(_) => "a number",
        serde_json::Value::String(_) => "a string",
        serde_json::Value::Array(_) => "an array",
        serde_json::Value::Object(_) => "an object",
    }
}

/// Handle a connection: serve newline-framed requests until the client
/// closes it.
///
/// The socket is public API, so a client may pipeline: every frame after the
/// first byte of a newline is a complete request, and each is answered in
/// order on the same connection. Each frame is read under its own
/// [`MAX_REQUEST_LEN`] bound and its own [`IO_TIMEOUT`] read wait (the first
/// frame's wait is what keeps a connection that sends nothing from holding a
/// slot); the handler dispatches under its own registered budget. The two
/// timeouts are separate on purpose — one connection-wide deadline made every
/// method whose answer is deliberately held (`paneWait`, `pluginInstall`) die
/// at that deadline, no matter what the method or the client promised.
async fn handle_connection(
    stream: impl tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin,
    handlers: &HashMap<String, RegisteredHandler>,
    secret: Option<&str>,
) -> io::Result<()> {
    let (reader, mut writer) = tokio::io::split(stream);
    let mut buf_reader = BufReader::new(reader);
    loop {
        match handle_frame(&mut buf_reader, &mut writer, handlers, secret).await? {
            NextFrame::Continue => {}
            NextFrame::Close => return Ok(()),
        }
    }
}

/// What the connection does after one frame.
enum NextFrame {
    /// The stream is still frame-aligned: read the next request.
    Continue,
    /// EOF, an unframed stream, or a client that must not continue.
    Close,
}

/// Read one newline-delimited JSON request, dispatch it and answer it.
async fn handle_frame<R, W>(
    reader: &mut R,
    writer: &mut W,
    handlers: &HashMap<String, RegisteredHandler>,
    secret: Option<&str>,
) -> io::Result<NextFrame>
where
    R: tokio::io::AsyncBufRead + Unpin,
    W: tokio::io::AsyncWrite + Unpin,
{
    // Read one frame, bounded to MAX_REQUEST_LEN bytes so a malicious client
    // cannot force unbounded allocation. `take` on the already-buffered
    // reader caps the slice it hands out instead of wrapping a second buffer:
    // an extra `BufReader` here would swallow the start of the next pipelined
    // frame when it was dropped.
    let mut line = String::new();
    let mut limited = (&mut *reader).take(MAX_REQUEST_LEN as u64 + 1);
    let n = tokio::time::timeout(IO_TIMEOUT, limited.read_line(&mut line))
        .await
        .map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "request read timed out"))??;
    if n == 0 {
        return Ok(NextFrame::Close); // EOF
    }
    if !line.ends_with('\n') && line.len() == MAX_REQUEST_LEN + 1 {
        // The frame is longer than the bound, so the rest of the stream is no
        // longer frame-aligned: answer, then close rather than parse a tail.
        let resp = protocol::build_error(
            0,
            JsonRpcError::new(
                JsonRpcError::INVALID_REQUEST,
                format!("request exceeds {MAX_REQUEST_LEN} bytes"),
            ),
        );
        write_response(writer, &resp).await?;
        return Ok(NextFrame::Close);
    }
    let line = line.trim().to_string();
    if line.is_empty() {
        // A blank frame carries nothing; it is not a request and does not end
        // a pipeline.
        return Ok(NextFrame::Continue);
    }

    // Parse request.
    let req: Request = match serde_json::from_str(&line) {
        Ok(r) => r,
        Err(e) => {
            let resp = protocol::build_error(
                0,
                JsonRpcError::new(JsonRpcError::PARSE_ERROR, format!("Parse error: {e}")),
            );
            write_response(writer, &resp).await?;
            // The frame ended at its newline, so the next one still frames
            // correctly: an unparseable document costs itself, not the batch.
            return Ok(NextFrame::Continue);
        }
    };

    // Notifications (no `id` field) get no response. Checked before auth so
    // an unauthenticated notification is dropped, not answered; a request
    // that merely carries `"id": 0` still runs the auth path below.
    if req.is_notification() {
        return Ok(NextFrame::Continue);
    }

    // Response id for a real request; `id` is present whenever we get here.
    let id = req.id.unwrap_or(0);

    // Auth: when the server has a secret configured, require a match. A bad
    // credential ends the connection — every later frame would carry it too,
    // and closing keeps an unauthenticated peer from holding a slot.
    if let Some(expected) = secret {
        let provided = req.gpty_secret.as_deref().unwrap_or("");
        if !constant_time_eq(provided.as_bytes(), expected.as_bytes()) {
            let resp = protocol::build_error(
                id,
                JsonRpcError::new(
                    JsonRpcError::UNAUTHORIZED,
                    "unauthorized: missing or invalid gpty_secret",
                ),
            );
            write_response(writer, &resp).await?;
            return Ok(NextFrame::Close);
        }
    }

    // Dispatch under the method's own budget. A handler that misses it gets
    // an answer rather than a dropped connection, so a client sees why.
    //
    // `params` must be an object (or absent, or explicitly null) before it is
    // dispatched. JSON-RPC allows positional params, but every gpty method is
    // named, and the queue in front of GDScript hands the value to a typed
    // `Dictionary` handler: an array, string or number raises a call error
    // there, which aborts the whole poll loop and leaves every request already
    // drained from the queue neither handled nor answered. Refusing it here
    // means the client gets a JSON-RPC error and the batch keeps its shape.
    let params = req.params.unwrap_or(serde_json::Value::Null);
    if !params.is_null() && !params.is_object() {
        let resp = protocol::build_error(
            id,
            JsonRpcError::new(
                JsonRpcError::INVALID_PARAMS,
                format!(
                    "params must be a JSON object or absent, got {}",
                    json_kind(&params)
                ),
            ),
        );
        write_response(writer, &resp).await?;
        return Ok(NextFrame::Continue);
    }
    let resp = match handlers.get(&req.method) {
        Some(entry) => match tokio::time::timeout(entry.timeout, (entry.handler)(params)).await {
            Ok(Ok(result)) => protocol::build_response(id, result),
            Ok(Err(e)) => protocol::build_error(id, e),
            Err(_) => {
                log::warn!(
                    "IPC handler `{}` exceeded its {} ms dispatch budget",
                    req.method,
                    entry.timeout.as_millis()
                );
                protocol::build_error(
                    id,
                    JsonRpcError::new(
                        JsonRpcError::SERVER_ERROR,
                        format!("handler timed out after {} ms", entry.timeout.as_millis()),
                    ),
                )
            }
        },
        None => protocol::build_error(
            id,
            JsonRpcError::new(
                JsonRpcError::METHOD_NOT_FOUND,
                format!("Unknown method: {}", req.method),
            ),
        ),
    };

    write_response(writer, &resp).await?;

    Ok(NextFrame::Continue)
}

// ── Tests ────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn constant_time_eq_matches_bytes_exactly() {
        assert!(constant_time_eq(b"s3cret", b"s3cret"));
        // Differing at the first byte and at the last byte are both false.
        assert!(!constant_time_eq(b"x3cret", b"s3cret"));
        assert!(!constant_time_eq(b"s3creX", b"s3cret"));
        // Length mismatch is false, including empty vs non-empty.
        assert!(!constant_time_eq(b"s3cre", b"s3cret"));
        assert!(!constant_time_eq(b"", b"s3cret"));
        assert!(constant_time_eq(b"", b""));
    }

    #[test]
    fn startup_cap_latches_resource_exhaustion_across_mixed_failures() {
        let mut failures = 0;
        let mut resource_exhaustion = false;
        for _ in 0..ACCEPT_FAILURE_ATTEMPTS + 5 {
            record_startup_failure(&mut failures, &mut resource_exhaustion, true);
        }
        // A single non-resource error after a resource-exhaustion run must not
        // trip the shorter cap and blame another instance.
        record_startup_failure(&mut failures, &mut resource_exhaustion, false);
        assert!(resource_exhaustion);
        assert!(!failure_exceeds_cap(failures, resource_exhaustion));

        let resource_cap = RESOURCE_EXHAUSTION_CAP_ATTEMPTS;
        while failures < resource_cap {
            record_startup_failure(&mut failures, &mut resource_exhaustion, false);
            assert!(!failure_exceeds_cap(failures, resource_exhaustion));
        }
        record_startup_failure(&mut failures, &mut resource_exhaustion, false);
        assert!(failure_exceeds_cap(failures, resource_exhaustion));

        // A run with no resource exhaustion keeps the shorter cap.
        let mut failures = 0;
        let mut resource_exhaustion = false;
        for _ in 0..=ACCEPT_FAILURE_ATTEMPTS {
            record_startup_failure(&mut failures, &mut resource_exhaustion, false);
        }
        assert!(!resource_exhaustion);
        assert!(failure_exceeds_cap(failures, resource_exhaustion));
    }

    #[test]
    fn startup_cap_bounds_resource_exhaustion_but_far_above_other_failures() {
        for failures in 1..=ACCEPT_FAILURE_ATTEMPTS {
            assert!(!failure_exceeds_cap(failures, false));
        }
        assert!(
            failure_exceeds_cap(ACCEPT_FAILURE_ATTEMPTS + 1, false),
            "ordinary startup failures still stop at the 5 s cap"
        );
        let resource_cap = RESOURCE_EXHAUSTION_CAP_ATTEMPTS;
        for failures in 1..=resource_cap {
            assert!(!failure_exceeds_cap(failures, true));
        }
        assert!(
            failure_exceeds_cap(resource_cap + 1, true),
            "resource exhaustion is retried longer but still bounded"
        );
    }

    #[test]
    fn connect_cap_bounds_consecutive_failures_like_the_other_retry_paths() {
        for failures in 1..=ACCEPT_FAILURE_ATTEMPTS {
            assert!(!failure_exceeds_cap(failures, false));
        }
        assert!(
            failure_exceeds_cap(ACCEPT_FAILURE_ATTEMPTS + 1, false),
            "a persistently failing pipe connect must stop after the shared cap"
        );
        let resource_cap = RESOURCE_EXHAUSTION_CAP_ATTEMPTS;
        for failures in 1..=resource_cap {
            assert!(!failure_exceeds_cap(failures, true));
        }
        assert!(
            failure_exceeds_cap(resource_cap + 1, true),
            "resource exhaustion on connect is retried longer but still bounded"
        );
    }

    #[test]
    fn transient_pipe_connect_errors_never_trip_the_cap() {
        let path = r"\\.\pipe\gpty-connect-test";
        let mut backoff = ConnectBackoff::new();

        // Client connect/close churn: ERROR_NO_DATA maps to BrokenPipe, and
        // the raw Windows code still classifies on a non-Windows test host.
        for _ in 0..ACCEPT_FAILURE_ATTEMPTS + 10 {
            for error in [
                io::Error::new(
                    io::ErrorKind::BrokenPipe,
                    "client closed before ConnectNamedPipe completed",
                ),
                io::Error::new(io::ErrorKind::ConnectionAborted, "handshake aborted"),
                io::Error::new(io::ErrorKind::Interrupted, "connect interrupted"),
                io::Error::from_raw_os_error(232),
                io::Error::from_raw_os_error(233),
            ] {
                let delay = backoff
                    .failed(error, path)
                    .expect("a per-connection connect error must never trip the cap");
                assert_eq!(delay, ACCEPT_RETRY_INTERVAL);
            }
        }
        assert_eq!(backoff.fatal_log.failures, 0);
        assert!(backoff.transient_log.failures > 0);

        // Transient noise does not reset or advance the fatal count either.
        let fatal = || io::Error::new(io::ErrorKind::PermissionDenied, "pipe listener broken");
        for _ in 0..ACCEPT_FAILURE_ATTEMPTS {
            backoff
                .failed(fatal(), path)
                .expect("retries below the cap are allowed");
        }
        backoff
            .failed(
                io::Error::new(io::ErrorKind::BrokenPipe, "connect/close churn"),
                path,
            )
            .expect("transient churn past the fatal count stays transient");
        assert_eq!(backoff.fatal_log.failures, ACCEPT_FAILURE_ATTEMPTS);
        let error = backoff
            .failed(fatal(), path)
            .expect_err("the fatal failure past the cap must stop the connect loop");
        assert_eq!(error.kind(), io::ErrorKind::PermissionDenied);

        backoff.connected();
        assert_eq!(backoff.fatal_log.failures, 0);
        assert_eq!(backoff.transient_log.failures, 0);
        backoff
            .failed(fatal(), path)
            .expect("a successful connect resets the fatal count");
    }

    #[test]
    fn resource_exhaustion_connect_errors_are_bounded_by_the_larger_budget() {
        let path = r"\\.\pipe\gpty-connect-resource-test";
        let mut backoff = ConnectBackoff::new();
        let resource = |code| io::Error::from_raw_os_error(code);
        let fatal = || io::Error::new(io::ErrorKind::PermissionDenied, "pipe listener broken");

        // Every resource-exhaustion code counts toward the budget rather than
        // the unbounded per-connection transient path.
        for code in [4, 8, 14, 1450, 1455, 1816] {
            for _ in 0..(ACCEPT_FAILURE_ATTEMPTS + 5).div_ceil(6) {
                backoff
                    .failed(resource(code), path)
                    .unwrap_or_else(|e| panic!("resource code {code} below the cap: {e}"));
            }
        }
        // A single ordinary fatal error after a resource-exhaustion run must
        // not trip the shorter cap and discard the larger budget.
        backoff
            .failed(fatal(), path)
            .expect("latched resource budget outlives the fatal cap");
        assert!(backoff.resource_exhaustion);

        let resource_cap = RESOURCE_EXHAUSTION_CAP_ATTEMPTS;
        while backoff.fatal_log.failures < resource_cap {
            backoff
                .failed(resource(4), path)
                .expect("resource exhaustion retries below its cap");
        }
        let error = backoff
            .failed(resource(4), path)
            .expect_err("a permanently resource-starved connect must still give up");
        assert_eq!(error.kind(), resource(4).kind());
        assert!(
            error.to_string().contains("out of resources"),
            "the give-up error names the resource shortage: {error}"
        );

        // A successful connect resets both the count and the latched budget.
        backoff.connected();
        assert!(!backoff.resource_exhaustion);
        assert_eq!(backoff.fatal_log.failures, 0);
        backoff
            .failed(fatal(), path)
            .expect("after a successful connect the ordinary cap applies again");
        assert_eq!(backoff.fatal_log.failures, 1);
    }

    #[cfg(any(unix, windows))]
    #[test]
    fn capped_log_gate_reminds_before_the_retry_cap() {
        assert!(
            FailureLogGate::CAPPED_LOG_EVERY < ACCEPT_FAILURE_ATTEMPTS,
            "the capped cadence must fall below the cap"
        );
        let mut gate = FailureLogGate::capped();
        let mut logged = Vec::new();
        for attempt in 1..=ACCEPT_FAILURE_ATTEMPTS {
            if gate.record() {
                logged.push(attempt);
            }
        }
        let every = FailureLogGate::CAPPED_LOG_EVERY;
        assert_eq!(
            logged,
            vec![1, every, every * 2, every * 3, every * 4, every * 5],
            "a capped run must log reminders before it gives up"
        );
    }

    #[cfg(any(unix, windows))]
    #[test]
    fn steady_cadence_applies_past_the_capped_startup_run() {
        let mut gate = FailureLogGate::capped();
        assert!(gate.record(), "the first failure always logs");
        gate.use_steady_cadence();
        gate.reset();
        let mut logged = Vec::new();
        for attempt in 1..=(FailureLogGate::LOG_EVERY + 1) {
            if gate.record() {
                logged.push(attempt);
            }
        }
        assert_eq!(
            logged,
            vec![1, FailureLogGate::LOG_EVERY],
            "a loop that keeps retrying past the cap logs ~10 s apart, not every 10 retries"
        );
    }

    /// A failed create must not spend the claim: `first_pipe_instance` is what
    /// makes a racing process's pipe name unusable to us, so a transient
    /// failure that consumed it would leave every later instance non-first and
    /// let the winner own the name (the restarted GUI would then attach to it
    /// instead of refusing).
    #[test]
    fn a_failed_create_does_not_spend_the_first_instance_claim() {
        let server = IpcServer::new("\\\\.\\pipe\\gpty-claim-test");
        let error = server
            .create_with(|first| {
                assert!(first, "the first attempt must claim first-instance");
                Err::<(), _>(io::Error::from(io::ErrorKind::WouldBlock))
            })
            .expect_err("the injected failure must surface");
        assert_eq!(error.kind(), io::ErrorKind::WouldBlock);

        server
            .create_with(|first| {
                assert!(first, "a retry after a failed attempt must still claim it");
                Ok(())
            })
            .expect("the retry succeeds");

        server
            .create_with(|first| {
                assert!(!first, "after an instance exists the claim stays spent");
                Ok(())
            })
            .expect("later instances are non-first");
    }

    #[cfg(unix)]
    mod unix {
        use super::*;
        use crate::protocol::{Request, Response};

        /// A socket path inside a directory that removes itself when the test
        /// ends (on success or on panic): a gate run must leave the shared
        /// temp directory as it found it, and unique per call so the serial
        /// and parallel passes cannot collide.
        fn temp_socket(name: &str) -> (tempfile::TempDir, String) {
            let dir = tempfile::TempDir::new().expect("a private temp directory");
            let path = dir.path().join(format!("{name}.sock"));
            let path = path.to_str().expect("the temp path is UTF-8").to_string();
            (dir, path)
        }

        #[test]
        fn accept_failures_back_off_then_give_up_and_a_success_resets_the_cap() {
            let path = "/tmp/gpty-accept-backoff-test.sock";
            let fatal = || io::Error::from_raw_os_error(libc::EBADF);
            let expected_kind = fatal().kind();

            let mut backoff = AcceptBackoff::new();
            for _ in 0..ACCEPT_FAILURE_ATTEMPTS {
                let delay = backoff
                    .failed(fatal(), path)
                    .expect("a failure within the cap returns a retry delay");
                assert_eq!(delay, ACCEPT_RETRY_INTERVAL);
            }
            let error = backoff
                .failed(fatal(), path)
                .expect_err("the failure past the cap must stop the accept loop");
            assert_eq!(error.kind(), expected_kind);
            assert!(
                error
                    .to_string()
                    .contains(&format!("{} times in a row", ACCEPT_FAILURE_ATTEMPTS + 1)),
                "the error names the consecutive failure count: {error}"
            );

            let mut backoff = AcceptBackoff::new();
            for _ in 0..ACCEPT_FAILURE_ATTEMPTS {
                backoff
                    .failed(fatal(), path)
                    .expect("retries below the cap are allowed");
            }
            backoff.accepted();
            assert_eq!(
                backoff
                    .failed(fatal(), path)
                    .expect("a successful accept must reset the failure count"),
                ACCEPT_RETRY_INTERVAL
            );
        }

        #[test]
        fn repeated_failures_log_first_then_periodically_and_reset_on_accept() {
            let mut gate = FailureLogGate::new();
            let mut logged = Vec::new();
            for attempt in 1..=(FailureLogGate::LOG_EVERY * 2 + 1) {
                if gate.record() {
                    logged.push(attempt);
                }
            }
            assert_eq!(
                logged,
                vec![1, FailureLogGate::LOG_EVERY, FailureLogGate::LOG_EVERY * 2],
                "only the first failure and periodic reminders are logged"
            );
            gate.reset();
            assert!(gate.record(), "a success resets the log cadence");

            let path = "/tmp/gpty-accept-log-gate-test.sock";
            let mut backoff = AcceptBackoff::new();
            for _ in 0..3 {
                backoff
                    .failed(io::Error::from_raw_os_error(libc::EMFILE), path)
                    .expect("transient errors retry");
            }
            assert_eq!(backoff.transient_log.failures, 3);
            backoff.accepted();
            assert_eq!(
                backoff.transient_log.failures, 0,
                "a successful accept resets the transient log cadence"
            );
        }

        #[test]
        fn resource_exhaustion_and_aborted_accepts_never_trip_the_cap() {
            let path = "/tmp/gpty-accept-transient-test.sock";
            let mut backoff = AcceptBackoff::new();
            for code in [
                libc::EMFILE,
                libc::ENFILE,
                libc::ENOMEM,
                libc::ENOBUFS,
                libc::ECONNABORTED,
                libc::EINTR,
                libc::EAGAIN,
            ] {
                for _ in 0..ACCEPT_FAILURE_ATTEMPTS + 5 {
                    let delay = backoff
                        .failed(io::Error::from_raw_os_error(code), path)
                        .unwrap_or_else(|e| {
                            panic!("transient accept error {code} must retry: {e}")
                        });
                    assert_eq!(delay, ACCEPT_RETRY_INTERVAL);
                }
            }

            // Transient errors must not consume the fatal listener's budget.
            let fatal = || io::Error::from_raw_os_error(libc::EBADF);
            for _ in 0..ACCEPT_FAILURE_ATTEMPTS {
                backoff
                    .failed(fatal(), path)
                    .expect("the fatal cap is still intact after transient errors");
            }
            let error = backoff
                .failed(fatal(), path)
                .expect_err("a persistently broken listener still reaches the cap");
            assert_eq!(error.kind(), fatal().kind());
        }

        /// The credential path itself, not just its effect on the accept loop:
        /// both ends of a socket pair belong to this process, so the check must
        /// answer "same user". (The rejection case needs a second UID and is
        /// covered by the platform check's fail-closed error paths.)
        #[tokio::test]
        async fn peer_credentials_of_this_process_match() {
            let (server_end, client_end) = tokio::net::UnixStream::pair().expect("socket pair");
            assert!(
                peer_uid_matches(&server_end),
                "a peer in this very process must be accepted"
            );
            // The identity comes from the kernel, so it does not matter which
            // end of the pair the server holds.
            assert!(peer_uid_matches(&client_end));
        }

        async fn send_request(socket_path: &str, req: &Request) -> io::Result<Response> {
            use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
            let mut stream = tokio::net::UnixStream::connect(socket_path).await?;
            let json = serde_json::to_string(req).unwrap();
            stream.write_all(json.as_bytes()).await?;
            stream.write_all(b"\n").await?;

            let mut reader = BufReader::new(&mut stream);
            let mut line = String::new();
            reader.read_line(&mut line).await?;
            let resp: Response = serde_json::from_str(line.trim()).unwrap();
            Ok(resp)
        }

        /// A path planted by someone else must fail the bind, not be deleted:
        /// the `/tmp` fallback is predictable, and unlinking blindly both destroys
        /// their file and hides that the control surface was squatted.
        #[cfg(unix)]
        #[tokio::test]
        async fn a_planted_socket_path_is_refused_not_unlinked() {
            let (_tmp, path) = temp_socket("planted");
            std::fs::write(&path, b"not a socket").unwrap();

            let server = IpcServer::new(&path);
            let error = server
                .serve()
                .await
                .expect_err("a foreign path must not be replaced");
            assert!(
                error.to_string().contains("not a socket"),
                "the refusal must say what is in the way, got: {error}"
            );
            assert_eq!(
                std::fs::read(&path).unwrap(),
                b"not a socket",
                "the refused path must be left exactly as it was found"
            );
        }

        /// The bind-time decision table, probed directly: a live listener, a
        /// leftover file, and nothing at all must be told apart, because only
        /// the first of them may not be replaced.
        #[tokio::test]
        async fn the_probe_distinguishes_live_stale_and_absent() {
            use std::path::Path;

            let (_tmp, path) = temp_socket("probe");
            assert_eq!(
                probe_socket(Path::new(&path)).await,
                SocketState::Absent,
                "a missing path is not a stale socket"
            );

            // A listener that is dropped leaves its file behind: that is what a
            // crashed instance leaves, and it must be replaceable.
            let stale = tokio::net::UnixListener::bind(&path).expect("bind");
            drop(stale);
            assert!(
                std::fs::symlink_metadata(&path).is_ok(),
                "the fixture needs the leftover file to still exist"
            );
            assert_eq!(
                probe_socket(Path::new(&path)).await,
                SocketState::Stale,
                "a refused connection means nothing is listening"
            );

            // bind() refuses to overwrite the leftover path, so clear it first.
            std::fs::remove_file(&path).unwrap();
            let live = tokio::net::UnixListener::bind(&path).expect("rebind");
            assert_eq!(
                probe_socket(Path::new(&path)).await,
                SocketState::Live,
                "an accepted connection means a server is there"
            );
            drop(live);
        }

        /// The defect this rule exists for: a second instance used to unlink a
        /// live socket and take the path, orphaning the running server (both
        /// processes kept running, every client going to the newcomer).
        #[tokio::test]
        async fn a_live_socket_is_refused_and_left_reachable() {
            let (_tmp, path) = temp_socket("live");

            let mut first = IpcServer::new(&path);
            first.register(
                "echo",
                Arc::new(|params| Box::pin(async move { Ok(params) })),
            );
            tokio::spawn(async move {
                let _ = first.serve().await;
            });
            tokio::time::sleep(std::time::Duration::from_millis(200)).await;

            let second = IpcServer::new(&path);
            let error = second
                .serve()
                .await
                .expect_err("a live socket must not be replaced");
            assert_eq!(error.kind(), io::ErrorKind::AlreadyExists);
            assert!(
                error.to_string().contains("already listening"),
                "the refusal must name the reason, got: {error}"
            );

            // The point of refusing: the first server is still there.
            let req = Request {
                jsonrpc: "2.0".into(),
                id: Some(7),
                method: "echo".into(),
                params: Some(serde_json::json!({"still": "here"})),
                gpty_secret: None,
            };
            let resp = send_request(&path, &req)
                .await
                .expect("the live server must still answer after a refused bind");
            assert_eq!(resp.result.unwrap(), serde_json::json!({"still": "here"}));
        }

        /// GUI-190's restart handoff: a relaunched window starts while its
        /// predecessor is still finishing, so a live-socket refusal is retried
        /// for the whole window and then returned exactly as `serve()` reports
        /// it (the GUI still turns it into the "another window is running"
        /// sentence and quits).
        #[tokio::test]
        async fn serve_retrying_refuses_a_live_socket_until_the_window_expires() {
            let (_tmp, path) = temp_socket("retry-live");

            let mut first = IpcServer::new(&path);
            first.register(
                "echo",
                Arc::new(|params| Box::pin(async move { Ok(params) })),
            );
            tokio::spawn(async move {
                let _ = first.serve().await;
            });
            tokio::time::sleep(std::time::Duration::from_millis(200)).await;

            let second = IpcServer::new(&path);
            let started = std::time::Instant::now();
            let error = second
                .serve_retrying(std::time::Duration::from_millis(300))
                .await
                .expect_err("a live socket must still be refused after the window");
            let waited = started.elapsed();
            assert_eq!(error.kind(), io::ErrorKind::AlreadyExists);
            assert!(
                error.to_string().contains("already listening"),
                "the refusal must keep its sentence, got: {error}"
            );
            assert!(
                waited >= std::time::Duration::from_millis(300),
                "the retry must use its whole window, waited {waited:?}"
            );
            assert!(
                waited < std::time::Duration::from_secs(2),
                "the retry must stay bounded, waited {waited:?}"
            );

            // It only retried: the predecessor is still the live listener.
            let req = Request {
                jsonrpc: "2.0".into(),
                id: Some(8),
                method: "echo".into(),
                params: Some(serde_json::json!({"still": "serving"})),
                gpty_secret: None,
            };
            let resp = send_request(&path, &req)
                .await
                .expect("the first server must still answer after a refused retry window");
            assert_eq!(
                resp.result.unwrap(),
                serde_json::json!({"still": "serving"})
            );
        }

        /// The window only covers a predecessor that is still listening: with a
        /// free path the retry binds on the first attempt and keeps serving.
        #[tokio::test]
        async fn serve_retrying_binds_immediately_when_the_socket_is_free() {
            let (_tmp, path) = temp_socket("retry-free");

            let mut server = IpcServer::new(&path);
            server.register(
                "echo",
                Arc::new(|params| Box::pin(async move { Ok(params) })),
            );
            let service = tokio::spawn(async move {
                let _ = server
                    .serve_retrying(std::time::Duration::from_secs(10))
                    .await;
            });
            tokio::time::sleep(std::time::Duration::from_millis(200)).await;
            assert!(
                !service.is_finished(),
                "a bound server keeps serving instead of returning"
            );

            let req = Request {
                jsonrpc: "2.0".into(),
                id: Some(9),
                method: "echo".into(),
                params: Some(serde_json::json!({"bound": true})),
                gpty_secret: None,
            };
            let resp = send_request(&path, &req)
                .await
                .expect("a free socket must be bound without waiting out the window");
            assert_eq!(resp.result.unwrap(), serde_json::json!({"bound": true}));

            service.abort();
            let _ = service.await;
        }

        /// A leftover from a crash must still be replaced, or a restart after
        /// `SIGKILL` could never bind.
        #[tokio::test]
        async fn a_stale_socket_is_replaced() {
            let (_tmp, path) = temp_socket("stale");
            drop(tokio::net::UnixListener::bind(&path).expect("bind"));
            assert!(std::fs::symlink_metadata(&path).is_ok(), "leftover file");

            let mut server = IpcServer::new(&path);
            server.register(
                "echo",
                Arc::new(|params| Box::pin(async move { Ok(params) })),
            );
            let server_path = path.clone();
            tokio::spawn(async move {
                let _ = server.serve().await;
            });
            tokio::time::sleep(std::time::Duration::from_millis(200)).await;

            let req = Request {
                jsonrpc: "2.0".into(),
                id: Some(1),
                method: "echo".into(),
                params: Some(serde_json::json!({"fresh": true})),
                gpty_secret: None,
            };
            let resp = send_request(&server_path, &req)
                .await
                .expect("a stale socket must be replaced by a working server");
            assert_eq!(resp.result.unwrap(), serde_json::json!({"fresh": true}));
        }

        #[tokio::test]
        async fn round_trip() {
            let (_tmp, socket_path) = temp_socket("round-trip");

            let mut server = IpcServer::new(&socket_path);
            server.register(
                "echo",
                Arc::new(|params| Box::pin(async move { Ok(params) })),
            );
            server.register(
                "fail",
                Arc::new(|_params| {
                    Box::pin(async { Err(JsonRpcError::new(-32001, "intentional failure")) })
                }),
            );

            let server_path = socket_path.clone();
            tokio::spawn(async move {
                let _ = server.serve().await;
            });

            // Give the server a moment to bind.
            tokio::time::sleep(std::time::Duration::from_millis(200)).await;

            // Successful call.
            let req = Request {
                jsonrpc: "2.0".into(),
                id: Some(1),
                method: "echo".into(),
                params: Some(serde_json::json!({"hello": "world"})),
                gpty_secret: None,
            };
            let resp = send_request(&server_path, &req).await.unwrap();
            assert_eq!(resp.id, 1);
            assert!(resp.error.is_none());
            assert_eq!(resp.result.unwrap(), serde_json::json!({"hello": "world"}));

            // Error call.
            let req = Request {
                jsonrpc: "2.0".into(),
                id: Some(2),
                method: "fail".into(),
                params: None,
                gpty_secret: None,
            };
            let resp = send_request(&server_path, &req).await.unwrap();
            assert_eq!(resp.id, 2);
            assert!(resp.result.is_none());
            assert_eq!(resp.error.unwrap().code, -32001);

            // Unknown method.
            let req = Request {
                jsonrpc: "2.0".into(),
                id: Some(3),
                method: "nonexistent".into(),
                params: None,
                gpty_secret: None,
            };
            let resp = send_request(&server_path, &req).await.unwrap();
            assert_eq!(resp.id, 3);
            assert_eq!(resp.error.unwrap().code, JsonRpcError::METHOD_NOT_FOUND);
        }

        /// A `params` value that is not an object is refused at the edge, and
        /// the server keeps serving: what the drain loop must never see is a
        /// value that is not a `Dictionary`, because GDScript has no try/catch
        /// and one call error aborts the whole batch — every request already
        /// drained from the queue went unanswered, and each caller sat out its
        /// own timeout. Every non-object kind is covered, not just the array
        /// the audit reproduced with.
        #[tokio::test]
        async fn non_object_params_are_refused_and_the_server_keeps_serving() {
            let (_tmp, socket_path) = temp_socket("params");

            let mut server = IpcServer::new(&socket_path);
            server.register(
                "echo",
                Arc::new(|params| Box::pin(async move { Ok(params) })),
            );
            // Reports what it received: a null result is not distinguishable
            // from an absent one on the wire, so the handler has to say so.
            server.register(
                "received",
                Arc::new(|params| {
                    Box::pin(async move { Ok(serde_json::json!({"null": params.is_null()})) })
                }),
            );
            let server_path = socket_path.clone();
            tokio::spawn(async move {
                let _ = server.serve().await;
            });
            tokio::time::sleep(std::time::Duration::from_millis(200)).await;

            for (id, params, kind) in [
                (1, serde_json::json!([1, 2]), "an array"),
                (2, serde_json::json!("x"), "a string"),
                (3, serde_json::json!(5), "a number"),
                (4, serde_json::json!(true), "a boolean"),
            ] {
                let req = Request {
                    jsonrpc: "2.0".into(),
                    id: Some(id),
                    method: "echo".into(),
                    params: Some(params),
                    gpty_secret: None,
                };
                let resp = send_request(&server_path, &req).await.unwrap();
                assert_eq!(resp.id, id);
                assert!(resp.result.is_none(), "a refused request must not answer");
                let error = resp.error.expect("non-object params must be an error");
                assert_eq!(error.code, JsonRpcError::INVALID_PARAMS);
                assert!(
                    error.message.contains(kind),
                    "the refusal must name the type it saw, got: {}",
                    error.message
                );
            }

            // Absent and explicit-null params are both "no arguments" and still
            // reach the handler; a refusal must not swallow the working shape.
            for (id, params) in [(5, None), (6, Some(serde_json::Value::Null))] {
                let req = Request {
                    jsonrpc: "2.0".into(),
                    id: Some(id),
                    method: "received".into(),
                    params,
                    gpty_secret: None,
                };
                let resp = send_request(&server_path, &req).await.unwrap();
                assert_eq!(resp.id, id);
                assert!(resp.error.is_none(), "absent params must still dispatch");
                assert_eq!(
                    resp.result.unwrap(),
                    serde_json::json!({"null": true}),
                    "the handler must be called with null params"
                );
            }
        }

        /// The socket is public API, so a pipelined client is a valid one:
        /// every frame written on one connection is answered in order without
        /// waiting for EOF, and a frame that cannot be parsed costs only
        /// itself. Before the connection loop this got one response and a
        /// closed connection (`scripts/audit-probes.py malformed-batch`).
        #[tokio::test]
        async fn a_pipelined_batch_is_answered_frame_by_frame() {
            use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

            let (_tmp, socket_path) = temp_socket("pipeline");

            let mut server = IpcServer::new(&socket_path);
            server.register(
                "echo",
                Arc::new(|params| Box::pin(async move { Ok(params) })),
            );
            let server_path = socket_path.clone();
            tokio::spawn(async move {
                let _ = server.serve().await;
            });
            tokio::time::sleep(std::time::Duration::from_millis(200)).await;

            // Five frames in one write: served, refused, unparseable, blank,
            // served. The write half is never closed, so every answer must
            // arrive while the connection is still open.
            let frames = [
                r#"{"jsonrpc":"2.0","id":1,"method":"echo","params":{"a":1}}"#,
                r#"{"jsonrpc":"2.0","id":2,"method":"echo","params":[1,2]}"#,
                r#"{"jsonrpc":"2.0","id":3,"method":"#,
                "",
                r#"{"jsonrpc":"2.0","id":4,"method":"echo","params":{"b":2}}"#,
            ];
            let payload = format!("{}\n", frames.join("\n"));

            let mut stream = tokio::net::UnixStream::connect(&server_path).await.unwrap();
            stream.write_all(payload.as_bytes()).await.unwrap();

            let mut reader = BufReader::new(stream);
            let mut responses = Vec::new();
            // Four answers for five frames: the blank line is not a request.
            for _ in 0..4 {
                let mut line = String::new();
                let read = tokio::time::timeout(
                    std::time::Duration::from_secs(5),
                    reader.read_line(&mut line),
                )
                .await
                .expect("every pipelined frame is answered")
                .unwrap();
                assert!(
                    read > 0,
                    "the connection closed after {} answers",
                    responses.len()
                );
                responses.push(serde_json::from_str::<Response>(line.trim()).unwrap());
            }

            let ids: Vec<u64> = responses.iter().map(|resp| resp.id).collect();
            assert_eq!(ids, vec![1, 2, 0, 4], "one answer per request, in order");
            assert_eq!(
                responses[0].result.as_ref().unwrap(),
                &serde_json::json!({"a": 1})
            );
            assert_eq!(
                responses[1].error.as_ref().unwrap().code,
                JsonRpcError::INVALID_PARAMS
            );
            assert_eq!(
                responses[2].error.as_ref().unwrap().code,
                JsonRpcError::PARSE_ERROR,
                "an unparseable frame is named, not silently dropped"
            );
            assert_eq!(
                responses[3].result.as_ref().unwrap(),
                &serde_json::json!({"b": 2})
            );
        }

        /// A handler that outlives its budget is answered with a JSON-RPC
        /// timeout rather than a dropped socket, and a *held* answer whose
        /// budget covers it still succeeds — the two halves of the rule that
        /// a connection-wide deadline cannot express.
        #[tokio::test]
        async fn a_wedged_handler_answers_a_timeout_instead_of_dropping_the_connection() {
            let (_tmp, socket_path) = temp_socket("budget");

            let mut server = IpcServer::new(&socket_path);
            server.register_with_timeout(
                "wedged",
                Arc::new(|_params| {
                    Box::pin(async {
                        tokio::time::sleep(std::time::Duration::from_secs(2)).await;
                        Ok(serde_json::json!({"too_late": true}))
                    })
                }),
                std::time::Duration::from_millis(50),
            );
            server.register_with_timeout(
                "held",
                Arc::new(|_params| {
                    Box::pin(async {
                        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
                        Ok(serde_json::json!({"held": true}))
                    })
                }),
                std::time::Duration::from_millis(500),
            );

            let server_path = socket_path.clone();
            tokio::spawn(async move {
                let _ = server.serve().await;
            });
            tokio::time::sleep(std::time::Duration::from_millis(200)).await;

            let request = |id: u64, method: &str| Request {
                jsonrpc: "2.0".into(),
                id: Some(id),
                method: method.into(),
                params: None,
                gpty_secret: None,
            };

            let wedged = send_request(&server_path, &request(1, "wedged"))
                .await
                .expect("the connection must stay answerable");
            assert_eq!(wedged.id, 1);
            assert!(
                wedged.result.is_none(),
                "a late result must not be answered: {:?}",
                wedged.result
            );
            let error = wedged.error.expect("the client must receive an error");
            assert_eq!(error.code, JsonRpcError::SERVER_ERROR);
            assert!(
                error.message.contains("timed out"),
                "the error must say what happened, got: {}",
                error.message
            );

            let held = send_request(&server_path, &request(2, "held"))
                .await
                .expect("a handler inside its budget must answer");
            assert_eq!(held.id, 2);
            assert_eq!(held.result.unwrap(), serde_json::json!({"held": true}));
        }

        #[tokio::test]
        async fn oversized_request_is_rejected() {
            let (_tmp, socket_path) = temp_socket("oversize");

            let mut server = IpcServer::new(&socket_path);
            server.register(
                "echo",
                Arc::new(|params| Box::pin(async move { Ok(params) })),
            );

            let server_path = socket_path.clone();
            tokio::spawn(async move {
                let _ = server.serve().await;
            });

            tokio::time::sleep(std::time::Duration::from_millis(200)).await;

            let mut stream = tokio::net::UnixStream::connect(&server_path).await.unwrap();
            stream
                .write_all("x".repeat(MAX_REQUEST_LEN + 1).as_bytes())
                .await
                .unwrap();
            stream.write_all(b"\n").await.unwrap();

            let mut reader = BufReader::new(&mut stream);
            let mut line = String::new();
            reader.read_line(&mut line).await.unwrap();
            let resp: Response = serde_json::from_str(line.trim()).unwrap();
            assert_eq!(resp.error.unwrap().code, JsonRpcError::INVALID_REQUEST);
        }

        #[tokio::test]
        async fn secret_enforced_when_configured() {
            let (_tmp, socket_path) = temp_socket("auth");

            let mut server = IpcServer::new(&socket_path);
            server.set_secret("s3cret".into());
            server.register(
                "echo",
                Arc::new(|params| Box::pin(async move { Ok(params) })),
            );

            let server_path = socket_path.clone();
            tokio::spawn(async move {
                let _ = server.serve().await;
            });

            tokio::time::sleep(std::time::Duration::from_millis(200)).await;

            let base = Request {
                jsonrpc: "2.0".into(),
                id: Some(1),
                method: "echo".into(),
                params: None,
                gpty_secret: None,
            };

            // Missing secret → unauthorized.
            let resp = send_request(&server_path, &base).await.unwrap();
            assert_eq!(resp.error.unwrap().code, JsonRpcError::UNAUTHORIZED);

            // An explicit `"id": 0` is a request, not a notification: it must
            // be answered (UNAUTHORIZED) rather than silently dropped before
            // the auth check.
            let req = Request {
                id: Some(0),
                ..base.clone()
            };
            let resp = send_request(&server_path, &req).await.unwrap();
            assert_eq!(resp.id, 0);
            assert_eq!(resp.error.unwrap().code, JsonRpcError::UNAUTHORIZED);

            // Wrong secret → unauthorized.
            let req = Request {
                gpty_secret: Some("wrong".into()),
                ..base.clone()
            };
            let resp = send_request(&server_path, &req).await.unwrap();
            assert_eq!(resp.error.unwrap().code, JsonRpcError::UNAUTHORIZED);

            // Correct secret → dispatched.
            let req = Request {
                gpty_secret: Some("s3cret".into()),
                ..base
            };
            let resp = send_request(&server_path, &req).await.unwrap();
            assert!(resp.error.is_none());
        }

        #[tokio::test]
        async fn connection_limit_drops_excess_connections() {
            let (_tmp, socket_path) = temp_socket("cap");

            let mut server = IpcServer::new(&socket_path);
            server.register(
                "echo",
                Arc::new(|params| Box::pin(async move { Ok(params) })),
            );

            let server_path = socket_path.clone();
            tokio::spawn(async move {
                let _ = server.serve().await;
            });

            tokio::time::sleep(std::time::Duration::from_millis(200)).await;

            // Saturate the connection pool with idle connections.
            let mut held = Vec::new();
            for _ in 0..MAX_CONNECTIONS {
                held.push(tokio::net::UnixStream::connect(&server_path).await.unwrap());
            }

            // Let the server accept them all before the excess connection arrives.
            tokio::time::sleep(std::time::Duration::from_millis(200)).await;

            // The 17th connection is accepted then dropped: read returns EOF
            // or ECONNRESET (server closed with unread data pending).
            let mut stream = tokio::net::UnixStream::connect(&server_path).await.unwrap();
            stream
                .write_all(b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"echo\"}\n")
                .await
                .unwrap();

            let mut buf = [0u8; 16];
            let n = tokio::time::timeout(std::time::Duration::from_secs(2), stream.read(&mut buf))
                .await
                .expect("excess connection was not dropped within 2s");
            match n {
                Ok(0) => {}
                Ok(_) => panic!("expected EOF, got response data"),
                Err(e) if e.kind() == io::ErrorKind::ConnectionReset => {}
                Err(e) => panic!("unexpected read error: {e}"),
            }
        }
    }
}
