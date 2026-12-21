// SPDX-License-Identifier: EUPL-1.2

use std::sync::Arc;

use alkemio_core::WhiteboardSession;
use alkemio_domain::*;

use crate::{AlkemioClient, FfiError, collab::document_id};

#[uniffi::remote(Record)]
pub struct BoardRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

#[uniffi::remote(Enum)]
pub enum BoardLayer {
    Base,
    Lifted,
}

#[uniffi::remote(Record)]
pub struct BoardDrawItem {
    pub id: String,
    pub epoch: u64,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub angle: f64,
    pub bounds: BoardRect,
    pub opacity: f64,
    pub clip: Option<BoardRect>,
    pub layer: BoardLayer,
    /// AKDL v1. Coordinates are relative to the draw item's element box.
    pub ops: Vec<u8>,
}

#[uniffi::remote(Record)]
pub struct BoardFrameInfo {
    pub id: String,
    pub name: String,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

#[uniffi::remote(Record)]
pub struct BoardPoint {
    pub x: f64,
    pub y: f64,
}

#[uniffi::remote(Enum)]
pub enum BoardPointerButton {
    Up,
    Down,
}

#[uniffi::remote(Enum)]
pub enum BoardPointerTool {
    Pointer,
    Laser,
}

#[uniffi::remote(Record)]
pub struct BoardCursor {
    pub client_id: u64,
    pub display_name: String,
    pub color: String,
    pub x: f64,
    pub y: f64,
    pub button: BoardPointerButton,
    pub tool: BoardPointerTool,
    pub viewport_bounds: Option<BoardRect>,
    pub is_followed: bool,
    pub selected_element_ids: Vec<String>,
}

#[uniffi::remote(Record)]
pub struct BoardLaserTrail {
    pub client_id: u64,
    pub color: String,
    pub points: Vec<BoardPoint>,
}

#[uniffi::remote(Record)]
pub struct BoardTimer {
    pub started_by: String,
    pub remaining_seconds: u32,
}

#[uniffi::remote(Record)]
pub struct BoardOverlay {
    pub cursors: Vec<BoardCursor>,
    pub laser_trails: Vec<BoardLaserTrail>,
    pub timer: Option<BoardTimer>,
    pub frame_labels: Vec<BoardFrameInfo>,
    pub presenter: Option<u64>,
    #[uniffi(default = None)]
    pub selection_box: Option<BoardSelectionBox>,
    #[uniffi(default = None)]
    pub marquee: Option<BoardRect>,
    #[uniffi(default = [])]
    pub snap_guides: Vec<BoardSnapGuide>,
    #[uniffi(default = None)]
    pub binding_halo: Option<BoardRect>,
    #[uniffi(default = [])]
    pub eraser_trail: Vec<BoardPoint>,
    #[uniffi(default = None)]
    pub grid_spacing: Option<f64>,
}

#[uniffi::remote(Enum)]
pub enum BoardCameraRequest {
    FitRect { rect: BoardRect },
}

#[uniffi::remote(Enum)]
pub enum BoardEffect {
    Reaction {
        emoji: String,
        x: f64,
        y: f64,
        sender_name: String,
        color: String,
    },
    TimerChanged,
}

#[uniffi::remote(Enum)]
pub enum BoardImageSize {
    Card,
    Screen,
    Original,
}

#[uniffi::remote(Record)]
pub struct BoardAssetRequest {
    pub file_id: String,
    pub storage_id: String,
    pub size: BoardImageSize,
}

#[uniffi::remote(Record)]
pub struct BoardFrame {
    pub rev: u64,
    pub full: bool,
    pub upserts: Vec<BoardDrawItem>,
    pub removes: Vec<String>,
    pub order: Option<Vec<String>>,
    pub background_color: String,
    pub scene_bounds: Option<BoardRect>,
    pub frames: Vec<BoardFrameInfo>,
    pub overlay: Option<BoardOverlay>,
    pub camera_request: Option<BoardCameraRequest>,
    pub effects: Vec<BoardEffect>,
    pub asset_requests: Vec<BoardAssetRequest>,
    #[uniffi(default = None)]
    pub ui: Option<BoardUiState>,
    #[uniffi(default = None)]
    pub text_edit: Option<BoardTextEditRequest>,
}

#[uniffi::remote(Enum)]
pub enum BoardTool {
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
    Laser,
}

#[uniffi::remote(Enum)]
pub enum BoardPointerPhase {
    Down,
    Move,
    Up,
    Cancel,
    Hover,
}

#[uniffi::remote(Record)]
pub struct BoardModifiers {
    pub shift: bool,
    pub alt: bool,
    pub control: bool,
}

#[uniffi::remote(Enum)]
pub enum BoardPointerDevice {
    Mouse,
    Touch,
    Pen,
}

#[uniffi::remote(Record)]
pub struct BoardCamera {
    /// Scene coordinate at the top-left of the view.
    pub origin: BoardPoint,
    pub zoom: f64,
}

#[uniffi::remote(Record)]
pub struct BoardPointerSample {
    /// View-local coordinates. BoardCamera maps these into scene coordinates.
    pub position: BoardPoint,
    pub phase: BoardPointerPhase,
    pub device: BoardPointerDevice,
    pub modifiers: BoardModifiers,
    /// Normalized pressure in the range from zero to one.
    pub pressure: f64,
    /// Predicted ink contributes to the preview until a real sample arrives.
    pub predicted: bool,
    pub click_count: u8,
}

#[uniffi::remote(Enum)]
pub enum BoardHandleKind {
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
    End,
}

#[uniffi::remote(Record)]
pub struct BoardHandle {
    pub kind: BoardHandleKind,
    pub position: BoardPoint,
}

#[uniffi::remote(Record)]
pub struct BoardSelectionBox {
    pub bounds: BoardRect,
    pub angle: f64,
    pub handles: Vec<BoardHandle>,
}

#[uniffi::remote(Record)]
pub struct BoardSnapGuide {
    pub start: BoardPoint,
    pub end: BoardPoint,
}

#[uniffi::remote(Enum)]
pub enum BoardStrokeStyle {
    Solid,
    Dashed,
    Dotted,
}
#[uniffi::remote(Enum)]
pub enum BoardFillStyle {
    Solid,
    Hachure,
    CrossHatch,
    Zigzag,
}
#[uniffi::remote(Enum)]
pub enum BoardTextAlign {
    Left,
    Center,
    Right,
}
#[uniffi::remote(Enum)]
pub enum BoardArrowType {
    Straight,
    Curved,
    Elbow,
}
#[uniffi::remote(Enum)]
pub enum BoardArrowhead {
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
    CardinalityZeroOrMany,
}

#[uniffi::remote(Record)]
pub struct BoardStylePatch {
    pub stroke_color: Option<String>,
    pub background_color: Option<String>,
    pub stroke_width: Option<f64>,
    pub stroke_style: Option<BoardStrokeStyle>,
    pub fill_style: Option<BoardFillStyle>,
    pub roughness: Option<f64>,
    pub rounded: Option<bool>,
    pub opacity: Option<f64>,
    pub font_family: Option<u16>,
    pub font_size: Option<f64>,
    pub text_align: Option<BoardTextAlign>,
    /// An absent value preserves the current style. BoardArrowhead::None clears it.
    pub start_arrowhead: Option<BoardArrowhead>,
    pub end_arrowhead: Option<BoardArrowhead>,
    pub arrow_type: Option<BoardArrowType>,
}

#[uniffi::remote(Enum)]
pub enum BoardStyleField {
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
    ArrowType,
}

#[uniffi::remote(Record)]
pub struct BoardStyleSummary {
    pub values: BoardStylePatch,
    /// Fields with distinct values across the selection, absent from values.
    pub mixed: Vec<BoardStyleField>,
}

#[uniffi::remote(Enum)]
pub enum BoardCursorKind {
    Default,
    Crosshair,
    Grab,
    Grabbing,
    Text,
    Eraser,
    Resize,
    Rotate,
}

#[uniffi::remote(Record)]
pub struct BoardUiState {
    pub tool: BoardTool,
    pub tool_locked: bool,
    pub selection_count: u64,
    pub locked: bool,
    pub grouped: bool,
    pub style: BoardStyleSummary,
    pub can_undo: bool,
    pub can_redo: bool,
    pub grid_enabled: bool,
    pub snap_enabled: bool,
    pub cursor_kind: BoardCursorKind,
    #[uniffi(default = [])]
    pub selected_ids: Vec<String>,
    #[uniffi(default = None)]
    pub selected_image_id: Option<String>,
    #[uniffi(default = None)]
    pub selected_image_crop: Option<BoardImageCrop>,
    #[uniffi(default = None)]
    pub selected_elbow_id: Option<String>,
    #[uniffi(default = [])]
    pub selected_elbow_interior_segments: Vec<u64>,
    #[uniffi(default = [])]
    pub selected_elbow_pinned_segments: Vec<u64>,
}

#[uniffi::remote(Record)]
pub struct BoardTextEditRequest {
    pub element_id: String,
    pub container_id: Option<String>,
    pub text: String,
    pub bounds: BoardRect,
    pub angle: f64,
    pub font_family: u16,
    pub font_size: f64,
}

#[uniffi::remote(Record)]
pub struct BoardImageCrop {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub natural_width: f64,
    pub natural_height: f64,
}

#[uniffi::remote(Record)]
pub struct BoardMinimap {
    pub scene_bounds: Option<BoardRect>,
    pub viewport: Option<BoardRect>,
    pub items: Vec<BoardMinimapItem>,
}

#[uniffi::remote(Record)]
pub struct BoardMinimapItem {
    pub id: String,
    pub bounds: BoardRect,
    pub fill_color: Option<String>,
    pub stroke_color: String,
    pub is_frame: bool,
    pub is_selected: bool,
}

#[uniffi::remote(Record)]
pub struct BoardSearchHit {
    pub element_id: String,
    pub snippet: String,
    pub bounds: BoardRect,
    pub is_frame: bool,
}

#[uniffi::remote(Enum)]
pub enum BoardCommand {
    SetTool {
        tool: BoardTool,
    },
    SetToolLocked {
        locked: bool,
    },
    SelectAll,
    ClearSelection,
    DeleteSelection,
    DuplicateSelection,
    GroupSelection,
    UngroupSelection,
    BringForward,
    SendBackward,
    BringToFront,
    SendToBack,
    ToggleLockSelection,
    ToggleGrid,
    ToggleSnap,
    SetStyle {
        patch: BoardStylePatch,
    },
    Undo,
    Redo,
    CommitTextEdit {
        element_id: String,
        text: String,
    },
    CancelTextEdit,
    InsertImage {
        file_id: String,
        storage_id: String,
        width: f64,
        height: f64,
        x: f64,
        y: f64,
    },
    SetImageCrop {
        element_id: String,
        crop: Option<BoardImageCrop>,
    },
    /// The segment index is the one-based index of its end point.
    PinElbowSegment {
        element_id: String,
        segment_index: u64,
        pinned: bool,
    },
}

#[uniffi::remote(Record)]
pub struct BoardImageUpload {
    pub filename: String,
    pub mime_type: String,
    pub bytes: Vec<u8>,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

#[derive(uniffi::Object)]
pub struct FfiBoardSession(Arc<WhiteboardSession>);

#[uniffi::export(async_runtime = "tokio")]
impl AlkemioClient {
    pub async fn open_whiteboard(
        &self,
        id: String,
        intent: DocumentIntent,
    ) -> Result<Arc<FfiBoardSession>, FfiError> {
        Ok(Arc::new(FfiBoardSession(
            self.engine
                .open_whiteboard(document_id(&id)?, intent)
                .await?,
        )))
    }

    pub async fn open_whiteboard_with_identity(
        &self,
        id: String,
        intent: DocumentIntent,
        identity: CollabIdentity,
    ) -> Result<Arc<FfiBoardSession>, FfiError> {
        Ok(Arc::new(FfiBoardSession(
            self.engine
                .open_whiteboard_with_identity(document_id(&id)?, intent, identity)
                .await?,
        )))
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl FfiBoardSession {
    pub fn session_id(&self) -> String {
        self.0.id().to_string()
    }
    pub fn document_id(&self) -> String {
        self.0.document_id().0.to_string()
    }
    pub fn status(&self) -> Result<CollabStatus, FfiError> {
        Ok(self.0.status()?)
    }
    pub fn take_frame(&self, since_rev: Option<u64>) -> Result<BoardFrame, FfiError> {
        Ok(self.0.take_frame(since_rev)?)
    }
    pub fn pointer_batch(
        &self,
        samples: Vec<BoardPointerSample>,
        camera: BoardCamera,
    ) -> Result<(), FfiError> {
        Ok(self.0.pointer_batch(&samples, camera)?)
    }
    pub fn command(&self, command: BoardCommand) -> Result<(), FfiError> {
        Ok(self.0.command(command)?)
    }
    pub fn send_reaction(&self, emoji: String, x: f64, y: f64) -> Result<(), FfiError> {
        Ok(self.0.send_reaction(emoji, x, y)?)
    }
    pub fn start_timer(&self, duration_secs: u32) -> Result<(), FfiError> {
        Ok(self.0.start_timer(duration_secs)?)
    }
    pub fn cancel_timer(&self) -> Result<(), FfiError> {
        Ok(self.0.cancel_timer()?)
    }
    pub async fn upload_board_image(&self, input: BoardImageUpload) -> Result<String, FfiError> {
        Ok(self.0.upload_board_image(input).await?)
    }
    pub async fn export_excalidraw_json(&self) -> Result<String, FfiError> {
        Ok(self.0.export_excalidraw_json().await?)
    }
    pub fn set_viewport(&self, rect: BoardRect) -> Result<(), FfiError> {
        Ok(self.0.set_viewport(rect)?)
    }
    pub fn set_pointer(
        &self,
        point: Option<BoardPoint>,
        button: BoardPointerButton,
        tool: BoardPointerTool,
    ) -> Result<(), FfiError> {
        Ok(self.0.set_pointer(point, button, tool)?)
    }
    pub fn follow(&self, id: Option<u64>) -> Result<(), FfiError> {
        Ok(self.0.follow(id)?)
    }
    pub fn minimap(&self) -> Result<BoardMinimap, FfiError> {
        Ok(self.0.minimap()?)
    }
    pub fn find_text(&self, query: String) -> Result<Vec<BoardSearchHit>, FfiError> {
        Ok(self.0.find_text(&query)?)
    }
    pub fn fit_element(&self, id: String) -> Result<(), FfiError> {
        Ok(self.0.fit_element(&id)?)
    }
    pub fn fit_scene(&self) -> Result<(), FfiError> {
        Ok(self.0.fit_scene()?)
    }
    pub fn fit_frame(&self, id: String) -> Result<(), FfiError> {
        Ok(self.0.fit_frame(&id)?)
    }
    pub fn export_svg(&self, id: Option<String>) -> Result<String, FfiError> {
        Ok(self.0.export_svg(id.as_deref())?)
    }
    pub async fn export_pdf(&self, id: Option<String>) -> Result<Vec<u8>, FfiError> {
        Ok(self.0.export_pdf(id.as_deref()).await?)
    }
    pub async fn resolve_asset(
        &self,
        storage_id: String,
        size: BoardImageSize,
    ) -> Result<String, FfiError> {
        Ok(self.0.resolve_asset(&storage_id, size).await?)
    }
    pub fn park(&self) -> Result<(), FfiError> {
        Ok(self.0.park()?)
    }
    pub fn retry(&self) -> Result<(), FfiError> {
        Ok(self.0.retry()?)
    }
    pub fn discard_local_edits(&self) -> Result<(), FfiError> {
        Ok(self.0.discard_local_edits()?)
    }
    pub fn reload_saved(&self) -> Result<(), FfiError> {
        Ok(self.0.reload_saved()?)
    }
    pub fn close_window(&self) -> Result<(), FfiError> {
        Ok(self.0.close()?)
    }
}
