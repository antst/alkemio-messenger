// SPDX-License-Identifier: EUPL-1.2

use std::collections::BTreeMap;

use alkemio_collab::board::{Binding, Board, BoardElement, editor::Editor, hit, scene::Scene};
use alkemio_domain::*;
use serde_json::{Value, json};
use yrs::{Map, ReadTxn, Transact};
mod advanced;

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

#[test]
fn dragging_into_and_out_of_frames_updates_clip_membership_and_bound_text() {
    let mut f = Fixture::default();
    f.tool(BoardTool::Frame);
    let frame = f.drag(point(0., 0.), point(150., 150.));
    f.tool(BoardTool::Rectangle);
    let shape = f.drag(point(20., 20.), point(100., 100.));
    f.click(point(60., 60.), 2, false);
    let label = text(&mut f, "Frame label");
    assert_eq!(f.get(&shape).fields["frameId"], frame);
    assert_eq!(f.get(&label).fields["frameId"], frame);

    f.command(BoardCommand::ClearSelection);
    f.command(BoardCommand::ToggleSnap);
    // Retain clipping while the shape is still partly visible from its
    // original frame, even if the pointer has crossed the frame edge.
    f.drag(point(60., 60.), point(156., 60.));
    assert_eq!(f.get(&shape).fields["frameId"], frame);
    assert_eq!(
        hit::element_at(&f.scene, point(135., 25.), 1.).unwrap().id,
        shape
    );

    f.input(&[
        sample(BoardPointerPhase::Down, point(135., 25.)),
        sample(BoardPointerPhase::Move, point(250., 25.)),
    ]);
    assert!(
        f.editor
            .preview()
            .iter()
            .any(|e| e.id == shape && e.clip.is_none())
    );
    assert_eq!(f.get(&shape).fields["frameId"], frame);
    f.input(&[sample(BoardPointerPhase::Up, point(250., 25.))]);
    assert!(f.get(&shape).fields["frameId"].is_null());
    assert!(f.get(&label).fields["frameId"].is_null());
    assert_eq!(
        hit::element_at(&f.scene, point(250., 25.), 1.).unwrap().id,
        shape
    );
    f.write("board-editor-frame-exit");

    f.drag(point(250., 25.), point(50., 25.));
    assert_eq!(f.get(&shape).fields["frameId"], frame);
    assert_eq!(f.get(&label).fields["frameId"], frame);
    let stored = f.board.elements();
    let index = |id: &str| stored.iter().position(|e| e.id == id).unwrap();
    assert!(index(&shape) < index(&label) && index(&label) < index(&frame));
    f.write("board-editor-frame-enter");

    f.command(BoardCommand::Undo);
    assert!(f.get(&shape).fields["frameId"].is_null());
    assert!(f.get(&label).fields["frameId"].is_null());
    assert_eq!(
        hit::element_at(&f.scene, point(250., 25.), 1.).unwrap().id,
        shape
    );
    f.command(BoardCommand::Redo);
    assert_eq!(f.get(&shape).fields["frameId"], frame);

    f.command(BoardCommand::ClearSelection);
    f.drag(point(0., 10.), point(430., 10.));
    assert_eq!(f.get(&shape).fields["frameId"], frame);
    assert_eq!(f.get(&label).fields["frameId"], frame);
    assert_eq!(
        hit::element_at(&f.scene, point(480., 25.), 1.).unwrap().id,
        shape
    );
}

fn world_ends(e: &BoardElement) -> [BoardPoint; 2] {
    let points = points(e);
    let origin = point(
        e.fields["x"].as_f64().unwrap(),
        e.fields["y"].as_f64().unwrap(),
    );
    assert_eq!(e.fields["angle"].as_f64(), Some(0.));
    let resolve = |p: [f64; 2]| point(origin.x + p[0], origin.y + p[1]);
    [resolve(points[0]), resolve(*points.last().unwrap())]
}

#[test]
fn moving_an_arrow_reconciles_both_backrefs_and_tracks_the_new_shapes() {
    let mut f = Fixture::default();
    let mut shapes = Vec::new();
    for y in [0., 300.] {
        for x in [0., 260.] {
            f.tool(BoardTool::Rectangle);
            shapes.push(f.drag(point(x, y), point(x + 100., y + 100.)));
        }
    }
    let [a, b, c, d] = shapes.try_into().unwrap();
    f.tool(BoardTool::Arrow);
    let arrow = f.drag(point(100., 50.), point(260., 50.));
    assert_eq!(f.get(&arrow).fields["startBinding"]["elementId"], a);
    assert_eq!(f.get(&arrow).fields["endBinding"]["elementId"], b);

    f.command(BoardCommand::ToggleSnap);
    f.drag(point(180., 50.), point(180., 190.));
    let detached = f.get(&arrow);
    for id in [&a, &b] {
        assert!(!f.get(id).bound_elements.contains_key(&arrow));
    }
    assert!(detached.fields["startBinding"].is_null());
    assert!(detached.fields["endBinding"].is_null());
    f.write("board-editor-arrow-detached");

    f.click(point(50., 50.), 1, false);
    f.drag(point(50., 50.), point(50., 90.));
    assert_eq!(world_ends(&f.get(&arrow)), world_ends(&detached));

    f.click(point(180., 190.), 1, false);
    f.drag(point(180., 190.), point(180., 350.));
    let moved = f.get(&arrow);
    assert_eq!(moved.fields["startBinding"]["elementId"], c);
    assert_eq!(moved.fields["endBinding"]["elementId"], d);
    for id in [&c, &d] {
        assert_eq!(f.get(id).bound_elements[&arrow], Binding::Arrow);
    }
    f.write("board-editor-arrow-rebound");

    let [start, end] = world_ends(&moved);
    f.click(point(50., 350.), 1, false);
    f.drag(point(50., 350.), point(70., 400.));
    let [new_start, new_end] = world_ends(&f.get(&arrow));
    assert!((new_start.x - start.x - 20.).abs() < 1e-8);
    assert!((new_start.y - start.y - 50.).abs() < 1e-8);
    assert_eq!(new_end, end);

    f.command(BoardCommand::Undo);
    assert_eq!(world_ends(&f.get(&arrow)), [start, end]);
    f.command(BoardCommand::Undo);
    let restored = f.get(&arrow);
    assert_eq!(world_ends(&restored), world_ends(&detached));
    assert!(restored.fields["startBinding"].is_null());
    assert!(restored.fields["endBinding"].is_null());
    for id in [&c, &d] {
        assert!(!f.get(id).bound_elements.contains_key(&arrow));
    }
    f.command(BoardCommand::Redo);
    assert_eq!(f.get(&arrow).fields["startBinding"]["elementId"], c);
    assert_eq!(f.get(&c).bound_elements[&arrow], Binding::Arrow);
}

#[test]
fn rotating_a_selection_detaches_connectors_from_unchanged_shapes() {
    let mut f = Fixture::default();
    f.tool(BoardTool::Rectangle);
    let a = f.drag(point(0., 0.), point(100., 100.));
    f.tool(BoardTool::Rectangle);
    let b = f.drag(point(260., 0.), point(360., 100.));
    f.tool(BoardTool::Arrow);
    let arrow = f.drag(point(100., 50.), point(260., 50.));
    f.tool(BoardTool::Rectangle);
    f.drag(point(150., 300.), point(220., 370.));
    f.click(point(180., 50.), 1, true);
    let mut overlay = BoardOverlay::default();
    f.editor.overlay(&f.board, &f.scene, &mut overlay);
    let selection = overlay.selection_box.unwrap();
    let center = point(
        selection.bounds.x + selection.bounds.width / 2.,
        selection.bounds.y + selection.bounds.height / 2.,
    );
    let rotation = selection
        .handles
        .iter()
        .find(|h| h.kind == BoardHandleKind::Rotate)
        .unwrap();
    let end = point(center.x + (center.y - rotation.position.y), center.y);
    f.input(&[
        sample(BoardPointerPhase::Down, rotation.position),
        sample(BoardPointerPhase::Up, end),
    ]);
    let edited = f.get(&arrow);
    assert!((edited.fields["angle"].as_f64().unwrap() - std::f64::consts::FRAC_PI_2).abs() < 1e-8);
    assert!(edited.fields["startBinding"].is_null() && edited.fields["endBinding"].is_null());
    for id in [&a, &b] {
        assert!(!f.get(id).bound_elements.contains_key(&arrow));
    }
    f.command(BoardCommand::Undo);
    assert_eq!(f.get(&arrow).fields["startBinding"]["elementId"], a);
    assert_eq!(f.get(&arrow).fields["endBinding"]["elementId"], b);
}
