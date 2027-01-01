//! Vault index: a SQLite + FTS5 store over a directory of Markdown notes.
//!
//! The wiki pane browses *and edits* a vault — a plain directory of `.md`
//! files — and this module is the one definition of what a note is (the
//! walk's hidden, extension, depth, containment and count rules), of what
//! searching one costs (the `notes_fts` index), and of what writing one is
//! allowed to touch ([`write_vault_note`]: the same path vocabulary,
//! containment through symlinks, a stamp that refuses to overwrite an outside
//! edit, and an atomic replacement that keeps the note's own mode). It reuses
//! the scrollback store's skeleton deliberately ([`crate::store`]):
//! external-content FTS5 with the three triggers, the same pragmas, the same
//! owner-only mode, the same process-wide write lock, and the same recovery
//! when SQLite cannot read the file — so the v0.5.1 engine's operational
//! lessons carry over instead of being re-learned.
//!
//! The store file lives in the app's state directory (`state_dir()/vaults.db`),
//! never inside a vault: a vault is the user's own data, and the roadmap's
//! agent-access item needs the index reachable from the CLI too, which cannot
//! resolve Godot's `user://`.

use std::collections::HashSet;
use std::path::{Path, PathBuf};

use rusqlite::{Connection, OptionalExtension, params};

use crate::file;
use crate::history::sanitize_fts_query;
use crate::links;
use crate::store::{open_with_recovery, restrict_to_owner, write_guard};

/// Notes one walk keeps, and how deep it descends. Moved here from the wiki
/// pane's GDScript scan so the pane's list and the search index cannot
/// disagree about which files are notes.
pub const MAX_NOTES: usize = 2000;
pub const MAX_DEPTH: usize = 16;

/// Rows one graph query keeps per edge class, and ghost nodes it keeps.
///
/// The graph is drawn, not read: past this many edges a canvas is a hairball,
/// and the caps bound both the query's memory and the JSON crossing to the
/// pane. Ghosts are capped separately because unresolved targets are user
/// typos, which outnumber real notes by design.
pub const MAX_GRAPH_EDGES: usize = 10_000;
pub const MAX_GRAPH_GHOSTS: usize = 2_000;

/// Longest note body stored or read, in bytes. Mirrors the display path's
/// `TextRead.DEFAULT_MAX_BYTES` (godot/scenes/panes/text_read.gd): the index
/// and the note view must cut at the same place, or a search hit can match
/// text the view never shows.
pub const MAX_NOTE_BYTES: u64 = 1 << 20;

/// Longest title kept (the first heading past any frontmatter block, or the
/// file stem).
const MAX_TITLE_CHARS: usize = 200;

/// Most hits one search returns.
pub const SEARCH_LIMIT_MAX: usize = 500;

/// One note the walk found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScannedNote {
    /// `/`-joined path relative to the vault root (portable across platforms;
    /// the index key and the path a caller shows).
    pub rel_path: String,
    /// The absolute path to read.
    pub abs_path: String,
    /// Modification time in nanoseconds since the epoch — seconds would miss a
    /// same-second edit whose size did not change.
    pub mtime: i64,
    pub size: i64,
}

/// A walk's result.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScanResult {
    /// Sorted by `rel_path`.
    pub notes: Vec<ScannedNote>,
    /// The count cap cut the walk short with a note still to list.
    pub truncated: bool,
    /// Entries skipped because they resolve outside the vault — a symlinked
    /// note or directory. Counted rather than silent: the pane says so, and
    /// the number is how a user learns a link they made is not being read
    /// (the walk, the reader and a save refuse the same files).
    pub outside: usize,
}

/// One row to write into the index.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NoteRow {
    pub vault_id: String,
    pub rel_path: String,
    pub mtime: i64,
    pub size: i64,
    pub title: String,
    pub body: String,
}

/// One search hit.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchHit {
    pub rel_path: String,
    pub title: String,
    pub snippet: String,
}

/// What one index pass changed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IndexOutcome {
    /// Every note the walk found (the pane's list), sorted.
    pub notes: Vec<ScannedNote>,
    pub truncated: bool,
    pub added: usize,
    pub updated: usize,
    pub removed: usize,
    /// Notes the walk saw but could not read (permissions, a race).
    pub unreadable: usize,
    /// Entries the walk skipped because they resolve outside the vault (see
    /// [`ScanResult::outside`]).
    pub outside: usize,
}

/// One stored `[[…]]` occurrence of one note.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LinkRow {
    /// 0-based occurrence index within the note — the stored identity,
    /// `(vault, src, seq)`.
    pub seq: i64,
    /// 1-based line the mention is on.
    pub line: i64,
    /// What the edge points at (alias and fragment stripped).
    pub target: String,
    /// The heading fragment as written (`[[target#heading]]`), if any.
    ///
    /// Presentation, and derived rather than stored: the `links` table keeps
    /// the edge only, so `links_for` re-parses the note body it already holds
    /// and attaches the occurrence's fragment by `seq`. Never a navigation
    /// decision on its own — a fragment says where in the resolved note to
    /// scroll, never *which* note.
    pub fragment: Option<String>,
    /// The note it resolved to, or `None` while it does not resolve.
    pub resolved: Option<String>,
}

/// One note's mention of another — the same edge as [`LinkRow`] read in
/// reverse (`WHERE resolved = …`), which is why a backlink is never authored
/// twice.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Backlink {
    /// The note that wrote the mention.
    pub src: String,
    pub line: i64,
    /// The target as that note wrote it.
    pub target: String,
}

/// One outgoing link that does not resolve.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BrokenLink {
    pub target: String,
    pub line: i64,
    /// The notes the target matched when several did; empty when nothing
    /// matched at all. Derived at query time from the same rules the index
    /// used, so it can never disagree with `resolved`.
    pub candidates: Vec<String>,
}

/// Everything one note's links answer: out, back, and unresolved.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LinksForNote {
    pub outgoing: Vec<LinkRow>,
    pub backlinks: Vec<Backlink>,
    pub unresolved: Vec<BrokenLink>,
}

/// One node of the link graph: an indexed note, or a target nothing resolved
/// to (a ghost).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GraphNode {
    /// The note's vault-relative path — or, for a ghost, `ghost:<target>`.
    pub id: String,
    /// The note's indexed title; a ghost's label is the target as written.
    pub label: String,
    pub ghost: bool,
}

/// One aggregated edge: the mentions of `dst` written by `src`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GraphEdge {
    pub src: String,
    /// The resolved note's path, or the ghost node's id.
    pub dst: String,
    /// How many `[[…]]` occurrences this pair accounts for.
    pub count: i64,
    /// `dst` is a ghost id rather than an indexed note path.
    pub ghost: bool,
}

/// A vault's link graph: the notes, the ghosts they point at, and the
/// aggregated mentions between them.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct VaultGraph {
    /// Notes by path, then ghosts by target.
    pub nodes: Vec<GraphNode>,
    /// Resolved edges, then unresolved ones.
    pub edges: Vec<GraphEdge>,
    /// A cap cut an edge class or the ghost set short.
    pub truncated: bool,
}

/// Walk `root` for Markdown notes under the production caps.
pub fn scan_vault(root: &str) -> ScanResult {
    scan_vault_limited(root, MAX_NOTES, MAX_DEPTH)
}

/// Walk `root` with explicit caps (tests exercise the limits without
/// building 2000 files, the same seam the pane's old `_scan_vault(limit)` had).
///
/// Best-effort by design: an unreadable entry is skipped, not an error — a
/// vault is user data and one bad subdirectory should not hide the rest.
pub fn scan_vault_limited(root: &str, max_notes: usize, max_depth: usize) -> ScanResult {
    // A vault reached through a symlinked spelling of its own path (`/tmp` is
    // `/private/tmp` on macOS) resolves once, and every entry is judged
    // against that: the rule is about where a file really is, not how the
    // root happened to be spelled. A root that does not resolve has no
    // entries, which is the answer `read_dir` used to give.
    let Ok(root_real) = std::fs::canonicalize(root) else {
        return ScanResult {
            notes: Vec::new(),
            truncated: false,
            outside: 0,
        };
    };
    let mut ctx = WalkCtx {
        // Seeded with the root so a link pointing back at it is dropped by
        // the visited check rather than walked a second time.
        visited: HashSet::from([root_real.clone()]),
        root_real: root_real.clone(),
        max_notes,
        max_depth,
        notes: Vec::new(),
        truncated: false,
        outside: 0,
    };
    walk(Path::new(root), &root_real, Path::new(""), 0, &mut ctx);
    let mut notes = ctx.notes;
    notes.sort_by(|a, b| a.rel_path.cmp(&b.rel_path));
    ScanResult {
        notes,
        truncated: ctx.truncated,
        outside: ctx.outside,
    }
}

/// One walk's state, bundled so the recursion stays a plain function and the
/// rules live in one place rather than as seven parameters.
struct WalkCtx {
    /// Canonical root: the containment every entry is judged against.
    root_real: PathBuf,
    /// Canonical directories already entered. A symlink cannot walk one twice
    /// or loop forever; the depth cap stays only as a second bound.
    visited: HashSet<PathBuf>,
    max_notes: usize,
    max_depth: usize,
    notes: Vec<ScannedNote>,
    truncated: bool,
    outside: usize,
}

fn walk(dir: &Path, dir_real: &Path, rel: &Path, depth: usize, ctx: &mut WalkCtx) {
    if ctx.truncated || depth > ctx.max_depth {
        return;
    }
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    // Sorted per directory so the walk is deterministic whatever order the
    // filesystem hands entries back in — and plain entries before symlinks,
    // so a directory a name already reaches keeps that name: an alias
    // (`archive` -> `./old`) must not capture the notes `old/` lists, and the
    // visited set then drops the alias.
    let mut entries: Vec<(String, Option<std::fs::Metadata>)> = entries
        .filter_map(|entry| entry.ok())
        .map(|entry| {
            (
                entry.file_name().to_string_lossy().into_owned(),
                std::fs::symlink_metadata(entry.path()).ok(),
            )
        })
        .collect();
    entries.sort_by(|a, b| {
        let a_link = a.1.as_ref().is_some_and(|m| m.file_type().is_symlink());
        let b_link = b.1.as_ref().is_some_and(|m| m.file_type().is_symlink());
        (a_link, &a.0).cmp(&(b_link, &b.0))
    });

    for (name, entry_meta) in entries {
        // Hidden entries are skipped at every level (`.obsidian`, `.git`,
        // `.trash`) — the same rule the pane applied before the index existed.
        if name.starts_with('.') {
            continue;
        }
        let Some(entry_meta) = entry_meta else {
            continue;
        };
        let child = dir.join(&name);
        let child_rel = rel.join(&name);
        // A link is followed only when it resolves inside the vault — the
        // rule a read and a save already enforce — because the index feeds
        // the list, search and the link graph, and none of them may show text
        // from a file the vault does not contain. Directories are resolved
        // rather than trusted by their entry type: that is the path the
        // visited check below compares, and it is also what stops a directory
        // reparse point (a Windows junction, which need not be reported as a
        // symlink) from smuggling an outside tree into the index.
        let (real, meta) = if entry_meta.is_dir() || entry_meta.file_type().is_symlink() {
            let Ok(real) = std::fs::canonicalize(&child) else {
                continue; // dangling: nothing to index, nothing to report
            };
            match std::fs::metadata(&real) {
                Ok(meta) => (real, meta),
                Err(_) => continue,
            }
        } else {
            (dir_real.join(&name), entry_meta)
        };
        if !real.starts_with(&ctx.root_real) {
            ctx.outside += 1;
            continue;
        }
        if meta.is_dir() {
            // The canonical path, not the depth cap, is what stops a loop and
            // a directory reached twice.
            if !ctx.visited.insert(real.clone()) {
                continue;
            }
            walk(&child, &real, &child_rel, depth + 1, ctx);
        } else if meta.is_file() && has_md_extension(&name) {
            if ctx.notes.len() >= ctx.max_notes {
                ctx.truncated = true;
                return;
            }
            ctx.notes.push(ScannedNote {
                rel_path: slash_join(&child_rel),
                abs_path: child.to_string_lossy().into_owned(),
                mtime: file::mtime_nanos(&meta),
                size: meta.len() as i64,
            });
        }
    }
}

fn has_md_extension(name: &str) -> bool {
    Path::new(name)
        .extension()
        .is_some_and(|ext| ext.eq_ignore_ascii_case("md"))
}

fn slash_join(path: &Path) -> String {
    path.components()
        .map(|c| c.as_os_str().to_string_lossy().into_owned())
        .collect::<Vec<_>>()
        .join("/")
}

/// Read a note the way the display path does: at most [`MAX_NOTE_BYTES`], with
/// a UTF-8 sequence the cap landed inside dropped rather than replaced.
///
/// `None` for anything unreadable. Returns `(text, truncated)`.
pub fn read_note(abs_path: &str) -> Option<(String, bool)> {
    read_file_capped(Path::new(abs_path))
}

/// [`read_note`]'s shared body, so the index and the editor load the same cut.
fn read_file_capped(path: &Path) -> Option<(String, bool)> {
    use std::io::Read;
    let mut file = std::fs::File::open(path).ok()?;
    let size = file.metadata().ok()?.len();
    let mut bytes = Vec::new();
    file.by_ref()
        .take(MAX_NOTE_BYTES)
        .read_to_end(&mut bytes)
        .ok()?;
    Some((trim_torn_tail(bytes), size > MAX_NOTE_BYTES))
}

/// A note's on-disk identity: the (mtime, size) pair the index uses to decide
/// whether a note changed, and the pair a save checks before overwriting.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NoteStamp {
    /// Modification time in microseconds since the epoch. Microseconds, not
    /// the index's nanoseconds: the stamp travels to the pane through JSON,
    /// whose numbers are IEEE-754 doubles — 1.7e18 ns loses its low bits in
    /// that round trip, while 1.8e15 µs is exact.
    pub mtime: i64,
    pub size: i64,
}

impl NoteStamp {
    fn of(meta: &std::fs::Metadata) -> Self {
        NoteStamp {
            mtime: file::mtime_nanos(meta) / 1000,
            size: meta.len() as i64,
        }
    }
}

/// A note as the editor loads it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NoteContent {
    /// The text, at most [`MAX_NOTE_BYTES`], torn UTF-8 tail dropped.
    pub text: String,
    /// The text is a prefix of a larger file. The editor must not offer
    /// editing: saving a truncated read would drop everything past the cut.
    pub truncated: bool,
    /// The file uses CRLF line endings. The editor works in LF and the save
    /// puts the CRLFs back, or editing one word rewrites every line.
    pub crlf: bool,
    pub stamp: NoteStamp,
}

/// Why a note could not be read or written. [`NoteError::code`] is the stable
/// spelling the FFI answers, and the pane switches on it — `changed_on_disk`
/// is what offers an explicit overwrite, so the codes are a contract.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum NoteError {
    /// The vault root is not an absolute directory.
    BadVault(String),
    /// The vault-relative path is not a note path: empty, absolute, escaping
    /// the vault, hidden at any level, or not `.md`.
    BadPath(String),
    /// No regular file at the resolved path.
    NotFound,
    /// A note, symlink or directory already occupies the destination path.
    Exists,
    /// The file changed on disk since the caller loaded it.
    ChangedOnDisk,
    /// The content exceeds [`MAX_NOTE_BYTES`].
    TooLarge(usize),
    /// The path resolves — through a symlink — outside the vault.
    Outside,
    Io(String),
}

impl From<file::FsError> for NoteError {
    fn from(error: file::FsError) -> Self {
        match error {
            file::FsError::BadRoot(root) => NoteError::BadVault(root),
            file::FsError::BadPath(path) => NoteError::BadPath(path),
            file::FsError::NotFound | file::FsError::NotRegular => NoteError::NotFound,
            file::FsError::Exists => NoteError::Exists,
            file::FsError::Conflict => NoteError::ChangedOnDisk,
            file::FsError::Outside => NoteError::Outside,
            file::FsError::TooLarge(size) => NoteError::TooLarge(size),
            file::FsError::InvalidUtf8 => NoteError::Io("note is not UTF-8".to_string()),
            file::FsError::Io(message) => NoteError::Io(message),
        }
    }
}

impl NoteError {
    /// The stable code the FFI answers for this error.
    pub fn code(&self) -> &'static str {
        match self {
            NoteError::BadVault(_) => "bad_vault",
            NoteError::BadPath(_) => "bad_path",
            NoteError::NotFound => "not_found",
            NoteError::Exists => "exists",
            NoteError::ChangedOnDisk => "changed_on_disk",
            NoteError::TooLarge(_) => "too_large",
            NoteError::Outside => "outside_vault",
            NoteError::Io(_) => "io",
        }
    }
}

impl std::fmt::Display for NoteError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            NoteError::BadVault(m) => write!(f, "not a vault directory: {m}"),
            NoteError::BadPath(m) => write!(f, "not a note path: {m}"),
            NoteError::NotFound => write!(f, "no such note"),
            NoteError::Exists => write!(f, "a note already exists at that path"),
            NoteError::ChangedOnDisk => {
                write!(f, "the note changed on disk since it was opened")
            }
            NoteError::TooLarge(size) => {
                write!(f, "note is {size} bytes; the limit is {MAX_NOTE_BYTES}")
            }
            NoteError::Outside => write!(f, "the note resolves outside the vault"),
            NoteError::Io(m) => write!(f, "{m}"),
        }
    }
}

/// Resolve the parent directory and file name of `rel_path` under `root`,
/// enforcing the walk's own vocabulary: a relative path of ordinary
/// components, none of them hidden, whose last one is `.md`. The shared helper
/// makes `..` unrepresentable and derives the parent and name while
/// validating, so neither part is an optional lookup.
fn note_parent_and_name(
    root: &str,
    rel_path: &str,
) -> Result<(std::path::PathBuf, std::ffi::OsString), NoteError> {
    let root = file::root_path(root)?;
    let (dir, name) = file::relative_parts(rel_path, &["md"])?;
    Ok((root.join(dir), name))
}

/// Load one note of a vault for the editor: the text at the display path's
/// cap, the CRLF flag, and the stamp a later save checks.
///
/// The resolved path (symlinks followed) must stay inside the vault — the same
/// rule a save enforces and the walk lists by — so a note symlinked out of the
/// vault answers [`NoteError::Outside`] instead of another file's text, while
/// one symlinked to a sibling note is read through. The target must be a
/// regular file, though — a FIFO planted in a vault must not reach
/// `File::open`, which would block the GUI thread the FFI runs on.
pub fn read_vault_note(root: &str, rel_path: &str) -> Result<NoteContent, NoteError> {
    let (dir, name) = note_parent_and_name(root, rel_path)?;
    let path = dir.join(name);
    let real = file::resolve_inside(root, &path)?;
    let meta = std::fs::metadata(&real).map_err(|_| NoteError::NotFound)?;
    if !meta.is_file() {
        return Err(NoteError::NotFound);
    }
    let (text, truncated) = read_file_capped(&real).ok_or(NoteError::NotFound)?;
    Ok(NoteContent {
        crlf: text.contains("\r\n"),
        text,
        truncated,
        stamp: NoteStamp::of(&meta),
    })
}

/// Replace one note's content, atomically.
///
/// The write is contained: the vault-relative path must satisfy the walk's
/// vocabulary, the resolved path (symlinks followed) must stay inside the
/// vault — a note symlinked to a file outside it is refused, one symlinked to
/// a sibling note is written through — and the target must be an existing
/// regular file, because this edits notes and never creates one.
///
/// `expected` is the stamp the caller loaded: a note whose (mtime, size)
/// differs is refused with [`NoteError::ChangedOnDisk`] rather than
/// overwritten, and `None` skips the check (a forced save).
///
/// The replacement is a hidden sibling temp file — random name, so a
/// concurrent walk never lists it — renamed over the target, which keeps the
/// note's own mode and cannot truncate a file it fails to rewrite. The stamp
/// is checked before staging and again immediately before the rename (through
/// [`file::atomic_replace`]), so an external edit landing while the temporary
/// is written is refused; the final recheck and the rename are not a CAS, so
/// an edit landing between them is still replaced (closing that needs an
/// OS-level compare-and-swap or an advisory lock shared with every writer).
pub fn write_vault_note(
    root: &str,
    rel_path: &str,
    content: &str,
    expected: Option<NoteStamp>,
) -> Result<NoteStamp, NoteError> {
    if content.len() as u64 > MAX_NOTE_BYTES {
        return Err(NoteError::TooLarge(content.len()));
    }
    let (dir, name) = note_parent_and_name(root, rel_path)?;
    let path = dir.join(name);
    let real = file::resolve_inside(root, &path)?;
    let meta = std::fs::metadata(&real).map_err(|_| NoteError::NotFound)?;
    if !meta.is_file() {
        return Err(NoteError::NotFound);
    }
    if let Some(expected) = expected
        && NoteStamp::of(&meta) != expected
    {
        return Err(NoteError::ChangedOnDisk);
    }
    file::atomic_replace(&real, content.as_bytes(), move |current| {
        expected.is_none_or(|expected| NoteStamp::of(current) == expected)
    })?;
    let meta =
        std::fs::metadata(&real).map_err(|e| NoteError::Io(format!("stamping the note: {e}")))?;
    Ok(NoteStamp::of(&meta))
}

/// Create one note with `content`, refusing to replace anything.
///
/// The vault-relative path obeys the walk's vocabulary, and its directory
/// must already exist **inside** the vault — creating through a directory
/// already symlinked out of the vault would write outside it, so that is
/// refused rather than followed (a parent swapped after the check is not
/// closed by the absolute-path operation). The file is claimed with
/// `create_new`, so an existing note, symlink or directory at the path is
/// [`NoteError::Exists`] and no race can turn a create into an overwrite.
pub fn create_vault_note(
    root: &str,
    rel_path: &str,
    content: &str,
) -> Result<NoteStamp, NoteError> {
    if content.len() as u64 > MAX_NOTE_BYTES {
        return Err(NoteError::TooLarge(content.len()));
    }
    let (dir, name) = note_parent_and_name(root, rel_path)?;
    let dir = file::ensure_directory_inside(root, &dir, rel_path)?;
    let path = dir.join(name);
    file::create_new(&path, content.as_bytes())?;
    let meta =
        std::fs::metadata(&path).map_err(|e| NoteError::Io(format!("stamping the note: {e}")))?;
    Ok(NoteStamp::of(&meta))
}

/// Delete one note entry from the vault.
///
/// The path obeys the walk's vocabulary, and the operation acts on the
/// **entry**, never through it: a symlinked note is unlinked and its target
/// stays where it is, because deleting must not reach a file the vault does
/// not contain. The parent directory must resolve inside the vault (same rule
/// as a create or rename destination), so a directory already symlinked out
/// of the vault is refused rather than followed; a parent swapped after the
/// check is not closed by the absolute-path operation. The entry must be a
/// note (a symlink is followed only to tell one from a directory or device).
pub fn delete_vault_note(root: &str, rel_path: &str) -> Result<(), NoteError> {
    let (dir, name) = note_parent_and_name(root, rel_path)?;
    // A valid note path whose parent is missing (or not a directory) names an
    // entry that is already absent: unlike create/rename, delete reports
    // NotFound rather than BadPath.
    let dir = file::ensure_directory_inside(root, &dir, rel_path).map_err(|error| match error {
        file::FsError::BadPath(_) => NoteError::NotFound,
        error => error.into(),
    })?;
    let path = dir.join(name);
    let meta = std::fs::metadata(&path).map_err(|_| NoteError::NotFound)?;
    if !meta.is_file() {
        return Err(NoteError::NotFound);
    }
    std::fs::remove_file(&path).map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            NoteError::NotFound
        } else {
            NoteError::Io(format!("deleting {}: {e}", path.display()))
        }
    })
}

/// Rename one note within the vault, refusing to replace anything.
///
/// Both paths obey the walk's vocabulary, and the source and destination
/// directories must resolve inside the vault (same rule as a create or
/// delete), so a directory already symlinked out of the vault can neither
/// move an outside note in nor claim a destination outside (a parent swapped
/// after the check is not closed by the absolute-path operation). The source
/// **entry** moves — a symlinked note moves as a link, its target untouched —
/// and the destination is claimed with `create_new` before the rename, so an
/// existing note is [`NoteError::Exists`], never overwritten; the claim is
/// the only file a failed rename can leave behind, and it is removed then.
pub fn rename_vault_note(root: &str, rel_path: &str, new_rel_path: &str) -> Result<(), NoteError> {
    let (src_dir, src_name) = note_parent_and_name(root, rel_path)?;
    // A source whose parent is missing or not a directory names an entry that
    // is not there: keep the NotFound the metadata check used to report.
    let src_dir =
        file::ensure_directory_inside(root, &src_dir, rel_path).map_err(|error| match error {
            file::FsError::BadPath(_) => NoteError::NotFound,
            error => error.into(),
        })?;
    let path = src_dir.join(src_name);
    let meta = std::fs::metadata(&path).map_err(|_| NoteError::NotFound)?;
    if !meta.is_file() {
        return Err(NoteError::NotFound);
    }
    let (dir, name) = note_parent_and_name(root, new_rel_path)?;
    let dir = file::ensure_directory_inside(root, &dir, new_rel_path)?;
    let dest = dir.join(name);
    file::create_new(&dest, &[])?;
    if let Err(e) = std::fs::rename(&path, &dest) {
        let _ = std::fs::remove_file(&dest);
        return Err(if e.kind() == std::io::ErrorKind::NotFound {
            NoteError::NotFound
        } else {
            NoteError::Io(format!("renaming {}: {e}", path.display()))
        });
    }
    Ok(())
}

/// What a rename's reference update found, or wrote.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LinkRewriteResult {
    /// Notes whose text changes: a note mentioning the target twice counts
    /// once.
    pub files: usize,
    /// Occurrences respelled.
    pub mentions: usize,
    /// Notes that mention the target but cannot be updated: unreadable, over
    /// the read cap (writing back a prefix would drop the tail), or refused
    /// by the write because the file changed underneath the pass.
    pub skipped: usize,
    /// The walk hit [`MAX_NOTES`], so notes past the cap were not examined.
    pub truncated: bool,
    /// The renamed note's rewritten body, when it was among `files`: the text
    /// that landed and its fresh stamp, so an editor showing that note can
    /// adopt it instead of reading the file again. `None` in a preview
    /// (nothing is written to adopt) and whenever the renamed note needed no
    /// rewrite, was not a candidate, or could not be written.
    pub renamed_note: Option<RenamedNoteRewrite>,
}

/// The renamed note as the reference pass left it: raw file text (CRLF kept)
/// and the stamp a later save checks. The editor normalizes the line endings
/// into its own buffer space, exactly as a note read does.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RenamedNoteRewrite {
    pub text: String,
    pub crlf: bool,
    pub stamp: NoteStamp,
}

/// Plan a rename's reference update without writing anything: the counts a
/// caller shows before asking.
///
/// The rules are [`rewrite_links_after_rename`]'s — this is the same pass with
/// its writes elided, so the preview and the apply cannot disagree about what
/// is a candidate, including whether the renamed note itself is one
/// (`include_renamed`).
pub fn preview_link_rewrite(
    root: &str,
    old_rel_path: &str,
    new_rel_path: &str,
    include_renamed: bool,
) -> Result<LinkRewriteResult, NoteError> {
    rewrite_links(root, old_rel_path, new_rel_path, false, include_renamed)
}

/// Rewrite the `[[mentions]]` that still name a renamed note.
///
/// A rename moves the note but not the mentions that named it by its old stem
/// or path, so they silently stop resolving (and create-from-link would offer
/// to recreate the old name — a plausible way to fork a note by accident).
/// This pass reads every other note, keeps exactly the occurrences that
/// resolved to the renamed note *before* the move, and respells only their
/// target — alias, fragment, line endings and every other byte stay as they
/// were. Fenced code, code spans and escaped openers are not links to the
/// parser, so they are untouched by construction.
///
/// The walk runs **after** the rename, so the old note set is that walk with
/// `new_rel_path` swapped back for `old_rel_path`. A stem two notes shared was
/// ambiguous, never a backlink, and stays untouched.
///
/// The note at its new path is a candidate only when `include_renamed` is
/// true: its buffer belongs to the editor, and a caller must pass `false`
/// while that buffer holds unsaved work, because rewriting the file under it
/// would turn an edit into an outside change. A clean caller passes `true`,
/// making a note that mentions itself — by its old stem or path — follow the
/// rename like any other note; the rewritten body and its fresh stamp come
/// back in [`LinkRewriteResult::renamed_note`] for that editor to adopt.
///
/// Each written note goes through [`write_vault_note`], so the same
/// containment and cap rules apply, and a note that changes between its read
/// and its write answers [`NoteError::ChangedOnDisk`] instead of being
/// replaced (counted in `skipped`). There is no cross-note transaction; every
/// body written is complete on its own, so a partial pass is safe and the
/// counts report what landed. A containment or I/O failure is logged — nobody
/// asked for that particular note to fail.
///
/// A new name that cannot be spelled as a link target (`[`, `]`, `|`, `#` or
/// a control character, which the parser would re-read as syntax) refuses the
/// whole pass rather than writing a mention that parses as something else.
pub fn rewrite_links_after_rename(
    root: &str,
    old_rel_path: &str,
    new_rel_path: &str,
    include_renamed: bool,
) -> Result<LinkRewriteResult, NoteError> {
    rewrite_links(root, old_rel_path, new_rel_path, true, include_renamed)
}

/// The pass behind the preview and the apply: `write` decides whether a
/// changed body is counted or written, and `include_renamed` whether the note
/// at `new_rel_path` is examined at all. Bodies are built one note at a time
/// and dropped (or written) immediately, so a vault where every note mentions
/// the target cannot pin every rewritten copy in memory at once.
fn rewrite_links(
    root: &str,
    old_rel_path: &str,
    new_rel_path: &str,
    write: bool,
    include_renamed: bool,
) -> Result<LinkRewriteResult, NoteError> {
    let root_path = Path::new(root);
    if !root_path.is_absolute() || !root_path.is_dir() {
        return Err(NoteError::BadVault(root.to_string()));
    }
    // The vocabulary of both names, though only the new one exists.
    let _ = note_parent_and_name(root, old_rel_path)?;
    let _ = note_parent_and_name(root, new_rel_path)?;
    if links::retarget("note", new_rel_path).is_none() {
        return Err(NoteError::BadPath(format!(
            "{new_rel_path}: its name cannot be written as a [[link]] target"
        )));
    }

    let scan = scan_vault(root);
    let mut old_notes: Vec<&str> = Vec::with_capacity(scan.notes.len());
    let mut renamed = false;
    for note in &scan.notes {
        if note.rel_path == old_rel_path {
            // Someone put a note back at the old name between the rename and
            // this pass, so "the old note set" is no longer knowable — and
            // rewriting a mention that now resolves to the fresh note would
            // retarget content the user did not ask about.
            return Err(NoteError::Exists);
        }
        if note.rel_path == new_rel_path {
            renamed = true;
            old_notes.push(old_rel_path);
        } else {
            old_notes.push(&note.rel_path);
        }
    }
    if !renamed {
        return Err(NoteError::NotFound);
    }
    let index = links::NoteIndex::new(&old_notes);
    let mut result = LinkRewriteResult {
        truncated: scan.truncated,
        ..Default::default()
    };

    for note in &scan.notes {
        let is_renamed_note = note.rel_path == new_rel_path;
        if is_renamed_note && !include_renamed {
            continue;
        }
        // Unreadable notes are the index's `unreadable` case, not an error:
        // whether they mention the target is unknowable, so there is nothing
        // to count.
        let Some((body, body_truncated)) = read_note(&note.abs_path) else {
            continue;
        };
        let mut out: Option<String> = None;
        let mut cursor = 0usize;
        let mut mentions = 0usize;
        for link in links::parse_links(&body) {
            let resolved = matches!(
                index.resolve(&link.target),
                links::Resolution::Resolved(found) if found == old_rel_path
            );
            if !resolved {
                continue;
            }
            let Some(spelled) = links::retarget(&link.target, new_rel_path) else {
                return Err(NoteError::BadPath(format!(
                    "{new_rel_path}: its name cannot be written as a [[link]] target"
                )));
            };
            if spelled == link.target {
                continue;
            }
            let target_start = link.start + 2;
            let text = out.get_or_insert_with(|| String::with_capacity(body.len()));
            text.push_str(&body[cursor..target_start]);
            text.push_str(&spelled);
            cursor = target_start + link.target.len();
            mentions += 1;
        }
        let Some(mut new_body) = out else {
            continue;
        };
        new_body.push_str(&body[cursor..]);
        // A body cut at the read cap cannot be written back: the prefix is
        // not the file, so the pass would drop everything past the cap.
        if body_truncated {
            result.skipped += 1;
            continue;
        }
        if !write {
            result.files += 1;
            result.mentions += mentions;
            continue;
        }
        let Ok(meta) = std::fs::metadata(&note.abs_path) else {
            result.skipped += 1;
            continue;
        };
        match write_vault_note(root, &note.rel_path, &new_body, Some(NoteStamp::of(&meta))) {
            Ok(stamp) => {
                result.files += 1;
                result.mentions += mentions;
                if is_renamed_note {
                    result.renamed_note = Some(RenamedNoteRewrite {
                        crlf: new_body.contains("\r\n"),
                        text: new_body,
                        stamp,
                    });
                }
            }
            Err(e) => {
                if matches!(e, NoteError::Outside | NoteError::Io(_)) {
                    log::warn!("could not rewrite mentions in {}: {e}", note.rel_path);
                }
                result.skipped += 1;
            }
        }
    }
    Ok(result)
}

/// Require `dir` (a path under `root`) to exist and resolve inside the vault.
///
/// Drop the trailing bytes of an incomplete UTF-8 sequence so a body cut at
/// the cap does not end on a replacement glyph (the display path's
/// `TextRead._decode_utf8_prefix` does the same thing in GDScript).
fn trim_torn_tail(mut bytes: Vec<u8>) -> String {
    let size = bytes.len();
    let mut cut = size;
    // Walk back over every trailing continuation byte to the lead of the
    // last sequence; if that sequence is incomplete, drop it as well. A
    // valid sequence has at most 3 continuation bytes, so walking past that
    // only crosses stray continuation bytes that must be dropped anyway.
    while cut > 0 && (bytes[cut - 1] & 0xC0) == 0x80 {
        cut -= 1;
    }
    if cut > 0 {
        let lead_index = cut - 1;
        let lead = bytes[lead_index];
        let need = if lead & 0xE0 == 0xC0 {
            2
        } else if lead & 0xF0 == 0xE0 {
            3
        } else if lead & 0xF8 == 0xF0 {
            4
        } else {
            1
        };
        if need > 1 {
            // Keep a 2/3/4-byte sequence only when it is the whole tail;
            // otherwise drop the lead as well rather than keeping stray
            // continuation bytes that would decode to replacement glyphs.
            cut = if size - lead_index == need {
                size
            } else {
                lead_index
            };
        }
        // need == 1: `cut` already stops before any stray continuation
        // bytes, so a single-byte char is kept without them.
    }
    bytes.truncate(cut);
    String::from_utf8_lossy(&bytes).into_owned()
}

/// The body with a leading, closed YAML frontmatter block removed.
///
/// Obsidian writes a note's properties as a `---` … `---` block at the very
/// top of the file (the closing delimiter may also be `...`). Nothing else
/// treats the block specially — it renders as ordinary Markdown, and no
/// `title:` key is read (that belongs with a properties UI, if one ever
/// exists) — so this exists only so the *label* scan below can look past it:
/// without the skip the opening `---` is the body's first non-empty line, and
/// every such note is named by its file stem.
///
/// Only a block that actually closes counts: an unterminated `---` is not
/// frontmatter, and the body is returned whole so the scan behaves exactly as
/// it did before. A delimiter line may carry trailing whitespace (and, in a
/// CRLF file, the `\r`).
fn without_frontmatter(body: &str) -> &str {
    let mut offset = 0;
    let mut opening = true;
    for line in body.split_inclusive('\n') {
        let text = line.strip_suffix('\n').unwrap_or(line).trim_end();
        if opening {
            if text != "---" {
                return body;
            }
            opening = false;
        } else if text == "---" || text == "..." {
            return &body[offset + line.len()..];
        }
        offset += line.len();
    }
    // No closing delimiter: not frontmatter.
    body
}

/// What a list row shows: the first heading's text, else the file stem.
///
/// A leading YAML frontmatter block is skipped first ([`without_frontmatter`]),
/// so an Obsidian-shaped note (`---` / `title: …` / `---` / `# Real heading`)
/// is labelled and ranked by its heading rather than by its stem.
pub fn note_title(rel_path: &str, body: &str) -> String {
    for line in without_frontmatter(body).lines() {
        let trimmed = line.trim_start();
        if let Some(rest) = trimmed.strip_prefix('#') {
            let title = rest.trim_start_matches('#').trim();
            if !title.is_empty() {
                return title.chars().take(MAX_TITLE_CHARS).collect();
            }
        }
        if !trimmed.is_empty() {
            // The first non-empty line is not a heading; the stem is the name.
            break;
        }
    }
    let stem = Path::new(rel_path)
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_else(|| rel_path.to_string());
    stem.chars().take(MAX_TITLE_CHARS).collect()
}

// ── Recovery copies (the editor's unsaved buffers) ─────────────────────
//
// The editor holds its buffer in memory only — [`write_vault_note`] runs on an
// explicit save and nothing writes on teardown — so a crash, or an outside
// kill, takes whatever was typed since. These three functions are the other
// half of that design: a throttled snapshot of the buffer *outside the vault*,
// under gpty's own state directory, offered back when the same note is
// reopened, and never applied on its own.
//
// The copy is keyed by the canonical vault root and the note path, so the same
// note reached through a different spelling of the root finds its copy, and
// the record repeats that identity so a stale file (or a hash collision) can
// only answer "no copy" — never somebody else's text. Nothing here touches a
// vault: an absent copy is the normal state, and every failure is a diagnostic
// rather than a refusal the caller asked about, because no write to a note is
// at stake.

/// Longest recovery copy stored: the editor's buffer space, held to the same
/// 1 MiB the note read cuts at. A copy can only come from a note this module
/// let the editor edit, so it can never be larger than the note it copies —
/// and a buffer past that cap could not be saved either ([`write_vault_note`]
/// refuses it the same way), so refusing its copy keeps the two limits saying
/// the same thing rather than promising a recovery nothing could write back.
pub const MAX_SCRATCH_BYTES: u64 = MAX_NOTE_BYTES;

/// One note's recovery copy: the unsaved buffer, and the stamp of the file
/// revision it was typed against — so a save restored from it still checks the
/// file the user actually saw.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Scratch {
    pub text: String,
    pub stamp: NoteStamp,
}

/// Where one note's copy lives: its canonical vault root (the identity the
/// record repeats) and the file both hash to, under `dir`.
fn scratch_location(
    dir: &str,
    root: &str,
    rel_path: &str,
) -> Result<(String, std::path::PathBuf), NoteError> {
    // The walk's own vocabulary, so a copy can only belong to a note the walk
    // could have listed; the resolved path itself is unused, because nothing
    // here reads or writes the vault.
    note_parent_and_name(root, rel_path)?;
    let root_real =
        std::fs::canonicalize(root).map_err(|_| NoteError::BadVault(root.to_string()))?;
    let root_key = root_real.to_string_lossy().into_owned();
    let file = Path::new(dir).join(format!("{:016x}.json", scratch_key(&root_key, rel_path)));
    Ok((root_key, file))
}

/// 64 bits of FNV-1a over the canonical root, a NUL, and the note path.
///
/// Fixed here rather than taken from `DefaultHasher`: Rust promises nothing
/// about that algorithm across releases, and a toolchain bump would silently
/// orphan every copy in the state directory.
fn scratch_key(root_key: &str, rel_path: &str) -> u64 {
    const OFFSET: u64 = 0xcbf2_9ce4_8422_2325;
    const PRIME: u64 = 0x0000_0100_0000_01b3;
    let mut hash = OFFSET;
    let bytes = root_key
        .bytes()
        .chain(std::iter::once(0))
        .chain(rel_path.bytes());
    for byte in bytes {
        hash ^= byte as u64;
        hash = hash.wrapping_mul(PRIME);
    }
    hash
}

/// Snapshot one note's unsaved buffer under `dir`.
///
/// `stamp` is the stamp the buffer was loaded from. The write is atomic — a
/// hidden temp file under a random name, renamed over the previous copy — so an
/// interrupted write cannot truncate the copy the user may still need, and the
/// file is restricted to its owner like every store gpty writes. A write is
/// also the cleanup point ([`prune_scratch`]): the copies of vaults that went
/// away are reclaimed here, before the new copy is located, so a write refused
/// for a vault that is no longer a directory still tidies the directory.
pub fn write_scratch(
    dir: &str,
    root: &str,
    rel_path: &str,
    text: &str,
    stamp: NoteStamp,
) -> Result<(), NoteError> {
    if text.len() as u64 > MAX_SCRATCH_BYTES {
        return Err(NoteError::TooLarge(text.len()));
    }
    prune_scratch(Path::new(dir));
    let (root_key, path) = scratch_location(dir, root, rel_path)?;
    let Some(parent) = path.parent() else {
        return Err(NoteError::Io(format!(
            "the recovery copy has no directory: {}",
            path.display()
        )));
    };
    ensure_private_dir(parent)?;
    let document = serde_json::json!({
        "vault": root_key,
        "path": rel_path,
        "mtime": stamp.mtime,
        "size": stamp.size,
        "text": text,
    })
    .to_string();
    let tmp = parent.join(format!(".gpty-scratch-{:016x}.tmp", file::temp_suffix()));
    if let Err(e) = std::fs::write(&tmp, document) {
        let _ = std::fs::remove_file(&tmp);
        return Err(NoteError::Io(format!("writing {}: {e}", tmp.display())));
    }
    restrict_to_owner(&tmp.to_string_lossy());
    if let Err(e) = std::fs::rename(&tmp, &path) {
        let _ = std::fs::remove_file(&tmp);
        return Err(NoteError::Io(format!("replacing {}: {e}", path.display())));
    }
    Ok(())
}

/// Load one note's recovery copy, `None` when there is none.
///
/// A copy that cannot be parsed, or whose record names a different vault or
/// note, answers as absent — never as the wrong text — and is reported as a
/// diagnostic. A stamp that is missing or malformed reads as `(0, 0)`: no real
/// file's stamp equals that, so a restore into such a copy still has to pass
/// the save's own conflict check.
pub fn read_scratch(dir: &str, root: &str, rel_path: &str) -> Result<Option<Scratch>, NoteError> {
    let (root_key, path) = scratch_location(dir, root, rel_path)?;
    let bytes = match std::fs::read(&path) {
        Ok(bytes) => bytes,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => {
            log::warn!("could not read the recovery copy {}: {e}", path.display());
            return Ok(None);
        }
    };
    let Ok(document) = serde_json::from_slice::<serde_json::Value>(&bytes) else {
        log::warn!("ignoring an unreadable recovery copy at {}", path.display());
        return Ok(None);
    };
    if document.get("vault").and_then(|v| v.as_str()) != Some(root_key.as_str())
        || document.get("path").and_then(|v| v.as_str()) != Some(rel_path)
    {
        log::warn!(
            "ignoring a recovery copy that names another note: {}",
            path.display()
        );
        return Ok(None);
    }
    let Some(text) = document.get("text").and_then(|v| v.as_str()) else {
        log::warn!("ignoring a recovery copy without text: {}", path.display());
        return Ok(None);
    };
    let field = |name: &str| document.get(name).and_then(|v| v.as_i64()).unwrap_or(0);
    Ok(Some(Scratch {
        text: text.to_string(),
        stamp: NoteStamp {
            mtime: field("mtime"),
            size: field("size"),
        },
    }))
}

/// Drop one note's recovery copy. Absent is not an error: the pane clears on
/// every deliberate end (a save, a discard) and most of them have no copy to
/// clear, because nothing was typed since the last one.
pub fn clear_scratch(dir: &str, root: &str, rel_path: &str) -> Result<(), NoteError> {
    let (_, path) = scratch_location(dir, root, rel_path)?;
    match std::fs::remove_file(&path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(NoteError::Io(format!("removing {}: {e}", path.display()))),
    }
}

/// How long the remains of an interrupted copy write may sit before a prune
/// reclaims them. A live temp file exists for the microseconds between its
/// `write` and the `rename` over the previous copy, so an hour is far beyond
/// any writer's business with it — and without the check, a crash inside that
/// window would leave the file behind forever.
const STALE_SCRATCH_TEMP: std::time::Duration = std::time::Duration::from_secs(60 * 60);

/// 16 lowercase hex digits: the stem [`scratch_location`]'s `{:016x}` builds.
fn is_hex16(stem: &str) -> bool {
    stem.len() == 16
        && stem
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// Whether a name is one of this module's copy files (`<16 hex>.json`).
fn is_copy_name(name: &str) -> bool {
    name.strip_suffix(".json").is_some_and(is_hex16)
}

/// Whether a name is the temp file a copy write renames into place.
fn is_temp_name(name: &str) -> bool {
    name.strip_prefix(".gpty-scratch-")
        .and_then(|rest| rest.strip_suffix(".tmp"))
        .is_some_and(is_hex16)
}

/// Whether a temp file is old enough to be the remains of a write that died
/// rather than the property of one in flight. A file whose age cannot be
/// read is kept.
fn temp_is_stale(path: &Path) -> bool {
    path.metadata()
        .and_then(|meta| meta.modified())
        .ok()
        .and_then(|modified| modified.elapsed().ok())
        .is_some_and(|age| age > STALE_SCRATCH_TEMP)
}

/// Whether one copy's record names a vault that is definitively gone.
///
/// The record is the only authority consulted, and it is consulted whole:
/// nothing here walks a vault, so a note that merely was not listed (the walk
/// was capped, or the note is momentarily unreadable) keeps its copy — that is
/// exactly the work this feature exists to keep. A record that cannot be read,
/// parsed, or that never names a vault decides nothing.
fn copy_is_orphaned(path: &Path) -> bool {
    let Ok(bytes) = std::fs::read(path) else {
        return false;
    };
    let Ok(record) = serde_json::from_slice::<serde_json::Value>(&bytes) else {
        return false;
    };
    let Some(vault) = record.get("vault").and_then(|v| v.as_str()) else {
        return false;
    };
    // A record this module wrote names an absolute canonical root
    // (`scratch_location` canonicalizes). A relative one would be resolved
    // against whatever the process's working directory happens to be, which is
    // no verdict about a vault at all, so it decides nothing.
    if !Path::new(vault).is_absolute() {
        return false;
    }
    match std::fs::metadata(vault) {
        // Still there, and a directory: its copies stay. A vault root that
        // became a file is not a vault any more, so its copies go.
        Ok(meta) => !meta.is_dir(),
        // Absent: moved, renamed, or deleted. Every path through the API —
        // reads and offers included — resolves a canonical root first, so
        // this copy cannot be reached again.
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => true,
        // Anything else — a permission error, a network path that is not
        // mounted, an I/O error — cannot say the vault is gone, and the copy
        // of a vault that is merely hard to reach must survive.
        Err(_) => false,
    }
}

/// Remove a file a prune decided is unreachable. A file that is already gone
/// is not a failure: two writers may race the same prune.
fn remove_stale(path: &Path) {
    match std::fs::remove_file(path) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => log::warn!(
            "could not remove the stale recovery copy {}: {e}",
            path.display()
        ),
    }
}

/// Drop the recovery copies and temp remains that nothing can reach again.
///
/// [`write_scratch`] runs this on its way in — the pane's throttle is the only
/// writer, so this is one short directory listing a few times a minute at the
/// very most over a directory that holds one file per dirty note, each record
/// read to be judged — so the copies a crashed session left for a vault that
/// later moved or vanished do not accumulate forever. A pile a crash left
/// behind is read once and then gone, which is the case this exists for; a
/// steady state is one small record per open, dirty note.
///
/// What a prune may delete is deliberately narrow: a copy whose own record
/// names a vault that is gone ([`copy_is_orphaned`]), and the temp file of a
/// write that never finished ([`STALE_SCRATCH_TEMP`]). A name this module did
/// not build is never touched, and neither is a record that cannot be read or
/// made sense of — a deletion needs a record that says the copy is
/// unreachable, never one this code could not interpret. Nothing here touches
/// a vault, so no vault walk, truncated or otherwise, can ever cost a copy.
///
/// Housekeeping never fails the write it rides on: a listing or a removal that
/// fails is a diagnostic, and the copy waits for the next attempt.
fn prune_scratch(dir: &Path) {
    let entries = match std::fs::read_dir(dir) {
        Ok(entries) => entries,
        // The directory is created by the first write; before that there is
        // nothing to prune.
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return,
        Err(e) => {
            log::warn!(
                "could not list the recovery copies at {}: {e}",
                dir.display()
            );
            return;
        }
    };
    // An entry the listing could not yield is left where it is: every deletion
    // below is justified by the file's own content, never by an absence from
    // this walk, so a short walk only means the copy waits for the next prune.
    for entry in entries.flatten() {
        let path = entry.path();
        let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
            continue;
        };
        let unreachable = if is_copy_name(name) {
            copy_is_orphaned(&path)
        } else if is_temp_name(name) {
            temp_is_stale(&path)
        } else {
            false
        };
        if unreachable {
            remove_stale(&path);
        }
    }
}

/// Create the recovery copy's directory, owner-only.
///
/// The files inside carry the 0600 every store gets; a directory others can
/// list would still name them, and the process umask decides the mode
/// `create_dir_all` leaves behind. The mode is set through
/// [`crate::owner_only::restrict_dir`], the same repair the GDScript stores
/// use, so a directory that is not this user's (or a link) is left alone.
/// Best effort: a directory whose mode cannot be set is worth a log line, not
/// a lost edit.
fn ensure_private_dir(dir: &Path) -> Result<(), NoteError> {
    std::fs::create_dir_all(dir).map_err(|e| NoteError::Io(format!("{}: {e}", dir.display())))?;
    let restriction = crate::owner_only::restrict_dir(dir);
    if let Some(problem) = restriction.problem(&dir.display().to_string()) {
        log::warn!("could not restrict a directory to its owner ({problem})");
    }
    Ok(())
}

/// The canonical spelling of a vault root, when it resolves to a UTF-8 path.
fn canonical_vault_id(vault_id: &str) -> Option<String> {
    std::fs::canonicalize(vault_id)
        .ok()
        .and_then(|path| path.into_os_string().into_string().ok())
}

/// Every note path one vault's index holds, in index order.
///
/// The one definition of the note set a vault resolves links against:
/// `resolve_target`, `reresolve_links`, `upsert_batch` and `remove_missing`
/// all read it here, so a filter or normalisation added later reaches every
/// caller together. It takes a `&Connection` so a transaction can call it
/// directly and keep its snapshot.
fn note_paths_on(conn: &Connection, vault_id: &str) -> Result<Vec<String>, rusqlite::Error> {
    let mut stmt = conn.prepare_cached("SELECT rel_path FROM notes WHERE vault_id = ?1")?;
    stmt.query_map(params![vault_id], |row| row.get(0))?
        .collect::<Result<_, _>>()
}

/// The vault index.
pub struct VaultStore {
    conn: Connection,
}

impl VaultStore {
    /// Open or create the vault index at `path`.
    ///
    /// The pragmas, the owner-only mode on the file and its `-wal`/`-shm`
    /// siblings, and the external-content FTS5 triggers mirror
    /// `HistoryStore::open` — the same store shape, the same umask problem,
    /// the same fix — and so does the recovery
    /// ([`crate::store::open_with_recovery`]): a file SQLite cannot read is
    /// moved to `<path>.corrupt` and replaced, because the index is a cache of
    /// the vault and the next [`index_vault`] pass rebuilds every row from the
    /// notes themselves. `user_version` is this schema's own version gate (the
    /// history store's 2 must never be mistaken for it).
    pub fn open(path: &str) -> Result<Self, rusqlite::Error> {
        open_with_recovery("vault index", path, || Self::open_at(path))
    }

    /// The open itself: the pragmas, the version gate, the schema and the
    /// owner-only repair of the store and its siblings.
    fn open_at(path: &str) -> Result<Self, rusqlite::Error> {
        let conn = Connection::open(path)?;
        // The backstop for another *process* on the same file; this process's
        // own writers are serialized by [`write_guard`] before SQLite sees
        // them.
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        let version: i64 = conn.pragma_query_value(None, "user_version", |row| row.get(0))?;
        conn.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")?;
        if version < 1 {
            conn.execute_batch(VAULT_SCHEMA)?;
        } else if version < 2 {
            // The 2 schema adds the links table, and the bump *rebuilds* the
            // derived tables rather than migrating them: they are a cache of
            // the vault, and a v1 store holds note rows whose links this
            // version never parsed — keeping them would leave every unchanged
            // note with no edges until it was next edited. Dropping the rows
            // makes the next index pass re-read every note and write both, in
            // one pass, from the vault itself.
            conn.execute_batch(VAULT_REBUILD)?;
            conn.execute_batch(VAULT_SCHEMA)?;
        }
        for candidate in [
            path.to_string(),
            format!("{path}-wal"),
            format!("{path}-shm"),
        ] {
            restrict_to_owner(&candidate);
        }
        Ok(Self { conn })
    }

    /// Insert or refresh rows in one transaction (one FTS index write per row;
    /// the batching shape mirrors `HistoryStore::append_batch`).
    ///
    /// A row's links are rewritten here too, in the same transaction: the body
    /// this pass already read is what the parse sees, so the note row and its
    /// edges cannot drift, and a caller never has to remember a second call.
    /// Resolution runs against the vault's notes *after* the upserts, so a
    /// batch that adds a target and its linker resolves both ways in one pass.
    pub fn upsert_batch(&mut self, rows: &[NoteRow]) -> Result<(), rusqlite::Error> {
        let _serialized = write_guard();
        let tx = self.conn.transaction()?;
        {
            let mut stmt = tx.prepare_cached(
                "INSERT INTO notes (vault_id, rel_path, mtime, size, title, body)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                 ON CONFLICT(vault_id, rel_path) DO UPDATE SET
                     mtime=excluded.mtime, size=excluded.size,
                     title=excluded.title, body=excluded.body",
            )?;
            for row in rows {
                stmt.execute(params![
                    row.vault_id,
                    row.rel_path,
                    row.mtime,
                    row.size,
                    row.title,
                    row.body
                ])?;
            }
        }
        let mut vaults: Vec<&str> = rows.iter().map(|row| row.vault_id.as_str()).collect();
        vaults.sort_unstable();
        vaults.dedup();
        for vault_id in vaults {
            let notes = note_paths_on(&tx, vault_id)?;
            let refs: Vec<&str> = notes.iter().map(String::as_str).collect();
            let index = links::NoteIndex::new(&refs);
            let mut clear =
                tx.prepare_cached("DELETE FROM links WHERE vault_id = ?1 AND src = ?2")?;
            let mut insert = tx.prepare_cached(
                "INSERT INTO links (vault_id, src, seq, line, target, resolved)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            )?;
            for row in rows.iter().filter(|row| row.vault_id == vault_id) {
                clear.execute(params![vault_id, row.rel_path])?;
                for link in links::parse_links(&row.body) {
                    insert.execute(params![
                        vault_id,
                        row.rel_path,
                        link.seq as i64,
                        link.line as i64,
                        link.target,
                        index.resolve(&link.target).note()
                    ])?;
                }
            }
        }
        tx.commit()
    }

    /// `(rel_path, mtime, size)` for every indexed note of one vault — the
    /// staleness side of an index pass.
    pub fn indexed(&self, vault_id: &str) -> Result<Vec<(String, i64, i64)>, rusqlite::Error> {
        let mut stmt = self
            .conn
            .prepare_cached("SELECT rel_path, mtime, size FROM notes WHERE vault_id = ?1")?;
        let rows = stmt.query_map(params![vault_id], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, i64>(1)?,
                row.get::<_, i64>(2)?,
            ))
        })?;
        rows.collect()
    }

    /// Delete this vault's rows whose path is not in `known` (the walked set),
    /// returning how many went. Only call this with a *complete* walk: a
    /// truncated list would delete the notes it did not reach.
    pub fn remove_missing(
        &self,
        vault_id: &str,
        known: &[String],
    ) -> Result<usize, rusqlite::Error> {
        let _serialized = write_guard();
        // IMMEDIATE: the note set is read before the deletes, so take the
        // write lock up front rather than upgrading a read snapshot (see
        // `reresolve_links`). The notes row and its links rows go together:
        // one transaction commits both or neither, so a failure or process
        // death cannot orphan links for a note that no longer exists.
        let tx = rusqlite::Transaction::new_unchecked(
            &self.conn,
            rusqlite::TransactionBehavior::Immediate,
        )?;
        let stored = note_paths_on(&tx, vault_id)?;
        let mut deleted = 0usize;
        {
            let mut remove_note =
                tx.prepare_cached("DELETE FROM notes WHERE vault_id = ?1 AND rel_path = ?2")?;
            // Its own edges go with it; the edges *to* it are cleared by the
            // pass' re-resolution, which runs because the note set moved.
            let mut remove_links =
                tx.prepare_cached("DELETE FROM links WHERE vault_id = ?1 AND src = ?2")?;
            for rel_path in stored {
                if known.contains(&rel_path) {
                    continue;
                }
                remove_note.execute(params![vault_id, rel_path])?;
                remove_links.execute(params![vault_id, rel_path])?;
                deleted += 1;
            }
        }
        tx.commit()?;
        Ok(deleted)
    }

    /// Drop rows for vault roots that are no longer directories (a moved or
    /// deleted vault), and duplicate rows left under a non-canonical spelling
    /// of a root that is now indexed canonically (a stale symlink alias, a
    /// trailing slash, a `/./..` detour), so the index does not accumulate
    /// dead or duplicate scopes.
    ///
    /// A non-canonical id is dropped only when its canonical spelling is also
    /// indexed: rows written directly under a non-canonical spelling are kept
    /// until the canonical spelling appears. [`index_vault`] itself keys its
    /// rows by the canonical spelling, so a pass through an alias cannot undo
    /// itself here.
    pub fn prune_dead_vaults(&self) -> Result<usize, rusqlite::Error> {
        let _serialized = write_guard();
        let mut stmt = self
            .conn
            .prepare_cached("SELECT DISTINCT vault_id FROM notes")?;
        let vaults: Vec<String> = stmt
            .query_map([], |row| row.get(0))?
            .collect::<Result<_, _>>()?;
        drop(stmt);
        let mut live: Vec<(&String, Option<String>)> = Vec::new();
        let mut deleted = 0usize;
        for vault_id in &vaults {
            if Path::new(vault_id).is_dir() {
                live.push((vault_id, canonical_vault_id(vault_id)));
                continue;
            }
            deleted += self.drop_vault_rows(vault_id)?;
        }
        let canonical_ids: HashSet<&str> = live
            .iter()
            .filter_map(|(vault_id, canonical)| {
                let canonical = canonical.as_deref()?;
                (canonical == vault_id.as_str()).then_some(canonical)
            })
            .collect();
        for (vault_id, canonical) in &live {
            let Some(canonical) = canonical.as_deref() else {
                continue;
            };
            if canonical == vault_id.as_str() || !canonical_ids.contains(canonical) {
                continue;
            }
            deleted += self.drop_vault_rows(vault_id)?;
        }
        Ok(deleted)
    }

    /// Delete every row indexed for one vault (its notes and their edges) in one
    /// transaction, returning how many notes went.
    fn drop_vault_rows(&self, vault_id: &str) -> Result<usize, rusqlite::Error> {
        let tx = rusqlite::Transaction::new_unchecked(
            &self.conn,
            rusqlite::TransactionBehavior::Immediate,
        )?;
        tx.execute("DELETE FROM links WHERE vault_id = ?1", params![vault_id])?;
        let notes = tx.execute("DELETE FROM notes WHERE vault_id = ?1", params![vault_id])?;
        tx.commit()?;
        Ok(notes)
    }

    /// Notes indexed for one vault.
    pub fn note_count(&self, vault_id: &str) -> Result<i64, rusqlite::Error> {
        self.conn.query_row(
            "SELECT COUNT(*) FROM notes WHERE vault_id = ?1",
            params![vault_id],
            |row| row.get(0),
        )
    }

    /// Forget one vault's notes.
    pub fn clear_vault(&self, vault_id: &str) -> Result<(), rusqlite::Error> {
        let _serialized = write_guard();
        self.drop_vault_rows(vault_id)?;
        Ok(())
    }

    /// Re-derive every link's `resolved` for one vault.
    ///
    /// `resolved` is *derived*, and the note set moves under it: a target that
    /// was missing can appear (nothing re-read its linkers — their files did
    /// not change), a target can vanish, and a stem two notes now share must
    /// stop resolving. The index pass calls this only when the set actually
    /// moved (`added`/`removed`), so an ordinary pass writes nothing here.
    ///
    /// Every update commits together: a failure partway through rolls back the
    /// whole pass, so the derived resolutions can never be left half-updated
    /// (the next index pass only calls this when the note set moves again).
    pub fn reresolve_links(&self, vault_id: &str) -> Result<usize, rusqlite::Error> {
        let _serialized = write_guard();
        // IMMEDIATE: this transaction reads before its first write. A deferred
        // read snapshot that another process commits over cannot upgrade to a
        // writer — SQLite returns SQLITE_BUSY_SNAPSHOT without invoking the
        // busy handler, so busy_timeout cannot absorb the contention.
        let tx = rusqlite::Transaction::new_unchecked(
            &self.conn,
            rusqlite::TransactionBehavior::Immediate,
        )?;
        let notes = note_paths_on(&tx, vault_id)?;
        let refs: Vec<&str> = notes.iter().map(String::as_str).collect();
        let index = links::NoteIndex::new(&refs);
        let rows: Vec<(String, i64, String, Option<String>)> = {
            let mut stmt = tx.prepare_cached(
                "SELECT src, seq, target, resolved FROM links
                 WHERE vault_id = ?1 ORDER BY src, seq",
            )?;
            stmt.query_map(params![vault_id], |row| {
                Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
            })?
            .collect::<Result<_, _>>()?
        };
        let mut changed = 0usize;
        {
            let mut update = tx.prepare_cached(
                "UPDATE links SET resolved = ?1 WHERE vault_id = ?2 AND src = ?3 AND seq = ?4",
            )?;
            for (src, seq, target, was) in rows {
                let now = index.resolve(&target).note().map(str::to_string);
                if now != was {
                    update.execute(params![now, vault_id, src, seq])?;
                    changed += 1;
                }
            }
        }
        tx.commit()?;
        Ok(changed)
    }

    /// Resolve one target against this vault's note set.
    ///
    /// The same rules the index pass applies (`links::NoteIndex`), exposed
    /// for a caller that holds a target but no stored row — the wiki pane
    /// following a mention, including one the user has not saved yet. The
    /// note set comes from the index rather than a vault walk, so the answer
    /// cannot disagree with `resolved` in the `links` table.
    pub fn resolve_target(
        &self,
        vault_id: &str,
        target: &str,
    ) -> Result<links::Resolution, rusqlite::Error> {
        let notes = self.note_paths(vault_id)?;
        let refs: Vec<&str> = notes.iter().map(String::as_str).collect();
        Ok(links::NoteIndex::new(&refs).resolve(target))
    }

    /// Every note path this vault's index holds, in index order.
    fn note_paths(&self, vault_id: &str) -> Result<Vec<String>, rusqlite::Error> {
        note_paths_on(&self.conn, vault_id)
    }

    /// Every link of one note: what it points at, what points back at it, and
    /// what stays unresolved (with the candidates when it is ambiguous).
    pub fn links_for(
        &self,
        vault_id: &str,
        rel_path: &str,
    ) -> Result<LinksForNote, rusqlite::Error> {
        // Fragments are presentation the `links` table does not persist, so
        // they come from the body the same index pass stored beside the rows —
        // re-parsed, then matched by `seq` (each occurrence's stored identity).
        let fragments: std::collections::HashMap<i64, String> = {
            let body: Option<String> = self
                .conn
                .query_row(
                    "SELECT body FROM notes WHERE vault_id = ?1 AND rel_path = ?2",
                    params![vault_id, rel_path],
                    |row| row.get(0),
                )
                .optional()?;
            body.map(|body| {
                links::parse_links(&body)
                    .into_iter()
                    .filter_map(|link| link.fragment.map(|fragment| (link.seq as i64, fragment)))
                    .collect()
            })
            .unwrap_or_default()
        };
        let outgoing: Vec<LinkRow> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT seq, line, target, resolved FROM links
                 WHERE vault_id = ?1 AND src = ?2 ORDER BY seq",
            )?;
            stmt.query_map(params![vault_id, rel_path], |row| {
                let seq: i64 = row.get(0)?;
                Ok(LinkRow {
                    seq,
                    line: row.get(1)?,
                    target: row.get(2)?,
                    fragment: fragments.get(&seq).cloned(),
                    resolved: row.get(3)?,
                })
            })?
            .collect::<Result<_, _>>()?
        };
        let backlinks: Vec<Backlink> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT src, line, target FROM links
                 WHERE vault_id = ?1 AND resolved = ?2 ORDER BY src, line",
            )?;
            stmt.query_map(params![vault_id, rel_path], |row| {
                Ok(Backlink {
                    src: row.get(0)?,
                    line: row.get(1)?,
                    target: row.get(2)?,
                })
            })?
            .collect::<Result<_, _>>()?
        };
        let mut unresolved = Vec::new();
        if outgoing.iter().any(|link| link.resolved.is_none()) {
            // The *why* is derived here rather than stored: `resolved` says
            // that a link did not resolve, and re-running the same rules over
            // the same note set says which notes it could not choose between
            // — ambiguity needs a list, and the schema has no column for one.
            let notes = self.note_paths(vault_id)?;
            let refs: Vec<&str> = notes.iter().map(String::as_str).collect();
            let index = links::NoteIndex::new(&refs);
            for link in outgoing.iter().filter(|link| link.resolved.is_none()) {
                let candidates = match index.resolve(&link.target) {
                    links::Resolution::Ambiguous(candidates) => candidates,
                    links::Resolution::Resolved(_) | links::Resolution::Missing => Vec::new(),
                };
                unresolved.push(BrokenLink {
                    target: link.target.clone(),
                    line: link.line,
                    candidates,
                });
            }
        }
        Ok(LinksForNote {
            outgoing,
            backlinks,
            unresolved,
        })
    }

    /// The vault's link graph: every indexed note as a node, one ghost node
    /// per unresolved target, and the mentions between them aggregated.
    ///
    /// Aggregation happens here rather than in the pane because the `links`
    /// table keeps one row per occurrence: a graph wants a weight, and two
    /// readers of the same vault must agree on the order — heaviest edge
    /// first, then by name — or they would draw different pictures of one
    /// store. Self-references are ordinary rows; dropping them is a drawing
    /// decision, not a fact about the index.
    pub fn graph(&self, vault_id: &str) -> Result<VaultGraph, rusqlite::Error> {
        self.graph_limited(vault_id, MAX_GRAPH_EDGES, MAX_GRAPH_GHOSTS)
    }

    /// [`Self::graph`] with explicit caps (tests exercise the truncation rule
    /// without inserting ten thousand rows, like [`index_vault_limited`]).
    ///
    /// Each edge class is read with one row past its cap, so `truncated` is
    /// answered without counting the whole table. Ghost nodes come from the
    /// *retained* unresolved rows and are capped again: an edge whose ghost
    /// did not survive cannot be drawn, because an edge needs both ends.
    pub fn graph_limited(
        &self,
        vault_id: &str,
        max_edges: usize,
        max_ghosts: usize,
    ) -> Result<VaultGraph, rusqlite::Error> {
        let mut truncated = false;

        let mut nodes: Vec<GraphNode> = {
            let mut stmt = self.conn.prepare_cached(
                "SELECT rel_path, title FROM notes WHERE vault_id = ?1 ORDER BY rel_path",
            )?;
            stmt.query_map(params![vault_id], |row| {
                Ok(GraphNode {
                    id: row.get(0)?,
                    label: row.get(1)?,
                    ghost: false,
                })
            })?
            .collect::<Result<_, _>>()?
        };

        let resolved: Vec<(String, String, i64)> = self.graph_edges(
            "SELECT src, resolved, COUNT(*) FROM links
             WHERE vault_id = ?1 AND resolved IS NOT NULL
             GROUP BY src, resolved
             ORDER BY COUNT(*) DESC, src ASC, resolved ASC
             LIMIT ?2",
            vault_id,
            max_edges,
        )?;
        if resolved.len() > max_edges {
            truncated = true;
        }
        let mut edges: Vec<GraphEdge> = resolved
            .into_iter()
            .take(max_edges)
            .map(|(src, dst, count)| GraphEdge {
                src,
                dst,
                count,
                ghost: false,
            })
            .collect();

        let unresolved: Vec<(String, String, i64)> = self.graph_edges(
            "SELECT src, target, COUNT(*) FROM links
             WHERE vault_id = ?1 AND resolved IS NULL
             GROUP BY src, target
             ORDER BY COUNT(*) DESC, src ASC, target ASC
             LIMIT ?2",
            vault_id,
            max_edges,
        )?;
        if unresolved.len() > max_edges {
            truncated = true;
        }
        let unresolved = unresolved.into_iter().take(max_edges);

        // A set for the membership test and a vector for the deterministic
        // sort: the retained rows are bounded by MAX_GRAPH_EDGES (ten
        // thousand), so a `Vec::contains` per row would be a needless
        // quadratic scan over the same few ghost names.
        let mut seen: HashSet<String> = HashSet::new();
        let mut ghosts: Vec<String> = Vec::new();
        let mut pending: Vec<(String, String, i64)> = Vec::new();
        for (src, target, count) in unresolved {
            if seen.insert(target.clone()) {
                ghosts.push(target.clone());
            }
            pending.push((src, target, count));
        }
        if ghosts.len() > max_ghosts {
            truncated = true;
            ghosts.truncate(max_ghosts);
            seen = ghosts.iter().cloned().collect();
        }
        for (src, target, count) in pending {
            if !seen.contains(&target) {
                continue;
            }
            edges.push(GraphEdge {
                src,
                dst: format!("ghost:{target}"),
                count,
                ghost: true,
            });
        }
        // Notes are already path-ordered; ghosts are ordered by target, which
        // keeps the node list deterministic for an unchanged vault.
        ghosts.sort();
        nodes.extend(ghosts.into_iter().map(|target| GraphNode {
            id: format!("ghost:{target}"),
            label: target,
            ghost: true,
        }));

        Ok(VaultGraph {
            nodes,
            edges,
            truncated,
        })
    }

    /// Run one aggregated-edge query, reading one row past `cap` so the
    /// caller can tell "exactly at the cap" from "cut short".
    fn graph_edges(
        &self,
        sql: &str,
        vault_id: &str,
        cap: usize,
    ) -> Result<Vec<(String, String, i64)>, rusqlite::Error> {
        let mut stmt = self.conn.prepare_cached(sql)?;
        stmt.query_map(params![vault_id, (cap + 1) as i64], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?
        .collect()
    }

    /// FTS5 `MATCH` within one vault, best rank first, with a body snippet.
    ///
    /// `pattern` is FTS5 query syntax (callers with user text want
    /// [`Self::search_user_text`]); `limit` is clamped to `1..=SEARCH_LIMIT_MAX`.
    pub fn search(
        &self,
        vault_id: &str,
        pattern: &str,
        limit: usize,
    ) -> Result<Vec<SearchHit>, rusqlite::Error> {
        let limit = limit.clamp(1, SEARCH_LIMIT_MAX);
        let mut stmt = self.conn.prepare_cached(
            "SELECT n.rel_path, n.title, snippet(notes_fts, 1, '[', ']', '…', 24)
             FROM notes n JOIN notes_fts ON notes_fts.rowid = n.rowid
             WHERE n.vault_id = ?1 AND notes_fts MATCH ?2
             ORDER BY bm25(notes_fts)
             LIMIT ?3",
        )?;
        let rows = stmt.query_map(params![vault_id, pattern, limit as i64], |row| {
            Ok(SearchHit {
                rel_path: row.get(0)?,
                title: row.get(1)?,
                snippet: row.get(2)?,
            })
        })?;
        rows.collect()
    }

    /// Search with free text: the query is sanitized first (only word
    /// characters, quoted terms) — the same wrapper `HistoryStore` exposes,
    /// because FTS5's `MATCH` takes a query language, not a string.
    pub fn search_user_text(
        &self,
        vault_id: &str,
        text: &str,
        limit: usize,
    ) -> Result<Vec<SearchHit>, rusqlite::Error> {
        let pattern = sanitize_fts_query(text);
        if pattern.trim().is_empty() {
            return Ok(Vec::new());
        }
        self.search(vault_id, &pattern, limit)
    }
}

/// Bring one vault's index up to date and return what changed.
///
/// The walk decides which files are notes; a note whose `mtime`/`size` match
/// the index is not re-read, one that changed is re-indexed, one that vanished
/// is dropped (only from a complete walk — a truncated list would delete the
/// notes it did not reach), and rows for dead vault roots are pruned. Rows are
/// keyed by the vault's canonical spelling when the root resolves, so a
/// trailing slash, a `/./..` detour, or a symlink alias cannot write an id
/// that the prune in the same call drops.
pub fn index_vault(store: &mut VaultStore, root: &str) -> Result<IndexOutcome, rusqlite::Error> {
    index_vault_limited(store, root, MAX_NOTES, MAX_DEPTH)
}

/// [`index_vault`] with explicit walk caps (tests exercise the truncation rule
/// without building 2000 files, like [`scan_vault_limited`]).
pub fn index_vault_limited(
    store: &mut VaultStore,
    root: &str,
    max_notes: usize,
    max_depth: usize,
) -> Result<IndexOutcome, rusqlite::Error> {
    // Key the pass by the canonical spelling when the root resolves, so an
    // alias cannot upsert rows that `prune_dead_vaults` drops in this same
    // call while the outcome still reports them as added.
    let root = canonical_vault_id(root).unwrap_or_else(|| root.to_string());
    let scan = scan_vault_limited(&root, max_notes, max_depth);
    let indexed = store.indexed(&root)?;
    let mut rows = Vec::new();
    let mut added = 0usize;
    let mut updated = 0usize;
    let mut unreadable = 0usize;
    for note in &scan.notes {
        let known = indexed
            .iter()
            .find(|(rel, _, _)| rel == &note.rel_path)
            .map(|(_, mtime, size)| (*mtime, *size));
        if known == Some((note.mtime, note.size)) {
            continue;
        }
        match read_note(&note.abs_path) {
            Some((body, _truncated)) => {
                if known.is_some() {
                    updated += 1;
                } else {
                    added += 1;
                }
                rows.push(NoteRow {
                    vault_id: root.clone(),
                    rel_path: note.rel_path.clone(),
                    mtime: note.mtime,
                    size: note.size,
                    title: note_title(&note.rel_path, &body),
                    body,
                });
            }
            None => unreadable += 1,
        }
    }
    if !rows.is_empty() {
        store.upsert_batch(&rows)?;
    }
    let removed = if scan.truncated {
        0
    } else {
        let known: Vec<String> = scan.notes.iter().map(|n| n.rel_path.clone()).collect();
        store.remove_missing(&root, &known)?
    };
    store.prune_dead_vaults()?;
    if added > 0 || removed > 0 {
        // The note set moved, so every link of this vault is re-derived: a
        // stub that just appeared resolves the links that pointed at it (their
        // files did not change, so nothing else would have re-read them), a
        // target that vanished loses its resolution, and a stem that is now
        // shared stops resolving. An ordinary pass — nothing added, nothing
        // removed — writes nothing.
        store.reresolve_links(&root)?;
    }
    Ok(IndexOutcome {
        notes: scan.notes,
        truncated: scan.truncated,
        added,
        updated,
        removed,
        unreadable,
        outside: scan.outside,
    })
}

/// The vault schema: a notes table keyed by `(vault_id, rel_path)` with an
/// external-content FTS5 index over title and body.
///
/// `porter unicode61` (not the history store's default tokenizer): notes are
/// prose, where "running" matching "run" is wanted; terminal lines, which the
/// history store indexes, are not prose and keep the default.
const VAULT_SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS notes (
    vault_id TEXT NOT NULL,
    rel_path TEXT NOT NULL,
    mtime    INTEGER NOT NULL,
    size     INTEGER NOT NULL,
    title    TEXT NOT NULL,
    body     TEXT NOT NULL,
    PRIMARY KEY (vault_id, rel_path)
);
CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(
    title, body,
    content=notes,
    content_rowid=rowid,
    tokenize='porter unicode61'
);
CREATE TRIGGER IF NOT EXISTS notes_ai AFTER INSERT ON notes BEGIN
    INSERT INTO notes_fts(rowid, title, body) VALUES (new.rowid, new.title, new.body);
END;
CREATE TRIGGER IF NOT EXISTS notes_ad AFTER DELETE ON notes BEGIN
    INSERT INTO notes_fts(notes_fts, rowid, title, body) VALUES ('delete', old.rowid, old.title, old.body);
END;
CREATE TRIGGER IF NOT EXISTS notes_au AFTER UPDATE ON notes BEGIN
    INSERT INTO notes_fts(notes_fts, rowid, title, body) VALUES ('delete', old.rowid, old.title, old.body);
    INSERT INTO notes_fts(rowid, title, body) VALUES (new.rowid, new.title, new.body);
END;
CREATE TABLE IF NOT EXISTS links (
    vault_id TEXT NOT NULL,
    src      TEXT NOT NULL,
    seq      INTEGER NOT NULL,
    line     INTEGER NOT NULL,
    target   TEXT NOT NULL,
    resolved TEXT,
    PRIMARY KEY (vault_id, src, seq)
);
CREATE INDEX IF NOT EXISTS links_resolved ON links (vault_id, resolved);
PRAGMA user_version=2;
";

/// What a version-1 store is brought through instead of being migrated: the
/// derived tables are dropped and rebuilt, because a v1 store holds note rows
/// whose *links* this version never parsed — keeping them would leave every
/// unchanged note edgeless until it was next edited. The vault is the source
/// of truth; the next index pass re-reads it whole.
const VAULT_REBUILD: &str = "
DROP TRIGGER IF EXISTS notes_ai;
DROP TRIGGER IF EXISTS notes_ad;
DROP TRIGGER IF EXISTS notes_au;
DROP TABLE IF EXISTS notes_fts;
DROP TABLE IF EXISTS notes;
DROP TABLE IF EXISTS links;
";

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    /// A store path inside a directory the caller must keep alive: the guard
    /// removes the store and its WAL siblings when it drops.
    fn temp_db(tag: &str) -> (tempfile::TempDir, String) {
        let guard = tempfile::Builder::new()
            .prefix(&format!("gpty_vault_test_{tag}_"))
            .tempdir()
            .expect("temp dir");
        let path = guard
            .path()
            .join(format!("gpty_vault_test_{tag}.db"))
            .to_string_lossy()
            .into_owned();
        (guard, path)
    }

    /// A vault one level inside a directory of its own, so a path that escapes
    /// the vault still lands inside the test's guard — and is removed with it.
    fn temp_vault(tag: &str) -> (tempfile::TempDir, std::path::PathBuf) {
        let guard = tempfile::Builder::new()
            .prefix(&format!("gpty_vault_{tag}_"))
            .tempdir()
            .expect("temp dir");
        let vault = guard.path().join("vault");
        fs::create_dir_all(&vault).unwrap();
        (guard, vault)
    }

    fn write_note(dir: &Path, rel: &str, text: &str) {
        let path = dir.join(rel);
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).unwrap();
        }
        fs::write(path, text).unwrap();
    }

    fn root_str(dir: &Path) -> String {
        dir.to_string_lossy().into_owned()
    }

    #[test]
    fn open_creates_the_schema_and_is_idempotent() {
        let (_tmp_path, path) = temp_db("open");
        let (_tmp_vault, vault) = temp_vault("open");
        {
            let store = VaultStore::open(&path).unwrap();
            assert_eq!(store.note_count(&root_str(&vault)).unwrap(), 0);
        }
        // Reopening an existing store must not fail on the schema's
        // CREATE ... IF NOT EXISTS or the version gate.
        let store = VaultStore::open(&path).unwrap();
        assert_eq!(store.note_count("any").unwrap(), 0);
    }

    /// The vault index is a cache of the vault, so a file SQLite cannot read
    /// is recoverable by definition: it moves aside and the next pass rebuilds
    /// every row from the notes themselves.
    #[test]
    fn a_damaged_index_is_moved_aside_and_rebuilt_from_the_vault() {
        let (_tmp_path, path) = temp_db("recover");
        let (_tmp_vault, vault) = temp_vault("recover");
        write_note(&vault, "a.md", "# A\n\nalpha token\n[[b]]\n");
        write_note(&vault, "b.md", "# B\n");
        let root = root_str(&vault);
        {
            let mut store = VaultStore::open(&path).unwrap();
            assert_eq!(index_vault(&mut store, &root).unwrap().notes.len(), 2);
        }

        let damage = b"\x0d\x00\x00\x00 this is not a database".repeat(200);
        fs::write(&path, &damage).unwrap();

        let mut store = VaultStore::open(&path).unwrap();
        assert_eq!(
            fs::read(format!("{path}.corrupt")).unwrap(),
            damage,
            "the damaged index is moved, never deleted"
        );
        assert_eq!(
            store.note_count(&root).unwrap(),
            0,
            "the replacement starts empty: the index is a cache"
        );

        let outcome = index_vault(&mut store, &root).unwrap();
        assert_eq!(outcome.added, 2, "the next pass re-reads every note");
        assert_eq!(store.note_count(&root).unwrap(), 2);
        assert_eq!(
            store.search_user_text(&root, "alpha", 10).unwrap().len(),
            1,
            "the replacement's search index is live"
        );
        assert_eq!(
            store.links_for(&root, "b.md").unwrap().backlinks.len(),
            1,
            "and its links are rebuilt in the same pass"
        );
    }

    #[cfg(unix)]
    #[test]
    fn the_store_file_is_owner_only() {
        use std::os::unix::fs::PermissionsExt;
        let (_tmp_path, path) = temp_db("owner");
        fs::write(&path, b"").unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();
        let _store = VaultStore::open(&path).unwrap();
        let mode = fs::metadata(&path).unwrap().permissions().mode() & 0o777;
        assert_eq!(
            mode, 0o600,
            "the umask must not decide who can read the index"
        );
    }

    #[test]
    fn upsert_and_search_find_a_note() {
        let (_tmp_path, path) = temp_db("search");
        let (_tmp_vault, vault) = temp_vault("search");
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&[NoteRow {
                vault_id: root_str(&vault),
                rel_path: "a.md".into(),
                mtime: 1,
                size: 10,
                title: "Widgets".into(),
                body: "The widget is running quickly.".into(),
            }])
            .unwrap();
        let hits = store
            .search_user_text(&root_str(&vault), "widget", 10)
            .unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].rel_path, "a.md");
        assert_eq!(hits[0].title, "Widgets");
        assert!(
            hits[0].snippet.contains("widget"),
            "snippet: {}",
            hits[0].snippet
        );
    }

    #[test]
    fn a_search_is_scoped_to_one_vault() {
        let (_tmp_path, path) = temp_db("scope");
        let (_tmp_vault, vault) = temp_vault("scope_a");
        let mut store = VaultStore::open(&path).unwrap();
        let row = |vault_id: &str, rel: &str| NoteRow {
            vault_id: vault_id.into(),
            rel_path: rel.into(),
            mtime: 1,
            size: 1,
            title: "Same".into(),
            body: "shared token".into(),
        };
        store
            .upsert_batch(&[
                row(&root_str(&vault), "a.md"),
                row("/nonexistent/other-vault", "b.md"),
            ])
            .unwrap();
        let hits = store
            .search_user_text(&root_str(&vault), "shared", 10)
            .unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].rel_path, "a.md");
        // The dead vault's rows are pruned; the live one's are untouched.
        let pruned = store.prune_dead_vaults().unwrap();
        assert_eq!(pruned, 1);
        assert_eq!(store.note_count(&root_str(&vault)).unwrap(), 1);
    }

    #[test]
    fn a_non_canonical_vault_id_is_pruned_once_the_canonical_one_exists() {
        let (_tmp_path, path) = temp_db("prune_alias");
        let (_tmp_vault, vault) = temp_vault("prune_alias");
        let root = std::fs::canonicalize(&vault)
            .expect("the fixture vault canonicalizes")
            .to_string_lossy()
            .into_owned();
        let alias = format!("{root}/");
        write_note(&vault, "a.md", "# A alpha\n[[b]]\n");
        write_note(&vault, "b.md", "# B beta\n");
        let mut store = VaultStore::open(&path).unwrap();

        // An index pass through the alias keys its rows by the canonical
        // spelling, so the prune in the same call keeps them and the reported
        // counts are rows the store still holds.
        let outcome = index_vault(&mut store, &alias).unwrap();
        assert_eq!((outcome.added, outcome.updated, outcome.removed), (2, 0, 0));
        assert_eq!(store.note_count(&root).unwrap(), 2);
        assert_eq!(store.note_count(&alias).unwrap(), 0);
        assert_eq!(store.links_for(&root, "b.md").unwrap().backlinks.len(), 1);
        assert_eq!(store.search_user_text(&root, "alpha", 10).unwrap().len(), 1);

        // Even with the canonical id already indexed, a pass through the alias
        // updates the canonical rows it reports rather than writing rows the
        // prune drops.
        write_note(&vault, "a.md", "# A alpha changed\n[[b]]\n");
        let outcome = index_vault(&mut store, &alias).unwrap();
        assert_eq!((outcome.added, outcome.updated, outcome.removed), (0, 1, 0));
        assert_eq!(store.note_count(&root).unwrap(), 2);
        assert_eq!(store.note_count(&alias).unwrap(), 0);
        assert_eq!(
            store.search_user_text(&root, "changed", 10).unwrap().len(),
            1
        );

        // A row left under the non-canonical spelling is dropped once the
        // canonical spelling is indexed.
        store
            .upsert_batch(&[NoteRow {
                vault_id: alias.clone(),
                rel_path: "stale.md".into(),
                mtime: 1,
                size: 1,
                title: "Stale".into(),
                body: "stale".into(),
            }])
            .unwrap();
        assert_eq!(store.prune_dead_vaults().unwrap(), 1);
        assert_eq!(store.note_count(&alias).unwrap(), 0);
        assert_eq!(store.note_count(&root).unwrap(), 2);
        assert!(
            store
                .links_for(&alias, "b.md")
                .unwrap()
                .backlinks
                .is_empty()
        );

        // A lone non-canonical id is left alone until its canonical twin appears.
        store.clear_vault(&root).unwrap();
        store
            .upsert_batch(&[NoteRow {
                vault_id: alias.clone(),
                rel_path: "a.md".into(),
                mtime: 1,
                size: 1,
                title: "A".into(),
                body: "alpha".into(),
            }])
            .unwrap();
        assert_eq!(store.prune_dead_vaults().unwrap(), 0);
        assert_eq!(store.note_count(&alias).unwrap(), 1);
        index_vault(&mut store, &root).unwrap();
        assert_eq!(store.note_count(&root).unwrap(), 2);
        assert_eq!(store.note_count(&alias).unwrap(), 0);
    }

    #[test]
    fn porter_stemming_matches_a_word_form() {
        let (_tmp_path, path) = temp_db("porter");
        let (_tmp_vault, vault) = temp_vault("porter");
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&[NoteRow {
                vault_id: root_str(&vault),
                rel_path: "a.md".into(),
                mtime: 1,
                size: 1,
                title: "Notes".into(),
                body: "The tests are running.".into(),
            }])
            .unwrap();
        let hits = store
            .search_user_text(&root_str(&vault), "run", 10)
            .unwrap();
        assert_eq!(hits.len(), 1, "prose needs the porter tokenizer");
    }

    #[test]
    fn a_punctuation_only_query_is_not_an_error() {
        let (_tmp_path, path) = temp_db("empty_query");
        let (_tmp_vault, vault) = temp_vault("empty_query");
        let store = VaultStore::open(&path).unwrap();
        let hits = store
            .search_user_text(&root_str(&vault), "!!! ???", 10)
            .unwrap();
        assert!(hits.is_empty());
    }

    #[test]
    fn the_walk_skips_hidden_entries_and_non_markdown() {
        let (_tmp_vault, vault) = temp_vault("walk");
        write_note(&vault, "note.md", "# Heading");
        write_note(&vault, "sub/nested.md", "# Nested");
        write_note(&vault, ".hidden/secret.md", "# Secret");
        write_note(&vault, "top.txt", "not a note");
        let scan = scan_vault(&root_str(&vault));
        let paths: Vec<&str> = scan.notes.iter().map(|n| n.rel_path.as_str()).collect();
        assert_eq!(paths, vec!["note.md", "sub/nested.md"]);
        assert!(!scan.truncated);
    }

    #[test]
    fn the_walk_honors_the_depth_cap() {
        let (_tmp_vault, vault) = temp_vault("depth");
        let mut deep = vault.clone();
        for i in 0..MAX_DEPTH + 1 {
            deep = deep.join(format!("d{i}"));
        }
        fs::create_dir_all(&deep).unwrap();
        fs::write(deep.join("deep.md"), "# Deep").unwrap();
        write_note(&vault, "top.md", "# Top");
        let scan = scan_vault(&root_str(&vault));
        let paths: Vec<&str> = scan.notes.iter().map(|n| n.rel_path.as_str()).collect();
        assert_eq!(
            paths,
            vec!["top.md"],
            "a note past the depth cap is not walked"
        );
    }

    #[test]
    fn the_walk_caps_notes_and_reports_truncation() {
        let (_tmp_vault, vault) = temp_vault("cap");
        for i in 0..3 {
            write_note(&vault, &format!("n{i}.md"), "# N");
        }
        let scan = scan_vault_limited(&root_str(&vault), 2, MAX_DEPTH);
        assert_eq!(scan.notes.len(), 2);
        assert!(
            scan.truncated,
            "the cap must report that a note was left out"
        );
        assert!(!scan_vault_limited(&root_str(&vault), MAX_NOTES, MAX_DEPTH).truncated);
    }

    #[cfg(unix)]
    #[test]
    fn symlinks_out_of_the_vault_are_not_listed_or_indexed() {
        use std::os::unix::fs::symlink;
        let (_tmp_path, path) = temp_db("outside_links");
        let (_tmp_vault, vault) = temp_vault("outside_links");
        let (_tmp_outside, outside) = temp_vault("outside_links_target");
        write_note(&vault, "real.md", "# Real\ninside");
        fs::write(outside.join("secret.md"), "# Secret\nOUTSIDETOKEN").unwrap();
        symlink(outside.join("secret.md"), vault.join("file.md")).unwrap();
        symlink(&outside, vault.join("escape")).unwrap();

        let root = root_str(&vault);
        let scan = scan_vault(&root);
        let paths: Vec<&str> = scan.notes.iter().map(|n| n.rel_path.as_str()).collect();
        assert_eq!(
            paths,
            vec!["real.md"],
            "a link out of the vault is not a note of the vault"
        );
        assert_eq!(scan.outside, 2, "the skipped links are counted, not silent");

        let mut store = VaultStore::open(&path).unwrap();
        let outcome = index_vault(&mut store, &root).unwrap();
        assert_eq!(outcome.outside, 2);
        assert_eq!((outcome.added, outcome.unreadable), (1, 0));
        assert!(
            store
                .search_user_text(&root, "OUTSIDETOKEN", 10)
                .unwrap()
                .is_empty(),
            "text from outside the vault must never reach a search result"
        );
    }

    #[cfg(unix)]
    #[test]
    fn a_symlink_inside_the_vault_lists_its_notes_once() {
        use std::os::unix::fs::symlink;
        let (_tmp_vault, vault) = temp_vault("inside_dir_link");
        write_note(&vault, "old/one.md", "# One");
        write_note(&vault, "old/two.md", "# Two");
        write_note(&vault, "top.md", "# Top");
        // `archive` sorts before `old`; the plain directory must keep its own
        // name, so the alias is the entry the visited set drops.
        symlink("old", vault.join("archive")).unwrap();
        let scan = scan_vault(&root_str(&vault));
        let paths: Vec<&str> = scan.notes.iter().map(|n| n.rel_path.as_str()).collect();
        assert_eq!(paths, vec!["old/one.md", "old/two.md", "top.md"]);
        assert_eq!(scan.outside, 0, "a link that stays inside is not refused");
    }

    #[cfg(unix)]
    #[test]
    fn a_symlink_loop_terminates_and_lists_each_note_once() {
        use std::os::unix::fs::symlink;
        let (_tmp_vault, vault) = temp_vault("link_loop");
        write_note(&vault, "sub/note.md", "# Note");
        symlink("..", vault.join("sub/up")).unwrap();
        symlink(".", vault.join("self")).unwrap();
        let scan = scan_vault(&root_str(&vault));
        let paths: Vec<&str> = scan.notes.iter().map(|n| n.rel_path.as_str()).collect();
        assert_eq!(
            paths,
            vec!["sub/note.md"],
            "a loop must stop at the canonical path, not at the depth cap"
        );
        assert_eq!(scan.outside, 0);
    }

    #[test]
    fn indexing_adds_updates_and_removes_notes() {
        let (_tmp_path, path) = temp_db("index");
        let (_tmp_vault, vault) = temp_vault("index");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        write_note(&vault, "a.md", "# First\nalpha");
        let first = index_vault(&mut store, &root).unwrap();
        assert_eq!((first.added, first.updated, first.removed), (1, 0, 0));
        assert_eq!(store.note_count(&root).unwrap(), 1);
        // Unchanged: nothing re-read, nothing re-written.
        let again = index_vault(&mut store, &root).unwrap();
        assert_eq!((again.added, again.updated, again.removed), (0, 0, 0));
        // Changed size (deterministic across filesystems): re-read.
        write_note(&vault, "a.md", "# First\nalpha and omega");
        let changed = index_vault(&mut store, &root).unwrap();
        assert_eq!((changed.added, changed.updated, changed.removed), (0, 1, 0));
        assert_eq!(
            store.search_user_text(&root, "omega", 10).unwrap().len(),
            1,
            "the updated body must be searchable"
        );
        // Vanished: the row goes with it.
        fs::remove_file(vault.join("a.md")).unwrap();
        let removed = index_vault(&mut store, &root).unwrap();
        assert_eq!((removed.added, removed.updated, removed.removed), (0, 0, 1));
        assert_eq!(store.note_count(&root).unwrap(), 0);
        assert!(
            store
                .search_user_text(&root, "omega", 10)
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn a_truncated_walk_never_prunes_notes_it_did_not_reach() {
        let (_tmp_path, path) = temp_db("truncated");
        let (_tmp_vault, vault) = temp_vault("truncated");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        for i in 0..3 {
            write_note(&vault, &format!("n{i}.md"), &format!("# N{i}"));
        }
        index_vault(&mut store, &root).unwrap();
        assert_eq!(store.note_count(&root).unwrap(), 3);
        // A pass whose walk stopped at one note must not conclude the other
        // two are gone: `index_vault` skips the prune entirely, and search
        // keeps finding every note.
        let outcome = index_vault_limited(&mut store, &root, 1, MAX_DEPTH).unwrap();
        assert!(outcome.truncated);
        assert_eq!(outcome.removed, 0, "a truncated walk must not prune");
        assert_eq!(store.note_count(&root).unwrap(), 3);
        assert_eq!(store.search_user_text(&root, "N2", 10).unwrap().len(), 1);
    }

    #[test]
    fn a_torn_utf8_tail_at_the_cap_is_dropped_not_replaced() {
        let (_tmp_vault, vault) = temp_vault("torn");
        let mut body = vec![b'a'; (MAX_NOTE_BYTES - 1) as usize];
        body.extend_from_slice("é".as_bytes()); // 2 bytes: the read stops after its lead
        fs::write(vault.join("torn.md"), &body).unwrap();
        let path = vault.join("torn.md");
        let (text, truncated) = read_note(&path.to_string_lossy()).unwrap();
        assert!(truncated);
        assert!(
            !text.contains('\u{FFFD}'),
            "a cut sequence must be dropped, not replaced"
        );
        assert_eq!(text.len(), (MAX_NOTE_BYTES - 1) as usize);
    }

    #[test]
    fn complete_trailing_utf8_sequences_survive_the_cap() {
        let cases: &[(&str, &[u8], &str)] = &[
            ("2-byte é", b"hi\xC3\xA9", "hié"),
            ("3-byte 中", b"hi\xE4\xB8\xAD", "hi中"),
            ("4-byte 😀", b"hi\xF0\x9F\x98\x80", "hi😀"),
            ("3-byte with newline", b"hi\xE4\xB8\xAD\n", "hi中\n"),
            ("torn 2-byte", b"hi\xC3", "hi"),
            ("torn 3-byte lead", b"hi\xE4", "hi"),
            ("torn 3-byte 2/3", b"hi\xE4\xB8", "hi"),
            ("torn 4-byte lead", b"hi\xF0", "hi"),
            ("torn 4-byte 2/4", b"hi\xF0\x9F", "hi"),
            ("torn 4-byte 3/4", b"hi\xF0\x9F\x98", "hi"),
            ("ascii before stray continuation bytes", b"a\x80\x80", "a"),
            (
                "ascii before five stray continuation bytes",
                b"a\x80\x80\x80\x80\x80",
                "a",
            ),
            ("only stray continuation bytes", b"\x80\x80\x80\x80\x80", ""),
            (
                "complete sequence before stray continuation",
                b"hi\xE4\xB8\xAD\x80",
                "hi",
            ),
            ("plain ascii", b"hi", "hi"),
        ];
        for (label, input, expected) in cases {
            let got = trim_torn_tail(input.to_vec());
            assert_eq!(got, *expected, "{label}");
            assert!(!got.contains('\u{FFFD}'), "{label}: no replacement glyph");
        }
        // Through the read path too: a short file ending in a complete
        // multibyte sequence with no trailing newline is not clipped.
        let (_guard, vault) = temp_vault("complete_utf8");
        for (name, suffix) in [("two", "é"), ("three", "中"), ("four", "😀")] {
            let rel = format!("{name}.md");
            write_note(&vault, &rel, &format!("hi{suffix}"));
            let (text, truncated) = read_note(&vault.join(&rel).to_string_lossy()).unwrap();
            assert!(!truncated, "{name}");
            assert_eq!(text, format!("hi{suffix}"), "{name}");
        }
    }

    #[test]
    fn the_title_is_the_first_heading_else_the_file_stem() {
        assert_eq!(
            note_title("dir/my-note.md", "# Real Title\nbody"),
            "Real Title"
        );
        assert_eq!(note_title("dir/my-note.md", "\n\n## Later\nbody"), "Later");
        assert_eq!(note_title("dir/my-note.md", "plain body"), "my-note");
        assert_eq!(note_title("dir/my-note.md", ""), "my-note");
    }

    #[test]
    fn a_frontmatter_block_is_not_the_title() {
        // The shape the item was found with: Obsidian's properties block, then
        // the real heading. Without the skip the opening `---` is the first
        // non-empty line and the note is named by its stem.
        assert_eq!(
            note_title(
                "obsidian.md",
                "---\ntitle: A Property\ntags: [x]\n---\n# Real Heading\n\nbody\n"
            ),
            "Real Heading"
        );
        // `...` closes a YAML document too, and a CRLF file carries its `\r`
        // into both delimiter lines.
        assert_eq!(
            note_title(
                "b.md",
                "---\r\ntitle: x\r\n...\r\n# Crlf Heading\r\nbody\r\n"
            ),
            "Crlf Heading"
        );
        // A heading inside the block is the block's, not the note's.
        assert_eq!(
            note_title("c.md", "---\n# Not The Title\n---\nplain body\n"),
            "c"
        );
        // No heading after a closed block still falls back to the stem.
        assert_eq!(note_title("d.md", "---\ntitle: x\n---\nplain body\n"), "d");
        // Unterminated: not frontmatter, so the opening `---` is the body's
        // first non-empty line and the stem names the note, exactly as before.
        assert_eq!(note_title("e.md", "---\ntitle: x\n# Heading\n"), "e");
        // A first line that is not the delimiter changes nothing.
        assert_eq!(note_title("f.md", "text\n---\n# Heading\n"), "f");
        // Only the *first* line can open the block.
        assert_eq!(
            note_title("g.md", "\n---\ntitle: x\n---\n# Heading\n"),
            "g",
            "a leading blank line means the file does not start with the block"
        );
    }

    #[test]
    fn a_frontmatter_note_is_found_and_labelled_by_its_heading() {
        // The item was reported from search results, so this pins what a hit
        // *says* after a real index pass, not just what `note_title` returns.
        let (_tmp_path, path) = temp_db("frontmatter_search");
        let (_tmp_vault, vault) = temp_vault("frontmatter_search");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        write_note(
            &vault,
            "obsidian.md",
            "---\ntitle: A Property\ntags: [x]\n---\n# Real Heading\n\nwidget body\n",
        );
        index_vault(&mut store, &root).unwrap();

        let hits = store.search_user_text(&root, "widget", 10).unwrap();
        assert_eq!(hits.len(), 1);
        assert_eq!(
            hits[0].title, "Real Heading",
            "the hit must be labelled by the heading, not by the stem"
        );
        // The properties block is still ordinary indexed body text — the skip
        // is a label rule, not a second content store.
        assert_eq!(
            store.search_user_text(&root, "property", 10).unwrap().len(),
            1
        );
    }

    fn rows(vault: &str, pairs: &[(&str, &str)]) -> Vec<NoteRow> {
        pairs
            .iter()
            .enumerate()
            .map(|(i, (rel, body))| NoteRow {
                vault_id: vault.to_string(),
                rel_path: (*rel).to_string(),
                mtime: 1 + i as i64,
                size: body.len() as i64,
                title: note_title(rel, body),
                body: (*body).to_string(),
            })
            .collect()
    }

    #[test]
    fn a_note_row_writes_its_edges_and_their_backlink() {
        let (_tmp_path, path) = temp_db("links_write");
        let (_tmp_vault, vault) = temp_vault("links_write");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&rows(
                &root,
                &[
                    ("target.md", "# Target\n"),
                    (
                        "src.md",
                        "# Src\n\nsee [[target]] twice: [[target]] and [[Target|Label]].\n\
                         Also [[target#Part|with a part]].\n",
                    ),
                ],
            ))
            .unwrap();

        let src = store.links_for(&root, "src.md").unwrap();
        assert_eq!(src.outgoing.len(), 4, "one row per occurrence");
        assert_eq!(src.outgoing[0].line, 3);
        assert_eq!(src.outgoing[0].seq, 0);
        assert!(
            src.outgoing
                .iter()
                .all(|link| link.resolved.as_deref() == Some("target.md")),
            "a case-insensitive unique match resolves: {src:?}"
        );
        // A fragment is presentation the table does not store: the query
        // re-derives it from the body, per occurrence.
        assert_eq!(src.outgoing[3].fragment.as_deref(), Some("Part"));
        assert!(
            src.outgoing[..3].iter().all(|link| link.fragment.is_none()),
            "a mention without a heading carries no fragment: {src:?}"
        );
        assert!(src.backlinks.is_empty());
        assert!(src.unresolved.is_empty());

        let target = store.links_for(&root, "target.md").unwrap();
        assert_eq!(target.outgoing.len(), 0);
        assert_eq!(
            target.backlinks.len(),
            4,
            "a backlink is the same edge read in reverse — per occurrence"
        );
        assert_eq!(target.backlinks[0].src, "src.md");
        assert_eq!(target.backlinks[0].line, 3);

        // Re-upserting the source rewrites its edges rather than appending.
        store
            .upsert_batch(&rows(&root, &[("src.md", "# Src\nno links any more\n")]))
            .unwrap();
        assert!(
            store
                .links_for(&root, "src.md")
                .unwrap()
                .outgoing
                .is_empty()
        );
        assert!(
            store
                .links_for(&root, "target.md")
                .unwrap()
                .backlinks
                .is_empty()
        );
    }

    #[test]
    fn an_ambiguous_target_is_unresolved_and_names_its_candidates() {
        let (_tmp_path, path) = temp_db("links_ambiguous");
        let (_tmp_vault, vault) = temp_vault("links_ambiguous");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&rows(
                &root,
                &[
                    ("a/note.md", "# A\n"),
                    ("b/note.md", "# B\n"),
                    ("x.md", "[[note]]\n"),
                ],
            ))
            .unwrap();

        let x = store.links_for(&root, "x.md").unwrap();
        assert_eq!(x.outgoing.len(), 1);
        assert_eq!(
            x.outgoing[0].resolved, None,
            "a shared stem is never picked"
        );
        assert_eq!(
            x.unresolved,
            vec![BrokenLink {
                target: "note".into(),
                line: 1,
                candidates: vec!["a/note.md".into(), "b/note.md".into()],
            }]
        );
        assert!(
            store
                .links_for(&root, "a/note.md")
                .unwrap()
                .backlinks
                .is_empty(),
            "neither candidate claims the edge"
        );
    }

    #[test]
    fn a_graph_node_is_every_indexed_note_even_without_edges() {
        let (_tmp_path, path) = temp_db("graph_nodes");
        let (_tmp_vault, vault) = temp_vault("graph_nodes");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&rows(
                &root,
                &[
                    ("z.md", "# Zeta\n"),
                    ("a/b.md", "# Bee\n"),
                    ("solo.md", "# Alone\n"),
                ],
            ))
            .unwrap();

        let graph = store.graph(&root).unwrap();
        let nodes: Vec<(&str, &str, bool)> = graph
            .nodes
            .iter()
            .map(|node| (node.id.as_str(), node.label.as_str(), node.ghost))
            .collect();
        assert_eq!(
            nodes,
            vec![
                ("a/b.md", "Bee", false),
                ("solo.md", "Alone", false),
                ("z.md", "Zeta", false),
            ],
            "nodes are the indexed notes by path, titled by the index"
        );
        assert!(graph.edges.is_empty(), "no links, no edges");
        assert!(!graph.truncated);
    }

    #[test]
    fn mentions_aggregate_per_pair_and_ghosts_stand_for_unresolved_targets() {
        let (_tmp_path, path) = temp_db("graph_edges");
        let (_tmp_vault, vault) = temp_vault("graph_edges");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&rows(
                &root,
                &[
                    ("a.md", "# A\n[[b]] [[b|alias]] [[Missing]]\n"),
                    ("b.md", "# B\n[[a]]\n"),
                    ("c.md", "# C\n[[a#frag]]\n"),
                ],
            ))
            .unwrap();

        let graph = store.graph(&root).unwrap();
        let edges: Vec<(&str, &str, i64, bool)> = graph
            .edges
            .iter()
            .map(|edge| (edge.src.as_str(), edge.dst.as_str(), edge.count, edge.ghost))
            .collect();
        assert_eq!(
            edges,
            vec![
                ("a.md", "b.md", 2, false),
                ("b.md", "a.md", 1, false),
                ("c.md", "a.md", 1, false),
                ("a.md", "ghost:Missing", 1, true),
            ],
            "counts aggregate occurrences; heaviest first, then by name, resolved before ghost"
        );

        let ghosts: Vec<(&str, &str, bool)> = graph
            .nodes
            .iter()
            .filter(|node| node.ghost)
            .map(|node| (node.id.as_str(), node.label.as_str(), node.ghost))
            .collect();
        assert_eq!(ghosts, vec![("ghost:Missing", "Missing", true)]);
        assert!(!graph.truncated);
    }

    #[test]
    fn a_self_reference_is_an_ordinary_edge() {
        let (_tmp_path, path) = temp_db("graph_self");
        let (_tmp_vault, vault) = temp_vault("graph_self");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&rows(&root, &[("Self.md", "# Self\n[[Self]]\n")]))
            .unwrap();

        let graph = store.graph(&root).unwrap();
        assert_eq!(
            graph.edges,
            vec![GraphEdge {
                src: "Self.md".into(),
                dst: "Self.md".into(),
                count: 1,
                ghost: false,
            }],
            "the query reports the fact; dropping the loop is the drawing's job"
        );
    }

    #[test]
    fn a_graph_cap_truncates_and_drops_edges_without_a_ghost() {
        let (_tmp_path, path) = temp_db("graph_capped");
        let (_tmp_vault, vault) = temp_vault("graph_capped");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&rows(
                &root,
                &[
                    ("a.md", "# A\n[[b]] [[b|alias]] [[Missing]]\n"),
                    ("b.md", "# B\n[[a]]\n"),
                ],
            ))
            .unwrap();

        let graph = store.graph_limited(&root, 1, 0).unwrap();
        assert!(graph.truncated, "both classes and the ghost set overflowed");
        assert_eq!(graph.edges.len(), 1, "one edge per class at most");
        assert_eq!(graph.edges[0].count, 2, "the heaviest row survives");
        assert!(
            !graph.edges.iter().any(|edge| edge.ghost),
            "an edge needs its ghost node, and the ghost cap was zero"
        );
        assert!(!graph.nodes.iter().any(|node| node.ghost));
    }

    #[test]
    fn an_empty_vault_has_an_empty_graph() {
        let (_tmp_path, path) = temp_db("graph_empty");
        let (_tmp_vault, vault) = temp_vault("graph_empty");
        let root = root_str(&vault);
        let store = VaultStore::open(&path).unwrap();

        let graph = store.graph(&root).unwrap();
        assert_eq!(
            graph,
            VaultGraph {
                nodes: Vec::new(),
                edges: Vec::new(),
                truncated: false,
            }
        );
    }

    #[test]
    fn a_cleared_vault_returns_no_edges() {
        let (_tmp_path, path) = temp_db("graph_cleared");
        let (_tmp_vault, vault) = temp_vault("graph_cleared");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&rows(&root, &[("a.md", "# A\n[[b]]\n"), ("b.md", "# B\n")]))
            .unwrap();
        assert_eq!(store.graph(&root).unwrap().edges.len(), 1);

        store.clear_vault(&root).unwrap();
        let graph = store.graph(&root).unwrap();
        assert!(graph.nodes.is_empty());
        assert!(graph.edges.is_empty(), "a note that vanished is gone");
    }

    #[test]
    fn resolve_target_answers_a_clicked_mention_from_the_same_rules() {
        let (_tmp_path, path) = temp_db("links_resolve");
        let (_tmp_vault, vault) = temp_vault("links_resolve");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&rows(
                &root,
                &[
                    ("a/dup.md", "# A\n"),
                    ("b/dup.md", "# B\n"),
                    ("Note.md", "# Note\n"),
                ],
            ))
            .unwrap();

        assert_eq!(
            store.resolve_target(&root, "Note").unwrap(),
            crate::links::Resolution::Resolved("Note.md".into()),
            "exact case wins"
        );
        assert_eq!(
            store.resolve_target(&root, "note").unwrap(),
            crate::links::Resolution::Resolved("Note.md".into()),
            "a unique case-insensitive match still resolves"
        );
        assert_eq!(
            store.resolve_target(&root, "a/dup").unwrap(),
            crate::links::Resolution::Resolved("a/dup.md".into()),
            "a target with / names a path"
        );
        assert_eq!(
            store.resolve_target(&root, "dup").unwrap(),
            crate::links::Resolution::Ambiguous(vec!["a/dup.md".into(), "b/dup.md".into()])
        );
        assert_eq!(
            store.resolve_target(&root, "ghost").unwrap(),
            crate::links::Resolution::Missing
        );
    }

    #[test]
    fn the_pass_resolves_a_stub_that_appears_and_releases_one_that_vanishes() {
        let (_tmp_vault, vault) = temp_vault("links_move");
        let root = root_str(&vault);
        let (_tmp_db_move, db) = temp_db("links_move");
        let mut store = VaultStore::open(&db).unwrap();
        write_note(&vault, "x.md", "# X\nsee [[later]] and [[gone]]\n");
        write_note(&vault, "gone.md", "# Gone\n");
        index_vault(&mut store, &root).unwrap();
        let before = store.links_for(&root, "x.md").unwrap();
        assert_eq!(before.outgoing[1].resolved.as_deref(), Some("gone.md"));

        // A stub appears. Nothing re-read x.md — its file did not change — so
        // the pass itself has to re-derive the edge.
        write_note(&vault, "later.md", "# Later\n");
        index_vault(&mut store, &root).unwrap();
        let after = store.links_for(&root, "x.md").unwrap();
        assert_eq!(after.outgoing[0].resolved.as_deref(), Some("later.md"));
        assert_eq!(
            store.links_for(&root, "later.md").unwrap().backlinks.len(),
            1
        );

        // A target that vanishes loses its resolution; the occurrence stays.
        fs::remove_file(vault.join("gone.md")).unwrap();
        index_vault(&mut store, &root).unwrap();
        let final_links = store.links_for(&root, "x.md").unwrap();
        assert_eq!(final_links.outgoing[1].resolved, None);
        assert_eq!(final_links.outgoing[1].target, "gone");
        assert_eq!(final_links.unresolved.len(), 1);
    }

    #[test]
    fn a_mid_loop_failure_leaves_no_partial_resolutions() {
        let (_tmp_path, path) = temp_db("links_tx");
        let (_tmp_vault, vault) = temp_vault("links_tx");
        let root = root_str(&vault);
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&rows(
                &root,
                &[("a.md", "# A\n[[later]]\n"), ("z.md", "# Z\n[[later]]\n")],
            ))
            .unwrap();
        assert!(
            store.links_for(&root, "a.md").unwrap().outgoing[0]
                .resolved
                .is_none()
        );
        store
            .upsert_batch(&rows(&root, &[("later.md", "# Later\n")]))
            .unwrap();

        // Fail the second update (sorted by src, z.md comes after a.md). Without
        // one transaction, a.md's resolution has already committed when z.md
        // aborts, leaving the vault partially re-resolved forever.
        store
            .conn
            .execute_batch(
                "CREATE TRIGGER fail_z BEFORE UPDATE ON links
                 WHEN old.src = 'z.md'
                 BEGIN SELECT RAISE(ABORT, 'forced mid-loop failure'); END;",
            )
            .unwrap();
        assert!(store.reresolve_links(&root).is_err());
        assert_eq!(
            store.links_for(&root, "a.md").unwrap().outgoing[0].resolved,
            None,
            "a.md's update must roll back with the failed transaction"
        );
        assert_eq!(
            store.links_for(&root, "z.md").unwrap().outgoing[0].resolved,
            None
        );

        store.conn.execute_batch("DROP TRIGGER fail_z;").unwrap();
        assert_eq!(store.reresolve_links(&root).unwrap(), 2);
        assert_eq!(
            store.links_for(&root, "a.md").unwrap().outgoing[0]
                .resolved
                .as_deref(),
            Some("later.md")
        );
        assert_eq!(
            store.links_for(&root, "z.md").unwrap().outgoing[0]
                .resolved
                .as_deref(),
            Some("later.md")
        );
    }

    #[test]
    fn a_second_note_with_the_same_stem_stops_a_resolved_link() {
        let (_tmp_vault, vault) = temp_vault("links_stem");
        let root = root_str(&vault);
        let (_tmp_db_stem, db) = temp_db("links_stem");
        let mut store = VaultStore::open(&db).unwrap();
        write_note(&vault, "a/note.md", "# A\n");
        write_note(&vault, "x.md", "# X\n[[note]]\n");
        index_vault(&mut store, &root).unwrap();
        assert_eq!(
            store.links_for(&root, "x.md").unwrap().outgoing[0]
                .resolved
                .as_deref(),
            Some("a/note.md")
        );

        // The stem is shared now, so the edge must stop resolving rather than
        // keep pointing at whichever note happened to be there first.
        write_note(&vault, "b/note.md", "# B\n");
        index_vault(&mut store, &root).unwrap();
        let links = store.links_for(&root, "x.md").unwrap();
        assert_eq!(links.outgoing[0].resolved, None);
        assert_eq!(
            links.unresolved[0].candidates,
            vec!["a/note.md".to_string(), "b/note.md".to_string()]
        );
    }

    #[test]
    fn a_removed_note_takes_its_own_edges_and_clear_vault_takes_the_rest() {
        let (_tmp_vault, vault) = temp_vault("links_remove");
        let root = root_str(&vault);
        let (_tmp_db_remove, db) = temp_db("links_remove");
        let mut store = VaultStore::open(&db).unwrap();
        write_note(&vault, "x.md", "# X\n[[y]]\n");
        write_note(&vault, "y.md", "# Y\n");
        index_vault(&mut store, &root).unwrap();
        assert_eq!(store.links_for(&root, "y.md").unwrap().backlinks.len(), 1);

        fs::remove_file(vault.join("x.md")).unwrap();
        index_vault(&mut store, &root).unwrap();
        assert!(
            store.links_for(&root, "y.md").unwrap().backlinks.is_empty(),
            "the edge went with its source"
        );
        assert!(store.links_for(&root, "x.md").unwrap().outgoing.is_empty());

        store.clear_vault(&root).unwrap();
        assert!(store.links_for(&root, "y.md").unwrap().outgoing.is_empty());

        // A dead vault root takes its links too.
        let dead = "/nonexistent/vault-root-for-links";
        store
            .upsert_batch(&rows(dead, &[("a.md", "# A\n[[b]]\n"), ("b.md", "# B\n")]))
            .unwrap();
        assert_eq!(store.links_for(dead, "b.md").unwrap().backlinks.len(), 1);
        store.prune_dead_vaults().unwrap();
        assert!(store.links_for(dead, "b.md").unwrap().backlinks.is_empty());
    }

    #[test]
    fn a_mid_delete_failure_leaves_no_orphaned_link_rows() {
        let (_tmp_vault, vault) = temp_vault("links_remove_tx");
        let root = root_str(&vault);
        let (_tmp_db_remove_tx, db) = temp_db("links_remove_tx");
        let mut store = VaultStore::open(&db).unwrap();
        store
            .upsert_batch(&rows(&root, &[("x.md", "# X\n[[y]]\n"), ("y.md", "# Y\n")]))
            .unwrap();

        // Abort the links delete for x.md after its notes row would have gone.
        // Without one transaction the notes row commits first, leaving x.md's
        // edge orphaned with no note row and no later pass able to find it.
        store
            .conn
            .execute_batch(
                "CREATE TRIGGER fail_links_x BEFORE DELETE ON links
                 WHEN old.src = 'x.md'
                 BEGIN SELECT RAISE(ABORT, 'forced mid-delete failure'); END;",
            )
            .unwrap();
        assert!(store.remove_missing(&root, &["y.md".to_string()]).is_err());
        assert_eq!(
            store.note_count(&root).unwrap(),
            2,
            "the notes delete must roll back with the failed transaction"
        );
        assert_eq!(
            store.links_for(&root, "y.md").unwrap().backlinks.len(),
            1,
            "x.md's edge stays attached to a note that still exists"
        );
        let orphan_links: i64 = store
            .conn
            .query_row(
                "SELECT COUNT(*) FROM links l WHERE l.vault_id = ?1
                   AND NOT EXISTS (SELECT 1 FROM notes n
                                   WHERE n.vault_id = l.vault_id AND n.rel_path = l.src)",
                params![root.as_str()],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(orphan_links, 0, "no link row outlives its source note");

        store
            .conn
            .execute_batch("DROP TRIGGER fail_links_x;")
            .unwrap();
        assert_eq!(
            store.remove_missing(&root, &["y.md".to_string()]).unwrap(),
            1
        );
        assert_eq!(store.note_count(&root).unwrap(), 1);
        assert!(store.links_for(&root, "y.md").unwrap().backlinks.is_empty());
        assert!(store.links_for(&root, "x.md").unwrap().outgoing.is_empty());
    }

    #[test]
    fn a_mid_vault_drop_failure_leaves_no_orphaned_link_rows() {
        let (_tmp_path, path) = temp_db("links_drop_tx");
        let mut store = VaultStore::open(&path).unwrap();
        let dead = "/nonexistent/vault-root-for-links-tx";
        store
            .upsert_batch(&rows(dead, &[("x.md", "# X\n[[y]]\n"), ("y.md", "# Y\n")]))
            .unwrap();
        store
            .conn
            .execute_batch(
                "CREATE TRIGGER fail_links_vault BEFORE DELETE ON links
                 WHEN old.vault_id = '/nonexistent/vault-root-for-links-tx'
                 BEGIN SELECT RAISE(ABORT, 'forced mid-vault failure'); END;",
            )
            .unwrap();
        assert!(store.prune_dead_vaults().is_err());
        assert_eq!(
            store.note_count(dead).unwrap(),
            2,
            "a failed vault drop keeps the notes with their links, not links alone"
        );
        assert_eq!(store.links_for(dead, "y.md").unwrap().backlinks.len(), 1);

        store
            .conn
            .execute_batch("DROP TRIGGER fail_links_vault;")
            .unwrap();
        assert_eq!(store.prune_dead_vaults().unwrap(), 2);
        assert_eq!(store.note_count(dead).unwrap(), 0);
        assert!(store.links_for(dead, "y.md").unwrap().backlinks.is_empty());
    }

    #[test]
    fn the_schema_bump_rebuilds_the_derived_tables() {
        // A version-1 store: notes, no links.
        let (_tmp_path, path) = temp_db("links_bump");
        let (_tmp_vault, vault) = temp_vault("links_bump");
        let root = root_str(&vault);
        let conn = Connection::open(&path).unwrap();
        conn.execute_batch(
            "CREATE TABLE notes (
                 vault_id TEXT NOT NULL, rel_path TEXT NOT NULL, mtime INTEGER NOT NULL,
                 size INTEGER NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL,
                 PRIMARY KEY (vault_id, rel_path));
             CREATE VIRTUAL TABLE notes_fts USING fts5(
                 title, body, content=notes, content_rowid=rowid, tokenize='porter unicode61');
             PRAGMA user_version=1;",
        )
        .unwrap();
        conn.execute(
            "INSERT INTO notes (vault_id, rel_path, mtime, size, title, body)
             VALUES (?1, 'a.md', 1, 1, 'A', '[[b]]')",
            params![root],
        )
        .unwrap();
        drop(conn);

        let mut store = VaultStore::open(&path).unwrap();
        let version: i64 = store
            .conn
            .pragma_query_value(None, "user_version", |row| row.get(0))
            .unwrap();
        assert_eq!(version, 2, "the bump is recorded");
        assert_eq!(
            store.note_count(&root).unwrap(),
            0,
            "the derived tables are rebuilt, not migrated: the next pass re-reads the vault"
        );
        // The links table is queryable (and the pass repopulates both sides).
        write_note(&vault, "a.md", "# A\n[[b]]\n");
        write_note(&vault, "b.md", "# B\n");
        index_vault(&mut store, &root).unwrap();
        assert_eq!(store.links_for(&root, "b.md").unwrap().backlinks.len(), 1);
    }

    #[test]
    fn clear_vault_forgets_only_that_vault() {
        let (_tmp_path, path) = temp_db("clear");
        let (_tmp_vault, vault) = temp_vault("clear");
        let mut store = VaultStore::open(&path).unwrap();
        store
            .upsert_batch(&[
                NoteRow {
                    vault_id: root_str(&vault),
                    rel_path: "a.md".into(),
                    mtime: 1,
                    size: 1,
                    title: "A".into(),
                    body: "alpha".into(),
                },
                NoteRow {
                    vault_id: "/nonexistent/other".into(),
                    rel_path: "b.md".into(),
                    mtime: 1,
                    size: 1,
                    title: "B".into(),
                    body: "alpha".into(),
                },
            ])
            .unwrap();
        store.clear_vault(&root_str(&vault)).unwrap();
        assert_eq!(store.note_count(&root_str(&vault)).unwrap(), 0);
        assert_eq!(store.note_count("/nonexistent/other").unwrap(), 1);
    }

    // ── Note editing: the single-note read/write path ────────────────────

    #[test]
    fn a_vault_note_round_trips_through_read_and_write() {
        let (_tmp_vault, vault) = temp_vault("note_round_trip");
        write_note(&vault, "note.md", "# One\n\nbody\n");
        let root = root_str(&vault);

        let loaded = read_vault_note(&root, "note.md").unwrap();
        assert_eq!(loaded.text, "# One\n\nbody\n");
        assert!(!loaded.truncated);
        assert!(!loaded.crlf);

        let stamp = write_vault_note(&root, "note.md", "# Two\n", Some(loaded.stamp)).unwrap();
        let reread = read_vault_note(&root, "note.md").unwrap();
        assert_eq!(reread.text, "# Two\n");
        assert_eq!(
            reread.stamp, stamp,
            "the write's stamp must be the file's current one"
        );
        assert_eq!(
            scan_vault(&root).notes.len(),
            1,
            "the hidden temp file must not survive the write"
        );
    }

    #[test]
    fn a_stale_stamp_refuses_a_save_and_a_forced_one_goes_through() {
        let (_tmp_vault, vault) = temp_vault("note_stale");
        write_note(&vault, "note.md", "first");
        let root = root_str(&vault);
        let loaded = read_vault_note(&root, "note.md").unwrap();

        // Someone else edited the file (a different size guarantees the
        // stamp differs even on a coarse-grained filesystem).
        write_note(&vault, "note.md", "second, longer");
        let error = write_vault_note(&root, "note.md", "mine", Some(loaded.stamp)).unwrap_err();
        assert_eq!(error, NoteError::ChangedOnDisk);
        assert_eq!(error.code(), "changed_on_disk");
        assert_eq!(
            fs::read_to_string(vault.join("note.md")).unwrap(),
            "second, longer",
            "a refused save must leave the other writer's content alone"
        );

        let stamp = write_vault_note(&root, "note.md", "mine", None).unwrap();
        assert_eq!(read_vault_note(&root, "note.md").unwrap().stamp, stamp);
    }

    #[test]
    fn a_note_edited_during_a_save_is_not_overwritten() {
        let (_tmp_vault, vault) = temp_vault("note_race");
        write_note(&vault, "note.md", "first");
        let root = root_str(&vault);
        let loaded = read_vault_note(&root, "note.md").unwrap();
        let path = vault.join("note.md");
        let external = path.clone();
        file::before_restat_once(move || {
            fs::write(&external, "external edit, longer").unwrap();
        });
        let error = write_vault_note(&root, "note.md", "mine", Some(loaded.stamp)).unwrap_err();
        assert_eq!(error, NoteError::ChangedOnDisk);
        assert_eq!(
            fs::read_to_string(&path).unwrap(),
            "external edit, longer",
            "an external edit landing before the final recheck must survive"
        );
        let temporary: Vec<_> = fs::read_dir(&vault)
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .filter(|name| name.to_string_lossy().starts_with(".gpty-write-"))
            .collect();
        assert!(temporary.is_empty(), "{temporary:?}");
    }

    #[test]
    fn note_paths_must_stay_in_the_vault_vocabulary() {
        let (_tmp_vault, vault) = temp_vault("note_paths");
        write_note(&vault, "note.md", "x");
        let root = root_str(&vault);
        // Every path the walk could never have produced: escaping, absolute,
        // hidden at either level, or not Markdown.
        for rel in [
            "",
            "../escape.md",
            "sub/../../escape.md",
            "/etc/notes.md",
            ".hidden.md",
            "sub/.hidden.md",
            "note.txt",
            "..",
        ] {
            assert_eq!(
                read_vault_note(&root, rel).unwrap_err(),
                NoteError::BadPath(rel.to_string()),
                "the read must refuse {rel:?}"
            );
            assert_eq!(
                write_vault_note(&root, rel, "x", None).unwrap_err(),
                NoteError::BadPath(rel.to_string()),
                "the write must refuse {rel:?}"
            );
        }
        // The vault sits one level inside its guard, so the file "../escape.md"
        // would have written is the guard's own `escape.md` — not a shared one.
        assert!(
            !_tmp_vault.path().join("escape.md").exists(),
            "no refused path may have created a file"
        );
    }

    #[test]
    fn a_write_refuses_a_directory_and_a_missing_note_and_oversized_content() {
        let (_tmp_vault, vault) = temp_vault("note_refuse");
        fs::create_dir_all(vault.join("dir.md")).unwrap();
        write_note(&vault, "note.md", "x");
        let root = root_str(&vault);

        assert_eq!(
            read_vault_note(&root, "dir.md").unwrap_err(),
            NoteError::NotFound,
            "a directory is not a note to read"
        );
        assert_eq!(
            write_vault_note(&root, "dir.md", "x", None).unwrap_err(),
            NoteError::NotFound
        );
        assert_eq!(
            write_vault_note(&root, "new.md", "x", None).unwrap_err(),
            NoteError::NotFound,
            "editing never creates a note"
        );

        let huge = "x".repeat(MAX_NOTE_BYTES as usize + 1);
        assert_eq!(
            write_vault_note(&root, "note.md", &huge, None).unwrap_err(),
            NoteError::TooLarge(MAX_NOTE_BYTES as usize + 1)
        );
        assert_eq!(fs::read_to_string(vault.join("note.md")).unwrap(), "x");
    }

    #[cfg(unix)]
    #[test]
    fn a_symlink_out_of_the_vault_is_neither_read_nor_written() {
        let (_tmp_vault, vault) = temp_vault("note_symlink_out");
        let (_tmp_outside, outside) = temp_vault("note_symlink_target");
        fs::write(outside.join("secret.md"), "outside").unwrap();
        std::os::unix::fs::symlink(outside.join("secret.md"), vault.join("link.md")).unwrap();
        let root = root_str(&vault);

        assert_eq!(
            read_vault_note(&root, "link.md").unwrap_err(),
            NoteError::Outside,
            "a read must not answer a file the vault does not contain"
        );
        assert_eq!(
            write_vault_note(&root, "link.md", "changed", None).unwrap_err(),
            NoteError::Outside
        );
        assert_eq!(
            fs::read_to_string(outside.join("secret.md")).unwrap(),
            "outside",
            "the file the link points at must be untouched"
        );
    }

    #[cfg(unix)]
    #[test]
    fn a_symlink_inside_the_vault_is_written_through() {
        let (_tmp_vault, vault) = temp_vault("note_symlink_in");
        write_note(&vault, "real.md", "one");
        std::os::unix::fs::symlink("real.md", vault.join("alias.md")).unwrap();
        let root = root_str(&vault);

        let loaded = read_vault_note(&root, "alias.md").unwrap();
        assert_eq!(loaded.text, "one");
        write_vault_note(&root, "alias.md", "two", Some(loaded.stamp)).unwrap();
        assert_eq!(fs::read_to_string(vault.join("real.md")).unwrap(), "two");
        assert!(
            fs::symlink_metadata(vault.join("alias.md"))
                .unwrap()
                .file_type()
                .is_symlink(),
            "the write replaces the target, not the link"
        );
    }

    #[cfg(unix)]
    #[test]
    fn a_write_keeps_the_notes_mode() {
        use std::os::unix::fs::PermissionsExt;
        let (_tmp_vault, vault) = temp_vault("note_mode");
        write_note(&vault, "note.md", "x");
        let path = vault.join("note.md");
        fs::set_permissions(&path, fs::Permissions::from_mode(0o640)).unwrap();
        let root = root_str(&vault);

        let loaded = read_vault_note(&root, "note.md").unwrap();
        write_vault_note(&root, "note.md", "y", Some(loaded.stamp)).unwrap();
        let mode = fs::metadata(&path).unwrap().permissions().mode() & 0o777;
        assert_eq!(
            mode, 0o640,
            "the replacement must keep the note's mode, not the umask's"
        );
    }

    #[test]
    fn a_note_can_be_created_but_never_over_an_existing_entry() {
        let (_tmp_vault, vault) = temp_vault("note_create");
        let root = root_str(&vault);

        let stamp = create_vault_note(&root, "fresh.md", "# Fresh\n").unwrap();
        let loaded = read_vault_note(&root, "fresh.md").unwrap();
        assert_eq!(loaded.text, "# Fresh\n");
        assert_eq!(
            loaded.stamp, stamp,
            "the create answers the new file's stamp"
        );
        assert_eq!(
            create_vault_note(&root, "fresh.md", "clobber").unwrap_err(),
            NoteError::Exists,
            "a create must never replace an existing note"
        );
        assert_eq!(
            fs::read_to_string(vault.join("fresh.md")).unwrap(),
            "# Fresh\n"
        );

        fs::create_dir_all(vault.join("sub")).unwrap();
        create_vault_note(&root, "sub/nested.md", "nested").unwrap();
        assert_eq!(
            fs::read_to_string(vault.join("sub/nested.md")).unwrap(),
            "nested"
        );

        // The walk's vocabulary and an existing directory apply unchanged.
        assert_eq!(
            create_vault_note(&root, "sub/deeper/x.md", "x").unwrap_err(),
            NoteError::BadPath("sub/deeper/x.md: its directory does not exist".into())
        );
        assert_eq!(
            create_vault_note(&root, ".hidden.md", "x").unwrap_err(),
            NoteError::BadPath(".hidden.md".into())
        );
        assert_eq!(
            create_vault_note(&root, "notes.txt", "x").unwrap_err(),
            NoteError::BadPath("notes.txt".into())
        );
        fs::create_dir_all(vault.join("dir.md")).unwrap();
        assert_eq!(
            create_vault_note(&root, "dir.md", "x").unwrap_err(),
            NoteError::Exists,
            "a directory is not a note to create over"
        );
        assert!(!vault.join("sub").join("deeper").exists());
    }

    #[test]
    fn deleting_a_note_removes_the_entry_and_nothing_else() {
        let (_tmp_vault, vault) = temp_vault("note_delete");
        write_note(&vault, "note.md", "x");
        write_note(&vault, "other.md", "y");
        fs::create_dir_all(vault.join("dir.md")).unwrap();
        let root = root_str(&vault);

        delete_vault_note(&root, "note.md").unwrap();
        assert!(!vault.join("note.md").exists());
        assert_eq!(
            fs::read_to_string(vault.join("other.md")).unwrap(),
            "y",
            "only the named note goes"
        );
        assert_eq!(
            delete_vault_note(&root, "note.md").unwrap_err(),
            NoteError::NotFound
        );
        assert_eq!(
            delete_vault_note(&root, "dir.md").unwrap_err(),
            NoteError::NotFound,
            "a directory is not a note to delete"
        );
        assert_eq!(
            delete_vault_note(&root, "gone/note.md").unwrap_err(),
            NoteError::NotFound,
            "a vanished parent directory means the entry is already absent"
        );
        fs::write(vault.join("plain.md"), "not a directory").unwrap();
        assert_eq!(
            delete_vault_note(&root, "plain.md/note.md").unwrap_err(),
            NoteError::NotFound,
            "a parent that is not a directory contains no note"
        );
        for rel in [".hidden.md", "../escape.md", "/x.md", "x.txt"] {
            assert_eq!(
                delete_vault_note(&root, rel).unwrap_err(),
                NoteError::BadPath(rel.to_string()),
                "the delete must refuse {rel:?}"
            );
        }
    }

    #[test]
    fn renaming_moves_the_note_and_refuses_an_existing_destination() {
        let (_tmp_vault, vault) = temp_vault("note_rename");
        write_note(&vault, "a.md", "content");
        write_note(&vault, "b.md", "other");
        let root = root_str(&vault);

        assert_eq!(
            rename_vault_note(&root, "a.md", "sub/moved.md").unwrap_err(),
            NoteError::BadPath("sub/moved.md: its directory does not exist".into()),
            "a rename never creates directories"
        );
        fs::create_dir_all(vault.join("sub")).unwrap();
        rename_vault_note(&root, "a.md", "sub/moved.md").unwrap();
        assert!(!vault.join("a.md").exists());
        assert_eq!(
            fs::read_to_string(vault.join("sub").join("moved.md")).unwrap(),
            "content"
        );

        assert_eq!(
            rename_vault_note(&root, "sub/moved.md", "b.md").unwrap_err(),
            NoteError::Exists,
            "a rename must never replace an existing note"
        );
        assert_eq!(fs::read_to_string(vault.join("b.md")).unwrap(), "other");
        assert_eq!(
            rename_vault_note(&root, "missing.md", "x.md").unwrap_err(),
            NoteError::NotFound
        );
        assert_eq!(
            rename_vault_note(&root, "gone/note.md", "x.md").unwrap_err(),
            NoteError::NotFound,
            "a vanished source parent means the note is already absent"
        );
        fs::write(vault.join("plain.md"), "not a directory").unwrap();
        assert_eq!(
            rename_vault_note(&root, "plain.md/note.md", "x.md").unwrap_err(),
            NoteError::NotFound,
            "a source parent that is not a directory contains no note"
        );
        assert!(
            !vault.join("x.md").exists(),
            "a refused rename leaves no claim behind"
        );
    }

    #[test]
    fn a_rename_rewrites_only_the_mentions_that_resolved_to_the_note() {
        let (_tmp_vault, vault) = temp_vault("link_rewrite");
        write_note(&vault, "sub/old.md", "# Old\n");
        write_note(&vault, "other.md", "# Other\n");
        write_note(
            &vault,
            "src.md",
            "See [[old]], [[OLD]], [[sub/old]], [[sub/old.md|label]], [[sub/old#Part]], [[other]].\n",
        );
        write_note(
            &vault,
            "code.md",
            "`[[old]]`\n\n```\n[[old]]\n```\n\nescaped \\[[old]]\n",
        );
        fs::create_dir_all(vault.join("moved")).unwrap();
        let root = root_str(&vault);
        rename_vault_note(&root, "sub/old.md", "moved/new.md").unwrap();

        let plan = preview_link_rewrite(&root, "sub/old.md", "moved/new.md", false).unwrap();
        assert_eq!(plan.files, 1, "only src.md mentions the note");
        assert_eq!(plan.mentions, 5);
        assert_eq!(plan.skipped, 0);
        assert!(!plan.truncated);

        let done = rewrite_links_after_rename(&root, "sub/old.md", "moved/new.md", false).unwrap();
        assert_eq!(done, plan);
        assert_eq!(
            fs::read_to_string(vault.join("src.md")).unwrap(),
            "See [[new]], [[new]], [[moved/new]], [[moved/new.md|label]], [[moved/new#Part]], [[other]].\n"
        );
        assert_eq!(
            fs::read_to_string(vault.join("code.md")).unwrap(),
            "`[[old]]`\n\n```\n[[old]]\n```\n\nescaped \\[[old]]\n",
            "a code span, a fence and an escaped opener are not links"
        );
    }

    #[test]
    fn a_rename_leaves_an_ambiguous_stem_and_the_notes_own_text_alone() {
        let (_tmp_vault, vault) = temp_vault("link_rewrite_ambiguous");
        write_note(&vault, "a/note.md", "self [[a/note]]\n");
        write_note(&vault, "b/note.md", "# B\n");
        write_note(&vault, "src.md", "[[note]] and [[a/note]]\n");
        let root = root_str(&vault);
        rename_vault_note(&root, "a/note.md", "renamed.md").unwrap();

        let plan = preview_link_rewrite(&root, "a/note.md", "renamed.md", false).unwrap();
        assert_eq!(plan.files, 1);
        assert_eq!(
            plan.mentions, 1,
            "the bare stem was ambiguous, never a backlink"
        );
        rewrite_links_after_rename(&root, "a/note.md", "renamed.md", false).unwrap();
        assert_eq!(
            fs::read_to_string(vault.join("src.md")).unwrap(),
            "[[note]] and [[renamed]]\n"
        );
        assert_eq!(
            fs::read_to_string(vault.join("renamed.md")).unwrap(),
            "self [[a/note]]\n",
            "the renamed note's own buffer is not rewritten"
        );
    }

    #[test]
    fn a_rename_rewrites_the_notes_own_mentions_when_the_caller_includes_it() {
        let (_tmp_vault, vault) = temp_vault("link_rewrite_self");
        write_note(
            &vault,
            "old.md",
            "# Old\r\n\r\nSelf [[old]] and [[old|me]] and [[other]].\r\n",
        );
        write_note(&vault, "other.md", "# Other\n");
        let root = root_str(&vault);
        rename_vault_note(&root, "old.md", "new.md").unwrap();

        let excluded = preview_link_rewrite(&root, "old.md", "new.md", false).unwrap();
        assert_eq!(
            excluded.files, 0,
            "a caller with unsaved work excludes its own note"
        );
        assert!(excluded.renamed_note.is_none());

        let plan = preview_link_rewrite(&root, "old.md", "new.md", true).unwrap();
        assert_eq!(plan.files, 1);
        assert_eq!(plan.mentions, 2);
        assert!(
            plan.renamed_note.is_none(),
            "a preview writes nothing to adopt"
        );

        let done = rewrite_links_after_rename(&root, "old.md", "new.md", true).unwrap();
        assert_eq!(done.files, 1);
        assert_eq!(done.mentions, 2);
        let rewritten = done
            .renamed_note
            .expect("the rewritten note comes back for its editor");
        let expected = "# Old\r\n\r\nSelf [[new]] and [[new|me]] and [[other]].\r\n";
        assert_eq!(rewritten.text, expected);
        assert!(rewritten.crlf, "the body keeps the file's line endings");
        assert_eq!(fs::read_to_string(vault.join("new.md")).unwrap(), expected);
        let meta = fs::metadata(vault.join("new.md")).unwrap();
        assert_eq!(
            rewritten.stamp,
            NoteStamp::of(&meta),
            "the editor adopts the stamp a later save checks"
        );
    }

    #[test]
    fn a_renamed_note_without_self_mentions_answers_no_body() {
        let (_tmp_vault, vault) = temp_vault("link_rewrite_self_clean");
        write_note(&vault, "old.md", "# Old\n");
        let root = root_str(&vault);
        rename_vault_note(&root, "old.md", "new.md").unwrap();

        let done = rewrite_links_after_rename(&root, "old.md", "new.md", true).unwrap();
        assert_eq!(done.files, 0);
        assert!(
            done.renamed_note.is_none(),
            "nothing changed, so there is nothing to adopt"
        );
        assert_eq!(fs::read_to_string(vault.join("new.md")).unwrap(), "# Old\n");
    }

    #[test]
    fn a_renamed_note_past_the_read_cap_is_skipped_even_when_included() {
        let (_tmp_vault, vault) = temp_vault("link_rewrite_self_cap");
        let mut body = String::from("[[old]]\n");
        body.push_str(&"x".repeat(MAX_NOTE_BYTES as usize));
        write_note(&vault, "old.md", &body);
        let root = root_str(&vault);
        rename_vault_note(&root, "old.md", "new.md").unwrap();

        let done = rewrite_links_after_rename(&root, "old.md", "new.md", true).unwrap();
        assert_eq!(done.files, 0, "a read prefix is not the file");
        assert_eq!(done.skipped, 1);
        assert!(done.renamed_note.is_none());
        assert_eq!(fs::read_to_string(vault.join("new.md")).unwrap(), body);
    }

    #[test]
    fn a_reference_update_keeps_a_notes_line_endings() {
        let (_tmp_vault, vault) = temp_vault("link_rewrite_crlf");
        write_note(&vault, "old.md", "# Old\n");
        write_note(&vault, "src.md", "one\r\nSee [[old]]\r\ntwo\r\n");
        let root = root_str(&vault);
        rename_vault_note(&root, "old.md", "new.md").unwrap();

        let plan = preview_link_rewrite(&root, "old.md", "new.md", false).unwrap();
        assert_eq!(
            rewrite_links_after_rename(&root, "old.md", "new.md", false).unwrap(),
            plan
        );
        assert_eq!(
            fs::read_to_string(vault.join("src.md")).unwrap(),
            "one\r\nSee [[new]]\r\ntwo\r\n"
        );
    }

    #[test]
    fn a_new_name_a_link_cannot_spell_refuses_the_pass() {
        let (_tmp_vault, vault) = temp_vault("link_rewrite_spell");
        write_note(&vault, "old.md", "# Old\n");
        write_note(&vault, "src.md", "[[old]]\n");
        let root = root_str(&vault);
        rename_vault_note(&root, "old.md", "new#name.md").unwrap();

        assert!(
            matches!(
                preview_link_rewrite(&root, "old.md", "new#name.md", false).unwrap_err(),
                NoteError::BadPath(_)
            ),
            "a name the parser would re-read as syntax is refused"
        );
        assert_eq!(
            fs::read_to_string(vault.join("src.md")).unwrap(),
            "[[old]]\n"
        );
    }

    #[test]
    fn a_note_past_the_read_cap_is_counted_and_left_alone() {
        let (_tmp_vault, vault) = temp_vault("link_rewrite_cap");
        write_note(&vault, "old.md", "# Old\n");
        let mut body = String::from("[[old]]\n");
        body.push_str(&"x".repeat(MAX_NOTE_BYTES as usize));
        write_note(&vault, "big.md", &body);
        let root = root_str(&vault);
        rename_vault_note(&root, "old.md", "new.md").unwrap();

        let plan = preview_link_rewrite(&root, "old.md", "new.md", false).unwrap();
        assert_eq!(plan.files, 0, "a read prefix is not the file");
        assert_eq!(plan.mentions, 0);
        assert_eq!(plan.skipped, 1);
        assert_eq!(
            rewrite_links_after_rename(&root, "old.md", "new.md", false)
                .unwrap()
                .skipped,
            1
        );
        assert_eq!(fs::read_to_string(vault.join("big.md")).unwrap(), body);
    }

    #[cfg(unix)]
    #[test]
    fn create_and_rename_refuse_a_directory_symlinked_out_of_the_vault() {
        let (_tmp_vault, vault) = temp_vault("note_dir_escape");
        let (_tmp_outside, outside) = temp_vault("note_dir_escape_target");
        std::os::unix::fs::symlink(&outside, vault.join("out")).unwrap();
        write_note(&vault, "note.md", "x");
        let root = root_str(&vault);

        assert_eq!(
            create_vault_note(&root, "out/x.md", "x").unwrap_err(),
            NoteError::Outside
        );
        assert!(
            !outside.join("x.md").exists(),
            "nothing may be created outside the vault"
        );
        assert_eq!(
            rename_vault_note(&root, "note.md", "out/x.md").unwrap_err(),
            NoteError::Outside
        );
        assert!(vault.join("note.md").exists());
        assert!(!outside.join("x.md").exists());

        fs::write(outside.join("a.md"), "outside").unwrap();
        std::os::unix::fs::symlink(&outside, vault.join("src")).unwrap();
        assert_eq!(
            rename_vault_note(&root, "src/a.md", "moved.md").unwrap_err(),
            NoteError::Outside
        );
        assert_eq!(
            fs::read_to_string(outside.join("a.md")).unwrap(),
            "outside",
            "a rename must not move an outside note into the vault"
        );
        assert!(
            !vault.join("moved.md").exists(),
            "a refused rename leaves no destination claim behind"
        );
    }

    #[cfg(unix)]
    #[test]
    fn delete_and_rename_move_the_entry_not_a_symlinked_target() {
        let (_tmp_vault, vault) = temp_vault("note_entry");
        let (_tmp_outside, outside) = temp_vault("note_entry_target");
        fs::write(outside.join("secret.md"), "outside").unwrap();
        std::os::unix::fs::symlink(outside.join("secret.md"), vault.join("outside.md")).unwrap();
        write_note(&vault, "real.md", "real");
        std::os::unix::fs::symlink("real.md", vault.join("alias.md")).unwrap();
        let root = root_str(&vault);

        rename_vault_note(&root, "alias.md", "moved.md").unwrap();
        assert!(
            fs::symlink_metadata(vault.join("moved.md"))
                .unwrap()
                .file_type()
                .is_symlink(),
            "the link moves as a link"
        );
        assert_eq!(fs::read_to_string(vault.join("real.md")).unwrap(), "real");
        delete_vault_note(&root, "moved.md").unwrap();
        assert_eq!(
            fs::read_to_string(vault.join("real.md")).unwrap(),
            "real",
            "deleting the link must not delete its target"
        );

        // A link out of the vault can be unlinked without touching its
        // target: the entry is inside, and nothing outside is reached.
        delete_vault_note(&root, "outside.md").unwrap();
        assert_eq!(
            fs::read_to_string(outside.join("secret.md")).unwrap(),
            "outside"
        );
    }

    #[cfg(unix)]
    #[test]
    fn delete_refuses_a_directory_symlinked_out_of_the_vault() {
        let (_tmp_vault, vault) = temp_vault("note_delete_dir_escape");
        let (_tmp_outside, outside) = temp_vault("note_delete_dir_escape_target");
        fs::write(outside.join("secret.md"), "outside").unwrap();
        std::os::unix::fs::symlink(&outside, vault.join("out")).unwrap();
        let root = root_str(&vault);

        assert_eq!(
            delete_vault_note(&root, "out/secret.md").unwrap_err(),
            NoteError::Outside
        );
        assert_eq!(
            fs::read_to_string(outside.join("secret.md")).unwrap(),
            "outside",
            "a delete must not reach through a directory symlink out of the vault"
        );
    }

    /// An empty recovery-copy directory the caller must keep alive.
    fn temp_scratch(tag: &str) -> (tempfile::TempDir, std::path::PathBuf) {
        let guard = tempfile::Builder::new()
            .prefix(&format!("gpty_scratch_{tag}_"))
            .tempdir()
            .expect("temp dir");
        let scratch = guard.path().to_path_buf();
        (guard, scratch)
    }

    #[test]
    fn a_recovery_copy_round_trips_and_clears() {
        let (_tmp_vault, vault) = temp_vault("scratch_round_trip");
        write_note(&vault, "note.md", "one\n");
        let (_tmp_dir, dir) = temp_scratch("round_trip");
        let root = root_str(&vault);
        let dir = root_str(&dir);
        let stamp = NoteStamp {
            mtime: 1_700_000_000_000_000,
            size: 4,
        };

        assert_eq!(
            read_scratch(&dir, &root, "note.md").unwrap(),
            None,
            "no copy has been written yet"
        );
        write_scratch(&dir, &root, "note.md", "typed\ntext\n", stamp).unwrap();
        assert_eq!(
            read_scratch(&dir, &root, "note.md").unwrap(),
            Some(Scratch {
                text: "typed\ntext\n".to_string(),
                stamp,
            })
        );

        // A later snapshot replaces the copy rather than accumulating files.
        let later = NoteStamp {
            mtime: 1_700_000_000_000_001,
            size: 4,
        };
        write_scratch(&dir, &root, "note.md", "more\n", later).unwrap();
        assert_eq!(
            read_scratch(&dir, &root, "note.md").unwrap().unwrap().text,
            "more\n"
        );

        clear_scratch(&dir, &root, "note.md").unwrap();
        assert_eq!(read_scratch(&dir, &root, "note.md").unwrap(), None);
        // Clearing again is the common case, not an error: the pane clears on
        // every deliberate end, whether or not a copy exists.
        clear_scratch(&dir, &root, "note.md").unwrap();
    }

    #[test]
    fn a_recovery_copy_is_keyed_by_vault_and_note() {
        let (_tmp_vault, vault) = temp_vault("scratch_keys");
        let (_tmp_other_vault, other_vault) = temp_vault("scratch_keys_other");
        write_note(&vault, "a.md", "a");
        write_note(&vault, "b.md", "b");
        write_note(&other_vault, "a.md", "a");
        let (_tmp_scratch_keys, scratch_dir) = temp_scratch("keys");
        let dir = root_str(&scratch_dir);
        let root = root_str(&vault);
        let other_root = root_str(&other_vault);
        let stamp = NoteStamp { mtime: 7, size: 1 };

        write_scratch(&dir, &root, "a.md", "A", stamp).unwrap();
        write_scratch(&dir, &root, "b.md", "B", stamp).unwrap();
        write_scratch(&dir, &other_root, "a.md", "OTHER", stamp).unwrap();

        clear_scratch(&dir, &root, "a.md").unwrap();
        assert_eq!(read_scratch(&dir, &root, "a.md").unwrap(), None);
        assert_eq!(
            read_scratch(&dir, &root, "b.md").unwrap().unwrap().text,
            "B",
            "a sibling note keeps its copy"
        );
        assert_eq!(
            read_scratch(&dir, &other_root, "a.md")
                .unwrap()
                .unwrap()
                .text,
            "OTHER",
            "the same note path in another vault is another copy"
        );
    }

    #[test]
    fn a_copy_that_names_another_note_is_never_restored() {
        let (_tmp_vault, vault) = temp_vault("scratch_identity");
        write_note(&vault, "note.md", "x");
        let (_tmp_scratch_identity, scratch_dir) = temp_scratch("identity");
        let dir = root_str(&scratch_dir);
        let root = root_str(&vault);

        // The file is named by a hash, so what it *says* is the safety net:
        // a record naming another vault or note must read as absent.
        let (_, path) = scratch_location(&dir, &root, "note.md").unwrap();
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let record = |vault: &str, rel: &str, text: &str| {
            serde_json::json!({ "vault": vault, "path": rel, "mtime": 1, "size": 1, "text": text })
                .to_string()
        };
        fs::write(&path, record("/somewhere/else", "note.md", "theirs")).unwrap();
        assert_eq!(read_scratch(&dir, &root, "note.md").unwrap(), None);
        fs::write(&path, record(&root, "other.md", "theirs")).unwrap();
        assert_eq!(read_scratch(&dir, &root, "note.md").unwrap(), None);
        fs::write(&path, "not json at all").unwrap();
        assert_eq!(read_scratch(&dir, &root, "note.md").unwrap(), None);
        // A record that names the note but has no stamp must not answer with
        // a stamp that could match a file and skip the save's conflict check.
        fs::write(
            &path,
            serde_json::json!({ "vault": root, "path": "note.md", "text": "mine" }).to_string(),
        )
        .unwrap();
        assert_eq!(
            read_scratch(&dir, &root, "note.md").unwrap().unwrap().stamp,
            NoteStamp { mtime: 0, size: 0 }
        );
    }

    #[test]
    fn a_copy_can_only_belong_to_a_note_path() {
        let (_tmp_vault, vault) = temp_vault("scratch_paths");
        write_note(&vault, "note.md", "x");
        let (_tmp_scratch_paths, scratch_dir) = temp_scratch("paths");
        let dir = root_str(&scratch_dir);
        let root = root_str(&vault);
        let stamp = NoteStamp { mtime: 1, size: 1 };

        for bad in [
            "../escape.md",
            "/etc/passwd.md",
            ".hidden.md",
            "sub/.hidden/note.md",
            "note.txt",
            "",
        ] {
            assert!(
                matches!(
                    write_scratch(&dir, &root, bad, "x", stamp),
                    Err(NoteError::BadPath(_))
                ),
                "{bad:?} is not a note path and must have no copy"
            );
            assert!(matches!(
                read_scratch(&dir, &root, bad),
                Err(NoteError::BadPath(_))
            ));
            assert!(matches!(
                clear_scratch(&dir, &root, bad),
                Err(NoteError::BadPath(_))
            ));
        }
        assert!(matches!(
            write_scratch(&dir, "/no/such/vault", "note.md", "x", stamp),
            Err(NoteError::BadVault(_))
        ));
        assert!(matches!(
            write_scratch(
                &dir,
                &root,
                "note.md",
                &"x".repeat(MAX_SCRATCH_BYTES as usize + 1),
                stamp
            ),
            Err(NoteError::TooLarge(_))
        ));
    }

    #[cfg(unix)]
    #[test]
    fn the_recovery_copy_is_owner_only() {
        use std::os::unix::fs::PermissionsExt;
        let (_tmp_vault, vault) = temp_vault("scratch_mode");
        write_note(&vault, "note.md", "x");
        let (_tmp_scratch_mode, scratch_dir) = temp_scratch("mode");
        let dir = root_str(&scratch_dir);
        let root = root_str(&vault);
        write_scratch(&dir, &root, "note.md", "x", NoteStamp { mtime: 1, size: 1 }).unwrap();

        let (_, path) = scratch_location(&dir, &root, "note.md").unwrap();
        let mode = fs::metadata(&path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600, "an unsaved buffer is nobody else's to read");
        let dir_mode = fs::metadata(&dir).unwrap().permissions().mode() & 0o777;
        assert_eq!(dir_mode, 0o700, "and neither are the names of the copies");
    }

    #[test]
    fn a_write_prunes_copies_of_vaults_that_are_gone() {
        let (_tmp_live, live) = temp_vault("scratch_prune_live");
        let (_tmp_moved, moved) = temp_vault("scratch_prune_moved");
        let (_tmp_replaced, replaced) = temp_vault("scratch_prune_replaced");
        for vault in [&live, &moved, &replaced] {
            write_note(vault, "note.md", "x");
        }
        let (_tmp_scratch_prune, scratch_dir) = temp_scratch("prune");
        let dir = root_str(&scratch_dir);
        let live_root = root_str(&live);
        let moved_root = root_str(&moved);
        let replaced_root = root_str(&replaced);
        let stamp = NoteStamp { mtime: 1, size: 1 };

        for root in [&live_root, &moved_root, &replaced_root] {
            write_scratch(&dir, root, "note.md", "typed", stamp).unwrap();
        }
        let (_, live_copy) = scratch_location(&dir, &live_root, "note.md").unwrap();
        let (_, moved_copy) = scratch_location(&dir, &moved_root, "note.md").unwrap();
        let (_, replaced_copy) = scratch_location(&dir, &replaced_root, "note.md").unwrap();

        // One vault is moved away, one is replaced by a file. Both orphans are
        // unreachable: every read of a copy resolves its canonical vault root
        // first, and neither root resolves any more.
        fs::remove_dir_all(&moved).unwrap();
        fs::remove_dir_all(&replaced).unwrap();
        fs::write(&replaced, "not a vault").unwrap();

        // The prune rides a write — of a note in the *live* vault, so the
        // assertion is about the walk and not about the orphan's own key.
        write_scratch(&dir, &live_root, "note.md", "still mine", stamp).unwrap();

        assert!(
            !moved_copy.exists(),
            "a copy of a vault that was moved away must be reclaimed"
        );
        assert!(
            !replaced_copy.exists(),
            "a copy of a path that is not a directory any more must be reclaimed"
        );
        assert!(live_copy.exists(), "a live vault keeps its copy");
        assert_eq!(
            read_scratch(&dir, &live_root, "note.md")
                .unwrap()
                .unwrap()
                .text,
            "still mine"
        );
    }

    #[test]
    fn a_copy_survives_its_note_leaving_the_vault() {
        let (_tmp_vault, vault) = temp_vault("scratch_prune_note");
        write_note(&vault, "note.md", "x");
        write_note(&vault, "other.md", "y");
        let (_tmp_scratch_prune_note, scratch_dir) = temp_scratch("prune_note");
        let dir = root_str(&scratch_dir);
        let root = root_str(&vault);
        let stamp = NoteStamp { mtime: 1, size: 1 };

        write_scratch(&dir, &root, "note.md", "typed", stamp).unwrap();
        let (_, copy) = scratch_location(&dir, &root, "note.md").unwrap();

        // The note is deleted — or the walk was capped and never listed it —
        // while its vault is still the vault it was. The copy stays: it is the
        // unsaved work this feature exists to keep, and a truncated walk must
        // never be what drops it.
        fs::remove_file(vault.join("note.md")).unwrap();
        write_scratch(&dir, &root, "other.md", "other buffer", stamp).unwrap();

        assert!(
            copy.exists(),
            "the vault exists; the note's absence is not a verdict"
        );
        assert_eq!(
            read_scratch(&dir, &root, "note.md").unwrap().unwrap().text,
            "typed"
        );
    }

    #[test]
    fn a_prune_keeps_what_it_cannot_judge() {
        let (_tmp_vault, vault) = temp_vault("scratch_prune_unreadable");
        write_note(&vault, "note.md", "x");
        let (_tmp_scratch_prune_unreadable, scratch_dir) = temp_scratch("prune_unreadable");
        let dir = root_str(&scratch_dir);
        let root = root_str(&vault);
        let stamp = NoteStamp { mtime: 1, size: 1 };
        write_scratch(&dir, &root, "note.md", "typed", stamp).unwrap();

        let dir_path = Path::new(&dir);
        // A name this module did not build, an unparseable record, a record
        // that never names a vault, and one whose vault is not absolute: none
        // may be deleted, because only a record that says "unreachable"
        // authorizes a deletion.
        let foreign = dir_path.join("notes.json");
        fs::write(&foreign, r#"{"vault": "/no/such/vault"}"#).unwrap();
        let torn = dir_path.join(format!("{:016x}.json", 0xdead_beef_u64));
        fs::write(&torn, "{ not json").unwrap();
        let anonymous = dir_path.join(format!("{:016x}.json", 0xfeed_face_u64));
        fs::write(&anonymous, r#"{"path": "note.md", "text": "mine"}"#).unwrap();
        let relative = dir_path.join(format!("{:016x}.json", 0x0bad_f00d_u64));
        fs::write(&relative, r#"{"vault": "notes", "path": "note.md"}"#).unwrap();

        write_scratch(&dir, &root, "note.md", "again", stamp).unwrap();

        assert!(
            foreign.exists(),
            "a name this module did not build is not ours to delete"
        );
        assert!(torn.exists(), "an unparseable record decides nothing");
        assert!(
            anonymous.exists(),
            "a record without a vault decides nothing"
        );
        assert!(
            relative.exists(),
            "a vault named relatively resolves against nothing we can judge"
        );
    }

    #[test]
    fn a_prune_reclaims_the_remains_of_an_interrupted_write() {
        let (_tmp_vault, vault) = temp_vault("scratch_prune_temp");
        write_note(&vault, "note.md", "x");
        let (_tmp_scratch_prune_temp, scratch_dir) = temp_scratch("prune_temp");
        let dir = root_str(&scratch_dir);
        let root = root_str(&vault);
        let stamp = NoteStamp { mtime: 1, size: 1 };

        let dir_path = Path::new(&dir);
        fs::create_dir_all(dir_path).unwrap();
        let stale = dir_path.join(format!(".gpty-scratch-{:016x}.tmp", 0xdead_beef_u64));
        let fresh = dir_path.join(format!(".gpty-scratch-{:016x}.tmp", 0xfeed_face_u64));
        fs::write(&stale, "half a copy").unwrap();
        fs::write(&fresh, "half a copy").unwrap();
        // Age the stale one past the window: a writer's temp file lives from
        // its `write` to its `rename`, and an hour is far beyond either.
        let aged =
            std::time::SystemTime::now() - STALE_SCRATCH_TEMP - std::time::Duration::from_secs(60);
        fs::File::options()
            .write(true)
            .open(&stale)
            .unwrap()
            .set_times(std::fs::FileTimes::new().set_modified(aged))
            .unwrap();

        write_scratch(&dir, &root, "note.md", "typed", stamp).unwrap();

        assert!(
            !stale.exists(),
            "a temp file nothing is going to rename is reclaimed"
        );
        assert!(
            fresh.exists(),
            "a temp file a writer may still hold is left alone"
        );
    }

    #[cfg(unix)]
    #[test]
    fn a_vault_that_cannot_be_read_keeps_its_copies() {
        use std::os::unix::fs::PermissionsExt;
        let (_tmp_outer, outer) = temp_vault("scratch_prune_eacces");
        let vault = outer.join("vault");
        fs::create_dir_all(&vault).unwrap();
        write_note(&vault, "note.md", "x");
        let (_tmp_live, live) = temp_vault("scratch_prune_eacces_live");
        write_note(&live, "note.md", "y");
        let (_tmp_scratch_prune_eacces, scratch_dir) = temp_scratch("prune_eacces");
        let dir = root_str(&scratch_dir);
        let root = root_str(&vault);
        let live_root = root_str(&live);
        let stamp = NoteStamp { mtime: 1, size: 1 };

        write_scratch(&dir, &root, "note.md", "typed", stamp).unwrap();
        let (_, copy) = scratch_location(&dir, &root, "note.md").unwrap();

        // The vault still exists, but nothing can reach it: the check must
        // answer "not gone", because a vault that is temporarily unreachable —
        // an unmounted network path, a permissions problem — keeps the work a
        // crash left behind. (Running as root ignores the mode; the metadata
        // call then succeeds and the copy is kept all the same.)
        fs::set_permissions(&outer, fs::Permissions::from_mode(0o000)).unwrap();
        write_scratch(&dir, &live_root, "note.md", "live", stamp).unwrap();
        let kept = copy.exists();
        fs::set_permissions(&outer, fs::Permissions::from_mode(0o755)).unwrap();

        assert!(
            kept,
            "a vault that may exist but cannot be read keeps its copies"
        );
    }

    #[test]
    fn reading_flags_crlf_and_a_body_past_the_cap() {
        let (_tmp_vault, vault) = temp_vault("note_read_flags");
        write_note(&vault, "crlf.md", "# A\r\nline\r\n");
        let root = root_str(&vault);
        let loaded = read_vault_note(&root, "crlf.md").unwrap();
        assert!(
            loaded.crlf,
            "a CRLF note must be flagged so the save can put the CRLFs back"
        );
        assert_eq!(loaded.stamp.size, 11, "# A\r\nline\r\n is 11 bytes");

        let body = "y".repeat(MAX_NOTE_BYTES as usize + 64);
        write_note(&vault, "big.md", &body);
        let loaded = read_vault_note(&root, "big.md").unwrap();
        assert!(loaded.truncated, "past the cap the body is a prefix");
        assert_eq!(loaded.text.len(), MAX_NOTE_BYTES as usize);
        assert_eq!(loaded.stamp.size, body.len() as i64);
    }
}
