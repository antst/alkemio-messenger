package io.alkem.messenger.core

import uniffi.alkemio_ffi.AlkemioClient
import uniffi.alkemio_ffi.FfiActorProfile
import uniffi.alkemio_ffi.FfiAlkemioNotificationsPage
import uniffi.alkemio_ffi.FfiAppPreferences
import uniffi.alkemio_ffi.FfiBadgeSummary
import uniffi.alkemio_ffi.FfiChatFilter
import uniffi.alkemio_ffi.FfiChatFolderSummary
import uniffi.alkemio_ffi.FfiEngineConfig
import uniffi.alkemio_ffi.FfiEventListener
import uniffi.alkemio_ffi.FfiLoginRequest
import uniffi.alkemio_ffi.FfiMentionSpan
import uniffi.alkemio_ffi.FfiMessageReader
import uniffi.alkemio_ffi.FfiOutboxReceipt
import uniffi.alkemio_ffi.FfiRoomSummary
import uniffi.alkemio_ffi.FfiSecureStore
import uniffi.alkemio_ffi.FfiSubscription
import uniffi.alkemio_ffi.FfiTimelineItem
import uniffi.alkemio_ffi.FfiTimelinePage

interface EventSubscriptionHandle {
    fun cancel()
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
    suspend fun reorderChatFolders(orderedFolderIds: List<String>)
    suspend fun markFolderRead(folderId: String): UInt

    fun cachedTimeline(roomUuid: String, beforeTsMs: Long?, limit: UInt): List<FfiTimelineItem>
    suspend fun fetchRoomHistory(roomUuid: String, fromToken: String?, limit: UInt): FfiTimelinePage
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
    suspend fun redactMessage(roomUuid: String, targetUuid: String, reason: String? = null): String
    suspend fun toggleReaction(roomUuid: String, targetUuid: String, emojiKey: String): Boolean
    fun listMessageReaders(roomUuid: String, messageUuid: String): List<FfiMessageReader>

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
    fun saveDraft(
        roomUuid: String,
        text: String,
        replyToUuid: String? = null,
        threadRootUuid: String? = null,
        editingUuid: String? = null,
    ): ULong

    suspend fun listAlkemioNotifications(
        first: UInt,
        afterCursor: String?,
    ): FfiAlkemioNotificationsPage
    suspend fun markAlkemioNotificationsRead(notificationUuids: List<String>): UInt

    suspend fun getMyProfile(): FfiActorProfile
    suspend fun fetchMediaPath(mxcUri: String, thumbWidth: UInt?, thumbHeight: UInt?): String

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

    override fun cachedConversations(
        filter: FfiChatFilter,
        includeArchived: Boolean,
    ): List<FfiRoomSummary> = client.cachedConversations(filter, includeArchived)

    override fun badgeSummary(): FfiBadgeSummary = client.badgeSummary()

    override fun effectiveBadgeCount(): UInt = client.effectiveBadgeCount()

    override fun appPreferences(): FfiAppPreferences = client.appPreferences()

    override suspend fun updateAppPreferences(preferences: FfiAppPreferences): FfiAppPreferences =
        client.updateAppPreferences(preferences)

    override fun topReactionEmojis(limit: UInt): List<String> = client.topReactionEmojis(limit)

    override fun listChatFolders(): List<FfiChatFolderSummary> = client.listChatFolders()

    override suspend fun reorderChatFolders(orderedFolderIds: List<String>) =
        client.reorderChatFolders(orderedFolderIds)

    override suspend fun markFolderRead(folderId: String): UInt = client.markFolderRead(folderId)

    override fun cachedTimeline(
        roomUuid: String,
        beforeTsMs: Long?,
        limit: UInt,
    ): List<FfiTimelineItem> = client.cachedTimeline(roomUuid, beforeTsMs, limit)

    override suspend fun fetchRoomHistory(
        roomUuid: String,
        fromToken: String?,
        limit: UInt,
    ): FfiTimelinePage = client.fetchRoomHistory(roomUuid, fromToken, limit)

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

    override suspend fun redactMessage(
        roomUuid: String,
        targetUuid: String,
        reason: String?,
    ): String = client.redactMessage(roomUuid, targetUuid, reason)

    override suspend fun toggleReaction(
        roomUuid: String,
        targetUuid: String,
        emojiKey: String,
    ): Boolean = client.toggleReaction(roomUuid, targetUuid, emojiKey)

    override fun listMessageReaders(roomUuid: String, messageUuid: String): List<FfiMessageReader> =
        client.listMessageReaders(roomUuid, messageUuid)

    override suspend fun markRead(
        roomUuid: String,
        eventUuid: String,
        isPrivate: Boolean,
        threadRootUuid: String?,
    ) = client.markRead(roomUuid, eventUuid, isPrivate, threadRootUuid)

    override suspend fun markRoomAsRead(roomUuid: String): Boolean = client.markRoomAsRead(roomUuid)

    override suspend fun setRoomPinned(roomUuid: String, pinned: Boolean) =
        client.setRoomPinned(roomUuid, pinned)

    override suspend fun setRoomMuted(roomUuid: String, muted: Boolean) =
        client.setRoomMuted(roomUuid, muted)

    override suspend fun setRoomArchived(roomUuid: String, archived: Boolean) =
        client.setRoomArchived(roomUuid, archived)

    override suspend fun setRoomMarkedUnread(roomUuid: String, markedUnread: Boolean) =
        client.setRoomMarkedUnread(roomUuid, markedUnread)

    override fun saveDraft(
        roomUuid: String,
        text: String,
        replyToUuid: String?,
        threadRootUuid: String?,
        editingUuid: String?,
    ): ULong = client.saveDraft(roomUuid, text, replyToUuid, threadRootUuid, editingUuid)

    override suspend fun listAlkemioNotifications(
        first: UInt,
        afterCursor: String?,
    ): FfiAlkemioNotificationsPage = client.listAlkemioNotifications(first, afterCursor)

    override suspend fun markAlkemioNotificationsRead(notificationUuids: List<String>): UInt =
        client.markAlkemioNotificationsRead(notificationUuids)

    override suspend fun getMyProfile(): FfiActorProfile = client.getMyProfile()

    override suspend fun fetchMediaPath(
        mxcUri: String,
        thumbWidth: UInt?,
        thumbHeight: UInt?,
    ): String = client.fetchMediaPath(mxcUri, thumbWidth, thumbHeight)

    override fun close() = client.close()

    companion object {
        val DefaultFactory: AlkemioClientFactory = { config, secureStore ->
            RealAlkemioClientGateway(AlkemioClient(config, secureStore))
        }
    }
}
