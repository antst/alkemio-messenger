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
}
