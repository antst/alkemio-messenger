// SPDX-License-Identifier: EUPL-1.2

use std::collections::{BTreeMap, BTreeSet};

use alkemio_domain::DomainResult;
use yrs::{Any, Map, MapPrelim, MapRef, Out, Transact};

use super::{Binding, Board, BoardElement, Fields, writable};
use crate::{LOCAL, protocol};

pub(super) type Patch = BTreeMap<String, Option<serde_json::Value>>;

#[derive(Default)]
pub(super) struct Edit {
    pub create: BTreeMap<String, Fields>,
    pub patch: BTreeMap<String, Patch>,
    pub delete: BTreeSet<String>,
    pub bindings: BTreeMap<(String, String), Option<Binding>>,
    pub files: BTreeMap<String, uuid::Uuid>,
}

impl Edit {
    pub fn is_empty(&self) -> bool {
        self.create.is_empty()
            && self.patch.is_empty()
            && self.delete.is_empty()
            && self.bindings.is_empty()
            && self.files.is_empty()
    }

    pub fn project(&self, element: &BoardElement) -> Option<BoardElement> {
        let changes = self.patch.get(&element.id)?;
        let mut projected = element.clone();
        for (key, value) in changes {
            if let Some(value) = value {
                projected.fields.insert(key.clone(), value.clone());
            } else {
                projected.fields.remove(key);
            }
        }
        Some(projected)
    }

    pub fn set(&mut self, id: &str, key: &str, value: serde_json::Value) {
        self.patch
            .entry(id.into())
            .or_default()
            .insert(key.into(), Some(value));
    }
    pub fn bind(&mut self, id: &str, to: &str, binding: Option<Binding>) {
        self.bindings.insert((id.into(), to.into()), binding);
    }
}

impl Board {
    /// Preflight the complete command before allocating any Yjs nodes. Only
    /// reveals and changed keys are tracked by UndoManager. Tombstones and
    /// locators remain addressable even when a creation is undone by a peer.
    pub(super) fn edit(&mut self, edit: Edit, now_ms: u64) -> DomainResult<()> {
        let Edit {
            create,
            patch,
            delete,
            bindings,
            files,
        } = edit;
        let (created, changes) = {
            let tx = self.doc.transact();
            for id in create.keys() {
                if id.is_empty() || self.elements.contains_key(&tx, id) {
                    return Err(protocol("invalid or duplicate whiteboard element id"));
                }
            }
            for id in patch.keys().chain(delete.iter()) {
                if !create.contains_key(id) {
                    self.element(&tx, id)?;
                }
            }
            for (id, _) in bindings.keys() {
                if create.contains_key(id) {
                    continue;
                }
                let map = self.element(&tx, id)?;
                if map
                    .get(&tx, "boundElements")
                    .is_some_and(|v| !matches!(v, Out::YMap(_)))
                {
                    return Err(protocol("invalid board binding map"));
                }
            }
            for file in files.keys() {
                super::validate_file_id(file)?;
            }
            let convert = |v: serde_json::Value| Any::from_json(&v.to_string()).map_err(protocol);
            let created = create
                .into_iter()
                .map(|(id, fields)| {
                    let values = fields
                        .into_iter()
                        .filter(|(k, _)| writable(k))
                        .map(|(k, v)| Ok((k, convert(v)?)))
                        .collect::<DomainResult<Vec<_>>>()?;
                    Ok((id, values))
                })
                .collect::<DomainResult<Vec<_>>>()?;
            let changes = patch
                .into_iter()
                .map(|(id, fields)| {
                    let values = fields
                        .into_iter()
                        .filter(|(k, _)| writable(k))
                        .map(|(k, v)| Ok((k, v.map(convert).transpose()?)))
                        .collect::<DomainResult<Vec<_>>>()?;
                    Ok((id, values))
                })
                .collect::<DomainResult<Vec<_>>>()?;
            (created, changes)
        };
        if !created.is_empty() || !files.is_empty() {
            let mut tx = self.doc.transact_mut_with("structural");
            for (file, storage) in files {
                self.files.insert(&mut tx, file, storage.to_string());
            }
            for (id, values) in &created {
                let map = self
                    .elements
                    .insert(&mut tx, id.as_str(), MapPrelim::default());
                for (key, value) in values {
                    map.insert(&mut tx, key.as_str(), value.clone());
                }
                map.insert(&mut tx, "id", id.as_str());
                map.insert(&mut tx, "boundElements", MapPrelim::default());
                map.insert(&mut tx, "isDeleted", true);
                self.deletions
                    .insert(&mut tx, id.as_str(), Any::Number(now_ms as f64));
            }
        }
        self.history.reset();
        {
            let mut tx = self.doc.transact_mut_with(LOCAL);
            for (id, _) in created {
                self.element(&tx, &id)
                    .expect("preflighted creation")
                    .insert(&mut tx, "isDeleted", false);
                self.deletions.remove(&mut tx, &id);
            }
            for (id, fields) in changes {
                let map = self.element(&tx, &id).expect("preflighted patch");
                for (key, value) in fields {
                    if let Some(value) = value {
                        if map.get(&tx, &key) != Some(Out::Any(value.clone())) {
                            map.insert(&mut tx, key, value);
                        }
                    } else {
                        map.remove(&mut tx, &key);
                    }
                }
            }
            for ((id, to), binding) in bindings {
                let element = self.element(&tx, &id).expect("preflighted binding");
                let map: MapRef = match element.get(&tx, "boundElements") {
                    Some(Out::YMap(map)) => map,
                    _ if binding.is_none() => continue,
                    _ => element.insert(&mut tx, "boundElements", MapPrelim::default()),
                };
                if let Some(binding) = binding {
                    if map.get(&tx, &to) != Some(Out::Any(Any::from(binding.name()))) {
                        map.insert(&mut tx, to, binding.name());
                    }
                } else {
                    map.remove(&mut tx, &to);
                }
            }
            for id in delete {
                let element = self.element(&tx, &id).expect("preflighted deletion");
                if element.get(&tx, "isDeleted") != Some(Out::Any(Any::Bool(true))) {
                    element.insert(&mut tx, "isDeleted", true);
                    self.deletions
                        .insert(&mut tx, id, Any::Number(now_ms as f64));
                }
            }
        }
        self.history.reset();
        Ok(())
    }

    pub fn can_undo(&self) -> bool {
        self.history.can_undo()
    }
    pub fn can_redo(&self) -> bool {
        self.history.can_redo()
    }

    pub fn export_excalidraw_json(&self) -> DomainResult<String> {
        let elements: Vec<_> = self
            .elements()
            .into_iter()
            .map(|e| {
                let mut fields = e.fields;
                fields.insert("id".into(), serde_json::Value::String(e.id));
                fields.insert(
                    "boundElements".into(),
                    if e.bound_elements.is_empty() {
                        serde_json::Value::Null
                    } else {
                        serde_json::Value::Array(
                            e.bound_elements
                                .into_iter()
                                .map(|(id, kind)| serde_json::json!({"id":id,"type":kind.name()}))
                                .collect(),
                        )
                    },
                );
                // Live clients derive render-version metadata on materialization.
                fields.insert("version".into(), serde_json::json!(1));
                fields.insert("versionNonce".into(), serde_json::json!(0));
                serde_json::to_value(fields)
            })
            .collect::<Result<_, _>>()
            .map_err(protocol)?;
        serde_json::to_string(&serde_json::json!({"type":"excalidraw","version":2,"source":"alkemio","elements":elements,"appState":self.app_state(),"files":{}})).map_err(protocol)
    }
}
