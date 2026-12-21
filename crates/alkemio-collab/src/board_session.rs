// SPDX-License-Identifier: EUPL-1.2

use std::collections::{BTreeMap, VecDeque};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use alkemio_auth::TokenProvider;
use alkemio_domain::{
    BoardCamera, BoardCameraRequest, BoardCommand, BoardDrawItem, BoardEffect, BoardFrame,
    BoardMinimap, BoardOverlay, BoardPoint, BoardPointerButton, BoardPointerPhase,
    BoardPointerSample, BoardPointerTool, BoardRect, BoardSearchHit, BoardTool, CollabBanner,
    CollabIdentity, CollabPhase, CollabSaveState, CollabStatus, DocumentId, DocumentIntent,
    DomainError, DomainResult,
};
use serde_json::{Value, json};
use tokio::sync::{Notify, oneshot, watch};
use tokio::time::Instant;
use url::Url;
use yrs::{ReadTxn, Transact, Update, sync::SyncMessage, updates::decoder::Decode};

use crate::{
    JournalStore, REMOTE,
    board::{Board, editor::Editor, presence::Presence, scene::Scene},
    net::{self, Connection, ConnectionState, Incoming, Outgoing, SessionEnd, Transport},
    protocol,
    session::{
        Barrier, SAVE_DEBOUNCE, append_pending, capture_updates, connection_from_journal,
        drain_identity, record_blocked, send_pending,
    },
    wire::{self, Frame},
};

// The web timer broadcasts its current state once per second, including zero.
const TIMER_TICK: Duration = Duration::from_secs(1);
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
    intent: DocumentIntent,
    admitted: Option<bool>,
    read_reason: Option<CollabBanner>,
    cached_writable: bool,
    was_editable: bool,
    pending: VecDeque<(u64, Vec<u8>)>,
    volatile: Option<Vec<u8>>,
    sent: Option<u64>,
    due: Option<Instant>,
    barrier: Option<Barrier>,
    waiters: Vec<(u64, oneshot::Sender<DomainResult<()>>)>,
    save: CollabSaveState,
    restored_through: Option<u64>,
    restored_until: Option<Instant>,
    events: VecDeque<Value>,
    timer: Option<Timer>,
    checkpoint: Option<Instant>,
    views: BTreeMap<u64, Cursor>,
    next_view: u64,
}
struct Timer {
    until: Instant,
    next: Instant,
}

#[derive(Default)]
struct Cursor {
    rev: Option<u64>,
    overlay: Option<BoardOverlay>,
    followed: Option<u64>,
    last_fit: Option<BoardRect>,
    camera: Option<BoardCameraRequest>,
    viewport: Option<BoardRect>,
    effects: VecDeque<(Instant, BoardEffect)>,
    editor: Editor,
    previews: Vec<BoardDrawItem>,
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
        Self::open_mode(id, intent, origin, tokens, store, Some(identity), cancel)
    }

    pub fn open_background(
        id: DocumentId,
        origin: &Url,
        tokens: Arc<dyn TokenProvider>,
        store: Arc<dyn JournalStore>,
        cancel: watch::Receiver<bool>,
    ) -> DomainResult<Self> {
        Self::open_mode(
            id,
            DocumentIntent::Edit,
            origin,
            tokens,
            store,
            None,
            cancel,
        )
    }

    fn open_mode(
        id: DocumentId,
        intent: DocumentIntent,
        origin: &Url,
        tokens: Arc<dyn TokenProvider>,
        store: Arc<dyn JournalStore>,
        identity: Option<CollabIdentity>,
        cancel: watch::Receiver<bool>,
    ) -> DomainResult<Self> {
        let connection = connection_from_journal(&*store, id, intent, identity.is_none())?;
        let identity = identity.unwrap_or_else(drain_identity);
        let endpoint = net::endpoint(origin, id, "whiteboard", intent)?;
        let board = Board::default();
        let stored = store.load(id)?;
        if let Some(snapshot) = stored.snapshot {
            board.apply(&snapshot)?;
        }
        let pending: VecDeque<_> = stored.journal.into();
        let restored_through = pending.back().map(|(seq, _)| *seq);
        for (_, update) in &pending {
            board.apply(update)?;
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
                connection,
                board,
                scene,
                presence,
                users: 0,
                intent,
                admitted: None,
                read_reason: None,
                cached_writable: stored.writable,
                was_editable: stored.writable && intent == DocumentIntent::Edit,
                pending,
                volatile: None,
                sent: None,
                due: None,
                barrier: None,
                waiters: Vec::new(),
                save: if restored_through.is_some() {
                    CollabSaveState::Saving
                } else {
                    CollabSaveState::Unconfirmed
                },
                restored_through,
                restored_until: None,
                events: VecDeque::new(),
                timer: None,
                checkpoint: None,
                views: BTreeMap::new(),
                next_view: 0,
            }),
        });
        tokio::spawn(net::run(shared.clone(), endpoint, tokens, cancel));
        Ok(Self(shared))
    }

    pub fn release_background(&self) -> bool {
        self.0.release_background()
    }

    pub fn attach(&self) -> Option<BoardViewer> {
        self.attach_with_identity(None)
    }

    pub fn attach_with_identity(&self, identity: Option<CollabIdentity>) -> Option<BoardViewer> {
        let mut state = self.0.lock();
        if state.connection.phase == CollabPhase::Closed {
            return None;
        }
        state.connection.closing = false;
        if state.connection.background
            && let Some(identity) = identity
        {
            state.presence.set_identity(identity);
        }
        state.connection.background = false;
        if state.connection.phase == CollabPhase::Draining {
            state.connection.phase = CollabPhase::Live;
        }
        let id = state.next_view;
        state.next_view += 1;
        state.views.insert(id, Cursor::default());
        self.0.notify.notify_one();
        Some(BoardViewer {
            shared: self.0.clone(),
            id,
        })
    }

    pub fn has_windows(&self) -> bool {
        !self.0.lock().views.is_empty()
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
            let editable = state.intent == DocumentIntent::Edit;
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
            if editable {
                view.editor
                    .overlay(&state.board, &state.scene, &mut overlay);
                frame.ui = Some(view.editor.ui(&state.board));
                frame.text_edit = view.editor.text_edit().cloned();
                let previews = view.editor.preview();
                let lifted: std::collections::BTreeSet<_> =
                    previews.iter().map(|item| item.id.as_str()).collect();
                frame
                    .upserts
                    .retain(|item| !lifted.contains(item.id.as_str()));
                frame.removes.retain(|id| !lifted.contains(id.as_str()));
                if frame.full || previews != view.previews {
                    for old in &view.previews {
                        if lifted.contains(old.id.as_str()) {
                            continue;
                        }
                        if let Some(base) = state.scene.draw_item(&old.id) {
                            if !frame.upserts.iter().any(|item| item.id == old.id) {
                                frame.upserts.push(base.clone());
                            }
                        } else if !frame.full && !frame.removes.contains(&old.id) {
                            frame.removes.push(old.id.clone());
                        }
                    }
                    frame.upserts.extend_from_slice(previews);
                    if previews
                        .iter()
                        .map(|item| &item.id)
                        .ne(view.previews.iter().map(|item| &item.id))
                    {
                        frame.order = Some(state.scene.order().to_vec());
                    }
                    view.previews = previews.to_vec();
                }
                if let Some(order) = frame.order.as_mut() {
                    order.retain(|id| !lifted.contains(id.as_str()));
                    order.extend(previews.iter().map(|item| item.id.clone()));
                }
            }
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
            state.views.get_mut(&self.id).unwrap().viewport = Some(rect);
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

    pub fn pointer_batch(
        &self,
        samples: &[BoardPointerSample],
        camera: BoardCamera,
    ) -> DomainResult<()> {
        if samples
            .iter()
            .any(|sample| !sample.predicted && sample.phase == BoardPointerPhase::Cancel)
        {
            let handled = self.with(|state| {
                if state.editable()
                    && !samples
                        .iter()
                        .all(|sample| sample.predicted || sample.phase == BoardPointerPhase::Cancel)
                {
                    return Ok(false);
                }
                state
                    .views
                    .get_mut(&self.id)
                    .unwrap()
                    .editor
                    .clear_gesture();
                state.presence.pointer(None);
                self.shared.signal();
                self.shared.notify.notify_one();
                Ok(true)
            })?;
            if handled {
                return Ok(());
            }
        }
        let commit = samples
            .iter()
            .any(|sample| !sample.predicted && sample.phase == BoardPointerPhase::Up);
        self.mutate(commit, |state, editor, now| {
            state.was_editable = true;
            let result =
                editor.pointer_batch(&mut state.board, &mut state.scene, samples, camera, now);
            if let Some(origin) = editor.take_pan() {
                let view = state.views.get_mut(&self.id).unwrap();
                view.followed = None;
                view.last_fit = None;
                state.presence.follow(None);
                if let Some(viewport) = view.viewport {
                    let rect = BoardRect {
                        x: origin.x,
                        y: origin.y,
                        ..viewport
                    };
                    if rect.is_valid() {
                        view.camera = Some(BoardCameraRequest::FitRect { rect });
                    }
                }
            }
            if result.is_ok()
                && editor.tool() == BoardTool::Laser
                && state.live_writer()
                && let Some(sample) = samples.iter().rev().find(|p| !p.predicted)
            {
                let position = Editor::to_world(*sample, camera)?;
                let pointer = match sample.phase {
                    BoardPointerPhase::Cancel => None,
                    BoardPointerPhase::Down | BoardPointerPhase::Move => {
                        Some((position, BoardPointerButton::Down, BoardPointerTool::Laser))
                    }
                    _ => Some((position, BoardPointerButton::Up, BoardPointerTool::Pointer)),
                };
                state.presence.pointer(pointer);
            }
            result
        })
    }

    pub fn command(&self, command: BoardCommand) -> DomainResult<()> {
        let commit = !matches!(
            command,
            BoardCommand::SetTool { .. }
                | BoardCommand::SetToolLocked { .. }
                | BoardCommand::SelectAll
                | BoardCommand::ClearSelection
                | BoardCommand::ToggleGrid
                | BoardCommand::ToggleSnap
                | BoardCommand::CancelTextEdit
        );
        self.mutate(commit, |state, editor, now| {
            editor.command(&mut state.board, &mut state.scene, command, now)
        })
    }

    fn mutate(
        &self,
        commit: bool,
        change: impl FnOnce(&mut State, &mut Editor, u64) -> DomainResult<()>,
    ) -> DomainResult<()> {
        self.with(|state| {
            if !state.editable() {
                return Err(DomainError::Forbidden(
                    "this whiteboard session cannot be edited".into(),
                ));
            }
            // The next durable action can reference remote structs, so store its
            // causal prefix before appending that action's update.
            if commit && state.checkpoint.is_some() {
                self.shared.checkpoint(state, None)?;
            }
            let mut editor = std::mem::take(&mut state.views.get_mut(&self.id).unwrap().editor);
            let doc = state.board.doc.clone();
            let now = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis() as u64;
            let result = capture_updates(&doc, || change(state, &mut editor, now));
            state.presence.selection(editor.selection());
            state.views.get_mut(&self.id).unwrap().editor = editor;
            let (result, update) = result?;
            if let Some(update) = update {
                state.volatile = Some(update);
            }
            let stored = self.shared.journal(state);
            state.clear_disabled_gestures();
            self.shared.signal();
            self.shared.notify.notify_one();
            stored?;
            result
        })
    }

    /// Confirm the journal prefix visible to this caller through a correlated
    /// server durability reply. Edits arriving later have their own barrier.
    pub async fn persist(&self) -> DomainResult<()> {
        let confirmation = self.with(|state| {
            if state.connection.phase != CollabPhase::Live {
                return Err(state.connection.end_error.clone().unwrap_or_else(|| {
                    DomainError::Unavailable(
                        "connect the whiteboard before confirming its save".into(),
                    )
                }));
            }
            if !state.has_edits() {
                return Ok(None);
            }
            state.require_live_writer()?;
            self.shared.journal(state)?;
            let Some((through, _)) = state.pending.back() else {
                return Ok(None);
            };
            let (send, receive) = oneshot::channel();
            state.waiters.push((*through, send));
            self.shared.notify.notify_one();
            Ok(Some(receive))
        })?;
        match confirmation {
            Some(reply) => reply.await.map_err(|_| {
                DomainError::Unavailable("whiteboard connection ended before confirmation".into())
            })?,
            None => Ok(()),
        }
    }

    pub fn export_excalidraw_scene(&self) -> DomainResult<(String, Scene)> {
        self.with(|state| Ok((state.board.export_excalidraw_json()?, state.scene.clone())))
    }

    pub fn image_locator(&self, file_id: &str) -> DomainResult<Option<String>> {
        self.with(|state| {
            Ok(state
                .board
                .files()
                .get(file_id)
                .and_then(Value::as_str)
                .map(str::to_owned))
        })
    }

    pub fn send_reaction(&self, emoji: String, x: f64, y: f64) -> DomainResult<()> {
        if emoji.is_empty() || !x.is_finite() || !y.is_finite() {
            return Err(protocol("invalid whiteboard reaction"));
        }
        self.with(|state|{
            state.require_live_writer()?;
            let identity=state.presence.identity();
            let reaction=json!({"type":"EMOJI_REACTION","payload":{"emoji":emoji,"x":x,"y":y,"senderName":identity.name,"color":identity.color}});
            self.shared.event(state,reaction);
            self.shared.notify.notify_one();
            Ok(())
        })
    }

    pub fn start_timer(&self, duration_secs: u32) -> DomainResult<()> {
        self.with(|state| {
            state.require_live_writer()?;
            let now = Instant::now();
            let until = now + Duration::from_secs(duration_secs.into());
            state.timer = (duration_secs > 0).then_some(Timer {
                until,
                next: now + TIMER_TICK,
            });
            self.shared
                .event(state, Shared::timer(state, duration_secs, true));
            self.shared.notify.notify_one();
            Ok(())
        })
    }

    pub fn cancel_timer(&self) -> DomainResult<()> {
        self.with(|state| {
            state.require_live_writer()?;
            state.timer = None;
            self.shared.event(state, Shared::timer(state, 0, false));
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

    pub fn minimap(&self) -> DomainResult<BoardMinimap> {
        self.with(|state| {
            let view = &state.views[&self.id];
            Ok(state.scene.minimap(view.viewport, view.editor.selection()))
        })
    }

    pub fn find_text(&self, query: &str) -> DomainResult<Vec<BoardSearchHit>> {
        self.with(|state| Ok(state.scene.find_text(query)))
    }

    pub fn fit_element(&self, id: &str) -> DomainResult<()> {
        self.with(|state| {
            let rect = state
                .scene
                .element_bounds(id)
                .ok_or_else(|| DomainError::NotFound("whiteboard element not found".into()))?;
            self.fit_bounds(state, Some(rect));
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
            self.fit_bounds(state, bounds);
            Ok(())
        })
    }

    fn fit_bounds(&self, state: &mut State, bounds: Option<BoardRect>) {
        let view = state.views.get_mut(&self.id).unwrap();
        view.followed = None;
        view.last_fit = None;
        view.camera = bounds.map(|rect| BoardCameraRequest::FitRect { rect });
        state.presence.follow(None);
        self.shared.signal();
        self.shared.notify.notify_one();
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
            if state.connection.phase == CollabPhase::Ended
                && state
                    .connection
                    .banner
                    .is_some_and(|banner| banner != CollabBanner::Unavailable)
            {
                return Err(DomainError::Unavailable(
                    "reload the saved whiteboard to recover this session".into(),
                ));
            }
            self.shared.journal(state)?;
            if state.connection.phase == CollabPhase::Ended {
                self.shared.store.set_blocked(self.shared.id, None)?;
            }
            state.connection.retry += 1;
            state.connection.phase = CollabPhase::Connecting;
            state.connection.banner = None;
            state.connection.end_error = None;
            self.shared.notify.notify_one();
            self.shared.signal();
            Ok(())
        })
    }

    /// Forget the local journal and cached snapshot and leave the room.
    /// The window can be closed or explicitly reloaded afterwards.
    pub fn discard_local_edits(&self) -> DomainResult<()> {
        self.reset_local(false)
    }

    /// Drop the local recovery copy and connect with an empty state vector.
    pub fn reload_saved(&self) -> DomainResult<()> {
        self.reset_local(true)
    }

    fn reset_local(&self, reconnect: bool) -> DomainResult<()> {
        self.with(|state| {
            if state.intent == DocumentIntent::View && (!reconnect || state.has_edits()) {
                return Err(DomainError::Forbidden(
                    "open the whiteboard for editing to recover local changes".into(),
                ));
            }
            // The snapshot may already contain journaled edits. Clear both
            // under the store's transaction before the next handshake.
            self.shared.store.discard(self.shared.id)?;
            state.disconnected();
            state.board = Board::default();
            state.scene.refresh(&state.board);
            state.presence = Presence::new(
                state.board.doc.client_id(),
                state.presence.identity().clone(),
            );
            state.pending.clear();
            state.volatile = None;
            state.restored_through = None;
            state.restored_until = None;
            state.checkpoint = None;
            state.cached_writable = false;
            state.save = CollabSaveState::Unconfirmed;
            for view in state.views.values_mut() {
                let viewport = view.viewport;
                *view = Cursor {
                    viewport,
                    ..Cursor::default()
                };
            }
            state.connection.banner = None;
            state.connection.end_error = None;
            state.connection.phase = if reconnect {
                CollabPhase::Connecting
            } else {
                CollabPhase::Ended
            };
            state.connection.retry += 1;
            self.shared.notify.notify_one();
            self.shared.signal();
            Ok(())
        })
    }

    pub fn close(&self) -> DomainResult<()> {
        let mut state = self.shared.lock();
        if !state.views.contains_key(&self.id) {
            return Ok(());
        }
        if state.connection.phase != CollabPhase::Closed && state.views.len() == 1 {
            self.shared.journal(&mut state)?;
            if state.checkpoint.is_some() {
                self.shared.checkpoint(&mut state, None)?;
            }
            state.connection.closing = true;
            self.shared.notify.notify_one();
        }
        state.views.remove(&self.id);
        Ok(())
    }
}
impl Drop for BoardViewer {
    fn drop(&mut self) {
        if self.close().is_err() {
            let mut state = self.shared.lock();
            state.views.remove(&self.id);
            if state.views.is_empty() {
                state.connection.closing = true;
                self.shared.notify.notify_one();
            }
        }
    }
}

impl State {
    fn has_edits(&self) -> bool {
        self.volatile.is_some() || !self.pending.is_empty()
    }
    fn live_writer(&self) -> bool {
        self.intent == DocumentIntent::Edit
            && self.admitted == Some(true)
            && self.connection.phase == CollabPhase::Live
            && !self.connection.closing
    }
    fn require_live_writer(&self) -> DomainResult<()> {
        if self.live_writer() {
            Ok(())
        } else {
            Err(DomainError::Forbidden(
                "this whiteboard session cannot send events".into(),
            ))
        }
    }
    fn editable(&self) -> bool {
        self.intent == DocumentIntent::Edit
            && !self.connection.closing
            && self.volatile.is_none()
            && self.connection.banner != Some(CollabBanner::RoomFull)
            && match self.connection.phase {
                CollabPhase::Live => self.admitted == Some(true),
                CollabPhase::Connecting
                | CollabPhase::Loading
                | CollabPhase::Offline
                | CollabPhase::Reconnecting => self.cached_writable,
                _ => false,
            }
    }
    fn clear_disabled_gestures(&mut self) {
        let editable = self.editable();
        if self.was_editable && !editable {
            for view in self.views.values_mut() {
                view.editor.clear_gesture();
            }
            self.presence.pointer(None);
        }
        self.was_editable = editable;
    }

    fn status(&self) -> CollabStatus {
        CollabStatus {
            phase: self.connection.phase,
            save: if self.intent == DocumentIntent::View {
                CollabSaveState::Unconfirmed
            } else {
                self.save
            },
            banner: self.connection.banner.or(self.read_reason),
            editable: self.editable(),
            view_only: self.intent == DocumentIntent::View
                || self.admitted == Some(false)
                || matches!(
                    self.connection.phase,
                    CollabPhase::Offline | CollabPhase::Reconnecting
                ) && !self.cached_writable,
            has_unsaved_edits: self.intent == DocumentIntent::Edit && self.has_edits(),
            users: self.users,
        }
    }
    fn reject_waiters(&mut self, fallback: DomainError) {
        let error = self.connection.end_error.as_ref().unwrap_or(&fallback);
        for (_, reply) in self.waiters.drain(..) {
            let _ = reply.send(Err(error.clone()));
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
        self.admitted = None;
        self.read_reason = None;
        self.sent = None;
        self.due = None;
        self.barrier = None;
        self.reject_waiters(DomainError::Network(
            "connection lost before confirming the whiteboard save".into(),
        ));
        self.events.clear();
        self.timer = None;
        self.presence.disconnect();
        self.users = 0;
    }
    fn next_deadline(&self) -> impl Iterator<Item = Instant> {
        self.presence
            .deadline()
            .filter(|_| {
                matches!(
                    self.connection.phase,
                    CollabPhase::Live | CollabPhase::Draining
                )
            })
            .into_iter()
            .chain(self.checkpoint.filter(|_| self.admitted.is_some()))
            .chain(self.due.filter(|_| {
                self.barrier.is_none()
                    && self.admitted == Some(true)
                    && matches!(
                        self.connection.phase,
                        CollabPhase::Live | CollabPhase::Draining
                    )
            }))
            .chain(self.barrier.as_ref().map(|b| b.deadline))
            .chain(self.timer.as_ref().map(|t| t.next))
            .chain(self.restored_until)
    }
    fn leave(&self) -> Vec<Vec<u8>> {
        if self.connection.background {
            Vec::new()
        } else {
            self.presence.leave().into_iter().collect()
        }
    }
}

impl Shared {
    fn event(&self, state: &mut State, event: Value) {
        if let Some(effect) = state.presence.ephemeral(event.to_string().as_bytes()) {
            state.effect(effect);
            self.signal();
        }
        state.events.push_back(event);
    }
    fn timer(state: &State, seconds: u32, active: bool) -> Value {
        json!({"type":"COUNTDOWN_TIMER","payload":{"remainingSeconds":seconds,"startedBy":state.presence.identity().name,"active":active}})
    }
    fn journal(&self, state: &mut State) -> DomainResult<()> {
        match append_pending(
            &*self.store,
            self.id,
            &mut state.volatile,
            &mut state.pending,
        ) {
            Ok(true) => {
                state.due = Some(Instant::now() + SAVE_DEBOUNCE);
                state.save = CollabSaveState::Saving;
            }
            Ok(false) => {}
            Err(error) => {
                state.save = CollabSaveState::Delayed;
                return Err(error);
            }
        }
        Ok(())
    }
    fn checkpoint(&self, state: &mut State, through: Option<u64>) -> DomainResult<()> {
        if state.volatile.is_some() {
            return Err(DomainError::Storage(
                "whiteboard has a local edit that has not been journaled".into(),
            ));
        }
        self.store.checkpoint(
            self.id,
            &state.board.encode(),
            state.cached_writable,
            through,
        )?;
        state.checkpoint = None;
        Ok(())
    }
    fn persisted(&self, state: &mut State, through: Option<u64>) -> DomainResult<()> {
        self.checkpoint(state, through)?;
        if let Some(seq) = through {
            state.pending.retain(|(n, _)| *n > seq);
            if state.restored_through.is_some_and(|n| n <= seq) {
                state.restored_through = None;
                state.connection.banner = Some(CollabBanner::JournalRestored);
                state.restored_until = Some(Instant::now() + Duration::from_secs(6));
            }
        }
        let waiting = std::mem::take(&mut state.waiters);
        for (target, reply) in waiting {
            if through.is_some_and(|seq| target <= seq) {
                let _ = reply.send(Ok(()));
            } else if !reply.is_closed() {
                state.waiters.push((target, reply));
            }
        }
        state.save = if state.has_edits() {
            CollabSaveState::Saving
        } else {
            CollabSaveState::Saved
        };
        if state.has_edits() {
            state
                .due
                .get_or_insert_with(|| Instant::now() + SAVE_DEBOUNCE);
        }
        self.signal();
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
                .get_or_insert_with(|| Instant::now() + SAVE_DEBOUNCE);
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
    fn state_changed(&self, state: &mut State) {
        state.clear_disabled_gestures();
    }
    fn ended(&self, state: &mut State, end: &SessionEnd) -> bool {
        state.reject_waiters(end.error.clone());
        record_blocked(&*self.store, self.id, !state.pending.is_empty(), end.banner)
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
                let write = msg.mode == "write" && state.intent == DocumentIntent::Edit;
                state.admitted = Some(write);
                state.connection.phase = CollabPhase::Loading;
                state.connection.banner = None;
                if state.intent == DocumentIntent::Edit && state.cached_writable != write {
                    state.cached_writable = write;
                    self.journal(state)?;
                    self.checkpoint(state, None)?;
                }
                if !write && state.intent == DocumentIntent::Edit {
                    state.read_reason = Some(if msg.reason == "multi-user-not-allowed" {
                        CollabBanner::SingleEditor
                    } else {
                        CollabBanner::NoEditPermission
                    });
                }
                self.signal();
                Ok(Incoming::Send(wire::sync(SyncMessage::SyncStep1(
                    state.board.doc.transact().state_vector(),
                ))))
            }
            Frame::Sync(_) if state.admitted.is_none() => {
                Err(protocol("whiteboard sync before admission"))
            }
            Frame::Sync(SyncMessage::SyncStep1(vector)) => {
                if state.admitted != Some(true)
                    || state.volatile.is_some()
                    || state.connection.background && !state.has_edits()
                {
                    return Ok(Incoming::Send(wire::EMPTY_SYNC_STEP_2.to_vec()));
                }
                let update = state
                    .board
                    .doc
                    .transact()
                    .encode_state_as_update_v1(&vector);
                state.sent = state.pending.back().map(|(n, _)| *n);
                Ok(Incoming::Send(wire::sync(SyncMessage::SyncStep2(update))))
            }
            Frame::Sync(SyncMessage::SyncStep2(bytes)) => {
                self.apply(state, &bytes)?;
                if state.connection.phase == CollabPhase::Loading {
                    if state.intent == DocumentIntent::Edit
                        && state.admitted == Some(false)
                        && state.has_edits()
                    {
                        if state.connection.background
                            && state.read_reason == Some(CollabBanner::SingleEditor)
                        {
                            return Ok(Incoming::Reconnect);
                        }
                        return Ok(Incoming::End(SessionEnd {
                            banner: CollabBanner::AccessChangedWithLocalEdits,
                            error: DomainError::Forbidden(
                                "editing this document is no longer allowed".into(),
                            ),
                        }));
                    }
                    state.connection.phase = CollabPhase::Live;
                    if state.admitted == Some(true)
                        && (state.has_edits()
                            || state.save == CollabSaveState::Unconfirmed
                                && !state.connection.background)
                    {
                        state.due = Some(Instant::now());
                    }
                    self.signal();
                }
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
                "saved" => Ok(Incoming::Continue),
                "save-error" if state.has_edits() => {
                    state.save = CollabSaveState::Delayed;
                    self.signal();
                    Ok(Incoming::Continue)
                }
                "persisted" | "persist-failed"
                    if state
                        .barrier
                        .as_ref()
                        .is_some_and(|b| b.id == msg.request_id) =>
                {
                    if msg.kind == "persisted" {
                        if state.connection.end_error.is_none() {
                            let barrier =
                                state.barrier.take().expect("correlated durability reply");
                            self.persisted(state, barrier.through)?;
                        }
                        return Ok(Incoming::Continue);
                    }
                    state.save = CollabSaveState::Delayed;
                    self.signal();
                    // server-go fails outstanding barriers before sending the
                    // authoritative session-end on the same connection. Keep
                    // the existing barrier deadline while waiting for its code.
                    if matches!(
                        msg.error.as_str(),
                        "the update this request covered was rejected"
                            | "the room ended before the document could be persisted"
                    ) {
                        state.connection.end_error = Some(protocol(msg.error));
                        return Ok(Incoming::Continue);
                    }
                    state.barrier = None;
                    let failure = if msg.error == "this session is read-only" {
                        DomainError::Forbidden(msg.error)
                    } else {
                        DomainError::Unavailable(
                            "the collaboration service could not confirm the whiteboard save"
                                .into(),
                        )
                    };
                    state.reject_waiters(failure);
                    if state.connection.closing {
                        return Ok(Incoming::Finish);
                    }
                    // Re-establish the causal state before another barrier.
                    Ok(Incoming::Reconnect)
                }
                "session-end" if msg.disposition == "transient" => {
                    state.connection.end_error = None;
                    Ok(Incoming::Reconnect)
                }
                "session-end" => Ok(Incoming::End(SessionEnd::from_code(&msg.code))),
                "update-rejected" => Ok(Incoming::Refused),
                _ => Ok(Incoming::Continue),
            },
            _ => Ok(Incoming::Continue),
        }
    }

    fn outgoing(&self, state: &mut State, renew: bool) -> DomainResult<Outgoing> {
        let now = Instant::now();
        if state.restored_until.is_some_and(|t| t <= now) {
            state.restored_until = None;
            if state.connection.banner == Some(CollabBanner::JournalRestored) {
                state.connection.banner = None;
                self.signal();
            }
        }
        let connected = matches!(
            state.connection.phase,
            CollabPhase::Live | CollabPhase::Draining
        );
        if !connected {
            return Ok(Outgoing {
                frames: vec![],
                close: state.connection.closing,
            });
        }
        let write = state.intent == DocumentIntent::Edit && state.admitted == Some(true);
        if state.connection.closing && write {
            state.connection.phase = CollabPhase::Draining;
        }
        let mut frames = Vec::new();
        if state.barrier.as_ref().is_some_and(|b| b.deadline <= now) {
            state.barrier = None;
            state.save = CollabSaveState::Delayed;
            state.reject_waiters(DomainError::Network(
                "no durability reply from the collaboration service".into(),
            ));
            self.signal();
            if state.connection.closing {
                return Ok(Outgoing {
                    frames: state.leave(),
                    close: true,
                });
            }
            return Err(DomainError::Network(
                "collaboration durability reply timed out".into(),
            ));
        }
        if write {
            self.journal(state)?;
            send_pending(&state.pending, &mut state.sent, &mut frames)?;
            state.waiters.retain(|(_, reply)| !reply.is_closed());
            if state.barrier.is_none()
                && (!state.waiters.is_empty()
                    || state.due.is_some_and(|t| t <= now)
                    || state.connection.closing && state.has_edits())
            {
                state.barrier = Some(Barrier::request(state.sent, &mut frames));
                state.due = None;
            }
            if state.timer.as_ref().is_some_and(|t| t.next <= now) {
                let timer = state.timer.as_mut().expect("active timer");
                let rest = timer.until.saturating_duration_since(now);
                // Ceil to the remaining second to avoid dropping a second on jitter.
                let seconds = rest.as_secs() as u32 + u32::from(rest.subsec_nanos() != 0);
                if seconds == 0 {
                    state.timer = None;
                } else {
                    timer.next = now + TIMER_TICK;
                }
                self.event(state, Self::timer(state, seconds, true));
            }
            if state.connection.closing && state.timer.take().is_some() {
                self.event(state, Self::timer(state, 0, false));
            }
            frames.extend(state.events.drain(..).map(|event| wire::ephemeral(&event)));
        }
        let close = state.connection.closing
            && (!write || !state.has_edits() && state.barrier.is_none())
            || state.connection.background && !state.has_edits() && state.barrier.is_none();
        if state.checkpoint.is_some_and(|at| close || at <= now) {
            self.checkpoint(state, None)?;
        }
        if close {
            frames.extend(state.leave());
        } else {
            let (changed, expired) = state.presence.tick();
            if expired {
                state.effect(BoardEffect::TimerChanged);
            }
            if changed {
                self.signal();
            }
            if !state.connection.background {
                frames.extend(state.presence.frame(renew));
            }
        }
        Ok(Outgoing { frames, close })
    }
}
