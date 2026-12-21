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

mod board_editor;
mod board_viewer;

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
            1700000000000,
        )
        .unwrap();
    assert!(!native.deletions().contains_key("native"));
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
    assert_eq!(native.deletions()["native"], json!(1700000000000_i64));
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

fn text_node(depth: u32, text: &str, marks: Vec<MemoMark>) -> MemoNode {
    MemoNode {
        runs: vec![MemoRun {
            text: text.into(),
            marks,
            attachment: None,
            attributes: MemoAttributes::default(),
        }],
        ..node(MemoNodeKind::Text, depth)
    }
}

fn first_flow(snapshot: &alkemio_domain::MemoSnapshot) -> &alkemio_domain::MemoFlow {
    let MemoSegment::Flow { flow } = &snapshot.segments[0] else {
        panic!("expected flow")
    };
    flow
}

#[test]
fn heading_split_matches_start_middle_and_end_in_prosemirror() {
    use MemoNodeKind::{Heading, Paragraph};

    for (offset, expected, fixture) in [
        (
            0,
            [(Paragraph, ""), (Heading, "Collaboration")],
            "heading-start.v1",
        ),
        (
            6,
            [(Heading, "Collab"), (Heading, "oration")],
            "heading-middle.v1",
        ),
        (
            13,
            [(Heading, "Collaboration"), (Paragraph, "")],
            "heading-end.v1",
        ),
    ] {
        let mut memo = Memo::default();
        memo.apply(MEMO).unwrap();
        let before = memo.snapshot();
        memo.command(
            before.revision,
            MemoCommand::Split {
                point: point(offset),
            },
        )
        .unwrap();
        let after = memo.snapshot();
        let flow = first_flow(&after);
        for (paragraph, (kind, content)) in flow.paragraphs.iter().zip(expected) {
            assert_eq!(paragraph.kind, kind, "{fixture}: {flow:#?}");
            assert_eq!(paragraph.attributes.level, (kind == Heading).then_some(2));
            assert_eq!(
                paragraph
                    .runs
                    .iter()
                    .map(|run| run.text.as_str())
                    .collect::<String>(),
                content
            );
        }
        write_fixture(fixture, memo.encode());
        memo.command(after.revision, MemoCommand::Undo).unwrap();
        assert_eq!(memo.snapshot().segments, before.segments);

        let mut replacement = Memo::default();
        replacement.apply(MEMO).unwrap();
        let anchor = replacement.relative_position(&point(2)).unwrap();
        replace(&mut replacement, offset, offset, "\n");
        assert_eq!(replacement.snapshot().segments, after.segments);
        if offset == 0 {
            assert_eq!(replacement.resolve_position(&anchor), Some(point(3)));
        }
        write_fixture(&format!("replace-{fixture}"), replacement.encode());
    }
}

#[test]
fn code_and_table_edits_and_valid_splices_round_trip_to_web() {
    use MemoNodeKind::*;

    let mut memo = Memo::default();
    memo.apply(MEMO).unwrap();
    let mut heading = node(Heading, 0);
    heading.attributes.level = Some(4);
    memo.command(
        memo.snapshot().revision,
        MemoCommand::Splice {
            parent: vec![],
            index: 0,
            delete: 1,
            nodes: vec![heading, text_node(1, "Numeric heading", vec![])],
        },
    )
    .unwrap();
    let mut list = node(OrderedList, 0);
    list.attributes.start = Some(-2);
    memo.command(
        memo.snapshot().revision,
        MemoCommand::Splice {
            parent: vec![],
            index: 2,
            delete: 1,
            nodes: vec![
                list,
                node(ListItem, 1),
                node(Paragraph, 2),
                text_node(3, "Ordered", vec![]),
            ],
        },
    )
    .unwrap();
    let mut cell = node(TableCell, 0);
    cell.attributes.colspan = Some(1);
    cell.attributes.rowspan = Some(1);
    cell.attributes.colwidth = vec![120];
    memo.command(
        memo.snapshot().revision,
        MemoCommand::Splice {
            parent: vec![5, 0],
            index: 1,
            delete: 1,
            nodes: vec![cell, node(Paragraph, 1), text_node(2, "Cell", vec![])],
        },
    )
    .unwrap();
    let snapshot = memo.snapshot();
    let code = first_flow(&snapshot)
        .paragraphs
        .iter()
        .find(|p| p.kind == CodeBlock)
        .unwrap();
    memo.command(
        snapshot.revision,
        MemoCommand::Replace {
            range: range(code.start, code.end),
            text: "alpha\u{2028}beta\r\ngamma".into(),
        },
    )
    .unwrap();
    let cell_start = MemoPoint {
        segment: 1,
        cell: Some(1),
        offset: 4,
    };
    memo.command(
        memo.snapshot().revision,
        MemoCommand::Replace {
            range: MemoSelection {
                anchor: cell_start.clone(),
                head: cell_start,
            },
            text: " updated".into(),
        },
    )
    .unwrap();
    assert!(memo.markdown().contains("alpha\nbeta\ngamma"));
    let mut reference = Memo::default();
    reference.apply(&memo.encode()).unwrap();
    assert_eq!(reference.snapshot().segments, memo.snapshot().segments);
    write_fixture("memo-edits.v1", memo.encode());
}

#[test]
fn inline_code_excludes_other_marks_and_validation_is_atomic() {
    let mut memo = Memo::default();
    let link = MemoMark {
        kind: MemoMarkKind::Link,
        href: Some("https://example.test/".into()),
    };
    let code = MemoMark {
        kind: MemoMarkKind::Code,
        href: None,
    };
    let bold = MemoMark {
        kind: MemoMarkKind::Bold,
        href: None,
    };
    assert!(
        memo.command(
            0,
            MemoCommand::Splice {
                parent: vec![],
                index: 0,
                delete: 0,
                nodes: vec![
                    node(MemoNodeKind::Paragraph, 0),
                    text_node(1, "invalid", vec![link.clone(), code.clone()])
                ],
            }
        )
        .is_err()
    );
    assert_eq!(memo.snapshot().revision, 0);
    memo.command(
        0,
        MemoCommand::Splice {
            parent: vec![],
            index: 0,
            delete: 0,
            nodes: vec![
                node(MemoNodeKind::Paragraph, 0),
                text_node(1, "pretty code", vec![bold.clone()]),
            ],
        },
    )
    .unwrap();
    let format = |range, mark| MemoCommand::Format {
        range,
        mark,
        enabled: true,
    };
    memo.command(memo.snapshot().revision, format(range(7, 11), code.clone()))
        .unwrap();
    memo.command(memo.snapshot().revision, format(range(0, 11), link.clone()))
        .unwrap();
    let before = memo.snapshot();
    let runs = &first_flow(&before).paragraphs[0].runs;
    assert_eq!(runs[0].marks, [link, bold.clone()]);
    assert_eq!(runs[1].marks, [code]);
    memo.command(before.revision, format(range(7, 11), bold))
        .unwrap();
    assert_eq!(memo.snapshot(), before);
    let invalid = MemoMark {
        kind: MemoMarkKind::Link,
        href: Some("javascript:fixture".into()),
    };
    assert!(
        memo.command(before.revision, format(range(0, 11), invalid))
            .is_err()
    );
    assert_eq!(memo.snapshot(), before);
    write_fixture("memo-marks.v1", memo.encode());
}

#[test]
fn unrelated_and_repeated_updates_keep_the_edit_revision() {
    use yrs::{Map, ReadTxn, Transact};

    let mut memo = Memo::default();
    memo.apply(MEMO).unwrap();
    let before = memo.snapshot();
    let peer = yrs::Doc::new();
    peer.get_or_insert_map("metadata")
        .insert(&mut peer.transact_mut(), "name", "fixture");
    let update = peer
        .transact()
        .encode_state_as_update_v1(&Default::default());
    memo.apply(&update).unwrap();
    memo.apply(MEMO).unwrap();
    memo.apply(&[0, 0]).unwrap();
    assert_eq!(before, memo.snapshot());
    memo.apply(MEMO_PEER).unwrap();
    assert!(matches!(
        memo.command(
            before.revision,
            MemoCommand::Replace {
                range: range(0, 0),
                text: "stale".into()
            }
        ),
        Err(alkemio_domain::DomainError::Unavailable(_))
    ));
    let revision = memo.snapshot().revision;
    memo.apply(MEMO_PEER).unwrap();
    assert_eq!(memo.snapshot().revision, revision);
}

#[test]
fn deeply_nested_web_content_projects_and_supports_native_edits() {
    use MemoNodeKind::*;
    use yrs::{ReadTxn, Transact, XmlElementPrelim, XmlFragment, XmlTextPrelim};

    const QUOTES: u32 = 96;
    let peer = yrs::Doc::new();
    let root = peer.get_or_insert_xml_fragment("default");
    {
        let mut tx = peer.transact_mut();
        let mut quote = root.push_back(&mut tx, XmlElementPrelim::empty("blockquote"));
        for _ in 1..QUOTES {
            quote = quote.push_back(&mut tx, XmlElementPrelim::empty("blockquote"));
        }
        let paragraph = quote.push_back(&mut tx, XmlElementPrelim::empty("paragraph"));
        paragraph.push_back(&mut tx, XmlTextPrelim::new("nested"));
        root.push_back(&mut tx, XmlElementPrelim::empty("paragraph"));
    }
    let bytes = peer
        .transact()
        .encode_state_as_update_v1(&Default::default());
    let mut memo = Memo::default();
    memo.apply(&bytes).unwrap();
    let snapshot = memo.snapshot();
    let flow = first_flow(&snapshot);
    assert_eq!(flow.paragraphs[0].kind, Paragraph);
    assert_eq!(flow.paragraphs[0].quote_depth, QUOTES);
    assert_eq!(flow.paragraphs[0].path, vec![0; QUOTES as usize + 1]);
    assert_eq!(flow.paragraphs[1].quote_depth, 0);
    assert_eq!(flow.text, "nested\n\n");
    assert_eq!(memo.encode(), bytes);

    memo.command(
        snapshot.revision,
        MemoCommand::Replace {
            range: range(0, 6),
            text: "edited".into(),
        },
    )
    .unwrap();
    assert_eq!(first_flow(&memo.snapshot()).text, "edited\n\n");
    let before_delete = memo.snapshot();
    memo.command(
        before_delete.revision,
        MemoCommand::Splice {
            parent: vec![],
            index: 0,
            delete: 1,
            nodes: vec![],
        },
    )
    .unwrap();
    assert_eq!(first_flow(&memo.snapshot()).text, "\n");
    memo.command(memo.snapshot().revision, MemoCommand::Undo)
        .unwrap();
    assert_eq!(memo.snapshot().segments, before_delete.segments);
    memo.command(memo.snapshot().revision, MemoCommand::Redo)
        .unwrap();
    assert_eq!(first_flow(&memo.snapshot()).text, "\n");

    let nodes = (0..QUOTES)
        .map(|depth| node(Blockquote, depth))
        .chain([
            node(Paragraph, QUOTES),
            text_node(QUOTES + 1, "native", vec![]),
        ])
        .collect();
    memo.command(
        memo.snapshot().revision,
        MemoCommand::Splice {
            parent: vec![],
            index: 0,
            delete: 0,
            nodes,
        },
    )
    .unwrap();
    let native = memo.snapshot();
    assert_eq!(first_flow(&native).paragraphs[0].quote_depth, QUOTES);
    assert_eq!(first_flow(&native).text, "native\n\n");
    let mut reopened = Memo::default();
    reopened.apply(&memo.encode()).unwrap();
    assert_eq!(reopened.snapshot().segments, native.segments);
}

fn replace(memo: &mut Memo, start: u32, end: u32, text: &str) {
    memo.command(
        memo.snapshot().revision,
        MemoCommand::Replace {
            range: range(start, end),
            text: text.into(),
        },
    )
    .unwrap();
}

fn with_blocks(nodes: Vec<MemoNode>) -> Memo {
    let mut memo = Memo::default();
    memo.command(
        0,
        MemoCommand::Splice {
            parent: vec![],
            index: 0,
            delete: 0,
            nodes,
        },
    )
    .unwrap();
    memo
}

fn marked(kind: MemoMarkKind) -> Vec<MemoMark> {
    vec![MemoMark { kind, href: None }]
}

#[test]
fn backspace_and_delete_join_paragraphs_with_inline_content_and_peer_edits() {
    use MemoNodeKind::*;

    let mut image = node(Image, 1);
    image.attributes.src = Some("https://example.test/memo.png".into());
    image.attributes.alt = Some("Attachment".into());
    let source = with_blocks(vec![
        node(Paragraph, 0),
        text_node(1, "alpha", marked(MemoMarkKind::Bold)),
        node(Paragraph, 0),
        text_node(1, "beta", marked(MemoMarkKind::Italic)),
        node(HardBreak, 1),
        image,
        text_node(1, "gamma", vec![]),
    ]);
    let initial = source.snapshot();
    let bytes = source.encode();
    // Both keys delete the separator. Also exercise the reversed selection.
    for (offsets, filename) in [
        ((5, 6), "replace-backspace.v1"),
        ((6, 5), "replace-delete.v1"),
    ] {
        let mut memo = Memo::default();
        memo.apply(&bytes).unwrap();
        let anchor = memo.relative_position(&point(2)).unwrap();
        replace(&mut memo, offsets.0, offsets.1, "");
        let joined = memo.snapshot();
        let flow = first_flow(&joined);
        assert_eq!(flow.text, "alphabeta\u{2028}\u{fffc}gamma\n");
        assert_eq!(flow.paragraphs[0].runs[0].marks, marked(MemoMarkKind::Bold));
        assert_eq!(
            flow.paragraphs[0].runs[1].marks,
            marked(MemoMarkKind::Italic)
        );
        assert_eq!(flow.paragraphs[0].runs[3].attachment, Some(Image));
        assert_eq!(memo.resolve_position(&anchor), Some(point(2)));
        write_fixture(filename, memo.encode());
        memo.command(joined.revision, MemoCommand::Undo).unwrap();
        assert_eq!(memo.snapshot().segments, initial.segments);
        memo.command(memo.snapshot().revision, MemoCommand::Redo)
            .unwrap();
        assert_eq!(memo.snapshot().segments, joined.segments);
    }

    let mut memo = Memo::default();
    let mut peer = Memo::default();
    memo.apply(&bytes).unwrap();
    peer.apply(&bytes).unwrap();
    replace(&mut peer, 1, 1, "!");
    replace(&mut memo, 5, 6, "");
    memo.apply(&peer.encode()).unwrap();
    peer.apply(&memo.encode()).unwrap();
    let merged = memo.snapshot();
    assert_eq!(merged.segments, peer.snapshot().segments);
    assert_eq!(
        first_flow(&merged).text,
        "a!lphabeta\u{2028}\u{fffc}gamma\n"
    );
    memo.command(merged.revision, MemoCommand::Undo).unwrap();
    assert_eq!(
        first_flow(&memo.snapshot()).text,
        "a!lpha\nbeta\u{2028}\u{fffc}gamma\n"
    );
}

#[test]
fn partial_replacements_prune_covered_wrappers_and_undo_as_one_edit() {
    use MemoNodeKind::*;

    let source = with_blocks(vec![
        node(Paragraph, 0),
        text_node(1, "left", vec![]),
        node(Blockquote, 0),
        node(BulletList, 1),
        node(ListItem, 2),
        node(Paragraph, 3),
        text_node(4, "middle", vec![]),
        node(Paragraph, 0),
        text_node(1, "right", marked(MemoMarkKind::Underline)),
    ]);
    let bytes = source.encode();
    for (end, content, expected, fixture) in [
        (7, "", "leddle\nright\n", "replace-partial-two.v1"),
        (14, "X", "leXght\n", "replace-partial-three.v1"),
        (14, "a\nb\nc", "lea\nb\ncght\n", "replace-partial-paste.v1"),
    ] {
        let mut memo = Memo::default();
        memo.apply(&bytes).unwrap();
        // A preceding typing update must remain a separate Undo step.
        replace(&mut memo, 0, 0, "!");
        let before = memo.snapshot();
        replace(&mut memo, 3, end + 1, content);
        let after = memo.snapshot();
        assert_eq!(after.revision, before.revision + 1);
        let flow = first_flow(&after);
        assert_eq!(flow.text, format!("!{expected}"));
        assert!(flow.paragraphs.iter().all(|block| block.path.len() == 1));
        if end == 14 {
            assert_eq!(
                flow.paragraphs.last().unwrap().runs.last().unwrap().marks,
                marked(MemoMarkKind::Underline)
            );
        }
        write_fixture(fixture, memo.encode());
        memo.command(after.revision, MemoCommand::Undo).unwrap();
        assert_eq!(memo.snapshot().segments, before.segments);
        memo.command(memo.snapshot().revision, MemoCommand::Redo)
            .unwrap();
        assert_eq!(memo.snapshot().segments, after.segments);
    }

    let mut memo = with_blocks(vec![
        node(Paragraph, 0),
        text_node(1, "first", vec![]),
        node(BulletList, 0),
        node(ListItem, 1),
        node(Paragraph, 2),
        text_node(3, "last", vec![]),
        node(Blockquote, 2),
        node(Paragraph, 3),
        text_node(4, "keep", vec![]),
    ]);
    replace(&mut memo, 2, 8, "");
    let after = memo.snapshot();
    assert_eq!(first_flow(&after).text, "fist\n\nkeep\n\n");
    write_fixture("replace-list-retained.v1", memo.encode());
}

#[test]
fn replace_creates_hard_breaks_and_multiline_blocks() {
    use MemoNodeKind::*;

    for (kind, fixture) in [
        (Paragraph, "replace-break-paragraph.v1"),
        (Heading, "replace-break-heading.v1"),
    ] {
        let mut block = node(kind, 0);
        block.attributes.level = (kind == Heading).then_some(3);
        let mut memo = with_blocks(vec![
            block,
            text_node(1, "abcd", marked(MemoMarkKind::Bold)),
        ]);
        replace(&mut memo, 2, 2, "\u{2028}x\u{2028}");
        let snapshot = memo.snapshot();
        let paragraph = &first_flow(&snapshot).paragraphs[0];
        assert_eq!(paragraph.kind, kind);
        assert_eq!(
            paragraph
                .runs
                .iter()
                .map(|run| (run.text.as_str(), run.marks.len()))
                .collect::<Vec<_>>(),
            [
                ("ab", 1),
                ("\u{2028}", 0),
                ("x", 1),
                ("\u{2028}", 0),
                ("cd", 1)
            ]
        );
        write_fixture(fixture, memo.encode());
    }

    let mut code = with_blocks(vec![node(CodeBlock, 0), text_node(1, "abcd", vec![])]);
    replace(&mut code, 2, 2, "\u{2028}");
    assert_eq!(first_flow(&code.snapshot()).text, "ab\u{2028}cd\n\n");
    write_fixture("replace-break-code.v1", code.encode());

    let mut empty = Memo::default();
    replace(&mut empty, 0, 0, "a\nb\nc");
    assert_eq!(first_flow(&empty.snapshot()).text, "a\nb\nc\n");
    write_fixture("replace-paste-empty.v1", empty.encode());
    empty
        .command(empty.snapshot().revision, MemoCommand::Undo)
        .unwrap();
    assert!(empty.snapshot().segments.is_empty());
    empty
        .command(empty.snapshot().revision, MemoCommand::Redo)
        .unwrap();
    assert_eq!(first_flow(&empty.snapshot()).text, "a\nb\nc\n");

    for (kind, fixture) in [
        (Paragraph, "replace-paste-paragraph.v1"),
        (Heading, "replace-paste-heading.v1"),
    ] {
        let mut block = node(kind, 0);
        block.attributes.level = (kind == Heading).then_some(3);
        let mut memo = with_blocks(vec![block, text_node(1, "prepost", vec![])]);
        replace(&mut memo, 3, 3, "a\r\nb\rc");
        let snapshot = memo.snapshot();
        let flow = first_flow(&snapshot);
        assert!(flow.text.starts_with("prea\nb\ncpost\n"));
        for paragraph in &flow.paragraphs[..3] {
            assert_eq!(paragraph.kind, kind);
            assert_eq!(paragraph.attributes.level, (kind == Heading).then_some(3));
        }
        write_fixture(fixture, memo.encode());
    }
}

#[test]
fn structural_replace_validates_boundaries_before_mutating() {
    use MemoNodeKind::*;
    use alkemio_domain::DomainError;

    let mut memo = with_blocks(vec![
        node(Paragraph, 0),
        text_node(1, "a😀b", vec![]),
        node(Paragraph, 0),
        text_node(1, "c😀d", vec![]),
    ]);
    let before = memo.snapshot();
    for selection in [range(2, 6), range(1, 7), range(2, 2)] {
        assert!(matches!(
            memo.command(
                before.revision,
                MemoCommand::Replace {
                    range: selection,
                    text: "a\n".into()
                }
            ),
            Err(DomainError::Protocol(_))
        ));
        assert_eq!(memo.snapshot(), before);
    }

    let mut memo = Memo::default();
    memo.apply(MEMO).unwrap();
    let before = memo.snapshot();
    let to_table = MemoPoint {
        segment: 1,
        cell: Some(0),
        offset: 1,
    };
    assert!(matches!(
        memo.command(
            before.revision,
            MemoCommand::Replace {
                range: MemoSelection {
                    anchor: point(12),
                    head: to_table
                },
                text: "X".into(),
            }
        ),
        Err(DomainError::Protocol(_))
    ));
    assert_eq!(memo.snapshot(), before);

    use yrs::{ReadTxn, Transact, XmlElementPrelim, XmlFragment, XmlTextPrelim};
    let web = yrs::Doc::new();
    let root = web.get_or_insert_xml_fragment("default");
    {
        let mut tx = web.transact_mut();
        let first = root.push_back(&mut tx, XmlElementPrelim::empty("paragraph"));
        first.push_back(&mut tx, XmlTextPrelim::new("a"));
        root.push_back(&mut tx, XmlElementPrelim::empty("fixtureUnknownNode"));
        let last = root.push_back(&mut tx, XmlElementPrelim::empty("paragraph"));
        last.push_back(&mut tx, XmlTextPrelim::new("b"));
    }
    let bytes = web
        .transact()
        .encode_state_as_update_v1(&Default::default());
    let mut memo = Memo::default();
    memo.apply(&bytes).unwrap();
    let before = memo.snapshot();
    assert_eq!(first_flow(&before).paragraphs[1].kind, Unsupported);
    assert!(matches!(
        memo.command(
            before.revision,
            MemoCommand::Replace {
                range: range(1, 4),
                text: "X".into(),
            }
        ),
        Err(DomainError::Protocol(_))
    ));
    assert_eq!(memo.snapshot(), before);
    assert_eq!(memo.encode(), bytes);
}
