---
title: "Roadmap details - CORE"
weight: 900
build:
  list: never
---

Every CORE row, by ID and in allocation order. The queue and its priority live on the release chain pages; this page is the evidence behind each row.

## CORE-1

**Daemon mode** - CLI lifecycle management for the GUI. `gpty daemon start\|stop\|status` starts,
stops, or checks the running GUI process.

Commits: d17bac7

## CORE-2

**Stable pane `attachment_id`** - persisted companion links across save/restore (not ephemeral
labels like `T1`)

Commits: d17bac7

## CORE-3

**SQLite + FTS5 history backend** - wire the existing `HistoryStore` (SQLite + FTS5, tested but
unused in production) into pane lifecycle and session restore. Scrollback is currently lost on
restart; this makes it persistent and full-text searchable, and backs `paneRead` across restarts.

Commits: d17bac7

## CORE-4

**Scrollback store visibility** - the size is on screen now: Settings → Terminal carries a read-only
"On disk:" row showing what scrollback costs, with the store's path as its tooltip. The number comes
from a new static FFI call, `GptyTerminal.history_store_stats()` →
`gpty_core::history::store_size_on_disk()`, which sums the SQLite file and the `-wal`/`-shm`
siblings beside it - SQLite's own accounting, not a guess. That is the only honest source: the store
is bounded by rows *and* bytes, so the footprint cannot be derived from `History lines` (it depends
on how long the lines actually were). Measured live on this machine: `{"bytes":61111896,…}` = 56 938
496 (db) + 32 768 (shm) + 4 140 632 (wal) exactly, with the 0600 modes from the previous item
visible on the same files. The row refreshes on `NOTIFICATION_VISIBILITY_CHANGED`, because the panel
outlives a visit and scrollback keeps growing; a `_history_stats_provider` seam keeps the GUT tests
deterministic (the real store grows while the suite runs - every pane has a writer thread). Tests:
`format_bytes` across the units, the row's presence and tooltip against the real provider, and the
row's text tracking the provider's answer; Rust-side,
`store_size_on_disk_counts_the_store_and_its_siblings` pins the sum (and that a store with no rows
yet counts zero).

Commits: d17bac7

## CORE-5

**`daemon stop` skips teardown, and the quit that fixes it crashed** - both closed. Root cause of
the crash, found under gdb: Godot unloads the GDExtension at exit, and this extension owns threads
that live in it (tokio workers, one PTY reader and one history writer per pane); a worker was still
executing when the mapping went away, so it faulted on a freed code page (`SIGSEGV` in
`tokio-rt-worker`, stack pointing at an unmapped address). `pin_library()` now pins the mapping at
`InitStage::Core` with `RTLD_NODELETE`, and the shutdown handler answers the client and raises a
flag that GDScript polls, so the quit runs through the scene tree. Verified live, 3/3: `daemon stop`
answers `{"shutting_down": true}` with rc 0, no segfault, and the teardown that `process::exit`
skipped now runs - `settings.json` and `workspaces.json` written and the pane's last output line in
`history.db`. Leaving the library pinned costs nothing (the process is ending) and removes the whole
class: no exit path can fault in unmapped code.

Commits: d17bac7

## CORE-6

**Store corruption handling** - a store is user-editable and can be half-written, and a value of the
wrong type used to *raise* inside the loader (`int([1,2])`, assigning an Array to an `int` `_cfg_*`
variable, calling `.get()` on a String, passing a String to a typed parameter), which aborted it at
that line: every key after the bad one was dropped, and the next save wrote the reduced state back
over the file, making the loss permanent. Every loader now reads through typed accessors on
`BasePersistenceManager` (`_as_int`/`_as_float`/`_as_bool`/`_as_string`/`_as_array`/`_as_dict`), so
a bad value costs that value and nothing else: `settings.json` (all keys, including the
`window_position`/`window_size` pairs and the hex colours), `workspaces.json` (container, `active`,
and each entry's `layout`), `profiles.json` (the concept loader was already shape-checked). Two
defects fell out of writing the tests: an empty workspace list made `clampi(active, 0, size - 1)` a
(0, -1) range - an error of its own, on exactly the store a fresh install has - and a workspace
whose `layout` is not a list took the whole set down with it at the typed parameter.
`godot/tests/unit/test_store_corruption.gd` (8 cases) covers defaults, floats-as-ints, a pair with
one bad member, junk entries beside good ones, and the empty list. Verified live: booting with a
hand-corrupted `workspaces.json` (two good workspaces, one junk entry, one wrong-typed layout) and
`settings.json` (bad `cursor_shape`/`history_lines`/`window_position` beside good keys) loads the
two workspaces and every trailing key, logs no script errors, and the save on quit keeps them.
(Deferred from v0.5.3.)

Commits: d17bac7

## CORE-7

**Input writes can block the drain loop** - the terminal task wrote user input and emulator replies
straight to the PTY master, so a child that stopped reading stdin (a flood, a `tail -f`) filled the
kernel's ~4 KiB input buffer and blocked the task inside `write_all` - which stopped it draining PTY
*output*, so the pane froze, and an abort could not land either because the task was inside a
synchronous write. Input now goes to a per-PTY writer thread through an unbounded FIFO (input is
small and user-driven), which coalesces whatever is queued before each write and logs a write error
instead of returning it - the task only queues.
`writing_to_a_child_that_does_not_read_does_not_block` writes 1 MiB to a child that never reads
(from a helper thread, so a regression fails rather than hangs); verified live too: 64 KiB into a
pane flooding `yes` returned in 7 ms and the pane's output kept flowing before and after, where the
old path froze it. A pane killed while its writer is mid-write leaves the grandchild alive for a
couple of seconds until the slave side closes and the write fails; that is self-healing and no worse
than the old blocked task, but killing the pane's process group would be tidier (its own item
below).

Commits: d17bac7

## CORE-8

**Duplicate `attachment_id`** - every pane enters a workspace through `_attach_pane_into`, which
runs `_ensure_unique_attachment_id`, but the *pane settings* apply runs after that: typing an id
another pane already had (or restoring it from a file) left two panes sharing a public id, and
id-targeted IPC then resolved to whichever the search hit first. The panel now announces
`settings_applied(body)` and the workspace re-checks there, redrawing the pane list because it shows
the id. `godot/tests/unit/test_pane_id_uniqueness.gd` drives the panel's real apply path
(`_apply_to_target` with a gather func returning the other pane's id) and asserts both halves: the
collision is renamed away, and `_find_pane_by_label` still resolves each pane under the id it now
carries. Falsified by removing the connection: the id collides and resolution returns the wrong
body. (Deferred from v0.5.3.)

Commits: d17bac7

## CORE-9

**History store write path** - `TermGrid::store_line` called `HistoryStore::append` per output line
while holding the grid mutex, so a flooding pane held the lock the UI renders under for ~30 µs per
line and was itself capped at 33 k lines/s (a `yes` pane moved 1 MB/s), and the store had no byte
cap - 10 000 rows of 16 KiB lines is 160 MB of SQLite and FTS index. Now a pane owns a
`PaneHistory`: `push` queues the line (no lock, no SQLite on the terminal path) and a per-pane
writer thread commits batches - a batch grows to `FLUSH_ROWS` (512) or commits after
`FLUSH_INTERVAL` (200 ms) of quiet, then trims the store. Two caps bound retention: rows
(`history_lines`) and bytes (`RETAINED_BYTES_PER_ROW` = 1 KiB per retained row, min 1 MiB; the row
cap alone let a pane hold hundreds of MB of long lines), and the pending queue is bounded by the
same window - a line the queue drops under flood is one `enforce_cap` deletes on the next commit, so
the retained scrollback stays contiguous rather than opening gaps. Measured: the pane's ceiling went
from ~1 MB/s to 31 MB/s of `yes` output (≈900 k lines/s) with GUI RSS flat (219 MiB across 12 s of
flood); the store's own rate measured in isolation is 33 k rows/s per line → 111 k rows/s in 512-row
transactions (84 k with trimming; larger transactions do not help - the FTS5 index write is the
floor, which is why the writer stays off the terminal path instead of being batched in it).
Write-behind is visible only as staleness: a search can miss the last 200 ms of output. The tail is
protected on quits - `TerminalPane._exit_tree` calls a new `flush_history` FFI (probed on a
`--quit-after` run: it fires for every pane, with `pending` already 0 because the writer commits on
the first notification, so it is a safety net for a burst that lands mid-commit) - but an exit that
runs no teardown (`SIGKILL`, `daemon stop`'s `process::exit`) still loses whatever is queued; the
GDExtension class's own `exit_tree` virtual does NOT fire (probed: 0 firings), so the hook has to
live in GDScript. `append_batch_commits_every_row_in_order`, `byte_cap_trims_oldest_rows`,
`a_full_queue_drops_only_past_the_retention_window`,
`pushed_lines_reach_the_store_and_a_flush_waits_for_them`, `the_writer_commits_on_its_interval`, and
`a_reopened_pane_reads_back_what_the_writer_committed` cover it. (Deferred from v0.5.3.)

Commits: d17bac7

## CORE-10

**A locked history store drops the batch it was committing** - `HistoryStore::open` sets a 5 s
`busy_timeout` and the per-pane writer logs `history append failed (N rows): {e}` and drops the
batch when that expires (`crates/gpty-core/src/history.rs`; the bounded wait itself was added
earlier in v0.5.5, after a Windows run dropped rows the same way). It is not theoretical:
`windows-smoke` on `f60cbf0` failed with
`[gpty_core::history] history append failed (2 rows): database is locked` raised *during*
`test_click_activates_non_terminal_pane` - GUT counts the engine error as a test failure, and
`gut-check` then calls the entire run untrustworthy. The trigger was concurrency: that commit's
bracketed-paste file ran two panes per test (startup + the one it configures), doubling the store's
writer/flush burst in its window; the file now leaves one pane, which removes the amplification but
not the policy behind it. Every pane owns a connection to the *same* file (WAL, so writers serialize
on the write lock) and SQLite's busy handler does not queue fairly, so a writer can starve past 5 s
on a loaded runner. Fix direction, to be chosen with measurements: a process-wide write mutex around
commits (every pane lives in one process, so intra-process collisions disappear by construction and
holding it only across a commit cannot deadlock), and/or a bounded retry with jitter before the drop
- the drop stays the last resort, because a pane's writer must never block forever. The writer's
warn line is the signal to re-measure; a dropped batch costs scrollback rows, not integrity.
**Closed** with the first direction and no retry: one process-wide write guard per file
(`history.rs::write_guard`, a `static Mutex<()>` taken inside
`append`/`append_batch`/`enforce_cap`/`clear`/`prune_missing_panes`), so this process's writers
never race for SQLite's write lock at all and the 5 s busy timeout is left as the backstop for
*another process* on the same file. A retry would have been the second layer over a cause that is
intra-process by construction - every pane lives in one process - and the measurement says there is
nothing to retry *for*: a throwaway probe over one file (N writer threads, 300×16-row batches each)
went from **7 dropped batches at 8 writers and 15 at 16** (`database is locked` - the same message
`windows-smoke` showed) to **zero at both**, while committing *faster* (32.8k rows/s at 8 writers
against 26.1k, a dropped batch being wasted work) and within ~5% of a single writer (34.3k). Pinned
by `in_process_commits_serialize_on_one_file`, which fails on a bypassed guard (a commit that must
wait for it lands immediately) and passes with it; both stores are pre-opened in the test so only
the commit - not `open`'s DDL - can block. A poisoned guard logs once and proceeds unserialized
rather than skipping the write: the alternative loses the rows outright.

Commits: d17bac7

## CORE-11

**`PaneType`'s serde spelling disagrees with the GUI keys** - the enum is
`#[serde(rename_all = "kebab-case")]`, so `NewPaneParams.type` serializes as
`code-viewer`/`cli-view` while `PaneTypes.ALL`, `new-pane.rs`'s `VALID_TYPES`, the GDScript dispatch
and every wire example use `code_viewer`/`cli_view` (the pinned wire test in
`crates/gpty-ipc/src/types.rs` asserts the kebab spelling for the struct). Nothing breaks today
because the CLI builds its `params` with `serde_json::json!` strings and the GUI reads a Dictionary
- but a future caller that serializes the struct (the v0.11.1 Rust-side param validation is exactly
such a caller) produces a pane type the GUI rejects as unknown. Found while adding `cli_view` to the
enum. Fix: align the serde spelling with the GUI keys (and update the pinned test in the same
commit), or drop serde from the field if the struct is a test helper only. **Closed** by removing
the second spelling rather than correcting it: `PaneType` derives no serde naming at all -
`Serialize` writes `as_str()` and `Deserialize` goes through `parse()`, so the emitted set and the
accepted set are one definition and the kebab form (or any future attribute) cannot come back. The
same sweep removed the other three copies of the vocabulary: `pane_types()` in the manifest
validator and `valid_types()` in `new-pane` are derived from the new `PaneType::ALL` (which also
feeds the unknown-value error message), and the seam is now *read* rather than restated -
`pane_types_match_the_gui_registry_key_for_key` parses `PaneTypes.ALL` out of `pane_types.gd` with
`include_str!` and asserts key-for-key equality with the derivation, which the old count-only pair
of tests (`test_pane_types_all_has_six_entries` + a literal list) could not do: a `code_viewer` →
`codeviewer` rename on either side passed both. Mutating one spelling fails four tests, one of them
with the parsed registry as the right-hand side. The legacy `observer` alias survives where it
belongs: `FromStr` (so saved layouts still parse) and `new-pane`'s translation with its deprecation
warning.

Commits: d17bac7, 6cecfd6

## CORE-12

**God-object split** - closed on measurement: the seams that were real are extracted, and the rest
is cohesive-by-topic. (a) The `GptyTerminal` `#[func]` surface is filed by facet: `lib.rs` keeps the
class, the grid helpers and the session lifecycle (1690 -> 1003 lines), and `grid_api.rs` (287),
`history_api.rs` (158), `capture_api.rs` (183) and `bridge_api.rs` (109) carry the rest as
`#[godot_api(secondary)]` impl blocks - gdext's supported way to implement one class across files -
moving 305 doc lines and 47 exports losslessly, with `scripts/check-ffi-surface` re-spined to
attribute a `#[func]` to the class its enclosing impl block names (the old "first struct in the
file" rule silently dropped all 36 moved methods the moment the split landed, which is how it was
found) and to report a `#[func]` outside such a block. (b) `terminal_manager.gd`'s 247-line
divider-drag state machine became `tile_drag.gd` (868 -> 654 lines) behind thin delegators, so the
drag tests did not move - a self-contained machine over the tile list, the one block whose
extraction removes coupling rather than relocating it. (c) Refused, with reasons: the workspace
block-management / persistence / polling / palette regions each read the same
`_workspaces`/`_tm`/`_grid`/`_sidebar`/`_active` cluster, so a split re-injects half the owner or
adds a back-reference that only adds indirection (measured region-by-region, the largest single
candidate is 335 lines of pure glue), and `TerminalPane`'s renderer is a `Control` virtual -
extracting `_draw` is a delegation layer with no cohesion gain and no automated coverage
(manual-only per the testing docs).

Commits: d17bac7

## CORE-13

**Scrollback's last line survives a pane close, and the parallel test is no longer a race** - the CI
run for `d52e5ad` failed only
`history::tests::pushed_lines_reach_the_store_and_a_flush_waits_for_them` on the parallel
`cargo test --workspace` (serial passed; left 50, right 51). Two faults: the writer could take an
empty queue, then see `closed` after a push+close and break with that line still queued; and
`PaneHistory::drop` returned without waiting for the writer, while the test polled for up to 5 s.
Local scheduling hid both; CI's parallel runner hit the break. The writer now re-drains a closed
queue before breaking (once closed is observed, no later push is accepted), and Drop joins the
writer so the test asserts the store directly instead of polling. Verified: 20 repeated runs, both
CI test commands (serial + parallel), fmt and clippy.

Commits: 700273d

## CORE-14

**A damaged history store is a dead end: every pane warns on every launch and no scrollback is ever persisted again** - reported
2026-11-10 from a launch log: four
`Could not open history store for pane <id>: file is not a database` warnings
(`crates/gpty-gdext/src/lib.rs:334`, one per restored pane), while `user://history.db` was
56,938,496 bytes whose every 4096-byte page begins with a b-tree page type byte and which contains
no SQLite header and no `CREATE TABLE` anywhere - `sqlite3 .recover` fails with the same
`file is not a database`, so the schema page is gone and that file's scrollback is unrecoverable.
Nothing in the process could have written it (every history write goes through rusqlite), which is
exactly why the code has to survive it: `HistoryStore::open` treated `SQLITE_NOTADB` as a per-pane
warning and moved on, so persistence was dead for every pane until the user deleted the file by
hand. `open` now reads an unreadable store as a repairable condition:
`NotADatabase`/`DatabaseCorrupt` moves the file and its `-wal`/`-shm` siblings to
`history.db.corrupt` (siblings first, so a stale WAL cannot replay the damaged file's frames into
the replacement), a fresh store takes the path, and the whole open runs under the write guard so the
four panes restoring at startup cannot move the replacement each other just created - one warning,
one quarantine copy, bounded by the fixed name. Any other code (`SQLITE_CANTOPEN`, busy, read-only)
moves nothing, because the file is not what is broken. Verified live in a sandbox with the reported
file planted: one warning, `history.db.corrupt` byte-identical at 56,938,496 bytes, a fresh
`user_version=2` store, and output from two panes in it; tests
`an_unreadable_store_is_moved_aside_and_replaced`, `recovery_moves_the_wal_siblings_with_the_store`,
`a_store_that_cannot_be_opened_is_not_moved`, `concurrent_opens_of_a_damaged_store_replace_it_once`.

Commits: 88b9b06

## CORE-15

**A damaged vault index is the same dead end, one store over** - found 2026-11-10 while fixing **A
damaged history store is a dead end: every pane warns on every launch and no scrollback is ever
persisted again**: `VaultStore::open` (`crates/gpty-core/src/vault.rs:1432`) had the shape
`HistoryStore::open` had and none of the recovery - `Connection::open`, `busy_timeout`, a
`user_version` read, the pragmas - and its six call sites in `crates/gpty-gdext/src/vault_api.rs`
(`:125`, `:180`, `:233`, `:286`, `:365`, `:439`) each logged `vault index open failed (<db>): <e>`
and answered `vault index unavailable: file is not a database`, so a damaged `<state>/vaults.db`
left the Wiki pane's note list, search, link graph and backlinks dead until the user deleted the
file by hand. The database is a *cache of the vault* (`VaultStore`'s own doc says so, and
`index_vault` re-reads every note into it), so recovery loses nothing. Fixed: `VaultStore::open` now
routes through `gpty_core::store::open_with_recovery`, the one helper the scrollback store uses -
the process-wide write guard for the whole open, `NotADatabase`/`DatabaseCorrupt` read as
repairable, `<path>` and its `-wal`/`-shm` siblings moved to `<path>.corrupt` (siblings first, one
fixed name) and the caller's open retried, every other code left alone; `store.rs` also owns
`write_guard` and `restrict_to_owner`, and `history.rs`/`vault.rs` import them (no re-exports). A
recovered index is empty by construction and the next `index_vault` pass rebuilds it. Tests:
`a_damaged_index_is_moved_aside_and_rebuilt_from_the_vault` (two-note vault indexed, store
overwritten with `not a database`, reopen leaves a byte-identical `vaults.db.corrupt`, reindex
restores 2 notes, a live search hit and the `[[b]]` backlink),
`recovery_moves_the_wal_siblings_with_the_store` (now in `store.rs`), and the history store's three
recovery tests unchanged. Live: `scripts/smoke_pane_api.py`'s vault section overwrites
`state_dir()/vaults.db` and requires the next `gpty vault search` to answer the note and
`vaults.db.corrupt` to hold those bytes - recorded as
`FAIL [vault]: ... 'error: rpc error -32603: vault index unavailable: file is not a database'`
before the fix and PASS after. All six `vault_api.rs` sites and `vault_ipc.rs:134`'s `open_store`
inherit it with no call-site edits.

Commits: 88b9b06, aea17ed

## CORE-16

**The PTY input queue is unbounded, so a pane whose child stops reading grows the process** - fixed
2026-11-15 (build 0.8.4). Two bounded stages replace the unbounded ones: `STDIN_QUEUE_CAP` (256
messages) in `crates/gpty-core/src/engine.rs` and `WRITER_QUEUE_CHUNKS` (16 chunks) in
`crates/gpty-core/src/pty.rs`. `PtyHandle::send` answers `WouldBlock` instead of blocking a tokio
worker, and the task retries with a 1 ms async sleep, so a pane close can still abort it and drop
the handle that kills the child; `GptyTerminal.send_text`/`send_line` now return `bool`,
`TerminalPane._send_*` propagate it, `inject` answers a `refused` error when the queue is full and
`broadcast` reports a `refused` count. Test
`a_child_that_stops_reading_refuses_input_instead_of_growing_the_queue`: a `stty raw` child that
never reads refuses the 64 KiB injects within the 288-call loop and accepts at most 256 + 16 + 2; it
passed in 0.07 s. The unbounded build accepted all 288 sends before any refusal.

Commits: 29d3538, d1ccbbb

## CORE-17

**The unbounded-queue control asserted the kernel's appetite, not the queue cap** - found 2026-11-21
(build 0.8.6) when the pre-push gate failed twice and 2 of 8 serial suite runs failed on
`a_child_that_stops_reading_refuses_input_instead_of_growing_the_queue` with `accepted 288 calls`
(once above the writer-queue bound). Cause (`gate-lies`): the send loop yielded between calls, so
the terminal task handed chunks to the writer thread, and a raw-mode Linux master write absorbs
megabytes into the tty flip buffers before it blocks - the instrumented run showed only `READY` in
the grid and no write or backpressure error, i.e. all 288 x 64 KiB were swallowed by the kernel (a
fresh probe blocks after ~11 KiB, so saturation depends on the flip-buffer state the earlier output
left behind). A cumulative accepted count therefore measured kernel appetite while the queue never
filled. The burst is now sent without yielding, so nothing drains the ingress between calls and
`STDIN_QUEUE_CAP` is what refuses; the assertion is the cap itself. 20 serial suite runs and the
parallel pass are green.

Commits: 9696358

## CORE-18

**The motion tests sampled tweens by wall clock and read a freed ghost** - found 2026-11-21 by
windows-smoke run 44919008575 (build 0.8.6): `test_a_slide_close_exits_toward_the_split_edge`
awaited 150 ms against a 200 ms slide; on the runner the timer overshot the tween, the ghost was
freed, the `is_instance_valid` assert recorded a failure and the next line read `w.position` -
`Invalid access to property ... 'previously freed'` as a script error. Cause (`gate-lies`): a fixed
wait assumes the frame budget - one stalled frame expires the timer and the tween together - and GUT
continues after a failed assert. The transition tests now poll `PaneTransitions.playing()` to the
end state, sample the slide ghost and the crossfade's outbound half frame by frame while the
instance is alive (the unchanged rects distinguish out from back), and wait for the ghost's own free
because `_finish` clears the entry a frame before `queue_free` lands. GUT: 127 scripts, 1613 tests,
all passed.

Commits: 365dbed

## CORE-19

**Executable validation rejects system binaries in user namespaces and containers** - closed
2026-11-19. Cause (`platform-parity`): three copies of the owner check assumed host UID semantics,
so a spawn refused an owner the kernel reports as `/proc/sys/fs/overflowuid` (65534) while
`geteuid()` is the user. One rule now answers "may this file run": `pty::validate_executable_file` -
absolute, regular, not group/other-writable, owned by this user, root, or the overflow UID **only
where that UID is outside `/proc/self/uid_map`**, so a host with the identity map `0 0 4294967295`
accepts nothing new and an unreadable `/proc` fails closed - and
`pty::validate_untrusted_executable` adds the no-writable-ancestor walk for a path saved
tile/profile data chose. `transport::validate_gui_binary` and `resolve_omp_binary` now call the file
rule instead of their own copies, which also closes the package-manager case those copies refused (a
root-owned `/usr/bin/gpty-gui` or `/usr/bin/omp`); the user-chosen `GPTY_GUI`/`GPTY_OMP` keep only
the file rule because macOS's `/Applications` is group-writable and must not be refused. Tests:
`pty::tests::executable_owner_rule_admits_this_user_root_and_only_the_unmapped_overflow_uid`,
`pty::tests::a_uid_map_is_read_as_ranges_and_an_unreadable_one_is_not_evidence`,
`transport::tests::socket_validation::gui_binary_in_a_group_writable_directory_is_the_users_choice`,
`binary::tests::the_file_rule_is_shared_with_the_pane_spawn_gate`, and
`crates/gpty-core/tests/userns_executable.rs`, which re-execs itself under `unshare -Ur` and prints
the proof it asserts (`user namespace: euid 0, /usr/bin/sh owned by uid 65534`). Measured: before,
`unshare -Ur cargo test -p gpty-core --lib pty::tests::validate_executable_refuses_paths_another_user_controls -- --exact`
failed on `validate_executable("/bin/sh")`, and `unshare -Ur ./scripts/gut-check` aborted at its
first terminal fixture with
`Cannot start the pane's shell: executable belongs to another user (uid 65534): /bin/bash`, which
gut-check reports as a run it will not judge; after, that `cargo test` passes, all 21 `pty::tests`
pass inside the namespace (PTY spawn tests included), and `unshare -Ur ./scripts/gut-check` runs the
whole GUT suite there - 122 scripts, 1552 tests, 1552 passing, `All tests passed!`, exit 0, where
the same command previously aborted at its first terminal fixture. `Cause: platform-parity` - the
class's control now includes the self-hosting namespace test.

Commits: 80eebf6, 88389e4

## CORE-20

**A Windows absolute program path skipped executable validation** - found 2026-11-19 while unifying
the owner rule: `pty::validate_executable` waved through any program without a `/`, so
`C:\Tools\evil.exe` from a saved tile/profile was never stat'ed - `validate_program`'s separator
test knew about `\` and then handed the path to the function that did not. Fixed in the same commit:
the separator decision is `path_like(program, windows)`, used by `validate_program` and by
`validate_executable_for`, whose platform argument lets
`a_windows_absolute_program_is_not_treated_as_a_bare_name` assert the Microsoft spelling on every
platform (`path_like`'s own cases pin that a backslash stays an ordinary name byte on Unix). Limit:
not exercised on a real Windows host this session - `rust-windows` compiles the test
(`cargo check --workspace --tests`) and it runs on any Windows `cargo test -p gpty-core`.

Commits: 88389e4

## CORE-21

**Input reports success after the PTY writer thread exits** - closed 2026-11-25:
`write_with_backpressure` now takes the task's ingress receiver and returns whether the bytes
reached the writer; a non-`WouldBlock` error logs, calls `stdin_rx.close()`, and returns `false`, so
`PtyTerminalHandle::send_text`/`send_line` answer `false` from then on (tokio `try_send` answers
`Closed`) instead of promising delivery to a dead writer. The task stops writing user input and
emulator replies once the writer is gone, while the select loop keeps draining the read side and any
buffered `Resize`/`FlushCapture`/`AcknowledgeCapture` messages, so the exit code and a final capture
still land. The `inject`/`broadcast` refusal sentences and the GDExtension docs name the dead writer
as a cause. Reproduced before the fix with a scratch probe: a `BrokenPipe` write left the ingress
open and the next `send_text` answered `true`. Tests:
`a_terminal_write_error_closes_the_input_gate`,
`a_wouldblock_write_is_retried_and_keeps_the_input_gate_open`. Residual: a message accepted into the
ingress before the failed write is still lost (there is no per-message ack); every later send is
refused.

Commits: 9696358, 5b4a01d

## CORE-22

**The `send_line` doc says it appends a newline, while the PTY writes a carriage return** - found
2026-11-25 while documenting the refused-input contract: `crates/gpty-gdext/src/lib.rs` said
"appends `\n`", while `PtyHandle::write_line` pushes `b'\r'` (`crates/gpty-core/src/pty.rs`) and
both `crates/gpty-gdext/README.md` and `pitfalls.md` say `\r` is Enter. Fix: the lib.rs sentence
says `\r` (CR = Enter). No test: a doc claim whose authority is the code.

Commits: 5b4a01d

## CORE-23

**Hot-path timers are opt-in and bounded** - nothing times the work the app is asked about: pane
spawn, grid feed, the draw batch, IPC dispatch and the vault index. Fix: a small registry (Rust
`Instant` for engine paths, `Time.get_ticks_usec()` for GDScript paths) that records count, total
and max per named span, is off unless enabled in Settings → Performance or by an environment
variable, keeps a ring of recent samples, and logs only span names and microseconds at `debug`. A
disabled timer must compile to a branch, not a clock read, so enabling it is the only way frame
pacing can change.

## CORE-24

**Power draw is read where the OS exposes it, and says "unavailable" everywhere else** - a number
invented from CPU time would be worse than no number. Fix: one trait with a platform source per OS -
Linux `/sys/class/powercap/*/energy_uj` when readable and `/sys/class/power_supply/BAT*/power_now`
as the fallback, Windows ETW's Energy Estimation provider, macOS `powermetrics` only when an
already-privileged helper is present (otherwise unavailable) - with the source name and sample age
shown beside the value. When no source is readable the pane prints "not available on this system",
never an estimate.

## CORE-25

**A message queued in the writer-error window still answers delivered** - the v0.8.7 fix closes the
input gate only when the task processes the next queued message, so a `send_text` between the writer
thread's fatal write and that observation still returns true and the message is then dropped; on
Unix the read side closes with the writer and the task usually ends first, but ConPTY's 500 ms
`EXIT_DRAIN_QUIET_MS` keeps the window observable. Fix: `PtyHandle` owns
`writer_alive: Arc<AtomicBool>` (true at spawn), the writer thread stores false on a fatal
`write_all`/`flush` error, `PtyTerminalHandle` clones it, and `send_line`/`send_text` check it
before `try_send` and return false; keep `stdin_rx.close()` as the fallback and expose
`pub(crate) fn writer_alive()` for tests. Tests: a `#[cfg(windows)]` live test spawns a child, polls
the flag false while `task_finished()` is still false, then asserts the send is refused; a
`#[cfg(unix)]` unit test sets the flag false on a constructed handle and asserts the refusal; the
two existing gate tests stay green. The Unix end-to-end race is not asserted because it is
unobservable.

## CORE-26

**`gptyd` extraction spike** - move `WorkspaceEngine` + `IpcServer` + event socket into a standalone
Rust daemon; the Godot app becomes a rendering client over the same JSON-RPC (Godot-headless mode is
the interim only, not the destination). PTYs survive GUI close. Per
[ADR-0004](../../architecture/adr-0004.md), `gptyd` authenticates the `user-UI` client over a
dedicated UI attach channel (daemon-paired inherited `socketpair` fd or non-env session credential
outside `local-control` reach), never via a self-asserted role or `GPTY_SECRET` in env. Keep
`gpty-events.sock` as a separate local listener with the same `probe_existing`/single-instance
cleanup lifecycle as `gpty.sock` per [ADR-0002](../../architecture/adr-0002.md).

## CORE-27

**Grid wire protocol** - `term_get_diff` / `term_input` over the socket, reusing `TermGrid`'s packed
flat arrays as the wire format, with slow-client drop-and-resync and minimum-of-attached-clients
resize arbitration per [ADR-0002](../../architecture/adr-0002.md) (tracking only interactive
attached viewports so headless/non-viewport subscribers never clamp terminal dimensions).

## CORE-28

**Attach/reattach** - GUI close leaves the daemon running; reopen attaches to the live workspace;
`gpty attach` over SSH; `HistoryStore` serves pane read and scrollback across restarts.

## CORE-29

**A `game` pane type, registered on both sides of the vocabulary seam** - `game` joins
`PaneTypes.ALL` and the `PaneType` enum in `gpty-core`, spelled by `PaneType::as_str()` like every
other type, so `new-pane`, the plugin-manifest validator's closed set and the did-you-mean list pick
it up from the enumeration, and the key-for-key test between the Rust enum and `pane_types.gd` fails
on a one-sided rename. `sanitize_tile` accepts a `game` setting only from a closed set of built-in
game ids (the layout-trust rule: a file never names code), and an unknown id restores as the game
picker with a notice. Tests: the vocabulary test covers `game`; a tile with an unknown or
path-shaped id restores as the picker; the chosen game round-trips through a saved layout.

## CORE-30

**High scores live in a user-owned store** - A `GameScoreStore` on the `BasePersistenceManager`
pattern (typed reads, size caps, owner-only mode) keyed by game id. A layout, profile or IPC call
can carry the chosen game id but never a score or a saved game state, so a shared file cannot plant
a record. Tests: a corrupt or oversized entry costs only itself; a profile carrying a `score` field
has it stripped on restore; an unknown game id in the store is ignored.

## CORE-31

**A game pane holds no daemon state** - With the v0.11.0 daemon a game is GUI-local: it owns no PTY,
a reattached window restores the pane at the game's start screen (not mid-game), and only scores
persist. State it in AGENTS.md beside the pane-type rules. Tests: a `game` tile restores through
layout restore and through reattach without a PTY and without error.

## CORE-32

**`vaults.db` still reads `NotADatabase` mid-run on the Windows smoke** - found while fixing TERM-66
(2026-12-08, run 47966375260, head `45fbee0`): the primary's engine log carried `vault index
...vaults.db is unreadable (file is not a database); moving it aside to ...vaults.db.corrupt`
(`gpty_core::store::open_with_recovery`) *after* GUI-231 gave the restart child its own store dirs.
TERM-66's stall turned out to be the unanswered shutdown dialog, logged before any teardown stage,
so this warning is not the shutdown path re-opening the index - something corrupts the header
mid-run. The data cost is nil (the index is a cache and the next pass rebuilds it, CORE-15), which
is why this is robustness, not correctness. Fix direction: make the signal observable first - the
windows smoke's teardown already dumps the primary's engine log on failure; add a step after the
vault section that fails when the log contains `moving it aside` at all, then bisect the writer
candidates: the GUI-thread `vault_index` reindex racing the blocking-pool `vaultSearch` pass on
Windows file-lock semantics, or a `journal_mode=WAL` switch under a same-process second connection.
Quarantine tests (`store.rs`, `vault.rs`) all pass on Windows; only a real run produces the garbage
header.

## CORE-33

**Core authority owns live workspace and pane state** - [ADR-0001](../../architecture/adr-0001.md)
makes the Rust core the single authority for live workspace and pane state. Today the control
surface queues 23 methods through GDScript and answers them on the Godot frame loop
(`crates/gpty-gdext/src/ipc.rs:45-109,279-341`;
`godot/scenes/terminal/workspace.gd:3203-3217,3536-3565`), live process state sits in GDExtension
statics (`crates/gpty-gdext/src/lib.rs:67-80`), and PTY lifetime equals the Godot node lifetime
(`crates/gpty-core/src/engine.rs:148-180`; `crates/gpty-core/src/pty.rs:441-466`). Scheduled in
v0.9.0 ahead of v0.10/v0.11 feature work: phase (i)-(ii) of ADR-0001 in-process first - define a
core domain owning the pane/attachment/workspace registry and mutations with ordered change events
(plus an owned `CoreService` lifecycle replacing the `LazyLock` statics and the non-terminal
bridge / `cli_view` / `inspector` ownership boundary); move control handlers, validation and policy from
GDScript behind the FFI; dialog flows become server-to-client requests with deadlines. Gate:
existing Rust and GUT IPC/workspace tests pass and a control request completes without the Godot
frame loop.

## CORE-34

**Persisted stores have schemas, bounds and migrations** - [ADR-0005](../../architecture/adr-0005.md)
requires explicit schema versions and migrations, bounded reads, and atomic no-symlink-follow writes
across the 17 `user://` JSON stores and SQLite history/vault. Today `BasePersistenceManager` falls
back to direct target writes after rename failure and parses unbounded JSON
(`godot/scenes/autoloads/base_persistence_manager.gd:210-225,317-323,360-364`), schema/version
handling is ad hoc per store, and the vault allowlist mirror only refreshes at load/write
(`godot/scenes/autoloads/vault_registry.gd:86-96`). Scheduled in v0.9.3 right beside SEC-64: define
the schema/migration layer and one Rust storage helper per ADR-0005 with explicit per-bucket byte
caps (256 KiB prefs, 512 KiB trust/security including `TrustedStore` plugin concept consent, 4 MiB
workspaces/profiles/authored data) and a core-owned orphan sweep honoring `GUI-168` closed-workspace
retention; migrate existing files with a dual-read/upgrade path; add corruption, size, and symlink
fixtures plus migration tests. Depends on CORE-33 for ownership of session/domain state and builds
on SEC-64's atomic/bounded IO primitive.

## CORE-35

**Guard palette_from_csv slicing on char boundaries** - `palette_from_csv` now strips `#` and
requires the body to be 6 ASCII hex digits before slicing `0..2`, `2..4`, `4..6`, the same invariant
`scheme.rs::parse_hex` already enforces before its own slices (checked as the sibling sweep; it was
already safe and is unchanged). Previously the byte-length and `starts_with('#')` gate let a 7-byte
UTF-8 entry through to `&h[1..3]`, so user- or download-supplied theme CSVs such as `"#€€"` panicked
with `byte index 3 is not a char boundary` instead of leaving the slot at `SYSTEM_COLORS[i]` like
every other malformed entry. Valid `#rrggbb` entries parse identically; non-hex strings that
`u8::from_str_radix` would have accepted (e.g. a leading `+`) are now rejected as the format
document promises.

Reproduced before the fix on `dev` at `b7d899a4`: the new test panicked with `end byte index 3 is
not a char boundary; it is inside '€' (bytes 1..4 of string)` at `color.rs:93`. Regression test
`a_non_ascii_entry_is_ignored_instead_of_panicking` covers `"#€€"` (equal to `SYSTEM_COLORS`),
`"#é1123"` beside a valid `"#aabbcc"` entry, and the untouched tail keeping defaults. The row's
`.is_none()` wording predates the current `[[u8; 3]; 16]` return; the assertion being ignored is
equality with `SYSTEM_COLORS`.

Verification: `cargo test -p gpty-core` (all passed, including the 3 doctests); `cargo fmt --all --
--check`; `cargo clippy --workspace -- -D warnings`; `python3 scripts/docs-check`;
`./scripts/roadmap audit`; `./scripts/build-docs` rebuilt `godot/docs.json`.

Commits: f6c9a73

## CORE-36

**Bound write_with_backpressure retries so the select loop stays responsive** - `write_with_backpressure`
looped on `WouldBlock` with 1 ms sleeps inside the `stdin_rx` select arm, so a child that stopped
reading stdin froze `pty_rx`, `child_poll.tick()` and `timeout_sleep`. The awaited loop is gone:
`run_terminal_task` now keeps writes in a bounded `VecDeque<PendingWrite>` (`MAX_PENDING_WRITES =
64`), retried from the select loop on `WRITE_RETRY_MS = 1` ms, with `stdin_rx` gated while the queue
is non-empty so the existing bounded stdin queue still refuses input and ordering is preserved. A
`WouldBlock` leaves the write queued and the writer alive; a fatal error still logs, closes the
ingress and clears the queue. PTY output keeps draining while one write is stalled; past the pending
cap output polling pauses to keep reply generation bounded, and resumes once the child exits.

Reproduced before the fix at `93f6d718b0`:
`a_stalled_stdin_write_keeps_pty_output_and_child_exit_flowing` (Unix, `sh` with `stty raw -echo`
and a grandchild holding the pty open) failed at the `AFTER` assertion after 10.04 s while the stdin
and writer queues were full. After the fix it passes: `AFTER` reaches the grid and the task finishes
with exit code 0 through `child_poll` while the pty stays open. The unit tests
`a_terminal_write_error_closes_the_input_gate` and
`a_wouldblock_write_is_retried_and_keeps_the_input_gate_open` now exercise `flush_pending_writes`
(fatal clears the queue and closes the ingress; `WouldBlock` leaves the write queued and the gate
open, and the next pass delivers it).

Verification: `cargo test -p gpty-core` (all passed, including the new regression test and
doctests); `cargo fmt --all`; `cargo clippy --workspace -- -D warnings`; `python3
scripts/docs-check`; `./scripts/build-docs`; `./scripts/roadmap audit`.

Commits: 75eed12

## CORE-37

**Skip kill once the child has been reaped** - `PtyHandle::try_wait` now records a `reaped` flag
when `portable_pty::Child::try_wait` reports an exit, and `Drop for PtyHandle` returns before
`kill(-pid, SIGKILL)`, `_child.kill()` and the final non-blocking reap once that flag is set. Before
the fix all three ran unconditionally, so a handle whose child was reaped during the engine's
exit-drain window could signal a pid the kernel had already released and reused for an unrelated
process or group.

The reaped gate lives in `crates/gpty-core/src/pty.rs` and is paired with
`dropped_reaped_handle_does_not_signal_the_pid`: a fake `portable_pty::Child` reports a live `sleep`
victim's pid as its own, `try_wait()` reaps it, then dropping the handle asserts both that
`child.kill()` was never called and that the victim (spawned in its own process group so the group
kill can reach it) is still running. Without the early return the test fails through the victim
group kill and the kill counter.

Sibling check: `CliProcess::stop` (`crates/gpty-core/src/cli.rs`) already calls `refresh()` and
returns when `exit_reason` is set, so a reaped CLI child is not killed again; the two
`spawn_with_cwd` thread-spawn error paths act before a handle exists and before any reap, so they
are unchanged.

Verification: `cargo test -p gpty-core` (all passed, including the new regression test and
doctests); `cargo fmt --all`; `cargo clippy --workspace --all-targets -- -D warnings`; `python3
scripts/docs-check`; `./scripts/roadmap audit`; `./scripts/build-docs`.

Commits: 645176f

## CORE-38

**Keep complete trailing UTF-8 sequences intact in capped vault reads** - `vault::trim_torn_tail`
walked back over continuation bytes to a sequence lead, then only dropped the lead when `size - (cut
- 1) < need`; for a complete 2/3/4-byte trailing sequence that test was false, so `cut` stayed at
`lead_index + 1` and `bytes.truncate(cut)` discarded the continuation bytes, rendering U+FFFD. The
walk now compares the available bytes against the sequence's length, drops only a genuinely
incomplete tail, and otherwise leaves `cut` at `size`. Short files ending in a complete multibyte
sequence with no trailing newline (`hi` + `E4 B8 AD`, `C3 A9`, `F0 9F 98 80`) now read back intact;
a sequence the cap split is still dropped with no replacement glyph.

Sibling sweep: `godot/scenes/panes/text_read.gd` `_decode_utf8_prefix` already had the completeness
comparison (`cut = size if size - lead_index >= need else lead_index`);
`godot/scenes/panes/reasoning_pane.gd` `_truncate_utf8` always dropped the lead after the backward
walk, losing a complete trailing character when the byte cap landed on a sequence boundary (`éx` cap
2, `a中b` cap 4, `a😀b` cap 5), and now uses the same comparison.

Tests: `vault::tests::complete_trailing_utf8_sequences_survive_the_cap` (table of complete
2/3/4-byte tails, newline, torn 2/3/4-byte tails, ASCII, plus `read_note` over short files ending in
complete sequences) and the existing
`vault::tests::a_torn_utf8_tail_at_the_cap_is_dropped_not_replaced`;
`godot/tests/unit/test_reasoning_pane.gd`'s `test_the_turn_cap_keeps_complete_trailing_utf8`.

Verification: `cargo test -p gpty-core --lib vault::tests` (66 passed); `cargo fmt --all --
--check`; `cargo clippy -p gpty-core --all-targets -- -D warnings`; `./scripts/gut-check
test_reasoning_pane.gd` (32 passed); `python3 scripts/docs-check`; `./scripts/roadmap audit`;
`./scripts/build-docs`.

Commits: bfa94df

## CORE-39

**Canonicalize the parent directory before deleting a vault note** - `vault::delete_vault_note`
checked only the lexical `note_path` vocabulary and called `metadata` then `remove_file` on the
joined path, unlike `create_vault_note` and `rename_vault_note`'s destination. A vault directory
symlinked outside (`root/out` -> outside) made `delete_vault_note(root, "out/secret.md")` unlink a
file outside the vault. It now canonicalizes `path.parent()` through
`file::ensure_directory_inside(root, dir, rel_path)` before `metadata` and the unlink, so an
intermediate directory resolving outside the vault answers `NoteError::Outside`; an entry symlinked
out of the vault still unlinks as a link with its target untouched.

Reproduced before the fix on `45724bc743`: the new test `delete_vault_note(&root,
"out/secret.md").unwrap_err()` panicked with `called Result::unwrap_err() on an Ok value: ()`.

Doc mirror: `docs/content/docs/agents/security.md` vault containment bullet now names the
create/rename-destination/delete directory check and the new test.

Tests: `vault::tests::delete_refuses_a_directory_symlinked_out_of_the_vault` (unix; asserts
`NoteError::Outside` and the outside file survives), plus
`vault::tests::delete_and_rename_move_the_entry_not_a_symlinked_target` for the in-vault link rule.

Verification: `cargo test -p gpty-core --lib vault::tests` (67 passed); `cargo test -p gpty-core`
(367 lib + integration suites passed); `cargo fmt --all -- --check`; `cargo clippy -p gpty-core --
-D warnings`; `python3 scripts/docs-check`; `./scripts/build-docs`.

Commits: af01017

## CORE-40

**Check the source parent for symlink escape before renaming a vault note** - `vault::rename_vault_note`
validated only the lexical source path and called `file::ensure_directory_inside` on the destination
parent, so `std::fs::rename` followed a source directory symlinked out of the vault and moved an
outside note in (reproduced 2026-12-15 on `docs/ocr-triage-repro`: `rename_vault_note(vault,
"src/a.md", "dst/b.md")` returned `Ok(())` and the outside file landed at `vault/dst/b.md`). The
source parent now resolves through `file::ensure_directory_inside(root, &src_dir, rel_path)` exactly
like the destination: the checked canonical path joined with the validated file name is what
`metadata` and `std::fs::rename` act on, so a source directory symlinked outside the vault answers
`NoteError::Outside` and the outside file stays put, while a vanished or non-directory source parent
still answers `NotFound`. The source entry itself still moves as a link, its target untouched.

Tests: `vault::tests::create_and_rename_refuse_a_directory_symlinked_out_of_the_vault` (unix; `src`
symlinked to an outside directory holding `a.md`, `rename_vault_note(&root, "src/a.md", "moved.md")`
returns `NoteError::Outside`, the outside file's content is unchanged, and no destination claim
remains) and `vault::tests::renaming_moves_the_note_and_refuses_an_existing_destination` (vanished
and non-directory source parents return `NotFound`).

Doc mirrors: `docs/content/docs/agents/security.md` vault containment bullet names a rename's source
and destination; `docs/content/docs/agents/rust.md` creating/renaming/deleting paragraph mirrors the
same rule; `godot/docs.json` rebuilt.

Verification: `cargo test -p gpty-core --lib vault::tests` (67 passed); `cargo test -p gpty-core`
(368 lib + integration suites passed); `cargo fmt --all -- --check`; `cargo clippy -p gpty-core --
-D warnings`; `python3 scripts/docs-check`; `./scripts/build-docs`.

Commits: acc2d0f

## CORE-41

**Open create_vault_note through the validated directory** - implemented in `63ac066` (`fix(core):
act on the canonical directory checked for containment`, `Cause: race`):
`file::ensure_directory_inside` returns the canonical in-vault directory instead of `()` and
`vault::create_vault_note` joins the validated file name from `file::relative_parts` onto that
returned path before `file::create_new` and the stamp metadata. The sibling call sites were swept in
the same commit: `vault::delete_vault_note`, both parents of `vault::rename_vault_note`, and Kanban
`create_board_impl` all act on the canonical directory returned by the containment check. Current
HEAD (`4d3668e`) re-verified: `create_vault_note` opens `dir.join(name)` on the returned canonical
`dir`; no call site opens the lexical parent path.

Tests: `file::tests::ensure_directory_inside_returns_the_canonical_directory` pins the returned
canonical path for an in-vault directory symlink;
`vault::tests::create_and_rename_refuse_a_directory_symlinked_out_of_the_vault` and
`vault::tests::delete_refuses_a_directory_symlinked_out_of_the_vault` pin check-time refusal of
out-of-vault directory symlinks;
`vault::tests::a_note_can_be_created_but_never_over_an_existing_entry` and the delete/rename
contract tests pin normal behavior. Verification: `cargo test -p gpty-core --lib vault::tests` (67
passed), `cargo test -p gpty-core --lib file::tests` (1 passed), `python3 scripts/docs-check`,
`./scripts/roadmap audit`.

Doc mirrors: `docs/content/docs/agents/security.md` vault containment and
`docs/content/docs/agents/rust.md` creating/renaming/deleting paragraph name the canonical-directory
operation; `102171c` corrected their threat-model wording to record the remaining known limitation -
the returned path is still absolute and re-walked from `/`, so a parent or ancestor swapped for an
outside symlink after the check still needs directory-fd-relative `openat`/`unlinkat` with
`O_NOFOLLOW` - and `godot/docs.json` was rebuilt.

Commits: dff3d7d

## CORE-42

**Report failed history batch appends instead of flushing a dropped batch** - `PaneHistory::flush()`
no longer reports a committed queue when the writer dropped a batch. `spawn_writer` now treats a
batch as committed only when the store lock is held and `HistoryStore::append_batch` returns `Ok`;
on a SQLite error or a poisoned store lock the rows are recorded via `QueueInner::failed` (sticky
for the queue's lifetime), and `LineQueue::wait_committed` returns false when `pending == 0` but
rows failed, so the `history_api.rs` shutdown hook warns "Scrollback did not finish committing
before exit" instead of treating lost scrollback as a clean flush. `enforce_cap` failures remain
logged warnings because the batch itself committed. Reproduced before the fix: a store set to
`PRAGMA query_only = ON` rejected the insert, dropped the batch, and `flush()` returned true; test
`flush_reports_a_dropped_batch_when_the_store_rejects_it` in `crates/gpty-core/src/history.rs`
asserts `!flush()` and an empty store, and `a_full_queue_drops_only_past_the_retention_window`
covers the `flushed(rows, committed)` signature. Documented in
`docs/content/docs/agents/pitfalls.md`.

Commits: 8fc2011

## CORE-43

**Report a dropped PTY resize from TerminalHandle::resize** - `SpawnedTerminal::resize`
(`crates/gpty-core/src/engine.rs`) now treats the grid and PTY half of a resize as all-or-nothing on
both failure paths. `PtyTerminalHandle::resize_pty` returns `false` only when the bounded control
queue is full; a closed queue means the terminal task has ended, which is not a refusal (`true`), so
no PTY is left to keep in step and `resize` still applies the grid half. `resize` queues the PTY half
before mutating the grid: a full-queue refusal returns `false` with the grid still at its old size,
so the pane's existing `_resize_pending` debounce retries the same dimensions instead of hitting the
equal-dimension fast path with a permanently stale PTY. Dimensions pass through one
`clamp_terminal_dimensions` helper (`1..=u16::MAX`) shared by spawn and resize, removing the
truncating casts and the spawn/resize clamp mismatch; spawn now creates its grid at the same clamped
size it hands the PTY. Tests:
`a_full_control_queue_reports_a_dropped_resize_and_the_retry_reaches_the_child` fills the 256-slot
control queue with resize messages, asserts the next `resize` returns `false` and leaves the grid at
24×80, waits for the FIFO sentinel to drain, then asserts the retry returns `true`, moves the grid
to 30×90 and the child's `stty size` reports `30 90`;
`terminal_dimensions_clamp_to_the_pty_window_range` pins the `1..=u16::MAX` clamp. Existing
`control_commands_are_serviced_while_a_stdin_write_is_stalled` now asserts the resize is accepted
while stdin is saturated, and `a_resize_reaches_the_grid_and_the_child` /
`a_refused_resize_leaves_the_child_where_it_was` continue to pin the happy path and the
poisoned-grid refusal.

Doc mirrors: `crates/gpty-gdext/README.md`'s `resize_grid` row and `crates/gpty-gdext/src/lib.rs`'s
`resize_grid` doc now name the full/closed control queue and the ended task alongside the poisoned
grid lock as `false` reasons. Verified with `cargo fmt --all -- --check`, `cargo clippy --workspace
--all-targets -- -D warnings`, and `cargo test -p gpty-core`.

Commits: 5d31f10

## CORE-44

**Skip the CRLF restore for a capture with zero buffered chunks** - `finalize_state` in
`crates/gpty-core/src/engine.rs` now inserts a capture's raw chunks into `buffers` only when at
least one chunk carries bytes, so a capture finalized with zero buffered chunks leaves no entry and
`take_chunks` returns `None` for both `AcknowledgeCapture` and `FlushCapture`. Acknowledging an
empty capture no longer reaches the no-newline branch that fed `\r\n`, so the grid keeps its cursor
and gains no blank line; skipping the entry also stops empty captures occupying a
`MAX_BUFFERED_CAPTURES` slot and evicting a real capture's chunks. Reproduced before the fix:
`test_handle_command_acknowledge_empty_capture_leaves_grid_untouched` begins a capture, finalizes it
with no output, acknowledges it through `handle_command`, and saw cursor `(1, 0)` instead of `(0,
0)`; it now passes alongside the 373-test `gpty-core` suite (`engine::tests`: 40 passed). Doc
mirrors: `docs/content/docs/agents/concept-capture.md` and `docs/content/wiki/gpty/capture.md` note
that a zero-byte capture leaves the grid untouched. Verified with `cargo fmt --all -- --check`,
`cargo clippy -p gpty-core --all-targets -- -D warnings`, and `cargo test -p gpty-core`.

Commits: a1fb369

## CORE-45

**Do not silently drop capture flush and acknowledge commands** - `PtyTerminalHandle` now splits the
control path in `crates/gpty-core/src/engine.rs`: `Resize` keeps its bounded `resize_tx`/`resize_rx`
queue and the existing full-vs-closed `resize_pty` contract (CORE-43), while `FlushCapture` and
`AcknowledgeCapture` travel on an unbounded fixed-size `capture_tx`/`capture_rx` channel serviced by
`run_terminal_task` as its own select arm. A full resize queue or a stalled stdin write can no
longer discard them; the send only fails once the terminal task has ended, when no grid remains to
update. Reproduced before the fix: the new current-thread test
`engine::tests::capture_commands_are_not_dropped_when_input_and_resize_queues_are_full` filled both
bounded queues, finalized a flush capture (`flushed output\r\n`) and an acknowledge capture
(`consumed by receiver\r\n$ trailing prompt`), issued `flush_capture`/`acknowledge_capture`, and
observed neither reach the grid (10.06 s timeout failure). After the fix it passes in 0.09 s
alongside the existing full-resize-queue refusal test. Verified with `cargo fmt --all -- --check`,
`cargo clippy -p gpty-core --all-targets -- -D warnings`, `cargo test -p gpty-core`, and `python3
scripts/docs-check` (273 markdown files, 1207 roadmap rows). Doc mirrors:
`docs/content/docs/agents/concept-capture.md` names the resize/capture channel split and the
guaranteed capture commands; `docs/content/docs/agents/pitfalls.md` records that control commands
are not input backpressure and why the capture command channel is unbounded (fixed-size capture ids,
live captures bounded by `MAX_BUFFERED_CAPTURES`); `crates/gpty-gdext/src/lib.rs` and
`crates/gpty-gdext/README.md` say "bounded PTY resize queue"; `godot/docs.json` was rebuilt via
`scripts/build-docs`.

Commits: 314740a

## CORE-46

**Do not feed the line parser while a capture withholds output** - `run_terminal_task`
(`crates/gpty-core/src/engine.rs`) now feeds `LineParser` and consumes `take_declared_state()` only
in the non-capture branch of its PTY-read arm. An active capture buffers raw bytes and suppresses
the grid as before, and leaves the live parser untouched, so withheld bytes never enter the
persistent `current_line`/`cr_stash` state. A partial line printed during a capture can no longer
merge with the first line completed after the capture ends, history `store_line` output and concept
matching stay uncontaminated, and replayed capture bytes cannot re-declare Tier 2 state (`capture
finalize` and `FlushCapture` already use fresh local parsers).

Reproduced before the fix:
`engine::tests::capture_withheld_bytes_do_not_merge_into_history_after_capture_ends` starts a
`^BEGIN$` capture from a shell, prints the partial `WITHHELD_PART` inside the capture, ends the
capture via `stop_on_input`, then prints `_TAIL\n`. Pre-fix `grid.recent_lines` was `["BEGIN",
"WITHHELD_PART_TAIL"]` and the test failed; post-fix the tail is standalone `_TAIL` with no withheld
bytes in history, and the full `cargo test -p gpty-core` run is green (375 unit tests plus
integration binaries). Verified with `cargo fmt --all -- --check`, `cargo clippy -p gpty-core
--all-targets -- -D warnings`, `cargo test -p gpty-core`, and `python3 scripts/docs-check` (273
markdown files, 1207 roadmap rows). Doc mirrors: `docs/content/docs/agents/concept-capture.md`
states the parser is withheld with the grid during capture; `docs/content/wiki/gpty/capture.md`
records the same under "Starting a capture"; `godot/docs.json` and `godot/knowledge.json` were
rebuilt via `scripts/build-docs` and `scripts/build-wiki`.

Commits: c6a2c4a

## CORE-47

**Reap the child after kill instead of a single non-blocking try_wait** - `crates/gpty-core/src/pty.rs`
now exposes one `kill_and_reap_child` helper: it signals the child's process group on Unix, calls
`child.kill()`, and then polls `try_wait` in a bounded loop (`REAP_ATTEMPTS` 20 × `REAP_INTERVAL` 5
ms, the same post-SIGKILL window `CliProcess` already used, now shared from `pty.rs`) so a child
whose SIGKILL has not been delivered at the first probe is still collected. `Drop for PtyHandle`
uses the helper (and sets `reaped = true`) instead of a single non-blocking `try_wait`, and both
`spawn_with_cwd` reader/writer thread-spawn error arms use it too, so they also take the process
group and reap their child. Reproduced before the fix: the deterministic
`dropping_a_live_pane_reaps_its_child` test wraps a real spawned `sleep 30` in a `Child` whose first
post-kill `try_wait` returns `None`; with the old single probe it panicked `the child <pid> was left
a zombie after drop`, and with the bounded reap it passes, with `waitpid` reporting `ECHILD`.
`crates/gpty-core/src/cli.rs` keeps its bounded reap loop but imports the shared constants. Verified
with `cargo fmt --all -- --check`, `cargo clippy -p gpty-core --all-targets -- -D warnings`, and
`cargo test -p gpty-core` (all unit/integration binaries and doctests pass). No user-facing doc
mirror changed; `docs/content/docs/agents/rust.md` already states the teardown contract.

Commits: 99f85fd

## CORE-48

**Re-check the note stamp immediately before the rename** - `write_vault_note`
(`crates/gpty-core/src/vault.rs`) gets the immediate pre-rename stamp recheck through the shared
`file::atomic_replace` / `atomic_replace_with` helper (`crates/gpty-core/src/file.rs`): the writer
checks the target's `(mtime, size)` stamp before staging and again via `regular_metadata`
immediately before `std::fs::rename`. The pre-rename recheck landed in `f5fc53f` (CORE-61); this row
makes the contract explicit and pins it. Reproduced deterministically with a test-only
`file::before_restat_once` seam that lands an external edit after the temporary file is written and
before the final recheck: the new `vault::tests::a_note_edited_during_a_save_is_not_overwritten`
asserts `write_vault_note` answers `NoteError::ChangedOnDisk`, the external content survives
byte-for-byte, and no `.gpty-write-*` temporary remains. The residual window is documented
explicitly in `write_vault_note`, `file::atomic_replace`, and the agent guide mirrors: the final
recheck and the rename are not a true CAS, so an external write landing between them is still
replaced; closing it needs an OS-level compare-and-swap or an advisory lock shared with every
writer.

Doc mirrors: `docs/content/docs/agents/rust.md` note-editing bullet and
`docs/content/docs/agents/kanban-board-format.md` writer paragraph state the two stamp checks and
the residual check-then-rename window.

Verification: `cargo fmt --all -- --check`; `cargo clippy -p gpty-core --all-targets -- -D
warnings`; `cargo test -p gpty-core` (unit tests including
`a_note_edited_during_a_save_is_not_overwritten`, integration suites, doctests pass); `python3
scripts/docs-check` (273 Markdown files, 1207 roadmap rows); `./scripts/build-docs` and `--check`
(101 documents).

Commits: fe0cef8

## CORE-49

**Wrap reresolve_links' update loop in a transaction** - `VaultStore::reresolve_links`
(`crates/gpty-core/src/vault.rs`) now reads the vault's notes and links and applies every changed
`UPDATE links SET resolved` in one SQLite transaction (`self.conn.unchecked_transaction()`), ordered
by `src, seq`, committing only after the whole loop succeeds. A failure or process exit partway
through rolls the pass back instead of leaving the vault's derived resolutions half-updated
indefinitely (the index pass only calls re-resolution when `added`/`removed` moved). Pinned by
`vault::tests::a_mid_loop_failure_leaves_no_partial_resolutions`: two notes both resolving to a
newly added target, a `BEFORE UPDATE ON links` trigger aborting on the second `src = 'z.md'`, and an
assertion that `a.md` stays unresolved after the error while the next pass resolves both rows.
Reproduced red against the autocommit loop before the fix. Doc mirror: the wikilinks bullet in
`docs/content/docs/agents/rust.md` states the all-or-nothing guarantee. Verification: `cargo fmt
--all -- --check`; `cargo clippy -p gpty-core --all-targets -- -D warnings`; `cargo test -p
gpty-core` (unit/integration/doc tests pass, including the new regression test); `python3
scripts/docs-check`; `./scripts/build-docs --check`.

Commits: a5e509d

## CORE-50

**Delete notes and links rows atomically in remove_missing** - `VaultStore::remove_missing`
(`crates/gpty-core/src/vault.rs`) now reads the vault's stored note paths and deletes each vanished
note's `notes` and `links` rows in one IMMEDIATE transaction (`Transaction::new_unchecked`),
committing both or neither; a failure or process death between the deletes can no longer orphan a
`links` row with no `notes` row, which no later pass could find (`remove_missing` enumerates `notes`
and `prune_dead_vaults` selects distinct `vault_id` from `notes`). The same two-statement delete in
`drop_vault_rows` (reached by `prune_dead_vaults` and `clear_vault`) is wrapped the same way,
deleting links before notes. Pinned by
`vault::tests::a_mid_delete_failure_leaves_no_orphaned_link_rows` and
`vault::tests::a_mid_vault_drop_failure_leaves_no_orphaned_link_rows`: a `BEFORE DELETE ON links`
trigger aborts the links delete and each test asserts the notes delete rolls back with it, no
orphaned link row remains, and a retry after dropping the trigger removes both tables' rows. Both
tests reproduced red against the autocommit statements before the fix. Doc mirror:
`docs/content/docs/agents/rust.md`'s wikilinks bullet states the atomic delete guarantee.
Verification: `cargo fmt --all -- --check`; `cargo clippy -p gpty-core --all-targets -- -D
warnings`; `cargo test -p gpty-core` (388 unit, integration and doc tests pass); `python3
scripts/docs-check`; `./scripts/build-docs --check`.

Commits: c526241

## CORE-51

**Guard concept_probe's median sample against an empty run** - `crates/gpty-core/examples/concept_probe.rs:252`
`samples[samples.len() / 2]` panics with an index-out-of-bounds when `samples` is empty, which is
reachable from the user-supplied `seconds` argument: `"0"` parses fine, the `while start.elapsed() <
Duration::from_secs(0)` body never runs, and the median indexing then panics. A negative or
non-numeric argument silently falls back to 6, so the only way to hit the panic is exactly the case
a user typo produces. Clamp/validate the argument and guard the empty case (also note that for an
even sample count this takes the upper of the two middle values rather than a true median, biasing
the headline number). Verified 2026-12-15: With `seconds = 0` (252-255), the `while start.elapsed()
< Duration::from_secs(0)` at 228 never runs, leaving `samples` empty, and line 242 indexes
`samples[samples.len()/2]` = `samples[0]`, panicking out of bounds. Recipe: Run `cargo run --example
concept_probe -- 0` and observe the index-out-of-bounds panic at line 242. Consequence inferred, not
reproduced.

## CORE-52

**Measure the history text cap in bytes rather than characters** - `crates/gpty-core/src/history.rs:317`
`LENGTH(text)` in SQLite counts **characters**, not bytes, for TEXT values. The cap is named and
documented as a byte bound ("Bytes of text a pane's store may retain per retained row",
`RETAINED_BYTES_PER_ROW`), and `LineQueue::push` accounts bytes with `text.len()` (actual UTF-8
bytes). For non-ASCII output (e.g. CJK logs), the SQL trim measures roughly 1/3 of the real byte
count, so the store can retain up to ~3x the intended bytes on disk. Use `LENGTH(CAST(text AS
BLOB))` (or `octet_length` on newer SQLite) in both the SUM and the DELETE to make the trim actually
byte-based and consistent with the queue's accounting. Verified 2026-12-15: `LENGTH(text)` at 318
and in the windowed SUM at 329 counts characters, while `byte_cap` is documented as a byte budget
(303-306); CJK output lets the store retain up to ~3x the intended bytes. Recipe: Feed a pane mostly
CJK output past `RETAINED_BYTES_PER_ROW` and observe the retained SQLite text exceeds the byte cap
by roughly the UTF-8 expansion factor. Consequence inferred, not reproduced. Follow-up of closed
CORE-9.

## CORE-53

**Strip the BOM once before sniffing every scheme format** - `crates/gpty-core/src/scheme.rs:52`
`trimmed` (BOM- and whitespace-stripped) is only used for the plist/JSON sniffing;
`has_base16_key(text)`, `toml::from_str(text)` and `legacy_tokens(text)` all see the raw BOM. A
BOM-prefixed Base16 file whose first key is `base00:` or a BOM-prefixed CSV therefore fails import,
contradicting the BOM-tolerant sniffing described in the module docs. Strip the BOM once at the top
and use that text for all format detection. Verified 2026-12-15: scheme.rs:53 computes BOM-stripped
`trimmed` only for plist/JSON; has_base16_key(text) (174) tests strip_prefix("base00") per line so a
BOM on line 1 hides base00; parse_yaml_subset strips BOM but looks for `colors`, and
legacy_tokens(text) parses the BOM-prefixed first token as non-hex and bails. BOM-prefixed
Base16/TOML/CSV files fail as NOT_A_SCHEME despite the BOM-tolerant sniffing. Recipe: Call
parse_scheme("\u{feff}#ff0000,#00ff00,...") or BOM+base00 YAML: returns not-a-scheme. Consequence
inferred, not reproduced.

## CORE-54

**Truncate capped CLI lines on a UTF-8 boundary** - `crates/gpty-core/src/cli.rs:391` The byte cap
is applied at an arbitrary byte offset, so a multi-byte UTF-8 character straddling `MAX_LINE_BYTES`
is cut in half and `from_utf8_lossy` turns both halves into U+FFFD — long non-ASCII CLI output
(CJK/emoji log lines) is silently corrupted at every boundary. Consider backing off the split point
to the last character boundary (`floor_char_boundary`) before flushing the piece. Verified
2026-12-15: The cap check at line 391 fires before pushing the next byte, so a multi-byte character
started at `max-1` is flushed incomplete at line 392 and `from_utf8_lossy` emits U+FFFD for both
halves; no `floor_char_boundary` backoff exists. Recipe: Feed a single line longer than
MAX_LINE_BYTES containing CJK/emoji via a CLI pane and observe replacement characters at each cap
boundary. Consequence inferred, not reproduced.

## CORE-55

**Keep upsert_batch's link resolutions consistent with its doc contract** - `upsert_batch`
(`crates/gpty-core/src/vault.rs:1523-1535`) rewrites links only for rows in the batch; links stored
on other, already-indexed notes that now resolve to a newly added path keep their stale `resolved`
value until `reresolve_links` runs, contradicting the doc at `:1472-1474` ("a caller never has to
remember a second call"). The index pass happens to compensate (`:2030-2034` calls `reresolve_links`
when `added`/`removed` moved), so direct callers of the public method are the exposure. Fix:
re-resolve the affected vaults here, or narrow the doc contract to require the second call. Test:
`upsert_batch` a note linking `[[b]]`, then `upsert_batch` a new `b.md` — the first note's link
resolves without a separate call. Hosted deepseek-flash rescan 2026-12-14, verified 2026-12-15 by
code read; consequence inferred, not reproduced.

## CORE-56

**Preserve read-only owner bits in owner_only restrictions** - `restrict`
(`crates/gpty-core/src/owner_only.rs:116`) `fchmod`s to `want` (`0600`/`0700`) whenever `meta.mode()
& 0o077 != 0` (`:106-108`), so a user-owned `0444`/`0555` store gains the owner-write bit,
contradicting the module's "Never loosen" invariant in the header (`:22`). Narrow (requires a mode
with group/other bits and owner read-only), but a real mismatch. Fix: preserve the existing owner
bits while stripping only `0o077` (e.g. `meta.mode() & 0o700`), or document explicitly that owner
write is intentionally restored. Test: a `0444` file owned by the current user stays `0444` after
`restrict_file`. OCR sweep 2026-12-14 (local Qwen4-35B-A3B, no backticked identifier), triaged
2026-12-15 by direct read; consequence inferred, not reproduced. Follow-up of closed SEC-31.

## CORE-57

**Describe the generated pattern length accurately in concept_probe** - `crates/gpty-core/examples/concept_probe.rs:99`
Despite the doc comment ("each a trigger of `MAX_TRIGGER_LEN` bytes and `MAX_CONDITIONS` conditions
of the same size"), the generated patterns are nowhere near the cap: for `"noprefilter"` the unit is
19 bytes, so `repeats = (1024 - 4 - 4) / 19 = 53` and the formatted trigger is
`(?:[a-z0-9]{3}[-_]){53}` — 25 bytes; for `"literals"` it is ~54 bytes. Every "ceiling" row in the
recorded table therefore measures a ~25/54-byte trigger, not a maximum-length one, and the reported
comparison against `MAX_LINE_LEN` lines is not what the header claims. Derive the repeat count from
the *trimmed* unit length and pad/assert that the result actually reaches `MAX_TRIGGER_LEN` (and add
the same assert used for `conditions`) so the measurement matches the documentation. Verified
2026-12-15: Lines 99-103 emit `(?:<unit>){repeats}`, whose pattern string stays ~23 bytes regardless
of repeats, yet the doc at lines 86-87 claims each trigger is MAX_TRIGGER_LEN bytes; the 'ceiling'
rows therefore measure far below the cap. Recipe: Run the concept_probe example and compare the
generated trigger's byte length against MAX_TRIGGER_LEN as the header at lines 86-87 claims.
Consequence inferred, not reproduced.

## CORE-58

**Sync the gpty-core module map with the public modules** - `crates/gpty-core/src/lib.rs:29` The
Module Map table is out of sync with the actual public module list: `color`, `history`, `keymap`,
`links`, `lock`, and `vault` are declared as `pub mod` below but have no row in the table. Since
this table is presented as the orientation map for the crate's modules, contributors may not
discover these six modules (or may assume they are not part of the public API). Consider adding rows
for the missing modules or noting that the table is partial. Verified 2026-12-15: The Module Map
table (rows 16-29) omits `color` (56), `history` (62), `keymap` (63) and `links` (64), all declared
`pub mod` in the shown list. A real, verifiable documentation gap with low impact. Recipe: Compare
the Module Map rows at lines 16-29 with the `pub mod` list at lines 54-64: color, history, keymap
and links have no table row. Consequence inferred, not reproduced.

## CORE-59

**Describe the bounded PTY writer queue in the pty.rs comment** - the comment at
`crates/gpty-core/src/pty.rs:635-640` says the input queue is "unbounded", but the line below
creates `sync_channel::<Vec<u8>>(WRITER_QUEUE_CHUNKS)` (16) whose `send` returns `WouldBlock` and
whose backpressure contract lives in `WRITER_QUEUE_CHUNKS` and `PtyHandle::send`; a reader following
the comment could "fix" the channel to be unbounded and reintroduce the process growth the bounded
queue prevents. Update the comment to describe the bounded queue and the `WouldBlock`/retry
behaviour. Hosted deepseek-flash rescan 2026-12-14, verified 2026-12-15 by code read. Follow-up of
closed CORE-16.

## CORE-60

**Kanban parses single-file boards without losing source spans** - shipped `gpty_core::kanban` with
the versioned `board_version: 1` lexer and owning `BoardDoc`/`Column`/`Card` models. Frontmatter,
headings, cards, indented bodies, fields, and inline links carry half-open UTF-8 byte spans plus
inclusive one-based line spans; `to_source()` retains every original byte, including CRLF, comments,
quoting, unknown fields, and arbitrary plain Markdown. Task markers provide
open/in_progress/blocked/done defaults, explicit status overrides them, scalar duplicates keep the
first value with bounded warnings, and strict Gregorian dates reject invalid input. `@assignee`,
`#tag`, `!priority`, and `[key:value]` recognition excludes code spans, fenced code, complete inline
links/images, and escaped sigils. Board `read_only` and independent `detail_edit: full | prose_only
| read_only` policies are parsed into capabilities; unsupported versions and arbitrary non-board
Markdown are not writable. No filesystem mutation, directory traversal, FFI, UI, or roadmap mapping
is included.

The shared corpus covers escaping, fences, link precedence, malformed YAML, unknown fields,
independent policies, CRLF, UTF-8, plain Markdown, and the 64-diagnostic cap with overflow counting.
`kanban_fixture_corpus_matches_contract_and_round_trips` round-trips every fixture;
`kanban_spans_reproduce_their_exact_source_bytes_and_lines` validates span boundaries and exact
field/link content. Fifteen unit tests cover calendar, policy, source-span, and malformed-input
edges. Fuzz-found whitespace-only frontmatter slicing and reviewer-found link-offset, nested-policy,
backtick, apostrophe, image, priority, blank-line, and scalar regressions all have named tests.

Verification: `cargo fmt --all -- --check`; `cargo clippy -p gpty-core --all-targets -- -D
warnings`; `cargo test -p gpty-core kanban` (18 passed); `cargo test -p gpty-core vault` (64
passed); `ASAN_OPTIONS=detect_odr_violation=0 cargo +nightly fuzz run kanban -- -max_total_time=5
-max_len=65536 -timeout=10 -rss_limit_mb=2048` (179,663 runs, no crash); `python3
scripts/docs-check` (270 Markdown files, 1,189 rows); `./scripts/build-docs` and `--check` (98
documents, version 206c077cad5f753c). The normative page is
`docs/content/docs/agents/kanban-board-format.md`, linked from AGENTS.md, and
`fuzz/fuzz_targets/kanban.rs` is registered in the independent fuzz workspace.

Commits: 2452757

## CORE-61

**Kanban single-file mutations are contained and crash-safe** - shipped bounded
`load_board`/`load_board_with_index` and exclusive starter creation plus `move_card`,
`reorder_card`, `update_card`, `create_card`, `delete_card`, `create_column`, `rename_column`, and
`delete_column`. A `LoadedBoard` owns its root/relative-path identity, parsed source, full-precision
`(mtime_ns, size)` stamp, and effective policy. Root/index read-only is inherited with OR;
independent detail policy takes the more restrictive value, so a nested `read_only: false` cannot
re-enable writes and a read-only index may still permit `prose_only` details. Arbitrary Markdown
remains non-writable.

The vault and Kanban now share `crates/gpty-core/src/file.rs` for ordinary relative-path validation,
canonical root/containment, regular-file checks, nanosecond stamping, capped strict-UTF-8 reads,
parent-contained exclusive `create_new`, and atomic replacement. Vault note error codes and behavior
remain covered by its 64 scoped tests. The writer checks the stamp before staging and again before
rename, creates one hidden sibling temporary, closes it before permission copy/rename, preserves the
target mode, and removes temporary files on failure. No owner-only mode is imposed and no second
file is renamed or rolled back.

Golden tests prove title/status/metadata/body edits and card moves preserve unrelated bytes, unknown
fields, interstitial Markdown, and CRLF. Additional cases cover create/update/delete/column round
trips, stale conflicts, outside symlinks, non-regular files, exclusive creation and parent escapes,
inherited read-only with independent detail policy, no-op read-only refusal, exact empty task lines,
grouped same-offset edits, idempotent bodies, balanced/unbalanced fences, escaped details, invalid
dates, and Unix mode preservation. Injected temporary-write, permission-copy, and rename faults all
leave the original byte-exact with no temporary file. The same replacement goldens run on Windows
without a containment exception.

Verification: `cargo fmt --all -- --check`; `cargo clippy -p gpty-core --all-targets -- -D
warnings`; `cargo test -p gpty-core kanban` (37 passed); `cargo test -p gpty-core vault` (64
passed); `ASAN_OPTIONS=detect_odr_violation=0 cargo +nightly fuzz run kanban -- -max_total_time=8
-max_len=65536 -timeout=10 -rss_limit_mb=2048` (27,775 runs, no crash; outside-root sentinel
unchanged); `python3 scripts/docs-check` (270 Markdown files, 1,189 rows); `./scripts/build-docs`
and `--check` (98 documents, version e786ec9a329d0d06). The normative storage contract is
synchronized in `docs/content/docs/agents/kanban-board-format.md`.

Commits: f5fc53f

## CORE-62

**Kanban detail sections use single-file guarded writes** - shipped `detail_read(path, root,
fragment)` and `detail_write(path, root, fragment, expected_stamp, replacement_section)` in
`gpty_core::kanban`. The `root` is a bounded `LoadedBoard`, supplying private canonical root
identity and inherited policy rather than a caller-selected policy string. Target frontmatter can
only restrict effective `detail_edit`; explicit detail policy remains independent of board/index
read-only, while absent metadata defaults read-only targets to read-only and writable targets to
full.

The `BufReader` heading scanner skips closed frontmatter and fenced code, resolves
documentation-style slugs, and returns exactly one section including nested content but excluding
the next same-or-higher heading. Same-level duplicates return `duplicate_fragment`, cross-level
collisions `ambiguous_fragment`, and missing/invalid fragments bounded errors. It scans the whole
parent for uniqueness and strict UTF-8 validity but accumulates only the selected section. Parent
files cap at 64 MiB, sections/replacements at 2 MiB, and fragments at 1024 bytes. `DetailSection`
returns text, byte/line span, CRLF identity, target stamp, fragment, and effective policy.

Writes recheck containment, regular-file type, fragment uniqueness, expected stamp, and policy
before staging. The shared `file::atomic_replace_with` streaming helper copies prefix/suffix lines
through `BufWriter`, splices only the selected span, preserves mode, rechecks stamp, and renames
once; no second path-security or atomic-writer implementation exists. A required trailing LF/CRLF is
restored before an adjacent heading and the section cap is rechecked. Full replacements may change
the heading fragment without touching another file. `prose_only` preserves the exact `## AREA-N`
heading, bold title prefix, and every `Commits:` line in order; added/removed/reordered provenance
and slug-equivalent injected ID headings are refused before staging.

Tests cover small sections, a target beyond 2 MiB with a streamed replacement and byte-identical
prefix, parent/section/replacement caps, UTF-8 across scanner boundaries, malformed/truncated UTF-8,
same/different-level duplicate anchors, nested headings, successful CRLF writes, conflicts, every
policy combination, protected-field attacks, missing terminators, slug variants, symlink escapes,
and replacement refusal without temporary files. Verification: `cargo fmt --all -- --check`; `cargo
clippy -p gpty-core --all-targets -- -D warnings`; `cargo test -p gpty-core kanban` (51 passed,
including 14 detail tests); `cargo test -p gpty-core vault` (64 passed);
`ASAN_OPTIONS=detect_odr_violation=0 cargo +nightly fuzz run kanban -- -max_total_time=5
-max_len=65536 -timeout=10 -rss_limit_mb=2048` (16,120 runs, no crash); `python3 scripts/docs-check`
(270 Markdown files, 1,189 rows); `./scripts/build-docs` and `--check` (98 documents, version
69c3d844db081efa). The normative guide is synchronized. GUI-276 and WikiPane integration remain
outside this primitive.

Commits: 9e36753

## CORE-63

**Directory boards load asynchronously within aggregate budgets** - CORE-61 handles one file and
IPC-55 establishes `GptyKanban`; directory/nested boards need a separate bounded loader so thousands
of notes cannot block the GUI or multiply the per-file cap without limit. Implement directory
discovery in `gpty-core::kanban` and a start/poll/cancel job surface in `GptyKanban`; workers
perform pure Rust I/O only and never call Godot APIs. Depends on CORE-61 and IPC-55.

Support an explicit root index board (`_board.board`, `_board.md`, or `roadmap.board` in that
deterministic discovery order), read-only folder-per-lane discovery, and frontmatter-grouped
directories; the roadmap producer's canonical root is `roadmap/roadmap.board`. Return canonical
board identity, relative links, source stamps, bounded warnings, graph edges for cycle-safe
navigation, the inherited board `read_only` capability, and the independent inherited `detail_edit`
policy. A root board policy cannot be re-enabled by a child `read_only: false`, and a child cannot
replace the root detail policy. Read-only board indexes can therefore still expose prose-only linked
details. Enforce aggregate files, total bytes, cards, depth, frontmatter/text sizes, queued results,
and cancellation latency in addition to per-file limits. Validate optional board-metadata defaults
`group_mode: column | field` and `group_field`; these are document defaults only, while GUI-275's
pane settings supply an explicit override passed with the load/group request. Folder location is
presentation only; this backend supplies no rename/move operation.

Tests cover symlink escape/cycles, duplicate canonical boards, deep/wide trees, aggregate-cap
refusal, torn UTF-8, cancellation, stale job generations, external replacement, deterministic
ordering, and independent board/detail policy inheritance. Benchmark a representative 4,000-card
directory with bounded files/bytes and report scan time, poll latency, peak queued results, and
cancellation latency. Acceptance: scoped Rust/FFI tests and the benchmark pass with responsive
polling and no unbounded scan or worker-side Godot call. Nested navigation is GUI-273 and
stable-path virtual-lane mutations are GUI-275.

## CORE-64

**Kill a reaped shell's background process group before dropping the handle** - `PtyHandle::try_wait`
now probes its Unix child with `waitid(P_PID, ..., WEXITED | WNOHANG | WNOWAIT)`, and when the shell
has exited but is still an unreaped zombie it calls `kill(-pid, SIGKILL)` before collecting the
status. The zombie still pins the pid, so the process group is attributable and a surviving
descendant (`trap '' HUP; sleep 30 & exit 0`) is killed; the reap afterwards sets `reaped`, so
`Drop` still leaves the released pid alone (CORE-37).

The shared helper `pty::kill_process_group_if_exited` is also called by `CliProcess::refresh`, whose
`stop()` early return on `exit_reason` had the same reaped-child group leak.

Tests: `pty::tests::reaping_a_shell_kills_its_surviving_process_group` (the CORE-64 probe: the shell
exits with a SIGHUP-ignoring background child, `try_wait` reaps it, and the descendant is gone after
the handle's drop, with the pid cleaned up if the assertion fails) and
`cli::process_tests::a_cli_that_exits_on_its_own_still_kills_its_process_group`.
`dropped_reaped_handle_does_not_signal_the_pid` still passes: `waitid` on the fake non-child victim
returns `ECHILD`, so `Drop` makes no signal.

Verification: `cargo test -p gpty-core --lib pty::tests::`, `cargo test -p gpty-core --lib
cli::process_tests::`, `cargo test -p gpty-core --lib
engine::tests::a_shell_that_exits_while_the_pty_is_held_open_is_still_reported`, `cargo test -p
gpty-core --lib engine::tests::a_stalled_stdin_write_keeps_pty_output_and_child_exit_flowing` (all
passed); `cargo fmt --all -- --check`; `cargo clippy -p gpty-core --lib --tests -- -D warnings`;
`python3 scripts/docs-check`; `./scripts/roadmap audit`; `./scripts/build-docs`.

Commits: 25eb6d6
