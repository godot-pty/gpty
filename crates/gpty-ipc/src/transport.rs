//! Platform abstraction for the IPC transport layer.
//!
//! Provides a unified `connect()` function that returns a
//! `Box<dyn IpcTransport>` for the current platform (Unix domain
//! socket on Linux/macOS, named pipe on Windows).

use std::io;
#[cfg(unix)]
use std::path::Path;

/// Marker trait for any async-readable, async-writable, sendable,
/// unpinned stream — automatically implemented for things that
/// already satisfy the bounds.
pub trait IpcTransport: tokio::io::AsyncRead + tokio::io::AsyncWrite + Send + Unpin {}

impl<T> IpcTransport for T where T: tokio::io::AsyncRead + tokio::io::AsyncWrite + Send + Unpin {}

// ── Platform connection ──────────────────────────────────

#[cfg(unix)]
pub async fn connect_unix(path: &Path) -> io::Result<tokio::net::UnixStream> {
    tokio::net::UnixStream::connect(path).await
}

#[cfg(windows)]
pub async fn connect_named_pipe(
    path: &str,
) -> io::Result<tokio::net::windows::named_pipe::NamedPipeClient> {
    // On Windows, named pipes are used instead of Unix sockets.
    tokio::net::windows::named_pipe::ClientOptions::new().open(path)
}

/// Open a connection to the running gpty IPC socket.
///
/// The `socket_path` is the platform-specific socket address.
pub async fn connect(socket_path: &str) -> io::Result<Box<dyn IpcTransport>> {
    #[cfg(unix)]
    {
        let stream = connect_unix(Path::new(socket_path)).await?;
        Ok(Box::new(stream))
    }
    #[cfg(windows)]
    {
        let stream = connect_named_pipe(socket_path).await?;
        Ok(Box::new(stream))
    }
    #[cfg(not(any(unix, windows)))]
    {
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "unsupported platform for IPC transport",
        ))
    }
}

// ── Default socket path ──────────────────────────────────

/// True when `path` is a directory owned by `uid` with no group/other access.
#[cfg(unix)]
fn is_secure_runtime_dir(path: &str, uid: u32) -> bool {
    use std::os::unix::fs::MetadataExt;
    match std::fs::metadata(path) {
        Ok(m) => m.is_dir() && m.uid() == uid && m.mode() & 0o077 == 0,
        Err(_) => false,
    }
}

/// True when `path` is a directory owned by `uid` that group and others cannot
/// write to.
///
/// Used for the parent of an absent socket: squatting the socket name means
/// creating an entry in that directory, which only needs write permission
/// (read and traverse bits such as the common `0755` home directory do not
/// allow it; the sticky bit does not stop creating a new name either).
#[cfg(unix)]
fn is_safe_socket_parent(path: &str, uid: u32) -> bool {
    use std::os::unix::fs::MetadataExt;
    match std::fs::metadata(path) {
        Ok(m) => m.is_dir() && m.uid() == uid && m.mode() & 0o022 == 0,
        Err(_) => false,
    }
}

/// Returns the default IPC socket path for the current platform.
///
/// Respects the `GPTY_SOCKET` environment variable if set (explicit
/// override; bypasses directory validation).
///
/// Resolution order: a per-user *runtime* directory first — `$XDG_RUNTIME_DIR`
/// then `/run/user/<uid>` on Linux, `$TMPDIR` on macOS — each accepted only when
/// it is user-owned and inaccessible to group/other. Then a private state
/// directory of our own ([`private_state_dir`]). Only then the session temp
/// directory: `/tmp/gpty-<uid>.sock` is predictable in a world-writable place,
/// so another user can hold the path and deny the control surface (an absent
/// path in a world-writable directory is refused by the client, and an
/// existing socket's owner and mode are validated, so it is denial of service
/// and not a spoof). Windows:
/// `\\.\pipe\gpty`, whose namespace the creating user's ACL covers.
pub fn default_socket_path() -> String {
    if let Ok(val) = std::env::var("GPTY_SOCKET")
        && !val.is_empty()
    {
        #[cfg(unix)]
        {
            if val.starts_with('/') {
                return val;
            }
            log::warn!("ignoring relative GPTY_SOCKET path ({val}); using default resolution");
        }
        #[cfg(not(unix))]
        return val;
    }

    #[cfg(target_os = "linux")]
    {
        // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
        let uid = unsafe { libc::geteuid() };
        if let Ok(dir) = std::env::var("XDG_RUNTIME_DIR")
            && dir.starts_with('/')
            && is_secure_runtime_dir(&dir, uid)
        {
            return format!("{dir}/gpty.sock");
        }
        let run_user = format!("/run/user/{uid}");
        if is_secure_runtime_dir(&run_user, uid) {
            return format!("{run_user}/gpty.sock");
        }
        fallback_socket_path(uid)
    }

    #[cfg(target_os = "macos")]
    {
        // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
        let uid = unsafe { libc::geteuid() };
        let tmp = std::env::var("TMPDIR").unwrap_or_else(|_| "/tmp".into());
        if is_secure_runtime_dir(&tmp, uid) {
            return format!("{tmp}/gpty.sock");
        }
        fallback_socket_path(uid)
    }

    #[cfg(windows)]
    {
        r"\\.\pipe\gpty".into()
    }

    // Other Unix platforms: no runtime directory convention is wired up, so a
    // private state directory is the first stop and the shared temp the last.
    #[cfg(all(unix, not(any(target_os = "linux", target_os = "macos"))))]
    {
        fallback_socket_path(unsafe { libc::geteuid() })
    }

    // Targets with neither a Unix socket nor a named pipe (wasm and friends):
    // a path is still the honest answer, even though nothing can bind it.
    #[cfg(not(any(unix, windows)))]
    {
        "/tmp/gpty.sock".into()
    }
}

/// A private state directory this user owns, for the fallback socket.
///
/// `$XDG_STATE_HOME/gpty` when set to an absolute path, else
/// `$HOME/.local/state/gpty`. The directory is created when missing, tightened
/// to 0700 when it exists but is lax (only if it is *ours* — another user's
/// directory is not ours to chmod), and validated with the same rule as a
/// runtime directory before it is used. `None` when neither variable names a
/// usable absolute path, which leaves the shared temp path as the documented
/// last resort.
///
/// This exists because the shared-`/tmp` fallback is squattable: a predictable
/// path in a world-writable directory lets another user hold the control
/// socket's name and deny service. Removing that needs a directory nobody else
/// can write to, not a less guessable filename — the client has to derive the
/// same path, so it cannot be random.
#[cfg(unix)]
fn private_state_dir(uid: u32) -> Option<std::path::PathBuf> {
    xdg_dir("XDG_STATE_HOME", ".local/state", uid)
}

#[cfg(unix)]
fn xdg_dir(env_var: &str, home_suffix: &str, uid: u32) -> Option<std::path::PathBuf> {
    use std::os::unix::fs::MetadataExt;
    use std::os::unix::fs::PermissionsExt;

    let candidates = [
        std::env::var(env_var)
            .ok()
            .filter(|value| value.starts_with('/'))
            .map(|value| std::path::PathBuf::from(value).join("gpty")),
        std::env::var("HOME")
            .ok()
            .filter(|value| value.starts_with('/'))
            .map(|value| {
                std::path::PathBuf::from(value)
                    .join(home_suffix)
                    .join("gpty")
            }),
    ];

    for dir in candidates.into_iter().flatten() {
        if !dir.exists() && std::fs::create_dir_all(&dir).is_err() {
            continue;
        }
        let Ok(meta) = std::fs::metadata(&dir) else {
            continue;
        };
        // Tighten only what is ours; a directory we do not own is skipped and
        // the next candidate (or the shared temp path) is used instead.
        if meta.uid() == uid && meta.mode() & 0o077 != 0 {
            let _ = std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700));
        }
        if is_secure_runtime_dir(&dir.to_string_lossy(), uid) {
            return Some(dir);
        }
    }
    None
}

/// The per-user directory gpty keeps mutable state in —
/// `$XDG_STATE_HOME/gpty` or `~/.local/state/gpty` on Unix, created 0700 and
/// validated exactly like the socket's private state directory;
/// `%LOCALAPPDATA%\gpty` on Windows. `None` when no usable path can be
/// derived, and callers decide what that means for their feature.
pub fn state_dir() -> Option<std::path::PathBuf> {
    #[cfg(unix)]
    {
        // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
        private_state_dir(unsafe { libc::geteuid() })
    }
    #[cfg(windows)]
    {
        local_app_data()
    }
    #[cfg(not(any(unix, windows)))]
    {
        None
    }
}

/// The per-user directory gpty keeps installed data in —
/// `$XDG_DATA_HOME/gpty` or `~/.local/share/gpty` on Unix, created and
/// tightened with the same rules as [`state_dir`]; `%LOCALAPPDATA%\gpty` on
/// Windows (which has no data/state split). The CLI's plugin content lives
/// under here.
pub fn data_dir() -> Option<std::path::PathBuf> {
    #[cfg(unix)]
    {
        // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
        xdg_dir("XDG_DATA_HOME", ".local/share", unsafe { libc::geteuid() })
    }
    #[cfg(windows)]
    {
        local_app_data()
    }
    #[cfg(not(any(unix, windows)))]
    {
        None
    }
}

/// `%LOCALAPPDATA%\gpty` — the Windows per-user app-data directory, the one
/// place both the store and the installed content go (Windows has no
/// data/state split).
///
/// Created on first use, the same contract as the Unix `private_state_dir`:
/// `state_dir()` is called by stores that only want to open a file inside it
/// (`vaults.db`, the recovery copies, the plugin store), and one of them
/// forgetting to create the parent made the vault index fail on a fresh
/// Windows profile with `unable to open database file`. The smoke hid it by
/// seeding a plugin record first.
#[cfg(windows)]
fn local_app_data() -> Option<std::path::PathBuf> {
    local_app_dir(&std::env::var("LOCALAPPDATA").ok()?)
}

/// The shared part of [`local_app_data`], testable off Windows.
#[cfg(any(windows, test))]
fn local_app_dir(base: &str) -> Option<std::path::PathBuf> {
    if base.is_empty() {
        return None;
    }
    let dir = std::path::PathBuf::from(base).join("gpty");
    std::fs::create_dir_all(&dir).ok()?;
    Some(dir)
}

/// The socket path used when no per-user runtime directory is available.
///
/// A private state directory when one can be had ([`private_state_dir`]),
/// otherwise the uid-suffixed path in the session temp directory. That last
/// resort is squattable — predictable in a world-writable place — so anything
/// above it is tried first; the client validates an existing socket's owner
/// and mode before use and refuses an absent path whose containing directory
/// is not private, so squatting can deny the control surface but never become
/// a way in.
#[cfg(unix)]
fn fallback_socket_path(uid: u32) -> String {
    match private_state_dir(uid) {
        Some(dir) => format!("{}/gpty.sock", dir.display()),
        None => format!("/tmp/gpty-{uid}.sock"),
    }
}

/// Returns the dedicated local socket for passive agent semantic events.
///
/// This socket deliberately does not honor `GPTY_SOCKET`: event producers
/// receive its exact path through a per-terminal trusted environment variable.
pub fn default_event_socket_path() -> String {
    let control = default_socket_path();
    if let Some(prefix) = control.strip_suffix(".sock") {
        format!("{prefix}-events.sock")
    } else {
        format!("{control}-events")
    }
}

/// Validate a Unix-domain socket path before connecting to it.
///
/// Guards against `GPTY_SOCKET` env hijacking: an attacker who controls a
/// victim's environment could point the CLI/MCP at a fake socket, which
/// would receive every command (and `GPTY_SECRET`, if set). A legitimate
/// gpty socket is owned by the current user and inaccessible to
/// group/other (the server chmods it 0600).
///
/// A missing file is accepted only when its containing directory is owned by
/// this user and not writable by group or others ([`is_safe_socket_parent`]):
/// the socket may not exist yet (the daemon auto-spawns the GUI), but an
/// absent path in a group/other-writable directory could be bound by another
/// user between this check and `connect` and would receive the request (and
/// `GPTY_SECRET`), so it is refused.
pub fn validate_socket_path(path: &str) -> io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::{FileTypeExt, MetadataExt};
        if !path.starts_with('/') {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "refusing relative GPTY_SOCKET path",
            ));
        }
        // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
        let uid = unsafe { libc::geteuid() };
        let meta = match std::fs::metadata(path) {
            Ok(m) => m,
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                let dir = Path::new(path).parent().and_then(Path::to_str);
                if dir.is_some_and(|dir| is_safe_socket_parent(dir, uid)) {
                    return Ok(());
                }
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "refusing to connect: missing GPTY_SOCKET in a directory that is writable by group or others",
                ));
            }
            Err(e) => {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    format!("refusing to connect: cannot inspect GPTY_SOCKET: {e}"),
                ));
            }
        };
        if !meta.file_type().is_socket() {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "refusing to connect: GPTY_SOCKET is not a socket",
            ));
        }
        if meta.uid() != uid {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "refusing to connect: GPTY_SOCKET owned by another user (possible env hijack)",
            ));
        }
        if meta.mode() & 0o077 != 0 {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "refusing to connect: GPTY_SOCKET permissions too open (possible env hijack)",
            ));
        }
    }
    #[cfg(not(unix))]
    let _ = path;
    Ok(())
}

/// Validate a GUI binary path before spawning it (GPTY_GUI override).
///
/// True when the path is an absolute, regular file that is not writable by
/// group or others and whose owner the shared rule trusts
/// (`gpty_core::pty::validate_executable_file`): this user, root, or the
/// overflow UID of a namespace that leaves host root unmapped. A package
/// manager's copy under `/usr/bin`, `/opt` or `/Applications` is root-owned,
/// and a keep-id container's is nobody — both used to be refused.
///
/// The ancestor walk is deliberately not part of it: `GPTY_GUI` is the user's
/// own choice, and `/Applications` is group-writable on macOS, so the walk
/// would refuse a normal bundle. Untrusted saved data never reaches this
/// function.
pub fn validate_gui_binary(path: &std::path::Path) -> bool {
    gpty_core::pty::validate_executable_file(path).is_ok()
}

// ── Tests ────────────────────────────────────────────────

#[cfg(test)]
mod tests {
    use super::*;

    /// Sets or clears environment variables through the shared test-env
    /// guard (`crate::test_env`) — see that module for why every test module
    /// that touches `std::env` uses the same lock.
    use crate::test_env::EnvVar;
    #[cfg(unix)]
    use crate::test_env::EnvVars;

    /// The Windows state directory must exist by the time `state_dir()`
    /// returns it: a store opens its database inside without creating the
    /// parent, and the vault index failed on a fresh profile when nothing
    /// else had made it.
    #[test]
    fn local_app_dir_is_created_on_first_use() {
        let tmp = tempfile::TempDir::new().expect("temp dir");
        let base = tmp.path().join("localappdata");
        let dir = local_app_dir(base.to_str().expect("temp dir is UTF-8"))
            .expect("a writable temp base must be usable");
        assert!(dir.is_dir(), "the gpty state directory must be created");
        assert_eq!(dir, base.join("gpty"));
        assert_eq!(local_app_dir(""), None, "an empty LOCALAPPDATA is unusable");
    }

    #[test]
    fn default_socket_path_is_non_empty() {
        // Readers hold the shared lock too: this read must not race a
        // concurrent set/remove (test_env module docs).
        let _env = crate::test_env::lock();
        let path = default_socket_path();
        assert!(!path.is_empty());
    }

    #[test]
    fn env_var_overrides_default() {
        let _env = EnvVar::set("GPTY_SOCKET", "/custom/path.sock");
        assert_eq!(default_socket_path(), "/custom/path.sock");
    }

    #[test]
    fn env_var_empty_falls_back() {
        let _env = EnvVar::set("GPTY_SOCKET", "");
        let path = default_socket_path();
        assert!(!path.is_empty());
        assert_ne!(path, "");
    }

    #[cfg(unix)]
    mod socket_validation {
        use super::*;
        use std::os::unix::fs::PermissionsExt;

        fn tmp_socket(mode: u32) -> (tempfile::TempDir, std::path::PathBuf) {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let path = tmp.path().join(format!("val-test-{mode}"));
            let listener = std::os::unix::net::UnixListener::bind(&path).unwrap();
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(mode)).unwrap();
            drop(listener);
            (tmp, path)
        }

        #[test]
        fn insecure_mode_socket_rejected() {
            let (_tmp, path) = tmp_socket(0o666);
            assert!(validate_socket_path(path.to_str().unwrap()).is_err());
        }

        #[test]
        fn secure_mode_socket_accepted() {
            let (_tmp, path) = tmp_socket(0o600);
            assert!(validate_socket_path(path.to_str().unwrap()).is_ok());
        }

        #[test]
        fn missing_file_in_private_dir_is_ok() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            // `TempDir` is created 0700 and owned by this test's uid.
            let path = tmp.path().join("val-missing.sock");
            assert!(validate_socket_path(path.to_str().unwrap()).is_ok());
        }

        #[test]
        fn missing_file_in_world_writable_dir_rejected() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let dir = tmp.path().join("shared");
            std::fs::create_dir(&dir).unwrap();
            std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o777)).unwrap();
            let path = dir.join("val-missing.sock");
            let err = validate_socket_path(path.to_str().unwrap())
                .expect_err("absent socket in a world-writable directory must be refused");
            assert_eq!(err.kind(), std::io::ErrorKind::PermissionDenied);
        }

        #[test]
        fn missing_file_in_group_writable_dir_rejected() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let dir = tmp.path().join("group");
            std::fs::create_dir(&dir).unwrap();
            std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o770)).unwrap();
            let path = dir.join("val-missing.sock");
            assert!(validate_socket_path(path.to_str().unwrap()).is_err());
        }

        #[test]
        fn missing_file_in_non_writable_public_dir_is_ok() {
            for mode in [0o755, 0o750] {
                let tmp = tempfile::TempDir::new().expect("temp dir");
                let dir = tmp.path().join(format!("public-{mode:o}"));
                std::fs::create_dir(&dir).unwrap();
                std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(mode)).unwrap();
                let path = dir.join("val-missing.sock");
                assert!(
                    validate_socket_path(path.to_str().unwrap()).is_ok(),
                    "mode {mode:o} is owned and not group/other-writable, so an absent socket is safe"
                );
            }
        }

        #[test]
        fn missing_file_in_sticky_world_writable_dir_rejected() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let dir = tmp.path().join("sticky-shared");
            std::fs::create_dir(&dir).unwrap();
            std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o1777)).unwrap();
            let path = dir.join("val-missing.sock");
            let err = validate_socket_path(path.to_str().unwrap())
                .expect_err("the sticky bit does not stop another user creating the name");
            assert_eq!(err.kind(), std::io::ErrorKind::PermissionDenied);
        }

        #[test]
        fn missing_file_in_missing_dir_rejected() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let path = tmp.path().join("gone").join("val-missing.sock");
            assert!(validate_socket_path(path.to_str().unwrap()).is_err());
        }

        /// Stat-then-bind: an absent socket in a shared directory is refused
        /// before `connect`, and a socket bound there afterwards still fails
        /// the mode gate.
        #[test]
        fn stat_then_bind_in_shared_dir_stays_refused() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let dir = tmp.path().join("shared");
            std::fs::create_dir(&dir).unwrap();
            std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o777)).unwrap();
            let path = dir.join("val-race.sock");
            assert!(validate_socket_path(path.to_str().unwrap()).is_err());
            let listener = std::os::unix::net::UnixListener::bind(&path).unwrap();
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o666)).unwrap();
            assert!(validate_socket_path(path.to_str().unwrap()).is_err());
            drop(listener);
        }

        #[test]
        fn regular_file_rejected() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let path = tmp.path().join("val-reg");
            std::fs::write(&path, b"x").unwrap();
            assert!(validate_socket_path(path.to_str().unwrap()).is_err());
        }

        #[test]
        fn relative_path_rejected() {
            assert!(validate_socket_path("relative/path.sock").is_err());
        }

        #[test]
        fn gui_binary_world_writable_rejected() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let path = tmp.path().join("val-bin");
            std::fs::write(&path, b"#!/bin/sh\n").unwrap();
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o777)).unwrap();
            assert!(!validate_gui_binary(&path));
        }

        #[test]
        fn gui_binary_private_owned_accepted() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let path = tmp.path().join("val-bin-ok");
            std::fs::write(&path, b"#!/bin/sh\n").unwrap();
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
            assert!(validate_gui_binary(&path));
        }

        /// `GPTY_GUI` is the user's own path, so it keeps the file rule only: a
        /// 0755 binary in a group-writable directory is accepted. `/Applications`
        /// is group-writable on macOS, and refusing it would refuse a normal
        /// bundle. Paths that saved data chose take the ancestor walk instead.
        #[test]
        fn gui_binary_in_a_group_writable_directory_is_the_users_choice() {
            let tmp = tempfile::TempDir::new().expect("temp dir");
            let shared = tmp.path().join("Applications");
            std::fs::create_dir(&shared).unwrap();
            std::fs::set_permissions(&shared, std::fs::Permissions::from_mode(0o775)).unwrap();
            let path = shared.join("gpty-gui");
            std::fs::write(&path, b"#!/bin/sh\n").unwrap();
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
            assert!(validate_gui_binary(&path));
            assert!(
                gpty_core::pty::validate_untrusted_executable(&path).is_err(),
                "the same path is refused where untrusted saved data named it"
            );
        }
    }

    #[cfg(unix)]
    mod xdg {
        use super::*;
        use std::os::unix::fs::PermissionsExt;

        // `XDG_RUNTIME_DIR` is process-global like `GPTY_SOCKET`, so every test
        // here guards it through the shared `EnvVar` above (the previous value
        // is restored on drop, including on panic).

        fn make_dir(mode: u32) -> tempfile::TempDir {
            let dir = tempfile::TempDir::new().expect("temp dir");
            std::fs::set_permissions(dir.path(), std::fs::Permissions::from_mode(mode)).unwrap();
            dir
        }

        #[test]
        fn default_socket_path_follows_a_secure_xdg_runtime_dir() {
            let secure = make_dir(0o700);
            {
                // `GPTY_SOCKET` outranks the runtime dir, and a gpty pane
                // exports it to its children — so a developer running the
                // tests from inside gpty would otherwise see its value here.
                let _env = EnvVars::apply(&[
                    ("GPTY_SOCKET", None),
                    ("XDG_RUNTIME_DIR", Some(secure.path().to_str().unwrap())),
                ]);
                assert_eq!(
                    default_socket_path(),
                    format!("{}/gpty.sock", secure.path().display())
                );
            }
        }

        #[test]
        fn insecure_xdg_runtime_dir_is_rejected() {
            let insecure = make_dir(0o777);
            {
                // With `GPTY_SOCKET` set the runtime dir is never consulted and
                // this assertion would hold whatever the check did.
                let _env = EnvVars::apply(&[
                    ("GPTY_SOCKET", None),
                    ("XDG_RUNTIME_DIR", Some(insecure.path().to_str().unwrap())),
                ]);
                // The directory and the returned path are deliberately not
                // echoed: a panic message is a log sink and would carry
                // filesystem paths into one. The assertion already proves
                // which directory was consulted.
                let path = default_socket_path();
                assert!(
                    !path.starts_with(&format!("{}/", insecure.path().display())),
                    "insecure XDG_RUNTIME_DIR must not be used"
                );
            }
        }

        #[test]
        fn unset_xdg_runtime_dir_still_names_the_socket() {
            let state = make_dir(0o700);
            let _env = EnvVars::apply(&[
                ("GPTY_SOCKET", None),
                ("XDG_RUNTIME_DIR", None),
                ("XDG_STATE_HOME", Some(state.path().to_str().unwrap())),
            ]);
            // Not echoed for the same reason: a panic message is a log sink.
            let path = default_socket_path();
            assert!(
                path.ends_with("gpty.sock"),
                "fallback must still name the control socket"
            );
        }

        /// The shared-`/tmp` path is predictable in a world-writable directory:
        /// another user can hold the name and deny the control surface. A
        /// private state directory removes that, so the fallback prefers one.
        ///
        /// Tested through the fallback itself rather than through
        /// `default_socket_path()`: on a machine where `/run/user/<uid>` exists
        /// and is private (every modern Linux), the chain legitimately stops
        /// before reaching here.
        #[test]
        fn the_fallback_prefers_a_private_state_dir_over_the_shared_tmp_path() {
            let state_root = make_dir(0o700);
            let path;
            {
                let _env = EnvVars::apply(&[
                    ("XDG_STATE_HOME", Some(state_root.path().to_str().unwrap())),
                    ("HOME", None),
                ]);
                // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
                path = fallback_socket_path(unsafe { libc::geteuid() });
            }
            let expected = state_root.path().join("gpty/gpty.sock");
            assert_eq!(path, expected.to_string_lossy());
            // Created and private: that is what makes the path un-squattable.
            let meta = std::fs::metadata(state_root.path().join("gpty")).unwrap();
            assert_eq!(meta.permissions().mode() & 0o777, 0o700);
        }

        /// A state directory that exists but is lax is tightened, not rejected
        /// and not written into as-is — the umask of whichever run created it
        /// must not leave the socket's directory open to others.
        #[test]
        fn the_fallback_tightens_a_lax_state_dir() {
            let state_root = make_dir(0o700);
            let lax = state_root.path().join("gpty");
            std::fs::create_dir_all(&lax).unwrap();
            std::fs::set_permissions(&lax, std::fs::Permissions::from_mode(0o755)).unwrap();

            let path;
            {
                let _env = EnvVars::apply(&[
                    ("XDG_STATE_HOME", Some(state_root.path().to_str().unwrap())),
                    ("HOME", None),
                ]);
                // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
                path = fallback_socket_path(unsafe { libc::geteuid() });
            }

            assert_eq!(path, lax.join("gpty.sock").to_string_lossy());
            assert_eq!(
                std::fs::metadata(&lax).unwrap().permissions().mode() & 0o777,
                0o700,
                "an existing state dir this user owns must be tightened to 0700"
            );
        }

        /// With nowhere private to go, the documented last resort is the
        /// uid-suffixed path in the session temp directory.
        #[test]
        fn the_fallback_ends_in_the_shared_temp_directory() {
            let path;
            {
                let _env = EnvVars::apply(&[("XDG_STATE_HOME", None), ("HOME", None)]);
                // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
                path = fallback_socket_path(unsafe { libc::geteuid() });
            }
            assert_eq!(
                path,
                // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
                format!("/tmp/gpty-{}.sock", unsafe { libc::geteuid() }),
                "with no private directory the last resort is the shared temp path"
            );
        }

        /// Relative values are not directories in any useful sense, so they are
        /// ignored rather than joined onto the working directory.
        #[test]
        fn a_relative_state_dir_is_ignored() {
            let relative = format!("gpty-state-relative-{}", std::process::id());
            let path;
            {
                let _env = EnvVars::apply(&[("XDG_STATE_HOME", Some(&relative)), ("HOME", None)]);
                // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
                path = fallback_socket_path(unsafe { libc::geteuid() });
            }
            assert_eq!(
                path,
                // SAFETY: `geteuid` has no preconditions, cannot fail, and touches no memory.
                format!("/tmp/gpty-{}.sock", unsafe { libc::geteuid() }),
                "a relative XDG_STATE_HOME must be ignored, not joined onto the working directory"
            );
        }
    }
}
