// SPDX-License-Identifier: EUPL-1.2

use std::collections::BTreeMap;

use alkemio_collab::board::{Binding, Board, BoardElement, editor::Editor, hit, scene::Scene};
use alkemio_domain::*;
use serde_json::{Value, json};
use yrs::{Map, ReadTxn, Transact};

#[derive(Default)]
struct Fixture {
    board: Board,
    scene: Scene,
    editor: Editor,
}
impl Fixture {
    fn command(&mut self, command: BoardCommand) {
        self.editor
            .command(&mut self.board, &mut self.scene, command, 1000)
            .unwrap();
    }
    fn tool(&mut self, tool: BoardTool) {
        self.command(BoardCommand::SetTool { tool });
    }
    fn input(&mut self, samples: &[BoardPointerSample]) {
        self.editor
            .pointer_batch(
                &mut self.board,
                &mut self.scene,
                samples,
                BoardCamera {
                    origin: point(0., 0.),
                    zoom: 1.,
                },
                1000,
            )
            .unwrap();
    }
    fn drag(&mut self, a: BoardPoint, b: BoardPoint) -> String {
        self.input(&[
            sample(BoardPointerPhase::Down, a),
            sample(BoardPointerPhase::Move, b),
            sample(BoardPointerPhase::Up, b),
        ]);
        self.editor.selection().next().unwrap().into()
    }
    fn get(&self, id: &str) -> BoardElement {
        self.board
            .elements()
            .into_iter()
            .find(|e| e.id == id)
            .unwrap()
    }
    fn click(&mut self, p: BoardPoint, count: u8, shift: bool) {
        let mut down = sample(BoardPointerPhase::Down, p);
        down.click_count = count;
        down.modifiers.shift = shift;
        self.input(&[down, sample(BoardPointerPhase::Up, p)]);
    }
    fn write(&self, name: &str) {
        if let Some(dir) = std::env::var_os("COLLAB_RUST_FIXTURES") {
            let dir = std::path::PathBuf::from(dir);
            std::fs::write(dir.join(format!("{name}.v1")), self.board.encode()).unwrap();
            std::fs::write(
                dir.join(format!("{name}.json")),
                self.board.export_excalidraw_json().unwrap(),
            )
            .unwrap();
        }
    }
}
fn point(x: f64, y: f64) -> BoardPoint {
    BoardPoint { x, y }
}
fn sample(phase: BoardPointerPhase, position: BoardPoint) -> BoardPointerSample {
    BoardPointerSample {
        position,
        phase,
        device: BoardPointerDevice::Pen,
        modifiers: BoardModifiers::default(),
        pressure: 0.4,
        predicted: false,
        click_count: 1,
    }
}
fn text(f: &mut Fixture, text: &str) -> String {
    let request = f.editor.text_edit().unwrap().clone();
    f.command(BoardCommand::CommitTextEdit {
        element_id: request.element_id.clone(),
        text: text.into(),
    });
    request.element_id
}

#[test]
fn editable_tools_round_trip_to_web() {
    let mut f = Fixture::default();
    f.tool(BoardTool::Rectangle);
    let rect = f.drag(point(10., 10.), point(130., 110.));
    f.command(BoardCommand::SetStyle {
        patch: BoardStylePatch {
            background_color: Some("#ffccaa".into()),
            rounded: Some(true),
            ..Default::default()
        },
    });
    f.tool(BoardTool::Diamond);
    let diamond = f.drag(point(280., 10.), point(400., 110.));
    f.tool(BoardTool::Ellipse);
    let ellipse = f.drag(point(280., 250.), point(400., 350.));
    f.tool(BoardTool::Select);
    f.click(point(50., 55.), 2, false);
    let caption = text(&mut f, "Native bound label wraps in narrow shapes");
    assert_eq!(f.get(&rect).bound_elements[&caption], Binding::Text);
    assert!(f.get(&caption).fields["index"].as_str() > f.get(&rect).fields["index"].as_str());
    f.tool(BoardTool::Text);
    f.click(point(500., 100.), 1, false);
    let standalone = text(&mut f, "Standalone native text");
    assert_eq!(f.get(&standalone).fields["fontFamily"].as_f64(), Some(2.));

    for (kind, a, b) in [
        (BoardArrowType::Straight, point(130., 42.), point(280., 42.)),
        (BoardArrowType::Curved, point(130., 74.), point(280., 74.)),
        (BoardArrowType::Elbow, point(130., 95.), point(280., 270.)),
    ] {
        f.command(BoardCommand::ClearSelection);
        f.command(BoardCommand::SetStyle {
            patch: BoardStylePatch {
                arrow_type: Some(kind),
                ..Default::default()
            },
        });
        f.tool(BoardTool::Arrow);
        let arrow = f.drag(a, b);
        let raw = f.get(&arrow);
        assert_eq!(raw.fields["startBinding"]["elementId"], rect);
        let target = if kind == BoardArrowType::Elbow {
            &ellipse
        } else {
            &diamond
        };
        assert_eq!(raw.fields["endBinding"]["elementId"], *target);
        assert_eq!(f.get(&rect).bound_elements[&arrow], Binding::Arrow);
        assert_eq!(f.get(target).bound_elements[&arrow], Binding::Arrow);
        if kind == BoardArrowType::Elbow {
            let points = raw.fields["points"].as_array().unwrap();
            assert!(points.len() > 2);
            assert!(
                points
                    .windows(2)
                    .all(|p| p[0][0] == p[1][0] || p[0][1] == p[1][1])
            );
            assert!(raw.fields["fixedSegments"].is_null());
        }
    }
    f.tool(BoardTool::Line);
    let line = f.drag(point(450., 150.), point(620., 180.));
    assert_eq!(f.get(&line).fields["type"], "line");

    f.tool(BoardTool::Draw);
    let start = sample(BoardPointerPhase::Down, point(460., 310.));
    let mut guessed = sample(BoardPointerPhase::Move, point(500., 340.));
    guessed.predicted = true;
    f.input(&[start, guessed]);
    assert!(
        f.editor
            .preview()
            .iter()
            .all(|i| i.layer == BoardLayer::Lifted)
    );
    assert_eq!(f.editor.preview().len(), 1);
    assert!(
        !f.board
            .elements()
            .iter()
            .any(|e| e.fields["type"] == "freedraw")
    );
    f.input(&[
        sample(BoardPointerPhase::Move, point(480., 320.)),
        sample(BoardPointerPhase::Up, point(490., 330.)),
    ]);
    let ink = f.editor.selection().next().unwrap().to_owned();
    assert_eq!(
        f.get(&ink).fields["points"],
        json!([[0, 0], [20, 10], [30, 20]])
    );
    assert_eq!(f.get(&ink).fields["pressures"], json!([0.4, 0.4, 0.4]));
    assert!(f.editor.preview().is_empty());

    f.tool(BoardTool::Frame);
    let frame = f.drag(point(440., 275.), point(570., 370.));
    assert_eq!(f.get(&ink).fields["frameId"], frame);
    f.command(BoardCommand::ClearSelection);
    f.click(point(330., 50.), 1, false);
    f.click(point(330., 300.), 1, true);
    f.command(BoardCommand::GroupSelection);
    assert_eq!(
        f.get(&diamond).fields["groupIds"],
        f.get(&ellipse).fields["groupIds"]
    );
    assert_eq!(
        f.get(&ellipse).fields["groupIds"].as_array().unwrap().len(),
        1
    );
    f.command(BoardCommand::BringToFront);
    assert!(f.get(&diamond).fields["index"].as_str() > f.get(&frame).fields["index"].as_str());
    f.command(BoardCommand::SendToBack);
    assert!(f.get(&diamond).fields["index"].as_str() < f.get(&rect).fields["index"].as_str());

    f.command(BoardCommand::InsertImage {
        file_id: "a".repeat(40),
        storage_id: "00000000-0000-0000-0000-000000000022".into(),
        width: 64.,
        height: 48.,
        x: 530.,
        y: 230.,
    });
    let image = f.editor.selection().next().unwrap().to_owned();
    assert_eq!(f.get(&image).fields["fileId"], "a".repeat(40));

    f.command(BoardCommand::DeleteSelection);
    assert_eq!(f.get(&image).fields["isDeleted"], true);
    f.write("board-editor-deleted");
    f.command(BoardCommand::Undo);
    assert_eq!(f.get(&image).fields["isDeleted"], false);
    f.write("board-editor-undone");
    f.command(BoardCommand::Redo);
    assert_eq!(f.get(&image).fields["isDeleted"], true);
    f.write("board-editor-redone");
    f.command(BoardCommand::Undo);
    assert_eq!(f.board.files().len(), 1);
    f.write("board-editor");
}

#[test]
fn transforms_keep_peer_fields_and_reroute_bound_elbows() {
    let mut f = Fixture::default();
    f.tool(BoardTool::Rectangle);
    let a = f.drag(point(0., 0.), point(100., 100.));
    f.tool(BoardTool::Rectangle);
    let b = f.drag(point(250., 150.), point(350., 250.));
    f.command(BoardCommand::ClearSelection);
    f.command(BoardCommand::SetStyle {
        patch: BoardStylePatch {
            arrow_type: Some(BoardArrowType::Elbow),
            ..Default::default()
        },
    });
    f.tool(BoardTool::Arrow);
    let arrow = f.drag(point(100., 50.), point(250., 200.));

    f.command(BoardCommand::ClearSelection);
    f.command(BoardCommand::ToggleSnap);
    f.click(point(50., 50.), 1, false);
    f.drag(point(50., 50.), point(70., 70.));
    assert_eq!(f.get(&a).fields["x"].as_f64().unwrap(), 20.);
    let update = f.get(&arrow);
    assert_eq!(update.fields["startBinding"]["elementId"], a);
    assert_eq!(update.fields["endBinding"]["elementId"], b);
    assert_eq!(update.fields["fixedSegments"], Value::Null);
    let points = points(&update);
    assert!(
        points
            .windows(2)
            .all(|p| p[0][0] == p[1][0] || p[0][1] == p[1][1])
    );

    let mut peer = Board::default();
    peer.apply(&f.board.encode()).unwrap();
    let mut patch = BTreeMap::new();
    patch.insert("remoteProperty".into(), Some(json!({"keep":[1,2,3]})));
    peer.patch(&a, patch).unwrap();
    f.board.apply(&peer.encode()).unwrap();
    f.command(BoardCommand::Undo);
    assert_eq!(f.get(&a).fields["x"].as_f64().unwrap(), 0.);
    assert_eq!(f.get(&a).fields["remoteProperty"], json!({"keep":[1,2,3]}));
    f.command(BoardCommand::Redo);
    assert_eq!(f.get(&a).fields["x"].as_f64().unwrap(), 20.);

    let mut overlay = BoardOverlay::default();
    f.editor.overlay(&f.board, &f.scene, &mut overlay);
    let selection = overlay.selection_box.unwrap();
    let handle = selection
        .handles
        .iter()
        .find(|h| h.kind == BoardHandleKind::Rotate)
        .unwrap();
    let center = point(70., 70.);
    let mut moved = sample(BoardPointerPhase::Up, point(center.x + 94., center.y));
    moved.modifiers.shift = true;
    f.input(&[sample(BoardPointerPhase::Down, handle.position), moved]);
    assert!(
        (f.get(&a).fields["angle"].as_f64().unwrap() - std::f64::consts::FRAC_PI_2).abs() < 1e-8
    );
    assert_eq!(hit::element_at(&f.scene, center, 1.).unwrap().id, a);
}

fn points(e: &BoardElement) -> Vec<[f64; 2]> {
    serde_json::from_value(e.fields["points"].clone()).unwrap()
}

#[test]
fn creation_undo_is_a_tombstone_even_after_peer_changes() {
    let mut f = Fixture::default();
    f.tool(BoardTool::Ellipse);
    let id = f.drag(point(0., 0.), point(100., 80.));
    let doc = yrs::Doc::new();
    let elements = doc.get_or_insert_map("elements");
    let deletions = doc.get_or_insert_map("elementDeletions");
    doc.transact_mut()
        .apply_update(yrs::updates::decoder::Decode::decode_v1(&f.board.encode()).unwrap())
        .unwrap();
    let map = elements
        .get(&doc.transact(), &id)
        .unwrap()
        .cast::<yrs::MapRef>()
        .unwrap();
    map.insert(&mut doc.transact_mut(), "unknown", 73u32);
    let peer = doc
        .transact()
        .encode_state_as_update_v1(&Default::default());
    f.board.apply(&peer).unwrap();
    f.command(BoardCommand::Undo);
    doc.transact_mut()
        .apply_update(yrs::updates::decoder::Decode::decode_v1(&f.board.encode()).unwrap())
        .unwrap();
    let tx = doc.transact();
    assert_eq!(
        elements
            .get(&tx, &id)
            .unwrap()
            .cast::<yrs::MapRef>()
            .unwrap(),
        map
    );
    assert_eq!(
        map.get(&tx, "isDeleted"),
        Some(yrs::Out::Any(yrs::Any::Bool(true)))
    );
    assert!(deletions.contains_key(&tx, &id));
    drop(tx);
    f.command(BoardCommand::Redo);
    assert_eq!(f.get(&id).fields["unknown"].as_f64(), Some(73.));
    assert_eq!(f.get(&id).fields["isDeleted"], false);
}

#[test]
fn edit_controls_resize_lock_group_stack_erase_and_pan() {
    let mut f = Fixture::default();
    f.tool(BoardTool::Rectangle);
    let id = f.drag(point(10., 10.), point(110., 110.));
    f.command(BoardCommand::ToggleGrid);
    f.command(BoardCommand::ToggleSnap);
    f.command(BoardCommand::ToggleLockSelection);
    f.drag(point(45., 45.), point(70., 70.));
    assert_eq!(f.get(&id).fields["x"].as_f64(), Some(10.));
    f.command(BoardCommand::ToggleLockSelection);
    let mut overlay = BoardOverlay::default();
    f.editor.overlay(&f.board, &f.scene, &mut overlay);
    assert_eq!(overlay.grid_spacing, Some(20.));
    let handles = overlay.selection_box.unwrap().handles;
    assert_eq!(handles.len(), 9);
    let corner = handles
        .iter()
        .find(|h| h.kind == BoardHandleKind::SouthEast)
        .unwrap();
    let mut lift = sample(BoardPointerPhase::Up, point(135., 130.));
    lift.modifiers = BoardModifiers {
        shift: true,
        alt: true,
        control: true,
    };
    f.input(&[sample(BoardPointerPhase::Down, corner.position), lift]);
    assert_eq!(f.get(&id).fields["width"].as_f64(), Some(150.));
    assert_eq!(f.get(&id).fields["height"].as_f64(), Some(150.));
    assert_eq!(f.get(&id).fields["x"].as_f64(), Some(-15.));

    f.command(BoardCommand::DuplicateSelection);
    let copied = f.editor.selection().next().unwrap().to_owned();
    assert_ne!(id, copied);
    assert_eq!(f.get(&copied).fields["x"].as_f64(), Some(5.));
    f.command(BoardCommand::SendBackward);
    assert!(f.get(&copied).fields["index"].as_str() < f.get(&id).fields["index"].as_str());
    f.command(BoardCommand::BringForward);
    assert!(f.get(&copied).fields["index"].as_str() > f.get(&id).fields["index"].as_str());

    f.tool(BoardTool::Hand);
    let state = f.board.encode();
    f.input(&[
        sample(BoardPointerPhase::Down, point(50., 50.)),
        sample(BoardPointerPhase::Move, point(80., 90.)),
        sample(BoardPointerPhase::Up, point(100., 120.)),
    ]);
    assert_eq!(f.editor.take_pan(), Some(point(-50., -70.)));
    assert_eq!(f.board.encode(), state);

    f.tool(BoardTool::Eraser);
    f.input(&[
        sample(BoardPointerPhase::Down, point(-30., -10.)),
        sample(BoardPointerPhase::Move, point(10., -10.)),
    ]);
    let mut overlay = BoardOverlay::default();
    f.editor.overlay(&f.board, &f.scene, &mut overlay);
    assert_eq!(overlay.eraser_trail.len(), 2);
    assert_eq!(f.board.encode(), state);
    f.input(&[sample(BoardPointerPhase::Up, point(20., -10.))]);
    assert_eq!(f.get(&id).fields["isDeleted"], true);
    assert_eq!(f.get(&copied).fields["isDeleted"], false);
    f.command(BoardCommand::Undo);
    assert_eq!(f.get(&id).fields["isDeleted"], false);
}
