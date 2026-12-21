// SPDX-License-Identifier: EUPL-1.2

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

use alkemio_domain::{BoardPoint, BoardRect};
use serde_json::{Value, json};

use super::{
    BoardElement,
    akdl::Op,
    binding::box_of,
    edit::Edit,
    geometry,
    hit::{contains, overlaps_frame},
    model::Element,
    scene::Scene,
};

pub(super) fn is_frame(element: &BoardElement) -> bool {
    matches!(element.string("type"), Some("frame" | "magicframe"))
}

/// Reconcile the frame under the drop point with the elements actually
/// transformed. Preserve an existing frame while a member (or any member of
/// its group) overlaps it. A frame's children travel with it as a unit.
pub(super) fn track(
    elements: &[BoardElement],
    edit: &mut Edit,
    scene: &Scene,
    drop: Option<BoardPoint>,
    moving: &BTreeSet<String>,
) -> BTreeMap<String, Vec<String>> {
    let frames: HashMap<_, _> = elements
        .iter()
        .filter(|e| is_frame(e) && e.value("isDeleted").and_then(Value::as_bool) != Some(true))
        .map(|e| {
            let projected = edit.project(e);
            (e.id.as_str(), box_of(projected.as_ref().unwrap_or(e)))
        })
        .collect();
    if frames.is_empty() && !elements.iter().any(|e| e.string("frameId").is_some()) {
        return BTreeMap::new();
    }
    let drop_frame = drop.and_then(|point| {
        elements.iter().rev().find_map(|e| {
            let id = e.id.as_str();
            let rect = frames.get(id)?;
            (!edit.patch.contains_key(id) && contains(*rect, point)).then_some(id)
        })
    });

    let mut geometries = HashMap::new();
    let mut frame_groups = HashSet::new();
    let mut group_members: HashMap<_, Vec<_>> = HashMap::new();
    let moved = |e: &BoardElement| moving.contains(&e.id) && edit.patch.contains_key(&e.id);
    let active_groups: HashSet<_> = elements
        .iter()
        .filter(|e| moved(e))
        .flat_map(groups)
        .collect();
    for e in elements {
        let groups = groups(e);
        if frames.contains_key(e.id.as_str()) {
            frame_groups.extend(groups);
            continue;
        }
        let moved = moved(e);
        if e.string("containerId").is_some()
            || !moved && !groups.clone().any(|id| active_groups.contains(id))
        {
            continue;
        }
        let next = if moved {
            edit.project(e).expect("planned transform")
        } else {
            e.clone()
        };
        let Some(element) = Element::read(next) else {
            continue;
        };
        let bounds = if moved {
            None
        } else {
            scene.draw_item(&e.id).map(|item| item.bounds)
        }
        .unwrap_or_else(|| bounds(&element));
        if !bounds.is_valid() {
            continue;
        }
        geometries.insert(e.id.as_str(), (element, bounds));
        for group in groups {
            group_members.entry(group).or_default().push(e.id.as_str());
        }
    }

    let mut desired = HashMap::new();
    let mut group_overlaps = HashMap::new();
    for e in elements.iter().filter(|e| moved(e)) {
        let id = e.id.as_str();
        let Some((element, bounds)) = geometries.get(id) else {
            continue;
        };
        let current = e.string("frameId");
        let next =
            if current.is_some_and(|id| frames.contains_key(id) && edit.patch.contains_key(id)) {
                current
            } else if groups(e).any(|group| frame_groups.contains(group)) {
                None
            } else {
                let mut overlaps = |frame_id: &str| {
                    let Some(&frame) = frames.get(frame_id) else {
                        return false;
                    };
                    overlaps_frame(element, *bounds, frame)
                        || groups(e).any(|group| {
                            *group_overlaps
                                .entry((group, frame_id.to_owned()))
                                .or_insert_with(|| {
                                    group_members.get(group).into_iter().flatten().any(|id| {
                                        let (member, bounds) = &geometries[id];
                                        overlaps_frame(member, *bounds, frame)
                                    })
                                })
                        })
                };
                drop_frame
                    .filter(|id| overlaps(id))
                    .or_else(|| current.filter(|id| overlaps(id)))
            };
        desired.insert(id, next);
    }

    // Labels follow their container's membership, even when their own text
    // rectangle or reverse binding is stale.
    let mut adopted = BTreeMap::<String, Vec<String>>::new();
    for e in elements
        .iter()
        .filter(|e| e.value("isDeleted").and_then(Value::as_bool) != Some(true))
    {
        let id = e.id.as_str();
        let next = e
            .string("containerId")
            .and_then(|parent| desired.get(parent))
            .or_else(|| desired.get(id));
        if let Some(&next) = next
            && next != e.string("frameId")
        {
            edit.set(id, "frameId", json!(next));
            if let Some(frame) = next {
                adopted
                    .entry(frame.to_owned())
                    .or_default()
                    .push(e.id.clone());
            }
        }
    }
    adopted
}

fn bounds(element: &Element) -> BoardRect {
    // Include stored points outside the nominal box without rebuilding shadow,
    // freehand or hatch paint ops in every preview.
    let points: Vec<_> = element.raw.points().into_iter().map(Op::Move).collect();
    geometry::bounds(element.rect, element.angle, &points)
}

fn groups(element: &BoardElement) -> impl Iterator<Item = &str> + Clone {
    element
        .value("groupIds")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
}
