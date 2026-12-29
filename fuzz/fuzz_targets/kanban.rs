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
});
