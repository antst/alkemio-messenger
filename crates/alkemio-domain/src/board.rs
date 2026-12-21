// SPDX-License-Identifier: EUPL-1.2

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
pub struct BoardRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl BoardRect {
    pub fn is_valid(self) -> bool {
        self.width >= 0.0
            && self.height >= 0.0
            && [self.x, self.y, self.x + self.width, self.y + self.height]
                .iter()
                .all(|n| n.is_finite())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum BoardLayer {
    Base,
    Lifted,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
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
    /// Versioned AKDL. Coordinates are relative to the draw item's element box.
    pub ops: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BoardFrameInfo {
    pub id: String,
    pub name: String,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl BoardFrameInfo {
    pub fn rect(&self) -> BoardRect {
        BoardRect {
            x: self.x,
            y: self.y,
            width: self.width,
            height: self.height,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct BoardPoint {
    pub x: f64,
    pub y: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum BoardPointerButton {
    Up,
    Down,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum BoardPointerTool {
    Pointer,
    Laser,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BoardLaserTrail {
    pub client_id: u64,
    pub color: String,
    pub points: Vec<BoardPoint>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BoardTimer {
    pub started_by: String,
    pub remaining_seconds: u32,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct BoardOverlay {
    pub cursors: Vec<BoardCursor>,
    pub laser_trails: Vec<BoardLaserTrail>,
    pub timer: Option<BoardTimer>,
    pub frame_labels: Vec<BoardFrameInfo>,
    pub presenter: Option<u64>,
    #[serde(default)]
    pub selection_box: Option<BoardSelectionBox>,
    #[serde(default)]
    pub marquee: Option<BoardRect>,
    #[serde(default)]
    pub snap_guides: Vec<BoardSnapGuide>,
    #[serde(default)]
    pub binding_halo: Option<BoardRect>,
    #[serde(default)]
    pub eraser_trail: Vec<BoardPoint>,
    #[serde(default)]
    pub grid_spacing: Option<f64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub enum BoardCameraRequest {
    FitRect { rect: BoardRect },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum BoardImageSize {
    Card,
    Screen,
    Original,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BoardAssetRequest {
    pub file_id: String,
    pub storage_id: String,
    pub size: BoardImageSize,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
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
    #[serde(default)]
    pub ui: Option<BoardUiState>,
    #[serde(default)]
    pub text_edit: Option<BoardTextEditRequest>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum BoardTool {
    #[default]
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum BoardPointerPhase {
    Down,
    Move,
    Up,
    Cancel,
    Hover,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct BoardModifiers {
    pub shift: bool,
    pub alt: bool,
    pub control: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum BoardPointerDevice {
    Mouse,
    Touch,
    Pen,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct BoardCamera {
    /// Scene coordinate at the top-left of the view.
    pub origin: BoardPoint,
    pub zoom: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct BoardHandle {
    pub kind: BoardHandleKind,
    pub position: BoardPoint,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BoardSelectionBox {
    pub bounds: BoardRect,
    pub angle: f64,
    pub handles: Vec<BoardHandle>,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct BoardSnapGuide {
    pub start: BoardPoint,
    pub end: BoardPoint,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum BoardStrokeStyle {
    Solid,
    Dashed,
    Dotted,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum BoardFillStyle {
    Solid,
    Hachure,
    CrossHatch,
    Zigzag,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum BoardTextAlign {
    Left,
    Center,
    Right,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum BoardArrowType {
    Straight,
    Curved,
    Elbow,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct BoardStyleSummary {
    pub values: BoardStylePatch,
    /// Fields with distinct values across the selection, absent from values.
    pub mixed: Vec<BoardStyleField>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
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
    #[serde(default)]
    pub selected_ids: Vec<String>,
    #[serde(default)]
    pub selected_image_id: Option<String>,
    #[serde(default)]
    pub selected_image_crop: Option<BoardImageCrop>,
    #[serde(default)]
    pub selected_elbow_id: Option<String>,
    #[serde(default)]
    pub selected_elbow_interior_segments: Vec<u64>,
    #[serde(default)]
    pub selected_elbow_pinned_segments: Vec<u64>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BoardTextEditRequest {
    pub element_id: String,
    pub container_id: Option<String>,
    pub text: String,
    pub bounds: BoardRect,
    pub angle: f64,
    pub font_family: u16,
    pub font_size: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BoardImageCrop {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub natural_width: f64,
    pub natural_height: f64,
}

impl BoardImageCrop {
    pub fn is_valid(self) -> bool {
        BoardRect {
            x: self.x,
            y: self.y,
            width: self.width,
            height: self.height,
        }
        .is_valid()
            && self.x >= 0.0
            && self.y >= 0.0
            && self.width > 0.0
            && self.height > 0.0
            && self.natural_width.is_finite()
            && self.natural_height.is_finite()
            && self.x + self.width <= self.natural_width
            && self.y + self.height <= self.natural_height
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct BoardMinimap {
    pub scene_bounds: Option<BoardRect>,
    pub viewport: Option<BoardRect>,
    pub items: Vec<BoardMinimapItem>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BoardMinimapItem {
    pub id: String,
    pub bounds: BoardRect,
    pub fill_color: Option<String>,
    pub stroke_color: String,
    pub is_frame: bool,
    pub is_selected: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BoardSearchHit {
    pub element_id: String,
    pub snippet: String,
    pub bounds: BoardRect,
    pub is_frame: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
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

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BoardImageUpload {
    pub filename: String,
    pub mime_type: String,
    pub bytes: Vec<u8>,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}
