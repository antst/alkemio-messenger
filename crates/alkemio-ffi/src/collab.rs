// SPDX-License-Identifier: EUPL-1.2

use std::sync::{Arc, Mutex};

use alkemio_core::{CoreEvent, MemoSession};
use alkemio_domain::*;

use crate::{AlkemioClient, FfiError, FfiSubscription};

#[uniffi::remote(Enum)]
pub enum DocumentKind {
    Memo,
    Whiteboard,
}

#[uniffi::remote(Enum)]
pub enum DocumentIntent {
    Edit,
    View,
}

#[uniffi::remote(Record)]
pub struct DocumentCan {
    pub read: bool,
    pub edit: bool,
    pub rename: bool,
    pub delete: bool,
    pub share: bool,
    pub sign: bool,
}

#[uniffi::remote(Enum)]
pub enum CollabPhase {
    Connecting,
    Loading,
    Live,
    Reconnecting,
    Offline,
    Draining,
    Ended,
    Closed,
}

#[uniffi::remote(Enum)]
pub enum CollabSaveState {
    Unconfirmed,
    Saving,
    Saved,
    Delayed,
}

#[uniffi::remote(Enum)]
pub enum CollabBanner {
    DocumentDeleted,
    Unavailable,
    EditsNotSaved,
    SizeLimit,
    ContentRefused,
    AccessChangedWithLocalEdits,
    SingleEditor,
    NoEditPermission,
    RoomFull,
    Offline,
    JournalRestored,
}

#[uniffi::remote(Record)]
pub struct CollabStatus {
    pub phase: CollabPhase,
    pub save: CollabSaveState,
    pub banner: Option<CollabBanner>,
    pub editable: bool,
    pub view_only: bool,
    pub has_unsaved_edits: bool,
    pub users: u32,
}

#[uniffi::remote(Record)]
pub struct MemoPoint {
    pub segment: u32,
    /// Row-major cell in a table segment.
    pub cell: Option<u32>,
    pub offset: u32,
}

#[uniffi::remote(Record)]
pub struct MemoSelection {
    pub anchor: MemoPoint,
    pub head: MemoPoint,
}

#[uniffi::remote(Record)]
pub struct Collaborator {
    pub client_id: u64,
    pub name: String,
    pub color: String,
    pub selection: Option<MemoSelection>,
}

#[uniffi::remote(Record)]
pub struct CollabIdentity {
    pub name: String,
    pub color: String,
}

#[uniffi::remote(Enum)]
pub enum MemoNodeKind {
    Paragraph,
    Heading,
    CodeBlock,
    Blockquote,
    BulletList,
    OrderedList,
    ListItem,
    TaskList,
    TaskItem,
    Divider,
    Table,
    TableRow,
    TableCell,
    TableHeader,
    Image,
    HardBreak,
    Embed,
    Text,
    Unsupported,
}

#[uniffi::remote(Enum)]
pub enum MemoMarkKind {
    Bold,
    Italic,
    Underline,
    Strike,
    Code,
    Highlight,
    Link,
}

#[uniffi::remote(Record)]
pub struct MemoMark {
    pub kind: MemoMarkKind,
    pub href: Option<String>,
}

#[uniffi::remote(Record)]
pub struct MemoAttributes {
    pub level: Option<u32>,
    pub start: Option<i32>,
    pub checked: Option<bool>,
    pub language: Option<String>,
    pub src: Option<String>,
    pub alt: Option<String>,
    pub title: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub colspan: Option<u32>,
    pub rowspan: Option<u32>,
    pub colwidth: Vec<u32>,
}

#[uniffi::remote(Record)]
pub struct MemoRun {
    pub text: String,
    pub marks: Vec<MemoMark>,
    pub attachment: Option<MemoNodeKind>,
    pub attributes: MemoAttributes,
}

#[uniffi::remote(Record)]
pub struct MemoListLevel {
    pub kind: MemoNodeKind,
    pub index: u32,
    pub start: i32,
    pub checked: Option<bool>,
}

#[uniffi::remote(Record)]
pub struct MemoParagraph {
    /// Child indices in the document tree. Valid at the snapshot's revision.
    pub path: Vec<u32>,
    pub kind: MemoNodeKind,
    pub attributes: MemoAttributes,
    pub start: u32,
    pub end: u32,
    pub list: Vec<MemoListLevel>,
    pub show_marker: bool,
    pub quote_depth: u32,
    pub runs: Vec<MemoRun>,
}

#[uniffi::remote(Record)]
pub struct MemoFlow {
    pub text: String,
    pub paragraphs: Vec<MemoParagraph>,
}

#[uniffi::remote(Record)]
pub struct MemoCell {
    pub path: Vec<u32>,
    pub row: u32,
    pub column: u32,
    pub header: bool,
    pub attributes: MemoAttributes,
    pub flow: MemoFlow,
}

#[uniffi::remote(Enum)]
pub enum MemoSegment {
    Flow {
        flow: MemoFlow,
    },
    Table {
        path: Vec<u32>,
        cells: Vec<MemoCell>,
    },
}

#[uniffi::remote(Record)]
pub struct MemoSnapshot {
    pub revision: u64,
    pub segments: Vec<MemoSegment>,
    pub collaborators: Vec<Collaborator>,
    pub can_undo: bool,
    pub can_redo: bool,
}

#[uniffi::remote(Enum)]
pub enum MemoPatch {
    ReplaceSegments {
        start: u32,
        delete: u32,
        segments: Vec<MemoSegment>,
    },
    ReplaceParagraph {
        segment: u32,
        cell: Option<u32>,
        paragraph: u32,
        value: Box<MemoParagraph>,
    },
    Collaborators {
        collaborators: Vec<Collaborator>,
    },
}

#[uniffi::remote(Record)]
pub struct MemoChanges {
    pub revision: u64,
    pub patches: Vec<MemoPatch>,
    pub can_undo: bool,
    pub can_redo: bool,
}

#[uniffi::remote(Record)]
pub struct MemoNode {
    pub depth: u32,
    pub kind: MemoNodeKind,
    pub attributes: MemoAttributes,
    pub runs: Vec<MemoRun>,
}

#[uniffi::remote(Enum)]
pub enum MemoCommand {
    Replace {
        range: MemoSelection,
        text: String,
    },
    Format {
        range: MemoSelection,
        mark: MemoMark,
        enabled: bool,
    },
    Split {
        point: MemoPoint,
    },
    Splice {
        parent: Vec<u32>,
        index: u32,
        delete: u32,
        nodes: Vec<MemoNode>,
    },
    Undo,
    Redo,
}

#[derive(uniffi::Record)]
pub struct FfiDocumentCard {
    pub id: String,
    pub kind: DocumentKind,
    pub title: String,
    pub url: Option<String>,
    pub preview_url: Option<String>,
    pub context: Option<String>,
}

#[derive(uniffi::Record)]
pub struct FfiDocumentInfo {
    pub card: FfiDocumentCard,
    pub can: DocumentCan,
    pub updated_at: String,
    pub draft_expires_at: Option<String>,
}

impl From<DocumentInfo> for FfiDocumentInfo {
    fn from(info: DocumentInfo) -> Self {
        Self {
            card: FfiDocumentCard {
                id: info.card.id.0.to_string(),
                kind: info.card.kind,
                title: info.card.title,
                url: info.card.url,
                preview_url: info.card.preview_url,
                context: info.card.context,
            },
            can: info.can,
            updated_at: info.updated_at,
            draft_expires_at: info.draft_expires_at,
        }
    }
}

fn document_id(id: &str) -> Result<DocumentId, FfiError> {
    uuid::Uuid::parse_str(id)
        .map(DocumentId)
        .map_err(|_| FfiError::InvalidArgument {
            message: "invalid document identifier".into(),
        })
}

#[derive(uniffi::Object)]
pub struct FfiMemoSession {
    session: Arc<MemoSession>,
    previous_snapshot: Mutex<Option<MemoSnapshot>>,
}

#[uniffi::export(callback_interface)]
pub trait FfiDocumentEventListener: Send + Sync {
    /// A missing ID asks the shell to refresh every open document after a lagged delivery.
    fn on_document_changed(&self, session_id: Option<String>);
}

#[uniffi::export(async_runtime = "tokio")]
impl AlkemioClient {
    pub async fn subscribe_document_events(
        &self,
        listener: Box<dyn FfiDocumentEventListener>,
    ) -> Result<Arc<FfiSubscription>, FfiError> {
        self.subscribe_core_events(move |event| match event {
            Some(CoreEvent::DocumentChanged { session_id }) => {
                listener.on_document_changed(Some(session_id.to_string()));
            }
            None => listener.on_document_changed(None),
            _ => {}
        })
    }

    pub async fn document_info(&self, id: String) -> Result<Option<FfiDocumentInfo>, FfiError> {
        Ok(self
            .engine
            .document_info(document_id(&id)?)
            .await?
            .map(Into::into))
    }

    pub async fn resolve_document_link(
        &self,
        url: String,
    ) -> Result<Option<FfiDocumentInfo>, FfiError> {
        Ok(self
            .engine
            .resolve_document_link(&url)
            .await?
            .map(Into::into))
    }

    pub async fn rename_document(&self, id: String, title: String) -> Result<(), FfiError> {
        Ok(self
            .engine
            .rename_document(document_id(&id)?, &title)
            .await?)
    }

    pub async fn delete_document(&self, id: String) -> Result<(), FfiError> {
        Ok(self.engine.delete_document(document_id(&id)?).await?)
    }

    pub async fn open_memo(
        &self,
        id: String,
        intent: DocumentIntent,
        identity: CollabIdentity,
    ) -> Result<Arc<FfiMemoSession>, FfiError> {
        let session = self
            .engine
            .open_memo(document_id(&id)?, intent, identity)
            .await?;
        Ok(Arc::new(FfiMemoSession {
            session,
            previous_snapshot: Mutex::new(None),
        }))
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl FfiMemoSession {
    pub fn session_id(&self) -> String {
        self.session.id().to_string()
    }

    pub fn document_id(&self) -> String {
        self.session.document_id().0.to_string()
    }

    pub fn status(&self) -> Result<CollabStatus, FfiError> {
        Ok(self.session.status()?)
    }

    pub fn snapshot(&self) -> Result<MemoSnapshot, FfiError> {
        let mut previous = self
            .previous_snapshot
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let snapshot = self.session.snapshot()?;
        *previous = Some(snapshot.clone());
        Ok(snapshot)
    }

    pub fn take_changes(&self) -> Result<MemoChanges, FfiError> {
        let mut previous = self
            .previous_snapshot
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let empty = MemoSnapshot::default();
        let (snapshot, changes) = self.session.changes(previous.as_ref().unwrap_or(&empty))?;
        *previous = Some(snapshot);
        Ok(changes)
    }

    pub fn command(&self, revision: u64, command: MemoCommand) -> Result<(), FfiError> {
        Ok(self.session.command(revision, command)?)
    }

    pub fn set_selection(
        &self,
        revision: u64,
        value: Option<MemoSelection>,
    ) -> Result<(), FfiError> {
        Ok(self.session.set_selection(revision, value)?)
    }

    pub fn park(&self) {
        self.session.park();
    }

    pub fn retry(&self) -> Result<(), FfiError> {
        Ok(self.session.retry()?)
    }

    pub fn reload_saved(&self) -> Result<(), FfiError> {
        Ok(self.session.reload_saved()?)
    }

    pub fn close_window(&self) -> Result<(), FfiError> {
        Ok(self.session.close()?)
    }

    pub fn export_markdown(&self) -> Result<String, FfiError> {
        Ok(self.session.export_markdown()?)
    }

    pub async fn persist(&self) -> Result<(), FfiError> {
        Ok(self.session.persist().await?)
    }

    pub async fn export_pdf(&self) -> Result<Vec<u8>, FfiError> {
        Ok(self.session.export_pdf().await?)
    }
}
