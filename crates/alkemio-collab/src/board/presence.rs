// SPDX-License-Identifier: EUPL-1.2

use std::collections::{BTreeMap, VecDeque};
use std::time::Duration;

use alkemio_domain::{
    BoardCursor, BoardEffect, BoardLaserTrail, BoardOverlay, BoardPoint, BoardPointerButton,
    BoardPointerTool, BoardRect, BoardTimer, CollabIdentity,
};
use serde::Deserialize;
use tokio::time::Instant;
use yrs::{
    ClientID,
    sync::{AwarenessUpdate, awareness::AwarenessUpdateEntry},
};

use crate::wire;

// y-protocols renews every 15 seconds and expires peers after 30 seconds.
const PEER_TTL: Duration = Duration::from_secs(30);
// Ephemeral chrome ages out independently of the scene and never hits SQLite.
const TRAIL_TTL: Duration = Duration::from_millis(1800);
// Excalidraw 0.5.3 broadcasts once per second, including after zero, and
// evicts a remote timer after 10 seconds of silence. Match that receive window.
const TIMER_TTL: Duration = Duration::from_secs(10);
// Leading/trailing coalescing mirrors the web viewport cadence.
const PUBLISH_INTERVAL: Duration = Duration::from_millis(100);

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Peer {
    user: Identity,
    pointer: Option<Pointer>,
    button: String,
    viewport_bounds: Option<[f64; 4]>,
    selected_element_ids: BTreeMap<String, bool>,
    following: Option<String>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Identity {
    username: String,
    color: String,
}
#[derive(Deserialize)]
struct Pointer {
    x: f64,
    y: f64,
    #[serde(default)]
    tool: String,
}

struct Remote {
    clock: u32,
    peer: Option<Peer>,
    seen: Instant,
    trail: VecDeque<(Instant, BoardPoint)>,
}
struct Countdown {
    source: String,
    seconds: u32,
    received: Instant,
    next: Instant,
}

pub(crate) struct Presence {
    client: ClientID,
    identity: CollabIdentity,
    viewport: Option<BoardRect>,
    pointer: Option<(BoardPoint, BoardPointerButton, BoardPointerTool)>,
    following: Option<u64>,
    selection: BTreeMap<String, bool>,
    clock: u32,
    sent: Option<Instant>,
    dirty: bool,
    peers: BTreeMap<u64, Remote>,
    timer: Option<Countdown>,
}

impl Presence {
    pub(crate) fn identity(&self) -> &CollabIdentity {
        &self.identity
    }

    pub(crate) fn set_identity(&mut self, identity: CollabIdentity) {
        self.identity = identity;
        self.dirty = true;
    }

    pub(crate) fn new(client: ClientID, identity: CollabIdentity) -> Self {
        Self {
            client,
            identity,
            viewport: None,
            pointer: None,
            following: None,
            selection: BTreeMap::new(),
            clock: 0,
            sent: None,
            dirty: true,
            peers: BTreeMap::new(),
            timer: None,
        }
    }

    pub(crate) fn viewport(&mut self, r: BoardRect) {
        self.dirty |= self.viewport != Some(r);
        self.viewport = Some(r);
    }
    pub(crate) fn pointer(
        &mut self,
        p: Option<(BoardPoint, BoardPointerButton, BoardPointerTool)>,
    ) {
        self.dirty |= self.pointer != p;
        self.pointer = p;
    }
    pub(crate) fn selection<'a>(&mut self, ids: impl Iterator<Item = &'a str>) {
        let selection = ids.map(|id| (id.to_owned(), true)).collect();
        self.dirty |= self.selection != selection;
        self.selection = selection;
    }
    pub(crate) fn follow(&mut self, id: Option<u64>) {
        self.dirty |= self.following != id;
        self.following = id;
    }
    pub(crate) fn disconnect(&mut self) {
        self.peers.clear();
        self.timer = None;
        self.sent = None;
        self.dirty = true;
    }

    pub(crate) fn receive(&mut self, update: AwarenessUpdate) -> bool {
        let now = Instant::now();
        let mut changed = false;
        for (client, entry) in update.clients {
            if client == self.client {
                continue;
            }
            let id = client.get();
            let remote = self.peers.entry(id).or_insert(Remote {
                clock: 0,
                peer: None,
                seen: now,
                trail: VecDeque::new(),
            });
            let peer = if entry.json.as_ref() == "null" {
                None
            } else {
                let Ok(peer) = serde_json::from_str::<Peer>(&entry.json) else {
                    continue;
                };
                Some(peer)
            };
            if entry.clock < remote.clock
                || entry.clock == remote.clock && (peer.is_some() || remote.peer.is_none())
            {
                continue;
            }
            if let Some(p) = peer
                .as_ref()
                .and_then(|p| p.pointer.as_ref())
                .filter(|p| p.tool == "laser" && p.x.is_finite() && p.y.is_finite())
            {
                let point = BoardPoint { x: p.x, y: p.y };
                if remote.trail.back().is_none_or(|(_, last)| *last != point) {
                    remote.trail.push_back((now, point));
                }
            }
            remote.clock = entry.clock;
            remote.peer = peer;
            remote.seen = now;
            changed = true;
        }
        changed
    }

    pub(crate) fn ephemeral(&mut self, bytes: &[u8]) -> Option<BoardEffect> {
        #[derive(Deserialize)]
        #[serde(tag = "type", content = "payload")]
        enum Event {
            #[serde(rename = "EMOJI_REACTION")]
            Reaction {
                emoji: String,
                x: f64,
                y: f64,
                #[serde(default, rename = "senderName")]
                sender_name: String,
                #[serde(default)]
                color: String,
            },
            #[serde(rename = "COUNTDOWN_TIMER")]
            Timer {
                #[serde(rename = "remainingSeconds")]
                remaining_seconds: u32,
                #[serde(rename = "startedBy")]
                started_by: String,
                active: bool,
            },
        }
        match serde_json::from_slice(bytes).ok()? {
            Event::Reaction {
                emoji,
                x,
                y,
                sender_name,
                color,
            } if x.is_finite() && y.is_finite() => Some(BoardEffect::Reaction {
                emoji,
                x,
                y,
                sender_name,
                color,
            }),
            Event::Timer {
                remaining_seconds,
                started_by,
                active,
            } => {
                let now = Instant::now();
                if active {
                    self.timer = Some(Countdown {
                        source: started_by,
                        seconds: remaining_seconds,
                        received: now,
                        next: now + Duration::from_secs(1),
                    });
                } else if self
                    .timer
                    .as_ref()
                    .is_some_and(|timer| timer.source == started_by)
                {
                    self.timer = None;
                } else {
                    return None;
                }
                Some(BoardEffect::TimerChanged)
            }
            _ => None,
        }
    }

    pub(crate) fn current_peer(&self, id: u64) -> bool {
        self.peers.get(&id).is_some_and(|r| r.peer.is_some())
    }
    pub(crate) fn overlay(&self, follow: Option<u64>) -> BoardOverlay {
        let mut overlay = BoardOverlay::default();
        let mut votes = BTreeMap::<u64, usize>::new();
        for (&client_id, remote) in &self.peers {
            let Some(peer) = &remote.peer else {
                continue;
            };
            if let Some(vote) = peer
                .following
                .as_ref()
                .and_then(|n| n.parse::<u64>().ok())
                .filter(|id| self.current_peer(*id))
            {
                *votes.entry(vote).or_default() += 1;
            }
            if let Some(p) = peer
                .pointer
                .as_ref()
                .filter(|p| p.x.is_finite() && p.y.is_finite())
            {
                overlay.cursors.push(BoardCursor {
                    client_id,
                    display_name: peer.user.username.clone(),
                    color: peer.user.color.clone(),
                    x: p.x,
                    y: p.y,
                    button: if peer.button == "down" {
                        BoardPointerButton::Down
                    } else {
                        BoardPointerButton::Up
                    },
                    tool: if p.tool == "laser" {
                        BoardPointerTool::Laser
                    } else {
                        BoardPointerTool::Pointer
                    },
                    viewport_bounds: self.bounds(client_id),
                    is_followed: follow == Some(client_id),
                    selected_element_ids: peer
                        .selected_element_ids
                        .iter()
                        .filter(|(_, selected)| **selected)
                        .map(|(id, _)| id.clone())
                        .collect(),
                });
            }
            if !remote.trail.is_empty() {
                overlay.laser_trails.push(BoardLaserTrail {
                    client_id,
                    color: peer.user.color.clone(),
                    points: remote.trail.iter().map(|(_, p)| *p).collect(),
                });
            }
        }
        overlay.presenter = votes
            .into_iter()
            .max_by_key(|(id, count)| (*count, std::cmp::Reverse(*id)))
            .map(|(id, _)| id);
        overlay.timer = self.timer.as_ref().map(|timer| BoardTimer {
            started_by: timer.source.clone(),
            remaining_seconds: timer.seconds.saturating_sub(
                u32::try_from(timer.received.elapsed().as_secs()).unwrap_or(u32::MAX),
            ),
        });
        overlay
    }

    pub(crate) fn bounds(&self, id: u64) -> Option<BoardRect> {
        let [x, y, right, bottom] = self.peers.get(&id)?.peer.as_ref()?.viewport_bounds?;
        let rect = BoardRect {
            x,
            y,
            width: right - x,
            height: bottom - y,
        };
        rect.is_valid().then_some(rect)
    }

    pub(crate) fn deadline(&self) -> Option<Instant> {
        self.peers
            .values()
            .flat_map(|r| {
                r.peer
                    .as_ref()
                    .map(|_| r.seen + PEER_TTL)
                    .into_iter()
                    .chain(r.trail.front().map(|(at, _)| *at + TRAIL_TTL))
            })
            .chain(
                self.timer
                    .as_ref()
                    .map(|timer| timer.next.min(timer.received + TIMER_TTL)),
            )
            .chain(
                self.sent
                    .filter(|_| self.dirty)
                    .map(|sent| sent + PUBLISH_INTERVAL),
            )
            .min()
    }

    pub(crate) fn tick(&mut self) -> (bool, bool) {
        let now = Instant::now();
        let mut changed = false;
        for remote in self.peers.values_mut() {
            if remote.peer.is_some() && remote.seen + PEER_TTL <= now {
                remote.peer = None;
                changed = true;
            }
            while remote
                .trail
                .front()
                .is_some_and(|(at, _)| *at + TRAIL_TTL <= now)
            {
                remote.trail.pop_front();
                changed = true;
            }
        }
        let expired = self
            .timer
            .as_ref()
            .is_some_and(|timer| timer.received + TIMER_TTL <= now);
        if expired {
            self.timer = None;
            changed = true;
        } else if let Some(timer) = &mut self.timer
            && timer.next <= now
        {
            timer.next = now + Duration::from_secs(1);
            changed = true;
        }
        (changed, expired)
    }

    pub(crate) fn frame(&mut self, renew: bool) -> Option<Vec<u8>> {
        let due = self.sent.is_none_or(|at| at.elapsed() >= PUBLISH_INTERVAL);
        if !(renew || self.dirty && due) {
            return None;
        }
        self.dirty = false;
        self.sent = Some(Instant::now());
        self.clock += 1;
        let pointer=self.pointer.map(|(p,_,tool)|serde_json::json!({"x":p.x,"y":p.y,"tool":if tool==BoardPointerTool::Laser {"laser"} else {"pointer"}}));
        let button = if self
            .pointer
            .is_some_and(|(_, b, _)| b == BoardPointerButton::Down)
        {
            "down"
        } else {
            "up"
        };
        Some(self.encode(self.clock,serde_json::json!({"user":{"username":self.identity.name,"color":self.identity.color},"viewportBounds":self.viewport.map(|r|[r.x,r.y,r.x+r.width,r.y+r.height]),
            "pointer":pointer,"button":button,"selectedElementIds":self.selection,"following":self.following.map(|id|id.to_string())}).to_string()))
    }

    pub(crate) fn leave(&self) -> Option<Vec<u8>> {
        self.sent
            .map(|_| self.encode(self.clock + 1, "null".into()))
    }
    fn encode(&self, clock: u32, json: String) -> Vec<u8> {
        wire::awareness(AwarenessUpdate {
            clients: [(
                self.client,
                AwarenessUpdateEntry {
                    clock,
                    json: json.into(),
                },
            )]
            .into(),
        })
    }
}
