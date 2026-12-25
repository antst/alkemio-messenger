package io.alkem.messenger.ui.inspector

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.InspectorMode
import io.alkem.messenger.core.displayBodyPlain
import io.alkem.messenger.core.resolveDirectPeerPresence
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityProseKeyboardOptions
import io.alkem.messenger.design.ClaritySearchKeyboardOptions
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.formatCompactTimestamp
import io.alkem.messenger.design.formatMessageTime
import io.alkem.messenger.platform.MediaFileHelper
import io.alkem.messenger.ui.timeline.ClarityRichBlockView
import io.alkem.messenger.ui.timeline.LinkifiedText
import io.alkem.messenger.ui.timeline.TIMELINE_KEYBOARD_DISMISS_DISTANCE_DP
import io.alkem.messenger.ui.timeline.TIMELINE_KEYBOARD_DISMISS_VELOCITY_DP_PER_SEC
import io.alkem.messenger.ui.timeline.TimelineUpwardScrollDismissState
import io.alkem.messenger.ui.timeline.computeTimelineViewportResizeScrollDeltaPx
import io.alkem.messenger.ui.timeline.openSafeBrowserUrl
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiRoomSummary
import uniffi.alkemio_ffi.FfiSharedContentKind

@Composable
fun InspectorPanel(
    uiState: AlkemioUiState,
    showCloseButton: Boolean,
    onClose: () -> Unit,
    onTogglePinned: (FfiRoomSummary) -> Unit,
    onToggleMuted: (FfiRoomSummary) -> Unit,
    onToggleArchived: (FfiRoomSummary) -> Unit,
    onLeaveRoom: (FfiRoomSummary) -> Unit,
    onThreadTextChanged: (String) -> Unit,
    onSendThreadReply: () -> Unit,
    onSearchInRoom: (String) -> Unit,
    onJumpToMessage: (String) -> Unit,
    onOpenLink: ((String) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    when (uiState.inspectorMode) {
        InspectorMode.None -> {}
        InspectorMode.RoomInfo -> {
            val room = uiState.selectedRoom ?: return
            RoomInfoInspector(
                room = room,
                uiState = uiState,
                showCloseButton = showCloseButton,
                onClose = onClose,
                onTogglePinned = onTogglePinned,
                onToggleMuted = onToggleMuted,
                onToggleArchived = onToggleArchived,
                onLeaveRoom = onLeaveRoom,
                onJumpToMessage = onJumpToMessage,
                onOpenLink = onOpenLink,
                modifier = modifier,
            )
        }
        is InspectorMode.Thread -> {
            ThreadInspector(
                uiState = uiState,
                showCloseButton = showCloseButton,
                onClose = onClose,
                onThreadTextChanged = onThreadTextChanged,
                onSendThreadReply = onSendThreadReply,
                onOpenLink = onOpenLink,
                modifier = modifier,
            )
        }
        InspectorMode.Search -> {
            InChatSearchInspector(
                uiState = uiState,
                showCloseButton = showCloseButton,
                onClose = onClose,
                onSearchInRoom = onSearchInRoom,
                onJumpToMessage = onJumpToMessage,
                modifier = modifier,
            )
        }
    }
}

@Composable
private fun RoomInfoInspector(
    room: FfiRoomSummary,
    uiState: AlkemioUiState,
    showCloseButton: Boolean,
    onClose: () -> Unit,
    onTogglePinned: (FfiRoomSummary) -> Unit,
    onToggleMuted: (FfiRoomSummary) -> Unit,
    onToggleArchived: (FfiRoomSummary) -> Unit,
    onLeaveRoom: (FfiRoomSummary) -> Unit,
    onJumpToMessage: (String) -> Unit,
    onOpenLink: ((String) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    var selectedSharedTab by rememberSaveable { mutableStateOf(FfiSharedContentKind.MEDIA) }
    var confirmLeave by remember { mutableStateOf(false) }

    val sharedItems = when (selectedSharedTab) {
        FfiSharedContentKind.MEDIA -> uiState.sharedMediaItems
        FfiSharedContentKind.FILES -> uiState.sharedFileItems
        FfiSharedContentKind.LINKS -> uiState.sharedLinkItems
    }

    LazyColumn(
        contentPadding = PaddingValues(ClaritySpace.s16.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
        modifier = modifier.fillMaxWidth(),
    ) {
        item(key = "header") {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    text = if (room.kind == FfiRoomKind.DIRECT) {
                        ClarityStrings.inspectorContactInfo
                    } else {
                        ClarityStrings.inspectorGroupInfo
                    },
                    style = type.title,
                    color = colors.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                if (showCloseButton) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(40.dp)
                            .clip(CircleShape)
                            .clickable(onClick = onClose),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.ActionClose,
                            size = 16.dp,
                            tint = colors.textSecondary,
                            contentDescription = ClarityStrings.inspectorClose,
                        )
                    }
                }
            }
        }

        item(key = "identity") {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                val identityPresence = resolveDirectPeerPresence(room, uiState.actorPresenceById)
                ClarityAvatar(
                    monogram = room.avatarMonogram,
                    colorIndex = room.avatarColorIndex,
                    size = 72.dp,
                    localImagePath = room.avatarMxc?.let { uiState.mediaPathCache[it] },
                    presence = identityPresence,
                    presenceBorderColor = colors.surfaceSidebar,
                )
                Text(
                    text = room.title,
                    style = type.title,
                    color = colors.textPrimary,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                if (!room.topic.isNullOrBlank()) {
                    Text(
                        text = room.topic!!,
                        style = type.secondary,
                        color = colors.textSecondary,
                    )
                }
            }
        }

        item(key = "actions") {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                InspectorActionRow(
                    icon = if (room.isPinned) ClarityIcon.ActionUnpin else ClarityIcon.ActionPin,
                    label = if (room.isPinned) ClarityStrings.inspectorUnpinChat else ClarityStrings.inspectorPinChat,
                    onClick = { onTogglePinned(room) },
                )
                InspectorActionRow(
                    icon = if (room.isMuted) ClarityIcon.ActionUnmute else ClarityIcon.ActionMute,
                    label = if (room.isMuted) "Unmute notifications" else "Mute notifications",
                    onClick = { onToggleMuted(room) },
                )
                InspectorActionRow(
                    icon = if (room.isArchived) ClarityIcon.ActionUnarchive else ClarityIcon.ActionArchive,
                    label = if (room.isArchived) ClarityStrings.inspectorUnarchiveChat else ClarityStrings.inspectorArchiveChat,
                    onClick = { onToggleArchived(room) },
                )
                if (room.kind == FfiRoomKind.GROUP) {
                    InspectorActionRow(
                        icon = ClarityIcon.StatusLogOut,
                        label = ClarityStrings.inspectorLeaveGroup,
                        isDanger = true,
                        onClick = { confirmLeave = true },
                    )
                }
            }
        }

        // Members Section
        if (uiState.roomMembers.isNotEmpty()) {
            item(key = "members-header") {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    HorizontalDivider(color = colors.separator)
                    Text(
                        text = ClarityStrings.inspectorPeopleCount.replace(
                            "{count}",
                            uiState.roomMembers.size.toString(),
                        ),
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textSecondary,
                    )
                }
            }
            items(uiState.roomMembers.take(8), key = { "member-${it.actorId}" }) { member ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    val memberPresence = if (member.isVirtualContributor) {
                        null
                    } else {
                        uiState.actorPresenceById[member.actorId]
                    }
                    ClarityAvatar(
                        monogram = member.avatarMonogram,
                        colorIndex = member.avatarColorIndex,
                        size = 34.dp,
                        localImagePath = member.avatarMxc?.let { uiState.mediaPathCache[it] },
                        presence = memberPresence,
                        presenceBorderColor = colors.surfaceSidebar,
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = member.displayName?.takeIf { it.isNotBlank() } ?: member.matrixUserId,
                            style = type.bodySmall,
                            color = colors.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = member.role.name.lowercase().replaceFirstChar { it.uppercase() },
                            style = type.badge,
                            color = colors.textSecondary,
                        )
                    }
                }
            }
        }

        // Shared Content Tabs (Media | Files | Links)
        item(key = "shared-tabs") {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                HorizontalDivider(color = colors.separator)
                Text(
                    text = ClarityStrings.inspectorShared,
                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.textSecondary,
                )
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    SharedTabChip(
                        label = "${ClarityStrings.inspectorSharedMedia} (${uiState.sharedContentCounts.mediaCount})",
                        selected = selectedSharedTab == FfiSharedContentKind.MEDIA,
                        onClick = { selectedSharedTab = FfiSharedContentKind.MEDIA },
                        modifier = Modifier.weight(1f),
                    )
                    SharedTabChip(
                        label = "${ClarityStrings.inspectorSharedFiles} (${uiState.sharedContentCounts.filesCount})",
                        selected = selectedSharedTab == FfiSharedContentKind.FILES,
                        onClick = { selectedSharedTab = FfiSharedContentKind.FILES },
                        modifier = Modifier.weight(1f),
                    )
                    SharedTabChip(
                        label = "${ClarityStrings.inspectorSharedLinks} (${uiState.sharedContentCounts.linksCount})",
                        selected = selectedSharedTab == FfiSharedContentKind.LINKS,
                        onClick = { selectedSharedTab = FfiSharedContentKind.LINKS },
                        modifier = Modifier.weight(1f),
                    )
                }
            }
        }

        if (sharedItems.isEmpty()) {
            item(key = "shared-empty") {
                val emptyText = when (selectedSharedTab) {
                    FfiSharedContentKind.MEDIA -> ClarityStrings.inspectorSharedEmptyMedia
                    FfiSharedContentKind.FILES -> ClarityStrings.inspectorSharedEmptyFiles
                    FfiSharedContentKind.LINKS -> ClarityStrings.inspectorSharedEmptyLinks
                }
                Text(
                    text = emptyText,
                    style = type.secondary,
                    color = colors.textSecondary,
                    modifier = Modifier.padding(vertical = 8.dp),
                )
            }
        } else {
            items(sharedItems, key = { "shared-${it.messageId}-${it.url ?: it.filename}" }) { shared ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                        .background(colors.surfaceRaised)
                        .clickable {
                            if (shared.kind == FfiSharedContentKind.LINKS && !shared.url.isNullOrBlank()) {
                                if (onOpenLink != null) {
                                    onOpenLink(shared.url!!)
                                } else {
                                    openSafeBrowserUrl(context, shared.url!!)
                                }
                            } else {
                                onJumpToMessage(shared.messageId)
                            }
                        }
                        .padding(horizontal = 10.dp, vertical = 9.dp),
                ) {
                    val icon = when (shared.kind) {
                        FfiSharedContentKind.MEDIA -> ClarityIcon.ComposerImage
                        FfiSharedContentKind.FILES -> if (shared.isVoiceNote) ClarityIcon.ComposerAudio else ClarityIcon.ComposerFile
                        FfiSharedContentKind.LINKS -> ClarityIcon.MessageLink
                    }
                    ClarityIconView(icon = icon, size = 18.dp, tint = colors.accent)
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = shared.filename ?: shared.urlDomain ?: shared.url ?: ClarityStrings.inspectorSharedLinkFallback,
                            style = type.bodySmall,
                            color = colors.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        val meta = listOfNotNull(
                            shared.senderName,
                            shared.sizeBytes?.let { MediaFileHelper.formatFileSize(it.toLong()) },
                            formatCompactTimestamp(shared.timestampMs),
                        ).joinToString(" · ")
                        Text(
                            text = meta,
                            style = type.badge,
                            color = colors.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Text(
                        text = ClarityStrings.inspectorSharedJump,
                        style = type.badge,
                        color = colors.accent,
                        modifier = Modifier
                            .clip(CircleShape)
                            .clickable { onJumpToMessage(shared.messageId) }
                            .padding(horizontal = 6.dp, vertical = 4.dp),
                    )
                }
            }
        }
    }

    if (confirmLeave) {
        AlertDialog(
            onDismissRequest = { confirmLeave = false },
            containerColor = colors.surfaceOverlay,
            title = { Text(ClarityStrings.inspectorLeaveGroup, style = type.title, color = colors.textPrimary) },
            text = { Text("You will stop receiving messages from ${room.title}.", style = type.bodySmall, color = colors.textSecondary) },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmLeave = false
                        onLeaveRoom(room)
                    },
                ) {
                    Text(ClarityStrings.inspectorLeaveGroup, color = colors.danger, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmLeave = false }) {
                    Text(ClarityStrings.signinCancel, color = colors.textSecondary)
                }
            },
        )
    }
}

@Composable
private fun ThreadInspector(
    uiState: AlkemioUiState,
    showCloseButton: Boolean,
    onClose: () -> Unit,
    onThreadTextChanged: (String) -> Unit,
    onSendThreadReply: () -> Unit,
    onOpenLink: ((String) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val context = LocalContext.current
    val effectiveOpenLink: (String) -> Unit = onOpenLink ?: { openSafeBrowserUrl(context, it) }
    val root = uiState.activeThreadRoot

    Column(
        modifier = modifier
            .fillMaxWidth()
            .heightIn(min = 380.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s16.dp, vertical = 12.dp),
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(text = ClarityStrings.inspectorThread, style = type.title, color = colors.textPrimary)
                val count = uiState.threadReplies.size
                val chatName = uiState.selectedRoom?.title.orEmpty()
                val sub = if (count == 1) {
                    ClarityStrings.threadSubtitleOne.replace("{chat}", chatName)
                } else {
                    ClarityStrings.threadSubtitleMany
                        .replace("{chat}", chatName)
                        .replace("{count}", count.toString())
                }
                Text(text = sub, style = type.caption, color = colors.textSecondary, maxLines = 1)
            }
            if (showCloseButton) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onClose),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionClose,
                        size = 16.dp,
                        tint = colors.textSecondary,
                        contentDescription = ClarityStrings.inspectorClose,
                    )
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        if (root != null) {
            Column(
                verticalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surfaceRaised)
                    .padding(ClaritySpace.s16.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    val isGroupRoom = uiState.selectedRoom?.kind == FfiRoomKind.GROUP
                    val rootPresence = if (isGroupRoom &&
                        root.senderId != uiState.myProfile?.id &&
                        !root.senderIsVirtualContributor
                    ) {
                        uiState.actorPresenceById[root.senderId]
                    } else {
                        null
                    }
                    ClarityAvatar(
                        monogram = root.senderAvatarMonogram,
                        colorIndex = root.senderAvatarColorIndex,
                        size = 26.dp,
                        localImagePath = root.senderAvatarMxc?.let { uiState.mediaPathCache[it] },
                        presence = rootPresence,
                        presenceBorderColor = colors.surfaceRaised,
                    )
                    Text(
                        text = root.senderName ?: ClarityStrings.headerUnknownPerson,
                        style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.textPrimary,
                    )
                    Text(
                        text = formatMessageTime(root.timestampMs),
                        style = type.badge,
                        color = colors.textSecondary,
                    )
                }
                val rootBlocks = root.displayRichBlocks.ifEmpty { root.richBlocks }
                if (rootBlocks.isNotEmpty()) {
                    rootBlocks.forEach { block ->
                        ClarityRichBlockView(
                            block = block,
                            isInsideOwnPanel = false,
                            textStyle = type.bodySmall,
                            onOpenLink = effectiveOpenLink,
                        )
                    }
                } else {
                    LinkifiedText(
                        text = root.displayBodyPlain(),
                        style = type.bodySmall,
                        color = colors.textPrimary,
                        onOpenLink = effectiveOpenLink,
                    )
                }
            }
            HorizontalDivider(color = colors.separator)
        }

        var threadComposerFocused by remember(root?.id) { mutableStateOf(false) }

        if (uiState.isLoadingThread && uiState.threadReplies.isEmpty()) {
            Box(contentAlignment = Alignment.Center, modifier = Modifier.weight(1f).fillMaxWidth()) {
                CircularProgressIndicator(color = colors.accent, strokeWidth = 2.dp, modifier = Modifier.size(22.dp))
            }
        } else if (uiState.threadReplies.isEmpty()) {
            Box(contentAlignment = Alignment.Center, modifier = Modifier.weight(1f).fillMaxWidth().padding(20.dp)) {
                Text(text = ClarityStrings.inspectorNoReplies, style = type.secondary, color = colors.textSecondary)
            }
        } else {
            val threadListState = rememberLazyListState()
            val density = LocalDensity.current
            val focusManager = LocalFocusManager.current
            val keyboardController = LocalSoftwareKeyboardController.current
            val imeInsets = WindowInsets.ime
            var threadViewportHeightPx by remember { mutableIntStateOf(0) }
            var threadPinnedToBottom by remember(root?.id) { mutableStateOf(true) }
            var threadProgrammaticScroll by remember(root?.id) { mutableStateOf(false) }
            val latestThreadComposerFocused by rememberUpdatedState(threadComposerFocused)
            val latestThreadReplyCount by rememberUpdatedState(uiState.threadReplies.size)

            val threadAtBottom by remember {
                derivedStateOf {
                    val info = threadListState.layoutInfo
                    val total = info.totalItemsCount
                    total <= 1 || (info.visibleItemsInfo.lastOrNull()?.index ?: 0) >= total - 2
                }
            }
            val threadDismissState = remember(density) {
                TimelineUpwardScrollDismissState(
                    distanceThresholdPx = with(density) { TIMELINE_KEYBOARD_DISMISS_DISTANCE_DP.dp.toPx() },
                    velocityThresholdPxPerSec = with(density) { TIMELINE_KEYBOARD_DISMISS_VELOCITY_DP_PER_SEC.dp.toPx() },
                )
            }
            val threadDismissConnection = remember(threadDismissState, focusManager, keyboardController, imeInsets, density) {
                object : NestedScrollConnection {
                    private fun isThreadKeyboardOrComposerActive(): Boolean =
                        imeInsets.getBottom(density) > 0 || latestThreadComposerFocused

                    override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                        if (source == NestedScrollSource.UserInput &&
                            isThreadKeyboardOrComposerActive() &&
                            threadDismissState.onUserScrollDelta(available.y)
                        ) {
                            focusManager.clearFocus()
                            keyboardController?.hide()
                        }
                        return Offset.Zero
                    }

                    override suspend fun onPreFling(available: Velocity): Velocity {
                        if (isThreadKeyboardOrComposerActive() && threadDismissState.onUserPreFling(available.y)) {
                            focusManager.clearFocus()
                            keyboardController?.hide()
                        }
                        return Velocity.Zero
                    }

                    override suspend fun onPostFling(consumed: Velocity, available: Velocity): Velocity {
                        threadDismissState.resetGesture()
                        return Velocity.Zero
                    }
                }
            }

            LaunchedEffect(threadListState, root?.id) {
                snapshotFlow { threadListState.isScrollInProgress to threadAtBottom }
                    .collect { (scrolling, atBottom) ->
                        if (!scrolling) threadDismissState.resetGesture()
                        if (!threadProgrammaticScroll && (scrolling || atBottom)) {
                            threadPinnedToBottom = atBottom
                        }
                    }
            }

            LaunchedEffect(root?.id) {
                var lastHeight = threadViewportHeightPx
                snapshotFlow { threadViewportHeightPx }.collect { cur ->
                    val prev = lastHeight
                    lastHeight = cur
                    if (latestThreadReplyCount == 0 || prev <= 0 || cur <= 0 || prev == cur) return@collect
                    val isUserScrolling = threadListState.isScrollInProgress && !threadProgrammaticScroll
                    val deltaPx = computeTimelineViewportResizeScrollDeltaPx(
                        previousHeightPx = prev,
                        currentHeightPx = cur,
                        wasPinnedToBottom = threadPinnedToBottom,
                        isUserScrolling = isUserScrolling,
                        isJumpingToMessage = false,
                    )
                    if (deltaPx > 0f) {
                        threadProgrammaticScroll = true
                        try {
                            threadListState.scrollBy(deltaPx)
                        } finally {
                            threadProgrammaticScroll = false
                        }
                    }
                }
            }

            LazyColumn(
                state = threadListState,
                contentPadding = PaddingValues(ClaritySpace.s16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .onSizeChanged { threadViewportHeightPx = it.height }
                    .nestedScroll(threadDismissConnection),
            ) {
                items(uiState.threadReplies, key = { it.id }) { reply ->
                    Row(
                        verticalAlignment = Alignment.Top,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        val isGroupRoom = uiState.selectedRoom?.kind == FfiRoomKind.GROUP
                        val replyPresence = if (isGroupRoom &&
                            reply.senderId != uiState.myProfile?.id &&
                            !reply.senderIsVirtualContributor
                        ) {
                            uiState.actorPresenceById[reply.senderId]
                        } else {
                            null
                        }
                        ClarityAvatar(
                            monogram = reply.senderAvatarMonogram,
                            colorIndex = reply.senderAvatarColorIndex,
                            size = 30.dp,
                            localImagePath = reply.senderAvatarMxc?.let { uiState.mediaPathCache[it] },
                            presence = replyPresence,
                            presenceBorderColor = colors.surfaceSidebar,
                        )
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp), modifier = Modifier.weight(1f)) {
                            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text(
                                    text = reply.senderName ?: ClarityStrings.headerUnknownPerson,
                                    style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                    color = colors.textPrimary,
                                )
                                Text(
                                    text = formatMessageTime(reply.timestampMs),
                                    style = type.badge,
                                    color = colors.textSecondary,
                                )
                            }
                            val replyBlocks = reply.displayRichBlocks.ifEmpty { reply.richBlocks }
                            if (replyBlocks.isNotEmpty()) {
                                replyBlocks.forEach { block ->
                                    ClarityRichBlockView(
                                        block = block,
                                        isInsideOwnPanel = false,
                                        textStyle = type.bodySmall,
                                        onOpenLink = effectiveOpenLink,
                                    )
                                }
                            } else {
                                LinkifiedText(
                                    text = reply.displayBodyPlain(),
                                    style = type.bodySmall,
                                    color = colors.textPrimary,
                                    onOpenLink = effectiveOpenLink,
                                )
                            }
                        }
                    }
                }
            }
        }

        HorizontalDivider(color = colors.separator)

        Row(
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .imePadding()
                .padding(12.dp),
        ) {
            Box(
                modifier = Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(ClarityRadius.r20.dp))
                    .background(colors.surfaceRaised)
                    .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r20.dp))
                    .padding(horizontal = 12.dp, vertical = 9.dp),
            ) {
                if (uiState.threadComposerText.isEmpty()) {
                    Text(
                        text = ClarityStrings.threadReplyPlaceholder,
                        style = type.bodySmall,
                        color = colors.textSecondary,
                    )
                }
                BasicTextField(
                    value = uiState.threadComposerText,
                    onValueChange = onThreadTextChanged,
                    maxLines = 4,
                    textStyle = type.bodySmall.copy(color = colors.textPrimary),
                    cursorBrush = SolidColor(colors.accent),
                    keyboardOptions = ClarityProseKeyboardOptions,
                    modifier = Modifier
                        .fillMaxWidth()
                        .onFocusChanged { threadComposerFocused = it.isFocused },
                )
            }
            val canSend = uiState.threadComposerText.isNotBlank() && !uiState.isSendingCurrentThread
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(40.dp)
                    .clip(CircleShape)
                    .background(if (canSend) colors.accent else colors.surfaceRaised)
                    .clickable(enabled = canSend, onClick = onSendThreadReply),
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ComposerSend,
                    size = 16.dp,
                    tint = if (canSend) colors.textOnAccent else colors.textTertiary,
                    contentDescription = ClarityStrings.a11ySendMessage,
                )
            }
        }
    }
}

@Composable
private fun InChatSearchInspector(
    uiState: AlkemioUiState,
    showCloseButton: Boolean,
    onClose: () -> Unit,
    onSearchInRoom: (String) -> Unit,
    onJumpToMessage: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography

    Column(
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = modifier
            .fillMaxWidth()
            .heightIn(min = 340.dp)
            .padding(ClaritySpace.s16.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Text(
                text = ClarityStrings.headerSearchInChat,
                style = type.title,
                color = colors.textPrimary,
                modifier = Modifier.weight(1f),
            )
            if (showCloseButton) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onClose),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.ActionClose,
                        size = 16.dp,
                        tint = colors.textSecondary,
                        contentDescription = ClarityStrings.inspectorClose,
                    )
                }
            }
        }

        OutlinedTextField(
            value = uiState.roomSearchQuery,
            onValueChange = onSearchInRoom,
            placeholder = { Text(ClarityStrings.headerSearchInChat) },
            singleLine = true,
            keyboardOptions = ClaritySearchKeyboardOptions,
            modifier = Modifier.fillMaxWidth(),
        )

        if (uiState.isSearchingRoom) {
            Box(contentAlignment = Alignment.Center, modifier = Modifier.fillMaxWidth().padding(16.dp)) {
                CircularProgressIndicator(color = colors.accent, strokeWidth = 2.dp, modifier = Modifier.size(20.dp))
            }
        } else if (uiState.roomSearchQuery.isNotBlank() && uiState.roomSearchHits.isEmpty()) {
            Text(
                text = "No matching messages",
                style = type.secondary,
                color = colors.textSecondary,
                modifier = Modifier.padding(vertical = 8.dp),
            )
        } else {
            LazyColumn(
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxSize(),
            ) {
                items(uiState.roomSearchHits, key = { it.message.id }) { hit ->
                    Column(
                        verticalArrangement = Arrangement.spacedBy(3.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                            .background(colors.surfaceRaised)
                            .clickable { onJumpToMessage(hit.message.id) }
                            .padding(12.dp),
                    ) {
                        Row(
                            horizontalArrangement = Arrangement.SpaceBetween,
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Text(
                                text = hit.message.senderName ?: ClarityStrings.headerUnknownPerson,
                                style = type.caption.copy(fontWeight = FontWeight.SemiBold),
                                color = colors.accent,
                            )
                            Text(
                                text = formatCompactTimestamp(hit.message.timestampMs),
                                style = type.badge,
                                color = colors.textSecondary,
                            )
                        }
                        Text(
                            text = hit.message.displayBodyPlain(),
                            style = type.bodySmall,
                            color = colors.textPrimary,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SharedTabChip(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
            .background(if (selected) colors.surfaceSelected else colors.surfaceRaised)
            .border(1.dp, if (selected) colors.accent else colors.separator, RoundedCornerShape(ClarityRadius.r10.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 6.dp, vertical = 7.dp),
    ) {
        Text(
            text = label,
            style = ClarityTheme.typography.badge,
            color = if (selected) colors.accent else colors.textSecondary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun InspectorActionRow(
    icon: ClarityIcon,
    label: String,
    isDanger: Boolean = false,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val tint = if (isDanger) colors.danger else colors.accent
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
            .background(colors.surfaceRaised)
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 12.dp),
    ) {
        ClarityIconView(icon = icon, size = 18.dp, tint = tint)
        Text(
            text = label,
            style = ClarityTheme.typography.bodySmall,
            color = if (isDanger) colors.danger else colors.textPrimary,
        )
    }
}
