// SPDX-License-Identifier: EUPL-1.2

use std::collections::BTreeMap;
use std::time::{Duration, Instant};

use alkemio_domain::{CollabIdentity, Collaborator, MemoSelection};
use serde::{Deserialize, Serialize};
use yrs::sync::{Awareness, AwarenessUpdate};
use yrs::{ClientID, StickyIndex};

use crate::{memo::Memo, wire};

const REMOTE_TTL: Duration = Duration::from_secs(30);

#[derive(Clone, Serialize, Deserialize)]
struct Cursor {
    anchor: StickyIndex,
    head: StickyIndex,
}

#[derive(Clone, Serialize, Deserialize)]
struct Peer {
    user: CollabIdentity,
    cursor: Option<Cursor>,
}

pub struct Presence {
    awareness: Awareness,
    local: Peer,
    seen: BTreeMap<ClientID, Instant>,
    dirty: bool,
}

impl Presence {
    pub(crate) fn identity(&self) -> &CollabIdentity {
        &self.local.user
    }

    pub(crate) fn set_identity(&mut self, identity: CollabIdentity) {
        self.local.user = identity;
        self.dirty = true;
    }

    pub fn new(memo: &Memo, user: CollabIdentity) -> Self {
        Self {
            awareness: Awareness::new(memo.doc.clone()),
            local: Peer { user, cursor: None },
            seen: BTreeMap::new(),
            dirty: true,
        }
    }

    pub fn set_selection(&mut self, selection: Option<MemoSelection>, memo: &Memo) {
        self.local.cursor = selection.and_then(|selection| {
            Some(Cursor {
                anchor: memo.relative_position(&selection.anchor)?,
                head: memo.relative_position(&selection.head)?,
            })
        });
        self.dirty = true;
    }

    pub fn apply(&mut self, mut update: AwarenessUpdate) {
        // A remote frame can announce other peers' departures. This client owns its own state.
        update.clients.remove(&self.awareness.client_id());
        let clients: Vec<_> = update.clients.keys().copied().collect();
        if self.awareness.apply_update(update).is_ok() {
            for id in clients {
                if self.awareness.state::<Peer>(id).is_some() {
                    self.seen.insert(id, Instant::now());
                } else {
                    self.seen.remove(&id);
                }
            }
        }
    }

    pub fn clear_remote(&mut self) {
        self.seen.clear();
    }

    pub fn frame(&mut self, renew: bool) -> Option<Vec<u8>> {
        self.seen.retain(|_, seen| seen.elapsed() < REMOTE_TTL);
        if !(std::mem::take(&mut self.dirty) || renew) {
            return None;
        }
        self.awareness.set_local_state(&self.local).ok()?;
        self.local_frame()
    }

    pub fn leave(&self) -> Option<Vec<u8>> {
        self.awareness.clean_local_state();
        self.local_frame()
    }

    fn local_frame(&self) -> Option<Vec<u8>> {
        self.awareness
            .update_with_clients([self.awareness.client_id()])
            .ok()
            .map(wire::awareness)
    }

    pub fn collaborators(&self, memo: &Memo) -> Vec<Collaborator> {
        self.seen
            .iter()
            .filter(|(_, seen)| seen.elapsed() < REMOTE_TTL)
            .filter_map(|(&id, _)| {
                let peer = self.awareness.state::<Peer>(id)?;
                let selection = peer.cursor.and_then(|cursor| {
                    Some(MemoSelection {
                        anchor: memo.resolve_position(&cursor.anchor)?,
                        head: memo.resolve_position(&cursor.head)?,
                    })
                });
                Some(Collaborator {
                    client_id: id.get(),
                    name: peer.user.name,
                    color: peer.user.color,
                    selection,
                })
            })
            .collect()
    }
}
