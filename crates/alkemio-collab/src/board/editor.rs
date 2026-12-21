// SPDX-License-Identifier: EUPL-1.2

use std::collections::{BTreeMap, BTreeSet};
use std::f64::consts::PI;

use alkemio_domain::*;
use serde_json::{Value, json};
use uuid::Uuid;

use super::{
    Binding, Board, BoardElement, Fields, akdl,
    binding::{self, box_of},
    edit::Edit,
    elbow, frame, geometry,
    hit::{self, center, contains, distance, point, rect, rotate, translate},
    index_between,
    model::Element,
    scene::{Scene, union},
    style, text,
};
use crate::protocol;

const GRID: f64 = 20.;
type Handle = BoardHandleKind;
type Tool = BoardTool;

#[derive(Clone, Copy)]
enum Mode {
    Create(Tool),
    Move,
    Marquee,
    Handle(Handle),
    Erase,
}

struct Gesture {
    mode: Mode,
    id: String,
    start: BoardPoint,
    at: BoardPoint,
    modifiers: BoardModifiers,
    pen: bool,
    ink: Vec<(BoardPoint, f64)>,
    prediction: Vec<(BoardPoint, f64)>,
    erased: BTreeSet<String>,
    initial: BTreeSet<String>,
}

pub struct Editor {
    tool: Tool,
    tool_locked: bool,
    grid: bool,
    snap: bool,
    selected: BTreeSet<String>,
    defaults: Fields,
    arrow_type: BoardArrowType,
    gesture: Option<Gesture>,
    hand_at: Option<BoardPoint>,
    pan: Option<BoardPoint>,
    text: Option<BoardTextEditRequest>,
    zoom: f64,
    preview: Vec<BoardDrawItem>,
    preview_epoch: u64,
    marquee: Option<BoardRect>,
    guides: Vec<BoardSnapGuide>,
    halo: Option<BoardRect>,
    trail: Vec<BoardPoint>,
}

impl Default for Editor {
    fn default() -> Self {
        Self {
            tool: Tool::Select,
            tool_locked: false,
            grid: false,
            snap: true,
            selected: BTreeSet::new(),
            defaults: Fields::new(),
            arrow_type: BoardArrowType::Straight,
            gesture: None,
            hand_at: None,
            pan: None,
            text: None,
            zoom: 1.,
            preview: vec![],
            preview_epoch: 0,
            marquee: None,
            guides: vec![],
            halo: None,
            trail: vec![],
        }
    }
}

impl Editor {
    pub fn tool(&self) -> Tool {
        self.tool
    }
    pub fn selection(&self) -> impl Iterator<Item = &str> {
        self.selected.iter().map(String::as_str)
    }
    pub fn take_pan(&mut self) -> Option<BoardPoint> {
        self.pan.take()
    }
    pub fn preview(&self) -> &[BoardDrawItem] {
        &self.preview
    }
    pub fn text_edit(&self) -> Option<&BoardTextEditRequest> {
        self.text.as_ref()
    }

    pub fn ui(&self, board: &Board) -> BoardUiState {
        let elements = board.elements();
        let selection: Vec<_> = elements
            .iter()
            .filter(|e| alive(e) && self.selected.contains(&e.id))
            .collect();
        let defaults = BoardElement {
            id: String::new(),
            fields: self.base("rectangle"),
            bound_elements: BTreeMap::new(),
        };
        let (image, arrow) = match selection.as_slice() {
            [element] if !locked(element) => match element.string("type") {
                Some("image") => (Some(*element), None),
                Some("arrow") if flag(element, "elbowed") => (None, Some(*element)),
                _ => (None, None),
            },
            _ => (None, None),
        };
        let (interior, pinned) = arrow.map(elbow::inspect_segments).unwrap_or_default();
        BoardUiState {
            selected_ids: selection.iter().map(|e| e.id.clone()).collect(),
            selected_image_id: image.map(|e| e.id.clone()),
            selected_image_crop: image
                .and_then(|e| e.fields.get("crop"))
                .and_then(|crop| serde_json::from_value(crop.clone()).ok()),
            selected_elbow_id: arrow.map(|e| e.id.clone()),
            selected_elbow_interior_segments: interior,
            selected_elbow_pinned_segments: pinned,
            tool: self.tool,
            tool_locked: self.tool_locked,
            selection_count: selection.len() as u64,
            locked: selection.iter().any(|e| locked(e)),
            grouped: selection.iter().any(|e| !groups(e).is_empty()),
            style: style::summary(
                selection.iter().copied(),
                &style::summary(std::iter::once(&defaults), &BoardStylePatch::default()).values,
            ),
            can_undo: board.can_undo(),
            can_redo: board.can_redo(),
            grid_enabled: self.grid,
            snap_enabled: self.snap,
            cursor_kind: match self.tool {
                Tool::Hand if self.hand_at.is_some() => BoardCursorKind::Grabbing,
                Tool::Hand => BoardCursorKind::Grab,
                Tool::Text => BoardCursorKind::Text,
                Tool::Eraser => BoardCursorKind::Eraser,
                Tool::Select => match self.gesture.as_ref().map(|g| g.mode) {
                    Some(Mode::Handle(Handle::Rotate)) => BoardCursorKind::Rotate,
                    Some(Mode::Handle(_)) => BoardCursorKind::Resize,
                    Some(Mode::Move) => BoardCursorKind::Grabbing,
                    _ => BoardCursorKind::Default,
                },
                _ => BoardCursorKind::Crosshair,
            },
        }
    }

    pub fn overlay(&self, board: &Board, scene: &Scene, overlay: &mut BoardOverlay) {
        overlay.selection_box = self.selection_box(&board.elements(), scene);
        overlay.marquee = self.marquee;
        overlay.snap_guides = self.guides.clone();
        overlay.binding_halo = self.halo;
        overlay.eraser_trail = self.trail.clone();
        overlay.grid_spacing = self.grid.then_some(GRID);
    }

    fn selection_box(&self, elements: &[BoardElement], scene: &Scene) -> Option<BoardSelectionBox> {
        let mut selected = elements
            .iter()
            .filter(|e| alive(e) && self.selected.contains(&e.id));
        let first = selected.next()?;
        if selected.next().is_none() {
            let points = binding::linear_points(first);
            let endpoints = if is_linear(first) && points.len() >= 2 {
                Some([points[0], *points.last()?])
            } else {
                None
            };
            let mut selection = hit::selection_box(
                box_of(first),
                first.number("angle", 0.),
                self.zoom,
                endpoints,
            );
            if locked(first) {
                selection.handles.clear();
            }
            return Some(selection);
        }
        let bounds = scene
            .items()
            .filter(|i| self.selected.contains(&i.id))
            .map(|i| i.bounds)
            .reduce(union)?;
        Some(hit::selection_box(bounds, 0., self.zoom, None))
    }

    pub fn to_world(sample: BoardPointerSample, camera: BoardCamera) -> DomainResult<BoardPoint> {
        let p = point(
            camera.origin.x + sample.position.x / camera.zoom,
            camera.origin.y + sample.position.y / camera.zoom,
        );
        if !camera.zoom.is_finite()
            || camera.zoom <= 0.
            || !p.x.is_finite()
            || !p.y.is_finite()
            || !sample.pressure.is_finite()
        {
            return Err(protocol("invalid whiteboard pointer or camera"));
        }
        Ok(p)
    }

    pub fn pointer_batch(
        &mut self,
        board: &mut Board,
        scene: &mut Scene,
        samples: &[BoardPointerSample],
        camera: BoardCamera,
        now: u64,
    ) -> DomainResult<()> {
        let positions = samples
            .iter()
            .map(|s| Self::to_world(*s, camera))
            .collect::<DomainResult<Vec<_>>>()?;
        if self.tool == Tool::Hand {
            let mut origin = camera.origin;
            for sample in samples.iter().filter(|sample| !sample.predicted) {
                match sample.phase {
                    BoardPointerPhase::Down => self.hand_at = Some(sample.position),
                    BoardPointerPhase::Move | BoardPointerPhase::Up => {
                        if let Some(at) = self.hand_at {
                            origin = translate(
                                origin,
                                (at.x - sample.position.x) / camera.zoom,
                                (at.y - sample.position.y) / camera.zoom,
                            );
                            self.hand_at = Some(sample.position);
                        }
                        if sample.phase == BoardPointerPhase::Up {
                            self.hand_at = None;
                        }
                    }
                    BoardPointerPhase::Cancel => self.hand_at = None,
                    BoardPointerPhase::Hover => {}
                }
            }
            if origin != camera.origin {
                self.pan = Some(origin);
            }
            return Ok(());
        }
        self.zoom = camera.zoom;
        if let Some(g) = self.gesture.as_mut() {
            g.prediction.clear();
        }
        for (sample, position) in samples.iter().zip(positions) {
            if sample.predicted {
                if let Some(g) = self.gesture.as_mut()
                    && matches!(g.mode, Mode::Create(Tool::Draw))
                {
                    g.prediction.push((position, sample.pressure.clamp(0., 1.)));
                }
                continue;
            }
            if sample.phase == BoardPointerPhase::Cancel {
                self.clear_gesture();
                continue;
            }
            if sample.phase == BoardPointerPhase::Down {
                self.begin(&board.elements(), scene, *sample, position);
            }
            let Some(mut g) = self.gesture.take() else {
                continue;
            };
            if sample.phase == BoardPointerPhase::Hover {
                self.gesture = Some(g);
                continue;
            }
            g.prediction.clear();
            let last = g.at;
            g.at = position;
            g.modifiers = sample.modifiers;
            if matches!(g.mode, Mode::Create(Tool::Draw))
                && (g.ink.last().is_none_or(|(p, _)| *p != position))
            {
                g.ink.push((position, sample.pressure.clamp(0., 1.)));
            }
            if matches!(g.mode, Mode::Erase) {
                if self.trail.last() != Some(&position) {
                    self.trail.push(position);
                }
                let threshold = 5. / self.zoom;
                for item in scene.query_draws(hit::inflate(rect(last, position), threshold)) {
                    if hit::erases(item, last, position, threshold) {
                        g.erased.insert(item.id.clone());
                    }
                }
            }
            if sample.phase == BoardPointerPhase::Up {
                let result = (|| {
                    let elements = board.elements();
                    let mut edit = self.plan(&g, &elements, scene, false)?;
                    if matches!(g.mode, Mode::Erase) {
                        edit = self.delete(&elements, &g.erased);
                    }
                    let created = edit.create.contains_key(&g.id);
                    if !edit.is_empty() {
                        board.edit(edit, now)?;
                        scene.refresh(board);
                    }
                    Ok(created)
                })();
                self.clear_gesture();
                let created = result?;
                match g.mode {
                    Mode::Create(_) => {
                        if created {
                            self.selected = BTreeSet::from([g.id]);
                        }
                        if !self.tool_locked {
                            self.tool = Tool::Select;
                        }
                    }
                    Mode::Erase => self.selected.retain(|id| !g.erased.contains(id)),
                    _ => {}
                }
            } else {
                self.gesture = Some(g);
            }
        }
        if let Some(g) = self.gesture.take() {
            let elements = board.elements();
            let edit = match self.plan(&g, &elements, scene, true) {
                Ok(edit) => edit,
                Err(error) => {
                    self.clear_gesture();
                    return Err(error);
                }
            };
            self.draw_preview(edit, &elements, scene);
            self.gesture = Some(g);
        }
        Ok(())
    }

    pub(crate) fn clear_gesture(&mut self) {
        self.gesture = None;
        self.hand_at = None;
        self.pan = None;
        self.preview.clear();
        self.marquee = None;
        self.guides.clear();
        self.halo = None;
        self.trail.clear();
    }

    fn begin(
        &mut self,
        elements: &[BoardElement],
        scene: &Scene,
        sample: BoardPointerSample,
        p: BoardPoint,
    ) {
        self.clear_gesture();
        let initial = self.selected.clone();
        let hit = hit::element_at(scene, p, self.zoom)
            .and_then(|i| elements.iter().find(|e| e.id == i.id));
        let selection_hit = hit
            .and_then(|e| e.string("containerId"))
            .and_then(|id| elements.iter().find(|e| e.id == id && alive(e)))
            .or(hit);
        let mode = match self.tool {
            Tool::Hand | Tool::Laser => return,
            Tool::Eraser => Mode::Erase,
            Tool::Text => {
                self.request_text(elements, hit, p);
                return;
            }
            Tool::Select => {
                if sample.click_count >= 2 {
                    self.request_text(elements, hit, p);
                    return;
                }
                let handle = self
                    .selection_box(elements, scene)
                    .and_then(|x| hit::handle_at(&x, p, self.zoom));
                if let Some(handle) = handle {
                    Mode::Handle(handle)
                } else if let Some(e) = selection_hit {
                    let ids = group_selection(elements, e);
                    if sample.modifiers.shift {
                        if self.selected.contains(&e.id) {
                            for id in ids {
                                self.selected.remove(&id);
                            }
                        } else {
                            self.selected.extend(ids);
                        }
                    } else if !self.selected.contains(&e.id) {
                        self.selected = ids;
                    }
                    Mode::Move
                } else {
                    if !sample.modifiers.shift {
                        self.selected.clear();
                    }
                    Mode::Marquee
                }
            }
            tool => Mode::Create(tool),
        };
        self.gesture = Some(Gesture {
            mode,
            id: Uuid::new_v4().simple().to_string(),
            start: p,
            at: p,
            modifiers: sample.modifiers,
            pen: sample.device == BoardPointerDevice::Pen,
            ink: vec![],
            prediction: vec![],
            erased: BTreeSet::new(),
            initial,
        });
    }

    fn draw_preview(&mut self, mut edit: Edit, elements: &[BoardElement], scene: &Scene) {
        self.preview_epoch += 1;
        self.preview.clear();
        let frame_rects: BTreeMap<_, _> = elements
            .iter()
            .filter(|e| alive(e) && frame::is_frame(e))
            .map(|e| {
                let projected = edit.project(e);
                (e.id.as_str(), box_of(projected.as_ref().unwrap_or(e)))
            })
            .collect();
        let additions = std::mem::take(&mut edit.create)
            .into_iter()
            .map(|(id, fields)| BoardElement {
                id,
                fields,
                bound_elements: BTreeMap::new(),
            });
        let modified = elements.iter().filter_map(|e| edit.project(e));
        for el in modified.chain(additions).filter_map(Element::read) {
            let ops = geometry::paint_ops(
                &el,
                el.rect,
                el.raw.string("fileId").and_then(|f| scene.asset(f)),
            );
            let bounds = geometry::bounds(el.rect, el.angle, &ops);
            if !bounds.is_valid() {
                continue;
            }
            self.preview.push(BoardDrawItem {
                id: el.raw.id.clone(),
                epoch: self.preview_epoch | (1 << 63),
                x: el.rect.x,
                y: el.rect.y,
                width: el.rect.width,
                height: el.rect.height,
                angle: el.angle,
                bounds,
                opacity: el.opacity,
                clip: el
                    .raw
                    .string("frameId")
                    .and_then(|id| frame_rects.get(id).copied()),
                layer: BoardLayer::Lifted,
                ops: akdl::encode(&ops),
            });
        }
    }

    fn plan(
        &mut self,
        g: &Gesture,
        elements: &[BoardElement],
        scene: &Scene,
        preview: bool,
    ) -> DomainResult<Edit> {
        let mut edit = Edit::default();
        self.guides.clear();
        self.halo = None;
        match g.mode {
            Mode::Create(tool) => self.create_drag(&mut edit, g, elements, scene, tool, preview)?,
            Mode::Marquee => {
                let area = rect(g.start, g.at);
                if distance(g.start, g.at) > 2. / self.zoom {
                    self.marquee = Some(area);
                    self.selected = if g.modifiers.shift {
                        g.initial.clone()
                    } else {
                        BTreeSet::new()
                    };
                    for id in hit::marquee(scene, area) {
                        if let Some(e) = elements.iter().find(|e| e.id == id) {
                            self.selected.extend(group_selection(elements, e));
                        }
                    }
                }
            }
            Mode::Move | Mode::Handle(_) if distance(g.start, g.at) > 2. / self.zoom => {
                self.transform(&mut edit, g, elements, scene, preview)?;
            }
            _ => {}
        }
        Ok(edit)
    }

    fn create_drag(
        &mut self,
        edit: &mut Edit,
        g: &Gesture,
        elements: &[BoardElement],
        scene: &Scene,
        tool: Tool,
        preview: bool,
    ) -> DomainResult<()> {
        let kind = match tool {
            Tool::Rectangle => "rectangle",
            Tool::Diamond => "diamond",
            Tool::Ellipse => "ellipse",
            Tool::Frame => "frame",
            Tool::Line => "line",
            Tool::Arrow => "arrow",
            Tool::Draw => "freedraw",
            _ => return Ok(()),
        };
        if tool != Tool::Draw && distance(g.start, g.at) < 2. / self.zoom {
            return Ok(());
        }
        let start = self.grid_point(g.start, g.modifiers);
        let mut end = self.grid_point(g.at, g.modifiers);
        let linear = matches!(tool, Tool::Arrow | Tool::Line);
        if g.modifiers.shift {
            end = if linear {
                angle_snap(start, end)
            } else {
                let dx = end.x - start.x;
                let dy = end.y - start.y;
                let d = dx.abs().max(dy.abs());
                translate(start, d.copysign(dx), d.copysign(dy))
            };
        }
        let mut start = if g.modifiers.alt && !linear {
            translate(start, start.x - end.x, start.y - end.y)
        } else {
            start
        };
        let area = rect(start, end);
        let mut fields = self.base(kind);
        // A gesture has one seed. Every prediction frame and the committed
        // element must share the same rough-stroke geometry.
        let seed = Uuid::parse_str(&g.id)
            .expect("gesture id is a UUID")
            .as_u128() as u32
            & 0x7fff_ffff;
        fields.insert("seed".into(), json!(seed));
        write_rect(&mut fields, area);
        if tool == Tool::Frame {
            fields.insert("name".into(), Value::Null);
        }
        if tool == Tool::Draw {
            let ink: Vec<_> = g
                .ink
                .iter()
                .chain(g.prediction.iter().filter(|_| preview))
                .copied()
                .collect();
            let Some((origin, _)) = ink.first() else {
                return Ok(());
            };
            let extent = ink.iter().map(|(p, _)| rect(*p, *p)).reduce(union).unwrap();
            write_rect(
                &mut fields,
                BoardRect {
                    x: origin.x,
                    y: origin.y,
                    ..extent
                },
            );
            fields.insert(
                "points".into(),
                json!(
                    ink.iter()
                        .map(|(p, _)| [p.x - origin.x, p.y - origin.y])
                        .collect::<Vec<_>>()
                ),
            );
            fields.insert(
                "pressures".into(),
                json!(if g.pen {
                    ink.iter().map(|(_, p)| *p).collect::<Vec<_>>()
                } else {
                    vec![]
                }),
            );
            fields.insert("simulatePressure".into(), json!(!g.pen));
        }
        if linear {
            let elbow =
                tool == Tool::Arrow && fields.get("elbowed").and_then(Value::as_bool) == Some(true);
            if tool == Tool::Arrow && !g.modifiers.control {
                let a = binding::target(scene, elements, start, self.zoom);
                let b = binding::target(scene, elements, end, self.zoom);
                self.halo = b.map(box_of);
                start = binding::endpoint(edit, &g.id, true, a, start, end);
                end = binding::endpoint(edit, &g.id, false, b, end, start);
            }
            binding::reconcile(edit, &g.id, None, |id| elements.iter().find(|e| e.id == id));
            if elbow {
                let obstacles = elbow::Obstacles::new(scene, edit);
                elbow::reroute(edit, &g.id, None, &obstacles, [start, end], point(0., 0.));
            } else {
                let coords = if tool == Tool::Arrow && self.arrow_type == BoardArrowType::Curved {
                    curve(start, end)
                } else {
                    vec![start, end]
                };
                binding::set_points(edit, &g.id, &coords);
            }
        }
        if !preview {
            let mut order = order(elements);
            order.push(g.id.clone());
            assign_order(elements, &order, &BTreeSet::from([g.id.clone()]), edit)?;
            let frame = scene
                .frames()
                .iter()
                .rev()
                .find(|f| contains(f.rect(), center(area)));
            if tool == Tool::Frame {
                for e in elements.iter().filter(|e| {
                    alive(e)
                        && !locked(e)
                        && e.string("frameId").is_none()
                        && !matches!(e.string("type"), Some("frame" | "magicframe"))
                }) {
                    let r = box_of(e);
                    if contains(area, point(r.x, r.y))
                        && contains(area, point(r.x + r.width, r.y + r.height))
                    {
                        edit.set(&e.id, "frameId", json!(g.id));
                    }
                }
            } else if let Some(frame) = frame {
                fields.insert("frameId".into(), json!(frame.id));
            }
        }
        if let Some(patch) = edit.patch.remove(&g.id) {
            for (key, value) in patch {
                if let Some(value) = value {
                    fields.insert(key, value);
                }
            }
        }
        edit.create.insert(g.id.clone(), fields);
        Ok(())
    }

    fn grid_point(&self, p: BoardPoint, mods: BoardModifiers) -> BoardPoint {
        if self.grid && !mods.control {
            point((p.x / GRID).round() * GRID, (p.y / GRID).round() * GRID)
        } else {
            p
        }
    }

    fn transform(
        &mut self,
        edit: &mut Edit,
        g: &Gesture,
        elements: &[BoardElement],
        scene: &Scene,
        preview: bool,
    ) -> DomainResult<()> {
        let Some(selection) = self.selection_box(elements, scene) else {
            return Ok(());
        };
        let selected: BTreeSet<_> = elements
            .iter()
            .filter(|e| alive(e) && !locked(e) && self.selected.contains(&e.id))
            .map(|e| e.id.clone())
            .collect();
        let mut ids = selected.clone();
        let mut moved = Vec::new();
        for e in elements.iter().filter(|e| alive(e) && !locked(e)) {
            if selected.contains(&e.id)
                || e.string("frameId").is_some_and(|id| selected.contains(id))
                || e.string("containerId")
                    .is_some_and(|id| selected.contains(id))
            {
                ids.insert(e.id.clone());
                moved.push(e);
            }
        }
        if let Mode::Handle(Handle::Start | Handle::End) = g.mode {
            if let Some(e) = moved.first() {
                self.drag_endpoint(edit, e, g, elements, scene);
            }
            let adopted = frame::track(elements, edit, scene, Some(g.at), &ids);
            if !preview && !adopted.is_empty() {
                reindex_adopted(elements, &adopted, edit)?;
            }
            return Ok(());
        }
        let source = selection.bounds;
        let c = center(source);
        let (mut dx, mut dy) = (g.at.x - g.start.x, g.at.y - g.start.y);
        let mut angle = 0.;
        let mut resized = None;
        match g.mode {
            Mode::Move => {
                if g.modifiers.shift {
                    if dx.abs() >= dy.abs() {
                        dy = 0.;
                    } else {
                        dx = 0.;
                    }
                }
                let start = point(source.x, source.y);
                let end = self.grid_point(translate(start, dx, dy), g.modifiers);
                dx = end.x - start.x;
                dy = end.y - start.y;
                if self.snap && !g.modifiers.control {
                    let area = BoardRect {
                        x: source.x + dx,
                        y: source.y + dy,
                        ..source
                    };
                    let (x, y, guides) = object_snap(area, scene, &ids, 6. / self.zoom);
                    dx += x;
                    dy += y;
                    self.guides = guides;
                }
            }
            Mode::Handle(Handle::Rotate) => {
                let polar = |p: BoardPoint| (p.y - c.y).atan2(p.x - c.x);
                angle = polar(g.at) - polar(g.start);
                if g.modifiers.shift {
                    angle = (angle / (PI / 12.)).round() * (PI / 12.);
                }
            }
            Mode::Handle(handle) => resized = Some(resize(source, selection.angle, handle, g)),
            _ => {}
        }
        for e in moved {
            let r = box_of(e);
            let a = e.number("angle", 0.);
            let mut target = BoardRect {
                x: r.x + dx,
                y: r.y + dy,
                ..r
            };
            match g.mode {
                Mode::Handle(Handle::Rotate) => {
                    let p = rotate(center(r), c, angle);
                    target = BoardRect {
                        x: p.x - r.width / 2.,
                        y: p.y - r.height / 2.,
                        ..r
                    };
                    edit.set(&e.id, "angle", json!((a + angle).rem_euclid(2. * PI)));
                }
                Mode::Handle(_) if resized.is_some() => {
                    let (next, sx, sy) = resized.unwrap();
                    if self.selected.len() == 1 && self.selected.contains(&e.id) {
                        target = next;
                    } else {
                        let p = center(r);
                        let nc = center(next);
                        target = BoardRect {
                            x: nc.x + (p.x - c.x - r.width / 2.) * sx,
                            y: nc.y + (p.y - c.y - r.height / 2.) * sy,
                            width: r.width * sx,
                            height: r.height * sy,
                        };
                    }
                    if is_linear(e) || e.string("type") == Some("freedraw") {
                        edit.set(
                            &e.id,
                            "points",
                            json!(
                                e.points()
                                    .iter()
                                    .map(|[x, y]| [x * sx, y * sy])
                                    .collect::<Vec<_>>()
                            ),
                        );
                    }
                    if e.string("type") == Some("text") && e.string("containerId").is_none() {
                        edit.set(
                            &e.id,
                            "fontSize",
                            json!((e.number("fontSize", 20.) * sy).max(1.)),
                        );
                    }
                }
                _ => {}
            }
            for (key, value) in rect_fields(target) {
                edit.set(&e.id, key, value);
            }
        }
        if resized.is_some() {
            reflow_resized_labels(edit, elements)?;
        }
        binding::track(elements, edit, scene, self.zoom, Some(!g.modifiers.control))?;
        let drop = matches!(g.mode, Mode::Move).then_some(g.at);
        let adopted = frame::track(elements, edit, scene, drop, &ids);
        if !preview && !adopted.is_empty() {
            reindex_adopted(elements, &adopted, edit)?;
        }
        Ok(())
    }

    fn drag_endpoint(
        &mut self,
        edit: &mut Edit,
        e: &BoardElement,
        g: &Gesture,
        elements: &[BoardElement],
        scene: &Scene,
    ) {
        let mut points = binding::linear_points(e);
        if points.len() < 2 {
            return;
        }
        let last = points.len() - 1;
        let start = matches!(g.mode, Mode::Handle(Handle::Start));
        let (idx, other) = if start { (0, last) } else { (last, 0) };
        let end = self.grid_point(g.at, g.modifiers);
        let end = if g.modifiers.shift {
            angle_snap(points[other], end)
        } else {
            end
        };
        points[idx] = if e.string("type") == Some("arrow") {
            let target = if g.modifiers.control {
                None
            } else {
                binding::target(scene, elements, end, self.zoom)
            };
            self.halo = target.map(box_of);
            binding::endpoint(edit, &e.id, start, target, end, points[other])
        } else {
            end
        };
        let elbow = flag(e, "elbowed");
        if elbow {
            let obstacles = elbow::Obstacles::new(scene, edit);
            elbow::reroute(
                edit,
                &e.id,
                Some(e),
                &obstacles,
                [points[0], points[last]],
                point(0., 0.),
            );
        } else {
            binding::set_points(edit, &e.id, &points);
        }
        if e.string("type") == Some("arrow") {
            binding::reconcile(edit, &e.id, Some(e), |id| {
                elements.iter().find(|e| e.id == id)
            });
        }
    }

    fn base(&self, kind: &str) -> Fields {
        let mut fields:Fields=serde_json::from_value(json!({"type":kind,"x":0.0,"y":0.0,"width":0.0,"height":0.0,"angle":0.0,
            "strokeColor":"#1e1e1e","backgroundColor":"#ffffff","fillStyle":"solid","strokeWidth":1.0,
            "strokeStyle":"solid","roughness":0.0,"opacity":100.0,"seed":Uuid::new_v4().as_u128() as u32 & 0x7fff_ffff,
            "groupIds":[],"frameId":null,"roundness":null,"link":null,"locked":false})).expect("element defaults are a JSON map");
        fields.extend(
            self.defaults
                .iter()
                .filter(|(key, _)| style::supports(kind, key))
                .map(|(key, value)| (key.clone(), value.clone())),
        );
        if kind == "arrow" {
            fields.extend(style::arrow(self.arrow_type));
        }
        if kind == "arrow" || kind == "line" {
            for (key, value) in [
                ("points", json!([])),
                ("startBinding", Value::Null),
                ("endBinding", Value::Null),
                ("startArrowhead", Value::Null),
                (
                    "endArrowhead",
                    if kind == "arrow" {
                        json!("triangle")
                    } else {
                        Value::Null
                    },
                ),
                ("elbowed", json!(false)),
                ("fixedSegments", Value::Null),
            ] {
                fields.entry(key.into()).or_insert(value);
            }
        }
        fields
    }

    fn request_text(
        &mut self,
        elements: &[BoardElement],
        target: Option<&BoardElement>,
        p: BoardPoint,
    ) {
        if self.tool != Tool::Text && target.is_some_and(locked) {
            return;
        }
        let target = target.filter(|e| !locked(e));
        let container = target
            .filter(|e| matches!(e.string("type"), Some("rectangle" | "ellipse" | "diamond")));
        let existing = target
            .filter(|e| e.string("type") == Some("text"))
            .or_else(|| {
                container.and_then(|e| {
                    e.bound_elements.iter().find_map(|(id, b)| {
                        if *b == Binding::Text {
                            elements
                                .iter()
                                .find(|e| e.id == *id && alive(e) && !locked(e))
                        } else {
                            None
                        }
                    })
                })
            });
        if target.is_some() && container.is_none() && existing.is_none() && self.tool != Tool::Text
        {
            return;
        }
        let font = existing
            .and_then(|e| e.value("fontFamily"))
            .or_else(|| self.defaults.get("fontFamily"))
            .and_then(Value::as_u64)
            .unwrap_or(2) as u16;
        let size = existing
            .and_then(|e| e.value("fontSize"))
            .or_else(|| self.defaults.get("fontSize"))
            .and_then(Value::as_f64)
            .unwrap_or(20.);
        let bounds = existing.or(container).map_or(
            BoardRect {
                x: p.x,
                y: p.y,
                width: 0.,
                height: size * 1.15,
            },
            box_of,
        );
        self.text = Some(BoardTextEditRequest {
            element_id: existing
                .map_or_else(|| Uuid::new_v4().simple().to_string(), |e| e.id.clone()),
            container_id: existing
                .and_then(|e| e.string("containerId"))
                .or_else(|| container.map(|e| e.id.as_str()))
                .map(str::to_owned),
            text: existing
                .and_then(|e| e.string("originalText").or_else(|| e.string("text")))
                .unwrap_or("")
                .into(),
            bounds,
            angle: existing.or(container).map_or(0., |e| e.number("angle", 0.)),
            font_family: font,
            font_size: size,
        });
    }

    fn commit_text(
        &mut self,
        edit: &mut Edit,
        elements: &[BoardElement],
        id: &str,
        content: String,
    ) -> DomainResult<()> {
        let request = self
            .text
            .as_ref()
            .filter(|r| r.element_id == id)
            .ok_or_else(|| protocol("whiteboard text edit is no longer active"))?;
        let existing = elements.iter().find(|e| e.id == id && alive(e));
        if existing.is_some_and(locked) {
            return Err(DomainError::Forbidden("whiteboard text is locked".into()));
        }
        let parent = request
            .container_id
            .as_ref()
            .map(|id| {
                elements
                    .iter()
                    .find(|e| e.id == *id && alive(e) && !locked(e))
                    .ok_or_else(|| {
                        DomainError::NotFound(
                            "whiteboard text container was removed or locked".into(),
                        )
                    })
            })
            .transpose()?;
        if elements.iter().any(|e| e.id == id) && existing.is_none() {
            return Err(DomainError::NotFound("whiteboard text was deleted".into()));
        }
        let content = content.replace("\r\n", "\n").replace('\r', "\n");
        if content.trim().is_empty() {
            if existing.is_some() {
                *edit = self.delete(elements, &BTreeSet::from([id.into()]));
            }
        } else {
            let (wrapped, target) = if let Some(parent) = parent {
                let (wrapped, target, bounds) =
                    text::reflow(parent, &content, request.font_family, request.font_size)?;
                apply_size(edit, parent, bounds);
                (wrapped, target)
            } else {
                let (wrapped, width, height) =
                    text::measure(&content, request.font_family, request.font_size, None)?;
                (
                    wrapped,
                    BoardRect {
                        width,
                        height,
                        ..request.bounds
                    },
                )
            };
            let fields = [
                ("text", json!(wrapped)),
                ("originalText", json!(content)),
                ("fontFamily", json!(request.font_family)),
                ("fontSize", json!(request.font_size)),
                ("autoResize", json!(parent.is_none())),
                (
                    "lineHeight",
                    json!(match request.font_family {
                        2 | 7 | 9 => 1.15,
                        3 => 1.2,
                        _ => 1.25,
                    }),
                ),
            ];
            if existing.is_none() {
                let mut created = self.base("text");
                created.extend(fields.into_iter().map(|(k, v)| (k.into(), v)));
                write_rect(&mut created, target);
                created.insert("angle".into(), json!(request.angle));
                created.insert("containerId".into(), json!(request.container_id));
                created
                    .entry("textAlign".into())
                    .or_insert(json!(if parent.is_some() { "center" } else { "left" }));
                created.insert(
                    "verticalAlign".into(),
                    json!(if parent.is_some() { "middle" } else { "top" }),
                );
                let mut order = order(elements);
                let at = parent
                    .and_then(|e| order.iter().position(|i| i == &e.id))
                    .map_or(order.len(), |i| i + 1);
                order.insert(at, id.into());
                assign_order(elements, &order, &BTreeSet::from([id.into()]), edit)?;
                if let Some(parent) = parent {
                    edit.bind(&parent.id, id, Some(Binding::Text));
                    for key in ["frameId", "groupIds"] {
                        if let Some(v) = parent.value(key) {
                            created.insert(key.into(), v.clone());
                        }
                    }
                }
                edit.create.insert(id.into(), created);
            } else {
                for (key, value) in fields.into_iter().chain(rect_fields(target)) {
                    edit.set(id, key, value);
                }
            }
            self.selected = BTreeSet::from([id.into()]);
        }
        self.text = None;
        if !self.tool_locked {
            self.tool = Tool::Select;
        }
        Ok(())
    }

    fn delete(&self, elements: &[BoardElement], ids: &BTreeSet<String>) -> Edit {
        let mut edit = Edit::default();
        for e in elements
            .iter()
            .filter(|e| alive(e) && !locked(e) && ids.contains(&e.id))
        {
            edit.delete.insert(e.id.clone());
            edit.delete.extend(
                e.bound_elements
                    .iter()
                    .filter(|(_, b)| **b == Binding::Text)
                    .map(|(id, _)| id.clone()),
            );
        }
        for e in elements.iter().filter(|e| alive(e)) {
            if !edit.delete.contains(&e.id) {
                if e.string("frameId")
                    .is_some_and(|id| edit.delete.contains(id))
                {
                    edit.set(&e.id, "frameId", Value::Null);
                }
                for key in ["startBinding", "endBinding"] {
                    if e.value(key)
                        .and_then(|v| v.get("elementId"))
                        .and_then(Value::as_str)
                        .is_some_and(|id| edit.delete.contains(id))
                    {
                        edit.set(&e.id, key, Value::Null);
                    }
                }
            }
            for id in e
                .bound_elements
                .keys()
                .filter(|id| edit.delete.contains(*id))
            {
                edit.bindings.insert((e.id.clone(), id.clone()), None);
            }
        }
        edit
    }

    pub fn command(
        &mut self,
        board: &mut Board,
        scene: &mut Scene,
        command: BoardCommand,
        now: u64,
    ) -> DomainResult<()> {
        use BoardCommand::*;
        let text_may_expand = matches!(command, CommitTextEdit { .. })
            || matches!(&command,SetStyle{patch} if patch.font_family.is_some()||patch.font_size.is_some());
        let elements = board.elements();
        self.selected
            .retain(|id| elements.iter().any(|e| &e.id == id && alive(e)));
        let selected: Vec<_> = elements
            .iter()
            .filter(|e| self.selected.contains(&e.id) && alive(e))
            .collect();
        let mut edit = Edit::default();
        match command {
            SetTool { tool } => {
                self.clear_gesture();
                self.tool = tool;
            }
            SetToolLocked { locked } => self.tool_locked = locked,
            SelectAll => {
                self.selected = elements
                    .iter()
                    .filter(|e| alive(e) && !locked(e))
                    .map(|e| e.id.clone())
                    .collect()
            }
            ClearSelection => self.selected.clear(),
            DeleteSelection => {
                edit = self.delete(&elements, &self.selected);
                self.selected.retain(|id| !edit.delete.contains(id));
            }
            DuplicateSelection => self.duplicate(&elements, &mut edit)?,
            GroupSelection | UngroupSelection => {
                let g = Uuid::new_v4().simple().to_string();
                if matches!(command, UngroupSelection) || selected.len() > 1 {
                    for e in selected.into_iter().filter(|e| !locked(e)) {
                        let mut groups = groups(e);
                        if matches!(command, GroupSelection) {
                            groups.push(g.clone());
                        } else {
                            groups.pop();
                        }
                        edit.set(&e.id, "groupIds", json!(groups));
                    }
                }
            }
            BringForward | SendBackward | BringToFront | SendToBack => {
                reorder(&elements, &self.selected, &command, &mut edit)?
            }
            ToggleLockSelection => {
                let lock = selected.iter().any(|e| !locked(e));
                for e in selected {
                    edit.set(&e.id, "locked", json!(lock));
                }
            }
            ToggleGrid => self.grid = !self.grid,
            ToggleSnap => self.snap = !self.snap,
            SetStyle { patch } => {
                let fields = style::fields(&patch)?;
                self.defaults.extend(fields.clone());
                if let Some(kind) = patch.arrow_type {
                    self.arrow_type = kind;
                }
                for e in selected.into_iter().filter(|e| !locked(e)) {
                    let kind = e.string("type").unwrap_or_default();
                    for (key, value) in &fields {
                        if style::supports(kind, key) {
                            edit.set(&e.id, key, value.clone());
                        }
                    }
                    if kind == "arrow"
                        && let Some(kind) = patch.arrow_type
                    {
                        for (key, value) in style::arrow(kind) {
                            if key != "fixedSegments"
                                || kind != BoardArrowType::Elbow
                                || !flag(e, "elbowed")
                            {
                                edit.set(&e.id, &key, value);
                            }
                        }
                    }
                    if e.string("type") == Some("arrow")
                        && let Some(kind) = patch.arrow_type
                    {
                        let points = binding::linear_points(e);
                        if let (Some(a), Some(b)) = (points.first(), points.last()) {
                            match kind {
                                BoardArrowType::Elbow if !flag(e, "elbowed") => {
                                    let obstacles = elbow::Obstacles::new(scene, &edit);
                                    elbow::reroute(
                                        &mut edit,
                                        &e.id,
                                        Some(e),
                                        &obstacles,
                                        [*a, *b],
                                        point(0., 0.),
                                    );
                                }
                                BoardArrowType::Curved if points.len() == 2 => {
                                    binding::set_points(&mut edit, &e.id, &curve(*a, *b))
                                }
                                _ => {}
                            }
                        }
                    }
                    if e.string("type") == Some("text")
                        && (patch.font_size.is_some() || patch.font_family.is_some())
                    {
                        let font = patch
                            .font_family
                            .unwrap_or(e.number("fontFamily", 2.) as u16);
                        let size = patch.font_size.unwrap_or(e.number("fontSize", 20.));
                        let content = e
                            .string("originalText")
                            .or_else(|| e.string("text"))
                            .unwrap_or("");
                        let parent = e
                            .string("containerId")
                            .and_then(|id| elements.iter().find(|e| e.id == id && alive(e)));
                        let (s, bounds) = if let Some(parent) = parent {
                            let (text, bounds, container) =
                                text::reflow(parent, content, font, size)?;
                            apply_size(&mut edit, parent, container);
                            (text, bounds)
                        } else {
                            let (text, width, height) = text::measure(content, font, size, None)?;
                            (
                                text,
                                BoardRect {
                                    width,
                                    height,
                                    ..box_of(e)
                                },
                            )
                        };
                        for (key, value) in rect_fields(bounds) {
                            edit.set(&e.id, key, value);
                        }
                        for (key, value) in [
                            ("text", json!(s)),
                            (
                                "lineHeight",
                                json!(match font {
                                    2 | 7 | 9 => 1.15,
                                    3 => 1.2,
                                    _ => 1.25,
                                }),
                            ),
                        ] {
                            edit.set(&e.id, key, value);
                        }
                    }
                }
            }
            Undo => {
                self.clear_gesture();
                if board.undo() {
                    scene.refresh(board);
                }
            }
            Redo => {
                self.clear_gesture();
                if board.redo() {
                    scene.refresh(board);
                }
            }
            CommitTextEdit { element_id, text } => {
                self.commit_text(&mut edit, &elements, &element_id, text)?
            }
            CancelTextEdit => self.text = None,
            SetImageCrop { element_id, crop } => {
                let image = editable_element(&elements, &element_id)?;
                if image.string("type") != Some("image") {
                    return Err(protocol("invalid whiteboard image crop"));
                }
                let crop = crop.map(normalize_crop).transpose()?;
                edit.set(&element_id, "crop", json!(crop));
            }
            PinElbowSegment {
                element_id,
                segment_index,
                pinned,
            } => {
                let arrow = editable_element(&elements, &element_id)?;
                if arrow.string("type") != Some("arrow") || !flag(arrow, "elbowed") {
                    return Err(protocol("only elbow arrows have pinned segments"));
                }
                let index = usize::try_from(segment_index).map_err(protocol)?;
                let obstacles = elbow::Obstacles::new(scene, &edit);
                elbow::set_pin(&mut edit, arrow, &obstacles, index, pinned)?;
            }
            InsertImage {
                file_id,
                storage_id,
                width,
                height,
                x,
                y,
            } => {
                let storage = Uuid::parse_str(&storage_id).map_err(protocol)?;
                let area = BoardRect {
                    x,
                    y,
                    width,
                    height,
                };
                if !area.is_valid() || width <= 0. || height <= 0. {
                    return Err(protocol("invalid whiteboard image dimensions"));
                }
                super::validate_file_id(&file_id)?;
                let id = Uuid::new_v4().simple().to_string();
                let mut fields = self.base("image");
                write_rect(&mut fields, area);
                fields.extend([
                    ("fileId".into(), json!(file_id)),
                    ("status".into(), json!("saved")),
                    ("scale".into(), json!([1, 1])),
                    ("crop".into(), Value::Null),
                ]);
                edit.files.insert(file_id, storage);
                let mut order = order(&elements);
                order.push(id.clone());
                assign_order(&elements, &order, &BTreeSet::from([id.clone()]), &mut edit)?;
                edit.create.insert(id.clone(), fields);
                self.selected = BTreeSet::from([id]);
            }
        }
        if text_may_expand {
            binding::track(&elements, &mut edit, scene, self.zoom, None)?;
        }
        if !edit.is_empty() {
            board.edit(edit, now)?;
            scene.refresh(board);
        }
        Ok(())
    }

    fn duplicate(&mut self, elements: &[BoardElement], edit: &mut Edit) -> DomainResult<()> {
        let mut ids = self.selected.clone();
        for e in elements.iter().filter(|e| self.selected.contains(&e.id)) {
            ids.extend(
                e.bound_elements
                    .iter()
                    .filter(|(_, b)| **b == Binding::Text)
                    .map(|(id, _)| id.clone()),
            );
        }
        ids.extend(
            elements
                .iter()
                .filter(|e| {
                    e.string("frameId")
                        .is_some_and(|id| self.selected.contains(id))
                })
                .map(|e| e.id.clone()),
        );
        let mut order = order(elements);
        let copies: BTreeMap<_, _> = elements
            .iter()
            .filter(|e| alive(e) && ids.contains(&e.id))
            .map(|e| (e.id.clone(), Uuid::new_v4().simple().to_string()))
            .collect();
        let mut copy_groups = BTreeMap::new();
        for e in elements {
            let Some(id) = copies.get(&e.id) else {
                continue;
            };
            let mut fields = e.fields.clone();
            for key in ["x", "y"] {
                fields.insert(key.into(), json!(e.number(key, 0.) + GRID));
            }
            for key in ["frameId", "containerId"] {
                fields.insert(key.into(), json!(e.string(key).and_then(|k| copies.get(k))));
            }
            fields.insert(
                "groupIds".into(),
                json!(
                    groups(e)
                        .into_iter()
                        .map(|g| copy_groups
                            .entry(g)
                            .or_insert_with(|| Uuid::new_v4().simple().to_string())
                            .clone())
                        .collect::<Vec<_>>()
                ),
            );
            for key in ["startBinding", "endBinding"] {
                let binding = e.value(key).cloned().and_then(|mut b| {
                    let target = b
                        .get("elementId")
                        .and_then(Value::as_str)
                        .and_then(|id| copies.get(id))?;
                    b["elementId"] = json!(target);
                    Some(b)
                });
                fields.insert(key.into(), binding.unwrap_or(Value::Null));
            }
            for (target, kind) in &e.bound_elements {
                if let Some(copy) = copies.get(target) {
                    edit.bind(id, copy, Some(*kind));
                }
            }
            order.push(id.clone());
            edit.create.insert(id.clone(), fields);
        }
        let ids = copies.values().cloned().collect();
        assign_order(elements, &order, &ids, edit)?;
        self.selected = ids;
        Ok(())
    }
}

fn apply_size(edit: &mut Edit, element: &BoardElement, bounds: BoardRect) {
    let before = box_of(element);
    if before.width != bounds.width {
        edit.set(&element.id, "width", json!(bounds.width));
    }
    if before.height != bounds.height {
        edit.set(&element.id, "height", json!(bounds.height));
    }
}

fn reflow_resized_labels(edit: &mut Edit, elements: &[BoardElement]) -> DomainResult<()> {
    let resized: BTreeMap<_, _> = elements
        .iter()
        .filter_map(|e| {
            let next = edit.project(e)?;
            let before = box_of(e);
            let now = box_of(&next);
            (before.width != now.width || before.height != now.height)
                .then_some((e.id.as_str(), next))
        })
        .collect();
    for label in elements
        .iter()
        .filter(|e| alive(e) && e.string("type") == Some("text"))
    {
        let Some(container) = label.string("containerId").and_then(|id| resized.get(id)) else {
            continue;
        };
        let content = label
            .string("originalText")
            .or_else(|| label.string("text"))
            .unwrap_or("");
        let (wrapped, target, bounds) = text::reflow(
            container,
            content,
            label.number("fontFamily", 2.) as u16,
            label.number("fontSize", 20.),
        )?;
        apply_size(edit, container, bounds);
        edit.set(&label.id, "text", json!(wrapped));
        edit.set(&label.id, "angle", json!(container.number("angle", 0.)));
        for (key, value) in rect_fields(target) {
            edit.set(&label.id, key, value);
        }
    }
    Ok(())
}

fn normalize_crop(mut crop: BoardImageCrop) -> DomainResult<BoardImageCrop> {
    // Crop edges are usually computed by a normalized pointer transform in
    // the shell. Accept its rounding error without storing pixels outside
    // the source image.
    const CROP_EPSILON: f64 = 1e-6;
    let clip = |origin: &mut f64, mut size: f64, limit: f64| {
        let end = *origin + size;
        if (-CROP_EPSILON..0.).contains(origin) {
            *origin = 0.;
            size = end;
        }
        let overshoot = end - limit;
        if overshoot > 0. && overshoot <= CROP_EPSILON {
            let extent = limit - *origin;
            if *origin + extent > limit {
                extent.next_down()
            } else {
                extent
            }
        } else {
            size
        }
    };
    crop.width = clip(&mut crop.x, crop.width, crop.natural_width);
    crop.height = clip(&mut crop.y, crop.height, crop.natural_height);
    if crop.is_valid() {
        Ok(crop)
    } else {
        Err(protocol("invalid whiteboard image crop"))
    }
}

fn editable_element<'a>(elements: &'a [BoardElement], id: &str) -> DomainResult<&'a BoardElement> {
    let element = elements
        .iter()
        .find(|e| e.id == id && alive(e))
        .ok_or_else(|| DomainError::NotFound("whiteboard element not found".into()))?;
    if locked(element) {
        return Err(DomainError::Forbidden(
            "whiteboard element is locked".into(),
        ));
    }
    Ok(element)
}

fn alive(e: &BoardElement) -> bool {
    !flag(e, "isDeleted")
}
fn locked(e: &BoardElement) -> bool {
    flag(e, "locked")
}
fn flag(e: &BoardElement, key: &str) -> bool {
    e.value(key).and_then(Value::as_bool) == Some(true)
}
fn is_linear(e: &BoardElement) -> bool {
    matches!(e.string("type"), Some("arrow" | "line"))
}
fn groups(e: &BoardElement) -> Vec<String> {
    e.value("groupIds")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|v| v.as_str().map(str::to_owned))
        .collect()
}
fn group_selection(elements: &[BoardElement], e: &BoardElement) -> BTreeSet<String> {
    let Some(group) = groups(e).pop() else {
        return BTreeSet::from([e.id.clone()]);
    };
    elements
        .iter()
        .filter(|e| alive(e) && groups(e).contains(&group))
        .map(|e| e.id.clone())
        .collect()
}
fn rect_fields(r: BoardRect) -> [(&'static str, Value); 4] {
    [
        ("x", json!(r.x)),
        ("y", json!(r.y)),
        ("width", json!(r.width)),
        ("height", json!(r.height)),
    ]
}
fn write_rect(fields: &mut Fields, r: BoardRect) {
    fields.extend(rect_fields(r).map(|(k, v)| (k.into(), v)));
}
fn curve(a: BoardPoint, b: BoardPoint) -> Vec<BoardPoint> {
    let (dx, dy) = (b.x - a.x, b.y - a.y);
    vec![a, translate(a, dx / 2. - dy * 0.15, dy / 2. + dx * 0.15), b]
}
fn angle_snap(start: BoardPoint, p: BoardPoint) -> BoardPoint {
    let step = PI / 12.;
    let a = ((p.y - start.y).atan2(p.x - start.x) / step).round() * step;
    translate(
        start,
        distance(start, p) * a.cos(),
        distance(start, p) * a.sin(),
    )
}
fn resize(r: BoardRect, a: f64, h: Handle, g: &Gesture) -> (BoardRect, f64, f64) {
    let c = center(r);
    let at = rotate(g.at, c, -a);
    let from = rotate(g.start, c, -a);
    let dx = at.x - from.x;
    let dy = at.y - from.y;
    let west = matches!(h, Handle::NorthWest | Handle::West | Handle::SouthWest);
    let east = matches!(h, Handle::NorthEast | Handle::East | Handle::SouthEast);
    let north = matches!(h, Handle::NorthWest | Handle::North | Handle::NorthEast);
    let south = matches!(h, Handle::SouthWest | Handle::South | Handle::SouthEast);
    let factor = if g.modifiers.alt { 2. } else { 1. };
    let (w, h) = (r.width.max(1.), r.height.max(1.));
    let mut sx = ((w + factor * dx * (i32::from(east) - i32::from(west)) as f64) / w).max(1. / w);
    let mut sy = ((h + factor * dy * (i32::from(south) - i32::from(north)) as f64) / h).max(1. / h);
    if g.modifiers.shift {
        let s = if (sx - 1.).abs() > (sy - 1.).abs() {
            sx
        } else {
            sy
        };
        sx = s;
        sy = s;
    }
    let p = if g.modifiers.alt {
        c
    } else {
        rotate(
            translate(
                c,
                (w * sx - w) * (i32::from(east) - i32::from(west)) as f64 / 2.,
                (h * sy - h) * (i32::from(south) - i32::from(north)) as f64 / 2.,
            ),
            c,
            a,
        )
    };
    (
        BoardRect {
            x: p.x - w * sx / 2.,
            y: p.y - h * sy / 2.,
            width: w * sx,
            height: h * sy,
        },
        sx,
        sy,
    )
}
fn object_snap(
    r: BoardRect,
    scene: &Scene,
    selected: &BTreeSet<String>,
    tolerance: f64,
) -> (f64, f64, Vec<BoardSnapGuide>) {
    let mut best: [Option<(f64, BoardSnapGuide)>; 2] = [None, None];
    for item in scene.items().filter(|i| !selected.contains(&i.id)) {
        let b = item.bounds;
        for (i, lo, span, other, other_span, cross_min, cross_max) in [
            (
                0,
                r.x,
                r.width,
                b.x,
                b.width,
                r.y.min(b.y),
                (r.y + r.height).max(b.y + b.height),
            ),
            (
                1,
                r.y,
                r.height,
                b.y,
                b.height,
                r.x.min(b.x),
                (r.x + r.width).max(b.x + b.width),
            ),
        ] {
            for u in [lo, lo + span / 2., lo + span] {
                for v in [other, other + other_span / 2., other + other_span] {
                    let delta = v - u;
                    if delta.abs() <= tolerance
                        && best[i]
                            .as_ref()
                            .is_none_or(|(current, _)| delta.abs() < current.abs())
                    {
                        let (start, end) = if i == 0 {
                            (point(v, cross_min), point(v, cross_max))
                        } else {
                            (point(cross_min, v), point(cross_max, v))
                        };
                        best[i] = Some((delta, BoardSnapGuide { start, end }));
                    }
                }
            }
        }
    }
    (
        best[0].map_or(0., |(d, _)| d),
        best[1].map_or(0., |(d, _)| d),
        best.into_iter().flatten().map(|(_, g)| g).collect(),
    )
}
fn order(elements: &[BoardElement]) -> Vec<String> {
    elements
        .iter()
        .filter(|e| alive(e))
        .map(|e| e.id.clone())
        .collect()
}

/// Preserve safe aliases to existing keys. A collision, invalid index, or
/// moved run is allocated between its nearest strictly ordered neighbors.
fn assign_order(
    elements: &[BoardElement],
    order: &[String],
    moved: &BTreeSet<String>,
    edit: &mut Edit,
) -> DomainResult<()> {
    let keys: BTreeMap<_, _> = elements
        .iter()
        .filter_map(|e| e.string("index").map(|k| (e.id.as_str(), k)))
        .collect();
    let mut previous = None;
    let mut anchors = Vec::new();
    for (pos, id) in order.iter().enumerate() {
        if let Some(&key) = keys.get(id.as_str())
            && !moved.contains(id)
            && previous.is_none_or(|p: &str| p < key)
            && index_between(Some(key), None).is_ok()
        {
            anchors.push((pos, Some(key)));
            previous = Some(key);
        }
    }
    anchors.push((order.len(), None));
    let (mut start, mut left) = (0, None);
    for (end, right) in anchors {
        let mut new_left = left.map(str::to_owned);
        for id in &order[start..end] {
            let key = index_between(new_left.as_deref(), right)?;
            edit.set(id, "index", json!(key));
            new_left = Some(key);
        }
        start = end + 1;
        left = right;
    }
    Ok(())
}
fn reindex_adopted(
    elements: &[BoardElement],
    adopted: &BTreeMap<String, Vec<String>>,
    edit: &mut Edit,
) -> DomainResult<()> {
    let moved: BTreeSet<_> = adopted.values().flatten().cloned().collect();
    let mut ordered: Vec<_> = order(elements)
        .into_iter()
        .filter(|id| !moved.contains(id))
        .collect();
    let parents: BTreeMap<_, _> = elements
        .iter()
        .filter_map(|e| e.string("frameId").map(|frame| (e.id.as_str(), frame)))
        .collect();
    for (frame, members) in adopted {
        if let Some(index) = ordered
            .iter()
            .rposition(|id| id == frame || parents.get(id.as_str()) == Some(&frame.as_str()))
        {
            let at = index + usize::from(ordered[index] != *frame);
            ordered.splice(at..at, members.iter().cloned());
        }
    }
    assign_order(elements, &ordered, &moved, edit)
}

fn reorder(
    elements: &[BoardElement],
    selection: &BTreeSet<String>,
    command: &BoardCommand,
    edit: &mut Edit,
) -> DomainResult<()> {
    use BoardCommand::*;
    let mut selected: BTreeSet<_> = elements
        .iter()
        .filter(|e| selection.contains(&e.id) && !locked(e))
        .map(|e| e.id.clone())
        .collect();
    let mut items = Vec::new();
    let mut attached = BTreeSet::new();
    for e in elements.iter().filter(|e| alive(e)) {
        if e.string("containerId").is_some_and(|id| {
            elements
                .iter()
                .any(|parent| parent.id == id && alive(parent))
        }) {
            continue;
        }
        let mut unit = vec![e.id.clone()];
        unit.extend(
            e.bound_elements
                .iter()
                .filter(|(id, b)| {
                    **b == Binding::Text && elements.iter().any(|e| e.id == **id && alive(e))
                })
                .map(|(id, _)| id.clone()),
        );
        if unit.iter().any(|id| selected.contains(id)) {
            selected.extend(unit.iter().cloned());
        }
        attached.extend(unit.iter().cloned());
        items.push(unit);
    }
    let missing: Vec<_> = order(elements)
        .into_iter()
        .filter(|id| !attached.contains(id))
        .map(|id| vec![id])
        .collect();
    items.extend(missing);
    let active = |unit: &Vec<String>| unit.iter().any(|id| selected.contains(id));
    match command {
        BringForward => {
            for i in (0..items.len().saturating_sub(1)).rev() {
                if active(&items[i]) && !active(&items[i + 1]) {
                    items.swap(i, i + 1);
                }
            }
        }
        SendBackward => {
            for i in 1..items.len() {
                if active(&items[i]) && !active(&items[i - 1]) {
                    items.swap(i, i - 1);
                }
            }
        }
        BringToFront => items.sort_by_key(active),
        SendToBack => items.sort_by_key(|u| !active(u)),
        _ => {}
    }
    let indices: Vec<_> = items.into_iter().flatten().collect();
    if indices != order(elements) {
        assign_order(elements, &indices, &selected, edit)?;
    }
    Ok(())
}
