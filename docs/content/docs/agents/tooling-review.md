---
title: "Script & Tooling Review"
weight: 85
---

Checklist for changes under `scripts/**`, `githooks/**`, tooling tests, and schema or
report emitters. Run it before the first commit and again while repairing a failed
gate. The aim is to find the sibling paths of a defect before OCR or a gate finds
them one review at a time.

## Walk the sibling paths

- When a finding names one hazard, inspect the same function, file, helper contract,
  and its direct callers for the same mechanism. Look for sibling branches, platform
  variants, alternate input readers, post-error drains, and second copies of the same
  cleanup or reporting path.
- Fix the directly equivalent siblings in the same root-cause commit and name them in
  the commit body. Record any sibling that was checked and left alone, with the
  reason it is unaffected. A statement that the code was reviewed is not evidence
  that a search ran.
- Keep unrelated findings separate. If a sibling is separately confirmed in the
  current triage list, leave it to its own fix step so the one-commit-per-finding
  contract stays intact; name the adjacent location in the commit body.

## Subprocesses and failures

- Keep stdout and stderr separate when merging them would change meaning. Treat
  a lookup tool's documented "not found" exit separately from a real failure; for
  example, `lsof` exit 1 or benign mount warnings must not fail live-socket
  detection closed.
- Preserve partial output when a child times out, including the post-kill drain.
  Do not replace partial output with an empty stream or discard its exit status.
  A timeout should allow process startup, especially in tests; do not pin a flaky
  short wall-clock window to prove a timeout.
- Use argv arrays rather than `shell=True` or unquoted expansion. Preserve the
  child's signal or exit status in the reported failure.

## Text, columns, and paths

- Decode filesystem paths with `os.fsdecode`, not a lossy strict text decode. Use
  replacement only for diagnostics, never for a value that identifies a path or
  object.
- Strip trailing whitespace and line endings before splitting positional output.
  Do not strip meaningful fields or parse localized output without forcing a stable
  locale (`LC_ALL=C`).
- Canonicalize or normalize paths before comparing them across hosts: Windows
  `C:/...` and MSYS `/c/...`, symlinks, worktree roots, and case-sensitivity
  differences are common false matches. Check a failed `git rev-parse` before using
  its empty output as a path or identifier.
- In shell, guard empty arrays under `set -u`, check the status of command
  substitutions before consuming their output, and quote every expansion.

## Schemas and external contracts

- Match generated field names and types against the actual schema or validator, not
  an analogous format. Tag-value names are not JSON keys: SPDX JSON uses
  `creationInfo.comment`, not `creatorComment`.
- Round-trip generated JSON through its parser or validator in a focused test.
- Send machine data on stdout and diagnostics on stderr. A failure must remain
  visible and must not look like a successful empty result.

## Tests and focused checks

- Cover the success branch and the refusal/failure branches: missing tool, non-zero
  exit, malformed JSON, timeout with partial output, non-UTF-8 path, and the
  platform-specific path spelling the change handles.
- Use isolated fixtures and PATH stubs for tooling, as `scripts/factory-selftest`
  does; do not call real OMP, OCR, GitHub, or the network from a state-machine test.
- Run the focused test and its directly affected callers before handing the change
  to the pre-push gate. Do not weaken a fixture or re-pin a test to hide a regression.
