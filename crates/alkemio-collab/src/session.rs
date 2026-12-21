// SPDX-License-Identifier: EUPL-1.2

use std::collections::VecDeque;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use alkemio_auth::TokenProvider;
use alkemio_domain::{
    CollabBanner, CollabIdentity, CollabPhase, CollabSaveState, CollabStatus, DocumentId,
    DocumentIntent, DomainError, DomainResult, MemoCommand, MemoSelection, MemoSnapshot,
};
use tokio::sync::{Notify, oneshot, watch};
use tokio::time::Instant;
use url::Url;
use uuid::Uuid;
use yrs::sync::SyncMessage;
use yrs::{ReadTxn, Transact};

use crate::memo::Memo;
use crate::net::{Connection, ConnectionState, Incoming, Outgoing, Transport};
use crate::presence::Presence;
use crate::protocol;
use crate::wire::{self, Frame};

// Match client-web's SAVE_DEBOUNCE_MS (2s). Background durability runs quietly
// without holding the connected header pill on "Saving…".
pub(crate) const SAVE_DEBOUNCE: Duration = Duration::from_secs(2);
// Match client-web's DURABILITY_TIMEOUT_MS. Silence never confirms storage.
const DURABILITY_REPLY: Duration = Duration::from_secs(60);

#[derive(Default)]
pub struct StoredDocument {
    pub snapshot: Option<Vec<u8>>,
    pub journal: Vec<(u64, Vec<u8>)>,
    pub writable: bool,
}

/// Account-scoped storage. Append must be durable before returning. Checkpoint
/// replaces the snapshot and prunes the acknowledged prefix in one transaction.
pub trait JournalStore: Send + Sync {
    fn load(&self, id: DocumentId) -> DomainResult<StoredDocument>;
    fn append(&self, id: DocumentId, update: &[u8]) -> DomainResult<u64>;
    fn checkpoint(
        &self,
        id: DocumentId,
        snapshot: &[u8],
        writable: bool,
        through: Option<u64>,
    ) -> DomainResult<()>;
    fn discard(&self, id: DocumentId) -> DomainResult<()>;

    fn blocked(&self, _id: DocumentId) -> DomainResult<Option<CollabBanner>> {
        Ok(None)
    }
    fn set_blocked(&self, _id: DocumentId, _banner: Option<CollabBanner>) -> DomainResult<()> {
        Ok(())
    }
}

pub(crate) fn record_blocked(
    store: &dyn JournalStore,
    id: DocumentId,
    has_journal: bool,
    banner: CollabBanner,
) -> bool {
    if !has_journal {
        return true;
    }
    store.set_blocked(id, Some(banner)).is_ok()
}

pub(crate) fn connection_from_journal(
    store: &dyn JournalStore,
    id: DocumentId,
    intent: DocumentIntent,
    background: bool,
) -> DomainResult<Connection> {
    let banner = if intent == DocumentIntent::Edit {
        store.blocked(id)?
    } else {
        None
    };
    if background && banner.is_some() {
        return Err(DomainError::Unavailable(
            "the collaboration journal requires user recovery".into(),
        ));
    }
    let phase = if banner.is_some() {
        CollabPhase::Ended
    } else {
        CollabPhase::Connecting
    };
    Ok(Connection {
        phase,
        banner,
        background,
        ..Connection::default()
    })
}

pub(crate) fn drain_identity() -> CollabIdentity {
    CollabIdentity {
        name: String::new(),
        color: "#222222".into(),
    }
}

pub struct DocumentSession {
    shared: Arc<Shared>,
}

pub(crate) struct Shared {
    pub(crate) notify: Notify,
    pub(crate) changed: watch::Sender<u64>,
    pub(crate) state: Mutex<State>,
    store: Arc<dyn JournalStore>,
    id: DocumentId,
    intent: DocumentIntent,
}

pub(crate) struct Barrier {
    pub id: String,
    pub through: Option<u64>,
    pub deadline: Instant,
}

impl Barrier {
    pub(crate) fn request(through: Option<u64>, frames: &mut Vec<Vec<u8>>) -> Self {
        let id = Uuid::new_v4().to_string();
        frames.push(wire::durability(&id));
        Self {
            id,
            through,
            deadline: Instant::now() + DURABILITY_REPLY,
        }
    }
}

pub(crate) fn capture_updates<T>(
    doc: &yrs::Doc,
    apply: impl FnOnce() -> T,
) -> DomainResult<(T, Option<Vec<u8>>)> {
    let updates = Arc::new(Mutex::new(Vec::new()));
    let output = updates.clone();
    let subscription = doc
        .observe_update_v1(move |_, e| output.lock().unwrap().push(e.update.clone()))
        .map_err(protocol)?;
    let result = apply();
    drop(subscription);
    let updates = std::mem::take(&mut *updates.lock().unwrap());
    let update = if updates.is_empty() {
        None
    } else {
        Some(yrs::merge_updates_v1(updates).map_err(protocol)?)
    };
    Ok((result, update))
}

pub(crate) fn append_pending(
    store: &dyn JournalStore,
    id: DocumentId,
    volatile: &mut Option<Vec<u8>>,
    pending: &mut VecDeque<(u64, Vec<u8>)>,
) -> DomainResult<bool> {
    let Some(update) = volatile.as_deref() else {
        return Ok(false);
    };
    let seq = store.append(id, update)?;
    pending.push_back((seq, volatile.take().expect("journaled update")));
    Ok(true)
}

pub(crate) fn send_pending(
    pending: &VecDeque<(u64, Vec<u8>)>,
    sent: &mut Option<u64>,
    frames: &mut Vec<Vec<u8>>,
) -> DomainResult<()> {
    let unsent: Vec<_> = pending
        .iter()
        .filter(|(seq, _)| Some(*seq) > *sent)
        .map(|(_, data)| data.as_slice())
        .collect();
    if !unsent.is_empty() {
        let update = yrs::merge_updates_v1(unsent).map_err(protocol)?;
        frames.push(wire::sync(SyncMessage::Update(update)));
        *sent = pending.back().map(|(seq, _)| *seq);
    }
    Ok(())
}

type SaveWaiter = (Option<u64>, oneshot::Sender<DomainResult<()>>);

pub(crate) struct State {
    memo: Memo,
    presence: Presence,
    connection: Connection,
    save: CollabSaveState,
    users: u32,
    cached_writable: bool,
    admitted: Option<bool>,
    read_reason: Option<CollabBanner>,
    pending: VecDeque<(u64, Vec<u8>)>,
    restored_through: Option<u64>,
    volatile: Option<Vec<u8>>,
    sent: Option<u64>,
    barrier: Option<Barrier>,
    waiters: Vec<SaveWaiter>,
    pub(crate) due: Option<Instant>,
    restored_banner_until: Option<Instant>,
    checkpoint_due: Option<Instant>,
}

impl DocumentSession {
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

    /// Sync an account journal through the same socket before a window is opened.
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
        let endpoint = crate::net::endpoint(origin, id, "memo", intent)?;
        let stored = store.load(id)?;
        let memo = load_memo(&stored)?;
        let presence = Presence::new(&memo, identity);
        let pending: VecDeque<_> = stored.journal.into();
        let restored_through = pending.back().map(|(seq, _)| *seq);
        let save = if pending.is_empty() {
            CollabSaveState::Unconfirmed
        } else {
            CollabSaveState::Saving
        };
        let shared = Arc::new(Shared {
            notify: Notify::new(),
            changed: watch::channel(0).0,
            state: Mutex::new(State {
                memo,
                presence,
                connection,
                save,
                users: 0,
                cached_writable: stored.writable,
                admitted: None,
                read_reason: None,
                pending,
                restored_through,
                volatile: None,
                sent: None,
                barrier: None,
                waiters: Vec::new(),
                due: None,
                restored_banner_until: None,
                checkpoint_due: None,
            }),
            store,
            id,
            intent,
        });
        tokio::spawn(crate::net::run(shared.clone(), endpoint, tokens, cancel));
        Ok(Self { shared })
    }

    pub fn status(&self) -> CollabStatus {
        let state = self.shared.lock();
        CollabStatus {
            phase: state.connection.phase,
            save: state.save,
            banner: state.connection.banner.or(state.read_reason),
            editable: self.shared.editable(&state),
            view_only: self.shared.intent == DocumentIntent::View
                || state.admitted == Some(false)
                || matches!(
                    state.connection.phase,
                    CollabPhase::Offline | CollabPhase::Reconnecting
                ) && !state.cached_writable,
            has_unsaved_edits: state.has_edits(),
            users: state.users,
        }
    }

    pub fn snapshot(&self) -> MemoSnapshot {
        let state = self.shared.lock();
        let mut snapshot = state.memo.snapshot();
        snapshot.collaborators = state.presence.collaborators(&state.memo);
        if !self.shared.editable(&state) {
            snapshot.can_undo = false;
            snapshot.can_redo = false;
        }
        snapshot
    }

    pub fn subscribe(&self) -> watch::Receiver<u64> {
        self.shared.changed.subscribe()
    }

    pub fn command(&self, revision: u64, command: MemoCommand) -> DomainResult<()> {
        let mut state = self.shared.lock();
        if !self.shared.editable(&state) {
            return Err(DomainError::Forbidden(
                "this memo session cannot be edited".into(),
            ));
        }
        state.memo.require_revision(revision)?;
        // The accepted edit may reference structs from any buffered remote update.
        // Persist its causal base before changing the document or appending the edit.
        if state.checkpoint_due.is_some() {
            self.shared.checkpoint(&mut state, None)?;
        }
        let doc = state.memo.doc.clone();
        let (result, update) = capture_updates(&doc, || state.memo.command(revision, command))?;
        if let Some(update) = update {
            state.volatile = Some(update);
            state.save = CollabSaveState::Saving;
            let stored = self.shared.journal(&mut state);
            self.shared.wake();
            stored?;
        } else {
            self.shared.wake();
        }
        result
    }

    pub fn selection(&self, revision: u64, selection: Option<MemoSelection>) -> DomainResult<()> {
        let mut state = self.shared.lock();
        if state.connection.closing
            || matches!(
                state.connection.phase,
                CollabPhase::Closed | CollabPhase::Ended
            )
        {
            return Err(DomainError::Unavailable(
                "memo session is closed or ended".into(),
            ));
        }
        state.memo.require_revision(revision)?;
        let State { memo, presence, .. } = &mut *state;
        presence.set_selection(selection, memo);
        memo.selection_boundary();
        self.shared.wake();
        Ok(())
    }

    pub fn markdown(&self) -> String {
        self.shared.lock().memo.markdown()
    }

    pub async fn persist(&self) -> DomainResult<()> {
        let waiter = {
            let mut state = self.shared.lock();
            if state.connection.phase != CollabPhase::Live {
                return Err(DomainError::Unavailable(
                    "connect the memo before confirming its save".into(),
                ));
            }
            if state.admitted != Some(true) || self.shared.intent == DocumentIntent::View {
                return if state.has_edits() {
                    Err(DomainError::Forbidden(
                        "unsaved local edits cannot be uploaded".into(),
                    ))
                } else {
                    Ok(())
                };
            }
            self.shared.journal(&mut state)?;
            let (send, receive) = oneshot::channel();
            let through = state.pending.back().map(|(seq, _)| *seq);
            state.waiters.push((through, send));
            self.shared.wake();
            receive
        };
        waiter.await.map_err(|_| {
            DomainError::Unavailable("memo connection ended before confirmation".into())
        })?
    }

    pub fn close(&self) -> DomainResult<()> {
        let mut state = self.shared.lock();
        if state.connection.phase == CollabPhase::Closed {
            return Ok(());
        }
        self.shared.journal(&mut state)?;
        state.connection.closing = true;
        self.shared.wake();
        Ok(())
    }

    /// Releases an abandoned window even when its last edit failed local storage.
    /// Accepted edits are already durable in the journal.
    pub fn close_abandoned(&self) {
        let mut state = self.shared.lock();
        if state.connection.phase != CollabPhase::Closed {
            state.connection.closing = true;
            self.shared.wake();
        }
    }

    pub fn release_background(&self) -> bool {
        self.shared.release_background()
    }

    /// Retakes a window's existing session while it is draining.
    pub fn reopen(&self) -> bool {
        self.reopen_with_identity(None)
    }

    pub fn reopen_with_identity(&self, identity: Option<CollabIdentity>) -> bool {
        let mut state = self.shared.lock();
        if state.connection.phase == CollabPhase::Closed {
            return false;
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
        self.shared.wake();
        true
    }

    pub fn retry(&self) -> DomainResult<()> {
        let mut state = self.shared.lock();
        if state.connection.closing || state.connection.phase == CollabPhase::Closed {
            return Err(DomainError::Unavailable("memo session is closed".into()));
        }
        if state.connection.phase == CollabPhase::Ended
            && !matches!(state.connection.banner, Some(CollabBanner::Unavailable))
        {
            return Err(DomainError::Unavailable(
                "reload the saved memo to recover this session".into(),
            ));
        }
        self.shared.journal(&mut state)?;
        if state.connection.phase == CollabPhase::Ended {
            self.shared.store.set_blocked(self.shared.id, None)?;
        }
        state.connection.retry += 1;
        state.connection.phase = CollabPhase::Connecting;
        state.connection.banner = None;
        self.shared.wake();
        Ok(())
    }

    pub fn reload_saved(&self) -> DomainResult<()> {
        let mut state = self.shared.lock();
        if state.connection.closing || state.connection.phase == CollabPhase::Closed {
            return Err(DomainError::Unavailable("memo session is closed".into()));
        }
        if self.shared.intent == DocumentIntent::View && state.has_edits() {
            return Err(DomainError::Forbidden(
                "open the memo for editing to recover local changes".into(),
            ));
        }
        self.shared.store.discard(self.shared.id)?;
        state.disconnected();
        let revision = state.memo.revision();
        state.memo = Memo::default();
        state.memo.advance_revision(revision);
        state.presence = Presence::new(&state.memo, state.presence.identity().clone());
        state.pending.clear();
        state.volatile = None;
        state.restored_through = None;
        state.restored_banner_until = None;
        state.checkpoint_due = None;
        state.cached_writable = false;
        state.read_reason = None;
        state.save = CollabSaveState::Unconfirmed;
        state.connection.banner = None;
        state.connection.phase = CollabPhase::Connecting;
        state.connection.retry += 1;
        self.shared.wake();
        Ok(())
    }
}

impl Drop for DocumentSession {
    fn drop(&mut self) {
        self.close_abandoned();
    }
}

fn load_memo(stored: &StoredDocument) -> DomainResult<Memo> {
    let mut memo = Memo::default();
    if let Some(snapshot) = &stored.snapshot {
        memo.apply(snapshot)?;
    }
    for (_, update) in &stored.journal {
        memo.apply(update)?;
    }
    Ok(memo)
}

impl State {
    fn has_edits(&self) -> bool {
        !self.pending.is_empty() || self.volatile.is_some()
    }

    pub(crate) fn disconnected(&mut self) {
        self.presence.clear_remote();
        self.users = 0;
        self.admitted = None;
        self.read_reason = None;
        self.due = None;
        self.barrier = None;
        self.sent = None;
        self.reject_waiters("connection lost before confirming the memo save");
    }

    fn reject_waiters(&mut self, reason: &str) {
        for (_, waiter) in self.waiters.drain(..) {
            let _ = waiter.send(Err(DomainError::Unavailable(reason.into())));
        }
    }

    pub(crate) fn next_deadline(&self) -> impl Iterator<Item = Instant> {
        self.due
            .filter(|_| {
                self.barrier.is_none()
                    && self.admitted == Some(true)
                    && matches!(
                        self.connection.phase,
                        CollabPhase::Live | CollabPhase::Draining
                    )
            })
            .into_iter()
            .chain(self.restored_banner_until)
            .chain(self.checkpoint_due.filter(|_| {
                matches!(
                    self.connection.phase,
                    CollabPhase::Live | CollabPhase::Draining
                )
            }))
            .chain(self.barrier.as_ref().map(|barrier| barrier.deadline))
    }

    pub(crate) fn leave(&self) -> Option<Vec<u8>> {
        if self.connection.background {
            None
        } else {
            self.admitted.and_then(|_| self.presence.leave())
        }
    }
}

impl Shared {
    pub(crate) fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub(crate) fn wake(&self) {
        self.changed.send_modify(|rev| *rev += 1);
        self.notify.notify_one();
    }

    fn editable(&self, state: &State) -> bool {
        self.intent == DocumentIntent::Edit
            && state.connection.banner != Some(CollabBanner::RoomFull)
            && !state.connection.closing
            && state.volatile.is_none()
            && match state.connection.phase {
                CollabPhase::Live => state.admitted == Some(true),
                CollabPhase::Connecting
                | CollabPhase::Loading
                | CollabPhase::Offline
                | CollabPhase::Reconnecting => state.cached_writable,
                _ => false,
            }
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

    fn apply_remote(&self, state: &mut State, bytes: &[u8]) -> DomainResult<()> {
        if state.memo.apply_remote(bytes)? {
            // Use the existing save interval as a batch window. Ongoing traffic
            // keeps the first deadline so the offline cache still makes progress.
            state
                .checkpoint_due
                .get_or_insert_with(|| Instant::now() + SAVE_DEBOUNCE);
        }
        Ok(())
    }

    fn checkpoint(&self, state: &mut State, through: Option<u64>) -> DomainResult<()> {
        if state.volatile.is_some() {
            return Err(DomainError::Storage(
                "memo has an edit that has not been journaled".into(),
            ));
        }
        self.store.checkpoint(
            self.id,
            &state.memo.encode(),
            state.cached_writable,
            through,
        )?;
        state.checkpoint_due = None;
        Ok(())
    }

    pub(crate) fn handle(&self, state: &mut State, frame: Frame) -> DomainResult<Incoming> {
        let send = |frame| Ok(Incoming::Send(frame));
        match frame {
            Frame::Control(msg) if msg.kind == "admission" => {
                if state.connection.phase != CollabPhase::Connecting {
                    return Err(protocol("unexpected collaboration admission"));
                }
                state.admitted = Some(match msg.mode.as_str() {
                    "write" => true,
                    "read" => false,
                    _ => return Err(protocol("unknown collaboration admission mode")),
                });
                let writable = state.admitted == Some(true);
                let access_changed = state.cached_writable != writable;
                state.cached_writable = writable;
                if matches!(
                    state.connection.banner,
                    Some(CollabBanner::RoomFull | CollabBanner::Offline)
                ) {
                    state.connection.banner = None;
                }
                if state.admitted == Some(false) {
                    state.read_reason = Some(if msg.reason == "multi-user-not-allowed" {
                        CollabBanner::SingleEditor
                    } else {
                        CollabBanner::NoEditPermission
                    });
                }
                state.connection.phase = CollabPhase::Loading;
                if access_changed {
                    // Record revocation before exposing any new offline edits.
                    self.checkpoint(state, None)?;
                }
                let vector = state.memo.doc.transact().state_vector();
                send(wire::sync(SyncMessage::SyncStep1(vector)))
            }
            Frame::Sync(SyncMessage::SyncStep1(vector)) => {
                let Some(write) = state.admitted else {
                    return Err(protocol("sync before collaboration admission"));
                };
                if !write
                    || self.intent == DocumentIntent::View
                    || state.volatile.is_some()
                    || state.connection.background && !state.has_edits()
                {
                    return send(wire::EMPTY_SYNC_STEP_2.to_vec());
                }
                let diff = state.memo.doc.transact().encode_state_as_update_v1(&vector);
                // The handshake diff includes every journaled local transaction.
                // The pump sends this frame before accepting a durability reply.
                state.sent = state.pending.back().map(|(seq, _)| *seq);
                send(wire::sync(SyncMessage::SyncStep2(diff)))
            }
            Frame::Sync(SyncMessage::SyncStep2(bytes)) => {
                if state.admitted.is_none() {
                    return Err(protocol("sync before collaboration admission"));
                }
                if state.connection.phase == CollabPhase::Loading {
                    self.apply_remote(state, &bytes)?;
                    if state.admitted == Some(false)
                        && self.intent == DocumentIntent::Edit
                        && state.has_edits()
                    {
                        if state.connection.background
                            && state.read_reason == Some(CollabBanner::SingleEditor)
                        {
                            return Ok(Incoming::Reconnect);
                        }
                        return Ok(Incoming::End(CollabBanner::AccessChangedWithLocalEdits));
                    }
                    state.connection.phase = CollabPhase::Live;
                    state.due = (state.has_edits()
                        && self.intent == DocumentIntent::Edit
                        && state.admitted == Some(true))
                    .then_some(Instant::now());
                    if state.admitted == Some(true)
                        && self.intent == DocumentIntent::Edit
                        && !state.has_edits()
                        && state.save == CollabSaveState::Unconfirmed
                        && !state.connection.background
                    {
                        // Establish a durability baseline, including pre-existing room state.
                        state.due = Some(Instant::now());
                    }
                    if !state.connection.background
                        && let Some(frame) = state.presence.frame(true)
                    {
                        return send(frame);
                    }
                } else {
                    self.apply_remote(state, &bytes)?;
                }
                Ok(Incoming::Continue)
            }
            Frame::Sync(SyncMessage::Update(bytes)) => {
                if state.admitted.is_none() {
                    return Err(protocol("update before collaboration admission"));
                }
                self.apply_remote(state, &bytes)?;
                Ok(Incoming::Continue)
            }
            Frame::Awareness(update) => {
                state.presence.apply(update);
                Ok(Incoming::Continue)
            }
            Frame::Control(msg) => {
                match msg.kind.as_str() {
                    "room-user-change" => state.users = msg.users,
                    "session-end" if msg.disposition == "transient" => {
                        return Ok(Incoming::Reconnect);
                    }
                    "session-end" => {
                        return Ok(Incoming::End(match msg.code.as_str() {
                            "document-deleted" => CollabBanner::DocumentDeleted,
                            "edits-not-saved" => CollabBanner::EditsNotSaved,
                            "document-size-limit-exceeded" => CollabBanner::SizeLimit,
                            "content-refused" => CollabBanner::ContentRefused,
                            _ => CollabBanner::Unavailable,
                        }));
                    }
                    // A current server sends a typed session-end after this compatibility
                    // frame. Keep reading it so its more specific outcome wins.
                    "update-rejected" => return Ok(Incoming::Refused),
                    "save-error" if state.has_edits() => state.save = CollabSaveState::Delayed,
                    "persisted" | "persist-failed" => {
                        if let Some(barrier) = &state.barrier
                            && barrier.id == msg.request_id
                        {
                            if msg.kind == "persisted" {
                                self.acknowledge(state)?;
                            } else {
                                state.barrier = None;
                                state.save = CollabSaveState::Delayed;
                                state.reject_waiters(
                                    "the collaboration service could not confirm the save",
                                );
                                if state.connection.closing {
                                    return Ok(Incoming::Finish);
                                }
                                // server-go's durability protocol puts lost-frame and
                                // poisoned-session outcomes in the error string.
                                if matches!(
                                    msg.error.as_str(),
                                    "an earlier update from this session was rejected; resync before requesting durability"
                                        | "a previous update from this session was not accepted"
                                ) {
                                    return Ok(Incoming::Reconnect);
                                }
                                if state.connection.background {
                                    state.due = Some(Instant::now() + SAVE_DEBOUNCE);
                                }
                            }
                        }
                    }
                    _ => {}
                }
                Ok(Incoming::Continue)
            }
            Frame::Heartbeat(id) => Ok(Incoming::Heartbeat(id)),
            Frame::Ignored | Frame::Ephemeral(_) => Ok(Incoming::Continue),
        }
    }

    fn acknowledge(&self, state: &mut State) -> DomainResult<()> {
        let through = state.barrier.take().unwrap().through;
        self.checkpoint(state, through)?;
        if let Some(through) = through {
            state.pending.retain(|(seq, _)| *seq > through);
            if state.restored_through.is_some_and(|seq| seq <= through) {
                state.restored_through = None;
                state.connection.banner = Some(CollabBanner::JournalRestored);
                state.restored_banner_until = Some(Instant::now() + Duration::from_secs(6));
            }
        }
        let waiting = std::mem::take(&mut state.waiters);
        for (target, waiter) in waiting {
            if target <= through {
                let _ = waiter.send(Ok(()));
            } else {
                state.waiters.push((target, waiter));
            }
        }
        state.save = if state.has_edits() {
            CollabSaveState::Saving
        } else {
            CollabSaveState::Saved
        };
        if state.has_edits() && state.due.is_none() {
            state.due = Some(Instant::now() + SAVE_DEBOUNCE);
        }
        Ok(())
    }

    pub(crate) fn outgoing(&self, state: &mut State, renew: bool) -> DomainResult<Outgoing> {
        if state
            .restored_banner_until
            .is_some_and(|until| until <= Instant::now())
        {
            state.restored_banner_until = None;
            if state.connection.banner == Some(CollabBanner::JournalRestored) {
                state.connection.banner = None;
            }
            self.changed.send_modify(|rev| *rev += 1);
        }
        let mut frames = Vec::new();
        if !matches!(
            state.connection.phase,
            CollabPhase::Live | CollabPhase::Draining
        ) {
            return Ok(Outgoing {
                frames,
                close: state.connection.closing,
            });
        }
        if state.connection.closing {
            state.connection.phase = CollabPhase::Draining;
        }
        if state
            .barrier
            .as_ref()
            .is_some_and(|barrier| barrier.deadline <= Instant::now())
        {
            state.barrier = None;
            state.save = CollabSaveState::Delayed;
            state.reject_waiters("no durability reply from the collaboration service");
            self.changed.send_modify(|rev| *rev += 1);
            if state.connection.closing {
                return Ok(Outgoing {
                    frames: state.leave().into_iter().collect(),
                    close: true,
                });
            }
            // Reconnection is required before starting another request after
            // silence because the old request may still be outstanding.
            return Err(DomainError::Network(
                "collaboration durability reply timed out".into(),
            ));
        }
        let write = state.admitted == Some(true) && self.intent == DocumentIntent::Edit;
        if write {
            self.journal(state)?;
            send_pending(&state.pending, &mut state.sent, &mut frames)?;
            let explicit = state.waiters.iter().any(|(_, waiter)| !waiter.is_closed());
            if state.barrier.is_none()
                && (explicit
                    || state.connection.closing && state.has_edits()
                    || state.due.is_some_and(|due| due <= Instant::now()))
            {
                state.barrier = Some(Barrier::request(state.sent, &mut frames));
                state.due = None;
            }
        }
        let close = state.connection.closing
            && (!write || !state.has_edits() && state.barrier.is_none())
            || state.connection.background && !state.has_edits() && state.barrier.is_none();
        if state
            .checkpoint_due
            .is_some_and(|due| close || due <= Instant::now())
        {
            self.checkpoint(state, None)?;
        }
        if close {
            frames.extend(state.leave());
        } else if !state.connection.background {
            frames.extend(state.presence.frame(renew));
        }
        Ok(Outgoing { frames, close })
    }
}

impl ConnectionState for State {
    fn connection(&mut self) -> &mut Connection {
        &mut self.connection
    }
    fn disconnected(&mut self) {
        State::disconnected(self);
    }
    fn next_deadline(&self) -> impl Iterator<Item = Instant> {
        State::next_deadline(self)
    }
    fn leave(&self) -> Vec<Vec<u8>> {
        State::leave(self).into_iter().collect()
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
    fn handle(&self, state: &mut State, frame: Frame) -> DomainResult<Incoming> {
        Shared::handle(self, state, frame)
    }
    fn ended(&self, state: &mut State, banner: CollabBanner) -> bool {
        record_blocked(&*self.store, self.id, !state.pending.is_empty(), banner)
    }

    fn outgoing(&self, state: &mut State, renew: bool) -> DomainResult<Outgoing> {
        Shared::outgoing(self, state, renew)
    }
}
