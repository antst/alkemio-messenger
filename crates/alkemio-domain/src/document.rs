// SPDX-License-Identifier: EUPL-1.2

use serde::{Deserialize, Serialize};
use url::Url;
use uuid::Uuid;

use crate::RoomId;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct DocumentId(pub Uuid);

/// Unified Alkemio document kind across CRDT (`Memo`/`Whiteboard`), Collabora Online (`Office*`),
/// and native PDFs (`document_faces.graphql` `enum DocType`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DocumentKind {
    Memo,
    Whiteboard,
    OfficeText,
    OfficeSheet,
    OfficeSlides,
    OfficeDrawing,
    Pdf,
    Other,
}

impl DocumentKind {
    pub const fn as_wire_str(self) -> &'static str {
        match self {
            Self::Memo => "memo",
            Self::Whiteboard => "whiteboard",
            Self::OfficeText => "office_text",
            Self::OfficeSheet => "office_sheet",
            Self::OfficeSlides => "office_slides",
            Self::OfficeDrawing => "office_drawing",
            Self::Pdf => "pdf",
            Self::Other => "other",
        }
    }

    pub fn from_wire_str(value: &str) -> Option<Self> {
        match value.trim() {
            "memo" => Some(Self::Memo),
            "whiteboard" => Some(Self::Whiteboard),
            "office_text" => Some(Self::OfficeText),
            "office_sheet" => Some(Self::OfficeSheet),
            "office_slides" => Some(Self::OfficeSlides),
            "office_drawing" => Some(Self::OfficeDrawing),
            "pdf" => Some(Self::Pdf),
            "other" => Some(Self::Other),
            _ => None,
        }
    }

    pub fn from_wire(doc_type: &str) -> Self {
        match doc_type.trim().to_ascii_uppercase().as_str() {
            "RICHTEXT" => Self::Memo,
            "EXCALIDRAW" => Self::Whiteboard,
            "OFFICE_TEXT" => Self::OfficeText,
            "OFFICE_SHEET" => Self::OfficeSheet,
            "OFFICE_SLIDES" => Self::OfficeSlides,
            "OFFICE_DRAWING" => Self::OfficeDrawing,
            "PDF" => Self::Pdf,
            _ => Self::Other,
        }
    }

    /// Maps GraphQL `(Document.engine, Document.docType)` into a natively openable `DocumentKind`.
    /// Returns `None` for unrecognized/non-native engine+type combinations.
    pub fn from_engine_and_type(engine: &str, doc_type: &str) -> Option<Self> {
        let eng = engine.trim().to_ascii_lowercase();
        let kind = Self::from_wire(doc_type);
        match kind {
            Self::Memo | Self::Whiteboard => (eng == "yjs").then_some(kind),
            Self::OfficeText | Self::OfficeSheet | Self::OfficeSlides | Self::OfficeDrawing => {
                Some(kind)
            }
            Self::Pdf => Some(Self::Pdf),
            Self::Other => None,
        }
    }

    pub const fn is_yjs_collab(self) -> bool {
        matches!(self, Self::Memo | Self::Whiteboard)
    }

    pub const fn is_office_wopi(self) -> bool {
        matches!(
            self,
            Self::OfficeText | Self::OfficeSheet | Self::OfficeSlides | Self::OfficeDrawing
        )
    }

    pub const fn is_pdf(self) -> bool {
        matches!(self, Self::Pdf)
    }

    pub const fn is_natively_openable(self) -> bool {
        !matches!(self, Self::Other)
    }

    pub const fn default_title(self) -> &'static str {
        match self {
            Self::Memo => "Memo",
            Self::Whiteboard => "Whiteboard",
            Self::OfficeText => "Document",
            Self::OfficeSheet => "Spreadsheet",
            Self::OfficeSlides => "Presentation",
            Self::OfficeDrawing => "Drawing",
            Self::Pdf => "PDF",
            Self::Other => "Document",
        }
    }
}

/// Unified document target resolved from Activity, Spaces, Continue Working, Chats, or links.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ResolvedDocumentTarget {
    pub id: DocumentId,
    pub kind: DocumentKind,
    pub title: String,
    pub url: Option<String>,
    pub preview_url: Option<String>,
    pub context: Option<String>,
    pub discussion_room_id: Option<RoomId>,
    pub can_read: bool,
    pub can_edit: bool,
    pub content_file_url: Option<String>,
    pub content_file_mime: Option<String>,
    pub content_file_size: Option<u64>,
}

/// Locally cached PDF document downloaded over authenticated `/api/files/{file}` for native rendering.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CachedPdfDocument {
    pub document_id: DocumentId,
    pub title: String,
    pub local_path: String,
    pub filename: String,
    pub size_bytes: u64,
    pub url: Option<String>,
    pub discussion_room_id: Option<RoomId>,
}

/// Unified destination returned by `resolve_alkemio_link(url)` for ANY clicked link in Chats,
/// Threads, Post Comments, Space Updates, Post bodies, DB `Link` records, Activity, or Push.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum AlkemioLinkTarget {
    Chat {
        room_id: RoomId,
    },
    Document {
        target: ResolvedDocumentTarget,
    },
    Post {
        space_id: Option<Uuid>,
        post_id: Uuid,
        title: Option<String>,
        url: Option<String>,
    },
    Space {
        space_id: Uuid,
        title: Option<String>,
        url: Option<String>,
    },
    ExternalUrl {
        url: String,
    },
}

/// Applies the experimental Spaces feature flag to a resolved Alkemio link target.
///
/// When `experimental_spaces_enabled` is `false`, `Space` and `Post` targets degrade cleanly to
/// `ExternalUrl` (opening in the user's browser) while `Chat`, `Document`, and `ExternalUrl`
/// targets continue opening normally.
pub fn apply_spaces_feature_gate_to_link_target(
    target: AlkemioLinkTarget,
    canonical_url: &str,
    experimental_spaces_enabled: bool,
) -> AlkemioLinkTarget {
    if experimental_spaces_enabled {
        return target;
    }
    match target {
        AlkemioLinkTarget::Space { url, .. } | AlkemioLinkTarget::Post { url, .. } => {
            let safe_url = url
                .as_deref()
                .map(str::trim)
                .filter(|raw| {
                    Url::parse(raw).ok().is_some_and(|parsed| {
                        matches!(parsed.scheme(), "https" | "http")
                            && parsed.username().is_empty()
                            && parsed.password().is_none()
                    })
                })
                .map(str::to_string)
                .unwrap_or_else(|| canonical_url.to_string());
            AlkemioLinkTarget::ExternalUrl { url: safe_url }
        }
        other => other,
    }
}

/// Result of fast local classification before issuing a GraphQL `resolve(url:)` call.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LocalUrlClassification {
    Chat(RoomId),
    SameOriginPath { path: String, canonical_url: String },
    External(String),
    Invalid,
}

/// Classifies a clicked URL against the authenticated deployment's origin without network I/O.
/// - Allows safe `mailto:` and `tel:` links directly as `External`.
/// - Rejects other non-http(s) schemes (`javascript:`, `data:`, `file:`) and credentialed URLs (`user:pass@`).
/// - Maps same-origin `/?chat=<uuid>` directly to `Chat`.
/// - Maps other same-origin non-root paths to `SameOriginPath` for GraphQL `resolve(url:)`.
/// - Maps other http(s) origins cleanly to `External`.
pub fn classify_local_alkemio_url(origin: &Url, raw_url: &str) -> LocalUrlClassification {
    let trimmed = raw_url.trim();
    if trimmed.is_empty() {
        return LocalUrlClassification::Invalid;
    }
    let parsed = match Url::parse(trimmed) {
        Ok(u) => u,
        Err(_) if trimmed.starts_with('/') => match origin.join(trimmed) {
            Ok(u) => u,
            Err(_) => return LocalUrlClassification::Invalid,
        },
        Err(_) => return LocalUrlClassification::Invalid,
    };
    if matches!(parsed.scheme(), "mailto" | "tel") {
        let rest = parsed.path().trim();
        return if rest.is_empty() {
            LocalUrlClassification::Invalid
        } else {
            LocalUrlClassification::External(parsed.to_string())
        };
    }
    if !matches!(parsed.scheme(), "https" | "http") {
        return LocalUrlClassification::Invalid;
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return LocalUrlClassification::Invalid;
    }
    if parsed.origin() != origin.origin() {
        return LocalUrlClassification::External(parsed.to_string());
    }
    if let Some((_, val)) = parsed.query_pairs().find(|(k, _)| k == "chat")
        && let Ok(uuid) = Uuid::parse_str(val.trim())
    {
        return LocalUrlClassification::Chat(RoomId(uuid));
    }
    let path = parsed.path().trim();
    if path.is_empty() || path == "/" {
        return LocalUrlClassification::External(parsed.to_string());
    }
    LocalUrlClassification::SameOriginPath {
        path: path.to_string(),
        canonical_url: parsed.to_string(),
    }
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn document_kind_wire_str_roundtrips_all_variants() {
        for kind in [
            DocumentKind::Memo,
            DocumentKind::Whiteboard,
            DocumentKind::OfficeText,
            DocumentKind::OfficeSheet,
            DocumentKind::OfficeSlides,
            DocumentKind::OfficeDrawing,
            DocumentKind::Pdf,
            DocumentKind::Other,
        ] {
            assert_eq!(DocumentKind::from_wire_str(kind.as_wire_str()), Some(kind));
        }
        assert_eq!(DocumentKind::from_wire_str("unknown"), None);
    }

    #[test]
    fn classify_local_alkemio_url_allows_mailto_tel_and_blocks_unsafe_schemes() {
        let origin = Url::parse("https://alkem.io").unwrap();
        assert_eq!(
            classify_local_alkemio_url(&origin, "mailto:team@example.org"),
            LocalUrlClassification::External("mailto:team@example.org".into())
        );
        assert_eq!(
            classify_local_alkemio_url(&origin, "tel:+31201234567"),
            LocalUrlClassification::External("tel:+31201234567".into())
        );
        assert_eq!(
            classify_local_alkemio_url(&origin, "mailto:"),
            LocalUrlClassification::Invalid
        );
        assert_eq!(
            classify_local_alkemio_url(&origin, "javascript:alert(1)"),
            LocalUrlClassification::Invalid
        );
        assert_eq!(
            classify_local_alkemio_url(&origin, "data:text/html,hi"),
            LocalUrlClassification::Invalid
        );
        assert_eq!(
            classify_local_alkemio_url(&origin, "file:///etc/passwd"),
            LocalUrlClassification::Invalid
        );
        assert_eq!(
            classify_local_alkemio_url(&origin, "https://user:pass@alkem.io/coastal"),
            LocalUrlClassification::Invalid
        );
    }

    #[test]
    fn apply_spaces_feature_gate_degrades_space_and_post_links_when_disabled() {
        let space_id = Uuid::new_v4();
        let post_id = Uuid::new_v4();
        let room_id = RoomId(Uuid::new_v4());
        let doc_id = DocumentId(Uuid::new_v4());

        let space_target = AlkemioLinkTarget::Space {
            space_id,
            title: Some("Coastal".into()),
            url: Some("https://alkem.io/coastal".into()),
        };
        assert_eq!(
            apply_spaces_feature_gate_to_link_target(
                space_target.clone(),
                "https://alkem.io/fallback",
                false
            ),
            AlkemioLinkTarget::ExternalUrl {
                url: "https://alkem.io/coastal".into()
            }
        );
        assert_eq!(
            apply_spaces_feature_gate_to_link_target(
                space_target.clone(),
                "https://alkem.io/fallback",
                true
            ),
            space_target
        );

        // Unsafe or missing target URL falls back to canonical_url.
        let post_unsafe = AlkemioLinkTarget::Post {
            space_id: Some(space_id),
            post_id,
            title: Some("Brief".into()),
            url: Some("javascript:alert(1)".into()),
        };
        assert_eq!(
            apply_spaces_feature_gate_to_link_target(
                post_unsafe,
                "https://alkem.io/coastal/posts/1",
                false
            ),
            AlkemioLinkTarget::ExternalUrl {
                url: "https://alkem.io/coastal/posts/1".into()
            }
        );

        // Chat and Document targets remain native even when Spaces is disabled.
        let chat = AlkemioLinkTarget::Chat { room_id };
        assert_eq!(
            apply_spaces_feature_gate_to_link_target(chat.clone(), "https://alkem.io/", false),
            chat
        );
        let doc = AlkemioLinkTarget::Document {
            target: ResolvedDocumentTarget {
                id: doc_id,
                kind: DocumentKind::Memo,
                title: "Notes".into(),
                url: Some("https://alkem.io/docs/notes".into()),
                preview_url: None,
                context: None,
                discussion_room_id: None,
                can_read: true,
                can_edit: true,
                content_file_url: None,
                content_file_mime: None,
                content_file_size: None,
            },
        };
        assert_eq!(
            apply_spaces_feature_gate_to_link_target(doc.clone(), "https://alkem.io/", false),
            doc
        );
    }
}
