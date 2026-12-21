import AlkemioFFI
import Foundation
import Observation
import SwiftUI

/// Visual severity for inline Memo status banners (`CollabBanner`).
public enum MemoBannerSeverity: Equatable, Sendable {
    case info
    case warning
    case danger
}

/// Action button rendered inside an inline Memo status banner.
public enum MemoBannerAction: Equatable, Sendable {
    case exportMine
    case reloadSaved
    case tryAgain
    case retryNow
    case discard

    public var label: String {
        switch self {
        case .exportMine: return ClarityStrings.docActionExportMine
        case .reloadSaved: return ClarityStrings.docActionReloadSaved
        case .tryAgain: return ClarityStrings.docActionTryAgain
        case .retryNow: return ClarityStrings.docActionRetryNow
        case .discard: return ClarityStrings.docActionDiscard
        }
    }
}

/// Resolved presentation model for all 11 `CollabBanner` states.
public struct MemoBannerPresentation: Equatable, Sendable {
    public let banner: CollabBanner
    public let message: String
    public let severity: MemoBannerSeverity
    public let primaryAction: MemoBannerAction?
    public let secondaryAction: MemoBannerAction?
}

/// Resolved presentation model for the header status pill.
public struct MemoStatusPillPresentation: Equatable, Sendable {
    public let label: String
    public let icon: ClarityIcon
    public let tone: MemoBannerSeverity
}

/// Focused-window value so macOS menu commands (`⌘K`, `⌘F`, `⌘E`, etc.) route to the active
/// Memo window without clashing with main-window app shortcuts (`quickSwitcher`, `toggleCamera`).
public struct ActiveMemoSessionKey: FocusedValueKey {
    public typealias Value = MemoDocumentSession
}

public extension FocusedValues {
    var activeMemoSession: MemoDocumentSession? {
        get { self[ActiveMemoSessionKey.self] }
        set { self[ActiveMemoSessionKey.self] = newValue }
    }
}

/// Observable per-document controller wrapping Rust's `FfiMemoSessionProtocol` for macOS pop-out
/// windows and iOS/iPadOS full-screen Memo sheets (`WP-COLLAB-1b`).
@Observable
@MainActor
public final class MemoDocumentSession: Identifiable {
    public let documentId: String
    nonisolated public var id: String { documentId }

    public private(set) var sessionId: String?
    public var info: FfiDocumentInfo?
    public var fallbackTitle: String
    public var fallbackUrl: String?
    public var status: CollabStatus
    public var snapshot: MemoSnapshot
    public var isOpening: Bool = false
    public var isClosed: Bool = false
    public var errorMessage: String?
    public var toastMessage: String?

    /// Active selection in the Flow Mirror, synced to Rust awareness on change.
    public var currentSelection: MemoSelection?
    /// Active Find-in-Memo bar state.
    public var showFindBar: Bool = false
    public var findQuery: String = ""
    /// Active floating formatting palette toggle (macOS & iOS).
    public var showFormatPalette: Bool = false
    /// Active link popover state.
    public var showLinkPopover: Bool = false
    public var linkDraftUrl: String = ""
    public var linkDraftText: String = ""
    /// Active slash-command popover state.
    public var showSlashMenu: Bool = false
    public var slashQuery: String = ""
    /// Active rename / delete / unsaved-close UI states.
    public var isRenamingTitle: Bool = false
    public var renameTitleDraft: String = ""
    public var showDeleteConfirm: Bool = false
    public var showUnsavedCloseAlert: Bool = false
    /// Requested remote collaborator caret jump target (observed by `MemoFlowTextView`).
    public var pendingScrollToSelection: MemoSelection?

    private var ffiSession: (any FfiMemoSessionProtocol)?
    private let openHandler: (String, DocumentIntent, CollabIdentity) async throws -> (any FfiMemoSessionProtocol)
    private let infoHandler: (String) async throws -> FfiDocumentInfo?
    private let renameHandler: (String, String) async throws -> Void
    private let deleteHandler: (String) async throws -> Void
    private let identityProvider: () -> CollabIdentity
    private var openTask: Task<Void, Never>?

    public init(
        documentId: String,
        fallbackTitle: String = ClarityStrings.docKindMemo,
        fallbackUrl: String? = nil,
        info: FfiDocumentInfo? = nil,
        initialStatus: CollabStatus = CollabStatus(
            phase: .connecting,
            save: .unconfirmed,
            banner: nil,
            editable: false,
            viewOnly: false,
            hasUnsavedEdits: false,
            users: 0
        ),
        initialSnapshot: MemoSnapshot = MemoSnapshot(
            revision: 0,
            segments: [],
            collaborators: [],
            canUndo: false,
            canRedo: false
        ),
        ffiSession: (any FfiMemoSessionProtocol)? = nil,
        openHandler: @escaping (String, DocumentIntent, CollabIdentity) async throws -> (any FfiMemoSessionProtocol),
        infoHandler: @escaping (String) async throws -> FfiDocumentInfo?,
        renameHandler: @escaping (String, String) async throws -> Void,
        deleteHandler: @escaping (String) async throws -> Void,
        identityProvider: @escaping () -> CollabIdentity
    ) {
        self.documentId = documentId
        self.fallbackTitle = fallbackTitle
        self.fallbackUrl = fallbackUrl
        self.info = info
        self.status = initialStatus
        self.snapshot = initialSnapshot
        self.ffiSession = ffiSession
        self.sessionId = ffiSession?.sessionId()
        self.openHandler = openHandler
        self.infoHandler = infoHandler
        self.renameHandler = renameHandler
        self.deleteHandler = deleteHandler
        self.identityProvider = identityProvider
    }

    public var displayTitle: String {
        let candidate = info?.card.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !candidate.isEmpty { return candidate }
        let fallback = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? ClarityStrings.docKindMemo : fallback
    }

    public var contextLine: String {
        if let space = info?.card.context?.trimmingCharacters(in: .whitespacesAndNewlines), !space.isEmpty {
            return ClarityStrings.docContextLine
                .replacingOccurrences(of: "{kind}", with: ClarityStrings.docKindMemo)
                .replacingOccurrences(of: "{space}", with: space)
        }
        return ClarityStrings.docKindMemo
    }

    public var browserUrl: URL? {
        let raw = info?.card.url ?? fallbackUrl
        guard let raw, let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { return nil }
        return url
    }

    public var canEdit: Bool {
        status.editable && !status.viewOnly
    }

    public var canRename: Bool {
        info?.can.rename ?? false
    }

    public var canDelete: Bool {
        info?.can.delete ?? false
    }

    /// True when closing the window immediately risks losing edits that the server refused or
    /// could not accept (distinct from normal offline edits which are safely journaled).
    public var requiresUnsavedCloseConfirmation: Bool {
        guard status.hasUnsavedEdits else { return false }
        switch status.banner {
        case .editsNotSaved, .sizeLimit, .contentRefused, .accessChangedWithLocalEdits:
            return true
        default:
            return false
        }
    }

    public var statusPill: MemoStatusPillPresentation {
        if status.viewOnly {
            return MemoStatusPillPresentation(
                label: ClarityStrings.docStatusViewOnly,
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
            // Match `alkem-io/client-web` (`unifiedCollabProvider.ts`): while online and healthy,
            // keep the pill calmly on "Saved" as soon as edits are sent over WebSocket instead of
            // flashing "Saving…" during the server's 4-5s background DB flush window.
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

    public var activeBanner: MemoBannerPresentation? {
        guard let banner = status.banner else { return nil }
        return Self.bannerPresentation(for: banner)
    }

    public static func bannerPresentation(for banner: CollabBanner) -> MemoBannerPresentation {
        switch banner {
        case .documentDeleted:
            return MemoBannerPresentation(
                banner: banner,
                message: ClarityStrings.docBannerDeleted,
                severity: .danger,
                primaryAction: .exportMine,
                secondaryAction: nil
            )
        case .unavailable:
            return MemoBannerPresentation(
                banner: banner,
                message: ClarityStrings.docBannerUnavailable,
                severity: .danger,
                primaryAction: .tryAgain,
                secondaryAction: nil
            )
        case .editsNotSaved:
            return MemoBannerPresentation(
                banner: banner,
                message: ClarityStrings.docBannerNotSaved,
                severity: .danger,
                primaryAction: .exportMine,
                secondaryAction: .reloadSaved
            )
        case .sizeLimit:
            return MemoBannerPresentation(
                banner: banner,
                message: ClarityStrings.docBannerSizeLimit,
                severity: .warning,
                primaryAction: .exportMine,
                secondaryAction: .reloadSaved
            )
        case .contentRefused:
            return MemoBannerPresentation(
                banner: banner,
                message: ClarityStrings.docBannerChangeRefused,
                severity: .warning,
                primaryAction: .reloadSaved,
                secondaryAction: .exportMine
            )
        case .accessChangedWithLocalEdits:
            return MemoBannerPresentation(
                banner: banner,
                message: ClarityStrings.docBannerAccessChanged,
                severity: .warning,
                primaryAction: .exportMine,
                secondaryAction: .discard
            )
        case .singleEditor:
            return MemoBannerPresentation(
                banner: banner,
                message: ClarityStrings.docBannerSingleEditor,
                severity: .info,
                primaryAction: .tryAgain,
                secondaryAction: nil
            )
        case .noEditPermission:
            return MemoBannerPresentation(
                banner: banner,
                message: ClarityStrings.docBannerNoEditAccess,
                severity: .info,
                primaryAction: nil,
                secondaryAction: nil
            )
        case .roomFull:
            return MemoBannerPresentation(
                banner: banner,
                message: ClarityStrings.docBannerFull,
                severity: .warning,
                primaryAction: .retryNow,
                secondaryAction: nil
            )
        case .offline:
            return MemoBannerPresentation(
                banner: banner,
                message: ClarityStrings.docBannerOffline,
                severity: .warning,
                primaryAction: .retryNow,
                secondaryAction: nil
            )
        case .journalRestored:
            return MemoBannerPresentation(
                banner: banner,
                message: ClarityStrings.docBannerRestored,
                severity: .info,
                primaryAction: nil,
                secondaryAction: nil
            )
        }
    }

    // MARK: - Lifecycle

    public func ensureOpened(intent: DocumentIntent = .edit) {
        if ffiSession != nil || isOpening || isClosed { return }
        isOpening = true
        errorMessage = nil
        openTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isOpening = false }
            // Fetch document metadata in parallel without ever blocking session binding or park().
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let resolvedInfo = try? await self.infoHandler(self.documentId), !self.isClosed {
                    self.info = resolvedInfo
                }
            }
            do {
                let identity = self.identityProvider()
                let session = try await self.openHandler(self.documentId, intent, identity)
                guard !self.isClosed else {
                    try? session.closeWindow()
                    return
                }
                self.ffiSession = session
                self.sessionId = session.sessionId()
                self.refreshFromSession(fullSnapshot: true)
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

    /// Pulls latest status and incremental patches (or a full snapshot when lagged/initial),
    /// then calls `ffiSession.park()` to re-arm Rust's edge-triggered `DocumentChanged` watch.
    public func refreshFromSession(fullSnapshot: Bool = false) {
        guard let ffiSession else { return }
        defer { ffiSession.park() }
        do {
            status = try ffiSession.status()
            if fullSnapshot || snapshot.revision == 0 {
                snapshot = try ffiSession.snapshot()
            } else {
                let changes = try ffiSession.takeChanges()
                if changes.patches.isEmpty && changes.revision == snapshot.revision {
                    snapshot.canUndo = changes.canUndo
                    snapshot.canRedo = changes.canRedo
                } else {
                    applyChanges(changes)
                }
            }
        } catch {
            // Fallback to full snapshot if incremental patch retrieval failed.
            if let full = try? ffiSession.snapshot() {
                snapshot = full
            }
        }
    }

    public func applyChanges(_ changes: MemoChanges) {
        var segments = snapshot.segments
        var collaborators = snapshot.collaborators
        var needsFullReload = false

        for patch in changes.patches {
            switch patch {
            case let .replaceSegments(start, delete, replacement):
                let s = Int(start)
                let d = Int(delete)
                guard s >= 0, s <= segments.count, s + d <= segments.count else {
                    needsFullReload = true
                    break
                }
                segments.replaceSubrange(s ..< (s + d), with: replacement)
            case let .replaceParagraph(segment, cell, paragraph, value):
                let segIdx = Int(segment)
                guard segIdx >= 0, segIdx < segments.count else {
                    needsFullReload = true
                    break
                }
                switch segments[segIdx] {
                case var .flow(flow):
                    let pIdx = Int(paragraph)
                    guard pIdx >= 0, pIdx < flow.paragraphs.count else {
                        needsFullReload = true
                        break
                    }
                    flow.paragraphs[pIdx] = value
                    Self.recalculateParagraphOffsets(&flow.paragraphs)
                    flow.text = Self.rebuildFlowText(from: flow.paragraphs)
                    segments[segIdx] = .flow(flow: flow)
                case .table(let path, var cells):
                    guard let cellIdx = cell.map(Int.init), cellIdx >= 0, cellIdx < cells.count else {
                        needsFullReload = true
                        break
                    }
                    let pIdx = Int(paragraph)
                    guard pIdx >= 0, pIdx < cells[cellIdx].flow.paragraphs.count else {
                        needsFullReload = true
                        break
                    }
                    cells[cellIdx].flow.paragraphs[pIdx] = value
                    Self.recalculateParagraphOffsets(&cells[cellIdx].flow.paragraphs)
                    cells[cellIdx].flow.text = Self.rebuildFlowText(from: cells[cellIdx].flow.paragraphs)
                    segments[segIdx] = .table(path: path, cells: cells)
                }
            case let .collaborators(updated):
                collaborators = updated
            }
        }

        if needsFullReload, let full = try? ffiSession?.snapshot() {
            snapshot = full
            return
        }

        snapshot = MemoSnapshot(
            revision: changes.revision,
            segments: segments,
            collaborators: collaborators,
            canUndo: changes.canUndo,
            canRedo: changes.canRedo
        )
    }

    private static func recalculateParagraphOffsets(_ paragraphs: inout [MemoParagraph]) {
        var cursor: UInt32 = 0
        for i in paragraphs.indices {
            let len = paragraphs[i].runs.reduce(UInt32(0)) { $0 + UInt32($1.text.utf16.count) }
            paragraphs[i].start = cursor
            paragraphs[i].end = cursor + len
            cursor += len + 1 // trailing '\n' per paragraph matching Rust `flow.rs`
        }
    }

    /// Rebuilds flow text matching Rust `alkemio-collab/src/memo/flow.rs` (trailing `\n` after
    /// every paragraph, including the last).
    private static func rebuildFlowText(from paragraphs: [MemoParagraph]) -> String {
        guard !paragraphs.isEmpty else { return "" }
        return paragraphs.map { p in
            p.runs.map(\.text).joined() + "\n"
        }.joined()
    }

    // MARK: - Editing Commands

    public func sendCommand(_ command: MemoCommand) {
        guard let ffiSession, canEdit else { return }
        let previousSnapshot = snapshot
        do {
            try ffiSession.command(revision: snapshot.revision, command: command)
            refreshFromSession()
        } catch let err as FfiError {
            // B5 / R3 #2: On stale revision (`Unavailable`), refresh snapshot, remap offsets via
            // common-prefix/suffix UTF-16 diff, and retry once.
            if case .Unavailable = err {
                refreshFromSession(fullSnapshot: true)
                let remapped = Self.remapCommand(
                    command,
                    from: previousSnapshot,
                    to: snapshot
                )
                do {
                    try ffiSession.command(revision: snapshot.revision, command: remapped)
                    refreshFromSession()
                    return
                } catch {
                    toastMessage = ClarityStrings.docBannerChangeRefused
                    refreshFromSession(fullSnapshot: true)
                    return
                }
            }
            toastMessage = ClarityStrings.docBannerChangeRefused
            refreshFromSession(fullSnapshot: true)
        } catch {
            refreshFromSession(fullSnapshot: true)
        }
    }

    public static func remapCommand(
        _ command: MemoCommand,
        from previousSnapshot: MemoSnapshot,
        to currentSnapshot: MemoSnapshot
    ) -> MemoCommand {
        func shiftPoint(_ pt: MemoPoint) -> MemoPoint {
            let maxSeg = UInt32(max(0, currentSnapshot.segments.count - 1))
            let seg = min(pt.segment, maxSeg)
            let oldText = flowText(in: previousSnapshot, segment: pt.segment, cell: pt.cell)
            let newText = flowText(in: currentSnapshot, segment: seg, cell: pt.cell)
            let shifted = shiftUtf16Offset(pt.offset, oldText: oldText, newText: newText)
            return MemoPoint(segment: seg, cell: pt.cell, offset: shifted)
        }
        switch command {
        case let .replace(range, text):
            return .replace(
                range: MemoSelection(anchor: shiftPoint(range.anchor), head: shiftPoint(range.head)),
                text: text
            )
        case let .format(range, mark, enabled):
            return .format(
                range: MemoSelection(anchor: shiftPoint(range.anchor), head: shiftPoint(range.head)),
                mark: mark,
                enabled: enabled
            )
        case let .split(point):
            return .split(point: shiftPoint(point))
        default:
            return command
        }
    }

    /// Shifts a UTF-16 offset across a concurrent remote edit using common-prefix / common-suffix diff.
    public static func shiftUtf16Offset(_ offset: UInt32, oldText: String, newText: String) -> UInt32 {
        let oldUnits = Array(oldText.utf16)
        let newUnits = Array(newText.utf16)
        let oldLen = oldUnits.count
        let newLen = newUnits.count
        let clamped = min(Int(offset), oldLen)
        if oldUnits == newUnits {
            return UInt32(min(clamped, newLen))
        }
        var prefix = 0
        let minLen = min(oldLen, newLen)
        while prefix < minLen && oldUnits[prefix] == newUnits[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (minLen - prefix)
            && oldUnits[oldLen - 1 - suffix] == newUnits[newLen - 1 - suffix]
        {
            suffix += 1
        }
        if clamped <= prefix {
            return UInt32(clamped)
        }
        if clamped >= oldLen - suffix {
            return UInt32(max(0, min(newLen, clamped + (newLen - oldLen))))
        }
        return UInt32(max(prefix, min(newLen - suffix, clamped)))
    }

    private static func flowText(in snapshot: MemoSnapshot, segment: UInt32, cell: UInt32?) -> String {
        let segIdx = Int(segment)
        guard segIdx >= 0, segIdx < snapshot.segments.count else { return "" }
        switch snapshot.segments[segIdx] {
        case let .flow(flow):
            return flow.text
        case let .table(_, cells):
            guard let cellIdx = cell.map(Int.init), cellIdx >= 0, cellIdx < cells.count else { return "" }
            return cells[cellIdx].flow.text
        }
    }

    /// Translates native editor text mutations into atomic Rust `MemoCommand`s (`c56e738`):
    /// - Collapsed `Enter` uses `MemoCommand.split` so Enter inside a list item creates a new bullet.
    /// - Plain typing, cross-paragraph Backspace/Delete merges, `Shift+Enter` (`\u{2028}` hardBreak),
    ///   and multi-line paste (even over multi-paragraph selections) go through ONE atomic `MemoCommand.replace`.
    public func applyTextMutation(
        segment: UInt32,
        cell: UInt32? = nil,
        startOffset: UInt32,
        endOffset: UInt32,
        replacement: String
    ) {
        let normalized = replacement
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{FFFC}", with: "")

        // R3 #7: Keep local selection & remote presence caret in sync after typed mutations so
        // collaborators see live caret movement and slash-command stripping targets the exact '/'.
        defer {
            let postCaretOffset = UInt32(MemoFlowRenderer.nextCaretOffset(start: startOffset, replacement: normalized))
            let postPoint = MemoPoint(segment: segment, cell: cell, offset: postCaretOffset)
            updateSelection(MemoSelection(anchor: postPoint, head: postPoint))
        }

        // Collapsed Enter: preserve structural split (e.g. new list item on Enter).
        if startOffset == endOffset && normalized == "\n" {
            split(at: MemoPoint(segment: segment, cell: cell, offset: startOffset))
            return
        }

        // Everything else (intra-paragraph typing, cross-paragraph Backspace/Delete merges,
        // Shift+Enter '\u{2028}' hardBreak, multi-line paste) is handled atomically by Rust `Replace`.
        replaceText(
            segment: segment,
            cell: cell,
            startOffset: startOffset,
            endOffset: endOffset,
            text: normalized
        )
    }

    public func replaceText(
        segment: UInt32,
        cell: UInt32? = nil,
        startOffset: UInt32,
        endOffset: UInt32,
        text: String
    ) {
        let range = MemoSelection(
            anchor: MemoPoint(segment: segment, cell: cell, offset: startOffset),
            head: MemoPoint(segment: segment, cell: cell, offset: endOffset)
        )
        sendCommand(.replace(range: range, text: text))
    }

    /// Toggles `kind` on the active selection (automatically turning it OFF when already active).
    public func toggleMark(_ kind: MemoMarkKind, href: String? = nil, enabled: Bool? = nil) {
        guard let sel = currentSelection else { return }
        let targetEnabled = enabled ?? !isMarkActiveInSelection(kind, selection: sel)
        sendCommand(.format(range: sel, mark: MemoMark(kind: kind, href: href), enabled: targetEnabled))
    }

    public func isMarkActiveInSelection(_ kind: MemoMarkKind, selection: MemoSelection) -> Bool {
        let segIdx = Int(selection.anchor.segment)
        guard segIdx >= 0, segIdx < snapshot.segments.count else { return false }
        let flow: MemoFlow
        switch snapshot.segments[segIdx] {
        case let .flow(f): flow = f
        case let .table(_, cells):
            guard let c = selection.anchor.cell.map(Int.init), c >= 0, c < cells.count else { return false }
            flow = cells[c].flow
        }
        let low = min(selection.anchor.offset, selection.head.offset)
        let high = max(selection.anchor.offset, selection.head.offset)
        for p in flow.paragraphs where p.end >= low && p.start <= high {
            var runPos = p.start
            for run in p.runs {
                let runEnd = runPos + UInt32(run.text.utf16.count)
                if runEnd > low && runPos < max(high, low + 1) {
                    if run.marks.contains(where: { $0.kind == kind }) {
                        return true
                    }
                }
                runPos = runEnd
            }
        }
        return false
    }

    public func split(at point: MemoPoint) {
        sendCommand(.split(point: point))
    }

    public func insertBlock(_ kind: MemoNodeKind, headingLevel: UInt32? = nil, stripTriggerSlash: Bool = false) {
        if stripTriggerSlash, let sel = currentSelection, sel.anchor.offset > 0 {
            let slashStart = sel.anchor.offset - 1
            let currentText = Self.flowText(in: snapshot, segment: sel.anchor.segment, cell: sel.anchor.cell)
            let units = Array(currentText.utf16)
            if Int(slashStart) < units.count && units[Int(slashStart)] == 0x002F { // '/'
                replaceText(
                    segment: sel.anchor.segment,
                    cell: sel.anchor.cell,
                    startOffset: slashStart,
                    endOffset: sel.anchor.offset,
                    text: ""
                )
                let newPt = MemoPoint(segment: sel.anchor.segment, cell: sel.anchor.cell, offset: slashStart)
                updateSelection(MemoSelection(anchor: newPt, head: newPt))
            }
        }
        let emptyAttrs = MemoAttributes(
            level: nil, start: nil, checked: nil, language: nil,
            src: nil, alt: nil, title: nil, width: nil, height: nil,
            colspan: nil, rowspan: nil, colwidth: []
        )
        let attrs = MemoAttributes(
            level: headingLevel,
            start: kind == .orderedList ? 1 : nil,
            checked: kind == .taskItem ? false : nil,
            language: kind == .codeBlock ? "" : nil,
            src: nil, alt: nil, title: nil, width: nil, height: nil,
            colspan: nil, rowspan: nil, colwidth: []
        )
        let nodes: [MemoNode]
        switch kind {
        case .bulletList, .orderedList:
            nodes = [
                MemoNode(depth: 0, kind: kind, attributes: attrs, runs: []),
                MemoNode(depth: 1, kind: .listItem, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 2, kind: .paragraph, attributes: emptyAttrs, runs: []),
            ]
        case .blockquote:
            nodes = [
                MemoNode(depth: 0, kind: .blockquote, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 1, kind: .paragraph, attributes: emptyAttrs, runs: []),
            ]
        case .table:
            nodes = [
                MemoNode(depth: 0, kind: .table, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 1, kind: .tableRow, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 2, kind: .tableHeader, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 3, kind: .paragraph, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 2, kind: .tableHeader, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 3, kind: .paragraph, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 1, kind: .tableRow, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 2, kind: .tableCell, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 3, kind: .paragraph, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 2, kind: .tableCell, attributes: emptyAttrs, runs: []),
                MemoNode(depth: 3, kind: .paragraph, attributes: emptyAttrs, runs: []),
            ]
        default:
            nodes = [MemoNode(depth: 0, kind: kind, attributes: attrs, runs: [])]
        }
        let insertIndex = rootInsertIndex()
        sendCommand(.splice(parent: [], index: insertIndex, delete: 0, nodes: nodes))
    }

    private func rootInsertIndex() -> UInt32 {
        // R3 #7: Insert immediately after the caret's current root block when a selection exists.
        if let sel = currentSelection {
            let segIdx = Int(sel.head.segment)
            if segIdx >= 0, segIdx < snapshot.segments.count {
                switch snapshot.segments[segIdx] {
                case let .flow(flow):
                    if let para = flow.paragraphs.first(where: { sel.head.offset >= $0.start && sel.head.offset <= $0.end }),
                       let rootIdx = para.path.first
                    {
                        return rootIdx + 1
                    }
                    if let lastRoot = flow.paragraphs.last?.path.first {
                        return lastRoot + 1
                    }
                case let .table(path, _):
                    if let rootIdx = path.first {
                        return rootIdx + 1
                    }
                }
            }
        }
        var maxRootIndex: UInt32 = 0
        var hasAny = false
        for seg in snapshot.segments {
            switch seg {
            case let .flow(flow):
                for p in flow.paragraphs {
                    if let first = p.path.first {
                        maxRootIndex = hasAny ? max(maxRootIndex, first) : first
                        hasAny = true
                    }
                }
            case let .table(path, _):
                if let first = path.first {
                    maxRootIndex = hasAny ? max(maxRootIndex, first) : first
                    hasAny = true
                }
            }
        }
        return hasAny ? (maxRootIndex + 1) : 0
    }

    public func undo() {
        guard canEdit, snapshot.canUndo else { return }
        sendCommand(.undo)
    }

    public func redo() {
        guard canEdit, snapshot.canRedo else { return }
        sendCommand(.redo)
    }

    public func updateSelection(_ selection: MemoSelection?) {
        currentSelection = selection
        guard let ffiSession else { return }
        try? ffiSession.setSelection(revision: snapshot.revision, value: selection)
    }

    public func jumpToCollaborator(_ collaborator: Collaborator) {
        guard let sel = collaborator.selection else { return }
        pendingScrollToSelection = sel
    }

    // MARK: - Recovery, Export & Document Actions

    public func handleBannerAction(_ action: MemoBannerAction) {
        switch action {
        case .retryNow, .tryAgain:
            if ffiSession == nil {
                ensureOpened()
            } else {
                try? ffiSession?.retry()
                refreshFromSession()
            }
        case .reloadSaved, .discard:
            try? ffiSession?.reloadSaved()
            refreshFromSession(fullSnapshot: true)
        case .exportMine:
            break // Handled by the view to open the Save panel / Share sheet
        }
    }

    public func exportMarkdown() -> String? {
        guard let ffiSession else { return nil }
        do {
            return try ffiSession.exportMarkdown()
        } catch {
            toastMessage = ClarityStrings.docExportFailed
            return nil
        }
    }

    public func exportPdf() async -> Data? {
        guard let ffiSession else { return nil }
        do {
            return try await ffiSession.exportPdf()
        } catch let err as FfiError {
            switch err {
            case .InvalidArgument:
                toastMessage = ClarityStrings.docExportPdfTooLarge
            case .RateLimited:
                toastMessage = ClarityStrings.docExportPdfBusy
            default:
                toastMessage = ClarityStrings.docExportFailed
            }
            return nil
        } catch {
            toastMessage = ClarityStrings.docExportFailed
            return nil
        }
    }

    public func commitRename() async {
        let trimmed = renameTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        isRenamingTitle = false
        guard !trimmed.isEmpty, trimmed != displayTitle else { return }
        do {
            try await renameHandler(documentId, trimmed)
            fallbackTitle = trimmed
            if var current = info {
                current.card.title = trimmed
                info = current
            }
        } catch {
            toastMessage = UserFacingError.message(for: error)
        }
    }

    public func deleteDocument() async -> Bool {
        do {
            try await deleteHandler(documentId)
            closeWindowNow()
            return true
        } catch {
            toastMessage = UserFacingError.message(for: error)
            return false
        }
    }

    /// Closes this window lease immediately (Rust drains the local journal in the background).
    public func closeWindowNow() {
        openTask?.cancel()
        openTask = nil
        try? ffiSession?.closeWindow()
        ffiSession = nil
        isClosed = true
    }

    public func park() {
        ffiSession?.park()
    }
}
