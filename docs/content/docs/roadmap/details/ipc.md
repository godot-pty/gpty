---
title: "Roadmap details - IPC"
weight: 900
build:
  list: never
---

Every IPC row, by ID and in allocation order. The queue and its priority live on the release chain pages; this page is the evidence behind each row.

## IPC-1

**MCP server** - Model Context Protocol integration. Run `gpty mcp` to expose terminal workspace
control as tools for AI agents (Claude, Gemini, etc.). Agents can spawn panes, inject text, and
manage layouts.

Commits: d17bac7

## IPC-2

**JSON Schema** - `gpty schema` outputs a JSON Schema describing all CLI commands and their
parameters. `--format mcp` produces an MCP tools manifest. Enables AI tool discovery without
hardcoded manifests.

Commits: d17bac7

## IPC-3

**IPC bridge** - Rust `IpcServer` on a background tokio task accepts Unix socket connections, parses
JSON-RPC, and queues requests. GDScript polls `drain_ipc_requests()` each frame and dispatches to
workspace methods, then responds via `respond_ipc()`.

Commits: d17bac7

## IPC-4

**Windows named-pipe IPC** - per-connection named-pipe instances on the server (v0.3.0 never
compiled on Windows); local cross-check via xwin/clang-cl plus the CI `rust-windows` job keeps it
green

Commits: d17bac7

## IPC-5

**Stable public pane IDs** - every pane auto-generates a persisted `attachment_id` (`pane-XXXXXXXX`
via `PaneTypes.generate_attachment_id()`, `PaneBody.apply_settings` choke point); `newPane` returns
it and `listPanes` reports `id` alongside the display `label`. AGENTS.md attachment-id bullet
documents the public-id semantics.

Commits: d17bac7

## IPC-6

**Pane env markers** - `GPTY_ENV=1` + `GPTY_PANE_ID` injected as trusted runtime vars at spawn
(`start_shell` pane_id param; `GPTY_PANE_ID` falls back to the per-PTY session id); both keys
blocked from untrusted env. AGENTS.md env-sanitization bullet updated with the new trusted vars.

Commits: d17bac7

## IPC-7

**Pane read/status/run/wait IPC** - `paneRead` (plain text from grid + scrollback, capped),
`paneStatus` (pid / running / exit_code / idle_ms primitives), `paneRun` (command spawn; exit via
`paneStatus`), `waitForOutput` (`paneWait`: server-held response, Rust `regex` scan of a 512-line
ring buffer, 60 s deadline). Substrate primitives only - no agent state machine in core.

Commits: d17bac7

## IPC-8

**Event subscription** - `subscribe` / `eventsPoll` on the event socket (never the control socket);
bounded per-subscriber queues fed by `GptyTerminal.emit_event` from concept matches and pane
spawn/kill. Push transport deferred.

Commits: d17bac7

## IPC-9

**IPC version sourcing** - the IPC `version` response now comes from the crate via the static
`GptyTerminal.get_app_version()` (`env!("CARGO_PKG_VERSION")`, `crates/gpty-gdext/src/lib.rs`);
`workspace.gd` no longer hardcodes "0.3.0".

Commits: d17bac7

## IPC-10

**MCP expansion** - `pane-read`, `pane-status` (no-arg = agent-status-list), `pane-run`,
`pane-wait`, `broadcast` (tagged fan-out) auto-generated from the new CLI commands; pane tags
persist and sanitize like `attachment_id`. AGENTS.md MCP list updated (14 → 19).

Commits: d17bac7

## IPC-11

**Generic event vocabulary** - adapter-neutral event names (`agent.started`, `turn.started`,
`tool.call`, `thinking.delta`) mapped from the OMP extension's allowlist at the event-socket
boundary; Reasoning and Tier 1 agent-state detection consume the generic contract. Same commit:
update the AGENTS.md OMP-only data-flow diagram.

Commits: d17bac7

## IPC-12

**Windows event listener** - named-pipe event listener closes the Unix-only gap (`omp_events.rs`);
Reasoning stops being fail-closed on Windows.

Commits: d17bac7

## IPC-13

**MCP tool allowlist** - `tools/call` mapped *any* name to an IPC method, reaching methods that were
never published as tools (e.g. `shutdown`). It now rejects anything outside the advertised schema.

Commits: d17bac7

## IPC-14

**Event-channel hygiene** - (a) subscriptions no longer leak: `SUBSCRIPTION_IDLE` (120 s without an
`eventsPoll`) releases the slot and its queued events on the next subscribe/emit, so the 64-slot cap
cannot be exhausted by abandoned clients; unit-tested in both directions (a stale slot is released,
a freshly-polled one survives) and end-to-end (a subscribe at the cap reuses an abandoned slot
instead of failing). (b) `reasoning.delta` rendering is coalesced: `_append_live_text` and
`_refresh_turn_layout` now use `MarkdownView.set_markdown` (at most one re-parse per 75 ms per view)
instead of `render_now`, which re-parsed the whole accumulated turn - and every other turn - for
every token; a new `rendered` signal re-syncs fold heights once the coalesced text lands, and a
settling turn still finalizes synchronously. GUT: a 30-delta burst leaves the view unrendered until
the debounce, then shows the whole turn. (c) The OMP translation boundary is a per-event **field
allowlist** (`ALLOWED_FIELDS`, built field-by-field with caps) instead of a rename-and-pass-through,
so prompts, answers, tool arguments/results or any future extension field cannot ride along;
unit-tested with a hostile payload (forbidden fields dropped, wrong types and over-cap values
dropped, unknown events rejected). Live probe against the real socket: subscribe/poll round-trip,
wrong capability → `-32001`, oversized `thinking` text → `-32602`, and a `tool.finished` carrying
`prompt`/`tool_args`/`answer` was accepted, translated and delivered - the allowlisted `is_error`
set the terminal's Tier 1 state to `needs-attention`. (Deferred from v0.5.3.)

Commits: d17bac7

## IPC-15

**A second GUI instance hijacks the control socket** - `IpcServer::serve()` unlinks an existing
socket after checking only that it *is* a socket owned by this UID (never that anything is still
listening), so a second instance silently takes the path and orphans the first: both windows keep
running, every CLI command goes to the newest one, and the older instance's control surface is gone
with no message anywhere. Measured on the v0.5.5 download: two `gpty-gui` processes, two listeners
bound to `/run/user/1000/gpty.sock`, the older one's inode unlinked (`ss -xlp` shows both pids; `ls`
shows one path entry). The trigger is on the CLI side - `daemon::ensure_running()` probes with a
**one-second** `version` call and spawns a GUI on *any* failure (`_ => spawn`), so a transient stall
during the probe, not a dead GUI, produces the second instance: `./gpty new-pane` from the extracted
bundle created a new GUI instead of adding a pane to the running one. Fix: (a) in `serve()`,
distinguish stale from live before replacing - try `UnixStream::connect` and refuse to bind when a
server answers (the existing checks already fail closed for a non-socket or another user's file; a
live one is the same rule); (b) a GUI whose control server refuses to bind must not keep running as
a window with no API - log and quit, which makes the spawned-instance case self-correcting, since
the CLI's wait loop then reconnects to the original; (c) in `ensure_running()`, spawn only when the
socket is genuinely dead (refused / no such file) and retry once on a timeout, so a busy GUI is
never duplicated. Tests: binding over a live listener must fail *and* leave that listener reachable;
a stale socket must still be replaced (the planted foreign-file case is already covered); a
successful probe must never spawn. Also apply the rule to the **event socket** (`gpty-events.sock`
was stolen the same way - two listeners on that path too): one instance, both sockets, or neither.
Recovery is manual until this lands: the orphaned instance cannot rebind (its path entry is gone),
and closing the *newer* one leaves a stale socket the CLI reads as dead and answers by spawning
again - close both, start one. **Closed:** `serve()` now probes the path and refuses a socket a
server answers on (`AlreadyExists`), replaces only a refused one (a crash leftover - still covered
by a test), and fails closed on anything else; the event socket takes the same path and the Windows
pipe branch refuses a taken name instead of spinning. An instance that cannot bind records why and
sets the existing shutdown flag, so it quits through the scene tree with a toast (`OS.alert` blocks
on zenity - measured - so headless quits at once). Tests: the probe decision table, a refused bind
leaving the live server reachable, a stale socket still replaced, the refused-bind flag/reason in
gdext, and a live smoke step (a second GUI must exit with the first still answering) that runs on
Windows too. That step found a second defect the Unix tests cannot see: the
`FILE_FLAG_FIRST_PIPE_INSTANCE` claim was process-global, so whichever of the two servers created a
pipe first consumed it and the other created a *second instance* of a name another GUI owned
(Windows allows that) - it is per endpoint now. Verified: `windows-smoke` green (GUT 491 + the new
step), Linux green.

Commits: d17bac7

## IPC-16

**Agent access** - vault search/read exposed via CLI and MCP so agents can query the knowledge base
through the public pane-API primitives. the knowledge base is now a primitive pair over the control
socket - `vaultSearch` / `vaultRead`, reached by `gpty vault search <vault> <pattern> [--limit]` and
`gpty vault read <vault> <path>`, and advertised as the `vault-search` / `vault-read` MCP tools (21
tools total). Both are answered **natively in Rust** (`crates/gpty-gdext/src/vault_ipc.rs`,
registered in `ipc.rs` beside `version`/`shutdown`) rather than through `ipc_handlers.gd`: a vault
is a directory, not workspace state, so no handler has a workspace to consult, and the walk plus
SQLite run on the blocking pool (`spawn_blocking`) so an agent's query cannot stall the frame that
polls IPC - the wiki pane's own synchronous calls stay as they were, user-driven and bounded.
**Search re-indexes before it queries** (`index_vault`; only notes whose mtime/size changed are
re-read), so a note edited outside gPTY - Obsidian, an editor, another agent - is searchable without
any pane reopening the vault; its answer is `{results: [{path, title, snippet}], total, truncated}`,
and `truncated` reports the 2000-note walk cap so a partial index never looks complete. **Read**
reuses `read_vault_note` unchanged: the vault-relative `.md` vocabulary, the regular-file gate and
the 1 MiB cut with the torn UTF-8 tail dropped, and neither method writes to the vault (the only
write is the derived index in gpty's state directory). Refusals are JSON-RPC errors - `-32602` for a
malformed request (missing param, relative/non-directory vault), `-32000` with `NoteError::code()`
in `data.code` for a refusal - so `not_found` and `bad_path` are distinguishable without parsing
prose. A vault command is a query, so `may_autospawn` returns false (the v0.5.6 rule). Tests: five
Rust unit tests in `vault_ipc.rs` (index-on-search, externally edited note, title/snippet, string
`limit` from MCP, read containment, malformed params - all on unique temp vaults, no shared state),
a CLI roundtrip pinning both parameter spellings, schema assertions for the two tools, the existing
seam contract tests (native methods parse as local registrations; the CLI literals cover them), and
a live smoke step that seeds a temp vault, searches, edits a note outside gPTY and searches again,
reads a note, and asserts the `not_found` code - run by `ci-check`/CI on Linux and `windows-smoke`
on Windows. Docs updated: AGENTS.md (tool count/list + the native-API bullet), README,
`skills/gpty/SKILL.md`, the CLI, IPC and gdext crate READMEs, the testing doc and manual checklist,
and the CHANGELOG.

Commits: d17bac7

## IPC-17

**The 30 s connection timeout caps every deferred-answer method** - `IpcServer::serve` wrapped the
whole `handle_connection` future - read, dispatch, handler, response write - in `CONNECTION_TIMEOUT`
(`server.rs`, 30 s), so a method whose answer is deliberately held could never outlive it:
`paneWait` publishes a 60 s ceiling (`PANE_WAIT_TIMEOUT` is 70 s so the fallback covers it) and
`pluginInstall` waits up to 300 s for a human reading the review dialog, yet the server dropped both
connections at 30 s. The client then read an empty socket while the fallback still believed the
request was alive. Found 2026-10 while giving `vaultSearch` a read budget (its re-index pass can
outlast a default 5 s call). the deadline is split. `IpcServer` keeps a 30 s `IO_TIMEOUT` on the two
phases a client controls - the request read and the response write, shared through one
`write_response` helper so a stalled client still cannot hold one of the 16 slots - and each
registration now carries its own **dispatch budget** (`register_with_timeout`, with `register`
defaulting to the new `DEFAULT_DISPATCH_TIMEOUT` of 30 s). The GUI registers every GDScript-routed
method at `fallback_timeout(method) + DISPATCH_SLACK` (`dispatch_timeout` in `gdext/src/ipc.rs`): 75
s for `paneWait` and 305 s for `pluginInstall`, so the handler's own fallback answers a clean
JSON-RPC error first and the server budget only frees a connection from a wedged handler. An overrun
is now `-32000 handler timed out after N ms` rather than a dropped socket. Tests: a new `gpty-ipc`
case runs a 2 s handler under a 50 ms budget and asserts the client receives the timeout error (and
that a held handler inside its budget still succeeds), and
`deferred_methods_get_contract_covering_fallbacks` asserts every routed method's dispatch budget
outlives its fallback, with `paneWait`'s past the published 60 s and `pluginInstall`'s past the 300
s review window. Verified live against a headless GUI: `gpty pane-wait … --timeout-ms 33000` (never
matching) answered `{matched: false, timed_out: true}` at **33.0 s**; before the fix the server
dropped the connection at 30 s. Docs updated: the `gpty-ipc` README connection-limits bullet,
AGENTS.md's IPC-hardening bullet, and the CHANGELOG.

Commits: d17bac7

## IPC-18

**One malformed request drops the rest of the queued batch, and the dropped callers wait out their timeout** - **reproduced**
at the audit and **re-run** in isolation today. The GUI's drain loop (`Workspace._process`) parses
each request's `params` with `JSON.parse_string` and guards only the `null` result; valid JSON that
is not an object (`[1,2]`, `"x"`, `5`) becomes `params`, then `params.get(...)` (the `paneWait`
branch) or the typed `ipc_handlers.handle(ws, method, params: Dictionary)` raises a call error that
aborts the whole function. The requests were already taken off the Rust queue
(`drain_ipc_requests`), so everything after the bad one is neither handled nor answered; probe:
three requests, the middle one `"[1,2]"`, handled one and lost the third. Any client that gets
through the socket checks can do it, which includes any pane until the v0.11.1 permission item
lands. Fix, at both ends: the Rust server rejects `params` that is neither absent nor an object with
a JSON-RPC invalid-params error before queueing (the IPC crate owns the request edge, and a daemon
will keep it, so this is not throwaway work next to the v0.11.1 Rust-side validation item, which
covers per-method shapes and can build on it), and the GDScript drain keeps a `params is Dictionary`
guard that answers an error and continues with the next request - defence in depth, because GDScript
has no try/catch and the loop must never trust its queue. Tests: a Rust server test (an array
`params` gets an error response and the next request is served); a GUT test of the drain with a
non-object between two valid requests, both answered. **Shipped 2026-10-30, both ends:**
`IpcServer::handle_connection` answers a `params` that is not an object (absent and explicit `null`
still mean "no arguments") with `JsonRpcError::INVALID_PARAMS` before it is dispatched or queued,
naming the JSON type it saw rather than echoing the value; `WorkspaceIpcHandlers::request_params` is
the drain's second layer, and the loop answers the same `-32602` and continues with the next
request, so a client sees one contract whichever layer refused. Tests:
`server::tests::unix::non_object_params_are_refused_and_the_server_keeps_serving` (array, string,
number and boolean each answered `-32602` and the server still serving, absent and explicit-null
params still dispatched with a null value); `godot/tests/unit/test_ipc_request_params.gd` walks a
valid → array → valid batch through the drain's decision and asserts only the middle one is answered
and skipped, that every non-object kind is refused, and that an object passes through unchanged.
Live: the pane-API smoke gained a `malformed params` step that sends a raw `[1,2]` `params` over the
control socket between two `listPanes` calls; measured on the fixed build it answers `-32602` and
both neighbours answer, and with both guards removed the same step reproduces the audit's symptom -
`-32000 timeout waiting for GUI response` after the 5 s fallback, because the aborted drain never
answered it. Docs: the control-socket bullet in SECURITY.md and the IPC params contract in
`docs/content/docs/agents/security.md`.

Commits: d17bac7, d8c38a9, 6cecfd6

## IPC-19

**A program can create panes without limit through the control socket** - **measured first**
(headless GUI, 2026-10-30): a pane costs about 6 MB in its shell and the GUI grows by under 1 MB per
pane, and a profile with 300 tiles restored **300** live panes (GUI 353 MB, children 1.1 GB,
`list-panes` then answering in 3-5 s); 128 tiles overran the CLI's 5 s timeout, while 96 took 3.9 s
and 0.9 GB total. Closed by one window-wide ceiling, `Workspace.MAX_LIVE_PANES = 96` - counted
across every workspace, because a hidden workspace's pane keeps its PTY, child process and grid, so
a per-workspace allowance would multiply by the eight tabs instead of bounding the window - and one
decision, `_pane_ceiling_refusal()`, whose text every creation path shares: `_spawn_pane_into`
(which is where `newPane`, `paneRun`, the palette, the sidebar, a pane's `request_pane` and profile
activation all arrive) refuses before a body or a tile exists, `_spawn_bulk` clamps to
`_live_pane_room()` and says why when it stops short, and `_restore_into` - the file path, reached
by a profile, `layoutLoad` and the workspace store - restores what fits and toasts
`Restored N of M panes.` followed by the same refusal text. A refusal names the limit rather than
dropping: the control socket's error carries that text (the grid's own "Grid is full" stays for a
workspace with no room below the ceiling) and the GUI shows it as a toast. Tests:
`godot/tests/integration/test_pane_ceiling.gd` asserts the count spans workspaces (a hidden
workspace's pane counts), the boundary is the constant (one short is not a refusal, filling it is,
and the message states `MAX_LIVE_PANES`), `newPane` and `paneRun` at the ceiling return the limit
error and add no tile (nothing starts), a 5-tile restore into a 2-pane room creates 2 and toasts the
exact remainder, two restored workspaces share the one room, and closing a pane frees a slot - the
suite pads the count in a subclass so no test starts 96 shells. Docs: SECURITY.md's "Hardening in
place" and the wiki's `security-model`/`control-api` bounds state the ceiling and the measurement.
The spawn cost it exposed is its own row in v0.8.2.

Commits: d17bac7, 3823302, 6cecfd6

## IPC-20

**`new-pane` through MCP ignores the pane type and always creates a terminal** - closed 2026-10-31
by one translation between the two vocabularies. Reproduced on the 0.7.0 debug build against a
sandboxed headless GUI: `tools/call` `new-pane` with `{"pane_type":"wiki"}` answered
`{"type":"terminal"}` and `list-panes` then showed two terminal panes. The MCP server forwards
`arguments` verbatim as IPC params (`mcp.rs` `tools/call` passes `arguments` through unchanged), but
the GUI handler reads the CLI's wire names (`ipc_handlers.gd:143`,
`params.get("type", "terminal")`), so every clap argument id that differs from the wire name is
dropped: `pane_type` here, and the array-shaped `args`/`tags` that `schema.rs` declares as
`"string"` (every property is typed string) while the handler consumes arrays (`sanitize_shell_args`
returns `[]` for a string, `sanitize_tags(raw: Array)` raises on one). The same generation drops
value types, so `pane-read`'s `lines` is a string and `focus` is an enum of two strings. Fix: one
translation, `commands/wire.rs`, derived from each tool's clap definition. It reads the shape from
clap itself (`Append` is a string array, a flag a boolean, an integer value-parser an integer),
renames the ids whose wire key differs through one `RENAMES` table (`pane_type`->`type`; `title`
keeps its name and the handler turns it into the pane's internal `title_label`), turns the one
non-1:1 tool inside out (`vault-weight`: `clear` becomes `weight: null`, and naming neither is
refused as the CLI refuses it), and just as deliberately refuses what it cannot honour: an unknown
key names itself and its nearest valid neighbour ("unknown argument 'paneTipe' for tool 'new-pane' -
did you mean 'pane_type'?"), a wrong JSON type names the type it needed ("argument 'lines' must be
an integer, got a string"), and a non-object `arguments` is refused - all `-32602`. Integers and
booleans still accept the strings the old schema advertised, so a client built against it keeps
working. The manifest stopped lying the same way: `lines`/`timeout_ms`/`limit`/`weight` are
`integer` with their clap defaults, `focus`/`clear` `boolean` (not an enum of "true"/"false"),
`args`/`tags` `array of string`, `split` an enum of the four sides, and
`clap_command_to_json_schema` reuses the same derivation, so `gpty schema` stopped calling an
integer a string too. Every tool now declares `readOnlyHint`/`destructiveHint` from two closed sets
(`READ_ONLY_TOOLS`, `DESTRUCTIVE_TOOLS`), so a tool that kills panes and one that lists them no
longer look alike to a client deciding whether to ask first. The receiving half: `newPane` reads
`title` (turned into the spawn option `title_label`, sanitized by `PaneTypes.sanitize_title` - one
line, 64 characters, U+FFFD refused) and `focus` (a bool; `"false"` is truthy in GDScript, so a
non-bool is refused rather than coerced), applies focus with `activate_pane`, and `sanitize_tags`
lost its `Array` parameter type - a string reached it as a call error that aborted the whole IPC
batch, which the string-typed schema invited. `--title` and `--focus` now parse as the values the
handler consumes (`--focus false` used to be rejected by clap), and `--split` is an optional enum
rather than a `bottom` default no code read. **Verified end to end** on a sandboxed headless GUI:
`tools/call new-pane {"pane_type": ...}` created code_viewer, file_tree, inspector, reasoning, wiki,
media and cli_view (each answering its own type, previously every one a terminal),
`{"tags":["agent","ci"]}` landed on the pane, `{"focus":false}` left the active pane alone where
`{"focus":true}` took it, and both mistake classes answered the `-32602` sentences above. Tests:
`wire_keys_are_the_keys_the_handlers_read` (every translated key is one the handler reads - the
arms, the drain loop and the native vault handlers parsed from source),
`pane_type_reaches_the_handler_as_type`, `every_advertised_argument_is_translated`,
`an_unknown_argument_names_the_key_and_the_nearest_valid_one`,
`lists_accept_arrays_and_a_joined_string_only_where_clap_joins`,
`scalars_refuse_the_wrong_json_type`, `vault_weight_asks_for_exactly_one_of_weight_and_clear`,
`arguments_that_are_not_an_object_are_refused`, `the_rename_table_only_names_arguments_that_exist`,
`argument_types_are_the_ones_clap_parses`, `every_tool_declares_its_hints`,
`new_pane_flags_parse_into_what_the_gui_honours`, and the wiring pair
`an_mcp_tool_call_translates_its_arguments_first` /
`an_mcp_tool_call_with_a_bad_argument_never_reaches_the_gui` (a real temp IPC server: the handler
sees `type`/`title`, and a refused call never opens a connection to it); GUT
`test_new_pane_creates_the_type_the_caller_names`,
`test_new_pane_applies_the_display_title_it_is_given`, `test_new_pane_honours_focus`,
`test_sanitize_tags_degrades_a_non_array_to_no_tags`, `test_sanitize_title_keeps_one_line`. The one
advertised argument still inert (`split`) is named in `wire.rs`'s `INERT_ARGUMENTS` so the contract
test cannot quietly grow a second, and it is the row below. The spec's `isError` half is queued
separately (**An MCP tool failure is a protocol error, not a tool result**).

Commits: f460c31, 6d297b5

## IPC-21

**The IPC drain loop itself cannot be driven by a test, so only its params decision is covered** - closed
by moving the loop's per-request body into `WorkspaceIpcHandlers.dispatch_request(ws, req)`: it
takes the document `gpty-gdext/src/ipc.rs` builds and returns the response documents
`{id, success, payload}` (`[]` means a deferred answer). `_poll_ipc_requests` now only drains the
Rust queue and sends each answer through `respond_ipc`; the `paneWait` bookkeeping and the
`pluginInstall` hand-off moved with the body. There is no debug-only hook - the shipped function is
the seam, so the test drives the same code production runs. Tests:
`test_a_batch_produces_one_response_per_request` (three documents: a success, a malformed `params`,
an unknown method, asserting three answers and the flat payloads),
`test_a_pane_wait_is_booked_rather_than_answered_in_the_batch`,
`test_an_expired_plugin_review_opens_no_dialog`

Commits: d8c38a9, 69f1db3

## IPC-22

**Every control-socket error reaches the caller as a JSON blob inside the message** - closed by
flattening the refusal at both ends. The drain loop now answers
`respond_ipc(id, false, <the error object>)` - `{code, message}` from `WorkspaceIpcHandlers.error`,
not the `{"error": ...}` envelope - and `handler_outcome` in `gpty-gdext/src/ipc.rs` parses that
object into the JSON-RPC error, keeping its code and sentence (a non-JSON payload falls back to
`-32000` with the text). The deferred answers (`paneWait`, the plugin review) send the same flat
shape. Tests: `a_handler_refusal_keeps_its_code_and_sentence` and
`handler_payloads_are_parsed_by_their_outcome` (gdext), the GUT batch's flat-payload assertions, and
the smoke's `handler error shape` step: `paneRead nosuchpane` answers exactly
`Pane 'nosuchpane' not found`, and the CLI prints
`error: rpc error -32000: Pane 'nosuchpane' not found` with no second parse. The CLI display needed
no change - it already printed `err.message`

Commits: 3823302, 69f1db3

## IPC-23

**An MCP tool failure is a protocol error, not a tool result** - closed by classifying the three
outcomes. `dispatch_tool` returns `ToolCallError::{Malformed, Transport, Refused}`: a translation
refusal stays `-32602`, a dead endpoint `-32603`, and a handler's refusal becomes a *successful*
`tools/call` response whose result is
`{content: [{type: "text", text: <the handler's sentence>}], structuredContent: {error: {code, message}}, isError: true}`.
A success wraps the value the same way (compact JSON in `content.text`, the object in
`structuredContent`), and a daemon command reporting `status: "error"` is `isError: true`. Tests:
`a_handler_refusal_is_a_tool_result_with_a_readable_sentence`,
`a_successful_tool_result_agrees_with_its_structured_content`,
`a_malformed_call_and_a_dead_endpoint_are_protocol_errors`. AGENTS.md's MCP section and the bundled
`gpty` skill now describe the result shape

Commits: 6d297b5, 69f1db3

## IPC-24

**`gpty-ipc`'s typed request models describe a wire nothing speaks** - closed by deleting them, the
row's second option: nothing built `NewPaneParams`/`PaneInfo`/the rest (the CLI and the MCP
translation construct params through the clap definitions and `wire.rs`), and the model's spelling
had already drifted from the wire (`"Left"`/`"Right"`, and a `Bottom` default no command meant).
`crates/gpty-ipc/src/types.rs` and its `pub mod` are gone, the module row is out of the crate
README, and the comments in `wire.rs`, `gpty-core/types.rs` and the add-pane-type skill no longer
cite it. The wire vocabulary now has one authority the tests can read - the `params.get(...)` keys
in the GDScript handlers - which `wire_keys_are_the_keys_the_handlers_read` holds every MCP
translation to

Commits: 6d297b5, 69f1db3

## IPC-25

**The control server serves one request per connection and drops the rest of a pipeline without an error** - closed
2026-11-01 by making the connection loop the contract. `handle_connection` now reads newline-framed
requests until EOF, one frame at a time (`handle_frame`), and answers each in order: the per-frame
`MAX_REQUEST_LEN` bound and its `IO_TIMEOUT` read wait are applied per request, the handler still
dispatches under its own registered budget, and the read uses `take` on the already-buffered reader
- an extra `BufReader` there would have swallowed the start of the next frame when it was dropped.
What ends a connection: EOF, an over-bound frame (the stream is no longer frame-aligned, so it is
answered `-32600` and closed rather than parsing a tail), a bad `gpty_secret` (every later frame
carries it too), or a failed write. What does not: a parse error answers `-32700` for the frame and
continues, a notification and a blank line consume no response, and an unknown method or refused
`params` is answered and the batch keeps going. **Verified end to end** on this build:
`scripts/audit-probes.py --only malformed-batch` against a headless GUI now reports
`3 framed requests (292 bytes) in one write -> 3 response line(s)` with ids `[1, 2, 3]`, the middle
`-32602`, both neighbours served (the probe's shape 1 assertion was the old one-per-connection
contract and now requires the batch); test
`server::tests::unix::a_pipelined_batch_is_answered_frame_by_frame` writes five frames - served,
refused params, unparseable, blank, served - in one write without closing the write half, and reads
four answers in order; the `round_trip`, `oversized_request_is_rejected`,
`a_wedged_handler_answers_a_timeout_instead_of_dropping_the_connection` and
`connection_limit_drops_excess_connections` tests still pass, and `gpty-ipc`'s 49 tests are green.
The shipped clients are unchanged (one connection per call), so this adds a guarantee rather than
moving a caller.

Commits: e158f5f, 569cad8

## IPC-26

**`first_pipe_instance` is consumed before the create succeeds, so a race can hand the Windows pipe name to another process** - closed
2026-11-01 by spending the claim only on a successful create. `IpcServer` now records a *successful*
create (`any_instance_created`, false until one lands) instead of swapping the flag on the attempt,
and both halves of that invariant live in one seam: `create_with` loads the claim, runs the create,
and stores `true` only on `Ok`, so `create_pipe_instance` is a two-line wrapper that hands the
options block `first_pipe_instance(first)`. **Reproduced before the fix** by driving the seam with a
create that fails: the retry reported `first == false`
(`a retry after a failed attempt must still claim it`), the exact case where the retry creates a
non-first instance on a name a racing process then owns - and the restarted GUI attaches to that
process instead of refusing. Test
`server::tests::a_failed_create_does_not_spend_the_first_instance_claim` (failing create → the retry
still claims → later instances do not) is compiled on every platform through
`#[cfg(any(windows, test))]` and runs on Windows through a new `Run gpty-ipc tests` step in the
`rust-windows` job, which previously only type-checked the arm; `gpty-ipc`'s 50 lib tests pass
locally. The field's comment, `security.md`'s one-instance bullet and `pitfalls.md` carry the rule.
Its **first Windows run found a latent breakage the step exists to find**: `gpty-ipc`'s test build
had never been compiled on Windows, where `test_env::EnvVars` and its import are dead because every
test that needs several variables is `#[cfg(unix)]` - `-Dwarnings` failed the job on `unused import`
and `never constructed`. Both are `#[cfg(unix)]` now, and
`cargo check -p gpty-ipc --tests --target x86_64-pc-windows-msvc` passes locally with the same
`-Dwarnings`; the local `ci-check` cross-check compiles without `--tests`, which is why this had
never surfaced here (queued as its own row in v0.7.2). Green on run **`41329209429`**
(`rust-windows`): the step ran 21 tests and
`a_failed_create_does_not_spend_the_first_instance_claim ... ok`, on the commit that carries this
release's tag.

Commits: e158f5f, 75c7b6f, 8e7d570, 69a133f

## IPC-27

**`new-pane --command` answers with a pane whose child never starts** - fixed 2026-11-10. `command`
on a terminal is a command line run through the configured shell —
`shell_args = PaneTypes.shell_run_args(cfg_shell_command, command)` (`-c`, `/c` for `cmd.exe`), the
shape `paneRun` and the spawn-size capture already use — so the pane's program is the user's shell
and the line is its argument. Measured before and after in one sandbox: `-c "echo hi"` answered a
`pane_id` with `pid: null` and `pane-read: ""` (the log said `Failed to spawn PTY for 'echo hi'`),
while `-c /usr/bin/cat` had a live child; after the fix the same call answers a pane whose status
reads `exit_code: 0, exit_reason: exited`, and `-c "echo A; echo B"` reads back `"A\nB"`. The
success is no longer claimed before the spawn: a dispatch answer carrying a `pane_id` (so `newPane`
and `paneRun` today, and a future pane-creating handler by shape) is held by
`Workspace._hold_pane_answer` until the pane's own start reports —
`TerminalPane.child_started`/`child_start_failed`, emitted one idle frame after the attempt and
outside the container sort that caused it — with `Workspace._poll_pending_pane_starts` answering
`Pane '<id>' never started` at 5 s for a pane closed before its first layout. A refusal answers the
flat `{code, message}` error naming the program, raises the same sentence as a WARN toast, and
closes the tile with `_kill_now`; `crates/gpty-gdext/src/lib.rs`'s `start_shell` now returns that
sentence (`GString`, `""` = started) instead of only logging it. The seven
`GptyTerminal.respond_ipc` call sites in `workspace.gd` fold into one `send_ipc_answer` Callable
seam (the `ExternalLink.open_external` pattern), so the drain's deferred answers are testable with
no socket. Docs corrected where they called the flag a program (`cli.md`, `control-api.md`,
`ipc.md`, `foundations/shell.md`'s list of program sources, `SKILL.md`, the CLI's `--command` help):
a caller can no longer name a pane's program at all — a profile or a saved tile is the only surface
that owns one — and a *command line* that fails is the shell's business (the shell's own message
stays in the pane, exactly like `pane-run`), while a **spawn** failure is the call's error. Tests:
`test_new_pane_command_runs_a_compound_command_line` (held answer,
`["-c", "echo NP_ONE; echo NP_TWO"]`, both markers in `paneRead`) and
`test_a_failed_spawn_answers_an_error_and_leaves_no_pane` (a nonexistent `cfg_shell_command` answers
one `false` naming the program, leaves the tile count unchanged and raises one toast) in
`test_ipc_dispatch_contract.gd`, plus the `new-pane --command` step in `scripts/smoke_pane_api.py`.

Commits: 39ea723, 4039193

## IPC-28

**`new-pane -t cli_view` answers success over a program that never starts** - fixed 2026-11-10.
Reproduced first: `gpty new-pane -t cli_view -c /nonexistent/gpty-no-such-program` answered the pane
document `{pane_id, label: V1, type: cli_view}` (a JSON-RPC success), `pane-read` `""` and
`pane-status` answering `no status primitives` — the only trace was the pane's own `_status` label,
which no API caller can read; after the fix the same call answers
`-32000 cannot stat executable /nonexistent/gpty-no-such-program: No such file or directory (os error 2)`
and `list-panes` holds no cli_view pane. `CliViewPane` now keeps `_cli.start`'s refusal in
`_start_error` (cleared on a successful start) and exposes it through `start_error()`, and the
`cli_view` arm of `newPane` checks it right after the spawn — the start is synchronous in `_ready`,
so no held answer is needed — toasts that exact sentence and closes the tile with `_kill_now`
instead of answering the pane document. The in-pane label stays as the surface for a *restart* that
fails after the pane exists. Test: `test_new_pane_cli_view_refuses_a_program_that_cannot_start` (an
error naming the program, tile count unchanged, one toast) in `test_ipc_dispatch_contract.gd`;
`control-api.md` now says which arm of `command` is a shell line and which is a program.

Commits: 4039193, 276a1fc

## IPC-29

**The pane API's bad-parameter refusals answer two different codes** - fixed 2026-11-10. The split
was real and no rule decided it: measured before the fix, 14 refusal rows answered `-32000` where
the request's own value was the problem (both `paneWait` patterns, `Unknown pane type`,
`Command required` and `Invalid command`, `Pane target required` from `paneRead`/`killPane`, the 64
KiB inject cap, `Invalid broadcast request`, `Profile name required`/`too long`,
`Concept name required`, `Unknown plugin action`, `Malformed plugin id`) while `newPane`'s
`focus`/`split`/`command` checks and a non-object `params` already answered `-32602`. The rule is
now stated once, on two constructors: `WorkspaceIpcHandlers.bad_param` (`-32602` - a value the
request named and the handler cannot accept) and `refused` (`-32000` - a well-formed request naming
app state it cannot satisfy); `error(msg, code)` has no default code, so an arm cannot inherit a
kind it never decided, and `_resolve_pane_target` returns its own `code` (`target_refusal` forwards
it) because a missing target is a malformed request while an unknown or ambiguous one is app state.
Every other arm keeps `-32000`, deliberately: not-found/ambiguous, a pane of the wrong kind
(`is not a terminal`, `has no readable output`, `has no status primitives`), the pane ceiling, a
`cli_view` that cannot start, an unsaved pane, an unapproved or unknown profile, and the deferred
answers (`Pane gone`, `never started`, too many reviews).
`test_ipc_dispatch_contract.gd::test_every_refusal_arm_answers_the_code_its_kind_owns` runs 26 rows
(one spawned terminal and one `code_viewer`, so the two placeholder targets cost one pane each),
`smoke_pane_api.py`'s `handler error shape` now proves both codes over the real socket
(`paneRead {"pane_id": ""}` answers `-32602 Pane target required` beside the existing
`-32000 Pane 'nosuchpane' not found`), and the contract is stated in `crates/gpty-ipc/README.md`,
`security.md`, `pitfalls.md`, `wiki/gpty/ipc.md`, `wiki/gpty/control-api.md`, `wiki/gpty/cli.md` and
the `gpty-public-surface` skill.

Commits: 45d9704, f0eb127

## IPC-30

**`conceptToggle` invents a concept for a name that does not exist** - found 2026-11-10 while
applying the refusal-code rule to `ipc_handlers.gd`: the arm passed the caller's `name` straight to
`ConceptManager.toggle_concept`, whose not-found branch appended `{name, enabled}` to the user store
and saved it, so one IPC call per entry grew `user://concepts.json` without bound and `conceptList`
reported the phantom rows. The settings panel could not reach that branch (it passes names it read
from the merged set), so the IPC arm was the only caller with a name that may not exist. Fixed
2026-11-10: `toggle_concept` answers false, and writes nothing, when the merged set holds no rule by
that name, and the arm answers `-32602 Unknown concept: <name>` (an unknown enum member, the rule
this release established) with the toggle still owned by `ConceptManager`. Measured live in a
sandbox before and after: before, `gpty concept toggle no-such-concept` answered
`{"success": true, "name": "no-such-concept"}` and `concepts.json` held
`{"concepts":[{"enabled":false,"name":"no-such-concept"}]}` with no trigger, listed by
`concept list`; after, the same call answers `-32602` with `Unknown concept: no-such-concept`,
`concept list` holds no such row, and `concepts.json` is untouched. Tests:
`test_toggle_refuses_a_name_the_merged_set_does_not_hold` (the manager: false, no append, absent
from the merged set) and `test_an_unknown_concept_toggle_is_refused_and_writes_nothing` (the arm and
the store: `-32602`, the store unchanged, no phantom row in `conceptList`, a known name still
toggles), plus the new row in `test_every_refusal_arm_answers_the_code_its_kind_owns`;
`crates/gpty-ipc/README.md` and the `control-api` wiki page state the refusal.

Commits: f0eb127, e5f2d69

## IPC-31

**`layoutSave` answers the name the caller asked for, not the one the store kept** - found
2026-11-10 in the same file: the arm answered `{"success": true, "name": profile_name}` while
`ProfileManager.add_profile` de-duplicated through `_name_exists` and stored `name (2)`, so a script
that saved twice under one name believed both answers addressed its profile and `layoutLoad name=x`
silently loaded the first. Fixed 2026-11-10: `add_profile` returns the stored name (the same return
`rename_profile` gives callers; `""` for a request that names nothing, which stores nothing) and the
arm answers that, so the answer is the row `layoutList` reports and `layoutLoad` resolves; the
sidebar's save toast uses the same return, so a deduped save says `Profile 'x (2)' saved`. Measured
live in a sandbox before and after: before, two `gpty layout save dup` calls both answered
`"name": "dup"` while `layout list` held `dup` and `dup (2)`; after, the second answers
`"name": "dup (2)"` and `layout load "dup (2)"` succeeds. Tests:
`test_add_profile_answers_the_name_the_store_kept` (unit: `Dev` / `Dev (2)` / `Dev (3)` / `""`) and
`test_layout_save_answers_the_name_the_store_kept` (two saves in one run over an emptied workspace:
the second answer differs, is listed by `layoutList`, and loads); both docs tables state the
stored-name rule.

Commits: f0eb127, e5f2d69

## IPC-32

**`pane-read --lines N` returns the screen's last N rows, so a small N is trailing blanks** - fixed
2026-11-10: `TermGrid::plain_text` (`crates/gpty-core/src/term.rs`) drops trailing empty rows before
it applies `limit`, so the limit bounds the answer instead of spending itself on screen padding;
leading and interior blanks stay (a blank row inside a program's output is content), the per-row
right-trim and the byte-exact grid walk are unchanged, and a grid with no text answers no lines,
which `get_plain_text` joins to `""`. `plain_text_drops_trailing_blank_rows_before_the_limit` pins
it: a grid holding `one` returns `["one"]` at limits 1, 5 and 200, a program that prints `a`, a
blank line, `b` keeps all three rows, and an untouched grid is empty. The FFI signature and
`paneRead`'s GDScript call are unchanged, so a fresh pane now answers `pane-read --lines 5` with its
prompt line instead of `"\n\n\n\n"`.

Commits: 45345ee, d6a67a7

## IPC-33

**The wiki pane's view state had no programmatic face** - the Graph button, opening a note and the
three mode buttons were GUI-only: `new-pane` carries no type-specific settings, so a script could
create a wiki pane but not point it at a note or open its link graph. Delivered 2026-11-12 as
`gpty pane-view <pane> [--graph] [--note <path>] [--mode edit\|split\|preview]`, one verb for the
three gestures, applied note then mode then graph so `--note index.md --graph` selects the note the
graph's Back returns to. Display-only and focus-free: it never calls `activate_pane`, so an agent
can open a graph while a person types in another pane. The answer reads the pane back (`graph`,
`note`, `view_mode`) instead of echoing the request, so `--graph` fails rather than reports success
when the canvas did not come up; an unsaved buffer, a missing vault and an unbuildable graph are
refused (-32000) and a malformed value is -32602, the split the other pane arms keep. Free over MCP
(the manifest is generated from clap; `wire.rs` needed one sample row). Tests: the CLI roundtrip
plus the pre-socket refusal, six dispatch-contract rows including the unsaved-buffer refusal, and a
live smoke step that crosses clap, the registry and the pane.

Commits: 69a3793

## IPC-34

**The control surface cannot set a pane's own settings** - shipped 2026-11-14 (build 0.8.3). Decided
as **one generic vocabulary, not per-type factory flags**: `newPane` gained a `settings` object (so
a media pane, code viewer or wiki pane is built already pointed at its file or vault) and a new
`paneSet` applies the same object to a live pane, both through `PaneTypes.sanitize_settings` at a
third source, `SOURCE_IPC` - the table stays the only vocabulary, so a `pane-set` and a saved tile
cannot describe the same key differently. The table grew an `ipc: false` marker for the values that
are not a caller's to set: the pane's identity (`type`, `attachment_id`), its geometry
(`rows`/`cols`), the user's own env (`shell_env`) and Inspector aim (`system_prompt`, `auto_run`,
`accept_concept_captures`), and the wiki's restore-only gestures (`open_note`, `graph`, which
`pane-view` owns). Those keys refuse over the socket while the pane settings panel keeps
`SOURCE_RUNTIME` unchanged, and neither verb writes
`PaneEnvStore`/`PaneInspectorStore`/`VaultRegistry` - `pane-set --setting vault_path=…` shows a
vault in a pane, it does not register one for the socket's vault verbs. All-or-nothing: any refused
key answers `-32602` naming every one and applies nothing; a `vault_path` change over an unsaved
note answers `-32000` (the guard `pane-view`'s note swap already had, through a new
`PaneBody.would_discard_unsaved` plus the `WikiPane` override); and the answer is the pane read back
- `changed` names the tile keys whose value moved, `settings` is the tile document - so a value the
pane normalizes is visible instead of a success a caller cannot check. A read-only `paneSettings`
publishes the table itself (`kind`, `min`/`max`, `file`, `ipc` per key, projected from
`PaneTypes.settings_schema`), which is what makes the vocabulary discoverable without reading
source. The CLI spells it `--setting KEY=VALUE` (a value is JSON when it parses, else a string;
`commands/settings_args::object_from` is the one parser, shared with the MCP translation, which also
accepts the object form), `gpty pane-set`/`pane-settings` never auto-spawn a GUI, and a rename now
reaches every pane's title bar (`title_changed` moved from `spawn_pane`'s terminal-only branch to
`_attach_pane_into`, the choke point every entry route uses). Tests:
`pane_set_roundtrip_carries_the_settings_object`,
`pane_settings_asks_for_the_table_with_no_arguments`,
`pane_set_without_a_setting_never_reaches_the_socket`,
`settings_accept_the_object_and_the_pair_list`, `test_ipc_settings_refuse_the_user_owned_keys`,
`test_pane_set_applies_settings_and_reads_them_back` (including the title-bar text),
`test_pane_set_refuses_keys_the_table_reserves`, `test_pane_set_refuses_to_discard_an_unsaved_note`,
`test_new_pane_carries_settings_into_the_spawn`, `test_pane_settings_reports_the_closed_table`, plus
four rows in `test_every_refusal_arm_answers_the_code_its_kind_owns`; the smoke's
`pane-set / pane-settings` step crosses CLI → Rust params → GUI registry on a real socket. Two
follow-ups found while reading the table are their own rows under v0.8.4 (**A settings value the
pane normalizes is accepted as applied**, **A code viewer re-reads its file on every settings
edit**).

Commits: 69a3793, b823d5f

## IPC-35

**`paneSet` answers `changed: []` when a setting is cleared** - found 2026-11-15 while adding the
launch field: `ipc_handlers.gd`'s `paneSet` derived `changed` by walking `pset_after` only, so a key
that was in `pset_before` and gone from the read-back was never named -
`pane-set <pane> --setting launch=` (an empty value is the documented clear - `settings_args.rs`)
answered success with `changed: []` while the tile lost its launch line, and setting one dropped
`shell`/`shell_args` from the read-back without saying so. Fixed 2026-11-15: the arm walks the union
of `pset_before` and `pset_after` and names every key present in one and absent or different in the
other, in before-then-after order. Measured on the running app in a sandbox:
`pane-set @pane --setting launch=lazygit` answered `changed: ['shell', 'shell_args', 'launch']` with
the read-back holding only `launch`, and `--setting launch=` answered
`changed: ['launch', 'shell', 'shell_args']` with the read-back holding `shell`/`shell_args` again.
Test `test_pane_set_names_a_key_the_read_back_dropped`; `docs/content/wiki/gpty/cli.md`'s `pane-set`
row now says `changed` names every key that changed or left the read-back.

Commits: d099a9f, a5e9952

## IPC-36

**A pending paneWait re-resolves its pane across every workspace and recompiles its regex every frame** - code:
`_poll_pending_waits` (`godot/scenes/terminal/workspace.gd:3014`) resolves each wait through
`_resolve_pane_target`, scanning every workspace's tiles via `_find_body`, then calls `check_lines`;
`TermGrid::first_matching_line` (`crates/gpty-core/src/term.rs:775`) runs
`regex::Regex::new(pattern)` on every call. One 60-second wait pays 3,600 full tile scans and 3,600
regex compiles. Fix: store the resolved body's `instance_id` in the wait record at dispatch
(`godot/scenes/terminal/ipc_handlers.gd:102-118`); `_poll_pending_waits` uses `instance_from_id`,
checks `TerminalPane`, and still answers "Pane gone"; add a one-entry compiled-regex cache to
`TermGrid` (`wait_line(&mut self, pattern)`), exposing `check_lines` through the mutable grid path.
Tests: `test_ipc_dispatch_contract.gd`/`test_ipc_request_params.gd` pass; a moved pane keeps
answering, a closed pane answers "Pane gone"; 16 concurrent waits for 60 s: per-frame poll time down
expected >=10x and compiles per wait 3600 -> 1. Evidence: `TEMP/gdscript-opportunities.md`.

## IPC-37

**The diagnostics pane is honest over the control surface** - `list-panes` reports type
`diagnostics`; `pane-status` answers the latest samples as primitives; `inject`, `pane-run`,
`pane-read` and `pane-wait` answer with a clear "not supported for diagnostics panes" error instead
of silently succeeding; `new-pane --type diagnostics` works. Tests: each verb's response on a
diagnostics pane, and a layout restore spawns the pane without a PTY and without error.

## IPC-38

**`initialize` answers one hard-coded MCP protocol version whatever the client asked for** - found
2026-10-31 while giving `tools/call` the standard result shape: `mcp.rs` answers
`protocolVersion: "2024-11-05"` unconditionally and ignores the client's requested revision. A
client that negotiated 2025-06-18 is therefore told the server speaks an older revision, while the
server already emits `structuredContent`, which that older revision does not define. The MCP
lifecycle asks the server to answer the client's requested revision when it supports it, and its own
latest otherwise. Fix: a supported-revision list, echo the requested version when it is on the list,
answer the latest otherwise, and add a handshake test for both directions; tools whose result now
carries `structuredContent` should also publish an `outputSchema` so a strict client can validate
it. Evidence to start: one `initialize` request carrying `protocolVersion: "2025-06-18"`, answered
with the old constant today

## IPC-39

**Headless orchestration mode and bearer token authentication** - enterprise agent workflows (CI
pipelines, remote build clusters, ephemeral agent fleets) require running gPTY headlessly with
programmatic pane control over TCP/TLS or forwarded sockets rather than local-only UID matching.
Fix: extend `gpty-ipc` with an opt-in enterprise server listener supporting bearer token
authentication (constant-time token comparison via `subtle::ConstantTimeEq`) and mTLS. The headless
daemon accepts remote agent connections, issues temporary scoped tokens per agent, and exposes the
full JSON-RPC/MCP suite without requiring a local X11/Wayland display server. Tests: unauthenticated
connections are rejected with 401/JSON-RPC -32001, valid bearer tokens grant scoped pane access, and
tokens cannot be forged or leaked through status endpoints.

## IPC-40

**A pane id from another workspace resolves, but `focusPane` cannot bring it into view and `listPanes` cannot see it** - found
while closing **A pane label that exists in more than one workspace is resolved to the active
workspace's pane, not the caller's**: that fix makes an `attachment_id` resolve across every
workspace, so `gpty focus-pane <id>` returns `{success: true}` while the user is looking at a
different workspace and nothing visibly happens (`Workspace.activate_pane` records the pane in its
own workspace and never calls `_switch_workspace`, and a hidden terminal's `grab_focus` is dropped
by the engine), and `listPanes` still lists only the active workspace, so a caller learns another
workspace's ids from the ambiguity error it just triggered (or by guessing), never from discovery.
For a **pane client** the permission item above already decides the answer - another workspace is
"not found", so this row is only about the **outside client** (the user's own terminal), the one
caller that keeps cross-workspace reach: either a target in another workspace switches the view,
which means deciding whether an outside client may move the user's view at all, or it is refused
with an error naming the workspace; and `listPanes` gains a `workspace` field (and the id stays its
key across workspaces) so the list is a discovery surface rather than a guess. Design the activation
rule and the list shape together: a `focusPane` that switches the view while the list stays silent
makes the ids it needs undiscoverable.

## IPC-41

**Rust-side IPC param validation** - deserialize and validate IPC request params in Rust
(`gpty-ipc`) before dispatch, and enforce the standardized deferred-request cancellation hook
(`ADR-0003`: client disconnect or deadline expiry drops the `oneshot` / cancellation token and
aborts pending `paneWait`, `pluginInstall`, and `paneView --graph` work cleanly without mutating
stores). Promoted from Future: the daemon refactor is the natural home (Rust owns the request path
end-to-end), and validating the pre-daemon GUI queue would be throwaway work. GDScript handlers
remain untyped.

## IPC-42

**The control surface treats a game pane honestly** - `list-panes` reports type `game` and its game
id; `pane-status` reports running, paused or over and the score as primitives; `inject`, `pane-run`,
`pane-read` and `pane-wait` answer with a clear "not supported for game panes" error instead of
silently succeeding; `new-pane --type game --game <id>` works. Tests: each verb's response on a game
pane, including the error text, and `new-pane` with an unknown game id.

## IPC-43

**`paneStatus` says the state but not what the program says it is doing** - `StatusDocument`
(`crates/gpty-core/src/engine.rs:135`) carries `agent_state` and `agent_state_tier` only, so a
script or an orchestrator can see `needs-attention` but not which kind, how far a job got, or the
program's one-line reason; a GUI must scrape the titlebar for it. Fix: a nested `program_status`
object with `{revision, state, kind, progress, app, title, msg, records, blocked}`, where `state` is
the primary record's state (not the merged tier result), `msg` is the full decoded value (2048-byte
protocol limit), and counts are per-terminal; `unstarted_status_json` returns the empty view so a
pane's first frame still parses. Add `get_program_status` beside `get_agent_state`
(`crates/gpty-gdext/src/lib.rs:489`) for the 4 Hz pane poll, with the message capped at 160 bytes
for display and the display JSON cached until a mutation; `get_agent_state` stays the one string the
dispatcher compares. Tests: the engine's unstarted/started document tests, the workspace status
contract, and the wiki `ipc.md` field list.

## IPC-44

**The named-pipe client's mio path is the last unexamined suspect for the Windows CLI heap corruption** - evidence-gated
on the v0.7.0 teardown stress loop reporting `0xC0000374` again: the runtime change removed the
worker-teardown class (the CLI is single-threaded around `process::exit` now) and the smoke runs 100
throwaway processes per Windows run (≈ 200 connections), so a recurrence is the evidence that the
client path itself is corrupting memory. Do not start by reading mio: collect a WER `LocalDumps`
crash dump of the CLI process first (registry `DumpFolder`; `DumpType` 2 for a full dump), or run
the loop under Application Verifier with heap checks, because the historical class here -
tokio#6369, a `ScheduledIo` use-after-free on named-pipe disconnect - was fixed in mio 0.8.11 and
this tree is on mio 1.2.2; a dump says whether it is that shape, a cancellation race on the
eagerly-scheduled read (mio schedules a read at registration; teardown cancels it and the completion
is processed later), or something outside the client entirely.

## IPC-45

**Control surface has one machine-readable method manifest** - [ADR-0003](../../architecture/adr-0003.md)
requires one manifest for every control method (params/result schema, capability tier, handler
location, timeout/deferred/cancellation contract, CLI/MCP availability, stability). Today
registration is split between 4 native handlers and a hard-coded 23-method `gdscript_methods` array
in `crates/gpty-gdext/src/ipc.rs:279-341`, GDScript dispatch in
`godot/scenes/terminal/ipc_handlers.gd` (23 dispatched methods: 3 special branches plus 20 `match`
arms), and clap-derived CLI/MCP lists (`crates/gpty-cli/src/commands/schema.rs:46-160`;
`crates/gpty-cli/src/commands/mcp.rs:232-310`). Phase 1: add the manifest and a structural parity gate keeping `clap`-derived CLI/MCP schemas
(`schema.rs`/`wire.rs`), Rust registrations, and GDScript handlers in sync (no `build.rs` codegen,
and replacing the brittle string scraper in `mcp.rs`); later phases move validation and
standardized deferred cancellation to Rust (IPC-41) and enforce capability tiers (ADR-0004).

## IPC-46

**Insert the response sender before publishing the IPC request** - `make_gdscript_handler`
(`crates/gpty-gdext/src/ipc.rs`) now inserts the oneshot sender into `PENDING_RESPONSES` before
pushing the `IpcRequest` into `PENDING_REQUESTS`, so a main-thread `drain_requests()` landing
between the two lock scopes always finds a live responder. The previous order dropped the answer
with `respond_ipc: no pending request for id` and left the client waiting out the method's fallback
(up to 300 s for `pluginInstall`). A `#[cfg(test)]` one-shot park hook between the two steps
(`run_before_publish_hook`) lets `ipc::tests::responder_is_inserted_before_the_request_is_published`
hold the handler in the window, assert the drain sees nothing and the responder already exists while
parked, release, and assert `complete_response` delivers the result instead of a timeout; reverting
the order fails the test at the parked responder assertion.

Commits: 1ce1056

## IPC-47

**Return the canonical vault root spelling from the registration gate** - `vault_root()` in
`crates/gpty-gdext/src/vault_ipc.rs` now returns the canonical spelling `registered_vault_root()`
(formerly the bool `vault_root_registered()`) matched against `REGISTERED_VAULT_ROOTS`, instead of
the caller's raw string. The same canonicalization is applied by the shared FFI vault entry points
in `crates/gpty-gdext/src/vault_api.rs` (`vault_index`, `vault_search`, `vault_links`,
`vault_graph`, `vault_link_resolve`, `vault_note_read`/`write`/`create`/`delete`/`rename`,
`vault_link_rewrite_preview`/`rewrite`, `vault_scratch_read`/`write`/`clear`) through
`canonical_vault_root()`, so the gate, the pane and the derived `vault_id` agree on one entry per
vault. Failure mode closed: a `/./..` detour or symlink alias passed the registration gate and keyed
a second `vault_id` in `vaults.db`, duplicating notes and FTS rows on every search. GDScript
`VaultRegistry` and `vaultWeight` were swept and already normalize through
`LinkWeights.normalize_vault`; `vaultWeight` writes only `link_weights.json`.

Test: `the_registration_gate_answers_the_canonical_spelling_and_indexes_once` in
`crates/gpty-gdext/src/vault_ipc.rs` registers the fixture root, asserts `vault_root()` on a
`<root>/./notes/..` detour yields the canonical root, asserts the detour search produces
`note_count(canonical) == 1` and `note_count(detour) == 0`, and asserts a second `index_vault` pass
adds, updates and removes nothing. Verified with `cargo fmt --all -- --check`, `cargo clippy -p
gpty-gdext --all-targets -- -D warnings` and `cargo test -p gpty-gdext` (88 passed).

Commits: ed87818

## IPC-48

**cli_view_pane: missing GptyCliView extension reports success with empty _start_error** - fixed
2026-12-31. `CliViewPane._start` shared one early return between `command == ""` and `_cli == null`,
so with `GptyCliView` absent and a configured program `_ready` left `_start_error` empty and
`newPane` answered a pane document while the pane had no child (only its status label said so). The
guard is split: `command == ""` still returns without an error, while `_cli == null` records
`GptyCliView unavailable (rebuild gdext)` (the same constant the status label uses) in
`_start_error`, so `start_error()` is non-empty and the `newPane` handler toasts that sentence,
calls `_kill_now` and answers `-32000` instead of returning a pane. Test:
`test_a_missing_extension_is_a_start_error` in `test_cli_view.gd` simulates the absent class on a
live pane (frees and nulls `_cli`), calls `_start()` with a configured program and asserts a
non-empty error naming GptyCliView; `test_a_pane_with_no_command_stays_idle` asserts an unconfigured
pane still reports no error. Existing `test_new_pane_cli_view_refuses_a_program_that_cannot_start`
still covers the IPC refusal path.

Commits: 284b27c

## IPC-49

**Validate the parent directory when the control socket file is missing** - fixed 2026-12-31.
`transport::validate_socket_path` returned `Ok(())` for any metadata failure, so an absent socket
path was trusted; a world-writable parent (including the `/tmp/gpty-<uid>.sock` fallback) let
another user bind the name between validation in `IpcClient::call` and `connect`, receiving each
request and `GPTY_SECRET`. On `NotFound` the function now requires the containing directory to
satisfy `is_secure_runtime_dir` (current uid owner, no group/other access) and refuses otherwise;
other metadata errors fail closed. Existing socket owner/mode checks are unchanged. Tests in
`transport.rs`: `missing_file_in_private_dir_is_ok`, `missing_file_in_world_writable_dir_rejected`
(0777 dir, `PermissionDenied`), `missing_file_in_group_writable_dir_rejected` (0770),
`missing_file_in_missing_dir_rejected`, and `stat_then_bind_in_shared_dir_stays_refused` (absent
refused, then a socket bound there with 0666 still refused). Client test
`client_refuses_absent_socket_in_world_writable_dir` proves `IpcClient::call` refuses before
connect. Focused gates: `cargo test -p gpty-ipc` (60 passed), `cargo test -p gpty` (106 passed),
`cargo clippy -p gpty-ipc --all-targets -- -D warnings`, `cargo fmt --all -- --check`, `docs-check`,
`build-docs --check`, `roadmap audit`. Mirrors updated in `SECURITY.md` and
`docs/content/docs/agents/security.md`; `godot/docs.json` rebuilt.

Commits: da12d2c

## IPC-50

**Cap the IPC client's response line length** - implemented in `24071fa` (`fix(ipc): cap the IPC
client's response line length`, `Cause: unbounded`): `crates/gpty-ipc/src/client.rs` adds
`MAX_RESPONSE_LEN` (8 MiB) and `IpcClient::call` reads its single response line through `(&mut
buf_reader).take(MAX_RESPONSE_LEN as u64 + 1)` under the existing request timeout. A line that
reaches the bound without its terminating newline is refused with
`ClientError::InvalidResponse("response exceeds 8388608 bytes")` before parsing, instead of
`read_line` growing the `String` for the whole timeout; a line of exactly `MAX_RESPONSE_LEN` bytes
plus the newline is still accepted, mirroring the server's `MAX_REQUEST_LEN` boundary. 8 MiB covers
the largest legitimate answers (a 1 MiB vault note JSON-escaped, a 2000-row `paneRead`) and matches
the Inspector's assembled-answer cap. Sibling sweep in the same commit: the server request frame
(`MAX_REQUEST_LEN`, 64 KiB) and the MCP stdio request (`MAX_MESSAGE_LEN`, 64 KiB) were already
bounded; `IpcClient` is the only production client response reader.

Tests in `crates/gpty-ipc/src/client.rs` (`tests::unix`, TempDir-guarded fake Unix servers chmod
0600): `client_refuses_endless_response_without_newline` (a peer streaming endless non-newline
chunks is refused with `InvalidResponse` naming the limit rather than timing out),
`client_refuses_response_over_the_cap` (valid JSON padded to `MAX_RESPONSE_LEN + 1` + newline
refused) and `client_accepts_response_at_the_cap` (valid JSON padded to exactly `MAX_RESPONSE_LEN` +
newline parsed). Verification: `cargo test -p gpty-ipc` (63 unit + 2 integration passed), `cargo
clippy -p gpty-ipc --all-targets -- -D warnings`, `cargo fmt --all -- --check`, `python3
scripts/docs-check`, `./scripts/build-docs --check`, `./scripts/roadmap audit`.

Doc mirrors: `SECURITY.md` control-socket bullet (8 MiB client response cap),
`docs/content/docs/agents/security.md` IPC framing paragraph (the client read bound and the three
tests), `docs/content/docs/agents/defect-classes.md` `unbounded` mechanical-control row, and
`godot/docs.json` rebuilt.

Commits: 24071fa

## IPC-51

**Back off and cap the Unix IPC accept loop** - implemented in `267a9d8` (`fix(ipc): back off and
cap the Unix IPC accept loop`, `Cause: platform-parity`): `crates/gpty-ipc/src/server.rs` now shares
`ACCEPT_RETRY_INTERVAL` (100 ms) and `ACCEPT_FAILURE_ATTEMPTS` (50) across both platform accept
loops. The Unix arm keeps an `AcceptBackoff` state: each failed `accept()` increments the
consecutive count, logs `(consecutive failure N/50)` and sleeps 100 ms before retrying; more than 50
consecutive failures return an `io::Error` naming the count and socket path (about 5 s of backoff
before giving up), and any successful accept resets the count. The Windows pipe-create loop keeps
its existing pre-`created_any` cap and now uses the same two constants. Reproduced before the fix:
with `RLIMIT_NOFILE` lowered below the next free descriptor and one connection queued on a
`UnixListener`, the old immediate-retry arm produced 100,000 `EMFILE` accept failures in 125 ms; the
error path no longer spins or floods the log. Sibling sweep in the same commit:
`crates/gpty-gdext/src/ipc.rs` updates the stale comment and toast string that assumed `serve()`
only fails before the accept loop.

Test in `crates/gpty-ipc/src/server.rs`:
`accept_failures_back_off_then_give_up_and_a_success_resets_the_cap` covers the 100 ms retry delay
for the first 50 failures, the cap error's kind and consecutive-count message on the 51st, and the
reset after `accepted()`; the existing Unix accept tests (`round_trip`,
`connection_limit_drops_excess_connections`, socket probe/refuse) still pass. Verification: `cargo
test -p gpty-ipc` (64 unit + 2 integration passed), `cargo clippy -p gpty-ipc --all-targets -- -D
warnings`, `cargo fmt --all -- --check`, `cargo check -p gpty-gdext --lib`, `cargo check -p gpty-ipc
--tests --target x86_64-unknown-freebsd`, `python3 scripts/docs-check`, `./scripts/build-docs
--check`, `./scripts/roadmap audit`.

Doc mirrors: `docs/content/docs/agents/security.md` IPC framing paragraph (the backoff/cap and its
test), `godot/docs.json` rebuilt.

Commits: 267a9d8

## IPC-52

**Type-check timeout_ms before calling int() in IPC handlers** - implemented in `3ce4820083`
(`fix(ipc): type-check numeric request fields before int() coercion`, `Cause: untrusted-input`):
`WorkspaceIpcHandlers` in `godot/scenes/terminal/ipc_handlers.gd` now reads every request-derived
number through `number_param(source, key, default)` - int or float accepted, any other Variant
refused with `bad_param` (`-32602`). `paneWait`'s `timeout_ms` (default 10000, clamped 100..60000)
and `paneRead`'s `lines` (default 200, clamped 1..2000) go through it before `clampi`, and
`dispatch_request` validates the envelope `timeout_ms` once at entry before the `paneView` graph and
`pluginInstall` arms read it.

Reproduced on Godot 4.7.2 before the fix: `int([])`, `int({})` and `int(null)` raise `Invalid call.
Nonexistent 'int' constructor` inside `dispatch_request`, aborting the drain loop and dropping every
request already drained behind the bad one. Correction to the row's premise: `int("5000")` does not
raise (it returns 5000); only Array, Dictionary and null raise. The fixed contract still refuses a
String number with `-32602` because JSON numbers arrive as int/float only.

Tests in `godot/tests/integration/test_ipc_dispatch_contract.gd`:
`test_a_non_numeric_timeout_costs_only_its_own_answer` (a `paneWait` with `"timeout_ms": []`
followed by a valid `paneStatus` in the same batch - the bad request answers `-32602` naming
`timeout_ms`, books no pending wait, and the valid one still succeeds),
`test_a_non_numeric_envelope_timeout_is_refused` (String/Array/Dictionary/null envelope `timeout_ms`
refused `-32602`), plus refusal-table rows for `timeout_ms` and `lines` as Array, Dictionary, String
and null. Existing `test_a_pane_wait_is_booked_rather_than_answered_in_the_batch` (JSON float 500)
and `paneRead` lines tests stay green. `crates/gpty-cli/src/commands/wire.rs`'s handler-key scanner
now reads `number_param(params, "…")` as well as `params.get("…")`, keeping `pane-wait`/`pane-read`
keys in `wire_keys_are_the_keys_the_handlers_read`.

Verification: `GODOT=<4.7.2> ./scripts/gut-check test_ipc_dispatch_contract.gd` (51 tests, 619
asserts passed), `cargo test -p gpty` (106 passed), `cargo fmt --all -- --check`, `cargo clippy -p
gpty --all-targets -- -D warnings`, `python3 scripts/docs-check`, `./scripts/build-docs --check`,
`./scripts/roadmap audit`.

Doc mirrors: `docs/content/docs/agents/security.md` IPC params contract, `SECURITY.md`
control-socket hardening guard, `.agents/skills/gpty-public-surface/SKILL.md` Params bullet,
`godot/docs.json` rebuilt.

Commits: 3ce4820

## IPC-53

**Reject or log a malformed success payload in handler_outcome** - `handler_outcome`
(`crates/gpty-gdext/src/ipc.rs:143-145`) parses a GDScript success payload with
`serde_json::from_str(&result).unwrap_or(serde_json::Value::Null)`: malformed JSON becomes a silent
`Ok(null)` success with nothing logged, so the caller cannot distinguish a handler returning null
from the GUI returning garbage and the CLI reports success with an empty result. The refusal branch
(`:148-151`) is careful — it preserves the raw text as a `-32000` error — and the closed-channel arm
returns `-32000` as well. Existing tests (`:561-581`) cover valid JSON and refusal only. Fix: log
the parse failure with the method/request id, or return an internal error like the closed-channel
arm. Test: `handler_outcome(true, "not json")` is an error (or logged) rather than
`Ok(Value::Null)`. OCR sweep 2026-12-14 (local Qwen4-35B-A3B, no backticked identifier), triaged
2026-12-15 by direct read; consequence inferred, not reproduced.

## IPC-54

**Stop trimming cli_view lines after every appended batch** - `godot/scenes/panes/cli_view_pane.gd:225`
Once `_lines` grows past MAX_LINES this branch is taken on *every* subsequent batch (after trimming,
size == MAX_LINES, so any appended line pushes it over again). That means `"\n".join(_lines)` over
4000 lines plus a full `.text` assignment — a whole-document re-parse — on every streaming batch,
which is precisely the cost the function doc says the `insert_text` path exists to avoid. Trim only
when the ring actually overflows and drop the oldest batch from the editor (or batch several trims)
instead of rebuilding the document per batch. Verified 2026-12-15: After the slice at 226
_lines.size() == MAX_LINES, so the next append_array (224) makes 225 true again: every subsequent
batch takes the join-plus-`.text` rebuild (227), the exact cost the doc at 219-221 says insert_text
avoids. Recipe: Stream more than MAX_LINES (4000) lines into a CLI View pane, then observe each
further batch re-joining all lines and reassigning _editor.text instead of using insert_text.
Consequence inferred, not reproduced.

## IPC-55

**GptyKanban exposes bounded single-file board operations** - CORE-61 provides safe single-file
operations, but GDScript cannot call them through the existing facets. Add
`crates/gpty-gdext/src/kanban_api.rs` with a registered `GptyKanban` class/facet,
`ClassDB.instantiate` stale-extension handling, and the closed request parser.

Export only the initial single-file surface: load, create, mutate, and check-stamps. Complex inputs
use one JSON `GString`; outputs are bounded JSON with closed operation/error vocabularies, canonical
root/active identity, source stamps, warnings, the parsed board `read_only` capability, and
independent `detail_edit: full | prose_only | read_only` capability. Successful mutations return the
authoritative updated document/stamp for commit-then-apply consumers. Mutate accepts the canonical
root/active identity returned by load and revalidates the owning root/index policy, so a caller
cannot substitute another root or bypass an inherited board refusal. These are backend refusal
vocabularies, not merely UI hints. Payloads cannot select arbitrary paths outside the loaded board
root. Preserve board content out of logs and bound all diagnostic strings. Synchronous work is
limited to the single-file caps established by CORE-60/61; asynchronous directory jobs are not
hidden in this API.

Add Rust contract tests for malformed/unknown/oversized requests, every operation/error shape,
path/root-policy refusal, stale stamps, independent board/detail capabilities, authoritative success
payloads, and `scripts/check-ffi-surface` coverage for every GDScript caller. Acceptance: `cargo
test -p gpty-gdext`, `./scripts/check-ffi-surface`, and a minimal GDScript instantiate/call smoke
pass. Pane registration, directory jobs, and control-surface CLI/MCP methods are separate work; this
is a private GUI facet, not a public orchestration API.
