package io.alkem.messenger.core

import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiPollContentView
import uniffi.alkemio_ffi.FfiPollStatus
import uniffi.alkemio_ffi.FfiPostContentKind
import uniffi.alkemio_ffi.FfiPostItem
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiSpaceDocumentType
import uniffi.alkemio_ffi.FfiTimelineItem
import uniffi.alkemio_ffi.FfiWopiDocumentSession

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

data class SpaceReturnTarget(
    val title: String,
    val spaceId: String? = null,
    val postId: String? = null,
)

data class ActiveDiscussionState(
    val roomId: String,
    val kind: FfiRoomKind,
    val title: String,
    val leaseId: ULong? = null,
    val isConnecting: Boolean = false,
    val timeline: List<FfiTimelineItem> = emptyList(),
    val highlightedMessageId: String? = null,
    val contextStartToken: String? = null,
    val contextEndToken: String? = null,
    val composerText: String = "",
    val isSending: Boolean = false,
    val canSend: Boolean = true,
    val canReact: Boolean = true,
    val errorMessage: String? = null,
    val ownerTag: String = "post",
)

data class ActiveWopiDocumentState(
    val documentId: String,
    val title: String,
    val docType: FfiSpaceDocumentType,
    val session: FfiWopiDocumentSession? = null,
    val isLoading: Boolean = true,
    val errorMessage: String? = null,
    val discussionRoomId: String? = null,
    val discussionTitle: String? = null,
    val showDiscussion: Boolean = false,
    val returnTitle: String? = null,
    val reloadNonce: Long = 0L,
)

data class ActivityBriefingSections(
    val needsYou: List<FfiAlkemioNotificationItem>,
    val moved: List<FfiAlkemioNotificationItem>,
    val stillOpen: List<FfiAlkemioNotificationItem>,
    val earlier: List<FfiAlkemioNotificationItem>,
) {
    val hasFreshItems: Boolean
        get() = needsYou.isNotEmpty() || moved.isNotEmpty()

    val hasBelowFoldItems: Boolean
        get() = stillOpen.isNotEmpty() || earlier.isNotEmpty()

    val needsYouQueue: List<FfiAlkemioNotificationItem>
        get() = needsYou
}

/**
 * Classifies notifications into the calm, finite Activity Briefing structure
 * (`Needs you` + `Moved` above the `✓ That's everything` divider, `Still open` + `Earlier` below).
 */
fun classifyActivityBriefing(
    items: List<FfiAlkemioNotificationItem>,
    respondedRequestIds: Set<String> = emptySet(),
    completedQueueIds: Set<String> = emptySet(),
): ActivityBriefingSections {
    val needsYou = mutableListOf<FfiAlkemioNotificationItem>()
    val moved = mutableListOf<FfiAlkemioNotificationItem>()
    val stillOpen = mutableListOf<FfiAlkemioNotificationItem>()
    val earlier = mutableListOf<FfiAlkemioNotificationItem>()

    for (item in items) {
        val actionable = isNotificationActionable(item, respondedRequestIds)
        val completed = item.id in completedQueueIds
        when {
            !item.isRead && actionable && !completed -> needsYou.add(item)
            !item.isRead -> moved.add(item)
            actionable && !completed -> stillOpen.add(item)
            else -> earlier.add(item)
        }
    }

    return ActivityBriefingSections(
        needsYou = needsYou,
        moved = moved,
        stillOpen = stillOpen,
        earlier = earlier,
    )
}

fun isNotificationInvitation(item: FfiAlkemioNotificationItem): Boolean =
    item.targetRequestId != null ||
        item.kind.contains("invit", ignoreCase = true) ||
        item.category.contains("invit", ignoreCase = true) ||
        item.kind.contains("membership", ignoreCase = true)

fun isNotificationActionable(
    item: FfiAlkemioNotificationItem,
    respondedRequestIds: Set<String> = emptySet(),
): Boolean {
    if (item.targetRequestId != null && item.targetRequestId in respondedRequestIds) {
        return false
    }
    if (isNotificationInvitation(item)) return true
    val kind = item.kind.lowercase()
    val category = item.category.lowercase()
    return kind.contains("mention") ||
        category.contains("mention") ||
        kind.contains("reply") ||
        kind.contains("comment") ||
        kind.contains("poll") ||
        kind.contains("callout") ||
        kind.contains("request") ||
        kind.contains("assign")
}

/**
 * Resolves exact accept/decline event verbs from `requestAvailableEvents` when present,
 * falling back to standard Alkemio invitation verbs (`"accept"` / `"decline"`).
 */
fun resolveMembershipRequestVerbs(
    availableEvents: List<String>,
): Pair<String, String> {
    val accept = availableEvents.firstOrNull {
        it.contains("accept", ignoreCase = true) || it.contains("approve", ignoreCase = true)
    } ?: "accept"
    val decline = availableEvents.firstOrNull {
        it.contains("decline", ignoreCase = true) || it.contains("reject", ignoreCase = true)
    } ?: "decline"
    return accept to decline
}

/**
 * Pure poll selection toggle enforcing `allowsMultiple` and `maxChoices`.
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

    val maxAllowed = if (poll.allowsMultiple) {
        poll.maxChoices.toInt().coerceAtLeast(1)
    } else {
        1
    }

    if (maxAllowed == 1) {
        return if (optionId in currentSelection && poll.minChoices == 0u) {
            emptySet()
        } else {
            setOf(optionId)
        }
    }

    val next = LinkedHashSet(currentSelection)
    if (optionId in next) {
        next.remove(optionId)
    } else if (next.size < maxAllowed) {
        next.add(optionId)
    }
    return next
}

/**
 * Validates whether [selectedOptionIds] meets the poll's `minChoices` and `maxChoices`
 * constraints for explicit submission via `votePoll`.
 */
fun isPollSelectionValid(
    poll: FfiPollContentView,
    selectedOptionIds: Set<String>,
): Boolean {
    if (poll.status != FfiPollStatus.OPEN) return false
    val validIds = poll.options.mapTo(HashSet()) { it.id }
    if (!selectedOptionIds.all { it in validIds }) return false
    val minRequired = poll.minChoices.toInt().coerceAtLeast(1)
    val maxAllowed = if (poll.allowsMultiple) {
        poll.maxChoices.toInt().coerceAtLeast(minRequired)
    } else {
        1
    }
    return selectedOptionIds.size in minRequired..maxAllowed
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
