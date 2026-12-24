// SPDX-License-Identifier: EUPL-1.2

use std::sync::Arc;

use alkemio_core::{CoreEvent, CoreEventReceiver, MemoSession};
use alkemio_domain::*;

use crate::{CppAlkemioClient, ffi::*, map_error, no_error};

impl From<DocumentKind> for CppDocumentKind {
    fn from(value: DocumentKind) -> Self {
        match value {
            DocumentKind::Memo => Self::Memo,
            DocumentKind::Whiteboard => Self::Whiteboard,
            DocumentKind::OfficeText => Self::OfficeText,
            DocumentKind::OfficeSheet => Self::OfficeSheet,
            DocumentKind::OfficeSlides => Self::OfficeSlides,
            DocumentKind::OfficeDrawing => Self::OfficeDrawing,
            DocumentKind::Pdf => Self::Pdf,
            DocumentKind::Other => Self::Other,
        }
    }
}

impl From<DocumentIntent> for CppDocumentIntent {
    fn from(value: DocumentIntent) -> Self {
        match value {
            DocumentIntent::Edit => Self::Edit,
            DocumentIntent::View => Self::View,
        }
    }
}

impl TryFrom<CppDocumentIntent> for DocumentIntent {
    type Error = DomainError;

    fn try_from(value: CppDocumentIntent) -> DomainResult<Self> {
        match value {
            CppDocumentIntent::Edit => Ok(Self::Edit),
            CppDocumentIntent::View => Ok(Self::View),
            _ => Err(invalid("invalid DocumentIntent")),
        }
    }
}

impl From<CollabPhase> for CppCollabPhase {
    fn from(value: CollabPhase) -> Self {
        match value {
            CollabPhase::Connecting => Self::Connecting,
            CollabPhase::Loading => Self::Loading,
            CollabPhase::Live => Self::Live,
            CollabPhase::Reconnecting => Self::Reconnecting,
            CollabPhase::Offline => Self::Offline,
            CollabPhase::Draining => Self::Draining,
            CollabPhase::Ended => Self::Ended,
            CollabPhase::Closed => Self::Closed,
        }
    }
}

impl From<CollabSaveState> for CppCollabSaveState {
    fn from(value: CollabSaveState) -> Self {
        match value {
            CollabSaveState::Unconfirmed => Self::Unconfirmed,
            CollabSaveState::Saving => Self::Saving,
            CollabSaveState::Saved => Self::Saved,
            CollabSaveState::Delayed => Self::Delayed,
        }
    }
}

impl From<CollabBanner> for CppCollabBanner {
    fn from(value: CollabBanner) -> Self {
        match value {
            CollabBanner::DocumentDeleted => Self::DocumentDeleted,
            CollabBanner::Unavailable => Self::Unavailable,
            CollabBanner::EditsNotSaved => Self::EditsNotSaved,
            CollabBanner::SizeLimit => Self::SizeLimit,
            CollabBanner::ContentRefused => Self::ContentRefused,
            CollabBanner::AccessChangedWithLocalEdits => Self::AccessChangedWithLocalEdits,
            CollabBanner::SingleEditor => Self::SingleEditor,
            CollabBanner::NoEditPermission => Self::NoEditPermission,
            CollabBanner::RoomFull => Self::RoomFull,
            CollabBanner::Offline => Self::Offline,
            CollabBanner::JournalRestored => Self::JournalRestored,
        }
    }
}

impl From<MemoNodeKind> for CppMemoNodeKind {
    fn from(value: MemoNodeKind) -> Self {
        match value {
            MemoNodeKind::Paragraph => Self::Paragraph,
            MemoNodeKind::Heading => Self::Heading,
            MemoNodeKind::CodeBlock => Self::CodeBlock,
            MemoNodeKind::Blockquote => Self::Blockquote,
            MemoNodeKind::BulletList => Self::BulletList,
            MemoNodeKind::OrderedList => Self::OrderedList,
            MemoNodeKind::ListItem => Self::ListItem,
            MemoNodeKind::TaskList => Self::TaskList,
            MemoNodeKind::TaskItem => Self::TaskItem,
            MemoNodeKind::Divider => Self::Divider,
            MemoNodeKind::Table => Self::Table,
            MemoNodeKind::TableRow => Self::TableRow,
            MemoNodeKind::TableCell => Self::TableCell,
            MemoNodeKind::TableHeader => Self::TableHeader,
            MemoNodeKind::Image => Self::Image,
            MemoNodeKind::HardBreak => Self::HardBreak,
            MemoNodeKind::Embed => Self::Embed,
            MemoNodeKind::Text => Self::Text,
            MemoNodeKind::Unsupported => Self::Unsupported,
        }
    }
}

impl TryFrom<CppMemoNodeKind> for MemoNodeKind {
    type Error = DomainError;

    fn try_from(value: CppMemoNodeKind) -> DomainResult<Self> {
        match value {
            CppMemoNodeKind::Paragraph => Ok(Self::Paragraph),
            CppMemoNodeKind::Heading => Ok(Self::Heading),
            CppMemoNodeKind::CodeBlock => Ok(Self::CodeBlock),
            CppMemoNodeKind::Blockquote => Ok(Self::Blockquote),
            CppMemoNodeKind::BulletList => Ok(Self::BulletList),
            CppMemoNodeKind::OrderedList => Ok(Self::OrderedList),
            CppMemoNodeKind::ListItem => Ok(Self::ListItem),
            CppMemoNodeKind::TaskList => Ok(Self::TaskList),
            CppMemoNodeKind::TaskItem => Ok(Self::TaskItem),
            CppMemoNodeKind::Divider => Ok(Self::Divider),
            CppMemoNodeKind::Table => Ok(Self::Table),
            CppMemoNodeKind::TableRow => Ok(Self::TableRow),
            CppMemoNodeKind::TableCell => Ok(Self::TableCell),
            CppMemoNodeKind::TableHeader => Ok(Self::TableHeader),
            CppMemoNodeKind::Image => Ok(Self::Image),
            CppMemoNodeKind::HardBreak => Ok(Self::HardBreak),
            CppMemoNodeKind::Embed => Ok(Self::Embed),
            CppMemoNodeKind::Text => Ok(Self::Text),
            CppMemoNodeKind::Unsupported => Ok(Self::Unsupported),
            _ => Err(invalid("invalid MemoNodeKind")),
        }
    }
}

impl From<MemoMarkKind> for CppMemoMarkKind {
    fn from(value: MemoMarkKind) -> Self {
        match value {
            MemoMarkKind::Bold => Self::Bold,
            MemoMarkKind::Italic => Self::Italic,
            MemoMarkKind::Underline => Self::Underline,
            MemoMarkKind::Strike => Self::Strike,
            MemoMarkKind::Code => Self::Code,
            MemoMarkKind::Highlight => Self::Highlight,
            MemoMarkKind::Link => Self::Link,
        }
    }
}

impl TryFrom<CppMemoMarkKind> for MemoMarkKind {
    type Error = DomainError;

    fn try_from(value: CppMemoMarkKind) -> DomainResult<Self> {
        match value {
            CppMemoMarkKind::Bold => Ok(Self::Bold),
            CppMemoMarkKind::Italic => Ok(Self::Italic),
            CppMemoMarkKind::Underline => Ok(Self::Underline),
            CppMemoMarkKind::Strike => Ok(Self::Strike),
            CppMemoMarkKind::Code => Ok(Self::Code),
            CppMemoMarkKind::Highlight => Ok(Self::Highlight),
            CppMemoMarkKind::Link => Ok(Self::Link),
            _ => Err(invalid("invalid MemoMarkKind")),
        }
    }
}

impl From<Option<u32>> for CppOptionalU32 {
    fn from(value: Option<u32>) -> Self {
        match value {
            Some(value) => Self {
                has_value: true,
                value,
            },
            None => Self {
                has_value: false,
                value: Default::default(),
            },
        }
    }
}

impl From<Option<i32>> for CppOptionalI32 {
    fn from(value: Option<i32>) -> Self {
        match value {
            Some(value) => Self {
                has_value: true,
                value,
            },
            None => Self {
                has_value: false,
                value: Default::default(),
            },
        }
    }
}

impl From<Option<bool>> for CppOptionalBool {
    fn from(value: Option<bool>) -> Self {
        match value {
            Some(value) => Self {
                has_value: true,
                value,
            },
            None => Self {
                has_value: false,
                value: Default::default(),
            },
        }
    }
}

impl From<Option<String>> for CppOptionalString {
    fn from(value: Option<String>) -> Self {
        match value {
            Some(value) => Self {
                has_value: true,
                value,
            },
            None => Self {
                has_value: false,
                value: Default::default(),
            },
        }
    }
}

impl From<Option<CollabBanner>> for CppOptionalCollabBanner {
    fn from(value: Option<CollabBanner>) -> Self {
        match value {
            Some(value) => Self {
                has_value: true,
                value: value.into(),
            },
            None => Self {
                has_value: false,
                value: CppCollabBanner::Unavailable,
            },
        }
    }
}

impl From<Option<MemoNodeKind>> for CppOptionalMemoNodeKind {
    fn from(value: Option<MemoNodeKind>) -> Self {
        match value {
            Some(value) => Self {
                has_value: true,
                value: value.into(),
            },
            None => Self {
                has_value: false,
                value: CppMemoNodeKind::Unsupported,
            },
        }
    }
}

impl From<Option<MemoSelection>> for CppOptionalMemoSelection {
    fn from(value: Option<MemoSelection>) -> Self {
        match value {
            Some(value) => Self {
                has_value: true,
                value: value.into(),
            },
            None => Self {
                has_value: false,
                value: CppMemoSelection {
                    anchor: CppMemoPoint::default(),
                    head: CppMemoPoint::default(),
                },
            },
        }
    }
}

impl From<DocumentCan> for CppDocumentCan {
    fn from(value: DocumentCan) -> Self {
        Self {
            read: value.read,
            edit: value.edit,
            rename: value.rename,
            can_delete: value.delete,
            share: value.share,
            sign: value.sign,
        }
    }
}

impl From<CollabIdentity> for CppCollabIdentity {
    fn from(value: CollabIdentity) -> Self {
        Self {
            name: value.name,
            color: value.color,
        }
    }
}

impl From<CppCollabIdentity> for CollabIdentity {
    fn from(value: CppCollabIdentity) -> Self {
        Self {
            name: value.name,
            color: value.color,
        }
    }
}

impl From<CollabStatus> for CppCollabStatus {
    fn from(value: CollabStatus) -> Self {
        Self {
            phase: value.phase.into(),
            save: value.save.into(),
            banner: value.banner.into(),
            editable: value.editable,
            view_only: value.view_only,
            has_unsaved_edits: value.has_unsaved_edits,
            users: value.users,
        }
    }
}

impl From<MemoPoint> for CppMemoPoint {
    fn from(value: MemoPoint) -> Self {
        Self {
            segment: value.segment,
            cell: value.cell.into(),
            offset: value.offset,
        }
    }
}

impl From<CppMemoPoint> for MemoPoint {
    fn from(value: CppMemoPoint) -> Self {
        Self {
            segment: value.segment,
            cell: value.cell.has_value.then_some(value.cell.value),
            offset: value.offset,
        }
    }
}

impl From<MemoSelection> for CppMemoSelection {
    fn from(value: MemoSelection) -> Self {
        Self {
            anchor: value.anchor.into(),
            head: value.head.into(),
        }
    }
}

impl From<CppMemoSelection> for MemoSelection {
    fn from(value: CppMemoSelection) -> Self {
        Self {
            anchor: value.anchor.into(),
            head: value.head.into(),
        }
    }
}

impl From<Collaborator> for CppCollaborator {
    fn from(value: Collaborator) -> Self {
        Self {
            client_id: value.client_id,
            name: value.name,
            color: value.color,
            selection: value.selection.into(),
        }
    }
}

impl From<MemoMark> for CppMemoMark {
    fn from(value: MemoMark) -> Self {
        Self {
            kind: value.kind.into(),
            href: value.href.into(),
        }
    }
}

impl TryFrom<CppMemoMark> for MemoMark {
    type Error = DomainError;

    fn try_from(value: CppMemoMark) -> DomainResult<Self> {
        Ok(Self {
            kind: value.kind.try_into()?,
            href: value.href.has_value.then_some(value.href.value),
        })
    }
}

impl From<MemoAttributes> for CppMemoAttributes {
    fn from(value: MemoAttributes) -> Self {
        Self {
            level: value.level.into(),
            start: value.start.into(),
            checked: value.checked.into(),
            language: value.language.into(),
            src: value.src.into(),
            alt: value.alt.into(),
            title: value.title.into(),
            width: value.width.into(),
            height: value.height.into(),
            colspan: value.colspan.into(),
            rowspan: value.rowspan.into(),
            colwidth: value.colwidth,
        }
    }
}

impl From<CppMemoAttributes> for MemoAttributes {
    fn from(value: CppMemoAttributes) -> Self {
        Self {
            level: value.level.has_value.then_some(value.level.value),
            start: value.start.has_value.then_some(value.start.value),
            checked: value.checked.has_value.then_some(value.checked.value),
            language: value.language.has_value.then_some(value.language.value),
            src: value.src.has_value.then_some(value.src.value),
            alt: value.alt.has_value.then_some(value.alt.value),
            title: value.title.has_value.then_some(value.title.value),
            width: value.width.has_value.then_some(value.width.value),
            height: value.height.has_value.then_some(value.height.value),
            colspan: value.colspan.has_value.then_some(value.colspan.value),
            rowspan: value.rowspan.has_value.then_some(value.rowspan.value),
            colwidth: value.colwidth,
        }
    }
}

impl From<MemoRun> for CppMemoRun {
    fn from(value: MemoRun) -> Self {
        Self {
            text: value.text,
            marks: value.marks.into_iter().map(Into::into).collect(),
            attachment: value.attachment.into(),
            attributes: value.attributes.into(),
        }
    }
}

impl TryFrom<CppMemoRun> for MemoRun {
    type Error = DomainError;

    fn try_from(value: CppMemoRun) -> DomainResult<Self> {
        Ok(Self {
            text: value.text,
            marks: value
                .marks
                .into_iter()
                .map(TryInto::try_into)
                .collect::<DomainResult<_>>()?,
            attachment: value
                .attachment
                .has_value
                .then(|| value.attachment.value.try_into())
                .transpose()?,
            attributes: value.attributes.into(),
        })
    }
}

impl From<MemoListLevel> for CppMemoListLevel {
    fn from(value: MemoListLevel) -> Self {
        Self {
            kind: value.kind.into(),
            index: value.index,
            start: value.start,
            checked: value.checked.into(),
        }
    }
}

impl From<MemoParagraph> for CppMemoParagraph {
    fn from(value: MemoParagraph) -> Self {
        Self {
            path: value.path,
            kind: value.kind.into(),
            attributes: value.attributes.into(),
            start: value.start,
            end: value.end,
            list: value.list.into_iter().map(Into::into).collect(),
            show_marker: value.show_marker,
            quote_depth: value.quote_depth,
            runs: value.runs.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<MemoFlow> for CppMemoFlow {
    fn from(value: MemoFlow) -> Self {
        Self {
            text: value.text,
            paragraphs: value.paragraphs.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<MemoCell> for CppMemoCell {
    fn from(value: MemoCell) -> Self {
        Self {
            path: value.path,
            row: value.row,
            column: value.column,
            header: value.header,
            attributes: value.attributes.into(),
            flow: value.flow.into(),
        }
    }
}

impl From<MemoSnapshot> for CppMemoSnapshot {
    fn from(value: MemoSnapshot) -> Self {
        Self {
            revision: value.revision,
            segments: value.segments.into_iter().map(Into::into).collect(),
            collaborators: value.collaborators.into_iter().map(Into::into).collect(),
            can_undo: value.can_undo,
            can_redo: value.can_redo,
        }
    }
}

impl From<MemoChanges> for CppMemoChanges {
    fn from(value: MemoChanges) -> Self {
        Self {
            revision: value.revision,
            patches: value.patches.into_iter().map(Into::into).collect(),
            can_undo: value.can_undo,
            can_redo: value.can_redo,
        }
    }
}

impl From<MemoNode> for CppMemoNode {
    fn from(value: MemoNode) -> Self {
        Self {
            depth: value.depth,
            kind: value.kind.into(),
            attributes: value.attributes.into(),
            runs: value.runs.into_iter().map(Into::into).collect(),
        }
    }
}

impl TryFrom<CppMemoNode> for MemoNode {
    type Error = DomainError;

    fn try_from(value: CppMemoNode) -> DomainResult<Self> {
        Ok(Self {
            depth: value.depth,
            kind: value.kind.try_into()?,
            attributes: value.attributes.into(),
            runs: value
                .runs
                .into_iter()
                .map(TryInto::try_into)
                .collect::<DomainResult<_>>()?,
        })
    }
}

impl Default for CppMemoPoint {
    fn default() -> Self {
        MemoPoint {
            segment: 0,
            cell: None,
            offset: 0,
        }
        .into()
    }
}

impl From<MemoSegment> for CppMemoSegment {
    fn from(segment: MemoSegment) -> Self {
        match segment {
            MemoSegment::Flow { flow } => Self {
                kind: CppMemoSegmentKind::Flow,
                flow: flow.into(),
                path: vec![],
                cells: vec![],
            },
            MemoSegment::Table { path, cells } => Self {
                kind: CppMemoSegmentKind::Table,
                flow: MemoFlow::default().into(),
                path,
                cells: cells.into_iter().map(Into::into).collect(),
            },
        }
    }
}

impl From<MemoPatch> for CppMemoPatch {
    fn from(patch: MemoPatch) -> Self {
        let mut result = Self {
            kind: CppMemoPatchKind::ReplaceSegments,
            start: 0,
            delete_count: 0,
            segments: vec![],
            cell: None.into(),
            paragraph_index: 0,
            paragraph: vec![],
            collaborators: vec![],
        };
        match patch {
            MemoPatch::ReplaceSegments {
                start,
                delete,
                segments,
            } => {
                result.start = start;
                result.delete_count = delete;
                result.segments = segments.into_iter().map(Into::into).collect();
            }
            MemoPatch::ReplaceParagraph {
                segment,
                cell,
                paragraph,
                value,
            } => {
                result.kind = CppMemoPatchKind::ReplaceParagraph;
                result.start = segment;
                result.cell = cell.into();
                result.paragraph_index = paragraph;
                result.paragraph = vec![(*value).into()];
            }
            MemoPatch::Collaborators { collaborators } => {
                result.kind = CppMemoPatchKind::Collaborators;
                result.collaborators = collaborators.into_iter().map(Into::into).collect();
            }
        }
        result
    }
}

impl From<Option<DocumentInfo>> for CppDocumentInfo {
    fn from(info: Option<DocumentInfo>) -> Self {
        match info {
            Some(info) => Self {
                found: true,
                id: info.card.id.0.to_string(),
                kind: info.card.kind.into(),
                title: info.card.title,
                url: info.card.url.into(),
                preview_url: info.card.preview_url.into(),
                context: info.card.context.into(),
                can: info.can.into(),
                updated_at: info.updated_at,
                draft_expires_at: info.draft_expires_at.into(),
            },
            None => Self {
                found: false,
                id: String::new(),
                kind: CppDocumentKind::Memo,
                title: String::new(),
                url: None.into(),
                preview_url: None.into(),
                context: None.into(),
                can: CppDocumentCan {
                    read: false,
                    edit: false,
                    rename: false,
                    can_delete: false,
                    share: false,
                    sign: false,
                },
                updated_at: String::new(),
                draft_expires_at: None.into(),
            },
        }
    }
}

fn invalid(message: &str) -> DomainError {
    DomainError::InvalidId(message.into())
}

pub(crate) fn document_id(id: &str) -> DomainResult<DocumentId> {
    uuid::Uuid::parse_str(id)
        .map(DocumentId)
        .map_err(|_| invalid("invalid document identifier"))
}

pub struct CppDocumentEvents(Option<tokio::sync::Mutex<CoreEventReceiver>>);

pub struct CppMemoSession(Option<Arc<MemoSession>>);

pub(crate) fn value_or_error<T>(
    result: DomainResult<T>,
    empty: impl FnOnce() -> T,
) -> (T, CppError) {
    match result {
        Ok(value) => (value, no_error()),
        Err(error) => (empty(), map_error(error)),
    }
}

impl From<DomainResult<()>> for CppUnitResult {
    fn from(result: DomainResult<()>) -> Self {
        Self {
            error: result.err().map_or_else(no_error, map_error),
        }
    }
}

impl CppAlkemioClient {
    pub fn subscribe_document_events(&self) -> CppDocumentEventsResult {
        let (receiver, error) = value_or_error(self.engine.try_subscribe().map(Some), || None);
        CppDocumentEventsResult {
            events: Box::new(CppDocumentEvents(receiver.map(tokio::sync::Mutex::new))),
            error,
        }
    }

    pub fn wait_document_change(
        &self,
        events: &CppDocumentEvents,
        timeout_ms: u32,
    ) -> CppDocumentChange {
        use tokio::sync::broadcast::error::RecvError;
        let closed = || CppDocumentChange {
            session: None.into(),
            refresh_all: false,
            closed: true,
        };
        let Some(events) = &events.0 else {
            return closed();
        };
        let mut shutdown = self.shutdown_tx.subscribe();
        self.rt.block_on(async {
            let read = async {
                let mut events = events.lock().await;
                loop {
                    match events.recv().await {
                        Ok(CoreEvent::DocumentChanged { session_id }) => {
                            return CppDocumentChange {
                                session: Some(session_id.to_string()).into(), refresh_all: false, closed: false,
                            };
                        }
                        Err(RecvError::Lagged(_)) => return CppDocumentChange {
                            session: None.into(), refresh_all: true, closed: false,
                        },
                        Err(RecvError::Closed) => return closed(),
                        _ => {}
                    }
                }
            };
            tokio::select! {
                biased;
                _ = shutdown.wait_for(|&stop| stop) => closed(),
                result = tokio::time::timeout(std::time::Duration::from_millis(u64::from(timeout_ms)), read) => {
                    result.unwrap_or_else(|_| CppDocumentChange { session: None.into(), refresh_all: false, closed: false })
                }
            }
        })
    }

    pub fn document_info(&self, id: &str) -> CppDocumentInfoResult {
        let result = document_id(id).and_then(|id| self.rt.block_on(self.engine.document_info(id)));
        let (value, error) = value_or_error(result, || None);
        CppDocumentInfoResult {
            value: value.into(),
            error,
        }
    }

    pub fn resolve_document_link(&self, url: &str) -> CppDocumentInfoResult {
        let result = self.rt.block_on(self.engine.resolve_document_link(url));
        let (value, error) = value_or_error(result, || None);
        CppDocumentInfoResult {
            value: value.into(),
            error,
        }
    }

    pub fn rename_document(&self, id: &str, title: &str) -> CppUnitResult {
        document_id(id)
            .and_then(|id| self.rt.block_on(self.engine.rename_document(id, title)))
            .into()
    }

    pub fn delete_document(&self, id: &str) -> CppUnitResult {
        document_id(id)
            .and_then(|id| self.rt.block_on(self.engine.delete_document(id)))
            .into()
    }

    pub fn open_memo(
        &self,
        id: &str,
        intent: CppDocumentIntent,
        identity: CppCollabIdentity,
    ) -> CppMemoOpenResult {
        let result = self.rt.block_on(async {
            self.engine
                .open_memo(document_id(id)?, intent.try_into()?, identity.into())
                .await
        });
        let (session, error) = value_or_error(result.map(Some), || None);
        CppMemoOpenResult {
            memo: Box::new(CppMemoSession(session)),
            error,
        }
    }

    pub fn persist_memo(&self, memo: &CppMemoSession) -> CppUnitResult {
        memo.window()
            .and_then(|window| self.rt.block_on(window.persist()))
            .into()
    }

    pub fn export_memo_pdf(&self, memo: &CppMemoSession) -> CppMemoPdfResult {
        let result = memo
            .window()
            .and_then(|window| self.rt.block_on(window.export_pdf()));
        let (value, error) = value_or_error(result, Vec::new);
        CppMemoPdfResult { value, error }
    }
}

impl CppMemoSession {
    fn window(&self) -> DomainResult<&MemoSession> {
        self.0
            .as_deref()
            .ok_or_else(|| DomainError::Unavailable("the memo window did not open".into()))
    }

    fn command(&self, revision: u64, command: MemoCommand) -> CppUnitResult {
        self.window()
            .and_then(|window| window.command(revision, command))
            .into()
    }

    pub fn session_id(&self) -> String {
        self.0
            .as_ref()
            .map_or_else(String::new, |window| window.id().to_string())
    }

    pub fn document_id(&self) -> String {
        self.0
            .as_ref()
            .map_or_else(String::new, |window| window.document_id().0.to_string())
    }

    pub fn status(&self) -> CppCollabStatusResult {
        let (value, error) = value_or_error(self.window().and_then(MemoSession::status), || {
            CollabStatus {
                phase: CollabPhase::Closed,
                save: CollabSaveState::Unconfirmed,
                banner: None,
                editable: false,
                view_only: false,
                has_unsaved_edits: false,
                users: 0,
            }
        });
        CppCollabStatusResult {
            value: value.into(),
            error,
        }
    }

    pub fn snapshot(&self) -> CppMemoSnapshotResult {
        let (value, error) = value_or_error(
            self.window().and_then(MemoSession::snapshot),
            MemoSnapshot::default,
        );
        CppMemoSnapshotResult {
            value: value.into(),
            error,
        }
    }

    pub fn take_changes(&self) -> CppMemoChangesResult {
        let (value, error) =
            value_or_error(self.window().and_then(MemoSession::take_changes), || {
                MemoChanges {
                    revision: 0,
                    patches: vec![],
                    can_undo: false,
                    can_redo: false,
                }
            });
        CppMemoChangesResult {
            value: value.into(),
            error,
        }
    }

    pub fn replace(&self, revision: u64, range: CppMemoSelection, text: String) -> CppUnitResult {
        self.command(
            revision,
            MemoCommand::Replace {
                range: range.into(),
                text,
            },
        )
    }

    pub fn format(
        &self,
        revision: u64,
        range: CppMemoSelection,
        mark: CppMemoMark,
        enabled: bool,
    ) -> CppUnitResult {
        match mark.try_into() {
            Ok(mark) => self.command(
                revision,
                MemoCommand::Format {
                    range: range.into(),
                    mark,
                    enabled,
                },
            ),
            Err(error) => Err(error).into(),
        }
    }

    pub fn split(&self, revision: u64, point: CppMemoPoint) -> CppUnitResult {
        self.command(
            revision,
            MemoCommand::Split {
                point: point.into(),
            },
        )
    }

    pub fn splice(
        &self,
        revision: u64,
        parent: Vec<u32>,
        index: u32,
        delete: u32,
        nodes: Vec<CppMemoNode>,
    ) -> CppUnitResult {
        match nodes
            .into_iter()
            .map(TryInto::try_into)
            .collect::<DomainResult<_>>()
        {
            Ok(nodes) => self.command(
                revision,
                MemoCommand::Splice {
                    parent,
                    index,
                    delete,
                    nodes,
                },
            ),
            Err(error) => Err(error).into(),
        }
    }

    pub fn undo(&self, revision: u64) -> CppUnitResult {
        self.command(revision, MemoCommand::Undo)
    }

    pub fn redo(&self, revision: u64) -> CppUnitResult {
        self.command(revision, MemoCommand::Redo)
    }

    pub fn set_selection(
        &self,
        revision: u64,
        selection: CppOptionalMemoSelection,
    ) -> CppUnitResult {
        self.window()
            .and_then(|window| {
                window.set_selection(
                    revision,
                    selection.has_value.then(|| selection.value.into()),
                )
            })
            .into()
    }

    pub fn retry(&self) -> CppUnitResult {
        self.window().and_then(MemoSession::retry).into()
    }

    pub fn reload_saved(&self) -> CppUnitResult {
        self.window().and_then(MemoSession::reload_saved).into()
    }

    pub fn export_markdown(&self) -> CppStringResult {
        let (value, error) = value_or_error(
            self.window().and_then(MemoSession::export_markdown),
            String::new,
        );
        CppStringResult { value, error }
    }

    pub fn park(&self) -> CppUnitResult {
        self.window().map(MemoSession::park).into()
    }

    pub fn close(&self) -> CppUnitResult {
        self.window().and_then(MemoSession::close).into()
    }
}
