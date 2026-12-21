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
    pub fn close_window(&self) -> Result<(), FfiError> {
        Ok(self.0.close()?)
    }
}
