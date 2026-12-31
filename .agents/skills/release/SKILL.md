---
name: release
description: "Cut a gPTY release: execute the canonical process in RELEASING.md, including the agent-specific checkpoints, user approval gate, screenshot pass, and release verification."
---

# gPTY Release Execution

`RELEASING.md` at the repository root is the canonical release process. Read it
end to end before changing anything. This skill is the agent execution layer: it
records the checkpoints an agent must not skip, not a second runbook.

## Hard rules

- Do not commit or tag before the final review pause in `RELEASING.md` §7, and
  do not proceed without an explicit user OK.
- Do not merge the release PR until every required check is green: `ci-gate`,
  `codeql-gate` and Secret scan on `main`; on a maintenance
  branch, its CI, CodeQL and Secret-scan runs.
- Do not force-move or delete a tag. The ruleset has no bypass; a bad tag means
  a new patch release, not a repaired history.
- Do not publish figures, screenshots or verification results you did not
  observe. The release notes are derived from the commit range.

## Before starting

- Read `RELEASING.md`, `docs/content/docs/agents/pitfalls-platform-ci.md` (export presets `[runnable_presets]`, native Windows `.exe` metadata, and `Shader Baker` host-OS constraints), the target `docs/content/docs/roadmap/vX.Y.md` section,
  and the previous release's changelog page.
- Confirm the target version, previous tag, whether the line is active (`main`)
  or in maintenance (`release/vX.Y`), clean tree, signing key, `gpty-bot` token
  and a graphical session for screenshots.
- Confirm each of the four crates (`gpty-core`, `gpty-ipc`, `gpty-plugin`,
  `gpty`) carries a crates.io Trusted Publisher config for `godot-pty/gpty`,
  workflow `release.yml` and environment `release`; without it
  `publish-crates` fails before publishing anything.
- Run `./scripts/check-github-settings` (read-only; maintainer `gh`) before the
  release and after any ruleset or environment change.
- Run `./scripts/ci-check`; a green local run is the baseline, not proof of the
  Windows runtime legs.

## Agent checkpoints

- **Release-time row:** the release's changelog and captures live in its `REL`
  row, last in the release section and skipped by `next` mid-cycle; `close`
  refuses it while a row under that release heading is open unless `--force`.
  Close it at the release close-out after the pages, captures and preflight
  land.
- **Commit analysis:** run the range and `fix-forensics` once; classify each
  commit into the changelog/roadmap/blog table. Do not run a second analysis.
  Control-planning is a different pass, not a second classification: a defect
  class without a mechanical control goes to `skill://gpty-defect-review`.
- **Cost table:** `./scripts/measure-cost --check` and `--record` need a Linux
  GPU session and a `./scripts/build` app. Run them when that hardware is
  available; the CI gate is `./scripts/measure-cost --stamp`, which requires the
  README to name the newest build in `docs/data/cost-history.json`, not the
  current crate version. The weekly `Bench` workflow reports the llvmpipe
  trend; it is telemetry, never a release gate. `--record` prints the UTC date
  it stamped (`--date` first); the changelog and blog titles use that date.
- **Screenshots:** use `scripts/screenshot-gpty` and the private sandbox. Run a
  vision sanity pass and fix real defects. Feature screenshots come from
  `--state` states, never from a GUT run. The script asks the running app for
  its IPC `version` and refuses (exit 7) a build that is not
  `scripts/release-prepare --print-version`; rebuild with `./scripts/build`
  rather than bypassing it. A close-out capture set is not release truth when
  it predates the bump: UI commits landed after the close-out (preset drops,
  rail parity) leave the images showing removed widgets and the old status-bar
  version, so re-record the whole `vX.Y.Z_<n>` set on the bumped build before
  the review pass (BUILD-171). If capture is impossible, report it and ask the
  user for the image.
- **Preflight:** after the pages, screenshots and cost work, run
  `./scripts/release-preflight`; it must end `N/N pass` before the review
  pause or the release-prep commit.
- **Review pause:** present the changelog, blog draft, screenshots and
  `/tmp/gpty-release-body.md`; wait for the user's explicit OK.
- **Release execution:** follow `RELEASING.md` §8–§10. Push the release-prep
  branch with `scripts/pr push`, open the PR with `scripts/pr open --base
  main` (or the maintenance branch), wait for the active line's required checks
  (on a maintenance branch, for its CI, CodeQL and secret-scan runs) to be
  green, then `scripts/pr land <pr> --approve` (approval, merge queue, prune).
  For a branch with no merge queue, approve and run `gh pr merge --merge`.
  Never click **Update branch**
  and never run `gh pr update-branch`. Then create and verify the signed tag on
  `main` (or on the maintenance branch), and push it over **HTTPS with the bot
  token**, not the SSH origin. A tag is not a branch, so `githooks/pre-push`
  skips it - there is no local gate on the push; the release workflow's
  `release-gate` validates the signed tag. Confirm the tag with
  `git ls-remote --tags origin $RELEASE`.
- **Environment approval:** download `gpty-release-dist` (three archives, the
  SBOM and `SHA256SUMS`) and measure the bytes before approving the `release`
  environment - `sha256sum -c`, both license files in every archive, `--version`
  from the linux binary, the SBOM's six components and a digest for every
  shipped file (`jq '.packages[].name, (.files|length)' gpty-v*.spdx.json`),
  `scripts/check-macos-minos` on the macOS slices, and
  `zipinfo -l` on the macOS archive for one real dylib per FFmpeg library with
  the `<major>` and unversioned names as symlinks. Read the shipped archive,
  never the bundler's intent: v0.8.4's bundler created those aliases correctly
  and the artifact transport dereferenced them, so only the asset's own bytes
  are proof. Three jobs use the `release` environment now: `publish`,
  `publish-crates` and the chained `mcp-registry`; review the staged artifact
  before the first approval. `gh run approve` can exit 0 while the jobs stay
  `waiting`: approve by POSTing `/actions/runs/<run>/pending_deployments` with
  `--input` JSON (integer `environment_ids`; `-f` sends strings and 422s) and
  read the endpoint back before moving on (BUILD-172) - `scripts/release-watch
  approve` owns the POST and proves the settle retry, and `scripts/release-watch
  audit` runs the sums, licence-in-archive, subject-digest, workflow-binding,
  SBOM-predicate and crates.io checks mechanically (13/13 on the v0.8.9
  assets); the manual residue is the `--version` from the linux binary,
  `check-macos-minos`, and the `zipinfo` alias shape.
- **Verification:** verify checksums, both license files in every archive, the
  attestation's subject digest by the asset's own SHA-256 (that command can
  print nothing and exit 0; with `--format json` the subjects are under
  `.[].verificationResult.statement.subject[]` and the binding under
  `.verificationResult.signature.certificate.buildSignerURI` - the
  `githubWorkflowRef` field alone is only the bare ref name, measured on
  the v0.8.9 assets), not `.attestation.statement`),
  probe crates.io with `-A <ua>` (a bare curl 403s and reads as MISSING), the
  macOS 10.13/11.0 dylib floor with
  `scripts/check-macos-minos`, and the macOS alias shape from the previous
  checkpoint. The tag now publishes the four crates through crates.io trusted
  publishing and chains the MCP registry; verify the four versions on crates.io
  and the registry entry instead of running `cargo publish` or
  `gh workflow run mcp-registry.yml` by hand. The page carries six assets: the
  three archives, `SHA256SUMS`, `gpty-<tag>.spdx.json` and
  `gpty-<tag>.intoto.jsonl`; the SBOM has its own predicate
  (`gh attestation verify <archive> --predicate-type https://spdx.dev/Document`),
  and the nightly is the same build under version-free names
  (`gh release view nightly --json isPrerelease,targetCommitish,assets`, then
  `gpty version` from the archive, which must name the stamped build). A night
  that could not acquire a macOS runner publishes Linux and Windows only: the
  previous `gpty-macos.zip` stays on the release, is absent from that run's
  `SHA256SUMS`, and the notes carry `<!-- nightly-macos-stale -->` until a
  night rebuilds all three. The AUR
  tail stays manual: `gpty-bin` lives at
  `ssh://aur@aur.archlinux.org/gpty-bin.git`; an upload without that key on the
  machine is validated with `makepkg` and reported, never claimed as published.
  Close the asset-set roadmap row with `./scripts/roadmap close <ID>` once the
  published measurement is in its detail section.
- **A row only a release can prove stays open until the asset is measured.**
  Close it with the numbers from the shipped file (`zipinfo`, byte size,
  `--version`), not with the fix's description, and put the measurement in the
  row.

## Failure rules

- A red required check blocks the release; fix the source or prep and push
  again.
- A `publish-crates` failure with `400 ... No Trusted Publishing config found
  for repository` means a per-crate crates.io config is missing. Add it for all
  four crates, then re-run the failed job; do not `cargo publish` by hand.
- `gh run watch` can exit non-zero on a transient API error. Confirm with
  `gh run view <id> --json status,conclusion` before calling a run failed.
- A workflow bug in the tagged tree is fixed by the next patch tag. Do not
  change `main` and assume the existing tag's workflow will pick it up.
- If a post-publish check fails, fix forward with a patch. The tag stays.
