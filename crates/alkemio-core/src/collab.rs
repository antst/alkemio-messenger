// SPDX-License-Identifier: EUPL-1.2

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

use alkemio_collab::{DocumentSession, JournalStore, StoredDocument};
use alkemio_domain::{
    CollabIdentity, CollabPhase, CollabStatus, DocumentId, DocumentInfo, DocumentIntent,
    DocumentRef, DomainError, DomainResult, MemoChanges, MemoCommand, MemoSelection, MemoSnapshot,
};
use alkemio_graphql::AlkemioGraphqlClient;
use alkemio_store::LocalStore;
use tokio::sync::watch;
use uuid::Uuid;

use crate::{CoreEvent, CoreEventBus, MessengerEngine};

struct SqliteJournal(Arc<LocalStore>);

impl JournalStore for SqliteJournal {
    fn load(&self, id: DocumentId) -> DomainResult<StoredDocument> {
        let rows = self.0.load_collab(id)?;
        Ok(StoredDocument {
            snapshot: rows.snapshot,
            journal: rows.journal,
            writable: rows.writable,
        })
    }

    fn append(&self, id: DocumentId, update: &[u8]) -> DomainResult<u64> {
        self.0.append_collab(id, update)
    }

    fn checkpoint(
        &self,
        id: DocumentId,
        snapshot: &[u8],
        writable: bool,
        through: Option<u64>,
    ) -> DomainResult<()> {
        self.0.checkpoint_collab(id, snapshot, writable, through)
    }

    fn discard(&self, id: DocumentId) -> DomainResult<()> {
        self.0.discard_collab(id)
    }
}

pub struct MemoSession {
    id: Uuid,
    document_id: DocumentId,
    intent: DocumentIntent,
    session: DocumentSession,
    graphql: AlkemioGraphqlClient,
    cancel: watch::Receiver<bool>,
    events: CoreEventBus,
    epoch: u64,
    signal_pending: AtomicBool,
    pulled: AtomicU64,
}

impl MemoSession {
    pub fn id(&self) -> Uuid {
        self.id
    }

    pub fn document_id(&self) -> DocumentId {
        self.document_id
    }

    fn active(&self) -> DomainResult<()> {
        if *self.cancel.borrow() {
            Err(DomainError::Unavailable(
                "the authenticated session has changed".into(),
            ))
        } else {
            Ok(())
        }
    }

    fn signal(&self) {
        if !self.signal_pending.swap(true, Ordering::AcqRel) {
            self.events.send_for_session(
                self.epoch,
                CoreEvent::DocumentChanged {
                    session_id: self.id,
                },
            );
        }
    }

    pub fn status(&self) -> DomainResult<CollabStatus> {
        self.active()?;
        Ok(self.session.status())
    }

    pub fn snapshot(&self) -> DomainResult<MemoSnapshot> {
        self.active()?;
        self.pulled
            .store(*self.session.subscribe().borrow(), Ordering::Release);
        Ok(self.session.snapshot())
    }

    pub fn park(&self) {
        self.signal_pending.store(false, Ordering::Release);
        if *self.session.subscribe().borrow() > self.pulled.load(Ordering::Acquire) {
            self.signal();
        }
    }

    pub fn changes(&self, previous: &MemoSnapshot) -> DomainResult<(MemoSnapshot, MemoChanges)> {
        let snapshot = self.snapshot()?;
        let patches = alkemio_collab::memo::diff(previous, snapshot.clone());
        Ok((snapshot, patches))
    }

    pub fn command(&self, revision: u64, command: MemoCommand) -> DomainResult<()> {
        self.active()?;
        self.session.command(revision, command)
    }

    pub fn set_selection(
        &self,
        revision: u64,
        selection: Option<MemoSelection>,
    ) -> DomainResult<()> {
        self.active()?;
        self.session.selection(revision, selection)
    }

    pub fn retry(&self) -> DomainResult<()> {
        self.active()?;
        self.session.retry()
    }

    pub fn reload_saved(&self) -> DomainResult<()> {
        self.active()?;
        self.session.reload_saved()
    }

    pub fn close(&self) -> DomainResult<()> {
        self.active()?;
        self.session.close()
    }

    pub fn export_markdown(&self) -> DomainResult<String> {
        self.active()?;
        Ok(self.session.markdown())
    }

    pub async fn persist(&self) -> DomainResult<()> {
        self.active()?;
        self.session.persist().await
    }

    pub async fn export_pdf(&self) -> DomainResult<Vec<u8>> {
        self.active()?;
        let mut cancel = self.cancel.clone();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|&stop| stop) => Err(DomainError::Unavailable("the authenticated session has changed".into())),
            result = async {
                self.session.persist().await?;
                self.graphql.memo_pdf(self.document_id).await
            } => result,
        }
    }
}

impl MessengerEngine {
    pub async fn document_info(&self, id: DocumentId) -> DomainResult<Option<DocumentInfo>> {
        let rt = self.require_runtime().await?;
        let mut cancel = rt.cancel_tx.subscribe();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|&stop| stop) => Err(DomainError::Unavailable("the authenticated session has changed".into())),
            response = rt.graphql.collab_document(DocumentRef::Id(id)) => response,
        }
    }

    pub async fn resolve_document_link(&self, url: &str) -> DomainResult<Option<DocumentInfo>> {
        let Some(reference) = DocumentRef::from_link(&self.config.graphql_url, url) else {
            return Ok(None);
        };
        let rt = self.require_runtime().await?;
        let mut cancel = rt.cancel_tx.subscribe();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|&stop| stop) => Err(DomainError::Unavailable("the authenticated session has changed".into())),
            response = rt.graphql.collab_document(reference) => response,
        }
    }

    pub async fn rename_document(&self, id: DocumentId, title: &str) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let mut cancel = rt.cancel_tx.subscribe();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|&stop| stop) => Err(DomainError::Unavailable("the authenticated session has changed".into())),
            result = rt.graphql.rename_collab_document(id, title) => result,
        }
    }

    pub async fn delete_document(&self, id: DocumentId) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let mut cancel = rt.cancel_tx.subscribe();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|&stop| stop) => Err(DomainError::Unavailable("the authenticated session has changed".into())),
            result = rt.graphql.delete_collab_document(id) => result,
        }
    }

    pub async fn open_memo(
        &self,
        id: DocumentId,
        intent: DocumentIntent,
        identity: CollabIdentity,
    ) -> DomainResult<Arc<MemoSession>> {
        let rt = self.require_runtime().await?;
        let mut sessions = rt.memos.lock().unwrap_or_else(|e| e.into_inner());
        if *rt.cancel_tx.borrow() {
            return Err(DomainError::Unavailable(
                "the authenticated session has changed".into(),
            ));
        }
        // A draining session still owns this journal. Reopening retains that owner
        // and any in-flight barrier rather than racing a second SQLite checkpoint.
        if let Some(existing) = sessions.get(&id) {
            if existing.intent != intent && existing.session.status().phase != CollabPhase::Closed {
                return Err(DomainError::Unavailable(
                    "the memo is already open with a different viewing intent".into(),
                ));
            }
            if existing.session.reopen() {
                return Ok(existing.clone());
            }
        }
        let cancel = rt.cancel_tx.subscribe();
        let session = DocumentSession::open(
            id,
            intent,
            &self.config.graphql_url,
            rt.collab_tokens.clone(),
            Arc::new(SqliteJournal(rt.store.clone())),
            identity,
            cancel.clone(),
        )?;
        let memo = Arc::new(MemoSession {
            id: Uuid::new_v4(),
            document_id: id,
            intent,
            graphql: rt.graphql.clone(),
            events: self.events.clone(),
            epoch: rt.session_epoch,
            cancel,
            signal_pending: AtomicBool::new(false),
            pulled: AtomicU64::new(0),
            session,
        });
        sessions.insert(id, memo.clone());
        let weak_rt = Arc::downgrade(&rt);
        let weak_memo = Arc::downgrade(&memo);
        let mut changed = memo.session.subscribe();
        tokio::spawn(async move {
            let mut checked_draft = false;
            loop {
                let Some(memo) = weak_memo.upgrade() else {
                    break;
                };
                memo.signal();
                let phase = memo.session.status().phase;
                if !checked_draft && phase == CollabPhase::Live {
                    checked_draft = true;
                    tokio::spawn(renew_draft(memo.graphql.clone(), memo.cancel.clone(), id));
                }
                if phase == CollabPhase::Closed {
                    if let Some(rt) = weak_rt.upgrade() {
                        let mut sessions = rt.memos.lock().unwrap_or_else(|e| e.into_inner());
                        if sessions
                            .get(&id)
                            .is_some_and(|session| Arc::ptr_eq(session, &memo))
                        {
                            sessions.remove(&id);
                        }
                    }
                    break;
                }
                drop(memo);
                if changed.changed().await.is_err() {
                    break;
                }
            }
        });
        Ok(memo)
    }
}

async fn renew_draft(
    graphql: AlkemioGraphqlClient,
    mut cancel: watch::Receiver<bool>,
    id: DocumentId,
) {
    tokio::select! {
        biased;
        _ = cancel.wait_for(|&stop| stop) => {}
        _ = async {
            if let Ok(Some(info)) = graphql.collab_document(DocumentRef::Id(id)).await
                && info.draft_expires_at.is_some()
                && let Err(error) = graphql.renew_collab_draft(id).await
            {
                tracing::debug!(%error, "collaboration draft renewal failed");
            }
        } => {}
    }
}
