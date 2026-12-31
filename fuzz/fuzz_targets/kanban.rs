//! Versioned Kanban board lexer: arbitrary UTF-8 must either parse into
//! source-backed spans or produce bounded diagnostics, never panic.
#![no_main]
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let Ok(source) = std::str::from_utf8(data) else {
        return;
    };
    let doc = gpty_core::kanban::parse_board(source);
    assert_eq!(doc.to_source().as_bytes(), data);
    assert!(doc.diagnostics.len() <= gpty_core::kanban::MAX_DIAGNOSTICS);
    for column in &doc.columns {
        for card in &column.cards {
            assert!(source.is_char_boundary(card.span.bytes.start));
            assert!(source.is_char_boundary(card.span.bytes.end));
            let _ = doc.slice(card.span);
            for link in &card.links {
                let _ = doc.slice(link.span);
                let _ = doc.slice(link.label_span);
                let _ = doc.slice(link.destination_span);
            }
        }
    }

    // The mutation half starts from one valid board and one sentinel outside
    // its root. Any successful operation must leave the sentinel byte-exact.
    use gpty_core::kanban::{CardDraft, CardPosition, CardUpdate, Status};
    let guard = tempfile::tempdir().unwrap();
    let root = guard.path().join("root");
    std::fs::create_dir(&root).unwrap();
    let sentinel = guard.path().join("sentinel.board");
    std::fs::write(&sentinel, b"outside\n").unwrap();
    std::fs::write(root.join("active.board"), b"## A\n- [ ] One\n## B\n- [x] Two\n").unwrap();
    let root_name = root.to_string_lossy().into_owned();
    let loaded = gpty_core::kanban::load_board(&root_name, "active.board").unwrap();
    let title = data.iter().map(|byte| format!("{byte:02x}")).collect::<String>();
    let result = match data.first().unwrap_or(&0) % 4 {
        0 => gpty_core::kanban::update_card(
            &loaded,
            CardPosition { column: 0, card: 0 },
            CardUpdate {
                title: Some(title),
                status: Some(Status::Blocked),
                ..CardUpdate::default()
            },
        ),
        1 => gpty_core::kanban::move_card(&loaded, CardPosition { column: 0, card: 0 }, 1, 1),
        2 => gpty_core::kanban::create_card(
            &loaded,
            0,
            0,
            CardDraft { title, ..CardDraft::default() },
        ),
        _ => gpty_core::kanban::delete_card(&loaded, CardPosition { column: 0, card: 0 }),
    };
    if let Ok(mutated) = result {
        let on_disk = std::fs::read_to_string(root.join("active.board")).unwrap();
        assert_eq!(on_disk, mutated.doc.to_source());
        let reparsed = gpty_core::kanban::parse_board(&on_disk);
        assert_eq!(reparsed.to_source(), on_disk);
    }
    assert_eq!(std::fs::read(&sentinel).unwrap(), b"outside\n");
});
