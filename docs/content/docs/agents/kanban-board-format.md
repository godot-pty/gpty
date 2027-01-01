---
title: "Kanban Board Format"
weight: 65
---

`gpty_core::kanban` owns the `board_version: 1` board grammar. A `.board` file is UTF-8 Markdown with optional YAML frontmatter, level-two column headings, and task-list cards. Board-structured `.md` files use the same grammar. The parser is read-only; the format never delegates execution, filesystem access, or roadmap status mapping to card content.

## Source identity and limits

The document owns its original UTF-8 source. Every structural object carries a `SourceSpan`: a half-open **byte** range (`start..end`) and an inclusive, one-based **line** range. Byte offsets are UTF-8 offsets, not character counts. Frontmatter, fields, column headings, cards, card bodies, inline metadata, and links all retain their spans. Unknown fields are not flattened into a typed map at the expense of their quoting, comments, or order.

`to_source()` returns the original bytes; parsing never pretty-prints or normalizes them. LF and CRLF therefore round-trip exactly. A span is the authority for a later single-file splice, not a reconstructed Markdown rendering.

A board read is capped at 16 MiB (`MAX_BOARD_BYTES`). Diagnostics are capped at 64 entries (`MAX_DIAGNOSTICS`); additional diagnostics increment `omitted_diagnostics` instead of growing the vector. Diagnostic messages use fixed bounded text and never quote an arbitrarily long source line.

## Frontmatter

Frontmatter starts only when the first line is exactly `---` (apart from its line ending) and ends at a later `---` or `...` line. An unterminated opening delimiter is ordinary Markdown, not frontmatter. Leading blank lines do not open frontmatter.

Version 1 accepts a deliberately small YAML subset: top-level `key: value` scalar mappings and comments. Keys contain ASCII letters, digits, `_`, or `-`, and begin with a letter. Values may be bare, single-quoted, or double-quoted scalars. Double-quoted values accept backslash escapes for the quote, backslash, `n`, `r`, and `t`; single-quoted values use two single quotes for one literal quote. A `#` begins a comment only outside quotes and at the start of a value or after whitespace. Nested mappings, block scalars, flow collections, anchors, tags, and aliases are not version 1 board metadata. A line that does not fit the subset produces `malformed_frontmatter`; its raw span remains in the document.

The recognized keys are:

| Key | Value | Default |
|---|---|---|
| `board_version` | Integer `1` | `1`, including when frontmatter is absent |
| `read_only` | `true` or `false` | `false` |
| `detail_edit` | `full`, `prose_only`, or `read_only` | `read_only` when the board is read-only, otherwise `full` |

Any other key is retained as an unknown raw field. `read_only` controls board/index mutation. `detail_edit` independently controls linked detail prose: a read-only index may explicitly allow `full` or `prose_only` detail edits. A child board cannot relax an owning root policy; inheritance is enforced by the filesystem operations, not by reinterpreting this local parse.

An unsupported or invalid `board_version` produces `unsupported_version` and makes the document non-writable and read-only. Invalid booleans and detail policies produce `invalid_boolean` and `invalid_detail_edit`. A repeated scalar key produces `duplicate_scalar`; the first value wins and every occurrence remains attached to its raw span.

## Columns and cards

Outside frontmatter and fenced code, an unindented ATX `## ` heading opens a column. Its title is the heading text with trailing whitespace removed. Level-one and level-three-or-deeper headings are ordinary Markdown and do not open columns.

A card is an unindented task-list item in a column:

```text
- [ ] Open card
- [>] Card in progress
- [!] Blocked card
- [x] Completed card
```

The completed marker also accepts uppercase `X`. These markers supply the default generic status: `open`, `in_progress`, `blocked`, and `done`. An explicit `[status:…]` field overrides the marker default. Column names never imply status.

The card span begins at the task marker and includes its task line plus following indented body lines. Body lines have at least two leading spaces. Blank lines between cards or columns are interstitial source, not part of the preceding card, so moving or deleting a card need not rewrite unrelated whitespace. An unindented non-task line ends the indented body and remains interstitial Markdown.

A document is writable only when its version is supported and it is explicitly marked with `board_version: 1` or contains at least one task card. Plain Markdown without frontmatter loads normally. Arbitrary Markdown, including table-backed Markdown, is not made writable or implicitly converted into a board.

Fences of at least three backticks or tildes suppress structural recognition until the matching fence character and at least the opening length close it. Fenced task items, headings, metadata, and links are literal code.

## Card metadata positions

Metadata is recognized on the task line after the checkbox, not in the indented prose body. A token begins at the start of the card content or after ASCII whitespace. Metadata recognition skips inline code spans and complete inline links. The first recognized metadata token ends the title; preceding trailing whitespace is excluded from `title_span`. Text in inline links, including a label shaped like metadata, stays title text.

| Form | Meaning | Cardinality |
|---|---|---|
| `@name` | Assignee | Repeatable |
| `#tag` | Tag | Repeatable |
| `!priority` | Priority/badge | Scalar |
| `[status:value]` | Generic status | Scalar |
| `[priority:value]` | Priority/badge; equivalent to `!value` | Scalar |
| `[due:YYYY-MM-DD]` | Due date | Scalar |
| `[start:YYYY-MM-DD]` | Start date | Scalar |
| `[completed:YYYY-MM-DD]` | Completion date | Scalar |
| `[detail:path#fragment]` | Linked detail identity | Scalar |

Assignees contain ASCII letters, digits, `_`, `.`, or `-`. Tags additionally accept `/`. Priorities contain ASCII letters, digits, `_`, or `-`. Bracket keys follow the frontmatter key rule. Bracket values run to an unescaped `]`; quoted values may contain whitespace. Sigils end at whitespace, and a closing bracket must be followed by whitespace or the end of the task line. A malformed or unterminated sigil/bracket form is literal title text.

Dates are strict proleptic-Gregorian `YYYY-MM-DD`: four digits, two digits, two digits, a real month/day, and leap-year validation. Invalid dates produce `invalid_date`; the parser never guesses another date. An unknown status produces `invalid_status` and leaves the checkbox default in effect. Repeating a scalar, including spelling priority once as `!high` and once as `[priority:low]`, produces `duplicate_scalar`; the first scalar value wins.

Unknown bracket fields remain in source order with their key, decoded text value, and exact raw span. No last-write-wins map replaces them.

Backslash before `@`, `#`, `!`, `[`, `]`, or `\` makes that character literal. Escaped forms do not open metadata, and the decoded title/value omits the escape backslash while the raw source span retains it. A sigil embedded in an ordinary word is not a token: `a@b`, `C#`, and `wow!high` stay prose.

## Inline code and links

Backtick code spans use matching runs of one or more backticks on one line. Metadata and links inside a closed code span are literal. Inline links take precedence over bracket metadata: `[status:open](destination)` is a link, not a status field. The complete label and balanced, escaped destination are skipped by metadata recognition.

Each accepted inline link retains its whole span, label span, and destination span, plus decoded label/destination text. Angle-bracket destinations and backslash-escaped parentheses are supported. Reference-style links, images, and autolinks remain ordinary source text in version 1. Link parsing never opens the destination.

## Conformance and mutation boundary

`crates/gpty-core/tests/fixtures/kanban/` is the cross-language conformance corpus: escaping, fences, links, malformed frontmatter, unknown fields, policies, CRLF, UTF-8 boundaries, and bounded diagnostics. Every fixture must round-trip byte-exactly and every exposed span must address valid UTF-8 boundaries in the original input. The later Python roadmap projection consumes this same corpus rather than defining another grammar.

## Contained single-file mutations

`load_board` reads at most `MAX_BOARD_BYTES` and returns a `LoadedBoard` with its private root/relative-path identity, full-precision `(mtime_ns, size)` stamp, parsed document, and effective capabilities. `load_board_with_index` performs the same bounded load for the owning root/index and intersects policy: board read-only is ORed, and detail policy chooses the more restrictive of `read_only`, `prose_only`, and `full`. A child `read_only: false` therefore cannot re-enable a read-only root, while an index may independently permit detail prose. Arbitrary non-board Markdown remains readable but refuses mutation with `not_board`.

The public operations are `move_card`, `reorder_card`, `update_card`, `create_card`, `delete_card`, `create_column`, `rename_column`, and `delete_column`; `create_board` and `create_board_with_index` exclusively create a starter file. Positions are indices into the loaded document. Every operation revalidates the canonical root, ordinary relative `.board`/`.md` path, canonical containment, regular-file type, and loaded stamp before staging. A stale stamp returns `conflict`; effective read-only policy returns `read_only` before any temporary file is created, including for a no-op or invalid mutation.

Card updates replace only title, checkbox/explicit-status, metadata-token, and body spans selected by the caller. Unknown field source and interstitial whitespace are not rendered from typed data. New titles escape metadata sigils so they remain plain titles; dates and metadata values are validated before staging. Body writes normalize line endings, drop trailing empty lines, and reject interior blank lines outside fenced code because those are interstitial Markdown rather than part of a version 1 body span; fence balance is validated so a body cannot absorb later columns, and repeating the same body write is byte-idempotent. Detail values are quoted and escaped whenever whitespace, quotes, or backslashes require it. Moves are one deletion plus one insertion and preserve the moved card's raw span, adding only a line separator needed at its new boundary. No operation follows a detail link or updates another file.

Replacement shares the vault's `pub(crate)` file helpers: one canonical-containment implementation, one exclusive `create_new`, and one atomic writer. The writer creates a hidden sibling temporary with exclusive creation, writes and closes it, copies the existing file mode (never a persistence store's owner-only mode), rechecks type and stamp, and renames exactly once. The recheck is not a CAS: an external write landing between the final stamp recheck and the rename is still replaced (closing that needs an OS-level compare-and-swap or an advisory lock shared with every writer). Temporary-write, permission-copy, conflict, and rename failures leave the original intact and remove the temporary where the platform permits. There is no multi-file transaction, rollback, implicit link rewrite, table conversion, or roadmap-domain update.

## Guarded detail sections

`detail_read(path, root, fragment)` and `detail_write(path, root, fragment, expected_stamp, replacement_section)` operate on root-relative `.md` files. `root` is a `LoadedBoard`, not a caller-supplied policy or alternate root string: it supplies the private canonical root identity and effective inherited detail policy. The target's closed frontmatter may further restrict `detail_edit`, but cannot relax the root. An explicit target `detail_edit: full | prose_only` remains independent of target/index `read_only`; absent explicit metadata, a read-only target defaults details to read-only and a writable target defaults to full.

Heading fragments use the documentation slug rule: lowercase, backticks/punctuation dropped, alphanumeric/underscore/hyphen retained, and each space becomes a hyphen. ATX headings inside fenced code or closed frontmatter do not count. A section starts at its unique heading and includes nested headings/body through the line before the next same-or-higher-level heading. A same-level duplicate returns `duplicate_fragment`; a collision at different levels returns `ambiguous_fragment`; empty, escaping, control-bearing, or over-1024-byte fragments return `bad_fragment`; no match returns `missing_fragment`.

The scanner uses `BufReader` and strict `read_line` UTF-8 validation, including sequences split across internal buffers. It scans the whole parent for uniqueness and invalid input but accumulates only the selected section. Parent files cap at 64 MiB and returned/replacement sections at 2 MiB. `DetailSection` returns section text, byte/line span, CRLF identity, the target file's `(mtime_ns, size)` stamp, fragment, and effective policy. Missing, duplicate, malformed, and over-cap errors are bounded and never include parent text.

Writes recheck canonical containment, regular-file type, unique fragment, expected stamp, and effective policy before staging. The shared streaming atomic writer then uses `BufWriter` to copy unchanged prefix/suffix lines and splice only the selected byte span; no whole-parent string reaches GDScript. A full replacement must contain a heading and may change its fragment without updating any other file. When the selected source span ends with a line terminator, a replacement missing it receives the same LF/CRLF terminator so the next heading cannot be fused onto its last line; the cap is rechecked after that normalization. A stale stamp returns `conflict` and leaves the external edit intact.

`prose_only` preserves the exact level-two `## AREA-N` heading line, the first bold `**Title** - ` prefix, and every `Commits:` line in original order. Prose after the title separator and elsewhere in the section is editable. Added, removed, modified, or reordered protected lines and any additional heading whose slug has the roadmap `area-n` shape return `protected_field` before temporary creation; punctuation/case/space variants cannot bypass that guard. No detail write implicitly renames a card, updates an index, rewrites a link, or changes status/provenance in another file.
