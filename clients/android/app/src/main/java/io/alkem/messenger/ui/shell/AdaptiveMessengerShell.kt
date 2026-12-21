package io.alkem.messenger.ui.shell

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.alkem.messenger.core.AlkemioStore
import io.alkem.messenger.core.AlkemioUiState
import io.alkem.messenger.core.InspectorMode
import io.alkem.messenger.core.MobileRootTab
import io.alkem.messenger.core.SessionState
import io.alkem.messenger.design.AlkemioAppMark
import io.alkem.messenger.design.AlkemioClarityTheme
import io.alkem.messenger.design.ClarityAvatar
import io.alkem.messenger.design.ClarityCountBadge
import io.alkem.messenger.design.ClarityIcon
import io.alkem.messenger.design.ClarityIconView
import io.alkem.messenger.design.ClarityRadius
import io.alkem.messenger.design.ClaritySpace
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.design.ClarityTheme
import io.alkem.messenger.ui.ClarityBreakpoint
import io.alkem.messenger.ui.activity.ActivityFeedScreen
import io.alkem.messenger.ui.auth.SignInScreen
import io.alkem.messenger.ui.chats.ChatListPane
import io.alkem.messenger.ui.settings.SettingsScreen
import io.alkem.messenger.ui.timeline.TimelinePane
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiRoomSummary

/**
 * Top-level Adaptive Clarity Messenger Shell:
 * - **Compact Phone (`< 600 dp`)**: 3-tab bottom bar (`Chats` | `Activity` | `Settings`),
 *   per-tab state (no nested `NavHost`), bottom bar hidden inside pushed chat, single-column Settings.
 * - **Medium Tablet (`600..1099 dp`)**: `64 dp` rail + chat list + timeline + `360 dp` slide-over Inspector scrim.
 * - **Wide Tablet (`>= 1100 dp`)**: `64 dp` rail + chat list + timeline + docked `340 dp` 3rd-column Inspector +
 *   hardware keyboard shortcuts (`Ctrl+K`, `Ctrl+,`).
 */
@Composable
fun AdaptiveMessengerShell(
    store: AlkemioStore,
    overrideWidthDp: Int? = null,
) {
    val uiState by store.uiState.collectAsStateWithLifecycle()

    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        val widthDp = overrideWidthDp ?: maxWidth.value.toInt()
        val breakpoint = ClarityBreakpoint.fromWidthDp(widthDp)

        AlkemioClarityTheme(
            appearance = uiState.appPreferences.appearance,
            highContrast = uiState.highContrastEnabled,
            useMobileTypography = breakpoint.isCompact,
        ) {
            when (uiState.sessionState) {
                SessionState.Restoring -> RestoringScreen()
                SessionState.SignedOut,
                SessionState.SigningIn,
                -> SignInScreen(
                    uiState = uiState,
                    onSignIn = { config -> store.signIn(config) },
                    onCancelSignIn = { store.cancelSignIn() },
                    onEnterDemoMode = { store.enterDemoMode("phone-chats") },
                )
                SessionState.SignedIn -> SignedInAdaptiveWorkspace(
                    uiState = uiState,
                    store = store,
                    breakpoint = breakpoint,
                    totalWidthDp = widthDp.dp,
                )
            }
        }
    }
}

@Composable
private fun RestoringScreen() {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .fillMaxSize()
            .background(colors.surfaceCanvas),
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            AlkemioAppMark(size = 60.dp, cornerRadius = 16.dp)
            CircularProgressIndicator(
                modifier = Modifier.size(22.dp),
                strokeWidth = 2.dp,
                color = colors.accent,
            )
            Text(
                text = ClarityStrings.signinRestoring,
                style = type.bodySmall,
                color = colors.textSecondary,
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SignedInAdaptiveWorkspace(
    uiState: AlkemioUiState,
    store: AlkemioStore,
    breakpoint: ClarityBreakpoint,
    totalWidthDp: androidx.compose.ui.unit.Dp,
) {
    val colors = ClarityTheme.colors

    if (breakpoint.isCompact) {
        val saveableStateHolder = rememberSaveableStateHolder()
        val isInPushedChat = uiState.activeCompactTab == MobileRootTab.Chats && uiState.selectedRoomId != null

        BackHandler(
            enabled = isInPushedChat ||
                uiState.inspectorMode != InspectorMode.None ||
                uiState.activeCompactTab != MobileRootTab.Chats,
        ) {
            when {
                uiState.inspectorMode != InspectorMode.None -> store.setInspectorMode(InspectorMode.None)
                isInPushedChat -> store.deselectRoom()
                uiState.activeCompactTab != MobileRootTab.Chats -> store.selectCompactTab(MobileRootTab.Chats)
            }
        }

        Column(
            modifier = Modifier
                .fillMaxSize()
                .background(colors.surfaceCanvas)
                .statusBarsPadding(),
        ) {
            Box(modifier = Modifier.weight(1f)) {
                saveableStateHolder.SaveableStateProvider(key = uiState.activeCompactTab) {
                    when (uiState.activeCompactTab) {
                        MobileRootTab.Chats -> {
                            if (uiState.selectedRoomId != null) {
                                TimelinePane(
                                    uiState = uiState,
                                    breakpoint = breakpoint,
                                    onBack = { store.deselectRoom() },
                                    onToggleInfo = { store.toggleInspector(InspectorMode.RoomInfo) },
                                    onComposerTextChanged = { store.updateComposerText(it) },
                                    onSendMessage = { store.sendCurrentMessage() },
                                    onSetReplyTarget = { store.setReplyTarget(it) },
                                    onToggleReaction = { item, emoji -> store.toggleReaction(item, emoji) },
                                    onRedactMessage = { store.redactMessage(it) },
                                    onLoadMessageReaders = { roomId, msgId -> store.loadMessageReaders(roomId, msgId) },
                                )
                            } else {
                                ChatListPane(
                                    uiState = uiState,
                                    breakpoint = breakpoint,
                                    onSelectRoom = { store.selectRoom(it) },
                                    onSelectFolder = { store.selectFolder(it) },
                                    onReorderFolders = { m, t -> store.reorderChatFolders(m, t) },
                                    onSearchQueryChanged = { store.updateChatListSearch(it) },
                                    onSetPinned = { id, p -> store.setPinned(id, p) },
                                    onSetMuted = { id, m -> store.setMuted(id, m) },
                                    onSetArchived = { id, a -> store.setArchived(id, a) },
                                    onSetMarkedUnread = { id, u -> store.setMarkedUnread(id, u) },
                                    onRequestAvatarMedia = { store.requestAvatarMedia(it) },
                                    onOpenProfile = { store.selectCompactTab(MobileRootTab.Settings) },
                                )
                            }
                        }
                        MobileRootTab.Activity -> {
                            ActivityFeedScreen(
                                uiState = uiState,
                                showCloseButton = false,
                                onClose = {},
                                onRefresh = { store.loadAlkemioNotifications(reset = true) },
                                onLoadMore = { store.loadAlkemioNotifications(reset = false) },
                                onMarkRead = { store.markAlkemioNotificationRead(it) },
                                onMarkAllRead = { store.markAllAlkemioNotificationsRead() },
                            )
                        }
                        MobileRootTab.Settings -> {
                            SettingsScreen(
                                uiState = uiState,
                                showCloseButton = false,
                                onClose = {},
                                onUpdatePreferences = { store.updateAppPreferences(it) },
                                onToggleHighContrast = { store.setHighContrastEnabled(it) },
                                onSignOut = { store.signOut() },
                            )
                        }
                    }
                }
            }

            // Bottom bar hidden inside pushed chat (locked-in mobile UX)
            if (!isInPushedChat) {
                CompactBottomTabBar(
                    selectedTab = uiState.activeCompactTab,
                    chatsUnreadBadge = uiState.effectiveBadgeCount.toInt(),
                    activityUnreadBadge = uiState.alkemioNotificationsUnreadCount.toInt(),
                    onSelectTab = { store.selectCompactTab(it) },
                )
            }
        }

        // Phone Room Info full-width responsive modal bottom sheet
        if (uiState.inspectorMode == InspectorMode.RoomInfo && uiState.selectedRoom != null) {
            ModalBottomSheet(
                onDismissRequest = { store.setInspectorMode(InspectorMode.None) },
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                containerColor = colors.surfaceOverlay,
            ) {
                RoomInfoInspectorContent(
                    room = uiState.selectedRoom!!,
                    avatarPath = uiState.selectedRoom?.avatarMxc?.let { uiState.mediaPathCache[it] },
                    showCloseButton = false,
                    onClose = { store.setInspectorMode(InspectorMode.None) },
                    onTogglePinned = { store.setPinned(it.id, !it.isPinned) },
                    onToggleMuted = { store.setMuted(it.id, !it.isMuted) },
                    onToggleArchived = { store.setArchived(it.id, !it.isArchived) },
                )
            }
        }
    } else {
        // Medium (600–1099 dp) & Wide (>= 1100 dp) Tablet Workspace
        BackHandler(enabled = uiState.inspectorMode != InspectorMode.None) {
            store.setInspectorMode(InspectorMode.None)
        }

        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(colors.surfaceCanvas)
                .statusBarsPadding()
                .navigationBarsPadding()
                .onPreviewKeyEvent { event ->
                    if (event.type == KeyEventType.KeyDown && event.isCtrlPressed) {
                        when (event.key) {
                            Key.K -> {
                                store.setQuickSwitcherVisible(true)
                                true
                            }
                            Key.Comma -> {
                                store.setTabletSettingsVisible(true)
                                true
                            }
                            else -> false
                        }
                    } else {
                        false
                    }
                },
        ) {
            Row(modifier = Modifier.fillMaxSize()) {
                // 64 dp Left Rail
                TabletNavigationRail(
                    uiState = uiState,
                    onSelectChats = { store.setTabletActivityFeedVisible(false) },
                    onSelectActivity = { store.setTabletActivityFeedVisible(!uiState.showTabletActivityFeed) },
                    onOpenSettings = { store.setTabletSettingsVisible(true) },
                )

                VerticalDivider(color = colors.separator)

                // Middle Sidebar: Chat List OR Activity Feed
                Box(
                    modifier = Modifier
                        .width(breakpoint.sidebarWidth(totalWidthDp))
                        .fillMaxHeight(),
                ) {
                    if (uiState.showTabletActivityFeed) {
                        ActivityFeedScreen(
                            uiState = uiState,
                            showCloseButton = true,
                            onClose = { store.setTabletActivityFeedVisible(false) },
                            onRefresh = { store.loadAlkemioNotifications(reset = true) },
                            onLoadMore = { store.loadAlkemioNotifications(reset = false) },
                            onMarkRead = { store.markAlkemioNotificationRead(it) },
                            onMarkAllRead = { store.markAllAlkemioNotificationsRead() },
                        )
                    } else {
                        ChatListPane(
                            uiState = uiState,
                            breakpoint = breakpoint,
                            onSelectRoom = { store.selectRoom(it) },
                            onSelectFolder = { store.selectFolder(it) },
                            onReorderFolders = { m, t -> store.reorderChatFolders(m, t) },
                            onSearchQueryChanged = { store.updateChatListSearch(it) },
                            onSetPinned = { id, p -> store.setPinned(id, p) },
                            onSetMuted = { id, m -> store.setMuted(id, m) },
                            onSetArchived = { id, a -> store.setArchived(id, a) },
                            onSetMarkedUnread = { id, u -> store.setMarkedUnread(id, u) },
                            onRequestAvatarMedia = { store.requestAvatarMedia(it) },
                            onOpenProfile = { store.setTabletSettingsVisible(true) },
                        )
                    }
                }

                VerticalDivider(color = colors.separator)

                // Active Timeline Column
                TimelinePane(
                    uiState = uiState,
                    breakpoint = breakpoint,
                    onBack = null,
                    onToggleInfo = { store.toggleInspector(InspectorMode.RoomInfo) },
                    onComposerTextChanged = { store.updateComposerText(it) },
                    onSendMessage = { store.sendCurrentMessage() },
                    onSetReplyTarget = { store.setReplyTarget(it) },
                    onToggleReaction = { item, emoji -> store.toggleReaction(item, emoji) },
                    onRedactMessage = { store.redactMessage(it) },
                    onLoadMessageReaders = { roomId, ts -> store.loadMessageReaders(roomId, ts) },
                    modifier = Modifier.weight(1f),
                )

                // Wide Tablet (>= 1100 dp): Docked 3rd-column Inspector
                if (breakpoint.usesDockedInspector &&
                    uiState.inspectorMode == InspectorMode.RoomInfo &&
                    uiState.selectedRoom != null
                ) {
                    VerticalDivider(color = colors.separator)
                    RoomInfoInspectorContent(
                        room = uiState.selectedRoom!!,
                        avatarPath = uiState.selectedRoom?.avatarMxc?.let { uiState.mediaPathCache[it] },
                        showCloseButton = true,
                        onClose = { store.setInspectorMode(InspectorMode.None) },
                        onTogglePinned = { store.setPinned(it.id, !it.isPinned) },
                        onToggleMuted = { store.setMuted(it.id, !it.isMuted) },
                        onToggleArchived = { store.setArchived(it.id, !it.isArchived) },
                        modifier = Modifier
                            .width(340.dp)
                            .fillMaxHeight()
                            .background(colors.surfaceSidebar),
                    )
                }
            }

            // Medium Tablet (600–1099 dp): 360 dp trailing slide-over Inspector scrim
            if (breakpoint.usesSlideOverInspector &&
                uiState.inspectorMode == InspectorMode.RoomInfo &&
                uiState.selectedRoom != null
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.28f))
                        .clickable { store.setInspectorMode(InspectorMode.None) },
                ) {
                    RoomInfoInspectorContent(
                        room = uiState.selectedRoom!!,
                        avatarPath = uiState.selectedRoom?.avatarMxc?.let { uiState.mediaPathCache[it] },
                        showCloseButton = true,
                        onClose = { store.setInspectorMode(InspectorMode.None) },
                        onTogglePinned = { store.setPinned(it.id, !it.isPinned) },
                        onToggleMuted = { store.setMuted(it.id, !it.isMuted) },
                        onToggleArchived = { store.setArchived(it.id, !it.isArchived) },
                        modifier = Modifier
                            .align(Alignment.CenterEnd)
                            .width(360.dp)
                            .fillMaxHeight()
                            .background(colors.surfaceSidebar)
                            .clickable(enabled = false, onClick = {}),
                    )
                }
            }
        }

        // Tablet Settings Dialog (Ctrl+,)
        if (uiState.showTabletSettingsDialog) {
            Dialog(
                onDismissRequest = { store.setTabletSettingsVisible(false) },
                properties = DialogProperties(usePlatformDefaultWidth = false),
            ) {
                Box(
                    modifier = Modifier
                        .width(620.dp)
                        .height(640.dp)
                        .clip(RoundedCornerShape(ClarityRadius.r14.dp))
                        .background(colors.surfaceCanvas)
                        .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r14.dp)),
                ) {
                    SettingsScreen(
                        uiState = uiState,
                        showCloseButton = true,
                        onClose = { store.setTabletSettingsVisible(false) },
                        onUpdatePreferences = { store.updateAppPreferences(it) },
                        onToggleHighContrast = { store.setHighContrastEnabled(it) },
                        onSignOut = {
                            store.setTabletSettingsVisible(false)
                            store.signOut()
                        },
                    )
                }
            }
        }

        // Tablet Quick Switcher Dialog (Ctrl+K)
        if (uiState.showQuickSwitcher) {
            QuickSwitcherDialog(
                rooms = uiState.allNonArchivedRooms,
                onSelectRoom = { roomId ->
                    store.setQuickSwitcherVisible(false)
                    store.selectRoom(roomId)
                },
                onDismiss = { store.setQuickSwitcherVisible(false) },
            )
        }
    }
}

@Composable
private fun CompactBottomTabBar(
    selectedTab: MobileRootTab,
    chatsUnreadBadge: Int,
    activityUnreadBadge: Int,
    onSelectTab: (MobileRootTab) -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(colors.surfaceSidebar)
            .navigationBarsPadding(),
    ) {
        HorizontalDivider(color = colors.separator)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(58.dp),
        ) {
            listOf(
                Triple(MobileRootTab.Chats, ClarityStrings.navChats, ClarityIcon.NavChats),
                Triple(MobileRootTab.Activity, ClarityStrings.navActivity, ClarityIcon.NavActivity),
                Triple(MobileRootTab.Settings, ClarityStrings.navSettings, ClarityIcon.NavSettings),
            ).forEach { (tab, label, icon) ->
                val isSelected = selectedTab == tab
                val badge = when (tab) {
                    MobileRootTab.Chats -> chatsUnreadBadge
                    MobileRootTab.Activity -> activityUnreadBadge
                    MobileRootTab.Settings -> 0
                }
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxHeight()
                        .clickable { onSelectTab(tab) },
                ) {
                    Box {
                        ClarityIconView(
                            icon = icon,
                            size = 22.dp,
                            tint = if (isSelected) colors.accent else colors.textSecondary,
                        )
                        if (badge > 0) {
                            ClarityCountBadge(
                                count = badge,
                                modifier = Modifier
                                    .align(Alignment.TopEnd)
                                    .offset(x = 12.dp, y = (-6).dp),
                            )
                        }
                    }
                    Spacer(Modifier.height(3.dp))
                    Text(
                        text = label,
                        style = type.badge.copy(
                            fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                        ),
                        color = if (isSelected) colors.accent else colors.textSecondary,
                    )
                }
            }
        }
    }
}

@Composable
private fun TabletNavigationRail(
    uiState: AlkemioUiState,
    onSelectChats: () -> Unit,
    onSelectActivity: () -> Unit,
    onOpenSettings: () -> Unit,
) {
    val colors = ClarityTheme.colors
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .width(64.dp)
            .fillMaxHeight()
            .background(colors.surfaceRail)
            .padding(vertical = 14.dp),
    ) {
        AlkemioAppMark(size = 34.dp, cornerRadius = 9.dp)
        Spacer(Modifier.height(6.dp))

        RailIconButton(
            icon = ClarityIcon.NavChats,
            label = ClarityStrings.navChats,
            isSelected = !uiState.showTabletActivityFeed,
            badgeCount = uiState.effectiveBadgeCount.toInt(),
            onClick = onSelectChats,
        )

        RailIconButton(
            icon = ClarityIcon.NavActivity,
            label = ClarityStrings.navActivity,
            isSelected = uiState.showTabletActivityFeed,
            badgeCount = uiState.alkemioNotificationsUnreadCount.toInt(),
            onClick = onSelectActivity,
        )

        Spacer(Modifier.weight(1f))

        RailIconButton(
            icon = ClarityIcon.NavSettings,
            label = ClarityStrings.navSettings,
            isSelected = uiState.showTabletSettingsDialog,
            badgeCount = 0,
            onClick = onOpenSettings,
        )

        ClarityAvatar(
            monogram = uiState.myProfile?.avatarMonogram ?: "ME",
            colorIndex = uiState.myProfile?.avatarColorIndex ?: 0u,
            size = 34.dp,
            localImagePath = uiState.myProfile?.avatarMxcUri?.let { uiState.mediaPathCache[it] },
            presenceBorderColor = colors.surfaceRail,
            modifier = Modifier.clickable(onClick = onOpenSettings),
        )
    }
}

@Composable
private fun RailIconButton(
    icon: ClarityIcon,
    label: String,
    isSelected: Boolean,
    badgeCount: Int,
    onClick: () -> Unit,
) {
    val colors = ClarityTheme.colors
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(44.dp)
            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
            .background(if (isSelected) colors.surfaceSelected else Color.Transparent)
            .clickable(onClick = onClick),
    ) {
        ClarityIconView(
            icon = icon,
            size = 21.dp,
            tint = if (isSelected) colors.accent else colors.textSecondary,
            contentDescription = label,
        )
        if (badgeCount > 0) {
            ClarityCountBadge(
                count = badgeCount,
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .offset(x = 2.dp, y = (-2).dp),
            )
        }
    }
}

@Composable
private fun RoomInfoInspectorContent(
    room: FfiRoomSummary,
    avatarPath: String?,
    showCloseButton: Boolean,
    onClose: () -> Unit,
    onTogglePinned: (FfiRoomSummary) -> Unit,
    onToggleMuted: (FfiRoomSummary) -> Unit,
    onToggleArchived: (FfiRoomSummary) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography

    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(ClaritySpace.s16.dp),
        verticalArrangement = Arrangement.spacedBy(ClaritySpace.s16.dp),
    ) {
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
                        .size(32.dp)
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

        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            ClarityAvatar(
                monogram = room.avatarMonogram,
                colorIndex = room.avatarColorIndex,
                size = 72.dp,
                localImagePath = avatarPath,
                presence = if (room.kind == FfiRoomKind.DIRECT) room.peerPresence else null,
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

        HorizontalDivider(color = colors.separator)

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
        }
        Spacer(Modifier.height(12.dp))
    }
}

@Composable
private fun InspectorActionRow(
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
            .background(colors.surfaceRaised)
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 12.dp),
    ) {
        ClarityIconView(icon = icon, size = 18.dp, tint = colors.accent)
        Text(text = label, style = ClarityTheme.typography.bodySmall, color = colors.textPrimary)
    }
}

@Composable
private fun QuickSwitcherDialog(
    rooms: List<FfiRoomSummary>,
    onSelectRoom: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = ClarityTheme.colors
    val type = ClarityTheme.typography
    var query by remember { mutableStateOf("") }
    val filtered = remember(rooms, query) {
        val q = query.trim().lowercase()
        if (q.isEmpty()) rooms.take(8)
        else rooms.filter { it.title.lowercase().contains(q) }
    }

    Dialog(onDismissRequest = onDismiss) {
        Column(
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(ClarityRadius.r14.dp))
                .background(colors.surfaceOverlay)
                .border(1.dp, colors.separator, RoundedCornerShape(ClarityRadius.r14.dp))
                .padding(16.dp),
        ) {
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                placeholder = { Text(ClarityStrings.quickSwitcherPlaceholder) },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
            LazyColumn(
                verticalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier.height(260.dp),
            ) {
                items(items = filtered, key = { it.id }) { room ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(ClarityRadius.r10.dp))
                            .clickable { onSelectRoom(room.id) }
                            .padding(horizontal = 10.dp, vertical = 8.dp),
                    ) {
                        ClarityAvatar(
                            monogram = room.avatarMonogram,
                            colorIndex = room.avatarColorIndex,
                            size = 32.dp,
                            presenceBorderColor = colors.surfaceOverlay,
                        )
                        Text(
                            text = room.title,
                            style = type.rowTitle,
                            color = colors.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
    }
}
