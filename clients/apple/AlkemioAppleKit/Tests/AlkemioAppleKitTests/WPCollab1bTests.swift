import AlkemioAppleKit
import AlkemioFFI
import Foundation
import SwiftUI
import XCTest

#if os(macOS)
import AppKit
#endif

private final class InMemoryMemoSessionMock: FfiMemoSessionProtocol, @unchecked Sendable {
    let sid: String
    let docId: String
    var currentStatus: CollabStatus
    var currentSnapshot: MemoSnapshot
    var pendingChanges: MemoChanges?
    var receivedCommands: [(UInt64, MemoCommand)] = []
    var receivedSelections: [(UInt64, MemoSelection?)] = []
    var markdownOutput: String = "# Q3 Launch Plan\n\nShip **Alkemio Messenger**."
    var pdfResult: Result<Data, Error> = .success(Data("%PDF-1.4".utf8))
    var closeCount: Int = 0
    var parkCount: Int = 0
    var retryCount: Int = 0
    var reloadCount: Int = 0
    var failNextCommandWithStaleRevision: Bool = false

    init(
        sessionId: String = "sess-1",
        documentId: String = "11111111-1111-1111-1111-111111111111",
        status: CollabStatus,
        snapshot: MemoSnapshot
    ) {
        self.sid = sessionId
        self.docId = documentId
        self.currentStatus = status
        self.currentSnapshot = snapshot
    }

    func sessionId() -> String { sid }
    func documentId() -> String { docId }
    func status() throws -> CollabStatus { currentStatus }
    func snapshot() throws -> MemoSnapshot { currentSnapshot }
    func takeChanges() throws -> MemoChanges {
        if let pending = pendingChanges {
            pendingChanges = nil
            return pending
        }
        return MemoChanges(
            revision: currentSnapshot.revision,
            patches: [],
            canUndo: currentSnapshot.canUndo,
            canRedo: currentSnapshot.canRedo
        )
    }

    func command(revision: UInt64, command: MemoCommand) throws {
        if failNextCommandWithStaleRevision {
            failNextCommandWithStaleRevision = false
            currentSnapshot.revision += 1
            throw FfiError.Unavailable(message: "stale revision")
        }
        guard revision == currentSnapshot.revision else {
            throw FfiError.Unavailable(message: "revision mismatch \(revision) != \(currentSnapshot.revision)")
        }
        if case let .replace(_, text) = command {
            if text.contains("\r") || text.contains("\u{FFFC}") {
                throw FfiError.InvalidArgument(message: "illegal control character in replace")
            }
        }
        receivedCommands.append((revision, command))
        currentSnapshot.revision += 1
        if case .undo = command {
            currentSnapshot.canRedo = true
        } else {
            currentSnapshot.canUndo = true
        }
    }

    func setSelection(revision: UInt64, value: MemoSelection?) throws {
        receivedSelections.append((revision, value))
    }

    func park() { parkCount += 1 }
    func retry() throws { retryCount += 1 }
    func reloadSaved() throws { reloadCount += 1 }
    func closeWindow() throws { closeCount += 1 }
    func exportMarkdown() throws -> String { markdownOutput }
    func persist() async throws {}
    func exportPdf() async throws -> Data {
        try pdfResult.get()
    }
}

private final class CollabDummySecureStore: FfiSecureStore, @unchecked Sendable {
    func get(key: String) throws -> String? { nil }
    func set(key: String, value: String) throws {}
    func delete(key: String) throws {}
    func writerScopeId() -> String? { "test-scope" }
}

private final class CollabDummyOAuth: OAuthAuthorizer, @unchecked Sendable {
    @MainActor
    func authorize(
        authorizeURL: URL,
        expectedRedirectURI: URL,
        expectedState: String
    ) async throws -> OAuthCallbackPayload {
        OAuthCallbackPayload(code: "dummy", state: expectedState)
    }
}

@MainActor
final class WPCollab1bTests: XCTestCase {
    nonisolated private static func emptyAttributes(level: UInt32? = nil) -> MemoAttributes {
        MemoAttributes(
            level: level,
            start: nil,
            checked: nil,
            language: nil,
            src: nil,
            alt: nil,
            title: nil,
            width: nil,
            height: nil,
            colspan: nil,
            rowspan: nil,
            colwidth: []
        )
    }

    private static func sampleSnapshot() -> MemoSnapshot {
        let h1 = MemoParagraph(
            path: [0],
            kind: .heading,
            attributes: emptyAttributes(level: 1),
            start: 0,
            end: 14,
            list: [],
            showMarker: false,
            quoteDepth: 0,
            runs: [MemoRun(text: "Q3 Launch Plan", marks: [], attachment: nil, attributes: emptyAttributes())]
        )
        let body = MemoParagraph(
            path: [1],
            kind: .paragraph,
            attributes: emptyAttributes(),
            start: 15,
            end: 65,
            list: [],
            showMarker: false,
            quoteDepth: 0,
            runs: [
                MemoRun(text: "Ship ", marks: [], attachment: nil, attributes: emptyAttributes()),
                MemoRun(
                    text: "native memos",
                    marks: [MemoMark(kind: .bold, href: nil)],
                    attachment: nil,
                    attributes: emptyAttributes()
                ),
                MemoRun(text: " with ", marks: [], attachment: nil, attributes: emptyAttributes()),
                MemoRun(
                    text: "yrs",
                    marks: [MemoMark(kind: .code, href: nil)],
                    attachment: nil,
                    attributes: emptyAttributes()
                ),
                MemoRun(text: " sync across all platforms.", marks: [], attachment: nil, attributes: emptyAttributes()),
            ]
        )
        let flow = MemoFlow(
            text: "Q3 Launch Plan\nShip native memos with yrs sync across all platforms.\n",
            paragraphs: [h1, body]
        )
        let tableCells: [MemoCell] = [
            MemoCell(
                path: [2, 0, 0],
                row: 0,
                column: 0,
                header: true,
                attributes: emptyAttributes(),
                flow: MemoFlow(
                    text: "Platform\n",
                    paragraphs: [
                        MemoParagraph(
                            path: [2, 0, 0, 0],
                            kind: .paragraph,
                            attributes: emptyAttributes(),
                            start: 0,
                            end: 8,
                            list: [],
                            showMarker: false,
                            quoteDepth: 0,
                            runs: [MemoRun(text: "Platform", marks: [MemoMark(kind: .bold, href: nil)], attachment: nil, attributes: emptyAttributes())]
                        ),
                    ]
                )
            ),
            MemoCell(
                path: [2, 0, 1],
                row: 0,
                column: 1,
                header: true,
                attributes: emptyAttributes(),
                flow: MemoFlow(
                    text: "Status\n",
                    paragraphs: [
                        MemoParagraph(
                            path: [2, 0, 1, 0],
                            kind: .paragraph,
                            attributes: emptyAttributes(),
                            start: 0,
                            end: 6,
                            list: [],
                            showMarker: false,
                            quoteDepth: 0,
                            runs: [MemoRun(text: "Status", marks: [MemoMark(kind: .bold, href: nil)], attachment: nil, attributes: emptyAttributes())]
                        ),
                    ]
                )
            ),
            MemoCell(
                path: [2, 1, 0],
                row: 1,
                column: 0,
                header: false,
                attributes: emptyAttributes(),
                flow: MemoFlow(
                    text: "macOS & iOS\n",
                    paragraphs: [
                        MemoParagraph(
                            path: [2, 1, 0, 0],
                            kind: .paragraph,
                            attributes: emptyAttributes(),
                            start: 0,
                            end: 11,
                            list: [],
                            showMarker: false,
                            quoteDepth: 0,
                            runs: [MemoRun(text: "macOS & iOS", marks: [], attachment: nil, attributes: emptyAttributes())]
                        ),
                    ]
                )
            ),
            MemoCell(
                path: [2, 1, 1],
                row: 1,
                column: 1,
                header: false,
                attributes: emptyAttributes(),
                flow: MemoFlow(
                    text: "Ready\n",
                    paragraphs: [
                        MemoParagraph(
                            path: [2, 1, 1, 0],
                            kind: .paragraph,
                            attributes: emptyAttributes(),
                            start: 0,
                            end: 5,
                            list: [],
                            showMarker: false,
                            quoteDepth: 0,
                            runs: [MemoRun(text: "Ready", marks: [], attachment: nil, attributes: emptyAttributes())]
                        ),
                    ]
                )
            ),
        ]
        return MemoSnapshot(
            revision: 3,
            segments: [.flow(flow: flow), .table(path: [2], cells: tableCells)],
            collaborators: [
                Collaborator(
                    clientId: 42,
                    name: "Sofia Lind",
                    color: "#0B7285",
                    selection: MemoSelection(
                        anchor: MemoPoint(segment: 0, cell: nil, offset: 20),
                        head: MemoPoint(segment: 0, cell: nil, offset: 20)
                    )
                ),
            ],
            canUndo: true,
            canRedo: false
        )
    }

    func testNotificationsTapToOpenRoutesMemoNativelyAndWhiteboardToBrowser() {
        let store = MessengerStore(
            dataDir: FileManager.default.temporaryDirectory.path,
            secureStore: CollabDummySecureStore(),
            oauthAuthorizer: CollabDummyOAuth()
        )
        var openedDocIds: [String] = []
        store.onOpenDocumentWindow = { docId in
            openedDocIds.append(docId)
        }
        var openedUrls: [URL] = []

        let memoItem = FfiAlkemioNotificationItem(
            id: "notif-memo",
            category: "DOCUMENTS",
            kind: "DOCUMENT_MENTION",
            title: "Sofia Lind · Q3 Launch Plan",
            body: "Mentioned you in Q3 Launch Plan",
            actorName: "Sofia Lind",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "SL",
            actorAvatarColorIndex: 1,
            isRead: false,
            createdAtMs: 1_735_000_000_000,
            browserUrl: "https://alkem.io/memo/11111111-1111-1111-1111-111111111111",
            documentTarget: FfiNotificationDocumentTarget(
                id: "11111111-1111-1111-1111-111111111111",
                kind: .memo,
                title: "Q3 Launch Plan",
                url: "https://alkem.io/memo/11111111-1111-1111-1111-111111111111"
            ),
            briefingSection: .needsYou
        )

        // Normal tap opens Memo natively
        store.handleNotificationDocumentTap(memoItem, openInBrowser: { openedUrls.append($0) }, forceBrowser: false)
        XCTAssertEqual(openedDocIds, ["11111111-1111-1111-1111-111111111111"])
        XCTAssertTrue(openedUrls.isEmpty)

        // Cmd-click / context menu "Open in Browser" opens browser instead
        store.handleNotificationDocumentTap(memoItem, openInBrowser: { openedUrls.append($0) }, forceBrowser: true)
        XCTAssertEqual(openedUrls.map(\.absoluteString), ["https://alkem.io/memo/11111111-1111-1111-1111-111111111111"])

        // Whiteboard target now opens natively (WP-COLLAB-2b), and falls back to browser on forceBrowser
        var openedBoardIds: [String] = []
        store.onOpenWhiteboardWindow = { docId in
            openedBoardIds.append(docId)
        }
        let boardItem = FfiAlkemioNotificationItem(
            id: "notif-board",
            category: "DOCUMENTS",
            kind: "DOCUMENT_UPDATED",
            title: "Marcus Chen · Architecture Map",
            body: "Updated Architecture Map",
            actorName: "Marcus Chen",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "MC",
            actorAvatarColorIndex: 2,
            isRead: false,
            createdAtMs: 1_735_000_100_000,
            browserUrl: "https://alkem.io/board/22222222-2222-2222-2222-222222222222",
            documentTarget: FfiNotificationDocumentTarget(
                id: "22222222-2222-2222-2222-222222222222",
                kind: .whiteboard,
                title: "Architecture Map",
                url: "https://alkem.io/board/22222222-2222-2222-2222-222222222222"
            ),
            briefingSection: .moved
        )
        store.handleNotificationDocumentTap(boardItem, openInBrowser: { openedUrls.append($0) }, forceBrowser: false)
        XCTAssertEqual(openedDocIds.count, 1)
        XCTAssertEqual(openedBoardIds, ["22222222-2222-2222-2222-222222222222"])

        store.handleNotificationDocumentTap(boardItem, openInBrowser: { openedUrls.append($0) }, forceBrowser: true)
        XCTAssertEqual(openedUrls.last?.absoluteString, "https://alkem.io/board/22222222-2222-2222-2222-222222222222")
    }

    func testMemoSessionLifecycleEditingPatchesBannersAndExports() async {
        let liveStatus = CollabStatus(
            phase: .live,
            save: .saved,
            banner: nil,
            editable: true,
            viewOnly: false,
            hasUnsavedEdits: false,
            users: 2
        )
        let mock = InMemoryMemoSessionMock(status: liveStatus, snapshot: Self.sampleSnapshot())
        let info = FfiDocumentInfo(
            card: FfiDocumentCard(
                id: mock.docId,
                kind: .memo,
                title: "Q3 Launch Plan",
                url: "https://alkem.io/memo/\(mock.docId)",
                previewUrl: nil,
                context: "Product Engineering"
            ),
            can: DocumentCan(read: true, edit: true, rename: true, delete: true, share: true, sign: false),
            updatedAt: "2026-12-21T03:00:00Z",
            draftExpiresAt: nil
        )
        var renamedTo: String?
        let session = MemoDocumentSession(
            documentId: mock.docId,
            info: info,
            initialStatus: liveStatus,
            initialSnapshot: mock.currentSnapshot,
            ffiSession: mock,
            openHandler: { _, _, _ in mock },
            infoHandler: { _ in info },
            renameHandler: { _, title in renamedTo = title },
            deleteHandler: { _ in },
            identityProvider: { CollabIdentity(name: "Test User", color: "#0B7285") }
        )

        XCTAssertEqual(session.displayTitle, "Q3 Launch Plan")
        XCTAssertEqual(session.contextLine, "Memo · Product Engineering")
        XCTAssertEqual(session.statusPill.label, ClarityStrings.docStatusSaved)
        XCTAssertFalse(session.requiresUnsavedCloseConfirmation)

        // All 11 CollabBanner variants map cleanly to non-empty Clarity copy
        let allBanners: [CollabBanner] = [
            .documentDeleted, .unavailable, .editsNotSaved, .sizeLimit, .contentRefused,
            .accessChangedWithLocalEdits, .singleEditor, .noEditPermission, .roomFull,
            .offline, .journalRestored,
        ]
        for banner in allBanners {
            let presentation = MemoDocumentSession.bannerPresentation(for: banner)
            XCTAssertFalse(presentation.message.isEmpty)
        }

        // Client-web parity: while live & healthy, background DB flush (.saving/.unconfirmed)
        // keeps the visible pill calmly on "Saved"; .draining with unsaved edits shows "Saving…";
        // .delayed still surfaces "Save delayed".
        session.status = CollabStatus(
            phase: .live, save: .saving, banner: nil,
            editable: true, viewOnly: false, hasUnsavedEdits: true, users: 1
        )
        XCTAssertEqual(session.statusPill.label, ClarityStrings.docStatusSaved)

        session.status = CollabStatus(
            phase: .draining, save: .saving, banner: nil,
            editable: false, viewOnly: false, hasUnsavedEdits: true, users: 1
        )
        XCTAssertEqual(session.statusPill.label, ClarityStrings.docStatusSaving)

        session.status = CollabStatus(
            phase: .live, save: .delayed, banner: nil,
            editable: true, viewOnly: false, hasUnsavedEdits: true, users: 1
        )
        XCTAssertEqual(session.statusPill.label, ClarityStrings.docStatusSaveDelayed)

        // Unsaved close confirmation ONLY fires for unsaveable states, NOT normal offline
        session.status = CollabStatus(
            phase: .offline, save: .unconfirmed, banner: .offline,
            editable: true, viewOnly: false, hasUnsavedEdits: true, users: 1
        )
        XCTAssertFalse(session.requiresUnsavedCloseConfirmation)
        XCTAssertEqual(session.statusPill.label, ClarityStrings.docStatusOffline)

        session.status = CollabStatus(
            phase: .live, save: .delayed, banner: .editsNotSaved,
            editable: true, viewOnly: false, hasUnsavedEdits: true, users: 1
        )
        XCTAssertTrue(session.requiresUnsavedCloseConfirmation)
        XCTAssertEqual(session.statusPill.label, ClarityStrings.docStatusProblem)

        // Editing commands & selection sync
        session.status = liveStatus
        let sel = MemoSelection(
            anchor: MemoPoint(segment: 0, cell: nil, offset: 0),
            head: MemoPoint(segment: 0, cell: nil, offset: 5)
        )
        session.updateSelection(sel)
        XCTAssertEqual(mock.receivedSelections.count, 1)

        session.replaceText(segment: 0, cell: nil, startOffset: 0, endOffset: 2, text: "Q4")
        session.toggleMark(.bold)
        session.undo()
        session.redo()
        XCTAssertEqual(mock.receivedCommands.count, 4)
        XCTAssertGreaterThanOrEqual(mock.parkCount, 4)

        // Markdown & PDF export error mapping
        XCTAssertEqual(session.exportMarkdown(), mock.markdownOutput)
        let pdfData = await session.exportPdf()
        XCTAssertEqual(pdfData, Data("%PDF-1.4".utf8))

        mock.pdfResult = .failure(FfiError.InvalidArgument(message: "too large"))
        let nilTooLarge = await session.exportPdf()
        XCTAssertNil(nilTooLarge)
        XCTAssertEqual(session.toastMessage, ClarityStrings.docExportPdfTooLarge)

        mock.pdfResult = .failure(FfiError.RateLimited(retryAfterMs: 1000))
        let nilBusy = await session.exportPdf()
        XCTAssertNil(nilBusy)
        XCTAssertEqual(session.toastMessage, ClarityStrings.docExportPdfBusy)

        // Rename & close
        session.renameTitleDraft = "Q4 Launch Plan"
        await session.commitRename()
        XCTAssertEqual(renamedTo, "Q4 Launch Plan")
        XCTAssertEqual(session.displayTitle, "Q4 Launch Plan")

        session.closeWindowNow()
        XCTAssertEqual(mock.closeCount, 1)
        XCTAssertTrue(session.isClosed)
    }

    func testMemoFlowRendererPreservesUtf16OffsetsAndHighlightsFindQuery() {
        let snap = Self.sampleSnapshot()
        guard case let .flow(flow) = snap.segments[0] else {
            return XCTFail("Expected initial flow segment")
        }
        let expectedDisplay = MemoFlowRenderer.normalizedDisplayText(for: flow)
        XCTAssertFalse(expectedDisplay.hasSuffix("\n"))
        let rendered = MemoFlowRenderer.attributedString(for: flow, findQuery: "native", isDark: false)
        XCTAssertEqual(rendered.string, expectedDisplay)
        XCTAssertEqual(rendered.length, (expectedDisplay as NSString).length)
    }

    func testCrossParagraphBackspaceEmitsSpliceMergeAndStaleRevisionRetriesOnce() {
        let liveStatus = CollabStatus(
            phase: .live,
            save: .saved,
            banner: nil,
            editable: true,
            viewOnly: false,
            hasUnsavedEdits: false,
            users: 2
        )
        let mock = InMemoryMemoSessionMock(status: liveStatus, snapshot: Self.sampleSnapshot())
        let session = MemoDocumentSession(
            documentId: mock.docId,
            info: nil,
            initialStatus: liveStatus,
            initialSnapshot: mock.currentSnapshot,
            ffiSession: mock,
            openHandler: { _, _, _ in mock },
            infoHandler: { _ in throw FfiError.NotFound(message: "unused") },
            renameHandler: { _, _ in },
            deleteHandler: { _ in },
            identityProvider: { CollabIdentity(name: "Test User", color: "#0B7285") }
        )

        // c56e738: Cross-paragraph Backspace merges via ONE atomic Rust `.replace`
        session.applyTextMutation(segment: 0, cell: nil, startOffset: 14, endOffset: 15, replacement: "")
        XCTAssertEqual(mock.receivedCommands.count, 1)
        if case let .replace(range, text) = mock.receivedCommands[0].1 {
            XCTAssertEqual(range.anchor.offset, 14)
            XCTAssertEqual(range.head.offset, 15)
            XCTAssertEqual(text, "")
        } else {
            XCTFail("Expected atomic .replace command for cross-paragraph merge, got \(mock.receivedCommands[0].1)")
        }

        // Shift+Enter ('\u{2028}' hardBreak) & multi-line paste (with \r\n normalization) go through ONE atomic `.replace`
        session.applyTextMutation(segment: 0, cell: nil, startOffset: 2, endOffset: 2, replacement: "\u{2028}")
        if case let .replace(_, text) = mock.receivedCommands[1].1 {
            XCTAssertEqual(text, "\u{2028}")
        } else {
            XCTFail("Expected .replace for Shift+Enter hardBreak")
        }
        session.applyTextMutation(segment: 0, cell: nil, startOffset: 0, endOffset: 16, replacement: "Line 1\r\nLine 2\u{FFFC}")
        if case let .replace(_, text) = mock.receivedCommands[2].1 {
            XCTAssertEqual(text, "Line 1\nLine 2")
        } else {
            XCTFail("Expected normalized .replace for multi-line paste")
        }

        // Collapsed Enter uses `.split` so list items create new bullets cleanly
        session.applyTextMutation(segment: 0, cell: nil, startOffset: 4, endOffset: 4, replacement: "\n")
        if case let .split(point) = mock.receivedCommands[3].1 {
            XCTAssertEqual(point.offset, 4)
        } else {
            XCTFail("Expected .split for collapsed Enter")
        }

        // B5 / R3 #2: Stale revision refreshes snapshot and retries command once
        mock.failNextCommandWithStaleRevision = true
        let revBefore = session.snapshot.revision
        session.applyTextMutation(segment: 0, cell: nil, startOffset: 0, endOffset: 2, replacement: "Q4")
        XCTAssertEqual(mock.receivedCommands.count, 5)
        XCTAssertGreaterThan(mock.receivedCommands[4].0, revBefore)

        // toggleMark turns an active mark OFF when selection is already bold ("native memos" is 20..32)
        let boldSnap = Self.sampleSnapshot()
        mock.currentSnapshot = boldSnap
        session.snapshot = boldSnap
        session.currentSelection = MemoSelection(
            anchor: MemoPoint(segment: 0, cell: nil, offset: 20),
            head: MemoPoint(segment: 0, cell: nil, offset: 26)
        )
        session.toggleMark(.bold)
        if let lastCmd = mock.receivedCommands.last?.1,
           case let .format(_, _, enabled) = lastCmd
        {
            XCTAssertFalse(enabled, "Expected toggleMark(.bold) on bold text to disable bold")
        } else {
            XCTFail("Expected .format command")
        }
    }

    func testStaleRevisionDiffShiftAndSlashStripAtCaretBlock() {
        // R3 #2: True common-prefix/suffix UTF-16 offset shift when remote inserts before caret
        XCTAssertEqual(
            MemoDocumentSession.shiftUtf16Offset(10, oldText: "Hello world\n", newText: "Prefix Hello world\n"),
            17
        )
        // Offset before remote edit stays unchanged
        XCTAssertEqual(
            MemoDocumentSession.shiftUtf16Offset(3, oldText: "Hello world\n", newText: "Hello brave world\n"),
            3
        )

        // R3 #7: Typing '/' updates currentSelection so stripTriggerSlash removes '/' and inserts at caret block
        let liveStatus = CollabStatus(
            phase: .live,
            save: .saved,
            banner: nil,
            editable: true,
            viewOnly: false,
            hasUnsavedEdits: false,
            users: 1
        )
        var snap = Self.sampleSnapshot()
        // Put '/' at the end of H1 ("Q3 Launch Plan/" -> offset 14..15)
        if case var .flow(flow) = snap.segments[0] {
            flow.text = "Q3 Launch Plan/\nShip native memos with yrs sync across all platforms.\n"
            flow.paragraphs[0].end = 15
            flow.paragraphs[0].runs = [MemoRun(text: "Q3 Launch Plan/", marks: [], attachment: nil, attributes: Self.emptyAttributes())]
            flow.paragraphs[1].start = 16
            flow.paragraphs[1].end = 66
            snap.segments[0] = .flow(flow: flow)
        }
        let mock = InMemoryMemoSessionMock(status: liveStatus, snapshot: snap)
        let session = MemoDocumentSession(
            documentId: mock.docId,
            info: nil,
            initialStatus: liveStatus,
            initialSnapshot: snap,
            ffiSession: mock,
            openHandler: { _, _, _ in mock },
            infoHandler: { _ in throw FfiError.NotFound(message: "unused") },
            renameHandler: { _, _ in },
            deleteHandler: { _ in },
            identityProvider: { CollabIdentity(name: "Test User", color: "#0B7285") }
        )

        // Caret right after '/' at offset 15 (inside root block 0)
        session.currentSelection = MemoSelection(
            anchor: MemoPoint(segment: 0, cell: nil, offset: 15),
            head: MemoPoint(segment: 0, cell: nil, offset: 15)
        )
        session.insertBlock(.heading, headingLevel: 2, stripTriggerSlash: true)
        XCTAssertEqual(mock.receivedCommands.count, 2)
        if case let .replace(range, text) = mock.receivedCommands[0].1 {
            XCTAssertEqual(range.anchor.offset, 14)
            XCTAssertEqual(range.head.offset, 15)
            XCTAssertEqual(text, "")
        } else {
            XCTFail("Expected slash strip .replace command")
        }
        if case let .splice(parent, index, delete, nodes) = mock.receivedCommands[1].1 {
            XCTAssertEqual(parent, [])
            XCTAssertEqual(index, 1, "Expected block inserted right after caret's root block 0, not appended at end")
            XCTAssertEqual(delete, 0)
            XCTAssertEqual(nodes.first?.kind, .heading)
        } else {
            XCTFail("Expected .splice block insert command")
        }
    }

    #if os(macOS)
    func testMacMemoFlowSequentialTypingAdvancesCaretForwardAndPreservesIME() {
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
        tv.isEditable = true
        var flowText = "\n"
        var revision: UInt64 = 1

        func makeFlow(_ text: String) -> MemoFlow {
            let trimmed = text.hasSuffix("\n") ? String(text.dropLast()) : text
            let len = UInt32((trimmed as NSString).length)
            return MemoFlow(
                text: trimmed + "\n",
                paragraphs: [
                    MemoParagraph(
                        path: [0],
                        kind: .paragraph,
                        attributes: Self.emptyAttributes(),
                        start: 0,
                        end: len,
                        list: [],
                        showMarker: false,
                        quoteDepth: 0,
                        runs: trimmed.isEmpty ? [] : [MemoRun(text: trimmed, marks: [], attachment: nil, attributes: Self.emptyAttributes())]
                    ),
                ]
            )
        }

        let coordinator = MacMemoFlowCoordinator(
            segmentIndex: 0,
            cellIndex: nil,
            isEditable: true,
            isDark: false,
            onMutateText: { start, end, replacement in
                let ns = (flowText.hasSuffix("\n") ? String(flowText.dropLast()) : flowText) as NSString
                let clampedStart = min(Int(start), ns.length)
                let clampedEnd = min(max(Int(end), clampedStart), ns.length)
                flowText = ns.replacingCharacters(
                    in: NSRange(location: clampedStart, length: clampedEnd - clampedStart),
                    with: replacement
                ) + "\n"
                revision += 1
            },
            onSelectionChanged: { _ in },
            onSlashTriggered: {}
        )
        tv.delegate = coordinator
        coordinator.applyFlow(to: tv, flow: makeFlow(flowText), revision: revision, findQuery: "", isDark: false)
        tv.setSelectedRange(NSRange(location: 0, length: 0))

        // B2: Type "a", "b", "c" sequentially and verify forward order "abc" (never "cba")
        for (idx, ch) in ["a", "b", "c"].enumerated() {
            let sel = tv.selectedRange()
            XCTAssertEqual(sel.location, idx)
            let allowed = coordinator.textView(tv, shouldChangeTextIn: sel, replacementString: ch)
            XCTAssertFalse(allowed)
            coordinator.applyFlow(to: tv, flow: makeFlow(flowText), revision: revision, findQuery: "", isDark: false)
            XCTAssertEqual(tv.selectedRange().location, idx + 1)
        }
        XCTAssertEqual(tv.string, "abc")

        // B3: Active IME marked text is NOT clobbered by incoming applyFlow
        tv.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 3, length: 0))
        XCTAssertTrue(tv.hasMarkedText())
        let textDuringIME = tv.string
        coordinator.applyFlow(to: tv, flow: makeFlow(flowText), revision: revision + 1, findQuery: "", isDark: false)
        XCTAssertTrue(tv.hasMarkedText())
        XCTAssertEqual(tv.string, textDuringIME)
    }
    #endif

    private static func richQaSnapshot() -> MemoSnapshot {
        struct Builder {
            var paragraphs: [MemoParagraph] = []
            var raw = ""
            var nextPath: UInt32 = 0

            mutating func append(
                kind: MemoNodeKind,
                level: UInt32? = nil,
                list: [MemoListLevel] = [],
                showMarker: Bool = false,
                quoteDepth: UInt32 = 0,
                runs: [MemoRun]
            ) {
                let start = UInt32((raw as NSString).length)
                let body = runs.map(\.text).joined()
                let end = start + UInt32((body as NSString).length)
                paragraphs.append(
                    MemoParagraph(
                        path: [nextPath],
                        kind: kind,
                        attributes: WPCollab1bTests.emptyAttributes(level: level),
                        start: start,
                        end: end,
                        list: list,
                        showMarker: showMarker,
                        quoteDepth: quoteDepth,
                        runs: runs
                    )
                )
                raw += body + "\n"
                nextPath += 1
            }
        }

        var b = Builder()
        b.append(
            kind: .heading,
            level: 1,
            runs: [MemoRun(text: "Q3 Launch Plan", marks: [], attachment: nil, attributes: emptyAttributes())]
        )
        b.append(
            kind: .paragraph,
            runs: [
                MemoRun(text: "Ship ", marks: [], attachment: nil, attributes: emptyAttributes()),
                MemoRun(text: "native memos", marks: [MemoMark(kind: .bold, href: nil)], attachment: nil, attributes: emptyAttributes()),
                MemoRun(text: " with ", marks: [], attachment: nil, attributes: emptyAttributes()),
                MemoRun(text: "yrs", marks: [MemoMark(kind: .code, href: nil)], attachment: nil, attributes: emptyAttributes()),
                MemoRun(text: " sync across all platforms.", marks: [], attachment: nil, attributes: emptyAttributes()),
            ]
        )
        b.append(
            kind: .heading,
            level: 2,
            runs: [MemoRun(text: "Milestones", marks: [], attachment: nil, attributes: emptyAttributes())]
        )
        b.append(
            kind: .paragraph,
            list: [MemoListLevel(kind: .bulletList, index: 0, start: 1, checked: nil)],
            showMarker: true,
            runs: [MemoRun(text: "Real-time presence carets & live formatting palette", marks: [], attachment: nil, attributes: emptyAttributes())]
        )
        b.append(
            kind: .paragraph,
            list: [MemoListLevel(kind: .orderedList, index: 0, start: 1, checked: nil)],
            showMarker: true,
            runs: [MemoRun(text: "Offline draft journal recovery & honest save pills", marks: [], attachment: nil, attributes: emptyAttributes())]
        )
        b.append(
            kind: .paragraph,
            quoteDepth: 1,
            runs: [MemoRun(text: "Clarity surfaces keep focus on the writing, not chrome.", marks: [MemoMark(kind: .italic, href: nil)], attachment: nil, attributes: emptyAttributes())]
        )
        b.append(
            kind: .codeBlock,
            runs: [MemoRun(text: "alkemio_collab::MemoSession::open(doc_id, identity)", marks: [], attachment: nil, attributes: emptyAttributes())]
        )
        b.append(
            kind: .heading,
            level: 3,
            runs: [MemoRun(text: "Platform Matrix", marks: [], attachment: nil, attributes: emptyAttributes())]
        )

        let base = sampleSnapshot()
        let tableSeg = base.segments[1]
        return MemoSnapshot(
            revision: 7,
            segments: [.flow(flow: MemoFlow(text: b.raw, paragraphs: b.paragraphs)), tableSeg],
            collaborators: [
                Collaborator(
                    clientId: 42,
                    name: "Sofia Lind",
                    color: "#0B7285",
                    selection: MemoSelection(
                        anchor: MemoPoint(segment: 0, cell: nil, offset: 20),
                        head: MemoPoint(segment: 0, cell: nil, offset: 20)
                    )
                ),
            ],
            canUndo: true,
            canRedo: false
        )
    }

    func testCaptureWPCollab1bVisualQABundle() throws {
        guard let outDir = ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_WPCOLLAB1B_QA"], !outDir.isEmpty else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_WPCOLLAB1B_QA=/path/to/dir to capture WP-COLLAB-1b Visual QA PNGs.")
        }
        #if os(macOS)
        let fm = FileManager.default
        try fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        let liveStatus = CollabStatus(
            phase: .live,
            save: .saved,
            banner: .journalRestored,
            editable: true,
            viewOnly: false,
            hasUnsavedEdits: false,
            users: 2
        )
        let mock = InMemoryMemoSessionMock(status: liveStatus, snapshot: Self.richQaSnapshot())
        let info = FfiDocumentInfo(
            card: FfiDocumentCard(
                id: mock.docId,
                kind: .memo,
                title: "Q3 Launch Plan",
                url: "https://alkem.io/memo/\(mock.docId)",
                previewUrl: nil,
                context: "Product Engineering"
            ),
            can: DocumentCan(read: true, edit: true, rename: true, delete: true, share: true, sign: false),
            updatedAt: "2026-12-21T03:00:00Z",
            draftExpiresAt: nil
        )
        let session = MemoDocumentSession(
            documentId: mock.docId,
            info: info,
            initialStatus: liveStatus,
            initialSnapshot: mock.currentSnapshot,
            ffiSession: mock,
            openHandler: { _, _, _ in mock },
            infoHandler: { _ in info },
            renameHandler: { _, _ in },
            deleteHandler: { _ in },
            identityProvider: { CollabIdentity(name: "Alex Rivera", color: "#0B7285") }
        )
        session.showFormatPalette = true

        let store = MessengerStore(
            dataDir: FileManager.default.temporaryDirectory.path,
            secureStore: CollabDummySecureStore(),
            oauthAuthorizer: CollabDummyOAuth()
        )
        store.alkemioNotifications = [
            FfiAlkemioNotificationItem(
                id: "n-1",
                category: "DOCUMENTS",
                kind: "DOCUMENT_MENTION",
                title: "Sofia Lind · Q3 Launch Plan",
                body: "Mentioned you in Q3 Launch Plan — ready for final review.",
                actorName: "Sofia Lind",
                actorAvatarMxc: nil,
                actorAvatarMonogram: "SL",
                actorAvatarColorIndex: 1,
                isRead: false,
                createdAtMs: 1_735_000_000_000,
                browserUrl: "https://alkem.io/memo/\(mock.docId)",
                documentTarget: FfiNotificationDocumentTarget(
                    id: mock.docId,
                    kind: .memo,
                    title: "Q3 Launch Plan",
                    url: "https://alkem.io/memo/\(mock.docId)"
                ),
                briefingSection: .needsYou
            ),
            FfiAlkemioNotificationItem(
                id: "n-2",
                category: "DOCUMENTS",
                kind: "DOCUMENT_UPDATED",
                title: "Marcus Chen · Architecture Map",
                body: "Added sync architecture diagram to Architecture Map.",
                actorName: "Marcus Chen",
                actorAvatarMxc: nil,
                actorAvatarMonogram: "MC",
                actorAvatarColorIndex: 2,
                isRead: false,
                createdAtMs: 1_734_990_000_000,
                browserUrl: "https://alkem.io/board/22222222-2222-2222-2222-222222222222",
                documentTarget: FfiNotificationDocumentTarget(
                    id: "22222222-2222-2222-2222-222222222222",
                    kind: .whiteboard,
                    title: "Architecture Map",
                    url: "https://alkem.io/board/22222222-2222-2222-2222-222222222222"
                ),
                briefingSection: .moved
            ),
            FfiAlkemioNotificationItem(
                id: "n-3",
                category: "SPACES",
                kind: "SPACE_UPDATE",
                title: "Elena Park · Product Engineering",
                body: "Posted a weekly status update in Product Engineering.",
                actorName: "Elena Park",
                actorAvatarMxc: nil,
                actorAvatarMonogram: "EP",
                actorAvatarColorIndex: 3,
                isRead: true,
                createdAtMs: 1_734_900_000_000,
                browserUrl: "https://alkem.io/spaces/product-engineering",
                documentTarget: nil,
                briefingSection: .earlier
            ),
        ]

        func renderPNG<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name, filename: String) throws {
            let hosted = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            hosted.appearance = NSAppearance(named: appearance)
            hosted.frame = CGRect(origin: .zero, size: size)
            hosted.layoutSubtreeIfNeeded()
            guard let rep = hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds) else {
                XCTFail("Failed to allocate bitmap rep for \(filename)")
                return
            }
            hosted.cacheDisplay(in: hosted.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(filename)")
                return
            }
            try png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(filename))
        }

        try renderPNG(
            AlkemioNotificationsFeedView(store: store).preferredColorScheme(.light),
            size: CGSize(width: 400, height: 520),
            appearance: .aqua,
            filename: "01-notifications-doc-targets-light.png"
        )
        try renderPNG(
            AlkemioNotificationsFeedView(store: store).preferredColorScheme(.dark),
            size: CGSize(width: 400, height: 520),
            appearance: .darkAqua,
            filename: "01-notifications-doc-targets-dark.png"
        )
        try renderPNG(
            MemoEditorWindowView(session: session).preferredColorScheme(.light),
            size: CGSize(width: 820, height: 640),
            appearance: .aqua,
            filename: "02-memo-window-light.png"
        )
        try renderPNG(
            MemoEditorWindowView(session: session).preferredColorScheme(.dark),
            size: CGSize(width: 820, height: 640),
            appearance: .darkAqua,
            filename: "02-memo-window-dark.png"
        )
        #endif
    }
}
