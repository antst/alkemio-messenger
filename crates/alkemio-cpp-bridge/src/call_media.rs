//! Platform-adaptive LiveKit WebRTC call media backend for `alkemio-cpp-bridge`.
//!
//! - On Unix (Linux): links `alkemio-calls` directly in-process.
//! - On Windows (MSVC): dynamically loads `alkemio_calls.dll` (compiled with `/MT` to isolate
//!   LiveKit's prebuilt `webrtc.lib`) across a heap-safe C ABI so `alkemio_cpp_bridge.lib` and
//!   Qt 6.8 remain 100% `/MD`.

use std::sync::Arc;

use alkemio_domain::CallConnectionState;

#[derive(Debug, Clone)]
pub enum BridgeCallError {
    InvalidArgument(String),
    NotConnected,
    Cancelled,
    Room(String),
    Audio(String),
}

#[derive(Debug, Clone)]
pub struct BridgeAudioDevice {
    pub id: String,
    pub name: String,
    pub is_default: bool,
}

#[derive(Debug, Clone)]
pub struct BridgeCallParticipant {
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

#[derive(Debug, Clone)]
pub struct BridgeCallSnapshot {
    pub connection_state: CallConnectionState,
    pub error_message: Option<String>,
    pub is_mic_enabled: bool,
    pub is_camera_enabled: bool,
    pub is_screen_sharing: bool,
    pub participants: Vec<BridgeCallParticipant>,
}

impl Default for BridgeCallSnapshot {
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

#[derive(Debug, Clone)]
pub struct BridgeVideoFrame {
    pub participant_id: String,
    pub is_screen_share: bool,
    pub width: u32,
    pub height: u32,
    pub stride: u32,
    pub rgba: Vec<u8>,
}

#[cfg(not(target_os = "windows"))]
mod imp {
    use super::*;
    use alkemio_calls::{CallMediaEngine, CallMediaError};

    fn map_err(err: CallMediaError) -> BridgeCallError {
        match err {
            CallMediaError::InvalidArgument(m) => BridgeCallError::InvalidArgument(m),
            CallMediaError::NotConnected => BridgeCallError::NotConnected,
            CallMediaError::Cancelled => BridgeCallError::Cancelled,
            CallMediaError::Room(m) => BridgeCallError::Room(m),
            CallMediaError::Audio(m) => BridgeCallError::Audio(m),
        }
    }

    pub struct CallMediaBackend {
        engine: CallMediaEngine,
    }

    impl CallMediaBackend {
        pub fn new() -> Self {
            Self {
                engine: CallMediaEngine::new(),
            }
        }

        pub fn set_change_listener(&self, listener: Option<Arc<dyn Fn() + Send + Sync>>) {
            self.engine.set_change_listener(listener);
        }

        pub fn connect(
            &self,
            rt: &tokio::runtime::Runtime,
            livekit_url: &str,
            jwt: &str,
            own_display_name: &str,
            enable_mic: bool,
            enable_camera: bool,
        ) -> Result<(), BridgeCallError> {
            rt.block_on(self.engine.connect(
                livekit_url,
                jwt,
                own_display_name,
                enable_mic,
                enable_camera,
            ))
            .map_err(map_err)
        }

        pub fn disconnect(&self, rt: &tokio::runtime::Runtime) {
            rt.block_on(self.engine.disconnect());
        }

        pub fn set_mic_enabled(
            &self,
            rt: &tokio::runtime::Runtime,
            enabled: bool,
        ) -> Result<(), BridgeCallError> {
            rt.block_on(self.engine.set_mic_enabled(enabled))
                .map_err(map_err)
        }

        pub fn set_camera_enabled(
            &self,
            rt: &tokio::runtime::Runtime,
            enabled: bool,
        ) -> Result<(), BridgeCallError> {
            rt.block_on(self.engine.set_camera_enabled(enabled))
                .map_err(map_err)
        }

        pub fn push_camera_frame_rgba(
            &self,
            rt: &tokio::runtime::Runtime,
            width: u32,
            height: u32,
            stride: u32,
            rgba: &[u8],
        ) -> Result<(), BridgeCallError> {
            rt.block_on(
                self.engine
                    .push_camera_frame_rgba(width, height, stride, rgba),
            )
            .map_err(map_err)
        }

        pub fn start_screen_share(
            &self,
            rt: &tokio::runtime::Runtime,
            width: u32,
            height: u32,
            target_fps: u32,
        ) -> Result<(), BridgeCallError> {
            rt.block_on(self.engine.start_screen_share(width, height, target_fps))
                .map_err(map_err)
        }

        pub fn push_screen_frame_rgba(
            &self,
            rt: &tokio::runtime::Runtime,
            width: u32,
            height: u32,
            stride: u32,
            rgba: &[u8],
        ) -> Result<(), BridgeCallError> {
            rt.block_on(
                self.engine
                    .push_screen_frame_rgba(width, height, stride, rgba),
            )
            .map_err(map_err)
        }

        pub fn stop_screen_share(
            &self,
            rt: &tokio::runtime::Runtime,
        ) -> Result<(), BridgeCallError> {
            rt.block_on(self.engine.stop_screen_share())
                .map_err(map_err)
        }

        pub fn list_audio_devices(
            &self,
            rt: &tokio::runtime::Runtime,
        ) -> (Vec<BridgeAudioDevice>, Vec<BridgeAudioDevice>) {
            let (inputs, outputs) = rt.block_on(self.engine.list_audio_devices());
            (
                inputs
                    .into_iter()
                    .map(|d| BridgeAudioDevice {
                        id: d.id,
                        name: d.name,
                        is_default: d.is_default,
                    })
                    .collect(),
                outputs
                    .into_iter()
                    .map(|d| BridgeAudioDevice {
                        id: d.id,
                        name: d.name,
                        is_default: d.is_default,
                    })
                    .collect(),
            )
        }

        pub fn set_audio_input(
            &self,
            rt: &tokio::runtime::Runtime,
            device_id: &str,
        ) -> Result<(), BridgeCallError> {
            rt.block_on(self.engine.set_audio_input(device_id))
                .map_err(map_err)
        }

        pub fn set_audio_output(
            &self,
            rt: &tokio::runtime::Runtime,
            device_id: &str,
        ) -> Result<(), BridgeCallError> {
            rt.block_on(self.engine.set_audio_output(device_id))
                .map_err(map_err)
        }

        pub fn snapshot(&self) -> BridgeCallSnapshot {
            let snap = self.engine.snapshot();
            BridgeCallSnapshot {
                connection_state: snap.connection_state,
                error_message: snap.error_message,
                is_mic_enabled: snap.is_mic_enabled,
                is_camera_enabled: snap.is_camera_enabled,
                is_screen_sharing: snap.is_screen_sharing,
                participants: snap
                    .participants
                    .into_iter()
                    .map(|p| BridgeCallParticipant {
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
            }
        }

        pub fn drain_video_frames(&self) -> Vec<BridgeVideoFrame> {
            self.engine
                .drain_video_frames()
                .into_iter()
                .map(|f| BridgeVideoFrame {
                    participant_id: f.participant_id,
                    is_screen_share: f.is_screen_share,
                    width: f.width,
                    height: f.height,
                    stride: f.stride,
                    rgba: f.rgba,
                })
                .collect()
        }
    }
}

#[cfg(target_os = "windows")]
mod imp {
    use std::ffi::{CString, OsStr, c_char, c_void};
    use std::os::windows::ffi::OsStrExt;
    use std::path::PathBuf;
    use std::ptr;
    use std::slice;
    use std::sync::Mutex;

    use serde::Deserialize;

    use super::*;

    type HModule = *mut c_void;
    type FarProc = *const c_void;

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn LoadLibraryW(lp_lib_file_name: *const u16) -> HModule;
        fn GetProcAddress(h_module: HModule, lp_proc_name: *const c_char) -> FarProc;
        fn FreeLibrary(h_lib_module: HModule) -> i32;
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct RawBuf {
        ptr: *mut u8,
        len: usize,
        cap: usize,
    }

    impl RawBuf {
        const EMPTY: Self = Self {
            ptr: ptr::null_mut(),
            len: 0,
            cap: 0,
        };
    }

    type OpaqueHandle = *mut c_void;

    type FnCreate = unsafe extern "C" fn() -> OpaqueHandle;
    type FnDestroy = unsafe extern "C" fn(OpaqueHandle);
    type FnFreeBuf = unsafe extern "C" fn(RawBuf);
    type FnSetChangeListener =
        unsafe extern "C" fn(OpaqueHandle, Option<extern "C" fn(*mut c_void)>, *mut c_void);
    type FnConnect = unsafe extern "C" fn(
        OpaqueHandle,
        *const u8,
        usize,
        *const u8,
        usize,
        *const u8,
        usize,
        bool,
        bool,
        *mut RawBuf,
    ) -> i32;
    type FnDisconnect = unsafe extern "C" fn(OpaqueHandle);
    type FnSetBool = unsafe extern "C" fn(OpaqueHandle, bool, *mut RawBuf) -> i32;
    type FnPushFrame =
        unsafe extern "C" fn(OpaqueHandle, u32, u32, u32, *const u8, usize, *mut RawBuf) -> i32;
    type FnStartShare = unsafe extern "C" fn(OpaqueHandle, u32, u32, u32, *mut RawBuf) -> i32;
    type FnStopShare = unsafe extern "C" fn(OpaqueHandle, *mut RawBuf) -> i32;
    type FnGetBuf = unsafe extern "C" fn(OpaqueHandle) -> RawBuf;
    type FnSetStr = unsafe extern "C" fn(OpaqueHandle, *const u8, usize, *mut RawBuf) -> i32;

    struct LoadedCallsApi {
        module: HModule,
        handle: OpaqueHandle,
        destroy: FnDestroy,
        free_buf: FnFreeBuf,
        set_change_listener: FnSetChangeListener,
        connect: FnConnect,
        disconnect: FnDisconnect,
        set_mic_enabled: FnSetBool,
        set_camera_enabled: FnSetBool,
        push_camera_frame_rgba: FnPushFrame,
        start_screen_share: FnStartShare,
        push_screen_frame_rgba: FnPushFrame,
        stop_screen_share: FnStopShare,
        list_audio_devices: FnGetBuf,
        set_audio_input: FnSetStr,
        set_audio_output: FnSetStr,
        snapshot: FnGetBuf,
        drain_video_frames: FnGetBuf,
    }

    // SAFETY: The underlying `CallMediaEngine` in `alkemio_calls.dll` is thread-safe (`Arc`-backed)
    // and `HModule` is process-global.
    unsafe impl Send for LoadedCallsApi {}
    unsafe impl Sync for LoadedCallsApi {}

    impl LoadedCallsApi {
        fn load() -> Result<Self, String> {
            let mut candidates: Vec<PathBuf> = Vec::new();
            if let Ok(override_path) = std::env::var("ALKEMIO_CALLS_DLL") {
                if !override_path.trim().is_empty() {
                    candidates.push(PathBuf::from(override_path));
                }
            }
            if let Ok(exe) = std::env::current_exe() {
                if let Some(dir) = exe.parent() {
                    candidates.push(dir.join("alkemio_calls_dll.dll"));
                }
            }
            candidates.push(PathBuf::from("alkemio_calls_dll.dll"));

            let mut module: HModule = ptr::null_mut();
            for path in &candidates {
                let wide: Vec<u16> = OsStr::new(path)
                    .encode_wide()
                    .chain(std::iter::once(0))
                    .collect();
                module = unsafe { LoadLibraryW(wide.as_ptr()) };
                if !module.is_null() {
                    break;
                }
            }
            if module.is_null() {
                return Err(
                    "Live calls module (alkemio_calls_dll.dll) not found next to the application."
                        .into(),
                );
            }

            unsafe fn sym<T>(module: HModule, name: &str) -> Result<T, String> {
                let c = CString::new(name).map_err(|_| format!("invalid symbol {name}"))?;
                let ptr = unsafe { GetProcAddress(module, c.as_ptr()) };
                if ptr.is_null() {
                    return Err(format!("missing symbol {name} in alkemio_calls.dll"));
                }
                Ok(unsafe { std::mem::transmute_copy::<FarProc, T>(&ptr) })
            }

            let load_all = || -> Result<Self, String> {
                let create: FnCreate = unsafe { sym(module, "alkemio_calls_create")? };
                let destroy: FnDestroy = unsafe { sym(module, "alkemio_calls_destroy")? };
                let free_buf: FnFreeBuf = unsafe { sym(module, "alkemio_calls_free_buf")? };
                let set_change_listener: FnSetChangeListener =
                    unsafe { sym(module, "alkemio_calls_set_change_listener")? };
                let connect: FnConnect = unsafe { sym(module, "alkemio_calls_connect")? };
                let disconnect: FnDisconnect = unsafe { sym(module, "alkemio_calls_disconnect")? };
                let set_mic_enabled: FnSetBool =
                    unsafe { sym(module, "alkemio_calls_set_mic_enabled")? };
                let set_camera_enabled: FnSetBool =
                    unsafe { sym(module, "alkemio_calls_set_camera_enabled")? };
                let push_camera_frame_rgba: FnPushFrame =
                    unsafe { sym(module, "alkemio_calls_push_camera_frame_rgba")? };
                let start_screen_share: FnStartShare =
                    unsafe { sym(module, "alkemio_calls_start_screen_share")? };
                let push_screen_frame_rgba: FnPushFrame =
                    unsafe { sym(module, "alkemio_calls_push_screen_frame_rgba")? };
                let stop_screen_share: FnStopShare =
                    unsafe { sym(module, "alkemio_calls_stop_screen_share")? };
                let list_audio_devices: FnGetBuf =
                    unsafe { sym(module, "alkemio_calls_list_audio_devices")? };
                let set_audio_input: FnSetStr =
                    unsafe { sym(module, "alkemio_calls_set_audio_input")? };
                let set_audio_output: FnSetStr =
                    unsafe { sym(module, "alkemio_calls_set_audio_output")? };
                let snapshot: FnGetBuf = unsafe { sym(module, "alkemio_calls_snapshot")? };
                let drain_video_frames: FnGetBuf =
                    unsafe { sym(module, "alkemio_calls_drain_video_frames")? };

                let handle = unsafe { create() };
                if handle.is_null() {
                    return Err("alkemio_calls_create returned null".into());
                }
                Ok(Self {
                    module,
                    handle,
                    destroy,
                    free_buf,
                    set_change_listener,
                    connect,
                    disconnect,
                    set_mic_enabled,
                    set_camera_enabled,
                    push_camera_frame_rgba,
                    start_screen_share,
                    push_screen_frame_rgba,
                    stop_screen_share,
                    list_audio_devices,
                    set_audio_input,
                    set_audio_output,
                    snapshot,
                    drain_video_frames,
                })
            };

            match load_all() {
                Ok(api) => Ok(api),
                Err(err) => {
                    unsafe { FreeLibrary(module) };
                    Err(err)
                }
            }
        }

        fn take_buf_bytes(&self, buf: RawBuf) -> Vec<u8> {
            if buf.ptr.is_null() || buf.len == 0 {
                unsafe { (self.free_buf)(buf) };
                return Vec::new();
            }
            let out = unsafe { slice::from_raw_parts(buf.ptr, buf.len) }.to_vec();
            unsafe { (self.free_buf)(buf) };
            out
        }

        fn decode_status(&self, code: i32, err_buf: RawBuf) -> Result<(), BridgeCallError> {
            let msg_bytes = self.take_buf_bytes(err_buf);
            if code == 0 {
                return Ok(());
            }
            let msg = String::from_utf8_lossy(&msg_bytes).into_owned();
            Err(match code {
                1 => BridgeCallError::InvalidArgument(msg),
                2 => BridgeCallError::NotConnected,
                3 => BridgeCallError::Cancelled,
                5 => BridgeCallError::Audio(msg),
                _ => BridgeCallError::Room(msg),
            })
        }
    }

    impl Drop for LoadedCallsApi {
        fn drop(&mut self) {
            unsafe {
                (self.set_change_listener)(self.handle, None, ptr::null_mut());
                (self.destroy)(self.handle);
                FreeLibrary(self.module);
            }
        }
    }

    extern "C" fn change_trampoline(user_data: *mut c_void) {
        if user_data.is_null() {
            return;
        }
        let slot = unsafe { &*(user_data as *const Mutex<Option<Arc<dyn Fn() + Send + Sync>>>) };
        let cb = slot.lock().ok().and_then(|g| g.clone());
        if let Some(f) = cb {
            f();
        }
    }

    #[derive(Deserialize)]
    struct WireAudioDevice {
        id: String,
        name: String,
        is_default: bool,
    }

    #[derive(Deserialize)]
    struct WireAudioDevices {
        inputs: Vec<WireAudioDevice>,
        outputs: Vec<WireAudioDevice>,
    }

    #[derive(Deserialize)]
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

    #[derive(Deserialize)]
    struct WireSnapshot {
        connection_state: String,
        error_message: Option<String>,
        is_mic_enabled: bool,
        is_camera_enabled: bool,
        is_screen_sharing: bool,
        participants: Vec<WireParticipant>,
    }

    fn parse_state(s: &str) -> CallConnectionState {
        match s {
            "connecting" => CallConnectionState::Connecting,
            "connected" => CallConnectionState::Connected,
            "reconnecting" => CallConnectionState::Reconnecting,
            "failed" => CallConnectionState::Failed,
            _ => CallConnectionState::Disconnected,
        }
    }

    fn decode_video_frames(bytes: &[u8]) -> Vec<BridgeVideoFrame> {
        if bytes.len() < 4 {
            return Vec::new();
        }
        let count = u32::from_le_bytes(bytes[0..4].try_into().unwrap()) as usize;
        let mut off = 4usize;
        let mut frames = Vec::with_capacity(count.min(64));
        for _ in 0..count {
            if off + 4 > bytes.len() {
                break;
            }
            let id_len = u32::from_le_bytes(bytes[off..off + 4].try_into().unwrap()) as usize;
            off += 4;
            if off + id_len + 1 + 16 > bytes.len() {
                break;
            }
            let participant_id = String::from_utf8_lossy(&bytes[off..off + id_len]).into_owned();
            off += id_len;
            let is_screen_share = bytes[off] != 0;
            off += 1;
            let width = u32::from_le_bytes(bytes[off..off + 4].try_into().unwrap());
            let height = u32::from_le_bytes(bytes[off + 4..off + 8].try_into().unwrap());
            let stride = u32::from_le_bytes(bytes[off + 8..off + 12].try_into().unwrap());
            let rgba_len =
                u32::from_le_bytes(bytes[off + 12..off + 16].try_into().unwrap()) as usize;
            off += 16;
            if off + rgba_len > bytes.len() {
                break;
            }
            let rgba = bytes[off..off + rgba_len].to_vec();
            off += rgba_len;
            frames.push(BridgeVideoFrame {
                participant_id,
                is_screen_share,
                width,
                height,
                stride,
                rgba,
            });
        }
        frames
    }

    pub struct CallMediaBackend {
        // Declared BEFORE `listener_slot` so `api` drops (and unregisters the C callback) BEFORE
        // the heap-pinned `listener_slot` is freed.
        api: Result<LoadedCallsApi, String>,
        listener_slot: Box<Mutex<Option<Arc<dyn Fn() + Send + Sync>>>>,
    }

    impl CallMediaBackend {
        pub fn new() -> Self {
            Self {
                api: LoadedCallsApi::load(),
                listener_slot: Box::new(Mutex::new(None)),
            }
        }

        fn require_api(&self) -> Result<&LoadedCallsApi, BridgeCallError> {
            self.api
                .as_ref()
                .map_err(|msg| BridgeCallError::Room(msg.clone()))
        }

        pub fn set_change_listener(&self, listener: Option<Arc<dyn Fn() + Send + Sync>>) {
            let has_cb = listener.is_some();
            if let Ok(mut guard) = self.listener_slot.lock() {
                *guard = listener;
            }
            if let Ok(api) = &self.api {
                let raw_slot = (&*self.listener_slot
                    as *const Mutex<Option<Arc<dyn Fn() + Send + Sync>>>)
                    as *mut c_void;
                unsafe {
                    if has_cb {
                        (api.set_change_listener)(api.handle, Some(change_trampoline), raw_slot);
                    } else {
                        (api.set_change_listener)(api.handle, None, ptr::null_mut());
                    }
                }
            }
        }

        pub fn connect(
            &self,
            _rt: &tokio::runtime::Runtime,
            livekit_url: &str,
            jwt: &str,
            own_display_name: &str,
            enable_mic: bool,
            enable_camera: bool,
        ) -> Result<(), BridgeCallError> {
            let api = self.require_api()?;
            let mut err = RawBuf::EMPTY;
            let code = unsafe {
                (api.connect)(
                    api.handle,
                    livekit_url.as_ptr(),
                    livekit_url.len(),
                    jwt.as_ptr(),
                    jwt.len(),
                    own_display_name.as_ptr(),
                    own_display_name.len(),
                    enable_mic,
                    enable_camera,
                    &mut err,
                )
            };
            api.decode_status(code, err)
        }

        pub fn disconnect(&self, _rt: &tokio::runtime::Runtime) {
            if let Ok(api) = &self.api {
                unsafe { (api.disconnect)(api.handle) };
            }
        }

        pub fn set_mic_enabled(
            &self,
            _rt: &tokio::runtime::Runtime,
            enabled: bool,
        ) -> Result<(), BridgeCallError> {
            let api = self.require_api()?;
            let mut err = RawBuf::EMPTY;
            let code = unsafe { (api.set_mic_enabled)(api.handle, enabled, &mut err) };
            api.decode_status(code, err)
        }

        pub fn set_camera_enabled(
            &self,
            _rt: &tokio::runtime::Runtime,
            enabled: bool,
        ) -> Result<(), BridgeCallError> {
            let api = self.require_api()?;
            let mut err = RawBuf::EMPTY;
            let code = unsafe { (api.set_camera_enabled)(api.handle, enabled, &mut err) };
            api.decode_status(code, err)
        }

        pub fn push_camera_frame_rgba(
            &self,
            _rt: &tokio::runtime::Runtime,
            width: u32,
            height: u32,
            stride: u32,
            rgba: &[u8],
        ) -> Result<(), BridgeCallError> {
            let api = self.require_api()?;
            let mut err = RawBuf::EMPTY;
            let code = unsafe {
                (api.push_camera_frame_rgba)(
                    api.handle,
                    width,
                    height,
                    stride,
                    rgba.as_ptr(),
                    rgba.len(),
                    &mut err,
                )
            };
            api.decode_status(code, err)
        }

        pub fn start_screen_share(
            &self,
            _rt: &tokio::runtime::Runtime,
            width: u32,
            height: u32,
            target_fps: u32,
        ) -> Result<(), BridgeCallError> {
            let api = self.require_api()?;
            let mut err = RawBuf::EMPTY;
            let code = unsafe {
                (api.start_screen_share)(api.handle, width, height, target_fps, &mut err)
            };
            api.decode_status(code, err)
        }

        pub fn push_screen_frame_rgba(
            &self,
            _rt: &tokio::runtime::Runtime,
            width: u32,
            height: u32,
            stride: u32,
            rgba: &[u8],
        ) -> Result<(), BridgeCallError> {
            let api = self.require_api()?;
            let mut err = RawBuf::EMPTY;
            let code = unsafe {
                (api.push_screen_frame_rgba)(
                    api.handle,
                    width,
                    height,
                    stride,
                    rgba.as_ptr(),
                    rgba.len(),
                    &mut err,
                )
            };
            api.decode_status(code, err)
        }

        pub fn stop_screen_share(
            &self,
            _rt: &tokio::runtime::Runtime,
        ) -> Result<(), BridgeCallError> {
            let api = self.require_api()?;
            let mut err = RawBuf::EMPTY;
            let code = unsafe { (api.stop_screen_share)(api.handle, &mut err) };
            api.decode_status(code, err)
        }

        pub fn list_audio_devices(
            &self,
            _rt: &tokio::runtime::Runtime,
        ) -> (Vec<BridgeAudioDevice>, Vec<BridgeAudioDevice>) {
            let Ok(api) = &self.api else {
                return (Vec::new(), Vec::new());
            };
            let bytes = api.take_buf_bytes(unsafe { (api.list_audio_devices)(api.handle) });
            let Ok(parsed) = serde_json::from_slice::<WireAudioDevices>(&bytes) else {
                return (Vec::new(), Vec::new());
            };
            (
                parsed
                    .inputs
                    .into_iter()
                    .map(|d| BridgeAudioDevice {
                        id: d.id,
                        name: d.name,
                        is_default: d.is_default,
                    })
                    .collect(),
                parsed
                    .outputs
                    .into_iter()
                    .map(|d| BridgeAudioDevice {
                        id: d.id,
                        name: d.name,
                        is_default: d.is_default,
                    })
                    .collect(),
            )
        }

        pub fn set_audio_input(
            &self,
            _rt: &tokio::runtime::Runtime,
            device_id: &str,
        ) -> Result<(), BridgeCallError> {
            let api = self.require_api()?;
            let mut err = RawBuf::EMPTY;
            let code = unsafe {
                (api.set_audio_input)(api.handle, device_id.as_ptr(), device_id.len(), &mut err)
            };
            api.decode_status(code, err)
        }

        pub fn set_audio_output(
            &self,
            _rt: &tokio::runtime::Runtime,
            device_id: &str,
        ) -> Result<(), BridgeCallError> {
            let api = self.require_api()?;
            let mut err = RawBuf::EMPTY;
            let code = unsafe {
                (api.set_audio_output)(api.handle, device_id.as_ptr(), device_id.len(), &mut err)
            };
            api.decode_status(code, err)
        }

        pub fn snapshot(&self) -> BridgeCallSnapshot {
            let Ok(api) = &self.api else {
                return BridgeCallSnapshot::default();
            };
            let bytes = api.take_buf_bytes(unsafe { (api.snapshot)(api.handle) });
            let Ok(parsed) = serde_json::from_slice::<WireSnapshot>(&bytes) else {
                return BridgeCallSnapshot::default();
            };
            BridgeCallSnapshot {
                connection_state: parse_state(&parsed.connection_state),
                error_message: parsed.error_message,
                is_mic_enabled: parsed.is_mic_enabled,
                is_camera_enabled: parsed.is_camera_enabled,
                is_screen_sharing: parsed.is_screen_sharing,
                participants: parsed
                    .participants
                    .into_iter()
                    .map(|p| BridgeCallParticipant {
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
            }
        }

        pub fn drain_video_frames(&self) -> Vec<BridgeVideoFrame> {
            let Ok(api) = &self.api else {
                return Vec::new();
            };
            let bytes = api.take_buf_bytes(unsafe { (api.drain_video_frames)(api.handle) });
            decode_video_frames(&bytes)
        }
    }
}

pub use imp::CallMediaBackend;
