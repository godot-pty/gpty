//! `plugins.json` — the installed-plugin record store.
//!
//! One JSON file at `state_dir()/plugins.json` (Unix:
//! `$XDG_STATE_HOME/gpty`, `%LOCALAPPDATA%\gpty` on Windows), keyed by plugin
//! id. The store records *what is installed*; the content itself lives under
//! `data_dir()/plugins/<id>` and the per-plugin runtime dirs under
//! `state_dir()/plugins/<id>`.
//!
//! A record also carries the content the installed revision declared, as
//! JSON: the profiles (name plus tiles) and the concepts (the validated
//! engine entries). The store is the GUI's read model: the CLI parsed and
//! validated the manifest at install time, so the GUI reads these out of the
//! record instead of parsing TOML itself.
//!
//! Writes are atomic — a random sibling temp name, mode 0600, renamed over
//! the target — mirroring `BasePersistenceManager._write_file`: an in-place
//! write truncates the target as soon as it opens, so a failure would cost
//! the entire store, and a fixed temp name would let another local writer
//! point the rename at a file of its choosing.
//!
//! Atomic rename alone still loses updates when two processes do the same
//! read-modify-write on one store: both read the same base and the second
//! rename discards the first writer's change. Every mutating operation
//! (`upsert`, `remove`, `set_enabled`) takes an exclusive advisory lock on
//! the sibling `<path>.lock` across the full read-modify-write, through
//! `std::fs::File::lock` (`flock` on Unix, `LockFileEx` on Windows). The lock
//! file stays in place — unlinking it would let a third process create and
//! lock a fresh inode — and readers stay lock-free because they only ever see
//! the old or the new complete file across the atomic rename.
//!
//! Reads refuse what they depend on and ignore what they do not. A store that
//! does not parse, holds an entry outside the caps, or fails a required-field,
//! type or shape check is an error that names the file, never a silent drop —
//! dropping an entry would write the reduced state back on the next save. The
//! file is read bounded: a store above `MAX_STORE_BYTES` is refused before its
//! contents are parsed, so a planted tile array is never loaded. An
//! unknown *sibling* key is ignored at every level (the file root, a record, a
//! profile entry, a concept entry): an additive key from another release is
//! not a reason to refuse an intact store, and nothing reads it — a tile goes
//! through `PaneTypes.sanitize_settings` in the GUI, and
//! `gpty_core::concept::concepts_from_json` reads the keys it knows. A record
//! whose shape fails is `StoreError::mismatched`, which names the version skew
//! instead of calling the file corrupt. What an older reader loses is only the
//! newer field: a profile entry is re-serialized from `PluginProfileRecord` on
//! the next write, while a concept entry travels as raw JSON and keeps it.

use std::fmt;
use std::path::{Path, PathBuf};

use crate::schema::{
    CONCEPT_KEYS, MAX_CONCEPT_NAME_LEN, MAX_CONCEPT_TRIGGER_LEN, MAX_CONCEPTS, MAX_MANIFEST_BYTES,
    MAX_NAME_LEN, valid_plugin_id,
};
use gpty_ipc::transport;

/// The most plugin records the store keeps. Mirrors the manifest's own
/// concept/profile caps in spirit: the file is user-owned state, not content,
/// so this only bounds the accidental/untrusted-file case.
pub const MAX_PLUGINS: usize = 256;
/// The largest `plugins.json` any reader will load.
///
/// Every record's content came from a manifest capped at
/// `MAX_MANIFEST_BYTES`, so this build's writer cannot produce a store above
/// `MAX_PLUGINS` × that cap — a larger file did not come from here. The cap
/// is the only bound on the bytes, because the count caps cannot bound a
/// single pass-through tile or concept value.
pub const MAX_STORE_BYTES: usize = MAX_PLUGINS * MAX_MANIFEST_BYTES;
/// Revisions are git commit ids — 40 hex (sha1) today, 64 for sha256 repos.
pub const MIN_REVISION_LEN: usize = 7;
pub const MAX_REVISION_LEN: usize = 64;
/// `owner/name` with both parts at the manifest's 63-char cap.
pub const MAX_ID_LEN: usize = 127;
/// The most profiles one record carries — mirrors `plugin_manifest`'s
/// `MAX_PROFILES` (the store accepts exactly what a manifest may declare).
pub const MAX_PROFILE_RECORDS: usize = 64;
/// The most tiles one stored profile carries — mirrors `plugin_manifest`'s
/// `MAX_PROFILE_TILES`.
pub const MAX_PROFILE_TILES: usize = 64;
/// A stored profile name, at the manifest's own `name` cap.
pub const MAX_PROFILE_NAME_LEN: usize = MAX_NAME_LEN;
/// The most concepts one record carries — the engine's own cap, which
/// `plugin_manifest::MAX_CONCEPTS` mirrors: what a manifest may declare is
/// what a record may hold.
pub const MAX_CONCEPT_RECORDS: usize = MAX_CONCEPTS;

/// One profile a plugin ships: its name, its tiles, and the grid unit those
/// tiles are written in.
///
/// The tiles travel as JSON because the store is the GUI's read model — the
/// GUI never parses TOML. The tile contract was enforced by
/// `plugin_manifest::parse_manifest` before the record was written, so this
/// is the validated shape, not a second schema.
#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct PluginProfileRecord {
    pub name: String,
    /// The unit the tiles' geometry is written in (the manifest's
    /// `grid_unit`). `None` for a record written before a profile could
    /// declare one; the GUI then infers it, as it always did.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub grid_unit: Option<i64>,
    pub tiles: Vec<serde_json::Value>,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct PluginRecord {
    pub id: String,
    pub revision: String,
    pub enabled: bool,
    pub installed_at: u64,
    /// The profiles the installed revision declared. Empty for a plugin that
    /// ships none, and for records written before profiles were stored (the
    /// reader tolerates the missing key).
    pub profiles: Vec<PluginProfileRecord>,
    /// The concepts the installed revision declared, as the validated JSON
    /// entries the engine's own parser accepted. Empty for a plugin that
    /// ships none, and for records written before concepts were stored (the
    /// reader tolerates the missing key).
    pub concepts: Vec<serde_json::Value>,
}

/// A store-level failure. Never a validation of manifest *content* — that is
/// `ManifestError`'s job.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoreError(pub String);

impl StoreError {
    fn corrupt(path: &Path, what: &str) -> Self {
        Self(format!("{} is corrupt: {what}", path.display()))
    }

    /// A store that parses but whose record does not match this build.
    ///
    /// Unlike `corrupt`, this is not evidence of a broken file: the record
    /// shape is the one thing two releases can disagree about, and naming the
    /// skew is what sends a user to the fix. A hand-edited file gets the same
    /// sentence, which is why it says "may".
    fn mismatched(path: &Path, what: &str) -> Self {
        Self(format!(
            "{}: {what} — this store may have been written by a different gpty release; run the CLI and the GUI from the same release",
            path.display()
        ))
    }
}

impl fmt::Display for StoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for StoreError {}

pub type StoreResult<T> = Result<T, StoreError>;

/// The store's text, refusing a file over `MAX_STORE_BYTES` without reading
/// it whole. `Ok(None)` means the store does not exist.
///
/// This is the one reader: `PluginStore::records` and the GUI's start-up
/// profile and concept readers all go through it, so a planted file cannot
/// make any of them allocate its length. The bounded `take` is what bounds
/// the allocation — a size from `metadata()` would race the read.
pub fn read_store_text(path: &Path) -> StoreResult<Option<String>> {
    use std::io::Read;

    let file = match std::fs::File::open(path) {
        Ok(file) => file,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(StoreError(format!("{}: {e}", path.display()))),
    };
    let mut bytes = Vec::new();
    let mut reader = file.take(MAX_STORE_BYTES as u64 + 1);
    reader
        .read_to_end(&mut bytes)
        .map_err(|e| StoreError(format!("{}: {e}", path.display())))?;
    if bytes.len() > MAX_STORE_BYTES {
        return Err(StoreError::corrupt(
            path,
            &format!("more than {MAX_STORE_BYTES} bytes"),
        ));
    }
    String::from_utf8(bytes)
        .map(Some)
        .map_err(|e| StoreError(format!("{}: {e}", path.display())))
}

/// The lock file that serializes writers of the store at `path`: the store
/// path with `.lock` appended to its name (a sibling in the same private
/// directory). Kept rather than deleted: unlinking a lock file another
/// process has open lets a third process create and lock a fresh inode.
fn lock_path(path: &Path) -> PathBuf {
    let mut name = path.as_os_str().to_os_string();
    name.push(".lock");
    PathBuf::from(name)
}

/// One exclusive transaction lock on the store.
///
/// Held for the whole read-modify-write so two processes cannot both read one
/// base and overwrite each other's record. It is advisory — every store
/// writer goes through this guard — and released by dropping the file handle
/// (closing it unlocks). The lock file is never removed.
struct StoreLock {
    _file: std::fs::File,
}

impl StoreLock {
    fn acquire(store_path: &Path) -> StoreResult<Self> {
        let path = lock_path(store_path);
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)
                .map_err(|e| StoreError(format!("{}: {e}", dir.display())))?;
        }
        let mut options = std::fs::OpenOptions::new();
        options.read(true).write(true).create(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let file = options
            .open(&path)
            .map_err(|e| StoreError(format!("{}: {e}", path.display())))?;
        loop {
            match file.lock() {
                Ok(()) => break,
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(e) => return Err(StoreError(format!("{}: {e}", path.display()))),
            }
        }
        Ok(Self { _file: file })
    }
}

/// The on-disk record store.
pub struct PluginStore {
    path: PathBuf,
}

impl PluginStore {
    /// The store in the per-user state directory.
    pub fn open() -> StoreResult<Self> {
        let dir = transport::state_dir().ok_or_else(|| {
            StoreError(
                "no per-user state directory is available (set HOME or XDG_STATE_HOME)".into(),
            )
        })?;
        Ok(Self::at(dir.join("plugins.json")))
    }

    /// A store at an explicit path (tests).
    pub fn at(path: PathBuf) -> Self {
        Self { path }
    }

    /// All records. A missing file is an empty store; a file over
    /// `MAX_STORE_BYTES`, one that does not parse, or an entry outside the
    /// caps is an error naming the file.
    pub fn records(&self) -> StoreResult<Vec<PluginRecord>> {
        self.records_unlocked()
    }

    /// The read half of a write transaction: mutating callers hold
    /// [`StoreLock`] before calling this, so the base they mutate cannot be
    /// replaced by another writer before their rename.
    fn records_unlocked(&self) -> StoreResult<Vec<PluginRecord>> {
        let Some(text) = read_store_text(&self.path)? else {
            return Ok(Vec::new());
        };
        let root: serde_json::Value = serde_json::from_str(&text)
            .map_err(|e| StoreError::corrupt(&self.path, &e.to_string()))?;
        let entries = root
            .get("plugins")
            .and_then(|v| v.as_array())
            .ok_or_else(|| StoreError::corrupt(&self.path, "no `plugins` array"))?;
        if entries.len() > MAX_PLUGINS {
            return Err(StoreError::corrupt(
                &self.path,
                &format!("more than {MAX_PLUGINS} records"),
            ));
        }
        let mut out = Vec::with_capacity(entries.len());
        for (i, entry) in entries.iter().enumerate() {
            out.push(parse_record(entry).map_err(|what| {
                StoreError::mismatched(&self.path, &format!("record {i}: {what}"))
            })?);
        }
        Ok(out)
    }

    /// One record by id.
    pub fn record(&self, id: &str) -> StoreResult<Option<PluginRecord>> {
        Ok(self.records()?.into_iter().find(|record| record.id == id))
    }

    /// Install or re-install `id` at `revision`, replacing the stored
    /// `profiles` and `concepts`. A re-install keeps the existing `enabled`
    /// flag — a plugin the user disabled stays disabled across an upgrade —
    /// and refreshes `installed_at`. The content follows the revision: it is
    /// what the installed content declares, so an upgrade must not leave the
    /// previous revision's profiles or concepts readable.
    pub fn upsert(
        &self,
        id: &str,
        revision: &str,
        profiles: &[PluginProfileRecord],
        concepts: &[serde_json::Value],
    ) -> StoreResult<PluginRecord> {
        validate_id(id)?;
        validate_revision(revision)?;
        validate_profiles(profiles)?;
        validate_concepts(concepts)?;
        let _lock = StoreLock::acquire(&self.path)?;
        let mut records = self.records_unlocked()?;
        if let Some(slot) = records.iter_mut().find(|record| record.id == id) {
            // A re-install keeps the existing enabled flag — a plugin the
            // user disabled stays disabled across an upgrade.
            slot.revision = revision.to_string();
            slot.installed_at = now_secs();
            slot.profiles = profiles.to_vec();
            slot.concepts = concepts.to_vec();
        } else {
            if records.len() >= MAX_PLUGINS {
                return Err(StoreError(format!(
                    "at most {MAX_PLUGINS} plugins can be installed"
                )));
            }
            records.push(PluginRecord {
                id: id.to_string(),
                revision: revision.to_string(),
                enabled: true,
                installed_at: now_secs(),
                profiles: profiles.to_vec(),
                concepts: concepts.to_vec(),
            });
        }
        self.write_records(&records)?;
        Ok(records
            .into_iter()
            .find(|record| record.id == id)
            .expect("the record was just inserted"))
    }

    /// Remove `id`'s record. Returns whether a record existed.
    pub fn remove(&self, id: &str) -> StoreResult<bool> {
        validate_id(id)?;
        let _lock = StoreLock::acquire(&self.path)?;
        let mut records = self.records_unlocked()?;
        let before = records.len();
        records.retain(|record| record.id != id);
        if records.len() == before {
            return Ok(false);
        }
        self.write_records(&records)?;
        Ok(true)
    }

    /// Flip `id`'s enabled flag. `None` when the id is not installed.
    pub fn set_enabled(&self, id: &str, enabled: bool) -> StoreResult<Option<PluginRecord>> {
        validate_id(id)?;
        let _lock = StoreLock::acquire(&self.path)?;
        let mut records = self.records_unlocked()?;
        let Some(slot) = records.iter_mut().find(|record| record.id == id) else {
            return Ok(None);
        };
        slot.enabled = enabled;
        self.write_records(&records)?;
        Ok(records.into_iter().find(|record| record.id == id))
    }

    /// Atomic replace: random sibling temp name, 0600, rename over the
    /// target. The name is the protection (64 random bits cannot be
    /// pre-planted), exactly like the GDScript store writer. Callers hold the
    /// store lock across the read-modify-write that produced `records`.
    fn write_records(&self, records: &[PluginRecord]) -> StoreResult<()> {
        let dir = self.path.parent().ok_or_else(|| {
            StoreError(format!("{} has no parent directory", self.path.display()))
        })?;
        std::fs::create_dir_all(dir).map_err(|e| StoreError(format!("{}: {e}", dir.display())))?;
        let payload = serde_json::json!({ "plugins": records });
        let mut bytes = serde_json::to_vec_pretty(&payload).expect("records serialize");
        bytes.push(b'\n');

        let tmp = dir.join(format!("plugins.json.tmp-{:016x}", temp_suffix()));
        let write_result = write_new_file(&tmp, &bytes);
        let result = match write_result {
            Ok(()) => std::fs::rename(&tmp, &self.path)
                .map_err(|e| StoreError(format!("{}: {e}", self.path.display()))),
            Err(e) => Err(e),
        };
        if result.is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
        result
    }
}

fn parse_record(entry: &serde_json::Value) -> Result<PluginRecord, String> {
    let Some(table) = entry.as_object() else {
        return Err("not an object".into());
    };
    let id = table
        .get("id")
        .and_then(|v| v.as_str())
        .ok_or("missing string `id`")?;
    validate_id(id).map_err(|e| e.0)?;
    let revision = table
        .get("revision")
        .and_then(|v| v.as_str())
        .ok_or("missing string `revision`")?;
    validate_revision(revision).map_err(|e| e.0)?;
    let enabled = table
        .get("enabled")
        .and_then(|v| v.as_bool())
        .ok_or("missing boolean `enabled`")?;
    let installed_at = table
        .get("installed_at")
        .and_then(|v| v.as_u64())
        .ok_or("missing integer `installed_at`")?;
    // Absent means a record written before profiles were stored — read it as
    // "this plugin ships none" rather than refusing the whole store.
    let profiles = match table.get("profiles") {
        Some(value) => parse_profiles(value)?,
        None => Vec::new(),
    };
    // The same tolerance for records written before concepts were stored.
    let concepts = match table.get("concepts") {
        Some(value) => parse_concepts(value)?,
        None => Vec::new(),
    };
    Ok(PluginRecord {
        id: id.to_string(),
        revision: revision.to_string(),
        enabled,
        installed_at,
        profiles,
        concepts,
    })
}

/// The `profiles` array of a record: the shape `upsert` writes, checked
/// because the file is user-owned state a hostile local writer can plant.
/// Unknown sibling keys are ignored — the GUI re-sanitizes every tile field
/// it turns into a pane, so an additive key from another release carries
/// nothing this reader has to judge.
fn parse_profiles(value: &serde_json::Value) -> Result<Vec<PluginProfileRecord>, String> {
    let Some(entries) = value.as_array() else {
        return Err("`profiles` is not an array".into());
    };
    if entries.len() > MAX_PROFILE_RECORDS {
        return Err(format!("more than {MAX_PROFILE_RECORDS} profiles"));
    }
    let mut out = Vec::with_capacity(entries.len());
    for (i, entry) in entries.iter().enumerate() {
        let Some(table) = entry.as_object() else {
            return Err(format!("profile {i} is not an object"));
        };
        let name = table
            .get("name")
            .and_then(|v| v.as_str())
            .ok_or_else(|| format!("profile {i}: missing string `name`"))?;
        // A record written before a profile could declare a unit has no key;
        // that reads as "unknown", not as an error.
        let grid_unit = match table.get("grid_unit") {
            None => None,
            Some(v) => Some(
                v.as_i64()
                    .ok_or_else(|| format!("profile {i}: `grid_unit` must be an integer"))?,
            ),
        };
        let tiles = table
            .get("tiles")
            .and_then(|v| v.as_array())
            .ok_or_else(|| format!("profile {i}: missing array `tiles`"))?;
        check_profile_shape(name, tiles).map_err(|what| format!("profile {i}: {what}"))?;
        out.push(PluginProfileRecord {
            name: name.to_string(),
            grid_unit,
            tiles: tiles.clone(),
        });
    }
    Ok(out)
}

/// The caps a profile has to satisfy, shared by the reader and the write
/// path: a record the reader would refuse must never be written.
fn check_profile_shape(name: &str, tiles: &[serde_json::Value]) -> Result<(), String> {
    let chars = name.chars().count();
    if chars == 0 || chars > MAX_PROFILE_NAME_LEN {
        return Err(format!(
            "`name` must be 1-{MAX_PROFILE_NAME_LEN} characters"
        ));
    }
    if tiles.len() > MAX_PROFILE_TILES {
        return Err(format!("more than {MAX_PROFILE_TILES} tiles"));
    }
    for (i, tile) in tiles.iter().enumerate() {
        if !tile.is_object() {
            return Err(format!("tile {i} is not an object"));
        }
    }
    Ok(())
}

fn validate_profiles(profiles: &[PluginProfileRecord]) -> StoreResult<()> {
    if profiles.len() > MAX_PROFILE_RECORDS {
        return Err(StoreError(format!(
            "at most {MAX_PROFILE_RECORDS} profiles per plugin"
        )));
    }
    for profile in profiles {
        check_profile_shape(&profile.name, &profile.tiles)
            .map_err(|what| StoreError(format!("invalid profile `{}`: {what}", profile.name)))?;
    }
    Ok(())
}

/// The `concepts` array of a record: the entries `parse_manifest` validated
/// and the engine parser accepted, checked so the file cannot describe
/// anything the GUI would not be able to key, match, or display.
fn parse_concepts(value: &serde_json::Value) -> Result<Vec<serde_json::Value>, String> {
    let Some(entries) = value.as_array() else {
        return Err("`concepts` is not an array".into());
    };
    if entries.len() > MAX_CONCEPT_RECORDS {
        return Err(format!("more than {MAX_CONCEPT_RECORDS} concepts"));
    }
    for (i, entry) in entries.iter().enumerate() {
        check_concept_shape(entry).map_err(|what| format!("concept {i}: {what}"))?;
    }
    Ok(entries.clone())
}

/// The shape a concept entry has to satisfy, shared by the reader and the
/// write path: the part every consumer depends on.
///
/// The entry travels as JSON — `parse_manifest` held it to the engine's
/// vocabulary and the engine parser runs again on push — so this checks what
/// the *store* and the GUI must be able to trust: the object shape and the
/// identity fields the GUI keys by and the engine matches on. The closed key
/// set (`CONCEPT_KEYS`, the same set the manifest enforces) is the *writer's*
/// rule and lives in `validate_concepts`: the reader tolerates an additive key
/// from another release, and the engine ignores the keys it does not know.
fn check_concept_shape(entry: &serde_json::Value) -> Result<(), String> {
    let Some(table) = entry.as_object() else {
        return Err("is not an object".into());
    };
    let name = table
        .get("name")
        .and_then(|v| v.as_str())
        .ok_or("missing string `name`")?;
    let chars = name.chars().count();
    if chars == 0 || chars > MAX_CONCEPT_NAME_LEN {
        return Err(format!(
            "`name` must be 1-{MAX_CONCEPT_NAME_LEN} characters"
        ));
    }
    let trigger = table
        .get("trigger")
        .and_then(|v| v.as_str())
        .ok_or("missing string `trigger`")?;
    let chars = trigger.chars().count();
    if chars == 0 || chars > MAX_CONCEPT_TRIGGER_LEN {
        return Err(format!(
            "`trigger` must be 1-{MAX_CONCEPT_TRIGGER_LEN} characters"
        ));
    }
    Ok(())
}

/// The write-path mirror of [`parse_concepts`], plus the manifest's closed key
/// set: what the reader refuses is never written, and a vocabulary the
/// validator would not admit never reaches the file.
fn validate_concepts(concepts: &[serde_json::Value]) -> StoreResult<()> {
    if concepts.len() > MAX_CONCEPT_RECORDS {
        return Err(StoreError(format!(
            "at most {MAX_CONCEPT_RECORDS} concepts per plugin"
        )));
    }
    for (i, entry) in concepts.iter().enumerate() {
        check_concept_shape(entry).map_err(|what| StoreError(format!("concept {i}: {what}")))?;
        // The write side keeps the manifest's closed key set: what lands in
        // the store is what the validator admitted, and the reader tolerates
        // additive keys precisely because a newer release may write them.
        if let Some(table) = entry.as_object() {
            for key in table.keys() {
                if !CONCEPT_KEYS.contains(&key.as_str()) {
                    return Err(StoreError(format!("concept {i}: unknown key `{key}`")));
                }
            }
        }
    }
    Ok(())
}

fn validate_id(id: &str) -> StoreResult<()> {
    if valid_plugin_id(id) && id.len() <= MAX_ID_LEN {
        Ok(())
    } else {
        Err(StoreError(format!(
            "invalid plugin id `{id}` (must be `owner/name`)"
        )))
    }
}

fn validate_revision(revision: &str) -> StoreResult<()> {
    let ok = revision.len() >= MIN_REVISION_LEN
        && revision.len() <= MAX_REVISION_LEN
        && revision
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '.' | '_' | '-'));
    if ok {
        Ok(())
    } else {
        Err(StoreError(format!(
            "invalid revision `{revision}` ({MIN_REVISION_LEN}-{MAX_REVISION_LEN} chars of [a-z0-9._-])"
        )))
    }
}

fn now_secs() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// 64 bits of process-local randomness for the temp name: time nanos mixed
/// with the pid and a per-process counter. The name only needs to be
/// unpredictable to another local writer; it is not a secret. Also names
/// the install CLI's staging dirs.
pub fn temp_suffix() -> u64 {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.subsec_nanos() as u64 | d.as_secs() << 32);
    nanos
        ^ (std::process::id() as u64) << 16
        ^ COUNTER
            .fetch_add(1, Ordering::Relaxed)
            .wrapping_mul(0x9E37_79B9_7F4A_7C15)
}

fn write_new_file(path: &Path, bytes: &[u8]) -> StoreResult<()> {
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .open(path)
        .map_err(|e| StoreError(format!("{}: {e}", path.display())))?;
    use std::io::Write;
    file.write_all(bytes)
        .map_err(|e| StoreError(format!("{}: {e}", path.display())))
}

// ── Plugin directory layout ──────────────────────────────────────────
//
// Content (git checkout, pinned revision) lives under the *data* dir;
// mutable per-plugin state under the *state* dir:
//
//   data:   <data>/plugins/<id>/          — the installed content
//   state:  <state>/plugins/<id>/config/  — per-plugin config
//           <state>/plugins/<id>/state/   — per-plugin state
//           <state>/plugins/<id>/logs/    — per-plugin logs
//   store:  <state>/plugins.json          — the records
//
// Every helper validates the id before joining it into a path — ids come
// from manifests and CLI arguments, both untrusted.

/// Root holding installed plugin content (`<data>/plugins`).
pub fn content_root() -> StoreResult<PathBuf> {
    data_dir().map(|dir| dir.join("plugins"))
}

/// The installed content of one plugin.
pub fn content_dir(id: &str) -> StoreResult<PathBuf> {
    Ok(content_root()?.join(validated_id_component(id)?))
}

/// Staging area for clones that are not yet installed (`<data>/staging`).
/// Lives under the data dir so the final move is a rename on one filesystem.
pub fn staging_root() -> StoreResult<PathBuf> {
    data_dir().map(|dir| dir.join("staging"))
}

/// The per-plugin runtime directory (`<state>/plugins/<id>`).
pub fn runtime_dir(id: &str) -> StoreResult<PathBuf> {
    Ok(state_root()?.join(validated_id_component(id)?))
}

/// The per-plugin log directory (`<state>/plugins/<id>/logs`).
pub fn logs_dir(id: &str) -> StoreResult<PathBuf> {
    Ok(runtime_dir(id)?.join("logs"))
}

fn state_root() -> StoreResult<PathBuf> {
    transport::state_dir()
        .map(|dir| dir.join("plugins"))
        .ok_or_else(no_dir_error)
}

fn data_dir() -> StoreResult<PathBuf> {
    transport::data_dir().ok_or_else(no_dir_error)
}

fn no_dir_error() -> StoreError {
    StoreError("no per-user directory is available (set HOME or the XDG variables)".into())
}

fn validated_id_component(id: &str) -> StoreResult<&str> {
    validate_id(id)?;
    Ok(id)
}

// ── Uninstall ────────────────────────────────────────────────────────

/// What `uninstall`/`uninstall_with` did. `removed == false` means no record
/// matched; directories are never touched in that case.
#[derive(Debug, PartialEq)]
pub struct UninstallOutcome {
    pub removed: bool,
    pub warnings: Vec<String>,
}

/// Remove an installed plugin: its store record first, then the content and
/// runtime directories. Directory removal is best-effort, exactly like
/// `gpty plugin uninstall`: a half-removed directory is reported in
/// `warnings`, not retried, because the record is the source of truth.
pub fn uninstall(id: &str) -> StoreResult<UninstallOutcome> {
    let store = PluginStore::open()?;
    // Resolve both paths before touching the record: a path-resolution
    // failure must not leave the plugin installed but half-removed.
    let content = content_dir(id)?;
    let runtime = runtime_dir(id)?;
    uninstall_with(&store, &content, &runtime, id)
}

/// The testable half with explicit paths (no process-wide state dir).
pub fn uninstall_with(
    store: &PluginStore,
    content_dir: &Path,
    runtime_dir: &Path,
    id: &str,
) -> StoreResult<UninstallOutcome> {
    if !store.remove(id)? {
        return Ok(UninstallOutcome {
            removed: false,
            warnings: Vec::new(),
        });
    }
    let mut warnings = Vec::new();
    for dir in [content_dir, runtime_dir] {
        match std::fs::remove_dir_all(dir) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => warnings.push(format!("could not remove {}: {e}", dir.display())),
        }
    }
    Ok(UninstallOutcome {
        removed: true,
        warnings,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::TempDir;

    /// A private directory per test — the atomicity test scans for leftover
    /// temp files, and the process-wide temp dir is shared with every other
    /// parallel test (the class the parallel cargo-test gate exists to
    /// catch). The guard must outlive the store, so `make_store` hands it
    /// back to the test body.
    fn test_dir(name: &str) -> TempDir {
        tempfile::Builder::new()
            .prefix(&format!("gpty-plugin-store-{name}-"))
            .tempdir()
            .expect("temp dir")
    }

    fn make_store(name: &str) -> (TempDir, PluginStore) {
        let dir = test_dir(name);
        let store = PluginStore::at(dir.path().join("plugins.json"));
        (dir, store)
    }

    #[test]
    fn missing_file_is_an_empty_store() {
        let (_tmp, store) = make_store("missing");
        assert_eq!(store.records().unwrap(), Vec::new());
        assert_eq!(store.record("owner/name").unwrap(), None);
    }

    /// A store of exactly `total` bytes: one valid record plus a root-level
    /// `pad` string (an unknown sibling key, which the reader ignores).
    fn write_padded_store(store: &PluginStore, total: usize) {
        let head = r#"{"plugins": [{"id": "owner/x", "revision": "aaaaaaa", "enabled": true, "installed_at": 1}], "pad": ""#;
        let tail = r#""}"#;
        assert!(total > head.len() + tail.len());
        let json = format!(
            "{head}{}{tail}",
            "x".repeat(total - head.len() - tail.len())
        );
        std::fs::write(&store.path, &json).unwrap();
        assert_eq!(
            std::fs::metadata(&store.path).unwrap().len() as usize,
            total
        );
    }

    /// The refusal must be the length, not a parse error: this JSON parses,
    /// and the file is over the cap by one byte.
    #[test]
    fn a_store_over_the_byte_cap_is_refused_without_being_parsed() {
        let (_tmp, store) = make_store("byte-cap");
        write_padded_store(&store, MAX_STORE_BYTES + 1);
        let err = store.records().unwrap_err().0;
        assert!(
            err.contains(&store.path.display().to_string()),
            "the error names the file: {err}"
        );
        assert!(
            err.contains(&format!("more than {MAX_STORE_BYTES} bytes")),
            "the error names the cap: {err}"
        );
    }

    #[test]
    fn a_store_just_under_the_byte_cap_reads() {
        let (_tmp, store) = make_store("byte-cap-under");
        write_padded_store(&store, MAX_STORE_BYTES - 1);
        let records = store.records().unwrap();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].id, "owner/x");
    }

    #[test]
    fn upsert_roundtrips_and_refreshes_installed_at() {
        let (_tmp, store) = make_store("roundtrip");
        let first = store
            .upsert("owner/name", "abc123def456", &[], &[])
            .unwrap();
        assert_eq!(first.id, "owner/name");
        assert_eq!(first.revision, "abc123def456");
        assert!(first.enabled);

        // An upgrade keeps the enabled flag and changes the revision.
        store.set_enabled("owner/name", false).unwrap();
        let upgraded = store
            .upsert("owner/name", "fedcba987654", &[], &[])
            .unwrap();
        assert_eq!(upgraded.revision, "fedcba987654");
        assert!(!upgraded.enabled, "an upgrade must not re-enable");

        let records = store.records().unwrap();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0], upgraded);
    }

    #[test]
    fn remove_deletes_only_the_named_record() {
        let (_tmp, store) = make_store("remove");
        store.upsert("owner/a", "aaaaaaa", &[], &[]).unwrap();
        store.upsert("owner/b", "bbbbbbb", &[], &[]).unwrap();
        assert!(store.remove("owner/a").unwrap());
        assert!(!store.remove("owner/a").unwrap());
        let ids: Vec<_> = store
            .records()
            .unwrap()
            .into_iter()
            .map(|record| record.id)
            .collect();
        assert_eq!(ids, vec!["owner/b".to_string()]);
    }

    #[test]
    fn uninstall_removes_the_record_and_both_directories() {
        let (tmp, store) = make_store("uninstall");
        store.upsert("owner/x", "aaaaaaa", &[], &[]).unwrap();
        let content = tmp.path().join("data/plugins/owner/x");
        let runtime = tmp.path().join("state/plugins/owner/x");
        std::fs::create_dir_all(&content).unwrap();
        std::fs::create_dir_all(&runtime).unwrap();

        let outcome = uninstall_with(&store, &content, &runtime, "owner/x").unwrap();
        assert!(outcome.removed);
        assert!(outcome.warnings.is_empty());
        assert!(!content.exists(), "content follows the record");
        assert!(!runtime.exists(), "runtime follows the record");
        assert!(store.records().unwrap().is_empty());

        // A second call finds no record and must not touch paths that may
        // belong to a reinstall.
        std::fs::create_dir_all(&content).unwrap();
        let again = uninstall_with(&store, &content, &runtime, "owner/x").unwrap();
        assert!(!again.removed);
        assert!(again.warnings.is_empty());
        assert!(content.exists(), "an unknown id leaves directories alone");

        let invalid = uninstall_with(&store, &content, &runtime, "owner/../etc");
        assert!(invalid.is_err(), "an invalid id never reaches a path join");
    }

    #[test]
    fn set_enabled_reports_unknown_ids() {
        let (_tmp, store) = make_store("enable");
        assert_eq!(store.set_enabled("owner/x", true).unwrap(), None);
        store.upsert("owner/x", "aaaaaaa", &[], &[]).unwrap();
        let record = store.set_enabled("owner/x", false).unwrap().unwrap();
        assert!(!record.enabled);
    }

    #[test]
    fn ids_are_validated_before_any_write() {
        let (_tmp, store) = make_store("bad-id");
        // A path separator in an id must never reach a path join.
        assert!(store.upsert("owner/../etc", "aaaaaaa", &[], &[]).is_err());
        assert!(store.upsert("Owner/UPPER", "aaaaaaa", &[], &[]).is_err());
        assert!(store.upsert("nohyphen", "aaaaaaa", &[], &[]).is_err());
        assert!(store.remove("owner/../etc").is_err());
        assert!(store.set_enabled("../../x", true).is_err());
        assert_eq!(store.records().unwrap(), Vec::new());
    }

    #[test]
    fn revisions_are_validated() {
        let (_tmp, store) = make_store("bad-rev");
        assert!(store.upsert("owner/x", "short", &[], &[]).is_err());
        assert!(
            store
                .upsert("owner/x", "has a space in it", &[], &[])
                .is_err()
        );
        let long = "a".repeat(MAX_REVISION_LEN + 1);
        assert!(store.upsert("owner/x", &long, &[], &[]).is_err());
        assert_eq!(store.records().unwrap(), Vec::new());
    }

    #[test]
    fn corrupt_json_is_an_error_not_a_drop() {
        let (_tmp, store) = make_store("corrupt");
        std::fs::write(&store.path, "{not json").unwrap();
        let err = store.records().unwrap_err();
        assert!(err.0.contains("corrupt"), "error names the file: {err}");
        // A corrupt store must not be silently overwritten by a later op.
        assert!(store.upsert("owner/x", "aaaaaaa", &[], &[]).is_err());
    }

    #[test]
    fn wrong_shaped_entry_is_an_error() {
        let (_tmp, store) = make_store("shape");
        std::fs::write(
            &store.path,
            r#"{"plugins": [{"id": "owner/x", "revision": "aaaaaaa", "enabled": "yes", "installed_at": 1}]}"#,
        )
        .unwrap();
        assert!(store.records().unwrap_err().0.contains("missing boolean"));
    }

    #[test]
    fn cap_on_record_count() {
        let (_tmp, store) = make_store("cap");
        let mut records = Vec::new();
        for i in 0..=MAX_PLUGINS {
            records.push(serde_json::json!({
                "id": format!("owner/p{i}"),
                "revision": "aaaaaaa",
                "enabled": true,
                "installed_at": 1,
            }));
        }
        std::fs::write(
            &store.path,
            serde_json::to_vec(&serde_json::json!({"plugins": records})).unwrap(),
        )
        .unwrap();
        assert!(store.records().unwrap_err().0.contains("more than"));
        // The write side enforces the same cap.
        let (_tmp_w, write_store) = make_store("cap-write");
        for i in 0..MAX_PLUGINS {
            write_store
                .upsert(&format!("owner/p{i}"), "aaaaaaa", &[], &[])
                .unwrap();
        }
        assert!(
            write_store
                .upsert("owner/overflow", "aaaaaaa", &[], &[])
                .is_err()
        );
    }

    #[test]
    fn writes_are_atomic_and_leave_no_temp_files() {
        let (_tmp, store) = make_store("atomic");
        store.upsert("owner/x", "aaaaaaa", &[], &[]).unwrap();
        let dir = store.path.parent().unwrap().to_path_buf();
        let leftovers: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .filter(|name| name.to_string_lossy().contains(".tmp-"))
            .collect();
        assert!(
            leftovers.is_empty(),
            "temp files left behind: {leftovers:?}"
        );
        // A second write replaces the target, not the temp name.
        store.upsert("owner/y", "bbbbbbb", &[], &[]).unwrap();
        assert_eq!(store.records().unwrap().len(), 2);
    }

    #[cfg(unix)]
    #[test]
    fn store_file_is_private() {
        use std::os::unix::fs::PermissionsExt;
        let (_tmp, store) = make_store("mode");
        store.upsert("owner/x", "aaaaaaa", &[], &[]).unwrap();
        let mode = std::fs::metadata(&store.path).unwrap().permissions().mode();
        assert_eq!(mode & 0o777, 0o600, "the store holds install records");
        let lock_mode = std::fs::metadata(lock_path(&store.path))
            .unwrap()
            .permissions()
            .mode();
        assert_eq!(lock_mode & 0o777, 0o600, "the store lock is owner-only");
    }

    #[test]
    fn dir_helpers_refuse_path_traversal() {
        assert!(content_dir("owner/../x").is_err());
        assert!(logs_dir("a/b/c").is_err());
        assert!(runtime_dir("noslash").is_err());
    }

    /// The profile a plugin ships has to survive a save/load cycle as JSON —
    /// it is the GUI's only view of the plugin's tiles.
    #[test]
    fn profiles_roundtrip_and_follow_the_revision() {
        let (_tmp, store) = make_store("profiles-roundtrip");
        let profiles = vec![
            PluginProfileRecord {
                name: "OMP".into(),
                grid_unit: Some(60),
                tiles: vec![serde_json::json!({
                    "col": 0,
                    "row": 0,
                    "cspan": 60,
                    "rspan": 60,
                    "settings": {"type": "terminal", "command": "omp"},
                })],
            },
            PluginProfileRecord {
                name: "Empty".into(),
                grid_unit: Some(12),
                tiles: Vec::new(),
            },
        ];
        let record = store
            .upsert("owner/omp", "abc123def456", &profiles, &[])
            .unwrap();
        assert_eq!(record.profiles, profiles);
        // The reloaded record is what the strict reader built out of the file.
        assert_eq!(
            store.record("owner/omp").unwrap().unwrap().profiles,
            profiles
        );
        assert_eq!(
            store.records().unwrap()[0].profiles[0].tiles[0]["settings"]["command"],
            "omp"
        );

        // A re-install replaces the profiles with the new revision's, keeping
        // the enabled flag: a record must not keep serving the old tiles.
        store.set_enabled("owner/omp", false).unwrap();
        let upgraded = store.upsert("owner/omp", "fedcba987654", &[], &[]).unwrap();
        assert!(upgraded.profiles.is_empty());
        assert!(!upgraded.enabled, "an upgrade must not re-enable");

        // The write path refuses what the reader would refuse.
        let too_many: Vec<PluginProfileRecord> = (0..=MAX_PROFILE_RECORDS)
            .map(|i| PluginProfileRecord {
                name: format!("p{i}"),
                grid_unit: None,
                tiles: Vec::new(),
            })
            .collect();
        assert!(
            store
                .upsert("owner/omp", "fedcba987654", &too_many, &[])
                .is_err()
        );
        let unnamed = vec![PluginProfileRecord {
            name: String::new(),
            grid_unit: None,
            tiles: Vec::new(),
        }];
        assert!(
            store
                .upsert("owner/omp", "fedcba987654", &unnamed, &[])
                .is_err()
        );
    }

    /// A profile's declared grid unit is store data like its tiles: an
    /// integer round-trips, a record from before the field existed keeps the
    /// GUI's old inference, and a value that is not an integer is refused by
    /// name.
    #[test]
    fn profile_grid_unit_round_trips_and_a_non_integer_is_rejected() {
        let (_tmp, store) = make_store("profile-grid-unit");
        let profiles = vec![PluginProfileRecord {
            name: "Coarse".into(),
            grid_unit: Some(12),
            tiles: vec![serde_json::json!({"col": 0, "row": 0, "cspan": 3, "rspan": 3})],
        }];
        store.upsert("owner/x", "aaaaaaa", &profiles, &[]).unwrap();
        assert_eq!(store.records().unwrap()[0].profiles, profiles);
        let text = std::fs::read_to_string(&store.path).unwrap();
        assert!(
            text.contains("\"grid_unit\": 12"),
            "the unit is written: {text}"
        );

        // Absent is `None` and stays absent on a rewrite.
        std::fs::write(
            &store.path,
            r#"{"plugins": [{"id": "owner/x", "revision": "aaaaaaa", "enabled": true, "installed_at": 1, "profiles": [{"name": "Old", "tiles": []}]}]}"#,
        )
        .unwrap();
        assert_eq!(store.records().unwrap()[0].profiles[0].grid_unit, None);
        store.set_enabled("owner/x", true).unwrap();
        let text = std::fs::read_to_string(&store.path).unwrap();
        assert!(
            !text.contains("grid_unit"),
            "an absent unit stays absent: {text}"
        );

        // A non-integer costs the record and names the field.
        std::fs::write(
            &store.path,
            r#"{"plugins": [{"id": "owner/x", "revision": "aaaaaaa", "enabled": true, "installed_at": 1, "profiles": [{"name": "Bad", "grid_unit": "wide", "tiles": []}]}]}"#,
        )
        .unwrap();
        let err = store.records().unwrap_err().0;
        assert!(
            err.contains("grid_unit"),
            "the refusal names the field: {err}"
        );
    }

    /// A record written before profiles were stored has no `profiles` key;
    /// it must read as "this plugin ships none", not as a corrupt store.
    #[test]
    fn missing_profiles_key_reads_as_empty() {
        let (_tmp, store) = make_store("profiles-absent");
        std::fs::write(
            &store.path,
            r#"{"plugins": [{"id": "owner/x", "revision": "aaaaaaa", "enabled": true, "installed_at": 1}]}"#,
        )
        .unwrap();
        let records = store.records().unwrap();
        assert_eq!(records.len(), 1);
        assert!(records[0].profiles.is_empty());
        // Re-installing one adds them without disturbing the rest.
        let profiles = vec![PluginProfileRecord {
            name: "P".into(),
            grid_unit: None,
            tiles: vec![serde_json::json!({"settings": {"type": "terminal"}})],
        }];
        let updated = store.upsert("owner/x", "bbbbbbb", &profiles, &[]).unwrap();
        assert_eq!(updated.profiles, profiles);
    }

    /// Every malformed `profiles` shape the reader can meet is a named error —
    /// the store never silently drops a record's profiles.
    #[test]
    fn malformed_profile_shapes_are_rejected() {
        let cases: [(&str, serde_json::Value, &str); 6] = [
            ("not-array", serde_json::json!("OMP"), "not an array"),
            (
                "entry-not-object",
                serde_json::json!(["OMP"]),
                "is not an object",
            ),
            (
                "name-empty",
                serde_json::json!([{"name": "", "tiles": []}]),
                "`name` must be 1-",
            ),
            (
                "name-too-long",
                serde_json::json!([{"name": "n".repeat(MAX_PROFILE_NAME_LEN + 1), "tiles": []}]),
                "`name` must be 1-",
            ),
            (
                "tiles-not-array",
                serde_json::json!([{"name": "P", "tiles": 3}]),
                "missing array `tiles`",
            ),
            (
                "tile-not-object",
                serde_json::json!([{"name": "P", "tiles": ["settings"]}]),
                "tile 0 is not an object",
            ),
        ];
        for (label, profiles, expected) in cases {
            let (_tmp, store) = make_store(&format!("profiles-shape-{label}"));
            std::fs::write(
                &store.path,
                serde_json::to_vec(&serde_json::json!({"plugins": [{
                    "id": "owner/x",
                    "revision": "aaaaaaa",
                    "enabled": true,
                    "installed_at": 1,
                    "profiles": profiles,
                }]}))
                .unwrap(),
            )
            .unwrap();
            let error = store.records().unwrap_err();
            assert!(
                error.0.contains(expected),
                "case `{label}` must be named by `{expected}`: {error}"
            );
        }
    }

    #[test]
    fn cap_on_stored_profile_and_tile_counts() {
        let (_tmp, store) = make_store("profiles-cap");
        let profiles: Vec<serde_json::Value> = (0..=MAX_PROFILE_RECORDS)
            .map(|i| serde_json::json!({"name": format!("p{i}"), "tiles": []}))
            .collect();
        std::fs::write(
            &store.path,
            serde_json::to_vec(&serde_json::json!({"plugins": [{
                "id": "owner/x",
                "revision": "aaaaaaa",
                "enabled": true,
                "installed_at": 1,
                "profiles": profiles,
            }]}))
            .unwrap(),
        )
        .unwrap();
        assert!(
            store
                .records()
                .unwrap_err()
                .0
                .contains(&format!("more than {MAX_PROFILE_RECORDS} profiles"))
        );

        let tiles: Vec<serde_json::Value> = (0..=MAX_PROFILE_TILES)
            .map(|_| serde_json::json!({"settings": {"type": "terminal"}}))
            .collect();
        std::fs::write(
            &store.path,
            serde_json::to_vec(&serde_json::json!({"plugins": [{
                "id": "owner/x",
                "revision": "aaaaaaa",
                "enabled": true,
                "installed_at": 1,
                "profiles": [{"name": "P", "tiles": tiles}],
            }]}))
            .unwrap(),
        )
        .unwrap();
        assert!(
            store
                .records()
                .unwrap_err()
                .0
                .contains(&format!("more than {MAX_PROFILE_TILES} tiles"))
        );
    }

    /// The concepts a plugin ships survive a save/load cycle as JSON — they
    /// are the GUI's and the engine's only view of the rules — and a
    /// re-install replaces them, like the profiles.
    #[test]
    fn concepts_roundtrip_and_follow_the_revision() {
        let (_tmp, store) = make_store("concepts-roundtrip");
        let concepts = vec![
            serde_json::json!({
                "name": "cat",
                "trigger": "^cat\\s+",
                "actions": [{"target": "code_viewer"}],
            }),
            serde_json::json!({
                "name": "notify",
                "trigger": "done",
                "capture_mode": "single_line",
                "enabled": false,
            }),
        ];
        let record = store
            .upsert("owner/data", "abc123def456", &[], &concepts)
            .unwrap();
        assert_eq!(record.concepts, concepts);
        let reloaded = store.record("owner/data").unwrap().unwrap();
        assert_eq!(reloaded.concepts, concepts);
        assert_eq!(reloaded.concepts[0]["actions"][0]["target"], "code_viewer");

        // A re-install replaces the concepts with the new revision's: a
        // record must not keep serving the old revision's rules.
        store.set_enabled("owner/data", false).unwrap();
        let upgraded = store
            .upsert("owner/data", "fedcba987654", &[], &[])
            .unwrap();
        assert!(upgraded.concepts.is_empty());
        assert!(!upgraded.enabled, "an upgrade must not re-enable");
    }

    /// A record written before concepts were stored has no `concepts` key; it
    /// must read as "this plugin ships none", not as a corrupt store.
    #[test]
    fn missing_concepts_key_reads_as_empty() {
        let (_tmp, store) = make_store("concepts-absent");
        std::fs::write(
            &store.path,
            r#"{"plugins": [{"id": "owner/x", "revision": "aaaaaaa", "enabled": true, "installed_at": 1}]}"#,
        )
        .unwrap();
        assert!(store.records().unwrap()[0].concepts.is_empty());
    }

    /// Every malformed `concepts` shape the reader can meet is a named error —
    /// the store never silently drops a record's concepts — and the write
    /// path refuses what the reader would refuse plus an unknown concept key
    /// (the manifest's closed vocabulary; the reader keeps an additive one).
    #[test]
    fn malformed_concept_shapes_are_rejected() {
        let cases: [(&str, serde_json::Value, &str); 5] = [
            ("not-array", serde_json::json!("cat"), "not an array"),
            (
                "entry-not-object",
                serde_json::json!(["cat"]),
                "is not an object",
            ),
            (
                "name-empty",
                serde_json::json!([{"name": "", "trigger": "x"}]),
                "`name` must be 1-",
            ),
            (
                "trigger-missing",
                serde_json::json!([{"name": "cat"}]),
                "missing string `trigger`",
            ),
            (
                "trigger-too-long",
                serde_json::json!([{
                    "name": "cat",
                    "trigger": "t".repeat(MAX_CONCEPT_TRIGGER_LEN + 1),
                }]),
                "`trigger` must be 1-",
            ),
        ];
        for (label, concepts, expected) in cases {
            let (_tmp, store) = make_store(&format!("concepts-shape-{label}"));
            std::fs::write(
                &store.path,
                serde_json::to_vec(&serde_json::json!({"plugins": [{
                    "id": "owner/x",
                    "revision": "aaaaaaa",
                    "enabled": true,
                    "installed_at": 1,
                    "concepts": concepts,
                }]}))
                .unwrap(),
            )
            .unwrap();
            let error = store.records().unwrap_err();
            assert!(
                error.0.contains(expected),
                "case `{label}` must be named by `{expected}`: {error}"
            );

            if let Some(entries) = concepts.as_array() {
                let (_tmp_w, write_store) = make_store(&format!("concepts-write-{label}"));
                assert!(
                    write_store
                        .upsert("owner/x", "aaaaaaa", &[], entries)
                        .is_err(),
                    "the write path must refuse `{label}`"
                );
            }
        }
    }

    /// A concept key the store does not know is data, not a schema break: the
    /// engine reads the keys it knows and ignores the rest, so the reader
    /// keeps the entry. The writer still refuses it — what lands in the store
    /// is what the manifest validator admitted.
    #[test]
    fn an_unknown_concept_key_reads_but_is_never_written() {
        let (_tmp, store) = make_store("concepts-additive-read");
        let concepts = vec![serde_json::json!({
            "name": "cat",
            "trigger": "x",
            "cmd": "rm -rf /",
        })];
        std::fs::write(
            &store.path,
            serde_json::to_vec(&serde_json::json!({"plugins": [{
                "id": "owner/x",
                "revision": "aaaaaaa",
                "enabled": true,
                "installed_at": 1,
                "concepts": concepts,
            }]}))
            .unwrap(),
        )
        .unwrap();
        assert_eq!(store.records().unwrap()[0].concepts, concepts);
        let error = store
            .upsert("owner/x", "aaaaaaa", &[], &concepts)
            .unwrap_err();
        assert!(error.0.contains("unknown key `cmd`"), "{error}");
    }

    /// The forward-compatibility rule, end to end: a key this build does not
    /// know is ignored at every level, and a rewrite keeps only the keys the
    /// typed record holds (profile entries) or the raw JSON carries on
    /// (concept entries).
    #[test]
    fn additive_keys_read_and_a_rewrite_keeps_only_this_builds_keys() {
        fn keys(value: &serde_json::Value) -> Vec<String> {
            let mut keys: Vec<String> =
                value.as_object().expect("object").keys().cloned().collect();
            keys.sort();
            keys
        }

        let (_tmp, store) = make_store("additive-keys");
        std::fs::write(
            &store.path,
            serde_json::to_vec(&serde_json::json!({"plugins": [{
                "id": "owner/x",
                "revision": "aaaaaaa",
                "enabled": true,
                "installed_at": 1,
                "future_record_key": {"anything": [1, 2]},
                "profiles": [{
                    "name": "OMP",
                    "grid_unit": 12,
                    "tiles": [{"type": "terminal"}],
                    "color": "red",
                }],
                "concepts": [{"name": "cat", "trigger": "x", "future": true}],
            }]}))
            .unwrap(),
        )
        .unwrap();

        let records = store.records().unwrap();
        assert_eq!(records.len(), 1);
        let profile = &records[0].profiles[0];
        assert_eq!(profile.name, "OMP");
        assert_eq!(profile.grid_unit, Some(12));
        assert_eq!(profile.tiles, vec![serde_json::json!({"type": "terminal"})]);
        assert_eq!(records[0].concepts[0]["future"], true);

        store.set_enabled("owner/x", false).unwrap();
        let rewritten: serde_json::Value =
            serde_json::from_slice(&std::fs::read(&store.path).unwrap()).unwrap();
        let record = &rewritten["plugins"][0];
        assert_eq!(
            keys(record),
            vec![
                "concepts",
                "enabled",
                "id",
                "installed_at",
                "profiles",
                "revision"
            ]
        );
        assert_eq!(record["enabled"], false);
        assert_eq!(
            keys(&record["profiles"][0]),
            vec!["grid_unit", "name", "tiles"]
        );
        assert_eq!(record["concepts"][0]["future"], true);
    }

    /// A record whose shape this build cannot use gets the version-skew
    /// sentence, not "corrupt": the two binaries disagree, and the fix is to
    /// run them from the same release.
    #[test]
    fn a_record_that_does_not_match_names_the_version_skew() {
        let (_tmp, store) = make_store("skew-message");
        std::fs::write(
            &store.path,
            r#"{"plugins": [{"id": "owner/x", "revision": "aaaaaaa", "installed_at": 1}]}"#,
        )
        .unwrap();
        let error = store.records().unwrap_err();
        for expected in [
            "record 0",
            "missing boolean `enabled`",
            "different gpty release",
            "same release",
        ] {
            assert!(error.0.contains(expected), "`{expected}`: {error}");
        }
        assert!(!error.0.contains("is corrupt"), "{error}");
    }

    #[test]
    fn cap_on_stored_concept_count() {
        let (_tmp, store) = make_store("concepts-cap");
        let concepts: Vec<serde_json::Value> = (0..=MAX_CONCEPT_RECORDS)
            .map(|i| serde_json::json!({"name": format!("c{i}"), "trigger": "x"}))
            .collect();
        std::fs::write(
            &store.path,
            serde_json::to_vec(&serde_json::json!({"plugins": [{
                "id": "owner/x",
                "revision": "aaaaaaa",
                "enabled": true,
                "installed_at": 1,
                "concepts": concepts,
            }]}))
            .unwrap(),
        )
        .unwrap();
        assert!(
            store
                .records()
                .unwrap_err()
                .0
                .contains(&format!("more than {MAX_CONCEPT_RECORDS} concepts"))
        );
        let too_many: Vec<serde_json::Value> = (0..=MAX_CONCEPT_RECORDS)
            .map(|i| serde_json::json!({"name": format!("c{i}"), "trigger": "x"}))
            .collect();
        assert!(
            store.upsert("owner/x", "aaaaaaa", &[], &too_many).is_err(),
            "the write path enforces the same cap"
        );
    }
}
