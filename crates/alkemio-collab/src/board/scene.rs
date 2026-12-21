// SPDX-License-Identifier: EUPL-1.2

use std::collections::{BTreeMap, HashMap, HashSet};

use alkemio_domain::{
    BoardAssetRequest, BoardDrawItem, BoardFrame, BoardFrameInfo, BoardImageSize, BoardLayer,
    BoardMinimap, BoardMinimapItem, BoardRect, BoardSearchHit, DomainResult,
};

use super::{
    Binding, Board, akdl, export, geometry,
    model::{Element, Kind},
    text,
};

#[derive(Clone)]
struct Entry {
    element: Element,
    target: BoardRect,
    storage_id: Option<String>,
    draw: BoardDrawItem,
    rank: usize,
    search: Option<(String, String)>,
}

impl Entry {
    fn visible_bounds(&self) -> Option<BoardRect> {
        self.draw.clip.map_or(Some(self.draw.bounds), |clip| {
            intersection(self.draw.bounds, clip)
        })
    }
}

/// Geometry is retained separately from the Yjs state and from presence. The
/// latest transition supplies one-revision deltas. A missed revision is a full
/// resnapshot, so a parked window never retains a log of past scene contents.
#[derive(Clone)]
pub struct Scene {
    rev: u64,
    entries: HashMap<String, Entry>,
    order: Vec<String>,
    background: String,
    frames: Vec<BoardFrameInfo>,
    minimap_items: Vec<BoardMinimapItem>,
    obstacles: HashMap<String, super::elbow::Obstacle>,
    obstacle_tree: SpatialTree,
    bounds: Option<BoardRect>,
    tree: SpatialTree,
    last: Delta,
}

#[derive(Clone, Default)]
struct Delta {
    previous: Option<u64>,
    changed: Vec<String>,
    removed: Vec<String>,
    order: bool,
}

impl Default for Scene {
    fn default() -> Self {
        Self {
            rev: 0,
            entries: HashMap::new(),
            order: Vec::new(),
            background: "#ffffff".into(),
            frames: Vec::new(),
            minimap_items: Vec::new(),
            obstacles: HashMap::new(),
            obstacle_tree: SpatialTree::default(),
            bounds: None,
            tree: SpatialTree::default(),
            last: Delta::default(),
        }
    }
}

impl Scene {
    pub fn refresh(&mut self, board: &Board) -> bool {
        let elements: Vec<_> = board
            .elements()
            .into_iter()
            .filter_map(Element::read)
            .collect();
        let obstacles: HashMap<_, _> = elements
            .iter()
            .filter_map(|el| {
                super::elbow::Obstacle::read(&el.raw).map(|obstacle| (el.raw.id.clone(), obstacle))
            })
            .collect();
        if self.obstacles != obstacles {
            // Use full padded bounds, independent of the display clip. The
            // candidate query must also find a wide stroke at the window edge.
            self.obstacle_tree = SpatialTree::new(
                obstacles
                    .iter()
                    .map(|(id, obstacle)| (id.clone(), obstacle.padded))
                    .collect(),
            );
            self.obstacles = obstacles;
        }
        let by_id: HashMap<_, _> = elements.iter().map(|el| (el.raw.id.as_str(), el)).collect();
        let files = board.files();
        let state = board.app_state();
        let background = state
            .get("viewBackgroundColor")
            .and_then(serde_json::Value::as_str)
            .and_then(|bg| geometry::color(bg).map(|_| bg))
            .unwrap_or("#ffffff");
        let mut order = Vec::new();
        let mut frames = Vec::new();
        let mut changed = Vec::new();
        let mut removed = Vec::new();
        let mut entries = HashMap::with_capacity(elements.len());
        for el in &elements {
            let raw = &el.raw;
            let bound = raw.string("containerId").and_then(|id| by_id.get(id));
            // Corrupt concurrent duplicate labels remain in Yjs. Only the
            // lowest text id in the container's binding map is rendered.
            if el.kind == Kind::Text
                && bound.is_some_and(|parent| {
                    parent
                        .raw
                        .bound_elements
                        .iter()
                        .any(|(id, kind)| *kind == Binding::Text && id != &raw.id)
                })
            {
                continue;
            }
            let clip = raw
                .string("frameId")
                .and_then(|id| by_id.get(id))
                .filter(|el| el.is_frame())
                .map(|el| el.rect);
            let target = if el.kind == Kind::Text
                && let Some(parent) = bound
                && matches!(parent.kind, Kind::Rectangle | Kind::Ellipse | Kind::Diamond)
            {
                text::position(
                    parent.rect,
                    el.rect.width.min(text::available_width(&parent.raw)),
                    el.rect.height,
                )
            } else {
                el.rect
            };
            let storage_id = raw
                .string("fileId")
                .and_then(|id| files.get(id))
                .and_then(serde_json::Value::as_str)
                .filter(|id| uuid::Uuid::parse_str(id).is_ok())
                .map(str::to_owned);
            order.push(raw.id.clone());
            if el.is_frame() {
                frames.push(BoardFrameInfo {
                    id: raw.id.clone(),
                    name: raw
                        .string("name")
                        .unwrap_or(if el.kind == Kind::MagicFrame {
                            "Magic frame"
                        } else {
                            "Frame"
                        })
                        .to_owned(),
                    x: target.x,
                    y: target.y,
                    width: target.width,
                    height: target.height,
                });
            }
            let previous = self.entries.remove(&raw.id);
            if let Some(old) = previous.as_ref()
                && old.element == *el
                && old.draw.clip == clip
                && old.target == target
                && old.storage_id == storage_id
            {
                let mut entry = previous.unwrap();
                entry.rank = order.len() - 1;
                entries.insert(raw.id.clone(), entry);
                continue;
            }
            let ops = geometry::paint_ops(el, target, storage_id.as_deref());
            let bounds = geometry::bounds(target, el.angle, &ops);
            if !bounds.is_valid() {
                if previous.is_some() {
                    removed.push(raw.id.clone());
                }
                order.pop();
                if el.is_frame() {
                    frames.pop();
                }
                continue;
            }
            changed.push(raw.id.clone());
            entries.insert(
                raw.id.clone(),
                Entry {
                    element: el.clone(),
                    target,
                    storage_id,
                    rank: order.len() - 1,
                    search: search_text(el).map(|text| (text.to_owned(), text.to_lowercase())),
                    draw: BoardDrawItem {
                        id: raw.id.clone(),
                        epoch: previous.map_or(self.rev + 1, |old| old.draw.epoch + 1),
                        x: target.x,
                        y: target.y,
                        width: target.width,
                        height: target.height,
                        angle: el.angle,
                        bounds,
                        opacity: el.opacity,
                        clip,
                        layer: BoardLayer::Base,
                        ops: akdl::encode(&ops),
                    },
                },
            );
        }
        removed.extend(self.entries.drain().map(|(id, _)| id));
        removed.sort();
        self.entries = entries;
        let order_changed = self.order != order;
        if changed.is_empty()
            && removed.is_empty()
            && !order_changed
            && self.background == background
            && self.frames == frames
        {
            return false;
        }
        if !changed.is_empty() || !removed.is_empty() {
            self.tree = SpatialTree::new(
                self.entries
                    .values()
                    .filter_map(|entry| Some((entry.draw.id.clone(), entry.visible_bounds()?)))
                    .collect(),
            );
            self.bounds = self.tree.bounds();
        }
        self.minimap_items = order
            .iter()
            .filter_map(|id| {
                let entry = &self.entries[id];
                let element = &entry.element;
                Some(BoardMinimapItem {
                    id: id.clone(),
                    bounds: entry.visible_bounds()?,
                    fill_color: color_field(&element.raw, "backgroundColor")
                        .filter(|rgba| rgba[3] > 0)
                        .map(hex_color),
                    stroke_color: hex_color(
                        color_field(&element.raw, "strokeColor").unwrap_or([30, 30, 30, 255]),
                    ),
                    is_frame: element.is_frame(),
                    is_selected: false,
                })
            })
            .collect();
        self.last = Delta {
            previous: Some(self.rev),
            changed,
            removed,
            order: order_changed,
        };
        self.rev += 1;
        self.order = order;
        self.frames = frames;
        self.background = background.into();
        true
    }

    pub fn take_frame(&self, since_rev: Option<u64>) -> BoardFrame {
        let current = since_rev == Some(self.rev);
        let delta = !current && since_rev.is_some() && self.last.previous == since_rev;
        let full = !current && !delta;
        let ids = if full {
            &self.order[..]
        } else if delta {
            &self.last.changed[..]
        } else {
            &[]
        };
        let upserts = ids.iter().map(|id| self.entries[id].draw.clone()).collect();
        let mut requested = HashSet::new();
        let asset_requests = ids
            .iter()
            .filter_map(|id| {
                let entry = &self.entries[id];
                let file = entry.element.raw.string("fileId")?;
                let storage_id = entry.storage_id.as_ref()?;
                if entry.element.kind != Kind::Image
                    || matches!(
                        entry.element.raw.string("status"),
                        Some("pending" | "error")
                    )
                {
                    return None;
                }
                if !requested.insert(file) {
                    return None;
                }
                Some(BoardAssetRequest {
                    file_id: file.into(),
                    storage_id: storage_id.clone(),
                    size: BoardImageSize::Screen,
                })
            })
            .collect();
        BoardFrame {
            rev: self.rev,
            full,
            upserts,
            removes: if delta {
                self.last.removed.clone()
            } else {
                Vec::new()
            },
            order: (full || delta && self.last.order).then(|| self.order.clone()),
            background_color: self.background.clone(),
            scene_bounds: self.bounds,
            frames: self.frames.clone(),
            asset_requests,
            ..Default::default()
        }
    }

    pub fn minimap<'a>(
        &self,
        viewport: Option<BoardRect>,
        selection: impl IntoIterator<Item = &'a str>,
    ) -> BoardMinimap {
        let selection: HashSet<_> = selection.into_iter().collect();
        let mut items = self.minimap_items.clone();
        for item in &mut items {
            item.is_selected = selection.contains(item.id.as_str());
        }
        BoardMinimap {
            scene_bounds: self.bounds,
            viewport,
            items,
        }
    }

    /// The retained order also gives search results a stable canvas order.
    /// Bound labels are stored text elements, so each appears once.
    pub fn find_text(&self, query: &str) -> Vec<BoardSearchHit> {
        let query = query.trim().to_lowercase();
        if query.is_empty() {
            return Vec::new();
        }
        self.order
            .iter()
            .filter_map(|id| {
                let entry = &self.entries[id];
                let el = &entry.element;
                let (source, folded) = entry.search.as_ref()?;
                if !folded.contains(&query) {
                    return None;
                }
                let snippet = source
                    .lines()
                    .find(|line| line.to_lowercase().contains(&query))
                    .unwrap_or(source);
                Some(BoardSearchHit {
                    element_id: id.clone(),
                    snippet: snippet.into(),
                    bounds: entry.visible_bounds()?,
                    is_frame: el.is_frame(),
                })
            })
            .collect()
    }

    pub fn element_bounds(&self, id: &str) -> Option<BoardRect> {
        let entry = self.entries.get(id)?;
        entry.visible_bounds()
    }

    pub fn bounds(&self) -> Option<BoardRect> {
        self.bounds
    }
    pub fn frames(&self) -> &[BoardFrameInfo] {
        &self.frames
    }
    pub fn query(&self, rect: BoardRect) -> Vec<String> {
        self.tree.query(rect)
    }

    pub(super) fn obstacle_bounds(&self) -> Option<BoardRect> {
        self.obstacle_tree.bounds()
    }
    pub(super) fn obstacle(&self, id: &str) -> Option<super::elbow::Obstacle> {
        self.obstacles.get(id).copied()
    }
    pub(super) fn obstacle_element(&self, id: &str) -> Option<&super::BoardElement> {
        Some(&self.entries.get(id)?.element.raw)
    }
    pub(super) fn query_obstacles(&self, area: BoardRect) -> Vec<String> {
        self.obstacle_tree.query(area)
    }

    pub(super) fn query_draws(&self, area: BoardRect) -> Vec<&BoardDrawItem> {
        let mut entries: Vec<_> = self
            .query(area)
            .into_iter()
            .map(|id| &self.entries[&id])
            .collect();
        entries.sort_unstable_by_key(|e| e.rank);
        entries.into_iter().map(|e| &e.draw).collect()
    }

    pub fn export_svg(&self, frame_id: Option<&str>) -> DomainResult<String> {
        export::svg(self, frame_id)
    }
    pub fn export_pdf(&self, frame_id: Option<&str>) -> DomainResult<Vec<u8>> {
        self.export_pdf_with_images(frame_id, &BTreeMap::new())
    }

    pub fn export_pdf_with_images(
        &self,
        frame_id: Option<&str>,
        images: &BTreeMap<String, super::PdfImage>,
    ) -> DomainResult<Vec<u8>> {
        export::pdf(self, frame_id, images)
    }

    pub fn export_assets(&self, frame_id: Option<&str>) -> DomainResult<Vec<BoardAssetRequest>> {
        let clip = frame_id
            .map(|id| {
                self.frames
                    .iter()
                    .find(|frame| frame.id == id)
                    .map(BoardFrameInfo::rect)
                    .ok_or_else(|| {
                        alkemio_domain::DomainError::NotFound("whiteboard frame not found".into())
                    })
            })
            .transpose()?;
        let mut assets = self.take_frame(None).asset_requests;
        if let Some(clip) = clip {
            let files: HashSet<_> = self
                .entries
                .values()
                .filter(|entry| intersection(clip, entry.draw.bounds).is_some())
                .filter_map(|entry| entry.element.raw.string("fileId"))
                .collect();
            assets.retain(|asset| files.contains(asset.file_id.as_str()));
        }
        for asset in &mut assets {
            asset.size = BoardImageSize::Original;
        }
        Ok(assets)
    }

    pub(crate) fn draw_item(&self, id: &str) -> Option<&BoardDrawItem> {
        self.entries.get(id).map(|entry| &entry.draw)
    }

    #[cfg(feature = "net")]
    pub(crate) fn order(&self) -> &[String] {
        &self.order
    }

    pub(super) fn items(&self) -> impl DoubleEndedIterator<Item = &BoardDrawItem> {
        self.order.iter().map(|id| &self.entries[id].draw)
    }
    pub(super) fn background(&self) -> &str {
        &self.background
    }
    pub(super) fn asset(&self, file_id: &str) -> Option<&str> {
        self.entries.values().find_map(|e| {
            (e.element.raw.string("fileId") == Some(file_id))
                .then_some(e.storage_id.as_deref())
                .flatten()
        })
    }
}

fn color_field(element: &super::BoardElement, key: &str) -> Option<akdl::Color> {
    let value = element.string(key)?.trim().to_ascii_lowercase();
    geometry::color(&value)
}

fn hex_color([r, g, b, a]: akdl::Color) -> String {
    if a == 255 {
        format!("#{r:02X}{g:02X}{b:02X}")
    } else {
        format!("#{r:02X}{g:02X}{b:02X}{a:02X}")
    }
}

fn search_text(element: &Element) -> Option<&str> {
    if element.is_frame() {
        Some(
            element
                .raw
                .string("name")
                .unwrap_or(if element.kind == Kind::MagicFrame {
                    "Magic frame"
                } else {
                    "Frame"
                }),
        )
    } else if element.kind == Kind::Text {
        element
            .raw
            .string("originalText")
            .or_else(|| element.raw.string("text"))
    } else {
        None
    }
}

pub(super) fn union(a: BoardRect, b: BoardRect) -> BoardRect {
    let (x, y) = (a.x.min(b.x), a.y.min(b.y));
    BoardRect {
        x,
        y,
        width: (a.x + a.width).max(b.x + b.width) - x,
        height: (a.y + a.height).max(b.y + b.height) - y,
    }
}

pub(super) fn intersection(a: BoardRect, b: BoardRect) -> Option<BoardRect> {
    let (x, y) = (a.x.max(b.x), a.y.max(b.y));
    let r = BoardRect {
        x,
        y,
        width: (a.x + a.width).min(b.x + b.width) - x,
        height: (a.y + a.height).min(b.y + b.height) - y,
    };
    r.is_valid().then_some(r)
}

/// Bulk-loaded R-tree. Nodes are packed by spatial order in groups of eight.
/// The branching factor affects query locality, never the number of items.
#[derive(Clone, Default)]
struct SpatialTree {
    leaves: Vec<(String, BoardRect)>,
    levels: Vec<Vec<Node>>,
}
#[derive(Clone)]
struct Node {
    bounds: BoardRect,
    children: std::ops::Range<usize>,
}
impl SpatialTree {
    fn new(mut leaves: Vec<(String, BoardRect)>) -> Self {
        leaves.sort_by(|(ai, a), (bi, b)| {
            a.x.total_cmp(&b.x)
                .then_with(|| a.y.total_cmp(&b.y))
                .then_with(|| ai.cmp(bi))
        });
        let mut levels = Vec::new();
        let pack = |rects: &[BoardRect]| {
            rects
                .chunks(8)
                .enumerate()
                .map(|(i, part)| Node {
                    bounds: part.iter().copied().reduce(union).unwrap(),
                    children: i * 8..i * 8 + part.len(),
                })
                .collect::<Vec<_>>()
        };
        let mut rects: Vec<_> = leaves.iter().map(|(_, b)| *b).collect();
        while !rects.is_empty() {
            let next = pack(&rects);
            let finished = next.len() == 1;
            rects = next.iter().map(|node| node.bounds).collect();
            levels.push(next);
            if finished {
                break;
            }
        }
        Self { leaves, levels }
    }
    fn bounds(&self) -> Option<BoardRect> {
        self.levels.last().map(|nodes| nodes[0].bounds)
    }
    fn query(&self, rect: BoardRect) -> Vec<String> {
        let mut result = Vec::new();
        let Some(top) = self.levels.len().checked_sub(1) else {
            return result;
        };
        let mut pending = vec![(top, 0)];
        while let Some((level, index)) = pending.pop() {
            let node = &self.levels[level][index];
            if intersection(rect, node.bounds).is_none() {
                continue;
            }
            if level == 0 {
                result.extend(node.children.clone().filter_map(|i| {
                    intersection(rect, self.leaves[i].1).map(|_| self.leaves[i].0.clone())
                }));
            } else {
                pending.extend(node.children.clone().rev().map(|i| (level - 1, i)));
            }
        }
        result
    }
}
