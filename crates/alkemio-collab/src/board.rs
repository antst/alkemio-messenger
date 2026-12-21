// SPDX-License-Identifier: EUPL-1.2

mod index;
pub use index::index_between;

use std::collections::BTreeMap;

use alkemio_domain::DomainResult;
use serde_json::Value;
use uuid::Uuid;
use yrs::types::ToJson;
use yrs::{Any, Doc, Map, MapPrelim, MapRef, Out, ReadTxn, Transact, UndoManager};

use crate::{LOCAL, apply_update, full_update, new_doc, protocol};

type Fields = BTreeMap<String, Value>;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Binding {
    Arrow,
    Text,
}

impl Binding {
    fn name(self) -> &'static str {
        match self {
            Self::Arrow => "arrow",
            Self::Text => "text",
        }
    }
}

#[derive(Debug, PartialEq)]
pub struct BoardElement {
    pub id: String,
    pub fields: Fields,
    pub bound_elements: BTreeMap<String, Binding>,
}

pub struct Board {
    doc: Doc,
    elements: MapRef,
    deletions: MapRef,
    files: MapRef,
    app_state: MapRef,
    history: UndoManager,
}

impl Default for Board {
    fn default() -> Self {
        let doc = new_doc();
        let elements = doc.get_or_insert_map("elements");
        let deletions = doc.get_or_insert_map("elementDeletions");
        let files = doc.get_or_insert_map("files");
        let app_state = doc.get_or_insert_map("appState");
        let mut history = UndoManager::new(&doc, &elements);
        history.expand_scope(&deletions);
        history.include_origin(LOCAL);
        Self {
            doc,
            elements,
            deletions,
            files,
            app_state,
            history,
        }
    }
}

fn json(v: Any) -> Value {
    let mut encoded = String::new();
    v.to_json(&mut encoded);
    serde_json::from_str(&encoded).unwrap_or(Value::Null)
}

fn fields(map: &MapRef, tx: &impl ReadTxn) -> Fields {
    map.iter(tx)
        .map(|(key, value)| (key.to_string(), json(value.to_json(tx))))
        .collect()
}

fn writable(key: &str) -> bool {
    !matches!(
        key,
        "id" | "version" | "versionNonce" | "updated" | "isDeleted" | "boundElements"
    )
}

impl Board {
    pub fn apply(&self, bytes: &[u8]) -> DomainResult<()> {
        apply_update(&self.doc, bytes)
    }

    pub fn encode(&self) -> Vec<u8> {
        full_update(&self.doc)
    }

    pub fn elements(&self) -> Vec<BoardElement> {
        let tx = self.doc.transact();
        let mut elements: Vec<_> = self
            .elements
            .iter(&tx)
            .filter_map(|(id, element)| {
                let map = element.cast::<MapRef>().ok()?;
                let mut fields = fields(&map, &tx);
                fields.remove("boundElements");
                let mut bound_elements: BTreeMap<_, _> = map
                    .get(&tx, "boundElements")
                    .and_then(|v| v.cast::<MapRef>().ok())
                    .map(|bindings| {
                        bindings
                            .iter(&tx)
                            .filter_map(|(k, v)| {
                                let binding = match v {
                                    Out::Any(Any::String(s)) if s.as_ref() == "text" => {
                                        Binding::Text
                                    }
                                    Out::Any(Any::String(s)) if s.as_ref() == "arrow" => {
                                        Binding::Arrow
                                    }
                                    _ => return None,
                                };
                                Some((k.to_string(), binding))
                            })
                            .collect()
                    })
                    .unwrap_or_default();
                let mut has_text = false;
                bound_elements.retain(|_, binding| {
                    *binding != Binding::Text || !std::mem::replace(&mut has_text, true)
                });
                Some(BoardElement {
                    id: id.into(),
                    fields,
                    bound_elements,
                })
            })
            .collect();
        elements.sort_by(|a, b| {
            let index = |el: &BoardElement| {
                el.fields
                    .get("index")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_owned()
            };
            index(a).cmp(&index(b)).then_with(|| a.id.cmp(&b.id))
        });
        elements
    }

    pub fn app_state(&self) -> Fields {
        fields(&self.app_state, &self.doc.transact())
    }

    pub fn files(&self) -> Fields {
        fields(&self.files, &self.doc.transact())
    }

    pub fn deletions(&self) -> Fields {
        fields(&self.deletions, &self.doc.transact())
    }

    pub fn create(&mut self, id: &str, values: Fields, now_ms: u64) -> DomainResult<()> {
        if id.is_empty() || self.elements.contains_key(&self.doc.transact(), id) {
            return Err(protocol(
                "whiteboard element id is empty or already present",
            ));
        }
        let values = values
            .into_iter()
            .filter(|(key, _)| writable(key))
            .map(|(key, value)| Ok((key, Any::from_json(&value.to_string()).map_err(protocol)?)))
            .collect::<DomainResult<Vec<_>>>()?;
        let map = {
            let mut tx = self.doc.transact_mut_with("structural");
            let map = self.elements.insert(&mut tx, id, MapPrelim::default());
            for (key, value) in values {
                map.insert(&mut tx, key, value);
            }
            map.insert(&mut tx, "id", id);
            map.insert(&mut tx, "boundElements", MapPrelim::default());
            map.insert(&mut tx, "isDeleted", true);
            self.deletions
                .insert(&mut tx, id, Any::Number(now_ms as f64));
            map
        };
        self.history.reset();
        {
            let mut tx = self.doc.transact_mut_with(LOCAL);
            map.insert(&mut tx, "isDeleted", false);
            self.deletions.remove(&mut tx, id);
        }
        self.history.reset();
        Ok(())
    }

    fn element(&self, txn: &impl ReadTxn, id: &str) -> DomainResult<MapRef> {
        self.elements
            .get(txn, id)
            .and_then(|v| v.cast::<MapRef>().ok())
            .ok_or_else(|| protocol("unknown board element"))
    }

    pub fn patch(&mut self, id: &str, patch: BTreeMap<String, Option<Value>>) -> DomainResult<()> {
        let values = patch
            .into_iter()
            .filter(|(key, _)| writable(key))
            .map(|(key, value)| {
                Ok((
                    key,
                    value
                        .map(|v| Any::from_json(&v.to_string()))
                        .transpose()
                        .map_err(protocol)?,
                ))
            })
            .collect::<DomainResult<Vec<_>>>()?;
        self.history.reset();
        let mut tx = self.doc.transact_mut_with(LOCAL);
        let element = self.element(&tx, id)?;
        for (key, value) in values {
            if let Some(value) = value {
                if element.get(&tx, &key) != Some(Out::Any(value.clone())) {
                    element.insert(&mut tx, key, value);
                }
            } else {
                element.remove(&mut tx, &key);
            }
        }
        Ok(())
    }

    pub fn set_binding(
        &mut self,
        id: &str,
        to: &str,
        binding: Option<Binding>,
    ) -> DomainResult<()> {
        self.history.reset();
        let mut tx = self.doc.transact_mut_with(LOCAL);
        let element = self.element(&tx, id)?;
        let map: MapRef = match element.get(&tx, "boundElements") {
            Some(Out::YMap(map)) => map,
            None if binding.is_none() => return Ok(()),
            None => element.insert(&mut tx, "boundElements", MapPrelim::default()),
            _ => return Err(protocol("invalid board binding map")),
        };
        if let Some(binding) = binding {
            map.insert(&mut tx, to, binding.name());
        } else {
            map.remove(&mut tx, to);
        }
        Ok(())
    }

    pub fn delete(&mut self, id: &str, now_ms: u64) -> DomainResult<()> {
        self.history.reset();
        let mut tx = self.doc.transact_mut_with(LOCAL);
        let element = self.element(&tx, id)?;
        element.insert(&mut tx, "isDeleted", true);
        self.deletions
            .insert(&mut tx, id, Any::Number(now_ms as f64));
        Ok(())
    }

    pub fn set_file(&self, file_id: &str, storage_id: Uuid) -> DomainResult<()> {
        if file_id.len() != 40
            || !file_id
                .bytes()
                .all(|ch| ch.is_ascii_hexdigit() && !ch.is_ascii_uppercase())
        {
            return Err(protocol("invalid whiteboard file identifier"));
        }
        self.files.insert(
            &mut self.doc.transact_mut_with(LOCAL),
            file_id,
            storage_id.to_string(),
        );
        Ok(())
    }

    pub fn set_app_state(&self, background: Option<&str>, name: Option<&str>) {
        let mut tx = self.doc.transact_mut_with(LOCAL);
        for (key, value) in [("viewBackgroundColor", background), ("name", name)] {
            if let Some(value) = value {
                self.app_state.insert(&mut tx, key, value);
            }
        }
    }

    pub fn undo(&mut self) -> bool {
        self.history.undo_blocking()
    }

    pub fn redo(&mut self) -> bool {
        self.history.redo_blocking()
    }
}
