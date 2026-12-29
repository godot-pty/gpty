//! Versioned, source-preserving local Markdown boards.
//!
//! The grammar is normative in `docs/content/docs/agents/kanban-board-format.md`.
//! Parsing owns no files and performs no mutation: every object points into the
//! original UTF-8 source, which [`BoardDoc`] retains for byte-exact round trips.

use std::collections::HashSet;
use std::fmt;

mod detail;
mod storage;

pub use detail::*;
pub use storage::*;

/// Largest board source accepted by the version 1 parser.
pub const MAX_BOARD_BYTES: usize = 16 * 1024 * 1024;
/// Maximum number of retained diagnostics. Overflow is counted separately.
pub const MAX_DIAGNOSTICS: usize = 64;
/// The only grammar version this module writes or mutates.
pub const BOARD_VERSION: u32 = 1;

/// Half-open UTF-8 byte offsets into the original source.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct ByteSpan {
    pub start: usize,
    pub end: usize,
}

/// Inclusive, one-based source line numbers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct LineSpan {
    pub start: usize,
    pub end: usize,
}

/// A structural object's byte and line identity in the untouched source.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct SourceSpan {
    pub bytes: ByteSpan,
    pub lines: LineSpan,
}

/// The generic status vocabulary; column names carry no implicit status.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Open,
    InProgress,
    Blocked,
    Done,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Status::Open => "open",
            Status::InProgress => "in_progress",
            Status::Blocked => "blocked",
            Status::Done => "done",
        }
    }

    fn parse(value: &str) -> Option<Self> {
        match value {
            "open" => Some(Status::Open),
            "in_progress" => Some(Status::InProgress),
            "blocked" => Some(Status::Blocked),
            "done" => Some(Status::Done),
            _ => None,
        }
    }
}

/// Independent policy for a linked Markdown detail section.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DetailEdit {
    Full,
    ProseOnly,
    ReadOnly,
}

impl DetailEdit {
    pub fn most_restrictive(self, other: DetailEdit) -> DetailEdit {
        match (self, other) {
            (DetailEdit::ReadOnly, _) | (_, DetailEdit::ReadOnly) => DetailEdit::ReadOnly,
            (DetailEdit::ProseOnly, _) | (_, DetailEdit::ProseOnly) => DetailEdit::ProseOnly,
            _ => DetailEdit::Full,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            DetailEdit::Full => "full",
            DetailEdit::ProseOnly => "prose_only",
            DetailEdit::ReadOnly => "read_only",
        }
    }
}

/// Effective capabilities declared by this document alone. Owning roots can
/// only restrict these capabilities further during a contained load.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BoardCapabilities {
    pub read_only: bool,
    pub detail_edit: DetailEdit,
    /// Whether this source is a supported board and its own policy permits
    /// structural writes. Arbitrary Markdown is readable but not convertible.
    pub writable: bool,
}

/// A strict ISO calendar date, without timezone or locale guessing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct IsoDate {
    pub year: u16,
    pub month: u8,
    pub day: u8,
}

impl IsoDate {
    fn parse(value: &str) -> Option<Self> {
        if value.len() != 10
            || value.as_bytes()[4] != b'-'
            || value.as_bytes()[7] != b'-'
            || !value
                .bytes()
                .enumerate()
                .all(|(index, byte)| index == 4 || index == 7 || byte.is_ascii_digit())
        {
            return None;
        }
        let year = value[0..4].parse::<u16>().ok()?;
        let month = value[5..7].parse::<u8>().ok()?;
        let day = value[8..10].parse::<u8>().ok()?;
        if year == 0 || !(1..=12).contains(&month) {
            return None;
        }
        let leap =
            year.is_multiple_of(4) && (!year.is_multiple_of(100) || year.is_multiple_of(400));
        let days = match month {
            1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
            4 | 6 | 9 | 11 => 30,
            2 if leap => 29,
            2 => 28,
            _ => return None,
        };
        (day >= 1 && day <= days).then_some(IsoDate { year, month, day })
    }
}

impl fmt::Display for IsoDate {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{:04}-{:02}-{:02}", self.year, self.month, self.day)
    }
}

/// Decoded field data. The field's span still owns the exact source form.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FieldValue {
    Text(String),
    Bool(bool),
    Integer(u32),
    Date(IsoDate),
}

/// One frontmatter or inline-card field in source order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Field {
    pub key: String,
    pub value: FieldValue,
    /// The exact trimmed value source, including quotes but excluding comments.
    pub raw_value: String,
    pub span: SourceSpan,
    pub known: bool,
}

/// The complete raw frontmatter block and its recognized mapping lines.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Frontmatter {
    pub span: SourceSpan,
    pub fields: Vec<Field>,
}

/// An inline Markdown link. Its destination is data, never opened by parsing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Link {
    pub label: String,
    pub destination: String,
    pub span: SourceSpan,
    pub label_span: SourceSpan,
    pub destination_span: SourceSpan,
}

/// A task card, including its indented body and all raw inline fields.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Card {
    pub title: String,
    pub status: Status,
    pub assignees: Vec<String>,
    pub tags: Vec<String>,
    pub priority: Option<String>,
    pub due: Option<IsoDate>,
    pub start: Option<IsoDate>,
    pub completed: Option<IsoDate>,
    pub detail: Option<String>,
    pub fields: Vec<Field>,
    pub links: Vec<Link>,
    pub span: SourceSpan,
    pub title_span: SourceSpan,
    pub checkbox_span: SourceSpan,
    pub body_span: Option<SourceSpan>,
}

/// One level-two board column.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Column {
    pub title: String,
    pub cards: Vec<Card>,
    pub span: SourceSpan,
    pub heading_span: SourceSpan,
    pub title_span: SourceSpan,
}

/// One bounded parser warning. Codes and messages are fixed, never source-sized.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Diagnostic {
    pub code: &'static str,
    pub message: &'static str,
    pub span: SourceSpan,
}

/// A parsed board or readable plain-Markdown document.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BoardDoc {
    pub board_version: u32,
    pub frontmatter: Option<Frontmatter>,
    pub columns: Vec<Column>,
    pub capabilities: BoardCapabilities,
    pub diagnostics: Vec<Diagnostic>,
    pub omitted_diagnostics: usize,
    source: String,
}

impl BoardDoc {
    /// Original source, with no newline or quoting normalization.
    pub fn to_source(&self) -> &str {
        &self.source
    }

    /// Exact source addressed by a structural span.
    pub fn slice(&self, span: SourceSpan) -> &str {
        &self.source[span.bytes.start..span.bytes.end]
    }

    pub fn links(&self) -> impl Iterator<Item = &Link> {
        self.columns
            .iter()
            .flat_map(|column| column.cards.iter())
            .flat_map(|card| card.links.iter())
    }
}

#[derive(Debug, Clone)]
struct SourceLine {
    start: usize,
    content_end: usize,
    end: usize,
}

struct Context<'a> {
    source: &'a str,
    lines: Vec<SourceLine>,
    diagnostics: Vec<Diagnostic>,
    omitted_diagnostics: usize,
}

impl<'a> Context<'a> {
    fn new(source: &'a str) -> Self {
        let mut lines = Vec::new();
        let bytes = source.as_bytes();
        let mut start = 0;
        while start < bytes.len() {
            let newline = source[start..].find('\n').map(|offset| start + offset);
            let (content_end, end) = match newline {
                Some(at) => {
                    let content_end = if at > start && bytes[at - 1] == b'\r' {
                        at - 1
                    } else {
                        at
                    };
                    (content_end, at + 1)
                }
                None => (bytes.len(), bytes.len()),
            };
            lines.push(SourceLine {
                start,
                content_end,
                end,
            });
            start = end;
        }
        Context {
            source,
            lines,
            diagnostics: Vec::new(),
            omitted_diagnostics: 0,
        }
    }

    fn line_content(&self, index: usize) -> &'a str {
        let line = &self.lines[index];
        &self.source[line.start..line.content_end]
    }

    fn span(&self, start: usize, end: usize) -> SourceSpan {
        debug_assert!(start <= end && end <= self.source.len());
        let start_line = self.line_at(start);
        let end_line = self.line_at(if end > start { end - 1 } else { start });
        SourceSpan {
            bytes: ByteSpan { start, end },
            lines: LineSpan {
                start: start_line + 1,
                end: end_line + 1,
            },
        }
    }

    fn line_at(&self, offset: usize) -> usize {
        if self.lines.is_empty() {
            return 0;
        }
        self.lines
            .partition_point(|line| line.start <= offset)
            .saturating_sub(1)
            .min(self.lines.len() - 1)
    }

    fn warn(&mut self, code: &'static str, span: SourceSpan) {
        if self.diagnostics.len() == MAX_DIAGNOSTICS {
            self.omitted_diagnostics = self.omitted_diagnostics.saturating_add(1);
            return;
        }
        self.diagnostics.push(Diagnostic {
            code,
            message: code,
            span,
        });
    }
}

#[derive(Default)]
struct FrontPolicy {
    explicit_version: bool,
    supported_version: bool,
    read_only: bool,
    detail_edit: Option<DetailEdit>,
}

/// Parse one UTF-8 board. Syntax problems are bounded diagnostics in the
/// returned document; an over-cap document is retained but made read-only.
pub fn parse_board(source: &str) -> BoardDoc {
    let mut context = Context::new(source);
    if source.len() > MAX_BOARD_BYTES {
        let span = context.span(0, 0);
        context.warn("too_large", span);
        return BoardDoc {
            board_version: BOARD_VERSION,
            frontmatter: None,
            columns: Vec::new(),
            capabilities: BoardCapabilities {
                read_only: true,
                detail_edit: DetailEdit::ReadOnly,
                writable: false,
            },
            diagnostics: context.diagnostics,
            omitted_diagnostics: context.omitted_diagnostics,
            source: source.to_string(),
        };
    }

    let closing = frontmatter_closing(&context);
    let (frontmatter, policy, body_start) = match closing {
        Some(close) => {
            let (frontmatter, policy) = parse_frontmatter(&mut context, close);
            (Some(frontmatter), policy, close + 1)
        }
        None => {
            let policy = FrontPolicy {
                supported_version: true,
                ..FrontPolicy::default()
            };
            (None, policy, 0)
        }
    };
    let columns = parse_columns(&mut context, body_start);
    let has_cards = columns.iter().any(|column| !column.cards.is_empty());
    let read_only = policy.read_only || !policy.supported_version;
    let detail_edit = policy.detail_edit.unwrap_or(if read_only {
        DetailEdit::ReadOnly
    } else {
        DetailEdit::Full
    });
    let writable = policy.supported_version && !read_only && (policy.explicit_version || has_cards);
    BoardDoc {
        board_version: BOARD_VERSION,
        frontmatter,
        columns,
        capabilities: BoardCapabilities {
            read_only,
            detail_edit,
            writable,
        },
        diagnostics: context.diagnostics,
        omitted_diagnostics: context.omitted_diagnostics,
        source: source.to_string(),
    }
}

fn frontmatter_closing(context: &Context<'_>) -> Option<usize> {
    if context.lines.is_empty() || context.line_content(0) != "---" {
        return None;
    }
    (1..context.lines.len()).find(|&index| matches!(context.line_content(index), "---" | "..."))
}

fn parse_frontmatter(context: &mut Context<'_>, close: usize) -> (Frontmatter, FrontPolicy) {
    let mut fields = Vec::new();
    let mut seen = HashSet::new();
    let mut policy = FrontPolicy {
        supported_version: true,
        ..FrontPolicy::default()
    };
    let mut version: Option<u32> = None;
    let mut detail_invalid = false;
    for index in 1..close {
        let raw = context.line_content(index);
        let trimmed = raw.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let line_start = context.lines[index].start;
        let line_span = context.span(line_start, context.lines[index].content_end);
        let Some(colon) = raw.find(':') else {
            context.warn("malformed_frontmatter", line_span);
            continue;
        };
        let key = raw[..colon].trim();
        if &raw[..colon] != key || !valid_key(key) {
            context.warn("malformed_frontmatter", line_span);
            continue;
        }
        let value_offset = colon + 1;
        let value_raw = &raw[value_offset..];
        let leading = value_raw.len() - value_raw.trim_start().len();
        let after_leading = &value_raw[leading..];
        let value_start = line_start + value_offset + leading;
        let value_end = value_start + scalar_end(after_leading);
        let exact_value = &context.source[value_start..value_end];
        let exact_end = value_end;
        let decoded = match decode_scalar(exact_value) {
            Some(value) => value,
            None => {
                context.warn("malformed_frontmatter", line_span);
                continue;
            }
        };
        let known = matches!(key, "board_version" | "read_only" | "detail_edit");
        let value = match key {
            "board_version" => decoded
                .parse::<u32>()
                .map(FieldValue::Integer)
                .unwrap_or_else(|_| FieldValue::Text(decoded.clone())),
            "read_only" => match decoded.as_str() {
                "true" => FieldValue::Bool(true),
                "false" => FieldValue::Bool(false),
                _ => FieldValue::Text(decoded.clone()),
            },
            _ => FieldValue::Text(decoded.clone()),
        };
        let span = context.span(line_start, context.lines[index].content_end);
        fields.push(Field {
            key: key.to_string(),
            value: value.clone(),
            raw_value: context.source[value_start..exact_end].to_string(),
            span,
            known,
        });
        if !seen.insert(key.to_string()) {
            context.warn("duplicate_scalar", span);
            continue;
        }
        match key {
            "board_version" => {
                policy.explicit_version = true;
                match value {
                    FieldValue::Integer(BOARD_VERSION) => version = Some(BOARD_VERSION),
                    _ => {
                        policy.supported_version = false;
                        context.warn("unsupported_version", span);
                    }
                }
            }
            "read_only" => match value {
                FieldValue::Bool(value) => policy.read_only = value,
                _ => context.warn("invalid_boolean", span),
            },
            "detail_edit" => match decoded.as_str() {
                "full" => policy.detail_edit = Some(DetailEdit::Full),
                "prose_only" => policy.detail_edit = Some(DetailEdit::ProseOnly),
                "read_only" => policy.detail_edit = Some(DetailEdit::ReadOnly),
                _ => {
                    detail_invalid = true;
                    context.warn("invalid_detail_edit", span);
                }
            },
            _ => {}
        }
    }
    if version == Some(BOARD_VERSION) {
        policy.supported_version = true;
    }
    if detail_invalid {
        policy.detail_edit = None;
    }
    let end = context.lines[close].end;
    let span = context.span(0, end);
    (Frontmatter { span, fields }, policy)
}

/// Return the trimmed scalar's end relative to the post-colon source. A comment
/// starts at `#` only outside quotes and at the beginning or after whitespace.
fn scalar_end(raw: &str) -> usize {
    let bytes = raw.as_bytes();
    let quoted = matches!(bytes.first(), Some(b'\'' | b'"'));
    let mut quote = None;
    let mut escaped = false;
    for (index, &byte) in bytes.iter().enumerate() {
        if escaped {
            escaped = false;
            continue;
        }
        if quote == Some(b'"') && byte == b'\\' {
            escaped = true;
            continue;
        }
        if quoted && matches!(byte, b'\'' | b'"') {
            if quote == Some(byte) {
                quote = None;
            } else if quote.is_none() {
                quote = Some(byte);
            }
            continue;
        }
        if byte == b'#' && quote.is_none() && (index == 0 || bytes[index - 1].is_ascii_whitespace())
        {
            return raw[..index].trim_end().len();
        }
    }
    raw.trim_end().len()
}

fn decode_scalar(raw: &str) -> Option<String> {
    let raw = raw.trim();
    if raw.starts_with('"') {
        if raw.len() < 2 || !raw.ends_with('"') {
            return None;
        }
        let mut out = String::new();
        let mut chars = raw[1..raw.len() - 1].chars();
        while let Some(ch) = chars.next() {
            if ch != '\\' {
                out.push(ch);
                continue;
            }
            let escaped = chars.next()?;
            out.push(match escaped {
                '"' => '"',
                '\\' => '\\',
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                _ => return None,
            });
        }
        return Some(out);
    }
    if raw.starts_with('\'') {
        if raw.len() < 2 || !raw.ends_with('\'') {
            return None;
        }
        return Some(raw[1..raw.len() - 1].replace("''", "'"));
    }
    if raw.contains(['\n', '\r'])
        || raw.contains(": ")
        || raw.contains(":\t")
        || raw.starts_with(['&', '*', '!', '|', '>', '{', '['])
    {
        return None;
    }
    Some(raw.to_string())
}

#[derive(Clone)]
struct TempCard {
    line: usize,
    body_end: usize,
    checkbox_end: usize,
    marker_status: Status,
}

struct TempColumn {
    heading: usize,
    title_start: usize,
    title_end: usize,
    cards: Vec<TempCard>,
}

#[derive(Clone, Copy)]
struct Fence {
    character: u8,
    length: usize,
}

fn fence_marker(line: &str) -> Option<(u8, usize, bool)> {
    let trimmed = line.trim_start_matches([' ', '\t']);
    let bytes = trimmed.as_bytes();
    let character = *bytes.first()?;
    if !matches!(character, b'`' | b'~') {
        return None;
    }
    let length = bytes.iter().take_while(|&&byte| byte == character).count();
    if length < 3 {
        return None;
    }
    let rest = &trimmed[length..];
    // Backtick info strings cannot themselves contain a backtick (CommonMark).
    if character == b'`' && rest.contains('`') {
        return None;
    }
    Some((character, length, rest.trim().is_empty()))
}

fn parse_columns(context: &mut Context<'_>, body_start: usize) -> Vec<Column> {
    let mut temporary: Vec<TempColumn> = Vec::new();
    let mut fence: Option<Fence> = None;
    for index in body_start..context.lines.len() {
        let line = context.line_content(index);
        if let Some(open) = fence {
            if let Some((character, length, only_whitespace)) = fence_marker(line)
                && character == open.character
                && length >= open.length
                && only_whitespace
            {
                fence = None;
            }
            continue;
        }
        if let Some((character, length, _)) = fence_marker(line) {
            fence = Some(Fence { character, length });
            continue;
        }
        if let Some(title) = line.strip_prefix("## ") {
            let title_trimmed = title.trim_end();
            let start = context.lines[index].start + 3;
            temporary.push(TempColumn {
                heading: index,
                title_start: start,
                title_end: start + title_trimmed.len(),
                cards: Vec::new(),
            });
            continue;
        }
        let Some((checkbox_end, marker_status)) = task_marker(line) else {
            continue;
        };
        let Some(column) = temporary.last_mut() else {
            continue;
        };
        column.cards.push(TempCard {
            line: index,
            body_end: index + 1,
            checkbox_end,
            marker_status,
        });
    }

    // Find each card's contiguous indented body. A fence opened in that body
    // can contain unindented code without becoming a board structure.
    for column_index in 0..temporary.len() {
        for card_index in 0..temporary[column_index].cards.len() {
            let start = temporary[column_index].cards[card_index].line;
            let next_boundary = temporary[column_index]
                .cards
                .get(card_index + 1)
                .map(|next| next.line)
                .or_else(|| temporary.get(column_index + 1).map(|next| next.heading))
                .unwrap_or(context.lines.len());
            let mut index = start + 1;
            let mut body_fence: Option<Fence> = None;
            let mut body_end = index;
            while index < next_boundary {
                let line = context.line_content(index);
                if let Some(open) = body_fence {
                    body_end = index + 1;
                    if let Some((character, length, only_whitespace)) = fence_marker(line)
                        && character == open.character
                        && length >= open.length
                        && only_whitespace
                    {
                        body_fence = None;
                    }
                    index += 1;
                    continue;
                }
                if line.trim().is_empty() || !line.starts_with("  ") {
                    break;
                }
                body_end = index + 1;
                if let Some((character, length, _)) = fence_marker(line) {
                    body_fence = Some(Fence { character, length });
                }
                index += 1;
            }
            temporary[column_index].cards[card_index].body_end = body_end;
        }
    }

    let mut columns = Vec::new();
    for (column_index, temporary_column) in temporary.iter().enumerate() {
        let heading_start = context.lines[temporary_column.heading].start;
        let heading_content_end = context.lines[temporary_column.heading].content_end;
        let end = temporary
            .get(column_index + 1)
            .map_or(context.source.len(), |next| {
                context.lines[next.heading].start
            });
        let cards = temporary_column
            .cards
            .iter()
            .map(|card| parse_card(context, card))
            .collect();
        columns.push(Column {
            title: context.source[temporary_column.title_start..temporary_column.title_end]
                .to_string(),
            cards,
            span: context.span(heading_start, end),
            heading_span: context.span(heading_start, heading_content_end),
            title_span: context.span(temporary_column.title_start, temporary_column.title_end),
        });
    }
    columns
}

fn task_marker(line: &str) -> Option<(usize, Status)> {
    let bytes = line.as_bytes();
    if bytes.len() < 5 || &bytes[..3] != b"- [" || bytes[4] != b']' {
        return None;
    }
    let status = match bytes[3] {
        b' ' => Status::Open,
        b'>' => Status::InProgress,
        b'!' => Status::Blocked,
        b'x' | b'X' => Status::Done,
        _ => return None,
    };
    if bytes.len() == 5 {
        return Some((5, status));
    }
    if bytes[5] != b' ' && bytes[5] != b'\t' {
        return None;
    }
    let content_start = 5 + bytes[5..]
        .iter()
        .take_while(|&&byte| matches!(byte, b' ' | b'\t'))
        .count();
    Some((content_start, status))
}

fn parse_card(context: &mut Context<'_>, card: &TempCard) -> Card {
    let line_start = context.lines[card.line].start;
    let content_start = line_start + card.checkbox_end;
    let content_end = context.lines[card.line].content_end;
    let card_end = context.lines[card.body_end - 1].end;
    let scanned = scan_task_line(context, content_start, content_end, card.marker_status);
    let body_span = (card.body_end > card.line + 1)
        .then(|| context.span(context.lines[card.line + 1].start, card_end));
    let mut links = scanned.links;
    scan_body_links(context, card.line + 1, card.body_end, &mut links);
    Card {
        title: scanned.title,
        status: scanned.status,
        assignees: scanned.assignees,
        tags: scanned.tags,
        priority: scanned.priority,
        due: scanned.due,
        start: scanned.start,
        completed: scanned.completed,
        detail: scanned.detail,
        fields: scanned.fields,
        links,
        span: context.span(line_start, card_end),
        title_span: scanned.title_span,
        checkbox_span: context.span(line_start, line_start + 5),
        body_span,
    }
}

struct ScannedCard {
    title: String,
    title_span: SourceSpan,
    status: Status,
    assignees: Vec<String>,
    tags: Vec<String>,
    priority: Option<String>,
    due: Option<IsoDate>,
    start: Option<IsoDate>,
    completed: Option<IsoDate>,
    detail: Option<String>,
    fields: Vec<Field>,
    links: Vec<Link>,
}

fn scan_task_line(
    context: &mut Context<'_>,
    start: usize,
    end: usize,
    marker_status: Status,
) -> ScannedCard {
    let source = &context.source[start..end];
    let bytes = source.as_bytes();
    let mut index = 0;
    let mut title_end = source.len();
    let mut metadata_started = false;
    let mut fields = Vec::new();
    let mut links = Vec::new();
    let mut assignees = Vec::new();
    let mut tags = Vec::new();
    let mut priority = None;
    let mut due = None;
    let mut start_date = None;
    let mut completed = None;
    let mut detail = None;
    let mut status = marker_status;
    let mut seen_scalars = HashSet::new();

    while index < bytes.len() {
        if bytes[index] == b'\\' && index + 1 < bytes.len() && escapable(bytes[index + 1]) {
            index += 2;
            continue;
        }
        if bytes[index] == b'`' {
            if let Some(after) = code_span_end(source, index) {
                index = after;
            } else {
                index += backtick_run(bytes, index);
            }
            continue;
        }
        if bytes[index] == b'!'
            && bytes.get(index + 1) == Some(&b'[')
            && let Some(image) = inline_link(context, start, end, index + 1)
        {
            index = image.after;
            continue;
        }
        if bytes[index] == b'['
            && let Some(link) = inline_link(context, start, end, index)
        {
            links.push(link.link);
            index = link.after;
            continue;
        }
        if token_boundary(bytes, index) {
            let token = match bytes[index] {
                b'@' | b'#' | b'!' => sigil_token(source, index),
                b'[' => bracket_token(source, index),
                _ => None,
            };
            if let Some(token) = token {
                if !metadata_started {
                    title_end = index;
                    metadata_started = true;
                }
                let span = context.span(start + token.start, start + token.end);
                let mut scalar_key = None;
                let mut field_key = token.key.clone();
                let mut field_value = FieldValue::Text(token.value.clone());
                match token.kind {
                    TokenKind::Assignee => assignees.push(token.value.clone()),
                    TokenKind::Tag => tags.push(token.value.clone()),
                    TokenKind::Priority => {
                        field_key = "priority".to_string();
                        scalar_key = Some("priority");
                    }
                    TokenKind::Bracket => match token.key.as_str() {
                        "status" => {
                            scalar_key = Some("status");
                            if let Some(parsed) = Status::parse(&token.value) {
                                if !seen_scalars.contains("status") {
                                    status = parsed;
                                }
                            } else {
                                context.warn("invalid_status", span);
                            }
                        }
                        "priority" => scalar_key = Some("priority"),
                        "due" | "start" | "completed" => {
                            scalar_key = Some(match token.key.as_str() {
                                "due" => "due",
                                "start" => "start",
                                _ => "completed",
                            });
                            if let Some(date) = IsoDate::parse(&token.value) {
                                field_value = FieldValue::Date(date);
                                if !seen_scalars.contains(scalar_key.unwrap()) {
                                    match token.key.as_str() {
                                        "due" => due = Some(date),
                                        "start" => start_date = Some(date),
                                        _ => completed = Some(date),
                                    }
                                }
                            } else {
                                context.warn("invalid_date", span);
                            }
                        }
                        "detail" => scalar_key = Some("detail"),
                        _ => {}
                    },
                }
                let known = match token.kind {
                    TokenKind::Bracket => matches!(
                        token.key.as_str(),
                        "status" | "priority" | "due" | "start" | "completed" | "detail"
                    ),
                    _ => true,
                };
                let duplicate = scalar_key.is_some_and(|key| !seen_scalars.insert(key));
                if duplicate {
                    context.warn("duplicate_scalar", span);
                } else {
                    match token.key.as_str() {
                        "priority"
                            if matches!(token.kind, TokenKind::Priority | TokenKind::Bracket) =>
                        {
                            priority = Some(token.value.clone());
                        }
                        "detail" if matches!(token.kind, TokenKind::Bracket) => {
                            detail = Some(token.value.clone());
                        }
                        _ => {}
                    }
                }
                fields.push(Field {
                    key: field_key,
                    value: field_value,
                    raw_value: source[token.value_start..token.value_end].to_string(),
                    span,
                    known,
                });
                index = token.end;
                continue;
            }
        }
        index += 1;
    }

    if !metadata_started {
        title_end = source.trim_end().len();
    } else {
        title_end = source[..title_end].trim_end().len();
    }
    let title = unescape(&source[..title_end]);
    ScannedCard {
        title,
        title_span: context.span(start, start + title_end),
        status,
        assignees,
        tags,
        priority,
        due,
        start: start_date,
        completed,
        detail,
        fields,
        links,
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum TokenKind {
    Assignee,
    Tag,
    Priority,
    Bracket,
}

struct Token {
    kind: TokenKind,
    key: String,
    value: String,
    start: usize,
    end: usize,
    value_start: usize,
    value_end: usize,
}

fn token_boundary(bytes: &[u8], index: usize) -> bool {
    index == 0 || bytes[index - 1].is_ascii_whitespace()
}

fn token_end_boundary(bytes: &[u8], index: usize) -> bool {
    index == bytes.len() || bytes[index].is_ascii_whitespace()
}

fn sigil_token(source: &str, index: usize) -> Option<Token> {
    let bytes = source.as_bytes();
    let kind = match bytes[index] {
        b'@' => TokenKind::Assignee,
        b'#' => TokenKind::Tag,
        b'!' => TokenKind::Priority,
        _ => return None,
    };
    let end = bytes[index + 1..]
        .iter()
        .position(|byte| byte.is_ascii_whitespace())
        .map_or(bytes.len(), |offset| index + 1 + offset);
    let raw = &source[index + 1..end];
    let valid = match kind {
        TokenKind::Assignee => valid_assignee(raw),
        TokenKind::Tag => valid_tag(raw),
        TokenKind::Priority => valid_priority(raw),
        TokenKind::Bracket => unreachable!(),
    };
    if !valid {
        return None;
    }
    let key = match kind {
        TokenKind::Assignee => "assignee",
        TokenKind::Tag => "tag",
        TokenKind::Priority => "priority",
        TokenKind::Bracket => unreachable!(),
    };
    Some(Token {
        kind,
        key: key.to_string(),
        value: raw.to_string(),
        start: index,
        end,
        value_start: index + 1,
        value_end: end,
    })
}

fn bracket_token(source: &str, index: usize) -> Option<Token> {
    let bytes = source.as_bytes();
    let colon = index + 1 + source[index + 1..].find(':')?;
    let key = &source[index + 1..colon];
    if !valid_key(key) {
        return None;
    }
    let quoted = matches!(bytes.get(colon + 1), Some(b'\'' | b'"'));
    let mut quote = None;
    let mut escaped = false;
    let mut close = None;
    for (cursor, &byte) in bytes.iter().enumerate().skip(index + 1) {
        if escaped {
            escaped = false;
            continue;
        }
        if byte == b'\\' {
            escaped = true;
            continue;
        }
        if quoted && cursor > colon && matches!(byte, b'\'' | b'"') {
            if quote == Some(byte) {
                quote = None;
            } else if quote.is_none() {
                quote = Some(byte);
            }
            continue;
        }
        if byte == b']' && quote.is_none() {
            close = Some(cursor);
            break;
        }
        if byte.is_ascii_whitespace() && quote.is_none() {
            return None;
        }
    }
    let close = close?;
    if !token_end_boundary(bytes, close + 1) {
        return None;
    }
    let raw_value = &source[colon + 1..close];
    let value = decode_bracket_scalar(raw_value)?;
    if key == "priority" && !valid_priority(&value) {
        return None;
    }
    Some(Token {
        kind: TokenKind::Bracket,
        key: key.to_string(),
        value,
        start: index,
        end: close + 1,
        value_start: colon + 1,
        value_end: close,
    })
}

fn valid_assignee(value: &str) -> bool {
    !value.is_empty()
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'.' | b'-'))
}

fn valid_tag(value: &str) -> bool {
    !value.is_empty()
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'.' | b'-' | b'/'))
}

fn valid_priority(value: &str) -> bool {
    !value.is_empty()
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}

fn decode_bracket_scalar(raw: &str) -> Option<String> {
    let raw = raw.trim();
    if raw.len() >= 2 && raw.starts_with('"') {
        if !raw.ends_with('"') {
            return None;
        }
        let mut out = String::new();
        let mut chars = raw[1..raw.len() - 1].chars();
        while let Some(ch) = chars.next() {
            if ch != '\\' {
                out.push(ch);
                continue;
            }
            let escaped = chars.next()?;
            if escaped.is_ascii() && (escapable(escaped as u8) || escaped == '"') {
                out.push(escaped);
            } else {
                out.push(match escaped {
                    'n' => '\n',
                    'r' => '\r',
                    't' => '\t',
                    _ => return None,
                });
            }
        }
        return Some(out);
    }
    if raw.starts_with('\'') {
        return decode_scalar(raw);
    }
    Some(unescape(raw))
}

fn valid_key(key: &str) -> bool {
    let mut bytes = key.bytes();
    bytes.next().is_some_and(|byte| byte.is_ascii_alphabetic())
        && bytes.all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}

fn escapable(byte: u8) -> bool {
    matches!(
        byte,
        b'@' | b'#' | b'!' | b'[' | b']' | b'\\' | b'(' | b')' | b'<' | b'>'
    )
}

fn unescape(source: &str) -> String {
    let mut out = String::with_capacity(source.len());
    let bytes = source.as_bytes();
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'\\' && index + 1 < bytes.len() && escapable(bytes[index + 1]) {
            out.push(bytes[index + 1] as char);
            index += 2;
        } else {
            let ch = source[index..].chars().next().unwrap();
            out.push(ch);
            index += ch.len_utf8();
        }
    }
    out
}

fn backtick_run(bytes: &[u8], start: usize) -> usize {
    bytes[start..]
        .iter()
        .take_while(|&&byte| byte == b'`')
        .count()
}

fn code_span_end(source: &str, start: usize) -> Option<usize> {
    let bytes = source.as_bytes();
    let length = backtick_run(bytes, start);
    let mut cursor = start + length;
    while cursor < bytes.len() {
        if bytes[cursor] != b'`' {
            cursor += 1;
            continue;
        }
        let run = bytes[cursor..]
            .iter()
            .take_while(|&&byte| byte == b'`')
            .count();
        if run == length {
            return Some(cursor + run);
        }
        cursor += run;
    }
    None
}

struct ParsedLink {
    link: Link,
    after: usize,
}

fn inline_link(
    context: &Context<'_>,
    line_start: usize,
    line_end: usize,
    start: usize,
) -> Option<ParsedLink> {
    let source = &context.source[line_start..line_end];
    let bytes = source.as_bytes();
    if bytes.get(start) != Some(&b'[') {
        return None;
    }
    let label_close = matching_bracket(source, start, b'[', b']')?;
    if bytes.get(label_close + 1) != Some(&b'(') {
        return None;
    }
    let close = matching_parenthesis(source, label_close + 1)?;
    let inner_start = label_close + 2;
    let inner = &source[inner_start..close];
    let leading = inner.len() - inner.trim_start().len();
    let trailing = inner.trim_end().len();
    let (destination, destination_start, destination_end) =
        parse_destination(source, inner_start + leading, inner_start + trailing)?;
    Some(ParsedLink {
        link: Link {
            label: unescape(&source[start + 1..label_close]),
            destination,
            span: context.span(line_start + start, line_start + close + 1),
            label_span: context.span(line_start + start + 1, line_start + label_close),
            destination_span: context
                .span(line_start + destination_start, line_start + destination_end),
        },
        after: close + 1,
    })
}

fn matching_bracket(source: &str, start: usize, open: u8, close: u8) -> Option<usize> {
    let bytes = source.as_bytes();
    let mut depth = 0;
    let mut escaped = false;
    for (index, &byte) in bytes.iter().enumerate().skip(start) {
        if escaped {
            escaped = false;
            continue;
        }
        if byte == b'\\' {
            escaped = true;
        } else if byte == open {
            depth += 1;
        } else if byte == close {
            depth -= 1;
            if depth == 0 {
                return Some(index);
            }
        }
    }
    None
}

fn matching_parenthesis(source: &str, start: usize) -> Option<usize> {
    let bytes = source.as_bytes();
    let mut depth = 0;
    let mut escaped = false;
    let mut angle = false;
    let mut destination_started = false;
    let mut after_destination = false;
    let mut quote = None;
    for (index, &byte) in bytes.iter().enumerate().skip(start) {
        if escaped {
            escaped = false;
            continue;
        }
        if byte == b'\\' {
            escaped = true;
            continue;
        }
        if matches!(byte, b'\'' | b'"') && !angle && after_destination {
            if quote == Some(byte) {
                quote = None;
            } else if quote.is_none() {
                quote = Some(byte);
            }
            continue;
        }
        if quote.is_some() {
            continue;
        }
        match byte {
            b'<' if depth == 1 => angle = true,
            b'>' if angle => angle = false,
            b'(' if !angle => depth += 1,
            b')' if !angle => {
                depth -= 1;
                if depth == 0 {
                    return Some(index);
                }
            }
            _ => {}
        }
        if depth == 1 && !angle && index > start {
            if byte.is_ascii_whitespace() {
                if destination_started {
                    after_destination = true;
                }
            } else {
                destination_started = true;
            }
        }
    }
    None
}

fn parse_destination(source: &str, start: usize, end: usize) -> Option<(String, usize, usize)> {
    if start >= end {
        return Some((String::new(), start, start));
    }
    let bytes = source.as_bytes();
    if bytes[start] == b'<' {
        let mut cursor = start + 1;
        while cursor < end && bytes[cursor] != b'>' {
            cursor += 1;
        }
        if cursor == end {
            return None;
        }
        return Some((unescape(&source[start + 1..cursor]), start + 1, cursor));
    }
    let mut cursor = start;
    let mut depth = 0;
    let mut escaped = false;
    while cursor < end {
        let byte = bytes[cursor];
        if escaped {
            escaped = false;
        } else if byte == b'\\' {
            escaped = true;
        } else if byte == b'(' {
            depth += 1;
        } else if byte == b')' {
            depth -= 1;
        } else if byte.is_ascii_whitespace() && depth == 0 {
            break;
        }
        cursor += 1;
    }
    Some((unescape(&source[start..cursor]), start, cursor))
}

fn scan_body_links(
    context: &Context<'_>,
    start_line: usize,
    end_line: usize,
    links: &mut Vec<Link>,
) {
    let mut fence: Option<Fence> = None;
    for line_index in start_line..end_line {
        let raw = context.line_content(line_index);
        if let Some(open) = fence {
            if let Some((character, length, only_whitespace)) = fence_marker(raw)
                && character == open.character
                && length >= open.length
                && only_whitespace
            {
                fence = None;
            }
            continue;
        }
        if let Some((character, length, _)) = fence_marker(raw) {
            fence = Some(Fence { character, length });
            continue;
        }
        let line = &context.lines[line_index];
        let source = &context.source[line.start..line.content_end];
        let bytes = source.as_bytes();
        let mut index = 0;
        while index < bytes.len() {
            if bytes[index] == b'\\' && index + 1 < bytes.len() && escapable(bytes[index + 1]) {
                index += 2;
                continue;
            }
            if bytes[index] == b'`' {
                if let Some(after) = code_span_end(source, index) {
                    index = after;
                } else {
                    index += backtick_run(bytes, index);
                }
                continue;
            }
            if bytes[index] == b'!'
                && bytes.get(index + 1) == Some(&b'[')
                && let Some(image) = inline_link(context, line.start, line.content_end, index + 1)
            {
                index = image.after;
                continue;
            }
            if bytes[index] == b'['
                && let Some(link) = inline_link(context, line.start, line.content_end, index)
            {
                index = link.after;
                links.push(link.link);
                continue;
            }
            index += 1;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kanban_dates_use_the_real_calendar() {
        assert!(IsoDate::parse("2024-02-29").is_some());
        assert!(IsoDate::parse("2026-02-29").is_none());
        assert!(IsoDate::parse("2000-02-29").is_some());
        assert!(IsoDate::parse("1900-02-29").is_none());
        assert!(IsoDate::parse("2026-04-31").is_none());
        assert!(IsoDate::parse("2026-1-01").is_none());
        assert!(IsoDate::parse("0000-01-01").is_none());
    }

    #[test]
    fn kanban_plain_markdown_is_not_implicitly_writable() {
        let source = "# Notes\n\n| a | b |\n| - | - |\n| 1 | 2 |\n";
        let doc = parse_board(source);
        assert!(!doc.capabilities.writable);
        assert!(!doc.capabilities.read_only);
        assert!(doc.columns.is_empty());
        assert_eq!(doc.to_source(), source);
    }

    #[test]
    fn kanban_an_unterminated_opening_delimiter_is_markdown() {
        let source = "---\n## Column\n- [ ] Card\n";
        let doc = parse_board(source);
        assert!(doc.frontmatter.is_none());
        assert_eq!(doc.columns.len(), 1);
        assert_eq!(doc.to_source(), source);
    }

    #[test]
    fn kanban_an_empty_explicit_board_can_accept_cards() {
        let source = "---\nboard_version: 1\n---\n## Empty\n";
        let doc = parse_board(source);
        assert!(doc.capabilities.writable);
        assert_eq!(doc.columns[0].title, "Empty");
    }

    #[test]
    fn kanban_link_destination_spans_are_absolute_utf8_offsets() {
        let doc = parse_board("## é\n- [ ] [](y)\n");
        let link = &doc.columns[0].cards[0].links[0];
        assert_eq!(doc.slice(link.destination_span), "y");
        assert_eq!(link.destination_span.lines.start, 2);
    }

    #[test]
    fn kanban_nested_frontmatter_is_not_a_policy_override() {
        let doc =
            parse_board("---\nmeta:\n  board_version: 1\n  read_only: false\n---\n## Empty\n");
        assert!(!doc.capabilities.writable);
        assert_eq!(doc.diagnostics.len(), 2);
        assert!(
            doc.diagnostics
                .iter()
                .all(|diagnostic| diagnostic.code == "malformed_frontmatter")
        );
    }

    #[test]
    fn kanban_unmatched_backtick_runs_stay_literal_without_splitting() {
        let doc = parse_board("## C\n- [ ] `` @alice `\n");
        let card = &doc.columns[0].cards[0];
        assert_eq!(card.title, "``");
        assert_eq!(card.assignees, ["alice"]);
    }

    #[test]
    fn kanban_apostrophes_do_not_open_link_or_frontmatter_quotes() {
        let doc = parse_board(
            "## Links\n- [ ] [see](https://example.com/it's) [two]( https://example.com/it's)\n",
        );
        assert_eq!(doc.columns[0].cards[0].links.len(), 2);
        let frontmatter = parse_board("---\ncustom: don't # comment\n---\n");
        let field = &frontmatter.frontmatter.unwrap().fields[0];
        assert_eq!(field.raw_value, "don't");
        assert_eq!(field.value, FieldValue::Text("don't".to_string()));
        let bracket = parse_board("## C\n- [ ] Title [x:don't]\n");
        assert_eq!(
            bracket.columns[0].cards[0].fields[0].value,
            FieldValue::Text("don't".to_string())
        );
        let malformed = parse_board("## C\n- [ ] Title [x:a\"b c\"]\n");
        assert!(malformed.columns[0].cards[0].fields.is_empty());
    }

    #[test]
    fn kanban_images_are_skipped_as_one_source_construct() {
        let doc = parse_board("## C\n- [ ] ![alt [status:done] [x](y)](img.png)\n");
        let card = &doc.columns[0].cards[0];
        assert_eq!(card.status, Status::Open);
        assert_eq!(card.title, "![alt [status:done] [x](y)](img.png)");
        assert!(card.fields.is_empty());
        assert!(card.links.is_empty());
    }

    #[test]
    fn kanban_priority_sigils_reject_dots() {
        let doc = parse_board("## C\n- [ ] Fix !v1.2\n");
        let card = &doc.columns[0].cards[0];
        assert_eq!(card.priority, None);
        assert_eq!(card.title, "Fix !v1.2");
        let bracket = parse_board("## C\n- [ ] Fix [priority:v1.2]\n");
        let card = &bracket.columns[0].cards[0];
        assert_eq!(card.priority, None);
        assert_eq!(card.title, "Fix [priority:v1.2]");
    }

    #[test]
    fn kanban_whitespace_only_lines_are_interstitial_not_card_bodies() {
        let doc = parse_board("## C\n- [ ] A\n  \n- [ ] B\n");
        let card = &doc.columns[0].cards[0];
        assert!(card.body_span.is_none());
        assert_eq!(doc.slice(card.span), "- [ ] A\n");
    }

    #[test]
    fn kanban_nested_and_unclosed_frontmatter_scalars_are_malformed() {
        for source in [
            "---\nouter: inner: value\n---\n",
            "---\ncustom: \"\n---\n",
            "---\ncustom: '\n---\n",
        ] {
            let doc = parse_board(source);
            assert_eq!(doc.diagnostics.len(), 1, "{source:?}");
            assert_eq!(doc.diagnostics[0].code, "malformed_frontmatter");
        }
    }

    #[test]
    fn kanban_whitespace_only_frontmatter_values_do_not_invert_spans() {
        let source = "---\nread_only: \t\n---\n## C\n- [ ] Card\n";
        let doc = parse_board(source);
        assert_eq!(doc.diagnostics.len(), 1);
        assert_eq!(doc.diagnostics[0].code, "invalid_boolean");
        assert_eq!(doc.to_source(), source);
    }

    #[test]
    fn kanban_escaped_bracket_values_and_images_keep_their_meaning() {
        let source = "## C\n- [ ] Title [x-note:\"a\\]b\"] [x-path:a\\]b] ![alt](image.png)\n";
        let doc = parse_board(source);
        let card = &doc.columns[0].cards[0];
        assert_eq!(card.fields[0].value, FieldValue::Text("a]b".to_string()));
        assert_eq!(card.fields[1].value, FieldValue::Text("a]b".to_string()));
        assert_eq!(card.links.len(), 0, "an image is not an inline link");
        assert_eq!(doc.to_source(), source);
    }

    #[test]
    fn kanban_oversize_input_is_retained_without_structural_allocation() {
        let source = "x".repeat(MAX_BOARD_BYTES + 1);
        let doc = parse_board(&source);
        assert_eq!(doc.to_source().len(), MAX_BOARD_BYTES + 1);
        assert!(!doc.capabilities.writable);
        assert!(doc.capabilities.read_only);
        assert_eq!(doc.diagnostics.len(), 1);
        assert_eq!(doc.diagnostics[0].code, "too_large");
    }
}
