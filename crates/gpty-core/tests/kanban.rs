use gpty_core::kanban::{DetailEdit, FieldValue, Status, parse_board};
use serde_json::Value;
use std::path::{Path, PathBuf};

fn fixture_dir() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/kanban")
}

fn text(value: &Value) -> &str {
    value.as_str().unwrap()
}

fn strings(value: Option<&Value>) -> Vec<&str> {
    value
        .and_then(Value::as_array)
        .map(|items| items.iter().map(text).collect())
        .unwrap_or_default()
}

#[test]
fn kanban_fixture_corpus_matches_contract_and_round_trips() {
    let corpus: Value =
        serde_json::from_str(&std::fs::read_to_string(fixture_dir().join("corpus.json")).unwrap())
            .unwrap();
    for case in corpus["cases"].as_array().unwrap() {
        let path = text(&case["path"]);
        let bytes = std::fs::read(fixture_dir().join(path)).unwrap();
        let source = std::str::from_utf8(&bytes).unwrap();
        let doc = parse_board(source);
        assert_eq!(doc.to_source().as_bytes(), bytes, "{path}: source bytes");
        assert_eq!(doc.board_version, 1, "{path}: board version");
        assert_eq!(
            doc.capabilities.read_only,
            case["read_only"].as_bool().unwrap(),
            "{path}: read-only"
        );
        let expected_detail = match text(&case["detail_edit"]) {
            "full" => DetailEdit::Full,
            "prose_only" => DetailEdit::ProseOnly,
            "read_only" => DetailEdit::ReadOnly,
            other => panic!("{path}: bad expected detail policy {other}"),
        };
        assert_eq!(doc.capabilities.detail_edit, expected_detail, "{path}");
        assert_eq!(
            doc.capabilities.writable,
            case["writable"].as_bool().unwrap(),
            "{path}: writable"
        );
        assert_eq!(
            doc.columns
                .iter()
                .map(|column| column.title.as_str())
                .collect::<Vec<_>>(),
            strings(case.get("columns")),
            "{path}: columns"
        );
        let cards: Vec<_> = doc
            .columns
            .iter()
            .flat_map(|column| column.cards.iter())
            .collect();
        let expected_cards = case["cards"].as_array().unwrap();
        assert_eq!(cards.len(), expected_cards.len(), "{path}: card count");
        for (card, expected) in cards.iter().zip(expected_cards) {
            let label = format!("{path}: {}", expected["title"].as_str().unwrap_or("card"));
            assert_eq!(card.title, text(&expected["title"]), "{label}");
            let status = match text(&expected["status"]) {
                "open" => Status::Open,
                "in_progress" => Status::InProgress,
                "blocked" => Status::Blocked,
                "done" => Status::Done,
                other => panic!("bad expected status {other}"),
            };
            assert_eq!(card.status, status, "{label}");
            assert_eq!(
                card.assignees,
                strings(expected.get("assignees")),
                "{label}"
            );
            assert_eq!(card.tags, strings(expected.get("tags")), "{label}");
            assert_eq!(
                card.priority.as_deref(),
                expected["priority"].as_str(),
                "{label}"
            );
            assert_eq!(
                card.due.as_ref().map(ToString::to_string).as_deref(),
                expected["due"].as_str(),
                "{label}"
            );
            assert_eq!(
                card.detail.as_deref(),
                expected["detail"].as_str(),
                "{label}"
            );
            let unknown: Vec<_> = card
                .fields
                .iter()
                .filter(|field| !field.known)
                .map(|field| {
                    (
                        field.key.as_str(),
                        doc.slice(field.span),
                        match &field.value {
                            FieldValue::Text(value) => value.as_str(),
                            other => panic!("{label}: unexpected unknown value {other:?}"),
                        },
                    )
                })
                .collect();
            let expected_unknown: Vec<_> = expected["unknown"]
                .as_array()
                .unwrap()
                .iter()
                .map(|field| {
                    (
                        text(&field["key"]),
                        text(&field["raw"]),
                        text(&field["value"]),
                    )
                })
                .collect();
            assert_eq!(unknown, expected_unknown, "{label}: unknown fields");
        }
        if path != "bounded-diagnostics.board" {
            assert_eq!(
                doc.diagnostics
                    .iter()
                    .map(|diagnostic| diagnostic.code)
                    .collect::<Vec<_>>(),
                strings(case.get("diagnostics")),
                "{path}: diagnostics"
            );
        }
        assert_eq!(
            doc.links().count(),
            case["links"].as_u64().unwrap() as usize,
            "{path}"
        );
    }
}

#[test]
fn kanban_spans_reproduce_their_exact_source_bytes_and_lines() {
    let corpus: Value =
        serde_json::from_str(&std::fs::read_to_string(fixture_dir().join("corpus.json")).unwrap())
            .unwrap();
    for case in corpus["cases"].as_array().unwrap() {
        let path = text(&case["path"]);
        let source = std::fs::read_to_string(fixture_dir().join(path)).unwrap();
        let doc = parse_board(&source);
        let mut spans = Vec::new();
        if let Some(frontmatter) = &doc.frontmatter {
            spans.push(frontmatter.span);
            spans.extend(frontmatter.fields.iter().map(|field| field.span));
        }
        for column in &doc.columns {
            spans.extend([column.span, column.heading_span, column.title_span]);
            for card in &column.cards {
                spans.extend([card.span, card.title_span, card.checkbox_span]);
                spans.extend(card.body_span);
                spans.extend(card.fields.iter().map(|field| field.span));
                for link in &card.links {
                    assert_eq!(doc.slice(link.label_span), link.label, "{path}: label");
                    assert_eq!(
                        doc.slice(link.destination_span),
                        link.destination,
                        "{path}: destination"
                    );
                    spans.extend([link.span, link.label_span, link.destination_span]);
                }
            }
        }
        for span in spans {
            assert!(span.bytes.start <= span.bytes.end, "{path}");
            assert!(span.bytes.end <= source.len(), "{path}");
            assert!(source.is_char_boundary(span.bytes.start), "{path}");
            assert!(source.is_char_boundary(span.bytes.end), "{path}");
            assert_eq!(
                doc.slice(span),
                &source[span.bytes.start..span.bytes.end],
                "{path}: {span:?}"
            );
            assert!(
                span.lines.start >= 1 && span.lines.start <= span.lines.end,
                "{path}"
            );
        }
    }
}

#[test]
fn kanban_diagnostics_have_a_hard_bound() {
    let source = std::fs::read_to_string(fixture_dir().join("bounded-diagnostics.board")).unwrap();
    let doc = parse_board(&source);
    assert_eq!(doc.diagnostics.len(), gpty_core::kanban::MAX_DIAGNOSTICS);
    assert!(doc.omitted_diagnostics > 0);
    assert!(doc.to_source().len() < gpty_core::kanban::MAX_BOARD_BYTES);
}
