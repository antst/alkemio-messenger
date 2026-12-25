package io.alkem.messenger.ui.spaces

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.SpaceScope
import io.alkem.messenger.core.evaluatePoll
import io.alkem.messenger.core.formatPollChoiceHint
import io.alkem.messenger.core.formatPollVotesCount
import io.alkem.messenger.core.formatResponsesCount
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.formatDatePill
import io.alkem.messenger.ui.timeline.LinkifiedText
import io.alkem.messenger.ui.timeline.openSafeBrowserUrl
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiPollContentView
import uniffi.alkemio_ffi.FfiPollStatus
import uniffi.alkemio_ffi.FfiPostContentKind
import uniffi.alkemio_ffi.FfiPostItem
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiSpaceDetail
import uniffi.alkemio_ffi.FfiSpaceDocumentSummary
import uniffi.alkemio_ffi.FfiSpaceMemberItem
import uniffi.alkemio_ffi.FfiSpaceMembershipStatus
import uniffi.alkemio_ffi.FfiTimelineItem

/**
 * Adaptive Space Lens Working List + Post Reader + Review Mode + Single Outline Sheet + Welcome Sheet.
 *
 * Strictly adheres to `docs/SPACES-UX-CONCEPT.md` & `ADR-0018`:
 * - Zero Space homepage: opens directly onto the Scoped Working List.
 * - Single `Outline` sheet carries metadata, subspaces, stages, members, and external video link.
 * - Polls require explicit `Submit` button (never auto-vote on tap).
 * - Post Comments and Space Updates use on-demand `RoomInterest` leases.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SpaceLensWorkspace(
    uiState: AlkemioUiState,
    isCompact: Boolean,
    onClearLens: () -> Unit,
    onSelectSpaceLens: (String) -> Unit,
    onTogglePinSpace: (String) -> Unit,
    onSelectScope: (SpaceScope) -> Unit,
    onSelectStage: (String?) -> Unit,
    onOpenOutline: (Boolean) -> Unit,
    onDismissWelcome: () -> Unit,
    onJoinSpace: () -> Unit,
    onOpenPost: (FfiPostItem, Boolean) -> Unit,
    onClosePost: () -> Unit,
    onSetReviewMode: (Boolean) -> Unit,
    onSelectReviewResponse: (Int) -> Unit,
    onTogglePollOption: (String, String) -> Unit,
    onSubmitPollVote: (String) -> Unit,
    onOpenDocument: (FfiSpaceDocumentSummary, String?, String?, String?) -> Unit,
    onDockMemo: ((FfiSpaceDocumentSummary) -> Unit)? = null,
    dockedMemoContent: (@Composable (Modifier) -> Unit)? = null,
    onOpenLink: (String) -> Unit = {},
    onOpenComments: (FfiPostItem) -> Unit,
    onQuoteInDiscussion: (String, FfiPostItem) -> Unit,
    onCloseDiscussion: () -> Unit,
    onSetPhoneDiscussionSheetVisible: (Boolean) -> Unit,
    onDiscussionComposerChanged: (String) -> Unit,
    onSendDiscussionMessage: () -> Unit,
    onToggleDiscussionReaction: (FfiTimelineItem, String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val spaceSummary = uiState.activeSpaceSummary
    val detail = uiState.activeSpaceDetail
    val activePost = uiState.activeSpacePost
    val visibleStages = remember(detail) {
        detail?.stages?.filter { !it.isHidden }?.sortedBy { it.sortOrder }.orEmpty()
    }

    Box(modifier = modifier.fillMaxSize().background(colors.surfaceCanvas)) {
        Row(modifier = Modifier.fillMaxSize()) {
            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight(),
            ) {
                // Compact Return Strip when drilled into a post, response, or subspace
                val returnLabel = when {
                    activePost != null -> spaceSummary?.displayName ?: uiState.spaceReturnTarget?.title
                    uiState.spaceReturnTarget != null -> uiState.spaceReturnTarget.title
                    else -> null
                }
                if (!returnLabel.isNullOrBlank()) {
                    ReturnStrip(
                        title = returnLabel,
                        onClick = {
                            if (activePost != null) {
                                onClosePost()
                            } else {
                                val targetSpace = uiState.spaceReturnTarget?.spaceId
                                if (!targetSpace.isNullOrBlank()) {
                                    onSelectSpaceLens(targetSpace)
                                } else {
                                    onClearLens()
                                }
                            }
                        },
                    )
                }

                // Space Lens Top Header (all interactive controls >= 48 dp touch targets)
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp, vertical = 4.dp),
                ) {
                    if (isCompact) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(48.dp)
                                .clip(CircleShape)
                                .clickable {
                                    if (activePost != null) onClosePost() else onClearLens()
                                }
                                .semantics { contentDescription = ClarityStrings.spacesClearLens },
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.ActionChevronLeft,
                                size = 20.dp,
                                tint = colors.textPrimary,
                            )
                        }
                    }

                    if (spaceSummary != null) {
                        ClarityAvatar(
                            monogram = spaceSummary.avatarMonogram,
                            colorIndex = spaceSummary.avatarColorIndex,
                            size = 34.dp,
                            presenceBorderColor = colors.surfaceCanvas,
                        )
                    }

                    Column(modifier = Modifier.weight(1f)) {
                        if (!spaceSummary?.parentTitle.isNullOrBlank()) {
                            Text(
                                text = spaceSummary!!.parentTitle!!,
                                style = type.badge,
                                color = colors.textSecondary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        Text(
                            text = spaceSummary?.displayName ?: ClarityStrings.spacesTitle,
                            style = type.rowTitle,
                            color = colors.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }

                    if (!isCompact) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                                .clickable(onClick = onClearLens),
                        ) {
                            Text(
                                text = ClarityStrings.spacesClearLens,
                                style = type.caption.copy(fontWeight = FontWeight.Medium),
                                color = colors.textSecondary,
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(colors.surfaceRaised)
                                    .border(1.dp, colors.separator, CircleShape)
                                    .padding(horizontal = 10.dp, vertical = 6.dp),
                            )
                        }
                    }

                    if (spaceSummary != null) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(48.dp)
                                .clip(CircleShape)
                                .clickable { onTogglePinSpace(spaceSummary.id) }
                                .semantics {
                                    contentDescription = if (spaceSummary.isPinnedLocal) {
                                        ClarityStrings.spacesUnpin
                                    } else {
                                        ClarityStrings.spacesPin
                                    }
                                },
                        ) {
                            ClarityIconView(
                                icon = if (spaceSummary.isPinnedLocal) ClarityIcon.ActionPin else ClarityIcon.ActionUnpin,
                                size = 16.dp,
                                tint = if (spaceSummary.isPinnedLocal) colors.accent else colors.textSecondary,
                            )
                        }
                    }

                    // Single Outline sheet trigger (>= 48 dp target)
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                            .clickable { onOpenOutline(true) },
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.surfaceRaised)
                                .border(1.dp, colors.separator, CircleShape)
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                        ) {
                            ClarityIconView(
                                icon = ClarityIcon.SpacesOutline,
                                size = 15.dp,
                                tint = colors.textPrimary,
                            )
                            Text(
                                text = ClarityStrings.spacesOutline,
                                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.textPrimary,
                            )
                        }
                    }
                }

                HorizontalDivider(color = colors.separator)

                if (activePost != null) {
                    PostReaderOrReviewBody(
                        post = activePost,
                        uiState = uiState,
                        onSetReviewMode = onSetReviewMode,
                        onSelectReviewResponse = onSelectReviewResponse,
                        onTogglePollOption = onTogglePollOption,
                        onSubmitPollVote = onSubmitPollVote,
                        onOpenDocument = { doc ->
                            onOpenDocument(doc, activePost.room?.id, activePost.title, activePost.url)
                        },
                        onDockMemo = if (!isCompact) onDockMemo else null,
                        onOpenComments = { onOpenComments(activePost) },
                        onQuoteInDiscussion = { excerpt -> onQuoteInDiscussion(excerpt, activePost) },
                        onSelectSpaceLens = onSelectSpaceLens,
                        onOpenLink = onOpenLink,
                        modifier = Modifier.weight(1f),
                    )
                } else {
                    // Scope chips + Stage selector row (>= 48 dp touch height per chip)
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState())
                            .padding(horizontal = ClaritySpace.s12.dp, vertical = 2.dp),
                    ) {
                        listOf(
                            SpaceScope.ALL to ClarityStrings.spacesScopeAll,
                            SpaceScope.NEEDS_YOU to ClarityStrings.spacesScopeNeedsYou,
                            SpaceScope.POSTS to ClarityStrings.spacesScopePosts,
                            SpaceScope.DOCS to ClarityStrings.spacesScopeDocs,
                            SpaceScope.UPDATES to ClarityStrings.spacesScopeUpdates,
                        ).forEach { (scope, label) ->
                            val selected = uiState.activeSpaceScope == scope
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                                    .clickable { onSelectScope(scope) },
                            ) {
                                Text(
                                    text = label,
                                    style = type.caption.copy(
                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                                    ),
                                    color = if (selected) colors.textOnAccent else colors.textPrimary,
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(if (selected) colors.accent else colors.surfaceRaised)
                                        .border(
                                            1.dp,
                                            if (selected) colors.accent else colors.separator,
                                            CircleShape,
                                        )
                                        .padding(horizontal = 12.dp, vertical = 7.dp),
                                )
                            }
                        }

                        if (visibleStages.isNotEmpty() && uiState.activeSpaceScope != SpaceScope.UPDATES) {
                            var stageMenuExpanded by remember { mutableStateOf(false) }
                            val activeStageName = visibleStages.firstOrNull { it.id == uiState.activeSpaceStageId }?.name
                                ?: ClarityStrings.spacesAllStages
                            Box {
                                Box(
                                    contentAlignment = Alignment.Center,
                                    modifier = Modifier
                                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                                        .clickable { stageMenuExpanded = true },
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                                        modifier = Modifier
                                            .clip(CircleShape)
                                            .background(colors.surfaceRaised)
                                            .border(1.dp, colors.separator, CircleShape)
                                            .padding(horizontal = 10.dp, vertical = 7.dp),
                                    ) {
                                        ClarityIconView(
                                            icon = ClarityIcon.SpacesStage,
                                            size = 14.dp,
                                            tint = colors.accent,
                                        )
                                        Text(
                                            text = activeStageName,
                                            style = type.caption.copy(fontWeight = FontWeight.Medium),
                                            color = colors.textPrimary,
                                        )
                                        ClarityIconView(
                                            icon = ClarityIcon.ActionChevronDown,
                                            size = 13.dp,
                                            tint = colors.textSecondary,
                                        )
                                    }
                                }
                                DropdownMenu(
                                    expanded = stageMenuExpanded,
                                    onDismissRequest = { stageMenuExpanded = false },
                                    containerColor = colors.surfaceOverlay,
                                ) {
                                    DropdownMenuItem(
                                        text = {
                                            Text(
                                                text = ClarityStrings.spacesAllStages,
                                                style = type.bodySmall,
                                                color = colors.textPrimary,
                                            )
                                        },
                                        onClick = {
                                            stageMenuExpanded = false
                                            onSelectStage(null)
                                        },
                                    )
                                    visibleStages.forEach { stage ->
                                        DropdownMenuItem(
                                            text = {
                                                Row(
                                                    verticalAlignment = Alignment.CenterVertically,
                                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                                ) {
                                                    Text(
                                                        text = stage.name,
                                                        style = type.bodySmall,
                                                        color = colors.textPrimary,
                                                    )
                                                    if (stage.isCurrent) {
                                                        Text(
                                                            text = ClarityStrings.spacesCurrentStage,
                                                            style = type.badge,
                                                            color = colors.accent,
                                                        )
                                                    }
                                                }
                                            },
                                            onClick = {
                                                stageMenuExpanded = false
                                                onSelectStage(stage.id)
                                            },
                                        )
                                    }
                                }
                            }
                        }
                    }

                    HorizontalDivider(color = colors.separator)

                    // Scoped Body
                    when {
                        uiState.activeSpaceScope == SpaceScope.UPDATES -> {
                            val updatesDiscussion = uiState.activeDiscussion?.takeIf { it.ownerTag == "updates" }
                            if (updatesDiscussion != null) {
                                DiscussionPanel(
                                    discussion = updatesDiscussion,
                                    mediaPathCache = uiState.mediaPathCache,
                                    showHeader = false,
                                    showCloseButton = false,
                                    onClose = {},
                                    onOpenLink = onOpenLink,
                                    onComposerTextChanged = onDiscussionComposerChanged,
                                    onSend = onSendDiscussionMessage,
                                    onToggleReaction = onToggleDiscussionReaction,
                                    modifier = Modifier.weight(1f),
                                )
                            } else {
                                Box(
                                    contentAlignment = Alignment.Center,
                                    modifier = Modifier.weight(1f).fillMaxWidth().padding(ClaritySpace.s24.dp),
                                ) {
                                    Text(
                                        text = ClarityStrings.spacesUpdatesEmpty,
                                        style = type.secondary,
                                        color = colors.textSecondary,
                                    )
                                }
                            }
                        }
                        uiState.isLoadingSpaceLens && uiState.spacePosts.isEmpty() -> {
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier.weight(1f).fillMaxWidth(),
                            ) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(24.dp),
                                    strokeWidth = 2.dp,
                                    color = colors.accent,
                                )
                            }
                        }
                        uiState.filteredSpacePosts.isEmpty() -> {
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxWidth()
                                    .padding(ClaritySpace.s24.dp),
                            ) {
                                Column(
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    ClarityIconView(
                                        icon = ClarityIcon.NavSpaces,
                                        size = 26.dp,
                                        tint = colors.textTertiary,
                                    )
                                    Text(
                                        text = if (uiState.activeSpaceScope == SpaceScope.NEEDS_YOU) {
                                            ClarityStrings.spacesEmptyNeedsYou
                                        } else {
                                            ClarityStrings.spacesEmptyList
                                        },
                                        style = type.secondary,
                                        color = colors.textSecondary,
                                    )
                                }
                            }
                        }
                        else -> {
                            LazyColumn(
                                contentPadding = PaddingValues(ClaritySpace.s16.dp),
                                verticalArrangement = Arrangement.spacedBy(12.dp),
                                modifier = Modifier.weight(1f).fillMaxWidth(),
                            ) {
                                items(items = uiState.filteredSpacePosts, key = { it.id }) { post ->
                                    SpacePostCard(
                                        post = post,
                                        pollDraft = uiState.pollDraftSelections[post.id],
                                        isSubmittingPoll = post.id in uiState.submittingPollPostIds,
                                        onOpenPost = { onOpenPost(post, false) },
                                        onOpenReviewMode = { onOpenPost(post, true) },
                                        onTogglePollOption = { optionId -> onTogglePollOption(post.id, optionId) },
                                        onSubmitPoll = { onSubmitPollVote(post.id) },
                                        onOpenDocument = { doc ->
                                            onOpenDocument(doc, post.room?.id, post.title, post.url)
                                        },
                                        onDockMemo = if (!isCompact) onDockMemo else null,
                                        onOpenComments = { onOpenComments(post) },
                                        onQuoteInDiscussion = { excerpt -> onQuoteInDiscussion(excerpt, post) },
                                        onSelectSpaceLens = onSelectSpaceLens,
                                        onOpenLink = onOpenLink,
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // Tablet optional Docked Memo Split View inside Space Workbench (`WP-M7-1d`)
            if (!isCompact && dockedMemoContent != null) {
                VerticalDivider(color = colors.separator)
                dockedMemoContent(
                    Modifier
                        .weight(1f)
                        .widthIn(min = 420.dp)
                        .fillMaxHeight(),
                )
            } else {
                // Tablet docked right-hand Discussion column (for Post / Response comments)
                val dockedDiscussion = uiState.activeDiscussion?.takeIf {
                    !isCompact && it.ownerTag != "updates" && it.ownerTag != "wopi" && it.ownerTag != "pdf"
                }
                if (dockedDiscussion != null) {
                    VerticalDivider(color = colors.separator)
                    DiscussionPanel(
                        discussion = dockedDiscussion,
                        mediaPathCache = uiState.mediaPathCache,
                        showHeader = true,
                        showCloseButton = true,
                        onClose = onCloseDiscussion,
                        onOpenLink = onOpenLink,
                        onComposerTextChanged = onDiscussionComposerChanged,
                        onSend = onSendDiscussionMessage,
                        onToggleReaction = onToggleDiscussionReaction,
                        modifier = Modifier
                            .width(340.dp)
                            .fillMaxHeight(),
                    )
                }
            }
        }

        // Tablet side-sheet Outline / Phone bottom-sheet Outline
        if (uiState.showSpaceOutlineSheet && detail != null) {
            if (isCompact) {
                ModalBottomSheet(
                    onDismissRequest = { onOpenOutline(false) },
                    sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                    containerColor = colors.surfaceOverlay,
                ) {
                    SpaceOutlineContent(
                        detail = detail,
                        members = uiState.activeSpaceMembers,
                        isJoining = uiState.isJoiningSpace,
                        onClose = { onOpenOutline(false) },
                        onSelectSubspace = { id ->
                            onOpenOutline(false)
                            onSelectSpaceLens(id)
                        },
                        onSelectStage = { stageId ->
                            onOpenOutline(false)
                            onSelectStage(stageId)
                        },
                        onTogglePin = { onTogglePinSpace(detail.summary.id) },
                        onJoinSpace = onJoinSpace,
                        onOpenVideoMeeting = { url -> openExternalVideoMeeting(context, url) },
                        onOpenInBrowser = { url -> openSafeBrowserUrl(context, url) },
                        showCloseButton = false,
                    )
                }
            } else {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.28f))
                        .clickable { onOpenOutline(false) },
                ) {
                    SpaceOutlineContent(
                        detail = detail,
                        members = uiState.activeSpaceMembers,
                        isJoining = uiState.isJoiningSpace,
                        onClose = { onOpenOutline(false) },
                        onSelectSubspace = { id ->
                            onOpenOutline(false)
                            onSelectSpaceLens(id)
                        },
                        onSelectStage = { stageId ->
                            onOpenOutline(false)
                            onSelectStage(stageId)
                        },
                        onTogglePin = { onTogglePinSpace(detail.summary.id) },
                        onJoinSpace = onJoinSpace,
                        onOpenVideoMeeting = { url -> openExternalVideoMeeting(context, url) },
                        onOpenInBrowser = { url -> openSafeBrowserUrl(context, url) },
                        showCloseButton = true,
                        modifier = Modifier
                            .align(Alignment.CenterEnd)
                            .width(380.dp)
                            .fillMaxHeight()
                            .background(colors.surfaceOverlay)
                            .clickable(enabled = false, onClick = {}),
                    )
                }
            }
        }

        // One-time Welcome modal sheet when `welcomedAtMs == null`
        if (uiState.showSpaceWelcomeSheet && detail != null) {
            ModalBottomSheet(
                onDismissRequest = onDismissWelcome,
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                containerColor = colors.surfaceOverlay,
            ) {
                SpaceWelcomeSheetContent(
                    detail = detail,
                    onContinue = onDismissWelcome,
                )
            }
        }

        // Phone 3-step height bottom sheet for Post / Response Discussion (zero seam, ime/nav padded)
        val phoneDiscussion = uiState.activeDiscussion?.takeIf {
            isCompact && uiState.showPhoneDiscussionSheet && it.ownerTag != "updates" && it.ownerTag != "wopi" && it.ownerTag != "pdf"
        }
        if (phoneDiscussion != null) {
            PhoneDiscussionBottomSheet(
                discussion = phoneDiscussion,
                mediaPathCache = uiState.mediaPathCache,
                initialDetentIndex = uiState.phoneDiscussionDetentIndex,
                onDismiss = { onSetPhoneDiscussionSheetVisible(false) },
                onOpenLink = onOpenLink,
                onComposerTextChanged = onDiscussionComposerChanged,
                onSend = onSendDiscussionMessage,
                onToggleReaction = onToggleDiscussionReaction,
            )
        }
    }
}

@Composable
fun ReturnStrip(
    title: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = modifier
            .fillMaxWidth()
            .background(colors.surfaceSidebar)
            .clickable(onClick = onClick)
            .padding(horizontal = ClaritySpace.s12.dp, vertical = 7.dp),
    ) {
        ClarityIconView(
            icon = ClarityIcon.ActionChevronLeft,
            size = 14.dp,
            tint = colors.accent,
        )
        Text(
            text = ClarityStrings.spacesReturnTo.replace("{title}", title),
            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
            color = colors.accent,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
    HorizontalDivider(color = colors.separator)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SpacePostCard(
    post: FfiPostItem,
    pollDraft: Set<String>?,
    isSubmittingPoll: Boolean,
    onOpenPost: () -> Unit,
    onOpenReviewMode: () -> Unit,
    onTogglePollOption: (String) -> Unit,
    onSubmitPoll: () -> Unit,
    onOpenDocument: (FfiSpaceDocumentSummary) -> Unit,
    onDockMemo: ((FfiSpaceDocumentSummary) -> Unit)? = null,
    onOpenComments: () -> Unit,
    onQuoteInDiscussion: (String) -> Unit,
    onSelectSpaceLens: (String) -> Unit,
    onOpenLink: (String) -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val cardShape = RoundedCornerShape(ClarityRadius.r10.dp)

    Column(
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(cardShape)
            .background(colors.surfaceRaised)
            .border(1.dp, colors.separator, cardShape)
            .clickable(onClick = onOpenPost)
            .padding(ClaritySpace.s16.dp),
    ) {
        // Author + Stage + Kind pill
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            post.author?.let { author ->
                ClarityAvatar(
                    monogram = author.avatarMonogram,
                    colorIndex = author.avatarColorIndex,
                    size = 26.dp,
                    presenceBorderColor = colors.surfaceRaised,
                )
                Text(
                    text = author.displayName,
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Text(
                text = formatDatePill(post.updatedAtMs),
                style = type.badge,
                color = colors.textSecondary,
            )
            Spacer(Modifier.weight(1f))
            post.stageName?.takeIf { it.isNotBlank() }?.let { stage ->
                Text(
                    text = stage,
                    style = type.badge,
                    color = colors.textSecondary,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(colors.surfaceCanvas)
                        .border(1.dp, colors.separator, CircleShape)
                        .padding(horizontal = 8.dp, vertical = 3.dp),
                )
            }
        }

        // Title & description
        Text(
            text = post.title,
            style = type.rowTitle,
            color = colors.textPrimary,
        )
        val previewText = post.tagline?.takeIf { it.isNotBlank() } ?: post.description?.takeIf { it.isNotBlank() }
        if (!previewText.isNullOrBlank()) {
            LinkifiedText(
                text = previewText,
                style = type.secondary,
                color = colors.textSecondary,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis,
                onOpenLink = onOpenLink,
            )
        }

        // Typed Content Module: Poll
        post.poll?.let { poll ->
            PollCardModule(
                poll = poll,
                draftSelection = pollDraft,
                isSubmitting = isSubmittingPoll,
                canVote = post.can.vote,
                onToggleOption = onTogglePollOption,
                onSubmit = onSubmitPoll,
            )
        }

        // Typed Content Module: Document (Memo / Whiteboard / Collabora Office / PDF)
        post.document?.let { doc ->
            SpaceDocumentBanner(
                doc = doc,
                onOpen = { onOpenDocument(doc) },
                onDockMemo = if (doc.docType == DocumentKind.MEMO && onDockMemo != null) {
                    { onDockMemo(doc) }
                } else {
                    null
                },
            )
        }

        // Typed Content Module: Event
        post.event?.let { ev ->
            val whenLine = listOfNotNull(
                ev.startsOn?.takeIf { it.isNotBlank() } ?: ev.startsAt?.takeIf { it.isNotBlank() },
                ev.location?.takeIf { it.isNotBlank() },
            ).joinToString(" · ")
            if (whenLine.isNotEmpty()) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                        .background(colors.surfaceCanvas)
                        .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.NavCalendar,
                        size = 16.dp,
                        tint = colors.accent,
                    )
                    Text(
                        text = whenLine,
                        style = type.caption,
                        color = colors.textPrimary,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }

        // Typed Content Module: Link (>= 48 dp touch target)
        post.link?.let { link ->
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 48.dp)
                    .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                    .background(colors.surfaceCanvas)
                    .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                    .clickable { onOpenLink(link.url) }
                    .padding(horizontal = 12.dp, vertical = 10.dp),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.MessageExternalLink,
                    size = 16.dp,
                    tint = colors.accent,
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = link.title?.takeIf { it.isNotBlank() } ?: link.url,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    link.description?.takeIf { it.isNotBlank() }?.let { desc ->
                        Text(
                            text = desc,
                            style = type.badge,
                            color = colors.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }

        // Typed Content Module: Gallery summary
        if (post.gallery.isNotEmpty()) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                post.gallery.take(4).forEach { img ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier
                            .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                            .background(colors.surfaceCanvas)
                            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                            .padding(horizontal = 8.dp, vertical = 5.dp),
                    ) {
                        ClarityIconView(icon = ClarityIcon.ComposerImage, size = 13.dp, tint = colors.accent)
                        Text(
                            text = img.alt?.takeIf { it.isNotBlank() } ?: "Image",
                            style = type.badge,
                            color = colors.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }

        // Typed Content Module: Curated Contributors / Curated Spaces
        if (post.curatedContributors.isNotEmpty()) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                post.curatedContributors.take(5).forEach { person ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(colors.surfaceCanvas)
                            .border(1.dp, colors.separator, CircleShape)
                            .padding(horizontal = 8.dp, vertical = 4.dp),
                    ) {
                        ClarityAvatar(
                            monogram = person.avatarMonogram,
                            colorIndex = person.avatarColorIndex,
                            size = 18.dp,
                            presenceBorderColor = colors.surfaceCanvas,
                        )
                        Text(text = person.displayName, style = type.badge, color = colors.textPrimary)
                    }
                }
            }
        }

        if (post.curatedSpaces.isNotEmpty()) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                post.curatedSpaces.take(4).forEach { curated ->
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                            .clickable { onSelectSpaceLens(curated.id) },
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.surfaceSelected)
                                .border(1.dp, colors.accent.copy(alpha = 0.45f), CircleShape)
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                        ) {
                            ClarityIconView(icon = ClarityIcon.NavSpaces, size = 12.dp, tint = colors.accent)
                            Text(
                                text = curated.displayName,
                                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.textPrimary,
                            )
                        }
                    }
                }
            }
        }

        // Footer Actions: Review Mode (Callouts/Responses), Comments (RoomInterest), Quote in Discussion
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            if (post.responseCount > 0u || post.responseKind != null || post.contentKind == FfiPostContentKind.CTA) {
                ActionPill(
                    icon = ClarityIcon.SpacesOutline,
                    label = if (post.responseCount > 0u) {
                        "${ClarityStrings.spacesReviewMode} · ${formatResponsesCount(post.responseCount)}"
                    } else {
                        ClarityStrings.spacesReviewMode
                    },
                    accent = true,
                    onClick = onOpenReviewMode,
                )
            }
            if (post.room != null && post.commentsEnabled) {
                val count = post.room!!.messageCount
                ActionPill(
                    icon = ClarityIcon.SpacesDiscussion,
                    label = if (count > 0u) "${ClarityStrings.spacesComments} ($count)" else ClarityStrings.spacesComments,
                    accent = false,
                    onClick = onOpenComments,
                )
                ActionPill(
                    icon = ClarityIcon.SpacesQuote,
                    label = ClarityStrings.spacesQuoteInDiscussion,
                    accent = false,
                    onClick = { onQuoteInDiscussion(previewText ?: post.title) },
                )
            }
        }
    }
}

@Composable
fun PollCardModule(
    poll: FfiPollContentView,
    draftSelection: Set<String>?,
    isSubmitting: Boolean,
    canVote: Boolean,
    onToggleOption: (String) -> Unit,
    onSubmit: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val activeSelection = draftSelection ?: poll.myVotes.toSet()
    val hasVoted = poll.myVotes.isNotEmpty()
    val isClosed = poll.status == FfiPollStatus.CLOSED
    val showPercentages = hasVoted || isClosed
    val pollEval = evaluatePoll(poll, activeSelection)
    val validToSubmit = !isClosed && canVote && !isSubmitting && pollEval.canSubmit
    val hasUnsavedDraft = draftSelection != null && draftSelection != poll.myVotes.toSet()

    Column(
        verticalArrangement = Arrangement.spacedBy(8.dp),
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(ClarityRadius.r6.dp))
            .background(colors.surfaceCanvas)
            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
            .padding(ClaritySpace.s12.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            ClarityIconView(icon = ClarityIcon.SpacesPoll, size = 15.dp, tint = colors.accent)
            Text(
                text = poll.question,
                style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textPrimary,
                modifier = Modifier.weight(1f),
            )
            if (isClosed) {
                Text(
                    text = ClarityStrings.spacesPollClosed,
                    style = type.badge,
                    color = colors.textSecondary,
                )
            }
        }

        poll.options.sortedBy { it.sortOrder }.forEach { option ->
            val selected = option.id in activeSelection
            val shape = RoundedCornerShape(ClarityRadius.r6.dp)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 48.dp)
                    .clip(shape)
                    .background(if (selected) colors.surfaceSelected else colors.surfaceRaised)
                    .border(
                        width = 1.dp,
                        color = if (selected) colors.accent else colors.separator,
                        shape = shape,
                    )
                    .clickable(enabled = !isClosed && canVote) { onToggleOption(option.id) }
                    .padding(horizontal = 12.dp, vertical = 10.dp),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(18.dp)
                        .clip(if (poll.allowsMultiple) RoundedCornerShape(4.dp) else CircleShape)
                        .background(if (selected) colors.accent else Color.Transparent)
                        .border(
                            width = 1.5.dp,
                            color = if (selected) colors.accent else colors.textTertiary,
                            shape = if (poll.allowsMultiple) RoundedCornerShape(4.dp) else CircleShape,
                        ),
                ) {
                    if (selected) {
                        ClarityIconView(
                            icon = ClarityIcon.ActionCheck,
                            size = 11.dp,
                            tint = colors.textOnAccent,
                        )
                    }
                }
                Text(
                    text = option.value,
                    style = type.bodySmall,
                    color = colors.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                if (showPercentages && option.percentage != null) {
                    Text(
                        text = "${option.percentage}%",
                        style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                        color = if (selected) colors.accent else colors.textSecondary,
                    )
                }
            }
        }

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            val votesText = poll.totalVotes?.let { formatPollVotesCount(it) }
            val choiceHint = if (!isClosed) formatPollChoiceHint(pollEval) else null
            val metaText = buildList {
                if (hasVoted && !hasUnsavedDraft) add(ClarityStrings.spacesPollVoted)
                if (votesText != null) add(votesText)
                if (choiceHint != null) add(choiceHint)
            }.joinToString(" · ")

            Text(
                text = metaText,
                style = type.badge,
                color = colors.textSecondary,
                modifier = Modifier.weight(1f),
            )

            if (!isClosed && canVote) {
                Button(
                    onClick = onSubmit,
                    enabled = validToSubmit && (hasUnsavedDraft || !hasVoted),
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.textOnAccent,
                    ),
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    if (isSubmitting) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(14.dp),
                            strokeWidth = 2.dp,
                            color = colors.textOnAccent,
                        )
                    } else {
                        Text(
                            text = ClarityStrings.spacesPollSubmit,
                            style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        )
                    }
                }
            }
        }
    }
}

@Composable
fun SpaceDocumentBanner(
    doc: FfiSpaceDocumentSummary,
    onOpen: () -> Unit,
    onDockMemo: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r6.dp)
    val icon = when (doc.docType) {
        DocumentKind.MEMO -> ClarityIcon.DocMemo
        DocumentKind.WHITEBOARD -> ClarityIcon.DocWhiteboard
        DocumentKind.OFFICE_TEXT -> ClarityIcon.DocOfficeText
        DocumentKind.OFFICE_SHEET -> ClarityIcon.DocOfficeSheet
        DocumentKind.OFFICE_SLIDES -> ClarityIcon.DocOfficeSlides
        DocumentKind.OFFICE_DRAWING -> ClarityIcon.DocOfficeDrawing
        DocumentKind.PDF,
        DocumentKind.OTHER,
        -> ClarityIcon.ComposerFile
    }
    val typeLabel = when (doc.docType) {
        DocumentKind.MEMO -> ClarityStrings.feedKindMemo
        DocumentKind.WHITEBOARD -> ClarityStrings.feedKindWhiteboard
        DocumentKind.OFFICE_TEXT -> ClarityStrings.officeTypeText
        DocumentKind.OFFICE_SHEET -> ClarityStrings.officeTypeSheet
        DocumentKind.OFFICE_SLIDES -> ClarityStrings.officeTypeSlides
        DocumentKind.OFFICE_DRAWING -> ClarityStrings.officeTypeDrawing
        DocumentKind.PDF -> ClarityStrings.pdfKindLabel
        DocumentKind.OTHER -> ClarityStrings.officeTypeText
    }
    val openLabel = when {
        doc.docType == DocumentKind.PDF -> ClarityStrings.pdfOpenDocument
        onDockMemo != null && doc.docType == DocumentKind.MEMO -> ClarityStrings.spacesMemoPopout
        else -> ClarityStrings.officeOpenDocument
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = modifier
            .fillMaxWidth()
            .clip(shape)
            .background(colors.surfaceCanvas)
            .border(1.dp, colors.separator, shape)
            .clickable(onClick = onOpen)
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(34.dp)
                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                .background(colors.surfaceSelected),
        ) {
            ClarityIconView(icon = icon, size = 18.dp, tint = colors.accentText)
        }
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = doc.title,
                style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val meta = if (!doc.canEdit) "$typeLabel · ${ClarityStrings.officeViewOnly}" else typeLabel
            Text(
                text = meta,
                style = type.badge,
                color = colors.textSecondary,
            )
        }
        if (onDockMemo != null && doc.docType == DocumentKind.MEMO) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                    .clickable(onClick = onDockMemo),
            ) {
                Text(
                    text = ClarityStrings.spacesMemoDock,
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.textOnAccent,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(colors.accent)
                        .padding(horizontal = 12.dp, vertical = 7.dp),
                )
            }
        }
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                .clickable(onClick = onOpen),
        ) {
            Text(
                text = openLabel,
                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                color = colors.accentText,
            )
        }
    }
}

@Composable
private fun PostReaderOrReviewBody(
    post: FfiPostItem,
    uiState: AlkemioUiState,
    onSetReviewMode: (Boolean) -> Unit,
    onSelectReviewResponse: (Int) -> Unit,
    onTogglePollOption: (String, String) -> Unit,
    onSubmitPollVote: (String) -> Unit,
    onOpenDocument: (FfiSpaceDocumentSummary) -> Unit,
    onDockMemo: ((FfiSpaceDocumentSummary) -> Unit)? = null,
    onOpenComments: () -> Unit,
    onQuoteInDiscussion: (String) -> Unit,
    onSelectSpaceLens: (String) -> Unit,
    onOpenLink: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val responses = uiState.reviewModeResponses
    val activeResponse = responses.getOrNull(uiState.activeResponseIndex)

    Column(
        modifier = modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(ClaritySpace.s16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        // Reader / Review Mode switcher bar
        if (post.responseCount > 0u || responses.isNotEmpty() || post.responseKind != null) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                ActionPill(
                    icon = ClarityIcon.SpacesOutline,
                    label = ClarityStrings.spacesScopePosts,
                    accent = !uiState.reviewModeActive,
                    onClick = { onSetReviewMode(false) },
                )
                ActionPill(
                    icon = ClarityIcon.SpacesDiscussion,
                    label = "${ClarityStrings.spacesReviewMode} (${responses.size.coerceAtLeast(post.responseCount.toInt())})",
                    accent = uiState.reviewModeActive,
                    onClick = { onSetReviewMode(true) },
                )
            }
        }

        if (uiState.reviewModeActive) {
            Text(
                text = "${ClarityStrings.spacesReviewMode} · ${post.title}",
                style = type.title,
                color = colors.textPrimary,
            )
            if (uiState.isLoadingResponses && responses.isEmpty()) {
                CircularProgressIndicator(
                    modifier = Modifier.size(22.dp),
                    strokeWidth = 2.dp,
                    color = colors.accent,
                )
            } else if (responses.isEmpty()) {
                Text(
                    text = ClarityStrings.spacesEmptyList,
                    style = type.secondary,
                    color = colors.textSecondary,
                )
            } else {
                // Horizontal response selector pills (>= 48 dp touch target)
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                ) {
                    responses.forEachIndexed { idx, resp ->
                        val selected = idx == uiState.activeResponseIndex
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                                .clickable { onSelectReviewResponse(idx) },
                        ) {
                            Text(
                                text = resp.author?.displayName ?: resp.title,
                                style = type.caption.copy(fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal),
                                color = if (selected) colors.textOnAccent else colors.textPrimary,
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(if (selected) colors.accent else colors.surfaceRaised)
                                    .border(1.dp, if (selected) colors.accent else colors.separator, CircleShape)
                                    .padding(horizontal = 12.dp, vertical = 7.dp),
                            )
                        }
                    }
                }

                if (activeResponse != null) {
                    val cardShape = RoundedCornerShape(ClarityRadius.r10.dp)
                    Column(
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(cardShape)
                            .background(colors.surfaceRaised)
                            .border(1.dp, colors.separator, cardShape)
                            .padding(ClaritySpace.s16.dp),
                    ) {
                        Text(
                            text = activeResponse.title,
                            style = type.rowTitle,
                            color = colors.textPrimary,
                        )
                        activeResponse.author?.let { author ->
                            Text(
                                text = "${author.displayName} · ${formatDatePill(activeResponse.updatedAtMs)}",
                                style = type.caption,
                                color = colors.textSecondary,
                            )
                        }
                        val body = activeResponse.description?.takeIf { it.isNotBlank() }
                            ?: activeResponse.tagline.orEmpty()
                        if (body.isNotBlank()) {
                            LinkifiedText(
                                text = body,
                                style = type.body,
                                color = colors.textPrimary,
                                onOpenLink = onOpenLink,
                            )
                        }
                        activeResponse.document?.let { doc ->
                            SpaceDocumentBanner(
                                doc = doc,
                                onOpen = { onOpenDocument(doc) },
                                onDockMemo = if (doc.docType == DocumentKind.MEMO && onDockMemo != null) {
                                    { onDockMemo(doc) }
                                } else {
                                    null
                                },
                            )
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            ActionPill(
                                icon = ClarityIcon.SpacesQuote,
                                label = ClarityStrings.spacesQuoteInDiscussion,
                                accent = false,
                                onClick = { onQuoteInDiscussion(body.ifBlank { activeResponse.title }) },
                            )
                            ActionPill(
                                icon = ClarityIcon.SpacesDiscussion,
                                label = ClarityStrings.spacesComments,
                                accent = true,
                                onClick = onOpenComments,
                            )
                        }
                    }
                }
            }
        } else {
            Text(
                text = post.title,
                style = type.title,
                color = colors.textPrimary,
            )
            post.author?.let { author ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    ClarityAvatar(
                        monogram = author.avatarMonogram,
                        colorIndex = author.avatarColorIndex,
                        size = 28.dp,
                        presenceBorderColor = colors.surfaceCanvas,
                    )
                    Text(
                        text = "${author.displayName} · ${formatDatePill(post.updatedAtMs)}",
                        style = type.caption,
                        color = colors.textSecondary,
                    )
                }
            }
            val fullBody = post.description?.takeIf { it.isNotBlank() } ?: post.tagline.orEmpty()
            if (fullBody.isNotBlank()) {
                LinkifiedText(
                    text = fullBody,
                    style = type.body,
                    color = colors.textPrimary,
                    onOpenLink = onOpenLink,
                )
            }
            post.poll?.let { poll ->
                PollCardModule(
                    poll = poll,
                    draftSelection = uiState.pollDraftSelections[post.id],
                    isSubmitting = post.id in uiState.submittingPollPostIds,
                    canVote = post.can.vote,
                    onToggleOption = { optionId -> onTogglePollOption(post.id, optionId) },
                    onSubmit = { onSubmitPollVote(post.id) },
                )
            }
            post.document?.let { doc ->
                SpaceDocumentBanner(
                    doc = doc,
                    onOpen = { onOpenDocument(doc) },
                    onDockMemo = if (doc.docType == DocumentKind.MEMO && onDockMemo != null) {
                        { onDockMemo(doc) }
                    } else {
                        null
                    },
                )
            }
            post.link?.let { link ->
                OutlinedButton(onClick = { onOpenLink(link.url) }) {
                    ClarityIconView(icon = ClarityIcon.MessageExternalLink, size = 15.dp, tint = colors.accent)
                    Spacer(Modifier.width(6.dp))
                    Text(text = link.title ?: link.url, color = colors.accent)
                }
            }
            if (post.curatedSpaces.isNotEmpty()) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    post.curatedSpaces.forEach { sp ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 48.dp)
                                .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                                .clickable { onSelectSpaceLens(sp.id) }
                                .padding(horizontal = 8.dp, vertical = 8.dp),
                        ) {
                            ClarityIconView(icon = ClarityIcon.NavSpaces, size = 14.dp, tint = colors.accent)
                            Text(
                                text = sp.displayName,
                                style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.accent,
                            )
                        }
                    }
                }
            }
            if (post.room != null && post.commentsEnabled) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    ActionPill(
                        icon = ClarityIcon.SpacesDiscussion,
                        label = ClarityStrings.spacesComments,
                        accent = true,
                        onClick = onOpenComments,
                    )
                    ActionPill(
                        icon = ClarityIcon.SpacesQuote,
                        label = ClarityStrings.spacesQuoteInDiscussion,
                        accent = false,
                        onClick = { onQuoteInDiscussion(fullBody.ifBlank { post.title }) },
                    )
                }
            }
        }
    }
}

@Composable
private fun SpaceOutlineContent(
    detail: FfiSpaceDetail,
    members: List<FfiSpaceMemberItem>,
    isJoining: Boolean,
    showCloseButton: Boolean,
    onClose: () -> Unit,
    onSelectSubspace: (String) -> Unit,
    onSelectStage: (String?) -> Unit,
    onTogglePin: () -> Unit,
    onJoinSpace: () -> Unit,
    onOpenVideoMeeting: (String) -> Unit,
    onOpenInBrowser: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val visibleStages = detail.stages.filter { !it.isHidden }.sortedBy { it.sortOrder }

    Column(
        verticalArrangement = Arrangement.spacedBy(14.dp),
        modifier = modifier
            .verticalScroll(rememberScrollState())
            .padding(ClaritySpace.s16.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            ClarityAvatar(
                monogram = detail.summary.avatarMonogram,
                colorIndex = detail.summary.avatarColorIndex,
                size = 40.dp,
                presenceBorderColor = colors.surfaceOverlay,
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = detail.summary.displayName,
                    style = type.title,
                    color = colors.textPrimary,
                )
                Text(
                    text = ClarityStrings.spacesOutline,
                    style = type.caption,
                    color = colors.textSecondary,
                )
            }
            if (showCloseButton) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onClose)
                        .semantics { contentDescription = ClarityStrings.inspectorClose },
                ) {
                    ClarityIconView(icon = ClarityIcon.ActionClose, size = 16.dp, tint = colors.textSecondary)
                }
            }
        }

        // Description
        val desc = detail.description?.takeIf { it.isNotBlank() } ?: detail.summary.tagline
        if (!desc.isNullOrBlank()) {
            Text(text = desc, style = type.bodySmall, color = colors.textPrimary)
        }

        // Non-member Join action + `wouldJoin` preview notice
        val isMember = detail.membership.status == FfiSpaceMembershipStatus.MEMBER
        if (!isMember && (detail.can.join || detail.can.apply)) {
            Column(
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                    .background(colors.surfaceRaised)
                    .border(1.dp, colors.accent.copy(alpha = 0.45f), RoundedCornerShape(ClarityRadius.r10.dp))
                    .padding(ClaritySpace.s12.dp),
            ) {
                if (detail.membership.wouldJoin.isNotEmpty()) {
                    val spacesList = detail.membership.wouldJoin.joinToString(", ") { it.displayName }
                    Text(
                        text = ClarityStrings.spacesWouldJoinNotice.replace("{spaces}", spacesList),
                        style = type.caption,
                        color = colors.textSecondary,
                    )
                }
                Button(
                    onClick = onJoinSpace,
                    enabled = !isJoining,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.textOnAccent,
                    ),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = if (detail.can.join) ClarityStrings.spacesJoinSpace else ClarityStrings.spacesApplySpace,
                    )
                }
            }
        }

        // Actions: Pin/Unpin, External Video Meeting (NEVER disguised as LiveKit), Open in browser
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(
                onClick = onTogglePin,
                modifier = Modifier.fillMaxWidth(),
            ) {
                ClarityIconView(
                    icon = if (detail.summary.isPinnedLocal) ClarityIcon.ActionUnpin else ClarityIcon.ActionPin,
                    size = 15.dp,
                    tint = colors.textPrimary,
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = if (detail.summary.isPinnedLocal) ClarityStrings.spacesUnpin else ClarityStrings.spacesPin,
                    color = colors.textPrimary,
                )
            }

            detail.videoCallUrl?.trim()?.takeIf { it.isNotEmpty() }?.let { meetingUrl ->
                OutlinedButton(
                    onClick = { onOpenVideoMeeting(meetingUrl) },
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    ClarityIconView(icon = ClarityIcon.MessageExternalLink, size = 15.dp, tint = colors.accent)
                    Spacer(Modifier.width(8.dp))
                    Text(
                        text = "${ClarityStrings.spacesJoinVideoMeeting} ↗",
                        color = colors.accent,
                    )
                }
            }

            detail.summary.url?.trim()?.takeIf { it.isNotEmpty() }?.let { browserUrl ->
                TextButton(
                    onClick = { onOpenInBrowser(browserUrl) },
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    ClarityIconView(icon = ClarityIcon.MessageExternalLink, size = 14.dp, tint = colors.textSecondary)
                    Spacer(Modifier.width(6.dp))
                    Text(text = ClarityStrings.spacesOpenInBrowser, color = colors.textSecondary)
                }
            }
        }

        // Subspaces (>= 48 dp touch target per row)
        if (detail.subspaces.isNotEmpty()) {
            HorizontalDivider(color = colors.separator)
            Text(
                text = ClarityStrings.spacesSubspaces.uppercase(),
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textSecondary,
            )
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                detail.subspaces.forEach { sub ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                            .background(colors.surfaceRaised)
                            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                            .clickable { onSelectSubspace(sub.id) }
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                    ) {
                        ClarityAvatar(
                            monogram = sub.avatarMonogram,
                            colorIndex = sub.avatarColorIndex,
                            size = 28.dp,
                            presenceBorderColor = colors.surfaceRaised,
                        )
                        Text(
                            text = sub.displayName,
                            style = type.bodySmall.copy(fontWeight = FontWeight.Medium),
                            color = colors.textPrimary,
                            modifier = Modifier.weight(1f),
                        )
                        ClarityIconView(icon = ClarityIcon.ActionChevronRight, size = 15.dp, tint = colors.textTertiary)
                    }
                }
            }
        }

        // Stages (skipping hidden stages, >= 48 dp touch target, rendering stage.description when non-blank)
        if (visibleStages.isNotEmpty()) {
            HorizontalDivider(color = colors.separator)
            Text(
                text = ClarityStrings.spacesStages.uppercase(),
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textSecondary,
            )
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                visibleStages.forEach { stage ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                            .background(colors.surfaceRaised)
                            .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                            .clickable { onSelectStage(stage.id) }
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                    ) {
                        ClarityIconView(icon = ClarityIcon.SpacesStage, size = 14.dp, tint = colors.accent)
                        Column(
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                            modifier = Modifier.weight(1f),
                        ) {
                            Text(
                                text = stage.name,
                                style = type.bodySmall.copy(fontWeight = FontWeight.Medium),
                                color = colors.textPrimary,
                            )
                            stage.description?.takeIf { it.isNotBlank() }?.let { stageDesc ->
                                Text(
                                    text = stageDesc,
                                    style = type.caption,
                                    color = colors.textSecondary,
                                )
                            }
                        }
                        if (stage.isCurrent) {
                            Text(
                                text = ClarityStrings.spacesCurrentStage,
                                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.accent,
                            )
                        }
                    }
                }
            }
        }

        // Leads & Members
        if (detail.leads.isNotEmpty()) {
            HorizontalDivider(color = colors.separator)
            Text(
                text = ClarityStrings.spacesLeads.uppercase(),
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textSecondary,
            )
            detail.leads.forEach { lead ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    ClarityAvatar(
                        monogram = lead.avatarMonogram,
                        colorIndex = lead.avatarColorIndex,
                        size = 26.dp,
                        presenceBorderColor = colors.surfaceOverlay,
                    )
                    Text(text = lead.displayName, style = type.bodySmall, color = colors.textPrimary)
                }
            }
        }

        if (members.isNotEmpty()) {
            HorizontalDivider(color = colors.separator)
            Text(
                text = "${ClarityStrings.spacesMembers.uppercase()} (${members.size})",
                style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                color = colors.textSecondary,
            )
            members.take(12).forEach { member ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    ClarityAvatar(
                        monogram = member.actor.avatarMonogram,
                        colorIndex = member.actor.avatarColorIndex,
                        size = 24.dp,
                        presenceBorderColor = colors.surfaceOverlay,
                    )
                    Text(
                        text = member.actor.displayName,
                        style = type.bodySmall,
                        color = colors.textPrimary,
                        modifier = Modifier.weight(1f),
                    )
                    member.roles.firstOrNull()?.let { role ->
                        Text(text = role, style = type.badge, color = colors.textSecondary)
                    }
                }
            }
        }

        Spacer(Modifier.height(16.dp))
    }
}

@Composable
private fun SpaceWelcomeSheetContent(
    detail: FfiSpaceDetail,
    onContinue: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Column(
        verticalArrangement = Arrangement.spacedBy(14.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = ClaritySpace.s24.dp, vertical = ClaritySpace.s16.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            ClarityAvatar(
                monogram = detail.summary.avatarMonogram,
                colorIndex = detail.summary.avatarColorIndex,
                size = 44.dp,
                presenceBorderColor = colors.surfaceOverlay,
            )
            Text(
                text = ClarityStrings.spacesWelcomeTitle.replace("{space}", detail.summary.displayName),
                style = type.title,
                color = colors.textPrimary,
            )
        }
        val intro = detail.description?.takeIf { it.isNotBlank() } ?: detail.summary.tagline
        if (!intro.isNullOrBlank()) {
            Text(text = intro, style = type.body, color = colors.textSecondary)
        }
        Button(
            onClick = onContinue,
            colors = ButtonDefaults.buttonColors(
                containerColor = colors.accent,
                contentColor = colors.textOnAccent,
            ),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Text(ClarityStrings.spacesWelcomeContinue)
        }
        Spacer(Modifier.height(12.dp))
    }
}

@Composable
private fun ActionPill(
    icon: ClarityIcon,
    label: String,
    accent: Boolean,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
            .clickable(onClick = onClick),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
            modifier = Modifier
                .clip(CircleShape)
                .background(if (accent) colors.surfaceSelected else colors.surfaceCanvas)
                .border(
                    width = 1.dp,
                    color = if (accent) colors.accent else colors.separator,
                    shape = CircleShape,
                )
                .padding(horizontal = 10.dp, vertical = 7.dp),
        ) {
            ClarityIconView(
                icon = icon,
                size = 13.dp,
                tint = if (accent) colors.accentText else colors.textSecondary,
            )
            Text(
                text = label,
                style = type.caption.copy(fontWeight = FontWeight.Medium),
                color = if (accent) colors.accentText else colors.textPrimary,
            )
        }
    }
}

private fun openExternalVideoMeeting(context: android.content.Context, rawUrl: String) {
    val trimmed = rawUrl.trim()
    val parsed = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return
    val scheme = parsed.scheme?.lowercase()
    if (scheme != "https" && scheme != "http") return
    runCatching {
        val intent = Intent(Intent.ACTION_VIEW, parsed).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
    }
}
