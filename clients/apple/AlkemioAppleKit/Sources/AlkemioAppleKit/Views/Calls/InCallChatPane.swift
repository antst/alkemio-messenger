import AlkemioFFI
import SwiftUI

/// Dedicated In-Call Chat pane bound strictly to `store.activeCall?.roomId`
/// (`store.callRoomTimelineItems` & `store.callRoomDraftText`), completely independent of
/// `store.selectedRoomId` so browsing another chat in the main window never hijacks the call chat.
public struct InCallChatPane: View {
    @Bindable var store: MessengerStore
    private let showCloseButton: Bool

    public init(store: MessengerStore, showCloseButton: Bool = true) {
        self.store = store
        self.showCloseButton = showCloseButton
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            messageList

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            composer
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        .onAppear {
            if let callRoomId = store.activeCall?.roomId {
                store.callRoomUnreadCount = 0
                store.refreshCallRoomTimeline(for: callRoomId)
            }
        }
    }

    private var header: some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            ClarityIconView(.callChat, size: 15, lineWidth: 1.8)
                .foregroundStyle(ClarityTokens.Colors.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(ClarityStrings.callsChat)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                if let title = store.activeCall?.roomTitle, !title.isEmpty {
                    Text(title)
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if showCloseButton {
                Button {
                    store.toggleCallChat()
                } label: {
                    ClarityIconView(.actionClose, size: 13, lineWidth: 2)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(ClarityStrings.callsHideChat)
                .accessibilityLabel(ClarityStrings.callsHideChat)
            }
        }
        .padding(.horizontal, ClarityTokens.Space.s12)
        .padding(.vertical, 10)
        .background(ClarityTokens.Colors.surfaceSidebar)
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if store.callRoomTimelineItems.isEmpty {
                        Text("No messages yet")
                            .font(ClarityTokens.Typography.secondary.font)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 36)
                    } else {
                        ForEach(store.callRoomTimelineItems, id: \.id) { item in
                            callMessageRow(item)
                                .id(item.id)
                        }
                    }
                }
                .padding(.horizontal, ClarityTokens.Space.s12)
                .padding(.vertical, ClarityTokens.Space.s12)
            }
            .onAppear {
                if let lastId = store.callRoomTimelineItems.last?.id {
                    proxy.scrollTo(lastId, anchor: .bottom)
                }
            }
            .onChange(of: store.callRoomTimelineItems.last?.id) { _, lastId in
                guard let lastId else { return }
                withAnimation(.easeOut(duration: 0.16)) {
                    proxy.scrollTo(lastId, anchor: .bottom)
                }
            }
        }
    }

    private func callMessageRow(_ item: FfiTimelineItem) -> some View {
        let isOwn = store.myActorId != nil && item.senderId == store.myActorId
        return HStack(alignment: .top, spacing: 8) {
            AvatarView(
                monogram: item.senderAvatarMonogram,
                colorIndex: item.senderAvatarColorIndex,
                avatarMxc: item.senderAvatarMxc,
                size: 26,
                store: store
            )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.senderName ?? item.senderId)
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        .foregroundStyle(isOwn ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    Text(Self.formatTime(item.timestampMs))
                        .font(ClarityTokens.Typography.badge.font.monospacedDigit())
                        .foregroundStyle(ClarityTokens.Colors.textTertiary)
                }
                Text(item.isRedacted ? "Message deleted" : item.bodyPlain)
                    .font(ClarityTokens.Typography.bodySmall.font)
                    .foregroundStyle(
                        item.isRedacted
                            ? ClarityTokens.Colors.textTertiary
                            : ClarityTokens.Colors.textPrimary
                    )
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isOwn ? ClarityTokens.Colors.surfaceOwn : ClarityTokens.Colors.surfaceRaised,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
        )
    }

    private var composer: some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            TextField(
                ClarityStrings.format(
                    ClarityStrings.composerPlaceholderChat,
                    ["name": store.activeCall?.roomTitle ?? ClarityStrings.callsChat]
                ),
                text: $store.callRoomDraftText
            )
            .textFieldStyle(.plain)
            .font(ClarityTokens.Typography.bodySmall.font)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                ClarityTokens.Colors.surfaceRaised,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
            )
            .onSubmit {
                submit()
            }

            Button {
                submit()
            } label: {
                let canSend = !store.callRoomDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ZStack {
                    Circle()
                        .fill(canSend ? ClarityTokens.Colors.accent : ClarityTokens.Colors.separator)
                        .frame(width: 30, height: 30)
                    ClarityIconView(.composerSend, size: 14, lineWidth: 2)
                        .foregroundStyle(
                            canSend
                                ? ClarityTokens.Colors.textOnAccent
                                : ClarityTokens.Colors.textTertiary
                        )
                }
            }
            .buttonStyle(.plain)
            .disabled(store.callRoomDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(ClarityStrings.a11ySendMessage)
        }
        .padding(.horizontal, ClarityTokens.Space.s12)
        .padding(.vertical, 10)
        .background(ClarityTokens.Colors.surfaceSidebar)
    }

    private func submit() {
        let trimmed = store.callRoomDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task { await store.sendCallRoomMessage() }
    }

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.timeStyle = .short
        df.dateStyle = .none
        return df
    }()

    private static func formatTime(_ timestampMs: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0)
        return timeFormatter.string(from: date)
    }
}

#if os(macOS)
import AppKit

/// Pop-out macOS Call Window (`Window("Call", id: "call")`):
/// - Col 1: `CallStageView(store: store, isUndocked: true)` (zero LiveKit reconnect!)
/// - Col 2: toggleable `InCallChatPane(store: store)` bound to `activeCall?.roomId`
/// - Closing the window via red close button or `⌘W` docks the call back into the main window
///   WITHOUT hanging up.
public struct UndockedCallWindowView: View {
    @Bindable var store: MessengerStore
    @State private var chatWidth: CGFloat = 320
    private let fixedElapsedSeconds: UInt64?

    public init(store: MessengerStore, fixedElapsedSeconds: UInt64? = nil) {
        self.store = store
        self.fixedElapsedSeconds = fixedElapsedSeconds
    }

    public var body: some View {
        Group {
            if store.activeCall != nil {
                HStack(spacing: 0) {
                    CallStageView(
                        store: store,
                        isUndocked: true,
                        fixedElapsedSeconds: fixedElapsedSeconds
                    )
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)

                    if store.isCallChatVisible {
                        ClarityPaneResizeHandle(
                            width: $chatWidth,
                            range: 260...420,
                            direction: -1
                        )
                        InCallChatPane(store: store)
                            .frame(width: chatWidth)
                    }
                }
                .background(ClarityTokens.Colors.surfaceCanvas)
            } else {
                VStack(spacing: ClarityTokens.Space.s12) {
                    ClarityIconView(.callPhoneOff, size: 32, lineWidth: 1.5)
                        .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    Text("No active call")
                        .font(ClarityTokens.Typography.title.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ClarityTokens.Colors.surfaceCanvas)
            }
        }
        .background(
            CallWindowWillCloseObserver {
                if store.isCallUndocked && store.activeCall != nil {
                    store.dockCallWindow(fromWindowClose: true)
                }
            }
        )
    }
}

/// Weak AppKit registry for the pop-out macOS Call window (`Window("Call", id: "call")`) so
/// we can focus/close it cleanly without mutating SwiftUI's internal `window.identifier`.
@MainActor
public final class AlkemioCallWindowRegistry {
    public static let shared = AlkemioCallWindowRegistry()
    public weak var window: NSWindow?
    private init() {}
}

/// Non-invasive `NSWindow.willCloseNotification` observer so closing the pop-out Call window
/// docks the active call cleanly without hijacking SwiftUI's internal `NSWindowDelegate`.
private struct CallWindowWillCloseObserver: NSViewRepresentable {
    let onWillClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onWillClose: onWillClose)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            context.coordinator.attach(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onWillClose = onWillClose
        if let window = nsView.window {
            context.coordinator.attach(to: window)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        var onWillClose: () -> Void
        private weak var observedWindow: NSWindow?
        private nonisolated(unsafe) var token: NSObjectProtocol?

        init(onWillClose: @escaping () -> Void) {
            self.onWillClose = onWillClose
        }

        func attach(to window: NSWindow?) {
            guard let window, observedWindow !== window else { return }
            detach()
            AlkemioCallWindowRegistry.shared.window = window
            observedWindow = window
            let closeHandler = onWillClose
            token = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    closeHandler()
                }
            }
        }

        func detach() {
            if let token {
                NotificationCenter.default.removeObserver(token)
                self.token = nil
            }
            if let observedWindow, AlkemioCallWindowRegistry.shared.window === observedWindow {
                AlkemioCallWindowRegistry.shared.window = nil
            }
            observedWindow = nil
        }

        deinit {
            if let token {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }
}
#endif
