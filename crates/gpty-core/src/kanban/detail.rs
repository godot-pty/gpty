//! Bounded, streaming reads and guarded writes of one Markdown heading section.

use std::io::{BufRead, BufReader, BufWriter, Write};
use std::path::{Path, PathBuf};

use crate::file;

use super::{
    BoardError, BoardStamp, ByteSpan, DetailEdit, LineSpan, LoadedBoard, SourceSpan, parse_board,
};

pub const MAX_DETAIL_PARENT_BYTES: usize = 64 * 1024 * 1024;
pub const MAX_DETAIL_SECTION_BYTES: usize = 2 * 1024 * 1024;
pub const MAX_DETAIL_FRAGMENT_BYTES: usize = 1024;
const MAX_DETAIL_FRONTMATTER_BYTES: usize = 64 * 1024;

/// One selected section, never the whole parent document.
#[derive(Debug, Clone)]
pub struct DetailSection {
    pub text: String,
    pub fragment: String,
    pub crlf: bool,
    pub stamp: BoardStamp,
    pub detail_edit: DetailEdit,
    pub span: SourceSpan,
}

#[derive(Debug)]
struct ScanSection {
    level: usize,
    text: String,
    span: SourceSpan,
}

#[derive(Debug)]
struct Inspection {
    real: PathBuf,
    stamp: BoardStamp,
    section: ScanSection,
    detail_edit: DetailEdit,
}

/// Read exactly one unique heading section with bounded streaming I/O.
pub fn detail_read(
    path: &str,
    root: &LoadedBoard,
    fragment: &str,
) -> Result<DetailSection, BoardError> {
    let inspection = inspect(path, root, fragment, None)?;
    let crlf = inspection.section.text.contains("\r\n");
    Ok(DetailSection {
        text: inspection.section.text,
        fragment: fragment.to_string(),
        crlf,
        stamp: inspection.stamp,
        detail_edit: inspection.detail_edit,
        span: inspection.section.span,
    })
}

/// Replace exactly one section through the shared streaming atomic writer.
pub fn detail_write(
    path: &str,
    root: &LoadedBoard,
    fragment: &str,
    expected_stamp: BoardStamp,
    replacement_section: &str,
) -> Result<DetailSection, BoardError> {
    if replacement_section.len() > MAX_DETAIL_SECTION_BYTES {
        return Err(BoardError::TooLarge(replacement_section.len()));
    }
    if replacement_section.is_empty() {
        return Err(invalid("replacement section must contain a heading"));
    }
    let inspection = inspect(path, root, fragment, Some(expected_stamp))?;
    if inspection.detail_edit == DetailEdit::ReadOnly {
        return Err(BoardError::ReadOnly);
    }
    let replacement_section: std::borrow::Cow<'_, str> =
        if inspection.section.text.ends_with('\n') && !replacement_section.ends_with('\n') {
            let ending = if inspection.section.text.ends_with("\r\n") {
                "\r\n"
            } else {
                "\n"
            };
            std::borrow::Cow::Owned(format!("{replacement_section}{ending}"))
        } else {
            std::borrow::Cow::Borrowed(replacement_section)
        };
    if replacement_section.len() > MAX_DETAIL_SECTION_BYTES {
        return Err(BoardError::TooLarge(replacement_section.len()));
    }
    let replacement_section = replacement_section.as_ref();
    let replacement_fragment = first_heading_fragment(replacement_section)
        .ok_or_else(|| invalid("replacement section must contain a heading"))?;
    if inspection.detail_edit == DetailEdit::ProseOnly {
        validate_prose_only(&inspection.section.text, replacement_section)?;
    }
    let span = inspection.section.span;
    let real = inspection.real;
    file::atomic_replace_with(
        &real,
        move |metadata| BoardStamp::of(metadata) == expected_stamp,
        |_temporary, output| {
            let writer = &mut BufWriter::new(output);
            stream_replacement(&real, span, replacement_section, writer)
        },
    )?;
    let stamp = BoardStamp::of(&file::regular_metadata(&real)?);
    let line_count = replacement_section.split_terminator('\n').count().max(1);
    Ok(DetailSection {
        text: replacement_section.to_string(),
        fragment: replacement_fragment,
        crlf: replacement_section.contains("\r\n"),
        stamp,
        detail_edit: inspection.detail_edit,
        span: SourceSpan {
            bytes: ByteSpan {
                start: span.bytes.start,
                end: span.bytes.start + replacement_section.len(),
            },
            lines: LineSpan {
                start: span.lines.start,
                end: span.lines.start + line_count - 1,
            },
        },
    })
}

fn inspect(
    path: &str,
    root: &LoadedBoard,
    fragment: &str,
    expected: Option<BoardStamp>,
) -> Result<Inspection, BoardError> {
    validate_fragment(fragment)?;
    let root_path = file::root_path(&root.root)?;
    let relative = file::relative_path(path, &["md"])?;
    let real = file::resolve_inside(&root.root, &root_path.join(relative))?;
    let before = file::regular_metadata(&real)?;
    if before.len() > MAX_DETAIL_PARENT_BYTES as u64 {
        return Err(BoardError::TooLarge(
            before.len().min(usize::MAX as u64) as usize
        ));
    }
    let stamp = BoardStamp::of(&before);
    if expected.is_some_and(|expected| expected != stamp) {
        return Err(BoardError::Conflict);
    }
    let (target_policy, frontmatter_end) = read_target_policy(&real)?;
    let section = scan_section(&real, fragment, frontmatter_end)?;
    let after = file::regular_metadata(&real)?;
    if BoardStamp::of(&after) != stamp {
        return Err(BoardError::Conflict);
    }
    Ok(Inspection {
        real,
        stamp,
        section,
        detail_edit: target_policy.most_restrictive(root.detail_edit),
    })
}

fn validate_fragment(fragment: &str) -> Result<(), BoardError> {
    if fragment.is_empty()
        || fragment.len() > MAX_DETAIL_FRAGMENT_BYTES
        || fragment.contains(['#', '/', '\\'])
        || fragment.chars().any(char::is_control)
    {
        return Err(BoardError::BadFragment);
    }
    Ok(())
}

/// Read only the closed frontmatter prefix to derive the target's own policy.
/// The second return value is the byte range the heading scanner must skip.
fn read_target_policy(path: &Path) -> Result<(DetailEdit, Option<usize>), BoardError> {
    let file = std::fs::File::open(path).map_err(|error| io_error("opening detail", error))?;
    let mut reader = BufReader::new(file);
    let mut prefix = String::new();
    let mut line = String::new();
    if read_utf8_line(&mut reader, &mut line)? == 0 || line_content(&line) != "---" {
        return Ok((DetailEdit::Full, None));
    }
    prefix.push_str(&line);
    loop {
        line.clear();
        if read_utf8_line(&mut reader, &mut line)? == 0 {
            // An unterminated delimiter is ordinary Markdown, not frontmatter.
            return Ok((DetailEdit::Full, None));
        }
        prefix.push_str(&line);
        if prefix.len() > MAX_DETAIL_FRONTMATTER_BYTES {
            return Err(invalid("detail frontmatter exceeds 64 KiB"));
        }
        if matches!(line_content(&line), "---" | "...") {
            let capabilities = parse_board(&prefix).capabilities;
            return Ok((capabilities.detail_edit, Some(prefix.len())));
        }
    }
}

#[derive(Clone, Copy)]
struct DetailFence {
    character: u8,
    length: usize,
}

fn scan_section(
    path: &Path,
    fragment: &str,
    frontmatter_end: Option<usize>,
) -> Result<ScanSection, BoardError> {
    let file = std::fs::File::open(path).map_err(|error| io_error("opening detail", error))?;
    let mut reader = BufReader::new(file);
    let mut offset = 0;
    let mut line_number = 0;
    let mut fence: Option<DetailFence> = None;
    let mut active: Option<ScanSection> = None;
    let mut found: Option<ScanSection> = None;
    let mut line = String::new();
    loop {
        line.clear();
        let read = read_utf8_line(&mut reader, &mut line)?;
        if read == 0 {
            break;
        }
        let start = offset;
        offset += read;
        line_number += 1;
        if offset > MAX_DETAIL_PARENT_BYTES {
            return Err(BoardError::TooLarge(offset));
        }
        if frontmatter_end.is_some_and(|end| start < end) {
            continue;
        }
        let content = line_content(&line);
        if let Some(open) = fence {
            append_section_line(&mut active, &line, line_number)?;
            let trimmed = content.trim();
            if trimmed.len() >= open.length && trimmed.bytes().all(|byte| byte == open.character) {
                fence = None;
            }
            continue;
        }
        if let Some(open) = detail_fence(content) {
            append_section_line(&mut active, &line, line_number)?;
            fence = Some(open);
            continue;
        }
        if let Some((level, title)) = heading(content) {
            if active
                .as_ref()
                .is_some_and(|section| level <= section.level)
            {
                finish_section(&mut active, &mut found, start, line_number - 1);
            }
            if heading_slug(title) == fragment {
                if let Some(existing) = active.as_ref().or(found.as_ref()) {
                    return Err(if existing.level == level {
                        BoardError::DuplicateFragment
                    } else {
                        BoardError::AmbiguousFragment
                    });
                }
                active = Some(ScanSection {
                    level,
                    text: String::new(),
                    span: SourceSpan {
                        bytes: ByteSpan { start, end: start },
                        lines: LineSpan {
                            start: line_number,
                            end: line_number,
                        },
                    },
                });
            }
        }
        append_section_line(&mut active, &line, line_number)?;
    }
    finish_section(&mut active, &mut found, offset, line_number);
    found.ok_or(BoardError::MissingFragment)
}

fn append_section_line(
    active: &mut Option<ScanSection>,
    line: &str,
    line_number: usize,
) -> Result<(), BoardError> {
    if let Some(section) = active {
        if section.text.len() + line.len() > MAX_DETAIL_SECTION_BYTES {
            return Err(BoardError::TooLarge(
                section.text.len().saturating_add(line.len()),
            ));
        }
        section.text.push_str(line);
        section.span.bytes.end += line.len();
        section.span.lines.end = line_number;
    }
    Ok(())
}

fn finish_section(
    active: &mut Option<ScanSection>,
    found: &mut Option<ScanSection>,
    end: usize,
    end_line: usize,
) {
    if let Some(mut section) = active.take() {
        section.span.bytes.end = end;
        section.span.lines.end = end_line;
        *found = Some(section);
    }
}

fn detail_fence(line: &str) -> Option<DetailFence> {
    let leading = line.len() - line.trim_start_matches(' ').len();
    if leading > 3 {
        return None;
    }
    let trimmed = &line[leading..];
    let character = *trimmed.as_bytes().first()?;
    if !matches!(character, b'`' | b'~') {
        return None;
    }
    let length = trimmed
        .as_bytes()
        .iter()
        .take_while(|&&byte| byte == character)
        .count();
    if length < 3 || (character == b'`' && trimmed[length..].contains('`')) {
        return None;
    }
    Some(DetailFence { character, length })
}

fn heading(line: &str) -> Option<(usize, &str)> {
    let level = line.bytes().take_while(|&byte| byte == b'#').count();
    if !(1..=6).contains(&level) || line.as_bytes().get(level) != Some(&b' ') {
        return None;
    }
    Some((level, line[level + 1..].trim()))
}

/// Same lowercase/punctuation/space rule as scripts/docs_rules.py.
fn heading_slug(heading: &str) -> String {
    heading
        .trim()
        .to_lowercase()
        .chars()
        .filter(|character| character.is_alphanumeric() || matches!(character, '_' | '-' | ' '))
        .map(|character| if character == ' ' { '-' } else { character })
        .collect()
}

fn first_heading_fragment(source: &str) -> Option<String> {
    let mut fence: Option<DetailFence> = None;
    for line in source.split_inclusive('\n') {
        let content = line_content(line);
        if let Some(open) = fence {
            let trimmed = content.trim();
            if trimmed.len() >= open.length && trimmed.bytes().all(|byte| byte == open.character) {
                fence = None;
            }
            continue;
        }
        if let Some(open) = detail_fence(content) {
            fence = Some(open);
            continue;
        }
        if let Some((_level, title)) = heading(content) {
            return Some(heading_slug(title));
        }
    }
    None
}

fn stream_replacement(
    real: &Path,
    span: SourceSpan,
    replacement: &str,
    output: &mut dyn Write,
) -> Result<(), file::FsError> {
    let file = std::fs::File::open(real)
        .map_err(|error| file::FsError::Io(format!("opening detail for replacement: {error}")))?;
    let mut reader = BufReader::new(file);
    let mut offset = 0;
    let mut replaced = false;
    let mut line = String::new();
    loop {
        line.clear();
        let read = read_utf8_line(&mut reader, &mut line).map_err(|error| match error {
            BoardError::InvalidUtf8 => file::FsError::InvalidUtf8,
            BoardError::TooLarge(size) => file::FsError::TooLarge(size),
            other => file::FsError::Io(other.to_string()),
        })?;
        if read == 0 {
            break;
        }
        let start = offset;
        offset += read;
        if offset > MAX_DETAIL_PARENT_BYTES {
            return Err(file::FsError::TooLarge(offset));
        }
        if start == span.bytes.start {
            output
                .write_all(replacement.as_bytes())
                .map_err(|error| file::FsError::Io(format!("writing detail section: {error}")))?;
            replaced = true;
        }
        if start < span.bytes.start || start >= span.bytes.end {
            output
                .write_all(line.as_bytes())
                .map_err(|error| file::FsError::Io(format!("streaming detail parent: {error}")))?;
        }
    }
    if !replaced || span.bytes.end > offset {
        return Err(file::FsError::Conflict);
    }
    output
        .flush()
        .map_err(|error| file::FsError::Io(format!("flushing detail replacement: {error}")))
}

fn validate_prose_only(original: &str, replacement: &str) -> Result<(), BoardError> {
    let original_lines: Vec<&str> = original.split_inclusive('\n').collect();
    let replacement_lines: Vec<&str> = replacement.split_inclusive('\n').collect();
    if original_lines.first() != replacement_lines.first()
        || original_lines
            .first()
            .and_then(|line| roadmap_id_heading(line_content(line)))
            != Some(2)
    {
        return Err(BoardError::ProtectedField);
    }
    if replacement_lines
        .iter()
        .skip(1)
        .any(|line| roadmap_id_slug_heading(line_content(line)))
    {
        return Err(BoardError::ProtectedField);
    }
    let original_title = original_lines
        .iter()
        .skip(1)
        .find(|line| !line_content(line).trim().is_empty())
        .and_then(|line| title_prefix(line_content(line)))
        .ok_or(BoardError::ProtectedField)?;
    let replacement_title = replacement_lines
        .iter()
        .skip(1)
        .find(|line| !line_content(line).trim().is_empty())
        .and_then(|line| title_prefix(line_content(line)))
        .ok_or(BoardError::ProtectedField)?;
    if original_title != replacement_title {
        return Err(BoardError::ProtectedField);
    }
    let original_commits: Vec<&str> = original_lines
        .iter()
        .filter(|line| line_content(line).starts_with("Commits:"))
        .copied()
        .collect();
    let replacement_commits: Vec<&str> = replacement_lines
        .iter()
        .filter(|line| line_content(line).starts_with("Commits:"))
        .copied()
        .collect();
    if original_commits != replacement_commits {
        return Err(BoardError::ProtectedField);
    }
    Ok(())
}

fn roadmap_id_heading(line: &str) -> Option<usize> {
    let (level, title) = heading(line)?;
    let (area, number) = title.split_once('-')?;
    let valid = !area.is_empty()
        && area.bytes().all(|byte| byte.is_ascii_uppercase())
        && !number.is_empty()
        && number.bytes().all(|byte| byte.is_ascii_digit());
    valid.then_some(level)
}

fn roadmap_id_slug_heading(line: &str) -> bool {
    heading(line).is_some_and(|(_level, title)| {
        let slug = heading_slug(title);
        slug.split_once('-').is_some_and(|(area, number)| {
            !area.is_empty()
                && area.bytes().all(|byte| byte.is_ascii_lowercase())
                && !number.is_empty()
                && number.bytes().all(|byte| byte.is_ascii_digit())
        })
    })
}

fn title_prefix(line: &str) -> Option<&str> {
    if !line.starts_with("**") || line.len() <= 5 {
        return None;
    }
    let end = line[2..].find("** - ")? + 2 + 5;
    (end > 7).then_some(&line[..end])
}

fn line_content(line: &str) -> &str {
    let without_lf = line.strip_suffix('\n').unwrap_or(line);
    without_lf.strip_suffix('\r').unwrap_or(without_lf)
}

fn read_utf8_line(reader: &mut impl BufRead, line: &mut String) -> Result<usize, BoardError> {
    reader.read_line(line).map_err(|error| {
        if error.kind() == std::io::ErrorKind::InvalidData {
            BoardError::InvalidUtf8
        } else {
            io_error("reading detail", error)
        }
    })
}

fn io_error(operation: &str, error: std::io::Error) -> BoardError {
    BoardError::Io(format!("{operation}: {error}"))
}

fn invalid(message: &str) -> BoardError {
    BoardError::InvalidOperation(message.to_string())
}
