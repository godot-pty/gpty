use gpty_core::kanban::{
    CardDraft, CardPosition, CardUpdate, DetailEdit, IsoDate, Status, create_board,
    create_board_with_index, create_card, create_column, delete_card, delete_column, load_board,
    load_board_with_index, move_card, rename_column, reorder_card, update_card,
};
use std::fs;
use std::path::{Path, PathBuf};
use tempfile::TempDir;

fn root(source: &str) -> (TempDir, String) {
    let guard = tempfile::tempdir().unwrap();
    fs::write(guard.path().join("active.board"), source).unwrap();
    let root = guard.path().to_string_lossy().into_owned();
    (guard, root)
}

fn path(root: &str, rel: &str) -> PathBuf {
    Path::new(root).join(rel)
}

fn position(column: usize, card: usize) -> CardPosition {
    CardPosition { column, card }
}

#[test]
fn kanban_update_rewrites_only_title_status_and_body_spans() {
    let source = "---\nboard_version: 1\ncustom: \"keep # this\"\n---\n## Backlog  \n- [ ] First @alice #old [x-keep:\"a b\"] [detail:old.md#x]\n  old body\n\ninterstitial\n## Done\n- [x] Last\n";
    let (_guard, root) = root(source);
    let loaded = load_board(&root, "active.board").unwrap();
    let updated = update_card(
        &loaded,
        position(0, 0),
        CardUpdate {
            title: Some("Plain @title".to_string()),
            status: Some(Status::Done),
            body: Some("new\nline".to_string()),
            ..CardUpdate::default()
        },
    )
    .unwrap();
    let expected = "---\nboard_version: 1\ncustom: \"keep # this\"\n---\n## Backlog  \n- [x] Plain \\@title @alice #old [x-keep:\"a b\"] [detail:old.md#x]\n  new\n  line\n\ninterstitial\n## Done\n- [x] Last\n";
    assert_eq!(updated.doc.to_source(), expected);
    assert_eq!(
        fs::read_to_string(path(&root, "active.board")).unwrap(),
        expected
    );
    assert!(updated.stamp != loaded.stamp);
    assert_eq!(updated.doc.columns[0].cards[0].title, "Plain @title");
    assert_eq!(updated.doc.columns[0].cards[0].status, Status::Done);
    assert!(updated.doc.columns[0].cards[0].fields.iter().any(|field| {
        field.key == "x-keep" && updated.doc.slice(field.span) == "[x-keep:\"a b\"]"
    }));
}

#[test]
fn kanban_move_and_reorder_preserve_interstitial_bytes() {
    let source = "## A\n- [ ] One\n- [>] Two\n\nkeep exactly\n## B\n- [x] Three";
    let (_guard, root) = root(source);
    let loaded = load_board(&root, "active.board").unwrap();
    let moved = move_card(&loaded, position(0, 0), 1, 1).unwrap();
    assert_eq!(
        moved.doc.to_source(),
        "## A\n- [>] Two\n\nkeep exactly\n## B\n- [x] Three\n- [ ] One\n"
    );
    let reordered = reorder_card(&moved, 0, 0, 0).unwrap();
    assert_eq!(reordered.doc.to_source(), moved.doc.to_source());
    let reordered = move_card(&reordered, position(1, 1), 0, 0).unwrap();
    assert_eq!(
        reordered.doc.to_source(),
        "## A\n- [ ] One\n- [>] Two\n\nkeep exactly\n## B\n- [x] Three\n"
    );
}

#[test]
fn kanban_create_update_delete_and_column_operations_round_trip() {
    let (_guard, root) = root("## A\n- [ ] Existing\n");
    let loaded = load_board(&root, "active.board").unwrap();
    let draft = CardDraft {
        title: "New #card".to_string(),
        status: Status::InProgress,
        assignees: vec!["alice".to_string()],
        tags: vec!["core".to_string(), "rust".to_string()],
        priority: Some("high".to_string()),
        due: Some(IsoDate {
            year: 2026,
            month: 12,
            day: 29,
        }),
        start: Some(IsoDate {
            year: 2026,
            month: 12,
            day: 28,
        }),
        completed: None,
        detail: Some("details/core.md#core-61".to_string()),
        body: "draft body".to_string(),
    };
    let created = create_card(&loaded, 0, 1, draft).unwrap();
    assert_eq!(created.doc.columns[0].cards.len(), 2);
    let card = &created.doc.columns[0].cards[1];
    assert_eq!(card.title, "New #card");
    assert_eq!(card.assignees, ["alice"]);
    assert_eq!(card.tags, ["core", "rust"]);
    assert_eq!(card.priority.as_deref(), Some("high"));
    assert_eq!(
        card.due.map(|date| date.to_string()).as_deref(),
        Some("2026-12-29"),
        "{}",
        created.doc.to_source()
    );
    assert_eq!(
        card.start.map(|date| date.to_string()).as_deref(),
        Some("2026-12-28"),
        "{}",
        created.doc.to_source()
    );
    assert_eq!(card.detail.as_deref(), Some("details/core.md#core-61"));

    let updated = update_card(
        &created,
        position(0, 1),
        CardUpdate {
            assignees: Some(Vec::new()),
            tags: Some(vec!["new".to_string()]),
            priority: Some(None),
            detail: Some(None),
            ..CardUpdate::default()
        },
    )
    .unwrap();
    let card = &updated.doc.columns[0].cards[1];
    assert!(card.assignees.is_empty());
    assert_eq!(card.tags, ["new"]);
    assert_eq!(card.priority, None);
    assert_eq!(card.detail, None);
    assert!(!updated.doc.to_source().contains("[x-"));
    assert!(updated.doc.to_source().contains("[start:2026-12-28]"));

    let with_column = create_column(&updated, 1, "Done").unwrap();
    assert_eq!(with_column.doc.columns[1].title, "Done");
    let renamed = rename_column(&with_column, 1, "Finished").unwrap();
    assert_eq!(renamed.doc.columns[1].title, "Finished");
    let deleted = delete_card(&renamed, position(0, 1)).unwrap();
    assert_eq!(deleted.doc.columns[0].cards.len(), 1);
    let deleted = delete_column(&deleted, 1).unwrap();
    assert_eq!(deleted.doc.columns.len(), 1);
    assert_eq!(deleted.doc.to_source(), "## A\n- [ ] Existing\n");
    assert_eq!(
        fs::read_to_string(path(&root, "active.board")).unwrap(),
        deleted.doc.to_source()
    );
}

#[test]
fn kanban_conflicts_and_non_regular_files_never_overwrite() {
    let (_guard, root) = root("## A\n- [ ] Original\n");
    let loaded = load_board(&root, "active.board").unwrap();
    fs::write(path(&root, "active.board"), "## A\n- [ ] External edit\n").unwrap();
    let error = delete_card(&loaded, position(0, 0)).unwrap_err();
    assert_eq!(error.code(), "conflict");
    assert_eq!(
        fs::read_to_string(path(&root, "active.board")).unwrap(),
        "## A\n- [ ] External edit\n"
    );

    fs::create_dir(path(&root, "directory.board")).unwrap();
    assert_eq!(
        load_board(&root, "directory.board").unwrap_err().code(),
        "not_regular"
    );
    assert_eq!(
        load_board(&root, "missing.board").unwrap_err().code(),
        "not_found"
    );
}

#[cfg(unix)]
#[test]
fn kanban_symlink_escape_is_refused_without_touching_the_target() {
    let (_guard, root) = root("## A\n- [ ] Inside\n");
    let outside = tempfile::tempdir().unwrap();
    let target = outside.path().join("outside.board");
    fs::write(&target, "## A\n- [ ] Outside\n").unwrap();
    std::os::unix::fs::symlink(&target, path(&root, "escape.board")).unwrap();
    assert_eq!(
        load_board(&root, "escape.board").unwrap_err().code(),
        "outside"
    );
    assert_eq!(fs::read_to_string(target).unwrap(), "## A\n- [ ] Outside\n");
}

#[test]
fn kanban_create_board_is_exclusive_and_parent_contained() {
    let guard = tempfile::tempdir().unwrap();
    let root = guard.path().to_string_lossy().into_owned();
    let created = create_board(&root, "fresh.board").unwrap();
    assert!(created.doc.capabilities.writable);
    assert_eq!(created.doc.columns[0].title, "Backlog");
    assert_eq!(
        create_board(&root, "fresh.board").unwrap_err().code(),
        "exists"
    );
    assert_eq!(
        create_board(&root, "missing/child.board")
            .unwrap_err()
            .code(),
        "bad_path"
    );
    assert!(!path(&root, "missing").exists());
}

#[cfg(unix)]
#[test]
fn kanban_create_board_refuses_a_parent_symlinked_outside() {
    let guard = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let root = guard.path().to_string_lossy().into_owned();
    std::os::unix::fs::symlink(outside.path(), guard.path().join("linked")).unwrap();
    assert_eq!(
        create_board(&root, "linked/child.board")
            .unwrap_err()
            .code(),
        "outside"
    );
    assert!(!outside.path().join("child.board").exists());
}

#[test]
fn kanban_root_read_only_cannot_be_reenabled_but_detail_policy_is_independent() {
    let (_guard, root) = root(
        "---\nboard_version: 1\nread_only: false\ndetail_edit: full\n---\n## Child\n- [ ] Card\n",
    );
    fs::write(
        path(&root, "index.board"),
        "---\nboard_version: 1\nread_only: true\ndetail_edit: prose_only\n---\n## Root\n",
    )
    .unwrap();
    let loaded = load_board_with_index(&root, "active.board", "index.board").unwrap();
    assert!(loaded.read_only);
    assert_eq!(loaded.detail_edit, DetailEdit::ProseOnly);
    let before = fs::read_to_string(path(&root, "active.board")).unwrap();
    assert_eq!(
        delete_card(&loaded, position(0, 0)).unwrap_err().code(),
        "read_only"
    );
    assert_eq!(
        fs::read_to_string(path(&root, "active.board")).unwrap(),
        before
    );
    assert_eq!(
        move_card(&loaded, position(0, 0), 0, 0).unwrap_err().code(),
        "read_only",
        "even a no-op mutation obeys the inherited refusal"
    );

    let child = create_board_with_index(&root, "new-child.board", "index.board");
    assert_eq!(child.unwrap_err().code(), "read_only");
    assert!(!path(&root, "new-child.board").exists());
}

#[test]
fn kanban_arbitrary_markdown_is_not_implicitly_mutable() {
    let (_guard, root) = root("# Plain\n\ntext\n");
    let loaded = load_board(&root, "active.board").unwrap();
    assert_eq!(
        create_column(&loaded, 0, "Converted").unwrap_err().code(),
        "not_board"
    );
    assert_eq!(
        fs::read_to_string(path(&root, "active.board")).unwrap(),
        "# Plain\n\ntext\n"
    );
}

#[test]
fn kanban_crlf_and_explicit_status_fields_round_trip_without_normalization() {
    let (_guard, root) = root("## A\r\n- [ ] One [status:open]\r\n## Empty");
    let loaded = load_board(&root, "active.board").unwrap();
    let updated = update_card(
        &loaded,
        position(0, 0),
        CardUpdate {
            status: Some(Status::Done),
            ..CardUpdate::default()
        },
    )
    .unwrap();
    assert!(
        updated
            .doc
            .to_source()
            .contains("- [ ] One [status:done]\r\n")
    );
    let created = create_card(
        &updated,
        1,
        0,
        CardDraft {
            title: "Second".to_string(),
            ..CardDraft::default()
        },
    )
    .unwrap();
    let source = created.doc.to_source();
    assert!(!source.replace("\r\n", "").contains('\n'), "{source:?}");
    assert!(source.ends_with("## Empty\r\n- [ ] Second\r\n"));
    assert_eq!(created.doc.columns[0].cards[0].status, Status::Done);
}

#[test]
fn kanban_empty_titles_and_unterminated_bodies_keep_token_boundaries() {
    let (_guard, root) = root("## A\n- [ ] [status:open]\n");
    let loaded = load_board(&root, "active.board").unwrap();
    let updated = update_card(
        &loaded,
        position(0, 0),
        CardUpdate {
            title: Some("Fixed".to_string()),
            status: Some(Status::Done),
            assignees: Some(vec!["alice".to_string()]),
            ..CardUpdate::default()
        },
    )
    .unwrap();
    assert_eq!(
        updated.doc.to_source(),
        "## A\n- [ ] Fixed [status:done] @alice\n"
    );
    assert_eq!(updated.doc.columns[0].cards[0].assignees, ["alice"]);

    fs::write(path(&root, "active.board"), "## A\n- [ ] Card").unwrap();
    let loaded = load_board(&root, "active.board").unwrap();
    let updated = update_card(
        &loaded,
        position(0, 0),
        CardUpdate {
            body: Some("hello".to_string()),
            assignees: Some(vec!["alice".to_string()]),
            ..CardUpdate::default()
        },
    )
    .unwrap();
    assert_eq!(
        updated.doc.to_source(),
        "## A\n- [ ] Card @alice\n  hello\n"
    );
    assert!(updated.doc.columns[0].cards[0].body_span.is_some());
}

#[test]
fn kanban_body_writes_are_idempotent_and_reject_interior_blank_lines() {
    let (_guard, root) = root("## A\n- [ ] Card\n");
    let loaded = load_board(&root, "active.board").unwrap();
    let updated = update_card(
        &loaded,
        position(0, 0),
        CardUpdate {
            body: Some("line\n".to_string()),
            ..CardUpdate::default()
        },
    )
    .unwrap();
    assert_eq!(updated.doc.to_source(), "## A\n- [ ] Card\n  line\n");
    let unchanged = update_card(
        &updated,
        position(0, 0),
        CardUpdate {
            body: Some("line\n".to_string()),
            ..CardUpdate::default()
        },
    )
    .unwrap();
    assert_eq!(unchanged.doc.to_source(), updated.doc.to_source());
    let error = update_card(
        &updated,
        position(0, 0),
        CardUpdate {
            body: Some("a\n\nb".to_string()),
            ..CardUpdate::default()
        },
    )
    .unwrap_err();
    assert_eq!(error.code(), "invalid_operation");
    assert_eq!(
        fs::read_to_string(path(&root, "active.board")).unwrap(),
        updated.doc.to_source()
    );
}

#[test]
fn kanban_exact_empty_task_lines_and_grouped_insertions_stay_cards() {
    let (_guard, root) = root("## A\n- [ ]\n- [ ] Other\n");
    let loaded = load_board(&root, "active.board").unwrap();
    let updated = update_card(
        &loaded,
        position(0, 0),
        CardUpdate {
            title: Some("Fixed".to_string()),
            ..CardUpdate::default()
        },
    )
    .unwrap();
    assert_eq!(updated.doc.columns[0].cards.len(), 2);
    assert_eq!(updated.doc.columns[0].cards[0].title, "Fixed");

    fs::write(path(&root, "active.board"), "## A\n- [ ] \n").unwrap();
    let loaded = load_board(&root, "active.board").unwrap();
    let updated = update_card(
        &loaded,
        position(0, 0),
        CardUpdate {
            title: Some("New".to_string()),
            status: Some(Status::Done),
            assignees: Some(vec!["alice".to_string()]),
            ..CardUpdate::default()
        },
    )
    .unwrap();
    let card = &updated.doc.columns[0].cards[0];
    assert_eq!(card.title, "New", "{}", updated.doc.to_source());
    assert_eq!(card.status, Status::Done);
    assert_eq!(card.assignees, ["alice"]);
}

#[test]
fn kanban_body_fences_cannot_absorb_later_columns() {
    let (_guard, root) = root("## A\n- [ ] One\n## B\n- [ ] Two\n");
    let loaded = load_board(&root, "active.board").unwrap();
    let error = update_card(
        &loaded,
        position(0, 0),
        CardUpdate {
            body: Some("```".to_string()),
            ..CardUpdate::default()
        },
    )
    .unwrap_err();
    assert_eq!(error.code(), "invalid_operation");
    assert_eq!(
        fs::read_to_string(path(&root, "active.board")).unwrap(),
        loaded.doc.to_source()
    );
    let updated = update_card(
        &loaded,
        position(0, 0),
        CardUpdate {
            body: Some("```\ncode\n\n```".to_string()),
            ..CardUpdate::default()
        },
    )
    .unwrap();
    assert_eq!(updated.doc.columns.len(), 2);
    assert_eq!(updated.doc.columns[1].cards[0].title, "Two");
    let cleaned = update_card(
        &updated,
        position(0, 0),
        CardUpdate {
            body: Some("clean".to_string()),
            ..CardUpdate::default()
        },
    )
    .unwrap();
    assert_eq!(cleaned.doc.columns.len(), 2);
    assert!(cleaned.doc.to_source().contains("## B\n- [ ] Two\n"));
}

#[test]
fn kanban_detail_values_escape_backslashes_and_quotes_losslessly() {
    let (_guard, root) = root("## A\n- [ ] Card\n");
    let mut loaded = load_board(&root, "active.board").unwrap();
    for value in ["dir\\", "a\\@b", "\"quoted", "'abc", "'abc'"] {
        loaded = update_card(
            &loaded,
            position(0, 0),
            CardUpdate {
                detail: Some(Some(value.to_string())),
                ..CardUpdate::default()
            },
        )
        .unwrap();
        assert_eq!(
            loaded.doc.columns[0].cards[0].detail.as_deref(),
            Some(value)
        );
    }
}

#[test]
fn kanban_out_of_range_noop_moves_are_refused() {
    let (_guard, root) = root("## A\n- [ ] One\n");
    let loaded = load_board(&root, "active.board").unwrap();
    assert_eq!(
        reorder_card(&loaded, 0, 1, 1).unwrap_err().code(),
        "invalid_operation"
    );
    assert_eq!(
        reorder_card(&loaded, 42, 7, 7).unwrap_err().code(),
        "invalid_operation"
    );
}

#[test]
fn kanban_invalid_dates_are_refused_before_staging() {
    let (_guard, root) = root("## A\n- [ ] Card\n");
    let loaded = load_board(&root, "active.board").unwrap();
    let before = fs::read_to_string(path(&root, "active.board")).unwrap();
    let error = update_card(
        &loaded,
        position(0, 0),
        CardUpdate {
            due: Some(Some(IsoDate {
                year: 2026,
                month: 2,
                day: 29,
            })),
            ..CardUpdate::default()
        },
    )
    .unwrap_err();
    assert_eq!(error.code(), "invalid_operation");
    assert_eq!(
        fs::read_to_string(path(&root, "active.board")).unwrap(),
        before
    );
}

#[cfg(unix)]
#[test]
fn kanban_replacement_preserves_the_existing_mode() {
    use std::os::unix::fs::PermissionsExt;
    let (_guard, root) = root("## A\n- [ ] Card\n");
    let file = path(&root, "active.board");
    fs::set_permissions(&file, fs::Permissions::from_mode(0o640)).unwrap();
    let loaded = load_board(&root, "active.board").unwrap();
    rename_column(&loaded, 0, "Renamed").unwrap();
    assert_eq!(
        fs::metadata(file).unwrap().permissions().mode() & 0o777,
        0o640
    );
}
