# Security Policy

This document states what the project defends against, what it deliberately does not, 
and how to report a problem.

Implementation rules for contributors live in [the security rules](docs/content/docs/agents/security.md). This file is the
policy: the (currently limited) threat model, the limits, and the reporting process.

## Supported versions

| Version | Support |
| ------- | --------- |
| > 0.5   | :white_check_mark: Security and correctness fixes |
| < 0.5   | :x: |

Generally, fixes will land on `main` and ship in the immediate next release. There is no plan to 
have maintenance branches and/or backports to older minor versions - if a fix matters to you, 
please upgrade.

That said, if there is an issue with a significant severity and implications, the fix will be 
backported to prior releases as feasible.

## Reporting a vulnerability

**Use GitHub's private vulnerability reporting**: [open a private advisory](https://github.com/godot-pty/gpty/security/advisories/new) (repository **Security** tab → **Report a
vulnerability**). It opens a private advisory thread visible only to the maintainers. Please do not
open a public issue, pull request, or discussion for a suspected vulnerability - that exposes every
user before a fix exists.

Machine-readable discovery: <https://gpty.dev/.well-known/security.txt> (RFC 9116).

If private reporting is unavailable to you, open an issue titled `Security Request` with
**no technical details** and a maintainer will establish a private channel. In this channel,
be prepared to privately share:

- The affected version(s), commit(s), and platform(s);
- What an attacker could potentially control (a file the user opens, a program running inside a pane, 
 a remote response, another local user, etc.);
- A minimal set of reproduction steps, and the impact you believe it has.

### What to expect

This is a single-maintainer project, so these are best-effort targets, definitely not a contract or 
a guarantee:

| Stage | Target |
| ----- | ------ |
| Acknowledgement of the report | ~7 days |
| First assessment (in scope / not, severity, planned fix) | ~30 days |
| Fix for confirmed issues | On the immediate next release |
| Public disclosure | A GitHub security advisory published with the fix |

We credit reporters in the advisory unless you prefer otherwise. If a reported behaviour turns out
to be intentional and documented, we will explain the reasoning in the thread and record it here.

## Threat model

**Trusted: Your own user account.** `gPTY` trusts same-UID processes by design. A process running as
**you** can already read your files, attach to your terminals, and drive the control socket, so "another
program running as me can control the workspace" shouldn't be a vulnerability on its own (please open a 
discussion post if you think otherwise). Setting `GPTY_SECRET` raises the bar for *other users* of the
machine, and on Linux and Windows it also keeps the secret out of reach of code running in your
panes: the GUI and the CLI harden themselves at startup (a non-dumpable process on Linux, a process
DACL without memory access on Windows), so a pane program cannot read `GPTY_SECRET` from their
environment and therefore cannot authenticate to the control socket. That is a credential barrier, not
pane isolation, and it only exists when a secret is set (the default install sets none). The trust
above is for processes *outside* gPTY; code running *inside* a pane is not separated from the control
surface by a permission model yet, which is a known, tracked gap (see "A program in a pane can read and
drive every other pane" under Known limitations).

**Untrusted - must never gain authority:**

- **Terminal output.** Every byte a program prints, including escape sequences, is attacker-controlled
  if any program you run can be induced to print attacker-chosen text.
- **Files.** Saved layouts, profiles, workspaces, concept definitions, markdown, scrollback: files
  can arrive from a repository, a chat message, or a shared dotfiles setup. A file cannot turn that
  into code by naming a resource: pane settings go through a closed per-type allowlist
  (`PaneTypes.settings_schema`), and a data-supplied font path is read as bytes by `TerminalFonts`,
  never through `load()` - a `.tres` with an embedded script runs during `load()`, and Workspace
  Trust does not examine a font. A colour scheme is the same class of input: it is read as capped
  text, parsed by `gpty_core::scheme` under a closed native key set (or a narrow Alacritty, iTerm2,
  Base16 or CSV reader), copied to `user://schemes/` as data, and never loaded as a resource; a
  layout or profile cannot name one.
- **Remote responses.** Release metadata, documentation, anything fetched over the network.
- **Other users** on a shared machine, and any file or socket they could have written.

**In scope:**

- All untrusted data reaching a privileged action: Executing a process, writing a file outside the
  app's own `user://` store, gaining the control socket, or delivering input to a pane the user did
  not target;
- Cross-user attacks on shared hosts: socket squatting, world-writable paths, `PATH`/env manipulation;
- remote content driving a local action;
- A lower-trust pane influencing a higher-trust one (an ordinary shell pane feeding a root shell or
  an SSH session). This is in scope as a goal and has **no per-pane permission model yet**: with the
  default install (no `GPTY_SECRET`) a program in any pane can drive every other pane. Setting a
  secret closes the environment path that used to leak it on Linux and Windows (see Hardening in
  place), so the socket gate becomes real for pane programs - but that is a credential, not a
  boundary, and it is a documented known limitation rather than an unreported bug. Enforcement is on
  the roadmap (see Known limitations);
- Denial of service that locks the GUI thread or grows memory without a bound.

**Out of scope (by design, or accepted):**

- Processes *outside* gPTY that run as the same user controlling it (see above). A process *inside* a
  pane is the in-scope case listed earlier, not this one;
- Spoofable display state: the `gpty_state=<value>` OSC declaration and the heuristic agent-state
  tiers may be set by anything that can print; they are labelled display-only and are never an input
  to a decision. `gpty state` declares the same (display-only) state over the event socket, where the
  per-PTY event capability a pane injects into its children is the gate rather than the output
  stream; it is the declaration path on Windows, where ConPTY consumes the OSC before gpty sees it;
- What happens after a user approves a **Workspace Trust** prompt, activates a downloaded profile,
  or installs a third-party extension. Those prompts exist so the decision is explicit; after
  consent, gPTY runs what the file asks for;
- Unsigned release artifacts and the absence of code signing (see Known limitations);
- Third-party CLIs, editors, agents, and plugins the user runs inside a pane, and the files they
  write;
- A user pasting content into a shell, or running a command they typed.

## What gPTY deliberately does not do

- **No sandboxing.** A pane is a shell running as you, with your permissions. gPTY never claims
  otherwise. The opt-in `scripts/factory` maintainer tool likewise runs auto-approved OMP workers
  as your user, not in a sandbox; keeping pushes in its driver is process separation, not an OS
  security boundary. Hosted OCR sends the selected source diff to the configured provider, so use
  a provider and repository visibility appropriate for that disclosure.
- **No OSC 52 clipboard access.** Terminal escape sequences cannot read or write your clipboard;
  `parser.rs` interprets exactly one OSC sequence (`gpty_state=`) and it changes a badge.
- **No command execution from concept definitions.** A concept is data: a regex trigger, a stop
  condition, and a routing target. It can capture terminal output and hand it to a pane that
  displays it. It cannot write to a PTY. (This capability existed in earlier builds; see
  [CHANGELOG.md](CHANGELOG.md).)
- **No scraping of agent TUIs.** Pane output is presentation, not a structured event source.
  Observability comes only from documented hooks (the OMP event extension) and the control API.
- **Configured "commands" are a program and an argv array, or one explicitly shell-evaluated launch
  line.** A saved tile or profile names a program and an argv array, which reaches the child without
  a shell; it may also name one `launch` line, which is the only shell string in the spawn path and
  is run verbatim through *your* configured shell (`-c`, or `/c` for `cmd.exe`). Nothing in it is
  expanded or templated, there is no profile-global command, and a launch tile always raises the
  Workspace Trust prompt. A saved file cannot supply environment at all: a tile's `shell_env` is
  dropped on restore with a notice, and the environment a pane gets - the inherited one plus your
  own global and per-pane settings - passes through one blocklist before it reaches a child.

## Hardening in place

These are load-bearing guards. Reports that require removing one of them should say so explicitly.

- **Control socket**: per-user path, `0600`, cross-UID peers rejected (fail-closed on Linux and
  macOS), 64 KiB request cap, 8 MiB client response cap, 16 concurrent connections, optional shared secret compared in constant
  time, and `params` must be a JSON object (or absent): a positional/non-object value is answered
  with JSON-RPC `-32602` before it is dispatched or queued, because one reaching the GUI's drain
  raised a call error that aborted the rest of the batch; numeric request fields (`timeout_ms`,
  `paneRead`'s `lines`) must be JSON numbers (int/float) and are answered `-32602` otherwise for
  the same reason (`int()` raises on an Array, Dictionary or null Variant). Clients validate the
  socket path and the GUI binary before trusting either. The MCP server in front of it translates
  a tool call's
  arguments from the ids the tool advertises to the wire names the handler reads, and answers
  `-32602` for an unknown key (naming the nearest valid one) or a value of the wrong JSON type:
  forwarding the object verbatim dropped every name that differed, so a call silently performed a
  different action than the one requested.
- **Pane count**: a window holds at most 96 live panes, counted across every workspace because a
  hidden workspace's pane keeps its PTY, child process and grid. The one ceiling
  (`Workspace.MAX_LIVE_PANES`) is enforced where panes are created, so `new-pane`, `pane-run`, the
  palette, a profile activation and a layout or workspace file all stop at it and say so: a caller
  gets an error naming the limit, the user gets a toast, and a restore creates what fits and reports
  the rest. Measured at 96 panes: about 0.9 GB (GUI 295 MB plus shells 596 MB) and 3.9 s for a full
  restore, still inside a caller's 5 s timeout; before the ceiling a file with 300 tiles restored 300
  shells and left the GUI answering `list-panes` in seconds.
- **Event socket**: separate listener; *submitting* an event requires a per-PTY capability that is
  never reused and is compared in constant time. Reading the fan-out is open to same-UID processes -
  treat the event channel as non-confidential from your own user.
- **Child processes**: `LD_*`/`DYLD_*`, event-channel, pane-marker, and control-credential variables
  are stripped from every child, and startup-evaluation variables (`PROMPT_COMMAND`, `BASH_ENV`,
  `ENV`, `SHELLOPTS`, `PS4`, `ZDOTDIR`, `XONSHRC`, `PERL5OPT`, `PYTHONSTARTUP`, `PYTHONPATH`,
  `PYTHONHOME`, `NODE_OPTIONS`, `OPENSSL_CONF`, `RUBYOPT`, `LESSOPEN`, `GIT_SSH_COMMAND`,
  `GIT_EXTERNAL_DIFF`, `GIT_PAGER`, `GIT_CONFIG_GLOBAL`, `GIT_CONFIG_SYSTEM`, `GIT_CONFIG_COUNT`,
  `GIT_CONFIG_PARAMETERS`, `GIT_CONFIG_KEY_*`, `GIT_CONFIG_VALUE_*`, `PAGER`) are refused from
  configuration. Absolute programs restored from files must be regular files that are not
  group/other-writable, with no group/other-writable directory above the path as named, its
  resolved target, or the directory holding any symlink hop between them (the path is canonicalized
  first and each hop's directory is checked, so a symlink into or out of a writable directory is
  refused; a sticky directory such as `/tmp` is allowed), and must be owned by you or by root -
  or, inside a user namespace that
  leaves host root unmapped (rootless containers, `--userns=keep-id`, Flatpak), by the kernel's
  overflow UID, which is accepted only while that UID is outside the process's own UID map. A bare
  program name is resolved through the `PATH` the child will inherit and then held to that same
  check - terminal tiles, `cli_view`, and the Inspector's CLI adapter command (SEC-69). The same
  owner rule gates the `GPTY_GUI` and `GPTY_OMP` overrides, which name your own paths and so skip the
  parent-directory walk.
- **The GUI's and the CLI's own environment**: both harden themselves at startup
  (`gpty_core::hardening::harden_process`, called from the GDExtension's init and the CLI's `main`).
  A pane's shell is a child of the GUI and runs as you, so without this it can recover `GPTY_SECRET`
  from the parent's environment. On Linux the call clears the dumpable bit (`PR_SET_DUMPABLE 0`), so
  `/proc/<gui pid>/environ` and `/proc/<gui pid>/maps` are root-owned and a pane program gets
  `EACCES` (measured 2026-10-29), while the pane's own `exec`ed shell - and the programs it starts -
  returns to dumpable and stays debuggable. On Windows it installs a process DACL that withholds
  `PROCESS_VM_READ`, `PROCESS_VM_WRITE`, `PROCESS_VM_OPERATION` and `PROCESS_CREATE_THREAD` from the
  user (the rights a memory read or code injection needs) while keeping
  `PROCESS_QUERY_LIMITED_INFORMATION` (the socket's peer check opens a client with it),
  `PROCESS_TERMINATE` (a hung GUI stays endable), `SYNCHRONIZE` and `READ_CONTROL`, in one ACE for
  the process owner. There is no blanket `SYSTEM` ACE: `SYSTEM` holds `SeDebugPrivilege`, and a full
  grant would re-grant everything whenever gPTY itself runs as `SYSTEM` (the owner then matches it).
  A process that *enables* `SeDebugPrivilege` can open any process regardless of its DACL - that is
  an elevated debugger, not a normal pane, and the Windows test and smoke drop the privilege before
  probing. The cost is deliberate: a non-dumpable process on Linux produces no core dump and
  cannot be attached to by a same-user debugger or profiler, and a hardened Windows process cannot
  be opened for memory reads by the same user, so `GPTY_ALLOW_DEBUG=1` opts out for a developer who
  needs one. The Windows DACL is verified by the Windows CI jobs: a dedicated integration test (which
  also reads the installed DACL back and asserts one owner ACE without memory rights) and the
  smoke's `process hardening` step against the GUI and a client. macOS has no mechanism wired up;
  see Known
  limitations.
- **Restored layouts and profiles**: tile types, settings, and grid geometry are validated; a tile
  that starts a different program, passes extra arguments, or carries a `launch` line raises the
  Workspace Trust prompt before it runs, and `profileLoad` over the control socket refuses such a
  profile (a caller cannot answer a
  dialog, so naming the profile is not consent to what the file asks for) - unless the consent memory
  covers it: a pre-seed built-in's name and app version plus the spawn plans (program and argv, a
  launch line, and the workspace directory) recorded with it, a plugin's id and pinned revision plus
  the plans its install review listed, or a user profile whose every untrusted tile's exact
  program+argv at that directory was approved - because the record is proof the user approved that
  content in the GUI. A launch plan is the line itself and never names the shell runner, which is the
  user's own setting rather than the file's. A new
  app version, a new plugin revision, or different tiles under the same name or revision re-prompts.
  Provenance is gPTY's: fields inside a user profile file cannot make it a plugin profile, and the
  legacy built-in claim is stripped on load too. Environment is not a file
  decision: a tile's `shell_env` is dropped on restore with a notice naming what was dropped, and
  per-pane environment is the user's own - `user://pane_env.json`, written only by the pane settings
  UI and keyed by the pane's id, applied at spawn over the user's global environment. A pane's own
  working directory is the same class of state, in `user://pane_cwd.json`: keyed by the pane's id
  *and* a workspace id this build generates (`ws-` plus 12 hex, minted on the first load of a store
  that predates it), written only by the pane settings UI, and deliberately outside the trust plan
  key - like the pane's own environment - because no file can name an entry and a path that has gone
  missing falls back to the workspace's directory, then the user's home, at spawn with one
  warning. The Inspector's
  prompt and its two switches are the same kind of user-owned state, in `user://pane_inspector.json`:
  the settings table refuses them from files, the pane settings UI is the only writer, and the pane
  reads its own record at attach - so a profile cannot aim an Inspector, while a prompt and switches
  the user set survive a restart for the pane that carries that id. Saved commands
  (`user://commands.json`) are that class with no spawn reach at all: the Commands tab is their only
  writer, choosing one types its text into the *active* terminal pane (Enter only when the entry's
  `run` flag is set), no IPC method, CLI verb or plugin can add one, and nothing in a saved command
  is expanded - it is the user's own words for the shell they are looking at.
- **Workspace directories (v0.7.1)**: a workspace's working directory comes from
  `workspaces.json` and is handed to every terminal that workspace starts; an empty or unusable
  value resolves to the user's home (`PaneCwdStore.resolve`), the same directory a pane with no
  override gets. A directory is not
  executable on its own, so a plain shell in a file-supplied directory restores without a prompt
  (asking at every launch would train the user to dismiss the one dialog that matters), and a
  tile, profile or plugin cannot carry a directory of its own - the workspace owns it. A pane may
  point somewhere else through its Pane Settings **Directory**, which is that pane's own user-owned
  record (`PaneCwdStore`, above) and not an input to this gate: the plan key keeps naming the
  workspace directory the file supplied, and the override exists only because the user set it on
  that pane in that workspace. Where the spawn is already untrusted, the directory joins the trust
  decision: an untrusted tile's approval
  is keyed on program + argv + the directory the spawn will actually use, the Workspace Trust dialog
  names that directory, and changing a workspace's directory through the folder picker re-asks when
  the workspace holds an untrusted tile, cancelling the change otherwise. Editing a workspace file to
  point an approved program at another directory therefore re-prompts instead of restoring silently.
  The accepted exposure is the plain-shell case: a crafted or synced `workspaces.json` can start an
  ordinary shell in a directory the user did not choose, which matters only through a program that
  later trusts its working directory (a tool reading repository instructions, `git` running hooks).
  Reaching it needs the ability to write the user's `workspaces.json` or to have a copy synced to
  this machine - that is same-UID file access, which gPTY trusts by design (see the threat model),
  and a program already running in a pane could write the file itself.
- **Concepts**: the standard Rust `regex` crate only (no backtracking engine), bounded counts and
  lengths, a 16 KiB line cap before matching, and 4 MiB capture buffers.
- **Terminal parsing**: a program's output is untrusted, and `vte` keeps an OSC string's payload in
  a `Vec` that grows until the string terminates (its 1 KiB cap exists only in the `no_std` build),
  so one `EscapeStringGuard` (`crates/gpty-core/src/escstring.rs`) sits in front of *both* parsers -
  the terminal grid and the plain-text line parser - and closes a string that passes 64 KiB with a
  BEL. Measured 2026-10-30: `ESC ] 0 ;` followed by 256 MiB of payload held the grid flat at 6.2 MB,
  where it reached 267 MB before the guard. DCS, APC, PM and SOS payloads are read and discarded by
  `alacritty_terminal` and are not counted; the bound test feeds all five kinds, so a dependency
  that starts buffering one of them fails the test instead of growing. The guard is also the
  parser's panic boundary: `vte` 0.15.0's `parse_legacy_color` shifts without a bound on a `#`
  colour spec with a channel longer than 15 hex digits (alacritty/vte#178, unfixed upstream), so
  the guard rewrites an oversize legacy colour (OSC 4/10-12) to `#0` before `vte` sees it
  (matching parameters after the C0 bytes `vte` ignores, so NULs cannot hide one, and keeping
  its pending ESC across the bytes `vte` leaves in Escape state, so `ESC C0* ]` cannot hide
  the introducer either), and
  `feed_parser` catches any remaining panic inside `Processor::advance` and resets the parser - a
  parser bug cannot poison the pane grid's lock. On Windows the guard cannot
  see a pane's OSC: ConPTY's host parses the child's output before gPTY does and buffers an
  unterminated string itself (measured 2026-10-30 - a 92 KiB unterminated flood from a pane produced
  zero bytes at the grid, and the smoke now says so instead of asserting a bound it cannot reach),
  so there the guard is unit-tested coverage while the claim above is conhost's to keep.
- **Markdown**: rendered from Markdown to escaped BBCode - never raw HTML or unescaped tags; links
  are scheme-checked and opened only after an explicit confirmation.

- **Media decoding**: the media backend links a pinned FFmpeg (LGPLv3, dynamically linked) built
  with `--disable-everything --disable-network`, so only the containers and codecs in
  `crates/gpty-media/components.txt` exist in the shipped libraries. A media path must be an absolute
  local **regular file**; on Windows a UNC, device or verbatim namespace (`\\host\share`, `\\.\...`,
  `\\?\...`, either separator) is refused before any filesystem call, because an SMB connect or
  device open has no deadline. The bytes FFmpeg reads come from a descriptor this process opened:
  `O_NONBLOCK | O_NOFOLLOW`, verified with `fstat`, and handed over through a custom AVIO context, so
  FFmpeg never opens the path itself. A name swapped for a FIFO or device between the check and the
  open therefore cannot block the session - a blocked `open(2)` cannot be interrupted - and cannot
  redirect what is played. The demuxer's alias
  list is checked after opening, and the selected stream's codec id is checked against the same
  list before a decoder runs. Caps: 16 streams, 4096 px per side, 34 MiB per decoded frame, 8 audio
  channels, bounded queues, a 10 s open/probe budget and a 2 s close budget (`CLOSE_TIMEOUT_MS`). The size caps are re-checked on the
  *decoded* frame, not only on the probe - a frame wider or taller than 4096 px, or carrying more
  than 8 channels, is refused - and a resampled audio frame is bounded at one second per channel
  (`MAX_AUDIO_FRAME_SAMPLES`) *before* allocation, because a file claiming a tiny sample rate
  otherwise amplifies a 4 KiB packet into hundreds of megabytes. Decode runs on its own thread; a
  panic there fails the session instead of leaving it on "opening". The close budget is what
  keeps that thread from holding the GUI: a worker inside a decoder call cannot see the stop flag,
  so past the budget it is detached rather than joined (a pane close, and the window quit that
  drops every session). Nothing frees FFmpeg contexts under a running decoder - the abandoned
  thread frees its own if the call returns, and it is the one cost if it does not, ending with
  the process. No hardware decoder and no
  network protocol is compiled in.
- **Vault verbs answer only inside a registered root (v0.7.1)**: `vaultSearch`, `vaultRead` and
  `vaultWeight` take a `vault_path` from the caller, so without a list the control socket's
  knowledge base would be a file-read primitive over any directory a client names. They answer only
  for a root in the user's own `user://vaults.json`, written solely by the pane settings UI - a
  layout, profile, plugin or IPC call cannot add one, and neither can a Wiki pane merely being
  pointed at a directory. The shipped knowledge base is the exception, because it comes from gPTY's
  own bundle and a Wiki pane registers it itself. A refusal is `-32000` with
  `data.code = "not_registered"`. The same list gates `vaultWeight` before it writes the user's
  `link_weights.json`: an unregistered root could otherwise fill that store and, at its vault cap,
  evict the user's own entries. The native handlers read an in-process mirror of the list, and a GUT
  test asserts the mirror and the store agree.
- **Vault and Kanban writes share file containment**: `gpty_core::file` is the single canonical-containment,
  exclusive-create, strict-read, and atomic-replacement boundary for vault notes, Kanban boards, and
  Markdown detail sections. A board writer receives a bounded `LoadedBoard`, so its canonical root
  identity and inherited policy cannot be substituted by caller-supplied metadata. Board/index
  `read_only` is inherited; independent `detail_edit` policy only becomes more restrictive. Reads and
  writes require contained regular files and a matching modification stamp; replacement uses one
  hidden sibling temporary, preserves the existing file mode, rechecks the stamp, and renames once.
  Board files cap at 16 MiB; detail parents cap at 64 MiB and selected sections at 2 MiB. These are
  file-containment and loss-prevention guards, not an OS sandbox or a multi-file transaction.
- **Agent backends are bounded readers (v0.7.1)**: both process backends (`omp`, `cli`) read their
  child's stdout through one bounded line reader (`gpty_ai::frame`), so a backend that streams bytes
  without a newline cannot grow the GUI for the turn timeout, and a single OMP answer is capped at
  8 MiB before it is assembled. Backends are user-chosen programs with the user's own authority, so
  this is a memory bound, not a trust boundary. The prompt reaches the child on stdin (never argv),
  and the child's environment is stripped of `GPTY_SECRET`, `GPTY_SOCKET`, the event capability and
  the pane markers.

## Secrets and credentials

- **Nothing secret is required to build or run gPTY from source.** The app's own configuration lives under the Godot user directory; `.env`/`.env.*`, private keys, keystores and common credential files are gitignored as a precaution against a developer's local shell environment.
- **Commits are scanned locally and in CI.** `scripts/check-secrets` refuses high-confidence credential formats in the git index and runs in `ci-check --fast`, in the full gate and in the docs-class branch (so a docs push cannot pass locally and fail the remote scan); the pre-commit hook runs it when `scripts/install-hooks` has been run. `.github/workflows/secret-scan.yml` runs gitleaks over the full history on every push, every pull request and weekly. GitHub's native secret scanning and push protection are also enabled.
- **A committed secret is rotated, not just deleted.** Revoke or rotate the credential first, then remove it from the current tree; a secret that was live is treated as disclosed even if history is rewritten. Open a private advisory when the exposure reaches a release artifact.
- **Release and CI credentials are short-lived or repository-scoped.** GitHub Actions uses its own token and OIDC attestations. A publishing token that predates this policy is tracked by the crates.io trusted-publishing row in the v0.9.3 roadmap and is rotated until that migration lands.
- **The `gpty-bot` app private key is a local credential.** It is stored outside the repository (mode 0600) and rotated from the app settings; it is never committed.

## Known limitations

Each is either accepted for the current scope or tracked as a roadmap item.

- **Media decoding is in-process C code.** FFmpeg is a large memory-unsafe decoder stack and is a
  deliberate exception to the memory-safety preference the rest of the untrusted-input path follows.
  The minimal build and the allowlists reduce the surface; they are not a sandbox. A decoder bug
  would be a same-process memory-safety bug, and media files should be treated as untrusted input.
- **Peer verification by platform.** The control socket checks that the connecting process runs as
  the same user, and fails closed on a lookup error, on Linux and Android (`SO_PEERCRED`), macOS and
  the BSDs (`getpeereid`), illumos and Solaris (`getpeerucred`), and Windows (the client process id
  the pipe reports, then its token's user SID compared with gPTY's own). Windows named pipes also
  reject remote clients and carry a default ACL for the creating user, SYSTEM and Administrators,
  but that ACL is inherited rather than verified - the explicit check is what makes it a gate.
  Remaining Unix targets (AIX, Haiku, QNX) have no peer-credential API wired up and still fail
  *open*, so file permissions are the only gate there. Windows environment keys are
  case-insensitive (and the PTY layer normalises them), so the env blocklist matches every entry
  except the Unix-only dynamic loaders (`LD_*`, `DYLD_*`) case-insensitively there (SEC-65,
  SEC-71), covering the `GPTY_*` credential/marker namespace and the startup-evaluation names. On
  Windows the check is compile-verified locally and
  exercised by the `windows` CI job (a same-user client must be accepted); the rejection case
  needs a second user account and is not covered.
- **Shared-`/tmp` fallback.** The control socket's directory is chosen in order: `$XDG_RUNTIME_DIR`,
  `/run/user/<uid>` (Linux) or `$TMPDIR` (macOS), then a private state directory of your own
  (`$XDG_STATE_HOME/gpty` or `$HOME/.local/state/gpty`, created 0700), and only then
  `/tmp/gpty-<uid>.sock`. That last path is predictable in a world-writable directory: socket
  ownership and mode are validated before use, and an absent path is only accepted when its
  containing directory is owned by you and not writable by group or others (a `0755` user-owned
  directory is accepted; world/group-writable and sticky `/tmp` are not), so a missing `/tmp` socket
  is refused rather than auto-spawned there (closing the window where another user could bind the
  name between validation and connect). Another user can still pre-create the path and deny
  service. It is reached only when no private directory exists or can be created.
- **A program in a pane can read and drive every other pane.** Every pane's shell is a child of the
  GUI and runs as you, so it passes the control socket's one gate (same user). The PTY layer strips
  `GPTY_SOCKET` and `GPTY_SECRET` from a pane's environment, but the default socket path is derived
  from `XDG_RUNTIME_DIR`, which is inherited, so the `gpty` CLI inside a pane finds the socket anyway.
  The secret closes that path on Linux and Windows: the GUI and the CLI harden themselves at
  startup, so on Linux a pane program's read of `/proc/<pid>/environ` fails with `EACCES` (measured
  2026-10-29; see Hardening in place), and on Windows the process DACL refuses the `PROCESS_VM_READ`
  a memory read needs, so with a secret set on the GUI the program cannot authenticate and is
  refused. That barrier is narrow: the default install sets no secret; on macOS the environment is
  readable by same-user processes through `KERN_PROCARGS2` (`ps -E`, `pgrep`); on both Linux and
  Windows the marking lands a moment after `exec`, so a process polling the platform's access check
  while a client starts can still catch that client's secret (the GUI outlives that window, and its
  panes do not exist while it opens); and an rc file that exports `GPTY_SECRET` puts it back into
  every pane's own shell, because
  the PTY strip happens before that shell starts. The reach is the whole control surface - `inject`, `pane-run`,
  `broadcast`, `new-pane`, `kill-pane`, `pane-read` and `pane-set` - so another pane's input *and* its output, and
  the settings that decide what it shows or, at its next restart, what it runs. `pane-set` cannot touch the
  user-owned stores (per-pane env, the Inspector's aim, the vault root registry) or a pane's identity: those keys
  are refused over the socket, so the reach is the pane's own configuration, not the user's consent records. Any
  process that can run in a pane (an install script, a `curl | sh`, a compromised dependency, an agent
  following an injected prompt) can type into your other panes, including a root shell or an SSH
  session, and read what they print. gPTY does not separate panes from each other and makes no such
  claim today. Workspaces do not help: all of a window's workspaces share one control socket, and
  every pane in every workspace is addressable by its id, which is matched across all of them. A
  label that two workspaces share (`T1`) is refused with an error naming every candidate rather than
  guessed from the active workspace, so an accidentally misdirected command fails loudly - that is a
  correctness rule, not a boundary, since any process can read `list-panes`' ids or guess them.
  Until enforcement lands, keep untrusted code and root shells or authenticated sessions apart by
  running one of them outside gPTY: without a secret set, the control surface is open to every program
  you run. A secret is not the fix either - it locks out the agents running in panes. The control
  surface is the intended agent workflow (an agent in a pane calling `gpty inject` or `gpty mcp`), so
  the planned fix is a per-pane permission the user grants, not removing the surface.
  Even then it will be a speed bump against opportunistic scripts and injected agents, not a boundary
  against a determined local attacker. Real isolation from code you do not trust has to come from the
  operating system - run it as another user, in a container or VM, or under a sandbox such as
  bubblewrap, away from the terminal that holds your root and SSH sessions. gPTY may one day offer an
  opt-in isolated pane (a shell started where the control socket is not visible); that is an idea, not
  a plan or a promise, and it would not change the "No sandboxing" statement above until it exists.
  A *sensitive workspace* flag is planned (see the roadmap) with one fixed rule: the panes of a workspace
  the user marks sensitive are not reachable over the control socket by any client - pane or outside, with
  no exception - and are not written to the history store. It is not implemented yet, so today no
  workspace has this property.
  Tracked in [ROADMAP.md](ROADMAP.md).
- **A pane inherits your environment.** The PTY layer snapshots the GUI process's environment and
  strips only the `GPTY_*` keys, so everything else reaches every pane: `SSH_AUTH_SOCK`, cloud
  credential pointers, proxy variables, `DISPLAY`. Launch gPTY from a shell that holds credentials
  you would not hand to a pane (or from inside a pane, or over SSH) and those panes inherit them.
  The same applies to the GUI the CLI auto-spawns: it is a child of the CLI and inherits *its*
  environment, so a `gpty` run from a credential-holding shell hands that context to every pane
  opened afterwards. On top of that inherited environment a pane gets your global `shell_env`
  overlaid by the pane's own entry from the user-owned `pane_env.json` store; saved files cannot
  supply environment. This is the user's own context, not a file's - but it bounds what any
  per-pane environment model can claim, and it is why environment is treated as authority rather
  than configuration.
- **Scrollback is plaintext** in `user://`. The store, its WAL siblings and the JSON stores beside
  it are created owner-only (0600) rather than with your umask, a store written by an older build is
  repaired to that mode when it is next read, and the directory that holds them is kept at 0700 -
  but the content is not encrypted: anything printed in a pane - tokens included - is stored on
  disk the same way a shell history file would be.
- **The renderer startup file is two lines.** Choosing a renderer under Settings -> Performance
  writes `user://override.cfg` with the same atomic owner-only grammar as every other store, and
  the file is removed again when you choose the shipped default, so an untouched install pins
  nothing. The engine reads it at start-up, before the app's own checks run - which is why it can
  only ever name the rendering method, is always written whole-or-not-at-all, and is never written
  by a background fold-save.
- **Logs do not carry program text by default.** gPTY ships with Godot's file logging off
  (`project.godot` leaves `debug/file_logging` unset). The log calls that do run name ids, paths,
  counts and error discriminants; pane output, a captured buffer, injected or pasted text, an
  environment value and an agent backend's stderr are `debug`-level, stripped of terminal control
  sequences and bounded, because those programs can print a prompt or a credential in an error. If
  you opt into file logging (`--log-file`), a log directory inside the user directory is repaired to
  0700 and its files to 0600 at the next launch; a path you choose elsewhere is yours to protect.
  The rule is stated in AGENTS.md and enforced for Rust log calls by `scripts/check-log-hygiene` in
  CI, so a new call that formats program text fails the build rather than leaking at runtime.
- **The update check is notify-only.** It fetches release metadata over TLS and shows a toast; it
  never downloads or executes anything, and the response is treated as display data.
- **Release artifacts are not code-signed, but carry build provenance.** There is no Authenticode or
  notarization. Each release publishes a `SHA256SUMS` listing every asset, and every asset is attested
  with GitHub's build-provenance attestation (SLSA v1), signed by the release workflow's OIDC identity -
  verify with `gh attestation verify <asset> --repo godot-pty/gpty`. That binds a download to the
  workflow, commit and runner that produced it; checksums without the attestation only catch corruption
  in transit. Verify the source or build locally if provenance is not enough for you. The release workflow also requires a signed annotated tag reachable from `main`, checks the crate and `server.json` versions against the tag, and runs its write/OIDC `publish` job only on staged artifacts after the `release` environment's required reviewer approves; no project code runs in that job.
- **Resource bounds are per-path, not global.** A program that floods a pane can still make that
  pane expensive: the output queue is bounded per pane (256 × 4 KiB, enforced by blocking the
  reader, so the child waits on the PTY buffer rather than the process growing - v0.5.4), and the
  render loop repaints less often when a pane's own grid work exceeds its per-frame budget instead
  of spending every frame on it (v0.5.3), and scrollback is committed by a per-pane writer thread
  whose pending queue is bounded by the store's retention window (v0.5.4) instead of one blocking
  insert per line under the grid lock. Concept matching still costs lines × enabled concepts per
  burst, which remains an open DoS item in [ROADMAP.md](ROADMAP.md).
- **Parallel test runs are wall-clock sensitive.** The Inspector backend tests spawn real child
  processes and wait on them; the budgets are generous enough for a loaded parallel CI run, but a
  machine that is oversubscribed far beyond CI's shape can still time a turn out.

## Safe harbor

We will not pursue or support legal action against researcher(s) who, in good faith:

- Test against their own installation and their own data;
- Avoid accessing, modifying, or exfiltrating data that is not theirs;
- Report a discovered issue privately and give us a reasonable window to fix it before disclosing;
- Do not degrade the service for anyone else.

Security research that follows this policy is welcome. Please contribute via Issues and Discussions.
