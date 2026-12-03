---
title: gPTY
layout: hextra-home
toc: false
---

{{< hero badge="v0.8.8 · Linux · macOS · Windows" badge_link="https://github.com/godot-pty/gpty/releases/latest" title="A Desktop Workspace" subtitle="Terminals, RegEx-Driven Concept Routing, Agent (OMP) Workspaces, Markdown KB/Vault, and a JSON-RPC / CLI / MCP control surface" primary_text="Download the Latest Release" primary_link="https://github.com/godot-pty/gpty/releases/latest" secondary_text="Explore the Documentation" secondary_link="/docs/" cmd="cargo install gpty && gpty mcp" video="demo-showcase" >}}

{{< section-head kicker=" " title="One workspace, externally/internally scriptable" subtitle="gPTY pairs Rust-based PTYs & an SQLite core with a Godot interface" >}}

{{< hextra/feature-grid cols="4" >}}
  {{< hextra/feature-card title="PTY Tiling" subtitle="<br>Alacritty grid + `portable-pty` shells, scrollback search, and SQLite persistence across restarts." icon="terminal" link="/docs/overview/" >}}
  {{< hextra/feature-card title="Single API" subtitle="<br>Drive panes over Unix socket/named pipe JSON-RPC, the `gpty` CLI, or 27 auto-generated MCP tools." icon="code" link="/docs/overview/cli/" >}}
  {{< hextra/feature-card title="Concept Routing" subtitle="<br>Linear-time regex triggers match terminal output & route captures into adjacent panes (no TUI scraping)." icon="sparkles" link="/docs/agents/concept-capture/" >}}
  {{< hextra/feature-card title="Plugins" subtitle="<br>Reviewed plugin installs." icon="globe" link="/plugins/" >}}
{{< /hextra/feature-grid >}}

{{< showcase-row badge="Tiling Grid" title="Split, resize, and reflow PTYs" video="demo-panes" align="left" cta_text="Read Workspace Documentation" cta_link="/docs/overview/" >}}
A tiling workspace of standalone terminals, file trees, code viewers, wikis, media players, and streaming command panes.

- Smooth focus border sweeps and `UiMotion` arrivals.
- Scrollback and layouts persist across restarts with full-text history search.
- Built-in **Agent Workspace** and **Knowledge Base** profiles.
{{< /showcase-row >}}

{{< showcase-row badge="GUI" title="Themes & Preseets" video="demo-appearance" align="right" cta_text="See v0.8.x Roadmap" cta_link="/docs/roadmap/v0.8/" >}}
Built-in as well as BYO thhemees & fonts.

- Navigation-rail Settings with live preview samples and one-click presets.
- Accent-reactive ambient shaders (`Blueprint`, `Aurora`, `Embers`, `CRT`, weather) behind opaque text.
- Theme terminals, sidebar or both. Opacity controls for the entire app.
{{< /showcase-row >}}

{{< showcase-row badge="Knowledge Vault" title="Markdown notes, backlinks, and a 3D link view" video="demo-wiki" align="left" cta_text="Explore the Wiki" cta_link="/docs/overview/" >}}
Keep project notes and terminal foundations in plain Markdown with `[[wikilinks]]`, live previews, and full-text search.

- Depth-travellable 3D orbital graph (`Planetary` & `Default` themes) with keyboard crosshair navigation
- The exact same vault is searchable and readable by agents via `gpty vault` and via MCP.
{{< /showcase-row >}}

{{< showcase-row badge="Agent Observability" title="Tagged Broadcasts & Contrast-Plated Agent Badges" video="demo-agents" align="right" cta_text="Agent & OMP Architecture" cta_link="/docs/agents/inspector-reasoning-omp/" >}}
Orchestrators and coding agents report progress cleanly without any TUI scraping.

- Tag panes and broadcast commands across groups with `gpty broadcast`.
- Distinct silhouette badges (`working`, `completed`, `failed`, `needs-attention`) on contrast plates.
- Passive **Reasoning** event stream and tool-free **Inspector** Q&A pane.
{{< /showcase-row >}}

{{< showcase-row badge="Concept Capture" title="Route Terminal Output Automatically with RegEx Triggers" video="demo-concepts" align="left" cta_text="Concept Capture Guide" cta_link="/docs/agents/concept-capture/" >}}
Match patterns in committed terminal output using ReDoS-safe Rust regexes and route the capture straight into adjacent viewer(s).

- Edit triggers visually in the node-graph "Concept Editor" or in Settings.
- Reactive border/tint cues announce matches while staying strictly display-only.
{{< /showcase-row >}}

{{< showcase-row badge="Profiles & Streaming" title="Direct argv Streaming Panes & 1-Click Workspace Profiles" video="demo-profiles" align="right" cta_text="Browse Plugin Registry" cta_link="/plugins/" >}}
Launch whole multi-pane setups from built-in or plugin-provided profiles, or stream any command directly into a `cli_view` pane.

- `cli_view` executes `argv` directly - plugins add custom UI with zero Godot SDK.
- Every plugin manifest and spawn plan is reviewed in an explicit trust dialog before execution.
{{< /showcase-row >}}

{{< showcase-row badge="CLI View" title="Pin Command Output Beside Shells" video="demo-cli-view" align="left" cta_text="CLI reference" cta_link="/docs/overview/cli/" >}}
Keep `git log`, `git show --stat`, test watchers, or diagnostic scripts pinned in dedicated non-PTY streaming panes.

- Explicit `Restart` / `Stop` toolbar controls with full keyboard-ring reachability.
- Inherits the workspace directory cleanly across platforms.
{{< /showcase-row >}}

{{< showcase-row badge="Media" title="Play Local Audio/Video Inside the Grid" video="demo-media" align="right" cta_text="Media Backend Architecture" cta_link="/docs/overview/" >}}
Inspect recordings, renders, or audio clips beside your build terminals without leaving the workspace.

- Backed by a pinned, minimal FFmpeg build (`gpty-media`) with bounded decode queues.
- Dedicated worker thread keeps terminal input and rendering responsive.
{{< /showcase-row >}}

{{< section-head kicker=" " title="Themes, Shaders, & 3D depth" subtitle=" " >}}

{{< theme-gallery >}}

{{< section-head kicker=" " title="Single Control Surface" subtitle="Every pane verb uses the same schema across CLI, JSON-RPC IPC, and MCP so tooling usage cannot drift." >}}

{{< api-doors >}}

{{< section-head kicker=" " title="Cross-Platform, Attested, & OSS Licensed" subtitle="Every release ships checksums, SPDX SBOMs, SLSA Build Level 2 attestations via SigStore, and clear ecosystem licensing." >}}

{{< trust-strip >}}
