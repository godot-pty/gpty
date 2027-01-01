//! Contained, stamped mutations of exactly one loaded board file.

use std::fmt;
use std::path::PathBuf;

use crate::file;

use super::{BoardDoc, Card, Column, DetailEdit, IsoDate, MAX_BOARD_BYTES, Status, parse_board};

const STARTER_BOARD: &str = "---\nboard_version: 1\n---\n## Backlog\n";

/// Nanosecond mtime and byte length of the loaded file. Unlike the vault's
/// JSON-facing microsecond stamp, this native API keeps full filesystem precision.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BoardStamp {
    pub mtime_ns: i64,
    pub size: u64,
}

impl BoardStamp {
    pub(crate) fn of(metadata: &std::fs::Metadata) -> Self {
        BoardStamp {
            mtime_ns: file::mtime_nanos(metadata),
            size: metadata.len(),
        }
    }
}

/// A bounded board load and the effective policy inherited from its optional
/// owning index. Mutations accept this identity rather than a caller-supplied
/// root/policy pair that could be substituted later.
#[derive(Debug, Clone)]
pub struct LoadedBoard {
    pub doc: BoardDoc,
    pub stamp: BoardStamp,
    pub path: String,
    pub read_only: bool,
    pub detail_edit: DetailEdit,
    pub(crate) root: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BoardError {
    BadRoot(String),
    BadPath(String),
    NotFound,
    Exists,
    Outside,
    NotRegular,
    TooLarge(usize),
    InvalidUtf8,
    Conflict,
    ReadOnly,
    NotBoard,
    InvalidOperation(String),
    BadFragment,
    MissingFragment,
    DuplicateFragment,
    AmbiguousFragment,
    ProtectedField,
    Io(String),
}

impl BoardError {
    pub fn code(&self) -> &'static str {
        match self {
            BoardError::BadRoot(_) => "bad_root",
            BoardError::BadPath(_) => "bad_path",
            BoardError::NotFound => "not_found",
            BoardError::Exists => "exists",
            BoardError::Outside => "outside",
            BoardError::NotRegular => "not_regular",
            BoardError::TooLarge(_) => "too_large",
            BoardError::InvalidUtf8 => "invalid_utf8",
            BoardError::Conflict => "conflict",
            BoardError::ReadOnly => "read_only",
            BoardError::NotBoard => "not_board",
            BoardError::InvalidOperation(_) => "invalid_operation",
            BoardError::BadFragment => "bad_fragment",
            BoardError::MissingFragment => "missing_fragment",
            BoardError::DuplicateFragment => "duplicate_fragment",
            BoardError::AmbiguousFragment => "ambiguous_fragment",
            BoardError::ProtectedField => "protected_field",
            BoardError::Io(_) => "io",
        }
    }
}

impl From<file::FsError> for BoardError {
    fn from(error: file::FsError) -> Self {
        match error {
            file::FsError::BadRoot(root) => BoardError::BadRoot(root),
            file::FsError::BadPath(path) => BoardError::BadPath(path),
            file::FsError::NotFound => BoardError::NotFound,
            file::FsError::Exists => BoardError::Exists,
            file::FsError::Conflict => BoardError::Conflict,
            file::FsError::Outside => BoardError::Outside,
            file::FsError::NotRegular => BoardError::NotRegular,
            file::FsError::TooLarge(size) => BoardError::TooLarge(size),
            file::FsError::InvalidUtf8 => BoardError::InvalidUtf8,
            file::FsError::Io(message) => BoardError::Io(message),
        }
    }
}

impl fmt::Display for BoardError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            BoardError::BadRoot(root) => write!(formatter, "not a board root: {root}"),
            BoardError::BadPath(path) => write!(formatter, "not a board path: {path}"),
            BoardError::NotFound => write!(formatter, "board not found"),
            BoardError::Exists => write!(formatter, "board destination already exists"),
            BoardError::Outside => write!(formatter, "board resolves outside its root"),
            BoardError::NotRegular => write!(formatter, "board is not a regular file"),
            BoardError::TooLarge(size) => {
                write!(
                    formatter,
                    "board is {size} bytes; the limit is {MAX_BOARD_BYTES}"
                )
            }
            BoardError::InvalidUtf8 => write!(formatter, "board is not valid UTF-8"),
            BoardError::Conflict => write!(formatter, "board changed since it was loaded"),
            BoardError::ReadOnly => write!(formatter, "board policy is read-only"),
            BoardError::NotBoard => write!(formatter, "Markdown is not a writable board"),
            BoardError::InvalidOperation(message) | BoardError::Io(message) => {
                write!(formatter, "{message}")
            }
            BoardError::BadFragment => write!(formatter, "invalid detail fragment"),
            BoardError::MissingFragment => write!(formatter, "detail heading not found"),
            BoardError::DuplicateFragment => write!(formatter, "duplicate detail heading"),
            BoardError::AmbiguousFragment => write!(formatter, "ambiguous detail heading"),
            BoardError::ProtectedField => write!(formatter, "protected detail field changed"),
        }
    }
}

impl std::error::Error for BoardError {}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CardPosition {
    pub column: usize,
    pub card: usize,
}

/// Card edits. `None` leaves a field unchanged; the nested option distinguishes
/// setting a scalar from clearing every occurrence of it.
#[derive(Debug, Clone, Default)]
pub struct CardUpdate {
    pub title: Option<String>,
    pub status: Option<Status>,
    pub body: Option<String>,
    pub assignees: Option<Vec<String>>,
    pub tags: Option<Vec<String>>,
    pub priority: Option<Option<String>>,
    pub due: Option<Option<IsoDate>>,
    pub start: Option<Option<IsoDate>>,
    pub completed: Option<Option<IsoDate>>,
    pub detail: Option<Option<String>>,
}

#[derive(Debug, Clone)]
pub struct CardDraft {
    pub title: String,
    pub status: Status,
    pub body: String,
    pub assignees: Vec<String>,
    pub tags: Vec<String>,
    pub priority: Option<String>,
    pub due: Option<IsoDate>,
    pub start: Option<IsoDate>,
    pub completed: Option<IsoDate>,
    pub detail: Option<String>,
}

impl Default for CardDraft {
    fn default() -> Self {
        CardDraft {
            title: String::new(),
            status: Status::Open,
            body: String::new(),
            assignees: Vec::new(),
            tags: Vec::new(),
            priority: None,
            due: None,
            start: None,
            completed: None,
            detail: None,
        }
    }
}

/// Load one board or board-structured Markdown document with a full-precision
/// stamp. Arbitrary Markdown remains readable but is not made writable.
pub fn load_board(root: &str, rel_path: &str) -> Result<LoadedBoard, BoardError> {
    load_one(root, rel_path)
}

/// Load a target and its owning root/index board. Both reads are bounded; the
/// inherited policy can only become more restrictive.
pub fn load_board_with_index(
    root: &str,
    rel_path: &str,
    index_rel_path: &str,
) -> Result<LoadedBoard, BoardError> {
    if rel_path == index_rel_path {
        return load_one(root, rel_path);
    }
    let index = load_one(root, index_rel_path)?;
    if !is_board(&index.doc) {
        return Err(BoardError::NotBoard);
    }
    let mut target = load_one(root, rel_path)?;
    target.read_only |= index.read_only;
    target.detail_edit = target.detail_edit.most_restrictive(index.detail_edit);
    Ok(target)
}

fn load_one(root: &str, rel_path: &str) -> Result<LoadedBoard, BoardError> {
    let path = board_path(root, rel_path)?;
    let real = file::resolve_inside(root, &path)?;
    let before = file::regular_metadata(&real)?;
    let source = file::read_regular_utf8(&real, MAX_BOARD_BYTES)?;
    let after = file::regular_metadata(&real)?;
    let stamp = BoardStamp::of(&before);
    if BoardStamp::of(&after) != stamp {
        return Err(BoardError::Conflict);
    }
    let doc = parse_board(&source);
    Ok(LoadedBoard {
        read_only: doc.capabilities.read_only,
        detail_edit: doc.capabilities.detail_edit,
        doc,
        stamp,
        path: rel_path.to_string(),
        root: root.to_string(),
    })
}

fn board_path(root: &str, rel_path: &str) -> Result<PathBuf, BoardError> {
    let root = file::root_path(root)?;
    let rel = file::relative_path(rel_path, &["board", "md"])?;
    Ok(root.join(rel))
}

fn is_board(doc: &BoardDoc) -> bool {
    doc.frontmatter.as_ref().is_some_and(|frontmatter| {
        frontmatter
            .fields
            .iter()
            .any(|field| field.key == "board_version")
    }) || doc.columns.iter().any(|column| !column.cards.is_empty())
}

/// Create the starter board without replacing any existing directory entry.
pub fn create_board(root: &str, rel_path: &str) -> Result<LoadedBoard, BoardError> {
    create_board_impl(root, rel_path)
}

/// Create a nested board only when its owning index permits board mutation.
pub fn create_board_with_index(
    root: &str,
    rel_path: &str,
    index_rel_path: &str,
) -> Result<LoadedBoard, BoardError> {
    let index = load_one(root, index_rel_path)?;
    if !is_board(&index.doc) {
        return Err(BoardError::NotBoard);
    }
    if index.read_only {
        return Err(BoardError::ReadOnly);
    }
    create_board_impl(root, rel_path)
}

fn create_board_impl(root: &str, rel_path: &str) -> Result<LoadedBoard, BoardError> {
    let path = board_path(root, rel_path)?;
    let Some(parent) = path.parent() else {
        return Err(BoardError::BadPath(rel_path.to_string()));
    };
    let parent = file::ensure_directory_inside(root, parent, rel_path)?;
    let Some(name) = path.file_name() else {
        return Err(BoardError::BadPath(rel_path.to_string()));
    };
    let path = parent.join(name);
    file::create_new(&path, STARTER_BOARD.as_bytes())?;
    load_one(root, rel_path)
}

/// Move a card to a final index in the destination column. The source removal
/// and destination insertion are the only changed spans.
pub fn move_card(
    board: &LoadedBoard,
    from: CardPosition,
    destination_column: usize,
    destination_index: usize,
) -> Result<LoadedBoard, BoardError> {
    mutate(board, |source| {
        let source_column = column(board, from.column)?;
        let card = card_at(board, from)?;
        let destination_len = column(board, destination_column)?.cards.len()
            - usize::from(from.column == destination_column);
        if destination_index > destination_len {
            return Err(invalid("destination card index is out of range"));
        }
        if from.column == destination_column && from.card == destination_index {
            return Ok(source.to_string());
        }
        let raw = board.doc.slice(card.span).to_string();
        let delete = card.span.bytes;
        let anchor = if from.column == destination_column {
            let remaining: Vec<&Card> = source_column
                .cards
                .iter()
                .enumerate()
                .filter(|(index, _)| *index != from.card)
                .map(|(_, card)| card)
                .collect();
            insertion_anchor(
                board.doc.to_source(),
                source_column,
                &remaining,
                destination_index,
            )
        } else {
            let destination = column(board, destination_column)?;
            let cards: Vec<&Card> = destination.cards.iter().collect();
            insertion_anchor(
                board.doc.to_source(),
                destination,
                &cards,
                destination_index,
            )
        };
        let mut updated = source.to_string();
        updated.replace_range(delete.start..delete.end, "");
        let anchor = if anchor > delete.end {
            anchor - (delete.end - delete.start)
        } else {
            anchor
        };
        let mut block = raw;
        if !block.ends_with(['\n', '\r']) {
            block.push_str(line_ending(source));
        }
        insert_block(&mut updated, anchor, &block, line_ending(source));
        Ok(updated)
    })
}

/// Reorder within one column using final card indices.
pub fn reorder_card(
    board: &LoadedBoard,
    column: usize,
    from: usize,
    to: usize,
) -> Result<LoadedBoard, BoardError> {
    move_card(board, CardPosition { column, card: from }, column, to)
}

/// Apply selected card field, title, status, and body edits without rendering
/// unrelated metadata or prose.
pub fn update_card(
    board: &LoadedBoard,
    position: CardPosition,
    update: CardUpdate,
) -> Result<LoadedBoard, BoardError> {
    mutate(board, |source| {
        let card = card_at(board, position)?.clone();
        let mut edits = Vec::new();
        if let Some(title) = update.title {
            validate_title(&title)?;
            let mut replacement = escape_title(title.trim());
            if card.title_span.bytes.start == card.checkbox_span.bytes.start + 5 {
                replacement.insert(0, ' ');
            }
            if card.title_span.bytes.start == card.title_span.bytes.end {
                replacement.push(' ');
            }
            edits.push(Edit {
                start: card.title_span.bytes.start,
                end: card.title_span.bytes.end,
                replacement,
            });
        }
        if let Some(status) = update.status {
            if let Some(field) = card.fields.iter().find(|field| field.key == "status") {
                edits.push(Edit {
                    start: field.span.bytes.start,
                    end: field.span.bytes.end,
                    replacement: format!("[status:{}]", status.as_str()),
                });
            } else {
                let marker = card.checkbox_span.bytes.start + 3;
                edits.push(Edit {
                    start: marker,
                    end: marker + 1,
                    replacement: status_marker(status).to_string(),
                });
            }
        }
        let after_task_line = after_line(source, card.span.bytes.start);
        let task_content_end = content_end(source, card.span.bytes.start);
        let mut unterminated_body = None;
        if let Some(body) = update.body {
            let replacement = render_body(&body, line_ending(source))?;
            match (card.body_span, replacement.is_empty()) {
                (Some(span), _) => edits.push(Edit {
                    start: span.bytes.start,
                    end: span.bytes.end,
                    replacement,
                }),
                (None, false) if after_task_line == task_content_end => {
                    unterminated_body = Some(replacement);
                }
                (None, false) => edits.push(Edit {
                    start: after_task_line,
                    end: after_task_line,
                    replacement,
                }),
                (None, true) => {}
            }
        }
        let mut appended = String::new();
        if let Some(assignees) = update.assignees {
            for assignee in &assignees {
                if !super::valid_assignee(assignee) {
                    return Err(invalid("invalid assignee"));
                }
            }
            remove_fields(&card, "assignee", &mut edits);
            for assignee in assignees {
                appended.push_str(&format!(" @{assignee}"));
            }
        }
        if let Some(tags) = update.tags {
            for tag in &tags {
                if !super::valid_tag(tag) {
                    return Err(invalid("invalid tag"));
                }
            }
            remove_fields(&card, "tag", &mut edits);
            for tag in tags {
                appended.push_str(&format!(" #{tag}"));
            }
        }
        update_scalar(
            &card,
            "priority",
            update.priority,
            |value| {
                if !super::valid_priority(value) {
                    return Err(invalid("invalid priority"));
                }
                Ok(format!("[priority:{value}]"))
            },
            &mut edits,
            &mut appended,
        )?;
        update_scalar(
            &card,
            "due",
            update.due,
            |value| {
                validate_date(value)?;
                Ok(format!("[due:{value}]"))
            },
            &mut edits,
            &mut appended,
        )?;
        update_scalar(
            &card,
            "start",
            update.start,
            |value| {
                validate_date(value)?;
                Ok(format!("[start:{value}]"))
            },
            &mut edits,
            &mut appended,
        )?;
        update_scalar(
            &card,
            "completed",
            update.completed,
            |value| {
                validate_date(value)?;
                Ok(format!("[completed:{value}]"))
            },
            &mut edits,
            &mut appended,
        )?;
        update_scalar(
            &card,
            "detail",
            update.detail,
            |value| {
                validate_detail(value)?;
                Ok(format!("[detail:{}]", bracket_value(value)))
            },
            &mut edits,
            &mut appended,
        )?;
        if let Some(body) = unterminated_body {
            appended.push_str(line_ending(source));
            appended.push_str(&body);
        }
        if !appended.is_empty() {
            edits.push(Edit {
                start: task_content_end,
                end: task_content_end,
                replacement: appended,
            });
        }
        apply_edits(source, edits)
    })
}

/// Insert a fully rendered draft at a final card index.
pub fn create_card(
    board: &LoadedBoard,
    column_index: usize,
    card_index: usize,
    draft: CardDraft,
) -> Result<LoadedBoard, BoardError> {
    mutate(board, |source| {
        validate_title(&draft.title)?;
        validate_draft(&draft)?;
        let column = column(board, column_index)?;
        if card_index > column.cards.len() {
            return Err(invalid("card index is out of range"));
        }
        let cards: Vec<&Card> = column.cards.iter().collect();
        let anchor = insertion_anchor(source, column, &cards, card_index);
        let mut updated = source.to_string();
        insert_block(
            &mut updated,
            anchor,
            &render_draft(&draft, line_ending(source))?,
            line_ending(source),
        );
        Ok(updated)
    })
}

pub fn delete_card(board: &LoadedBoard, position: CardPosition) -> Result<LoadedBoard, BoardError> {
    mutate(board, |source| {
        let card = card_at(board, position)?;
        let mut updated = source.to_string();
        updated.replace_range(card.span.bytes.start..card.span.bytes.end, "");
        Ok(updated)
    })
}

pub fn create_column(
    board: &LoadedBoard,
    column_index: usize,
    title: &str,
) -> Result<LoadedBoard, BoardError> {
    mutate(board, |source| {
        validate_column_title(title)?;
        if column_index > board.doc.columns.len() {
            return Err(invalid("column index is out of range"));
        }
        let anchor = board
            .doc
            .columns
            .get(column_index)
            .map_or(source.len(), |column| column.span.bytes.start);
        let mut block = String::new();
        if anchor == source.len() && !source.is_empty() && !source.ends_with(['\n', '\r']) {
            block.push_str(line_ending(source));
        }
        block.push_str("## ");
        block.push_str(title.trim());
        block.push_str(line_ending(source));
        let mut updated = source.to_string();
        updated.insert_str(anchor, &block);
        Ok(updated)
    })
}

pub fn rename_column(
    board: &LoadedBoard,
    column_index: usize,
    title: &str,
) -> Result<LoadedBoard, BoardError> {
    mutate(board, |source| {
        validate_column_title(title)?;
        let column = column(board, column_index)?;
        let mut updated = source.to_string();
        updated.replace_range(
            column.title_span.bytes.start..column.title_span.bytes.end,
            title.trim(),
        );
        Ok(updated)
    })
}

pub fn delete_column(board: &LoadedBoard, column_index: usize) -> Result<LoadedBoard, BoardError> {
    mutate(board, |source| {
        if board.doc.columns.len() == 1
            && !board.doc.frontmatter.as_ref().is_some_and(|frontmatter| {
                frontmatter
                    .fields
                    .iter()
                    .any(|field| field.key == "board_version")
            })
        {
            return Err(invalid(
                "deleting the last unversioned column would discard board identity",
            ));
        }
        let column = column(board, column_index)?;
        let mut updated = source.to_string();
        updated.replace_range(column.span.bytes.start..column.span.bytes.end, "");
        Ok(updated)
    })
}

fn mutate(
    board: &LoadedBoard,
    change: impl FnOnce(&str) -> Result<String, BoardError>,
) -> Result<LoadedBoard, BoardError> {
    if board.read_only {
        return Err(BoardError::ReadOnly);
    }
    if !board.doc.capabilities.writable {
        return Err(BoardError::NotBoard);
    }
    let real = current_real(board)?;
    let updated = change(board.doc.to_source())?;
    if updated == board.doc.to_source() {
        return Ok(board.clone());
    }
    if updated.len() > MAX_BOARD_BYTES {
        return Err(BoardError::TooLarge(updated.len()));
    }
    let doc = parse_board(&updated);
    if !doc.capabilities.writable {
        return Err(invalid("the edit would discard board identity"));
    }
    file::atomic_replace(&real, updated.as_bytes(), move |metadata| {
        BoardStamp::of(metadata) == board.stamp
    })?;
    let stamp = BoardStamp::of(&file::regular_metadata(&real)?);
    Ok(LoadedBoard {
        doc,
        stamp,
        path: board.path.clone(),
        read_only: board.read_only,
        detail_edit: board.detail_edit,
        root: board.root.clone(),
    })
}

fn current_real(board: &LoadedBoard) -> Result<PathBuf, BoardError> {
    let path = board_path(&board.root, &board.path)?;
    let real = file::resolve_inside(&board.root, &path)?;
    let metadata = file::regular_metadata(&real)?;
    if BoardStamp::of(&metadata) != board.stamp {
        return Err(BoardError::Conflict);
    }
    Ok(real)
}

fn column(board: &LoadedBoard, index: usize) -> Result<&Column, BoardError> {
    board
        .doc
        .columns
        .get(index)
        .ok_or_else(|| invalid("column index is out of range"))
}

fn card_at(board: &LoadedBoard, position: CardPosition) -> Result<&Card, BoardError> {
    column(board, position.column)?
        .cards
        .get(position.card)
        .ok_or_else(|| invalid("card index is out of range"))
}

fn invalid(message: &str) -> BoardError {
    BoardError::InvalidOperation(message.to_string())
}

fn line_ending(source: &str) -> &'static str {
    if source.contains("\r\n") {
        "\r\n"
    } else {
        "\n"
    }
}

fn after_line(source: &str, line_start: usize) -> usize {
    source[line_start..]
        .find('\n')
        .map_or(source.len(), |offset| line_start + offset + 1)
}

fn content_end(source: &str, line_start: usize) -> usize {
    let newline = source[line_start..]
        .find('\n')
        .map_or(source.len(), |offset| line_start + offset);
    if newline > line_start && source.as_bytes()[newline - 1] == b'\r' {
        newline - 1
    } else {
        newline
    }
}

fn insert_block(source: &mut String, anchor: usize, block: &str, ending: &str) {
    let needs_separator = anchor > 0 && !matches!(source.as_bytes()[anchor - 1], b'\n' | b'\r');
    source.insert_str(anchor, block);
    if needs_separator {
        source.insert_str(anchor, ending);
    }
}

fn insertion_anchor(source: &str, column: &Column, cards: &[&Card], index: usize) -> usize {
    cards.get(index).map_or_else(
        || {
            cards.last().map_or_else(
                || after_line(source, column.heading_span.bytes.start),
                |card| card.span.bytes.end,
            )
        },
        |card| card.span.bytes.start,
    )
}

#[derive(Debug)]
struct Edit {
    start: usize,
    end: usize,
    replacement: String,
}

fn apply_edits(source: &str, edits: Vec<Edit>) -> Result<String, BoardError> {
    let mut insertions = std::collections::BTreeMap::new();
    let mut coalesced = Vec::with_capacity(edits.len());
    for edit in edits {
        if edit.start == edit.end {
            insertions
                .entry(edit.start)
                .or_insert_with(String::new)
                .push_str(&edit.replacement);
        } else {
            coalesced.push(edit);
        }
    }
    coalesced.extend(insertions.into_iter().map(|(offset, replacement)| Edit {
        start: offset,
        end: offset,
        replacement,
    }));
    let mut edits = coalesced;
    edits.sort_by(|left, right| {
        left.start
            .cmp(&right.start)
            .then(left.end.cmp(&right.end))
            .reverse()
    });
    let mut previous_start = source.len().saturating_add(1);
    for edit in &edits {
        if edit.start > edit.end || edit.end > source.len() || edit.end > previous_start {
            return Err(invalid("overlapping card edit spans"));
        }
        if !source.is_char_boundary(edit.start) || !source.is_char_boundary(edit.end) {
            return Err(invalid("card edit is not on a UTF-8 boundary"));
        }
        previous_start = edit.start;
    }
    let mut updated = source.to_string();
    for edit in edits {
        updated.replace_range(edit.start..edit.end, &edit.replacement);
    }
    Ok(updated)
}

fn remove_fields(card: &Card, key: &str, edits: &mut Vec<Edit>) {
    edits.extend(
        card.fields
            .iter()
            .filter(|field| field.key == key)
            .map(|field| Edit {
                start: field.span.bytes.start,
                end: field.span.bytes.end,
                replacement: String::new(),
            }),
    );
}

fn update_scalar<T>(
    card: &Card,
    key: &str,
    update: Option<Option<T>>,
    render: impl FnOnce(&T) -> Result<String, BoardError>,
    edits: &mut Vec<Edit>,
    appended: &mut String,
) -> Result<(), BoardError> {
    let Some(update) = update else {
        return Ok(());
    };
    match update {
        Some(value) => {
            let replacement = render(&value)?;
            if let Some(field) = card.fields.iter().find(|field| field.key == key) {
                edits.push(Edit {
                    start: field.span.bytes.start,
                    end: field.span.bytes.end,
                    replacement,
                });
            } else {
                appended.push(' ');
                appended.push_str(&replacement);
            }
        }
        None => remove_fields(card, key, edits),
    }
    Ok(())
}

fn validate_title(title: &str) -> Result<(), BoardError> {
    if title.trim().is_empty() || title.contains(['\r', '\n']) {
        return Err(invalid("card title must be one non-empty line"));
    }
    Ok(())
}

fn validate_column_title(title: &str) -> Result<(), BoardError> {
    if title.trim().is_empty() || title.contains(['\r', '\n']) {
        return Err(invalid("column title must be one non-empty line"));
    }
    Ok(())
}

fn validate_detail(detail: &str) -> Result<(), BoardError> {
    if detail.is_empty() || detail.contains(['\r', '\n', '[', ']']) {
        return Err(invalid("detail must be one non-empty inline value"));
    }
    Ok(())
}

fn validate_draft(draft: &CardDraft) -> Result<(), BoardError> {
    if draft
        .assignees
        .iter()
        .any(|value| !super::valid_assignee(value))
        || draft.tags.iter().any(|value| !super::valid_tag(value))
        || draft
            .priority
            .as_deref()
            .is_some_and(|value| !super::valid_priority(value))
    {
        return Err(invalid("invalid card metadata"));
    }
    if let Some(detail) = &draft.detail {
        validate_detail(detail)?;
    }
    for date in [draft.due, draft.start, draft.completed]
        .into_iter()
        .flatten()
    {
        validate_date(&date)?;
    }
    Ok(())
}

fn validate_date(date: &IsoDate) -> Result<(), BoardError> {
    if super::IsoDate::parse(&date.to_string()) != Some(*date) {
        return Err(invalid("invalid ISO date"));
    }
    Ok(())
}

fn escape_title(title: &str) -> String {
    let mut escaped = String::with_capacity(title.len());
    for character in title.chars() {
        if matches!(character, '\\' | '@' | '#' | '!' | '[' | ']') {
            escaped.push('\\');
        }
        escaped.push(character);
    }
    escaped
}

fn bracket_value(value: &str) -> String {
    if value.chars().any(char::is_whitespace) || value.contains(['\\', '"', '\'']) {
        format!("\"{}\"", value.replace('\\', "\\\\").replace('"', "\\\""))
    } else {
        value.to_string()
    }
}

fn render_body(body: &str, ending: &str) -> Result<String, BoardError> {
    if body.is_empty() {
        return Ok(String::new());
    }
    let normalized = body.replace("\r\n", "\n").replace('\r', "\n");
    let normalized = normalized.trim_end_matches('\n');
    let mut rendered = String::new();
    let mut fence: Option<super::Fence> = None;
    for line in normalized.split('\n') {
        if let Some(open) = fence {
            if let Some((character, length, only_whitespace)) = super::fence_marker(line)
                && character == open.character
                && length >= open.length
                && only_whitespace
            {
                fence = None;
            }
        } else {
            if line.trim().is_empty() {
                return Err(invalid(
                    "interior blank body lines are interstitial Markdown, not a card body span",
                ));
            }
            if let Some((character, length, _)) = super::fence_marker(line) {
                fence = Some(super::Fence { character, length });
            }
        }
        rendered.push_str("  ");
        rendered.push_str(line);
        rendered.push_str(ending);
    }
    if fence.is_some() {
        return Err(invalid(
            "an unclosed body fence would absorb later board structure",
        ));
    }
    Ok(rendered)
}

fn render_draft(draft: &CardDraft, ending: &str) -> Result<String, BoardError> {
    let mut rendered = format!(
        "- [{}] {}",
        status_marker(draft.status),
        escape_title(draft.title.trim())
    );
    for assignee in &draft.assignees {
        rendered.push_str(&format!(" @{assignee}"));
    }
    for tag in &draft.tags {
        rendered.push_str(&format!(" #{tag}"));
    }
    if let Some(priority) = &draft.priority {
        rendered.push_str(&format!(" !{priority}"));
    }
    if let Some(date) = draft.due {
        rendered.push_str(&format!(" [due:{date}]"));
    }
    if let Some(date) = draft.start {
        rendered.push_str(&format!(" [start:{date}]"));
    }
    if let Some(date) = draft.completed {
        rendered.push_str(&format!(" [completed:{date}]"));
    }
    if let Some(detail) = &draft.detail {
        rendered.push_str(&format!(" [detail:{}]", bracket_value(detail)));
    }
    rendered.push_str(ending);
    rendered.push_str(&render_body(&draft.body, ending)?);
    Ok(rendered)
}

fn status_marker(status: Status) -> char {
    match status {
        Status::Open => ' ',
        Status::InProgress => '>',
        Status::Blocked => '!',
        Status::Done => 'x',
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::file::WriteFault;

    #[test]
    fn kanban_write_faults_leave_the_original_and_no_temporary_file() {
        for fault in [
            WriteFault::TempWrite,
            WriteFault::PermissionCopy,
            WriteFault::Rename,
        ] {
            let guard = tempfile::tempdir().unwrap();
            let root = guard.path().to_string_lossy().into_owned();
            let path = guard.path().join("active.board");
            let original = "## A\n- [ ] Card\n";
            std::fs::write(&path, original).unwrap();
            let loaded = load_board(&root, "active.board").unwrap();
            file::fail_next_write(fault);
            let error = rename_column(&loaded, 0, "Renamed").unwrap_err();
            assert_eq!(error.code(), "io", "{fault:?}");
            assert_eq!(
                std::fs::read_to_string(&path).unwrap(),
                original,
                "{fault:?}"
            );
            let temporary: Vec<_> = std::fs::read_dir(guard.path())
                .unwrap()
                .map(|entry| entry.unwrap().file_name())
                .filter(|name| name.to_string_lossy().starts_with(".gpty-write-"))
                .collect();
            assert!(temporary.is_empty(), "{fault:?}: {temporary:?}");
        }
    }
}
