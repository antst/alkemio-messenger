import AlkemioFFI
import LiveKit
import SwiftUI

/// Top workspace banner shown when a peer rings the current user (`FfiCoreEvent.incomingCall`).
public struct IncomingCallBannerView: View {
    public let ring: IncomingCallRing
    public let store: MessengerStore

    public init(ring: IncomingCallRing, store: MessengerStore) {
        self.ring = ring
        self.store = store
    }

    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: ring.isVideo ? "video.fill" : "phone.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Color.green, in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(ring.callerName)
                        .font(.subheadline.weight(.semibold))
                    Text(ring.isVideo ? "Video Call" : "Audio Call")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor, in: Capsule())
                }
                Text("Incoming call in \(ring.roomTitle)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                Task { await store.acceptIncomingCall(asVideo: false) }
            } label: {
                Label("Accept Audio", systemImage: "phone.fill")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .controlSize(.small)

            if ring.isVideo {
                Button {
                    Task { await store.acceptIncomingCall(asVideo: true) }
                } label: {
                    Label("Accept Video", systemImage: "video.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.accentColor)
                .controlSize(.small)
            }

            Button(role: .destructive) {
                Task { await store.declineIncomingCall() }
            } label: {
                Label("Decline", systemImage: "phone.down.fill")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.green.opacity(0.14))
    }
}

/// Persistent compact bar shown at the top of the workspace while in a call when the Call Stage
/// is minimized so the user can navigate other chats and jump right back in.
public struct ActiveCallBannerBar: View {
    public let session: ActiveCallSession
    public let store: MessengerStore

    public init(session: ActiveCallSession, store: MessengerStore) {
        self.session = session
        self.store = store
    }

    public var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)

            Text(statusText)
                .font(.caption.weight(.semibold))

            if let share = store.activeScreenShareSource {
                Label("Sharing \(share.title)", systemImage: "rectangle.inset.filled.and.person.filled")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                Task { await store.toggleCallMic() }
            } label: {
                Image(systemName: store.isCallMicEnabled ? "mic.fill" : "mic.slash.fill")
                    .font(.caption)
                    .foregroundStyle(store.isCallMicEnabled ? Color.primary : Color.red)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(store.isCallMicEnabled ? "Mute microphone" : "Unmute microphone")

            Button(store.showCallStage ? "Minimize" : "Show Call") {
                store.showCallStage.toggle()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button(role: .destructive) {
                Task { await store.leaveActiveCall() }
            } label: {
                Label("Leave", systemImage: "phone.down.fill")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.12))
    }

    private var statusColor: Color {
        switch store.callConnectionState {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .failed: return .red
        case .disconnected: return .secondary
        }
    }

    private var statusText: String {
        switch store.callConnectionState {
        case .connecting:
            return "Connecting to \(session.roomTitle)…"
        case .reconnecting:
            return "Reconnecting to \(session.roomTitle)…"
        case .connected:
            let count = max(1, store.callParticipants.count)
            return "In call · \(session.roomTitle) (\(count))"
        case .failed(let msg):
            return "Call error · \(msg)"
        case .disconnected:
            return "Call ended"
        }
    }
}

/// Full LiveKit Call Stage with participant video grid, remote screen-share focus stage,
/// Teams-style active screen-share bar, macOS audio device switcher, and call controls.
public struct CallStageView: View {
    @Bindable var store: MessengerStore
    @State private var screenShareFillMode: Bool = false

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 0) {
            stageHeader
            Divider()

            if let shareSource = store.activeScreenShareSource {
                localSharingStatusBar(source: shareSource)
                Divider()
            }

            stageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.92))

            Divider()
            controlDock
        }
    }

    private var stageHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "video.fill")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(store.activeCall?.roomTitle ?? "Call")
                    .font(.headline)
                Text(connectionSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                store.showCallStage = false
            } label: {
                Label("Back to Chat", systemImage: "bubble.left.and.bubble.right")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var connectionSubtitle: String {
        switch store.callConnectionState {
        case .connecting: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .connected:
            let n = max(1, store.callParticipants.count)
            return n == 1 ? "1 participant" : "\(n) participants"
        case .failed(let msg): return "Failed: \(msg)"
        case .disconnected: return "Disconnected"
        }
    }

    private func localSharingStatusBar(source: ScreenShareSourceDescriptor) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.inset.filled.and.person.filled")
                .foregroundStyle(.orange)
            Text("You are sharing: \(source.title)")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Spacer()
            Button("Switch Source…") {
                store.showScreenSharePicker = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("Stop Sharing", role: .destructive) {
                Task { await store.stopScreenShare() }
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.14))
    }

    private var activeScreenSharePresenter: CallParticipantState? {
        // Prefer remote participant's screen share; fall back to local screen share preview.
        store.callParticipants.first(where: { !$0.isLocal && $0.screenShareVideoTrack != nil })
            ?? store.callParticipants.first(where: { $0.screenShareVideoTrack != nil })
    }

    @ViewBuilder
    private var stageContent: some View {
        if let presenter = activeScreenSharePresenter, let track = presenter.screenShareVideoTrack {
            VStack(spacing: 10) {
                ZStack(alignment: .topTrailing) {
                    SwiftUIVideoView(track, layoutMode: screenShareFillMode ? .fill : .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    HStack(spacing: 8) {
                        Text("\(presenter.name) is sharing")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.65), in: Capsule())

                        Button {
                            screenShareFillMode.toggle()
                        } label: {
                            Image(systemName: screenShareFillMode
                                  ? "arrow.down.right.and.arrow.up.left"
                                  : "arrow.up.left.and.arrow.down.right")
                                .font(.caption)
                                .foregroundStyle(.white)
                                .padding(6)
                                .background(Color.black.opacity(0.65), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help(screenShareFillMode ? "Fit screen share" : "Fill screen share")
                    }
                    .padding(10)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(store.callParticipants) { participant in
                            participantTile(participant, compact: true)
                                .frame(width: 170, height: 106)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .frame(height: 112)
            }
            .padding(14)
        } else if store.callParticipants.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                    .tint(.white)
                Text("Waiting for participants…")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
            }
        } else {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 240, maximum: 420), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(store.callParticipants) { participant in
                        participantTile(participant, compact: false)
                            .frame(minHeight: 190)
                    }
                }
                .padding(16)
            }
        }
    }

    private func participantTile(_ participant: CallParticipantState, compact: Bool) -> some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.08))

            if let track = participant.cameraVideoTrack {
                SwiftUIVideoView(track, layoutMode: .fill)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                VStack(spacing: 8) {
                    Circle()
                        .fill(Color.accentColor.opacity(0.32))
                        .frame(width: compact ? 42 : 64, height: compact ? 42 : 64)
                        .overlay {
                            Text(UserFacingError.participantInitials(for: participant.name))
                                .font(.system(size: compact ? 15 : 22, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                        }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack(spacing: 6) {
                if participant.isMuted {
                    Image(systemName: "mic.slash.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
                Text(UserFacingError.callParticipantLabel(name: participant.name, isLocal: participant.isLocal))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.60), in: Capsule())
            .padding(8)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    participant.isSpeaking ? Color.green : Color.white.opacity(0.12),
                    lineWidth: participant.isSpeaking ? 2.5 : 1
                )
        )
    }

    private var controlDock: some View {
        HStack(spacing: 14) {
            Spacer()

            Button {
                Task { await store.toggleCallMic() }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: store.isCallMicEnabled ? "mic.fill" : "mic.slash.fill")
                        .font(.title3)
                        .foregroundStyle(store.isCallMicEnabled ? Color.primary : Color.red)
                    Text(store.isCallMicEnabled ? "Mute" : "Unmute")
                        .font(.caption2)
                }
                .frame(width: 64, height: 46)
            }
            .buttonStyle(.bordered)

            Button {
                Task { await store.toggleCallCamera() }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: store.isCallCameraEnabled ? "video.fill" : "video.slash.fill")
                        .font(.title3)
                        .foregroundStyle(store.isCallCameraEnabled ? Color.accentColor : Color.secondary)
                    Text(store.isCallCameraEnabled ? "Camera On" : "Camera Off")
                        .font(.caption2)
                }
                .frame(width: 72, height: 46)
            }
            .buttonStyle(.bordered)

            Button {
                store.showScreenSharePicker = true
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "rectangle.inset.filled.and.person.filled")
                        .font(.title3)
                        .foregroundStyle(store.activeScreenShareSource != nil ? Color.orange : Color.primary)
                    Text(store.activeScreenShareSource != nil ? "Switch Share" : "Share Screen")
                        .font(.caption2)
                }
                .frame(width: 82, height: 46)
            }
            .buttonStyle(.bordered)

            #if os(macOS)
            if !store.callAudioInputDevices.isEmpty || !store.callAudioOutputDevices.isEmpty {
                Menu {
                    if !store.callAudioInputDevices.isEmpty {
                        Section("Microphone") {
                            ForEach(store.callAudioInputDevices) { device in
                                Button {
                                    Task { await store.selectCallAudioInput(device.id) }
                                } label: {
                                    if device.id == store.selectedCallAudioInputId {
                                        Label(device.name, systemImage: "checkmark")
                                    } else {
                                        Text(device.name)
                                    }
                                }
                            }
                        }
                    }
                    if !store.callAudioOutputDevices.isEmpty {
                        Section("Speaker") {
                            ForEach(store.callAudioOutputDevices) { device in
                                Button {
                                    Task { await store.selectCallAudioOutput(device.id) }
                                } label: {
                                    if device.id == store.selectedCallAudioOutputId {
                                        Label(device.name, systemImage: "checkmark")
                                    } else {
                                        Text(device.name)
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.title3)
                        Text("Audio")
                            .font(.caption2)
                    }
                    .frame(width: 60, height: 46)
                }
                .menuStyle(.borderedButton)
            }
            #endif

            Button(role: .destructive) {
                Task { await store.leaveActiveCall() }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "phone.down.fill")
                        .font(.title3)
                    Text("Leave")
                        .font(.caption2.weight(.semibold))
                }
                .frame(width: 68, height: 46)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)

            Spacer()
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .background(.bar)
    }
}
