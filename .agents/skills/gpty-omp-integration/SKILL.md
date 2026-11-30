---
name: gpty-omp-integration
description: "Using gpty terminal workspace from Oh My Pi — spawn terminals, inject commands, manage panes via MCP"
---

# gpty OMP Integration

gpty is a multi-PTY terminal emulator with a tiling grid GUI. It exposes a full MCP server for AI agents to spawn, manage, and inject commands into terminal panes.

## Setup

1. Ensure `gpty` is in your PATH (build with `cargo build -p gpty-cli`, install from [releases](https://github.com/godot-pty/gpty/releases) through `scripts/install-cli <bundle-or-tarball>`, or `cargo install gpty`). Check it with `scripts/install-cli --check`; a dangling or stale `gpty` on PATH is what makes OMP report `Executable not found in $PATH: "gpty"`.
2. The MCP config is shipped as `mcp.json` in the gpty repo root — OMP discovers it automatically or place it at `.omp/mcp.json`

## Available Tools

| Tool | Description |
|---|---|
| `new-pane` | Spawn a new pane (any type in the table below), with split direction, shell command, and title |
| `list-panes` | List all active panes with IDs, types, and labels |
| `kill-pane` | Close a pane by ID. Use `"active"` for the focused pane |
| `focus-pane` | Focus a specific pane by ID |
| `inject` | Send text to a terminal pane's PTY (trailing newline added) |
| `pane-read` | Read a pane's output - screen plus scrollback |
| `pane-status` | Agent state for one pane, or for every pane when the pane is omitted |
| `pane-run` | Run a command in a new terminal pane, executed through the configured shell |
| `pane-wait` | Wait for a pane's output to match a regex pattern |
| `broadcast` | Inject text into every tagged terminal pane |
| `profile-save` | Save the current workspace as a named profile |
| `profile-load` | Activate a saved profile by name |
| `profile-list` | List all saved profile names |
| `daemon-start` | Start the gpty GUI daemon if not running |
| `daemon-stop` | Stop the running gpty GUI |
| `daemon-status` | Check if the GUI daemon is running |
| `concept-list` | List every concept with its enabled/disabled status |
| `concept-toggle` | Enable or disable a concept by name |
| `vault-search` | Search a vault's notes by text (indexes changed notes first) |
| `vault-read` | Read one note from a vault |
| `vault-weight` | Declare, or clear, a display weight for one vault link |
| `version` | Print version info |

## Usage Patterns

### Spawn a terminal and run a command

```json
{"method": "tools/call", "params": {"name": "new-pane", "arguments": {"pane_type": "terminal", "command": "cargo build", "split": "right"}}}
```

### Monitor a pane while working

```json
// List panes to find the target
{"method": "tools/call", "params": {"name": "list-panes", "arguments": {}}}

// Inject a command into pane T2
{"method": "tools/call", "params": {"name": "inject", "arguments": {"pane_id": "T2", "text": "echo hello"}}}
```

### Save and activate profiles

```json
// Save the current workspace as a profile
{"method": "tools/call", "params": {"name": "profile-save", "arguments": {"name": "debug-session"}}}

// Activate it later
{"method": "tools/call", "params": {"name": "profile-load", "arguments": {"name": "debug-session"}}}
```

### Lifecycle management

The CLI auto-spawns the GUI via daemon mode. If you need explicit control:

```bash
gpty daemon status   # check if GUI is running
gpty daemon start    # start the GUI
gpty daemon stop     # stop the GUI
```

### Multi-stream output — thinking vs. response

Spawn dedicated display panes running `cat`. The `inject` tool sends text as stdin — a `bash` shell would execute it, but `cat` just echoes:

```bash
# Create display panes
gpty new-pane -t terminal --title "Thinking" --command "cat" --split right
gpty new-pane -t terminal --title "Response" --command "cat" --split bottom

# Inject display text (appears in pane, NOT executed)
gpty inject T2 -t "Analyzing the codebase..."
gpty inject T3 -t "Here is the fix: change line 42..."
```

**Why `cat`?** `inject` writes to the pane's PTY stdin. A `bash` shell interprets it as a command. `cat` just prints it. Each `inject` call produces one newline-terminated line.

**Typical OMP session layout:**

| Pane | Shell | Purpose |
|---|---|---|
| T1 | `bash` | User interaction — NEVER inject into this |
| Thinking | `cat` | OMP's stream-of-consciousness reasoning |
| Response | `cat` | OMP's final deliverable text |

**Requires OMP harness support for multi-stream output** — the harness must route thinking text to one MCP tool (`inject` with thinking pane ID) and response text to another (`inject` with response pane ID). gpty provides the pipes; OMP decides where to point them.

**Built-in alternative for thinking:** a `reasoning` pane attached to a terminal (its `source_attachment_id` naming that terminal) already shows that terminal's OMP thinking - the `@gpty/omp-events` extension forwards coalesced `thinking_delta` over `gpty-events.sock`. No `cat` pane and no harness routing are needed for the thinking stream; the `cat` pattern is for arbitrary text that no pane type reads.

## Pane Types

| Type | Description |
|---|---|
| `terminal` | PTY-backed shell session |
| `code_viewer` | Read-only CodeEdit display - receives concept captures |
| `file_tree` | Directory listing via DirAccess |
| `inspector` | Private, tool-free Q&A against a model backend - receives concept captures |
| `reasoning` | Passive projection of one terminal's OMP thinking, picked by `source_attachment_id` |
| `cli_view` | A configured argv command's stdout streamed into a pane |
| `wiki` | Vault browser and Markdown note editor |
| `media` | Local audio/video playback through the pinned FFmpeg backend |

## Notes

- All `pane_id` values are labels like `T1`, `T2`, `C1`, etc. Use `"active"` for the currently focused pane.
- The `inject` tool appends a trailing newline automatically.
- The daemon auto-spawns the GUI when any tool is called if it's not already running (unless `--no-daemon`).
- Pane labels are stable — `T1` stays `T1` until killed.
