import AlkemioFFI
import Foundation

extension MessengerStore {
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
        spaces[idx] = FfiSpaceSummary(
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
    }

    /// Activates a Space Lens (or clears it when `spaceId == nil`), releasing any prior
    /// on-demand `RoomInterest` leases and checking the one-time `Welcome` sheet state.
    public func selectSpaceLens(_ spaceId: String?, initialPostId: String? = nil) async {
        spaceLoadEpoch &+= 1
        let myEpoch = spaceLoadEpoch
        let capturedSession = sessionEpoch

        // Release any active Space discussion / updates RoomInterest leases before switching lens.
        await closeSpaceDiscussion()

        activeSpaceLensId = spaceId
        activeSpaceDetail = nil
        activeSpaceScope = .all
        activeSpaceStageId = nil
        activeSpacePosts = []
        activeSpaceMembers = []
        selectedSpacePostId = initialPostId
        reviewModePostId = nil
        reviewResponses = []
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
            guard spaceLoadEpoch == myEpoch && sessionEpoch == capturedSession else { return }
            activeSpaceDetail = detail
            activeSpacePosts = page.items
            if let initialPostId, page.items.contains(where: { $0.id == initialPostId }) {
                selectedSpacePostId = initialPostId
            } else if selectedSpacePostId == nil {
                selectedSpacePostId = page.items.first?.id
            }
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
        activeSpaceStageId = stageId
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
            let myEpoch = spaceLoadEpoch
            let capturedSession = sessionEpoch
            defer {
                if spaceLoadEpoch == myEpoch && sessionEpoch == capturedSession {
                    isLoadingSpacePosts = false
                }
            }
            if let page = try? await client.listSpacePosts(
                spaceUuid: spaceId,
                stageUuid: stageId,
                kinds: nil,
                order: .manual,
                first: 50,
                after: nil
            ), spaceLoadEpoch == myEpoch && sessionEpoch == capturedSession {
                activeSpacePosts = page.items
            }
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
            selectedReviewResponseId = page.items.first?.id
        } catch {
            errorBanner = UserFacingError.message(for: error)
        }
    }

    public func exitReviewMode() {
        reviewModePostId = nil
        reviewResponses = []
        selectedReviewResponseId = nil
    }

    // MARK: - On-Demand RoomInterest (Comments & Updates)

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

        // Release any previous discussion room lease if switching to a different room.
        if let existing = spaceDiscussion, existing.roomId != roomId {
            await releaseRoomInterestIfHeld(for: existing.roomId)
        }

        var initialItems: [FfiTimelineItem] = []
        if let client, let cached = try? client.cachedTimeline(roomUuid: roomId, beforeTsMs: nil, limit: 100) {
            initialItems = cached
        }

        spaceDiscussion = SpaceDiscussionContext(
            roomId: roomId,
            roomKind: kind,
            title: title,
            leaseId: roomInterestTracker.existingLease(for: roomId),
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
            let leaseId: UInt64
            if let existing = roomInterestTracker.existingLease(for: roomId) {
                leaseId = existing
            } else {
                let acquired = try await client.acquireRoomInterest(roomUuid: roomId, kind: kind)
                guard spaceDiscussionEpoch == myEpoch && sessionEpoch == capturedSession else {
                    try? await client.releaseRoomInterest(leaseId: acquired)
                    return
                }
                if let replaced = roomInterestTracker.recordAcquire(roomId: roomId, leaseId: acquired) {
                    try? await client.releaseRoomInterest(leaseId: replaced)
                }
                leaseId = acquired
            }

            if let highlightMessageId, !highlightMessageId.isEmpty {
                let page = try await client.fetchRoomMessageContext(
                    roomUuid: roomId,
                    eventUuid: highlightMessageId,
                    limit: 20
                )
                guard spaceDiscussionEpoch == myEpoch && sessionEpoch == capturedSession else { return }
                spaceDiscussion?.leaseId = leaseId
                spaceDiscussion?.items = page.items
                spaceDiscussion?.highlightedMessageId = page.targetEventFound ? highlightMessageId : nil
                spaceDiscussion?.isLoading = false
            } else {
                _ = try? await client.fetchRoomHistory(roomUuid: roomId, fromToken: nil, limit: 50)
                guard spaceDiscussionEpoch == myEpoch && sessionEpoch == capturedSession else { return }
                spaceDiscussion?.leaseId = leaseId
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
        guard let current = spaceDiscussion else { return }
        spaceDiscussion = nil
        await releaseRoomInterestIfHeld(for: current.roomId)
    }

    public func releaseRoomInterestIfHeld(for roomId: String) async {
        guard let leaseId = roomInterestTracker.takeRelease(for: roomId) else { return }
        if let client {
            try? await client.releaseRoomInterest(leaseId: leaseId)
        }
    }

    public func releaseAllRoomInterestLeases() async {
        spaceDiscussionEpoch &+= 1
        spaceDiscussion = nil
        let leases = roomInterestTracker.takeAllForRelease()
        guard let client else { return }
        for leaseId in leases {
            try? await client.releaseRoomInterest(leaseId: leaseId)
        }
    }

    public func refreshSpaceDiscussionTimeline(for roomId: String) {
        guard spaceDiscussion?.roomId == roomId,
              let client,
              let cached = try? client.cachedTimeline(roomUuid: roomId, beforeTsMs: nil, limit: 100)
        else { return }
        spaceDiscussion?.items = cached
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
        if discussion.draftText.isEmpty {
            discussion.draftText = "\(cleaned)\n\n"
        } else {
            discussion.draftText += "\n\(cleaned)\n\n"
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

    public func respondToActivityInvitation(
        notificationId: String,
        requestId: String,
        eventVerb: String
    ) async {
        guard let client else { return }
        do {
            try await client.respondToMembershipRequest(requestUuid: requestId, event: eventVerb)
            await markAlkemioNotificationRead(id: notificationId)
            await loadSpaces(refreshRemote: true)
            await loadAlkemioNotifications(reset: true)
        } catch {
            errorBanner = UserFacingError.message(for: error)
        }
    }

    public func openNotificationCommentDeepLink(_ item: FfiAlkemioNotificationItem) async {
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

    public func openWopiDocument(
        documentId: String,
        discussionRoomId: String? = nil,
        discussionTitle: String? = nil
    ) async {
        guard let client else { return }
        if let discussionRoomId {
            wopiDiscussionMetaByDocId[documentId] = (
                roomId: discussionRoomId,
                title: discussionTitle ?? ClarityStrings.spacesDiscussion
            )
        }
        wopiLoadingDocIds.insert(documentId)
        wopiErrorByDocId[documentId] = nil

        #if os(macOS)
        onOpenWopiWindow?(documentId)
        #else
        presentedIOSWopiDocId = documentId
        #endif

        let capturedSession = sessionEpoch
        do {
            let session = try await client.openWopiDocument(documentUuid: documentId)
            guard sessionEpoch == capturedSession else { return }
            wopiSessionsByDocId[documentId] = session
            wopiLoadingDocIds.remove(documentId)
            scheduleWopiSessionRefresh(for: documentId, expiresAtMs: session.expiresAtMs)
        } catch {
            guard sessionEpoch == capturedSession else { return }
            wopiLoadingDocIds.remove(documentId)
            wopiErrorByDocId[documentId] = UserFacingError.message(for: error)
        }
    }

    public func closeWopiDocument(documentId: String) {
        wopiRefreshTasksByDocId[documentId]?.cancel()
        wopiRefreshTasksByDocId.removeValue(forKey: documentId)
        wopiSessionsByDocId.removeValue(forKey: documentId)
        wopiErrorByDocId.removeValue(forKey: documentId)
        wopiLoadingDocIds.remove(documentId)
        wopiDiscussionVisibleByDocId.removeValue(forKey: documentId)
        if let meta = wopiDiscussionMetaByDocId.removeValue(forKey: documentId),
           spaceDiscussion?.roomId == meta.roomId
        {
            Task { @MainActor [weak self] in
                await self?.closeSpaceDiscussion()
            }
        }
        if presentedIOSWopiDocId == documentId {
            presentedIOSWopiDocId = nil
        }
    }

    private func scheduleWopiSessionRefresh(for documentId: String, expiresAtMs: Int64) {
        wopiRefreshTasksByDocId[documentId]?.cancel()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        guard let delaySec = WopiOriginPolicy.refreshDelaySeconds(expiresAtMs: expiresAtMs, nowMs: nowMs) else {
            return
        }
        let capturedSession = sessionEpoch
        wopiRefreshTasksByDocId[documentId] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
            guard !Task.isCancelled,
                  let self,
                  self.sessionEpoch == capturedSession,
                  self.wopiSessionsByDocId[documentId] != nil
            else { return }
            await self.openWopiDocument(documentId: documentId)
        }
    }

    public func resetSpacesAndWopiState() {
        spaceLoadEpoch &+= 1
        spaceDiscussionEpoch &+= 1
        spaces = []
        continueWorkingItems = []
        activeSpaceLensId = nil
        activeSpaceDetail = nil
        activeSpaceScope = .all
        activeSpaceStageId = nil
        activeSpacePosts = []
        activeSpaceMembers = []
        selectedSpacePostId = nil
        reviewModePostId = nil
        reviewResponses = []
        selectedReviewResponseId = nil
        showSpaceOutlineSheet = false
        showSpaceWelcomeSheet = false
        spaceDiscussion = nil
        spaceReturnTarget = nil
        isLoadingSpaces = false
        isLoadingSpaceDetail = false
        isLoadingSpacePosts = false
        spacesError = nil

        for task in wopiRefreshTasksByDocId.values {
            task.cancel()
        }
        wopiRefreshTasksByDocId.removeAll()
        wopiSessionsByDocId.removeAll()
        wopiErrorByDocId.removeAll()
        wopiLoadingDocIds.removeAll()
        wopiDiscussionVisibleByDocId.removeAll()
        wopiDiscussionMetaByDocId.removeAll()
        presentedIOSWopiDocId = nil
    }
}
