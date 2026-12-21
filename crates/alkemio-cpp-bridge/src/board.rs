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
            has_selection_box: v.selection_box.is_some(),
            selection_box: v.selection_box.map(Into::into).unwrap_or_default(),
            marquee: v.marquee.into(),
            snap_guides: v.snap_guides.into_iter().map(Into::into).collect(),
            binding_halo: v.binding_halo.into(),
            eraser_trail: v.eraser_trail.into_iter().map(Into::into).collect(),
            grid_spacing: CppOptionalBoardF64 {
                has_value: v.grid_spacing.is_some(),
                value: v.grid_spacing.unwrap_or_default(),
            },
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
            has_ui: v.ui.is_some(),
            ui: v.ui.map(Into::into).unwrap_or_default(),
            has_text_edit: v.text_edit.is_some(),
            text_edit: v.text_edit.map(Into::into).unwrap_or_default(),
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
    pub fn pointer_batch(
        &self,
        samples: &[CppBoardPointerSample],
        camera: CppBoardCamera,
    ) -> CppUnitResult {
        self.window()
            .and_then(|w| {
                let samples = samples
                    .iter()
                    .cloned()
                    .map(TryInto::try_into)
                    .collect::<DomainResult<Vec<_>>>()?;
                w.pointer_batch(&samples, camera.into())
            })
            .into()
    }
    pub fn command(&self, command: CppBoardCommand) -> CppUnitResult {
        self.window()
            .and_then(|w| w.command(command.try_into()?))
            .into()
    }
    pub fn send_reaction(&self, emoji: &str, x: f64, y: f64) -> CppUnitResult {
        self.window()
            .and_then(|w| w.send_reaction(emoji.into(), x, y))
            .into()
    }
    pub fn start_timer(&self, duration_secs: u32) -> CppUnitResult {
        self.window()
            .and_then(|w| w.start_timer(duration_secs))
            .into()
    }
    pub fn cancel_timer(&self) -> CppUnitResult {
        self.window()
            .and_then(WhiteboardSession::cancel_timer)
            .into()
    }
    pub fn upload_board_image(&self, input: CppBoardImageUpload) -> CppStringResult {
        let (value, error) = value_or_error(
            self.window()
                .and_then(|w| self.runtime.block_on(w.upload_board_image(input.into()))),
            String::new,
        );
        CppStringResult { value, error }
    }
    pub fn export_excalidraw_json(&self) -> CppStringResult {
        let (value, error) = value_or_error(
            self.window()
                .and_then(|w| self.runtime.block_on(w.export_excalidraw_json())),
            String::new,
        );
        CppStringResult { value, error }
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
    pub fn minimap(&self) -> CppBoardMinimapResult {
        let (value, error) = value_or_error(
            self.window().and_then(WhiteboardSession::minimap),
            BoardMinimap::default,
        );
        CppBoardMinimapResult {
            value: value.into(),
            error,
        }
    }
    pub fn find_text(&self, query: &str) -> CppBoardSearchResult {
        let (hits, error) = value_or_error(
            self.window().and_then(|window| window.find_text(query)),
            Vec::new,
        );
        CppBoardSearchResult {
            value: hits
                .into_iter()
                .map(|hit| CppBoardSearchHit {
                    element_id: hit.element_id,
                    snippet: hit.snippet,
                    bounds: hit.bounds.into(),
                    is_frame: hit.is_frame,
                })
                .collect(),
            error,
        }
    }
    pub fn fit_element(&self, id: &str) -> CppUnitResult {
        self.window()
            .and_then(|window| window.fit_element(id))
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
    pub fn discard_local_edits(&self) -> CppUnitResult {
        self.window()
            .and_then(WhiteboardSession::discard_local_edits)
            .into()
    }
    pub fn reload_saved(&self) -> CppUnitResult {
        self.window()
            .and_then(WhiteboardSession::reload_saved)
            .into()
    }
    pub fn close(&self) -> CppUnitResult {
        self.window().and_then(WhiteboardSession::close).into()
    }
}

macro_rules! board_enum {
    ($domain:ident,$cpp:ident,$first:ident $(,$case:ident)*)=>{
        impl Default for $cpp {fn default()->Self {Self::$first}}
        impl From<$domain> for $cpp {
            fn from(value:$domain)->Self {
                match value {$domain::$first=>Self::$first,$($domain::$case=>Self::$case,)*}
            }
        }
        impl TryFrom<$cpp> for $domain {
            type Error=DomainError;
            fn try_from(value:$cpp)->DomainResult<Self> {
                match value {$cpp::$first=>Ok(Self::$first),$($cpp::$case=>Ok(Self::$case),)*
                    _=>Err(DomainError::InvalidConfig(concat!("invalid ",stringify!($domain)).into()))}
            }
        }
    }
}
board_enum!(
    BoardTool,
    CppBoardTool,
    Select,
    Hand,
    Rectangle,
    Diamond,
    Ellipse,
    Arrow,
    Line,
    Draw,
    Text,
    Frame,
    Eraser,
    Laser
);
board_enum!(
    BoardPointerPhase,
    CppBoardPointerPhase,
    Down,
    Move,
    Up,
    Cancel,
    Hover
);
board_enum!(BoardPointerDevice, CppBoardPointerDevice, Mouse, Touch, Pen);
board_enum!(
    BoardHandleKind,
    CppBoardHandleKind,
    NorthWest,
    North,
    NorthEast,
    East,
    SouthEast,
    South,
    SouthWest,
    West,
    Rotate,
    Start,
    End
);
board_enum!(BoardStrokeStyle, CppBoardStrokeStyle, Solid, Dashed, Dotted);
board_enum!(
    BoardFillStyle,
    CppBoardFillStyle,
    Solid,
    Hachure,
    CrossHatch,
    Zigzag
);
board_enum!(BoardTextAlign, CppBoardTextAlign, Left, Center, Right);
board_enum!(BoardArrowType, CppBoardArrowType, Straight, Curved, Elbow);
board_enum!(
    BoardArrowhead,
    CppBoardArrowhead,
    None,
    Arrow,
    Bar,
    Dot,
    Circle,
    CircleOutline,
    Triangle,
    TriangleOutline,
    Diamond,
    DiamondOutline,
    CardinalityOne,
    CardinalityMany,
    CardinalityOneOrMany,
    CardinalityExactlyOne,
    CardinalityZeroOrOne,
    CardinalityZeroOrMany
);
board_enum!(
    BoardStyleField,
    CppBoardStyleField,
    StrokeColor,
    BackgroundColor,
    StrokeWidth,
    StrokeStyle,
    FillStyle,
    Roughness,
    Rounded,
    Opacity,
    FontFamily,
    FontSize,
    TextAlign,
    StartArrowhead,
    EndArrowhead,
    ArrowType
);
board_enum!(
    BoardCursorKind,
    CppBoardCursorKind,
    Default,
    Crosshair,
    Grab,
    Grabbing,
    Text,
    Eraser,
    Resize,
    Rotate
);
impl From<CppBoardCamera> for BoardCamera {
    fn from(v: CppBoardCamera) -> Self {
        Self {
            origin: BoardPoint {
                x: v.origin.x,
                y: v.origin.y,
            },
            zoom: v.zoom,
        }
    }
}
impl From<CppBoardModifiers> for BoardModifiers {
    fn from(v: CppBoardModifiers) -> Self {
        Self {
            shift: v.shift,
            alt: v.alt,
            control: v.control,
        }
    }
}
impl TryFrom<CppBoardPointerSample> for BoardPointerSample {
    type Error = DomainError;
    fn try_from(v: CppBoardPointerSample) -> DomainResult<Self> {
        Ok(Self {
            position: BoardPoint {
                x: v.position.x,
                y: v.position.y,
            },
            phase: v.phase.try_into()?,
            device: v.device.try_into()?,
            modifiers: v.modifiers.into(),
            pressure: v.pressure,
            predicted: v.predicted,
            click_count: v.click_count,
        })
    }
}
impl From<BoardHandle> for CppBoardHandle {
    fn from(v: BoardHandle) -> Self {
        Self {
            kind: v.kind.into(),
            position: v.position.into(),
        }
    }
}
impl From<BoardSelectionBox> for CppBoardSelectionBox {
    fn from(v: BoardSelectionBox) -> Self {
        Self {
            bounds: v.bounds.into(),
            angle: v.angle,
            handles: v.handles.into_iter().map(Into::into).collect(),
        }
    }
}
impl From<BoardSnapGuide> for CppBoardSnapGuide {
    fn from(v: BoardSnapGuide) -> Self {
        Self {
            start: v.start.into(),
            end: v.end.into(),
        }
    }
}
impl From<BoardUiState> for CppBoardUiState {
    fn from(v: BoardUiState) -> Self {
        Self {
            tool: v.tool.into(),
            tool_locked: v.tool_locked,
            selection_count: v.selection_count,
            locked: v.locked,
            grouped: v.grouped,
            style: v.style.into(),
            can_undo: v.can_undo,
            can_redo: v.can_redo,
            grid_enabled: v.grid_enabled,
            snap_enabled: v.snap_enabled,
            cursor_kind: v.cursor_kind.into(),
            selected_ids: v.selected_ids,
            selected_image_id: v.selected_image_id.into(),
            selected_image_crop: v.selected_image_crop.map_or_else(Default::default, |crop| {
                CppOptionalBoardImageCrop {
                    has_value: true,
                    value: CppBoardImageCrop {
                        x: crop.x,
                        y: crop.y,
                        width: crop.width,
                        height: crop.height,
                        natural_width: crop.natural_width,
                        natural_height: crop.natural_height,
                    },
                }
            }),
            selected_elbow_id: v.selected_elbow_id.into(),
            selected_elbow_interior_segments: v.selected_elbow_interior_segments,
            selected_elbow_pinned_segments: v.selected_elbow_pinned_segments,
        }
    }
}
impl From<BoardTextEditRequest> for CppBoardTextEditRequest {
    fn from(v: BoardTextEditRequest) -> Self {
        Self {
            element_id: v.element_id,
            container_id: v.container_id.into(),
            text: v.text,
            bounds: v.bounds.into(),
            angle: v.angle,
            font_family: v.font_family,
            font_size: v.font_size,
        }
    }
}
impl From<CppBoardImageUpload> for BoardImageUpload {
    fn from(v: CppBoardImageUpload) -> Self {
        Self {
            filename: v.filename,
            mime_type: v.mime_type,
            bytes: v.bytes,
            x: v.x,
            y: v.y,
            width: v.width,
            height: v.height,
        }
    }
}
impl From<BoardStyleSummary> for CppBoardStyleSummary {
    fn from(v: BoardStyleSummary) -> Self {
        Self {
            values: v.values.into(),
            mixed: v.mixed.into_iter().map(Into::into).collect(),
        }
    }
}
impl From<BoardStylePatch> for CppBoardStylePatch {
    fn from(v: BoardStylePatch) -> Self {
        Self {
            stroke_color: CppOptionalString {
                has_value: v.stroke_color.is_some(),
                value: v.stroke_color.unwrap_or_default(),
            },
            background_color: CppOptionalString {
                has_value: v.background_color.is_some(),
                value: v.background_color.unwrap_or_default(),
            },
            stroke_width: CppOptionalBoardF64 {
                has_value: v.stroke_width.is_some(),
                value: v.stroke_width.unwrap_or_default(),
            },
            stroke_style: CppOptionalBoardStrokeStyle {
                has_value: v.stroke_style.is_some(),
                value: v.stroke_style.map(Into::into).unwrap_or_default(),
            },
            fill_style: CppOptionalBoardFillStyle {
                has_value: v.fill_style.is_some(),
                value: v.fill_style.map(Into::into).unwrap_or_default(),
            },
            roughness: CppOptionalBoardF64 {
                has_value: v.roughness.is_some(),
                value: v.roughness.unwrap_or_default(),
            },
            rounded: CppOptionalBoardBool {
                has_value: v.rounded.is_some(),
                value: v.rounded.unwrap_or_default(),
            },
            opacity: CppOptionalBoardF64 {
                has_value: v.opacity.is_some(),
                value: v.opacity.unwrap_or_default(),
            },
            font_family: CppOptionalBoardU16 {
                has_value: v.font_family.is_some(),
                value: v.font_family.unwrap_or_default(),
            },
            font_size: CppOptionalBoardF64 {
                has_value: v.font_size.is_some(),
                value: v.font_size.unwrap_or_default(),
            },
            text_align: CppOptionalBoardTextAlign {
                has_value: v.text_align.is_some(),
                value: v.text_align.map(Into::into).unwrap_or_default(),
            },
            start_arrowhead: CppOptionalBoardArrowhead {
                has_value: v.start_arrowhead.is_some(),
                value: v.start_arrowhead.map(Into::into).unwrap_or_default(),
            },
            end_arrowhead: CppOptionalBoardArrowhead {
                has_value: v.end_arrowhead.is_some(),
                value: v.end_arrowhead.map(Into::into).unwrap_or_default(),
            },
            arrow_type: CppOptionalBoardArrowType {
                has_value: v.arrow_type.is_some(),
                value: v.arrow_type.map(Into::into).unwrap_or_default(),
            },
        }
    }
}
impl TryFrom<CppBoardStylePatch> for BoardStylePatch {
    type Error = DomainError;
    fn try_from(v: CppBoardStylePatch) -> DomainResult<Self> {
        Ok(Self {
            stroke_color: v.stroke_color.has_value.then_some(v.stroke_color.value),
            background_color: v
                .background_color
                .has_value
                .then_some(v.background_color.value),
            stroke_width: v.stroke_width.has_value.then_some(v.stroke_width.value),
            stroke_style: v
                .stroke_style
                .has_value
                .then_some(v.stroke_style.value)
                .map(TryInto::try_into)
                .transpose()?,
            fill_style: v
                .fill_style
                .has_value
                .then_some(v.fill_style.value)
                .map(TryInto::try_into)
                .transpose()?,
            roughness: v.roughness.has_value.then_some(v.roughness.value),
            rounded: v.rounded.has_value.then_some(v.rounded.value),
            opacity: v.opacity.has_value.then_some(v.opacity.value),
            font_family: v.font_family.has_value.then_some(v.font_family.value),
            font_size: v.font_size.has_value.then_some(v.font_size.value),
            text_align: v
                .text_align
                .has_value
                .then_some(v.text_align.value)
                .map(TryInto::try_into)
                .transpose()?,
            start_arrowhead: v
                .start_arrowhead
                .has_value
                .then_some(v.start_arrowhead.value)
                .map(TryInto::try_into)
                .transpose()?,
            end_arrowhead: v
                .end_arrowhead
                .has_value
                .then_some(v.end_arrowhead.value)
                .map(TryInto::try_into)
                .transpose()?,
            arrow_type: v
                .arrow_type
                .has_value
                .then_some(v.arrow_type.value)
                .map(TryInto::try_into)
                .transpose()?,
        })
    }
}
impl From<BoardMinimap> for CppBoardMinimap {
    fn from(minimap: BoardMinimap) -> Self {
        Self {
            scene_bounds: minimap.scene_bounds.into(),
            viewport: minimap.viewport.into(),
            items: minimap
                .items
                .into_iter()
                .map(|item| CppBoardMinimapItem {
                    id: item.id,
                    bounds: item.bounds.into(),
                    fill_color: item.fill_color.into(),
                    stroke_color: item.stroke_color,
                    is_frame: item.is_frame,
                    is_selected: item.is_selected,
                })
                .collect(),
        }
    }
}

impl TryFrom<CppBoardCommand> for BoardCommand {
    type Error = DomainError;
    fn try_from(v: CppBoardCommand) -> DomainResult<Self> {
        use CppBoardCommandKind as Kind;
        Ok(match v.kind {
            Kind::SetTool => Self::SetTool {
                tool: v.tool.try_into()?,
            },
            Kind::SetToolLocked => Self::SetToolLocked { locked: v.locked },
            Kind::SelectAll => Self::SelectAll,
            Kind::ClearSelection => Self::ClearSelection,
            Kind::DeleteSelection => Self::DeleteSelection,
            Kind::DuplicateSelection => Self::DuplicateSelection,
            Kind::GroupSelection => Self::GroupSelection,
            Kind::UngroupSelection => Self::UngroupSelection,
            Kind::BringForward => Self::BringForward,
            Kind::SendBackward => Self::SendBackward,
            Kind::BringToFront => Self::BringToFront,
            Kind::SendToBack => Self::SendToBack,
            Kind::ToggleLockSelection => Self::ToggleLockSelection,
            Kind::ToggleGrid => Self::ToggleGrid,
            Kind::ToggleSnap => Self::ToggleSnap,
            Kind::SetStyle => Self::SetStyle {
                patch: v.patch.try_into()?,
            },
            Kind::Undo => Self::Undo,
            Kind::Redo => Self::Redo,
            Kind::CommitTextEdit => Self::CommitTextEdit {
                element_id: v.element_id,
                text: v.text,
            },
            Kind::CancelTextEdit => Self::CancelTextEdit,
            Kind::InsertImage => Self::InsertImage {
                file_id: v.image.file_id,
                storage_id: v.image.storage_id,
                width: v.image.width,
                height: v.image.height,
                x: v.image.x,
                y: v.image.y,
            },
            Kind::SetImageCrop => Self::SetImageCrop {
                element_id: v.element_id,
                crop: v.has_crop.then_some(BoardImageCrop {
                    x: v.crop.x,
                    y: v.crop.y,
                    width: v.crop.width,
                    height: v.crop.height,
                    natural_width: v.crop.natural_width,
                    natural_height: v.crop.natural_height,
                }),
            },
            Kind::PinElbowSegment => Self::PinElbowSegment {
                element_id: v.element_id,
                segment_index: v.segment_index,
                pinned: v.pinned,
            },
            _ => {
                return Err(DomainError::InvalidConfig(
                    "invalid whiteboard command".into(),
                ));
            }
        })
    }
}
