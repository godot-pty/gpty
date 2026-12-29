//! Bounds the escape-string state a byte stream can accumulate.
//!
//! `vte` keeps an OSC string's payload in a `Vec` that grows until the string
//! terminates — its 1 KiB `MAX_OSC_RAW` cap exists only in the `no_std`
//! build, which `alacritty_terminal` does not use. A program that writes
//! `ESC ]` and then never closes the string therefore grows the reader's
//! memory at the speed it can write. Every consumer of the PTY byte stream —
//! the terminal grid in [`crate::term`] and the plain-text line parser in
//! [`crate::parser`] — puts this guard in front of its parser: bytes pass
//! through unchanged, a string that passes the budget is closed with a
//! terminator so its payload stays finite and parsing resumes, and an
//! oversize legacy colour spec is neutralized before `vte` dispatches it.
//!
//! # Oversize legacy colours, because `vte` panics on them
//!
//! `vte` 0.15.0's `parse_legacy_color` shifts without a bound: the three
//! `#rrggbb` channels are each `len / 3` bytes, a 16-digit channel above
//! `usize::MAX >> 4` overflows the `<< 4`, and any longer channel that still
//! parses (leading zeros) shifts right by 64 or more. OSC 4 and OSC 10-12
//! colour assignments reach it from `Perform::osc_dispatch`, so any program
//! could panic the reader thread (and poison the pane grid's mutex). Upstream
//! master is still unfixed (alacritty/vte#178, checked 2026-12-23), so the
//! guard buffers each OSC string — bounded by the same budget — and rewrites
//! a `#` colour spec whose channel exceeds [`MAX_LEGACY_COLOR_CHANNEL`] hex
//! digits to `#0`, which `xparse_color` rejects like any other malformed
//! spec. `vte` drops the C0 controls it ignores while collecting an OSC
//! payload before it splits parameters, so the guard drops those bytes too
//! when it matches the OSC code and measures a colour spec: a NUL inside
//! `10` or inside the spec cannot hide an oversize channel from the rewrite.
//! Everything else in the string keeps its bytes.
//!
//! # Only OSC is counted, because only OSC buffers
//!
//! Measured 2026-10-30 by feeding a grid `intro` + 256 × 1 MiB of `x`:
//! OSC (`ESC ]`) grew resident memory 3.3 MB → 267 MB, while DCS (`ESC P`),
//! APC (`ESC _`), PM (`ESC ^`) and SOS (`ESC X`) stayed flat. `vte` routes
//! those four through `Perform::put`, which `alacritty_terminal` ignores, so
//! their payload never accumulates; only `Parser::osc_raw` grows. Counting
//! them would cut legitimate sixel/kitty payloads that are currently read and
//! discarded, so the budget is applied to OSC alone. If a future `vte` starts
//! buffering another kind, the bound test in `tests/escape_string_bound.rs`
//! fails and says so.
//!
//! # Framing
//!
//! The state machine is the subset of `vte`'s needed to know when an OSC
//! string starts and ends, so the guard's idea of "inside a string" never
//! disagrees with the parser behind it: a string opens on `ESC ]`
//! (split across feeds is fine — the ESC is remembered), and closes on BEL,
//! CAN, SUB, or ESC. ESC is the interesting one: `vte` ends the OSC there and
//! dispatches what it has, then treats the next byte as the start of a new
//! sequence — which may itself be `ESC ]`. The guard does the same, so an
//! `ESC [` inside a string is a CSI that resumes normal parsing rather than
//! payload the guard keeps counting. `vte`'s Escape state stays open across
//! the C0 controls it executes there (and DEL/high bytes it ignores), so
//! `ESC C0* ]` opens an OSC too; the guard keeps its pending ESC across those
//! bytes, or a NUL after ESC would hide the introducer and its payload from
//! the sanitizer.

/// Bytes an OSC string may accumulate before [`EscapeStringGuard`] forces it
/// closed. Sized well above any legitimate title, hyperlink or colour
/// assignment, and small enough that a malformed sequence cannot hold
/// meaningful memory: the payload is cut just past this budget, so the worst
/// case is one chunk (`pty::READ_BUF_SIZE`) over.
pub const MAX_ESCAPE_STRING_BYTES: usize = 64 * 1024;

/// Byte injected to close an over-long string: BEL is a string terminator to
/// `vte`, and in the ground state it is only a bell, so it cannot corrupt a
/// parser that has already left the string.
const TERMINATOR: u8 = 0x07;

/// Longest legacy `#rrggbb` colour channel (hex digits) `vte` 0.15.0 scales
/// without overflowing: 15 digits is at most `usize::MAX >> 4`, so the `<< 4`
/// fits, and its right shift `4 * (15 - 1) = 56` is under the word size.
const MAX_LEGACY_COLOR_CHANNEL: usize = 15;

/// Passes a PTY byte stream through unchanged while bounding any OSC string
/// in it. See the module docs for why only OSC is counted and why oversize
/// legacy colour specs are rewritten.
#[derive(Debug, Default)]
pub struct EscapeStringGuard {
    /// The OSC string currently open, if any: its payload bytes (from after
    /// the introducer through its last payload byte). `Some` *is* the open
    /// state and the vec's length *is* the payload count, so the two facts
    /// live in one place and cannot drift. Buffered so a colour spec can be
    /// rewritten before the string is emitted; bounded by the budget plus
    /// one chunk.
    osc: Option<Vec<u8>>,
    /// The previous byte was an ESC: outside a string it may introduce an OSC
    /// (`ESC ]`), inside one it may start the string terminator (`ESC \`).
    pending_esc: bool,
}

impl EscapeStringGuard {
    pub fn new() -> Self {
        Self::default()
    }

    /// Feed `bytes` to `sink` in order, injecting [`TERMINATOR`] whenever the
    /// open string passes `budget` payload bytes and neutralising an oversize
    /// legacy colour spec (see the module docs). Every byte of `bytes` reaches
    /// `sink` exactly once in order; the only bytes added are terminators, and
    /// the only bytes changed are the rewritten colour specs.
    pub fn feed(&mut self, bytes: &[u8], budget: usize, mut sink: impl FnMut(&[u8])) {
        let mut start = 0;
        for (i, &byte) in bytes.iter().enumerate() {
            if self.osc.is_some() {
                match byte {
                    // BEL, CAN and SUB all terminate an OSC string in `vte`.
                    0x07 | 0x18 | 0x1a => {
                        self.flush_osc(&mut sink);
                        sink(&[byte]);
                        self.pending_esc = false;
                        start = i + 1;
                    }
                    // ESC ends the string (dispatching the payload so far) and
                    // starts a new sequence, whose introducer the next byte is.
                    0x1b => {
                        self.flush_osc(&mut sink);
                        self.pending_esc = true;
                        start = i;
                    }
                    _ => {
                        if let Some(osc) = self.osc.as_mut() {
                            osc.push(byte);
                        }
                        start = i + 1;
                    }
                }
                if self.osc.as_ref().is_some_and(|osc| osc.len() > budget) {
                    self.flush_osc(&mut sink);
                    sink(&[TERMINATOR]);
                    self.pending_esc = false;
                    start = i + 1;
                }
            } else if self.pending_esc {
                if byte == b']' {
                    self.pending_esc = false;
                    // Flush the introducer and buffer the payload from here.
                    sink(&bytes[start..=i]);
                    start = i + 1;
                    self.osc = Some(Vec::new());
                } else if vte_stays_in_escape(byte) {
                    // `ESC C0* ]` and `ESC ESC ]` open an OSC in `vte` too:
                    // controls in Escape state do not end the pending sequence.
                    self.pending_esc = true;
                } else {
                    self.pending_esc = false;
                }
            } else if byte == 0x1b {
                self.pending_esc = true;
            }
        }
        if start < bytes.len() {
            sink(&bytes[start..]);
        }
    }

    /// Emit the buffered OSC payload (sanitized) and close the string state.
    /// The terminator byte, if any, is emitted by the caller after this.
    fn flush_osc(&mut self, sink: &mut impl FnMut(&[u8])) {
        if let Some(mut osc) = self.osc.take() {
            sanitize_osc_payload(&mut osc);
            sink(&osc);
        }
    }
}

/// C0 controls `vte` 0.15.0's `advance_osc_string` drops before it stores an
/// OSC payload: everything in C0 except the terminator set (BEL, CAN, SUB,
/// ESC). They never enter `osc_raw`, so parameter splitting and the colour
/// parse see the payload without them.
fn vte_ignores_in_osc(byte: u8) -> bool {
    matches!(byte, 0x00..=0x06 | 0x08..=0x17 | 0x19 | 0x1c..=0x1f)
}

/// Bytes `vte` 0.15.0's `advance_esc` leaves in the Escape state: C0 controls
/// other than CAN/SUB, ESC itself, and the bytes no arm matches (DEL and
/// `0x80..=0xff`). Every `0x20..=0x7e` byte either dispatches or changes state.
fn vte_stays_in_escape(byte: u8) -> bool {
    match byte {
        0x18 | 0x1a => false,
        0x1b => true,
        _ => byte <= 0x1f || byte >= 0x7f,
    }
}

/// Whether `slice` equals `expected` after dropping every byte `vte` ignores
/// inside an OSC payload.
fn osc_param_is(slice: &[u8], expected: &[u8]) -> bool {
    let mut expected = expected.iter().copied();
    for &byte in slice {
        if vte_ignores_in_osc(byte) {
            continue;
        }
        if expected.next() != Some(byte) {
            return false;
        }
    }
    expected.next().is_none()
}

/// Whether a `#rrggbb` colour spec has a channel longer than
/// [`MAX_LEGACY_COLOR_CHANNEL`], which would overflow `vte`'s
/// `parse_legacy_color` shift. The three slices vte takes are `body[..item]`,
/// `body[item..2*item]` and `body[2*item..]` with `item = body.len() / 3`;
/// the third is the longest, so checking it covers all three. `vte` parses the
/// spec after dropping the C0 controls it ignores, so measure that view.
fn legacy_color_overflows(spec: &[u8]) -> bool {
    let mut visible = spec.iter().copied().filter(|&b| !vte_ignores_in_osc(b));
    if visible.next() != Some(b'#') {
        return false;
    }
    let body_len = visible.count();
    body_len - 2 * (body_len / 3) > MAX_LEGACY_COLOR_CHANNEL
}

#[derive(Clone, Copy)]
enum ColorParamShape {
    Indexed,
    Single,
}

/// Rewrites every oversize legacy `#` colour spec in an OSC payload to `#0`,
/// which `vte`'s `xparse_color` rejects like any other malformed spec
/// (`unhandled`, no state change). Only OSC 4 (index, colour pairs) and
/// OSC 10-12 (one colour per parameter) call `xparse_color`.
fn sanitize_osc_payload(payload: &mut Vec<u8>) {
    // The rewrite only ever applies to a `#` colour spec; every other OSC
    // string (titles, hyperlinks, clipboard) skips the range table entirely.
    if !payload.contains(&b'#') {
        return;
    }
    let bytes = payload.as_slice();
    let mut ranges: Vec<(usize, usize)> = Vec::new();
    let mut from = 0;
    for (i, &b) in bytes.iter().enumerate() {
        if b == b';' {
            ranges.push((from, i));
            from = i + 1;
        }
    }
    ranges.push((from, bytes.len()));

    let code = &bytes[ranges[0].0..ranges[0].1];
    let color_code = if osc_param_is(code, b"4") {
        Some(ColorParamShape::Indexed)
    } else if osc_param_is(code, b"10") || osc_param_is(code, b"11") || osc_param_is(code, b"12") {
        Some(ColorParamShape::Single)
    } else {
        None
    };
    let is_color_param = |n: usize| match color_code {
        // OSC 4 is index/value pairs; OSC 10-12 take one colour per parameter.
        Some(ColorParamShape::Indexed) => n >= 2 && n.is_multiple_of(2),
        Some(ColorParamShape::Single) => n >= 1,
        None => false,
    };
    let oversize = |n: usize| {
        let (a, b) = ranges[n];
        is_color_param(n) && legacy_color_overflows(&bytes[a..b])
    };

    if !(0..ranges.len()).any(oversize) {
        return;
    }

    let mut out = Vec::with_capacity(payload.len());
    for (n, &(a, b)) in ranges.iter().enumerate() {
        if n > 0 {
            out.push(b';');
        }
        if oversize(n) {
            out.extend_from_slice(b"#0");
        } else {
            out.extend_from_slice(&bytes[a..b]);
        }
    }
    *payload = out;
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Run `input` through the guard in chunks of `chunk` bytes and return the
    /// concatenation of every slice the sink saw.
    fn run_chunked(input: &[u8], budget: usize, chunk: usize) -> Vec<u8> {
        let mut guard = EscapeStringGuard::new();
        let mut out = Vec::new();
        for piece in input.chunks(chunk.max(1)) {
            guard.feed(piece, budget, |slice| out.extend_from_slice(slice));
        }
        out
    }

    /// An unterminated OSC with an 8-byte budget: the terminator lands right
    /// after the ninth payload byte, whatever the chunk boundaries.
    #[test]
    fn terminator_lands_at_the_budget_for_every_split() {
        let mut input = b"\x1b]0;".to_vec();
        input.extend(std::iter::repeat_n(b'x', 40));
        // The payload count starts at the introducer, so it includes "0;":
        // the ninth payload byte is input[2 + 8], and the terminator follows.
        let mut expected = input[..=10].to_vec();
        expected.push(TERMINATOR);
        expected.extend_from_slice(&input[11..]);

        for split in 0..=input.len() {
            let mut guard = EscapeStringGuard::new();
            let mut out = Vec::new();
            guard.feed(&input[..split], 8, |s| out.extend_from_slice(s));
            guard.feed(&input[split..], 8, |s| out.extend_from_slice(s));
            assert_eq!(out, expected, "two feeds split at {split}");
        }
        for chunk in 1..=input.len() {
            assert_eq!(
                run_chunked(&input, 8, chunk),
                expected,
                "chunked every {chunk} bytes"
            );
        }
    }

    /// A string that terminates inside the budget is passed through untouched.
    #[test]
    fn terminated_strings_pass_through_unchanged() {
        for terminator in [&[0x07u8][..], b"\x18", b"\x1a", b"\x1b\\"] {
            let mut input = b"before\x1b]0;title".to_vec();
            input.extend_from_slice(terminator);
            input.extend_from_slice(b"after");
            assert_eq!(run_chunked(&input, 64, 1), input);
            assert_eq!(run_chunked(&input, 64, 3), input);
        }
    }

    /// One forced close, then the rest of the stream is plain bytes: no second
    /// terminator is injected while no string is open.
    #[test]
    fn text_after_a_forced_close_is_not_touched() {
        let mut input = b"\x1b]0;".to_vec();
        input.extend(std::iter::repeat_n(b'x', 4 * 8));
        let out = run_chunked(&input, 8, 5);
        assert_eq!(out.iter().filter(|&&b| b == TERMINATOR).count(), 1);
        assert_eq!(out.len(), input.len() + 1);
    }

    /// ESC inside a string ends it, exactly as `vte` does, so an SGR sequence
    /// that follows is not mistaken for payload.
    #[test]
    fn esc_inside_a_string_ends_it() {
        let mut input = b"\x1b]0;ab\x1b[31m".to_vec();
        input.extend(std::iter::repeat_n(b'x', 64));
        assert_eq!(run_chunked(&input, 8, 7), input);
    }

    /// An introducer split from its ESC still opens the string.
    #[test]
    fn introducer_split_across_feeds_still_opens() {
        let mut input = b"\x1b]".to_vec();
        input.extend(std::iter::repeat_n(b'x', 40));
        let out = run_chunked(&input, 8, 1);
        assert_eq!(out.iter().filter(|&&b| b == TERMINATOR).count(), 1);
        assert_eq!(out.len(), input.len() + 1);
    }

    /// A bare `]` is text, not an introducer.
    #[test]
    fn bracket_without_esc_is_not_a_string() {
        let mut input = b"]".to_vec();
        input.extend(std::iter::repeat_n(b'x', 64));
        assert_eq!(run_chunked(&input, 8, 9), input);
    }

    /// vte drops C0 controls while collecting an OSC payload, so the sanitizer
    /// must match the OSC code and measure the colour spec the same way: the
    /// 2026-12-28 fuzz crash `grid_feed/legacy_color_c0` puts NULs inside
    /// `10` and inside the spec to bypass the rewrite.
    #[test]
    fn c0_controls_do_not_hide_an_oversize_legacy_colour() {
        let mut code = b"\x1b]10".to_vec();
        code.extend(std::iter::repeat_n(0, 13));
        code.extend_from_slice(b";#");
        code.extend(std::iter::repeat_n(b'0', 51));
        code.push(0x07);
        let mut expected = b"\x1b]10".to_vec();
        expected.extend(std::iter::repeat_n(0, 13));
        expected.extend_from_slice(b";#0\x07");
        assert_eq!(run_chunked(&code, 1024, 7), expected);

        // NULs inside the colour spec itself are dropped by vte too.
        let mut spec = b"\x1b]10;#".to_vec();
        spec.extend(std::iter::repeat_n(0, 7));
        spec.extend(std::iter::repeat_n(b'0', 51));
        spec.push(0x07);
        assert_eq!(run_chunked(&spec, 1024, 5), b"\x1b]10;#0\x07");

        // OSC 4 with a NUL in its code keeps its index/value pair shape.
        let mut palette = b"\x1b]4\x00;1;#".to_vec();
        palette.extend(std::iter::repeat_n(b'0', 51));
        palette.push(0x07);
        assert_eq!(run_chunked(&palette, 1024, 3), b"\x1b]4\x00;1;#0\x07");

        // A title is not a colour OSC and keeps every byte, C0 included.
        let mut title = b"\x1b]0".to_vec();
        title.extend(std::iter::repeat_n(0, 3));
        title.extend_from_slice(b";#");
        title.extend(std::iter::repeat_n(b'0', 51));
        title.push(0x07);
        assert_eq!(run_chunked(&title, 1024, 7), title);
    }

    /// The 2026-12-29 grid_feed crash puts C0 controls between ESC and `]`:
    /// vte stays in Escape state and opens the OSC, but the old framing
    /// dropped its pending ESC at the first C0 byte and skipped the rewrite.
    #[test]
    fn c0_controls_between_esc_and_bracket_still_open_the_osc() {
        let input = b"\x1b\x09\x00\x00\x00\x00\x00\x00\x00]10;#00000000000000000000000000000000000000000000008;6m\x1b000000000\x07";
        let expected = b"\x1b\x09\x00\x00\x00\x00\x00\x00\x00]10;#0;6m\x1b000000000\x07";
        assert_eq!(run_chunked(input, 1024, 7), expected);
        assert_eq!(run_chunked(input, 2048, 1), expected);
    }

    /// vte 0.15.0 `parse_legacy_color` panics on a `#` colour channel longer
    /// than 15 hex digits (alacritty/vte#178); the guard rewrites that spec
    /// to `#0` (which vte rejects as malformed) and leaves the rest alone.
    #[test]
    fn oversize_legacy_colour_is_neutralized() {
        let mut input = b"\x1b]10;#".to_vec();
        input.extend(std::iter::repeat_n(b'0', 51));
        input.push(0x07);
        assert_eq!(run_chunked(&input, 64, 1), b"\x1b]10;#0\x07");

        // 15 hex digits per channel is the longest safe spec and passes
        // through untouched; one digit more is rewritten.
        let mut safe = b"\x1b]10;#".to_vec();
        safe.extend(std::iter::repeat_n(b'f', 45));
        safe.push(0x07);
        assert_eq!(run_chunked(&safe, 64, 3), safe);

        let mut one_over = b"\x1b]10;#".to_vec();
        one_over.extend(std::iter::repeat_n(b'f', 46));
        one_over.push(0x07);
        assert_eq!(run_chunked(&one_over, 64, 3), b"\x1b]10;#0\x07");
    }

    /// Only the colour parameters of OSC 4 and OSC 10-12 are rewritten;
    /// other codes and other parameters in the same string keep their bytes.
    #[test]
    fn sanitized_osc_keeps_other_parameters() {
        let mut input = b"\x1b]4;1;#ff0000;2;#".to_vec();
        input.extend(std::iter::repeat_n(b'a', 48));
        input.push(0x07);
        assert_eq!(
            run_chunked(&input, 64, 5),
            b"\x1b]4;1;#ff0000;2;#0\x07".to_vec()
        );

        // A title (OSC 0) is not a colour OSC and passes through unchanged.
        let mut title = b"\x1b]0;#".to_vec();
        title.extend(std::iter::repeat_n(b'0', 51));
        title.push(0x07);
        assert_eq!(run_chunked(&title, 64, 7), title);
    }
}
