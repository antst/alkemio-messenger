import AlkemioFFI
import CoreGraphics
import Foundation
import ImageIO
import Observation
import SwiftUI

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Transient floating emoji reaction shown on the whiteboard canvas (`BoardEffect.reaction`).
public struct WhiteboardFloatingReaction: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let emoji: String
    public let x: Double
    public let y: Double
    public let senderName: String
    public let color: String

    public init(
        id: UUID = UUID(),
        emoji: String,
        x: Double,
        y: Double,
        senderName: String,
        color: String
    ) {
        self.id = id
        self.emoji = emoji
        self.x = x
        self.y = y
        self.senderName = senderName
        self.color = color
    }
}

/// `@MainActor` session controller for a native Alkemio Whiteboard (`WP-COLLAB-2b` & `WP-COLLAB-3b`).
///
/// - Device-class intent rule (`ADR-0014`): macOS and iPadOS (`userInterfaceIdiom == .pad`) open with
///   `DocumentIntent.edit` (remaining editable even in narrow iPad Split View); iPhone (`userInterfaceIdiom == .phone`)
///   strictly opens with `DocumentIntent.view`.
/// - Pan & zoom live 100% in the local `camera` (`AKDLRenderer.Camera`); viewport notifications
///   to Rust (`setViewport`) are throttled to <= 100 ms so camera motion stays 60/120 fps.
/// - Incremental `takeFrame(sinceRev:)` maintains a retained map of `BoardDrawItem`s and pre-decoded
///   AKDL op streams keyed by `(id, epoch)` so unchanged items are never re-decoded.
/// - Every pull burst re-arms Rust's edge-triggered `DocumentChanged` watch via `defer { try? park() }`.
@MainActor
@Observable
public final class WhiteboardDocumentSession {
    /// Device-class default intent (`ADR-0014`): `.edit` on macOS & iPadOS, strictly `.view` on iPhone.
    public static var defaultDeviceIntent: DocumentIntent {
        #if os(macOS)
        return .edit
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? .edit : .view
        #endif
    }

    public let documentId: String
    public let requestedIntent: DocumentIntent
    public private(set) var sessionId: String?
    public var info: FfiDocumentInfo?
    public var fallbackTitle: String
    public var fallbackUrl: String?

    public var status: CollabStatus
    public var backgroundColor: String = "#ffffff"
    public var sceneBounds: BoardRect?
    public var frames: [BoardFrameInfo] = []
    public var overlay: BoardOverlay?
    public var ui: BoardUiState?
    public var textEdit: BoardTextEditRequest?
    public var activeTextDraft: String = ""
    public var floatingReactions: [WhiteboardFloatingReaction] = []

    /// Minimap state (`WP-COLLAB-4b`).
    public var showMinimap: Bool = false
    public var minimap: BoardMinimap?

    /// Find on Canvas state (`WP-COLLAB-4b`).
    public var isFindVisible: Bool = false
    public var findQuery: String = ""
    public var findHits: [BoardSearchHit] = []
    public var activeFindIndex: Int = 0
    public var highlightedSearchBounds: BoardRect?

    /// Retained scene graph updated incrementally from `BoardFrame` deltas.
    public private(set) var itemsById: [String: BoardDrawItem] = [:]
    public private(set) var itemOrder: [String] = []
    @ObservationIgnored public private(set) var decodedOpsById: [String: (epoch: UInt64, ops: [AKDLOp])] = [:]
    public private(set) var imagesByFileId: [String: CGImage] = [:]
    public private(set) var renderRevision: UInt64 = 0

    /// Local GPU/CoreGraphics camera — updated synchronously on pan/zoom without FFI round-trips.
    public var camera: AKDLRenderer.Camera = .init(offsetX: 0, offsetY: 0, zoom: 1.0)
    public var followedClientId: UInt64?
    public var activeFrameIndex: Int?
    public var hasAppliedInitialFit: Bool = false

    public var isOpening: Bool = false
    public var isClosed: Bool = false
    public var errorMessage: String?
    public var toastMessage: String?

    @ObservationIgnored private var followedCollaboratorLastName: String?
    @ObservationIgnored private var lastPulledRev: UInt64?
    @ObservationIgnored private var ffiSession: FfiBoardSessionProtocol?
    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private var viewportThrottleTask: Task<Void, Never>?
    @ObservationIgnored private var pendingViewportRect: BoardRect?
    @ObservationIgnored private var lastViewportSentAt: Date = .distantPast
    @ObservationIgnored private var pointerThrottleTask: Task<Void, Never>?
    @ObservationIgnored private var pendingPointerPoint: BoardPoint?
    @ObservationIgnored private var lastPointerSentAt: Date = .distantPast
    @ObservationIgnored private var inFlightAssetRequests: Set<String> = []
    @ObservationIgnored private var lastViewportSize: CGSize = CGSize(width: 900, height: 640)

    @ObservationIgnored private let openHandler: (String, DocumentIntent, CollabIdentity) async throws -> FfiBoardSessionProtocol
    @ObservationIgnored private let infoHandler: (String) async throws -> FfiDocumentInfo?
    @ObservationIgnored private let identityProvider: () -> CollabIdentity

    public init(
        documentId: String,
        requestedIntent: DocumentIntent? = nil,
        fallbackTitle: String = ClarityStrings.docKindWhiteboard,
        fallbackUrl: String? = nil,
        info: FfiDocumentInfo? = nil,
        initialStatus: CollabStatus? = nil,
        ffiSession: FfiBoardSessionProtocol? = nil,
        openHandler: @escaping (String, DocumentIntent, CollabIdentity) async throws -> FfiBoardSessionProtocol,
        infoHandler: @escaping (String) async throws -> FfiDocumentInfo?,
        identityProvider: @escaping () -> CollabIdentity
    ) {
        let resolvedIntent = requestedIntent ?? Self.defaultDeviceIntent
        self.documentId = documentId
        self.requestedIntent = resolvedIntent
        self.fallbackTitle = fallbackTitle
        self.fallbackUrl = fallbackUrl
        self.info = info
        self.status = initialStatus ?? CollabStatus(
            phase: .connecting,
            save: .saved,
            banner: nil,
            editable: resolvedIntent == .edit,
            viewOnly: resolvedIntent == .view,
            hasUnsavedEdits: false,
            users: 0
        )
        self.ffiSession = ffiSession
        self.sessionId = ffiSession?.sessionId()
        self.openHandler = openHandler
        self.infoHandler = infoHandler
        self.identityProvider = identityProvider
    }

    // MARK: - Derived UI State

    /// True iff this device class requested `.edit` AND the server admitted editable access.
    public var canEdit: Bool {
        requestedIntent == .edit && !status.viewOnly && status.editable
    }

    /// True on iPhone (`requestedIntent == .view`), showing the phone-only view banner.
    public var isPhoneViewOnly: Bool {
        requestedIntent == .view
    }

    public var activeTool: BoardTool {
        ui?.tool ?? .select
    }

    public var isDrawingToolActive: Bool {
        switch activeTool {
        case .rectangle, .diamond, .ellipse, .arrow, .line, .draw, .text, .frame:
            return true
        case .select, .hand, .eraser, .laser:
            return false
        }
    }

    /// Contextual Style Inspector appears ONLY when editable AND elements are selected or a drawing tool is active.
    public var shouldShowStyleInspector: Bool {
        canEdit && ((ui?.selectionCount ?? 0) > 0 || isDrawingToolActive)
    }

    // MARK: - Authoritative Selection Metadata (owned by Rust `BoardUiState`)

    public var selectedIds: [String] { ui?.selectedIds ?? [] }
    public var selectedImageId: String? { ui?.selectedImageId }
    public var selectedImageCrop: BoardImageCrop? { ui?.selectedImageCrop }
    public var selectedElbowId: String? { ui?.selectedElbowId }
    public var selectedElbowInteriorSegments: [UInt64] { ui?.selectedElbowInteriorSegments ?? [] }
    public var selectedElbowPinnedSegments: [UInt64] { ui?.selectedElbowPinnedSegments ?? [] }

    /// Resolves natural pixel dimensions for the selected image from authoritative `selectedImageCrop`,
    /// decoded `CGImage` cache, or element bounds fallback.
    public func selectedImageNaturalSize(for elementId: String) -> CGSize {
        if let crop = ui?.selectedImageCrop, crop.naturalWidth > 0, crop.naturalHeight > 0 {
            return CGSize(width: crop.naturalWidth, height: crop.naturalHeight)
        }
        if let ops = decodedOpsById[elementId]?.ops {
            for op in ops {
                if case let .image(fileId, _, _, _, _) = op, let img = imagesByFileId[fileId],
                   img.width > 0, img.height > 0
                {
                    return CGSize(width: Double(img.width), height: Double(img.height))
                }
            }
        }
        if let item = itemsById[elementId], item.width > 0, item.height > 0 {
            return CGSize(width: item.width, height: item.height)
        }
        return CGSize(width: 320, height: 240)
    }

    /// Current local camera expressed in Rust's `BoardCamera` wire type (origin = top-left scene coord).
    public var boardCamera: BoardCamera {
        let topLeft = camera.viewToScene(.zero)
        return BoardCamera(
            origin: BoardPoint(x: topLeft.x, y: topLeft.y),
            zoom: camera.zoom
        )
    }

    public var displayTitle: String {
        let title = info?.card.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !title.isEmpty { return title }
        return fallbackTitle.isEmpty ? ClarityStrings.docKindWhiteboard : fallbackTitle
    }

    public var contextLine: String {
        if let ctx = info?.card.context, !ctx.isEmpty {
            return "\(ClarityStrings.docKindWhiteboard) · \(ctx)"
        }
        return ClarityStrings.docKindWhiteboard
    }

    public var browserUrl: URL? {
        let raw = info?.card.url ?? fallbackUrl
        guard let raw, let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    public var activeBanner: MemoBannerPresentation? {
        guard let banner = status.banner else { return nil }
        return MemoDocumentSession.bannerPresentation(for: banner)
    }

    /// Calm header status pill mirroring `MemoDocumentSession.statusPill` verbatim:
    /// - Only `status.viewOnly` (or phone device class) shows `"View only"`.
    /// - Unsaveable error banners show `"Can't save"` even when Rust sets `phase = .ended, editable = false`.
    /// - `Live + (.saved | .saving | .unconfirmed)` stays calmly on `"Saved"`.
    public var statusPill: MemoStatusPillPresentation {
        if status.viewOnly || isPhoneViewOnly {
            return MemoStatusPillPresentation(
                label: ClarityStrings.boardViewOnly,
                icon: .docViewOnly,
                tone: .info
            )
        }
        switch status.banner {
        case .editsNotSaved, .sizeLimit, .contentRefused, .accessChangedWithLocalEdits, .documentDeleted, .unavailable:
            return MemoStatusPillPresentation(
                label: ClarityStrings.docStatusProblem,
                icon: .docSaveDelayed,
                tone: .danger
            )
        default:
            break
        }
        switch status.phase {
        case .connecting:
            return MemoStatusPillPresentation(
                label: ClarityStrings.docStatusConnecting,
                icon: .docSaving,
                tone: .info
            )
        case .loading:
            return MemoStatusPillPresentation(
                label: ClarityStrings.docStatusLoading,
                icon: .docSaving,
                tone: .info
            )
        case .reconnecting:
            return MemoStatusPillPresentation(
                label: ClarityStrings.docStatusReconnecting,
                icon: .docOffline,
                tone: .warning
            )
        case .offline:
            return MemoStatusPillPresentation(
                label: ClarityStrings.docStatusOffline,
                icon: .docOffline,
                tone: .warning
            )
        case .live:
            switch status.save {
            case .saved, .saving, .unconfirmed:
                return MemoStatusPillPresentation(
                    label: ClarityStrings.docStatusSaved,
                    icon: .docSaved,
                    tone: .info
                )
            case .delayed:
                return MemoStatusPillPresentation(
                    label: ClarityStrings.docStatusSaveDelayed,
                    icon: .docSaveDelayed,
                    tone: .warning
                )
            }
        case .draining:
            switch status.save {
            case .delayed:
                return MemoStatusPillPresentation(
                    label: ClarityStrings.docStatusSaveDelayed,
                    icon: .docSaveDelayed,
                    tone: .warning
                )
            case .saving where status.hasUnsavedEdits, .unconfirmed where status.hasUnsavedEdits:
                return MemoStatusPillPresentation(
                    label: ClarityStrings.docStatusSaving,
                    icon: .docSaving,
                    tone: .info
                )
            default:
                return MemoStatusPillPresentation(
                    label: ClarityStrings.docStatusSaved,
                    icon: .docSaved,
                    tone: .info
                )
            }
        case .ended, .closed:
            switch status.save {
            case .delayed:
                return MemoStatusPillPresentation(
                    label: ClarityStrings.docStatusSaveDelayed,
                    icon: .docSaveDelayed,
                    tone: .warning
                )
            case .saved, .saving, .unconfirmed:
                return MemoStatusPillPresentation(
                    label: ClarityStrings.docStatusSaved,
                    icon: .docSaved,
                    tone: .info
                )
            }
        }
    }

    /// Instant close with background drain is the default; confirm ONLY on unsaveable error states.
    /// Does NOT gate on `canEdit` because Rust transitions unsaveable sessions to `phase = .ended, editable = false`.
    public var requiresCloseConfirmation: Bool {
        guard !isPhoneViewOnly && status.hasUnsavedEdits else { return false }
        switch status.banner {
        case .editsNotSaved, .sizeLimit, .contentRefused, .accessChangedWithLocalEdits:
            return true
        default:
            return false
        }
    }

    public var followedCollaboratorName: String? {
        guard let fid = followedClientId else { return nil }
        return overlay?.cursors.first(where: { $0.clientId == fid })?.displayName ?? followedCollaboratorLastName
    }

    // MARK: - Lifecycle

    public func ensureOpened() {
        if ffiSession != nil || isOpening || isClosed { return }
        isOpening = true
        errorMessage = nil
        openTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isOpening = false }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let resolved = try? await self.infoHandler(self.documentId), !self.isClosed {
                    self.info = resolved
                }
            }
            do {
                let identity = self.identityProvider()
                let session = try await self.openHandler(self.documentId, self.requestedIntent, identity)
                guard !self.isClosed else {
                    try? session.closeWindow()
                    return
                }
                self.ffiSession = session
                self.sessionId = session.sessionId()
                self.refreshFromSession(full: true)
            } catch {
                self.errorMessage = UserFacingError.message(for: error)
                self.status = CollabStatus(
                    phase: .ended,
                    save: .unconfirmed,
                    banner: .unavailable,
                    editable: false,
                    viewOnly: true,
                    hasUnsavedEdits: false,
                    users: 0
                )
            }
        }
    }

    /// Pulls latest status & incremental (or full) `BoardFrame` from Rust, updates retained items &
    /// decoded AKDL cache, triggers asset fetches, and ALWAYS re-arms `DocumentChanged` via `park()`.
    public func refreshFromSession(full: Bool = false) {
        guard let ffiSession else { return }
        defer { try? ffiSession.park() }
        do {
            status = try ffiSession.status()
            let frame = try ffiSession.takeFrame(sinceRev: full ? nil : lastPulledRev)
            applyFrame(frame)
        } catch {
            // If incremental pull failed, try a full frame pull once.
            if !full, let frame = try? ffiSession.takeFrame(sinceRev: nil) {
                applyFrame(frame)
            }
        }
    }

    public func applyFrame(_ frame: BoardFrame) {
        lastPulledRev = frame.rev
        if frame.full {
            itemsById.removeAll()
            decodedOpsById.removeAll()
            itemOrder.removeAll()
        }
        for removedId in frame.removes {
            itemsById.removeValue(forKey: removedId)
            decodedOpsById.removeValue(forKey: removedId)
        }
        for item in frame.upserts {
            itemsById[item.id] = item
            let cached = decodedOpsById[item.id]
            if cached == nil || cached?.epoch != item.epoch {
                if let stream = try? AKDLDecoder.decode(item.ops) {
                    decodedOpsById[item.id] = (epoch: item.epoch, ops: stream.ops)
                } else {
                    decodedOpsById[item.id] = (epoch: item.epoch, ops: [])
                }
            }
        }
        if let newOrder = frame.order {
            itemOrder = newOrder
        } else if frame.full {
            itemOrder = frame.upserts.map(\.id)
        } else if !frame.removes.isEmpty {
            let removed = Set(frame.removes)
            itemOrder.removeAll { removed.contains($0) }
        }

        if !frame.backgroundColor.isEmpty {
            backgroundColor = frame.backgroundColor
        }
        sceneBounds = frame.sceneBounds
        frames = frame.frames
        if let nextOverlay = frame.overlay {
            overlay = nextOverlay
        } else if frame.full {
            overlay = nil
        }
        if let nextUi = frame.ui {
            ui = nextUi
        }
        let previousEditId = textEdit?.elementId
        if let nextEdit = frame.textEdit {
            if nextEdit.elementId != previousEditId {
                activeTextDraft = nextEdit.text
            }
            textEdit = nextEdit
        } else {
            textEdit = nil
            activeTextDraft = ""
        }

        // Update cached followed peer name, or clear follow & show Follow Ended notice if peer left.
        if let fid = followedClientId {
            if let cursor = frame.overlay?.cursors.first(where: { $0.clientId == fid }) {
                if !cursor.displayName.isEmpty {
                    followedCollaboratorLastName = cursor.displayName
                }
            } else if frame.overlay != nil {
                let departedName = followedCollaboratorLastName ?? ClarityStrings.docKindWhiteboard
                followedClientId = nil
                followedCollaboratorLastName = nil
                try? ffiSession?.follow(id: nil)
                showTransientToast(
                    ClarityStrings.boardFollowEnded.replacingOccurrences(of: "{name}", with: departedName)
                )
            }
        }

        if let req = frame.cameraRequest {
            switch req {
            case let .fitRect(rect):
                fitCamera(to: rect, viewportSize: lastViewportSize)
                hasAppliedInitialFit = true
            }
        } else if !hasAppliedInitialFit, let bounds = frame.sceneBounds, bounds.width > 0, bounds.height > 0 {
            fitCamera(to: bounds, viewportSize: lastViewportSize)
            hasAppliedInitialFit = true
        }

        for effect in frame.effects {
            switch effect {
            case let .reaction(emoji, x, y, senderName, color):
                let reaction = WhiteboardFloatingReaction(
                    emoji: emoji,
                    x: x,
                    y: y,
                    senderName: senderName,
                    color: color
                )
                floatingReactions.append(reaction)
                let reactionId = reaction.id
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    self?.floatingReactions.removeAll { $0.id == reactionId }
                }
            case .timerChanged:
                break
            }
        }

        if !frame.assetRequests.isEmpty {
            resolveAssets(frame.assetRequests)
        }

        if showMinimap {
            refreshMinimap()
        }

        renderRevision &+= 1
    }

    // MARK: - Minimap, Find on Canvas, Image Crop & Elbow Pinning (WP-COLLAB-4b)

    public func toggleMinimap() {
        showMinimap.toggle()
        if showMinimap {
            refreshMinimap()
        }
    }

    public func refreshMinimap() {
        guard let ffiSession else { return }
        if let next = try? ffiSession.minimap() {
            minimap = next
        }
    }

    /// Smoothly pans local camera so `point` (scene coords) is centered in the viewport.
    public func panCameraCenter(toScenePoint point: BoardPoint, viewportSize: CGSize? = nil) {
        let size = viewportSize ?? lastViewportSize
        camera = AKDLRenderer.Camera(
            offsetX: size.width * 0.5 - point.x * camera.zoom,
            offsetY: size.height * 0.5 - point.y * camera.zoom,
            zoom: camera.zoom
        )
        if followedClientId != nil {
            stopFollowing()
        }
        scheduleViewportReport(viewportSize: size)
    }

    public func openFind() {
        isFindVisible = true
        if !findQuery.isEmpty {
            updateFindQuery(findQuery)
        }
    }

    public func closeFind() {
        isFindVisible = false
        highlightedSearchBounds = nil
    }

    public func updateFindQuery(_ query: String) {
        findQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let ffiSession else {
            findHits = []
            activeFindIndex = 0
            highlightedSearchBounds = nil
            return
        }
        let hits = (try? ffiSession.findText(query: trimmed)) ?? []
        findHits = hits
        activeFindIndex = 0
        if let first = hits.first {
            highlightedSearchBounds = first.bounds
            fitElement(id: first.elementId)
        } else {
            highlightedSearchBounds = nil
        }
    }

    public func nextFindHit() {
        guard !findHits.isEmpty else { return }
        activeFindIndex = (activeFindIndex + 1) % findHits.count
        let hit = findHits[activeFindIndex]
        highlightedSearchBounds = hit.bounds
        fitElement(id: hit.elementId)
    }

    public func previousFindHit() {
        guard !findHits.isEmpty else { return }
        activeFindIndex = (activeFindIndex - 1 + findHits.count) % findHits.count
        let hit = findHits[activeFindIndex]
        highlightedSearchBounds = hit.bounds
        fitElement(id: hit.elementId)
    }

    public func fitElement(id: String) {
        if followedClientId != nil {
            stopFollowing()
        }
        try? ffiSession?.fitElement(id: id)
        refreshFromSession()
    }

    public func fitToSelection(viewportSize: CGSize? = nil) {
        guard let bounds = overlay?.selectionBox?.bounds, bounds.width > 0, bounds.height > 0 else { return }
        if followedClientId != nil {
            stopFollowing()
        }
        fitCamera(to: bounds, viewportSize: viewportSize ?? lastViewportSize)
    }

    public func setImageCrop(elementId: String, crop: BoardImageCrop?) {
        sendCommand(.setImageCrop(elementId: elementId, crop: crop))
    }

    public func pinElbowSegment(elementId: String, segmentIndex: UInt64, pinned: Bool) {
        sendCommand(.pinElbowSegment(elementId: elementId, segmentIndex: segmentIndex, pinned: pinned))
    }

    /// Pins the middle valid interior segment (`>= 2`) of the currently selected elbow arrow.
    public func pinMiddleElbowSegment() {
        guard let elbowId = selectedElbowId, !selectedElbowInteriorSegments.isEmpty else { return }
        let midIdx = selectedElbowInteriorSegments[selectedElbowInteriorSegments.count / 2]
        pinElbowSegment(elementId: elbowId, segmentIndex: midIdx, pinned: true)
    }

    /// Unpins EVERY currently pinned interior segment of the selected elbow arrow, re-reading
    /// `selectedElbowPinnedSegments.first` after each refresh because Rust reroutes and re-indexes
    /// remaining segments after each unpin.
    public func resetElbowPins() {
        guard let elbowId = selectedElbowId, let ffiSession else { return }
        let maxPasses = selectedElbowPinnedSegments.count
        guard maxPasses > 0 else { return }
        for _ in 0..<maxPasses {
            guard let nextIdx = selectedElbowPinnedSegments.first else { break }
            do {
                try ffiSession.command(
                    command: .pinElbowSegment(elementId: elbowId, segmentIndex: nextIdx, pinned: false)
                )
            } catch {
                showTransientToast(UserFacingError.message(for: error))
                refreshFromSession()
                break
            }
            refreshFromSession()
        }
    }

    // MARK: - Interactive Editing (Pointer Batch, Commands, Text, Images, Reactions & Timer)

    public func sendPointerBatch(_ samples: [BoardPointerSample]) {
        guard !samples.isEmpty, let ffiSession else { return }
        let isTerminationBatch = samples.allSatisfy { $0.phase == .up || $0.phase == .cancel }
        guard canEdit || isTerminationBatch else { return }
        if samples.contains(where: { $0.phase == .down }) {
            commitOrCancelActiveTextEditIfNeeded()
            if followedClientId != nil {
                stopFollowing()
            }
        }
        try? ffiSession.pointerBatch(samples: samples, camera: boardCamera)
        refreshFromSession()
    }

    /// Commits in-progress inline text draft if modified, or cancels if unchanged, before starting
    /// a new canvas interaction or closing/losing focus. When `expectedElementId` is provided,
    /// ignores stale focus-loss callbacks if a newer text edit is already active.
    public func commitOrCancelActiveTextEditIfNeeded(forElementId expectedElementId: String? = nil) {
        guard let current = textEdit else { return }
        if let expectedElementId, current.elementId != expectedElementId {
            return
        }
        let draft = activeTextDraft
        textEdit = nil
        activeTextDraft = ""
        if draft != current.text {
            commitTextEdit(elementId: current.elementId, text: draft)
        } else {
            cancelTextEdit()
        }
    }

    /// Sends one hover sample after local camera zoom ends so Rust's screen-space handle hit-test stays synced.
    public func syncCameraHover(viewPoint: CGPoint? = nil) {
        guard canEdit, let ffiSession else { return }
        let pt = viewPoint ?? CGPoint(x: lastViewportSize.width * 0.5, y: lastViewportSize.height * 0.5)
        let sample = BoardPointerSample(
            position: BoardPoint(x: pt.x, y: pt.y),
            phase: .hover,
            device: .mouse,
            modifiers: BoardModifiers(shift: false, alt: false, control: false),
            pressure: 0,
            predicted: false,
            clickCount: 0
        )
        try? ffiSession.pointerBatch(samples: [sample], camera: boardCamera)
    }

    public func sendCommand(_ command: BoardCommand) {
        guard canEdit, let ffiSession else { return }
        do {
            try ffiSession.command(command: command)
        } catch {
            showTransientToast(UserFacingError.message(for: error))
        }
        refreshFromSession()
    }

    public func commitTextEdit(elementId: String, text: String) {
        sendCommand(.commitTextEdit(elementId: elementId, text: text))
    }

    public func cancelTextEdit() {
        sendCommand(.cancelTextEdit)
    }

    public func sendReaction(emoji: String, scenePoint: BoardPoint? = nil) {
        guard let ffiSession else { return }
        let pt: BoardPoint
        if let scenePoint {
            pt = scenePoint
        } else {
            let vis = camera.visibleSceneRect(viewSize: lastViewportSize)
            pt = BoardPoint(x: vis.midX, y: vis.midY)
        }
        try? ffiSession.sendReaction(emoji: emoji, x: pt.x, y: pt.y)
        refreshFromSession()
    }

    public func startTimer(durationSecs: UInt32) {
        guard let ffiSession else { return }
        try? ffiSession.startTimer(durationSecs: durationSecs)
        refreshFromSession()
    }

    public func cancelTimer() {
        guard let ffiSession else { return }
        try? ffiSession.cancelTimer()
        refreshFromSession()
    }

    public func uploadBoardImage(
        filename: String,
        mimeType: String,
        data: Data,
        width: Double,
        height: Double,
        at scenePoint: BoardPoint? = nil
    ) async -> String? {
        guard canEdit, let ffiSession else { return nil }
        let vis = camera.visibleSceneRect(viewSize: lastViewportSize)
        let targetW = max(24, min(width, 480))
        let scale = width > 0 ? targetW / width : 1.0
        let targetH = max(24, height * scale)
        let origin = scenePoint ?? BoardPoint(x: vis.midX - targetW * 0.5, y: vis.midY - targetH * 0.5)
        let input = BoardImageUpload(
            filename: filename,
            mimeType: mimeType,
            bytes: data,
            x: origin.x,
            y: origin.y,
            width: targetW,
            height: targetH
        )
        do {
            let elementId = try await ffiSession.uploadBoardImage(input: input)
            refreshFromSession()
            return elementId
        } catch {
            showTransientToast(ClarityStrings.boardImageFailed)
            return nil
        }
    }

    public func exportExcalidrawJson() async -> String? {
        guard let ffiSession else { return nil }
        do {
            return try await ffiSession.exportExcalidrawJson()
        } catch {
            showTransientToast(ClarityStrings.docExportFailed)
            return nil
        }
    }

    // MARK: - Asset Resolution (Off-Main-Thread Decode)

    private func resolveAssets(_ requests: [BoardAssetRequest]) {
        guard let ffiSession else { return }
        let preferredSize: BoardImageSize = camera.zoom >= 1.25 ? .screen : .card
        for req in requests {
            let key = "\(req.fileId):\(req.storageId)"
            guard imagesByFileId[req.fileId] == nil, !inFlightAssetRequests.contains(key) else { continue }
            inFlightAssetRequests.insert(key)
            let targetSize = req.size == .original ? .original : preferredSize
            let storageId = req.storageId
            let fileId = req.fileId
            let sessionRef = ffiSession
            Task { @MainActor [weak self] in
                let decoded: CGImage? = await Task.detached(priority: .utility) {
                    guard let localPath = try? await sessionRef.resolveAsset(storageId: storageId, size: targetSize) else {
                        return nil
                    }
                    return Self.decodeImage(atPath: localPath)
                }.value
                guard let self, !self.isClosed else { return }
                self.inFlightAssetRequests.remove(key)
                if let decoded {
                    self.imagesByFileId[fileId] = decoded
                    self.renderRevision &+= 1
                }
            }
        }
    }

    private nonisolated static func decodeImage(atPath path: String) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        {
            return image
        }
        #if os(macOS)
        // Fallback for vector assets (e.g. `.svg`) not decoded directly by ImageIO.
        if let nsImage = NSImage(contentsOf: url),
           let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        {
            return cgImage
        }
        #endif
        return nil
    }

    // MARK: - Local Camera & Viewport Throttling

    public func updateViewportSize(_ size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }
        let wasDefault = !hasAppliedInitialFit
        lastViewportSize = size
        if wasDefault, let bounds = sceneBounds, bounds.width > 0, bounds.height > 0 {
            fitCamera(to: bounds, viewportSize: size)
            hasAppliedInitialFit = true
        }
    }

    public func fitCamera(to rect: BoardRect, viewportSize: CGSize, padding: CGFloat = 48) {
        let w = max(1, viewportSize.width - padding * 2)
        let h = max(1, viewportSize.height - padding * 2)
        let rw = max(1, rect.width)
        let rh = max(1, rect.height)
        let zoom = min(max(min(w / rw, h / rh), 0.1), 4.0)
        let cx = rect.x + rw * 0.5
        let cy = rect.y + rh * 0.5
        camera = AKDLRenderer.Camera(
            offsetX: viewportSize.width * 0.5 - cx * zoom,
            offsetY: viewportSize.height * 0.5 - cy * zoom,
            zoom: zoom
        )
        scheduleViewportReport(viewportSize: viewportSize)
    }

    public func fitToScene(viewportSize: CGSize? = nil) {
        if followedClientId != nil {
            stopFollowing()
        }
        let resolvedSize: CGSize = {
            if let s = viewportSize, s.width > 10, s.height > 10 {
                return s
            }
            return lastViewportSize
        }()
        if let bounds = sceneBounds, bounds.width > 0, bounds.height > 0 {
            fitCamera(to: bounds, viewportSize: resolvedSize)
            return
        }
        if let localBounds = computedItemsBounds(), localBounds.width > 0, localBounds.height > 0 {
            fitCamera(to: localBounds, viewportSize: resolvedSize)
        }
        try? ffiSession?.fitScene()
        refreshFromSession()
    }

    private func computedItemsBounds() -> BoardRect? {
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity
        for item in itemsById.values {
            let b = item.bounds
            let x1 = b.x
            let y1 = b.y
            let x2 = b.x + max(1.0, b.width)
            let y2 = b.y + max(1.0, b.height)
            minX = min(minX, x1)
            minY = min(minY, y1)
            maxX = max(maxX, x2)
            maxY = max(maxY, y2)
        }
        guard minX.isFinite, minY.isFinite, maxX > minX, maxY > minY else {
            return nil
        }
        return BoardRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public func fitToFrame(_ frame: BoardFrameInfo, viewportSize: CGSize? = nil) {
        if followedClientId != nil {
            stopFollowing()
        }
        let size = viewportSize ?? lastViewportSize
        activeFrameIndex = frames.firstIndex(where: { $0.id == frame.id })
        fitCamera(
            to: BoardRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height),
            viewportSize: size
        )
        try? ffiSession?.fitFrame(id: frame.id)
    }

    public func nextFrame(viewportSize: CGSize? = nil) {
        guard !frames.isEmpty else { return }
        let next = ((activeFrameIndex ?? -1) + 1) % frames.count
        fitToFrame(frames[next], viewportSize: viewportSize)
    }

    public func previousFrame(viewportSize: CGSize? = nil) {
        guard !frames.isEmpty else { return }
        let prev = ((activeFrameIndex ?? 0) - 1 + frames.count) % frames.count
        fitToFrame(frames[prev], viewportSize: viewportSize)
    }

    public func zoomBy(factor: Double, anchor: CGPoint? = nil, viewportSize: CGSize? = nil) {
        let size = viewportSize ?? lastViewportSize
        let pivot = anchor ?? CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let sceneBefore = camera.viewToScene(pivot)
        let newZoom = min(max(camera.zoom * factor, 0.1), 8.0)
        camera = AKDLRenderer.Camera(
            offsetX: pivot.x - sceneBefore.x * newZoom,
            offsetY: pivot.y - sceneBefore.y * newZoom,
            zoom: newZoom
        )
        if followedClientId != nil {
            stopFollowing()
        }
        scheduleViewportReport(viewportSize: size)
    }

    public func resetZoom(viewportSize: CGSize? = nil) {
        if followedClientId != nil {
            stopFollowing()
        }
        let size = viewportSize ?? lastViewportSize
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let sceneCenter = camera.viewToScene(center)
        camera = AKDLRenderer.Camera(
            offsetX: center.x - sceneCenter.x,
            offsetY: center.y - sceneCenter.y,
            zoom: 1.0
        )
        scheduleViewportReport(viewportSize: size)
    }

    public func panBy(deltaX: Double, deltaY: Double, viewportSize: CGSize? = nil) {
        camera.offsetX += deltaX
        camera.offsetY += deltaY
        if followedClientId != nil {
            stopFollowing()
        }
        scheduleViewportReport(viewportSize: viewportSize ?? lastViewportSize)
    }

    public func isContentOffscreen(viewportSize: CGSize) -> Bool {
        guard let bounds = sceneBounds, bounds.width > 0, bounds.height > 0 else { return false }
        let visible = camera.visibleSceneRect(viewSize: viewportSize)
        let scene = CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height)
        return !visible.intersects(scene)
    }

    private func scheduleViewportReport(viewportSize: CGSize) {
        let vis = camera.visibleSceneRect(viewSize: viewportSize)
        let rect = BoardRect(x: vis.minX, y: vis.minY, width: vis.width, height: vis.height)
        pendingViewportRect = rect

        let elapsed = Date().timeIntervalSince(lastViewportSentAt)
        if elapsed >= 0.10 {
            lastViewportSentAt = Date()
            try? ffiSession?.setViewport(rect: rect)
            pendingViewportRect = nil
            return
        }
        guard viewportThrottleTask == nil else { return }
        viewportThrottleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard let self, !self.isClosed else { return }
            self.viewportThrottleTask = nil
            if let pending = self.pendingViewportRect {
                self.pendingViewportRect = nil
                self.lastViewportSentAt = Date()
                try? self.ffiSession?.setViewport(rect: pending)
            }
        }
    }

    // MARK: - Presence, Follow & Exports

    public func follow(clientId: UInt64?) {
        followedClientId = clientId
        if let clientId {
            followedCollaboratorLastName = overlay?.cursors.first(where: { $0.clientId == clientId })?.displayName
        } else {
            followedCollaboratorLastName = nil
        }
        try? ffiSession?.follow(id: clientId)
        refreshFromSession()
    }

    public func stopFollowing() {
        follow(clientId: nil)
    }

    /// Sends hover pointer updates throttled to <= 50 ms WITH a trailing send so the final resting
    /// cursor position is always delivered. Passing `nil` clears the pointer immediately.
    public func updatePointer(scenePoint: BoardPoint?) {
        if let scenePoint {
            let now = Date()
            if now.timeIntervalSince(lastPointerSentAt) >= 0.05 {
                lastPointerSentAt = now
                pendingPointerPoint = nil
                try? ffiSession?.setPointer(point: scenePoint, button: .up, tool: .pointer)
                return
            }
            pendingPointerPoint = scenePoint
            guard pointerThrottleTask == nil else { return }
            pointerThrottleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard let self, !self.isClosed else { return }
                self.pointerThrottleTask = nil
                if let pending = self.pendingPointerPoint {
                    self.pendingPointerPoint = nil
                    self.lastPointerSentAt = Date()
                    try? self.ffiSession?.setPointer(point: pending, button: .up, tool: .pointer)
                }
            }
        } else {
            pointerThrottleTask?.cancel()
            pointerThrottleTask = nil
            pendingPointerPoint = nil
            lastPointerSentAt = .distantPast
            try? ffiSession?.setPointer(point: nil, button: .up, tool: .pointer)
        }
    }

    private func showTransientToast(_ message: String) {
        toastMessage = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard let self, self.toastMessage == message else { return }
            self.toastMessage = nil
        }
    }

    public func exportSvg(frameId: String? = nil) -> String? {
        guard let ffiSession else { return nil }
        do {
            return try ffiSession.exportSvg(id: frameId)
        } catch {
            showTransientToast(ClarityStrings.docExportFailed)
            return nil
        }
    }

    public func exportPdf(frameId: String? = nil) async -> Data? {
        guard let ffiSession else { return nil }
        do {
            return try await ffiSession.exportPdf(id: frameId)
        } catch {
            showTransientToast(ClarityStrings.docExportFailed)
            return nil
        }
    }

    public func retry() {
        guard let ffiSession else { return }
        do {
            try ffiSession.retry()
        } catch {
            showTransientToast(UserFacingError.message(for: error))
        }
        refreshFromSession(full: true)
    }

    public func discardLocalEdits() {
        guard let ffiSession else { return }
        do {
            try ffiSession.discardLocalEdits()
        } catch {
            showTransientToast(UserFacingError.message(for: error))
        }
        refreshFromSession(full: true)
    }

    public func reloadSaved() {
        guard let ffiSession else { return }
        do {
            try ffiSession.reloadSaved()
        } catch {
            showTransientToast(UserFacingError.message(for: error))
        }
        refreshFromSession(full: true)
    }

    public func closeWindowNow() {
        guard !isClosed else { return }
        isClosed = true
        openTask?.cancel()
        openTask = nil
        viewportThrottleTask?.cancel()
        viewportThrottleTask = nil
        pointerThrottleTask?.cancel()
        pointerThrottleTask = nil
        try? ffiSession?.closeWindow()
        ffiSession = nil
    }
}
