//! Shared local-file containment and single-file replacement primitives.
//!
//! Vault notes and Kanban boards use these helpers so their path security,
//! exclusive creation, mode preservation, and conflict checks cannot drift.

use std::ffi::OsString;
use std::fs::{Metadata, OpenOptions};
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::time::UNIX_EPOCH;

pub(crate) const MAX_REL_PATH_BYTES: usize = 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum FsError {
    BadRoot(String),
    BadPath(String),
    NotFound,
    Exists,
    Conflict,
    Outside,
    NotRegular,
    TooLarge(usize),
    InvalidUtf8,
    Io(String),
}

pub(crate) fn root_path(root: &str) -> Result<PathBuf, FsError> {
    let path = Path::new(root);
    if !path.is_absolute() || !path.is_dir() {
        return Err(FsError::BadRoot(root.to_string()));
    }
    Ok(path.to_path_buf())
}

/// Validate the shared root-relative vocabulary and split the accepted path
/// into its original form, its parent directory (empty for a top-level entry),
/// and its final ordinary file name. Extensions are ASCII case-insensitive,
/// matching the vault walk. Hidden and non-normal components are rejected
/// before any filesystem lookup; requiring at least one normal component means
/// the parent and name always exist without an unreachable absent-part branch.
fn validate_relative(
    rel_path: &str,
    extensions: &[&str],
) -> Result<(PathBuf, PathBuf, OsString), FsError> {
    if rel_path.is_empty() || rel_path.len() > MAX_REL_PATH_BYTES || rel_path.contains(['\\', ':'])
    {
        return Err(FsError::BadPath(rel_path.to_string()));
    }
    let rel = Path::new(rel_path);
    let mut parent = PathBuf::new();
    let mut last: Option<String> = None;
    for component in rel.components() {
        let Component::Normal(name) = component else {
            return Err(FsError::BadPath(rel_path.to_string()));
        };
        let name = name.to_string_lossy();
        if name.starts_with('.') {
            return Err(FsError::BadPath(rel_path.to_string()));
        }
        if let Some(previous) = last.replace(name.into_owned()) {
            parent.push(previous);
        }
    }
    let Some(last) = last else {
        return Err(FsError::BadPath(rel_path.to_string()));
    };
    let allowed = Path::new(&last).extension().is_some_and(|extension| {
        extensions
            .iter()
            .any(|allowed| extension.eq_ignore_ascii_case(allowed))
    });
    if !allowed {
        return Err(FsError::BadPath(rel_path.to_string()));
    }
    Ok((rel.to_path_buf(), parent, last.into()))
}

/// Validate the shared root-relative vocabulary. Extensions are ASCII
/// case-insensitive, matching the vault walk. Hidden and non-normal components
/// are rejected before any filesystem lookup.
pub(crate) fn relative_path(rel_path: &str, extensions: &[&str]) -> Result<PathBuf, FsError> {
    Ok(validate_relative(rel_path, extensions)?.0)
}

/// Validate one root-relative path and return its parent directory (empty for
/// a top-level entry) and final ordinary file name. Both are derived while
/// validating, so callers never probe a validated path for optional parts.
pub(crate) fn relative_parts(
    rel_path: &str,
    extensions: &[&str],
) -> Result<(PathBuf, OsString), FsError> {
    let (_, parent, name) = validate_relative(rel_path, extensions)?;
    Ok((parent, name))
}

/// Resolve one existing path, following symlinks, and require canonical
/// containment beneath the canonical root.
pub(crate) fn resolve_inside(root: &str, path: &Path) -> Result<PathBuf, FsError> {
    let root_real = std::fs::canonicalize(root).map_err(|_| FsError::BadRoot(root.to_string()))?;
    if !root_real.is_dir() {
        return Err(FsError::BadRoot(root.to_string()));
    }
    let real = std::fs::canonicalize(path).map_err(|_| FsError::NotFound)?;
    if !real.starts_with(&root_real) {
        return Err(FsError::Outside);
    }
    Ok(real)
}

/// Require an already-existing creation/rename/delete parent to canonicalize
/// inside the root, and return that canonical directory. Callers act on the
/// returned path joined with the validated file name rather than on the
/// lexical path, so a parent that is already a symlink out of the root at
/// check time is refused. `std::fs::canonicalize` returns an absolute path
/// that later operations re-walk from `/`, so a parent or ancestor swapped
/// for an outside symlink after the check can still redirect them; closing
/// that race needs directory-fd-relative `openat`/`unlinkat` with
/// `O_NOFOLLOW`. This never creates a directory.
pub(crate) fn ensure_directory_inside(
    root: &str,
    directory: &Path,
    rel_path: &str,
) -> Result<PathBuf, FsError> {
    let root_real = std::fs::canonicalize(root).map_err(|_| FsError::BadRoot(root.to_string()))?;
    let directory_real = std::fs::canonicalize(directory)
        .map_err(|_| FsError::BadPath(format!("{rel_path}: its directory does not exist")))?;
    if !directory_real.is_dir() {
        return Err(FsError::BadPath(format!(
            "{rel_path}: its directory is not a directory"
        )));
    }
    if !directory_real.starts_with(&root_real) {
        return Err(FsError::Outside);
    }
    Ok(directory_real)
}

pub(crate) fn regular_metadata(path: &Path) -> Result<Metadata, FsError> {
    let metadata = std::fs::metadata(path).map_err(|error| {
        if error.kind() == std::io::ErrorKind::NotFound {
            FsError::NotFound
        } else {
            FsError::Io(format!("inspecting {}: {error}", path.display()))
        }
    })?;
    if !metadata.is_file() {
        return Err(FsError::NotRegular);
    }
    Ok(metadata)
}

pub(crate) fn mtime_nanos(metadata: &Metadata) -> i64 {
    metadata
        .modified()
        .ok()
        .and_then(|time| time.duration_since(UNIX_EPOCH).ok())
        .map(|duration| duration.as_nanos().min(i64::MAX as u128) as i64)
        .unwrap_or(0)
}

/// Read one already-resolved regular file with a hard byte cap and strict UTF-8.
pub(crate) fn read_regular_utf8(path: &Path, cap: usize) -> Result<String, FsError> {
    let metadata = regular_metadata(path)?;
    if metadata.len() > cap as u64 {
        return Err(FsError::TooLarge(
            metadata.len().min(usize::MAX as u64) as usize
        ));
    }
    let file = std::fs::File::open(path).map_err(|error| {
        if error.kind() == std::io::ErrorKind::NotFound {
            FsError::NotFound
        } else {
            FsError::Io(format!("opening {}: {error}", path.display()))
        }
    })?;
    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    file.take(cap as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|error| FsError::Io(format!("reading {}: {error}", path.display())))?;
    if bytes.len() > cap {
        return Err(FsError::TooLarge(bytes.len()));
    }
    String::from_utf8(bytes).map_err(|_| FsError::InvalidUtf8)
}

/// Claim a new path with `create_new`; an existing file, symlink, or directory
/// is never replaced. A failed first write removes only the newly claimed entry.
pub(crate) fn create_new(path: &Path, content: &[u8]) -> Result<(), FsError> {
    let mut file = match OpenOptions::new().write(true).create_new(true).open(path) {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {
            return Err(FsError::Exists);
        }
        Err(error) => return Err(FsError::Io(format!("creating {}: {error}", path.display()))),
    };
    if let Err(error) = file.write_all(content) {
        drop(file);
        let _ = std::fs::remove_file(path);
        return Err(FsError::Io(format!("writing {}: {error}", path.display())));
    }
    Ok(())
}

/// Replace one existing regular file through a hidden sibling temporary and a
/// single rename. `stamp_matches` runs before staging and again immediately
/// before rename; the original mode is copied without imposing owner-only store
/// permissions.
///
/// The checks are not a CAS: an external writer that lands between the final
/// recheck and `rename` is still replaced. Closing that window needs an
/// OS-level compare-and-swap or an advisory lock shared with every writer.
pub(crate) fn atomic_replace<F>(
    real: &Path,
    content: &[u8],
    stamp_matches: F,
) -> Result<(), FsError>
where
    F: Fn(&Metadata) -> bool + Copy,
{
    atomic_replace_with(real, stamp_matches, |temporary, output| {
        output
            .write_all(content)
            .map_err(|error| FsError::Io(format!("writing {}: {error}", temporary.display())))
    })
}

/// Streaming form of [`atomic_replace`]. The callback writes the complete
/// temporary output; all containment, stamp, mode, cleanup, and rename steps
/// remain owned by this one helper.
pub(crate) fn atomic_replace_with<F, W>(
    real: &Path,
    stamp_matches: F,
    write: W,
) -> Result<(), FsError>
where
    F: Fn(&Metadata) -> bool + Copy,
    W: FnOnce(&Path, &mut dyn Write) -> Result<(), FsError>,
{
    let metadata = regular_metadata(real)?;
    if !stamp_matches(&metadata) {
        return Err(FsError::Conflict);
    }
    let Some(directory) = real.parent() else {
        return Err(FsError::Io(
            "the target has no parent directory".to_string(),
        ));
    };
    let (temporary, mut file) = create_temporary(directory)?;
    let mut guard = TemporaryGuard {
        path: temporary.clone(),
        armed: true,
    };
    if let Err(error) = check_fault(WriteFault::TempWrite) {
        drop(file);
        return Err(error);
    }
    if let Err(error) = write(&temporary, &mut file) {
        drop(file);
        return Err(error);
    }
    drop(file);
    check_fault(WriteFault::PermissionCopy)?;
    std::fs::set_permissions(&temporary, metadata.permissions()).map_err(|error| {
        FsError::Io(format!(
            "copying the target mode to {}: {error}",
            temporary.display()
        ))
    })?;
    #[cfg(test)]
    run_before_restat();
    let current = regular_metadata(real)?;
    if !stamp_matches(&current) {
        return Err(FsError::Conflict);
    }
    check_fault(WriteFault::Rename)?;
    // std::fs::rename replaces an existing file on Unix and uses the Windows
    // replacement semantics; the same golden test runs on both platforms.
    std::fs::rename(&temporary, real)
        .map_err(|error| FsError::Io(format!("replacing {}: {error}", real.display())))?;
    guard.armed = false;
    Ok(())
}

fn create_temporary(directory: &Path) -> Result<(PathBuf, std::fs::File), FsError> {
    for _ in 0..16 {
        let path = directory.join(format!(".gpty-write-{:016x}.tmp", temp_suffix()));
        match OpenOptions::new().write(true).create_new(true).open(&path) {
            Ok(file) => return Ok((path, file)),
            Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(error) => {
                return Err(FsError::Io(format!(
                    "staging beside {}: {error}",
                    directory.display()
                )));
            }
        }
    }
    Err(FsError::Io(format!(
        "staging beside {}: temporary names exhausted",
        directory.display()
    )))
}

struct TemporaryGuard {
    path: PathBuf,
    armed: bool,
}

impl Drop for TemporaryGuard {
    fn drop(&mut self) {
        if self.armed {
            let _ = std::fs::remove_file(&self.path);
        }
    }
}

/// Process-local randomness for hidden sibling names. The name is not a
/// secret; it only has to be unpredictable to another local writer.
pub(crate) fn temp_suffix() -> u64 {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let nanos = std::time::SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |duration| {
            duration.subsec_nanos() as u64 | duration.as_secs() << 32
        });
    nanos ^ (std::process::id() as u64) << 16 ^ COUNTER.fetch_add(1, Ordering::Relaxed)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum WriteFault {
    TempWrite,
    PermissionCopy,
    Rename,
}

#[cfg(test)]
thread_local! {
    static NEXT_WRITE_FAULT: std::cell::Cell<Option<WriteFault>> = const { std::cell::Cell::new(None) };
}

#[cfg(test)]
pub(crate) fn fail_next_write(fault: WriteFault) {
    NEXT_WRITE_FAULT.with(|next| next.set(Some(fault)));
}

#[cfg(test)]
thread_local! {
    static BEFORE_RESTAT: std::cell::RefCell<Option<Box<dyn FnOnce()>>> =
        const { std::cell::RefCell::new(None) };
}

/// Run `hook` once at the next [`atomic_replace_with`]'s final stamp recheck.
/// Test-only seam so a race test can land an external write deterministically
/// after staging and before the recheck.
#[cfg(test)]
pub(crate) fn before_restat_once(hook: impl FnOnce() + 'static) {
    BEFORE_RESTAT.with(|slot| *slot.borrow_mut() = Some(Box::new(hook)));
}

#[cfg(test)]
fn run_before_restat() {
    let hook = BEFORE_RESTAT.with(|slot| slot.borrow_mut().take());
    if let Some(hook) = hook {
        hook();
    }
}

#[cfg(test)]
fn check_fault(stage: WriteFault) -> Result<(), FsError> {
    let injected = NEXT_WRITE_FAULT.with(|next| {
        if next.get() == Some(stage) {
            next.set(None);
            true
        } else {
            false
        }
    });
    if injected {
        return Err(FsError::Io(format!("injected {stage:?} failure")));
    }
    Ok(())
}

#[cfg(not(test))]
fn check_fault(_stage: WriteFault) -> Result<(), FsError> {
    Ok(())
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    #[cfg(unix)]
    #[test]
    fn ensure_directory_inside_returns_the_canonical_directory() {
        let root = tempfile::tempdir().unwrap();
        let real = root.path().join("real");
        std::fs::create_dir(&real).unwrap();
        std::os::unix::fs::symlink(&real, root.path().join("link")).unwrap();
        let root_str = root.path().to_str().unwrap();
        let resolved =
            ensure_directory_inside(root_str, &root.path().join("link"), "link/a.md").unwrap();
        assert_eq!(resolved, real.canonicalize().unwrap());
    }
}
