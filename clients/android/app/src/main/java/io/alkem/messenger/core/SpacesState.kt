package io.alkem.messenger.core

import io.alkem.messenger.design.ClarityStrings
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiActivityBriefingGroup
import uniffi.alkemio_ffi.FfiActivityBriefingSection
import uniffi.alkemio_ffi.FfiActivityBriefingSummary
import uniffi.alkemio_ffi.FfiActivityFeedTapAction
import uniffi.alkemio_ffi.FfiActivityFeedTapInput
import uniffi.alkemio_ffi.FfiActivityGroupReasonKind
import uniffi.alkemio_ffi.FfiActivityOpenTargetAction
import uniffi.alkemio_ffi.FfiActivityOpenTargetInput
import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiAlkemioSearchBucket
import uniffi.alkemio_ffi.FfiCachedPdfDocument
import uniffi.alkemio_ffi.FfiDockedMemoLayoutMode
import uniffi.alkemio_ffi.FfiNotificationDocumentTarget
import uniffi.alkemio_ffi.FfiPollChoiceHintKind
import uniffi.alkemio_ffi.FfiPollContentView
import uniffi.alkemio_ffi.FfiPollResultsVisibility
import uniffi.alkemio_ffi.FfiPollSelectionEvaluation
import uniffi.alkemio_ffi.FfiPollStatus
import uniffi.alkemio_ffi.FfiPostContentKind
import uniffi.alkemio_ffi.FfiPostDraftKind
import uniffi.alkemio_ffi.FfiPostDraftPublishState
import uniffi.alkemio_ffi.FfiPostItem
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiSpaceApplicationForm
import uniffi.alkemio_ffi.FfiTimelineItem
import uniffi.alkemio_ffi.FfiWopiDocumentSession
import uniffi.alkemio_ffi.FfiWopiNavigationDecision
import java.net.URI

enum class TabletPrimarySection {
    Chats,
    Spaces,
    Activity,
}

enum class SpaceScope {
    ALL,
    NEEDS_YOU,
    POSTS,
    DOCS,
    UPDATES,
}

enum class AlkemioSearchScope {
    SPACE,
    STAGE,
    ALL,
}

enum class PostComposerMode {
    CREATE_POST,
    ADD_RESPONSE,
    CREATE_FORUM_DISCUSSION,
    CREATE_STANDALONE_DOC,
    EDIT_POST,
}

/**
 * Unified composer state for creating posts, responses, forum discussions, standalone documents,
 * or editing existing posts (`WP-M7-2b`). Editing is locked while [publishState] is `PUBLISHING`.
 */
data class PostComposerState(
    val mode: PostComposerMode,
    val draftId: String = "",
    val spaceId: String,
    val parentId: String,
    val parentIsPost: Boolean = false,
    val parentTitle: String? = null,
    val stageId: String? = null,
    val kind: FfiPostDraftKind = FfiPostDraftKind.TEXT,
    val title: String = "",
    val tagline: String = "",
    val description: String = "",
    val linkUrl: String = "",
    val initialMarkdown: String = "",
    val tags: List<String> = emptyList(),
    val commentsEnabled: Boolean = true,
    val publishImmediately: Boolean = true,
    val notifyMembers: Boolean = true,
    val publishState: FfiPostDraftPublishState = FfiPostDraftPublishState.DRAFT,
    val lastError: String? = null,
    val draftSavedNotice: Boolean = false,
    val editingPostId: String? = null,
    val originalTagline: String = "",
    val originalDescription: String = "",
) {
    val isPublishing: Boolean get() = publishState == FfiPostDraftPublishState.PUBLISHING
    val supportsDraftAutosave: Boolean
        get() = mode == PostComposerMode.CREATE_POST ||
            mode == PostComposerMode.ADD_RESPONSE ||
            mode == PostComposerMode.CREATE_FORUM_DISCUSSION
}

/**
 * Native Space Membership Application form state (`WP-M7-2b`).
 * [answersByQuestion] MUST be keyed by the verbatim `question` string from `applicationForm`
 * (never trimmed!).
 */
data class SpaceApplicationDialogState(
    val spaceId: String,
    val spaceTitle: String,
    val form: FfiSpaceApplicationForm,
    val answersByQuestion: Map<String, String> = emptyMap(),
    val isSubmitting: Boolean = false,
    val errorMessage: String? = null,
)

/**
 * Native Scoped Search state (`searchAlkemio`, `WP-M7-2b`).
 */
data class AlkemioSearchState(
    val visible: Boolean = false,
    val queryText: String = "",
    val scope: AlkemioSearchScope = AlkemioSearchScope.SPACE,
    val selectedCategory: String? = null,
    val submittedTerms: List<String> = emptyList(),
    val submittedScopeId: String? = null,
    val submittedStageId: String? = null,
    val submittedCategories: List<String> = emptyList(),
    val buckets: List<FfiAlkemioSearchBucket> = emptyList(),
    val isLoading: Boolean = false,
    val isLoadingMore: Boolean = false,
    val errorMessage: String? = null,
    val hasSearched: Boolean = false,
) {
    val hasNextPage: Boolean
        get() = buckets.any { !it.cursor.isNullOrBlank() }
}

data class SpaceReturnTarget(
    val title: String,
    val spaceId: String? = null,
    val postId: String? = null,
)

/**
 * Unified document target accepted by `AlkemioStore.openDocument(...)` from Activity,
 * Spaces, Continue Working, Chats, Threads, Comments, Links, and Push.
 */
data class UnifiedDocumentTarget(
    val id: String,
    val kind: DocumentKind,
    val title: String,
    val url: String? = null,
    val discussionRoomId: String? = null,
    val returnTitle: String? = null,
)

data class ActiveDiscussionState(
    val slot: String = ROOM_INTEREST_SLOT_MAIN,
    val roomId: String,
    val kind: FfiRoomKind,
    val title: String,
    val isConnecting: Boolean = false,
    val timeline: List<FfiTimelineItem> = emptyList(),
    val highlightedMessageId: String? = null,
    val contextStartToken: String? = null,
    val contextEndToken: String? = null,
    val composerText: String = "",
    val quotedExcerpt: String? = null,
    val isSending: Boolean = false,
    val canSend: Boolean = true,
    val canReact: Boolean = true,
    val errorMessage: String? = null,
    val ownerTag: String = "post",
)

const val ROOM_INTEREST_SLOT_MAIN: String = "main"
fun wopiRoomInterestSlot(docId: String): String = "wopi:$docId"
fun pdfRoomInterestSlot(docId: String): String = "pdf:$docId"

internal const val MEMO_HOLDER_PHONE_OVERLAY: String = "overlay"
internal const val MEMO_HOLDER_SPACE_DOCK: String = "dock"

/**
 * Thin Kotlin bridge delegating shared business logic to Rust `alkemio-ffi` on device,
 * with exact pure-Kotlin fallbacks ONLY when headless JVM unit tests run without `libalkemio_ffi.so`.
 */
object RustSpacesContractHelpers {
    @Volatile
    private var nativeUnavailable: Boolean = false

    fun classifyActivityBriefingSection(
        item: FfiAlkemioNotificationItem,
        answeredRequestIds: List<String>,
        votedPollPostIds: List<String>,
        completedQueueItemIds: List<String>,
    ): FfiActivityBriefingSection {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.classifyActivityBriefingSection(
                    item = item,
                    answeredRequestIds = answeredRequestIds,
                    votedPollPostIds = votedPollPostIds,
                    completedQueueItemIds = completedQueueItemIds,
                )
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        val completed = item.id in completedQueueItemIds
        val reqAnswered = item.invitationAction?.requestId?.let { it in answeredRequestIds } == true
        val pollVoted = item.targetPostId?.let { it in votedPollPostIds } == true &&
            item.kind.contains("poll", ignoreCase = true)
        if (completed || reqAnswered || pollVoted) {
            return if (item.isRead) FfiActivityBriefingSection.EARLIER else FfiActivityBriefingSection.MOVED
        }
        val base = item.briefingSection
        return when {
            base == FfiActivityBriefingSection.NEEDS_YOU && item.isRead -> FfiActivityBriefingSection.STILL_OPEN
            base == FfiActivityBriefingSection.STILL_OPEN && !item.isRead -> FfiActivityBriefingSection.NEEDS_YOU
            base == FfiActivityBriefingSection.MOVED && item.isRead -> FfiActivityBriefingSection.EARLIER
            base == FfiActivityBriefingSection.EARLIER && !item.isRead -> FfiActivityBriefingSection.MOVED
            else -> base
        }
    }

    fun groupActivityBriefingItems(
        items: List<FfiAlkemioNotificationItem>,
        answeredRequestIds: List<String>,
        votedPollPostIds: List<String>,
        completedQueueItemIds: List<String>,
    ): List<FfiActivityBriefingGroup> {
        if (!nativeUnavailable) {
            try {
                val nativeGroups = uniffi.alkemio_ffi.groupActivityBriefingItems(
                    items = items,
                    answeredRequestIds = answeredRequestIds,
                    votedPollPostIds = votedPollPostIds,
                    completedQueueItemIds = completedQueueItemIds,
                )
                // Guard against synthetic non-UUID item IDs that Rust parses to Uuid::nil():
                // only accept native grouping when every input item ID round-trips cleanly.
                val expectedIds = items.map { it.id }.toSet()
                val returnedIds = nativeGroups.flatMap { it.itemIds }
                if (returnedIds.size == items.size && returnedIds.toSet() == expectedIds) {
                    return nativeGroups
                }
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        return groupActivityBriefingItemsKotlinFallback(
            items = items,
            answeredRequestIds = answeredRequestIds,
            votedPollPostIds = votedPollPostIds,
            completedQueueItemIds = completedQueueItemIds,
        )
    }

    fun summarizeActivityBriefing(
        items: List<FfiAlkemioNotificationItem>,
        answeredRequestIds: List<String>,
        votedPollPostIds: List<String>,
        completedQueueItemIds: List<String>,
    ): FfiActivityBriefingSummary {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.summarizeActivityBriefing(
                    items = items,
                    answeredRequestIds = answeredRequestIds,
                    votedPollPostIds = votedPollPostIds,
                    completedQueueItemIds = completedQueueItemIds,
                )
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        var needsYouCount = 0u
        var movedCount = 0u
        var stillOpenCount = 0u
        var earlierCount = 0u
        val activeSpaces = mutableSetOf<String>()
        for (item in items) {
            when (
                classifyActivityBriefingSection(
                    item = item,
                    answeredRequestIds = answeredRequestIds,
                    votedPollPostIds = votedPollPostIds,
                    completedQueueItemIds = completedQueueItemIds,
                )
            ) {
                FfiActivityBriefingSection.NEEDS_YOU -> {
                    needsYouCount += 1u
                    item.targetSpaceId?.trim()?.takeIf { it.isNotEmpty() }?.let { activeSpaces.add(it) }
                }
                FfiActivityBriefingSection.MOVED -> {
                    movedCount += 1u
                    item.targetSpaceId?.trim()?.takeIf { it.isNotEmpty() }?.let { activeSpaces.add(it) }
                }
                FfiActivityBriefingSection.STILL_OPEN -> stillOpenCount += 1u
                FfiActivityBriefingSection.EARLIER -> earlierCount += 1u
            }
        }
        return FfiActivityBriefingSummary(
            needsYouBadgeCount = needsYouCount,
            movedCount = movedCount,
            stillOpenCount = stillOpenCount,
            earlierCount = earlierCount,
            distinctSpaceCount = activeSpaces.size.toUInt(),
            stillOpenExpandedByDefault = needsYouCount == 0u && movedCount == 0u && stillOpenCount > 0u,
        )
    }

    fun shouldShowPollResults(
        hasVoted: Boolean,
        resultsVisibility: FfiPollResultsVisibility,
        hasOptionCounts: Boolean,
    ): Boolean {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.shouldShowPollResults(
                    hasVoted = hasVoted,
                    resultsVisibility = resultsVisibility,
                    hasOptionCounts = hasOptionCounts,
                )
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        return hasOptionCounts && (resultsVisibility == FfiPollResultsVisibility.VISIBLE || hasVoted)
    }

    fun shouldShowPollTotal(
        hasVoted: Boolean,
        resultsVisibility: FfiPollResultsVisibility,
        hasTotal: Boolean,
    ): Boolean {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.shouldShowPollTotal(
                    hasVoted = hasVoted,
                    resultsVisibility = resultsVisibility,
                    hasTotal = hasTotal,
                )
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        return hasTotal && (resultsVisibility != FfiPollResultsVisibility.HIDDEN || hasVoted)
    }

    fun resolveDockedMemoLayout(windowWidthLogical: UInt): FfiDockedMemoLayoutMode {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.resolveDockedMemoLayout(windowWidthLogical)
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        return when {
            windowWidthLogical >= 1640u -> FfiDockedMemoLayoutMode.FULL_WORKBENCH
            windowWidthLogical >= 1340u -> FfiDockedMemoLayoutMode.AUTO_HIDE_SIDEBAR
            windowWidthLogical >= 1000u -> FfiDockedMemoLayoutMode.REFERENCE_STRIP_SIDE_DISCUSSION
            else -> FfiDockedMemoLayoutMode.REFERENCE_STRIP_OVERLAY_DRAWER
        }
    }

    fun isPersonalMentionNotification(kind: String): Boolean {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.isPersonalMentionNotification(kind)
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        val k = kind.trim().lowercase(java.util.Locale.ROOT)
        return k.contains("mention") &&
            !k.contains("organization") &&
            !k.contains("org_") &&
            !k.contains("adminmentioned")
    }

    fun postNeedsUserAttention(hasOpenUnvotedPoll: Boolean, canVote: Boolean): Boolean {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.postNeedsUserAttention(
                    hasOpenUnvotedPoll = hasOpenUnvotedPoll,
                    canVote = canVote,
                )
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        return hasOpenUnvotedPoll && canVote
    }

    fun resolveActivityFeedTap(input: FfiActivityFeedTapInput): FfiActivityFeedTapAction {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.resolveActivityFeedTap(input)
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        return resolveActivityFeedTapKotlinFallback(input)
    }

    internal fun resolveActivityFeedTapKotlinFallback(
        input: FfiActivityFeedTapInput,
    ): FfiActivityFeedTapAction {
        if (input.forceBrowser) {
            return if (input.hasHttpUrl) {
                FfiActivityFeedTapAction.OPEN_BROWSER
            } else {
                FfiActivityFeedTapAction.SELECT_OR_PUSH_DETAIL
            }
        }
        if (input.isCompactPhone) {
            if (input.hasNativeDocumentTarget) {
                return FfiActivityFeedTapAction.OPEN_DOCUMENT
            }
            if (input.hasMatchedChatRoom) {
                return FfiActivityFeedTapAction.OPEN_CHAT_ROOM
            }
        }
        return FfiActivityFeedTapAction.SELECT_OR_PUSH_DETAIL
    }

    fun resolveActivityOpenTarget(input: FfiActivityOpenTargetInput): FfiActivityOpenTargetAction {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.resolveActivityOpenTarget(input)
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        return resolveActivityOpenTargetKotlinFallback(input)
    }

    internal fun resolveActivityOpenTargetKotlinFallback(
        input: FfiActivityOpenTargetInput,
    ): FfiActivityOpenTargetAction {
        if (input.forceBrowser) {
            return if (input.hasHttpUrl) {
                FfiActivityOpenTargetAction.OPEN_BROWSER
            } else {
                FfiActivityOpenTargetAction.NONE
            }
        }
        if (input.hasNativeDocumentTarget) {
            return FfiActivityOpenTargetAction.OPEN_DOCUMENT
        }
        if (input.hasMatchedChatRoom) {
            return FfiActivityOpenTargetAction.OPEN_CHAT_ROOM
        }
        if (input.hasCommentDeepLink &&
            (input.experimentalSpacesEnabled || input.supportsStandaloneCommentSheet)
        ) {
            return FfiActivityOpenTargetAction.OPEN_COMMENT_DEEP_LINK
        }
        if (input.hasSpaceTarget && input.experimentalSpacesEnabled) {
            return FfiActivityOpenTargetAction.OPEN_SPACE
        }
        if (input.hasHttpUrl) {
            return FfiActivityOpenTargetAction.OPEN_BROWSER
        }
        return FfiActivityOpenTargetAction.NONE
    }

    internal fun groupActivityBriefingItemsKotlinFallback(
        items: List<FfiAlkemioNotificationItem>,
        answeredRequestIds: List<String>,
        votedPollPostIds: List<String>,
        completedQueueItemIds: List<String>,
    ): List<FfiActivityBriefingGroup> {
        class GroupMeta(
            var group: FfiActivityBriefingGroup,
            var newestMentionTs: Long?,
            var bestReasonPrio: Int,
            var bestReasonTs: Long,
            var hasResponseComment: Boolean,
        )

        val groups = mutableListOf<GroupMeta>()
        val indexByKey = mutableMapOf<Pair<FfiActivityBriefingSection, String>, Int>()
        for (item in items) {
            val section = classifyActivityBriefingSection(
                item = item,
                answeredRequestIds = answeredRequestIds,
                votedPollPostIds = votedPollPostIds,
                completedQueueItemIds = completedQueueItemIds,
            )
            val prio = itemReasonPriority(item)
            val isMention = prio == 3
            val kindLc = item.kind.trim().lowercase(java.util.Locale.ROOT)
            val isResponseComment = kindLc.contains("contribution") || kindLc.contains("response")
            val itemReasonKind = when (prio) {
                3 -> FfiActivityGroupReasonKind.MENTION
                2 -> FfiActivityGroupReasonKind.REPLY
                else -> FfiActivityGroupReasonKind.LATEST_UPDATE
            }
            val spaceId = item.targetSpaceId?.trim()?.takeIf { it.isNotEmpty() }
            val spaceName = item.targetSpaceName?.trim()?.takeIf { it.isNotEmpty() }
            val actor = item.actorName?.trim()?.takeIf { it.isNotEmpty() }
            val excerpt = item.body.trim().takeIf { it.isNotEmpty() }
            val postId = item.targetPostId?.trim()?.takeIf { it.isNotEmpty() }
            if (isGroupableReplyNotification(item) && postId != null) {
                val key = section to postId
                val existingIdx = indexByKey[key]
                if (existingIdx != null) {
                    val meta = groups[existingIdx]
                    val g = meta.group
                    val nextItemIds = g.itemIds + item.id
                    val nextActors = g.actorNames.toMutableList()
                    if (actor != null && nextActors.none { eqIgnoreAsciiCase(it, actor) }) {
                        nextActors.add(actor)
                    }
                    var nextPrimaryId = g.primaryItemId
                    var nextLatestTs = g.latestCreatedAtMs
                    if (item.createdAtMs > nextLatestTs) {
                        nextLatestTs = item.createdAtMs
                        if (meta.newestMentionTs == null) {
                            nextPrimaryId = item.id
                        }
                    }
                    if (isMention && (meta.newestMentionTs == null || item.createdAtMs > meta.newestMentionTs!!)) {
                        meta.newestMentionTs = item.createdAtMs
                        nextPrimaryId = item.id
                    }
                    meta.hasResponseComment = meta.hasResponseComment || isResponseComment
                    var nextReasonKind = g.reasonKind
                    var nextReasonActor = g.reasonActor
                    var nextReasonExcerpt = g.reasonExcerpt
                    if (prio > meta.bestReasonPrio || (prio == meta.bestReasonPrio && item.createdAtMs > meta.bestReasonTs)) {
                        meta.bestReasonPrio = prio
                        meta.bestReasonTs = item.createdAtMs
                        nextReasonKind = itemReasonKind
                        nextReasonActor = actor
                        nextReasonExcerpt = excerpt
                    }
                    meta.group = g.copy(
                        primaryItemId = nextPrimaryId,
                        itemIds = nextItemIds,
                        targetSpaceId = g.targetSpaceId ?: spaceId,
                        targetSpaceName = g.targetSpaceName ?: spaceName,
                        actorNames = nextActors,
                        reasonKind = nextReasonKind,
                        reasonActor = nextReasonActor,
                        reasonExcerpt = nextReasonExcerpt,
                        totalCount = g.totalCount + 1u,
                        unreadCount = g.unreadCount + if (!item.isRead) 1u else 0u,
                        latestCreatedAtMs = nextLatestTs,
                        isGrouped = nextItemIds.size > 1,
                    )
                    continue
                }
                val actors = listOfNotNull(actor)
                val targetTitle = item.documentTarget?.title?.takeIf { it.trim().isNotEmpty() }
                    ?: item.title.takeIf { it.trim().isNotEmpty() }
                indexByKey[key] = groups.size
                groups.add(
                    GroupMeta(
                        group = FfiActivityBriefingGroup(
                            groupId = "${rustSectionGroupPrefix(section)}:$postId",
                            section = section,
                            primaryItemId = item.id,
                            itemIds = listOf(item.id),
                            targetPostId = postId,
                            targetTitle = targetTitle,
                            actorNames = actors,
                            totalCount = 1u,
                            unreadCount = if (!item.isRead) 1u else 0u,
                            latestCreatedAtMs = item.createdAtMs,
                            isGrouped = false,
                            targetSpaceId = spaceId,
                            targetSpaceName = spaceName,
                            reasonKind = itemReasonKind,
                            reasonActor = actor,
                            reasonExcerpt = excerpt,
                        ),
                        newestMentionTs = if (isMention) item.createdAtMs else null,
                        bestReasonPrio = prio,
                        bestReasonTs = item.createdAtMs,
                        hasResponseComment = isResponseComment,
                    ),
                )
                continue
            }
            val actors = listOfNotNull(actor)
            groups.add(
                GroupMeta(
                    group = FfiActivityBriefingGroup(
                        groupId = item.id,
                        section = section,
                        primaryItemId = item.id,
                        itemIds = listOf(item.id),
                        targetPostId = postId,
                        targetTitle = item.title.takeIf { it.trim().isNotEmpty() },
                        actorNames = actors,
                        totalCount = 1u,
                        unreadCount = if (!item.isRead) 1u else 0u,
                        latestCreatedAtMs = item.createdAtMs,
                        isGrouped = false,
                        targetSpaceId = spaceId,
                        targetSpaceName = spaceName,
                        reasonKind = itemReasonKind,
                        reasonActor = actor,
                        reasonExcerpt = excerpt,
                    ),
                    newestMentionTs = if (isMention) item.createdAtMs else null,
                    bestReasonPrio = prio,
                    bestReasonTs = item.createdAtMs,
                    hasResponseComment = isResponseComment,
                ),
            )
        }
        return groups.map { meta ->
            if (meta.bestReasonPrio < 2 && meta.group.totalCount > 1u && meta.hasResponseComment) {
                meta.group.copy(reasonKind = FfiActivityGroupReasonKind.COMMENTS_ON_RESPONSE)
            } else {
                meta.group
            }
        }
    }

    private fun itemReasonPriority(item: FfiAlkemioNotificationItem): Int {
        val kindLc = item.kind.trim().lowercase(java.util.Locale.ROOT)
        return when {
            kindLc.contains("mention") &&
                !kindLc.contains("organization") &&
                !kindLc.contains("adminmentioned") -> 3
            kindLc.contains("reply") -> 2
            else -> 1
        }
    }

    private fun rustSectionGroupPrefix(section: FfiActivityBriefingSection): String = when (section) {
        FfiActivityBriefingSection.NEEDS_YOU -> "needsyou"
        FfiActivityBriefingSection.MOVED -> "moved"
        FfiActivityBriefingSection.STILL_OPEN -> "stillopen"
        FfiActivityBriefingSection.EARLIER -> "earlier"
    }

    private fun eqIgnoreAsciiCase(a: String, b: String): Boolean {
        if (a.length != b.length) return false
        for (i in a.indices) {
            val ca = a[i]
            val cb = b[i]
            val la = if (ca in 'A'..'Z') (ca.code + 32).toChar() else ca
            val lb = if (cb in 'A'..'Z') (cb.code + 32).toChar() else cb
            if (la != lb) return false
        }
        return true
    }

    private fun isGroupableReplyNotification(item: FfiAlkemioNotificationItem): Boolean {
        if (item.invitationAction != null || item.targetPostId?.trim().isNullOrEmpty()) return false
        val kindLc = item.kind.trim().lowercase(java.util.Locale.ROOT)
        if (kindLc.contains("poll")) return false
        return kindLc.contains("comment") || kindLc.contains("reply") || kindLc.contains("mention")
    }

    fun evaluatePollSelection(
        minChoices: UInt,
        maxChoices: UInt,
        allowsMultiple: Boolean,
        selectedCount: UInt,
    ): FfiPollSelectionEvaluation {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.evaluatePollSelection(
                    minChoices = minChoices,
                    maxChoices = maxChoices,
                    allowsMultiple = allowsMultiple,
                    selectedCount = selectedCount,
                )
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        val effectiveMin = if (!allowsMultiple) 1u else minChoices.coerceAtLeast(1u)
        val effectiveMax = when {
            !allowsMultiple -> 1u
            maxChoices == 0u -> 0u // 0 == unlimited in Rust contract
            else -> maxChoices.coerceAtLeast(effectiveMin)
        }
        val canSubmit = selectedCount >= effectiveMin && (effectiveMax == 0u || selectedCount <= effectiveMax)
        val hintKind = when {
            effectiveMax == 1u && effectiveMin == 1u -> FfiPollChoiceHintKind.EXACT_ONE
            effectiveMax == 0u -> FfiPollChoiceHintKind.AT_LEAST
            effectiveMin == effectiveMax -> FfiPollChoiceHintKind.EXACT_COUNT
            else -> FfiPollChoiceHintKind.RANGE
        }
        return FfiPollSelectionEvaluation(
            canSubmit = canSubmit,
            effectiveMin = effectiveMin,
            effectiveMax = effectiveMax,
            hintKind = hintKind,
        )
    }

    fun evaluateWopiNavigation(
        editorUrl: String,
        targetUrl: String,
        isMainFrame: Boolean,
        isUserInitiated: Boolean,
    ): FfiWopiNavigationDecision {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.evaluateWopiNavigation(
                    editorUrl = editorUrl,
                    targetUrl = targetUrl,
                    isMainFrame = isMainFrame,
                    isUserInitiated = isUserInitiated,
                )
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        val editorUri = runCatching { URI(editorUrl.trim()) }.getOrNull() ?: return FfiWopiNavigationDecision.BLOCK
        if (editorUri.userInfo != null) return FfiWopiNavigationDecision.BLOCK
        val editorOrigin = parseOrigin(editorUrl) ?: return FfiWopiNavigationDecision.BLOCK
        val editorIsLoopbackHttp = editorOrigin.scheme == "http" && isLoopbackHost(editorOrigin.host)
        if (editorOrigin.scheme != "https" && !editorIsLoopbackHttp) return FfiWopiNavigationDecision.BLOCK

        val trimmedTarget = targetUrl.trim()
        if (trimmedTarget.isEmpty()) return FfiWopiNavigationDecision.BLOCK
        if (trimmedTarget.equals("about:blank", ignoreCase = true)) {
            return FfiWopiNavigationDecision.ALLOW_IN_FRAME
        }
        val targetUri = runCatching { URI(trimmedTarget) }.getOrNull() ?: return FfiWopiNavigationDecision.BLOCK
        if (targetUri.userInfo != null) return FfiWopiNavigationDecision.BLOCK
        val targetScheme = targetUri.scheme?.lowercase() ?: return FfiWopiNavigationDecision.BLOCK
        if (targetScheme == "blob") {
            val innerRaw = trimmedTarget.substring(5)
            val innerOrigin = parseOrigin(innerRaw) ?: return FfiWopiNavigationDecision.BLOCK
            return if (innerOrigin == editorOrigin) {
                FfiWopiNavigationDecision.ALLOW_IN_FRAME
            } else {
                FfiWopiNavigationDecision.BLOCK
            }
        }
        if (targetScheme != "https" && targetScheme != "http") return FfiWopiNavigationDecision.BLOCK
        val targetOrigin = parseOrigin(trimmedTarget) ?: return FfiWopiNavigationDecision.BLOCK
        if (targetOrigin == editorOrigin) return FfiWopiNavigationDecision.ALLOW_IN_FRAME
        if (!isMainFrame || !isUserInitiated) return FfiWopiNavigationDecision.BLOCK
        if (targetScheme == "https") return FfiWopiNavigationDecision.OPEN_EXTERNAL_BROWSER
        if (editorIsLoopbackHttp && isLoopbackHost(targetOrigin.host)) {
            return FfiWopiNavigationDecision.OPEN_EXTERNAL_BROWSER
        }
        return FfiWopiNavigationDecision.BLOCK
    }

    fun computeWopiRefreshDelayMs(expiresAtMs: Long, nowMs: Long): ULong? {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.computeWopiRefreshDelayMs(expiresAtMs, nowMs)
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        val leadMs = 20L * 60_000L
        val minSafeRemainingMs = 2L * 60_000L
        if (expiresAtMs <= nowMs) return null
        val remaining = expiresAtMs - nowMs
        if (remaining <= minSafeRemainingMs) return null
        if (remaining <= leadMs) return (remaining / 2L).toULong()
        return (remaining - leadMs).toULong()
    }

    fun computeWopiRetryDelayMs(expiresAtMs: Long, nowMs: Long): ULong? {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.computeWopiRetryDelayMs(expiresAtMs, nowMs)
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        return if (expiresAtMs > nowMs) 60_000uL else null
    }

    fun safeWopiBrowserUrl(canonicalWebUrl: String?, editorUrl: String): String? {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.safeWopiBrowserUrl(canonicalWebUrl, editorUrl)
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        val raw = canonicalWebUrl?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        if (editorUrl.isNotBlank() && raw == editorUrl.trim()) return null
        val parsed = runCatching { URI(raw) }.getOrNull() ?: return null
        if (parsed.userInfo != null) return null
        val scheme = parsed.scheme?.lowercase() ?: return null
        val host = parsed.host?.lowercase()?.takeIf { it.isNotBlank() } ?: return null
        val isLoopbackHttp = scheme == "http" && isLoopbackHost(host)
        if (scheme != "https" && !isLoopbackHttp) return null
        val query = parsed.rawQuery
        if (!query.isNullOrEmpty()) {
            val forbidden = query.split('&').any { pair ->
                val key = pair.substringBefore('=').lowercase()
                key == "access_token" || key == "wopisrc"
            }
            if (forbidden) return null
        }
        return parsed.toASCIIString()
    }

    private fun isLoopbackHost(host: String): Boolean {
        val h = host.trim().lowercase()
        return h == "localhost" || h == "127.0.0.1" || h == "::1" || h == "[::1]"
    }

    private data class Origin(val scheme: String, val host: String, val port: Int)

    private fun parseOrigin(rawUrl: String): Origin? {
        val uri = runCatching { URI(rawUrl.trim()) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase()?.takeIf { it == "https" || it == "http" } ?: return null
        val host = uri.host?.lowercase()?.takeIf { it.isNotBlank() } ?: return null
        if (uri.userInfo != null) return null
        val port = when {
            uri.port > 0 -> uri.port
            scheme == "https" -> 443
            else -> 80
        }
        return Origin(scheme, host, port)
    }
}

fun resolveSafeWopiBrowserUrl(
    browserUrl: String?,
    sessionEditorUrl: String?,
): String? = RustSpacesContractHelpers.safeWopiBrowserUrl(browserUrl, sessionEditorUrl.orEmpty())

data class ActiveWopiDocumentState(
    val documentId: String,
    val title: String,
    val docType: DocumentKind,
    val browserUrl: String? = null,
    val session: FfiWopiDocumentSession? = null,
    val isLoading: Boolean = true,
    val errorMessage: String? = null,
    val discussionRoomId: String? = null,
    val discussionTitle: String? = null,
    val showDiscussion: Boolean = false,
    val returnTitle: String? = null,
    val reloadNonce: Long = 0L,
) {
    /** Canonical Alkemio web URL safe to hand to OS browser — NEVER `session.editorUrl`. */
    val safeOpenInBrowserUrl: String?
        get() = RustSpacesContractHelpers.safeWopiBrowserUrl(browserUrl, session?.editorUrl.orEmpty())
}

data class ActivePdfDocumentState(
    val documentId: String,
    val title: String,
    val browserUrl: String? = null,
    val cached: FfiCachedPdfDocument? = null,
    val isLoading: Boolean = true,
    val errorMessage: String? = null,
    val discussionRoomId: String? = null,
    val discussionTitle: String? = null,
    val showDiscussion: Boolean = false,
    val returnTitle: String? = null,
    val reloadErrorMessage: String? = null,
    val reloadGeneration: Long = 0L,
) {
    /** Canonical Alkemio web URL validated through Rust `safeWopiBrowserUrl` (rejects tokens/credentials/non-loopback HTTP). */
    val safeOpenInBrowserUrl: String?
        get() = RustSpacesContractHelpers.safeWopiBrowserUrl(
            canonicalWebUrl = cached?.url ?: browserUrl,
            editorUrl = "",
        )
}

/**
 * Resolved UI view model for a grouped or standalone Activity briefing entry backed by
 * Rust's `FfiActivityBriefingGroup`.
 */
data class ActivityBriefingGroupView(
    val group: FfiActivityBriefingGroup,
    val items: List<FfiAlkemioNotificationItem>,
) {
    val groupId: String get() = group.groupId
    val isGrouped: Boolean get() = group.isGrouped && items.size >= 2
    val primaryItem: FfiAlkemioNotificationItem
        get() = items.firstOrNull { it.id == group.primaryItemId } ?: items.first()
}

data class ActivityBriefingSections(
    val needsYou: List<FfiAlkemioNotificationItem>,
    val moved: List<FfiAlkemioNotificationItem>,
    val stillOpen: List<FfiAlkemioNotificationItem>,
    val earlier: List<FfiAlkemioNotificationItem>,
    val needsYouGroups: List<ActivityBriefingGroupView> = emptyList(),
    val movedGroups: List<ActivityBriefingGroupView> = emptyList(),
    val stillOpenGroups: List<ActivityBriefingGroupView> = emptyList(),
    val earlierGroups: List<ActivityBriefingGroupView> = emptyList(),
    val summary: FfiActivityBriefingSummary = FfiActivityBriefingSummary(
        needsYouBadgeCount = needsYou.size.toUInt(),
        movedCount = moved.size.toUInt(),
        stillOpenCount = stillOpen.size.toUInt(),
        earlierCount = earlier.size.toUInt(),
        distinctSpaceCount = 0u,
        stillOpenExpandedByDefault = needsYou.isEmpty() && moved.isEmpty() && stillOpen.isNotEmpty(),
    ),
) {
    val hasFreshItems: Boolean
        get() = needsYou.isNotEmpty() || moved.isNotEmpty()

    val hasBelowFoldItems: Boolean
        get() = stillOpen.isNotEmpty() || earlier.isNotEmpty()

    val needsYouQueue: List<FfiAlkemioNotificationItem>
        get() = needsYou
}

/**
 * Computes the relative `"Since …"` label from the last time the user reached `✓ That's everything`
 * (`this morning`, `yesterday`, or short weekday `Mon`–`Sun`, `docs/SPACES-UX-CONCEPT.md` §3.4).
 */
fun formatActivitySinceLabel(
    lastCaughtUpMs: Long?,
    nowMs: Long = System.currentTimeMillis(),
): String {
    if (lastCaughtUpMs == null || lastCaughtUpMs <= 0L) return ClarityStrings.activitySinceYesterday
    val zone = java.time.ZoneId.systemDefault()
    val today = java.time.Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate()
    val thenDate = java.time.Instant.ofEpochMilli(lastCaughtUpMs).atZone(zone).toLocalDate()
    val days = java.time.temporal.ChronoUnit.DAYS.between(thenDate, today)
    return when {
        days <= 0L -> ClarityStrings.activitySinceThisMorning
        days == 1L -> ClarityStrings.activitySinceYesterday
        else -> thenDate.dayOfWeek.getDisplayName(java.time.format.TextStyle.SHORT, java.util.Locale.ENGLISH)
    }
}

/**
 * Formats the quiet Activity header subtitle (`Since yesterday · N Spaces`, §3.4).
 */
fun formatActivitySinceSubtitle(
    distinctSpaceCount: UInt,
    sinceLabel: String = ClarityStrings.activitySinceYesterday,
): String = when (distinctSpaceCount) {
    0u -> ClarityStrings.activitySinceSpacesMany
        .replace("{since}", sinceLabel)
        .replace("{count}", "0")
    1u -> ClarityStrings.activitySinceSpacesOne
        .replace("{since}", sinceLabel)
    else -> ClarityStrings.activitySinceSpacesMany
        .replace("{since}", sinceLabel)
        .replace("{count}", distinctSpaceCount.toString())
}

/**
 * Formats the priority-ordered Line 2 reason for a subject-first Activity card (§3.4):
 * Mention -> Reply -> Comments on your response -> Latest excerpt.
 * Strips redundant Space name suffix so Line 2 never repeats `<Space name> · … in <Space name>`.
 */
fun formatActivityGroupReason(
    group: FfiActivityBriefingGroup,
    fallbackBody: String = "",
): String {
    val actor = group.reasonActor?.trim()?.takeIf { it.isNotEmpty() }
        ?: group.actorNames.firstOrNull()?.trim()?.takeIf { it.isNotEmpty() }
        ?: ClarityStrings.headerUnknownPerson
    val spaceName = group.targetSpaceName?.trim()?.takeIf { it.isNotEmpty() }
    var rawExcerpt = (group.reasonExcerpt?.trim()?.takeIf { it.isNotEmpty() } ?: fallbackBody.trim())
        .removePrefix("$actor mentioned you:")
        .removePrefix("$actor replied:")
        .removePrefix("$actor commented:")
        .trim()
        .trim('"')
    if (spaceName != null) {
        val redundantSuffix = " in $spaceName"
        if (rawExcerpt.endsWith("$redundantSuffix.", ignoreCase = true)) {
            rawExcerpt = rawExcerpt.dropLast(redundantSuffix.length + 1).trimEnd() + "."
        } else if (rawExcerpt.endsWith(redundantSuffix, ignoreCase = true)) {
            rawExcerpt = rawExcerpt.dropLast(redundantSuffix.length).trimEnd()
        }
    }
    return when (group.reasonKind) {
        FfiActivityGroupReasonKind.MENTION -> if (rawExcerpt.isNotEmpty()) {
            ClarityStrings.activityGroupReasonMentioned
                .replace("{actor}", actor)
                .replace("{excerpt}", rawExcerpt)
        } else {
            fallbackBody
        }
        FfiActivityGroupReasonKind.REPLY -> if (rawExcerpt.isNotEmpty()) {
            ClarityStrings.activityGroupReasonReplied
                .replace("{actor}", actor)
                .replace("{excerpt}", rawExcerpt)
        } else {
            fallbackBody
        }
        FfiActivityGroupReasonKind.COMMENTS_ON_RESPONSE ->
            ClarityStrings.activityGroupReasonCommentsOnResponse
                .replace("{count}", group.totalCount.toString())
        FfiActivityGroupReasonKind.LATEST_UPDATE,
        null,
        -> if (rawExcerpt.startsWith("$actor ", ignoreCase = true)) {
            rawExcerpt
        } else if (rawExcerpt.isNotEmpty() && group.reasonActor != null) {
            ClarityStrings.activityGroupReasonLatest
                .replace("{actor}", actor)
                .replace("{excerpt}", rawExcerpt)
        } else {
            rawExcerpt.ifEmpty { fallbackBody }
        }
    }
}

/**
 * Formats the primary Space navigation CTA (`Open in <Space>` when named, `Open in Space` fallback,
 * NEVER generic `"Spaces"`).
 */
fun formatOpenInSpaceLabel(spaceName: String?): String {
    val clean = spaceName?.trim()?.takeIf { it.isNotEmpty() && !it.equals("Spaces", ignoreCase = true) }
    return if (clean != null) {
        ClarityStrings.activityOpenInNamedSpace.replace("{space}", clean)
    } else {
        ClarityStrings.spacesOpenInSpace
    }
}

/**
 * Formats the generated Clarity summary headline for a grouped Activity reply card.
 */
fun formatActivityGroupSummary(group: FfiActivityBriefingGroup): String {
    val count = group.totalCount.toString()
    val target = group.targetTitle?.takeIf { it.isNotBlank() } ?: ClarityStrings.spacesScopePosts
    val actors = group.actorNames.filter { it.isNotBlank() }
    return when (actors.size) {
        0 -> ClarityStrings.activityGroupSummarySingleActor
            .replace("{first}", ClarityStrings.headerUnknownPerson)
            .replace("{count}", count)
            .replace("{target}", target)
        1 -> ClarityStrings.activityGroupSummarySingleActor
            .replace("{first}", actors[0])
            .replace("{count}", count)
            .replace("{target}", target)
        2 -> ClarityStrings.activityGroupSummaryTwo
            .replace("{first}", actors[0])
            .replace("{second}", actors[1])
            .replace("{count}", count)
            .replace("{target}", target)
        3 -> ClarityStrings.activityGroupSummaryThree
            .replace("{first}", actors[0])
            .replace("{second}", actors[1])
            .replace("{count}", count)
            .replace("{target}", target)
        else -> ClarityStrings.activityGroupSummaryMany
            .replace("{first}", actors[0])
            .replace("{second}", actors[1])
            .replace("{others}", (actors.size - 2).toString())
            .replace("{count}", count)
            .replace("{target}", target)
    }
}

/**
 * Classifies and groups notifications into the calm, finite Activity Briefing structure
 * using Rust's authoritative `groupActivityBriefingItems` contract (preserving order and
 * never grouping polls or open invitations).
 */
fun classifyActivityBriefing(
    items: List<FfiAlkemioNotificationItem>,
    respondedRequestIds: Set<String> = emptySet(),
    completedQueueIds: Set<String> = emptySet(),
    votedPollPostIds: Set<String> = emptySet(),
): ActivityBriefingSections {
    val answeredList = respondedRequestIds.toList()
    val votedList = votedPollPostIds.toList()
    val completedList = completedQueueIds.toList()
    val itemsById = items.associateBy { it.id }

    val ffiGroups = RustSpacesContractHelpers.groupActivityBriefingItems(
        items = items,
        answeredRequestIds = answeredList,
        votedPollPostIds = votedList,
        completedQueueItemIds = completedList,
    )

    val needsYou = mutableListOf<FfiAlkemioNotificationItem>()
    val moved = mutableListOf<FfiAlkemioNotificationItem>()
    val stillOpen = mutableListOf<FfiAlkemioNotificationItem>()
    val earlier = mutableListOf<FfiAlkemioNotificationItem>()

    val needsYouGroups = mutableListOf<ActivityBriefingGroupView>()
    val movedGroups = mutableListOf<ActivityBriefingGroupView>()
    val stillOpenGroups = mutableListOf<ActivityBriefingGroupView>()
    val earlierGroups = mutableListOf<ActivityBriefingGroupView>()

    for (g in ffiGroups) {
        val members = g.itemIds.mapNotNull { itemsById[it] }
        if (members.isEmpty()) continue
        val view = ActivityBriefingGroupView(group = g, items = members)
        when (g.section) {
            FfiActivityBriefingSection.NEEDS_YOU -> {
                needsYouGroups.add(view)
                needsYou.addAll(members)
            }
            FfiActivityBriefingSection.MOVED -> {
                movedGroups.add(view)
                moved.addAll(members)
            }
            FfiActivityBriefingSection.STILL_OPEN -> {
                stillOpenGroups.add(view)
                stillOpen.addAll(members)
            }
            FfiActivityBriefingSection.EARLIER -> {
                earlierGroups.add(view)
                earlier.addAll(members)
            }
        }
    }

    val summary = RustSpacesContractHelpers.summarizeActivityBriefing(
        items = items,
        answeredRequestIds = answeredList,
        votedPollPostIds = votedList,
        completedQueueItemIds = completedList,
    )

    return ActivityBriefingSections(
        needsYou = needsYou,
        moved = moved,
        stillOpen = stillOpen,
        earlier = earlier,
        needsYouGroups = needsYouGroups,
        movedGroups = movedGroups,
        stillOpenGroups = stillOpenGroups,
        earlierGroups = earlierGroups,
        summary = summary,
    )
}

fun formatResponsesCount(count: UInt): String =
    if (count == 1u) {
        ClarityStrings.spacesResponsesOne
    } else {
        ClarityStrings.spacesResponsesMany.replace("{count}", count.toString())
    }

fun formatPollVotesCount(count: UInt): String =
    if (count == 1u) {
        ClarityStrings.spacesPollVotesOne
    } else {
        ClarityStrings.spacesPollVotesMany.replace("{count}", count.toString())
    }

fun formatMembersCount(count: UInt): String =
    if (count == 1u) {
        ClarityStrings.spacesMembersOne
    } else {
        ClarityStrings.spacesMembersMany.replace("{count}", count.toString())
    }

fun formatPollChoiceHint(eval: FfiPollSelectionEvaluation): String = when (eval.hintKind) {
    FfiPollChoiceHintKind.EXACT_ONE -> ClarityStrings.spacesPollChooseOne
    FfiPollChoiceHintKind.EXACT_COUNT ->
        ClarityStrings.spacesPollChooseExact.replace("{count}", eval.effectiveMin.toString())
    FfiPollChoiceHintKind.RANGE ->
        ClarityStrings.spacesPollChooseRange
            .replace("{min}", eval.effectiveMin.toString())
            .replace("{max}", eval.effectiveMax.toString())
    FfiPollChoiceHintKind.AT_LEAST ->
        ClarityStrings.spacesPollChooseAtLeast.replace("{min}", eval.effectiveMin.toString())
}

fun evaluatePoll(
    poll: FfiPollContentView,
    selectedOptionIds: Set<String>,
): FfiPollSelectionEvaluation = RustSpacesContractHelpers.evaluatePollSelection(
    minChoices = poll.minChoices,
    maxChoices = poll.maxChoices,
    allowsMultiple = poll.allowsMultiple,
    selectedCount = selectedOptionIds.size.toUInt(),
)

/**
 * Pure poll selection toggle enforcing Rust's `evaluatePollSelection` bounds (`effectiveMax == 0u` == unlimited).
 * Never submits a vote on tap — callers must present an explicit `Submit` button.
 */
fun togglePollDraftOption(
    poll: FfiPollContentView,
    currentSelection: Set<String>,
    optionId: String,
): Set<String> {
    if (poll.status != FfiPollStatus.OPEN) return currentSelection
    val validIds = poll.options.mapTo(HashSet()) { it.id }
    if (optionId !in validIds) return currentSelection

    val eval = evaluatePoll(poll, currentSelection)
    if (!poll.allowsMultiple || eval.effectiveMax == 1u) {
        return if (optionId in currentSelection && poll.minChoices == 0u) {
            emptySet()
        } else {
            setOf(optionId)
        }
    }

    val next = LinkedHashSet(currentSelection)
    if (optionId in next) {
        next.remove(optionId)
    } else if (eval.effectiveMax == 0u || next.size.toUInt() < eval.effectiveMax) {
        next.add(optionId)
    }
    return next
}

fun isPollSelectionValid(
    poll: FfiPollContentView,
    selectedOptionIds: Set<String>,
): Boolean {
    if (poll.status != FfiPollStatus.OPEN) return false
    val validIds = poll.options.mapTo(HashSet()) { it.id }
    if (!selectedOptionIds.all { it in validIds }) return false
    return evaluatePoll(poll, selectedOptionIds).canSubmit
}

/**
 * Filters a Space's working list posts by the active [SpaceScope] and optional [stageId].
 */
fun filterSpacePosts(
    posts: List<FfiPostItem>,
    scope: SpaceScope,
    stageId: String?,
): List<FfiPostItem> {
    val stageFiltered = if (stageId.isNullOrBlank()) {
        posts
    } else {
        posts.filter { it.stageId == stageId }
    }
    return when (scope) {
        SpaceScope.ALL -> stageFiltered
        SpaceScope.NEEDS_YOU -> stageFiltered.filter { post ->
            val openUnvotedPoll = post.poll != null &&
                post.poll!!.status == FfiPollStatus.OPEN &&
                post.poll!!.myVotes.isEmpty() &&
                post.can.vote
            val actionableCallout = post.can.respond &&
                (post.responseKind != null || post.contentKind == FfiPostContentKind.CTA || post.contentKind == FfiPostContentKind.FORM)
            openUnvotedPoll || actionableCallout
        }
        SpaceScope.POSTS -> stageFiltered.filter { post ->
            post.contentKind != FfiPostContentKind.DOCUMENT
        }
        SpaceScope.DOCS -> stageFiltered.filter { post ->
            post.document != null || post.contentKind == FfiPostContentKind.DOCUMENT
        }
        SpaceScope.UPDATES -> emptyList()
    }
}

/**
 * Returns the first safe HTTP(S) fallback URL for an Activity notification (`documentTarget.url`
 * preferred over `browserUrl`), or `null` if neither is a valid HTTP(S) URL with a host.
 */
fun safeActivityFallbackUrl(item: FfiAlkemioNotificationItem): String? {
    val candidates = listOf(item.documentTarget?.url, item.browserUrl)
    for (raw in candidates) {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) continue
        val parsed = runCatching { URI(trimmed) }.getOrNull() ?: continue
        val scheme = parsed.scheme?.lowercase(java.util.Locale.ROOT) ?: continue
        if ((scheme == "https" || scheme == "http") && !parsed.host.isNullOrBlank()) {
            return trimmed
        }
    }
    return null
}

fun hasNativeDocumentTarget(item: FfiAlkemioNotificationItem): Boolean {
    val docTarget = item.documentTarget
    return docTarget != null && docTarget.kind != DocumentKind.OTHER
}

/**
 * Resolves the canonical primary tap action for ANY Activity feed card (non-stacked row,
 * collapsed stacked group card, or expanded stacked child row) via Rust `resolveActivityFeedTap`.
 */
fun resolveActivityFeedTapForItem(
    item: FfiAlkemioNotificationItem,
    matchedChatRoomId: String?,
    isCompactPhone: Boolean,
    forceBrowser: Boolean = false,
): FfiActivityFeedTapAction = RustSpacesContractHelpers.resolveActivityFeedTap(
    FfiActivityFeedTapInput(
        hasNativeDocumentTarget = hasNativeDocumentTarget(item),
        hasMatchedChatRoom = !matchedChatRoomId.isNullOrBlank(),
        hasHttpUrl = safeActivityFallbackUrl(item) != null,
        isCompactPhone = isCompactPhone,
        forceBrowser = forceBrowser,
    ),
)

/**
 * Resolves the canonical explicit open-target action for an Activity notification via Rust
 * `resolveActivityOpenTarget`. Defaults `supportsStandaloneCommentSheet = true` because Android's
 * standalone Discussion sheet opens over Activity even when Experimental Spaces is OFF.
 */
fun resolveActivityOpenTargetForItem(
    item: FfiAlkemioNotificationItem,
    matchedChatRoomId: String?,
    experimentalSpacesEnabled: Boolean,
    supportsStandaloneCommentSheet: Boolean = true,
    forceBrowser: Boolean = false,
): FfiActivityOpenTargetAction = RustSpacesContractHelpers.resolveActivityOpenTarget(
    FfiActivityOpenTargetInput(
        hasNativeDocumentTarget = hasNativeDocumentTarget(item),
        hasMatchedChatRoom = !matchedChatRoomId.isNullOrBlank(),
        hasCommentDeepLink = !item.targetRoomId.isNullOrBlank() && !item.targetMessageId.isNullOrBlank(),
        hasSpaceTarget = !item.targetSpaceId.isNullOrBlank(),
        hasHttpUrl = safeActivityFallbackUrl(item) != null,
        experimentalSpacesEnabled = experimentalSpacesEnabled,
        supportsStandaloneCommentSheet = supportsStandaloneCommentSheet,
        forceBrowser = forceBrowser,
    ),
)

/**
 * Dispatches an explicit Activity notification open action according to Rust's
 * `resolveActivityOpenTarget` priority order (Document -> Chat -> Comment -> Space -> Browser).
 */
internal fun dispatchNotificationOpenTarget(
    item: FfiAlkemioNotificationItem,
    matchedChatRoomId: String?,
    experimentalSpacesEnabled: Boolean,
    forceBrowser: Boolean = false,
    onOpenDocument: (FfiNotificationDocumentTarget) -> Unit,
    onOpenChatRoom: (roomId: String, notificationId: String) -> Unit,
    onOpenCommentDeepLink: (roomId: String, messageId: String, title: String, notificationId: String) -> Unit,
    onOpenSpace: (spaceId: String, postId: String?, notificationId: String, fallbackUrl: String?) -> Unit,
    onOpenBrowser: (url: String, forceBrowser: Boolean) -> Unit,
): FfiActivityOpenTargetAction {
    val fallbackUrl = safeActivityFallbackUrl(item)
    val action = resolveActivityOpenTargetForItem(
        item = item,
        matchedChatRoomId = matchedChatRoomId,
        experimentalSpacesEnabled = experimentalSpacesEnabled,
        supportsStandaloneCommentSheet = true,
        forceBrowser = forceBrowser,
    )
    when (action) {
        FfiActivityOpenTargetAction.OPEN_DOCUMENT -> {
            item.documentTarget?.let(onOpenDocument)
        }
        FfiActivityOpenTargetAction.OPEN_CHAT_ROOM -> {
            if (!matchedChatRoomId.isNullOrBlank()) {
                onOpenChatRoom(matchedChatRoomId, item.id)
            }
        }
        FfiActivityOpenTargetAction.OPEN_COMMENT_DEEP_LINK -> {
            val roomId = item.targetRoomId
            val messageId = item.targetMessageId
            if (!roomId.isNullOrBlank() && !messageId.isNullOrBlank()) {
                onOpenCommentDeepLink(roomId, messageId, item.title, item.id)
            }
        }
        FfiActivityOpenTargetAction.OPEN_SPACE -> {
            val spaceId = item.targetSpaceId
            if (!spaceId.isNullOrBlank()) {
                onOpenSpace(spaceId, item.targetPostId, item.id, fallbackUrl)
            }
        }
        FfiActivityOpenTargetAction.OPEN_BROWSER -> {
            if (fallbackUrl != null) {
                onOpenBrowser(fallbackUrl, forceBrowser)
            }
        }
        FfiActivityOpenTargetAction.NONE -> Unit
    }
    return action
}
