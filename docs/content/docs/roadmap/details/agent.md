---
title: "Roadmap details - AGENT"
weight: 900
build:
  list: never
---

Every AGENT row, by ID and in allocation order. The queue and its priority live on the release chain pages; this page is the evidence behind each row.

## AGENT-1

**Inspector pane** - private, tool-free, iterative OMP Q&A via a session-owned `GptyAi`
(`session_open` / `session_prompt` / `session_poll` / `session_cancel` / `session_close`); does not
attach to a terminal-hosted OMP TUI; pane `backend` setting (default `omp`)

Commits: d17bac7

## AGENT-2

**Reasoning pane** - passive projection of documented OMP reasoning from one terminal, selected by
`source_attachment_id`; never starts jobs or accepts concept captures

Commits: d17bac7

## AGENT-3

**OMP event channel** - second local socket (`gpty-events.sock`) accepting only `ompEvent`,
authenticated with a per-PTY capability injected at spawn; shipped `@gpty/omp-events` extension
dormant unless all four `GPTY_EVENT_*` vars are present

Commits: d17bac7

## AGENT-4

**"OMP Workspace" profile** - shipped built-in (Terminal + Inspector + Reasoning), never written to
the user store and not deletable

Commits: d17bac7

## AGENT-5

**Ecosystem presets** - shipped profiles for herdr, lazygit, nvim, claude, and OMP in
`profiles.default.json`, backed by per-tile `command` support in profile restore (`command` > legacy
`shell` > default, all through `sanitize_shell`).

Commits: d17bac7

## AGENT-6

**Agent skill** - ship `skills/gpty/SKILL.md` + `gpty --skill` printing the release-matched copy
(`include_str!`), with a `GPTY_ENV=1` guardrail; install locations documented for Claude Code,
codex, opencode, and OMP. MCP schema verified free of a `skill` tool.

Commits: d17bac7

## AGENT-7

**AgentState model** - `AgentState` enum (Idle / Working / NeedsAttention / Completed / Failed) in
`gpty-core`, with tiered detection: Tier 1 capability-authenticated events (authoritative), Tier 2
OSC state declaration (published standard; AGENTS.md constraints), Tier 3 regex/idle/exit heuristics
(display-only). No `ToolRunning`-via-exit-code - foreground-command exits are not reliably
attributable in a PTY.

Commits: d17bac7

## AGENT-8

**Generic CLI backend** - `CliBackend` in `gpty-ai` (subprocess NDJSON bridge) beside Mock/Omp, with
a backend/model picker in Inspector pane settings. Adapters use only each CLI's documented hooks -
never tokens, never TUI scraping.

Commits: d17bac7

## AGENT-9

**Inspector prompt fence** - `gpty-ai/src/prompt.rs` wrapped untrusted capture in a literal
``` fence with no escaping and interpolates `concept_name`/`source_pane` raw, so a capture containing a fence escapes the data block (omp-only, tool-free backend, so display-level). The fence now outgrows the longest backtick run in the capture (capped at 32) and metadata is flattened to one line.

Commits: d17bac7

## AGENT-10

**`@gpty/omp-events` on Windows** - the premise was stale, and that is the finding: the extension's
transport was already platform-neutral, down to the `win32` validation branch that shipped with it
in `013273c` (`net.connect(path)` opens a Unix socket for a socket path and a named pipe for a pipe
path, so the extension never needed a Windows transport - only proof that it had one). Nothing
proved it, and both the extension README and AGENTS asserted the opposite, which is exactly how the
item stayed on the queue. What shipped: (a) the Windows validation branch is tested - a `\\.\pipe\`
prefix is accepted **from the path alone** (the test passes an `fsModule.statSync` that throws,
because a pipe cannot be `stat`ed) while a Unix path, a drive path, a bare `\\.\pipe`, and a
non-prefix substring are refused; (b) a second test pins that the platform path reaches
`net.createConnection` unchanged, which *is* the Windows leg of the transport; (c) the chain is now
observed live instead of inferred: `extensions/gpty-omp-events/tools/send-event.mjs` runs the
extension's real forwarder inside a gpty pane (where the per-PTY `GPTY_EVENT_*` variables live) and
`scripts/smoke_pane_api.py` asserts the pane reports Tier 1 `working`, so one assertion spans env
injection → transport → capability check → translation → GDScript drain → agent state. That step
runs in `ci-check`, the Linux CI job and now `windows-smoke` (it skips only where `node` is absent).
The tool lives in `tools/` rather than `test/` because the Node runner discovers everything under
`test/` and a tool that needs a pane would fail the suite. Verified locally: the smoke passes end to
end with the new step, the tool exits 2 with a clear message when the activation variables are
missing, and `node --test` reports 7 extension tests. Docs corrected in the extension README, in
both AGENTS spots that called the extension Unix-only, and in a stale `lib.rs` comment claiming the
event-channel variables were Unix-only (they are injected on every platform, conditional only on
registration).

Commits: d17bac7

## AGENT-11

**Tier 2 agent state on Windows** - decided and landed: **the OSC is Unix-only by construction and
`gpty state <value>` is the declaration path**. The decision rests on what ConPTY is - a re-renderer
of its own model rather than a relay - so a sequence its VT engine does not implement never reaches
the pane, and that was measured: in the Windows GUT run a DECSET 2004 from the same PowerShell
fixture arrives while every `gpty_state` declaration fails. Recovering the OSC would mean
`PSEUDOCONSOLE_PASSTHROUGH_MODE` (0x8, Windows 11 22H2+, defined-but-unused in portable-pty 0.9.0,
which passes `INHERIT_CURSOR \| RESIZE_QUIRK \| WIN32_INPUT_MODE` and exposes no flags at all), i.e.
gpty owning `CreatePseudoConsole` plus a Windows fidelity regression - queued in Future rather than
smuggled in here. The new command reads the credentials a pane injects (`GPTY_EVENT_SOCKET`,
`GPTY_TERMINAL_SESSION_ID`, `GPTY_EVENT_CAPABILITY` - the only credential a pane's child holds,
since `GPTY_SOCKET`/`GPTY_SECRET` are stripped) and submits `gpty.state.declared` → generic
`state.declared` on the event socket: capability-gated instead of spoofable, display-only like every
declaration, no new IPC method, and deliberately **not** an MCP tool (`schema.rs` excludes it; the
MCP contract test fails if that exclusion is dropped, and the call-site seam test now checks
literals against *both* listeners - a fourth event-listener method fails it deliberately). `seq`
became optional in the `ompEvent` payload: a process born per declaration has no counter to
continue, the capability is what authorizes a submission, and `next_seq` now reports the session's
own counter (identical to `seq + 1` for the extension, which always sends one, so its stream is
unaffected; a sequenced submission must still advance). Verified: `scripts/smoke_pane_api.py`
injects `"<cli>" state needs-attention` into a real pane and polls `paneStatus` for
`agent_state: needs-attention` + `agent_state_tier: 1` - PASS locally (Linux, headless GUI), and it
now runs in the `windows-smoke` job, where it is the only program-facing declaration path; 2 new
gdext tests (an unsequenced declaration accepted and queued with `seq: 0`; an unknown value refused
before the session lookup), 3 new CLI tests (payload shape, credential mapping, an unknown value
refused before any socket), and the GUT mapping case (a declared value is carried, an absent one
declares nothing). The three OSC badge tests stay Windows-pended with the pend naming `gpty state`
as the path. AGENTS.md (OSC bullet + data-flow block) and SECURITY.md carry the decision.

Commits: d17bac7

## AGENT-12

**Agent-state dispatch can duplicate a follower's entry delivery** - `_dispatch_agent_state`
delivers to every pane whose `agent_state_source_id()` matches, including one the frame's
`_prime_new_pane_observers` scan has not primed yet: a follower that joins the `panes` group in the
same frame a terminal's slow poll emits, with the workspace's `_process` (the scan) running after
that emit, hears the change and then the scan's entry delivery of the same value (needs that
same-frame ordering and the tracker to be unchanged when the scan runs; display-only, so it is not
what the flake above observed, but it is the same once-on-entry-plus-every-change contract). Found
while fixing that flake. Fix direction: dispatch changes only to panes the scan has already primed
(it runs every frame, so an entry delivery lags at most a frame), or record the last-dispatched
value per (observer, source); keep the re-point and late-terminal tests green. **Closed:**
`_agent_state_primed` now stores `[source_id, last_state]` per observer and every delivery goes
through `_tell_observer`, the one delivery point: the scan's entry goes to the new pane alone (it
used to broadcast, re-telling settled observers whenever any pane attached), a change dispatch
reaches only panes already settled for that source (an unprimed follower cannot hear a change first
and then its entry as a duplicate), and a repeat of the value an observer holds is dropped - the
dispatcher-side mirror of the terminal's own `_badge_state` rule. The re-point and late-terminal
paths are unchanged (the source half of the record is what re-primes them). Evidence: three new
contract tests (a change dispatched before the entry prime → dropped, the entry still delivered
once; a second follower attaching → the settled one not re-told; a repeated dispatch → dropped, a
real transition lands), the pre-existing exact-sequence, vocabulary, badge, re-point, late-terminal
and observes-nothing tests, `gut-check`, and `scripts/ci-check`.

Commits: d17bac7

## AGENT-13

**The OMP event channel is capped at four events a second, so the Reasoning pane and the agent badge run seconds behind the session** - found
2026-11-14 in daily use and measured against the live event socket: the extension's
one-connection-per-event client (`extensions/gpty-omp-events/src/transport.js` `sendOne`) wrote its
request, half-closed, and never read the answer, and a socket only reaches `end`/`close` once its
readable side has been consumed - so every event sat out the full `DEFAULT_TIMEOUT_MS` (250 ms) and
the forwarder pumped 4.0 events/s, on Node 26.13.1 and Bun 1.4.4 alike. Reasoning deltas flush every
16 ms, so a thinking turn outran the channel by ~15x: the 128-slot outbox dropped the oldest chunks
and `omp.agent.settled` sat behind the whole backlog, which is why the pane kept printing after OMP
had finished and the badge flipped only when it caught up. Fix: `socket.resume?.()` at connect (the
answer is discarded; the channel stays fire-and-forget), measured ~4 800 events/s on Node and 5
769/s on Bun. Test: `test/extension.test.js` "takes the answer off the wire so a connection can
finish" - a socket double that closes only after its bytes are read, which times out without the
fix. A running OMP keeps the module it loaded, so the session must restart (as the README already
says for plugin changes).

Commits: bf04399

## AGENT-14

**A streaming pane re-copies the whole turn for every delta** - code: Inspector `_handle_envelope`
(`godot/scenes/panes/inspector_pane.gd:146-174`) does `_assembled += str(...)` then
`_render_markdown(_prompt_quote + _assembled)` per `delta`, two whole-turn copies on top of the
coalesced render; Reasoning `_append_live_text` (`godot/scenes/panes/reasoning_pane.gd:548`) does
`rec["text"] = text + delta` per delta, so n deltas copy O(n^2) bytes while `MarkdownView` coalesces
only the re-parse. The Inspector also `JSON.stringify`s a constant poll payload every frame
(`inspector_pane.gd:109-125`). Fix: add
`MarkdownView.set_markdown_parts(prefix: String, parts: PackedStringArray)` that stores the
prefix/pieces and joins once inside `_apply_pending`; Inspector and Reasoning append deltas to a
`PackedStringArray`, joining/truncating once at the cap; cache the Inspector poll payload per
session id. Tests: `test_inspector_pane.gd`/`test_reasoning_pane.gd` pass, rendered text and cap
behavior identical; `reasoning_bench` 256 KiB burst `burst_ms` down expected >=2x and `catchup_ms`
not worse; new `godot/tests/bench/inspector_bench.gd` records the same shape. Evidence:
`TEMP/gdscript-opportunities.md`.

## AGENT-15

**A turn that fails mid-protocol never says what the omp child printed** - found 2026-10-31 while
closing v0.7.1's logging item, which moved backend stderr to `debug` because program output is not
log material. `OmpProcess::describe_failure` appends the bounded `StderrTail` to a *start-up*
failure, but a turn that fails after the handshake emits `AiEvent::Error` with the protocol error
alone (`omp.rs`, `run_omp_session`'s `if let Err(error) = result`), so the provider error the child
wrote to stderr is visible neither in the pane nor in the console. The respawn path makes it worse:
a new `OmpProcess` replaces the old one, so the dying child's tail - the one that explains the crash
- is dropped with it. Fix: freeze the tail per turn (a slice `run_omp_session` takes before a
respawn discards the process) and append it to the turn's error message when non-empty, in the
format `describe_failure` already uses; test with a fake omp that greets `ready`, prints an
escape-wrapped line to stderr on `prompt` and exits, asserting the pane's error carries the stripped
text.

## AGENT-16

**Inspector / Reasoning follow-ups** - host-tools bridge and OpenAI-compatible HTTP still planned.
Provider-specific CLI adapters follow the v0.5.2 generic `CliBackend` lane: documented
hooks/extensions only, never token reuse or TUI scraping.

## AGENT-17

**A turn blocked on an approval or a question still reads as `working`** - `AgentState::NeedsAttention`
exists (`crates/gpty-core/src/agent_state.rs`) and the Tier 1 path can dispatch it, but nothing
emits it: the `@gpty/omp-events` allowlist forwards session/agent/turn/tool lifecycle only, and
`omp_events.rs` whitelists exactly those nine names plus `state.declared`, so a turn parked on an
approval prompt or on OMP's `ask` tool keeps the badge at `working` for as long as the user takes to
notice. OMP publishes both:
`tool_approval_requested{sessionId,toolCallId,toolName,reason?,approvalMode}` and
`tool_approval_resolved{...,approved}` are notification events, and a model-issued question arrives
as `tool_execution_start` with `toolName === "ask"` (`omp://hooks.md`, `omp://tools/ask.md`). Fix:
subscribe to the two approval events and to `tool_execution_start` filtered on `ask`, forward
`omp.attention.required{reason:"approval"\|"question", tool_name, approval_mode}` and
`omp.attention.cleared`, whitelist both in `omp_events.rs` (bounded `tool_name`, mode as a small
enum), and dispatch `NeedsAttention` through the existing tracker. An approval resolving must not
fabricate `Working` - it returns the tracker to whatever the last lifecycle event says. Tests:
extension test asserting the two forward plus the ask filter, Rust translation tests for the bounds,
GUT precedence test (Tier 1 `NeedsAttention` outranks a Tier 2 `idle` and clears back to it).

## AGENT-18

**A harness with no gPTY integration shows no agent state at all** - Tier 1 is the authenticated
`ompEvent` socket, and Tier 2 needs the program itself to emit `gpty_state` or OSC 7501 (v0.10.2),
so every other agent gPTY lists as a guest (claude code, codex, opencode, gemini-cli) reaches only
Tier 3: a fixed generic regex/idle/exit heuristic (`crates/gpty-core/src/agent_state.rs:1-20`) that
knows none of their prompts, so a pane parked on "do you want to proceed" reads as idle or working
and never needs-attention. Fix: a manifest-driven Tier 3 - one engine, one TOML per agent (region
regex and presence rules over the last N screen lines, plus `osc_title` and `osc_progress`),
manifests shipped for those four harnesses, a user override directory and a reload verb so a new
harness is data rather than a release, tuned conservative because a false negative costs nothing and
a false positive costs a badge flash. It stays display-only under the Tier 2 guarantee - badge and
nothing else, no concepts, actions, layouts or IPC - because screen text and titles are spoofable.
Tests: recorded screen fixtures per manifest, a spoof fixture proving a pasted screen changes only
the badge, and precedence tests against Tiers 1 and 2. A harness that adopts the generic OSC 7501
channel (v0.10.2) bypasses this lane entirely; the manifests are only for the ones that emit
neither.

## AGENT-19

**Nothing streams workspace, pane and agent state to a consumer** - the control socket is
request/response, and the event socket carries `omp` events under a capability scope
(`crates/gpty-gdext/src/omp_events.rs`), so a consumer outside the app - an orchestrator pane, a
status bar, a test harness - has to poll `paneStatus` and `list-panes` and diff the results, missing
every state that changes and reverts between polls. Fix: a `subscribe` verb on the control socket
streaming typed state changes (pane created, closed, renamed, agent state, badge and unread
counters) with a monotonic sequence id and a `since` cursor over a bounded replay window,
capability-scoped like the event socket and additive by construction: no existing method changes,
MCP untouched, an older client keeps polling. A consumer that falls behind the window is
disconnected with a typed error instead of silently skipping events. Ordering note: this row ships a
capability-scoped socket surface one release before v0.11.1's permission item (SEC-60) decides the
control-surface grant model - the tiers defined here are the vocabulary SEC-60 extends, not a
parallel one. Tests: two clients observe one
sequence, a reconnect with `since` replays without gaps inside the window, a denied capability is
refused, and a slow consumer is disconnected rather than losing events.

## AGENT-20

**Everything waiting on the user is scattered across panes and workspaces** - the badge answers
"what is this pane doing", a toast answers "what just happened", and the v0.9 unread markers answer
"what did I miss here", so with a full grid the user scans it to find the one blocked pane, and a
pane on another workspace is invisible. Fix: an Inbox overlay (the existing `OverlayPanel` keyboard
contract) driven by a pure, testable queue model fed by badge and unread state: needs-attention,
failed, finished-but-unread, and unread output, oldest-first with jump-to-oldest and next, cleared
on activation, Enter focusing the pane and doing nothing on its behalf. Accessibility follows the
badge rule - a distinct shape and a word per state, never colour alone. Answering an agent's
approval from the Inbox is orchestration and stays out of core per the architecture boundary; if it
ever lands, agent-supplied text is data - fenced, never an instruction - and only the human can
answer. Tests: pure-model ordering, dedupe and clear-on-activation, overlay focus return, and an
assertion that activation never dispatches an action. A 7501 record's `title`/`msg` (v0.10.2) is the
line the queue shows for an agent pane.

## AGENT-21

**A pane never shows what its turn cost or how full its context is** - both numbers ride seams gPTY
already listens on: `message_end` carries
`message.usage.{input,output,cacheRead,cacheWrite,totalTokens}` and `message.usage.cost.total`, and
`ctx.getContextUsage()` returns `{tokens, contextWindow, percent}` (`omp://hooks.md` notification
events; RPC's `get_session_stats` is the same data). The extension forwards neither, so a workspace
running three `omp` panes cannot see which one is at 92% of its window, nor what the last hour cost.
Fix: on `message_end`/`turn_end`, forward a numbers-only
`omp.usage.turn{cost_micros, input_tokens, output_tokens, cache_read_tokens, context_tokens, context_window, context_percent}`
- integers only, no message text, so nothing here is program content - whitelist it in
`omp_events.rs`, accumulate per terminal in GDScript (counters are monotonic within a session;
`session.bound` resets them), and render a cost and a context segment in `status_bar.gd` plus the
pane tooltip. Tests: GUT accumulation across turns, reset on rebind, and 0/100 % boundary
formatting.

## AGENT-22

**A retry storm, a fallback, or a disabled credential looks like a hang** - `auto_retry_start{attempt,maxAttempts,delayMs,errorMessage}`,
`auto_retry_end{success,attempt,finalError}`, `retry_fallback_applied{from,to,role}`,
`retry_fallback_succeeded`, `credential_disabled{provider,disabledCause}`,
`auto_compaction_start{reason,action}` and the terminal `session_exit{reason,kind}` are all
notification events; none is forwarded, so a provider 429 with six backoff attempts renders as an
agent that stopped talking, and a compaction that eats the window is invisible. Fix: forward them as
`omp.retry.*`, `omp.compaction.*`, `omp.credential.disabled` and `omp.session.exit` (attempt/delay
as integers, provider as a capped slug), map `auto_retry_start` to `Working` with a source notice,
`credential_disabled` and an errored `session_exit` to `Failed` with the cause in the notice, and a
clean `session_exit` to `Completed`. `errorMessage`/`disabledCause` are provider text: they ride the
notice and never a log line (AGENTS logging rules), and they would be the first allowlist entries
that are provider-authored text, so `docs/content/docs/agents/security.md`'s observability paragraph
is amended in the same commit - bounded, display-only, never persisted. Tests: Rust translation
bounds, GUT notice text per mapping.

## AGENT-23

**An `omp` pane keeps the shell's title, not the session's** - OMP names every session (auto-title,
`/rename`, `title_change`) and persists it three ways: the fixed 256-byte `title` record at line 1
of the JSONL, `history.db`'s `session_titles`, and the `session` header's `title`/`titleSource`.
gPTY titles the tile from the shell's OSC 0/2, so four OMP panes read as the same shell path and the
user cannot tell which session is which. Fix: forward `omp.session.titled{title}` - the extension
learns the id from `ctx.sessionManager.getSessionId()` and the directory from `ctx.cwd`, so the file
is `~/.omp/agent/sessions/<encoded-cwd>/<iso>_<session id>.jsonl` and its line-1 `title` record can
be read once per binding (cache it; never re-glob per turn) - the extension reads that file locally
and forwards only the bounded title, never the path or any other record. An auto-title is a model
summary of the user's own prompt, so the `title` allowlist entry is added to
`docs/content/docs/agents/security.md` in the same commit (bounded, display-only) - then let
`TerminalPane` apply an agent-supplied title that wins over OSC while the session is bound, is
dropped on `session.shutdown`, and is never written to layout/profile/workspace JSON - the same
user-owned-state rule the Reasoning source id follows. Tests: GUT precedence (shell OSC vs bound
agent title vs user rename) and the drop-on-shutdown path.

## AGENT-24

**Nothing lists the user's OMP sessions, their cost, or reopens one** - "sessions" are files plus
three indexes, all readable without touching OMP's state:
`~/.omp/agent/sessions/<encoded-cwd>/<iso>_<uuid>.jsonl`, `history.db` (`session_titles`,
`session_recaps`, `history`+FTS5 prompt search), and `stats.db`
(`session_rollup{session_file,requests,total_tokens,cost_total,models,tool_calls}` over ~100k
`messages` and ~97k `tool_calls` rows that `omp stats` already parsed). gPTY knows none of it, so
ten agents run today cannot be found, compared or reopened from the GUI. Fix: a read-only `sessions`
pane for the workspace directory - title, age, lifecycle status (the tail marker), requests, tokens,
cost, models - read from `stats.db`/`history.db`, with the JSONL only for the title fallback, plus
prompt-history search over `history_fts` and exactly two actions, both documented CLI: resume in a
new terminal via `omp --resume=<id>` through the existing spawn path, and export via `omp --export`.
The agent dir is resolved once from `PI_CODING_AGENT_DIR`/`--profile`, and every path is gated to
`<agent dir>/sessions/**` and those DBs opened read-only - never a user-supplied path, because these
files hold full prompts. `omp session lease --json` marks a session a running `omp` still owns.
Tests: Rust reader unit tests over fixture rows (title fallback, status mapping, cost aggregation, a
locked DB during a live write).

## AGENT-25

**A finished session can only be read in the terminal it ran in** - the JSONL is a complete
structured transcript: assistant text and thinking blocks, `toolCall` blocks with `arguments`,
`toolResult` messages with `content`/`details.isError`,
`compaction{tokensBefore,tokensAfter,summary}`, `branch_summary`, `reset_boundary`, `model_change`,
`mode_change`, all linked by `id`/`parentId`. The Reasoning pane keeps only the live turn's thinking
and nothing on disk, so reviewing what an agent did after it exits means reopening the TUI -
`omp render` proves the reconstruction is faithful, and `omp --export` proves it is readable. Fix: a
read-only Markdown projection of one selected session - walk `id`/`parentId` from the header, draw
compaction and reset as dividers, render tool calls as collapsed one-line cards that expand to the
result, keep thinking behind a toggle - reusing `markdown_view.gd` and the sessions pane's gate,
chunked under the same 1 MiB `text_read` guard per chunk rather than on the file. Display only:
never logged, never indexed into the wiki or a history DB. Tests: Rust projection tests over
fixtures (tree order, dividers, a missing parent, a truncated tail line from a killed `omp`), GUT
render of a 5 MB fixture with the time recorded.

## AGENT-26

**Subscription limits are invisible until a request fails** - `omp usage --json` reports every
authenticated account's windows
(`{provider, limits:[{label, window:{id,resetsAt}, amount:{usedFraction,remainingFraction,used,limit}, status}]}`),
and OMP persists snapshots to `agent.db`'s
`usage_history(provider,account_key,limit_id,used_fraction,status,resets_at)`; a user running three
agents against one 5-hour window finds out at the 429. Fix: a status-bar chip ("62% · resets 14:20")
fed from `usage_history` with no network, plus a manual refresh that runs `omp usage --json` and
merges the fresher snapshot behind a settings toggle (the command calls provider APIs). The DB
schema is internal, so a failed read degrades to "unavailable", never an error dialog. Display only
- no gating, no scheduling, no orchestration - and `email`/`accountId` are dropped at parse time so
no account identity reaches a widget or a log. Tests: Rust parse test over a fixture report and a
fixture row, GUT chip formatting at the warning threshold.

## AGENT-27

**Nothing inside an `omp` TUI says which gPTY pane it is running in** - the one channel in the other
direction. `@gpty/omp-events` is loaded inside the user's TUI process and already holds all four
`GPTY_EVENT_*` values at spawn (socket, `GPTY_TERMINAL_SESSION_ID`, capability, protocol), so it
knows its pane; `ctx.ui` is the only insertion point into that pane's screen, because gPTY cannot
paint over an alternate-screen TUI. `ctx.ui.setStatus(key, text)` is a keyed status-line entry
(OMP's own authoring doc uses it for a token counter), so
`setStatus("gpty", "T3 · mosaic · linked")` coexists with OMP's entries;
`setWidget({widgetLines, widgetPlacement})` costs vertical space a 12-row tile does not have, and
`setTitle` collides with the OSC 0/2 path the session-title row above reads back. Value is the one
class of fact a TUI cannot show - which workspace/pane this session belongs to, and whether the
event socket is live ("linked" vs "events off") - because the evidence lives in other panes.
Constraints: display only, `ui.*` calls and never `pi.sendMessage`/`sendUserMessage` (that would put
text into the model's context and cross from display into orchestration), and `ctx.hasUI` is false
under `--mode rpc\|json\|print`. Unverified: whether an entry survives `session_switch`, and how
`widgetPlacement` behaves in a short tile - probe with
`extensions/gpty-omp-events/tools/send-event.mjs` before designing around either. Ordered below the
seven because it is chrome, not information about the user's work. Tests: extension test asserting
the status text is derived from the injected ids and cleared on `session_shutdown`; GUT only if a
gPTY-side setting gates it.

## AGENT-28

**Hosting an `omp` session inside a gPTY pane is not the plan (ACP and RPC evaluated)** - won't fix,
decided 2026-12-04: gPTY will not build a UI around OMP. `omp acp`
(Agent Client Protocol over stdio, one command, no flags) and `omp --mode rpc\|rpc-ui` (versioned
NDJSON, `omp://rpc.md`, protocol v1 with `rpc_chunk` reassembly for v2) would both let gPTY draw a
*replacement* OMP TUI: structured assistant text, thinking, tool cards with `tool_result.content`, a
real approval dialog, todo/plan state, and
`get_entries`/`get_tree`/`get_messages_page`/`export_html`/`get_session_stats`/`session_info_update`
for history. The Inspector already speaks a subset of that wire. Rejected because it moves L4
into core: hosting the user's session means gPTY owns auth prompts, tool approvals, the message
queue, compaction and session lifecycle - the orchestration AGENTS.md's ADE boundary leaves to the
ecosystem - and the pane would drift with every OMP release. Observation through the event socket
(v0.10.1) plus the Inspector's private tool-free session covers what a display-only layer owes the
user. Reopening evidence: a user-visible capability that cannot be expressed as observation - the
plausible one is a structured diff-review surface for `edit`/`ast_edit` results, which needs
`tool_result.content` rendering rather than session hosting, and would be built as a read-only
projection over the transcript, not as an embedded agent.

## AGENT-29

**Subagent work is invisible while it runs** - OMP has no per-subagent lifecycle or progress event
(`omp://hooks.md`'s catalog: no spawn/child-progress entry; an extension's `ctx.agent` only names
`{kind,id,name,depth,parentId}`), yet one `task` call can run several children for minutes and cost
more than the parent turn - `stats.db`'s `agent_type='subagent'` rows show children at several times
the parent's request count in this repo's own sessions. Three read paths exist and none is free:
children's transcripts land as `<AgentName>.jsonl` in the session's sibling directory,
`omp ps --json` lists daemon-supervised background jobs (not subagents), and RPC's
`set_subagent_subscription{level}` streams child progress only in hosting mode (see the row above).
Scheduled for v0.10.1: a count-only chip ("3 agents") derived from the session directory's `*.jsonl`
mtime window, never a progress view; a per-child state machine is orchestration.

## AGENT-30

**Multi-provider `gpty-ai` backends and AGY Inspector adapter** - extend `crates/gpty-ai`
(`types.rs`, `registry.rs`) to support multiple AI providers alongside `Mock`, `Omp`, and `Cli` -
starting with Antigravity (`agy`) - with no designated default backend so any pane in any workspace
can run any provider, including multiple providers in the same workspace. Support multiple saved
provider configurations (named entries carrying backend kind, command/args, model, and provider
options) rather than one global backend choice. Because `agy` has `--disable-slash-commands`,
`--sandbox`, and `--settings` rather than an `omp --no-tools` flag, adapt the Inspector fence per
provider (e.g., `agy -p --input-format stream-json --output-format stream-json` or `agy acp` paired
with provider-appropriate tool restriction such as an inline `--settings` / `PreToolUse` deny guard
and explicit capability/tool-fence disclosure in `InspectorPane`) instead of excluding AGY from
Inspector. Documented CLI surfaces and hooks only; never reuse OAuth tokens or scrape TUI output.
Tests: `gpty-ai` unit tests for multi-provider config parsing, AGY adapter command
construction/framing, and credential stripping (`STRIPPED_INHERITED_ENV_KEYS`).

## AGENT-31

**Generalize the event socket and Reasoning layer beyond OMP** - widen
`crates/gpty-gdext/src/omp_events.rs` (`ALLOWED_EVENTS`, `WIRE_TO_GENERIC`) and
`godot/scenes/panes/reasoning_pane.gd` (`_idle_status()`, session-status wording) so the
observability pipeline is provider-neutral instead of OMP-hardcoded. Downstream
`gpty_core::events::GENERIC_EVENT_NAMES` is already adapter-neutral; accept provider-neutral or
provider-namespaced wire events (e.g. `agy.*`, `agent.*`) alongside `omp.*` and
`gpty.state.declared`, and have `ReasoningPane` adapt its idle/setup copy and session capability
status to the active/configured provider (such as `hooks.json` lifecycle + `gpty state` vs.
streaming `thinking.delta`). Keep the strict field allowlist, bounded caps, and per-PTY capability
gate intact. Tests: Rust allowlist/translation unit tests for non-OMP wire events and GUT
`ReasoningPane` tests for generalized status and event routing.

## AGENT-32

**Side questions in the Inspector have no topics, no history and no steering drafts** - measured
2026-12-08 against omp v19.4.9: `omp --mode rpc` exposes `btw` (`{question, recordId?, inject?}`,
returns the running record), `btw_cancel` (`{recordId?}`) and `get_btw_history` (module
`modes/rpc/rpc-btw.ts`), and streams `btw_delta {recordId, delta}` plus `btw_record {record,
inject?}` lifecycle frames - last frame per id wins, and `record.inject` carries the parsed
`<inject>`-block steering prompt of a completed turn. A record is `{id, question, images?, answer,
status running|complete|cancelled|error|interrupted, createdAt, updatedAt, error?, leafId,
followUps[]}`; a topic is a record plus follow-ups asked with its `recordId`. Probed end to end with
the exact spawn shape gpty-ai uses (`omp --mode rpc --no-tools --no-session`,
`crates/gpty-ai/src/omp.rs`): `get_btw_history` answered `records: []`, `btw` acked a running record
and streamed `btw_record`; the ephemeral child works because the manager calls
`sessionManager.ensureOnDisk()` itself. This rides the Inspector's own private child, so it does not
reopen the AGENT-28 hosting decision. Fix: the `Omp` backend writes the three frames and maps
`btw_delta`/`btw_record` onto new `AiEvent` variants (own `EventChannel`, terminal-safe like the
answer lane); `GptyAi` gains `session_btw`, `session_btw_cancel` and `session_btw_history` beside
`session_prompt`, behind the same `checked_session` gate; `inspector_pane.gd` gains a chat|btw mode
toggle - btw lists topics with status and folded follow-ups, and an `inject: true` ask shows its
steering draft as a copyable block, never auto-typed anywhere. Answer text is display-only per the
logging rule. Tests: fake-child omp.rs tests (ack shape, delta reassembly onto a record id, cancel
bool, history list), GUT render of a multi-topic history.

## AGENT-33

**A `/btw` asked in an `omp` TUI is invisible outside that terminal** - measured 2026-12-08: the TUI
persists every side-question topic as schema-validated JSON under the session's own directory,
`<session-dir>/btw-history/entry-<id>.json` with `.lock` and `.title` siblings (validator
`session/btw-history.ts`, ids `[A-Za-z0-9][A-Za-z0-9_-]{0,127}`); live records exist under
`~/.omp/agent/sessions/--<project>--/<stamp>_<uuid>/btw-history/`. gPTY already learns the live
session's id from `session.bound` (`@gpty/omp-events`), so the directory is resolvable. The
interactive TUI has no inbound control socket, so nothing outside it can ask or stream a topic: the
RPC `btw` commands reach only a spawned rpc-mode child (AGENT-32), and injecting `/btw ...`
keystrokes is fragile - the answer renders in the TUI, not in gPTY. Fix direction stays
observe-never-orchestrate: a read-only surface - the Inspector or the sessions list (AGENT-24/25) -
shows the main session's btw topics from disk (question, status, answer, follow-ups) using the
existing file-watch path; asking remains a TUI action. Inferred, verify when building: disk records
land on lifecycle saves, so a running topic shows its last saved state, not live deltas; live
streaming needs `@gpty/omp-events` to forward `btw_delta`/`btw_record`, whose reach from the
extension API is unconfirmed. Tests: reader tests over history fixtures (newest-first order, a
corrupt entry skipped like the TUI reader does, a `running` record surfaced), GUT list render; text
display-only, never logged.

## AGENT-34

**End the CLI exchange once a terminal frame is relayed** - `relay_frame` now returns whether the
relayed event was terminal, and `drive_child` breaks its frame loop and drops the child's stdin on a
`done` or `error` frame; the post-exit non-zero-status check is skipped once a terminal frame was
relayed. A delivered answer can no longer be turned into `Error{"cli backend stopped emitting
frames"}` by a lingering adapter, and an error frame followed by a non-zero exit yields one terminal
event instead of two. Tests: `cli_session_done_lingering_child_emits_only_done` (adapter writes
`done` then sleeps 15s with stdout open; past the 10s `FRAME_TIMEOUT` only `Done{"delivered"}` is
observed) and `cli_session_surfaces_child_error_frame` (error frame then `exit 1` produces exactly
one terminal event, the adapter's own error). The terminal-frame contract is recorded in
`crates/gpty-ai/README.md` and the inspector wiki.

Commits: 4da6120, c9f4bad

## AGENT-35

**Emit a terminal event when the CLI child exits without one** - `run_one_prompt` now synthesizes
`AiEvent::Error{"cli backend exited without a terminal frame"}` when the child reaches EOF and exits
without having relayed a terminal frame (a cancelled turn still emits `Cancelled` instead), so
`EventSink::emit` clears `ActiveRun` and the next `prompt()` is accepted instead of failing with `a
turn is already running`. A non-zero exit keeps its exit-status error; a relayed `done`/`error`
still yields exactly one terminal event with no synthesized follow-up. Test:
`cli_session_silent_exit_yields_terminal_event` in `crates/gpty-ai/src/cli.rs` (stub adapter reads
the request line and `exit 0`: one terminal `Error` naming the missing terminal frame, then a second
`prompt()` returns `Ok`). Contract recorded in `crates/gpty-ai/src/cli.rs` module docs,
`crates/gpty-ai/README.md` and the inspector wiki.

Commits: b128de3

## AGENT-36

**Make CLI cancellation interrupt blocking reads and waits** - `drive_child` now wraps the
`read_frame` call and the post-EOF/post-terminal `child.wait()` in `tokio::select!` (biased, cancel
first) against `cancel.notified()`. A cancel while blocked calls `CliChild::stop()` (kill plus
stderr-drain abort) and returns without a terminal frame, so `run_one_prompt` emits one
`AiEvent::Cancelled`; a terminal frame relayed before a cancel during the exit wait still stays the
turn's only terminal event via `relayed_terminal`. `CliChild::stop()` also drops the redundant
`timeout(EXIT_WAIT, child.wait())` after `Child::kill().await` (tokio's `kill` already awaits the
reaped exit status) from the cancel and exit-wait timeout paths. Tests:
`cli_session_cancel_interrupts_blocked_read` (stub `read line; exec sleep 30` emits no frames;
cancel 1s after `prompt()` yields exactly one `Cancelled` within a 2s bound; pre-fix it produced
`Error{"cli backend stopped emitting frames"}` after the 10s `FRAME_TIMEOUT`, total test run 10.01s)
and `cli_session_cancel_interrupts_post_eof_wait` (adapter closes stdout, signals EOF, then sleeps
30s; cancel yields one `Cancelled` instead of the pre-fix `Error{"cli backend did not exit within 2s
after closing stdout"}`). The obsolete `cli_session_cancel_racing_terminal_frame_emits_only_done`
test was removed because a cancel while the frame read is blocked now interrupts the read rather
than waiting for the frame; `cli_session_done_lingering_child_emits_only_done` still covers the
delayed exit after a relayed terminal. Contract recorded in `crates/gpty-ai/src/cli.rs`
module/function docs, `crates/gpty-ai/README.md` and the inspector wiki.

Commits: 508e829

## AGENT-37

**Retire the OMP child on protocol errors** - `OmpProcess::next_frame` now marks the child dead on
both protocol-error paths that previously returned `BackendError::Message` without retiring it: a
malformed JSON frame from `serde_json::from_str` and a rejected frame from `RpcFrameDecoder::push`
(invalid/interleaved `rpc_chunk` metadata, base64, or reassembled JSON). `run_omp_session` sees
`is_dead()` before the next prompt and spawns a fresh child, so a live but desynchronized process is
never reused after the turn that failed on it. Test: `omp_session_respawns_after_protocol_errors` in
`crates/gpty-ai/src/omp.rs` drives a stub child through a malformed JSON line, an invalid
`rpc_chunk` (fresh child), and a healthy `agent_end` turn (third child); it asserts the first two
turns surface `Error` events and the pid file records three distinct child PIDs. Pre-fix, the first
child stayed alive and was reused for every later turn.

Commits: 6dc38b1

## AGENT-38

**Clear pending chunk state on decoder errors** - `RpcFrameDecoder::push` in
`crates/gpty-ai/src/omp.rs` now clears `self.pending` on every error path: the chunk branch moved
into `push_chunk`, and `push` sets `self.pending = None` whenever `push_chunk` returns `Err`, while
the non-chunk interrupted path uses `self.pending.take()` so the abandoned sequence is released
before returning the error. Previously the interrupted-sequence check and a `decode_base64_into`
failure returned `Err` with `self.pending` still `Some` (only the invalid/interleaved branch reset
it), so the next valid frame on the same decoder failed again with `OMP rpc_chunk sequence was
interrupted` and the partial chunk bytes stayed allocated for the decoder's lifetime. AGENT-37
already retires the OMP child on a decoder error, so the session path drops the decoder; this closes
the decoder's own stale-pending contract. Test:
`rpc_chunks_clear_pending_after_abandonment_and_decode_failure` in `crates/gpty-ai/src/omp.rs`
pushes a valid `index: 0` chunk, then a non-chunk frame (expecting the interrupted error), then a
valid non-chunk frame that must decode cleanly; it does the same after a base64 decode failure
(`data: "!!!!"` at `index: 1`) and after a chunk missing `chunkId`. Pre-fix, the second non-chunk
push still returned `OMP rpc_chunk sequence was interrupted`. `cargo test -p gpty-ai` passes (50
tests).

Commits: 8a74cd8

## AGENT-39

**Bound and make interruptible the OMP prompt write** - `prompt()` in `crates/gpty-ai/src/omp.rs`
now computes the turn deadline before the stdin write and wraps that write in `tokio::select!`
against both the deadline and `cancel.notified()`; if either fires it kills the child
(`kill_and_wait`) and emits `Cancelled` or the `omp prompt timed out` error, because a partial JSON
line left in stdin would corrupt the next turn. `abort_and_wait()`'s abort write is bounded by
`CANCEL_WAIT` and also kills the child when it fails to land. The equivalent CLI-bridge request
write in `drive_child()` (`crates/gpty-ai/src/cli.rs`) was swept into the same cancel select, so an
adapter that stops draining stdin no longer leaves cancel invisible until `PROMPT_TIMEOUT`. Tests:
`omp_prompt_write_is_bounded_and_cancellable` drives a stub that never reads stdin with a 64 KiB
capture (JSON-escaped past the pipe buffer), cancels, and requires `Cancelled` within 2 s plus a
successful next turn on a fresh child; `cli_session_cancel_interrupts_blocked_write` proves the same
for the CLI bridge. Verified with `cargo fmt --all`, `cargo clippy -p gpty-ai --all-targets -- -D
warnings`, `cargo test -p gpty-ai` (52 passed).

Commits: 41565e5

## AGENT-40

**Fix the CancelSignal lost-wakeup race** - `CancelSignal::notified()` checked `is_cancelled()`
before creating the `Notified` future, so a `cancel()` landing between the check and waiter
registration was lost: `cancel()` stores the flag then calls `Notify::notify_waiters()`, which
stores no permit and wakes only already-registered waiters. `notified()` now pins the `Notified`
future, calls `enable()` to register it, then checks the flag before awaiting, so either the flag is
observed or the registered waiter is woken. This covers both cancellable selects in `cli.rs` (frame
read and post-EOF/post-terminal exit wait) and the `omp.rs` prompt select; `mock.rs` only polls
`is_cancelled()` synchronously.

Commits: 358a11f

## AGENT-41

**Linearize prompt against session close** - `AiSession::prompt` now takes the `active` mutex before
checking `closed`, and `AiSession::close` takes the same mutex, sets `closed`, cancels the active
run and sends `SessionCommand::Close` while still holding it, so `Prompt` and `Close` are ordered:
once closed, `prompt()` returns `Err("session is closed")` and never returns `Ok` with a run the
exiting worker will not read. Previously the closed check ran before the lock, so `close()` could
set closed and enqueue `Close` between that check and the `Prompt` send; the worker read `Close`,
exited and dropped the receiver while `prompt()` returned `Ok`, leaving `active` set with no reader
- every later prompt failed with "a turn is already running" and `poll()` never yielded a terminal
event. Tests in `crates/gpty-ai/src/registry.rs`: `close_marks_closed_under_the_active_lock` holds
the active lock and asserts `close()` does not mark the session closed until the lock is released
(fails on the pre-fix code); `prompt_and_close_race_never_wedges` loops 2000 concurrent
`prompt()`/`close()` races and requires any `Ok` prompt to reach a terminal event, post-close
prompts to return "session is closed", and the active slot to clear. Pre-fix reproduction on
9b8af10b: the 20,000-iteration concurrent harness without an injected yield gave prompt_ok=60
wedged=0 (the row's recorded repro was iterations=20000 prompt_ok=789 wedged=true on
docs/ocr-triage-repro with the yield). Verified with `cargo fmt --all -- --check`, `cargo clippy
--workspace -- -D warnings`, `cargo test -p gpty-ai` (55 passed).

Commits: 17e2bf2

## AGENT-42

**Check the omp negotiate_protocol response before prompting** - `crates/gpty-ai/src/omp.rs`
`OmpProcess::handshake` now binds the `negotiate_protocol` command id, writes the frame through
`write_bounded`, and awaits a `response` with that id inside the same `START_TIMEOUT` deadline
(servicing `extension_ui_request` frames as `wait_for_type` does). `success: true` completes the
handshake; anything else returns `omp protocol negotiation failed: <error>` (default `protocol
version 2 rejected`), so `spawn` runs it through `describe_failure` and the Inspector error carries
the child's sanitized stderr. Previously handshake returned right after the write, and the prompt
loop's response arm only errored on `prompt`/`parse`, so a rejected protocolVersion 2 was swallowed
and surfaced later as an opaque prompt timeout with no stderr. Test
`omp_handshake_rejects_failed_negotiation` in `crates/gpty-ai/src/omp.rs` uses a fake omp that
answers `success:false` and asserts the first prompt errors with the rejection, the stderr line and
not `omp prompt timed out`; all fake-omp test scripts now answer the handshake. Verified with `cargo
fmt --all -- --check`, `cargo clippy --workspace -- -D warnings`, `cargo test -p gpty-ai` (56
passed).

Commits: 25b85b2

## AGENT-43

**Accept BackendKind parse aliases when deserializing sessions** - `crates/gpty-ai/src/types.rs:8`
`BackendKind::parse` accepts the `oh-my-pi` and `pi` aliases, but the derived serde `Deserialize`
only accepts the `snake_case` variant names. This matters because `SessionOpenRequest` is
deserialized from JSON at the `GptyAi::session_open` boundary
(`serde_json::from_str::<SessionOpenRequest>`), and the Inspector's `backend` is persisted
pane/profile state that explicitly may carry those aliases (`BackendChoice` folds them). A saved
profile with `"backend": "oh-my-pi"` or `"pi"` fails to deserialize with `unknown variant`;
`#[serde(default)]` on the field does not help because the value is present but invalid. Add serde
aliases to keep the JSON vocabulary consistent with `BackendKind::parse`. Verified 2026-12-15: Lines
5-12 derive Deserialize with rename_all snake_case and no serde(alias); parse (line 26) accepts
"oh-my-pi"/"pi". A present-but-unknown variant string fails deserialization; #[serde(default)] (line
36) only covers absence. Recipe: Send a session_open JSON with "backend": "oh-my-pi" and observe
serde's "unknown variant" error instead of the Omp backend. Consequence inferred, not reproduced.

## AGENT-44

**Probe PATHEXT for bare omp binaries on Windows** - `crates/gpty-ai/src/binary.rs:34` `which` joins
the bare name onto each `PATH` entry and only accepts an exact `is_file()` match, so on Windows —
where executables carry an extension (`omp.exe`, `omp.bat`, `omp.cmd`, ...) — `which("omp")` can
never resolve anything unless `PATH` contains literal entries spelled `omp`. The project targets
Windows elsewhere (`gpty_core::pty` has `cfg!(windows)` branches), so this PATH fallback silently
reports "omp not found" on that platform when `GPTY_OMP` is unset. Either append the extensions from
`PATHEXT` (plus `.exe` when it is absent) on Windows, or document the limitation on this function.
Verified 2026-12-15: Lines 34-36 join the bare name and require an exact `is_file()` match; no
PATHEXT/extension probing exists anywhere in the shown file, so on Windows an `omp.exe` on PATH is
never matched and line 17 yields None, reporting "omp binary not found". Recipe: On Windows with
GPTY_OMP unset and omp installed only as omp.exe on PATH, resolve_omp_binary() returns None and the
session reports "omp binary not found". Consequence inferred, not reproduced.

## AGENT-45

**Do not emit a second terminal event after a completed turn** - `crates/gpty-ai/src/cli.rs:133`
Re-checking `cancel.is_cancelled()` after `drive_child` returns can emit a second terminal event: if
cancel is set while/just after the adapter's `done` (or `error`) frame is relayed, `drive_child`
exits via its success path and this emits `Cancelled` after `Done`/`Error` (the sink has already
cleared the active run, so the stream is inconsistent). Decide the outcome inside `drive_child`
(e.g. `enum Outcome { Completed, Cancelled }`) and emit `Cancelled` only if no terminal frame was
already relayed. Verified 2026-12-15: Lines 133-138 re-test `cancel.is_cancelled()` after
`drive_child` returns Ok; if cancel lands after a terminal frame was relayed (251) the sink emits
Cancelled following Done/Error, and the run_id guard already cleared `active`. Recipe: Press cancel
at the instant the adapter emits its done frame so drive_child returns Ok after relaying Done, then
observe a Cancelled event emitted for the same turn_id. Consequence inferred, not reproduced.

## AGENT-46

**Use a run-length fence for mock backend captures** - `crates/gpty-ai/src/mock.rs:65` wraps the
untrusted `capture` (line 76) in a fixed three-backtick fence and interpolates
`concept_name`/`source_pane` raw, while `prompt.rs` wraps captures in a fence longer than any
backtick run they contain and collapses metadata to one line; a capture containing its own line of
three backticks closes the block early, and newlines or control characters in the metadata can forge
extra lines, so the remainder renders as Markdown in the Inspector (`AiEvent::Done`/`Delta` feed the
Inspector's Markdown renderer). Reuse `prompt.rs`'s fence/single-line escaping (e.g. make
`capture_fence`/`single_line` `pub(crate)`) instead of hardcoding a three-backtick text fence.
Verified 2026-12-15: line 65 hardcodes a three-backtick fence around untrusted `capture` (line 76)
while `prompt.rs` computes a run-length fence. Recipe: run a mock-backend observation whose captured
terminal output contains a line of three backticks and inspect the Inspector rendering of the
summary. Consequence inferred, not reproduced. Follow-up of closed AGENT-9.

## AGENT-47

**Retry omp prompts only before delta events are streamed** - `crates/gpty-ai/src/omp.rs:112` The
BrokenPipe retry re-runs the whole prompt on a fresh child, but `prompt` can return `Io(BrokenPipe)`
after already streaming `Delta` events for this turn (e.g., the `extension_ui_response` write in
`handle_extension_ui` fails mid-turn). The retry then emits the full answer a second time,
duplicating text in the pane for the same turn. Consider only retrying when no delta has been
emitted, or resetting partial answer state before re-prompting. Verified 2026-12-15: omp.rs:112-122
retries on any !respawned && error.is_child_gone() (BrokenPipe, backend.rs:17); prompt
(omp.rs:297-330) emits Delta events for agent_start/message_update before later frames, and
handle_extension_ui (468-484) can fail its stdin write with BrokenPipe mid-turn, so the whole turn
is re-prompted on a fresh child and the answer streams twice. Recipe: Stub child streams a Delta
then sends an extension_ui_request and closes stdin: prompt retries and emits the answer twice for
the same turn. Consequence inferred, not reproduced.

## AGENT-48

**Retry OMP only when an exiting child closes stdout before answering** - `BackendError::ChildGone`
now covers EOF before any response frame as well as `BrokenPipe`. This closes the observed window
where an exiting child accepts the prompt write, closes stdout before responding, and previously
ended the turn with `omp stdout closed early` instead of receiving one fresh-child retry.
`OmpProcess::prompt` tracks whether any response frame arrived; EOF after that point remains `omp
stdout closed early`, so a partially served prompt is never replayed into another child. The backend
README records the retry boundary.

Verification: the new `omp_session_retries_eof_before_a_response` and
`omp_session_does_not_replay_a_partial_response` regressions pass alongside the original respawn and
closed-pipe tests under four test threads; `cargo test -p gpty-ai` passed 43 tests, `cargo clippy -p
gpty-ai -- -D warnings` and `cargo fmt --all -- --check` passed, and `cargo test --workspace` passed
738 tests (23 suites, two ignored) with default parallelism—the mode that failed the factory's
pre-push gate.

Commits: 9441964
