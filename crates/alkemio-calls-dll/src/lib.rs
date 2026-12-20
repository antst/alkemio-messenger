//! Pure C-ABI DLL boundary around `alkemio-calls` (LiveKit WebRTC).
//!
//! On Windows MSVC, Google/LiveKit's prebuilt `webrtc.lib` is compiled with the static CRT
//! (`/MT`, `MT_StaticRelease`), whereas Qt 6.8 is compiled with the dynamic CRT (`/MD`,
//! `MD_DynamicRelease`). Isolating `alkemio-calls` inside `alkemio_calls.dll` compiled with
//! `+crt-static` seals `/MT` cleanly inside this DLL while `alkemio-desktop.exe` and
//! `alkemio_cpp_bridge.lib` remain 100% `/MD`.
//!
//! Heap safety invariant:
//! - Callers borrow inputs as `(ptr, len)` slices; the DLL never frees caller memory.
//! - Every returned [`AlkemioCallsBuf`] is allocated on this DLL's heap and MUST be freed by
//!   calling [`alkemio_calls_free_buf`].

use std::ffi::c_void;
use std::ptr;
use std::slice;
use std::sync::Arc;

use alkemio_calls::{CallMediaEngine, CallMediaError, DecodedVideoFrame};
use alkemio_domain::CallConnectionState;
use serde::Serialize;

pub const STATUS_OK: i32 = 0;
pub const STATUS_INVALID_ARGUMENT: i32 = 1;
pub const STATUS_NOT_CONNECTED: i32 = 2;
pub const STATUS_CANCELLED: i32 = 3;
pub const STATUS_ROOM: i32 = 4;
pub const STATUS_AUDIO: i32 = 5;

/// Owned byte buffer allocated inside `alkemio_calls.dll`.
/// Must be released via [`alkemio_calls_free_buf`].
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct AlkemioCallsBuf {
    pub ptr: *mut u8,
    pub len: usize,
    pub cap: usize,
}

impl AlkemioCallsBuf {
    pub const EMPTY: Self = Self {
        ptr: ptr::null_mut(),
        len: 0,
        cap: 0,
    };

    fn from_vec(mut v: Vec<u8>) -> Self {
        if v.is_empty() {
            return Self::EMPTY;
        }
        let buf = Self {
            ptr: v.as_mut_ptr(),
            len: v.len(),
            cap: v.capacity(),
        };
        std::mem::forget(v);
        buf
    }

    fn from_string(s: String) -> Self {
        Self::from_vec(s.into_bytes())
    }
}

/// Opaque engine handle owned by the DLL.
pub struct AlkemioCallsHandle {
    engine: Arc<CallMediaEngine>,
    rt: tokio::runtime::Runtime,
}

#[derive(Serialize)]
struct WireAudioDevice {
    id: String,
    name: String,
    is_default: bool,
}

#[derive(Serialize)]
struct WireAudioDevices {
    inputs: Vec<WireAudioDevice>,
    outputs: Vec<WireAudioDevice>,
}

#[derive(Serialize)]
struct WireParticipant {
    id: String,
    identity: String,
    display_name: String,
    avatar_monogram: String,
    avatar_color_index: u8,
    is_local: bool,
    is_speaking: bool,
    is_muted: bool,
    has_camera: bool,
    has_screen_share: bool,
}

#[derive(Serialize)]
struct WireSnapshot {
    connection_state: &'static str,
    error_message: Option<String>,
    is_mic_enabled: bool,
    is_camera_enabled: bool,
    is_screen_sharing: bool,
    participants: Vec<WireParticipant>,
}

fn connection_state_str(s: CallConnectionState) -> &'static str {
    match s {
        CallConnectionState::Disconnected => "disconnected",
        CallConnectionState::Connecting => "connecting",
        CallConnectionState::Connected => "connected",
        CallConnectionState::Reconnecting => "reconnecting",
        CallConnectionState::Failed => "failed",
    }
}

unsafe fn slice_from_raw<'a>(ptr: *const u8, len: usize) -> &'a [u8] {
    if ptr.is_null() || len == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(ptr, len) }
    }
}

unsafe fn str_from_raw<'a>(ptr: *const u8, len: usize) -> Result<&'a str, CallMediaError> {
    let bytes = unsafe { slice_from_raw(ptr, len) };
    std::str::from_utf8(bytes)
        .map_err(|e| CallMediaError::InvalidArgument(format!("invalid utf-8 argument: {e}")))
}

unsafe fn write_err(out_err: *mut AlkemioCallsBuf, err: CallMediaError) -> i32 {
    let (code, msg) = match err {
        CallMediaError::InvalidArgument(m) => (STATUS_INVALID_ARGUMENT, m),
        CallMediaError::NotConnected => (STATUS_NOT_CONNECTED, "not connected to a call".into()),
        CallMediaError::Cancelled => (STATUS_CANCELLED, "call connection cancelled".into()),
        CallMediaError::Room(m) => (STATUS_ROOM, m),
        CallMediaError::Audio(m) => (STATUS_AUDIO, m),
    };
    if !out_err.is_null() {
        unsafe {
            *out_err = AlkemioCallsBuf::from_string(msg);
        }
    }
    code
}

unsafe fn clear_err(out_err: *mut AlkemioCallsBuf) {
    if !out_err.is_null() {
        unsafe {
            *out_err = AlkemioCallsBuf::EMPTY;
        }
    }
}

fn encode_video_frames(frames: Vec<DecodedVideoFrame>) -> Vec<u8> {
    let total_bytes: usize = 4 + frames
        .iter()
        .map(|f| 4 + f.participant_id.len() + 1 + 4 + 4 + 4 + 4 + f.rgba.len())
        .sum::<usize>();
    let mut out = Vec::with_capacity(total_bytes);
    out.extend_from_slice(&(frames.len() as u32).to_le_bytes());
    for f in frames {
        let id_bytes = f.participant_id.as_bytes();
        out.extend_from_slice(&(id_bytes.len() as u32).to_le_bytes());
        out.extend_from_slice(id_bytes);
        out.push(u8::from(f.is_screen_share));
        out.extend_from_slice(&f.width.to_le_bytes());
        out.extend_from_slice(&f.height.to_le_bytes());
        out.extend_from_slice(&f.stride.to_le_bytes());
        out.extend_from_slice(&(f.rgba.len() as u32).to_le_bytes());
        out.extend_from_slice(&f.rgba);
    }
    out
}

#[unsafe(no_mangle)]
pub extern "C" fn alkemio_calls_create() -> *mut AlkemioCallsHandle {
    let Ok(rt) = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .thread_name("alkemio-calls-dll")
        .build()
    else {
        return ptr::null_mut();
    };
    let handle = Box::new(AlkemioCallsHandle {
        engine: Arc::new(CallMediaEngine::new()),
        rt,
    });
    Box::into_raw(handle)
}

/// # Safety
/// `handle` must be null or a pointer returned by [`alkemio_calls_create`] not yet destroyed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_destroy(handle: *mut AlkemioCallsHandle) {
    if handle.is_null() {
        return;
    }
    let boxed = unsafe { Box::from_raw(handle) };
    boxed.engine.set_change_listener(None);
    let engine = Arc::clone(&boxed.engine);
    boxed.rt.block_on(engine.disconnect());
    drop(boxed);
}

/// # Safety
/// `buf` must be empty or a value previously returned by this DLL and not yet freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_free_buf(buf: AlkemioCallsBuf) {
    if !buf.ptr.is_null() && buf.cap > 0 {
        unsafe {
            let _ = Vec::from_raw_parts(buf.ptr, buf.len, buf.cap);
        }
    }
}

/// # Safety
/// `handle` must be a valid pointer from [`alkemio_calls_create`]; if `cb` is `Some`,
/// `user_data` must remain valid until cleared with `None` or [`alkemio_calls_destroy`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_set_change_listener(
    handle: *mut AlkemioCallsHandle,
    cb: Option<extern "C" fn(*mut c_void)>,
    user_data: *mut c_void,
) {
    if handle.is_null() {
        return;
    }
    let h = unsafe { &*handle };
    match cb {
        Some(func) => {
            let addr = user_data as usize;
            h.engine.set_change_listener(Some(Arc::new(move || {
                func(addr as *mut c_void);
            })));
        }
        None => h.engine.set_change_listener(None),
    }
}

/// # Safety
/// All non-null pointers must be valid for their respective lengths; `out_err` may be null.
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn alkemio_calls_connect(
    handle: *mut AlkemioCallsHandle,
    livekit_url_ptr: *const u8,
    livekit_url_len: usize,
    jwt_ptr: *const u8,
    jwt_len: usize,
    own_name_ptr: *const u8,
    own_name_len: usize,
    enable_mic: bool,
    enable_camera: bool,
    out_err: *mut AlkemioCallsBuf,
) -> i32 {
    unsafe { clear_err(out_err) };
    if handle.is_null() {
        return unsafe {
            write_err(
                out_err,
                CallMediaError::InvalidArgument("null handle".into()),
            )
        };
    }
    let h = unsafe { &*handle };
    let url = match unsafe { str_from_raw(livekit_url_ptr, livekit_url_len) } {
        Ok(s) => s,
        Err(e) => return unsafe { write_err(out_err, e) },
    };
    let jwt = match unsafe { str_from_raw(jwt_ptr, jwt_len) } {
        Ok(s) => s,
        Err(e) => return unsafe { write_err(out_err, e) },
    };
    let own_name = match unsafe { str_from_raw(own_name_ptr, own_name_len) } {
        Ok(s) => s,
        Err(e) => return unsafe { write_err(out_err, e) },
    };
    match h.rt.block_on(
        h.engine
            .connect(url, jwt, own_name, enable_mic, enable_camera),
    ) {
        Ok(()) => STATUS_OK,
        Err(e) => unsafe { write_err(out_err, e) },
    }
}

/// # Safety
/// `handle` must be null or valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_disconnect(handle: *mut AlkemioCallsHandle) {
    if handle.is_null() {
        return;
    }
    let h = unsafe { &*handle };
    h.rt.block_on(h.engine.disconnect());
}

/// # Safety
/// `handle` must be valid; `out_err` may be null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_set_mic_enabled(
    handle: *mut AlkemioCallsHandle,
    enabled: bool,
    out_err: *mut AlkemioCallsBuf,
) -> i32 {
    unsafe { clear_err(out_err) };
    if handle.is_null() {
        return unsafe {
            write_err(
                out_err,
                CallMediaError::InvalidArgument("null handle".into()),
            )
        };
    }
    let h = unsafe { &*handle };
    match h.rt.block_on(h.engine.set_mic_enabled(enabled)) {
        Ok(()) => STATUS_OK,
        Err(e) => unsafe { write_err(out_err, e) },
    }
}

/// # Safety
/// `handle` must be valid; `out_err` may be null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_set_camera_enabled(
    handle: *mut AlkemioCallsHandle,
    enabled: bool,
    out_err: *mut AlkemioCallsBuf,
) -> i32 {
    unsafe { clear_err(out_err) };
    if handle.is_null() {
        return unsafe {
            write_err(
                out_err,
                CallMediaError::InvalidArgument("null handle".into()),
            )
        };
    }
    let h = unsafe { &*handle };
    match h.rt.block_on(h.engine.set_camera_enabled(enabled)) {
        Ok(()) => STATUS_OK,
        Err(e) => unsafe { write_err(out_err, e) },
    }
}

/// # Safety
/// `handle` and `rgba_ptr` must be valid for `rgba_len` bytes; `out_err` may be null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_push_camera_frame_rgba(
    handle: *mut AlkemioCallsHandle,
    width: u32,
    height: u32,
    stride: u32,
    rgba_ptr: *const u8,
    rgba_len: usize,
    out_err: *mut AlkemioCallsBuf,
) -> i32 {
    unsafe { clear_err(out_err) };
    if handle.is_null() {
        return unsafe {
            write_err(
                out_err,
                CallMediaError::InvalidArgument("null handle".into()),
            )
        };
    }
    let h = unsafe { &*handle };
    let rgba = unsafe { slice_from_raw(rgba_ptr, rgba_len) };
    match h
        .rt
        .block_on(h.engine.push_camera_frame_rgba(width, height, stride, rgba))
    {
        Ok(()) => STATUS_OK,
        Err(e) => unsafe { write_err(out_err, e) },
    }
}

/// # Safety
/// `handle` must be valid; `out_err` may be null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_start_screen_share(
    handle: *mut AlkemioCallsHandle,
    width: u32,
    height: u32,
    target_fps: u32,
    out_err: *mut AlkemioCallsBuf,
) -> i32 {
    unsafe { clear_err(out_err) };
    if handle.is_null() {
        return unsafe {
            write_err(
                out_err,
                CallMediaError::InvalidArgument("null handle".into()),
            )
        };
    }
    let h = unsafe { &*handle };
    match h
        .rt
        .block_on(h.engine.start_screen_share(width, height, target_fps))
    {
        Ok(()) => STATUS_OK,
        Err(e) => unsafe { write_err(out_err, e) },
    }
}

/// # Safety
/// `handle` and `rgba_ptr` must be valid for `rgba_len` bytes; `out_err` may be null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_push_screen_frame_rgba(
    handle: *mut AlkemioCallsHandle,
    width: u32,
    height: u32,
    stride: u32,
    rgba_ptr: *const u8,
    rgba_len: usize,
    out_err: *mut AlkemioCallsBuf,
) -> i32 {
    unsafe { clear_err(out_err) };
    if handle.is_null() {
        return unsafe {
            write_err(
                out_err,
                CallMediaError::InvalidArgument("null handle".into()),
            )
        };
    }
    let h = unsafe { &*handle };
    let rgba = unsafe { slice_from_raw(rgba_ptr, rgba_len) };
    match h
        .rt
        .block_on(h.engine.push_screen_frame_rgba(width, height, stride, rgba))
    {
        Ok(()) => STATUS_OK,
        Err(e) => unsafe { write_err(out_err, e) },
    }
}

/// # Safety
/// `handle` must be valid; `out_err` may be null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_stop_screen_share(
    handle: *mut AlkemioCallsHandle,
    out_err: *mut AlkemioCallsBuf,
) -> i32 {
    unsafe { clear_err(out_err) };
    if handle.is_null() {
        return unsafe {
            write_err(
                out_err,
                CallMediaError::InvalidArgument("null handle".into()),
            )
        };
    }
    let h = unsafe { &*handle };
    match h.rt.block_on(h.engine.stop_screen_share()) {
        Ok(()) => STATUS_OK,
        Err(e) => unsafe { write_err(out_err, e) },
    }
}

/// # Safety
/// `handle` must be valid. Returned buffer must be freed via [`alkemio_calls_free_buf`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_list_audio_devices(
    handle: *mut AlkemioCallsHandle,
) -> AlkemioCallsBuf {
    if handle.is_null() {
        return AlkemioCallsBuf::EMPTY;
    }
    let h = unsafe { &*handle };
    let (inputs, outputs) = h.rt.block_on(h.engine.list_audio_devices());
    let wire = WireAudioDevices {
        inputs: inputs
            .into_iter()
            .map(|d| WireAudioDevice {
                id: d.id,
                name: d.name,
                is_default: d.is_default,
            })
            .collect(),
        outputs: outputs
            .into_iter()
            .map(|d| WireAudioDevice {
                id: d.id,
                name: d.name,
                is_default: d.is_default,
            })
            .collect(),
    };
    match serde_json::to_vec(&wire) {
        Ok(bytes) => AlkemioCallsBuf::from_vec(bytes),
        Err(_) => AlkemioCallsBuf::EMPTY,
    }
}

/// # Safety
/// `handle` and `id_ptr` must be valid for `id_len` bytes; `out_err` may be null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_set_audio_input(
    handle: *mut AlkemioCallsHandle,
    id_ptr: *const u8,
    id_len: usize,
    out_err: *mut AlkemioCallsBuf,
) -> i32 {
    unsafe { clear_err(out_err) };
    if handle.is_null() {
        return unsafe {
            write_err(
                out_err,
                CallMediaError::InvalidArgument("null handle".into()),
            )
        };
    }
    let h = unsafe { &*handle };
    let id = match unsafe { str_from_raw(id_ptr, id_len) } {
        Ok(s) => s,
        Err(e) => return unsafe { write_err(out_err, e) },
    };
    match h.rt.block_on(h.engine.set_audio_input(id)) {
        Ok(()) => STATUS_OK,
        Err(e) => unsafe { write_err(out_err, e) },
    }
}

/// # Safety
/// `handle` and `id_ptr` must be valid for `id_len` bytes; `out_err` may be null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_set_audio_output(
    handle: *mut AlkemioCallsHandle,
    id_ptr: *const u8,
    id_len: usize,
    out_err: *mut AlkemioCallsBuf,
) -> i32 {
    unsafe { clear_err(out_err) };
    if handle.is_null() {
        return unsafe {
            write_err(
                out_err,
                CallMediaError::InvalidArgument("null handle".into()),
            )
        };
    }
    let h = unsafe { &*handle };
    let id = match unsafe { str_from_raw(id_ptr, id_len) } {
        Ok(s) => s,
        Err(e) => return unsafe { write_err(out_err, e) },
    };
    match h.rt.block_on(h.engine.set_audio_output(id)) {
        Ok(()) => STATUS_OK,
        Err(e) => unsafe { write_err(out_err, e) },
    }
}

/// # Safety
/// `handle` must be valid. Returned buffer must be freed via [`alkemio_calls_free_buf`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_snapshot(
    handle: *mut AlkemioCallsHandle,
) -> AlkemioCallsBuf {
    if handle.is_null() {
        return AlkemioCallsBuf::EMPTY;
    }
    let h = unsafe { &*handle };
    let snap = h.engine.snapshot();
    let wire = WireSnapshot {
        connection_state: connection_state_str(snap.connection_state),
        error_message: snap.error_message,
        is_mic_enabled: snap.is_mic_enabled,
        is_camera_enabled: snap.is_camera_enabled,
        is_screen_sharing: snap.is_screen_sharing,
        participants: snap
            .participants
            .into_iter()
            .map(|p| WireParticipant {
                id: p.id,
                identity: p.identity,
                display_name: p.display_name,
                avatar_monogram: p.avatar_monogram,
                avatar_color_index: p.avatar_color_index,
                is_local: p.is_local,
                is_speaking: p.is_speaking,
                is_muted: p.is_muted,
                has_camera: p.has_camera,
                has_screen_share: p.has_screen_share,
            })
            .collect(),
    };
    match serde_json::to_vec(&wire) {
        Ok(bytes) => AlkemioCallsBuf::from_vec(bytes),
        Err(_) => AlkemioCallsBuf::EMPTY,
    }
}

/// # Safety
/// `handle` must be valid. Returned buffer must be freed via [`alkemio_calls_free_buf`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn alkemio_calls_drain_video_frames(
    handle: *mut AlkemioCallsHandle,
) -> AlkemioCallsBuf {
    if handle.is_null() {
        return AlkemioCallsBuf::EMPTY;
    }
    let h = unsafe { &*handle };
    let frames = h.engine.drain_video_frames();
    AlkemioCallsBuf::from_vec(encode_video_frames(frames))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn c_abi_lifecycle_snapshot_errors_and_video_packing_work_cleanly() {
        let handle = alkemio_calls_create();
        assert!(!handle.is_null());

        unsafe {
            let snap_buf = alkemio_calls_snapshot(handle);
            assert!(!snap_buf.ptr.is_null() && snap_buf.len > 0);
            let snap_bytes = slice::from_raw_parts(snap_buf.ptr, snap_buf.len).to_vec();
            alkemio_calls_free_buf(snap_buf);
            let parsed: serde_json::Value = serde_json::from_slice(&snap_bytes).unwrap();
            assert_eq!(parsed["connection_state"], "disconnected");

            let mut err = AlkemioCallsBuf::EMPTY;
            let status = alkemio_calls_set_mic_enabled(handle, true, &mut err);
            assert_eq!(status, STATUS_NOT_CONNECTED);
            assert!(!err.ptr.is_null() && err.len > 0);
            alkemio_calls_free_buf(err);

            let frames_buf = alkemio_calls_drain_video_frames(handle);
            assert!(!frames_buf.ptr.is_null() && frames_buf.len == 4);
            let count =
                u32::from_le_bytes(slice::from_raw_parts(frames_buf.ptr, 4).try_into().unwrap());
            assert_eq!(count, 0);
            alkemio_calls_free_buf(frames_buf);

            alkemio_calls_disconnect(handle);
            alkemio_calls_destroy(handle);
        }
    }

    #[test]
    fn video_frame_binary_packer_preserves_metadata_and_rgba() {
        let packed = encode_video_frames(vec![DecodedVideoFrame {
            participant_id: "peer-1".into(),
            is_screen_share: true,
            width: 2,
            height: 2,
            stride: 8,
            rgba: vec![1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16],
        }]);
        assert_eq!(u32::from_le_bytes(packed[0..4].try_into().unwrap()), 1);
        let id_len = u32::from_le_bytes(packed[4..8].try_into().unwrap()) as usize;
        assert_eq!(&packed[8..8 + id_len], b"peer-1");
        let off = 8 + id_len;
        assert_eq!(packed[off], 1);
        assert_eq!(
            u32::from_le_bytes(packed[off + 1..off + 5].try_into().unwrap()),
            2
        );
        assert_eq!(
            u32::from_le_bytes(packed[off + 5..off + 9].try_into().unwrap()),
            2
        );
        assert_eq!(
            u32::from_le_bytes(packed[off + 9..off + 13].try_into().unwrap()),
            8
        );
        assert_eq!(
            u32::from_le_bytes(packed[off + 13..off + 17].try_into().unwrap()),
            16
        );
        assert_eq!(
            &packed[off + 17..off + 33],
            &(1u8..=16u8).collect::<Vec<_>>()[..]
        );
    }
}
