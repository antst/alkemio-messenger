package io.alkem.messenger.ui.chats

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.FolderEditorTarget
import io.alkem.messenger.core.resolveDirectPeerPresence
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityColors
import io.alkem.messenger.design.ClarityCountBadge
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClaritySearchKeyboardOptions
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.design.formatCompactTimestamp
import io.alkem.messenger.ui.ClarityBreakpoint
import uniffi.alkemio_ffi.FfiChatFolder
import uniffi.alkemio_ffi.FfiChatFolderKind
import uniffi.alkemio_ffi.FfiChatFolderSummary
import uniffi.alkemio_ffi.FfiPresenceState
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiRoomSummary

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChatListPane(
    uiState: AlkemioUiState,
    breakpoint: ClarityBreakpoint,
    listState: LazyListState = rememberLazyListState(),
    onSelectRoom: (String) -> Unit,
    onSelectFolder: (String) -> Unit,
    onReorderFolders: (movingId: String, targetId: String) -> Unit,
    onOpenNewChat: () -> Unit,
    onOpenFolderEditor: (FolderEditorTarget) -> Unit,
    onSearchQueryChanged: (String) -> Unit,
    onSetPinned: (roomId: String, pinned: Boolean) -> Unit,
    onSetMuted: (roomId: String, muted: Boolean) -> Unit,
    onSetArchived: (roomId: String, archived: Boolean) -> Unit,
    onSetMarkedUnread: (roomId: String, markedUnread: Boolean) -> Unit,
    onRequestAvatarMedia: (String?) -> Unit,
    onOpenProfile: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val haptic = LocalHapticFeedback.current

    var showReorderFoldersSheet by remember { mutableStateOf(false) }
    var actionSheetRoom by remember { mutableStateOf<FfiRoomSummary?>(null) }

    val bgColor = if (breakpoint.isCompact) colors.surfaceCanvas else colors.surfaceSidebar

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(bgColor),
    ) {
        // Header: On Compact phone -> own avatar + "Chats" (no bell — Activity is in bottom bar!)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(ClaritySpace.s8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(
                    horizontal = ClaritySpace.s16.dp,
                    vertical = if (breakpoint.isCompact) 8.dp else 10.dp,
                ),
        ) {
            if (breakpoint.isCompact) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(44.dp)
                        .clip(CircleShape)
                        .clickable(onClick = onOpenProfile)
                        .semantics { contentDescription = ClarityStrings.a11yEditProfile },
                ) {
                    ClarityAvatar(
                        monogram = uiState.myProfile?.avatarMonogram ?: "ME",
                        colorIndex = uiState.myProfile?.avatarColorIndex ?: 0u,
                        size = 34.dp,
                        localImagePath = uiState.myProfile?.avatarMxcUri?.let { uiState.mediaPathCache[it] },
                        presenceBorderColor = bgColor,
                    )
                }
            }

            Text(
                text = ClarityStrings.navChats,
                style = if (breakpoint.isCompact) type.display else type.title,
                color = colors.textPrimary,
                modifier = Modifier.weight(1f),
            )

            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .clickable { showReorderFoldersSheet = true }
                    .semantics { contentDescription = "Reorder folders" },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionFilter,
                    size = 18.dp,
                    tint = colors.textSecondary,
                )
            }

            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .clickable(onClick = onOpenNewChat)
                    .semantics { contentDescription = ClarityStrings.chatlistNewChat },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionNewChat,
                    size = 19.dp,
                    tint = colors.accent,
                )
            }
        }

        // Search Bar
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = ClaritySpace.s16.dp)
                .padding(bottom = 8.dp)
                .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                .background(colors.surfaceRaised)
                .padding(horizontal = 12.dp, vertical = 9.dp),
        ) {
            ClarityIconView(
                icon = ClarityIcon.ActionSearch,
                size = 15.dp,
                tint = colors.textTertiary,
            )
            Box(modifier = Modifier.weight(1f)) {
                if (uiState.chatListSearchQuery.isEmpty()) {
                    Text(
                        text = ClarityStrings.chatlistSearchPlaceholder,
                        style = type.bodySmall,
                        color = colors.textSecondary,
                    )
                }
                BasicTextField(
                    value = uiState.chatListSearchQuery,
                    onValueChange = onSearchQueryChanged,
                    singleLine = true,
                    textStyle = type.bodySmall.copy(color = colors.textPrimary),
                    cursorBrush = SolidColor(colors.accent),
                    keyboardOptions = ClaritySearchKeyboardOptions,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            if (uiState.chatListSearchQuery.isNotEmpty()) {
                ClarityIconView(
                    icon = ClarityIcon.ActionClose,
                    size = 14.dp,
                    tint = colors.textSecondary,
                    contentDescription = "Clear search",
                    modifier = Modifier.clickable { onSearchQueryChanged("") },
                )
            }
        }

        // Reorderable Folder Strip (direct long-press-and-drag across ALL built-in + custom folders)
        FolderStrip(
            folders = uiState.visibleChatFolders.ifEmpty { defaultFallbackFolders(uiState) },
            selectedFolderId = uiState.selectedFolderId,
            onSelectFolder = onSelectFolder,
            onCreateFolder = { onOpenFolderEditor(FolderEditorTarget.Create) },
            onReorderFolders = onReorderFolders,
            onLongPressWithoutDrag = {
                showReorderFoldersSheet = true
            },
        )

        HorizontalDivider(color = colors.separator, thickness = 1.dp)

        // Chat List
        val rooms = uiState.filteredRooms
        if (rooms.isEmpty()) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .fillMaxSize()
                    .padding(ClaritySpace.s24.dp),
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    ClarityIconView(
                        icon = ClarityIcon.NavChats,
                        size = 28.dp,
                        tint = colors.textTertiary,
                    )
                    Text(
                        text = emptyStateTitleForFolder(uiState.selectedFolderId),
                        style = type.rowTitle,
                        color = colors.textPrimary,
                    )
                }
            }
        } else {
            LazyColumn(
                state = listState,
                modifier = Modifier
                    .fillMaxSize()
                    .semantics { contentDescription = ClarityStrings.a11yChatList },
            ) {
                items(items = rooms, key = { it.id }) { room ->
                    LaunchedEffect(room.avatarMxc) {
                        if (!room.avatarMxc.isNullOrBlank()) {
                            onRequestAvatarMedia(room.avatarMxc)
                        }
                    }

                    val isSelected = !breakpoint.isCompact && uiState.selectedRoomId == room.id
                    val dmPresence = resolveDirectPeerPresence(room, uiState.actorPresenceById)
                    SwipeableChatRow(
                        room = room,
                        breakpoint = breakpoint,
                        isSelected = isSelected,
                        rowBgColor = bgColor,
                        avatarPath = room.avatarMxc?.let { uiState.mediaPathCache[it] },
                        peerPresence = dmPresence,
                        onClick = { onSelectRoom(room.id) },
                        onLongClick = {
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            actionSheetRoom = room
                        },
                        onSwipeReadToggle = {
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            val markUnread = room.unreadCount == 0u && !room.isMarkedUnread
                            onSetMarkedUnread(room.id, markUnread)
                        },
                        onSwipeMuteToggle = {
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            onSetMuted(room.id, !room.isMuted)
                        },
                    )
                }
            }
        }
    }

    // Reorder Folders Modal Sheet (supports reordering ALL folders: built-in + custom)
    if (showReorderFoldersSheet) {
        val folders = uiState.visibleChatFolders.ifEmpty { defaultFallbackFolders(uiState) }
        ModalBottomSheet(
            onDismissRequest = { showReorderFoldersSheet = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surfaceOverlay,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = ClaritySpace.s20.dp)
                    .padding(bottom = ClaritySpace.s24.dp),
            ) {
                Text(
                    text = "Reorder Folders",
                    style = type.title,
                    color = colors.textPrimary,
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    text = "Move any folder up or down to customize your bar.",
                    style = type.secondary,
                    color = colors.textSecondary,
                )
                Spacer(Modifier.height(ClaritySpace.s12.dp))

                LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    itemsIndexed(folders, key = { _, f -> f.folder.id }) { index, summary ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                                .background(colors.surfaceRaised)
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                        ) {
                            val emoji = summary.folder.iconEmoji
                            if (!emoji.isNullOrBlank()) {
                                Text(text = emoji, modifier = Modifier.padding(end = 6.dp))
                            }
                            Text(
                                text = folderDisplayTitle(summary.folder),
                                style = type.rowTitle,
                                color = colors.textPrimary,
                                modifier = Modifier.weight(1f),
                            )
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(36.dp)
                                    .clip(CircleShape)
                                    .clickable {
                                        showReorderFoldersSheet = false
                                        onOpenFolderEditor(FolderEditorTarget.Edit(summary))
                                    },
                            ) {
                                ClarityIconView(
                                    icon = ClarityIcon.MessageEdit,
                                    size = 15.dp,
                                    tint = colors.textSecondary,
                                    contentDescription = ClarityStrings.foldersEditFolder,
                                )
                            }
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(36.dp)
                                    .clip(CircleShape)
                                    .clickable(enabled = index > 0) {
                                        onReorderFolders(
                                            summary.folder.id,
                                            folders[index - 1].folder.id,
                                        )
                                    },
                            ) {
                                ClarityIconView(
                                    icon = ClarityIcon.ActionChevronUp,
                                    size = 18.dp,
                                    tint = if (index > 0) colors.accent else colors.textTertiary.copy(alpha = 0.35f),
                                    contentDescription = "Move up",
                                )
                            }
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(36.dp)
                                    .clip(CircleShape)
                                    .clickable(enabled = index < folders.lastIndex) {
                                        onReorderFolders(
                                            summary.folder.id,
                                            folders[index + 1].folder.id,
                                        )
                                    },
                            ) {
                                ClarityIconView(
                                    icon = ClarityIcon.ActionChevronDown,
                                    size = 18.dp,
                                    tint = if (index < folders.lastIndex) colors.accent else colors.textTertiary.copy(alpha = 0.35f),
                                    contentDescription = "Move down",
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    // Room Actions Bottom Sheet (Pin, Mute, Read/Unread, Archive)
    actionSheetRoom?.let { room ->
        ModalBottomSheet(
            onDismissRequest = { actionSheetRoom = null },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = colors.surfaceOverlay,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = ClaritySpace.s20.dp)
                    .padding(bottom = ClaritySpace.s24.dp),
            ) {
                Text(
                    text = room.title,
                    style = type.title,
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(ClaritySpace.s12.dp))

                val isUnread = room.unreadCount > 0u || room.isMarkedUnread
                ChatActionSheetRow(
                    icon = ClarityIcon.ActionCheckDouble,
                    label = if (isUnread) "Mark as Read" else "Mark as Unread",
                ) {
                    actionSheetRoom = null
                    onSetMarkedUnread(room.id, !isUnread)
                }
                ChatActionSheetRow(
                    icon = if (room.isPinned) ClarityIcon.ActionUnpin else ClarityIcon.ActionPin,
                    label = if (room.isPinned) ClarityStrings.inspectorUnpinChat else ClarityStrings.inspectorPinChat,
                ) {
                    actionSheetRoom = null
                    onSetPinned(room.id, !room.isPinned)
                }
                ChatActionSheetRow(
                    icon = if (room.isMuted) ClarityIcon.ActionUnmute else ClarityIcon.ActionMute,
                    label = if (room.isMuted) "Unmute" else "Mute",
                ) {
                    actionSheetRoom = null
                    onSetMuted(room.id, !room.isMuted)
                }
                ChatActionSheetRow(
                    icon = if (room.isArchived) ClarityIcon.ActionUnarchive else ClarityIcon.ActionArchive,
                    label = if (room.isArchived) ClarityStrings.inspectorUnarchiveChat else ClarityStrings.inspectorArchiveChat,
                ) {
                    actionSheetRoom = null
                    onSetArchived(room.id, !room.isArchived)
                }
            }
        }
    }
}

@Composable
private fun ChatActionSheetRow(
    icon: ClarityIcon,
    label: String,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 13.dp),
    ) {
        ClarityIconView(icon = icon, size = 18.dp, tint = colors.accent)
        Text(text = label, style = ClarityTheme.typography.body, color = colors.textPrimary)
    }
}

/**
 * Resolves the target folder pill ID during a direct horizontal long-press-and-drag reorder
 * across ALL folder pills (built-in `All`/`Unread`/`People`/`Groups` and custom folders).
 * Returns `null` while the dragged pill's center remains inside its own starting bounds.
 */
internal fun resolveFolderDropTargetId(
    orderedIds: List<String>,
    boundsById: Map<String, Pair<Float, Float>>,
    draggingId: String,
    pointerCenterX: Float,
): String? {
    val dragBounds = boundsById[draggingId]
    if (dragBounds != null && pointerCenterX in dragBounds.first..dragBounds.second) {
        return null
    }
    // Direct hit inside another pill's horizontal span
    orderedIds.firstOrNull { id ->
        if (id == draggingId) return@firstOrNull false
        val b = boundsById[id] ?: return@firstOrNull false
        pointerCenterX in b.first..b.second
    }?.let { return it }

    // Between pills or beyond strip edges: pick the nearest non-dragging pill on the dragged side
    val draggingCenter = dragBounds?.let { (it.first + it.second) * 0.5f }
    val candidates = orderedIds.mapNotNull { id ->
        if (id == draggingId) return@mapNotNull null
        val b = boundsById[id] ?: return@mapNotNull null
        val center = (b.first + b.second) * 0.5f
        if (draggingCenter != null) {
            if (pointerCenterX < draggingCenter && center >= draggingCenter) return@mapNotNull null
            if (pointerCenterX > draggingCenter && center <= draggingCenter) return@mapNotNull null
        }
        id to kotlin.math.abs(pointerCenterX - center)
    }
    return candidates.minByOrNull { it.second }?.first
}

@Composable
internal fun FolderStrip(
    folders: List<FfiChatFolderSummary>,
    selectedFolderId: String,
    onSelectFolder: (String) -> Unit,
    onCreateFolder: () -> Unit,
    onReorderFolders: (movingId: String, targetId: String) -> Unit,
    onLongPressWithoutDrag: () -> Unit = {},
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val haptic = LocalHapticFeedback.current
    val currentFolders by rememberUpdatedState(folders)
    val currentOnReorder by rememberUpdatedState(onReorderFolders)
    val currentOnLongPressWithoutDrag by rememberUpdatedState(onLongPressWithoutDrag)

    var draggingFolderId by remember { mutableStateOf<String?>(null) }
    var dragStartCenterX by remember { mutableFloatStateOf(0f) }
    var dragOffsetX by remember { mutableFloatStateOf(0f) }
    var hoverTargetFolderId by remember { mutableStateOf<String?>(null) }
    var dragMovedAcrossOtherPill by remember { mutableStateOf(false) }
    val itemBoundsInRoot = remember { mutableStateMapOf<String, Pair<Float, Float>>() }

    LaunchedEffect(folders.map { it.folder.id }) {
        val validIds = folders.map { it.folder.id }.toSet()
        itemBoundsInRoot.keys.retainAll(validIds)
    }

    LazyRow(
        userScrollEnabled = draggingFolderId == null,
        contentPadding = PaddingValues(horizontal = ClaritySpace.s16.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(bottom = 6.dp),
    ) {
        items(items = folders, key = { it.folder.id }) { summary ->
            val folderId = summary.folder.id
            DisposableEffect(folderId) {
                onDispose { itemBoundsInRoot.remove(folderId) }
            }
            val isSelected = folderId == selectedFolderId
            val isDragging = folderId == draggingFolderId
            val isDropTarget = folderId == hoverTargetFolderId && draggingFolderId != null && !isDragging
            val showUnread = summary.folder.kind != FfiChatFolderKind.ALL &&
                summary.folder.showsUnreadCount &&
                (summary.unreadChatCount > 0u || summary.mutedUnreadChatCount > 0u)
            val badgeCount = if (summary.unreadChatCount > 0u) {
                summary.unreadChatCount.toInt()
            } else {
                summary.mutedUnreadChatCount.toInt()
            }
            val isMutedBadge = summary.unreadChatCount == 0u && summary.mutedUnreadChatCount > 0u

            val pillBg = when {
                isDragging -> colors.surfaceOverlay
                isDropTarget -> colors.surfaceSelected
                isSelected -> colors.surfaceSelected
                else -> colors.surfaceRaised
            }
            val pillBorderColor = when {
                isDragging -> colors.accent
                isDropTarget -> colors.accent
                isSelected -> colors.accent.copy(alpha = 0.45f)
                else -> colors.separator
            }
            val pillBorderWidth = if (isDragging || isDropTarget) 2.dp else if (isSelected) 1.dp else 0.5.dp

            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
                modifier = Modifier
                    .zIndex(if (isDragging) 10f else 0f)
                    .onGloballyPositioned { coords ->
                        if (draggingFolderId == null) {
                            val x = coords.positionInRoot().x
                            itemBoundsInRoot[folderId] = x to (x + coords.size.width.toFloat())
                        }
                    }
                    .graphicsLayer {
                        if (isDragging) {
                            translationX = dragOffsetX
                            scaleX = 1.06f
                            scaleY = 1.06f
                            shadowElevation = 8f
                            shape = CircleShape
                        }
                    }
                    .height(34.dp)
                    .clip(CircleShape)
                    .background(pillBg)
                    .border(
                        width = pillBorderWidth,
                        color = pillBorderColor,
                        shape = CircleShape,
                    )
                    .semantics { selected = isSelected }
                    .testTag("folder_pill_$folderId")
                    .clickable(enabled = draggingFolderId == null) { onSelectFolder(folderId) }
                    .pointerInput(folderId) {
                        detectDragGesturesAfterLongPress(
                            onDragStart = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                draggingFolderId = folderId
                                dragOffsetX = 0f
                                hoverTargetFolderId = null
                                dragMovedAcrossOtherPill = false
                                dragStartCenterX = itemBoundsInRoot[folderId]
                                    ?.let { (l, r) -> (l + r) * 0.5f } ?: 0f
                            },
                            onDrag = { change, dragAmount ->
                                change.consume()
                                dragOffsetX += dragAmount.x
                                val target = resolveFolderDropTargetId(
                                    orderedIds = currentFolders.map { it.folder.id },
                                    boundsById = itemBoundsInRoot,
                                    draggingId = folderId,
                                    pointerCenterX = dragStartCenterX + dragOffsetX,
                                )
                                if (target != hoverTargetFolderId) {
                                    if (target != null) {
                                        dragMovedAcrossOtherPill = true
                                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                    }
                                    hoverTargetFolderId = target
                                }
                            },
                            onDragEnd = {
                                val fromId = draggingFolderId
                                val toId = hoverTargetFolderId
                                val moved = dragMovedAcrossOtherPill
                                draggingFolderId = null
                                dragOffsetX = 0f
                                hoverTargetFolderId = null
                                dragMovedAcrossOtherPill = false
                                if (fromId != null && toId != null && fromId != toId) {
                                    currentOnReorder(fromId, toId)
                                } else if (!moved) {
                                    currentOnLongPressWithoutDrag()
                                }
                            },
                            onDragCancel = {
                                draggingFolderId = null
                                dragOffsetX = 0f
                                hoverTargetFolderId = null
                                dragMovedAcrossOtherPill = false
                            },
                        )
                    }
                    .padding(horizontal = 12.dp),
            ) {
                if (isDropTarget) {
                    Box(
                        modifier = Modifier
                            .width(3.dp)
                            .height(14.dp)
                            .clip(CircleShape)
                            .background(colors.accent),
                    )
                }
                if (!summary.folder.iconEmoji.isNullOrBlank()) {
                    Text(text = summary.folder.iconEmoji!!)
                }
                Text(
                    text = folderDisplayTitle(summary.folder),
                    style = type.secondary.copy(
                        fontWeight = if (isSelected || isDragging || isDropTarget) FontWeight.SemiBold else FontWeight.Medium,
                    ),
                    color = if (isSelected || isDragging || isDropTarget) colors.accent else colors.textSecondary,
                    maxLines = 1,
                )
                if (showUnread && badgeCount > 0) {
                    ClarityCountBadge(count = badgeCount, isMuted = isMutedBadge)
                }
            }
        }
        item(key = "add-folder") {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(34.dp)
                    .clip(CircleShape)
                    .background(colors.surfaceRaised)
                    .border(0.5.dp, colors.separator, CircleShape)
                    .clickable(enabled = draggingFolderId == null, onClick = onCreateFolder)
                    .semantics { contentDescription = ClarityStrings.foldersNewFolder },
            ) {
                ClarityIconView(
                    icon = ClarityIcon.ActionFolderPlus,
                    size = 15.dp,
                    tint = colors.textSecondary,
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
private fun SwipeableChatRow(
    room: FfiRoomSummary,
    breakpoint: ClarityBreakpoint,
    isSelected: Boolean,
    rowBgColor: androidx.compose.ui.graphics.Color,
    avatarPath: String?,
    peerPresence: FfiPresenceState?,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
    onSwipeReadToggle: () -> Unit,
    onSwipeMuteToggle: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val currentOnSwipeReadToggle by rememberUpdatedState(onSwipeReadToggle)
    val currentOnSwipeMuteToggle by rememberUpdatedState(onSwipeMuteToggle)
    val dismissState = rememberSwipeToDismissBoxState(
        confirmValueChange = { target ->
            when (target) {
                SwipeToDismissBoxValue.StartToEnd -> {
                    currentOnSwipeReadToggle()
                    false
                }
                SwipeToDismissBoxValue.EndToStart -> {
                    currentOnSwipeMuteToggle()
                    false
                }
                SwipeToDismissBoxValue.Settled -> false
            }
        },
        positionalThreshold = { totalDistance -> totalDistance * 0.28f },
    )

    SwipeToDismissBox(
        state = dismissState,
        backgroundContent = {
            val direction = dismissState.dismissDirection
            val bg = when (direction) {
                SwipeToDismissBoxValue.StartToEnd -> colors.accent
                SwipeToDismissBoxValue.EndToStart -> colors.ai
                else -> rowBgColor
            }
            val align = if (direction == SwipeToDismissBoxValue.StartToEnd) {
                Alignment.CenterStart
            } else {
                Alignment.CenterEnd
            }
            val icon = when (direction) {
                SwipeToDismissBoxValue.StartToEnd -> ClarityIcon.ActionCheckDouble
                SwipeToDismissBoxValue.EndToStart -> if (room.isMuted) ClarityIcon.ActionUnmute else ClarityIcon.ActionMute
                else -> null
            }
            Box(
                contentAlignment = align,
                modifier = Modifier
                    .fillMaxSize()
                    .background(bg)
                    .padding(horizontal = 20.dp),
            ) {
                if (icon != null) {
                    ClarityIconView(icon = icon, size = 20.dp, tint = colors.textOnAccent)
                }
            }
        },
        content = {
            ChatRowContent(
                room = room,
                breakpoint = breakpoint,
                isSelected = isSelected,
                baseBgColor = rowBgColor,
                avatarPath = avatarPath,
                peerPresence = peerPresence,
                onClick = onClick,
                onLongClick = onLongClick,
            )
        },
    )
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ChatRowContent(
    room: FfiRoomSummary,
    breakpoint: ClarityBreakpoint,
    isSelected: Boolean,
    baseBgColor: androidx.compose.ui.graphics.Color,
    avatarPath: String?,
    peerPresence: FfiPresenceState?,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    val hasActiveCall = room.activeCallParticipants.isNotEmpty() || !room.activeCallId.isNullOrBlank()
    val effectiveBg = if (isSelected) colors.surfaceSelected else baseBgColor

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(ClaritySpace.s12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .height(breakpoint.chatRowHeight)
            .background(effectiveBg)
            .combinedClickable(onClick = onClick, onLongClick = onLongClick)
            .padding(horizontal = ClaritySpace.s16.dp),
    ) {
        ClarityAvatar(
            monogram = room.avatarMonogram,
            colorIndex = room.avatarColorIndex,
            size = breakpoint.chatRowAvatarSize,
            localImagePath = avatarPath,
            presence = peerPresence,
            presenceBorderColor = effectiveBg,
        )

        Column(
            verticalArrangement = Arrangement.spacedBy(3.dp),
            modifier = Modifier.weight(1f),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                    modifier = Modifier.weight(1f),
                ) {
                    if (room.kind == FfiRoomKind.GROUP) {
                        ClarityIconView(
                            icon = ClarityIcon.PeopleUsers,
                            size = 13.dp,
                            tint = colors.textTertiary,
                        )
                    }
                    Text(
                        text = room.title,
                        style = type.rowTitle,
                        color = colors.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    if (room.isVirtualContributor) {
                        Text(
                            text = "AI",
                            style = type.badge,
                            color = colors.accent,
                            modifier = Modifier
                                .clip(CircleShape)
                                .background(colors.surfaceSelected)
                                .padding(horizontal = 5.dp, vertical = 1.dp),
                        )
                    }
                    if (room.isMuted) {
                        ClarityIconView(
                            icon = ClarityIcon.ActionMute,
                            size = 12.dp,
                            tint = colors.textTertiary,
                        )
                    }
                }
                room.lastMessageTsMs?.let { ts ->
                    Text(
                        text = formatCompactTimestamp(ts),
                        style = type.caption,
                        color = colors.textSecondary,
                        maxLines = 1,
                    )
                }
            }

            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                val typing = room.typingNames.firstOrNull()
                val draft = room.draftText?.trim()?.takeIf { it.isNotEmpty() }

                Box(modifier = Modifier.weight(1f)) {
                    when {
                        typing != null -> {
                            Text(
                                text = "$typing is ${ClarityStrings.chatlistTyping}",
                                style = type.bodySmall,
                                color = colors.accent,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        draft != null -> {
                            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                Text(
                                    text = ClarityStrings.chatlistDraftPrefix,
                                    style = type.bodySmall.copy(fontWeight = FontWeight.SemiBold),
                                    color = colors.danger,
                                    maxLines = 1,
                                )
                                Text(
                                    text = draft,
                                    style = type.bodySmall,
                                    color = colors.textSecondary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                        else -> {
                            Text(
                                text = room.lastMessagePreview.orEmpty(),
                                style = type.bodySmall,
                                color = colors.textSecondary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }

                if (hasActiveCall) {
                    val liveBg = if (colors.isDark) {
                        colors.success
                    } else {
                        Color(ClarityColors.HighContrastLight.success)
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(liveBg)
                            .padding(horizontal = 7.dp, vertical = 2.dp),
                    ) {
                        ClarityIconView(
                            icon = ClarityIcon.CallPhone,
                            size = 10.dp,
                            tint = colors.textOnAccent,
                        )
                        Text(
                            text = "Live",
                            style = type.badge,
                            color = colors.textOnAccent,
                        )
                    }
                }

                if (room.highlightCount > 0u) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(20.dp)
                            .clip(CircleShape)
                            .background(colors.accent),
                    ) {
                        Text(
                            text = "@",
                            style = type.badge,
                            color = colors.textOnAccent,
                        )
                    }
                }

                when {
                    room.unreadCount > 0u -> {
                        ClarityCountBadge(count = room.unreadCount.toInt(), isMuted = room.isMuted)
                    }
                    room.isMarkedUnread -> {
                        Box(
                            modifier = Modifier
                                .size(9.dp)
                                .clip(CircleShape)
                                .background(colors.accent),
                        )
                    }
                    room.isPinned -> {
                        ClarityIconView(
                            icon = ClarityIcon.ActionPin,
                            size = 13.dp,
                            tint = colors.textTertiary,
                        )
                    }
                }
            }
        }
    }
}

fun folderDisplayTitle(folder: FfiChatFolder): String {
    val custom = folder.title?.trim()
    if (!custom.isNullOrEmpty()) return custom
    return when (folder.kind) {
        FfiChatFolderKind.ALL -> ClarityStrings.foldersAll
        FfiChatFolderKind.UNREAD -> ClarityStrings.foldersUnread
        FfiChatFolderKind.PEOPLE -> ClarityStrings.foldersPeople
        FfiChatFolderKind.GROUPS -> ClarityStrings.foldersGroups
        FfiChatFolderKind.CUSTOM -> ClarityStrings.foldersNewFolder
    }
}

private fun defaultFallbackFolders(uiState: AlkemioUiState): List<FfiChatFolderSummary> = listOf(
    FfiChatFolderSummary(
        folder = FfiChatFolder("all", FfiChatFolderKind.ALL, ClarityStrings.foldersAll, null, 0u, false, false),
        chatCount = uiState.rooms.size.toUInt(),
        unreadChatCount = uiState.badgeSummary.unreadChats,
        mutedUnreadChatCount = 0u,
        mentionCount = uiState.badgeSummary.mentions,
    ),
    FfiChatFolderSummary(
        folder = FfiChatFolder("unread", FfiChatFolderKind.UNREAD, ClarityStrings.foldersUnread, null, 1u, false, true),
        chatCount = 0u,
        unreadChatCount = uiState.badgeSummary.unreadChats,
        mutedUnreadChatCount = 0u,
        mentionCount = uiState.badgeSummary.mentions,
    ),
    FfiChatFolderSummary(
        folder = FfiChatFolder("people", FfiChatFolderKind.PEOPLE, ClarityStrings.foldersPeople, null, 2u, false, true),
        chatCount = 0u,
        unreadChatCount = 0u,
        mutedUnreadChatCount = 0u,
        mentionCount = 0u,
    ),
    FfiChatFolderSummary(
        folder = FfiChatFolder("groups", FfiChatFolderKind.GROUPS, ClarityStrings.foldersGroups, null, 3u, false, true),
        chatCount = 0u,
        unreadChatCount = 0u,
        mutedUnreadChatCount = 0u,
        mentionCount = 0u,
    ),
)

private fun emptyStateTitleForFolder(folderId: String): String = when (folderId) {
    "unread" -> ClarityStrings.chatlistEmptyUnread
    "people" -> ClarityStrings.chatlistEmptyPeople
    "groups" -> ClarityStrings.chatlistEmptyGroups
    "all" -> ClarityStrings.chatlistEmptyAll
    else -> ClarityStrings.foldersEmptyTitle
}
