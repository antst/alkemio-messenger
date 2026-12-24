package io.alkem.messenger.core

import io.alkem.messenger.design.ClarityStrings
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

/**
 * Resolves a safe canonical Alkemio web URL for "Open in browser" from Collabora Office.
 * Strictly NEVER returns `session.editorUrl` or any URL carrying a WOPI `access_token` / `WOPISrc`.
 */
fun resolveSafeWopiBrowserUrl(
    browserUrl: String?,
    sessionEditorUrl: String?,
): String? {
    val candidate = browserUrl?.trim()?.takeIf { it.isNotEmpty() } ?: return null
    val lower = candidate.lowercase()
    if (!lower.startsWith("https://") && !lower.startsWith("http://")) return null
    if (sessionEditorUrl != null && candidate.equals(sessionEditorUrl.trim(), ignoreCase = true)) {
        return null
    }
    if (lower.contains("access_token=") || lower.contains("wopisrc=")) {
        return null
    }
    return candidate
}

data class ActiveWopiDocumentState(
    val documentId: String,
    val title: String,
    val docType: FfiSpaceDocumentType,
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
        get() = resolveSafeWopiBrowserUrl(browserUrl, session?.editorUrl)
}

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
    votedPollPostIds: Set<String> = emptySet(),
    settledRequestIds: Set<String> = emptySet(),
): ActivityBriefingSections {
    val needsYou = mutableListOf<FfiAlkemioNotificationItem>()
    val moved = mutableListOf<FfiAlkemioNotificationItem>()
    val stillOpen = mutableListOf<FfiAlkemioNotificationItem>()
    val earlier = mutableListOf<FfiAlkemioNotificationItem>()

    for (item in items) {
        val actionable = isNotificationActionable(item, respondedRequestIds, votedPollPostIds, settledRequestIds)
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

private val OPEN_INVITEE_NOTIFICATION_KINDS = setOf(
    "invitation_received",
    "vc_invited",
)

/**
 * True ONLY for open Space invitee notifications matching exact `server-go` invitee kinds
 * (`invitation_received`, `vc_invited`). Excludes `organization_invited_to_space` (which
 * `server-go` reuses for already-accepted `"Welcome to {scope}"` admin notices), settled admin
 * response notifications, membership applications, and platform invites.
 */
fun isNotificationSpaceInvitation(item: FfiAlkemioNotificationItem): Boolean {
    if (item.targetRequestId.isNullOrBlank() || item.targetSpaceId.isNullOrBlank()) {
        return false
    }
    return item.kind.trim().lowercase() in OPEN_INVITEE_NOTIFICATION_KINDS
}

fun formatResponsesCount(count: UInt): String =
    if (count == 1u) "1 response" else ClarityStrings.spacesResponsesCount.replace("{count}", count.toString())

fun formatPollVotesCount(count: UInt): String =
    if (count == 1u) "1 vote" else ClarityStrings.spacesPollVotesCount.replace("{count}", count.toString())

fun formatMembersCount(count: UInt): String =
    if (count == 1u) "1 member" else "$count ${ClarityStrings.spacesMembers.lowercase()}"

fun hasAcceptAndRejectVerbs(availableEvents: List<String>): Boolean =
    availableEvents.any { it.equals("ACCEPT", ignoreCase = true) } &&
        availableEvents.any { it.equals("REJECT", ignoreCase = true) }

fun isNotificationActionable(
    item: FfiAlkemioNotificationItem,
    respondedRequestIds: Set<String> = emptySet(),
    votedPollPostIds: Set<String> = emptySet(),
    settledRequestIds: Set<String> = emptySet(),
): Boolean {
    val reqId = item.targetRequestId?.takeIf { it.isNotBlank() }
    if (reqId != null && (reqId in respondedRequestIds || reqId in settledRequestIds)) {
        return false
    }
    val postId = item.targetPostId?.takeIf { it.isNotBlank() }
    if (postId != null && postId in votedPollPostIds && item.kind.contains("poll", ignoreCase = true)) {
        return false
    }
    if (isNotificationSpaceInvitation(item)) return true
    val kind = item.kind.lowercase()
    val category = item.category.lowercase()
    return kind.contains("mention") ||
        category.contains("mention") ||
        kind.contains("reply") ||
        kind.contains("comment") ||
        kind.contains("poll") ||
        kind.contains("callout") ||
        kind.contains("assign")
}

/**
 * Resolves exact accept/reject event verbs from `SpaceDetail.membership.requestAvailableEvents`
 * when present, falling back to canonical `server-go` invitation verbs (`"ACCEPT"` / `"REJECT"`).
 * Strictly NEVER maps Decline to `"CANCEL"` (inviter revoke) or `"decline"` (non-existent on server-go).
 */
fun resolveMembershipRequestVerbs(
    availableEvents: List<String>,
): Pair<String, String> {
    val accept = availableEvents.firstOrNull {
        it.equals("ACCEPT", ignoreCase = true)
    } ?: "ACCEPT"
    val reject = availableEvents.firstOrNull {
        it.equals("REJECT", ignoreCase = true)
    } ?: "REJECT"
    return accept to reject
}

/**
 * Pure poll selection toggle enforcing `allowsMultiple` and `maxChoices`.
 * `maxChoices == 0u` when `allowsMultiple == true` means UNLIMITED choices.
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

    val maxAllowed = when {
        !poll.allowsMultiple -> 1
        poll.maxChoices == 0u -> Int.MAX_VALUE
        else -> poll.maxChoices.toInt().coerceAtLeast(1)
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
 * `maxChoices == 0u` when `allowsMultiple == true` means UNLIMITED choices.
 */
fun isPollSelectionValid(
    poll: FfiPollContentView,
    selectedOptionIds: Set<String>,
): Boolean {
    if (poll.status != FfiPollStatus.OPEN) return false
    val validIds = poll.options.mapTo(HashSet()) { it.id }
    if (!selectedOptionIds.all { it in validIds }) return false
    val minRequired = poll.minChoices.toInt().coerceAtLeast(1)
    val maxAllowed = when {
        !poll.allowsMultiple -> 1
        poll.maxChoices == 0u -> Int.MAX_VALUE
        else -> poll.maxChoices.toInt().coerceAtLeast(minRequired)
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
