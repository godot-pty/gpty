---
name: local-model-code-review
description: "Run multi-pass local-model code reviews over a large repo, verify every finding against the code, and file only what survives."
---

# Local-model multi-pass code review

> **When NOT to load:** Reviewing a small single-file GDScript PR directly — use `gpty-gdscript-review` instead (PR diffs: `./scripts/ocr-review`, covered by the commit skill). Keep personal local model rosters, endpoints, and benchmark timings in gitignored `.agents/skills/personal-*/SKILL.md` or `AGENTS.local.md`, never here.

Use when running free/offline review passes over a codebase and verifying low signal-to-noise findings with a stronger model or manual inspection.

## Model Selection & API Quirks

- **Thinking vs. instruct models:** Some local reasoning models ignore `"think": false` on `/api/chat` and exhaust `num_predict` inside `message.thinking`, returning empty `content` (`done_reason=length`). Test one tiny slice before a full sweep; omit `think` for non-reasoning models and always set `"stream": false`.
- **Context sizing:** Keep slices well under the model's effective context window (typically ~60–100 KB / ~20–30K tokens) so room remains for structured JSON output. Files over ~4k lines, or a file that fails a local scan with `context compression exceeded its threshold`, go to the default hosted provider (or are split into line-range slices); do not retry the whole file on the local model.
- **Personal model lists:** Read any gitignored `.agents/skills/personal-*/SKILL.md` or `AGENTS.local.md` if present for machine-specific model names and timings.

## Recipe

1. **Slice by module, cap ~100 KB** (≈30K tokens). Split large files by line range. Compute `bytes / 1024` per slice and print the plan before running.
2. **Three lenses, rotated temperatures** (`0.15` / `0.6` / `0.9`):
   - `design`: God objects, duplicated logic, leaky abstractions, hidden coupling, misnamed ownership.
   - `tests`: missing behavior, happy-path-only boundaries, tautological tests, untestable seams.
   - `robust`: unwrap on external input, unbounded growth, locks across blocking calls, dropped `Result`s, uncapped retries.
3. **Include GDScript / gPTY defect seeds** when scanning `godot/`:
   - `add_theme_color_override` or class-body `UiPalette.active()` reads; raw `Button.new()`/`ConfirmationDialog.new()` outside `UiWidgets`/`AppDialog`.
   - Inline `FileAccess.open()` bypassing `BasePersistenceManager`; `.tres`/`.res` loads on user paths.
   - Godot 4.7+ traps: `obj.packed_prop[i] = x` bypassing property setters, missing `return` in typed-parent overrides, `await` before `_ready()` init or missing `is_instance_valid()` after `await`, `GDScript`-owned lambdas missing disconnect.
4. **Strict output schema:** One JSON object `{"findings":[{"title","file","symbol","evidence","change","severity","confidence"}]}`, max 8 findings, instructing `"no findings is valid"` and `"never invent a file"`. Parse leniently (first `{` to last `}`); retry once at temperature `0` with `"at most 3 findings, JSON only"` and a smaller `num_predict`.
5. **Include a test inventory in the prompt** for the `tests` lens (test files, counts, which mention the slice) — without it, local models falsely assert `"zero coverage"`.
6. **Verify mechanically, then by hand:**
   - Confirm file path resolves, symbol appears in the file, and ≥1 backticked identifier from `evidence` exists in that file.
   - Read the cited code for every survivor and look for guards the model missed (caps, `size()` checks, `retain` on timeout, pre-allocation checks, tests driving the behavior through a higher-level API).
7. **Deduplicate against `ROADMAP.md`** (grep symbols/titles) before proposing new rows.
8. **Bulk classification vs agentic verification:** For dedup, true/false-positive triage, severity/category tagging, clustering, and reproduction-recipe drafting over many findings, use one-shot batch calls (`./scripts/ocr-triage --input ... --instructions ... --output ...`) instead of an agent loop per finding; the 2026-12-14 run took ~30s for 38 findings that way versus hours for 8 agentic verifier batches. Reserve agentic local verifier passes for correctness-critical findings where slowness is acceptable, and resolve disagreements with the hosted model rather than trusting a single verifier verdict.

## Common False-Positive Modes

- Claiming `"no tests"` because the test exercises the feature through a public/IPC API rather than naming the internal class.
- Claiming an allocation happens before a cap check when the guard runs earlier in the function.
- Claiming division by zero where an `n == 0` guard exists several lines above.
- Proposing splits of one cohesive state machine without measured churn or evidence.
