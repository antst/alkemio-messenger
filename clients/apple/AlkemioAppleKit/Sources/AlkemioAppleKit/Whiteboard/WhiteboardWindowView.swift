import AlkemioFFI
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Native Clarity Whiteboard Window & Full-Screen Viewer/Editor (`WP-COLLAB-2b` & `WP-COLLAB-3b`).
///
/// - macOS: Pop-out window (`WindowGroup(id: "whiteboard", for: String.self)`) with single 52 pt header,
///   floating Tool Palette centered 8 pt below header, contextual left Style Inspector, and `scope: "board"` shortcuts.
/// - iPadOS: Full-screen editable viewer/editor with Apple Pencil support (stays editable even in Split View).
/// - iPhone: Strictly view-only (`isPhoneViewOnly == true`) with phone hint banner and zero edit chrome.
public struct WhiteboardWindowView: View {
    @Bindable public var session: WhiteboardDocumentSession
    public let isCompactPhone: Bool
    public let onClose: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @State private var showPresencePopover: Bool = false
    @State private var showReactionsPopover: Bool = false
    @State private var showTimerPopover: Bool = false
    @State private var showFramesPopover: Bool = false
    @State private var showOverflowMenu: Bool = false
    @State private var showImageFileImporter: Bool = false
    @State private var showUnsavedCloseAlert: Bool = false
    @State private var isExporting: Bool = false
    @State private var viewportSize: CGSize = CGSize(width: 900, height: 640)
    @FocusState private var isFindFieldFocused: Bool

    #if !os(macOS)
    @State private var shareFileURL: URL?
    #endif

    private static let reactionEmojis = ["👍", "❤️", "🎉", "🚀", "👀", "🔥"]
    private static let timerPresets: [(label: String, seconds: UInt32)] = [
        ("1 min", 60),
        ("3 min", 180),
        ("5 min", 300),
        ("10 min", 600),
    ]

    public init(
        session: WhiteboardDocumentSession,
        isCompactPhone: Bool = false,
        onClose: (() -> Void)? = nil
    ) {
        self.session = session
        self.isCompactPhone = isCompactPhone
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                headerBar
                Divider()

                // Compact phone view-only hint banner (`board.view_only_phone`)
                if isCompactPhone || session.isPhoneViewOnly {
                    HStack(spacing: 8) {
                        ClarityIconView(.docViewOnly, size: 14, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.accent)
                        Text(ClarityStrings.boardViewOnlyPhone)
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(ClarityTokens.Colors.surfaceRaised)
                    Divider()
                }

                if let banner = session.activeBanner {
                    statusBanner(banner)
                    Divider()
                }
            }
            .zIndex(1)

            // Canvas + Floating Tool Palette + Contextual Style Inspector + Zoom HUD
            GeometryReader { geo in
                WhiteboardCanvasView(session: session)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    // Single floating Tool Palette centered 8 pt below the 52 pt header
                    .overlay(alignment: .top) {
                        if session.canEdit {
                            floatingToolPalette
                                .padding(.top, 8)
                        }
                    }
                    // Floating Find on Canvas bar (top-right, below floating Tool Palette when editable)
                    .overlay(alignment: .topTrailing) {
                        if session.isFindVisible {
                            findOnCanvasBar
                                .padding(.top, session.canEdit ? 52 : 8)
                                .padding(.trailing, 14)
                        }
                    }
                    // Contextual floating Style Inspector on leading edge
                    .overlay(alignment: .topLeading) {
                        if session.shouldShowStyleInspector {
                            WhiteboardStyleInspectorView(session: session)
                                .padding(.leading, 12)
                                .padding(.top, 56)
                        }
                    }
                    // Connecting / Loading overlay
                    .overlay(alignment: .center) {
                        if session.status.phase == .connecting || session.status.phase == .loading {
                            VStack(spacing: 10) {
                                ProgressView()
                                    .controlSize(.regular)
                                Text(
                                    session.status.phase == .loading
                                        ? ClarityStrings.docStatusLoading
                                        : ClarityStrings.docStatusConnecting
                                )
                                .font(ClarityTokens.Typography.caption.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                            .background(ClarityTokens.Colors.surfaceOverlay, in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                            )
                            .shadow(color: ClarityTokens.Elevation.e1.color, radius: ClarityTokens.Elevation.e1.radius, x: 0, y: 2)
                        }
                    }
                    // Following pill (top-center, below tool palette if editable)
                    .overlay(alignment: .top) {
                        if let followedName = session.followedCollaboratorName, !followedName.isEmpty {
                            HStack(spacing: 8) {
                                Text(ClarityStrings.boardFollowing.replacingOccurrences(of: "{name}", with: followedName))
                                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                Button(ClarityStrings.boardStopFollowing) {
                                    session.stopFollowing()
                                }
                                .buttonStyle(.plain)
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.accent)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(ClarityTokens.Colors.surfaceOverlay, in: Capsule(style: .circular))
                            .overlay(
                                Capsule(style: .circular)
                                    .strokeBorder(ClarityTokens.Colors.accent.opacity(0.45), lineWidth: 1)
                            )
                            .shadow(color: ClarityTokens.Elevation.e1.color, radius: ClarityTokens.Elevation.e1.radius, x: 0, y: 2)
                            .padding(.top, session.canEdit ? 56 : 12)
                        }
                    }
                    // Bottom-left: Minimap + Scroll back to content pill + transient toast
                    .overlay(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: 8) {
                            if let toast = session.toastMessage {
                                Text(toast)
                                    .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(ClarityTokens.Colors.surfaceOverlay, in: Capsule(style: .circular))
                                    .overlay(
                                        Capsule(style: .circular)
                                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                                    )
                                    .shadow(color: ClarityTokens.Elevation.e1.color, radius: ClarityTokens.Elevation.e1.radius, x: 0, y: 2)
                                    .onTapGesture { session.toastMessage = nil }
                            }

                            if session.showMinimap {
                                WhiteboardMinimapView(session: session, viewportSize: geo.size)
                                    .padding(.leading, session.shouldShowStyleInspector ? 236 : 0)
                            }

                            if session.isContentOffscreen(viewportSize: geo.size) {
                                Button {
                                    session.fitToScene(viewportSize: geo.size)
                                } label: {
                                    HStack(spacing: 6) {
                                        ClarityIconView(.mediaMaximize, size: 13, lineWidth: 1.8)
                                        Text("Scroll back to content")
                                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                    }
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(ClarityTokens.Colors.surfaceOverlay, in: Capsule(style: .circular))
                                    .overlay(
                                        Capsule(style: .circular)
                                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                                    )
                                    .shadow(color: ClarityTokens.Elevation.e1.color, radius: ClarityTokens.Elevation.e1.radius, x: 0, y: 2)
                                    .contentShape(Capsule(style: .circular))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(14)
                    }
                    // Bottom-right: Zoom HUD
                    .overlay(alignment: .bottomTrailing) {
                        zoomHUD(viewportSize: geo.size)
                            .padding(14)
                    }
                    .onAppear { viewportSize = geo.size }
                    .onChange(of: geo.size) { _, next in viewportSize = next }
            }
            .clipped()
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        .onAppear {
            session.ensureOpened()
        }
        .onDisappear {
            #if !os(macOS)
            if !session.isClosed {
                session.commitOrCancelActiveTextEditIfNeeded()
                session.closeWindowNow()
                onClose?()
            }
            #endif
        }
        .alert(ClarityStrings.docUnsavedTitle, isPresented: $showUnsavedCloseAlert) {
            Button(ClarityStrings.docActionKeepOpen, role: .cancel) {}
            Button(ClarityStrings.docActionExportMine) {
                Task { await performExportExcalidrawJson() }
            }
            Button(ClarityStrings.docActionDiscardClose, role: .destructive) {
                session.discardLocalEdits()
                session.closeWindowNow()
                onClose?()
            }
        } message: {
            Text(ClarityStrings.docUnsavedBody)
        }
        .fileImporter(
            isPresented: $showImageFileImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            if case let .success(urls) = result, let url = urls.first {
                handleImportedImageURL(url)
            }
        }
        #if os(macOS)
        .background(
            WhiteboardWindowHelper(
                session: session,
                onTriggerImagePicker: { triggerImagePicker() },
                onRequestExportPdf: { Task { await performExportPdf(frameId: nil, frameName: nil) } },
                onRequestExportMine: { Task { await performExportExcalidrawJson() } },
                onCloseApproved: {
                    session.closeWindowNow()
                    onClose?()
                }
            )
        )
        #else
        .sheet(isPresented: Binding(get: { shareFileURL != nil }, set: { if !$0 { shareFileURL = nil } })) {
            if let url = shareFileURL {
                WhiteboardActivityShareSheet(items: [url])
            }
        }
        #endif
    }

    // MARK: - 52 pt Clarity Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            #if !os(macOS)
            if onClose != nil {
                Button {
                    requestClose()
                } label: {
                    ClarityIconView(.actionChevronLeft, size: 18, lineWidth: 2)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
            }
            #endif

            ClarityIconView(.docWhiteboard, size: 17, lineWidth: 1.75)
                .foregroundStyle(ClarityTokens.Colors.accent)

            VStack(alignment: .leading, spacing: 1) {
                Text(session.displayTitle)
                    .font(ClarityTokens.Typography.body.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .lineLimit(1)
                Text(session.contextLine)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            // Presence stack + Follow Presenter popover
            let cursors = session.overlay?.cursors ?? []
            if !cursors.isEmpty {
                Button {
                    showPresencePopover.toggle()
                } label: {
                    HStack(spacing: -6) {
                        ForEach(Array(cursors.prefix(4)), id: \.clientId) { cursor in
                            Circle()
                                .fill(MemoFlowRenderer.color(fromHex: cursor.color, isDark: colorScheme == .dark))
                                .frame(width: 24, height: 24)
                                .overlay(
                                    Text(Self.initials(for: cursor.displayName))
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(
                                            WhiteboardCanvasView.contrastingInk(
                                                forHex: cursor.color,
                                                isDark: colorScheme == .dark
                                            )
                                        )
                                )
                                .overlay(
                                    Circle().stroke(ClarityTokens.Colors.surfaceCanvas, lineWidth: 1.5)
                                )
                        }
                    }
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showPresencePopover) {
                    presencePopover(cursors: cursors)
                }
                .accessibilityLabel(
                    ClarityStrings.docPeopleHere.replacingOccurrences(of: "{count}", with: "\(cursors.count)")
                )
            }

            // Calm Status Pill (`Saved`, `View only`, `Offline`, etc.)
            if !isCompactPhone {
                let pill = session.statusPill
                HStack(spacing: 5) {
                    ClarityIconView(pill.icon, size: 13, lineWidth: 1.75)
                    Text(pill.label)
                        .font(ClarityTokens.Typography.badge.font.weight(.medium))
                        .lineLimit(1)
                }
                .fixedSize()
                .foregroundStyle(pillForeground(pill.tone))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(ClarityTokens.Colors.surfaceRaised, in: Capsule(style: .circular))
            }

            // Reactions & Timer popovers (only when editable)
            if session.canEdit && !isCompactPhone {
                Button {
                    showReactionsPopover.toggle()
                } label: {
                    ClarityIconView(.boardReaction, size: 15, lineWidth: 1.75)
                        .foregroundStyle(
                            showReactionsPopover ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                        )
                        .frame(width: 28, height: 28)
                        .background(
                            showReactionsPopover ? ClarityTokens.Colors.surfaceSelected : Color.white.opacity(0.001),
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showReactionsPopover, arrowEdge: .bottom) {
                    reactionsPopover
                }
                .help(ClarityStrings.boardReactions)
                .accessibilityLabel(ClarityStrings.boardReactions)

                // Timer popover button
                Button {
                    showTimerPopover.toggle()
                } label: {
                    ClarityIconView(.boardTimer, size: 15, lineWidth: 1.75)
                        .foregroundStyle(
                            (showTimerPopover || session.overlay?.timer != nil)
                                ? ClarityTokens.Colors.accent
                                : ClarityTokens.Colors.textSecondary
                        )
                        .frame(width: 28, height: 28)
                        .background(
                            showTimerPopover ? ClarityTokens.Colors.surfaceSelected : Color.white.opacity(0.001),
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showTimerPopover, arrowEdge: .bottom) {
                    timerPopover
                }
                .help(ClarityStrings.boardTimer)
                .accessibilityLabel(ClarityStrings.boardTimer)
            }

            // Frames jumper button
            Button {
                showFramesPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    ClarityIconView(.boardFrames, size: 14, lineWidth: 1.75)
                    if !isCompactPhone {
                        Text(ClarityStrings.boardFrames)
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(
                    showFramesPopover ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                )
                .padding(.horizontal, isCompactPhone ? 8 : 10)
                .padding(.vertical, 5)
                .background(
                    showFramesPopover ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showFramesPopover, arrowEdge: .bottom) {
                framesPopover
            }
            .accessibilityLabel(ClarityStrings.boardFrames)

            // Crisp overflow / Export menu
            Button {
                showOverflowMenu.toggle()
            } label: {
                ClarityIconView(.actionMore, size: 16, lineWidth: 1.85)
                    .foregroundStyle(
                        showOverflowMenu ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                    )
                    .frame(width: 30, height: 30)
                    .background(
                        showOverflowMenu ? ClarityTokens.Colors.surfaceSelected : Color.white.opacity(0.001),
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showOverflowMenu, arrowEdge: .bottom) {
                overflowMenuPopover
            }
            .accessibilityLabel(ClarityStrings.boardStyleMore)
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    // MARK: - Single Floating Tool Palette (Centered 8 pt Below Header)

    private var floatingToolPalette: some View {
        let active = session.activeTool
        let locked = session.ui?.toolLocked ?? false
        let canUndo = session.ui?.canUndo ?? false
        let canRedo = session.ui?.canRedo ?? false

        return HStack(spacing: 2) {
            toolButton(.select, icon: .boardSelect, label: ClarityStrings.boardToolSelect, active: active == .select)
            toolButton(.hand, icon: .boardHand, label: ClarityStrings.boardToolHand, active: active == .hand)

            paletteDivider

            toolButton(.rectangle, icon: .boardRectangle, label: ClarityStrings.boardToolRectangle, active: active == .rectangle)
            toolButton(.diamond, icon: .boardDiamond, label: ClarityStrings.boardToolDiamond, active: active == .diamond)
            toolButton(.ellipse, icon: .boardEllipse, label: ClarityStrings.boardToolEllipse, active: active == .ellipse)
            toolButton(.arrow, icon: .boardArrow, label: ClarityStrings.boardToolArrow, active: active == .arrow)
            toolButton(.line, icon: .boardLine, label: ClarityStrings.boardToolLine, active: active == .line)
            toolButton(.draw, icon: .boardDraw, label: ClarityStrings.boardToolDraw, active: active == .draw)
            toolButton(.text, icon: .boardText, label: ClarityStrings.boardToolText, active: active == .text)

            // Image insertion button (triggers native file/photo picker -> uploadBoardImage)
            Button {
                triggerImagePicker()
            } label: {
                ClarityIconView(.boardImage, size: 15, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ClarityStrings.boardToolImage)
            .accessibilityLabel(ClarityStrings.boardToolImage)

            toolButton(.frame, icon: .boardFrame, label: ClarityStrings.boardToolFrame, active: active == .frame)
            toolButton(.eraser, icon: .boardEraser, label: ClarityStrings.boardToolEraser, active: active == .eraser)
            toolButton(.laser, icon: .boardLaser, label: ClarityStrings.boardToolLaser, active: active == .laser)

            paletteDivider

            // Keep tool active (Q)
            Button {
                session.sendCommand(.setToolLocked(locked: !locked))
            } label: {
                ClarityIconView(.boardLock, size: 14, lineWidth: 1.75)
                    .foregroundStyle(locked ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary)
                    .frame(width: 28, height: 30)
                    .background(
                        locked ? ClarityTokens.Colors.surfaceSelected : Color.white.opacity(0.001),
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ClarityStrings.boardToolLock)
            .accessibilityLabel(ClarityStrings.boardToolLock)

            paletteDivider

            // Undo / Redo
            Button {
                session.sendCommand(.undo)
            } label: {
                ClarityIconView(.memoUndo, size: 14, lineWidth: 1.8)
                    .foregroundStyle(canUndo ? ClarityTokens.Colors.textPrimary : ClarityTokens.Colors.textSecondary.opacity(0.4))
                    .frame(width: 28, height: 30)
                    .background(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canUndo)
            .help(ClarityStrings.docUndo)
            .accessibilityLabel(ClarityStrings.docUndo)

            Button {
                session.sendCommand(.redo)
            } label: {
                ClarityIconView(.memoRedo, size: 14, lineWidth: 1.8)
                    .foregroundStyle(canRedo ? ClarityTokens.Colors.textPrimary : ClarityTokens.Colors.textSecondary.opacity(0.4))
                    .frame(width: 28, height: 30)
                    .background(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canRedo)
            .help(ClarityStrings.docRedo)
            .accessibilityLabel(ClarityStrings.docRedo)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(ClarityTokens.Colors.surfaceOverlay, in: Capsule(style: .circular))
        .overlay(
            Capsule(style: .circular)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
        .shadow(color: ClarityTokens.Elevation.e1.color, radius: 5, x: 0, y: 4)
    }

    private var paletteDivider: some View {
        Rectangle()
            .fill(ClarityTokens.Colors.separator)
            .frame(width: 1, height: 18)
            .padding(.horizontal, 3)
    }

    private func toolButton(_ tool: BoardTool, icon: ClarityIcon, label: String, active: Bool) -> some View {
        Button {
            session.sendCommand(.setTool(tool: tool))
        } label: {
            ClarityIconView(icon, size: 15, lineWidth: 1.75)
                .foregroundStyle(active ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textPrimary)
                .frame(width: 30, height: 30)
                .background(
                    active ? ClarityTokens.Colors.surfaceSelected : Color.white.opacity(0.001),
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    // MARK: - Popovers

    private var reactionsPopover: some View {
        HStack(spacing: 6) {
            ForEach(Self.reactionEmojis, id: \.self) { emoji in
                Button {
                    showReactionsPopover = false
                    session.sendReaction(emoji: emoji)
                } label: {
                    Text(emoji)
                        .font(.system(size: 20))
                        .frame(width: 34, height: 34)
                        .background(ClarityTokens.Colors.surfaceRaised, in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
    }

    private var timerPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ClarityStrings.boardTimer)
                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)

            HStack(spacing: 6) {
                ForEach(Self.timerPresets, id: \.seconds) { preset in
                    Button(preset.label) {
                        showTimerPopover = false
                        session.startTimer(durationSecs: preset.seconds)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if session.overlay?.timer != nil {
                Button(role: .destructive) {
                    showTimerPopover = false
                    session.cancelTimer()
                } label: {
                    Text(ClarityStrings.boardTimerCancel)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Text(ClarityStrings.boardTimerHint)
                .font(.system(size: 11))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 240)
    }

    private func presencePopover(cursors: [BoardCursor]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ClarityStrings.docPeopleHere.replacingOccurrences(of: "{count}", with: "\(cursors.count)"))
                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .padding(.horizontal, 4)

            ForEach(cursors, id: \.clientId) { cursor in
                let isFollowing = session.followedClientId == cursor.clientId
                HStack(spacing: 8) {
                    Circle()
                        .fill(MemoFlowRenderer.color(fromHex: cursor.color, isDark: colorScheme == .dark))
                        .frame(width: 10, height: 10)
                    Text(cursor.displayName.isEmpty ? "Collaborator" : cursor.displayName)
                        .font(ClarityTokens.Typography.body.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button {
                        if isFollowing {
                            session.stopFollowing()
                        } else {
                            session.follow(clientId: cursor.clientId)
                        }
                        showPresencePopover = false
                    } label: {
                        Text(
                            isFollowing
                                ? ClarityStrings.boardStopFollowing
                                : ClarityStrings.boardFollow.replacingOccurrences(
                                    of: "{name}",
                                    with: cursor.displayName.isEmpty ? "User" : cursor.displayName
                                )
                        )
                        .font(ClarityTokens.Typography.caption.font.weight(.medium))
                        .foregroundStyle(ClarityTokens.Colors.accent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 3)
            }
        }
        .padding(12)
        .frame(minWidth: 230)
    }

    private var framesPopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ClarityStrings.boardFrames)
                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .padding(.horizontal, 6)

            if session.frames.isEmpty {
                Text(ClarityStrings.boardFramesEmpty)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
            } else {
                ForEach(session.frames, id: \.id) { frame in
                    HStack(spacing: 8) {
                        Button {
                            session.fitToFrame(frame, viewportSize: viewportSize)
                            showFramesPopover = false
                        } label: {
                            HStack(spacing: 8) {
                                ClarityIconView(.boardFrames, size: 14, lineWidth: 1.7)
                                    .foregroundStyle(ClarityTokens.Colors.accent)
                                Text(frame.name.isEmpty ? "Untitled Frame" : frame.name)
                                    .font(ClarityTokens.Typography.body.font)
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            showFramesPopover = false
                            Task { await performExportPdf(frameId: frame.id, frameName: frame.name) }
                        } label: {
                            ClarityIconView(.docExport, size: 13, lineWidth: 1.7)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .help(ClarityStrings.boardExportFramePdf)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                }
            }
        }
        .padding(10)
        .frame(minWidth: 220)
    }

    private var overflowMenuPopover: some View {
        VStack(alignment: .leading, spacing: 2) {
            if session.canEdit {
                menuRow(icon: .memoUndo, title: ClarityStrings.docUndo) {
                    showOverflowMenu = false
                    session.sendCommand(.undo)
                }
                .disabled(!(session.ui?.canUndo ?? false))

                menuRow(icon: .memoRedo, title: ClarityStrings.docRedo) {
                    showOverflowMenu = false
                    session.sendCommand(.redo)
                }
                .disabled(!(session.ui?.canRedo ?? false))

                Divider().padding(.vertical, 4)

                menuRow(icon: .boardGrid, title: ClarityStrings.boardViewGrid) {
                    showOverflowMenu = false
                    session.sendCommand(.toggleGrid)
                }

                menuRow(icon: .boardSnap, title: ClarityStrings.boardViewSnap) {
                    showOverflowMenu = false
                    session.sendCommand(.toggleSnap)
                }

                Divider().padding(.vertical, 4)
            }

            menuRow(icon: .actionSearch, title: ClarityStrings.boardFind) {
                showOverflowMenu = false
                session.openFind()
                isFindFieldFocused = true
            }

            menuRow(icon: .boardMinimap, title: ClarityStrings.boardViewMinimap) {
                showOverflowMenu = false
                session.toggleMinimap()
            }

            Divider().padding(.vertical, 4)

            menuRow(icon: .docExport, title: ClarityStrings.docExportPdf) {
                showOverflowMenu = false
                Task { await performExportPdf(frameId: nil, frameName: nil) }
            }

            if let activeIdx = session.activeFrameIndex, session.frames.indices.contains(activeIdx) {
                let frame = session.frames[activeIdx]
                menuRow(icon: .boardFrames, title: ClarityStrings.boardExportFramePdf) {
                    showOverflowMenu = false
                    Task { await performExportPdf(frameId: frame.id, frameName: frame.name) }
                }
            } else if let firstFrame = session.frames.first {
                menuRow(icon: .boardFrames, title: ClarityStrings.boardExportFramePdf) {
                    showOverflowMenu = false
                    Task { await performExportPdf(frameId: firstFrame.id, frameName: firstFrame.name) }
                }
            }

            menuRow(icon: .docExport, title: ClarityStrings.boardExportSvg) {
                showOverflowMenu = false
                performExportSvg()
            }

            menuRow(icon: .docExport, title: "Export .excalidraw…") {
                showOverflowMenu = false
                Task { await performExportExcalidrawJson() }
            }

            Divider().padding(.vertical, 4)

            if let url = session.browserUrl {
                menuRow(icon: .docPopOut, title: ClarityStrings.docOpenInBrowser) {
                    showOverflowMenu = false
                    MessengerStore.openExternalURLInOS(url)
                }

                menuRow(icon: .messageCopy, title: ClarityStrings.docCopyLink) {
                    showOverflowMenu = false
                    Self.copyToPasteboard(url.absoluteString)
                }
            }
        }
        .padding(8)
        .frame(minWidth: 215)
    }

    private func menuRow(icon: ClarityIcon, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ClarityIconView(icon, size: 15, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .frame(width: 18)
                Text(title)
                    .font(ClarityTokens.Typography.body.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Zoom HUD & Status Banner

    private func zoomHUD(viewportSize: CGSize) -> some View {
        HStack(spacing: 2) {
            Button {
                session.zoomBy(factor: 1.0 / 1.25, viewportSize: viewportSize)
            } label: {
                ClarityIconView(.mediaZoomOut, size: 14, lineWidth: 1.8)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ClarityStrings.boardZoomOut)
            .accessibilityLabel(ClarityStrings.boardZoomOut)

            Button {
                session.resetZoom(viewportSize: viewportSize)
            } label: {
                Text("\(Int((session.camera.zoom * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .frame(minWidth: 44, minHeight: 28)
                    .background(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ClarityStrings.boardZoomReset)
            .accessibilityLabel(ClarityStrings.boardZoomReset)

            Button {
                session.zoomBy(factor: 1.25, viewportSize: viewportSize)
            } label: {
                ClarityIconView(.mediaZoomIn, size: 14, lineWidth: 1.8)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ClarityStrings.boardZoomIn)
            .accessibilityLabel(ClarityStrings.boardZoomIn)

            Divider().frame(height: 16).padding(.horizontal, 2)

            Button {
                session.fitToScene(viewportSize: viewportSize)
            } label: {
                ClarityIconView(.mediaMaximize, size: 14, lineWidth: 1.8)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ClarityStrings.boardZoomFit)
            .accessibilityLabel(ClarityStrings.boardZoomFit)

            if !isCompactPhone {
                Button {
                    session.toggleMinimap()
                } label: {
                    ClarityIconView(.boardMinimap, size: 14, lineWidth: 1.8)
                        .foregroundStyle(session.showMinimap ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textPrimary)
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.001))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(ClarityStrings.boardViewMinimap)
                .accessibilityLabel(ClarityStrings.boardViewMinimap)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(ClarityTokens.Colors.surfaceOverlay, in: Capsule(style: .circular))
        .overlay(
            Capsule(style: .circular)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
        .shadow(color: ClarityTokens.Elevation.e1.color, radius: ClarityTokens.Elevation.e1.radius, x: 0, y: 2)
    }

    // MARK: - Find on Canvas Floating Bar

    private var findOnCanvasBar: some View {
        HStack(spacing: 6) {
            ClarityIconView(.actionSearch, size: 13, lineWidth: 1.8)
                .foregroundStyle(ClarityTokens.Colors.textSecondary)

            TextField(
                ClarityStrings.boardFind,
                text: Binding(
                    get: { session.findQuery },
                    set: { session.updateFindQuery($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(ClarityTokens.Typography.caption.font)
            .frame(width: 150)
            .focused($isFindFieldFocused)
            .onSubmit {
                session.nextFindHit()
            }
            .onKeyPress(.escape) {
                session.closeFind()
                return .handled
            }
            .onKeyPress(keys: [.return]) { press in
                if press.modifiers.contains(.shift) {
                    session.previousFindHit()
                    return .handled
                }
                session.nextFindHit()
                return .handled
            }

            let countLabel = session.findHits.isEmpty
                ? "0 / 0"
                : "\(session.activeFindIndex + 1) / \(session.findHits.count)"
            Text(countLabel)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .frame(minWidth: 34, alignment: .trailing)

            Button {
                session.previousFindHit()
            } label: {
                ClarityIconView(.actionChevronUp, size: 12, lineWidth: 1.8)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.findHits.isEmpty)

            Button {
                session.nextFindHit()
            } label: {
                ClarityIconView(.actionChevronDown, size: 12, lineWidth: 1.8)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.findHits.isEmpty)

            Button {
                session.closeFind()
            } label: {
                ClarityIconView(.actionClose, size: 12, lineWidth: 1.8)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.001))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(ClarityTokens.Colors.surfaceOverlay, in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
        .shadow(color: ClarityTokens.Elevation.e1.color, radius: 5, x: 0, y: 3)
        .onAppear {
            isFindFieldFocused = true
        }
    }

    private func requestClose() {
        session.commitOrCancelActiveTextEditIfNeeded()
        if session.requiresCloseConfirmation {
            showUnsavedCloseAlert = true
            return
        }
        session.closeWindowNow()
        onClose?()
    }

    private func statusBanner(_ banner: MemoBannerPresentation) -> some View {
        HStack(spacing: 10) {
            Text(banner.message)
                .font(ClarityTokens.Typography.caption.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
            Spacer(minLength: 8)
            if let secondary = banner.secondaryAction {
                bannerActionButton(secondary)
            }
            if let primary = banner.primaryAction {
                bannerActionButton(primary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(ClarityTokens.Colors.surfaceRaised)
    }

    @ViewBuilder
    private func bannerActionButton(_ action: MemoBannerAction) -> some View {
        switch action {
        case .exportMine:
            Button(action.label) {
                Task { await performExportExcalidrawJson() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .retryNow, .tryAgain:
            Button(action.label) {
                session.retry()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .reloadSaved:
            Button(ClarityStrings.docActionReloadSaved) {
                session.reloadSaved()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        case .discard:
            Button(ClarityStrings.docActionDiscard) {
                session.reloadSaved()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func pillForeground(_ tone: MemoBannerSeverity) -> Color {
        switch tone {
        case .info: return ClarityTokens.Colors.textSecondary
        case .warning: return Color.orange
        case .danger: return ClarityTokens.Colors.danger
        }
    }

    // MARK: - Image Upload & Exports

    private func triggerImagePicker() {
        guard session.canEdit else { return }
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            handleImportedImageURL(url)
        }
        #else
        showImageFileImporter = true
        #endif
    }

    private func handleImportedImageURL(_ url: URL) {
        let sessionRef = session
        Task {
            let decoded: (filename: String, mime: String, data: Data, w: Double, h: Double)? = await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
                // Reject undecodable image files cleanly before uploading.
                guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                      let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                      let pw = props[kCGImagePropertyPixelWidth] as? Double,
                      let ph = props[kCGImagePropertyPixelHeight] as? Double,
                      pw > 0, ph > 0
                else {
                    return nil
                }
                let ext = url.pathExtension.lowercased()
                let mime: String
                switch ext {
                case "jpg", "jpeg": mime = "image/jpeg"
                case "webp": mime = "image/webp"
                case "gif": mime = "image/gif"
                case "svg": mime = "image/svg+xml"
                default: mime = "image/png"
                }
                let filename = url.lastPathComponent.isEmpty ? "image.png" : url.lastPathComponent
                return (filename, mime, data, pw, ph)
            }.value
            guard let decoded else {
                sessionRef.toastMessage = ClarityStrings.boardImageFailed
                return
            }
            _ = await sessionRef.uploadBoardImage(
                filename: decoded.filename,
                mimeType: decoded.mime,
                data: decoded.data,
                width: decoded.w,
                height: decoded.h
            )
        }
    }

    private func performExportPdf(frameId: String?, frameName: String?) async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        guard let data = await session.exportPdf(frameId: frameId) else { return }
        let baseName = Self.sanitizedFilename(frameName?.isEmpty == false ? "\(session.displayTitle) - \(frameName!)" : session.displayTitle)
        presentSaveOrShare(data: data, filename: "\(baseName).pdf", contentType: .pdf)
    }

    private func performExportSvg() {
        guard let svg = session.exportSvg(frameId: nil), let data = svg.data(using: .utf8) else { return }
        let baseName = Self.sanitizedFilename(session.displayTitle)
        presentSaveOrShare(data: data, filename: "\(baseName).svg", contentType: .svg)
    }

    private func performExportExcalidrawJson() async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        guard let json = await session.exportExcalidrawJson(), let data = json.data(using: .utf8) else { return }
        let baseName = Self.sanitizedFilename(session.displayTitle)
        let excalType = UTType(filenameExtension: "excalidraw") ?? .json
        presentSaveOrShare(data: data, filename: "\(baseName).excalidraw", contentType: excalType)
    }

    private func presentSaveOrShare(data: Data, filename: String, contentType: UTType) {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [contentType]
        if panel.runModal() == .OK, let url = panel.url {
            let sessionRef = session
            Task {
                let wrote = await Task.detached(priority: .userInitiated) {
                    (try? data.write(to: url, options: .atomic)) != nil
                }.value
                if !wrote {
                    sessionRef.toastMessage = ClarityStrings.docExportFailed
                }
            }
        }
        #else
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        let sessionRef = session
        Task {
            let wrote = await Task.detached(priority: .userInitiated) {
                (try? data.write(to: tmp, options: .atomic)) != nil
            }.value
            if wrote {
                shareFileURL = tmp
            } else {
                sessionRef.toastMessage = ClarityStrings.docExportFailed
            }
        }
        #endif
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Whiteboard" : cleaned
    }

    private static func initials(for name: String) -> String {
        let parts = name.split(separator: " ")
        let chars = parts.prefix(2).compactMap { $0.first }
        let res = String(chars).uppercased()
        return res.isEmpty ? "?" : res
    }

    private static func copyToPasteboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

#if os(macOS)
/// Window-scoped macOS helper that:
/// 1. Forwards `NSWindowDelegate` selectors to SwiftUI's internal delegate while confirming close ONLY
///    on unsaveable error banners (`session.requiresCloseConfirmation`).
/// 2. Installs a window-scoped `NSEvent` keyDown monitor for `scope: "board"` viewer & editing shortcuts
///    (never stealing from inline text editors or other windows!).
private struct WhiteboardWindowHelper: NSViewRepresentable {
    let session: WhiteboardDocumentSession
    let onTriggerImagePicker: () -> Void
    let onRequestExportPdf: () -> Void
    let onRequestExportMine: () -> Void
    let onCloseApproved: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            session: session,
            onTriggerImagePicker: onTriggerImagePicker,
            onRequestExportPdf: onRequestExportPdf,
            onRequestExportMine: onRequestExportMine,
            onCloseApproved: onCloseApproved
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window {
                context.coordinator.attach(to: window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.session = session
        context.coordinator.onTriggerImagePicker = onTriggerImagePicker
        context.coordinator.onRequestExportPdf = onRequestExportPdf
        context.coordinator.onRequestExportMine = onRequestExportMine
        context.coordinator.onCloseApproved = onCloseApproved
        if let window = nsView.window {
            context.coordinator.attach(to: window)
        }
    }

    final class Coordinator: NSObject, NSWindowDelegate {
        var session: WhiteboardDocumentSession
        var onTriggerImagePicker: () -> Void
        var onRequestExportPdf: () -> Void
        var onRequestExportMine: () -> Void
        var onCloseApproved: () -> Void
        private weak var attachedWindow: NSWindow?
        private weak var originalDelegate: (any NSWindowDelegate)?
        private var keyMonitor: Any?

        init(
            session: WhiteboardDocumentSession,
            onTriggerImagePicker: @escaping () -> Void,
            onRequestExportPdf: @escaping () -> Void,
            onRequestExportMine: @escaping () -> Void,
            onCloseApproved: @escaping () -> Void
        ) {
            self.session = session
            self.onTriggerImagePicker = onTriggerImagePicker
            self.onRequestExportPdf = onRequestExportPdf
            self.onRequestExportMine = onRequestExportMine
            self.onCloseApproved = onCloseApproved
        }

        deinit {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
        }

        func attach(to window: NSWindow) {
            if attachedWindow === window { return }
            attachedWindow = window
            if window.delegate !== self {
                originalDelegate = window.delegate
                window.delegate = self
            }
            if keyMonitor == nil {
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, let win = self.attachedWindow, event.window === win else { return event }
                    return self.handleKeyDown(event)
                }
            }
        }

        override func responds(to aSelector: Selector!) -> Bool {
            if super.responds(to: aSelector) { return true }
            return originalDelegate?.responds(to: aSelector) ?? false
        }

        override func forwardingTarget(for aSelector: Selector!) -> Any? {
            if let orig = originalDelegate, orig.responds(to: aSelector) {
                return orig
            }
            return super.forwardingTarget(for: aSelector)
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            MainActor.assumeIsolated { session.commitOrCancelActiveTextEditIfNeeded() }
            let needsConfirm = MainActor.assumeIsolated { session.requiresCloseConfirmation }
            if needsConfirm {
                let alert = NSAlert()
                alert.messageText = ClarityStrings.docUnsavedTitle
                alert.informativeText = ClarityStrings.docUnsavedBody
                alert.addButton(withTitle: ClarityStrings.signinCancel)
                alert.addButton(withTitle: ClarityStrings.docActionExportMine)
                alert.addButton(withTitle: ClarityStrings.docActionDiscardClose)
                let response = alert.runModal()
                if response == .alertSecondButtonReturn {
                    MainActor.assumeIsolated { onRequestExportMine() }
                    return false
                }
                if response != .alertThirdButtonReturn {
                    return false
                }
                MainActor.assumeIsolated { session.discardLocalEdits() }
            }
            if let orig = originalDelegate, orig.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))) {
                if orig.windowShouldClose?(sender) == false {
                    return false
                }
            }
            MainActor.assumeIsolated {
                onCloseApproved()
            }
            return true
        }

        func windowWillClose(_ notification: Notification) {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
            MainActor.assumeIsolated {
                session.closeWindowNow()
            }
            originalDelegate?.windowWillClose?(notification)
        }

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            // Never steal keystrokes while inline text editing or when an NSTextView/NSTextField is first responder (e.g. Find bar).
            if let fr = attachedWindow?.firstResponder, (fr is NSTextView || fr is NSTextField) {
                if event.keyCode == 53 { // Escape cancels inline text edit or closes Find bar
                    MainActor.assumeIsolated {
                        if session.textEdit != nil {
                            session.cancelTextEdit()
                        } else if session.isFindVisible {
                            session.closeFind()
                        }
                    }
                    return nil
                }
                return event
            }
            let isTextEditing = MainActor.assumeIsolated { session.textEdit != nil }
            if isTextEditing {
                if event.keyCode == 53 {
                    MainActor.assumeIsolated { session.cancelTextEdit() }
                    return nil
                }
                return event
            }

            // Strip `.capsLock`, `.function`, and `.numericPad` so plain-key shortcuts work with Caps Lock / numpad.
            let flags = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
                .subtracting([.capsLock, .function, .numericPad])
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

            // Viewer zoom, Find, Export & frame shortcuts (always active)
            if flags == .command {
                switch chars {
                case "f":
                    MainActor.assumeIsolated { session.openFind() }
                    return nil
                case "+", "=":
                    MainActor.assumeIsolated { session.zoomBy(factor: 1.25) }
                    return nil
                case "-":
                    MainActor.assumeIsolated { session.zoomBy(factor: 1.0 / 1.25) }
                    return nil
                case "0":
                    MainActor.assumeIsolated { session.resetZoom() }
                    return nil
                default:
                    break
                }
            } else if flags == [.command, .shift] && chars == "e" {
                MainActor.assumeIsolated { onRequestExportPdf() }
                return nil
            } else if flags == .shift && (chars == "1" || chars == "!") {
                MainActor.assumeIsolated { session.fitToScene() }
                return nil
            } else if flags == .shift && (chars == "2" || chars == "@") {
                MainActor.assumeIsolated { session.fitToSelection() }
                return nil
            } else if event.keyCode == 121 { // Page Down
                MainActor.assumeIsolated { session.nextFrame() }
                return nil
            } else if event.keyCode == 116 { // Page Up
                MainActor.assumeIsolated { session.previousFrame() }
                return nil
            }

            // Editing shortcuts (only when editable!)
            let canEdit = MainActor.assumeIsolated { session.canEdit }
            guard canEdit else { return event }

            if flags == .command {
                switch chars {
                case "z":
                    MainActor.assumeIsolated { session.sendCommand(.undo) }
                    return nil
                case "g":
                    MainActor.assumeIsolated { session.sendCommand(.groupSelection) }
                    return nil
                case "]":
                    MainActor.assumeIsolated { session.sendCommand(.bringForward) }
                    return nil
                case "[":
                    MainActor.assumeIsolated { session.sendCommand(.sendBackward) }
                    return nil
                case "d":
                    MainActor.assumeIsolated { session.sendCommand(.duplicateSelection) }
                    return nil
                case "a":
                    MainActor.assumeIsolated { session.sendCommand(.selectAll) }
                    return nil
                case "'":
                    MainActor.assumeIsolated { session.sendCommand(.toggleGrid) }
                    return nil
                default:
                    break
                }
            } else if flags == [.command, .shift] {
                switch chars {
                case "z":
                    MainActor.assumeIsolated { session.sendCommand(.redo) }
                    return nil
                case "g":
                    MainActor.assumeIsolated { session.sendCommand(.ungroupSelection) }
                    return nil
                case "]", "}":
                    MainActor.assumeIsolated { session.sendCommand(.bringToFront) }
                    return nil
                case "[", "{":
                    MainActor.assumeIsolated { session.sendCommand(.sendToBack) }
                    return nil
                default:
                    break
                }
            } else if flags == .option && chars == "s" {
                MainActor.assumeIsolated { session.sendCommand(.toggleSnap) }
                return nil
            } else if flags.isEmpty {
                switch event.keyCode {
                case 51, 117: // Backspace / Forward Delete
                    MainActor.assumeIsolated { session.sendCommand(.deleteSelection) }
                    return nil
                case 53: // Escape clears selection
                    MainActor.assumeIsolated { session.sendCommand(.clearSelection) }
                    return nil
                default:
                    break
                }
                switch chars {
                case "v", "1": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .select)) }; return nil
                case "h": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .hand)) }; return nil
                case "r", "2": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .rectangle)) }; return nil
                case "d", "3": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .diamond)) }; return nil
                case "o", "4": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .ellipse)) }; return nil
                case "a", "5": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .arrow)) }; return nil
                case "l", "6": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .line)) }; return nil
                case "p", "7": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .draw)) }; return nil
                case "t", "8": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .text)) }; return nil
                case "9": MainActor.assumeIsolated { onTriggerImagePicker() }; return nil
                case "f": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .frame)) }; return nil
                case "e", "0": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .eraser)) }; return nil
                case "k": MainActor.assumeIsolated { session.sendCommand(.setTool(tool: .laser)) }; return nil
                case "q":
                    MainActor.assumeIsolated {
                        let locked = session.ui?.toolLocked ?? false
                        session.sendCommand(.setToolLocked(locked: !locked))
                    }
                    return nil
                default:
                    break
                }
            }
            return event
        }
    }
}
#else
private struct WhiteboardActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
