//! Platform-independent LiveKit WebRTC call media engine for Linux & Windows desktop clients.
//!
//! This crate intentionally lives outside `alkemio-core` and `alkemio-ffi` so Apple (macOS/iOS)
//! and Android shells continue linking their native LiveKit SDKs without duplicating `libwebrtc`.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use alkemio_domain::{
    CallConnectionState, compute_avatar_color_index, compute_avatar_monogram,
    normalize_call_participant_name,
};
use futures_util::StreamExt;
use livekit::options::{TrackPublishOptions, VideoEncoding};
use livekit::prelude::*;
use livekit::webrtc::native::yuv_helper;
use livekit::webrtc::video_frame::{I420Buffer, VideoBuffer, VideoFrame, VideoRotation};
use livekit::webrtc::video_source::native::NativeVideoSource;
use livekit::webrtc::video_source::{RtcVideoSource, VideoResolution};
use livekit::webrtc::video_stream::native::NativeVideoStream;
use livekit::{AudioProcessingOptions, PlatformAudio, PlayoutDeviceId, RecordingDeviceId};
use thiserror::Error;
use tokio::sync::Mutex as AsyncMutex;
use tokio::task::JoinHandle;
use tracing::{debug, warn};

/// Maximum single video frame dimension accepted from native camera/screen capture (8K guard).
pub const MAX_VIDEO_FRAME_DIM: u32 = 7680;

#[derive(Debug, Error)]
pub enum CallMediaError {
    #[error("invalid argument: {0}")]
    InvalidArgument(String),
    #[error("not connected to a call")]
    NotConnected,
    #[error("livekit room error: {0}")]
    Room(String),
    #[error("audio device error: {0}")]
    Audio(String),
}

pub type CallMediaResult<T> = Result<T, CallMediaError>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CallAudioDeviceInfo {
    pub id: String,
    pub name: String,
    pub is_default: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CallMediaParticipant {
    pub id: String,
    pub identity: String,
    pub display_name: String,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub is_local: bool,
    pub is_speaking: bool,
    pub is_muted: bool,
    pub has_camera: bool,
    pub has_screen_share: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CallMediaSnapshot {
    pub connection_state: CallConnectionState,
    pub error_message: Option<String>,
    pub is_mic_enabled: bool,
    pub is_camera_enabled: bool,
    pub is_screen_sharing: bool,
    pub participants: Vec<CallMediaParticipant>,
}

impl Default for CallMediaSnapshot {
    fn default() -> Self {
        Self {
            connection_state: CallConnectionState::Disconnected,
            error_message: None,
            is_mic_enabled: false,
            is_camera_enabled: false,
            is_screen_sharing: false,
            participants: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodedVideoFrame {
    pub participant_id: String,
    pub is_screen_share: bool,
    pub width: u32,
    pub height: u32,
    pub stride: u32,
    /// Tightly packed RGBA8888 pixel buffer (`stride * height` bytes, `R, G, B, A` order).
    pub rgba: Vec<u8>,
}

type FrameKey = (String, bool);
type ChangeListenerSlot = Arc<Mutex<Option<Arc<dyn Fn() + Send + Sync>>>>;

/// Converts an RGBA8888 buffer (`[R, G, B, A]` in memory) into a WebRTC `I420Buffer` using
/// `libyuv` SIMD routines (`abgr_to_i420`, matching little-endian RGBA byte order).
pub fn rgba_to_i420_buffer(
    width: u32,
    height: u32,
    stride: u32,
    rgba: &[u8],
) -> CallMediaResult<I420Buffer> {
    if width < 2 || height < 2 || width > MAX_VIDEO_FRAME_DIM || height > MAX_VIDEO_FRAME_DIM {
        return Err(CallMediaError::InvalidArgument(format!(
            "invalid video dimensions {width}x{height}"
        )));
    }
    let min_stride = width
        .checked_mul(4)
        .ok_or_else(|| CallMediaError::InvalidArgument("video stride overflow".into()))?;
    if stride < min_stride {
        return Err(CallMediaError::InvalidArgument(format!(
            "stride {stride} smaller than minimum {min_stride}"
        )));
    }
    let required_bytes = (stride as usize)
        .checked_mul(height as usize)
        .ok_or_else(|| CallMediaError::InvalidArgument("video buffer size overflow".into()))?;
    if rgba.len() < required_bytes {
        return Err(CallMediaError::InvalidArgument(format!(
            "RGBA buffer too short: {} < {required_bytes}",
            rgba.len()
        )));
    }

    let mut i420 = I420Buffer::new(width, height);
    let (sy, su, sv) = i420.strides();
    let (dy, du, dv) = i420.data_mut();
    yuv_helper::abgr_to_i420(
        rgba,
        stride,
        dy,
        sy,
        du,
        su,
        dv,
        sv,
        width as i32,
        height as i32,
    );
    Ok(i420)
}

/// Converts a WebRTC `I420Buffer` into a tightly packed RGBA8888 buffer (`[R, G, B, A]` in memory)
/// using `libyuv` SIMD routines (`i420_to_abgr`).
pub fn i420_buffer_to_rgba(i420: &I420Buffer) -> CallMediaResult<(u32, u32, u32, Vec<u8>)> {
    let width = i420.width();
    let height = i420.height();
    if width == 0 || height == 0 || width > MAX_VIDEO_FRAME_DIM || height > MAX_VIDEO_FRAME_DIM {
        return Err(CallMediaError::InvalidArgument(format!(
            "invalid I420 dimensions {width}x{height}"
        )));
    }
    let stride = width
        .checked_mul(4)
        .ok_or_else(|| CallMediaError::InvalidArgument("RGBA stride overflow".into()))?;
    let total = (stride as usize)
        .checked_mul(height as usize)
        .ok_or_else(|| CallMediaError::InvalidArgument("RGBA buffer size overflow".into()))?;
    let mut rgba = vec![0u8; total];
    let (sy, su, sv) = i420.strides();
    let (y, u, v) = i420.data();
    yuv_helper::i420_to_abgr(
        y,
        sy,
        u,
        su,
        v,
        sv,
        &mut rgba,
        stride,
        width as i32,
        height as i32,
    );
    Ok((width, height, stride, rgba))
}

struct ActiveSession {
    room: Arc<Room>,
    own_display_name: String,
    platform_audio: Option<PlatformAudio>,
    mic_pub: Option<LocalTrackPublication>,
    camera_source: Option<NativeVideoSource>,
    camera_pub: Option<LocalTrackPublication>,
    screen_source: Option<NativeVideoSource>,
    screen_pub: Option<LocalTrackPublication>,
    event_task: JoinHandle<()>,
    video_tasks: Arc<Mutex<HashMap<TrackSid, JoinHandle<()>>>>,
}

#[derive(Default)]
struct SharedMediaState {
    snapshot: CallMediaSnapshot,
    active_speakers: HashSet<String>,
    latest_frames: HashMap<FrameKey, DecodedVideoFrame>,
}

/// Thread-safe LiveKit WebRTC call media engine shared by Linux & Windows Qt 6.8 clients.
pub struct CallMediaEngine {
    session: AsyncMutex<Option<ActiveSession>>,
    state: Arc<Mutex<SharedMediaState>>,
    on_change: ChangeListenerSlot,
}

impl Default for CallMediaEngine {
    fn default() -> Self {
        Self::new()
    }
}

impl CallMediaEngine {
    pub fn new() -> Self {
        Self {
            session: AsyncMutex::new(None),
            state: Arc::new(Mutex::new(SharedMediaState::default())),
            on_change: Arc::new(Mutex::new(None)),
        }
    }

    /// Registers a lightweight callback invoked whenever call connection state, participants,
    /// speaking state, or track state changes.
    pub fn set_change_listener(&self, listener: Option<Arc<dyn Fn() + Send + Sync>>) {
        if let Ok(mut slot) = self.on_change.lock() {
            *slot = listener;
        }
    }

    fn notify_changed(on_change: &ChangeListenerSlot) {
        let cb = on_change.lock().ok().and_then(|g| g.clone());
        if let Some(cb) = cb {
            cb();
        }
    }

    pub fn snapshot(&self) -> CallMediaSnapshot {
        self.state
            .lock()
            .map(|s| s.snapshot.clone())
            .unwrap_or_default()
    }

    pub fn drain_video_frames(&self) -> Vec<DecodedVideoFrame> {
        self.state
            .lock()
            .map(|mut s| s.latest_frames.drain().map(|(_, v)| v).collect())
            .unwrap_or_default()
    }

    /// Connects to a LiveKit SFU room using credentials issued by `alkemio-core::join_call`.
    pub async fn connect(
        &self,
        livekit_url: &str,
        jwt: &str,
        own_display_name: &str,
        enable_mic: bool,
        enable_camera: bool,
    ) -> CallMediaResult<()> {
        if livekit_url.trim().is_empty() || jwt.trim().is_empty() {
            return Err(CallMediaError::InvalidArgument(
                "livekit_url and jwt must be non-empty".into(),
            ));
        }

        // Tear down any previous session cleanly before connecting.
        self.disconnect().await;

        {
            if let Ok(mut st) = self.state.lock() {
                st.snapshot.connection_state = CallConnectionState::Connecting;
                st.snapshot.error_message = None;
                st.snapshot.is_mic_enabled = enable_mic;
                st.snapshot.is_camera_enabled = enable_camera;
                st.snapshot.is_screen_sharing = false;
                st.snapshot.participants.clear();
                st.active_speakers.clear();
                st.latest_frames.clear();
            }
        }
        Self::notify_changed(&self.on_change);

        let mut opts = RoomOptions::default();
        opts.auto_subscribe = true;
        opts.adaptive_stream = true;
        opts.dynacast = true;

        let (room, mut events) = match Room::connect(livekit_url, jwt, opts).await {
            Ok(pair) => pair,
            Err(err) => {
                if let Ok(mut st) = self.state.lock() {
                    st.snapshot.connection_state = CallConnectionState::Failed;
                    st.snapshot.error_message = Some(err.to_string());
                }
                Self::notify_changed(&self.on_change);
                return Err(CallMediaError::Room(err.to_string()));
            }
        };
        let room = Arc::new(room);

        // Initialize platform VoIP Audio Device Module (AEC + NS + AGC). Degrade gracefully on
        // headless / offscreen hosts without audio hardware.
        let mut platform_audio = match PlatformAudio::new() {
            Ok(audio) => {
                if let Err(err) =
                    audio.configure_audio_processing(AudioProcessingOptions::default())
                {
                    warn!(error = %err, "Failed to configure WebRTC audio processing");
                }
                Some(audio)
            }
            Err(err) => {
                warn!(error = %err, "PlatformAudio unavailable (headless or no audio device)");
                None
            }
        };

        let mut mic_pub = None;
        if let Some(ref audio) = platform_audio {
            let mic_track = LocalAudioTrack::create_audio_track("microphone", audio.rtc_source());
            let pub_opts = TrackPublishOptions {
                source: TrackSource::Microphone,
                ..Default::default()
            };
            match room
                .local_participant()
                .publish_track(LocalTrack::Audio(mic_track), pub_opts)
                .await
            {
                Ok(publication) => {
                    if !enable_mic {
                        publication.mute();
                    }
                    mic_pub = Some(publication);
                }
                Err(err) => {
                    warn!(error = %err, "Failed to publish local microphone track");
                    platform_audio.take();
                }
            }
        }

        let mut camera_source = None;
        let mut camera_pub = None;
        if enable_camera {
            let source = NativeVideoSource::new(
                VideoResolution {
                    width: 1280,
                    height: 720,
                },
                false,
            );
            let track = LocalVideoTrack::create_video_track(
                "camera",
                RtcVideoSource::Native(source.clone()),
            );
            let pub_opts = TrackPublishOptions {
                source: TrackSource::Camera,
                simulcast: false,
                ..Default::default()
            };
            match room
                .local_participant()
                .publish_track(LocalTrack::Video(track), pub_opts)
                .await
            {
                Ok(publication) => {
                    camera_source = Some(source);
                    camera_pub = Some(publication);
                }
                Err(err) => {
                    warn!(error = %err, "Failed to publish initial camera track");
                }
            }
        }

        let video_tasks: Arc<Mutex<HashMap<TrackSid, JoinHandle<()>>>> =
            Arc::new(Mutex::new(HashMap::new()));
        let own_name = own_display_name.trim().to_owned();

        // Populate initial participants & subscribe to any already-present remote video tracks.
        Self::refresh_snapshot(
            &room,
            &own_name,
            &self.state,
            Some(CallConnectionState::Connected),
            None,
            mic_pub.as_ref().is_some_and(|p| !p.is_muted()),
            camera_pub.is_some(),
            false,
        );
        Self::attach_existing_remote_video_tracks(
            &room,
            &self.state,
            &self.on_change,
            &video_tasks,
        );
        Self::notify_changed(&self.on_change);

        let room_for_loop = Arc::clone(&room);
        let state_for_loop = Arc::clone(&self.state);
        let on_change_for_loop = Arc::clone(&self.on_change);
        let tasks_for_loop = Arc::clone(&video_tasks);
        let own_name_for_loop = own_name.clone();

        let event_task = tokio::spawn(async move {
            while let Some(ev) = events.recv().await {
                match ev {
                    RoomEvent::TrackSubscribed {
                        track: RemoteTrack::Video(video_track),
                        publication,
                        participant,
                    } => {
                        let is_screen = publication.source() == TrackSource::Screenshare;
                        let pid = participant.identity().0;
                        let sid = publication.sid();
                        Self::spawn_remote_video_reader(
                            pid,
                            is_screen,
                            sid,
                            video_track.rtc_track(),
                            &state_for_loop,
                            &on_change_for_loop,
                            &tasks_for_loop,
                        );
                    }
                    RoomEvent::TrackUnsubscribed {
                        publication,
                        participant,
                        ..
                    } => {
                        let sid = publication.sid();
                        if let Ok(mut map) = tasks_for_loop.lock()
                            && let Some(handle) = map.remove(&sid)
                        {
                            handle.abort();
                        }
                        let is_screen = publication.source() == TrackSource::Screenshare;
                        if let Ok(mut st) = state_for_loop.lock() {
                            st.latest_frames
                                .remove(&(participant.identity().0, is_screen));
                        }
                    }
                    RoomEvent::ActiveSpeakersChanged { speakers } => {
                        if let Ok(mut st) = state_for_loop.lock() {
                            st.active_speakers =
                                speakers.into_iter().map(|p| p.identity().0).collect();
                        }
                    }
                    RoomEvent::Reconnecting => {
                        if let Ok(mut st) = state_for_loop.lock() {
                            st.snapshot.connection_state = CallConnectionState::Reconnecting;
                        }
                    }
                    RoomEvent::Reconnected => {
                        if let Ok(mut st) = state_for_loop.lock() {
                            st.snapshot.connection_state = CallConnectionState::Connected;
                            st.snapshot.error_message = None;
                        }
                    }
                    RoomEvent::Disconnected { reason } => {
                        if let Ok(mut st) = state_for_loop.lock() {
                            st.snapshot.connection_state = CallConnectionState::Disconnected;
                            st.snapshot.error_message = Some(format!("{reason:?}"));
                            st.snapshot.participants.clear();
                            st.active_speakers.clear();
                            st.latest_frames.clear();
                        }
                        Self::notify_changed(&on_change_for_loop);
                        break;
                    }
                    RoomEvent::ParticipantConnected(_)
                    | RoomEvent::ParticipantActive(_)
                    | RoomEvent::ParticipantDisconnected(_)
                    | RoomEvent::TrackMuted { .. }
                    | RoomEvent::TrackUnmuted { .. }
                    | RoomEvent::TrackPublished { .. }
                    | RoomEvent::TrackUnpublished { .. }
                    | RoomEvent::LocalTrackPublished { .. }
                    | RoomEvent::LocalTrackUnpublished { .. }
                    | RoomEvent::ParticipantNameChanged { .. } => {}
                    _ => continue,
                }

                let (mic_on, cam_on, screen_on) = state_for_loop
                    .lock()
                    .map(|st| {
                        (
                            st.snapshot.is_mic_enabled,
                            st.snapshot.is_camera_enabled,
                            st.snapshot.is_screen_sharing,
                        )
                    })
                    .unwrap_or((false, false, false));
                Self::refresh_snapshot(
                    &room_for_loop,
                    &own_name_for_loop,
                    &state_for_loop,
                    None,
                    None,
                    mic_on,
                    cam_on,
                    screen_on,
                );
                Self::notify_changed(&on_change_for_loop);
            }
        });

        let mut guard = self.session.lock().await;
        *guard = Some(ActiveSession {
            room,
            own_display_name: own_name,
            platform_audio,
            mic_pub,
            camera_source,
            camera_pub,
            screen_source: None,
            screen_pub: None,
            event_task,
            video_tasks,
        });
        Ok(())
    }

    pub async fn disconnect(&self) {
        let existing = self.session.lock().await.take();
        if let Some(sess) = existing {
            sess.event_task.abort();
            if let Ok(mut map) = sess.video_tasks.lock() {
                for (_, handle) in map.drain() {
                    handle.abort();
                }
            }
            if let Some(pub_track) = sess.screen_pub {
                let _ = sess
                    .room
                    .local_participant()
                    .unpublish_track(&pub_track.sid())
                    .await;
            }
            if let Some(pub_track) = sess.camera_pub {
                let _ = sess
                    .room
                    .local_participant()
                    .unpublish_track(&pub_track.sid())
                    .await;
            }
            if let Some(pub_track) = sess.mic_pub {
                let _ = sess
                    .room
                    .local_participant()
                    .unpublish_track(&pub_track.sid())
                    .await;
            }
            let _ = sess.room.close().await;
            drop(sess.platform_audio);
        }

        if let Ok(mut st) = self.state.lock() {
            st.snapshot = CallMediaSnapshot::default();
            st.active_speakers.clear();
            st.latest_frames.clear();
        }
        Self::notify_changed(&self.on_change);
    }

    pub async fn set_mic_enabled(&self, enabled: bool) -> CallMediaResult<()> {
        let mut guard = self.session.lock().await;
        let sess = guard.as_mut().ok_or(CallMediaError::NotConnected)?;

        if let Some(ref publication) = sess.mic_pub {
            if enabled {
                publication.unmute();
            } else {
                publication.mute();
            }
        } else if enabled {
            let audio = match sess.platform_audio.as_ref() {
                Some(a) => a.clone(),
                None => {
                    let created =
                        PlatformAudio::new().map_err(|e| CallMediaError::Audio(e.to_string()))?;
                    let _ = created.configure_audio_processing(AudioProcessingOptions::default());
                    sess.platform_audio = Some(created.clone());
                    created
                }
            };
            let track = LocalAudioTrack::create_audio_track("microphone", audio.rtc_source());
            let pub_opts = TrackPublishOptions {
                source: TrackSource::Microphone,
                ..Default::default()
            };
            let publication = sess
                .room
                .local_participant()
                .publish_track(LocalTrack::Audio(track), pub_opts)
                .await
                .map_err(|e| CallMediaError::Room(e.to_string()))?;
            sess.mic_pub = Some(publication);
        }

        Self::refresh_snapshot(
            &sess.room,
            &sess.own_display_name,
            &self.state,
            None,
            None,
            enabled,
            sess.camera_pub.is_some(),
            sess.screen_pub.is_some(),
        );
        drop(guard);
        Self::notify_changed(&self.on_change);
        Ok(())
    }

    pub async fn set_camera_enabled(&self, enabled: bool) -> CallMediaResult<()> {
        let mut guard = self.session.lock().await;
        let sess = guard.as_mut().ok_or(CallMediaError::NotConnected)?;

        if enabled {
            if sess.camera_pub.is_none() {
                let source = NativeVideoSource::new(
                    VideoResolution {
                        width: 1280,
                        height: 720,
                    },
                    false,
                );
                let track = LocalVideoTrack::create_video_track(
                    "camera",
                    RtcVideoSource::Native(source.clone()),
                );
                let pub_opts = TrackPublishOptions {
                    source: TrackSource::Camera,
                    simulcast: false,
                    ..Default::default()
                };
                let publication = sess
                    .room
                    .local_participant()
                    .publish_track(LocalTrack::Video(track), pub_opts)
                    .await
                    .map_err(|e| CallMediaError::Room(e.to_string()))?;
                sess.camera_source = Some(source);
                sess.camera_pub = Some(publication);
            }
        } else {
            if let Some(publication) = sess.camera_pub.take() {
                let _ = sess
                    .room
                    .local_participant()
                    .unpublish_track(&publication.sid())
                    .await;
            }
            sess.camera_source = None;
        }

        Self::refresh_snapshot(
            &sess.room,
            &sess.own_display_name,
            &self.state,
            None,
            None,
            sess.mic_pub.as_ref().is_some_and(|p| !p.is_muted()),
            sess.camera_pub.is_some(),
            sess.screen_pub.is_some(),
        );
        drop(guard);
        Self::notify_changed(&self.on_change);
        Ok(())
    }

    pub async fn push_camera_frame_rgba(
        &self,
        width: u32,
        height: u32,
        stride: u32,
        rgba: &[u8],
    ) -> CallMediaResult<()> {
        let i420 = rgba_to_i420_buffer(width, height, stride, rgba)?;
        let guard = self.session.lock().await;
        let sess = guard.as_ref().ok_or(CallMediaError::NotConnected)?;
        let Some(ref source) = sess.camera_source else {
            return Ok(());
        };
        let frame = VideoFrame {
            rotation: VideoRotation::VideoRotation0,
            buffer: i420,
            timestamp_us: unix_now_us(),
            frame_metadata: None,
        };
        source.capture_frame(&frame);
        Ok(())
    }

    pub async fn start_screen_share(
        &self,
        width: u32,
        height: u32,
        target_fps: u32,
    ) -> CallMediaResult<()> {
        let w = width.clamp(320, MAX_VIDEO_FRAME_DIM);
        let h = height.clamp(240, MAX_VIDEO_FRAME_DIM);
        let fps = target_fps.clamp(5, 60) as f64;

        let mut guard = self.session.lock().await;
        let sess = guard.as_mut().ok_or(CallMediaError::NotConnected)?;

        if let Some(prev) = sess.screen_pub.take() {
            let _ = sess
                .room
                .local_participant()
                .unpublish_track(&prev.sid())
                .await;
        }

        let source = NativeVideoSource::new(
            VideoResolution {
                width: w,
                height: h,
            },
            true,
        );
        let track = LocalVideoTrack::create_video_track(
            "screen_share",
            RtcVideoSource::Native(source.clone()),
        );
        let pub_opts = TrackPublishOptions {
            source: TrackSource::Screenshare,
            simulcast: false,
            video_encoding: Some(VideoEncoding {
                max_bitrate: if fps > 20.0 { 4_000_000 } else { 2_500_000 },
                max_framerate: fps,
            }),
            ..Default::default()
        };
        let publication = sess
            .room
            .local_participant()
            .publish_track(LocalTrack::Video(track), pub_opts)
            .await
            .map_err(|e| CallMediaError::Room(e.to_string()))?;

        sess.screen_source = Some(source);
        sess.screen_pub = Some(publication);

        Self::refresh_snapshot(
            &sess.room,
            &sess.own_display_name,
            &self.state,
            None,
            None,
            sess.mic_pub.as_ref().is_some_and(|p| !p.is_muted()),
            sess.camera_pub.is_some(),
            true,
        );
        drop(guard);
        Self::notify_changed(&self.on_change);
        Ok(())
    }

    pub async fn push_screen_frame_rgba(
        &self,
        width: u32,
        height: u32,
        stride: u32,
        rgba: &[u8],
    ) -> CallMediaResult<()> {
        let i420 = rgba_to_i420_buffer(width, height, stride, rgba)?;
        let guard = self.session.lock().await;
        let sess = guard.as_ref().ok_or(CallMediaError::NotConnected)?;
        let Some(ref source) = sess.screen_source else {
            return Ok(());
        };
        let frame = VideoFrame {
            rotation: VideoRotation::VideoRotation0,
            buffer: i420,
            timestamp_us: unix_now_us(),
            frame_metadata: None,
        };
        source.capture_frame(&frame);
        Ok(())
    }

    pub async fn stop_screen_share(&self) -> CallMediaResult<()> {
        let mut guard = self.session.lock().await;
        let Some(sess) = guard.as_mut() else {
            return Ok(());
        };
        if let Some(publication) = sess.screen_pub.take() {
            let _ = sess
                .room
                .local_participant()
                .unpublish_track(&publication.sid())
                .await;
        }
        sess.screen_source = None;

        Self::refresh_snapshot(
            &sess.room,
            &sess.own_display_name,
            &self.state,
            None,
            None,
            sess.mic_pub.as_ref().is_some_and(|p| !p.is_muted()),
            sess.camera_pub.is_some(),
            false,
        );
        drop(guard);
        Self::notify_changed(&self.on_change);
        Ok(())
    }

    pub async fn list_audio_devices(&self) -> (Vec<CallAudioDeviceInfo>, Vec<CallAudioDeviceInfo>) {
        let active_audio = self
            .session
            .lock()
            .await
            .as_ref()
            .and_then(|s| s.platform_audio.clone());
        let audio = match active_audio {
            Some(a) => Some(a),
            None => PlatformAudio::new().ok(),
        };
        let Some(audio) = audio else {
            return (Vec::new(), Vec::new());
        };
        let inputs = audio
            .recording_devices()
            .map(|d| CallAudioDeviceInfo {
                id: d.id.as_str().to_owned(),
                name: d.name,
                is_default: d.index == 0,
            })
            .collect();
        let outputs = audio
            .playout_devices()
            .map(|d| CallAudioDeviceInfo {
                id: d.id.as_str().to_owned(),
                name: d.name,
                is_default: d.index == 0,
            })
            .collect();
        (inputs, outputs)
    }

    pub async fn set_audio_input(&self, device_id: &str) -> CallMediaResult<()> {
        let guard = self.session.lock().await;
        let audio = guard
            .as_ref()
            .and_then(|s| s.platform_audio.as_ref())
            .ok_or_else(|| CallMediaError::Audio("platform audio not active".into()))?;
        let id = RecordingDeviceId::from_unchecked_guid(device_id);
        audio
            .switch_recording_device(&id)
            .map_err(|e| CallMediaError::Audio(e.to_string()))
    }

    pub async fn set_audio_output(&self, device_id: &str) -> CallMediaResult<()> {
        let guard = self.session.lock().await;
        let audio = guard
            .as_ref()
            .and_then(|s| s.platform_audio.as_ref())
            .ok_or_else(|| CallMediaError::Audio("platform audio not active".into()))?;
        let id = PlayoutDeviceId::from_unchecked_guid(device_id);
        audio
            .switch_playout_device(&id)
            .map_err(|e| CallMediaError::Audio(e.to_string()))
    }

    fn attach_existing_remote_video_tracks(
        room: &Room,
        state: &Arc<Mutex<SharedMediaState>>,
        on_change: &ChangeListenerSlot,
        video_tasks: &Arc<Mutex<HashMap<TrackSid, JoinHandle<()>>>>,
    ) {
        for (_, remote) in room.remote_participants() {
            for (sid, pub_track) in remote.track_publications() {
                if let Some(RemoteTrack::Video(video_track)) = pub_track.track() {
                    let is_screen = pub_track.source() == TrackSource::Screenshare;
                    Self::spawn_remote_video_reader(
                        remote.identity().0,
                        is_screen,
                        sid,
                        video_track.rtc_track(),
                        state,
                        on_change,
                        video_tasks,
                    );
                }
            }
        }
    }

    fn spawn_remote_video_reader(
        participant_id: String,
        is_screen_share: bool,
        sid: TrackSid,
        rtc_track: livekit::webrtc::video_track::RtcVideoTrack,
        state: &Arc<Mutex<SharedMediaState>>,
        on_change: &ChangeListenerSlot,
        video_tasks: &Arc<Mutex<HashMap<TrackSid, JoinHandle<()>>>>,
    ) {
        let state = Arc::clone(state);
        let on_change = Arc::clone(on_change);
        let handle = tokio::spawn(async move {
            let mut stream = NativeVideoStream::new(rtc_track);
            while let Some(frame) = stream.next().await {
                let i420 = frame.buffer.to_i420();
                match i420_buffer_to_rgba(&i420) {
                    Ok((width, height, stride, rgba)) => {
                        let decoded = DecodedVideoFrame {
                            participant_id: participant_id.clone(),
                            is_screen_share,
                            width,
                            height,
                            stride,
                            rgba,
                        };
                        if let Ok(mut st) = state.lock() {
                            st.latest_frames
                                .insert((participant_id.clone(), is_screen_share), decoded);
                        }
                        Self::notify_changed(&on_change);
                    }
                    Err(err) => {
                        debug!(error = %err, "Skipping malformed remote video frame");
                    }
                }
            }
        });
        if let Ok(mut map) = video_tasks.lock()
            && let Some(prev) = map.insert(sid, handle)
        {
            prev.abort();
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn refresh_snapshot(
        room: &Room,
        own_display_name: &str,
        state: &Arc<Mutex<SharedMediaState>>,
        override_connection: Option<CallConnectionState>,
        override_error: Option<Option<String>>,
        is_mic_enabled: bool,
        is_camera_enabled: bool,
        is_screen_sharing: bool,
    ) {
        let Ok(mut st) = state.lock() else {
            return;
        };
        if let Some(conn) = override_connection {
            st.snapshot.connection_state = conn;
        }
        if let Some(err) = override_error {
            st.snapshot.error_message = err;
        }
        st.snapshot.is_mic_enabled = is_mic_enabled;
        st.snapshot.is_camera_enabled = is_camera_enabled;
        st.snapshot.is_screen_sharing = is_screen_sharing;

        let local = room.local_participant();
        let local_id = local.identity().0;
        let monogram_source = if !own_display_name.is_empty() {
            own_display_name.to_owned()
        } else {
            let n = local.name();
            if n.trim().is_empty() {
                "You".to_owned()
            } else {
                n
            }
        };

        let mut participants = Vec::new();
        participants.push(CallMediaParticipant {
            id: local_id.clone(),
            identity: local_id.clone(),
            display_name: normalize_call_participant_name(&monogram_source, true),
            avatar_monogram: compute_avatar_monogram(&monogram_source),
            avatar_color_index: compute_avatar_color_index(&local_id),
            is_local: true,
            is_speaking: st.active_speakers.contains(&local_id),
            is_muted: !is_mic_enabled,
            has_camera: is_camera_enabled,
            has_screen_share: is_screen_sharing,
        });

        let mut remotes: Vec<CallMediaParticipant> = room
            .remote_participants()
            .into_values()
            .map(|remote| {
                let id = remote.identity().0;
                let raw_name = remote.name();
                let label_src = if raw_name.trim().is_empty() {
                    &id
                } else {
                    &raw_name
                };
                let display_name = normalize_call_participant_name(label_src, false);
                let mut is_muted = true;
                let mut has_camera = false;
                let mut has_screen_share = false;
                for pub_track in remote.track_publications().values() {
                    match pub_track.source() {
                        TrackSource::Microphone => {
                            if !pub_track.is_muted() {
                                is_muted = false;
                            }
                        }
                        TrackSource::Camera => {
                            if pub_track.track().is_some() && !pub_track.is_muted() {
                                has_camera = true;
                            }
                        }
                        TrackSource::Screenshare => {
                            if pub_track.track().is_some() && !pub_track.is_muted() {
                                has_screen_share = true;
                            }
                        }
                        _ => {}
                    }
                }
                CallMediaParticipant {
                    avatar_monogram: compute_avatar_monogram(&display_name),
                    avatar_color_index: compute_avatar_color_index(&id),
                    is_speaking: st.active_speakers.contains(&id),
                    identity: id.clone(),
                    id,
                    display_name,
                    is_local: false,
                    is_muted,
                    has_camera,
                    has_screen_share,
                }
            })
            .collect();
        remotes.sort_by(|a, b| {
            a.display_name
                .to_lowercase()
                .cmp(&b.display_name.to_lowercase())
        });
        participants.extend(remotes);
        st.snapshot.participants = participants;
    }
}

fn unix_now_us() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_micros() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rgba_to_i420_to_rgba_roundtrip_preserves_rgb_channels() {
        let w = 4u32;
        let h = 4u32;
        let stride = w * 4;
        // Solid red block: [R=255, G=0, B=0, A=255]
        let mut red = Vec::with_capacity((stride * h) as usize);
        for _ in 0..(w * h) {
            red.extend_from_slice(&[255, 0, 0, 255]);
        }
        let i420 = rgba_to_i420_buffer(w, h, stride, &red).expect("red rgba->i420");
        let (ow, oh, ostride, out) = i420_buffer_to_rgba(&i420).expect("red i420->rgba");
        assert_eq!((ow, oh, ostride), (w, h, stride));
        assert!(
            out[0] > 210,
            "expected strong R channel, got {:?}",
            &out[..4]
        );
        assert!(out[1] < 40, "expected low G channel, got {:?}", &out[..4]);
        assert!(out[2] < 40, "expected low B channel, got {:?}", &out[..4]);
        assert_eq!(out[3], 255);

        // Solid blue block: [R=0, G=0, B=255, A=255] (catches RGBA/BGRA channel swaps!)
        let mut blue = Vec::with_capacity((stride * h) as usize);
        for _ in 0..(w * h) {
            blue.extend_from_slice(&[0, 0, 255, 255]);
        }
        let i420_b = rgba_to_i420_buffer(w, h, stride, &blue).expect("blue rgba->i420");
        let (_, _, _, out_b) = i420_buffer_to_rgba(&i420_b).expect("blue i420->rgba");
        assert!(
            out_b[0] < 40,
            "expected low R channel, got {:?}",
            &out_b[..4]
        );
        assert!(
            out_b[2] > 210,
            "expected strong B channel, got {:?}",
            &out_b[..4]
        );
    }

    #[test]
    fn rejects_invalid_video_frame_dimensions_and_short_buffers() {
        assert!(rgba_to_i420_buffer(0, 4, 16, &[0; 64]).is_err());
        assert!(rgba_to_i420_buffer(4, 4, 8, &[0; 64]).is_err());
        assert!(rgba_to_i420_buffer(4, 4, 16, &[0; 32]).is_err());
        assert!(rgba_to_i420_buffer(MAX_VIDEO_FRAME_DIM + 2, 4, 40000, &[0; 64]).is_err());
    }

    #[tokio::test]
    async fn initial_snapshot_is_disconnected_and_disconnect_is_idempotent() {
        let engine = CallMediaEngine::new();
        assert_eq!(
            engine.snapshot().connection_state,
            CallConnectionState::Disconnected
        );
        assert!(engine.drain_video_frames().is_empty());
        engine.disconnect().await;
        assert_eq!(
            engine.snapshot().connection_state,
            CallConnectionState::Disconnected
        );
    }
}
