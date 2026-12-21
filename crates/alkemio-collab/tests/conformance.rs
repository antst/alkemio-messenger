// SPDX-License-Identifier: EUPL-1.2

use std::collections::BTreeMap;

use alkemio_collab::{
    board::{Board, index_between},
    memo::Memo,
};
use alkemio_domain::{
    MemoAttributes, MemoCommand, MemoMark, MemoMarkKind, MemoNode, MemoNodeKind, MemoPoint,
    MemoRun, MemoSegment, MemoSelection,
};
use serde_json::json;

const MEMO: &[u8] = include_bytes!("fixtures/memo.v1");
const BOARD: &[u8] = include_bytes!("fixtures/board.v1");
const MEMO_PEER: &[u8] = include_bytes!("fixtures/memo-peer.v1");
const BOARD_PEER: &[u8] = include_bytes!("fixtures/board-peer.v1");

fn point(offset: u32) -> MemoPoint {
    MemoPoint {
        segment: 0,
        cell: None,
        offset,
    }
}

fn range(anchor: u32, head: u32) -> MemoSelection {
    MemoSelection {
        anchor: point(anchor),
        head: point(head),
    }
}

fn node(kind: MemoNodeKind, depth: u32) -> MemoNode {
    MemoNode {
        kind,
        depth,
        attributes: MemoAttributes::default(),
        runs: vec![],
    }
}

fn write_fixture(name: &str, value: Vec<u8>) {
    if let Some(dir) = std::env::var_os("COLLAB_RUST_FIXTURES") {
        std::fs::write(std::path::Path::new(&dir).join(name), value).unwrap();
    }
}

#[test]
fn web_memo_projection_concurrent_edit_and_relative_position() {
    let mut native = Memo::default();
    let mut peer = Memo::default();
    for doc in [&mut native, &mut peer] {
        doc.apply(MEMO).unwrap();
    }
    let initial = native.snapshot();
    let [
        MemoSegment::Flow { flow },
        MemoSegment::Table { cells, .. },
        MemoSegment::Flow { .. },
    ] = initial.segments.as_slice()
    else {
        panic!("expected flow, table and trailing flow")
    };
    assert_eq!(
        flow.text,
        "Collaboration\nA😀B\u{2028}\u{fffc}Alkemio\nFour\nQuoted\none\u{2028}two\n"
    );
    assert_eq!(flow.paragraphs[2].list[0].start, 4);
    assert_eq!(flow.paragraphs[3].quote_depth, 1);
    assert_eq!(cells[0].flow.text, "Key\n");
    assert!(cells[0].header);
    let rel = serde_json::from_str(include_str!("fixtures/cursor.json")).unwrap();
    assert_eq!(native.resolve_position(&rel), Some(point(17)));
    let native_rel = native.relative_position(&point(17)).unwrap();
    assert_eq!(native.resolve_position(&native_rel), Some(point(17)));
    assert!(
        native
            .command(
                initial.revision,
                MemoCommand::Replace {
                    range: range(16, 16),
                    text: "bad".into()
                }
            )
            .is_err()
    );
    assert_eq!(native.snapshot(), initial);
    native
        .command(
            initial.revision,
            MemoCommand::Replace {
                range: range(17, 18),
                text: " Rust".into(),
            },
        )
        .unwrap();
    let native_update = native.encode();
    native.apply(MEMO_PEER).unwrap();
    peer.apply(MEMO_PEER).unwrap();
    peer.apply(&native_update).unwrap();
    assert_eq!(native.snapshot().segments, peer.snapshot().segments);
    assert!(native.markdown().contains("Collaboration web"));
    assert!(native.markdown().contains("Rust"));
    assert_eq!(native.resolve_position(&rel), Some(point(21)));
    assert!(!native.changes(&initial).patches.is_empty());
    write_fixture("memo-rust.v1", native.encode());
}

#[test]
fn schema_guard_is_atomic_and_undo_preserves_remote_edits() {
    let mut memo = Memo::default();
    let mut heading = node(MemoNodeKind::Heading, 0);
    heading.attributes.level = Some(7);
    let mut image = node(MemoNodeKind::Image, 1);
    image.attributes.src = Some("data:image/png;base64,eA==".into());
    let mut text = node(MemoNodeKind::Text, 1);
    text.runs.push(MemoRun {
        text: "Hello".into(),
        marks: vec![],
        attachment: None,
        attributes: MemoAttributes::default(),
    });
    let cases = [
        vec![heading],
        vec![
            node(MemoNodeKind::Table, 0),
            node(MemoNodeKind::Paragraph, 1),
        ],
        vec![node(MemoNodeKind::Paragraph, 0), image],
        vec![
            node(MemoNodeKind::TaskList, 0),
            node(MemoNodeKind::TaskItem, 1),
        ],
        vec![node(MemoNodeKind::Paragraph, 0), text.clone(), text],
        vec![
            node(MemoNodeKind::BulletList, 0),
            node(MemoNodeKind::ListItem, 1),
            node(MemoNodeKind::Heading, 2),
        ],
    ];
    let empty = memo.encode();
    for nodes in cases {
        assert!(
            memo.command(
                0,
                MemoCommand::Splice {
                    parent: vec![],
                    index: 0,
                    delete: 0,
                    nodes
                }
            )
            .is_err()
        );
        assert_eq!(empty, memo.encode());
    }
    memo.apply(MEMO).unwrap();
    memo.command(
        1,
        MemoCommand::Format {
            range: range(14, 17),
            mark: MemoMark {
                kind: MemoMarkKind::Italic,
                href: None,
            },
            enabled: true,
        },
    )
    .unwrap();
    memo.apply(MEMO_PEER).unwrap();
    memo.command(3, MemoCommand::Undo).unwrap();
    assert!(memo.markdown().contains("Collaboration web"));
    assert!(!memo.markdown().contains("***A😀***"));
    memo.command(4, MemoCommand::Redo).unwrap();
    assert!(memo.snapshot().can_undo);
}

#[test]
fn four_root_board_convergence_preserves_unknowns_and_tombstones() {
    let mut native = Board::default();
    native.apply(BOARD).unwrap();
    assert_eq!(native.elements()[0].id, "rect");
    assert_eq!(native.deletions()["old"], json!(1700000000000_i64));
    let rect = &native.elements()[0];
    assert_eq!(
        rect.bound_elements["caption"],
        alkemio_collab::board::Binding::Text
    );
    assert_eq!(
        rect.fields["customData"],
        json!({ "future": [1, null, true] })
    );
    native
        .patch("rect", [("x".into(), Some(json!(42)))].into())
        .unwrap();
    native
        .create(
            "native",
            BTreeMap::from([
                ("type".into(), json!("rectangle")),
                ("index".into(), json!("a3")),
                ("version".into(), json!(8)),
            ]),
        )
        .unwrap();
    let before_undo = native.encode();
    let mut peer = Board::default();
    peer.apply(&before_undo).unwrap();
    peer.patch("native", [("x".into(), Some(json!(19)))].into())
        .unwrap();
    native.apply(&peer.encode()).unwrap();
    native.apply(BOARD_PEER).unwrap();
    assert!(native.undo());
    let native_element = native
        .elements()
        .into_iter()
        .find(|element| element.id == "native")
        .unwrap();
    assert_eq!(native_element.fields["isDeleted"], json!(true));
    assert_eq!(native_element.fields["x"], json!(19));
    assert!(!native_element.fields.contains_key("version"));
    peer.apply(&native.encode()).unwrap();
    assert_eq!(native.elements(), peer.elements());
    assert_eq!(native.elements()[0].fields["futureFlag"], json!("retain"));
    assert_eq!(
        native.app_state()["futureState"],
        json!({"unknown":[1, false]})
    );
    write_fixture("board-rust.v1", native.encode());
    native.delete("rect", 1700000000001).unwrap();
    assert_eq!(native.deletions()["rect"], json!(1700000000001_i64));
    assert_eq!(native.elements()[0].fields["isDeleted"], json!(true));
    assert!(native.undo());
    assert!(!native.deletions().contains_key("rect"));
    assert_eq!(native.elements()[0].fields["isDeleted"], json!(false));
}

#[test]
fn fractional_index_matches_web_and_stays_strictly_between() {
    let cases: Vec<(Option<String>, Option<String>, String)> =
        serde_json::from_str(include_str!("fixtures/indices.json")).unwrap();
    for (a, b, expected) in cases {
        assert_eq!(index_between(a.as_deref(), b.as_deref()).unwrap(), expected);
    }
    let mut key = String::from("a1");
    for _ in 0..200 {
        let new = index_between(Some("a0"), Some(&key)).unwrap();
        assert!(new.as_str() > "a0");
        assert!(new < key);
        key = new;
    }
    assert!(index_between(Some("a0"), Some("a0")).is_err());
    assert!(index_between(Some("A00000000000000000000000000"), None).is_err());
}

#[test]
fn replacing_inline_attachments_keeps_one_text_sequence_and_supports_undo() {
    let mut memo = Memo::default();
    memo.apply(MEMO).unwrap();
    let before = memo.snapshot();
    // Includes the line break and image between the bold run and linked text.
    memo.command(
        before.revision,
        MemoCommand::Replace {
            range: range(17, 21),
            text: " / ".into(),
        },
    )
    .unwrap();
    let after = memo.snapshot();
    let MemoSegment::Flow { flow } = &after.segments[0] else {
        panic!("expected flow")
    };
    assert_eq!(
        flow.paragraphs[1]
            .runs
            .iter()
            .map(|run| run.text.as_str())
            .collect::<String>(),
        "A😀 / lkemio"
    );
    assert_eq!(
        flow.paragraphs[1].runs.last().unwrap().marks[0].kind,
        MemoMarkKind::Link
    );
    memo.command(after.revision, MemoCommand::Undo).unwrap();
    assert_eq!(before.segments, memo.snapshot().segments);
}

#[test]
fn task_lists_are_projected_and_preserved_with_their_checked_state() {
    let mut memo = Memo::default();
    let fixture = include_bytes!("fixtures/memo-task.v1");
    memo.apply(fixture).unwrap();
    let snapshot = memo.snapshot();
    let MemoSegment::Flow { flow } = &snapshot.segments[0] else {
        panic!("expected flow")
    };
    assert_eq!(flow.paragraphs[0].list[0].kind, MemoNodeKind::TaskList);
    assert_eq!(flow.paragraphs[0].list[0].checked, Some(true));
    assert!(memo.markdown().starts_with("- [x] Done\n"));
    let mut reloaded = Memo::default();
    reloaded.apply(&memo.encode()).unwrap();
    assert_eq!(reloaded.snapshot().segments, snapshot.segments);
}

#[test]
fn typing_changes_only_the_affected_paragraph_and_rebases_following_offsets() {
    let mut memo = Memo::default();
    memo.apply(MEMO).unwrap();
    let before = memo.snapshot();
    memo.command(
        before.revision,
        MemoCommand::Replace {
            range: range(0, 0),
            text: "New ".into(),
        },
    )
    .unwrap();
    let changes = memo.changes(&before);
    let [
        alkemio_domain::MemoPatch::ReplaceParagraph {
            segment: 0,
            cell: None,
            paragraph: 0,
            value,
        },
    ] = changes.patches.as_slice()
    else {
        panic!("expected one paragraph patch")
    };
    assert_eq!((value.start, value.end), (0, 17));
    let after = memo.snapshot();
    let MemoSegment::Flow { flow } = &after.segments[0] else {
        panic!("expected flow")
    };
    assert_eq!(flow.paragraphs[1].start, 18);
}
