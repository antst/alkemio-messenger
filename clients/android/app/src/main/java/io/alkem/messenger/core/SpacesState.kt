package io.alkem.messenger.core

import io.alkem.messenger.design.ClarityStrings
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiActivityBriefingSection
import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiCachedPdfDocument
import uniffi.alkemio_ffi.FfiPollChoiceHintKind
import uniffi.alkemio_ffi.FfiPollContentView
import uniffi.alkemio_ffi.FfiPollSelectionEvaluation
import uniffi.alkemio_ffi.FfiPollStatus
import uniffi.alkemio_ffi.FfiPostContentKind
import uniffi.alkemio_ffi.FfiPostItem
import uniffi.alkemio_ffi.FfiRoomKind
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
    val isSending: Boolean = false,
    val canSend: Boolean = true,
    val canReact: Boolean = true,
    val errorMessage: String? = null,
    val ownerTag: String = "post",
)

const val ROOM_INTEREST_SLOT_MAIN: String = "main"
fun wopiRoomInterestSlot(docId: String): String = "wopi:$docId"
fun pdfRoomInterestSlot(docId: String): String = "pdf:$docId"
fun memoRoomInterestSlot(docId: String): String = "memo:$docId"
fun boardRoomInterestSlot(docId: String): String = "board:$docId"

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
        val effectiveMin = minChoices.coerceAtLeast(1u)
        val effectiveMax = when {
            !allowsMultiple -> 1u
            maxChoices == 0u -> 0u // 0 == unlimited in Rust contract
            else -> maxChoices.coerceAtLeast(effectiveMin)
        }
        val canSubmit = selectedCount >= effectiveMin && (effectiveMax == 0u || selectedCount <= effectiveMax)
        val hintKind = when {
            !allowsMultiple || (effectiveMin == 1u && effectiveMax == 1u) -> FfiPollChoiceHintKind.EXACT_ONE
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
        val raw = targetUrl.trim()
        if (raw.isEmpty()) return FfiWopiNavigationDecision.BLOCK
        val editorOrigin = parseOrigin(editorUrl) ?: return FfiWopiNavigationDecision.BLOCK
        val targetUri = runCatching { URI(raw) }.getOrNull() ?: return FfiWopiNavigationDecision.BLOCK
        val scheme = targetUri.scheme?.lowercase() ?: return FfiWopiNavigationDecision.BLOCK
        if (scheme != "https" && scheme != "http") return FfiWopiNavigationDecision.BLOCK
        val targetOrigin = parseOrigin(raw) ?: return FfiWopiNavigationDecision.BLOCK
        if (targetOrigin == editorOrigin) return FfiWopiNavigationDecision.ALLOW_IN_FRAME
        if (scheme == "https" && isMainFrame && isUserInitiated) {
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
        if (expiresAtMs <= nowMs) return null
        val remaining = expiresAtMs - nowMs
        val lead = 20L * 60_000L
        return (remaining - lead).coerceAtLeast(60_000L).toULong()
    }

    fun computeWopiRetryDelayMs(expiresAtMs: Long, nowMs: Long): ULong? {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.computeWopiRetryDelayMs(expiresAtMs, nowMs)
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        if (expiresAtMs <= nowMs) return null
        return 60_000uL
    }

    fun safeWopiBrowserUrl(canonicalWebUrl: String?, editorUrl: String): String? {
        if (!nativeUnavailable) {
            try {
                return uniffi.alkemio_ffi.safeWopiBrowserUrl(canonicalWebUrl, editorUrl)
            } catch (_: LinkageError) {
                nativeUnavailable = true
            }
        }
        val candidate = canonicalWebUrl?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val lower = candidate.lowercase()
        if (!lower.startsWith("https://") && !lower.startsWith("http://")) return null
        if (editorUrl.isNotBlank() && candidate.equals(editorUrl.trim(), ignoreCase = true)) return null
        if (lower.contains("access_token=") || lower.contains("wopisrc=")) return null
        return candidate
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
    val reloadNonce: Long = 0L,
) {
    val safeOpenInBrowserUrl: String?
        get() = (cached?.url ?: browserUrl)?.trim()?.takeIf {
            val l = it.lowercase()
            l.startsWith("https://") || l.startsWith("http://")
        }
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
 * Classifies notifications into the calm, finite Activity Briefing structure using Rust's
 * authoritative `classifyActivityBriefingSection` contract.
 */
fun classifyActivityBriefing(
    items: List<FfiAlkemioNotificationItem>,
    respondedRequestIds: Set<String> = emptySet(),
    completedQueueIds: Set<String> = emptySet(),
    votedPollPostIds: Set<String> = emptySet(),
): ActivityBriefingSections {
    val needsYou = mutableListOf<FfiAlkemioNotificationItem>()
    val moved = mutableListOf<FfiAlkemioNotificationItem>()
    val stillOpen = mutableListOf<FfiAlkemioNotificationItem>()
    val earlier = mutableListOf<FfiAlkemioNotificationItem>()

    val answeredList = respondedRequestIds.toList()
    val votedList = votedPollPostIds.toList()
    val completedList = completedQueueIds.toList()

    for (item in items) {
        when (
            RustSpacesContractHelpers.classifyActivityBriefingSection(
                item = item,
                answeredRequestIds = answeredList,
                votedPollPostIds = votedList,
                completedQueueItemIds = completedList,
            )
        ) {
            FfiActivityBriefingSection.NEEDS_YOU -> needsYou.add(item)
            FfiActivityBriefingSection.MOVED -> moved.add(item)
            FfiActivityBriefingSection.STILL_OPEN -> stillOpen.add(item)
            FfiActivityBriefingSection.EARLIER -> earlier.add(item)
        }
    }

    return ActivityBriefingSections(
        needsYou = needsYou,
        moved = moved,
        stillOpen = stillOpen,
        earlier = earlier,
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
