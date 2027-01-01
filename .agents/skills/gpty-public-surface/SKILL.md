---
name: gpty-public-surface
description: "Add or change a gPTY control-surface verb or GDExtension method: route choice and registration lists, dispatch deadlines, GDScript handler and params validation, CLI subcommand plus the exhaustive may_autospawn choice, MCP auto-generation and its name gate, marshal rules, and the contract tests. Use when adding an IPC method, CLI command, MCP tool, or GDExtension export."
---

# gpty public surface

> **When NOT to load:** Purely internal Rust/GDScript helpers that do not cross `gdext` `#[func]` exports, `gpty-ipc`, CLI subcommands, or MCP tools.

Two surfaces, one shape: a list in one language that must agree with a list in another. `skill://gpty-add-pane-type` is the pane-registry checklist; this is control-surface verbs and GDExtension methods. A mistake here is never a compile error — it is a method that answers "not found" to whichever caller finds it first, or a `#[func]` whose GDScript call succeeds while the Rust body never runs.

## A. Control surface: choose the route first

| Route | When | Where |
|---|---|---|
| Local Rust handler | needs no workspace state and no GDScript | `ipc.rs` `server.register(…)` — only `version` and `shutdown` |
| Native Rust handler | data that is not workspace state, and blocking work | `vault_ipc.rs` + `server.register` — the vault walk and SQLite run on the blocking pool so a query cannot stall the poll frame |
| GDScript | anything reading or mutating workspace state | add the name to `gdscript_methods` in `ipc.rs`, handle it in `ipc_handlers.gd` `handle(ws, method, params)` |

`crates/gpty-gdext/README.md` states the rule: new pane-API methods go in **both** the registration list and the handler module, unless they are directory-scoped like the vault pair.

## B. Dispatch mechanics (the parts that bite)

- **Deadline.** `fallback_timeout()` in `ipc.rs` maps `paneWait` → `PANE_WAIT_TIMEOUT`, `pluginInstall` → `PLUGIN_REVIEW_TIMEOUT`, everything else → `GDS_RESPONSE_TIMEOUT` (an answer from the poll loop, in ms). A deferred-answer method needs an arm there **and** in `dispatch_timeout()` — the server-side backstop is derived from the same pair.
- **Deferred answers live in the drain loop**, not the handler: `paneWait` registers a pending wait and `pluginInstall` opens the review dialog *before* dispatch, then a per-frame poll answers. A method that cannot answer in the same frame belongs there.
- **A pane-creating answer is held, not immediate.** `dispatch_request` hands an answer that carries a `pane_id` to `WorkspaceIpcBridge.hold_pane_answer` — which answers it when that pane reports its start (or after a 5 s guard) — **only for the methods that create the pane they name** (`newPane`, `paneRun`, matched by name in that branch). A new verb that creates a pane must add itself to that list; one that answers for an existing pane (`paneSet` is the model) must not, or a restored-but-never-shown terminal turns its settings answer into "Pane 'X' never started". A spawn that failed answers an error naming the program with the tile closed. The pane type owns the report: `child_started`/`child_start_failed` when it starts asynchronously, `start_error()` when it starts in `_ready`.
- **Params.** The Rust edge refuses a `params` that is not a JSON object with `-32602`; `WorkspaceIpcHandlers.request_params()` is the second layer because a GDScript call error on a mistyped value aborts the entire drain loop — every queued request then goes unanswered and each caller waits out its timeout. One bad value must cost one error response, never the batch. Numeric fields from the request (`paneWait`'s and the envelope's `timeout_ms`, `paneRead`'s `lines`) go through `WorkspaceIpcHandlers.number_param()` (int/float only, `-32602` otherwise) before `clampi`: `int()` raises on an Array, Dictionary or null and would abort the same loop.
- **Tool arguments.** For an MCP tool, `commands/wire.rs::wire_params` sits in front of the socket: it derives each argument's JSON shape from its clap definition (an `Append` list, a boolean flag, an integer value-parser), renames the ids whose wire key differs through `RENAMES`, and refuses an unknown key (naming the nearest valid one), a wrong JSON type, a value outside clap's possible-values enum (naming the allowed values), or a contradictory pair with `-32602`. An argument whose wire shape is not the one clap can express gets a key-scoped step beside that coercion: `settings_argument` turns `pane-set`/`new-pane`'s `KEY=VALUE` list (or an object already in the wire shape) into the settings object the handler reads, through the same `settings_args::object_from` the CLI uses. Forgetting it is not a compile error: the handler looks up its own key, finds nothing, and the call succeeds with the default. Two things bite on top of it: `wire.rs`'s test module keeps a **`sample()` table with one valid call per tool** (`no sample arguments for tool '<name>'` is how a new verb fails), and `wire_keys_are_the_keys_the_handlers_read` finds a handler's keys by scanning for `params.get("…")` - a body that tests presence with `params.has("k")` or indexes `params["k"]` reads as not reading the key. Write the arm with `params.get("k", null)` and add the sample row.
- **Errors** return `{"error": {"code", "message"}}`; the drain loop turns that into JSON-RPC `success=false`. Use `WorkspaceIpcHandlers.bad_param` for `-32602` (a value the request named and the handler cannot accept: missing, unknown, the wrong JSON type, over a cap) and `refused` for `-32000` (a well-formed request naming app state it cannot satisfy: unknown/gone/ambiguous pane, full grid, a pane that cannot start, an unapproved profile). `error()` takes no default code; `test_ipc_dispatch_contract.gd::test_every_refusal_arm_answers_the_code_its_kind_owns` holds every arm to the rule.
- **Results** are JSON-serialized by the loop; return a plain Dictionary/Array, not a pre-serialized string, unless the caller expects one.

## C. CLI subcommand

1. `main.rs` — an `enum Commands` variant with clap attributes.
2. `commands/mod.rs` — a dispatch arm calling `commands/<name>::run(client, …, json).await`.
3. `commands/<name>.rs` — build `serde_json::json!({…})` and call `super::call_and_format(client, "<camelCase method>", params, json)`.
4. **`may_autospawn()` in `main.rs` is exhaustive on purpose: a new subcommand must choose a side.** `true` only for commands a *fresh* GUI can satisfy (`new-pane`, `profile load`); everything else answers `daemon::NO_GUI_HINT`. Choosing wrong either opens a window that then fails the command, or refuses one a fresh GUI could have served.
5. The runtime is current-thread: no `spawn_blocking`, no `tokio::process`. Do not add a command that assumes workers.

## D. MCP comes for free — and that is the trap

- `commands/schema.rs` derives the tool list from clap: `get_about()` becomes the tool description, each arg's `get_help()` its parameter description; nested subcommands are flattened with prefixes and `mcp`/`schema` are excluded. There is no second list to edit.
- `tools/call` validates the name against `schema::mcp_tool_names()` before the kebab→camel mapping (`mcp.rs`). That gate is the only thing between a client and any method name it can spell — never widen or remove it.
- **Refusal is not a JSON-RPC error.** A tool call the handler refuses is a *successful* `tools/call` response: `isError: true`, the handler's own sentence in the text content, and its code in `structuredContent`. JSON-RPC errors are reserved for a malformed call (the argument translation's `-32602`, an unknown tool or method) and a dead endpoint. Refusals travel flat end to end: the GUI's drain loop answers the handler's `{code, message}` error object itself, and the Rust edge builds the JSON-RPC error from it, so a CLI or MCP caller reads the sentence instead of a stringified envelope.
- Update the docs that name the verb: `crates/gpty-cli/skills/gpty/SKILL.md` (printed by `gpty --skill`; `include_str!` from inside the crate, so it ships or it does not), `crates/gpty-cli/README.md`, a wiki page, and a changelog row.
- **A rename is a wider sweep than an addition, and three of its surfaces fail only in a gate, not at compile time.** `docs/data/capabilities/<AREA>.json` records an `id` and an `evidence` path that `scripts/check-capabilities` holds to the tree, so renaming a method's file reddens `ci-check` at the catalogue after clippy and docs already passed (`layout-save` cited `commands/layout.rs`). `scripts/smoke_pane_api.py` and `scripts/record-demo` invoke the CLI by literal subcommand (`smoke.cli("profile", "load", …)`), and the list result's payload key travels with the method: `layoutList` answered `{layouts}`, the renamed `profileList` answers `{profiles}`, and a key changed on one side breaks the CLI, the live smoke and `test_ipc_dispatch_contract.gd` together. `grep` the old spelling across `docs/data`, `scripts/` and `godot/` before reading the gate, and move the payload key and every reader in the same commit.

## E. GDExtension method

- Put the `#[func]` in the facet that owns the data: `grid_api.rs`, `history_api.rs`, `vault_api.rs`, `store_api.rs`, `capture_api.rs`, `bridge_api.rs`, `media_api.rs`, or `lib.rs` — inside `#[godot_api]`, primary or `#[godot_api(secondary)]`. `check-ffi-surface` attributes each `#[func]` to the class named by its enclosing impl header and reports any `#[func]` outside a block.
- **Input marshalling**: only `GString`, `bool` and `i64` are reliable `#[func]` inputs. `Array<Variant>`, `Dictionary` and bare `Variant` silently fail — the GDScript call succeeds and the Rust body never runs. Complex input goes in as one JSON `GString`; collections go out as packed arrays, never per-cell dictionaries (`get_grid_updates_packed` is the model).
- GDScript must pass **untyped** `Array`: a typed `Array[Dictionary]` is rejected at runtime ("expected array of type Untyped").
- After adding a method or changing a signature: `cargo build -p gpty-gdext` and fully restart Godot — the editor keeps the old library mapped. See `docs/content/docs/agents/pitfalls-rust.md` for Godot 4.7+ `gdext` ABI (`Object.is_class(StringName)`) and `WorkerThreadPool` rules.
- Update `crates/gpty-gdext/README.md`'s surface table. `check-ffi-surface` also reads the README and `///`/`//!` comments: a backticked `name(...)` that is not a real export fails the gate.
- A **new class** (not a facet method) gets its own file, a `mod <file>;` in `lib.rs`, and a `ClassDB.instantiate` guard with a stale-extension status path in GDScript.

## F. Tests that catch what you missed

| Test | What it reads |
|---|---|
| `cargo test -p gpty` | the contract tests parse the real `ipc.rs` registrations, the `ipc_handlers.gd` `handle` arms, the `method ==` intercepts in its `dispatch_request`, and every `client.call` literal, assert agreement with the advertised MCP tool names, and (`wire.rs`) check every translated argument key against the keys its handler reads |
| `test_ipc_dispatch_contract.gd` | drives `WorkspaceIpcHandlers.handle` against a real `Workspace` — one instance per script, because each schedules a deferred concept push that must land while it is alive |
| `python3 scripts/smoke_pane_api.py` | the only test crossing CLI validation → Rust params → GUI registry on a real socket |
| `./scripts/check-ffi-surface` | `#[func]` exports against every GDScript call site, plus the crate's own prose |

## G. Gate

`./scripts/ci-check`. While iterating: `cargo build -p gpty-gdext` before any GUI/GUT run, and `godot --headless --path godot --import` after a new `class_name`.

## Maintenance

- The names here are the contract, not the locations: `gdscript_methods`, `fallback_timeout()`, `dispatch_timeout()`, `may_autospawn()`, `mcp_tool_names()`, `request_params()`, `call_and_format`. If one moved, re-locate it and keep the rule it encodes — the two lists must agree, and disagreement is runtime-only.
- The contract test catches drift only once the change is complete: it cannot invent a handler that was never written. Treat the checklist as the work and the test as the proof.
- If a new surface appears (another client, a socket protocol), add its registration list to the route table before writing any handler.
