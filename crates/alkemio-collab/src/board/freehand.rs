// SPDX-License-Identifier: EUPL-1.2 AND MIT
// The pressure and outline algorithm is adapted from perfect-freehand 1.2.0.
// See PERFECT-FREEHAND-LICENSE.txt.

use std::f64::consts::PI;

use super::akdl::Op;
use super::geometry::{add, length, mix, scale, sub};

type Point = [f64; 2];
const TURN: f64 = PI + 0.0001;
const SIMULATED_PRESSURE_RATE: f64 = 0.275;

#[derive(Clone, Copy)]
struct Sample {
    point: Point,
    pressure: f64,
    direction: Point,
    distance: f64,
    traveled: f64,
}

fn dot(a: Point, b: Point) -> f64 {
    a[0] * b[0] + a[1] * b[1]
}
fn cross(a: Point) -> Point {
    [a[1], -a[0]]
}
fn rotate(point: Point, center: Point, angle: f64) -> Point {
    let (sin, cos) = angle.sin_cos();
    let [x, y] = sub(point, center);
    add(center, [x * cos - y * sin, x * sin + y * cos])
}

/// These are the persisted-stroke options used by Excalidraw 0.5.3: completed
/// stroke, smoothing and streamline 0.5, thinning 0.6, sine-out easing.
fn samples(points: &[Point], pressure: &[f64], size: f64) -> Vec<Sample> {
    let Some(&first) = points.first() else {
        return Vec::new();
    };
    let source: Vec<_> = match points {
        [a, b] => std::iter::once((*a, pressure.first().copied()))
            .chain((1..=4).map(|i| (mix(*a, *b, f64::from(i) / 4.0), None)))
            .collect(),
        [a] => vec![
            (*a, pressure.first().copied()),
            (add(*a, [1.0, 1.0]), pressure.first().copied()),
        ],
        _ => points
            .iter()
            .enumerate()
            .map(|(i, &point)| (point, pressure.get(i).copied()))
            .collect(),
    };
    let mut result = vec![Sample {
        point: first,
        pressure: source[0].1.filter(|p| *p >= 0.0).unwrap_or(0.25),
        direction: [0.0, 0.0],
        distance: 0.0,
        traveled: 0.0,
    }];
    let mut reached_size = false;
    let mut traveled = 0.0;
    let last_index = source.len() - 1;
    for (i, (point, pressure)) in source.into_iter().enumerate().skip(1) {
        let last = result.last().unwrap().point;
        let point = if i == last_index {
            point
        } else {
            mix(last, point, 0.575)
        };
        let distance = length(sub(last, point));
        if distance == 0.0 {
            continue;
        }
        traveled += distance;
        if i < last_index && !reached_size {
            if traveled < size {
                continue;
            }
            reached_size = true;
        }
        result.push(Sample {
            point,
            pressure: pressure.filter(|p| *p >= 0.0).unwrap_or(0.5),
            direction: scale(sub(last, point), 1.0 / distance),
            distance,
            traveled,
        });
    }
    if let Some(second) = result.get(1) {
        result[0].direction = second.direction;
    }
    result
}

fn simulated(last: f64, distance: f64, size: f64) -> f64 {
    let speed = (distance / size).min(1.0);
    (last + (1.0 - speed - last) * (speed * SIMULATED_PRESSURE_RATE)).min(1.0)
}
fn radius(size: f64, pressure: f64) -> f64 {
    size * ((0.5 - 0.6 * (0.5 - pressure)) * PI / 2.0).sin()
}

fn arc(
    point: Point,
    center: Point,
    angle: f64,
    segments: u32,
    limit_included: bool,
    include_start: bool,
) -> Vec<Point> {
    let step = 1.0 / f64::from(segments);
    let mut t = if include_start { 0.0 } else { step };
    let mut result = Vec::new();
    while t < 1.0 || limit_included && t == 1.0 {
        result.push(rotate(point, center, angle * t));
        t += step;
    }
    result
}

pub(super) fn outline(points: &[Point], pressure: &[f64], size: f64, simulate: bool) -> Vec<Point> {
    if size <= 0.0 {
        return Vec::new();
    }
    let samples = samples(points, pressure, size);
    let (Some(first), Some(last)) = (samples.first(), samples.last()) else {
        return Vec::new();
    };
    let mut last_pressure = samples
        .iter()
        .take(10)
        .fold(first.pressure, |prev, sample| {
            let p = if simulate {
                simulated(prev, sample.distance, size)
            } else {
                sample.pressure
            };
            (prev + p) / 2.0
        });
    let mut left = Vec::new();
    let mut right = Vec::new();
    let mut r = radius(size, last.pressure);
    let mut first_radius = None;
    let mut previous_direction = first.direction;
    let mut last_left = first.point;
    let mut last_right = first.point;
    let mut previous_corner = false;
    let minimum = (size * 0.5).powi(2);
    for (i, sample) in samples.iter().enumerate() {
        let after = samples.get(i + 1);
        if after.is_some() && last.traveled - sample.traveled < 3.0 {
            continue;
        }
        let pressure = if simulate {
            simulated(last_pressure, sample.distance, size)
        } else {
            sample.pressure
        };
        r = radius(size, pressure);
        first_radius.get_or_insert(r);
        r = r.max(0.01);
        let next = after.map_or(sample.direction, |next| next.direction);
        let facing = after.map_or(1.0, |_| dot(sample.direction, next));
        if dot(sample.direction, previous_direction) < 0.0 && !previous_corner || facing < 0.0 {
            let normal = scale(cross(previous_direction), r);
            let l = arc(
                sub(sample.point, normal),
                sample.point,
                TURN,
                13,
                true,
                true,
            );
            let rr = arc(
                add(sample.point, normal),
                sample.point,
                -TURN,
                13,
                true,
                true,
            );
            last_left = *l.last().unwrap();
            last_right = *rr.last().unwrap();
            left.extend(l);
            right.extend(rr);
            if facing < 0.0 {
                previous_corner = true;
            }
            continue;
        }
        previous_corner = false;
        if after.is_none() {
            let normal = scale(cross(sample.direction), r);
            left.push(sub(sample.point, normal));
            right.push(add(sample.point, normal));
            continue;
        }
        let normal = scale(cross(mix(next, sample.direction, facing)), r);
        let l = sub(sample.point, normal);
        let rr = add(sample.point, normal);
        let d = sub(last_left, l);
        if i <= 1 || dot(d, d) > minimum {
            left.push(l);
            last_left = l;
        }
        let d = sub(last_right, rr);
        if i <= 1 || dot(d, d) > minimum {
            right.push(rr);
            last_right = rr;
        }
        previous_direction = sample.direction;
        last_pressure = pressure;
    }
    if samples.len() == 1 {
        let v = cross([-1.0, -1.0]);
        let start = add(
            first.point,
            scale(v, -first_radius.unwrap_or(r) / length(v)),
        );
        return arc(start, first.point, 2.0 * TURN, 13, true, false);
    }
    let start_cap = arc(right[0], first.point, TURN, 13, true, false);
    let end_start = add(last.point, scale(cross(scale(last.direction, -1.0)), r));
    left.extend(arc(end_start, last.point, 3.0 * TURN, 29, false, false));
    left.extend(right.into_iter().rev());
    left.extend(start_cap);
    left
}

pub(super) fn path(outline: &[Point]) -> Vec<Op> {
    let Some(&first) = outline.first() else {
        return Vec::new();
    };
    let mut path = vec![Op::PathBegin(0), Op::Move(first)];
    for (&[x, y], &next) in outline.iter().zip(outline.iter().cycle().skip(1)) {
        let [m, n] = mix([x, y], next, 0.5);
        path.push(Op::Quad([x, y, m, n]));
    }
    path.extend([Op::Line(first), Op::Close]);
    path
}
