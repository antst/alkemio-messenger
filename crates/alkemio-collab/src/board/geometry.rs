// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::BoardRect;
use serde_json::Value;
use std::f64::consts::PI;

use super::akdl::{Color, Op};
use super::model::{Element, Kind};

type Point = [f64; 2];
const BLACK: Color = [27, 27, 31, 255];
const CLEAR: Color = [0; 4];

pub(super) fn color(s: &str) -> Option<Color> {
    if s == "transparent" {
        return Some(CLEAR);
    }
    if s == "white" {
        return Some([255; 4]);
    }
    if s == "black" {
        return Some([0, 0, 0, 255]);
    }
    let hex = s.strip_prefix('#')?.as_bytes();
    let nibble = |b: u8| (b as char).to_digit(16).map(|d| d as u8);
    let mut result = [255; 4];
    match hex.len() {
        3 | 4 => {
            for (out, b) in result.iter_mut().zip(hex) {
                *out = nibble(*b)? * 17;
            }
        }
        6 | 8 => {
            for (out, pair) in result.iter_mut().zip(hex.chunks_exact(2)) {
                *out = nibble(pair[0])? * 16 + nibble(pair[1])?;
            }
        }
        _ => return None,
    }
    Some(result)
}

pub(super) fn scale(a: Point, k: f64) -> Point {
    [a[0] * k, a[1] * k]
}
pub(super) fn add(a: Point, b: Point) -> Point {
    [a[0] + b[0], a[1] + b[1]]
}
pub(super) fn sub(a: Point, b: Point) -> Point {
    [a[0] - b[0], a[1] - b[1]]
}
pub(super) fn length(a: Point) -> f64 {
    a[0].hypot(a[1])
}
fn unit(a: Point) -> Point {
    let n = length(a);
    if n > 0.0 {
        scale(a, 1.0 / n)
    } else {
        [1.0, 0.0]
    }
}
fn normal(a: Point) -> Point {
    [-a[1], a[0]]
}
pub(super) fn mix(a: Point, b: Point, t: f64) -> Point {
    add(a, scale(sub(b, a), t))
}

fn polyline(points: impl IntoIterator<Item = Point>, close: bool) -> Vec<Op> {
    let mut steps = points.into_iter();
    let Some(first) = steps.next() else {
        return Vec::new();
    };
    let mut ops = vec![Op::PathBegin(0), Op::Move(first)];
    ops.extend(steps.map(Op::Line));
    if close {
        ops.push(Op::Close);
    }
    ops
}

fn rectangle(w: f64, h: f64, r: f64) -> Vec<Op> {
    if r == 0.0 {
        return polyline([[0.0, 0.0], [w, 0.0], [w, h], [0.0, h]], true);
    }
    vec![
        Op::PathBegin(0),
        Op::Move([r, 0.0]),
        Op::Line([w - r, 0.0]),
        Op::Quad([w, 0.0, w, r]),
        Op::Line([w, h - r]),
        Op::Quad([w, h, w - r, h]),
        Op::Line([r, h]),
        Op::Quad([0.0, h, 0.0, h - r]),
        Op::Line([0.0, r]),
        Op::Quad([0.0, 0.0, r, 0.0]),
        Op::Close,
    ]
}

fn ellipse([x, y]: Point, rx: f64, ry: f64) -> Vec<Op> {
    let kx = rx * 0.552_284_749_830_793_6;
    let ky = ry * 0.552_284_749_830_793_6;
    vec![
        Op::PathBegin(0),
        Op::Move([x + rx, y]),
        Op::Cubic([x + rx, y + ky, x + kx, y + ry, x, y + ry]),
        Op::Cubic([x - kx, y + ry, x - rx, y + ky, x - rx, y]),
        Op::Cubic([x - rx, y - ky, x - kx, y - ry, x, y - ry]),
        Op::Cubic([x + kx, y - ry, x + rx, y - ky, x + rx, y]),
        Op::Close,
    ]
}

fn diamond(w: f64, h: f64, rx: f64, ry: f64) -> Vec<Op> {
    let (a, b) = (w / 2.0, h / 2.0);
    if rx == 0.0 && ry == 0.0 {
        return polyline([[a, 0.0], [w, b], [a, h], [0.0, b]], true);
    }
    vec![
        Op::PathBegin(0),
        Op::Move([a + rx, ry]),
        Op::Line([w - rx, b - ry]),
        Op::Quad([w, b, w - rx, b + ry]),
        Op::Line([a + rx, h - ry]),
        Op::Quad([a, h, a - rx, h - ry]),
        Op::Line([rx, b + ry]),
        Op::Quad([0.0, b, rx, b - ry]),
        Op::Line([a - rx, ry]),
        Op::Quad([a, 0.0, a + rx, ry]),
        Op::Close,
    ]
}

fn radius(el: &Element, size: f64) -> f64 {
    let Some(r) = el.raw.value("roundness") else {
        return 0.0;
    };
    match r.get("type").and_then(Value::as_u64) {
        Some(1 | 2) => size * 0.25,
        Some(3) => (size * 0.25).min(
            r.get("value")
                .and_then(Value::as_f64)
                .unwrap_or(32.0)
                .max(0.0),
        ),
        _ => 0.0,
    }
}

fn stroke(c: Color, width: f64, style: &str) -> Op {
    let dashes = match style {
        "dashed" => vec![8.0, 8.0 + width],
        "dotted" => vec![1.5, 6.0 + width],
        _ => Vec::new(),
    };
    Op::Stroke {
        color: c,
        width,
        cap: 1,
        join: 1,
        dashes,
        phase: 0.0,
    }
}

// Rough uses a Park–Miller sequence with signed 32-bit multiplication.
struct Random(i32);
impl Random {
    fn offset(&mut self, r: f64) -> f64 {
        self.0 = self.0.wrapping_mul(48_271);
        r * (f64::from(self.0 & i32::MAX) / 1_073_741_824.0 - 1.0)
    }
}

fn rough_path(ops: &[Op], rng: &mut Random, r: f64) -> Vec<Op> {
    let mut jitter = |p: &mut [f64]| {
        for n in p {
            *n += rng.offset(r);
        }
    };
    ops.iter()
        .cloned()
        .map(|mut op| {
            match &mut op {
                Op::Move(p) | Op::Line(p) => jitter(p),
                Op::Quad(p) => jitter(p),
                Op::Cubic(p) => jitter(p),
                _ => {}
            }
            op
        })
        .collect()
}

fn contour(path: &[Op]) -> Vec<Point> {
    let mut points = Vec::new();
    let mut at = [0.0, 0.0];
    for op in path {
        match *op {
            Op::Move(p) | Op::Line(p) => {
                points.push(p);
                at = p;
            }
            Op::Quad([x, y, u, v]) => {
                for i in 1..=12 {
                    let t = f64::from(i) / 12.0;
                    points.push(mix(mix(at, [x, y], t), mix([x, y], [u, v], t), t));
                }
                at = [u, v];
            }
            Op::Cubic([x, y, u, v, w, z]) => {
                for i in 1..=16 {
                    let t = f64::from(i) / 16.0;
                    let a = mix(at, [x, y], t);
                    let b = mix([x, y], [u, v], t);
                    let c = mix([u, v], [w, z], t);
                    points.push(mix(mix(a, b, t), mix(b, c, t), t));
                }
                at = [w, z];
            }
            _ => {}
        }
    }
    points
}

fn hatch(path: &[Op], rotation: f64, gap: f64, zigzag: bool) -> Vec<Op> {
    let (sin, cos) = rotation.sin_cos();
    let rotate = |[x, y]: Point| [x * cos - y * sin, x * sin + y * cos];
    let invert = |[x, y]: Point| [x * cos + y * sin, -x * sin + y * cos];
    let points: Vec<_> = contour(path).into_iter().map(rotate).collect();
    let (min, max) = points
        .iter()
        .fold((f64::INFINITY, f64::NEG_INFINITY), |(min, max), p| {
            (min.min(p[1]), max.max(p[1]))
        });
    let mut y = (min / gap).ceil() * gap;
    let mut ops = vec![Op::PathBegin(0)];
    while y < max {
        let mut xs: Vec<_> = points
            .iter()
            .zip(points.iter().cycle().skip(1))
            .filter(|&(&a, &b)| (a[1] <= y && b[1] > y) || (b[1] <= y && a[1] > y))
            .map(|(&a, &b)| mix(a, b, (y - a[1]) / (b[1] - a[1]))[0])
            .collect();
        xs.sort_by(f64::total_cmp);
        for pair in xs.chunks_exact(2) {
            let [a, b] = [pair[0], pair[1]];
            ops.push(Op::Move(invert([a, y])));
            if zigzag {
                ops.push(Op::Line(invert([(a + b) / 2.0, y + gap * 0.25])));
            }
            ops.push(Op::Line(invert([b, y])));
        }
        let next = y + gap;
        if next <= y {
            break;
        }
        y = next;
    }
    if ops.len() == 1 {
        ops.clear();
    }
    ops
}

fn paint(el: &Element, path: Vec<Op>, closed: bool, c: Color, width: f64) -> Vec<Op> {
    if path.is_empty() {
        return path;
    }
    let fill = el
        .raw
        .string("backgroundColor")
        .and_then(color)
        .unwrap_or(CLEAR);
    let rough = el.raw.number("roughness", 1.0).clamp(0.0, 2.0);
    let seed = el.raw.number("seed", 1.0) as i32;
    let mut rng = Random(if seed == 0 { 1 } else { seed });
    let mut ops = Vec::new();
    if closed && fill[3] != 0 {
        let pattern = el.raw.string("fillStyle").unwrap_or("solid");
        if matches!(pattern, "hachure" | "cross-hatch" | "zigzag") {
            let gap = (width * 4.0).max(4.0);
            let angles = if pattern == "cross-hatch" {
                &[-PI / 4.0, PI / 4.0][..]
            } else {
                &[-PI / 4.0][..]
            };
            for angle in angles {
                let lines = hatch(&path, *angle, gap, pattern == "zigzag");
                if !lines.is_empty() {
                    ops.extend(if rough == 0.0 {
                        lines
                    } else {
                        rough_path(&lines, &mut rng, rough * 0.35)
                    });
                    ops.push(stroke(fill, (width / 2.0).max(0.5), "solid"));
                }
            }
        } else {
            ops.extend(path.clone());
            ops.push(Op::Fill(fill));
        }
    }
    if c[3] != 0 && width > 0.0 {
        let style = el.raw.string("strokeStyle").unwrap_or("solid");
        if rough == 0.0 {
            ops.extend(path);
            ops.push(stroke(c, width, style));
        } else {
            for r in [rough * 0.85, rough * 0.5] {
                ops.extend(rough_path(&path, &mut rng, r));
                ops.push(stroke(c, width, style));
            }
        }
    }
    ops
}

fn connector(el: &Element, points: &[Point]) -> Vec<Op> {
    let raw = &el.raw;
    let elbow = raw.value("elbowed").and_then(Value::as_bool) == Some(true);
    if points.len() < 3 || raw.value("roundness").is_none_or(Value::is_null) && !elbow {
        return polyline(points.iter().copied(), false);
    }
    let mut path = vec![Op::PathBegin(0), Op::Move(points[0])];
    if elbow {
        for win in points.windows(3) {
            let r = radius(
                el,
                length(sub(win[1], win[0])).min(length(sub(win[2], win[1]))),
            )
            .min(16.0);
            let a = add(win[1], scale(unit(sub(win[0], win[1])), r));
            let b = add(win[1], scale(unit(sub(win[2], win[1])), r));
            path.extend([Op::Line(a), Op::Quad([win[1][0], win[1][1], b[0], b[1]])]);
        }
        path.push(Op::Line(*points.last().unwrap()));
    } else {
        for (i, pair) in points.windows(2).enumerate() {
            let a = pair[0];
            let b = pair[1];
            let prev = points[i.saturating_sub(1)];
            let next = points.get(i + 2).copied().unwrap_or(b);
            let c = add(a, scale(sub(b, prev), 1.0 / 6.0));
            let d = sub(b, scale(sub(next, a), 1.0 / 6.0));
            path.push(Op::Cubic([c[0], c[1], d[0], d[1], b[0], b[1]]));
        }
    }
    path
}

fn arrowhead(kind: &str, at: Point, toward: Point, len: f64, c: Color, width: f64) -> Vec<Op> {
    let u = unit(sub(at, toward));
    let v = normal(u);
    let p = |x: f64, y: f64| add(at, add(scale(u, -x * len), scale(v, y * len)));
    let mut ops = Vec::new();
    let line = |ops: &mut Vec<_>, points: &[Point]| {
        ops.extend(polyline(points.iter().copied(), false));
        ops.push(stroke(c, width, "solid"));
    };
    match kind {
        "arrow" => line(&mut ops, &[p(1.0, -0.5), at, p(1.0, 0.5)]),
        "bar" => line(&mut ops, &[p(0.0, -0.5), p(0.0, 0.5)]),
        "dot" | "circle" | "circle_outline" => {
            let r = if kind == "dot" { 0.25 } else { 0.38 };
            ops.extend(ellipse(p(r, 0.0), len * r, len * r));
            ops.push(if kind == "circle_outline" {
                stroke(c, width, "solid")
            } else {
                Op::Fill(c)
            });
        }
        "triangle" | "triangle_outline" | "diamond" | "diamond_outline" => {
            let mut corners = vec![at, p(1.0, 0.48)];
            if kind.starts_with("diamond") {
                corners.push(p(2.0, 0.0));
            }
            corners.push(p(1.0, -0.48));
            ops.extend(polyline(corners, true));
            ops.push(if kind.ends_with("outline") {
                stroke(c, width, "solid")
            } else {
                Op::Fill(c)
            });
        }
        "crowfoot_one" | "cardinality_one" => line(&mut ops, &[p(0.32, -0.5), p(0.32, 0.5)]),
        "cardinality_exactly_one" => {
            line(&mut ops, &[p(0.15, -0.5), p(0.15, 0.5)]);
            line(&mut ops, &[p(0.65, -0.5), p(0.65, 0.5)]);
        }
        "crowfoot_many"
        | "cardinality_many"
        | "crowfoot_one_or_many"
        | "cardinality_one_or_many"
        | "cardinality_zero_or_many"
        | "cardinality_zero_or_one" => {
            if kind.ends_with("many") {
                line(&mut ops, &[p(0.0, -0.55), p(0.85, 0.0), p(0.0, 0.55)]);
            } else {
                line(&mut ops, &[p(0.24, -0.5), p(0.24, 0.5)]);
            }
            if kind.ends_with("one_or_many") {
                line(&mut ops, &[p(1.15, -0.5), p(1.15, 0.5)]);
            }
            if kind.contains("zero") {
                ops.extend(ellipse(p(1.32, 0.0), len * 0.28, len * 0.28));
                ops.push(stroke(c, width, "solid"));
            }
        }
        _ => {}
    }
    ops
}

fn freedraw(el: &Element, points: &[Point], size: f64, c: Color) -> Vec<Op> {
    let simulate = el.raw.value("simulatePressure").and_then(Value::as_bool) != Some(false);
    let pressures = el
        .raw
        .value("pressures")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .map(|value| value.as_f64().unwrap_or(-1.0))
        .collect::<Vec<_>>();
    let outline = super::freehand::outline(points, &pressures, size, simulate);
    let mut ops = super::freehand::path(&outline);
    if !ops.is_empty() {
        ops.push(Op::Fill(c));
    }
    ops
}

pub(super) fn paint_ops(el: &Element, target: BoardRect, asset: Option<&str>) -> Vec<Op> {
    let (w, h) = (target.width, target.height);
    let raw = &el.raw;
    let c = raw.string("strokeColor").and_then(color).unwrap_or(BLACK);
    let width = raw.number("strokeWidth", 1.0).max(0.0);
    match el.kind {
        Kind::Rectangle => paint(el, rectangle(w, h, radius(el, w.min(h))), true, c, width),
        Kind::Diamond => paint(
            el,
            diamond(w, h, radius(el, w / 2.0), radius(el, h / 2.0)),
            true,
            c,
            width,
        ),
        Kind::Ellipse => paint(
            el,
            ellipse([w / 2.0, h / 2.0], w / 2.0, h / 2.0),
            true,
            c,
            width,
        ),
        Kind::Arrow | Kind::Line => {
            let points = raw.points();
            let path = connector(el, &points);
            let closed = el.kind == Kind::Line
                && points.len() > 2
                && length(sub(points[0], points[points.len() - 1])) <= f64::EPSILON;
            let mut ops = paint(el, path, closed, c, width);
            if el.kind == Kind::Arrow && points.len() >= 2 {
                for (key, i, step) in [
                    ("startArrowhead", 0, 1isize),
                    ("endArrowhead", points.len() - 1, -1),
                ] {
                    let Some(kind) = raw.string(key) else {
                        continue;
                    };
                    let at = points[i];
                    let mut next = i as isize + step;
                    while next >= 0 && next < (points.len() as isize) {
                        let from = points[next as usize];
                        let dist = length(sub(at, from));
                        if dist > 0.0 {
                            ops.extend(arrowhead(
                                kind,
                                at,
                                from,
                                (width * 4.0 + 12.0).min(dist * 0.75),
                                c,
                                width,
                            ));
                            break;
                        }
                        next += step;
                    }
                }
            }
            ops
        }
        Kind::Freedraw => freedraw(el, &raw.points(), width.max(0.1) * 4.25, c),
        Kind::Text => {
            let size = raw.number("fontSize", 20.0).max(0.0);
            let font = raw.number("fontFamily", 1.0) as u16;
            let ratio = match font {
                2 | 7 | 9 => 1.15,
                3 => 1.2,
                _ => 1.25,
            };
            let line = size * ratio;
            let text = raw.string("text").unwrap_or_default();
            let align = match raw.string("textAlign") {
                Some("center") => 1,
                Some("right") => 2,
                _ => 0,
            };
            let space = (h - text.split('\n').count() as f64 * line).max(0.0);
            let y = match raw.string("verticalAlign") {
                Some("middle") => space / 2.0,
                Some("bottom") => space,
                _ => 0.0,
            };
            text.split('\n')
                .enumerate()
                .map(|(i, text)| Op::TextLine {
                    font,
                    size,
                    color: c,
                    x: [0.0, w / 2.0, w][align],
                    baseline: y + size + (i as f64) * line,
                    width: w,
                    align: align as u8,
                    text: text.to_owned(),
                })
                .collect()
        }
        Kind::Image => {
            let dst = BoardRect {
                x: 0.0,
                y: 0.0,
                width: w,
                height: h,
            };
            let status = raw.string("status");
            let Some(file) = raw
                .string("fileId")
                .filter(|_| asset.is_some() && !matches!(status, Some("error" | "pending")))
            else {
                return vec![Op::Placeholder {
                    kind: u8::from(status == Some("error")),
                    rect: dst,
                    label: if status == Some("error") {
                        "Image unavailable"
                    } else {
                        "Image pending"
                    }
                    .into(),
                }];
            };
            let mut crop = BoardRect {
                x: 0.0,
                y: 0.0,
                width: 1.0,
                height: 1.0,
            };
            if let Some(fields) = raw.value("crop") {
                let n = |key| fields.get(key).and_then(Value::as_f64);
                if let (Some(nw), Some(nh)) = (n("naturalWidth"), n("naturalHeight"))
                    && nw > 0.0
                    && nh > 0.0
                {
                    crop.x = (n("x").unwrap_or(0.0) / nw).clamp(0.0, 1.0);
                    crop.y = (n("y").unwrap_or(0.0) / nh).clamp(0.0, 1.0);
                    crop.width = (n("width").unwrap_or(nw) / nw).clamp(0.0, 1.0 - crop.x);
                    crop.height = (n("height").unwrap_or(nh) / nh).clamp(0.0, 1.0 - crop.y);
                }
            }
            let flip = raw
                .value("scale")
                .and_then(Value::as_array)
                .map_or(0, |values| {
                    u8::from(
                        values
                            .first()
                            .and_then(Value::as_f64)
                            .is_some_and(|n| n < 0.0),
                    ) | u8::from(
                        values
                            .get(1)
                            .and_then(Value::as_f64)
                            .is_some_and(|n| n < 0.0),
                    ) << 1
                });
            vec![Op::Image {
                file_id: file.into(),
                dst,
                crop,
                flip,
            }]
        }
        Kind::Frame | Kind::MagicFrame => {
            let mut path = rectangle(w, h, 0.0);
            path.push(stroke(
                c,
                1.0,
                if el.kind == Kind::MagicFrame {
                    "dashed"
                } else {
                    "solid"
                },
            ));
            path
        }
        Kind::Embeddable | Kind::Iframe => vec![Op::Placeholder {
            kind: 2,
            rect: BoardRect {
                x: 0.0,
                y: 0.0,
                width: w,
                height: h,
            },
            label: if el.kind == Kind::Iframe {
                "Embedded frame"
            } else {
                "Embedded content"
            }
            .into(),
        }],
    }
}

pub(super) fn bounds(rect: BoardRect, angle: f64, ops: &[Op]) -> BoardRect {
    let (sin, cos) = angle.sin_cos();
    let center = [rect.width / 2.0, rect.height / 2.0];
    let at = |point| {
        let [x, y] = sub(point, center);
        [
            rect.x + center[0] + x * cos - y * sin,
            rect.y + center[1] + x * sin + y * cos,
        ]
    };
    let mut min = [f64::INFINITY; 2];
    let mut max = [f64::NEG_INFINITY; 2];
    let mut add_point = |p| {
        let p = at(p);
        for i in 0..2 {
            min[i] = min[i].min(p[i]);
            max[i] = max[i].max(p[i]);
        }
    };
    for p in [
        [0.0, 0.0],
        [rect.width, 0.0],
        [rect.width, rect.height],
        [0.0, rect.height],
    ] {
        add_point(p);
    }
    let mut padding: f64 = 0.0;
    for op in ops {
        match op {
            Op::Move(p) | Op::Line(p) => add_point(*p),
            Op::Quad(p) => {
                for p in p.chunks_exact(2) {
                    add_point([p[0], p[1]]);
                }
            }
            Op::Cubic(p) => {
                for p in p.chunks_exact(2) {
                    add_point([p[0], p[1]]);
                }
            }
            Op::Stroke { width, .. } => padding = padding.max(width / 2.0),
            _ => {}
        }
    }
    BoardRect {
        x: min[0] - padding,
        y: min[1] - padding,
        width: max[0] - min[0] + padding * 2.0,
        height: max[1] - min[1] + padding * 2.0,
    }
}
