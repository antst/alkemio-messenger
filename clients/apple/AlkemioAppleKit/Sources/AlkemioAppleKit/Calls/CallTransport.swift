import AVFoundation
import Combine
import Foundation
import LiveKit
#if os(macOS)
import AppKit
import ScreenCaptureKit
#endif

/// Connection lifecycle of the active LiveKit call session.
public enum CallConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting
    case failed(String)
}

/// Teams-style screen-share quality preset.
public enum ScreenShareOptimization: String, CaseIterable, Identifiable, Equatable, Sendable {
    case sharpText
    case smoothVideo

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sharpText: return "Sharp Text (15 fps)"
        case .smoothVideo: return "Smooth Video (30 fps)"
        }
    }

    public var fps: Int {
        switch self {
        case .sharpText: return 15
        case .smoothVideo: return 30
        }
    }
}

/// Teams-style capture options for macOS ScreenCaptureKit / LiveKit screen sharing.
public struct ScreenShareOptions: Equatable, Sendable {
    public var includeSystemAudio: Bool
    public var showCursor: Bool
    public var optimization: ScreenShareOptimization

    public init(
        includeSystemAudio: Bool = false,
        showCursor: Bool = true,
        optimization: ScreenShareOptimization = .sharpText
    ) {
        self.includeSystemAudio = includeSystemAudio
        self.showCursor = showCursor
        self.optimization = optimization
    }
}

/// Platform-agnostic descriptor for a selectable screen or application window.
public struct ScreenShareSourceDescriptor: Identifiable, @unchecked Sendable {
    public enum Kind: String, Equatable, Sendable {
        case display
        case window
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let subtitle: String?
    public let appName: String?
    public let width: Int
    public let height: Int
    #if os(macOS)
    public let captureSource: (any MacOSScreenCaptureSource)?
    public let thumbnail: NSImage?
    public let appIcon: NSImage?
    #endif

    #if os(macOS)
    public init(
        id: String,
        kind: Kind,
        title: String,
        subtitle: String? = nil,
        appName: String? = nil,
        width: Int = 0,
        height: Int = 0,
        captureSource: (any MacOSScreenCaptureSource)? = nil,
        thumbnail: NSImage? = nil,
        appIcon: NSImage? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.appName = appName
        self.width = width
        self.height = height
        self.captureSource = captureSource
        self.thumbnail = thumbnail
        self.appIcon = appIcon
    }
    #else
    public init(
        id: String,
        kind: Kind,
        title: String,
        subtitle: String? = nil,
        appName: String? = nil,
        width: Int = 0,
        height: Int = 0
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.appName = appName
        self.width = width
        self.height = height
    }
    #endif
}

/// Audio input/output device descriptor (used for macOS device switching).
/// Cached macOS audio/video device inventory refreshed strictly off `@MainActor` so
/// `LiveKitCallTransport.emitSnapshot()` is O(1) with zero CoreAudio / CoreMediaIO calls.
public struct CachedCallMediaDevices: Equatable, Sendable {
    public var audioInputs: [CallAudioDevice]
    public var audioOutputs: [CallAudioDevice]
    public var defaultAudioInputId: String?
    public var defaultAudioOutputId: String?
    public var selectedAudioInputId: String?
    public var selectedAudioOutputId: String?
    public var videoInputs: [CallVideoDevice]
    public var defaultVideoInputId: String?

    public init(
        audioInputs: [CallAudioDevice] = [],
        audioOutputs: [CallAudioDevice] = [],
        defaultAudioInputId: String? = nil,
        defaultAudioOutputId: String? = nil,
        selectedAudioInputId: String? = nil,
        selectedAudioOutputId: String? = nil,
        videoInputs: [CallVideoDevice] = [],
        defaultVideoInputId: String? = nil
    ) {
        self.audioInputs = audioInputs
        self.audioOutputs = audioOutputs
        self.defaultAudioInputId = defaultAudioInputId
        self.defaultAudioOutputId = defaultAudioOutputId
        self.selectedAudioInputId = selectedAudioInputId
        self.selectedAudioOutputId = selectedAudioOutputId
        self.videoInputs = videoInputs
        self.defaultVideoInputId = defaultVideoInputId
    }
}

/// Pure, unit-testable generation fence & optimistic selection coordinator for non-blocking
/// audio/video device switches so rapid clicks coalesce to the latest user choice.
public struct CallDeviceSwitchCoordinator: Equatable, Sendable {
    public private(set) var audioInputGeneration: UInt64 = 0
    public private(set) var audioOutputGeneration: UInt64 = 0
    public private(set) var videoInputGeneration: UInt64 = 0
    public private(set) var pendingAudioInputId: String?
    public private(set) var pendingAudioOutputId: String?

    public init() {}

    @discardableResult
    public mutating func beginAudioInputSwitch(deviceId: String) -> UInt64 {
        audioInputGeneration &+= 1
        pendingAudioInputId = deviceId
        return audioInputGeneration
    }

    public func isLatestAudioInputSwitch(_ gen: UInt64) -> Bool {
        gen == audioInputGeneration
    }

    public mutating func finishAudioInputSwitch(_ gen: UInt64) -> Bool {
        guard gen == audioInputGeneration else { return false }
        pendingAudioInputId = nil
        return true
    }

    @discardableResult
    public mutating func beginAudioOutputSwitch(deviceId: String) -> UInt64 {
        audioOutputGeneration &+= 1
        pendingAudioOutputId = deviceId
        return audioOutputGeneration
    }

    public func isLatestAudioOutputSwitch(_ gen: UInt64) -> Bool {
        gen == audioOutputGeneration
    }

    public mutating func finishAudioOutputSwitch(_ gen: UInt64) -> Bool {
        guard gen == audioOutputGeneration else { return false }
        pendingAudioOutputId = nil
        return true
    }

    @discardableResult
    public mutating func beginVideoInputSwitch() -> UInt64 {
        videoInputGeneration &+= 1
        return videoInputGeneration
    }

    public func isLatestVideoInputSwitch(_ gen: UInt64) -> Bool {
        gen == videoInputGeneration
    }

    public mutating func finishVideoInputSwitch(_ gen: UInt64) -> Bool {
        gen == videoInputGeneration
    }
}

public struct CallAudioDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let isDefault: Bool

    public init(id: String, name: String, isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
    }
}

/// Permission status for camera or microphone capture.
public enum CallMediaPermissionStatus: Equatable, Sendable {
    case authorized
    case notDetermined
    case denied
}

/// Camera / video input device descriptor (used for macOS multi-camera switching).
public struct CallVideoDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let isDefault: Bool

    public init(id: String, name: String, isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
    }
}

/// User-facing media capture permission error thrown when camera or microphone access is denied.
public enum CallMediaPermissionError: LocalizedError, Equatable, Sendable {
    case cameraDenied
    case microphoneDenied

    public var errorDescription: String? {
        #if os(macOS)
        switch self {
        case .cameraDenied:
            return "Camera access is turned off. Enable Camera for Alkemio Messenger in System Settings → Privacy & Security → Camera."
        case .microphoneDenied:
            return "Microphone access is turned off. Enable Microphone for Alkemio Messenger in System Settings → Privacy & Security → Microphone."
        }
        #else
        switch self {
        case .cameraDenied:
            return "Camera access is turned off. Enable Camera for Alkemio Messenger in Settings → Privacy & Security → Camera."
        case .microphoneDenied:
            return "Microphone access is turned off. Enable Microphone for Alkemio Messenger in Settings → Privacy & Security → Microphone."
        }
        #endif
    }
}

/// Renderable participant state for the Call Stage UI.
public struct CallParticipantState: Identifiable, @unchecked Sendable {
    public let id: String
    public let name: String
    public let isLocal: Bool
    public let isSpeaking: Bool
    public let isMuted: Bool
    public let hasCamera: Bool
    public let hasScreenShare: Bool
    public let cameraVideoTrack: (any VideoTrack)?
    public let screenShareVideoTrack: (any VideoTrack)?
    public let avatarMxc: String?
    public let avatarMonogram: String?
    public let avatarColorIndex: UInt8?

    public init(
        id: String,
        name: String,
        isLocal: Bool,
        isSpeaking: Bool,
        isMuted: Bool,
        hasCamera: Bool,
        hasScreenShare: Bool,
        cameraVideoTrack: (any VideoTrack)? = nil,
        screenShareVideoTrack: (any VideoTrack)? = nil,
        avatarMxc: String? = nil,
        avatarMonogram: String? = nil,
        avatarColorIndex: UInt8? = nil
    ) {
        self.id = id
        self.name = name
        self.isLocal = isLocal
        self.isSpeaking = isSpeaking
        self.isMuted = isMuted
        self.hasCamera = hasCamera
        self.hasScreenShare = hasScreenShare
        self.cameraVideoTrack = cameraVideoTrack
        self.screenShareVideoTrack = screenShareVideoTrack
        self.avatarMxc = avatarMxc
        self.avatarMonogram = avatarMonogram
        self.avatarColorIndex = avatarColorIndex
    }
}

/// Incoming call ring notification received via `FfiCoreEvent.incomingCall`.
public struct IncomingCallRing: Identifiable, Equatable, Sendable {
    public var id: String { "\(roomId)|\(eventId)" }
    public let roomId: String
    public let roomTitle: String
    public let callerId: String
    public let callerName: String
    public let callId: String
    public let eventId: String
    public let memberEventId: String?
    public let isVideo: Bool
    public let timestampMs: Int64
    public let expiresAtMs: Int64

    public init(
        roomId: String,
        roomTitle: String,
        callerId: String,
        callerName: String,
        callId: String,
        eventId: String,
        memberEventId: String? = nil,
        isVideo: Bool,
        timestampMs: Int64,
        expiresAtMs: Int64
    ) {
        self.roomId = roomId
        self.roomTitle = roomTitle
        self.callerId = callerId
        self.callerName = callerName
        self.callId = callId
        self.eventId = eventId
        self.memberEventId = memberEventId
        self.isVideo = isVideo
        self.timestampMs = timestampMs
        self.expiresAtMs = expiresAtMs
    }
}

/// Metadata for the currently active call session owned by `MessengerStore`.
public struct ActiveCallSession: Equatable, Sendable {
    public let roomId: String
    public let roomTitle: String
    public let callId: String
    public let joinToken: String?
    public let isVideoInitial: Bool
    public let startedAt: Date

    public init(
        roomId: String,
        roomTitle: String,
        callId: String,
        joinToken: String? = nil,
        isVideoInitial: Bool,
        startedAt: Date = Date()
    ) {
        self.roomId = roomId
        self.roomTitle = roomTitle
        self.callId = callId
        self.joinToken = joinToken
        self.isVideoInitial = isVideoInitial
        self.startedAt = startedAt
    }
}

/// Snapshot emitted by `CallTransport` whenever connection, participant, track, or screen-share
/// state changes.
public struct CallTransportSnapshot: @unchecked Sendable {
    public let connectionState: CallConnectionState
    public let participants: [CallParticipantState]
    public let isMicEnabled: Bool
    public let isCameraEnabled: Bool
    public let activeScreenShareSource: ScreenShareSourceDescriptor?
    public let audioInputDevices: [CallAudioDevice]
    public let audioOutputDevices: [CallAudioDevice]
    public let selectedAudioInputId: String?
    public let selectedAudioOutputId: String?
    public let videoInputDevices: [CallVideoDevice]
    public let selectedVideoInputId: String?
    public let micPermissionStatus: CallMediaPermissionStatus
    public let cameraPermissionStatus: CallMediaPermissionStatus

    public init(
        connectionState: CallConnectionState = .disconnected,
        participants: [CallParticipantState] = [],
        isMicEnabled: Bool = false,
        isCameraEnabled: Bool = false,
        activeScreenShareSource: ScreenShareSourceDescriptor? = nil,
        audioInputDevices: [CallAudioDevice] = [],
        audioOutputDevices: [CallAudioDevice] = [],
        selectedAudioInputId: String? = nil,
        selectedAudioOutputId: String? = nil,
        videoInputDevices: [CallVideoDevice] = [],
        selectedVideoInputId: String? = nil,
        micPermissionStatus: CallMediaPermissionStatus = .authorized,
        cameraPermissionStatus: CallMediaPermissionStatus = .authorized
    ) {
        self.connectionState = connectionState
        self.participants = participants
        self.isMicEnabled = isMicEnabled
        self.isCameraEnabled = isCameraEnabled
        self.activeScreenShareSource = activeScreenShareSource
        self.audioInputDevices = audioInputDevices
        self.audioOutputDevices = audioOutputDevices
        self.selectedAudioInputId = selectedAudioInputId
        self.selectedAudioOutputId = selectedAudioOutputId
        self.videoInputDevices = videoInputDevices
        self.selectedVideoInputId = selectedVideoInputId
        self.micPermissionStatus = micPermissionStatus
        self.cameraPermissionStatus = cameraPermissionStatus
    }
}

/// Minimal mute/unmute surface for a live track publication so mute/unmute serialization can be
/// unit-tested directly against LiveKit 2.21.0's track-stop-before-flag-flip ordering.
@MainActor
public protocol CallTrackMuteTarget: AnyObject {
    var isMuted: Bool { get }
    func mute() async throws
    func unmute() async throws
}

extension LocalTrackPublication: CallTrackMuteTarget {}

/// Per-target serial reconcile loops for `mute()` / `unmute()` on existing publications:
/// - On any single publication, `mute()` and `unmute()` are strictly serialized so no
///   `ON -> OFF -> ON -> OFF` sequence of any length can ever overlap.
/// - Across distinct publications, each target runs its own independent serial loop so a stalled
///   or retiring publication can NEVER block muting/unmuting a live sibling publication.
@MainActor
public final class CallTrackMuteSerializer {
    private final class TargetRunner {
        var desiredMuted: Bool?
        var drainTask: Task<Void, Never>?
        var lastStepError: Error?
        var isEligible: ((any CallTrackMuteTarget) -> Bool)?
    }

    private let runners = NSMapTable<AnyObject, TargetRunner>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: [.strongMemory]
    )
    private var generation: UInt64 = 0
    private var stateWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    public init() {}

    public func notifyStateChanged() {
        let waiters = stateWaiters
        stateWaiters.removeAll()
        for (_, cont) in waiters {
            cont.resume()
        }
    }

    private func waitForStateChange(onBeforeWait: (() -> Void)? = nil) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                if Task.isCancelled {
                    cont.resume()
                    return
                }
                stateWaiters[id] = cont
                onBeforeWait?()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.stateWaiters.removeValue(forKey: id)?.resume()
            }
        }
    }

    public func reset() {
        generation &+= 1
        runners.removeAllObjects()
        notifyStateChanged()
    }

    public func reconcile(
        targets: [any CallTrackMuteTarget],
        desiredMuted: Bool,
        isEligible: ((any CallTrackMuteTarget) -> Bool)? = nil,
        onBeforeWait: (() -> Void)? = nil
    ) async throws {
        guard !targets.isEmpty else { return }
        let callerGen = generation
        var pairs: [(target: any CallTrackMuteTarget, runner: TargetRunner, task: Task<Void, Never>)] = []
        pairs.reserveCapacity(targets.count)

        for target in targets {
            if let isEligible, !isEligible(target) {
                continue
            }
            let runner: TargetRunner
            if let existing = runners.object(forKey: target) {
                runner = existing
            } else {
                runner = TargetRunner()
                runners.setObject(runner, forKey: target)
            }
            let previousDesired = runner.desiredMuted
            runner.desiredMuted = desiredMuted
            runner.isEligible = isEligible
            if previousDesired != desiredMuted {
                notifyStateChanged()
            }
            let task: Task<Void, Never>
            if let existingTask = runner.drainTask {
                task = existingTask
            } else {
                let myGen = generation
                let newTask = Task { @MainActor [weak self, weak target] in
                    guard let self, let target else { return }
                    defer {
                        if self.generation == myGen {
                            runner.drainTask = nil
                            self.notifyStateChanged()
                        }
                    }
                    while self.generation == myGen,
                          let wantMuted = runner.desiredMuted
                    {
                        if let check = runner.isEligible, !check(target) {
                            runner.lastStepError = nil
                            break
                        }
                        runner.lastStepError = nil
                        if target.isMuted != wantMuted {
                            do {
                                if wantMuted {
                                    try await target.mute()
                                } else {
                                    try await target.unmute()
                                }
                                guard self.generation == myGen else { return }
                                runner.lastStepError = nil
                            } catch {
                                guard self.generation == myGen else { return }
                                runner.lastStepError = error
                            }
                        }
                        guard self.generation == myGen else { return }
                        if runner.desiredMuted == wantMuted {
                            break
                        }
                    }
                }
                runner.drainTask = newTask
                task = newTask
            }
            pairs.append((target: target, runner: runner, task: task))
        }

        while self.generation == callerGen, !Task.isCancelled {
            let hasEligiblePending = pairs.contains { pair in
                pair.runner.desiredMuted == desiredMuted
                    && (pair.runner.isEligible?(pair.target) ?? true)
                    && (isEligible?(pair.target) ?? true)
                    && pair.runner.drainTask != nil
            }
            if !hasEligiblePending {
                break
            }
            await waitForStateChange(onBeforeWait: onBeforeWait)
        }
        guard self.generation == callerGen else { return }
        for pair in pairs {
            guard pair.runner.desiredMuted == desiredMuted,
                  pair.target.isMuted != desiredMuted,
                  pair.runner.isEligible?(pair.target) ?? true,
                  isEligible?(pair.target) ?? true,
                  let latestError = pair.runner.lastStepError
            else {
                continue
            }
            throw latestError
        }
    }
}

/// Protocol abstracting LiveKit room/media transport so `MessengerStore` call lifecycle, ringing,
/// muting, camera, and Teams-style screen sharing can be unit-tested offline deterministically.
@MainActor
public protocol CallTransport: AnyObject {
    var onSnapshotChanged: ((CallTransportSnapshot) -> Void)? { get set }

    func connect(url: String, token: String, enableMic: Bool, enableVideo: Bool) async throws
    func disconnect() async
    func setMicrophone(enabled: Bool) async throws
    func setCamera(enabled: Bool) async throws
    func startScreenShare(source: ScreenShareSourceDescriptor?, options: ScreenShareOptions) async throws
    func stopScreenShare() async throws
    func selectAudioInput(deviceId: String) async
    func selectAudioOutput(deviceId: String) async
    func selectVideoInput(deviceId: String) async throws
    func requestMediaPermission(for mediaType: AVMediaType) async throws
    func switchCameraPosition() async throws
}

public extension CallTransport {
    func selectVideoInput(deviceId: String) async throws {}
    func requestMediaPermission(for mediaType: AVMediaType) async throws {}
    func switchCameraPosition() async throws {}
}

/// LiveKit Swift SDK (`2.21+`) implementation of `CallTransport` for macOS 14+ and iOS 17+.
@MainActor
public final class LiveKitCallTransport: NSObject, CallTransport {
    public var onSnapshotChanged: ((CallTransportSnapshot) -> Void)?

    private var room: Room?
    private var isRoomConnected: Bool = false
    private var transportGeneration: UInt64 = 0
    private var screenShareEpoch: UInt64 = 0
    private var micEpoch: UInt64 = 0
    private var cameraEpoch: UInt64 = 0
    private var isScreenShareDesired: Bool = false
    private var isMicDesired: Bool = false
    private var isCameraDesired: Bool = false
    private var activeMicPublication: LocalTrackPublication?
    private var activeCameraPublication: LocalTrackPublication?
    /// Orphaned duplicate publications currently being torn down; synchronously excluded from
    /// reuse/adoption in `enableMicrophoneTrack` / `enableCameraTrack`.
    /// Uses zeroing weak pointer-identity storage so deallocated instances are automatically
    /// cleared and memory address reuse can never match a fresh publication.
    private let retiringPublications = NSHashTable<AnyObject>(options: [.weakMemory, .objectPointerPersonality])
    /// Tracks scheduled for direct `track.stop()` (e.g. cancelled before publish finished); excluded
    /// from reuse/adoption even if LiveKit finishes publishing them concurrently.
    private let retiringTracks = NSHashTable<AnyObject>(options: [.weakMemory, .objectPointerPersonality])
    private let micMuteSerializer = CallTrackMuteSerializer()
    private let cameraMuteSerializer = CallTrackMuteSerializer()
    /// Observes `localParticipant.objectWillChange` so serializers wake immediately when LiveKit
    /// mutates `trackPublications` (e.g. removing a publication before awaiting native track stop).
    private var localParticipantStateCancellable: AnyCancellable?
    private var connectionState: CallConnectionState = .disconnected
    private var isMicEnabled: Bool = false
    private var isCameraEnabled: Bool = false
    private var activeScreenShareSource: ScreenShareSourceDescriptor?
    private var activeScreenSharePublication: LocalTrackPublication?
    /// Live screen-share publications whose late superseded `unpublish` threw an error; retained so
    /// the UI never falsely shows sharing stopped while capture is still live, and retried on
    /// subsequent `stopScreenShare()` / `disconnect()`.
    private var pendingStopScreenSharePublications: [(room: Room, publication: LocalTrackPublication, source: ScreenShareSourceDescriptor)] = []
    /// Direct handles to in-flight local tracks (mic, camera, screen share) created before
    /// `publish(...)` completes so `disconnect()` / retirement can stop capture IMMEDIATELY
    /// without waiting for stalled publish signaling.
    private var pendingLocalTracks: [ObjectIdentifier: Track] = [:]
    /// Per-source in-flight track handles & cancellable publish tasks so switching screen sources,
    /// stopping screen share, or disabling mic/camera cancels stalled publishes and stops capture
    /// immediately without waiting behind a stuck publish.
    private var pendingScreenShareTrack: Track?
    private var activeScreenSharePublishTask: Task<LocalTrackPublication, Error>?
    private var pendingMicTrack: Track?
    private var activeMicPublishTask: Task<LocalTrackPublication, Error>?
    private var inFlightMicEnableTask: (epoch: UInt64, task: Task<LocalTrackPublication?, Error>)?
    private var pendingCameraTrack: Track?
    private var activeCameraPublishTask: Task<LocalTrackPublication, Error>?
    private var inFlightCameraEnableTask: (epoch: UInt64, task: Task<LocalTrackPublication?, Error>)?
    /// Tracked cancellable `publish(...)` tasks so `disconnect()` / retirement cancels queued
    /// publishes immediately.
    private var activePublishTasks: [UUID: Task<LocalTrackPublication, Error>] = [:]
    #if os(macOS)
    private static let persistedVideoInputDefaultsKey = "alkemio.call.selectedVideoInputId"
    private static let persistedAudioInputDefaultsKey = "alkemio.call.selectedAudioInputId"
    private static let persistedAudioOutputDefaultsKey = "alkemio.call.selectedAudioOutputId"
    private nonisolated static let deviceQueue = DispatchQueue(
        label: "io.alkem.messenger.call-devices",
        qos: .userInitiated
    )
    private var selectedVideoInputId: String?
    private var followSystemDefaultAudioInput: Bool = true
    private var followSystemDefaultAudioOutput: Bool = true
    private var cachedDevices = CachedCallMediaDevices()
    private var deviceSwitchCoordinator = CallDeviceSwitchCoordinator()
    private var deviceRefreshGeneration: UInt64 = 0
    private nonisolated(unsafe) var videoDeviceObservers: [NSObjectProtocol] = []
    #elseif os(iOS)
    private var broadcastCancellable: AnyCancellable?
    #endif

    public override init() {
        super.init()
        #if os(iOS)
        // Drive screen-share publication strictly from actual ReplayKit broadcast start/stop
        // events so cancelling the system picker never publishes a frameless black track.
        BroadcastManager.shared.shouldPublishTrack = false
        broadcastCancellable = BroadcastManager.shared.isBroadcastingPublisher
            .removeDuplicates()
            .sink { [weak self] isBroadcasting in
                Task { @MainActor [weak self] in
                    await self?.handleIOSBroadcastStateChanged(isBroadcasting: isBroadcasting)
                }
            }
        #endif
        #if os(macOS)
        let defaults = UserDefaults.standard
        selectedVideoInputId = defaults.string(forKey: Self.persistedVideoInputDefaultsKey)
        let savedInputId = defaults.string(forKey: Self.persistedAudioInputDefaultsKey)
        let savedOutputId = defaults.string(forKey: Self.persistedAudioOutputDefaultsKey)
        followSystemDefaultAudioInput = (savedInputId == nil)
        followSystemDefaultAudioOutput = (savedOutputId == nil)
        cachedDevices.selectedAudioInputId = savedInputId
        cachedDevices.selectedAudioOutputId = savedOutputId

        AudioManager.shared.onDeviceUpdate = { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.handleAudioDevicesDidUpdate()
            }
        }
        let center = NotificationCenter.default
        let handleChange: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshCachedDevicesOffMainThread()
            }
        }
        videoDeviceObservers = [
            center.addObserver(
                forName: AVCaptureDevice.wasConnectedNotification,
                object: nil,
                queue: nil,
                using: handleChange
            ),
            center.addObserver(
                forName: AVCaptureDevice.wasDisconnectedNotification,
                object: nil,
                queue: nil,
                using: handleChange
            ),
        ]
        Task { @MainActor [weak self] in
            await self?.restorePersistedAudioDevicesAndRefresh(
                savedInputId: savedInputId,
                savedOutputId: savedOutputId
            )
        }
        #endif
    }

    deinit {
        #if os(macOS)
        let center = NotificationCenter.default
        for observer in videoDeviceObservers {
            center.removeObserver(observer)
        }
        #endif
    }

    public func connect(url: String, token: String, enableMic: Bool, enableVideo: Bool) async throws {
        // Claim a new transport generation immediately and disown any previous room so a delayed
        // disconnect or superseded failed connect can NEVER clear our replacement room/state.
        transportGeneration &+= 1
        screenShareEpoch &+= 1
        #if os(macOS)
        Task { @MainActor [weak self] in
            await self?.refreshCachedDevicesOffMainThread()
        }
        #endif
        micEpoch &+= 1
        cameraEpoch &+= 1
        let gen = transportGeneration
        let initialMicEpoch = micEpoch
        let initialCameraEpoch = cameraEpoch

        let oldRoom = self.room
        let oldPub = self.activeScreenSharePublication
        let pendingPubs = self.pendingStopScreenSharePublications
        cancelPendingScreenSharePublish()
        cancelPendingMicActivation()
        cancelPendingCameraActivation()
        micMuteSerializer.reset()
        cameraMuteSerializer.reset()
        let inFlightTracks = Array(self.pendingLocalTracks.values)
        let publishTasks = Array(self.activePublishTasks.values)
        self.localParticipantStateCancellable?.cancel()
        self.localParticipantStateCancellable = nil
        self.room = nil
        self.isRoomConnected = false
        self.activeScreenSharePublication = nil
        self.activeScreenShareSource = nil
        self.activeMicPublication = nil
        self.activeCameraPublication = nil
        self.retiringPublications.removeAllObjects()
        self.retiringTracks.removeAllObjects()
        self.pendingStopScreenSharePublications = []
        self.pendingLocalTracks.removeAll()
        self.activePublishTasks.removeAll()
        self.isScreenShareDesired = false
        self.isMicDesired = enableMic
        self.isCameraDesired = enableVideo
        self.isMicEnabled = enableMic
        self.isCameraEnabled = enableVideo
        self.connectionState = .connecting
        emitSnapshot()

        for task in publishTasks {
            task.cancel()
        }

        // Single owner for tearing down `oldRoom`: stop ALL local capture tracks (mic, camera,
        // screen share, and any in-flight unpublished tracks) directly via `track.stop()` without
        // racing `localParticipant.unpublish` against `oldRoom.disconnect()`, and let
        // `oldRoom.disconnect()` own room signaling/publication teardown.
        for track in Self.collectLocalTracksToStop(
            oldRoom: oldRoom,
            oldPub: oldPub,
            pendingPubs: pendingPubs,
            extraTracks: inFlightTracks
        ) {
            Task {
                try? await track.stop()
            }
        }
        if let oldRoom {
            await oldRoom.disconnect()
        }
        for entry in pendingPubs where entry.room !== oldRoom {
            Task {
                try? await entry.room.localParticipant.unpublish(publication: entry.publication)
            }
        }
        // Unconditionally re-check generation after awaiting old-room cleanup so a superseded
        // `connect()` NEVER installs a stale room.
        guard self.transportGeneration == gen else { return }

        let newRoom = Room(delegate: self)
        self.room = newRoom
        self.localParticipantStateCancellable = newRoom.localParticipant.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.room === newRoom else { return }
                self.micMuteSerializer.notifyStateChanged()
                self.cameraMuteSerializer.notifyStateChanged()
            }
        }

        do {
            try await newRoom.connect(url: url, token: token)
            guard self.transportGeneration == gen, self.room === newRoom else {
                await newRoom.disconnect()
                return
            }
            isRoomConnected = true
            connectionState = .connected
            // Respect both the initial `connect(enableMic:enableVideo:)` intent AND any toggle
            // made while `connect()` was tearing down an old room or connecting the new room.
            let wantMic = (self.micEpoch == initialMicEpoch) ? enableMic : self.isMicDesired
            if wantMic {
                do {
                    try await setMicrophone(enabled: true)
                    guard self.transportGeneration == gen, self.room === newRoom else {
                        await Self.stopRetiredRoomCaptures(room: newRoom)
                        return
                    }
                } catch {
                    guard self.transportGeneration == gen, self.room === newRoom else {
                        await Self.stopRetiredRoomCaptures(room: newRoom)
                        return
                    }
                    if self.micEpoch == initialMicEpoch || !self.isMicDesired {
                        isMicEnabled = false
                    }
                }
            } else {
                isMicEnabled = false
            }
            let wantCamera = (self.cameraEpoch == initialCameraEpoch) ? enableVideo : self.isCameraDesired
            if wantCamera {
                do {
                    try await setCamera(enabled: true)
                    guard self.transportGeneration == gen, self.room === newRoom else {
                        await Self.stopRetiredRoomCaptures(room: newRoom)
                        return
                    }
                } catch {
                    guard self.transportGeneration == gen, self.room === newRoom else {
                        await Self.stopRetiredRoomCaptures(room: newRoom)
                        return
                    }
                    if self.cameraEpoch == initialCameraEpoch || !self.isCameraDesired {
                        isCameraEnabled = false
                    }
                }
            } else {
                isCameraEnabled = false
            }
            emitSnapshot()
        } catch {
            guard self.transportGeneration == gen, self.room === newRoom else {
                await newRoom.disconnect()
                return
            }
            connectionState = .failed(UserFacingError.message(for: error))
            self.localParticipantStateCancellable?.cancel()
            self.localParticipantStateCancellable = nil
            self.room = nil
            emitSnapshot()
            throw error
        }
    }

    public func disconnect() async {
        #if os(iOS)
        if BroadcastManager.shared.isBroadcasting {
            BroadcastManager.shared.requestStop()
        }
        #endif
        transportGeneration &+= 1
        screenShareEpoch &+= 1
        micEpoch &+= 1
        cameraEpoch &+= 1
        let oldRoom = self.room
        let oldPub = self.activeScreenSharePublication
        let pendingPubs = self.pendingStopScreenSharePublications
        cancelPendingScreenSharePublish()
        cancelPendingMicActivation()
        cancelPendingCameraActivation()
        micMuteSerializer.reset()
        cameraMuteSerializer.reset()
        let inFlightTracks = Array(self.pendingLocalTracks.values)
        let publishTasks = Array(self.activePublishTasks.values)
        self.localParticipantStateCancellable?.cancel()
        self.localParticipantStateCancellable = nil
        self.room = nil
        self.isRoomConnected = false
        self.activeScreenSharePublication = nil
        self.activeScreenShareSource = nil
        self.activeMicPublication = nil
        self.activeCameraPublication = nil
        self.retiringPublications.removeAllObjects()
        self.retiringTracks.removeAllObjects()
        self.pendingStopScreenSharePublications = []
        self.pendingLocalTracks.removeAll()
        self.activePublishTasks.removeAll()
        self.isScreenShareDesired = false
        self.isMicDesired = false
        self.isCameraDesired = false
        self.isMicEnabled = false
        self.isCameraEnabled = false
        self.connectionState = .disconnected
        emitSnapshot()

        for task in publishTasks {
            task.cancel()
        }

        // Single owner for tearing down `oldRoom`: stop ALL local capture tracks (mic, camera,
        // screen share, and any in-flight unpublished tracks) directly via `track.stop()` without
        // racing `localParticipant.unpublish` against `oldRoom.disconnect()`, and close `oldRoom`
        // immediately so capture stops right away even if LiveKit leave/publish signaling stalls.
        for track in Self.collectLocalTracksToStop(
            oldRoom: oldRoom,
            oldPub: oldPub,
            pendingPubs: pendingPubs,
            extraTracks: inFlightTracks
        ) {
            Task {
                try? await track.stop()
            }
        }
        if let oldRoom {
            await oldRoom.disconnect()
        }
        for entry in pendingPubs where entry.room !== oldRoom {
            Task {
                try? await entry.room.localParticipant.unpublish(publication: entry.publication)
            }
        }
    }

    private static func collectLocalTracksToStop(
        oldRoom: Room?,
        oldPub: LocalTrackPublication?,
        pendingPubs: [(room: Room, publication: LocalTrackPublication, source: ScreenShareSourceDescriptor)],
        extraTracks: [Track] = []
    ) -> [Track] {
        var seen = Set<ObjectIdentifier>()
        var tracks: [Track] = []
        func appendIfNew(_ track: Track?) {
            guard let track else { return }
            let id = ObjectIdentifier(track)
            if seen.insert(id).inserted {
                tracks.append(track)
            }
        }
        if let oldRoom {
            for pub in oldRoom.localParticipant.trackPublications.values {
                appendIfNew(pub.track)
            }
        }
        appendIfNew(oldPub?.track)
        for entry in pendingPubs {
            appendIfNew(entry.publication.track)
        }
        for track in extraTracks {
            appendIfNew(track)
        }
        return tracks
    }

    private static func stopRetiredRoomCaptures(
        room: Room,
        extraPublication: LocalTrackPublication? = nil,
        extraTrack: Track? = nil
    ) async {
        let extras = extraTrack.map { [$0] } ?? []
        for track in collectLocalTracksToStop(
            oldRoom: room,
            oldPub: extraPublication,
            pendingPubs: [],
            extraTracks: extras
        ) {
            try? await track.stop()
        }
        await room.disconnect()
    }

    private func cancelPendingScreenSharePublish() {
        activeScreenSharePublishTask?.cancel()
        activeScreenSharePublishTask = nil
        if let track = pendingScreenShareTrack {
            pendingScreenShareTrack = nil
            pendingLocalTracks.removeValue(forKey: ObjectIdentifier(track))
            Task {
                try? await track.stop()
            }
        }
    }

    private func cancelPendingMicActivation() {
        activeMicPublishTask?.cancel()
        activeMicPublishTask = nil
        inFlightMicEnableTask?.task.cancel()
        inFlightMicEnableTask = nil
        if let track = pendingMicTrack {
            pendingMicTrack = nil
            pendingLocalTracks.removeValue(forKey: ObjectIdentifier(track))
            let alreadyPublished = self.room?.localParticipant.trackPublications.values.contains { $0.track === track } ?? false
            if !alreadyPublished {
                retiringTracks.add(track)
                micMuteSerializer.notifyStateChanged()
                Task {
                    try? await track.stop()
                }
            }
        }
    }

    private func cancelPendingCameraActivation() {
        activeCameraPublishTask?.cancel()
        activeCameraPublishTask = nil
        inFlightCameraEnableTask?.task.cancel()
        inFlightCameraEnableTask = nil
        if let track = pendingCameraTrack {
            pendingCameraTrack = nil
            pendingLocalTracks.removeValue(forKey: ObjectIdentifier(track))
            let alreadyPublished = self.room?.localParticipant.trackPublications.values.contains { $0.track === track } ?? false
            if !alreadyPublished {
                retiringTracks.add(track)
                cameraMuteSerializer.notifyStateChanged()
                Task {
                    try? await track.stop()
                }
            }
        }
    }

    /// Starts capture explicitly BEFORE `publish(...)` so `disconnect()` / disable's `track.stop()`
    /// is NEVER a no-op on an unstarted track, and wraps `publish(...)` in a cancellable tracked task.
    private func publishTrackedAudio(
        track: LocalAudioTrack,
        in room: Room,
        gen: UInt64,
        myMicEpoch: UInt64
    ) async throws -> LocalTrackPublication? {
        let trackId = ObjectIdentifier(track)
        pendingLocalTracks[trackId] = track
        pendingMicTrack = track
        defer {
            pendingLocalTracks.removeValue(forKey: trackId)
            if pendingMicTrack === track { pendingMicTrack = nil }
        }

        guard self.transportGeneration == gen, self.room === room, self.micEpoch == myMicEpoch else {
            try? await track.stop()
            return nil
        }
        do {
            try await track.start()
        } catch {
            try? await track.stop()
            throw error
        }
        guard self.transportGeneration == gen, self.room === room, self.micEpoch == myMicEpoch else {
            try? await track.stop()
            return nil
        }

        let taskId = UUID()
        let publishTask = Task<LocalTrackPublication, Error> {
            try await room.localParticipant.publish(audioTrack: track)
        }
        activePublishTasks[taskId] = publishTask
        activeMicPublishTask = publishTask
        defer {
            activePublishTasks.removeValue(forKey: taskId)
            if activeMicPublishTask == publishTask { activeMicPublishTask = nil }
        }

        do {
            let pub = try await publishTask.value
            if self.transportGeneration != gen || self.room !== room {
                await Self.stopRetiredRoomCaptures(room: room, extraPublication: pub, extraTrack: track)
                return nil
            }
            if self.micEpoch != myMicEpoch {
                await cleanupSupersededMediaPublication(pub, in: room, gen: gen, isMic: true)
                return nil
            }
            return pub
        } catch {
            try? await track.stop()
            throw error
        }
    }

    /// Starts capture explicitly BEFORE `publish(...)` so `disconnect()` / disable / screen switch's
    /// `track.stop()` is NEVER a no-op on an unstarted track, and wraps `publish(...)` in a
    /// cancellable tracked task.
    private func publishTrackedVideo(
        track: LocalVideoTrack,
        in room: Room,
        gen: UInt64,
        myCameraEpoch: UInt64? = nil,
        screenShareEpoch expectedShareEpoch: UInt64? = nil
    ) async throws -> LocalTrackPublication? {
        let trackId = ObjectIdentifier(track)
        pendingLocalTracks[trackId] = track
        if expectedShareEpoch != nil {
            pendingScreenShareTrack = track
        } else if myCameraEpoch != nil {
            pendingCameraTrack = track
        }
        defer {
            pendingLocalTracks.removeValue(forKey: trackId)
            if expectedShareEpoch != nil, pendingScreenShareTrack === track {
                pendingScreenShareTrack = nil
            }
            if myCameraEpoch != nil, pendingCameraTrack === track {
                pendingCameraTrack = nil
            }
        }

        let isStillValid = {
            self.transportGeneration == gen
                && self.room === room
                && (expectedShareEpoch == nil || self.screenShareEpoch == expectedShareEpoch)
                && (myCameraEpoch == nil || self.cameraEpoch == myCameraEpoch)
        }

        guard isStillValid() else {
            try? await track.stop()
            return nil
        }
        do {
            try await track.start()
        } catch {
            try? await track.stop()
            // Suppress expected cancellation / superseded errors when a screen-share publish was
            // intentionally replaced, stopped, or the call ended.
            if expectedShareEpoch != nil,
               error is CancellationError
                || Task.isCancelled
                || !isStillValid()
                || !self.isScreenShareDesired
            {
                return nil
            }
            throw error
        }
        guard isStillValid() else {
            try? await track.stop()
            return nil
        }

        let taskId = UUID()
        let publishTask = Task<LocalTrackPublication, Error> {
            try await room.localParticipant.publish(videoTrack: track)
        }
        activePublishTasks[taskId] = publishTask
        if expectedShareEpoch != nil {
            activeScreenSharePublishTask = publishTask
        } else if myCameraEpoch != nil {
            activeCameraPublishTask = publishTask
        }
        defer {
            activePublishTasks.removeValue(forKey: taskId)
            if expectedShareEpoch != nil, activeScreenSharePublishTask == publishTask {
                activeScreenSharePublishTask = nil
            }
            if myCameraEpoch != nil, activeCameraPublishTask == publishTask {
                activeCameraPublishTask = nil
            }
        }

        do {
            let pub = try await publishTask.value
            if self.transportGeneration != gen || self.room !== room {
                await Self.stopRetiredRoomCaptures(room: room, extraPublication: pub, extraTrack: track)
                return nil
            }
            if let myCameraEpoch, self.cameraEpoch != myCameraEpoch {
                await cleanupSupersededMediaPublication(pub, in: room, gen: gen, isMic: false)
                return nil
            }
            return pub
        } catch {
            try? await track.stop()
            // Suppress expected cancellation / superseded errors when a screen-share publish was
            // intentionally replaced, stopped, or the call ended.
            if expectedShareEpoch != nil,
               error is CancellationError
                || Task.isCancelled
                || !isStillValid()
                || !self.isScreenShareDesired
            {
                return nil
            }
            throw error
        }
    }

    private func isEligibleReusablePublication(_ pub: LocalTrackPublication) -> Bool {
        guard let room = self.room,
              room.localParticipant.trackPublications.values.contains(where: { $0 === pub })
        else { return false }
        if retiringPublications.contains(pub) {
            return false
        }
        if let track = pub.track, retiringTracks.contains(track) {
            return false
        }
        return true
    }

    private func isEligibleMuteTarget(_ target: any CallTrackMuteTarget) -> Bool {
        guard let pub = target as? LocalTrackPublication else { return true }
        return isEligibleReusablePublication(pub)
    }

    /// Single invariant for superseded mic/camera publications:
    /// - Retired room, orphaned duplicate, or retiring track -> stop track + mute directly (never reused).
    /// - Current-room reusable publication -> NEVER call raw `track.stop()` or raw `pub.mute()`;
    ///   route strictly through the serializer when `!isDesired`, and do NOTHING when `isDesired`.
    private func cleanupSupersededMediaPublication(
        _ pub: LocalTrackPublication,
        in room: Room,
        gen: UInt64,
        isMic: Bool
    ) async {
        guard self.transportGeneration == gen, self.room === room else {
            try? await pub.track?.stop()
            try? await pub.mute()
            return
        }
        let activeOwned = isMic ? self.activeMicPublication : self.activeCameraPublication
        let isDesired = isMic ? self.isMicDesired : self.isCameraDesired
        let serializer = isMic ? self.micMuteSerializer : self.cameraMuteSerializer
        let isRetiringTrack = pub.track.map { retiringTracks.contains($0) } ?? false
        let isOrphanedDuplicate = activeOwned != nil && activeOwned !== pub && activeOwned?.sid != pub.sid
        if isOrphanedDuplicate || isRetiringTrack {
            retiringPublications.add(pub)
            serializer.notifyStateChanged()
            try? await pub.track?.stop()
            try? await pub.mute()
        } else if !isDesired {
            try? await serializer.reconcile(
                targets: [pub],
                desiredMuted: true,
                isEligible: { [weak self] target in self?.isEligibleMuteTarget(target) ?? false }
            )
        }
    }

    /// Creates & publishes (or unmutes) the local microphone track while retaining a direct
    /// handle in `pendingLocalTracks` + `pendingMicTrack` before `start()` / `publish(...)` so
    /// disable or retirement stops unpublished capture immediately even if publish signaling stalls.
    /// Ensures macOS/iOS camera or microphone permission is granted before touching AVFoundation capture.
    /// Explicitly prompts when `.notDetermined` and throws a clear `CallMediaPermissionError` on denial.
    public static func ensureMediaPermission(
        for mediaType: AVMediaType,
        statusProvider: (AVMediaType) -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: $0) },
        requestAccess: @escaping (AVMediaType) async -> Bool = { await AVCaptureDevice.requestAccess(for: $0) }
    ) async throws {
        let deniedError: CallMediaPermissionError = (mediaType == .video) ? .cameraDenied : .microphoneDenied
        switch statusProvider(mediaType) {
        case .authorized:
            return
        case .notDetermined:
            let granted = await requestAccess(mediaType)
            if !granted {
                throw deniedError
            }
        case .denied, .restricted:
            throw deniedError
        @unknown default:
            throw deniedError
        }
    }

    private func enableMicrophoneTrack(
        in room: Room,
        gen: UInt64,
        myMicEpoch: UInt64
    ) async throws -> LocalTrackPublication? {
        guard !Task.isCancelled,
              self.transportGeneration == gen,
              self.room === room,
              self.micEpoch == myMicEpoch,
              self.isMicDesired
        else { return nil }
        if let existing = room.localParticipant.localAudioTracks.first(where: {
            $0.source == .microphone && self.isEligibleReusablePublication($0)
        }) {
            activeMicPublication = existing
            let trackId = existing.track.map { ObjectIdentifier($0) }
            if let track = existing.track, let trackId {
                pendingLocalTracks[trackId] = track
            }
            defer {
                if let trackId { pendingLocalTracks.removeValue(forKey: trackId) }
            }
            try await micMuteSerializer.reconcile(
                targets: [existing],
                desiredMuted: false,
                isEligible: { [weak self] target in self?.isEligibleMuteTarget(target) ?? false }
            )
            if self.transportGeneration != gen || self.room !== room {
                await Self.stopRetiredRoomCaptures(room: room, extraPublication: existing, extraTrack: existing.track)
                return nil
            }
            if self.micEpoch != myMicEpoch {
                await cleanupSupersededMediaPublication(existing, in: room, gen: gen, isMic: true)
                return nil
            }
            return existing
        }
        try await Self.ensureMediaPermission(for: .audio)
        guard !Task.isCancelled,
              self.transportGeneration == gen,
              self.room === room,
              self.micEpoch == myMicEpoch,
              self.isMicDesired
        else { return nil }
        let track = await LocalAudioTrack.createTrack()
        return try await publishTrackedAudio(track: track, in: room, gen: gen, myMicEpoch: myMicEpoch)
    }

    /// Creates & publishes (or unmutes) the local camera track while retaining a direct handle in
    /// `pendingLocalTracks` + `pendingCameraTrack` before `start()` / `publish(...)` so disable or
    /// retirement stops unpublished capture immediately even if publish signaling stalls.
    private func enableCameraTrack(
        in room: Room,
        gen: UInt64,
        myCameraEpoch: UInt64
    ) async throws -> LocalTrackPublication? {
        guard !Task.isCancelled,
              self.transportGeneration == gen,
              self.room === room,
              self.cameraEpoch == myCameraEpoch,
              self.isCameraDesired
        else { return nil }
        if let existing = room.localParticipant.localVideoTracks.first(where: {
            $0.source == .camera && self.isEligibleReusablePublication($0)
        }) {
            activeCameraPublication = existing
            let trackId = existing.track.map { ObjectIdentifier($0) }
            if let track = existing.track, let trackId {
                pendingLocalTracks[trackId] = track
            }
            defer {
                if let trackId { pendingLocalTracks.removeValue(forKey: trackId) }
            }
            try await cameraMuteSerializer.reconcile(
                targets: [existing],
                desiredMuted: false,
                isEligible: { [weak self] target in self?.isEligibleMuteTarget(target) ?? false }
            )
            if self.transportGeneration != gen || self.room !== room {
                await Self.stopRetiredRoomCaptures(room: room, extraPublication: existing, extraTrack: existing.track)
                return nil
            }
            if self.cameraEpoch != myCameraEpoch {
                await cleanupSupersededMediaPublication(existing, in: room, gen: gen, isMic: false)
                return nil
            }
            return existing
        }
        try await Self.ensureMediaPermission(for: .video)
        guard !Task.isCancelled,
              self.transportGeneration == gen,
              self.room === room,
              self.cameraEpoch == myCameraEpoch,
              self.isCameraDesired
        else { return nil }
        #if os(macOS)
        let preferredCameraId = selectedVideoInputId
        let chosenDevice = await Self.resolveSelectedVideoInputDeviceOffMainThread(preferredId: preferredCameraId)
        guard !Task.isCancelled,
              self.transportGeneration == gen,
              self.room === room,
              self.cameraEpoch == myCameraEpoch,
              self.isCameraDesired
        else { return nil }
        let cameraOptions: CameraCaptureOptions
        if let chosenDevice {
            selectedVideoInputId = chosenDevice.uniqueID
            cameraOptions = CameraCaptureOptions(device: chosenDevice)
        } else {
            cameraOptions = CameraCaptureOptions()
        }
        let track = await LocalVideoTrack.createCameraTrack(options: cameraOptions)
        #else
        let track = await LocalVideoTrack.createCameraTrack()
        #endif
        return try await publishTrackedVideo(track: track, in: room, gen: gen, myCameraEpoch: myCameraEpoch)
    }

    public func setMicrophone(enabled: Bool) async throws {
        if !enabled {
            // Apply OFF IMMEDIATELY even while `!isRoomConnected` (e.g. `.reconnecting`): advance
            // epoch, cancel any stalled enable publish, stop any pending track, and reconcile all
            // existing microphone publications on `room` (if present) to muted right away!
            let gen = transportGeneration
            micEpoch &+= 1
            isMicDesired = false
            let myMicEpoch = micEpoch
            cancelPendingMicActivation()
            isMicEnabled = false
            if isRoomConnected {
                emitSnapshot()
            }
            if let room {
                let micPubs = room.localParticipant.localAudioTracks.filter {
                    $0.source == .microphone && self.isEligibleReusablePublication($0)
                }
                if !micPubs.isEmpty {
                    try await micMuteSerializer.reconcile(
                        targets: micPubs,
                        desiredMuted: true,
                        isEligible: { [weak self] target in self?.isEligibleMuteTarget(target) ?? false }
                    )
                }
                if self.transportGeneration == gen, self.room === room, self.micEpoch == myMicEpoch, isRoomConnected {
                    isMicEnabled = false
                    emitSnapshot()
                }
            }
            return
        }

        // Only `enabled == true` waits for `isRoomConnected` before publishing (recording intent
        // without emitting a full snapshot that could clobber the other source's pre-join state).
        guard let room, isRoomConnected else {
            micEpoch &+= 1
            isMicDesired = true
            isMicEnabled = true
            return
        }
        let gen = transportGeneration

        // Coalesce onto an already in-flight enable for the current `micEpoch` so rapid enables
        // never publish duplicate microphone tracks.
        if let inFlight = inFlightMicEnableTask, inFlight.epoch == micEpoch, isMicDesired {
            _ = try await inFlight.task.value
            return
        }

        micEpoch &+= 1
        isMicDesired = true
        let myMicEpoch = micEpoch
        isMicEnabled = true
        emitSnapshot()

        let task = Task<LocalTrackPublication?, Error> { @MainActor [weak self] in
            guard let self else { return nil }
            return try await self.enableMicrophoneTrack(in: room, gen: gen, myMicEpoch: myMicEpoch)
        }
        inFlightMicEnableTask = (epoch: myMicEpoch, task: task)
        defer {
            if inFlightMicEnableTask?.epoch == myMicEpoch {
                inFlightMicEnableTask = nil
            }
        }

        do {
            let pub = try await task.value
            guard self.transportGeneration == gen, self.room === room else {
                await Self.stopRetiredRoomCaptures(room: room, extraPublication: pub)
                return
            }
            guard self.micEpoch == myMicEpoch else {
                if let pub {
                    await cleanupSupersededMediaPublication(pub, in: room, gen: gen, isMic: true)
                }
                return
            }
            activeMicPublication = pub
            isMicEnabled = true
            emitSnapshot()
        } catch {
            if self.transportGeneration != gen || self.room !== room {
                await Self.stopRetiredRoomCaptures(room: room)
                return
            }
            if self.micEpoch == myMicEpoch {
                isMicDesired = false
                isMicEnabled = false
                emitSnapshot()
                throw error
            }
        }
    }

    public func setCamera(enabled: Bool) async throws {
        if !enabled {
            // Apply OFF IMMEDIATELY even while `!isRoomConnected` (e.g. `.reconnecting`): advance
            // epoch, cancel any stalled enable publish, stop any pending track, and reconcile all
            // existing camera publications on `room` (if present) to muted right away!
            let gen = transportGeneration
            cameraEpoch &+= 1
            isCameraDesired = false
            let myCameraEpoch = cameraEpoch
            cancelPendingCameraActivation()
            isCameraEnabled = false
            if isRoomConnected {
                emitSnapshot()
            }
            if let room {
                let camPubs = room.localParticipant.localVideoTracks.filter {
                    $0.source == .camera && self.isEligibleReusablePublication($0)
                }
                if !camPubs.isEmpty {
                    try await cameraMuteSerializer.reconcile(
                        targets: camPubs,
                        desiredMuted: true,
                        isEligible: { [weak self] target in self?.isEligibleMuteTarget(target) ?? false }
                    )
                }
                if self.transportGeneration == gen, self.room === room, self.cameraEpoch == myCameraEpoch, isRoomConnected {
                    isCameraEnabled = false
                    emitSnapshot()
                }
            }
            return
        }

        // Only `enabled == true` waits for `isRoomConnected` before publishing (recording intent
        // without emitting a full snapshot that could clobber the other source's pre-join state).
        guard let room, isRoomConnected else {
            cameraEpoch &+= 1
            isCameraDesired = true
            isCameraEnabled = true
            return
        }
        let gen = transportGeneration

        // Coalesce onto an already in-flight enable for the current `cameraEpoch` so rapid enables
        // never publish duplicate camera tracks.
        if let inFlight = inFlightCameraEnableTask, inFlight.epoch == cameraEpoch, isCameraDesired {
            _ = try await inFlight.task.value
            return
        }

        cameraEpoch &+= 1
        isCameraDesired = true
        let myCameraEpoch = cameraEpoch
        isCameraEnabled = true
        emitSnapshot()

        let task = Task<LocalTrackPublication?, Error> { @MainActor [weak self] in
            guard let self else { return nil }
            return try await self.enableCameraTrack(in: room, gen: gen, myCameraEpoch: myCameraEpoch)
        }
        inFlightCameraEnableTask = (epoch: myCameraEpoch, task: task)
        defer {
            if inFlightCameraEnableTask?.epoch == myCameraEpoch {
                inFlightCameraEnableTask = nil
            }
        }

        do {
            let pub = try await task.value
            guard self.transportGeneration == gen, self.room === room else {
                await Self.stopRetiredRoomCaptures(room: room, extraPublication: pub)
                return
            }
            guard self.cameraEpoch == myCameraEpoch else {
                if let pub {
                    await cleanupSupersededMediaPublication(pub, in: room, gen: gen, isMic: false)
                }
                return
            }
            activeCameraPublication = pub
            isCameraEnabled = true
            emitSnapshot()
        } catch {
            if self.transportGeneration != gen || self.room !== room {
                await Self.stopRetiredRoomCaptures(room: room)
                return
            }
            if self.cameraEpoch == myCameraEpoch {
                isCameraDesired = false
                isCameraEnabled = false
                emitSnapshot()
                throw error
            }
        }
    }

    public func startScreenShare(
        source: ScreenShareSourceDescriptor?,
        options: ScreenShareOptions
    ) async throws {
        guard let room else { return }
        let gen = transportGeneration
        screenShareEpoch &+= 1
        isScreenShareDesired = true
        let shareEpoch = screenShareEpoch
        // Immediately cancel any superseded screen-share publish task and stop its pending track
        // before starting the new source so a stalled source A never keeps capturing.
        cancelPendingScreenSharePublish()

        let lkOptions = ScreenShareCaptureOptions(
            dimensions: .h1080_169,
            fps: options.optimization.fps,
            showCursor: options.showCursor,
            appAudio: options.includeSystemAudio
        )

        #if os(macOS)
        let resolvedSource: any MacOSScreenCaptureSource
        if let explicit = source?.captureSource {
            resolvedSource = explicit
        } else {
            resolvedSource = try await MacOSScreenCapturer.mainDisplaySource()
        }
        guard self.transportGeneration == gen,
              self.room === room,
              self.screenShareEpoch == shareEpoch
        else { return }

        let previousPub = activeScreenSharePublication
        if let previousPub {
            // Stop the old screen-share capture track locally BEFORE awaiting `unpublish` so
            // capture stops immediately even if renegotiation stalls.
            if let prevTrack = previousPub.track {
                Task {
                    try? await prevTrack.stop()
                }
            }
            try await room.localParticipant.unpublish(publication: previousPub)
            if self.transportGeneration == gen,
               self.room === room,
               activeScreenSharePublication === previousPub
            {
                activeScreenSharePublication = nil
            }
        }
        guard self.transportGeneration == gen,
              self.room === room,
              self.screenShareEpoch == shareEpoch
        else { return }

        let track = await LocalVideoTrack.createMacOSScreenShareTrack(
            source: resolvedSource,
            options: lkOptions
        )
        guard self.transportGeneration == gen,
              self.room === room,
              self.screenShareEpoch == shareEpoch
        else {
            try? await track.stop()
            return
        }

        let descriptor = source ?? ScreenShareSourceDescriptor(
            id: "main-display",
            kind: .display,
            title: "Main Display"
        )
        guard let pub = try await publishTrackedVideo(
            track: track,
            in: room,
            gen: gen,
            screenShareEpoch: shareEpoch
        ) else {
            return
        }
        guard self.transportGeneration == gen,
              self.room === room,
              self.screenShareEpoch == shareEpoch
        else {
            // Superseded (e.g. `stopScreenShare()` or a newer switch ran while publishing):
            // immediately unpublish the late track. If `unpublish` throws, retain the live
            // publication so UI never falsely shows sharing stopped and retry can stop it.
            do {
                try await room.localParticipant.unpublish(publication: pub)
            } catch {
                if self.transportGeneration == gen, self.room === room, activeScreenSharePublication == nil {
                    activeScreenSharePublication = pub
                    activeScreenShareSource = descriptor
                } else {
                    pendingStopScreenSharePublications.append((room: room, publication: pub, source: descriptor))
                }
                emitSnapshot()
                throw error
            }
            return
        }
        activeScreenSharePublication = pub
        activeScreenShareSource = descriptor
        #else
        let previousPub = activeScreenSharePublication
        if let previousPub {
            // Stop the old screen-share capture track locally BEFORE awaiting `unpublish` so
            // capture stops immediately even if renegotiation stalls.
            if let prevTrack = previousPub.track {
                Task {
                    try? await prevTrack.stop()
                }
            }
            try await room.localParticipant.unpublish(publication: previousPub)
            if self.transportGeneration == gen,
               self.room === room,
               activeScreenSharePublication === previousPub
            {
                activeScreenSharePublication = nil
            }
        }
        guard self.transportGeneration == gen,
              self.room === room,
              self.screenShareEpoch == shareEpoch
        else { return }

        let descriptor = source ?? ScreenShareSourceDescriptor(
            id: "ios-screen",
            kind: .display,
            title: "Screen"
        )
        let broadcastOptions = ScreenShareCaptureOptions(
            dimensions: lkOptions.dimensions,
            fps: lkOptions.fps,
            useBroadcastExtension: true
        )
        let track = await LocalVideoTrack.createBroadcastScreenCapturerTrack(options: broadcastOptions)
        guard let pub = try await publishTrackedVideo(
            track: track,
            in: room,
            gen: gen,
            screenShareEpoch: shareEpoch
        ) else {
            return
        }
        guard self.transportGeneration == gen,
              self.room === room,
              self.screenShareEpoch == shareEpoch
        else {
            // Superseded (e.g. `stopScreenShare()` or a newer switch ran while publishing):
            // immediately unpublish the late track (retaining if `unpublish` throws).
            do {
                try await room.localParticipant.unpublish(publication: pub)
            } catch {
                if self.transportGeneration == gen, self.room === room, activeScreenSharePublication == nil {
                    activeScreenSharePublication = pub
                    activeScreenShareSource = descriptor
                } else {
                    pendingStopScreenSharePublications.append((room: room, publication: pub, source: descriptor))
                }
                emitSnapshot()
                throw error
            }
            return
        }
        activeScreenSharePublication = pub
        activeScreenShareSource = descriptor
        #endif
        emitSnapshot()
    }

    public func stopScreenShare() async throws {
        // Capture all stop targets BEFORE any `await` so a delayed stop can NEVER clear a
        // replacement call's share or drop publications appended to `pendingStopScreenSharePublications`
        // while an earlier `unpublish` is in flight.
        #if os(iOS)
        if BroadcastManager.shared.isBroadcasting {
            BroadcastManager.shared.requestStop()
        }
        #endif
        screenShareEpoch &+= 1
        isScreenShareDesired = false
        let stopEpoch = screenShareEpoch
        cancelPendingScreenSharePublish()
        let targetGen = transportGeneration
        let targetRoom = self.room
        let targetActive = self.activeScreenSharePublication
        let pendingSnapshot = self.pendingStopScreenSharePublications
        var firstError: Error?
        var removedPending = false

        // Stop the active screen-share capture track locally IMMEDIATELY (before awaiting older
        // `pendingSnapshot` cleanup or `unpublish` renegotiation) so local capture ceases at once.
        if let activeTrack = targetActive?.track {
            Task {
                try? await activeTrack.stop()
            }
        }
        for entry in pendingSnapshot {
            if let pendingTrack = entry.publication.track {
                Task {
                    try? await pendingTrack.stop()
                }
            }
        }

        for entry in pendingSnapshot {
            #if !os(macOS)
            // On iOS, if a newer share adopted this reused publication on the same room, do not
            // unpublish it out from under the newer share.
            let adoptedByNewerShare = self.transportGeneration == targetGen
                && self.room === entry.room
                && (self.screenShareEpoch != stopEpoch || self.isScreenShareDesired)
                && (self.activeScreenSharePublication === entry.publication
                    || self.activeScreenSharePublication?.sid == entry.publication.sid)
            if adoptedByNewerShare {
                self.pendingStopScreenSharePublications.removeAll { existing in
                    existing.publication === entry.publication
                }
                removedPending = true
                continue
            }
            #endif
            do {
                try await entry.room.localParticipant.unpublish(publication: entry.publication)
                self.pendingStopScreenSharePublications.removeAll { existing in
                    existing.publication === entry.publication
                }
                removedPending = true
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        guard let targetRoom else {
            if self.transportGeneration == targetGen, self.room == nil {
                activeScreenSharePublication = nil
                activeScreenShareSource = nil
                emitSnapshot()
            } else if removedPending {
                emitSnapshot()
            }
            if let firstError { throw firstError }
            return
        }

        if let targetActive {
            #if !os(macOS)
            // On iOS, `setScreenShare(enabled: true)` can reuse the same `LocalTrackPublication`
            // across a rapid stop -> start. If a newer `startScreenShare` started while we awaited
            // pending cleanup, do NOT unpublish the reused publication out from under it.
            let supersededByNewShare = self.transportGeneration == targetGen
                && self.room === targetRoom
                && (self.screenShareEpoch != stopEpoch || self.isScreenShareDesired)
            if !supersededByNewShare {
                do {
                    try await targetRoom.localParticipant.unpublish(publication: targetActive)
                    if self.screenShareEpoch == stopEpoch,
                       self.transportGeneration == targetGen,
                       self.room === targetRoom,
                       self.activeScreenSharePublication === targetActive
                    {
                        activeScreenSharePublication = nil
                        activeScreenShareSource = nil
                    }
                } catch {
                    if firstError == nil { firstError = error }
                }
            }
            #else
            // Do NOT clear tracked publication/source if `unpublish` throws so the UI still
            // reflects the live shared track and allows retrying stop.
            do {
                try await targetRoom.localParticipant.unpublish(publication: targetActive)
                if self.transportGeneration == targetGen,
                   self.room === targetRoom,
                   self.activeScreenSharePublication === targetActive
                {
                    activeScreenSharePublication = nil
                    activeScreenShareSource = nil
                }
            } catch {
                if firstError == nil { firstError = error }
            }
            #endif
        } else if firstError == nil,
                  self.screenShareEpoch == stopEpoch,
                  !self.isScreenShareDesired,
                  self.transportGeneration == targetGen,
                  self.room === targetRoom,
                  self.activeScreenSharePublication == nil
        {
            do {
                _ = try await targetRoom.localParticipant.setScreenShare(enabled: false)
                if self.screenShareEpoch == stopEpoch,
                   self.transportGeneration == targetGen,
                   self.room === targetRoom,
                   self.activeScreenSharePublication == nil
                {
                    activeScreenSharePublication = nil
                    activeScreenShareSource = nil
                }
            } catch {
                firstError = error
            }
        }

        if self.transportGeneration == targetGen || removedPending {
            emitSnapshot()
        }
        if let firstError {
            throw firstError
        }
    }

    public func switchCameraPosition() async throws {
        guard let room, isRoomConnected else { return }
        for pub in room.localParticipant.localVideoTracks where pub.source == .camera {
            if let videoTrack = pub.track as? LocalVideoTrack,
               let cameraCapturer = videoTrack.capturer as? CameraCapturer
            {
                try await cameraCapturer.switchCameraPosition()
                return
            }
        }
    }

    public static func mediaPermissionStatus(
        for mediaType: AVMediaType,
        statusProvider: (AVMediaType) -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: $0) }
    ) -> CallMediaPermissionStatus {
        switch statusProvider(mediaType) {
        case .authorized:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted:
            return .denied
        @unknown default:
            return .denied
        }
    }

    #if os(iOS)
    private func handleIOSBroadcastStateChanged(isBroadcasting: Bool) async {
        if isBroadcasting {
            guard isRoomConnected else {
                BroadcastManager.shared.requestStop()
                return
            }
            guard activeScreenSharePublication == nil else { return }
            let descriptor = ScreenShareSourceDescriptor(
                id: "ios-screen",
                kind: .display,
                title: "Screen"
            )
            do {
                try await startScreenShare(source: descriptor, options: ScreenShareOptions())
            } catch {
                NSLog("[Alkemio Calls] iOS broadcast screen-share publish failed: %@", String(describing: error))
                BroadcastManager.shared.requestStop()
            }
        } else {
            guard activeScreenSharePublication != nil
                    || activeScreenShareSource != nil
                    || isScreenShareDesired
            else { return }
            try? await stopScreenShare()
        }
    }
    #endif

    /// Reconciles active audio device selection when macOS audio devices hotplug or the OS
    /// default device changes:
    /// - When `followDefault` is `true`, keeps selection pinned to `defaultId` so OS default
    ///   changes (e.g. AirPods / Control Center) are followed automatically.
    /// - When a manually chosen device disconnects (`currentId` no longer in `availableIds`),
    ///   falls back cleanly to `defaultId` and re-enables `followDefault`.
    public nonisolated static func reconcileAudioSelection(
        currentId: String?,
        availableIds: [String],
        defaultId: String,
        followDefault: Bool
    ) -> (selectedId: String, followDefault: Bool, switchedToDefault: Bool) {
        if followDefault {
            return (defaultId, true, currentId != defaultId)
        }
        if let currentId, availableIds.contains(currentId) {
            return (currentId, false, false)
        }
        return (defaultId, true, true)
    }

    public func requestMediaPermission(for mediaType: AVMediaType) async throws {
        defer { emitSnapshot() }
        try await Self.ensureMediaPermission(for: mediaType)
    }

    public func selectAudioInput(deviceId: String) async {
        #if os(macOS)
        let prevFollow = followSystemDefaultAudioInput
        let prevSelectedId = cachedDevices.selectedAudioInputId
        let prevPersisted = UserDefaults.standard.string(forKey: Self.persistedAudioInputDefaultsKey)

        let isDefault = (deviceId == cachedDevices.defaultAudioInputId)
            || (cachedDevices.audioInputs.first(where: { $0.id == deviceId })?.isDefault == true)
        followSystemDefaultAudioInput = isDefault
        cachedDevices.selectedAudioInputId = deviceId
        let reqGen = deviceSwitchCoordinator.beginAudioInputSwitch(deviceId: deviceId)
        // Optimistic instant UI feedback on frame 1 (menu dismisses & checkmark updates with zero freeze).
        emitSnapshot()

        let updated = await Self.onDeviceQueue { () -> (devices: CachedCallMediaDevices, appliedIsDefault: Bool, found: Bool) in
            let defaultInput = AudioManager.shared.defaultInputDevice
            if deviceId == defaultInput.deviceId {
                AudioManager.shared.inputDevice = defaultInput
                return (Self.snapshotDevicesSync(), true, true)
            } else if let device = AudioManager.shared.inputDevices.first(where: { $0.deviceId == deviceId }) {
                AudioManager.shared.inputDevice = device
                return (Self.snapshotDevicesSync(), device.isDefault, true)
            } else {
                return (Self.snapshotDevicesSync(), prevFollow, false)
            }
        }

        // Only commit if no newer switch superseded this request.
        guard deviceSwitchCoordinator.finishAudioInputSwitch(reqGen) else { return }
        if updated.found {
            followSystemDefaultAudioInput = updated.appliedIsDefault
            if updated.appliedIsDefault {
                UserDefaults.standard.removeObject(forKey: Self.persistedAudioInputDefaultsKey)
            } else {
                UserDefaults.standard.set(deviceId, forKey: Self.persistedAudioInputDefaultsKey)
            }
        } else {
            // Device vanished before switch; revert optimistic state and preserve prior persistence.
            followSystemDefaultAudioInput = prevFollow
            cachedDevices.selectedAudioInputId = prevSelectedId
            if let prevPersisted {
                UserDefaults.standard.set(prevPersisted, forKey: Self.persistedAudioInputDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.persistedAudioInputDefaultsKey)
            }
        }
        applyRefreshedDevices(updated.devices)
        emitSnapshot()
        #endif
    }

    public func selectAudioOutput(deviceId: String) async {
        #if os(macOS)
        let prevFollow = followSystemDefaultAudioOutput
        let prevSelectedId = cachedDevices.selectedAudioOutputId
        let prevPersisted = UserDefaults.standard.string(forKey: Self.persistedAudioOutputDefaultsKey)

        let isDefault = (deviceId == cachedDevices.defaultAudioOutputId)
            || (cachedDevices.audioOutputs.first(where: { $0.id == deviceId })?.isDefault == true)
        followSystemDefaultAudioOutput = isDefault
        cachedDevices.selectedAudioOutputId = deviceId
        let reqGen = deviceSwitchCoordinator.beginAudioOutputSwitch(deviceId: deviceId)
        // Optimistic instant UI feedback on frame 1.
        emitSnapshot()

        let updated = await Self.onDeviceQueue { () -> (devices: CachedCallMediaDevices, appliedIsDefault: Bool, found: Bool) in
            let defaultOutput = AudioManager.shared.defaultOutputDevice
            if deviceId == defaultOutput.deviceId {
                AudioManager.shared.outputDevice = defaultOutput
                return (Self.snapshotDevicesSync(), true, true)
            } else if let device = AudioManager.shared.outputDevices.first(where: { $0.deviceId == deviceId }) {
                AudioManager.shared.outputDevice = device
                return (Self.snapshotDevicesSync(), device.isDefault, true)
            } else {
                return (Self.snapshotDevicesSync(), prevFollow, false)
            }
        }

        guard deviceSwitchCoordinator.finishAudioOutputSwitch(reqGen) else { return }
        if updated.found {
            followSystemDefaultAudioOutput = updated.appliedIsDefault
            if updated.appliedIsDefault {
                UserDefaults.standard.removeObject(forKey: Self.persistedAudioOutputDefaultsKey)
            } else {
                UserDefaults.standard.set(deviceId, forKey: Self.persistedAudioOutputDefaultsKey)
            }
        } else {
            followSystemDefaultAudioOutput = prevFollow
            cachedDevices.selectedAudioOutputId = prevSelectedId
            if let prevPersisted {
                UserDefaults.standard.set(prevPersisted, forKey: Self.persistedAudioOutputDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.persistedAudioOutputDefaultsKey)
            }
        }
        applyRefreshedDevices(updated.devices)
        emitSnapshot()
        #endif
    }

    #if os(macOS)
    private nonisolated static func onDeviceQueue<T: Sendable>(
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            deviceQueue.async {
                continuation.resume(returning: work())
            }
        }
    }

    private nonisolated static func discoverVideoInputDevicesSync() -> [AVCaptureDevice] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        return discovery.devices
    }

    private nonisolated static func snapshotDevicesSync() -> CachedCallMediaDevices {
        let defaultInput = AudioManager.shared.defaultInputDevice
        var inputs = AudioManager.shared.inputDevices.map {
            CallAudioDevice(
                id: $0.deviceId,
                name: $0.isDefault ? "System Default" : $0.name,
                isDefault: $0.isDefault
            )
        }
        if !inputs.contains(where: { $0.id == defaultInput.deviceId }) {
            inputs.insert(
                CallAudioDevice(id: defaultInput.deviceId, name: "System Default", isDefault: true),
                at: 0
            )
        }

        let defaultOutput = AudioManager.shared.defaultOutputDevice
        var outputs = AudioManager.shared.outputDevices.map {
            CallAudioDevice(
                id: $0.deviceId,
                name: $0.isDefault ? "System Default" : $0.name,
                isDefault: $0.isDefault
            )
        }
        if !outputs.contains(where: { $0.id == defaultOutput.deviceId }) {
            outputs.insert(
                CallAudioDevice(id: defaultOutput.deviceId, name: "System Default", isDefault: true),
                at: 0
            )
        }

        let currentInputId = AudioManager.shared.inputDevice.deviceId
        let currentOutputId = AudioManager.shared.outputDevice.deviceId

        let discoveredCameras = discoverVideoInputDevicesSync()
        let defaultCameraId = AVCaptureDevice.default(for: .video)?.uniqueID
        let videoInputs = discoveredCameras.map {
            CallVideoDevice(
                id: $0.uniqueID,
                name: $0.localizedName,
                isDefault: $0.uniqueID == defaultCameraId
            )
        }

        return CachedCallMediaDevices(
            audioInputs: inputs,
            audioOutputs: outputs,
            defaultAudioInputId: defaultInput.deviceId,
            defaultAudioOutputId: defaultOutput.deviceId,
            selectedAudioInputId: currentInputId,
            selectedAudioOutputId: currentOutputId,
            videoInputs: videoInputs,
            defaultVideoInputId: defaultCameraId
        )
    }

    private nonisolated static func resolveSelectedVideoInputDeviceOffMainThread(
        preferredId: String?
    ) async -> AVCaptureDevice? {
        await withCheckedContinuation { continuation in
            deviceQueue.async {
                let devices = discoverVideoInputDevicesSync()
                let resolved: AVCaptureDevice?
                if let preferredId,
                   let matched = devices.first(where: { $0.uniqueID == preferredId })
                {
                    resolved = matched
                } else {
                    resolved = AVCaptureDevice.default(for: .video) ?? devices.first
                }
                continuation.resume(returning: resolved)
            }
        }
    }

    private nonisolated static func findVideoInputDeviceOffMainThread(
        uniqueID: String
    ) async -> AVCaptureDevice? {
        await withCheckedContinuation { continuation in
            deviceQueue.async {
                let devices = discoverVideoInputDevicesSync()
                continuation.resume(returning: devices.first(where: { $0.uniqueID == uniqueID }))
            }
        }
    }

    private func applyRefreshedDevices(_ fresh: CachedCallMediaDevices) {
        var merged = fresh
        if let pendingInput = deviceSwitchCoordinator.pendingAudioInputId {
            merged.selectedAudioInputId = pendingInput
        } else if followSystemDefaultAudioInput, let def = fresh.defaultAudioInputId {
            merged.selectedAudioInputId = def
        }
        if let pendingOutput = deviceSwitchCoordinator.pendingAudioOutputId {
            merged.selectedAudioOutputId = pendingOutput
        } else if followSystemDefaultAudioOutput, let def = fresh.defaultAudioOutputId {
            merged.selectedAudioOutputId = def
        }
        cachedDevices = merged
    }

    private func restorePersistedAudioDevicesAndRefresh(
        savedInputId: String?,
        savedOutputId: String?
    ) async {
        let initialInputGen = deviceSwitchCoordinator.audioInputGeneration
        let initialOutputGen = deviceSwitchCoordinator.audioOutputGeneration
        let result = await Self.onDeviceQueue { () -> (devices: CachedCallMediaDevices, followIn: Bool, followOut: Bool) in
            let followIn: Bool
            if let savedInputId,
               let savedInput = AudioManager.shared.inputDevices.first(where: { $0.deviceId == savedInputId })
            {
                AudioManager.shared.inputDevice = savedInput
                followIn = savedInput.isDefault
            } else {
                AudioManager.shared.inputDevice = AudioManager.shared.defaultInputDevice
                followIn = true
            }

            let followOut: Bool
            if let savedOutputId,
               let savedOutput = AudioManager.shared.outputDevices.first(where: { $0.deviceId == savedOutputId })
            {
                AudioManager.shared.outputDevice = savedOutput
                followOut = savedOutput.isDefault
            } else {
                AudioManager.shared.outputDevice = AudioManager.shared.defaultOutputDevice
                followOut = true
            }

            return (Self.snapshotDevicesSync(), followIn, followOut)
        }

        if deviceSwitchCoordinator.audioInputGeneration == initialInputGen {
            followSystemDefaultAudioInput = result.followIn
        }
        if deviceSwitchCoordinator.audioOutputGeneration == initialOutputGen {
            followSystemDefaultAudioOutput = result.followOut
        }
        applyRefreshedDevices(result.devices)
        emitSnapshot()
    }

    private func refreshCachedDevicesOffMainThread() async {
        deviceRefreshGeneration &+= 1
        let myGen = deviceRefreshGeneration
        let fresh = await Self.onDeviceQueue {
            Self.snapshotDevicesSync()
        }
        guard deviceRefreshGeneration == myGen else { return }
        applyRefreshedDevices(fresh)
        emitSnapshot()
    }

    private func handleAudioDevicesDidUpdate() async {
        let followIn = followSystemDefaultAudioInput
        let followOut = followSystemDefaultAudioOutput
        let inGen = deviceSwitchCoordinator.audioInputGeneration
        let outGen = deviceSwitchCoordinator.audioOutputGeneration

        let result = await Self.onDeviceQueue { () -> (devices: CachedCallMediaDevices, followIn: Bool, followOut: Bool) in
            let defaultInput = AudioManager.shared.defaultInputDevice
            let inputResult = Self.reconcileAudioSelection(
                currentId: AudioManager.shared.inputDevice.deviceId,
                availableIds: AudioManager.shared.inputDevices.map(\.deviceId),
                defaultId: defaultInput.deviceId,
                followDefault: followIn
            )
            if inputResult.followDefault {
                // Re-assert default device so WebRTC re-binds to the new macOS default input immediately.
                AudioManager.shared.inputDevice = defaultInput
            }

            let defaultOutput = AudioManager.shared.defaultOutputDevice
            let outputResult = Self.reconcileAudioSelection(
                currentId: AudioManager.shared.outputDevice.deviceId,
                availableIds: AudioManager.shared.outputDevices.map(\.deviceId),
                defaultId: defaultOutput.deviceId,
                followDefault: followOut
            )
            if outputResult.followDefault {
                // Re-assert default device so WebRTC re-binds to the new macOS default output immediately.
                AudioManager.shared.outputDevice = defaultOutput
            }

            return (Self.snapshotDevicesSync(), inputResult.followDefault, outputResult.followDefault)
        }

        if deviceSwitchCoordinator.audioInputGeneration == inGen {
            followSystemDefaultAudioInput = result.followIn
        }
        if deviceSwitchCoordinator.audioOutputGeneration == outGen {
            followSystemDefaultAudioOutput = result.followOut
        }
        applyRefreshedDevices(result.devices)
        emitSnapshot()
    }
    #endif

    public func selectVideoInput(deviceId: String) async throws {
        #if os(macOS)
        let prevVideoId = selectedVideoInputId
        // Optimistic instant UI feedback on frame 1 (menu dismisses & checkmark updates immediately).
        selectedVideoInputId = deviceId
        let reqGen = deviceSwitchCoordinator.beginVideoInputSwitch()
        emitSnapshot()

        guard let device = await Self.findVideoInputDeviceOffMainThread(uniqueID: deviceId) else {
            if deviceSwitchCoordinator.finishVideoInputSwitch(reqGen) {
                selectedVideoInputId = prevVideoId
                await refreshCachedDevicesOffMainThread()
            }
            return
        }
        guard deviceSwitchCoordinator.isLatestVideoInputSwitch(reqGen) else { return }
        UserDefaults.standard.set(device.uniqueID, forKey: Self.persistedVideoInputDefaultsKey)

        if let room, isRoomConnected {
            for pub in room.localParticipant.localVideoTracks where pub.source == .camera {
                if let videoTrack = pub.track as? LocalVideoTrack,
                   let cameraCapturer = videoTrack.capturer as? CameraCapturer
                {
                    let currentOptions = cameraCapturer.options
                    let newOptions = CameraCaptureOptions(
                        deviceType: device.deviceType,
                        device: device,
                        position: device.position,
                        preferredFormat: currentOptions.preferredFormat,
                        dimensions: currentOptions.dimensions,
                        fps: currentOptions.fps
                    )
                    try await cameraCapturer.set(options: newOptions)
                    break
                }
            }
        }
        guard deviceSwitchCoordinator.finishVideoInputSwitch(reqGen) else { return }
        await refreshCachedDevicesOffMainThread()
        #endif
    }

    private func emitSnapshot() {
        let participants = buildParticipantStates()
        #if os(macOS)
        // O(1) main-actor snapshot: ZERO synchronous CoreAudio / CoreMediaIO / AVCaptureDevice calls!
        let inputs = cachedDevices.audioInputs
        let outputs = cachedDevices.audioOutputs
        let selectedInput = followSystemDefaultAudioInput
            ? (cachedDevices.defaultAudioInputId ?? cachedDevices.selectedAudioInputId)
            : cachedDevices.selectedAudioInputId
        let selectedOutput = followSystemDefaultAudioOutput
            ? (cachedDevices.defaultAudioOutputId ?? cachedDevices.selectedAudioOutputId)
            : cachedDevices.selectedAudioOutputId
        let videoInputs = cachedDevices.videoInputs
        let activeCapturerDeviceId: String? = room?.localParticipant.localVideoTracks
            .first(where: { $0.source == .camera && !$0.isMuted })
            .flatMap { ($0.track as? LocalVideoTrack)?.capturer as? CameraCapturer }?
            .options.device?.uniqueID
        let selectedVideoId: String?
        if let saved = selectedVideoInputId,
           (videoInputs.isEmpty || videoInputs.contains(where: { $0.id == saved }))
        {
            selectedVideoId = saved
        } else if let active = activeCapturerDeviceId, videoInputs.contains(where: { $0.id == active }) {
            selectedVideoId = active
        } else {
            selectedVideoId = cachedDevices.defaultVideoInputId ?? videoInputs.first?.id
        }
        #else
        let inputs: [CallAudioDevice] = []
        let outputs: [CallAudioDevice] = []
        let selectedInput: String? = nil
        let selectedOutput: String? = nil
        let videoInputs: [CallVideoDevice] = []
        let selectedVideoId: String? = nil
        #endif

        let micPerm = Self.mediaPermissionStatus(for: .audio)
        let camPerm = Self.mediaPermissionStatus(for: .video)

        let snapshot = CallTransportSnapshot(
            connectionState: connectionState,
            participants: participants,
            isMicEnabled: isMicEnabled,
            isCameraEnabled: isCameraEnabled,
            activeScreenShareSource: activeScreenShareSource ?? pendingStopScreenSharePublications.last?.source,
            audioInputDevices: inputs,
            audioOutputDevices: outputs,
            selectedAudioInputId: selectedInput,
            selectedAudioOutputId: selectedOutput,
            videoInputDevices: videoInputs,
            selectedVideoInputId: selectedVideoId,
            micPermissionStatus: micPerm,
            cameraPermissionStatus: camPerm
        )
        onSnapshotChanged?(snapshot)
    }

    /// Resolves a LiveKit remote participant's raw display name, falling back to `fallbackIdentity`
    /// when LiveKit supplies `nil` or an empty/whitespace string (common when JWTs omit `name`).
    public static func resolveRemoteRawName(name: String?, fallbackIdentity: String) -> String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed! : fallbackIdentity
    }

    private func buildParticipantStates() -> [CallParticipantState] {
        guard let room else { return [] }
        var result: [CallParticipantState] = []

        let local = room.localParticipant
        let localCameraTrack = local.videoTracks
            .first(where: { $0.source == .camera && !$0.isMuted })?
            .track as? (any VideoTrack)
        let localScreenTrack = local.videoTracks
            .first(where: { $0.source == .screenShareVideo && !$0.isMuted })?
            .track as? (any VideoTrack)
        let localId = local.identity?.stringValue ?? "local"
        result.append(
            CallParticipantState(
                id: localId,
                name: local.name ?? "You",
                isLocal: true,
                isSpeaking: local.isSpeaking,
                isMuted: !isMicEnabled,
                hasCamera: localCameraTrack != nil,
                hasScreenShare: localScreenTrack != nil || activeScreenShareSource != nil,
                cameraVideoTrack: localCameraTrack,
                screenShareVideoTrack: localScreenTrack
            )
        )

        let remotes = room.remoteParticipants.values.sorted {
            ($0.name ?? $0.identity?.stringValue ?? "") < ($1.name ?? $1.identity?.stringValue ?? "")
        }
        for remote in remotes {
            let cameraTrack = remote.videoTracks
                .first(where: { $0.source == .camera && !$0.isMuted })?
                .track as? (any VideoTrack)
            let screenTrack = remote.videoTracks
                .first(where: { $0.source == .screenShareVideo && !$0.isMuted })?
                .track as? (any VideoTrack)
            let micMuted = remote.audioTracks
                .first(where: { $0.source == .microphone })?
                .isMuted ?? true
            let remoteId = remote.identity?.stringValue ?? remote.sid?.stringValue ?? UUID().uuidString
            let resolvedRawName = Self.resolveRemoteRawName(name: remote.name, fallbackIdentity: remoteId)
            result.append(
                CallParticipantState(
                    id: remoteId,
                    name: resolvedRawName,
                    isLocal: false,
                    isSpeaking: remote.isSpeaking,
                    isMuted: micMuted,
                    hasCamera: cameraTrack != nil,
                    hasScreenShare: screenTrack != nil,
                    cameraVideoTrack: cameraTrack,
                    screenShareVideoTrack: screenTrack
                )
            )
        }
        return result
    }
}

extension LiveKitCallTransport: RoomDelegate {
    nonisolated public func room(_ room: Room, didUpdateConnectionState connectionState: ConnectionState, from oldConnectionState: ConnectionState) {
        Task { @MainActor [weak self] in
            guard let self, self.room === room else { return }
            let gen = self.transportGeneration
            self.isRoomConnected = (connectionState == .connected)
            switch connectionState {
            case .disconnected:
                self.connectionState = .disconnected
            case .connecting:
                self.connectionState = .connecting
            case .connected:
                self.connectionState = .connected
                // Reconcile BOTH ON and OFF desired mic/camera states after a reconnect.
                if oldConnectionState == .reconnecting {
                    let micPubs = room.localParticipant.localAudioTracks.filter {
                        $0.source == .microphone && self.isEligibleReusablePublication($0)
                    }
                    if self.isMicDesired {
                        let hasUsableUnmutedMic = micPubs.contains { !$0.isMuted }
                        if !hasUsableUnmutedMic {
                            Task { @MainActor [weak self] in
                                guard let self, self.transportGeneration == gen, self.room === room, self.isMicDesired else { return }
                                try? await self.setMicrophone(enabled: true)
                            }
                        }
                    } else if micPubs.contains(where: { !$0.isMuted }) {
                        Task { @MainActor [weak self] in
                            guard let self, self.transportGeneration == gen, self.room === room, !self.isMicDesired else { return }
                            try? await self.setMicrophone(enabled: false)
                        }
                    }
                    let camPubs = room.localParticipant.localVideoTracks.filter {
                        $0.source == .camera && self.isEligibleReusablePublication($0)
                    }
                    if self.isCameraDesired {
                        let hasUsableUnmutedCam = camPubs.contains { !$0.isMuted }
                        if !hasUsableUnmutedCam {
                            Task { @MainActor [weak self] in
                                guard let self, self.transportGeneration == gen, self.room === room, self.isCameraDesired else { return }
                                try? await self.setCamera(enabled: true)
                            }
                        }
                    } else if camPubs.contains(where: { !$0.isMuted }) {
                        Task { @MainActor [weak self] in
                            guard let self, self.transportGeneration == gen, self.room === room, !self.isCameraDesired else { return }
                            try? await self.setCamera(enabled: false)
                        }
                    }
                }
            case .reconnecting, .disconnecting:
                self.connectionState = .reconnecting
            }
            self.emitSnapshot()
        }
    }

    nonisolated public func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        Task { @MainActor [weak self] in
            guard let self, self.room === room else { return }
            self.emitSnapshot()
        }
    }

    nonisolated public func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
        Task { @MainActor [weak self] in
            guard let self, self.room === room else { return }
            self.emitSnapshot()
        }
    }

    nonisolated public func room(_ room: Room, didUpdateSpeakingParticipants speakers: [Participant]) {
        Task { @MainActor [weak self] in
            guard let self, self.room === room else { return }
            self.emitSnapshot()
        }
    }

    nonisolated public func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        Task { @MainActor [weak self] in
            guard let self, self.room === room else { return }
            self.emitSnapshot()
        }
    }

    nonisolated public func room(_ room: Room, participant: RemoteParticipant, didUnsubscribeTrack publication: RemoteTrackPublication) {
        Task { @MainActor [weak self] in
            guard let self, self.room === room else { return }
            self.emitSnapshot()
        }
    }

    nonisolated public func room(_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted isMuted: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.room === room else { return }
            self.emitSnapshot()
        }
    }

    nonisolated public func room(_ room: Room, participant: LocalParticipant, didPublishTrack publication: LocalTrackPublication) {
        Task { @MainActor [weak self] in
            guard let self, self.room === room else { return }
            self.emitSnapshot()
        }
    }

    nonisolated public func room(_ room: Room, participant: LocalParticipant, didUnpublishTrack publication: LocalTrackPublication) {
        Task { @MainActor [weak self] in
            guard let self, self.room === room, participant === room.localParticipant else { return }
            if let activeMic = self.activeMicPublication,
               activeMic === publication || activeMic.sid == publication.sid
            {
                self.activeMicPublication = nil
            }
            if let activeCam = self.activeCameraPublication,
               activeCam === publication || activeCam.sid == publication.sid
            {
                self.activeCameraPublication = nil
            }
            if let activePub = self.activeScreenSharePublication,
               activePub === publication || activePub.sid == publication.sid
            {
                self.activeScreenSharePublication = nil
                self.activeScreenShareSource = nil
            }
            self.pendingStopScreenSharePublications.removeAll { entry in
                entry.publication === publication || entry.publication.sid == publication.sid
            }
            self.micMuteSerializer.notifyStateChanged()
            self.cameraMuteSerializer.notifyStateChanged()
            self.emitSnapshot()
        }
    }
}
