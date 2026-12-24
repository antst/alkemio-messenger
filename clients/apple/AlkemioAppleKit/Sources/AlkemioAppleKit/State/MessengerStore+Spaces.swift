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
    }

    /// Activates a Space Lens (or clears it when `spaceId == nil`), releasing any prior
    /// on-demand `RoomInterest` leases and checking the one-time `Welcome` sheet state.
    public func selectSpaceLens(_ spaceId: String?, initialPostId: String? = nil) async {
        spaceLoadEpoch &+= 1
        spacePostsEpoch &+= 1
        let myEpoch = spaceLoadEpoch
        let myPostsEpoch = spacePostsEpoch
        let capturedSession = sessionEpoch

        // Release any active Space discussion / updates RoomInterest leases before switching lens.
        await closeSpaceDiscussion()
        guard spaceLoadEpoch == myEpoch && sessionEpoch == capturedSession else { return }

        activeSpaceLensId = spaceId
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
            reviewResponsesEndCursor = page.endCursor
            reviewResponsesHasMore = page.hasNextPage
            selectedReviewResponseId = page.items.first?.id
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
        reviewModePostId = nil
        reviewResponses = []
        reviewResponsesEndCursor = nil
        reviewResponsesHasMore = false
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
            guard spaceDiscussionEpoch == myEpoch && sessionEpoch == capturedSession else { return }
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
        guard let client,
              let cached = try? client.cachedTimeline(roomUuid: roomId, beforeTsMs: nil, limit: 100)
        else { return }
        if spaceDiscussion?.roomId == roomId {
            spaceDiscussion?.items = cached
        }
        for (docId, ctx) in wopiDiscussionsByDocId where ctx.roomId == roomId {
            wopiDiscussionsByDocId[docId]?.items = cached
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
        accept: Bool,
        spaceId: String? = nil
    ) async {
        guard let client else { return }
        var availableEvents: [String] = []
        if let active = activeSpaceDetail,
           active.membership.requestId == requestId || (spaceId != nil && active.summary.id == spaceId)
        {
            availableEvents = active.membership.requestAvailableEvents
        }
        let verbs = SpaceInvitationVerbs.resolve(from: availableEvents)
        let eventVerb = accept ? verbs.accept : verbs.reject
        do {
            try await client.respondToMembershipRequest(requestUuid: requestId, event: eventVerb)
            respondedRequestIds.insert(requestId)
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
            openWopiWindowIds.insert(documentId)
            #if os(macOS)
            onOpenWopiWindow?(documentId)
            #else
            presentedIOSWopiDocId = documentId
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
                // Keep the live WebView open and retry every 60s until the current token expires.
                wopiRefreshWarningByDocId[documentId] = "Session refresh failed — click Reload if saving stops working."
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
                if existing.expiresAtMs > nowMs {
                    scheduleWopiRetry(for: documentId, delaySeconds: 60)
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
        let leaseKey = "wopi:\(documentId):\(roomId)"

        if let existing = wopiDiscussionsByDocId[documentId], existing.roomId != roomId {
            let oldKey = "wopi:\(documentId):\(existing.roomId)"
            await releaseRoomInterestIfHeld(for: oldKey)
            guard wopiDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else { return }
        }

        var initialItems: [FfiTimelineItem] = []
        if let client, let cached = try? client.cachedTimeline(roomUuid: roomId, beforeTsMs: nil, limit: 100) {
            initialItems = cached
        }
        wopiDiscussionVisibleByDocId[documentId] = true
        wopiDiscussionsByDocId[documentId] = SpaceDiscussionContext(
            roomId: roomId,
            roomKind: .comments,
            title: title,
            leaseId: roomInterestTracker.existingLease(for: leaseKey),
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
            let leaseId: UInt64
            if let existing = roomInterestTracker.existingLease(for: leaseKey) {
                leaseId = existing
            } else {
                let acquired = try await client.acquireRoomInterest(roomUuid: roomId, kind: .comments)
                guard wopiDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else {
                    try? await client.releaseRoomInterest(leaseId: acquired)
                    return
                }
                if let replaced = roomInterestTracker.recordAcquire(roomId: leaseKey, leaseId: acquired) {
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
                guard wopiDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else { return }
                wopiDiscussionsByDocId[documentId]?.leaseId = leaseId
                wopiDiscussionsByDocId[documentId]?.items = page.items
                wopiDiscussionsByDocId[documentId]?.highlightedMessageId = page.targetEventFound ? highlightMessageId : nil
                wopiDiscussionsByDocId[documentId]?.isLoading = false
            } else {
                _ = try? await client.fetchRoomHistory(roomUuid: roomId, fromToken: nil, limit: 50)
                guard wopiDiscussionEpochsByDocId[documentId] == nextEpoch && sessionEpoch == capturedSession else { return }
                wopiDiscussionsByDocId[documentId]?.leaseId = leaseId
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
        guard let current = wopiDiscussionsByDocId.removeValue(forKey: documentId) else { return }
        let leaseKey = "wopi:\(documentId):\(current.roomId)"
        await releaseRoomInterestIfHeld(for: leaseKey)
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
        guard let delaySec = WopiOriginPolicy.refreshDelaySeconds(
            expiresAtMs: expiresAtMs,
            nowMs: nowMs,
            leadSeconds: 1200
        ) else {
            return
        }
        scheduleWopiRetry(for: documentId, delaySeconds: delaySec)
    }

    private func scheduleWopiRetry(for documentId: String, delaySeconds: Double) {
        wopiRefreshTasksByDocId[documentId]?.cancel()
        let capturedSession = sessionEpoch
        let clampedDelay = max(60.0, delaySeconds)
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
    }
}
