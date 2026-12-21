// SPDX-License-Identifier: EUPL-1.2

use std::{
    path::PathBuf,
    time::{Duration, Instant},
};

use alkemio_collab::board::{
    Board,
    akdl::{self, Op, TilingFill},
    model::{Element, Kind},
    scene::Scene,
};
use alkemio_domain::{BoardImageSize, BoardRect};
use serde_json::json;
use yrs::{Map, ReadTxn, Transact};

const VIEWER: &[u8] = include_bytes!("../fixtures/board-viewer.v1");
const AKDL: &[u8] = include_bytes!("../fixtures/akdl.v1");

fn artifact(name: &str, bytes: impl AsRef<[u8]>) {
    if let Some(dir) = std::env::var_os("COLLAB_RUST_FIXTURES") {
        std::fs::write(PathBuf::from(dir).join(name), bytes).unwrap();
    }
}

#[test]
fn akdl_v1_matches_an_independent_golden_and_rejects_bad_streams() {
    let ops = vec![
        Op::PathBegin(1),
        Op::Move([0., 2.]),
        Op::Line([2., 4.]),
        Op::Quad([1., 2., 3., 4.]),
        Op::Cubic([1., 2., 3., 4., 5., 6.]),
        Op::Close,
        Op::Fill([1, 2, 3, 255]),
        Op::Stroke {
            color: [4, 5, 6, 200],
            width: 2.,
            cap: 1,
            join: 2,
            dashes: vec![3., 5.],
            phase: 1.,
        },
        Op::TextLine {
            font: 2,
            size: 12.,
            color: [8, 10, 12, 255],
            x: 2.,
            baseline: 9.,
            width: 80.,
            align: 1,
            text: "Hi ☕".into(),
        },
        Op::Image {
            file_id: "fixture".into(),
            dst: BoardRect {
                x: 0.,
                y: 0.,
                width: 50.,
                height: 40.,
            },
            crop: BoardRect {
                x: 0.25,
                y: 0.,
                width: 0.5,
                height: 1.,
            },
            flip: 2,
        },
        Op::Placeholder {
            kind: 2,
            rect: BoardRect {
                x: 1.,
                y: 2.,
                width: 3.,
                height: 4.,
            },
            label: "Embed".into(),
        },
    ];
    assert_eq!(akdl::decode(AKDL).unwrap(), ops);
    assert_eq!(akdl::encode(&ops), AKDL);
    let last = AKDL.len() - 1;
    assert!(akdl::decode(&AKDL[..last]).is_err());
    assert!(akdl::decode(b"AKDL\x03\x00").is_err());
    assert!(akdl::decode(b"AKDL\x01\x00\x06").is_err());
    let invalid = akdl::encode(&[Op::PathBegin(0), Op::Move([f64::NAN, 0.])]);
    assert!(akdl::decode(&invalid).is_err());
    let invalid = akdl::encode(&[
        Op::PathBegin(0),
        Op::Move([1., 0.]),
        Op::Stroke {
            color: [0; 4],
            width: 2.,
            cap: 9,
            join: 0,
            dashes: vec![],
            phase: 0.,
        },
    ]);
    assert!(akdl::decode(&invalid).is_err());
    artifact("akdl-rust.v1", akdl::encode(&ops));
}

#[test]
fn akdl_v2_tiles_match_an_independent_golden() {
    let tile = TilingFill {
        color: [12, 34, 56, 128],
        size: 8.0,
        angle: std::f64::consts::FRAC_PI_4,
        width: 1.0,
        edge_y: 4.0,
        middle_y: 5.0,
        zigzag: true,
    };
    let mut ops = vec![
        Op::PathBegin(0),
        Op::Move([1.0, 2.0]),
        Op::Line([21.0, 2.0]),
        Op::Line([1.0, 22.0]),
        Op::Close,
        Op::TileFill(tile),
    ];
    let bytes = akdl::encode(&ops);
    assert_eq!(bytes, include_bytes!("../fixtures/akdl-pattern.v2"));
    assert_eq!(akdl::decode(&bytes).unwrap(), ops);
    let mut wrong_version = bytes.clone();
    wrong_version[4] = 1;
    assert!(akdl::decode(&wrong_version).is_err());
    ops[5] = Op::TileFill(TilingFill { size: 0.0, ..tile });
    assert!(akdl::decode(&akdl::encode(&ops)).is_err());
    assert!(akdl::decode(&akdl::encode(&[Op::TileFill(tile)])).is_err());
    artifact("akdl-pattern-rust.v2", bytes);
}

#[test]
fn retained_hatches_scale_with_outline_complexity() {
    // Scene and SVG tile counts are independent of world-space extent. PDF
    // replaces microscopic tiles with their average ink coverage.
    let inspect = |size: f64| {
        let mut board = Board::default();
        let large_shapes = [
            ("rect", "rectangle", "hachure", json!([])),
            (
                "region",
                "line",
                "cross-hatch",
                json!([[0.0, 0.0], [size, 0.0], [size, size], [0.0, 0.0]]),
            ),
            ("zig", "diamond", "zigzag", json!([])),
        ];
        for (id, kind, fill, points) in large_shapes {
            board
                .create(
                    id,
                    [
                        ("type".into(), json!(kind)),
                        ("fillStyle".into(), json!(fill)),
                        ("width".into(), json!(size)),
                        ("height".into(), json!(size)),
                        ("points".into(), points),
                        ("backgroundColor".into(), json!("#ffc9c9")),
                        ("seed".into(), json!(71)),
                        ("roughness".into(), json!(2)),
                    ]
                    .into(),
                    1,
                )
                .unwrap();
        }
        let mut scene = Scene::default();
        assert!(scene.refresh(&board));
        let frame = scene.take_frame(None);
        let (ops, tiles): (Vec<_>, Vec<_>) = frame
            .upserts
            .iter()
            .map(|item| {
                let ops = akdl::decode(&item.ops).unwrap();
                (
                    item.ops.len(),
                    ops.iter()
                        .filter(|op| matches!(op, Op::TileFill(_)))
                        .count(),
                )
            })
            .unzip();
        assert_eq!(tiles, [1, 2, 1]);
        let svg = scene.export_svg(None).unwrap();
        assert_eq!(svg.matches("<pattern ").count(), 4);
        let pdf = String::from_utf8(scene.export_pdf(None).unwrap()).unwrap();
        assert_eq!(
            pdf.matches("/PatternType 1").count(),
            if size > 14400. { 0 } else { 4 }
        );
        if size > 14400. {
            assert!(!pdf.contains("/Pattern cs"));
        }
        let media = pdf
            .split_once("/MediaBox [0 0 ")
            .unwrap()
            .1
            .split_once(']')
            .unwrap()
            .0;
        assert!(
            media
                .split_whitespace()
                .map(|n| n.parse::<f64>().unwrap())
                .all(|n| (3.0..=14_400.0).contains(&n))
        );
        ops
    };
    assert_eq!(inspect(200.0), inspect(200_000_000.0));
}

#[test]
fn web_board_projects_all_types_deterministically_and_exports_vector_pages() {
    let board = Board::default();
    board.apply(VIEWER).unwrap();
    let kinds: Vec<_> = board
        .elements()
        .into_iter()
        .filter_map(Element::read)
        .map(|el| el.kind)
        .collect();
    for kind in [
        Kind::Rectangle,
        Kind::Diamond,
        Kind::Ellipse,
        Kind::Arrow,
        Kind::Line,
        Kind::Freedraw,
        Kind::Text,
        Kind::Image,
        Kind::Frame,
        Kind::MagicFrame,
        Kind::Embeddable,
        Kind::Iframe,
    ] {
        assert!(kinds.contains(&kind));
    }
    let mut scene = Scene::default();
    assert!(scene.refresh(&board));
    let frame = scene.take_frame(None);
    assert!(frame.full);
    assert_eq!(frame.upserts.len(), 15);
    assert_eq!(frame.background_color, "#f8f9fa");
    assert!(
        !frame
            .upserts
            .iter()
            .any(|item| item.id == "removed" || item.id == "label-z")
    );
    let mut second = Scene::default();
    second.refresh(&board);
    assert_eq!(second.take_frame(None), frame);
    assert!(
        frame
            .upserts
            .iter()
            .all(|i| !akdl::decode(&i.ops).unwrap().is_empty())
    );
    let image = frame.upserts.iter().find(|i| i.id == "image").unwrap();
    assert_eq!(image.clip, Some(frame.frames[0].rect()));
    assert!(
        matches!(akdl::decode(&image.ops).unwrap().as_slice(),[Op::Image{crop,flip:1,..}] if crop.x==0.2 && crop.y==0.1 && crop.width==0.6 && crop.height==0.5)
    );
    assert_eq!(frame.asset_requests.len(), 1);
    assert_eq!(frame.asset_requests[0].size, BoardImageSize::Screen);
    assert!(
        !scene
            .query(BoardRect {
                x: 360.,
                y: 204.,
                width: 20.,
                height: 30.
            })
            .contains(&"image".into())
    );
    assert!(
        scene
            .query(BoardRect {
                x: 315.,
                y: 204.,
                width: 20.,
                height: 30.
            })
            .contains(&"image".into())
    );

    let svg = scene.export_svg(None).unwrap();
    assert!(
        svg.contains("<clipPath")
            && svg.contains("Board &amp; frame")
            && svg.contains("/api/files/00000000-0000-4000-8000-000000000022")
    );
    let golden = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/board-viewer.svg");
    if std::env::var_os("UPDATE_BOARD_SVG").is_some() {
        std::fs::write(&golden, &svg).unwrap();
    }
    assert_eq!(svg, std::fs::read_to_string(golden).unwrap());
    assert!(
        scene
            .export_svg(Some("frame"))
            .unwrap()
            .contains("viewBox=\"10 10 340 245\"")
    );
    assert!(scene.export_pdf(Some("missing")).is_err());
    let pdf = scene.export_pdf(None).unwrap();
    verify_pdf(&pdf, 3);
    let one = scene.export_pdf(Some("frame")).unwrap();
    verify_pdf(&one, 1);

    let request = scene.export_assets(Some("frame")).unwrap().pop().unwrap();
    assert_eq!(request.size, BoardImageSize::Original);
    let image =
        alkemio_collab::board::PdfImage::from_rgba(2, 1, vec![230, 0, 0, 255, 0, 50, 200, 125])
            .unwrap();
    let with_image = scene
        .export_pdf_with_images(Some("frame"), &[(request.file_id, image)].into())
        .unwrap();
    let media_pdf = String::from_utf8_lossy(&with_image);
    assert_eq!(media_pdf.matches("/Subtype /Image").count(), 2);
    assert!(
        media_pdf.contains("/SMask")
            && media_pdf.contains("/Im0 Do")
            && media_pdf.contains(" Tj ET")
    );
    artifact("board-viewer-image-rust.pdf", with_image);

    let encoded = board.encode();
    let roundtrip = Board::default();
    roundtrip.apply(&encoded).unwrap();
    assert_eq!(roundtrip.elements(), board.elements());
    assert_eq!(
        roundtrip.app_state()["futureState"],
        json!({"unknown":[1,false]})
    );
    assert_eq!(
        roundtrip
            .elements()
            .iter()
            .find(|e| e.id == "rect")
            .unwrap()
            .fields["customData"],
        json!({"future":[1,null,true]})
    );
    assert_eq!(roundtrip.deletions(), board.deletions());
    artifact("board-viewer-rust.v1", encoded);
    artifact("board-viewer-rust.svg", svg);
    artifact("board-viewer-rust.pdf", pdf);
    artifact("board-viewer-frame-rust.pdf", one);
    artifact(
        "board-viewer-frame.json",
        serde_json::to_vec(&frame).unwrap(),
    );
}

fn verify_pdf(bytes: &[u8], pages: usize) {
    let pdf = std::str::from_utf8(bytes).unwrap();
    assert!(pdf.starts_with("%PDF-1.4"));
    assert!(pdf.contains("/ExtGState") && pdf.contains(" Tj ET") && pdf.contains("W n"));
    assert_eq!(pdf.matches("/Type /Page ").count(), pages);
    assert!(!pdf.contains("/Subtype /Image"));
    let xref = pdf
        .rsplit_once("startxref\n")
        .unwrap()
        .1
        .lines()
        .next()
        .unwrap()
        .parse::<usize>()
        .unwrap();
    let lines = pdf[xref..].lines().skip(3);
    for (i, line) in lines.take_while(|line| *line != "trailer").enumerate() {
        let offset = line[..10].parse::<usize>().unwrap();
        assert!(pdf[offset..].starts_with(&format!("{} 0 obj", i + 1)));
    }
}

#[test]
fn scene_retains_epochs_across_small_edits_and_rebuilds_after_gaps() {
    let mut board = Board::default();
    board.apply(VIEWER).unwrap();
    let mut scene = Scene::default();
    assert!(scene.refresh(&board));
    let start = scene.take_frame(None);
    assert!(!scene.refresh(&board));
    assert!(!scene.take_frame(Some(start.rev)).full);
    board
        .patch("rect", [("x".into(), Some(json!(40)))].into())
        .unwrap();
    assert!(scene.refresh(&board));
    let delta = scene.take_frame(Some(start.rev));
    assert_eq!(
        delta
            .upserts
            .iter()
            .map(|i| i.id.as_str())
            .collect::<Vec<_>>(),
        ["rect", "label"]
    );
    assert!(delta.order.is_none());
    board.delete("diamond", 1700000000001).unwrap();
    scene.refresh(&board);
    let removal = scene.take_frame(Some(delta.rev));
    assert_eq!(removal.removes, ["diamond"]);
    assert!(removal.order.is_some());
    let gap = scene.take_frame(Some(start.rev));
    assert!(gap.full);
    let retained = |f: &alkemio_domain::BoardFrame| {
        f.upserts.iter().find(|i| i.id == "ellipse").unwrap().epoch
    };
    assert_eq!(retained(&gap), retained(&start));
}

#[test]
fn two_thousand_elements_fit_the_viewer_frame_budget() {
    let source = yrs::Doc::new();
    let elements = source.get_or_insert_map("elements");
    {
        let mut tx = source.transact_mut();
        for i in 0..2000 {
            let shape =
                elements.insert(&mut tx, format!("shape-{i:04}"), yrs::MapPrelim::default());
            shape.insert(&mut tx, "type", "rectangle");
            shape.insert(&mut tx, "x", f64::from(i % 100) * 22.);
            shape.insert(&mut tx, "y", f64::from(i / 100) * 22.);
            shape.insert(&mut tx, "width", 20.);
            shape.insert(&mut tx, "height", 18.);
            shape.insert(&mut tx, "roughness", 1.);
            shape.insert(&mut tx, "backgroundColor", "#a5d8ff");
            shape.insert(&mut tx, "fillStyle", "hachure");
        }
    }
    let update = source
        .transact()
        .encode_state_as_update_v1(&Default::default());
    // Use best of three runs to separate renderer cost from scheduling noise
    // when workspace tests run concurrently. This is a test target, not a cap.
    let elapsed = (0..3)
        .map(|_| {
            let start = Instant::now();
            let board = Board::default();
            board.apply(&update).unwrap();
            let mut scene = Scene::default();
            scene.refresh(&board);
            assert_eq!(scene.take_frame(None).upserts.len(), 2000);
            start.elapsed()
        })
        .min()
        .unwrap();
    eprintln!(
        "2000-element full frame: {:.1} ms",
        elapsed.as_secs_f64() * 1000.
    );
    assert!(elapsed < Duration::from_millis(500), "{elapsed:?}");
}
