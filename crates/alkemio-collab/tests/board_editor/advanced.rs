// SPDX-License-Identifier: EUPL-1.2

use super::*;
use alkemio_collab::board::{
    PdfImage,
    akdl::{self, Op},
};

#[test]
fn elbow_avoids_obstacles_and_keeps_a_pinned_segment_through_edits() {
    let mut f = Fixture::default();
    f.tool(BoardTool::Rectangle);
    let source = f.drag(point(0., 0.), point(70., 80.));
    f.tool(BoardTool::Rectangle);
    let target = f.drag(point(300., 0.), point(370., 80.));
    f.tool(BoardTool::Rectangle);
    let obstacle = f.drag(point(140., 5.), point(230., 75.));

    f.command(BoardCommand::ClearSelection);
    f.command(BoardCommand::ToggleSnap);
    f.tool(BoardTool::Arrow);
    let id = f.drag(point(70., 40.), point(300., 40.));
    f.command(BoardCommand::SetStyle {
        patch: BoardStylePatch {
            arrow_type: Some(BoardArrowType::Elbow),
            ..Default::default()
        },
    });
    let arrow = f.get(&id);
    assert_eq!(arrow.fields["startBinding"]["elementId"], source);
    assert_eq!(arrow.fields["endBinding"]["elementId"], target);
    let routed = world_points(&arrow);
    check_route(&routed, &f.get(&obstacle));
    let index = routed
        .windows(2)
        .enumerate()
        .find(|(i, p)| {
            *i > 0
                && i + 2 < routed.len()
                && p[0][1] == p[1][1]
                && p[0][0].min(p[1][0]) < 140.
                && p[0][0].max(p[1][0]) > 230.
        })
        .map(|(i, _)| i + 1)
        .unwrap_or_else(|| panic!("missing interior detour in {routed:?}"));
    let expected = [routed[index - 1], routed[index]];
    f.command(BoardCommand::PinElbowSegment {
        element_id: id.clone(),
        segment_index: index as u64,
        pinned: true,
    });
    assert_eq!(world_points(&f.get(&id)), routed);
    assert_eq!(pinned_segment(&f.get(&id)), expected);
    f.write("board-editor-elbow-pinned");

    f.command(BoardCommand::ClearSelection);
    f.drag(point(335., 40.), point(375., 160.));
    let moved = f.get(&id);
    assert_eq!(moved.fields["endBinding"]["elementId"], target);
    assert_eq!(pinned_segment(&moved), expected);
    assert_ne!(world_points(&moved).last(), routed.last());
    check_route(&world_points(&moved), &f.get(&obstacle));

    let mut resize_overlay = BoardOverlay::default();
    f.editor.overlay(&f.board, &f.scene, &mut resize_overlay);
    let handle = resize_overlay
        .selection_box
        .unwrap()
        .handles
        .into_iter()
        .find(|h| h.kind == BoardHandleKind::West)
        .unwrap()
        .position;
    f.drag(handle, point(handle.x + 20., handle.y));
    let resized = f.get(&id);
    assert_eq!(pinned_segment(&resized), expected);
    assert_ne!(world_points(&resized).last(), world_points(&moved).last());
    check_route(&world_points(&resized), &f.get(&obstacle));

    f.command(BoardCommand::ClearSelection);
    f.click(point(expected[0][0] + 100., expected[0][1]), 1, false);
    let mut overlay = BoardOverlay::default();
    f.editor.overlay(&f.board, &f.scene, &mut overlay);
    let start = overlay
        .selection_box
        .unwrap()
        .handles
        .into_iter()
        .find(|p| p.kind == BoardHandleKind::Start)
        .unwrap()
        .position;
    f.drag(point(start.x, start.y), point(100., 140.));
    let endpoint = f.get(&id);
    assert!(endpoint.fields["startBinding"].is_null());
    assert_eq!(pinned_segment(&endpoint), expected);
    check_route(&world_points(&endpoint), &f.get(&obstacle));
    f.write("board-editor-elbow-edited");

    let index = endpoint.fields["fixedSegments"][0]["index"]
        .as_u64()
        .unwrap();
    f.command(BoardCommand::PinElbowSegment {
        element_id: id.clone(),
        segment_index: index,
        pinned: false,
    });
    assert!(f.get(&id).fields["fixedSegments"].is_null());
    f.command(BoardCommand::Undo);
    assert_eq!(pinned_segment(&f.get(&id)), expected);
}

fn world_points(element: &BoardElement) -> Vec<[f64; 2]> {
    let x = element.fields["x"].as_f64().unwrap();
    let y = element.fields["y"].as_f64().unwrap();
    points(element)
        .into_iter()
        .map(|[dx, dy]| [x + dx, y + dy])
        .collect()
}

fn pinned_segment(element: &BoardElement) -> [[f64; 2]; 2] {
    let pin = &element.fields["fixedSegments"][0];
    let x = element.fields["x"].as_f64().unwrap();
    let y = element.fields["y"].as_f64().unwrap();
    let end = |key| {
        [
            pin[key][0].as_f64().unwrap() + x,
            pin[key][1].as_f64().unwrap() + y,
        ]
    };
    let edge = [end("start"), end("end")];
    let index = pin["index"].as_u64().unwrap() as usize;
    assert_eq!(&world_points(element)[index - 1..=index], &edge);
    edge
}

fn check_route(points: &[[f64; 2]], obstacle: &BoardElement) {
    let left = obstacle.fields["x"].as_f64().unwrap();
    let top = obstacle.fields["y"].as_f64().unwrap();
    let right = left + obstacle.fields["width"].as_f64().unwrap();
    let bottom = top + obstacle.fields["height"].as_f64().unwrap();
    for pair in points.windows(2) {
        let ([x, y], [u, v]) = (pair[0], pair[1]);
        assert!(x == u || y == v, "diagonal segment {pair:?}");
        if y == v {
            assert!(
                y <= top || y >= bottom || x.max(u) <= left || x.min(u) >= right,
                "obstacle crossing {pair:?}"
            );
        } else {
            assert!(
                x <= left || x >= right || y.max(v) <= top || y.min(v) >= bottom,
                "obstacle crossing {pair:?}"
            );
        }
    }
}

#[test]
fn arrow_endpoint_drag_joins_and_leaves_frames() {
    let mut f = Fixture::default();
    f.tool(BoardTool::Frame);
    let frame = f.drag(point(200., 100.), point(380., 300.));
    f.tool(BoardTool::Arrow);
    let arrow = f.drag(point(20., 195.), point(120., 195.));
    assert!(f.get(&arrow).fields["frameId"].is_null());
    f.drag(point(120., 195.), point(270., 210.));
    assert_eq!(f.get(&arrow).fields["frameId"], frame);
    f.drag(point(270., 210.), point(150., 210.));
    assert!(f.get(&arrow).fields["frameId"].is_null());
    f.command(BoardCommand::Undo);
    assert_eq!(f.get(&arrow).fields["frameId"], frame);
}

#[test]
fn crop_edit_is_atomic_validated_and_replayed_by_both_vector_exporters() {
    let mut f = Fixture::default();
    let file_id = "c".repeat(40);
    f.command(BoardCommand::InsertImage {
        file_id: file_id.clone(),
        storage_id: "00000000-0000-0000-0000-000000000033".into(),
        width: 64.,
        height: 48.,
        x: 8.,
        y: 10.,
    });
    let id = f.editor.selection().next().unwrap().to_owned();
    let images = [(file_id, PdfImage::from_rgba(2, 2, vec![255; 16]).unwrap())].into();
    let before_svg = f.scene.export_svg(None).unwrap();
    let before_pdf = f.scene.export_pdf_with_images(None, &images).unwrap();
    let crop = BoardImageCrop {
        x: 10.,
        y: 15.,
        width: 40.,
        height: 30.,
        natural_width: 100.,
        natural_height: 60.,
    };
    f.command(BoardCommand::SetImageCrop {
        element_id: id.clone(),
        crop: Some(crop),
    });
    let frame = f.scene.take_frame(None);
    let [item] = frame.upserts.as_slice() else {
        panic!("expected one image");
    };
    let [
        Op::Image {
            crop: normalized, ..
        },
    ] = akdl::decode(&item.ops).unwrap()[..]
    else {
        panic!("expected image draw op");
    };
    assert_eq!(
        normalized,
        BoardRect {
            x: 0.1,
            y: 0.25,
            width: 0.4,
            height: 0.5
        }
    );
    assert_ne!(f.scene.export_svg(None).unwrap(), before_svg);
    assert_ne!(
        f.scene.export_pdf_with_images(None, &images).unwrap(),
        before_pdf
    );
    f.write("board-editor-crop-edited");
    let state = f.board.encode();
    assert!(
        f.editor
            .command(
                &mut f.board,
                &mut f.scene,
                BoardCommand::SetImageCrop {
                    element_id: id.clone(),
                    crop: Some(BoardImageCrop { width: 91., ..crop })
                },
                1000
            )
            .is_err()
    );
    assert_eq!(f.board.encode(), state);
    f.command(BoardCommand::Undo);
    assert_eq!(f.scene.export_svg(None).unwrap(), before_svg);
    f.command(BoardCommand::Redo);
    assert_eq!(
        f.get(&id).fields["crop"]["naturalWidth"].as_f64(),
        Some(100.)
    );
    f.command(BoardCommand::SetImageCrop {
        element_id: id.clone(),
        crop: None,
    });
    assert!(f.get(&id).fields["crop"].is_null());
    assert_eq!(
        f.scene.export_pdf_with_images(None, &images).unwrap(),
        before_pdf
    );
}

#[test]
fn resized_bound_labels_reflow_and_remain_searchable() {
    let mut f = Fixture::default();
    f.tool(BoardTool::Diamond);
    let shape = f.drag(point(0., 0.), point(220., 200.));
    f.click(point(110., 100.), 2, false);
    let label = text(
        &mut f,
        "CANVAS needle grows and wraps within this container",
    );
    let before = f.get(&label);
    let viewport = BoardRect {
        x: 10.,
        y: 10.,
        width: 800.,
        height: 600.,
    };
    let hits = f.scene.find_text("canvas NEEDLE");
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].element_id, label);
    assert!(hits[0].snippet.contains("CANVAS needle"));
    assert!(f.scene.find_text(" ").is_empty());

    f.command(BoardCommand::ClearSelection);
    f.click(point(110., 100.), 1, false);
    assert_eq!(f.editor.selection().next(), Some(shape.as_str()));
    let mut overlay = BoardOverlay::default();
    f.editor.overlay(&f.board, &f.scene, &mut overlay);
    let east = overlay
        .selection_box
        .unwrap()
        .handles
        .into_iter()
        .find(|p| p.kind == BoardHandleKind::East)
        .unwrap()
        .position;
    f.drag(point(east.x, east.y), point(110., east.y));
    let after = f.get(&label);
    assert!(
        after.fields["text"].as_str().unwrap().lines().count()
            > before.fields["text"].as_str().unwrap().lines().count()
    );
    assert_eq!(before.fields["originalText"], after.fields["originalText"]);
    let owner = f.get(&shape);
    let number = |e: &BoardElement, field: &str| e.fields[field].as_f64().unwrap();
    assert!(
        (number(&after, "x") + number(&after, "width") / 2.
            - number(&owner, "x")
            - number(&owner, "width") / 2.)
            .abs()
            < 1e-8
    );
    assert!(number(&after, "height") <= number(&owner, "height"));
    let minimap = f.scene.minimap(Some(viewport), f.editor.selection());
    assert_eq!(minimap.viewport, Some(viewport));
    assert_eq!(minimap.scene_bounds, f.scene.bounds());
    assert!(
        minimap
            .items
            .iter()
            .any(|e| e.id == shape && e.is_selected && e.fill_color.is_some())
    );
    assert_eq!(
        f.scene.element_bounds(&label),
        Some(f.scene.find_text("needle")[0].bounds)
    );
    f.command(BoardCommand::Undo);
    assert_eq!(f.get(&label).fields["text"], before.fields["text"]);
    f.command(BoardCommand::Redo);
    assert_eq!(f.get(&label).fields["text"], after.fields["text"]);
}

#[test]
fn opposing_elbow_leads_fit_between_close_shapes() {
    let mut f = Fixture::default();
    f.tool(BoardTool::Rectangle);
    f.drag(point(0., 0.), point(80., 100.));
    f.tool(BoardTool::Rectangle);
    f.drag(point(94., 0.), point(174., 100.));
    f.command(BoardCommand::ClearSelection);
    f.command(BoardCommand::SetStyle {
        patch: BoardStylePatch {
            arrow_type: Some(BoardArrowType::Elbow),
            ..Default::default()
        },
    });
    f.tool(BoardTool::Arrow);
    let id = f.drag(point(80., 35.), point(94., 65.));
    let arrow = f.get(&id);
    assert!(!arrow.fields["startBinding"].is_null() && !arrow.fields["endBinding"].is_null());
    let points = world_points(&arrow);
    assert!(points.len() >= 4);
    assert!(points.iter().all(|[x, _]| (80.0..=94.0).contains(x)));
    assert!(
        points
            .windows(2)
            .all(|p| p[0][0] == p[1][0] || p[0][1] == p[1][1])
    );
}

#[test]
fn minimap_caches_canonical_colors_and_search_skips_fully_clipped_labels() {
    let mut board = Board::default();
    for (id, kind, fields) in [
        (
            "frame",
            "frame",
            json!({"x":0,"y":0,"width":200,"height":200,"name":"Édition","strokeColor":"black"}),
        ),
        (
            "shape",
            "rectangle",
            json!({"x":30,"y":30,"width":100,"height":40,"backgroundColor":"#aBcD","strokeColor":"unsupported"}),
        ),
        (
            "label",
            "text",
            json!({"x":40,"y":90,"width":80,"height":30,"text":"Éditable label","strokeColor":"#123"}),
        ),
        (
            "hidden",
            "text",
            json!({"x":300,"y":90,"width":120,"height":40,"text":"Invisible label","frameId":"frame"}),
        ),
    ] {
        let mut fields: BTreeMap<String, Value> = serde_json::from_value(fields).unwrap();
        fields.insert("type".into(), json!(kind));
        board.create(id, fields, 1).unwrap();
    }
    let mut scene = Scene::default();
    scene.refresh(&board);
    let map = scene.minimap(None, ["shape"]);
    let shape = map.items.iter().find(|item| item.id == "shape").unwrap();
    let frame = map.items.iter().find(|item| item.id == "frame").unwrap();
    let label = map.items.iter().find(|item| item.id == "label").unwrap();
    assert!(shape.is_selected);
    assert_eq!(shape.fill_color.as_deref(), Some("#AABBCCDD"));
    assert_eq!(shape.stroke_color, "#1E1E1E");
    assert_eq!(frame.stroke_color, "#000000");
    assert_eq!(label.stroke_color, "#112233");
    assert!(scene.find_text("ÉDIT").iter().any(|hit| hit.is_frame));
    assert_eq!(scene.find_text("ÉDITABLE")[0].element_id, "label");
    assert!(scene.find_text("invisible").is_empty());
    assert!(scene.element_bounds("hidden").is_none());
}
