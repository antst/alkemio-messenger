import Foundation
#if os(iOS)
import AVFoundation
import CallKit
#endif

/// Cross-platform CallKit / VoIP audio-session abstraction (`WP-M4a`).
///
/// Production iOS uses `IOSCallKitCoordinator` (`CXProvider` + `CXCallController` + `AVAudioSession`),
/// ready to receive PushKit VoIP pushes as soon as `alkem-io/server-go#265` lands.
@MainActor
public protocol CallKitCoordinating: AnyObject {
    func reportIncomingCall(uuid: UUID, handle: String, hasVideo: Bool)
    func reportOutgoingCallStarted(uuid: UUID, handle: String, hasVideo: Bool)
    func reportCallEnded(uuid: UUID)
}

#if os(iOS)
@MainActor
public final class IOSCallKitCoordinator: NSObject, CallKitCoordinating {
    public static let shared = IOSCallKitCoordinator()

    private var provider: CXProvider?
    private let callController = CXCallController()
    private var activeCallHasVideoByUUID: [UUID: Bool] = [:]
    public private(set) var isSpeakerOutputEnabled: Bool = false

    private var onAnswer: ((UUID, Bool) -> Void)?
    private var onEnd: ((UUID) -> Void)?
    private var onMuteChanged: ((UUID, Bool) -> Void)?

    public func configure(
        onAnswer: @escaping (UUID, Bool) -> Void,
        onEnd: @escaping (UUID) -> Void,
        onMuteChanged: @escaping (UUID, Bool) -> Void
    ) {
        self.onAnswer = onAnswer
        self.onEnd = onEnd
        self.onMuteChanged = onMuteChanged
        guard provider == nil else { return }

        let config = CXProviderConfiguration()
        config.supportsVideo = true
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.generic]
        let cxProvider = CXProvider(configuration: config)
        cxProvider.setDelegate(self, queue: .main)
        self.provider = cxProvider
    }

    public func reportIncomingCall(uuid: UUID, handle: String, hasVideo: Bool) {
        activeCallHasVideoByUUID[uuid] = hasVideo
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: handle)
        update.localizedCallerName = handle
        update.hasVideo = hasVideo
        provider?.reportNewIncomingCall(with: uuid, update: update) { _ in }
    }

    public func reportOutgoingCallStarted(uuid: UUID, handle: String, hasVideo: Bool) {
        activeCallHasVideoByUUID[uuid] = hasVideo
        let handleObj = CXHandle(type: .generic, value: handle)
        let action = CXStartCallAction(call: uuid, handle: handleObj)
        action.isVideo = hasVideo
        let transaction = CXTransaction(action: action)
        callController.request(transaction) { _ in }
    }

    public func reportCallEnded(uuid: UUID) {
        activeCallHasVideoByUUID.removeValue(forKey: uuid)
        provider?.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
    }

    public func configureAudioSessionForCall(isVideo: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            let options: AVAudioSession.CategoryOptions = isVideo
                ? [.allowBluetooth, .defaultToSpeaker]
                : [.allowBluetooth]
            try session.setCategory(
                .playAndRecord,
                mode: isVideo ? .videoChat : .voiceChat,
                options: options
            )
            try session.setActive(true)
            isSpeakerOutputEnabled = isVideo
        } catch {
            NSLog("AlkemioIOS: AVAudioSession activation failed: %@", error.localizedDescription)
        }
    }

    public func setSpeakerOutputEnabled(_ enabled: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.overrideOutputAudioPort(enabled ? .speaker : .none)
            isSpeakerOutputEnabled = enabled
        } catch {
            NSLog("AlkemioIOS: Speaker route toggle failed: %@", error.localizedDescription)
        }
    }
}

extension IOSCallKitCoordinator: CXProviderDelegate {
    nonisolated public func providerDidReset(_ provider: CXProvider) {
        Task { @MainActor in
            let uuids = Array(self.activeCallHasVideoByUUID.keys)
            self.activeCallHasVideoByUUID.removeAll()
            for uuid in uuids {
                self.onEnd?(uuid)
            }
        }
    }

    nonisolated public func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        Task { @MainActor in
            let isVideo = action.isVideo || (self.activeCallHasVideoByUUID[action.callUUID] ?? false)
            self.configureAudioSessionForCall(isVideo: isVideo)
            action.fulfill()
        }
    }

    nonisolated public func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task { @MainActor in
            let isVideo = self.activeCallHasVideoByUUID[action.callUUID] ?? false
            self.configureAudioSessionForCall(isVideo: isVideo)
            self.onAnswer?(action.callUUID, isVideo)
            action.fulfill()
        }
    }

    nonisolated public func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        Task { @MainActor in
            self.activeCallHasVideoByUUID.removeValue(forKey: action.callUUID)
            self.onEnd?(action.callUUID)
            action.fulfill()
        }
    }

    nonisolated public func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        Task { @MainActor in
            self.onMuteChanged?(action.callUUID, action.isMuted)
            action.fulfill()
        }
    }

    nonisolated public func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        Task { @MainActor in
            NSLog("AlkemioIOS: CallKit activated audio session.")
        }
    }
}
#endif
