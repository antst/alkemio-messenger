import AlkemioFFI
import LiveKit
import SwiftUI

/// Floating top-right incoming call card (`WP-UI6` single call surface).
///
/// Shown ONLY when a peer rings the current user (`store.incomingCall != nil`).
public struct IncomingCallOverlayCard: View {
    public let ring: IncomingCallRing
    public let store: MessengerStore

    public init(ring: IncomingCallRing, store: MessengerStore) {
        self.ring = ring
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s12) {
            HStack(spacing: ClarityTokens.Space.s12) {
                AvatarView(
                    monogram: UserFacingError.participantInitials(for: ring.callerName),
                    colorIndex: UInt8(abs(ring.callerId.hashValue) % 8),
                    avatarMxc: nil,
                    size: 44,
                    store: store
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        ClarityStrings.callsIncoming.replacingOccurrences(
                            of: "{name}",
                            with: ring.callerName
                        )
                    )
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .lineLimit(1)

                    if ring.roomTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        != ring.callerName.trimmingCharacters(in: .whitespacesAndNewlines)
                    {
                        Text(ring.roomTitle)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)
            }

            HStack(spacing: ClarityTokens.Space.s8) {
                Button {
                    Task { await store.acceptIncomingCall(asVideo: false) }
                } label: {
                    HStack(spacing: 5) {
                        ClarityIconView(.callPhone, size: 13.5, lineWidth: 1.9)
                        Text(ClarityStrings.callsAccept)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    }
                    .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(
                        ClarityTokens.Colors.success,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.callsAccept)

                if ring.isVideo {
                    Button {
                        Task { await store.acceptIncomingCall(asVideo: true) }
                    } label: {
                        HStack(spacing: 5) {
                            ClarityIconView(.callVideo, size: 13.5, lineWidth: 1.9)
                            Text(ClarityStrings.callsAcceptVideo)
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        }
                        .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            ClarityTokens.Colors.accent,
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ClarityStrings.callsAcceptVideo)
                }

                Button(role: .destructive) {
                    Task { await store.declineIncomingCall() }
                } label: {
                    HStack(spacing: 5) {
                        ClarityIconView(.callPhoneOff, size: 13.5, lineWidth: 1.9)
                        Text(ClarityStrings.callsDecline)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    }
                    .foregroundStyle(ClarityTokens.Colors.danger)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(
                        ClarityTokens.Colors.danger.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.callsDecline)
            }
        }
        .padding(ClarityTokens.Space.s16)
        .frame(width: 316)
        .background(
            ClarityTokens.Colors.surfaceOverlay,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
        .shadow(
            color: ClarityTokens.Elevation.e2.color,
            radius: ClarityTokens.Elevation.e2.radius,
            x: ClarityTokens.Elevation.e2.x,
            y: ClarityTokens.Elevation.e2.y
        )
    }
}

public typealias IncomingCallBannerView = IncomingCallOverlayCard

/// Compact minimized call card pinned to the bottom of the chat sidebar when
/// `resolveCallSurface(hasActiveCall:stageExpanded:) == .minimizedCard`.
///
/// Survives room navigation and replaces the old full-width shell `ActiveCallBannerBar`.
public struct MinimizedCallSidebarCard: View {
    public let session: ActiveCallSession
    @Bindable var store: MessengerStore
    private let fixedElapsedSeconds: UInt64?

    public init(
        session: ActiveCallSession,
        store: MessengerStore,
        fixedElapsedSeconds: UInt64? = nil
    ) {
        self.session = session
        self.store = store
        self.fixedElapsedSeconds = fixedElapsedSeconds
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
            HStack(spacing: ClarityTokens.Space.s8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 1) {
                    Text(session.roomTitle)
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)

                    if let fixedElapsedSeconds {
                        Text(statusSubtitle(elapsedSeconds: fixedElapsedSeconds))
                            .font(ClarityTokens.Typography.caption.font.monospacedDigit())
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(1)
                    } else {
                        SwiftUI.TimelineView(.periodic(from: .now, by: 1.0)) { context in
                            let elapsed = UInt64(max(0, context.date.timeIntervalSince(session.startedAt)))
                            Text(statusSubtitle(elapsedSeconds: elapsed))
                                .font(ClarityTokens.Typography.caption.font.monospacedDigit())
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                if store.isCallUndocked {
                    HStack(spacing: 4) {
                        Button {
                            store.focusCallWindow()
                        } label: {
                            Text(ClarityStrings.callsFocusWindow)
                                .font(ClarityTokens.Typography.badge.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    ClarityTokens.Colors.surfaceSelected,
                                    in: Capsule(style: .circular)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(ClarityStrings.callsFocusWindow)
                        .accessibilityLabel(ClarityStrings.callsFocusWindow)

                        Button {
                            store.dockCallWindow()
                        } label: {
                            ClarityIconView(.callDock, size: 12.5, lineWidth: 1.8)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .frame(width: 24, height: 24)
                                .background(
                                    ClarityTokens.Colors.surfaceCanvas,
                                    in: Circle()
                                )
                                .overlay(
                                    Circle()
                                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(ClarityStrings.callsDock)
                        .accessibilityLabel(ClarityStrings.callsDock)
                    }
                } else {
                    Button {
                        store.showCallStage = true
                    } label: {
                        Text(ClarityStrings.callsExpandStage)
                            .font(ClarityTokens.Typography.badge.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                ClarityTokens.Colors.surfaceSelected,
                                in: Capsule(style: .circular)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(ClarityStrings.callsExpandStage)
                    .accessibilityLabel(ClarityStrings.callsExpandStage)
                }
            }

            HStack(spacing: ClarityTokens.Space.s8) {
                Button {
                    Task { await store.toggleCallMic() }
                } label: {
                    HStack(spacing: 5) {
                        ClarityIconView(
                            store.isCallMicEnabled ? .composerMic : .composerMicOff,
                            size: 13.5,
                            lineWidth: 1.8
                        )
                        Text(store.isCallMicEnabled ? ClarityStrings.callsMuteMic : ClarityStrings.callsUnmuteMic)
                            .font(ClarityTokens.Typography.badge.font)
                            .lineLimit(1)
                    }
                    .foregroundStyle(
                        store.isCallMicEnabled
                            ? ClarityTokens.Colors.textPrimary
                            : ClarityTokens.Colors.danger
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        ClarityTokens.Colors.surfaceCanvas,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    store.isCallMicEnabled ? ClarityStrings.callsMuteMic : ClarityStrings.callsUnmuteMic
                )

                Button(role: .destructive) {
                    Task { await store.leaveActiveCall() }
                } label: {
                    HStack(spacing: 5) {
                        ClarityIconView(.callPhoneOff, size: 13.5, lineWidth: 1.8)
                        Text(ClarityStrings.callsLeave)
                            .font(ClarityTokens.Typography.badge.font.weight(.semibold))
                    }
                    .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        ClarityTokens.Colors.danger,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.callsLeave)
            }
        }
        .padding(ClarityTokens.Space.s12)
        .background(
            ClarityTokens.Colors.surfaceRaised,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
        .padding(.horizontal, ClarityTokens.Space.s12)
        .padding(.vertical, ClarityTokens.Space.s8)
    }

    private var statusColor: Color {
        switch store.callConnectionState {
        case .connected: return ClarityTokens.Colors.success
        case .connecting, .reconnecting: return ClarityTokens.Colors.warning
        case .failed: return ClarityTokens.Colors.danger
        case .disconnected: return ClarityTokens.Colors.textTertiary
        }
    }

    private func statusSubtitle(elapsedSeconds: UInt64) -> String {
        let base: String
        switch store.callConnectionState {
        case .connecting:
            base = ClarityStrings.settingsConnectionConnecting
        case .reconnecting, .failed:
            base = ClarityStrings.callsInterrupted
        case .connected:
            base = formatCallElapsedDuration(elapsedSecs: elapsedSeconds)
        case .disconnected:
            base = ClarityStrings.callsLeave
        }
        if store.isCallUndocked {
            return "\(ClarityStrings.callsInSeparateWindow) · \(base)"
        }
        return base
    }
}

/// Full Alkemio Clarity Calls Stage (`WP-UI6`).
///
/// Features:
/// - Full `surfaceStage` dark canvas with top-left room+timer chip and top-right `"Back to chat"` button
/// - `16:9` radius-12 tiles laid out via shared Rust `computeCallGridColumns` (Grid / Speaker / Share focus)
/// - `72 pt` avatar on softly tinted dark surface when camera is off; local name always `"You"` via `normalizeCallParticipantName`
/// - Animated `2 pt` `success` speaking ring with soft glow (honoring `@Environment(\.accessibilityReduceMotion)`)
/// - Single bottom-centre floating `surfaceHud` capsule (`44 pt` circular controls + ONE red `"Leave"` pill)
///   that auto-hides after 3s when video is showing and reveals on hover/focus.
public struct CallStageView: View {
    @Bindable var store: MessengerStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    private enum HudFocusControl: Hashable {
        case mic, camera, screenShare, participants, layout, leave
    }

    @State private var screenShareFillMode: Bool = false
    @State private var showParticipantsPopover: Bool = false
    @State private var isHudVisible: Bool = true
    @State private var isHudHovered: Bool = false
    @State private var hudAutoHideTask: Task<Void, Never>?
    @FocusState private var focusedHudControl: HudFocusControl?

    private var isHudFocused: Bool { focusedHudControl != nil }

    private let fixedElapsedSeconds: UInt64?
    public let isUndocked: Bool
    private let previewRemoteScreenShareImage: Image?

    public init(
        store: MessengerStore,
        isUndocked: Bool = false,
        fixedElapsedSeconds: UInt64? = nil,
        previewRemoteScreenShareImage: Image? = nil
    ) {
        self.store = store
        self.isUndocked = isUndocked
        self.fixedElapsedSeconds = fixedElapsedSeconds
        self.previewRemoteScreenShareImage = previewRemoteScreenShareImage
    }

    private var activeScreenSharePresenter: CallParticipantState? {
        store.callParticipants.first(where: { !$0.isLocal && ($0.screenShareVideoTrack != nil || $0.hasScreenShare) })
            ?? store.callParticipants.first(where: { $0.screenShareVideoTrack != nil || $0.hasScreenShare })
    }

    private var hasActiveScreenShare: Bool {
        activeScreenSharePresenter != nil || store.activeScreenShareSource != nil
    }

    private var isAnyVideoShowing: Bool {
        store.activeScreenShareSource != nil
            || store.callParticipants.contains(where: {
                $0.cameraVideoTrack != nil || $0.screenShareVideoTrack != nil
            })
    }

    private var effectiveLayoutMode: FfiCallLayoutMode {
        if store.callLayoutMode == .shareFocus && !hasActiveScreenShare {
            return .grid
        }
        return store.callLayoutMode
    }

    public var body: some View {
        ZStack {
            ClarityTokens.Colors.surfaceStage
                .ignoresSafeArea()

            // Main participant stage (Grid / Speaker / Share Focus)
            stageContent
                .padding(.top, 64)
                .padding(.bottom, 98)
                .padding(.horizontal, 20)

            // Top overlay bar: left room+timer chip, right "Back to chat"
            VStack {
                topOverlayBar
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                Spacer()
            }

            // Single bottom-centre floating HUD capsule
            VStack {
                Spacer()
                floatingControlHud
                    .padding(.bottom, 22)
                    .opacity(isHudVisible ? 1 : 0)
                    .allowsHitTesting(isHudVisible)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isHudVisible)
            }
        }
        .onContinuousHover { phase in
            if case .active = phase {
                revealHudAndScheduleAutoHide()
            }
        }
        .onTapGesture {
            revealHudAndScheduleAutoHide()
        }
        .onChange(of: voiceOverEnabled) { _, enabled in
            if enabled {
                hudAutoHideTask?.cancel()
                isHudVisible = true
            }
        }
        .onChange(of: focusedHudControl) { _, focused in
            if focused != nil {
                hudAutoHideTask?.cancel()
                isHudVisible = true
            } else {
                revealHudAndScheduleAutoHide()
            }
        }
        .onAppear {
            revealHudAndScheduleAutoHide()
        }
        .onDisappear {
            hudAutoHideTask?.cancel()
            hudAutoHideTask = nil
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Top Overlay Bar (No duplicate header, no second Leave button)

    private var topOverlayBar: some View {
        HStack(spacing: ClarityTokens.Space.s12) {
            HStack(spacing: ClarityTokens.Space.s8) {
                Circle()
                    .fill(connectionDotColor)
                    .frame(width: 8, height: 8)

                Text(store.activeCall?.roomTitle ?? ClarityStrings.appName)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text("·")
                    .foregroundStyle(Color.white.opacity(0.45))

                if let fixedElapsedSeconds {
                    Text(stageStatusText(elapsedSeconds: fixedElapsedSeconds))
                        .font(ClarityTokens.Typography.caption.font.monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.82))
                } else {
                    SwiftUI.TimelineView(.periodic(from: .now, by: 1.0)) { context in
                        let started = store.activeCall?.startedAt ?? context.date
                        let elapsed = UInt64(max(0, context.date.timeIntervalSince(started)))
                        Text(stageStatusText(elapsedSeconds: elapsed))
                            .font(ClarityTokens.Typography.caption.font.monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.82))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
            .overlay(
                Capsule(style: .circular)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )

            Spacer()

            HStack(spacing: ClarityTokens.Space.s8) {
                Button {
                    store.toggleCallChat()
                } label: {
                    HStack(spacing: 6) {
                        ClarityIconView(.callChat, size: 14, lineWidth: 1.8)
                        Text(ClarityStrings.callsChat)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        if store.callRoomUnreadCount > 0 && !store.isCallChatVisible {
                            Text("\(min(store.callRoomUnreadCount, 99))")
                                .font(ClarityTokens.Typography.badge.font.weight(.bold))
                                .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(ClarityTokens.Colors.accent, in: Capsule(style: .circular))
                        }
                    }
                    .foregroundStyle(store.isCallChatVisible ? ClarityTokens.Colors.textOnAccent : .white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        store.isCallChatVisible ? ClarityTokens.Colors.accent : ClarityTokens.Colors.surfaceHud,
                        in: Capsule(style: .circular)
                    )
                    .overlay(
                        Capsule(style: .circular)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help(store.isCallChatVisible ? ClarityStrings.callsHideChat : ClarityStrings.callsShowChat)
                .accessibilityLabel(store.isCallChatVisible ? ClarityStrings.callsHideChat : ClarityStrings.callsShowChat)

                #if os(macOS)
                if isUndocked {
                    Button {
                        store.dockCallWindow()
                    } label: {
                        HStack(spacing: 6) {
                            ClarityIconView(.callDock, size: 14, lineWidth: 1.8)
                            Text(ClarityStrings.callsDock)
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
                        .overlay(
                            Capsule(style: .circular)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(ClarityStrings.callsDock)
                    .accessibilityLabel(ClarityStrings.callsDock)
                } else {
                    Button {
                        store.undockCallWindow()
                    } label: {
                        HStack(spacing: 6) {
                            ClarityIconView(.callUndock, size: 14, lineWidth: 1.8)
                            Text(ClarityStrings.callsUndock)
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
                        .overlay(
                            Capsule(style: .circular)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(ClarityStrings.callsUndock)
                    .accessibilityLabel(ClarityStrings.callsUndock)
                }
                #endif

                if !isUndocked {
                    Button {
                        store.showCallStage = false
                    } label: {
                        HStack(spacing: 6) {
                            ClarityIconView(.actionChevronLeft, size: 14, lineWidth: 1.8)
                            Text(ClarityStrings.callsBackToChat)
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
                        .overlay(
                            Capsule(style: .circular)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(ClarityStrings.callsBackToChat)
                    .accessibilityLabel(ClarityStrings.callsBackToChat)
                }
            }
        }
    }

    private var connectionDotColor: Color {
        switch store.callConnectionState {
        case .connected: return ClarityTokens.Colors.success
        case .connecting, .reconnecting: return ClarityTokens.Colors.warning
        case .failed: return ClarityTokens.Colors.danger
        case .disconnected: return Color.white.opacity(0.4)
        }
    }

    private func stageStatusText(elapsedSeconds: UInt64) -> String {
        switch store.callConnectionState {
        case .connecting:
            return ClarityStrings.settingsConnectionConnecting
        case .reconnecting, .failed:
            return ClarityStrings.callsInterrupted
        case .connected:
            return formatCallElapsedDuration(elapsedSecs: elapsedSeconds)
        case .disconnected:
            return ClarityStrings.settingsConnectionOffline
        }
    }

    // MARK: - Stage Content (Grid / Speaker / Share Focus)

    @ViewBuilder
    private var stageContent: some View {
        if effectiveLayoutMode == .shareFocus,
           let shareFocus = resolveShareFocusView()
        {
            shareFocus
        } else if store.callParticipants.isEmpty {
            VStack(spacing: ClarityTokens.Space.s12) {
                ProgressView()
                    .tint(.white)
                Text(ClarityStrings.settingsConnectionConnecting)
                    .font(ClarityTokens.Typography.bodySmall.font)
                    .foregroundStyle(Color.white.opacity(0.75))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if effectiveLayoutMode == .speaker {
            speakerLayout
        } else {
            gridLayout
        }
    }

    private var gridLayout: some View {
        let includeShareTile = hasActiveScreenShare
        let totalTileCount = max(1, store.callParticipants.count + (includeShareTile ? 1 : 0))
        let colCount = Int(max(1, computeCallGridColumns(participantCount: UInt32(totalTileCount), layoutMode: .grid)))
        let rowCount = max(1, Int(ceil(Double(totalTileCount) / Double(colCount))))
        let spacing: CGFloat = 14

        return GeometryReader { geo in
            let availW = max(120, geo.size.width - 8)
            let availH = max(120, geo.size.height - 8)
            let maxTileW = (availW - spacing * CGFloat(colCount - 1)) / CGFloat(colCount)
            let maxTileH = (availH - spacing * CGFloat(rowCount - 1)) / CGFloat(rowCount)
            let tileW = max(120, min(maxTileW, maxTileH * (16.0 / 9.0)))
            let tileH = tileW * (9.0 / 16.0)
            let columns = Array(
                repeating: GridItem(.fixed(tileW), spacing: spacing),
                count: colCount
            )

            LazyVGrid(columns: columns, spacing: spacing) {
                if includeShareTile {
                    screenShareGridTile
                        .frame(width: tileW, height: tileH)
                }
                ForEach(store.callParticipants) { participant in
                    participantTile(participant, compact: false)
                        .frame(width: tileW, height: tileH)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
        }
    }

    private var screenShareGridTileLabel: String {
        if let presenter = activeScreenSharePresenter {
            if presenter.isLocal {
                return "Your screen"
            }
            let name = normalizeCallParticipantName(rawName: presenter.name, isLocal: false)
            return ClarityStrings.callsScreenShareTile.replacingOccurrences(of: "{name}", with: name)
        }
        return "Your screen"
    }

    private var screenShareGridTile: some View {
        ZStack(alignment: .bottomLeading) {
            if let presenter = activeScreenSharePresenter, let track = presenter.screenShareVideoTrack {
                SwiftUIVideoView(track, layoutMode: .fit, mirrorMode: .off)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
            } else if let previewImage = previewRemoteScreenShareImage {
                previewImage
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            } else {
                Color.white.opacity(0.06)
                    .overlay {
                        VStack(spacing: 8) {
                            ClarityIconView(.callScreenShare, size: 30, lineWidth: 1.6)
                                .foregroundStyle(ClarityTokens.Colors.accent)
                            if let title = store.activeScreenShareSource?.title, !title.isEmpty {
                                Text(title)
                                    .font(ClarityTokens.Typography.caption.font)
                                    .foregroundStyle(Color.white.opacity(0.85))
                                    .lineLimit(1)
                            }
                        }
                        .padding(12)
                    }
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(ClarityTokens.Colors.accent)
                    .frame(width: 7, height: 7)
                Text(screenShareGridTileLabel)
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
            .padding(10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.accent.opacity(0.65), lineWidth: 1.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            store.callLayoutMode = .shareFocus
        }
        .accessibilityLabel(screenShareGridTileLabel)
    }

    private var speakerLayout: some View {
        let featured = store.callParticipants.first(where: { $0.isSpeaking })
            ?? store.callParticipants.first(where: { !$0.isLocal })
            ?? store.callParticipants.first
        let others = store.callParticipants.filter { $0.id != featured?.id }

        return VStack(spacing: 14) {
            if let featured {
                participantTile(featured, compact: false)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if !others.isEmpty {
                participantFilmstrip(others)
            }
        }
    }

    private func resolveShareFocusView() -> AnyView? {
        if let presenter = activeScreenSharePresenter,
           (presenter.screenShareVideoTrack != nil || previewRemoteScreenShareImage != nil)
        {
            let bannerLabel: String
            if presenter.isLocal, let source = store.activeScreenShareSource {
                bannerLabel = ClarityStrings.callsYouAreSharing.replacingOccurrences(of: "{title}", with: source.title)
            } else if presenter.isLocal {
                bannerLabel = "Your screen"
            } else {
                let displayName = normalizeCallParticipantName(rawName: presenter.name, isLocal: false)
                bannerLabel = ClarityStrings.callsScreenShareTile.replacingOccurrences(of: "{name}", with: displayName)
            }
            return AnyView(
                VStack(spacing: 14) {
                    ZStack(alignment: .topLeading) {
                        if let track = presenter.screenShareVideoTrack {
                            SwiftUIVideoView(track, layoutMode: screenShareFillMode ? .fill : .fit, mirrorMode: .off)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color.black)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                                )
                        } else if let previewImage = previewRemoteScreenShareImage {
                            previewImage
                                .resizable()
                                .aspectRatio(contentMode: screenShareFillMode ? .fill : .fit)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color.black)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                                )
                        }

                        shareOverlayHeader(bannerLabel: bannerLabel, showFitToggle: true)
                    }

                    participantFilmstrip(store.callParticipants)
                }
            )
        }

        if let source = store.activeScreenShareSource {
            let bannerLabel = ClarityStrings.callsYouAreSharing.replacingOccurrences(of: "{title}", with: source.title)
            return AnyView(
                VStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .overlay {
                            VStack(spacing: ClarityTokens.Space.s12) {
                                ClarityIconView(.callScreenShare, size: 42, lineWidth: 1.5)
                                    .foregroundStyle(ClarityTokens.Colors.accent)
                                Text(bannerLabel)
                                    .font(ClarityTokens.Typography.title.font)
                                    .foregroundStyle(.white)
                                Button(role: .destructive) {
                                    Task { await store.stopScreenShare() }
                                } label: {
                                    Text(ClarityStrings.callsStopSharing)
                                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                        .foregroundStyle(ClarityTokens.Colors.danger)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(
                                            ClarityTokens.Colors.danger.opacity(0.16),
                                            in: Capsule(style: .circular)
                                        )
                                        .overlay(
                                            Capsule(style: .circular)
                                                .strokeBorder(ClarityTokens.Colors.danger.opacity(0.4), lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(ClarityTokens.Colors.accent.opacity(0.45), lineWidth: 1.5)
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    participantFilmstrip(store.callParticipants)
                }
            )
        }

        return nil
    }

    private func shareOverlayHeader(bannerLabel: String, showFitToggle: Bool) -> some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(ClarityTokens.Colors.accent)
                    .frame(width: 7, height: 7)
                Text(bannerLabel)
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))

            Spacer()

            if showFitToggle {
                Button {
                    screenShareFillMode.toggle()
                } label: {
                    Image(
                        systemName: screenShareFillMode
                            ? "arrow.down.right.and.arrow.up.left"
                            : "arrow.up.left.and.arrow.down.right"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(ClarityTokens.Colors.surfaceHud, in: Circle())
                }
                .buttonStyle(.plain)
                .help(screenShareFillMode ? "Fit screen share" : "Fill screen share")
            }
        }
        .padding(12)
    }

    private func participantFilmstrip(_ participants: [CallParticipantState]) -> some View {
        GeometryReader { geo in
            let totalWidth = CGFloat(participants.count) * 176 + CGFloat(max(0, participants.count - 1)) * 10
            if totalWidth <= geo.size.width {
                HStack(spacing: 10) {
                    ForEach(participants) { participant in
                        participantTile(participant, compact: true)
                            .frame(width: 176, height: 99)
                    }
                }
                .frame(width: geo.size.width, height: 104, alignment: .center)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(participants) { participant in
                            participantTile(participant, compact: true)
                                .frame(width: 176, height: 99)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .frame(height: 104)
            }
        }
        .frame(height: 104)
    }

    // MARK: - Participant Tile (16:9, radius 12, 72 pt avatar, speaking ring)

    private func avatarMonogramAndMxc(for participant: CallParticipantState) -> (monogram: String, mxc: String?, colorIndex: UInt8) {
        if participant.isLocal, let profile = store.myProfile {
            return (
                monogram: participant.avatarMonogram ?? profile.avatarMonogram,
                mxc: participant.avatarMxc ?? profile.avatarMxcUri,
                colorIndex: participant.avatarColorIndex ?? profile.avatarColorIndex
            )
        }
        return (
            monogram: participant.avatarMonogram ?? UserFacingError.participantInitials(for: participant.name),
            mxc: participant.avatarMxc,
            colorIndex: participant.avatarColorIndex ?? ClarityAvatarPalette.colorIndex(for: participant.id)
        )
    }

    private func participantTile(_ participant: CallParticipantState, compact: Bool) -> some View {
        let displayName = normalizeCallParticipantName(
            rawName: participant.name,
            isLocal: participant.isLocal
        )
        let avatarInfo = avatarMonogramAndMxc(for: participant)
        let ringColor = participant.isSpeaking
            ? ClarityTokens.Colors.success
            : Color.white.opacity(0.12)

        return ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.06))

            if let track = participant.cameraVideoTrack {
                SwiftUIVideoView(
                    track,
                    layoutMode: .fill,
                    mirrorMode: Self.cameraMirrorMode(isLocal: participant.isLocal)
                )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ClarityTokens.Colors.accent.opacity(0.10))
                    AvatarView(
                        monogram: avatarInfo.monogram,
                        colorIndex: avatarInfo.colorIndex,
                        avatarMxc: avatarInfo.mxc,
                        size: compact ? 36 : 72,
                        store: store
                    )
                    .padding(.bottom, compact ? 18 : 0)
                }
            }

            // Bottom-left name chip
            HStack(spacing: 5) {
                if participant.isMuted {
                    ClarityIconView(.composerMicOff, size: 11, lineWidth: 2)
                        .foregroundStyle(ClarityTokens.Colors.danger)
                }
                Text(displayName)
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.62), in: Capsule(style: .circular))
            .padding(10)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ringColor, lineWidth: participant.isSpeaking ? 2 : 1)
        )
        .shadow(
            color: participant.isSpeaking ? ClarityTokens.Colors.success.opacity(0.45) : .clear,
            radius: participant.isSpeaking ? 8 : 0
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: participant.isSpeaking)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            participant.isMuted ? "\(displayName), muted" : displayName
        )
    }

    /// Returns the horizontal mirror mode for a participant's camera tile:
    /// - Remote participants are never mirrored.
    /// - On macOS, cameras report `AVCaptureDevice.Position.unspecified`, so `.auto` does not
    ///   mirror; explicitly return `.mirror` for local self-view (matching FaceTime & client-web).
    /// - On iOS/iPadOS, `.auto` mirrors the front camera and keeps the rear camera un-mirrored.
    static func cameraMirrorMode(isLocal: Bool) -> VideoView.MirrorMode {
        guard isLocal else { return .off }
        #if os(macOS)
        return .mirror
        #else
        return .auto
        #endif
    }

    #if os(macOS)
    private static func openPrivacySettings(camera: Bool) {
        let anchor = camera ? "Privacy_Camera" : "Privacy_Microphone"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
    #endif

    // MARK: - Single Floating HUD Capsule (44 pt circular buttons + ONE Leave pill)

    private var floatingControlHud: some View {
        HStack(spacing: 10) {
            // Mic toggle + macOS audio device chevron
            HStack(spacing: 2) {
                hudCircleButton(
                    icon: store.isCallMicEnabled ? .composerMic : .composerMicOff,
                    help: store.isCallMicEnabled ? ClarityStrings.callsMuteMic : ClarityStrings.callsUnmuteMic,
                    isAlert: !store.isCallMicEnabled
                ) {
                    Task { await store.toggleCallMic() }
                }
                .focused($focusedHudControl, equals: .mic)

                #if os(macOS)
                Menu {
                    if store.callMicPermissionStatus == .denied {
                        Button("Microphone access denied — Open System Settings…") {
                            Self.openPrivacySettings(camera: false)
                        }
                        Divider()
                    } else if store.callMicPermissionStatus == .notDetermined {
                        Button("Allow Microphone Access…") {
                            Task { await store.requestCallMediaPermission(for: .audio) }
                        }
                        Divider()
                    }
                    if !store.callAudioInputDevices.isEmpty {
                        Section("Microphone") {
                            ForEach(store.callAudioInputDevices) { device in
                                Toggle(
                                    isOn: Binding(
                                        get: { store.selectedCallAudioInputId == device.id },
                                        set: { isOn in
                                            if isOn {
                                                Task { await store.selectCallAudioInput(device.id) }
                                            }
                                        }
                                    )
                                ) {
                                    Text(device.name)
                                }
                            }
                        }
                    }
                    if !store.callAudioOutputDevices.isEmpty {
                        Section("Speaker") {
                            ForEach(store.callAudioOutputDevices) { device in
                                Toggle(
                                    isOn: Binding(
                                        get: { store.selectedCallAudioOutputId == device.id },
                                        set: { isOn in
                                            if isOn {
                                                Task { await store.selectCallAudioOutput(device.id) }
                                            }
                                        }
                                    )
                                ) {
                                    Text(device.name)
                                }
                            }
                        }
                    }
                    if !store.callVideoInputDevices.isEmpty {
                        Section("Camera") {
                            ForEach(store.callVideoInputDevices) { device in
                                Toggle(
                                    isOn: Binding(
                                        get: { store.selectedCallVideoInputId == device.id },
                                        set: { isOn in
                                            if isOn {
                                                Task { await store.selectCallVideoInput(device.id) }
                                            }
                                        }
                                    )
                                ) {
                                    Text(device.name)
                                }
                            }
                        }
                    }
                    if store.callAudioInputDevices.isEmpty
                        && store.callAudioOutputDevices.isEmpty
                        && store.callVideoInputDevices.isEmpty
                    {
                        Text("Using system audio & video devices")
                    }
                } label: {
                    Color.clear
                        .frame(width: 22, height: 44)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .overlay {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .allowsHitTesting(false)
                }
                .help(ClarityStrings.callsAudioDevices)
                .accessibilityLabel(ClarityStrings.callsAudioDevices)
                #endif
            }

            // Camera toggle + macOS camera device chevron
            HStack(spacing: 2) {
                hudCircleButton(
                    icon: store.isCallCameraEnabled ? .callVideo : .callVideoOff,
                    help: store.isCallCameraEnabled ? ClarityStrings.callsCameraOff : ClarityStrings.callsCameraOn,
                    isActive: store.isCallCameraEnabled
                ) {
                    Task { await store.toggleCallCamera() }
                }
                .focused($focusedHudControl, equals: .camera)

                #if os(macOS)
                Menu {
                    if store.callCameraPermissionStatus == .denied {
                        Button("Camera access denied — Open System Settings…") {
                            Self.openPrivacySettings(camera: true)
                        }
                        Divider()
                    } else if store.callCameraPermissionStatus == .notDetermined {
                        Button("Allow Camera Access…") {
                            Task { await store.requestCallMediaPermission(for: .video) }
                        }
                        Divider()
                    }
                    if !store.callVideoInputDevices.isEmpty {
                        Section("Camera") {
                            ForEach(store.callVideoInputDevices) { device in
                                Toggle(
                                    isOn: Binding(
                                        get: { store.selectedCallVideoInputId == device.id },
                                        set: { isOn in
                                            if isOn {
                                                Task { await store.selectCallVideoInput(device.id) }
                                            }
                                        }
                                    )
                                ) {
                                    Text(device.name)
                                }
                            }
                        }
                    } else {
                        Text("Using system camera")
                    }
                } label: {
                    Color.clear
                        .frame(width: 22, height: 44)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .overlay {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .allowsHitTesting(false)
                }
                .help("Camera")
                .accessibilityLabel("Camera")
                #endif
            }

            // Screen share toggle
            #if os(iOS)
            hudCircleButton(
                icon: store.activeScreenShareSource != nil ? .callScreenShareOff : .callScreenShare,
                help: store.activeScreenShareSource != nil
                    ? ClarityStrings.callsStopBroadcast
                    : ClarityStrings.callsShareScreen,
                isActive: store.activeScreenShareSource != nil
            ) {
                if store.activeScreenShareSource != nil {
                    BroadcastManager.shared.requestStop()
                    Task { await store.stopScreenShare() }
                } else {
                    // Display the system ReplayKit picker; LiveKitCallTransport observes
                    // `BroadcastManager.shared.isBroadcastingPublisher` and publishes ONLY once
                    // the user actually starts the broadcast.
                    BroadcastManager.shared.requestActivation()
                }
            }
            .focused($focusedHudControl, equals: .screenShare)
            #else
            hudCircleButton(
                icon: store.activeScreenShareSource != nil ? .callScreenShareOff : .callScreenShare,
                help: store.activeScreenShareSource != nil
                    ? ClarityStrings.callsStopSharing
                    : ClarityStrings.callsShareScreen,
                isActive: store.activeScreenShareSource != nil
            ) {
                if store.activeScreenShareSource != nil {
                    Task { await store.stopScreenShare() }
                } else {
                    store.showScreenSharePicker = true
                }
            }
            .focused($focusedHudControl, equals: .screenShare)
            #endif

            // Participants popover
            hudCircleButton(
                icon: .peopleUsers,
                help: ClarityStrings.callsParticipants,
                isActive: showParticipantsPopover
            ) {
                showParticipantsPopover.toggle()
            }
            .focused($focusedHudControl, equals: .participants)
            .popover(isPresented: $showParticipantsPopover, arrowEdge: .top) {
                participantsListPopover
            }

            // Layout mode toggle (Grid / Speaker / Share focus)
            Menu {
                Button {
                    store.callLayoutMode = .grid
                } label: {
                    Label(
                        ClarityStrings.callsLayoutGrid,
                        systemImage: store.callLayoutMode == .grid ? "checkmark" : ""
                    )
                }
                Button {
                    store.callLayoutMode = .speaker
                } label: {
                    Label(
                        ClarityStrings.callsLayoutSpeaker,
                        systemImage: store.callLayoutMode == .speaker ? "checkmark" : ""
                    )
                }
                if activeScreenSharePresenter != nil || store.activeScreenShareSource != nil {
                    Button {
                        store.callLayoutMode = .shareFocus
                    } label: {
                        Label(
                            ClarityStrings.callsLayoutShareFocus,
                            systemImage: effectiveLayoutMode == .shareFocus ? "checkmark" : ""
                        )
                    }
                }
            } label: {
                Color.clear
                    .frame(width: 44, height: 44)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 44, height: 44)
            .background(Color.white.opacity(0.12), in: Circle())
            .overlay {
                Image(systemName: layoutMenuIcon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .allowsHitTesting(false)
            }
            .help(layoutMenuLabel)
            .accessibilityLabel(layoutMenuLabel)

            Rectangle()
                .fill(Color.white.opacity(0.16))
                .frame(width: 1, height: 26)
                .padding(.horizontal, 2)

            // ONE red Leave pill
            Button(role: .destructive) {
                Task { await store.leaveActiveCall() }
            } label: {
                HStack(spacing: 6) {
                    ClarityIconView(.callPhoneOff, size: 15, lineWidth: 2)
                    Text(ClarityStrings.callsLeave)
                        .font(ClarityTokens.Typography.bodySmall.font.weight(.semibold))
                }
                .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .background(ClarityTokens.Colors.danger, in: Capsule(style: .circular))
            }
            .buttonStyle(.plain)
            .focused($focusedHudControl, equals: .leave)
            .help(ClarityStrings.callsLeave)
            .accessibilityLabel(ClarityStrings.callsLeave)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
        .overlay(
            Capsule(style: .circular)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(
            color: ClarityTokens.Elevation.e2.color,
            radius: ClarityTokens.Elevation.e2.radius,
            x: ClarityTokens.Elevation.e2.x,
            y: ClarityTokens.Elevation.e2.y
        )
        .onHover { hovering in
            isHudHovered = hovering
            if hovering {
                hudAutoHideTask?.cancel()
                isHudVisible = true
            } else {
                revealHudAndScheduleAutoHide()
            }
        }
    }

    private func hudCircleButton(
        icon: ClarityIcon,
        help: String,
        isActive: Bool = false,
        isAlert: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let fill: Color = isAlert
            ? ClarityTokens.Colors.danger.opacity(0.28)
            : (isActive ? ClarityTokens.Colors.accent : Color.white.opacity(0.12))
        let fg: Color = isAlert
            ? ClarityTokens.Colors.danger
            : (isActive ? ClarityTokens.Colors.textOnAccent : .white)

        return Button(action: action) {
            ClarityIconView(icon, size: 17, lineWidth: 1.85)
                .foregroundStyle(fg)
                .frame(width: 44, height: 44)
                .background(fill, in: Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var layoutMenuIcon: String {
        switch effectiveLayoutMode {
        case .grid: return "square.grid.2x2"
        case .speaker: return "person.crop.rectangle"
        case .shareFocus: return "rectangle.inset.filled.and.person.filled"
        }
    }

    private var layoutMenuLabel: String {
        switch effectiveLayoutMode {
        case .grid: return ClarityStrings.callsLayoutGrid
        case .speaker: return ClarityStrings.callsLayoutSpeaker
        case .shareFocus: return ClarityStrings.callsLayoutShareFocus
        }
    }

    private var participantsListPopover: some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
            Text("\(ClarityStrings.callsParticipants) (\(store.callParticipants.count))")
                .font(ClarityTokens.Typography.rowTitle.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
            Divider()
            ForEach(store.callParticipants) { participant in
                let name = normalizeCallParticipantName(
                    rawName: participant.name,
                    isLocal: participant.isLocal
                )
                let avatarInfo = avatarMonogramAndMxc(for: participant)
                HStack(spacing: ClarityTokens.Space.s8) {
                    AvatarView(
                        monogram: avatarInfo.monogram,
                        colorIndex: avatarInfo.colorIndex,
                        avatarMxc: avatarInfo.mxc,
                        size: 26,
                        store: store
                    )
                    Text(name)
                        .font(ClarityTokens.Typography.bodySmall.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    ClarityIconView(
                        participant.isMuted ? .composerMicOff : .composerMic,
                        size: 13,
                        lineWidth: 1.75
                    )
                    .foregroundStyle(
                        participant.isMuted
                            ? ClarityTokens.Colors.danger
                            : ClarityTokens.Colors.textSecondary
                    )
                }
            }
        }
        .padding(ClarityTokens.Space.s12)
        .frame(width: 240)
    }

    private func revealHudAndScheduleAutoHide() {
        isHudVisible = true
        hudAutoHideTask?.cancel()
        guard isAnyVideoShowing,
              !isHudHovered,
              !isHudFocused,
              !voiceOverEnabled,
              !showParticipantsPopover
        else { return }
        hudAutoHideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            if isAnyVideoShowing && !isHudHovered && !isHudFocused && !voiceOverEnabled && !showParticipantsPopover {
                isHudVisible = false
            }
        }
    }
}
