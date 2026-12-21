// SPDX-License-Identifier: EUPL-1.2

use std::collections::{BTreeMap, VecDeque};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use alkemio_auth::TokenProvider;
use alkemio_domain::{
    BoardCameraRequest, BoardEffect, BoardFrame, BoardOverlay, BoardPoint, BoardPointerButton,
    BoardPointerTool, BoardRect, CollabBanner, CollabIdentity, CollabPhase, CollabSaveState,
    CollabStatus, DocumentId, DocumentIntent, DomainError, DomainResult,
};
use tokio::sync::{Notify, watch};
use tokio::time::Instant;
use url::Url;
use yrs::{ReadTxn, Transact, Update, sync::SyncMessage, updates::decoder::Decode};

use crate::{
    JournalStore, REMOTE,
    board::{Board, presence::Presence, scene::Scene},
    net::{self, Connection, ConnectionState, Incoming, Outgoing, Transport},
    protocol,
    wire::{self, Frame},
};

// Snapshot the last integrated remote state over the existing collaboration
// save interval. Presence and effects never mark this checkpoint dirty.
const CHECKPOINT_INTERVAL: Duration = Duration::from_secs(2);
const REACTION_LIFETIME: Duration = Duration::from_millis(1800);

pub struct BoardSession(Arc<Shared>);
pub struct BoardViewer {
    shared: Arc<Shared>,
    id: u64,
}

struct Shared {
    notify: Notify,
    changed: watch::Sender<u64>,
    state: Mutex<State>,
    store: Arc<dyn JournalStore>,
    id: DocumentId,
}
struct State {
    connection: Connection,
    board: Board,
    scene: Scene,
    presence: Presence,
    users: u32,
    admitted: bool,
    checkpoint: Option<Instant>,
    views: BTreeMap<u64, Cursor>,
    next_view: u64,
}
#[derive(Default)]
struct Cursor {
    rev: Option<u64>,
    overlay: Option<BoardOverlay>,
    followed: Option<u64>,
    last_fit: Option<BoardRect>,
    camera: Option<BoardCameraRequest>,
    effects: VecDeque<(Instant, BoardEffect)>,
}

impl BoardSession {
    pub fn open(
        id: DocumentId,
        intent: DocumentIntent,
        origin: &Url,
        tokens: Arc<dyn TokenProvider>,
        store: Arc<dyn JournalStore>,
        identity: CollabIdentity,
        cancel: watch::Receiver<bool>,
    ) -> DomainResult<Self> {
        if intent != DocumentIntent::View {
            return Err(DomainError::Forbidden("whiteboards are view-only".into()));
        }
        let endpoint = net::endpoint(origin, id, "whiteboard")?;
        let board = Board::default();
        let stored = store.load(id)?;
        if let Some(snapshot) = stored.snapshot {
            board.apply(&snapshot)?;
        }
        let presence = Presence::new(board.doc.client_id(), identity);
        let mut scene = Scene::default();
        scene.refresh(&board);
        let shared = Arc::new(Shared {
            notify: Notify::new(),
            changed: watch::channel(0).0,
            store,
            id,
            state: Mutex::new(State {
                connection: Connection::default(),
                board,
                scene,
                presence,
                users: 0,
                admitted: false,
                checkpoint: None,
                views: BTreeMap::new(),
                next_view: 0,
            }),
        });
        tokio::spawn(net::run(shared.clone(), endpoint, tokens, cancel));
        Ok(Self(shared))
    }

    pub fn attach(&self) -> Option<BoardViewer> {
        let mut state = self.0.lock();
        if state.connection.phase == CollabPhase::Closed {
            return None;
        }
        state.connection.closing = false;
        let id = state.next_view;
        state.next_view += 1;
        state.views.insert(id, Cursor::default());
        self.0.notify.notify_one();
        Some(BoardViewer {
            shared: self.0.clone(),
            id,
        })
    }

    pub fn subscribe(&self) -> watch::Receiver<u64> {
        self.0.changed.subscribe()
    }
    pub fn status(&self) -> CollabStatus {
        self.0.lock().status()
    }
}

impl Drop for BoardSession {
    fn drop(&mut self) {
        let mut state = self.0.lock();
        if state.views.is_empty() {
            state.connection.closing = true;
            self.0.notify.notify_one();
        }
    }
}

fn closed() -> DomainError {
    DomainError::Unavailable("the whiteboard window is closed".into())
}

impl BoardViewer {
    fn with<R>(&self, f: impl FnOnce(&mut State) -> DomainResult<R>) -> DomainResult<R> {
        let mut state = self.shared.lock();
        if state.connection.phase == CollabPhase::Closed || !state.views.contains_key(&self.id) {
            return Err(closed());
        }
        f(&mut state)
    }

    pub fn status(&self) -> DomainResult<CollabStatus> {
        self.with(|state| Ok(state.status()))
    }

    pub fn take_frame(&self, since_rev: Option<u64>) -> DomainResult<BoardFrame> {
        self.with(|state| {
            let view = state.views.get_mut(&self.id).unwrap();
            // A caller can replay from its acknowledged cursor or ask for a
            // full frame. A revision from another window cannot consume ours.
            let since = since_rev.filter(|rev| Some(*rev) == view.rev);
            let mut frame = state.scene.take_frame(since);
            view.rev = Some(frame.rev);
            if view
                .followed
                .is_some_and(|id| !state.presence.current_peer(id))
            {
                view.followed = None;
                view.last_fit = None;
            }
            let mut overlay = state.presence.overlay(view.followed);
            overlay.frame_labels = frame.frames.clone();
            if frame.full || view.overlay.as_ref() != Some(&overlay) {
                view.overlay = Some(overlay.clone());
                frame.overlay = Some(overlay);
            }
            let follow = view.followed.and_then(|id| state.presence.bounds(id));
            if follow != view.last_fit {
                view.last_fit = follow;
                view.camera = follow.map(|rect| BoardCameraRequest::FitRect { rect });
            }
            frame.camera_request = view.camera.take();
            frame.effects = view
                .effects
                .drain(..)
                .filter(|(at, e)| {
                    !matches!(e, BoardEffect::Reaction { .. }) || at.elapsed() < REACTION_LIFETIME
                })
                .map(|(_, e)| e)
                .collect();
            Ok(frame)
        })
    }

    pub fn set_viewport(&self, rect: BoardRect) -> DomainResult<()> {
        if !rect.is_valid() {
            return Err(protocol("invalid whiteboard viewport"));
        }
        self.with(|state| {
            state.presence.viewport(rect);
            self.shared.notify.notify_one();
            Ok(())
        })
    }

    pub fn set_pointer(
        &self,
        pointer: Option<BoardPoint>,
        button: BoardPointerButton,
        tool: BoardPointerTool,
    ) -> DomainResult<()> {
        if pointer.is_some_and(|p| !p.x.is_finite() || !p.y.is_finite()) {
            return Err(protocol("invalid whiteboard pointer"));
        }
        self.with(|state| {
            state.presence.pointer(pointer.map(|p| (p, button, tool)));
            self.shared.notify.notify_one();
            Ok(())
        })
    }

    pub fn follow(&self, id: Option<u64>) -> DomainResult<()> {
        self.with(|state| {
            if id.is_some_and(|id| !state.presence.current_peer(id)) {
                return Err(DomainError::NotFound("whiteboard collaborator left".into()));
            }
            let view = state.views.get_mut(&self.id).unwrap();
            view.followed = id;
            view.last_fit = None;
            view.camera = None;
            state.presence.follow(id);
            self.shared.signal();
            self.shared.notify.notify_one();
            Ok(())
        })
    }

    pub fn fit_scene(&self) -> DomainResult<()> {
        self.fit(None)
    }
    pub fn fit_frame(&self, id: &str) -> DomainResult<()> {
        self.fit(Some(id))
    }
    fn fit(&self, id: Option<&str>) -> DomainResult<()> {
        self.with(|state| {
            let bounds = if let Some(id) = id {
                Some(
                    state
                        .scene
                        .frames()
                        .iter()
                        .find(|f| f.id == id)
                        .ok_or_else(|| DomainError::NotFound("whiteboard frame not found".into()))?
                        .rect(),
                )
            } else {
                state.scene.bounds()
            };
            let view = state.views.get_mut(&self.id).unwrap();
            view.followed = None;
            view.last_fit = None;
            view.camera = bounds.map(|rect| BoardCameraRequest::FitRect { rect });
            state.presence.follow(None);
            self.shared.signal();
            self.shared.notify.notify_one();
            Ok(())
        })
    }

    /// Freeze one coherent scene for exports that resolve assets off the socket lock.
    pub fn export_scene(&self) -> DomainResult<Scene> {
        self.with(|state| Ok(state.scene.clone()))
    }

    pub fn export_svg(&self, frame: Option<&str>) -> DomainResult<String> {
        self.with(|state| state.scene.export_svg(frame))
    }
    pub fn export_pdf(&self, frame: Option<&str>) -> DomainResult<Vec<u8>> {
        self.with(|state| state.scene.export_pdf(frame))
    }

    pub fn retry(&self) -> DomainResult<()> {
        self.with(|state| {
            state.connection.retry += 1;
            state.connection.banner = None;
            self.shared.notify.notify_one();
            self.shared.signal();
            Ok(())
        })
    }

    pub fn close(&self) -> DomainResult<()> {
        let mut state = self.shared.lock();
        if state.views.remove(&self.id).is_some() && state.views.is_empty() {
            // Refresh the cache before leaving, including when a reconnect is waiting.
            let result = self.shared.checkpoint(&mut state);
            state.connection.closing = true;
            self.shared.notify.notify_one();
            return result;
        }
        Ok(())
    }
}
impl Drop for BoardViewer {
    fn drop(&mut self) {
        let _ = self.close();
    }
}

impl State {
    fn status(&self) -> CollabStatus {
        CollabStatus {
            phase: self.connection.phase,
            save: CollabSaveState::Unconfirmed,
            banner: self.connection.banner,
            editable: false,
            view_only: true,
            has_unsaved_edits: false,
            users: self.users,
        }
    }
    fn effect(&mut self, effect: BoardEffect) {
        let now = Instant::now();
        for view in self.views.values_mut() {
            view.effects.retain(|(at, e)| match e {
                BoardEffect::Reaction { .. } => now.duration_since(*at) < REACTION_LIFETIME,
                BoardEffect::TimerChanged => effect != BoardEffect::TimerChanged,
            });
            view.effects.push_back((now, effect.clone()));
        }
    }
}

impl ConnectionState for State {
    fn connection(&mut self) -> &mut Connection {
        &mut self.connection
    }
    fn disconnected(&mut self) {
        self.admitted = false;
        self.presence.disconnect();
        self.users = 0;
    }
    fn next_deadline(&self) -> impl Iterator<Item = Instant> {
        self.admitted
            .then(|| self.presence.deadline())
            .flatten()
            .into_iter()
            .chain(self.checkpoint.filter(|_| self.admitted))
    }
    fn leave(&self) -> Vec<Vec<u8>> {
        self.presence.leave().into_iter().collect()
    }
}

impl Shared {
    fn checkpoint(&self, state: &mut State) -> DomainResult<()> {
        if state.checkpoint.is_some() {
            self.store
                .checkpoint(self.id, &state.board.encode(), false, None)?;
            state.checkpoint = None;
        }
        Ok(())
    }

    fn apply(&self, state: &mut State, bytes: &[u8]) -> DomainResult<()> {
        let update = Update::decode_v1(bytes).map_err(protocol)?;
        let changed = {
            let mut tx = state.board.doc.transact_mut_with(REMOTE);
            tx.apply_update(update).map_err(protocol)?;
            tx.commit();
            tx.before_state() != tx.after_state() || !tx.delete_set().is_empty()
        };
        if changed {
            state
                .checkpoint
                .get_or_insert_with(|| Instant::now() + CHECKPOINT_INTERVAL);
            if state.scene.refresh(&state.board) {
                self.signal();
            }
        }
        Ok(())
    }
}

impl Transport for Shared {
    type State = State;
    fn state(&self) -> &Mutex<State> {
        &self.state
    }
    fn notify(&self) -> &Notify {
        &self.notify
    }
    fn changed(&self) -> &watch::Sender<u64> {
        &self.changed
    }
    fn signal_incoming(&self) {}

    fn handle(&self, state: &mut State, frame: Frame) -> DomainResult<Incoming> {
        match frame {
            Frame::Control(msg) if msg.kind == "admission" => {
                if state.connection.phase != CollabPhase::Connecting
                    || !matches!(msg.mode.as_str(), "read" | "write")
                {
                    return Err(protocol("invalid whiteboard admission"));
                }
                state.admitted = true;
                state.connection.phase = CollabPhase::Loading;
                state.connection.banner = None;
                self.signal();
                Ok(Incoming::Send(wire::sync(SyncMessage::SyncStep1(
                    state.board.doc.transact().state_vector(),
                ))))
            }
            Frame::Sync(_) if !state.admitted => Err(protocol("whiteboard sync before admission")),
            Frame::Sync(SyncMessage::SyncStep1(_)) => {
                Ok(Incoming::Send(wire::EMPTY_SYNC_STEP_2.to_vec()))
            }
            Frame::Sync(SyncMessage::SyncStep2(bytes)) => {
                self.apply(state, &bytes)?;
                state.connection.phase = CollabPhase::Live;
                self.signal();
                Ok(Incoming::Continue)
            }
            Frame::Sync(SyncMessage::Update(bytes)) => {
                self.apply(state, &bytes)?;
                Ok(Incoming::Continue)
            }
            Frame::Awareness(update) => {
                if state.presence.receive(update) {
                    self.signal();
                }
                Ok(Incoming::Continue)
            }
            Frame::Ephemeral(bytes) => {
                if let Some(effect) = state.presence.ephemeral(&bytes) {
                    state.effect(effect);
                    self.signal();
                }
                Ok(Incoming::Continue)
            }
            Frame::Heartbeat(id) => Ok(Incoming::Heartbeat(id)),
            Frame::Control(msg) => match msg.kind.as_str() {
                "room-user-change" => {
                    state.users = msg.users;
                    self.signal();
                    Ok(Incoming::Continue)
                }
                "session-end" if msg.disposition == "transient" => Ok(Incoming::Reconnect),
                "session-end" => Ok(Incoming::End(match msg.code.as_str() {
                    "document-deleted" => CollabBanner::DocumentDeleted,
                    "content-refused" => CollabBanner::ContentRefused,
                    "document-size-limit-exceeded" => CollabBanner::SizeLimit,
                    _ => CollabBanner::Unavailable,
                })),
                "update-rejected" => Ok(Incoming::Refused),
                _ => Ok(Incoming::Continue),
            },
            _ => Ok(Incoming::Continue),
        }
    }

    fn outgoing(&self, state: &mut State, renew: bool) -> DomainResult<Outgoing> {
        if state.connection.closing || state.checkpoint.is_some_and(|at| at <= Instant::now()) {
            self.checkpoint(state)?;
        }
        if state.connection.closing {
            return Ok(Outgoing {
                frames: state.leave(),
                close: true,
            });
        }
        let (changed, expired) = state.presence.tick();
        if expired {
            state.effect(BoardEffect::TimerChanged);
        }
        if changed {
            self.signal();
        }
        let frames = if state.connection.phase == CollabPhase::Live {
            state.presence.frame(renew).into_iter().collect()
        } else {
            Vec::new()
        };
        // The only write here is awareness. No Update, non-empty Step2, or
        // durability request can be constructed by a viewer.
        Ok(Outgoing {
            frames,
            close: false,
        })
    }
}
