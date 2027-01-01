//! JSON-RPC over IPC client.
//!
//! Connects to a running gpty IPC server, sends a single
//! JSON-RPC request, and reads back the response.

use std::io;
use std::time::Duration;

use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};

use crate::protocol::{JsonRpcError, Request, Response};
use crate::transport;

/// Maximum response line length in bytes, newline excluded.
///
/// A peer named by `GPTY_SOCKET` is only pre-validated, and `read_line` grows
/// its string until a newline arrives, so the response is read through the
/// same `take` bound as the server's `MAX_REQUEST_LEN`. 8 MiB covers the
/// largest legitimate answer (a 1 MiB vault note JSON-escaped, a 2000-row
/// pane read) and matches the Inspector's assembled-answer cap.
const MAX_RESPONSE_LEN: usize = 8 * 1024 * 1024;

/// Errors returned by `IpcClient::call()`.
#[derive(Debug, thiserror::Error)]
pub enum ClientError {
    #[error("connection error: {0}")]
    Connection(#[from] io::Error),

    #[error("request timed out after {0:?}")]
    Timeout(Duration),

    #[error("invalid response: {0}")]
    InvalidResponse(String),

    #[error("rpc error {code}: {message}")]
    RpcError {
        code: i64,
        message: String,
        #[source]
        data: Option<Box<dyn std::error::Error + Send + Sync>>,
    },
}

impl ClientError {
    /// Extract the JSON-RPC error details from a `Response` that has `error: Some(...)`.
    pub fn from_rpc_error(err: JsonRpcError) -> Self {
        ClientError::RpcError {
            code: err.code,
            message: err.message,
            data: None,
        }
    }
}

/// A client for the gpty IPC server.
pub struct IpcClient {
    socket_path: String,
    timeout: Duration,
    secret: Option<String>,
}

impl IpcClient {
    /// Create a new client.
    ///
    /// `socket_path` is the platform-specific socket address.
    /// `timeout` is the connection + read timeout.
    pub fn new(socket_path: impl Into<String>, timeout: Duration) -> Self {
        let secret = std::env::var("GPTY_SECRET").ok().filter(|s| !s.is_empty());
        Self {
            socket_path: socket_path.into(),
            timeout,
            secret,
        }
    }

    /// Connect to the default socket path.
    pub fn with_default_socket(timeout: Duration) -> Self {
        Self::new(transport::default_socket_path(), timeout)
    }

    /// A client for the same endpoint and secret with a different timeout.
    ///
    /// `pane-wait` is the one command whose response is held by the server
    /// (until the pattern matches or the wait's own deadline passes, up to
    /// 60 s), while the global `--timeout` is a connection budget. Deriving
    /// the wait client from the dispatched one keeps whatever endpoint the
    /// CLI resolved (`--socket`, `GPTY_SOCKET`, or the platform default) —
    /// building it from scratch is what made `pane-wait --socket <path>`
    /// silently ignore the flag.
    pub fn with_timeout(&self, timeout: Duration) -> Self {
        Self {
            socket_path: self.socket_path.clone(),
            timeout,
            secret: self.secret.clone(),
        }
    }

    /// Send a JSON-RPC request and return the parsed response.
    ///
    /// The `params` value is serialized as the request's `params` field.
    /// On success returns the full `Response` — callers should inspect
    /// `result` or `error`.
    pub async fn call(
        &self,
        method: &str,
        params: Option<serde_json::Value>,
    ) -> Result<Response, ClientError> {
        use std::sync::atomic::{AtomicU64, Ordering};
        static NEXT_ID: AtomicU64 = AtomicU64::new(1);
        let counter = NEXT_ID.fetch_add(1, Ordering::Relaxed);

        let req = Request {
            jsonrpc: "2.0".into(),
            id: Some(counter),
            method: method.to_string(),
            params,
            gpty_secret: self.secret.clone(),
        };

        let json = serde_json::to_string(&req).map_err(|e| {
            ClientError::InvalidResponse(format!("failed to serialize request: {e}"))
        })?;

        // Refuse insecure socket files before sending anything (including
        // GPTY_SECRET) — guards against GPTY_SOCKET env hijacking.
        transport::validate_socket_path(&self.socket_path).map_err(ClientError::Connection)?;

        // Connect with timeout.
        let connect_fut = transport::connect(&self.socket_path);
        let mut stream = tokio::time::timeout(self.timeout, connect_fut)
            .await
            .map_err(|_| ClientError::Timeout(self.timeout))?
            .map_err(ClientError::Connection)?;

        // Write request.
        tokio::time::timeout(self.timeout, async {
            stream.write_all(json.as_bytes()).await?;
            stream.write_all(b"\n").await?;
            Ok::<_, io::Error>(())
        })
        .await
        .map_err(|_| ClientError::Timeout(self.timeout))?
        .map_err(ClientError::Connection)?;

        // Read response, bounded to MAX_RESPONSE_LEN bytes so a peer that
        // streams without a newline cannot grow `line` past the bound.
        let (reader, _writer) = tokio::io::split(stream);
        let mut buf_reader = BufReader::new(reader);
        let mut line = String::new();

        let mut limited = (&mut buf_reader).take(MAX_RESPONSE_LEN as u64 + 1);
        tokio::time::timeout(self.timeout, limited.read_line(&mut line))
            .await
            .map_err(|_| ClientError::Timeout(self.timeout))?
            .map_err(ClientError::Connection)?;
        if !line.ends_with('\n') && line.len() == MAX_RESPONSE_LEN + 1 {
            return Err(ClientError::InvalidResponse(format!(
                "response exceeds {MAX_RESPONSE_LEN} bytes"
            )));
        }

        let line = line.trim().to_string();
        if line.is_empty() {
            return Err(ClientError::InvalidResponse("empty response".into()));
        }

        let resp: Response = serde_json::from_str(&line)
            .map_err(|e| ClientError::InvalidResponse(format!("failed to parse response: {e}")))?;

        Ok(resp)
    }
}

// ── Tests ────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn client_creation() {
        // The constructor reads the environment; hold the shared lock so the
        // read cannot race a concurrent set/remove (test_env module docs).
        let _env = crate::test_env::lock();
        let client = IpcClient::new("/tmp/test.sock", Duration::from_secs(5));
        assert_eq!(client.socket_path, "/tmp/test.sock");
        assert_eq!(client.timeout, Duration::from_secs(5));
    }

    #[test]
    fn client_default_socket() {
        // The constructor reads the environment; hold the shared lock so the
        // read cannot race a concurrent set/remove (test_env module docs).
        let _env = crate::test_env::lock();
        let client = IpcClient::with_default_socket(Duration::from_secs(1));
        assert!(!client.socket_path.is_empty());
    }

    #[test]
    fn client_error_display() {
        let err = ClientError::InvalidResponse("bad json".into());
        assert!(err.to_string().contains("bad json"));
    }

    #[cfg(unix)]
    mod unix {
        use std::os::unix::fs::PermissionsExt;

        use super::*;
        use crate::server::IpcServer;

        /// Bind a one-shot Unix server that writes `reply` as soon as a client
        /// connects, and return its validated socket path.
        fn reply_server(tmp: &tempfile::TempDir, name: &str, reply: Vec<u8>) -> String {
            let socket_path = tmp.path().join(name).to_str().expect("UTF-8").to_string();
            let listener = tokio::net::UnixListener::bind(&socket_path).expect("bind");
            std::fs::set_permissions(&socket_path, std::fs::Permissions::from_mode(0o600))
                .expect("socket mode");
            tokio::spawn(async move {
                let Ok((mut stream, _)) = listener.accept().await else {
                    return;
                };
                let _ = stream.write_all(&reply).await;
            });
            socket_path
        }

        /// A valid response line whose JSON is space-padded to `content_len`
        /// bytes (the newline follows outside the cap).
        fn response_padded_to(content_len: usize) -> Vec<u8> {
            let mut reply = br#"{"jsonrpc":"2.0","id":1,"result":{"ok":true}}"#.to_vec();
            assert!(reply.len() <= content_len);
            reply.resize(content_len, b' ');
            reply.push(b'\n');
            reply
        }

        fn test_client(socket_path: &str) -> IpcClient {
            // The constructor reads the environment; hold the shared lock so
            // the read cannot race a concurrent set/remove (test_env module docs).
            let _env = crate::test_env::lock();
            IpcClient::new(socket_path.to_string(), Duration::from_secs(5))
        }

        #[tokio::test]
        async fn client_server_round_trip() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let socket_path = tmp
                .path()
                .join("client-round-trip.sock")
                .to_str()
                .expect("UTF-8")
                .to_string();

            let mut server = IpcServer::new(&socket_path);
            server.register(
                "greet",
                std::sync::Arc::new(|params| {
                    Box::pin(async move {
                        let name = params
                            .get("name")
                            .and_then(|v| v.as_str())
                            .unwrap_or("world");
                        Ok(serde_json::json!({"greeting": format!("hello, {name}")}))
                    })
                }),
            );

            let server_path = socket_path.clone();
            tokio::spawn(async move {
                let _ = server.serve().await;
            });

            tokio::time::sleep(Duration::from_millis(200)).await;

            // The constructor reads the environment; hold the shared lock
            // (readers serialize against writers, test_env), scoped so the
            // guard is not held across the await.
            let client = {
                let _env = crate::test_env::lock();
                IpcClient::new(&server_path, Duration::from_secs(5))
            };
            let resp = client
                .call("greet", Some(serde_json::json!({"name": "gpty"})))
                .await
                .unwrap();

            assert!(resp.error.is_none());
            assert_eq!(
                resp.result.unwrap(),
                serde_json::json!({"greeting": "hello, gpty"})
            );
        }

        #[tokio::test]
        async fn client_authenticates_with_secret() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let socket_path = tmp
                .path()
                .join("client-secret.sock")
                .to_str()
                .expect("UTF-8")
                .to_string();

            let mut server = IpcServer::new(&socket_path);
            server.set_secret("s3cret".into());
            server.register(
                "greet",
                std::sync::Arc::new(|_params| {
                    Box::pin(async move { Ok(serde_json::json!({"greeting": "hello"})) })
                }),
            );

            let server_path = socket_path.clone();
            tokio::spawn(async move {
                let _ = server.serve().await;
            });

            tokio::time::sleep(Duration::from_millis(200)).await;

            // GPTY_SECRET is process-global: the shared env guard serializes
            // this against every other test that mutates the environment, and
            // dropping it restores the previous value (none here), so a panic
            // cannot leak the secret into the rest of a parallel run.
            let secret = crate::test_env::EnvVar::set("GPTY_SECRET", "s3cret");
            let client = IpcClient::new(&server_path, Duration::from_secs(5));
            let resp = client.call("greet", None).await.unwrap();
            assert!(resp.error.is_none());

            // Without the env var, a fresh client fails with UNAUTHORIZED.
            drop(secret);
            // The constructor reads the environment; hold the shared lock
            // (readers serialize against writers, test_env), scoped so the
            // guard is not held across the await.
            let client = {
                let _env = crate::test_env::lock();
                IpcClient::new(&server_path, Duration::from_secs(5))
            };
            let resp = client.call("greet", None).await.unwrap();
            let err = resp.error.unwrap();
            assert_eq!(err.code, JsonRpcError::UNAUTHORIZED);
        }

        #[tokio::test]
        async fn client_refuses_absent_socket_in_world_writable_dir() {
            use std::os::unix::fs::PermissionsExt;
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let dir = tmp.path().join("shared");
            std::fs::create_dir(&dir).unwrap();
            std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o777)).unwrap();
            let path = dir.join("client-shared.sock");
            // The constructor reads the environment; hold the shared lock
            // (readers serialize against writers, test_env), scoped so the
            // guard is not held across the await.
            let client = {
                let _env = crate::test_env::lock();
                IpcClient::new(path.to_str().expect("UTF-8"), Duration::from_secs(1))
            };
            let err = client
                .call("listPanes", None)
                .await
                .expect_err("absent socket in a shared directory must be refused");
            match err {
                ClientError::Connection(e) => {
                    assert_eq!(e.kind(), std::io::ErrorKind::PermissionDenied);
                }
                other => panic!("expected a connection refusal, got {other:?}"),
            }
        }

        #[tokio::test]
        async fn client_timeout() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let socket_path = tmp
                .path()
                .join("client-timeout.sock")
                .to_str()
                .expect("UTF-8")
                .to_string();
            // The constructor reads the environment; hold the shared lock
            // (readers serialize against writers, test_env), scoped so the
            // guard is not held across the await.
            let client = {
                let _env = crate::test_env::lock();
                IpcClient::new(&socket_path, Duration::from_millis(100))
            };
            let result = client.call("version", None).await;
            assert!(result.is_err());
        }

        #[tokio::test]
        async fn client_refuses_endless_response_without_newline() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let socket_path = tmp
                .path()
                .join("client-endless.sock")
                .to_str()
                .expect("UTF-8")
                .to_string();
            let listener = tokio::net::UnixListener::bind(&socket_path).expect("bind");
            std::fs::set_permissions(&socket_path, std::fs::Permissions::from_mode(0o600))
                .expect("socket mode");
            tokio::spawn(async move {
                let Ok((mut stream, _)) = listener.accept().await else {
                    return;
                };
                let chunk = vec![b'x'; 64 * 1024];
                loop {
                    if stream.write_all(&chunk).await.is_err() {
                        break;
                    }
                }
            });

            let client = test_client(&socket_path);
            let err = client
                .call("version", None)
                .await
                .expect_err("an endless response line must be refused");
            match err {
                ClientError::InvalidResponse(msg) => {
                    assert!(msg.contains("exceeds"), "error must name the cap: {msg}");
                    assert!(
                        msg.contains(&MAX_RESPONSE_LEN.to_string()),
                        "error must name the limit: {msg}"
                    );
                }
                other => panic!("expected the response cap to refuse the line, got {other:?}"),
            }
        }

        #[tokio::test]
        async fn client_refuses_response_over_the_cap() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let socket_path = reply_server(
                &tmp,
                "client-over-cap.sock",
                response_padded_to(MAX_RESPONSE_LEN + 1),
            );
            let client = test_client(&socket_path);
            let err = client
                .call("version", None)
                .await
                .expect_err("a response over the cap must be refused");
            match err {
                ClientError::InvalidResponse(msg) => {
                    assert!(msg.contains("exceeds"), "error must name the cap: {msg}");
                    assert!(
                        msg.contains(&MAX_RESPONSE_LEN.to_string()),
                        "error must name the limit: {msg}"
                    );
                }
                other => panic!("expected the response cap refusal, got {other:?}"),
            }
        }

        #[tokio::test]
        async fn client_accepts_response_at_the_cap() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let socket_path = reply_server(
                &tmp,
                "client-at-cap.sock",
                response_padded_to(MAX_RESPONSE_LEN),
            );
            let client = test_client(&socket_path);
            let resp = client
                .call("version", None)
                .await
                .expect("a response line at the cap is valid");
            assert!(resp.error.is_none());
            assert_eq!(resp.result, Some(serde_json::json!({"ok": true})));
        }
    }
}
