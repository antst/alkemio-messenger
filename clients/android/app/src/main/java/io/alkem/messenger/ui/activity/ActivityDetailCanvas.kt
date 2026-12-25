package io.alkem.messenger.ui.activity

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.formatOpenInSpaceLabel
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityLayout
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.formatDatePill
import io.alkem.messenger.design.formatMessageTime
import io.alkem.messenger.ui.spaces.PollCardModule
import io.alkem.messenger.ui.timeline.LinkifiedText
import kotlinx.coroutines.delay
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiNotificationDocumentTarget
import uniffi.alkemio_ffi.FfiPostItem
import java.net.URI

/**
 * Activity Detail Canvas & Queue Reader (`docs/SPACES-UX-CONCEPT.md` §3.4, `WP-M7-1e`):
 * - Queue Reader shows `Needs you · 2 / 3` + ONE button (`Next`, becoming `Done` on the last item).
 *   On Phone (`showBackButton = true`), that single button lives in the bottom thumb bar!
 * - Detail CTA hierarchy:
 *   1. Item action first (`Accept`/`Decline`, Poll `Submit`, `Comments`, or native Document/Chat).
 *   2. `Open in <Space>` primary navigation (filled when no item action applies, tonal otherwise).
 *   3. `Open in browser ↗` strictly inside `⋯` overflow menu (NEVER a filled primary button!).
 */
@Composable
fun ActivityDetailCanvas(
    uiState: AlkemioUiState,
    showBackButton: Boolean,
    resolveChatRoomId: (FfiAlkemioNotificationItem) -> String?,
    onBack: () -> Unit,
    onOpenDocument: (FfiNotificationDocumentTarget, notificationId: String) -> Unit,
    onOpenChat: (roomId: String, notificationId: String) -> Unit,
    onOpenInBrowser: (url: String, notificationId: String) -> Unit,
    onOpenLink: (String) -> Unit = {},
    onToggleRead: (String) -> Unit,
    onMarkAllRead: () -> Unit,
    onRespondInvitation: (requestId: String, event: String, notificationId: String) -> Unit = { _, _, _ -> },
    onTogglePollOption: (postId: String, optionId: String) -> Unit = { _, _ -> },
    onSubmitPollVote: (postId: String) -> Unit = {},
    onOpenCommentContext: (roomId: String, messageId: String, title: String, notificationId: String) -> Unit = { _, _, _, _ -> },
    onOpenSpaceTarget: (spaceId: String, postId: String?, notificationId: String) -> Unit = { _, _, _ -> },
    onStepQueue: () -> Unit = {},
    onExitQueue: () -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val selected = uiState.selectedNotification
    val queueProgress = uiState.activeActivityQueueProgress
    val inQueue = queueProgress != null
    val isLastQueueItem = uiState.isOnLastActivityQueueItem
    val queueHeaderLabel = if (queueProgress != null) {
        ClarityStrings.activityQueueHeader
            .replace("{current}", queueProgress.first.toString())
            .replace("{total}", queueProgress.second.toString())
    } else {
        ClarityStrings.navActivity
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(colors.surfaceCanvas),
    ) {
        if (showBackButton) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .height(56.dp)
                    .background(colors.surfaceCanvas)
                    .padding(horizontal = 8.dp),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable {
                            if (inQueue) onExitQueue()
                            onBack()
                        }
                        .semantics { contentDescription = ClarityStrings.spacesCmdJourneyBack },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionChevronLeft,
                        size = 20.dp,
                        tint = colors.accentText,
                    )
                }
                Text(
                    text = if (inQueue) queueHeaderLabel else ClarityStrings.navActivity,
                    style = type.rowTitle,
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
            }
            HorizontalDivider(color = colors.separator)
        } else if (inQueue) {
            // Tablet/Desktop Queue Reader Header: `Needs you · 2 / 3` + ONE button (`Next` -> `Done`) + exit `×` (§3.4)
            // Keep `Next`/`Done` tonal when the detail card already renders a filled primary CTA (ui-qa #6).
            val detailHasPrimaryCta = selected != null && (
                uiState.activeInvitationActionFor(selected) != null ||
                    selected.targetPostId?.let { uiState.activityPollsByPostId[it] }?.poll != null ||
                    (!selected.targetRoomId.isNullOrBlank() && !selected.targetMessageId.isNullOrBlank()) ||
                    selected.documentTarget != null ||
                    resolveChatRoomId(selected) != null ||
                    !selected.targetSpaceId.isNullOrBlank()
                )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceSidebar)
                    .padding(start = ClaritySpace.s16.dp, end = 6.dp, top = 4.dp, bottom = 4.dp),
            ) {
                Text(
                    text = queueHeaderLabel,
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.accentText,
                    modifier = Modifier.weight(1f),
                )
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .clickable(onClick = onStepQueue),
                ) {
                    Text(
                        text = if (isLastQueueItem) ClarityStrings.activityQueueDone else ClarityStrings.activityQueueNext,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = if (detailHasPrimaryCta) colors.accentText else colors.textOnAccent,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(if (detailHasPrimaryCta) colors.surfaceSelected else colors.accent)
                            .then(
                                if (detailHasPrimaryCta) {
                                    Modifier.border(1.dp, colors.accent.copy(alpha = 0.45f), CircleShape)
                                } else {
                                    Modifier
                                },
                            )
                            .padding(horizontal = 16.dp, vertical = 8.dp),
                    )
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onExitQueue)
                        .semantics { contentDescription = ClarityStrings.inspectorClose },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionClose,
                        size = 16.dp,
                        tint = colors.textSecondary,
                    )
                }
            }
            HorizontalDivider(color = colors.separator)
        }

        if (selected == null) {
            ActivityEmptyDetailState(
                hasAnyNotifications = uiState.alkemioNotifications.isNotEmpty(),
                unreadCount = uiState.activityBadgeCount.toInt(),
                onMarkAllRead = onMarkAllRead,
                modifier = Modifier.weight(1f).fillMaxWidth(),
            )
        } else {
            val chatRoomId = remember(selected.id, selected.browserUrl, uiState.allNonArchivedRooms) {
                resolveChatRoomId(selected)
            }
            Box(
                contentAlignment = Alignment.TopCenter,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = ClaritySpace.s20.dp, vertical = ClaritySpace.s24.dp),
            ) {
                val inviteAction = uiState.activeInvitationActionFor(selected)
                val detailPollPost = selected.targetPostId?.let { uiState.activityPollsByPostId[it] }
                    ?.takeIf { it.poll != null }
                ActivityDetailCard(
                    item = selected,
                    chatRoomId = chatRoomId,
                    avatarPath = selected.actorAvatarMxc?.let { uiState.mediaPathCache[it] },
                    showSpaceInviteActions = inviteAction != null,
                    isRespondingInvitation = inviteAction != null && inviteAction.requestId in uiState.respondingRequestIds,
                    onAcceptInvitation = {
                        inviteAction?.let { act ->
                            onRespondInvitation(act.requestId, act.acceptEvent, selected.id)
                        }
                    },
                    onDeclineInvitation = {
                        inviteAction?.let { act ->
                            onRespondInvitation(act.requestId, act.rejectEvent, selected.id)
                        }
                    },
                    inlinePollPost = detailPollPost,
                    inlinePollDraft = detailPollPost?.let { uiState.pollDraftSelections[it.id] },
                    isSubmittingPoll = detailPollPost?.let { it.id in uiState.submittingPollPostIds } == true,
                    onTogglePollOption = { optId ->
                        if (detailPollPost != null) onTogglePollOption(detailPollPost.id, optId)
                    },
                    onSubmitPollVote = {
                        if (detailPollPost != null) onSubmitPollVote(detailPollPost.id)
                    },
                    onOpenCommentContext = { roomId, msgId ->
                        onOpenCommentContext(roomId, msgId, selected.title, selected.id)
                    },
                    onOpenSpaceTarget = { spaceId, postId ->
                        onOpenSpaceTarget(spaceId, postId, selected.id)
                    },
                    experimentalSpacesEnabled = uiState.appPreferences.experimentalSpacesEnabled,
                    onOpenDocument = { target -> onOpenDocument(target, selected.id) },
                    onOpenChat = { roomId -> onOpenChat(roomId, selected.id) },
                    onOpenInBrowser = { url -> onOpenInBrowser(url, selected.id) },
                    onOpenLink = onOpenLink,
                    onToggleRead = { onToggleRead(selected.id) },
                    modifier = Modifier
                        .widthIn(max = ClarityLayout.textMeasure.dp)
                        .fillMaxWidth(),
                )
            }
        }

        // Phone Queue Reader bottom thumb bar: ONE button (`Next` -> `Done`, §3.1 #2, §3.4)
        if (showBackButton && inQueue) {
            HorizontalDivider(color = colors.separator)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.End,
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceCanvas)
                    .padding(horizontal = ClaritySpace.s16.dp, vertical = 8.dp),
            ) {
                Button(
                    onClick = onStepQueue,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.textOnAccent,
                    ),
                    shape = CircleShape,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text(
                        text = if (isLastQueueItem) ClarityStrings.activityQueueDone else ClarityStrings.activityQueueNext,
                        style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                    )
                }
            }
        }
    }
}

@Composable
private fun ActivityEmptyDetailState(
    hasAnyNotifications: Boolean,
    unreadCount: Int,
    onMarkAllRead: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography

    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier.padding(ClaritySpace.s24.dp),
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.widthIn(max = 360.dp),
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(56.dp)
                    .clip(CircleShape)
                    .background(colors.surfaceRaised)
                    .border(1.dp, colors.separator, CircleShape),
            ) {
                ClarityIconView(icon = ClarityIcon.NavActivity, size = 24.dp, tint = colors.accentText)
            }

            Text(
                text = if (hasAnyNotifications) ClarityStrings.feedSelectTitle else ClarityStrings.feedEmptyTitle,
                style = type.title,
                color = colors.textPrimary,
                textAlign = TextAlign.Center,
            )

            Text(
                text = if (hasAnyNotifications) ClarityStrings.feedSelectBody else ClarityStrings.feedEmptyBody,
                style = type.secondary,
                color = colors.textSecondary,
                textAlign = TextAlign.Center,
            )

            if (unreadCount > 0) {
                val unreadLabel = if (unreadCount == 1) {
                    ClarityStrings.feedUnreadCountOne
                } else {
                    ClarityStrings.feedUnreadCountMany.replace("{count}", unreadCount.toString())
                }
                Spacer(Modifier.height(4.dp))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(colors.surfaceSelected)
                        .border(1.dp, colors.accent.copy(alpha = 0.55f), CircleShape)
                        .padding(horizontal = 12.dp, vertical = 5.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(6.dp)
                            .clip(CircleShape)
                            .background(colors.accent),
                    )
                    Text(
                        text = unreadLabel,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textPrimary,
                    )
                }
                TextButton(onClick = onMarkAllRead) {
                    Text(
                        text = ClarityStrings.feedMarkAllRead,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.accentText,
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ActivityDetailCard(
    item: FfiAlkemioNotificationItem,
    chatRoomId: String?,
    avatarPath: String?,
    showSpaceInviteActions: Boolean = false,
    isRespondingInvitation: Boolean = false,
    onAcceptInvitation: () -> Unit = {},
    onDeclineInvitation: () -> Unit = {},
    inlinePollPost: FfiPostItem? = null,
    inlinePollDraft: Set<String>? = null,
    isSubmittingPoll: Boolean = false,
    onTogglePollOption: (String) -> Unit = {},
    onSubmitPollVote: () -> Unit = {},
    onOpenCommentContext: (roomId: String, messageId: String) -> Unit = { _, _ -> },
    onOpenSpaceTarget: (spaceId: String, postId: String?) -> Unit = { _, _ -> },
    experimentalSpacesEnabled: Boolean = false,
    onOpenDocument: (FfiNotificationDocumentTarget) -> Unit,
    onOpenChat: (String) -> Unit,
    onOpenInBrowser: (String) -> Unit,
    onOpenLink: (String) -> Unit,
    onToggleRead: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val clipboard = LocalClipboardManager.current
    val cardShape = RoundedCornerShape(ClarityRadius.r10.dp)

    var copiedLink by remember(item.id) { mutableStateOf(false) }
    var showOverflowMenu by remember(item.id) { mutableStateOf(false) }
    LaunchedEffect(copiedLink) {
        if (copiedLink) {
            delay(1800L)
            copiedLink = false
        }
    }

    val docTarget = item.documentTarget
    val externalUrl = (docTarget?.url ?: item.browserUrl)
        ?.trim()
        ?.takeIf { isSafeHttpUrl(it) }
    val commentRoomId = item.targetRoomId?.takeIf { it.isNotBlank() }
    val commentMsgId = item.targetMessageId?.takeIf { it.isNotBlank() }
    val targetSpaceId = item.targetSpaceId?.takeIf { it.isNotBlank() }
    val openInSpaceLabel = formatOpenInSpaceLabel(item.targetSpaceName)

    val hasItemAction = showSpaceInviteActions ||
        inlinePollPost?.poll != null ||
        (commentRoomId != null && commentMsgId != null) ||
        docTarget != null ||
        chatRoomId != null

    Column(
        verticalArrangement = Arrangement.spacedBy(16.dp),
        modifier = modifier
            .clip(cardShape)
            .background(colors.surfaceRaised)
            .border(1.dp, colors.separator, cardShape)
            .padding(ClaritySpace.s20.dp),
    ) {
        // Actor header + Status + `⋯` overflow menu (hosts `Open in browser ↗`, `Copy link`, `Mark read/unread`)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            ClarityAvatar(
                monogram = item.actorAvatarMonogram,
                colorIndex = item.actorAvatarColorIndex,
                size = 44.dp,
                localImagePath = avatarPath,
                presenceBorderColor = colors.surfaceRaised,
            )
            Column(
                verticalArrangement = Arrangement.spacedBy(2.dp),
                modifier = Modifier.weight(1f),
            ) {
                Text(
                    text = item.actorName?.takeIf { it.isNotBlank() } ?: item.category.replaceFirstChar { it.uppercase() },
                    style = type.rowTitle,
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val subtitle = listOfNotNull(
                    item.targetSpaceName?.trim()?.takeIf { it.isNotEmpty() && !it.equals("Spaces", ignoreCase = true) },
                    "${formatDatePill(item.createdAtMs)} · ${formatMessageTime(item.createdAtMs)}",
                ).joinToString(" · ")
                Text(
                    text = subtitle,
                    style = type.caption,
                    color = colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Box {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(48.dp)
                        .clip(CircleShape)
                        .clickable { showOverflowMenu = true }
                        .semantics { contentDescription = ClarityStrings.timelineMoreActions },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionMore,
                        size = 18.dp,
                        tint = colors.textSecondary,
                    )
                }
                DropdownMenu(
                    expanded = showOverflowMenu,
                    onDismissRequest = { showOverflowMenu = false },
                    containerColor = colors.surfaceOverlay,
                ) {
                    DropdownMenuItem(
                        text = {
                            Text(
                                text = if (item.isRead) ClarityStrings.feedMarkUnread else ClarityStrings.feedMarkRead,
                                style = type.bodySmall,
                                color = colors.textPrimary,
                            )
                        },
                        leadingIcon = {
                            ClarityIconView(
                                icon = if (item.isRead) ClarityIcon.NavActivity else ClarityIcon.ActionCheck,
                                size = 15.dp,
                                tint = colors.textSecondary,
                            )
                        },
                        onClick = {
                            showOverflowMenu = false
                            onToggleRead()
                        },
                    )
                    if (externalUrl != null) {
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = "${ClarityStrings.feedOpenInBrowserAction} ↗",
                                    style = type.bodySmall,
                                    color = colors.textPrimary,
                                )
                            },
                            leadingIcon = {
                                ClarityIconView(
                                    icon = ClarityIcon.MessageExternalLink,
                                    size = 15.dp,
                                    tint = colors.textSecondary,
                                )
                            },
                            onClick = {
                                showOverflowMenu = false
                                onOpenInBrowser(externalUrl)
                            },
                        )
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = if (copiedLink) "Copied" else ClarityStrings.feedCopyLink,
                                    style = type.bodySmall,
                                    color = colors.textPrimary,
                                )
                            },
                            leadingIcon = {
                                ClarityIconView(
                                    icon = if (copiedLink) ClarityIcon.ActionCheck else ClarityIcon.MessageLink,
                                    size = 15.dp,
                                    tint = colors.textSecondary,
                                )
                            },
                            onClick = {
                                showOverflowMenu = false
                                clipboard.setText(AnnotatedString(externalUrl))
                                copiedLink = true
                            },
                        )
                    }
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        // Full Title & Selectable Body
        SelectionContainer {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    text = item.title,
                    style = type.title,
                    color = colors.textPrimary,
                )
                if (item.body.isNotBlank()) {
                    LinkifiedText(
                        text = item.body,
                        style = type.body,
                        color = colors.textPrimary,
                        onOpenLink = onOpenLink,
                    )
                }
            }
        }

        // Live Poll Ballot (on Tablet, ONLY rendered here in the detail pane — zero duplicate Submit!)
        if (inlinePollPost?.poll != null) {
            PollCardModule(
                poll = inlinePollPost.poll!!,
                draftSelection = inlinePollDraft,
                isSubmitting = isSubmittingPoll,
                canVote = inlinePollPost.can.vote,
                onToggleOption = onTogglePollOption,
                onSubmit = onSubmitPollVote,
            )
        }

        // Strict Detail CTA Order (§3.4) — at most ONE filled primary button per card:
        // 1. Item action first (`Accept`/`Decline`, `Reply`, or native Document/Chat)
        // 2. `Open in <Space>` primary navigation (filled when no item action applies, tonal otherwise)
        // 3. `Open in browser ↗` lives strictly in `⋯` overflow above — NEVER filled!
        var primaryUsed = showSpaceInviteActions || inlinePollPost?.poll != null
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            if (showSpaceInviteActions) {
                Button(
                    onClick = onAcceptInvitation,
                    enabled = !isRespondingInvitation,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.textOnAccent,
                    ),
                    shape = RoundedCornerShape(ClarityRadius.r10.dp),
                    modifier = Modifier.heightIn(min = 48.dp).minimumInteractiveComponentSize(),
                ) {
                    ClarityIconView(icon = ClarityIcon.ActionCheck, size = 15.dp, tint = colors.textOnAccent)
                    Spacer(Modifier.width(6.dp))
                    Text(text = ClarityStrings.activityAcceptInvite, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
                }
                OutlinedButton(
                    onClick = onDeclineInvitation,
                    enabled = !isRespondingInvitation,
                    shape = RoundedCornerShape(ClarityRadius.r10.dp),
                    modifier = Modifier.heightIn(min = 48.dp).minimumInteractiveComponentSize(),
                ) {
                    ClarityIconView(icon = ClarityIcon.ActionClose, size = 15.dp, tint = colors.textPrimary)
                    Spacer(Modifier.width(6.dp))
                    Text(text = ClarityStrings.activityDeclineInvite, style = type.bodySmall, color = colors.textPrimary)
                }
            }

            if (commentRoomId != null && commentMsgId != null) {
                val isPrimary = !primaryUsed
                primaryUsed = true
                ActivityDetailActionButton(
                    label = ClarityStrings.timelineReply,
                    icon = ClarityIcon.SpacesDiscussion,
                    isPrimary = isPrimary,
                    onClick = { onOpenCommentContext(commentRoomId, commentMsgId) },
                )
            }

            when {
                docTarget != null && docTarget.kind == DocumentKind.MEMO -> {
                    val isPrimary = !primaryUsed
                    primaryUsed = true
                    ActivityDetailActionButton(
                        label = ClarityStrings.feedOpenMemo,
                        icon = ClarityIcon.DocPopOut,
                        isPrimary = isPrimary,
                        onClick = { onOpenDocument(docTarget) },
                    )
                }
                docTarget != null && docTarget.kind == DocumentKind.WHITEBOARD -> {
                    val isPrimary = !primaryUsed
                    primaryUsed = true
                    ActivityDetailActionButton(
                        label = ClarityStrings.feedOpenWhiteboard,
                        icon = ClarityIcon.DocWhiteboard,
                        isPrimary = isPrimary,
                        onClick = { onOpenDocument(docTarget) },
                    )
                }
                docTarget != null && docTarget.kind in setOf(
                    DocumentKind.OFFICE_TEXT,
                    DocumentKind.OFFICE_SHEET,
                    DocumentKind.OFFICE_SLIDES,
                    DocumentKind.OFFICE_DRAWING,
                ) -> {
                    val officeIcon = when (docTarget.kind) {
                        DocumentKind.OFFICE_SHEET -> ClarityIcon.DocOfficeSheet
                        DocumentKind.OFFICE_SLIDES -> ClarityIcon.DocOfficeSlides
                        DocumentKind.OFFICE_DRAWING -> ClarityIcon.DocOfficeDrawing
                        else -> ClarityIcon.DocOfficeText
                    }
                    val isPrimary = !primaryUsed
                    primaryUsed = true
                    ActivityDetailActionButton(
                        label = ClarityStrings.officeOpenDocument,
                        icon = officeIcon,
                        isPrimary = isPrimary,
                        onClick = { onOpenDocument(docTarget) },
                    )
                }
                docTarget != null && docTarget.kind == DocumentKind.PDF -> {
                    val isPrimary = !primaryUsed
                    primaryUsed = true
                    ActivityDetailActionButton(
                        label = ClarityStrings.pdfOpenDocument,
                        icon = ClarityIcon.ComposerFile,
                        isPrimary = isPrimary,
                        onClick = { onOpenDocument(docTarget) },
                    )
                }
                chatRoomId != null -> {
                    val isPrimary = !primaryUsed
                    primaryUsed = true
                    ActivityDetailActionButton(
                        label = ClarityStrings.feedOpenChat,
                        icon = ClarityIcon.NavChats,
                        isPrimary = isPrimary,
                        onClick = { onOpenChat(chatRoomId) },
                    )
                }
            }

            // Primary Space Navigation: `Open in <Space>` when Experimental Spaces is ON,
            // or `Open in browser` with external-link icon when OFF!
            if (targetSpaceId != null) {
                val isPrimary = !hasItemAction && !primaryUsed
                ActivityDetailActionButton(
                    label = if (experimentalSpacesEnabled) openInSpaceLabel else ClarityStrings.spacesOpenInBrowser,
                    icon = if (experimentalSpacesEnabled) ClarityIcon.NavSpaces else ClarityIcon.MessageExternalLink,
                    isPrimary = isPrimary,
                    onClick = { onOpenSpaceTarget(targetSpaceId, item.targetPostId) },
                )
            }
        }
    }
}

@Composable
private fun ActivityDetailActionButton(
    label: String,
    icon: ClarityIcon,
    isPrimary: Boolean,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val shape = RoundedCornerShape(ClarityRadius.r10.dp)
    if (isPrimary) {
        Button(
            onClick = onClick,
            colors = ButtonDefaults.buttonColors(
                containerColor = colors.accent,
                contentColor = colors.textOnAccent,
            ),
            shape = shape,
            modifier = Modifier.heightIn(min = 48.dp),
        ) {
            ClarityIconView(icon = icon, size = 15.dp, tint = colors.textOnAccent)
            Spacer(Modifier.width(6.dp))
            Text(text = label, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
        }
    } else {
        Button(
            onClick = onClick,
            colors = ButtonDefaults.buttonColors(
                containerColor = colors.surfaceSelected,
                contentColor = colors.accentText,
            ),
            shape = shape,
            modifier = Modifier
                .heightIn(min = 48.dp)
                .border(1.dp, colors.accent.copy(alpha = 0.45f), shape),
        ) {
            ClarityIconView(icon = icon, size = 15.dp, tint = colors.accentText)
            Spacer(Modifier.width(6.dp))
            Text(text = label, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
        }
    }
}

internal fun isSafeHttpUrl(raw: String?): Boolean {
    val trimmed = raw?.trim().orEmpty()
    if (trimmed.isEmpty()) return false
    val parsed = runCatching { URI(trimmed) }.getOrNull() ?: return false
    val scheme = parsed.scheme?.lowercase() ?: return false
    return (scheme == "https" || scheme == "http") && !parsed.host.isNullOrBlank()
}
