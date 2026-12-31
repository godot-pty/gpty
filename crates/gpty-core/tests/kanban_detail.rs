use gpty_core::kanban::{DetailEdit, LoadedBoard, detail_read, detail_write, load_board};
use std::fs;
use std::path::{Path, PathBuf};
use tempfile::TempDir;

const INDEX: &str = "---\nboard_version: 1\n---\n## Index\n";
const PROSE_INDEX: &str =
    "---\nboard_version: 1\nread_only: true\ndetail_edit: prose_only\n---\n## Index\n";

fn fixture(index: &str, detail: &str) -> (TempDir, String, LoadedBoard) {
    let guard = tempfile::tempdir().unwrap();
    fs::write(guard.path().join("index.board"), index).unwrap();
    fs::write(guard.path().join("details.md"), detail).unwrap();
    let root = guard.path().to_string_lossy().into_owned();
    let loaded = load_board(&root, "index.board").unwrap();
    (guard, root, loaded)
}

fn path(root: &str, rel: &str) -> PathBuf {
    Path::new(root).join(rel)
}

fn prose_section(title: &str, body: &str) -> String {
    format!("## CORE-60\n\n**{title}** - separator\n\n{body}\n\nCommits: abc1234\n")
}

#[test]
fn kanban_detail_read_resolves_one_nested_section_without_returning_parent() {
    let parent = format!(
        "# Parent\n\n{}\n## CORE-61\n\n**Other** - untouched\n",
        prose_section("Title", "body\n### Nested\nnested")
    );
    let (_guard, _root, board) = fixture(INDEX, &parent);
    let section = detail_read("details.md", &board, "core-60").unwrap();
    assert_eq!(section.detail_edit, DetailEdit::Full);
    assert!(section.text.starts_with("## CORE-60\n"));
    assert!(section.text.contains("### Nested\nnested"));
    assert!(!section.text.contains("## CORE-61"));
    assert!(!section.text.contains("# Parent"));
    assert_eq!(section.fragment, "core-60");
    assert_eq!(section.span.lines.start, 3);
    assert_eq!(
        section.text.len(),
        section.span.bytes.end - section.span.bytes.start
    );
}

#[test]
fn kanban_detail_full_write_splices_only_the_selected_section() {
    let parent = format!(
        "prefix bytes\n{}## CORE-61\nsuffix bytes\n",
        prose_section("Title", "old")
    );
    let (_guard, root, board) = fixture(INDEX, &parent);
    let loaded = detail_read("details.md", &board, "core-60").unwrap();
    let replacement = prose_section("Title", "new prose");
    let written =
        detail_write("details.md", &board, "core-60", loaded.stamp, &replacement).unwrap();
    assert_eq!(written.text, replacement);
    assert_eq!(
        fs::read_to_string(path(&root, "details.md")).unwrap(),
        format!("prefix bytes\n{replacement}## CORE-61\nsuffix bytes\n")
    );
    assert_eq!(
        fs::read_to_string(path(&root, "index.board")).unwrap(),
        INDEX
    );
}

#[test]
fn kanban_detail_write_restores_the_section_terminator_before_a_heading() {
    let (_guard, root, board) = fixture(INDEX, "## CORE-60\nold\n## CORE-61\nnext\n");
    let loaded = detail_read("details.md", &board, "core-60").unwrap();
    let written = detail_write(
        "details.md",
        &board,
        "core-60",
        loaded.stamp,
        "## CORE-60\nnew",
    )
    .unwrap();
    assert_eq!(written.text, "## CORE-60\nnew\n");
    assert_eq!(
        fs::read_to_string(path(&root, "details.md")).unwrap(),
        "## CORE-60\nnew\n## CORE-61\nnext\n"
    );
    assert_eq!(
        detail_read("details.md", &board, "core-61").unwrap().text,
        "## CORE-61\nnext\n"
    );
}

#[test]
fn kanban_detail_prose_only_preserves_protected_lines_and_allows_prose() {
    let original = prose_section("Title", "old prose");
    let (_guard, root, board) = fixture(PROSE_INDEX, &original);
    let loaded = detail_read("details.md", &board, "core-60").unwrap();
    assert_eq!(loaded.detail_edit, DetailEdit::ProseOnly);
    let replacement = prose_section("Title", "new prose\nwith another paragraph")
        .replacen("**Title** - separator", "**Title** - changed suffix", 1)
        .trim_end()
        .to_string();
    let written =
        detail_write("details.md", &board, "core-60", loaded.stamp, &replacement).unwrap();
    let expected = format!("{replacement}\n");
    assert_eq!(written.text, expected);
    assert_eq!(
        fs::read_to_string(path(&root, "details.md")).unwrap(),
        expected
    );
}

#[test]
fn kanban_detail_prose_attacks_never_stage_a_write() {
    let original = prose_section("Title", "old prose")
        .replace("Commits: abc1234", "Commits: abc1234\nCommits: def5678");
    let attacks = [
        original.replacen("## CORE-60", "## CORE-61", 1),
        original.replacen("**Title** - ", "**Changed** - ", 1),
        original.replacen("Commits: abc1234", "Commits: deadbeef", 1),
        original.replace("Commits: abc1234\n", ""),
        format!("{original}## CORE-99\n"),
        format!("{original}## CORE 61\n"),
        format!("{original}## CORE-60!\n"),
        format!("{original}## core-61\n"),
        original.replace("old prose", "Commits: injected\nold prose"),
        original.replace(
            "Commits: abc1234\nCommits: def5678",
            "Commits: def5678\nCommits: abc1234",
        ),
    ];
    for replacement in attacks {
        let (_guard, root, board) = fixture(PROSE_INDEX, &original);
        let loaded = detail_read("details.md", &board, "core-60").unwrap();
        let error =
            detail_write("details.md", &board, "core-60", loaded.stamp, &replacement).unwrap_err();
        assert_eq!(error.code(), "protected_field", "{replacement}");
        assert_eq!(
            fs::read_to_string(path(&root, "details.md")).unwrap(),
            original
        );
        assert!(!fs::read_dir(&root).unwrap().any(|entry| {
            entry
                .unwrap()
                .file_name()
                .to_string_lossy()
                .starts_with(".gpty-write-")
        }));
    }
}

#[test]
fn kanban_detail_policy_combinations_are_effective_and_inherited() {
    let detail_read_only = "---\nboard_version: 1\nread_only: true\n---\n## CORE-60\n";
    let (_guard, _root, board) = fixture(INDEX, detail_read_only);
    assert_eq!(
        detail_read("details.md", &board, "core-60")
            .unwrap()
            .detail_edit,
        DetailEdit::ReadOnly
    );

    let detail_full =
        "---\nboard_version: 1\nread_only: true\ndetail_edit: full\n---\n## CORE-60\n";
    let (_guard, _root, board) = fixture(INDEX, detail_full);
    assert_eq!(
        detail_read("details.md", &board, "core-60")
            .unwrap()
            .detail_edit,
        DetailEdit::Full
    );

    let (_guard, _root, board) = fixture(PROSE_INDEX, detail_full);
    assert_eq!(
        detail_read("details.md", &board, "core-60")
            .unwrap()
            .detail_edit,
        DetailEdit::ProseOnly
    );

    let read_only_index = "---\nboard_version: 1\nread_only: true\n---\n## Index\n";
    let (_guard, root, board) = fixture(read_only_index, detail_full);
    let loaded = detail_read("details.md", &board, "core-60").unwrap();
    assert_eq!(loaded.detail_edit, DetailEdit::ReadOnly);
    assert_eq!(
        detail_write("details.md", &board, "core-60", loaded.stamp, detail_full)
            .unwrap_err()
            .code(),
        "read_only"
    );
    assert_eq!(
        fs::read_to_string(path(&root, "details.md")).unwrap(),
        detail_full
    );

    let detail_prose = "---\nboard_version: 1\ndetail_edit: prose_only\n---\n## CORE-60\n";
    let (_guard, _root, board) = fixture(INDEX, detail_prose);
    assert_eq!(
        detail_read("details.md", &board, "core-60")
            .unwrap()
            .detail_edit,
        DetailEdit::ProseOnly
    );

    let (_guard, _root, board) = fixture(INDEX, detail_full);
    let loaded = detail_read("details.md", &board, "core-60").unwrap();
    assert_eq!(
        detail_write("details.md", &board, "core-60", loaded.stamp, detail_full)
            .unwrap()
            .detail_edit,
        DetailEdit::Full
    );
}

#[test]
fn kanban_detail_root_identity_scopes_each_write_to_its_own_root() {
    let original = prose_section("Title", "old");
    let (_guard, root, board) = fixture(PROSE_INDEX, &original);
    assert_eq!(board.detail_edit, DetailEdit::ProseOnly);
    let other = tempfile::tempdir().unwrap();
    fs::write(other.path().join("index.board"), INDEX).unwrap();
    fs::write(other.path().join("details.md"), &original).unwrap();
    let other_root = load_board(&other.path().to_string_lossy(), "index.board").unwrap();
    let other_loaded = detail_read("details.md", &other_root, "core-60").unwrap();
    let replacement = prose_section("Title", "other root only");
    detail_write(
        "details.md",
        &other_root,
        "core-60",
        other_loaded.stamp,
        &replacement,
    )
    .unwrap();
    assert_eq!(
        fs::read_to_string(path(&root, "details.md")).unwrap(),
        original,
        "a write through another LoadedBoard cannot touch the original root"
    );
    assert_eq!(
        fs::read_to_string(other.path().join("details.md")).unwrap(),
        replacement
    );
}

#[test]
fn kanban_detail_duplicate_ambiguous_missing_and_escaping_fragments_are_bounded_errors() {
    let (_guard, _root, board) = fixture(INDEX, "## Same\n## Same\n");
    assert_eq!(
        detail_read("details.md", &board, "same")
            .unwrap_err()
            .code(),
        "duplicate_fragment"
    );
    let (_guard, _root, board) = fixture(INDEX, "## Same\n### Same\n");
    assert_eq!(
        detail_read("details.md", &board, "same")
            .unwrap_err()
            .code(),
        "ambiguous_fragment"
    );
    assert_eq!(
        detail_read("details.md", &board, "missing")
            .unwrap_err()
            .code(),
        "missing_fragment"
    );
    for fragment in ["", "../escape", "bad#fragment", "bad\nfragment"] {
        assert_eq!(
            detail_read("details.md", &board, fragment)
                .unwrap_err()
                .code(),
            "bad_fragment"
        );
    }
}

#[test]
fn kanban_detail_reads_beyond_two_mib_and_validates_split_utf8() {
    let mut parent = "a".repeat(3 * 1024 * 1024);
    parent.push('\n');
    let boundary = "x".repeat(8190);
    parent.push_str(&format!("{boundary}é\n{}", prose_section("Title", "small")));
    let (_guard, _root, board) = fixture(INDEX, &parent);
    let section = detail_read("details.md", &board, "core-60").unwrap();
    assert!(section.span.bytes.start > 2 * 1024 * 1024);
    assert!(section.text.contains("small"));
    let replacement = prose_section("Title", "streamed");
    detail_write("details.md", &board, "core-60", section.stamp, &replacement).unwrap();
    let on_disk = fs::read(path(&_root, "details.md")).unwrap();
    assert_eq!(
        &on_disk[..section.span.bytes.start],
        &parent.as_bytes()[..section.span.bytes.start]
    );
    assert_eq!(&on_disk[section.span.bytes.start..], replacement.as_bytes());
}

#[test]
fn kanban_detail_caps_parent_section_and_replacement() {
    let (_guard, _root, board) = fixture(INDEX, "small");
    let file = path(&_root, "details.md");
    fs::File::create(&file)
        .unwrap()
        .set_len(64 * 1024 * 1024 + 1)
        .unwrap();
    assert_eq!(
        detail_read("details.md", &board, "core-60")
            .unwrap_err()
            .code(),
        "too_large"
    );

    let oversized = format!("## CORE-60\n{}", "x".repeat(2 * 1024 * 1024));
    let (_guard, _root, board) = fixture(INDEX, &oversized);
    assert_eq!(
        detail_read("details.md", &board, "core-60")
            .unwrap_err()
            .code(),
        "too_large"
    );
    let (_guard, _root, board) = fixture(INDEX, &prose_section("Title", "body"));
    let loaded = detail_read("details.md", &board, "core-60").unwrap();
    let replacement = "x".repeat(2 * 1024 * 1024 + 1);
    assert_eq!(
        detail_write("details.md", &board, "core-60", loaded.stamp, &replacement)
            .unwrap_err()
            .code(),
        "too_large"
    );
}

#[test]
fn kanban_detail_rejects_invalid_utf8_anywhere_without_lossy_decode() {
    let (_guard, _root, board) = fixture(INDEX, "## CORE-60\nvalid\n");
    fs::write(path(&_root, "details.md"), b"## CORE-60\nvalid\n\xff").unwrap();
    assert_eq!(
        detail_read("details.md", &board, "core-60")
            .unwrap_err()
            .code(),
        "invalid_utf8"
    );
    fs::write(
        path(&_root, "details.md"),
        b"## CORE-60\nvalid\n\xf0\x9f\x9a",
    )
    .unwrap();
    assert_eq!(
        detail_read("details.md", &board, "core-60")
            .unwrap_err()
            .code(),
        "invalid_utf8"
    );
}

#[test]
fn kanban_detail_crlf_and_external_conflicts_preserve_source_identity() {
    let original = "## CORE-60\r\n\r\n**Title** - old\r\n\r\nbody\r\n";
    let (_guard, root, board) = fixture(INDEX, original);
    let loaded = detail_read("details.md", &board, "core-60").unwrap();
    assert!(loaded.crlf);
    let replacement = "## CORE-60\r\n\r\n**Title** - old\r\n\r\nchanged\r\n";
    let written = detail_write("details.md", &board, "core-60", loaded.stamp, replacement).unwrap();
    assert!(written.crlf);
    assert_eq!(
        fs::read_to_string(path(&root, "details.md")).unwrap(),
        replacement
    );
    let loaded = detail_read("details.md", &board, "core-60").unwrap();
    fs::write(
        path(&root, "details.md"),
        "## CORE-60\r\n\r\n**Title** - external\r\n",
    )
    .unwrap();
    let error = detail_write("details.md", &board, "core-60", loaded.stamp, original).unwrap_err();
    assert_eq!(error.code(), "conflict");
    assert_eq!(
        fs::read_to_string(path(&root, "details.md")).unwrap(),
        "## CORE-60\r\n\r\n**Title** - external\r\n"
    );
}

#[cfg(unix)]
#[test]
fn kanban_detail_symlink_escape_is_refused() {
    let (_guard, root, board) = fixture(INDEX, &prose_section("Title", "body"));
    let outside = tempfile::tempdir().unwrap();
    let target = outside.path().join("outside.md");
    fs::write(&target, "## CORE-60\noutside\n").unwrap();
    std::os::unix::fs::symlink(&target, path(&root, "escape.md")).unwrap();
    assert_eq!(
        detail_read("escape.md", &board, "core-60")
            .unwrap_err()
            .code(),
        "outside"
    );
    assert_eq!(fs::read_to_string(target).unwrap(), "## CORE-60\noutside\n");
}

#[test]
fn kanban_detail_replacement_cap_check_precedes_staging() {
    let original = prose_section("Title", "body");
    let (_guard, root, board) = fixture(INDEX, &original);
    let loaded = detail_read("details.md", &board, "core-60").unwrap();
    let replacement = format!("## CORE-60\n{}", "x".repeat(2 * 1024 * 1024));
    assert_eq!(
        detail_write("details.md", &board, "core-60", loaded.stamp, &replacement)
            .unwrap_err()
            .code(),
        "too_large"
    );
    assert_eq!(
        fs::read_to_string(path(&root, "details.md")).unwrap(),
        original
    );
}
