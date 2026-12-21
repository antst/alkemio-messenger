// SPDX-License-Identifier: EUPL-1.2

use std::{
    cmp::Ordering,
    collections::{BinaryHeap, HashMap},
};

use alkemio_domain::{BoardPoint, BoardRect, DomainResult};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::protocol;

use super::{
    BoardElement,
    binding::{box_of, linear_points, set_points},
    edit::Edit,
    geometry,
    hit::{center, inflate, point, translate},
};

// Excalidraw uses a 40-unit lead at a binding. The shorter obstacle
// clearance leaves enough space for the stroke and rounded elbows between
// nearby elements. Both distances are in scene units, independent of zoom.
const BINDING_LEAD: f64 = 40.;
const ROUTE_CLEARANCE: f64 = 8.;

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Debug)]
enum Heading {
    Left,
    Right,
    Up,
    Down,
}
impl Heading {
    fn reverse(self) -> Self {
        match self {
            Self::Left => Self::Right,
            Self::Right => Self::Left,
            Self::Up => Self::Down,
            Self::Down => Self::Up,
        }
    }

    fn horizontal(self) -> bool {
        matches!(self, Self::Left | Self::Right)
    }
    fn between(a: BoardPoint, b: BoardPoint) -> Option<Self> {
        if a.y == b.y && a.x != b.x {
            Some(if a.x < b.x { Self::Right } else { Self::Left })
        } else if a.x == b.x && a.y != b.y {
            Some(if a.y < b.y { Self::Down } else { Self::Up })
        } else {
            None
        }
    }
}

#[derive(Clone, Copy, Default)]
struct Boundary {
    heading: Option<Heading>,
    pin: bool,
}

impl Boundary {
    fn lead(heading: Option<Heading>) -> Self {
        Self {
            heading,
            pin: false,
        }
    }
    fn pin(heading: Heading) -> Self {
        Self {
            heading: Some(heading),
            pin: true,
        }
    }

    fn permits(self, heading: Heading) -> bool {
        self.heading.is_none_or(|fixed| {
            if self.pin {
                // Excalidraw merges collinear neighbors during replay.
                // A corner at the pin keeps its world-space span intact.
                fixed.horizontal() != heading.horizontal()
            } else {
                fixed != heading.reverse()
            }
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
struct Segment {
    start: [f64; 2],
    end: [f64; 2],
    index: usize,
}

#[derive(Clone, Copy)]
struct Pin {
    start: BoardPoint,
    end: BoardPoint,
    heading: Heading,
}

fn pins(arrow: &BoardElement, delta: BoardPoint) -> Vec<(usize, Pin)> {
    let origin = position(arrow);
    let resolve = |[x, y]: [f64; 2]| translate(origin, x + delta.x, y + delta.y);
    let mut pins: Vec<_> = arrow
        .value("fixedSegments")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|raw| {
            let segment: Segment = serde_json::from_value(raw.clone()).ok()?;
            let start = resolve(segment.start);
            let end = resolve(segment.end);
            let heading = Heading::between(start, end)?;
            Some((
                segment.index,
                Pin {
                    start,
                    end,
                    heading,
                },
            ))
        })
        .collect();
    pins.sort_by_key(|(index, _)| *index);
    pins.dedup_by_key(|(index, _)| *index);
    pins
}

fn position(element: &BoardElement) -> BoardPoint {
    point(element.number("x", 0.), element.number("y", 0.))
}

pub(super) fn set_pin(
    edit: &mut Edit,
    arrow: &BoardElement,
    elements: &[BoardElement],
    index: usize,
    pinned: bool,
) -> DomainResult<()> {
    let points = linear_points(arrow);
    if index <= 1 || index >= points.len().saturating_sub(1) {
        return Err(protocol("only interior elbow segments can be pinned"));
    }
    let start = points[index - 1];
    let end = points[index];
    let heading = Heading::between(start, end)
        .ok_or_else(|| protocol("only orthogonal elbow segments can be pinned"))?;
    let old = pins(arrow, point(0., 0.));
    if old.iter().any(|(i, _)| *i == index) == pinned {
        return Ok(());
    }
    let mut next = old;
    next.retain(|(i, _)| *i != index);
    if pinned {
        next.push((
            index,
            Pin {
                start,
                end,
                heading,
            },
        ));
        next.sort_by_key(|(i, _)| *i);
        // Pin the segment the user sees, without moving any geometry.
        let origin = points[0];
        let fixed: Vec<_> = next
            .into_iter()
            .map(|(index, pin)| relative(pin, index, origin))
            .collect();
        edit.set(&arrow.id, "fixedSegments", json!(fixed));
    } else {
        write_route(
            edit,
            &arrow.id,
            Some(arrow),
            elements,
            [points[0], *points.last().unwrap()],
            next.into_iter().map(|(_, pin)| pin).collect(),
        );
    }
    Ok(())
}

pub(super) fn reroute(
    edit: &mut Edit,
    id: &str,
    arrow: Option<&BoardElement>,
    elements: &[BoardElement],
    ends: [BoardPoint; 2],
    pin_translation: BoardPoint,
) {
    let pins = arrow.map_or_else(Vec::new, |arrow| {
        pins(arrow, pin_translation)
            .into_iter()
            .map(|(_, p)| p)
            .collect()
    });
    write_route(edit, id, arrow, elements, ends, pins);
}

fn relative(pin: Pin, index: usize, origin: BoardPoint) -> Segment {
    let relative = |p: BoardPoint| [p.x - origin.x, p.y - origin.y];
    Segment {
        start: relative(pin.start),
        end: relative(pin.end),
        index,
    }
}

fn write_route(
    edit: &mut Edit,
    id: &str,
    arrow: Option<&BoardElement>,
    elements: &[BoardElement],
    [start, end]: [BoardPoint; 2],
    pins: Vec<Pin>,
) {
    let target = |key| {
        edit.patch
            .get(id)
            .and_then(|fields| fields.get(key))
            .map_or_else(|| arrow.and_then(|e| e.value(key)), Option::as_ref)
            .and_then(|value| value.get("elementId"))
            .and_then(Value::as_str)
    };
    let targets = [target("startBinding"), target("endBinding")];
    let obstacles: Vec<_> = elements
        .iter()
        .filter(|e| {
            matches!(
                e.string("type"),
                Some(
                    "rectangle"
                        | "ellipse"
                        | "diamond"
                        | "text"
                        | "image"
                        | "embeddable"
                        | "iframe"
                )
            ) && e.string("containerId").is_none()
                && e.value("isDeleted").and_then(Value::as_bool) != Some(true)
        })
        .filter_map(|e| {
            let projected = edit.project(e);
            let element = projected.as_ref().unwrap_or(e);
            let rect = geometry::bounds(box_of(element), element.number("angle", 0.), &[]);
            let padded = inflate(
                rect,
                ROUTE_CLEARANCE + element.number("strokeWidth", 1.).max(0.) / 2.,
            );
            padded.is_valid().then_some((e.id.as_str(), rect, padded))
        })
        .collect();
    let port = |which: usize, p: BoardPoint| {
        let Some((id, body, padded)) = obstacles
            .iter()
            .copied()
            .find(|(id, _, _)| Some(*id) == targets[which])
        else {
            return (p, None);
        };
        let c = center(body);
        let dx = (p.x - c.x) / body.width.max(1.);
        let dy = (p.y - c.y) / body.height.max(1.);
        let (heading, exit) = if dx.abs() >= dy.abs() {
            if dx < 0. {
                (Heading::Left, point(padded.x.min(p.x - BINDING_LEAD), p.y))
            } else {
                (
                    Heading::Right,
                    point((padded.x + padded.width).max(p.x + BINDING_LEAD), p.y),
                )
            }
        } else if dy < 0. {
            (Heading::Up, point(p.x, padded.y.min(p.y - BINDING_LEAD)))
        } else {
            (
                Heading::Down,
                point(p.x, (padded.y + padded.height).max(p.y + BINDING_LEAD)),
            )
        };
        // Shorten the lead if another shape occupies its lane. Overlapping
        // padded boxes may already contain the anchor, in which case the
        // route starts in their shared clearance area.
        let mut stop = exit;
        for (_, _, other) in obstacles.iter().filter(|(other_id, _, _)| *other_id != id) {
            match heading {
                Heading::Right
                    if other.y < p.y && p.y < other.y + other.height && other.x >= p.x =>
                {
                    stop.x = stop.x.min(other.x)
                }
                Heading::Left
                    if other.y < p.y
                        && p.y < other.y + other.height
                        && other.x + other.width <= p.x =>
                {
                    stop.x = stop.x.max(other.x + other.width)
                }
                Heading::Down if other.x < p.x && p.x < other.x + other.width && other.y >= p.y => {
                    stop.y = stop.y.min(other.y)
                }
                Heading::Up
                    if other.x < p.x
                        && p.x < other.x + other.width
                        && other.y + other.height <= p.y =>
                {
                    stop.y = stop.y.max(other.y + other.height)
                }
                _ => {}
            }
        }
        (stop, Heading::between(p, stop))
    };
    let (mut a, initial) = port(0, start);
    let (mut b, final_heading) = port(1, end);
    // Opposed bindings can be closer than two leads. Meeting at the
    // midpoint keeps both lead segments inside the gap between the shapes.
    match (initial, final_heading) {
        (Some(Heading::Right), Some(Heading::Left)) if start.x <= end.x && a.x > b.x => {
            a.x = start.x + (end.x - start.x) / 2.;
            b.x = a.x;
        }
        (Some(Heading::Left), Some(Heading::Right)) if start.x >= end.x && a.x < b.x => {
            a.x = end.x + (start.x - end.x) / 2.;
            b.x = a.x;
        }
        (Some(Heading::Down), Some(Heading::Up)) if start.y <= end.y && a.y > b.y => {
            a.y = start.y + (end.y - start.y) / 2.;
            b.y = a.y;
        }
        (Some(Heading::Up), Some(Heading::Down)) if start.y >= end.y && a.y < b.y => {
            a.y = end.y + (start.y - end.y) / 2.;
            b.y = a.y;
        }
        _ => {}
    }
    let obstacles: Vec<_> = obstacles
        .into_iter()
        .map(|(_, body, padded)| (body, padded))
        .collect();

    let mut knots = Vec::new();
    push(&mut knots, start, false);
    push(&mut knots, a, false);
    let mut current = a;
    let mut heading = Boundary::lead(Heading::between(start, a));
    let final_heading = Boundary::lead(Heading::between(b, end));
    for pin in &pins {
        for p in route(
            current,
            pin.start,
            heading,
            Boundary::pin(pin.heading),
            &obstacles,
        ) {
            push(&mut knots, p, false);
        }
        push(&mut knots, pin.start, true);
        push(&mut knots, pin.end, true);
        current = pin.end;
        heading = Boundary::pin(pin.heading);
    }
    for p in route(current, b, heading, final_heading, &obstacles) {
        push(&mut knots, p, false);
    }
    push(&mut knots, end, false);
    let mut points: Vec<_> = knots.into_iter().map(|(p, _)| p).collect();
    if points.len() == 1 {
        points.push(end);
    }
    let mut after = 0;
    let fixed: Vec<_> = pins
        .into_iter()
        .filter_map(|pin| {
            let i = points
                .windows(2)
                .enumerate()
                .skip(after)
                .find(|(_, pair)| pair[0] == pin.start && pair[1] == pin.end)?
                .0
                + 1;
            after = i;
            Some(relative(pin, i, points[0]))
        })
        .collect();
    set_points(edit, id, &points);
    edit.set(
        id,
        "fixedSegments",
        if fixed.is_empty() {
            Value::Null
        } else {
            json!(fixed)
        },
    );
    edit.set(id, "startIsSpecial", Value::Null);
    edit.set(id, "endIsSpecial", Value::Null);
}

fn push(points: &mut Vec<(BoardPoint, bool)>, point: BoardPoint, protect: bool) {
    if let Some((previous, keep)) = points.last_mut()
        && *previous == point
    {
        *keep |= protect;
        return;
    }
    let n = points.len();
    if n >= 2 && !points[n - 1].1 {
        let a = points[n - 2].0;
        let b = points[n - 1].0;
        if (a.x == b.x && b.x == point.x) || (a.y == b.y && b.y == point.y) {
            points.pop();
        }
    }
    points.push((point, protect));
}

fn route(
    a: BoardPoint,
    b: BoardPoint,
    heading: Boundary,
    after: Boundary,
    obstacles: &[(BoardRect, BoardRect)],
) -> Vec<BoardPoint> {
    if a == b {
        return vec![b];
    }
    search(
        a,
        b,
        heading,
        after,
        obstacles.iter().map(|&(_, padded)| padded),
    )
    // Touching clearance boxes can close a corridor with visible room.
    // Retry with the shape's actual outline bounds before giving way.
    .or_else(|| {
        search(
            a,
            b,
            heading,
            after,
            obstacles.iter().map(|&(body, _)| body),
        )
    })
    // A pin or binding may be enclosed by overlapping shapes. Keep
    // that constraint editable even when there is no clear corridor.
    .unwrap_or_else(|| vec![point(a.x, b.y), b])
}

fn search(
    a: BoardPoint,
    b: BoardPoint,
    heading: Boundary,
    after: Boundary,
    obstacles: impl Iterator<Item = BoardRect>,
) -> Option<Vec<BoardPoint>> {
    // An anchor or user pin can deliberately start inside another shape.
    // Avoid the remaining shapes on the unpinned interval.
    let inside = |r: BoardRect, p: BoardPoint| {
        p.x > r.x && p.x < r.x + r.width && p.y > r.y && p.y < r.y + r.height
    };
    let obstacles: Vec<_> = obstacles
        .filter(|r| !inside(*r, a) && !inside(*r, b))
        .collect();
    let mut xs = vec![a.x, b.x];
    let mut ys = vec![a.y, b.y];
    for r in &obstacles {
        xs.extend([r.x, r.x + r.width]);
        ys.extend([r.y, r.y + r.height]);
    }
    for axis in [&mut xs, &mut ys] {
        let low = axis.iter().copied().fold(f64::INFINITY, f64::min);
        let high = axis.iter().copied().fold(f64::NEG_INFINITY, f64::max);
        axis.extend([low - BINDING_LEAD, high + BINDING_LEAD]);
        axis.sort_by(f64::total_cmp);
        axis.dedup_by(|a, b| *a == *b);
    }
    let grid = Grid { xs, ys, obstacles };
    grid.search(a, b, heading, after)
        .or_else(|| grid.search(a, b, Boundary::default(), Boundary::default()))
}

struct Grid {
    xs: Vec<f64>,
    ys: Vec<f64>,
    obstacles: Vec<BoardRect>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
struct Node {
    x: usize,
    y: usize,
    heading: Option<Heading>,
}

#[derive(Clone, Copy, PartialEq)]
struct Queue {
    estimate: f64,
    cost: f64,
    node: Node,
}
impl Eq for Queue {}
impl PartialOrd for Queue {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}
impl Ord for Queue {
    fn cmp(&self, other: &Self) -> Ordering {
        other
            .estimate
            .total_cmp(&self.estimate)
            .then_with(|| self.cost.total_cmp(&other.cost))
            .then_with(|| other.node.cmp(&self.node))
    }
}

impl Grid {
    fn point(&self, node: Node) -> BoardPoint {
        point(self.xs[node.x], self.ys[node.y])
    }

    fn clear(&self, a: BoardPoint, b: BoardPoint) -> bool {
        self.obstacles.iter().all(|r| {
            if a.y == b.y {
                a.y <= r.y
                    || a.y >= r.y + r.height
                    || a.x.max(b.x) <= r.x
                    || a.x.min(b.x) >= r.x + r.width
            } else {
                a.x <= r.x
                    || a.x >= r.x + r.width
                    || a.y.max(b.y) <= r.y
                    || a.y.min(b.y) >= r.y + r.height
            }
        })
    }

    fn search(
        &self,
        a: BoardPoint,
        b: BoardPoint,
        heading: Boundary,
        after: Boundary,
    ) -> Option<Vec<BoardPoint>> {
        let index = |axis: &[f64], value: f64| {
            axis.binary_search_by(|v| {
                if *v == value {
                    Ordering::Equal
                } else {
                    v.total_cmp(&value)
                }
            })
            .ok()
        };
        let start = Node {
            x: index(&self.xs, a.x)?,
            y: index(&self.ys, a.y)?,
            heading: heading.heading,
        };
        let goal = (index(&self.xs, b.x)?, index(&self.ys, b.y)?);
        let distance = |p: BoardPoint, q: BoardPoint| (p.x - q.x).abs() + (p.y - q.y).abs();
        let mut queue = BinaryHeap::from([Queue {
            estimate: distance(a, b),
            cost: 0.,
            node: start,
        }]);
        let mut visited = HashMap::from([(start, (0., None::<Node>))]);
        while let Some(Queue { cost, node, .. }) = queue.pop() {
            if cost > visited[&node].0 {
                continue;
            }
            if (node.x, node.y) == goal && node.heading.is_none_or(|h| after.permits(h)) {
                let mut path = Vec::new();
                let mut current = node;
                while let Some(previous) = visited[&current].1 {
                    path.push(self.point(current));
                    current = previous;
                }
                path.reverse();
                return Some(path);
            }
            let at = self.point(node);
            for (x, y, direction) in [
                (node.x.checked_sub(1), Some(node.y), Heading::Left),
                (
                    (node.x + 1 < self.xs.len()).then_some(node.x + 1),
                    Some(node.y),
                    Heading::Right,
                ),
                (Some(node.x), node.y.checked_sub(1), Heading::Up),
                (
                    Some(node.x),
                    (node.y + 1 < self.ys.len()).then_some(node.y + 1),
                    Heading::Down,
                ),
            ] {
                let (Some(x), Some(y)) = (x, y) else {
                    continue;
                };
                if node.heading == Some(direction.reverse())
                    || node == start && !heading.permits(direction)
                {
                    continue;
                }
                let next = Node {
                    x,
                    y,
                    heading: Some(direction),
                };
                let to = self.point(next);
                if !self.clear(at, to) {
                    continue;
                }
                // Price a bend like an extra clearance-width run, to avoid
                // short zigzags without making long detours free.
                let turns = if node.heading.is_some_and(|last| last != direction) {
                    ROUTE_CLEARANCE
                } else {
                    0.
                };
                let finish = if (x, y) == goal && after.heading.is_some_and(|h| h != direction) {
                    ROUTE_CLEARANCE
                } else {
                    0.
                };
                let cost = cost + distance(at, to) + turns + finish;
                if !cost.is_finite()
                    || visited
                        .get(&next)
                        .is_some_and(|(previous, _)| *previous <= cost)
                {
                    continue;
                }
                visited.insert(next, (cost, Some(node)));
                queue.push(Queue {
                    estimate: cost + distance(to, b),
                    cost,
                    node: next,
                });
            }
        }
        None
    }
}
