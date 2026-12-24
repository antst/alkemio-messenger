use serde::{Deserialize, Serialize};

use crate::{RoomId, RoomKind};

/// Connection lifecycle of an active LiveKit call session.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CallConnectionState {
    Disconnected,
    Connecting,
    Connected,
    Reconnecting,
    Failed,
}

/// Which single call surface is currently visible in the shell (Alkemio Clarity §3.10).
///
/// Enforces the "one call surface at a time" invariant:
/// - `Hidden`: not in a call.
/// - `Stage`: full call stage is open (no shell banner, no minimized card).
/// - `MinimizedCard`: compact sidebar call card (survives navigation across chats).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CallSurfaceMode {
    Hidden,
    Stage,
    MinimizedCard,
}

/// Active layout inside the Call Stage (Alkemio Clarity §3.10).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CallLayoutMode {
    Grid,
    Speaker,
    ShareFocus,
}

/// Result of reconciling the active call layout when screen-share presenters start,
/// switch, or stop.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct CallLayoutTransition {
    pub layout_mode: CallLayoutMode,
    pub pre_share_layout: Option<CallLayoutMode>,
}

/// Reconciles the Call Stage layout when local or remote screen sharing changes:
/// - Starting a share (none -> active) or switching presenters while sharing automatically
///   focuses `CallLayoutMode::ShareFocus` and remembers the prior non-share layout.
/// - Keeping the same active presenter preserves any manual layout override (e.g. user
///   switching back to `Grid`, which still renders the active screen share as a tile).
/// - Ending all screen shares restores the saved `pre_share_layout` (or `Grid`), and
///   never leaves the stage stuck in `ShareFocus` with no active presenter.
pub const fn reconcile_call_layout_for_screen_share(
    current_layout: CallLayoutMode,
    pre_share_layout: Option<CallLayoutMode>,
    had_active_share: bool,
    has_active_share: bool,
    presenter_changed: bool,
) -> CallLayoutTransition {
    let normalized_pre = match pre_share_layout {
        Some(CallLayoutMode::ShareFocus) | None => None,
        Some(other) => Some(other),
    };

    if has_active_share {
        if !had_active_share || presenter_changed {
            let saved = match current_layout {
                CallLayoutMode::ShareFocus => normalized_pre,
                other => Some(other),
            };
            CallLayoutTransition {
                layout_mode: CallLayoutMode::ShareFocus,
                pre_share_layout: saved,
            }
        } else {
            CallLayoutTransition {
                layout_mode: current_layout,
                pre_share_layout: normalized_pre,
            }
        }
    } else {
        let next_layout = match current_layout {
            CallLayoutMode::ShareFocus => match normalized_pre {
                Some(saved) => saved,
                None => CallLayoutMode::Grid,
            },
            other => other,
        };
        CallLayoutTransition {
            layout_mode: next_layout,
            pre_share_layout: None,
        }
    }
}

/// Quality preset for desktop screen sharing (Alkemio Clarity §3.11).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ScreenShareOptimization {
    SharpText,
    SmoothVideo,
}

impl ScreenShareOptimization {
    pub const fn target_fps(self) -> u32 {
        match self {
            Self::SharpText => 15,
            Self::SmoothVideo => 30,
        }
    }
}

/// Platform screen-sharing capability flags declared by each native shell so the 2-step
/// share picker adapts cleanly across macOS (`ScreenCaptureKit`), Linux Wayland (XDG Portal),
/// Linux X11, Windows (DXGI/WGC), and iOS (`ReplayKit` Broadcast).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScreenShareCapabilities {
    pub can_enumerate_displays: bool,
    pub can_enumerate_windows: bool,
    pub can_capture_system_audio: bool,
    pub can_toggle_cursor: bool,
    pub uses_system_picker_portal: bool,
}

impl Default for ScreenShareCapabilities {
    fn default() -> Self {
        Self {
            can_enumerate_displays: false,
            can_enumerate_windows: false,
            can_capture_system_audio: false,
            can_toggle_cursor: false,
            uses_system_picker_portal: true,
        }
    }
}

/// User-selected capture options for screen sharing.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScreenShareOptions {
    pub include_system_audio: bool,
    pub show_cursor: bool,
    pub optimization: ScreenShareOptimization,
}

impl Default for ScreenShareOptions {
    fn default() -> Self {
        Self {
            include_system_audio: false,
            show_cursor: true,
            optimization: ScreenShareOptimization::SharpText,
        }
    }
}

/// Platform-agnostic participant tile state for the Call Stage.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CallParticipantView {
    pub id: String,
    pub display_name: String,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub is_local: bool,
    pub is_speaking: bool,
    pub is_muted: bool,
    pub has_camera: bool,
    pub has_screen_share: bool,
}

/// Platform-agnostic Call Stage & Minimized Call Card state DTO (§7.6).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CallSessionView {
    pub room_id: RoomId,
    pub room_title: String,
    pub call_id: String,
    pub connection_state: CallConnectionState,
    pub error_message: Option<String>,
    pub surface_mode: CallSurfaceMode,
    pub layout_mode: CallLayoutMode,
    pub started_at_ms: i64,
    pub is_mic_enabled: bool,
    pub is_camera_enabled: bool,
    pub is_screen_sharing: bool,
    pub sharing_source_title: Option<String>,
    pub participants: Vec<CallParticipantView>,
    pub capabilities: ScreenShareCapabilities,
}

/// Enforces Alkemio Clarity §3.10: exactly one call surface is visible in each state.
pub const fn resolve_call_surface(has_active_call: bool, stage_expanded: bool) -> CallSurfaceMode {
    if !has_active_call {
        CallSurfaceMode::Hidden
    } else if stage_expanded {
        CallSurfaceMode::Stage
    } else {
        CallSurfaceMode::MinimizedCard
    }
}

/// Normalizes a call participant tile label per Alkemio Clarity §3.10:
/// - Local tile ALWAYS reads `"You"` (never `"Alex (You)"` or `"You (You)"`).
/// - Remote tiles strip any trailing `"(You)"` suffix emitted by transports/fixtures and fall
///   back to `"Unknown person"` if empty.
pub fn normalize_call_participant_name(raw_name: &str, is_local: bool) -> String {
    if is_local {
        return "You".to_owned();
    }
    let mut trimmed = raw_name.trim();
    loop {
        let lower = trimmed.to_lowercase();
        if lower.ends_with("(you)") {
            let cut = trimmed.len() - "(you)".len();
            trimmed = trimmed[..cut].trim_end();
        } else {
            break;
        }
    }
    if trimmed.is_empty() {
        "Unknown person".to_owned()
    } else {
        trimmed.to_owned()
    }
}

/// Computes the deterministic grid column count for 1–9+ call participants.
pub const fn compute_call_grid_columns(
    participant_count: usize,
    layout_mode: CallLayoutMode,
) -> u32 {
    match layout_mode {
        CallLayoutMode::Speaker | CallLayoutMode::ShareFocus => 1,
        CallLayoutMode::Grid => match participant_count {
            0 | 1 => 1,
            2..=4 => 2,
            5..=9 => 3,
            _ => 4,
        },
    }
}

/// Returns whether Call / Video buttons should be shown for a chat.
/// Alkemio Clarity §3.10: hide call buttons in direct AI chats.
pub const fn can_start_call_in_room(room_kind: RoomKind, peer_is_ai: bool) -> bool {
    !(matches!(room_kind, RoomKind::Direct) && peer_is_ai)
}

/// Formats an elapsed call duration as `MM:SS` (under 1 hour) or `H:MM:SS` (1 hour+).
pub fn format_call_elapsed_duration(elapsed_secs: u64) -> String {
    let hours = elapsed_secs / 3600;
    let minutes = (elapsed_secs % 3600) / 60;
    let seconds = elapsed_secs % 60;
    if hours > 0 {
        format!("{hours}:{minutes:02}:{seconds:02}")
    } else {
        format!("{minutes:02}:{seconds:02}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn call_surface_enforces_single_visible_surface() {
        assert_eq!(resolve_call_surface(false, false), CallSurfaceMode::Hidden);
        assert_eq!(resolve_call_surface(false, true), CallSurfaceMode::Hidden);
        assert_eq!(resolve_call_surface(true, true), CallSurfaceMode::Stage);
        assert_eq!(
            resolve_call_surface(true, false),
            CallSurfaceMode::MinimizedCard
        );
    }

    #[test]
    fn participant_name_normalization_eliminates_you_duplication() {
        assert_eq!(normalize_call_participant_name("Alex Mercer", true), "You");
        assert_eq!(normalize_call_participant_name("You (You)", true), "You");
        assert_eq!(normalize_call_participant_name("", true), "You");

        assert_eq!(
            normalize_call_participant_name("Maya Lin (You)", false),
            "Maya Lin"
        );
        assert_eq!(
            normalize_call_participant_name("Maya Lin (You) (You)", false),
            "Maya Lin"
        );
        assert_eq!(
            normalize_call_participant_name("   (You)  ", false),
            "Unknown person"
        );
    }

    #[test]
    fn grid_columns_and_ai_chat_call_gating() {
        assert_eq!(compute_call_grid_columns(1, CallLayoutMode::Grid), 1);
        assert_eq!(compute_call_grid_columns(2, CallLayoutMode::Grid), 2);
        assert_eq!(compute_call_grid_columns(4, CallLayoutMode::Grid), 2);
        assert_eq!(compute_call_grid_columns(5, CallLayoutMode::Grid), 3);
        assert_eq!(compute_call_grid_columns(9, CallLayoutMode::Grid), 3);
        assert_eq!(compute_call_grid_columns(12, CallLayoutMode::Grid), 4);
        assert_eq!(compute_call_grid_columns(6, CallLayoutMode::ShareFocus), 1);

        assert!(!can_start_call_in_room(RoomKind::Direct, true));
        assert!(can_start_call_in_room(RoomKind::Direct, false));
        assert!(can_start_call_in_room(RoomKind::Group, true));
    }

    #[test]
    fn call_timer_formatting() {
        assert_eq!(format_call_elapsed_duration(0), "00:00");
        assert_eq!(format_call_elapsed_duration(65), "01:05");
        assert_eq!(format_call_elapsed_duration(3661), "1:01:01");
    }

    #[test]
    fn screen_share_layout_reconciliation_auto_focuses_and_restores() {
        // Remote or local share starts while in Grid -> auto-switches to ShareFocus, remembers Grid.
        let started =
            reconcile_call_layout_for_screen_share(CallLayoutMode::Grid, None, false, true, true);
        assert_eq!(started.layout_mode, CallLayoutMode::ShareFocus);
        assert_eq!(started.pre_share_layout, Some(CallLayoutMode::Grid));

        // Same presenter stays active after user manually picks Grid -> honor Grid override.
        let manual_grid = reconcile_call_layout_for_screen_share(
            CallLayoutMode::Grid,
            started.pre_share_layout,
            true,
            true,
            false,
        );
        assert_eq!(manual_grid.layout_mode, CallLayoutMode::Grid);
        assert_eq!(manual_grid.pre_share_layout, Some(CallLayoutMode::Grid));

        // Different participant takes over screen share -> re-focus ShareFocus.
        let switched = reconcile_call_layout_for_screen_share(
            CallLayoutMode::Grid,
            manual_grid.pre_share_layout,
            true,
            true,
            true,
        );
        assert_eq!(switched.layout_mode, CallLayoutMode::ShareFocus);
        assert_eq!(switched.pre_share_layout, Some(CallLayoutMode::Grid));

        // Share started from Speaker -> restores Speaker when sharing stops.
        let from_speaker = reconcile_call_layout_for_screen_share(
            CallLayoutMode::Speaker,
            None,
            false,
            true,
            true,
        );
        assert_eq!(from_speaker.layout_mode, CallLayoutMode::ShareFocus);
        assert_eq!(from_speaker.pre_share_layout, Some(CallLayoutMode::Speaker));

        let stopped = reconcile_call_layout_for_screen_share(
            from_speaker.layout_mode,
            from_speaker.pre_share_layout,
            true,
            false,
            false,
        );
        assert_eq!(stopped.layout_mode, CallLayoutMode::Speaker);
        assert_eq!(stopped.pre_share_layout, None);

        // No share active while stuck in ShareFocus -> falls back to Grid cleanly.
        let clamped = reconcile_call_layout_for_screen_share(
            CallLayoutMode::ShareFocus,
            Some(CallLayoutMode::ShareFocus),
            false,
            false,
            false,
        );
        assert_eq!(clamped.layout_mode, CallLayoutMode::Grid);
        assert_eq!(clamped.pre_share_layout, None);
    }
}
