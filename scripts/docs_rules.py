"""The CommonMark rules the docs gate and the docs bundle share.

`scripts/docs-check` judges a link's `#fragment` against the headings a page
actually has; `scripts/build-docs` translates the same fragment into the
target heading's text for the in-app bundle. A fragment one accepts is the
fragment the other must resolve, so the fence rule, the inline code-span
rule, the slug rule and the heading rule live here once instead of copied
into both scripts, where a fix applied to one copy would silently make the
other accept or reject a fragment differently.

Standard library only; nothing here holds state or touches the disk.
"""
import re

FENCE = re.compile(r'^\s{0,3}(`{3,}|~{3,})')
# The ATX rule both scripts share: a heading is `^#{1,6} (.+)$` on a line
# outside fenced code, with no indented/blockquote prefix and no
# closing-hash strip. `re.M` keeps the name honest for whole-text use
# (`finditer` sees every line); both consumers match line by line, where
# the flag changes nothing.
HEADING_RE = re.compile(r'^#{1,6} (.+)$', re.M)


def slug(heading):
    """The site's anchor rule: lowercase, backticks and punctuation dropped,
    spaces become hyphens."""
    h = re.sub(r'`', '', heading.strip().lower())
    h = re.sub(r'[^\w\- ]', '', h)
    return h.replace(' ', '-')


def code_spans(line):
    """CommonMark code-span ranges on one line.

    A span opens with a run of N backticks and closes at the next run of
    exactly N backticks; an unmatched run is literal text. The runs are
    collected once and matched through a per-length next-run table, keeping
    the scan linear even on a long line of unmatched runs.
    """
    runs = []
    index = 0
    length = len(line)
    while index < length:
        if line[index] != '`':
            index += 1
            continue
        run_end = index
        while run_end < length and line[run_end] == '`':
            run_end += 1
        runs.append((index, run_end))
        index = run_end
    next_by_length = {}
    next_same = [None] * len(runs)
    for run_index in range(len(runs) - 1, -1, -1):
        run_len = runs[run_index][1] - runs[run_index][0]
        next_same[run_index] = next_by_length.get(run_len)
        next_by_length[run_len] = run_index
    spans = []
    run_index = 0
    while run_index < len(runs):
        close_index = next_same[run_index]
        if close_index is None:
            run_index += 1
            continue
        spans.append((runs[run_index][0], runs[close_index][1]))
        run_index = close_index + 1
    return spans


def fence_open(line):
    """The `(char, length)` of a fence this line opens, or None."""
    match = FENCE.match(line)
    if not match:
        return None
    run = match.group(1)
    # A backtick run's info string must not contain a backtick (CommonMark).
    if run[0] == '`' and '`' in line[match.end():]:
        return None
    return (run[0], len(run))


def _fence_lines(text):
    """`(line, in_fence)` pairs: the fence rule alone, without the inline
    span scan. The opener line and everything through the closing fence are
    code; a consumer that only needs to know whether a line is code skips
    the per-line `code_spans` allocation.
    """
    fence = None
    for line in text.split('\n'):
        if fence is not None:
            trimmed = line.strip()
            if len(trimmed) >= fence[1] and trimmed == fence[0] * len(trimmed):
                fence = None
            yield line, True
            continue
        opened = fence_open(line)
        if opened is not None:
            fence = opened
            yield line, True
            continue
        yield line, False


def unclosed_fence(text):
    """True when the fence state is still open at the end of the document."""
    fence = None
    for line in text.split('\n'):
        if fence is not None:
            trimmed = line.strip()
            if len(trimmed) >= fence[1] and trimmed == fence[0] * len(trimmed):
                fence = None
            continue
        opened = fence_open(line)
        if opened is not None:
            fence = opened
    return fence is not None


def lines_of(text):
    """`(line, coded)` pairs; `coded` is True inside a fence, otherwise the
    line's code-span ranges.

    Mirrors `MarkdownAnchors`: a closing fence run is at least as long as its
    opener, and a line inside a fence is literal text. Inline spans follow the
    CommonMark backtick-run rule so a document that quotes `[text](path.md)` as
    an example must not grow a link from it.
    """
    for line, in_fence in _fence_lines(text):
        yield line, True if in_fence else code_spans(line)


def heading_anchors(text):
    """`anchor -> heading text` for a document's ATX headings outside code.

    Duplicate headings take GitHub's `-1`, `-2`, ... suffixes; a heading
    that already owns a suffixed slug keeps it and the duplicate moves on
    to the next free suffix (Dup, Dup-1, Dup -> dup, dup-1, dup-2). The
    walk needs no inline-span data, so it skips the per-line span scan.
    """
    out = {}
    used = set()
    seen = {}
    for line, in_fence in _fence_lines(text):
        if in_fence:
            continue
        m = HEADING_RE.match(line)
        if not m:
            continue
        heading = m.group(1).strip()
        base = slug(heading)
        candidate = base
        suffix = seen.get(base, 0)
        while candidate in used:
            suffix += 1
            candidate = f'{base}-{suffix}'
        seen[base] = suffix
        used.add(candidate)
        out[candidate] = heading
    return out
