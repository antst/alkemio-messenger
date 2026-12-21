// SPDX-License-Identifier: EUPL-1.2

use alkemio_core::WhiteboardSession;
use alkemio_domain::*;
use std::sync::Arc;

use crate::{
    CppAlkemioClient,
    collab::{document_id, value_or_error},
    ffi::*,
};

impl From<CppBoardRect> for BoardRect {
    fn from(v: CppBoardRect) -> Self {
        Self {
            x: v.x,
            y: v.y,
            width: v.width,
            height: v.height,
        }
    }
}
impl From<BoardRect> for CppBoardRect {
    fn from(v: BoardRect) -> Self {
        Self {
            x: v.x,
            y: v.y,
            width: v.width,
            height: v.height,
        }
    }
}
impl From<Option<BoardRect>> for CppOptionalBoardRect {
    fn from(v: Option<BoardRect>) -> Self {
        Self {
            has_value: v.is_some(),
            value: v.unwrap_or_default().into(),
        }
    }
}
impl From<Option<u64>> for CppOptionalU64 {
    fn from(v: Option<u64>) -> Self {
        Self {
            has_value: v.is_some(),
            value: v.unwrap_or_default(),
        }
    }
}
impl From<BoardPoint> for CppBoardPoint {
    fn from(v: BoardPoint) -> Self {
        Self { x: v.x, y: v.y }
    }
}
impl From<BoardDrawItem> for CppBoardDrawItem {
    fn from(v: BoardDrawItem) -> Self {
        Self {
            id: v.id,
            epoch: v.epoch,
            x: v.x,
            y: v.y,
            width: v.width,
            height: v.height,
            angle: v.angle,
            bounds: v.bounds.into(),
            opacity: v.opacity,
            clip: v.clip.into(),
            layer: match v.layer {
                BoardLayer::Base => CppBoardLayer::Base,
                BoardLayer::Lifted => CppBoardLayer::Lifted,
            },
            ops: v.ops,
        }
    }
}
impl From<BoardFrameInfo> for CppBoardFrameInfo {
    fn from(v: BoardFrameInfo) -> Self {
        Self {
            id: v.id,
            name: v.name,
            x: v.x,
            y: v.y,
            width: v.width,
            height: v.height,
        }
    }
}
impl From<BoardCursor> for CppBoardCursor {
    fn from(v: BoardCursor) -> Self {
        Self {
            client_id: v.client_id,
            display_name: v.display_name,
            color: v.color,
            x: v.x,
            y: v.y,
            button: match v.button {
                BoardPointerButton::Up => CppBoardPointerButton::Up,
                BoardPointerButton::Down => CppBoardPointerButton::Down,
            },
            tool: match v.tool {
                BoardPointerTool::Pointer => CppBoardPointerTool::Pointer,
                BoardPointerTool::Laser => CppBoardPointerTool::Laser,
            },
            viewport_bounds: v.viewport_bounds.into(),
            is_followed: v.is_followed,
            selected_element_ids: v.selected_element_ids,
        }
    }
}
impl From<BoardLaserTrail> for CppBoardLaserTrail {
    fn from(v: BoardLaserTrail) -> Self {
        Self {
            client_id: v.client_id,
            color: v.color,
            points: v.points.into_iter().map(Into::into).collect(),
        }
    }
}
impl From<BoardTimer> for CppBoardTimer {
    fn from(v: BoardTimer) -> Self {
        Self {
            started_by: v.started_by,
            remaining_seconds: v.remaining_seconds,
        }
    }
}
impl From<BoardOverlay> for CppBoardOverlay {
    fn from(v: BoardOverlay) -> Self {
        Self {
            cursors: v.cursors.into_iter().map(Into::into).collect(),
            laser_trails: v.laser_trails.into_iter().map(Into::into).collect(),
            has_timer: v.timer.is_some(),
            timer: v.timer.map(Into::into).unwrap_or_default(),
            frame_labels: v.frame_labels.into_iter().map(Into::into).collect(),
            presenter: v.presenter.into(),
        }
    }
}
impl From<BoardAssetRequest> for CppBoardAssetRequest {
    fn from(v: BoardAssetRequest) -> Self {
        Self {
            file_id: v.file_id,
            storage_id: v.storage_id,
            size: match v.size {
                BoardImageSize::Card => CppBoardImageSize::Card,
                BoardImageSize::Screen => CppBoardImageSize::Screen,
                BoardImageSize::Original => CppBoardImageSize::Original,
            },
        }
    }
}
impl From<BoardEffect> for CppBoardEffect {
    fn from(v: BoardEffect) -> Self {
        match v {
            BoardEffect::Reaction {
                emoji,
                x,
                y,
                sender_name,
                color,
            } => Self {
                kind: CppBoardEffectKind::Reaction,
                emoji,
                x,
                y,
                sender_name,
                color,
            },
            BoardEffect::TimerChanged => Self {
                kind: CppBoardEffectKind::TimerChanged,
                emoji: String::new(),
                x: 0.0,
                y: 0.0,
                sender_name: String::new(),
                color: String::new(),
            },
        }
    }
}
impl From<BoardFrame> for CppBoardFrame {
    fn from(v: BoardFrame) -> Self {
        Self {
            rev: v.rev,
            full: v.full,
            upserts: v.upserts.into_iter().map(Into::into).collect(),
            removes: v.removes,
            has_order: v.order.is_some(),
            order: v.order.unwrap_or_default(),
            background_color: v.background_color,
            scene_bounds: v.scene_bounds.into(),
            frames: v.frames.into_iter().map(Into::into).collect(),
            has_overlay: v.overlay.is_some(),
            overlay: v.overlay.map(Into::into).unwrap_or_default(),
            camera_request: v
                .camera_request
                .map(
                    |BoardCameraRequest::FitRect { rect }| CppBoardCameraRequest {
                        has_value: true,
                        fit_rect: rect.into(),
                    },
                )
                .unwrap_or_default(),
            effects: v.effects.into_iter().map(Into::into).collect(),
            asset_requests: v.asset_requests.into_iter().map(Into::into).collect(),
        }
    }
}

pub struct CppBoardSession {
    window: Option<Arc<WhiteboardSession>>,
    runtime: tokio::runtime::Handle,
}

impl CppAlkemioClient {
    pub fn open_whiteboard(&self, id: &str, intent: CppDocumentIntent) -> CppBoardOpenResult {
        let result = self.rt.block_on(async {
            self.engine
                .open_whiteboard(document_id(id)?, intent.try_into()?)
                .await
        });
        self.board_result(result)
    }
    pub fn open_whiteboard_with_identity(
        &self,
        id: &str,
        intent: CppDocumentIntent,
        identity: CppCollabIdentity,
    ) -> CppBoardOpenResult {
        let result = self.rt.block_on(async {
            self.engine
                .open_whiteboard_with_identity(
                    document_id(id)?,
                    intent.try_into()?,
                    identity.into(),
                )
                .await
        });
        self.board_result(result)
    }
    fn board_result(&self, result: DomainResult<Arc<WhiteboardSession>>) -> CppBoardOpenResult {
        let (window, error) = value_or_error(result.map(Some), || None);
        CppBoardOpenResult {
            board: Box::new(CppBoardSession {
                window,
                runtime: self.rt.handle().clone(),
            }),
            error,
        }
    }
}

impl CppBoardSession {
    fn window(&self) -> DomainResult<&WhiteboardSession> {
        self.window
            .as_deref()
            .ok_or_else(|| DomainError::Unavailable("the whiteboard window did not open".into()))
    }
    pub fn session_id(&self) -> String {
        self.window()
            .map_or_else(|_| String::new(), |w| w.id().to_string())
    }
    pub fn document_id(&self) -> String {
        self.window()
            .map_or_else(|_| String::new(), |w| w.document_id().0.to_string())
    }
    pub fn status(&self) -> CppCollabStatusResult {
        let (value, error) =
            value_or_error(self.window().and_then(WhiteboardSession::status), || {
                CollabStatus {
                    phase: CollabPhase::Closed,
                    save: CollabSaveState::Unconfirmed,
                    banner: None,
                    editable: false,
                    view_only: true,
                    has_unsaved_edits: false,
                    users: 0,
                }
            });
        CppCollabStatusResult {
            value: value.into(),
            error,
        }
    }
    pub fn take_frame(&self, since: CppOptionalU64) -> CppBoardFrameResult {
        let (value, error) = value_or_error(
            self.window()
                .and_then(|w| w.take_frame(since.has_value.then_some(since.value))),
            BoardFrame::default,
        );
        CppBoardFrameResult {
            value: value.into(),
            error,
        }
    }
    pub fn set_viewport(&self, rect: CppBoardRect) -> CppUnitResult {
        self.window()
            .and_then(|w| w.set_viewport(rect.into()))
            .into()
    }
    pub fn set_pointer(
        &self,
        point: CppOptionalBoardPoint,
        button: CppBoardPointerButton,
        tool: CppBoardPointerTool,
    ) -> CppUnitResult {
        self.window()
            .and_then(|w| {
                let button = match button {
                    CppBoardPointerButton::Up => BoardPointerButton::Up,
                    CppBoardPointerButton::Down => BoardPointerButton::Down,
                    _ => {
                        return Err(DomainError::InvalidConfig(
                            "invalid board pointer button".into(),
                        ));
                    }
                };
                let tool = match tool {
                    CppBoardPointerTool::Pointer => BoardPointerTool::Pointer,
                    CppBoardPointerTool::Laser => BoardPointerTool::Laser,
                    _ => {
                        return Err(DomainError::InvalidConfig(
                            "invalid board pointer tool".into(),
                        ));
                    }
                };
                w.set_pointer(
                    point.has_value.then_some(BoardPoint {
                        x: point.value.x,
                        y: point.value.y,
                    }),
                    button,
                    tool,
                )
            })
            .into()
    }
    pub fn follow(&self, id: CppOptionalU64) -> CppUnitResult {
        self.window()
            .and_then(|w| w.follow(id.has_value.then_some(id.value)))
            .into()
    }
    pub fn fit_scene(&self) -> CppUnitResult {
        self.window().and_then(WhiteboardSession::fit_scene).into()
    }
    pub fn fit_frame(&self, id: &str) -> CppUnitResult {
        self.window().and_then(|w| w.fit_frame(id)).into()
    }
    pub fn export_svg(&self, id: CppOptionalString) -> CppStringResult {
        let (value, error) = value_or_error(
            self.window()
                .and_then(|w| w.export_svg(id.has_value.then_some(id.value.as_str()))),
            String::new,
        );
        CppStringResult { value, error }
    }
    pub fn export_pdf(&self, id: CppOptionalString) -> CppBoardPdfResult {
        let (value, error) = value_or_error(
            self.window().and_then(|w| {
                self.runtime
                    .block_on(w.export_pdf(id.has_value.then_some(id.value.as_str())))
            }),
            Vec::new,
        );
        CppBoardPdfResult { value, error }
    }
    pub fn resolve_asset(&self, storage_id: &str, size: CppBoardImageSize) -> CppStringResult {
        let result = self.window().and_then(|w| {
            let size = match size {
                CppBoardImageSize::Card => BoardImageSize::Card,
                CppBoardImageSize::Screen => BoardImageSize::Screen,
                CppBoardImageSize::Original => BoardImageSize::Original,
                _ => {
                    return Err(DomainError::InvalidConfig(
                        "invalid board image size".into(),
                    ));
                }
            };
            self.runtime.block_on(w.resolve_asset(storage_id, size))
        });
        let (value, error) = value_or_error(result, String::new);
        CppStringResult { value, error }
    }
    pub fn park(&self) -> CppUnitResult {
        self.window().and_then(WhiteboardSession::park).into()
    }
    pub fn retry(&self) -> CppUnitResult {
        self.window().and_then(WhiteboardSession::retry).into()
    }
    pub fn close(&self) -> CppUnitResult {
        self.window().and_then(WhiteboardSession::close).into()
    }
}
