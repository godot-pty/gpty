//! IPC bridge — connects the `gpty-ipc` server to GDScript polling.
//!
//! ## Architecture
//!
//! - An `IpcServer` runs in a tokio task, started at GDExtension init.
//! - `version` requests are handled locally (no GDScript needed).
//! - All other requests are pushed into `PENDING_REQUESTS` with a oneshot
//!   stored in `PENDING_RESPONSES`. GDScript polls `drain_ipc_requests()`
//!   each frame, processes the request, and calls `respond_ipc()`.
//! - The fallback handler imposes a per-method timeout: 5 s for the
//!   poll-loop methods, 70 s for `paneWait` (whose answer is held until the
//!   pattern matches or the request's own ≤60 s deadline), and 300 s for
//!   `pluginInstall`'s human-answered review dialog. If GDScript hasn't
//!   responded by then, the client receives an error.
//! - Each routed method is registered with a *dispatch* budget that outlives
//!   that fallback by 5 s (`dispatch_timeout`), so the fallback answers the
//!   client and the server budget only frees a wedged connection. A single
//!   connection-wide timeout cannot serve both: a held answer must be allowed
//!   to outlive the I/O bound, which is why the server's cap lives on the
//!   handler rather than on the connection.

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{LazyLock, Mutex};

use gpty_ipc::protocol::JsonRpcError;
use gpty_ipc::server::{HandlerFn, IpcServer};
use gpty_ipc::transport;
use tokio::sync::oneshot;

/// A pending IPC request queued for GDScript.
#[derive(Debug)]
pub struct IpcRequest {
    pub id: u64,
    pub method: String,
    pub params: String,
    /// When this request's fallback deadline fires (`fallback_timeout` for the
    /// method). GDScript is told the time remaining so a dialog whose answer
    /// nobody gives can close when the request dies, instead of outliving it
    /// and turning a late click into a response no channel is listening for.
    pub deadline: std::time::Instant,
}

/// Queue of requests waiting for GDScript polling.
pub static PENDING_REQUESTS: std::sync::LazyLock<Mutex<VecDeque<IpcRequest>>> =
    std::sync::LazyLock::new(|| Mutex::new(VecDeque::new()));

/// Pending response channels keyed by request ID.
#[allow(clippy::type_complexity)]
pub static PENDING_RESPONSES: std::sync::LazyLock<
    Mutex<HashMap<u64, oneshot::Sender<(bool, String)>>>,
> = std::sync::LazyLock::new(|| Mutex::new(HashMap::new()));
/// Remove and return all pending requests.
pub fn drain_requests() -> Vec<IpcRequest> {
    let mut queue = PENDING_REQUESTS.lock().unwrap();
    queue.drain(..).collect()
}

/// Complete a pending request's oneshot channel.
pub fn complete_response(id: u64, success: bool, result_json: String) {
    let mut map = PENDING_RESPONSES.lock().unwrap();
    if let Some(tx) = map.remove(&id) {
        let _ = tx.send((success, result_json));
    } else {
        log::warn!("respond_ipc: no pending request for id {id}");
    }
}

/// The fallback deadline for a GDScript-answered request. The poll loop
/// answers in milliseconds; 5 s covers a stalled frame comfortably.
const GDS_RESPONSE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(5);
/// The fallback deadline for `pluginInstall`, whose answer waits on a human
/// reading the review dialog.
const PLUGIN_REVIEW_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(300);
/// The fallback deadline for `paneWait`, whose answer is held until the
/// pattern matches or the *request's own* deadline (up to 60 s) passes —
/// GDScript's `_poll_pending_waits` answers at the later of the two, so the
/// fallback must outlive the method's published ceiling or a slow match is
/// reported as `-32000 timeout waiting for GUI response` (the 5 s default
/// made `pane-wait --timeout-ms 60000` a lie: it could never wait past 5 s).
const PANE_WAIT_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(70);

/// How much longer the server's dispatch backstop waits than the handler's
/// own fallback.
///
/// The fallback must fire first so the client receives a JSON-RPC error; the
/// server budget exists only to free the connection from a wedged handler.
/// The single 30 s connection timeout this replaces did neither: it cut
/// `paneWait` at half its published 60 s and `pluginInstall` at a tenth of
/// its review window, and the client saw a dropped socket.
const DISPATCH_SLACK: std::time::Duration = std::time::Duration::from_secs(5);

/// The server-side dispatch budget for a routed method: its own fallback plus
/// [`DISPATCH_SLACK`], registered with `register_with_timeout`.
fn dispatch_timeout(method_name: &str) -> std::time::Duration {
    fallback_timeout(method_name) + DISPATCH_SLACK
}

/// The fallback deadline for a routed method. Deferred-answer methods
/// (`paneWait`, `pluginInstall`) need deadlines that cover their contracts;
/// everything else answers from the poll loop in milliseconds.
fn fallback_timeout(method_name: &str) -> std::time::Duration {
    match method_name {
        "paneWait" => PANE_WAIT_TIMEOUT,
        "pluginInstall" => PLUGIN_REVIEW_TIMEOUT,
        _ => GDS_RESPONSE_TIMEOUT,
    }
}

/// One request as GDScript receives it, built here rather than in the FFI
/// layer so the shape and the deadline derivation are unit-tested.
#[derive(Debug, PartialEq, Eq)]
pub struct RequestDocument {
    pub id: u64,
    pub method: String,
    pub params: String,
    /// Milliseconds until this request's fallback deadline; 0 once it has
    /// passed. A deferred-answer method reads 0 as "the request is already
    /// gone — do not open a dialog nobody can answer".
    pub timeout_ms: u64,
}

pub fn request_document(req: &IpcRequest) -> RequestDocument {
    request_document_at(req, std::time::Instant::now())
}

fn request_document_at(req: &IpcRequest, now: std::time::Instant) -> RequestDocument {
    RequestDocument {
        id: req.id,
        method: req.method.clone(),
        params: req.params.clone(),
        timeout_ms: req.deadline.saturating_duration_since(now).as_millis() as u64,
    }
}

/// The value a GDScript handler's `(success, payload)` pair becomes.
///
/// A success payload is the handler's JSON. A refusal payload is the flat
/// `{code, message}` error object `WorkspaceIpcHandlers.error` builds — not the
/// old `{"error": {...}}` envelope, which used to arrive stringified and leave
/// the caller with one level of nesting too many to read. The fallback keeps a
/// non-JSON payload from vanishing; it is reported as an application error.
fn handler_outcome(success: bool, result: String) -> Result<serde_json::Value, JsonRpcError> {
    if success {
        return Ok(serde_json::from_str(&result).unwrap_or(serde_json::Value::Null));
    }
    match serde_json::from_str::<JsonRpcError>(&result) {
        Ok(error) => Err(error),
        Err(_) => Err(JsonRpcError::new(-32000, result)),
    }
}

/// Test seam: park the handler in the window between inserting the response
/// sender and publishing the request, so the race harness exercises it
/// deterministically. Compiled out of production builds.
#[cfg(test)]
type BeforePublishHook = Box<dyn FnOnce() + Send>;
#[cfg(test)]
static BEFORE_PUBLISH: Mutex<Option<BeforePublishHook>> = Mutex::new(None);
#[cfg(test)]
type AfterPublishHook = Box<dyn FnOnce() + Send>;
#[cfg(test)]
static AFTER_PUBLISH: Mutex<Option<AfterPublishHook>> = Mutex::new(None);

#[cfg(test)]
fn run_before_publish_hook() {
    let hook = BEFORE_PUBLISH.lock().unwrap().take();
    if let Some(hook) = hook {
        hook();
    }
}

#[cfg(test)]
fn run_after_publish_hook() {
    let hook = AFTER_PUBLISH.lock().unwrap().take();
    if let Some(hook) = hook {
        hook();
    }
}

/// Make a handler that routes a named method through the pending queue.
fn make_gdscript_handler(method: String, timeout: std::time::Duration) -> HandlerFn {
    std::sync::Arc::new(move |params| {
        let params_json = serde_json::to_string(&params).unwrap_or_default();

        static NEXT_ID: Mutex<u64> = Mutex::new(0);
        let id = {
            let mut n = NEXT_ID.lock().unwrap();
            *n += 1;
            *n
        };

        let (tx, rx) = oneshot::channel();

        // Insert the responder *before* publishing the request: `drain_requests`
        // and `complete_response` run concurrently on the Godot main thread, so a
        // drain landing between the two must always find its sender. The reverse
        // order lost the answer (`no pending request for id`) and left the client
        // waiting out the whole fallback (IPC-46).
        {
            let mut map = PENDING_RESPONSES.lock().unwrap();
            map.insert(id, tx);
        }
        #[cfg(test)]
        run_before_publish_hook();
        {
            let mut queue = PENDING_REQUESTS.lock().unwrap();
            queue.push_back(IpcRequest {
                id,
                method: method.clone(),
                params: params_json,
                deadline: std::time::Instant::now() + timeout,
            });
        }
        #[cfg(test)]
        run_after_publish_hook();

        Box::pin(async move {
            match tokio::time::timeout(timeout, rx).await {
                Ok(Ok((success, result))) => handler_outcome(success, result),
                Ok(Err(_)) => Err(gpty_ipc::protocol::JsonRpcError::new(
                    -32000,
                    "internal error: response channel closed",
                )),
                Err(_elapsed) => {
                    // Clean up both the response channel and the queue entry
                    let mut map = PENDING_RESPONSES.lock().unwrap();
                    map.remove(&id);
                    let mut queue = PENDING_REQUESTS.lock().unwrap();
                    queue.retain(|req| req.id != id);
                    Err(gpty_ipc::protocol::JsonRpcError::new(
                        -32000,
                        "timeout waiting for GUI response",
                    ))
                }
            }
        })
    })
}

/// Version handler — responds locally without GDScript involvement.
fn version_handler() -> HandlerFn {
    std::sync::Arc::new(|_params| {
        Box::pin(async move {
            Ok(serde_json::json!({
                "version": gpty_core::BUILD_VERSION,
                "protocol": gpty_ipc::protocol::PROTOCOL_VERSION
            }))
        })
    })
}

/// Shutdown handler — answers the client, then asks the GUI to quit.
///
/// `process::exit(0)` used to run *before* the reply, which cost both ends:
/// the client saw an empty socket and reported `invalid response: empty
/// response` for a stop that had already happened, and the exit skipped every
/// teardown — the workspace and settings saves, and whatever scrollback a
/// pane's writer still held. The reply is now written and the quit runs
/// through the scene tree, so `_exit_tree` does the saving.
///
/// This thread must not quit the tree itself: Godot's SceneTree is
/// single-threaded, so the request is a flag that GDScript polls.
static SHUTDOWN_REQUESTED: AtomicBool = AtomicBool::new(false);

/// Take a pending quit request (true once, then false again).
pub fn take_shutdown_request() -> bool {
    SHUTDOWN_REQUESTED.swap(false, Ordering::Relaxed)
}

/// Why this instance could not serve the pane API, for the GUI to show before
/// it quits (taken once, then gone).
///
/// A control socket that cannot bind means this process is a window with no
/// API: the user would have two workspaces and only one of them reachable,
/// which is exactly the state the bind refusal exists to prevent. The reason
/// travels to GDScript so the window can say what happened instead of
/// vanishing.
static STARTUP_FAILURE: LazyLock<Mutex<Option<String>>> = LazyLock::new(|| Mutex::new(None));

pub fn take_startup_failure() -> Option<String> {
    let mut slot = gpty_core::lock::lock_or_warn(&STARTUP_FAILURE, "startup failure")?;
    slot.take()
}

fn shutdown_handler() -> HandlerFn {
    std::sync::Arc::new(|_params| {
        Box::pin(async move {
            SHUTDOWN_REQUESTED.store(true, Ordering::Relaxed);
            Ok(serde_json::json!({"shutting_down": true}))
        })
    })
}

static STARTED: AtomicBool = AtomicBool::new(false);

/// Ensure the IPC server is started (idempotent).
pub fn ensure_server_started() {
    if !STARTED.swap(true, Ordering::Relaxed) {
        let socket_path = default_socket();
        crate::RUNTIME.spawn(async move {
            start_ipc_server_inner(&socket_path).await;
        });
    }
}

/// Start the IPC server on the given socket path (must run inside the tokio runtime).
pub async fn start_ipc_server_inner(socket_path: &str) {
    let mut server = IpcServer::new(socket_path);
    if let Ok(secret) = std::env::var("GPTY_SECRET")
        && !secret.is_empty()
    {
        server.set_secret(secret);
    }

    // version is handled locally — needed by daemon ensure_running().
    server.register("version", version_handler());
    server.register("shutdown", shutdown_handler());

    // Vault access (`gpty vault search|read`, and the vault MCP tools) is
    // answered here rather than through GDScript: a vault is a directory, not
    // workspace state, and the walk plus the SQLite index are run on the
    // blocking pool so an agent's query cannot stall the frame that polls
    // `drain_ipc_requests`. `vaultSearch` re-indexes changed notes first;
    // neither method writes to the vault.
    server.register("vaultSearch", crate::vault_ipc::search_handler());
    server.register("vaultRead", crate::vault_ipc::read_handler());

    // All other methods route through GDScript.
    let gdscript_methods = [
        "newPane",
        "listPanes",
        "workspaceList",
        "killPane",
        "focusPane",
        "movePane",
        "inject",
        "paneRead",
        "paneStatus",
        "paneView",
        "paneSet",
        "paneSettings",
        "paneRun",
        "paneWait",
        "broadcast",
        "profileSave",
        "profileLoad",
        "profileList",
        "conceptList",
        "conceptToggle",
        // The link graph's authored layer (`gpty vault weight`): the store is
        // the user's `user://link_weights.json`, which only the GUI can
        // resolve, so this one vault method is answered by GDScript rather
        // than beside `vaultSearch`/`vaultRead` in Rust. Display-only.
        "vaultWeight",
        // Deferred-answer methods (see `fallback_timeout`): the plugin
        // install review waits on a human, pane-wait holds until the
        // pattern matches or its own deadline.
        "pluginInstall",
        // A notification, not a request the user drives: `gpty plugin
        // uninstall|enable|disable` fires it after writing the store so a
        // running GUI drops the plugin's profiles live (the refresh is
        // synchronous, so the CLI's answer means the list is up to date).
        "pluginsChanged",
    ];
    for method_name in gdscript_methods {
        // Each routed method carries its own server-side backstop, derived
        // from the same fallback the handler uses (see `dispatch_timeout`).
        server.register_with_timeout(
            method_name,
            make_gdscript_handler(method_name.to_string(), fallback_timeout(method_name)),
            dispatch_timeout(method_name),
        );
    }

    log::info!("IPC server starting on {}", socket_path);
    // A window relaunched by `Restart now` (`--gpty-restart`, GUI-190) starts
    // while its predecessor is still closing its stores, so its bind can be
    // refused for a moment. It waits up to ten seconds for that socket to go;
    // every other launch binds at once. Past the window the refusal is the one
    // below unchanged, so two live windows still cannot orphan each other.
    let restart_handoff = std::env::args().any(|arg| arg == "--gpty-restart");
    let served = if restart_handoff {
        server
            .serve_retrying(std::time::Duration::from_secs(10))
            .await
    } else {
        server.serve().await
    };
    if let Err(e) = served {
        // The server never started, so this instance cannot serve the pane
        // API. Quitting is the correct outcome — a second window whose socket
        // was refused is a workspace nothing can reach — and the reason is
        // recorded for the GUI to show as it goes. `serve()` returns only
        // before the accept loop, so any error here is fatal to the API.
        log::error!("IPC server error: {e}");
        // One short line for the toast (the log above carries the path and the
        // reason): a toast is read at a glance, and `OS.alert` is not an option
        // here — it shells out to zenity/kdialog and *waits for a human*, which
        // hangs a headless run (measured: the smoke's second instance never
        // quit).
        let reason = if e.kind() == std::io::ErrorKind::AlreadyExists {
            "Another gPTY window is already running — this one will close.".to_string()
        } else {
            "gPTY could not start its control socket — this window will close.".to_string()
        };
        if let Some(mut slot) = gpty_core::lock::lock_or_warn(&STARTUP_FAILURE, "startup failure") {
            *slot = Some(reason);
        }
        SHUTDOWN_REQUESTED.store(true, Ordering::Relaxed);
    }
}

/// Return the default socket path for this platform.
pub fn default_socket() -> String {
    transport::default_socket_path()
}

// ── Tests ────────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;
    use serial_test::serial;

    /// Clear all static state between tests.
    fn clear_state() {
        PENDING_REQUESTS.lock().unwrap().clear();
        PENDING_RESPONSES.lock().unwrap().clear();
        *BEFORE_PUBLISH.lock().unwrap() = None;
        *AFTER_PUBLISH.lock().unwrap() = None;
    }

    /// Release a parked handler on drop, wait for its post-publish
    /// acknowledgement, scrub the shared state, and only then disarm both
    /// hooks. The hooks stay armed through the wait: clearing `BEFORE_PUBLISH`
    /// or `AFTER_PUBLISH` first drops the parked handler's `release_rx` or the
    /// acknowledgement's `published_tx`, which would skip the wait and let the
    /// released blocking task race the next test's `clear_state` (dropping the
    /// `JoinHandle` neither waits for nor aborts the blocking task). Only a
    /// handler that never runs pays the `recv_timeout`.
    struct BeforePublishGuard {
        release_tx: Option<std::sync::mpsc::Sender<()>>,
        published_rx: std::sync::mpsc::Receiver<()>,
    }

    impl BeforePublishGuard {
        fn new(
            release_tx: std::sync::mpsc::Sender<()>,
            published_rx: std::sync::mpsc::Receiver<()>,
        ) -> Self {
            Self {
                release_tx: Some(release_tx),
                published_rx,
            }
        }

        fn release(&mut self) {
            if let Some(tx) = self.release_tx.take() {
                tx.send(()).expect("release handler");
            }
        }
    }

    impl Drop for BeforePublishGuard {
        fn drop(&mut self) {
            if let Some(tx) = self.release_tx.take() {
                let _ = tx.send(());
            }
            let _ = self.published_rx.recv_timeout(GDS_RESPONSE_TIMEOUT);
            PENDING_REQUESTS.lock().unwrap().clear();
            PENDING_RESPONSES.lock().unwrap().clear();
            *BEFORE_PUBLISH.lock().unwrap() = None;
            *AFTER_PUBLISH.lock().unwrap() = None;
        }
    }

    // A1. drain_returns_empty_when_no_requests
    #[test]
    #[serial]
    fn drain_returns_empty_when_no_requests() {
        clear_state();
        let result = drain_requests();
        assert!(result.is_empty());
    }

    // A2. drain_returns_all_queued_requests
    #[test]
    #[serial]
    fn drain_returns_all_queued_requests() {
        clear_state();
        {
            let mut queue = PENDING_REQUESTS.lock().unwrap();
            let now = std::time::Instant::now();
            queue.push_back(IpcRequest {
                id: 1,
                method: "newPane".into(),
                params: r#"{"type":"terminal"}"#.into(),
                deadline: now + GDS_RESPONSE_TIMEOUT,
            });
            queue.push_back(IpcRequest {
                id: 2,
                method: "listPanes".into(),
                params: "{}".into(),
                deadline: now + GDS_RESPONSE_TIMEOUT,
            });
        }
        let drained = drain_requests();
        assert_eq!(drained.len(), 2);
        assert_eq!(drained[0].id, 1);
        assert_eq!(drained[0].method, "newPane");
        assert_eq!(drained[1].id, 2);
        assert_eq!(drained[1].method, "listPanes");
        // Queue should be empty after drain
        assert!(PENDING_REQUESTS.lock().unwrap().is_empty());
    }

    // A3. respond_completes_oneshot
    #[tokio::test]
    #[serial]
    async fn respond_completes_oneshot() {
        clear_state();
        let (tx, mut rx) = oneshot::channel();
        {
            let mut map = PENDING_RESPONSES.lock().unwrap();
            map.insert(42, tx);
        }
        complete_response(42, true, r#"{"ok":true}"#.into());
        let (success, json) = rx.try_recv().expect("response should be available");
        assert!(success);
        assert_eq!(json, r#"{"ok":true}"#);
    }

    // A4. respond_unknown_id_does_not_panic
    #[test]
    #[serial]
    fn respond_unknown_id_does_not_panic() {
        clear_state();
        complete_response(999, false, String::new());
        // No assertion needed — the test passes if it doesn't panic.
    }

    // A5. the deferred-answer methods get deadlines that cover their
    // contracts, everything else keeps the poll-loop default
    #[test]
    fn deferred_methods_get_contract_covering_fallbacks() {
        assert_eq!(fallback_timeout("paneWait"), PANE_WAIT_TIMEOUT);
        assert_eq!(fallback_timeout("pluginInstall"), PLUGIN_REVIEW_TIMEOUT);
        assert_eq!(fallback_timeout("newPane"), GDS_RESPONSE_TIMEOUT);
        assert_eq!(fallback_timeout("profileLoad"), GDS_RESPONSE_TIMEOUT);
        assert!(
            PANE_WAIT_TIMEOUT >= std::time::Duration::from_secs(60),
            "the paneWait fallback must outlive the method's own deadline"
        );
        // The server's dispatch backstop must outlive each handler's own
        // fallback, or the fallback never gets to answer: the client would
        // see a dropped connection instead of the JSON-RPC error (the bug a
        // single 30 s connection timeout caused for both held methods).
        for method in ["paneWait", "pluginInstall", "newPane"] {
            assert!(
                dispatch_timeout(method) > fallback_timeout(method),
                "`{method}` must answer at its fallback before the server's budget expires"
            );
        }
        assert!(
            dispatch_timeout("paneWait") > std::time::Duration::from_secs(60),
            "the paneWait backstop must outlive the method's published wait"
        );
        assert!(
            dispatch_timeout("pluginInstall") > std::time::Duration::from_secs(300),
            "the install review backstop must outlive the human-answer window"
        );
    }

    // A6. the drained document carries the request's *remaining* deadline —
    // 0 once it has passed, never a wrapped value
    #[test]
    fn request_document_carries_the_remaining_deadline() {
        let now = std::time::Instant::now();
        let req = IpcRequest {
            id: 7,
            method: "pluginInstall".into(),
            params: r#"{"id":"owner/demo"}"#.into(),
            deadline: now + PLUGIN_REVIEW_TIMEOUT,
        };
        let fresh = request_document_at(&req, now);
        assert_eq!(fresh.id, 7);
        assert_eq!(fresh.method, "pluginInstall");
        assert_eq!(fresh.params, r#"{"id":"owner/demo"}"#);
        assert!(
            fresh.timeout_ms > 299_000 && fresh.timeout_ms <= 300_000,
            "a fresh request reports (nearly) its whole deadline: {}",
            fresh.timeout_ms
        );

        let halfway = request_document_at(&req, now + std::time::Duration::from_secs(100));
        assert!(
            halfway.timeout_ms > 199_000 && halfway.timeout_ms <= 200_000,
            "the deadline is the time remaining, not the configured duration: {}",
            halfway.timeout_ms
        );

        let late = request_document_at(
            &req,
            now + PLUGIN_REVIEW_TIMEOUT + std::time::Duration::from_secs(5),
        );
        assert_eq!(
            late.timeout_ms, 0,
            "an expired request reports 0, not a wrapped value"
        );
    }

    // A7. the queued request's deadline is its method's fallback, so the value
    // the GUI is handed is the one that will actually kill the request — one
    // source of truth, not a second constant in GDScript.
    #[test]
    #[serial]
    fn a_queued_request_carries_its_methods_fallback_deadline() {
        clear_state();
        let handler =
            make_gdscript_handler("pluginInstall".into(), fallback_timeout("pluginInstall"));
        // Invoking the handler queues the request synchronously and returns the
        // future (dropped here; `clear_state` cleans both maps).
        let future = handler(serde_json::json!({"id": "owner/demo"}));
        let drained = drain_requests();
        assert_eq!(drained.len(), 1);
        let doc = request_document(&drained[0]);
        assert_eq!(doc.method, "pluginInstall");
        assert!(
            doc.timeout_ms > 299_000 && doc.timeout_ms <= 300_000,
            "the GUI must be told the review's own deadline: {}",
            doc.timeout_ms
        );
        drop(future);
        clear_state();
    }

    // A8. GDScript refuses a request by sending the flat error object; the
    // edge answers that object as the JSON-RPC error. The old path treated
    // the whole payload as one message string, so a caller read
    // `{"error":{"code":-32000,"message":"Pane 'x' not found"}}` as the text.
    #[test]
    fn a_handler_refusal_keeps_its_code_and_sentence() {
        let error = handler_outcome(
            false,
            r#"{"code":-32602,"message":"`split` must be one of: left, right, top, bottom"}"#
                .into(),
        )
        .unwrap_err();
        assert_eq!(error.code, -32602);
        assert_eq!(
            error.message,
            "`split` must be one of: left, right, top, bottom"
        );
    }

    // A9. A success payload is the handler's JSON. A refusal payload that is
    // not an error object cannot silently pass as one: it becomes a -32000
    // error carrying the text, rather than a success or a dropped answer.
    #[test]
    fn handler_payloads_are_parsed_by_their_outcome() {
        let value = handler_outcome(true, r#"{"matched":true}"#.into()).unwrap();
        assert_eq!(value, serde_json::json!({"matched": true}));
        let error = handler_outcome(false, "not json".into()).unwrap_err();
        assert_eq!(error.code, -32000);
        assert_eq!(error.message, "not json");
    }

    // A10. IPC-46: the responder is inserted before the request is published,
    // so a drain landing between the two still finds its sender. The hook
    // parks the handler in that exact window: the drain must see nothing while
    // the responder already exists, and once the request is published the
    // completion must deliver the answer rather than being dropped as
    // "no pending request".
    #[tokio::test]
    #[serial]
    async fn responder_is_inserted_before_the_request_is_published() {
        clear_state();
        let (parked_tx, parked_rx) = std::sync::mpsc::channel();
        let (release_tx, release_rx) = std::sync::mpsc::channel();
        let (published_tx, published_rx) = std::sync::mpsc::channel();
        let mut guard = BeforePublishGuard::new(release_tx, published_rx);
        *BEFORE_PUBLISH.lock().unwrap() = Some(Box::new(move || {
            parked_tx.send(()).expect("signal parked");
            release_rx.recv().expect("release");
        }));
        *AFTER_PUBLISH.lock().unwrap() = Some(Box::new(move || {
            let _ = published_tx.send(());
        }));
        let handler = make_gdscript_handler("listPanes".into(), fallback_timeout("listPanes"));
        let call = tokio::task::spawn_blocking(move || handler(serde_json::json!({})));
        parked_rx
            .recv_timeout(GDS_RESPONSE_TIMEOUT)
            .expect("handler must reach the publish window");
        let drained = drain_requests();
        assert!(
            drained.is_empty(),
            "the request was published before its responder existed: {drained:?}"
        );
        assert_eq!(
            PENDING_RESPONSES.lock().unwrap().len(),
            1,
            "the responder must already exist while the request is still unpublished"
        );
        guard.release();
        let future = call.await.expect("handler task must join");
        let drained = drain_requests();
        assert_eq!(
            drained.len(),
            1,
            "the released handler publishes its request"
        );
        let request = drained.into_iter().next().unwrap();
        let response = tokio::spawn(future);
        complete_response(request.id, true, r#"{"panes":[]}"#.into());
        let result = tokio::time::timeout(GDS_RESPONSE_TIMEOUT, response)
            .await
            .expect("the response must arrive inside the fallback")
            .expect("response task must join")
            .expect("the handler must answer with the completion, not a timeout");
        assert_eq!(result, serde_json::json!({"panes": []}));
        clear_state();
    }
}

// ── Integration tests (B1-B3) ────────────────────────────────
// These start a real IPC server on a temp socket and verify
// client-server interaction without needing Godot/GDScript.

#[cfg(test)]
mod integration_tests {
    use super::*;
    use gpty_ipc::client::IpcClient;
    use serial_test::serial;
    use std::time::Duration;

    /// Clear process-global pending state so a panicked or timed-out test
    /// cannot poison the next one. Shared state MUST be cleaned in every
    /// exit path (AGENTS.md pitfall).
    fn clear_state() {
        PENDING_REQUESTS.lock().unwrap().clear();
        PENDING_RESPONSES.lock().unwrap().clear();
        *BEFORE_PUBLISH.lock().unwrap() = None;
        *AFTER_PUBLISH.lock().unwrap() = None;
    }

    fn start_test_server(name: &str) -> (tempfile::TempDir, String) {
        let tmp = tempfile::TempDir::new().expect("temp dir");
        let socket_path = tmp
            .path()
            .join(format!("ipc-{name}.sock"))
            .to_str()
            .expect("UTF-8")
            .to_string();
        let sp = socket_path.clone();
        crate::RUNTIME.spawn(async move {
            start_ipc_server_inner(&sp).await;
        });
        std::thread::sleep(Duration::from_millis(100));
        (tmp, socket_path)
    }

    fn make_client(socket_path: &str) -> IpcClient {
        IpcClient::new(socket_path, Duration::from_secs(10))
    }
    // B1: version responds locally without GDScript polling
    #[tokio::test]
    #[serial]
    async fn version_handler_responds_locally() {
        clear_state();
        let (_tmp, socket_path) = start_test_server("b1_version");
        let client = make_client(&socket_path);
        let resp = client
            .call("version", None)
            .await
            .expect("version should succeed");
        let result = resp.result.expect("should have result");
        assert_eq!(result["version"], gpty_core::BUILD_VERSION);
        assert_eq!(
            result["protocol"],
            gpty_ipc::protocol::PROTOCOL_VERSION,
            "the wire value comes from the one definition"
        );
    }
    // B4: a bind refused because another instance holds the socket must leave
    // this process asking to quit, with a reason the GUI can show — the
    // alternative is a second window whose workspace nothing can reach.
    #[cfg(unix)]
    #[tokio::test]
    #[serial]
    async fn a_refused_bind_records_the_failure_and_asks_to_quit() {
        let tmp = tempfile::TempDir::new().expect("temp dir");
        let socket_path = tmp
            .path()
            .join("refused.sock")
            .to_str()
            .expect("UTF-8")
            .to_string();
        // A live listener stands in for the other instance.
        let live = tokio::net::UnixListener::bind(&socket_path).expect("bind");

        // Returns as soon as `serve()` refuses, so no polling is needed.
        start_ipc_server_inner(&socket_path).await;

        assert!(
            take_shutdown_request(),
            "a refused bind must ask the GUI to quit"
        );
        let reason = take_startup_failure().unwrap_or_default();
        assert!(
            reason.contains("Another gPTY window is already running"),
            "the reason must name the cause, got: {reason}"
        );
        assert!(
            reason.contains("this one will close"),
            "the reason is the line the user reads before the window goes, got: {reason}"
        );
        assert!(
            take_startup_failure().is_none(),
            "the reason is taken once, like the quit request"
        );
        let flag = take_shutdown_request();
        assert!(
            !flag,
            "the quit request is single-shot too, so a shown dialog cannot re-trigger"
        );

        drop(live);
    }

    // B2: GDScript-routed method times out without polling
    #[tokio::test]
    #[serial]
    async fn gdscript_method_times_out() {
        clear_state();
        let (_tmp, socket_path) = start_test_server("b2_timeout");
        let client = make_client(&socket_path);
        let resp = client
            .call("listPanes", None)
            .await
            .expect("should get response");
        assert!(resp.result.is_none(), "expected error, not success");
        let err = resp.error.expect("should have error");
        assert_eq!(err.code, -32000);
        assert!(err.message.contains("timeout"));
    }

    // B3: GDScript roundtrip via pending queue
    #[tokio::test]
    #[serial]
    async fn gdscript_roundtrip_via_queue() {
        clear_state();
        let (_tmp, socket_path) = start_test_server("b3_roundtrip");
        let client_path = socket_path.clone();

        // Spawn client call in background
        let handle = tokio::spawn(async move {
            let c = IpcClient::new(&client_path, Duration::from_secs(10));
            c.call("newPane", Some(serde_json::json!({"type": "terminal"})))
                .await
                .expect("newPane should get response")
        });

        // Poll for the pending request
        let request = loop {
            let drained = drain_requests();
            if let Some(req) = drained.into_iter().next() {
                break req;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        };
        assert_eq!(request.method, "newPane");

        // Simulate GDScript responding
        complete_response(
            request.id,
            true,
            r#"{"pane_id":"T1","type":"terminal"}"#.into(),
        );

        let resp = handle.await.expect("client task should complete");
        assert!(resp.error.is_none());
        let result = resp.result.expect("should have result");
        assert_eq!(result["pane_id"], "T1");
        assert_eq!(result["type"], "terminal");
    }
}
