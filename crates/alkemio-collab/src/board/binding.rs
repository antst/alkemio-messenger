// SPDX-License-Identifier: EUPL-1.2

use std::collections::{HashMap, HashSet};

use crate::protocol;
use alkemio_domain::{BoardPoint, BoardRect, DomainResult};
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

/// Convert a stored point, including fixed-segment endpoints, from the
/// element origin into the same scene coordinates used for hit testing.
pub(super) fn world_point(e: &BoardElement, [x, y]: [f64; 2]) -> BoardPoint {
    use std::f64::consts::{FRAC_PI_2, PI, TAU};
    let r = box_of(e);
    let at = point(x + r.x, y + r.y);
    let pivot = center(r);
    let angle = e.number("angle", 0.).rem_euclid(TAU);
    let (dx, dy) = (at.x - pivot.x, at.y - pivot.y);
    match angle {
        0. => at,
        FRAC_PI_2 => translate(pivot, -dy, dx),
        PI => translate(pivot, -dx, -dy),
        a if a == PI + FRAC_PI_2 => translate(pivot, dy, -dx),
        _ => rotate(at, pivot, angle),
    }
}

pub(super) fn linear_points(e: &BoardElement) -> Vec<BoardPoint> {
    e.points()
        .into_iter()
        .map(|point| world_point(e, point))
        .collect()
}

pub(super) fn set_points(edit: &mut Edit, id: &str, points: &[BoardPoint]) {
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
}

pub(super) fn target<'a>(
    scene: &Scene,
    elements: &'a [BoardElement],
    p: BoardPoint,
    zoom: f64,
) -> Option<&'a BoardElement> {
    target_after_transform(scene, elements, None, p, zoom)
}

fn target_after_transform<'a>(
    scene: &Scene,
    elements: &'a [BoardElement],
    projected: Option<&'a HashMap<&str, BoardElement>>,
    p: BoardPoint,
    zoom: f64,
) -> Option<&'a BoardElement> {
    let tolerance = 12. / zoom;
    let nearby: HashSet<_> = scene
        .query(inflate(super::hit::rect(p, p), tolerance))
        .into_iter()
        .collect();
    elements
        .iter()
        .rev()
        .filter_map(|element| {
            projected
                .and_then(|by_id| by_id.get(element.id.as_str()))
                .or_else(|| nearby.contains(&element.id).then_some(element))
        })
        .find(|e| {
            matches!(
                e.string("type"),
                Some("rectangle" | "diamond" | "ellipse" | "text" | "image")
            ) && e.string("containerId").is_none()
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
    start: bool,
    shape: Option<&BoardElement>,
    p: BoardPoint,
    fallback: BoardPoint,
) -> BoardPoint {
    let key = if start { "startBinding" } else { "endBinding" };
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
    let fx = ratio(attach.x, r.x, r.width);
    let fy = ratio(attach.y, r.y, r.height);
    edit.set(
        arrow,
        key,
        json!({"elementId":shape.id,"fixedPoint":[fx,fy],"mode":"orbit","focus":0.0,"gap":gap}),
    );
    rotate(attach, c, angle)
}

const ENDS: [&str; 2] = ["startBinding", "endBinding"];

fn target_id(binding: &Value) -> Option<&str> {
    binding.get("elementId").and_then(Value::as_str)
}

/// Reconcile both ends together. A shape still owns the reverse reference
/// when just one end of a loop detaches.
pub(super) fn reconcile<'a>(
    edit: &mut Edit,
    id: &str,
    previous: Option<&BoardElement>,
    element: impl Fn(&str) -> Option<&'a BoardElement>,
) {
    let before = |key| previous.and_then(|e| e.value(key));
    let after = |key| {
        edit.patch
            .get(id)
            .and_then(|fields| fields.get(key))
            .map_or_else(|| before(key), Option::as_ref)
    };
    let old = ENDS.map(|key| before(key).and_then(target_id));
    let new = ENDS.map(|key| after(key).and_then(target_id).map(str::to_owned));
    let current = |shape: &str| {
        element(shape).is_some_and(|e| e.bound_elements.get(id) == Some(&Binding::Arrow))
    };
    for shape in old.into_iter().flatten() {
        if new.iter().flatten().all(|target| target != shape) && current(shape) {
            edit.bind(shape, id, None);
        }
    }
    for shape in new.iter().flatten() {
        if !current(shape) {
            edit.bind(shape, id, Some(Binding::Arrow));
        }
    }
}

fn ratio(position: f64, origin: f64, span: f64) -> f64 {
    if span == 0. {
        0.5
    } else {
        (position - origin) / span
    }
}

fn anchor(
    binding: &Value,
    old: &BoardElement,
    next: &BoardElement,
    old_point: BoardPoint,
) -> BoardPoint {
    let source = box_of(old);
    let local = rotate(old_point, center(source), -old.number("angle", 0.));
    let [fx, fy] = binding
        .get("fixedPoint")
        .and_then(|v| serde_json::from_value::<[f64; 2]>(v.clone()).ok())
        .unwrap_or_else(|| {
            [
                ratio(local.x, source.x, source.width),
                ratio(local.y, source.y, source.height),
            ]
        });
    let rect = box_of(next);
    rotate(
        point(rect.x + fx * rect.width, rect.y + fy * rect.height),
        center(rect),
        next.number("angle", 0.),
    )
}

/// Follow transformed shapes. For endpoints of individually transformed
/// arrows, resolve the binding at the new position. Perform both updates
/// before reconciling the back-references or rerouting an elbow.
pub(super) fn track(
    elements: &[BoardElement],
    edit: &mut Edit,
    scene: &Scene,
    zoom: f64,
    rebind: Option<bool>,
) -> DomainResult<()> {
    let updated: HashMap<_, _> = elements
        .iter()
        .filter_map(|old| {
            let next = edit.project(old)?;
            (box_of(old) != box_of(&next)
                || old.value("angle") != next.value("angle")
                || old.value("points") != next.value("points"))
            .then_some((old.id.as_str(), next))
        })
        .collect();
    if updated.is_empty() {
        return Ok(());
    }
    let obstacles = super::elbow::Obstacles::new(scene, edit);
    let by_id: HashMap<_, _> = elements.iter().map(|e| (e.id.as_str(), e)).collect();
    for arrow in elements.iter().filter(|e| {
        e.string("type") == Some("arrow")
            && e.value("isDeleted").and_then(Value::as_bool) != Some(true)
    }) {
        let projected = updated.get(arrow.id.as_str());
        // Text reflow can move an attachment while restyling the same
        // connector. Only an interactive transform rebinds its own ends.
        let moved_arrow = rebind.and(projected);
        if moved_arrow.is_none()
            && !ENDS.into_iter().any(|key| {
                arrow
                    .value(key)
                    .and_then(target_id)
                    .is_some_and(|id| updated.contains_key(id))
            })
        {
            continue;
        }
        let old_points = linear_points(arrow);
        let Some(old_last) = old_points.len().checked_sub(1).filter(|last| *last > 0) else {
            continue;
        };
        let mut points = projected.map_or_else(|| old_points.clone(), linear_points);
        if points.len() < 2 || moved_arrow.is_some() && points.len() != old_points.len() {
            return Err(protocol(
                "whiteboard arrow transform produced unrepresentable points",
            ));
        }
        let last = points.len() - 1;
        let drawn_start = points[0];
        let drawn_end = points[last];
        let mut attached = 0;
        for (end, index, key, other) in [
            (true, 0, ENDS[0], drawn_end),
            (false, last, ENDS[1], drawn_start),
        ] {
            if let Some(binding) = arrow.value(key)
                && let Some(id) = target_id(binding)
                && let Some(shape) = updated.get(id)
                && let Some(old) = by_id.get(id)
            {
                points[index] = anchor(
                    binding,
                    old,
                    shape,
                    old_points[if end { 0 } else { old_last }],
                );
                attached += 1;
            } else if moved_arrow.is_some() {
                let target = if rebind == Some(true) {
                    target_after_transform(scene, elements, Some(&updated), points[index], zoom)
                } else {
                    None
                };
                points[index] = endpoint(edit, &arrow.id, end, target, points[index], other);
            }
        }
        if moved_arrow.is_none() && attached == 0 {
            continue;
        }
        if moved_arrow.is_some() {
            reconcile(edit, &arrow.id, Some(arrow), |id| by_id.get(id).copied());
        }
        let elbow = projected
            .unwrap_or(arrow)
            .value("elbowed")
            .and_then(Value::as_bool)
            == Some(true);
        let (dx, dy) = (points[0].x - old_points[0].x, points[0].y - old_points[0].y);
        let translated = |from, to| distance(translate(from, dx, dy), to) < 1.0e-8;
        let whole_translation = last == old_last
            && translated(old_points[old_last], points[last])
            && (moved_arrow.is_none()
                || old_points[1..last]
                    .iter()
                    .zip(&points[1..last])
                    .all(|(from, to)| translated(*from, *to)));
        if elbow {
            let pin_translation = moved_arrow.map_or(point(0., 0.), |projected| {
                let raw_dx = projected.number("x", 0.) - arrow.number("x", 0.);
                let raw_dy = projected.number("y", 0.) - arrow.number("y", 0.);
                if projected.value("points") == arrow.value("points")
                    && projected.number("angle", 0.) == arrow.number("angle", 0.)
                {
                    point(raw_dx, raw_dy)
                } else {
                    point(0., 0.)
                }
            });
            super::elbow::reroute(
                edit,
                &arrow.id,
                Some(arrow),
                &obstacles,
                [points[0], points[last]],
                pin_translation,
            );
        } else if whole_translation {
            let r = box_of(arrow);
            edit.set(&arrow.id, "x", json!(r.x + dx));
            edit.set(&arrow.id, "y", json!(r.y + dy));
        } else if points[0] != drawn_start || points[last] != drawn_end {
            set_points(edit, &arrow.id, &points);
        }
    }
    Ok(())
}
