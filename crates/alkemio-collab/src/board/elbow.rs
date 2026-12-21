// SPDX-License-Identifier: EUPL-1.2

use std::{
    cmp::Ordering,
    collections::{BinaryHeap, HashMap},
    ops::Range,
};

use alkemio_domain::{BoardPoint, BoardRect, DomainResult};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::protocol;

use super::{
    BoardElement,
    binding::{box_of, linear_points, set_points, world_point},
    edit::Edit,
    geometry,
    hit::{center, inflate, point, rect, translate},
    scene::{Scene, intersection, union},
};

// Excalidraw uses a 40-unit lead at a binding. The shorter obstacle
// clearance leaves enough space for the stroke and rounded elbows between
// nearby elements. Both distances are in scene units, independent of zoom.
const BINDING_LEAD: f64 = 40.;
const ROUTE_CLEARANCE: f64 = 8.;

#[derive(Clone, Copy, PartialEq)]
pub(super) struct Obstacle {
    body: BoardRect,
    pub padded: BoardRect,
}

impl Obstacle {
    pub(super) fn read(element: &BoardElement) -> Option<Self> {
        if !matches!(
            element.string("type"),
            Some("rectangle" | "ellipse" | "diamond" | "text" | "image" | "embeddable" | "iframe")
        ) || element.string("containerId").is_some()
            || element.value("isDeleted").and_then(Value::as_bool) == Some(true)
        {
            return None;
        }
        let body = geometry::bounds(box_of(element), element.number("angle", 0.), &[]);
        let padded = inflate(
            body,
            ROUTE_CLEARANCE + element.number("strokeWidth", 1.).max(0.) / 2.,
        );
        (body.is_valid() && padded.is_valid()).then_some(Self { body, padded })
    }
}

/// Overlay just the shapes transformed in this edit on the retained tree.
/// Preview routing can query their new positions before Scene refresh or a
/// Yjs commit. The same overlay is used by all attached arrows in a drag.
pub(super) struct Obstacles<'a> {
    scene: &'a Scene,
    moved: HashMap<String, Option<Obstacle>>,
    #[cfg(test)]
    queries: std::cell::Cell<(usize, usize)>,
}

impl<'a> Obstacles<'a> {
    pub(super) fn new(scene: &'a Scene, edit: &Edit) -> Self {
        let moved = edit
            .patch
            .keys()
            .filter_map(|id| {
                let old = scene.obstacle(id)?;
                let projected = edit.project(scene.obstacle_element(id)?)?;
                let next = Obstacle::read(&projected);
                (next != Some(old)).then(|| (id.clone(), next))
            })
            .collect();
        Self {
            scene,
            moved,
            #[cfg(test)]
            queries: std::cell::Cell::default(),
        }
    }

    fn get(&self, id: &str) -> Option<Obstacle> {
        self.moved
            .get(id)
            .copied()
            .unwrap_or_else(|| self.scene.obstacle(id))
    }

    fn query(&self, area: BoardRect) -> Vec<(String, Obstacle)> {
        let base = self
            .scene
            .query_obstacles(area)
            .into_iter()
            .filter_map(|id| {
                if self.moved.contains_key(&id) {
                    return None;
                }
                let obstacle = self.scene.obstacle(&id)?;
                Some((id, obstacle))
            });
        let selected: Vec<_> = base
            .chain(self.moved.iter().filter_map(|(id, obstacle)| {
                let obstacle = (*obstacle)?;
                intersection(obstacle.padded, area).map(|_| (id.clone(), obstacle))
            }))
            .collect();
        #[cfg(test)]
        {
            let (queries, most) = self.queries.get();
            self.queries.set((queries + 1, most.max(selected.len())));
        }
        selected
    }

    fn bounds(&self, route: BoardRect) -> BoardRect {
        // Old positions may increase the last search window. They cannot
        // change its collision tests and don't enter the initial search.
        self.scene
            .obstacle_bounds()
            .into_iter()
            .chain(
                self.moved
                    .values()
                    .flatten()
                    .map(|obstacle| obstacle.padded),
            )
            .fold(route, union)
    }
}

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

#[derive(Clone, Copy, Default, PartialEq, Eq)]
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

    fn reverse(self) -> Self {
        Self {
            heading: self.heading.map(Heading::reverse),
            ..self
        }
    }

    fn relax_lead(self) -> Self {
        if self.pin { self } else { Self::default() }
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

fn stored_segments(arrow: &BoardElement) -> Vec<Segment> {
    let mut segments: Vec<Segment> = arrow
        .value("fixedSegments")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|raw| serde_json::from_value(raw.clone()).ok())
        .collect();
    segments.sort_by_key(|segment| segment.index);
    segments.dedup_by_key(|segment| segment.index);
    segments
}

fn pins(arrow: &BoardElement, delta: BoardPoint) -> Vec<(usize, Pin)> {
    let resolve = |raw| {
        let p = world_point(arrow, raw);
        translate(p, delta.x, delta.y)
    };
    stored_segments(arrow)
        .into_iter()
        .filter_map(|segment| {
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
        .collect()
}

/// Report the same interior orthogonal spans that can be pinned by set_pin.
pub(super) fn inspect_segments(arrow: &BoardElement) -> (Vec<u64>, Vec<u64>) {
    let points = linear_points(arrow);
    let valid = (2..points.len().saturating_sub(1))
        .filter(|&index| Heading::between(points[index - 1], points[index]).is_some())
        .map(|index| index as u64)
        .collect::<Vec<_>>();
    let pinned = pins(arrow, point(0., 0.))
        .into_iter()
        .map(|(index, _)| index as u64)
        .filter(|index| valid.binary_search(index).is_ok())
        .collect();
    (valid, pinned)
}

pub(super) fn set_pin(
    edit: &mut Edit,
    arrow: &BoardElement,
    obstacles: &Obstacles<'_>,
    index: usize,
    pinned: bool,
) -> DomainResult<()> {
    let points = linear_points(arrow);
    if index <= 1 || index >= points.len().saturating_sub(1) {
        return Err(protocol("only interior elbow segments can be pinned"));
    }
    if Heading::between(points[index - 1], points[index]).is_none() {
        return Err(protocol("only orthogonal elbow segments can be pinned"));
    }
    let existing = pins(arrow, point(0., 0.));
    if existing.iter().any(|(i, _)| *i == index) == pinned {
        return Ok(());
    }
    if pinned {
        let mut segments = stored_segments(arrow);
        segments.retain(|segment| segment.index != index);
        // Store the original local endpoints. Rotating to world and back
        // risks losing orthogonality or shifting a nonzero first point.
        let local = arrow.points();
        segments.push(Segment {
            start: local[index - 1],
            end: local[index],
            index,
        });
        segments.sort_by_key(|segment| segment.index);
        edit.set(&arrow.id, "fixedSegments", json!(segments));
    } else {
        let next = existing
            .into_iter()
            .filter(|(i, _)| *i != index)
            .map(|(_, pin)| pin)
            .collect();
        write_route(
            edit,
            &arrow.id,
            Some(arrow),
            obstacles,
            [points[0], *points.last().unwrap()],
            next,
        );
    }
    Ok(())
}

pub(super) fn reroute(
    edit: &mut Edit,
    id: &str,
    arrow: Option<&BoardElement>,
    obstacles: &Obstacles<'_>,
    ends: [BoardPoint; 2],
    pin_translation: BoardPoint,
) {
    let pins = arrow.map_or_else(Vec::new, |arrow| {
        pins(arrow, pin_translation)
            .into_iter()
            .map(|(_, p)| p)
            .collect()
    });
    write_route(edit, id, arrow, obstacles, ends, pins);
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
    obstacles: &Obstacles<'_>,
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
    let port = |which: usize, p: BoardPoint| {
        let Some(id) = targets[which] else {
            return (p, None);
        };
        let Some(Obstacle { body, padded }) = obstacles.get(id) else {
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
        for (other_id, obstacle) in obstacles.query(rect(p, exit)) {
            if other_id == id {
                continue;
            }
            let other = obstacle.padded;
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
            obstacles,
        ) {
            push(&mut knots, p, false);
        }
        push(&mut knots, pin.start, true);
        push(&mut knots, pin.end, true);
        current = pin.end;
        heading = Boundary::pin(pin.heading);
    }
    for p in route(current, b, heading, final_heading, obstacles) {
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
    obstacles: &Obstacles<'_>,
) -> Vec<BoardPoint> {
    if a == b {
        return vec![b];
    }
    let try_route =
        |heading, after, clearance| search_windows(a, b, heading, after, clearance, obstacles);
    try_route(heading, after, |o| o.padded)
        // Try the same pin and lead headings against the actual outline
        // before relaxing them when a narrow corridor has no clearance.
        .or_else(|| try_route(heading, after, |o| o.body))
        .or_else(|| {
            let start = heading.relax_lead();
            let end = after.relax_lead();
            (start != heading || end != after)
                .then(|| try_route(start, end, |o| o.body))
                .flatten()
        })
        // A pin or binding may be enclosed by overlapping shapes. Keep
        // that constraint editable even when there is no clear corridor.
        .unwrap_or_else(|| vec![point(a.x, b.y), b])
}

fn search_windows(
    a: BoardPoint,
    b: BoardPoint,
    heading: Boundary,
    after: Boundary,
    clearance: fn(&Obstacle) -> BoardRect,
    obstacles: &Obstacles<'_>,
) -> Option<Vec<BoardPoint>> {
    let endpoints = rect(a, b);
    let extent = inflate(obstacles.bounds(endpoints), BINDING_LEAD);
    let mut halo = BINDING_LEAD;
    loop {
        // Every edge stays within the queried window, including detours at
        // its boundary. Shapes beyond the window cannot block those edges.
        let area = inflate(endpoints, halo);
        let area = match (area.is_valid(), extent.is_valid()) {
            (true, true) => intersection(area, extent).unwrap_or(area),
            (true, false) => area,
            (false, true) => extent,
            (false, false) => return None,
        };
        let nearby = obstacles.query(area);
        match search(
            a,
            b,
            heading,
            after,
            area,
            nearby.iter().map(|(_, obstacle)| clearance(obstacle)),
        ) {
            Search::Found(path) => return Some(path),
            Search::Exterior if area != extent && halo.is_finite() => halo *= 2.,
            // A route that must leave the window needs access to its exterior
            // from both ends. An enclosed component won't be opened by widening.
            _ => return None,
        }
    }
}

enum Search {
    Found(Vec<BoardPoint>),
    Exterior,
    Enclosed,
}

fn search(
    a: BoardPoint,
    b: BoardPoint,
    heading: Boundary,
    after: Boundary,
    area: BoardRect,
    obstacles: impl Iterator<Item = BoardRect>,
) -> Search {
    // An anchor or user pin can deliberately start inside another shape.
    // Avoid the remaining shapes on the unpinned interval.
    let inside = |r: BoardRect, p: BoardPoint| {
        p.x > r.x && p.x < r.x + r.width && p.y > r.y && p.y < r.y + r.height
    };
    let obstacles: Vec<_> = obstacles
        .filter(|r| !inside(*r, a) && !inside(*r, b))
        .collect();
    if let Some(path) = direct_path(a, b, heading, after, &obstacles) {
        return Search::Found(path);
    }

    let xs = coordinates(
        a.x,
        b.x,
        area.x,
        area.x + area.width,
        obstacles.iter().map(|r| (r.x, r.x + r.width)),
    );
    let ys = coordinates(
        a.y,
        b.y,
        area.y,
        area.y + area.height,
        obstacles.iter().map(|r| (r.y, r.y + r.height)),
    );
    let mut horizontal = EdgeBlocks::new(ys.len());
    let mut vertical = EdgeBlocks::new(xs.len());
    for r in obstacles {
        let span_x = r.x..r.x + r.width;
        let span_y = r.y..r.y + r.height;
        horizontal.insert(interior(&ys, &span_y), edges(&xs, &span_x));
        vertical.insert(interior(&xs, &span_x), edges(&ys, &span_y));
    }
    horizontal.merge();
    vertical.merge();
    let grid = Grid {
        xs,
        ys,
        horizontal,
        vertical,
    };
    match grid.search(a, b, heading, after, false) {
        Search::Exterior => grid.search(b, a, after.reverse(), heading.reverse(), true),
        result => result,
    }
}

fn direct_path(
    a: BoardPoint,
    b: BoardPoint,
    heading: Boundary,
    after: Boundary,
    obstacles: &[BoardRect],
) -> Option<Vec<BoardPoint>> {
    // A clear straight run or single corner is already a minimum-length route.
    for corner in [point(a.x, b.y), point(b.x, a.y)] {
        let middle = (corner != a && corner != b).then_some(corner);
        let start = Heading::between(a, middle.unwrap_or(b))?;
        let end = Heading::between(middle.unwrap_or(a), b)?;
        if !heading.permits(start) || !after.permits(end) {
            continue;
        }
        if obstacles
            .iter()
            .all(|r| !crosses_body(a, corner, *r) && !crosses_body(corner, b, *r))
        {
            return Some(middle.into_iter().chain([b]).collect());
        }
    }
    None
}

fn crosses_body(a: BoardPoint, b: BoardPoint, r: BoardRect) -> bool {
    if a.y == b.y {
        a.y > r.y && a.y < r.y + r.height && a.x.max(b.x) > r.x && a.x.min(b.x) < r.x + r.width
    } else {
        a.x > r.x && a.x < r.x + r.width && a.y.max(b.y) > r.y && a.y.min(b.y) < r.y + r.height
    }
}

fn coordinates(
    a: f64,
    b: f64,
    low: f64,
    high: f64,
    extents: impl Iterator<Item = (f64, f64)>,
) -> Vec<f64> {
    let mut axis = vec![a, b, low, high];
    for (begin, end) in extents {
        axis.extend([begin.clamp(low, high), end.clamp(low, high)]);
    }
    axis.sort_by(f64::total_cmp);
    axis.dedup_by(|a, b| *a == *b);
    axis
}

fn interior(axis: &[f64], span: &Range<f64>) -> Range<usize> {
    axis.partition_point(|value| *value <= span.start)
        ..axis.partition_point(|value| *value < span.end)
}

fn edges(axis: &[f64], span: &Range<f64>) -> Range<usize> {
    if span.start >= span.end {
        return 0..0;
    }
    axis.partition_point(|value| *value <= span.start)
        .saturating_sub(1)
        ..axis
            .partition_point(|value| *value < span.end)
            .min(axis.len() - 1)
}

/// Canonical intervals in a sparse segment tree of scanlines. A rectangle
/// blocks an interval of edges on every scanline through its interior.
/// Store that interval on O(log rows) nodes rather than populating a
/// Cartesian table. Neighbor checks search merged ranges along one branch.
struct EdgeBlocks {
    rows: usize,
    intervals: HashMap<usize, Vec<Range<usize>>>,
}

impl EdgeBlocks {
    fn new(rows: usize) -> Self {
        Self {
            rows: rows.next_power_of_two(),
            intervals: HashMap::new(),
        }
    }
    fn insert(&mut self, rows: Range<usize>, edges: Range<usize>) {
        if edges.is_empty() || rows.is_empty() {
            return;
        }
        let (mut low, mut high) = (rows.start + self.rows, rows.end + self.rows);
        while low < high {
            if low & 1 != 0 {
                self.intervals.entry(low).or_default().push(edges.clone());
                low += 1;
            }
            if high & 1 != 0 {
                high -= 1;
                self.intervals.entry(high).or_default().push(edges.clone());
            }
            low /= 2;
            high /= 2;
        }
    }
    fn merge(&mut self) {
        for ranges in self.intervals.values_mut() {
            ranges.sort_unstable_by_key(|range| range.start);
            let mut used = 0;
            for index in 0..ranges.len() {
                let range = ranges[index].clone();
                if used != 0 && range.start <= ranges[used - 1].end {
                    ranges[used - 1].end = ranges[used - 1].end.max(range.end);
                } else {
                    ranges[used] = range;
                    used += 1;
                }
            }
            ranges.truncate(used);
        }
    }
    fn blocked(&self, row: usize, edge: usize) -> bool {
        let mut node = self.rows + row;
        while node != 0 {
            if let Some(ranges) = self.intervals.get(&node) {
                let index = ranges.partition_point(|range| range.end <= edge);
                if ranges.get(index).is_some_and(|range| range.contains(&edge)) {
                    return true;
                }
            }
            node /= 2;
        }
        false
    }
}

struct Grid {
    xs: Vec<f64>,
    ys: Vec<f64>,
    horizontal: EdgeBlocks,
    vertical: EdgeBlocks,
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

    fn blocked(&self, from: Node, to: Node) -> bool {
        if from.y == to.y {
            self.horizontal.blocked(from.y, from.x.min(to.x))
        } else {
            self.vertical.blocked(from.x, from.y.min(to.y))
        }
    }
    fn perimeter(&self, node: Node) -> bool {
        node.x == 0 || node.y == 0 || node.x + 1 == self.xs.len() || node.y + 1 == self.ys.len()
    }

    fn search(
        &self,
        a: BoardPoint,
        b: BoardPoint,
        heading: Boundary,
        after: Boundary,
        escape_only: bool,
    ) -> Search {
        let index = |axis: &[f64], value: f64| {
            axis.binary_search_by(|v| {
                if *v == value {
                    Ordering::Equal
                } else {
                    v.total_cmp(&value)
                }
            })
            .expect("routing endpoints are grid coordinates")
        };
        let start = Node {
            x: index(&self.xs, a.x),
            y: index(&self.ys, a.y),
            heading: heading.heading,
        };
        let goal = (index(&self.xs, b.x), index(&self.ys, b.y));
        let distance = |p: BoardPoint, q: BoardPoint| (p.x - q.x).abs() + (p.y - q.y).abs();
        let mut queue = BinaryHeap::from([Queue {
            estimate: distance(a, b),
            cost: 0.,
            node: start,
        }]);
        let mut visited = HashMap::from([(start, (0., None::<Node>))]);
        let mut reached_exterior = false;
        while let Some(Queue { cost, node, .. }) = queue.pop() {
            if cost > visited[&node].0 {
                continue;
            }
            if self.perimeter(node) {
                if escape_only {
                    return Search::Exterior;
                }
                reached_exterior = true;
            }
            if !escape_only
                && (node.x, node.y) == goal
                && node.heading.is_none_or(|h| after.permits(h))
            {
                let mut path = Vec::new();
                let mut current = node;
                while let Some(previous) = visited[&current].1 {
                    path.push(self.point(current));
                    current = previous;
                }
                path.reverse();
                return Search::Found(path);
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
                if self.blocked(node, next) {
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
        if reached_exterior {
            Search::Exterior
        } else {
            Search::Enclosed
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::board::Board;

    #[test]
    fn pin_endpoints_use_element_origin_even_if_first_point_is_offset() {
        for angle in [0., std::f64::consts::FRAC_PI_2] {
            let arrow = BoardElement {
                id: "arrow".into(),
                fields: [
                    ("type".into(), json!("arrow")),
                    ("elbowed".into(), json!(true)),
                    ("x".into(), json!(100.)),
                    ("y".into(), json!(200.)),
                    ("width".into(), json!(90.)),
                    ("height".into(), json!(40.)),
                    ("angle".into(), json!(angle)),
                    (
                        "points".into(),
                        json!([[15., 10.], [45., 10.], [45., 50.], [105., 50.]]),
                    ),
                ]
                .into(),
                bound_elements: Default::default(),
            };
            let mut edit = Edit::default();
            let scene = Scene::default();
            let base = Edit::default();
            let obstacles = Obstacles::new(&scene, &base);
            set_pin(&mut edit, &arrow, &obstacles, 2, true).unwrap();
            let pinned = edit.project(&arrow).unwrap();
            let [(_, pin)] = pins(&pinned, point(0., 0.))
                .try_into()
                .unwrap_or_else(|_| panic!("expected one pin"));
            let points = linear_points(&arrow);
            assert_eq!([pin.start, pin.end], [points[1], points[2]]);
            assert_eq!(stored_segments(&pinned)[0].start, [45., 10.]);
            assert_eq!(stored_segments(&pinned)[0].end, [45., 50.]);
        }
    }

    #[test]
    fn inspect_segments_ignores_pins_the_router_cannot_use() {
        let arrow = BoardElement {
            id: "arrow".into(),
            fields: [
                (
                    "points".into(),
                    json!([[0., 0.], [10., 0.], [10., 10.], [30., 10.], [30., 20.]]),
                ),
                (
                    "fixedSegments".into(),
                    json!([
                        {"index": 2, "start": [10., 0.], "end": [11., 10.]},
                        {"index": 3, "start": [10., 10.], "end": [30., 10.]},
                        {"index": 4, "start": [30., 10.], "end": [30., 20.]},
                    ]),
                ),
            ]
            .into(),
            bound_elements: Default::default(),
        };
        assert_eq!(inspect_segments(&arrow), (vec![2, 3], vec![3]));

        let scene = Scene::default();
        let base = Edit::default();
        let obstacles = Obstacles::new(&scene, &base);
        let mut edit = Edit::default();
        set_pin(&mut edit, &arrow, &obstacles, 2, true).unwrap();
        assert_eq!(
            inspect_segments(&edit.project(&arrow).unwrap()),
            (vec![2, 3], vec![2, 3])
        );
    }

    fn shape(board: &mut Board, id: &str, x: f64, y: f64, width: f64, height: f64) {
        board
            .create(
                id,
                [
                    ("type".into(), json!("rectangle")),
                    ("x".into(), json!(x)),
                    ("y".into(), json!(y)),
                    ("width".into(), json!(width)),
                    ("height".into(), json!(height)),
                ]
                .into(),
                1,
            )
            .unwrap();
    }

    fn between(a: BoardPoint, b: BoardPoint, obstacles: &Obstacles<'_>) -> Vec<BoardPoint> {
        route(a, b, Boundary::default(), Boundary::default(), obstacles)
    }

    #[test]
    fn large_boards_only_route_against_relevant_shapes_and_preview_positions() {
        let mut board = Board::default();
        shape(&mut board, "wall", 40., -200., 20., 400.);
        let mut scene = Scene::default();
        scene.refresh(&board);
        let a = point(0., 0.);
        let b = point(100., 0.);
        let expected = between(a, b, &Obstacles::new(&scene, &Edit::default()));
        assert!(expected.iter().any(|p| p.y.abs() >= 200.));
        for n in 0..2000 {
            shape(
                &mut board,
                &format!("distant{n}"),
                n as f64 * 20. - 10_000.,
                2000. + n as f64 * 30.,
                12.,
                16.,
            );
        }
        scene.refresh(&board);
        let empty = Edit::default();
        let obstacles = Obstacles::new(&scene, &empty);
        assert_eq!(between(a, b, &obstacles), expected);
        let (queries, most) = obstacles.queries.get();
        assert!(queries > 1, "the wall requires widening the route window");
        assert_eq!(most, 1, "distant shapes must not enter any routing grid");

        // A shape moved in a preview must be found in its new position before
        // the scene is re-indexed. Its old bounds must not obstruct the path.
        let mut edit = Edit::default();
        edit.set("wall", "y", json!(1400.));
        edit.set("distant0", "x", json!(45.));
        edit.set("distant0", "y", json!(-8.));
        let moving = Obstacles::new(&scene, &edit);
        let path = between(a, b, &moving);
        assert!(path.iter().any(|p| p.y != 0.));
        assert_eq!(moving.queries.get(), (1, 1));
        assert!(path.iter().all(|p| p.y.abs() < 40.));
        edit.set("distant0", "y", json!(800.));
        let clear = Obstacles::new(&scene, &edit);
        assert_eq!(between(a, b, &clear), [b]);
        assert_eq!(clear.queries.get(), (1, 0));
    }

    #[test]
    fn enclosed_port_does_not_expand_to_the_whole_board() {
        let mut board = Board::default();
        shape(&mut board, "left", -30., -30., 10., 60.);
        shape(&mut board, "right", 20., -30., 10., 60.);
        shape(&mut board, "top", -30., -30., 60., 10.);
        shape(&mut board, "bottom", -30., 20., 60., 10.);
        for n in 0..300 {
            shape(
                &mut board,
                &format!("distant{n}"),
                1250. + n as f64 * 20.,
                800. + n as f64 * 22.,
                18.,
                15.,
            );
        }
        let mut scene = Scene::default();
        scene.refresh(&board);
        let obstacles = Obstacles::new(&scene, &Edit::default());
        let target = point(100., 0.);
        assert_eq!(
            between(point(0., 0.), target, &obstacles).last(),
            Some(&target)
        );
        assert_eq!(obstacles.queries.get(), (2, 4));
        // Also check the reverse case. Only the goal is enclosed.
        let obstacles = Obstacles::new(&scene, &Edit::default());
        assert_eq!(
            between(target, point(0., 0.), &obstacles).last(),
            Some(&point(0., 0.))
        );
        assert_eq!(obstacles.queries.get(), (2, 4));
    }

    #[test]
    fn compressed_edge_intervals_agree_with_rectangle_intersections() {
        let axis = [0., 2., 4., 5., 8., 12., 20., 36.];
        let obstacles = [
            BoardRect {
                x: 2.,
                y: 4.,
                width: 10.,
                height: 16.,
            },
            BoardRect {
                x: 5.,
                y: 2.,
                width: 15.,
                height: 10.,
            },
            BoardRect {
                x: -2.,
                y: -2.,
                width: 8.,
                height: 6.,
            },
            BoardRect {
                x: 12.,
                y: 8.,
                width: 12.,
                height: 18.,
            },
        ];
        let mut horizontal = EdgeBlocks::new(axis.len());
        let mut vertical = EdgeBlocks::new(axis.len());
        for r in obstacles {
            let x = r.x..r.x + r.width;
            let y = r.y..r.y + r.height;
            horizontal.insert(interior(&axis, &y), edges(&axis, &x));
            vertical.insert(interior(&axis, &x), edges(&axis, &y));
        }
        horizontal.merge();
        vertical.merge();
        for (row, &p) in axis.iter().enumerate() {
            for (edge, endpoints) in axis.windows(2).enumerate() {
                let [a, b] = [endpoints[0], endpoints[1]];
                assert_eq!(
                    horizontal.blocked(row, edge),
                    obstacles
                        .iter()
                        .any(|&r| crosses_body(point(a, p), point(b, p), r))
                );
                assert_eq!(
                    vertical.blocked(row, edge),
                    obstacles
                        .iter()
                        .any(|&r| crosses_body(point(p, a), point(p, b), r))
                );
            }
        }
    }
}
