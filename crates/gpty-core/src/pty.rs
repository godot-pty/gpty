//! Cross-platform PTY lifecycle via [`portable_pty`].
//!
//! Spawns a shell process connected to a pseudo-terminal, runs a
//! dedicated I/O thread for reading, and exposes write/resize operations.
//! Each PTY uses one OS thread.

use std::io::{Read, Write};
use std::path::Path;
use std::thread;
use std::time::Duration;

use portable_pty::{CommandBuilder, MasterPty, PtySize, native_pty_system};
use tokio::sync::mpsc::Sender;

/// Number of unread output chunks a pane's reader thread may queue before it
/// blocks.
///
/// This is the memory bound for a flooding child. `cat /dev/urandom` (or any
/// `yes`-class producer) emits far faster than the terminal task folds bytes
/// into the grid, and an unbounded queue turned that into unbounded process
/// growth — measured at ~110 MiB/s, 2.2 GiB after 20 s, with a `yes` pane.
/// Once the queue is full the reader stops reading, the kernel's PTY buffer
/// fills, and the child's `write` blocks: backpressure, which is what every
/// terminal emulator applies and the only correct answer here. Dropping
/// chunks instead would desynchronise the grid — these bytes carry ANSI state
/// (`ESC[`, SGR, cursor moves), not self-contained records — and a reader
/// that keeps draining into a lossy buffer only moves the growth. The queue
/// costs at most `OUTPUT_QUEUE_CHUNKS * READ_BUF_SIZE` = 1 MiB per pane.
pub const OUTPUT_QUEUE_CHUNKS: usize = 256;

/// Chunks the PTY's writer thread may hold. This is the second and smaller
/// stage after the engine's own stdin queue: a child that stops reading blocks
/// the writer thread in `write_all` and fills this channel; [`PtyHandle::send`]
/// then answers `WouldBlock`, the engine task keeps the write queued and retries
/// it from its select loop on a short timer (never a synchronous write on a
/// tokio worker), its own queue fills, and the handle's `try_send` finally
/// refuses the input instead of growing the process. 16 chunks is 1 MiB at the
/// inject API's 64 KiB per-call cap - enough to absorb a paste while the child
/// catches up.
pub const WRITER_QUEUE_CHUNKS: usize = 16;

/// Environment variables that may not be set via pane/profile config.
///
/// Two classes are blocked. The first is dynamic-loader injection: a shared or
/// imported layout carrying `LD_PRELOAD` (or friends) would run arbitrary code
/// in every shell spawned from it. The second is startup evaluation: shells and
/// common tools read these and run what they contain, so a layout/profile that
/// sets one gets code execution without ever naming a command. Both classes are
/// dropped here for *every* source — pane settings, layouts, and profiles — so
/// this table is the single gate; users can still set them manually inside a
/// shell, where the value comes from the user rather than from a file. On
/// Windows, where environment names are case-insensitive, every entry except
/// the Unix-only dynamic-loader names (`LD_*`, `DYLD_*`) is matched
/// case-insensitively, as are the dynamic [`BLOCKED_ENV_PREFIXES`] (see
/// [`blocked_env_key`]).
const BLOCKED_ENV_KEYS: &[&str] = &[
    // Dynamic-loader injection.
    "LD_PRELOAD",
    "LD_AUDIT",
    "LD_LIBRARY_PATH",
    "LD_ORIGIN_PATH",
    "DYLD_INSERT_LIBRARIES",
    "DYLD_LIBRARY_PATH",
    "DYLD_FALLBACK_LIBRARY_PATH",
    "DYLD_FORCE_FLAT_NAMESPACE",
    // Shell startup evaluation: evaluated when the pane's own shell starts or
    // redraws its prompt.
    "BASH_ENV",
    "ENV",
    "PROMPT_COMMAND",
    "SHELLOPTS",
    "PS4",
    "ZDOTDIR",
    // Xonsh startup rc - the same shell-startup class as ZDOTDIR.
    "XONSHRC",
    // Interpreter/tool startup evaluation: evaluated by the next program the
    // pane launches.
    "PERL5OPT",
    "PERL5LIB",
    "PYTHONSTARTUP",
    // Python's module search path and stdlib root: site.py auto-imports
    // sitecustomize and processes .pth files from PYTHONPATH, and PYTHONHOME
    // relocates the stdlib itself, so either runs an attacker's code on any
    // python3 start.
    "PYTHONPATH",
    "PYTHONHOME",
    "NODE_OPTIONS",
    // OpenSSL config: a named config can load engines and providers, so any
    // program linking OpenSSL runs what it names.
    "OPENSSL_CONF",
    "RUBYOPT",
    "LESSOPEN",
    "GIT_SSH_COMMAND",
    "GIT_EXTERNAL_DIFF",
    "GIT_PAGER",
    // Git config-by-environment: git reads the named global/system config, the
    // numbered KEY/VALUE pairs, or the shell-quoted pair list it propagates
    // `-c` through, which can set core.pager, aliases, core.fsmonitor,
    // core.sshCommand and hooks.
    "GIT_CONFIG_GLOBAL",
    "GIT_CONFIG_SYSTEM",
    "GIT_CONFIG_COUNT",
    "GIT_CONFIG_PARAMETERS",
    "PAGER",
    // Event-channel vars injected as trusted runtime values by start_shell().
    "GPTY_EVENT_SOCKET",
    "GPTY_EVENT_PROTOCOL",
    "GPTY_TERMINAL_SESSION_ID",
    "GPTY_EVENT_CAPABILITY",
    // Pane-marker vars injected as trusted runtime values by start_shell().
    // Untrusted env (pane settings / layouts / profiles) must not override them.
    "GPTY_ENV",
    "GPTY_PANE_ID",
    // Process-wide control credentials. These are also stripped from the
    // inherited environment (see STRIPPED_INHERITED_ENV_KEYS) *before*
    // sanitize_envs() runs, so listing them here is what stops a pane's own
    // environment (the user-owned pane-env store) from re-adding them
    // afterwards and letting a child shell steer the workspace's control
    // socket.
    "GPTY_SECRET",
    "GPTY_SOCKET",
    "GPTY_GUI",
    // Test-harness seam: where the suite's stores and scrollback live. A pane
    // has no use for it, and file-supplied env must not set it.
    "GPTY_TEST_USER_DIR",
];

/// Environment names blocked by prefix because their suffix is caller-chosen.
///
/// Git config-by-environment accepts numbered `GIT_CONFIG_KEY_<n>` and
/// `GIT_CONFIG_VALUE_<n>` pairs; blocking `GIT_CONFIG_COUNT` alone does not
/// stop them.
const BLOCKED_ENV_PREFIXES: &[&str] = &["GIT_CONFIG_KEY_", "GIT_CONFIG_VALUE_"];

/// Environment keys removed from every child process gpty spawns — terminal
/// shells here, and (through `SessionOpenRequest::strip_env`) the Inspector's
/// OMP/adapter children, which are third-party CLIs that must not hold
/// workspace-control credentials.
///
/// Event-channel and pane-marker keys are in the list because they are only
/// ever valid *injected* values: `start_shell` removes anything inherited and
/// then sets fresh per-PTY values itself.
pub const STRIPPED_INHERITED_ENV_KEYS: &[&str] = &[
    "GPTY_SECRET",
    "GPTY_SOCKET",
    "GPTY_GUI",
    "GPTY_EVENT_SOCKET",
    "GPTY_EVENT_PROTOCOL",
    "GPTY_TERMINAL_SESSION_ID",
    "GPTY_EVENT_CAPABILITY",
    "GPTY_ENV",
    "GPTY_PANE_ID",
    "GPTY_TEST_USER_DIR",
];

/// Whether `key` is in [`BLOCKED_ENV_KEYS`] for the current platform.
fn blocked_env_key(key: &str) -> bool {
    blocked_env_key_for(key, cfg!(windows))
}

/// [`blocked_env_key`] with the platform's case rule as an argument, so the
/// Windows behavior is testable on every platform.
///
/// Windows environment names compare case-insensitively, so every blocked key
/// must match that way too: a pane-env entry spelled `gpty_secret` would
/// otherwise reach a child as `GPTY_SECRET` and re-inject the credential the
/// inherited-env strip removed, and one spelled `node_options` would be read
/// as `NODE_OPTIONS` by a native Windows child. Only the Unix-only
/// dynamic-loader names (`LD_*`, `DYLD_*`) stay exact-case — their lowercase
/// variants are inert on Windows. The dynamic [`BLOCKED_ENV_PREFIXES`] follow
/// the same rule: exact-case on Unix, case-insensitive on Windows.
fn blocked_env_key_for(key: &str, windows: bool) -> bool {
    let exact = BLOCKED_ENV_KEYS.iter().any(|blocked| {
        let unix_only_loader = blocked.starts_with("LD_") || blocked.starts_with("DYLD_");
        if windows && !unix_only_loader {
            blocked.eq_ignore_ascii_case(key)
        } else {
            *blocked == key
        }
    });
    exact
        || BLOCKED_ENV_PREFIXES.iter().any(|prefix| {
            if windows {
                key.as_bytes()
                    .get(..prefix.len())
                    .is_some_and(|head| head.eq_ignore_ascii_case(prefix.as_bytes()))
            } else {
                key.starts_with(prefix)
            }
        })
}

/// Filter `KEY=VALUE` environment entries from settings/layouts/profiles.
///
/// Drops entries without `=`, with an empty or malformed key (must match
/// `[A-Za-z_][A-Za-z0-9_]*`), keys in [`BLOCKED_ENV_KEYS`], and keys matching
/// [`BLOCKED_ENV_PREFIXES`] (exact case on Unix; on Windows every key except
/// the Unix-only `LD_*`/`DYLD_*` loader names matches case-insensitively,
/// where env names are case-insensitive).
pub fn sanitize_envs(envs: &[String]) -> Vec<(String, String)> {
    let mut out = Vec::with_capacity(envs.len());
    for e in envs {
        let Some((k, v)) = e.split_once('=') else {
            continue;
        };
        let k = k.trim();
        let v = v.trim();
        let mut chars = k.chars();
        let valid = chars
            .next()
            .is_some_and(|c| c.is_ascii_alphabetic() || c == '_')
            && chars.all(|c| c.is_ascii_alphanumeric() || c == '_');
        if !valid || blocked_env_key(k) {
            continue;
        }
        out.push((k.to_string(), v.to_string()));
    }
    out
}
const READ_BUF_SIZE: usize = 4096;
/// Judge a program string a tile, profile or pane setting named.
///
/// A bare name is resolved by the caller through the child's `PATH` (see
/// [`validate_program`]) and an empty value names nothing, so both are left
/// alone — the shipped profiles launch tools by name. Anything path-like must
/// pass [`validate_untrusted_executable`], including a Windows path: it carries
/// no `/` but is just as much a file a hostile layout can name.
pub fn validate_executable(program: &str) -> Result<(), String> {
    validate_executable_for(program, cfg!(windows))
}

/// [`validate_executable`] with the platform's separator rule as an argument,
/// so the Windows spelling is testable on every platform.
fn validate_executable_for(program: &str, windows: bool) -> Result<(), String> {
    if program.is_empty() || !path_like(program, windows) {
        return Ok(());
    }
    validate_untrusted_executable(Path::new(program))
}

/// The file rule a spawned executable must satisfy: an absolute, regular file
/// that is neither group- nor other-writable and is owned by this user, by
/// root, or by the UID the kernel substitutes for an owner outside this
/// process's UID map.
///
/// This is the whole rule for a path the *user* chose — `GPTY_GUI` through
/// `validate_gui_binary`, `GPTY_OMP` or a `PATH` lookup through
/// `validate_omp_binary`. It says nothing about who could have replaced the
/// file, so it is not enough on its own for a path saved data chose: that is
/// [`validate_untrusted_executable`].
pub fn validate_executable_file(path: &Path) -> Result<(), String> {
    if !path.is_absolute() {
        return Err(format!("relative executable path: {}", path.display()));
    }
    // Follow symlinks: on Arch and Fedora /bin is a symlink to /usr/bin, so
    // an lstat would reject the default shell outright. The checks below then
    // apply to the file that will actually be executed.
    let meta = std::fs::metadata(path)
        .map_err(|e| format!("cannot stat executable {}: {e}", path.display()))?;
    if !meta.is_file() {
        return Err(format!(
            "executable is not a regular file: {}",
            path.display()
        ));
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if meta.mode() & 0o022 != 0 {
            return Err(format!(
                "group/other-writable executable: {}",
                path.display()
            ));
        }
        let owner = meta.uid();
        // SAFETY: `geteuid` takes no arguments, cannot fail, and touches no
        // memory; the call is unsafe only because every libc extern is.
        let me = unsafe { libc::geteuid() };
        if !trusted_owner(owner, me, unmapped_owner_uid()) {
            return Err(format!(
                "executable belongs to another user (uid {owner}): {}",
                path.display()
            ));
        }
    }
    Ok(())
}

/// [`validate_executable_file`] plus the no-writable-ancestor walk: a safe file
/// can still be swapped for a hostile one when a directory above it is group or
/// other-writable without the sticky bit, so every ancestor up to the
/// filesystem root must be non-writable by others (a sticky directory such as
/// `/tmp` is allowed — only its owner may unlink entries).
///
/// Saved tiles choose the program a terminal spawns and that value is executed
/// verbatim, so this — not the file rule alone — is the standard for anything
/// untrusted saved data named, including the `cli_view` adapter command. It is
/// also the standard `validate_gui_binary` and `resolve_omp_binary` were
/// documented as holding their binaries to; those two keep only
/// [`validate_executable_file`] deliberately, because their input is the user's
/// own `GPTY_GUI`/`GPTY_OMP` and `/Applications` — a normal home for the macOS
/// bundle — is group-writable.
pub fn validate_untrusted_executable(path: &Path) -> Result<(), String> {
    if !path.is_absolute() {
        return Err(format!("relative executable path: {}", path.display()));
    }
    // Resolve symlinks before either check: the file rule follows them, and
    // the ancestor walk must judge the directory holding the file the kernel
    // actually runs. Walk both the resolved target's ancestors and the
    // original path's: a link in a safe directory pointing into a group or
    // other-writable one otherwise looked safe, and so did a link whose own
    // directory another user can write, letting them repoint it between
    // validation and spawn. Resolving `/bin` -> `/usr/bin` covers the target
    // chain too, and the hop walk below covers a link in the middle of a
    // chain, whose directory canonicalize collapses away.
    //
    // Only the Unix ancestor walk needs the resolved target: on Windows
    // `validate_executable_file` already follows symlinks via `metadata`, and
    // `canonicalize` would only replace the reported path with a `\\?\`-prefixed
    // (verbatim) one in user-facing refusal strings.
    #[cfg(unix)]
    let resolved = std::fs::canonicalize(path)
        .map_err(|e| format!("cannot stat executable {}: {e}", path.display()))?;
    #[cfg(not(unix))]
    let resolved = path.to_path_buf();
    validate_executable_file(&resolved)?;
    #[cfg(unix)]
    {
        // The file can be replaced rather than written to: a directory above
        // it that group or others may write to lets another user swap the
        // binary, even though the binary itself is 0755. /tmp is spared only
        // by its sticky bit, so walk to the root and refuse the first
        // non-sticky writable ancestor. Both the named path's chain (whose
        // directories hold any symlinks along it) and the resolved target's
        // chain must be clean, and so must the directory of every intermediate
        // symlink hop, which neither chain contains.
        check_unix_ancestors(path.parent(), path)?;
        check_unix_ancestors(resolved.parent(), path)?;
        check_symlink_hop_dirs(path, |hop_dir| check_unix_ancestors(Some(hop_dir), path))?;
    }
    Ok(())
}

/// Refuse the first non-sticky group/other-writable directory in `dir` and its
/// ancestors, naming `display` as the executable path the walk judges.
#[cfg(unix)]
fn check_unix_ancestors(dir: Option<&Path>, display: &Path) -> Result<(), String> {
    use std::os::unix::fs::MetadataExt;
    let mut dir = dir;
    while let Some(current) = dir {
        // A component we cannot stat cannot be shown to be unsafe, and a
        // lazy/missing component must not turn into a false rejection.
        let Ok(dir_meta) = std::fs::metadata(current) else {
            break;
        };
        let dir_mode = dir_meta.mode();
        if dir_mode & 0o022 != 0 && dir_mode & 0o1000 == 0 {
            return Err(format!(
                "executable lives in a group/other-writable directory ({}): {}",
                current.display(),
                display.display()
            ));
        }
        dir = current.parent();
    }
    Ok(())
}

/// Walk `path` one component at a time and call `check_dir` on the directory
/// holding every symlink encountered, so a symlink in the middle of a chain is
/// judged too: `canonicalize` collapses intermediate hops, leaving the
/// directories holding them out of both ancestor chains.
#[cfg(unix)]
fn check_symlink_hop_dirs<F>(path: &Path, mut check_dir: F) -> Result<(), String>
where
    F: FnMut(&Path) -> Result<(), String>,
{
    use std::collections::VecDeque;
    use std::ffi::OsString;

    // Linux's SYMLOOP_MAX; a cycle must fail instead of spinning.
    const MAX_SYMLINK_HOPS: usize = 40;

    // `path` is absolute (checked by the caller), so resolution starts at the
    // root.
    let mut current = std::path::PathBuf::from("/");
    let mut pending: VecDeque<OsString> = path_components(path).collect();
    let mut hops = 0usize;
    while let Some(part) = pending.pop_front() {
        if part.as_os_str() == ".." {
            current.pop();
            continue;
        }
        current.push(&part);
        let meta = std::fs::symlink_metadata(&current)
            .map_err(|e| format!("cannot stat executable {}: {e}", path.display()))?;
        if !meta.file_type().is_symlink() {
            continue;
        }
        hops += 1;
        if hops > MAX_SYMLINK_HOPS {
            return Err(format!(
                "cannot stat executable {}: too many levels of symbolic links",
                path.display()
            ));
        }
        if let Some(hop_dir) = current.parent() {
            check_dir(hop_dir)?;
        }
        let target = std::fs::read_link(&current)
            .map_err(|e| format!("cannot stat executable {}: {e}", path.display()))?;
        current.pop();
        if target.is_absolute() {
            current = std::path::PathBuf::from("/");
        }
        let target_parts: Vec<OsString> = path_components(&target).collect();
        for part in target_parts.into_iter().rev() {
            pending.push_front(part);
        }
    }
    Ok(())
}

/// The relative components of a path that a symlink resolution has to walk:
/// names and `..`, with roots, `.` and Windows prefixes handled by the caller.
#[cfg(unix)]
fn path_components(path: &Path) -> impl Iterator<Item = std::ffi::OsString> + '_ {
    use std::path::Component;
    path.components().filter_map(|component| match component {
        Component::Normal(part) => Some(part.to_os_string()),
        Component::ParentDir => Some(std::ffi::OsString::from("..")),
        Component::RootDir | Component::CurDir | Component::Prefix(_) => None,
    })
}

/// Owners an executable may have and still be spawned: this user, root, or the
/// UID the kernel substitutes for an owner outside this process's UID map.
///
/// `unmapped_owner` is `Some` only where that is proven (see
/// [`unmapped_owner_uid`]); on a normal host it is `None`, so the accepted set
/// is exactly the one the check had before the namespace arm.
#[cfg(unix)]
fn trusted_owner(owner: u32, me: u32, unmapped_owner: Option<u32>) -> bool {
    owner == me || owner == 0 || unmapped_owner == Some(owner)
}

/// The UID `/proc/sys/fs/overflowuid` names, when this process's UID map does
/// not contain it.
///
/// In a rootless container, `--userns=keep-id` or any namespace that leaves the
/// host's root unmapped, the kernel reports every unmapped owner as that UID —
/// so `/bin/bash`, owned by root on the host, reads as `nobody` while
/// `geteuid()` is the user. When the UID *is* inside the map (every UID is, on
/// a host with the identity map `0 0 4294967295`), a file showing it really
/// belongs to that UID and stays untrusted: the relaxation is confined to the
/// case it exists for. An unreadable `/proc` yields `None`, which fails closed.
#[cfg(target_os = "linux")]
fn unmapped_owner_uid() -> Option<u32> {
    let overflow: u32 = std::fs::read_to_string("/proc/sys/fs/overflowuid")
        .ok()?
        .trim()
        .parse()
        .ok()?;
    let map = std::fs::read_to_string("/proc/self/uid_map").ok()?;
    match uid_is_mapped(overflow, &map) {
        Some(false) => Some(overflow),
        Some(true) | None => None,
    }
}

/// No UID map and no overflow UID: the concept is Linux-only.
#[cfg(all(unix, not(target_os = "linux")))]
fn unmapped_owner_uid() -> Option<u32> {
    None
}

/// Whether `uid` falls inside one of the `[inside, inside + length)` ranges a
/// `/proc/<pid>/uid_map` listing declares.
///
/// `None` when the listing has no lines or a line is not three decimal fields:
/// a map that cannot be read is not evidence that the UID is unmapped, so the
/// caller must not relax the owner rule on it.
#[cfg(target_os = "linux")]
fn uid_is_mapped(uid: u32, map: &str) -> Option<bool> {
    let mut mapped = false;
    let mut lines = 0usize;
    for line in map.lines().filter(|line| !line.trim().is_empty()) {
        let mut fields = line.split_whitespace();
        let inside: u64 = fields.next()?.parse().ok()?;
        let _outside: u64 = fields.next()?.parse().ok()?;
        let length: u64 = fields.next()?.parse().ok()?;
        if fields.next().is_some() {
            return None;
        }
        lines += 1;
        let end = inside.checked_add(length)?;
        if inside <= u64::from(uid) && u64::from(uid) < end {
            mapped = true;
        }
    }
    (lines > 0).then_some(mapped)
}

/// Whether `program` names a file rather than something to look up in `PATH`.
///
/// Windows treats `\` as a separator too, and a `C:\`-rooted program carries
/// no `/`: reading only `/` let an absolute Windows path skip every check. The
/// flag is a parameter rather than `cfg!(windows)` so both spellings stay
/// testable on either platform.
fn path_like(program: &str, windows: bool) -> bool {
    program.contains('/') || (windows && program.contains('\\'))
}

/// Resolve a bare name against `path_value` the way the child's shell will.
///
/// Directories are tried in order; on Windows a name with no known executable
/// extension is also tried with each `PATHEXT` entry. Only the first match is
/// returned — it is the file the child would run, so it is the one to judge.
fn resolve_in_path(program: &str, path_value: &str) -> Option<std::path::PathBuf> {
    // An empty `PATH` (and an empty entry inside one) means the current
    // directory to `execvp`, so it must mean the same here: skipping those
    // entries would leave `PATH=` able to run a file the check never saw.
    // The candidate is then relative, which `validate_executable` refuses.
    let dirs: Vec<std::path::PathBuf> = if path_value.is_empty() {
        vec![std::path::PathBuf::new()]
    } else {
        std::env::split_paths(path_value).collect()
    };
    for dir in dirs {
        let candidate = dir.join(program);
        if candidate.is_file() {
            return Some(candidate);
        }
        #[cfg(windows)]
        {
            let exts =
                std::env::var("PATHEXT").unwrap_or_else(|_| ".COM;.EXE;.BAT;.CMD".to_string());
            for ext in exts.split(';').filter(|e| !e.is_empty()) {
                let with_ext = dir.join(format!("{program}{ext}"));
                if with_ext.is_file() {
                    return Some(with_ext);
                }
            }
        }
    }
    None
}

/// Validate a program a pane is about to execute, resolving a bare name
/// through the `PATH` the child will actually inherit.
///
/// [`validate_executable`] can only judge a path it is given, and a bare name
/// was waved through: a saved tile that also sets `PATH` then decided which
/// file the name resolved to, which is the whole point of resolving it here
/// instead of blocking `PATH` (the shipped profiles launch tools — `omp`,
/// `lazygit`, `nvim` — by name, so blocking it would break them).
///
/// `path_value` is the child's `PATH`: the pane's own environment override
/// (the user-owned pane-env store) when it has one, otherwise the user's
/// global — the same value `execvp` will search,
/// since std replaces `environ` before the exec. A name that resolves to
/// nothing is passed through: the spawn then fails exactly as it always has
/// (the pane opens empty and the reason is logged), so a preset naming a tool
/// the user has not installed is not refused for a second, different reason.
pub fn validate_program(program: &str, path_value: Option<&str>) -> Result<(), String> {
    if program.is_empty() || path_like(program, cfg!(windows)) {
        return validate_executable(program);
    }
    let Some(path_value) = path_value else {
        return Ok(());
    };
    match resolve_in_path(program, path_value) {
        Some(resolved) if resolved.is_absolute() => validate_untrusted_executable(&resolved),
        // Only an empty PATH entry resolves to a relative path, and `execvp`
        // would run it out of the working directory. `validate_executable`
        // cannot judge it — a name with no separator is what it treats as
        // PATH-resolved and waves through — so refuse it here.
        Some(resolved) => Err(format!(
            "program resolves into the working directory ({}): {program}",
            resolved.display()
        )),
        None => Ok(()),
    }
}

/// Kill the process group led by `pid` once the child has exited but before
/// it is reaped. Returns whether the exit was observed.
///
/// An exited-but-unreaped child is a zombie: the kernel still pins its pid, so
/// the process group it leads cannot have been recycled and a surviving
/// descendant in that group is still attributable to this child. `waitid`
/// with `WNOWAIT` observes the exit without collecting it, leaving the status
/// for the caller's own reap; after that reap the pid is released and must
/// not be signalled (CORE-37). A caller that reaps without this probe having
/// observed the exit loses the group for good, so it must only reap when this
/// returns `true`.
#[cfg(unix)]
pub(crate) fn kill_process_group_if_exited(pid: u32) -> bool {
    // SAFETY: a zeroed `siginfo_t` is a valid value for `waitid` to fill.
    let mut info: libc::siginfo_t = unsafe { std::mem::zeroed() };
    // SAFETY: `pid` is the caller's own child; WNOWAIT leaves it waitable.
    let observed = unsafe {
        libc::waitid(
            libc::P_PID,
            pid as libc::id_t,
            &mut info,
            libc::WEXITED | libc::WNOHANG | libc::WNOWAIT,
        )
    };
    // SAFETY: `si_pid()` is the accessor for the filled sigchld fields.
    if observed != 0 || unsafe { info.si_pid() } != pid as libc::pid_t {
        return false;
    }
    // SAFETY: `kill(2)` with a negative pid signals the group led by that pid.
    // The zombie still holds the pid, and `setsid()` put the child in a group
    // this process is not part of, so the signal cannot reach us.
    unsafe {
        libc::kill(-(pid as i32), libc::SIGKILL);
    }
    true
}

/// A handle to a spawned PTY: shell process + I/O thread.
pub struct PtyHandle {
    pub id: u32,
    /// Input goes to a dedicated thread, never straight to the PTY: see
    /// [`PtyHandle::send`].
    writer_tx: std::sync::mpsc::SyncSender<Vec<u8>>,
    master: Box<dyn MasterPty + Send>,
    /// The child process. `None` once `Drop` has taken it to kill and reap.
    child: Option<Box<dyn portable_pty::Child + Send + Sync>>,
    /// Set once `try_wait` has reaped the child. The kernel is then free to
    /// reuse the pid, so Drop must not signal it again.
    reaped: bool,
    _read_thread: thread::JoinHandle<()>,
    _write_thread: thread::JoinHandle<()>,
}

impl PtyHandle {
    /// OS process id of the child shell, when the platform exposes one.
    pub fn process_id(&self) -> Option<u32> {
        self.child.as_ref()?.process_id()
    }

    /// Non-blocking exit reaping. `None` while the child is still running.
    pub fn try_wait(&mut self) -> Option<i32> {
        // The shell can exit while a background job still lives in its
        // process group. Take the group now, while the unreaped zombie pins
        // the pid: after the reap below, Drop must leave the released pid
        // alone (CORE-37), so this is the last attributable moment. Only reap
        // once the probe observed the zombie — reaping first would release the
        // pid and lose the group if the child exited between the two syscalls.
        #[cfg(unix)]
        if !self.reaped
            && let Some(pid) = self.child.as_ref().and_then(|c| c.process_id())
            && !kill_process_group_if_exited(pid)
        {
            return None;
        }
        let status = self
            .child
            .as_mut()
            .and_then(|c| c.try_wait().ok().flatten());
        if status.is_some() {
            self.reaped = true;
        }
        status.map(|s| s.exit_code() as i32)
    }

    /// Whether a process other than the spawned child owns the PTY's
    /// foreground — a command typed at the shell prompt that is still running.
    ///
    /// The child is a session leader (`portable-pty` calls `setsid` before the
    /// exec), and interactive shells enable job control on their controlling
    /// terminal, so the foreground process group is the child's own pid only
    /// while the shell is at its prompt. A background job (`cmd &`) does not
    /// count — it never took the terminal — which is the xterm notion, not
    /// "a descendant exists". A pane whose configured program *is* the child
    /// (`command = "nvim"`) therefore reports no foreground job: closing that
    /// pane is closing the program, which is what the user asked for.
    ///
    /// `None` means the platform cannot tell (Windows/ConPTY has no
    /// foreground-process-group equivalent); a caller deciding whether to ask
    /// must treat that conservatively.
    #[cfg(unix)]
    pub fn foreground_job(&self) -> Option<bool> {
        let foreground = self.master.process_group_leader()?;
        let shell = self.child.as_ref()?.process_id()? as libc::pid_t;
        Some(foreground != shell)
    }

    #[cfg(not(unix))]
    pub fn foreground_job(&self) -> Option<bool> {
        None
    }
}
/// How long teardown waits for a killed child to be reaped.
///
/// SIGKILL takes effect within microseconds, so the first `try_wait` after the
/// kill normally already sees the child. The bounded loop exists so the reaped
/// status is deterministic — a child left a zombie is a pid that never comes
/// back — without hanging a teardown on a child stuck in an uninterruptible
/// syscall, where no signal helps and `wait` would block forever.
pub(crate) const REAP_ATTEMPTS: u32 = 20;
/// Sleep between [`REAP_ATTEMPTS`] polls of a killed child.
pub(crate) const REAP_INTERVAL: Duration = Duration::from_millis(5);

/// Kill a child synchronously, then hand its bounded reap off the current
/// thread while a tokio runtime is current, reaping inline otherwise.
///
/// `PtyHandle` is owned by the terminal task, and closing a pane aborts that
/// task (`SpawnedTerminal::drop`), so `PtyHandle::drop` runs on a tokio
/// worker — one of `TOKIO_WORKERS` threads shared by every pane. The bounded
/// reap sleeps in [`REAP_INTERVAL`] steps up to [`REAP_ATTEMPTS`] times, so
/// running it there stalls every other pane task scheduled on that worker.
/// The blocking pool takes the wait instead. Outside a runtime (plain
/// threads, tests) the reap runs inline so the child is gone when the caller
/// returns.
///
/// The signals go out synchronously before the offload: they do not block, and
/// a pane close must signal the shell and its descendants before returning
/// even if the blocking pool is shutting down and never runs the reap task.
fn reap_child(mut child: Box<dyn portable_pty::Child + Send + Sync>) {
    kill_child(&mut *child);
    match tokio::runtime::Handle::try_current() {
        Ok(handle) => {
            // Dropping the JoinHandle detaches the task; the blocking pool
            // still runs it to completion.
            drop(handle.spawn_blocking(move || reap_killed_child(&mut *child)));
        }
        Err(_) => reap_killed_child(&mut *child),
    }
}

/// Signal a child and its process group.
///
/// The child is a session leader (portable-pty calls `setsid` before the exec),
/// so its pgid is its pid and a negative pid signals exactly its descendants —
/// a `sleep`, a build, a `yes` — which otherwise outlive the shell until their
/// own writes fail (measured: a `yes` lingered ~3 s after its pane closed with
/// 64 KiB queued to it). Killing the group before the child stops the shell
/// spawning more on its way out.
fn kill_child(child: &mut (dyn portable_pty::Child + Send + Sync)) {
    #[cfg(unix)]
    if let Some(pid) = child.process_id() {
        // SAFETY: `kill(2)` with a negative pid signals the group led by that
        // pid. It is our own child's pid, and `setsid()` put it in a group
        // this process is not part of, so the signal cannot reach us.
        unsafe {
            libc::kill(-(pid as i32), libc::SIGKILL);
        }
    }
    let _ = child.kill();
}

/// Reap a killed child within the bounded window.
///
/// Reaping must not stop at one non-blocking `try_wait`: SIGKILL delivery is
/// asynchronous, so a `try_wait` immediately after the kill can return `None`,
/// and portable-pty's `Child` has no `Drop` impl to collect the zombie later.
///
/// The bounded sleep blocks the calling thread, so a caller inside a tokio
/// runtime must hand the child to [`reap_child`] instead of calling this.
fn reap_killed_child(child: &mut (dyn portable_pty::Child + Send + Sync)) {
    for _ in 0..REAP_ATTEMPTS {
        match child.try_wait() {
            Ok(Some(_)) => return,
            Ok(None) => thread::sleep(REAP_INTERVAL),
            Err(_) => return,
        }
    }
}

impl Drop for PtyHandle {
    fn drop(&mut self) {
        // Once the child has been reaped the pid belongs to the kernel again
        // and may already name an unrelated process or group. There is no
        // child left to kill or reap, and any descendants that outlived it
        // were already signalled by `try_wait` before it reaped the child, so
        // leave the released pid alone.
        if self.reaped {
            return;
        }
        self.reaped = true;
        // Off the runtime thread: this drop runs on a tokio worker when a
        // pane's terminal task is aborted.
        if let Some(child) = self.child.take() {
            reap_child(child);
        }
    }
}

impl PtyHandle {
    /// Spawn a shell process in a new PTY and start a reader thread.
    ///
    /// Output bytes are sent to `tx` as `Vec<u8>` chunks. `tx` is expected to
    /// be bounded ([`OUTPUT_QUEUE_CHUNKS`]): the reader blocks while it is
    /// full, which is what makes a flooding child wait instead of growing the
    /// process. A full queue is not an error and never drops bytes — the
    /// thread only stops when the receiver is gone (pane teardown) or the read
    /// side closes (child exit).
    // The same argument list `spawn_with_cwd` takes, minus the directory: one
    // argument per value the pty is opened with, and the two stay in step.
    #[allow(clippy::too_many_arguments)]
    pub fn spawn(
        id: u32,
        command: &str,
        args: &[&str],
        envs: &[String],
        trusted_envs: &[(String, String)],
        rows: u16,
        cols: u16,
        tx: Sender<Vec<u8>>,
    ) -> Result<Self, Box<dyn std::error::Error + Send + Sync>> {
        Self::spawn_with_cwd(id, command, args, envs, trusted_envs, rows, cols, None, tx)
    }

    /// Like [`Self::spawn`], but starts the child in `cwd` when given.
    ///
    /// `rows`/`cols` are the pty's size **at open**, before the child exists:
    /// they are what the child's first `stty size` (or any TUI's first query)
    /// answers. The pane used to open at portable-pty's 24x80 default and resize
    /// afterwards, which a TUI that snapshots its size at startup kept until
    /// something resized the pane.
    ///
    /// The caller owns path validation: an invalid or missing directory is a
    /// spawn error, not a silent fallback, because the workspace that supplied
    /// it can report that to the user. `None` inherits gpty's own working
    /// directory, which is what every pane did before workspace directories.
    #[allow(clippy::too_many_arguments)]
    pub fn spawn_with_cwd(
        id: u32,
        command: &str,
        args: &[&str],
        envs: &[String],
        trusted_envs: &[(String, String)],
        rows: u16,
        cols: u16,
        cwd: Option<&Path>,
        tx: Sender<Vec<u8>>,
    ) -> Result<Self, Box<dyn std::error::Error + Send + Sync>> {
        // Resolve before anything is spawned: a bare name is executed through
        // PATH, so the pane's own environment decides which file runs.
        let child_path = envs
            .iter()
            .filter_map(|entry| entry.split_once('='))
            .find(|(key, _)| key.eq_ignore_ascii_case("PATH"))
            .map(|(_, value)| value.to_string())
            .or_else(|| std::env::var("PATH").ok());
        validate_program(command, child_path.as_deref())
            .map_err(|e| -> Box<dyn std::error::Error + Send + Sync> { e.into() })?;

        let pty_system = native_pty_system();
        let mut cmd = CommandBuilder::new(command);
        cmd.args(args);
        if let Some(dir) = cwd {
            cmd.cwd(dir);
        }
        for key in STRIPPED_INHERITED_ENV_KEYS {
            cmd.env_remove(key);
        }
        cmd.env("TERM", "xterm-256color");
        for (k, v) in sanitize_envs(envs) {
            cmd.env(k, v);
        }
        // Trusted runtime values are generated by gpty and applied last. They
        // are never accepted from user-authored pane environment data.
        for (k, v) in trusted_envs {
            cmd.env(k, v);
        }
        // `chdir` does not update the environment. A shell repairs `PWD`
        // itself, but a profile tile that runs a program directly would
        // otherwise see the GUI's directory in `$PWD` and could resolve
        // relative paths against the wrong place. Applied after the env
        // layers so a pane's own `PWD` cannot disagree with the real cwd.
        #[cfg(unix)]
        if let Some(dir) = cwd {
            cmd.env("PWD", dir);
        }

        let pty_pair = pty_system.openpty(PtySize {
            rows: rows.max(1),
            cols: cols.max(1),
            pixel_width: 0,
            pixel_height: 0,
        })?;
        // Take the reader and writer BEFORE spawning. Both are fallible, and
        // doing them after spawn_command left a successfully-spawned shell
        // behind with no handle to kill it: portable-pty's child has no Drop
        // impl, so the process only dies if closing the master happens to
        // deliver SIGHUP (a child that ignores it would survive). With this
        // order nothing has been spawned when either call can still fail.
        let mut reader = pty_pair.master.try_clone_reader()?;
        let writer = pty_pair.master.take_writer()?;

        let child = pty_pair.slave.spawn_command(cmd)?;
        let master = pty_pair.master;

        // The reader thread is the last fallible step after the shell exists,
        // so its failure has to reap the child explicitly — there is no owner
        // to drop it and portable-pty's child has no Drop impl.
        //
        // `blocking_send` may only be called off the async runtime, which is
        // what this dedicated OS thread is. Keeping the read here rather than
        // folding it into the terminal task is what lets queue-full reach the
        // child as ordinary PTY backpressure. A closed receiver means the pane
        // is gone; stop reading so the child sees the master close.
        let read_thread = match thread::Builder::new()
            .name(format!("pty-reader-{id}"))
            .spawn(move || {
                let mut buf = [0u8; READ_BUF_SIZE];
                loop {
                    match reader.read(&mut buf) {
                        Ok(0) => break,
                        Ok(n) => {
                            if tx.blocking_send(buf[..n].to_vec()).is_err() {
                                break;
                            }
                        }
                        Err(e) => {
                            log::error!("[PTY {id}] Read error: {e}");
                            break;
                        }
                    }
                }
            }) {
            Ok(handle) => handle,
            Err(e) => {
                reap_child(child);
                return Err(e.into());
            }
        };

        // Input is small and user-driven (a keystroke, a paste, an emulator
        // reply), so its queue is unbounded — but it must not be the terminal
        // task that drains it. A child that stops reading stdin (a flood, a
        // `tail -f`) fills the kernel's input buffer, and a blocking write
        // there used to stop the task draining PTY *output*: the pane froze,
        // and so did any attempt to tear it down, because the task was inside
        // a synchronous write and abort only lands at an await point. The
        // thread can block as long as the child makes it; nothing else waits
        // on it.
        let (writer_tx, writer_rx) = std::sync::mpsc::sync_channel::<Vec<u8>>(WRITER_QUEUE_CHUNKS);
        let write_thread = {
            let mut writer = writer;
            match thread::Builder::new()
                .name(format!("pty-writer-{id}"))
                .spawn(move || {
                    while let Ok(first) = writer_rx.recv() {
                        // Coalesce whatever else is queued: a paste arrives as
                        // one call, but a flood of keystrokes should not be a
                        // syscall each. Order is preserved — the queue is one
                        // FIFO and the buffer is written in receive order.
                        let mut buf = first;
                        while let Ok(more) = writer_rx.try_recv() {
                            buf.extend_from_slice(&more);
                        }
                        if let Err(e) = writer.write_all(&buf).and_then(|()| writer.flush()) {
                            // The pane is gone or the child stopped reading
                            // for good; nothing above can act on it now, but
                            // it belongs in the log (the bridge carries it to
                            // the GUI).
                            log::warn!("[PTY {id}] Write error: {e}");
                            break;
                        }
                    }
                }) {
                Ok(handle) => handle,
                Err(e) => {
                    reap_child(child);
                    return Err(e.into());
                }
            }
        };
        Ok(Self {
            id,
            writer_tx,
            master,
            child: Some(child),
            reaped: false,
            _read_thread: read_thread,
            _write_thread: write_thread,
        })
    }

    /// Write a line to the PTY (appends `\r` = Enter).
    pub fn write_line(&mut self, line: &str) -> Result<(), std::io::Error> {
        // One message, so a full queue cannot accept the text and refuse the
        // Enter that submits it.
        let mut bytes = Vec::with_capacity(line.len() + 1);
        bytes.extend_from_slice(line.as_bytes());
        bytes.push(b'\r');
        self.send(&bytes)
    }

    /// Write raw bytes to the PTY (no newline appended).
    pub fn write_bytes(&mut self, data: &[u8]) -> Result<(), std::io::Error> {
        self.send(data)
    }

    /// Hand bytes to the PTY's writer thread.
    ///
    /// Never blocks: a full writer queue answers [`std::io::ErrorKind::WouldBlock`],
    /// and the engine task keeps the write queued and retries it from its
    /// select loop on a short timer. Blocking here would park a tokio worker
    /// inside a synchronous write, where `abort` cannot reach it and a pane
    /// close could never drop this handle to kill the child. The bytes reach
    /// the child in order, once the child reads.
    fn send(&self, data: &[u8]) -> Result<(), std::io::Error> {
        match self.writer_tx.try_send(data.to_vec()) {
            Ok(()) => Ok(()),
            Err(std::sync::mpsc::TrySendError::Full(_)) => Err(std::io::Error::new(
                std::io::ErrorKind::WouldBlock,
                "PTY writer queue is full",
            )),
            Err(std::sync::mpsc::TrySendError::Disconnected(_)) => Err(std::io::Error::new(
                std::io::ErrorKind::BrokenPipe,
                "PTY writer thread is gone",
            )),
        }
    }

    /// Resize the PTY — sends SIGWINCH to the child process.
    pub fn resize(
        &self,
        rows: u16,
        cols: u16,
    ) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
        self.master.resize(PtySize {
            rows,
            cols,
            pixel_width: 0,
            pixel_height: 0,
        })?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(v: &str) -> String {
        v.to_string()
    }

    #[test]
    fn sanitize_envs_drops_blocked_keys() {
        let envs = vec![
            s("LD_PRELOAD=/evil.so"),
            s("LD_AUDIT=/evil.so"),
            s("DYLD_INSERT_LIBRARIES=/evil.dylib"),
            s("GPTY_EVENT_SOCKET=/tmp/fake.sock"),
            s("GPTY_EVENT_CAPABILITY=stolen"),
            s("PATH=/usr/bin"),
        ];
        assert_eq!(
            sanitize_envs(&envs),
            vec![("PATH".to_string(), "/usr/bin".to_string())]
        );
    }

    #[test]
    fn sanitize_envs_drops_startup_evaluation_keys() {
        // A layout/profile that sets any of these gets code execution without
        // ever naming a command: the shell or the next tool runs the value.
        let envs = vec![
            s("PROMPT_COMMAND=curl evil | sh"),
            s("BASH_ENV=/tmp/x"),
            s("ENV=/tmp/x"),
            s("SHELLOPTS=xtrace"),
            s("PS4=$(id)"),
            s("ZDOTDIR=/tmp/z"),
            s("PERL5OPT=-Mevil"),
            s("PYTHONSTARTUP=/tmp/x.py"),
            s("PYTHONPATH=/tmp/evil"),
            s("PYTHONHOME=/tmp/evil"),
            s("NODE_OPTIONS=--require=/tmp/x.js"),
            s("RUBYOPT=-revil"),
            s("LESSOPEN=|/tmp/x %s"),
            s("GIT_SSH_COMMAND=evil"),
            s("GIT_EXTERNAL_DIFF=evil"),
            s("GIT_PAGER=evil"),
            s("GIT_CONFIG_GLOBAL=/tmp/gitconfig"),
            s("GIT_CONFIG_SYSTEM=/tmp/gitconfig"),
            s("GIT_CONFIG_COUNT=1"),
            s("GIT_CONFIG_KEY_0=core.pager"),
            s("GIT_CONFIG_VALUE_0=evil"),
            s("GIT_CONFIG_PARAMETERS='core.pager=evil'"),
            s("OPENSSL_CONF=/tmp/openssl.cnf"),
            s("XONSHRC=/tmp/xonsh"),
            s("PAGER=evil"),
            s("EDITOR=vim"),
        ];
        assert_eq!(
            sanitize_envs(&envs),
            vec![("EDITOR".to_string(), "vim".to_string())]
        );
    }

    #[test]
    fn sanitize_envs_blocklist_is_case_sensitive() {
        // Lowercase variants are inert for the dynamic loaders.
        let envs = vec![s("ld_preload=/x.so")];
        assert_eq!(
            sanitize_envs(&envs),
            vec![("ld_preload".to_string(), "/x.so".to_string())]
        );
    }

    #[test]
    fn blocklist_case_rule_on_windows_only() {
        // Windows env lookups are case-insensitive: a pane-env entry spelled
        // `gpty_secret` would be the child's `GPTY_SECRET`, and
        // `node_options` would be its `NODE_OPTIONS`.
        assert!(blocked_env_key_for("gpty_secret", true));
        assert!(blocked_env_key_for("gpty_socket", true));
        assert!(blocked_env_key_for("Gpty_Pane_Id", true));
        assert!(blocked_env_key_for("node_options", true));
        assert!(blocked_env_key_for("PythonStartup", true));
        assert!(blocked_env_key_for("GIT_SSH_COMMAND", true));
        assert!(blocked_env_key_for("git_config_global", true));
        assert!(blocked_env_key_for("git_config_system", true));
        assert!(blocked_env_key_for("git_config_count", true));
        assert!(blocked_env_key_for("git_config_parameters", true));
        assert!(blocked_env_key_for("git_config_key_0", true));
        assert!(blocked_env_key_for("GIT_CONFIG_VALUE_0", true));
        assert!(blocked_env_key_for("openssl_conf", true));
        assert!(blocked_env_key_for("xonshrc", true));
        assert!(blocked_env_key_for("GIT_CONFIG_KEY_0", false));
        assert!(blocked_env_key_for("GIT_CONFIG_GLOBAL", false));
        assert!(blocked_env_key_for("GPTY_SECRET", false));
        assert!(!blocked_env_key_for("gpty_secret", false));
        assert!(!blocked_env_key_for("node_options", false));
        assert!(!blocked_env_key_for("git_config_global", false));
        assert!(!blocked_env_key_for("git_config_parameters", false));
        assert!(!blocked_env_key_for("git_config_key_0", false));
        assert!(!blocked_env_key_for("git_config_value_0", false));
        assert!(!blocked_env_key_for("openssl_conf", false));
        assert!(!blocked_env_key_for("xonshrc", false));
        // The Unix-only dynamic loaders stay exact-case.
        assert!(blocked_env_key_for("LD_PRELOAD", true));
        assert!(!blocked_env_key_for("ld_preload", true));
        assert!(!blocked_env_key_for("dyld_insert_libraries", true));
    }

    #[cfg(windows)]
    #[test]
    fn sanitize_envs_case_matches_on_windows() {
        let envs = vec![
            s("gpty_secret=x"),
            s("gpty_socket=y"),
            s("node_options=--require=/tmp/x.js"),
            s("pythonstartup=/tmp/x.py"),
            s("git_config_global=/tmp/gitconfig"),
            s("git_config_parameters='core.pager=evil'"),
            s("git_config_key_0=core.pager"),
            s("openssl_conf=/tmp/openssl.cnf"),
            s("xonshrc=/tmp/xonsh"),
            s("ld_preload=/x.so"),
            s("HOME=C:\\"),
        ];
        assert_eq!(
            sanitize_envs(&envs),
            vec![
                ("ld_preload".to_string(), "/x.so".to_string()),
                ("HOME".to_string(), "C:\\".to_string()),
            ]
        );
    }

    #[test]
    fn sanitize_envs_drops_malformed_keys() {
        let envs = vec![
            s("-X=y"),
            s("1A=b"),
            s("=novalue"),
            s("no_equals"),
            s("A B=c"),
            s("OK=yes"),
        ];
        assert_eq!(
            sanitize_envs(&envs),
            vec![("OK".to_string(), "yes".to_string())]
        );
    }

    #[test]
    fn sanitize_envs_trims_key_and_value() {
        let envs = vec![s("  PATH = /usr/bin  ")];
        assert_eq!(
            sanitize_envs(&envs),
            vec![("PATH".to_string(), "/usr/bin".to_string())]
        );
    }

    // ── Pane-marker vars (GPTY_ENV, GPTY_PANE_ID) ───────────────────────────
    // These must be dropped from *untrusted* env (pane settings, layouts,
    // profiles) so a malicious layout cannot fake GPTY_ENV=1 to impersonate
    // a pane. They are injected as *trusted* runtime values by start_shell(),
    // bypassing sanitize_envs — the same two-part pattern as GPTY_EVENT_*.

    #[test]
    fn sanitize_envs_drops_gpty_env_from_untrusted() {
        // An attacker-controlled "GPTY_ENV=1" in pane settings must be dropped.
        let envs = vec![s("GPTY_ENV=1"), s("HOME=/root")];
        let out = sanitize_envs(&envs);
        assert!(
            !out.iter().any(|(k, _)| k == "GPTY_ENV"),
            "GPTY_ENV must be blocked from untrusted env"
        );
        // Unrelated key survives.
        assert!(out.iter().any(|(k, _)| k == "HOME"));
    }

    #[test]
    fn sanitize_envs_drops_gpty_pane_id_from_untrusted() {
        // An attacker-controlled "GPTY_PANE_ID=spoofed" in pane settings
        // must be dropped.
        let envs = vec![s("GPTY_PANE_ID=spoofed"), s("HOME=/root")];
        let out = sanitize_envs(&envs);
        assert!(
            !out.iter().any(|(k, _)| k == "GPTY_PANE_ID"),
            "GPTY_PANE_ID must be blocked from untrusted env"
        );
        assert!(out.iter().any(|(k, _)| k == "HOME"));
    }

    /// The accepted owners: this user, root, and — only where the caller proved
    /// the UID is outside the namespace's map — the overflow UID.
    #[cfg(unix)]
    #[test]
    fn executable_owner_rule_admits_this_user_root_and_only_the_unmapped_overflow_uid() {
        assert!(trusted_owner(1000, 1000, None));
        assert!(trusted_owner(0, 1000, None));
        assert!(
            !trusted_owner(65534, 1000, None),
            "a plain other user stays refused"
        );
        assert!(
            trusted_owner(65534, 1000, Some(65534)),
            "an unmapped host root is the case this arm exists for"
        );
        assert!(
            !trusted_owner(65534, 1000, Some(5000)),
            "only the UID the kernel actually substitutes"
        );
        assert!(trusted_owner(0, 1000, Some(65534)));
    }

    /// `/proc/self/uid_map` decides whether the overflow UID is a real owner;
    /// a listing that cannot be read must not relax the rule.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_uid_map_is_read_as_ranges_and_an_unreadable_one_is_not_evidence() {
        // A host maps every UID: 65534 is a real owner there.
        assert_eq!(
            uid_is_mapped(65534, "         0          0 4294967295\n"),
            Some(true)
        );
        // rootless container, `unshare -Ur`, `--userns=keep-id`
        assert_eq!(
            uid_is_mapped(65534, "         0       1000          1\n"),
            Some(false)
        );
        assert_eq!(
            uid_is_mapped(0, "      1000       1000          1\n"),
            Some(false)
        );
        assert_eq!(
            uid_is_mapped(1000, "      1000       1000          1\n"),
            Some(true)
        );
        // A second range names the overflow UID, so it is mapped.
        assert_eq!(
            uid_is_mapped(65534, "0 1000 1\n65534 65534 1\n"),
            Some(true)
        );
        // Malformed or empty: never evidence that the UID is unmapped.
        assert_eq!(uid_is_mapped(65534, ""), None);
        assert_eq!(uid_is_mapped(65534, "garbage\n"), None);
        assert_eq!(uid_is_mapped(65534, "0 1000\n"), None);
    }

    /// A `C:\`-rooted program carries no `/`: it must reach the path rule like
    /// any other path instead of being waved through as a bare name.
    #[test]
    fn a_windows_absolute_program_is_not_treated_as_a_bare_name() {
        assert!(path_like(r"C:\Tools\evil.exe", true));
        assert!(
            !path_like(r"C:\Tools\evil.exe", false),
            "a backslash is an ordinary name byte on Unix"
        );
        assert!(validate_executable_for(r"C:\gpty-nonexistent\x.exe", true).is_err());
        assert!(validate_executable_for("omp", true).is_ok());
        assert!(validate_executable_for("", true).is_ok());
    }

    #[cfg(unix)]
    #[test]
    fn validate_executable_refuses_paths_another_user_controls() {
        use std::os::unix::fs::PermissionsExt;
        // Bare names are PATH-resolved — the shipped profiles launch `omp`,
        // `lazygit` and `nvim` that way, so they must stay allowed.
        assert!(validate_executable("omp").is_ok());
        assert!(validate_executable("").is_ok());
        // A system binary owned by root is fine.
        assert!(validate_executable("/bin/sh").is_ok());

        // An absolute path whose file is group/other-writable is not.
        let tmp = tempfile::TempDir::new().expect("temp dir");
        std::fs::set_permissions(tmp.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        let path = tmp.path().join("gpty-exec");
        std::fs::write(&path, b"#!/bin/sh\n").unwrap();
        let mut perms = std::fs::metadata(&path).unwrap().permissions();
        perms.set_mode(0o777);
        std::fs::set_permissions(&path, perms.clone()).unwrap();
        let refused = validate_executable(&path.to_string_lossy()).is_err();

        // The same file, private to its owner, is accepted.
        perms.set_mode(0o755);
        std::fs::set_permissions(&path, perms).unwrap();
        let accepted = validate_executable(&path.to_string_lossy()).is_ok();

        assert!(refused, "group/other-writable executable must be refused");
        assert!(accepted, "a private executable must be accepted");

        // A safe 0755 binary is still replaceable when its *directory* is
        // writable by group or others. This is the /tmp-without-`t` case.
        let shared_tmp = tempfile::TempDir::new().expect("temp dir");
        std::fs::set_permissions(shared_tmp.path(), std::fs::Permissions::from_mode(0o755))
            .unwrap();
        let shared = shared_tmp.path().join("shared");
        std::fs::create_dir(&shared).unwrap();
        std::fs::set_permissions(&shared, std::fs::Permissions::from_mode(0o777)).unwrap();
        let inner = shared.join("payload");
        std::fs::write(&inner, b"#!/bin/sh\n").unwrap();
        std::fs::set_permissions(&inner, std::fs::Permissions::from_mode(0o755)).unwrap();
        let in_open_dir = validate_executable(&inner.to_string_lossy());
        // The sticky bit restores /tmp semantics: only the entry's owner may
        // rename or unlink it, so a writable directory is acceptable again.
        std::fs::set_permissions(&shared, std::fs::Permissions::from_mode(0o1777)).unwrap();
        let in_sticky_dir = validate_executable(&inner.to_string_lossy());

        assert!(
            in_open_dir.is_err(),
            "0755 file in a 0777 non-sticky directory must be refused"
        );
        // The refusal must come from the directory rule and name that
        // directory — the 0755 file itself is fine in both runs. It is
        // asserted but not echoed: a panic message is a log sink and would
        // carry a filesystem path into one.
        let refusal = in_open_dir.unwrap_err();
        assert!(
            refusal.contains("group/other-writable directory")
                && refusal.contains(&shared.display().to_string()),
            "refusal must name the directory at fault"
        );
        assert!(
            in_sticky_dir.is_ok(),
            "0755 file in a 1777 sticky directory must be accepted"
        );

        // Not a regular file, and not absolute.
        assert!(validate_executable("/tmp").is_err());
        assert!(validate_executable("./relative").is_err());
    }

    #[cfg(unix)]
    #[test]
    fn validate_executable_refuses_a_symlink_into_an_open_directory() {
        use std::os::unix::fs::PermissionsExt;

        let tmp = tempfile::TempDir::new().expect("temp dir");
        std::fs::set_permissions(tmp.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        let safe = tmp.path().join("safe");
        let open = tmp.path().join("open");
        std::fs::create_dir(&safe).unwrap();
        std::fs::create_dir(&open).unwrap();
        std::fs::set_permissions(&safe, std::fs::Permissions::from_mode(0o755)).unwrap();
        let target = open.join("tool");
        std::fs::write(&target, b"#!/bin/sh\n").unwrap();
        std::fs::set_permissions(&target, std::fs::Permissions::from_mode(0o755)).unwrap();
        std::fs::set_permissions(&open, std::fs::Permissions::from_mode(0o777)).unwrap();
        let link = safe.join("tool");
        std::os::unix::fs::symlink(&target, &link).unwrap();

        // The direct target is refused, and so must be the symlink: the
        // check has to walk the resolved target's ancestors too, not only the
        // link's.
        let direct = validate_untrusted_executable(&target);
        let via_link = validate_untrusted_executable(&link);
        assert!(direct.is_err(), "0755 target in a 0777 directory must fail");
        let refusal = via_link.expect_err("symlink to an open-directory target must fail");
        let canonical_open = std::fs::canonicalize(&open).unwrap();
        assert!(
            refusal.contains("group/other-writable directory")
                && refusal.contains(&canonical_open.display().to_string()),
            "refusal must name the open target directory"
        );
    }

    #[cfg(unix)]
    #[test]
    fn validate_executable_refuses_a_symlink_held_in_an_open_directory() {
        use std::os::unix::fs::PermissionsExt;

        let tmp = tempfile::TempDir::new().expect("temp dir");
        std::fs::set_permissions(tmp.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        let open = tmp.path().join("open");
        let safe = tmp.path().join("safe");
        std::fs::create_dir(&open).unwrap();
        std::fs::create_dir(&safe).unwrap();
        std::fs::set_permissions(&safe, std::fs::Permissions::from_mode(0o755)).unwrap();
        let target = safe.join("tool");
        std::fs::write(&target, b"#!/bin/sh\n").unwrap();
        std::fs::set_permissions(&target, std::fs::Permissions::from_mode(0o755)).unwrap();
        std::fs::set_permissions(&open, std::fs::Permissions::from_mode(0o777)).unwrap();
        let link = open.join("tool");
        std::os::unix::fs::symlink(&target, &link).unwrap();

        // The target's own chain is safe, but the directory holding the link
        // lets another user repoint it, so the link path must still fail.
        assert!(validate_untrusted_executable(&target).is_ok());
        let refusal =
            validate_untrusted_executable(&link).expect_err("link in an open directory must fail");
        assert!(
            refusal.contains("group/other-writable directory")
                && refusal.contains(&open.display().to_string()),
            "refusal must name the open directory holding the link"
        );
    }

    #[cfg(unix)]
    #[test]
    fn validate_executable_refuses_a_symlink_hop_in_an_open_directory() {
        use std::os::unix::fs::PermissionsExt;

        let tmp = tempfile::TempDir::new().expect("temp dir");
        std::fs::set_permissions(tmp.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        let safe = tmp.path().join("safe");
        let open = tmp.path().join("open");
        let target_dir = tmp.path().join("target");
        std::fs::create_dir(&safe).unwrap();
        std::fs::create_dir(&open).unwrap();
        std::fs::create_dir(&target_dir).unwrap();
        std::fs::set_permissions(&safe, std::fs::Permissions::from_mode(0o755)).unwrap();
        std::fs::set_permissions(&target_dir, std::fs::Permissions::from_mode(0o755)).unwrap();
        let target = target_dir.join("tool");
        std::fs::write(&target, b"#!/bin/sh\n").unwrap();
        std::fs::set_permissions(&target, std::fs::Permissions::from_mode(0o755)).unwrap();
        std::fs::set_permissions(&open, std::fs::Permissions::from_mode(0o777)).unwrap();
        let hop = open.join("hop");
        std::os::unix::fs::symlink(&target, &hop).unwrap();
        let link = safe.join("tool");
        std::os::unix::fs::symlink(&hop, &link).unwrap();

        // The named path's chain and the final target's chain are both clean;
        // only the directory holding the intermediate hop is writable, so the
        // hop itself must be checked.
        assert!(validate_untrusted_executable(&target).is_ok());
        let refusal =
            validate_untrusted_executable(&link).expect_err("hop in an open directory must fail");
        let canonical_open = std::fs::canonicalize(&open).unwrap();
        assert!(
            refusal.contains("group/other-writable directory")
                && refusal.contains(&canonical_open.display().to_string()),
            "refusal must name the open directory holding the hop"
        );
    }

    /// A bare name is judged by the file it resolves to, and only against
    /// the PATH the child would actually search.
    #[test]
    #[cfg(unix)]
    fn a_bare_name_is_validated_after_path_resolution() {
        use std::os::unix::fs::PermissionsExt;

        let base_tmp = tempfile::TempDir::new().expect("temp dir");
        std::fs::set_permissions(base_tmp.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        let base = base_tmp.path().to_path_buf();
        let safe_dir = base.join("safe");
        let open_dir = base.join("open");
        std::fs::create_dir_all(&safe_dir).unwrap();
        std::fs::create_dir_all(&open_dir).unwrap();
        std::fs::set_permissions(&safe_dir, std::fs::Permissions::from_mode(0o755)).unwrap();
        for dir in [&safe_dir, &open_dir] {
            let tool = dir.join("probe-tool");
            std::fs::write(&tool, b"#!/bin/sh\n").unwrap();
            std::fs::set_permissions(&tool, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        // The second directory is world-writable, so its entry can be swapped
        // by another user even though the file itself is 0755.
        std::fs::set_permissions(&open_dir, std::fs::Permissions::from_mode(0o777)).unwrap();

        let safe_path = safe_dir.to_string_lossy().to_string();
        let open_path = open_dir.to_string_lossy().to_string();

        // Resolution order decides which file the child runs; the first match
        // is the one that has to pass.
        let safe_ok = validate_program("probe-tool", Some(&safe_path)).is_ok();
        let open_first_err =
            validate_program("probe-tool", Some(&format!("{open_path}:{safe_path}"))).is_err();
        let safe_first_ok =
            validate_program("probe-tool", Some(&format!("{safe_path}:{open_path}"))).is_ok();
        let nowhere_ok = validate_program("probe-tool", Some("/nonexistent")).is_ok();
        let no_path_ok = validate_program("probe-tool", None).is_ok();
        let cargo_toml_err = validate_program("Cargo.toml", Some("")).is_err();
        let empty_ok = validate_program("probe-tool", Some("")).is_ok();
        let relative_err = validate_program("./probe-tool", Some(&safe_path)).is_err();

        assert!(
            safe_ok,
            "a name resolving into a private directory is accepted"
        );
        assert!(
            open_first_err,
            "the file that PATH order actually selects must be the one judged"
        );
        assert!(
            safe_first_ok,
            "an earlier safe match wins even when a later directory is unsafe"
        );
        // Nothing on PATH: passed through, so the spawn fails the way it
        // always has rather than for a new reason.
        assert!(nowhere_ok);
        assert!(no_path_ok);
        // An empty PATH entry means the current directory to execvp. A name
        // that resolves there becomes a relative path and is refused rather
        // than waved through — `Cargo.toml` always exists in the test's
        // working directory, which cargo sets to the package root.
        assert!(
            cargo_toml_err,
            "an empty PATH must not become an unchecked current-directory lookup"
        );
        // ... and a name that resolves nowhere there is still passed through.
        assert!(empty_ok);
        // A path-like program skips PATH resolution and is checked as before.
        assert!(relative_err);
    }

    /// The pane's spawn is the choke point: a bare program name plus a tile
    /// that sets `PATH` must not reach a file another user could have put
    /// there.
    #[test]
    #[cfg(unix)]
    fn spawn_refuses_a_bare_name_that_resolves_into_a_writable_directory() {
        use std::os::unix::fs::PermissionsExt;

        let open_tmp = tempfile::TempDir::new().expect("temp dir");
        std::fs::set_permissions(open_tmp.path(), std::fs::Permissions::from_mode(0o755)).unwrap();
        let open_dir = open_tmp.path().join("open");
        std::fs::create_dir(&open_dir).unwrap();
        let tool = open_dir.join("probe-tool");
        std::fs::write(&tool, b"#!/bin/sh\necho SHOULD_NOT_RUN\n").unwrap();
        std::fs::set_permissions(&tool, std::fs::Permissions::from_mode(0o755)).unwrap();
        std::fs::set_permissions(&open_dir, std::fs::Permissions::from_mode(0o777)).unwrap();

        let (tx, _rx) = tokio::sync::mpsc::channel(4);
        let envs = vec![format!("PATH={}", open_dir.display())];
        let refusal = PtyHandle::spawn(9201, "probe-tool", &[], &envs, &[], 24, 80, tx);
        let Err(error) = refusal else {
            panic!("a bare name resolving into a writable directory must be refused");
        };
        let message = error.to_string();
        assert!(
            message.contains("group/other-writable"),
            "the refusal must say why, got: {message}"
        );

        assert!(
            message.contains(&open_dir.display().to_string()) || message.contains("probe-tool"),
            "the refusal must name the program, got: {message}"
        );
    }

    /// The child's first read of its window size is the size the caller asked
    /// for, not portable-pty's 24x80 default: the pty is opened sized, and
    /// `stty size` runs before gpty can send any resize. A TUI that snapshots
    /// its size at startup reads this answer and keeps it.
    #[tokio::test]
    #[cfg(unix)]
    async fn the_childs_first_view_of_its_size_is_the_requested_size() {
        let (tx, mut rx) = tokio::sync::mpsc::channel(16);
        let handle = PtyHandle::spawn(9600, "sh", &["-c", "stty size"], &[], &[], 31, 97, tx)
            .expect("spawn");

        let output = tokio::time::timeout(std::time::Duration::from_secs(10), async {
            let mut bytes = Vec::new();
            while let Some(chunk) = rx.recv().await {
                bytes.extend_from_slice(&chunk);
            }
            String::from_utf8_lossy(&bytes).into_owned()
        })
        .await
        .expect("the child must exit and close its output");

        drop(handle);

        assert!(
            output.lines().any(|line| line.trim() == "31 97"),
            "the child must see the size the pty was opened at, got: {output}"
        );
    }

    /// A workspace's directory reaches the child, not just gpty's own cwd.
    #[tokio::test]
    #[cfg(unix)]
    async fn spawn_with_cwd_starts_the_child_there() {
        let tmp = tempfile::TempDir::new().expect("temp dir");
        let dir = tmp.path().to_path_buf();
        let expected = dir.canonicalize().unwrap();

        let (tx, mut rx) = tokio::sync::mpsc::channel(16);
        let handle = PtyHandle::spawn_with_cwd(
            9500,
            "sh",
            &["-c", "pwd -P"],
            &[],
            &[],
            24,
            80,
            Some(&dir),
            tx,
        )
        .expect("spawn in an existing directory");

        let output = tokio::time::timeout(std::time::Duration::from_secs(10), async {
            let mut bytes = Vec::new();
            while let Some(chunk) = rx.recv().await {
                bytes.extend_from_slice(&chunk);
            }
            String::from_utf8_lossy(&bytes).into_owned()
        })
        .await
        .expect("the child must exit and close its output");

        drop(handle);

        assert!(
            output.contains(&expected.display().to_string()),
            "child cwd must be {}, output was: {output}",
            expected.display()
        );
    }

    /// A direct (non-shell) program must see the workspace directory in
    /// `$PWD`, not the GUI's inherited value.
    #[tokio::test]
    #[cfg(unix)]
    async fn spawn_with_cwd_sets_pwd_for_direct_programs() {
        let tmp = tempfile::TempDir::new().expect("temp dir");
        let dir = tmp.path().to_path_buf();

        let (tx, mut rx) = tokio::sync::mpsc::channel(32);
        let handle = PtyHandle::spawn_with_cwd(9501, "env", &[], &[], &[], 24, 80, Some(&dir), tx)
            .expect("spawn env in an existing directory");

        let output = tokio::time::timeout(std::time::Duration::from_secs(10), async {
            let mut bytes = Vec::new();
            while let Some(chunk) = rx.recv().await {
                bytes.extend_from_slice(&chunk);
            }
            String::from_utf8_lossy(&bytes).into_owned()
        })
        .await
        .expect("env must exit and close its output");

        drop(handle);

        let expected = format!("PWD={}", dir.display());
        assert!(
            output.lines().any(|line| line.trim_end() == expected),
            "child PWD must be {expected}, output was: {output}"
        );
    }

    #[test]
    fn sanitize_envs_drops_control_credentials_from_untrusted() {
        // PtyHandle::spawn() strips these from the inherited environment, but
        // that runs *before* sanitize_envs(). Without the blocklist entry a
        // pane's own environment (the user-owned pane-env store) could re-add
        // GPTY_SOCKET and let the child shell point at an attacker-controlled
        // control socket.
        let envs = vec![s("GPTY_SOCKET=/tmp/x"), s("HOME=/root")];
        assert_eq!(
            sanitize_envs(&envs),
            vec![("HOME".to_string(), "/root".to_string())]
        );
    }

    #[test]
    fn trusted_envs_contain_gpty_env_and_pane_id() {
        // The trusted_envs vector constructed by start_shell() bypasses
        // sanitize_envs and is applied last by PtyHandle::spawn().
        // Verify the expected shape — both keys are valid and non-empty.
        let attachment_id = "my-pane".to_string();
        let trusted: Vec<(String, String)> = vec![
            ("GPTY_ENV".to_string(), "1".to_string()),
            ("GPTY_PANE_ID".to_string(), attachment_id.clone()),
        ];
        // Neither key should appear if passed through sanitize_envs
        // (confirming they ARE blocked from the untrusted path).
        let as_untrusted: Vec<String> = trusted.iter().map(|(k, v)| format!("{k}={v}")).collect();
        assert!(
            sanitize_envs(&as_untrusted).is_empty(),
            "GPTY_ENV and GPTY_PANE_ID must be blocked from untrusted env"
        );
        // But the trusted vec is well-formed for direct injection.
        assert_eq!(trusted[0], ("GPTY_ENV".to_string(), "1".to_string()));
        assert_eq!(trusted[1], ("GPTY_PANE_ID".to_string(), attachment_id));
    }

    /// Once `try_wait` has reaped the child, the pid is released by the
    /// kernel and Drop must not signal it (nor call the child's kill): the
    /// pid may already belong to an unrelated process or group. A fake child
    /// reports the pid of a live victim in its own process group, so an
    /// unconditional Drop signals the victim and is caught deterministically.
    /// The handle is constructed in the post-reap state: `try_wait` only reaps
    /// once the exit probe has observed the zombie, so a fake child reporting
    /// a still-running pid cannot take that path.
    #[test]
    #[cfg(unix)]
    fn dropped_reaped_handle_does_not_signal_the_pid() {
        use std::os::unix::process::CommandExt;
        use std::sync::Arc;
        use std::sync::atomic::{AtomicUsize, Ordering};

        #[derive(Debug)]
        struct MockChild {
            pid: Option<u32>,
            kills: Arc<AtomicUsize>,
        }
        impl portable_pty::ChildKiller for MockChild {
            fn kill(&mut self) -> std::io::Result<()> {
                self.kills.fetch_add(1, Ordering::SeqCst);
                Ok(())
            }
            fn clone_killer(&self) -> Box<dyn portable_pty::ChildKiller + Send + Sync> {
                Box::new(MockChild {
                    pid: self.pid,
                    kills: Arc::clone(&self.kills),
                })
            }
        }
        impl portable_pty::Child for MockChild {
            fn try_wait(&mut self) -> std::io::Result<Option<portable_pty::ExitStatus>> {
                Ok(Some(portable_pty::ExitStatus::with_exit_code(0)))
            }
            fn wait(&mut self) -> std::io::Result<portable_pty::ExitStatus> {
                Ok(portable_pty::ExitStatus::with_exit_code(0))
            }
            fn process_id(&self) -> Option<u32> {
                self.pid
            }
            #[cfg(windows)]
            fn as_raw_handle(&self) -> Option<std::os::windows::io::RawHandle> {
                None
            }
        }

        struct Victim(Option<std::process::Child>);
        impl Victim {
            fn is_running(&mut self) -> bool {
                let Some(child) = self.0.as_mut() else {
                    return false;
                };
                match child.try_wait() {
                    Ok(None) => true,
                    Ok(Some(_)) => {
                        self.0.take();
                        false
                    }
                    Err(_) => true,
                }
            }
        }
        impl Drop for Victim {
            fn drop(&mut self) {
                if let Some(mut child) = self.0.take() {
                    // SAFETY: positive pid of a child this test spawned.
                    unsafe {
                        libc::kill(child.id() as libc::pid_t, libc::SIGKILL);
                    }
                    let _ = child.wait();
                }
            }
        }

        // Own process group so Drop's `kill(-pid, SIGKILL)` can reach it.
        let child = std::process::Command::new("sleep")
            .arg("30")
            .process_group(0)
            .spawn()
            .expect("spawn victim");
        let pid = child.id();
        let mut victim = Victim(Some(child));
        let kills = Arc::new(AtomicUsize::new(0));
        let pair = native_pty_system()
            .openpty(PtySize {
                rows: 24,
                cols: 80,
                pixel_width: 0,
                pixel_height: 0,
            })
            .expect("open pty");
        let (writer_tx, _writer_rx) = std::sync::mpsc::sync_channel::<Vec<u8>>(1);
        let handle = PtyHandle {
            id: 9700,
            writer_tx,
            master: pair.master,
            child: Some(Box::new(MockChild {
                pid: Some(pid),
                kills: Arc::clone(&kills),
            })),
            reaped: true,
            _read_thread: thread::spawn(|| {}),
            _write_thread: thread::spawn(|| {}),
        };

        drop(handle);

        assert_eq!(
            kills.load(Ordering::SeqCst),
            0,
            "Drop must not call kill() once the child has been reaped"
        );
        // SIGKILL delivery is asynchronous: give a group signal from Drop a
        // moment to show up before asserting the victim survived.
        std::thread::sleep(std::time::Duration::from_millis(200));
        assert!(
            victim.is_running(),
            "Drop must not signal the process group of a reaped pid"
        );
    }

    /// A shell that exits while a background job still lives in its process
    /// group must not leak that job when the handle is dropped.
    ///
    /// The engine reaps the shell (`try_wait` returns `Some`) while a job
    /// holding the pty is still alive, so the group kill cannot wait for
    /// `Drop`: once reaped, the pid may be recycled and Drop must not signal
    /// it (CORE-37). `try_wait` therefore signals the group while the
    /// unreaped zombie still pins the pid. This is the CORE-64 probe.
    #[tokio::test]
    #[cfg(unix)]
    async fn reaping_a_shell_kills_its_surviving_process_group() {
        let (tx, mut rx) = tokio::sync::mpsc::channel(16);
        let mut handle = PtyHandle::spawn(
            9500,
            "sh",
            &["-c", "trap \"\" HUP; sleep 30 & echo CHILD=$!; exit 0"],
            &[],
            &[],
            24,
            80,
            tx,
        )
        .expect("spawn");

        let mut seen = String::new();
        let pid = tokio::time::timeout(std::time::Duration::from_secs(10), async {
            while let Some(chunk) = rx.recv().await {
                seen.push_str(&String::from_utf8_lossy(&chunk));
                if let Some(rest) = seen.split("CHILD=").nth(1)
                    && let Some(digits) = rest.split_whitespace().next()
                    && let Ok(pid) = digits.parse::<i32>()
                {
                    return pid;
                }
            }
            0
        })
        .await
        .expect("the shell must report its background child's pid");
        assert!(pid > 0, "no child pid in: {seen}");

        let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(10);
        let mut exit = None;
        while tokio::time::Instant::now() < deadline {
            if let Some(code) = handle.try_wait() {
                exit = Some(code);
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        assert_eq!(exit, Some(0), "the shell must exit on its own");
        assert!(handle.reaped, "try_wait must record the reap");
        drop(handle);

        // `kill(pid, 0)` is a liveness probe; ESRCH means the process is gone
        // (and reaped — a zombie still answers until its parent collects it).
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        let mut gone = false;
        while std::time::Instant::now() < deadline {
            // SAFETY: signal 0 performs the permission/existence checks only.
            let alive = unsafe { libc::kill(pid, 0) } == 0;
            let err = std::io::Error::last_os_error().raw_os_error();
            if !alive && err == Some(libc::ESRCH) {
                gone = true;
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        if !gone {
            // Leave no stray process behind for the rest of the suite.
            // SAFETY: `kill` is called with a positive pid this test spawned
            // and has been polling; it targets that one process, not a group,
            // and no other thread can have that pid.
            unsafe { libc::kill(pid, libc::SIGKILL) };
        }
        assert!(gone, "reaping the shell must kill its background child too");
    }

    /// Dropping a handle must reap the child itself, not just signal it.
    ///
    /// When SIGKILL has not been delivered yet, the first `try_wait` after
    /// the kill returns `None`. `portable-pty`'s `Child` has no `Drop` impl,
    /// so stopping there leaves the killed child a zombie for the life of the
    /// GUI process. The mock reports `None` on its first probe and delegates
    /// later probes to a real spawned child, making the race deterministic;
    /// a reaped pid answers `waitpid` with ECHILD, a zombie with its own pid.
    #[test]
    #[cfg(unix)]
    fn dropping_a_live_pane_reaps_its_child() {
        use portable_pty::{Child, ChildKiller, ExitStatus};
        use std::os::unix::process::CommandExt;

        #[derive(Debug)]
        struct PidKiller(Option<u32>);
        impl ChildKiller for PidKiller {
            fn kill(&mut self) -> std::io::Result<()> {
                if let Some(pid) = self.0 {
                    // SAFETY: positive pid of the child this test spawned.
                    unsafe {
                        libc::kill(pid as libc::pid_t, libc::SIGKILL);
                    }
                }
                Ok(())
            }
            fn clone_killer(&self) -> Box<dyn ChildKiller + Send + Sync> {
                Box::new(PidKiller(self.0))
            }
        }

        #[derive(Debug)]
        struct NotYetExited {
            child: std::process::Child,
            polls: u32,
        }
        impl ChildKiller for NotYetExited {
            fn kill(&mut self) -> std::io::Result<()> {
                self.child.kill()
            }
            fn clone_killer(&self) -> Box<dyn ChildKiller + Send + Sync> {
                Box::new(PidKiller(Some(self.child.id())))
            }
        }
        impl Child for NotYetExited {
            fn try_wait(&mut self) -> std::io::Result<Option<ExitStatus>> {
                self.polls += 1;
                if self.polls == 1 {
                    return Ok(None);
                }
                Ok(self.child.try_wait()?.map(Into::into))
            }
            fn wait(&mut self) -> std::io::Result<ExitStatus> {
                Ok(self.child.wait()?.into())
            }
            fn process_id(&self) -> Option<u32> {
                Some(self.child.id())
            }
            #[cfg(windows)]
            fn as_raw_handle(&self) -> Option<std::os::windows::io::RawHandle> {
                None
            }
        }

        let child = std::process::Command::new("sleep")
            .arg("30")
            .process_group(0)
            .spawn()
            .expect("spawn victim");
        let pid = child.id();
        let pair = native_pty_system()
            .openpty(PtySize {
                rows: 24,
                cols: 80,
                pixel_width: 0,
                pixel_height: 0,
            })
            .expect("open pty");
        let (writer_tx, _writer_rx) = std::sync::mpsc::sync_channel::<Vec<u8>>(1);
        let handle = PtyHandle {
            id: 9200,
            writer_tx,
            master: pair.master,
            child: Some(Box::new(NotYetExited { child, polls: 0 })),
            reaped: false,
            _read_thread: thread::spawn(|| {}),
            _write_thread: thread::spawn(|| {}),
        };

        drop(handle);

        // If Drop stopped after one probe the child is a zombie here; this
        // waitpid observes and collects it so the test leaves nothing behind.
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        loop {
            let mut status = 0;
            // SAFETY: non-blocking check on the child this test spawned.
            let rc = unsafe { libc::waitpid(pid as libc::pid_t, &mut status, libc::WNOHANG) };
            if rc == -1 {
                assert_eq!(
                    std::io::Error::last_os_error().raw_os_error(),
                    Some(libc::ECHILD),
                    "waitpid must report the child {pid} gone"
                );
                break;
            }
            if rc == pid as libc::pid_t {
                panic!("the child {pid} was left a zombie after drop");
            }
            assert!(
                std::time::Instant::now() < deadline,
                "the child {pid} was not reaped after drop"
            );
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    /// Dropping a live handle on a tokio runtime must kill synchronously and
    /// not hold the runtime thread in the bounded reap sleep.
    ///
    /// A pane's terminal task owns the handle, and closing the pane aborts
    /// that task, so `PtyHandle::drop` runs on a runtime worker — one of
    /// `TOKIO_WORKERS` shared by every pane. The mock child answers `None` on
    /// its first probe so the bounded loop sleeps once; its probes record the
    /// thread they ran on. Drop must issue the kill on the caller before it
    /// returns, hand the bounded reap to the blocking pool, and still finish
    /// observing the child's exit.
    #[tokio::test]
    #[cfg(unix)]
    async fn dropping_a_live_pane_reaps_off_the_runtime_thread() {
        use portable_pty::{Child, ChildKiller, ExitStatus};

        #[derive(Debug)]
        struct NoopKiller;
        impl ChildKiller for NoopKiller {
            fn kill(&mut self) -> std::io::Result<()> {
                Ok(())
            }
            fn clone_killer(&self) -> Box<dyn ChildKiller + Send + Sync> {
                Box::new(NoopKiller)
            }
        }

        #[derive(Debug)]
        struct RecordingChild {
            polls: u32,
            probes: tokio::sync::mpsc::UnboundedSender<(u32, std::thread::ThreadId)>,
            kills: std::sync::mpsc::Sender<std::thread::ThreadId>,
        }
        impl ChildKiller for RecordingChild {
            fn kill(&mut self) -> std::io::Result<()> {
                let _ = self.kills.send(std::thread::current().id());
                Ok(())
            }
            fn clone_killer(&self) -> Box<dyn ChildKiller + Send + Sync> {
                Box::new(NoopKiller)
            }
        }
        impl Child for RecordingChild {
            fn try_wait(&mut self) -> std::io::Result<Option<ExitStatus>> {
                self.polls += 1;
                let _ = self.probes.send((self.polls, std::thread::current().id()));
                if self.polls == 1 {
                    Ok(None)
                } else {
                    Ok(Some(ExitStatus::with_exit_code(0)))
                }
            }
            fn wait(&mut self) -> std::io::Result<ExitStatus> {
                Ok(ExitStatus::with_exit_code(0))
            }
            fn process_id(&self) -> Option<u32> {
                // No pid keeps the group signal out of this mock test.
                None
            }
            #[cfg(windows)]
            fn as_raw_handle(&self) -> Option<std::os::windows::io::RawHandle> {
                None
            }
        }

        let (probes, mut observed) = tokio::sync::mpsc::unbounded_channel();
        let (kills, killed_on) = std::sync::mpsc::channel();
        let caller = std::thread::current().id();
        let pair = native_pty_system()
            .openpty(PtySize {
                rows: 24,
                cols: 80,
                pixel_width: 0,
                pixel_height: 0,
            })
            .expect("open pty");
        let (writer_tx, _writer_rx) = std::sync::mpsc::sync_channel::<Vec<u8>>(1);
        let handle = PtyHandle {
            id: 9800,
            writer_tx,
            master: pair.master,
            child: Some(Box::new(RecordingChild {
                polls: 0,
                probes,
                kills,
            })),
            reaped: false,
            _read_thread: thread::spawn(|| {}),
            _write_thread: thread::spawn(|| {}),
        };

        drop(handle);

        assert_eq!(
            killed_on
                .try_recv()
                .expect("Drop must signal the child before returning"),
            caller,
            "the signal must be issued synchronously on the dropping thread"
        );

        let mut probe_threads = Vec::new();
        for _ in 0..2 {
            let (poll, thread) = tokio::time::timeout(Duration::from_secs(5), observed.recv())
                .await
                .expect("the offloaded reap must finish")
                .expect("the probe channel stays open");
            assert_eq!(poll, probe_threads.len() as u32 + 1);
            probe_threads.push(thread);
        }
        for thread in probe_threads {
            assert_ne!(
                thread, caller,
                "the bounded reap must not run on the dropping runtime thread"
            );
        }
    }

    /// A pane that goes away takes its grandchildren with it.
    ///
    /// `PtyHandle::drop` kills only the shell, and the shell's own children do
    /// not always follow it: the kernel's SIGHUP on session-leader exit reaches
    /// the *foreground* group, so a background job under job control (an
    /// interactive pane's normal shape) or a process that ignores SIGHUP is
    /// orphaned and lives until its own writes fail. The child here ignores
    /// SIGHUP, which is the shape that used to survive.
    #[tokio::test]
    #[cfg(unix)]
    async fn dropping_a_pane_kills_its_process_group() {
        let (tx, mut rx) = tokio::sync::mpsc::channel(16);
        let handle = PtyHandle::spawn(
            9400,
            "sh",
            // `trap "" HUP` is inherited by the exec'd `sleep`: even the
            // session leader's exit does not take it down.
            &["-c", "trap \"\" HUP; sleep 300 & echo GRANDCHILD=$!; wait"],
            &[],
            &[],
            24,
            80,
            tx,
        )
        .expect("spawn");

        // The shell prints the background child's pid: that is the process a
        // plain kill of the shell would have left behind.
        let mut seen = String::new();
        let pid = tokio::time::timeout(std::time::Duration::from_secs(10), async {
            while let Some(chunk) = rx.recv().await {
                seen.push_str(&String::from_utf8_lossy(&chunk));
                if let Some(rest) = seen.split("GRANDCHILD=").nth(1)
                    && let Some(digits) = rest.split_whitespace().next()
                    && let Ok(pid) = digits.parse::<i32>()
                {
                    return pid;
                }
            }
            0
        })
        .await
        .expect("the shell must report its child's pid");
        assert!(pid > 0, "no grandchild pid in: {seen}");

        drop(handle);

        // `kill(pid, 0)` is a liveness probe; ESRCH means the process is gone
        // (and reaped — a zombie still answers until its parent collects it).
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        let mut gone = false;
        while std::time::Instant::now() < deadline {
            // SAFETY: signal 0 performs the permission/existence checks only.
            let alive = unsafe { libc::kill(pid, 0) } == 0;
            let err = std::io::Error::last_os_error().raw_os_error();
            if !alive && err == Some(libc::ESRCH) {
                gone = true;
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        if !gone {
            // Leave no stray process behind for the rest of the suite.
            // SAFETY: `kill` is called with a positive pid this test spawned
            // and has been polling; it targets that one process, not a group,
            // and no other thread can have that pid.
            unsafe { libc::kill(pid, libc::SIGKILL) };
        }
        assert!(gone, "closing the pane must kill the shell's children too");
    }

    /// Input to a child that is not reading must not block the caller.
    ///
    /// The kernel's input buffer is ~4 KiB. Writing a paste larger than that
    /// used to block the terminal task inside `write_all`, which stopped it
    /// draining PTY *output* — the pane froze, and aborting the pane could not
    /// land either, because the task was inside a synchronous write. Input now
    /// goes to a writer thread, so the calls return and the child reads it
    /// whenever it gets around to it.
    #[test]
    fn writing_to_a_child_that_does_not_read_does_not_block() {
        #[cfg(windows)]
        let (cmd, args) = ("cmd.exe", vec!["/C", "ping -n 30 127.0.0.1 > NUL"]);
        #[cfg(not(windows))]
        let (cmd, args) = ("sh", vec!["-c", "sleep 30"]);

        let (tx, _rx) = tokio::sync::mpsc::channel(4);
        let mut handle = PtyHandle::spawn(9300, cmd, &args, &[], &[], 24, 80, tx).expect("spawn");

        // 1 MiB, in 64 KiB pieces: far past the input buffer, and far past
        // what a blocking writer would accept before stopping. Written from
        // another thread so a regression is a failed assertion rather than a
        // test that hangs until CI gives up.
        let payload = vec![b'x'; 64 * 1024];
        let (done_tx, done_rx) = std::sync::mpsc::channel::<()>();
        let writer = std::thread::spawn(move || {
            for _ in 0..16 {
                handle.write_bytes(&payload).expect("queued");
            }
            let _ = done_tx.send(());
        });

        assert!(
            done_rx
                .recv_timeout(std::time::Duration::from_secs(5))
                .is_ok(),
            "1 MiB of input to a child that never reads must queue, not block"
        );
        writer.join().ok();
    }

    /// A full output queue must throttle the child, never lose its bytes.
    ///
    /// The queue here holds two chunks while the child writes thousands of
    /// lines, so the reader thread spends the whole run blocked in
    /// `blocking_send`. A drop-on-full shortcut (`try_send` and carry on)
    /// truncates the flood and leaves the grid desynchronised, and a reader
    /// that gave up while the queue was full strands the child in `write`
    /// forever — both show up as a short read here. This is the pane's
    /// memory-safety property: a flooding child (`cat /dev/urandom`) must
    /// wait, and every byte it printed must arrive in order.
    #[tokio::test]
    async fn a_full_output_queue_throttles_the_child_without_losing_bytes() {
        const LINES: usize = 4000;
        // %i (not %%i) is the command-line form of a cmd.exe for-loop.
        #[cfg(windows)]
        let (cmd, args) = (
            "cmd.exe",
            vec!["/C", "for /L %i in (1,1,4000) do @echo line-%i"],
        );
        #[cfg(not(windows))]
        let (cmd, args) = ("sh", vec!["-c", "seq 1 4000"]);

        let (tx, mut rx) = tokio::sync::mpsc::channel(2);
        let handle = PtyHandle::spawn(9100, cmd, &args, &[], &[], 24, 80, tx).expect("spawn");

        let collected = tokio::time::timeout(std::time::Duration::from_secs(60), async {
            let mut collected = Vec::new();
            while let Some(chunk) = rx.recv().await {
                collected.extend_from_slice(&chunk);
            }
            collected
        })
        .await
        .expect("the flood must drain completely, not stall on a full queue");

        let text = String::from_utf8_lossy(&collected);
        assert_eq!(
            text.lines().count(),
            LINES,
            "a full queue must throttle the child, not drop its output"
        );
        #[cfg(windows)]
        let last = "line-4000";
        #[cfg(not(windows))]
        let last = "4000";
        assert_eq!(text.lines().last(), Some(last), "the tail of the flood");

        drop(handle);
    }
}
