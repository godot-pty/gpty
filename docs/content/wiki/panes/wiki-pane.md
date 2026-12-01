# Wiki Pane

A wiki pane browses a directory of Markdown notes as a vault: it lists the notes, searches them, renders one through the sanitized Markdown pipeline, edits it with a live preview, and draws the vault's link graph. You are reading one of its notes right now.

## What it is

The body is `WikiPane` (`godot/scenes/panes/wiki_pane.gd`); the registered type key is `wiki` and its label prefix is `W`. A vault is just a directory of `.md` files — the pane does not own a database format. The search index lives elsewhere, in gPTY's state directory, so a vault stays plain and portable.

The pane has two faces. **Notes** is the list and the note editor; **Graph** is the vault's link map. A new pane opens on the graph. The list shows **Graph**; opening a note switches to the **note view** and shows both **Notes** and **Graph** (a source editor, a live rendered preview, a small toolbar with the view modes, and a links panel for what the note points at and what points back at it); the graph shows only **Notes**, which returns to the list. A saved layout reopens the face it recorded.

## When to use it

Use it for durable notes you want to keep next to the work: project context, decisions, runbooks, recipes. It is also a working example of the link model behind [[wikilinks]] and the [[link-graph]], since it is the only pane that implements both.

For reading a single arbitrary file, the [[code-viewer|Code Viewer]] is lighter and read-only. For writing code, use an editor in a terminal.

## How to open it

| Method | Action |
|---|---|
| Sidebar | the wiki button |
| Palette | `new wiki` |
| CLI | `gpty new-pane -t wiki` |
| MCP | the `new-pane` tool with `type: "wiki"` |
| Layout/profile | a saved tile restores its vault path, open note and whether the graph was showing |
| Seeded default profile | **Knowledge Base** opens the app's bundled vault without a path |

The pane has one shortcut of its own: with a note open and focus in the editor, `Ctrl+Shift+K` moves the keyboard into the note toolbar (modes, Rename, Delete, Save), which is one `Tab` ring; `Escape` there returns to the editor, and only the editor's own `Escape` goes back to the list. See [[keyboard-shortcuts]]. A new pane has no vault until one is set in Pane Settings (or supplied by a profile or layout); a hand-set path must be absolute and existing, and it is validated every time it is used rather than trusted once. The shipped **Knowledge Base** profile (seeded into your user profiles) stores the `@knowledge` token instead of a machine path: the pane resolves it to the copy seeded from the app's bundle on first use, and a later release with changed notes seeds a new copy rather than overwriting local edits. The repository ships this wiki at `docs/content/wiki` — that directory is a good first vault in a checkout.

Once the user has opened that vault here in Pane Settings, the same vault is reachable without a pane: the control surface exposes `vault-search`, `vault-read` and `vault-weight`, so an agent or a script can query notes and set link weights while you work. A root the user never registered is refused with `not registered` - pointing the pane at a directory is the pane's business, while letting the API answer for it is the user's decision. Those tools share the pane's index rules, so both agree on what a note is.

## What it shows and how it is driven

The list is built by one recursive walk: `.md` files only, hidden entries skipped at every level, at most 2,000 notes and 16 levels deep. Search runs against an SQLite FTS5 index with porter stemming (notes are prose, so `run` matches `running`), waits 0.15 s after a keystroke, and asks for up to 200 hits; the store itself accepts 1–500.

The note view has three modes, remembered per pane as `view_mode`:

| Mode | Layout |
|---|---|
| `edit` | source editor only |
| `split` | source and live preview (the default) |
| `preview` | rendered Markdown only |

Editing is explicit. A dirty marker appears while the buffer differs from disk; **Save** or `Ctrl+S` writes; there is no autosave. Closing or leaving a note with unsaved changes raises a Save / Discard / Cancel guard, and every path that can destroy the buffer runs through it. Saves are atomic and carry a stamp of the file's `mtime` and `size`, so a note changed by something else since it was loaded is not silently overwritten. An unsaved buffer also gets a recovery copy outside the vault, offered back the next time the note is opened — never applied on its own.

The note verbs are **New** (default name `Untitled.md`; a bare name gains the extension inside the vault), **Rename** (which offers to rewrite references), and **Delete**. Paths follow the same vocabulary as the walk, and the Rust side refuses any path that would leave the vault.

In the preview, `[[wikilinks]]` render as internal links and are followed in place, through the same leave guard. Below the note, the links panel lists **Links to** (this note's outgoing mentions) and **Linked from** (backlinks), ordered with any declared weights taken into account.

The graph (a new pane's default view) replaces the list with the vault's link structure: one node per indexed note plus one ghost per unresolved target, edges aggregated per ordered pair. The layout is deterministic; you can orbit, pan, zoom, travel in depth and drag nodes, and clicking a note opens it through the leave guard while clicking a ghost runs the same resolution a preview mention does. A right-click on an edge sets or clears a declared weight between 1 and 100. The map is one keyboard ring: opening it hands the keyboard to the canvas; `Tab` cycles the canvas, **Planar** / **Orbital**, **Arrows** and **Relayout**; arrows pan (hold `Shift` for four times the step), `+`/`-` zoom about the crosshair at the canvas centre, `Shift`+wheel or `Page Up`/`Page Down` travel through the orbital map's depth layers, and `Enter` acts on what the crosshair covers — open the note, create the note a ghost stands for, or open an edge's weight actions — through the same hit test the pointer uses. `Escape` and the **Notes** button go back to the list; **Relayout** resets the deterministic arrangement and fits it. The pane's **Link map theme** setting paints both presentations with **Default** or **Planetary**; a theme never moves a node or changes an edge. See [[keyboard-shortcuts]]. Labels follow the zoom: every node is named while the map is zoomed in enough to read it, and on a dense map only the labels that fit are drawn — the node under the pointer, under the crosshair, or the note you have open always keeps its name, and two titles never print on top of each other. Weights are display-only and live in `user://link_weights.json`: they change thickness, layout stiffness and link order, never which edges exist or what a click can reach.

## Settings that matter

| Setting | What it changes |
|---|---|
| Name | the pane's title |
| Font size | 8–32 px in the editor and preview |
| Vault path | absolute directory to index and edit |
| Note view | `Edit`, `Split` or `Preview` |
| Link map | `Auto`, `Orbital` or `Planar` |
| Link map theme | `App default`, `Default` or `Planetary` |

## From the CLI and MCP

The pane's three view gestures are one verb, so a script can drive what a person clicks: `gpty pane-view <pane> --graph` opens the link graph, `--note <path>` opens a note by vault-relative path, and `--mode edit|split|preview` sets the note view. They apply in that order - note, mode, graph - which is why `--note index.md --graph` opens the note first and the graph last; the graph's **Notes** then returns to the list.

The call is display-only. It does not activate the pane and never takes the keyboard from another pane, so an agent can open a graph while someone types elsewhere; when the keyboard is in a surface the canvas replaces (the note list or the search field), the canvas keeps it — the same carry a **Graph** press gets — and the answer is what the pane is showing afterwards (`graph`, `note`, `view_mode`), read back rather than echoed: `--graph` fails instead of reporting success if the canvas did not come up, and the answer arrives when the canvas does - the graph is built off the frame, so a large vault neither stalls the GUI nor outlives the call. It refuses rather than asks when the open note has unsaved changes, when the pane has no vault, and when the graph cannot be built - the same rule `profile load` applies to a profile and `kill-pane` to a pane, because a caller cannot answer the save/discard question.

## What it does not do

It does not index anything but `.md` files, and it does not show hidden files. It does not write outside the vault, and it does not store note content in the database: the index is derived and can be rebuilt. It does not treat front matter as metadata — a `---` block is text. It does not auto-save, auto-reload an outside edit, or silently apply a recovery copy.

## Limits and edge cases

A note body is capped at 1 MiB. A note that hits the cap while loading is shown read-only, because saving would replace the file with its visible prefix. The walk's 2,000-note and 16-level limits bound both the list and the index. The graph caps answers at 10,000 edges per class and 2,000 ghosts, and reports when a cap cut the answer. Graph geometry rides the pane's layout state as a bounded `graph_positions` block (a note that has left the vault is ignored); declared weights and the open note are persisted too, and none of it is stored in the vault.

## Related

- [[pane]]
- [[vault]]
- [[wikilinks]]
- [[link-graph]]
- [[note-editor]]
- [[code-viewer]]
