// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::{BoardPoint, BoardRect};
use serde_json::{Value, json};

use super::{
    Binding, BoardElement,
    edit::Edit,
    hit::{center, contains, distance, inflate, point, rotate, translate},
    scene::Scene,
};

pub(super) fn box_of(e: &BoardElement) -> BoardRect {
    BoardRect {
        x: e.number("x", 0.),
        y: e.number("y", 0.),
        width: e.number("width", 0.),
        height: e.number("height", 0.),
    }
}

pub(super) fn linear_points(e: &BoardElement) -> Vec<BoardPoint> {
    let r = box_of(e);
    let c = center(r);
    let angle = e.number("angle", 0.);
    e.points()
        .into_iter()
        .map(|[x, y]| rotate(point(x + r.x, y + r.y), c, angle))
        .collect()
}

pub(super) fn set_points(edit: &mut Edit, id: &str, points: &[BoardPoint], elbow: bool) {
    let Some(origin) = points.first() else {
        return;
    };
    let (min_x, max_x, min_y, max_y) = points.iter().fold(
        (origin.x, origin.x, origin.y, origin.y),
        |(a, b, c, d), p| (a.min(p.x), b.max(p.x), c.min(p.y), d.max(p.y)),
    );
    for (key, value) in [
        ("x", json!(origin.x)),
        ("y", json!(origin.y)),
        ("width", json!(max_x - min_x)),
        ("height", json!(max_y - min_y)),
        ("angle", json!(0.0)),
        (
            "points",
            json!(
                points
                    .iter()
                    .map(|p| [p.x - origin.x, p.y - origin.y])
                    .collect::<Vec<_>>()
            ),
        ),
    ] {
        edit.set(id, key, value);
    }
    if elbow {
        edit.set(id, "fixedSegments", Value::Null);
    }
}

pub(super) fn elbows(a: BoardPoint, b: BoardPoint) -> Vec<BoardPoint> {
    let x = a.x + (b.x - a.x) / 2.;
    let y = a.y + (b.y - a.y) / 2.;
    let mut points = if (a.x - b.x).abs() >= (a.y - b.y).abs() {
        vec![a, point(x, a.y), point(x, b.y), b]
    } else {
        vec![a, point(a.x, y), point(b.x, y), b]
    };
    points.dedup();
    points
}

pub(super) fn target<'a>(
    scene: &Scene,
    elements: &'a [BoardElement],
    p: BoardPoint,
    zoom: f64,
) -> Option<&'a BoardElement> {
    let tolerance = 12. / zoom;
    let nearby: std::collections::HashSet<_> = scene
        .query(inflate(super::hit::rect(p, p), tolerance))
        .into_iter()
        .collect();
    elements.iter().rev().find(|e| {
        nearby.contains(&e.id)
            && matches!(
                e.string("type"),
                Some("rectangle" | "diamond" | "ellipse" | "text" | "image")
            )
            && e.string("containerId").is_none()
            && e.value("isDeleted").and_then(Value::as_bool) != Some(true)
            && contains(
                inflate(box_of(e), tolerance),
                rotate(p, center(box_of(e)), -e.number("angle", 0.)),
            )
    })
}

pub(super) fn endpoint(
    edit: &mut Edit,
    arrow: &str,
    previous: Option<&BoardElement>,
    start: bool,
    shape: Option<&BoardElement>,
    p: BoardPoint,
    fallback: BoardPoint,
) -> BoardPoint {
    let key = if start { "startBinding" } else { "endBinding" };
    let old_id = previous
        .and_then(|e| e.value(key))
        .and_then(|v| v.get("elementId"))
        .and_then(Value::as_str);
    if let Some(old) = old_id
        && shape.is_none_or(|shape| shape.id != old)
    {
        edit.bind(old, arrow, None);
    }
    let Some(shape) = shape else {
        edit.set(arrow, key, Value::Null);
        return p;
    };
    let r = box_of(shape);
    let c = center(r);
    let angle = shape.number("angle", 0.);
    let local = rotate(
        if distance(p, c) < f64::EPSILON {
            fallback
        } else {
            p
        },
        c,
        -angle,
    );
    let gap = (shape.number("strokeWidth", 1.) / 2.).max(0.) + 4.;
    let rx = (r.width / 2.).max(0.5);
    let ry = (r.height / 2.).max(0.5);
    let dx = (local.x - c.x) / rx;
    let dy = (local.y - c.y) / ry;
    let norm = match shape.string("type") {
        Some("ellipse") => dx.hypot(dy),
        Some("diamond") => dx.abs() + dy.abs(),
        _ => dx.abs().max(dy.abs()),
    };
    let (ux, uy) = if norm > 0. {
        (dx / norm, dy / norm)
    } else {
        (1., 0.)
    };
    let attach = point(c.x + ux * (rx + gap), c.y + uy * (ry + gap));
    let fx = (attach.x - r.x) / r.width.max(1.);
    let fy = (attach.y - r.y) / r.height.max(1.);
    edit.set(
        arrow,
        key,
        json!({"elementId":shape.id,"fixedPoint":[fx,fy],"mode":"orbit","focus":0.0,"gap":gap}),
    );
    edit.bind(&shape.id, arrow, Some(Binding::Arrow));
    rotate(attach, c, angle)
}

/// Move attached ends by applying the immutable binding ratios to the edited
/// shape transform. A translated connector follows its own delta when both
/// referenced shapes translated with it. Other elbows are rerouted locally.
pub(super) fn track(elements: &[BoardElement], edit: &mut Edit) {
    let updated: std::collections::HashMap<_, _> = elements
        .iter()
        .filter_map(|e| {
            let fields = edit.patch.get(&e.id)?;
            let previous = box_of(e);
            let get = |key, original| {
                fields
                    .get(key)
                    .and_then(|v| v.as_ref())
                    .and_then(Value::as_f64)
                    .unwrap_or(original)
            };
            let r = BoardRect {
                x: get("x", previous.x),
                y: get("y", previous.y),
                width: get("width", previous.width),
                height: get("height", previous.height),
            };
            let angle = get("angle", e.number("angle", 0.));
            (r != previous || angle != e.number("angle", 0.)).then_some((e.id.as_str(), (r, angle)))
        })
        .collect();
    if updated.is_empty() {
        return;
    }
    for arrow in elements.iter().filter(|e| {
        e.string("type") == Some("arrow")
            && e.value("isDeleted").and_then(Value::as_bool) != Some(true)
    }) {
        let mut points = linear_points(arrow);
        if points.len() < 2 {
            continue;
        }
        let last = points.len() - 1;
        let (old_start, old_end) = (points[0], points[last]);
        let mut moved = 0;
        for (index, key) in [(0, "startBinding"), (last, "endBinding")] {
            let Some(binding) = arrow.value(key) else {
                continue;
            };
            let Some((r, angle)) = binding
                .get("elementId")
                .and_then(Value::as_str)
                .and_then(|id| updated.get(id))
                .copied()
            else {
                continue;
            };
            let [fx, fy] = binding
                .get("fixedPoint")
                .and_then(|v| serde_json::from_value::<[f64; 2]>(v.clone()).ok())
                .unwrap_or([0.5, 0.5]);
            points[index] = rotate(
                point(r.x + fx * r.width, r.y + fy * r.height),
                center(r),
                angle,
            );
            moved += 1;
        }
        if moved == 0 {
            continue;
        }
        let (dx, dy) = (points[0].x - old_start.x, points[0].y - old_start.y);
        if moved == 2 && distance(translate(old_end, dx, dy), points[last]) < 1.0e-8 {
            // Same translation on both ends preserves the original bend points.
            let r = box_of(arrow);
            edit.set(&arrow.id, "x", json!(r.x + dx));
            edit.set(&arrow.id, "y", json!(r.y + dy));
        } else {
            let elbow = arrow.value("elbowed").and_then(Value::as_bool) == Some(true);
            if elbow {
                points = elbows(points[0], points[last]);
            }
            set_points(edit, &arrow.id, &points, elbow);
        }
    }
}
