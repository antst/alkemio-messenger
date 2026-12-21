// SPDX-License-Identifier: EUPL-1.2

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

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

pub(crate) struct SqliteJournal(pub(crate) Arc<LocalStore>);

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

/// A document's journal and transport survive the last window long enough to drain.
pub(crate) struct MemoDocument {
    id: Uuid,
    document_id: DocumentId,
    intent: DocumentIntent,
    session: DocumentSession,
    graphql: AlkemioGraphqlClient,
    cancel: watch::Receiver<bool>,
    events: CoreEventBus,
    epoch: u64,
    signal_pending: AtomicBool,
    windows: Mutex<usize>,
}

/// An independent lease and Flow Mirror cursor for one window.
pub struct MemoSession {
    document: Arc<MemoDocument>,
    cursor: Mutex<Option<MemoCursor>>,
}

#[derive(Default)]
struct MemoCursor {
    previous: MemoSnapshot,
    pulled: u64,
}

impl MemoDocument {
    fn open_window(
        self: &Arc<Self>,
        intent: DocumentIntent,
    ) -> DomainResult<Option<Arc<MemoSession>>> {
        let mut windows = self.windows.lock().unwrap_or_else(|e| e.into_inner());
        if self.session.status().phase == CollabPhase::Closed {
            return Ok(None);
        }
        if self.intent != intent {
            return Err(DomainError::Unavailable(
                "the memo is already open with a different viewing intent".into(),
            ));
        }
        if !self.session.reopen() {
            return Ok(None);
        }
        *windows += 1;
        self.signal_pending.store(false, Ordering::Release);
        Ok(Some(Arc::new(MemoSession {
            document: self.clone(),
            cursor: Mutex::new(Some(MemoCursor::default())),
        })))
    }

    fn release_window(&self, abandoned: bool) -> DomainResult<()> {
        let mut windows = self.windows.lock().unwrap_or_else(|e| e.into_inner());
        if *windows == 1
            && let Err(error) = self.session.close()
        {
            if !abandoned {
                return Err(error);
            }
            self.session.close_abandoned();
        }
        *windows -= 1;
        Ok(())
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
}

impl MemoSession {
    pub fn id(&self) -> Uuid {
        self.document.id
    }

    pub fn document_id(&self) -> DocumentId {
        self.document.document_id
    }

    fn window(&self) -> DomainResult<MutexGuard<'_, Option<MemoCursor>>> {
        let cursor = self.cursor.lock().unwrap_or_else(|e| e.into_inner());
        if *self.document.cancel.borrow() {
            Err(DomainError::Unavailable(
                "the authenticated session has changed".into(),
            ))
        } else if cursor.is_none() {
            Err(DomainError::Unavailable("the memo window is closed".into()))
        } else {
            Ok(cursor)
        }
    }

    pub fn status(&self) -> DomainResult<CollabStatus> {
        let _window = self.window()?;
        Ok(self.document.session.status())
    }

    pub fn snapshot(&self) -> DomainResult<MemoSnapshot> {
        let mut window = self.window()?;
        let cursor = window.as_mut().unwrap();
        cursor.pulled = *self.document.session.subscribe().borrow();
        let snapshot = self.document.session.snapshot();
        cursor.previous = snapshot.clone();
        Ok(snapshot)
    }

    pub fn park(&self) {
        if let Ok(window) = self.window() {
            self.document.signal_pending.store(false, Ordering::Release);
            if *self.document.session.subscribe().borrow() > window.as_ref().unwrap().pulled {
                self.document.signal();
            }
        }
    }

    pub fn take_changes(&self) -> DomainResult<MemoChanges> {
        let mut window = self.window()?;
        let cursor = window.as_mut().unwrap();
        cursor.pulled = *self.document.session.subscribe().borrow();
        let snapshot = self.document.session.snapshot();
        let patches = alkemio_collab::memo::diff(&cursor.previous, snapshot.clone());
        cursor.previous = snapshot;
        Ok(patches)
    }

    pub fn command(&self, revision: u64, command: MemoCommand) -> DomainResult<()> {
        let _window = self.window()?;
        self.document.session.command(revision, command)
    }

    pub fn set_selection(
        &self,
        revision: u64,
        selection: Option<MemoSelection>,
    ) -> DomainResult<()> {
        let _window = self.window()?;
        self.document.session.selection(revision, selection)
    }

    pub fn retry(&self) -> DomainResult<()> {
        let _window = self.window()?;
        self.document.session.retry()
    }

    pub fn reload_saved(&self) -> DomainResult<()> {
        let _window = self.window()?;
        self.document.session.reload_saved()
    }

    pub fn close(&self) -> DomainResult<()> {
        let mut window = self.cursor.lock().unwrap_or_else(|e| e.into_inner());
        if window.is_some() {
            self.document.release_window(false)?;
            *window = None;
        }
        Ok(())
    }

    pub fn export_markdown(&self) -> DomainResult<String> {
        let _window = self.window()?;
        Ok(self.document.session.markdown())
    }

    pub async fn persist(&self) -> DomainResult<()> {
        drop(self.window()?);
        self.document.session.persist().await
    }

    pub async fn export_pdf(&self) -> DomainResult<Vec<u8>> {
        drop(self.window()?);
        let mut cancel = self.document.cancel.clone();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|&stop| stop) => Err(DomainError::Unavailable("the authenticated session has changed".into())),
            result = async {
                self.document.session.persist().await?;
                self.document.graphql.memo_pdf(self.document_id()).await
            } => result,
        }
    }
}

impl Drop for MemoSession {
    fn drop(&mut self) {
        if self
            .cursor
            .get_mut()
            .unwrap_or_else(|e| e.into_inner())
            .take()
            .is_some()
        {
            let _ = self.document.release_window(true);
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
        // A draining document stays in the registry while its journal has an owner.
        if let Some(existing) = sessions.get(&id).and_then(std::sync::Weak::upgrade)
            && let Some(window) = existing.open_window(intent)?
        {
            return Ok(window);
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
        let memo = Arc::new(MemoDocument {
            id: Uuid::new_v4(),
            document_id: id,
            intent,
            graphql: rt.graphql.clone(),
            events: self.events.clone(),
            epoch: rt.session_epoch,
            cancel,
            signal_pending: AtomicBool::new(false),
            windows: Mutex::new(0),
            session,
        });
        let window = memo
            .open_window(intent)?
            .ok_or_else(|| DomainError::Unavailable("the memo session ended during open".into()))?;
        sessions.insert(id, Arc::downgrade(&memo));
        let weak_rt = Arc::downgrade(&rt);
        let mut changed = memo.session.subscribe();
        tokio::spawn(async move {
            let mut checked_draft = false;
            loop {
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
                            .is_some_and(|session| session.ptr_eq(&Arc::downgrade(&memo)))
                        {
                            sessions.remove(&id);
                        }
                    }
                    break;
                }
                if changed.changed().await.is_err() {
                    break;
                }
            }
        });
        Ok(window)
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

#[cfg(test)]
mod tests {
    use std::sync::atomic::AtomicU64;
    use std::time::Duration;

    use alkemio_auth::StaticTokenProvider;
    use alkemio_domain::{MemoPoint, MemoSelection};

    use super::*;

    #[tokio::test]
    async fn windows_have_independent_handles_and_delta_cursors() {
        let dir = tempfile::tempdir().unwrap();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = url::Url::parse(&format!(
            "http://{}/graphql",
            listener.local_addr().unwrap()
        ))
        .unwrap();
        let (cancel, _) = watch::channel(false);
        let id = DocumentId(Uuid::new_v4());
        let store = Arc::new(LocalStore::open(dir.path(), 0).unwrap());
        store.checkpoint_collab(id, &[0, 0], true, None).unwrap();
        let tokens = Arc::new(StaticTokenProvider::new("fixture-token"));
        let session = DocumentSession::open(
            id,
            DocumentIntent::Edit,
            &url,
            tokens.clone(),
            Arc::new(SqliteJournal(store)),
            CollabIdentity {
                name: "Fixture".into(),
                color: "#222222".into(),
            },
            cancel.subscribe(),
        )
        .unwrap();
        let document = Arc::new(MemoDocument {
            id: Uuid::new_v4(),
            document_id: id,
            intent: DocumentIntent::Edit,
            session,
            graphql: AlkemioGraphqlClient::new(reqwest::Client::new(), url, tokens),
            cancel: cancel.subscribe(),
            events: CoreEventBus::new(
                8,
                Arc::new(AtomicBool::new(false)),
                Arc::new(AtomicU64::new(1)),
                Arc::new(AtomicU64::new(0)),
            ),
            epoch: 1,
            signal_pending: AtomicBool::new(false),
            windows: Mutex::new(0),
        });
        let first = document.open_window(DocumentIntent::Edit).unwrap().unwrap();
        let second = document.open_window(DocumentIntent::Edit).unwrap().unwrap();
        assert_eq!(first.id(), second.id());
        assert!(!Arc::ptr_eq(&first, &second));
        let initial = first.snapshot().unwrap();
        let at = MemoPoint {
            segment: 0,
            cell: None,
            offset: 0,
        };
        second
            .command(
                initial.revision,
                MemoCommand::Replace {
                    range: MemoSelection {
                        anchor: at.clone(),
                        head: at,
                    },
                    text: "window edit".into(),
                },
            )
            .unwrap();
        assert!(!first.take_changes().unwrap().patches.is_empty());
        assert!(!second.take_changes().unwrap().patches.is_empty());
        assert!(first.take_changes().unwrap().patches.is_empty());

        first.close().unwrap();
        first.close().unwrap();
        drop(first);
        assert!(second.status().unwrap().editable);
        assert_eq!(*document.windows.lock().unwrap(), 1);
        let mut changed = document.session.subscribe();
        drop(second);
        tokio::time::timeout(Duration::from_secs(3), async {
            while document.session.status().phase != CollabPhase::Closed {
                changed.changed().await.unwrap();
            }
        })
        .await
        .unwrap();
        assert!(
            document
                .open_window(DocumentIntent::Edit)
                .unwrap()
                .is_none()
        );
    }

    #[tokio::test]
    async fn wss_dial_builds_explicit_rustls_provider_without_panicking() {
        // Reserve and immediately release an ephemeral localhost port so TCP connect fails
        // deterministically AFTER constructing the rustls Connector for `wss://`.
        let port = std::net::TcpListener::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        let origin = url::Url::parse(&format!("https://127.0.0.1:{port}")).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let (cancel, _) = watch::channel(false);
        let store = Arc::new(LocalStore::open(dir.path(), 0).unwrap());
        let session = DocumentSession::open(
            DocumentId(Uuid::new_v4()),
            DocumentIntent::View,
            &origin,
            Arc::new(StaticTokenProvider::new("fixture-token")),
            Arc::new(SqliteJournal(store)),
            CollabIdentity {
                name: "Fixture".into(),
                color: "#222222".into(),
            },
            cancel.subscribe(),
        )
        .unwrap();
        let mut changed = session.subscribe();
        tokio::time::timeout(Duration::from_secs(5), async {
            while session.status().phase != CollabPhase::Offline {
                changed.changed().await.unwrap();
            }
        })
        .await
        .expect("wss:// dial must transition to Offline rather than panicking on CryptoProvider");
        session.close().unwrap();
    }
}
