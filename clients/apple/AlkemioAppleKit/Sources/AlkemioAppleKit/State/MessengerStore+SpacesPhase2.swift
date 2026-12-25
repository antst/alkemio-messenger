import AlkemioFFI
import Foundation

/// Thread-safe bridge forwarding `FfiSpaceLiveEventListener` callbacks onto `@MainActor`.
final class SpaceLiveEventBridge: FfiSpaceLiveEventListener, @unchecked Sendable {
    private let handler: @Sendable (FfiSpaceLiveEvent?) -> Void

    init(handler: @escaping @Sendable (FfiSpaceLiveEvent?) -> Void) {
        self.handler = handler
    }

    func onSpaceLiveEvent(event: FfiSpaceLiveEvent?) {
        handler(event)
    }
}

extension MessengerStore {
    // MARK: - 1. Durable Post Drafts, Confirmed Publish, Edit, Status, Delete & Standalone Docs

    public func loadPostDrafts(spaceId: String? = nil) {
        guard let client else { return }
        if let drafts = try? client.listPostDrafts(spaceUuid: spaceId) {
            spacePostDrafts = drafts
        }
    }

    public func draftsForActiveSpace() -> [FfiSpacePostDraft] {
        guard let spaceId = activeSpaceLensId else { return spacePostDrafts }
        return spacePostDrafts.filter { $0.spaceId == spaceId }
    }

    /// Opens the Post Composer with a fresh durable local draft targeting the active Space (or Forum category).
    public func beginNewPostDraft(
        spaceId: String,
        parentId: String,
        parentIsPost: Bool = false,
        stageId: String? = nil,
        kind: FfiPostDraftKind = .text
    ) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let draft = FfiSpacePostDraft(
            id: UUID().uuidString.lowercased(),
            spaceId: spaceId,
            parentId: parentId,
            parentIsPost: parentIsPost,
            stageId: stageId,
            kind: kind,
            title: "",
            tagline: nil,
            description: nil,
            linkUrl: nil,
            initialMarkdown: nil,
            tags: [],
            commentsEnabled: true,
            publishImmediately: true,
            notifyMembers: false,
            publishState: .draft,
            lastError: nil,
            createdAtMs: nowMs,
            updatedAtMs: nowMs
        )
        editingPostTarget = nil
        activePostComposerDraft = draft
        showPostComposerSheet = true
    }

    /// Opens an existing local draft in the Post Composer for review, editing, or retry.
    public func openExistingPostDraft(_ draft: FfiSpacePostDraft) {
        editingPostTarget = nil
        activePostComposerDraft = draft
        showPostComposerSheet = true
    }

    /// Opens the Post Composer in edit mode for an existing published/draft post (`post.can.update`).
    public func beginEditPost(_ post: FfiPostItem) {
        editingPostTarget = post
        activePostComposerDraft = nil
        showPostComposerSheet = true
    }

    /// Persists the draft locally to SQLite via Rust `savePostDraft` (NEVER auto-publishes!).
    @discardableResult
    public func savePostDraftLocally(_ draft: FfiSpacePostDraft) -> FfiSpacePostDraft? {
        guard draft.publishState != .publishing else { return draft }
        var updated = draft
        updated.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        if let client {
            do {
                let saved = try client.savePostDraft(draft: updated)
                upsertLocalDraftInMemory(saved)
                if activePostComposerDraft?.id == saved.id {
                    activePostComposerDraft = saved
                }
                return saved
            } catch {
                errorBanner = UserFacingError.message(for: error)
                return nil
            }
        }
        upsertLocalDraftInMemory(updated)
        if activePostComposerDraft?.id == updated.id {
            activePostComposerDraft = updated
        }
        return updated
    }

    /// Explicitly publishes a durable draft via Rust `publishPostDraft(draftUuid:)` (confirmed publish,
    /// zero blind automatic retry). Opens `createdDocumentId` natively when a document was created.
    @discardableResult
    public func publishPostDraft(draftId: String) async -> FfiCreatedPostResult? {
        guard let client else { return nil }
        isSubmittingPostAction = true
        if var current = activePostComposerDraft, current.id == draftId {
            current.publishState = .publishing
            current.lastError = nil
            activePostComposerDraft = current
        }
        if let idx = spacePostDrafts.firstIndex(where: { $0.id == draftId }) {
            spacePostDrafts[idx].publishState = .publishing
            spacePostDrafts[idx].lastError = nil
        }
        defer { isSubmittingPostAction = false }

        do {
            let result = try await client.publishPostDraft(draftUuid: draftId)
            spacePostDrafts.removeAll { $0.id == draftId }
            if activePostComposerDraft?.id == draftId {
                activePostComposerDraft = nil
                showPostComposerSheet = false
            }

            // Insert/select the created post or response immediately in the active workbench.
            let created = result.post
            if let parentId = created.parentPostId, parentId == reviewModePostId {
                if !reviewResponses.contains(where: { $0.id == created.id }) {
                    reviewResponses.insert(created, at: 0)
                }
                selectReviewResponse(created.id)
            } else if created.spaceId == activeSpaceLensId {
                if !activeSpacePosts.contains(where: { $0.id == created.id }) {
                    activeSpacePosts.insert(created, at: 0)
                }
                selectSpacePost(created.id)
            } else if isPlatformForumActive {
                await loadPlatformForum()
                selectedForumPostId = created.id
            }

            // If a Memo / Whiteboard / Office doc was created alongside the post, open it natively!
            if let docId = result.createdDocumentId, !docId.isEmpty {
                let kind = created.document?.docType ?? .memo
                openDocument(
                    id: docId,
                    kind: kind,
                    title: created.title,
                    fallbackUrl: created.url,
                    discussionRoomId: created.room?.id
                )
            }
            return result
        } catch {
            let msg = UserFacingError.message(for: error)
            loadPostDrafts(spaceId: nil)
            if var current = activePostComposerDraft, current.id == draftId {
                current.publishState = .failed
                current.lastError = msg
                activePostComposerDraft = current
            }
            if let idx = spacePostDrafts.firstIndex(where: { $0.id == draftId }) {
                spacePostDrafts[idx].publishState = .failed
                spacePostDrafts[idx].lastError = msg
            }
            errorBanner = msg
            return nil
        }
    }

    public func discardPostDraft(draftId: String) {
        if let client {
            _ = try? client.deletePostDraft(draftUuid: draftId)
        }
        spacePostDrafts.removeAll { $0.id == draftId }
        if activePostComposerDraft?.id == draftId {
            activePostComposerDraft = nil
            showPostComposerSheet = false
        }
    }

    @discardableResult
    public func updateSpacePost(_ req: FfiUpdatePostRequest) async -> FfiPostItem? {
        guard let client else { return nil }
        isSubmittingPostAction = true
        defer { isSubmittingPostAction = false }
        do {
            let updated = try await client.updatePost(req: req)
            applyUpdatedPostInMemory(updated)
            editingPostTarget = nil
            showPostComposerSheet = false
            return updated
        } catch {
            errorBanner = UserFacingError.message(for: error)
            return nil
        }
    }

    @discardableResult
    public func setSpacePostStatus(postId: String, event: String, notify: Bool? = nil) async -> FfiPostItem? {
        guard let client else { return nil }
        isSubmittingPostAction = true
        defer { isSubmittingPostAction = false }
        do {
            let updated = try await client.setPostStatus(postUuid: postId, event: event, notify: notify)
            applyUpdatedPostInMemory(updated)
            return updated
        } catch {
            errorBanner = UserFacingError.message(for: error)
            return nil
        }
    }

    @discardableResult
    public func deleteSpacePost(postId: String) async -> Bool {
        guard let client else { return false }
        isSubmittingPostAction = true
        defer { isSubmittingPostAction = false }
        do {
            _ = try await client.deletePost(postUuid: postId)
            activeSpacePosts.removeAll { $0.id == postId }
            reviewResponses.removeAll { $0.id == postId }
            if selectedSpacePostId == postId {
                selectedSpacePostId = activeSpacePosts.first?.id
            }
            if selectedReviewResponseId == postId {
                selectedReviewResponseId = reviewResponses.first?.id
            }
            if selectedForumPostId == postId {
                selectedForumPostId = nil
                await loadPlatformForum()
            }
            return true
        } catch {
            errorBanner = UserFacingError.message(for: error)
            return false
        }
    }

    @discardableResult
    public func createStandaloneSpaceDocument(
        parentId: String,
        displayName: String,
        docType: DocumentKind,
        initialMarkdown: String? = nil
    ) async -> FfiSpaceDocumentSummary? {
        guard let client else { return nil }
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        isSubmittingPostAction = true
        defer { isSubmittingPostAction = false }
        do {
            let doc = try await client.createStandaloneDocument(
                req: FfiCreateStandaloneDocumentRequest(
                    parentId: parentId,
                    displayName: trimmed,
                    docType: docType,
                    initialMarkdown: initialMarkdown
                )
            )
            showStandaloneDocSheet = false
            openDocument(id: doc.id, kind: doc.docType, title: doc.title, fallbackUrl: doc.url)
            return doc
        } catch {
            errorBanner = UserFacingError.message(for: error)
            return nil
        }
    }

    private func upsertLocalDraftInMemory(_ draft: FfiSpacePostDraft) {
        if let idx = spacePostDrafts.firstIndex(where: { $0.id == draft.id }) {
            spacePostDrafts[idx] = draft
        } else {
            spacePostDrafts.insert(draft, at: 0)
        }
    }

    private func applyUpdatedPostInMemory(_ updated: FfiPostItem) {
        if let idx = activeSpacePosts.firstIndex(where: { $0.id == updated.id }) {
            activeSpacePosts[idx] = updated
        }
        if let idx = reviewResponses.firstIndex(where: { $0.id == updated.id }) {
            reviewResponses[idx] = updated
        }
        if var forum = platformForum {
            var changed = false
            for cIdx in forum.categories.indices {
                if let pIdx = forum.categories[cIdx].posts.firstIndex(where: { $0.id == updated.id }) {
                    forum.categories[cIdx].posts[pIdx] = updated
                    changed = true
                }
            }
            if changed {
                platformForum = forum
            }
        }
    }

    // MARK: - 2. Post Reactions (`reactToPost`)

    /// Toggles or sets a reaction emoji on a Space Post/Response (`emoji: nil` clears `myReactionEmoji`).
    @discardableResult
    public func reactToSpacePost(postId: String, emoji: String?) async -> FfiPostReactionSummary? {
        guard let client else { return nil }
        do {
            let summary = try await client.reactToPost(postUuid: postId, emoji: emoji)
            applyPostReactionSummary(summary)
            return summary
        } catch {
            errorBanner = UserFacingError.message(for: error)
            return nil
        }
    }

    private func applyPostReactionSummary(_ summary: FfiPostReactionSummary) {
        func patch(_ post: FfiPostItem) -> FfiPostItem {
            guard post.id == summary.postId else { return post }
            return FfiPostItem(
                id: post.id,
                spaceId: post.spaceId,
                spaceTitle: post.spaceTitle,
                parentPostId: post.parentPostId,
                stageId: post.stageId,
                stageName: post.stageName,
                handle: post.handle,
                url: post.url,
                title: post.title,
                tagline: post.tagline,
                description: post.description,
                tags: post.tags,
                sortOrder: post.sortOrder,
                status: post.status,
                contentKind: post.contentKind,
                responseKind: post.responseKind,
                responseCount: post.responseCount,
                commentsEnabled: post.commentsEnabled,
                author: post.author,
                createdAtMs: post.createdAtMs,
                updatedAtMs: post.updatedAtMs,
                reactionTotal: summary.total,
                myReactionEmoji: summary.myReactionEmoji,
                room: post.room,
                can: post.can,
                document: post.document,
                poll: post.poll,
                event: post.event,
                link: post.link,
                gallery: post.gallery,
                curatedContributors: post.curatedContributors,
                curatedSpaces: post.curatedSpaces,
                reactionEmojis: summary.emojis,
                allowedReactionEmojis: summary.allowed.isEmpty ? post.allowedReactionEmojis : summary.allowed,
                availableEvents: post.availableEvents
            )
        }
        activeSpacePosts = activeSpacePosts.map(patch)
        reviewResponses = reviewResponses.map(patch)
        if var forum = platformForum {
            for idx in forum.categories.indices {
                forum.categories[idx].posts = forum.categories[idx].posts.map(patch)
            }
            platformForum = forum
        }
    }

    // MARK: - 3. Room Watch Toggle (`setRoomWatched` / `isRoomWatched` / `listWatchedSpaceRooms`)

    public func refreshWatchedSpaceRooms(spaceId: String? = nil) {
        guard let client else { return }
        if let rooms = try? client.listWatchedSpaceRooms(spaceUuid: spaceId) {
            watchedSpaceRoomIds = Set(rooms.map(\.roomId))
        }
    }

    public func isSpaceRoomWatched(_ roomId: String) -> Bool {
        if watchedSpaceRoomIds.contains(roomId) {
            return true
        }
        if let client, (try? client.isRoomWatched(roomUuid: roomId)) == true {
            watchedSpaceRoomIds.insert(roomId)
            return true
        }
        return false
    }

    public func toggleWatchSpaceRoom(
        roomId: String,
        spaceId: String,
        kind: FfiRoomKind,
        title: String
    ) async {
        let nextWatched = !watchedSpaceRoomIds.contains(roomId)
        if nextWatched {
            watchedSpaceRoomIds.insert(roomId)
        } else {
            watchedSpaceRoomIds.remove(roomId)
        }
        guard let client else { return }
        do {
            try await client.setRoomWatched(
                roomUuid: roomId,
                spaceUuid: spaceId,
                kind: kind,
                title: title,
                watched: nextWatched
            )
        } catch {
            // Roll back on failure
            if nextWatched {
                watchedSpaceRoomIds.remove(roomId)
            } else {
                watchedSpaceRoomIds.insert(roomId)
            }
            errorBanner = UserFacingError.message(for: error)
        }
    }

    // MARK: - 4. Server-Backed Scoped Search (`searchAlkemio`)

    public func openSpaceSearch(defaultScope: SpaceSearchScope? = nil) {
        if let defaultScope {
            spaceSearchScope = defaultScope
        } else {
            spaceSearchScope = activeSpaceLensId != nil ? .currentSpace : .allAlkemio
        }
        spaceSearchError = nil
        showSpaceSearchSheet = true
    }

    public func runSpaceSearch(loadMore: Bool = false) async {
        let raw = spaceSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            spaceSearchBuckets = []
            spaceSearchError = nil
            return
        }
        guard let client else { return }

        spaceSearchEpoch &+= 1
        let myEpoch = spaceSearchEpoch
        let capturedSession = sessionEpoch
        isSearchingSpaces = true
        spaceSearchError = nil
        defer {
            if spaceSearchEpoch == myEpoch && sessionEpoch == capturedSession {
                isSearchingSpaces = false
            }
        }

        let scopeId: String? = (spaceSearchScope == .allAlkemio) ? nil : activeSpaceLensId
        let stageId: String? = (spaceSearchScope == .currentStage) ? activeSpaceStageId : nil
        let categories: [String] = spaceSearchCategory.map { [$0] } ?? []
        var cursorsJson: String? = nil
        if loadMore {
            var cursorDict: [String: String] = [:]
            for bucket in spaceSearchBuckets {
                if let cursor = bucket.cursor, !cursor.isEmpty {
                    cursorDict[bucket.category] = cursor
                }
            }
            if !cursorDict.isEmpty,
               let data = try? JSONSerialization.data(withJSONObject: cursorDict),
               let json = String(data: data, encoding: .utf8)
            {
                cursorsJson = json
            }
        }

        let terms = raw
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let query = FfiAlkemioSearchQuery(
            terms: terms,
            scopeId: scopeId,
            stageId: stageId,
            types: [],
            size: 0,
            cursorsJson: cursorsJson,
            categories: categories
        )

        do {
            let buckets = try await client.searchAlkemio(query: query)
            guard spaceSearchEpoch == myEpoch && sessionEpoch == capturedSession else { return }
            if loadMore {
                var merged = spaceSearchBuckets
                for incoming in buckets {
                    if let idx = merged.firstIndex(where: { $0.category == incoming.category }) {
                        let existingIds = Set(merged[idx].hits.map(\.id))
                        let fresh = incoming.hits.filter { !existingIds.contains($0.id) }
                        merged[idx] = FfiAlkemioSearchBucket(
                            category: incoming.category,
                            total: incoming.total ?? merged[idx].total,
                            cursor: incoming.cursor,
                            hits: merged[idx].hits + fresh
                        )
                    } else {
                        merged.append(incoming)
                    }
                }
                spaceSearchBuckets = merged
            } else {
                spaceSearchBuckets = buckets
            }
        } catch {
            guard spaceSearchEpoch == myEpoch && sessionEpoch == capturedSession else { return }
            spaceSearchError = UserFacingError.message(for: error)
        }
    }

    public func openSearchHit(_ hit: FfiAlkemioSearchHit) async {
        showSpaceSearchSheet = false
        if let docKind = hit.documentKind, docKind != .other {
            openDocument(
                id: hit.id,
                kind: docKind,
                title: hit.title,
                fallbackUrl: hit.url,
                discussionRoomId: hit.roomId
            )
            return
        }
        let upperType = hit.entityType.uppercased()
        if upperType.contains("SPACE") && hit.parentPostId == nil && hit.spaceId == nil {
            await selectSpaceLens(hit.id)
            return
        }
        if let spaceId = hit.spaceId, !spaceId.isEmpty {
            await selectSpaceLens(spaceId, initialPostId: hit.parentPostId ?? hit.id)
            return
        }
        if let roomId = hit.roomId, !roomId.isEmpty {
            selectNavSection(.chats)
            selectRoom(roomId)
            return
        }
        if let rawUrl = hit.url, !rawUrl.isEmpty {
            _ = await openLink(rawUrl)
        }
    }

    // MARK: - 5. Space Membership Application (`applyToSpace`)

    /// Submits a Space membership application with verbatim `question` keys and exact `sortOrder`
    /// matching `SpaceDetail.applicationForm` (`WP-M7-2b`).
    @discardableResult
    public func submitSpaceApplication(
        spaceId: String,
        answers: [FfiSpaceApplicationAnswer]
    ) async -> Bool {
        guard let client else { return false }
        isSubmittingSpaceApplication = true
        defer { isSubmittingSpaceApplication = false }
        do {
            _ = try await client.applyToSpace(spaceUuid: spaceId, answers: answers)
            appliedSpaceIds.insert(spaceId)
            showSpaceApplicationSheet = false
            await selectSpaceLens(spaceId, initialPostId: selectedSpacePostId)
            return true
        } catch {
            errorBanner = UserFacingError.message(for: error)
            return false
        }
    }

    // MARK: - 6. Platform Forum (`getPlatformForum`)

    public func loadPlatformForum() async {
        guard let client else { return }
        if let forum = try? await client.getPlatformForum(), forum.canRead {
            platformForum = forum
            if selectedForumCategoryId == nil {
                selectedForumCategoryId = forum.categories.first(where: { !$0.archived })?.id ?? forum.categories.first?.id
            }
        }
    }

    public var activeForumCategory: FfiForumCategoryView? {
        guard let forum = platformForum else { return nil }
        if let id = selectedForumCategoryId,
           let match = forum.categories.first(where: { $0.id == id })
        {
            return match
        }
        return forum.categories.first
    }

    public var selectedForumPost: FfiPostItem? {
        guard let id = selectedForumPostId, let forum = platformForum else { return nil }
        for cat in forum.categories {
            if let found = cat.posts.first(where: { $0.id == id }) {
                return found
            }
        }
        return nil
    }

    public func openPlatformForum(categoryId: String? = nil) async {
        closeDockedSpaceMemo(closeSession: true, promoteIfUnsaved: true)
        await closeSpaceDiscussion()
        isPlatformForumActive = true
        activeSpaceLensId = nil
        showSpaceSwitcherSidebar = false
        selectedNavSection = .spaces
        showAlkemioNotificationsFeed = false
        if platformForum == nil {
            await loadPlatformForum()
        }
        if let categoryId {
            selectedForumCategoryId = categoryId
        } else if selectedForumCategoryId == nil {
            selectedForumCategoryId = platformForum?.categories.first(where: { !$0.archived })?.id
                ?? platformForum?.categories.first?.id
        }
        selectedForumPostId = activeForumCategory?.posts.first?.id
        syncSpaceLiveContext()
    }

    public func selectForumCategory(_ categoryId: String) {
        selectedForumCategoryId = categoryId
        selectedForumPostId = activeForumCategory?.posts.first?.id
        syncSpaceLiveContext()
    }

    public func selectForumPost(_ postId: String?) {
        let changed = (selectedForumPostId != postId)
        selectedForumPostId = postId
        if changed && spaceDiscussion != nil {
            Task { @MainActor [weak self] in
                await self?.closeSpaceDiscussion()
            }
        }
        syncSpaceLiveContext()
    }

    // MARK: - 7. Live Updates (`setLiveContext` + `subscribeSpaceLiveEvents`)

    public func syncSpaceLiveContext() {
        guard let client else { return }
        let context: FfiSpaceLiveContext
        if isPlatformForumActive, let forum = platformForum {
            context = FfiSpaceLiveContext(
                spaceId: nil,
                postId: selectedForumPostId,
                forumId: forum.id
            )
        } else if isSpacesSectionActive, let spaceId = activeSpaceLensId {
            context = FfiSpaceLiveContext(
                spaceId: spaceId,
                postId: selectedReviewResponseId ?? selectedSpacePostId,
                forumId: nil
            )
        } else {
            context = FfiSpaceLiveContext(spaceId: nil, postId: nil, forumId: nil)
        }
        Task { @MainActor in
            try? await client.setLiveContext(context: context)
        }
    }

    public func startSpaceLiveEventsSubscription() async {
        guard let client else { return }
        stopSpaceLiveEventsSubscription()
        let capturedSession = sessionEpoch
        let listener = SpaceLiveEventBridge { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.sessionEpoch == capturedSession else { return }
                await self.handleSpaceLiveEvent(event)
            }
        }
        if let sub = try? await client.subscribeSpaceLiveEvents(listener: listener) {
            if sessionEpoch == capturedSession {
                spaceLiveSubscription = sub
            } else {
                sub.cancel()
            }
        }
    }

    public func stopSpaceLiveEventsSubscription() {
        spaceLiveSubscription?.cancel()
        spaceLiveSubscription = nil
        if let client {
            Task { @MainActor in
                try? await client.setLiveContext(
                    context: FfiSpaceLiveContext(spaceId: nil, postId: nil, forumId: nil)
                )
            }
        }
    }

    /// Handles all 5 `FfiSpaceLiveEvent` variants plus `nil` (lagged -> refresh active Space/Activity).
    public func handleSpaceLiveEvent(_ event: FfiSpaceLiveEvent?) async {
        guard let event else {
            // Lagged delivery: refresh active Space/Forum & Activity views cleanly.
            if isActivitySectionActive {
                await loadAlkemioNotifications(reset: true)
            }
            if isPlatformForumActive {
                await loadPlatformForum()
            } else if let spaceId = activeSpaceLensId {
                await selectSpaceLens(spaceId, initialPostId: selectedSpacePostId)
            }
            return
        }

        switch event {
        case .notificationsUnreadCountChanged(let count):
            alkemioNotificationsUnreadCount = count
            if isActivitySectionActive {
                await loadAlkemioNotifications(reset: true)
            }
        case .spaceActivityCreated(let spaceId, _):
            if spaceId == activeSpaceLensId {
                spaceLiveToastMessage = ClarityStrings.spacesLiveUpdated
                await loadSpaces(refreshRemote: true)
            }
        case .postChanged(let post):
            applyUpdatedPostInMemory(post)
            if post.spaceId == activeSpaceLensId,
               !activeSpacePosts.contains(where: { $0.id == post.id })
            {
                activeSpacePosts.insert(post, at: 0)
            }
            spaceLiveToastMessage = ClarityStrings.spacesLiveUpdated
        case .responseCreated(let parentPostId, let response):
            if reviewModePostId == parentPostId,
               !reviewResponses.contains(where: { $0.id == response.id })
            {
                reviewResponses.insert(response, at: 0)
            }
            spaceLiveToastMessage = ClarityStrings.spacesLiveUpdated
        case .forumDiscussionCreated(let forumId, let post):
            if var forum = platformForum, forum.id == forumId {
                if let catId = post.stageId ?? selectedForumCategoryId,
                   let cIdx = forum.categories.firstIndex(where: { $0.id == catId }),
                   !forum.categories[cIdx].posts.contains(where: { $0.id == post.id })
                {
                    forum.categories[cIdx].posts.insert(post, at: 0)
                    platformForum = forum
                } else {
                    await loadPlatformForum()
                }
            }
            spaceLiveToastMessage = ClarityStrings.spacesLiveUpdated
        }
    }

    // MARK: - 8. Persisted Opened Personal Mentions (`listOpenedActivityItemIds` / `markActivityItemOpened`)

    public func hydrateOpenedActivityItemIds() {
        guard let client else { return }
        if let opened = try? client.listOpenedActivityItemIds() {
            completedActivityQueueItemIds.formUnion(opened)
        }
    }

    public func persistOpenedPersonalMention(notificationId: String) {
        guard let client else { return }
        try? client.markActivityItemOpened(notificationUuid: notificationId, opened: true)
    }

    public func resetSpacesPhase2State() {
        stopSpaceLiveEventsSubscription()
        spacePostDrafts = []
        activePostComposerDraft = nil
        showPostComposerSheet = false
        editingPostTarget = nil
        showStandaloneDocSheet = false
        isSubmittingPostAction = false
        watchedSpaceRoomIds.removeAll()
        showSpaceSearchSheet = false
        spaceSearchQuery = ""
        spaceSearchScope = .currentSpace
        spaceSearchCategory = nil
        spaceSearchBuckets = []
        isSearchingSpaces = false
        spaceSearchError = nil
        showSpaceApplicationSheet = false
        appliedSpaceIds.removeAll()
        isSubmittingSpaceApplication = false
        platformForum = nil
        isPlatformForumActive = false
        selectedForumCategoryId = nil
        selectedForumPostId = nil
        spaceLiveToastMessage = nil
    }
}
