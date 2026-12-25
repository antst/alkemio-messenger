import AlkemioFFI
import Foundation
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

extension MessengerStore {
    /// Test-only hook to observe `openExternalURLInOS` without launching the system browser.
    @MainActor
    public static var openExternalURLOverride: ((URL) -> Void)?

    /// Opens an external HTTP(S) URL directly in the OS browser without re-entering SwiftUI's `openURL` environment.
    @MainActor
    public static func openExternalURLInOS(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return }
        if let override = openExternalURLOverride {
            override(url)
            return
        }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #elseif canImport(UIKit)
        UIApplication.shared.open(url)
        #endif
    }

    /// Dismisses any active iOS/iPadOS `.fullScreenCover` document viewer/editor (and tears down
    /// WOPI refresh timers / `wopi:<id>` & `pdf:<id>` `RoomInterest` slots) so navigating from a
    /// document's Discussion drawer or switching document kinds never leaves the destination hidden.
    /// Returns `true` if a cover was dismissed so cover-to-cover switches can sequence presentation.
    @discardableResult
    public func dismissActiveMobileDocumentCovers(
        keepingWopiId: String? = nil,
        keepingPdfId: String? = nil,
        keepingMemoId: String? = nil,
        keepingBoardId: String? = nil
    ) -> Bool {
        var didDismiss = false
        if let activeWopi = presentedIOSWopiDocId, activeWopi != keepingWopiId {
            closeWopiDocument(documentId: activeWopi)
            didDismiss = true
        }
        if let activePdf = presentedIOSPdfDocId, activePdf != keepingPdfId {
            closePdfDocument(documentId: activePdf)
            didDismiss = true
        }
        if let activeMemo = activeMobileDocumentId, activeMemo != keepingMemoId {
            closePopoutMemo(documentId: activeMemo)
            didDismiss = true
        }
        if let activeBoard = activeMobileWhiteboardId, activeBoard != keepingBoardId {
            activeMobileWhiteboardId = nil
            didDismiss = true
        }
        return didDismiss
    }

    /// Presents a mobile `.fullScreenCover` immediately when no prior cover was dismissed, or queues
    /// it in `pendingMobileCover` so the prior cover's real SwiftUI `onDismiss` callback presents it
    /// deterministically (zero timer/sleep race).
    public func presentMobileCoverAfterDismiss(
        didDismissPrevious: Bool,
        cover: PendingMobileDocumentCover
    ) {
        if didDismissPrevious {
            pendingMobileCover = cover
        } else {
            pendingMobileCover = nil
            applyMobileCover(cover)
        }
    }

    /// Invoked from each iOS `.fullScreenCover`'s `onDismiss` callback to present any queued
    /// replacement cover cleanly once the outgoing cover finishes dismissing.
    public func flushPendingMobileCoverIfNeeded() {
        guard activeMobileDocumentId == nil,
              activeMobileWhiteboardId == nil,
              presentedIOSWopiDocId == nil,
              presentedIOSPdfDocId == nil,
              let next = pendingMobileCover
        else { return }
        pendingMobileCover = nil
        applyMobileCover(next)
    }

    private func applyMobileCover(_ cover: PendingMobileDocumentCover) {
        switch cover {
        case .memo(let id):
            activeMobileDocumentId = id
        case .whiteboard(let id):
            activeMobileWhiteboardId = id
        case .wopi(let id):
            presentedIOSWopiDocId = id
        case .pdf(let id):
            presentedIOSPdfDocId = id
        }
    }

    /// Unified link router (`WP-M7-1c`): delegates URL classification to Rust `resolveAlkemioLink(url:)`
    /// and routes Chat, Document (Memo/Whiteboard/WOPI/PDF), Post, Space, or external URLs identically
    /// from Chats, Threads, Post Comments, Space Updates, Post bodies, DB `Link` records, Activity, and Push.
    @discardableResult
    public func openLink(
        _ rawUrl: String,
        openExternal: @escaping @MainActor (URL) -> Void = { MessengerStore.openExternalURLInOS($0) }
    ) async -> FfiAlkemioLinkTarget? {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let client else {
            if let url = URL(string: trimmed),
               let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
            {
                openExternal(url)
            }
            return nil
        }
        do {
            let target = try await client.resolveAlkemioLink(url: trimmed)
            switch target {
            case .chat(let roomId):
                dismissActiveMobileDocumentCovers()
                selectNavSection(.chats)
                selectRoom(roomId)
                onFocusMainWindow?()
            case .document(let docTarget):
                openDocument(
                    id: docTarget.id,
                    kind: docTarget.kind,
                    title: docTarget.title,
                    fallbackUrl: docTarget.url ?? trimmed,
                    discussionRoomId: docTarget.discussionRoomId,
                    openInBrowser: openExternal
                )
            case .post(let spaceId, let postId, _, let url):
                if !experimentalSpacesEnabled {
                    if let fallback = url ?? trimmed as String?, let parsed = URL(string: fallback) {
                        openExternal(parsed)
                    }
                    return target
                }
                dismissActiveMobileDocumentCovers()
                if showAlkemioNotificationsFeed {
                    spaceReturnTarget = SpaceReturnTarget(title: ClarityStrings.navActivity)
                } else if selectedNavSection == .chats, let currentRoom = selectedRoom {
                    spaceReturnTarget = SpaceReturnTarget(title: currentRoom.title, roomId: currentRoom.id)
                }
                if let spaceId, !spaceId.isEmpty {
                    await selectSpaceLens(spaceId, initialPostId: postId)
                    onFocusMainWindow?()
                } else if let url, let parsed = URL(string: url) {
                    openExternal(parsed)
                }
            case .space(let spaceId, _, let url):
                if !experimentalSpacesEnabled {
                    if let fallback = url ?? trimmed as String?, let parsed = URL(string: fallback) {
                        openExternal(parsed)
                    }
                    return target
                }
                dismissActiveMobileDocumentCovers()
                if showAlkemioNotificationsFeed {
                    spaceReturnTarget = SpaceReturnTarget(title: ClarityStrings.navActivity)
                } else if selectedNavSection == .chats, let currentRoom = selectedRoom {
                    spaceReturnTarget = SpaceReturnTarget(title: currentRoom.title, roomId: currentRoom.id)
                }
                await selectSpaceLens(spaceId)
                onFocusMainWindow?()
            case .externalUrl(let url):
                if let parsed = URL(string: url) {
                    openExternal(parsed)
                }
            }
            return target
        } catch {
            if let url = URL(string: trimmed),
               let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
            {
                openExternal(url)
            }
            return nil
        }
    }

    // MARK: - Spaces Switcher & Pinned Lenses

    public var pinnedSpaces: [FfiSpaceSummary] {
        spaces.filter { $0.isPinnedLocal }
    }

    public var activeSpaceSummary: FfiSpaceSummary? {
        guard let id = activeSpaceLensId else { return nil }
        return activeSpaceDetail?.summary ?? spaces.first(where: { $0.id == id })
    }

    public var visibleActiveSpaceStages: [FfiSpaceStage] {
        (activeSpaceDetail?.stages ?? [])
            .filter { !$0.isHidden }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    public var selectedSpacePost: FfiPostItem? {
        guard let id = selectedSpacePostId else { return nil }
        return activeSpacePosts.first(where: { $0.id == id })
    }

    public var selectedReviewResponse: FfiPostItem? {
        guard let id = selectedReviewResponseId else { return nil }
        return reviewResponses.first(where: { $0.id == id })
    }

    /// Instant paint from `cachedSpaces()`, followed by remote `listMySpaces()` +
    /// `listContinueWorking(limit: 12)` refresh.
    public func loadSpaces(refreshRemote: Bool = true) async {
        guard let client else { return }
        if let cached = try? client.cachedSpaces(), !cached.isEmpty {
            spaces = cached
        }
        guard refreshRemote else { return }
        isLoadingSpaces = true
        spacesError = nil
        let capturedEpoch = sessionEpoch
        defer {
            if sessionEpoch == capturedEpoch {
                isLoadingSpaces = false
            }
        }
        do {
            async let remoteSpaces = client.listMySpaces()
            async let remoteContinue = client.listContinueWorking(limit: 12)
            let fetchedSpaces = try await remoteSpaces
            let fetchedContinue = (try? await remoteContinue) ?? continueWorkingItems
            guard sessionEpoch == capturedEpoch else { return }
            spaces = fetchedSpaces
            continueWorkingItems = fetchedContinue
            lastSpacesRefreshAt = Date()
        } catch {
            guard sessionEpoch == capturedEpoch else { return }
            spacesError = UserFacingError.message(for: error)
        }
    }

    /// Pins or unpins a Space locally (`pinSpace`) — strictly local metadata, NEVER subscribes
    /// to any Matrix rooms.
    public func togglePinSpace(_ spaceId: String) {
        guard let idx = spaces.firstIndex(where: { $0.id == spaceId }) else { return }
        let nextPinned = !spaces[idx].isPinnedLocal
        if let client {
            do {
                try client.pinSpace(spaceUuid: spaceId, pinned: nextPinned)
            } catch {
                errorBanner = UserFacingError.message(for: error)
                return
            }
        }
        let old = spaces[idx]
        let updatedSummary = FfiSpaceSummary(
            id: old.id,
            parentId: old.parentId,
            parentTitle: old.parentTitle,
            handle: old.handle,
            displayName: old.displayName,
            tagline: old.tagline,
            url: old.url,
            kind: old.kind,
            status: old.status,
            depth: old.depth,
            audience: old.audience,
            memberCount: old.memberCount,
            currentStageName: old.currentStageName,
            avatarMonogram: old.avatarMonogram,
            avatarColorIndex: old.avatarColorIndex,
            isPinnedLocal: nextPinned,
            lastParticipatedAtMs: old.lastParticipatedAtMs
        )
        spaces[idx] = updatedSummary
        if let detail = activeSpaceDetail, detail.summary.id == spaceId {
            activeSpaceDetail = FfiSpaceDetail(
                summary: updatedSummary,
                description: detail.description,
                tags: detail.tags,
                stages: detail.stages,
                currentStageId: detail.currentStageId,
                subspaces: detail.subspaces,
                leads: detail.leads,
                host: detail.host,
                videoCallUrl: detail.videoCallUrl,
                updatesRoomId: detail.updatesRoomId,
                membership: detail.membership,
                can: detail.can
            )
        }
    }

    /// Selects a Space post in Column 3, immediately closing/releasing any active comments lease
    /// from the previously selected post so comments can never target the wrong post.
    public func selectSpacePost(_ postId: String?) {
        let changed = (selectedSpacePostId != postId)
        exitReviewMode()
        selectedSpacePostId = postId
        if changed, spaceDiscussion?.roomKind != .updates, spaceDiscussion != nil {
            Task { @MainActor [weak self] in
                await self?.closeSpaceDiscussion()
            }
        }
        syncSpaceLiveContext()
    }

    /// Activates a Space Lens (or clears it when `spaceId == nil`), releasing any prior
    /// on-demand `RoomInterest` leases and checking the one-time `Welcome` sheet state.
    public func selectSpaceLens(_ spaceId: String?, initialPostId: String? = nil) async {
        if spaceId != nil && !experimentalSpacesEnabled {
            return
        }
        spaceLoadEpoch &+= 1
        spacePostsEpoch &+= 1
        let myEpoch = spaceLoadEpoch
        let myPostsEpoch = spacePostsEpoch
        let capturedSession = sessionEpoch

        // Release any active Space discussion / updates RoomInterest leases and docked Memo before switching lens.
        closeDockedSpaceMemo(closeSession: true, promoteIfUnsaved: true)
        await closeSpaceDiscussion()
        guard spaceLoadEpoch == myEpoch && sessionEpoch == capturedSession else { return }

        activeSpaceLensId = spaceId
        isPlatformForumActive = false
        showSpaceSwitcherSidebar = false
        activeSpaceDetail = nil
        activeSpaceScope = .all
        activeSpaceStageId = nil
        activeSpacePosts = []
        activeSpacePostsEndCursor = nil
        activeSpacePostsHasMore = false
        isLoadingMoreSpacePosts = false
        activeSpaceMembers = []
        activeSpaceMembersEndCursor = nil
        activeSpaceMembersHasMore = false
        isLoadingMoreSpaceMembers = false
        selectedSpacePostId = initialPostId
        reviewModePostId = nil
        reviewResponses = []
        reviewResponsesEndCursor = nil
        reviewResponsesHasMore = false
        isLoadingMoreReviewResponses = false
        selectedReviewResponseId = nil
        showSpaceOutlineSheet = false
        showSpaceWelcomeSheet = false
        spacesError = nil

        guard let spaceId else { return }
        selectedNavSection = .spaces
        showAlkemioNotificationsFeed = false

        guard let client else { return }
        isLoadingSpaceDetail = true
        isLoadingSpacePosts = true
        defer {
            if spaceLoadEpoch == myEpoch && sessionEpoch == capturedSession {
                isLoadingSpaceDetail = false
                isLoadingSpacePosts = false
            }
        }

        // Check one-time Welcome sheet state from local SQLite lens store.
        let lensState = try? client.getSpaceLensState(spaceUuid: spaceId)
        if lensState?.welcomedAtMs == nil {
            showSpaceWelcomeSheet = true
        }
        if let savedStage = lensState?.activeStageId {
            activeSpaceStageId = savedStage
        }

        do {
            async let detailTask = client.getSpaceDetail(spaceUuid: spaceId)
            async let postsTask = client.listSpacePosts(
                spaceUuid: spaceId,
                stageUuid: activeSpaceStageId,
                kinds: nil,
                order: .manual,
                first: 50,
                after: nil
            )
            let detail = try await detailTask
            let page = try await postsTask
            guard spaceLoadEpoch == myEpoch && spacePostsEpoch == myPostsEpoch && sessionEpoch == capturedSession else { return }
            activeSpaceDetail = detail
            activeSpacePosts = page.items
            activeSpacePostsEndCursor = page.endCursor
            activeSpacePostsHasMore = page.hasNextPage
            if let initialPostId, page.items.contains(where: { $0.id == initialPostId }) {
                selectedSpacePostId = initialPostId
            } else if selectedSpacePostId == nil {
                selectedSpacePostId = page.items.first?.id
            }
            loadPostDrafts(spaceId: spaceId)
            refreshWatchedSpaceRooms(spaceId: spaceId)
            syncSpaceLiveContext()
        } catch {
            guard spaceLoadEpoch == myEpoch && sessionEpoch == capturedSession else { return }
            spacesError = UserFacingError.message(for: error)
        }
    }

    public func dismissSpaceWelcome(spaceId: String) {
        showSpaceWelcomeSheet = false
        guard let client else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        try? client.setSpaceLensState(
            state: FfiSpaceLensState(
                spaceId: spaceId,
                activeStageId: activeSpaceStageId,
                activePostId: selectedSpacePostId,
                activeResponseId: selectedReviewResponseId,
                welcomedAtMs: nowMs,
                updatedAtMs: nowMs
            )
        )
    }

    public func setSpaceScope(_ scope: SpaceWorkingScope) async {
        activeSpaceScope = scope
        if scope == .updates {
            if let updatesRoomId = activeSpaceDetail?.updatesRoomId {
                await openSpaceDiscussion(
                    roomId: updatesRoomId,
                    kind: .updates,
                    title: ClarityStrings.spacesScopeUpdates
                )
            }
        } else if spaceDiscussion?.roomKind == .updates {
            await closeSpaceDiscussion()
        }
    }

    public func setSpaceStage(_ stageId: String?) async {
        guard let spaceId = activeSpaceLensId else { return }
        spacePostsEpoch &+= 1
        let myPostsEpoch = spacePostsEpoch
        let capturedSession = sessionEpoch
        activeSpaceStageId = stageId
        activeSpacePostsEndCursor = nil
        activeSpacePostsHasMore = false
        isLoadingMoreSpacePosts = false
        spacesError = nil

        if let client {
            let existing = try? client.getSpaceLensState(spaceUuid: spaceId)
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
            try? client.setSpaceLensState(
                state: FfiSpaceLensState(
                    spaceId: spaceId,
                    activeStageId: stageId,
                    activePostId: selectedSpacePostId,
                    activeResponseId: selectedReviewResponseId,
                    welcomedAtMs: existing?.welcomedAtMs,
                    updatedAtMs: nowMs
                )
            )
            isLoadingSpacePosts = true
            defer {
                if spacePostsEpoch == myPostsEpoch && sessionEpoch == capturedSession {
                    isLoadingSpacePosts = false
                }
            }
            do {
                let page = try await client.listSpacePosts(
                    spaceUuid: spaceId,
                    stageUuid: stageId,
                    kinds: nil,
                    order: .manual,
                    first: 50,
                    after: nil
                )
                guard spacePostsEpoch == myPostsEpoch && sessionEpoch == capturedSession else { return }
                activeSpacePosts = page.items
                activeSpacePostsEndCursor = page.endCursor
                activeSpacePostsHasMore = page.hasNextPage
            } catch {
                guard spacePostsEpoch == myPostsEpoch && sessionEpoch == capturedSession else { return }
                spacesError = UserFacingError.message(for: error)
            }
        }
    }

    public func loadMoreSpacePosts() async {
        guard let client,
              let spaceId = activeSpaceLensId,
              activeSpacePostsHasMore,
              let cursor = activeSpacePostsEndCursor,
              !isLoadingMoreSpacePosts
        else { return }
        isLoadingMoreSpacePosts = true
        let myPostsEpoch = spacePostsEpoch
        let capturedSession = sessionEpoch
        defer {
            if spacePostsEpoch == myPostsEpoch && sessionEpoch == capturedSession {
                isLoadingMoreSpacePosts = false
            }
        }
        do {
            let page = try await client.listSpacePosts(
                spaceUuid: spaceId,
                stageUuid: activeSpaceStageId,
                kinds: nil,
                order: .manual,
                first: 50,
                after: cursor
            )
            guard spacePostsEpoch == myPostsEpoch && sessionEpoch == capturedSession else { return }
            let existingIds = Set(activeSpacePosts.map(\.id))
            let newItems = page.items.filter { !existingIds.contains($0.id) }
            activeSpacePosts.append(contentsOf: newItems)
            activeSpacePostsEndCursor = page.endCursor
            activeSpacePostsHasMore = page.hasNextPage
        } catch {
            guard spacePostsEpoch == myPostsEpoch && sessionEpoch == capturedSession else { return }
            errorBanner = UserFacingError.message(for: error)
        }
    }

    public func openSpaceOutline() async {
        showSpaceOutlineSheet = true
        guard let client, let spaceId = activeSpaceLensId else { return }
        if let page = try? await client.listSpaceMembers(
            spaceUuid: spaceId,
            terms: nil,
            first: 50,
            after: nil
        ), activeSpaceLensId == spaceId {
            activeSpaceMembers = page.items
            activeSpaceMembersEndCursor = page.endCursor
            activeSpaceMembersHasMore = page.hasNextPage
        }
    }

    public func loadMoreSpaceMembers() async {
        guard let client,
              let spaceId = activeSpaceLensId,
              activeSpaceMembersHasMore,
              let cursor = activeSpaceMembersEndCursor,
              !isLoadingMoreSpaceMembers
        else { return }
        isLoadingMoreSpaceMembers = true
        defer { isLoadingMoreSpaceMembers = false }
        if let page = try? await client.listSpaceMembers(
            spaceUuid: spaceId,
            terms: nil,
            first: 50,
            after: cursor
        ), activeSpaceLensId == spaceId {
            let existingIds = Set(activeSpaceMembers.map(\.id))
            activeSpaceMembers.append(contentsOf: page.items.filter { !existingIds.contains($0.id) })
            activeSpaceMembersEndCursor = page.endCursor
            activeSpaceMembersHasMore = page.hasNextPage
        }
    }

    public func joinActiveSpace() async {
        guard let client, let spaceId = activeSpaceLensId else { return }
        do {
            try await client.joinSpace(spaceUuid: spaceId)
            await selectSpaceLens(spaceId, initialPostId: selectedSpacePostId)
            await loadSpaces(refreshRemote: true)
        } catch {
            errorBanner = UserFacingError.message(for: error)
        }
    }

    /// Explicit poll submission (`votePoll`) — NEVER called automatically on option tap.
    public func voteSpacePoll(postId: String, optionIds: [String]) async {
        guard let client, !optionIds.isEmpty else { return }
        do {
            let updated = try await client.votePoll(postUuid: postId, optionUuids: optionIds)
            votedPollPostIds.insert(postId)
            if let idx = activeSpacePosts.firstIndex(where: { $0.id == postId }) {
                activeSpacePosts[idx] = updated
            }
            if let idx = reviewResponses.firstIndex(where: { $0.id == postId }) {
                reviewResponses[idx] = updated
            }
        } catch {
            errorBanner = UserFacingError.message(for: error)
        }
    }

    // MARK: - Review Mode (Callout Responses)

    public func openReviewMode(for post: FfiPostItem) async {
        reviewModePostId = post.id
        selectedSpacePostId = post.id
        reviewResponses = []
        selectedReviewResponseId = nil
        syncSpaceLiveContext()
        guard let client else { return }
        do {
            let page = try await client.listPostResponses(
                postUuid: post.id,
                mineOnly: false,
                order: .newest,
                first: 50,
                after: nil
            )
            guard reviewModePostId == post.id else { return }
            reviewResponses = page.items
            reviewResponsesEndCursor = page.endCursor
            reviewResponsesHasMore = page.hasNextPage
            if let first = page.items.first {
                selectReviewResponse(first.id)
            } else {
                selectedReviewResponseId = nil
                if spaceDiscussion != nil, spaceDiscussion?.roomKind != .updates {
                    await closeSpaceDiscussion()
                }
            }
        } catch {
            errorBanner = UserFacingError.message(for: error)
        }
    }

    public func loadMoreReviewResponses() async {
        guard let client,
              let postId = reviewModePostId,
              reviewResponsesHasMore,
              let cursor = reviewResponsesEndCursor,
              !isLoadingMoreReviewResponses
        else { return }
        isLoadingMoreReviewResponses = true
        defer { isLoadingMoreReviewResponses = false }
        if let page = try? await client.listPostResponses(
            postUuid: postId,
            mineOnly: false,
            order: .newest,
            first: 50,
            after: cursor
        ), reviewModePostId == postId {
            let existingIds = Set(reviewResponses.map(\.id))
            reviewResponses.append(contentsOf: page.items.filter { !existingIds.contains($0.id) })
            reviewResponsesEndCursor = page.endCursor
            reviewResponsesHasMore = page.hasNextPage
        }
    }

    public func exitReviewMode() {
        let wasInReview = (reviewModePostId != nil)
        reviewModePostId = nil
        reviewResponses = []
        reviewResponsesEndCursor = nil
        reviewResponsesHasMore = false
        selectedReviewResponseId = nil
        if wasInReview {
            syncSpaceLiveContext()
        }
        guard wasInReview, spaceDiscussion != nil, spaceDiscussion?.roomKind != .updates else { return }
        if let callout = selectedSpacePost, let room = callout.room, callout.commentsEnabled {
            Task { @MainActor [weak self] in
                await self?.openSpaceDiscussion(
                    roomId: room.id,
                    kind: room.kind,
                    title: callout.title,
                    canSend: room.canCreateMessage
                )
            }
        } else {
            Task { @MainActor [weak self] in
                await self?.closeSpaceDiscussion()
            }
        }
    }

    /// Selects a response inside Review Mode and keeps an open Discussion drawer following that
    /// response's comments room (`SPACES-UX-CONCEPT.md §3.2`). If the newly selected response has no
    /// comments room (or comments disabled), closes Discussion so the composer never targets a stale response.
    public func selectReviewResponse(_ responseId: String) {
        let changed = (selectedReviewResponseId != responseId)
        selectedReviewResponseId = responseId
        syncSpaceLiveContext()
        guard let currentDiscussion = spaceDiscussion, currentDiscussion.roomKind != .updates else { return }
        if let response = reviewResponses.first(where: { $0.id == responseId }),
           let room = response.room,
           response.commentsEnabled
        {
            if changed || currentDiscussion.roomId != room.id || currentDiscussion.title != response.title {
                Task { @MainActor [weak self] in
                    await self?.openSpaceDiscussion(
                        roomId: room.id,
                        kind: room.kind,
                        title: response.title,
                        canSend: room.canCreateMessage
                    )
                }
            }
        } else {
            Task { @MainActor [weak self] in
                await self?.closeSpaceDiscussion()
            }
        }
    }

    /// Steps `J` (+1) / `K` (-1) across the Review Mode response queue.
    @discardableResult
    public func stepReviewResponse(delta: Int) -> Bool {
        guard reviewModePostId != nil, !reviewResponses.isEmpty else { return false }
        let currentIdx = selectedReviewResponseId.flatMap { id in
            reviewResponses.firstIndex(where: { $0.id == id })
        } ?? 0
        let nextIdx = max(0, min(reviewResponses.count - 1, currentIdx + delta))
        guard nextIdx != currentIdx || selectedReviewResponseId == nil else { return false }
        selectReviewResponse(reviewResponses[nextIdx].id)
        return true
    }

    public func isReviewParentExpanded(forCalloutId calloutId: String) -> Bool {
        reviewParentExpandedByCalloutId[calloutId] ?? false
    }

    public func setReviewParentExpanded(_ expanded: Bool, forCalloutId calloutId: String) {
        reviewParentExpandedByCalloutId[calloutId] = expanded
    }

    /// Desktop/iPad `Spaces` rail icon behavior (`SPACES-UX-CONCEPT.md §3.2`):
    /// - From Chats/Activity: restores last active Space lens (or Switcher on cold launch).
    /// - While already in Spaces with an active lens: toggles sidebar-only Switcher, keeping
    ///   Column 3's active item open.
    /// Bootstraps Spaces data, drafts, Forum, and live context when `experimentalSpacesEnabled`
    /// is enabled (called on sign-in when enabled, or immediately on `false -> true` toggle).
    /// Coalesced via `experimentalSpacesBootstrapTask` so rapid toggles never launch duplicate
    /// bootstrap passes, and re-checks `experimentalSpacesEnabled` + `sessionEpoch` after awaits.
    public func bootstrapExperimentalSpaces() {
        guard experimentalSpacesEnabled, experimentalSpacesBootstrapTask == nil else { return }
        let capturedEpoch = sessionEpoch
        loadPostDrafts()
        experimentalSpacesBootstrapTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.sessionEpoch == capturedEpoch {
                    self.experimentalSpacesBootstrapTask = nil
                }
            }
            guard let self, self.sessionEpoch == capturedEpoch, self.experimentalSpacesEnabled else { return }
            await self.loadSpaces(refreshRemote: true)
            guard !Task.isCancelled, self.sessionEpoch == capturedEpoch, self.experimentalSpacesEnabled else { return }
            await self.loadPlatformForum()
            guard !Task.isCancelled, self.sessionEpoch == capturedEpoch, self.experimentalSpacesEnabled else { return }
            if self.spaceLiveSubscription == nil {
                await self.startSpaceLiveEventsSubscription()
            }
            guard !Task.isCancelled, self.sessionEpoch == capturedEpoch, self.experimentalSpacesEnabled else { return }
            self.syncSpaceLiveContext()
        }
    }

    /// Tears down all Spaces runtime state immediately when `experimentalSpacesEnabled` toggles
    /// `true -> false`, returning cleanly to `.chats` if currently viewing Spaces.
    /// Keeps `spaceLiveSubscription` alive so `.notificationsUnreadCountChanged` continues updating
    /// the Activity badge live while clearing `liveContext` to empty.
    public func teardownExperimentalSpaces() {
        experimentalSpacesBootstrapTask?.cancel()
        experimentalSpacesBootstrapTask = nil
        closeDockedSpaceMemo(closeSession: true, promoteIfUnsaved: true)
        if spaceDiscussion != nil {
            Task { @MainActor [weak self] in
                await self?.closeSpaceDiscussion()
            }
        }
        exitReviewMode()
        activeSpaceLensId = nil
        activeSpaceDetail = nil
        activeSpacePosts = []
        selectedSpacePostId = nil
        showSpaceSwitcherSidebar = false
        isPlatformForumActive = false
        selectedForumPostId = nil
        spaceReturnTarget = nil
        if selectedNavSection == .spaces {
            selectNavSection(.chats)
        } else {
            syncSpaceLiveContext()
        }
    }

    public func handleSpacesRailTap() {
        guard experimentalSpacesEnabled else { return }
        if !isSpacesSectionActive {
            showSpaceSwitcherSidebar = false
            selectNavSection(.spaces)
        } else if activeSpaceLensId != nil {
            showSpaceSwitcherSidebar.toggle()
        } else {
            showSpaceSwitcherSidebar = false
        }
    }

    /// Opens the sidebar-only Switcher from a Space Lens header's `‹` button on Desktop/iPad,
    /// preserving the active item in Column 3 (`SPACES-UX-CONCEPT.md §3.2`).
    public func openSpacesSwitcherSidebar() {
        showSpaceSwitcherSidebar = true
    }

    /// Returns `true` for personal mentions (excluding organization mentions) whose attention
    /// clears immediately upon opening (`SPACES-UX-CONCEPT.md §3.4`), delegated directly to Rust FFI.
    public static func isPersonalMentionNotification(_ item: FfiAlkemioNotificationItem) -> Bool {
        AlkemioFFI.isPersonalMentionNotification(kind: item.kind)
    }

    /// Opens an Activity item from the briefing, anchoring the `Needs you` queue snapshot (so the
    /// 1s dwell timer never hides `Next`/`Done`) and clearing attention immediately for personal mentions.
    public func openActivityItemFromBriefing(
        _ item: FfiAlkemioNotificationItem,
        needsYouQueueIds: [String]
    ) {
        if needsYouQueueIds.contains(item.id) {
            activityQueueSnapshotIds = needsYouQueueIds
        } else {
            activityQueueSnapshotIds = []
        }
        selectNotification(item.id, startDwellTimer: true)
        if Self.isPersonalMentionNotification(item) {
            persistOpenedPersonalMention(notificationId: item.id)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let ok = await self.markAlkemioNotificationRead(id: item.id)
                if ok {
                    self.completeActivityAttention(notificationId: item.id)
                }
            }
        }
    }

    /// Marks an Activity item's attention requirement as completed (`§3.4`) — e.g. opening a
    /// mention or completing a queue item (persisting opened personal mentions across restart).
    public func completeActivityAttention(notificationId: String) {
        completedActivityQueueItemIds.insert(notificationId)
        if let item = alkemioNotifications.first(where: { $0.id == notificationId }),
           Self.isPersonalMentionNotification(item)
        {
            persistOpenedPersonalMention(notificationId: notificationId)
        }
    }

    // MARK: - On-Demand RoomInterest Named Slots (Comments & Updates, Rust-owned)

    public func openSpaceDiscussion(
        roomId: String,
        kind: FfiRoomKind,
        title: String,
        highlightMessageId: String? = nil,
        canSend: Bool = true
    ) async {
        spaceDiscussionEpoch &+= 1
        let myEpoch = spaceDiscussionEpoch
        let capturedSession = sessionEpoch

        var initialItems: [FfiTimelineItem] = []
        if let client, let cached = try? client.cachedTimeline(roomUuid: roomId, beforeTsMs: nil, limit: 100) {
            initialItems = cached
        }

        spaceDiscussion = SpaceDiscussionContext(
            roomId: roomId,
            roomKind: kind,
            title: title,
            items: initialItems,
            highlightedMessageId: highlightMessageId,
            draftText: spaceDiscussion?.roomId == roomId ? (spaceDiscussion?.draftText ?? "") : "",
            canSend: canSend,
            isLoading: true
        )

        guard let client else {
            spaceDiscussion?.isLoading = false
            return
        }

        do {
            try await client.setRoomInterestSlot(slot: "main", roomUuid: roomId, kind: kind)
            guard spaceDiscussionEpoch == myEpoch && sessionEpoch == capturedSession else {
                if sessionEpoch == capturedSession {
                    if let current = spaceDiscussion {
                        try? await client.setRoomInterestSlot(slot: "main", roomUuid: current.roomId, kind: current.roomKind)
                    } else {
                        try? await client.setRoomInterestSlot(slot: "main", roomUuid: nil, kind: kind)
                    }
                }
                return
            }

            if let highlightMessageId, !highlightMessageId.isEmpty {
                let page = try await client.fetchRoomMessageContext(
                    roomUuid: roomId,
                    eventUuid: highlightMessageId,
                    limit: 20
                )
                guard spaceDiscussionEpoch == myEpoch && sessionEpoch == capturedSession else { return }
                spaceDiscussion?.items = page.items
                spaceDiscussion?.highlightedMessageId = page.targetEventFound ? highlightMessageId : nil
                spaceDiscussion?.isLoading = false
            } else {
                _ = try? await client.fetchRoomHistory(roomUuid: roomId, fromToken: nil, limit: 50)
                guard spaceDiscussionEpoch == myEpoch && sessionEpoch == capturedSession else { return }
                refreshSpaceDiscussionTimeline(for: roomId)
                spaceDiscussion?.isLoading = false
            }
        } catch {
            guard spaceDiscussionEpoch == myEpoch && sessionEpoch == capturedSession else { return }
            spaceDiscussion?.isLoading = false
            spaceDiscussion?.errorMessage = UserFacingError.message(for: error)
        }
    }

    public func closeSpaceDiscussion() async {
        spaceDiscussionEpoch &+= 1
        let previousKind = spaceDiscussion?.roomKind ?? .comments
        spaceDiscussion = nil
        if let client {
            try? await client.setRoomInterestSlot(slot: "main", roomUuid: nil, kind: previousKind)
        }
    }

    public func releaseAllRoomInterestLeases() async {
        spaceDiscussionEpoch &+= 1
        spaceDiscussion = nil
        wopiDiscussionsByDocId.removeAll()
        pdfDiscussionsByDocId.removeAll()
        if let client {
            try? await client.clearAllRoomInterestSlots()
        }
    }

    public func refreshSpaceDiscussionTimeline(for roomId: String) {
        guard let client,
              let cached = try? client.cachedTimeline(roomUuid: roomId, beforeTsMs: nil, limit: 100)
        else { return }
        if spaceDiscussion?.roomId == roomId {
            spaceDiscussion?.items = cached
        }
        for (docId, ctx) in wopiDiscussionsByDocId where ctx.roomId == roomId {
            wopiDiscussionsByDocId[docId]?.items = cached
        }
        for (docId, ctx) in pdfDiscussionsByDocId where ctx.roomId == roomId {
            pdfDiscussionsByDocId[docId]?.items = cached
        }
    }

    public func quoteInSpaceDiscussion(_ excerpt: String, post: FfiPostItem? = nil) async {
        let cleaned = excerpt
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n")
            .map { "> \($0)" }
            .joined(separator: "\n")
        guard !cleaned.isEmpty else { return }

        if spaceDiscussion == nil, let post, let room = post.room {
            await openSpaceDiscussion(
                roomId: room.id,
                kind: room.kind,
                title: post.title,
                canSend: room.canCreateMessage
            )
        }
        guard var discussion = spaceDiscussion else { return }
        if discussion.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            discussion.draftText = "\(cleaned)\n\n"
        } else {
            let sep: String
            if discussion.draftText.hasSuffix("\n\n") {
                sep = ""
            } else if discussion.draftText.hasSuffix("\n") {
                sep = "\n"
            } else {
                sep = "\n\n"
            }
            discussion.draftText += "\(sep)\(cleaned)\n\n"
        }
        spaceDiscussion = discussion
    }

    public func sendSpaceDiscussionMessage() async {
        guard let client, let discussion = spaceDiscussion else { return }
        let raw = discussion.draftText
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        spaceDiscussion?.draftText = ""
        do {
            _ = try await client.sendTextMessage(
                roomUuid: discussion.roomId,
                plain: trimmed,
                html: nil,
                replyToUuid: nil,
                threadRootUuid: nil,
                mentionUserIds: [],
                mentionSpans: [],
                mentionRoom: false
            )
            refreshSpaceDiscussionTimeline(for: discussion.roomId)
        } catch {
            if spaceDiscussion?.draftText.isEmpty == true {
                spaceDiscussion?.draftText = raw
            }
            errorBanner = "Couldn't send comment: \(UserFacingError.message(for: error))"
        }
    }

    // MARK: - Actionable Activity Briefing (Invitations & Comment Deep-Links)

    /// Responds to an actionable Space invitation using the Rust-resolved `FfiInvitationAction`
    /// (`acceptEvent` / `rejectEvent`), with zero client-side verb heuristics or N+1 probes.
    public func respondToActivityInvitation(
        notificationId: String,
        action: FfiInvitationAction,
        accept: Bool
    ) async {
        guard let client else { return }
        let eventVerb = accept ? action.acceptEvent : action.rejectEvent
        do {
            try await client.respondToMembershipRequest(requestUuid: action.requestId, event: eventVerb)
            respondedRequestIds.insert(action.requestId)
            await markAlkemioNotificationRead(id: notificationId)
            await loadSpaces(refreshRemote: true)
            await loadAlkemioNotifications(reset: true)
        } catch {
            errorBanner = UserFacingError.message(for: error)
        }
    }

    public func openNotificationCommentDeepLink(_ item: FfiAlkemioNotificationItem) async {
        if let roomId = matchedChatRoomId(for: item) {
            await markAlkemioNotificationRead(id: item.id)
            selectNavSection(.chats)
            selectRoom(roomId)
            return
        }
        if !experimentalSpacesEnabled {
            await markAlkemioNotificationRead(id: item.id)
            if let url = MessengerStore.resolvedActivityHttpUrl(for: item) {
                MessengerStore.openExternalURLInOS(url)
            }
            return
        }
        await markAlkemioNotificationRead(id: item.id)
        guard let roomId = item.targetRoomId, !roomId.isEmpty else { return }
        spaceReturnTarget = SpaceReturnTarget(title: ClarityStrings.navActivity)
        if let spaceId = item.targetSpaceId, !spaceId.isEmpty {
            await selectSpaceLens(spaceId, initialPostId: item.targetPostId)
        }
        await openSpaceDiscussion(
            roomId: roomId,
            kind: .comments,
            title: item.title,
            highlightMessageId: item.targetMessageId
        )
    }

    // MARK: - Collabora Office (`WOPI`) Isolated Document Sessions

    public func registerWopiWindowInstance(documentId: String) -> UUID {
        let token = UUID()
        wopiInstanceTokensByDocId[documentId] = token
        openWopiWindowIds.insert(documentId)
        return token
    }

    public func openWopiDocument(
        documentId: String,
        webUrl: String? = nil,
        discussionRoomId: String? = nil,
        discussionTitle: String? = nil,
        isBackgroundRefresh: Bool = false,
        forceReload: Bool = false
    ) async {
        guard let client else { return }
        if let webUrl, !webUrl.isEmpty {
            wopiWebUrlByDocId[documentId] = webUrl
        }
        if let discussionRoomId {
            wopiDiscussionMetaByDocId[documentId] = (
                roomId: discussionRoomId,
                title: discussionTitle ?? ClarityStrings.spacesDiscussion
            )
        }
        if !isBackgroundRefresh {
            let dismissed = dismissActiveMobileDocumentCovers(keepingWopiId: documentId)
            openWopiWindowIds.insert(documentId)
            #if os(macOS)
            onOpenWopiWindow?(documentId)
            #else
            presentMobileCoverAfterDismiss(didDismissPrevious: dismissed, cover: .wopi(documentId))
            #endif
            // Clicking an already-open document brings the existing window forward without re-minting.
            if !forceReload && wopiSessionsByDocId[documentId] != nil {
                return
            }
            wopiLoadingDocIds.insert(documentId)
            wopiErrorByDocId[documentId] = nil
        }

        let capturedSession = sessionEpoch
        do {
            let session = try await client.openWopiDocument(documentUuid: documentId)
            guard sessionEpoch == capturedSession else { return }
            if isBackgroundRefresh && wopiSessionsByDocId[documentId] == nil {
                // Window was closed while refresh was in flight.
                return
            }
            wopiSessionsByDocId[documentId] = session
            wopiLoadingDocIds.remove(documentId)
            wopiErrorByDocId[documentId] = nil
            wopiRefreshWarningByDocId[documentId] = nil
            scheduleWopiSessionRefresh(for: documentId, expiresAtMs: session.expiresAtMs)
        } catch {
            guard sessionEpoch == capturedSession else { return }
            wopiLoadingDocIds.remove(documentId)
            if isBackgroundRefresh, let existing = wopiSessionsByDocId[documentId] {
                // Keep the live WebView open and retry per Rust `computeWopiRetryDelayMs`.
                wopiRefreshWarningByDocId[documentId] = "Session refresh failed — click Reload if saving stops working."
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
                if let retryMs = computeWopiRetryDelayMs(expiresAtMs: existing.expiresAtMs, nowMs: nowMs) {
                    scheduleWopiRetry(for: documentId, delaySeconds: Double(retryMs) / 1000.0)
                }
            } else {
                wopiErrorByDocId[documentId] = UserFacingError.message(for: error)
            }
        }
    }

    public func openWopiDiscussion(
        documentId: String,
        roomId: String,
        title: String,
        highlightMessageId: String? = nil,
        canSend: Bool = true
    ) async {
        let nextEpoch = (wopiDiscussionEpochsByDocId[documentId] ?? 0) &+ 1
        wopiDiscussionEpochsByDocId[documentId] = nextEpoch
        let capturedSession = sessionEpoch
        let slotName = "wopi:\(documentId)"

        var initialItems: [FfiTimelineItem] = []
        if let client, let cached = try? client.cachedTimeline(roomUuid: roomId, beforeTsMs: nil, limit: 100) {
            initialItems = cached
        }
        wopiDiscussionVisibleByDocId[documentId] = true
        wopiDiscussionsByDocId[documentId] = SpaceDiscussionContext(
            roomId: roomId,
            roomKind: .comments,
            title: title,
            items: initialItems,
            highlightedMessageId: highlightMessageId,
            draftText: wopiDiscussionsByDocId[documentId]?.roomId == roomId
                ? (wopiDiscussionsByDocId[documentId]?.draftText ?? "")
                : "",
            canSend: canSend,
            isLoading: true
        )

        guard let client else {
            wopiDiscussionsByDocId[documentId]?.isLoading = false
            return
        }

        do {
            try await client.setRoomInterestSlot(slot: slotName, roomUuid: roomId, kind: .comments)
            guard wopiDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else {
                if sessionEpoch == capturedSession {
                    if let current = wopiDiscussionsByDocId[documentId] {
                        try? await client.setRoomInterestSlot(slot: slotName, roomUuid: current.roomId, kind: .comments)
                    } else {
                        try? await client.setRoomInterestSlot(slot: slotName, roomUuid: nil, kind: .comments)
                    }
                }
                return
            }
            if let highlightMessageId, !highlightMessageId.isEmpty {
                let page = try await client.fetchRoomMessageContext(
                    roomUuid: roomId,
                    eventUuid: highlightMessageId,
                    limit: 20
                )
                guard wopiDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else { return }
                wopiDiscussionsByDocId[documentId]?.items = page.items
                wopiDiscussionsByDocId[documentId]?.highlightedMessageId = page.targetEventFound ? highlightMessageId : nil
                wopiDiscussionsByDocId[documentId]?.isLoading = false
            } else {
                _ = try? await client.fetchRoomHistory(roomUuid: roomId, fromToken: nil, limit: 50)
                guard wopiDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else { return }
                refreshSpaceDiscussionTimeline(for: roomId)
                wopiDiscussionsByDocId[documentId]?.isLoading = false
            }
        } catch {
            guard wopiDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else { return }
            wopiDiscussionsByDocId[documentId]?.isLoading = false
            wopiDiscussionsByDocId[documentId]?.errorMessage = UserFacingError.message(for: error)
        }
    }

    public func closeWopiDiscussion(documentId: String) async {
        wopiDiscussionEpochsByDocId[documentId] = (wopiDiscussionEpochsByDocId[documentId] ?? 0) &+ 1
        wopiDiscussionVisibleByDocId[documentId] = false
        wopiDiscussionsByDocId.removeValue(forKey: documentId)
        if let client {
            try? await client.setRoomInterestSlot(slot: "wopi:\(documentId)", roomUuid: nil, kind: .comments)
        }
    }

    public func sendWopiDiscussionMessage(documentId: String) async {
        guard let client, let discussion = wopiDiscussionsByDocId[documentId] else { return }
        let raw = discussion.draftText
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        wopiDiscussionsByDocId[documentId]?.draftText = ""
        do {
            _ = try await client.sendTextMessage(
                roomUuid: discussion.roomId,
                plain: trimmed,
                html: nil,
                replyToUuid: nil,
                threadRootUuid: nil,
                mentionUserIds: [],
                mentionSpans: [],
                mentionRoom: false
            )
            refreshSpaceDiscussionTimeline(for: discussion.roomId)
        } catch {
            if wopiDiscussionsByDocId[documentId]?.draftText.isEmpty == true {
                wopiDiscussionsByDocId[documentId]?.draftText = raw
            }
            errorBanner = "Couldn't send comment: \(UserFacingError.message(for: error))"
        }
    }

    public func closeWopiDocument(documentId: String, instanceToken: UUID? = nil) {
        if let instanceToken,
           let currentToken = wopiInstanceTokensByDocId[documentId],
           currentToken != instanceToken
        {
            // Stale `.onDisappear` from an older window instance — never wipe a newly reopened window!
            return
        }
        wopiInstanceTokensByDocId.removeValue(forKey: documentId)
        openWopiWindowIds.remove(documentId)
        wopiRefreshTasksByDocId[documentId]?.cancel()
        wopiRefreshTasksByDocId.removeValue(forKey: documentId)
        wopiSessionsByDocId.removeValue(forKey: documentId)
        wopiErrorByDocId.removeValue(forKey: documentId)
        wopiRefreshWarningByDocId.removeValue(forKey: documentId)
        wopiWebUrlByDocId.removeValue(forKey: documentId)
        wopiLoadingDocIds.remove(documentId)
        wopiDiscussionVisibleByDocId.removeValue(forKey: documentId)
        wopiDiscussionMetaByDocId.removeValue(forKey: documentId)
        if wopiDiscussionsByDocId[documentId] != nil {
            Task { @MainActor [weak self] in
                await self?.closeWopiDiscussion(documentId: documentId)
            }
        }
        if presentedIOSWopiDocId == documentId {
            presentedIOSWopiDocId = nil
        }
    }

    private func scheduleWopiSessionRefresh(for documentId: String, expiresAtMs: Int64) {
        wopiRefreshTasksByDocId[documentId]?.cancel()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        guard let delayMs = computeWopiRefreshDelayMs(
            expiresAtMs: expiresAtMs,
            nowMs: nowMs
        ) else {
            return
        }
        scheduleWopiRetry(for: documentId, delaySeconds: Double(delayMs) / 1000.0)
    }

    private func scheduleWopiRetry(for documentId: String, delaySeconds: Double) {
        wopiRefreshTasksByDocId[documentId]?.cancel()
        let capturedSession = sessionEpoch
        let clampedDelay = max(1.0, delaySeconds)
        wopiRefreshTasksByDocId[documentId] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(clampedDelay * 1_000_000_000))
            guard !Task.isCancelled,
                  let self,
                  self.sessionEpoch == capturedSession,
                  self.wopiSessionsByDocId[documentId] != nil
            else { return }
            await self.openWopiDocument(documentId: documentId, isBackgroundRefresh: true)
        }
    }

    // MARK: - Native In-App PDFKit Viewer (`WP-M7-1c`)

    public func registerPdfWindowInstance(documentId: String) -> UUID {
        let token = UUID()
        pdfInstanceTokensByDocId[documentId] = token
        openPdfWindowIds.insert(documentId)
        return token
    }

    public func reloadPdfDocument(documentId: String) async {
        await openPdfDocument(documentId: documentId, forceReload: true)
    }

    public func openPdfDocument(
        documentId: String,
        webUrl: String? = nil,
        discussionRoomId: String? = nil,
        discussionTitle: String? = nil,
        forceReload: Bool = false
    ) async {
        guard let client else { return }
        if let webUrl, !webUrl.isEmpty {
            pdfWebUrlByDocId[documentId] = webUrl
        }
        if let discussionRoomId, !discussionRoomId.isEmpty {
            pdfDiscussionMetaByDocId[documentId] = (
                roomId: discussionRoomId,
                title: discussionTitle ?? ClarityStrings.spacesDiscussion
            )
        }
        let dismissed = dismissActiveMobileDocumentCovers(keepingPdfId: documentId)
        openPdfWindowIds.insert(documentId)
        #if os(macOS)
        onOpenPdfWindow?(documentId)
        #else
        presentMobileCoverAfterDismiss(didDismissPrevious: dismissed, cover: .pdf(documentId))
        #endif
        if !forceReload && pdfDocumentsByDocId[documentId] != nil {
            return
        }
        let nextOpenEpoch = (pdfOpenEpochsByDocId[documentId] ?? 0) &+ 1
        pdfOpenEpochsByDocId[documentId] = nextOpenEpoch
        pdfLoadingDocIds.insert(documentId)
        pdfErrorByDocId[documentId] = nil

        let capturedSession = sessionEpoch
        do {
            let cached: FfiCachedPdfDocument
            if forceReload {
                cached = try await client.reloadDocumentPdf(documentUuid: documentId)
            } else {
                cached = try await client.fetchDocumentPdf(documentUuid: documentId)
            }
            guard sessionEpoch == capturedSession,
                  pdfOpenEpochsByDocId[documentId] == nextOpenEpoch,
                  openPdfWindowIds.contains(documentId)
            else { return }
            pdfDocumentsByDocId[documentId] = cached
            if forceReload {
                pdfReloadGenerationByDocId[documentId] = (pdfReloadGenerationByDocId[documentId] ?? 0) + 1
            }
            if let canonicalUrl = cached.url, !canonicalUrl.isEmpty {
                pdfWebUrlByDocId[documentId] = canonicalUrl
            }
            if let roomId = cached.discussionRoomId, !roomId.isEmpty {
                pdfDiscussionMetaByDocId[documentId] = (
                    roomId: roomId,
                    title: cached.title.isEmpty ? ClarityStrings.spacesDiscussion : cached.title
                )
            }
            pdfLoadingDocIds.remove(documentId)
            pdfErrorByDocId[documentId] = nil
        } catch {
            guard sessionEpoch == capturedSession,
                  pdfOpenEpochsByDocId[documentId] == nextOpenEpoch,
                  openPdfWindowIds.contains(documentId)
            else { return }
            pdfLoadingDocIds.remove(documentId)
            pdfErrorByDocId[documentId] = UserFacingError.message(for: error)
        }
    }

    public func openPdfDiscussion(
        documentId: String,
        roomId: String,
        title: String,
        highlightMessageId: String? = nil,
        canSend: Bool = true
    ) async {
        let nextEpoch = (pdfDiscussionEpochsByDocId[documentId] ?? 0) &+ 1
        pdfDiscussionEpochsByDocId[documentId] = nextEpoch
        let capturedSession = sessionEpoch
        let slotName = "pdf:\(documentId)"

        var initialItems: [FfiTimelineItem] = []
        if let client, let cached = try? client.cachedTimeline(roomUuid: roomId, beforeTsMs: nil, limit: 100) {
            initialItems = cached
        }
        pdfDiscussionVisibleByDocId[documentId] = true
        pdfDiscussionsByDocId[documentId] = SpaceDiscussionContext(
            roomId: roomId,
            roomKind: .comments,
            title: title,
            items: initialItems,
            highlightedMessageId: highlightMessageId,
            draftText: pdfDiscussionsByDocId[documentId]?.roomId == roomId
                ? (pdfDiscussionsByDocId[documentId]?.draftText ?? "")
                : "",
            canSend: canSend,
            isLoading: true
        )

        guard let client else {
            pdfDiscussionsByDocId[documentId]?.isLoading = false
            return
        }

        do {
            try await client.setRoomInterestSlot(slot: slotName, roomUuid: roomId, kind: .comments)
            guard pdfDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else {
                if sessionEpoch == capturedSession {
                    if let current = pdfDiscussionsByDocId[documentId] {
                        try? await client.setRoomInterestSlot(slot: slotName, roomUuid: current.roomId, kind: .comments)
                    } else {
                        try? await client.setRoomInterestSlot(slot: slotName, roomUuid: nil, kind: .comments)
                    }
                }
                return
            }
            if let highlightMessageId, !highlightMessageId.isEmpty {
                let page = try await client.fetchRoomMessageContext(
                    roomUuid: roomId,
                    eventUuid: highlightMessageId,
                    limit: 20
                )
                guard pdfDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else { return }
                pdfDiscussionsByDocId[documentId]?.items = page.items
                pdfDiscussionsByDocId[documentId]?.highlightedMessageId = page.targetEventFound ? highlightMessageId : nil
                pdfDiscussionsByDocId[documentId]?.isLoading = false
            } else {
                _ = try? await client.fetchRoomHistory(roomUuid: roomId, fromToken: nil, limit: 50)
                guard pdfDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else { return }
                refreshSpaceDiscussionTimeline(for: roomId)
                pdfDiscussionsByDocId[documentId]?.isLoading = false
            }
        } catch {
            guard pdfDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else { return }
            pdfDiscussionsByDocId[documentId]?.isLoading = false
            pdfDiscussionsByDocId[documentId]?.errorMessage = UserFacingError.message(for: error)
        }
    }

    public func closePdfDiscussion(documentId: String) async {
        pdfDiscussionEpochsByDocId[documentId] = (pdfDiscussionEpochsByDocId[documentId] ?? 0) &+ 1
        pdfDiscussionVisibleByDocId[documentId] = false
        pdfDiscussionsByDocId.removeValue(forKey: documentId)
        if let client {
            try? await client.setRoomInterestSlot(slot: "pdf:\(documentId)", roomUuid: nil, kind: .comments)
        }
    }

    public func sendPdfDiscussionMessage(documentId: String) async {
        guard let client, let discussion = pdfDiscussionsByDocId[documentId] else { return }
        let raw = discussion.draftText
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pdfDiscussionsByDocId[documentId]?.draftText = ""
        do {
            _ = try await client.sendTextMessage(
                roomUuid: discussion.roomId,
                plain: trimmed,
                html: nil,
                replyToUuid: nil,
                threadRootUuid: nil,
                mentionUserIds: [],
                mentionSpans: [],
                mentionRoom: false
            )
            refreshSpaceDiscussionTimeline(for: discussion.roomId)
        } catch {
            if pdfDiscussionsByDocId[documentId]?.draftText.isEmpty == true {
                pdfDiscussionsByDocId[documentId]?.draftText = raw
            }
            errorBanner = "Couldn't send comment: \(UserFacingError.message(for: error))"
        }
    }

    public func closePdfDocument(documentId: String, instanceToken: UUID? = nil) {
        if let instanceToken,
           let currentToken = pdfInstanceTokensByDocId[documentId],
           currentToken != instanceToken
        {
            return
        }
        pdfOpenEpochsByDocId[documentId] = (pdfOpenEpochsByDocId[documentId] ?? 0) &+ 1
        pdfInstanceTokensByDocId.removeValue(forKey: documentId)
        openPdfWindowIds.remove(documentId)
        pdfDocumentsByDocId.removeValue(forKey: documentId)
        pdfErrorByDocId.removeValue(forKey: documentId)
        pdfWebUrlByDocId.removeValue(forKey: documentId)
        pdfReloadGenerationByDocId.removeValue(forKey: documentId)
        pdfLoadingDocIds.remove(documentId)
        pdfDiscussionVisibleByDocId.removeValue(forKey: documentId)
        pdfDiscussionMetaByDocId.removeValue(forKey: documentId)
        if pdfDiscussionsByDocId[documentId] != nil {
            Task { @MainActor [weak self] in
                await self?.closePdfDiscussion(documentId: documentId)
            }
        }
        if presentedIOSPdfDocId == documentId {
            presentedIOSPdfDocId = nil
        }
    }

    public func resetSpacesAndWopiState() {
        spaceLoadEpoch &+= 1
        spacePostsEpoch &+= 1
        spaceDiscussionEpoch &+= 1
        spaces = []
        continueWorkingItems = []
        activeSpaceLensId = nil
        activeSpaceDetail = nil
        activeSpaceScope = .all
        activeSpaceStageId = nil
        activeSpacePosts = []
        activeSpacePostsEndCursor = nil
        activeSpacePostsHasMore = false
        isLoadingMoreSpacePosts = false
        activeSpaceMembers = []
        activeSpaceMembersEndCursor = nil
        activeSpaceMembersHasMore = false
        isLoadingMoreSpaceMembers = false
        selectedSpacePostId = nil
        reviewModePostId = nil
        reviewResponses = []
        reviewResponsesEndCursor = nil
        reviewResponsesHasMore = false
        isLoadingMoreReviewResponses = false
        selectedReviewResponseId = nil
        showSpaceOutlineSheet = false
        showSpaceWelcomeSheet = false
        spaceDiscussion = nil
        spaceReturnTarget = nil
        respondedRequestIds = []
        votedPollPostIds = []
        isLoadingSpaces = false
        isLoadingSpaceDetail = false
        isLoadingSpacePosts = false
        spacesError = nil

        for task in wopiRefreshTasksByDocId.values {
            task.cancel()
        }
        let allOpenWopiIds = Array(openWopiWindowIds.union(wopiSessionsByDocId.keys))
        for docId in allOpenWopiIds {
            onCloseWopiWindow?(docId)
        }
        openWopiWindowIds.removeAll()
        wopiInstanceTokensByDocId.removeAll()
        wopiRefreshTasksByDocId.removeAll()
        wopiSessionsByDocId.removeAll()
        wopiErrorByDocId.removeAll()
        wopiRefreshWarningByDocId.removeAll()
        wopiWebUrlByDocId.removeAll()
        wopiLoadingDocIds.removeAll()
        wopiDiscussionVisibleByDocId.removeAll()
        wopiDiscussionMetaByDocId.removeAll()
        wopiDiscussionsByDocId.removeAll()
        wopiDiscussionEpochsByDocId.removeAll()
        presentedIOSWopiDocId = nil

        let allOpenPdfIds = Array(openPdfWindowIds.union(pdfDocumentsByDocId.keys))
        for docId in allOpenPdfIds {
            onClosePdfWindow?(docId)
        }
        openPdfWindowIds.removeAll()
        pdfInstanceTokensByDocId.removeAll()
        pdfDocumentsByDocId.removeAll()
        pdfErrorByDocId.removeAll()
        pdfWebUrlByDocId.removeAll()
        pdfReloadGenerationByDocId.removeAll()
        pdfLoadingDocIds.removeAll()
        pdfDiscussionVisibleByDocId.removeAll()
        pdfDiscussionMetaByDocId.removeAll()
        pdfDiscussionsByDocId.removeAll()
        pdfDiscussionEpochsByDocId.removeAll()
        pdfOpenEpochsByDocId.removeAll()
        presentedIOSPdfDocId = nil
        pendingMobileCover = nil
        openPopoutMemoIds.removeAll()
        showSpaceSwitcherSidebar = false
        reviewParentExpandedByCalloutId.removeAll()
        showActivityEarlierList = false
        completedActivityQueueItemIds.removeAll()
        activityQueueSnapshotIds = []
        resetSpacesPhase2State()
        closeDockedSpaceMemo(closeSession: true, promoteIfUnsaved: false)
    }

    // MARK: - Docked Memo Split View (`WP-M7-1d` / `WP-M7-1e`, `⌘\`) & Spaces Keyboard Commands

    public func dockSpaceMemo(
        documentId: String,
        title: String? = nil,
        fallbackUrl: String? = nil
    ) {
        // Mutually exclusive dock vs pop-out: if already open in a macOS pop-out window, focus it
        // instead of attaching a duplicate surface to the same MemoDocumentSession.
        if openPopoutMemoIds.contains(documentId), let openWindow = onOpenDocumentWindow {
            openWindow(documentId)
            return
        }
        if let existing = dockedSpaceMemoId, existing != documentId {
            closeDockedSpaceMemo(closeSession: true, promoteIfUnsaved: true)
        }
        // Per SPACES-UX-CONCEPT.md §2: Docking NEVER closes an open Discussion — preserve
        // thread, open state, and draft across docking and width tier transitions.
        _ = memoSession(for: documentId, fallbackTitle: title, fallbackUrl: fallbackUrl)
        dockedSpaceMemoId = documentId
    }

    public func closeDockedSpaceMemo(
        closeSession: Bool = true,
        promoteIfUnsaved: Bool = false
    ) {
        guard let docId = dockedSpaceMemoId else { return }
        if promoteIfUnsaved,
           let session = openMemoSessions[docId],
           session.requiresUnsavedCloseConfirmation
        {
            popOutDockedSpaceMemo()
            return
        }
        dockedSpaceMemoId = nil
        if closeSession && !openPopoutMemoIds.contains(docId) {
            closeMemoSession(documentId: docId)
        }
    }

    /// Promotes the currently docked Memo into a dedicated pop-out `MemoEditorWindow` without
    /// tearing down its live Yjs session.
    public func popOutDockedSpaceMemo() {
        guard let docId = dockedSpaceMemoId else { return }
        dockedSpaceMemoId = nil
        openDocument(id: docId, kind: .memo)
    }

    /// Toggles the docked Memo split pane (`⌘\`): closes if open (promoting to pop-out if unsaved
    /// edits exist), otherwise docks the active post's Memo attachment if present.
    public func toggleDockedSpaceMemo() {
        if dockedSpaceMemoId != nil {
            closeDockedSpaceMemo(closeSession: true, promoteIfUnsaved: true)
            return
        }
        if let post = selectedSpacePost,
           let doc = post.document,
           doc.docType == .memo
        {
            dockSpaceMemo(documentId: doc.id, title: doc.title, fallbackUrl: doc.url ?? post.url)
        }
    }

    /// Context-routed `⌘⇧I` (`spaces_open_outline` vs Chat Info): toggles Space Outline when in a
    /// Space Lens, otherwise toggles Chat Info when in Chats.
    public func toggleContextOutlineOrChatInfo() {
        if isSpacesSectionActive && activeSpaceLensId != nil {
            if showSpaceOutlineSheet {
                showSpaceOutlineSheet = false
            } else {
                Task { await self.openSpaceOutline() }
            }
        } else if selectedRoomId != nil {
            toggleInspector(.roomInfo)
        }
    }

    /// Context-routed `⌃Tab` (`spaces_return_strip` vs Chat folder cycling).
    /// Scoped strictly to an active Space Lens so `⌃Tab` in Chats always cycles folders.
    /// Returns `true` if a Return strip action was triggered.
    @discardableResult
    public func triggerSpaceReturnStrip() -> Bool {
        guard isSpacesSectionActive, activeSpaceLensId != nil, let target = spaceReturnTarget else {
            return false
        }
        spaceReturnTarget = nil
        if let roomId = target.roomId {
            selectNavSection(.chats)
            selectRoom(roomId)
            return true
        }
        if let spaceId = target.spaceId {
            Task { await self.selectSpaceLens(spaceId, initialPostId: target.postId) }
            return true
        }
        if target.title == ClarityStrings.navActivity {
            selectNavSection(.activity)
            return true
        }
        return true
    }

    /// `⌘⇧D` (`spaces_toggle_discussion`): toggles the active Space post's Comments drawer.
    public func toggleActiveSpaceDiscussion() {
        guard isSpacesSectionActive, activeSpaceLensId != nil else { return }
        if spaceDiscussion != nil {
            Task { await self.closeSpaceDiscussion() }
            return
        }
        if let post = selectedSpacePost, let room = post.room, post.commentsEnabled {
            Task {
                await self.openSpaceDiscussion(
                    roomId: room.id,
                    kind: room.kind,
                    title: post.title,
                    canSend: room.canCreateMessage
                )
            }
        }
    }

    /// `⌘⇧R` (`spaces_toggle_review`): toggles Callout Review Mode on the active post.
    public func toggleActiveSpaceReviewMode() {
        guard isSpacesSectionActive, activeSpaceLensId != nil else { return }
        if reviewModePostId != nil {
            exitReviewMode()
        } else if let post = selectedSpacePost, post.responseKind != nil {
            Task { await self.openReviewMode(for: post) }
        }
    }

    /// `⌘[` (`spaces_journey_back`): exits Review Mode -> or closes active Space Lens back to Switcher.
    public func navigateSpaceBack() {
        guard isSpacesSectionActive else { return }
        if reviewModePostId != nil {
            exitReviewMode()
        } else if activeSpaceLensId != nil {
            Task { await self.selectSpaceLens(nil) }
        }
    }

    /// `⌥⌘→` / `⌥⌘←` (`spaces_next_stage` / `spaces_prev_stage`): steps across visible Space stages.
    public func stepSpaceStage(delta: Int) async {
        guard isSpacesSectionActive, activeSpaceLensId != nil else { return }
        let stages = visibleActiveSpaceStages
        guard !stages.isEmpty else { return }
        if let currentId = activeSpaceStageId,
           let idx = stages.firstIndex(where: { $0.id == currentId })
        {
            let nextIdx = idx + delta
            if nextIdx >= 0 && nextIdx < stages.count {
                await setSpaceStage(stages[nextIdx].id)
            } else if delta < 0 {
                await setSpaceStage(nil)
            }
        } else if delta > 0 {
            await setSpaceStage(stages[0].id)
        } else {
            await setSpaceStage(stages[stages.count - 1].id)
        }
    }
}
