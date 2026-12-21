import AlkemioFFI
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

/// Ephemeral floating emoji reaction overlay item (`BoardEffect.reaction`).
public struct WhiteboardFloatingReaction: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let emoji: String
    public let x: Double
    public let y: Double
    public let senderName: String
    public let color: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        emoji: String,
        x: Double,
        y: Double,
        senderName: String,
        color: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.emoji = emoji
        self.x = x
        self.y = y
        self.senderName = senderName
        self.color = color
        self.createdAt = createdAt
    }
}

/// Unified `@MainActor @Observable` session controller for a native read-only Whiteboard viewer
/// (`WP-COLLAB-2b`).
///
/// Design invariants:
/// - Pan & zoom live 100% in the local `camera` (`AKDLRenderer.Camera`); viewport notifications
///   to Rust (`setViewport`) are throttled to <= 100 ms so camera motion stays 60/120 fps.
/// - Incremental `takeFrame(sinceRev:)` maintains a retained map of `BoardDrawItem`s and pre-decoded
///   AKDL op streams keyed by `(id, epoch)` so unchanged items are never re-decoded.
/// - Every pull burst re-arms Rust's edge-triggered `DocumentChanged` watch via `defer { try? park() }`.
@MainActor
@Observable
public final class WhiteboardDocumentSession {
    public let documentId: String
    public private(set) var sessionId: String?
    public var info: FfiDocumentInfo?
    public var fallbackTitle: String
    public var fallbackUrl: String?

    public var status: CollabStatus
    public var backgroundColor: String = "#ffffff"
    public var sceneBounds: BoardRect?
    public var frames: [BoardFrameInfo] = []
    public var overlay: BoardOverlay?
    public var floatingReactions: [WhiteboardFloatingReaction] = []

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

    @ObservationIgnored private var lastPulledRev: UInt64?
    @ObservationIgnored private var ffiSession: FfiBoardSessionProtocol?
    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private var viewportThrottleTask: Task<Void, Never>?
    @ObservationIgnored private var pendingViewportRect: BoardRect?
    @ObservationIgnored private var lastViewportSentAt: Date = .distantPast
    @ObservationIgnored private var lastPointerSentAt: Date = .distantPast
    @ObservationIgnored private var inFlightAssetRequests: Set<String> = []
    @ObservationIgnored private var lastViewportSize: CGSize = CGSize(width: 900, height: 640)

    @ObservationIgnored private let openHandler: (String, DocumentIntent, CollabIdentity) async throws -> FfiBoardSessionProtocol
    @ObservationIgnored private let infoHandler: (String) async throws -> FfiDocumentInfo?
    @ObservationIgnored private let identityProvider: () -> CollabIdentity

    public init(
        documentId: String,
        fallbackTitle: String = ClarityStrings.docKindWhiteboard,
        fallbackUrl: String? = nil,
        info: FfiDocumentInfo? = nil,
        initialStatus: CollabStatus = CollabStatus(
            phase: .connecting,
            save: .unconfirmed,
            banner: nil,
            editable: false,
            viewOnly: true,
            hasUnsavedEdits: false,
            users: 0
        ),
        ffiSession: FfiBoardSessionProtocol? = nil,
        openHandler: @escaping (String, DocumentIntent, CollabIdentity) async throws -> FfiBoardSessionProtocol,
        infoHandler: @escaping (String) async throws -> FfiDocumentInfo?,
        identityProvider: @escaping () -> CollabIdentity
    ) {
        self.documentId = documentId
        self.fallbackTitle = fallbackTitle
        self.fallbackUrl = fallbackUrl
        self.info = info
        self.status = initialStatus
        self.ffiSession = ffiSession
        self.sessionId = ffiSession?.sessionId()
        self.openHandler = openHandler
        self.infoHandler = infoHandler
        self.identityProvider = identityProvider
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

    public var followedCollaboratorName: String? {
        guard let fid = followedClientId else { return nil }
        return overlay?.cursors.first(where: { $0.clientId == fid })?.displayName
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
                let session = try await self.openHandler(self.documentId, .view, identity)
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
        overlay = frame.overlay

        // Clear follow & show Follow Ended notice if followed user disconnected
        if let fid = followedClientId,
           let cursors = frame.overlay?.cursors,
           !cursors.contains(where: { $0.clientId == fid })
        {
            followedClientId = nil
            try? ffiSession?.follow(id: nil)
            showTransientToast(ClarityStrings.boardFollowEnded)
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

        renderRevision &+= 1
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
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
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
        let size = viewportSize ?? lastViewportSize
        if let bounds = sceneBounds, bounds.width > 0, bounds.height > 0 {
            fitCamera(to: bounds, viewportSize: size)
        } else {
            try? ffiSession?.fitScene()
        }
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
        try? ffiSession?.follow(id: clientId)
        refreshFromSession()
    }

    public func stopFollowing() {
        follow(clientId: nil)
    }

    public func updatePointer(scenePoint: BoardPoint?) {
        if let scenePoint {
            let now = Date()
            guard now.timeIntervalSince(lastPointerSentAt) >= 0.05 else { return }
            lastPointerSentAt = now
            try? ffiSession?.setPointer(point: scenePoint, button: .up, tool: .pointer)
        } else {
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
            toastMessage = ClarityStrings.docExportFailed
            return nil
        }
    }

    public func exportPdf(frameId: String? = nil) async -> Data? {
        guard let ffiSession else { return nil }
        do {
            return try await ffiSession.exportPdf(id: frameId)
        } catch {
            toastMessage = ClarityStrings.docExportFailed
            return nil
        }
    }

    public func retry() {
        try? ffiSession?.retry()
        refreshFromSession(full: true)
    }

    public func closeWindowNow() {
        guard !isClosed else { return }
        isClosed = true
        openTask?.cancel()
        openTask = nil
        viewportThrottleTask?.cancel()
        viewportThrottleTask = nil
        try? ffiSession?.closeWindow()
        ffiSession = nil
    }
}
