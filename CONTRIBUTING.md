# Contributing

## Prerequisites

- Rust >= 1.85 (tested with 1.96)
- Godot 4.4+ (tested with 4.7.2) with GDExtension support
- Linux (primary target), macOS, or Windows 11 (all continuously verified in CI; native Windows ConPTY, process DACL security tests, macOS runtime smoke/GUT and macOS multi-arch release builds).
- FFmpeg build dependencies for `./scripts/media-deps`: `curl`, a C toolchain, `make`, and
  `nasm` on x86 Linux (without nasm the script warns and disables hand-written SIMD). Windows
  uses vcpkg (`VCPKG_ROOT`). The script builds the pinned FFmpeg the GDExtension links.
- Python 3 (for `scripts/docs-check` and `scripts/build-wiki`).

## Setup

### Clone the repository

```bash
# Clone
git clone https://github.com/godot-pty/gpty.git gpty
cd gpty
```

### Install `git` hooks (one-time per clone)

```bash
./scripts/install-hooks
```

This installs:

- `pre-commit` (`scripts/docs-stamp` folds fresh docs bundles into a docs-
  staging commit, then the fast checks: `fmt`, `lint`, `clippy`)
- `commit-msg` (Conventional Commits enforcement)
- `pre-push` (full CI suite).

Run `./scripts/ci-check` directly to validate changes before committing; `--summary` prints one named result per gate and puts the full output in `/tmp/gpty-ci-check` (the pre-push hook uses it, and `CI_CHECK_VERBOSE=1 git push` streams it instead).

### Build media dependencies (once per checkout)

The GDExtension links a pinned FFmpeg; build it before the first `cargo build`:

```bash
./scripts/media-deps
source dist/ffmpeg/<platform>-<arch>/env.sh   # in every new shell
```

`ci-check` builds or sources this prefix automatically. The library must be beside the extension
for a bundled run; `$ORIGIN`/`@loader_path` is baked into the GDExtension, so a dev build falls
back to the system FFmpeg when the pinned one is not on `LD_LIBRARY_PATH`/`DYLD_LIBRARY_PATH`.

### Build

**Editor / day-to-day** (`res://bin/*.so` should symlink to `target/debug/`):

```bash
ln -sfn ../../target/debug/libgpty_gdext.so godot/bin/libgpty_gdext.linux.x86_64.so
cargo build -p gpty-gdext && cd godot && godot -e
```

Restart the editor after a rebuild so it remaps the `.so`.

One-shot standalone build (detects the host platform, builds gpty-gdext in release mode, stages it into `godot/bin/`, and exports into `dist/`):

```bash
./scripts/build
```

Requires Godot on PATH with export templates for **exactly** that version: a `4.7.2.stable` editor needs `4.7.2.stable` templates, and a symlinked older directory silently exports with the other engine build. The script fails early with the download command when they are missing. It also calls `scripts/bundle-media` after the export, so the host bundle carries the pinned FFmpeg runtime beside the GDExtension (run `./scripts/media-deps` first).
The manual steps below are what the script does internally.


```bash
# Build the GDExtension library (required before running Godot)
cargo build -p gpty-gdext

# Release build + stage into godot/bin for export
cargo build -p gpty-gdext --release
cp target/release/libgpty_gdext.so godot/bin/libgpty_gdext.linux.x86_64.so

godot --headless --path godot --import
godot --headless --path godot --export-release "Linux/X11" ../dist/gpty
```

### Faster incremental links (optional)

`scripts/dev-linker` detects `mold`/`ld.lld` (or `lld-link` on Windows), prints the
`RUSTFLAGS` export that uses it, and with `--write` generates a gitignored
`.cargo/config.toml` for the current machine. `--write` refuses to replace an existing
config unless `--force` is passed, and `--check` only reports whether a linker is
available. The choice is opt-in: a clean `cargo build -p gpty-gdext` works without it, and
the generated config must never be committed.

```bash
./scripts/dev-linker --check
./scripts/dev-linker --write          # .cargo/config.toml, gitignored
./scripts/dev-linker --write --force  # replace an existing config
```

### Clean

Remove build/test artifacts for a clean slate - stale IPC sockets, Godot import caches, and standalone `dist/` outputs:

```bash
./scripts/clean             # default: transient artifacts
./scripts/clean --dry-run   # list what would be removed
./scripts/clean --all       # also remove target/ and built gdext libraries
```

Sockets with a live listener (a running GUI or an in-flight test run) are never touched, and user data (`user://` settings, profiles, layouts, history.db) is preserved. Tracked files such as `dist/aur/` and `godot/.gutconfig.json` are left alone.


### MCP

Generate the current tools manifest: `cargo run --bin gpty -- schema --format mcp`

### Run

```bash
# Open in Godot editor
cd godot && godot -e

# Launch the GUI (backgrounded; add --headless for headless)
godot --path godot &
```

The GUI starts an IPC server on `$XDG_RUNTIME_DIR/gpty.sock` (or `GPTY_SOCKET` env var if set).
Once running, control it with the CLI:

```bash
cargo run --bin gpty -- version
cargo run --bin gpty -- new-pane -t terminal
cargo run --bin gpty -- list-panes
cargo run --bin gpty -- inject T1 -t "echo hello"
cargo run --bin gpty -- daemon stop
```

`cargo run` always builds the CLI from this checkout, and a `gpty` earlier on
`PATH` (a `cargo install`ed copy, the AUR package, or an old release bundle)
shadows it. The stale binary fails opaquely - a subcommand it lacks dies in clap
before any IPC, which is why the CLI warns once when it reads a running GUI
whose version or IPC protocol differs. Reinstall a `cargo install`ed copy after a
version bump (`cargo install --path crates/gpty-cli --force`), or install a
release bundle as below and drop the cargo copy.

To run a release CLI instead, install it once into a stable layout and rotate
behind it:

```bash
scripts/install-cli ~/Downloads/gpty-v0.8.3-linux-x86_64.tar.gz   # or an extracted bundle dir
scripts/install-cli --check                                       # diagnose install + PATH
```

 It copies the bundle to `~/.local/opt/gpty/<version>`, points `current` at it,
 and links `~/.local/bin/gpty` and `gpty-gui` through that link - so an upgrade
 is the same command with the newer bundle, `--keep N` bounds how many old
 versions stay (default 2), and `--force` replaces a regular file or a
 same-version bundle from somewhere else. A release `.tar.gz` is checked for
 integrity before extraction against the release's `SHA256SUMS`: a sibling
 `SHA256SUMS` is used by default, or pass `--sha256sums FILE` / `--sha256 HEX`;
 an unverified archive is refused. The sibling checksum detects corruption in
 transit, not authenticity - verify provenance with
 `gh attestation verify <archive> --repo godot-pty/gpty`. The version is read
 from the bundle's `VERSION` metadata (or its `gpty-vX.Y.Z-*` name) without
 executing the downloaded binary.
 Nothing links a download directory, so cleaning `Downloads` cannot leave a
 dangling `gpty` behind. `--check` names every `gpty` on `PATH` in order -
 dangling, shadowing, or behind - and answers an MCP `initialize` through the
 CLI an MCP client would launch, exiting 1 when the lookup does not reach this
 install. `GPTY_INSTALL_ROOT` and `GPTY_BIN_DIR` override the two directories.

Standalone commands (no GUI needed):

```bash
cargo run --bin gpty -- schema                    # JSON Schema
cargo run --bin gpty -- schema --format mcp       # MCP tools manifest
echo '{"jsonrpc":"2.0","id":1,"method":"initialize"}' | cargo run --bin gpty -- mcp
```

### Test

- **Automated**: `./scripts/ci-check` runs the full suite (Rust + GUT + audit). Pull requests run the path-aware CI: a code diff gets `rust-tests`, `gut-tests`, `windows`, `macos`, the audits and `fuzz-build`; a docs-only diff (including `*.md`, `docs/**`, the generated bundles and the docs scripts) gets the cheap `changes`, `lint-workflows`, `docs`, `commit-lint` and `ci-gate` jobs. CodeQL and Secret scan run on every PR; CodeQL reports through one required context, `codeql-gate`, so analyses the diff does not need are skipped without stalling the context, and a docs-only pull request still runs the buildless `actions` analysis so every merged head carries a code-scanning run for Scorecard. `main` requires `ci-gate`, Secret scan and `codeql-gate`, and uses a merge queue, so an approved PR does not need an **Update branch** click. Release-branch pushes also run CI.
- **Manual pre-release**: [docs/content/docs/overview/testing.md](docs/content/docs/overview/testing.md) - smoke tests for CLI bridge, daemon lifecycle, UI shortcuts, and error paths that require a running GUI.
- Test format: `Given / When / Then` with expected output. See the manual checklist for examples.

```bash
# Rust tests only
cargo test --workspace    # Tests across core, gdext, cli
cargo test -p gpty-core   # Core library only

# Rust type-check (fast, no codegen)
cargo check

# Godot (GUT) tests only
godot --headless --path godot --import # Required before first run
./scripts/gut-check                       # runs full GUT suite under sandbox
./scripts/gut-check test_test_paths.gd    # runs matching test script under sandbox
./scripts/gut-check -s <script> -t <test> # runs specific test method

# OMP extension unit tests (no omp install required)
(cd extensions/gpty-omp-events && node --test)

# Explicitly link the OMP observability plugin (user action; gpty never auto-installs)
omp plugin link "$(pwd)/extensions/gpty-omp-events"

# Workflow lint (YAML, permissions, SHA-pinned actions, checkout credentials,
# dangerous triggers, job timeouts and concurrency groups)
./scripts/lint-workflows

# Run all CI checks locally (fmt, workflow lint, clippy, tests, GUT, audit);
# --summary prints one named result per gate, with the logs in /tmp/gpty-ci-check
./scripts/ci-check

# Fast checks only (fmt, workflow lint, clippy)
./scripts/ci-check --fast

# Deterministic roadmap rounds on dev (hosted OCR configuration required).
# Copy .env.example to the gitignored .env once and fill in the hosted OCR values.
# Workers commit locally; the driver triages/fixes OCR findings and pushes once.
# See scripts/factory-readme.md for setup, options, safety and recovery.
./scripts/factory --help
./scripts/factory --area BUILD
./scripts/factory selftest           # isolated temp repos/stubs; no model or network

# Terminal renderer cost (needs a display; see the script header).
# BENCH_REPEAT=N runs the static modes N times and prints per-mode
# min/median/max lines plus one machine-readable bench_json= line, so a
# quoted figure names its statistic (BUILD-125).
godot --path godot --disable-vsync -s res://tests/bench/draw_bench.gd

# UI captures (need a display): list the committed states, save one, or prove
# two runs are pixel-identical and a perturbation is local
./scripts/ui-capture --list
./scripts/ui-capture palette /tmp/ui-captures
./scripts/ui-capture-check

# Demo recordings (need a display; works on Wayland and X11): list scenarios,
# verify the director compiles cleanly, or refresh all studio-framed clips
./scripts/record-demo --list
./scripts/record-demo --check
./scripts/record-demo all

# Markdown preview cost: Rust render + parse + the label's shape pass
godot --headless --path godot -s res://tests/bench/markdown_bench.gd
```

The render benchmark fills a pane with a deterministic ANSI-rich screen, prints
the cost of a forced full repaint against an idle frame, and saves the rendered
frame to `/tmp/gpty_draw_<BENCH_TAG>.png`. Two revisions must render
byte-identical pixels, so diff the two PNGs before trusting a timing delta.

The Markdown benchmark prints `render_ms` / `parse_ms` / `shape_ms` /
`total_ms` per size for a repeated block; `shape_ms` is the frame after the
text lands, which is the pass a document's markup can make superlinear (see
`GptyMarkdown`'s docs) and the number a change to the renderer's output has to
be argued against. Run it against a release GDExtension
(`cargo build --release -p gpty-gdext`, then point the platform's
`godot/bin/libgpty_gdext.*` symlink at `target/release/`) for the numbers a
user would see, and restore the debug symlink afterwards.

### CLI (control a running GUI)

```bash
cargo run --bin gpty -- new-pane --pane-type terminal  # Create a new terminal pane
cargo run --bin gpty -- new-pane --pane-type inspector # Private Inspector Q&A pane
cargo run --bin gpty -- new-pane --pane-type reasoning # Passive Reasoning pane
cargo run --bin gpty -- list-panes                     # List active panes
cargo run --bin gpty -- schema                         # JSON Schema for AI tools
cargo run --bin gpty -- schema --format mcp            # MCP tools manifest
```

Verbose logging: `RUST_LOG=debug cargo run --bin gpty -- version`

## Project Structure

See the [repository map](docs/content/docs/agents/repo-map.md) for the full directory tree; [AGENTS.md](AGENTS.md) holds the rules every change needs. On Windows, enable `git config core.symlinks true` (with Windows Developer Mode) if running coding-agent harnesses locally against the symlinked `CLAUDE.md`/`GEMINI.md` and `.agents/skills/` tree.

## Code Style

See the agent guide for the complete conventions and patterns: [Rust](docs/content/docs/agents/rust.md), [GDScript](docs/content/docs/agents/gdscript.md), and [pitfalls](docs/content/docs/agents/pitfalls.md).

## Dependencies

- Rust crates come from crates.io only. `deny.toml` denies unknown registries and git sources.
- The licence allow-list lives in `deny.toml`: MIT, Apache-2.0 (and its LLVM exception), BSD-2-Clause, BSD-3-Clause, ISC, MPL-2.0, Unicode-3.0, Unlicense, Zlib and GPL-3.0-or-later, with named WTFPL exceptions for the two FFmpeg binding crates. A dependency outside the policy fails `cargo deny check` with the crate named; the fix is a decision - allow the licence, add a named exception with its reason, or drop the dependency - not a config edit.
- Dependabot opens one pull request per dependency per week across both Cargo workspaces - the repository workspace and the fuzz workspace's own lockfile - and one grouped pull request for GitHub Actions. Every third-party action is pinned to a full commit SHA.
- `./scripts/ci-check` runs `cargo audit --deny warnings` for advisories over both committed lockfiles, the workspace's `Cargo.lock` and the fuzz workspace's `fuzz/Cargo.lock`, each behind a `cargo metadata --locked` drift check because GitHub's dependency graph reads both - and `cargo deny check` for licences, sources, yanked crates and duplicate versions; CI runs the same gates.
- A release publishes the three archives, `SHA256SUMS`, an SPDX bill of materials (`gpty-<tag>.spdx.json`), the provenance bundle as `gpty-<tag>.intoto.jsonl`, and their attestations; the rolling `nightly` prerelease is the same build under version-free asset names; a night that cannot acquire a macOS runner publishes Linux and Windows and leaves the previous macOS asset in place, disclosed in the release notes (a macOS build failure still fails the night). The tag must be a signed annotated tag reachable from `main` (the active line) or from the line's `release/vX.Y` (maintenance); the read-only gate verifies the tag, version, defect-class and docs checks before building, and the write/OIDC `publish` job waits on the `release` environment's required reviewer. The release process is [RELEASING.md](RELEASING.md); the agent execution checklist is `.agents/skills/release/SKILL.md`; the tag path is `.github/workflows/release.yml` (gate, shared build, publish) and the platform builds and export live in `.github/workflows/release-build.yml`, which a `workflow_dispatch` on `main` also runs to fill the caches a tag restores. The read-only `scripts/check-github-settings` reads the rulesets, `release` environment and Actions flags back from the API.

## Branches

`main` is the trunk. Branch from it and open pull requests against it; feature branches are short-lived. `dev` is the long-lived work branch for accumulating changes across sessions: commit directly on it, push with `scripts/pr push`, and land it through a `dev→main` pull request when the maintainer calls a merge; after each merge or release, merge `origin/main` back into `dev`, and freeze `dev` while its PR is queued. Short-lived branches off `main` remain the path for urgent fixes and release-prep. A line that has stopped receiving features has a long-lived maintenance branch `release/vX.Y`, created from `main` at the line's last release commit when development moves to the next minor. Fixes are cherry-picked onto it, its patches are tagged there, and it never receives feature work. An archived line's tag is the shipped tree; its branch may carry one later CI-trigger commit.

`scripts/pr push` pushes work branches, `scripts/pr open` opens the pull request as `gpty-bot`, and the app never approves or merges. When the branch edits `.github/workflows/**`, `pr push` pushes the newest workflow-touching commit with the maintainer's credential and then a final non-workflow commit as the app, making the app the last pusher so the maintainer's approval satisfies the last-push rule. `scripts/pr land <pr> --approve` posts that approval and enqueues the merge queue; the remote branch is deleted on merge (except the `dev` work branch, whose ruleset blocks deletion), and `scripts/pr prune` removes local branches already in `origin/main` (keeping `dev` and `release/*`). A branch rebuilt on a new base is pushed by hand, which makes the maintainer the last pusher and blocks their approval; `scripts/pr push --reclaim` pushes a same-tree commit as the bot, which clears that without changing a file. Dependency updates target `main`.

## Pull Request Process

1. Fork the repository.
2. Create your feature branch.
3. Make your changes.
4. Test your changes (functionally).
5. Run `./scripts/ci-check` - ensure all checks pass
6. Add or update test cases as applicable.
7. Sign off every commit with `git commit -s` (DCO); the `commit-msg` hook refuses a commit without the trailer, and the `commit-lint` CI job runs the same check over human commits on a pull request (it exempts `[bot]`-authored commits).
8. See [AGENTS.md](AGENTS.md) for commit information.
9. Submit a pull request against `main` (or the line's `release/vX.Y` for a maintenance fix), or from the long-lived `dev` work branch; `dev` is a work branch, not an integration trunk, and its PR targets `main`.

## Governance

The maintainer roster, access rules and succession are in [MAINTAINERS.md](MAINTAINERS.md) and [GOVERNANCE.md](GOVERNANCE.md); code ownership is declared in [.github/CODEOWNERS](.github/CODEOWNERS). The maintainer makes the final decision on a change. Participation is covered by [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## Security

See the [security rules](docs/content/docs/agents/security.md) for the full list, including Concept Engine ReDoS prevention and OSC 52 clipboard restrictions.

## License

gPTY is licensed under the **GNU General Public License, version 3 or later** - see [LICENSE](LICENSE). [LICENSE-EXCEPTIONS.md](LICENSE-EXCEPTIONS.md) adds section 7 permissions so plugins, extensions, adapters, and data files can stay permissive (Apache-2.0, MIT, or their authors' own terms).

There is no CLA. By opening a pull request you confirm that you wrote the contribution (or otherwise have the right to submit it) and you license it to the project under those same terms: GPL-3.0-or-later, plus the exceptions in `LICENSE-EXCEPTIONS.md`.
