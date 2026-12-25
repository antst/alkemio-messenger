package io.alkem.messenger.core

import uniffi.alkemio_ffi.AlkemioClient
import uniffi.alkemio_ffi.BoardCamera
import uniffi.alkemio_ffi.BoardCommand
import uniffi.alkemio_ffi.BoardFrame
import uniffi.alkemio_ffi.BoardImageSize
import uniffi.alkemio_ffi.BoardImageUpload
import uniffi.alkemio_ffi.BoardMinimap
import uniffi.alkemio_ffi.BoardPoint
import uniffi.alkemio_ffi.BoardPointerButton
import uniffi.alkemio_ffi.BoardPointerSample
import uniffi.alkemio_ffi.BoardPointerTool
import uniffi.alkemio_ffi.BoardRect
import uniffi.alkemio_ffi.BoardSearchHit
import uniffi.alkemio_ffi.CollabIdentity
import uniffi.alkemio_ffi.CollabStatus
import uniffi.alkemio_ffi.DocumentIntent
import uniffi.alkemio_ffi.FfiAccountPrivacySettings
import uniffi.alkemio_ffi.FfiActorPresence
import uniffi.alkemio_ffi.FfiActorProfile
import uniffi.alkemio_ffi.FfiAlkemioLinkTarget
import uniffi.alkemio_ffi.FfiAlkemioNotificationsPage
import uniffi.alkemio_ffi.FfiAlkemioSearchBucket
import uniffi.alkemio_ffi.FfiAlkemioSearchQuery
import uniffi.alkemio_ffi.FfiAppPreferences
import uniffi.alkemio_ffi.FfiBadgeSummary
import uniffi.alkemio_ffi.FfiBoardSession
import uniffi.alkemio_ffi.FfiCachedPdfDocument
import uniffi.alkemio_ffi.FfiChatFilter
import uniffi.alkemio_ffi.FfiChatFolder
import uniffi.alkemio_ffi.FfiChatFolderSummary
import uniffi.alkemio_ffi.FfiContinueWorkingItem
import uniffi.alkemio_ffi.FfiCreateStandaloneDocumentRequest
import uniffi.alkemio_ffi.FfiCreatedPostResult
import uniffi.alkemio_ffi.FfiDocumentEventListener
import uniffi.alkemio_ffi.FfiDocumentInfo
import uniffi.alkemio_ffi.FfiEngineConfig
import uniffi.alkemio_ffi.FfiEventListener
import uniffi.alkemio_ffi.FfiForumView
import uniffi.alkemio_ffi.FfiLinkSpan
import uniffi.alkemio_ffi.FfiLiveKitJoin
import uniffi.alkemio_ffi.FfiLoginRequest
import uniffi.alkemio_ffi.FfiMemoSession
import uniffi.alkemio_ffi.FfiMentionSpan
import uniffi.alkemio_ffi.FfiMessageReader
import uniffi.alkemio_ffi.FfiOutboxReceipt
import uniffi.alkemio_ffi.FfiPostItem
import uniffi.alkemio_ffi.FfiPostOrder
import uniffi.alkemio_ffi.FfiPostPage
import uniffi.alkemio_ffi.FfiPostReactionSummary
import uniffi.alkemio_ffi.FfiPresenceState
import uniffi.alkemio_ffi.FfiPushTransport
import uniffi.alkemio_ffi.FfiQuickSwitcherItem
import uniffi.alkemio_ffi.FfiReactionSender
import uniffi.alkemio_ffi.FfiResolvedDocumentTarget
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiRoomMember
import uniffi.alkemio_ffi.FfiRoomMessageContextPage
import uniffi.alkemio_ffi.FfiRoomSummary
import uniffi.alkemio_ffi.FfiSearchResults
import uniffi.alkemio_ffi.FfiSecureStore
import uniffi.alkemio_ffi.FfiSendMediaRequest
import uniffi.alkemio_ffi.FfiSharedContentCounts
import uniffi.alkemio_ffi.FfiSharedContentItem
import uniffi.alkemio_ffi.FfiSharedContentKind
import uniffi.alkemio_ffi.FfiSpaceActivityPage
import uniffi.alkemio_ffi.FfiSpaceApplicationAnswer
import uniffi.alkemio_ffi.FfiSpaceApplicationResult
import uniffi.alkemio_ffi.FfiSpaceDetail
import uniffi.alkemio_ffi.FfiSpaceDocumentSummary
import uniffi.alkemio_ffi.FfiSpaceLensState
import uniffi.alkemio_ffi.FfiSpaceLiveContext
import uniffi.alkemio_ffi.FfiSpaceLiveEventListener
import uniffi.alkemio_ffi.FfiSpaceMemberPage
import uniffi.alkemio_ffi.FfiSpacePostDraft
import uniffi.alkemio_ffi.FfiSpaceSummary
import uniffi.alkemio_ffi.FfiSubscription
import uniffi.alkemio_ffi.FfiTimelineItem
import uniffi.alkemio_ffi.FfiTimelinePage
import uniffi.alkemio_ffi.FfiUpdateActorProfileInput
import uniffi.alkemio_ffi.FfiUpdatePostRequest
import uniffi.alkemio_ffi.FfiUrlPreview
import uniffi.alkemio_ffi.FfiUserDirectoryEntry
import uniffi.alkemio_ffi.FfiWatchedSpaceRoom
import uniffi.alkemio_ffi.FfiWopiDocumentSession
import uniffi.alkemio_ffi.MemoChanges
import uniffi.alkemio_ffi.MemoCommand
import uniffi.alkemio_ffi.MemoSelection
import uniffi.alkemio_ffi.MemoSnapshot

interface EventSubscriptionHandle {
    fun cancel()
}

interface MemoSessionGateway {
    fun sessionId(): String
    fun documentId(): String
    fun status(): CollabStatus
    fun snapshot(): MemoSnapshot
    fun takeChanges(): MemoChanges
    fun command(revision: ULong, command: MemoCommand)
    fun setSelection(revision: ULong, selection: MemoSelection?)
    fun park()
    fun retry()
    fun reloadSaved()
    fun closeWindow()
    fun exportMarkdown(): String
    suspend fun persist()
    suspend fun exportPdf(): ByteArray
}

class RealMemoSessionGateway(
    private val session: FfiMemoSession,
) : MemoSessionGateway {
    override fun sessionId(): String = session.sessionId()
    override fun documentId(): String = session.documentId()
    override fun status(): CollabStatus = session.status()
    override fun snapshot(): MemoSnapshot = session.snapshot()
    override fun takeChanges(): MemoChanges = session.takeChanges()
    override fun command(revision: ULong, command: MemoCommand) = session.command(revision, command)
    override fun setSelection(revision: ULong, selection: MemoSelection?) = session.setSelection(revision, selection)
    override fun park() = session.park()
    override fun retry() = session.retry()
    override fun reloadSaved() = session.reloadSaved()
    override fun closeWindow() {
        runCatching { session.closeWindow() }
        runCatching { session.close() }
    }
    override fun exportMarkdown(): String = session.exportMarkdown()
    override suspend fun persist() = session.persist()
    override suspend fun exportPdf(): ByteArray = session.exportPdf()
}

interface BoardSessionGateway {
    fun sessionId(): String
    fun documentId(): String
    fun status(): CollabStatus
    fun takeFrame(sinceRev: ULong?): BoardFrame
    fun pointerBatch(samples: List<BoardPointerSample>, camera: BoardCamera) {}
    fun command(command: BoardCommand) {}
    fun sendReaction(emoji: String, x: Double, y: Double) {}
    fun startTimer(durationSecs: UInt) {}
    fun cancelTimer() {}
    suspend fun uploadBoardImage(input: BoardImageUpload): String = ""
    suspend fun exportExcalidrawJson(): String = "{}"
    fun setViewport(rect: BoardRect)
    fun setPointer(point: BoardPoint?, button: BoardPointerButton, tool: BoardPointerTool)
    fun follow(clientId: ULong?)
    fun minimap(): BoardMinimap = BoardMinimap(null, null, emptyList())
    fun findText(query: String): List<BoardSearchHit> = emptyList()
    fun fitElement(id: String) {}
    fun fitScene()
    fun fitFrame(id: String)
    fun exportSvg(frameId: String?): String
    suspend fun exportPdf(frameId: String?): ByteArray
    suspend fun resolveAsset(storageId: String, size: BoardImageSize): String
    fun park()
    fun retry()
    fun discardLocalEdits() {}
    fun reloadSaved() {}
    fun closeWindow()
}

class RealBoardSessionGateway(
    private val session: FfiBoardSession,
) : BoardSessionGateway {
    override fun sessionId(): String = session.sessionId()
    override fun documentId(): String = session.documentId()
    override fun status(): CollabStatus = session.status()
    override fun takeFrame(sinceRev: ULong?): BoardFrame = session.takeFrame(sinceRev)
    override fun pointerBatch(samples: List<BoardPointerSample>, camera: BoardCamera) =
        session.pointerBatch(samples, camera)
    override fun command(command: BoardCommand) = session.command(command)
    override fun sendReaction(emoji: String, x: Double, y: Double) = session.sendReaction(emoji, x, y)
    override fun startTimer(durationSecs: UInt) = session.startTimer(durationSecs)
    override fun cancelTimer() = session.cancelTimer()
    override suspend fun uploadBoardImage(input: BoardImageUpload): String = session.uploadBoardImage(input)
    override suspend fun exportExcalidrawJson(): String = session.exportExcalidrawJson()
    override fun setViewport(rect: BoardRect) = session.setViewport(rect)
    override fun setPointer(point: BoardPoint?, button: BoardPointerButton, tool: BoardPointerTool) =
        session.setPointer(point, button, tool)
    override fun follow(clientId: ULong?) = session.follow(clientId)
    override fun minimap(): BoardMinimap = session.minimap()
    override fun findText(query: String): List<BoardSearchHit> = session.findText(query)
    override fun fitElement(id: String) = session.fitElement(id)
    override fun fitScene() = session.fitScene()
    override fun fitFrame(id: String) = session.fitFrame(id)
    override fun exportSvg(frameId: String?): String = session.exportSvg(frameId)
    override suspend fun exportPdf(frameId: String?): ByteArray = session.exportPdf(frameId)
    override suspend fun resolveAsset(storageId: String, size: BoardImageSize): String =
        session.resolveAsset(storageId, size)
    override fun park() = session.park()
    override fun retry() = session.retry()
    override fun discardLocalEdits() = session.discardLocalEdits()
    override fun reloadSaved() = session.reloadSaved()
    override fun closeWindow() {
        runCatching { session.closeWindow() }
        runCatching { session.close() }
    }
}

/**
 * Thin Kotlin contract over UniFFI [AlkemioClient] so [AlkemioStore] stays 100% unit-testable
 * on the JVM without loading native `.so` libraries during unit tests.
 */
interface AlkemioClientGateway {
    suspend fun subscribeEvents(listener: FfiEventListener): EventSubscriptionHandle
    suspend fun beginLogin(): FfiLoginRequest
    suspend fun completeLogin(code: String, state: String)
    suspend fun restoreSession(): Boolean
    suspend fun startSync()
    suspend fun stopSync()
    suspend fun shutdown(timeoutMs: ULong?)
    suspend fun forceShutdown()
    suspend fun logout()

    fun cachedConversations(filter: FfiChatFilter, includeArchived: Boolean): List<FfiRoomSummary>
    fun badgeSummary(): FfiBadgeSummary
    fun effectiveBadgeCount(): UInt
    fun appPreferences(): FfiAppPreferences
    suspend fun updateAppPreferences(preferences: FfiAppPreferences): FfiAppPreferences
    fun topReactionEmojis(limit: UInt): List<String>

    fun listChatFolders(): List<FfiChatFolderSummary>
    suspend fun createChatFolder(title: String, iconEmoji: String?, roomUuids: List<String>): FfiChatFolder
    suspend fun updateChatFolder(
        folderId: String,
        title: String?,
        iconEmoji: String?,
        clearIcon: Boolean,
        isHidden: Boolean?,
        showsUnreadCount: Boolean?,
    ): FfiChatFolder
    suspend fun deleteChatFolder(folderId: String)
    suspend fun reorderChatFolders(orderedFolderIds: List<String>)
    suspend fun setChatFolderMembership(folderId: String, roomUuid: String, isMember: Boolean)
    suspend fun markFolderRead(folderId: String): UInt

    fun cachedTimeline(roomUuid: String, beforeTsMs: Long?, limit: UInt): List<FfiTimelineItem>
    fun cachedThread(roomUuid: String, threadRootUuid: String, limit: UInt): List<FfiTimelineItem>
    suspend fun fetchRoomHistory(roomUuid: String, fromToken: String?, limit: UInt): FfiTimelinePage
    suspend fun fetchThreadReplies(
        roomUuid: String,
        rootUuid: String,
        fromToken: String?,
        limit: UInt,
    ): FfiTimelinePage
    fun getThreadDraft(roomUuid: String, threadRootUuid: String): String?
    fun saveThreadDraft(roomUuid: String, threadRootUuid: String, text: String): ULong
    fun clearThreadDraft(roomUuid: String, threadRootUuid: String)

    suspend fun sendTextMessage(
        roomUuid: String,
        plain: String,
        html: String? = null,
        replyToUuid: String? = null,
        threadRootUuid: String? = null,
        mentionUserIds: List<String> = emptyList(),
        mentionSpans: List<FfiMentionSpan> = emptyList(),
        mentionRoom: Boolean = false,
    ): FfiOutboxReceipt
    suspend fun sendMediaFile(req: FfiSendMediaRequest): FfiOutboxReceipt
    suspend fun editMessage(
        roomUuid: String,
        targetUuid: String,
        plain: String,
        html: String? = null,
        mentionUserIds: List<String> = emptyList(),
        mentionSpans: List<FfiMentionSpan> = emptyList(),
        preservedLinks: List<FfiLinkSpan> = emptyList(),
        mentionRoom: Boolean = false,
    ): String
    suspend fun forwardMessage(
        sourceRoomUuid: String,
        messageUuid: String,
        targetRoomUuid: String,
    ): FfiOutboxReceipt
    suspend fun redactMessage(roomUuid: String, targetUuid: String, reason: String? = null): String
    suspend fun toggleReaction(roomUuid: String, targetUuid: String, emojiKey: String): Boolean
    suspend fun listMessageReactions(roomUuid: String, targetUuid: String): List<FfiReactionSender>
    fun listMessageReaders(roomUuid: String, messageUuid: String): List<FfiMessageReader>
    suspend fun fetchUrlPreview(url: String): FfiUrlPreview?
    fun cachedActorPresence(): List<FfiActorPresence>
    suspend fun refreshActorPresence(actorUuid: String): FfiPresenceState?

    suspend fun markRead(
        roomUuid: String,
        eventUuid: String,
        isPrivate: Boolean = false,
        threadRootUuid: String? = null,
    )
    suspend fun markRoomAsRead(roomUuid: String): Boolean
    suspend fun setRoomPinned(roomUuid: String, pinned: Boolean)
    suspend fun setRoomMuted(roomUuid: String, muted: Boolean)
    suspend fun setRoomArchived(roomUuid: String, archived: Boolean)
    suspend fun setRoomMarkedUnread(roomUuid: String, markedUnread: Boolean)
    suspend fun leaveRoom(roomUuid: String)
    fun saveDraft(
        roomUuid: String,
        text: String,
        replyToUuid: String? = null,
        threadRootUuid: String? = null,
        editingUuid: String? = null,
    ): ULong

    suspend fun searchMessages(
        term: String,
        roomUuids: List<String>?,
        limit: UInt,
        nextBatch: String?,
    ): FfiSearchResults
    fun quickSwitcherSearch(query: String, limit: UInt): List<FfiQuickSwitcherItem>
    suspend fun searchUsers(term: String, limit: UInt): List<FfiUserDirectoryEntry>
    suspend fun openOrCreateDirect(peerActorUuid: String): String
    suspend fun createGroup(
        name: String?,
        topic: String?,
        inviteeUuids: List<String>,
        avatarMxc: String?,
    ): String
    suspend fun listMembers(roomUuid: String): List<FfiRoomMember>
    fun roomSharedContentCounts(roomUuid: String): FfiSharedContentCounts
    fun listRoomSharedContent(
        roomUuid: String,
        kind: FfiSharedContentKind,
        beforeTsMs: Long?,
        limit: UInt,
    ): List<FfiSharedContentItem>

    suspend fun listAlkemioNotifications(
        first: UInt,
        afterCursor: String?,
    ): FfiAlkemioNotificationsPage
    suspend fun markAlkemioNotificationsRead(notificationUuids: List<String>): UInt
    suspend fun markAlkemioNotificationsUnread(notificationUuids: List<String>): UInt

    suspend fun getMyProfile(): FfiActorProfile
    suspend fun updateMyProfile(input: FfiUpdateActorProfileInput): FfiActorProfile
    suspend fun uploadMyAvatar(
        bytes: ByteArray,
        mimeType: String,
        filename: String,
        aspectRatio: Double? = null,
    ): FfiActorProfile
    suspend fun removeMyAvatar(): FfiActorProfile
    suspend fun getAccountPrivacySettings(): FfiAccountPrivacySettings
    suspend fun updateAccountPrivacySettings(settings: FfiAccountPrivacySettings): FfiAccountPrivacySettings

    suspend fun fetchMediaPath(mxcUri: String, thumbWidth: UInt?, thumbHeight: UInt?): String
    suspend fun fetchMediaPathTracked(
        mxcUri: String,
        thumbWidth: UInt?,
        thumbHeight: UInt?,
        transferId: String,
        roomUuid: String?,
    ): String
    suspend fun cancelMediaTransfer(transferId: String): Boolean

    // LiveKit MatrixRTC Calls
    suspend fun joinCall(roomUuid: String, callId: String): FfiLiveKitJoin
    suspend fun sendCallNotify(roomUuid: String, callId: String, joinToken: String, isVideo: Boolean): String
    suspend fun declineCall(roomUuid: String, notificationEventUuid: String, callId: String?): String
    suspend fun leaveCall(roomUuid: String)
    suspend fun leaveCallAttempt(roomUuid: String, joinToken: String)

    // Push Registration & Badge Reset
    suspend fun registerPushToken(transport: FfiPushTransport, deviceToken: String, userAgent: String?): String
    suspend fun resetPushBadge()

    // Collaborative Memos & Documents (WP-COLLAB-1b)
    suspend fun subscribeDocumentEvents(listener: FfiDocumentEventListener): EventSubscriptionHandle? = null
    suspend fun documentInfo(id: String): FfiDocumentInfo? = null
    suspend fun resolveDocumentLink(url: String): FfiDocumentInfo? = null
    suspend fun renameDocument(id: String, title: String) {}
    suspend fun deleteDocument(id: String) {}
    suspend fun openMemo(id: String, intent: DocumentIntent, identity: CollabIdentity): MemoSessionGateway? = null
    suspend fun openWhiteboard(id: String, intent: DocumentIntent, identity: CollabIdentity): BoardSessionGateway? = null

    // Spaces Lens, RoomInterest, Polls, Comment Context & Collabora WOPI (WP-M7-1)
    fun cachedSpaces(): List<FfiSpaceSummary> = emptyList()
    suspend fun listMySpaces(): List<FfiSpaceSummary> = emptyList()
    suspend fun getSpaceDetail(spaceUuid: String): FfiSpaceDetail? = null
    suspend fun listSpacePosts(
        spaceUuid: String,
        stageUuid: String?,
        kinds: List<String>?,
        order: FfiPostOrder,
        first: UInt,
        after: String?,
    ): FfiPostPage = FfiPostPage(items = emptyList(), endCursor = null, hasNextPage = false)
    suspend fun getPostDetail(postUuid: String): FfiPostItem? = null
    suspend fun listPostResponses(
        postUuid: String,
        mineOnly: Boolean,
        order: FfiPostOrder,
        first: UInt,
        after: String?,
    ): FfiPostPage = FfiPostPage(items = emptyList(), endCursor = null, hasNextPage = false)
    suspend fun listSpaceMembers(
        spaceUuid: String,
        terms: String?,
        first: UInt,
        after: String?,
    ): FfiSpaceMemberPage = FfiSpaceMemberPage(items = emptyList(), endCursor = null, hasNextPage = false)
    suspend fun listSpaceActivity(
        spaceUuid: String?,
        mineOnly: Boolean,
        first: UInt,
        after: String?,
    ): FfiSpaceActivityPage = FfiSpaceActivityPage(items = emptyList(), endCursor = null, hasNextPage = false)
    suspend fun listContinueWorking(limit: UInt): List<FfiContinueWorkingItem> = emptyList()
    fun recordRecentWorkItem(item: FfiContinueWorkingItem) {}
    fun pinSpace(spaceUuid: String, pinned: Boolean) {}
    fun getSpaceLensState(spaceUuid: String): FfiSpaceLensState? = null
    fun setSpaceLensState(state: FfiSpaceLensState) {}
    suspend fun joinSpace(spaceUuid: String) {}
    suspend fun respondToMembershipRequest(requestUuid: String, event: String) {}
    suspend fun votePoll(postUuid: String, optionUuids: List<String>): FfiPostItem {
        throw UnsupportedOperationException("votePoll not implemented")
    }
    suspend fun openWopiDocument(documentUuid: String): FfiWopiDocumentSession {
        throw UnsupportedOperationException("openWopiDocument not implemented")
    }
    suspend fun acquireRoomInterest(roomUuid: String, kind: FfiRoomKind): ULong = 0uL
    suspend fun releaseRoomInterest(leaseId: ULong) {}
    suspend fun setRoomInterestSlot(slot: String, roomUuid: String?, kind: FfiRoomKind) {}
    suspend fun clearAllRoomInterestSlots() {}
    suspend fun resolveAlkemioLink(url: String): FfiAlkemioLinkTarget = FfiAlkemioLinkTarget.ExternalUrl(url)
    suspend fun resolveDocumentTarget(documentUuid: String): FfiResolvedDocumentTarget? = null
    suspend fun fetchDocumentPdf(documentUuid: String): FfiCachedPdfDocument {
        throw UnsupportedOperationException("fetchDocumentPdf not implemented")
    }
    suspend fun reloadDocumentPdf(documentUuid: String): FfiCachedPdfDocument =
        fetchDocumentPdf(documentUuid)
    suspend fun evictSpaceLocalState(spaceUuid: String, spaceRoomUuids: List<String>) {}
    suspend fun fetchRoomMessageContext(
        roomUuid: String,
        eventUuid: String,
        limit: UInt,
    ): FfiRoomMessageContextPage = FfiRoomMessageContextPage(
        items = emptyList(),
        targetEventFound = false,
        startToken = null,
        endToken = null,
    )

    // Spaces Phase 2: Drafts, Contribute, React, Watch, Search, Apply, Forum & Live Updates (WP-M7-2)
    fun savePostDraft(draft: FfiSpacePostDraft): FfiSpacePostDraft = draft
    fun listPostDrafts(spaceUuid: String?): List<FfiSpacePostDraft> = emptyList()
    fun deletePostDraft(draftUuid: String): Boolean = false
    suspend fun publishPostDraft(draftUuid: String): FfiCreatedPostResult {
        throw UnsupportedOperationException("publishPostDraft not implemented")
    }
    suspend fun createStandaloneDocument(req: FfiCreateStandaloneDocumentRequest): FfiSpaceDocumentSummary {
        throw UnsupportedOperationException("createStandaloneDocument not implemented")
    }
    suspend fun updatePost(req: FfiUpdatePostRequest): FfiPostItem {
        throw UnsupportedOperationException("updatePost not implemented")
    }
    suspend fun deletePost(postUuid: String): String = postUuid
    suspend fun setPostStatus(postUuid: String, event: String, notify: Boolean?): FfiPostItem {
        throw UnsupportedOperationException("setPostStatus not implemented")
    }
    suspend fun reactToPost(postUuid: String, emoji: String?): FfiPostReactionSummary {
        throw UnsupportedOperationException("reactToPost not implemented")
    }
    suspend fun searchAlkemio(query: FfiAlkemioSearchQuery): List<FfiAlkemioSearchBucket> = emptyList()
    suspend fun applyToSpace(
        spaceUuid: String,
        answers: List<FfiSpaceApplicationAnswer>,
    ): FfiSpaceApplicationResult {
        throw UnsupportedOperationException("applyToSpace not implemented")
    }
    fun markActivityItemOpened(notificationUuid: String, opened: Boolean) {}
    fun listOpenedActivityItemIds(): List<String> = emptyList()
    suspend fun subscribeSpaceLiveEvents(listener: FfiSpaceLiveEventListener): EventSubscriptionHandle? = null
    suspend fun getPlatformForum(): FfiForumView? = null
    suspend fun setRoomWatched(
        roomUuid: String,
        spaceUuid: String,
        kind: FfiRoomKind,
        title: String,
        watched: Boolean,
    ) {}
    fun isRoomWatched(roomUuid: String): Boolean = false
    fun listWatchedSpaceRooms(spaceUuid: String?): List<FfiWatchedSpaceRoom> = emptyList()
    suspend fun setLiveContext(context: FfiSpaceLiveContext) {}

    fun close()
}

typealias AlkemioClientFactory = (FfiEngineConfig, FfiSecureStore) -> AlkemioClientGateway

class RealAlkemioClientGateway(
    private val client: AlkemioClient,
) : AlkemioClientGateway {

    override suspend fun subscribeEvents(listener: FfiEventListener): EventSubscriptionHandle {
        val sub: FfiSubscription = client.subscribeEvents(listener)
        return object : EventSubscriptionHandle {
            override fun cancel() {
                sub.cancel()
                sub.close()
            }
        }
    }

    override suspend fun beginLogin(): FfiLoginRequest = client.beginLogin()
    override suspend fun completeLogin(code: String, state: String) = client.completeLogin(code, state)
    override suspend fun restoreSession(): Boolean = client.restoreSession()
    override suspend fun startSync() = client.startSync()
    override suspend fun stopSync() = client.stopSync()
    override suspend fun shutdown(timeoutMs: ULong?) = client.shutdown(timeoutMs)
    override suspend fun forceShutdown() = client.forceShutdown()
    override suspend fun logout() = client.logout()

    override fun cachedConversations(filter: FfiChatFilter, includeArchived: Boolean): List<FfiRoomSummary> =
        client.cachedConversations(filter, includeArchived)

    override fun badgeSummary(): FfiBadgeSummary = client.badgeSummary()
    override fun effectiveBadgeCount(): UInt = client.effectiveBadgeCount()
    override fun appPreferences(): FfiAppPreferences = client.appPreferences()
    override suspend fun updateAppPreferences(preferences: FfiAppPreferences): FfiAppPreferences =
        client.updateAppPreferences(preferences)
    override fun topReactionEmojis(limit: UInt): List<String> = client.topReactionEmojis(limit)

    override fun listChatFolders(): List<FfiChatFolderSummary> = client.listChatFolders()
    override suspend fun createChatFolder(
        title: String,
        iconEmoji: String?,
        roomUuids: List<String>,
    ): FfiChatFolder = client.createChatFolder(title, iconEmoji, roomUuids)

    override suspend fun updateChatFolder(
        folderId: String,
        title: String?,
        iconEmoji: String?,
        clearIcon: Boolean,
        isHidden: Boolean?,
        showsUnreadCount: Boolean?,
    ): FfiChatFolder = client.updateChatFolder(folderId, title, iconEmoji, clearIcon, isHidden, showsUnreadCount)

    override suspend fun deleteChatFolder(folderId: String) = client.deleteChatFolder(folderId)
    override suspend fun reorderChatFolders(orderedFolderIds: List<String>) =
        client.reorderChatFolders(orderedFolderIds)
    override suspend fun setChatFolderMembership(folderId: String, roomUuid: String, isMember: Boolean) =
        client.setChatFolderMembership(folderId, roomUuid, isMember)
    override suspend fun markFolderRead(folderId: String): UInt = client.markFolderRead(folderId)

    override fun cachedTimeline(roomUuid: String, beforeTsMs: Long?, limit: UInt): List<FfiTimelineItem> =
        client.cachedTimeline(roomUuid, beforeTsMs, limit)
    override fun cachedThread(roomUuid: String, threadRootUuid: String, limit: UInt): List<FfiTimelineItem> =
        client.cachedThread(roomUuid, threadRootUuid, limit)
    override suspend fun fetchRoomHistory(roomUuid: String, fromToken: String?, limit: UInt): FfiTimelinePage =
        client.fetchRoomHistory(roomUuid, fromToken, limit)
    override suspend fun fetchThreadReplies(
        roomUuid: String,
        rootUuid: String,
        fromToken: String?,
        limit: UInt,
    ): FfiTimelinePage = client.fetchThreadReplies(roomUuid, rootUuid, fromToken, limit)
    override fun getThreadDraft(roomUuid: String, threadRootUuid: String): String? =
        client.getThreadDraft(roomUuid, threadRootUuid)
    override fun saveThreadDraft(roomUuid: String, threadRootUuid: String, text: String): ULong =
        client.saveThreadDraft(roomUuid, threadRootUuid, text)
    override fun clearThreadDraft(roomUuid: String, threadRootUuid: String) =
        client.clearThreadDraft(roomUuid, threadRootUuid)

    override suspend fun sendTextMessage(
        roomUuid: String,
        plain: String,
        html: String?,
        replyToUuid: String?,
        threadRootUuid: String?,
        mentionUserIds: List<String>,
        mentionSpans: List<FfiMentionSpan>,
        mentionRoom: Boolean,
    ): FfiOutboxReceipt = client.sendTextMessage(
        roomUuid = roomUuid,
        plain = plain,
        html = html,
        replyToUuid = replyToUuid,
        threadRootUuid = threadRootUuid,
        mentionUserIds = mentionUserIds,
        mentionSpans = mentionSpans,
        mentionRoom = mentionRoom,
    )

    override suspend fun sendMediaFile(req: FfiSendMediaRequest): FfiOutboxReceipt = client.sendMediaFile(req)

    override suspend fun editMessage(
        roomUuid: String,
        targetUuid: String,
        plain: String,
        html: String?,
        mentionUserIds: List<String>,
        mentionSpans: List<FfiMentionSpan>,
        preservedLinks: List<FfiLinkSpan>,
        mentionRoom: Boolean,
    ): String = client.editMessage(
        roomUuid = roomUuid,
        targetUuid = targetUuid,
        plain = plain,
        html = html,
        mentionUserIds = mentionUserIds,
        mentionSpans = mentionSpans,
        preservedLinks = preservedLinks,
        mentionRoom = mentionRoom,
    )

    override suspend fun forwardMessage(
        sourceRoomUuid: String,
        messageUuid: String,
        targetRoomUuid: String,
    ): FfiOutboxReceipt = client.forwardMessage(sourceRoomUuid, messageUuid, targetRoomUuid)

    override suspend fun redactMessage(roomUuid: String, targetUuid: String, reason: String?): String =
        client.redactMessage(roomUuid, targetUuid, reason)
    override suspend fun toggleReaction(roomUuid: String, targetUuid: String, emojiKey: String): Boolean =
        client.toggleReaction(roomUuid, targetUuid, emojiKey)
    override suspend fun listMessageReactions(roomUuid: String, targetUuid: String): List<FfiReactionSender> =
        client.listMessageReactions(roomUuid, targetUuid)
    override fun listMessageReaders(roomUuid: String, messageUuid: String): List<FfiMessageReader> =
        client.listMessageReaders(roomUuid, messageUuid)
    override suspend fun fetchUrlPreview(url: String): FfiUrlPreview? = client.fetchUrlPreview(url)
    override fun cachedActorPresence(): List<FfiActorPresence> = client.cachedActorPresence()
    override suspend fun refreshActorPresence(actorUuid: String): FfiPresenceState? =
        client.refreshActorPresence(actorUuid)

    override suspend fun markRead(
        roomUuid: String,
        eventUuid: String,
        isPrivate: Boolean,
        threadRootUuid: String?,
    ) = client.markRead(roomUuid, eventUuid, isPrivate, threadRootUuid)
    override suspend fun markRoomAsRead(roomUuid: String): Boolean = client.markRoomAsRead(roomUuid)
    override suspend fun setRoomPinned(roomUuid: String, pinned: Boolean) = client.setRoomPinned(roomUuid, pinned)
    override suspend fun setRoomMuted(roomUuid: String, muted: Boolean) = client.setRoomMuted(roomUuid, muted)
    override suspend fun setRoomArchived(roomUuid: String, archived: Boolean) = client.setRoomArchived(roomUuid, archived)
    override suspend fun setRoomMarkedUnread(roomUuid: String, markedUnread: Boolean) =
        client.setRoomMarkedUnread(roomUuid, markedUnread)
    override suspend fun leaveRoom(roomUuid: String) = client.leaveRoom(roomUuid)
    override fun saveDraft(
        roomUuid: String,
        text: String,
        replyToUuid: String?,
        threadRootUuid: String?,
        editingUuid: String?,
    ): ULong = client.saveDraft(roomUuid, text, replyToUuid, threadRootUuid, editingUuid)

    override suspend fun searchMessages(
        term: String,
        roomUuids: List<String>?,
        limit: UInt,
        nextBatch: String?,
    ): FfiSearchResults = client.searchMessages(term, roomUuids, limit, nextBatch)
    override fun quickSwitcherSearch(query: String, limit: UInt): List<FfiQuickSwitcherItem> =
        client.quickSwitcherSearch(query, limit)
    override suspend fun searchUsers(term: String, limit: UInt): List<FfiUserDirectoryEntry> =
        client.searchUsers(term, limit)
    override suspend fun openOrCreateDirect(peerActorUuid: String): String =
        client.openOrCreateDirect(peerActorUuid)
    override suspend fun createGroup(
        name: String?,
        topic: String?,
        inviteeUuids: List<String>,
        avatarMxc: String?,
    ): String = client.createGroup(name, topic, inviteeUuids, avatarMxc)
    override suspend fun listMembers(roomUuid: String): List<FfiRoomMember> = client.listMembers(roomUuid)
    override fun roomSharedContentCounts(roomUuid: String): FfiSharedContentCounts =
        client.roomSharedContentCounts(roomUuid)
    override fun listRoomSharedContent(
        roomUuid: String,
        kind: FfiSharedContentKind,
        beforeTsMs: Long?,
        limit: UInt,
    ): List<FfiSharedContentItem> = client.listRoomSharedContent(roomUuid, kind, beforeTsMs, limit)

    override suspend fun listAlkemioNotifications(first: UInt, afterCursor: String?): FfiAlkemioNotificationsPage =
        client.listAlkemioNotifications(first, afterCursor)
    override suspend fun markAlkemioNotificationsRead(notificationUuids: List<String>): UInt =
        client.markAlkemioNotificationsRead(notificationUuids)
    override suspend fun markAlkemioNotificationsUnread(notificationUuids: List<String>): UInt =
        client.markAlkemioNotificationsUnread(notificationUuids)

    override suspend fun getMyProfile(): FfiActorProfile = client.getMyProfile()
    override suspend fun updateMyProfile(input: FfiUpdateActorProfileInput): FfiActorProfile =
        client.updateMyProfile(input)
    override suspend fun uploadMyAvatar(
        bytes: ByteArray,
        mimeType: String,
        filename: String,
        aspectRatio: Double?,
    ): FfiActorProfile = client.uploadMyAvatar(bytes, mimeType, filename, aspectRatio)
    override suspend fun removeMyAvatar(): FfiActorProfile = client.removeMyAvatar()
    override suspend fun getAccountPrivacySettings(): FfiAccountPrivacySettings =
        client.getAccountPrivacySettings()
    override suspend fun updateAccountPrivacySettings(settings: FfiAccountPrivacySettings): FfiAccountPrivacySettings =
        client.updateAccountPrivacySettings(settings)

    override suspend fun fetchMediaPath(mxcUri: String, thumbWidth: UInt?, thumbHeight: UInt?): String =
        client.fetchMediaPath(mxcUri, thumbWidth, thumbHeight)
    override suspend fun fetchMediaPathTracked(
        mxcUri: String,
        thumbWidth: UInt?,
        thumbHeight: UInt?,
        transferId: String,
        roomUuid: String?,
    ): String = client.fetchMediaPathTracked(mxcUri, thumbWidth, thumbHeight, transferId, roomUuid)
    override suspend fun cancelMediaTransfer(transferId: String): Boolean =
        client.cancelMediaTransfer(transferId)

    override suspend fun joinCall(roomUuid: String, callId: String): FfiLiveKitJoin =
        client.joinCall(roomUuid, callId)
    override suspend fun sendCallNotify(
        roomUuid: String,
        callId: String,
        joinToken: String,
        isVideo: Boolean,
    ): String = client.sendCallNotify(roomUuid, callId, joinToken, isVideo)
    override suspend fun declineCall(
        roomUuid: String,
        notificationEventUuid: String,
        callId: String?,
    ): String = client.declineCall(roomUuid, notificationEventUuid, callId)
    override suspend fun leaveCall(roomUuid: String) = client.leaveCall(roomUuid)
    override suspend fun leaveCallAttempt(roomUuid: String, joinToken: String) =
        client.leaveCallAttempt(roomUuid, joinToken)

    override suspend fun registerPushToken(
        transport: FfiPushTransport,
        deviceToken: String,
        userAgent: String?,
    ): String = client.registerPushToken(transport, deviceToken, userAgent)
    override suspend fun resetPushBadge() = client.resetPushBadge()

    override suspend fun subscribeDocumentEvents(listener: FfiDocumentEventListener): EventSubscriptionHandle {
        val sub: FfiSubscription = client.subscribeDocumentEvents(listener)
        return object : EventSubscriptionHandle {
            override fun cancel() {
                sub.cancel()
                sub.close()
            }
        }
    }
    override suspend fun documentInfo(id: String): FfiDocumentInfo? = client.documentInfo(id)
    override suspend fun resolveDocumentLink(url: String): FfiDocumentInfo? = client.resolveDocumentLink(url)
    override suspend fun renameDocument(id: String, title: String) = client.renameDocument(id, title)
    override suspend fun deleteDocument(id: String) = client.deleteDocument(id)
    override suspend fun openMemo(
        id: String,
        intent: DocumentIntent,
        identity: CollabIdentity,
    ): MemoSessionGateway = RealMemoSessionGateway(client.openMemo(id, intent, identity))
    override suspend fun openWhiteboard(
        id: String,
        intent: DocumentIntent,
        identity: CollabIdentity,
    ): BoardSessionGateway = RealBoardSessionGateway(client.openWhiteboardWithIdentity(id, intent, identity))

    override fun cachedSpaces(): List<FfiSpaceSummary> = client.cachedSpaces()
    override suspend fun listMySpaces(): List<FfiSpaceSummary> = client.listMySpaces()
    override suspend fun getSpaceDetail(spaceUuid: String): FfiSpaceDetail? = client.getSpaceDetail(spaceUuid)
    override suspend fun listSpacePosts(
        spaceUuid: String,
        stageUuid: String?,
        kinds: List<String>?,
        order: FfiPostOrder,
        first: UInt,
        after: String?,
    ): FfiPostPage = client.listSpacePosts(spaceUuid, stageUuid, kinds, order, first, after)
    override suspend fun getPostDetail(postUuid: String): FfiPostItem? = client.getPostDetail(postUuid)
    override suspend fun listPostResponses(
        postUuid: String,
        mineOnly: Boolean,
        order: FfiPostOrder,
        first: UInt,
        after: String?,
    ): FfiPostPage = client.listPostResponses(postUuid, mineOnly, order, first, after)
    override suspend fun listSpaceMembers(
        spaceUuid: String,
        terms: String?,
        first: UInt,
        after: String?,
    ): FfiSpaceMemberPage = client.listSpaceMembers(spaceUuid, terms, first, after)
    override suspend fun listSpaceActivity(
        spaceUuid: String?,
        mineOnly: Boolean,
        first: UInt,
        after: String?,
    ): FfiSpaceActivityPage = client.listSpaceActivity(spaceUuid, mineOnly, first, after)
    override suspend fun listContinueWorking(limit: UInt): List<FfiContinueWorkingItem> =
        client.listContinueWorking(limit)
    override fun recordRecentWorkItem(item: FfiContinueWorkingItem) = client.recordRecentWorkItem(item)
    override fun pinSpace(spaceUuid: String, pinned: Boolean) = client.pinSpace(spaceUuid, pinned)
    override fun getSpaceLensState(spaceUuid: String): FfiSpaceLensState? = client.getSpaceLensState(spaceUuid)
    override fun setSpaceLensState(state: FfiSpaceLensState) = client.setSpaceLensState(state)
    override suspend fun joinSpace(spaceUuid: String) = client.joinSpace(spaceUuid)
    override suspend fun respondToMembershipRequest(requestUuid: String, event: String) =
        client.respondToMembershipRequest(requestUuid, event)
    override suspend fun votePoll(postUuid: String, optionUuids: List<String>): FfiPostItem =
        client.votePoll(postUuid, optionUuids)
    override suspend fun openWopiDocument(documentUuid: String): FfiWopiDocumentSession =
        client.openWopiDocument(documentUuid)
    override suspend fun acquireRoomInterest(roomUuid: String, kind: FfiRoomKind): ULong =
        client.acquireRoomInterest(roomUuid, kind)
    override suspend fun releaseRoomInterest(leaseId: ULong) = client.releaseRoomInterest(leaseId)
    override suspend fun setRoomInterestSlot(slot: String, roomUuid: String?, kind: FfiRoomKind) =
        client.setRoomInterestSlot(slot, roomUuid, kind)
    override suspend fun clearAllRoomInterestSlots() = client.clearAllRoomInterestSlots()
    override suspend fun resolveAlkemioLink(url: String): FfiAlkemioLinkTarget = client.resolveAlkemioLink(url)
    override suspend fun resolveDocumentTarget(documentUuid: String): FfiResolvedDocumentTarget? =
        client.resolveDocumentTarget(documentUuid)
    override suspend fun fetchDocumentPdf(documentUuid: String): FfiCachedPdfDocument =
        client.fetchDocumentPdf(documentUuid)
    override suspend fun reloadDocumentPdf(documentUuid: String): FfiCachedPdfDocument =
        client.reloadDocumentPdf(documentUuid)
    override suspend fun evictSpaceLocalState(spaceUuid: String, spaceRoomUuids: List<String>) =
        client.evictSpaceLocalState(spaceUuid, spaceRoomUuids)
    override suspend fun fetchRoomMessageContext(
        roomUuid: String,
        eventUuid: String,
        limit: UInt,
    ): FfiRoomMessageContextPage = client.fetchRoomMessageContext(roomUuid, eventUuid, limit)

    override fun savePostDraft(draft: FfiSpacePostDraft): FfiSpacePostDraft = client.savePostDraft(draft)
    override fun listPostDrafts(spaceUuid: String?): List<FfiSpacePostDraft> = client.listPostDrafts(spaceUuid)
    override fun deletePostDraft(draftUuid: String): Boolean = client.deletePostDraft(draftUuid)
    override suspend fun publishPostDraft(draftUuid: String): FfiCreatedPostResult = client.publishPostDraft(draftUuid)
    override suspend fun createStandaloneDocument(
        req: FfiCreateStandaloneDocumentRequest,
    ): FfiSpaceDocumentSummary = client.createStandaloneDocument(req)
    override suspend fun updatePost(req: FfiUpdatePostRequest): FfiPostItem = client.updatePost(req)
    override suspend fun deletePost(postUuid: String): String = client.deletePost(postUuid)
    override suspend fun setPostStatus(postUuid: String, event: String, notify: Boolean?): FfiPostItem =
        client.setPostStatus(postUuid, event, notify)
    override suspend fun reactToPost(postUuid: String, emoji: String?): FfiPostReactionSummary =
        client.reactToPost(postUuid, emoji)
    override suspend fun searchAlkemio(query: FfiAlkemioSearchQuery): List<FfiAlkemioSearchBucket> =
        client.searchAlkemio(query)
    override suspend fun applyToSpace(
        spaceUuid: String,
        answers: List<FfiSpaceApplicationAnswer>,
    ): FfiSpaceApplicationResult = client.applyToSpace(spaceUuid, answers)
    override fun markActivityItemOpened(notificationUuid: String, opened: Boolean) =
        client.markActivityItemOpened(notificationUuid, opened)
    override fun listOpenedActivityItemIds(): List<String> = client.listOpenedActivityItemIds()
    override suspend fun subscribeSpaceLiveEvents(listener: FfiSpaceLiveEventListener): EventSubscriptionHandle {
        val sub: FfiSubscription = client.subscribeSpaceLiveEvents(listener)
        return object : EventSubscriptionHandle {
            override fun cancel() {
                sub.cancel()
                sub.close()
            }
        }
    }
    override suspend fun getPlatformForum(): FfiForumView? = client.getPlatformForum()
    override suspend fun setRoomWatched(
        roomUuid: String,
        spaceUuid: String,
        kind: FfiRoomKind,
        title: String,
        watched: Boolean,
    ) = client.setRoomWatched(roomUuid, spaceUuid, kind, title, watched)
    override fun isRoomWatched(roomUuid: String): Boolean = client.isRoomWatched(roomUuid)
    override fun listWatchedSpaceRooms(spaceUuid: String?): List<FfiWatchedSpaceRoom> =
        client.listWatchedSpaceRooms(spaceUuid)
    override suspend fun setLiveContext(context: FfiSpaceLiveContext) = client.setLiveContext(context)

    override fun close() = client.close()

    companion object {
        val DefaultFactory: AlkemioClientFactory = { config, secureStore ->
            RealAlkemioClientGateway(AlkemioClient(config, secureStore))
        }
    }
}
