// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::{
    BoardDrawItem, BoardHandle, BoardHandleKind as Handle, BoardPoint, BoardRect, BoardSelectionBox,
};

use super::{
    akdl::{self, Op},
    geometry,
    model::Element,
    scene::{Scene, intersection},
};

pub(super) fn point(x: f64, y: f64) -> BoardPoint {
    BoardPoint { x, y }
}
pub(super) fn translate(p: BoardPoint, x: f64, y: f64) -> BoardPoint {
    point(p.x + x, p.y + y)
}
pub(super) fn rotate(p: BoardPoint, c: BoardPoint, angle: f64) -> BoardPoint {
    let (sin, cos) = angle.sin_cos();
    let x = p.x - c.x;
    let y = p.y - c.y;
    point(c.x + x * cos - y * sin, c.y + x * sin + y * cos)
}
pub(super) fn center(r: BoardRect) -> BoardPoint {
    point(r.x + r.width / 2., r.y + r.height / 2.)
}
pub(super) fn rect(a: BoardPoint, b: BoardPoint) -> BoardRect {
    BoardRect {
        x: a.x.min(b.x),
        y: a.y.min(b.y),
        width: (a.x - b.x).abs(),
        height: (a.y - b.y).abs(),
    }
}
pub(super) fn distance(a: BoardPoint, b: BoardPoint) -> f64 {
    (a.x - b.x).hypot(a.y - b.y)
}
pub(super) fn inflate(r: BoardRect, d: f64) -> BoardRect {
    BoardRect {
        x: r.x - d,
        y: r.y - d,
        width: r.width + 2. * d,
        height: r.height + 2. * d,
    }
}
pub(super) fn contains(r: BoardRect, p: BoardPoint) -> bool {
    p.x >= r.x && p.x <= r.x + r.width && p.y >= r.y && p.y <= r.y + r.height
}

/// Pick in reverse z-order. The spatial index is an AABB filter only. The
/// painter's local path, frame clip and rotation determine the actual hit.
pub fn element_at(scene: &Scene, p: BoardPoint, zoom: f64) -> Option<&BoardDrawItem> {
    elements_at(scene, p, zoom).next()
}

pub(super) fn elements_at(
    scene: &Scene,
    p: BoardPoint,
    zoom: f64,
) -> impl Iterator<Item = &BoardDrawItem> {
    let tolerance = 5. / zoom;
    scene
        .query_draws(inflate(rect(p, p), tolerance))
        .into_iter()
        .rev()
        .filter(move |item| {
            item.clip.is_none_or(|clip| contains(clip, p)) && hits(item, p, p, tolerance)
        })
}

pub fn marquee(scene: &Scene, r: BoardRect) -> Vec<String> {
    scene
        .query_draws(r)
        .into_iter()
        .map(|item| item.id.clone())
        .collect()
}

pub fn selection_box(
    r: BoardRect,
    angle: f64,
    zoom: f64,
    endpoints: Option<[BoardPoint; 2]>,
) -> BoardSelectionBox {
    let c = center(r);
    let handles = if let Some([a, b]) = endpoints {
        vec![
            BoardHandle {
                kind: Handle::Start,
                position: a,
            },
            BoardHandle {
                kind: Handle::End,
                position: b,
            },
        ]
    } else {
        [
            (Handle::NorthWest, 0., 0.),
            (Handle::North, 0.5, 0.),
            (Handle::NorthEast, 1., 0.),
            (Handle::East, 1., 0.5),
            (Handle::SouthEast, 1., 1.),
            (Handle::South, 0.5, 1.),
            (Handle::SouthWest, 0., 1.),
            (Handle::West, 0., 0.5),
        ]
        .into_iter()
        .map(|(kind, x, y)| BoardHandle {
            kind,
            position: rotate(point(r.x + r.width * x, r.y + r.height * y), c, angle),
        })
        .chain(std::iter::once(BoardHandle {
            kind: Handle::Rotate,
            position: rotate(point(c.x, r.y - 24. / zoom), c, angle),
        }))
        .collect()
    };
    BoardSelectionBox {
        bounds: r,
        angle,
        handles,
    }
}

pub fn handle_at(selection: &BoardSelectionBox, p: BoardPoint, zoom: f64) -> Option<Handle> {
    selection
        .handles
        .iter()
        .filter_map(|h| {
            let d = distance(h.position, p);
            (d <= 8. / zoom).then_some((d, h.kind))
        })
        .min_by(|a, b| a.0.total_cmp(&b.0))
        .map(|(_, h)| h)
}

fn near_segment(p: BoardPoint, a: BoardPoint, b: BoardPoint, tolerance: f64) -> bool {
    let length = distance(a, b);
    if length == 0. {
        return distance(p, a) <= tolerance;
    }
    let x = (b.x - a.x) / length;
    let y = (b.y - a.y) / length;
    let along = ((p.x - a.x) * x + (p.y - a.y) * y).clamp(0., length);
    distance(p, point(a.x + along * x, a.y + along * y)) <= tolerance
}

fn clip_segment(a: BoardPoint, b: BoardPoint, r: BoardRect) -> Option<(BoardPoint, BoardPoint)> {
    let (mut t_min, mut t_max) = (0.0_f64, 1.0_f64);
    for (a, b, low, high) in [
        (a.x, b.x, r.x, r.x + r.width),
        (a.y, b.y, r.y, r.y + r.height),
    ] {
        let d = b - a;
        if d == 0. {
            if a < low || a > high {
                return None;
            }
        } else {
            let t1 = (low - a) / d;
            let t2 = (high - a) / d;
            t_min = t_min.max(t1.min(t2));
            t_max = t_max.min(t1.max(t2));
            if t_min > t_max {
                return None;
            }
        }
    }
    let at = |t| point(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t);
    Some((at(t_min), at(t_max)))
}

fn near_segments(
    p: BoardPoint,
    q: BoardPoint,
    a: BoardPoint,
    b: BoardPoint,
    tolerance: f64,
) -> bool {
    if p == q {
        return near_segment(p, a, b, tolerance);
    }
    if a == b {
        return near_segment(a, p, q, tolerance);
    }
    let cross = |a: BoardPoint, b: BoardPoint, c: BoardPoint| {
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    };
    let opposite = |a: f64, b: f64| (a > 0. && b < 0.) || (a < 0. && b > 0.);
    (opposite(cross(p, q, a), cross(p, q, b)) && opposite(cross(a, b, p), cross(a, b, q)))
        || near_segment(p, a, b, tolerance)
        || near_segment(q, a, b, tolerance)
        || near_segment(a, p, q, tolerance)
        || near_segment(b, p, q, tolerance)
}

fn hits(item: &BoardDrawItem, p: BoardPoint, q: BoardPoint, tolerance: f64) -> bool {
    let r = BoardRect {
        x: item.x,
        y: item.y,
        width: item.width,
        height: item.height,
    };
    let Ok(ops) = akdl::decode(&item.ops) else {
        return false;
    };
    hits_path(r, item.angle, &ops, p, q, tolerance)
}

/// Check the outline against the frame edges when neither bounds contains
/// the other. The AABB alone would keep a rotated or diagonal child clipped
/// even after its actual geometry left the frame.
pub(super) fn overlaps_frame(element: &Element, bounds: BoardRect, frame: BoardRect) -> bool {
    if intersection(bounds, frame).is_none() {
        return false;
    }
    let corners = |r: BoardRect| {
        [
            point(r.x, r.y),
            point(r.x + r.width, r.y),
            point(r.x + r.width, r.y + r.height),
            point(r.x, r.y + r.height),
        ]
    };
    let edges = corners(frame);
    if edges.iter().all(|p| contains(bounds, *p))
        || corners(bounds).into_iter().all(|p| contains(frame, p))
    {
        return true;
    }
    let ops = geometry::paint_ops(element, element.rect, None);
    edges
        .iter()
        .zip(edges.iter().cycle().skip(1))
        .any(|(&a, &b)| hits_path(element.rect, element.angle, &ops, a, b, 0.))
}

fn hits_path(
    r: BoardRect,
    angle: f64,
    ops: &[Op],
    p: BoardPoint,
    q: BoardPoint,
    tolerance: f64,
) -> bool {
    let local = |v| translate(rotate(v, center(r), -angle), -r.x, -r.y);
    let p = local(p);
    let q = local(q);
    let mut paths: Vec<Vec<BoardPoint>> = Vec::new();
    let mut rule = 0;
    let mut at = point(0., 0.);
    for op in ops {
        match *op {
            Op::PathBegin(fill) => {
                paths.clear();
                rule = fill;
            }
            Op::Move([x, y]) => {
                at = point(x, y);
                paths.push(vec![at]);
            }
            Op::Line([x, y]) => {
                at = point(x, y);
                paths.last_mut().unwrap().push(at);
            }
            Op::Quad([x, y, u, v]) => {
                let a = at;
                let path = paths.last_mut().unwrap();
                // Approximate distance to each curve with a fixed set of
                // chords. This controls picking precision, not path count.
                for i in 1..=16 {
                    let t = f64::from(i) / 16.;
                    let s = 1. - t;
                    path.push(point(
                        s * s * a.x + 2. * s * t * x + t * t * u,
                        s * s * a.y + 2. * s * t * y + t * t * v,
                    ));
                }
                at = point(u, v);
            }
            Op::Cubic([x, y, u, v, w, z]) => {
                let a = at;
                let path = paths.last_mut().unwrap();
                for i in 1..=16 {
                    let t = f64::from(i) / 16.;
                    let s = 1. - t;
                    path.push(point(
                        s * s * s * a.x + 3. * s * s * t * x + 3. * s * t * t * u + t * t * t * w,
                        s * s * s * a.y + 3. * s * s * t * y + 3. * s * t * t * v + t * t * t * z,
                    ));
                }
                at = point(w, z);
            }
            Op::Close => {
                let path = paths.last_mut().unwrap();
                at = path[0];
                path.push(at);
            }
            Op::Fill(_) | Op::TileFill(_) => {
                let mut winding = 0i64;
                for path in &paths {
                    for (a, b) in path.iter().zip(path.iter().cycle().skip(1)) {
                        if p != q && near_segments(p, q, *a, *b, tolerance) {
                            return true;
                        }
                        if (a.y > p.y) != (b.y > p.y)
                            && a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y) > p.x
                        {
                            winding += if b.y > a.y { 1 } else { -1 };
                        }
                    }
                }
                if if rule == 1 {
                    winding % 2 != 0
                } else {
                    winding != 0
                } {
                    return true;
                }
            }
            Op::Stroke { width, .. } => {
                if paths
                    .iter()
                    .flat_map(|path| path.windows(2))
                    .any(|w| near_segments(p, q, w[0], w[1], tolerance + width / 2.))
                {
                    return true;
                }
            }
            Op::Image { dst, .. } | Op::Placeholder { rect: dst, .. } => {
                if clip_segment(p, q, dst).is_some() {
                    return true;
                }
            }
            Op::TextLine { .. } => {
                if clip_segment(p, q, BoardRect { x: 0., y: 0., ..r }).is_some() {
                    return true;
                }
            }
        }
    }
    false
}

pub(super) fn erases(item: &BoardDrawItem, a: BoardPoint, b: BoardPoint, tolerance: f64) -> bool {
    let area = inflate(item.bounds, tolerance);
    let Some(area) = item
        .clip
        .map_or(Some(area), |clip| intersection(area, clip))
    else {
        return false;
    };
    clip_segment(a, b, area).is_some_and(|(a, b)| hits(item, a, b, tolerance))
}
