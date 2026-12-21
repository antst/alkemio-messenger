// SPDX-License-Identifier: EUPL-1.2

use serde::{Deserialize, Serialize};
use url::Url;
use uuid::Uuid;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct DocumentId(pub Uuid);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DocumentKind {
    Memo,
    Whiteboard,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DocumentIntent {
    Edit,
    View,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum DocumentRef {
    Id(DocumentId),
    Path(String),
}

impl DocumentRef {
    /// Classifies Alkemio document routes on the authenticated deployment's origin.
    pub fn from_link(origin: &Url, link: &str) -> Option<Self> {
        let url = origin.join(link).ok()?;
        if url.origin() != origin.origin() || !url.username().is_empty() || url.password().is_some()
        {
            return None;
        }
        let parts: Vec<_> = url
            .path_segments()?
            .filter(|part| !part.is_empty())
            .collect();
        if let ["public", "whiteboard", id] = parts.as_slice() {
            return Uuid::parse_str(id).ok().map(|id| Self::Id(DocumentId(id)));
        }
        let document_route = matches!(
            parts.as_slice(),
            [.., "memos" | "whiteboards" | "collaboration", _]
                | [.., "collaboration", _, "posts", _]
        );
        document_route.then(|| Self::Path(url.path().into()))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DocumentCan {
    pub read: bool,
    pub edit: bool,
    pub rename: bool,
    pub delete: bool,
    pub share: bool,
    pub sign: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DocumentCard {
    pub id: DocumentId,
    pub kind: DocumentKind,
    pub title: String,
    pub url: Option<String>,
    pub preview_url: Option<String>,
    pub context: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DocumentInfo {
    pub card: DocumentCard,
    pub can: DocumentCan,
    pub updated_at: String,
    pub draft_expires_at: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum CollabSaveState {
    Unconfirmed,
    Saving,
    Saved,
    Delayed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CollabStatus {
    pub phase: CollabPhase,
    pub save: CollabSaveState,
    pub banner: Option<CollabBanner>,
    pub editable: bool,
    pub view_only: bool,
    pub has_unsaved_edits: bool,
    pub users: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoPoint {
    pub segment: u32,
    /// Row-major cell in a table segment.
    pub cell: Option<u32>,
    pub offset: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoSelection {
    pub anchor: MemoPoint,
    pub head: MemoPoint,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Collaborator {
    pub client_id: u64,
    pub name: String,
    pub color: String,
    pub selection: Option<MemoSelection>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CollabIdentity {
    pub name: String,
    pub color: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum MemoMarkKind {
    Bold,
    Italic,
    Underline,
    Strike,
    Code,
    Highlight,
    Link,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoMark {
    pub kind: MemoMarkKind,
    pub href: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoRun {
    pub text: String,
    pub marks: Vec<MemoMark>,
    pub attachment: Option<MemoNodeKind>,
    pub attributes: MemoAttributes,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoListLevel {
    pub kind: MemoNodeKind,
    pub index: u32,
    pub start: i32,
    pub checked: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoFlow {
    pub text: String,
    pub paragraphs: Vec<MemoParagraph>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoCell {
    pub path: Vec<u32>,
    pub row: u32,
    pub column: u32,
    pub header: bool,
    pub attributes: MemoAttributes,
    pub flow: MemoFlow,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum MemoSegment {
    Flow {
        flow: MemoFlow,
    },
    Table {
        path: Vec<u32>,
        cells: Vec<MemoCell>,
    },
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoSnapshot {
    pub revision: u64,
    pub segments: Vec<MemoSegment>,
    pub collaborators: Vec<Collaborator>,
    pub can_undo: bool,
    pub can_redo: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum MemoPatch {
    ReplaceSegments {
        start: u32,
        delete: u32,
        segments: Vec<MemoSegment>,
    },
    /// Replace the addressed paragraph and adjust later offsets in that flow
    /// by the resulting UTF-16 length delta. The paragraph break stays in place.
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

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoChanges {
    pub revision: u64,
    pub patches: Vec<MemoPatch>,
    pub can_undo: bool,
    pub can_redo: bool,
}

/// A node in a preorder slice submitted by a structural edit.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemoNode {
    pub depth: u32,
    pub kind: MemoNodeKind,
    pub attributes: MemoAttributes,
    pub runs: Vec<MemoRun>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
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
