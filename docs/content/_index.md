---
title: gPTY
layout: hextra-home
toc: false
---

{{< hero badge="v0.8.8 · Linux · macOS · Windows" badge_link="https://github.com/godot-pty/gpty/releases/latest" title="A tiling PTY workspace built for humans and AI agents" subtitle="Real OS shells, a Markdown knowledge vault with a 3D orbital link map, regex-driven concept routing, and a JSON-RPC / CLI / MCP control surface — all rendered in Godot and Rust." primary_text="Download Latest Release" primary_link="https://github.com/godot-pty/gpty/releases/latest" secondary_text="Explore Docs" secondary_link="/docs/" cmd="cargo install gpty && gpty mcp" video="demo-showcase" >}}

{{< section-head kicker="Core Architecture" title="Everything in one workspace, scriptable from outside" subtitle="gPTY pairs a native Rust PTY & SQLite core with a unified Godot 4.7 interface." >}}

{{< hextra/feature-grid cols="4" >}}
  {{< hextra/feature-card title="Real PTY Tiling" subtitle="Alacritty grid + portable-pty shells, scrollback search, and SQLite persistence across restarts." icon="terminal" link="/docs/overview/" >}}
  {{< hextra/feature-card title="One API, Three Doors" subtitle="Drive panes over Unix socket / named pipe JSON-RPC, the `gpty` CLI, or 27 auto-generated MCP tools." icon="code" link="/docs/overview/cli/" >}}
  {{< hextra/feature-card title="Concept Routing" subtitle="Linear-time regex triggers match terminal output and route captures into adjacent panes without scraping." icon="sparkles" link="/docs/agents/concept-capture/" >}}
  {{< hextra/feature-card title="Planetary Wiki & Plugins" subtitle="Plain Markdown vault with backlinks, 3D orbital map, `cli_view` streaming panes, and reviewed plugin installs." icon="globe" link="/plugins/" >}}
{{< /hextra/feature-grid >}}

{{< section-head kicker="Workflows" title="Built to drive interactively or headlessly from an agent" subtitle="Every pane type is a real citizen of the grid and addressable through the public control surface." >}}

{{< showcase-row badge="Tiling Grid" title="Split, resize, and reflow real PTYs on demand" video="demo-panes" align="left" cta_text="Read workspace docs" cta_link="/docs/overview/" >}}
A tiling workspace of independent terminals, file trees, code viewers, wikis, media players, and streaming command panes.

- Smooth focus border sweeps and `UiMotion` arrivals
- Scrollback and layouts persist across restarts with full-text history search
- Built-in **Agent Workspace** and **Knowledge Base** profiles
{{< /showcase-row >}}

{{< showcase-row badge="Visual Identity" title="One design system, Atmosphere presets, and Light/Dark parity" video="demo-appearance" align="right" cta_text="See v0.8.8 polish" cta_link="/docs/changelog/v0.8.8/" >}}
Engineered so the interface never looks like stock game-engine chrome — every control shares one token scale and contrast-graded palette.

- Clickable Getting Started keycap guide for instant binding discovery
- Navigation-rail Settings with live preview samples and one-click Atmosphere presets
- Accent-reactive ambient shaders (`Blueprint`, `Aurora`, `Embers`, `CRT`, weather) behind opaque text
{{< /showcase-row >}}

{{< showcase-row badge="Knowledge Vault" title="Markdown notes, backlinks, and a Planetary 3D link map" video="demo-wiki" align="left" cta_text="Explore the wiki design" cta_link="/docs/overview/" >}}
Keep project notes and terminal foundations in plain Markdown with `[[wikilinks]]`, live preview, and full-text search.

- Depth-travellable 3D orbital graph (`Planetary` & `Default` themes) with keyboard crosshair navigation
- The exact same vault is searchable and readable by agents via `gpty vault` and MCP
{{< /showcase-row >}}

{{< showcase-row badge="Agent Observability" title="Tagged broadcasts and contrast-plated agent badges" video="demo-agents" align="right" cta_text="Agent & OMP architecture" cta_link="/docs/agents/inspector-reasoning-omp/" >}}
Orchestrators and coding agents run inside real panes and report progress cleanly without scraping TUI screens.

- Tag panes and broadcast commands across groups with `gpty broadcast`
- Distinct silhouette badges (`working`, `completed`, `failed`, `needs-attention`) on contrast plates
- Passive **Reasoning** event stream and tool-free **Inspector** Q&A pane
{{< /showcase-row >}}

{{< showcase-row badge="Concept Capture" title="Route terminal output automatically with regex triggers" video="demo-concepts" align="left" cta_text="Concept capture guide" cta_link="/docs/agents/concept-capture/" >}}
Match patterns in committed terminal output using ReDoS-safe Rust regexes and route the capture straight into an adjacent viewer.

- Edit triggers visually in the node-graph Concept Editor or in Settings
- Reactive border/tint cues announce matches while staying strictly display-only
{{< /showcase-row >}}

{{< showcase-row badge="Profiles & Streaming" title="Direct argv streaming panes and one-click workspace profiles" video="demo-profiles" align="right" cta_text="Browse plugin registry" cta_link="/plugins/" >}}
Launch whole multi-pane setups from built-in or plugin-provided profiles, or stream any command directly into a `cli_view` pane.

- `cli_view` executes `argv` directly — plugins add custom UI with zero Godot SDK
- Every plugin manifest and spawn plan is reviewed in an explicit trust dialog before execution
{{< /showcase-row >}}

{{< showcase-row badge="CLI View" title="Pin any command's output beside your shells" video="demo-cli-view" align="left" cta_text="CLI reference" cta_link="/docs/overview/cli/" >}}
Keep `git log`, `git show --stat`, test watchers, or diagnostic scripts pinned in dedicated non-PTY streaming panes.

- Explicit `Restart` / `Stop` toolbar controls with full keyboard-ring reachability
- Inherits the workspace directory cleanly across platforms
{{< /showcase-row >}}

{{< showcase-row badge="Media" title="Play local audio and video inside the grid" video="demo-media" align="right" cta_text="Media backend architecture" cta_link="/docs/overview/" >}}
Inspect recordings, renders, or audio clips beside your build terminals without leaving the workspace.

- Backed by a pinned, minimal FFmpeg build (`gpty-media`) with bounded decode queues
- Dedicated worker thread keeps terminal input and rendering responsive
{{< /showcase-row >}}

{{< section-head kicker="Visual Craft" title="Themes, shaders, and 3D depth — never stock engine UI" subtitle="Click through recent v0.8.6–v0.8.10 captures straight from the deterministic capture harness." >}}

{{< theme-gallery >}}

{{< section-head kicker="Control Surface" title="One API, three doors" subtitle="Every pane verb uses the same schema across CLI, JSON-RPC IPC, and MCP so tools never drift." >}}

{{< api-doors >}}

{{< section-head kicker="Built to Verify" title="Cross-platform, attested, and openly licensed" subtitle="Every release ships checksums, SPDX SBOMs, SLSA Build Level 2 attestations, and clear ecosystem licensing." >}}

{{< trust-strip >}}
