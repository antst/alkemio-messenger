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
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.ui.spaces.PollCardModule
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityLayout
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.formatDatePill
import io.alkem.messenger.design.formatMessageTime
import io.alkem.messenger.ui.timeline.LinkifiedText
import kotlinx.coroutines.delay
import java.net.URI
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiNotificationDocumentTarget
import uniffi.alkemio_ffi.FfiPostItem

/**
 * ADR-0016 Activity Detail Canvas:
 * - Wide Tablet (`>= 840 dp`): owns Column 3 (centered `680 dp` max reading measure).
 * - Medium (`600–839 dp`): slides over the Activity list with a Back/Close button.
 * - Phone (`< 600 dp`): full-screen pushed Activity Detail with a Back button.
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
    onQueueNext: () -> Unit = {},
    onQueueDone: () -> Unit = {},
    onExitQueue: () -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val selected = uiState.selectedNotification
    val queueItems = uiState.activityBriefing.needsYouQueue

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
                        .clickable(onClick = onBack)
                        .semantics { contentDescription = "Back" },
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionChevronLeft,
                        size = 20.dp,
                        tint = colors.accent,
                    )
                }
                Text(
                    text = ClarityStrings.navActivity,
                    style = type.rowTitle,
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
            }
            HorizontalDivider(color = colors.separator)
        }

        if (uiState.activityQueueActive && queueItems.isNotEmpty()) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceSidebar)
                    .padding(horizontal = ClaritySpace.s16.dp, vertical = 4.dp),
            ) {
                Text(
                    text = "${ClarityStrings.activityNeedsYou} · ${(uiState.activityQueueIndex + 1).coerceAtMost(queueItems.size)}/${queueItems.size}",
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.accent,
                    modifier = Modifier.weight(1f),
                )
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .clickable(onClick = onQueueDone),
                ) {
                    Text(
                        text = ClarityStrings.activityQueueDone,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textOnAccent,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(colors.accent)
                            .padding(horizontal = 14.dp, vertical = 7.dp),
                    )
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
                        .clickable(onClick = onQueueNext),
                ) {
                    Text(
                        text = ClarityStrings.activityQueueNext,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textPrimary,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(colors.surfaceRaised)
                            .border(1.dp, colors.separator, CircleShape)
                            .padding(horizontal = 14.dp, vertical = 7.dp),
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
                    ClarityIconView(icon = ClarityIcon.ActionClose, size = 15.dp, tint = colors.textSecondary)
                }
            }
            HorizontalDivider(color = colors.separator)
        }

        if (selected == null) {
            ActivityEmptyDetailState(
                hasAnyNotifications = uiState.alkemioNotifications.isNotEmpty(),
                unreadCount = uiState.alkemioNotificationsUnreadCount.toInt(),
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
                ClarityIconView(
                    icon = ClarityIcon.NavActivity,
                    size = 24.dp,
                    tint = colors.accent,
                )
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
                        color = colors.accent,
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
    val kindLabel = notificationKindLabel(item)

    Column(
        verticalArrangement = Arrangement.spacedBy(16.dp),
        modifier = modifier
            .clip(cardShape)
            .background(colors.surfaceRaised)
            .border(1.dp, colors.separator, cardShape)
            .padding(ClaritySpace.s20.dp),
    ) {
        // Actor header + Read/Unread & Kind pills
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
                Text(
                    text = "${formatDatePill(item.createdAtMs)} · ${formatMessageTime(item.createdAtMs)}",
                    style = type.caption,
                    color = colors.textSecondary,
                )
            }
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = kindLabel,
                    style = type.badge,
                    color = colors.textSecondary,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(colors.surfaceCanvas)
                        .border(1.dp, colors.separator, CircleShape)
                        .padding(horizontal = 9.dp, vertical = 4.dp),
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(if (item.isRead) colors.surfaceCanvas else colors.surfaceSelected)
                        .border(
                            width = 1.dp,
                            color = if (item.isRead) colors.separator else colors.accent.copy(alpha = 0.55f),
                            shape = CircleShape,
                        )
                        .padding(horizontal = 9.dp, vertical = 4.dp),
                ) {
                    if (!item.isRead) {
                        Box(
                            modifier = Modifier
                                .size(6.dp)
                                .clip(CircleShape)
                                .background(colors.accent),
                        )
                    }
                    Text(
                        text = if (item.isRead) ClarityStrings.feedStatusRead else ClarityStrings.feedStatusUnread,
                        style = type.badge.copy(fontWeight = FontWeight.SemiBold),
                        color = if (item.isRead) colors.textSecondary else colors.textPrimary,
                    )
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

        val commentRoomId = item.targetRoomId?.takeIf { it.isNotBlank() }
        val commentMsgId = item.targetMessageId?.takeIf { it.isNotBlank() }
        val targetSpaceId = item.targetSpaceId?.takeIf { it.isNotBlank() }

        // Contextual hint ONLY when no native Space/Comment/Document/Chat target is available
        val hintText = when {
            docTarget == null &&
                chatRoomId == null &&
                commentRoomId == null &&
                targetSpaceId == null &&
                externalUrl != null -> ClarityStrings.feedSpaceBrowserHint
            else -> null
        }
        if (hintText != null) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                    .background(colors.surfaceCanvas)
                    .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r6.dp))
                    .padding(horizontal = 12.dp, vertical = 10.dp),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.MessageInfo,
                    size = 16.dp,
                    tint = colors.accent,
                )
                Text(
                    text = hintText,
                    style = type.secondary,
                    color = colors.textSecondary,
                )
            }
        }

        // Inline Poll card when notification targets an open Poll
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

        // Primary & Secondary Target Actions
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
                    modifier = Modifier.minimumInteractiveComponentSize(),
                ) {
                    ClarityIconView(icon = ClarityIcon.ActionCheck, size = 15.dp, tint = colors.textOnAccent)
                    Spacer(Modifier.width(6.dp))
                    Text(text = ClarityStrings.activityAcceptInvite, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
                }
                OutlinedButton(
                    onClick = onDeclineInvitation,
                    enabled = !isRespondingInvitation,
                    shape = RoundedCornerShape(ClarityRadius.r10.dp),
                    modifier = Modifier.minimumInteractiveComponentSize(),
                ) {
                    ClarityIconView(icon = ClarityIcon.ActionClose, size = 15.dp, tint = colors.textPrimary)
                    Spacer(Modifier.width(6.dp))
                    Text(text = ClarityStrings.activityDeclineInvite, style = type.bodySmall, color = colors.textPrimary)
                }
            }

            if (commentRoomId != null && commentMsgId != null) {
                Button(
                    onClick = { onOpenCommentContext(commentRoomId, commentMsgId) },
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.accent,
                        contentColor = colors.textOnAccent,
                    ),
                    shape = RoundedCornerShape(ClarityRadius.r10.dp),
                ) {
                    ClarityIconView(icon = ClarityIcon.SpacesDiscussion, size = 16.dp, tint = colors.textOnAccent)
                    Spacer(Modifier.width(8.dp))
                    Text(text = ClarityStrings.spacesComments, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
                }
            }

            if (targetSpaceId != null && docTarget == null) {
                OutlinedButton(
                    onClick = { onOpenSpaceTarget(targetSpaceId, item.targetPostId) },
                    shape = RoundedCornerShape(ClarityRadius.r10.dp),
                ) {
                    ClarityIconView(icon = ClarityIcon.NavSpaces, size = 15.dp, tint = colors.accent)
                    Spacer(Modifier.width(6.dp))
                    Text(text = ClarityStrings.spacesOpenInSpace, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold), color = colors.accent)
                }
            }

            when {
                docTarget != null && docTarget.kind == DocumentKind.MEMO -> {
                    Button(
                        onClick = { onOpenDocument(docTarget) },
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.textOnAccent,
                        ),
                        shape = RoundedCornerShape(ClarityRadius.r10.dp),
                    ) {
                        ClarityIconView(icon = ClarityIcon.DocPopOut, size = 16.dp, tint = colors.textOnAccent)
                        Spacer(Modifier.width(8.dp))
                        Text(text = ClarityStrings.feedOpenMemo, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
                    }
                    if (externalUrl != null) {
                        OutlinedButton(
                            onClick = { onOpenInBrowser(externalUrl) },
                            shape = RoundedCornerShape(ClarityRadius.r10.dp),
                        ) {
                            ClarityIconView(icon = ClarityIcon.MessageExternalLink, size = 15.dp, tint = colors.textPrimary)
                            Spacer(Modifier.width(6.dp))
                            Text(text = ClarityStrings.feedOpenInBrowserAction, style = type.bodySmall, color = colors.textPrimary)
                        }
                    }
                }
                docTarget != null && docTarget.kind == DocumentKind.WHITEBOARD -> {
                    Button(
                        onClick = { onOpenDocument(docTarget) },
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.textOnAccent,
                        ),
                        shape = RoundedCornerShape(ClarityRadius.r10.dp),
                    ) {
                        ClarityIconView(icon = ClarityIcon.DocWhiteboard, size = 16.dp, tint = colors.textOnAccent)
                        Spacer(Modifier.width(8.dp))
                        Text(text = ClarityStrings.feedOpenWhiteboard, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
                    }
                    if (externalUrl != null) {
                        OutlinedButton(
                            onClick = { onOpenInBrowser(externalUrl) },
                            shape = RoundedCornerShape(ClarityRadius.r10.dp),
                        ) {
                            ClarityIconView(icon = ClarityIcon.MessageExternalLink, size = 15.dp, tint = colors.textPrimary)
                            Spacer(Modifier.width(6.dp))
                            Text(text = ClarityStrings.feedOpenInBrowserAction, style = type.bodySmall, color = colors.textPrimary)
                        }
                    }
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
                    Button(
                        onClick = { onOpenDocument(docTarget) },
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.textOnAccent,
                        ),
                        shape = RoundedCornerShape(ClarityRadius.r10.dp),
                    ) {
                        ClarityIconView(icon = officeIcon, size = 16.dp, tint = colors.textOnAccent)
                        Spacer(Modifier.width(8.dp))
                        Text(text = ClarityStrings.officeOpenDocument, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
                    }
                    if (externalUrl != null) {
                        OutlinedButton(
                            onClick = { onOpenInBrowser(externalUrl) },
                            shape = RoundedCornerShape(ClarityRadius.r10.dp),
                        ) {
                            ClarityIconView(icon = ClarityIcon.MessageExternalLink, size = 15.dp, tint = colors.textPrimary)
                            Spacer(Modifier.width(6.dp))
                            Text(text = ClarityStrings.feedOpenInBrowserAction, style = type.bodySmall, color = colors.textPrimary)
                        }
                    }
                }
                docTarget != null && docTarget.kind == DocumentKind.PDF -> {
                    Button(
                        onClick = { onOpenDocument(docTarget) },
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.textOnAccent,
                        ),
                        shape = RoundedCornerShape(ClarityRadius.r10.dp),
                    ) {
                        ClarityIconView(icon = ClarityIcon.ComposerFile, size = 16.dp, tint = colors.textOnAccent)
                        Spacer(Modifier.width(8.dp))
                        Text(text = ClarityStrings.pdfOpenDocument, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
                    }
                    if (externalUrl != null) {
                        OutlinedButton(
                            onClick = { onOpenInBrowser(externalUrl) },
                            shape = RoundedCornerShape(ClarityRadius.r10.dp),
                        ) {
                            ClarityIconView(icon = ClarityIcon.MessageExternalLink, size = 15.dp, tint = colors.textPrimary)
                            Spacer(Modifier.width(6.dp))
                            Text(text = ClarityStrings.feedOpenInBrowserAction, style = type.bodySmall, color = colors.textPrimary)
                        }
                    }
                }
                chatRoomId != null -> {
                    Button(
                        onClick = { onOpenChat(chatRoomId) },
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.textOnAccent,
                        ),
                        shape = RoundedCornerShape(ClarityRadius.r10.dp),
                    ) {
                        ClarityIconView(icon = ClarityIcon.NavChats, size = 16.dp, tint = colors.textOnAccent)
                        Spacer(Modifier.width(8.dp))
                        Text(text = ClarityStrings.feedOpenChat, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
                    }
                }
                externalUrl != null -> {
                    Button(
                        onClick = {
                            onOpenInBrowser(externalUrl)
                            // Note: onOpenInBrowser handles mark-read + Custom Tabs launch
                        },
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.accent,
                            contentColor = colors.textOnAccent,
                        ),
                        shape = RoundedCornerShape(ClarityRadius.r10.dp),
                    ) {
                        ClarityIconView(icon = ClarityIcon.MessageExternalLink, size = 16.dp, tint = colors.textOnAccent)
                        Spacer(Modifier.width(8.dp))
                        Text(text = ClarityStrings.feedOpenInBrowserAction, style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold))
                    }
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        // Utility Row: Mark as unread/read + Copy link (48 dp minimum touch targets)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .minimumInteractiveComponentSize()
                    .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                    .clickable(onClick = onToggleRead)
                    .padding(horizontal = 8.dp, vertical = 8.dp),
            ) {
                ClarityIconView(
                    icon = if (item.isRead) ClarityIcon.NavActivity else ClarityIcon.ActionCheck,
                    size = 16.dp,
                    tint = colors.accent,
                )
                Text(
                    text = if (item.isRead) ClarityStrings.feedMarkUnread else ClarityStrings.feedMarkRead,
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.accent,
                )
            }

            if (externalUrl != null) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier
                        .minimumInteractiveComponentSize()
                        .clip(RoundedCornerShape(ClarityRadius.r6.dp))
                        .clickable {
                            clipboard.setText(AnnotatedString(externalUrl))
                            copiedLink = true
                        }
                        .padding(horizontal = 8.dp, vertical = 8.dp),
                ) {
                    ClarityIconView(
                        icon = if (copiedLink) ClarityIcon.ActionCheck else ClarityIcon.MessageLink,
                        size = 16.dp,
                        tint = if (copiedLink) colors.success else colors.textSecondary,
                    )
                    Text(
                        text = if (copiedLink) "Copied" else ClarityStrings.feedCopyLink,
                        style = type.caption.copy(fontWeight = FontWeight.Medium),
                        color = if (copiedLink) colors.success else colors.textSecondary,
                    )
                }
            }
        }
    }
}

internal fun notificationKindLabel(item: FfiAlkemioNotificationItem): String {
    val docTarget = item.documentTarget
    return when {
        docTarget?.kind == DocumentKind.MEMO -> ClarityStrings.feedKindMemo
        docTarget?.kind == DocumentKind.WHITEBOARD -> ClarityStrings.feedKindWhiteboard
        docTarget?.kind == DocumentKind.OFFICE_SHEET -> ClarityStrings.officeTypeSheet
        docTarget?.kind == DocumentKind.OFFICE_SLIDES -> ClarityStrings.officeTypeSlides
        docTarget?.kind == DocumentKind.OFFICE_DRAWING -> ClarityStrings.officeTypeDrawing
        docTarget?.kind == DocumentKind.OFFICE_TEXT -> ClarityStrings.officeTypeText
        docTarget?.kind == DocumentKind.PDF -> ClarityStrings.pdfKindLabel
        item.kind.contains("invit", ignoreCase = true) || item.category.contains("invit", ignoreCase = true) ->
            ClarityStrings.feedKindInvitation
        item.kind.contains("mention", ignoreCase = true) || item.category.contains("mention", ignoreCase = true) ->
            ClarityStrings.feedKindMention
        item.category.contains("space", ignoreCase = true) || item.category.contains("post", ignoreCase = true) ->
            ClarityStrings.feedKindSpace
        else -> ClarityStrings.feedKindUpdate
    }
}

/** Validates that a notification URL is a safe `http://` or `https://` URL before offering Copy Link or Browser open. */
internal fun isSafeHttpUrl(rawUrl: String?): Boolean {
    val trimmed = rawUrl?.trim()?.takeIf { it.isNotEmpty() } ?: return false
    val uri = runCatching { URI(trimmed) }.getOrNull() ?: return false
    val scheme = uri.scheme?.lowercase() ?: return false
    return (scheme == "https" || scheme == "http") && !uri.host.isNullOrBlank()
}
